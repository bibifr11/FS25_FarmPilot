-- ============================================================================================================
-- FarmPilot : PathFinderModuleField.lua
-- Complément de PathFinderModule (recherche de trajet d'AutoDrive d'origine) : le champ.
-- - Sortie de champ : un véhicule sur un champ rejoint le réseau par une destination (en mode moissonneuse, le
--   champ réglé en 1re destination ; sinon la destination la plus proche, à 500 m au plus, qui mène à la cible,
--   celles du champ où il est d'abord), jamais par un point au-delà de la culture ou sur un autre champ.
-- - Contours des champs de la carte et sol de champ relié : deux champs ne comptent pour un que si leur sol se
--   touche (une bande d'herbe ou une route entre eux les sépare).
-- - Restriction au champ d'une position : normal = seulement sur le champ ; strict = partout sauf sur un autre
--   champ (l'herbe et les bas-côtés restent permis), côtés du train compris.
-- - Réglages stricts posés au départ de chaque trajet.
-- - (17/11) Moissonneuse avec sa barre montée (pose de la barre sur la remorque) : le trajet reste sur son champ,
--   barre comprise, réglage strict ou non (isHeaderOffField).
--
-- Règle : les réglages « strict » (rester sur le champ, éviter la culture) ne sont jamais levés par les modes de
-- secours d'AutoDrive, quel que soit le trajet ; le champ est reconnu par son contour sur la carte (un champ peut
-- s'étendre sur plusieurs parcelles) et par le sol relié au départ et à l'arrivée.
--
-- Branché par PathFinderModule.lua : startPathPlanningToNetwork (getFieldExitStart), startPathPlanningTo
-- (setupStrictChecks), isDriveableAstar / isDriveableDubins (isFieldPositionAllowed), smoothResultingPPPath_Refined
-- (isShortcutOffField). Aussi utilisé par FieldParkModule.lua et FollowCombineTask.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Sortie de champ par une destination du réseau
-- ------------------------------------------------------------------------------------------------------------
PathFinderModule.FIELD_EXIT_MAX_DISTANCE = 500 -- m, field point of the harvester mode used to leave the field

-- a vehicle on a field leaves it by a destination of the network instead of the closest point, which can
-- be past the crop or on another field: in harvester mode the field set as first destination, otherwise
-- the closest destination (up to FIELD_EXIT_MAX_DISTANCE) that leads to the target
function PathFinderModule:getFieldExitWayPoint(destinationId)
    local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
    if not AutoDrive.checkIsOnField(x, y, z) then
        return nil
    end
    local function leadsToDestination(wayPointId)
        local wayPoint = wayPointId ~= nil and ADGraphManager:getWayPointById(wayPointId) or nil
        if wayPoint == nil then
            return nil
        end
        local distance = MathUtil.vector2Length(wayPoint.x - x, wayPoint.z - z)
        if distance > PathFinderModule.FIELD_EXIT_MAX_DISTANCE then
            return nil
        end
        if wayPointId == destinationId then
            return nil
        end
        local route = ADGraphManager:pathFromTo(wayPointId, destinationId, nil, self.vehicle)
        if route == nil or #route < 2 then
            return nil
        end
        return distance
    end
    local stateModule = self.vehicle.ad.stateModule
    if stateModule:getMode() == AutoDrive.MODE_UNLOAD then
        local fieldWayPointId = stateModule:getFirstWayPoint()
        if leadsToDestination(fieldWayPointId) ~= nil then
            return fieldWayPointId
        end
        -- (27/11, benne sortie sur le champ 89 à côté de la moissonneuse, trajet vers « Champ 80 ») la destination est
        -- le point du champ lui-même : il était écarté et la benne partait par « Champ 103 », 190 m à travers les
        -- champs voisins, puis revenait par la route. Sortie par le point du réseau juste avant lui (dernier bout de
        -- route vers le point du champ), le plus près du véhicule
        if fieldWayPointId ~= nil and fieldWayPointId == destinationId then
            local target = ADGraphManager:getWayPointById(destinationId)
            local best, bestDistance = nil, math.huge
            for _, inId in pairs(target ~= nil and target.incoming or {}) do
                local distance = leadsToDestination(inId)
                if distance ~= nil and distance < bestDistance then
                    best, bestDistance = inId, distance
                end
            end
            if best ~= nil then
                return best
            end
        end
    end
    -- closest destinations first, the route search only runs until one leads to the target
    local markers = {}
    for _, marker in pairs(ADGraphManager:getMapMarkers()) do
        local wayPoint = marker.id ~= nil and ADGraphManager:getWayPointById(marker.id) or nil
        if wayPoint ~= nil then
            local distance = MathUtil.vector2Length(wayPoint.x - x, wayPoint.z - z)
            if distance <= PathFinderModule.FIELD_EXIT_MAX_DISTANCE then
                table.insert(markers, {id = marker.id, distance = distance, x = wayPoint.x, z = wayPoint.z})
            end
        end
    end
    -- destinations of the field the vehicle is on come first (their point is often just off the field edge)
    local area = PathFinderModule.getConnectedFieldArea(x, z)
    if area ~= nil then
        for _, marker in ipairs(markers) do
            marker.sameField = PathFinderModule.isNearFieldArea(area, marker.x, marker.z)
        end
    end
    table.sort(markers, function(a, b)
        if a.sameField ~= b.sameField then
            return a.sameField == true
        end
        return a.distance < b.distance
    end)
    for _, marker in ipairs(markers) do
        -- never a destination lying on a neighbouring field
        local onOtherField = not marker.sameField and AutoDrive.checkIsOnField(marker.x, 0, marker.z)
        if not onOtherField and leadsToDestination(marker.id) ~= nil then
            return marker.id
        end
    end
    return nil
end

-- accroche de startPathPlanningToNetwork : départ du trajet = la destination par laquelle le véhicule sort du champ
function PathFinderModule:getFieldExitStart(destinationId, closest)
    local fieldExit = self:getFieldExitWayPoint(destinationId)
    if fieldExit ~= nil then
        local exitMarker = ADGraphManager:getMapMarkerByWayPointId(fieldExit)
        print(string.format("[AD-Exit] %s: leaving the field by the destination point %s (%s) first", tostring(self.vehicle:getName()), tostring(fieldExit), exitMarker ~= nil and tostring(exitMarker.name) or "field"))
        closest = fieldExit
    end
    return closest
end

-- ------------------------------------------------------------------------------------------------------------
-- Contours des champs de la carte
-- ------------------------------------------------------------------------------------------------------------
-- field outlines of the map, with a bounding box each, read once
function PathFinderModule.getFieldOutlines()
    if PathFinderModule.fieldOutlines ~= nil then
        return PathFinderModule.fieldOutlines
    end
    local outlines = {}
    if g_fieldManager ~= nil and g_fieldManager.fields ~= nil and FieldPointGenerator ~= nil then
        for _, field in pairs(g_fieldManager.fields) do
            local points = FieldPointGenerator:getFieldWorldPoints(field)
            if points ~= nil and #points >= 3 then
                local outline = {field = field, points = points, minX = math.huge, maxX = -math.huge, minZ = math.huge, maxZ = -math.huge}
                for _, p in ipairs(points) do
                    outline.minX = math.min(outline.minX, p.x)
                    outline.maxX = math.max(outline.maxX, p.x)
                    outline.minZ = math.min(outline.minZ, p.z)
                    outline.maxZ = math.max(outline.maxZ, p.z)
                end
                table.insert(outlines, outline)
            end
        end
    end
    if #outlines > 0 then
        PathFinderModule.fieldOutlines = outlines
    end
    return outlines
end

-- field whose outline contains the position, nil if none
function PathFinderModule.getFieldAtPosition(x, z)
    for _, outline in ipairs(PathFinderModule.getFieldOutlines()) do
        if x >= outline.minX and x <= outline.maxX and z >= outline.minZ and z <= outline.maxZ then
            local inside = false
            local points = outline.points
            local j = #points
            for i = 1, #points do
                local pi, pj = points[i], points[j]
                if ((pi.z > z) ~= (pj.z > z)) and (x < (pj.x - pi.x) * (z - pi.z) / (pj.z - pi.z) + pi.x) then
                    inside = not inside
                end
                j = i
            end
            if inside then
                return outline.field
            end
        end
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Sol de champ relié (deux champs ne comptent pour un que si leur sol se touche)
-- ------------------------------------------------------------------------------------------------------------
-- connected field ground: flood fill of the on-field samples around a position. Two fields count as one
-- only if their ground touches, a grass strip or a road between them splits them
PathFinderModule.FIELD_AREA_STEP = 4
PathFinderModule.FIELD_AREA_MAX_SAMPLES = 60000
PathFinderModule.FIELD_AREA_CACHE_TIME = 600000
PathFinderModule.fieldAreaCache = {}

function PathFinderModule.getFieldAreaKey(ix, iz)
    return (ix + 50000) * 100000 + (iz + 50000)
end

function PathFinderModule.isInFieldArea(area, x, z)
    local step = PathFinderModule.FIELD_AREA_STEP
    local ix, iz = math.floor(x / step + 0.5), math.floor(z / step + 0.5)
    if area.cells[PathFinderModule.getFieldAreaKey(ix, iz)] then
        return true
    end
    -- position on the field edge, the nearest sample is off the field: look at the samples around it
    if not AutoDrive.checkIsOnField(ix * step, 0, iz * step) then
        for dx = -1, 1 do
            for dz = -1, 1 do
                if area.cells[PathFinderModule.getFieldAreaKey(ix + dx, iz + dz)] then
                    return true
                end
            end
        end
    end
    return false
end

PathFinderModule.FIELD_EDGE_DISTANCE = 12 -- m, a point this close to the field ground belongs to the field

function PathFinderModule.isNearFieldArea(area, x, z)
    local step = PathFinderModule.FIELD_AREA_STEP
    local range = math.ceil(PathFinderModule.FIELD_EDGE_DISTANCE / step)
    local ix, iz = math.floor(x / step + 0.5), math.floor(z / step + 0.5)
    for dx = -range, range do
        for dz = -range, range do
            if (dx * dx + dz * dz) * step * step <= PathFinderModule.FIELD_EDGE_DISTANCE ^ 2 and area.cells[PathFinderModule.getFieldAreaKey(ix + dx, iz + dz)] then
                return true
            end
        end
    end
    return false
end

function PathFinderModule.getConnectedFieldArea(x, z)
    local step = PathFinderModule.FIELD_AREA_STEP
    local getKey = PathFinderModule.getFieldAreaKey
    local sx, sz = math.floor(x / step + 0.5), math.floor(z / step + 0.5)
    local seedX, seedZ
    for r = 0, 2 do
        for dx = -r, r do
            for dz = -r, r do
                if seedX == nil and math.max(math.abs(dx), math.abs(dz)) == r and AutoDrive.checkIsOnField((sx + dx) * step, 0, (sz + dz) * step) then
                    seedX, seedZ = sx + dx, sz + dz
                end
            end
        end
        if seedX ~= nil then
            break
        end
    end
    if seedX == nil then
        return nil
    end
    local seedKey = getKey(seedX, seedZ)
    local now = g_time or 0
    local cache = PathFinderModule.fieldAreaCache
    for i = #cache, 1, -1 do
        if now - cache[i].time > PathFinderModule.FIELD_AREA_CACHE_TIME or now < cache[i].time then
            table.remove(cache, i)
        elseif cache[i].cells[seedKey] then
            return cache[i]
        end
    end
    local area = {cells = {}, count = 0, capped = false, time = now}
    local visited = {[seedKey] = true}
    local queue = {seedX, seedZ}
    local head = 1
    while head < #queue do
        local ix, iz = queue[head], queue[head + 1]
        head = head + 2
        area.cells[getKey(ix, iz)] = true
        area.count = area.count + 1
        if area.count >= PathFinderModule.FIELD_AREA_MAX_SAMPLES then
            area.capped = true
            break
        end
        for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do
            local nx, nz = ix + d[1], iz + d[2]
            local key = getKey(nx, nz)
            if not visited[key] then
                visited[key] = true
                if AutoDrive.checkIsOnField(nx * step, 0, nz * step) then
                    table.insert(queue, nx)
                    table.insert(queue, nz)
                end
            end
        end
    end
    table.insert(cache, area)
    if #cache > 8 then
        table.remove(cache, 1)
    end
    return area
end

-- ------------------------------------------------------------------------------------------------------------
-- Restriction au champ d'une position (normal et strict)
-- ------------------------------------------------------------------------------------------------------------
-- field restriction for one position: normal mode = only on a field, strict mode = anywhere but on another field
PathFinderModule.OFF_FIELD_NEAR_ENDS = 12
PathFinderModule.OFF_FIELD_MAX_DISTANCE = 8

-- (16/11, champ 52) sortie d'une benne de moissonneuse pleine : le trajet reste dans le champ, demi-tour compris ;
-- l'herbe et les chemins du bord seulement près du départ et de l'arrivée. Pas de trajet ainsi : ExitFieldTask
-- refait le calcul avec l'herbe du bord (règle du 15/11), voir ExitFieldTaskExitPoints.lua
PathFinderModule.STAY_ON_FIELD_TARGET = 25

function PathFinderModule:isOffFieldRefusedToStay(x, z)
    if not self.stayOnField then
        return false
    end
    if self.startX ~= nil and MathUtil.vector2Length(x - self.startX, z - self.startZ) < PathFinderModule.OFF_FIELD_NEAR_ENDS then
        return false
    end
    if self.target ~= nil and MathUtil.vector2Length(x - self.target.x, z - self.target.z) < PathFinderModule.STAY_ON_FIELD_TARGET then
        return false
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (17/11) Moissonneuse avec sa barre montée : jamais hors du champ, barre comprise
-- ------------------------------------------------------------------------------------------------------------
-- Champ 5 (1.1.2.1) : pour poser la barre, la Lexion allait au point d'approche de la remorque par une courbe
-- directe ; en strict l'herbe et les chemins du bord sont permis (règle des bennes du 15/11), la courbe est sortie du
-- champ et l'a menée à pleine vitesse dans la haie (buissons sans collision). Règle : une moissonneuse ne quitte
-- jamais un champ avec la coupe montée.
-- self.headerOnField = { half = demi-largeur de la barre (m), ahead = m entre le véhicule et l'avant de la barre },
-- posé par l'appelant après reset() (HeaderDropTask.lua). Refusé : le centre hors du champ, un point du champ à
-- moins d'une demi-largeur de barre du bord (la barre dépasserait de côté), et quand le cap est connu (grille, courbe
-- directe) l'avant de la barre et ses deux bouts hors du champ. Près du départ (OFF_FIELD_NEAR_ENDS) : la barre n'est
-- pas contrôlée (la moissonneuse est où elle est), le centre non plus si elle part de hors du champ (elle y revient).
function PathFinderModule:isHeaderOffField(x, z, isOnField, dirX, dirZ)
    local h = self.headerOnField
    if h == nil then
        return false
    end
    if isOnField == nil then
        isOnField = PathFinderModule.getMapOnFieldAt(x, z)
    end
    if self.headerStartX ~= nil and MathUtil.vector2Length(x - self.headerStartX, z - self.headerStartZ) < PathFinderModule.OFF_FIELD_NEAR_ENDS then
        return self.headerStartOnField == true and not isOnField
    end
    if not isOnField then
        return true
    end
    local r = h.half or 0
    if r > 0 then
        for i = 0, 7 do
            local a = i * math.pi / 4
            if not PathFinderModule.getMapOnFieldAt(x + math.cos(a) * r, z + math.sin(a) * r) then
                return true
            end
        end
    end
    if dirX ~= nil and dirZ ~= nil and (dirX ~= 0 or dirZ ~= 0) then
        local len = MathUtil.vector2Length(dirX, dirZ)
        dirX, dirZ = dirX / len, dirZ / len
        local fx, fz = x + dirX * (h.ahead or 0), z + dirZ * (h.ahead or 0)
        for _, s in ipairs({ -1, 0, 1 }) do
            if not PathFinderModule.getMapOnFieldAt(fx + dirZ * s * r, fz - dirX * s * r) then
                return true
            end
        end
    end
    return false
end

function PathFinderModule:isFieldPositionAllowed(x, z, isOnField)
    if isOnField == nil then
        isOnField = PathFinderModule.getMapOnFieldAt(x, z)
    end
    if self.headerOnField ~= nil and self:isHeaderOffField(x, z, isOnField) then
        return false -- (17/11) moissonneuse avec sa barre : jamais hors du champ
    end
    if not isOnField and self.stayOnField and PathFinderModule.isOffFieldRefusedToStay(self, x, z) then
        return false
    end
    if not self.strictField then
        return isOnField or self.parkOnGrass == true
    end
    if not isOnField and self.parkOnGrass then
        -- forage harvester, full unloader parking aside: the grass beside the field is allowed (obstacles checked)
        return true
    end
    -- (24/11) appelée aussi avec une simple table de règles (FieldParkModulePath.lua, chemin vers une place) : pas de méthode sur self
    if not isOnField and PathFinderModule.isOffOwnFieldBorder(self, x, z) then
        return false -- (22/11) benne vers la moissonneuse : jamais au-delà de 3 m du champ de la moissonneuse (haie)
    end
    if not isOnField then
        -- (15/11) strict = partout sauf sur un autre champ : l'herbe, les chemins de terre et les bas-côtés autour du
        -- champ restent permis sur tout le trajet (les obstacles sont contrôlés comme ailleurs). Plus de cercle de
        -- 12 m autour du départ et de l'arrivée : la benne arrêtée sur le chemin du champ 58 y était enfermée.
        return true
    end
    -- the unloader may stand at the entrance on ground taken for another field: the first meters from where it
    -- stands are never refused for another field
    if self.startX ~= nil and MathUtil.vector2Length(x - self.startX, z - self.startZ) < PathFinderModule.OFF_FIELD_NEAR_ENDS then
        return true
    end
    -- (22/11) numéro de champ du jeu : un sol d'un autre numéro que celui de la moissonneuse (benne) ou du départ et
    -- de l'arrivée est toujours refusé, même si les sols se touchent
    if self.allowedFieldIds ~= nil and next(self.allowedFieldIds) ~= nil and ADUnloaderOtherField ~= nil then
        local id = ADUnloaderOtherField.fieldIdAt(x, z)
        if id ~= nil and not self.allowedFieldIds[id] then
            return false
        end
    end
    if self.allowedAreas ~= nil and next(self.allowedAreas) ~= nil then
        local capped = false
        for area, _ in pairs(self.allowedAreas) do
            if PathFinderModule.isInFieldArea(area, x, z) then
                return true
            end
            capped = capped or area.capped
        end
        if not capped then
            return false
        end
    end
    if self.allowedFields ~= nil and next(self.allowedFields) ~= nil then
        local field = PathFinderModule.getFieldAtPosition(x, z)
        if field ~= nil then
            return self.allowedFields[field] == true
        end
        -- cultivated ground outside every field outline: allowed if it lies on one of our farmlands
    end
    return self.allowedFarmlands ~= nil and self.allowedFarmlands[g_farmlandManager:getFarmlandIdAtWorldPosition(x, z)] == true
end

-- (22/11) champ 56 : en allant à la moissonneuse, la benne est sortie dans la haie et s'y est coincée. Trajet vers la
-- moissonneuse (goingToPipe / goingToCombine), champ de la moissonneuse connu par son numéro : un point hors du sol de
-- champ n'est permis qu'à BORDER_GRASS m au plus de ce champ (comme la place sous la goulotte), sauf près du départ.
-- (23/11, champ 27) 3 -> 6 m : la bande d'herbe entre la haie et le maïs était coupée à 3 m, plus assez large pour le
-- train ; 6 m comme la bordure permise du plan (FieldPlanBorder.lua), les obstacles restent contrôlés
PathFinderModule.OWN_FIELD_BORDER_GRASS = 6 -- m
PathFinderModule.OWN_FIELD_NEAR_START = 30 -- m autour du départ : règle levée (virages d'entrée, train de 20 m)
function PathFinderModule:isOffOwnFieldBorder(x, z)
    if not (self.goingToPipe or self.goingToCombine) or self.combineFieldId == nil or ADUnloaderOtherField == nil then
        return false
    end
    -- (22/11 16h57, champ 27) benne partie de l'herbe de l'entrée : la règle bloquait ses virages pour entrer dans le
    -- champ (« pas de trajet »). Elle ne vaut que pour une benne qui part du champ (poursuite, haie du champ 56)
    if self.startIsOnField ~= true then
        return false
    end
    -- (22/11 16h57) tracteur au bord, remorque encore sur l'herbe de l'entrée : 30 m autour du départ toujours permis
    if self.startX ~= nil and MathUtil.vector2Length(x - self.startX, z - self.startZ) < PathFinderModule.OWN_FIELD_NEAR_START then
        return false
    end
    for d = 1, PathFinderModule.OWN_FIELD_BORDER_GRASS do
        for k = 0, 7 do
            local a = k * math.pi / 4
            local px, pz = x + math.cos(a) * d, z + math.sin(a) * d
            if AutoDrive.checkIsOnField(px, 0, pz) and ADUnloaderOtherField.fieldIdAt(px, pz) == self.combineFieldId then
                return false
            end
        end
    end
    return true
end

-- side of the train along the field border (strict): the grass beside the field is allowed, only the ground of another field is refused,
-- the centre line of the route is checked by isFieldPositionAllowed. Returns allowed, onOtherField
function PathFinderModule:isTrainSideAllowed(x, z)
    local isOnField = PathFinderModule.getMapOnFieldAt(x, z)
    if self.headerOnField ~= nil and not isOnField then
        return not self:isHeaderOffField(x, z, false), false -- (17/11) barre montée : pas d'herbe du bord (sauf près du départ hors du champ)
    end
    if not isOnField and self.stayOnField and PathFinderModule.isOffFieldRefusedToStay(self, x, z) then
        return false, false -- (16/11) sortie de la benne : pas de côté du train sur l'herbe en tournant
    end
    if self.strictField and not isOnField then
        return not self:isOffOwnFieldBorder(x, z), false -- (22/11) benne vers la moissonneuse : 3 m d'herbe au plus
    end
    return self:isFieldPositionAllowed(x, z, isOnField), isOnField
end

-- [FP-DEBUT Sortie-culture-pulve 1.6.7.0]
-- ------------------------------------------------------------------------------------------------------------
-- Épandeur, pulvé, automoteur : sortie du champ par-dessus la culture
-- ------------------------------------------------------------------------------------------------------------
-- exception à « ne pas traverser la culture » : un outil qui travaille par-dessus la culture (spec_sprayer :
-- épandeur, pulvé, automoteur) peut rouler sur la culture du champ où il est, seulement pour en sortir
-- (trajet de sortie seulement : départ sur le champ, cible hors champ ou au bord de ce même champ)
function PathFinderModule.hasCropCrossingTool(vehicle)
    local vehicles = vehicle.getChildVehicles ~= nil and vehicle:getChildVehicles() or {vehicle}
    for _, v in pairs(vehicles) do
        if v.spec_sprayer ~= nil and v.spec_sowingMachine == nil then
            return true
        end
    end
    return false
end

function PathFinderModule.isNearFieldEdge(x, z)
    local d = PathFinderModule.FIELD_EDGE_DISTANCE
    for k = 0, 15 do
        local a = k * math.pi / 8
        for _, r in ipairs({d * 0.5, d}) do
            if not AutoDrive.checkIsOnField(x + math.cos(a) * r, 0, z + math.sin(a) * r) then
                return true
            end
        end
    end
    return false
end

function PathFinderModule:allowOwnFieldCropForSprayer(vehicleWorldX, vehicleWorldZ, targetX, targetZ)
    self.sprayerFieldExit = false
    local exitTrip = self.fieldExitTrip == true -- posé par les seuls trajets de sortie (réseau, points de sortie)
    self.fieldExitTrip = nil
    if not exitTrip or not self.avoidFruitSetting or not self.startIsOnField or self.vehicle == nil then
        return
    end
    if not PathFinderModule.hasCropCrossingTool(self.vehicle) then
        return
    end
    local area = PathFinderModule.getConnectedFieldArea(vehicleWorldX, vehicleWorldZ)
    if area == nil then
        return
    end
    if self.endIsOnField then
        -- vraie sortie seulement : cible sur le bord de ce champ (hors champ à moins de FIELD_EDGE_DISTANCE) ;
        -- une cible à l'intérieur du champ (approche, reprise, retour) ou sur un autre champ garde la culture évitée
        if not PathFinderModule.isInFieldArea(area, targetX, targetZ) or not PathFinderModule.isNearFieldEdge(targetX, targetZ) then
            return
        end
    end
    self.sprayerFieldExit = true
    self.avoidFruitSetting = false
    print(string.format("[AD-Fin] %s: epandeur/pulve/automoteur, sortie du champ : culture du champ permise (cible %.0f,%.0f)", tostring(self.vehicle:getName()), targetX, targetZ))
end
-- [FP-FIN Sortie-culture-pulve 1.6.7.0]

-- ------------------------------------------------------------------------------------------------------------
-- Réglages stricts au départ d'un trajet
-- ------------------------------------------------------------------------------------------------------------
-- accroche de startPathPlanningTo (après le réglage avoidFruit)
function PathFinderModule:setupStrictChecks(vehicleWorldX, vehicleWorldZ, targetX, targetZ)
    -- [FP-DEBUT Sortie-culture-pulve 1.6.7.0]
    self:allowOwnFieldCropForSprayer(vehicleWorldX, vehicleWorldZ, targetX, targetZ)
    -- [FP-FIN Sortie-culture-pulve 1.6.7.0]
    -- strict settings are never dropped by the fallback modes, whatever the trip
    self.strictField = AutoDrive.getSetting("restrictToField", self.vehicle) == "strict"
    self.combineFieldId = nil -- (22/11) posé plus bas en strict, benne de moissonneuse
    self.strictFruit = self.avoidFruitSetting == "strict"
    if self.allowCrop then
        -- crop avoided first, crossed only by the fallback (the caller lifts noFallback)
        self.strictFruit = false
    end
    if self.strictField then
        -- strict: never drive on another field, wherever the trip starts or ends. Ground that is not a field (grass, verges) stays allowed
        self.restrictToField = true
        -- the field is identified by the map's field outline, a field can lie on several farmlands
        self.allowedFields = {}
        self.allowedFarmlands = {}
        for _, pos in ipairs({{x = vehicleWorldX, z = vehicleWorldZ, onField = self.startIsOnField}, {x = targetX, z = targetZ, onField = self.endIsOnField}}) do
            if pos.onField then
                local field = PathFinderModule.getFieldAtPosition(pos.x, pos.z)
                if field ~= nil then
                    self.allowedFields[field] = true
                end
                self.allowedFarmlands[g_farmlandManager:getFarmlandIdAtWorldPosition(pos.x, pos.z)] = true
            end
        end
        -- (22/11) numéros de champ du jeu permis : benne de moissonneuse = le champ de la moissonneuse seul ;
        -- sinon ceux du départ et de l'arrivée
        self.allowedFieldIds = {}
        if ADUnloaderOtherField ~= nil and ADUnloaderOtherField.fieldIdAt ~= nil then
            local mode = self.vehicle ~= nil and self.vehicle.ad ~= nil and self.vehicle.ad.modes ~= nil and self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
            local combine = mode ~= nil and self.vehicle.ad.stateModule:getMode() == AutoDrive.MODE_UNLOAD and mode.combine or nil
            local cid = nil
            if combine ~= nil and combine.components ~= nil then
                local cx, _, cz = getWorldTranslation(combine.components[1].node)
                cid = ADUnloaderOtherField.fieldIdAt(cx, cz)
            end
            self.combineFieldId = cid
            if cid ~= nil then
                self.allowedFieldIds[cid] = true
            else
                for _, pos in ipairs({{x = vehicleWorldX, z = vehicleWorldZ, onField = self.startIsOnField}, {x = targetX, z = targetZ, onField = self.endIsOnField}}) do
                    if pos.onField then
                        local id = ADUnloaderOtherField.fieldIdAt(pos.x, pos.z)
                        if id ~= nil then
                            self.allowedFieldIds[id] = true
                        end
                    end
                end
            end
        end
        -- the field ground actually connected to the start and to the target, outlines and farmlands do not always match the worked field
        self.allowedAreas = {}
        for _, pos in ipairs({{x = vehicleWorldX, z = vehicleWorldZ}, {x = targetX, z = targetZ}}) do
            local area = PathFinderModule.getConnectedFieldArea(pos.x, pos.z)
            if area ~= nil then
                self.allowedAreas[area] = true
                PathFinderModule.debugMsg(self.vehicle, "PFM:startPathPlanningTo strict field area xz %.1f,%.1f samples %d capped %s", pos.x, pos.z, area.count, tostring(area.capped))
            end
        end
    end
    if self.headerOnField ~= nil then
        -- (17/11) moissonneuse avec sa barre : le champ est contrôlé sur tout le trajet, réglage strict ou non
        self.restrictToField = true
        self.headerStartX, self.headerStartZ = vehicleWorldX, vehicleWorldZ
        self.headerStartOnField = PathFinderModule.getMapOnFieldAt(vehicleWorldX, vehicleWorldZ) == true
        self.headerRefusals = 0
    end
    self.islandCache = {}
    self.strictFruitRefusals = 0
    self.mapReadsAtStart = PathFinderModule.fieldMapReads
    PathFinderModule.searchCells = {}
end

-- ------------------------------------------------------------------------------------------------------------
-- Raccourci du lissage : rester sur le champ
-- ------------------------------------------------------------------------------------------------------------
-- accroche de smoothResultingPPPath_Refined (restrictToField) : true = le raccourci sort du champ
function PathFinderModule:isShortcutOffField(node, vectorX, vectorZ, leftAngle)
    local hasCollision = false
    local halfWidth = (self.trainHalfWidth or 3) - self:getTrainMargin()
    local sideX, sideZ = math.cos(leftAngle) * halfWidth, -math.sin(leftAngle) * halfWidth
    for _, t in ipairs({0, 0.5, 1}) do
        local px, pz = node.x + vectorX * t, node.z + vectorZ * t
        if not self:isTrainSideAllowed(px + sideX, pz + sideZ) or not self:isTrainSideAllowed(px - sideX, pz - sideZ) then
            hasCollision = true
            break
        end
    end

    if hasCollision then
        if self.vehicle ~= nil and self.vehicle.ad ~= nil and self.vehicle.ad.debug ~= nil and AutoDrive.debugVehicleMsg ~= nil then
            PathFinderModule.debugVehicleMsg(self.vehicle,
                string.format("PFM smoothResultingPPPath_Refined hasCollision %d",
                    10
                )
            )
        end
    end
    return hasCollision
end
