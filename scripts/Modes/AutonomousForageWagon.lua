-- ============================================================================================================
-- FarmPilot : AutonomousForageWagon.lua
-- Mode Autonome, autochargeuse : elle ramasse les andains comme la presse, pleine elle va vider au silo, puis
-- revient reprendre les andains (02/12).
--
-- Règle :
-- - Autochargeuse attelée (spec_forageWagon) = outil de travail du mode Autonome ; au champ, même chemin que la
--   presse (AutonomousWindrow.lua) : recherche des andains, puis la tâche de ramassage (WindrowBaleTask.lua, pick-up
--   = zones de travail « autochargeuse »), mise au travail par ADBalerControl (dépli, mise en route, pick-up baissé).
-- - Zone de vidage (silo) : la roue dentée de la ligne « Outil » ouvre la fenêtre de la presse, avec un seul choix,
--   « Zone de vidage (silo) », par champ et par autochargeuse. Pas validée : départ refusé (comme la presse).
-- - Pleine (FULL de la contenance) : la tâche finit « refill » ; autochargeuse arrêtée, pick-up relevé, repliée ;
--   sortie du champ si loin de l'entrée (ExitFieldTask), vidage à la zone (UnloadAtDestinationTask : déchargement
--   par AutoDrive, silo couloir compris), retour au champ (DriveToDestinationTask), puis nouvelle recherche des
--   andains et nouvelle tâche (ADWindrowMode.afterRefill) : ce qui est ramassé a disparu, elle reprend le reste.
-- - Champ fini avec au moins END_MIN de la contenance dedans : vidage à la zone, puis la suite d'un champ fini
--   (ADWindrowMode.finishFieldGo : champ suivant, sinon garage). Sinon : la suite tout de suite.
-- - Journal : « [FarmPilot Autochargeuse] … ».
--
-- Branché par : enveloppes posées au chargement de ce fichier (ADAutonomousManager.WORK_SPECS, FUNCTION_BY_SPEC,
-- FUNCTION_BY_CATEGORY, ADBalerManager.windrowBaler / windrowTypes / isBaler / checkStart, ADBalerControl.twineEmpty,
-- ADWindrowBaleTask.pickupAreas, ADWindrowMode.goRefill / finishField, AutonomousMode.reset / handleFinishedTask /
-- shouldUnloadAtTrigger, ADParkUnload.unloadMarker, ADBalerSettingsGui.refreshItems). Chargé par register.lua après
-- AutonomousFieldWorkBaler.lua.
-- ============================================================================================================

ADForageWagon = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADForageWagon.FULL = 0.97       -- part de la contenance : pleine, va vider
ADForageWagon.END_MIN = 0.05    -- part de la contenance : champ fini avec au moins ça dedans = vidage avant la suite
ADForageWagon.MAX_DEPTH = 6

local function log(fmt, ...)
    local ok, s = FarmPilotCall(string.format, fmt, ...)
    print("[FarmPilot Autochargeuse] " .. (ok and s or tostring(fmt)))
end

local function nameOf(vehicle)
    local ok, n = FarmPilotCall(function() return vehicle.ad.stateModule:getName() end)
    return ok and tostring(n) or "?"
end

local function message(vehicle, kind, key, ...)
    if AutonomousMode ~= nil and AutonomousMode.message ~= nil then
        FarmPilotCall(AutonomousMode.message, vehicle, ADMessagesManager.messageTypes[kind], kind == "ERROR" and 15000 or 8000, key, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- L'autochargeuse
-- ------------------------------------------------------------------------------------------------------------
function ADForageWagon.isWagon(o)
    return o ~= nil and o.spec_forageWagon ~= nil and not o.isDeleted and not o.isDeleting
end

local function find(object, depth)
    if object == nil or depth > ADForageWagon.MAX_DEPTH then
        return nil
    end
    if ADForageWagon.isWagon(object) then
        return object
    end
    if object.getAttachedImplements == nil then
        return nil
    end
    local ok, implements = FarmPilotCall(object.getAttachedImplements, object)
    if not ok or type(implements) ~= "table" then
        return nil
    end
    for _, impl in ipairs(implements) do
        local w = find(impl.object, depth + 1)
        if w ~= nil then
            return w
        end
    end
    return nil
end

function ADForageWagon.of(vehicle)
    return find(vehicle, 0)
end

-- niveau, contenance (L) de la cuve de l'autochargeuse
function ADForageWagon.level(wagon)
    local spec = wagon ~= nil and wagon.spec_forageWagon or nil
    local unit = spec ~= nil and spec.fillUnitIndex or nil
    if unit == nil or wagon.getFillUnitFillLevel == nil then
        return 0, 0
    end
    local okL, level = FarmPilotCall(wagon.getFillUnitFillLevel, wagon, unit)
    local okC, cap = FarmPilotCall(wagon.getFillUnitCapacity, wagon, unit)
    return (okL and tonumber(level)) or 0, (okC and tonumber(cap)) or 0
end

function ADForageWagon.ratio(wagon)
    local level, cap = ADForageWagon.level(wagon)
    if cap <= 0 then
        return 0
    end
    return level / cap
end

function ADForageWagon.levelText(wagon)
    local level, cap = ADForageWagon.level(wagon)
    return string.format("%.0f / %.0f L (%d %%)", level, cap, cap > 0 and math.floor(level / cap * 100 + 0.5) or 0)
end

-- zone de vidage réglée pour ce champ et cette autochargeuse (marqueur) ou nil
function ADForageWagon.silo(vehicle, wagon)
    local ok, ctx = FarmPilotCall(ADBalerManager.context, vehicle, false)
    if not ok or ctx == nil then
        return nil
    end
    local s = ADBalerManager:get(ctx.field, ADSeederManager.toolKey(wagon))
    if s == nil or s.refill == nil then
        return nil
    end
    return ADGraphManager:getMapMarkerByName(s.refill)
end

-- ------------------------------------------------------------------------------------------------------------
-- Outil de travail du mode Autonome, nom affiché
-- ------------------------------------------------------------------------------------------------------------
if ADAutonomousManager ~= nil and ADAutonomousManager.WORK_SPECS ~= nil then
    local present = false
    for _, s in ipairs(ADAutonomousManager.WORK_SPECS) do
        present = present or s == "spec_forageWagon"
    end
    if not present then
        table.insert(ADAutonomousManager.WORK_SPECS, "spec_forageWagon")
    end
    if ADAutonomousManager.FUNCTION_BY_SPEC ~= nil then
        table.insert(ADAutonomousManager.FUNCTION_BY_SPEC, { "spec_forageWagon", "forageWagon" })
    end
    if ADAutonomousManager.FUNCTION_BY_CATEGORY ~= nil then
        ADAutonomousManager.FUNCTION_BY_CATEGORY.FORAGEWAGONS = "forageWagon"
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Même chemin que la presse : recherche des andains, ramassage, roue dentée
-- ------------------------------------------------------------------------------------------------------------
if ADBalerManager ~= nil then
    local baseWindrowBaler = ADBalerManager.windrowBaler
    function ADBalerManager.windrowBaler(vehicle)
        local b = baseWindrowBaler(vehicle)
        if b ~= nil then
            return b
        end
        return ADForageWagon.of(vehicle)
    end

    -- produits ramassés : ceux de la cuve de l'autochargeuse qui peuvent être au sol en tas
    local baseTypes = ADBalerManager.windrowTypes
    function ADBalerManager.windrowTypes(tool)
        if not ADForageWagon.isWagon(tool) or tool.spec_baler ~= nil then
            return baseTypes(tool)
        end
        local list, seen = {}, {}
        local hm = g_densityMapHeightManager
        local unit = tool.spec_forageWagon.fillUnitIndex
        if unit ~= nil and tool.getFillUnitSupportedFillTypes ~= nil then
            local ok, types = FarmPilotCall(tool.getFillUnitSupportedFillTypes, tool, unit)
            if ok and type(types) == "table" then
                for ft, supported in pairs(types) do
                    if supported and not seen[ft] and (hm == nil or hm.getDensityMapHeightTypeByFillTypeIndex == nil
                        or hm:getDensityMapHeightTypeByFillTypeIndex(ft) ~= nil) then
                        seen[ft] = true
                        list[#list + 1] = ft
                    end
                end
            end
        end
        if #list == 0 then
            return baseTypes(tool)
        end
        table.sort(list)
        return list
    end

    -- roue dentée et départ refusé tant que la zone de vidage n'est pas validée : comme la presse
    local baseIsBaler = ADBalerManager.isBaler
    function ADBalerManager.isBaler(tool)
        return baseIsBaler(tool) or (ADForageWagon.isWagon(tool) and tool.spec_baler == nil)
    end

    local baseCheckStart = ADBalerManager.checkStart
    function ADBalerManager.checkStart(vehicle)
        local block = ADBalerManager.startBlock(vehicle)
        if block ~= nil then
            local ctx = ADBalerManager.context(vehicle, block.isNext)
            if ctx ~= nil and ADForageWagon.isWagon(ctx.tool) and ctx.tool.spec_baler == nil then
                log("%s : départ refusé, zone de vidage (silo) de l'autochargeuse « %s » à valider pour « %s »", nameOf(vehicle),
                    tostring(block.label), tostring(block.field))
                message(vehicle, "ERROR", "AD_autonomous_wagonTodo", tostring(block.label), tostring(block.field))
                if vehicle.ad.stateModule:isActive() then
                    vehicle:stopAutoDrive()
                end
                return true
            end
        end
        return baseCheckStart(vehicle)
    end
end

-- pleine = fin « refill » de la tâche (le mode va vider)
if ADBalerControl ~= nil then
    local baseEmpty = ADBalerControl.twineEmpty
    function ADBalerControl.twineEmpty(tool)
        if ADForageWagon.isWagon(tool) and tool.spec_baler == nil then
            return ADForageWagon.ratio(tool) >= ADForageWagon.FULL
        end
        return baseEmpty(tool)
    end
end

-- pick-up : zones de travail « autochargeuse »
if ADWindrowBaleTask ~= nil and ADWindrowBaleTask.pickupAreas ~= nil then
    local baseAreas = ADWindrowBaleTask.pickupAreas
    function ADWindrowBaleTask:pickupAreas()
        local list = baseAreas(self)
        local b = self.baler
        if #list > 0 or not ADForageWagon.isWagon(b) then
            return list
        end
        local wanted = WorkAreaType ~= nil and WorkAreaType.FORAGEWAGON or nil
        if wanted ~= nil and b.getTypedWorkAreas ~= nil then
            local ok, typed = FarmPilotCall(b.getTypedWorkAreas, b, wanted)
            if ok and type(typed) == "table" then
                for _, a in pairs(typed) do
                    if type(a) == "table" and a.width ~= nil and a.height ~= nil then
                        list[#list + 1] = a
                    end
                end
            end
        end
        if #list == 0 and b.spec_workArea ~= nil and type(b.spec_workArea.workAreas) == "table" then
            for _, a in ipairs(b.spec_workArea.workAreas) do
                if a.width ~= nil and a.height ~= nil and (wanted == nil or a.type == wanted) then
                    list[#list + 1] = a
                end
            end
        end
        self.areas = list
        return list
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Vidage : sortie du champ, zone de vidage, puis retour (after = « back ») ou la suite du champ fini (« end »)
-- ------------------------------------------------------------------------------------------------------------
function ADForageWagon.reset(mode)
    mode.wagonStage = nil   -- « exit », « unload », « back »
    mode.wagonTask = nil
    mode.wagonThen = nil
    mode.wagonMarker = nil
    mode.wagonBefore = nil
end

-- true = parti vider ; false = pas de zone (arrêt et attente fait ici si after = « back »)
function ADForageWagon.go(mode, wagon, after)
    local vehicle = mode.vehicle
    local ctx = mode.windrowCtx
    local marker = ADForageWagon.silo(vehicle, wagon)
    if marker == nil or marker.id == nil or ADGraphManager:getWayPointById(marker.id) == nil then
        log("%s : autochargeuse « %s » %s (%s) et zone de vidage introuvable", nameOf(vehicle), ADAutonomousManager.toolLabel(wagon),
            after == "back" and "pleine" or "champ fini", ADForageWagon.levelText(wagon))
        message(vehicle, "ERROR", "AD_autonomous_wagonNoUnload")
        return false
    end
    FarmPilotCall(ADBalerControl.release, wagon, true)
    if ctx ~= nil then
        ctx.prepared = false
    end
    mode.windrowStage = nil
    mode.windrowTask = nil
    mode.windrowAfterEmpty = nil
    mode.wagonThen = after
    mode.wagonMarker = marker
    mode.wagonBefore = ADForageWagon.level(wagon)
    log("%s : autochargeuse « %s » %s au champ %s (%s) : pick-up relevé, repliée, vidage à « %s », puis %s", nameOf(vehicle),
        ADAutonomousManager.toolLabel(wagon), after == "back" and "pleine" or "champ fini", tostring(ctx ~= nil and ctx.fieldText or "?"),
        ADForageWagon.levelText(wagon), tostring(marker.name), after == "back" and "retour au champ et reprise des andains" or "la suite (champ suivant, sinon garage)")
    message(vehicle, "INFO", "AD_autonomous_wagonUnload", tostring(marker.name))
    local x, y, z = getWorldTranslation(vehicle.components[1].node)
    local fieldMarker = vehicle.ad.stateModule:getFirstMarker()
    local wp = fieldMarker ~= nil and ADGraphManager:getWayPointById(fieldMarker.id) or nil
    local dist = wp ~= nil and MathUtil.vector2Length(x - wp.x, z - wp.z) or 0
    if AutoDrive.checkIsOnField(x, y, z) and dist > (AutonomousMode.REFILL_EXIT_DISTANCE or 0) then
        mode.wagonStage = "exit"
        mode.wagonTask = ExitFieldTask:new(vehicle)
        vehicle.ad.taskModule:addTask(mode.wagonTask)
        return true
    end
    ADForageWagon.startUnload(mode)
    return true
end

function ADForageWagon.startUnload(mode)
    mode.wagonStage = "unload"
    mode.wagonTask = UnloadAtDestinationTask:new(mode.vehicle, mode.wagonMarker.id)
    mode.vehicle.ad.taskModule:addTask(mode.wagonTask)
end

-- (hook AutonomousMode:handleFinishedTask) étape finie
function ADForageWagon.handleStage(mode)
    local vehicle = mode.vehicle
    local stage = mode.wagonStage
    mode.wagonTask = nil
    if vehicle.ad.isStoppingWithError then
        log("%s : autochargeuse : %s arrêté sur erreur d'AutoDrive", nameOf(vehicle), tostring(stage))
        ADForageWagon.reset(mode)
        vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
        return
    end
    if stage == "exit" then
        ADForageWagon.startUnload(mode)
        return
    end
    if stage == "unload" then
        local wagon = ADForageWagon.of(vehicle)
        log("%s : autochargeuse vidée à « %s » : %.0f L -> %s", nameOf(vehicle), tostring(mode.wagonMarker ~= nil and mode.wagonMarker.name or "?"),
            mode.wagonBefore or 0, wagon ~= nil and ADForageWagon.levelText(wagon) or "?")
        if mode.wagonThen == "back" then
            local fieldMarker = vehicle.ad.stateModule:getFirstMarker()
            mode.wagonStage = "back"
            mode.wagonTask = DriveToDestinationTask:new(vehicle, fieldMarker.id)
            if ADDriveGoal ~= nil then ADDriveGoal.set(mode.wagonTask, "AD_fpGoal_back", fieldMarker.name) end
            vehicle.ad.taskModule:addTask(mode.wagonTask)
            message(vehicle, "INFO", "AD_autonomous_seederBack", tostring(fieldMarker.name))
            return
        end
        ADForageWagon.reset(mode)
        ADWindrowMode.finishFieldGo(mode)
        return
    end
    -- « back » : revenu au champ : nouvelle recherche des andains et nouvelle tâche
    ADForageWagon.reset(mode)
    log("%s : autochargeuse de retour au champ : nouvelle recherche des andains, reprise où elle s'était arrêtée", nameOf(vehicle))
    if not ADWindrowMode.afterRefill(mode) then
        ADWindrowMode.stopAndWait(mode)
    end
end

if ADWindrowMode ~= nil then
    local baseGoRefill = ADWindrowMode.goRefill
    function ADWindrowMode.goRefill(mode, ...)
        local ctx = mode.windrowCtx
        local wagon = ctx ~= nil and ctx.baler or nil
        if not ADForageWagon.isWagon(wagon) or wagon.spec_baler ~= nil then
            return baseGoRefill(mode, ...)
        end
        if not ADForageWagon.go(mode, wagon, "back") then
            ADWindrowMode.stopAndWait(mode)
        end
    end

    local baseFinish = ADWindrowMode.finishField
    function ADWindrowMode.finishField(mode, ...)
        local ctx = mode.windrowCtx
        local wagon = ctx ~= nil and ctx.baler or nil
        if ADForageWagon.isWagon(wagon) and wagon.spec_baler == nil and ADForageWagon.ratio(wagon) >= ADForageWagon.END_MIN then
            if ADForageWagon.go(mode, wagon, "end") then
                return
            end
        end
        return baseFinish(mode, ...)
    end
end

if AutonomousMode ~= nil then
    local baseReset = AutonomousMode.reset
    function AutonomousMode:reset(...)
        ADForageWagon.reset(self)
        return baseReset(self, ...)
    end

    local baseHandle = AutonomousMode.handleFinishedTask
    function AutonomousMode:handleFinishedTask(...)
        if self.wagonStage ~= nil then
            local ok, err = FarmPilotCall(ADForageWagon.handleStage, self)
            if not ok then
                log("ERREUR vidage de l'autochargeuse : %s", tostring(err))
                ADForageWagon.reset(self)
                self.vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(self.vehicle, ADTaskModule.DONT_PROPAGATE))
            end
            return
        end
        return baseHandle(self, ...)
    end

    -- déchargement aux déclencheurs (silo couloir compris) pendant l'étape « unload »
    local baseUnloadAt = AutonomousMode.shouldUnloadAtTrigger
    function AutonomousMode:shouldUnloadAtTrigger(...)
        if self.wagonStage == "unload" then
            return true
        end
        return baseUnloadAt ~= nil and baseUnloadAt(self, ...) or false
    end
end

-- destination du déchargement pendant l'étape « unload » (AutoDrive.getDistanceToUnloadPosition)
if ADParkUnload ~= nil and ADParkUnload.unloadMarker ~= nil then
    local baseMarker = ADParkUnload.unloadMarker
    function ADParkUnload.unloadMarker(rootVehicle)
        local m = baseMarker(rootVehicle)
        if m ~= nil then
            return m
        end
        local ad = rootVehicle ~= nil and rootVehicle.ad or nil
        if ad == nil or ad.stateModule == nil or ad.stateModule:getMode() ~= AutoDrive.MODE_AUTONOMOUS then
            return nil
        end
        local mode = ad.stateModule:getCurrentMode()
        if mode ~= nil and mode.wagonStage == "unload" then
            return mode.wagonMarker
        end
        return nil
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Fenêtre de la roue dentée : « Zone de vidage (silo) » pour l'autochargeuse
-- ------------------------------------------------------------------------------------------------------------
if ADBalerSettingsGui ~= nil and ADBalerSettingsGui.refreshItems ~= nil then
    local baseRefresh = ADBalerSettingsGui.refreshItems
    function ADBalerSettingsGui:refreshItems(...)
        local r = baseRefresh(self, ...)
        local tool = self.ctx ~= nil and self.ctx.tool or nil
        if not ADForageWagon.isWagon(tool) or tool.spec_baler ~= nil or self.draft == nil then
            return r
        end
        local info
        if self.mode == "markers" then
            info = g_i18n:getText("gui_ad_wagon_pick")
        else
            for _, row in ipairs(self.rows) do
                if row.kind == "refill" then
                    row.text = g_i18n:getText("gui_ad_wagon_unload")
                end
            end
            local okL, label = FarmPilotCall(ADAutonomousManager.toolShortLabel, tool)
            info = string.format(g_i18n:getText("gui_ad_wagon_head"), okL and label or ADAutonomousManager.toolLabel(tool), tostring(self.ctx.field),
                ADForageWagon.levelText(tool))
            local status
            if self.message ~= nil then
                status = self.message == g_i18n:getText("gui_ad_baler_needRefill") and g_i18n:getText("gui_ad_wagon_need") or self.message
            elseif self.saved ~= nil and ADBalerManager.isValid(self.saved) and self.draft.refill == self.saved.refill then
                status = g_i18n:getText("gui_ad_seeder_statusOk")
            else
                status = g_i18n:getText("gui_ad_seeder_statusTodo")
            end
            info = info .. "\n" .. status
        end
        self.infoText:setText(info or "")
        self.settingsList:reloadData()
        return r
    end
end
