-- ============================================================================================================
-- FarmPilot : CornerSense.lua
-- Capteurs d'angles des bennes (23/12). Table globale FPCornerSense.
--
-- Les capteurs sont sur la benne seulement (toutes les bennes de l'ensemble s'il y en a plusieurs) : le tracteur
-- n'en porte pas, il est lu pour son braquage et pour ne pas être pris pour un obstacle.
-- Chaque benne est mesurée sur sa propre carrosserie, une fois, par des rayons qui ne gardent que ses propres
-- collisions :
-- - largeur, longueur et hauteur réelles (la fiche du jeu ne sert qu'à savoir où chercher) ;
-- - profil de son avant et de son arrière : à chaque hauteur, l'endroit où la carrosserie commence vraiment
--   (timon, paroi de caisse) ; les quatre angles sont les bouts de ces profils.
--
-- Quand l'ensemble roule dans un champ, le passage de chaque benne est regardé devant son profil avant en
-- marche avant, derrière son profil arrière en recul, sur toute sa largeur et toute sa hauteur (branches), sans
-- trou : des boîtes posées devant chaque plaque du profil (overlapBox, géométrie exacte), dans le sens où la
-- plaque se déplace vraiment (vitesse du point, virage compris). Les plaques des angles débordent de SIDE au
-- large. Une seule boîte par élément tant que rien n'est dans son passage ; sinon la distance est cherchée
-- plaque par plaque, en coupant en deux. La vitesse est limitée à ce qui permet de s'arrêter à MARGIN de ce qui
-- est vu ; à MARGIN, arrêt, roues laissées comme elles sont. Seul le sens de marche demandé est regardé : un
-- ensemble arrêté devant un objet peut repartir dans l'autre sens.
-- En virage, le flanc intérieur d'une benne coupe le virage et son arrière déborde à l'extérieur : la place que
-- chaque élément va occuper est regardée aussi, sur ROLL_STEPS poses prévues jusqu'à la distance d'arrêt. Ces
-- poses viennent du trajet simulé de l'ensemble (FPClearSense.simulate : tracteur sur l'arc de ses roues,
-- remorques qui suivent leur attelage) avec le braquage RÉEL des roues, lu à chaque image, à l'arrêt aussi : un
-- ensemble arrêté en virage devant un poteau ne repart pas dessus, et repart si ses roues tournent ailleurs.
-- En virage, les boîtes droites des faces ne regardent que jusqu'où la courbe s'en écarte de CURVE_OFF (elles
-- verraient sinon, tout droit, ce que le virage évite) ; plus loin, ce sont ces poses qui regardent.
-- Ce qui est déjà dans la place de l'élément (un bras de vidange au-dessus de la caisse) n'est pas compté par ce
-- contrôle-là.
--
-- Ne comptent pas : l'ensemble lui-même, le sol, les plantes cultivées, les zones de détection (même tri que le
-- capteur de dégagement, FPClearSense.test ; un joueur à pied ou un animal compte). Un engin qui s'éloigne compte
-- pour sa vitesse.
-- La machine que la benne suit ou rejoint pour la vider (moissonneuse, ensileuse) ne compte pas non plus, avec sa
-- barre de coupe et sa goulotte : la benne roule contre elle et sous sa goulotte, sa conduite d'origine garde
-- seule ses distances. Tout le reste reste regardé pendant ce temps (arbres, poteaux, autres engins, joueurs).
-- Une arracheuse reste vue : sa benne s'arrête avant elle (RootHarvesterLane.lua).
-- Sur la route, rien ne change : les capteurs de route d'origine restent seuls.
--
-- Branché sur AutoDrive.driveInDirection (enveloppe posée au chargement, aucune ligne dans les fichiers
-- d'origine) : toute la conduite d'un ensemble passe par là, avec son sens de marche et sa vitesse.
-- Lu aussi par RootHarvesterLane.lua (angles de la caisse le long d'une arracheuse ; stopInfo : benne arrêtée
-- devant la machine qu'elle rejoint).
-- Une erreur dans ce fichier coupe le capteur pour ce véhicule (fpCornerOff) et ne retient jamais personne.
-- Journal privé : « [AD-Angle] » dans la section bennes.
-- ============================================================================================================

FPCornerSense = {}
local K = FPCornerSense

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
K.MARGIN = 0.30        -- m : arrêt à cette distance de ce qui est vu
K.SIDE = 0.10          -- m : les rayons des angles partent à ça au large de la carrosserie
K.REACT = 0.3          -- s comptées avant le freinage
K.BRAKE = 2.0          -- m/s² de freinage comptés
K.RANGE_MIN = 1.5      -- m regardés au moins
K.RANGE_MAX = 12       -- m regardés au plus
K.BAND = 0.25          -- m : hauteurs voisines réunies en une plaque si la carrosserie y commence à ça près
K.STEPS = 7            -- coupes en deux pour la distance (portée / 128)
K.ROLL = 0.10          -- m au large des flancs, sur les poses prévues en virage
K.ROLL_IN = 0.03       -- m en dedans des bords : ce qui y est déjà n'est pas compté sur les poses prévues
K.ROLL_STEPS = 5       -- poses prévues sur la distance d'arrêt
K.ROLL_CUT = 4         -- coupes en deux entre deux poses
K.CURVE_OFF = 0.05     -- m : écart entre la courbe et la boîte droite d'une face, au bout de ce qu'elle regarde en virage
K.RANGE_TURN = 0.8     -- m regardés au moins par les faces en virage
K.TURN_DEG = 2         -- degrés de braquage, ou d'angle entre deux éléments : en dessous, l'ensemble va droit
K.FOLLOW = 1.0         -- m de plus que la marge derrière un engin qui s'éloigne : sa vitesse compte en entier au-delà
K.SLOW_LOG = 0.5       -- km/h sous la vitesse demandée : le ralentissement est écrit au journal
K.H_LOW = 0.5          -- m au-dessus du sol : rayon le plus bas
K.H_STEP = 0.6         -- m au plus entre deux hauteurs
K.H_MAX = 7            -- hauteurs au plus
K.TOP_IN = 0.05        -- m sous le dessus : rayon le plus haut
K.FACE_STEP = 0.7      -- m au plus entre deux colonnes en travers d'une face
K.FACE_MAX = 8         -- colonnes au plus
K.EDGE_IN = 0.08       -- m : colonnes des angles mesurées à ça en dedans du bord
K.COL = 0.25           -- m : pas de la mesure par le dessus, en travers
K.ROW = 0.5            -- m : pas de la mesure par le dessus, en long
K.WIN_SIDE = 0.5       -- m cherchés au large de la fiche du jeu, de chaque côté
K.WIN_END = 0.8        -- m cherchés au-delà de la fiche du jeu, devant et derrière
K.LOW_CUT = 0.3        -- m : en dessous, rien n'est mesuré
K.MOVE_MIN = 0.15      -- m/s : en dessous, le point est compté dans l'axe de son élément
K.CREEP = 0.8          -- km/h : vitesse d'approche la plus lente avant l'arrêt
K.CREEP_END = 0.08     -- m avant la marge : fin de l'approche lente
K.RESTART = 0.10       -- m de plus que la marge pour repartir après un arrêt
K.FIELD_MS = 400       -- ms entre deux lectures « dans un champ »
K.SIGN_MS = 1000       -- ms entre deux contrôles de la composition de l'ensemble
K.STALE_MS = 400       -- ms : au-delà, la vitesse d'un élément n'est plus connue
K.FOLLOW_UP = 8        -- niveaux remontés pour savoir si une collision appartient à la machine suivie
K.FREE_MS = 1500       -- ms sans rien voir : épisode fini (prochain ralentissement écrit au journal)

local sqrt, abs, floor, ceil, max, min = math.sqrt, math.abs, math.floor, math.ceil, math.max, math.min
local atan2 = math.atan2 or math.atan

local function now()
    return g_time or 0
end

local function log(fmt, ...)
    if ADTestLogs ~= nil and ADTestLogs.log ~= nil then
        ADTestLogs.log("bennes", "[AD-Angle] " .. fmt, ...)
    end
end

local function nameOf(vehicle)
    if vehicle ~= nil and vehicle.getName ~= nil then
        local ok, name = pcall(vehicle.getName, vehicle)
        if ok and name ~= nil then
            return tostring(name)
        end
    end
    return "?"
end

local function firstNode(vehicle)
    return vehicle.rootNode or (vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node) or nil
end

local function terrainAt(x, z)
    local mission = g_currentMission
    if mission ~= nil and mission.terrainRootNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        return getTerrainHeightAtWorldPos(mission.terrainRootNode, x, 0, z)
    end
    return 0
end

function K.mask()
    local f = CollisionFlag
    if f == nil then
        return 4294967295
    end
    return (f.DEFAULT or 0) + (f.STATIC_OBJECT or 0) + (f.TREE or 0) + (f.BUILDING or 0) + (f.VEHICLE or 0) + (f.DYNAMIC_OBJECT or 0)
        + (f.PLAYER or 0) + (f.ANIMAL or 0)
end

local function ownMask()
    return CollisionFlag ~= nil and CollisionFlag.VEHICLE or 4294967295
end

local function isTrigger(id)
    return id ~= nil and id ~= 0 and FieldWorkTaskGame ~= nil and FieldWorkTaskGame.isTriggerNode ~= nil and FieldWorkTaskGame.isTriggerNode(id) == true
end

-- ------------------------------------------------------------------------------------------------------------
-- L'ensemble : ses véhicules, ses éléments
-- ------------------------------------------------------------------------------------------------------------
local function trainOf(root)
    local list = { root }
    if root.getChildVehicles ~= nil then
        local ok, kids = pcall(root.getChildVehicles, root)
        if ok and type(kids) == "table" then
            for _, kid in ipairs(kids) do
                if kid ~= root then
                    list[#list + 1] = kid
                end
            end
        end
    end
    return list
end

-- benne : remorque qui bascule, ou remorque qui se vide (transbordeur) ; pas un outil de travail du champ
local function isBenne(vehicle)
    return vehicle.spec_trailer ~= nil
        or (vehicle.spec_dischargeable ~= nil and vehicle.spec_fillUnit ~= nil and vehicle.spec_workArea == nil and vehicle.spec_combine == nil)
end

local function signOf(list)
    local parts = {}
    for i, vehicle in ipairs(list) do
        parts[i] = tostring(firstNode(vehicle)) .. ":" .. tostring(vehicle.components ~= nil and #vehicle.components or 0)
    end
    return table.concat(parts, "|")
end

-- état des capteurs de l'ensemble de root ; refait quand sa composition change
function K.state(root)
    local st = root.fpCorner
    local t = now()
    if st ~= nil and t >= st.signT and t - st.signT < K.SIGN_MS then
        return st
    end
    local list = trainOf(root)
    local sign = signOf(list)
    if st ~= nil and st.sign == sign then
        st.signT = t
        return st
    end
    st = { sign = sign, signT = t, root = root, bodies = {}, byNode = {}, known = {}, benne = false, ready = false, rays = 0, boxes = 0, way = {}, roll = {}, legs = { { 0, 1, 0 } } }
    for _, vehicle in ipairs(list) do
        local sensed = vehicle ~= root and isBenne(vehicle) -- le tracteur et le reste de l'attelage n'ont pas de capteur
        if sensed then
            st.benne = true
        end
        for index, component in ipairs(vehicle.components or {}) do
            if component.node ~= nil and component.node ~= 0 then
                local body = {
                    vehicle = vehicle, node = component.node, index = index, done = not sensed, sensed = sensed,
                    name = nameOf(vehicle) .. (index > 1 and string.format(" (élément %d)", index) or ""),
                }
                st.bodies[#st.bodies + 1] = body
                st.byNode[component.node] = body
            end
        end
    end
    root.fpCorner = st
    return st
end

-- ------------------------------------------------------------------------------------------------------------
-- La machine suivie
-- ------------------------------------------------------------------------------------------------------------
-- La moissonneuse ou l'ensileuse que l'ensemble suit ou rejoint (tâche en cours, sinon machine attribuée à la
-- benne) ; nil sans machine, et nil pour une arracheuse, qui reste vue par les capteurs.
function K.followed(root)
    local ad = root.ad
    if ad == nil then
        return nil
    end
    local machine = nil
    local module = ad.taskModule
    if module ~= nil and module.getActiveTask ~= nil then
        local task = module:getActiveTask()
        if type(task) == "table" then
            machine = task.combine
        end
    end
    if machine == nil and ad.modes ~= nil and AutoDrive.MODE_UNLOAD ~= nil then
        local mode = ad.modes[AutoDrive.MODE_UNLOAD]
        if type(mode) == "table" then
            machine = mode.combine
        end
    end
    if type(machine) ~= "table" then
        return nil
    end
    if ADRootHarvester ~= nil and ADRootHarvester.isRoot ~= nil and ADRootHarvester.isRoot(machine) then
        return nil
    end
    if machine.getRootVehicle ~= nil then
        local ok, top = pcall(machine.getRootVehicle, machine)
        if ok and type(top) == "table" then
            machine = top
        end
    end
    if machine == root then
        return nil
    end
    return machine
end

-- retient la machine suivie et ses éléments (elle, sa barre de coupe, ce qu'elle porte), relus chaque seconde
function K.setFollow(st, machine)
    local t = now()
    if st.follow == machine and (machine == nil or (st.followT ~= nil and t >= st.followT and t - st.followT < K.SIGN_MS)) then
        return
    end
    st.follow, st.followT, st.followNodes, st.followKnown = machine, t, nil, nil
    if machine == nil then
        return
    end
    local nodes = {}
    for _, vehicle in ipairs(trainOf(machine)) do
        for _, component in ipairs(vehicle.components or {}) do
            if component.node ~= nil and component.node ~= 0 then
                nodes[component.node] = true
            end
        end
    end
    st.followNodes, st.followKnown = nodes, {}
    if st.followSaid ~= machine then
        st.followSaid = machine
        log("%s suit %s : cette machine, sa barre de coupe et sa goulotte ne comptent pas pour ses capteurs d'angles ; tout le reste reste regardé",
            nameOf(st.root), nameOf(machine))
    end
end

-- ce qui est touché appartient-il à la machine suivie ? (son véhicule, ou une collision accrochée sous un de ses éléments)
local function ofFollowed(st, id, object)
    local machine = st.follow
    if object ~= nil then
        if object == machine then
            return true
        end
        if object.getRootVehicle ~= nil then
            local ok, top = pcall(object.getRootVehicle, object)
            if ok and top == machine then
                return true
            end
        end
    end
    local known = st.followKnown[id]
    if known ~= nil then
        return known
    end
    local node, found = id, false
    for _ = 1, K.FOLLOW_UP do
        if node == nil or node == 0 then
            break
        end
        if st.followNodes[node] then
            found = true
            break
        end
        node = getParent(node)
    end
    st.followKnown[id] = found
    return found
end

-- élément de l'ensemble auquel appartient ce qu'un rayon a touché ; nil : pas à lui
function K.nodeBody(st, id)
    local known = st.known[id]
    if known ~= nil then
        return known or nil
    end
    local node, found = id, false
    for _ = 1, 6 do
        if node == nil or node == 0 then
            break
        end
        if st.byNode[node] ~= nil then
            found = st.byNode[node]
            break
        end
        node = getParent(node)
    end
    st.known[id] = found
    return found or nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Rayons
-- ------------------------------------------------------------------------------------------------------------
K.ray = {}

-- mesure : le plus proche de ce qui appartient à l'élément mesuré
function K.ray:onOwn(id, x, y, z, distance, nx, ny, nz, subShapeIndex, shapeId)
    if id ~= nil and id ~= 0 and distance ~= nil and (self.best == nil or distance < self.best) then
        if K.nodeBody(self.st, id) == self.body and not isTrigger(shapeId) then
            self.best = distance
        end
    end
    return true
end

local function castOwn(st, body, x, y, z, dx, dy, dz, length)
    local ray = K.ray
    ray.st, ray.body, ray.best = st, body, nil
    st.rays = st.rays + 1
    raycastAll(x, y, z, dx, dy, dz, length, "onOwn", ray, ownMask())
    return ray.best
end

-- ce qui compte comme un objet à ne pas toucher : nom, type (« fixe » / « engin »), véhicule
function K.obstacle(st, id, shapeId)
    if id == st.terrain or K.nodeBody(st, id) ~= nil then
        return nil
    end
    if shapeId ~= nil and shapeId ~= id and isTrigger(shapeId) then
        return nil
    end
    local mission = g_currentMission
    local object = mission ~= nil and mission.getNodeObject ~= nil and mission:getNodeObject(id) or nil
    if object == nil and getParent ~= nil then
        local parent = getParent(id)
        if parent ~= nil and parent ~= 0 and mission ~= nil and mission.getNodeObject ~= nil then
            object = mission:getNodeObject(parent)
        end
    end
    if st.follow ~= nil and ofFollowed(st, id, object) then
        return nil
    end
    local sense = FPClearSense
    if sense ~= nil and sense.test ~= nil then
        -- même tri que le capteur de dégagement
        local keep = sense.own
        sense.own = st.root
        local ok, skip = pcall(sense.test, id)
        sense.own = keep
        if ok then
            if skip ~= false then
                return nil
            end
            return tostring(sense.hitName or "?"), tostring(sense.hitKind or "fixe"), object
        end
    end
    if isTrigger(id) then
        return nil
    end
    if object ~= nil and object.getRootVehicle ~= nil then
        local ok, other = pcall(object.getRootVehicle, object)
        if ok and other == st.root then
            return nil
        end
        return nameOf(object), "engin", object
    end
    local okName, name = pcall(getName, id)
    return okName and tostring(name) or "?", "fixe", nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Mesure d'un élément sur sa propre carrosserie
-- ------------------------------------------------------------------------------------------------------------
-- profil d'une face : pour chaque colonne (en travers) et chaque hauteur, où commence la carrosserie
local function profile(st, body, zFrom, dir, length)
    local face = { z = {} }
    local dx, dy, dz = localDirectionToWorld(body.node, 0, 0, dir)
    for i, x in ipairs(body.xs) do
        local column, top = {}, 0
        for j, h in ipairs(body.hs) do
            local wx, wy, wz = localToWorld(body.node, x, body.g + h, zFrom)
            local d = castOwn(st, body, wx, wy, wz, dx, dy, dz, length)
            if d ~= nil then
                column[j] = zFrom + dir * d
                top = j
            end
        end
        -- sous une partie en surplomb (roues, châssis) : comptée à l'aplomb de ce qui est au-dessus ;
        -- au-dessus de la plus haute partie de la colonne : rien
        for j = top - 1, 1, -1 do
            if column[j] == nil then
                column[j] = column[j + 1]
            end
        end
        column.top = top
        face.z[i] = column
    end
    return face
end

-- le plus avancé (sens +1) ou le plus reculé (sens -1) d'une colonne ; nil : colonne vide
local function columnEnd(column, sense)
    local best = nil
    for j = 1, column.top do
        local z = column[j]
        if z ~= nil and (best == nil or (z - best) * sense > 0) then
            best = z
        end
    end
    return best
end

local function pointName(i, count, forwards)
    local face = forwards and "avant" or "arrière"
    if i == 1 then
        return "angle " .. face .. " droit"
    elseif i == count then
        return "angle " .. face .. " gauche"
    end
    return "face " .. face
end

-- plaques d'une face : pour chaque colonne, les hauteurs voisines où la carrosserie commence au même endroit.
-- Chaque plaque : sa largeur (x0 à x1), sa hauteur au-dessus du sol (y0 à y1), où elle commence (z)
local function buildPads(body, face, sense)
    local pads = {}
    local count, heights = #body.xs, #body.hs
    for i = 1, count do
        local column = face.z[i]
        local x0 = i == 1 and (body.xR - K.SIDE) or (body.xs[i - 1] + body.xs[i]) / 2
        local x1 = i == count and (body.xL + K.SIDE) or (body.xs[i] + body.xs[i + 1]) / 2
        local j = 1
        while j <= column.top do
            local z, last = column[j], j
            while last < column.top and abs(column[last + 1] - column[last]) <= K.BAND do
                last = last + 1
                if (column[last] - z) * sense > 0 then
                    z = column[last]
                end
            end
            local y0 = j == 1 and min(K.H_LOW, body.hs[1]) or (body.hs[j - 1] + body.hs[j]) / 2
            local y1 = last == heights and body.top or (body.hs[last] + body.hs[last + 1]) / 2
            pads[#pads + 1] = { x0 = x0, x1 = x1, y0 = y0, y1 = y1, z = z, point = pointName(i, count, sense > 0) }
            face.x0, face.x1 = face.x0 ~= nil and min(face.x0, x0) or x0, face.x1 ~= nil and max(face.x1, x1) or x1
            face.y0, face.y1 = face.y0 ~= nil and min(face.y0, y0) or y0, face.y1 ~= nil and max(face.y1, y1) or y1
            if face.lead == nil or (z - face.lead) * sense > 0 then
                face.lead = z
            end
            if face.trail == nil or (z - face.trail) * sense < 0 then
                face.trail = z
            end
            j = last + 1
        end
    end
    face.pads = pads
end

function K.measure(st, body)
    local node, vehicle = body.node, body.vehicle
    local size = type(vehicle.size) == "table" and vehicle.size or {}
    local width, length = tonumber(size.width) or 3, tonumber(size.length) or 6
    local height = tonumber(size.height) or 4
    if height < 1 or height > 6 then
        height = 4
    end
    body.done = true
    body.sheetWidth, body.sheetLength = width, length
    -- où chercher : la boîte de la fiche du jeu, vue depuis cet élément
    local first = firstNode(vehicle)
    local sx, sy, sz = localToWorld(first, tonumber(size.widthOffset) or 0, 0, tonumber(size.lengthOffset) or 0)
    local cx, _, cz = worldToLocal(node, sx, sy, sz)
    local hw, hl = width / 2 + K.WIN_SIDE, length / 2 + K.WIN_END
    local ox, oy, oz = getWorldTranslation(node)
    local g = terrainAt(ox, oz) - oy -- le sol, dans le repère de l'élément
    body.g = g
    local raysBefore = st.rays
    -- 1. par le dessus : emprise et hauteurs
    local reach = height + 1.5
    local dx, dy, dz = localDirectionToWorld(node, 0, -1, 0)
    local cols, rows = max(2, floor(2 * hw / K.COL + 0.5)), max(2, floor(2 * hl / K.ROW + 0.5))
    local xMin, xMax, zMin, zMax, top = nil, nil, nil, nil, nil
    local rowTop, rowZ = {}, {}
    for r = 0, rows do
        local z = cz - hl + r * (2 * hl / rows)
        for c = 0, cols do
            local x = cx - hw + c * (2 * hw / cols)
            local wx, wy, wz = localToWorld(node, x, g + reach, z)
            local d = castOwn(st, body, wx, wy, wz, dx, dy, dz, reach - K.LOW_CUT)
            if d ~= nil then
                local h = reach - d
                xMin, xMax = xMin ~= nil and min(xMin, x) or x, xMax ~= nil and max(xMax, x) or x
                zMin, zMax = zMin ~= nil and min(zMin, z) or z, zMax ~= nil and max(zMax, z) or z
                top = top ~= nil and max(top, h) or h
                if rowTop[r] == nil then
                    rowZ[#rowZ + 1] = r
                    rowTop[r] = h
                else
                    rowTop[r] = max(rowTop[r], h)
                end
            end
        end
    end
    if top == nil then
        body.ok = false
        return false
    end
    -- 2. bords gauche et droit, au centimètre : rayons en travers sur cinq coupes
    local xL, xR = nil, nil
    local lx, ly, lz = localDirectionToWorld(node, -1, 0, 0)
    local span = (xMax - xMin) + 1.0
    local picks = min(5, #rowZ)
    for k = 1, picks do
        local r = rowZ[max(1, min(#rowZ, floor((k - 0.5) * #rowZ / picks) + 1))]
        local z = cz - hl + r * (2 * hl / rows)
        local hTop = rowTop[r]
        for _, h in ipairs({ hTop * 0.3, hTop * 0.5, hTop * 0.75, hTop - 0.08 }) do
            if h >= K.LOW_CUT then
                local wx, wy, wz = localToWorld(node, xMax + 0.5, g + h, z)
                local d = castOwn(st, body, wx, wy, wz, lx, ly, lz, span)
                if d ~= nil and (xL == nil or xMax + 0.5 - d > xL) then
                    xL = xMax + 0.5 - d
                end
                wx, wy, wz = localToWorld(node, xMin - 0.5, g + h, z)
                d = castOwn(st, body, wx, wy, wz, -lx, -ly, -lz, span)
                if d ~= nil and (xR == nil or xMin - 0.5 + d < xR) then
                    xR = xMin - 0.5 + d
                end
            end
        end
    end
    xL, xR = xL or (xMax + K.COL / 2), xR or (xMin - K.COL / 2)
    if xL - xR < 0.3 then
        body.ok = false
        return false
    end
    body.xL, body.xR, body.top = xL, xR, top
    -- 3. profils avant et arrière
    local across = xL - xR - 2 * K.EDGE_IN
    local nx = max(2, min(K.FACE_MAX, ceil(across / K.FACE_STEP) + 1))
    body.xs = {}
    for i = 1, nx do
        body.xs[i] = xR + K.EDGE_IN + (i - 1) * across / (nx - 1)
    end
    body.hs = {}
    local high = top - K.TOP_IN
    if high <= K.H_LOW + 0.2 then
        body.hs[1] = max(K.LOW_CUT, high)
    else
        local nh = max(2, min(K.H_MAX, ceil((high - K.H_LOW) / K.H_STEP) + 1))
        for j = 1, nh do
            body.hs[j] = K.H_LOW + (j - 1) * (high - K.H_LOW) / (nh - 1)
        end
    end
    local run = (zMax - zMin) + 2.0
    body.front = profile(st, body, zMax + 1.0, -1, run)
    body.rear = profile(st, body, zMin - 1.0, 1, run)
    buildPads(body, body.front, 1)
    buildPads(body, body.rear, -1)
    -- 4. les quatre angles : { en travers, en long } dans le repère de l'élément
    local zF, zB = zMax + K.ROW / 2, zMin - K.ROW / 2
    local fl, fr = columnEnd(body.front.z[nx], 1), columnEnd(body.front.z[1], 1)
    local rl, rr = columnEnd(body.rear.z[nx], -1), columnEnd(body.rear.z[1], -1)
    body.corners = { FL = { xL, fl or zF }, FR = { xR, fr or zF }, RL = { xL, rl or zB }, RR = { xR, rr or zB } }
    body.zF, body.zB = max(fl or zF, fr or zF), min(rl or zB, rr or zB)
    for i = 1, nx do
        local f, b = columnEnd(body.front.z[i], 1), columnEnd(body.rear.z[i], -1)
        if f ~= nil and f > body.zF then
            body.zF = f
        end
        if b ~= nil and b < body.zB then
            body.zB = b
        end
    end
    body.ok = true
    log("%s : %s mesuré sur sa carrosserie : %.2f m de large (fiche du jeu %.2f), %.2f m de long (fiche %.2f), %.2f m de haut ; angles avant à %.2f m (gauche) et %.2f m (droit) de son origine, angles arrière à %.2f m et %.2f m ; %d plaques à l'avant, %d à l'arrière, %d rayons de mesure",
        nameOf(st.root), body.name, xL - xR, width, body.zF - body.zB, length, top, body.corners.FL[2], body.corners.FR[2],
        -body.corners.RL[2], -body.corners.RR[2], #body.front.pads, #body.rear.pads, st.rays - raysBefore)
    return true
end

-- un élément de plus par appel ; true : tout l'ensemble est mesuré
function K.measureStep(st)
    if st.ready then
        return true
    end
    if raycastAll == nil then
        return false
    end
    for _, body in ipairs(st.bodies) do
        if not body.done then
            if not K.measure(st, body) then
                log("%s : %s pas mesuré (aucun rayon ne touche sa carrosserie) : pas de capteur d'angle sur cet élément", nameOf(st.root), body.name)
            end
            return false
        end
    end
    st.ready = true
    return true
end

-- élément mesuré de l'ensemble de root qui a ce nœud (la mesure avance d'un élément par appel) ; nil : pas prêt
function K.body(root, node)
    if root == nil or root.fpCornerOff == true or raycastAll == nil then
        return nil
    end
    local st = K.state(root)
    if not K.measureStep(st) then
        return nil
    end
    local body = st.byNode[node]
    if body ~= nil and body.ok then
        return body
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- En roulant
-- ------------------------------------------------------------------------------------------------------------
function K.onField(st)
    local t = now()
    if st.fieldT == nil or t < st.fieldT or t - st.fieldT >= K.FIELD_MS then
        st.fieldT, st.field = t, false
        if AutoDrive ~= nil and AutoDrive.checkIsOnField ~= nil then
            local seen = {}
            for _, body in ipairs(st.bodies) do
                if body.index == 1 and not seen[body.vehicle] then
                    seen[body.vehicle] = true
                    local x, y, z = getWorldTranslation(body.node)
                    if AutoDrive.checkIsOnField(x, y, z) then
                        st.field = true
                        break
                    end
                end
            end
        end
    end
    return st.field
end

-- vitesse et rotation d'un élément, d'après sa pose à l'image d'avant
local function motion(body, t)
    local x, y, z = getWorldTranslation(body.node)
    local dx, _, dz = localDirectionToWorld(body.node, 0, 0, 1)
    local flat = sqrt(dx * dx + dz * dz)
    if flat < 0.01 then
        dx, dz, flat = 0, 1, 1
    end
    dx, dz = dx / flat, dz / flat
    local yaw = atan2(dx, dz)
    local last = body.last
    if last == nil then
        last = { x = x, z = z, yaw = yaw, t = t, vx = 0, vz = 0, w = 0 }
        body.last = last
    elseif t ~= last.t then
        local s = (t - last.t) / 1000
        if s > 0 and s <= K.STALE_MS / 1000 then
            local turn = yaw - last.yaw
            if turn > math.pi then
                turn = turn - 2 * math.pi
            elseif turn < -math.pi then
                turn = turn + 2 * math.pi
            end
            -- lissé : la position d'un élément tremble d'une image à l'autre
            last.vx = 0.5 * last.vx + 0.5 * (x - last.x) / s
            last.vz = 0.5 * last.vz + 0.5 * (z - last.z) / s
            last.w = 0.5 * last.w + 0.5 * turn / s
        else
            last.vx, last.vz, last.w = 0, 0, 0
        end
        last.x, last.z, last.yaw, last.t = x, z, yaw, t
    end
    return x, z, dx, dz, last
end

-- vitesse (m/s) qui laisse s'arrêter sur clear mètres
local function stopSpeed(clear)
    if clear <= 0 then
        return 0
    end
    local lag = K.BRAKE * K.REACT
    return -lag + sqrt(lag * lag + 2 * K.BRAKE * clear)
end

-- sens (monde) et vitesse d'un point de l'élément dont way décrit le mouvement. En virage (way.a, way.b : poses de
-- son véhicule au début et au premier pas du trajet simulé), le sens est celui du point sur ce trajet, à l'arrêt
-- aussi ; sinon celui de sa vitesse mesurée, ou l'axe de l'élément s'il ne roule pas
local function pointWay(way, wx, wz)
    local last = way.last
    local rx, rz = wx - way.x, wz - way.z
    local pvx, pvz = last.vx + last.w * rz, last.vz - last.w * rx
    local along = (pvx * way.hx + pvz * way.hz) * way.sense
    local speed = along > K.MOVE_MIN and sqrt(pvx * pvx + pvz * pvz) or max(0, along)
    local a, b = way.a, way.b
    if a ~= nil then
        local dh = b.heading - a.heading
        local sn, cs = math.sin(dh), math.cos(dh)
        local ax, az = wx - a.x, wz - a.z
        local dx, dz = b.x + ax * cs + az * sn - wx, b.z - ax * sn + az * cs - wz
        local flat = sqrt(dx * dx + dz * dz)
        if flat > 0.01 then
            local n = flat * sqrt(1 + way.fy * way.fy)
            return dx / n, way.fy / sqrt(1 + way.fy * way.fy), dz / n, speed
        end
    elseif along > K.MOVE_MIN then
        local dx, dz = pvx / speed, pvz / speed
        local n = sqrt(dx * dx + way.fy * way.fy + dz * dz)
        return dx / n, way.fy / n, dz / n, speed
    end
    return way.fx, way.fy, way.fz, speed
end

local function reach(speed)
    return min(K.RANGE_MAX, max(K.RANGE_MIN, speed * K.REACT + speed * speed / (2 * K.BRAKE) + K.MARGIN + 0.5))
end

K.box = {}

function K.box:onOverlap(id)
    if id ~= nil and id ~= 0 and self.name == nil and (self.skip == nil or not self.skip[id]) then
        local name, kind, object = K.obstacle(self.st, id, nil)
        if name ~= nil then
            self.name, self.kind, self.object = name, kind, object
        end
    end
    return true
end

-- ce qui est déjà dans la place d'un élément
K.held = { ids = {}, n = 0 }

function K.held:onOverlap(id)
    if id ~= nil and id ~= 0 then
        self.ids[id] = true
        self.n = self.n + 1
    end
    return true
end

-- un objet à ne pas toucher dans la boîte qui part du point (wx, wy, wz) dans le sens (dx, dy, dz), de near à far
-- mètres, large de 2 x halfWidth en travers de ce sens et haute de 2 x halfHeight ?
local function probe(st, wx, wy, wz, dx, dy, dz, halfWidth, halfHeight, near, far)
    local box = K.box
    box.st, box.name, box.kind, box.object = st, nil, nil, nil
    local half = (far - near) / 2
    if half <= 0 or halfWidth <= 0 or halfHeight <= 0 then
        return false
    end
    local mid = near + half
    st.boxes = st.boxes + 1
    overlapBox(wx + dx * mid, wy + dy * mid, wz + dz * mid, -atan2(dy, sqrt(dx * dx + dz * dz)), atan2(dx, dz), 0,
        halfWidth, halfHeight, half, "onOverlap", box, K.mask(), true, true, true, true)
    return box.name ~= nil
end

-- la même, devant le rectangle (x0 à x1, y0 à y1 au-dessus du sol, en z) de l'élément
local function sweep(st, body, x0, x1, y0, y1, z, dx, dy, dz, near, far)
    local wx, wy, wz = localToWorld(body.node, (x0 + x1) / 2, body.g + (y0 + y1) / 2, z)
    return probe(st, wx, wy, wz, dx, dy, dz, (x1 - x0) / 2, (y1 - y0) / 2, near, far)
end

-- braquage réel des roues (degrés, + gauche) : moyenne des roues qui braquent, côté donné par rotatedTime ;
-- nil : illisible
function K.steer(root)
    local turned = root.rotatedTime
    local spec = root.spec_wheels
    if type(turned) ~= "number" or spec == nil or type(spec.wheels) ~= "table" then
        return nil
    end
    local sum, count = 0, 0
    for _, wheel in ipairs(spec.wheels) do
        local angle = (type(wheel.physics) == "table" and wheel.physics.steeringAngle) or wheel.steeringAngle
        if type(angle) == "number" and abs(angle) > 1e-4 then
            sum, count = sum + abs(angle), count + 1
        end
    end
    if count == 0 then
        if abs(turned) < 1e-4 then
            return 0
        end
        return nil
    end
    return math.deg(sum / count) * (turned > 0 and 1 or -1)
end

-- trajet simulé de l'ensemble sur sa distance d'arrêt, roues comme elles sont, et sa courbure ; nil : il va droit,
-- ou illisible
local function trackOf(st, sense, speed, bent)
    local simulate = FPClearSense ~= nil and FPClearSense.simulate or nil
    if simulate == nil or st.noTrack then
        return nil
    end
    local steer = K.steer(st.root)
    if steer == nil or (abs(steer) < K.TURN_DEG and not bent) then
        return nil
    end
    local horizon = reach(speed)
    local leg = st.legs[1]
    leg[1], leg[2], leg[3] = steer, sense, horizon
    local ok, track, _, wheelBase = pcall(simulate, st.root, st.legs, horizon / K.ROLL_STEPS)
    if not ok then
        st.noTrack = true
        log("%s : trajet simulé illisible, virages regardés par les faces avant et arrière seulement (%s)", nameOf(st.root), tostring(track))
        return nil
    end
    if type(track) ~= "table" or #track < 2 then
        return nil
    end
    -- courbure du trajet du tracteur (1/m)
    return track, math.tan(math.rad(steer)) / (type(wheelBase) == "number" and wheelBase > 0.5 and wheelBase or 2.8)
end

-- rang, dans les poses du trajet simulé, du véhicule dont le nœud est en (x, z)
local function partAt(poses, x, z)
    for i, pose in ipairs(poses) do
        if abs(pose.x - x) < 0.05 and abs(pose.z - z) < 0.05 then
            return i
        end
    end
    return nil
end

-- un objet à ne pas toucher à la place que l'élément occupera quand son véhicule sera entre les poses a et b du
-- trajet (part 0 à 1) ? roll : sa boîte, et sa pose par rapport à celle de son véhicule
local function rollHit(st, roll, a, b, part)
    local turn = b.heading - a.heading
    if turn > math.pi then
        turn = turn - 2 * math.pi
    elseif turn < -math.pi then
        turn = turn + 2 * math.pi
    end
    local heading = a.heading + turn * part
    local dh = heading - roll.h0
    local sn, cs = math.sin(dh), math.cos(dh)
    local x = a.x + (b.x - a.x) * part + roll.rx * cs + roll.rz * sn
    local z = a.z + (b.z - a.z) * part - roll.rx * sn + roll.rz * cs
    local yaw = roll.yaw0 + dh
    sn, cs = math.sin(yaw), math.cos(yaw)
    local box = K.box
    box.st, box.name, box.kind, box.object = st, nil, nil, nil
    box.skip = roll.skip
    st.boxes = st.boxes + 1
    overlapBox(x + roll.cx * cs + roll.cz * sn, roll.y, z - roll.cx * sn + roll.cz * cs, roll.pitch, yaw, 0,
        roll.hw, roll.hh, roll.hl, "onOverlap", box, K.mask(), true, true, true, true)
    box.skip = nil
    return box.name ~= nil
end

-- note ce qui est déjà dans la place de l'élément (sa boîte sans marge, à sa pose du moment (x, z, yaw))
local function rollHeld(st, roll, x, z, yaw)
    local held = K.held
    if held.n > 0 then
        for id in pairs(held.ids) do
            held.ids[id] = nil
        end
        held.n = 0
    end
    local sn, cs = math.sin(yaw), math.cos(yaw)
    local hw, hl = roll.hw - K.ROLL - K.ROLL_IN, roll.hl - K.ROLL_IN
    if hw > 0 and hl > 0 then
        st.boxes = st.boxes + 1
        overlapBox(x + roll.cx * cs + roll.cz * sn, roll.y, z - roll.cx * sn + roll.cz * cs, roll.pitch, yaw, 0,
            hw, roll.hh, hl, "onOverlap", held, K.mask(), true, true, true, true)
    end
    roll.skip = held.n > 0 and held.ids or nil
end

-- ce que voient les capteurs dans le sens demandé : vitesse permise (m/s) et ce qui limite ; nil : rien vu
function K.look(st, forwards)
    local t = now()
    local sense = forwards and 1 or -1
    local box = K.box
    st.terrain = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    local way = st.way
    local limit, found = nil, nil
    -- vitesse de l'ensemble ; ses éléments (tracteur compris) sont-ils en ligne ?
    local fastest, yawFirst, bent = 0, nil, false
    for _, body in ipairs(st.bodies) do
        if body.ok or (body.index == 1 and not body.sensed) then
            local _, _, hx, hz, last = motion(body, t)
            fastest = max(fastest, sqrt(last.vx * last.vx + last.vz * last.vz))
            local yaw = atan2(hx, hz)
            if yawFirst == nil then
                yawFirst = yaw
            elseif abs(math.sin(yaw - yawFirst)) > math.sin(math.rad(K.TURN_DEG)) then
                bent = true
            end
        end
    end
    local track, curve = trackOf(st, sense, fastest, bent)
    local short = nil -- en virage : ce que les boîtes droites des faces regardent au plus
    if track ~= nil and curve ~= nil and abs(curve) > 1e-4 then
        short = max(K.RANGE_TURN, sqrt(2 * K.CURVE_OFF / abs(curve)))
    end
    for _, body in ipairs(st.bodies) do
        if body.ok then
            local face = forwards and body.front or body.rear
            if face.pads ~= nil and #face.pads > 0 then
                way.x, way.z, way.hx, way.hz, way.last = motion(body, t)
                way.fx, way.fy, way.fz = localDirectionToWorld(body.node, 0, 0, sense)
                way.sense = sense
                way.a, way.b = nil, nil
                local root = track ~= nil and firstNode(body.vehicle) or nil
                if root ~= nil then
                    local vx, _, vz = getWorldTranslation(root)
                    local part = partAt(track[1].poses, vx, vz)
                    if part ~= nil then
                        way.a, way.b = track[1].poses[part], track[2].poses[part]
                    end
                end
                -- 1. tout le passage de la face en une boîte, élargie de ce que ses deux bords s'écartent en virage
                local ax, _, az = localToWorld(body.node, face.x0, body.g, face.lead)
                local bx, _, bz = localToWorld(body.node, face.x1, body.g, face.lead)
                local adx, _, adz, aSpeed = pointWay(way, ax, az)
                local bdx, _, bdz, bSpeed = pointWay(way, bx, bz)
                local range = reach(max(aSpeed, bSpeed))
                if short ~= nil then
                    range = min(range, short)
                end
                local spread = range * max(abs(adx * way.hz - adz * way.hx), abs(bdx * way.hz - bdz * way.hx)) + 0.05
                local depth = (face.lead - face.trail) * sense
                if sweep(st, body, face.x0 - spread, face.x1 + spread, face.y0, face.y1, face.trail, way.fx, way.fy, way.fz, 0, depth + range) then
                    -- 2. plaque par plaque : distance de ce qui est dans son passage
                    for _, pad in ipairs(face.pads) do
                        local cx, _, cz = localToWorld(body.node, (pad.x0 + pad.x1) / 2, body.g, pad.z)
                        local dx, dy, dz, speed = pointWay(way, cx, cz)
                        local far = short ~= nil and min(reach(speed), short) or reach(speed)
                        if sweep(st, body, pad.x0, pad.x1, pad.y0, pad.y1, pad.z, dx, dy, dz, 0, far) then
                            local name, kind, object = box.name, box.kind, box.object
                            local near = 0
                            for _ = 1, K.STEPS do
                                local mid = (near + far) / 2
                                if sweep(st, body, pad.x0, pad.x1, pad.y0, pad.y1, pad.z, dx, dy, dz, near, mid) then
                                    far, name, kind, object = mid, box.name, box.kind, box.object
                                else
                                    near = mid
                                end
                            end
                            local gap = near -- l'objet commence entre near et far : compté au plus près
                            local clear = gap - K.MARGIN
                            local allowed = stopSpeed(clear)
                            if clear > 0 and object ~= nil and object.lastSpeedReal ~= nil then
                                -- engin qui s'éloigne dans le sens de la plaque : sa vitesse s'ajoute, en entier à
                                -- FOLLOW de la marge, de moins en moins plus près (suivi sans à-coups)
                                local node = firstNode(object)
                                if node ~= nil then
                                    local ox, _, oz = localDirectionToWorld(node, 0, 0, 1)
                                    local away = object.lastSpeedReal * 1000 * (object.movingDirection or 1) * (ox * dx + oz * dz)
                                    if away > 0 then
                                        allowed = allowed + away * min(1, clear / K.FOLLOW)
                                    end
                                end
                            end
                            if limit == nil or allowed < limit then
                                limit = allowed
                                found = found or {}
                                found.body, found.point, found.low, found.high = body, pad.point, pad.y0, pad.y1
                                found.gap, found.clear, found.name, found.kind = gap, clear, name, kind
                                found.sideways, found.object = nil, object
                            end
                        end
                    end
                end
            end
        end
    end
    -- 3. en virage : la place que chaque élément va occuper, sur les poses du trajet simulé
    if track ~= nil then
        local first = track[1].poses
        local roll = st.roll
        for _, body in ipairs(st.bodies) do
            local corners = body.ok and body.corners or nil
            local root = corners ~= nil and firstNode(body.vehicle) or nil
            if root ~= nil then
                local zf, zb = max(corners.FL[2], corners.FR[2]), min(corners.RL[2], corners.RR[2])
                local vx, _, vz = getWorldTranslation(root)
                local part = partAt(first, vx, vz)
                if part ~= nil and zf - zb > 0.2 and body.top > K.H_LOW + 0.1 then
                    local bx, _, bz = getWorldTranslation(body.node)
                    local hx, hy, hz = localDirectionToWorld(body.node, 0, 0, 1)
                    local yaw = atan2(hx, hz)
                    roll.cx, roll.cz = (body.xL + body.xR) / 2, (zf + zb) / 2
                    roll.hw, roll.hh, roll.hl = (body.xL - body.xR) / 2 + K.ROLL, (body.top - K.H_LOW) / 2, (zf - zb) / 2
                    local _, wy = localToWorld(body.node, roll.cx, body.g + (K.H_LOW + body.top) / 2, roll.cz)
                    roll.y, roll.pitch = wy, -math.asin(max(-1, min(1, hy)))
                    roll.rx, roll.rz, roll.h0, roll.yaw0 = bx - first[part].x, bz - first[part].z, first[part].heading, yaw
                    rollHeld(st, roll, bx, bz, yaw)
                    local before = track[1]
                    for k = 2, #track do
                        local step = track[k]
                        if rollHit(st, roll, before.poses[part], step.poses[part], 1) then
                            local name, kind, object = box.name, box.kind, box.object
                            local lo, hi = 0, 1
                            for _ = 1, K.ROLL_CUT do
                                local mid = (lo + hi) / 2
                                if rollHit(st, roll, before.poses[part], step.poses[part], mid) then
                                    hi, name, kind, object = mid, box.name, box.kind, box.object
                                else
                                    lo = mid
                                end
                            end
                            -- near : ce que l'ensemble peut encore rouler avant que l'élément y soit
                            local near = before.s + (step.s - before.s) * lo
                            local clear = near - K.MARGIN
                            local allowed = stopSpeed(clear)
                            if limit == nil or allowed < limit then
                                limit = allowed
                                found = found or {}
                                found.body, found.point, found.low, found.high = body, "passage en virage", K.H_LOW, body.top
                                found.gap, found.clear, found.name, found.kind = near, clear, name, kind
                                found.sideways, found.object = true, object
                            end
                            break
                        end
                        before = step
                    end
                    roll.skip = nil
                end
            end
        end
    end
    box.st, box.object = nil, nil
    way.last, way.a, way.b = nil, nil, nil
    return limit, found
end

-- vitesse à tenir pour un ensemble avec benne qui roule dans un champ.
-- Rend : false = arrêt ; un nombre = vitesse limite (km/h) ; nil = rien à changer
function K.cap(root, forwards, maxSpeed)
    if raycastAll == nil or overlapBox == nil then
        return nil
    end
    local st = K.state(root)
    if not st.benne then
        return nil
    end
    if not K.onField(st) then
        st.mode = nil
        return nil
    end
    K.setFollow(st, K.followed(root))
    if not K.measureStep(st) then
        return nil
    end
    local t = now()
    local limit, found = K.look(st, forwards)
    local who = nameOf(root)
    if limit == nil or limit * 3.6 >= maxSpeed then
        if st.mode ~= nil and (st.seenT == nil or t < st.seenT or t - st.seenT >= K.FREE_MS) then
            if st.mode == "stop" then
                log("%s : voie libre %s, l'ensemble repart après %.0f s d'arrêt", who, forwards and "devant" or "derrière", (t - (st.stopT or t)) / 1000)
            end
            st.mode = nil
        end
        return nil
    end
    st.seenT = t
    local what = string.format("%s de %s, entre %.2f et %.2f m de haut, à %.2f m%s de %s (%s)", found.point, found.body.name, found.low, found.high,
        found.gap, found.sideways and " à rouler" or "", tostring(found.name), tostring(found.kind))
    local slowest = limit * 3.6 <= K.CREEP
    local stop = slowest and (found.clear <= K.CREEP_END or (st.mode == "stop" and st.forwards == forwards and found.clear < K.RESTART))
    if stop then
        st.stopObject, st.stopName = found.object, found.name
        if st.mode ~= "stop" or st.forwards ~= forwards then
            st.mode, st.forwards, st.stopT = "stop", forwards, t
            log("%s : arrêt %s : %s ; marge %.2f m", who, forwards and "en marche avant" or "en recul", what, K.MARGIN)
        end
        return false
    end
    local speed = max(limit * 3.6, K.CREEP)
    if st.mode == nil or st.forwards ~= forwards then
        if speed <= maxSpeed - K.SLOW_LOG then
            st.mode, st.forwards = "slow", forwards
            log("%s : ralentit %s : %s ; vitesse limitée à %.1f km/h (demandée %.1f)", who, forwards and "en marche avant" or "en recul", what, speed, maxSpeed)
        end
    elseif st.mode == "stop" then
        st.mode = "slow"
        log("%s : repart doucement %s après %.0f s d'arrêt : %s", who, forwards and "en marche avant" or "en recul", (t - (st.stopT or t)) / 1000, what)
    end
    if speed < maxSpeed then
        return speed
    end
    return nil
end

-- l'ensemble de root est-il arrêté par ses capteurs d'angles en ce moment ? Rend : arrêté (true), l'engin vu (nil si
-- ce n'en est pas un), le sens demandé (true = marche avant), depuis combien de secondes, le nom de ce qui est vu
function K.stopInfo(root)
    local st = root ~= nil and root.fpCorner or nil
    if st == nil or st.mode ~= "stop" or st.seenT == nil then
        return false
    end
    local t = now()
    if t < st.seenT or t - st.seenT > K.STALE_MS then
        return false
    end
    return true, st.stopObject, st.forwards, (t - (st.stopT or t)) / 1000, st.stopName
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement : toute la conduite passe par AutoDrive.driveInDirection
-- ------------------------------------------------------------------------------------------------------------
local baseDriveInDirection = AutoDrive.driveInDirection
function AutoDrive.driveInDirection(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
    if allowedToDrive and maxSpeed ~= nil and maxSpeed > 0 and self ~= nil and self.fpCornerOff ~= true then
        local ok, result
        if FarmPilotCall ~= nil then
            ok, result = FarmPilotCall(K.cap, self, moveForwards ~= false, maxSpeed)
        else
            ok, result = pcall(K.cap, self, moveForwards ~= false, maxSpeed)
        end
        if not ok then
            self.fpCornerOff = true -- le capteur est coupé pour ce véhicule, il roule comme avant
        elseif result == false then
            allowedToDrive = false
        elseif result ~= nil then
            maxSpeed = result
        end
    end
    return baseDriveInDirection(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
end

return K
