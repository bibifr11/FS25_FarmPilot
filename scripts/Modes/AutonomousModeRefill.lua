-- [morceau] Refill : remplissage et vidange avant de rouler. Suite de AutonomousMode.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then AutonomousMode = nil end -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Plein à la zone de ravitaillement (semoir ; épandeur et pulvé : SprayerManager.lua)
-- ------------------------------------------------------------------------------------------------------------
-- (08/11) semoir : plein à la zone de ravitaillement, comme le mode Chargement :
--   au départ (semoir pas plein) : plein, puis le champ ;
--   semoir vide au champ (Courseplay s'arrête, événement onCpEmpty) : sortie du champ, plein, retour au champ,
--   puis Courseplay repart au dernier point (startCpAtLastWp, comme le mode Chargement avec Courseplay)

function AutonomousMode:startRefill(plan, after)
    if after == "back" and plan ~= nil and plan.kind == "sprayer" and ADSprayerManager ~= nil and (plan.onEmpty == ADSprayerManager.ON_EMPTY_WAIT or plan.onEmpty == ADSprayerManager.ON_EMPTY_PARK) then -- [FP cuve-vide-attente] voir startEmptyWait
        self:startEmptyWait(plan)
        return
    end
    local vehicle = self.vehicle
    local name = tostring(vehicle.ad.stateModule:getName())
    self.refillPlan = plan
    self.refillThen = after
    ADSeederManager.setLoadFillTypes(vehicle, plan.fillTypes)
    ADAutonomousManager.log("%s : semoir (%s), plein %s à « %s »%s", name, ADSeederManager.fillText(plan.tool, plan.fillTypes),
        table.concat(plan.settings.fillTypes or {}, "+"), tostring(plan.marker.name), after == "back" and ", puis retour au champ" or ", puis départ au champ")
    AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 8000, after == "back" and (plan.emptyKey or "AD_autonomous_seederEmpty") or (plan.fillKey or "AD_autonomous_seederFill"), tostring(plan.marker.name)) -- textes de l'épandeur : SprayerManager.lua
    if after == "back" then
        local x, y, z = getWorldTranslation(vehicle.components[1].node)
        local fieldMarker = vehicle.ad.stateModule:getFirstMarker()
        local wp = fieldMarker ~= nil and ADGraphManager:getWayPointById(fieldMarker.id) or nil
        local dist = wp ~= nil and MathUtil.vector2Length(x - wp.x, z - wp.z) or 0
        if AutoDrive.checkIsOnField(x, y, z) and dist > AutonomousMode.REFILL_EXIT_DISTANCE then
            self.refillStage = "exit"
            self.refillTask = ExitFieldTask:new(vehicle)
            vehicle.ad.taskModule:addTask(self.refillTask)
            return
        end
    end
    self:startRefillLoad()
end

function AutonomousMode:startRefillLoad()
    self.refillStage = "load"
    self.refillTask = LoadAtDestinationTask:new(self.vehicle, self.refillPlan.marker.id)
    self.vehicle.ad.taskModule:addTask(self.refillTask)
end

-- arrêté au point de ravitaillement : les cuves des produits choisis pleines = fini, même si une autre cuve du semoir
-- (produit non choisi) est vide (le mode Chargement compte toutes les cuves et attendrait)
function AutonomousMode:monitorRefill(dt)
    local task = self.refillTask
    if task == nil or self.refillPlan == nil or self.vehicle.ad.taskModule:getActiveTask() ~= task then
        return
    end
    if task.state ~= LoadAtDestinationTask.STATE_DRIVING or not self.vehicle.ad.drivePathModule:isTargetReached() then
        return
    end
    if self.vehicle.ad.trailerModule:isActiveAtTrigger() then
        return
    end
    if ADSeederManager.productsFull(self.refillPlan.tool, self.refillPlan.fillTypes, self.vehicle) then
        task:finished()
    end
end

-- [FP-DEBUT cuve-vide-attente]
-- (07/12) épandeur / pulvé réglé « Cuve vide » sur « Sortir du champ et attendre » ou « Rentrer au parking » : pas de
-- plein, sortie du champ (sans condition de distance : REFILL_EXIT_DISTANCE est infini depuis AutonomousRefill.lua) ;
-- « attendre » : arrêt là, message ; « parking » : place de parking du véhicule (« P » du HUD) puis arrêt, sans place
-- réglée : arrêt au bord du champ avec message. Le joueur remplit la cuve et relance. Point retenu du plan gardé
-- (AutonomousFieldWorkTank.lua).
function AutonomousMode:startEmptyWait(plan)
    local vehicle = self.vehicle
    local name = tostring(vehicle.ad.stateModule:getName())
    self.refillPlan = plan
    self.refillThen = "wait"
    local level, ft, cap = ADSprayerManager.content(plan.tool)
    local x, y, z = getWorldTranslation(vehicle.components[1].node)
    local onField = AutoDrive.checkIsOnField(x, y, z)
    local park = plan.onEmpty == ADSprayerManager.ON_EMPTY_PARK
    ADAutonomousManager.log("%s : cuve vide (%.0f / %.0f L, %s), réglage « %s » : %s", name, level or 0, cap or 0,
        ft ~= nil and tostring(g_fillTypeManager:getFillTypeNameByIndex(ft)) or "aucun produit", park and "rentrer au parking" or "sortir du champ et attendre",
        onField and "sortie du champ d'abord" or "déjà hors du champ")
    AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 15000, park and "AD_autonomous_sprayerPark" or "AD_autonomous_sprayerWait")
    self.fpEmptyPark = park
    if onField then
        self.refillStage = "emptyWait"
        self.refillTask = ExitFieldTask:new(vehicle)
        vehicle.ad.taskModule:addTask(self.refillTask)
        return
    end
    self:afterEmptyExit()
end

-- hors du champ : « parking » = route vers la place du véhicule, sinon arrêt
function AutonomousMode:afterEmptyExit()
    local vehicle = self.vehicle
    local name = tostring(vehicle.ad.stateModule:getName())
    if self.fpEmptyPark then
        self.fpEmptyPark = nil
        local idx = vehicle.ad.stateModule:getParkDestinationAtJobFinished()
        local marker = idx ~= nil and idx >= 1 and ADGraphManager:getMapMarkerById(idx) or nil
        if marker ~= nil and marker.id ~= nil then
            ADAutonomousManager.log("%s : cuve vide, route vers le parking « %s »", name, tostring(marker.name))
            self.refillStage = "emptyPark"
            self.refillTask = DriveToDestinationTask:new(vehicle, marker.id)
            vehicle.ad.taskModule:addTask(self.refillTask)
            return
        end
        ADAutonomousManager.log("%s : cuve vide, pas de place de parking réglée (%s) : arrêt ici", name, tostring(idx))
        AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.ERROR, 15000, "AD_autonomous_sprayerNoPark")
    end
    self:finishEmptyWait()
end

function AutonomousMode:finishEmptyWait()
    local vehicle = self.vehicle
    local x, y, z = getWorldTranslation(vehicle.components[1].node)
    ADAutonomousManager.log("%s : en attente cuve vide (%s), arrêt à %.1f %.1f", tostring(vehicle.ad.stateModule:getName()),
        AutoDrive.checkIsOnField(x, y, z) and "encore dans le champ" or "hors du champ", x, z)
    self.refillStage = nil
    self.refillPlan = nil
    self.refillThen = nil
    self.refillTask = nil
    self.fpEmptyPark = nil
    vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
end
-- [FP-FIN cuve-vide-attente]

-- étapes : « exit » (sortie du champ) -> « load » (plein) -> « back » (retour au champ) ou départ au champ
function AutonomousMode:handleRefillStage()
    local vehicle = self.vehicle
    local name = tostring(vehicle.ad.stateModule:getName())
    local stage = self.refillStage
    self.refillTask = nil
    if vehicle.ad.isStoppingWithError then
        self.refillStage = nil
        self.refillPlan = nil
        vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
        return
    end
    if stage == "emptyWait" then -- [FP cuve-vide-attente] sorti du champ, cuve vide : attente ou parking
        self:afterEmptyExit()
    elseif stage == "emptyPark" then -- [FP cuve-vide-attente] arrivé au parking : arrêt
        self:finishEmptyWait()
    elseif stage == "exit" then
        self:startRefillLoad()
    elseif stage == "load" then
        local plan = self.refillPlan
        ADAutonomousManager.log("%s : plein fait (%s)", name, ADSeederManager.fillText(plan.tool, plan.fillTypes))
        if plan.kind == "wrapper" and self.refillThen == "back" and ADBaleCollect ~= nil and ADBaleCollect.afterRefill(self) then return end -- (15/11) enrubanneuse : film rechargé, retour au champ, voir AutonomousBales.lua
        if self.refillThen == "back" then
            local fieldMarker = vehicle.ad.stateModule:getFirstMarker()
            self.refillStage = "back"
            self.refillTask = DriveToDestinationTask:new(vehicle, fieldMarker.id)
            if ADDriveGoal ~= nil then ADDriveGoal.set(self.refillTask, "AD_fpGoal_back", fieldMarker.name) end -- but affiché dans l'ATH, voir DriveGoal.lua
            vehicle.ad.taskModule:addTask(self.refillTask)
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_seederBack", tostring(fieldMarker.name))
        else
            self.refillStage = nil
            self.refillPlan = nil
            self.refillThen = nil
            self:departToField()
        end
    else
        -- « back » : revenu au champ, Courseplay repart au dernier point (voir stopAutoDrive, fpRestartCp)
        self.refillStage = nil
        self.refillPlan = nil
        self.refillThen = nil
        if ADWindrowMode ~= nil and ADWindrowMode.afterRefill(self) then return end -- (15/11) presse : nouvelle recherche des andains et nouvelle tâche, jamais Courseplay, voir AutonomousWindrow.lua
        if ADFieldWorkMode ~= nil and ADFieldWorkMode.afterRefill(self) then return end -- (17/11) plan FarmPilot : reprise exacte au point retenu après le plein de la cuve, voir AutonomousFieldWorkTank.lua
        ADAutonomousManager.log("%s : de retour au champ, Courseplay repart où il s'était arrêté", name)
        vehicle.ad.fpRestartCp = true
        vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
    end
end
