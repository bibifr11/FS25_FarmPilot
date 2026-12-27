-- [morceau] Speed : vitesse selon virages, pente et machine arrêtée. Suite de DrivePathModule.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADDrivePathModule = nil end -- [morceau]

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
