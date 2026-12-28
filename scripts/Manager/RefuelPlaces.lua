-- ============================================================================================================
-- FarmPilot : RefuelPlaces.lua
-- Point du réseau où aller pour chaque pompe (gazole, AdBlue...).
--
-- (28/12) Toute destination à moins de MAX_REFUEL_TRIGGER_DISTANCE d'une pompe comptait comme « point de la pompe ».
-- Dans une cour, les places où les outils sont garés sont aussi à cette distance : le tracteur partait faire le plein
-- à la place d'une coupe, sur son chemin de rangement, et restait bloqué devant elle (essai du 28/12 11:53).
--
-- Règle, pompe par pompe :
-- - la place de parking d'un véhicule ou d'un outil (réglée par le joueur) n'est pas un point de pompe ;
-- - parmi les autres destinations, une seule compte : la plus proche de la pompe ;
-- - une pompe entourée seulement de places de parking garde la plus proche (rien d'autre n'y mène).
--
-- Branché par : ADTriggerManager.getRefuelDestinations (TriggerManager.lua) ; register.lua.
-- ============================================================================================================

ADRefuelPlaces = {}

-- destinations qui sont la place de parking d'un véhicule ou d'un outil : { [numéro de la destination] = true }
function ADRefuelPlaces.parkingMarkers()
    local parked = {}
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    for _, vehicle in pairs(system ~= nil and system.vehicles or {}) do
        local park = vehicle.advd ~= nil and vehicle.advd.parkDestination or nil
        if park ~= nil and park >= 1 then
            parked[park] = true
        end
    end
    return parked
end

-- a est-il un meilleur point que b pour la même pompe ?
local function isBetter(a, b, parked)
    local parkA, parkB = parked[a.mapMarkerID] == true, parked[b.mapMarkerID] == true
    if parkA ~= parkB then
        return parkB
    end
    if a.distance ~= b.distance then
        return a.distance < b.distance
    end
    return a.mapMarkerID < b.mapMarkerID
end

-- destinations : { { mapMarkerID, refuelTrigger, distance }, ... } ; rend la même liste, un seul point par pompe
function ADRefuelPlaces.select(destinations)
    if #destinations < 2 then
        return destinations
    end
    local parked = ADRefuelPlaces.parkingMarkers()
    local best, order = {}, {}
    for _, item in ipairs(destinations) do
        local current = best[item.refuelTrigger]
        if current == nil then
            order[#order + 1] = item.refuelTrigger
        end
        if current == nil or isBetter(item, current, parked) then
            best[item.refuelTrigger] = item
        end
    end
    local kept = {}
    for _, trigger in ipairs(order) do
        local item = best[trigger]
        kept[#kept + 1] = item
        if ADTraces ~= nil then -- traces privées
            local marker = ADGraphManager:getMapMarkerById(item.mapMarkerID)
            ADTraces.log("[AD-Refuel] pompe %d : point « %s » à %.1f m%s", #kept, tostring(marker ~= nil and marker.name or "?"), item.distance,
                parked[item.mapMarkerID] and ", place de parking, aucun autre point" or "")
        end
    end
    return kept
end
