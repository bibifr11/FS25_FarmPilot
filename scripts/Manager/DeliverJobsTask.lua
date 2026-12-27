-- [morceau] Task : départ, échange, attente et arrêt. Suite de DeliverJobs.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADDeliverJobs = nil end -- [morceau]
local fpp = FarmPilotParts.DeliverJobs -- [morceau]
local safe, nameOf, setProduct = fpp.safe, fpp.nameOf, fpp.setProduct -- [morceau]

-- départ d'une tâche : charger (la remorque attelée prend le produit)
function ADDeliverJobs.startJob(mode, job)
    local vehicle, sm = mode.vehicle, mode.vehicle.ad.stateModule
    mode.fpJob = job
    mode.fpNoDrop = nil
    ADDeliverJobs.claims[vehicle] = job.key
    mode.fpPhase = "load"
    mode.state = PickupAndDeliverMode.STATE_PICKUP_FROM_NEXT_TARGET
    setProduct(vehicle, job.ft)
    sm:setFirstMarkerByWayPointId(job.loadId)
    sm:setSecondMarkerByWayPointId(job.deliverId)
    ADDeliverJobs.log("%s : tâche %d %s : %s → %s (%s)", nameOf(vehicle), job.index, job.task.ft, tostring(job.loadName), tostring(job.deliverName), job.why)
    if job.silo and ADDeliverSilo ~= nil then
        return ADDeliverSilo.startJob(mode, job)
    end
    return LoadAtDestinationTask:new(vehicle, job.loadId)
end

-- la remorque attelée ne prend pas le produit : poser la sienne (si attelée) et atteler la vide qui le prend
function ADDeliverJobs.startSwap(mode, job)
    local vehicle, s = mode.vehicle, job.swap
    -- (25/11) la masse avant calculée avec cette remorque, prise d'abord (MassAutoModes.lua)
    if ADMassAutoModes ~= nil and ADMassAutoModes.beforeTrailer ~= nil then
        if safe(ADMassAutoModes.beforeTrailer, mode, s.empty) == true then
            mode.fpPhase = nil
            mode.state = PickupAndDeliverMode.STATE_INIT
            return ADDeliverJobs.HANDLED
        end
    end
    ADDeliverJobs.claims[vehicle] = job.key
    mode.fpPhase = "swap"
    mode.fpJob = nil
    mode.fpNoDrop = nil
    mode.state = PickupAndDeliverMode.STATE_INIT
    ADDeliverJobs.log("%s : tâche %d %s (%s) : change de remorque, %s puis attelle « %s »", nameOf(vehicle), job.index, job.task.ft, job.why,
        s.full ~= nil and ("pose « " .. ADTrailerHitch.label(s.full) .. " » sur « " .. tostring(s.place.marker.name) .. " »")
        or s.drop ~= nil and ("pose « " .. ADTrailerHitch.label(s.drop) .. " » à sa place « " .. tostring(s.dropMarker ~= nil and s.dropMarker.name) .. " »")
        or "rien à poser", ADTrailerHitch.label(s.empty))
    if s.drop ~= nil then
        -- sans places : celle attelée à sa place de parking, puis la remorque adaptée ; le mode repart ensuite
        ADTrailerSwap.claim(vehicle, nil, s.empty)
        vehicle.ad.stateModule:setFpTrailer(s.empty)
        vehicle.ad.fpDeliverAutoTrailer = s.empty
        ADTrailerHitch.startDropFirst(mode, s.drop, s.empty, nil)
        return ADDeliverJobs.HANDLED
    end
    if s.full == nil then
        if s.anywhere then
            vehicle.ad.fpDeliverAutoTrailer = s.empty
        end
        ADTrailerSwap.claim(vehicle, nil, s.empty)
        vehicle.ad.stateModule:setFpTrailer(s.empty)
        ADTrailerHitch.startFetch(mode, s.empty, nil, "swap")
        return ADDeliverJobs.HANDLED
    end
    s.stage = "pending"
    mode.fpSwap = s
    ADTrailerSwap.claim(vehicle, s.place.marker.id, s.empty)
    ADTrailerSwap.handleFinishedTask(mode) -- route vers la place, dételage, attelage de la vide, puis le mode reprend
    return ADDeliverJobs.HANDLED
end

-- rien à faire : remorque attelée vide et une place libre -> { trailer, place } ; sinon nil
function ADDeliverJobs.dropPlan(vehicle)
    if ADTrailerSwap == nil or ADTrailerHitch == nil or ADDetachToolTask == nil then
        return nil
    end
    local folder = ADTrailerSwap.folder(vehicle)
    if folder == nil then
        return nil
    end
    local attached = ADTrailerHitch.attachedTrailers(vehicle)
    local trailer = attached[1]
    if #attached ~= 1 or not ADTrailerHitch.isTrailerObject(trailer) or not ADTrailerSwap.isEmpty(trailer) then
        return nil
    end
    for _, p in ipairs(ADTrailerSwap.places(folder)) do
        if #ADTrailerSwap.occupants(p, vehicle) == 0 then
            return { trailer = trailer, place = p }
        end
    end
    return nil
end

function ADDeliverJobs.onStop(mode)
    if mode ~= nil and mode.vehicle ~= nil then
        ADDeliverJobs.release(mode.vehicle)
        ADDeliverJobs.seen[mode.vehicle] = nil
        mode.fpPhase = nil
        mode.fpJob = nil
        mode.fpDrop = nil
        mode.fpNoDrop = nil
        if ADDeliverSilo ~= nil then
            ADDeliverSilo.onStop(mode.vehicle)
        end
    end
end

-- départ refusé : Autonome Oui sans tâche complète
function ADDeliverJobs.startBlocked(vehicle)
    local cfg = ADDeliverJobs.config(vehicle)
    if ADDeliverJobs.status(cfg) ~= "ok" then -- sans tâche : rien à faire (le HUD du mode n'a plus de marqueurs à choisir)
        return true
    end
    return false
end

-- hook PickupAndDeliverMode:start : true = départ refusé (message)
function ADDeliverJobs.checkStart(vehicle)
    if not ADDeliverJobs.startBlocked(vehicle) then
        return false
    end
    ADDeliverJobs.log("%s : départ refusé, aucune tâche complète", nameOf(vehicle))
    AutoDriveMessageEvent.sendMessageOrNotification(vehicle, ADMessagesManager.messageTypes.ERROR, "$l10n_fp_deliver_todoStart;", 12000)
    if vehicle.ad.stateModule:isActive() then
        vehicle:stopAutoDrive()
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Attente sur place : arrêté, nouvelle lecture toutes les WAIT_MS ; tous les feux éteints (Addon/LightsOff.lua)
-- ------------------------------------------------------------------------------------------------------------
DeliverWaitTask = ADInheritsFrom(AbstractTask)

function DeliverWaitTask:new(vehicle, why)
    local o = DeliverWaitTask:create()
    o.vehicle = vehicle
    o.why = why
    o.timer = ADDeliverJobs.WAIT_MS
    return o
end

function DeliverWaitTask:setUp()
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

function DeliverWaitTask:update(dt)
    self.vehicle.ad.fpDeliverWaitUntil = (g_time or 0) + 1000 -- feux éteints pendant l'attente, voir Addon/LightsOff.lua
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
    self.timer = self.timer - dt
    if self.timer <= 0 then
        self:finished()
    end
end

function DeliverWaitTask:abort()
end

function DeliverWaitTask:finished()
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

function DeliverWaitTask:getI18nInfo()
    return "$l10n_fp_deliver_waiting;" .. string.format(" (%d s)", math.max(0, math.ceil(self.timer / 1000)))
end

-- ------------------------------------------------------------------------------------------------------------
-- (02/12) Copier / coller les réglages (Ctrl+C / Ctrl+V d'AutoDrive) : les tâches Charger et livrer suivent
-- ------------------------------------------------------------------------------------------------------------
-- Le presse-papiers d'AutoDrive (UserDataManager.lua) garde le mode, les destinations et les réglages du véhicule ;
-- on y ajoute le texte des tâches (état #fpDeliverJobs). Coller : les tâches du camion copié remplacent celles du
-- camion collé (rien de copié par une ancienne version : on n'y touche pas).
if ADUserDataManager ~= nil and ADUserDataManager.getSettingsClipboard ~= nil then
    local function clipboardOf(self, userId)
        local uniqueId = self.isSinglePlayerOrHost and ADUserDataManager.SinglePlayer or userId
        local user = uniqueId ~= nil and self.users ~= nil and self.users[uniqueId] or nil
        return user ~= nil and user.settingsClipboard or nil
    end

    local baseCopy = ADUserDataManager.getSettingsClipboard
    function ADUserDataManager:getSettingsClipboard(vehicle, userId)
        baseCopy(self, vehicle, userId)
        local clip = clipboardOf(self, userId)
        local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
        if clip ~= nil and sm ~= nil then
            clip.fpDeliverJobs = sm.fpDeliverJobs or ""
        end
    end

    local basePaste = ADUserDataManager.applySettingsClipboard
    function ADUserDataManager:applySettingsClipboard(vehicle, userId)
        basePaste(self, vehicle, userId)
        local clip = clipboardOf(self, userId)
        local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
        if clip ~= nil and clip.fpDeliverJobs ~= nil and sm ~= nil and sm.setFpDeliverJobs ~= nil then
            sm:setFpDeliverJobs(clip.fpDeliverJobs)
            ADDeliverJobs.log("%s : tâches Charger et livrer collées (%d tâche(s))", nameOf(vehicle), #ADDeliverJobs.decode(clip.fpDeliverJobs).tasks)
        end
    end
end
