-- [morceau] Plan : calcul de la marche arrière. Suite de AutonomousHeaderBackIn.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderBackIn -- [morceau]
local nameOf, log, unit, dist, groundY, hasCrop = fpp.nameOf, fpp.log, fpp.unit, fpp.dist, fpp.groundY, fpp.hasCrop -- [morceau]
local laneAhead, straightBefore, boxHit, cropEdge, isClear, groundOk = fpp.laneAhead, fpp.straightBefore, fpp.boxHit, fpp.cropEdge, fpp.isClear, fpp.groundOk -- [morceau]

local function endStraight()
    return (ADNoseIn ~= nil and ADNoseIn.END_STRAIGHT) or ADHeaderFlow.BACKIN_END_STRAIGHT
end

-- ------------------------------------------------------------------------------------------------------------
-- Le chemin : où il continue tout droit, où il est droit avant, de quel côté est le champ
-- ------------------------------------------------------------------------------------------------------------
-- sens du tronçon de route qui arrive au point i
local function routeHeading(route, i)
    local j = i - 1
    while j >= 1 do
        local dx, dz = unit(route[i].x - route[j].x, route[i].z - route[j].z)
        if dx ~= nil then
            return dx, dz
        end
        j = j - 1
    end
    return nil
end

-- dernier point de la route, à moins de BACKIN_JUNCTION_SPAN m du bout, d'où le réseau continue tout droit sans
-- suivre la route : index, sens d'arrivée, premier point de la suite
local function findJunction(wayPoints, current)
    local n = #wayPoints
    local cosMax = math.cos(math.rad(ADHeaderFlow.BACKIN_STRAIGHT))
    local fromEnd = 0
    local i = n
    while i >= 2 and i > (current or 1) and fromEnd <= ADHeaderFlow.BACKIN_JUNCTION_SPAN do
        local wp = wayPoints[i]
        local net = wp.id ~= nil and ADGraphManager:getWayPointById(wp.id) or nil
        local dx, dz = routeHeading(wayPoints, i)
        if net ~= nil and net.out ~= nil and dx ~= nil then
            local nextId = wayPoints[i + 1] ~= nil and wayPoints[i + 1].id or nil
            local prevId = wayPoints[i - 1].id
            for _, id in ipairs(net.out) do
                if id ~= nextId and id ~= prevId then
                    local o = ADGraphManager:getWayPointById(id)
                    local ox, oz
                    if o ~= nil then
                        ox, oz = unit(o.x - wp.x, o.z - wp.z)
                    end
                    if ox ~= nil and ox * dx + oz * dz >= cosMax then
                        return i, dx, dz, o
                    end
                end
            end
        end
        fromEnd = fromEnd + dist(wp, wayPoints[i - 1])
        i = i - 1
    end
    return nil
end

-- points de la courbe de (x, z), cap (fx, fz), jusque devant le cadre hitch (BACKIN_FINAL m entre l'attelage de la
-- moissonneuse et le cadre), pour drivePathModule:setWayPoints ; nil : pas de courbe
function ADHeaderFlow.backInPath(lane, x, z, fx, fz, hitch)
    if ADNoseIn == nil or ADNoseIn.bestCurve == nil or hitch == nil then
        return nil
    end
    local a0 = math.atan2(fx, fz)
    local axis = math.atan2(-hitch.dirX, -hitch.dirZ)
    local delta = axis - a0
    if delta > math.pi then
        delta = delta - 2 * math.pi
    elseif delta < -math.pi then
        delta = delta + 2 * math.pi
    end
    local way = (delta < 0) and -1 or 1
    local straight = endStraight()
    -- où la moissonneuse finit : dans l'axe du cadre, BACKIN_FINAL m entre son attelage et le cadre (moins si la
    -- place manque) ; d'abord en arrivant dans l'axe, sinon un peu moins tournée (remorque plus tournée que prévu) :
    -- elle finit de s'aligner en avançant sur le cadre
    for _, final in ipairs({ ADHeaderFlow.BACKIN_FINAL, ADHeaderFlow.BACKIN_FINAL_MIN }) do
        local gap = lane.dj + final
        local ex, ez = hitch.x + hitch.dirX * gap, hitch.z + hitch.dirZ * gap
        for _, slant in ipairs(ADHeaderFlow.BACKIN_SLANTS) do
            if slant == 0 or math.abs(delta) > math.rad(slant) then
                local a1 = axis - way * math.rad(slant)
                local x1, z1 = ex - math.sin(a1) * straight, ez - math.cos(a1) * straight
                local c = ADNoseIn.bestCurve(x, z, a0, x1, z1, a1, lane.rc, function(candidate)
                    return groundOk(lane, ADNoseIn.samplePoints(candidate, 0))
                end)
                if c ~= nil then
                    local points = ADNoseIn.samplePoints(c, 0)
                    table.insert(points, 1, { x = x, y = 0, z = z })
                    for _, p in ipairs(points) do
                        p.y = groundY(p.x, p.z)
                        p.isPathFinderPoint = true
                    end
                    return points, c, slant, final
                end
            end
        end
    end
    return nil
end

-- le chemin et le cadre de la barre (prévu ou vrai) vus par la moissonneuse : { jx, jz, ux, uz, nx, nz, cw, dj, rc,
-- handover (m après le point du chemin où elle lâche la route), targetId (point du réseau où elle va), turn (°),
-- anyCrop (16/11 : barre en travers du chemin, la culture ne compte d'aucun côté) } ; nil, raison
function ADHeaderFlow.backInLane(plan, hitch)
    if hitch == nil then
        return nil, "cadre de la barre introuvable"
    end
    local rig = plan.rig
    local cosB = -(hitch.dirX * plan.ux + hitch.dirZ * plan.uz)
    local sinB = -(hitch.dirX * plan.nx + hitch.dirZ * plan.nz)
    local beta = math.atan2(sinB, cosB)
    if cosB < math.cos(math.rad(ADHeaderFlow.BACKIN_MAX_TURN)) or sinB < 0 then
        return nil, string.format("cadre de la barre à %.0f° du chemin", math.deg(math.abs(beta)))
    end
    local uF = (hitch.x - plan.jx) * plan.ux + (hitch.z - plan.jz) * plan.uz
    local nF = (hitch.x - plan.jx) * plan.nx + (hitch.z - plan.jz) * plan.nz
    -- début du virage sur le milieu du chemin : l'axe du cadre coupe le chemin, moins la tangente de l'arc
    local turn
    if sinB > 0.08 then
        turn = uF - nF * cosB / sinB - rig.rc * math.tan(beta / 2)
    else
        turn = uF - (rig.dj + endStraight() + ADHeaderFlow.BACKIN_FINAL) - rig.rc
    end
    local lane = { jx = plan.jx, jz = plan.jz, ux = plan.ux, uz = plan.uz, nx = plan.nx, nz = plan.nz,
        cw = rig.cw, dj = rig.dj, rc = rig.rc, turn = math.deg(beta), anyCrop = plan.cross == true }
    -- où elle lâche la route : avant le virage, pas avant d'être sur le chemin droit
    local earliest = -plan.before + 2
    for _, lead in ipairs({ ADHeaderFlow.BACKIN_LEAD, 2 * ADHeaderFlow.BACKIN_LEAD }) do
        local handover = math.max(turn - lead, earliest)
        if handover <= turn then
            local x, z = plan.jx + plan.ux * handover, plan.jz + plan.uz * handover
            if ADHeaderFlow.backInPath(lane, x, z, plan.ux, plan.uz, hitch) ~= nil then
                lane.handover = handover
                lane.latest = math.max(turn, handover)
                break
            end
        end
    end
    if lane.handover == nil then
        return nil, "pas de courbe du chemin jusqu'au cadre de la barre"
    end
    -- point du réseau où la moissonneuse va : sur le chemin, après l'endroit où elle lâche la route
    lane.targetId = plan.jid
    if lane.handover + 4 > 0 then
        for k, p in ipairs(plan.points) do
            lane.targetId = p.id
            if plan.lengths[k] >= lane.handover + 4 then
                break
            end
        end
    end
    return lane
end

-- ------------------------------------------------------------------------------------------------------------
-- Le plan : où la remorque entre dans le champ, d'où le tracteur recule
-- ------------------------------------------------------------------------------------------------------------
-- (16/11) le chemin vu de la route du tracteur, sans la remorque (aussi pour AutonomousHeaderCross.lua) :
-- { j, J (point du chemin d'où le réseau continue tout droit), points, lengths (la suite), ux, uz (sens du chemin),
-- available (m de chemin droit après J), E (bout de la route), uE, leftE, ex, ez, side (+1 champ à gauche, -1 à
-- droite), nx, nz (vers le champ), before (m de route droite de la moissonneuse avant J) } ; nil, raison
function ADHeaderFlow.backInLaneInfo(t, job, wayPoints, current)
    local n = wayPoints ~= nil and #wayPoints or 0
    if n < 3 then
        return nil, "route trop courte"
    end
    local j, hx, hz, first = findJunction(wayPoints, current)
    if j == nil then
        return nil, "le chemin ne continue pas tout droit après l'entrée du champ"
    end
    local J = wayPoints[j]
    local points, lengths = laneAhead(ADGraphManager:getWayPointById(J.id), first, hx, hz)
    -- sens du chemin : de l'entrée vers la suite ; la suite s'arrête où elle s'écarte de cette ligne
    local far = points[#points]
    for k, p in ipairs(points) do
        if lengths[k] >= ADHeaderFlow.BACKIN_LANE_FIT then
            far = p
            break
        end
    end
    local ux, uz = unit(far.x - J.x, far.z - J.z)
    if ux == nil then
        return nil, "chemin trop court après l'entrée"
    end
    local available = lengths[#lengths]
    for k, p in ipairs(points) do
        local ox, oz = p.x - J.x, p.z - J.z
        if math.abs(ox * uz - oz * ux) > ADHeaderFlow.BACKIN_LANE_DEV then
            available = k > 1 and lengths[k - 1] or 0
            break
        end
    end
    -- côté du champ : GIANTS, la gauche du cap (ux, uz) = (uz, -ux)
    local E = wayPoints[n]
    local uE = (E.x - J.x) * ux + (E.z - J.z) * uz
    local leftE = (E.x - J.x) * uz - (E.z - J.z) * ux
    local ex, ez = J.x + ux * uE, J.z + uz * uE
    local side = nil
    if math.abs(leftE) >= 2 then
        side = leftE > 0 and 1 or -1
    else
        local _, fxp, fzp = nil, nil, nil
        if ADAutonomousManager.markerField ~= nil then
            _, fxp, fzp = ADAutonomousManager.markerField(job.combine, E.x, E.z)
        end
        local l = fxp ~= nil and ((fxp - J.x) * uz - (fzp - J.z) * ux) or 0
        if math.abs(l) >= 1 then
            side = l > 0 and 1 or -1
        else
            local onLeft = cropEdge(ex, ez, uz, -ux, 1, ADHeaderFlow.BACKIN_EDGE_SCAN)
            local onRight = cropEdge(ex, ez, -uz, ux, 1, ADHeaderFlow.BACKIN_EDGE_SCAN)
            if (onLeft ~= nil) ~= (onRight ~= nil) then
                side = onLeft ~= nil and 1 or -1
            end
        end
    end
    if side == nil then
        return nil, "côté du champ pas trouvé"
    end
    -- la moissonneuse arrive par le même chemin, dans le même sens
    local route = ADGraphManager:getPathTo(job.combine, J.id)
    local rn = route ~= nil and #route or 0
    if rn < 2 or route[rn].id ~= J.id then
        return nil, "pas de route de la moissonneuse jusqu'à l'entrée du champ"
    end
    local cx, cz = routeHeading(route, rn)
    if cx == nil or cx * ux + cz * uz < math.cos(math.rad(ADHeaderFlow.BACKIN_STRAIGHT)) then
        return nil, "la moissonneuse arrive par un autre côté"
    end
    return { j = j, J = J, points = points, lengths = lengths, ux = ux, uz = uz, available = available, E = E, uE = uE,
        leftE = leftE, ex = ex, ez = ez, side = side, nx = side * uz, nz = -side * ux,
        before = straightBefore(route, rn, J.x, J.z, ux, uz) }
end

-- (16/11) le point d'arrêt du tracteur pour une remorque dont l'essieu finit en (axleX, axleZ), à axleN m du milieu
-- du chemin vers lane.nx, lane.nz, l'axe de la marche arrière (ax, az) à sinA du chemin, le tracteur décalé de bias
-- m vers ce côté : { reach, qx, qz, uQ, stop, shiftFrom, shiftTo, bias } (décalage annulé s'il n'a pas la place de
-- se faire). from : m du chemin où le décalage peut commencer (BACKIN_BIAS_FROM par défaut)
function ADHeaderFlow.backInStop(lane, rig, axleX, axleZ, axleN, ax, az, sinA, bias, from)
    local s
    for _ = 1, 2 do
        local reach = (axleN - bias) / sinA
        local qx, qz = axleX - ax * reach, axleZ - az * reach
        local uQ = (qx - lane.jx) * lane.ux + (qz - lane.jz) * lane.uz
        local uStop = uQ + ADHeaderFlow.BACKIN_START + rig.dra
        -- décalage fini assez tôt pour que la remorque soit droite derrière le tracteur à l'arrêt
        local shiftTo = uStop - 1.5 * rig.lt
        local shiftFrom = math.max(from or ADHeaderFlow.BACKIN_BIAS_FROM, shiftTo - ADHeaderFlow.BACKIN_BIAS_SHIFT)
        s = { reach = reach, qx = qx, qz = qz, uQ = uQ, stop = uStop, shiftFrom = shiftFrom, shiftTo = shiftTo, bias = bias }
        if bias == 0 or shiftTo - shiftFrom >= ADHeaderFlow.BACKIN_BIAS_SHIFT * 0.6 then
            break
        end
        bias = 0
    end
    return s
end

-- (16/11) demi-largeur de l'attelage (tracteur ou remorque, le plus large) sur la bande où il roule
function ADHeaderFlow.backInTrainHalf(t, job)
    local trailerWidth = (job.trailer.size ~= nil and job.trailer.size.width) or 3
    local tractorWidth = (t.size ~= nil and t.size.width) or 2.6
    return math.max(trailerWidth, tractorWidth) / 2 + ADHeaderFlow.BACKIN_BAND_MARGIN
end

-- wayPoints : la route du tracteur vers le point du champ ; nil, raison quand la marche arrière ne se fait pas ici.
-- (16/11) 3e valeur quand la barre peut encore être reculée en travers du chemin : « closed » (champ fermé par un
-- objet fixe) ou « frameSide » (cadre de la barre du côté du champ)
-- (17/11) slide : m de plus le long du chemin après la place habituelle (endroit plus loin le long du champ)
function ADHeaderFlow.backInPlan(t, job, wayPoints, current, slide)
    local n = wayPoints ~= nil and #wayPoints or 0
    if n < 3 then
        return nil, "route trop courte"
    end
    local rig, why = ADHeaderFlow.backInRig(t, job)
    if rig == nil then
        return nil, why
    end
    local info, infoWhy = ADHeaderFlow.backInLaneInfo(t, job, wayPoints, current)
    if info == nil then
        return nil, infoWhy
    end
    if rig.side == info.side then
        return nil, "le cadre de la barre est du côté du champ", "frameSide"
    end
    local J, ux, uz, nx, nz = info.J, info.ux, info.uz, info.nx, info.nz
    local uE, leftE, ex, ez, before = info.uE, info.leftE, info.ex, info.ez, info.before
    -- la remorque reculée : son avant, sa gauche, vers où regarde le cadre de la barre
    local theta = math.rad(ADHeaderFlow.BACKIN_ANGLE)
    local sinT, cosT = math.sin(theta), math.cos(theta)
    local tfx, tfz = cosT * ux - sinT * nx, cosT * uz - sinT * nz
    local tlx, tlz = tfz, -tfx
    local fx, fz = unit(rig.fdx * tlx + rig.fdz * tfx, rig.fdx * tlz + rig.fdz * tfz)
    local cosB = -(fx * ux + fz * uz)
    local sinB = -(fx * nx + fz * nz)
    if cosB < math.cos(math.rad(ADHeaderFlow.BACKIN_MAX_TURN)) or sinB < 0.1 then
        return nil, "cadre de la barre pas tourné vers le chemin une fois la remorque reculée"
    end
    local beta = math.atan2(sinB, cosB)
    local run = rig.dj + endStraight() + ADHeaderFlow.BACKIN_FINAL
    local tangent = rig.rc * math.tan(beta / 2)
    -- le cadre : assez loin dans le champ pour le virage puis la ligne droite de la moissonneuse, assez loin sur le
    -- chemin pour qu'elle soit alignée avant ce virage
    local edge = cropEdge(ex, ez, nx, nz, 1, ADHeaderFlow.BACKIN_EDGE_SCAN) or math.max(math.abs(leftE), ADHeaderFlow.BACKIN_EDGE_DEFAULT)
    local nFrame = math.max(edge + ADHeaderFlow.BACKIN_EDGE_IN, rig.rc * (1 - cosB) + run * sinB)
    local uFrame = math.max(uE + ADHeaderFlow.BACKIN_PAST, -before + ADHeaderFlow.BACKIN_ALIGN + tangent + nFrame * cosB / sinB)
    if uFrame - uE > ADHeaderFlow.BACKIN_SHIFT_MAX then
        return nil, string.format("pas assez de chemin droit avant l'entrée (%.0f m)", before)
    end
    if slide ~= nil and slide > 0 then
        -- (17/11, Champ 7) plus loin le long du champ : le bord du champ est repris là
        uFrame = uFrame + slide
        local sx, sz = J.x + ux * uFrame, J.z + uz * uFrame
        local edgeS = cropEdge(sx, sz, nx, nz, 1, ADHeaderFlow.BACKIN_EDGE_SCAN)
        if edgeS == nil then
            -- pas de culture (entrée déjà écrasée...) : le bord du champ lui-même
            local d = 1
            while d <= ADHeaderFlow.BACKIN_EDGE_SCAN do
                local px, pz = sx + nx * d, sz + nz * d
                if AutoDrive ~= nil and AutoDrive.checkIsOnField ~= nil and AutoDrive.checkIsOnField(px, groundY(px, pz), pz) == true then
                    edgeS = d
                    break
                end
                d = d + 0.5
            end
        end
        if edgeS == nil then
            return nil, "plus de champ le long du chemin ici"
        end
        edge = edgeS
        nFrame = math.max(edge + ADHeaderFlow.BACKIN_EDGE_IN, rig.rc * (1 - cosB) + run * sinB)
    end
    local frameX, frameZ = J.x + ux * uFrame + nx * nFrame, J.z + uz * uFrame + nz * nFrame
    -- la caisse de la remorque, puis son essieu, puis l'axe de la marche arrière (il coupe le milieu du chemin en q)
    local rootX, rootZ = frameX - rig.hx * tlx - rig.hz * tfx, frameZ - rig.hx * tlz - rig.hz * tfz
    local axleX, axleZ = rootX + rig.rx * tlx + rig.rz * tfx, rootZ + rig.rx * tlz + rig.rz * tfz
    -- l'axe de la marche arrière passe par l'essieu ; un peu plus tourné que la remorque attendue, qui finit de
    -- s'aligner sur lui quand elle s'arrête
    local axis = theta + math.rad(ADHeaderFlow.BACKIN_AXIS_EXTRA)
    local sinA = math.sin(axis)
    local ax, az = -(math.cos(axis) * ux - sinA * nx), -(math.cos(axis) * uz - sinA * nz)
    local axleN = (axleX - J.x) * nx + (axleZ - J.z) * nz
    -- la ligne où le tracteur s'arrête et d'où il recule : décalée du milieu du chemin vers le champ (son nez passe de
    -- l'autre côté pendant la marche arrière) ; l'axe de la marche arrière la coupe en q
    local trailerWidth = (job.trailer.size ~= nil and job.trailer.size.width) or 3
    local tractorWidth = (t.size ~= nil and t.size.width) or 2.6
    local lane = { jx = J.x, jz = J.z, ux = ux, uz = uz, nx = nx, nz = nz }
    local half = ADHeaderFlow.backInTrainHalf(t, job)
    local front = ADHeaderFlow.BACKIN_TRACTOR_FRONT
    -- (17/11, Champ 7) décalages essayés vers le champ : BACKIN_BIAS d'abord (comme avant), puis toute l'herbe libre
    -- jusqu'à la culture (le tracteur passe au-delà des poteaux, son nez déborde d'autant moins en face), enfin le
    -- milieu du chemin. Avant : 1,5 m ou le milieu, et un poteau sur la bande décalée suffisait à rester au milieu
    -- (« objet fixe (col) sur la bande décalée »), puis l'arbre en face refusait tout (« LOD0 »).
    local maxBias = math.max(0, edge - math.max(trailerWidth, tractorWidth) / 2 - ADHeaderFlow.BACKIN_BIAS_EDGE)
    local biases, seen = {}, {}
    local function addBias(b)
        b = math.floor(math.max(0, math.min(b, maxBias)) * 10 + 0.5) / 10
        if not seen[b] then
            seen[b] = true
            biases[#biases + 1] = b
        end
    end
    addBias(ADHeaderFlow.BACKIN_BIAS)
    if ADHeaderFlow.BACKIN_BIAS_WIDE then
        local b = ADHeaderFlow.BACKIN_BIAS + 1
        while b < maxBias do
            addBias(b)
            b = b + 1
        end
        addBias(maxBias)
    end
    addBias(0)
    -- un décalage : l'arrêt (s), sinon nil, raison, code
    local function tryBias(b)
        local savedShift = ADHeaderFlow.BACKIN_BIAS_SHIFT
        ADHeaderFlow.BACKIN_BIAS_SHIFT = math.max(savedShift, b * ADHeaderFlow.BACKIN_BIAS_SLOPE)
        -- décalage plus large : il peut commencer avant l'entrée (le tracteur arrive par le même chemin)
        local from = b > ADHeaderFlow.BACKIN_BIAS and math.max(ADHeaderFlow.BACKIN_BIAS_FROM - ADHeaderFlow.BACKIN_BIAS_BEFORE, -before + 2) or nil
        local s = ADHeaderFlow.backInStop(lane, rig, axleX, axleZ, axleN, ax, az, sinA, b, from)
        ADHeaderFlow.BACKIN_BIAS_SHIFT = savedShift
        if s.bias ~= b then
            return nil, string.format("pas assez de chemin pour se décaler de %.1f m", b)
        end
        if b > 0 then
            -- (16/11) objets fixes sur la bande où l'attelage roule après l'entrée ; (17/11) le décalage suit sa diagonale
            local hit, name = ADHeaderFlow.backInBandHit(t, job, lane, 0, ADHeaderFlow.BACKIN_ROUTE_STEP, s.shiftFrom, half)
            local u = s.shiftFrom
            while not hit and u < s.shiftTo do
                local u2 = math.min(u + 2, s.shiftTo)
                local off = b * ((u + u2) / 2 - s.shiftFrom) / math.max(s.shiftTo - s.shiftFrom, 0.1)
                hit, name = ADHeaderFlow.backInBandHit(t, job, lane, off, u, u2, half)
                u = u2
            end
            if not hit then
                hit, name = ADHeaderFlow.backInBandHit(t, job, lane, b, s.shiftTo, s.stop + front, half)
            end
            if not hit then
                local swing = ADHeaderFlow.BACKIN_COUNTER_SWING
                hit, name = ADHeaderFlow.backInBandHit(t, job, lane, b + swing / 2, s.stop - 4, s.stop + front, half + swing / 2)
            end
            if hit then
                return nil, string.format("objet fixe (%s) sur la bande décalée de %.1f m vers le champ", tostring(name), b)
            end
            if b > ADHeaderFlow.BACKIN_BIAS then
                -- (17/11) l'herbe jusqu'à la culture sur toute la bande décalée (le bord du champ n'est mesuré qu'à l'entrée)
                local trainHalf = math.max(trailerWidth, tractorWidth) / 2 + ADHeaderFlow.BACKIN_BIAS_EDGE
                local u = s.shiftFrom
                while u <= s.stop + front do
                    local off = u >= s.shiftTo and b or b * (u - s.shiftFrom) / math.max(s.shiftTo - s.shiftFrom, 0.1)
                    local px, pz = J.x + ux * u + nx * (off + trainHalf), J.z + uz * u + nz * (off + trainHalf)
                    if hasCrop(px, pz) then
                        return nil, string.format("culture sur la bande décalée de %.1f m vers le champ (%.0f m après l'entrée)", b, u)
                    end
                    u = u + 2
                end
            end
        else
            local hit, name, swing = ADHeaderFlow.backInTrainHit(t, job, lane, s, ADHeaderFlow.BACKIN_ROUTE_STEP, half)
            if hit and swing then
                -- le muret longe le chemin jusqu'à l'arrêt : le nez du tracteur le toucherait en partant
                return nil, string.format("champ fermé : objet fixe là où le nez du tracteur part au début de la marche arrière (%s)", tostring(name)), "closed"
            elseif hit then
                return nil, string.format("objet fixe sur le chemin après l'entrée (%s)", tostring(name))
            end
        end
        if s.reach < 2 or s.reach > ADHeaderFlow.BACKIN_MAX_REACH then
            return nil, string.format("remorque à reculer de %.0f m dans le champ", s.reach)
        end
        if s.stop + 1 > info.available then
            return nil, string.format("chemin trop court après l'entrée (%.0f m, il en faut %.0f)", info.available, s.stop + 1)
        end
        -- l'autre côté : le nez du tracteur y passe pendant la marche arrière, BACKIN_OTHER_MIN m depuis la ligne
        -- où il s'arrête (décalée de b vers le champ)
        -- (17/11) mesuré hors jeu : le nez passe à 5,1 m du milieu du chemin sans décalage, 3,6 m décalé de 1,5 m :
        -- BACKIN_OTHER_EXTRA m de plus que BACKIN_OTHER_MIN
        local extra = ADHeaderFlow.BACKIN_OTHER_EXTRA
        local reachOther = ADHeaderFlow.BACKIN_OTHER_MIN + extra - b
        if reachOther > 0.5 then
            for _, along in ipairs({ s.uQ - 6, s.uQ, s.uQ + ADHeaderFlow.BACKIN_START }) do
                if not isClear(J.x + ux * along, J.z + uz * along, -nx, -nz, reachOther) then
                    return nil, "pas assez de place de l'autre côté du chemin"
                end
            end
        end
        local otherHit, otherName = ADHeaderFlow.backInBandHit(t, job, lane, b - (ADHeaderFlow.BACKIN_OTHER_MIN + extra) / 2, s.uQ - 6,
            s.uQ + ADHeaderFlow.BACKIN_START, (ADHeaderFlow.BACKIN_OTHER_MIN + extra) / 2)
        if otherHit then
            return nil, string.format("objet fixe de l'autre côté du chemin, là où passe le nez du tracteur (%s)", tostring(otherName))
        end
        return s
    end
    local s, firstWhy, firstCode = nil, nil, nil
    for i, b in ipairs(biases) do
        local sb, whyB, codeB = tryBias(b)
        if sb ~= nil then
            if i > 1 then
                log("%s : décalé de %.1f m vers le champ (bande d'herbe jusqu'à la culture à %.1f m)", nameOf(t), b, edge)
            end
            s = sb
            break
        end
        log("%s : décalage de %.1f m vers le champ : non (%s)", nameOf(t), b, tostring(whyB))
        if b == 0 then
            firstWhy, firstCode = whyB, codeB
        elseif firstWhy == nil then
            firstWhy = whyB
        end
    end
    if s == nil then
        return nil, firstWhy, firstCode
    end
    local reach, qx, qz, uQ, uStop = s.reach, s.qx, s.qz, s.uQ, s.stop
    local bias = s.bias
    -- (16/11) entre le chemin et la place de la remorque reculée : un objet fixe (muret, clôture) ferme le champ
    local closed, closedName = ADHeaderFlow.backInSweepHit(t, job, { rig = rig, theta = theta, ux = ux, uz = uz, nx = nx, nz = nz,
        qx = qx, qz = qz, ax = ax, az = az, reach = reach })
    if not closed then
        closed, closedName = ADHeaderFlow.fixedHit(t, job, rootX, rootZ, tfx, tfz, trailerWidth / 2 + ADHeaderFlow.BACKIN_SWEEP_MARGIN,
            ((job.trailer.size ~= nil and job.trailer.size.length) or 12) / 2)
    end
    if closed then
        return nil, string.format("champ fermé : objet fixe entre le chemin et la place de la remorque (%s)", tostring(closedName)), "closed"
    end
    -- obstacle (arbre, clôture, bâtiment, véhicule) là où la remorque recule et finit, ou devant le cadre de la barre
    local trailerLength = (job.trailer.size ~= nil and job.trailer.size.length) or 12
    local hit = boxHit(t, (qx + axleX) / 2, (qz + axleZ) / 2, tfx, tfz, trailerWidth / 2 + ADHeaderFlow.BACKIN_OBSTACLE_MARGIN, reach / 2 + 1)
        or boxHit(t, rootX, rootZ, tfx, tfz, trailerWidth / 2 + ADHeaderFlow.BACKIN_OBSTACLE_MARGIN, trailerLength / 2)
        or boxHit(t, frameX + fx * (run / 2 + 0.5), frameZ + fz * (run / 2 + 0.5), fx, fz, rig.cw / 2 + ADHeaderFlow.BACKIN_OBSTACLE_MARGIN, run / 2)
    if hit then
        return nil, "obstacle dans l'entrée du champ (arbre, clôture, véhicule...)"
    end
    local plan = { j = info.j, jid = J.id, jx = J.x, jz = J.z, ux = ux, uz = uz, nx = nx, nz = nz, points = info.points, lengths = info.lengths,
        qx = qx, qz = qz, ax = ax, az = az, reach = reach, start = ADHeaderFlow.BACKIN_START, stop = uStop,
        frame = { x = frameX, y = groundY(frameX, frameZ), z = frameZ, dirX = fx, dirZ = fz }, past = uFrame - uE, depth = nFrame,
        edge = edge, before = before, rig = rig, entrance = { x = info.E.x, z = info.E.z }, bias = bias, shiftFrom = s.shiftFrom, shiftTo = s.shiftTo }
    -- la moissonneuse a sa courbe jusqu'au cadre prévu
    local laneC, laneWhy = ADHeaderFlow.backInLane(plan, plan.frame)
    if laneC == nil then
        return nil, laneWhy
    end
    plan.turn = laneC.turn
    -- (17/11, Champ 7) passage de la moissonneuse, du chemin jusque devant le cadre : pas d'objet fixe (poteau dans
    -- l'herbe du bord) ; sinon endroit plus loin le long du champ
    local hx, hz = plan.jx + plan.ux * laneC.handover, plan.jz + plan.uz * laneC.handover
    local curve = ADHeaderFlow.backInPath(laneC, hx, hz, plan.ux, plan.uz, plan.frame)
    if curve ~= nil then
        local cw = (rig.cw or 4) / 2 + ADHeaderFlow.BACKIN_OBSTACLE_MARGIN
        for k = 2, #curve do
            local p0, p1 = curve[k - 1], curve[k]
            local dx, dz = unit(p1.x - p0.x, p1.z - p0.z)
            if dx ~= nil then
                -- le point suivi de la moissonneuse et l'avant de sa caisse (cl / 2 m devant lui)
                local seg = MathUtil.vector2Length(p1.x - p0.x, p1.z - p0.z) / 2
                local q = (rig.cl or 10) / 4
                local mx, mz = (p0.x + p1.x) / 2, (p0.z + p1.z) / 2
                local hitC, nameC = ADHeaderFlow.fixedHit(t, job, mx + dx * q, mz + dz * q, dx, dz, cw, seg + q + 1)
                if hitC then
                    return nil, string.format("objet fixe (%s) sur le passage de la moissonneuse jusqu'au cadre", tostring(nameC))
                end
            end
        end
    end
    return plan
end

-- ------------------------------------------------------------------------------------------------------------
-- Tracteur : la route passe l'entrée, puis la marche arrière
-- ------------------------------------------------------------------------------------------------------------
-- la route du tracteur après l'entrée : dans l'axe du chemin, décalée peu à peu vers le champ, jusqu'au point d'arrêt.
-- (16/11) plan.routeFrom : m du chemin où elle commence (barre en travers du chemin : avant l'entrée)
function ADHeaderFlow.backInRoute(plan)
    local points = {}
    local function add(d)
        local side = 0
        if plan.bias > 0 then
            side = plan.bias * math.max(0, math.min(1, (d - plan.shiftFrom) / (plan.shiftTo - plan.shiftFrom)))
        end
        local x, z = plan.jx + plan.ux * d + plan.nx * side, plan.jz + plan.uz * d + plan.nz * side
        points[#points + 1] = { x = x, y = groundY(x, z), z = z, isPathFinderPoint = true }
    end
    local d = plan.routeFrom or ADHeaderFlow.BACKIN_ROUTE_STEP
    while d < plan.stop - 2 do
        add(d)
        d = d + ADHeaderFlow.BACKIN_ROUTE_STEP
    end
    add(plan.stop)
    return points
end
