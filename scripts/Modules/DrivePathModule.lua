ADDrivePathModule = {}

ADDrivePathModule.LOOKAHEADDISTANCE = 20
ADDrivePathModule.MAXLOOKAHEADPOINTS = 20
ADDrivePathModule.MAX_SPEED_DEVIATION = 6
ADDrivePathModule.END_RAMP = 35          -- m (27/11) : chemin calculé, freinage de fin de route dès cette distance
ADDrivePathModule.TOOL_PATH_SPEED = 10    -- km/h (30/11) : chemin de manœuvre vers un outil, une masse ou leur place
ADDrivePathModule.END_RAMP_SLOPE = 0.4   -- km/h par mètre au-delà de 8 m (30 m : 16,8 km/h ; 15 m : 10,8 km/h)
ADDrivePathModule.MAX_STEERING_ANGLE = 30
ADDrivePathModule.PAUSE_TIMEOUT = 3000

function ADDrivePathModule:new(vehicle)
    local o = {}
    setmetatable(o, self)
    self.__index = self
    o.vehicle = vehicle
    o.min_distance = AutoDrive.defineMinDistanceByVehicleType(vehicle)
    o.minDistanceTimer = AutoDriveTON:new()
    o.waitTimer = AutoDriveTON:new()
    o.brakeHysteresisActive = false
    o.lastUsedWayPoint = nil
    ADDrivePathModule.reset(o)
    return o
end

function ADDrivePathModule:reset(retainLastUsedWaypoint)
    if self.vehicle.spec_locomotive and self.vehicle.ad and self.vehicle.ad.trainModule then
        -- train
        self.vehicle.ad.trainModule:reset()
        return
    end
    self.turnAngle = 0
    self.isPaused = false
    self.atTarget = false
    self.wayPoints = nil
    self.currentWayPoint = 0
    if ADIntersectionModule ~= nil and self.vehicle.ad ~= nil then
        ADIntersectionModule.reset(self.vehicle)
    end
    self.onRoadNetwork = true
    self.minDistanceToNextWp = math.huge
    self.minDistanceTimer:timer(false, 5000, 0)
    self.waitTimer:timer(false, ADDrivePathModule.PAUSE_TIMEOUT, 0)
    self.vehicle.ad.stateModule:setCurrentWayPointId(-1)
    self.vehicle.ad.stateModule:setNextWayPointId(-1)
    self.isReversing = false
    self.vehicle:setTurnLightState(Lights.TURNLIGHT_OFF)
    self.distanceToTarget = math.huge
    self.speedLimit = 0
    -- skip resetting last used waypoint to resume looping courses from prior destination
    if not retainLastUsedWaypoint then
        self.lastUsedWayPoint = nil
    end
    -- increase steering speed
    if self.vehicle.spec_aiJobVehicle ~= nil then
        self.vehicle.spec_aiJobVehicle.aiSteeringSpeed = 0.004
    end
    self.min_lookAhead = AutoDrive.getMinLookaheadByVehicleType(self.vehicle)
    ADDrivePathModule.resetDrivingModules(self) -- FarmPilot : modules de conduite remis à zéro, voir DrivePathModuleObstacles.lua
end

function ADDrivePathModule:setPathTo(wayPointId)
    self:reset(self.atTarget)
    self.wayPoints = ADGraphManager:getPathTo(self.vehicle, wayPointId, self.lastUsedWayPoint)
    -- route par un chemin de terre : une ligne de log (DirtRoadManager.lua)
    if ADDirtRoads ~= nil then ADDirtRoads.logRoute(self.vehicle, self.wayPoints) end
    -- FarmPilot : virages serrés redessinés, poteau sur la ligne contourné, voir DrivePathModuleObstacles.lua
    self.wayPoints = self:prepareRoute(self.wayPoints, 3)
    local destination = ADGraphManager:getMapMarkerByWayPointId(self:getLastWayPointId())
    self.vehicle.ad.stateModule:setCurrentDestination(destination)
    self:setDirtyFlag()
    self.minDistanceToNextWp = math.huge

    if self.wayPoints == nil or (self.wayPoints[2] == nil and (self.wayPoints[1] == nil or (self.wayPoints[1] ~= nil and self.wayPoints[1].id ~= wayPointId))) then
        self.vehicle.ad.isStoppingWithError = true
        Logging.devError("[AutoDrive] Encountered a problem during initialization 'setPathTo'")

        local target = self.vehicle.ad.stateModule:getFirstMarker().name
        local mapMarker = ADGraphManager:getMapMarkerByWayPointId(wayPointId)
        if mapMarker ~= nil and mapMarker.name ~= nil then
            target = mapMarker.name
        end

        AutoDriveMessageEvent.sendMessageOrNotification(self.vehicle, ADMessagesManager.messageTypes.ERROR, "$l10n_AD_Driver_of; %s $l10n_AD_cannot_reach; %s", 5000, self.vehicle.ad.stateModule:getName(), target)
        self.vehicle.ad.taskModule:abortAllTasks()
        self.vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(self.vehicle))
    else
        --skip first wp for a smoother start
        if self.wayPoints[2] ~= nil then
            self:setCurrentWayPointIndex(2)
        else
            self:setCurrentWayPointIndex(1)
        end

        if not self.vehicle.ad.trailerModule:isActiveAtTrigger() then
            self:setUnPaused()
        end

        self.atTarget = false
    end
    self:resetIsReversing()
end

function ADDrivePathModule:appendPathTo(startWayPointId, wayPointId)
    local appendWayPoints = ADGraphManager:getPathTo(self.vehicle, wayPointId)
    -- route par un chemin de terre : une ligne de log (DirtRoadManager.lua)
    if ADDirtRoads ~= nil then ADDirtRoads.logRoute(self.vehicle, appendWayPoints) end
    appendWayPoints = self:prepareRoute(appendWayPoints, 2) -- FarmPilot : voir DrivePathModuleObstacles.lua

    if appendWayPoints == nil or (appendWayPoints[2] == nil and (appendWayPoints[1] == nil or (appendWayPoints[1] ~= nil and appendWayPoints[1].id ~= wayPointId))) then
        self.vehicle.ad.isStoppingWithError = true
        Logging.devError("[AutoDrive] Encountered a problem during initialization 'appendPathTo'")

        local target = self.vehicle.ad.stateModule:getFirstMarker().name
        local mapMarker = ADGraphManager:getMapMarkerByWayPointId(wayPointId)
        if mapMarker ~= nil and mapMarker.name ~= nil then
            target = mapMarker.name
        end

        AutoDriveMessageEvent.sendMessageOrNotification(self.vehicle, ADMessagesManager.messageTypes.ERROR, "$l10n_AD_Driver_of; %s $l10n_AD_cannot_reach; %s", 5000, self.vehicle.ad.stateModule:getName(), target)
        self.vehicle.ad.taskModule:abortAllTasks()
        self.vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(self.vehicle))
    else
        --skip first wp for a smoother start
        for _, wp in ipairs(appendWayPoints) do
            table.insert(self.wayPoints, wp)
        end
    end
    self:resetIsReversing()
end

function ADDrivePathModule:setWayPoints(wayPoints)
    self:reset()
    self.wayPoints = wayPoints
    local destination = ADGraphManager:getMapMarkerByWayPointId(self:getLastWayPointId())
    self.vehicle.ad.stateModule:setCurrentDestination(destination)
    self.minDistanceToNextWp = math.huge
    self.atTarget = false
    if self.wayPoints[2] ~= nil then
        self:setCurrentWayPointIndex(2)
    else
        self:setCurrentWayPointIndex(1)
    end
    self:resetIsReversing()
    if self.wayPoints == nil or #self.wayPoints < 0 then
        self.atTarget = true
    end
    self.speedLimit = self.vehicle.ad.stateModule:getSpeedLimit()
    self.distanceToTarget = self:getDistanceToLastWaypoint(40)
end

function ADDrivePathModule:setPaused()
    self.isPaused = true
    self.waitTimer:timer(false)
end

function ADDrivePathModule:setUnPaused()
    self.isPaused = false
end

function ADDrivePathModule:setDirtyFlag()
    self.wayPointsDirtyFlag = true
end

function ADDrivePathModule:update(dt)
    if self.vehicle.spec_locomotive and self.vehicle.ad and self.vehicle.ad.trainModule then
        -- train new
        self.vehicle.ad.trainModule:update(dt)
        return
    end
    if self.waitTimer:timer(self.isPaused, ADDrivePathModule.PAUSE_TIMEOUT, dt) then        -- used to wait for the CP silo compacter
        self:setUnPaused()
    end
    if self.isPaused then
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        return
    end

    if self.wayPoints ~= nil and self:getCurrentWayPointIndex() <= #self.wayPoints then
        self:watchStill(dt) -- FarmPilot : arrêté sur sa route sans raison, voir DrivePathModuleStuck.lua
        if self.isReversing then
            self.vehicle.ad.specialDrivingModule:handleReverseDriving(dt)
        else
            self:followWaypoints(dt)
            if self:mayCheckIfStuck() then -- FarmPilot : pas pendant la manœuvre d'un module, voir DrivePathModuleStuck.lua
                self:checkIfStuck(dt)
            end

            if self:isCloseToWaypoint() then
                self:handleReachedWayPoint()
            end
        end

        self:checkActiveAttributesSet(dt)
    else
        --keep calling the reverse function as it is also handling the bunkersilo unload, even after reaching the target
        if self.isReversing then
            self.vehicle.ad.specialDrivingModule:handleReverseDriving(dt)
        end
    end
end

function ADDrivePathModule:getIsReversing()
    return self.isReversing
end

function ADDrivePathModule:resetIsReversing()
    self.isReversing = false
    self.vehicle.ad.specialDrivingModule:reset()
end

function ADDrivePathModule:isCloseToWaypoint()
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    if self.vehicle.getAISteeringNode ~= nil then
        x, _, z = getWorldTranslation(self.vehicle:getAISteeringNode())
    end

    local maxSkipWayPoints = 1
    local wp_ahead = self:getNextWayPoint()
    local wp_current = self:getCurrentWayPoint()
    local _, isLastForward, isLastReverse = self:checkForReverseSection()
    if isLastForward or isLastReverse or (wp_ahead ~= nil and (wp_ahead.cornerReverse ~= nil or wp_ahead.endManoeuvre ~= nil)) then
        maxSkipWayPoints = 0
    end
    -- manoeuvre at the end of the route (ADCornerModule): the module itself goes on to the destination when done
    if wp_current ~= nil and wp_current.endManoeuvre ~= nil and not wp_current.endManoeuvreDone then
        return false
    end

    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:isCloseToWaypoint - start, wpIdx=%d, maxSkip=%d"
        , self:getCurrentWayPointIndex(), maxSkipWayPoints)
    end
    -- the followed line is shifted while avoiding: the waypoint itself stays as far as the offset
    local min_distance = self.min_distance + math.abs(self.lateralOffset or 0)
    if self.vehicle:getLastSpeed() > 100 then
        min_distance = min_distance * 3
    elseif self.vehicle:getLastSpeed() > 60 then
        min_distance = min_distance * 2
    end

    for i = 0, maxSkipWayPoints do
        if self.wayPoints[self:getCurrentWayPointIndex() + i] ~= nil then
            local distanceToCurrentWp = MathUtil.vector2Length(x - self.wayPoints[self:getCurrentWayPointIndex() + i].x, z - self.wayPoints[self:getCurrentWayPointIndex() + i].z)
            if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
                AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:isCloseToWaypoint(%d/%d) distanceToCurrentWp=%.1f min_distance=%.1f"
                , i, maxSkipWayPoints, distanceToCurrentWp, min_distance)
            end
            if distanceToCurrentWp < min_distance then --and i == 0
                if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
                    AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:isCloseToWaypoint return true")
                end
                return true
            end
            -- Check if the angle between vehicle and current wp and current wp to next wp is over 90° - then we should already make the switch
            if i == 1 and wp_current and wp_ahead then
                local angle = AutoDrive.angleBetween({x = wp_ahead.x - wp_current.x, z = wp_ahead.z - wp_current.z}, {x = wp_current.x - x, z = wp_current.z - z})
                angle = math.abs(angle)

                if angle >= 135 then
                    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
                        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:isCloseToWaypoint(%d/%d) - true angle=%.1f"
                        , i, maxSkipWayPoints+1, angle)
                    end
                    return true
                else
                    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
                        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:isCloseToWaypoint angle < 135")
                    end
                end
            else
                if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
                    AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:isCloseToWaypoint i %d  wp_ahead %s wp_ahead %s"
                    , i, tostring(wp_ahead), tostring(wp_current))
                end
            end
        else
            if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
                AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:isCloseToWaypoint self.wayPoints[self:getCurrentWayPointIndex() + i] %s"
                , tostring(self.wayPoints[self:getCurrentWayPointIndex() + i]))
            end
        end
    end
    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:isCloseToWaypoint end - false")
    end
    return false
end

function ADDrivePathModule:followWaypoints(dt)
    local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
    if self.vehicle.getAISteeringNode ~= nil then
        x, y, z = getWorldTranslation(self.vehicle:getAISteeringNode())
    end

    local maxSpeedDiff = ADDrivePathModule.MAX_SPEED_DEVIATION
    self.acceleration = 1
    self.distanceToLookAhead = 8

    self.speedLimit = self.vehicle.ad.stateModule:getSpeedLimit()
    -- (07/11) limite calculée une image sur 4 (virages, champ, fin de route, silo) : gardée pour les 3 autres images.
    -- Avant, ces 3 images repartaient à la vitesse maxi de la route : le tracteur réaccélérait dans les virages.
    local perfFrame = ((g_updateLoopIndex + self.vehicle.id) % AutoDrive.PERF_FRAMES_HIGH == 0) or self.heldSpeedLimit == nil
        or self.heldSpeedLimitPath ~= self.wayPoints
    if not perfFrame then
        self.speedLimit = self.heldSpeedLimit
        maxSpeedDiff = self.heldMaxSpeedDiff or maxSpeedDiff
    end
    if perfFrame then
        self.speedLimit = self.vehicle.ad.stateModule:getSpeedLimit()
        self.fpSpeedWhy = "réglage de vitesse"
        if AutoDrive.checkIsOnField(x, y, z) then
            self.speedLimit = self.vehicle.ad.stateModule:getFieldSpeedLimit() --math.min(self.vehicle.ad.stateModule:getFieldSpeedLimit(), self.speedLimit)
            self.fpSpeedWhy = "vitesse au champ"
        end
        if self.wayPoints[self:getCurrentWayPointIndex() - 1] ~= nil and self:getNextWayPoint() ~= nil then
            local highestAngle = self:getHighestApproachingAngle()

            if self:isOnRoadNetwork() then
                -- (10/11) angle serré : limite selon la distance à l'angle (elle sautait quand le tracteur ralentissait)
                local before = self.speedLimit
                maxSpeedDiff = self:applyAngleSpeedLimit(maxSpeedDiff) -- voir DrivePathModuleCurveSpeed.lua
                self:fpSpeedWhyIf(before, "angle serré devant")
                before = self.speedLimit
                -- (07/11) vitesse proportionnelle au virage : selon le rayon réel du virage
                maxSpeedDiff = self:applyCurveSpeedLimit(maxSpeedDiff) -- voir DrivePathModuleCurveSpeed.lua
                self:fpSpeedWhyIf(before, "rayon du virage")
            else
                -- Let's increase the cornering speed for paths generated with the pathfinder module. There are many 45° angles in there that slow the process down otherwise.
                self:fpCap(math.max(12, self:getMaxSpeedForAngle(highestAngle) * 2), "angle du chemin calculé")
            end
        end

        self.distanceToTarget = self:getDistanceToLastWaypoint(40)
        -- (27/11, benne vers la buse d'une moissonneuse arrêtée) chemin calculé hors du réseau : le freinage de fin de
        -- route ne commençait qu'à 8 m ; arrivée à 18,8 km/h pour une limite de 8 avec 18 t derrière. Freinage progressif
        -- dès END_RAMP m : 8 km/h + END_RAMP_SLOPE km/h par mètre au-delà de 8 m
        if not self:isOnRoadNetwork() and self.distanceToTarget < ADDrivePathModule.END_RAMP and self.distanceToTarget >= self.distanceToLookAhead then
            local currentTask = self.vehicle.ad.taskModule:getActiveTask()
            if currentTask == nil or currentTask.taskType ~= "CatchCombinePipeTask" then
                self:fpCap(8 + (self.distanceToTarget - self.distanceToLookAhead) * ADDrivePathModule.END_RAMP_SLOPE, "fin de la route (chemin calculé)")
            end
        end
        if self.distanceToTarget < self.distanceToLookAhead then
            local currentTask = self.vehicle.ad.taskModule:getActiveTask()
            local isCatchingCombine = currentTask.taskType ~= nil and self.vehicle.ad.taskModule:getActiveTask().taskType == "CatchCombinePipeTask"
            if not isCatchingCombine then
                local min_speed = math.min(8, 2 + self.distanceToTarget)
                local max_speed = math.max(8, 2 + self.distanceToTarget)
                local before = self.speedLimit
                self.speedLimit = math.clamp(self.speedLimit, min_speed, max_speed)
                self:fpSpeedWhyIf(before, "fin de la route")
            end
        end
        maxSpeedDiff = self:fpStoppedHarvesterRamp(x, z, maxSpeedDiff) -- [FP benne-vitesse-approche]

        if self:isOnRoadNetwork() then
            self:fpCap(self:getSpeedLimitBySteeringAngle(), "braquage")
        else
            -- Let's increase the cornering speed for paths generated with the pathfinder module. There are many 45° angles in there that slow the process down otherwise.
            self:fpCap(self:getSpeedLimitBySteeringAngle() * 1.5, "braquage (chemin calculé)")
        end

        -- portion Intersection devant : on ralentit pour regarder / s'arrêter avant
        self:fpCap(ADIntersectionModule.getSpeedLimit(self.vehicle), "intersection devant")
        -- chemin de terre : vitesse maxi du chemin, dès 30 m avant d'y entrer (DirtRoadManager.lua)
        if ADDirtRoads ~= nil then self:fpCap(ADDirtRoads.getSpeedLimit(self), "chemin de terre") end
        -- route secondaire : vitesse maxi des secondaires, dès 30 m avant d'y entrer (RoadSpeedManager.lua)
        if ADRoadSpeeds ~= nil then self:fpCap(ADRoadSpeeds.getSpeedLimit(self), "type de route") end
        -- sol (et taille des roues) : au choix « Selon le sol », dès 30 m avant (GroundSpeedManager.lua)
        if ADGroundSpeeds ~= nil then self:fpCap(ADGroundSpeeds.getSpeedLimit(self, x, y, z), "sol") end
        -- portail fermé devant : ralentir, s'arrêter tant qu'il n'est pas ouvert (GateManager.lua)
        if ADGates ~= nil then self:fpCap(ADGates.getSpeedLimit(self), "portail devant") end
        -- (30/11) chemin de manœuvre vers un outil / une masse, vers sa place, ou sortie vers la route : il roulait à
        -- 23 km/h sur 30 m de gravier (728, masse « Ma$se 2 ») ; drapeau posé par FetchToolTask / FrontPlaceTask
        if self.vehicle.ad.fpToolPath then self:fpCap(ADDrivePathModule.TOOL_PATH_SPEED, "manœuvre vers un outil") end

        if self.vehicle.ad.trailerModule:isUnloadingToBunkerSilo() then
            -- drive through bunker silo
            self:fpCap(self.vehicle.ad.trailerModule:getBunkerSiloSpeed(), "traversée du silo couloir")
            maxSpeedDiff = 1
        else
            if self.distanceToTarget < (ADTriggerManager.getMaxBunkerSiloLength() + AutoDrive.getMaxTriggerDistance(self.vehicle)) and AutoDrive.isVehicleInBunkerSiloArea(self.vehicle) then
                -- vehicle enters drive through bunker silo
                self:fpCap(12, "entrée du silo couloir")
                maxSpeedDiff = 3
            else
                local isInRangeToLoadUnloadTarget = AutoDrive.isInRangeToLoadUnloadTarget(self.vehicle) and self.distanceToTarget <= AutoDrive.getMaxTriggerDistance(self.vehicle)
                if isInRangeToLoadUnloadTarget == true then
                    self:fpCap(5, "près du point de chargement / déchargement")
                end
            end
        end
        self.heldSpeedLimit = self.speedLimit
        self.heldMaxSpeedDiff = maxSpeedDiff
        self.heldSpeedLimitPath = self.wayPoints
    end

    local beforeModules = self.speedLimit
    self:applyDrivingModulesSpeedLimit(dt) -- FarmPilot : approche d'un obstacle, écart, voir DrivePathModuleObstacles.lua
    if self.speedLimit < beforeModules - 0.01 then
        self.fpSpeedWhyNow = "obstacle, croisement ou écart (modules de conduite)"
    else
        self.fpSpeedWhyNow = self.fpSpeedWhy
    end
    self:fpTraceSlow()

    local maxAngle = 60
    if self.vehicle.maxRotation then
        if self.vehicle.maxRotation > (2 * math.pi) then
            maxAngle = self.vehicle.maxRotation
        else
            maxAngle = math.deg(self.vehicle.maxRotation)
        end
    end

    self.targetX, self.targetZ = self:getLookAheadTarget()
    local lx, lz = AutoDrive.getDriveDirection(self.vehicle, self.targetX, y, self.targetZ)
    if self.vehicle.getAISteeringNode ~= nil then
        lx, lz = AutoDrive.getDriveDirection(self.vehicle, self.targetX, y, self.targetZ, self.vehicle:getAISteeringNode())
    end

    local obstacleDetected = self.vehicle.ad.collisionDetectionModule:hasDetectedObstable(dt)
    -- FarmPilot : croisement, intersection, écart, virage serré, contournement, approche, voir DrivePathModuleObstacles.lua
    local handled
    handled, obstacleDetected = self:handleDrivingModules(dt, obstacleDetected)
    if handled then
        return
    end
    if obstacleDetected then
        if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
            AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:followWaypoints - stopVehicle")
        end
        self.vehicle.ad.specialDrivingModule:stopVehicle((not self:isOnRoadNetwork()), lx, lz)
        self.vehicle.ad.specialDrivingModule:update(dt)
        self.pushX = nil -- FarmPilot : pousse sans avancer, voir DrivePathModuleStuck.lua
    else
        self.vehicle.ad.specialDrivingModule:releaseVehicle()
        local speedDiff = (self.vehicle.lastSpeedReal * 3600) - self.speedLimit
        -- Allow active braking if vehicle is not 'following' targetSpeed precise enough
        if speedDiff <= 0.25 then
            self.brakeHysteresisActive = false
        end
        if (speedDiff > maxSpeedDiff) or self.brakeHysteresisActive then
            self.brakeHysteresisActive = true
            
            self.acceleration = -math.min(0.6, speedDiff * 0.05)
        end
        
        -- if self.vehicle.getAISteeringNode ~= nil then
        --     local aix, aiy, aiz = getWorldTranslation(self.vehicle:getAISteeringNode())            
        --     ADDrawingManager:addLineTask(aix, aiy+3, aiz, self.targetX, y+3, self.targetZ, 1, 1, 0, 0)
        -- else            
        --     ADDrawingManager:addLineTask(x, y+3, z, self.targetX, y+3, self.targetZ, 1, 1, 0, 0)
        -- end
        if self.vehicle.startMotor then
            if not self.vehicle:getIsMotorStarted() and self.vehicle:getCanMotorRun() and not self.vehicle.ad.specialDrivingModule:shouldStopMotor() then
                self.vehicle:startMotor()
            end
        end
        self.vehicle.ad.trailerModule:handleTrailerReversing(false)
        AutoDrive.driveInDirection(self.vehicle, dt, maxAngle, self.acceleration, 0.8, maxAngle, true, true, lx, lz, self.speedLimit, 1)
        self:checkIfPushing(dt) -- FarmPilot : pousse sans avancer, voir DrivePathModuleStuck.lua
        --local worldX, _, worldZ = AutoDrive.worldToLocal(self.vehicle, self.targetX, y, self.targetZ)
        --print("dt: " .. dt .. " acc: " .. self.acceleration .. " x: " .. worldX .. " z: " .. worldZ .. " speedLimit: " .. self.speedLimit)
        --AIVehicleUtil.driveToPoint(self.vehicle, dt, self.acceleration, true, true, worldX, worldZ, self.speedLimit)

        -- local tX, _, tZ = worldToLocal(self.vehicle:getAISteeringNode(), self.targetX, y, self.targetZ)
        -- AIVehicleUtil.driveToPoint(self.vehicle, dt, self.acceleration, true, true, tX, tZ, self.speedLimit)
    end
end

function ADDrivePathModule:handleReachedWayPoint()
    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:handleReachedWayPoint")
    end
    -- while driving forward the lastUsedWayPoint could be used to continue in next drive
    self.lastUsedWayPoint = self:getCurrentWayPoint()
    if self:getNextWayPoint() ~= nil then
        self:switchToNextWayPoint()
    else
        self:reachedTarget()
    end
end

function ADDrivePathModule:reachedTarget()
    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:reachedTarget")
    end
    if ADGraphManager.noteArrival ~= nil then FarmPilotCall(ADGraphManager.noteArrival, self.vehicle, self:getLastWayPointId()) end -- FarmPilot (15/11) : point d'arrivée, départ de la route suivante, voir GraphManagerStart.lua
    if FPPlanDirection ~= nil and FPPlanDirection.noteRoute ~= nil then FarmPilotCall(FPPlanDirection.noteRoute, self.vehicle, self.wayPoints) end -- FarmPilot (18/11) : route suivie jusqu'au champ, sens des tours AUTO, voir FieldPlanDirection.lua
    if self:getIsReversing() then
        -- while driving reverse the lastUsedWayPoint might be far away or not feasable to continue, so do not use it
        self.lastUsedWayPoint = nil
    end
    self.atTarget = true
    self.wayPoints = nil
    self.currentWayPoint = 0
end

function ADDrivePathModule:isTargetReached()
    if self.vehicle.spec_locomotive and self.vehicle.ad and self.vehicle.ad.trainModule then
        -- train
        return self.vehicle.ad.trainModule:isTargetReached()
    end
    return self.atTarget
end

-- To differentiate between waypoints on the road and ones created from pathfinder
function ADDrivePathModule:isOnRoadNetwork()
    return (self.wayPoints ~= nil and self:getCurrentWayPoint() ~= nil and not self:getCurrentWayPoint().isPathFinderPoint)
end

function ADDrivePathModule:getWayPoints()
    return self.wayPoints, self:getCurrentWayPointIndex()
end

function ADDrivePathModule:getLastWayPoint()
    if self.wayPoints ~= nil then
        return self.wayPoints[#self.wayPoints]
    end
    return nil
end

function ADDrivePathModule:getLastWayPointId()
    local lastWp = self:getLastWayPoint()
    if lastWp ~= nil then
        return lastWp.id
    end
    return -1
end

function ADDrivePathModule:getCurrentLookAheadDistance()
    local totalMass = self.vehicle:getTotalMass(false)
    local massFactor = math.max(1, math.min(3, (totalMass + 20) / 30))
    local speedFactor = math.max(0.25, math.min(4, (((self.vehicle.lastSpeedReal * 3600) + 10) / 20.0)))
    if speedFactor <= 1 then
        massFactor = math.min(speedFactor, massFactor)
    end
    return math.min(ADDrivePathModule.LOOKAHEADDISTANCE * massFactor * speedFactor, 150)
end

function ADDrivePathModule:getHighestApproachingAngle()
    self.turnAngle = 0
    self.distanceToLookAhead = self:getCurrentLookAheadDistance()
    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_DEVINFO, "ADDrivePathModule:getHighestApproachingAngle -> Lookahead distance: " .. self.distanceToLookAhead)
    end
    local pointsToLookAhead = ADDrivePathModule.MAXLOOKAHEADPOINTS
    local x, y, z = getWorldTranslation(self.vehicle.components[1].node)

    if self:getCurrentWayPointIndex() + 2 >= #self.wayPoints then
        return 0
    end

    local baseDistance = MathUtil.vector2Length(self:getCurrentWayPoint().x - x, self:getCurrentWayPoint().z - z)

    local highestAngle = 0
    local doneCheckingRoute = false
    local currentLookAheadPoint = 1
    while not doneCheckingRoute and currentLookAheadPoint <= pointsToLookAhead do
        if self.wayPoints[self:getCurrentWayPointIndex() + currentLookAheadPoint] ~= nil then
            local wp_ahead = self.wayPoints[self:getCurrentWayPointIndex() + currentLookAheadPoint]
            local wp_current = self.wayPoints[self:getCurrentWayPointIndex() + currentLookAheadPoint - 1]
            local wp_ref = self.wayPoints[self:getCurrentWayPointIndex() + currentLookAheadPoint - 2]
            if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
                AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_DEVINFO, "ADDrivePathModule:getHighestApproachingAngle -> wp_ahead: " .. wp_ahead.x .. " / " .. wp_ahead.z)
                AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_DEVINFO, "ADDrivePathModule:getHighestApproachingAngle -> wp_current: " .. wp_current.x .. " / " .. wp_current.z)
                AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_DEVINFO, "ADDrivePathModule:getHighestApproachingAngle -> wp_ref: " .. wp_ref.x .. " / " .. wp_ref.z)
            end
            local angle = AutoDrive.angleBetween({x = wp_ahead.x - wp_current.x, z = wp_ahead.z - wp_current.z}, {x = wp_current.x - wp_ref.x, z = wp_current.z - wp_ref.z})

            if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
                AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_DEVINFO, "ADDrivePathModule:getHighestApproachingAngle -> angle: " .. angle)
            end

            self.turnAngle = self.turnAngle + math.clamp(angle, -90, 90)

            angle = math.abs(angle)

            if MathUtil.vector2Length(self:getCurrentWayPoint().x - wp_ahead.x, self:getCurrentWayPoint().z - wp_ahead.z) <= (self.distanceToLookAhead - baseDistance) then
                if angle < 180 then
                    highestAngle = math.max(highestAngle, angle)
                end
            else
                doneCheckingRoute = true
            end
        else
            doneCheckingRoute = true
        end
        currentLookAheadPoint = currentLookAheadPoint + 1
    end

    return highestAngle

    --new function. Take the angle of the current ref node and then go through x-points until the distance (not geometric but pathwise) is bigger than y-
    -- 1.) Take the angle of the current ref node and then go through x-points until the distance (not geometric but pathwise) is bigger than y
    -- 2.) Increase ref node index
    -- 3.) Repeat until either index > ADDrivePathModule.MAXLOOKAHEADPOINTS or ref node distance (geometric) > distanceToLookAhead
    --[[
    local refNodeIndex = self:getCurrentWayPointIndex()
    local lookAheadIndex = 1
    local wp_ref = self.wayPoints[refNodeIndex]
    local refNodeDistance = MathUtil.vector2Length(wp_ref.x - x, wp_ref.z - z)
    local wp_current = self.wayPoints[refNodeIndex + lookAheadIndex]
    local wp_ahead = self.wayPoints[refNodeIndex + lookAheadIndex + 1]
    local refVector = {x = wp_current.x - wp_ref.x, z = wp_current.z - wp_ref.z}
    local nextVector = {x = wp_ahead.x - wp_current.x, z = wp_ahead.z - wp_current.z}
    local maxAngle = math.abs(AutoDrive.angleBetween(nextVector, refVector))

    while refNodeIndex < (self:getCurrentWayPointIndex() + self.MAXLOOKAHEADPOINTS) and refNodeDistance < self.distanceToLookAhead and (refNodeIndex + 1) < #self.wayPoints do
        lookAheadIndex = 1
        while self:getDistanceBetweenWayPoints(refNodeIndex, refNodeIndex + lookAheadIndex) < 15 and (refNodeIndex + lookAheadIndex + 1) < #self.wayPoints do
            wp_current = self.wayPoints[refNodeIndex + lookAheadIndex]
            wp_ahead = self.wayPoints[refNodeIndex + lookAheadIndex + 1]
            nextVector = {x = wp_ahead.x - wp_current.x, z = wp_ahead.z - wp_current.z}
            maxAngle = math.max(maxAngle, math.abs(AutoDrive.angleBetween(nextVector, refVector)))
            
            lookAheadIndex = lookAheadIndex + 1
        end
        refNodeIndex = refNodeIndex + 1
        wp_ref = self.wayPoints[refNodeIndex]
        refNodeDistance = self:getDistanceBetweenWayPoints(self:getCurrentWayPointIndex(), refNodeIndex)
        wp_current = self.wayPoints[refNodeIndex + 1]
        refVector = {x = wp_current.x - wp_ref.x, z = wp_current.z - wp_ref.z}
    end
    --print("MaxAngle: " .. maxAngle)
    return maxAngle
    --]]
end

function ADDrivePathModule:getDistanceBetweenWayPoints(indexStart, indexTarget)
    local distance = 0
    while indexStart < indexTarget do
        local wpStart = self.wayPoints[indexStart]
        local wpNext = self.wayPoints[indexStart + 1]
        distance = distance + MathUtil.vector2Length(wpStart.x - wpNext.x, wpStart.z - wpNext.z)
        indexStart = indexStart + 1
    end

    return distance
end

function ADDrivePathModule:getApproachingHeightDiff()
    local heightDiff = 0
    local maxLookAhead = 10
    local maxLookAheadDistance = 20
    local lookAhead = 1
    for i = 1, maxLookAhead do
        if self.wayPoints ~= nil and self:getCurrentWayPointIndex() ~= nil and self:getCurrentWayPoint() ~= nil and (self:getCurrentWayPointIndex() + lookAhead) <= #self.wayPoints then
            local p1 = self.wayPoints[self:getCurrentWayPointIndex()]
            local p2 = self.wayPoints[self:getCurrentWayPointIndex() + lookAhead]
            local refNodeDistance = self:getDistanceBetweenWayPoints(self:getCurrentWayPointIndex(), self:getCurrentWayPointIndex() + lookAhead)
            if refNodeDistance <= maxLookAheadDistance then
                heightDiff = heightDiff + (p2.y - p1.y)
            end
            lookAhead = lookAhead + 1
        end
    end
    return heightDiff
end

function ADDrivePathModule:getMaxSpeedForAngle(angle)
    local maxSpeed = math.huge

    if angle < 5 then
        maxSpeed = math.huge
    elseif angle < 50 then
        maxSpeed = 12 + 48 * (1 - math.clamp((angle - 5), 0, 25) / (30 - 5))
    elseif angle >= 50 then
        maxSpeed = 3
    end

    self.maxAngle = angle
    self.maxAngleSpeed = maxSpeed * 1.0 * AutoDrive.getSetting("cornerSpeed", self.vehicle)

    return self.maxAngleSpeed
end

function ADDrivePathModule:getSpeedLimitBySteeringAngle()
    local steeringAngle = math.deg(math.abs(self.vehicle.rotatedTime))

    local maxSpeed = math.huge

    local maxAngle = 60
    if self.vehicle.maxRotation then
        if self.vehicle.maxRotation > (2 * math.pi) then
            maxAngle = self.vehicle.maxRotation
        else
            maxAngle = math.deg(self.vehicle.maxRotation)
        end
    end

    if steeringAngle > maxAngle * 0.95 then
        maxSpeed = 10
    end
    return maxSpeed
end

function ADDrivePathModule:getDistanceToLastWaypoint(maxLookAheadPar)
    local distance = math.huge
    local maxLookAhead = maxLookAheadPar
    if maxLookAhead == nil then
        maxLookAhead = 10
    end

    if self.wayPoints ~= nil and self:getCurrentWayPointIndex() ~= nil and self:getCurrentWayPoint() ~= nil and (self:getCurrentWayPointIndex() + maxLookAheadPar) >= #self.wayPoints then
        distance = 0
        local lookAhead = 1
        while self.wayPoints[self:getCurrentWayPointIndex() + lookAhead] ~= nil and lookAhead < maxLookAhead do
            local p1 = self.wayPoints[self:getCurrentWayPointIndex() + lookAhead]
            local p2 = self.wayPoints[self:getCurrentWayPointIndex() + lookAhead - 1]
            local pointDistance = MathUtil.vector2Length(p2.x - p1.x, p2.z - p1.z)
            if pointDistance ~= nil then
                distance = distance + pointDistance
            end
            lookAhead = lookAhead + 1
        end
    end

    return distance
end

function ADDrivePathModule:getNextWayPoint()
    return self.wayPoints[self:getNextWayPointIndex()]
end

function ADDrivePathModule:getNextWayPointId()
    local nWp = self:getNextWayPoint()
    if nWp ~= nil and nWp.id ~= nil then
        return nWp.id
    end
    return -1
end

function ADDrivePathModule:setCurrentWayPointIndex(waypointId)
    self.currentWayPoint = waypointId
    self.vehicle.ad.stateModule:setCurrentWayPointId(self:getCurrentWayPointId())
    self.vehicle.ad.stateModule:setNextWayPointId(self:getNextWayPointId())
end

function ADDrivePathModule:getCurrentWayPointIndex()
    return self.currentWayPoint
end

function ADDrivePathModule:getCurrentWayPoint()
    if self.wayPoints ~= nil then
        return self.wayPoints[self:getCurrentWayPointIndex()]
    end

    return nil
end

function ADDrivePathModule:getCurrentWayPointId()
    local nWp = self:getCurrentWayPoint()
    if nWp ~= nil and nWp.id ~= nil then
        return nWp.id
    end
    return -1
end

function ADDrivePathModule:getNextWayPointIndex()
    return self:getCurrentWayPointIndex() + 1
end

function ADDrivePathModule:switchToNextWayPoint()
    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:switchToNextWayPoint")
    end
    self:setCurrentWayPointIndex(self:getNextWayPointIndex())
    self.minDistanceToNextWp = math.huge

    local isReverse, _, _ = self:checkForReverseSection()
    if isReverse ~= self.isReversing then
        self.isReversing = isReverse
        self.vehicle.ad.specialDrivingModule:reset()
        self.vehicle.ad.specialDrivingModule.currentWayPointIndex = self:getCurrentWayPointIndex()
    end
end

ADDrivePathModule.ARTIC_LOOK_TIME = 0.6 -- (28/11) s : visée d'une machine articulée allongée de la route faite en ce temps
ADDrivePathModule.ARTIC_LOOK_MAX = 12   -- m

function ADDrivePathModule:getLookAheadTarget()
    --start driving to the nextWayPoint when closing in on current waypoint in order to avoid harsh steering angles and oversteering

    local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
    if self.vehicle.getAISteeringNode ~= nil then
        x, _, z = getWorldTranslation(self.vehicle:getAISteeringNode())
    end

    local wp_current = self:getCurrentWayPoint()
    if wp_current == nil then
        return x, z
    end

    local distanceToCurrentTarget = MathUtil.vector2Length(x - wp_current.x, z - wp_current.z)
    local lookAheadDistance = self.min_lookAhead
    -- (28/11, chargeuse articulée L180H sur route : zigzag même en ligne droite, largeur aux pneus 3,09 <-> 3,34 m
    -- toutes les 2 s) machine articulée : visée de 3 m fixe quelle que soit la vitesse (0,3 s à 38 km/h) ; visée
    -- allongée avec la vitesse (ARTIC_LOOK_TIME s de route), au plus ARTIC_LOOK_MAX m
    if self.isArticulated == nil then
        self.isArticulated = self.vehicle.spec_articulatedAxis ~= nil and self.vehicle.spec_articulatedAxis.componentJoint ~= nil
    end
    if self.isArticulated and ADDrivePathModule.ARTIC_LOOK_TIME > 0 then
        local v = math.abs(self.vehicle.lastSpeedReal or 0) * 1000
        lookAheadDistance = math.min(math.max(lookAheadDistance, lookAheadDistance + v * ADDrivePathModule.ARTIC_LOOK_TIME), ADDrivePathModule.ARTIC_LOOK_MAX)
    end
    local lookAheadRemaining = lookAheadDistance - distanceToCurrentTarget

    local lookAheadID = 0
    local wp_ahead = wp_current
    local distanceToNextTarget = 0

    while lookAheadRemaining > distanceToNextTarget do
        lookAheadRemaining = lookAheadRemaining - distanceToNextTarget
        lookAheadID = lookAheadID + 1

        local wp_next = self.wayPoints[self:getCurrentWayPointIndex() + lookAheadID]
        -- the point where a bend manoeuvre backs up lies behind: the line ends here
        if wp_next == nil or wp_next.cornerReverse ~= nil or ADGraphManager:isReverseRoad(wp_ahead, wp_next) then
            break
        end
        wp_current, wp_ahead = wp_ahead, wp_next
        distanceToNextTarget = MathUtil.vector2Length(wp_current.x - wp_ahead.x, wp_current.z - wp_ahead.z)
    end

    local targetX, targetZ = wp_current.x, wp_current.z
    if lookAheadRemaining > 0.1 and distanceToNextTarget > 0.1 then
        local length = math.min(lookAheadRemaining, distanceToNextTarget)
        local addX, addZ = MathUtil.vector2SetLength(wp_ahead.x - wp_current.x, wp_ahead.z - wp_current.z, length)
        targetX = targetX + addX
        targetZ = targetZ + addZ
    end
    -- FarmPilot : ligne suivie décalée pendant un écart, voir DrivePathModuleObstacles.lua
    targetX, targetZ = self:applyLateralOffset(targetX, targetZ, wp_current, wp_ahead, distanceToNextTarget, x, z)

    if AutoDrive.isEditorModeEnabled() and AutoDrive.getDebugChannelIsSet(AutoDrive.DC_VEHICLEINFO) then
        ADDrawingManager:addLineTask(x, y+2.2, z, wp_current.x, y+2.2, wp_current.z, 1.5, 0, 0, 1)
        ADDrawingManager:addLineTask(x, y+2.3, z, wp_ahead.x, y+2.4, wp_ahead.z, 1.5, 1, 0, 0)
        ADDrawingManager:addLineTask(x, y+2.4, z, targetX, y+2.6, targetZ, 1.5, 0, 1, 0)
        ADDrawingManager:addLineTask(targetX, y+2.4, targetZ, targetX, y+5, targetZ, 1.5, 0, 1, 0)
    end
    return targetX, targetZ
end

function ADDrivePathModule:checkActiveAttributesSet(dt)
    if self.vehicle.isServer then
        self.vehicle.forceIsActive = true
        self.vehicle.spec_motorized.stopMotorOnLeave = false
        self.vehicle.spec_enterable.disableCharacterOnLeave = false

        if self.vehicle.spec_aiVehicle ~= nil and self.vehicle.spec_aiVehicle.aiTrafficCollisionTranslation ~= nil then
            self.vehicle.spec_aiVehicle.aiTrafficCollisionTranslation[2] = -1000
        end

        if ((g_updateLoopIndex + self.vehicle.id) % AutoDrive.PERF_FRAMES == 0) then
            if self.vehicle.setBeaconLightsVisibility ~= nil and AutoDrive.getSetting("useBeaconLights", self.vehicle) then
                local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
                if not AutoDrive.checkIsOnField(x, y, z) and self.vehicle:getIsMotorStarted() then
                    self.vehicle:setBeaconLightsVisibility(true)
                else
                    self.vehicle:setBeaconLightsVisibility(false)
                end
            end
            -- (09/11) ancien clignotant d'AutoDrive retiré : remplacé par celui de FarmPilot (Addon/TurnLights.lua,
            -- TurnLightsBends.lua), qui garde le réglage « Clignotant automatique » (blinkValue)
        end

    end
end

function ADDrivePathModule:checkIfStuck(dt)
    if self.vehicle.isServer then
        local wp = self:getCurrentWayPoint()
        local manoeuvre = self:isModuleManoeuvring() -- FarmPilot : voir DrivePathModuleStuck.lua
        if not self.vehicle.ad.specialDrivingModule:isStoppingVehicle() and wp ~= nil and not manoeuvre then
            local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
            local distanceToNextWayPoint = MathUtil.vector2Length(x - wp.x, z - wp.z)
            self.minDistanceTimer:timer(distanceToNextWayPoint >= self.minDistanceToNextWp, 8000, dt)
            self.minDistanceToNextWp = math.min(self.minDistanceToNextWp, distanceToNextWayPoint)
            if self.minDistanceTimer:done() then
                self:handleBeingStuck()
            end
        else
            self.minDistanceTimer:timer(false)
        end
    end
end

function ADDrivePathModule:handleBeingStuck()
    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_VEHICLEINFO, "handleBeingStuck")
    end
    if self.vehicle.isServer then
        -- FarmPilot : le mode se rattrape seul, ou recul et contournement avant la remise à zéro, voir DrivePathModuleStuck.lua
        if self:tryRecoverFromStuck() then
            return
        end
        AutoDriveMessageEvent.sendMessageOrNotification(self.vehicle, ADMessagesManager.messageTypes.ERROR, "$l10n_AD_Driver_of; %s $l10n_AD_got_stuck;", 5000, self.vehicle.ad.stateModule:getName())
        self.vehicle.ad.taskModule:stopAndRestartAD()
    end
end

function ADDrivePathModule:checkForReverseSection()
    -- returns [current segment is reversed], [current segment is the last forward segment], [current segment is the last reverse segment]
    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_VEHICLEINFO, "checkForReverseSection start")
    end

    if self.wayPoints == nil or self:getCurrentWayPointIndex() < 1 or #self.wayPoints <= self:getCurrentWayPointIndex() + 1 then
        if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
            AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_PATHINFO, "ADDrivePathModule:checkForReverseSection wpIdx=%d - first or last segment"
            , self:getCurrentWayPointIndex())
        end
        return self.isReversing, false, false
    end

    -- check current segment (required either way)
    local wp_ref = self.wayPoints[self:getCurrentWayPointIndex() - 1]
    local wp_current = self.wayPoints[self:getCurrentWayPointIndex() - 0]
    local wp_ahead = self.wayPoints[self:getCurrentWayPointIndex() + 1]

    local isReverse = ADGraphManager:isReverseRoad(wp_ref, wp_current)
    local aheadIsReverse = ADGraphManager:isReverseRoad(wp_current, wp_ahead)

    if self.isReversing then
        -- we're allowed to continue reversing on dual segments
        isReverse = isReverse or ADGraphManager:isDualRoad(wp_ref, wp_current)
        aheadIsReverse = aheadIsReverse or ADGraphManager:isDualRoad(wp_current, wp_ahead)
    end

    -- special case for harvester-task reversed sections
    isReverse = isReverse or Utils.getNoNil(wp_current.isReverse, false)
    isReverse = isReverse and not Utils.getNoNil(wp_current.isForward, false)
    aheadIsReverse = aheadIsReverse or Utils.getNoNil(wp_ahead.isReverse, false)
    aheadIsReverse = aheadIsReverse and not Utils.getNoNil(wp_ahead.isForward, false)

    local angle = AutoDrive.angleBetween({x = wp_ahead.x - wp_current.x, z = wp_ahead.z - wp_current.z}, {x = wp_current.x - wp_ref.x, z = wp_current.z - wp_ref.z})
    local isSteepTurn = math.abs(angle) > 100

    local isLastForwardSection = not isReverse and aheadIsReverse and isSteepTurn
    local isLastReverseSection = isReverse and not aheadIsReverse and isSteepTurn

    if AutoDrive.getDebugChannelIsSet(AutoDrive.DC_PATHINFO) then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_VEHICLEINFO, "checkForReverseSection end - isReverse %s isLastForwardSection %s isLastReverseSection %s"
        , tostring(isReverse), tostring(isLastForwardSection), tostring(isLastReverseSection))
    end
    return isReverse, isLastForwardSection, isLastReverseSection
end

-- ------------------------------------------------------------------------------------------------------------
-- Trace « qui freine » (versions privées) : sous SLOW_KMH en marche avant, la limite qui a gagné, une ligne par
-- changement de cause (et au plus toutes les SLOW_EVERY ms)
-- ------------------------------------------------------------------------------------------------------------
ADDrivePathModule.SLOW_KMH = 10
ADDrivePathModule.SLOW_EVERY = 5000

function ADDrivePathModule:fpCap(limit, why)
    if type(limit) == "number" and limit < self.speedLimit - 0.01 then
        self.speedLimit = limit
        self.fpSpeedWhy = why
    end
end

function ADDrivePathModule:fpSpeedWhyIf(before, why)
    if type(before) == "number" and self.speedLimit < before - 0.01 then
        self.fpSpeedWhy = why
    end
end

function ADDrivePathModule:fpTraceSlow()
    local v = self.vehicle
    if type(self.speedLimit) ~= "number" or self.speedLimit >= ADDrivePathModule.SLOW_KMH or v.lastSpeedReal == nil then
        self.fpSlowLast = nil
        return
    end
    local why = tostring(self.fpSpeedWhyNow or "?")
    local now = g_time or 0
    if self.fpSlowLast == why and (self.fpSlowAt or 0) + ADDrivePathModule.SLOW_EVERY > now then
        return
    end
    if self.fpSlowLast == why then
        return -- même cause : une seule ligne
    end
    self.fpSlowLast, self.fpSlowAt = why, now
    local task = v.ad.taskModule ~= nil and v.ad.taskModule:getActiveTask() or nil
    print(string.format("[AD-Vitesse] %s : limite %.1f km/h (roule à %.1f km/h) : %s, point %s/%s, tâche %s",
        tostring(v.ad.stateModule:getName()), self.speedLimit, v.lastSpeedReal * 3600, why,
        tostring(self:getCurrentWayPointIndex()), tostring(#(self.wayPoints or {})), tostring(task ~= nil and task.taskType or "?")))
end

-- [FP-DEBUT benne-vitesse-approche]
-- ============================================================================================================
-- Benne qui rejoint une machine à trémie arrêtée : elle ralentit petit à petit jusqu'à sa place.
-- Vu le 24/12 (1.8.0.1, 14:39:06 à 14:39:28) : benne appelée quand la Varitron roulait encore, trajet recalculé vers le
-- bras une fois la Varitron arrêtée : 102 m en 19 s, 7 m trop loin. Le freinage de fin de route est coupé pour cette
-- tâche (elle rejoint d'ordinaire une machine qui roule). Au passage suivant (14:39:52) il comptait le reste de point en
-- point sans ce qui sépare le tracteur du point visé : encore 19,2 km/h pour une limite de 9,8 au dernier point.
-- Ici : distance vraie depuis le tracteur, dès STOPPED_RAMP m, et le frein suit la limite à STOPPED_DEVIATION km/h près.
-- Machine qui roule, ensileuse : rien ne change.
-- ============================================================================================================
ADDrivePathModule.STOPPED_RAMP = 50      -- m avant la fin du trajet
ADDrivePathModule.STOPPED_END = 8        -- km/h dans les 8 derniers mètres
ADDrivePathModule.STOPPED_SLOPE = 0.35   -- km/h par mètre avant (50 m : 22,7 km/h ; 30 m : 15,7 ; 15 m : 10,5)
ADDrivePathModule.STOPPED_DEVIATION = 1  -- km/h au-dessus de la limite avant de freiner
ADDrivePathModule.STOPPED_MS = 3000      -- ms sans bouger (500 si elle attend une benne)

-- la machine à trémie que la benne rejoint, si elle est arrêtée ; nil sinon
function ADDrivePathModule:fpStoppedHarvester()
    local task = self.vehicle.ad.taskModule:getActiveTask()
    local combine = task ~= nil and task.combine or nil
    if combine == nil or combine.ad == nil or combine.ad.isChopper or combine.ad.noMovementTimer == nil then
        return nil
    end
    if task.taskType ~= "CatchCombinePipeTask" and (EmptyHarvesterTask == nil or task.STATE_UNLOADING ~= EmptyHarvesterTask.STATE_UNLOADING) then
        return nil
    end
    local still = combine.ad.noMovementTimer.elapsedTime
    local waiting = ADFpHarvestSignals ~= nil and ADFpHarvestSignals.isWaitingFull(combine)
    if still >= ADDrivePathModule.STOPPED_MS or (waiting and still > 500) then
        return combine
    end
    return nil
end

-- m à rouler de (x, z) jusqu'à la fin du trajet ; nil : plus de max
function ADDrivePathModule:fpRouteLeft(x, z, max)
    local points, k = self.wayPoints, self:getCurrentWayPointIndex()
    if points == nil or k == nil or points[k] == nil then
        return nil
    end
    local left = MathUtil.vector2Length(points[k].x - x, points[k].z - z)
    while left <= max and points[k + 1] ~= nil do
        left = left + MathUtil.vector2Length(points[k + 1].x - points[k].x, points[k + 1].z - points[k].z)
        k = k + 1
    end
    return left <= max and left or nil
end

function ADDrivePathModule:fpStoppedHarvesterRamp(x, z, maxSpeedDiff)
    if self:isOnRoadNetwork() then
        return maxSpeedDiff
    end
    local combine = self:fpStoppedHarvester()
    local left = combine ~= nil and self:fpRouteLeft(x, z, ADDrivePathModule.STOPPED_RAMP) or nil
    if left == nil then
        return maxSpeedDiff
    end
    self:fpCap(ADDrivePathModule.STOPPED_END + math.max(0, left - 8) * ADDrivePathModule.STOPPED_SLOPE, "machine arrêtée devant")
    -- deux lignes par trajet : au début du freinage, puis dans les 8 derniers mètres
    local step = left > 8 and 1 or 2
    if self.fpRampRoute ~= self.wayPoints or self.fpRampStep < step then
        self.fpRampRoute, self.fpRampStep = self.wayPoints, step
        print(string.format("[AD-Vitesse] %s : %s arrêtée devant, encore %.0f m, roule à %.1f km/h, limite %.1f km/h%s", tostring(self.vehicle.ad.stateModule:getName()),
            tostring(combine:getName()), left, (self.vehicle.lastSpeedReal or 0) * 3600, self.speedLimit, step == 1 and " : elle ralentit petit à petit" or ""))
    end
    return math.min(maxSpeedDiff, ADDrivePathModule.STOPPED_DEVIATION)
end
-- [FP-FIN benne-vitesse-approche]
