-- [morceau] Plan : calcul du recul depuis la route. Suite de AutonomousHeaderRoadBack.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderRoadBack -- [morceau]
local unit, dist, groundY, headerDims, jointAhead = fpp.unit, fpp.dist, fpp.groundY, fpp.headerDims, fpp.jointAhead -- [morceau]

local function hasCrop(x, z)
    return ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z) == true
end

-- sens du tronçon de route qui arrive au point i
local function heading(points, i)
    local k = i - 1
    while k >= 1 do
        local dx, dz = unit(points[i].x - points[k].x, points[i].z - points[k].z)
        if dx ~= nil then
            return dx, dz
        end
        k = k - 1
    end
    return nil
end

-- boîte (centre, sens, demi-largeur, demi-longueur), de 0,3 m à 3,3 m au-dessus du sol : quelque chose dedans ?
-- full = tout compte (véhicules aussi, sauf l'attelage du tracteur, la barre et la moissonneuse) ; sinon les
-- obstacles fixes seulement. 2e valeur : son nom
local function boxHit(t, job, cx, cz, dx, dz, halfWidth, halfLength, full)
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield == nil then
        return false
    end
    local y, ry = groundY(cx, cz) + 1.8, MathUtil.getYRotationFromDirection(dx, dz)
    if not full and yield.overlapHitStatic ~= nil then
        return yield:overlapHitStatic(cx, y, cz, ry, halfWidth, 1.5, halfLength) == true, yield.overlapHitName
    end
    if yield.overlapHit == nil then
        return false
    end
    local ignored, also = yield.overlapIgnoreVehicle, yield.overlapIgnoreAlso
    yield.overlapIgnoreVehicle, yield.overlapIgnoreAlso = job.header, job.combine
    local hit = yield:overlapHit(cx, y, cz, ry, halfWidth, 1.5, halfLength) == true
    yield.overlapIgnoreVehicle, yield.overlapIgnoreAlso = ignored, also
    return hit, yield.overlapHitName
end

-- ------------------------------------------------------------------------------------------------------------
-- Devant le cadre de la barre, sur la route : la place de la moissonneuse
-- ------------------------------------------------------------------------------------------------------------
-- hitch : le cadre (place, et dirX, dirZ vers la moissonneuse). ok, raison (« culture », « eau », « fossé ou
-- talus », « obstacle (nom) »). predicted : contrôle fait de loin (un peu plus large, obstacles fixes seulement)
function ADHeaderFlow.roadSideFree(t, job, hitch, predicted)
    if hitch == nil or hitch.dirX == nil then
        return false, "cadre de la barre introuvable"
    end
    local combine, header = job.combine, job.header
    local cw = (combine.size ~= nil and combine.size.width) or ADHeaderFlow.DEFAULT_COMBINE_WIDTH
    local dj = jointAhead(combine, header)
    local depth, span = headerDims(header)
    local extra = predicted and ADHeaderFlow.ROADBACK_PREDICT or 0
    local fx, fz = hitch.dirX, hitch.dirZ
    -- sol sous les roues de la moissonneuse : GIANTS, la gauche du cap (fx, fz) = (fz, -fx)
    local halfWheels = cw / 2 + ADHeaderFlow.ROADBACK_WHEEL_MARGIN + extra
    local reach = dj + ADHeaderFlow.ROADBACK_APPROACH
    local previous = nil
    local along = 1
    while along <= reach + 0.001 do
        local row = {}
        for i, across in ipairs({ -halfWheels, -halfWheels / 2, 0, halfWheels / 2, halfWheels }) do
            local x, z = hitch.x + fx * along + fz * across, hitch.z + fz * along - fx * across
            if hasCrop(x, z) then
                return false, "culture"
            end
            local h = groundY(x, z)
            if ADHeaderFlow.isWater(x, z, h) then
                return false, "eau"
            end
            if (row[i - 1] ~= nil and math.abs(h - row[i - 1]) > ADHeaderFlow.MAX_STEP_RISE)
                or (previous ~= nil and math.abs(h - previous[i]) > ADHeaderFlow.MAX_STEP_RISE) then
                return false, "fossé ou talus"
            end
            row[i] = h
        end
        previous = row
        along = along + ADHeaderFlow.SAMPLE_STEP
    end
    -- obstacles : la largeur de la barre là où la moissonneuse recule avec elle, puis sa propre largeur
    local headerReach = depth + ADHeaderFlow.ROADBACK_EXIT_MARGIN + 1.5
    local mid = (0.5 + headerReach) / 2
    local hit, name = boxHit(t, job, hitch.x + fx * mid, hitch.z + fz * mid, fx, fz, span / 2 + ADHeaderFlow.ROADBACK_HEADER_MARGIN + extra,
        (headerReach - 0.5) / 2, not predicted)
    if not hit and reach > headerReach then
        mid = (headerReach + reach) / 2
        hit, name = boxHit(t, job, hitch.x + fx * mid, hitch.z + fz * mid, fx, fz, halfWheels, (reach - headerReach) / 2, not predicted)
    end
    if hit then
        return false, string.format("obstacle (%s)", tostring(name or "?"))
    end
    return true, nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Le plan : le croisement, où la remorque finit, d'où le tracteur recule
-- ------------------------------------------------------------------------------------------------------------
-- dernier tronçon droit de la route (ROADBACK_BASE m au moins), qui finit à moins de ROADBACK_SPAN m du bout :
-- index de sa fin, index de son début, sens
local function lastStraight(points, current)
    local fromEnd = 0
    local j = #points
    while j >= 3 and j > (current or 1) and fromEnd <= ADHeaderFlow.ROADBACK_SPAN do
        local length = 0
        local k = j
        while k > 1 and length < ADHeaderFlow.ROADBACK_BASE do
            length = length + dist(points[k], points[k - 1])
            k = k - 1
        end
        if length >= ADHeaderFlow.ROADBACK_BASE then
            local ux, uz = unit(points[j].x - points[k].x, points[j].z - points[k].z)
            local straight = ux ~= nil
            if straight then
                for i = k + 1, j - 1 do
                    local ox, oz = points[i].x - points[j].x, points[i].z - points[j].z
                    if math.abs(ox * uz - oz * ux) > ADHeaderFlow.ROADBACK_CHORD_DEV then
                        straight = false
                        break
                    end
                end
            end
            if straight then
                return j, k, ux, uz
            end
        end
        fromEnd = fromEnd + dist(points[j], points[j - 1])
        j = j - 1
    end
    return nil
end

-- m de chemin droit après le point J de la route (le réseau qui continue dans l'axe), comptés depuis J
local function laneBeyond(J, prevId, ux, uz)
    local net = J.id ~= nil and ADGraphManager:getWayPointById(J.id) or nil
    if net == nil or ADHeaderFlow.backInLaneAhead == nil then
        return 0
    end
    local first, bestDot = nil, math.cos(math.rad(ADHeaderFlow.BACKIN_STRAIGHT))
    for _, id in ipairs(net.out or {}) do
        if id ~= prevId then
            local o = ADGraphManager:getWayPointById(id)
            local ox, oz
            if o ~= nil then
                ox, oz = unit(o.x - J.x, o.z - J.z)
            end
            if ox ~= nil and ox * ux + oz * uz >= bestDot then
                first, bestDot = o, ox * ux + oz * uz
            end
        end
    end
    if first == nil then
        return 0
    end
    local beyond = 0
    for _, p in ipairs(ADHeaderFlow.backInLaneAhead(net, first, ux, uz)) do
        local ox, oz = p.x - J.x, p.z - J.z
        if math.abs(ox * uz - oz * ux) > ADHeaderFlow.BACKIN_LANE_DEV then
            break
        end
        beyond = math.max(beyond, ox * ux + oz * uz)
    end
    return beyond
end

-- sur une route qui passe par le croisement : index du point où la moissonneuse s'arrête, en face du cadre (son
-- attelage à ROADBACK_KEEP m du croisement ; si la route tourne trop à cet endroit, le point droit le plus loin
-- qui la laisse à ROADBACK_KEEP_MIN m au moins) ; nil : la route n'y passe pas, ou elle n'y est pas droite
function ADHeaderFlow.roadBackCombineStop(plan, wayPoints, current)
    local n = wayPoints ~= nil and #wayPoints or 0
    local first = math.max(current or 1, 1)
    local best, bestD = nil, ADHeaderFlow.ROADBACK_CORNER
    for k = first, n do
        local d = MathUtil.vector2Length(wayPoints[k].x - plan.x, wayPoints[k].z - plan.z)
        if d < bestD then
            best, bestD = k, d
        end
    end
    if best == nil then
        return nil
    end
    local keepMin = plan.keep - ADHeaderFlow.ROADBACK_KEEP + ADHeaderFlow.ROADBACK_KEEP_MIN
    local closer = nil
    for k = best, first + 1, -1 do
        local p = wayPoints[k]
        local ox, oz = plan.x - p.x, plan.z - p.z
        local before = ox * plan.rx + oz * plan.rz
        if before >= keepMin then
            local dx, dz = heading(wayPoints, k)
            local straight = math.abs(ox * plan.rz - oz * plan.rx) <= ADHeaderFlow.ROADBACK_ROAD_SIDE and dx ~= nil
                and dx * plan.rx + dz * plan.rz >= math.cos(math.rad(ADHeaderFlow.ROADBACK_STOP_ANGLE))
            if before >= plan.keep then
                return straight and k or closer
            end
            if not straight then
                return closer
            end
            closer = k
        end
    end
    return closer
end

-- wayPoints : la route du tracteur vers le point du champ ; nil, raison quand le recul ne se fait pas ici
function ADHeaderFlow.roadBackPlan(t, job, wayPoints, current)
    local n = wayPoints ~= nil and #wayPoints or 0
    if n < 4 then
        return nil, "route trop courte"
    end
    local rig, why = ADHeaderFlow.backInRig(t, job)
    if rig == nil then
        return nil, why
    end
    -- 1) le chemin du champ : dernier tronçon droit de la route, remonté tant qu'elle reste dans son axe
    local j, a, ux, uz = lastStraight(wayPoints, current)
    if j == nil then
        return nil, "pas de chemin droit avant le champ"
    end
    local J = wayPoints[j]
    while a > 1 do
        local p = wayPoints[a - 1]
        local ox, oz = p.x - J.x, p.z - J.z
        if math.abs(ox * uz - oz * ux) > ADHeaderFlow.BACKIN_LANE_DEV or ox * ux + oz * uz > 0 then
            break
        end
        a = a - 1
    end
    local m = a - 1
    if m < 2 then
        return nil, "pas de croisement avant le chemin du champ"
    end
    if (current or 1) > a then
        return nil, "tracteur déjà sur le chemin du champ"
    end
    -- 2) la route avant le croisement : son sens là où elle est droite
    local rx, rz = heading(wayPoints, m)
    if rx == nil then
        return nil, "route inconnue avant le chemin"
    end
    local cosStraight = math.cos(math.rad(ADHeaderFlow.ROADBACK_ROAD_STRAIGHT))
    local steps = 0
    while m > 2 and steps < 4 do
        local px, pz = heading(wayPoints, m - 1)
        if px == nil or px * rx + pz * rz >= cosStraight then
            break
        end
        m = m - 1
        rx, rz = px, pz
        steps = steps + 1
    end
    local dot = rx * ux + rz * uz
    if math.abs(dot) > math.sin(math.rad(ADHeaderFlow.ROADBACK_SKEW)) then
        return nil, string.format("le chemin quitte la route à %.0f°", math.deg(math.acos(math.max(-1, math.min(1, dot)))))
    end
    -- 3) le croisement : l'axe du chemin coupe l'axe de la route
    local R = wayPoints[m]
    local s = ((R.x - J.x) * rz - (R.z - J.z) * rx) / (ux * rz - uz * rx)
    local X = { x = J.x + ux * s, z = J.z + uz * s }
    local laneJ = -s -- m du croisement au bout du tronçon droit, le long du chemin
    if laneJ <= 0 or dist(X, R) > ADHeaderFlow.ROADBACK_CORNER or dist(X, wayPoints[a]) > ADHeaderFlow.ROADBACK_CORNER then
        return nil, "virage trop large entre la route et le chemin"
    end
    local function along(p)
        return (p.x - X.x) * ux + (p.z - X.z) * uz
    end
    local toEnd = 0
    for k = a + 1, n do
        toEnd = toEnd + dist(wayPoints[k], wayPoints[k - 1])
    end
    if toEnd > ADHeaderFlow.ROADBACK_LANE_MAX then
        return nil, string.format("croisement trop loin du champ (%.0f m)", toEnd)
    end
    -- 4) le cadre de la barre regarde la route d'où vient la moissonneuse (remorque dans l'axe du chemin, l'avant
    -- vers le champ ; GIANTS : sa gauche = (uz, -ux))
    local lx, lz = uz, -ux
    local fx, fz = unit(rig.fdx * lx + rig.fdz * ux, rig.fdx * lz + rig.fdz * uz)
    if fx == nil or -(fx * rx + fz * rz) < math.cos(math.rad(ADHeaderFlow.ROADBACK_FACE)) then
        return nil, "le cadre de la barre ne regarde pas la route d'où vient la moissonneuse"
    end
    -- 5) la moissonneuse arrive par cette route, dans le même sens
    -- (le dernier point de la route avant le croisement peut être un point de virage redessiné, sans numéro : le
    -- point du réseau juste avant)
    local roadPoint = R
    local q = m
    while roadPoint.id == nil and q > 1 and m - q < 4 do
        q = q - 1
        roadPoint = wayPoints[q]
    end
    local route = roadPoint.id ~= nil and ADGraphManager:getPathTo(job.combine, roadPoint.id) or nil
    local rn = route ~= nil and #route or 0
    if rn < 2 or route[rn].id ~= roadPoint.id then
        return nil, "pas de route de la moissonneuse jusqu'au croisement"
    end
    local cx, cz = heading(route, rn)
    if cx == nil or cx * rx + cz * rz < math.cos(math.rad(ADHeaderFlow.ROADBACK_ARRIVE)) then
        return nil, "la moissonneuse arrive par un autre côté"
    end
    -- 6) où la remorque finit (le cadre sur l'axe de la route), d'où le tracteur recule
    local frameAt = ADHeaderFlow.ROADBACK_FRAME_AT
    local final = rig.dra + rig.rz - rig.hz + frameAt -- point suivi du tracteur, m après le croisement
    local laneEnd = laneJ + laneBeyond(J, wayPoints[j - 1].id, ux, uz)
    local back = math.min(ADHeaderFlow.ROADBACK_BACK, laneEnd - ADHeaderFlow.ROADBACK_END_MARGIN - final)
    if back < ADHeaderFlow.ROADBACK_BACK_MIN then
        return nil, string.format("chemin trop court après le croisement (%.0f m, il en faut %.0f)", laneEnd,
            final + ADHeaderFlow.ROADBACK_BACK_MIN + ADHeaderFlow.ROADBACK_END_MARGIN)
    end
    local stop = final + back
    local axleStop, axleEnd = stop - rig.dra, final - rig.dra
    if axleStop - along(wayPoints[a]) < ADHeaderFlow.ROADBACK_ALIGN then
        return nil, "virage trop près de l'endroit où le tracteur s'arrête"
    end
    local frame = { x = X.x + lx * rig.hx + ux * frameAt, z = X.z + lz * rig.hx + uz * frameAt, dirX = fx, dirZ = fz }
    frame.y = groundY(frame.x, frame.z)
    local plan = { x = X.x, z = X.z, ux = ux, uz = uz, rx = rx, rz = rz, m = m, a = a, j = j, stop = stop, final = final, back = back,
        axleStop = axleStop, axleEnd = axleEnd, frame = frame, rig = rig, keep = rig.dj + ADHeaderFlow.ROADBACK_KEEP,
        entrance = { x = wayPoints[n].x, z = wayPoints[n].z },
        roadId = roadPoint.id, -- dernier point du réseau avant le croisement (la moissonneuse y vient par le réseau : goToHeader)
        -- pour la tâche (Tasks/HeaderRoadBackTask.lua)
        qx = X.x, qz = X.z, start = axleStop, reach = back, frameAt = frameAt }
    -- 7) la moissonneuse s'arrêtera en face du cadre : la route y est droite
    local stopIndex = ADHeaderFlow.roadBackCombineStop(plan, wayPoints, 1)
    if stopIndex == nil then
        return nil, "route pas droite avant le croisement (la moissonneuse ne serait pas en face du cadre)"
    end
    -- 8) de l'autre côté de la route : la place de l'arrière de la remorque (et de la barre, aussi longue qu'elle)
    local trailer = job.trailer
    local trailerLength = (trailer.size ~= nil and trailer.size.length) or 12
    local trailerWidth = (trailer.size ~= nil and trailer.size.width) or 3
    local depth, span = headerDims(job.header)
    local rear = math.min(axleEnd - rig.rz - trailerLength / 2, frameAt - span / 2) - ADHeaderFlow.ROADBACK_REAR_MARGIN
    local half = math.max(trailerWidth / 2, math.abs(rig.hx), depth - math.abs(rig.hx)) + ADHeaderFlow.ROADBACK_REAR_SIDE
    local previous = nil
    local d = 1
    while d >= rear - 0.001 do
        local row = {}
        for i, across in ipairs({ -half, 0, half }) do
            local x, z = X.x + ux * d + lx * across, X.z + uz * d + lz * across
            if hasCrop(x, z) then
                return nil, "culture de l'autre côté de la route, là où la remorque recule"
            end
            local h = groundY(x, z)
            if ADHeaderFlow.isWater(x, z, h) then
                return nil, "eau de l'autre côté de la route, là où la remorque recule"
            end
            if previous ~= nil and math.abs(h - previous[i]) > ADHeaderFlow.MAX_STEP_RISE then
                return nil, "fossé ou talus de l'autre côté de la route, là où la remorque recule"
            end
            row[i] = h
        end
        previous = row
        d = d - 1
    end
    local mid = (1 + rear) / 2
    local hit, name = boxHit(t, job, X.x + ux * mid, X.z + uz * mid, ux, uz, half, (1 - rear) / 2, false)
    if hit then
        return nil, string.format("obstacle de l'autre côté de la route, là où la remorque recule (%s)", tostring(name or "?"))
    end
    -- 9) devant le cadre : la route libre pour la moissonneuse
    local ok, sideWhy = ADHeaderFlow.roadSideFree(t, job, frame, true)
    if not ok then
        return nil, string.format("devant le cadre de la barre, sur la route : %s", tostring(sideWhy))
    end
    -- 10) la route avec la barre, du croisement au champ
    if ADHeaderFlow.ROAD_CHECK and ADHeaderFlow.roadFits ~= nil and span > (ADHeaderFlow.ROAD_MIN_WIDTH or 4.5) then
        local from = m
        while from > 1 and (X.x - wayPoints[from - 1].x) * rx + (X.z - wayPoints[from - 1].z) * rz <= ADHeaderFlow.ROADBACK_ROAD_FROM do
            from = from - 1
        end
        local fits, ox, oz, obstacle = ADHeaderFlow.roadFits(t, job, wayPoints, from, n)
        if not fits then
            return nil, string.format("route trop étroite pour la barre du croisement au champ : %s en (%.0f, %.0f)", tostring(obstacle or "obstacle"), ox, oz)
        end
    end
    plan.rear = rear
    return plan
end

-- ------------------------------------------------------------------------------------------------------------
-- Tracteur : la route passe le croisement et suit le chemin jusqu'au point d'arrêt, puis le recul
-- ------------------------------------------------------------------------------------------------------------
-- la route du tracteur est coupée sur le chemin et prolongée dans son axe jusqu'au point d'où il recule
function ADHeaderFlow.roadBackRoute(plan, wayPoints)
    local function along(p)
        return (p.x - plan.x) * plan.ux + (p.z - plan.z) * plan.uz
    end
    local keep = plan.a
    for k = plan.a, plan.j do
        if along(wayPoints[k]) <= plan.stop - 2 then
            keep = k
        end
    end
    for k = #wayPoints, keep + 1, -1 do
        wayPoints[k] = nil
    end
    local function add(d)
        local x, z = plan.x + plan.ux * d, plan.z + plan.uz * d
        wayPoints[#wayPoints + 1] = { x = x, y = groundY(x, z), z = z, isPathFinderPoint = true }
    end
    local d = along(wayPoints[keep]) + ADHeaderFlow.ROADBACK_ROUTE_STEP
    while d < plan.stop - 2 do
        add(d)
        d = d + ADHeaderFlow.ROADBACK_ROUTE_STEP
    end
    add(plan.stop)
end
