-- ============================================================================================================
-- FarmPilot : AutonomousHeaderYard.lua
-- Mode Autonome, moissonneuse équipée seule : au départ, rien de dégagé le long de la route du champ (chemin étroit
-- entre deux haies, bout de la route en virage) : la remorque porte-barre est posée sur une place libre HORS de la
-- route, près du bout (cour de ferme, aire en béton, pré), et la moissonneuse y vient prendre sa barre.
--
-- Règle (15/11, champ 77 : le MF est resté au bout du chemin, de travers dans l'herbe contre la culture, la Lexion
-- n'arrivait pas devant le cadre ; « il y a pourtant de la place pour se stationner », l'aire en béton devant le
-- hangar ; choix 1) :
-- - Quand : rien de dégagé le long de la route (arrêt A, AutonomousHeaderSpot.lua) et pas de marche arrière dans
--   l'entrée du champ ; ou, une fois arrivé, côté de la barre encombré (avant le demi-tour par le réseau et avant
--   l'endroit plus loin sur le réseau). Une seule fois par amenée.
-- - Où : à moins de YARD_RADIUS m du bout de la route du champ, tous les YARD_STEP m, YARD_HEADINGS caps essayés.
-- - Place gardée seulement si :
--   - l'attelage entier (tracteur + remorque, YARD_HALF_WIDTH m de chaque côté de son axe) est hors de tout champ
--     (jamais dans la culture, jamais sur la terre d'un champ), hors de l'eau, sans marche (fossé, talus), sans
--     obstacle (bâtiment, clôture, arbre, véhicule), et à YARD_LANE_CLEAR m au moins de l'axe de toute route du
--     réseau (il ne bloque pas le chemin) ;
--   - le côté du cadre de la barre est dégagé comme partout ailleurs (isSideFree : place de la moissonneuse et son
--     approche) et ne touche pas la terre d'un AUTRE champ que celui à récolter ;
--   - la moissonneuse peut ensuite rejoindre le champ avec sa barre (afterPickupOk).
-- - Ordre : la plus proche du bout de la route d'abord, un cap qui demande de tourner beaucoup par rapport à la route
--   compte YARD_TURN_COST m de plus par degré. Au plus YARD_SPOTS places, à YARD_APART m au moins l'une de l'autre.
-- - Trouvée au départ : la route du tracteur est coupée YARD_LEAD m avant le point de route le plus proche de la
--   place, puis il y va par la recherche de chemin (jamais le secours qui traverse la culture), place par place
--   (ADHeaderPlaceTask). Arrivé : le côté de la barre est contrôlé de nouveau sur place (onArrival).
-- - Pas de chemin jusqu'à aucune place : comme avant (demi-tour par le réseau, puis endroit plus loin).
-- - Réglage YARD = false : comme avant.
--
-- (26/11) Dernier recours : place DANS le champ à récolter. Champ 80 : chemin en cul-de-sac, rien de dégagé le long du
-- chemin, le côté de la barre donnait sur le champ d'en face. « Au pire on mord dans le champ, le tracteur dans
-- l'alignement du champ, la moissonneuse derrière. »
-- - Quand : calculé un peu avant d'arriver (route connue, AutonomousHeaderSpot.lua, checkRouteStop : fieldOnRoute),
--   quand rien n'est dégagé le long de la route ni hors de la route, AVANT toute marche arrière de la remorque
--   (entrée du champ, croisement, en travers du chemin), gardées en secours ; ou une fois arrivé, côté de la barre
--   encombré, après la place hors de la route et le demi-tour par le réseau, AVANT l'endroit plus loin sur le
--   réseau et avant d'attendre au bout de la route (moveOn : fieldSpotTry). Une seule fois par amenée. Champ à
--   récolter inconnu : pas de place dans le champ.
-- - Où : le point suivi du tracteur dans le champ à récolter, à moins de FIELD_RADIUS m du bout de la route, tous
--   les FIELD_STEP m, FIELD_HEADINGS caps ; la plus proche du bout d'abord, dans le sens d'arrivée d'abord.
-- - Place gardée seulement si : tout l'attelage est dans le champ à récolter ou hors de tout champ (jamais un autre
--   champ, jamais la culture d'un autre champ), hors de l'eau, sans marche, sans obstacle, pas sur une route du
--   réseau ; le côté du cadre est dégagé, la culture du champ à récolter ne comptant pas (job.inField) ; la
--   moissonneuse rejoint le champ avec sa barre (elle y est déjà).
-- - Le tracteur y va par la recherche de chemin, la culture du champ à récolter ne comptant pas pour lui jusqu'à
--   ce qu'il soit ressorti du champ (t.ad.fpCropFree, PathFinderModuleEntrance.lua), jamais sur un autre champ
--   (pf.fpArea). La moissonneuse vient prendre sa barre avec les mêmes règles (ADHeaderFlow.fetchRules).
-- - Réglage FIELD_SPOT = false : comme avant.
--
-- Branché par : Modes/AutonomousHeaderSpot.lua (checkRouteStop : yardOnRoute ; moveOn et onArrival, enveloppés ici),
-- Modes/AutonomousHeader.lua (tractorStage, enveloppé ici : étape « yard »). Tâche : Tasks/HeaderDropTask.lua
-- (ADHeaderPlaceTask, avec label et i18n). Chargé par register.lua après AutonomousHeaderRoadBack.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.YARD = true              -- place hors de la route près du bout quand rien ne va le long de la route
ADHeaderFlow.YARD_RADIUS = 70         -- m autour du bout de la route du champ
ADHeaderFlow.YARD_STEP = 3            -- m entre deux places essayées
ADHeaderFlow.YARD_HEADINGS = 16       -- caps essayés par place
ADHeaderFlow.YARD_HALF_WIDTH = 2.0    -- m de chaque côté de l'axe de l'attelage
ADHeaderFlow.YARD_FRONT = 3           -- m devant le point suivi du tracteur
ADHeaderFlow.YARD_LANE_CLEAR = 2.0    -- m au moins entre l'attelage et l'axe d'une route du réseau
ADHeaderFlow.YARD_TURN_COST = 0.15    -- m de plus par degré entre le cap de la place et la route
ADHeaderFlow.YARD_SPOTS = 5           -- places essayées au plus
ADHeaderFlow.YARD_APART = 6           -- m entre deux places proposées
ADHeaderFlow.YARD_CHECKS = 800        -- places contrôlées au plus (côté de la barre)
ADHeaderFlow.YARD_LEAD = 15           -- m de route avant le point le plus proche de la place : le tracteur s'y arrête
ADHeaderFlow.YARD_ROOM = { 6, 12, 18 } -- (26/11 soir) m de place en plus essayés devant le cadre pour choisir le cap de la remorque ({} : premier cap qui passe)
ADHeaderFlow.YARD_FIT_GAIN = 4    -- (26/11 21:24) m de trajet que vaut 1 m de marge pour la moissonneuse au classement final des places
ADHeaderFlow.YARD_OPEN_GAIN = 2   -- (26/11 soir) m de trajet acceptés en plus par m d'espace libre autour de la place (0 : au plus près du bout)
ADHeaderFlow.YARD_OPEN_MAX = 21    -- m : espace libre compté au plus
ADHeaderFlow.YARD_ALIGN_GAIN = 12  -- (26/11 soir) m de marge que vaut un couloir qui débouche droit sur une route (0 : pas compté)
ADHeaderFlow.YARD_ALIGN_REACH = 15 -- m : la route compte si le bout du couloir en est à moins
ADHeaderFlow.YARD_AHEAD = 15          -- (26/11 soir) m sans obstacle devant le tracteur à la place : il en repart en marche avant (0 : pas contrôlé)
ADHeaderFlow.YARD_SKEW = 15           -- (26/11 soir) ° : côté du cadre contrôlé aussi remorque arrivée de biais de cet angle (0 : pas contrôlé)
-- (27/11) place hors de la route, « axe d'abord » : 25 m droits libres devant le cadre (jusqu'à la route s'il y en a une
-- plus près), largeur de la moissonneuse ; sinon la place est refusée, quel que soit le cap (0 : pas contrôlé)
ADHeaderFlow.YARD_SIDE_MAX = 20 -- m au plus contrôlés devant le cadre (couloir côté barre)
ADHeaderFlow.YARD_AXIS = 20
ADHeaderFlow.YARD_AXIS_SIDE = 0.5     -- m en plus de chaque côté de la moissonneuse
ADHeaderFlow.YARD_TALL = 8            -- m de haut lus au-dessus du sol pour l'axe et l'espace libre (toit d'une serre vide dedans)
-- (27/11) le tracteur finit sa pose en ligne droite sur au moins YARD_STRAIGHT m (2 longueurs d'attelage, bornées)
ADHeaderFlow.YARD_STRAIGHT = { 20, 36 } -- m au moins, au plus ({} : comme avant)
ADHeaderFlow.YARD_NO_STRAIGHT_COST = 100 -- m de plus au classement pour une place sans ligne droite de fin de pose
ADHeaderFlow.UNBLOCK_BACK = { 10, 6, 3 } -- (26/11 soir) m de recul droit essayés, le plus long d'abord, quand aucun trajet ne part de là ({} : aucun)
ADHeaderFlow.UNBLOCK_AHEAD = 6        -- m devant le tracteur : un objet fixe là = il est enfermé
ADHeaderFlow.FIELD_SPOT = true        -- (26/11) dernier recours : place dans le champ à récolter
ADHeaderFlow.FIELD_RADIUS = 48        -- m autour du bout de la route du champ
ADHeaderFlow.FIELD_STEP = 4           -- m entre deux places essayées
ADHeaderFlow.FIELD_HEADINGS = 8       -- caps essayés par place
ADHeaderFlow.FIELD_CHECKS = 300       -- places contrôlées au plus (côté de la barre)
ADHeaderFlow.FIELD_TRIES = 1500       -- places essayées au plus (attelage entier), les plus proches du bout d'abord
ADHeaderFlow.FIELD_NEAR_START = 12    -- m autour du départ d'un trajet toujours permis (arrêté au bord d'un champ)
ADHeaderFlow.FIELD_START_TIME = 120000 -- ms après l'attelage de la barre dans le champ : la culture du champ ne compte pas pour la moissonneuse
ADHeaderFlow.FIELD_HOLD_TIME = 600000 -- ms au plus pendant lesquelles la culture du champ ne compte pas pour le tracteur de la remorque
ADHeaderFlow.FIELD_MOVES = 2          -- autres places essayées dans le champ une fois la remorque dedans
ADHeaderFlow.FIELD_APART = 8          -- m autour d'une place du champ déjà essayée
ADHeaderFlow.FIELD_OFF_ROAD = 5       -- m au moins du réseau : la remorque est posée dans le champ, pas sur un chemin qui le traverse
-- (26/11 soir) place dans le champ à récolter : le cadre de la barre regarde l'intérieur du champ, le chemin est
-- derrière lui. La moissonneuse vient du chemin, attelle face au champ et part de là. false : n'importe quel sens
ADHeaderFlow.FIELD_FACING = true
ADHeaderFlow.FIELD_STRAIGHT = { 20, 14, 8 } -- (28/11) m de fin de pose en ligne droite dans le champ, le plus long d'abord
ADHeaderFlow.FIELD_FACING_HEADINGS = 16 -- caps essayés par place (le plus droit face au champ passe d'abord)
ADHeaderFlow.FIELD_FACING_RADIUS = 36 -- m autour du bout de la route du champ
ADHeaderFlow.FIELD_AHEAD = { 4, 10 }  -- m devant le cadre : le champ à récolter y est encore
ADHeaderFlow.FIELD_EDGE_MAX = 34      -- m au plus entre le cadre et le bord du champ derrière lui
ADHeaderFlow.FIELD_EDGE_STEP = 1      -- m entre deux points lus derrière le cadre
ADHeaderFlow.FIELD_NEAR_COST = 0.2    -- m de plus par m entre la place et le bout de la route
ADHeaderFlow.FIELD_SKEW_SIDE = 6      -- m à gauche et à droite du cadre où le bord du champ est lu aussi
ADHeaderFlow.FIELD_SKEW_RANGE = 8     -- m autour de la distance lue derrière le cadre
ADHeaderFlow.FIELD_SKEW_COST = 1.5    -- m de plus par m d'écart entre ces deux lectures (remorque de biais par rapport au bord)
ADHeaderFlow.FIELD_FRONT_GAP = 2      -- m en plus de FRONT_MIN_REAR entre la barre et le nez de la moissonneuse placée devant
ADHeaderFlow.FIELD_TURN_ROOM = 1      -- m en plus du rayon de la moissonneuse entre sa place devant la barre et le bord du champ

local function nameOf(v)
    return ADHeaderFlow.vehicleName(v)
end

local function log(fmt, ...)
    ADHeaderFlow.log(fmt, ...)
end

local function unit(x, z)
    local l = MathUtil.vector2Length(x, z)
    if l < 0.001 then
        return nil
    end
    return x / l, z / l
end

-- GIANTS : +x local (à gauche) du cap (dx, dz) = (dz, -dx)
local function toWorld(px, pz, dx, dz, lx, lz)
    return px + dz * lx + dx * lz, pz - dx * lx + dz * lz
end

local function groundY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return 0
    end
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

local function refNode(t)
    if t.getAISteeringNode ~= nil then
        local node = t:getAISteeringNode()
        if node ~= nil then
            return node
        end
    end
    return t.components[1].node
end

local function onField(x, z)
    return AutoDrive.checkIsOnField ~= nil and AutoDrive.checkIsOnField(x, groundY(x, z), z) == true
end

-- ------------------------------------------------------------------------------------------------------------
-- Routes du réseau autour
-- ------------------------------------------------------------------------------------------------------------
local function laneSegments(cx, cz, radius)
    local segs = {}
    local all = ADGraphManager.getWayPoints ~= nil and ADGraphManager:getWayPoints() or nil
    for _, wp in pairs(all or {}) do
        if MathUtil.vector2Length(wp.x - cx, wp.z - cz) <= radius then
            for _, outId in pairs(wp.out or {}) do
                local o = ADGraphManager:getWayPointById(outId)
                if o ~= nil then
                    table.insert(segs, { ax = wp.x, az = wp.z, bx = o.x, bz = o.z })
                end
            end
            if wp.out == nil or next(wp.out) == nil then
                table.insert(segs, { ax = wp.x, az = wp.z, bx = wp.x, bz = wp.z })
            end
        end
    end
    return segs
end

-- distance à la route la plus proche ; ensuite : le sens de ce bout de route (nil : point seul) et son départ
local function laneDistance(segs, x, z)
    local best, bdx, bdz, bax, baz = math.huge, nil, nil, nil, nil
    for _, s in ipairs(segs) do
        local vx, vz = s.bx - s.ax, s.bz - s.az
        local l2 = vx * vx + vz * vz
        local u = l2 > 0.0001 and math.max(0, math.min(1, ((x - s.ax) * vx + (z - s.az) * vz) / l2)) or 0
        local d = MathUtil.vector2Length(x - (s.ax + vx * u), z - (s.az + vz * u))
        if d < best then
            best = d
            bax, baz = s.ax, s.az
            if l2 > 0.0001 then
                local l = math.sqrt(l2)
                bdx, bdz = vx / l, vz / l
            else
                bdx, bdz = nil, nil
            end
        end
    end
    return best, bdx, bdz, bax, baz
end

ADHeaderFlow.YARD_ROAD_STOP = 3 -- (27/11) m : le couloir devant le cadre s'arrête quand son axe touche une route du réseau (0 : jamais)
local roadCache = { key = nil, segs = nil }

-- (27/11) distance, le long de l'axe (x, z) -> (dx, dz), où l'axe touche une route du réseau ; nil si pas avant maxAlong
function ADHeaderFlow.yardRoadAlong(x, z, dx, dz, maxAlong)
    if (ADHeaderFlow.YARD_ROAD_STOP or 0) <= 0 or ADGraphManager == nil then
        return nil
    end
    local key = string.format("%d:%d", math.floor(x / 40), math.floor(z / 40))
    if roadCache.key ~= key then
        roadCache.key = key
        roadCache.segs = laneSegments(x, z, 120)
    end
    local along = 2
    while along <= maxAlong do
        if laneDistance(roadCache.segs, x + dx * along, z + dz * along) <= ADHeaderFlow.YARD_ROAD_STOP then
            return along
        end
        along = along + 1
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11 soir) Place dans le champ à récolter : cadre face au champ, chemin derrière
-- ------------------------------------------------------------------------------------------------------------
-- m entre l'attelage de la barre et le milieu de la moissonneuse placée devant elle, remorque dans le champ : au plus
-- près (elle arrive déjà dans l'axe, en marche avant), pour mordre le moins possible dans le champ
function ADHeaderFlow.fieldFrontDistance(combine)
    local length = (combine ~= nil and combine.size ~= nil and combine.size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH
    local rear = (ADFetchToolTask ~= nil and ADFetchToolTask.FRONT_MIN_REAR) or 4
    return length / 2 + rear + ADHeaderFlow.FIELD_FRONT_GAP
end

-- (27/11) place hors de la route : m devant le cadre à garder libres. Essai du 27/11 16:33 (champ 80) : couloir de
-- 19 m accepté, mais la recherche de chemin vise 7 m plus loin que la place de la moissonneuse (11,6 m), en plein
-- dans la serre : « cible emmurée », aucun chemin, remorque renvoyée dans le champ. Couloir = place de la moissonneuse
-- + cible de la recherche de chemin + son rayon de braquage.
function ADHeaderFlow.yardSideDepth(combine)
    local runUp = (PathFinderModule ~= nil and PathFinderModule.PATHFINDER_TARGET_DISTANCE) or 7
    local radius = (combine ~= nil and AutoDrive.getDriverRadius ~= nil and AutoDrive.getDriverRadius(combine, true)) or 7
    local depth = ADHeaderFlow.fieldFrontDistance(combine) + runUp + radius
    -- (27/11, essai 1.3.4.3 : environ 25 m, place de 20 moissonneuses jugée encombrée) : 20 m au plus, la cible de la
    -- recherche de chemin (place + runUp) restant dedans ; le créneau de la moissonneuse rattrape les cas serrés
    local maxDepth = ADHeaderFlow.YARD_SIDE_MAX or 0
    if maxDepth > 0 then
        depth = math.min(depth, math.max(maxDepth, ADHeaderFlow.fieldFrontDistance(combine) + runUp))
    end
    return depth
end

-- m derrière le cadre à garder libres pour elle
function ADHeaderFlow.fieldSideDepth(combine)
    local length = (combine ~= nil and combine.size ~= nil and combine.size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH
    return ADHeaderFlow.fieldFrontDistance(combine) + length / 2
end

local function nearestWayPointId(x, z)
    local all = ADGraphManager.getWayPoints ~= nil and ADGraphManager:getWayPoints() or nil
    local best, bestD = nil, math.huge
    for _, wp in pairs(all or {}) do
        local d = MathUtil.vector2Length(wp.x - x, wp.z - z)
        if d < bestD then
            best, bestD = wp.id, d
        end
    end
    return best
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.AutonomousHeaderYard = fpp -- [morceau]
fpp.nameOf, fpp.log, fpp.unit, fpp.toWorld, fpp.groundY, fpp.refNode = nameOf, log, unit, toWorld, groundY, refNode -- [morceau]
fpp.onField, fpp.laneSegments, fpp.laneDistance, fpp.nearestWayPointId = onField, laneSegments, laneDistance, nearestWayPointId -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderYardSpots.lua", g_currentModDirectory)) -- recherche des places dans la cour -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderYardField.lua", g_currentModDirectory)) -- places dans le champ -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderYardLeave.lua", g_currentModDirectory)) -- impasse, déblocage et sortie de la cour -- [morceau]
