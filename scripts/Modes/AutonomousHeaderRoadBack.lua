-- ============================================================================================================
-- FarmPilot : AutonomousHeaderRoadBack.lua
-- Mode Autonome, moissonneuse équipée seule : la remorque porte-barre est RECULÉE TOUT DROIT le long du chemin du
-- champ jusqu'à la route, la barre en travers du croisement. La moissonneuse, qui arrive par cette route, prend sa
-- barre de face, recule un peu, puis va au champ par le chemin.
--
-- Règle (13/11) :
-- - Quand : au départ, côté du cadre de la barre encombré au bout de la route du champ et rien de dégagé à moins de
--   BACKIN_PREFER m avant (culture des deux côtés du chemin). Essayé AVANT la marche arrière en biais dans l'entrée
--   du champ (AutonomousHeaderBackIn.lua), qui reste pour les endroits sans croisement.
-- - Le croisement est lu sur la route du tracteur, rien n'est écrit pour un endroit : le dernier tronçon droit de sa
--   route est le chemin du champ ; juste avant, la route le rejoint à peu près à angle droit (ROADBACK_SKEW). Le
--   croisement est le point où l'axe du chemin coupe l'axe de la route.
-- - Il faut : le cadre de la barre tourné vers la route d'où vient la moissonneuse (remorque dans l'axe du chemin,
--   l'avant vers le champ) ; la moissonneuse qui arrive par cette route, dans le même sens que le tracteur ; assez
--   de chemin droit après le croisement pour s'arrêter ROADBACK_BACK m plus loin que la place finale (au moins
--   ROADBACK_BACK_MIN) ; de l'autre côté de la route, la place de l'arrière de la remorque (ni culture, ni eau, ni
--   fossé, ni obstacle) ; devant le cadre, la route libre pour la moissonneuse (roues hors culture, pas d'obstacle
--   sur la largeur de la barre là où elle recule avec) ; et la route du croisement au champ assez large pour la
--   barre (AutonomousHeaderEntry.lua : roadFits).
-- - Le tracteur passe le croisement, suit le chemin, s'arrête dans son axe, puis recule tout droit
--   (Tasks/HeaderRoadBackTask.lua) jusqu'à ce que le cadre de la barre soit sur l'axe de la route.
-- - La moissonneuse s'arrête sur la route en face du cadre, son attelage à ROADBACK_KEEP m du croisement (au lieu de
--   l'arrêt habituel avant le chemin). Remorque en place : elle avance droit sur le cadre, sans détour par le réseau
--   ni recherche de chemin. Si elle n'est pas encore en face du cadre à ce moment-là (retenue plus tôt derrière la
--   remorque, encore en route), elle finit d'abord sa route jusqu'à cet arrêt.
-- - (13/11 soir) Elle n'arrive JAMAIS sur la barre par l'autre bout de la route (côté rabatteur) :
--   encore en route quand la remorque est en place, elle GARDE sa route jusqu'à son arrêt (rien n'est recalculé) ;
--   arrêtée plus tôt, sa nouvelle route repart du point qu'elle suivait (AutonomousHeaderFollow.lua : resumeStart)
--   et son arrivée est contrôlée (roadBackArrives : ses derniers points sont avant le croisement, sur l'axe de la
--   route). Route qui arrive par l'autre bout : les autres départs devant elle sont essayés (roadBackRouteStart) ;
--   aucun ne va : elle ne part pas, la remorque est déplacée (comme « pas de chemin jusqu'à la barre »).
-- - Barre prise : elle recule juste de la profondeur de la barre plus ROADBACK_EXIT_MARGIN m (pas la longue sortie
--   en marche arrière), attend que le tracteur soit reparti par le chemin, puis va au champ par le réseau.
-- - Recul pas réussi (bloqué, trop de travers, un coin dans la culture au bord du chemin, pas fini), ou cadre pas
--   tourné vers la route à la fin : endroit suivant, comme un endroit encombré (AutonomousHeaderSpot.lua : moveOn).
--   Remorque pas assez droite à l'arrêt : rien ne bouge, l'endroit est jugé comme d'habitude.
-- - Réglage ROADBACK = false : comme avant.
--
-- Branché par : Modes/AutonomousHeaderBackIn.lua (backInTry et startBackIn, enveloppés ici),
-- Modes/AutonomousHeader.lua (tractorStage « roadBack », monitor, goToHeader, AutonomousMode:reset et
-- startFetchAttach, enveloppés ici), Modes/AutonomousHeaderSpot.lua (moveOn, enveloppé ici), Modes/AutonomousHeaderFollow.lua
-- (followMonitor et followStopIndex, enveloppés ici), Modes/AutonomousFront.lua (afterFetch et fetchRoutePoint,
-- enveloppés ici), Modules/TrafficYieldModuleObstacles.lua (overlapCallback, enveloppé ici). Chargé par
-- register.lua après AutonomousHeaderEntry.lua et avant AutonomousHeaderHookup.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.ROADBACK = true               -- false : jamais de recul de la remorque jusqu'à la route
ADHeaderFlow.ROADBACK_SPAN = 60            -- m du bout de la route du tracteur : le chemin droit finit avant
ADHeaderFlow.ROADBACK_BASE = 8             -- m de route droite au moins pour y voir le chemin du champ
ADHeaderFlow.ROADBACK_CHORD_DEV = 0.75     -- m d'écart au plus à la ligne, sur cette longueur
ADHeaderFlow.ROADBACK_LANE_MAX = 80        -- m de chemin au plus du croisement au bout de la route
ADHeaderFlow.ROADBACK_SKEW = 25            -- ° d'écart à l'angle droit, au plus, entre la route et le chemin
ADHeaderFlow.ROADBACK_ROAD_STRAIGHT = 15   -- ° : route droite avant le croisement
ADHeaderFlow.ROADBACK_CORNER = 15          -- m du croisement au plus pour le dernier point de la route et le premier du chemin
ADHeaderFlow.ROADBACK_FACE = 25            -- ° au plus entre le cadre de la barre et la route d'où vient la moissonneuse
ADHeaderFlow.ROADBACK_ARRIVE = 30          -- ° au plus entre la route de la moissonneuse et celle du tracteur, au croisement
ADHeaderFlow.ROADBACK_FRAME_AT = 0         -- m après le croisement où le cadre de la barre s'arrête (0 = sur l'axe de la route)
ADHeaderFlow.ROADBACK_BACK = 20            -- m de recul : le tracteur s'arrête ça plus loin que sa place finale (la remorque a le temps de se remettre droite après le virage)
ADHeaderFlow.ROADBACK_BACK_MIN = 8         -- m de recul au moins (chemin court)
ADHeaderFlow.ROADBACK_END_MARGIN = 1       -- m de chemin gardés devant le tracteur arrêté
ADHeaderFlow.ROADBACK_ALIGN = 3            -- m de chemin au moins entre le virage et l'essieu de la remorque, à l'arrêt
ADHeaderFlow.ROADBACK_ROUTE_STEP = 5       -- m entre les points de la route ajoutés sur le chemin
ADHeaderFlow.ROADBACK_SPEED = 5            -- km/h
ADHeaderFlow.ROADBACK_SLOW = 2             -- km/h sur les derniers mètres
ADHeaderFlow.ROADBACK_SLOW_DISTANCE = 2.5  -- m
ADHeaderFlow.ROADBACK_STOP_LEAD = 0.3      -- m : l'arrêt est demandé ça avant la fin (le temps de freiner)
ADHeaderFlow.ROADBACK_START_SIDE = 2.3     -- m d'écart au milieu du chemin, au plus, pour l'essieu de la remorque au départ
ADHeaderFlow.ROADBACK_START_ANGLE = 12     -- ° d'écart au chemin, au plus, pour la remorque au départ
ADHeaderFlow.ROADBACK_MAX_HITCH = 40       -- ° entre tracteur et remorque : au-delà, arrêt (recul droit : ils restent presque alignés)
ADHeaderFlow.ROADBACK_CROP_CHECK = 250     -- ms entre deux contrôles des coins du tracteur et de la remorque (culture au bord du chemin)
ADHeaderFlow.ROADBACK_CROP_SHRINK = 0.3    -- m : les coins sont pris ça en dedans
ADHeaderFlow.ROADBACK_REAR_MARGIN = 1.5    -- m dégagés derrière la remorque, de l'autre côté de la route
ADHeaderFlow.ROADBACK_REAR_SIDE = 0.6      -- m dégagés de chaque côté de la remorque là où elle traverse
ADHeaderFlow.ROADBACK_WHEEL_MARGIN = 0.75  -- m de chaque côté de la moissonneuse (sol : culture, eau, fossé)
ADHeaderFlow.ROADBACK_APPROACH = 8         -- m devant l'attelage de la moissonneuse, contrôlés devant le cadre
ADHeaderFlow.ROADBACK_HEADER_MARGIN = 0.7  -- m de chaque côté de la barre (obstacles), là où la moissonneuse recule avec elle
ADHeaderFlow.ROADBACK_PREDICT = 0.5        -- m en plus de chaque côté pour un contrôle fait de loin
ADHeaderFlow.ROADBACK_KEEP = 12            -- m entre l'attelage de la moissonneuse arrêtée et le croisement (la place de se mettre dans l'axe du cadre)
ADHeaderFlow.ROADBACK_KEEP_MIN = 9         -- m au moins, quand la route tourne trop plus loin
ADHeaderFlow.ROADBACK_ROAD_SIDE = 4        -- m de l'axe de la route au plus, pour l'arrêt de la moissonneuse
ADHeaderFlow.ROADBACK_STOP_ANGLE = 20      -- ° au plus entre la route à cet arrêt et la route au croisement
ADHeaderFlow.ROADBACK_ROAD_FROM = 8        -- m avant le croisement : la route de la barre est contrôlée à partir de là
ADHeaderFlow.ROADBACK_EXIT_MARGIN = 2      -- m de recul après l'attelage, en plus de la profondeur de la barre
ADHeaderFlow.ROADBACK_FINAL = 3            -- m entre l'attelage de la moissonneuse et le cadre, au bout de son approche
ADHeaderFlow.ROADBACK_END_STRAIGHT = 5     -- m tout droit dans l'axe du cadre, au bout de son approche
ADHeaderFlow.ROADBACK_END_STRAIGHT_MIN = 2 -- m tout droit au moins, quand elle part de près
ADHeaderFlow.ROADBACK_JOIN_ANGLE = 25      -- ° au plus entre l'axe du cadre et la ligne par laquelle elle le rejoint
ADHeaderFlow.ROADBACK_APPROACH_MAX = 30    -- m devant le cadre au plus pour cette approche en ligne droite
ADHeaderFlow.ROADBACK_APPROACH_ANGLE = 35  -- ° au plus entre la moissonneuse et l'axe du cadre pour cette approche
ADHeaderFlow.ROADBACK_HANDOVER = 3         -- m avant son arrêt : venue de loin par le réseau, elle lâche la route là

local function unit(x, z)
    local l = MathUtil.vector2Length(x, z)
    if l < 0.001 then
        return nil
    end
    return x / l, z / l
end

local function dist(a, b)
    return MathUtil.vector2Length(a.x - b.x, a.z - b.z)
end

local function groundY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return 0
    end
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

-- profondeur et envergure de la barre
local function headerDims(header)
    if ADHeaderFlow.headerBox ~= nil then
        return ADHeaderFlow.headerBox(header)
    end
    local size = header ~= nil and header.size or nil
    local w, l = size ~= nil and size.width or 9, size ~= nil and size.length or 3
    return math.min(w, l), math.max(w, l)
end

-- m du repère de la moissonneuse à son attelage avant
local function jointAhead(combine, header)
    local ahead = ((combine.size ~= nil and combine.size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH) / 2
    local _, joint = ADAutonomousManager.matchFrontJoints(combine, header, false)
    if joint ~= nil and joint.jointTransform ~= nil then
        local jx, jy, jz = getWorldTranslation(joint.jointTransform)
        local _, _, z = worldToLocal(combine.components[1].node, jx, jy, jz)
        if z > 0.5 then
            ahead = z
        end
    end
    return ahead
end

-- ------------------------------------------------------------------------------------------------------------
-- Obstacles : la moissonneuse qui attend sur la route n'en est pas un
-- ------------------------------------------------------------------------------------------------------------
-- (le véhicule mis de côté par overlapIgnoreVehicle est la barre ; overlapIgnoreAlso en met un deuxième de côté)
if ADTrafficYieldModule ~= nil and ADTrafficYieldModule.overlapCallback ~= nil then
    local baseCallback = ADTrafficYieldModule.overlapCallback
    function ADTrafficYieldModule:overlapCallback(transformId)
        local also = self.overlapIgnoreAlso
        if also ~= nil and transformId ~= nil and transformId ~= 0 and g_currentMission ~= nil and g_currentMission.getNodeObject ~= nil then
            local object = g_currentMission:getNodeObject(transformId)
            if object == nil and getParent ~= nil then
                local parent = getParent(transformId)
                if parent ~= nil and parent ~= 0 then
                    object = g_currentMission:getNodeObject(parent)
                end
            end
            if object ~= nil and (object == also or (also.getRootVehicle ~= nil and AutoDrive:checkIsConnected(also:getRootVehicle(), object))) then
                return true
            end
        end
        return baseCallback(self, transformId)
    end
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.AutonomousHeaderRoadBack = fpp -- [morceau]
fpp.unit, fpp.dist, fpp.groundY, fpp.headerDims, fpp.jointAhead = unit, dist, groundY, headerDims, jointAhead -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderRoadBackPlan.lua", g_currentModDirectory)) -- calcul du recul depuis la route -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderRoadBackRun.lua", g_currentModDirectory)) -- exécution du recul depuis la route -- [morceau]
