-- FarmPilot : « Masse auto » dans les modes avec benne (Décharger moissonneuse, Charger, Livrer…).
--
-- Même choix que le mode Autonome (ligne « Outil avant » du HUD, dernier choix « Masse auto »), même calcul
-- (ADMassAuto.decide, avec la benne attelée comme outil arrière) et mêmes trajets (ADFrontFlow.runQueue :
-- poser la masse dans la zone des masses, atteler l'autre, ressortir en marche arrière).
--
-- Départ donné par le joueur : si la masse attelée n'est pas la bonne, le tracteur fait d'abord l'échange
-- (en mode Autonome le temps de l'échange, comme la dépose de la remorque de TrailerHitch.lua), puis le mode
-- choisi repart tout seul. Pendant le travail la masse n'est jamais changée.
-- Fin du travail : rien de nouveau ici, la remorque à sa place puis la masse dans la zone puis le tracteur
-- (ADMassAuto, enveloppe de ADFrontFlow.parkWithFront, appelée par TrailerHitch.afterStop).
--
-- Branché par : TrailerHitch.beforeStart (enveloppe ici), AutonomousMassAuto.lua (rearTool), Specialization.lua
-- (afterStop), Hud.lua et Hud/PullDownList.lua (ligne « Outil avant »), register.lua (après TrailerHitch.lua).

ADMassAutoModes = {}

local function log(fmt, ...)
    if ADAutonomousManager ~= nil and ADAutonomousManager.log ~= nil then
        ADAutonomousManager.log("[masse auto, modes] " .. fmt, ...)
    end
end

local function nameOf(vehicle)
    return tostring(vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule:getName() or "?")
end

-- la ligne « Outil avant » existe pour ce véhicule dans son mode (HUD), et le choix « Masse auto » y compte
function ADMassAutoModes.rowOn(vehicle)
    if ADMassAuto == nil or ADTrailerHitch == nil or vehicle == nil or vehicle.ad == nil or vehicle.ad.stateModule == nil then
        return false
    end
    local sm = vehicle.ad.stateModule
    if sm.getFpFrontAuto == nil or sm:getMode() == AutoDrive.MODE_AUTONOMOUS then
        return false
    end
    if not ADTrailerHitch.isTrailerMode(vehicle) or ADTrailerHitch.isDriveMode(vehicle) then
        return false
    end
    if vehicle.ad.hasCombine or (ADHeaderFlow ~= nil and ADHeaderFlow.isCombine ~= nil and ADHeaderFlow.isCombine(vehicle)) then
        return false
    end
    return true
end

-- outil arrière pour le calcul de la masse conseillée : la benne attelée ; nil hors de ces modes
function ADMassAutoModes.rearTool(vehicle)
    if not ADMassAutoModes.rowOn(vehicle) then
        return nil
    end
    if vehicle.ad.fpMassPlannedTrailer ~= nil then
        return vehicle.ad.fpMassPlannedTrailer -- (25/11) remorque qu'il va chercher (Charger et livrer)
    end
    local list = ADTrailerHitch.attachedTrailers(vehicle)
    return list[1]
end

-- (25/11) Charger et livrer : avant d'aller atteler la remorque choisie, la masse calculée avec elle. Sans masse
-- attelée et s'il en faut une : le mode s'arrête, passe à la zone des masses, puis repart (il retrouve la même
-- remorque). Une masse déjà attelée n'est jamais changée pendant le travail. true = pris en charge ici
function ADMassAutoModes.beforeTrailer(mode, trailer)
    local vehicle = mode ~= nil and mode.vehicle or nil
    if vehicle == nil or trailer == nil or ADFrontFlow == nil or ADParkButton == nil or not ADMassAutoModes.rowOn(vehicle) then
        return false
    end
    local sm = vehicle.ad.stateModule
    if not sm:getFpFrontAuto() or ADAutonomousManager.frontObject(vehicle) ~= nil then
        return false
    end
    if vehicle.ad.fpMassTriedFor == trailer then
        return false -- une seule fois pour cette remorque (échange raté : il part sans)
    end
    vehicle.ad.fpMassPlannedTrailer = trailer
    local okD, d = FarmPilotCall(ADMassAuto.decide, vehicle)
    vehicle.ad.fpMassPlannedTrailer = nil
    local name = nameOf(vehicle)
    if not okD or d == nil or d.fetch == nil then
        log("%s : avant d'atteler « %s » : masse gardée (%s)", name, ADTrailerHitch.label(trailer), tostring(okD and d ~= nil and d.why or d))
        return false
    end
    vehicle.ad.fpMassTriedFor = trailer -- (25/11) compté seulement quand l'échange part (sans zone : réessayé au départ suivant)
    local len = (vehicle.size ~= nil and vehicle.size.length) or 6
    local ml = (d.fetch.size ~= nil and d.fetch.size.length) or 1
    local steps = { { kind = "fetch", tool = d.fetch }, { kind = "backoff", distance = len + ml + ADFrontFlow.MASS_EXIT_MARGIN } }
    local wantedMode = sm:getMode()
    log("%s : avant d'atteler « %s », masse conseillée %s kg : prend %s (%s), puis reprend le mode %s", name, ADTrailerHitch.label(trailer),
        tostring(d.advised ~= nil and math.floor(d.advised + 0.5) or "?"), tostring(ADAutonomousManager.frontLabel ~= nil and ADAutonomousManager.frontLabel(d.fetch) or "?"), tostring(d.why), tostring(wantedMode))
    AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 10000, "AD_autonomous_massAutoSwap", tostring(math.floor((d.advised or 0) + 0.5)), ADAutonomousManager.frontLabel ~= nil and ADAutonomousManager.frontLabel(d.fetch) or "?")
    -- l'image suivante : arrêt du mode, puis échange de masse en Autonome ; afterStop relance le mode à la fin
    local function go()
        if sm:isActive() then
            vehicle:stopAutoDrive()
        end
        ADParkButton.rememberMode(vehicle)
        sm:setMode(AutoDrive.MODE_AUTONOMOUS)
        vehicle.ad.fpMassModesRestart = { mode = wantedMode, done = false }
        local ok, started = FarmPilotCall(ADFrontFlow.runQueue, vehicle, steps, nil)
        if not ok or not started then
            log("%s : échange de masse pas lancé (%s) : reprend sans", name, ok and "refusé" or tostring(started))
            vehicle.ad.fpMassModesRestart = { mode = wantedMode, done = true }
            if sm:isActive() then
                vehicle:stopAutoDrive()
            else
                ADParkButton.restoreMode(vehicle)
                ADMassAutoModes.afterStop(vehicle)
            end
        end
    end
    local mission = g_currentMission
    if mission ~= nil and mission.addUpdateable ~= nil and mission.removeUpdateable ~= nil then
        local once = {}
        once.update = function(self, dt)
            mission:removeUpdateable(self)
            local ok, err = FarmPilotCall(go)
            if not ok then
                log("ERREUR échange de masse avant la remorque : %s", tostring(err))
            end
        end
        mission:addUpdateable(once)
    else
        go()
    end
    return true
end

-- true = le départ est pris en charge ici (échange de masse d'abord, le mode repart ensuite)
function ADMassAutoModes.beforeStart(mode, user)
    local vehicle = mode ~= nil and mode.vehicle or nil
    if vehicle == nil or vehicle.ad == nil then
        return false
    end
    if vehicle.ad.fpMassModesSkip then
        vehicle.ad.fpMassModesSkip = nil -- départ relancé après l'échange
        return false
    end
    if user ~= AutoDrive.USER_PLAYER or not ADMassAutoModes.rowOn(vehicle) then
        return false
    end
    local sm = vehicle.ad.stateModule
    if not sm:getFpFrontAuto() or sm:isActive() or ADFrontFlow == nil or ADParkButton == nil then
        return false
    end
    local d = ADMassAuto.decide(vehicle)
    if d == nil then
        return false
    end
    local name = nameOf(vehicle)
    if d.action == "keep" then
        log("%s : masse gardée : %s", name, tostring(d.why))
        return false
    end
    local steps = {}
    if d.drop ~= nil then
        local slot, back = ADMassAuto.dropSlot(vehicle, d)
        steps[#steps + 1] = { kind = "drop", tool = d.drop, side = "front", slot = slot, placeName = d.zone.name, back = back }
    end
    if d.fetch ~= nil then
        local len = (vehicle.size ~= nil and vehicle.size.length) or 6
        local ml = (d.fetch.size ~= nil and d.fetch.size.length) or 1
        steps[#steps + 1] = { kind = "fetch", tool = d.fetch }
        steps[#steps + 1] = { kind = "backoff", distance = len + ml + ADFrontFlow.MASS_EXIT_MARGIN }
    end
    if #steps == 0 then
        return false
    end
    local wantedMode = sm:getMode()
    log("%s : « %s », masse conseillée %s kg (%s)", name, tostring(d.toolLabel), tostring(d.advised ~= nil and math.floor(d.advised + 0.5) or "?"), tostring(d.info)) -- (28/11) le calcul au journal
    log("%s : « %s », masse conseillée %s kg, attelée %s kg : %s (%s), puis départ du mode %s", name, tostring(d.toolLabel),
        tostring(d.advised ~= nil and math.floor(d.advised + 0.5) or "?"), tostring(d.currentKg ~= nil and math.floor(d.currentKg + 0.5) or "?"),
        d.action == "drop" and "masse posée" or "change de masse", tostring(d.why), tostring(wantedMode))
    local key = d.action == "drop" and "AD_autonomous_massAutoDrop" or "AD_autonomous_massAutoSwap"
    local shown = d.action == "drop" and d.drop or d.fetch
    AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 10000, key, tostring(math.floor((d.advised or 0) + 0.5)), ADAutonomousManager.frontLabel ~= nil and ADAutonomousManager.frontLabel(shown) or "?")
    ADParkButton.rememberMode(vehicle) -- mode d'avant rendu à l'arrêt, voir AutonomousParkButton.lua
    sm:setMode(AutoDrive.MODE_AUTONOMOUS)
    vehicle.ad.fpMassModesRestart = { mode = wantedMode, done = false }
    local ok, started = FarmPilotCall(ADFrontFlow.runQueue, vehicle, steps, nil)
    if not ok or not started then
        log("%s : échange de masse pas lancé (%s) : départ sans échange", name, ok and "refusé" or tostring(started))
        vehicle.ad.fpMassModesRestart = nil
        if sm:isActive() then
            vehicle:stopAutoDrive()
        end
        ADParkButton.restoreMode(vehicle)
        return sm:getMode() ~= wantedMode -- mode pas rendu : surtout pas le départ dans un autre mode
    end
    return true
end

-- après l'arrêt d'AutoDrive (crochet dans Specialization.lua, après ADParkButton.afterStop qui rend le mode) :
-- échange fini jusqu'au bout = le mode choisi repart ; arrêté avant (à la main, erreur) = rien
function ADMassAutoModes.afterStop(vehicle)
    local r = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpMassModesRestart or nil
    if r == nil then
        return
    end
    vehicle.ad.fpMassModesRestart = nil
    if not r.done or vehicle.ad.isStoppingWithError then
        log("%s : échange de masse arrêté avant la fin, le mode ne repart pas", nameOf(vehicle))
        return
    end
    local function go()
        local sm = vehicle.ad.stateModule
        if sm:isActive() or sm:getMode() ~= r.mode then
            log("%s : échange de masse fini, mode pas relancé (actif %s, mode %s au lieu de %s)", nameOf(vehicle), tostring(sm:isActive()), tostring(sm:getMode()), tostring(r.mode))
            return
        end
        log("%s : échange de masse fini, départ du mode %s", nameOf(vehicle), tostring(r.mode))
        vehicle.ad.fpMassModesSkip = true
        local ok, err = FarmPilotCall(function()
            sm:getCurrentMode():start(AutoDrive.USER_PLAYER)
        end)
        vehicle.ad.fpMassModesSkip = nil
        if not ok then
            log("ERREUR départ après l'échange de masse : %s", tostring(err))
        end
    end
    local mission = g_currentMission
    if mission ~= nil and mission.addUpdateable ~= nil and mission.removeUpdateable ~= nil then
        local once = {}
        once.update = function(self, dt)
            mission:removeUpdateable(self)
            go()
        end
        mission:addUpdateable(once)
    else
        go()
    end
end

-- (27/11, 1.3.5.0) joueur : « il devrait rester sur le bon mode ». Pendant l'échange de masse (Autonome en interne,
-- ADFrontFlow.runQueue), le HUD montre le mode choisi par le joueur (getHudMode) ; un changement de mode au HUD pendant
-- l'échange devient le mode qui repartira après (avant : le mode changeait sous la tâche de l'Autonome en cours).
local function massPending(sm)
    local v = sm ~= nil and sm.vehicle or nil
    local r = v ~= nil and v.ad ~= nil and v.ad.fpMassModesRestart or nil
    if r ~= nil and r.mode ~= nil and sm.mode == AutoDrive.MODE_AUTONOMOUS then
        return r
    end
    return nil
end

local function retarget(sm, r, newMode)
    if newMode == nil or newMode == AutoDrive.MODE_AUTONOMOUS or newMode == r.mode then
        return
    end
    r.mode = newMode
    local saved = sm.vehicle.ad.fpModeBeforePark
    if saved ~= nil then
        saved.mode = newMode
    end
    log("%s : mode changé pendant l'échange de masse : %s repartira après", nameOf(sm.vehicle), tostring(newMode))
    AutoDrive.Hud.lastUIScale = 0
end

function ADMassAutoModes.installHudMode()
    if ADStateModule == nil or ADMassAutoModes.hudModeInstalled then
        return
    end
    ADMassAutoModes.hudModeInstalled = true
    function ADStateModule:getHudMode()
        local r = massPending(self)
        return r ~= nil and r.mode or self.mode
    end
    local baseSetMode = ADStateModule.setMode
    function ADStateModule:setMode(newMode)
        local r = massPending(self)
        if r ~= nil and self.active and newMode ~= AutoDrive.MODE_AUTONOMOUS then
            retarget(self, r, newMode)
            return
        end
        return baseSetMode(self, newMode)
    end
    local baseStepMode = ADStateModule.stepMode
    if baseStepMode ~= nil then
        function ADStateModule:stepMode(dir)
            local r = massPending(self)
            if r == nil or not self.active then
                return baseStepMode(self, dir)
            end
            self.mode = r.mode
            baseStepMode(self, dir)
            local newMode = self.mode
            self.mode = AutoDrive.MODE_AUTONOMOUS
            retarget(self, r, newMode)
        end
    end
end

function ADMassAutoModes.install()
    if ADMassAutoModes.installed or ADTrailerHitch == nil or ADFrontFlow == nil or ADMassAuto == nil then
        return
    end
    ADMassAutoModes.installed = true
    ADMassAutoModes.installHudMode()

    -- départ des modes avec benne : après la remorque choisie (rien à aller atteler), la masse
    local baseBeforeStart = ADTrailerHitch.beforeStart
    function ADTrailerHitch.beforeStart(mode, user)
        -- (25/11) remorque à atteler au départ : la masse d'abord, calculée avec elle (zone des masses, puis la remorque)
        local vehicle = mode ~= nil and mode.vehicle or nil
        if vehicle ~= nil and vehicle.ad ~= nil and not vehicle.ad.fpMassModesSkip and user == AutoDrive.USER_PLAYER then
            local okT, trailer = FarmPilotCall(ADTrailerHitch.trailerToFetch, vehicle)
            if okT and trailer ~= nil and ADAutonomousManager.frontObject(vehicle) == nil then
                vehicle.ad.fpMassPlannedTrailer = trailer
                local okM, handledM = FarmPilotCall(ADMassAutoModes.beforeStart, mode, user)
                vehicle.ad.fpMassPlannedTrailer = nil
                if not okM then
                    log("ERREUR départ (masse avant la remorque) : %s", tostring(handledM))
                elseif handledM == true then
                    return true
                end
            end
        end
        if baseBeforeStart(mode, user) then
            return true
        end
        local ok, handled = FarmPilotCall(ADMassAutoModes.beforeStart, mode, user)
        if not ok then
            log("ERREUR départ : %s", tostring(handled))
            return false
        end
        return handled == true
    end

    -- dernière étape de l'échange faite : le mode pourra repartir
    local baseNextStep = ADFrontFlow.nextStep
    function ADFrontFlow.nextStep(mode)
        local vehicle = mode ~= nil and mode.vehicle or nil
        local r = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpMassModesRestart or nil
        if r ~= nil and (mode.fpQueue == nil or #mode.fpQueue == 0) then
            r.done = true
        end
        return baseNextStep(mode)
    end
end

ADMassAutoModes.install()
