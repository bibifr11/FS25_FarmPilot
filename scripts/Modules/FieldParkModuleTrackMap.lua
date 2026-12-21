-- [FP-DEBUT benne-stationnement-carte]
-- ============================================================================================================
-- FarmPilot : FieldParkModuleTrackMap.lua
-- Stationnement au champ avec la carte des passages (PathFinderModuleTrackMap.lua) :
--   1. recherche : une place dont l'emprise touche une case « culture » de la carte est refusée sans test de sol ;
--   2. culture à HARVESTER_CLEARANCE m : lue sur les cases « culture » de la carte (petites taches ignorées) au lieu
--      de relire le sol tous les 4 m ; le test d'obstacle et celui de la route restent ;
--   3. chemin vers la place : trajet par la carte essayé en premier (tour du champ compris), arrivée dans le sens de
--      la place, puis la fin le long du bord ; sinon le calcul habituel (le long du bord, courbe directe, grille).
-- Carte prise seulement quand un scan complet du champ existe ; sinon rien ne change.
-- Chargé après FieldParkModule*.lua et PathFinderModuleTrackMap.lua (register.lua).
-- ============================================================================================================
ADFieldParkMap = {}
ADFieldParkMap.ISLAND_NEIGHBOURS = 2 -- case « culture » comptée si au moins 2 de ses 8 voisines le sont aussi (tache < 10 m² ignorée)

local function fieldAt(x, z)
    if ADUnloaderOtherField ~= nil and ADUnloaderOtherField.fieldIdAt ~= nil and AutoDrive.checkIsOnField(x, 0, z) then
        local ok, id = pcall(ADUnloaderOtherField.fieldIdAt, x, z)
        if ok then return id end
    end
    return nil
end

-- cases « culture » du dernier scan complet (le scan en cours vide sa liste)
if ADTrackMap ~= nil and ADTrackMap.scanStep ~= nil then
    local baseScanStep = ADTrackMap.scanStep
    function ADTrackMap.scanStep(...)
        local r = baseScanStep(...)
        for _, scan in pairs(ADTrackMap.scans) do
            if scan.done and scan.cropSetPass ~= scan.pass then
                local set = {}
                for _, key in ipairs(scan.cropKeys) do
                    set[key] = true
                end
                scan.cropSet = set
                scan.cropSetPass = scan.pass
                ADFieldParkMap.markIslands(scan) -- [FP benne-ilots-carte]
            end
        end
        return r
    end
end

function ADFieldParkMap.cropSetAt(x, z)
    if ADTrackMap == nil then return nil end
    local field = fieldAt(x, z)
    local scan = field ~= nil and ADTrackMap.scans[field] or nil
    return scan ~= nil and scan.cropSet or nil
end

-- [FP-DEBUT benne-ilots-carte]
-- îlot oublié par la machine : tache de culture détachée de la culture du champ (8 voisines), plus petite que
-- ISLAND_SHARE de la plus grande tache du champ, ISLAND_MAX_AREA m² au plus et ISLAND_MAX_SIDE m de long au plus
-- (une bande restante en fin de récolte reste de la culture). Ses cases ne comptent pas comme culture (place, culture à 20 m).
ADFieldParkMap.ISLAND_SHARE = 0.1
ADFieldParkMap.ISLAND_MAX_AREA = 250 -- m² : au-delà, une tache est une bande restante (fin de récolte), pas un îlot
ADFieldParkMap.ISLAND_MAX_SIDE = 40  -- m : une bande restante est longue (rang), un îlot est court
function ADFieldParkMap.markIslands(scan)
    local set = scan.cropSet
    local seen, comps, biggest = {}, {}, 0
    for key, _ in pairs(set) do
        if not seen[key] then
            seen[key] = true
            local comp, head = {key}, 1
            while head <= #comp do
                local k = comp[head]
                head = head + 1
                for dx = -1, 1 do
                    for dz = -1, 1 do
                        local n = k + dx * 100000 + dz
                        if set[n] and not seen[n] then
                            seen[n] = true
                            comp[#comp + 1] = n
                        end
                    end
                end
            end
            comps[#comps + 1] = comp
            biggest = math.max(biggest, #comp)
        end
    end
    local islands, nIsl, nCells = {}, 0, 0
    for _, comp in ipairs(comps) do
        local c = ADTrackMap.SCAN_CELL
        local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
        for _, k in ipairs(comp) do
            local ix = math.floor(k / 100000 + 0.5)
            local iz = k - ix * 100000
            minX, maxX = math.min(minX, ix), math.max(maxX, ix)
            minZ, maxZ = math.min(minZ, iz), math.max(maxZ, iz)
        end
        local side = (math.max(maxX - minX, maxZ - minZ) + 1) * c
        if #comp < biggest * ADFieldParkMap.ISLAND_SHARE and #comp * c * c <= ADFieldParkMap.ISLAND_MAX_AREA
            and side <= ADFieldParkMap.ISLAND_MAX_SIDE then
            nIsl, nCells = nIsl + 1, nCells + #comp
            for _, k in ipairs(comp) do
                islands[k] = true
                set[k] = nil
            end
        end
    end
    scan.islandSet = islands
    print(string.format("[AD-Fin] carte des passages : %d ilot(s) oublie(s) ignore(s) (%d cases de %.0f m, plus grande tache %d cases)",
        nIsl, nCells, ADTrackMap.SCAN_CELL, biggest))
end

-- le test au sol des îlots (isCropIsland) suit la carte : une case d'îlot de la carte est un îlot
if ADFieldPark ~= nil and ADFieldPark.isCropIsland ~= nil then
    local baseIsCropIsland = ADFieldPark.isCropIsland
    function ADFieldPark.isCropIsland(fruitTypeIndex, x, z, cache)
        if ADTrackMap ~= nil and ADTrackMap.scans ~= nil then
            local field = fieldAt(x, z)
            local scan = field ~= nil and ADTrackMap.scans[field] or nil
            if scan ~= nil and scan.islandSet ~= nil then
                local c = ADTrackMap.SCAN_CELL
                if scan.islandSet[math.floor(x / c) * 100000 + math.floor(z / c)] then
                    return true
                end
            end
        end
        return baseIsCropIsland(fruitTypeIndex, x, z, cache)
    end
end
-- [FP-FIN benne-ilots-carte]

local function isCropCell(set, ix, iz)
    if not set[ix * 100000 + iz] then
        return false
    end
    local n = 0
    for dx = -1, 1 do
        for dz = -1, 1 do
            if (dx ~= 0 or dz ~= 0) and set[(ix + dx) * 100000 + iz + dz] then
                n = n + 1
                if n >= ADFieldParkMap.ISLAND_NEIGHBOURS then
                    return true
                end
            end
        end
    end
    return false
end

-- une case « culture » dans le rectangle (along ±L, across ±W) autour de la place
function ADFieldParkMap.cropInRect(set, cx, cz, dx, dz, W, L)
    local c = ADTrackMap.SCAN_CELL
    for along = -L, L, c do
        for across = -W, W, c do
            local x, z = cx + dz * across + dx * along, cz - dx * across + dz * along
            if isCropCell(set, math.floor(x / c), math.floor(z / c)) then
                return true, x, z
            end
        end
    end
    return false
end

if ADFieldPark ~= nil then
    -- 2. culture à HARVESTER_CLEARANCE m autour de la place
    local baseCropNearby = ADFieldPark.hasCropNearby
    function ADFieldPark.hasCropNearby(cx, cz, dx, dz, halfW, halfL)
        if not ADFieldPark.relaxed then
            local set = ADFieldParkMap.cropSetAt(cx, cz)
            if set ~= nil then
                local cl = ADFieldPark.HARVESTER_CLEARANCE
                return (ADFieldParkMap.cropInRect(set, cx, cz, dx, dz, halfW + cl, halfL + cl))
            end
        end
        return baseCropNearby(cx, cz, dx, dz, halfW, halfL)
    end

    -- 1. emprise sur une case « culture » : refus sans test de sol
    local baseGroundFree = ADFieldPark.isGroundFree
    function ADFieldPark.isGroundFree(cx, cz, dx, dz, halfW, halfL, nearbyWayPoints, py)
        if not ADFieldPark.relaxed then
            local set = ADFieldParkMap.cropSetAt(cx, cz)
            if set ~= nil then
                local hit, x, z = ADFieldParkMap.cropInRect(set, cx, cz, dx, dz, halfW, halfL)
                if hit then
                    ADFieldPark.reject = "crop (map)"
                    ADFieldPark.rejectX, ADFieldPark.rejectZ = x, z
                    return nil
                end
            end
        end
        return baseGroundFree(cx, cz, dx, dz, halfW, halfL, nearbyWayPoints, py)
    end

    -- 3. chemin par la carte jusqu'au début de la fin le long du bord (target = {x, y, z, dirX, dirZ})
    function ADFieldParkMap.route(vehicle, target, start)
        local pfm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.pathFinderModule or nil
        if pfm == nil or pfm.trackRoute == nil or target == nil or ADFieldParkMap.cropSetAt(target.x, target.z) == nil then
            return nil
        end
        local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
        local rx, rz = ADTrafficYieldModule.getDirection(vehicle)
        if start ~= nil then
            x, z, rx, rz = start.x, start.z, start.dx, start.dz
        end
        local halfW = ADTrafficYieldModule.getWidth(vehicle) / 2 + 0.3
        local probe = setmetatable({
            start = {x = x, z = z},
            target = {x = target.x, z = target.z},
            targetVector = {x = target.dirX, z = target.dirZ},
            realTurnRadius = AutoDrive.getDriverRadius ~= nil and AutoDrive.getDriverRadius(vehicle) or pfm.minTurnRadius or 9,
        }, {__index = pfm})
        function probe:getStartPose()
            return x, 0, z, rx, rz
        end
        -- tronçon hors trace : le contrôle du stationnement (culture, autre champ, herbe loin du bord, obstacle)
        function probe:isStretchClear(a, b)
            local l = math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
            local n = math.max(1, math.ceil(l))
            local pts = {}
            for k = 0, n do
                local px, pz = a.x + (b.x - a.x) * k / n, a.z + (b.z - a.z) * k / n
                pts[#pts + 1] = {x = px, y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, px, 1, pz), z = pz}
            end
            return ADFieldPark.isPathClear(vehicle, pts, halfW, nil, false) == nil
        end
        local ok, route, why = pcall(pfm.trackRoute, probe)
        if not ok or route == nil then
            vehicle.ad.trafficYieldModule:log("field park: track map: %s", ok and tostring(why) or ("error " .. tostring(route)))
            return nil
        end
        local blocked, bx, bz = ADFieldPark.isPathClear(vehicle, route, halfW, nil, false)
        if blocked ~= nil then
            vehicle.ad.trafficYieldModule:log("field park: track map route refused (%s at x=%.0f z=%.0f)", tostring(blocked), bx or 0, bz or 0)
            return nil
        end
        print(string.format("[AD-File] %s: trajet vers la place par la carte des passages (%s)", tostring(vehicle:getName()), tostring(why)))
        return route
    end

    local baseApproach = ADFieldPark.findApproach
    function ADFieldPark.findApproach(vehicle, spot, start)
        if spot ~= nil and not spot.roadside and ADFieldPark.getLeadIn ~= nil then
            local target, leadIn = ADFieldPark.getLeadIn(vehicle, spot)
            local route = ADFieldParkMap.route(vehicle, target, start)
            if route ~= nil then
                return ADFieldPark.appendLeadIn(route, leadIn)
            end
        end
        return baseApproach(vehicle, spot, start)
    end

    local baseDirect = ADFieldPark.findDirectPath
    function ADFieldPark.findDirectPath(vehicle, spot, start)
        if spot ~= nil and not spot.roadside then
            local route = ADFieldParkMap.route(vehicle, spot, start)
            if route ~= nil then
                return route
            end
        end
        return baseDirect(vehicle, spot, start)
    end
end
-- [FP-FIN benne-stationnement-carte]
