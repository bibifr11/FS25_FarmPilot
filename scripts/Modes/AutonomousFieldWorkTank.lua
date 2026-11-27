-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkTank.lua
-- Mode Autonome, travail au champ avec notre plan : cuve de l'outil (semoir, pulvé, épandeurs), part restante,
-- vitesse de travail, plein de carburant pendant le travail (17/11/2026).
--
-- Règles :
-- - Cuve vide au champ : la tâche le signale (opts.onEmpty) ; en attendant, elle est surveillée ici (WATCH_INTERVAL) :
--   semence du semoir (spec_sowingMachine), produit du pulvé / de l'épandeur (spec_sprayer). L'engrais d'un semoir
--   n'est pas surveillé (il peut être coupé volontairement).
--   Alors : point retenu, tâche arrêtée, FarmPilot arrêté, puis le plein du mode Autonome comme un Courseplay
--   arrêté cuve vide (AutonomousMode.onCpEmpty, enveloppé par AutonomousRefill.lua) : sortie du champ, plein comme
--   le mode Chargement, retour au champ, puis reprise EXACTE au point retenu (afterRefill, accroche dans
--   AutonomousMode:handleRefillStage). Pas de plein possible (rien de réglé) : arrêt, message, point gardé.
-- - Jamais de plein de carburant pendant le travail, sauf sous 5 % (ADTaskModule:isJobRunning : plan en cours =
--   travail en cours ; le seuil de secours de 5 % de TaskModule reste) ; plein à la fin du champ.
-- - Quantité « juste ce qu'il faut » (SprayerManager) : part restante du champ = points restants de la part / total
--   (remainingShare) ; vitesse de travail = celle de notre tâche, bornée par la limite de l'outil (workSpeed), au lieu
--   des réglages de Courseplay.
-- - Bâche : jamais touchée ici (épandeur, pulvé, semoir : jamais de bâche, règle du mode Autonome inchangée).
-- - Reste de l'épandeur, même produit au champ suivant : par la fin de champ habituelle (AutoDrive.onCpFinished ->
--   ADSprayerDump), inchangée.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur ADSprayerManager.remainingShare et .workSpeed ;
-- une ligne dans AutonomousMode.lua (handleRefillStage, retour du plein : afterRefill) et TaskModule.lua
-- (isJobRunning). Chargé par register.lua après AutonomousFieldWorkResume.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.WATCH_INTERVAL = 1000  -- ms entre deux regards sur la cuve
ADFieldWorkMode.EMPTY_SHARE = 0.002    -- part de la cuve : en dessous, vide
ADFieldWorkMode.STOP_WAIT = 30000      -- ms au plus pour que FarmPilot s'arrête avant le plein

local trace = ADFieldWorkMode.trace
local nameOf = ADFieldWorkMode.nameOf

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function objectsOf(vehicle)
    if vehicle.getChildVehicles ~= nil then
        local ok, list = FarmPilotCall(vehicle.getChildVehicles, vehicle)
        if ok and type(list) == "table" then
            return list
        end
    end
    return { vehicle }
end

-- true, nom de l'outil si la cuve surveillée d'un outil est vide (kind : « semis », « traitement », « fumier »)
function ADFieldWorkMode.tankEmpty(vehicle, kind)
    for _, o in pairs(objectsOf(vehicle)) do
        local spec = nil
        if kind == "semis" then
            spec = o.spec_sowingMachine
        else
            spec = o.spec_sprayer
        end
        local idx = spec ~= nil and spec.fillUnitIndex or nil
        if idx ~= nil and o.getFillUnitCapacity ~= nil and o.getFillUnitFillLevel ~= nil then
            local okC, cap = FarmPilotCall(o.getFillUnitCapacity, o, idx)
            local okL, level = FarmPilotCall(o.getFillUnitFillLevel, o, idx)
            if okC and okL and type(cap) == "number" and cap > 0 and type(level) == "number" and level <= cap * ADFieldWorkMode.EMPTY_SHARE then
                local n = o.getName ~= nil and select(2, FarmPilotCall(o.getName, o)) or "?"
                return true, tostring(n)
            end
        end
    end
    return false
end

-- fn appelé à l'image où FarmPilot est arrêté (au plus STOP_WAIT ms)
local function whenStopped(vehicle, fn)
    local mission = g_currentMission
    if mission == nil or mission.addUpdateable == nil or mission.removeUpdateable == nil then
        fn()
        return
    end
    local waited = 0
    local once = {}
    once.update = function(self, dt)
        waited = waited + (dt or 0)
        if vehicle.ad.stateModule:isActive() and waited < ADFieldWorkMode.STOP_WAIT then
            return
        end
        mission:removeUpdateable(self)
        local ok, err = FarmPilotCall(fn)
        if not ok then
            trace("ERREUR plein après la cuve vide : %s", tostring(err))
        end
    end
    mission:addUpdateable(once)
end

-- ------------------------------------------------------------------------------------------------------------
-- Cuve vide
-- ------------------------------------------------------------------------------------------------------------
-- (enveloppe de la mise à jour de la tâche) regard sur la cuve
function ADFieldWorkMode.watchTank(ctx, task, dt)
    local kind = ctx.profile ~= nil and ctx.profile.kind or nil
    if ctx.ended or kind == nil or kind == "sol" or ctx.mode == nil or (ADFieldWorkMode.NO_TANK ~= nil and ADFieldWorkMode.NO_TANK[kind]) then -- (17/11) herbe, rouleau, broyeur : pas de cuve (AutonomousFieldWorkGrass.lua)
        return
    end
    ctx.tankTimer = (ctx.tankTimer or 0) + (dt or 0)
    if ctx.tankTimer < ADFieldWorkMode.WATCH_INTERVAL then
        return
    end
    ctx.tankTimer = 0
    local ok, empty, label = FarmPilotCall(ADFieldWorkMode.tankEmpty, ctx.mode.vehicle, kind)
    if ok and empty then
        ctx.emptyTool = label
        ADFieldWorkMode.onEmpty(ctx.mode, ctx)
    end
end

function ADFieldWorkMode.onEmpty(mode, ctx)
    if ctx.ended or mode.fieldWorkCtx ~= ctx then
        return
    end
    local vehicle = mode.vehicle
    if ctx.task ~= nil then
        ADFieldWorkMode.noteProgress(ctx, ctx.task)
    end
    trace("%s : champ %s : cuve vide (%s) au point %s : plein, puis reprise à ce point", nameOf(vehicle), ctx.fieldId,
        tostring(ctx.emptyTool or "outil"), tostring(ctx.index))
    ADFieldWorkMode.message(vehicle, "INFO", "AD_fpField_empty", ctx.fieldId)
    ADFieldWorkMode.endTask(mode, ctx)
    mode.driveToDestinationTask = nil
    vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
    whenStopped(vehicle, function()
        local started = AutonomousMode ~= nil and AutonomousMode.onCpEmpty ~= nil and AutonomousMode.onCpEmpty(vehicle) == true
        if not started then
            trace("%s : pas de plein possible (outil pas réglé, zone inconnue) : arrêt, le point %s reste retenu", nameOf(vehicle), tostring(ctx.index))
            ADFieldWorkMode.message(vehicle, "ERROR", "AD_fpField_noRefill")
        end
    end)
end

-- (hook ADTaskModule:isJobRunning) plan FarmPilot en cours : pas de plein de carburant automatique (sauf secours)
function ADFieldWorkMode.isWorking(vehicle)
    local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    if sm == nil or not sm:isActive() or sm:getMode() ~= AutoDrive.MODE_AUTONOMOUS or vehicle.ad.modes == nil then
        return false
    end
    local mode = vehicle.ad.modes[AutoDrive.MODE_AUTONOMOUS]
    return mode ~= nil and mode.fieldWorkStage ~= nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Part restante et vitesse (enveloppes de SprayerManager.lua)
-- ------------------------------------------------------------------------------------------------------------
-- part du champ qui reste à ce véhicule (0..1) d'après son point retenu ; nil s'il ne travaille pas avec notre plan
function ADFieldWorkMode.remainingShare(vehicle)
    local ref = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpFieldWork or nil
    if ref == nil or FPPlanStore == nil then
        return nil
    end
    local plan, settings = FPPlanStore.get(ref.key)
    local pv = plan ~= nil and plan.perVehicle ~= nil and plan.perVehicle[ref.part or ref.vid] or nil
    -- (étape 8) morceau de part : seulement ses points from..to
    local from = tonumber(ref.from) or 1
    local to = tonumber(ref.to) or (pv ~= nil and #(pv.waypoints or {}) or 0)
    local total = pv ~= nil and (to - from + 1) or 0
    if total <= 0 then
        return nil
    end
    local work = settings ~= nil and settings.fpWork or nil
    local index = work ~= nil and work.progress ~= nil and tonumber(work.progress[ref.vid]) or from
    return math.max(0, math.min(1, (to - index + 1) / total))
end

function ADFieldWorkMode.taskSpeed()
    return FieldWorkTaskFollow ~= nil and tonumber(FieldWorkTaskFollow.WORK_SPEED) or 12
end

if ADSprayerManager ~= nil and ADSprayerManager.remainingShare ~= nil then
    local baseShare = ADSprayerManager.remainingShare
    function ADSprayerManager.remainingShare(vehicle, ...)
        local ok, share = FarmPilotCall(ADFieldWorkMode.remainingShare, vehicle)
        if ok and share ~= nil then
            return share
        end
        return baseShare(vehicle, ...)
    end
end

if ADSprayerManager ~= nil and ADSprayerManager.workSpeed ~= nil then
    local baseSpeed = ADSprayerManager.workSpeed
    function ADSprayerManager.workSpeed(tool, vehicle, ...)
        if vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpFieldWork ~= nil then
            local limit = baseSpeed(tool, nil, ...) -- limite de l'outil seule (pas les réglages de Courseplay)
            local speed = ADFieldWorkMode.taskSpeed()
            if type(limit) == "number" and limit > 0 then
                return math.min(limit, speed)
            end
            return speed
        end
        return baseSpeed(tool, vehicle, ...)
    end
end
