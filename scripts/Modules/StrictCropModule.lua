-- ============================================================================================================
-- FarmPilot : StrictCropModule.lua
-- Bennes des ARRACHEUSES et des MOISSONNEUSES, réglage « éviter la culture » sur Strict : aucun mouvement sur la culture debout.
--
-- Historique :
-- - (25/12) champ 56, Ventor 4150, 7R Gen2 350 + Big Body, 1.8.0.9 : benne garée à 3,4 m de l'axe du rang que la machine
--   allait prendre (10:52:37), appelée goulotte au-dessus du rang pas encore arraché (10:53:10), trajet donné avec
--   5 tronçons dans la culture, puis reculs de 12, 2, 15 et 3 m dedans (10:54:40 à 10:55:38). Le contrôle laissait passer
--   les 12 premiers mètres, les 15 derniers, 20 m autour du bras et 40 % dans les virages ; les reculs ne la
--   regardaient pas.
--
-- - (25/12, 1.8.1.2) même champ, 12:58:41 : trajet en épingle (6 points, 180 degrés sur place) accepté, benne dans la culture à
--   14 km/h de 12:58:46 à 12:58:48. Le contrôle posait le tracteur sur le trait, qui restait sur le récolté ; le vrai demi-tour
--   fait 12 m de large. Et rien ne l'arrêtait en route. Depuis : trajet jugé aussi comme le tracteur le roule (visée et
--   braquage du conducteur), et toute la conduite freinée puis arrêtée avant la culture.
-- - (25/12, 1.8.1.4) benne de moissonneuse rejouée sur la carte du champ 56 : 3 trajets sur 12 passaient encore sur la
--   culture (337 m²). Depuis : mêmes règles que pour l'arracheuse. L'ensileuse garde les siennes.
--
-- Règles (Strict seulement ; Moyen et Off inchangés ; îlots oubliés et culture des champs voisins ignorés comme avant) :
-- - trajet : l'ensemble est posé tous les STEP m le long du trajet, remorque tirée par son attelage, de sa vraie position
--   jusqu'à la place finale, points ajoutés jusqu'au bras compris. Un point de la carrosserie sur la culture debout :
--   trajet refusé. Autre passage de la carte (TRACK_TRIES au plus, sans cet endroit), puis grille, sinon la benne attend ;
-- - tout trajet donné au conducteur par une autre recherche est coupé avant la culture ;
-- - machine qui roule, place visée trop près de la culture debout (rang de 3,3 m, ensemble de 3,17 m) : la place est décalée
--   vers le récolté (SHIFT m à la fois, PLACE_TRIES au plus) ; rien de propre : calcul quand même vers la moins mauvaise,
--   le contrôle du trajet et le frein décident (trajet partiel jusqu'au dernier point propre) ;
-- - machine arrêtée, place sous son bras sur la culture debout : aucun calcul, la benne
--   attend où elle est ; arracheuse pleine : elle est prévenue tout de suite (EmptyHarvesterTaskStuck.lua) ; moissonneuse
--   pleine : elle fait elle-même la place (FieldWorkTaskPocket.lua), la benne recalcule ;
-- - en roulant (trajet, poursuite, avance, recul) : la place de la carrosserie est calculée sur la distance d'arrêt, roues comme
--   elles sont ; la benne ralentit puis s'arrête STOP m avant la culture. Arrêtée 8 s sur son trajet : elle recule et recalcule
--   (sécurité « coincé », DrivePathModuleStuck.lua) ;
-- - recul derrière la remorque : arrêt avant la culture ;
-- - arracheuse arrêtée pas pleine, bras au-dessus de la culture : pas de benne appelée d'elle-même tant que c'est le cas
--   (appel à la main : la benne vient, et attend) ;
-- - recul sur sa propre trace (WaitForCallTaskMakeRoom.lua) : culture lue le long de la trace, sous les roues.
-- Tous réglages : une benne n'attend pas sur les rangs que l'arracheuse va prendre (ROW_AHEAD m).
--
-- Branché par : PathFinderModule (findBlockedStretch, rootTurnTolerates, pipeCropAllowed, trackCropClear, hasFinished,
-- update, startPathPlanningToPipe, startRearFallback), AutoDrive.driveInDirection, ADDrivePathModule (setWayPoints, update, followWaypoints),
-- ADSpecialDrivingModule (driveReverse), ADHarvestManager (update, assignUnloaderToHarvester), EmptyHarvesterTask, CatchCombinePipeTask, WaitForCallTask,
-- ADFieldPark (trainInRow, isSpotAllowed, isGoodWaitingPlace). Après WaitForCallTaskMakeRoom.lua. Lignes [AD-Strict].
-- ============================================================================================================

ADStrictCrop = {}
local S = ADStrictCrop

S.BODY = 0.1          -- m gardés de chaque côté de la carrosserie
S.STEP = 1            -- m entre deux positions de l'ensemble le long du trajet
S.START_NEAR = 15     -- m : points de départ derrière le nez, à cette distance au plus : passés
S.ROLL = 0.5          -- m entre deux positions du tracteur qui roule vraiment (braquage borné)
S.LOCK_S = 0.4        -- s pour braquer à fond
S.DRIVE_SPEED = 3.9   -- m/s comptés pour un trajet pas encore roulé (14 km/h)
S.DRIVE_MORE = 25     -- m roulés au plus en plus de la longueur du trait
S.NEAR_REACH = 30     -- m : en dessous, carrosserie contrôlée à chaque pas
S.AVOID = 2           -- m autour de l'endroit refusé, plus pris par la carte des passages pendant cette recherche
S.TRACK_TRIES = 5     -- autres passages cherchés avant la grille
S.SHIFT = 0.4         -- m : trajet qui frôle la culture, écarté d'autant à la fois
S.SHIFT_TRIES = 6     -- fois au plus
S.PLACE_TRIES = 10    -- fois SHIFT au plus : place visée écartée de la culture, machine qui roule (4 m)
S.PLACE_ROOM = 1.5    -- m de plus voulus entre la place décalée et la culture : en s'y alignant le nez du tracteur déborde
S.CUT = 1             -- m avant la culture : fin d'un trajet coupé
S.MODE_MS = 1000      -- ms entre deux lectures du réglage
S.GUARD_MS = 150      -- ms entre deux lectures derrière la remorque qui recule
S.BRAKE_MS = 100      -- ms entre deux lectures de la place avant la culture, en roulant
S.STOP = 0.6          -- m : arrêt à cette distance de la culture
S.REACT_S = 0.3       -- s roulées avant que le frein morde
S.CREEP = 1.5         -- km/h au moins tant que la culture est plus loin que STOP
S.HALT = 1.5          -- km/h : en dessous, frein serré
S.SOFT = 0.8          -- m/s² : freinage demandé avant la culture, plus doux que ce que le tracteur peut faire chargé
S.AHEAD = 1           -- m regardés à l'arrêt
S.BRAKE = 1.2         -- m/s² de freinage compté
S.STOPPED_MS = 500    -- ms : arrêt devant la culture encore valable
S.LOG_MS = 10000      -- ms entre deux lignes pareilles
S.WATCH_MS = 1000     -- ms entre deux contrôles de la carrosserie en roulant
S.CALL_MS = 1000      -- ms entre deux lectures de la place sous le bras, machine arrêtée
S.CALL_FULL = 0.99    -- trémie pleine : la benne est appelée quand même
S.RETRY_MS = 5000     -- ms entre deux essais quand la place sous le bras est sur la culture
S.ROW_AHEAD = 150     -- m de plan regardés devant la machine
S.ROW_SIDE = 3        -- m de chaque côté de la coupe (comme WaitForCallTaskMakeRoom.lua)
S.ROW_GAP = 0.5       -- m en plus
S.ROW_MS = 1000       -- ms entre deux contrôles d'une benne garée
S.ROW_AGAIN = 30000   -- ms avant de chercher encore une autre place

local function vname(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

local function length2(x, z)
    return MathUtil.vector2Length(x, z)
end

local function isStrict(vehicle)
    return CatchCombinePipeTask.approachMode("avoidFruit", vehicle) == "strict"
end

-- machine de cette benne ; pas encore appelée depuis le chargement : celle du champ où elle va
local function machineOf(vehicle)
    local harvester = ADRootHarvester.harvesterOf(vehicle)
    if harvester == nil and ADFieldPark ~= nil and ADFieldPark.findHarvester ~= nil then
        local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
        harvester = ADFieldPark.findHarvester(vehicle, x, z)
    end
    return harvester
end

local function isForRoot(vehicle)
    return ADRootHarvester.isRoot(machineOf(vehicle)) == true
end

local function isForGrain(vehicle)
    return ADRootHarvester.isGrain(machineOf(vehicle)) == true
end

-- benne d'une arracheuse ou d'une moissonneuse, culture sur Strict
function S.applies(vehicle)
    local ad = vehicle ~= nil and vehicle.ad or nil
    if ad == nil or ADRootHarvester == nil then
        return false
    end
    local now, c = g_time or 0, ad.fpStrictCrop
    if c == nil or now < c.t or now - c.t > S.MODE_MS then
        local mode = ad.stateModule ~= nil and ad.stateModule.getMode ~= nil and ad.stateModule:getMode() or AutoDrive.MODE_UNLOAD
        c = {t = now, v = mode == AutoDrive.MODE_UNLOAD and isStrict(vehicle) and (isForRoot(vehicle) or isForGrain(vehicle))}
        ad.fpStrictCrop = c
    end
    return c.v
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.StrictCropModule = fpp -- [morceau]
fpp.S, fpp.vname, fpp.length2, fpp.isStrict = S, vname, length2, isStrict -- [morceau]
source(Utils.getFilename("scripts/Modules/StrictCropModuleSweep.lua", g_currentModDirectory)) -- passage de l'ensemble sur la culture -- [morceau]
source(Utils.getFilename("scripts/Modules/StrictCropModulePath.lua", g_currentModDirectory)) -- recherche de trajet et place sous le bras -- [morceau]
source(Utils.getFilename("scripts/Modules/StrictCropModuleGuard.lua", g_currentModDirectory)) -- arrêt avant la culture et rangs à venir -- [morceau]
