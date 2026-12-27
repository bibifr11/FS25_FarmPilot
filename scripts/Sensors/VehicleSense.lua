-- ============================================================================================================
-- FarmPilot : VehicleSense.lua
-- Capteurs de l'ensemble (tracteur, outils, remorques) pour tout véhicule conduit, au champ et sur la route.
-- Table globale FPVehicleSense. 23/12/2026
--
-- - gabarit réel : chaque véhicule de l'ensemble est mesuré sur ses propres collisions, dans son état du moment
--   (boîtes de test resserrées jusqu'à 2 cm, même principe que ADDimensionSensor) : bord gauche, droit, avant,
--   arrière et dessus ; remesuré quand il se replie, se baisse, sort son bras ou bascule ; les repères de travail
--   de l'outil sont donnés à part (ils ne font pas partie du gabarit) ; l'ensemble complet en est déduit, attelages
--   remis en ligne droite : longueur totale, hauteur, largeur à gauche et à droite de l'axe du tracteur ;
-- - patinage : glissement des roues lu dans le jeu, et vitesse des roues comparée à la vitesse au sol ;
-- - hauteur libre : hors champ, volume au-dessus du trajet devant, sur la largeur de l'ensemble ; le dessous du
--   premier objet est cherché à 5 cm près et comparé à la hauteur de l'ensemble ;
-- - passage d'entrée du champ : hors champ et à vitesse lente, place libre à gauche et à droite de l'axe (objets
--   cherchés à 3 cm près dans une bande par mètre roulé : un poteau fin ne passe pas entre deux mesures ; talus,
--   fossé) gardée sur les derniers mètres ; une ligne à chaque entrée dans un champ ;
-- - dégagement des machines de champ : quand la tâche de champ s'arrête sur un obstacle, mètres roulables en
--   avant et en recul pour cinq braquages (FPClearSense.roll avec le gabarit réel) ;
-- - véhicule dans un champ sans tâche de champ (benne) : radar (FieldWorkTaskRadar.tick) et culture sous les roues
--   (FPFieldSense.wheelCount) ;
-- - parties d'une machine de champ (24/12) : coupe, avant, ventre, arrière et bras de vidange, chacun à sa largeur
--   mesurée par tranches de 50 cm dans l'état du moment ; objets fixes au plus près de chaque partie et de chaque côté
--   (partsNear), et ce que chaque partie touchera en roulant tout droit, décalée ou non (partsSweep).
-- Rien n'est conduit ici : les autres parties lisent (shape, boxOf, slip, headroom, entryPassage, lastClearance,
-- clearanceStart, parts, partsNear, partsSweep, partsPath ; les mêmes sur la tâche de champ : GM:parts, GM:partsPath...).
--
-- Branché par : enveloppe posée au chargement sur ADTaskModule:update (tout véhicule qui a une tâche en cours).
-- Chargé par register.lua après FieldSense.lua.
-- ============================================================================================================

FPVehicleSense = {}
local V = FPVehicleSense

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
V.ON = true
V.MS = 100              -- ms entre deux regards par véhicule
V.JUMP = 15             -- m : déplacement entre deux regards compté comme un saut, pas comme du roulé
V.FIELD_MS = 400        -- ms entre deux lectures « dans un champ »
-- gabarit réel
V.SHAPE_MS = 1000       -- ms entre deux contrôles de l'état (replié, baissé, bras, bascule)
V.SHAPE_AFTER = { 1500, 6000, 15000 } -- ms après un changement d'état : mesures (le mouvement peut durer)
V.SHAPE_REDO = 30000    -- ms : ensuite, mesure refaite à ce rythme
V.SHAPE_SIDE = 1.5      -- m cherchés au large de la fiche du jeu, de chaque côté
V.SHAPE_END = 1.5       -- m cherchés au-delà de la fiche du jeu, devant et derrière
V.SHAPE_UP = 2.0        -- m cherchés au-dessus de la hauteur de la fiche
V.SHAPE_DOWN = 0.5      -- m cherchés sous le sol (outil en terre)
V.SHAPE_EDGE = 0.1      -- m : bande au bord de la zone cherchée ; touchée = la zone est agrandie
V.SHAPE_GROW = 4.0      -- m ajoutés à la zone quand son bord est touché
V.SHAPE_GROWS = 6       -- agrandissements au plus par côté
V.SHAPE_PRECISION = 0.02 -- m : bord cherché à cette précision
V.SHAPE_FRAME = 12      -- boîtes testées par regard
V.SHAPE_STRAIGHT = 4    -- degrés : véhicule à plusieurs éléments mesuré quand ils sont alignés à moins de cela
V.SHAPE_BENT_MS = 20000 -- ms d'attente au plus de cet alignement
V.SHAPE_LOG = 0.10      -- m : nouvelle ligne au journal quand une mesure change d'autant
V.SHAPE_TRUST = 0.3     -- m : mesure plus petite que la fiche de plus que cela = collisions incomplètes, fiche ajoutée
V.H_DEFAULT = 3.5       -- m : hauteur si ni la mesure ni la fiche ne la donnent
-- patinage
V.SLIP_ON = 0.35        -- glissement (0 à 1) à partir duquel la machine patine
V.SLIP_OFF = 0.15       -- glissement en dessous duquel elle ne patine plus
V.SLIP_MS = 800         -- ms au-dessus de SLIP_ON avant de le dire
V.SLIP_END_MS = 500     -- ms en dessous de SLIP_OFF avant de dire que c'est fini
V.SLIP_KMH = 1.0        -- km/h de vitesse des roues au moins pour comparer avec le sol
V.SLIP_LOG = 100        -- passages écrits au plus par véhicule
V.SLIP_DEBUG_MS = 5000  -- ms entre deux lignes privées de réglage
-- hauteur libre
V.HEAD_MS = 500         -- ms entre deux lectures
V.HEAD_KMH = 1.0        -- km/h au moins
V.HEAD_AHEAD = 16       -- m regardés sur le trajet
V.HEAD_STEP = 4         -- m entre deux points regardés (longueur de chaque volume)
V.HEAD_FROM = 1.0       -- m au-dessus de la chaussée : bas du volume
V.HEAD_LOW = 0.6        -- m : tranche du bas ; occupée = objet posé au sol sur le côté, pas un passage bas
V.HEAD_UP = 8.0         -- m au-dessus de la chaussée : haut du volume
V.HEAD_PRECISION = 0.05 -- m : dessous de l'objet cherché à cette précision
V.HEAD_START = 1.2      -- m au-dessus de la chaussée attendue : départ du rayon qui cherche la chaussée
V.HEAD_MARGIN = 0.30    -- m de marge sous l'objet pour dire « passe »
V.HEAD_NOTE = 1.0       -- m de marge en dessous de laquelle le passage est écrit au journal
V.HEAD_CELL = 3         -- m : un même endroit n'est mesuré qu'une fois
V.HEAD_SAME = 0.15      -- m : un même objet n'est écrit de nouveau que si sa hauteur libre change d'autant
V.HEAD_SAME_MS = 60000  -- ms : ou après ce temps
V.HEAD_KEEP = 200       -- endroits gardés
V.HEAD_AGAIN = 60000    -- ms : un endroit est remesuré après ce temps
-- passage d'entrée du champ
V.ENTRY_KMH = 30        -- km/h au plus pour mesurer les côtés
V.ENTRY_STEP = 1.0      -- m roulés entre deux mesures des côtés
V.ENTRY_RANGE = 8.0     -- m regardés de chaque côté de l'axe
V.ENTRY_KEEP = 15       -- m gardés avant l'entrée
V.ENTRY_AFTER = 6       -- m mesurés encore après l'entrée
V.ENTRY_LOW = 0.4       -- m au-dessus du sol : bas des bandes de côté (une bordure plus basse ne compte pas)
V.ENTRY_HIGH = 2.0      -- m au-dessus du sol : haut des bandes de côté
V.ENTRY_PRECISION = 0.03 -- m : objet du côté cherché à cette précision
V.ENTRY_BANK = 0.30     -- m de marche sur 0,5 m : talus ou fossé
V.ENTRY_GAP_MS = 30000  -- ms au moins entre deux lignes d'entrée
V.ENTRY_MARGIN = 0.30   -- m de marge de chaque côté pour dire « passe »
-- dégagement des machines de champ
V.CLEAR_STATES = { obstacle = true, obstacle_demi_tour = true, bloque = true }
V.CLEAR_DIST = 10       -- m roulables cherchés au plus
V.CLEAR_AFTER = 1000    -- ms d'arrêt avant de mesurer (un arrêt bref ne compte pas)
V.CLEAR_MIN_MS = 10000  -- ms au moins entre deux mesures lancées d'office
V.CLEAR_REDO = 30000    -- ms : refait si la machine est toujours arrêtée
V.CLEAR_REDOS = 2       -- fois au plus par arrêt
-- parties de la machine
V.PART_STEP = 0.5       -- m : épaisseur des tranches
V.PART_LOW = 0.3        -- m au-dessus du sol : bas des tranches
V.PART_SPLIT = 2.2      -- m au-dessus du sol : bas et haut mesurés à part (un ventre haut passe au-dessus d'un piquet)
V.PART_PRECISION = 0.03 -- m : bords cherchés à cette précision
V.PART_FRAME = 16       -- boîtes testées par regard
V.PART_STAGE = 3        -- mesure lancée après la 2e mesure du gabarit de l'état (mouvement fini)
V.PART_FIRST = 60       -- boîtes testées par regard tant que l'état du moment n'a jamais été mesuré
V.PART_BENT = 2000      -- ms d'attente au plus de l'alignement pour cette première mesure (refaite une fois aligné)
V.PASS_AHEAD = 15       -- m : passage du ventre regardé devant lui (derrière lui en recul)
V.PASS_STEP = 1.5       -- m : tronçons de ce passage, tournés comme le chemin de la machine
V.PASS_WIDER = 0.1      -- m : ventre plus large que la coupe d'autant = passage regardé de ce côté
V.PASS_TURN = 1.2       -- rad : au-delà, la courbe n'est plus suivie
V.PASS_LOG = 100        -- lignes au plus par véhicule
V.BACK_MS = 200           -- ms entre deux lectures de la place derrière la machine
V.BACK_STEP = 0.25        -- m : la machine est posée tous les BACK_STEP m de son chemin en recul
V.BACK_END = 2.0          -- m en long comptés comme le bout arrière
V.BACK_LOG = 200          -- lignes au plus par véhicule
V.PART_REDO = 120000    -- ms : mesure d'un même état refaite à ce rythme
V.PART_KEEP = 12        -- états gardés par machine
V.PART_ARM_MOVE = 0.4   -- m : le bras a bougé
V.PART_ARM_HALF = 1.5   -- m en long de chaque côté du bras : tranches où il est cherché
V.PART_OVER = 0.3       -- m au-delà du reste de la machine : ce qui dépasse est le bras
V.PART_BELLY = 0.35     -- m sous le bord le plus large : tranches du ventre
V.PART_FACE = 0.10      -- m d'une tranche à l'autre : face avant ou arrière du morceau plus large
V.PART_FOOT = 0.4       -- m au-dessus du sol : un objet plus bas ne compte pas
V.PART_DEEP = 1.2       -- m regardés à l'intérieur du bord
V.PART_DOUBT = 0.15     -- m à l'intérieur du bord : largeur mesurée douteuse
V.PART_TOUCH = 0.05     -- m : au contact
V.PART_FACE_RANGE = 0.6 -- m regardés devant et derrière ce qui dépasse
V.PART_WATCH = 0.6      -- m : objets écrits au journal
V.PART_WATCH_MS = 500   -- ms entre deux lectures
V.PART_GONE_MS = 1500   -- ms sans le voir : objet passé
V.PART_OTHER = 1.5      -- m : plus loin que cela du précédent, c'est un autre objet
V.PART_SWEEP = 6        -- m regardés en avant et en recul à l'arrêt sur un obstacle
V.PART_LOG = 300        -- lignes au plus par véhicule
V.PART_RED = 0.3        -- m : partie dessinée en rouge quand un objet est plus près

local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min
local atan2 = math.atan2 or math.atan

local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a, b, c = pcall(f, ...)
    if ok then
        return a, b, c
    end
    return nil
end

local function debugOn()
    return FieldWorkTaskGame ~= nil and FieldWorkTaskGame.sensorDebug ~= nil and FieldWorkTaskGame.sensorDebug() == true
end

-- ligne de mesure : journal du plan, 2e étiquette « Capteur » (section « capteurs » des logs de test)
local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log("[Capteur] " .. fmt, ...)
    end
end

local function nameOf(v)
    return tostring(type(v) == "table" and v.getName ~= nil and safe(v.getName, v) or "?")
end

-- nom du véhicule conduit (celui du HUD quand il existe)
local function driverName(v)
    local sm = type(v) == "table" and type(v.ad) == "table" and v.ad.stateModule or nil
    local n = type(sm) == "table" and sm.getName ~= nil and safe(sm.getName, sm) or nil
    return tostring(n or nameOf(v))
end

local function store(v)
    if type(v) ~= "table" then
        return nil
    end
    if v.fpSense == nil then
        v.fpSense = {}
    end
    return v.fpSense
end

local function rootOf(o)
    return o ~= nil and (o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node)) or nil
end

local function alive(node)
    return node ~= nil and node ~= 0 and (entityExists == nil or entityExists(node))
end

local function groundY(x, z)
    local t = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    if t ~= nil and getTerrainHeightAtWorldPos ~= nil then
        local ok, y = pcall(getTerrainHeightAtWorldPos, t, x, 0, z)
        if ok and y ~= nil then
            return y
        end
    end
    return 0
end

-- véhicule de tête de l'ensemble
local function headOf(v)
    local r = type(v) == "table" and v.getRootVehicle ~= nil and safe(v.getRootVehicle, v) or nil
    return type(r) == "table" and r or v
end

-- véhicules de l'ensemble : liste de FPFieldSense (nœud, boîte de la fiche, roues)
local function unitsOf(vehicle, now)
    if FPFieldSense ~= nil and FPFieldSense.unitsOf ~= nil then
        return FPFieldSense.unitsOf(vehicle, now)
    end
    return nil
end

-- objet qui compte (ni le sol, ni l'ensemble, ni une plante, ni une zone) : tri de FPClearSense.test.
-- Renvoie vrai, nom, type
local function counts(own, id)
    local C = FPClearSense
    if C == nil or C.test == nil then
        return false
    end
    local o, hn, hk = C.own, C.hitName, C.hitKind
    C.own = own
    local ok, res = pcall(C.test, id)
    local name, kind = C.hitName, C.hitKind
    C.own, C.hitName, C.hitKind = o, hn, hk
    if ok and res == false then
        return true, name, kind
    end
    return false
end

-- boîtes de test vers le monde : un objet qui compte
V.far = {}

V.own = {}

-- objets fixes seulement : ni engins, ni joueurs, ni animaux
V.near = {}

-- Lecture. Passage du ventre : { at, dir (1 devant, -1 derrière), stale, [1] (gauche), [-1] (droite) = { e (m, bord), z,
-- run (m entre ce bord et le premier objet, à PASS_STEP m près ; nil = libre), what } } ; un côté absent n'est pas plus
-- large que la coupe ; nil si pas mesuré
function V.partsPath(vehicle)
    local st = store(vehicle)
    return st ~= nil and st.vs ~= nil and st.vs.pass or nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement : un regard par véhicule qui a une tâche en cours
-- ------------------------------------------------------------------------------------------------------------
local function guard(s, name, fn, ...)
    if s.off ~= nil and s.off[name] then
        return
    end
    local ok, err = pcall(fn, ...)
    if not ok then
        s.off = s.off or {}
        s.off[name] = true
        log("capteurs de l'ensemble : %s coupé pour ce véhicule, erreur (%s)", name, tostring(err)) -- au journal même capteurs non affichés
    end
end

function V.tick(vehicle, task)
    local st = store(vehicle)
    if st == nil then
        return
    end
    local now = g_time or 0
    local s = st.vs
    if s == nil then
        s = { at = -1e9 }
        st.vs = s
    end
    if now - s.at < V.MS then
        return
    end
    s.at = now
    local node = rootOf(vehicle)
    if not alive(node) then
        return
    end
    s.own = headOf(vehicle)
    local x, y, z = getWorldTranslation(node)
    local hx, hy, hz = localDirectionToWorld(node, 0, 0, 1)
    local n = sqrt(hx * hx + hz * hz)
    local fx, fz = hx, hz
    if n > 1e-3 then
        fx, fz = hx / n, hz / n
    end
    local ds = s.x ~= nil and sqrt((x - s.x) ^ 2 + (z - s.z) ^ 2) or 0
    if ds > V.JUMP then
        ds = 0
        if s.entry ~= nil then
            s.entry.list, s.entry.pending = {}, nil
        end
    end
    s.x, s.z = x, z
    local kmh = abs((vehicle.lastSpeedReal or 0) * 3600)
    if now - (s.fieldAt or -1e9) >= V.FIELD_MS then
        s.fieldAt = now
        s.onField = AutoDrive ~= nil and AutoDrive.checkIsOnField ~= nil and safe(AutoDrive.checkIsOnField, x, y, z) == true
    end
    local onField = s.onField == true
    local fieldTask = type(task) == "table" and type(task.io) == "table" and task.io.vehicle == vehicle
    s.fieldTask = fieldTask
    guard(s, "gabarit", V.shapeTick, vehicle, s, now)
    guard(s, "patinage", V.slipTick, vehicle, s, now, ds)
    if fieldTask then
        guard(s, "parties de la machine", V.partTick, vehicle, s, now)
        guard(s, "objets près des parties", V.partWatch, vehicle, s, now, kmh, task)
        guard(s, "passage du ventre", V.passTick, vehicle, s, now, task.io)
    end
    guard(s, "entrée du champ", V.entryTick, vehicle, s, now, x, z, fx, fz, ds, kmh, onField)
    guard(s, "dégagement", V.clearTick, vehicle, s, now, task)
    if not onField then
        guard(s, "hauteur libre", V.headTick, vehicle, s, now, x, y, z, hx, hy, hz, kmh)
    elseif not fieldTask then
        -- dans un champ sans tâche de champ (benne) : radar et culture sous les roues, comme les machines de champ
        if FieldWorkTaskRadar ~= nil and FieldWorkTaskRadar.tick ~= nil then
            guard(s, "radar", FieldWorkTaskRadar.tick, vehicle)
        end
        if FPFieldSense ~= nil and FPFieldSense.wheelCount ~= nil then
            s.wheelDs = (s.wheelDs or 0) + ds
            if s.wheelDs >= (FPFieldSense.WHEEL_STEP or 0.5) then
                local d = s.wheelDs
                s.wheelDs = 0
                guard(s, "culture sous les roues", FPFieldSense.wheelCount, vehicle, d, "free", true, driverName(vehicle))
            end
        end
    end
end

local baseUpdate = ADTaskModule ~= nil and ADTaskModule.update or nil
if baseUpdate ~= nil then
    function ADTaskModule:update(dt, ...)
        baseUpdate(self, dt, ...)
        if V.ON and self.activeTask ~= nil and self.vehicle ~= nil then
            local ok, err = pcall(V.tick, self.vehicle, self.activeTask)
            if ok and type(self.activeTask) == "table" and type(self.activeTask.io) == "table" then
                ok, err = pcall(V.partDraw, self.vehicle, self.activeTask.io) -- [FP Capteur-parties-dessin]
            end
            if not ok and not self.fpSenseErrLogged then
                self.fpSenseErrLogged = true
                print(string.format("[FP-Capteur] capteurs de l'ensemble : erreur (%s)", tostring(err)))
            end
        end
    end
end

-- les mêmes lectures depuis la tâche de champ
local GM = FieldWorkTaskGame
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.VehicleSense = fpp -- [morceau]
fpp.V, fpp.atan2, fpp.safe, fpp.debugOn, fpp.log, fpp.nameOf = V, atan2, safe, debugOn, log, nameOf -- [morceau]
fpp.driverName, fpp.store, fpp.rootOf, fpp.alive, fpp.groundY, fpp.headOf = driverName, store, rootOf, alive, groundY, headOf -- [morceau]
fpp.unitsOf, fpp.counts, fpp.GM = unitsOf, counts, GM -- [morceau]
source(Utils.getFilename("scripts/Sensors/VehicleSenseShape.lua", g_currentModDirectory)) -- forme mesurée de l'ensemble -- [morceau]
source(Utils.getFilename("scripts/Sensors/VehicleSensePath.lua", g_currentModDirectory)) -- glissement, hauteur libre, entrée et dégagement -- [morceau]
source(Utils.getFilename("scripts/Sensors/VehicleSenseParts.lua", g_currentModDirectory)) -- mesure de chaque partie de la machine -- [morceau]
source(Utils.getFilename("scripts/Sensors/VehicleSenseNear.lua", g_currentModDirectory)) -- écart de chaque partie avec les obstacles -- [morceau]
source(Utils.getFilename("scripts/Sensors/VehicleSensePass.lua", g_currentModDirectory)) -- passage prévu des parties et arrière -- [morceau]
return V
