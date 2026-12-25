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
        if ADFieldParkMap.forgetOld ~= nil then
            ADFieldParkMap.forgetOld() -- [FP benne-recherche-etalee]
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

    -- [FP-DEBUT benne-recherche-etalee]
    -- 3. chemin par la carte jusqu'au début de la fin le long du bord (target = {x, y, z, dirX, dirZ})
    -- La recherche avance par morceaux, une part de chaque image (ADTrackMap.stepEnd) : la benne attend, le jeu continue.
    -- Une recherche faite (même départ, même arrivée) n'est jamais refaite.
    ADFieldParkMap.KEEP_MS = 5000   -- ms sans recherche : tout est oublié (le sol change)
    ADFieldParkMap.memos = {}       -- [benne] = ce qui a été lu et trouvé par sa recherche en cours

    -- appelé à chaque image par le scan (ADTrackMap.scanStep) : mémoire rendue après la recherche
    function ADFieldParkMap.forgetOld()
        local now = g_time or 0
        for v, m in pairs(ADFieldParkMap.memos) do
            if now - m.usedAt > ADFieldParkMap.KEEP_MS or now < m.usedAt then
                ADFieldParkMap.memos[v] = nil
            end
        end
    end

    local function memoOf(vehicle)
        local now = g_time or 0
        ADFieldParkMap.forgetOld()
        local memo = ADFieldParkMap.memos[vehicle]
        if memo == nil then
            memo = ADTrackMap.newMemo()
            memo.islands, memo.routes, memo.leads = {}, {}, {}
            ADFieldParkMap.memos[vehicle] = memo
        end
        memo.usedAt = now
        return memo
    end

    -- isPathClear se sert de ce que la recherche a déjà lu, pendant cette image seulement
    local function useMemo(memo)
        ADFieldPark.pathMemo, ADFieldPark.pathMemoAt = memo, g_time
    end

    local function samePose(ax, az, adx, adz, bx, bz, bdx, bdz)
        return math.abs(ax - bx) < 0.5 and math.abs(az - bz) < 0.5 and adx * bdx + adz * bdz > 0.998
    end

    local function newProbe(vehicle, pfm, x, z, rx, rz, target, halfW)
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
        -- [FP benne-trace-dans-culture] trace passée sur la culture debout : pas prise (le trajet entier serait refusé après)
        function probe:trackCropClear(a, b, field)
            return not ADTrackMap.standingOnTrack(a, b, math.max(1, halfW - 0.3), nil, field)
        end
        return probe
    end

    -- un morceau de la recherche e, jusqu'à l'heure stopAt (nil : jusqu'au bout) ; e.done quand elle est finie
    local function stepSearch(vehicle, memo, e, stopAt)
        local module = vehicle.ad.trafficYieldModule
        local done, route, why = e.probe:trackRoute(stopAt, memo)
        if not done then
            return
        end
        e.done, e.why = true, why
        if route == nil then
            module:log("field park: track map: %s", tostring(e.why))
            return
        end
        -- contrôle du trajet entier sur la largeur du train
        local blocked, bx, bz = ADFieldPark.isPathClear(vehicle, route, e.halfW, nil, false)
        if blocked ~= nil then
            module:log("field park: track map route refused (%s at x=%.0f z=%.0f)", tostring(blocked), bx or 0, bz or 0)
            e.why = "refuse, " .. tostring(blocked)
            return
        end
        e.route = route
    end

    -- avance la recherche vers target depuis start (nil : où est la benne) ; rend la recherche finie, nil si pas encore
    function ADFieldParkMap.advance(vehicle, target, start, stopAt)
        local pfm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.pathFinderModule or nil
        if pfm == nil or pfm.trackRoute == nil or target == nil or ADFieldParkMap.cropSetAt(target.x, target.z) == nil then
            return {done = true}
        end
        local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
        local rx, rz = ADTrafficYieldModule.getDirection(vehicle)
        if start ~= nil then
            x, z, rx, rz = start.x, start.z, start.dx, start.dz
        end
        local memo = memoOf(vehicle)
        local e = nil
        for _, r in ipairs(memo.routes) do
            if samePose(x, z, rx, rz, r.x, r.z, r.rx, r.rz) and samePose(target.x, target.z, target.dirX, target.dirZ, r.tx, r.tz, r.tdx, r.tdz) then
                e = r
                break
            end
        end
        if e == nil then
            local halfW = ADTrafficYieldModule.getWidth(vehicle) / 2 + 0.3
            e = {x = x, z = z, rx = rx, rz = rz, tx = target.x, tz = target.z, tdx = target.dirX, tdz = target.dirZ, halfW = halfW,
                probe = newProbe(vehicle, pfm, x, z, rx, rz, target, halfW), steps = 0, ms = 0, worst = 0}
            memo.routes[#memo.routes + 1] = e
        end
        if e.done then
            return e
        end
        local t0 = ADTrackMap.clockMs()
        useMemo(memo)
        local ok, err = pcall(stepSearch, vehicle, memo, e, stopAt)
        ADFieldPark.pathMemo = nil
        if not ok then
            e.done, e.route = true, nil
            vehicle.ad.trafficYieldModule:log("field park: track map: error %s", tostring(err))
        end
        local ms = ADTrackMap.clockMs() - t0
        e.steps, e.ms, e.worst = e.steps + 1, e.ms + ms, math.max(e.worst, ms)
        if not e.done then
            return nil
        end
        e.probe = nil
        print(string.format("[AD-File] %s: chemin vers la place %.0f,%.0f par la carte des passages : %s (%s), calcul %.0f ms sur %d image(s), %.1f ms au plus par image",
            tostring(vehicle:getName()), e.tx, e.tz, e.route ~= nil and "trouve" or "aucun", tostring(e.why), e.ms, e.steps, e.worst))
        return e
    end

    function ADFieldParkMap.route(vehicle, target, start)
        local e = ADFieldParkMap.advance(vehicle, target, start, nil)
        if e.route == nil then
            return nil
        end
        local route = {}
        for i, p in ipairs(e.route) do
            route[i] = {x = p.x, y = p.y, z = p.z, fpTrack = p.fpTrack}
        end
        return route
    end

    -- fin du chemin le long du bord : calculée une fois par place et par recherche
    local baseLeadIn = ADFieldPark.getLeadIn
    function ADFieldPark.getLeadIn(vehicle, spot)
        local memo = memoOf(vehicle)
        local lead = memo.leads[spot]
        if lead == nil then
            useMemo(memo)
            local target, points = baseLeadIn(vehicle, spot)
            ADFieldPark.pathMemo = nil
            lead = {target = target, points = points}
            memo.leads[spot] = lead
        end
        return lead.target, lead.points
    end

    -- les recherches dont le choix de la place spot a besoin : d'où est la benne (ou de origin), puis, backOff, après un
    -- petit recul (TURN_BACK_OFF). Une part à chaque image ; vrai quand elles sont faites, le choix les reprend toutes prêtes
    function ADFieldParkMap.ready(vehicle, spot, origin, backOff)
        if spot == nil or spot.roadside then
            return true
        end
        local target = ADFieldPark.getLeadIn(vehicle, spot)
        local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
        local dx, dz = ADTrafficYieldModule.getDirection(vehicle)
        if origin ~= nil then
            x, z, dx, dz = origin.x, origin.z, origin.dx, origin.dz
        end
        for k = 0, backOff and #ADFieldPark.TURN_BACK_OFF or 0 do
            local d = ADFieldPark.TURN_BACK_OFF[k] or 0
            local e = ADFieldParkMap.advance(vehicle, target, {x = x - dx * d, z = z - dz * d, dx = dx, dz = dz}, ADTrackMap.stepEnd())
            if e == nil then
                return false
            end
            if e.route ~= nil then
                return true
            end
        end
        return true
    end

    -- place cherchée depuis l'entrée (origin) : la recherche rend les places quand le chemin depuis l'entrée est connu
    -- (findWayFromEntrance), une place après l'autre
    local baseNewSearch = ADFieldPark.newSearch
    function ADFieldPark.newSearch(vehicle, origin, ...)
        local search = baseNewSearch(vehicle, origin, ...)
        search.fpOrigin = origin
        return search
    end

    local baseWay = ADFieldPark.findWayFromEntrance
    local baseSearchStep = ADFieldPark.searchStep
    function ADFieldPark.searchStep(search, ...)
        local way = search.fpWay
        if way == nil then
            local spots = baseSearchStep(search, ...)
            if spots == nil or #spots == 0 or search.fpOrigin == nil or search.chopper or search.waitSense then
                return spots
            end
            way = {spots = spots, index = 1}
            search.fpWay = way
        end
        local spot = way.index <= ADFieldPark.MAX_TRIES and way.spots[way.index] or nil
        if spot == nil then
            way.spots.fpWay = {}
            return way.spots
        end
        if not ADFieldParkMap.ready(search.vehicle, spot, search.fpOrigin, true) then
            return nil
        end
        local found, how = baseWay(search.vehicle, {spot}, search.fpOrigin)
        if found == nil then
            way.index = way.index + 1
            return nil
        end
        way.spots.fpWay = {index = way.index, how = how}
        return way.spots
    end

    function ADFieldPark.findWayFromEntrance(vehicle, spots, start)
        if spots.fpWay ~= nil then
            return spots.fpWay.index, spots.fpWay.how
        end
        return baseWay(vehicle, spots, start)
    end
    -- [FP-FIN benne-recherche-etalee]

    local baseApproach = ADFieldPark.findApproach
    function ADFieldPark.findApproach(vehicle, spot, start)
        if spot ~= nil and not spot.roadside and ADFieldPark.getLeadIn ~= nil then
            local target, leadIn = ADFieldPark.getLeadIn(vehicle, spot)
            local route = ADFieldParkMap.route(vehicle, target, start)
            if route ~= nil then
                return ADFieldPark.appendLeadIn(route, leadIn)
            end
        end
        useMemo(memoOf(vehicle)) -- [FP benne-recherche-etalee]
        local path = baseApproach(vehicle, spot, start)
        ADFieldPark.pathMemo = nil
        return path
    end

    local baseDirect = ADFieldPark.findDirectPath
    function ADFieldPark.findDirectPath(vehicle, spot, start)
        if spot ~= nil and not spot.roadside then
            local route = ADFieldParkMap.route(vehicle, spot, start)
            if route ~= nil then
                return route
            end
        end
        useMemo(memoOf(vehicle)) -- [FP benne-recherche-etalee]
        local path = baseDirect(vehicle, spot, start)
        ADFieldPark.pathMemo = nil
        return path
    end
end
-- [FP-FIN benne-stationnement-carte]
