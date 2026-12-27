-- [morceau] TurnWait : place d'attente pendant la manœuvre de la machine. Suite de CatchCombinePipeTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then CatchCombinePipeTask = nil end -- [morceau]
local fpp = FarmPilotParts.CatchCombinePipeTask -- [morceau]
local rowEnds = fpp.rowEnds -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT benne-attente-bout-demi-tour] (21/12, champ 56) arracheuse en demi-tour au bout de la ligne : la benne
-- loin d'elle (plus de TURN_WAIT_FAR) ne reste pas à l'autre bout ; elle va se garer sur le récolté, à côté du
-- début du rang suivant, du côté de la goulotte, hors du rang suivant et hors de la place du demi-tour, dans le
-- champ de la machine. Pas de place ou pas de trajet : attente sur place (comme avant). Benne à côté : inchangé.
-- Culture sur Strict (Moyen et Off inchangés) :
-- - rang où la goulotte est au-dessus de la culture (aucun vidage en roulant) : la place est au début du rang d'après, là
--   où la machine revient goulotte sur le récolté ; la benne y va dès ce rang (fpRowAheadWait) et y reste jusque-là ;
-- - pente régulière du champ permise (vu le 25/12 à 18:18:12 : 8,5 %, 1,25 m sous l'ensemble, 40 places refusées) ; talus
--   ou marche refusés ; écart avec la culture : celui des rangs à venir et de la manœuvre, pas celui d'une longue attente ;
-- - toutes les places du rayon sont regardées, étalées sur plusieurs images ;
-- - le trajet évite la place du demi-tour en cours, celle du suivant et le rang en cours.
-- ------------------------------------------------------------------------------------------------------------
CatchCombinePipeTask.TURN_WAIT_FAR = 30       -- m : au-delà, la benne va se garer près du rang suivant
CatchCombinePipeTask.TURN_WAIT_AHEAD = 25     -- m : place visée, le long du rang suivant après son début (hors du demi-tour)
CatchCombinePipeTask.TURN_WAIT_SIDE = 8       -- m : place visée, sur le côté de la goulotte
CatchCombinePipeTask.TURN_WAIT_ROW_GAP = 3.5  -- m : écart minimum entre la benne et le rang suivant
CatchCombinePipeTask.TURN_WAIT_TURN_GAP = 20  -- m : écart minimum entre la place et l'arracheuse qui tourne
CatchCombinePipeTask.TURN_WAIT_STOP_GAP = 12  -- m : en route, plus près de l'arracheuse en manoeuvre = arrêt (ne jamais la gêner)
CatchCombinePipeTask.TURN_WAIT_SEARCH = 32    -- m autour de la place visée
CatchCombinePipeTask.TURN_WAIT_TRIES = 40     -- places contrôlées au plus (Moyen et Off)
CatchCombinePipeTask.TURN_WAIT_LOOK = 40      -- places regardées par image (Strict)
CatchCombinePipeTask.TURN_WAIT_GROUND = 8     -- dont places lues au sol par image
CatchCombinePipeTask.TURN_WAIT_SLOPE = 0.2    -- pente entre deux points à 2 m environ : au-delà, talus ou marche
CatchCombinePipeTask.TURN_WAIT_CLEAR = 1      -- m sans culture debout autour de la place
CatchCombinePipeTask.TURN_WAIT_PIPE_GAP = 0.3 -- m entre le bout de la goulotte et la benne garée de ce côté
CatchCombinePipeTask.TURN_WAIT_LATER = 32     -- m : place visée après le début du rang d'après (la machine tourne à ce bout ensuite)
CatchCombinePipeTask.TURN_WAIT_LANE = 6.5     -- m entre l'axe du trajet et le rang en cours
CatchCombinePipeTask.TURN_WAIT_ON_CROP = 0.5  -- part de culture sous la goulotte le long du rang : au moins ça, pas de vidage
CatchCombinePipeTask.TURN_WAIT_CUT = 0.3      -- au plus ça : vidage en roulant

local function turnWaitName(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

local function turnWaitStrict(vehicle)
    return ADStrictCrop ~= nil and ADStrictCrop.applies ~= nil and ADStrictCrop.applies(vehicle) == true
end

-- part de culture debout sous la goulotte le long de ces points (side : 1 = à gauche) ; done : rang récolté d'ici là
local function cropUnderPipe(points, side, reach, done, half)
    local seen, crop = 0, 0
    for i = 2, #points do
        local a, b = points[i - 1], points[i]
        local l = MathUtil.vector2Length(b.x - a.x, b.z - a.z)
        if l > 0.5 then
            local ux, uz = (b.x - a.x) / l, (b.z - a.z) / l
            local x, z = (a.x + b.x) / 2 + uz * side * reach, (a.z + b.z) / 2 - ux * side * reach
            if done == nil or ADTrafficYieldModule.distanceToPolyline(done, x, z) > half then
                seen = seen + 1
                crop = crop + (ADFieldPark.hasGrowingCrop(x, z) and 1 or 0)
            end
        end
    end
    return seen > 0 and crop / seen or done ~= nil and 0 or 1
end

-- culture debout entre le rang et la place (du bord du rang au flanc de la benne) : la benne serait de l'autre côté de la culture
local function cropBetween(c, cx, cz, halfW)
    local far = math.abs((cx - c.p.x) * c.dz - (cz - c.p.z) * c.dx)
    local count = 0
    for d = c.half + 1, far - halfW, 2 do
        local x, z = cx - c.dz * c.side * (far - d), cz + c.dx * c.side * (far - d)
        if (c.now == nil or ADTrafficYieldModule.distanceToPolyline(c.now, x, z) > c.half) and ADFieldPark.hasGrowingCrop(x, z) then
            count = count + 1
        end
    end
    return count >= 2
end

-- places à chercher, dans l'ordre. Côté de la goulotte (fixe sur la machine) dans le sens du rang suivant d'abord, puis
-- l'autre côté, sur le récolté. Strict : avant elles, le début du rang d'après quand la goulotte est au-dessus de la culture
-- dans le rang suivant (ou en cours, hors du demi-tour : seulement celle-là) et sur le récolté dans celui d'après
local function turnWaitPlaces(vehicle, combine)
    local p1, dx, dz, row, i1 = CatchCombinePipeTask.fpNextRow(combine)
    if p1 == nil then
        return nil
    end
    local side = AutoDrive.getPipeSide(combine) == AutoDrive.CHASEPOS_RIGHT and -1 or 1
    local gap = CatchCombinePipeTask.TURN_WAIT_ROW_GAP
    if not turnWaitStrict(vehicle) then
        return {{p = p1, dx = dx, dz = dz, side = side, name = "cote goulotte", why = "cote goulotte : ", rows = {{row, gap}}},
            {p = p1, dx = dx, dz = dz, side = -side, name = "cote oppose a la goulotte", why = "autre cote : ", rows = {{row, gap}}}}
    end
    local list, plan = {}, ADFpHarvestSignals.taskOf(combine)
    local turning = ADFpHarvestSignals.rootTurn(combine)
    local ahead = CatchCombinePipeTask.TURN_ZONE_AHEAD
    local hx, _, hz = getWorldTranslation(combine.components[1].node)
    local mx, _, mz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1)
    local turn = turning and {{x = hx, z = hz}, {x = hx + mx * ahead, z = hz + mz * ahead}} or {} -- les deux points de fpTurnCrossed
    local half = (plan.geo ~= nil and tonumber(plan.geo.width) or 3) / 2 + 1 -- m autour de l'axe d'un rang, récoltés avec lui
    local reach = FieldWorkTaskPocketSense ~= nil and FieldWorkTaskPocketSense.pipe ~= nil and FieldWorkTaskPocketSense.pipe(plan).lateral or 5.5
    local first = turning and i1 or math.max(1, plan.idx or 1)
    local last, after = rowEnds(plan, turning and i1 or math.max(1, first - 1))
    if after ~= nil and last >= first then
        local now = turning and {} or {{x = hx, z = hz}}
        for i = first, last do
            now[#now + 1] = plan.wps[i]
        end
        local q, qx, qz, coming = CatchCombinePipeTask.fpNextRow(combine, after)
        list.crop, list.now = cropUnderPipe(now, side, reach) >= CatchCombinePipeTask.TURN_WAIT_ON_CROP, now
        if q ~= nil and list.crop
            and cropUnderPipe(coming, side, reach, now, half) <= CatchCombinePipeTask.TURN_WAIT_CUT then
            local a, b = plan.wps[last - 1] or plan.wps[last], plan.wps[last]
            local l = math.max(0.01, MathUtil.vector2Length(b.x - a.x, b.z - a.z))
            local ends = {{x = b.x, z = b.z}, {x = b.x + (b.x - a.x) / l * ahead, z = b.z + (b.z - a.z) / l * ahead}}
            list[1] = {p = q, dx = qx, dz = qz, side = side, ahead = CatchCombinePipeTask.TURN_WAIT_LATER, from = after, half = half, wps = plan.wps, turn = turn, ends = ends, now = now,
                name = "rang d'apres, cote goulotte", why = "rang d'apres, cote goulotte : ", rows = {{now, gap}, {coming, math.max(gap, reach + CatchCombinePipeTask.TURN_WAIT_PIPE_GAP)}}}
        end
    end
    if turning and list[1] == nil then -- [FP benne-attend-manoeuvre] goulotte sur la culture au rang suivant : jamais placée pour celui-là
        list[#list + 1] = {p = p1, dx = dx, dz = dz, side = side, half = half, turn = turn, name = "cote goulotte", why = "cote goulotte : ",
            rows = {{row, math.max(gap, reach + CatchCombinePipeTask.TURN_WAIT_PIPE_GAP)}}}
        list[#list + 1] = {p = p1, dx = dx, dz = dz, side = -side, half = half, turn = turn, name = "cote oppose a la goulotte", why = "autre cote : ", rows = {{row, gap}}}
    end
    return list
end

-- sol d'une attente courte (Strict) : les règles de ADFieldPark.isGroundFree, avec la pente locale au lieu du dénivelé sous
-- tout l'ensemble, et la culture debout à TURN_WAIT_CLEAR m au lieu de HARVESTER_CLEARANCE
local function turnWaitGround(area, cx, cz, dx, dz, halfW, halfL, roads, py)
    local Y, P = ADTrafficYieldModule, ADFieldPark
    local slope, clearance, savedArea, relaxed = Y.MAX_SLOPE_DIFF, P.HARVESTER_CLEARANCE, P.area, P.relaxed
    Y.MAX_SLOPE_DIFF, P.HARVESTER_CLEARANCE, P.area, P.relaxed = math.huge, CatchCombinePipeTask.TURN_WAIT_CLEAR, area, false
    local ok, h = pcall(P.isGroundFree, cx, cz, dx, dz, halfW, halfL, roads, py)
    Y.MAX_SLOPE_DIFF, P.HARVESTER_CLEARANCE, P.area, P.relaxed = slope, clearance, savedArea, relaxed
    if not ok then
        error(h, 0)
    end
    if h == nil then
        return nil
    end
    local n, before = math.ceil(halfL), {}
    local step, limit = 2 * halfL / n, CatchCombinePipeTask.TURN_WAIT_SLOPE
    for i = 0, n do
        local d, left = -halfL + step * i, nil
        for s = -1, 1 do
            local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, cx + dx * d + dz * s * halfW, py, cz + dz * d - dx * s * halfW)
            if (before[s] ~= nil and math.abs(y - before[s]) > limit * step) or (left ~= nil and math.abs(y - left) > limit * halfW) then
                P.reject = "talus"
                return nil
            end
            before[s], left = y, y
        end
    end
    return h
end

-- place d'attente, ou nil et la raison ; search : recherche étalée (Strict), nil sans raison = à continuer à l'image suivante
function CatchCombinePipeTask.fpFindTurnWaitSpot(vehicle, combine, search)
    local s = search or {}
    if s.list == nil then
        s.list, s.at, s.why = turnWaitPlaces(vehicle, combine), 1, {}
    end
    if s.list == nil then
        return nil, "rang suivant inconnu"
    end
    while s.list[s.at] ~= nil do
        local c = s.list[s.at]
        local spot, why = CatchCombinePipeTask.fpFindTurnWaitSpotSide(vehicle, combine, c, search ~= nil)
        if spot ~= nil then
            spot.side, spot.from, spot.wps, spot.ends, spot.now = c.name, c.from, c.wps, c.ends, c.now
            return spot
        end
        if why == nil then
            return nil
        end
        s.why[#s.why + 1] = c.why .. tostring(why)
        s.at = s.at + 1
    end
    return nil, table.concat(s.why, " ; ")
end

-- c : début du rang (p), son sens, le côté demandé, les rangs à garder libres (rows), les places de demi-tour (turn : en cours, ends : suivant) ;
-- spread : une part par image, reprise où elle en était (nil sans raison : pas finie)
function CatchCombinePipeTask.fpFindTurnWaitSpotSide(vehicle, combine, c, spread)
    local p1, dx, dz, side = c.p, c.dx, c.dz, c.side
    local strict = turnWaitStrict(vehicle)
    -- GIANTS local +x (left) of the heading is (dz, -dx)
    local ahead = c.ahead or CatchCombinePipeTask.TURN_WAIT_AHEAD
    local qx = p1.x + dx * ahead + dz * side * CatchCombinePipeTask.TURN_WAIT_SIDE
    local qz = p1.z + dz * ahead - dx * side * CatchCombinePipeTask.TURN_WAIT_SIDE
    local hx, _, hz = getWorldTranslation(combine.components[1].node)
    local area = ADFieldPark.getHarvesterArea(hx, hz)
    local halfW = ADTrafficYieldModule.getWidth(vehicle) / 2
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local halfL = (front + rear) / 2
    c.roads = c.roads or ADFieldPark.getWayPointsAround(qx, qz, CatchCombinePipeTask.TURN_WAIT_SEARCH + 40)
    c.refused = c.refused or {}
    local tries, looked, why = 0, 0, c.refused
    local function refuse(r)
        why[r] = (why[r] or 0) + 1
    end
    for radius = c.radius or 0, CatchCombinePipeTask.TURN_WAIT_SEARCH, 4 do
        local n = radius == 0 and 1 or math.max(8, math.floor(2 * math.pi * radius / 4))
        for k = c.radius == radius and c.k or 0, n - 1 do
            if spread and strict and (looked >= CatchCombinePipeTask.TURN_WAIT_LOOK or tries >= CatchCombinePipeTask.TURN_WAIT_GROUND) then
                c.radius, c.k = radius, k
                return nil
            end
            looked = looked + 1
            local a = 2 * math.pi * k / n
            local cx, cz = qx + math.sin(a) * radius, qz + math.cos(a) * radius
            local ok = true
            -- du côté demandé du rang suivant (left = (dz, -dx))
            if ((cx - p1.x) * dz - (cz - p1.z) * dx) * side < 1 then
                refuse("autre cote du rang")
                ok = false
            end
            if ok and area ~= nil and PathFinderModule ~= nil and PathFinderModule.isInFieldArea ~= nil and not PathFinderModule.isInFieldArea(area, cx, cz) then
                refuse("hors du champ de la machine")
                ok = false
            end
            if ok and not strict and ADFieldPark.distanceToFootprint(hx, hz, cx, cz, dx, dz, halfW, halfL) < CatchCombinePipeTask.TURN_WAIT_TURN_GAP then
                refuse("place du demi-tour")
                ok = false
            end
            for _, list in ipairs({c.turn or {}, c.ends or {}}) do
                for _, p in ipairs(list) do
                    if ok and ADFieldPark.distanceToFootprint(p.x, p.z, cx, cz, dx, dz, halfW, halfL) < CatchCombinePipeTask.TURN_ZONE + 1 then
                        refuse("place du demi-tour")
                        ok = false
                    end
                end
            end
            if ok and strict and cropBetween(c, cx, cz, halfW) then
                refuse("de l'autre cote de la culture")
                ok = false
            end
            for _, r in ipairs(ok and c.rows or {}) do
                for _, p in ipairs(ok and r[1] or {}) do
                    if ADFieldPark.distanceToFootprint(p.x, p.z, cx, cz, dx, dz, halfW, halfL) < r[2] then
                        refuse("rang suivant")
                        ok = false
                        break
                    end
                end
            end
            if ok then
                tries = tries + 1
                local py = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, cx, 0, cz)
                ADFieldPark.reject = nil
                local dist = MathUtil.vector2Length(cx - qx, cz - qz)
                if strict then
                    if turnWaitGround(area, cx, cz, dx, dz, halfW, halfL, c.roads, py) ~= nil then
                        -- place du tracteur : la remorque est derrière lui, l'ensemble tient dans la place contrôlée
                        return {x = cx + dx * (halfL - front), y = py, z = cz + dz * (halfL - front), dirX = dx, dirZ = dz, dist = dist}
                    end
                elseif ADFieldPark.isGroundFree(cx, cz, dx, dz, halfW, halfL, c.roads, py) ~= nil then
                    return {x = cx, y = py, z = cz, dirX = dx, dirZ = dz, dist = dist}
                end
                refuse(tostring(ADFieldPark.reject or "sol"))
                if not strict and tries >= CatchCombinePipeTask.TURN_WAIT_TRIES then
                    break
                end
            end
        end
        if not strict and tries >= CatchCombinePipeTask.TURN_WAIT_TRIES then
            break
        end
    end
    local parts = {}
    for r, c in pairs(why) do
        parts[#parts + 1] = string.format("%s %d", r, c)
    end
    return nil, "aucune place (" .. table.concat(parts, ", ") .. ")"
end

-- au début du demi-tour : benne loin -> trajet vers la place d'attente ; nil = attente sur place
function CatchCombinePipeTask.fpStartTurnWait(task)
    local vehicle, combine = task.vehicle, task.combine
    local ok, d = pcall(AutoDrive.getDistanceBetween, vehicle, combine)
    if not ok or d == nil or d <= CatchCombinePipeTask.TURN_WAIT_FAR then
        return nil
    end
    local w = {phase = "search", search = turnWaitStrict(vehicle) and {} or nil, d = d}
    CatchCombinePipeTask.fpSearchTurnWait(task, w)
    return w.phase ~= "hold" and w or nil
end

-- une part de la recherche ; place trouvée : calcul du trajet ; aucune : attente sur place
function CatchCombinePipeTask.fpSearchTurnWait(task, w)
    local vehicle, combine = task.vehicle, task.combine
    local okSpot, spot, why = pcall(CatchCombinePipeTask.fpFindTurnWaitSpot, vehicle, combine, w.search)
    if not okSpot then
        why, spot = tostring(spot), nil
    end
    if spot ~= nil then
        CatchCombinePipeTask.fpGoTurnWait(task, w, spot)
    elseif why ~= nil then
        w.phase = "hold"
        print(string.format("[AD-Fin] %s: %s en demi-tour, benne a %.0f m : pas de place d'attente au bout (%s), j'attends sur place",
            turnWaitName(vehicle), turnWaitName(combine), w.d, tostring(why)))
    end
end

-- trajet vers la place trouvée ; Strict : le calcul évite la place du demi-tour en cours, celle du suivant et le rang en cours
function CatchCombinePipeTask.fpGoTurnWait(task, w, spot)
    local vehicle, combine = task.vehicle, task.combine
    local turning = ADFpHarvestSignals.rootTurn(combine)
    print(string.format("[AD-Fin] %s: %s %s, benne a %.0f m : je vais me garer pres du rang suivant en %.0f,%.0f (%s, a %.0f m de la place visee)",
        turnWaitName(vehicle), turnWaitName(combine), turning and "en demi-tour" or "dans un rang goulotte au-dessus de la culture", w.d, spot.x, spot.z, tostring(spot.side), spot.dist))
    local pf = vehicle.ad.pathFinderModule
    pf:reset()
    if turnWaitStrict(vehicle) then
        local x, _, z = getWorldTranslation(vehicle.components[1].node)
        local zones = {}
        local function avoid(ax, az, radius) -- benne ou place déjà dedans : pas évitée, le trajet est contrôlé après
            if MathUtil.vector2Length(ax - x, az - z) > radius + 1 and MathUtil.vector2Length(ax - spot.x, az - spot.z) > radius then
                zones[#zones + 1] = {x = ax, z = az, radius = radius, byCenter = true}
            end
        end
        if turning then
            local hx, _, hz = getWorldTranslation(combine.components[1].node)
            local dx, _, dz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1)
            local ahead = CatchCombinePipeTask.TURN_ZONE_AHEAD
            for i = 0, 2 do -- elle avance encore de 20 m environ avant de tourner
                avoid(hx + dx * ahead * i, hz + dz * ahead * i, CatchCombinePipeTask.TURN_ZONE + 1)
            end
        end
        for _, p in ipairs(spot.ends or {}) do
            avoid(p.x, p.z, CatchCombinePipeTask.TURN_ZONE)
        end
        for _, p in ipairs(spot.now or {}) do -- un point tous les 4 m environ
            avoid(p.x, p.z, CatchCombinePipeTask.TURN_WAIT_LANE)
        end
        pf.blockedZones = #zones > 0 and zones or nil
        pf.fpTurnZones = pf.blockedZones -- [FP benne-rejoint-chaque-rang] valables le temps de cette manoeuvre seulement
    end
    pf:startPathPlanningTo({x = spot.x, y = spot.y, z = spot.z}, {x = spot.dirX, z = spot.dirZ})
    w.spot, w.phase, w.search = spot, "plan", nil
end

-- le trajet vers le début du rang d'après passe-t-il sur le rang en cours ou dans la place du demi-tour suivant ? distance et point
function CatchCombinePipeTask.fpAheadCrossed(vehicle, spot, points)
    local near, x, z = CatchCombinePipeTask.fpWayCrossed(vehicle, points, 1, CatchCombinePipeTask.TURN_ZONE - 1, function(px, pz)
        local d = math.huge
        for _, p in ipairs(spot.ends) do
            d = math.min(d, MathUtil.vector2Length(px - p.x, pz - p.z))
        end
        return d
    end)
    if near == nil and #spot.now > 1 then
        near, x, z = CatchCombinePipeTask.fpWayCrossed(vehicle, points, 1, CatchCombinePipeTask.TURN_WAIT_LANE - 0.5, function(px, pz)
            return ADTrafficYieldModule.distanceToPolyline(spot.now, px, pz)
        end)
    end
    return near, x, z
end

-- true quand la benne roule (ou calcule) vers sa place d'attente ; false = attente sur place
function CatchCombinePipeTask.fpUpdateTurnWait(task, dt)
    local w = task.fpTurnWait
    if w == nil or w.phase == "hold" then
        return false
    end
    local vehicle = task.vehicle
    if w.phase == "search" then
        CatchCombinePipeTask.fpSearchTurnWait(task, w)
        vehicle.ad.specialDrivingModule:stopVehicle()
        vehicle.ad.specialDrivingModule:update(dt)
        return true
    end
    -- en route vers le début du rang d'après pendant que la machine est encore dans son rang : elle n'est pas en manœuvre
    local turning = not CatchCombinePipeTask.fpWaitsAhead(w) or ADFpHarvestSignals.rootTurn(task.combine)
    if w.phase == "plan" then
        local pf = vehicle.ad.pathFinderModule
        if not pf:hasFinished() then
            pf:update(dt)
            vehicle.ad.specialDrivingModule:stopVehicle()
            vehicle.ad.specialDrivingModule:update(dt)
            return true
        end
        local path = pf:getPath()
        if path == nil or #path < 1 then
            w.phase = "hold"
            print(string.format("[AD-Fin] %s: pas de trajet vers la place d'attente %.0f,%.0f, j'attends sur place", turnWaitName(vehicle), w.spot.x, w.spot.z))
            return false
        end
        -- [FP benne-laisse-finir] jamais à travers la place du demi-tour
        local near, nx, nz
        if turning then
            near, nx, nz = CatchCombinePipeTask.fpTurnCrossed(vehicle, task.combine, path, 1)
        end
        if near == nil and CatchCombinePipeTask.fpWaitsAhead(w) then
            near, nx, nz = CatchCombinePipeTask.fpAheadCrossed(vehicle, w.spot, path)
            if near ~= nil then
                w.phase = "hold"
                print(string.format("[AD-Fin] %s: le trajet vers la place d'attente passe a %.0f m du rang ou du prochain demi-tour de %s (en %.0f,%.0f), pas pris", turnWaitName(vehicle),
                    near, turnWaitName(task.combine), nx, nz))
                return false
            end
        end
        if near ~= nil then
            w.phase = "hold"
            print(string.format("[AD-Fin] %s: le trajet vers la place d'attente passe a %.0f m de %s qui tourne (en %.0f,%.0f), j'attends sur place", turnWaitName(vehicle),
                near, turnWaitName(task.combine), nx, nz))
            return false
        end
        vehicle.ad.drivePathModule:setWayPoints(path)
        w.phase = "drive"
        return true
    end
    -- [FP benne-laisse-finir] relu en route : la machine a bougé
    if turning and (w.checkAt == nil or (g_time or 0) - w.checkAt >= CatchCombinePipeTask.TURN_CHECK) then
        w.checkAt = g_time or 0
        local points, index = vehicle.ad.drivePathModule:getWayPoints()
        local near, nx, nz = CatchCombinePipeTask.fpTurnCrossed(vehicle, task.combine, points, index)
        if near ~= nil then
            w.phase = "hold"
            print(string.format("[AD-Fin] %s: la suite de mon trajet passe a %.0f m de %s qui tourne (en %.0f,%.0f), je m'arrete et j'attends sur place", turnWaitName(vehicle),
                near, turnWaitName(task.combine), nx, nz))
            return false
        end
    end
    -- jamais dans la manoeuvre : trop près de l'arracheuse qui tourne, arrêt et attente sur place
    local okD, d = pcall(AutoDrive.getDistanceBetween, vehicle, task.combine)
    if turning and okD and d ~= nil and d < CatchCombinePipeTask.TURN_WAIT_STOP_GAP then
        w.phase = "hold"
        print(string.format("[AD-Fin] %s: a %.0f m de %s en manoeuvre, je m'arrete et j'attends sur place", turnWaitName(vehicle), d, turnWaitName(task.combine)))
        return false
    end
    if vehicle.ad.drivePathModule:isTargetReached() then
        w.phase, w.parked = "hold", CatchCombinePipeTask.fpWaitsAhead(w)
        print(string.format("[AD-Fin] %s: garee pres du rang suivant en %.0f,%.0f, j'attends que %s soit droite dans son rang",
            turnWaitName(vehicle), w.spot.x, w.spot.z, turnWaitName(task.combine)))
        return false
    end
    vehicle.ad.drivePathModule:update(dt)
    return true
end
-- [FP-FIN benne-attente-bout-demi-tour]

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT benne-laisse-finir] (24/12, champ 56, derniers bouts de rang) la benne ne gêne pas l'arracheuse qui manœuvre :
-- - aucun trajet à travers la place du demi-tour (vu à 12:14:21 et 12:15:17 : les deux arrêtées l'une devant l'autre) ;
-- - rang trop court pour qu'elle arrive avant le demi-tour suivant : elle attend sur place ;
-- - déjà trop près devant la machine qui tourne : elle recule une fois tout droit pour lui laisser la place ;
-- - tout le reste du champ tient dans la trémie : elle attend sur place la fin du champ (ADFpHarvestSignals.lastLoad).
-- Machine arrêtée qui attend une benne : elle vient comme avant.
-- ------------------------------------------------------------------------------------------------------------
CatchCombinePipeTask.TURN_CHECK = 500        -- ms entre deux lectures du trajet pendant le demi-tour
CatchCombinePipeTask.TURN_ZONE = 21.5        -- m : axe du trajet à moins de ça du milieu de la machine = dans la place du demi-tour
CatchCombinePipeTask.TURN_ZONE_AHEAD = 10    -- m : la même place, comptée aussi à partir de ce point devant elle

-- la suite du trajet passe-t-elle dans la place du demi-tour ? distance et point, sinon nil. Départ déjà dedans : permis
-- tant que le trajet s'en éloigne
function CatchCombinePipeTask.fpTurnCrossed(vehicle, combine, points, index)
    if points == nil or #points < 1 or combine == nil or combine.components == nil then
        return nil
    end
    local hx, _, hz = getWorldTranslation(combine.components[1].node)
    local dx, _, dz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1)
    local ahead = CatchCombinePipeTask.TURN_ZONE_AHEAD
    local function gap(x, z)
        return math.min(MathUtil.vector2Length(x - hx, z - hz), MathUtil.vector2Length(x - hx - dx * ahead, z - hz - dz * ahead))
    end
    return CatchCombinePipeTask.fpWayCrossed(vehicle, points, index, CatchCombinePipeTask.TURN_ZONE, gap)
end

-- premier point du trajet à moins de limit (distance gap(x, z)) ; départ déjà plus près : permis tant que le trajet s'en éloigne
function CatchCombinePipeTask.fpWayCrossed(vehicle, points, index, limit, gap)
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local last = gap(x, z)
    local inside = last < limit
    for i = math.max(1, index or 1), #points do
        local q = points[i]
        local n = math.max(1, math.ceil(MathUtil.vector2Length(q.x - x, q.z - z)))
        for k = 1, n do
            local px, pz = x + (q.x - x) * k / n, z + (q.z - z) * k / n
            local d = gap(px, pz)
            if d >= limit then
                inside = false
            elseif not inside or d < last - 0.2 then
                return d, px, pz
            end
            last = math.max(last, d)
        end
        x, z = q.x, q.z
    end
    return nil
end
fpp.turnWaitName, fpp.turnWaitStrict = turnWaitName, turnWaitStrict -- [morceau]
