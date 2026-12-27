-- [morceau] Places : lieux de vidage et destinations. Suite de AutonomousUnloaderAutoPick.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADUnloaderAutoPick = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousUnloaderAutoPick -- [morceau]
local trace, safe, nameOf, farmOf, markerPos, dist = fpp.trace, fpp.safe, fpp.nameOf, fpp.farmOf, fpp.markerPos, fpp.dist -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Déchargements qui prennent le produit (2e destination)
-- ------------------------------------------------------------------------------------------------------------
local function toolTypeDischarge()
    if ToolType ~= nil then
        return ToolType.DISCHARGEABLE or ToolType.UNDEFINED
    end
    return nil
end

local function placeableOf(station)
    return station ~= nil and (station.owningPlaceable or station.placeable) or nil
end

-- silo de la ferme (pas une production, une étable ni un point de vente)
local function isFarmSilo(station, farmId)
    local p = placeableOf(station)
    if p == nil or (p.spec_silo == nil and p.spec_siloExtension == nil) then
        return false
    end
    local owner = farmOf(p)
    return owner == nil or owner == farmId
end

local function triggerTakes(trigger, station, ft, farmId)
    if trigger == nil then
        return false
    end
    if trigger.getIsFillTypeAllowed ~= nil then
        if not safe(trigger.getIsFillTypeAllowed, trigger, ft) then
            return false
        end
    elseif trigger.fillTypes ~= nil and not trigger.fillTypes[ft] then
        return false
    end
    local tt = toolTypeDischarge()
    if tt ~= nil and trigger.getIsToolTypeAllowed ~= nil and not safe(trigger.getIsToolTypeAllowed, trigger, tt) then
        return false
    end
    if station.getIsFillAllowedFromFarm ~= nil and not safe(station.getIsFillAllowedFromFarm, station, farmId) then
        return false
    end
    return true
end

local function triggerPos(trigger)
    if ADTriggerManager ~= nil and ADTriggerManager.getTriggerPos ~= nil then
        local x, _, z = safe(ADTriggerManager.getTriggerPos, trigger)
        if x ~= nil and (x ~= 0 or z ~= 0) then
            return x, z
        end
    end
    return nil
end

-- { kind = "stock" | "sell" | "other", name, price, points = { {x, z} } } : tous les déchargements qui prennent ft
function ADUnloaderAutoPick.placesFor(ft, farmId)
    local places = {}
    local storage = g_currentMission ~= nil and g_currentMission.storageSystem or nil
    local stations = storage ~= nil and storage.getUnloadingStations ~= nil and safe(storage.getUnloadingStations, storage) or nil
    for _, station in pairs(stations or {}) do
        local isSell = SellingStation ~= nil and station.isa ~= nil and safe(station.isa, station, SellingStation) == true
        local usable = true
        local kind = "other"
        if isSell then
            kind = "sell"
            usable = station.isSellingPoint ~= false and not station.hideFromPricesMenu
        elseif isFarmSilo(station, farmId) then
            kind = "stock"
        end
        if usable and kind ~= "sell" and station.getFreeCapacity ~= nil then
            local free = safe(station.getFreeCapacity, station, ft, farmId)
            usable = free == nil or free > ADUnloaderAutoPick.MIN_LITERS
        end
        if usable then
            local points = {}
            for _, trigger in pairs(station.unloadTriggers or {}) do
                if triggerTakes(trigger, station, ft, farmId) then
                    local x, z = triggerPos(trigger)
                    if x ~= nil then
                        points[#points + 1] = { x = x, z = z }
                    end
                end
            end
            if #points > 0 then
                local price = 0
                if isSell and station.getEffectiveFillTypePrice ~= nil then
                    price = safe(station.getEffectiveFillTypePrice, station, ft) or 0
                end
                local name = station.getName ~= nil and safe(station.getName, station) or nil
                places[#places + 1] = { kind = kind, name = tostring(name or kind), price = price, points = points }
            end
        end
    end
    -- silos couloirs (ensilage) : ceux du jeu (la liste réunie d'AutoDrive n'a pas leurs produits)
    if ADTriggerManager ~= nil and ADTriggerManager.getBunkerSilos ~= nil then
        local joined = safe(ADTriggerManager.getBunkerSilos) -- charge les listes si besoin
        for _, b in pairs(ADTriggerManager.bunkerSilos or joined or {}) do
            local area = b.bunkerSiloArea
            local owner = farmOf(b)
            local open = BunkerSilo == nil or BunkerSilo.STATE_FILL == nil or b.state == nil or b.state == BunkerSilo.STATE_FILL
            if area ~= nil and area.sx ~= nil and b.acceptedFillTypes ~= nil and b.acceptedFillTypes[ft] and open
                and (owner == nil or owner == 0 or owner == farmId) then
                local ex, ez = area.wx + area.hx - area.sx, area.wz + area.hz - area.sz
                local points = {
                    { x = area.sx, z = area.sz }, { x = area.wx, z = area.wz }, { x = area.hx, z = area.hz }, { x = ex, z = ez },
                    { x = (area.sx + ex) / 2, z = (area.sz + ez) / 2 }
                }
                places[#places + 1] = { kind = "stock", name = "silo couloir", price = 0, points = points }
            end
        end
    end
    return places
end

-- marqueurs du réseau avec leur position
local function markerList()
    local list = {}
    for _, m in pairs(ADGraphManager:getMapMarkers() or {}) do
        local x, z = markerPos(m)
        if x ~= nil then
            list[#list + 1] = { marker = m, x = x, z = z }
        end
    end
    return list
end

-- marqueur du réseau le plus proche d'un déchargement (à moins de PLACE_RADIUS m), ou nil
local function markerAtPlace(place, markers)
    local best, bestD = nil, ADUnloaderAutoPick.PLACE_RADIUS
    for _, p in ipairs(place.points) do
        for _, e in ipairs(markers) do
            local d = dist(p.x, p.z, e.x, e.z)
            if d <= bestD then
                best, bestD = e.marker, d
            end
        end
    end
    return best
end

-- un déchargement près de ce marqueur prend le produit : la place, sinon nil
function ADUnloaderAutoPick.placeAtMarker(marker, places)
    local mx, mz = markerPos(marker)
    if mx == nil then
        return nil
    end
    for _, place in ipairs(places) do
        for _, p in ipairs(place.points) do
            if dist(p.x, p.z, mx, mz) <= ADUnloaderAutoPick.PLACE_RADIUS then
                return place
            end
        end
    end
    return nil
end

-- destination de la ferme : { places, stock = { marker, place } ou nil, sale = { marker, place } ou nil }
function ADUnloaderAutoPick.destinations(ft, farmId, fx, fz)
    local places = ADUnloaderAutoPick.placesFor(ft, farmId)
    local out = { places = places }
    if #places == 0 then
        return out
    end
    local markers = markerList()
    local stockD = math.huge
    for _, place in ipairs(places) do
        local marker = markerAtPlace(place, markers)
        if marker ~= nil then
            local mx, mz = markerPos(marker)
            local d = dist(fx, fz, mx, mz)
            if place.kind == "stock" then
                if d < stockD then
                    out.stock, stockD = { marker = marker, place = place }, d
                end
            elseif place.kind == "sell" then
                local best = out.sale
                if best == nil or place.price > best.place.price + 0.0001
                    or (math.abs(place.price - best.place.price) <= 0.0001 and d < best.d) then
                    out.sale = { marker = marker, place = place, d = d }
                end
            end
        end
    end
    return out
end

-- 2e destination de ce tracteur ; nil si rien
-- (16/11) le stockage de la ferme passe avant l'extérieur : la sienne si c'est un stockage de la ferme ; sinon le
-- stockage de la ferme le plus près du champ ; sinon la sienne (vente, production...) ; sinon le meilleur prix
local function destinationFor(v, dests)
    local own = v.ad.stateModule:getSecondMarker()
    local ownPlace = own ~= nil and ADUnloaderAutoPick.placeAtMarker(own, dests.places) or nil
    if ownPlace ~= nil and ownPlace.kind == "stock" then
        return own, "la sienne (stock)"
    end
    if dests.stock ~= nil then
        if ownPlace ~= nil then
            trace("%s : sa destination « %s » (%s) laissée, le stockage de la ferme passe avant", nameOf(v), tostring(own.name), ownPlace.kind)
        end
        return dests.stock.marker, "stockage de la ferme"
    end
    if ownPlace ~= nil then
        return own, "la sienne (" .. ownPlace.kind .. ", pas de stockage de la ferme qui le prend)"
    end
    if dests.sale ~= nil then
        return dests.sale.marker, string.format("meilleur prix (%s)", dests.sale.place.name)
    end
    return nil
end
fpp.destinationFor = destinationFor -- [morceau]
