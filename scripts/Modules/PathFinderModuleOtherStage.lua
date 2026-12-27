-- ============================================================================================================
-- FarmPilot : PathFinderModuleOtherStage.lua
-- Culture à un autre stade que celui récolté, sur le champ en cours de récolte. Table globale ADOtherStage.
--
-- (26/12) champs 26 + 27, betteraves : une bande de 3 m un stade avant « prêt à récolter ». L'arracheuse passe dessus sans
-- rien ramasser, la bande reste debout. Pour les bennes en Strict c'était de la culture debout : place sous le bras
-- refusée, aucun trajet.
--
-- Règle : sur un champ où travaille une machine de récolte, une bande à un autre stade que celui récolté compte comme
-- récoltée pour les bennes : carte des passages, place sous le bras, trajet, arrêt devant la culture.
-- - bande de MAX_WIDTH m au plus (en travers, ici et le long) : un champ entier encore jeune reste de la culture ;
-- - stade récolté : prêt à récolter ou à effaner (betteraves, pommes de terre) ; pour une ensileuse, aussi prêt à ensiler ;
-- - les machines de récolte lisent la culture comme avant.
--
-- Lu par PathFinderModule.getMapCropAt (PathFinderModuleCropMap.lua) et le scan de la carte des passages
-- (PathFinderModuleTrackMap.lua). Chargé après PathFinderModuleCropMap.lua (registerTasks.lua). Logs [AD-Culture].
-- ============================================================================================================
ADOtherStage = {}
local O = ADOtherStage
O.MAX_WIDTH = 4       -- m de culture à un autre stade en travers d'une bande, au plus
O.CLEAR = 2.5         -- m sans elle de chaque côté
O.ALONG = 1.5         -- m entre deux mesures le long de la bande
O.STEP = 0.5          -- m
O.DIRECTIONS = 8
O.TTL = 60000         -- ms : largeur gardée en mémoire (elle ne change qu'avec la pousse)
O.CACHE_MAX = 50000
O.FIELDS_MS = 1000    -- ms entre deux relevés des machines
O.NONE, O.YOUNG, O.FORAGE = 0, 1, 2 -- stade récolté ; à personne ; à l'ensileuse seulement
O.active = false      -- vrai pendant la mise à jour d'une benne
O.stages = {}
O.cache, O.cacheCount = {}, 0
O.fields, O.fieldsAt = {}, -math.huge
O.said = {}

-- ------------------------------------------------------------------------------------------------------------
-- Stade
-- ------------------------------------------------------------------------------------------------------------
local function inRange(state, from, to)
    return type(from) == "number" and type(to) == "number" and from > 0 and state >= from and state <= to
end

-- stade d'une culture debout. Rien de lisible dans le fichier de la culture : NONE (reste de la culture)
function O.stageOf(fruit, state)
    if fruit == nil or type(state) ~= "number" then
        return O.NONE
    end
    local key = fruit.index or fruit.name or fruit
    local list = O.stages[key]
    if list == nil then
        list = {}
        O.stages[key] = list
    end
    if list[state] == nil then
        local known = type(fruit.minHarvestingGrowthState) == "number" and fruit.minHarvestingGrowthState > 0
        local stage = O.NONE
        if known and not inRange(state, fruit.minHarvestingGrowthState, fruit.maxHarvestingGrowthState)
            and not inRange(state, fruit.minPreparingGrowthState, fruit.maxPreparingGrowthState) then
            stage = inRange(state, fruit.minForageGrowthState, fruit.maxForageGrowthState) and O.FORAGE or O.YOUNG
        end
        list[state] = stage
    end
    return list[state]
end

-- ------------------------------------------------------------------------------------------------------------
-- Champ en cours de récolte
-- ------------------------------------------------------------------------------------------------------------
local function fieldAt(x, z)
    if ADUnloaderOtherField ~= nil and ADUnloaderOtherField.fieldIdAt ~= nil and AutoDrive.checkIsOnField(x, 0, z) then
        local ok, id = pcall(ADUnloaderOtherField.fieldIdAt, x, z)
        if ok then
            return id
        end
    end
    return nil
end

-- numéros des champs où se trouve une machine de récolte : "ensileuse", "recolte"
local function harvestedFields()
    local now = g_time or 0
    if now - O.fieldsAt < O.FIELDS_MS and now >= O.fieldsAt then
        return O.fields
    end
    O.fieldsAt, O.fields = now, {}
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    for _, vehicle in pairs(system ~= nil and system.vehicles or {}) do
        if vehicle.spec_combine ~= nil and vehicle.components ~= nil and vehicle.components[1] ~= nil then
            local x, _, z = getWorldTranslation(vehicle.components[1].node)
            local field = fieldAt(x, z)
            if field ~= nil and O.fields[field] ~= "ensileuse" then
                O.fields[field] = vehicle.ad ~= nil and vehicle.ad.isChopper and "ensileuse" or "recolte"
            end
        end
    end
    return O.fields
end

-- ------------------------------------------------------------------------------------------------------------
-- Largeur de la bande
-- ------------------------------------------------------------------------------------------------------------
-- m à un autre stade depuis x, z vers px, pz avant CLEAR m sans, nil au-delà de MAX_WIDTH
local function run(x, z, px, pz)
    local last, free, r = 0, 0, O.STEP
    while r <= O.MAX_WIDTH + O.CLEAR + 0.01 do
        local _, stage = PathFinderModule.getMapCropRawAt(x + px * r, z + pz * r)
        if (stage or O.NONE) ~= O.NONE then
            last, free = r, 0
            if last > O.MAX_WIDTH then
                return nil
            end
        else
            free = free + O.STEP
            if free >= O.CLEAR - 0.01 then
                return last
            end
        end
        r = r + O.STEP
    end
    return nil
end

local function isStrip(x, z)
    for k = 0, O.DIRECTIONS - 1 do
        local a = math.pi * k / O.DIRECTIONS
        local dx, dz = math.sin(a), math.cos(a)
        local ok = true
        for _, l in ipairs({0, -O.ALONG, O.ALONG, -2 * O.ALONG, 2 * O.ALONG}) do
            local bx, bz = x + dx * l, z + dz * l
            local plus = run(bx, bz, dz, -dx)
            local minus = plus ~= nil and run(bx, bz, -dz, dx) or nil
            if minus == nil or plus + minus > O.MAX_WIDTH then
                ok = false
                break
            end
        end
        if ok then
            return true
        end
    end
    return false
end

-- culture debout en x, z comptée comme récoltée pour une benne
function O.isHarvested(x, z)
    local _, stage = PathFinderModule.getMapCropRawAt(x, z)
    if (stage or O.NONE) == O.NONE then
        return false
    end
    local ix, iz = math.floor(x / O.STEP + 0.5), math.floor(z / O.STEP + 0.5)
    local key = (ix + 500000) * 1000000 + (iz + 500000)
    local now = g_time or 0
    local seen = O.cache[key]
    if seen == nil or now - seen.t >= O.TTL or now < seen.t then
        if seen == nil then
            if O.cacheCount >= O.CACHE_MAX then
                O.cache, O.cacheCount = {}, 0
            end
            O.cacheCount = O.cacheCount + 1
        end
        seen = {t = now, strip = isStrip(ix * O.STEP, iz * O.STEP)}
        seen.field = seen.strip and fieldAt(x, z) or nil
        O.cache[key] = seen
    end
    local kind = seen.field ~= nil and harvestedFields()[seen.field] or nil
    if kind == nil or (stage == O.FORAGE and kind == "ensileuse") then
        return false
    end
    if not O.said[seen.field] then
        O.said[seen.field] = true
        print(string.format("[AD-Culture] champ %s : bande a un autre stade que celui recolte en %.0f,%.0f (%g m de large au plus), comptee comme recoltee pour les bennes",
            tostring(seen.field), x, z, O.MAX_WIDTH))
    end
    return true
end
