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
V.log = log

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

local function isTrigger(id)
    local GM = FieldWorkTaskGame
    return GM ~= nil and GM.isTriggerNode ~= nil and GM.isTriggerNode(id) == true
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

local function worldMask()
    local f = CollisionFlag
    return (f.DEFAULT or 0) + (f.STATIC_OBJECT or 0) + (f.TREE or 0) + (f.BUILDING or 0) + (f.VEHICLE or 0) + (f.DYNAMIC_OBJECT or 0)
end

-- boîtes de test vers le monde : un objet qui compte
V.far = {}
function V.far:onBox(id)
    if id ~= nil and id ~= 0 then
        local yes, name = counts(self.own, id)
        if yes then
            self.found, self.name = true, name
            return false
        end
    end
    return true
end

-- chaussée sous un point : le sol, une route, un pont (tout sauf l'ensemble, les engins et les zones)
function V.far:onGround(id, x, y, z, distance)
    if id ~= nil and id ~= 0 and distance ~= nil and y ~= nil and (self.best == nil or distance < self.best) then
        local mission = g_currentMission
        if (mission ~= nil and id == mission.terrainRootNode) or not isTrigger(id) then
            self.best, self.y = distance, y
        end
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Gabarit réel
-- ------------------------------------------------------------------------------------------------------------
local function sheetOf(v)
    local sz = type(v.size) == "table" and v.size or {}
    local h = tonumber(sz.height)
    if h == nil or h < 0.5 or h > 15 then
        h = nil
    end
    return { w = tonumber(sz.width) or 3, l = tonumber(sz.length) or 5, h = h, cx = tonumber(sz.widthOffset) or 0, cz = tonumber(sz.lengthOffset) or 0 }
end

-- état du véhicule qui change sa forme : replié, baissé, bras de vidange, bascule, nombre d'éléments
local function stateSig(v)
    local t = {}
    local f = v.spec_foldable
    if type(f) == "table" and type(f.foldAnimTime) == "number" then
        t[#t + 1] = "r" .. floor(f.foldAnimTime * 20 + 0.5)
    end
    if v.getIsLowered ~= nil then
        t[#t + 1] = "b" .. tostring(safe(v.getIsLowered, v, false))
    end
    local p = v.spec_pipe
    if type(p) == "table" and p.currentState ~= nil then
        t[#t + 1] = "p" .. tostring(p.currentState)
    end
    if v.getTipState ~= nil then
        t[#t + 1] = "t" .. tostring(safe(v.getTipState, v))
    end
    t[#t + 1] = "c" .. tostring(type(v.components) == "table" and #v.components or 0)
    return table.concat(t, "")
end

-- repères de travail de l'outil dans le repère de son nœud racine : { l, r (en travers, + gauche), f, b (en long) }
local function markersOf(v, node)
    if v.getAIMarkers == nil or worldToLocal == nil then
        return nil
    end
    local ok, l, r, b = pcall(v.getAIMarkers, v)
    if not ok or l == nil or r == nil or not alive(l) or not alive(r) then
        return nil
    end
    local m = {}
    local function take(n)
        if n ~= nil and alive(n) then
            local wx, wy, wz = getWorldTranslation(n)
            local x, _, z = worldToLocal(node, wx, wy, wz)
            m.l, m.r = max(m.l or x, x), min(m.r or x, x)
            m.f, m.b = max(m.f or z, z), min(m.b or z, z)
        end
    end
    take(l)
    take(r)
    take(b)
    return m
end

local function recOf(v, node)
    local rec = v.fpShape
    if rec == nil or rec.node ~= node then
        rec = { v = v, node = node, name = nameOf(v), comp = {}, known = {}, knownN = 0 }
        for _, c in ipairs(type(v.components) == "table" and v.components or {}) do
            if c.node ~= nil then
                rec.comp[c.node] = true
            end
        end
        rec.comp[node] = true
        v.fpShape = rec
    end
    return rec
end

-- ce nœud touché appartient-il au véhicule mesuré ? (son objet dans le jeu, sinon remonte jusqu'à un de ses éléments)
local function ownNode(rec, id)
    local known = rec.known[id]
    if known ~= nil then
        return known
    end
    local found = false
    local mission = g_currentMission
    if mission ~= nil and mission.getNodeObject ~= nil then
        found = mission:getNodeObject(id) == rec.v
    end
    if not found then
        local node = id
        for _ = 1, 6 do
            if node == nil or node == 0 then
                break
            end
            if rec.comp[node] then
                found = true
                break
            end
            node = getParent ~= nil and safe(getParent, node) or nil
        end
    end
    if found and isTrigger(id) then
        found = false
    end
    if rec.knownN > 500 then
        rec.known, rec.knownN = {}, 0
    end
    rec.known[id], rec.knownN = found, rec.knownN + 1
    return found
end

V.own = {}
function V.own:onBox(id)
    if id ~= nil and id ~= 0 and ownNode(self.rec, id) then
        self.found, self.id = true, id
        return false
    end
    return true
end

local function ownMask()
    local f = CollisionFlag
    return (f.VEHICLE or 0) + (f.DYNAMIC_OBJECT or 0)
end

-- une collision du véhicule dans cette boîte de son repère ?
local function ownIn(rec, j, x0, x1, y0, y1, z0, z1)
    local wx, wy, wz = localToWorld(rec.node, (x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2)
    local r = V.own
    r.rec, r.found = rec, false
    overlapBox(wx, wy, wz, j.rx, j.ry, j.rz, (x1 - x0) / 2, (y1 - y0) / 2, (z1 - z0) / 2, "onBox", r, ownMask(), true, true, true, true)
    j.tests = j.tests + 1
    return r.found
end

-- éléments du véhicule alignés ? (un véhicule articulé plié fausserait la largeur)
local function straight(v, node)
    local comps = type(v.components) == "table" and v.components or {}
    if #comps < 2 then
        return true
    end
    local ax, _, az = localDirectionToWorld(node, 0, 0, 1)
    local limit = math.cos(math.rad(V.SHAPE_STRAIGHT))
    for _, c in ipairs(comps) do
        if c.node ~= nil and c.node ~= node and alive(c.node) then
            local bx, _, bz = localDirectionToWorld(c.node, 0, 0, 1)
            local na, nb = sqrt(ax * ax + az * az), sqrt(bx * bx + bz * bz)
            if na > 1e-3 and nb > 1e-3 and (ax * bx + az * bz) / (na * nb) < limit then
                return false
            end
        end
    end
    return true
end

-- côtés cherchés : axe, sens (vrai = vers le +), nom du résultat
local SIDES = {
    { axis = "x", up = true, key = "xL" }, { axis = "x", up = false, key = "xR" },
    { axis = "z", up = true, key = "zF" }, { axis = "z", up = false, key = "zB" },
    { axis = "y", up = true, key = "yT" },
}

local function scanStart(rec, bent)
    local v, node = rec.v, rec.node
    local sh = sheetOf(v)
    local ox, oy, oz = getWorldTranslation(node)
    local g = groundY(ox, oz) - oy
    rec.job = { sig = rec.sig, sheet = sh, mark = markersOf(v, node), bent = bent, g = g, tests = 0, stage = "any", side = 1,
        lim = { x = { sh.cx - sh.w / 2 - V.SHAPE_SIDE, sh.cx + sh.w / 2 + V.SHAPE_SIDE },
            y = { g - V.SHAPE_DOWN, g + (sh.h or V.H_DEFAULT) + V.SHAPE_UP },
            z = { sh.cz - sh.l / 2 - V.SHAPE_END, sh.cz + sh.l / 2 + V.SHAPE_END } },
        grow = {}, out = {}, open = {} }
end

-- boîte de test : toute la zone, coupée sur un axe entre a et b
local function cut(j, axis, a, b)
    local L = j.lim
    local x0, x1, y0, y1, z0, z1 = L.x[1], L.x[2], L.y[1], L.y[2], L.z[1], L.z[2]
    if axis == "x" then
        x0, x1 = a, b
    elseif axis == "y" then
        y0, y1 = a, b
    else
        z0, z1 = a, b
    end
    return x0, x1, y0, y1, z0, z1
end

-- bords d'un véhicule dans son repère : la mesure ; la fiche en plus si la mesure est nettement plus petite qu'elle (un
-- outil déporté garde donc son côté, même si sa fiche est centrée)
local function extentOf(res)
    local sh = res.sheet
    local e = { xL = res.xL, xR = res.xR, zF = res.zF, zB = res.zB }
    if res.width < sh.w - V.SHAPE_TRUST then
        e.xL, e.xR = max(e.xL, sh.cx + sh.w / 2), min(e.xR, sh.cx - sh.w / 2)
    end
    if res.length < sh.l - V.SHAPE_TRUST then
        e.zF, e.zB = max(e.zF, sh.cz + sh.l / 2), min(e.zB, sh.cz - sh.l / 2)
    end
    return e
end

local function scanEnd(rec)
    local j = rec.job
    local sh = j.sheet
    rec.job = nil
    local res = { at = g_time or 0, sig = j.sig, sheet = sh, mark = j.mark, tests = j.tests, bent = j.bent or nil }
    if j.none then
        res.source = "fiche"
        res.xL, res.xR, res.zF, res.zB = sh.cx + sh.w / 2, sh.cx - sh.w / 2, sh.cz + sh.l / 2, sh.cz - sh.l / 2
        res.top = sh.h or V.H_DEFAULT
    else
        res.source = "collisions"
        res.xL, res.xR, res.zF, res.zB = j.out.xL, j.out.xR, j.out.zF, j.out.zB
        res.top = j.out.yT - j.g
        res.open = next(j.open) ~= nil or nil -- un bord dépasse encore la zone cherchée
    end
    res.width, res.length = res.xL - res.xR, res.zF - res.zB
    local old = rec.res
    rec.res = res
    -- bords au plus étroit et au plus large mesurés jusqu'ici (replié, déplié)
    local ext = extentOf(res)
    if rec.folded == nil or ext.xL - ext.xR < rec.folded.xL - rec.folded.xR then
        rec.folded = ext
    end
    if rec.unfolded == nil or ext.xL - ext.xR > rec.unfolded.xL - rec.unfolded.xR then
        rec.unfolded = ext
    end
    local changed = old == nil or old.source ~= res.source or abs(old.width - res.width) >= V.SHAPE_LOG or abs(old.length - res.length) >= V.SHAPE_LOG
        or abs(old.top - res.top) >= V.SHAPE_LOG
    if changed then
        local work = ""
        if res.mark ~= nil then
            work = string.format(" ; repères de travail : %.2f m à gauche, %.2f m à droite de l'axe", res.mark.l, -res.mark.r)
        end
        if res.source == "collisions" then
            log("gabarit de %s : %.2f m de large (%.2f à gauche, %.2f à droite de l'axe ; fiche %.2f), %.2f m de long (fiche %.2f), %.2f m de haut (fiche %s), %d boîtes%s%s%s",
                rec.name, res.width, res.xL, -res.xR, sh.w, res.length, sh.l, res.top, sh.h ~= nil and string.format("%.2f", sh.h) or "sans hauteur",
                res.tests, res.bent and ", éléments pas alignés" or "", res.open and ", un bord dépasse la zone cherchée" or "", work)
        else
            log("gabarit de %s : aucune collision à lui trouvée, fiche du jeu gardée (%.2f m de large, %.2f m de long)%s", rec.name, sh.w, sh.l, work)
        end
    end
end

-- avance la mesure de budget boîtes ; vrai quand elle est finie
local function scanStep(rec, budget)
    local j, node = rec.job, rec.node
    if not alive(node) or overlapBox == nil or getWorldRotation == nil then
        rec.job = nil
        return true
    end
    j.rx, j.ry, j.rz = getWorldRotation(node)
    while budget > 0 do
        budget = budget - 1
        if j.stage == "any" then
            if not ownIn(rec, j, cut(j, "x", j.lim.x[1], j.lim.x[2])) then
                j.none = true
                scanEnd(rec)
                return true
            end
            j.stage = "edge"
        elseif j.stage == "edge" then
            -- bande au bord de la zone : touchée = le véhicule dépasse, la zone grandit de ce côté
            local s = SIDES[j.side]
            local L = j.lim[s.axis]
            local hit
            if s.up then
                hit = ownIn(rec, j, cut(j, s.axis, L[2] - V.SHAPE_EDGE, L[2]))
            else
                hit = ownIn(rec, j, cut(j, s.axis, L[1], L[1] + V.SHAPE_EDGE))
            end
            if hit and (j.grow[s.key] or 0) < V.SHAPE_GROWS then
                j.grow[s.key] = (j.grow[s.key] or 0) + 1
                if s.up then
                    L[2] = L[2] + V.SHAPE_GROW
                else
                    L[1] = L[1] - V.SHAPE_GROW
                end
            else
                if hit then
                    j.open[s.key] = true
                end
                j.side = j.side + 1
                if j.side > #SIDES then
                    j.stage, j.side = "cut", 1
                end
            end
        else
            -- bord cherché par moitiés : la plus grande coupe qui contient encore une collision du véhicule
            local s = SIDES[j.side]
            local L = j.lim[s.axis]
            if j.open[s.key] then
                j.out[s.key] = s.up and L[2] or L[1]
                j.lo = nil
            else
                if j.lo == nil then
                    if s.up then
                        j.lo, j.hi = L[1], L[2] - V.SHAPE_EDGE
                    else
                        j.lo, j.hi = L[1] + V.SHAPE_EDGE, L[2]
                    end
                end
                local mid = (j.lo + j.hi) / 2
                if s.up then
                    if ownIn(rec, j, cut(j, s.axis, mid, L[2])) then j.lo = mid else j.hi = mid end
                else
                    if ownIn(rec, j, cut(j, s.axis, L[1], mid)) then j.hi = mid else j.lo = mid end
                end
                if j.hi - j.lo <= V.SHAPE_PRECISION then
                    j.out[s.key] = s.up and j.hi or j.lo
                    j.lo = nil
                end
            end
            if j.lo == nil then
                j.side = j.side + 1
                if j.side > #SIDES then
                    scanEnd(rec)
                    return true
                end
            end
        end
    end
    return false
end

-- place de chaque véhicule dans le repère du tracteur, ensemble remis en ligne droite (attelages lus par
-- FPClearSense.read) : table véhicule -> { x (+ gauche), z (+ avant) } ; vide si illisible
local function placesOf(root)
    local at = {}
    local C = FPClearSense
    local E = C ~= nil and C.read ~= nil and safe(C.read, root) or nil
    if type(E) ~= "table" or type(E.parts) ~= "table" then
        return at
    end
    local pos = { { x = 0, z = 0 } }
    for i, p in ipairs(E.parts) do
        if i > 1 then
            local par = pos[p.parent or 1] or pos[1]
            if p.hitchP ~= nil and p.hitchL ~= nil then
                pos[i] = { x = par.x + p.hitchP[1] - p.hitchL[1], z = par.z + p.hitchP[2] - p.hitchL[2] }
            elseif p.rel ~= nil then
                pos[i] = { x = par.x + p.rel[1], z = par.z + p.rel[2] }
            else
                pos[i] = { x = par.x, z = par.z }
            end
        end
        at[p.v] = pos[i]
    end
    return at
end

-- gabarit de tout l'ensemble, refait quand un véhicule a été remesuré
local function summarize(root, units)
    local sum = { at = g_time or 0, units = {}, height = 0, ready = true }
    local places = placesOf(headOf(root))
    local cur, folded, unfolded = {}, {}, {}
    local function add(t, e, o)
        t.left, t.right = max(t.left or 0, o.x + e.xL), max(t.right or 0, -(o.x + e.xR))
        t.front, t.back = max(t.front or -1e9, o.z + e.zF), min(t.back or 1e9, o.z + e.zB)
    end
    for _, u in ipairs(units) do
        local rec = u.v.fpShape
        local res = rec ~= nil and rec.res or nil
        local sh = res ~= nil and res.sheet or sheetOf(u.v)
        local o = places[u.v]
        if o == nil then
            o = { x = 0, z = 0 }
            sum.ready = false -- place dans l'ensemble illisible
        end
        if res == nil then
            sum.ready = false
            local e = { xL = sh.cx + sh.w / 2, xR = sh.cx - sh.w / 2, zF = sh.cz + sh.l / 2, zB = sh.cz - sh.l / 2 }
            add(cur, e, o)
            add(folded, e, o)
            add(unfolded, e, o)
            sum.height = max(sum.height, sh.h or 0)
        else
            sum.units[#sum.units + 1] = { name = u.name, v = u.v, source = res.source, width = res.width, length = res.length, height = res.top,
                xL = res.xL, xR = res.xR, zF = res.zF, zB = res.zB, mark = res.mark, bent = res.bent, open = res.open, x = o.x, z = o.z }
            add(cur, extentOf(res), o)
            add(folded, rec.folded, o)
            add(unfolded, rec.unfolded, o)
            sum.height = max(sum.height, res.top, sh.h or 0)
            if res.mark ~= nil then
                sum.workWidth = max(sum.workWidth or 0, res.mark.l - res.mark.r)
            end
        end
    end
    if sum.height <= 0 then
        sum.height = V.H_DEFAULT
    end
    for _, t in ipairs({ cur, folded, unfolded }) do
        t.width = (t.left or 0) + (t.right or 0)
    end
    sum.left, sum.right, sum.front, sum.back = cur.left or 0, cur.right or 0, cur.front or 0, cur.back or 0
    sum.width, sum.widthMin, sum.widthMax = cur.width, folded.width, unfolded.width
    sum.length = sum.front - sum.back
    sum.folded, sum.unfolded = folded, unfolded
    local st = store(headOf(root))
    if st ~= nil then
        st.shape = sum
        local said = st.shapeSaid
        if sum.ready and #units > 1 and (said == nil or said.n ~= #units or abs(said.length - sum.length) >= V.SHAPE_LOG
            or abs(said.left - sum.left) >= V.SHAPE_LOG or abs(said.right - sum.right) >= V.SHAPE_LOG or abs(said.height - sum.height) >= V.SHAPE_LOG) then
            st.shapeSaid = { n = #units, length = sum.length, left = sum.left, right = sum.right, height = sum.height }
            log("ensemble complet de %s : %d véhicules, %.2f m de long en ligne droite, %.2f m de large (%.2f à gauche, %.2f à droite de l'axe du tracteur), %.2f m de haut",
                driverName(root), #units, sum.length, sum.width, sum.left, sum.right, sum.height)
        end
    end
    return sum
end

function V.shapeTick(root, s, now)
    if CollisionFlag == nil or overlapBox == nil or localToWorld == nil then
        return
    end
    local units = unitsOf(root, now)
    if units == nil then
        return
    end
    local check = now - (s.shapeAt or -1e9) >= V.SHAPE_MS
    if check then
        s.shapeAt = now
    end
    local busy = false
    for _, u in ipairs(units) do
        if alive(u.node) then
            local rec = recOf(u.v, u.node)
            if check then
                local sig = stateSig(u.v) .. V.armSig(rec)
                if sig ~= rec.sig then
                    -- l'état change : mesure en cours abandonnée, nouvelles mesures à SHAPE_AFTER
                    rec.sig, rec.sigAt, rec.job, rec.stage = sig, now, nil, 1
                    rec.nextAt = now + V.SHAPE_AFTER[1]
                end
            end
            if rec.job ~= nil then
                if not busy then
                    busy = true
                    if scanStep(rec, V.SHAPE_FRAME) then
                        rec.stage = (rec.stage or 1) + 1
                        local after = V.SHAPE_AFTER[rec.stage]
                        rec.nextAt = after ~= nil and max(now + 500, (rec.sigAt or now) + after) or (now + V.SHAPE_REDO)
                        summarize(root, units)
                    end
                end
            elseif rec.nextAt ~= nil and now >= rec.nextAt and not busy then
                local ok = straight(u.v, u.node)
                -- [FP Capteur-parties-rapide] machine de champ dans un état jamais mesuré : pas d'attente longue
                local first = s.fieldTask and (rec.res == nil or rec.res.sig ~= rec.sig)
                if ok or now - rec.nextAt >= (first and V.PART_BENT or V.SHAPE_BENT_MS) then
                    busy = true
                    scanStart(rec, not ok)
                end
            end
        end
    end
end

-- Lecture. Gabarit de l'ensemble complet de ce véhicule, attelages en ligne droite : { at, ready (tous mesurés), length
-- (m, du plus avancé au plus reculé), front, back (m depuis le nœud racine du tracteur, + avant), width (m), left, right
-- (m de chaque côté de l'axe du tracteur : un outil déporté compte de son côté), height, folded, unfolded ({ left,
-- right, width } au plus étroit et au plus large mesurés depuis le début : replié, déplié), widthMin, widthMax (leurs
-- largeurs), workWidth (écart des repères de travail, nil sans outil à repères), units = { { name, v, source
-- (« collisions » ou « fiche »), width, length, height, xL, xR, zF, zB (repère du nœud racine du véhicule, + gauche,
-- + avant), x, z (sa place dans l'ensemble), mark, bent, open } } } ; nil avant la première mesure
function V.shape(vehicle)
    local st = store(headOf(vehicle))
    return st ~= nil and st.shape or nil
end

-- Lecture. Boîte réelle d'un véhicule dans le repère de son nœud racine, au format de FPClearSense ({ cx, cz, hw,
-- hl, h }) : ses collisions dans son état du moment, jamais plus petite que la fiche du jeu. nil si pas mesuré
function V.boxOf(v)
    local rec = type(v) == "table" and v.fpShape or nil
    local res = rec ~= nil and rec.res or nil
    if res == nil or res.source ~= "collisions" then
        return nil
    end
    local sh = res.sheet
    local xL, xR = max(res.xL, sh.cx + sh.w / 2), min(res.xR, sh.cx - sh.w / 2)
    local zF, zB = max(res.zF, sh.cz + sh.l / 2), min(res.zB, sh.cz - sh.l / 2)
    return { cx = (xL + xR) / 2, cz = (zF + zB) / 2, hw = (xL - xR) / 2, hl = (zF - zB) / 2, h = max(res.top, sh.h or 0) }
end

-- ------------------------------------------------------------------------------------------------------------
-- Patinage
-- ------------------------------------------------------------------------------------------------------------
-- roues du véhicule conduit : glissement du jeu (0 à 1, le plus fort), vitesse des roues (km/h, la plus forte),
-- vitesse au sol (km/h)
function V.slipRead(root)
    local spec = root.spec_wheels
    if type(spec) ~= "table" or type(spec.wheels) ~= "table" then
        return nil
    end
    local game, rim
    -- vitesse des roues : seulement là où la physique tourne (roues créées dans le moteur)
    local physics = root.isServer ~= false and root.isAddedToPhysics ~= false
    for _, wl in ipairs(spec.wheels) do
        local ph = wl.physics
        if type(ph) == "table" and ph.hasGroundContact ~= false then
            local ni = ph.netInfo
            if type(ni) == "table" and type(ni.slip) == "number" and (game == nil or ni.slip > game) then
                game = ni.slip
            end
            if physics and not V.noAxleSpeed and getWheelShapeAxleSpeed ~= nil and wl.node ~= nil and type(ph.wheelShape) == "number"
                and ph.wheelShape ~= 0 and ph.wheelShapeCreated ~= false and type(ph.radius) == "number" then
                local ok, w = pcall(getWheelShapeAxleSpeed, wl.node, ph.wheelShape)
                if not ok or type(w) ~= "number" then
                    -- refusée par le jeu : une seule erreur possible, plus jamais appelée
                    V.noAxleSpeed = true
                    print("[FP-Capteur] patinage : vitesse des roues illisible, plus lue (le glissement du jeu suffit)")
                else
                    local kmh = abs(w) * ph.radius * 3.6
                    if rim == nil or kmh > rim then
                        rim = kmh
                    end
                end
            end
        end
    end
    return game, rim, abs((root.lastSpeedReal or 0) * 3600)
end

function V.slipTick(root, s, now, ds)
    local game, rim, ground = V.slipRead(root)
    if game == nil and rim == nil then
        return
    end
    local own
    if rim ~= nil and rim >= V.SLIP_KMH then
        own = max(0, (rim - ground) / rim)
    end
    -- le glissement du jeu fait foi ; sans lui, la comparaison des vitesses
    local slip = game or own or 0
    local p = s.slip
    if p == nil then
        p = { n = 0 }
        s.slip = p
    end
    p.value, p.game, p.own, p.rim, p.ground, p.at = slip, game, own, rim, ground, now
    if debugOn() and ground > 0.5 and now - (p.debugAt or -1e9) >= V.SLIP_DEBUG_MS then
        p.debugAt = now
        print(string.format("[FP-Capteur] %s : glissement lu dans le jeu %s, vitesses comparées %s (roues %s km/h, sol %.1f km/h)", driverName(root),
            game ~= nil and string.format("%.2f", game) or "illisible", own ~= nil and string.format("%.2f", own) or "illisible",
            rim ~= nil and string.format("%.1f", rim) or "?", ground))
    end
    if slip >= V.SLIP_ON then
        p.lowAt = nil
        p.highAt = p.highAt or now
        if p.ep == nil and now - p.highAt >= V.SLIP_MS then
            p.n = p.n + 1
            p.ep = { t0 = p.highAt, max = slip, dist = 0, quiet = p.n > V.SLIP_LOG }
            if not p.ep.quiet then
                local pitch = 0
                local node = rootOf(root)
                if alive(node) and localDirectionToWorld ~= nil then
                    local _, fy = localDirectionToWorld(node, 0, 0, 1)
                    pitch = math.deg(math.asin(max(-1, min(1, fy or 0))))
                end
                log("%s : patine depuis %.1f s : glissement %d %% (%s), roues à %s km/h pour %.1f km/h au sol, pente %+.0f°", driverName(root),
                    (now - p.highAt) / 1000, floor(slip * 100 + 0.5), game ~= nil and "lu dans le jeu" or "vitesses comparées",
                    rim ~= nil and string.format("%.1f", rim) or "?", ground, pitch)
            end
        end
    else
        p.highAt = nil
        if p.ep ~= nil and slip < V.SLIP_OFF then
            p.lowAt = p.lowAt or now
            if now - p.lowAt >= V.SLIP_END_MS then
                if not p.ep.quiet then
                    log("%s : ne patine plus après %.1f s : glissement au plus %d %%, %.1f m avancés pendant ce temps", driverName(root),
                        (p.lowAt - p.ep.t0) / 1000, floor(p.ep.max * 100 + 0.5), p.ep.dist)
                end
                p.last, p.ep, p.lowAt = p.ep, nil, nil
            end
        else
            p.lowAt = nil
        end
    end
    if p.ep ~= nil then
        p.ep.max, p.ep.dist = max(p.ep.max, slip), p.ep.dist + ds
    end
end

-- Lecture. Glissement (0 à 1), vitesse des roues (km/h ou nil), vitesse au sol (km/h), ms depuis le début du
-- patinage (nil : ne patine pas), source (« jeu » ou « vitesses ») ; nil jamais lu
function V.slip(vehicle)
    local st = store(vehicle)
    local p = st ~= nil and st.vs ~= nil and st.vs.slip or nil
    if p == nil or p.at == nil then
        return nil
    end
    return p.value, p.rim, p.ground, p.ep ~= nil and ((g_time or 0) - p.ep.t0) or nil, p.game ~= nil and "jeu" or "vitesses"
end

-- ------------------------------------------------------------------------------------------------------------
-- Hauteur libre sur le trajet
-- ------------------------------------------------------------------------------------------------------------
-- points du trajet devant le véhicule : { x, z, dx, dz (sens du trajet), d (m depuis le véhicule) }
local function pathAhead(root, x, z, hx, hz)
    local pts = {}
    local dpm = type(root.ad) == "table" and root.ad.drivePathModule or nil
    local wps, idx
    if type(dpm) == "table" and dpm.getWayPoints ~= nil then
        local ok, a, b = pcall(dpm.getWayPoints, dpm)
        if ok then
            wps, idx = a, b
        end
    end
    if type(wps) == "table" and type(idx) == "number" and wps[idx] ~= nil then
        local px, pz, d, nextAt = x, z, 0, V.HEAD_STEP
        for i = idx, #wps do
            local w = wps[i]
            if type(w) ~= "table" or w.x == nil or w.z == nil then
                break
            end
            local seg = sqrt((w.x - px) ^ 2 + (w.z - pz) ^ 2)
            if seg > 0.01 then
                local ux, uz = (w.x - px) / seg, (w.z - pz) / seg
                while nextAt <= d + seg and nextAt <= V.HEAD_AHEAD do
                    local f = nextAt - d
                    pts[#pts + 1] = { x = px + ux * f, z = pz + uz * f, dx = ux, dz = uz, d = nextAt }
                    nextAt = nextAt + V.HEAD_STEP
                end
                d = d + seg
                px, pz = w.x, w.z
            end
            if d >= V.HEAD_AHEAD then
                break
            end
        end
    end
    if #pts == 0 then
        -- pas de trajet lisible : tout droit devant
        local d = V.HEAD_STEP
        while d <= V.HEAD_AHEAD do
            pts[#pts + 1] = { x = x + hx * d, z = z + hz * d, dx = hx, dz = hz, d = d }
            d = d + V.HEAD_STEP
        end
    end
    return pts
end

-- hauteur de la chaussée sous les roues du véhicule de tête (nil sans roues lisibles)
local function wheelGround(root)
    local spec = root.spec_wheels
    if type(spec) ~= "table" or type(spec.wheels) ~= "table" then
        return nil
    end
    local sum, n = 0, 0
    for _, wl in ipairs(spec.wheels) do
        local ph = wl.physics
        if wl.node ~= nil and alive(wl.node) and type(ph) == "table" and ph.positionZ ~= nil then
            local _, y = localToWorld(wl.node, ph.positionX or 0, ph.positionY or 0, ph.positionZ)
            sum, n = sum + y - (tonumber(ph.radius) or 0.5), n + 1
        end
    end
    return n > 0 and sum / n or nil
end

-- un objet dans le volume au-dessus de la chaussée, entre a et b m de haut ? vrai, nom ; off = décalage à gauche de
-- l'axe (ensemble plus large d'un côté)
local function headBox(own, p, y, hw, off, a, b)
    local r = V.far
    r.own, r.found, r.name = own, false, nil
    overlapBox(p.x + p.dz * off, y + (a + b) / 2, p.z - p.dx * off, 0, atan2(p.dx, p.dz), 0, hw, (b - a) / 2, V.HEAD_STEP / 2, "onBox", r, worldMask(), true, true, true, true)
    return r.found, r.name
end

function V.headTick(root, s, now, x, y, z, hx, hy, hz, kmh)
    if now - (s.headAt or -1e9) < V.HEAD_MS then
        return
    end
    s.headAt = now
    if kmh < V.HEAD_KMH or CollisionFlag == nil or raycastAll == nil or overlapBox == nil then
        return
    end
    local h = s.head
    if h == nil then
        h = { cells = {}, order = {}, said = {}, saidN = 0 }
        s.head = h
    end
    local own = s.own or root
    local sum = V.shape(root)
    local sheet = sheetOf(root)
    local height = sum ~= nil and sum.height or (FPPlanBorder ~= nil and FPPlanBorder.heightOf ~= nil and safe(FPPlanBorder.heightOf, root)) or V.H_DEFAULT
    local hw = (sum ~= nil and sum.width or sheet.w) / 2
    local off = sum ~= nil and (sum.left - sum.right) / 2 or 0
    -- chaussée attendue devant : celle des roues, prolongée avec la pente du véhicule
    local base = wheelGround(root) or groundY(x, z)
    local flat = sqrt(hx * hx + hz * hz)
    local rise = flat > 1e-3 and hy / flat or 0
    local f = CollisionFlag
    local groundMask = (f.TERRAIN or 0) + (f.ROAD or 0) + (f.DEFAULT or 0) + (f.STATIC_OBJECT or 0) + (f.BUILDING or 0)
    local best, bestName, bestPt
    for _, p in ipairs(pathAhead(root, x, z, hx, hz)) do
        local key = floor(p.x / V.HEAD_CELL) .. ":" .. floor(p.z / V.HEAD_CELL)
        local c = h.cells[key]
        if c == nil or now - c.at > V.HEAD_AGAIN then
            local fresh = c == nil
            c = nil
            -- chaussée sous ce point : rayon vers le bas ; à défaut le terrain s'il est à la hauteur attendue
            local r = V.far
            r.best, r.y = nil, nil
            local expected = base + rise * p.d
            raycastAll(p.x, expected + V.HEAD_START, p.z, 0, -1, 0, 2 * V.HEAD_START + 1.5 + 0.1 * p.d, "onGround", r, groundMask)
            local sy = r.y
            if sy == nil then
                local ty = groundY(p.x, p.z)
                if abs(ty - expected) <= 1.5 then
                    sy = ty
                end
            end
            if sy == nil then
                h.cells[key] = nil
            else
                c = { y = sy, at = now }
                local hit, name = headBox(own, p, c.y, hw, off, V.HEAD_FROM, V.HEAD_UP)
                if hit then
                    if headBox(own, p, c.y, hw, off, V.HEAD_FROM, V.HEAD_FROM + V.HEAD_LOW) then
                        c.side = true -- objet posé au sol dans la largeur : affaire des capteurs d'obstacle
                    else
                        local lo, hi = V.HEAD_FROM + V.HEAD_LOW, V.HEAD_UP
                        while hi - lo > V.HEAD_PRECISION do
                            local mid = (lo + hi) / 2
                            local got, nm = headBox(own, p, c.y, hw, off, V.HEAD_FROM, mid)
                            if got then
                                hi, name = mid, nm or name
                            else
                                lo = mid
                            end
                        end
                        c.free, c.name = lo, name
                    end
                end
                h.cells[key] = c
                if fresh then
                    h.order[#h.order + 1] = key
                    if #h.order > V.HEAD_KEEP then
                        h.cells[table.remove(h.order, 1)] = nil
                    end
                end
            end
        end
        if c ~= nil and c.free ~= nil then
            if best == nil or c.free < best then
                best, bestName, bestPt = c.free, c.name, p
            end
            local nm = tostring(c.name or "?")
            local said = h.said[nm]
            if not c.logged and c.free < height + V.HEAD_NOTE
                and (said == nil or abs(said.free - c.free) >= V.HEAD_SAME or now - said.at > V.HEAD_SAME_MS) then
                if said == nil then
                    if h.saidN >= 50 then
                        h.said, h.saidN = {}, 0
                    end
                    h.saidN = h.saidN + 1
                end
                h.said[nm] = { free = c.free, at = now }
                local margin = c.free - height
                log("%s : hauteur libre %.2f m sous %s, à %.0f m devant sur le trajet ; l'ensemble fait %.2f m de haut : %s", driverName(root), c.free,
                    nm, p.d, height,
                    margin >= V.HEAD_MARGIN and string.format("passe avec %.2f m de marge", margin) or (margin >= 0
                        and string.format("passe à %.0f cm près", margin * 100) or string.format("ne passe pas, il manque %.2f m", -margin)))
            end
            c.logged = true
        end
    end
    h.height, h.at = height, now
    h.free, h.name, h.dist = best, bestName, bestPt ~= nil and bestPt.d or nil
end

-- Lecture. Hauteur libre la plus basse sur le trajet devant (m, nil : rien au-dessus sur HEAD_AHEAD m), nom de
-- l'objet, distance (m), hauteur de l'ensemble (m), âge de la lecture (ms) ; nil jamais lu (dans un champ : pas lu)
function V.headroom(vehicle)
    local st = store(vehicle)
    local h = st ~= nil and st.vs ~= nil and st.vs.head or nil
    if h == nil or h.at == nil then
        return nil
    end
    return h.free, h.name, h.dist, h.height, (g_time or 0) - h.at
end

-- ------------------------------------------------------------------------------------------------------------
-- Passage d'entrée du champ
-- ------------------------------------------------------------------------------------------------------------
-- un objet dans la bande du côté (lx, lz), entre 0 et b m de l'axe, sur le dernier mètre roulé ? vrai, nom
local function sideBox(own, x, y, z, fx, fz, lx, lz, b)
    local r = V.far
    r.own, r.found, r.name = own, false, nil
    local back = V.ENTRY_STEP / 2
    overlapBox(x - fx * back + lx * b / 2, y + (V.ENTRY_LOW + V.ENTRY_HIGH) / 2, z - fz * back + lz * b / 2, 0, atan2(fx, fz), 0, b / 2,
        (V.ENTRY_HIGH - V.ENTRY_LOW) / 2, back + 0.05, "onBox", r, worldMask(), true, true, true, true)
    return r.found, r.name
end

-- place libre d'un côté de l'axe (m) : objet le plus proche sur le dernier mètre roulé, ou marche du terrain (talus,
-- fossé)
local function sideFree(own, x, z, fx, fz, lx, lz)
    local best, name = V.ENTRY_RANGE, nil
    local gy = groundY(x, z)
    local hit, nm = sideBox(own, x, gy, z, fx, fz, lx, lz, V.ENTRY_RANGE)
    if hit then
        local lo, hi = 0, V.ENTRY_RANGE
        name = nm
        while hi - lo > V.ENTRY_PRECISION do
            local mid = (lo + hi) / 2
            local got, n2 = sideBox(own, x, gy, z, fx, fz, lx, lz, mid)
            if got then
                hi, name = mid, n2 or name
            else
                lo = mid
            end
        end
        best = lo
    end
    local prev = gy
    local o = 0.5
    while o < best do
        local y = groundY(x + lx * o, z + lz * o)
        if abs(y - prev) >= V.ENTRY_BANK then
            best, name = o - 0.25, y > prev and "talus" or "fossé"
            break
        end
        prev = y
        o = o + 0.5
    end
    return best, name
end

local function entryLine(root, e, list)
    -- au plus près de l'axe de chaque côté, et passage le plus étroit, sur toutes les mesures
    local res = { at = g_time or 0, samples = #list }
    for _, m in ipairs(list) do
        if res.left == nil or m.l < res.left then
            res.left, res.leftName = m.l, m.ln
        end
        if res.right == nil or m.r < res.right then
            res.right, res.rightName = m.r, m.rn
        end
        if res.width == nil or m.l + m.r < res.width then
            res.width, res.x, res.z = m.l + m.r, m.x, m.z
        end
    end
    if res.width == nil then
        return
    end
    local sum = V.shape(root)
    local half = sheetOf(root).w / 2
    local alone = { left = half, right = half, width = 2 * half }
    local folded, unfolded = sum ~= nil and sum.folded or alone, sum ~= nil and sum.unfolded or alone
    -- m qui manquent de chaque côté pour passer avec la marge (0 = passe)
    local function lack(w)
        return max(0, w.left + V.ENTRY_MARGIN - res.left), max(0, w.right + V.ENTRY_MARGIN - res.right)
    end
    local function fits(w)
        local l, r = lack(w)
        return l <= 0 and r <= 0
    end
    local function size(w)
        if abs(w.left - w.right) < 0.2 then
            return string.format("%.2f m", w.width)
        end
        return string.format("%.2f m : %.2f à gauche et %.2f à droite de l'axe", w.width, w.left, w.right)
    end
    local function missing(w)
        local l, r = lack(w)
        local t = {}
        if l > 0 then
            t[#t + 1] = string.format("%.2f m à gauche", l)
        end
        if r > 0 then
            t[#t + 1] = string.format("%.2f m à droite", r)
        end
        return "il manque " .. table.concat(t, " et ") .. string.format(" avec %.2f m de marge", V.ENTRY_MARGIN)
    end
    local function side(d, n)
        return d >= V.ENTRY_RANGE and string.format("rien à moins de %.0f m", V.ENTRY_RANGE) or string.format("%s à %.2f m", tostring(n or "objet"), d)
    end
    res.vehicleWidth, res.foldedWidth, res.unfoldedWidth = sum ~= nil and sum.width or alone.width, folded.width, unfolded.width
    res.folded, res.unfolded = folded, unfolded
    res.okFolded, res.okUnfolded = fits(folded), fits(unfolded)
    local verdict
    if unfolded.width - folded.width < 0.2 then
        verdict = res.okFolded and string.format("passe (%s)", size(folded))
            or string.format("ne passe pas sur cet axe (%s), %s", size(folded), missing(folded))
    elseif res.okUnfolded then
        verdict = string.format("passe replié (%s) et déplié (%s)", size(folded), size(unfolded))
    elseif res.okFolded then
        verdict = string.format("passe replié (%s), pas déplié (%s)", size(folded), size(unfolded))
    else
        verdict = string.format("ne passe pas sur cet axe, même replié (%s), %s", size(folded), missing(folded))
    end
    e.last = res
    log("%s : entrée du champ : passage le plus étroit %.2f m ; au plus près de l'axe : à gauche %s, à droite %s (%d mesures sur les %d derniers mètres) : %s",
        driverName(root), res.width, side(res.left, res.leftName), side(res.right, res.rightName), #list, V.ENTRY_KEEP + V.ENTRY_AFTER, verdict)
end

function V.entryTick(root, s, now, x, z, hx, hz, ds, kmh, onField)
    local e = s.entry
    if e == nil then
        e = { list = {}, acc = 0, odo = 0, was = onField }
        s.entry = e
    end
    e.odo = e.odo + ds
    -- entrée : hors champ puis dans un champ
    if onField and e.was == false and e.pending == nil and now - (e.lineAt or -1e9) >= V.ENTRY_GAP_MS and #e.list >= 3 then
        e.pending = 0
    end
    e.was = onField
    local measuring = (not onField or e.pending ~= nil) and kmh <= V.ENTRY_KMH
    if measuring and CollisionFlag ~= nil and overlapBox ~= nil then
        e.acc = e.acc + ds
        if e.acc >= V.ENTRY_STEP then
            e.acc = 0
            local lx, lz = hz, -hx
            local own = s.own or root
            local l, ln = sideFree(own, x, z, hx, hz, lx, lz)
            local r, rn = sideFree(own, x, z, hx, hz, -lx, -lz)
            e.list[#e.list + 1] = { x = x, z = z, l = l, r = r, ln = ln, rn = rn, odo = e.odo }
        end
    end
    -- seuls les derniers mètres roulés comptent (pas une mesure prise plus loin sur la route)
    while e.list[1] ~= nil and e.odo - e.list[1].odo > V.ENTRY_KEEP + V.ENTRY_AFTER do
        table.remove(e.list, 1)
    end
    if e.pending ~= nil then
        e.pending = e.pending + ds
        if e.pending >= V.ENTRY_AFTER or not onField then
            e.pending, e.lineAt = nil, now
            entryLine(root, e, e.list)
            e.list = {}
        end
    elseif onField and #e.list > 0 then
        e.list = {}
    end
end

-- Lecture. Dernier passage d'entrée mesuré : { at, x, z (endroit le plus étroit), width (m, le plus étroit), left,
-- right (m libres au plus près de l'axe), leftName, rightName, vehicleWidth, foldedWidth, unfoldedWidth, folded, unfolded
-- ({ left, right, width } de l'ensemble depuis l'axe du tracteur), okFolded, okUnfolded, samples } ; nil sans entrée mesurée
function V.entryPassage(vehicle)
    local st = store(vehicle)
    local e = st ~= nil and st.vs ~= nil and st.vs.entry or nil
    return e ~= nil and e.last or nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Dégagement des machines de champ
-- ------------------------------------------------------------------------------------------------------------
-- lance la mesure : mètres roulables pour cinq braquages, en avant et en recul (un calcul par regard) ; le résultat
-- se lit avec V.lastClearance une seconde plus tard
function V.clearanceStart(root, why)
    local st = store(root)
    if st == nil or FPClearSense == nil or FPClearSense.roll == nil then
        return false
    end
    st.clearJob = { why = tostring(why or "à la demande"), rolls = {}, i = 0, real = true }
    return true
end

local function rollText(r)
    local t = r.free >= V.CLEAR_DIST and string.format("%d m et plus", V.CLEAR_DIST) or string.format("%.2f m (%s)", r.free, tostring(r.name or "?"))
    if r.crop ~= nil and r.crop < r.free then
        t = t .. string.format(", culture à %.2f m", r.crop)
    end
    return t
end

-- braquages : tout droit, puis mi-braquage et à fond de chaque côté ; chacun en avant puis en recul
local CLEAR_STEER = { 0, 0, 0.5, 0.5, -0.5, -0.5, 1, 1, -1, -1 }

function V.clearTick(root, s, now, task)
    local st = store(root)
    -- arrêt d'une tâche de champ sur un obstacle : mesure lancée d'office
    local state = type(task) == "table" and type(task.io) == "table" and task.state or nil
    local stopped = state ~= nil and V.CLEAR_STATES[state] == true
    if state ~= s.clearState then
        s.clearState, s.clearSince, s.clearN, s.clearDone = state, now, 0, false
    end
    if stopped and st.clearJob == nil then
        local due
        if not s.clearDone then
            due = now - s.clearSince >= V.CLEAR_AFTER and now - (s.clearAt or -1e9) >= V.CLEAR_MIN_MS
        else
            due = s.clearN < V.CLEAR_REDOS and now - s.clearAt >= V.CLEAR_REDO
        end
        if due then
            local why = state
            if s.clearDone then
                s.clearN = s.clearN + 1
                why = state .. ", toujours arrêté"
            elseif type(task.blockedReason) == "string" then
                why = state .. " : " .. task.blockedReason
            end
            s.clearAt, s.clearDone = now, true
            V.clearanceStart(root, why)
        end
    end
    local job = st.clearJob
    if job == nil then
        return
    end
    local C = FPClearSense
    local frac = CLEAR_STEER[job.i + 1]
    if frac == nil then
        st.clearJob = nil
        local was = C.realBox
        C.realBox = job.real
        local around = C.around ~= nil and safe(C.around, root) or nil
        C.realBox = was
        local best
        for _, r in ipairs(job.rolls) do
            r.reach = r.crop ~= nil and min(r.crop, r.free) or r.free
            if best == nil or r.reach > best.reach then
                best = r
            end
        end
        st.clear = { at = now, why = job.why, rolls = job.rolls, around = around, best = best, maxDeg = job.maxDeg, real = job.real,
            contact = job.contact }
        local t = {}
        for k = 1, #job.rolls, 2 do
            local a, b = job.rolls[k], job.rolls[k + 1]
            if a ~= nil and b ~= nil then
                local nm = a.deg == 0 and "tout droit" or string.format("%s à %.0f°", a.deg > 0 and "à gauche" or "à droite", abs(a.deg))
                t[#t + 1] = string.format("%s : %s en avant, %s en recul", nm, rollText(a), rollText(b))
            end
        end
        local ar = ""
        if type(around) == "table" then
            ar = string.format(" ; autour : devant %.2f m, derrière %.2f m, à gauche %.2f m, à droite %.2f m", around.front or 0, around.back or 0,
                around.left or 0, around.right or 0)
        end
        local box = job.real and "gabarit réel" or "fiche du jeu"
        if job.contact ~= nil then
            box = string.format("fiche du jeu, car le gabarit réel touche déjà %s sur place", tostring(job.contact))
        end
        log("%s : dégagement (%s ; %s) : %s%s", driverName(root), job.why, box, table.concat(t, " ; "), ar)
        return
    end
    local dir = job.i % 2 == 0 and 1 or -1
    local deg = frac * (job.maxDeg or 30)
    local was = C.realBox
    C.realBox = job.real
    local ok, free, crop, name, kind, maxDeg = pcall(C.roll, root, deg, dir, V.CLEAR_DIST)
    C.realBox = was
    if not ok or free == nil then
        st.clearJob = nil -- illisible (pas d'ensemble, pas de boîtes de test)
        return
    end
    if job.i == 0 and free <= 0 and job.real then
        -- le gabarit réel touche déjà quelque chose sur place : toutes les distances seraient nulles ; mesure refaite
        -- avec la fiche du jeu
        job.real, job.contact = false, name
        return
    end
    job.i = job.i + 1
    job.maxDeg = job.maxDeg or maxDeg
    job.rolls[#job.rolls + 1] = { deg = deg, dir = dir, free = free, crop = crop, name = name, kind = kind }
end

-- Lecture. Dernier dégagement mesuré : { at, why, real (gabarit réel ou fiche), contact, maxDeg, rolls = { { deg
-- (+ gauche), dir (1 avant, -1 recul), free (m), crop (m avant la culture ou nil), reach (m avant contact ou
-- culture), name, kind } }, around (FPClearSense.around), best (le trajet qui va le plus loin) } ; nil jamais mesuré
function V.lastClearance(vehicle)
    local st = store(vehicle)
    return st ~= nil and st.clear or nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Parties de la machine : coupe, avant, ventre, arrière, bras
-- ------------------------------------------------------------------------------------------------------------
-- Une seule boîte pour toute la machine ne dit pas où elle est large. Ici la machine est coupée en tranches de
-- PART_STEP m ; pour chaque tranche, bord gauche et bord droit de ses propres collisions, en bas (sous PART_SPLIT m) et
-- en haut. Les tranches sont rangées en parties, chacune avec sa largeur dans l'état du moment (déplié, replié, bras
-- sorti ou levé). Une mesure est gardée par état : l'état retrouvé, elle est lue tout de suite.
--   cellule = { z0, z1, e (bord, m signés, + gauche), y0, y1 } ; face = { z, i (bord du morceau étroit voisin), e, c (axe
--   de la machine à cet endroit), y0, y1 }

-- bout et pied du bras de vidange dans le repère de la machine : x, y, z du bout, z du pied ; nil sans bras lisible
local function armOf(v, node)
    if type(v.spec_pipe) ~= "table" or AutoDrive == nil or AutoDrive.getDischargeNode == nil or worldToLocal == nil then
        return nil
    end
    local tip = safe(AutoDrive.getDischargeNode, v)
    if not alive(tip) then
        return nil
    end
    local x, y, z = worldToLocal(node, getWorldTranslation(tip))
    local foot
    local first = type(v.spec_pipe.nodes) == "table" and v.spec_pipe.nodes[1] or nil
    if type(first) == "table" and alive(first.node) then
        foot = first.node
    else
        -- bras sans nœuds déclarés : dernier parent nommé unloadingArm + chiffres
        local n = tip
        for _ = 1, 30 do
            if n == nil or n == 0 then
                break
            end
            local name = getName ~= nil and safe(getName, n) or nil
            if type(name) == "string" and string.find(name, "^unloadingArm%d+$") ~= nil then
                foot = n
            end
            n = getParent ~= nil and safe(getParent, n) or nil
        end
    end
    local fz = z
    if foot ~= nil then
        local _, _, lz = worldToLocal(node, getWorldTranslation(foot))
        fz = lz
    end
    return x, y, z, fz
end

-- position du bras, au demi-mètre, pour l'état de la machine (un bras levé par FarmPilot ne change aucun état du jeu)
local function armSig(rec)
    local x, y = armOf(rec.v, rec.node)
    if x == nil then
        return ""
    end
    if rec.armX == nil or abs(x - rec.armX) > V.PART_ARM_MOVE or abs(y - rec.armY) > V.PART_ARM_MOVE then
        rec.armX, rec.armY = x, y
    end
    return string.format("a%d,%d", floor(rec.armX * 2 + 0.5), floor(rec.armY * 2 + 0.5))
end
V.armSig = armSig

-- mesure complète, une partie des boîtes à chaque regard.
-- (24/12, 1.8.0.4 : aucune ligne « parties de » au journal) le jeu n'a pas de coroutine : le calcul s'arrête (erreur
-- PART_PAUSE) quand ses boîtes du moment sont prises ; au regard suivant il est refait depuis le début, les réponses déjà
-- lues sont gardées (j.memo, j.ids) et ne coûtent rien
V.PART_PAUSE = { pause = true }
local function partScan(rec, j)
    local res = j.res
    j.k = 0
    local function own(x0, x1, y0, y1, z0, z1)
        j.k = j.k + 1
        local found = j.memo[j.k]
        if found == nil then
            if j.budget <= 0 then
                error(V.PART_PAUSE, 0)
            end
            j.budget = j.budget - 1
            found = ownIn(rec, j, x0, x1, y0, y1, z0, z1)
            j.memo[j.k] = found
            if found then
                j.ids[j.k] = V.own.id
            end
        elseif found then
            V.own.id = j.ids[j.k]
        end
        return found
    end
    local X0, X1 = res.xR - 0.05, res.xL + 0.05
    local zB, zF = res.zB - 0.02, res.zF + 0.02
    local n = max(1, math.ceil((zF - zB) / V.PART_STEP - 0.05))
    local step = (zF - zB) / n
    local top = max(res.top + 0.1, V.PART_SPLIT + 0.1)
    local layers = { { j.g + V.PART_LOW, j.g + V.PART_SPLIT }, { j.g + V.PART_SPLIT, j.g + top } }
    -- bord d'une tranche : bord de la tranche voisine essayé d'abord, puis recherche par moitiés. Rendu par excès
    local function edge(side, l, z0, z1, hint)
        local y0, y1 = layers[l][1], layers[l][2]
        local function beyond(e)
            if side > 0 then
                return own(e, X1, y0, y1, z0, z1)
            end
            return own(X0, e, y0, y1, z0, z1)
        end
        local lo, hi = X0 + 0.02, X1 -- du côté gauche : dernier bord touché, premier bord libre
        if side < 0 then
            lo, hi = X1 - 0.02, X0
        end
        if hint ~= nil then
            local inner, outer = hint - side * V.PART_PRECISION * 2, hint + side * V.PART_PRECISION * 0.5
            if (outer - hi) * side >= 0 or not beyond(outer) then
                hi = (outer - hi) * side < 0 and outer or hi
                if (inner - lo) * side > 0 and beyond(inner) then
                    return hint
                elseif (inner - lo) * side > 0 then
                    hi = inner
                end
            else
                lo = outer
            end
        end
        while abs(hi - lo) > V.PART_PRECISION do
            local mid = (lo + hi) / 2
            if beyond(mid) then
                lo = mid
            else
                hi = mid
            end
        end
        return hi
    end
    -- bords par tranche, de l'arrière vers l'avant : E[couche][côté][i]
    local E = { { [1] = {}, [-1] = {} }, { [1] = {}, [-1] = {} } }
    local Z0, Z1 = {}, {}
    for i = 1, n do
        Z0[i], Z1[i] = zB + (i - 1) * step, zB + i * step
        for l = 1, 2 do
            if own(X0, X1, layers[l][1], layers[l][2], Z0[i], Z1[i]) then
                for side = -1, 1, 2 do
                    E[l][side][i] = edge(side, l, Z0[i], Z1[i], E[l][side][i - 1])
                end
            end
        end
    end
    -- bras de vidange : tranches autour de lui dont le haut dépasse, de son côté, le reste de la machine à cet endroit
    -- (son bas, ou le haut de l'autre côté)
    if j.arm == nil then
        local tx, ty, tz, tf = armOf(rec.v, rec.node)
        j.arm = { x = tx, y = ty, z = tz, f = tf } -- lu une fois : le même du début à la fin de la mesure
    end
    local ax, ay, az, fz = j.arm.x, j.arm.y, j.arm.z, j.arm.f
    local arm
    if ax ~= nil then
        local side = ax >= 0 and 1 or -1
        local a, b = min(az, fz) - V.PART_ARM_HALF, max(az, fz) + V.PART_ARM_HALF
        for i = 1, n do
            local zc = (Z0[i] + Z1[i]) / 2
            local e = E[2][side][i]
            if zc >= a and zc <= b and e ~= nil then
                local body = max(0, side * (E[1][side][i] or 0), -side * (E[2][-side][i] or 0))
                if side * e > body + V.PART_OVER then
                    arm = arm or { side = side, i0 = i, i1 = i, e = e, body = body, cells = {} }
                    arm.i1 = i
                    arm.e = side > 0 and max(arm.e, e) or min(arm.e, e)
                    arm.body = max(arm.body, body)
                    arm.cells[i] = e
                    E[2][side][i] = side * body
                end
            end
        end
    end
    -- bord de la machine par tranche et par côté, toutes hauteurs
    local function body(i, side)
        local a, b = E[1][side][i], E[2][side][i]
        if a == nil or b == nil then
            return a or b
        end
        return side > 0 and max(a, b) or min(a, b)
    end
    -- coupe : autour des repères de travail ; tout ce qui est devant leur arrière quand ils sont à l'avant
    local part = {}
    local m = res.mark
    if m ~= nil and m.f ~= nil then
        local front = (m.f + m.b) / 2 > (zF + zB) / 2
        for i = 1, n do
            local zc = (Z0[i] + Z1[i]) / 2
            if (front and zc >= m.b - V.PART_STEP / 2) or (not front and zc >= m.b - V.PART_STEP and zc <= m.f + V.PART_STEP) then
                part[i] = "coupe"
            end
        end
    end
    -- ventre : de chaque côté, les tranches qui se touchent autour du bord le plus large (hors coupe)
    local bi0, bi1
    local belly = {}
    for side = -1, 1, 2 do
        local best, bestE
        for i = 1, n do
            local e = part[i] == nil and body(i, side) or nil
            if e ~= nil and (bestE == nil or side * e > side * bestE + 0.01) then
                best, bestE = i, e
            end
        end
        if best ~= nil then
            local a, b = best, best
            local function wide(i)
                local e = i >= 1 and i <= n and part[i] == nil and body(i, side) or nil
                return e ~= nil and side * e >= side * bestE - V.PART_BELLY
            end
            while wide(a - 1) or wide(a - 2) do a = a - 1 end
            while wide(b + 1) or wide(b + 2) do b = b + 1 end
            belly[side] = { e = bestE, zB = Z0[a], zF = Z1[b] }
            bi0, bi1 = min(bi0 or a, a), max(bi1 or b, b)
        end
    end
    for i = 1, n do
        if part[i] == nil and bi0 ~= nil then
            part[i] = i < bi0 and "arriere" or (i > bi1 and "avant" or "ventre")
        end
    end
    -- faces : là où la machine s'élargit d'une tranche à l'autre ; le bord avant ou arrière exact du morceau large y est
    -- cherché, et la cellule raccourcie d'autant
    local C0, C1 = {}, {} -- C0[couche][côté][i], C1 : bouts exacts des cellules
    local faces = {}
    for l = 1, 2 do
        C0[l], C1[l] = { [1] = {}, [-1] = {} }, { [1] = {}, [-1] = {} }
        for side = -1, 1, 2 do
            for i = 1, n do
                local e = E[l][side][i]
                C0[l][side][i], C1[l][side][i] = Z0[i], Z1[i]
                if e ~= nil then
                    local axis = (E[l][1][i] + E[l][-1][i]) / 2
                    for dir = -1, 1, 2 do
                        local other = E[l][side][i + dir]
                        local inner = other ~= nil and other or axis
                        if other == nil or side * e > side * other + V.PART_FACE then
                            local a, b = inner + side * 0.05, e
                            local x0, x1 = min(a, b), max(a, b)
                            -- dir > 0 : bout avant ; lo = encore de la machine au-delà, hi = plus rien au-delà
                            local lo, hi = dir > 0 and Z0[i] or Z1[i], dir > 0 and Z1[i] or Z0[i]
                            if x1 - x0 > 0.02 then
                                while abs(hi - lo) > V.PART_PRECISION do
                                    local mid = (lo + hi) / 2
                                    if own(x0, x1, layers[l][1], layers[l][2], min(mid, dir > 0 and Z1[i] or Z0[i]), max(mid, dir > 0 and Z1[i] or Z0[i])) then
                                        lo = mid
                                    else
                                        hi = mid
                                    end
                                end
                            else
                                hi = dir > 0 and Z1[i] or Z0[i]
                            end
                            if dir > 0 then
                                C1[l][side][i] = hi
                            else
                                C0[l][side][i] = hi
                            end
                            faces[#faces + 1] = { l = l, part = part[i], side = side, dir = dir, z = hi, i = inner, e = e, c = axis }
                        end
                    end
                end
            end
        end
    end
    -- dessous et dessus d'un morceau
    local function heights(x0, x1, z0, z1)
        local yb, yt = j.g - V.SHAPE_DOWN, j.g + top
        local lo, hi = yb, yt -- dessus : lo touché au-dessus, hi libre au-dessus
        while hi - lo > V.PART_PRECISION * 2 do
            local mid = (lo + hi) / 2
            if own(x0, x1, mid, yt, z0, z1) then lo = mid else hi = mid end
        end
        local up = hi
        lo, hi = yb, yt -- dessous : lo libre en dessous, hi touché en dessous
        while hi - lo > V.PART_PRECISION * 2 do
            local mid = (lo + hi) / 2
            if own(x0, x1, yb, mid, z0, z1) then hi = mid else lo = mid end
        end
        return lo - j.g, up - j.g
    end
    -- parties
    local prof = { at = g_time or 0, sig = j.sig, bent = j.bent, step = step, n = n, parts = {}, faces = {}, g = j.g, mark = m,
        arm = ax ~= nil and { x = ax, y = ay, z = az } or nil }
    local byName = {}
    for _, name in ipairs({ "coupe", "avant", "ventre", "arriere" }) do
        local p
        for i = 1, n do
            local eL, eR = body(i, 1), body(i, -1)
            if part[i] == name and eL ~= nil and eR ~= nil then
                p = p or { name = name, zB = Z0[i], zF = Z1[i], xL = eL, xR = eR, cells = { [1] = {}, [-1] = {} } }
                p.zF, p.xL, p.xR = Z1[i], max(p.xL, eL), min(p.xR, eR)
                -- bords au ras du sol à part : un objet bas passe sous ce qui est large en haut
                if E[1][1][i] ~= nil then
                    p.lowL, p.lowR = max(p.lowL or -1e9, E[1][1][i]), min(p.lowR or 1e9, E[1][-1][i])
                end
                for side = -1, 1, 2 do
                    for l = 1, 2 do
                        local e = E[l][side][i]
                        if e ~= nil and C1[l][side][i] - C0[l][side][i] > 0.01 then
                            local c = p.cells[side]
                            c[#c + 1] = { z0 = C0[l][side][i], z1 = C1[l][side][i], e = e, l = l }
                        end
                    end
                end
            end
        end
        if p ~= nil then
            p.y0, p.y1 = heights(p.xR, p.xL, p.zB, p.zF)
            if name == "ventre" then
                -- bouts exacts du morceau large, de chaque côté
                local zF, zB
                for side = -1, 1, 2 do
                    local b = belly[side]
                    if b ~= nil then
                        local f, r
                        for _, c in ipairs(p.cells[side]) do
                            if side * c.e >= side * b.e - V.PART_BELLY then
                                f, r = max(f or c.z1, c.z1), min(r or c.z0, c.z0)
                            end
                        end
                        b.zF, b.zB = f or b.zF, r or b.zB
                        zF, zB = max(zF or b.zF, b.zF), min(zB or b.zB, b.zB)
                    end
                end
                p.left, p.right = belly[1], belly[-1]
                p.zF, p.zB = zF or p.zF, zB or p.zB
            end
            prof.parts[#prof.parts + 1] = p
            byName[name] = p
        end
    end
    local function yRange(l, p)
        if l == 1 then
            return V.PART_FOOT, V.PART_SPLIT
        end
        return V.PART_SPLIT, max(V.PART_SPLIT + 0.2, min(top, p ~= nil and p.y1 or top))
    end
    for _, p in ipairs(prof.parts) do
        for side = -1, 1, 2 do
            for _, c in ipairs(p.cells[side]) do
                c.y0, c.y1 = yRange(c.l, p)
            end
        end
    end
    for _, f in ipairs(faces) do
        if byName[f.part] ~= nil then
            f.y0, f.y1 = yRange(f.l, byName[f.part])
            prof.faces[#prof.faces + 1] = f
        end
    end
    if arm ~= nil then
        local side = arm.side
        local inner = side * arm.body
        local p = { name = "bras", zB = Z0[arm.i0], zF = Z1[arm.i1], xL = side > 0 and arm.e or inner, xR = side > 0 and inner or arm.e,
            cells = { [1] = {}, [-1] = {} }, armSide = side }
        p.y0, p.y1 = heights(min(inner + side * 0.05, arm.e), max(inner + side * 0.05, arm.e), p.zB, p.zF)
        for i, e in pairs(arm.cells) do
            local c = p.cells[side]
            c[#c + 1] = { z0 = Z0[i], z1 = Z1[i], e = e, y0 = p.y0, y1 = p.y1, l = 2 }
        end
        prof.faces[#prof.faces + 1] = { l = 2, part = "bras", side = side, dir = 1, z = p.zF, i = inner, e = arm.e, c = 0, y0 = p.y0, y1 = p.y1 }
        prof.faces[#prof.faces + 1] = { l = 2, part = "bras", side = side, dir = -1, z = p.zB, i = inner, e = arm.e, c = 0, y0 = p.y0, y1 = p.y1 }
        prof.parts[#prof.parts + 1] = p
    end
    -- nom des formes qui font la largeur du ventre (à lire si la largeur étonne)
    local pb = byName.ventre
    if pb ~= nil then
        prof.shapes = {}
        for side = -1, 1, 2 do
            local e = side > 0 and pb.xL or pb.xR
            if own(min(e, e - side * 0.12), max(e, e - side * 0.12), j.g + V.PART_LOW, j.g + top, pb.zB, pb.zF) then
                prof.shapes[side] = tostring(getName ~= nil and V.own.id ~= nil and safe(getName, V.own.id) or "?")
            end
        end
    end
    prof.tests = j.tests
    return prof
end

local function sideText(e, side)
    return string.format("%.2f", side * e)
end

local PART_LABEL = { coupe = "coupe", avant = "avant", ventre = "ventre", arriere = "arrière", bras = "bras de vidange" }

-- nom d'une partie et de son côté, pour le journal
local function partLabel(name, side)
    if name == "ventre" or name == "avant" then
        return PART_LABEL[name] .. (side > 0 and " gauche" or " droit")
    end
    return PART_LABEL[name] .. (side > 0 and " à gauche" or " à droite")
end

local function profChanged(a, b)
    if a == nil or #a.parts ~= #b.parts then
        return true
    end
    for i, p in ipairs(b.parts) do
        local q = a.parts[i]
        if q.name ~= p.name or abs(q.xL - p.xL) >= V.SHAPE_LOG or abs(q.xR - p.xR) >= V.SHAPE_LOG or abs(q.zF - p.zF) > V.PART_STEP + 0.05
            or abs(q.zB - p.zB) > V.PART_STEP + 0.05 or abs(q.y0 - p.y0) >= 0.3 then
            return true
        end
    end
    return false
end

local function profLog(rec, prof)
    local t = {}
    for _, p in ipairs(prof.parts) do
        if p.name == "bras" then
            t[#t + 1] = string.format("bras de vidange %s m %s (de %.1f à %.1f m, entre %.2f et %.2f m de haut)", sideText(p.armSide > 0 and p.xL or p.xR, p.armSide),
                p.armSide > 0 and "à gauche" or "à droite", p.zB, p.zF, p.y0, p.y1)
        else
            local low = p.lowL ~= nil and (p.lowL < p.xL - 0.1 or p.lowR > p.xR + 0.1) and string.format(", %.2f et %.2f sous %.1f m de haut", p.lowL, -p.lowR, V.PART_SPLIT) or ""
            t[#t + 1] = string.format("%s %.2f m à gauche et %.2f m à droite (de %.1f à %.1f m%s ; %.2f à %.2f m de haut)", PART_LABEL[p.name], p.xL, -p.xR, p.zB, p.zF, low, p.y0, p.y1)
        end
    end
    log("parties de %s : %s ; mètres en long depuis le nœud racine, + vers l'avant ; %d tranches de %.2f m, %d boîtes%s%s", rec.name, table.concat(t, " ; "), prof.n, prof.step,
        prof.tests, prof.bent and ", éléments pas alignés" or "",
        prof.shapes ~= nil and string.format(" ; formes au bord du ventre : %s à gauche, %s à droite", tostring(prof.shapes[1] or "?"), tostring(prof.shapes[-1] or "?")) or "")
end

-- mesure des parties, machines de champ seulement : après la mesure du gabarit du même état, une machine à la fois
function V.partTick(root, s, now)
    if CollisionFlag == nil or overlapBox == nil or localToWorld == nil then
        return
    end
    local units = unitsOf(root, now)
    if units == nil then
        return
    end
    for _, u in ipairs(units) do
        local rec = u.v.fpShape
        if rec ~= nil and rec.res ~= nil and rec.res.source == "collisions" and alive(rec.node) then
            local j = rec.partJob
            if j ~= nil and j.sig ~= rec.sig then
                rec.partJob, j = nil, nil -- l'état a changé pendant la mesure
            end
            if j ~= nil then
                local ok = straight(u.v, u.node)
                if not ok and not j.bent then
                    j.bentAt = j.bentAt or now
                    if now - j.bentAt >= (j.first and V.PART_BENT or V.SHAPE_BENT_MS) then
                        j.bent = true
                    end
                end
                if ok or j.bent then
                    j.rx, j.ry, j.rz = getWorldRotation(rec.node)
                    j.budget = j.first and V.PART_FIRST or V.PART_FRAME
                    local fine, prof = pcall(partScan, rec, j)
                    if not fine and prof ~= V.PART_PAUSE then
                        rec.partJob = nil
                        error(prof, 0)
                    end
                    if fine then
                        rec.partJob = nil
                        prof.early, prof.bent = j.early, j.bent
                        rec.profs = rec.profs or {}
                        rec.profOrder = rec.profOrder or {}
                        if rec.profs[j.sig] == nil then
                            rec.profOrder[#rec.profOrder + 1] = j.sig
                            if #rec.profOrder > V.PART_KEEP then
                                rec.profs[table.remove(rec.profOrder, 1)] = nil
                            end
                        end
                        rec.profs[j.sig], rec.prof = prof, prof
                        if profChanged(rec.profSaid, prof) then
                            rec.profSaid = prof
                            profLog(rec, prof)
                        end
                    end
                end
                return
            end
            local known = rec.profs ~= nil and rec.profs[rec.sig] or nil
            if known ~= nil then
                rec.prof = known
            end
            -- [FP-DEBUT Capteur-parties-rapide]
            -- (24/12, 1.8.0.5 : bras relevé à 18:57:24, parties mesurées à 18:57:49 ; attente de la 2e mesure du gabarit, 16
            -- boîtes par regard, puis pause pendant le recul d'entrée) état jamais mesuré : mesure dès le premier gabarit,
            -- plus vite ; refaite au calme une fois le mouvement fini, ou une fois la machine droite
            local settled = (rec.stage or 1) >= V.PART_STAGE
            local want
            if known == nil then
                want = (rec.stage or 1) >= 2
            else
                want = settled and (known.early or now - known.at >= V.PART_REDO
                    or (known.bent and now - known.at >= V.PART_BENT and straight(u.v, u.node)))
            end
            -- [FP-FIN Capteur-parties-rapide]
            if rec.job == nil and rec.res.sig == rec.sig and want then
                local x, y, z = getWorldTranslation(rec.node)
                rec.partJob = { first = known == nil, early = not settled, sig = rec.sig, res = rec.res, g = groundY(x, z) - y, tests = 0, budget = 0, memo = {}, ids = {} }
                return
            end
        end
    end
end

-- mesure de l'état du moment ; vrai en second si c'est celle d'un autre état (celui du moment n'est pas encore mesuré)
local function profOf(v)
    local rec = type(v) == "table" and v.fpShape or nil
    if rec == nil then
        return nil
    end
    local now = rec.profs ~= nil and rec.sig ~= nil and rec.profs[rec.sig] or nil
    if now ~= nil then
        return now, false, rec
    end
    return rec.prof, true, rec
end

-- Lecture. Parties d'une machine dans l'état du moment, repère de son nœud racine : liste de { name (« coupe »,
-- « avant », « ventre », « arriere », « bras »), zF, zB (m en long, + avant), xL, xR (m en travers, + gauche ; pour le
-- bras, seulement ce qui dépasse), y0, y1 (m au-dessus du sol), lowL, lowR (bords sous PART_SPLIT m de haut), left,
-- right (ventre : { e, zB, zF } de chaque côté), stale (vrai : mesure d'un autre état) } ; nil si jamais mesuré.
-- Une partie absente n'est pas dans la liste
function V.parts(vehicle)
    local prof, stale = profOf(vehicle)
    if prof == nil then
        return nil
    end
    local list = { at = prof.at, stale = stale }
    for _, p in ipairs(prof.parts) do
        list[#list + 1] = { name = p.name, zF = p.zF, zB = p.zB, xL = p.xL, xR = p.xR, y0 = p.y0, y1 = p.y1, lowL = p.lowL, lowR = p.lowR,
            left = p.left, right = p.right, stale = stale }
    end
    return list
end

-- objets fixes seulement : ni engins, ni joueurs, ni animaux
V.near = {}
function V.near:onBox(id)
    if id ~= nil and id ~= 0 then
        local yes, name, kind = counts(self.own, id)
        if yes and (kind == nil or kind == "fixe") then
            self.found, self.name, self.id = true, name, id
            return false
        end
    end
    return true
end

local function fixedMask()
    local f = CollisionFlag
    return (f.DEFAULT or 0) + (f.STATIC_OBJECT or 0) + (f.TREE or 0) + (f.BUILDING or 0)
end

-- un objet fixe dans cette boîte du repère d'une machine ?
local function fixedIn(q, x0, x1, y0, y1, z0, z1)
    if x1 < x0 then
        x0, x1 = x1, x0
    end
    if z1 < z0 then
        z0, z1 = z1, z0
    end
    local wx, wy, wz = localToWorld(q.node, (x0 + x1) / 2, q.g + (y0 + y1) / 2, (z0 + z1) / 2)
    local r = V.near
    r.own, r.found = q.own, false
    q.tests = q.tests + 1
    overlapBox(wx, wy, wz, q.rx, q.ry, q.rz, max(0.005, (x1 - x0) / 2), max(0.005, (y1 - y0) / 2), max(0.005, (z1 - z0) / 2), "onBox", r, fixedMask(), true, true, true, true)
    if r.found then
        q.name, q.id = r.name, r.id
    end
    return r.found
end

local function whatOf(q)
    local tree = CollisionFlag.TREE ~= nil and CollisionFlag.getHasGroupFlagSet ~= nil and safe(CollisionFlag.getHasGroupFlagSet, q.id, CollisionFlag.TREE) == true
    return (tree and "arbre " or "") .. tostring(q.name or "?")
end

-- premier objet le long d'une face : m avant de le toucher (dir > 0 vers l'avant), nil si rien sur reach m
local function faceRun(q, f, dir, reach, shift)
    local a, b = f.i + shift, f.e + shift
    if not fixedIn(q, a, b, f.y0, f.y1, f.z, f.z + dir * reach) then
        return nil
    end
    local what = whatOf(q)
    local lo, hi = 0, reach
    while hi - lo > V.PART_PRECISION do
        local mid = (lo + hi) / 2
        if fixedIn(q, a, b, f.y0, f.y1, f.z, f.z + dir * mid) then hi = mid else lo = mid end
    end
    return lo, what
end

-- bord intérieur des objets devant une face, sur reach m, cherché depuis l'axe de la machine : décalage (m, signé) qui
-- dégage cette face, et ce bord
local function faceNeed(q, f, dir, reach, shift)
    local a, b = f.c + shift, f.e + shift
    local lo, hi = a, b -- lo : rien entre a et lo ; hi : touché entre a et hi
    while abs(hi - lo) > V.PART_PRECISION do
        local mid = (lo + hi) / 2
        if fixedIn(q, a, mid, f.y0, f.y1, f.z, f.z + dir * reach) then hi = mid else lo = mid end
    end
    return lo - b, lo
end

-- objet le plus proche sur le côté d'une partie : m entre son bord et l'objet (moins de 0 : dans sa largeur), x, z
local function sideNear(q, p, side, range)
    local cells = p.cells[side]
    if #cells == 0 then
        return nil
    end
    -- d'abord toute la partie d'un coup
    local eMin, eMax, y0, y1, z0, z1
    for _, c in ipairs(cells) do
        eMin, eMax = min(eMin or side * c.e, side * c.e), max(eMax or side * c.e, side * c.e)
        y0, y1 = min(y0 or c.y0, c.y0), max(y1 or c.y1, c.y1)
        z0, z1 = min(z0 or c.z0, c.z0), max(z1 or c.z1, c.z1)
    end
    if not fixedIn(q, side * max(0, eMin - V.PART_DEEP), side * (eMax + range), y0, y1, z0, z1) then
        return nil
    end
    local best, bx, bz, what = range, nil, nil, nil
    for _, c in ipairs(cells) do
        local from = c.e - side * min(V.PART_DEEP, max(0, side * c.e))
        if fixedIn(q, from, c.e + side * best, c.y0, c.y1, c.z0, c.z1) then
            what = whatOf(q)
            local lo, hi = from, c.e + side * best
            while abs(hi - lo) > V.PART_PRECISION do
                local mid = (lo + hi) / 2
                if fixedIn(q, from, mid, c.y0, c.y1, c.z0, c.z1) then hi = mid else lo = mid end
            end
            best, bx, bz = side * (lo - c.e), lo, (c.z0 + c.z1) / 2
        end
    end
    if bx == nil then
        return nil
    end
    return best, bx, bz, what
end

local function queryOf(vehicle, u, head)
    local prof, stale, rec = profOf(u.v)
    if prof == nil or not alive(rec.node) or overlapBox == nil or getWorldRotation == nil then
        return nil
    end
    local q = { node = rec.node, own = head, g = prof.g, tests = 0, prof = prof, stale = stale, v = u.v }
    q.rx, q.ry, q.rz = getWorldRotation(rec.node)
    return q
end

local function unitQueries(vehicle)
    local head = headOf(vehicle)
    local list = {}
    for _, u in ipairs(unitsOf(vehicle, g_time or 0) or {}) do
        local q = queryOf(vehicle, u, head)
        if q ~= nil then
            list[#list + 1] = q
        end
    end
    return list
end

-- Lecture, mesurée sur place à l'appel (machine arrêtée ou en marche). Objet fixe le plus proche de chaque partie et de
-- chaque côté, à moins de range m : liste de { part, side (1 gauche, -1 droite), dist (m ; 0 ou moins = touche), face
-- (« cote » : à côté de la partie ; « avant », « arriere » : devant ou derrière le morceau qui dépasse, à moins de
-- PART_FACE_RANGE m, dist est alors en long), need (m de décalage de la machine pour ne plus le toucher, + gauche), x, z
-- (monde), what, vehicle, stale } ; liste vide : rien ; nil : parties pas encore mesurées
function V.partsNear(vehicle, range)
    range = range or 1.0
    local list = unitQueries(vehicle)
    if #list == 0 then
        return nil
    end
    local out = {}
    for _, q in ipairs(list) do
        local best = {}
        local function keep(e)
            local k = e.part .. e.side
            if best[k] == nil then
                out[#out + 1] = e
                best[k] = #out
            elseif e.dist < out[best[k]].dist then
                out[best[k]] = e
            end
        end
        local function add(part, side, dist, face, need, x, z, what)
            local wx, _, wz = localToWorld(q.node, x, 0, z)
            keep({ part = part, side = side, dist = dist, face = face, need = need, x = wx, z = wz, what = what, vehicle = q.v, stale = q.stale })
        end
        for _, p in ipairs(q.prof.parts) do
            for side = -1, 1, 2 do
                local d, x, z, what = sideNear(q, p, side, range)
                if d ~= nil then
                    add(p.name, side, d, "cote", d < 0 and side * d or 0, x, z, what)
                end
            end
        end
        local reach = min(range, V.PART_FACE_RANGE)
        for _, f in ipairs(q.prof.faces) do
            local run, what = faceRun(q, f, f.dir, reach, 0)
            if run ~= nil then
                local need, x = faceNeed(q, f, f.dir, reach, 0)
                add(f.part, f.side, run, f.dir > 0 and "avant" or "arriere", need, x, f.z + f.dir * run, what)
            end
        end
    end
    return out
end

-- Lecture, mesurée sur place à l'appel. Ce que chaque partie touchera si la machine se décale de shift m (+ gauche) et
-- roule tout droit de ahead m (moins de 0 : en recul) : liste de { part, side, run (m avant de toucher ; 0 = dès le
-- décalage), need (m de décalage en plus pour que la partie passe, + gauche), x, z (monde), what, vehicle, stale } ;
-- liste vide : tout passe ; nil : parties pas encore mesurées
function V.partsSweep(vehicle, ahead, shift)
    ahead, shift = ahead or 5, shift or 0
    local list = unitQueries(vehicle)
    if #list == 0 then
        return nil
    end
    local dir, reach = ahead < 0 and -1 or 1, abs(ahead)
    local out = {}
    for _, q in ipairs(list) do
        local best = {}
        local function add(part, side, run, need, x, z, what)
            local k = part .. side
            local wx, _, wz = localToWorld(q.node, x, 0, z)
            local e = best[k]
            if e == nil then
                e = { part = part, side = side, run = run, need = need, x = wx, z = wz, what = what, vehicle = q.v, stale = q.stale }
                best[k] = e
                out[#out + 1] = e
                return
            end
            if run < e.run then
                e.run, e.x, e.z, e.what = run, wx, wz, what
            end
            if abs(need) > abs(e.need) then
                e.need = need
            end
        end
        -- le décalage lui-même : place à côté de chaque partie, du côté où elle va
        if abs(shift) > 0.01 then
            local side = shift > 0 and 1 or -1
            for _, p in ipairs(q.prof.parts) do
                local d, x, z, what = sideNear(q, p, side, abs(shift))
                if d ~= nil and d < abs(shift) then
                    add(p.name, side, 0, -side * (abs(shift) - d), x, z, what)
                end
            end
        end
        if reach > 0.01 then
            for _, f in ipairs(q.prof.faces) do
                if f.dir == dir then
                    local run, what = faceRun(q, f, dir, reach, shift)
                    if run ~= nil then
                        local need, x = faceNeed(q, f, dir, reach, shift)
                        add(f.part, f.side, run, need, x, f.z + dir * run, what)
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.run < b.run end)
    return out
end

local function sweepText(vehicle, ahead)
    local list = V.partsSweep(vehicle, ahead, 0)
    if list == nil then
        return "pas mesuré"
    end
    if #list == 0 then
        return string.format("rien sur %.0f m", abs(ahead))
    end
    local t = {}
    for _, e in ipairs(list) do
        t[#t + 1] = string.format("%s touche %s dans %.2f m (passe avec %.2f m de décalage à %s)", partLabel(e.part, e.side), e.what, e.run, abs(e.need), e.need > 0 and "gauche" or "droite")
    end
    return table.concat(t, ", ")
end

-- [FP-DEBUT Capteur-passage-ventre]
-- (24/12, Ventor 4150 : ventre de 6,10 m derrière une coupe de 3,50 m, rien ne montrait la place qu'il va prendre)
-- passage du ventre : de chaque côté où la machine est plus large que sa coupe, la bande que ce bord va balayer sur
-- PASS_AHEAD m, devant lui en marche avant, derrière lui en recul, sur le chemin donné par le braquage du moment ;
-- objets fixes cherchés dedans. Mesure et dessin seulement

-- chemin de la machine : pose du point de conduite, rotation k (1/m, + gauche) et glissement u par mètre avancé
local function passPath(io)
    local k, u = nil, nil
    if io.steerTwist ~= nil then
        k, u = io:steerTwist()
    end
    if k == nil then
        k, u = io.steerCurvature ~= nil and io:steerCurvature() or 0, 0
    end
    local x, z, hx, hz = io:tractorPose()
    return { x = x, z = z, hx = hx, hz = hz, k = k, u = u }
end

-- point de la machine (a m devant le point de conduite, b m à sa gauche) après s m avancés (moins de 0 : reculés) :
-- x, z (monde), rotation faite (rad, + gauche)
local function passAt(g, a, b, s)
    local t = g.k * s
    local c, sn = math.cos(t), math.sin(t)
    local A, B = s, g.k * s * s / 2
    if abs(g.k) > 1e-4 then
        A, B = sn / g.k, (1 - c) / g.k
    end
    local f, l = A - g.u * B + a * c - b * sn, B + g.u * A + a * sn + b * c
    return g.x + g.hx * f + g.hz * l, g.z + g.hz * f - g.hx * l, t
end

-- bord de la machine d'un côté, coupe et bras à part : e (m, signé), z (bout avant ou arrière du morceau le plus large,
-- repère du nœud racine), low (bord sous PART_SPLIT m de haut), y1 (dessus) ; nil si pas plus large que la coupe
local function passEdge(prof, side, dir)
    local cut, best = nil, nil
    local list = {}
    for _, p in ipairs(prof.parts) do
        local own = p.name == "ventre" and (side > 0 and p.left or p.right) or nil
        local e = side > 0 and p.xL or p.xR
        if p.name == "coupe" then
            cut = side * e
        elseif p.name ~= "bras" then
            list[#list + 1] = { e = side * e, zF = own ~= nil and own.zF or p.zF, zB = own ~= nil and own.zB or p.zB, low = p.lowL ~= nil and side * (side > 0 and p.lowL or p.lowR) or nil, y1 = p.y1 }
            best = max(best or -1e9, side * e)
        end
    end
    if cut == nil or best == nil or best <= cut + V.PASS_WIDER then
        return nil
    end
    local r = { e = side * best, y1 = V.PART_SPLIT }
    for _, p in ipairs(list) do
        if p.e >= best - V.PASS_WIDER then
            r.z = dir > 0 and max(r.z or p.zF, p.zF) or dir < 0 and min(r.z or p.zB, p.zB)
            r.low = max(r.low or 0, p.low or 0)
            r.y1 = max(r.y1, p.y1)
        end
    end
    r.low = side * r.low
    return r
end

function V.passTick(root, s, now, io)
    if now - (s.passAt or -1e9) < V.PART_WATCH_MS then
        return
    end
    s.passAt = now
    local prof, stale, rec = profOf(root)
    if prof == nil or not alive(rec.node) or io.tractorPose == nil then
        s.pass = nil
        return
    end
    local v = io.speed ~= nil and io:speed() or 0
    if abs(v) > 0.3 then
        s.passDir = v < 0 and -1 or 1
    end
    local dir = s.passDir or 1
    local g = passPath(io)
    local nx, _, nz = getWorldTranslation(rec.node)
    local a0, b0 = (nx - g.x) * g.hx + (nz - g.z) * g.hz, (nx - g.x) * g.hz - (nz - g.z) * g.hx
    local yaw = math.atan2(g.hx, g.hz)
    local q = { node = rec.node, own = headOf(root), tests = 0 }
    local r = V.near
    local pass = { at = now, dir = dir, stale = stale, a0 = a0, b0 = b0 }
    for side = -1, 1, 2 do
        local edge = passEdge(prof, side, dir)
        if edge ~= nil then
            local n = math.ceil(V.PASS_AHEAD / V.PASS_STEP)
            for i = 1, n do
                local d = (i - 1) * V.PASS_STEP
                if edge.run ~= nil or abs(g.k) * d > V.PASS_TURN then
                    break
                end
                for l = 1, 2 do
                    local w = l == 1 and edge.low or edge.e
                    local y0, y1 = l == 1 and V.PART_FOOT or V.PART_SPLIT, l == 1 and V.PART_SPLIT or edge.y1
                    if edge.run == nil and side * w > 0.1 and y1 - y0 > 0.1 then
                        local x, z, t = passAt(g, a0 + edge.z + dir * V.PASS_STEP / 2, b0 + w / 2, dir * d)
                        r.own, r.found = q.own, false
                        overlapBox(x, groundY(x, z) + (y0 + y1) / 2, z, 0, yaw + t, 0, abs(w) / 2, (y1 - y0) / 2, V.PASS_STEP / 2, "onBox", r, fixedMask(), true, true, true, true)
                        if r.found then
                            q.name, q.id = r.name, r.id
                            edge.run, edge.what = d, whatOf(q)
                            edge.x, edge.zw = x, z
                        end
                    end
                end
            end
            pass[side] = edge
            local said = s.passSaid ~= nil and s.passSaid[side] or nil
            if edge.run ~= nil and (said == nil or said.what ~= edge.what or now - said.at > 5000) and (s.passN or 0) < V.PASS_LOG then
                s.passN = (s.passN or 0) + 1
                log("%s : passage du ventre à %s : %s entre %.1f et %.1f m %s lui, sur son chemin (bord à %.2f m de l'axe, courbe %.3f/m)", driverName(root), side > 0 and "gauche" or "droite",
                    edge.what, edge.run, edge.run + V.PASS_STEP, dir > 0 and "devant" or "derrière", side * edge.e, g.k)
            end
            if edge.run ~= nil then
                s.passSaid = s.passSaid or {}
                s.passSaid[side] = { what = edge.what, at = now }
            end
        end
    end
    s.pass = pass
end

-- Lecture. Passage du ventre : { at, dir (1 devant, -1 derrière), stale, [1] (gauche), [-1] (droite) = { e (m, bord), z,
-- run (m entre ce bord et le premier objet, à PASS_STEP m près ; nil = libre), what } } ; un côté absent n'est pas plus
-- large que la coupe ; nil si pas mesuré
function V.partsPath(vehicle)
    local st = store(vehicle)
    return st ~= nil and st.vs ~= nil and st.vs.pass or nil
end

-- [FP-DEBUT Capteur-recul-vraie-largeur]
-- (24/12, 1.8.0.5, Ventor 4150, champ 56, point 450 : trémie contre un tronc, capteur de recul à 0,45 m puis plus rien :
-- ses rayons vont à 1,90 m de l'axe, l'arrière dépasse de 3,02 m à gauche, le rayon frôlait le bord du tronc) place
-- derrière la machine sur sa largeur mesurée : chaque morceau tourné vers l'arrière (bout de l'arrière, ventre là où il
-- dépasse), depuis sa propre place, à sa hauteur, sur le chemin donné par le braquage du moment. Sans le bras de vidange
-- (il a son capteur)
local function backFaces(prof)
    if prof.back ~= nil then
        return prof.back
    end
    local all, list = {}, {}
    for _, f in ipairs(prof.faces) do
        if f.dir < 0 and f.part ~= "bras" then
            all[#all + 1] = f
        end
    end
    for _, f in ipairs(all) do
        local hidden = false -- un morceau aussi large plus en arrière passe déjà là
        for _, o in ipairs(all) do
            if o.side == f.side and o.l == f.l and o.z < f.z - 0.01 and o.side * o.e >= f.side * f.e - 0.02 then
                hidden = true
                break
            end
        end
        if not hidden then
            list[#list + 1] = f
        end
    end
    table.sort(list, function(a, b)
        if a.z ~= b.z then return a.z < b.z end
        return a.side * 2 + a.l < b.side * 2 + b.l
    end)
    prof.back = list
    return list
end

-- Lecture. Largeur mesurée du bout arrière : m à gauche et à droite de l'axe ; nil si pas mesuré
function V.rearEdges(vehicle)
    local prof = profOf(vehicle)
    local list = prof ~= nil and backFaces(prof) or {}
    if #list == 0 then
        return nil
    end
    local l, r = 0, 0
    for _, f in ipairs(list) do
        if f.z <= list[1].z + V.BACK_END then
            if f.side > 0 then l = max(l, f.e) else r = max(r, -f.e) end
        end
    end
    return l, r
end

-- Lecture. Premier objet fixe derrière la machine, à moins de reach m à reculer : { run (m à reculer avant de toucher),
-- part, side (1 gauche, -1 droite), e (m, bord du morceau), x, z (monde), what, stale } ; faux : rien ; nil : pas mesuré
function V.backRun(vehicle, io, reach)
    local st = store(vehicle)
    local now = g_time or 0
    if st == nil or io == nil or io.tractorPose == nil then
        return nil
    end
    local c = st.back
    if c ~= nil and now - c.t < V.BACK_MS and c.reach == reach then
        return c.hit
    end
    local prof, stale, rec = profOf(vehicle)
    if prof == nil or overlapBox == nil or not alive(rec.node) then
        return nil
    end
    local faces = backFaces(prof)
    if #faces == 0 then
        return nil
    end
    c = { t = now, reach = reach, hit = false, n = c ~= nil and c.n or 0, said = c ~= nil and c.said or nil }
    st.back = c
    local g = passPath(io)
    local nx, _, nz = getWorldTranslation(rec.node)
    local a0, b0 = (nx - g.x) * g.hx + (nz - g.z) * g.hz, (nx - g.x) * g.hz - (nz - g.z) * g.hx
    local yaw = atan2(g.hx, g.hz)
    local r, own = V.near, headOf(vehicle)
    -- machine reculée de d m sur son chemin : objet fixe dans le morceau f, entre xa et xb (m de l'axe), sur ses len
    -- derniers mètres ?
    local function hit(f, xa, xb, d, len)
        local x, z, t = passAt(g, a0 + f.z + len / 2, b0 + (xa + xb) / 2, -d)
        r.own, r.found = own, false
        overlapBox(x, groundY(x, z) + (f.y0 + f.y1) / 2, z, 0, yaw + t, 0, max(0.005, abs(xb - xa) / 2), (f.y1 - f.y0) / 2, max(0.005, len / 2), "onBox", r, fixedMask(), true, true, true, true)
        return r.found
    end
    -- d'abord toute la place d'un coup : le plus souvent il n'y a rien
    local wide, y1, zF, zB, far = 0, 0, nil, nil, 0
    for _, f in ipairs(faces) do
        wide, y1 = max(wide, abs(f.e)), max(y1, f.y1)
        zF, zB = max(zF or f.z, f.z), min(zB or f.z, f.z)
        far = max(far, abs(a0 + f.z))
    end
    wide = wide + 0.2 + reach * (abs(g.u) + abs(g.k) * (far + reach))
    if not hit({ z = zB - reach - 0.5, y0 = -1, y1 = y1 + 1 }, -wide, wide, 0, zF - zB + reach + 1) then
        return c.hit
    end
    local best, bf, bx = reach, nil, nil
    for _, f in ipairs(faces) do
        local d = 0
        while d < best - 0.01 do
            local to = min(best, d + V.BACK_STEP)
            if hit(f, f.i, f.e, to, to - d) then
                local what = whatOf(r)
                local lo, hi = d, to
                while hi - lo > V.PART_PRECISION do
                    local mid = (lo + hi) / 2
                    if hit(f, f.i, f.e, mid, mid - d) then hi = mid else lo = mid end
                end
                -- bord de l'objet du côté de l'axe
                local a, b = f.i, f.e
                while abs(b - a) > V.PART_PRECISION do
                    local mid = (a + b) / 2
                    if hit(f, f.i, mid, hi, hi - d) then b = mid else a = mid end
                end
                best, bf, bx = lo, f, b
                c.hit = { run = best, part = f.part, side = f.side, e = f.e, what = what, stale = stale }
                break
            end
            d = to
        end
    end
    if bf ~= nil then
        local h = c.hit
        h.x, h.z = passAt(g, a0 + bf.z, b0 + bx, -best)
        local level = FieldWorkTaskGame ~= nil and FieldWorkTaskGame.progLevelOf ~= nil and FieldWorkTaskGame.progLevelOf(best, "AR") or floor(best)
        if c.said ~= level and c.n < V.BACK_LOG then
            c.n = c.n + 1
            log("%s : recul : %s (%.2f m de l'axe) à %.2f m de %s en (%.1f, %.1f), courbe %.3f/m%s", driverName(vehicle), partLabel(bf.part, bf.side), abs(bf.e), best, h.what, h.x, h.z, g.k,
                stale and ", largeur d'un autre état" or "")
        end
        c.said = level
    else
        c.said = nil
    end
    return c.hit
end
-- [FP-FIN Capteur-recul-vraie-largeur]

-- les deux parois du passage, à chaque image : orange = libre, rouge à partir de l'objet
local function passDraw(root, pass, io)
    local GM = FieldWorkTaskGame
    local line = DebugUtil ~= nil and DebugUtil.drawDebugLine or drawDebugLine
    if pass == nil or io == nil or line == nil or (g_time or 0) - pass.at > V.PART_WATCH_MS * 3 then
        return
    end
    local g = passPath(io)
    for side = -1, 1, 2 do
        local edge = pass[side]
        if edge ~= nil then
            local px, pz, py
            for i = 0, math.ceil(V.PASS_AHEAD / V.PASS_STEP) do
                local d = i * V.PASS_STEP
                if abs(g.k) * d > V.PASS_TURN then
                    break
                end
                local x, z = passAt(g, pass.a0 + edge.z, pass.b0 + edge.e, pass.dir * d)
                local y = groundY(x, z)
                local r, gr, b = GM.sensorColor("passage", edge.run ~= nil and d > edge.run)
                line(x, y + V.PART_FOOT, z, x, y + V.PART_SPLIT, z, r, gr, b)
                if px ~= nil then
                    line(px, py + V.PART_FOOT, pz, x, y + V.PART_FOOT, z, r, gr, b)
                    line(px, py + V.PART_SPLIT, pz, x, y + V.PART_SPLIT, z, r, gr, b)
                end
                px, py, pz = x, y, z
            end
            if px ~= nil then
                GM.sensorLabel(root, "passage" .. side, px, py + V.PART_SPLIT + 0.3, pz, "Passage du ventre" .. (edge.run ~= nil and string.format(" : %s à %.0f m", edge.what, edge.run) or ""), "passage", edge.run ~= nil)
            end
        end
    end
end
-- [FP-FIN Capteur-passage-ventre]

-- [FP-DEBUT Capteur-parties-dessin]
-- (24/12 : rien à l'écran ne montrait ces capteurs) case « Capteurs FarmPilot » cochée : chaque partie mesurée est dessinée à sa vraie
-- largeur et à sa vraie hauteur, à chaque image ; blanc = libre, rouge = objet à moins de PART_RED m, gris = largeur
-- mesurée dans un autre état (nouvelle mesure en cours). Dessin seulement, rien n'est mesuré ici
local PART_TITLE = { coupe = "Coupe", avant = "Avant", ventre = "Ventre", arriere = "Arrière", bras = "Bras de vidange" }
function V.partDraw(root, io)
    if not debugOn() or DebugUtil == nil or DebugUtil.drawOverlapBox == nil or getWorldRotation == nil then
        return
    end
    local now = g_time or 0
    local st = store(root)
    local seen = st ~= nil and st.vs ~= nil and st.vs.partSeen or {}
    passDraw(root, st ~= nil and st.vs ~= nil and st.vs.pass or nil, io)
    for _, u in ipairs(unitsOf(root, now) or {}) do
        local prof, stale, rec = profOf(u.v)
        if prof ~= nil and alive(rec.node) then
            local rx, ry, rz = getWorldRotation(rec.node)
            for _, p in ipairs(prof.parts) do
                local red = false
                for _, o in pairs(seen) do
                    if o.part == p.name and o.vehicle == u.v and (o.dist or 9) <= V.PART_RED and now - (o.at or -1e9) <= V.PART_WATCH_MS * 2 then
                        red = true
                    end
                end
                -- [FP Capteurs-familles]
                local GM = FieldWorkTaskGame
                local r, g, b = GM.sensorColor(stale and "ancien" or "machine", red)
                local function box(xR, xL, zB, zF)
                    local x, y, z = localToWorld(rec.node, (xL + xR) / 2, prof.g + (p.y0 + p.y1) / 2, (zB + zF) / 2)
                    DebugUtil.drawOverlapBox(x, y, z, rx, ry, rz, abs(xL - xR) / 2, max(0.05, (p.y1 - p.y0) / 2), max(0.05, (zF - zB) / 2), r, g, b)
                end
                local a, c = p.left, p.right
                if a ~= nil and c ~= nil and (abs(a.zF - c.zF) > V.PART_STEP or abs(a.zB - c.zB) > V.PART_STEP) then
                    box(0, p.xL, a.zB, a.zF) -- ventre pas de la même longueur des deux côtés : chaque côté à sa place
                    box(p.xR, 0, c.zB, c.zF)
                else
                    box(p.xR, p.xL, p.zB, p.zF)
                end
                local x, y, z = localToWorld(rec.node, p.name == "bras" and (p.xL + p.xR) / 2 or 0, prof.g + p.y1 + 0.3, (p.zB + p.zF) / 2)
                GM.sensorLabel(u.v, "partie " .. p.name, x, y, z, string.format("%s %.2f m%s", PART_TITLE[p.name] or p.name, abs(p.xL - p.xR), stale and " (mesure en cours)" or ""), stale and "ancien" or "machine", red)
            end
        end
    end
end
-- [FP-FIN Capteur-parties-dessin]

-- machine au champ : objets à moins de PART_WATCH m de chaque partie, une ligne quand un objet arrive, une quand il est
-- passé, une au contact ; à l'arrêt sur un obstacle, ce qui bloque en avant et en recul
function V.partWatch(root, s, now, kmh, task)
    if now - (s.partAt or -1e9) < V.PART_WATCH_MS then
        return
    end
    s.partAt = now
    local near = V.partsNear(root, V.PART_WATCH)
    if near == nil then
        return
    end
    s.partSeen = s.partSeen or {}
    s.partN = s.partN or 0
    local function say(fmt, ...)
        s.partN = s.partN + 1
        if s.partN <= V.PART_LOG then
            log(fmt, ...)
        end
    end
    local function whole(e)
        return e.face == "cote" and "" or (e.face == "avant" and ", juste devant elle" or ", juste derrière elle")
    end
    local function passed(o)
        say("%s : %s a passé %s : au plus près %.2f m, en %.1f s", driverName(root), partLabel(o.part, o.side), tostring(o.what), o.min, (o.at - o.t0) / 1000)
    end
    for _, e in ipairs(near) do
        local k = tostring(nameOf(e.vehicle)) .. e.part .. e.side
        local o = s.partSeen[k]
        if o ~= nil and (o.x - e.x) ^ 2 + (o.z - e.z) ^ 2 > V.PART_OTHER ^ 2 then
            passed(o) -- un autre objet
            o = nil
        end
        if o == nil then
            o = { min = e.dist, t0 = now, side = e.side, part = e.part }
            s.partSeen[k] = o
            say("%s : %s à %.2f m de %s en (%.1f, %.1f)%s%s", driverName(root), partLabel(e.part, e.side), e.dist, e.what, e.x, e.z, whole(e), e.stale and ", largeur d'un autre état" or "")
        end
        o.at, o.min, o.what, o.x, o.z = now, min(o.min, e.dist), e.what, e.x, e.z
        o.dist, o.vehicle = e.dist, e.vehicle -- pour le dessin
        -- machine calée contre l'objet
        if e.dist <= V.PART_TOUCH and kmh < 0.5 then
            o.still = o.still or now
            if not o.touched and now - o.still >= 1000 then
                o.touched = true
                say("%s : %s TOUCHE %s en (%.1f, %.1f)%s ; décalage pour passer : %.2f m à %s", driverName(root), partLabel(e.part, e.side), e.what, e.x, e.z, whole(e),
                    abs(e.need), e.need > 0 and "gauche" or "droite")
            end
        else
            o.still = nil
        end
        -- un objet fixe loin dans la largeur mesurée : cette largeur est fausse
        if e.face == "cote" and e.dist < -V.PART_DOUBT then
            o.deepAt = o.deepAt or now
            if not o.deep and now - o.deepAt >= 1000 then
                o.deep = true
                say("%s : largeur douteuse : %s est à %.2f m à l'intérieur de %s", driverName(root), e.what, -e.dist, partLabel(e.part, e.side))
            end
        else
            o.deepAt = nil
        end
    end
    for k, o in pairs(s.partSeen) do
        if now - o.at >= V.PART_GONE_MS then
            s.partSeen[k] = nil
            passed(o)
        end
    end
    -- arrêt sur un obstacle
    local state = type(task) == "table" and task.state or nil
    if state ~= nil and V.CLEAR_STATES[state] == true then
        s.partStop = s.partStop or now
        if not s.partStopSaid and now - s.partStop >= V.CLEAR_AFTER and now - (s.partStopAt or -1e9) >= V.CLEAR_MIN_MS then
            s.partStopSaid, s.partStopAt = true, now
            say("%s : arrêt (%s), tout droit : en avant %s ; en recul %s", driverName(root), state, sweepText(root, V.PART_SWEEP), sweepText(root, -V.PART_SWEEP))
        end
    else
        s.partStop, s.partStopSaid = nil, nil
    end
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
if GM ~= nil then
    function GM:shape()
        return V.shape(self.vehicle)
    end

    function GM:slip()
        return V.slip(self.vehicle)
    end

    function GM:clearance()
        return V.lastClearance(self.vehicle)
    end

    function GM:parts()
        return V.parts(self.vehicle)
    end

    function GM:partsNear(range)
        return V.partsNear(self.vehicle, range)
    end

    function GM:partsPath()
        return V.partsPath(self.vehicle)
    end

    function GM:partsSweep(ahead, shift)
        return V.partsSweep(self.vehicle, ahead, shift)
    end
end

return V
