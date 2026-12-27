-- [morceau] Stock : stocks, points de vente et prix. Suite de DeliverJobs.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADDeliverJobs = nil end -- [morceau]
local fpp = FarmPilotParts.DeliverJobs -- [morceau]
local safe = fpp.safe -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Carte : marqueurs et points suivis
-- ------------------------------------------------------------------------------------------------------------
local function markerWp(name)
    if name == nil or name == "" then
        return nil
    end
    local m = ADGraphManager:getMapMarkerByName(name)
    if m == nil then
        return nil
    end
    return ADGraphManager:getWayPointById(m.id)
end

function ADDeliverJobs.stationPos(station)
    if station == nil then
        return nil
    end
    if station.fpPos ~= nil then
        return station.fpPos[1], station.fpPos[2]
    end
    local x, z
    if station.getAITargetPositionAndDirection ~= nil then
        x, z = safe(station.getAITargetPositionAndDirection, station, FillType ~= nil and FillType.UNKNOWN or 0)
    end
    if x == nil and station.unloadTriggers ~= nil and station.unloadTriggers[1] ~= nil then
        local tr = station.unloadTriggers[1]
        local node = tr.exactFillRootNode or (tr.baleTrigger ~= nil and tr.baleTrigger.triggerNode) or tr.triggerNode
        if node ~= nil then
            local y
            x, y, z = safe(getWorldTranslation, node)
        end
    end
    if x == nil and station.loadTriggers ~= nil and station.loadTriggers[1] ~= nil and station.loadTriggers[1].triggerNode ~= nil then
        local y
        x, y, z = safe(getWorldTranslation, station.loadTriggers[1].triggerNode)
    end
    local p = station.owningPlaceable
    if x == nil and p ~= nil and p.rootNode ~= nil then
        local y
        x, y, z = safe(getWorldTranslation, p.rootNode)
    end
    if x == nil then
        return nil
    end
    station.fpPos = { x, z }
    return x, z
end

local function dist(x1, z1, x2, z2)
    return math.sqrt((x1 - x2) ^ 2 + (z1 - z2) ^ 2)
end

-- le point suivi est près du marqueur (nom) ?
local function nearMarker(entry, name)
    local wp = markerWp(name)
    local x, z = ADDeliverJobs.stationPos(entry.station)
    return wp ~= nil and x ~= nil and dist(wp.x, wp.z, x, z) <= ADDeliverJobs.NEAR
end

-- marqueur du réseau le plus près d'une station (nil si aucun à NEAR m) : id du point de route
function ADDeliverJobs.markerFor(station)
    local x, z = ADDeliverJobs.stationPos(station)
    if x == nil then
        return nil
    end
    local best, bestD = nil, ADDeliverJobs.NEAR
    for _, m in pairs(ADGraphManager:getMapMarkers() or {}) do
        local wp = m ~= nil and ADGraphManager:getWayPointById(m.id) or nil
        if wp ~= nil then
            local d = dist(wp.x, wp.z, x, z)
            if d < bestD then
                best, bestD = m, d
            end
        end
    end
    return best ~= nil and best.id or nil, best ~= nil and best.name or nil
end

-- l'entrée suivie correspond au produit (nourriture des étables : un aliment de cette étable)
local function entryMatches(e, ft)
    if e.ft == ft then
        return true
    end
    if e.ft == ADLevelWatch.FOOD then
        local food = e.placeable ~= nil and e.placeable.spec_husbandryFood or nil
        return food ~= nil and food.supportedFillTypes ~= nil and food.supportedFillTypes[ft] ~= nil
    end
    return false
end

-- points de vente de la carte (pas lus par LevelWatch : pas de niveau) : { station, name, fts = { [ft] = true } }
function ADDeliverJobs.sellPoints()
    local out = {}
    local m = g_currentMission
    local ss = m ~= nil and m.storageSystem or nil
    local list = ss ~= nil and ss.getUnloadingStations ~= nil and safe(ss.getUnloadingStations, ss) or {}
    for _, st in pairs(list or {}) do
        local selling = type(st) == "table" and (st.isSellingPoint == true or (SellingStation ~= nil and st.isa ~= nil and safe(st.isa, st, SellingStation) == true and st.targetStorages == nil))
        if selling then
            local p = st.owningPlaceable
            local name = p ~= nil and p.getName ~= nil and safe(p.getName, p) or (st.getName ~= nil and safe(st.getName, st)) or "?"
            out[#out + 1] = { station = st, name = name, fts = st.supportedFillTypes or {} }
        end
    end
    return out
end

-- [FP-DEBUT livrer-silo-ferme]
-- Fosses de la ferme (silos, stockages, entrées) qui prennent le produit : lues directement dans storageSystem,
-- sans passer par les niveaux. Un silo dont la capacité n'est pas lisible ou très grande (999 999 999 L) n'a pas
-- d'entrée de niveau : il manquait dans la liste « Livrer à ». ft = nil : toutes les fosses.
function ADDeliverJobs.farmUnloadPoints(ft)
    local out = {}
    local m = g_currentMission
    local ss = m ~= nil and m.storageSystem or nil
    local list = ss ~= nil and ss.getUnloadingStations ~= nil and safe(ss.getUnloadingStations, ss) or {}
    local farm = m ~= nil and m.getFarmId ~= nil and safe(m.getFarmId, m) or nil
    if farm == nil or farm == 0 then
        farm = 1
    end
    for _, st in pairs(list or {}) do
        local selling = type(st) == "table" and (st.isSellingPoint == true or (SellingStation ~= nil and st.isa ~= nil and safe(st.isa, st, SellingStation) == true and st.targetStorages == nil))
        if type(st) == "table" and not selling then
            local access = m == nil or m.accessHandler == nil or safe(m.accessHandler.canFarmAccess, m.accessHandler, farm, st) ~= false
            local fts = st.supportedFillTypes or {}
            if access and (ft == nil or fts[ft]) then
                local p = st.owningPlaceable
                local name = p ~= nil and p.getName ~= nil and safe(p.getName, p) or (st.getName ~= nil and safe(st.getName, st)) or "?"
                out[#out + 1] = { station = st, name = name }
                if ADTraces ~= nil and ADTraces.log ~= nil then
                    local x, z = ADDeliverJobs.stationPos(st)
                    ADTraces.log("[FarmPilot Livraison] fosse ferme pour la liste : %s, produit %s, position %s", tostring(name), tostring(ft), x ~= nil and string.format("%.1f %.1f", x, z) or "inconnue")
                end
            end
        end
    end
    return out
end
-- [FP-FIN livrer-silo-ferme]

-- Fenêtre d'une tâche, liste des points d'arrivée : meilleur prix à la tonne du produit dans les points de vente
-- desservis par chaque marqueur (à moins de LIST_NEAR m). Renvoie { [nom du marqueur] = prix €/t }.
function ADDeliverJobs.sellPricesPerTon(ftName)
    local out = {}
    local ft = (ftName ~= nil and ftName ~= "" and g_fillTypeManager ~= nil) and g_fillTypeManager:getFillTypeIndexByName(ftName) or nil
    local d = ft ~= nil and g_fillTypeManager:getFillTypeByIndex(ft) or nil
    if d == nil then
        return out
    end
    local mass = (d.massPerLiter ~= nil and d.massPerLiter > 0) and d.massPerLiter or 0.001 -- t/L
    local markers = ADGraphManager:getMapMarkers() or {}
    for _, sp in ipairs(ADDeliverJobs.sellPoints()) do
        local price = sp.fts[ft] and sp.station.getEffectiveFillTypePrice ~= nil and safe(sp.station.getEffectiveFillTypePrice, sp.station, ft) or nil
        local x, z = ADDeliverJobs.stationPos(sp.station)
        if price ~= nil and price > 0 and x ~= nil then
            local perTon = price / mass
            for _, m in pairs(markers) do
                local wp = m ~= nil and m.name ~= nil and ADGraphManager:getWayPointById(m.id) or nil
                if wp ~= nil and dist(wp.x, wp.z, x, z) <= ADDeliverJobs.LIST_NEAR and (out[m.name] == nil or perTon > out[m.name]) then
                    out[m.name] = perTon
                end
            end
        end
    end
    return out
end

-- 245 €/t (monnaie du jeu)
function ADDeliverJobs.perTonText(v)
    local money = g_i18n ~= nil and g_i18n.formatMoney ~= nil and safe(g_i18n.formatMoney, g_i18n, v, 0, true, true) or nil
    return (money or tostring(math.floor(v + 0.5))) .. "/t"
end

-- Fenêtre d'une tâche, liste des produits : stock d'un produit (L) dans les points où l'on charge ;
-- loadName = point de départ choisi ("" = toute la ferme)
function ADDeliverJobs.stockOf(ftName, loadName, entries)
    local ft = (ftName ~= nil and ftName ~= "" and g_fillTypeManager ~= nil) and g_fillTypeManager:getFillTypeIndexByName(ftName) or nil
    local total = 0
    if ft == nil then
        return total
    end
    for _, e in ipairs(entries or {}) do
        if e.kind == "stock" and e.ft == ft and (loadName == nil or loadName == "" or nearMarker(e, loadName)) then
            total = total + (e.level or 0)
        end
    end
    return total
end

-- 12 400 L
function ADDeliverJobs.litres(n)
    local s = tostring(math.floor((n or 0) + 0.5))
    local out = s:reverse():gsub("(%d%d%d)", "%1 "):reverse()
    return (out:gsub("^ ", "")) .. " L"
end

-- point de départ : seulement les points de chargement que le joueur possède (pas ceux de la carte ou d'une autre ferme)
function ADDeliverJobs.ownedByPlayer(e)
    local p = e.placeable or (e.station ~= nil and e.station.owningPlaceable) or nil
    local owner = p ~= nil and p.getOwnerFarmId ~= nil and safe(p.getOwnerFarmId, p) or nil
    if owner == nil then
        return false
    end
    local m = g_currentMission
    local farm = m ~= nil and m.getFarmId ~= nil and safe(m.getFarmId, m) or nil
    if farm == nil or farm == 0 then
        farm = 1
    end
    return owner == farm
end

-- Fenêtre d'une tâche : marqueurs qui desservent un point (à moins de LIST_NEAR m).
-- kind = "load" (points où l'on charge : stocks) ou "deliver" (points où l'on livre : entrées + ventes) ;
-- ftName = produit de la tâche ("" = tous). Renvoie { [nom du marqueur] = "point, point" }.
function ADDeliverJobs.servedMarkers(kind, ftName, entries)
    local ft = (ftName ~= nil and ftName ~= "" and g_fillTypeManager ~= nil) and g_fillTypeManager:getFillTypeIndexByName(ftName) or nil
    local points = {}
    for _, e in ipairs(entries or {}) do
        local want = (kind == "load" and e.kind == "stock" and ADDeliverJobs.ownedByPlayer(e)) or (kind == "deliver" and e.kind == "in")
        if want and (ft == nil or entryMatches(e, ft)) then
            points[#points + 1] = { station = e.station, name = e.name }
        end
    end
    if kind == "deliver" then
        -- [FP-DEBUT livrer-silo-ferme] fosses de la ferme lues directement (sans niveau ni capacité)
        for _, fp in ipairs(ADDeliverJobs.farmUnloadPoints(ft)) do
            points[#points + 1] = fp
        end
        -- [FP-FIN livrer-silo-ferme]
        for _, sp in ipairs(ADDeliverJobs.sellPoints()) do
            if ft == nil or sp.fts[ft] then
                points[#points + 1] = sp
            end
        end
    end
    local out, seen = {}, {}
    local markers = ADGraphManager:getMapMarkers() or {}
    for _, pt in ipairs(points) do
        local x, z = ADDeliverJobs.stationPos(pt.station)
        if x ~= nil then
            for _, m in pairs(markers) do
                local wp = m ~= nil and m.name ~= nil and ADGraphManager:getWayPointById(m.id) or nil
                if wp ~= nil and dist(wp.x, wp.z, x, z) <= ADDeliverJobs.LIST_NEAR then
                    local k = m.name .. "|" .. tostring(pt.name)
                    if not seen[k] then
                        seen[k] = true
                        out[m.name] = out[m.name] ~= nil and (out[m.name] .. ", " .. tostring(pt.name)) or tostring(pt.name)
                    end
                end
            end
        end
    end
    return out
end
fpp.markerWp, fpp.dist, fpp.nearMarker, fpp.entryMatches = markerWp, dist, nearMarker, entryMatches -- [morceau]
