-- [morceau] Start : départ, arrêt et boutons du HUD. Suite de SiloCompactorTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADSiloJob, SiloCompactTask = nil end -- [morceau]
local fpp = FarmPilotParts.SiloCompactorTask -- [morceau]
local log, nameOf = fpp.log, fpp.nameOf -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Lancer / arrêter (serveur)
-- ------------------------------------------------------------------------------------------------------------
-- raison du refus, ou nil
function ADSiloJob.refusal(vehicle, silo)
    if silo == nil then
        return "gui_ad_silo_noSilo"
    end
    if not ADSiloCompactor.isFilling(silo) then
        return "gui_ad_silo_closed"
    end
    if not ADSiloCompactor.isCompactorCandidate(vehicle) then
        return "gui_ad_silo_hasTrailer"
    end
    local other = ADSiloCompactor.getCompactor(silo)
    if other ~= nil and other ~= vehicle then
        return "gui_ad_silo_busy"
    end
    return nil
end

function ADSiloJob.isRunning(vehicle)
    local task = vehicle.ad ~= nil and vehicle.ad.taskModule ~= nil and vehicle.ad.taskModule:getActiveTask() or nil
    return vehicle.ad.fpSiloJob ~= nil and vehicle.ad.stateModule:isActive() or (task ~= nil and task.fpSiloCompact == true)
end

function ADSiloJob.start(vehicle, silo)
    local why = ADSiloJob.refusal(vehicle, silo)
    if why ~= nil then
        log("%s : tassage refuse (%s)", nameOf(vehicle), why)
        AutoDriveMessageEvent.sendMessageOrNotification(vehicle, ADMessagesManager.messageTypes.WARN, "$l10n_AD_Driver_of; %s: $l10n_" .. why .. ";", 5000, vehicle.ad.stateModule:getName())
        return false
    end
    local sm = vehicle.ad.stateModule
    if sm:isActive() then
        vehicle:stopAutoDrive()
    end
    local cx, cz = ADSiloJob.center(silo)
    ADSiloJob.selectSilo(vehicle, silo)
    vehicle.ad.fpSiloJob = { x = cx, z = cz }
    sm:setMode(AutoDrive.MODE_COMPACT or AutoDrive.MODE_DRIVETO)
    log("%s : demarre le tassage (silo %.0f, %.0f)", nameOf(vehicle), cx, cz)
    sm:getCurrentMode():start(AutoDrive.USER_PLAYER)
    return true
end

function ADSiloJob.stop(vehicle)
    local wasRunning = ADSiloJob.isRunning(vehicle)
    vehicle.ad.fpSiloJob = nil
    if wasRunning and vehicle.ad.stateModule:isActive() then
        log("%s : tassage arrete par le joueur", nameOf(vehicle))
        vehicle:stopAutoDrive()
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- HUD : roue dentée « Tassage » (même case que la roue du semoir, mode « Tassage » seulement)
-- ------------------------------------------------------------------------------------------------------------
function ADSiloJob.gearShown(vehicle)
    return vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil
        and AutoDrive.MODE_COMPACT ~= nil and vehicle.ad.stateModule:getMode() == AutoDrive.MODE_COMPACT
end

function ADSiloJob.hudGear(vehicle, status, toolTip)
    if status ~= nil and status ~= "none" then
        return status, toolTip
    end
    if not ADSiloJob.gearShown(vehicle) then
        return status, toolTip
    end
    return ADSiloJob.isRunning(vehicle) and "ok" or "todo", "gui_ad_silo_tooltip"
end

function ADSiloJob.onGear(vehicle, button, isDown, isUp)
    if button == 1 and isUp then
        if ADSiloCompactGui ~= nil then
            ADSiloCompactGui.open(vehicle)
        end
        return true
    end
    if button > 0 and button < 4 and isDown then
        return true, true
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes : « Conduire vers »
-- ------------------------------------------------------------------------------------------------------------
-- tassage demandé (fenêtre) ou repris au chargement : va au silo, ou tasse tout de suite s'il y est
function ADSiloJob.startJob(mode)
    local v = mode.vehicle
    local job = v.ad.fpSiloJob
    local silo = ADSiloJob.findSilo(job.x, job.z)
    local why = ADSiloJob.refusal(v, silo)
    if why ~= nil then
        log("%s : tassage impossible (%s)", nameOf(v), why)
        v.ad.fpSiloJob = nil
        AutoDriveMessageEvent.sendMessageOrNotification(v, ADMessagesManager.messageTypes.WARN, "$l10n_AD_Driver_of; %s: $l10n_" .. why .. ";", 5000, v.ad.stateModule:getName())
        if v.ad.stateModule:isActive() then
            v:stopAutoDrive()
        end
        return
    end
    if not v.ad.stateModule:isActive() then
        v:startAutoDrive()
        v.ad.fpSiloJob = job -- (startAutoDrive ne passe pas par stopAutoDrive, gardé par sécurité)
    end
    mode:reset()
    local g = ADSiloCompactor.getGeometry(silo)
    if ADSiloCompactor.vehicleDistance(g, v) < ADSiloJob.NEAR_START then
        mode.fpSiloTask = SiloCompactTask:new(v, silo)
        v.ad.taskModule:addTask(mode.fpSiloTask)
        return
    end
    local wp = ADSiloJob.markerInSilo(silo) or ADSiloJob.entryWayPoint(v, silo)
    if wp == nil then
        log("%s : aucun marqueur dans le silo ni point du reseau devant l'entree", nameOf(v))
        v.ad.fpSiloJob = nil
        AutoDriveMessageEvent.sendMessageOrNotification(v, ADMessagesManager.messageTypes.WARN, "$l10n_AD_Driver_of; %s: $l10n_gui_ad_silo_noRoute;", 6000, v.ad.stateModule:getName())
        v.ad.taskModule:addTask(StopAndDisableADTask:new(v), ADTaskModule.DONT_PROPAGATE)
        return
    end
    log("%s : part au silo (point %s)", nameOf(v), tostring(wp))
    mode.destinationID = wp
    mode.driveToDestinationTask = DriveToDestinationTask:new(v, wp)
    mode.fpSiloDrive = true -- mode « Tassage » : arrivée au silo, voir SiloCompactMode.lua
    v.ad.taskModule:addTask(mode.driveToDestinationTask)
end

local baseDriveToStart = DriveToMode.start
function DriveToMode:start(user)
    local v = self.vehicle
    local sm = v.ad.stateModule
    if v.ad.fpSiloJob == nil and sm.fpSiloJobText ~= nil then
        -- partie rechargée pendant le tassage : il reprend
        local x, z = string.match(sm.fpSiloJobText, "^([%-%d%.]+);([%-%d%.]+)$")
        sm.fpSiloJobText = nil
        if x ~= nil then
            v.ad.fpSiloJob = { x = tonumber(x), z = tonumber(z) }
            log("%s : partie rechargee, reprend le tassage", nameOf(v))
        end
    end
    if v.ad.fpSiloJob ~= nil then
        local ok, err = FarmPilotCall(ADSiloJob.startJob, self)
        if not ok then
            log("%s : ERREUR depart du tassage (%s)", nameOf(v), tostring(err))
            v.ad.fpSiloJob = nil
        end
        return
    end
    return baseDriveToStart(self, user)
end

local baseDriveToFinished = DriveToMode.handleFinishedTask
function DriveToMode:handleFinishedTask()
    local v = self.vehicle
    if self.fpSiloTask ~= nil then
        -- fin du tassage (silo fermé, ou 100 % avec « s'arrêter ») : arrêt comme une arrivée normale
        self.fpSiloTask = nil
        v.ad.fpSiloJob = nil
        v.ad.taskModule:addTask(StopAndDisableADTask:new(v), ADTaskModule.DONT_PROPAGATE)
        return
    end
    if self.driveToDestinationTask ~= nil and v.ad.isStoppingWithError == false and self.destinationID ~= nil
        and self.fpHitch == nil and self.fpSwap == nil then -- attelage / échange de bennes en cours : TrailerHitch.lua d'abord
        local silo = nil
        if v.ad.fpSiloJob ~= nil then
            silo = ADSiloJob.findSilo(v.ad.fpSiloJob.x, v.ad.fpSiloJob.z)
        else
            local wp = ADGraphManager:getWayPointById(self.destinationID)
            silo = wp ~= nil and ADSiloCompactor.getSiloAt(wp.x, wp.z) or nil
        end
        if silo ~= nil and ADSiloJob.refusal(v, silo) == nil then
            self.driveToDestinationTask = nil
            self.fpSiloTask = SiloCompactTask:new(v, silo)
            v.ad.taskModule:addTask(self.fpSiloTask)
            return
        end
        if silo ~= nil then
            log("%s : arrive au silo, tassage impossible (%s), arret", nameOf(v), tostring(ADSiloJob.refusal(v, silo)))
        end
        v.ad.fpSiloJob = nil
    end
    return baseDriveToFinished(self)
end

local baseDriveToReset = DriveToMode.reset
function DriveToMode:reset()
    self.fpSiloTask = nil
    return baseDriveToReset(self)
end

-- arrêt (On/Off, fin, erreur) : le tassage demandé est oublié ; outils levés.
-- Appelé au début d'AutoDrive:stopAutoDrive (une ligne dans Specialization.lua).
function ADSiloJob.onStop(vehicle)
    if vehicle == nil or vehicle.ad == nil then
        return
    end
    vehicle.ad.fpSiloJob = nil
    local task = vehicle.ad.taskModule ~= nil and vehicle.ad.taskModule:getActiveTask() or nil
    if task ~= nil and task.fpSiloCompact == true and not task.done then
        task:abort()
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Sauvegarde : réglages (#fpSiloCfg) et tassage en cours (#fpSiloJob = « x;z » du silo)
-- ------------------------------------------------------------------------------------------------------------
if ADSavegameResume ~= nil then
    local baseSave = ADSavegameResume.save
    function ADSavegameResume.save(stateModule, xmlFile, key, ...)
        if baseSave ~= nil then
            baseSave(stateModule, xmlFile, key, ...)
        end
        FarmPilotCall(function()
            local v = stateModule.vehicle
            if v == nil or v.ad == nil then
                return
            end
            if v.ad.fpSiloCfg ~= nil then
                xmlFile:setValue(key .. "#fpSiloCfg", ADSiloJob.cfgToText(v.ad.fpSiloCfg))
            elseif stateModule.fpSiloCfgText ~= nil then
                xmlFile:setValue(key .. "#fpSiloCfg", stateModule.fpSiloCfgText)
            end
            local job = v.ad.fpSiloJob
            if job ~= nil and stateModule.active then
                xmlFile:setValue(key .. "#fpSiloJob", string.format("%.2f;%.2f", job.x, job.z))
            elseif stateModule.fpSiloJobText ~= nil then
                xmlFile:setValue(key .. "#fpSiloJob", stateModule.fpSiloJobText) -- pas encore reparti depuis le chargement
            end
        end)
    end

    local baseLoad = ADSavegameResume.load
    function ADSavegameResume.load(stateModule, xmlFile, key, ...)
        if baseLoad ~= nil then
            baseLoad(stateModule, xmlFile, key, ...)
        end
        local function read(name)
            local ok, value = FarmPilotCall(xmlFile.getValue, xmlFile, key .. "#" .. name)
            if ok and type(value) == "string" and value ~= "" then
                return value
            end
            return nil
        end
        stateModule.fpSiloCfgText = read("fpSiloCfg")
        stateModule.fpSiloJobText = read("fpSiloJob")
    end
end
