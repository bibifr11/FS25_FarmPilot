-- ============================================================================================================
-- FarmPilot : MotorDriveGuard.lua
-- Jamais de conduite moteur éteint.
--
-- (27/12) Une moissonneuse au démarreur en panne roulait moteur éteint : la conduite demandait le démarrage puis
-- avançait sans regarder s'il avait eu lieu.
-- Règle : FarmPilot conduit et le moteur ne tourne pas : le véhicule est tenu à l'arrêt et le moteur démarré. Un
-- démarrage normal (1 à 2 s) finit ici. Toujours éteint après ADMotorStartWait.DURATION : FarmPilot s'arrête et
-- prévient le joueur à l'image suivante (ADMotorStartWait.stopIfFailed).
--
-- Branché par : enveloppe de AutoDrive.driveInDirection, par où passe toute la conduite de FarmPilot. Chargé après
-- StrictCropModule.lua (registerPlan.lua).
-- ============================================================================================================

ADMotorDriveGuard = {}

ADMotorDriveGuard.MIN_SPEED = 0.05 -- km/h demandés : en dessous, c'est un arrêt (SpecialDrivingModule freine à 0,01)
ADMotorDriveGuard.GAP = 1000       -- ms sans demande de conduite : le compte repart à zéro

-- vrai : moteur éteint, le véhicule est tenu à l'arrêt
function ADMotorDriveGuard.hold(vehicle, dt)
    local ad = vehicle.ad
    if ad == nil or ad.stateModule == nil or not ad.stateModule:isActive() or ad.specialDrivingModule == nil then
        return false
    end
    if not ADMotorStartWait.motorOff(vehicle) then
        return false
    end
    local now = g_time or 0
    local off = ad.fpMotorOff
    if off == nil then
        off = { since = now }
        ad.fpMotorOff = off
    end
    off.last = now
    -- lu avant l'essai : un démarreur qui lance puis retombe à chaque fois compte comme un moteur qui ne démarre pas
    local starting = ADMotorStartWait.isStarting(vehicle)
    ADMotorStartWait.startMotor(vehicle)
    local left = ADMotorStartWait.DURATION - (now - off.since)
    -- la fenêtre dit que l'engin attend son moteur : « Démarre (5 s) », comme au départ
    local text = ADMotorStartWait.text(left)
    if off.shown ~= text then
        off.shown = text
        ad.stateModule:setCurrentTaskInfo(text)
    end
    if left <= 0 and not starting then
        -- fpMotorOff est effacé par release, qui rend aussi le titre à la tâche
        ad.fpMotorFail = "en route"
    end
    local driving = ad.specialDrivingModule
    local keep = driving.motorShouldNotBeStopped
    driving.motorShouldNotBeStopped = true
    driving:stopAndHoldVehicle(dt)
    driving.motorShouldNotBeStopped = keep
    driving.motorShouldBeStopped = false
    return true
end

-- attente finie (moteur en marche, ou plus de demande de conduite) : le compte repart à zéro et le titre revient au
-- texte de la tâche. Appelé à chaque image par ADMotorStartWait.stopIfFailed.
function ADMotorDriveGuard.release(vehicle)
    local ad = vehicle.ad
    local off = ad ~= nil and ad.fpMotorOff or nil
    if off == nil then
        return
    end
    local now = g_time or 0
    if ADMotorStartWait.motorOff(vehicle) and now >= off.last and now - off.last <= ADMotorDriveGuard.GAP then
        return
    end
    ad.fpMotorOff = nil
    if ad.taskModule ~= nil then
        ad.taskModule.lastTaskInfo = nil
    end
end

local baseDriveIn = AutoDrive.driveInDirection
function AutoDrive.driveInDirection(vehicle, dt, steeringLimit, acceleration, slowAcceleration, slowAngle, allowed, forward, lx, lz, maxSpeed, slowFactor)
    if allowed and maxSpeed ~= nil and maxSpeed > ADMotorDriveGuard.MIN_SPEED and ADMotorDriveGuard.hold(vehicle, dt) then
        return
    end
    return baseDriveIn(vehicle, dt, steeringLimit, acceleration, slowAcceleration, slowAngle, allowed, forward, lx, lz, maxSpeed, slowFactor)
end
