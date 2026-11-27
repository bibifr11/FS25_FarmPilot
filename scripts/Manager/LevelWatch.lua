-- ============================================================================================================
-- FarmPilot : LevelWatch.lua
-- Mode « Charger et livrer » autonome, étape 1 : lecture des niveaux de la ferme.
--
-- Toutes les SCAN_MS, lit pour la ferme du joueur :
-- - les points où l'on livre (stations de déchargement : productions, étables, silos) : niveau et capacité de
--   chaque produit accepté (« entrée ») ;
-- - les points où l'on charge (stations de chargement : silos, sorties de production, lisier/fumier des
--   étables) : stock de chaque produit (« stock ») ;
-- La nourriture des étables est comptée en un seul total (capacité commune à tous les aliments).
-- Les points de vente ne sont pas lus ici (pas de niveau) : le meilleur prix vient de
-- ADTriggerManager:getHighestPayingSellStation.
--
-- Étape 1 : rien ne roule encore avec ces niveaux. Ils sont écrits dans le log ([FarmPilot Niveaux]) au premier
-- passage puis à chaque variation de plus de LOG_STEP %, pour vérifier en jeu ce qui est lu.
-- Branché par une ligne dans AutoDrive:update (serveur seulement). Chargé par register.lua.
-- ============================================================================================================

ADLevelWatch = {}

ADLevelWatch.SCAN_MS = 30000   -- intervalle entre deux lectures
ADLevelWatch.LOG_STEP = 5      -- % de variation avant une nouvelle ligne de log
ADLevelWatch.FOOD = "FOOD"     -- clé du total nourriture des étables

ADLevelWatch.entries = {}      -- dernière lecture : liste de { key, name, kind, ft, ftName, level, cap, pct, station, placeable }
ADLevelWatch.timer = 0
ADLevelWatch.logged = {}       -- key -> dernier % écrit dans le log

local function safe(f, ...)
    if f == nil then
        return nil
    end
    local ok, a, b = pcall(f, ...)
    if ok then
        return a, b
    end
    return nil
end

local function log(fmt, ...)
    print("[FarmPilot Niveaux] " .. string.format(fmt, ...))
end

local function playerFarm()
    local m = g_currentMission
    local f = m ~= nil and m.getFarmId ~= nil and safe(m.getFarmId, m) or nil
    if f == nil or f == 0 then
        f = 1
    end
    return f
end

local function canAccess(farmId, obj)
    local m = g_currentMission
    if m == nil or m.accessHandler == nil or obj == nil then
        return true
    end
    local r = safe(m.accessHandler.canFarmAccess, m.accessHandler, farmId, obj)
    return r ~= false
end

local function stationName(station)
    local p = station.owningPlaceable
    local n = p ~= nil and p.getName ~= nil and safe(p.getName, p) or nil
    if n == nil or n == "" then
        n = station.getName ~= nil and safe(station.getName, station) or nil
    end
    return n or "?"
end

local function ftName(ft)
    if ft == ADLevelWatch.FOOD then
        return "Nourriture"
    end
    local d = g_fillTypeManager ~= nil and g_fillTypeManager.getFillTypeByIndex ~= nil and safe(g_fillTypeManager.getFillTypeByIndex, g_fillTypeManager, ft) or nil
    return d ~= nil and (d.title or d.name) or tostring(ft)
end

-- somme niveau / capacité d'un produit sur une liste de stockages { [storage] = ... } ou { storage, ... }
local function storagesLevel(storages, ft)
    local level, cap = 0, 0
    if storages == nil then
        return level, cap
    end
    for a, b in pairs(storages) do
        local s = type(a) == "table" and a.getFillLevel ~= nil and a or b
        if type(s) == "table" and s.getFillLevel ~= nil then
            level = level + (safe(s.getFillLevel, s, ft) or 0)
            cap = cap + (safe(s.getCapacity, s, ft) or 0)
        end
    end
    return level, cap
end

local function storagesFillTypes(storages, out)
    if storages == nil then
        return out
    end
    for a, b in pairs(storages) do
        local s = type(a) == "table" and a.getSupportedFillTypes ~= nil and a or b
        local fts = type(s) == "table" and s.getSupportedFillTypes ~= nil and safe(s.getSupportedFillTypes, s) or nil
        if type(fts) == "table" then
            for ft, on in pairs(fts) do
                if on and type(ft) == "number" then
                    out[ft] = true
                end
            end
        end
    end
    return out
end

local function isSelling(station)
    return station.isSellingPoint == true or (SellingStation ~= nil and station.isa ~= nil and safe(station.isa, station, SellingStation) == true and station.targetStorages == nil)
end

local function add(list, seen, e)
    if seen[e.key] then
        return
    end
    seen[e.key] = true
    e.pct = e.cap > 0 and math.floor(100 * e.level / e.cap + 0.5) or 0
    e.ftName = ftName(e.ft)
    -- point qui consomme (production, étable) : seule destination « Auto » d'une tâche « < » (pas les silos de stockage)
    local p = e.placeable
    e.consumer = p ~= nil and (p.spec_productionPoint ~= nil or p.spec_husbandry ~= nil or p.spec_husbandryFood ~= nil) or false
    table.insert(list, e)
end

-- lecture complète pour une ferme ; renvoie la liste des entrées
function ADLevelWatch.scan(farmId)
    local list, seen = {}, {}
    local m = g_currentMission
    local ss = m ~= nil and m.storageSystem or nil
    if ss == nil then
        return list
    end
    farmId = farmId or playerFarm()

    -- points de livraison : niveau des produits acceptés
    local unloading = ss.getUnloadingStations ~= nil and safe(ss.getUnloadingStations, ss) or {}
    for _, st in pairs(unloading or {}) do
        if type(st) == "table" and not isSelling(st) and canAccess(farmId, st) then
            local name = stationName(st)
            local p = st.owningPlaceable
            local food = p ~= nil and p.spec_husbandryFood or nil
            if food ~= nil and p.getTotalFood ~= nil then
                local cap = safe(p.getFoodCapacity, p) or 0
                if cap > 0 then
                    add(list, seen, { key = tostring(st) .. ":food", name = name, kind = "in", ft = ADLevelWatch.FOOD, level = safe(p.getTotalFood, p) or 0, cap = cap, station = st, placeable = p })
                end
            end
            for ft, on in pairs(st.supportedFillTypes or {}) do
                if on and type(ft) == "number" and not (food ~= nil and food.supportedFillTypes ~= nil and food.supportedFillTypes[ft] ~= nil) then
                    local level = st.getFillLevel ~= nil and safe(st.getFillLevel, st, ft, farmId) or nil
                    local cap = st.getCapacity ~= nil and safe(st.getCapacity, st, ft, farmId) or nil
                    if level == nil or cap == nil then
                        level, cap = storagesLevel(st.targetStorages, ft)
                    end
                    if cap ~= nil and cap > 0 and cap < 1e9 then
                        add(list, seen, { key = tostring(st) .. ":in:" .. ft, name = name, kind = "in", ft = ft, level = level or 0, cap = cap, station = st, placeable = p })
                    end
                end
            end
        end
    end

    -- points de chargement : stock disponible
    local loading = ss.getLoadingStations ~= nil and safe(ss.getLoadingStations, ss) or {}
    for _, st in pairs(loading or {}) do
        if type(st) == "table" and canAccess(farmId, st) then
            local name = stationName(st)
            for ft in pairs(storagesFillTypes(st.sourceStorages, {})) do
                local level, cap = storagesLevel(st.sourceStorages, ft)
                if cap > 0 and cap < 1e9 then
                    add(list, seen, { key = tostring(st) .. ":stock:" .. ft, name = name, kind = "stock", ft = ft, level = level, cap = cap, station = st, placeable = st.owningPlaceable })
                end
            end
        end
    end

    table.sort(list, function(a, b)
        if a.name ~= b.name then
            return a.name < b.name
        end
        if a.kind ~= b.kind then
            return a.kind < b.kind
        end
        return a.ftName < b.ftName
    end)
    return list
end

-- entrée d'un point pour un produit (nil si non suivi)
function ADLevelWatch.find(station, ft, kind)
    for _, e in ipairs(ADLevelWatch.entries) do
        if e.station == station and e.ft == ft and (kind == nil or e.kind == kind) then
            return e
        end
    end
    return nil
end

function ADLevelWatch.logChanges(list)
    local first = next(ADLevelWatch.logged) == nil
    if first then
        log("%d niveaux suivis", #list)
    end
    for _, e in ipairs(list) do
        local last = ADLevelWatch.logged[e.key]
        if last == nil or math.abs(e.pct - last) >= ADLevelWatch.LOG_STEP then
            ADLevelWatch.logged[e.key] = e.pct
            log("%s | %s | %s %d / %d L (%d %%)", e.name, e.kind == "in" and "entrée" or "stock", e.ftName, math.floor(e.level), math.floor(e.cap), e.pct)
        end
    end
end

function ADLevelWatch.refresh(farmId)
    ADLevelWatch.entries = ADLevelWatch.scan(farmId)
    ADLevelWatch.logChanges(ADLevelWatch.entries)
    return ADLevelWatch.entries
end

function ADLevelWatch.update(dt)
    ADLevelWatch.timer = ADLevelWatch.timer - (dt or 0)
    if ADLevelWatch.timer > 0 then
        return
    end
    ADLevelWatch.timer = ADLevelWatch.SCAN_MS
    ADLevelWatch.refresh()
end
