-- [morceau] Install : branchement dans le mode autonome. Suite de AutonomousMassAuto.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADMassAuto = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousMassAuto -- [morceau]
local log, nameOf, kgText, label = fpp.log, fpp.nameOf, fpp.kgText, fpp.label -- [morceau]

function ADMassAuto.install()
    if ADFrontFlow == nil or ADMassAuto.installed then
        return
    end
    ADMassAuto.installed = true

    -- départ : le choix de la masse
    local baseCheckStart = ADFrontFlow.checkStart
    function ADFrontFlow.checkStart(mode)
        local vehicle = mode.vehicle
        local ok, d = FarmPilotCall(ADMassAuto.decide, vehicle)
        if not ok then
            log("ERREUR choix de la masse : %s", tostring(d))
            return baseCheckStart(mode)
        end
        if d == nil then
            return baseCheckStart(mode)
        end
        local name = nameOf(vehicle)
        if d.advised ~= nil then
            log("%s : « %s », masse conseillée %s kg (%s), attelée %s kg", name, tostring(d.toolLabel), kgText(d.advised), tostring(d.info), kgText(d.currentKg))
        end
        if d.action == "keep" then
            log("%s : masse gardée : %s", name, tostring(d.why))
            return nil, nil
        end
        log("%s : %s : %s", name, d.action == "drop" and "masse posée" or "change de masse", tostring(d.why))
        if d.action == "drop" then
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 10000, "AD_autonomous_massAutoDrop", kgText(d.advised), label(d.drop))
        else
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 10000, "AD_autonomous_massAutoSwap", kgText(d.advised), label(d.fetch))
        end
        local plan = { fetch = d.fetch }
        if d.drop ~= nil then
            plan.drop = d.drop
            plan.dropMass = false -- posée dans la zone : pas reprise en fin de travail
            plan.dropSlot, plan.dropBack = ADMassAuto.dropSlot(vehicle, d)
            plan.dropPlace = d.zone.name
        end
        return nil, plan
    end

    -- dépose dans la zone : par la route de la destination de la zone d'abord (comme l'entrée le nez en avant)
    local baseStartDropAt = ADFrontFlow.startDropAt
    function ADFrontFlow.startDropAt(mode, tool, slot, placeName, back)
        local zone = slot ~= nil and slot.massZone or nil
        if zone ~= nil then
            local vehicle = mode.vehicle
            local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
            if MathUtil.vector2Length(vx - zone.wp.x, vz - zone.wp.z) > ADMassAuto.ROUTE_NEAR then
                mode.parkStage = "noseRoute"
                mode.parkTool = tool
                mode.parkSide = "front"
                mode.backOffDistance = back
                mode.noseDrop = { tool = tool, slot = slot, placeName = placeName }
                log("%s : « %s » va dans la zone des masses « %s » par la route", nameOf(vehicle), label(tool), tostring(placeName))
                AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_frontDropAt", label(tool), tostring(placeName))
                local stopWp = ADMassAuto.zoneApproach(zone, vehicle)
                log("%s : route de la zone jusqu'au point %s (%.0f m avant le point de la zone)", nameOf(vehicle), tostring(stopWp.id),
                    MathUtil.vector2Length(stopWp.x - zone.wp.x, stopWp.z - zone.wp.z))
                mode.driveToDestinationTask = DriveToDestinationTask:new(vehicle, stopWp.id)
                if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_toolPark", placeName) end -- but affiché dans l'ATH, voir DriveGoal.lua
                vehicle.ad.taskModule:addTask(mode.driveToDestinationTask)
                return
            end
        end
        return baseStartDropAt(mode, tool, slot, placeName, back)
    end

    -- (20/11) fin de travail : outil arrière à sa place, masse rangée dans une zone, tracteur garé
    local baseParkWithFront = ADFrontFlow.parkWithFront
    function ADFrontFlow.parkWithFront(vehicle, forcedTool)
        local handled = baseParkWithFront(vehicle, forcedTool)
        if handled ~= nil or (forcedTool ~= nil and ADAutonomousManager.isMass(forcedTool)) then
            return handled
        end
        -- (28/11) règle : avant d'aller stationner, toute masse est posée dans une zone des masses (« Masse auto » choisie
        -- ou pas, outil arrière avec sa place ou pas). Avant : seulement en « Masse auto » avec un outil à poser à sa
        -- place (MF 7S.210 garé avec sa masse GPS)
        local current = ADAutonomousManager.frontObject(vehicle)
        if current == nil or not ADAutonomousManager.isMass(current) then
            return nil
        end
        local name = nameOf(vehicle)
        -- outil arrière avec sa place : posé d'abord (fin de travail habituelle) ; sans place : il rentre avec le tracteur
        local tools = forcedTool ~= nil and { forcedTool } or ADAutonomousManager.workTools(vehicle)
        if #tools > 1 then
            return nil
        end
        local rear = tools[1]
        local attacher = rear ~= nil and rear.getAttacherVehicle ~= nil and rear:getAttacherVehicle() or nil
        local rearPark = rear ~= nil and rear.advd ~= nil and rear.advd.parkDestination or -1
        local rearMarker = rearPark ~= nil and rearPark >= 1 and attacher == vehicle and ADGraphManager:getMapMarkerById(rearPark) or nil
        local tractorPark = vehicle.advd ~= nil and vehicle.advd.parkDestination or -1
        local tractorMarker = tractorPark ~= nil and tractorPark >= 1 and tractorPark ~= rearPark and ADGraphManager:getMapMarkerById(tractorPark) or nil
        if tractorMarker == nil then
            return nil
        end
        local twp = ADGraphManager:getWayPointById(tractorMarker.id)
        local near
        if twp ~= nil and twp.x ~= nil then
            near = { x = twp.x, z = twp.z }
        else
            local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
            near = { x = vx, z = vz }
        end
        local ok, drop, why = FarmPilotCall(ADMassAuto.endDrop, vehicle, near, true)
        if not ok then
            log("ERREUR rangement de la masse : %s", tostring(drop))
            return nil
        end
        if drop == nil then
            log("%s : fin de travail, masse « %s » gardée : %s", name, label(current), tostring(why))
            return nil
        end
        log("%s : fin de travail, masse « %s » rangée dans la zone « %s »", name, label(current), tostring(drop.zone.name))
        local steps = {}
        if rearMarker ~= nil then
            steps[#steps + 1] = { kind = "drop", tool = rear, marker = rearMarker, side = "rear" }
        end
        steps[#steps + 1] = { kind = "drop", tool = drop.mass, side = "front", slot = drop.slot, placeName = drop.zone.name, back = drop.back }
        steps[#steps + 1] = { kind = "park", marker = tractorMarker }
        return ADFrontFlow.runQueue(vehicle, steps, tractorMarker)
    end

    -- (28/11) bouton parking avec seulement une masse devant (pas d'outil à poser à sa place) : la masse d'abord dans une
    -- zone des masses, puis le tracteur à sa place (AutonomousMode.parkWithToolDrop → parkWithFront ci-dessus)
    if ADInputManager ~= nil and ADInputManager.input_parkVehicle ~= nil then
        local baseParkInput = ADInputManager.input_parkVehicle
        function ADInputManager:input_parkVehicle(vehicle, farmId, ...)
            local current = vehicle ~= nil and vehicle.ad ~= nil and ADAutonomousManager.frontObject(vehicle) or nil
            local combine = ADHeaderFlow ~= nil and ADHeaderFlow.isCombine ~= nil and ADHeaderFlow.isCombine(vehicle)
            local tool = ADParkButton ~= nil and ADParkButton.toolToDrop ~= nil and ADParkButton.toolToDrop(vehicle) or nil
            if current ~= nil and not combine and tool == nil and ADAutonomousManager.isMass(current) and vehicle.ad.modes ~= nil
                and vehicle.ad.modes[AutoDrive.MODE_AUTONOMOUS] ~= nil and ADParkButton ~= nil then
                AutoDrive:StopCP(vehicle)
                if vehicle.ad.stateModule:isActive() then
                    self:input_start_stop(vehicle, farmId)
                end
                ADParkButton.rememberMode(vehicle)
                vehicle.ad.stateModule:setMode(AutoDrive.MODE_AUTONOMOUS)
                local ok, started = FarmPilotCall(AutonomousMode.parkWithToolDrop, vehicle)
                if ok and started then
                    log("%s : bouton parking : masse « %s » posée dans la zone des masses d'abord", nameOf(vehicle), label(current))
                    return
                end
                ADParkButton.restoreMode(vehicle)
            end
            return baseParkInput(self, vehicle, farmId, ...)
        end
    end

    -- (24/11) masse d'une zone : jamais en biais vers son point d'attelage (attelée de travers) ; en face de sa place,
    -- dans son axe, puis tout droit (sauf s'il y est déjà : FetchFrontToolTask.lua, isReady)
    if AutonomousMode ~= nil and AutonomousMode.startFetchAttach ~= nil then
        local baseFetchAttach = AutonomousMode.startFetchAttach
        function AutonomousMode:startFetchAttach()
            local tool = self.fetchTool
            baseFetchAttach(self)
            local task = self.fetchTask
            if task ~= nil and task.direct and self.fetchSide == "front" and ADAutonomousManager.isMass(tool) and ADMassZone.zoneOf(tool) ~= nil then
                task.direct = false
            end
        end
    end

    -- (28/11) masse d'une zone pas attelée (passage bloqué par un véhicule garé, pas de chemin) : une autre masse qui
    -- convient, au lieu de l'arrêt ; celle-ci n'est plus choisie pendant UNREACHABLE_TIME
    if AutonomousMode ~= nil and AutonomousMode.handleFetchStage ~= nil then
        local baseHandleFetchStage = AutonomousMode.handleFetchStage
        function AutonomousMode:handleFetchStage()
            local okO, done = FarmPilotCall(ADMassAuto.fetchOther, self)
            if not okO then
                log("ERREUR autre masse : %s", tostring(done))
            elseif done then
                return
            end
            return baseHandleFetchStage(self)
        end
    end

    -- masse posée dans une zone : par la route de la destination de la zone
    local baseFetchRoutePoint = ADFrontFlow.fetchRoutePoint
    function ADFrontFlow.fetchRoutePoint(vehicle, tool)
        if ADAutonomousManager.isMass(tool) then
            local zone = ADMassZone.zoneOf(tool)
            if zone ~= nil then
                local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
                if MathUtil.vector2Length(vx - zone.wp.x, vz - zone.wp.z) > ADMassAuto.ROUTE_NEAR then
                    local stopWp = ADMassAuto.zoneApproach(zone, vehicle)
                    log("%s : « %s » est dans la zone des masses « %s » : par la route de la zone jusqu'au point %s (%.0f m avant son point), puis en face de sa place",
                        nameOf(vehicle), label(tool), tostring(zone.name), tostring(stopWp.id), MathUtil.vector2Length(stopWp.x - zone.wp.x, stopWp.z - zone.wp.z))
                    return stopWp, "front"
                end
                return nil
            end
        end
        return baseFetchRoutePoint(vehicle, tool)
    end
end
