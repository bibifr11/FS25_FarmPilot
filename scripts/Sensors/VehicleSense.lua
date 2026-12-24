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
--   (FPFieldSense.wheelCount).
-- Rien n'est conduit ici : les autres parties lisent (shape, boxOf, slip, headroom, entryPassage, lastClearance,
-- clearanceStart ; GM:shape, GM:slip, GM:clearance).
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
        self.found = true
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
                local sig = stateSig(u.v)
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
                if ok or now - rec.nextAt >= V.SHAPE_BENT_MS then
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
        print(string.format("[FP-Capteur] capteurs de l'ensemble : %s coupé pour ce véhicule (%s)", name, tostring(err)))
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
    guard(s, "gabarit", V.shapeTick, vehicle, s, now)
    guard(s, "patinage", V.slipTick, vehicle, s, now, ds)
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
end

return V
