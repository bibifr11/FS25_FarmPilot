-- ============================================================================================================
-- FarmPilot : FieldWorkTaskPipe.lua
-- Récolte à trémie (moissonneuse, récolteuses ; jamais l'ensileuse) : capteurs du bras de vidange (goulotte).
-- Table globale FieldWorkTaskPipe.
-- 07/12/2026 (arbre au bord du champ au bout de la vis de vidange : le tracteur ne peut pas se mettre dessous)
--
-- Règles appliquées :
-- - CONTACT (en roulant) : une barre le long du bras sorti, du pied du bras à sa sortie de grain. Elle touche un
--   objet fixe (arbre, poteau, bâtiment, muret ; pas le sol, pas un véhicule, pas son propre attelage) : le bras est
--   rentré tout de suite, la machine continue de rouler. Bras rentré par un contact : la place du bras sorti
--   (relevée au moment du contact, dans le repère de la machine) est relue ; libre FREE_MS : le bras ressort si la
--   récolte le veut toujours sorti (benne dessous, trémie pleine).
-- - PLACE (à l'arrêt, trémie pleine, attente d'une benne) : la bande où se met le tracteur et sa benne, sous la
--   sortie du bras, est lue. Sa taille est celle de l'ensemble qui vient vider : la benne appelée par la machine,
--   sinon le plus grand des ensembles en attente (largeur aux pneus / à la taille + SIDE_MARGIN de chaque côté ;
--   devant la sortie du bras : le tracteur + END_MARGIN ; derrière : les remorques + END_MARGIN) ; aucun ensemble
--   connu : ROOM_HALF de chaque côté, de ROOM_BACK m derrière à ROOM_FRONT m devant. Objet fixe
--   dans la bande : la machine rentre le bras, recule sur sa propre trace (droite, CAP_DEG au plus) jusqu'au premier
--   endroit où la bande est libre (BACK_MAX m au plus), ressort le bras et attend la benne là. Vidée : elle revient
--   en avant sur sa trace jusqu'au point d'arrêt, puis le plan reprend au même point.
-- - Pas de place libre derrière, benne déjà là ou grain qui coule : rien ne bouge (comme avant), le journal le dit.
-- - Vigne et poche / recul de côté (FieldWorkTaskPocket.lua) : inchangés.
-- - Journal [FP-Plan] : contact, bras rentré / ressorti, place libre ou non, recul, retour. Dessin de la barre et
--   état chaque seconde avec la case « Capteurs FarmPilot ».
-- - Réglage ON = false : comme avant.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTaskHarvest.update et .isWaitingFull,
-- FieldWorkTaskGame:drive et :setPipe. Chargé par register.lua après FieldWorkTaskPocket.lua.
-- ============================================================================================================

FieldWorkTaskPipe = {}
local FP = FieldWorkTaskPipe
local FH = FieldWorkTaskHarvest
local GM = FieldWorkTaskGame
if FH == nil or GM == nil then
    return FP
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FP.ON = true
FP.CHECK_MS = 100       -- ms entre deux lectures de la barre de contact
FP.BAR_HALF = 0.25      -- m : demi-épaisseur de la barre (largeur)
FP.BAR_HALF_Y = 0.4     -- m : demi-hauteur de la barre (bras en pente)
FP.BAR_FROM = 0.35      -- part de la longueur du bras où la barre commence (le pied est au-dessus de la machine)
FP.FREE_MS = 1000       -- ms sans contact à la place du bras sorti avant de le ressortir
FP.CROWN = 2.0          -- m ajoutés de chaque côté et au bout de la barre : couronne d'un arbre (seul le tronc a une collision)
FP.AHEAD = 15           -- m regardés devant le bras sorti : obstacle fixe vu là = écart de la machine (FieldWorkTaskFieldAvoid)
FP.AHEAD_MS = 250       -- ms entre deux lectures devant le bras
FP.AHEAD_CLEAR = 1.0    -- m laissés entre le bout du bras et le bord touché de l'obstacle après l'écart (17/12 : 2.5 -> 1.0, écart abusif)
FP.AHEAD_STEP = 0.5     -- m : tranches de la boîte devant le bras pour trouver le bord intérieur de l'obstacle
FP.MIN_KMH = 0.5        -- km/h : contact compté seulement en roulant
-- [FP Capteur-distance-cote] capteur de distance du côté du bras (rayons en travers, mémoire des troncs vus)
FP.SIDE_MS = 250        -- ms entre deux lectures
FP.SIDE_STEP = 1.5      -- m entre deux rayons (en long)
FP.SIDE_BACK = 6        -- m regardés derrière le pied du bras (retour sur la ligne après l'obstacle)
FP.SIDE_PROBES = 5      -- sondes au sol au bout du bras (bras au-dessus du bord du champ ?)
FP.SIDE_HOLD_MS = 15000 -- ms gardé allumé après le dernier bord vu (angles du champ)
FP.SIDE_NEAR = 30       -- m : tronc en mémoire plus près = gardé allumé (écart en cours)
FP.SIDE_AHEAD = 27      -- m regardés devant le bras (19/12 : 17 ne couvrait pas les 18 m du retour sur la ligne)
FP.SIDE_EXTRA = 4       -- m regardés au-delà du bout du bras (+ couronne)
FP.SIDE_GRID = 0.5      -- m : une case de mémoire par tronc vu
FP.SIDE_KEEP_MS = 90000 -- ms gardés en mémoire
FP.SIDE_KEEP_DIST = 80  -- m : plus loin de la machine = oublié
FP.SIDE_MAX = 400       -- points en mémoire au plus
FP.ROOM_MS = 500        -- ms entre deux lectures de la place du tracteur
FP.ROOM_HALF = 1.8      -- m : demi-largeur de la bande du tracteur et de sa benne (ensemble inconnu)
FP.ROOM_FRONT = 6       -- m de bande devant la sortie du bras (tracteur de la benne ; ensemble inconnu)
FP.ROOM_BACK = 12       -- m de bande derrière la sortie du bras (benne, arrivée ; ensemble inconnu)
FP.SIDE_MARGIN = 0.4    -- m de chaque côté de l'ensemble qui vient vider
FP.END_MARGIN = 1.5     -- m devant le tracteur et derrière la dernière remorque
FP.SIZE_MS = 5000       -- ms : taille de l'ensemble relue
FP.HALF_MAX = 3.0       -- m : garde-fous (fiche d'un outil déplié, train très long)
FP.FRONT_MAX = 12
FP.BACK_MAX_ROOM = 30
FP.ROOM_STEP = 1.5      -- m entre deux sondes
FP.BACK_MIN = 2         -- m de recul au moins
FP.BACK_MAX = 40        -- m de recul au plus
FP.CAP_DEG = 20         -- ° : trace derrière tournée de plus = plus « sa ligne », le recul s'arrête avant
FP.NEAR_BENNE = 15      -- m : benne plus près = la machine ne bouge plus
FP.SPEED_REVERSE = 5    -- km/h
FP.SPEED_FORWARD = 6    -- km/h
FP.LOOK = 3.0           -- m : point visé en avant
FP.MAX_DEVIATION = 3.0  -- m d'écart au tracé : arrêt du déplacement
FP.LOG_MS = 1000        -- ms entre deux lignes d'état (case « Capteurs FarmPilot »)

local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min

local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a, b, c, d = pcall(f, ...)
    if ok then
        return a, b, c, d
    end
    return nil
end

local function debugOn()
    return GM.sensorDebug ~= nil and GM.sensorDebug() == true
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldWorkTaskPipe = fpp -- [morceau]
fpp.FP, fpp.FH, fpp.GM, fpp.safe, fpp.debugOn = FP, FH, GM, safe, debugOn -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskPipeRoom.lua", g_currentModDirectory)) -- place pour vider et recul de secours -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskPipeAhead.lua", g_currentModDirectory)) -- bras de vidange, obstacle devant -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskPipeSide.lua", g_currentModDirectory)) -- bras de vidange, obstacle sur le côté et contact -- [morceau]
return FP
