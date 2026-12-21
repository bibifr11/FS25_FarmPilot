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
--     logs_test/releves/carte_passages_champ<N>.csv (x;z;sorte : T trace, R récolté, C culture), au plus toutes les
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
                if PathFinderModule.getFieldAtPosition(x, z) == scan.outline and PathFinderModule.getMapOnFieldAt(x, z) then
                    if PathFinderModule.getMapCropAt(x, z) ~= 0 then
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

-- virage (from -> via -> to) faisable au rayon R : angle tourné <= longueur / R (sur la plus courte des deux branches)
local function turnOk(fx, fz, vx, vz, tx, tz, radius)
    local ax, az, bx, bz = vx - fx, vz - fz, tx - vx, tz - vz
    local turn = angleBetween(ax, az, bx, bz)
    if turn < math.rad(3) then return true end
    local arc = math.min(math.sqrt(ax * ax + az * az), math.sqrt(bx * bx + bz * bz))
    return turn <= arc / (radius * ADTrackMap.RADIUS_TOLERANCE)
end

function PathFinderModule:trackRoute()
    local field = fieldAt(self.target.x, self.target.z)
    local map = field ~= nil and ADTrackMap.fields[field] or nil
    if field ~= nil and ADTrackMap.scans[field] == nil then
        ADTrackMap.startScan(field, self.target.x, self.target.z)
    end
    if map == nil or map.count < 2 then
        return nil, "pas encore de trace ni de scan dans ce champ"
    end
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
        return self:isStretchClear(a, b, nil, true)
    end
    -- saut dont les points au quart, au milieu et aux trois quarts sont sur une trace (sol où une machine est passée) :
    -- pas de contrôle de boîte (petits PC) ; sinon contrôle habituel
    local function onTracks(a, b)
        for _, t in ipairs({0.25, 0.5, 0.75}) do
            local x, z = a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t
            local half = math.min(a.w or 3, b.w or 3) / 2
            local w = math.sqrt(half * half + (ADTrackMap.POINT_STEP / 2) ^ 2) -- bande de la machine, points tous les 2 m
            local hit = false
            for _, c in ipairs(nearby(map, x, z, w)) do
                hit = true
                break
            end
            if not hit then return false end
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
    local function h(k)
        local q = P[pointOf(k)]
        return math.sqrt((q.x - tx) ^ 2 + (q.z - tz) ^ 2)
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
    local startNodes = 0
    for _, c in ipairs(nearby(map, sx, sz, ADTrackMap.JOIN_DIST)) do
        local p = P[c.i]
        if c.d > 2 and angleBetween(srx, srz, p.x - sx, p.z - sz) <= math.rad(ADTrackMap.JOIN_ANGLE) and clear({x = sx, z = sz}, p) then
            local k = c.i * NB + bin(p.x - sx, p.z - sz)
            g[k] = c.d
            cameFrom[k] = 0
            push(k)
            startNodes = startNodes + 1
        end
    end
    if startNodes == 0 then
        return nil, "aucune trace dans l'axe de la benne a moins de " .. ADTrackMap.JOIN_DIST .. " m"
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
    while #heap > 0 and expanded < ADTrackMap.MAX_EXPAND do
        local curK = pop()
        if not closed[curK] then
            closed[curK] = true
            expanded = expanded + 1
            local cur = pointOf(curK)
            local p = P[cur]
            if goalOk[cur] ~= nil then
                local fx, fz = prevPoint(curK)
                if turnOk(fx, fz, p.x, p.z, tx, tz, radius) and clear(p, {x = tx, z = tz}) then
                    found = curK
                    break
                end
            end
            local fx, fz = prevPoint(curK)
            local nexts = {}
            if p.next ~= nil then nexts[#nexts + 1] = p.next end
            if p.prev ~= nil then nexts[#nexts + 1] = p.prev end
            -- sauts vers une passe voisine : dans l'axe, au rayon, le meilleur de chaque secteur (LINK_SECTORS)
            -- le meilleur saut (plus près de la cible) de chaque secteur de l'angle permis : à gauche, tout droit, à droite
            local sectors = {}
            local hx, hz = p.x - fx, p.z - fz
            local maxA = math.rad(ADTrackMap.LINK_ANGLE)
            for _, c in ipairs(nearby(map, p.x, p.z, ADTrackMap.LINK_MAX)) do
                local q = P[c.i]
                if c.d >= ADTrackMap.LINK_MIN and q.prev ~= cur and q.next ~= cur then
                    local a = angleBetween(hx, hz, q.x - p.x, q.z - p.z)
                    if a <= maxA and turnOk(fx, fz, p.x, p.z, q.x, q.z, radius) then
                        local side = (hx * (q.z - p.z) - hz * (q.x - p.x)) >= 0 and 1 or -1
                        local sec = math.floor(side * a / maxA * ADTrackMap.LINK_SECTORS / 2 + ADTrackMap.LINK_SECTORS / 2)
                        sec = math.max(0, math.min(ADTrackMap.LINK_SECTORS - 1, sec))
                        local hq = math.sqrt((q.x - tx) ^ 2 + (q.z - tz) ^ 2)
                        if sectors[sec] == nil or hq < sectors[sec].h then
                            sectors[sec] = {i = c.i, h = hq}
                        end
                    end
                end
            end
            for sec = 0, ADTrackMap.LINK_SECTORS - 1 do
                if sectors[sec] ~= nil then
                    nexts[#nexts + 1] = sectors[sec].i
                end
            end
            for _, n in ipairs(nexts) do
                local q = P[n]
                local nk = n * NB + bin(q.x - p.x, q.z - p.z)
                if not closed[nk] then
                    local step = math.sqrt((q.x - p.x) ^ 2 + (q.z - p.z) ^ 2)
                    local link = not (n == p.next or n == p.prev)
                    local ok = link or turnOk(fx, fz, p.x, p.z, q.x, q.z, radius)
                    if ok and link then
                        ok = onTracks(p, q) or clear(p, q)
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
    if found == nil then
        return nil, string.format("aucun passage propre (%d points vus sur %d, %d controles)", expanded, map.count, checks)
    end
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
    return route, string.format("%d m, %d points de trace, %d vus, %d controles", #route, #chain, expanded, checks)
end

-- essai avant la grille, une fois par recherche, benne vers la goulotte (pas l'ensileuse)
local baseUpdate = PathFinderModule.update
function PathFinderModule:update(dt)
    if self.goingToPipe and not self.fpTrackTried and not self.isFinished and self.startCell ~= nil and self.start ~= nil
        and self.target ~= nil and (self.delayTime or 0) <= dt and not self:isChopperWork() and not self.fpSkipPlants then
        self.fpTrackTried = true
        local ok, route, why = pcall(self.trackRoute, self)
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
