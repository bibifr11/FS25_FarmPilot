-- ============================================================================================================
-- FarmPilot : PathFinderModuleTrackMap.lua
-- [FP-DEBUT benne-carte-passages]
-- Carte des passages : la trace réelle des machines de récolte dans leur champ, gardée en mémoire, pour que la
-- benne aille à la goulotte en suivant le sol déjà récolté, sans calcul en grille.
--
-- Règle :
--   - enregistrement (toutes les RECORD_MS, à chaque image d'AutoDrive par refreshFieldMap) : machine de récolte
--     (spec_combine) qui avance (pas en marche arrière) sur un champ : un point tous les POINT_STEP m, avec sa largeur.
--     Marche arrière, arrêt de plus de GAP m ou changement de champ : la trace est coupée (nouvelle chaîne). Les
--     manœuvres en Y ne sont donc jamais dans la carte.
--   - trajet de la benne vers la goulotte (startPathPlanningToPipe, pas l'ensileuse) : départ de la benne -> point de
--     trace proche dans son axe -> traces (chaîne, ou saut vers une passe voisine en biais d'au plus LINK_ANGLE) ->
--     point de trace proche de la cible -> cible. Chaque virage respecte le rayon du train ; chaque tronçon est
--     contrôlé comme d'habitude (obstacle, culture, bord du champ : isStretchClear).
--   - trace dans la culture debout (machine passée outil levé, en manœuvre) : elle ne sert pas tant que la culture y est
--     (trackCropClear), la benne prend une autre trace ; un îlot oublié ne compte pas. Pas de contrôle quand le réglage
--     permet la culture, comme isStretchClear.
--   - pas pour la vigne (monde à part, fpSkipPlants) ni l'ensileuse. Trouvé : pris comme la courbe
--     directe (pas de grille). Pas trouvé : calcul habituel (grille), rien ne change.
--   - la carte de culture (PathFinderModuleCropMap.lua) reste le contrôle de la culture ; les capteurs restent.
--   - champ sans trace (nouvelle partie, rechargement, machine pas encore passée) : scan du champ de la cible, réparti
--     sur les images (SCAN_PER_FRAME cases de 2 m) : chaque case du contour est classée « culture » (debout) ou
--     « récolté » (sol du champ sans culture, sans obstacle dans la case : boîte de collision, véhicules ignorés).
--     Les cases récoltées deviennent des points de la carte (comme une trace). Puis le scan repasse toutes les
--     RESCAN_MS pour ajouter le sol récolté depuis (mise à jour permanente).
--   - pas sauvegardée : refaite au rechargement (scan + traces).
--   - version privée seulement (traces privées allumées, ADTraces.isOn) : la carte est écrite dans
--     logs_test/releves/carte_passages_champ<N>.csv (x;z;sorte : T trace, R récolté, C culture,
--     M machine, B benne, P place refusée sous le bras), au plus toutes les
--     DUMP_MS, pour la voir (image faite hors jeu). Rien chez les joueurs.
-- Logs : lignes [AD-Fin] (section bennes).
-- ============================================================================================================

ADTrackMap = ADTrackMap or {}
ADTrackMap.RECORD_MS = 500
ADTrackMap.POINT_STEP = 2       -- m entre deux points de trace
ADTrackMap.GAP = 10             -- m : plus loin que ça du dernier point = nouvelle chaîne
ADTrackMap.MAX_POINTS = 80000   -- par champ (traces + cases récoltées du scan)
ADTrackMap.HASH = 6             -- m : cases de recherche des points
ADTrackMap.JOIN_DIST = 25       -- m : départ / cible -> point de trace
ADTrackMap.JOIN_ANGLE = 35      -- deg entre l'axe du train et le tronçon de jonction
ADTrackMap.LINK_MIN, ADTrackMap.LINK_MAX = 6, 12 -- m : saut vers une passe voisine
ADTrackMap.LINK_ANGLE = 30      -- deg
ADTrackMap.LINK_SECTORS = 6     -- sauts gardés par point : le meilleur de chaque secteur de l'angle permis (tour du champ possible)
ADTrackMap.HEADING_BINS = 8     -- un point peut être revu dans un autre sens (tour du champ pour revenir derrière)
ADTrackMap.SCAN_CELL = 2        -- m : cases du scan
ADTrackMap.SCAN_PER_FRAME = 150 -- cases lues par image (petits PC)
ADTrackMap.RESCAN_MS = 30000    -- ms entre deux passages du scan sur un champ
ADTrackMap.DUMP_MS = 120000     -- ms entre deux écritures de la carte (version privée)
ADTrackMap.RADIUS_TOLERANCE = 0.85 -- rayon accepté : 85 % du rayon du train (la trace est celle d'une vraie machine)
ADTrackMap.MAX_EXPAND = 12000   -- noeuds visités au plus par trajet (petits PC)
ADTrackMap.MIN_ROUTE = 15       -- m : plus court, la courbe directe suffit
ADTrackMap.MAX_CHECKS = 1500    -- contrôles de tronçon (boîtes de collision) au plus par trajet (petits PC)

ADTrackMap.fields = {}          -- [champ] = {points = {}, hash = {}, count = n}
ADTrackMap.last = {}            -- [machine] = {field, index, x, z}
ADTrackMap.recordAt = -math.huge

local function fieldAt(x, z)
    if ADUnloaderOtherField ~= nil and ADUnloaderOtherField.fieldIdAt ~= nil and AutoDrive.checkIsOnField(x, 0, z) then
        local ok, id = pcall(ADUnloaderOtherField.fieldIdAt, x, z)
        if ok then return id end
    end
    return nil
end

local function hashKey(x, z)
    return math.floor(x / ADTrackMap.HASH) * 100000 + math.floor(z / ADTrackMap.HASH)
end

local function angleBetween(ax, az, bx, bz)
    local la, lb = math.sqrt(ax * ax + az * az), math.sqrt(bx * bx + bz * bz)
    if la < 0.01 or lb < 0.01 then return 0 end
    local c = math.max(-1, math.min(1, (ax * bx + az * bz) / (la * lb)))
    return math.acos(c)
end

-- ------------------------------------------------------------------------------------------------------------
-- Enregistrement des traces
-- ------------------------------------------------------------------------------------------------------------
function ADTrackMap.addPoint(harvester, field, x, z, width)
    local map = ADTrackMap.fields[field]
    if map == nil then
        map = {points = {}, hash = {}, count = 0}
        ADTrackMap.fields[field] = map
        print(string.format("[AD-Fin] carte des passages : champ %s, premiere trace (%s)", tostring(field), tostring(harvester:getName())))
    end
    if map.count >= ADTrackMap.MAX_POINTS then
        return nil
    end
    local last = ADTrackMap.last[harvester]
    local prev = nil
    if last ~= nil and last.field == field then
        local d = math.sqrt((x - last.x) ^ 2 + (z - last.z) ^ 2)
        if d < ADTrackMap.POINT_STEP then
            return last.index
        end
        if d <= ADTrackMap.GAP then
            prev = last.index
        end
    end
    map.count = map.count + 1
    local p = {x = x, z = z, w = width, prev = prev, next = nil}
    map.points[map.count] = p
    if prev ~= nil then
        map.points[prev].next = map.count
    end
    local key = hashKey(x, z)
    local bucket = map.hash[key]
    if bucket == nil then
        bucket = {}
        map.hash[key] = bucket
    end
    bucket[#bucket + 1] = map.count
    ADTrackMap.last[harvester] = {field = field, index = map.count, x = x, z = z}
    return map.count
end

-- point du scan (case récoltée) : pas de chaîne
function ADTrackMap.addScanPoint(field, x, z)
    local map = ADTrackMap.fields[field]
    if map == nil then
        map = {points = {}, hash = {}, count = 0}
        ADTrackMap.fields[field] = map
    end
    if map.count >= ADTrackMap.MAX_POINTS then
        return
    end
    map.count = map.count + 1
    map.points[map.count] = {x = x, z = z, w = ADTrackMap.SCAN_CELL, scan = true}
    local key = hashKey(x, z)
    local bucket = map.hash[key]
    if bucket == nil then
        bucket = {}
        map.hash[key] = bucket
    end
    bucket[#bucket + 1] = map.count
end

-- ------------------------------------------------------------------------------------------------------------
-- Scan du champ : culture / récolté
-- ------------------------------------------------------------------------------------------------------------
ADTrackMap.scans = {}  -- [champ] = {outline, ix, iz, minIx, maxIx, minIz, maxIz, done, at, harvested = {}, crop = n, ok = n}

function ADTrackMap.scanHit(_, transformId)
    if transformId ~= 0 and g_currentMission ~= nil and transformId ~= g_currentMission.terrainRootNode then
        local object = g_currentMission.getNodeObject ~= nil and g_currentMission:getNodeObject(transformId) or nil
        if object == nil or object.rootVehicle == nil then -- les véhicules bougent : pas comptés
            ADTrackMap.scanHits = ADTrackMap.scanHits + 1
        end
    end
    return true
end

function ADTrackMap.startScan(field, x, z)
    local scan = ADTrackMap.scans[field]
    if scan ~= nil then
        return scan
    end
    local fieldObj = PathFinderModule.getFieldAtPosition ~= nil and PathFinderModule.getFieldAtPosition(x, z) or nil
    if fieldObj == nil then
        return nil
    end
    local outline = nil
    for _, o in ipairs(PathFinderModule.getFieldOutlines()) do
        if o.field == fieldObj then
            outline = o
            break
        end
    end
    if outline == nil then
        return nil
    end
    local c = ADTrackMap.SCAN_CELL
    scan = {outline = fieldObj, minIx = math.floor(outline.minX / c), maxIx = math.ceil(outline.maxX / c),
        minIz = math.floor(outline.minZ / c), maxIz = math.ceil(outline.maxZ / c), harvested = {}, cropKeys = {}, crop = 0, ok = 0, pass = 0}
    ADOneGround.widenScan(scan, field) -- [FP benne-champs-reunis] champs du même sol : un seul scan
    scan.ix, scan.iz = scan.minIx, scan.minIz
    ADTrackMap.scans[field] = scan
    print(string.format("[AD-Fin] carte des passages : champ %s sans trace, scan du champ lance (%d x %d cases de %d m)",
        tostring(field), scan.maxIx - scan.minIx + 1, scan.maxIz - scan.minIz + 1, c))
    return scan
end

function ADTrackMap.scanStep()
    local budget = ADTrackMap.SCAN_PER_FRAME
    local now = g_time or 0
    local c = ADTrackMap.SCAN_CELL
    for field, scan in pairs(ADTrackMap.scans) do
        if scan.done and now - scan.at >= ADTrackMap.RESCAN_MS then
            scan.done = false
            scan.ix, scan.iz = scan.minIx, scan.minIz
            scan.crop = 0
            scan.cropKeys = {}
        end
        while not scan.done and budget > 0 do
            local ix, iz = scan.ix, scan.iz
            local key = ix * 100000 + iz
            if not scan.harvested[key] then
                budget = budget - 1
                local x, z = ix * c + c / 2, iz * c + c / 2
                if ADOneGround.inScan(scan, x, z, field) and PathFinderModule.getMapOnFieldAt(x, z) then -- [FP benne-champs-reunis]
                    if PathFinderModule.getMapCropAt(x, z) ~= 0 and not ADOtherStage.isHarvested(x, z) then
                        scan.crop = scan.crop + 1
                        scan.cropKeys[#scan.cropKeys + 1] = key
                    else
                        local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
                        ADTrackMap.scanHits = 0
                        overlapBox(x, y + 1.5, z, 0, 0, 0, c / 2, 1.2, c / 2, "scanHit", ADTrackMap, AutoDrive.collisionMaskTerrain, true, true, true, true)
                        if ADTrackMap.scanHits == 0 then
                            scan.harvested[key] = true
                            scan.ok = scan.ok + 1
                            ADTrackMap.addScanPoint(field, x, z)
                        end
                    end
                end
            end
            scan.iz = scan.iz + 1
            if scan.iz > scan.maxIz then
                scan.iz = scan.minIz
                scan.ix = scan.ix + 1
                if scan.ix > scan.maxIx then
                    scan.done = true
                    scan.at = now
                    scan.pass = scan.pass + 1
                    if scan.pass == 1 or ADTrackMap.debugRescan then
                        print(string.format("[AD-Fin] carte des passages : champ %s scanne, recolte %d cases, culture %d cases (cases de %d m)",
                            tostring(field), scan.ok, scan.crop, c))
                    end
                end
            end
        end
        if budget <= 0 then
            break
        end
    end
end

-- carte écrite pour la voir (version privée seulement)
function ADTrackMap.dump(field)
    if ADTraces == nil or ADTraces.isOn == nil or not ADTraces.isOn() or ADTestLogs == nil or ADTestLogs.folder == nil
        or createFile == nil or fileWrite == nil or FileAccess == nil then
        return
    end
    local map, scan = ADTrackMap.fields[field], ADTrackMap.scans[field]
    if map == nil then
        return
    end
    local base = ADTestLogs.folder()
    if base == nil then
        return
    end
    local dir = base .. "releves/"
    if createFolder ~= nil then
        createFolder(dir)
    end
    local lines = {"x;z;sorte"}
    for _, p in ipairs(map.points) do
        lines[#lines + 1] = string.format("%.1f;%.1f;%s", p.x, p.z, p.scan and "R" or "T")
    end
    if scan ~= nil then
        local c = ADTrackMap.SCAN_CELL
        for _, key in ipairs(scan.cropKeys) do
            local ix = math.floor(key / 100000 + 0.5)
            local iz = key - ix * 100000
            lines[#lines + 1] = string.format("%.1f;%.1f;C", ix * c + c / 2, iz * c + c / 2)
        end
    end
    ADOneGround.dumpVehicles(lines, field) -- [FP benne-champs-reunis]
    local f = createFile(dir .. "carte_passages_champ" .. tostring(field) .. ".csv", FileAccess.WRITE)
    if f ~= nil and f ~= 0 then
        fileWrite(f, table.concat(lines, "\n") .. "\n")
        delete(f)
    end
end

ADTrackMap.dumpAt = {}
function ADTrackMap.dumpIfDue()
    local now = g_time or 0
    for field, _ in pairs(ADTrackMap.fields) do
        if ADTrackMap.dumpAt[field] == nil or now - ADTrackMap.dumpAt[field] >= ADTrackMap.DUMP_MS then
            ADTrackMap.dumpAt[field] = now
            pcall(ADTrackMap.dump, field)
        end
    end
end

function ADTrackMap.record()
    local now = g_time or 0
    if now - ADTrackMap.recordAt < ADTrackMap.RECORD_MS and now >= ADTrackMap.recordAt then
        return
    end
    ADTrackMap.recordAt = now
    if g_currentMission == nil or g_currentMission.vehicleSystem == nil then
        return
    end
    ADTrackMap.dumpIfDue()
    for _, vehicle in pairs(g_currentMission.vehicleSystem.vehicles) do
        if vehicle.spec_combine ~= nil and vehicle.rootNode ~= nil and vehicle.getLastSpeed ~= nil then
            local moving = vehicle:getLastSpeed() > 0.5
            local backward = vehicle.movingDirection ~= nil and vehicle.movingDirection < 0
            if moving and backward then
                ADTrackMap.last[vehicle] = nil -- marche arrière : trace coupée
            elseif moving then
                local x, _, z = getWorldTranslation(vehicle.rootNode)
                local field = fieldAt(x, z)
                if field ~= nil then
                    ADTrackMap.addPoint(vehicle, field, x, z, vehicle.size ~= nil and vehicle.size.width or 3)
                    if ADTrackMap.scans[field] == nil then
                        ADTrackMap.startScan(field, x, z) -- carte prête avant la première benne
                    end
                else
                    ADTrackMap.last[vehicle] = nil
                end
            end
        end
    end
end

if PathFinderModule ~= nil and PathFinderModule.refreshFieldMap ~= nil then
    local baseRefresh = PathFinderModule.refreshFieldMap
    function PathFinderModule.refreshFieldMap(...)
        ADTrackMap.record()
        if next(ADTrackMap.scans) ~= nil then
            ADTrackMap.scanStep()
        end
        return baseRefresh(...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Trajet par les traces
-- ------------------------------------------------------------------------------------------------------------
local function nearby(map, x, z, radius)
    local out = {}
    local r = math.ceil(radius / ADTrackMap.HASH)
    local hx, hz = math.floor(x / ADTrackMap.HASH), math.floor(z / ADTrackMap.HASH)
    for ix = hx - r, hx + r do
        for iz = hz - r, hz + r do
            local bucket = map.hash[ix * 100000 + iz]
            if bucket ~= nil then
                for _, i in ipairs(bucket) do
                    local p = map.points[i]
                    local d = math.sqrt((p.x - x) ^ 2 + (p.z - z) ^ 2)
                    if d <= radius then
                        out[#out + 1] = {i = i, d = d}
                    end
                end
            end
        end
    end
    return out
end

-- [FP-DEBUT benne-recherche-etalee]
-- La recherche avance par morceaux, STEP_MS ms par image au plus pour toutes les bennes ensemble (avant : tout le
-- calcul sur une image, le jeu bloqué plusieurs secondes). Ce qui a été lu sert à toute la recherche et aux suivantes
-- de la même benne (memo) : voisins d'un point, sauts contrôlés, états déjà vus sans atteindre la même cible.
ADTrackMap.STEP_MS = 4
ADTrackMap.frameAt, ADTrackMap.frameEnd = nil, 0
local function clockMs()
    if getTimeSec ~= nil then
        return getTimeSec() * 1000
    end
    return os.clock() * 1000
end
ADTrackMap.clockMs = clockMs

-- fin du temps de calcul de l'image en cours, commune à toutes les recherches de cette image
function ADTrackMap.stepEnd()
    if ADTrackMap.frameAt ~= g_time then
        ADTrackMap.frameAt = g_time
        ADTrackMap.frameEnd = clockMs() + ADTrackMap.STEP_MS
    end
    return ADTrackMap.frameEnd
end

function ADTrackMap.newMemo()
    return {near = {}, offTrack = {}, links = {}, dead = {}, crop = {}}
end

-- un point de la carte à moins de radius (sans liste : appelé des milliers de fois)
local function anyNear(map, x, z, radius)
    local r = math.ceil(radius / ADTrackMap.HASH)
    local hx, hz = math.floor(x / ADTrackMap.HASH), math.floor(z / ADTrackMap.HASH)
    local points, r2 = map.points, radius * radius
    for ix = hx - r, hx + r do
        for iz = hz - r, hz + r do
            local bucket = map.hash[ix * 100000 + iz]
            if bucket ~= nil then
                for k = 1, #bucket do
                    local p = points[bucket[k]]
                    local dx, dz = p.x - x, p.z - z
                    if dx * dx + dz * dz <= r2 then
                        return true
                    end
                end
            end
        end
    end
    return false
end

-- points à portée de saut (LINK_MIN à LINK_MAX) du point i, sauf ses voisins de trace : lus une fois, rangés par
-- direction (NEAR_SECTORS secteurs). list[s] = rang du premier du secteur s (1 à NEAR_SECTORS + 1), les numéros ensuite
local NEAR_SECTORS = 12
local nearScratch = {}
local function linkNeighbours(map, memo, i)
    local list = memo.near[i]
    if list == nil then
        list = {}
        for s = 1, NEAR_SECTORS do
            nearScratch[s] = {}
        end
        local points, p = map.points, map.points[i]
        local min2, max2 = ADTrackMap.LINK_MIN ^ 2, ADTrackMap.LINK_MAX ^ 2
        local r = math.ceil(ADTrackMap.LINK_MAX / ADTrackMap.HASH)
        local hx, hz = math.floor(p.x / ADTrackMap.HASH), math.floor(p.z / ADTrackMap.HASH)
        for ix = hx - r, hx + r do
            for iz = hz - r, hz + r do
                local bucket = map.hash[ix * 100000 + iz]
                if bucket ~= nil then
                    for k = 1, #bucket do
                        local q = points[bucket[k]]
                        local dx, dz = q.x - p.x, q.z - p.z
                        local d2 = dx * dx + dz * dz
                        if d2 >= min2 and d2 <= max2 and q.prev ~= i and q.next ~= i then
                            local part = nearScratch[math.floor((math.atan2(dx, dz) / math.pi + 1) / 2 * NEAR_SECTORS) % NEAR_SECTORS + 1]
                            part[#part + 1] = bucket[k]
                        end
                    end
                end
            end
        end
        local at = NEAR_SECTORS + 2
        for s = 1, NEAR_SECTORS do
            list[s] = at
            at = at + #nearScratch[s]
        end
        list[NEAR_SECTORS + 1] = at
        for s = 1, NEAR_SECTORS do
            for _, n in ipairs(nearScratch[s]) do
                list[#list + 1] = n
            end
        end
        memo.near[i] = list
    end
    return list
end
-- [FP-FIN benne-recherche-etalee]

-- virage (from -> via -> to) faisable au rayon R : angle tourné <= longueur / R (sur la plus courte des deux branches)
local TURN_FREE = math.rad(3)
local function turnOk(fx, fz, vx, vz, tx, tz, radius)
    local ax, az, bx, bz = vx - fx, vz - fz, tx - vx, tz - vz
    local turn = angleBetween(ax, az, bx, bz)
    if turn < TURN_FREE then return true end
    local arc = math.min(math.sqrt(ax * ax + az * az), math.sqrt(bx * bx + bz * bz))
    return turn <= arc / (radius * ADTrackMap.RADIUS_TOLERANCE)
end

-- [FP-DEBUT benne-trace-dans-culture]
-- Une trace est l'endroit où la machine a roulé, pas forcément récolté : en manœuvre elle passe outil levé sur la culture.
-- Culture debout sous la bande du train de a à b, lue sur la carte du champ (relue chaque seconde autour des machines) ;
-- même part permise que les autres contrôles (CELL_MAX_RATIO), sans la marge : le long de la dernière passe, la culture
-- est à une demi-coupe de la trace.
ADTrackMap.CROP_SLICE = 4 -- m
function ADTrackMap.standingOnTrack(a, b, half, filter, field)
    local vx, vz = b.x - a.x, b.z - a.z
    local length = math.sqrt(vx * vx + vz * vz)
    if length < 0.05 then
        return false
    end
    local scan = field ~= nil and ADTrackMap.scans[field] or nil
    local islands = scan ~= nil and scan.islandSet or nil
    local c = ADTrackMap.SCAN_CELL
    local ux, uz = vx / length, vz / length
    local slices = math.max(1, math.ceil(length / ADTrackMap.CROP_SLICE))
    local along = math.max(1, math.ceil(length / slices))
    local across = math.max(1, math.ceil(half * 2))
    for s = 0, slices - 1 do
        local hits = 0
        for i = 0, along - 1 do
            local d = (s + (i + 0.5) / along) * length / slices
            local px, pz = a.x + ux * d, a.z + uz * d
            for j = 0, across - 1 do
                local o = ((j + 0.5) / across * 2 - 1) * half
                local x, z = px - uz * o, pz + ux * o
                local crop = PathFinderModule.getMapCropAt(x, z)
                if crop ~= 0 and (filter == nil or crop == filter)
                    and not (islands ~= nil and islands[math.floor(x / c) * 100000 + math.floor(z / c)]) then
                    hits = hits + 1
                end
            end
        end
        if hits / (along * across) > PathFinderModule.CELL_MAX_RATIO then
            return true
        end
    end
    return false
end

-- morceau de trace a -> b utilisable par la benne : réglage « éviter la culture » respecté comme dans isStretchClear
function PathFinderModule:trackCropClear(a, b, field)
    if not self.avoidFruitSetting or self.fallBackMode3 then
        return true
    end
    local half = math.max(1, (self.trainHalfWidth or 2.2) - self:getTrainMargin())
    return not ADTrackMap.standingOnTrack(a, b, half, self:getCropFilter(), field)
end
-- [FP-FIN benne-trace-dans-culture]

-- [FP-DEBUT benne-recherche-etalee] avance la recherche jusqu'à l'heure stopAt (ms, nil : jusqu'au bout) ; rend fini,
-- trajet, texte. rawget : la recherche d'une place (probe) ne prend pas celle, en cours, du calculateur derrière elle
function PathFinderModule:trackRoute(stopAt, memo)
    local job, why = rawget(self, "fpTrackJob"), nil
    if job == nil then
        job, why = self:trackRouteJob(memo)
        if job == nil then
            return true, nil, why
        end
        self.fpTrackJob = job
    end
    local done, route, text = job.step(stopAt)
    if done then
        self.fpTrackJob = nil
    end
    return done, route, text
end
-- [FP-FIN benne-recherche-etalee]

-- [FP benne-recherche-etalee] prépare la recherche : rend job, ou nil et la raison. job.step(stopAt) avance jusqu'à
-- l'heure stopAt (ms, nil : jusqu'au bout) et rend fini, trajet, texte.
function PathFinderModule:trackRouteJob(memo)
    memo = memo or ADTrackMap.newMemo()
    local field = fieldAt(self.target.x, self.target.z)
-- [FP-DEBUT benne-carte-champ-depart]
    -- cible au bord du champ (place sous la goulotte) : la carte du champ où est la benne sert
    local fieldTarget = field
    if field == nil or ADTrackMap.fields[field] == nil then
        local fieldStart = fieldAt(self.start.x, self.start.z)
        if fieldStart ~= nil and ADTrackMap.fields[fieldStart] ~= nil then
            field = fieldStart
        end
    end
-- [FP-FIN benne-carte-champ-depart]
    local map = field ~= nil and ADTrackMap.fields[field] or nil
    if field ~= nil and ADTrackMap.scans[field] == nil then
        ADTrackMap.startScan(field, self.target.x, self.target.z)
    end
    if map == nil or map.count < 2 then
        return nil, string.format("pas encore de trace ni de scan dans ce champ (champ a la cible %.0f,%.0f : %s, au depart %.0f,%.0f : %s)",
            self.target.x, self.target.z, tostring(fieldTarget), self.start.x, self.start.z, tostring(fieldAt(self.start.x, self.start.z)))
    end
    -- [FP benne-recherche-etalee] les numéros de points gardés dans memo sont ceux de cette carte
    if memo.map ~= nil and memo.map ~= map then
        memo = ADTrackMap.newMemo()
    end
    memo.map = map
    local radius = self.realTurnRadius or self.minTurnRadius or 9
    local sx, sz = self.start.x, self.start.z
    local _, _, _, srx, srz = self:getStartPose()
    local tx, tz = self.target.x, self.target.z
    local tv = self.targetVector or {x = 0, z = 0}
    if math.sqrt((tx - sx) ^ 2 + (tz - sz) ^ 2) < ADTrackMap.MIN_ROUTE then
        return nil, "cible trop proche"
    end
    local P = map.points
    local checks = 0
    local function clear(a, b)
        if checks >= ADTrackMap.MAX_CHECKS then
            return false
        end
        checks = checks + 1
        return self:isStretchClear(a, b, nil, true) == true
    end
    -- saut dont les points au quart, au milieu et aux trois quarts sont sur une trace (sol où une machine est passée) :
    -- pas de contrôle de boîte (petits PC) ; sinon contrôle habituel
    local function onTracks(a, b)
        for _, t in ipairs({0.25, 0.5, 0.75}) do
            local x, z = a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t
            local half = math.min(a.w or 3, b.w or 3) / 2
            local w = math.sqrt(half * half + (ADTrackMap.POINT_STEP / 2) ^ 2) -- bande de la machine, points tous les 2 m
            if not anyNear(map, x, z, w) then return false end -- [FP benne-recherche-etalee]
        end
        return true
    end
    -- départs : points dans l'axe du train, tronçon propre
    -- liste ouverte : tas binaire sur f = g + h
    -- état = point + sens d'arrivée (HEADING_BINS secteurs) : un point déjà vu dans un sens reste ouvert dans l'autre
    local heap, cameFrom, g = {}, {}, {}
    local NB = ADTrackMap.HEADING_BINS
    local function bin(dx, dz)
        local a = math.atan2 ~= nil and math.atan2(dx, dz) or math.atan(dx, dz)
        return math.floor((a + math.pi) / (2 * math.pi) * NB + 0.5) % NB
    end
    local function pointOf(k)
        return math.floor(k / NB)
    end
    local toTarget = {} -- [FP benne-recherche-etalee] distance à la cible, lue une fois par point
    local function targetDist(i)
        local d = toTarget[i]
        if d == nil then
            local q = P[i]
            d = math.sqrt((q.x - tx) ^ 2 + (q.z - tz) ^ 2)
            toTarget[i] = d
        end
        return d
    end
    local function h(k)
        return targetDist(pointOf(k))
    end
    local function push(i)
        local e = {i = i, f = g[i] + h(i)}
        heap[#heap + 1] = e
        local k = #heap
        while k > 1 do
            local up = math.floor(k / 2)
            if heap[up].f <= heap[k].f then break end
            heap[up], heap[k] = heap[k], heap[up]
            k = up
        end
    end
    local function pop()
        local top = heap[1]
        local n = #heap
        heap[1] = heap[n]
        heap[n] = nil
        n = n - 1
        local k = 1
        while true do
            local l, r, m = k * 2, k * 2 + 1, k
            if l <= n and heap[l].f < heap[m].f then m = l end
            if r <= n and heap[r].f < heap[m].f then m = r end
            if m == k then break end
            heap[m], heap[k] = heap[k], heap[m]
            k = m
        end
        return top.i
    end
    -- [FP-DEBUT benne-recherche-etalee] tronçon a -> b lu une seule fois, réponse gardée dans list[key] ; relu, il compte
    -- quand même dans MAX_CHECKS : la recherche s'arrête au même endroit qu'avant
    local function clearOnce(list, key, a, b)
        if checks >= ADTrackMap.MAX_CHECKS then
            return false
        end
        if list[key] == nil then
            list[key] = clear(a, b)
        else
            checks = checks + 1
        end
        return list[key]
    end
    -- [FP-DEBUT benne-trace-dans-culture] morceau de trace : lu une fois (memo), pas de culture debout dessous
    local cropLinks, cropRefused = memo.crop, 0
    local function trackOk(i, n)
        local key = math.min(i, n) * 200000 + math.max(i, n)
        if cropLinks[key] == nil then
            cropLinks[key] = self:trackCropClear(P[i], P[n], field)
        end
        if not cropLinks[key] then
            cropRefused = cropRefused + 1
        end
        return cropLinks[key]
    end
    -- [FP-FIN benne-trace-dans-culture]
    -- saut du point i au point n : sur les traces (culture seulement, pas de contrôle de boîte) ou tronçon contrôlé
    local links, offTrack = memo.links, memo.offTrack
    local function linkOk(i, n)
        local key = i * 200000 + n
        if offTrack[key] == nil then
            offTrack[key] = not onTracks(P[i], P[n])
        end
        if not offTrack[key] then
            return trackOk(i, n) -- [FP benne-trace-dans-culture]
        end
        return clearOnce(links, key, P[i], P[n])
    end
    -- états vus par une recherche ratée vers la même cible : pas repris
    local targetKey = string.format("%.0f_%.0f", tx, tz)
    local dead = memo.dead[targetKey]
    -- [FP-FIN benne-recherche-etalee]
    local startNodes = 0
    local starts = nearby(map, sx, sz, ADTrackMap.JOIN_DIST)
    local function addStart(c)
        local p = P[c.i]
        if c.d > 2 and angleBetween(srx, srz, p.x - sx, p.z - sz) <= math.rad(ADTrackMap.JOIN_ANGLE) and clear({x = sx, z = sz}, p) then
            startNodes = startNodes + 1
            local k = c.i * NB + bin(p.x - sx, p.z - sz)
            if dead == nil or not dead[k] then
                g[k] = c.d
                cameFrom[k] = 0
                push(k)
            end
        end
    end
    -- arrivées : points d'où la cible est atteinte dans son axe
    local goalOk = {}
    local goals = 0
    for _, c in ipairs(nearby(map, tx, tz, ADTrackMap.JOIN_DIST)) do
        local p = P[c.i]
        -- arrivée par derrière : dans l'axe de la machine, même tout près (sinon la benne arrive à contresens)
        if c.d > 1 and angleBetween(tx - p.x, tz - p.z, tv.x, tv.z) <= math.rad(ADTrackMap.JOIN_ANGLE) then
            goalOk[c.i] = c.d
            goals = goals + 1
        end
    end
    if goals == 0 then
        return nil, "aucune trace dans l'axe de la cible"
    end
    local function prevPoint(k)
        local f = cameFrom[k]
        if f == 0 or f == nil then return sx, sz end
        local q = P[pointOf(f)]
        return q.x, q.z
    end
    local closed, expanded, found = {}, 0, nil
    local goalClear = {} -- [FP benne-recherche-etalee] fin de trajet contrôlée une fois par point
    local cosLink2 = math.cos(math.rad(ADTrackMap.LINK_ANGLE) + 0.001) ^ 2
    local function expandOne()
        local curK = pop()
        if not closed[curK] and (dead == nil or not dead[curK]) then
            closed[curK] = true
            expanded = expanded + 1
            local cur = pointOf(curK)
            local p = P[cur]
            if goalOk[cur] ~= nil then
                local fx, fz = prevPoint(curK)
                if turnOk(fx, fz, p.x, p.z, tx, tz, radius) then
                    if clearOnce(goalClear, cur, p, {x = tx, z = tz}) then
                        found = curK
                        return
                    end
                end
            end
            local fx, fz = prevPoint(curK)
            local nexts = {}
            if p.next ~= nil then nexts[#nexts + 1] = p.next end
            if p.prev ~= nil then nexts[#nexts + 1] = p.prev end
            -- sauts vers une passe voisine : dans l'axe, au rayon, le meilleur de chaque secteur (LINK_SECTORS)
            -- le meilleur saut (plus près de la cible) de chaque secteur de l'angle permis : à gauche, tout droit, à droite
            local sectors, sectorH = {}, {}
            local hx, hz = p.x - fx, p.z - fz
            local maxA = math.rad(ADTrackMap.LINK_ANGLE)
            -- [FP-DEBUT benne-recherche-etalee] voisins lus une fois ; les tests les moins chers d'abord, même choix qu'avant
            local list = linkNeighbours(map, memo, cur)
            local hl = math.sqrt(hx * hx + hz * hz)
            -- secteurs devant la benne, à LINK_ANGLE près (tous si elle n'a pas de sens)
            local s0, s1 = 0, NEAR_SECTORS - 1
            if hl >= 0.01 then
                local ah = math.atan2(hx, hz) + math.pi
                s0 = math.floor((ah - maxA - 0.001) / (2 * math.pi) * NEAR_SECTORS)
                s1 = math.floor((ah + maxA + 0.001) / (2 * math.pi) * NEAR_SECTORS)
            end
            for s = s0, s1 do
                local at = s % NEAR_SECTORS + 1
                for k = list[at], list[at + 1] - 1 do
                    local q = P[list[k]]
                    local qx, qz = q.x - p.x, q.z - p.z
                    local dot, q2 = hx * qx + hz * qz, qx * qx + qz * qz
                    if hl < 0.01 or (dot > 0 and dot * dot >= cosLink2 * hl * hl * q2) then
                        local qd = math.sqrt(q2)
                        local a = hl < 0.01 and 0 or math.acos(math.max(-1, math.min(1, dot / (hl * qd))))
                        if a <= maxA and (a < TURN_FREE or a <= math.min(hl, qd) / (radius * ADTrackMap.RADIUS_TOLERANCE)) then
                            local side = (hx * qz - hz * qx) >= 0 and 1 or -1
                            local sec = math.floor(side * a / maxA * ADTrackMap.LINK_SECTORS / 2 + ADTrackMap.LINK_SECTORS / 2)
                            sec = math.max(0, math.min(ADTrackMap.LINK_SECTORS - 1, sec))
                            local hq = targetDist(list[k])
                            if sectorH[sec] == nil or hq < sectorH[sec] then
                                sectors[sec], sectorH[sec] = list[k], hq
                            end
                        end
                    end
                end
            end
            -- [FP-FIN benne-recherche-etalee]
            for sec = 0, ADTrackMap.LINK_SECTORS - 1 do
                if sectors[sec] ~= nil then
                    nexts[#nexts + 1] = sectors[sec]
                end
            end
            for _, n in ipairs(nexts) do
                local q = P[n]
                local nk = n * NB + bin(q.x - p.x, q.z - p.z)
                if not closed[nk] and (dead == nil or not dead[nk]) then
                    local step = math.sqrt((q.x - p.x) ^ 2 + (q.z - p.z) ^ 2)
                    local link = not (n == p.next or n == p.prev)
                    local ok = link or turnOk(fx, fz, p.x, p.z, q.x, q.z, radius)
                    if ok then
                        if link then
                            ok = linkOk(cur, n)
                        else
                            ok = trackOk(cur, n) -- [FP benne-trace-dans-culture]
                        end
                    end
                    if ok then
                        local ng = g[curK] + step + (link and 2 or 0)
                        if g[nk] == nil or ng < g[nk] then
                            g[nk] = ng
                            cameFrom[nk] = curK
                            push(nk)
                        end
                    end
                end
            end
        end
    end
    -- [FP-DEBUT benne-recherche-etalee] recherche ratée : ses états ne sont plus repris vers la même cible
    local function forget()
        local list = memo.dead[targetKey]
        if list == nil then
            list = {}
            memo.dead[targetKey] = list
        end
        for k, _ in pairs(closed) do
            list[k] = true
        end
    end
    local job = {}
    local nextStart = 1
    local text = nil
    function job.search(stopAt)
        while starts[nextStart] ~= nil do
            addStart(starts[nextStart])
            nextStart = nextStart + 1
            if stopAt ~= nil and clockMs() >= stopAt then return false end
        end
        if startNodes == 0 then
            text = "aucune trace dans l'axe de la benne a moins de " .. ADTrackMap.JOIN_DIST .. " m"
            return true
        end
        while found == nil and #heap > 0 and expanded < ADTrackMap.MAX_EXPAND do
            expandOne()
            if stopAt ~= nil and clockMs() >= stopAt then return false end
        end
        if found == nil then
            forget()
            text = string.format("aucun passage propre (%d points vus sur %d, %d controles, %d morceaux de trace dans la culture)", expanded, map.count, checks, cropRefused)
        end
        return true
    end
    function job.step(stopAt)
        if not job.search(stopAt) then
            return false
        end
        if found == nil then
            return true, nil, text
        end
        return true, job.build()
    end
    -- [FP-FIN benne-recherche-etalee]
    function job.build()
        -- trajet : départ, points de trace, cible ; points tous les 1 m environ
        local chain = {}
        local i = found
        while i ~= nil and i ~= 0 do
            table.insert(chain, 1, P[pointOf(i)])
            i = cameFrom[i]
        end
        local route = {}
        local function add(x, z)
            local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
            route[#route + 1] = {x = x, y = y, z = z, fpTrack = true} -- vitesse : voir applyDrivingModulesSpeedLimit plus bas
        end
        local lx, lz = sx, sz
        add(sx, sz)
        local function addTo(x, z)
            local d = math.sqrt((x - lx) ^ 2 + (z - lz) ^ 2)
            local n = math.max(1, math.floor(d))
            for k = 1, n do
                add(lx + (x - lx) * k / n, lz + (z - lz) * k / n)
            end
            lx, lz = x, z
        end
        for _, p in ipairs(chain) do
            addTo(p.x, p.z)
        end
        addTo(tx, tz)
        return route, string.format("%d m, %d points de trace, %d vus, %d controles, %d morceaux de trace dans la culture refuses", #route, #chain, expanded, checks, cropRefused)
    end
    return job
end

-- essai avant la grille, une fois par recherche, benne vers la goulotte (pas l'ensileuse)
local baseUpdate = PathFinderModule.update
function PathFinderModule:update(dt)
    if self.goingToPipe and not self.fpTrackTried and not self.isFinished and self.startCell ~= nil and self.start ~= nil
        and self.target ~= nil and (self.delayTime or 0) <= dt and not self:isChopperWork() and not self.fpSkipPlants then
        -- [FP-DEBUT benne-recherche-etalee] un morceau par image, le reste aux images suivantes
        local ok, done, route, why = pcall(self.trackRoute, self, ADTrackMap.stepEnd())
        if ok and not done then
            return
        end
        if not ok then
            route, self.fpTrackJob = done, nil -- done : le texte de l'erreur
        end
        -- [FP-FIN benne-recherche-etalee]
        self.fpTrackTried = true
        if ok and route ~= nil then
            print(string.format("[AD-Fin] %s: trajet par la carte des passages (%s), sans calcul en grille", self:getLogName(), tostring(why)))
            self.dubinsDone = true
            self.wayPoints = route
            self:appendWayPointsNew()
            self.isFinished = true
            return
        end
        print(string.format("[AD-Fin] %s: carte des passages : %s, calcul habituel", self:getLogName(), ok and tostring(why) or ("erreur " .. tostring(route))))
    end
    return baseUpdate(self, dt)
end

-- nouvel essai à chaque nouvelle recherche vers la goulotte
local baseToPipe = PathFinderModule.startPathPlanningToPipe
function PathFinderModule:startPathPlanningToPipe(...)
    self.fpTrackTried = nil
    self.fpTrackJob = nil -- [FP benne-recherche-etalee]
    return baseToPipe(self, ...)
end
-- vitesse sur un trajet par la carte : il est lisse, les angles du chemin calculé (qui le ralentissaient) n'y sont pas.
-- Même limite que sur route selon le rayon de chaque virage et les angles, et freinage tôt avant la fin du trajet.
ADTrackMap.END_SPEED = 8      -- km/h au bout du trajet
ADTrackMap.END_BRAKE = 0.3    -- m/s² de décélération prévue vers le bout (benne chargée)
ADTrackMap.END_LOOK = 80      -- m de route regardés devant pour la fin
if ADDrivePathModule ~= nil and ADDrivePathModule.applyDrivingModulesSpeedLimit ~= nil then
    local baseModulesSpeed = ADDrivePathModule.applyDrivingModulesSpeedLimit
    function ADDrivePathModule:applyDrivingModulesSpeedLimit(dt)
        local wps = self.wayPoints
        local idx = wps ~= nil and self:getCurrentWayPointIndex() or nil
        local wp = idx ~= nil and wps[idx] or nil
        if wp ~= nil and wp.fpTrack and not self.isReversing then
            local before = self.speedLimit
            if self.getCurveSpeedLimit ~= nil then
                self.speedLimit = math.min(self.speedLimit, self:getCurveSpeedLimit())
            end
            if self.getAngleSpeedLimit ~= nil then
                self.speedLimit = math.min(self.speedLimit, self:getAngleSpeedLimit())
            end
            local curve = self.speedLimit
            local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
            local d = math.sqrt((wp.x - x) ^ 2 + (wp.z - z) ^ 2)
            local k = idx
            while wps[k + 1] ~= nil and d <= ADTrackMap.END_LOOK do
                d = d + math.sqrt((wps[k + 1].x - wps[k].x) ^ 2 + (wps[k + 1].z - wps[k].z) ^ 2)
                k = k + 1
            end
            if wps[k + 1] == nil then
                local v0 = ADTrackMap.END_SPEED / 3.6
                self.speedLimit = math.min(self.speedLimit, math.sqrt(v0 * v0 + 2 * ADTrackMap.END_BRAKE * d) * 3.6)
            end
            if self.fpTrackSpeedPath ~= wps and self.speedLimit < before - 0.5 then
                self.fpTrackSpeedPath = wps
                print(string.format("[AD-Vitesse] %s : trajet par la carte, limite %.1f km/h (%s, rayon %s m, fin a %.0f m)",
                    tostring(self.vehicle:getName()), self.speedLimit, self.speedLimit < curve - 0.01 and "fin du trajet" or "virage",
                    self.curveRadius ~= nil and string.format("%.0f", self.curveRadius) or "-", d))
            end
        end
        return baseModulesSpeed(self, dt)
    end
end
-- [FP-FIN benne-carte-passages]

-- [FP-DEBUT benne-cible-machine-bougee]
-- Calcul vers la goulotte d'une machine arrêtée : elle a bougé de plus de PIPE_MOVED m depuis le début du calcul (la place visée est
-- périmée) : nouveau calcul tout de suite vers sa place actuelle, au lieu de finir des grilles vers l'ancienne.
PathFinderModule.PIPE_MOVED = 20
local baseToPipeMoved = PathFinderModule.startPathPlanningToPipe
function PathFinderModule:startPathPlanningToPipe(combine, chasing, ...)
    self.fpPipeCombine, self.fpPipeChasing = combine, chasing
    self.fpPipeFrom = nil
    if combine ~= nil and combine.components ~= nil and combine.components[1] ~= nil then
        -- seulement une machine arrêtée au début du calcul (place visée = sa goulotte à l'arrêt) ; une machine qui roule
        -- est visée en avant d'elle, la relancer à chaque 20 m empêcherait tout calcul long d'aboutir
        local okS, speed = pcall(combine.getLastSpeed, combine)
        if okS and speed ~= nil and speed < 1 then
            local x, _, z = getWorldTranslation(combine.components[1].node)
            self.fpPipeFrom = {x = x, z = z}
        end
    end
    return baseToPipeMoved(self, combine, chasing, ...)
end

function PathFinderModule:pipeTargetMoved()
    local c, from = self.fpPipeCombine, self.fpPipeFrom
    if not self.goingToPipe or self.isFinished or c == nil or from == nil or c.components == nil or c.components[1] == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(c.components[1].node)
    local moved = math.sqrt((x - from.x) ^ 2 + (z - from.z) ^ 2)
    return moved > PathFinderModule.PIPE_MOVED and moved or nil
end

local baseUpdateMoved = PathFinderModule.update
function PathFinderModule:update(dt)
    local moved = self:pipeTargetMoved()
    if moved ~= nil then
        local c, chasing, partial = self.fpPipeCombine, self.fpPipeChasing, self.allowPartialPath
        -- réglages posés par la tâche après reset() (départ d'un morceau suivant, suivi du bord seulement) : gardés
        local startPose, edgeOnly = self.startPose, self.edgeOnly
        -- [FP benne-approche-machine] benne dans le champ de la machine : pas de cascade de grilles après la relance non plus
        local approach, approachT0 = self.fpApproach, self.fpApproachT0
        print(string.format("[AD-Fin] %s: %s a bouge de %.0f m pendant le calcul, la place visee %.0f,%.0f est perimee : nouveau calcul vers sa place actuelle",
            self:getLogName(), tostring(c.getName ~= nil and c:getName() or "la machine"), moved, self.target ~= nil and self.target.x or 0, self.target ~= nil and self.target.z or 0))
        self:reset()
        self.startPose, self.edgeOnly = startPose, edgeOnly
        self.fpApproach, self.fpApproachT0 = approach, approachT0
        self:startPathPlanningToPipe(c, chasing)
        self.allowPartialPath = partial
        return
    end
    return baseUpdateMoved(self, dt)
end
-- [FP-FIN benne-cible-machine-bougee]
