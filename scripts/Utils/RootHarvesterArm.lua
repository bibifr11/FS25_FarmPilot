-- ============================================================================================================
-- FarmPilot : RootHarvesterArm.lua
-- Arracheuses : le bras de vidage se met à la hauteur qui laisse passer la benne (22/12).
--
-- D'où ça vient (22/12, 1.7.8.3, champ 56, Varitron 470, benne à rehausse) : la benne arrive par derrière le long de
-- la machine arrêtée ; le bout du bras est plus bas que le haut de la benne : l'attelage accroche le bras et pousse
-- la machine (relevé de 18h49 : 4,6 m vers l'avant et 7° en 4,5 s ; même scène à 19h13).
-- Sur ces machines le bras n'a qu'une position « sortie », mais sa hauteur se règle : ses éléments sont des outils
-- mobiles du jeu (spec_cylindered.movingTools), que la goulotte suit (Pipe:onMovingToolChanged).
--
-- Règle (arracheuses seulement, machine dépliée et bras sorti) :
-- - la benne appelée arrive à moins de NEAR : la machine mesure l'attelage de la benne par des rayons vers le bas
--   (le plus haut de tout l'attelage ; le plus haut de la bande qui passera sous le bras, du côté de la machine,
--   relevée tous les BIN le long de chaque élément), et le dessous de son bras par des rayons vers le haut ;
-- - benne en approche : le bras monte jusqu'à passer MARGIN au-dessus du plus haut de l'attelage ; il ne monte que de
--   ce qu'il faut, et ne bouge pas s'il est déjà assez haut ;
-- - benne arrêtée le long de la machine, sous le bras : le bras redescend en position de vidage, PLACE_MARGIN au-dessus
--   de ce que l'attelage a de plus haut à PLACE_WINDOW devant et derrière le bout du bras (et de ce que des rayons
--   trouvent sous lui à ce moment), jamais plus bas que là où il était avant. Levé, le bras est aussi plus court en
--   travers : tenu à MARGIN au-dessus de la ridelle, son bout restait 49 cm avant la caisse (23/12) ;
-- - benne en place qui bouge : une partie plus haute de l'attelage qui vient vers le bras le fait remonter avant
--   qu'elle y soit ; benne qui repart (plus vite que LEAVE_SPEED) : le bras remonte au-dessus de tout l'attelage ;
--   dans les deux cas la benne attend sur place tant que le bras monte (ADRootArm.clearFor) ;
-- - benne repartie (plus loin que FAR, ou plus de benne, pendant GONE_MS) : le bras revient où il était ; il attend
--   tant qu'un véhicule est encore dessous ;
-- - tant que le bras n'est pas assez haut, la benne ne s'engage pas dessous (ADRootArm.clearFor, lu par
--   RootHarvesterLane.lua) ; bras en haut de sa course et encore trop bas pour la bande de la benne : la benne reste
--   derrière le bras, le journal dit de combien il manque (le bras levé à la main la libère).
-- Les éléments du bras sont trouvés sur la machine elle-même : outils mobiles en rotation placés entre le châssis et
-- le bout du bras, essayés sur toute leur course (hauteur du bout du bras lue, élément remis en place dans la même
-- image) ; seuls ceux qui lèvent le bout du bras d'au moins MIN_GAIN servent. Machine sans élément de ce genre : rien
-- n'est commandé, les mesures sont écrites au journal et la règle du passage reste.
-- Commande : Cylindered.setAbsoluteToolRotation du jeu ; sinon la même suite que le grappin du chargeur
-- (LoaderTask.lua : rotation, onMovingToolChanged, Cylindered.setDirty, raiseDirtyFlags).
-- Mesure de l'attelage : des lignes de rayons serrés (SCAN_FINE) en travers puis en long de chaque élément, pour
-- qu'une ridelle mince ne passe pas entre deux rayons ; SCAN_RAYS rayons par image, une fois par benne (gardée
-- SCAN_KEEP).
--
-- Enveloppe posée au chargement (aucune ligne dans les fichiers d'origine) : ADHarvestManager:update.
-- Chargé par register.lua après RootHarvester.lua.
-- ============================================================================================================

ADRootArm = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages / constantes
-- ------------------------------------------------------------------------------------------------------------
ADRootArm.NEAR = 60             -- m : benne appelée à moins : le bras est pris en main
ADRootArm.FAR = 75              -- m : benne à plus (ou plus de benne) pendant GONE_MS : le bras revient où il était
ADRootArm.GONE_MS = 4000
ADRootArm.MARGIN = 0.30         -- m voulus entre le dessous du bras et le haut de ce qui passe dessous
ADRootArm.PLACE_MARGIN = 0.08   -- m voulus, benne arrêtée à sa place : juste au-dessus de la ridelle
ADRootArm.GATE_CLEAR = 0.15     -- m : à partir de là la benne peut s'engager (le bras finit de monter)
ADRootArm.MIN_CLEAR = 0.03      -- m : bras en haut de sa course, moins que ça au-dessus de la bande : pas de passage
ADRootArm.DEADBAND = 0.02       -- m
ADRootArm.LOWER_BAND = 0.06     -- m au-dessus de la hauteur voulue avant de redescendre (benne en place)
ADRootArm.MIN_GAIN = 0.15       -- m : un élément qui lève le bout du bras d'au moins ça règle la hauteur
ADRootArm.PROBES = 8            -- positions essayées sur la course d'un élément
ADRootArm.SLOWEST = 8000        -- ms : course entière d'un élément au plus lent
ADRootArm.FASTEST = 1500        -- ms : au plus vite
ADRootArm.UNDER_INTERVAL = 500  -- ms entre deux mesures du dessous du bras et de ce qui est sous lui
ADRootArm.RESTORE_INTERVAL = 200 -- ms : les mêmes mesures pendant que le bras revient où il était
ADRootArm.RAY_TOP = 6.5         -- m au-dessus du sol : départ des rayons vers le bas
ADRootArm.RAY_FLOOR = 0.25      -- m au-dessus du sol : fin des rayons vers le bas, départ des rayons vers le haut
ADRootArm.RAY_UP = 8            -- m : longueur des rayons vers le haut
ADRootArm.SCAN_FINE = 0.03      -- m entre deux rayons le long d'une ligne de mesure
ADRootArm.SCAN_ROWS = 0.4       -- m entre deux lignes en travers de l'attelage
ADRootArm.SCAN_COLS = 0.25      -- m entre deux lignes en long
ADRootArm.SCAN_EXTRA = 0.1      -- m mesurés au-delà de la taille donnée par le jeu
ADRootArm.SCAN_RAYS = 400       -- rayons de mesure de l'attelage par image, au plus
ADRootArm.SCAN_KEEP = 300000    -- ms : mesure d'un attelage gardée (même attelage, même bord de caisse)
ADRootArm.EDGE_WAIT = 2000      -- ms : attente du bord de caisse mesuré par RootHarvesterLane.lua avant de mesurer
ADRootArm.EDGE_CHANGE = 0.05    -- m : bord de caisse changé d'autant : nouvelle mesure
ADRootArm.BELOW_IN = 0.9        -- m vers la machine depuis le bout du bras : partie du bras dont le dessous compte
ADRootArm.BELOW_OUT = 0.4       -- m au-delà du bout du bras
ADRootArm.LIVE_ROWS = { -0.5, 0, 0.5 } -- m le long de la machine, autour du bout du bras : lignes sous le bras
ADRootArm.LIVE_ALONG = 0.7      -- m de part et d'autre du bout du bras : lignes en long sous le bras
ADRootArm.LIVE_BEYOND = 0.4     -- m au-delà du bout du bras
ADRootArm.LIVE_NEAR = 3         -- m : attelage à moins du bout du bras : ce qui est sous le bras est mesuré
ADRootArm.STRIP_WIDE = 0.45     -- m : écart de conduite compté autour de la voie pour la bande sous le bras
ADRootArm.STRIP_SURE = 0.10     -- m : la bande qui passe sous le bras même sans écart de conduite
ADRootArm.INSIDE = 0.10         -- m : bout du bras dans la caisse (ADRootLane.INSIDE quand il est chargé)
ADRootArm.DEFAULT_EDGE = 1.10   -- m : bord de caisse à cette distance de l'axe de la remorque quand il n'est pas mesuré
ADRootArm.DEFAULT_BELOW = 0.45  -- m entre le bout du bras et son dessous quand les rayons ne touchent pas le bras
-- [FP-DEBUT benne-bout-reel-du-bras]
ADRootArm.END_MAX = 1.0         -- m du point de vidage du jeu vers la machine : le bout réel du bras est cherché jusque-là
ADRootArm.END_BEYOND = 0.6      -- m au-delà du point de vidage : bras qui va jusque-là = le point de vidage est son bout
ADRootArm.END_MIN = 0.15        -- m : écart plus petit : le point de vidage est compté comme le bout du bras
ADRootArm.END_ALONG = 0.6       -- m de part et d'autre du point de vidage, le long de la machine
ADRootArm.END_LOW = 0.8         -- m sous le point de vidage : le corps de la machine, plus bas, n'est pas compté
ADRootArm.END_HIGH = 0.6        -- m au-dessus
ADRootArm.END_SLAB = 0.08       -- m : tranche du bout du bras où sa hauteur est lue
ADRootArm.END_WAIT = 500        -- ms entre deux mesures
ADRootArm.END_SAME = 0.03       -- m : deux mesures de suite aussi proches : le bout est gardé pour la partie
ADRootArm.END_TRIES = 20        -- mesures sans rien trouver, au plus
ADRootArm.END_LESS = 0.10       -- m : bras trop bas pour cette benne même en haut de sa course : sa place s'écarte d'autant
-- [FP-FIN benne-bout-reel-du-bras]
ADRootArm.DEFAULT_TOP = 4.0     -- m : haut de l'attelage quand rien ne le donne
ADRootArm.PLACE_STOP_MS = 1500  -- ms à l'arrêt sous le bras : benne en place
ADRootArm.STOP_SPEED = 0.0002   -- m/ms
ADRootArm.PARALLEL = 0.985      -- cosinus : attelage parallèle à la machine (10°)
ADRootArm.BIN = 0.5             -- m : pas du relevé de la bande sous le bras, le long de chaque élément de l'attelage
ADRootArm.PLACE_WINDOW = 1.5    -- m devant et derrière le bout du bras : ce qui règle sa hauteur, benne en place
ADRootArm.WINDOW_REACT = 0.5    -- s : cette fenêtre s'allonge avec la vitesse de la benne (réaction, puis freinage)
ADRootArm.WINDOW_BRAKE = 2.5    -- m/s²
ADRootArm.END_SKIP = 1.0        -- m aux deux bouts d'une remorque (paroi avant, porte) : pas sous le bras au vidage
ADRootArm.LEAVE_SPEED = 0.0007  -- m/ms : benne en place qui roule plus vite : elle repart, le bras remonte d'abord
ADRootArm.LOG_SETTLE = 700      -- ms : un état du bras tenu aussi longtemps est écrit au journal
ADRootArm.LOG_WAIT = 15000      -- ms entre deux lignes « trop bas »

local function log(fmt, ...)
    print(string.format("[FarmPilot Arracheuse] " .. fmt, ...))
end

local function vehicleName(vehicle)
    if vehicle ~= nil and vehicle.getName ~= nil then
        local ok, name = pcall(vehicle.getName, vehicle)
        if ok and name ~= nil then
            return tostring(name)
        end
    end
    return "?"
end

local function terrainAt(x, z)
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

local function rootNodeOf(vehicle)
    return vehicle.rootNode or (vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node) or nil
end

local function meters(value)
    return value ~= nil and string.format("%.2f", value) or "?"
end

-- ------------------------------------------------------------------------------------------------------------
-- Rayons (aussi pour RootHarvesterLane.lua)
-- ------------------------------------------------------------------------------------------------------------
ADRootArm.ray = { tags = {} }

function ADRootArm.ray:onHit(actorId, x, y, z, distance, nx, ny, nz, subShapeIndex, shapeId)
    if actorId ~= nil and actorId ~= 0 then
        local ok, tag = true, nil
        if self.want ~= nil then
            ok, tag = self.want(actorId, shapeId)
        end
        if ok then
            if self.best == nil or distance < self.best then
                self.best, self.bx, self.by, self.bz = distance, x, y, z
            end
            if tag ~= nil then
                local tags = self.tags
                if tags[tag] == nil or distance < tags[tag] then
                    tags[tag] = distance
                end
            end
        end
    end
    return true
end

-- le plus proche des objets touchés que want(actorId, shapeId) accepte : distance, x, y, z ; nil si aucun.
-- want peut rendre un repère en plus : ADRootArm.ray.tags[repère] = distance du plus proche de ce repère
function ADRootArm.cast(x, y, z, dx, dy, dz, length, mask, want)
    local ray = ADRootArm.ray
    ray.best, ray.want = nil, want
    for tag in pairs(ray.tags) do
        ray.tags[tag] = nil
    end
    if raycastAll == nil then
        return nil
    end
    raycastAll(x, y, z, dx, dy, dz, length, "onHit", ray, mask)
    ray.want = nil
    return ray.best, ray.bx, ray.by, ray.bz
end

-- objet du jeu (véhicule...) auquel appartient ce qu'un rayon a touché
function ADRootArm.ownerOf(id)
    local node = id
    for _ = 1, 4 do
        if node == nil or node == 0 then
            return nil
        end
        local object = g_currentMission:getNodeObject(node)
        if object ~= nil then
            return object
        end
        node = getParent(node)
    end
    return nil
end

local function rootOf(vehicle)
    if vehicle ~= nil and vehicle.getRootVehicle ~= nil then
        local ok, root = pcall(vehicle.getRootVehicle, vehicle)
        if ok and root ~= nil then
            return root
        end
    end
    return vehicle
end

local function setAxis(node, axis, value, rx, ry, rz)
    if axis == 1 then
        setRotation(node, value, ry, rz)
    elseif axis == 2 then
        setRotation(node, rx, value, rz)
    else
        setRotation(node, rx, ry, value)
    end
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.RootHarvesterArm = fpp -- [morceau]
fpp.log, fpp.vehicleName, fpp.terrainAt, fpp.rootNodeOf, fpp.meters, fpp.rootOf = log, vehicleName, terrainAt, rootNodeOf, meters, rootOf -- [morceau]
fpp.setAxis = setAxis -- [morceau]
source(Utils.getFilename("scripts/Utils/RootHarvesterArmTool.lua", g_currentModDirectory)) -- bras, hauteur et bout -- [morceau]
source(Utils.getFilename("scripts/Utils/RootHarvesterArmBelow.lua", g_currentModDirectory)) -- hauteur de la caisse sous le bras -- [morceau]
source(Utils.getFilename("scripts/Utils/RootHarvesterArmHold.lua", g_currentModDirectory)) -- position du bras pendant le vidage -- [morceau]
