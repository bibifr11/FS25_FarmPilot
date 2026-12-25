-- ============================================================================================================
-- FarmPilot : FieldParkModuleVerge.lua
-- Complément de FieldParkModule.lua : pas de place au champ, la benne libère le chemin.
--
-- Règles :
-- - elle se range sur le bas-côté du chemin par lequel elle arrive, à gauche ou à droite, tout l'attelage hors du
--   passage, au plus près de l'entrée (jamais à moins de ROADSIDE_MIN m, ni à plus de ROADSIDE_RANGE m) ;
-- - place libre seulement : pas d'arbre, de muret, de fossé, d'eau, de champ (le sien ou un voisin), pas devant un autre
--   chemin, sur une partie presque droite ; la remorque est suivie jusqu'à ce qu'elle soit hors du chemin ;
-- - aucun bas-côté libre : sur un chemin tertiaire près de l'entrée, assez long pour tout l'attelage. Elle bloque alors
--   ce chemin et les autres véhicules l'affichent (vehicle.ad.blocksRoad, ADTrafficYieldModule.getWaitInfo).
--
-- Le trajet parallèle est contrôlé avec les outils du croisement : isPathFree (TrafficYieldModuleObstacles.lua),
-- simulateTowed et pathPointAt (TrafficYieldModuleSpot.lua). Un seul essai par image (vergeStep).
--
-- Branché par : WaitForCallTaskVerge.lua (benne en route vers le champ, benne arrêtée sur le chemin).
-- ============================================================================================================
-- [FP-DEBUT benne-bord-du-chemin]
-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldPark.VERGE_STEP = 2                          -- m entre deux points du chemin relu
ADFieldPark.VERGE_LEAVE_STEP = 2                    -- points du chemin entre deux départs essayés
ADFieldPark.VERGE_GAPS = {2.5, 2.1}                 -- m libres entre l'axe du chemin et la benne rangée (le plus large d'abord)
ADFieldPark.VERGE_MARGIN = 0.2                      -- m ajoutés de chaque côté de l'attelage
ADFieldPark.VERGE_EXTRA = 3                         -- m roulés tout droit une fois la remorque hors du chemin
ADFieldPark.VERGE_FRONT = 2                         -- m libres devant le nez
ADFieldPark.VERGE_BEND = 25                         -- degrés : le chemin ne tourne pas plus le long de l'attelage rangé
ADFieldPark.VERGE_BEFORE = 4                        -- m au moins entre la benne et l'endroit où elle quitte le chemin
ADFieldPark.TERTIARY_BEND = 60                      -- degrés : virage le plus fort pour entrer sur le chemin tertiaire
ADFieldPark.TERTIARY_REAR = 3                       -- m au moins entre l'arrière de l'attelage et l'entrée du chemin tertiaire
ADFieldPark.TERTIARY_REAR_WANTED = 10               -- m, quand le chemin tertiaire est assez long
ADFieldPark.TERTIARY_DETOUR = 150                   -- m de route au plus pour aller sur le chemin tertiaire
ADFieldPark.TERTIARY_TRIES = 4                      -- trajets calculés au plus (tout est fait sur une image)

-- ------------------------------------------------------------------------------------------------------------
-- Le chemin devant la benne
-- ------------------------------------------------------------------------------------------------------------
-- points tous les VERGE_STEP m depuis la benne, avec leur direction lissée ; marks : les points d'origine et leur distance
local function readRoute(vehicle, wayPoints, index)
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local first = wayPoints[index]
    if first == nil then
        return nil
    end
    -- départ : la benne ramenée sur la ligne du chemin
    local previous = wayPoints[index - 1]
    if previous ~= nil then
        local sx, sz = first.x - previous.x, first.z - previous.z
        local l2 = sx * sx + sz * sz
        if l2 > 0.01 then
            local t = math.max(0, math.min(1, ((x - previous.x) * sx + (z - previous.z) * sz) / l2))
            x, z = previous.x + sx * t, previous.z + sz * t
        end
    end
    local line, marks = {{x = x, z = z, s = 0}}, {}
    local total = 0
    for i = index, #wayPoints do
        local wp, last = wayPoints[i], line[#line]
        local d = MathUtil.vector2Length(wp.x - last.x, wp.z - last.z)
        if d > 0.05 then
            total = total + d
            table.insert(line, {x = wp.x, z = wp.z, s = total})
        end
        table.insert(marks, {wp = wp, s = total})
    end
    if #line < 2 or total < 1 then
        return nil
    end
    local function at(s)
        s = math.max(0, math.min(total, s))
        for k = 1, #line - 1 do
            local a, b = line[k], line[k + 1]
            if s <= b.s or k == #line - 1 then
                local t = (s - a.s) / math.max(b.s - a.s, 0.001)
                return a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t
            end
        end
    end
    local route = {}
    local s = 0
    while s <= total do
        local px, pz = at(s)
        local ax, az = at(s - 4)
        local bx, bz = at(s + 4)
        local l = math.max(MathUtil.vector2Length(bx - ax, bz - az), 0.001)
        table.insert(route, {x = px, z = pz, s = s, dirX = (bx - ax) / l, dirZ = (bz - az) / l})
        s = s + ADFieldPark.VERGE_STEP
    end
    return route, marks, total
end

-- trajet parallèle au chemin depuis le point i : décalage progressif sur 'swerve' m, tout droit jusqu'à holdEnd, puis
-- retour vers le chemin (la benne doit pouvoir repartir). Mêmes champs que buildOffsetPath (croisement)
local function offsetPath(route, i, lateral, swerve, holdEnd, length)
    local points = {}
    local s0 = route[i].s
    for k = i, #route do
        local p = route[k]
        local s = p.s - s0
        if s > length + 0.01 then
            break
        end
        local ramp = math.min(1, s / swerve)
        if holdEnd ~= nil and s > holdEnd then
            ramp = math.max(0, 1 - (s - holdEnd) / swerve)
        end
        ramp = ramp * ramp * (3 - 2 * ramp)
        local offset = lateral * ramp
        table.insert(points, {x = p.x + p.dirZ * offset, z = p.z - p.dirX * offset, dirX = p.dirX, dirZ = p.dirZ, s = s, offset = offset})
    end
    return points
end

local function headingAt(path, s)
    local best = path[#path]
    for _, p in ipairs(path) do
        if p.s >= s then
            best = p
            break
        end
    end
    return best.dirX, best.dirZ
end

-- ------------------------------------------------------------------------------------------------------------
-- Recherche d'une place sur le bas-côté
-- ------------------------------------------------------------------------------------------------------------
-- wayPoints : le trajet jusqu'au point du champ (entrance), lu à partir de l'indice index
function ADFieldPark.newVergeSearch(vehicle, wayPoints, index, entrance, harvester)
    if vehicle == nil or wayPoints == nil or index == nil or entrance == nil then
        return nil
    end
    local route, marks, total = readRoute(vehicle, wayPoints, index)
    if route == nil then
        return nil
    end
    ADTrafficYieldModule.measureTrain(vehicle)
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local _, tractorLength = ADTrafficYieldModule.getUnitDimensions(vehicle)
    local width = ADTrafficYieldModule.getWidth(vehicle)
    local search = {
        vehicle = vehicle, harvester = harvester, entrance = {x = entrance.x, z = entrance.z}, route = route, marks = marks, total = total,
        front = front, rear = rear, length = front + rear, width = width, tractorLength = tractorLength,
        radius = math.max(8, AutoDrive.getDriverRadius(vehicle) or 0), towed = ADTrafficYieldModule.getTowedLength(vehicle), trail = math.max(0, rear - tractorLength / 2),
        gapIndex = 1, i = #route, side = 1, tried = 0, refused = {}
    }
    -- le côté de conduite d'abord, l'autre ensuite
    local drive = ADTrafficYieldModule.getSides()[1]
    search.sides = {drive, drive.sign < 0 and {name = "left", sign = 1} or {name = "right", sign = -1}}
    search.nearby = ADFieldPark.getWayPointsAround(entrance.x, entrance.z, total + search.length + 20)
    return search
end

-- distance de la benne le long du chemin relu (elle avance pendant la recherche)
function ADFieldPark.getVergeProgress(search)
    local x, _, z = ADTrafficYieldModule.getPosition(search.vehicle)
    local best, bestD = 0, math.huge
    for _, p in ipairs(search.route) do
        local d = MathUtil.vector2Length(p.x - x, p.z - z)
        if d < bestD then
            best, bestD = p.s + (x - p.x) * p.dirX + (z - p.z) * p.dirZ, d
        end
    end
    return best
end

-- l'emprise de l'attelage rangé laisse 'clear' m à tous les chemins autour (le sien compris)
local function isClearOfRoads(search, cx, cz, dx, dz, halfW, halfL, clear)
    local reach = halfL + 15
    for _, wp in ipairs(search.nearby) do
        if math.abs(wp.x - cx) < reach and math.abs(wp.z - cz) < reach then
            if ADFieldPark.distanceToFootprint(wp.x, wp.z, cx, cz, dx, dz, halfW, halfL) < clear then
                return false
            end
            for _, id in pairs(wp.out or {}) do
                local nb = ADGraphManager:getWayPointById(id)
                local l = nb ~= nil and MathUtil.vector2Length(nb.x - wp.x, nb.z - wp.z) or 0
                for along = 1, l, 1 do
                    if ADFieldPark.distanceToFootprint(wp.x + (nb.x - wp.x) * along / l, wp.z + (nb.z - wp.z) * along / l, cx, cz, dx, dz, halfW, halfL) < clear then
                        return false
                    end
                end
            end
        end
    end
    return true
end

-- un départ du chemin, un côté, un écart : la place, ou nil et la raison du refus
local function trySpot(search, i, side, gap)
    local vehicle = search.vehicle
    local module = vehicle.ad.trafficYieldModule
    local route = search.route
    local half = search.width / 2 + ADFieldPark.VERGE_MARGIN
    local lateral = side.sign * (gap + half)
    local left = search.total - route[i].s
    -- assez long pour le rayon de l'attelage (courbe la plus serrée du décalage : 6 x écart / longueur²)
    local swerve = math.max(8, search.trail, math.sqrt(6 * math.abs(lateral) * search.radius))
    local ahead = search.front + ADFieldPark.VERGE_FRONT
    local path = offsetPath(route, i, lateral, swerve, nil, left)
    if #path < 2 or path[#path].s < swerve + ahead then
        return nil, "trop court"
    end
    -- la remorque suit : là où le tracteur s'arrête, elle est hors du chemin
    local finalS = swerve
    if search.towed > 1 then
        finalS = ADTrafficYieldModule.simulateTowed(path, search.tractorLength / 2, search.towed, swerve, path[#path].s - ahead)
        if finalS == nil then
            return nil, "remorque pas hors du chemin"
        end
    end
    finalS = finalS + ADFieldPark.VERGE_EXTRA
    local holdEnd = finalS + ahead
    if path[#path].s < holdEnd then
        return nil, "trop court"
    end
    local noseX, noseZ = ADTrafficYieldModule.pathPointAt(path, finalS + search.front)
    if MathUtil.vector2Length(noseX - search.entrance.x, noseZ - search.entrance.z) < ADFieldPark.ROADSIDE_MIN then
        return nil, "trop pres de l'entree"
    end
    local endX, endZ = ADTrafficYieldModule.pathPointAt(path, finalS)
    if MathUtil.vector2Length(endX - search.entrance.x, endZ - search.entrance.z) > ADFieldPark.ROADSIDE_RANGE then
        return nil, "trop loin de l'entree"
    end
    -- presque droit le long de l'attelage et devant lui
    local tailS = math.max(0, finalS + search.front - search.length)
    local ax, az = headingAt(path, tailS)
    local limit = math.cos(math.rad(ADFieldPark.VERGE_BEND))
    for _, p in ipairs(path) do
        if p.s >= tailS and p.s <= holdEnd and p.dirX * ax + p.dirZ * az < limit then
            return nil, "virage"
        end
    end
    -- l'attelage rangé : ni sur la place d'un autre, ni sur un chemin
    local cx, cz = ADTrafficYieldModule.pathPointAt(path, finalS + search.front - search.length / 2)
    local tx, tz = ADTrafficYieldModule.pathPointAt(path, finalS)
    local bx, bz = ADTrafficYieldModule.pathPointAt(path, finalS + search.front - search.length)
    local l = math.max(MathUtil.vector2Length(tx - bx, tz - bz), 0.001)
    local dx, dz = (tx - bx) / l, (tz - bz) / l
    local halfL = search.length / 2 + 0.3
    if ADFieldPark.overlapsTakenSpot({vehicle = vehicle, halfW = half, halfL = halfL}, cx, cz, dx, dz) then
        return nil, "place prise"
    end
    if not isClearOfRoads(search, cx, cz, dx, dz, half, halfL, gap - 0.3) then
        return nil, "un chemin passe la"
    end
    -- jamais sur un champ, le sien ou un voisin
    local _, py = ADTrafficYieldModule.getPosition(vehicle)
    for _, p in ipairs(path) do
        if p.s <= holdEnd and math.abs(p.offset) > 0.3 then
            for _, a in ipairs({-half, 0, half}) do
                local fx, fz = p.x + p.dirZ * a, p.z - p.dirX * a
                if AutoDrive.checkIsOnField(fx, getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, fx, py, fz), fz) then
                    return nil, "champ"
                end
            end
        end
    end
    -- hauteur, pente, eau et obstacles, retour sur le chemin compris
    local whole = offsetPath(route, i, lateral, swerve, holdEnd, math.min(left, holdEnd + swerve))
    local free, _, why = module:isPathFree(whole, search.width, py, py)
    if not free then
        return nil, tostring(why or "?")
    end
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, tx, py, tz)
    return {
        x = tx, y = y, z = tz, dirX = dx, dirZ = dz, cx = cx, cz = cz, halfL = halfL,
        roadside = true, verge = true, harvester = search.harvester, entrance = search.entrance,
        distance = MathUtil.vector2Length(cx - search.entrance.x, cz - search.entrance.z),
        side = side.name, gap = gap, lateral = lateral, leaveS = route[i].s, finalS = finalS, path = path
    }
end

-- un essai par appel : nil = pas fini ; false = aucun bas-côté libre ; sinon la place, la plus proche de l'entrée
function ADFieldPark.vergeStep(search)
    if search.spot ~= nil then
        return search.spot
    end
    local progress = ADFieldPark.getVergeProgress(search) + ADFieldPark.VERGE_BEFORE
    while true do
        local gap = ADFieldPark.VERGE_GAPS[search.gapIndex]
        if gap == nil then
            search.spot = false
            return false
        end
        if search.i < 1 or search.route[search.i].s < progress then
            search.gapIndex = search.gapIndex + 1
            search.i, search.side = #search.route, 1
        else
            local spot, why = trySpot(search, search.i, search.sides[search.side], gap)
            local name = search.sides[search.side].name
            search.side = search.side + 1
            if search.side > #search.sides then
                search.side = 1
                search.i = search.i - ADFieldPark.VERGE_LEAVE_STEP
            end
            if spot ~= nil then
                search.spot = spot
                return spot
            end
            if why ~= "trop court" then
                search.tried = search.tried + 1
                -- la raison sans son chiffre, comptée par côté
                local key = (name == "left" and "gauche " or "droite ") .. (string.match(why, "^([^%(]-)%s*%([%d%.%-]+ m%)$") or why)
                search.refused[key] = (search.refused[key] or 0) + 1
                return nil
            end
        end
    end
end

-- les raisons de refus, pour le journal
function ADFieldPark.getVergeRefusals(search)
    local parts = {}
    for key, count in pairs(search.refused) do
        table.insert(parts, string.format("%s x%d", key, count))
    end
    table.sort(parts)
    return #parts > 0 and table.concat(parts, ", ") or "chemin trop court"
end

-- le trajet complet : le chemin jusqu'à l'endroit où elle le quitte, puis le bas-côté jusqu'à la place
function ADFieldPark.getVergeWayPoints(search, spot)
    local points = {}
    local progress = ADFieldPark.getVergeProgress(search)
    local function add(x, z)
        table.insert(points, {x = x, y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, spot.y, z), z = z, isPathFinderPoint = true})
    end
    -- le dernier point passé d'abord (setWayPoints vise le deuxième)
    for _, mark in ipairs(search.marks) do
        if mark.s <= progress + 1 then
            points[1] = mark.wp
        elseif mark.s < spot.leaveS - 1 then
            table.insert(points, mark.wp)
        end
    end
    for _, p in ipairs(spot.path) do
        if p.s < spot.finalS - 0.5 and p.s + spot.leaveS > progress + 1 then
            add(p.x, p.z)
        end
    end
    add(spot.x, spot.z)
    return points
end

-- ------------------------------------------------------------------------------------------------------------
-- Pas de bas-côté libre : un chemin tertiaire près de l'entrée
-- ------------------------------------------------------------------------------------------------------------
-- suit le chemin tertiaire depuis son entrée (junction) : la distance et les points, tant qu'il ne tourne pas trop
local function walkTertiary(junction, firstId, needed)
    local points, length = {}, 0
    local previous, current = junction, ADGraphManager:getWayPointById(firstId)
    while current ~= nil and ADDirtRoads.isDirt(current) and #points < 200 do
        length = length + MathUtil.vector2Length(current.x - previous.x, current.z - previous.z)
        table.insert(points, {wp = current, depth = length})
        if length >= needed then
            return points, length
        end
        local dx, dz = current.x - previous.x, current.z - previous.z
        local l = math.max(MathUtil.vector2Length(dx, dz), 0.001)
        local nextWp, best = nil, 0.5
        for _, id in pairs(current.out or {}) do
            local nb = id ~= previous.id and ADGraphManager:getWayPointById(id) or nil
            if nb ~= nil and ADDirtRoads.isDirt(nb) then
                local ex, ez = nb.x - current.x, nb.z - current.z
                local dot = (ex * dx + ez * dz) / (l * math.max(MathUtil.vector2Length(ex, ez), 0.001))
                if dot > best then
                    nextWp, best = nb, dot
                end
            end
        end
        previous, current = current, nextWp
    end
    return points, length
end

-- la place sur le chemin tertiaire le plus proche du point du champ : le trajet jusqu'à elle et le recul pour en sortir
function ADFieldPark.findTertiarySpot(vehicle, wayPoints, index, entrance, harvester)
    if ADDirtRoads == nil or ADDirtRoads.isDirt == nil or wayPoints == nil or wayPoints[index] == nil then
        return nil, "pas de trajet"
    end
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local halfL = (front + rear) / 2 + 0.3
    local halfW = ADTrafficYieldModule.getWidth(vehicle) / 2 + ADFieldPark.VERGE_MARGIN
    local needed = rear + ADFieldPark.TERTIARY_REAR
    local startId = wayPoints[index].id
    if startId == nil then
        return nil, "pas de trajet"
    end
    local why = "aucun chemin tertiaire a moins de " .. ADFieldPark.ROADSIDE_RANGE .. " m"
    local candidates = {}
    for _, junction in ipairs(ADFieldPark.getWayPointsAround(entrance.x, entrance.z, ADFieldPark.ROADSIDE_RANGE)) do
        if not ADDirtRoads.isDirt(junction) then
            for _, id in pairs(junction.out or {}) do
                if ADDirtRoads.isDirtId(id) then
                    local points, length = walkTertiary(junction, id, rear + ADFieldPark.TERTIARY_REAR_WANTED)
                    if length < needed then
                        why = string.format("chemin tertiaire trop court (%.0f m, il en faut %.0f)", length, needed)
                    else
                        table.insert(candidates, {points = points, length = length, junction = junction,
                            distance = MathUtil.vector2Length(junction.x - entrance.x, junction.z - entrance.z)})
                    end
                end
            end
        end
    end
    -- le plus proche du point du champ d'abord
    table.sort(candidates, function(a, b) return a.distance < b.distance end)
    local best = nil
    for n = 1, math.min(#candidates, ADFieldPark.TERTIARY_TRIES) do
        local c = candidates[n]
        local target = c.points[#c.points].wp
        local previous = #c.points > 1 and c.points[#c.points - 1].wp or c.junction
        local route = ADGraphManager:pathFromTo(startId, target.id, {}, vehicle)
        local total, bend = 0, 0
        for k = 2, #(route or {}) do
            local a, b, d = route[k - 1], route[k], route[k + 1]
            local l1 = MathUtil.vector2Length(b.x - a.x, b.z - a.z)
            total = total + l1
            if d ~= nil and (ADDirtRoads.isDirt(b) or ADDirtRoads.isDirt(d)) then
                local l2 = MathUtil.vector2Length(d.x - b.x, d.z - b.z)
                local dot = ((b.x - a.x) * (d.x - b.x) + (b.z - a.z) * (d.z - b.z)) / math.max(l1 * l2, 0.001)
                bend = math.max(bend, math.deg(math.acos(math.max(-1, math.min(1, dot)))))
            end
        end
        local l = math.max(MathUtil.vector2Length(target.x - previous.x, target.z - previous.z), 0.001)
        local dx, dz = (target.x - previous.x) / l, (target.z - previous.z) / l
        local cx, cz = target.x + dx * (front - halfL + 0.3), target.z + dz * (front - halfL + 0.3)
        if route == nil or #route < 2 or route[#route].id ~= target.id then
            why = "chemin tertiaire pas relie au trajet"
        elseif total > ADFieldPark.TERTIARY_DETOUR then
            why = string.format("chemin tertiaire trop loin (%.0f m)", total)
        elseif bend > ADFieldPark.TERTIARY_BEND then
            why = string.format("virage trop serre pour entrer sur le chemin tertiaire (%.0f deg)", bend)
        elseif ADFieldPark.overlapsTakenSpot({vehicle = vehicle, halfW = halfW, halfL = halfL}, cx, cz, dx, dz) then
            why = "chemin tertiaire deja pris"
        else
            best = {
                x = target.x, y = target.y, z = target.z, dirX = dx, dirZ = dz, cx = cx, cz = cz, halfL = halfL,
                roadside = true, tertiary = true, harvester = harvester, entrance = {x = entrance.x, z = entrance.z},
                distance = MathUtil.vector2Length(cx - entrance.x, cz - entrance.z), route = route, depth = c.length
            }
            break
        end
    end
    if best == nil then
        return nil, why
    end
    -- recul pour en sortir : le même trajet à l'envers, jusqu'à ce que le nez ait repassé l'entrée du chemin
    -- (points derrière la remorque seulement)
    best.back = {}
    best.backDistance = best.depth + front + ADFieldPark.TERTIARY_REAR
    local last, travelled, added = best, 0, 0
    for k = #best.route - 1, 1, -1 do
        local wp = best.route[k]
        travelled = travelled + MathUtil.vector2Length(wp.x - last.x, wp.z - last.z)
        last = wp
        if travelled > rear + 1 and travelled - added >= ADTrafficYieldModule.REVERSE_STEP then
            table.insert(best.back, {x = wp.x, y = wp.y, z = wp.z})
            added = travelled
            if travelled > best.backDistance + rear + 15 then
                break
            end
        end
    end
    return best
end

-- le trajet jusqu'à la place, virages redessinés comme pour toute route du réseau
function ADFieldPark.getTertiaryWayPoints(vehicle, spot)
    local drivePathModule = vehicle.ad.drivePathModule
    if drivePathModule.prepareRoute == nil then
        return spot.route
    end
    return drivePathModule:prepareRoute(spot.route, 3) or spot.route
end
-- [FP-FIN benne-bord-du-chemin]
