-- ============================================================================================================
-- FarmPilot : MachineTexts.lua
-- Textes affichés : chaque texte nomme le type réel de la machine de récolte (25/12).
--
-- Avant : « buse de la moissonneuse », « Déchargement de la moissonneuse », « Décharger moissonneuse » derrière une
-- arracheuse.
--
-- Règle :
-- - types : combine (moissonneuse), chopper (ensileuse), root (arracheuse : pommes de terre, betteraves, carottes...),
--   vine (vendangeuse), cane (canne à sucre), other (autre récolteuse, ou machine pas encore connue) ;
-- - un texte X des traductions vaut pour la moissonneuse ; X_root, X_chopper... le remplacent pour les autres types.
--   Pas de X_<type> : le texte X reste ;
-- - la benne qui va se garer près du rang suivant pendant que la machine tourne le dit (avant : « Calcule le trajet
--   vers la moissonneuse »).
-- Affichage seulement : aucune tâche ni aucun trajet ne change.
--
-- Branché par : enveloppes posées au chargement sur AbstractTask.getHarvesterI18n, ADStateModule:setCurrentTaskInfo,
-- CatchCombinePipeTask:getI18nInfo, AutoDriveHud:getModeName, ADSettingsPage:onFrameOpen ; appels dans HudModeGuide.lua,
-- AutonomousHeaderCollect.lua, AutonomousHeaderLeave.lua et AutonomousHarvesterUnloaders.lua. Chargé par register.lua
-- après les tâches et les modes.
-- ============================================================================================================

ADMachineTexts = {}

ADMachineTexts.CHECK = 3000 -- ms entre deux lectures du type, ou de la machine du champ de la benne
ADMachineTexts.ROOT_CROPS = { "POTATO", "SUGARBEET", "SUGARBEET_CUT", "CARROT", "PARSNIP", "BEETROOT", "REDBEET", "ONION" }

-- ------------------------------------------------------------------------------------------------------------
-- Type de la machine
-- ------------------------------------------------------------------------------------------------------------
local function readKind(machine)
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.isStraddle ~= nil and ADFieldWorkMode.isStraddle(machine) then
        return "vine"
    elseif machine.ad.isSugarcaneHarvester then
        return "cane"
    elseif machine.ad.isChopper then
        return "chopper"
    end
    local spec = machine.spec_combine
    if spec == nil or machine.getFillUnitSupportedFillTypes == nil then
        return "other"
    end
    local types = machine:getFillUnitSupportedFillTypes(spec.fillUnitIndex or 1) or {}
    local function takes(names)
        for _, name in ipairs(names) do
            local index = g_fillTypeManager:getFillTypeIndexByName(name)
            if index ~= nil and types[index] then
                return true
            end
        end
        return false
    end
    if takes(ADRootHarvester.GRAIN) then
        return "combine"
    end
    return takes(ADMachineTexts.ROOT_CROPS) and "root" or "other"
end

function ADMachineTexts.kind(machine)
    if machine == nil or machine.ad == nil then
        return "other"
    end
    local ad, now = machine.ad, g_time or 0
    if ad.fpTextKind == nil or now - ad.fpTextKindAt > ADMachineTexts.CHECK or now < ad.fpTextKindAt then
        local ok, kind = pcall(readKind, machine)
        kind = ok and kind or "other"
        if kind ~= ad.fpTextKind then
            print(string.format("[FP-Hud] %s : nommee « %s » dans les textes%s", tostring(machine.getName ~= nil and machine:getName() or "?"), kind,
                ok and "" or " (type pas lu)"))
        end
        ad.fpTextKind, ad.fpTextKindAt = kind, now
    end
    return ad.fpTextKind
end

-- machine servie par la benne : celle qu'elle vide, sinon celle qui a le même champ, sinon la dernière vidée
function ADMachineTexts.machineOf(vehicle)
    if vehicle == nil or vehicle.ad == nil then
        return nil
    end
    if vehicle.spec_combine ~= nil then
        return vehicle
    end
    local ad, now = vehicle.ad, g_time or 0
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    if mode ~= nil and mode.combine ~= nil then
        return mode.combine
    end
    if ad.fpTextFieldAt == nil or now - ad.fpTextFieldAt > ADMachineTexts.CHECK or now < ad.fpTextFieldAt then
        ad.fpTextFieldAt, ad.fpTextField = now, nil
        local marker = ad.stateModule ~= nil and ad.stateModule:getFirstMarker() or nil
        local list = g_currentMission.vehicleSystem ~= nil and g_currentMission.vehicleSystem.vehicles or {}
        for _, v in pairs(marker ~= nil and list or {}) do
            if v.spec_combine ~= nil and v.ad ~= nil and (v.ad.isHarvester or v.ad.isChopper) and v.getRootVehicle ~= nil then
                local root = v:getRootVehicle()
                local sm = root ~= nil and root ~= vehicle and root.ad ~= nil and root.ad.stateModule or nil
                if sm ~= nil and sm:getFirstMarker() == marker then
                    ad.fpTextField = v
                    break
                end
            end
        end
    end
    return ad.fpTextField or ad.lastHarvester
end

-- ------------------------------------------------------------------------------------------------------------
-- Textes
-- ------------------------------------------------------------------------------------------------------------
-- clé du texte pour ce type de machine
function ADMachineTexts.keyFor(key, kind)
    if kind ~= nil and kind ~= "combine" and g_i18n:hasText(key .. "_" .. kind) then
        return key .. "_" .. kind
    end
    return key
end

function ADMachineTexts.key(key, machine)
    return ADMachineTexts.keyFor(key, ADMachineTexts.kind(machine))
end

function ADMachineTexts.modeName(vehicle)
    return g_i18n:getText(ADMachineTexts.key("AD_MODE_UNLOAD", ADMachineTexts.machineOf(vehicle)))
end

-- « l'arracheuse », « l'ensileuse »...
function AbstractTask.getHarvesterI18n(combine)
    if combine == nil then
        return "$l10n_AD_task_hv_other;"
    end
    return "$l10n_AD_task_hv_" .. ADMachineTexts.kind(combine) .. ";"
end

-- texte de la tâche en cours : les phrases entières (« Déchargement de la moissonneuse ») prennent le type de la machine
ADMachineTexts.TASK_KEYS = {
    AD_task_unloading_combine = true, AD_task_drive_to_combine_pipe = true, AD_task_reversing_from_combine = true,
    AD_task_step_aside = true, AD_task_autonomous_headerPlace = true, AD_task_autonomous_headerGateIn = true
}

function ADMachineTexts.taskText(vehicle, text)
    if type(text) ~= "string" or string.find(text, "$l10n_", 1, true) == nil then
        return text
    end
    local kind = nil
    return (string.gsub(text, "%$l10n_([%w_]+);", function(key)
        if not ADMachineTexts.TASK_KEYS[key] then
            return nil
        end
        if kind == nil then
            local task = vehicle.ad.taskModule ~= nil and vehicle.ad.taskModule.activeTask or nil
            local machine = task ~= nil and (task.combine or (type(task.job) == "table" and task.job.combine)) or nil
            kind = ADMachineTexts.kind(machine or ADMachineTexts.machineOf(vehicle))
        end
        return "$l10n_" .. ADMachineTexts.keyFor(key, kind) .. ";"
    end))
end

local baseSetTaskInfo = ADStateModule.setCurrentTaskInfo
function ADStateModule:setCurrentTaskInfo(text)
    local ok, named = pcall(ADMachineTexts.taskText, self.vehicle, text)
    return baseSetTaskInfo(self, ok and named or text)
end

-- benne pendant que l'arracheuse tourne ou finit un rang trop court : ce qu'elle fait vraiment
local baseCatchText = CatchCombinePipeTask.getI18nInfo
function CatchCombinePipeTask:getI18nInfo()
    if self.fpRootTurnHold and (self.state == CatchCombinePipeTask.STATE_DELAY_PATHPLANNING or self.state == CatchCombinePipeTask.STATE_DRIVING) then
        local w, back = self.fpTurnWait, self.fpTurnBack
        local phase = w ~= nil and w.phase or nil
        if phase == "search" then
            return "$l10n_AD_task_look_for_spot;"
        elseif phase == "plan" then
            return "$l10n_AD_task_plan_to_spot;"
        elseif phase == "drive" then
            return "$l10n_AD_task_go_park;"
        elseif back ~= nil and not back.done then
            return "$l10n_AD_task_back_off_spot;"
        elseif self.fpRowHold and not CatchCombinePipeTask.fpWaitsAhead(w) then
            return "$l10n_AD_task_approach_wait; " .. AbstractTask.getHarvesterI18n(self.combine) -- dans son rang, pas en demi-tour
        end
    end
    return baseCatchText(self)
end

-- nom du mode dans le titre du HUD
local baseModeName = AutoDriveHud.getModeName
function AutoDriveHud:getModeName(vehicle)
    if vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_UNLOAD then
        return ADMachineTexts.modeName(vehicle)
    end
    return baseModeName(self, vehicle)
end

-- page « Déchargement » des paramètres : réglage de vidage de la machine conduite
local basePageOpen = ADSettingsPage.onFrameOpen
function ADSettingsPage:onFrameOpen(...)
    basePageOpen(self, ...)
    local option = self.settingElements ~= nil and self.settingElements["unloadCallMode"] or nil
    if option == nil then
        return
    end
    FarmPilotCall(function()
        local kind = ADMachineTexts.kind(ADMachineTexts.machineOf(AutoDrive.getControlledVehicle()))
        for _, e in pairs(option.elements or {}) do
            if e.name == "ignore" and e.setText ~= nil then
                e:setText(g_i18n:getText(ADMachineTexts.keyFor("gui_ad_unloadCallMode_tooltip", kind)))
            end
        end
        for _, e in pairs(option.parent ~= nil and option.parent.elements or {}) do
            if e ~= option and e.setText ~= nil then
                e:setText(g_i18n:getText(ADMachineTexts.keyFor("gui_ad_unloadCallMode", kind)))
            end
        end
    end)
end
