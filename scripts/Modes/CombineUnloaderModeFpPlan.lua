-- ============================================================================================================
-- FarmPilot : CombineUnloaderModeFpPlan.lua
-- Adaptateur des bennes : ce que les bennes lisent d'une MOISSONNEUSE (ou récolteuse à trémie) quand c'est notre
-- plan (FieldWorkTask, mode Autonome) qui la conduit, avec les MÊMES signaux que sous Courseplay. Jamais
-- l'ensileuse (étape à part). 17/11/2026
--
-- Ce que les bennes lisent aujourd'hui (Courseplay) et ce qu'elles reçoivent ici :
-- - « en virage » : AutoDrive:getIsCPTurning (FollowCombineTask, FollowCombineTaskTurn, HandleHarvesterTurnTask,
--   BandTurnModule, AutoDrive.combineIsTurning) -> manœuvre, recul ou liaison du plan (FieldWorkTaskHarvest.isTurning) ;
-- - « arrête-toi » : AutoDrive:holdCPCombine (EmptyHarvesterTask, FollowCombineTask, BandTurnModule) -> machine
--   arrêtée 200 ms par appel (FieldWorkTaskHarvest.hold) ;
-- - « attend une benne » : AutoDrive:getIsCPWaitingForUnload -> trémie pleine, arrêtée au point ;
-- - « poche » : AutoDrive:getIsCPCombineInPocket -> (18/11) machine arrêtée dans sa poche ou à la place de son
--   recul de côté (FieldWorkTaskPocket.lua) : la benne, entrée par l'arrière dans la trace récoltée, recule tout droit
--   après la vidange (EmptyHarvesterTask), comme avec Courseplay ; jamais en dehors ;
-- - (18/11) pas de vidage en roulant là où la goulotte ne donne pas sur du récolté (1er tour, goulotte côté
--   culture) : ADHarvestManager.isHarvesterActive -> faux (aucune benne appelée pour vider en roulant) ; la benne
--   n'est appelée qu'à la machine arrêtée dans sa poche (goulotte sortie, « attend une benne ») ;
-- - « conducteur au travail » : ADHarvestManager.isCombineDriverWorking (fin de chantier, rappel des bennes au champ
--   suivant, AutonomousHarvesterUnloaders.lua) -> plan en cours (FarmPilot actif ne compte plus comme « sur la
--   route » pendant notre travail) ;
-- - plein, appel de benne, côté de la goulotte, goulotte sortie : rien à adapter, les bennes les lisent sur la
--   machine elle-même (trémie, isPipeOut, getPipeSide, getIsAIActive = vrai sous FarmPilot) ; la goulotte et
--   l'arrêt trémie pleine sont pilotés par FieldWorkTaskHarvest.lua ;
-- - fin de champ : AutoDrive.onCpFinished, comme Courseplay (AutonomousFieldWork.lua : finishField).
-- Réglage « Source du parcours » = Courseplay : notre plan ne conduit jamais, chaque fonction rend exactement
-- l'ancienne réponse (aucune tâche de récolte trouvée).
--
-- Branché par : enveloppes posées au chargement de ce fichier sur AutoDrive:getIsCPTurning, :holdCPCombine,
-- :getIsCPWaitingForUnload, :getIsCPCombineInPocket (ExternalInterface.lua) et ADHarvestManager.isCombineDriverWorking
-- (HarvestManagerCombineJob.lua), (18/11) ADHarvestManager.isHarvesterActive (HarvestManager.lua). Chargé par
-- register.lua après AutonomousFieldWorkHarvest.lua.
-- ============================================================================================================

ADFpHarvestSignals = {}
local S = ADFpHarvestSignals

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- tâche de récolte de notre plan qui conduit cette machine (ou le tracteur de la récolteuse), sinon nil
function S.taskOf(vehicle)
    if vehicle == nil or FieldWorkTaskHarvest == nil then
        return nil
    end
    local root = vehicle
    if vehicle.getRootVehicle ~= nil then
        local ok, r = pcall(vehicle.getRootVehicle, vehicle)
        if ok and r ~= nil then
            root = r
        end
    end
    local ad = root.ad
    if ad == nil or ad.stateModule == nil or ad.modes == nil or AutoDrive == nil or AutoDrive.MODE_AUTONOMOUS == nil then
        return nil
    end
    if not ad.stateModule:isActive() then
        return nil
    end
    local mode = ad.modes[AutoDrive.MODE_AUTONOMOUS]
    local ctx = mode ~= nil and mode.fieldWorkStage == "work" and mode.fieldWorkCtx or nil
    local task = ctx ~= nil and ctx.task or nil
    if task == nil or task.harvest == nil or task.aborted then
        return nil
    end
    return task
end

function S.isWorking(vehicle)
    local t = S.taskOf(vehicle)
    return t ~= nil and FieldWorkTaskHarvest.isWorking(t)
end

function S.isTurning(vehicle)
    local t = S.taskOf(vehicle)
    return t ~= nil and FieldWorkTaskHarvest.isTurning(t)
end

function S.isWaitingFull(vehicle)
    local t = S.taskOf(vehicle)
    return t ~= nil and FieldWorkTaskHarvest.isWaitingFull(t)
end

-- (18/11) poche / place du recul : la benne vide puis recule
function S.isInPocket(vehicle)
    local t = S.taskOf(vehicle)
    return t ~= nil and FieldWorkTaskHarvest.isInPocket ~= nil and FieldWorkTaskHarvest.isInPocket(t)
end

-- (18/11) vidage en roulant permis (goulotte au-dessus du récolté) ; true pour une machine qui n'est pas à nous
function S.rollingAllowed(vehicle)
    local t = S.taskOf(vehicle)
    if t == nil or FieldWorkTaskHarvest.rollingAllowed == nil then
        return true
    end
    return FieldWorkTaskHarvest.rollingAllowed(t)
end

function S.hold(vehicle, ms)
    local t = S.taskOf(vehicle)
    if t ~= nil then
        FieldWorkTaskHarvest.hold(t, ms or 200)
        return true
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if AutoDrive ~= nil then
    local baseTurning = AutoDrive.getIsCPTurning
    if baseTurning ~= nil then
        function AutoDrive:getIsCPTurning(vehicle)
            if S.taskOf(vehicle) ~= nil then
                return S.isTurning(vehicle)
            end
            return baseTurning(self, vehicle)
        end
    end

    local baseHold = AutoDrive.holdCPCombine
    if baseHold ~= nil then
        function AutoDrive:holdCPCombine(vehicle)
            if S.hold(vehicle, 200) then
                return
            end
            return baseHold(self, vehicle)
        end
    end

    local baseWaiting = AutoDrive.getIsCPWaitingForUnload
    if baseWaiting ~= nil then
        function AutoDrive:getIsCPWaitingForUnload(vehicle)
            if S.taskOf(vehicle) ~= nil then
                return S.isWaitingFull(vehicle)
            end
            return baseWaiting(self, vehicle)
        end
    end

    local basePocket = AutoDrive.getIsCPCombineInPocket
    if basePocket ~= nil then
        function AutoDrive:getIsCPCombineInPocket(vehicle)
            if S.taskOf(vehicle) ~= nil then
                return S.isInPocket(vehicle)
            end
            return basePocket(self, vehicle)
        end
    end
end

-- (18/11) pas de benne appelée pour vider en roulant là où la goulotte ne donne pas sur du récolté
if ADHarvestManager ~= nil and ADHarvestManager.isHarvesterActive ~= nil then
    local baseActive = ADHarvestManager.isHarvesterActive
    function ADHarvestManager.isHarvesterActive(harvester)
        if harvester ~= nil and not S.rollingAllowed(harvester) then
            return false
        end
        return baseActive(harvester)
    end
end

if ADHarvestManager ~= nil and ADHarvestManager.isCombineDriverWorking ~= nil then
    local baseWorking = ADHarvestManager.isCombineDriverWorking
    function ADHarvestManager.isCombineDriverWorking(vehicle)
        if S.isWorking(vehicle) then
            return true
        end
        return baseWorking(vehicle)
    end
end

-- [FP-DEBUT Epinard-benne 1.4.3.7]
-- (29/11 : « le tracteur est appelé alors qu'elle n'est pas pleine, donc il suit et ça foire ») récolteuse à
-- épinards (vidée seulement à l'arrêt, FieldWorkTaskHarvest.stopUnloadOnly) : benne appelée seulement quand elle
-- attend à l'arrêt (pleine, ou arrêt anticipé en bout de rang) ; jamais de poursuite pendant la récolte
if ADHarvestManager ~= nil and ADHarvestManager.isHarvesterActive ~= nil then
    local baseActiveSpinach = ADHarvestManager.isHarvesterActive
    function ADHarvestManager.isHarvesterActive(harvester)
        local t = harvester ~= nil and S.taskOf(harvester) or nil
        if t ~= nil and FieldWorkTaskHarvest.stopUnloadOnly ~= nil and FieldWorkTaskHarvest.stopUnloadOnly(t) then
            return FieldWorkTaskHarvest.isWaitingFull(t)
        end
        return baseActiveSpinach(harvester)
    end
end
-- [FP-FIN Epinard-benne 1.4.3.7]

-- [FP-DEBUT bennes-apres-entree] (06/12) aucune benne appelée avant la fin des passes d'entrée (toutes les machines de
-- récolte de notre plan, jamais l'ensileuse) ; trémie pleine à l'arrêt : appel quand même
function S.entryPending(vehicle)
    if vehicle == nil or (vehicle.ad ~= nil and vehicle.ad.isChopper) or FieldWorkTaskHarvest == nil
        or FieldWorkTaskHarvest.entryPending == nil then
        return false
    end
    local t = S.taskOf(vehicle)
    if t == nil then
        return false
    end
    local pending = FieldWorkTaskHarvest.entryPending(t) == true
    if pending and not t.fpEntryCallLogged then
        t.fpEntryCallLogged = true
        if FPPlan ~= nil and FPPlan.log ~= nil then
            FPPlan.log("%s : passes d'entrée en cours (jusqu'au point %d) : aucune benne appelée avant leur fin",
                tostring(vehicle.getName ~= nil and vehicle:getName() or "?"), tonumber(t.fpEntryEnd) or 0)
        end
    elseif not pending and t.fpEntryCallLogged == true and t.fpEntryEnd ~= nil and (t.idx or 1) >= t.fpEntryEnd then
        t.fpEntryCallLogged = false
        if FPPlan ~= nil and FPPlan.log ~= nil then
            FPPlan.log("%s : passes d'entrée finies : les bennes peuvent être appelées",
                tostring(vehicle.getName ~= nil and vehicle:getName() or "?"))
        end
    end
    return pending
end

if ADHarvestManager ~= nil and ADHarvestManager.isHarvesterActive ~= nil then
    local baseActiveEntry = ADHarvestManager.isHarvesterActive
    function ADHarvestManager.isHarvesterActive(harvester)
        if S.entryPending(harvester) then
            return false
        end
        return baseActiveEntry(harvester)
    end
end

-- [FP-DEBUT benne-attend-arracheuse-alignee] arracheuse en demi-tour de bout de ligne, pas encore droite et avancée
-- dans son rang : aucune benne appelée ni envoyée vers elle (la benne déjà en route attend, CatchCombinePipeTask)
function S.rootTurn(vehicle)
    if vehicle == nil or FieldWorkTaskHarvest == nil or FieldWorkTaskHarvest.rootTurnPending == nil then
        return false
    end
    local t = S.taskOf(vehicle)
    return t ~= nil and FieldWorkTaskHarvest.rootTurnPending(t) == true
end
-- [FP-FIN benne-attend-arracheuse-alignee]

if ADHarvestManager ~= nil and ADHarvestManager.doesHarvesterNeedUnloading ~= nil then
    local baseNeedEntry = ADHarvestManager.doesHarvesterNeedUnloading
    function ADHarvestManager.doesHarvesterNeedUnloading(harvester, ignorePipe)
        if S.entryPending(harvester) or S.rootTurn(harvester) then -- [FP benne-attend-arracheuse-alignee]
            return false
        end
        return baseNeedEntry(harvester, ignorePipe)
    end
end
-- [FP-FIN bennes-apres-entree]

return S
