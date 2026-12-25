-- ============================================================================================================
-- FarmPilot : WaitForCallTaskVerge.lua
-- Complément de WaitForCallTask.lua et de DriveToDestinationTask.lua : pas de place au champ, jamais arrêtée en plein
-- chemin.
--
-- Règles :
-- - la benne vide qui arrive cherche d'avance un bas-côté libre (FieldParkModuleVerge.lua). Pas de place atteignable au
--   champ, ou champ complet : elle s'y range en arrivant, sans s'arrêter sur le chemin ;
-- - le choix de la place au champ pas encore fini quand elle arrive à l'endroit où elle quitterait le chemin : elle
--   l'attend là (quelques secondes) ;
-- - pas de bas-côté libre : un chemin tertiaire près de l'entrée ; elle le bloque et les autres véhicules l'affichent ;
-- - rangée, elle cherche de nouveau une place au champ (NO_PLACE_RETRY) et y va dès qu'un trajet propre existe. D'un
--   chemin tertiaire, elle recule d'abord par où elle est entrée ;
-- - déjà arrêtée sur le chemin (WaitForCallTask) : même recherche depuis l'endroit où elle est.
--
-- Branché par : DriveToDestinationTaskArrival.lua (updateVergeMove, prepareVerge) ; DriveToDestinationTaskFieldEntrance.lua
-- (isFieldFullStop, isNoPlaceStop) ; DriveToDestinationTask.lua (texte du HUD) ; WaitForCallTaskFieldPark.lua (setUpFieldPark,
-- updateFieldPark, planToNextSpot, texte du HUD) ; WaitForCallTaskRoadside.lua (goRoadside, leaveRoadside).
-- ============================================================================================================
-- [FP-DEBUT benne-bord-du-chemin]
-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
DriveToDestinationTask.VERGE_DISTANCE = 250          -- m avant le point du champ : le bas-côté est cherché d'ici
DriveToDestinationTask.VERGE_SEARCH_AHEAD = 60       -- m avant de quitter le chemin : la place au champ est cherchée d'ici au plus tard
DriveToDestinationTask.VERGE_BRAKE = 2               -- m/s² comptés pour s'arrêter avant l'endroit où elle quitte le chemin
DriveToDestinationTask.VERGE_STUCK = 45000           -- ms arrêtée en allant se ranger, puis elle reste là
WaitForCallTask.STATE_VERGE = 9                      -- arrêtée sur le chemin : bas-côté cherché d'ici
WaitForCallTask.VERGE_ROOM = 25                      -- m de chemin au moins devant elle pour chercher un bas-côté
WaitForCallTask.VERGE_RETRY = 60000                  -- ms entre deux recherches d'un bas-côté, arrêtée sur le chemin
WaitForCallTask.VERGE_STAY = 3                       -- m : toujours sur sa place du bas-côté
WaitForCallTask.TERTIARY_BACK_EXTRA = 10             -- m reculés en plus une fois le nez sorti du chemin tertiaire
WaitForCallTask.TERTIARY_BACK_TIMEOUT = 120000

-- ------------------------------------------------------------------------------------------------------------
-- La benne bloque un chemin : affiché par les autres véhicules
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPark.setBlockingRoad(vehicle, blocking)
    if not blocking then
        vehicle.ad.blocksRoad = nil
        return
    end
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    vehicle.ad.blocksRoad = {x = x, z = z, moving = ADTrafficYieldModule.getSpeedKmh(vehicle) >= 0.5}
end

-- vrai tant qu'elle n'a pas bougé de l'endroit où elle bloque le chemin
function ADFieldPark.isBlockingRoad(vehicle)
    local place = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.blocksRoad or nil
    if place == nil or vehicle.components == nil then
        return false
    end
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    if place.moving then
        -- elle freinait encore : l'endroit est celui où elle s'est arrêtée
        place.x, place.z = x, z
        place.moving = ADTrafficYieldModule.getSpeedKmh(vehicle) >= 0.5
    end
    return MathUtil.vector2Length(x - place.x, z - place.z) < WaitForCallTask.VERGE_STAY
end

-- ------------------------------------------------------------------------------------------------------------
-- En route vers le champ (DriveToDestinationTask)
-- ------------------------------------------------------------------------------------------------------------
-- cherche d'avance le bas-côté, un essai par image (benne en route vers le point du champ)
function DriveToDestinationTask:prepareVerge()
    if self.vergeSearch == nil then
        local ad = self.vehicle.ad
        local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
        if mode == nil or ad.stateModule:getMode() ~= AutoDrive.MODE_UNLOAD or mode.state ~= mode.STATE_DRIVE_TO_START or self.routeIsPartial
            or ad.trafficYieldModule == nil or ADFieldPark == nil or not ADFieldPark.isEnabled(self.vehicle) or AutoDrive:getIsCPActive(self.vehicle)
            or (self.isOffFieldWaitPoint ~= nil and self:isOffFieldWaitPoint()) then
            return
        end
        local marker = ad.stateModule:getFirstMarker()
        local wp = marker ~= nil and ADGraphManager:getWayPointById(marker.id) or nil
        local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
        local distance = wp ~= nil and MathUtil.vector2Length(wp.x - x, wp.z - z) or math.huge
        if distance > DriveToDestinationTask.VERGE_DISTANCE then
            return
        end
        self.vergeSearch = false
        if distance < DriveToDestinationTask.FIELD_FULL_STOP_MIN or AutoDrive.checkIsOnField(x, y, z) then
            return
        end
        local harvester = ADFieldPark.findHarvester(self.vehicle, wp.x, wp.z)
        if harvester == nil then
            return
        end
        local wayPoints, index = self.vehicle.ad.drivePathModule:getWayPoints()
        self.vergeSearch = ADFieldPark.newVergeSearch(self.vehicle, wayPoints, index, wp, harvester) or false
    end
    local search = self.vergeSearch
    if not search or search.spot ~= nil then
        return
    end
    local spot = ADFieldPark.vergeStep(search)
    if spot then
        self.vehicle.ad.trafficYieldModule:log("field park: verge ready: %s side, %.1f m from the road line, %.0f m from the field point (x=%.0f z=%.0f), leaves the road %.0f m ahead (%d tries)",
            spot.side, spot.gap, spot.distance, spot.x, spot.z, spot.leaveS - ADFieldPark.getVergeProgress(search), search.tried)
    elseif spot == false then
        self.vehicle.ad.trafficYieldModule:log("field park: no free verge before the field point (%d tries): %s", search.tried, ADFieldPark.getVergeRefusals(search))
    end
end

-- m jusqu'à l'endroit où elle quitte le chemin ; nil sans bas-côté libre
function DriveToDestinationTask:getVergeLeaveDistance()
    local search = self.vergeSearch
    if not search or not search.spot then
        return nil
    end
    return search.spot.leaveS - ADFieldPark.getVergeProgress(search)
end

-- elle arrive à cet endroit : elle doit s'arrêter ici pour ne pas le dépasser
function DriveToDestinationTask:isAtVergeLeave()
    local left = self:getVergeLeaveDistance()
    if left == nil then
        return false
    end
    local v = ADTrafficYieldModule.getSpeedKmh(self.vehicle) / 3.6
    return left >= -1 and left <= 3 + v * v / (2 * DriveToDestinationTask.VERGE_BRAKE)
end

-- pas de place au champ : vers le bas-côté, sinon vers le chemin tertiaire. "attend" : bas-côté encore cherché ;
-- vrai : elle y va ; faux : ni l'un ni l'autre
function DriveToDestinationTask:startVergeMove(full)
    local search = self.vergeSearch
    if search and search.spot == nil then
        return "attend"
    end
    local left = self:getVergeLeaveDistance()
    if left ~= nil and left < -1 and not self.vergeAgain then
        -- place décidée trop tard, l'endroit est dépassé : cherché une fois de nouveau, d'ici
        self.vergeAgain = true
        self.vergeSearch = nil
        return "attend"
    end
    local vehicle = self.vehicle
    local name = tostring(vehicle:getName())
    local why = full and "champ complet" or "pas de place atteignable au champ"
    local spot, points = nil, nil
    if left ~= nil and left >= -1 then
        spot = search.spot
        points = ADFieldPark.getVergeWayPoints(search, spot)
        print(string.format("[AD-File] %s: %s, je me range sur le bas-cote %s du chemin, a %.1f m de l'axe, %.0f m avant l'entree (x=%.0f z=%.0f)", name, why,
            spot.side == "left" and "gauche" or "droit", spot.gap, spot.distance, spot.x, spot.z))
    else
        local marker = vehicle.ad.stateModule:getFirstMarker()
        local wp = marker ~= nil and ADGraphManager:getWayPointById(marker.id) or nil
        local wayPoints, index = vehicle.ad.drivePathModule:getWayPoints()
        local reason = "?"
        if wp ~= nil then
            spot, reason = ADFieldPark.findTertiarySpot(vehicle, wayPoints, index, wp, search and search.harvester or ADFieldPark.findHarvester(vehicle, wp.x, wp.z))
        end
        if spot == nil then
            print(string.format("[AD-File] %s: %s, aucun bas-cote libre (%s), aucun chemin tertiaire libre (%s)", name, why,
                left ~= nil and "depasse" or search and ADFieldPark.getVergeRefusals(search) or "pas cherche", tostring(reason)))
            return false
        end
        points = ADFieldPark.getTertiaryWayPoints(vehicle, spot)
        print(string.format("[AD-File] %s: %s, aucun bas-cote libre (%s), j'attends sur le chemin tertiaire a %.0f m de l'entree (x=%.0f z=%.0f), voie bloquee", name, why,
            search and ADFieldPark.getVergeRefusals(search) or "pas cherche", spot.distance, spot.x, spot.z))
    end
    self.vergeMove = {spot = spot, full = full == true, stopped = 0}
    ADFieldPark.setParked(vehicle, spot, true)
    vehicle.ad.specialDrivingModule:releaseVehicle()
    vehicle.ad.drivePathModule:setWayPoints(points)
    return true
end

-- vrai tant qu'elle roule vers sa place ; arrivée, la tâche finit et WaitForCallTask l'attend là
function DriveToDestinationTask:updateVergeMove(dt)
    local move = self.vergeMove
    if move == nil then
        return false
    end
    local vehicle = self.vehicle
    move.stopped = ADTrafficYieldModule.getSpeedKmh(vehicle) < 0.5 and move.stopped + dt or 0
    local reached = vehicle.ad.drivePathModule:isTargetReached()
    if not reached and move.stopped < DriveToDestinationTask.VERGE_STUCK then
        vehicle.ad.drivePathModule:update(dt)
        return true
    end
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    if reached then
        print(string.format("[AD-File] %s: rangee (x=%.1f z=%.1f)%s", tostring(vehicle:getName()), x, z, move.spot.tertiary and ", je bloque ce chemin tertiaire" or ", le chemin est libre"))
    else
        print(string.format("[AD-File] %s: bloquee %d s en allant me ranger, je reste la (x=%.1f z=%.1f)", tostring(vehicle:getName()), DriveToDestinationTask.VERGE_STUCK / 1000, x, z))
        move.spot.blocked = true
        move.spot.x, move.spot.z = x, z
    end
    vehicle.ad.noPlaceAhead = {origin = self.noPlaceOrigin, time = g_time or 0, spot = move.spot, full = move.full}
    self.vergeMove = nil
    vehicle.ad.specialDrivingModule:stopVehicle()
    vehicle.ad.specialDrivingModule:update(dt)
    self:finished()
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Rangée : attente de l'appel ou d'une place au champ (WaitForCallTask)
-- ------------------------------------------------------------------------------------------------------------
-- elle attend sur cette place ; origin : pose d'arrivée au point du champ, d'où la place est cherchée de nouveau
function WaitForCallTask:standOnVerge(spot, origin, full)
    self.state = WaitForCallTask.STATE_WAITING
    self.parkedSpot = spot
    self.noPlaceOrigin = origin
    self.noPlaceRoadside = not full and origin ~= nil or nil
    self.noPlaceTimer = 0
    self.moveUpTimer = 0
    self.retryTime = nil
    self.routeBackOffDone = true
    self.stoppedBeforeEntrance = true
    self.vehicle.ad.vergeStay = {spot = spot, origin = origin, full = full}
    ADFieldPark.setParked(self.vehicle, spot, false)
    ADFieldPark.setBlockingRoad(self.vehicle, spot.tertiary or spot.blocked)
end

-- toujours sur sa place du bas-côté (appelée puis libérée sans avoir pu partir) : elle y reste
function WaitForCallTask:resumeVerge()
    local stay = self.vehicle.ad.vergeStay
    if stay == nil then
        return false
    end
    local x, _, z = ADTrafficYieldModule.getPosition(self.vehicle)
    if MathUtil.vector2Length(x - stay.spot.x, z - stay.spot.z) > WaitForCallTask.VERGE_STAY then
        self.vehicle.ad.vergeStay = nil
        return false
    end
    self.vehicle.ad.trafficYieldModule:log("field park: still on its place beside the road, waiting there")
    self:standOnVerge(stay.spot, stay.origin, stay.full)
    return true
end

-- arrêtée sur le chemin, aucune place : affiché aux autres
function WaitForCallTask:markRoadBlocked()
    self.vergeTriedAt = g_time or 0
    local x, y, z = ADTrafficYieldModule.getPosition(self.vehicle)
    if not AutoDrive.checkIsOnField(x, y, z) then
        ADFieldPark.setBlockingRoad(self.vehicle, true)
        print(string.format("[AD-File] %s: je bloque le chemin (x=%.1f z=%.1f), affiche aux autres", tostring(self.vehicle:getName()), x, z))
    end
end

-- appelée ou arrêtée avant de s'être immobilisée : plus rien à afficher
function WaitForCallTask:forgetRoadBlocked()
    local place = self.vehicle.ad.blocksRoad
    if place ~= nil and place.moving then
        self.vehicle.ad.blocksRoad = nil
    end
end

-- arrêtée sur le chemin sans place : un bas-côté devant elle, sinon un chemin tertiaire. Vrai : elle cherche (STATE_VERGE)
-- wait : rien de libre, elle attend ici (sinon la suite de planToNextSpot)
function WaitForCallTask:startVergeFromHere(harvester, wait)
    if self.loaded or self.vergeTriedAt ~= nil and (g_time or 0) - self.vergeTriedAt < WaitForCallTask.VERGE_RETRY then
        return false
    end
    local vehicle = self.vehicle
    local x, y, z = ADTrafficYieldModule.getPosition(vehicle)
    local marker = vehicle.ad.stateModule ~= nil and vehicle.ad.stateModule:getFirstMarker() or nil
    local wp = marker ~= nil and ADGraphManager:getWayPointById(marker.id) or nil
    if wp == nil or AutoDrive.checkIsOnField(x, y, z) or MathUtil.vector2Length(wp.x - x, wp.z - z) > DriveToDestinationTask.VERGE_DISTANCE then
        return false
    end
    -- le point du réseau juste devant elle
    local dx, dz = ADTrafficYieldModule.getDirection(vehicle)
    local first, near = nil, math.huge
    for _, p in ipairs(ADFieldPark.getWayPointsAround(x, z, 20)) do
        local ahead = (p.x - x) * dx + (p.z - z) * dz
        local side = math.abs((p.x - x) * dz - (p.z - z) * dx)
        if ahead > 1 and side < 3 and ahead < near then
            first, near = p, ahead
        end
    end
    local route = first ~= nil and ADGraphManager:pathFromTo(first.id, marker.id, {}, vehicle) or nil
    if route == nil or #route < 2 then
        return false
    end
    harvester = harvester or ADFieldPark.findHarvester(vehicle, wp.x, wp.z)
    local search = ADFieldPark.newVergeSearch(vehicle, route, 1, wp, harvester)
    if search == nil or search.total < WaitForCallTask.VERGE_ROOM then
        return false
    end
    self.vergeTriedAt = g_time or 0
    self.vergeSearch = search
    self.vergeRoute = route
    self.vergeReturn = not wait and math.max(0, (self.spotIndex or 1) - 1) or nil
    self.state = WaitForCallTask.STATE_VERGE
    return true
end

function WaitForCallTask:updateVergeFromHere()
    local search = self.vergeSearch
    local spot = ADFieldPark.vergeStep(search)
    if spot == nil then
        return
    end
    local vehicle = self.vehicle
    local name = tostring(vehicle:getName())
    local points, reason = nil, nil
    if spot then
        points = ADFieldPark.getVergeWayPoints(search, spot)
        print(string.format("[AD-File] %s: arretee sur le chemin, je me range sur le bas-cote %s, a %.1f m de l'axe (x=%.0f z=%.0f)", name,
            spot.side == "left" and "gauche" or "droit", spot.gap, spot.x, spot.z))
    else
        spot, reason = ADFieldPark.findTertiarySpot(vehicle, self.vergeRoute, 1, search.entrance, search.harvester)
        if spot ~= nil then
            points = ADFieldPark.getTertiaryWayPoints(vehicle, spot)
            print(string.format("[AD-File] %s: arretee sur le chemin, aucun bas-cote libre (%s), j'attends sur le chemin tertiaire (x=%.0f z=%.0f), voie bloquee", name,
                ADFieldPark.getVergeRefusals(search), spot.x, spot.z))
        end
    end
    self.vergeSearch, self.vergeRoute = nil, nil
    if spot == nil then
        print(string.format("[AD-File] %s: aucun bas-cote libre (%s), aucun chemin tertiaire libre (%s)", name, ADFieldPark.getVergeRefusals(search), tostring(reason)))
        if not self.vergeBackOffDone then
            -- rien devant elle : une fois en arrière par où elle est venue, puis cherché de nouveau
            self.vergeBackOffDone = true
            self.routeBackOffDone = false
            self.vergeTriedAt = nil
            if self:startRouteBackOff() then
                return
            end
        end
        self:markRoadBlocked()
        if self.vergeReturn == nil then
            self.state = WaitForCallTask.STATE_WAITING
            self.retryTime = 0
            return
        end
        self.spotIndex = self.vergeReturn
        self:planToNextSpot()
        return
    end
    self.spots = {spot}
    self.spotIndex = 1
    self.plannedPath = nil
    ADFieldPark.setParked(vehicle, spot, true)
    vehicle.ad.specialDrivingModule:releaseVehicle()
    vehicle.ad.drivePathModule:setWayPoints(points)
    self.state = WaitForCallTask.STATE_DRIVING
end

-- d'un chemin tertiaire : elle recule par où elle est entrée, puis rejoint le point du champ
function WaitForCallTask:startTertiaryBackOff(spot)
    if spot == nil or not spot.tertiary or spot.back == nil or #spot.back == 0 then
        return false
    end
    local x, _, z = ADTrafficYieldModule.getPosition(self.vehicle)
    self.vehicle.ad.trafficYieldModule.escapeBranch = nil
    self.vehicle.ad.vergeStay = nil
    self.parkedSpot = nil
    self.tertiaryBackOff = true
    self.backOffTargets = spot.back
    self.backOffIndex = 1
    self.backOffDistance = spot.backDistance + WaitForCallTask.TERTIARY_BACK_EXTRA
    self.backOffTimeout = WaitForCallTask.TERTIARY_BACK_TIMEOUT
    self.backOffStart = {x = x, z = z}
    self.backOffTime = 0
    print(string.format("[AD-File] %s: une place est libre, je recule de %.0f m pour sortir du chemin tertiaire", tostring(self.vehicle:getName()), self.backOffDistance))
    self.state = WaitForCallTask.STATE_BACKING_OFF
    return true
end
-- [FP-FIN benne-bord-du-chemin]
