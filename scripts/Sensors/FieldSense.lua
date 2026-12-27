-- ============================================================================================================
-- FarmPilot : FieldSense.lua
-- Capteurs du champ, pour toutes les machines qui travaillent un champ. Table globale FPFieldSense. 23/12/2026
--
-- - travail fait : lignes de sondes posées devant l'outil (culture, état, tas au sol, couches du sol), relues une
--   fois l'outil passé ; ce que l'outil change est appris (couches changées, états « à faire » et « fait ») ; par
--   rang : part de la largeur travaillée, déjà faite, manquée ; alerte quand l'outil baissé ne change plus rien ;
-- - bord du travail : sondes serrées autour de chaque bord de l'outil : recouvrement ou manque (cm) contre le
--   passage d'à côté ; GM:workEdge = même mesure à la demande devant l'outil (comme GM:cropEdge, tous les outils) ;
-- - carte des manques : en fin de champ, grille sur tout le champ étalée sur plusieurs images : part restée « à
--   faire », plaques (surface, place) ;
-- - emprise : coins de chaque véhicule de l'ensemble (gabarit réel de FPVehicleSense quand il est mesuré, sinon fiche
--   du jeu), roues et repères des outils contre le bord du champ : marge (m), sorties (durée, dépassement, bordure
--   permise ou non) ;
-- - pente et dévers de la machine, pente du terrain devant ;
-- - culture debout sous les roues de tout l'ensemble : mètres roulés dessus au travail, en manœuvre, en liaison.
-- Rien n'est conduit ici : les autres parties lisent (GM:workDone, GM:workEdge, GM:fieldMargin, GM:slope,
-- GM:wheelsOnCrop, FPFieldSense.missMap, FPFieldSense.stateAt).
--
-- Branché par : enveloppes posées au chargement sur FieldWorkTaskGame:drive et FieldWorkTaskGame:finishTool.
-- Chargé par register.lua après MachineSense.lua.
-- ============================================================================================================

FPFieldSense = {}
local S = FPFieldSense
local GM = FieldWorkTaskGame
if GM == nil then
    return S
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
S.ON = true
S.MS = 100              -- ms entre deux regards
S.JUMP = 15             -- m : déplacement entre deux regards compté comme un saut (remise en place), pas comme du roulé
-- travail fait, bord du travail
S.WORK_STEP = 5.0       -- m roulés entre deux lignes de sondes
S.WORK_TICK = 0.5       -- m roulés entre deux regards sur les lignes posées
S.WORK_AHEAD = 1.5      -- m devant l'outil le plus en avant : la ligne est posée sur du sol pas encore travaillé
S.WORK_BEHIND = 2.0     -- m derrière l'outil le plus en arrière : relecture
S.WORK_N = 9            -- sondes réparties sur la largeur de travail
S.WORK_IN = 0.15        -- m gardés depuis chaque bord pour dire « sous l'outil »
S.WORK_STRAIGHT = 0.2   -- braquage demandé (part) au-delà duquel aucune ligne n'est posée
S.WORK_MAX = 12         -- lignes en attente au plus
S.WORK_KEEP = 40        -- m roulés : ligne jamais relue oubliée
S.EDGE_HALF = 0.6       -- m sondés de chaque côté d'un bord de l'outil
S.EDGE_STEP = 0.1       -- m entre deux sondes de bord
S.EDGE_EXTRA = 1.5      -- m sondés au-delà de chaque bord (mesure à la demande)
S.LEARN_MIN = 5         -- sondes sous l'outil au moins pour apprendre d'une ligne
S.LEARN_PART = 0.6      -- part des sondes sous l'outil qui doivent avoir changé
S.LEARN_CH = 0.5        -- part des sondes changées où une couche doit avoir changé pour être retenue
S.LEARN_MAX = 64        -- états gardés par liste
S.CH_MAX = 16           -- couches du sol lues au plus
S.HEAP_LOW = 0.03       -- m : tas au sol compté « un peu »
S.HEAP_HIGH = 0.15      -- m : tas au sol compté « andain »
S.BAD_LINES = 3         -- lignes de suite sans travail fait avant l'alerte
S.BLIND_M = 40          -- m de lignes relues sans rien apprendre avant de dire « non mesurable »
-- carte des manques
S.MISS_MAX = 4000       -- points de grille au plus
S.MISS_STEP = 1.0       -- m : pas de grille le plus fin
S.MISS_EDGE = 1.0       -- m gardés depuis le bord du champ (le bord de la culture ne suit pas le contour au mètre)
S.MISS_FRAME = 120      -- points lus par image
S.MISS_MIN = 3          -- points au moins pour une plaque
S.MISS_KEEP = 5         -- plaques gardées (les plus grandes)
-- emprise contre le bord du champ
S.BOUND_MS = 250        -- ms entre deux lectures
S.BOUND_NEAR = 45       -- m : morceaux du bord gardés autour de la machine
S.BOUND_MOVE = 10       -- m roulés avant de refaire cette liste
S.BOUND_MIN = 0.10      -- m dehors pour compter une sortie
S.BOUND_IN = 0.03       -- m dehors au plus pour compter le retour
S.BOUND_BACK = 2        -- lectures de suite dans le champ pour compter le retour
S.BOUND_LOG = 200       -- sorties écrites au journal par tâche (les suivantes sont seulement comptées)
S.BOUND_REAL = true     -- coins pris sur le gabarit réel mesuré (FPVehicleSense.boxOf), jamais plus petit que la fiche
S.BOUND_WHEELS = true   -- les roues comptent aussi (roues plus larges que la caisse)
S.UNITS_MS = 5000       -- ms : liste des véhicules de l'ensemble relue
-- pente et dévers
S.SLOPE_MS = 500        -- ms entre deux lectures
S.SLOPE_MIX = 0.5       -- part de la nouvelle lecture dans la valeur lissée
S.SLOPE_STEP = 5        -- degrés par niveau
S.SLOPE_LEVELS = 4      -- niveaux au plus (20 degrés et plus)
S.SLOPE_HYST = 1        -- degrés sous le seuil pour redescendre d'un niveau
S.SLOPE_AHEAD = 6       -- m : pente du terrain lue devant
-- culture sous les roues
S.WHEEL_STEP = 0.5      -- m roulés entre deux lectures
S.WHEEL_MIN = 1.0       -- m sur la culture pour écrire un passage
S.WHEEL_GAP = 2.0       -- m sans culture pour finir un passage

local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min

local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a = pcall(f, ...)
    if ok then
        return a
    end
    return nil
end

-- ligne de mesure : journal du plan, 2e étiquette « Capteur » (section « capteurs » des logs de test)
local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log("[Capteur] " .. fmt, ...)
    end
end

-- mesures gardées sur le véhicule (même table que FPMachineSense)
local function store(v)
    if type(v) ~= "table" then
        return nil
    end
    if v.fpSense == nil then
        v.fpSense = {}
    end
    return v.fpSense
end

local function alive(node)
    return node ~= nil and (entityExists == nil or entityExists(node))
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

local function fieldOf(io)
    local o = io.opts
    local f = type(o) == "table" and (o.field or (type(o.plan) == "table" and o.plan.boundary)) or nil
    f = f or io.boundary
    if type(f) == "table" and #f >= 3 then
        return f
    end
    return nil
end

local function isHarvest(io)
    local p = type(io.opts) == "table" and io.opts.profile or nil
    return type(p) == "table" and p.kind == "recolte"
end

local function cropAt(x, z)
    local B = FPPlanBorder
    if B == nil or B.hasCrop == nil then
        return nil
    end
    local ok, c = pcall(B.hasCrop, x, z)
    if ok then
        return c == true
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- État du sol en un point
-- ------------------------------------------------------------------------------------------------------------
S.VALUE_NAMES = { "culture", "état de la culture", "tas au sol" }

-- couches du sol lisibles : celles qui sont sur la même carte que GROUND_TYPE (sauf l'angle des sillons) : { name, slot,
-- first, mask }. Les autres couches nommées par le jeu (niveaux de chaux, d'engrais, de labour, de roulage, de chaume,
-- type de champ) sont des cartes d'un autre genre : getDensityAtWorldPos et getDensityMapSize y écrivent une erreur dans
-- le journal du jeu à chaque appel, même sous pcall. Leur carte n'est jamais lue.
local function buildChannels(system)
    if FieldDensityMap.GROUND_TYPE == nil then
        return {}, {}
    end
    local okG, ground = pcall(system.getDensityMapData, system, FieldDensityMap.GROUND_TYPE)
    if not okG or ground == nil or ground == 0 then
        return {}, {}
    end
    local names = {}
    for k, v in pairs(FieldDensityMap) do
        if type(k) == "string" and type(v) == "number" and not string.find(k, "ANGLE", 1, true) then
            names[#names + 1] = k
        end
    end
    table.sort(names)
    local list = {}
    for _, k in ipairs(names) do
        local ok, mapId, first, num = pcall(system.getDensityMapData, system, FieldDensityMap[k])
        if ok and mapId == ground and type(first) == "number" and type(num) == "number" and num > 0 and #list < S.CH_MAX then
            list[#list + 1] = { name = k, slot = 1, first = first, mask = 2 ^ num - 1 }
        end
    end
    return list, { ground }
end

-- maille de la carte du sol (m par case) : la précision des bords ne peut pas être meilleure ; nil si illisible
local function cellSize(ids)
    local size = g_currentMission ~= nil and tonumber(g_currentMission.terrainSize) or nil
    if size == nil or ids[1] == nil or getDensityMapSize == nil then
        return nil
    end
    local ok, w = pcall(getDensityMapSize, ids[1])
    if ok and type(w) == "number" and w > 0 then
        return size / w
    end
    return nil
end

local function channels()
    local mission = g_currentMission
    local system = mission ~= nil and mission.fieldGroundSystem or nil
    if system == nil or system.getDensityMapData == nil or FieldDensityMap == nil or getDensityAtWorldPos == nil or bitAND == nil
        or bitShiftRight == nil then
        return nil
    end
    if S.chSystem ~= system then
        local ok, list, ids = pcall(buildChannels, system)
        S.chSystem = system
        S.ch, S.chMaps = ok and list or {}, ok and ids or {}
        S.cell = cellSize(S.chMaps)
    end
    return S.ch
end

-- nom d'une valeur de l'état (journal)
function S.valueName(i)
    if i <= 3 then
        return S.VALUE_NAMES[i]
    end
    local c = S.ch ~= nil and S.ch[i - 3] or nil
    return c ~= nil and c.name or ("couche " .. tostring(i - 3))
end

-- état du sol en (x, z) : liste { culture, état de la culture, tas au sol (0, 1, 2), couche 1, couche 2... }
function S.read(x, z)
    local v = { 0, 0, 0 }
    if FSDensityMapUtil ~= nil and FSDensityMapUtil.getFruitTypeIndexAtWorldPos ~= nil then
        local ok, fruit, state = pcall(FSDensityMapUtil.getFruitTypeIndexAtWorldPos, x, z)
        if ok then
            v[1], v[2] = tonumber(fruit) or 0, tonumber(state) or 0
        end
    end
    local y = groundY(x, z)
    if DensityMapHeightUtil ~= nil and DensityMapHeightUtil.getHeightAtWorldPos ~= nil then
        local ok, h = pcall(DensityMapHeightUtil.getHeightAtWorldPos, x, y, z)
        if ok and type(h) == "number" then
            local up = h - y
            v[3] = (up > S.HEAP_HIGH and 2) or (up > S.HEAP_LOW and 1) or 0
        end
    end
    local ch = channels()
    if ch ~= nil and #ch > 0 then
        local bits = {}
        for slot, id in ipairs(S.chMaps) do
            local ok, b = pcall(getDensityAtWorldPos, id, x, y, z)
            b = ok and tonumber(b) or nil
            if b == nil then
                -- carte illisible : une seule erreur possible, plus aucune lecture ensuite
                S.ch, S.chMaps = {}, {}
                print("[FP-Capteur] couches du sol illisibles : plus lues, seules la culture et son état comptent")
                return v
            end
            bits[slot] = b
        end
        for i, c in ipairs(ch) do
            v[3 + i] = bitAND(bitShiftRight(bits[c.slot] or 0, c.first), c.mask)
        end
    end
    return v
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldSense = fpp -- [morceau]
fpp.S, fpp.GM, fpp.safe, fpp.log, fpp.store, fpp.alive = S, GM, safe, log, store, alive -- [morceau]
fpp.groundY, fpp.fieldOf, fpp.isHarvest, fpp.cropAt = groundY, fieldOf, isHarvest, cropAt -- [morceau]
source(Utils.getFilename("scripts/Sensors/FieldSenseWork.lua", g_currentModDirectory)) -- travail fait, bords et restes de culture -- [morceau]
source(Utils.getFilename("scripts/Sensors/FieldSenseBounds.lua", g_currentModDirectory)) -- bord du champ, pente et roues sur la culture -- [morceau]
source(Utils.getFilename("scripts/Sensors/FieldSenseTick.lua", g_currentModDirectory)) -- mise à jour régulière et fin du travail -- [morceau]
return S
