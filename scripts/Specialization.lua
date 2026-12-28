function AutoDrive.prerequisitesPresent(specializations)
    return (SpecializationUtil.hasSpecialization(AIVehicle, specializations)
    and SpecializationUtil.hasSpecialization(Motorized, specializations)
    and SpecializationUtil.hasSpecialization(Drivable, specializations)
    and SpecializationUtil.hasSpecialization(Enterable, specializations)
    )
    or
-- locomotive
    (
    SpecializationUtil.hasSpecialization(SplineVehicle, specializations)
    and SpecializationUtil.hasSpecialization(Drivable, specializations)
    and SpecializationUtil.hasSpecialization(Locomotive, specializations)
    )
end

function AutoDrive.registerEventListeners(vehicleType)
    for _, n in pairs(
        {
            "onUpdate",
            "onRegisterActionEvents",
            "onDelete",
            "onDrawUIInfo",
            "onPreLoad",
            "onPostLoad",
            "onLoad",
            "saveToXMLFile",
            "onReadStream",
            "onWriteStream",
            "onReadUpdateStream",
            "onWriteUpdateStream",
            "onUpdateTick",
            "onStartAutoDrive",
            "onStopAutoDrive",
            "onPostAttachImplement",
            "onPreDetachImplement",
            "onPostDetachImplement",
            "onEnterVehicle",
            "onLeaveVehicle",
            "onSetBroken",
            -- CP events, see ExternalInterface.lua
            "onCpFinished",
            "onCpEmpty",
            "onCpFull",
            "onCpFuelEmpty",
            "onCpBroken",
            -- Giants helper events
            "onAIJobFinished",
        }
    ) do
        SpecializationUtil.registerEventListener(vehicleType, n, AutoDrive)
    end
end

function AutoDrive.registerOverwrittenFunctions(vehicleType)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "getCanMotorRun",                       AutoDrive.getCanMotorRun)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "getIsAIActive",                        AutoDrive.getIsAIActive)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "getIsVehicleControlledByPlayer",       AutoDrive.getIsVehicleControlledByPlayer)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "getActiveFarm",                        AutoDrive.getActiveFarm)
    SpecializationUtil.registerOverwrittenFunction(vehicleType, "setBroken",                            AutoDrive.setBroken)

    -- Disables click to switch, if the user clicks on the hud or the editor mode is active.
    -- see ExternalInterface.lua
    if vehicleType.functions["enterVehicleRaycastClickToSwitch"] ~= nil then
        SpecializationUtil.registerOverwrittenFunction(vehicleType, "enterVehicleRaycastClickToSwitch", AutoDrive.enterVehicleRaycastClickToSwitch)
    end
end

function AutoDrive.registerFunctions(vehicleType)
    SpecializationUtil.registerFunction(vehicleType, "startAutoDrive", AutoDrive.startAutoDrive)
    SpecializationUtil.registerFunction(vehicleType, "stopAutoDrive", AutoDrive.stopAutoDrive)
    SpecializationUtil.registerFunction(vehicleType, "toggleMouse", AutoDrive.toggleMouse)
    SpecializationUtil.registerFunction(vehicleType, "updateWayPointsDistance", AutoDrive.updateWayPointsDistance)
    SpecializationUtil.registerFunction(vehicleType, "resetClosestWayPoint", AutoDrive.resetClosestWayPoint)
    SpecializationUtil.registerFunction(vehicleType, "resetWayPointsDistance", AutoDrive.resetWayPointsDistance)
    SpecializationUtil.registerFunction(vehicleType, "getWayPointsDistance", AutoDrive.getWayPointsDistance)
    SpecializationUtil.registerFunction(vehicleType, "getClosestWayPoint", AutoDrive.getClosestWayPoint)
    SpecializationUtil.registerFunction(vehicleType, "getClosestNotReversedWayPoint", AutoDrive.getClosestNotReversedWayPoint)
    SpecializationUtil.registerFunction(vehicleType, "getWayPointsInRange", AutoDrive.getWayPointsInRange)
    SpecializationUtil.registerFunction(vehicleType, "getWayPointIdsInRange", AutoDrive.getWayPointIdsInRange)
    SpecializationUtil.registerFunction(vehicleType, "onDrawEditorMode", AutoDrive.onDrawEditorMode)
    SpecializationUtil.registerFunction(vehicleType, "onDrawPreviews", AutoDrive.onDrawPreviews)
    SpecializationUtil.registerFunction(vehicleType, "updateClosestWayPoint", AutoDrive.updateClosestWayPoint)
    SpecializationUtil.registerFunction(vehicleType, "collisionTestCallback", AutoDrive.collisionTestCallback)
    SpecializationUtil.registerFunction(vehicleType, "generateUTurn", AutoDrive.generateUTurn)
    SpecializationUtil.registerFunction(vehicleType, "getCanAdTakeControl", AutoDrive.getCanAdTakeControl) -- see ExternalInterface.lua
    SpecializationUtil.registerFunction(vehicleType, "adGetRemainingDriveTime", AutoDrive.adGetRemainingDriveTime)
    SpecializationUtil.registerFunction(vehicleType, "adHasHarvesterAvailableUnloader", ADHarvestManager.adHasHarvesterAvailableUnloader)
end

function AutoDrive.registerEvents(vehicleType)
    SpecializationUtil.registerEvent(vehicleType, "onStartAutoDrive")
    SpecializationUtil.registerEvent(vehicleType, "onStopAutoDrive")
    SpecializationUtil.registerEvent(vehicleType, "onAutoDriveParked")
end

function AutoDrive:onRegisterActionEvents(_, isOnActiveVehicle)
    local registerEvents = isOnActiveVehicle
    if self.ad ~= nil then
        registerEvents = registerEvents or self == AutoDrive.getControlledVehicle()
    end

    -- only in active vehicle
    if registerEvents then
        -- attach our actions
        local _, eventName
        local showF1Help = AutoDrive.getSetting("showHelp")
        for _, action in pairs(ADInputManager.actionsToInputs) do
            _, eventName = InputBinding.registerActionEvent(g_inputBinding, action[1], self, ADInputManager.onActionCall, false, true, false, true)
            if action[5] then
                g_inputBinding:setActionEventTextVisibility(eventName, action[5] and showF1Help)
                if showF1Help then
                    if action[6] then
                        g_inputBinding:setActionEventTextPriority(eventName, action[6])
                    end
                end
            else
                g_inputBinding:setActionEventTextVisibility(eventName, false)
            end
        end
    end
end

-- (02/12 soir) trace d'une conduite à la main (FarmPilot arrêté, conducteur à bord) dans plan.xml : une ligne tous les
-- DRIVER_TRACE_STEP m ou DRIVER_TRACE_TURN degrés : position et cap du tracteur, vitesse, sens, position de l'outil
-- attelé ; une manœuvre faite à la main (demi-tour au bout d'une vigne) peut ensuite être relue et reproduite
AutoDrive.DRIVER_TRACE_STEP = 0.5
AutoDrive.DRIVER_TRACE_TURN = 5
AutoDrive.DRIVER_TRACE_MAX_KMH = 15 -- (03/12) tracé seulement en manœuvre (au-dessus : route, rien à reproduire)
function AutoDrive.recordDriverMoves(vehicle)
    if ADTraces == nil or ADTraces.log == nil or vehicle.getIsEntered == nil or not vehicle:getIsEntered() then
        vehicle.fpDriverTrace = nil
        return
    end
    if vehicle.ad == nil or vehicle.ad.stateModule == nil or vehicle.ad.stateModule:isActive() then
        vehicle.fpDriverTrace = nil
        return
    end
    local node = vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node or vehicle.rootNode
    if node == nil then
        return
    end
    local speed = vehicle.getLastSpeed ~= nil and vehicle:getLastSpeed() or 0
    if speed > AutoDrive.DRIVER_TRACE_MAX_KMH then
        return
    end
    local x, _, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local cap = math.deg(math.atan2(dx, dz))
    local last = vehicle.fpDriverTrace
    if last ~= nil then
        local moved = math.sqrt((x - last.x) ^ 2 + (z - last.z) ^ 2)
        local turn = math.abs((cap - last.cap + 540) % 360 - 180)
        if moved < AutoDrive.DRIVER_TRACE_STEP and turn < AutoDrive.DRIVER_TRACE_TURN then
            return
        end
    end
    vehicle.fpDriverTrace = { x = x, z = z, cap = cap }
    local back = (vehicle.movingDirection or 0) < 0
    local tool = ""
    if vehicle.getAttachedImplements ~= nil then
        for _, impl in pairs(vehicle:getAttachedImplements() or {}) do
            local o = impl.object
            if o ~= nil and o.rootNode ~= nil then
                local tx, _, tz = getWorldTranslation(o.rootNode)
                tool = string.format(", outil (%.2f, %.2f)", tx, tz)
                break
            end
        end
    end
    -- (03/12) écrit directement, jamais dans le tampon d'un calcul de plan étalé (FPPlan.rp.buf)
    ADTraces.log("[FP-Plan] conduite à la main : (%.2f, %.2f) cap %.1f°, %.1f km/h, %s%s", x, z, cap, speed, back and "arrière" or "avant", tool)
end

function AutoDrive:onUpdateTick(dt, isActiveForInput, isActiveForInputIgnoreSelection, isSelected)
    -- waypoints distances are updated once every ~2 frames
    -- self:resetClosestWayPoint()
    -- if we want to update distances every frame, when lines drawing is enabled, we can move this at the end of onDraw function

    if self.isServer then
        self.ad.recordingModule:updateTick(dt, isActiveForInput, isActiveForInputIgnoreSelection, isSelected)
        AutoDrive.recordChopperTrail(self)
        AutoDrive.recordDriverMoves(self)

        if AutoDrive.getSetting("FoldImplements", self) and self.ad.stateModule:isActive() then
            -- fold combine ladder if user exit the vehicle #679
            if not AutoDrive.isLadderFolded(self) then
                AutoDrive.foldLadder(self)
            end
        end

        local farmID = 0
        if self.getOwnerFarmId then
            farmID = self:getOwnerFarmId()
        end
        if farmID ~= nil and farmID > 0 and self.ad.stateModule:isActive() then
            local driverWages = AutoDrive.getSetting("driverWages")
            local difficultyMultiplier = AutoDrive.getPriceMultiplier()
            local pricePerMs = AIJobFieldWork and AIJobFieldWork.getPricePerMs and AIJobFieldWork:getPricePerMs() or 0.0005
            local price = -dt * difficultyMultiplier * (driverWages) * pricePerMs
            --price = price + (dt * difficultyMultiplier * 0.001)   -- add the price which AI internal already substracted - no longer required for FS22
            g_currentMission:addMoney(price, farmID, MoneyType.AI, true)
        end
    end

    if self.ad.lastMouseState ~= g_inputBinding:getShowMouseCursor() then
        self:toggleMouse()
    end
end

function AutoDrive:onUpdate(dt)
    if ADMotorStartWait ~= nil then ADMotorStartWait.stopIfFailed(self) end -- moteur qui ne démarre pas : FarmPilot s'arrête et prévient, voir MotorStartWait.lua
    if self.isServer and self.ad.stateModule:isActive() then
        self.ad.recordingModule:update(dt)
        local shouldUStopVehicle = false
        local allowTaskUpdate = (not AutoDrive.getSetting("FoldImplements", self) or (self.ad.foldStartTime + AutoDrive.foldTimeout < g_time))
        allowTaskUpdate = allowTaskUpdate and (self.ad.ALDelayStartTime + AutoDrive.ALDelayTimeout < g_time)
        allowTaskUpdate, shouldUStopVehicle = ADFoldGuard.update(self, dt, allowTaskUpdate, shouldUStopVehicle) -- outils immobiles et replies avant de partir (AutoDriveFoldGuard.lua)
        if ADMotorStartWait ~= nil then allowTaskUpdate, shouldUStopVehicle = ADMotorStartWait.update(self, dt, allowTaskUpdate, shouldUStopVehicle) end -- lancé moteur éteint : « Démarre (5 s) », voir MotorStartWait.lua

        if allowTaskUpdate then
            -- forage harvester unloader: isolated plants are forgotten by every strict crop check of this update
            PathFinderModule.ignoreIsolatedCrop = AutoDrive.isChopperUnloading(self)
            -- (23/11, champ 27) culture écrasée par les roues : sans culture pour toutes les bennes, celles de
            -- l'ensileuse aussi (règle dans PathFinderModuleCropMap.lua)
            ADOtherStage.active = self.ad.stateModule:getMode() == AutoDrive.MODE_UNLOAD -- bande que la machine ne ramasse pas : récoltée pour la benne
            self.ad.taskModule:update(dt)
            ADOtherStage.active = false
            PathFinderModule.ignoreIsolatedCrop = false
        else
            if AutoDrive.getSetting("FoldImplements", self) then
                -- should fold implements
                if not AutoDrive.getAllImplementsFolded(self) then
                    if (g_updateLoopIndex % (AutoDrive.PERF_FRAMES) == 0) then
                        -- fold animations take some time, so no need to check and initiate each frame
                        if self.startMotor then
                            if not self:getIsMotorStarted() then
                                self:startMotor()
                            end
                        end
                        AutoDrive.foldAllImplements(self)
                    end
                    shouldUStopVehicle = true
                else
                    -- all folded - no further tries necessary
                    self.ad.foldStartTime = 0
                    AutoDrive.getAllVehicleDimensions(self, true)
                    self:raiseActive()
                end
            end
            if (self.ad.ALDelayStartTime + AutoDrive.ALDelayTimeout >= g_time) then
                shouldUStopVehicle = true
            end
        end
        if self.ad ~= nil and self.ad.specialDrivingModule ~= nil and shouldUStopVehicle then
            self.ad.specialDrivingModule.motorShouldNotBeStopped = true
            self.ad.specialDrivingModule:stopVehicle()
            self.ad.specialDrivingModule:update(dt)
            self.ad.specialDrivingModule.motorShouldNotBeStopped = false
        end
    end

    self.ad.stateModule:update(dt)

    ADSensor:handleSensors(self, dt)

    if not self.ad.stateModule:isActive() and self.ad.taskModule:getNumberOfTasks() > 0 then
        self.ad.taskModule:abortAllTasks()
    end

    if self.isServer then
        AutoDrive.updateAutoDriveLights(self)
    end

    --For 'legacy' purposes, this value should be kept since other mods already test for this:
    self.ad.mapMarkerSelected = self.ad.stateModule:getFirstMarkerId()
    self.ad.mapMarkerSelected_Unload = self.ad.stateModule:getSecondMarkerId()
end

function AutoDrive:onPostAttachImplement(attachable, inputJointDescIndex, jointDescIndex, loadFromSavegame)
    if attachable["spec_FS19_addon_strawHarvest.strawHarvestPelletizer"] ~= nil then
        attachable.isPremos = true
    end
    if (attachable.spec_pipe ~= nil and attachable.spec_combine ~= nil) or attachable.isPremos then
        attachable.ad = self.ad -- takeover i.e. sensors from trailing vehicle

        local vx, _, vz =  AutoDrive.localDirectionToWorld(self, 0, 0, 1)
        local cx, _, cz =  AutoDrive.localDirectionToWorld(attachable, 0, 0, 1)
        local angle = math.abs(AutoDrive.angleBetween({x = vx, z = vz}, {x = cx, z = cz}))

        if angle > 100 then
            -- attachable is rotated attached - use sensors from vehicle
            attachable.ad.sensors = nil
            attachable.ad.isReverseAttached = true
            attachable.ad.ADRootNode = createTransformGroup("ADRootNode")
            link(attachable.rootNode, attachable.ad.ADRootNode)
            setRotation(attachable.ad.ADRootNode, 0, math.pi, 0)
            setTranslation(attachable.ad.ADRootNode, 0, 0, 0)
        end
        attachable.isTrailedHarvester = true
        attachable.trailingVehicle = self
        -- harvester types
        local isValidHarvester = AutoDrive.setCombineType(attachable)
        if isValidHarvester then
            self.ad.attachableCombine = attachable
            ADHarvestManager:registerHarvester(attachable)
        end
    end
    AutoDrive.setValidSupportedFillType(self)

    local controlledVehicle = AutoDrive.getControlledVehicle()
    if controlledVehicle and controlledVehicle.ad and controlledVehicle == self then
        AutoDrive.Hud.lastUIScale = 0
    end
    AutoDrive.getFrontToolWidth(self, true)
end

function AutoDrive:onPreDetachImplement(implement)
    local attachable = implement.object
    if attachable.isTrailedHarvester and attachable.trailingVehicle == self then
        attachable.ad = nil
        self.ad.attachableCombine = nil
        ADHarvestManager:unregisterHarvester(attachable)
        attachable.isTrailedHarvester = false
        attachable.trailingVehicle = nil
        self.ad.isRegisterdHarvester = nil
    end
    if self.ad ~= nil then
        self.ad.frontToolWidth = nil
        self.ad.frontToolLength = nil
    end
end

-- Giants special behaviour: at time of the event the implement and all implements attached to it are still attached!
-- thats why the attached and all following have to be taken to special consideration!
function AutoDrive:onPostDetachImplement(implementIndex)
    local controlledVehicle = AutoDrive.getControlledVehicle()
    AutoDrive.setValidSupportedFillType(self, implementIndex)
    if controlledVehicle and controlledVehicle.ad and controlledVehicle == self then
        AutoDrive.Hud.lastUIScale = 0
    end
end

function AutoDrive:onEnterVehicle(isControlling)
    local controlledVehicle = AutoDrive.getControlledVehicle()
    if AutoDrive:hasAL(self) then
        -- AutoLoad
        local currentFillType = AutoDrive:getALCurrentFillType(self)
        if currentFillType ~= nil then
            self.ad.stateModule:setFillType(currentFillType)
        else
            self.ad.stateModule:setFillType(FillType.UNKNOWN)
        end
    end
    if controlledVehicle and controlledVehicle.ad and controlledVehicle == self then
        AutoDrive.Hud.lastUIScale = 0
    end
    if self.isServer and self.ad and self.ad.stateModule and not self.ad.stateModule:isActive() then
        -- do not force dimension update while tabbing through active AD vehicles, which might be unfolded
        if AutoDrive.getAllImplementsFolded(self) then
            AutoDrive.getAllVehicleDimensions(self, true)
        end
    end

    local spec = self.spec_enterable
    if spec and self:getIsControlled() then
        if self.ad and self.ad.stateModule then
            self.ad.stateModule:setPlayerFarmId(spec.controllerFarmId)
        end
        if not self.ad.stateModule:isActive() and not AutoDrive:getIsCPActive(self) and not self:getIsAIActive() then
            self.ad.stateModule:setActualFarmId(self.ad.stateModule:getPlayerFarmId()) -- onEnterVehicle
        end
    end
    self:resetWayPointsDistance()
end

function AutoDrive:onLeaveVehicle(wasEntered)
    AutoDrive.debugPrint(self, AutoDrive.DC_VEHICLEINFO, "AutoDrive:onLeaveVehicle wasEntered: %s", tostring(wasEntered))
    if not wasEntered then
        return
    end
    if not AutoDrive.getSetting("RecordWhileNotInVehicle") then
        if self.ad ~= nil and self.ad.stateModule ~= nil then
            self.ad.stateModule:disableCreationMode()
        end
    end
    local spec = self.spec_enterable
    if spec then
        if self.ad and self.ad.stateModule then
            self.ad.stateModule:setPlayerFarmId(FarmManager.SPECTATOR_FARM_ID)
        end
        if not self.ad.stateModule:isActive() and not AutoDrive:getIsCPActive(self) and not self:getIsAIActive() then
            self.ad.stateModule:setActualFarmId(self.ad.stateModule:getPlayerFarmId()) -- onLeaveVehicle
        end
    end
    if g_inputBinding:getShowMouseCursor() then
        -- there are several ways to trigger this function while in the main menu - this delays hiding the mouse until the menu was closed
        AutoDrive.hideMouseCursorOnNextTick = true
    end
    AutoDrive.Hud:closeAllPullDownLists(self)
end

function AutoDrive:onSetBroken()
    if self.ad ~= nil and self.ad.stateModule ~= nil then
		if self.ad.stateModule:isActive() then
			self:stopAutoDrive()
		end
	end
end

function AutoDrive:onDelete()
    ADHarvestManager:unregisterHarvester(self)
    ADHarvestManager:unregisterAsUnloader(self)
    AutoDriveHud:deleteMapHotspot(self)
end

function AutoDrive:toggleMouse()
    if g_inputBinding:getShowMouseCursor() then
        if self.spec_enterable ~= nil and self.spec_enterable.cameras ~= nil then
            for _, camera in pairs(self.spec_enterable.cameras) do
                camera.storedAllowTranslation = camera.allowTranslation
                --camera.storedIsRotatable = camera.isRotatable
                camera.allowTranslation = false
                camera.isRotatable = false
            end
        end
    else
        if self.spec_enterable ~= nil and self.spec_enterable.cameras ~= nil then
            for _, camera in pairs(self.spec_enterable.cameras) do
                if camera.storedAllowTranslation ~= nil then
                    camera.allowTranslation = camera.storedAllowTranslation
                else
                    camera.allowTranslation = true
                end
                if camera.storedIsRotatable ~= nil then
                    camera.isRotatable = camera.storedIsRotatable
                else
                    camera.isRotatable = true
                end
            end
        end

        AutoDrive.resetMouseSelections(self)
    end
    self.ad.lastMouseState = g_inputBinding:getShowMouseCursor()
end

-- FarmPilot (11/11) : feux de détresse seulement en vraie marche arrière, à HAZARD_KMH au moins, et éteints dès
-- que le véhicule roule en avant à cette vitesse. Avant : allumés au moindre recul (quelques centimètres au
-- départ avec un outil lourd derrière) et éteints seulement à l'arrêt complet : il roulait en warning jusqu'au
-- prochain arrêt (réseau secondaire surtout, peu d'arrêts). Les clignotants de virage (TurnLightsBends.lua)
-- ne sont pas touchés.
-- Au champ (26/12) : jamais de feux de détresse en marche arrière, voir FPLightsAuto.inField (Addon/LightsAuto.lua).
AutoDrive.HAZARD_KMH = 1 -- km/h

-- une trace par véhicule et par message toutes les 10 s au plus : si un autre script remet les feux de
-- détresse à chaque image, la trace écrite à chaque image saturait le fichier de traces
local hazardTraceAt = {}
local function traceHazard(vehicle, what, speed)
    local now = g_time or 0
    local key = tostring(vehicle) .. what
    if hazardTraceAt[key] ~= nil and now - hazardTraceAt[key] < 10000 then
        return
    end
    hazardTraceAt[key] = now
    if ADTraces ~= nil then -- traces privées, voir FarmPilotTraces.lua
        local name = vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil and vehicle.ad.stateModule:getName() or "?"
        ADTraces.log("[AD-Warning] %s : feux de détresse %s (%.1f km/h, sens %s)", tostring(name), what, speed, tostring(vehicle.movingDirection))
    end
end

function AutoDrive:updateAutoDriveLights(switchOff)
    if not self.setTurnLightState then
        AutoDrive.errorMsg(self, "AutoDrive:updateAutoDriveLights self.setTurnLightState %s", tostring(self.setTurnLightState))
    end
    if switchOff then
        if FPLightsAuto ~= nil then FPLightsAuto.stop(self) end -- FarmPilot (25/11) : feux de route éteints, voir Addon/LightsAuto.lua
        if AutoDrive.getSetting("useHazardLightReverse", self) and self.setTurnLightState then
            self:setTurnLightState(Lights.TURNLIGHT_OFF)
        end
    elseif self.ad ~= nil and self.ad.stateModule:isActive() then
        local isInRangeToLoadUnloadTarget = false
        local isInBunkerSilo              = false
        local isOnField                   = ( self.getIsOnField ~= nil and self:getIsOnField() )

        if AutoDrive.getSetting("useWorkLightsLoading", self) then
            isInRangeToLoadUnloadTarget = AutoDrive.isInRangeToLoadUnloadTarget(self)
        end

        if AutoDrive.getSetting("useWorkLightsSilo", self) then
            isInBunkerSilo = AutoDrive.isVehicleInBunkerSiloArea(self)
        end

        if self.updateAutomaticLights ~= nil then
            if FPLightsAuto ~= nil then FPLightsAuto.update(self, isOnField or isInRangeToLoadUnloadTarget or isInBunkerSilo, isInRangeToLoadUnloadTarget) else -- FarmPilot (25/11) : feux selon le travail en cours, feux de route, voir Addon/LightsAuto.lua
            self:updateAutomaticLights(not g_currentMission.environment.isSunOn, isOnField or isInRangeToLoadUnloadTarget or isInBunkerSilo)
            end
        end

        if self.setTurnLightState then
            if AutoDrive.getSetting("useHazardLightReverse", self) then
                local speed = (self.lastSpeedReal or 0) * 3600
                local drivingReverse = ((self.lastSpeedReal or 0) * (self.movingDirection or 0)) < 0
                local backward = drivingReverse ~= AutoDrive.isReverseDriving(self)
                local state = self.spec_lights ~= nil and self.spec_lights.turnLightState or nil
                local inField, fieldWhy = false, nil
                if backward and speed >= AutoDrive.HAZARD_KMH and FPLightsAuto ~= nil then
                    inField, fieldWhy = FPLightsAuto.inField(self)
                end
                if inField then
                    traceHazard(self, "pas allumés, marche arrière au champ (" .. tostring(fieldWhy) .. ")", speed)
                    if state == Lights.TURNLIGHT_HAZARD then
                        self:setTurnLightState(Lights.TURNLIGHT_OFF, true)
                    end
                elseif backward and speed >= AutoDrive.HAZARD_KMH then
                    if state ~= Lights.TURNLIGHT_HAZARD then
                        traceHazard(self, "allumés, marche arrière", speed)
                    end
                    self:setTurnLightState(Lights.TURNLIGHT_HAZARD, true)
                elseif speed < 0.1 then
                    self:setTurnLightState(Lights.TURNLIGHT_OFF)
                elseif not backward and speed >= AutoDrive.HAZARD_KMH and state == Lights.TURNLIGHT_HAZARD then
                    traceHazard(self, "éteints, il roule en avant", speed)
                    self:setTurnLightState(Lights.TURNLIGHT_OFF, true)
                end
            end
        end
    end
end

function AutoDrive:getCanMotorRun(superFunc)
    if self.ad ~= nil and self.ad.stateModule:isActive() and self.ad.specialDrivingModule:shouldStopMotor() then
        return false
    else
        return superFunc(self)
    end
end

function AutoDrive:getIsAIActive(superFunc)
    if self.ad and self.ad.typeIsConveyorBelt and self.getAttacherVehicle and self:getAttacherVehicle() then
        -- conveyor belt attached to vehicle - report as not active
        return false
    end

    -- (22/11) contrôle de destruction de la culture par les roues : FarmPilot ne compte pas comme IA (AutoDriveVehicleData.lua)
    if AutoDrive.fpIgnoreAIForWheels then
        return superFunc(self)
    end
    return superFunc(self) or (self.ad and self.ad.stateModule and self.ad.stateModule:isActive())
end

function AutoDrive:getIsVehicleControlledByPlayer(superFunc)
    return superFunc(self) and not self.ad.stateModule:isActive()
end

function AutoDrive:getActiveFarm(superFunc)
    if self.ad and self.ad.stateModule and self.ad.stateModule:isActive() then
        local actualFarmID = self.ad.stateModule:getActualFarmId()
        if actualFarmID > FarmManager.SPECTATOR_FARM_ID then
            -- return farmID only for valid farms, not spectator farm
            return actualFarmID
        end
    end
    return superFunc(self)
end

function AutoDrive:setBroken(superFunc)
    if self.spec_locomotive then
        return
    end
    return superFunc(self)
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
source(Utils.getFilename("scripts/SpecializationEditor.lua", g_currentModDirectory)) -- dessin du réseau et mode édition -- [morceau]
source(Utils.getFilename("scripts/SpecializationSave.lua", g_currentModDirectory)) -- chargement, sauvegarde et réseau multijoueur -- [morceau]
source(Utils.getFilename("scripts/SpecializationStartStop.lua", g_currentModDirectory)) -- départ, arrêt et passage aux autres conducteurs -- [morceau]
source(Utils.getFilename("scripts/SpecializationWayPoints.lua", g_currentModDirectory)) -- points proches, vue du véhicule sur le réseau, demi-tour en U -- [morceau]
