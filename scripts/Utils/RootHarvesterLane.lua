-- ============================================================================================================
-- FarmPilot : RootHarvesterLane.lua
-- Arracheuses : la place de la benne le long de la machine, et son arrivée (22/12).
--
-- D'où ça vient (22/12, 1.7.8.3, champ 56, Varitron 470) : la place de côté met le MILIEU de la caisse sous le bout
-- du bras (CombineUnloaderMode:getPipeChaseWayPoint) : le bord de la caisse côté machine passe 1,3 m sous le bras.
-- La benne arrive aussi en biais : la poursuite roule droit vers sa place (FollowCombineTask:followChasePoint) ;
-- partie de 50 m derrière, dans la trace de la machine, la remorque coupe sous le bras. Relevé de 18h49 : la machine
-- arrêtée est poussée de 4,6 m et tournée de 7°.
--
-- Règle (arracheuses seulement, machine dépliée et bras sorti ; moissonneuse et ensileuse ne changent pas) :
-- - place : le bord de la caisse côté machine est sous le bout du bras, INSIDE à l'intérieur de la caisse. C'est le 0
--   du réglage « décalage de la goulotte » : en plus il éloigne la benne, tant que le rayon de vidage du jeu tombe
--   encore dans la caisse ; en moins il la rapproche, de NEAR_MAX au plus (le bras est plus bas vers son pied) et en
--   gardant NEAR_GAP avec la machine (un rayon qui tomberait au-delà du bord opposé éloigne la benne de ce qu'il faut
--   pour qu'il tombe dedans, à FAR_IN du bord) ;
-- - le bord de la caisse est mesuré sur la remorque, une fois : rayons vers le bas sur le volume de chargement que le
--   jeu utilise lui-même pour vider (masque FILLABLE, getFillUnitIndexFromNode) ;
-- - bout du bras : le plus près de la machine entre le bout du bras et le point où tombe le rayon de vidage du jeu
--   (dischargeNode.raycast), pour que le jeu voie la caisse ; bras tenu plus haut pendant l'arrivée de la benne
--   (RootHarvesterArm.lua) : c'est le bout du bras dans sa position de vidage qui compte (ADRootArm.atPlacePose) ;
--   Bout réel du bras (24/12, ADRootArm.findEnd) : sur la Ventor la buse s'arrête 71 cm avant le point de vidage du
--   jeu ; la place se règle sur la buse, le rayon de vidage tombe alors vers le milieu de la caisse ;
-- - arrivée : la benne vise un point de sa voie (la droite parallèle à la machine qui passe par sa place), devant
--   elle, et non la place elle-même : elle est dans l'axe avant d'arriver au bras ;
-- - bras pas encore assez haut (RootHarvesterArm.lua) : la benne s'arrête avant le bras et attend ; bras qui ne
--   dégage que la bande de la benne : elle ne passe dessous que dans l'axe de sa voie, sinon elle recule ;
-- - benne déjà sous le bras, qui remonte pour elle (elle repart, ou une partie plus haute de l'attelage vient vers
--   lui) : elle attend sur place qu'il soit assez haut ;
-- - en place : distance réelle du bout du bras dans la caisse et angle de la remorque écrits au journal, une fois le
--   bras en position ; bout du bras hors de la caisse et machine qui ne vide pas : la benne recule et revient
--   (PLACE_RETRY fois au plus) ;
-- - angles de la caisse (CornerSense.lua, 23/12) : les deux angles côté machine, mesurés sur la carrosserie,
--   disent de combien la benne est de travers et à quelle distance de la machine est chacun ; une benne qui
--   arriverait de travers à sa place (partie de trop près pour finir de se redresser) recule d'abord pour arriver
--   droite ; en place, les deux distances sont écrites au journal ;
-- - trait d'alignement (23/12) : le bord de la caisse côté machine est prolongé jusqu'au bout du bras. La distance
--   entre ce trait et le bout du bras est mesurée pendant toute l'arrivée, avec ce qui restera de travers à la
--   place ; la benne décale sa voie d'autant (SHIFT_MAX au plus), vers la machine ou au large ;
-- - benne qui vient par un trajet calculé (vidage à l'arrêt, EmptyHarvesterTask) : la place du trajet a été lue de
--   loin, avant la mesure de l'attelage. Une fois le bras réglé pour elle, la fin du trajet est remise sur la voie ;
-- - vidage à l'arrêt, plus rien ne tombe et le bout du bras (ou le rayon de vidage) est hors de la caisse en travers :
--   la benne recule et revient (PLACE_RETRY fois au plus tant que la trémie ne baisse pas).
--
-- Enveloppes posées au chargement (aucune ligne dans les fichiers d'origine) :
-- CombineUnloaderMode:getPipeChaseWayPoint, CombineUnloaderMode:getSideChaseOffsetX,
-- FollowCombineTask:followChasePoint, ADTaskModule:update. Chargé par register.lua après RootHarvesterArm.lua.
-- ============================================================================================================

ADRootLane = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages / constantes
-- ------------------------------------------------------------------------------------------------------------
ADRootLane.INSIDE = 0.10        -- m : bout du bras à l'intérieur de la caisse, depuis son bord côté machine
ADRootLane.FAR_IN = 0.20        -- m : le rayon de vidage du jeu tombe au moins à ça du bord de caisse opposé
ADRootLane.NEAR_GAP = 0.50      -- m gardés entre le flanc de la machine et l'attelage quand le réglage rapproche la benne
ADRootLane.NEAR_MAX = 0.50      -- m au plus vers la machine par le réglage : le bras descend vers son pied, la ridelle le toucherait
ADRootLane.BOX_OUT = 2.5        -- m : au-delà d'un point de la caisse, on est dehors (doublé si besoin)
ADRootLane.BOX_STEPS = 12       -- coupes en deux pour trouver un bord (moins de 1 mm)
ADRootLane.BOX_ROWS = { 0, 0.6, -0.6 } -- m le long de la caisse : le bord le plus étroit est gardé
ADRootLane.BOX_MIN = 0.8        -- m : largeur de caisse crédible
ADRootLane.BOX_MAX = 4.4
ADRootLane.BODY_HALF = 1.275    -- m : demi-caisse quand la mesure ne répond pas
ADRootLane.WALL = 0.17          -- m : épaisseur de paroi comptée dans ce cas
ADRootLane.BOX_RETRY = 5000     -- ms avant de remesurer une caisse qui n'a pas répondu
ADRootLane.POSE_REFRESH = 500   -- ms entre deux lectures du bout du bras dans sa position de vidage prévue
ADRootLane.LOG_SETTLE = 1000    -- ms : une place tenue aussi longtemps est écrite au journal
ADRootLane.LOOK_MIN = 3         -- m : point visé devant la benne, sur sa voie
ADRootLane.LOOK_MAX = 12
ADRootLane.LOOK_PER_M = 1.2     -- m de plus par mètre d'écart à la voie
ADRootLane.LOOK_AHEAD = 0.4     -- part de la distance restante jusqu'à la place
ADRootLane.ARM_ZONE = 1.0       -- m devant et derrière le bras : la zone du bras
ADRootLane.GATE_BEFORE = 1.5    -- m avant la zone du bras : arrêt du nez de la benne
ADRootLane.GATE_REACT = 0.5     -- s
ADRootLane.GATE_BRAKE = 2.5     -- m/s²
ADRootLane.GATE_FAR = 60        -- m : plus loin, la retenue est oubliée
ADRootLane.AXIS_GAP = 0.35      -- m : dans l'axe de la voie
ADRootLane.AXIS_COS = 0.9945    -- 6°
ADRootLane.BACK_WAIT = 20000    -- ms entre deux reculs demandés
ADRootLane.STOP_SPEED = 0.0002  -- m/ms
ADRootLane.PLACE_STOP_MS = 1500 -- ms à l'arrêt : la place est relevée au journal
ADRootLane.PLACE_RETRY_MS = 3000 -- ms à l'arrêt, bout du bras hors de la caisse : recul
ADRootLane.PLACE_SETTLE_MS = 12000 -- ms au plus : la place est relevée quand le bras a fini de se mettre en position
ADRootLane.PLACE_RETRY = 2
ADRootLane.HOLD_LOG_MS = 5000   -- ms sans retenue sous le bras avant d'en écrire une nouvelle au journal
ADRootLane.SKEW_ARRIVE = 2.5    -- degrés : benne qui arriverait plus de travers que ça à sa place : elle recule d'abord
ADRootLane.STRAIGHT_MIN = 1.5   -- m avant la place : en deçà, plus de recul pour arriver droite
ADRootLane.STRAIGHT_FAR = 25    -- m avant la place : au-delà, l'arrivée n'est pas encore prévue
ADRootLane.STRAIGHT_RETRY = 1   -- reculs pour arriver droite, par venue
ADRootLane.STRAIGHT_GONE = 40   -- m de la place : plus loin, la venue est finie (le compte des reculs repart)
ADRootLane.STUCK_WAIT = 1.0     -- s d'arrêt par les capteurs d'angles devant la machine avant de reculer
ADRootLane.STUCK_RETRY = 1      -- reculs de ce genre, par venue
ADRootLane.SHIFT_MAX = 0.30     -- m : décalage de la voie par le trait d'alignement, au plus
ADRootLane.SHIFT_FAR = 25       -- m avant la place : au-delà, pas encore de décalage
ADRootLane.SHIFT_HOLD = 1.0     -- m avant la place : en deçà, le décalage ne bouge plus
ADRootLane.SHIFT_GAP = 0.60     -- m : tracteur à moins de ça de sa voie, sinon le décalage attend
ADRootLane.SHIFT_LEFT = 0.15    -- part du décalage du tracteur qui arrive au moins au bord de la caisse
ADRootLane.SHIFT_LOG = 0.05     -- m : un décalage qui change d'autant est écrit au journal
ADRootLane.DRAW_SHARE = 0.7     -- part de la longueur de caisse comptée entre l'attelage et l'essieu, s'ils ne sont pas lisibles
ADRootLane.DRAW_MIN = 2.0       -- m
ADRootLane.CREEP_FROM = 0.97    -- part de la caisse (0 arrière, 1 avant) : bout du bras plus en avant = la benne avance encore
ADRootLane.CREEP_TO = 0.85      -- et s'arrête quand il est à ça
ADRootLane.CREEP_MAX = 15       -- m : avance au plus vers le bras, benne à sa place
ADRootLane.CREEP_FIELD = 2.0    -- m devant le nez : encore dans le champ en Strict, sinon elle n'avance pas
ADRootLane.STAY_LOG_MS = 15000  -- ms entre deux lignes « elle ne bouge pas »
ADRootLane.FLOW_STEP = 0.02     -- part de la trémie : elle a baissé d'autant = ça vide vraiment
ADRootLane.FLOW_CUT = 500       -- ms : coulée plus courte que ça = coulée hachée, pas une ligne de journal à chaque fois
ADRootLane.FLOW_NONE = 8000     -- ms sans que la trémie baisse, bout du bras hors de la caisse : la benne se replace
ADRootLane.RAY_EDGE = 0.05      -- m : rayon de vidage à moins de ça du bord de caisse : la coulée est hachée
ADRootLane.FIT_GAP = 0.05       -- m : fin du trajet à plus de ça de la voie : elle y est remise
ADRootLane.FIT_MAX = 1.2        -- m : au-delà, ce n'est pas le même côté ou pas la même place : trajet laissé
ADRootLane.FIT_MIN = 16         -- m de trajet restant au moins
ADRootLane.FIT_FLAT = 9         -- m avant la place : trajet entièrement sur la voie
ADRootLane.FIT_FLAT_FAR = 30    -- m : pareil quand la voie est plus près de la machine que le trajet (rien à écraser de ce côté)
ADRootLane.FIT_LOOK = 2         -- m entre deux lectures de la culture sous la partie décalée
ADRootLane.FIT_COS = 0.985      -- fin du trajet parallèle à la machine (10°)
ADRootLane.FIT_HALF = 1.5       -- m : demi-largeur de l'ensemble gardée dans le champ du côté du décalage (strict)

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

local function now()
    return g_time or 0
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
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.RootHarvesterLane = fpp -- [morceau]
fpp.log, fpp.vehicleName, fpp.now, fpp.rootOf = log, vehicleName, now, rootOf -- [morceau]
source(Utils.getFilename("scripts/Utils/RootHarvesterLaneBox.lua", g_currentModDirectory)) -- mesure de la benne et ligne d'approche -- [morceau]
source(Utils.getFilename("scripts/Utils/RootHarvesterLaneApproach.lua", g_currentModDirectory)) -- arrivée sous le bras -- [morceau]
source(Utils.getFilename("scripts/Utils/RootHarvesterLaneStay.lua", g_currentModDirectory)) -- attente, recul et place gardée -- [morceau]
