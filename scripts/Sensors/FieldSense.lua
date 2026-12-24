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
S.log = log

local function nameOf(v)
    return tostring(type(v) == "table" and v.getName ~= nil and safe(v.getName, v) or "?")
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

local function rootOf(o)
    return o ~= nil and (o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node)) or nil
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

-- tâche de champ qui conduit avec cet objet, ou nil
local function taskOf(io)
    local v = io.vehicle
    local tm = type(v) == "table" and type(v.ad) == "table" and v.ad.taskModule or nil
    if type(tm) ~= "table" or tm.getActiveTask == nil then
        return nil
    end
    local t = safe(tm.getActiveTask, tm)
    if type(t) == "table" and t.io == io and t.inManeuver ~= nil then
        return t
    end
    return nil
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

-- véhicules de l'ensemble (tracteur, outils, remorques) : nœud, boîte (fiche du véhicule), roues ; liste gardée
-- UNITS_MS sur le véhicule
local function unitsOf(vehicle, now)
    local st = store(vehicle)
    if st == nil then
        return nil
    end
    if st.units ~= nil and now - (st.unitsAt or -1e9) < S.UNITS_MS then
        return st.units
    end
    local root = vehicle.getRootVehicle ~= nil and safe(vehicle.getRootVehicle, vehicle) or vehicle
    if type(root) ~= "table" then
        root = vehicle
    end
    local list = { root }
    if root.getChildVehicles ~= nil then
        local kids = safe(root.getChildVehicles, root)
        if type(kids) == "table" then
            for _, k in ipairs(kids) do
                if k ~= root then
                    list[#list + 1] = k
                end
            end
        end
    end
    local units = {}
    for _, v in ipairs(list) do
        local node = rootOf(v)
        if node ~= nil then
            local sz = type(v.size) == "table" and v.size or {}
            local wd, ln = tonumber(sz.width) or 3, tonumber(sz.length) or 5
            local u = { v = v, node = node, name = nameOf(v), wheels = {},
                box = { cx = tonumber(sz.widthOffset) or 0, cz = tonumber(sz.lengthOffset) or 0, hw = wd / 2, hl = ln / 2 } }
            local spec = v.spec_wheels
            if type(spec) == "table" and type(spec.wheels) == "table" then
                for _, wl in ipairs(spec.wheels) do
                    local ph = wl.physics
                    if wl.node ~= nil and type(ph) == "table" and ph.positionZ ~= nil then
                        u.wheels[#u.wheels + 1] = { node = wl.node, x = ph.positionX or 0, y = ph.positionY or 0, z = ph.positionZ }
                    end
                end
            end
            units[#units + 1] = u
        end
    end
    st.units, st.unitsAt = units, now
    return units
end
S.unitsOf = unitsOf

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

-- valeurs qui diffèrent entre deux états : liste d'indices, ou nil
local function differs(a, b)
    local d
    for i = 1, max(#a, #b) do
        if a[i] ~= b[i] then
            d = d or {}
            d[#d + 1] = i
        end
    end
    return d
end

-- ------------------------------------------------------------------------------------------------------------
-- Travail fait et bord du travail
-- ------------------------------------------------------------------------------------------------------------
local function newSide()
    return { n = 0, nOver = 0, sumOver = 0, maxOver = 0, nGap = 0, maxGap = 0, nFree = 0 }
end

local function newAgg()
    return { lines = 0, n = 0, done = 0, already = 0, miss = 0, unk = 0, g = newSide(), d = newSide() }
end

local function newWork()
    return { pend = {}, rel = {}, nRel = 0, todo = {}, done = {}, nTodo = 0, nDone = 0, row = newAgg(), job = newAgg(), acc = 0, tickAcc = 0,
        bad = 0, blind = 0, cropLines = 0 }
end

local function workOf(io)
    local w = io.fsWork
    if w == nil then
        w = newWork()
        io.fsWork = w
    end
    return w
end

-- état réduit aux couches que l'outil change (texte)
local function reduce(rel, v)
    local t = {}
    for i = 1, #v do
        if rel[i] then
            t[#t + 1] = tostring(v[i])
        end
    end
    return table.concat(t, ":")
end

local function relChanged(rel, a, b)
    for i = 1, max(#a, #b) do
        if rel[i] and a[i] ~= b[i] then
            return true
        end
    end
    return false
end

local function learn(w, key, k)
    local set = w[key]
    if set[k] == nil then
        local nKey = key == "todo" and "nTodo" or "nDone"
        if w[nKey] >= S.LEARN_MAX then
            return
        end
        w[nKey] = w[nKey] + 1
        set[k] = 0
    end
    set[k] = set[k] + 1
end

-- « T » à faire, « D » fait, « U » inconnu, d'après les états appris
local function classOf(w, v)
    if w.nRel == 0 then
        return "U"
    end
    local k = reduce(w.rel, v)
    local d, t = w.done[k], w.todo[k]
    if d ~= nil and t == nil then
        return "D"
    end
    if t ~= nil and d == nil then
        return "T"
    end
    return "U"
end

-- place des outils le long du cap, depuis le point de l'outil : le plus en avant, le plus en arrière (m)
local function extent(io, x, z, ux, uz)
    local sMax, sMin
    local function take(n)
        if n ~= nil and alive(n) then
            local px, _, pz = getWorldTranslation(n)
            local s = (px - x) * ux + (pz - z) * uz
            sMax = (sMax == nil or s > sMax) and s or sMax
            sMin = (sMin == nil or s < sMin) and s or sMin
        end
    end
    for _, t in ipairs(type(io.tools) == "table" and io.tools or {}) do
        if type(t) == "table" and t.getAIMarkers ~= nil then
            local ok, l, r, b = pcall(t.getAIMarkers, t)
            if ok then
                take(l)
                take(r)
                take(b)
            end
        end
    end
    if sMax == nil then
        local len = type(io.geo) == "table" and tonumber(io.geo.toolLen) or 2
        return 0.5, -len - 0.5
    end
    return sMax, sMin
end

local function layLine(io, w, x, z, ux, uz, half, harvest)
    local sMax, sMin = extent(io, x, z, ux, uz)
    local a = sMax + S.WORK_AHEAD
    local cx, cz = x + ux * a, z + uz * a
    local lx, lz = uz, -ux
    local probes = {}
    local function add(s, side)
        local px, pz = cx + lx * s, cz + lz * s
        local q = { x = px, z = pz, side = side, b = S.read(px, pz) }
        if harvest then
            q.cb = cropAt(px, pz)
        end
        probes[#probes + 1] = q
    end
    local n = S.WORK_N
    for i = 1, n do
        add(-half + (i - 0.5) * 2 * half / n, "c")
    end
    local k = floor(S.EDGE_HALF / S.EDGE_STEP + 0.5)
    for i = -k, k do
        add(half + i * S.EDGE_STEP, "g")
        add(-half - i * S.EDGE_STEP, "d")
    end
    w.pend[#w.pend + 1] = { cx = cx, cz = cz, probes = probes, mid = (sMax + sMin) / 2, rear = sMin, trav = 0 }
end

-- bord du travail d'un côté de l'outil, d'après les sondes serrées lues AVANT le passage : « recouvrement » (cm
-- de l'outil sur du déjà fait), « manque » (cm restés à faire entre l'outil et le déjà fait, relus APRÈS), « libre »
-- (rien de fait de ce côté), ou nil (illisible)
local function sideEdge(w, probes, side, half, cropLine)
    local list = {}
    for _, q in ipairs(probes) do
        if q.side == side and q.o ~= nil then
            local e = side == "g" and (q.o - half) or (-q.o - half)
            local c
            if cropLine then
                c = (q.cb == true and "T") or (q.cb == false and "D") or "U"
            else
                c = classOf(w, q.b)
            end
            list[#list + 1] = { e = e, c = c, q = q }
        end
    end
    if #list < 5 then
        return nil
    end
    table.sort(list, function(a, b) return a.e > b.e end) -- du dehors vers le dedans
    if list[1].c == "T" and list[2].c == "T" then
        return { kind = "libre", cm = 0 }
    end
    if list[1].c ~= "D" then
        return nil
    end
    local edge
    for i = 2, #list do
        if list[i].c == "T" then
            edge = (list[i - 1].e + list[i].e) / 2
            break
        elseif list[i].c ~= "D" then
            return nil
        end
    end
    if edge == nil then
        -- fait sur toute la fenêtre : recouvrement d'au moins la fenêtre
        return { kind = "recouvrement", cm = floor(-list[#list].e * 100 + 0.5), more = true }
    end
    if edge <= 0 then
        return { kind = "recouvrement", cm = floor(-edge * 100 + 0.5) }
    end
    -- bord du déjà fait en dehors de l'outil : bande restée à faire, comptée sur les sondes relues inchangées
    local left = 0
    for _, it in ipairs(list) do
        if it.e > 0 and it.e < edge then
            local q = it.q
            local same
            if cropLine then
                same = q.ca == true
            else
                same = q.a ~= nil and not relChanged(w.rel, q.b, q.a)
            end
            if same then
                left = left + 1
            end
        end
    end
    return { kind = "manque", cm = floor(left * S.EDGE_STEP * 100 + 0.5) }
end

local function addSide(a, e)
    if e == nil then
        return
    end
    a.n = a.n + 1
    if e.kind == "recouvrement" then
        a.nOver, a.sumOver, a.maxOver = a.nOver + 1, a.sumOver + e.cm, max(a.maxOver, e.cm)
    elseif e.kind == "manque" then
        if e.cm > 0 then
            a.nGap, a.maxGap = a.nGap + 1, max(a.maxGap, e.cm)
        else
            a.nOver = a.nOver + 1
        end
    else
        a.nFree = a.nFree + 1
    end
end

local function sideText(a)
    if a.n == 0 then
        return "pas de mesure"
    end
    local t = {}
    if a.nOver > 0 then
        t[#t + 1] = string.format("recouvrement moyen %d cm, au plus %d (%d mesures)", floor(a.sumOver / a.nOver + 0.5), a.maxOver, a.nOver)
    end
    if a.nGap > 0 then
        t[#t + 1] = string.format("manque au plus %d cm (%d fois)", a.maxGap, a.nGap)
    end
    if #t == 0 then
        return "rien de fait de ce côté"
    end
    return table.concat(t, ", ")
end

local function pct(a, n)
    return n > 0 and floor(a * 100 / n + 0.5) or 0
end

local function aggText(a)
    return string.format("%d lignes de sondes : travail fait %d %%, déjà fait %d %%, manque %d %%, non classé %d %% ; bord gauche : %s ; bord droit : %s",
        a.lines, pct(a.done, a.n), pct(a.already, a.n), pct(a.miss, a.n), pct(a.unk, a.n), sideText(a.g), sideText(a.d))
end

-- ligne relue : apprentissage, comptes du rang et du champ, bords, alerte
local function closeLine(io, w, p, half, harvest)
    local cropLine = false
    for _, q in ipairs(p.probes) do
        q.a = S.read(q.x, q.z)
        if harvest then
            q.ca = cropAt(q.x, q.z)
            cropLine = cropLine or q.cb == true
        end
        q.under = q.o ~= nil and abs(q.o) <= half - S.WORK_IN
        q.diff = differs(q.b, q.a)
    end
    -- apprentissage : ligne où la plupart des sondes sous l'outil ont changé
    local nU, nC, per = 0, 0, {}
    for _, q in ipairs(p.probes) do
        if q.under then
            nU = nU + 1
            if q.diff ~= nil then
                nC = nC + 1
                for _, i in ipairs(q.diff) do
                    per[i] = (per[i] or 0) + 1
                end
            end
        end
    end
    if nU >= S.LEARN_MIN and nC >= nU * S.LEARN_PART then
        local grew = {}
        for i, c in pairs(per) do
            if c >= nC * S.LEARN_CH and not w.rel[i] then
                w.rel[i] = true
                w.nRel = w.nRel + 1
                grew[#grew + 1] = i
            end
        end
        if #grew > 0 then
            table.sort(grew)
            local names = {}
            for _, i in ipairs(grew) do
                names[#names + 1] = S.valueName(i)
            end
            w.todo, w.done, w.nTodo, w.nDone = {}, {}, 0, 0
            log("%s : travail fait : l'outil change %s (appris sur %d sondes sur %d)%s", io:name(), table.concat(names, ", "), nC, nU,
                S.cell ~= nil and string.format(" ; maille de la carte du sol %.2f m", S.cell) or "")
        end
        for _, q in ipairs(p.probes) do
            if q.under and relChanged(w.rel, q.b, q.a) then
                learn(w, "todo", reduce(w.rel, q.b))
                learn(w, "done", reduce(w.rel, q.a))
            end
        end
    end
    if cropLine then
        w.cropLines = w.cropLines + 1
    end
    if not cropLine and w.nRel == 0 then
        -- rien d'appris : pas de compte ; une ligne au journal quand cela dure
        w.blind = w.blind + S.WORK_STEP
        if w.blind >= S.BLIND_M and not w.blindLogged then
            w.blindLogged = true
            log("%s : travail fait : l'outil ne change rien de ce que le capteur lit (culture, état, tas au sol, %d couches du sol) sur %d m : pas de mesure pour cet outil",
                io:name(), S.ch ~= nil and #S.ch or 0, floor(w.blind))
        end
        return
    end
    local st = { n = 0, done = 0, already = 0, miss = 0, unk = 0 }
    for _, q in ipairs(p.probes) do
        if q.under then
            local c
            if cropLine and q.cb ~= nil then
                c = (not q.cb and "already") or (q.ca == true and "miss") or "done"
            elseif w.nRel > 0 and relChanged(w.rel, q.b, q.a) then
                c = "done"
            else
                local k = classOf(w, q.b)
                c = (k == "D" and "already") or (k == "T" and "miss") or "unk"
            end
            st.n = st.n + 1
            st[c] = st[c] + 1
        end
    end
    st.left = sideEdge(w, p.probes, "g", half, cropLine)
    st.right = sideEdge(w, p.probes, "d", half, cropLine)
    st.at = g_time or 0
    io.fsWorkLast = st
    if GM.sensorDebug ~= nil and GM.sensorDebug() then
        local function side(e)
            return e == nil and "pas de mesure" or (e.kind == "libre" and "rien de fait" or string.format("%s %d cm", e.kind, e.cm))
        end
        print(string.format("[FP-Capteur] %s : ligne de sondes : %d sous l'outil, %d faites, %d déjà faites, %d manquées, %d non classées ; bord gauche : %s ; bord droit : %s",
            io:name(), st.n, st.done, st.already, st.miss, st.unk, side(st.left), side(st.right)))
    end
    for _, a in ipairs({ w.row, w.job }) do
        a.lines = a.lines + 1
        a.n, a.done, a.already, a.miss, a.unk = a.n + st.n, a.done + st.done, a.already + st.already, a.miss + st.miss, a.unk + st.unk
        addSide(a.g, st.left)
        addSide(a.d, st.right)
    end
    -- alerte : outil baissé, sol resté « à faire »
    if st.n >= S.LEARN_MIN and st.done == 0 and st.miss >= st.n * S.LEARN_PART then
        w.bad = w.bad + 1
        if w.bad == S.BAD_LINES then
            w.badLogged = true
            log("%s : travail fait : outil baissé mais le travail ne se fait pas (%d sondes sur %d restées à faire, %d lignes de suite, %.0f m)",
                io:name(), st.miss, st.n, w.bad, w.bad * S.WORK_STEP)
        end
    elseif st.done > 0 then
        if w.badLogged then
            log("%s : travail fait : le travail reprend après %d lignes sans travail", io:name(), w.bad)
        end
        w.bad, w.badLogged = 0, false
    end
end

-- lignes en attente : passage de l'outil (place de chaque sonde sous l'outil), relecture derrière lui
local function passLines(io, w, x, z, ux, uz, half, harvest, moved)
    local lx, lz = uz, -ux
    local i = 1
    while i <= #w.pend do
        local p = w.pend[i]
        local d = (p.cx - x) * ux + (p.cz - z) * uz
        p.trav = p.trav + moved
        if not p.crossed and d <= p.mid then
            p.crossed = true
            for _, q in ipairs(p.probes) do
                q.o = (q.x - x) * lx + (q.z - z) * lz
            end
        end
        if p.crossed and d <= p.rear - S.WORK_BEHIND then
            table.remove(w.pend, i)
            closeLine(io, w, p, half, harvest)
        elseif p.trav > S.WORK_KEEP then
            table.remove(w.pend, i)
        else
            i = i + 1
        end
    end
end

-- l'outil ne travaille plus (levé, manœuvre, recul) : les lignes déjà derrière lui sont relues, les autres oubliées
local function dropLines(io, w, half, harvest)
    local x, z, ux, uz = io:toolPose()
    local pend = w.pend
    w.pend = {}
    if x == nil then
        return
    end
    for _, p in ipairs(pend) do
        local d = (p.cx - x) * ux + (p.cz - z) * uz
        if p.crossed and d <= p.rear - 0.3 then
            closeLine(io, w, p, half, harvest)
        end
    end
end

local function rowLine(io, w, st)
    local a = w.row
    if a.lines > 0 then
        log("%s : rang %s : %s", io:name(), tostring(type(st) == "table" and st.row or "?"), aggText(a))
    end
    w.row = newAgg()
end

function S.workTick(io, f, task, ds, frac, forward, man, low)
    local w = workOf(io)
    if task ~= nil and task.lastRow ~= w.rowRef then
        rowLine(io, w, task.lastRow)
        w.rowRef = task.lastRow
    end
    local half = type(io.geo) == "table" and tonumber(io.geo.width) ~= nil and io.geo.width / 2 or nil
    if half == nil or half < 0.3 then
        return
    end
    local harvest = isHarvest(io)
    if not (low and not man and forward == true) then
        if #w.pend > 0 then
            dropLines(io, w, half, harvest)
        end
        w.acc, w.tickAcc, w.tx = 0, 0, nil
        return
    end
    local x, z, ux, uz = io:toolPose()
    if x == nil or ux == nil then
        return
    end
    local moved = w.tx ~= nil and sqrt((x - w.tx) ^ 2 + (z - w.tz) ^ 2) or 0
    if moved > S.JUMP then
        moved, w.pend = 0, {}
    end
    w.tx, w.tz = x, z
    w.acc, w.tickAcc = w.acc + moved, w.tickAcc + moved
    if w.tickAcc >= S.WORK_TICK then
        passLines(io, w, x, z, ux, uz, half, harvest, w.tickAcc)
        w.tickAcc = 0
    end
    if w.acc >= S.WORK_STEP and abs(frac or 0) <= S.WORK_STRAIGHT and #w.pend < S.WORK_MAX then
        w.acc = 0
        layLine(io, w, x, z, ux, uz, half, harvest)
    end
end

-- Lecture. Dernière ligne relue : { n (sondes sous l'outil), done, already, miss, unk, left, right (bords : kind
-- « recouvrement », « manque » ou « libre », cm), at }, puis comptes du rang en cours et du champ (mêmes noms + lines)
function GM:workDone()
    local w = self.fsWork
    if w == nil then
        return nil
    end
    return self.fsWorkLast, w.row, w.job
end

-- état du sol en (x, z) pour l'outil de cette machine : « fait », « à faire » ou « inconnu »
function S.stateAt(io, x, z)
    if isHarvest(io) and cropAt(x, z) == true then
        return "à faire"
    end
    local w = io.fsWork
    if w == nil or w.nRel == 0 then
        return "inconnu"
    end
    local c = classOf(w, S.read(x, z))
    return (c == "T" and "à faire") or (c == "D" and "fait") or "inconnu"
end

-- bord du travail devant l'outil, à la demande, pour tous les outils : mêmes entrées et même réponse que GM:cropEdge
-- ((x, z) milieu de l'outil, (hx, hz) cap, half demi-largeur de travail, ahead m devant). Récolte d'une culture
-- debout : GM:cropEdge. Autres outils : états appris pendant le travail ; nil tant que rien n'est appris
function GM:workEdge(x, z, hx, hz, half, ahead)
    if half == nil then
        return nil
    end
    local w = self.fsWork
    if isHarvest(self) and self.cropEdge ~= nil then
        local r = self:cropEdge(x, z, hx, hz, half, ahead)
        if r ~= nil and (r.ok or r.cover > 0 or w == nil or w.nRel == 0) then
            return r
        end
    end
    if w == nil or w.nRel == 0 then
        return nil
    end
    local cx, cz = x + hx * (ahead or 2), z + hz * (ahead or 2)
    local lx, lz = hz, -hx
    local step = S.EDGE_STEP
    local from, to = -half - S.EDGE_EXTRA, half + S.EDGE_EXTRA
    local prev, edges, nIn, nTodo, known = nil, {}, 0, 0, 0
    local s = from
    while s <= to + 1e-6 do
        local c = classOf(w, S.read(cx + lx * s, cz + lz * s))
        local todo = prev
        if c ~= "U" then
            todo = c == "T"
            known = known + 1
        end
        if s >= -half and s <= half then
            nIn = nIn + 1
            if todo then
                nTodo = nTodo + 1
            end
        end
        if prev ~= nil and todo ~= nil and todo ~= prev then
            edges[#edges + 1] = { s = s - step / 2, into = todo and "gauche" or "droite" }
        end
        prev = todo
        s = s + step
    end
    if known == 0 then
        return nil
    end
    local shift, best = nil, nil
    for _, e in ipairs(edges) do
        local target = e.into == "gauche" and -half or half
        local d = e.s - target
        if best == nil or abs(d) < best then
            best, shift = abs(d), d
        end
    end
    return { ok = shift ~= nil, cover = nIn > 0 and nTodo / nIn or 0, edges = edges, shift = shift }
end

-- ------------------------------------------------------------------------------------------------------------
-- Carte des manques en fin de champ
-- ------------------------------------------------------------------------------------------------------------
-- croisements des contours avec la ligne z (triés) : dedans = nombre impair à gauche du point
local function crossings(polys, z)
    local xs = {}
    for _, poly in ipairs(polys) do
        local n = #poly
        local j = n
        for i = 1, n do
            local a, b = poly[i], poly[j]
            if (a.z > z) ~= (b.z > z) then
                xs[#xs + 1] = a.x + (z - a.z) * (b.x - a.x) / (b.z - a.z)
            end
            j = i
        end
    end
    table.sort(xs)
    return xs
end

local function inXs(xs, x, e)
    local c = false
    for i = 1, #xs do
        if abs(xs[i] - x) < e then
            return false
        end
        if xs[i] < x then
            c = not c
        else
            break
        end
    end
    return c
end

-- plaques de points voisins restés à faire : { n, x, z (milieu), area }, les plus grandes d'abord
local function patches(job)
    local cells, list = job.todo, {}
    local seen = {}
    for key, c in pairs(cells) do
        if not seen[key] then
            local stack, n, sx, sz = { c }, 0, 0, 0
            seen[key] = true
            while #stack > 0 do
                local cur = table.remove(stack)
                n, sx, sz = n + 1, sx + cur.x, sz + cur.z
                for _, o in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
                    local k2 = (cur.ix + o[1]) .. ":" .. (cur.iz + o[2])
                    if cells[k2] ~= nil and not seen[k2] then
                        seen[k2] = true
                        stack[#stack + 1] = cells[k2]
                    end
                end
            end
            if n >= S.MISS_MIN then
                list[#list + 1] = { n = n, x = sx / n, z = sz / n, area = n * job.step * job.step }
            end
        end
    end
    table.sort(list, function(a, b)
        if a.n ~= b.n then
            return a.n > b.n
        end
        return a.x < b.x
    end)
    return list
end

local function missFinish(job)
    job.finished = true
    local list = patches(job)
    local inPatch = 0
    for _, p in ipairs(list) do
        inPatch = inPatch + p.n
    end
    local keep = {}
    for i = 1, min(#list, S.MISS_KEEP) do
        keep[i] = list[i]
    end
    local res = { at = g_time or 0, step = job.step, cells = job.n, todo = job.nTodo, unknown = job.nUnk,
        todoPct = job.n > 0 and job.nTodo * 100 / job.n or 0, unknownPct = job.n > 0 and job.nUnk * 100 / job.n or 0,
        patches = keep, patchCount = #list, patchArea = inPatch * job.step * job.step }
    local st = store(job.vehicle)
    if st ~= nil then
        st.miss = res
    end
    local t = {}
    for i = 1, min(#keep, 3) do
        t[i] = string.format("%.0f m² vers (%.0f, %.0f)", keep[i].area, keep[i].x, keep[i].z)
    end
    log("%s : fin de champ : %d points lus (un tous les %.1f m), resté à faire %.1f %%, non classé %.1f %%, %d plaque(s) de %d points ou plus%s",
        job.name, job.n, job.step, res.todoPct, res.unknownPct, #list, S.MISS_MIN, #t > 0 and (" : " .. table.concat(t, ", ")) or "")
    if job.onDone ~= nil then
        pcall(job.onDone, res)
    end
    return res
end

-- lit au plus « budget » points de la grille ; true quand la grille est finie
local function missStep(job, budget)
    local e = S.MISS_EDGE
    while budget > 0 do
        if job.iz > job.nz then
            return true
        end
        local z = job.z0 + (job.iz - 0.5) * job.step
        if job.rowIz ~= job.iz then
            job.rowIz = job.iz
            job.xs, job.xsA, job.xsB = crossings(job.polys, z), crossings(job.polys, z - e), crossings(job.polys, z + e)
            job.ix = 1
        end
        while job.ix <= job.nx and budget > 0 do
            local x = job.x0 + (job.ix - 0.5) * job.step
            if inXs(job.xs, x, e) and inXs(job.xsA, x, 0) and inXs(job.xsB, x, 0) then
                budget = budget - 1
                local c = job.classify(x, z)
                job.n = job.n + 1
                if c == "T" then
                    job.nTodo = job.nTodo + 1
                    job.todo[job.ix .. ":" .. job.iz] = { ix = job.ix, iz = job.iz, x = x, z = z }
                elseif c ~= "D" then
                    job.nUnk = job.nUnk + 1
                end
            end
            job.ix = job.ix + 1
        end
        if job.ix > job.nx then
            job.iz = job.iz + 1
        end
    end
    return job.iz > job.nz
end

-- lance la carte des manques du champ de cette machine (étalée sur plusieurs images) ; onDone(résultat) facultatif.
-- Renvoie false quand rien ne peut être classé (aucun état appris et pas de récolte de culture debout)
function S.missStart(io, onDone)
    local field = fieldOf(io)
    if field == nil then
        return false
    end
    local w = io.fsWork
    local classify
    if isHarvest(io) and (w == nil or w.cropLines > 0 or w.nRel == 0) and FPPlanBorder ~= nil and FPPlanBorder.hasCrop ~= nil then
        classify = function(x, z)
            return cropAt(x, z) == true and "T" or "D"
        end
    elseif w ~= nil and w.nRel > 0 then
        classify = function(x, z)
            return classOf(w, S.read(x, z))
        end
    else
        return false
    end
    local polys = { field }
    local isl = type(io.opts) == "table" and io.opts.islands or nil
    for _, it in ipairs(type(isl) == "table" and isl or {}) do
        local p = type(it) == "table" and (it.poly or it) or nil
        if type(p) == "table" and #p >= 3 and type(p[1]) == "table" and p[1].x ~= nil then
            polys[#polys + 1] = p
        end
    end
    local x0, x1, z0, z1 = math.huge, -math.huge, math.huge, -math.huge
    for _, p in ipairs(field) do
        x0, x1, z0, z1 = min(x0, p.x), max(x1, p.x), min(z0, p.z), max(z1, p.z)
    end
    local step = max(S.MISS_STEP, sqrt(max(1, (x1 - x0) * (z1 - z0)) / S.MISS_MAX))
    local job = { vehicle = io.vehicle, name = io:name(), polys = polys, classify = classify, onDone = onDone, step = step, x0 = x0, z0 = z0,
        nx = max(1, floor((x1 - x0) / step + 0.5)), nz = max(1, floor((z1 - z0) / step + 0.5)), ix = 1, iz = 1, n = 0, nTodo = 0, nUnk = 0,
        todo = {} }
    local st = store(io.vehicle)
    if st ~= nil then
        if st.missJob ~= nil then
            st.missJob.cancelled = true
        end
        st.missJob = job
    end
    local mission = g_currentMission
    if mission == nil or mission.addUpdateable == nil or mission.removeUpdateable == nil then
        missStep(job, math.huge)
        missFinish(job)
        return true
    end
    job.update = function(self)
        local ok, done = true, true
        if not self.cancelled then
            ok, done = pcall(missStep, self, S.MISS_FRAME)
        end
        if not ok or done then
            mission:removeUpdateable(self)
            if ok and not self.cancelled then
                pcall(missFinish, self)
            end
        end
    end
    mission:addUpdateable(job)
    return true
end

-- Lecture. Dernière carte des manques de ce véhicule : { at, step, cells, todo, unknown, todoPct, unknownPct,
-- patches = { { n, x, z, area } }, patchCount, patchArea } ; nil tant qu'aucune n'est finie
function S.missMap(vehicle)
    local st = store(vehicle)
    return st ~= nil and st.miss or nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Emprise de l'ensemble contre le bord du champ
-- ------------------------------------------------------------------------------------------------------------
local function nearSegs(field, x, z, r)
    local G = FPPlanGeometry
    local list = {}
    local n = #field
    for i = 1, n do
        local a, b = field[i], field[i % n + 1]
        if G.distToSegment(x, z, a, b) <= r then
            list[#list + 1] = { a, b }
        end
    end
    return list
end

local function distNear(segs, x, z)
    local G = FPPlanGeometry
    local best
    for _, s in ipairs(segs) do
        local d = G.distToSegment(x, z, s[1], s[2])
        if best == nil or d < best then
            best = d
        end
    end
    return best
end

function S.boundTick(io, f, now, man)
    if now - (f.boundAt or -1e9) < S.BOUND_MS then
        return
    end
    f.boundAt = now
    local field = fieldOf(io)
    local G = FPPlanGeometry
    if field == nil or G == nil or G.inside == nil or G.distToSegment == nil or G.distToPoly == nil or localToWorld == nil then
        return
    end
    local units = unitsOf(io.vehicle, now)
    if units == nil then
        return
    end
    local e = io.fsBound
    if e == nil then
        e = { n = 0, maxOut = 0 }
        io.fsBound = e
    end
    if e.near == nil or e.field ~= field or (f.x - e.nx) ^ 2 + (f.z - e.nz) ^ 2 > S.BOUND_MOVE ^ 2 then
        e.near, e.nx, e.nz, e.field = nearSegs(field, f.x, f.z, S.BOUND_NEAR), f.x, f.z, field
    end
    local outside = type(io.opts) == "table" and io.opts.outside or nil
    local out, outPart, outCorner, forbidden = 0, nil, nil, false
    local inMin, inPart, inCorner
    local function test(px, pz, part, corner)
        if px == nil then
            return
        end
        if G.inside(field, px, pz) then
            local d = distNear(e.near, px, pz)
            if d ~= nil and (inMin == nil or d < inMin) then
                inMin, inPart, inCorner = d, part, corner
            end
        else
            local d = distNear(e.near, px, pz) or G.distToPoly(field, px, pz)
            if d > S.BOUND_MIN and not (outside ~= nil and safe(outside, px, pz) == true) then
                forbidden = true
            end
            if d > out then
                out, outPart, outCorner = d, part, corner
            end
        end
    end
    local function at(node, lx, lz)
        local x, _, z = localToWorld(node, lx, 0, lz)
        return x, z
    end
    local real = S.BOUND_REAL and FPVehicleSense ~= nil and FPVehicleSense.boxOf or nil
    for _, u in ipairs(units) do
        if alive(u.node) then
            local b = real ~= nil and safe(real, u.v) or nil
            if type(b) ~= "table" or b.hw == nil or b.hl == nil then
                b = u.box
            end
            local x, z = at(u.node, b.cx + b.hw, b.cz + b.hl)
            test(x, z, u.name, "coin avant gauche")
            x, z = at(u.node, b.cx - b.hw, b.cz + b.hl)
            test(x, z, u.name, "coin avant droit")
            x, z = at(u.node, b.cx + b.hw, b.cz - b.hl)
            test(x, z, u.name, "coin arrière gauche")
            x, z = at(u.node, b.cx - b.hw, b.cz - b.hl)
            test(x, z, u.name, "coin arrière droit")
            if S.BOUND_WHEELS then
                for i, wl in ipairs(u.wheels) do
                    if alive(wl.node) then
                        local wx, _, wz = localToWorld(wl.node, wl.x, wl.y, wl.z)
                        test(wx, wz, u.name, "roue " .. i)
                    end
                end
            end
        end
    end
    for _, t in ipairs(type(io.tools) == "table" and io.tools or {}) do
        if type(t) == "table" and t.getAIMarkers ~= nil then
            local ok, l, r = pcall(t.getAIMarkers, t)
            if ok then
                if l ~= nil and alive(l) then
                    local x, _, z = getWorldTranslation(l)
                    test(x, z, nameOf(t), "bord gauche de l'outil")
                end
                if r ~= nil and alive(r) then
                    local x, _, z = getWorldTranslation(r)
                    test(x, z, nameOf(t), "bord droit de l'outil")
                end
            end
        end
    end
    if out > 0 then
        e.margin, e.part, e.corner, e.allowed = -out, outPart, outCorner, not forbidden
    else
        e.margin, e.part, e.corner, e.allowed = inMin, inPart, inCorner, nil
    end
    e.at = now
    -- une sortie se compte seulement une fois la machine entrée tout entière dans le champ (pas pendant l'arrivée)
    if out <= 0 then
        e.wasIn = true
    elseif not e.wasIn then
        return
    end
    local ep = e.ep
    if out > S.BOUND_MIN then
        if ep == nil then
            ep = { t0 = now, max = out, part = outPart, corner = outCorner, forbidden = forbidden }
            e.ep = ep
            e.n = e.n + 1
            ep.quiet = e.n > S.BOUND_LOG
            if not ep.quiet then
                log("%s : sort du champ : %s, %s, %.2f m dehors (%s)%s", io:name(), tostring(outPart), tostring(outCorner), out,
                    forbidden and "hors bordure permise" or "bordure permise", man and ", en manœuvre" or "")
            end
        elseif out > ep.max then
            ep.max, ep.part, ep.corner = out, outPart, outCorner
        end
        ep.forbidden = ep.forbidden or forbidden
        ep.back = 0
        e.maxOut = max(e.maxOut, out)
        e.forbidden = e.forbidden or forbidden
    elseif ep ~= nil and out <= S.BOUND_IN then
        ep.back = (ep.back or 0) + 1
        if ep.back >= S.BOUND_BACK then
            if not ep.quiet then
                log("%s : revenu dans le champ après %.1f s : au plus %.2f m dehors (%s, %s, %s)", io:name(), (now - ep.t0) / 1000, ep.max,
                    tostring(ep.part), tostring(ep.corner), ep.forbidden and "hors bordure permise" or "bordure permise")
            end
            e.last, e.ep = ep, nil
        end
    end
end

-- Lecture. Marge de l'ensemble contre le bord du champ (m ; négative = dépassement ; nil = à plus de BOUND_NEAR du
-- bord ou jamais lue), véhicule, point (coin ou bord d'outil), permis (true / false dehors, nil dedans), âge (ms)
function GM:fieldMargin()
    local e = self.fsBound
    if e == nil or e.at == nil then
        return nil
    end
    return e.margin, e.part, e.corner, e.allowed, (g_time or 0) - e.at
end

-- ------------------------------------------------------------------------------------------------------------
-- Pente et dévers
-- ------------------------------------------------------------------------------------------------------------
local function clampAsin(v)
    return math.deg(math.asin(max(-1, min(1, v))))
end

function S.slopeTick(io, f, now, ds)
    f.slopeDs = (f.slopeDs or 0) + ds
    if now - (f.slopeAt or -1e9) < S.SLOPE_MS then
        return
    end
    f.slopeAt = now
    local node = io.node
    if not alive(node) or localDirectionToWorld == nil then
        return
    end
    local _, ly = localDirectionToWorld(node, 1, 0, 0)
    local fx, fy, fz = localDirectionToWorld(node, 0, 0, 1)
    -- dévers : + = penché à gauche (comme le capteur de dévers de la vigne) ; pente : + = nez en haut
    local roll, pitch = clampAsin(-(ly or 0)), clampAsin(fy or 0)
    local s = io.fsSlope
    if s == nil then
        s = { level = 0, rollMax = 0, pitchMax = 0 }
        io.fsSlope = s
    end
    s.roll = s.roll == nil and roll or s.roll + (roll - s.roll) * S.SLOPE_MIX
    s.pitch = s.pitch == nil and pitch or s.pitch + (pitch - s.pitch) * S.SLOPE_MIX
    s.rollMax, s.pitchMax = max(s.rollMax, abs(s.roll)), max(s.pitchMax, abs(s.pitch))
    local n = sqrt(fx * fx + fz * fz)
    if n > 1e-3 then
        local x, _, z = getWorldTranslation(node)
        local a = S.SLOPE_AHEAD
        s.ahead = (groundY(x + fx / n * a, z + fz / n * a) - groundY(x, z)) / a * 100
    end
    s.at = now
    local worst = max(abs(s.roll), abs(s.pitch))
    local lvl = min(S.SLOPE_LEVELS, floor(worst / S.SLOPE_STEP))
    if lvl > s.level then
        if s.level == 0 then
            s.ep = { t0 = now, roll = 0, pitch = 0, dist = 0 }
        end
        s.level = lvl
        log("%s : dévers %.0f° %s, pente %.0f° %s (seuil de %d°), terrain devant %+.0f %%", io:name(), abs(s.roll),
            s.roll >= 0 and "à gauche" or "à droite", abs(s.pitch), s.pitch >= 0 and "nez en haut" or "nez en bas", lvl * S.SLOPE_STEP,
            s.ahead or 0)
    elseif lvl < s.level and worst < s.level * S.SLOPE_STEP - S.SLOPE_HYST then
        s.level = lvl
    end
    local ep = s.ep
    if ep ~= nil then
        ep.roll, ep.pitch, ep.dist = max(ep.roll, abs(s.roll)), max(ep.pitch, abs(s.pitch)), ep.dist + f.slopeDs
        if s.level == 0 then
            log("%s : dévers et pente revenus sous %d° après %.0f s et %.0f m : au plus dévers %.0f°, pente %.0f°", io:name(), S.SLOPE_STEP,
                (now - ep.t0) / 1000, ep.dist, ep.roll, ep.pitch)
            s.ep = nil
        end
    end
    f.slopeDs = 0
end

-- Lecture. Dévers (degrés, + = penché à gauche), pente (degrés, + = nez en haut), pente du terrain devant (%),
-- plus grand dévers et plus grande pente depuis le début de la tâche (degrés) ; nil avant la première lecture
function GM:slope()
    local s = self.fsSlope
    if s == nil or s.roll == nil then
        return nil
    end
    return s.roll, s.pitch, s.ahead, s.rollMax, s.pitchMax
end

-- ------------------------------------------------------------------------------------------------------------
-- Culture debout sous les roues
-- ------------------------------------------------------------------------------------------------------------
-- roues de tout l'ensemble d'un véhicule (avec ou sans tâche de champ) : sur de la culture debout (true / false),
-- noms des véhicules concernés, nombre de roues ; nil si illisible
function S.wheelCropRead(vehicle)
    local B = FPPlanBorder
    if B == nil or B.hasCrop == nil or localToWorld == nil then
        return nil
    end
    local units = unitsOf(vehicle, g_time or 0)
    if units == nil then
        return nil
    end
    local on, names, n = false, {}, 0
    for _, u in ipairs(units) do
        local hit = false
        for _, wl in ipairs(u.wheels) do
            if alive(wl.node) then
                local x, _, z = localToWorld(wl.node, wl.x, wl.y, wl.z)
                if cropAt(x, z) == true then
                    hit = true
                    n = n + 1
                end
            end
        end
        if hit then
            on = true
            names[#names + 1] = u.name
        end
    end
    return on, names, n
end

S.WHEEL_CTX = { row = "au travail sur le rang", turn = "en manœuvre", link = "en liaison, outil levé", free = "sans tâche de champ" }

-- compte les mètres roulés sur la culture pour ce véhicule : d = m roulés depuis la dernière lecture, ctx = « row »,
-- « turn », « link » ou « free » (véhicule sans tâche de champ, compté par FPVehicleSense), watch = passages écrits au
-- journal. Renvoie sur la culture (true / false), noms
function S.wheelCount(vehicle, d, ctx, watch, label)
    local on, names = S.wheelCropRead(vehicle)
    if on == nil then
        return nil
    end
    local st = store(vehicle)
    local c = st.crop
    if c == nil then
        c = { row = 0, turn = 0, link = 0 }
        st.crop = c
    end
    c.on, c.names, c.at = on, names, g_time or 0
    if on then
        c[ctx] = (c[ctx] or 0) + d
    end
    local ep = c.ep
    local function finish()
        if ep.m >= S.WHEEL_MIN then
            local t = {}
            for n in pairs(ep.names) do
                t[#t + 1] = n
            end
            table.sort(t)
            log("%s : culture debout sous les roues sur %.1f m (%s ; roues de : %s)", tostring(label or nameOf(vehicle)), ep.m,
                S.WHEEL_CTX[ep.ctx] or tostring(ep.ctx), table.concat(t, ", "))
        end
        c.ep, ep = nil, nil
    end
    -- le passage s'arrête quand la machine change de phase (rang, manœuvre, liaison)
    if ep ~= nil and (ep.ctx ~= ctx or not watch) then
        finish()
    end
    if on and watch then
        if ep == nil then
            ep = { m = 0, gap = 0, ctx = ctx, names = {} }
            c.ep = ep
        end
        ep.m, ep.gap = ep.m + d, 0
        for _, n in ipairs(names) do
            ep.names[n] = true
        end
    elseif ep ~= nil then
        ep.gap = ep.gap + d
        if ep.gap >= S.WHEEL_GAP then
            finish()
        end
    end
    return on, names
end

function S.wheelTick(io, f, ds, man, low)
    f.wheelDs = (f.wheelDs or 0) + ds
    if f.wheelDs < S.WHEEL_STEP then
        return
    end
    local d = f.wheelDs
    f.wheelDs = 0
    local ctx = (man and "turn") or (low and "row") or "link"
    -- au travail sur le rang, rouler dans la culture est le travail lui-même (semis, traitement) : pas de ligne,
    -- sauf pour une machine de récolte
    S.wheelCount(io.vehicle, d, ctx, ctx ~= "row" or isHarvest(io), io:name())
end

-- Lecture. Roues sur de la culture debout à la dernière lecture (true / false), noms des véhicules concernés,
-- mètres roulés dessus depuis que le véhicule est suivi : au travail, en manœuvre, en liaison ; nil jamais lu
function GM:wheelsOnCrop()
    local st = store(self.vehicle)
    local c = st ~= nil and st.crop or nil
    if c == nil then
        return nil
    end
    return c.on, c.names, c.row, c.turn, c.link
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement
-- ------------------------------------------------------------------------------------------------------------
-- chaque capteur est protégé à part : une erreur en coupe un seul, pour cette tâche, avec une ligne au journal privé
local function guard(io, f, name, fn, ...)
    if f.off ~= nil and f.off[name] then
        return
    end
    local ok, err = pcall(fn, ...)
    if not ok then
        f.off = f.off or {}
        f.off[name] = true
        print(string.format("[FP-Capteur] capteurs du champ : %s coupé pour cette tâche (%s)", name, tostring(err)))
    end
end

function S.tick(io, frac, forward)
    local now = g_time or 0
    local f = io.fs
    if f == nil then
        f = { at = -1e9 }
        io.fs = f
    end
    if now - f.at < S.MS then
        return
    end
    f.at = now
    local x, z = io:tractorPose()
    local ds = f.x ~= nil and sqrt((x - f.x) ^ 2 + (z - f.z) ^ 2) or 0
    if ds > S.JUMP then
        ds = 0
    end
    f.x, f.z = x, z
    local task = taskOf(io)
    local man = task ~= nil and safe(task.inManeuver, task) == true
    -- « outil baissé » : la raison gardée par FieldWorkTaskTool (lue par la tâche) est remise telle quelle
    local TT = FieldWorkTaskTool
    local why = TT ~= nil and TT.notLoweredWhy or nil
    local low = safe(io.toolIsLowered, io) == true
    if TT ~= nil then
        TT.notLoweredWhy = why
    end
    guard(io, f, "travail fait", S.workTick, io, f, task, ds, frac, forward, man, low)
    guard(io, f, "emprise", S.boundTick, io, f, now, man)
    guard(io, f, "pente", S.slopeTick, io, f, now, ds)
    guard(io, f, "culture sous les roues", S.wheelTick, io, f, ds, man, low)
end

-- fin du plan : bilan du champ au journal, carte des manques lancée
function S.jobEnd(io)
    local task = taskOf(io)
    if task == nil or task.state ~= "fini" or io.fsEnded then
        return
    end
    io.fsEnded = true
    local name = io:name()
    local w = io.fsWork
    if w ~= nil then
        if #w.pend > 0 and type(io.geo) == "table" and tonumber(io.geo.width) ~= nil then
            dropLines(io, w, io.geo.width / 2, isHarvest(io))
        end
        rowLine(io, w, { row = "dernier" })
        if w.job.lines > 0 then
            log("%s : champ : %s", name, aggText(w.job))
        end
    end
    local e = io.fsBound
    if e ~= nil and e.n > 0 then
        log("%s : champ : %d sortie(s) du champ, au plus %.2f m dehors%s", name, e.n, e.maxOut, e.forbidden and ", dont hors bordure permise" or "")
    end
    local s = io.fsSlope
    if s ~= nil and (s.rollMax >= S.SLOPE_STEP or s.pitchMax >= S.SLOPE_STEP) then
        log("%s : champ : plus grand dévers %.0f°, plus grande pente %.0f°", name, s.rollMax, s.pitchMax)
    end
    local st = store(io.vehicle)
    local c = st ~= nil and st.crop or nil
    if c ~= nil and c.row + c.turn + c.link > 0 then
        log("%s : culture debout sous les roues depuis le début : %.0f m au travail, %.0f m en manœuvre, %.0f m en liaison", name, c.row, c.turn,
            c.link)
    end
    if not S.missStart(io) then
        log("%s : fin de champ : pas de carte des manques (rien d'appris sur cet outil, ou champ illisible)", name)
    end
end

local baseDrive = GM.drive
if baseDrive ~= nil then
    function GM:drive(dt, frac, kmh, forward, ...)
        if S.ON then
            local ok, err = pcall(S.tick, self, frac, forward)
            if not ok and not self.fsErrLogged then
                self.fsErrLogged = true
                print(string.format("[FP-Capteur] capteurs du champ : erreur (%s)", tostring(err)))
            end
        end
        return baseDrive(self, dt, frac, kmh, forward, ...)
    end
end

local baseFinish = GM.finishTool
if baseFinish ~= nil then
    function GM:finishTool(...)
        if S.ON then
            local ok, err = pcall(S.jobEnd, self)
            if not ok and not self.fsEndErrLogged then
                self.fsEndErrLogged = true
                print(string.format("[FP-Capteur] capteurs du champ : erreur en fin de champ (%s)", tostring(err)))
            end
        end
        return baseFinish(self, ...)
    end
end

return S
