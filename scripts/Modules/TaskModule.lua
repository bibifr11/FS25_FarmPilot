ADTaskModule = {}

ADTaskModule.DONT_PROPAGATE = 1

function ADTaskModule:new(vehicle)
    local o = {}
    setmetatable(o, self)
    self.__index = self
    o.vehicle = vehicle
    o.tasks = Queue:new()
    ADTaskModule.reset(o)
    return o
end

function ADTaskModule:reset()
    while self.tasks:Count() > 0 do
        local task = self.tasks:Dequeue()
        if task.doRestart ~= nil then
            task:doRestart()
            break
        end
    end

    self.tasks:Clear()
    self.activeTask = nil
    self:onTaskChange()
    self.lastTaskInfo = ""
end

function ADTaskModule:addTask(newTask)
    self.tasks:Enqueue(newTask)
end

function ADTaskModule:getActiveTask()
    return self.activeTask
end

function ADTaskModule:setCurrentTaskFinished(stoppedFlag)
    if stoppedFlag == nil or stoppedFlag ~= ADTaskModule.DONT_PROPAGATE then
        if self.currentMode == nil then
            self.currentMode = self.vehicle.ad.stateModule:getCurrentMode()
        end
        if self.currentMode and self.currentMode.handleFinishedTask then
            -- call handleFinishedTask for the mode it was initiated
            self.currentMode:handleFinishedTask()
        end
    end

    self.activeTask = nil

    if not self.vehicle.spec_locomotive then
        self:RefuelIfNeeded()
        self:RepairIfNeeded()
        if self.activeTask == nil and FarmPilotCall ~= nil then FarmPilotCall(self.fpRefuelOnTheWay, self) end -- [FP Plein-sur-le-chemin] sous 60 %, pompe à moins de 300 m de détour
    end

    -- No refuel needed or no refuel trigger available
    if self.activeTask == nil then
        self.activeTask = self.tasks:Dequeue()
    end

    if self.activeTask ~= nil then
        self:onTaskChange()
        if ADFoldGuard ~= nil then FarmPilotCall(ADFoldGuard.beforeRoadTask, self.vehicle, self.activeTask) end -- plein ou atelier : outil replié avant de partir, voir AutoDriveFoldGuard.lua
        self.activeTask:setUp()
        self.currentMode = self.vehicle.ad.stateModule:getCurrentMode()
    end
end

function ADTaskModule:abortCurrentTask(abortMessage)
    if abortMessage ~= nil then
        AutoDrive.printMessage(self.vehicle, abortMessage)
    end
    if self.activeTask ~= nil then
        self.activeTask:abort()
    end
    self.activeTask = nil
    self:onTaskChange()
end

function ADTaskModule:abortAllTasks()
    if self.activeTask ~= nil then
        self.activeTask:abort()
    end
    self.tasks:Clear()
    self.activeTask = nil
    self:onTaskChange()
end

function ADTaskModule:stopAndRestartAD()
    self:abortAllTasks()
    self:addTask(StopAndDisableADTask:new(self.vehicle, ADTaskModule.DONT_PROPAGATE, true))
end

function ADTaskModule:update(dt)
    if self.activeTask ~= nil and self.activeTask.update ~= nil then
        local taskInfo = self.activeTask:getI18nInfo()
        if ADDriveGoal ~= nil then taskInfo = ADDriveGoal.apply(self.vehicle, self.activeTask, taskInfo) end -- « Conduire - <but> », voir DriveGoal.lua
        self.activeTask:update(dt)
        self.vehicle.ad.stateModule:getCurrentMode():monitorTasks(dt)
        -- 28/10 18:28: while it waits (two-way track, red points, queue) or manoeuvres for another vehicle, the HUD says
        -- what for and for whom instead of the text of the task
        if ADTrafficYieldModule ~= nil and ADTrafficYieldModule.getWaitInfo ~= nil then
            local ok, waitInfo, withTask = FarmPilotCall(ADTrafficYieldModule.getWaitInfo, self.vehicle)
            if ok and waitInfo ~= nil then
                taskInfo = withTask and ADTrafficYieldModule.withTaskText(waitInfo, taskInfo) or waitInfo
            end
        end
        if self.lastTaskInfo ~= taskInfo then
            self:onTaskInfoChange(taskInfo)
        end
    else
        if not self.vehicle.spec_locomotive then
            self:RefuelIfNeeded()
            self:RepairIfNeeded()
        end
    
        -- No refuel needed or no refuel trigger available
        if self.activeTask == nil then
            self.activeTask = self.tasks:Dequeue()
        end
        
        if self.activeTask ~= nil then
            if ADFoldGuard ~= nil then FarmPilotCall(ADFoldGuard.beforeRoadTask, self.vehicle, self.activeTask) end -- plein ou atelier : outil replié avant de partir, voir AutoDriveFoldGuard.lua
            self.activeTask:setUp()
            self.currentMode = self.vehicle.ad.stateModule:getCurrentMode()
        end
        self:onTaskChange()
    end
end

function ADTaskModule:hasToRefuel()
    if self.vehicle.ad.fpFuelRun then return false end -- plein du mode Autonome en cours, voir AutonomousFuel.lua
    local ret = false
    if AutoDrive.getSetting("autoRefuel", self.vehicle) or self.vehicle.ad.onRouteToRefuel then
        local refuelFillTypes = AutoDrive.getRequiredRefuels(self.vehicle, self.vehicle.ad.onRouteToRefuel)
        if #refuelFillTypes > 0 then
            ret = not self:shouldPostponeRefuel()
        end
    end
    return ret
end

-- below this fuel / DEF level the refuel is no longer postponed
ADTaskModule.REFUEL_EMERGENCY_LEVEL = 0.05
-- above this damage the workshop trip is no longer postponed
ADTaskModule.REPAIR_EMERGENCY_DAMAGE = 0.9

-- automatic refuel waits until the current job is done: nothing left on board and,
-- for a combine unloader, no harvester assigned. A refuel asked by the player
-- (onRouteToRefuel already set) or a nearly empty tank is never postponed.
function ADTaskModule:shouldPostponeRefuel()
    local vehicle = self.vehicle
    if vehicle.ad.onRouteToRefuel then
        return false
    end
    -- [FP-DEBUT Plein-benne-au-champ] seuil de secours = réglage du tracteur « Plein pendant le travail sous »
    -- (ADFuelRun.workThreshold : 5 à 20 %, Jamais = aucun plein pendant la tâche) ; sans lui, REFUEL_EMERGENCY_LEVEL
    local emergency = ADTaskModule.REFUEL_EMERGENCY_LEVEL
    if ADFuelRun ~= nil and ADFuelRun.workThreshold ~= nil then
        local ok, low = FarmPilotCall(ADFuelRun.workThreshold, vehicle)
        if ok then emergency = low or 0 end
    end
    -- [FP-FIN Plein-benne-au-champ]
    local spec = vehicle.spec_motorized
    if spec ~= nil and spec.consumersByFillTypeName ~= nil then
        for fillTypeName, consumer in pairs(spec.consumersByFillTypeName) do
            if not table.contains(AutoDrive.nonFillableFillTypes, fillTypeName)
                and vehicle:getFillUnitFillLevelPercentage(consumer.fillUnitIndex) < emergency then
                return false
            end
        end
    end

    return self:isJobRunning("refuel", "AD-Refuel")
end

-- the current job is not over: something still on board or, for a combine unloader,
-- still working for a harvester. Logs the reason once per change.
function ADTaskModule:isJobRunning(what, logTag)
    local vehicle = self.vehicle
    local reason = nil
    local mode = vehicle.ad.stateModule:getCurrentMode()
    if vehicle.ad.stateModule:getMode() == AutoDrive.MODE_UNLOAD and mode ~= nil and mode.state ~= nil
        and (mode.state == CombineUnloaderMode.STATE_DRIVE_TO_COMBINE or mode.state == CombineUnloaderMode.STATE_DRIVE_TO_PIPE
        or mode.state == CombineUnloaderMode.STATE_FOLLOW_COMBINE or mode.state == CombineUnloaderMode.STATE_ACTIVE_UNLOAD_COMBINE
        or mode.state == CombineUnloaderMode.STATE_FOLLOW_CURRENT_UNLOADER or mode.state == CombineUnloaderMode.STATE_REVERSE_FROM_BAD_LOCATION) then
        reason = "working for a harvester"
    -- [FP-DEBUT Plein-benne-au-champ] benne arrivée au champ de sa récolteuse : elle attend l'appel,
    -- revient du vidage ou y part, c'est toujours la même tâche. Le plein se fait entre deux tâches (départ,
    -- chantier fini), sinon seulement sous 5 % (REFUEL_EMERGENCY_LEVEL).
    elseif vehicle.ad.stateModule:getMode() == AutoDrive.MODE_UNLOAD and vehicle.ad.fpUnloaderOnField and not vehicle.ad.harvestJobDone then
        reason = "unloader on its harvest job (state " .. tostring(mode ~= nil and mode.getStateName ~= nil and mode:getStateName() or "?") .. ")"
    -- [FP-FIN Plein-benne-au-champ]
    elseif vehicle.ad.stateModule:getMode() == AutoDrive.MODE_AUTONOMOUS and mode ~= nil and mode.headerStage ~= nil then
        -- barre de coupe en cours (attente de la remorque, pose) : le plein attend qu'elle soit finie, la moissonneuse
        -- ne part pas du champ avec la barre montée
        reason = "header " .. tostring(mode.headerStage)
    elseif ADFieldWorkMode ~= nil and ADFieldWorkMode.isWorking ~= nil and ADFieldWorkMode.isWorking(vehicle) then reason = "FarmPilot field plan running" -- (17/11) jamais de plein pendant le travail du plan (sauf secours 5 %), voir AutonomousFieldWorkTank.lua
    else
        local units = AutoDrive.getAllUnits(vehicle)
        if units ~= nil and #units > 0 then
            local fillLevel, fillCapacity = AutoDrive.getAllFillLevels(units)
            if fillLevel > 0.01 * math.max(fillCapacity, 1) then
                reason = string.format("still loaded (%.0f / %.0f l)", fillLevel, fillCapacity)
            end
        end
    end
    self.postponedReasons = self.postponedReasons or {}
    if reason ~= nil then
        if self.postponedReasons[what] ~= reason then
            Logging.info("[%s] %s : %s postponed, %s (fuel %s)", logTag, tostring(vehicle.ad.stateModule:getName()), what, reason, ADTaskModule.fpFuelText(vehicle)) -- [FP Plein-benne-au-champ] niveau au log
        end
        self.postponedReasons[what] = reason
        return true
    end
    -- [FP Plein-benne-au-champ] pourquoi la tâche ne compte pas comme en cours (benne)
    if vehicle.ad.stateModule:getMode() == AutoDrive.MODE_UNLOAD and self.postponedReasons[what] ~= false then
        Logging.info("[%s] %s : %s allowed now (state %s, waited on field %s, job done %s, fuel %s)", logTag, tostring(vehicle.ad.stateModule:getName()), what, tostring(mode ~= nil and mode.getStateName ~= nil and mode:getStateName() or "?"), tostring(vehicle.ad.fpUnloaderOnField == true), tostring(vehicle.ad.harvestJobDone == true), ADTaskModule.fpFuelText(vehicle))
    end
    self.postponedReasons[what] = false
    return false
end

-- [FP-DEBUT Plein-benne-au-champ] niveaux carburant / AdBlue en texte pour le log
function ADTaskModule.fpFuelText(vehicle)
    local parts = {}
    local spec = vehicle ~= nil and vehicle.spec_motorized or nil
    if spec ~= nil and spec.consumersByFillTypeName ~= nil then
        for fillTypeName, consumer in pairs(spec.consumersByFillTypeName) do
            if not table.contains(AutoDrive.nonFillableFillTypes, fillTypeName) then
                table.insert(parts, string.format("%s %.0f %%", tostring(fillTypeName), 100 * vehicle:getFillUnitFillLevelPercentage(consumer.fillUnitIndex)))
            end
        end
    end
    return #parts > 0 and table.concat(parts, ", ") or "?"
end
-- [FP-FIN Plein-benne-au-champ]

-- [FP-DEBUT Plein-sur-le-chemin] entre deux trajets : sous 60 % de carburant ou d'AdBlue, si une pompe ne rallonge
-- le trajet suivant que de 300 m au plus, il y passe faire le plein. Seulement aux changements de tâche, et
-- seulement dans les modes qui roulent d'une destination à l'autre (le mode Autonome a son propre plein).
ADTaskModule.ON_THE_WAY_LEVEL = 0.60
ADTaskModule.ON_THE_WAY_DETOUR = 300
function ADTaskModule.isOnTheWayMode(mode)
    return mode == AutoDrive.MODE_UNLOAD or mode == AutoDrive.MODE_PICKUPANDDELIVER or mode == AutoDrive.MODE_DELIVERTO or mode == AutoDrive.MODE_LOAD
end

local function fpRouteLength(fromId, toId)
    if fromId == nil or toId == nil then return nil end
    if fromId == toId then return 0 end
    local wp = ADGraphManager:pathFromTo(fromId, toId, {}, nil)
    if wp == nil or #wp == 0 or wp[#wp].id ~= toId then return nil end
    local len = 0
    for i = 2, #wp do
        len = len + MathUtil.vector2Length(wp[i].x - wp[i - 1].x, wp[i].z - wp[i - 1].z)
    end
    return len
end

function ADTaskModule:fpRefuelOnTheWay()
    local vehicle = self.vehicle
    local ad = vehicle.ad
    if ad.fpFuelRun or ad.onRouteToRefuel or ad.onRouteToRepair or ad.onRouteToPark then return end
    if not AutoDrive.getSetting("autoRefuel", vehicle) then return end
    if not ADTaskModule.isOnTheWayMode(ad.stateModule:getMode()) then return end
    local spec = vehicle.spec_motorized
    if spec == nil or spec.consumersByFillTypeName == nil then return end
    local low = false
    for fillTypeName, consumer in pairs(spec.consumersByFillTypeName) do
        if not table.contains(AutoDrive.nonFillableFillTypes, fillTypeName)
            and vehicle:getFillUnitFillLevelPercentage(consumer.fillUnitIndex) < ADTaskModule.ON_THE_WAY_LEVEL then
            low = true
        end
    end
    if not low then return end
    -- prochaine tâche = un trajet vers une destination (la file n'est pas vidée : Peek décompte)
    local items = self.tasks:GetItems()
    local nextTask = items ~= nil and items[1] or nil
    local destId = nextTask ~= nil and nextTask.destinationID or nil
    if destId == nil or ADGraphManager:getWayPointById(destId) == nil then return end
    local startId = ADGraphManager:findMatchingWayPointForVehicle(vehicle)
    local direct = fpRouteLength(startId, destId)
    if direct == nil then return end
    local name = tostring(ad.stateModule:getName())
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local dest = ADGraphManager:getWayPointById(destId)
    local best, bestDetour = nil, math.huge
    for _, item in pairs(ADTriggerManager.getRefuelDestinations(vehicle, true)) do
        local marker = ADGraphManager:getMapMarkerById(item.mapMarkerID)
        local p = marker ~= nil and ADGraphManager:getWayPointById(marker.id) or nil
        -- tri à vol d'oiseau d'abord (une route n'est jamais plus courte), puis les deux routes
        if p ~= nil and MathUtil.vector2Length(p.x - x, p.z - z) + MathUtil.vector2Length(dest.x - p.x, dest.z - p.z) <= direct + ADTaskModule.ON_THE_WAY_DETOUR then
            local toPump = fpRouteLength(startId, marker.id)
            local fromPump = toPump ~= nil and fpRouteLength(marker.id, destId) or nil
            if fromPump ~= nil then
                local detour = toPump + fromPump - direct
                if detour < bestDetour then
                    best, bestDetour = item.mapMarkerID, detour
                end
            end
        end
    end
    if best ~= nil and bestDetour <= ADTaskModule.ON_THE_WAY_DETOUR then
        Logging.info("[AD-Refuel] %s : refuel on the way (fuel %s), pump %s, detour %.0f m (route %.0f m)", name, ADTaskModule.fpFuelText(vehicle), tostring(ADGraphManager:getMapMarkerById(best).name), math.max(bestDetour, 0), direct)
        ADHarvestManager:unregisterAsUnloader(vehicle)
        self.followingUnloader = nil
        self.combine = nil
        ad.onRouteToRefuel = true
        self.activeTask = RefuelTask:new(vehicle, ADGraphManager:getMapMarkerById(best).id)
    else
        Logging.info("[AD-Refuel] %s : fuel %s, no pump on the way (best detour %s, max %d m)", name, ADTaskModule.fpFuelText(vehicle), best ~= nil and string.format("%.0f m", bestDetour) or "none", ADTaskModule.ON_THE_WAY_DETOUR)
    end
end
-- [FP-FIN Plein-sur-le-chemin]

function ADTaskModule:RefuelIfNeeded()
    if self:hasToRefuel() then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_VEHICLEINFO, "ADTaskModule:RefuelIfNeeded hasToRefuel")
        local refuelDestinationMarkerID = ADTriggerManager.getClosestRefuelDestination(self.vehicle, self.vehicle.ad.onRouteToRefuel)
        if refuelDestinationMarkerID ~= nil then
            ADHarvestManager:unregisterAsUnloader(self.vehicle)
            self.followingUnloader = nil
            self.combine = nil
            self.vehicle.ad.onRouteToRefuel = true
            Logging.info("[AD-Refuel] %s : refuel started (fuel %s, state %s)", tostring(self.vehicle.ad.stateModule:getName()), ADTaskModule.fpFuelText(self.vehicle), tostring(self.vehicle.ad.stateModule:getCurrentMode() ~= nil and self.vehicle.ad.stateModule:getCurrentMode().getStateName ~= nil and self.vehicle.ad.stateModule:getCurrentMode():getStateName() or "-")) -- [FP Plein-benne-au-champ]
            self.activeTask = RefuelTask:new(self.vehicle, ADGraphManager:getMapMarkerById(refuelDestinationMarkerID).id)
        else
            self.vehicle.ad.isStoppingWithError = true
            self.vehicle:stopAutoDrive()
            AutoDriveMessageEvent.sendMessageOrNotification(self.vehicle, ADMessagesManager.messageTypes.ERROR, "$l10n_AD_Driver_of; %s $l10n_AD_No_Refuel_Station;", 5000, self.vehicle.ad.stateModule:getName())
        end
    end
end

function ADTaskModule:hasToRepair()
    local repairNeeded = false
    if self.vehicle.ad.onRouteToRepair then
        -- repair is forced by user or CP, so send vehicle to workshop independent of damage level
        return true
    end
    local maxDamage = 0
    if AutoDrive.getSetting("autoRepair", self.vehicle) then
        local attachedObjects = AutoDrive.getAllImplements(self.vehicle, true)
        for _, attachedObject in pairs(attachedObjects) do
            repairNeeded = repairNeeded or (attachedObject.spec_wearable ~= nil and attachedObject.spec_wearable.damage > 0.6)
            if attachedObject.spec_wearable ~= nil then
                maxDamage = math.max(maxDamage, attachedObject.spec_wearable.damage)
            end
        end
    end

    -- automatic repair waits until the current job is done, like the refuel
    if repairNeeded and maxDamage < ADTaskModule.REPAIR_EMERGENCY_DAMAGE and self:isJobRunning("repair", "AD-Repair") then
        return false
    end
    return repairNeeded
end

function ADTaskModule:RepairIfNeeded()
    if self:hasToRepair() then
        AutoDrive.debugPrint(self.vehicle, AutoDrive.DC_VEHICLEINFO, "ADTaskModule:RepairIfNeeded hasToRepair")
        local repairDestinationMarkerNodeID = AutoDrive:getClosestRepairTrigger(self.vehicle)
        if repairDestinationMarkerNodeID ~= nil then
            ADHarvestManager:unregisterAsUnloader(self.vehicle)
            self.followingUnloader = nil
            self.combine = nil
            self.activeTask = RepairTask:new(self.vehicle, repairDestinationMarkerNodeID.marker)
        else
            --self.vehicle.ad.isStoppingWithError = true
            --self.vehicle:stopAutoDrive()
            AutoDriveMessageEvent.sendMessageOrNotification(self.vehicle, ADMessagesManager.messageTypes.ERROR, "$l10n_AD_Driver_of; %s $l10n_AD_No_Repair_Station;", 5000, self.vehicle.ad.stateModule:getName())
        end
    end
end
    

function ADTaskModule:onTaskChange()
    local taskInfo = ""
    if self.activeTask ~= nil then
        taskInfo = self.activeTask:getI18nInfo()
        if ADDriveGoal ~= nil then taskInfo = ADDriveGoal.apply(self.vehicle, self.activeTask, taskInfo) end -- « Conduire - <but> », voir DriveGoal.lua
    end
    if self.lastTaskInfo ~= taskInfo then
        self:onTaskInfoChange(taskInfo)
    end
end

function ADTaskModule:onTaskInfoChange(taskInfo)
    self.vehicle.ad.stateModule:setCurrentTaskInfo(taskInfo)
    self.lastTaskInfo = taskInfo
end

function ADTaskModule:getNumberOfTasks()
    return self.tasks:Count()
end
