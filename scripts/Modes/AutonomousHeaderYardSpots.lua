-- [morceau] Spots : recherche des places dans la cour. Suite de AutonomousHeaderYard.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderYard -- [morceau]
local toWorld, groundY, onField, laneSegments, laneDistance, nearestWayPointId = fpp.toWorld, fpp.groundY, fpp.onField, fpp.laneSegments, fpp.laneDistance, fpp.nearestWayPointId -- [morceau]

-- (27/12) unité gardée du calcul étalé de la recherche de place (AutonomousHeaderSpotSpread.lua) ; sans lui, appel direct
local function spreadCall(tag, fn, ...)
    if ADHeaderFlow.spreadCall ~= nil then
        return ADHeaderFlow.spreadCall(tag, fn, ...)
    end
    return fn(...)
end

-- le cadre (pose) regarde l'intérieur du champ à récolter : m entre lui et le bord du champ derrière lui ; nil, raison
local function fieldFacing(job, pose, minEdge)
    for _, a in ipairs(ADHeaderFlow.FIELD_AHEAD) do
        if not ADHeaderFlow.isTargetField(job, pose.x + pose.dirX * a, pose.z + pose.dirZ * a) then
            return nil, "cadre pas face au champ"
        end
    end
    local a = 0
    while a <= ADHeaderFlow.FIELD_EDGE_MAX do
        if not ADHeaderFlow.isTargetField(job, pose.x - pose.dirX * a, pose.z - pose.dirZ * a) then
            if a < (minEdge or 0) then
                return nil, "pas la place de tourner entre le bord du champ et la barre"
            end
            -- le bord du champ est-il bien d'équerre derrière le cadre ? même lecture FIELD_SKEW_SIDE m à gauche et à
            -- droite : l'écart entre les deux (m) dit de combien la remorque serait de biais par rapport au bord
            local side = {}
            for i, sign in ipairs({ -1, 1 }) do
                local sx, sz = pose.x - pose.dirZ * sign * ADHeaderFlow.FIELD_SKEW_SIDE, pose.z + pose.dirX * sign * ADHeaderFlow.FIELD_SKEW_SIDE
                local b = math.max(0, a - ADHeaderFlow.FIELD_SKEW_RANGE)
                side[i] = a + ADHeaderFlow.FIELD_SKEW_RANGE
                while b <= a + ADHeaderFlow.FIELD_SKEW_RANGE do
                    if not ADHeaderFlow.isTargetField(job, sx - pose.dirX * b, sz - pose.dirZ * b) then
                        side[i] = b
                        break
                    end
                    b = b + ADHeaderFlow.FIELD_EDGE_STEP
                end
            end
            return a, math.abs(side[1] - side[2])
        end
        a = a + ADHeaderFlow.FIELD_EDGE_STEP
    end
    return nil, "bord du champ trop loin derrière le cadre"
end

-- m au moins entre le cadre et le bord du champ derrière lui : la moissonneuse vient du chemin, fait son quart de
-- tour sur la terre du champ à récolter (un rayon) et se retrouve droite devant la barre, sans boucle
local function fieldMinEdge(job)
    local radius = 7
    if AutoDrive.getDriverRadius ~= nil and job.combine ~= nil then
        local ok, r = FarmPilotCall(AutoDrive.getDriverRadius, job.combine, true)
        if ok and type(r) == "number" and r > 0 then
            radius = r
        end
    end
    return ADHeaderFlow.fieldFrontDistance(job.combine) + radius + ADHeaderFlow.FIELD_TURN_ROOM
end

-- ------------------------------------------------------------------------------------------------------------
-- Une place : l'attelage entier hors de la route et hors des champs, côté de la barre dégagé
-- ------------------------------------------------------------------------------------------------------------
-- ok, raison
-- inField (26/11) : place dans le champ à récolter, sa terre et sa culture sont permises
local function trainFree(t, job, model, segs, x, z, dx, dz, inField)
    local halfW = ADHeaderFlow.YARD_HALF_WIDTH
    local front = ADHeaderFlow.YARD_FRONT
    local back = -model.length
    local prevH = nil
    local along = front
    while along >= back - 0.001 do
        local rowH = nil
        for _, across in ipairs({ -halfW, 0, halfW }) do
            local px, pz = toWorld(x, z, dx, dz, across, along)
            if not (inField and ADHeaderFlow.isTargetField(job, px, pz)) then
                if ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(px, pz) then
                    return false, "culture"
                end
                if onField(px, pz) and not ADHeaderFlow.isBareFieldOk(px, pz) then
                    return false, "champ"
                end
            end
            local h = groundY(px, pz)
            if ADHeaderFlow.isWater(px, pz, h) then
                return false, "eau"
            end
            if laneDistance(segs, px, pz) < ADHeaderFlow.YARD_LANE_CLEAR then
                return false, "route"
            end
            if across == 0 then
                rowH = h
            end
        end
        if prevH ~= nil and math.abs(rowH - prevH) > ADHeaderFlow.MAX_STEP_RISE then
            return false, "fossé ou talus"
        end
        prevH = rowH
        along = along - ADHeaderFlow.SAMPLE_STEP
    end
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield ~= nil and yield.overlapHit ~= nil then
        local cx, cz = toWorld(x, z, dx, dz, 0, (front + back) / 2)
        local ry = MathUtil.getYRotationFromDirection(dx, dz)
        local ignored = yield.overlapIgnoreVehicle
        yield.overlapIgnoreVehicle = job.header
        local hit = yield:overlapHit(cx, groundY(cx, cz) + 1.8, cz, ry, halfW, 1.5, (front - back) / 2)
        yield.overlapIgnoreVehicle = ignored
        if hit then
            return false, "obstacle"
        end
    end
    return true, nil
end

-- l'approche de la moissonneuse ne passe pas sur la terre d'un autre champ que celui à récolter
local function approachOnOtherField(job, pose)
    local width = ADHeaderFlow.DEFAULT_HEADER_WIDTH
    if job.header ~= nil and job.header.size ~= nil then
        local _, span = ADHeaderFlow.headerBox(job.header)
        width = span
    end
    local combine = job.combine
    local length = (combine ~= nil and combine.size ~= nil and combine.size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH
    local halfW = width / 2 + ADHeaderFlow.SIDE_MARGIN
    local depth = length + ADHeaderDropTask.APPROACH + ADHeaderFlow.SIDE_EXTRA
    if (job.inField or job.yardShort) and ADHeaderFlow.FIELD_FACING then
        depth = ADHeaderFlow.fieldSideDepth(combine)
    end
    local bx, bz = -pose.dirX, -pose.dirZ
    local along = 1
    while along <= depth do
        local across = -halfW
        while across <= halfW + 0.001 do
            local x, z = toWorld(pose.x, pose.z, bx, bz, across, along)
            if onField(x, z) and not (ADHeaderFlow.isTargetField ~= nil and ADHeaderFlow.isTargetField(job, x, z))
                and not ADHeaderFlow.isBareFieldOk(x, z) then
                return true
            end
            across = across + 4
        end
        along = along + 4
    end
    return false
end

-- (26/11 soir) place hors de la route : le tracteur a YARD_AHEAD m sans obstacle devant lui (il repart en marche
-- avant), et le côté du cadre reste libre remorque arrivée de biais de YARD_SKEW ° d'un côté ou de l'autre
local function yardLeaveOk(t, job, model, c)
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if ADHeaderFlow.YARD_AHEAD > 0 and yield ~= nil and yield.overlapHit ~= nil then
        local from = ADHeaderFlow.YARD_FRONT
        local mid = from + ADHeaderFlow.YARD_AHEAD / 2
        local x, z = toWorld(c.x, c.z, c.dx, c.dz, 0, mid)
        local ignored = yield.overlapIgnoreVehicle
        yield.overlapIgnoreVehicle = job.header
        local hit = yield:overlapHit(x, groundY(x, z) + 1.8, z, MathUtil.getYRotationFromDirection(c.dx, c.dz),
            ADHeaderFlow.YARD_HALF_WIDTH, 1.5, ADHeaderFlow.YARD_AHEAD / 2)
        yield.overlapIgnoreVehicle = ignored
        if hit then
            return false, "pas de sortie devant le tracteur"
        end
    end
    if ADHeaderFlow.YARD_SKEW > 0 then
        for _, sign in ipairs({ -1, 1 }) do
            local a = math.rad(ADHeaderFlow.YARD_SKEW) * sign
            local dx, dz = c.dx * math.cos(a) + c.dz * math.sin(a), c.dz * math.cos(a) - c.dx * math.sin(a)
            -- la remorque pivote autour de l'attelage : cadre prévu pour le tracteur tourné de cet angle, au même point
            local pose = ADHeaderFlow.predictPose(model, c.x, c.z, dx, dz)
            local ok, why = ADHeaderFlow.isSideFree(t, job.combine, job.header, pose, 0)
            if not ok then
                return false, tostring(why) .. " (remorque de biais)"
            end
        end
    end
    return true
end

-- (27/11) obstacle dans une boîte haute (0,3 m à YARD_TALL m) : voit aussi une serre par son toit quand la boîte est dedans
local function tallHit(t, job, x, z, ry, halfX, halfZ)
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield == nil or yield.overlapHit == nil then
        return false
    end
    local halfY = (ADHeaderFlow.YARD_TALL - 0.3) / 2
    local ignored = yield.overlapIgnoreVehicle
    yield.overlapIgnoreVehicle = job.header
    local hit = yield:overlapHit(x, groundY(x, z) + 0.3 + halfY, z, ry, halfX, halfY, halfZ)
    yield.overlapIgnoreVehicle = ignored
    return hit, yield.overlapHitName
end

-- (27/11) « axe d'abord » : devant le cadre (pose), YARD_AXIS m droits libres de la largeur de la moissonneuse, ou
-- jusqu'à la route d'où elle vient si elle est plus près : ni obstacle, ni culture, ni autre champ, ni eau.
-- ok, raison, longueur lue
function ADHeaderFlow.yardAxisOk(t, job, pose)
    if (ADHeaderFlow.YARD_AXIS or 0) <= 0 or pose == nil or pose.dirX == nil then
        return true, nil, 0
    end
    local bx, bz = -pose.dirX, -pose.dirZ
    local len = ADHeaderFlow.YARD_AXIS
    if ADHeaderFlow.yardRoadAlong ~= nil then
        local road = ADHeaderFlow.yardRoadAlong(pose.x, pose.z, bx, bz, len)
        if road ~= nil then
            len = math.max(road, ADHeaderFlow.fieldFrontDistance(job.combine) + 2)
        end
    end
    local width = (job.combine ~= nil and job.combine.size ~= nil and job.combine.size.width) or 4
    local halfW = width / 2 + ADHeaderFlow.YARD_AXIS_SIDE
    local along = 1
    while along <= len + 0.001 do
        for _, across in ipairs({ -halfW, 0, halfW }) do
            local x, z = toWorld(pose.x, pose.z, bx, bz, across, along)
            if ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z)
                and not (job.yardCropOk and ADHeaderFlow.isTargetField(job, x, z)) then
                return false, "axe : culture", along
            end
            if onField(x, z) and not ADHeaderFlow.isBareFieldOk(x, z) and not ADHeaderFlow.isTargetField(job, x, z) then
                return false, "axe : champ", along
            end
            if ADHeaderFlow.isWater(x, z, groundY(x, z)) then
                return false, "axe : eau", along
            end
        end
        along = along + 2
    end
    local cx, cz = toWorld(pose.x, pose.z, bx, bz, 0, (1 + len) / 2)
    local hit, name = tallHit(t, job, cx, cz, MathUtil.getYRotationFromDirection(bx, bz), halfW, (len - 1) / 2)
    if hit then
        return false, "axe : obstacle (" .. tostring(name or "?") .. ")", len
    end
    return true, nil, len
end

-- (27/11) ligne droite de fin de pose : m de ligne droite libres derrière la place (tracteur en x, z, cap dx, dz) pour
-- l'attelage entier, le plus long d'abord ; 0 : aucun (pose comme avant)
local function yardStraight(t, job, model, x, z, dx, dz)
    local range = ADHeaderFlow.YARD_STRAIGHT or {}
    if #range < 2 then
        return 0
    end
    local want = math.max(range[1], math.min(range[2], 2 * model.length))
    -- (27/11 essai 1.3.3.9 : 0 m partout, la ligne lue allait jusque dans la culture de l'autre côté du chemin) :
    -- le plus long d'abord, puis plus court, jamais moins d'une longueur d'attelage
    local tries = { want }
    for _, len in ipairs({ 28, 20, model.length }) do
        if len < tries[#tries] and len >= model.length then
            table.insert(tries, len)
        end
    end
    -- (27/11, essai 1.3.4.3 : (741,-89) cap 112°, 0 m : la ligne traversait le chemin jusqu'à la culture d'en face)
    -- le tracteur vient de la route : la ligne droite peut commencer sur elle, rien n'est lu au-delà
    local road = ADHeaderFlow.yardRoadAlong ~= nil and ADHeaderFlow.yardRoadAlong(x, z, -dx, -dz, tries[1] + model.length) or nil
    if road ~= nil and road < tries[1] then
        local roadTries = {}
        for _, len in ipairs(tries) do
            if len < road then
                table.insert(roadTries, len)
            end
        end
        table.insert(roadTries, 1, road)
        tries = roadTries
    end
    for _, len in ipairs(tries) do
        local far = len + model.length
        if road ~= nil then
            far = math.min(far, road)
        end
        local ok = true
        local along = model.length
        while ok and along <= far + 0.001 do
            for _, across in ipairs({ -ADHeaderFlow.YARD_HALF_WIDTH, 0, ADHeaderFlow.YARD_HALF_WIDTH }) do
                local px, pz = toWorld(x, z, dx, dz, across, -along)
                if (ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(px, pz))
                    or (onField(px, pz) and not ADHeaderFlow.isBareFieldOk(px, pz))
                    or ADHeaderFlow.isWater(px, pz, groundY(px, pz)) then
                    ok = false
                    break
                end
            end
            along = along + 2
        end
        if ok and far > model.length + 0.5 then
            local cx, cz = toWorld(x, z, dx, dz, 0, -(model.length + far) / 2)
            local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
            if yield ~= nil and yield.overlapHit ~= nil then
                local ignored = yield.overlapIgnoreVehicle
                yield.overlapIgnoreVehicle = job.header
                ok = not yield:overlapHit(cx, groundY(cx, cz) + 1.8, cz, MathUtil.getYRotationFromDirection(dx, dz),
                    ADHeaderFlow.YARD_HALF_WIDTH, 1.5, (far - model.length) / 2)
                yield.overlapIgnoreVehicle = ignored
            end
        end
        if ok then
            return len
        end
    end
    return 0
end

-- places hors de la route autour de (cx, cz) ; refDx, refDz : sens de la route en arrivant (nil : aucun)
-- { { x, z, dirX, dirZ, d }, ... } (vide : aucune) ; 2e valeur : raisons des refus comptées
-- (26/11) place dans le champ déjà essayée (job.rejected), FIELD_APART m autour
local function fieldRejected(job, x, z)
    for _, r in ipairs(job.rejected or {}) do
        if MathUtil.vector2Length(r.x - x, r.z - z) < ADHeaderFlow.FIELD_APART then
            return true
        end
    end
    return false
end

-- inField (26/11) : places dans le champ à récolter (le point suivi du tracteur dans ce champ)
function ADHeaderFlow.findYardSpots(t, job, cx, cz, refDx, refDz, inField)
    local spots, refused = {}, {}
    local model = ADHeaderFlow.trainModel(t, job.trailer, job.header)
    if model == nil then
        refused["attelage inconnu"] = 1
        return spots, refused
    end
    -- (26/11 soir) dans le champ : seulement les places où le cadre regarde l'intérieur du champ
    local facing = inField and ADHeaderFlow.FIELD_FACING and ADHeaderFlow.isTargetField ~= nil
    local radius = inField and (facing and ADHeaderFlow.FIELD_FACING_RADIUS or ADHeaderFlow.FIELD_RADIUS) or ADHeaderFlow.YARD_RADIUS
    local segs = spreadCall("routes", laneSegments, cx, cz, radius + model.length + 20)
    local minEdge = facing and fieldMinEdge(job) or 0
    local function refuse(why)
        why = tostring(why)
        refused[why] = (refused[why] or 0) + 1
    end
    -- (26/11) points du réseau autour de la recherche, lus une fois (le réseau entier n'est plus parcouru à chaque place)
    local around = nil
    local function nearId(x, z)
        if around == nil then
            around = {}
            local all = ADGraphManager.getWayPoints ~= nil and ADGraphManager:getWayPoints() or nil
            local reach = radius + model.length + 60
            for _, wp in pairs(all or {}) do
                if wp.x ~= nil and wp.id ~= nil and math.abs(wp.x - cx) <= reach and math.abs(wp.z - cz) <= reach then
                    around[#around + 1] = wp
                end
            end
        end
        local best, bestD = nil, math.huge
        for _, wp in ipairs(around) do
            local d = MathUtil.vector2Length(wp.x - x, wp.z - z)
            if d < bestD then
                best, bestD = wp.id, d
            end
        end
        return best or nearestWayPointId(x, z)
    end
    local candidates = {}
    local step = inField and ADHeaderFlow.FIELD_STEP or ADHeaderFlow.YARD_STEP
    local headings = inField and (facing and ADHeaderFlow.FIELD_FACING_HEADINGS or ADHeaderFlow.FIELD_HEADINGS) or ADHeaderFlow.YARD_HEADINGS
    local maxChecks = inField and ADHeaderFlow.FIELD_CHECKS or ADHeaderFlow.YARD_CHECKS
    -- le point suivi du tracteur : hors de tout champ et de la culture (place hors de la route), ou dans le champ à
    -- récolter (place dans le champ)
    local function startOk(px, pz)
        if inField then
            return ADHeaderFlow.isTargetField(job, px, pz)
        end
        return not (ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(px, pz))
            and (not onField(px, pz) or ADHeaderFlow.isBareFieldOk(px, pz))
    end
    -- (26/11 soir) place hors de la route : d'abord là où il y a le plus d'espace libre autour (ni culture ni champ
    -- interdit), pas seulement au plus près du bout. Distance de chaque case de la grille à la première case prise.
    local openAt = nil
    if not inField and ADHeaderFlow.YARD_OPEN_GAIN > 0 then
        local n = math.floor((radius + ADHeaderFlow.YARD_OPEN_MAX) / step)
        local big = ADHeaderFlow.YARD_OPEN_MAX
        -- (27/12) calcul étalé sur plusieurs images (ADHeaderFlow.spreadCall, AutonomousHeaderSpotSpread.lua) : la
        -- grille entière est une unité gardée, chaque rangée aussi
        local function openRow(i)
            local row = {}
            for j = -n, n do
                local ox, oz = cx + i * step, cz + j * step
                -- (27/11) les obstacles comptent aussi (serre vue par son toit), plus seulement la culture
                row[j] = (startOk(ox, oz) and not tallHit(t, job, ox, oz, 0, step / 2, step / 2)) and big or 0
            end
            return row
        end
        local function openGrid()
            local dist = {}
            for i = -n, n do
                dist[i] = spreadCall("rangee", openRow, i)
            end
            local diag = step * 1.4142
            local function relax(i, j, di, dj, cost)
                local row = dist[i + di]
                local v = row ~= nil and row[j + dj] or nil
                if v ~= nil and v + cost < dist[i][j] then
                    dist[i][j] = v + cost
                end
            end
            for i = -n, n do
                for j = -n, n do
                    relax(i, j, -1, 0, step); relax(i, j, 0, -1, step); relax(i, j, -1, -1, diag); relax(i, j, -1, 1, diag)
                end
            end
            for i = n, -n, -1 do
                for j = n, -n, -1 do
                    relax(i, j, 1, 0, step); relax(i, j, 0, 1, step); relax(i, j, 1, 1, diag); relax(i, j, 1, -1, diag)
                end
            end
            return dist
        end
        local dist = spreadCall("ouvert", openGrid)
        openAt = function(ox, oz)
            local row = dist[math.floor(ox / step + 0.5)]
            return row ~= nil and row[math.floor(oz / step + 0.5)] or 0
        end
    end
    local function column(rx)
        local list, colRefused = {}, {}
        local rz = -radius
        while rz <= radius do
            local d = MathUtil.vector2Length(rx, rz)
            local px, pz = cx + rx, cz + rz
            -- le point suivi du tracteur lui-même dans la culture, sur un champ ou sur la route : aucun cap ne va
            if d <= radius and startOk(px, pz) and laneDistance(segs, px, pz) >= ADHeaderFlow.YARD_LANE_CLEAR
                and not (inField and fieldRejected(job, px, pz)) then
                for k = 0, headings - 1 do
                    local a = 2 * math.pi * k / headings
                    local dx, dz = math.sin(a), math.cos(a)
                    local turn = 0
                    if refDx ~= nil then
                        turn = math.deg(math.acos(math.max(-1, math.min(1, dx * refDx + dz * refDz))))
                    end
                    local score = d + turn * ADHeaderFlow.YARD_TURN_COST
                    if openAt ~= nil then
                        score = score - openAt(rx, rz) * ADHeaderFlow.YARD_OPEN_GAIN
                    end
                    local keep = true
                    local axis = nil
                    if facing then
                        -- au plus près du bord du champ (le moins de culture écrasée), puis au plus près du bout de la route
                        -- (27/12) barre dans l'axe du chemin : la moissonneuse arrive tout droit, pas de quart de tour
                        local pose = ADHeaderFlow.predictPose(model, px, pz, dx, dz)
                        axis = ADHeaderFlow.fieldAxisScore ~= nil and ADHeaderFlow.fieldAxisScore(job, pose) or nil
                        local edge, whyNot = fieldFacing(job, pose, axis == nil and minEdge or 0)
                        if edge == nil then
                            keep = false
                            whyNot = tostring(whyNot)
                            colRefused[whyNot] = (colRefused[whyNot] or 0) + 1
                        else
                            score = axis or (edge + (whyNot or 0) * ADHeaderFlow.FIELD_SKEW_COST + d * ADHeaderFlow.FIELD_NEAR_COST + turn * 0.01)
                        end
                    end
                    if keep then
                        table.insert(list, { x = cx + rx, z = cz + rz, dx = dx, dz = dz, d = d, score = score, axis = axis ~= nil or nil })
                    end
                end
            end
            rz = rz + step
        end
        return list, colRefused
    end
    local function allCandidates()
        local all, allRefused = {}, {}
        local rx = -radius
        while rx <= radius do
            local list, colRefused = spreadCall("colonne", column, rx)
            for _, c in ipairs(list) do
                all[#all + 1] = c
            end
            for why, k in pairs(colRefused) do
                allRefused[why] = (allRefused[why] or 0) + k
            end
            rx = rx + step
        end
        table.sort(all, function(a, b) return a.score < b.score end)
        return all, allRefused
    end
    local allRefused
    candidates, allRefused = spreadCall("places", allCandidates)
    for why, k in pairs(allRefused) do
        refused[why] = (refused[why] or 0) + k
    end
    -- (27/12) le côté de la barre d'une place : une unité gardée du calcul étalé ; la place, ou nil et la raison
    local function sideCheck(c)
        local pose = ADHeaderFlow.predictPose(model, c.x, c.z, c.dx, c.dz)
        local ok, why = ADHeaderFlow.isSideFree(t, job.combine, job.header, pose, ADHeaderFlow.PREDICT_MARGIN)
        if ok and not inField then
            ok, why = yardLeaveOk(t, job, model, c)
        end
        if ok and not inField then
            ok, why = ADHeaderFlow.yardAxisOk(t, job, pose)
        end
        if ok and approachOnOtherField(job, pose) then
            ok, why = false, "autre champ"
        end
        if ok and ADHeaderFlow.afterPickupOk ~= nil then
            ok, why = ADHeaderFlow.afterPickupOk(t, job, pose, nil, nil, nil, ADHeaderFlow.PREDICT_MARGIN, nearId(pose.x, pose.z))
        end
        if ok then
            local sx, sz = c.x, c.z
            if facing then
                -- la grille est large (FIELD_STEP m) : la même place glissée vers le bord du champ, au plus
                -- près d'abord, tant que la moissonneuse garde la place de tourner
                local k = ADHeaderFlow.FIELD_STEP - 1
                while k >= 1 do
                    local nx, nz = c.x - pose.dirX * k, c.z - pose.dirZ * k
                    local near = ADHeaderFlow.predictPose(model, nx, nz, c.dx, c.dz)
                    if startOk(nx, nz) and fieldFacing(job, near, c.axis and 0 or minEdge) ~= nil
                        and (not c.axis or ADHeaderFlow.fieldAxisScore(job, near) ~= nil)
                        and trainFree(t, job, model, segs, nx, nz, c.dx, c.dz, inField)
                        and ADHeaderFlow.isSideFree(t, job.combine, job.header, near, ADHeaderFlow.PREDICT_MARGIN)
                        and not approachOnOtherField(job, near) then
                        sx, sz = nx, nz
                        break
                    end
                    k = k - 1
                end
            end
            local bdx, bdz, room, fit = c.dx, c.dz, nil, nil
            if not inField and #ADHeaderFlow.YARD_ROOM > 0 then
                -- (26/11 soir) même endroit, tous les caps : celui qui laisse le plus de place à la
                -- moissonneuse devant le cadre (largeur et profondeur), pas le premier qui passe
                local function roomOf(p)
                    local r = 0
                    for _, extra in ipairs(ADHeaderFlow.YARD_ROOM) do
                        if not ADHeaderFlow.isSideFree(t, job.combine, job.header, p, ADHeaderFlow.PREDICT_MARGIN + extra) then
                            break
                        end
                        r = extra
                    end
                    return r
                end
                -- la moissonneuse arrive par le réseau : le couloir devant le cadre doit déboucher sur une
                -- route, dans son sens, pour qu'elle se présente droit sans manœuvre
                local reach = ADHeaderFlow.fieldSideDepth(job.combine)
                local function alignOf(p)
                    local best = 0
                    for _, far in ipairs({ reach, reach + 8, reach + 16 }) do
                        local qx, qz = p.x - p.dirX * far, p.z - p.dirZ * far
                        local dist, ldx, ldz = laneDistance(segs, qx, qz)
                        if ldx ~= nil and dist < ADHeaderFlow.YARD_ALIGN_REACH then
                            local v = math.abs(ldx * p.dirX + ldz * p.dirZ) * (1 - dist / ADHeaderFlow.YARD_ALIGN_REACH)
                            best = math.max(best, v)
                        end
                    end
                    return best
                end
                room = roomOf(pose)
                fit = room + alignOf(pose) * ADHeaderFlow.YARD_ALIGN_GAIN
                -- (27/12) un cap = une unité gardée du calcul étalé : sa marge et son score, ou nil s'il ne passe pas
                local function headingFit(dx, dz)
                    local c2 = { x = c.x, z = c.z, dx = dx, dz = dz, d = c.d }
                    if trainFree(t, job, model, segs, c.x, c.z, dx, dz, inField) then
                        local p2 = ADHeaderFlow.predictPose(model, c.x, c.z, dx, dz)
                        if ADHeaderFlow.isSideFree(t, job.combine, job.header, p2, ADHeaderFlow.PREDICT_MARGIN)
                            and yardLeaveOk(t, job, model, c2) and not approachOnOtherField(job, p2)
                            and ADHeaderFlow.yardAxisOk(t, job, p2)
                            and (ADHeaderFlow.afterPickupOk == nil
                                or ADHeaderFlow.afterPickupOk(t, job, p2, nil, nil, nil, ADHeaderFlow.PREDICT_MARGIN, nearId(p2.x, p2.z))) then
                            local r = roomOf(p2)
                            return r, r + alignOf(p2) * ADHeaderFlow.YARD_ALIGN_GAIN
                        end
                    end
                    return nil, nil
                end
                for k = 0, headings - 1 do
                    local a = 2 * math.pi * k / headings
                    local dx, dz = math.sin(a), math.cos(a)
                    if (math.abs(dx - c.dx) > 0.01 or math.abs(dz - c.dz) > 0.01) then
                        local r, f = spreadCall("cap", headingFit, dx, dz)
                        if f ~= nil and f > fit + 0.01 then
                            bdx, bdz, room, fit = dx, dz, r, f
                        end
                    end
                end
            end
            local straight = (not inField) and yardStraight(t, job, model, sx, sz, bdx, bdz) or nil
            if room ~= nil and room <= 0 then
                -- (27/11) « 0 m de marge » : la moissonneuse n'a pas la place de manœuvrer, place refusée
                return nil, "côté de la barre : 0 m de marge pour la moissonneuse"
            end
            return { x = sx, z = sz, dirX = bdx, dirZ = bdz, d = c.d, room = room, fit = fit, straight = straight, axis = c.axis }
        end
        return nil, "côté de la barre : " .. tostring(why)
    end
    local checks = 0
    local tries = 0
    for _, c in ipairs(candidates) do
        local apart = true
        for _, s in ipairs(spots) do
            if MathUtil.vector2Length(s.x - c.x, s.z - c.z) < ADHeaderFlow.YARD_APART then
                apart = false
                break
            end
        end
        if apart then
            tries = tries + 1
            if inField and tries > ADHeaderFlow.FIELD_TRIES then
                break -- (26/11) calcul borné : une seule image du jeu
            end
            local ok, why = spreadCall("attelage", trainFree, t, job, model, segs, c.x, c.z, c.dx, c.dz, inField)
            if not ok then
                refuse(why)
            else
                checks = checks + 1
                if checks > maxChecks then
                    break
                end
                local spot, whyNot = spreadCall("cote", sideCheck, c)
                if spot == nil then
                    refuse(whyNot)
                else
                    spot.order = #spots
                    table.insert(spots, spot)
                    if #spots >= ADHeaderFlow.YARD_SPOTS * (spot.room ~= nil and 2 or 1) then
                        break
                    end
                end
            end
        end
    end
    -- hors de la route : d'abord la place qui laisse le plus de marge à la moissonneuse
    if not inField and #spots > 1 and spots[1].room ~= nil then
        table.sort(spots, function(a, b)
            local ka = a.d - a.room * ADHeaderFlow.YARD_FIT_GAIN - (a.fit - a.room)
            local kb = b.d - b.room * ADHeaderFlow.YARD_FIT_GAIN - (b.fit - b.room)
            -- (27/11) sans ligne droite de fin de pose, la remorque arrive de biais : ces places passent après
            ka = ka + ((a.straight or 1) > 0 and 0 or ADHeaderFlow.YARD_NO_STRAIGHT_COST)
            kb = kb + ((b.straight or 1) > 0 and 0 or ADHeaderFlow.YARD_NO_STRAIGHT_COST)
            if math.abs(ka - kb) > 0.01 then return ka < kb end
            return a.order < b.order
        end)
        while #spots > ADHeaderFlow.YARD_SPOTS do
            table.remove(spots)
        end
    end
    return spots, refused
end

local function refusedText(refused)
    local list = {}
    for why, n in pairs(refused or {}) do
        table.insert(list, { why = why, n = n })
    end
    table.sort(list, function(a, b) return a.n > b.n end)
    local parts = {}
    for i = 1, math.min(5, #list) do
        table.insert(parts, string.format("%s x%d", list[i].why, list[i].n))
    end
    return #parts > 0 and table.concat(parts, ", ") or "aucune place essayée"
end

local function spotsText(spots)
    local parts = {}
    for _, s in ipairs(spots) do
        table.insert(parts, string.format("(%.0f, %.0f) cap %.0f° à %.0f m%s", s.x, s.z, math.deg(math.atan2(s.dirX, s.dirZ)), s.d,
            (s.room ~= nil and string.format(", %d m de marge pour la moissonneuse, alignement %.0f", s.room, (s.fit or 0) - s.room) or "")
            .. (s.straight ~= nil and string.format(", fin de pose droite %d m", s.straight) or "")))
    end
    return table.concat(parts, " ; ")
end

-- le tracteur va aux places, une par une
local function startYardPlace(mode, job, spots)
    local t = mode.vehicle
    job.yardTried = true
    job.yardSpots = nil
    job.yardList = spots -- (27/11) gardées : si la place prise ne va pas une fois posée, les autres d'abord
    -- (27/11) trajet de la moissonneuse jusqu'au départ du plan calculé d'avance (AutonomousHeaderPlanStart.lua)
    job.accessPath = spots[1] ~= nil and spots[1].access or nil
    job.backIn = nil
    AutonomousMode.message(t, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerYard")
    mode.headerStage = "yard"
    local task = ADHeaderPlaceTask:new(t, job.combine, job.header, job.trailer, spots)
    -- le trajet de la moissonneuse suit la place que le tracteur essaie
    task.onSpot = function(spot)
        job.accessPath = spot.access
    end
    task.align = true -- (27/11) fin de pose alignée (ADHeaderPlaceTask:startAlign)
    -- (27/11, essai 1.3.4.4) point de la route quitté pour aller à la place : la sortie à vide y revient
    local rx, _, rz = getWorldTranslation(t.components[1].node)
    job.yardRoad = { x = rx, z = rz }
    task.job = job
    task.label = "va poser la remorque hors de la route"
    task.i18n = "$l10n_AD_task_autonomous_headerYard;"
    mode.headerTask = task
    t.ad.taskModule:addTask(task)
end

-- (27/11) d'abord le trajet de la moissonneuse jusqu'au départ du plan, place par place (AutonomousHeaderPlanStart.lua)
local function startYard(mode, job, spots)
    job.yardTried = true
    job.yardSpots = nil
    if ADHeaderFlow.startYardAccess ~= nil then
        local ok, started = FarmPilotCall(ADHeaderFlow.startYardAccess, mode, job, spots)
        if ok and started then
            return
        end
    end
    startYardPlace(mode, job, spots)
end
fpp.tallHit, fpp.refusedText, fpp.spotsText, fpp.startYardPlace, fpp.startYard = tallHit, refusedText, spotsText, startYardPlace, startYard -- [morceau]
