-- ============================================================================================================
-- FarmPilot : CornerSense.lua
-- Capteurs d'angles des bennes (23/12). Table globale FPCornerSense.
--
-- Les capteurs sont sur la benne (toutes les bennes de l'ensemble s'il y en a plusieurs), sur son tracteur et sur ce
-- qu'il porte devant lui (masse) (27/12 ; avant : la benne seulement). Un ensemble sans benne, une machine de récolte
-- ou un tracteur au travail du champ (FieldWorkTask, qui a ses propres capteurs) n'en ont pas sur le tracteur.
-- Tracteur : ses roues, que les rayons ne voient pas, sont ajoutées d'après leur place et leur taille dans le jeu.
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
-- Journal privé : « [AD-Angle] » dans la section bennes. Dessin : CornerSenseView.lua.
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
K.PULL_STEP = 0.2      -- m : la même chose sur le tracteur et son outil avant (capot étroit entre les ailes)
K.PULL_MAX = 14        -- colonnes au plus, tracteur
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
K.NOSE = 0.3           -- m : capot qui dépasse d'autant les ailes : regardé à part en virage
K.FRONT_TOOL = 0.5     -- m devant l'origine du tracteur : ce qu'il porte là est un outil avant
K.WHEEL_WIDTH = 0.6    -- m : largeur d'une roue quand le jeu ne la donne pas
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

function K.mask()
    local f = CollisionFlag
    if f == nil then
        return 4294967295
    end
    return (f.DEFAULT or 0) + (f.STATIC_OBJECT or 0) + (f.TREE or 0) + (f.BUILDING or 0) + (f.VEHICLE or 0) + (f.DYNAMIC_OBJECT or 0)
        + (f.PLAYER or 0) + (f.ANIMAL or 0)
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

-- outil porté devant le tracteur (masse) ; un chargeur, dont les bras bougent, n'est pas mesuré
local function isFrontTool(root, vehicle)
    local cylindered = vehicle.spec_cylindered
    if cylindered ~= nil and type(cylindered.movingTools) == "table" and next(cylindered.movingTools) ~= nil then
        return false
    end
    local node, base = firstNode(vehicle), firstNode(root)
    if node == nil or base == nil then
        return false
    end
    local _, _, z = localToLocal(node, base, 0, 0, 0)
    return z > K.FRONT_TOOL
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
        local benne = vehicle ~= root and isBenne(vehicle)
        local tractor = vehicle == root and root.spec_combine == nil
        local front = vehicle ~= root and not benne and root.spec_combine == nil and isFrontTool(root, vehicle)
        local sensed = benne or tractor or front -- le reste de l'attelage n'a pas de capteur
        if benne then
            st.benne = true
        end
        for index, component in ipairs(vehicle.components or {}) do
            if component.node ~= nil and component.node ~= 0 then
                local body = {
                    vehicle = vehicle, node = component.node, index = index, done = not sensed, sensed = sensed,
                    tractor = tractor, pulls = tractor or front, -- pulls : tracteur, ou ce qu'il porte devant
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
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.CornerSense = fpp -- [morceau]
fpp.K, fpp.atan2, fpp.now, fpp.log, fpp.nameOf, fpp.firstNode = K, atan2, now, log, nameOf, firstNode -- [morceau]
fpp.isTrigger = isTrigger -- [morceau]
source(Utils.getFilename("scripts/Sensors/CornerSenseShape.lua", g_currentModDirectory)) -- forme de la machine et relevé des points -- [morceau]
source(Utils.getFilename("scripts/Sensors/CornerSenseLook.lua", g_currentModDirectory)) -- obstacle devant les angles et vitesse -- [morceau]
return K
