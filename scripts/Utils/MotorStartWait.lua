-- ============================================================================================================
-- FarmPilot : MotorStartWait.lua
-- Démarrage du moteur au lancement de FarmPilot.
--
-- (15/11) FarmPilot lancé moteur éteint : le tracteur partait tout de suite, pendant que le moteur démarrait.
-- Règle :
-- - Lancement (AutoDrive:startAutoDrive : bouton Marche/Arrêt, partie rechargée, relance par un mode) avec le moteur
--   éteint : le moteur est démarré et le tracteur reste arrêté DURATION ms, le temps que le moteur démarre. Le titre
--   de la fenêtre FarmPilot affiche « Démarre (5 s) », avec le temps qui décompte (4 s, 3 s...).
-- - Moteur déjà en marche : départ tout de suite, comme avant.
-- - Pendant l'attente, rien d'autre ne part : pas de mise à jour des tâches (comme le repli des outils,
--   AutoDriveFoldGuard.lua), donc pas de calcul de trajet ni de contrôle « bloqué » qui compterait ces 5 s.
-- - FarmPilot arrêté pendant l'attente : l'attente est oubliée.
-- - (27/12) Le moteur ne tourne toujours pas après DURATION (démarreur en panne, réservoir vide...) : FarmPilot ne
--   prend pas la conduite, il s'arrête et prévient le joueur que la machine est en panne. Même chose pour un moteur
--   qui ne redémarre pas en route (vu par MotorDriveGuard.lua).
--
-- Branché par une ligne dans Specialization.lua : AutoDrive:startAutoDrive (arm) et AutoDrive:onUpdate (stopIfFailed
-- au début, update juste après ADFoldGuard.update).
-- ============================================================================================================

ADMotorStartWait = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADMotorStartWait.DURATION = 5000   -- ms d'attente au lancement, moteur éteint
ADMotorStartWait.TEXT = "$l10n_AD_task_fpMotorStart;"
ADMotorStartWait.NOTICE_MS = 15000 -- ms d'affichage du message « en panne »

local function nameOf(vehicle)
    if vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil and vehicle.ad.stateModule.getName ~= nil then
        return tostring(vehicle.ad.stateModule:getName())
    end
    return "?"
end

-- vrai : le véhicule a un moteur et il ne tourne pas (éteint, ou en train de démarrer)
local function motorOff(vehicle)
    return vehicle.startMotor ~= nil and vehicle.getIsMotorStarted ~= nil and not vehicle:getIsMotorStarted()
end

ADMotorStartWait.motorOff = motorOff -- MotorDriveGuard.lua

-- vrai : le démarreur a pris, le moteur tournera dans un instant
function ADMotorStartWait.isStarting(vehicle)
    return MotorState ~= nil and vehicle.getMotorState ~= nil and vehicle:getMotorState() == MotorState.STARTING
end

local function startMotor(vehicle)
    if motorOff(vehicle) and (vehicle.getCanMotorRun == nil or vehicle:getCanMotorRun()) then
        vehicle:startMotor()
    end
end
ADMotorStartWait.startMotor = startMotor -- MotorDriveGuard.lua

-- texte du titre : « Démarre (5 s) » ; secondes restantes arrondies au-dessus
function ADMotorStartWait.text(leftMs)
    return ADMotorStartWait.TEXT .. string.format(" (%d s)", math.max(0, math.ceil(leftMs / 1000)))
end

-- ------------------------------------------------------------------------------------------------------------
-- Lancement : appelé par AutoDrive:startAutoDrive, juste après la mise en marche
-- ------------------------------------------------------------------------------------------------------------
function ADMotorStartWait.arm(vehicle)
    local ad = vehicle ~= nil and vehicle.ad or nil
    if ad == nil then
        return
    end
    ad.fpMotorWait = nil
    ad.fpMotorFail = nil
    if not motorOff(vehicle) then
        return
    end
    local now = g_time or 0
    ad.fpMotorWait = { untilTime = now + ADMotorStartWait.DURATION, shown = nil }
    startMotor(vehicle)
    print(string.format("[FarmPilot] %s : lancé moteur éteint, démarrage du moteur, départ dans %d s", nameOf(vehicle), ADMotorStartWait.DURATION / 1000))
end

-- ------------------------------------------------------------------------------------------------------------
-- Le moteur ne démarre pas : FarmPilot s'arrête et prévient le joueur. Appelé au début de AutoDrive:onUpdate, avant
-- les tâches : arrêter FarmPilot au milieu d'une tâche la ferait continuer sur des données effacées.
-- ------------------------------------------------------------------------------------------------------------
function ADMotorStartWait.stopIfFailed(vehicle)
    if ADMotorDriveGuard ~= nil then
        ADMotorDriveGuard.release(vehicle) -- attente en route finie
    end
    local ad = vehicle.ad
    local where = ad ~= nil and ad.fpMotorFail or nil
    if where == nil then
        return
    end
    ad.fpMotorFail = nil
    if not vehicle.isServer or ad.stateModule == nil or not ad.stateModule:isActive() or not motorOff(vehicle) then
        return
    end
    ad.fpMotorWait = nil
    local name = nameOf(vehicle)
    -- raison donnée par le jeu (réservoir vide, embrayage), sinon c'est une panne
    local reason = vehicle.getMotorNotAllowedWarning ~= nil and vehicle:getMotorNotAllowedWarning() or nil
    print(string.format("[FarmPilot] %s : le moteur ne démarre pas (%s, %s), FarmPilot s'arrête", name, where, tostring(reason or "panne")))
    if reason ~= nil then
        AutoDriveMessageEvent.sendMessageOrNotification(vehicle, ADMessagesManager.messageTypes.ERROR,
            "%s : $l10n_AD_fpMotorNoStart; (%s)", ADMotorStartWait.NOTICE_MS, name, tostring(reason))
    else
        AutoDriveMessageEvent.sendMessageOrNotification(vehicle, ADMessagesManager.messageTypes.ERROR,
            "%s $l10n_AD_fpMotorBroken;", ADMotorStartWait.NOTICE_MS, name)
    end
    ad.isStoppingWithError = true
    vehicle:stopAutoDrive()
end

-- ------------------------------------------------------------------------------------------------------------
-- Attente : rend allowTaskUpdate, shouldStopVehicle (inchangés quand rien n'attend)
-- ------------------------------------------------------------------------------------------------------------
function ADMotorStartWait.update(vehicle, dt, allowTaskUpdate, shouldStopVehicle)
    local ad = vehicle ~= nil and vehicle.ad or nil
    local w = ad ~= nil and ad.fpMotorWait or nil
    if w == nil then
        return allowTaskUpdate, shouldStopVehicle
    end
    if ad.stateModule == nil or not ad.stateModule:isActive() then
        ad.fpMotorWait = nil
        return allowTaskUpdate, shouldStopVehicle
    end
    local left = w.untilTime - (g_time or 0)
    if left <= 0 then
        if motorOff(vehicle) then
            if not ADMotorStartWait.isStarting(vehicle) then
                ad.fpMotorFail = "au départ" -- arrêt à l'image suivante, voir stopIfFailed
            end
            return false, true
        end
        ad.fpMotorWait = nil
        -- le titre revient au texte de la tâche à la mise à jour suivante
        if ad.taskModule ~= nil then
            ad.taskModule.lastTaskInfo = nil
        end
        print(string.format("[FarmPilot] %s : moteur démarré, départ", nameOf(vehicle)))
        return allowTaskUpdate, shouldStopVehicle
    end
    startMotor(vehicle)
    local text = ADMotorStartWait.text(left)
    if w.shown ~= text then
        w.shown = text
        ad.stateModule:setCurrentTaskInfo(text)
    end
    return false, true
end

-- en attente de démarrage (pour les autres scripts) ; FarmPilot arrêté : plus d'attente (oubliée au lancement suivant)
function ADMotorStartWait.isWaiting(vehicle)
    local ad = vehicle ~= nil and vehicle.ad or nil
    return ad ~= nil and ad.fpMotorWait ~= nil and ad.stateModule ~= nil and ad.stateModule:isActive() and (g_time or 0) < ad.fpMotorWait.untilTime
end
