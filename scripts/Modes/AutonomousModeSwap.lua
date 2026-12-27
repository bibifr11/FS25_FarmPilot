-- [morceau] Swap : échange et rangement d'outil. Suite de AutonomousMode.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then AutonomousMode = nil end -- [morceau]

-- (07/11) que faire pour avoir l'outil suivant : « same » (déjà attelé), « fetch » (rien d'attelé, aller le chercher),
-- ou { tool, marker } (poser l'outil attelé à sa place, puis aller chercher l'outil suivant) ; nil, err si impossible.
-- (08/11) outil suivant impossible : l'outil attelé est quand même dételé. Outil suivant pris par un autre engin
-- ou qui ne s'attelle pas = l'outil attelé est quand même posé à sa place (nextErr), puis le chauffeur s'arrête là
-- avec le message (start() refuse d'aller le chercher). Outil attelé sans place de parking : il le garde et s'arrête
-- au bout du champ (08/11).
function AutonomousMode.toolSwapPlan(vehicle, nextTool)
    local nextErr = nil
    local attacher = nextTool.getAttacherVehicle ~= nil and nextTool:getAttacherVehicle() or nil
    if attacher ~= nil then
        local root = nextTool.getRootVehicle ~= nil and nextTool:getRootVehicle() or attacher
        if root == vehicle or attacher == vehicle then
            return "same"
        end
        nextErr = "busy"
    elseif ADAutonomousManager.matchJoints(vehicle, nextTool, false) == nil then
        nextErr = "noJoint"
    end
    local tools = ADAutonomousManager.workTools(vehicle)
    if #tools == 0 then
        if nextErr ~= nil then
            return nil, nextErr
        end
        return "fetch"
    end
    local tool = tools[1]
    local toolAttacher = tool.getAttacherVehicle ~= nil and tool:getAttacherVehicle() or nil
    if #tools > 1 or toolAttacher ~= vehicle then
        return nil, "several"
    end
    local toolPark = tool.advd ~= nil and tool.advd.parkDestination or -1
    local toolMarker = toolPark ~= nil and toolPark >= 1 and ADGraphManager:getMapMarkerById(toolPark) or nil
    if toolMarker == nil then
        return nil, "noToolPark"
    end
    return { tool = tool, marker = toolMarker, nextErr = nextErr }
end

-- (07/11) l'outil attelé va à sa place (dételé comme le joueur), puis le chauffeur attelle l'outil suivant et part au
-- champ suivant (1re destination déjà réglée) ; voir handleParkStage (parkThen = « swap »)
function AutonomousMode.startToolSwap(vehicle, plan, nextTool, nextField, doneName)
    local sm = vehicle.ad.stateModule
    local name = tostring(sm:getName())
    local mode = vehicle.ad.modes[AutoDrive.MODE_AUTONOMOUS]
    vehicle:startAutoDrive()
    if not sm:isActive() then
        return false
    end
    mode:reset()
    mode.parkTool = plan.tool
    mode.parkThen = "swap"
    mode.swapTool = nextTool
    local nextLabel = ADAutonomousManager.toolLabel(nextTool)
    if plan.nextErr ~= nil then
        ADAutonomousManager.log("%s : outil suivant « %s » pas disponible (%s) : l'outil attelé est quand même posé", name, nextLabel, tostring(plan.nextErr))
    end
    mode.parkStage = "tool"
    mode.driveToDestinationTask = DriveToDestinationTask:new(vehicle, plan.marker.id)
    if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_toolPark", plan.marker.name) end -- but affiché dans l'ATH, voir DriveGoal.lua
    vehicle.ad.taskModule:addTask(mode.driveToDestinationTask)
    ADAutonomousManager.log("%s : « %s » fini, l'outil va à sa place « %s », puis « %s » pour le champ suivant « %s »", name, tostring(doneName),
        tostring(plan.marker.name), nextLabel, tostring(nextField.name))
    AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 10000, "AD_autonomous_swapGo", tostring(plan.marker.name), nextLabel, tostring(nextField.name))
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Fin du travail : outil posé à sa place, puis tracteur garé
-- ------------------------------------------------------------------------------------------------------------
-- (07/11) fin du travail sans champ suivant : si l'outil a sa place de parking et le tracteur la sienne,
-- le chauffeur pose l'outil à sa place (dételé comme le joueur), puis va garer le tracteur. Masses et cuves ignorées.
-- Renvoie true si c'est lancé ; sinon false et le chauffeur se gare comme avant.
function AutonomousMode.parkWithToolDrop(vehicle, forcedTool)
    if vehicle == nil or vehicle.ad == nil or vehicle.ad.stateModule == nil or vehicle.ad.modes == nil then
        return false
    end
    local sm = vehicle.ad.stateModule
    if sm:getMode() ~= AutoDrive.MODE_AUTONOMOUS or sm:isActive() then
        return false
    end
    local name = tostring(sm:getName())
    if ADFrontFlow ~= nil then local handled = ADFrontFlow.parkWithFront(vehicle, forcedTool) if handled ~= nil then return handled end end -- outil avant, masse à reprendre, voir AutonomousFront.lua
    -- forcedTool : outil ou remorque choisi par le bouton parking (AutonomousParkButton.lua)
    local tools = forcedTool ~= nil and { forcedTool } or ADAutonomousManager.workTools(vehicle)
    if #tools == 0 then
        return false
    end
    local tool = tools[1]
    local attacher = tool.getAttacherVehicle ~= nil and tool:getAttacherVehicle() or nil
    if #tools > 1 or attacher ~= vehicle then
        ADAutonomousManager.log("%s : %d outil(s) de travail attelé(s), pas de dételage", name, #tools)
        AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_dropSeveral")
        return false
    end
    local toolPark = tool.advd ~= nil and tool.advd.parkDestination or -1
    local toolMarker = toolPark ~= nil and toolPark >= 1 and ADGraphManager:getMapMarkerById(toolPark) or nil
    if toolMarker == nil then
        ADAutonomousManager.log("%s : l'outil n'a pas de place de parking", name)
        AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_dropNoToolPark")
        return false
    end
    local tractorPark = vehicle.advd ~= nil and vehicle.advd.parkDestination or -1
    local tractorMarker = tractorPark ~= nil and tractorPark >= 1 and tractorPark ~= toolPark and ADGraphManager:getMapMarkerById(tractorPark) or nil
    if tractorMarker == nil then
        ADAutonomousManager.log("%s : le tracteur n'a pas de place de parking (à part celle de l'outil)", name)
        AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_dropNoTractorPark")
        return false
    end
    local mode = vehicle.ad.modes[AutoDrive.MODE_AUTONOMOUS]
    vehicle.ad.onRouteToRefuel = false
    vehicle.ad.onRouteToRepair = false
    vehicle.ad.restartCP = false
    sm:setStartHelper(false) -- pas de relance de Courseplay au parking
    vehicle:startAutoDrive()
    if not sm:isActive() then
        return false
    end
    mode:reset()
    mode.parkStage = "tool"
    mode.parkTool = tool
    mode.tractorParkId = tractorPark
    mode.driveToDestinationTask = DriveToDestinationTask:new(vehicle, toolMarker.id)
    if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_toolPark", toolMarker.name) end -- but affiché dans l'ATH, voir DriveGoal.lua
    vehicle.ad.taskModule:addTask(mode.driveToDestinationTask)
    ADAutonomousManager.log("%s : champ fini, l'outil va à sa place « %s », puis le tracteur à « %s »", name, tostring(toolMarker.name), tostring(tractorMarker.name))
    AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_dropGo", tostring(toolMarker.name))
    return true
end

-- étapes : « tool » (route vers la place de l'outil) -> « detach » (dételage) -> « tractor » (route vers la place du tracteur)
function AutonomousMode:handleParkStage()
    if ADFrontFlow ~= nil and ADFrontFlow.handleParkStage(self) then return end -- attelage avant, voir AutonomousFront.lua
    local vehicle = self.vehicle
    local name = tostring(vehicle.ad.stateModule:getName())
    local stage = self.parkStage
    if stage == "tool" then
        self.driveToDestinationTask = nil
        if vehicle.ad.isStoppingWithError then
            self.parkStage = nil
            vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
            return
        end
        self.parkStage = "detach"
        self.detachTask = ADDetachToolTask:new(vehicle, self.parkTool)
        vehicle.ad.taskModule:addTask(self.detachTask)
    elseif stage == "detach" then
        local result = self.detachTask ~= nil and self.detachTask.result or "?"
        self.detachTask = nil
        if result == "ok" and self.parkThen == "swap" then
            -- (07/11) changement d'outil : l'outil suivant devient l'outil du champ, start() va l'atteler puis au champ
            local nextTool = self.swapTool
            self.parkStage = nil
            self.parkTool = nil
            self.parkThen = nil
            self.swapTool = nil
            vehicle.ad.stateModule:setFpTool(nextTool)
            vehicle.ad.stateModule:setFpNextTool(nil)
            ADAutonomousManager.log("%s : outil posé, va chercher l'outil suivant « %s »", name, nextTool ~= nil and ADAutonomousManager.toolLabel(nextTool) or "?")
            self:start()
            return
        end
        local marker = ADGraphManager:getMapMarkerById(self.tractorParkId or -1)
        if result == "ok" and marker ~= nil then
            self.parkStage = "tractor"
            self.parkTool = nil
            vehicle.ad.onRouteToPark = true
            ADAutonomousManager.log("%s : outil dételé, le tracteur va à « %s »", name, tostring(marker.name))
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_dropDone", tostring(marker.name))
            self.driveToDestinationTask = DriveToDestinationTask:new(vehicle, marker.id)
            if ADDriveGoal ~= nil then ADDriveGoal.set(self.driveToDestinationTask, "AD_fpGoal_park", marker.name) end -- but affiché dans l'ATH, voir DriveGoal.lua
            vehicle.ad.taskModule:addTask(self.driveToDestinationTask)
        else
            ADAutonomousManager.log("%s : outil non dételé (%s), arrêt", name, tostring(result))
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.ERROR, 15000, "AD_autonomous_dropFailed")
            self.parkStage = nil
            self.parkTool = nil
            vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
        end
    else
        -- « tractor » : arrivé à sa place
        self.parkStage = nil
        self.driveToDestinationTask = nil
        if not vehicle.ad.isStoppingWithError then
            ADAutonomousManager.log("%s : tracteur garé", name)
            if ADParkButton ~= nil then ADParkButton.onParked(vehicle) end -- garé à sa place : choix d'outils et champ suivant effacés, voir AutonomousParkButton.lua
        end
        vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
    end
end
