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

-- [FP-DEBUT benne-laisse-finir]
-- ============================================================================================================
-- 1. Arracheuse en manœuvre : du bout de son rang jusqu'à ce qu'elle soit de nouveau dans un rang, sans trou.
--    Vu le 24/12 (1.8.0.0, 12:15:47) : demi-tour recalculé devant la benne ; entre deux morceaux, puis pendant son recul de
--    dégagement et son chemin vers le rang, elle n'était plus « en demi-tour » : la benne partait vers elle.
-- 2. Fin du champ : le reste des rangs tient dans la trémie : aucune benne avant la fin, elle est vidée une fois le champ
--    fini. Vu à 12:12:33 : benne appelée à 67 % alors que les derniers bouts de rang ajoutaient quelques %.
-- 3. Champ fini, trémie sous le seuil d'appel : la benne est appelée quand même (sinon personne ne venait).
-- Arracheuse seulement. Trémie pleine ou vidage au bout du rang : la machine attend une benne, appel comme avant.
-- ============================================================================================================
S.LAST_LOAD_FULL = 0.95 -- part de la trémie remplie à la fin du champ, au plus, pour la laisser finir
S.LAST_LOAD_KEEP = 0.99 -- déjà décidé : gardé jusque-là
S.LAST_LOAD_CHECK = 1000 -- ms entre deux calculs
-- Débit mesuré pour cette seule règle, sur une vraie longueur de rang : h.fhRate (15 à 20 m) tombe presque à zéro après
-- chaque demi-tour, le temps que la récolte traverse la machine ; la benne était appelée puis renvoyée à chaque rang.
S.LAST_LOAD_MEASURE = 100 -- m de rang récoltés au moins avant de croire la mesure
S.LAST_LOAD_MEMORY = 300 -- m : la mesure porte sur les derniers
S.LAST_LOAD_JUMP = 30 -- m d'un coup : le plan a sauté, pas compté
S.LAST_LOAD_EMPTIED = 0.01 -- trémie descendue de ça : elle se vide, la mesure repart de zéro
S.LAST_LOAD_WORST = 0.0015 -- pas encore mesuré : part de trémie par m comptée (au plus fort relevé 0,00093) : seul un reste court peut tenir
S.LAST_LOAD_BACK = 0.85 -- benne déjà nécessaire : renvoyée seulement si tout tient jusque-là

local MANOEUVRE = {manoeuvre = true, recul = true, liaison = true}
local MANOEUVRE_SUITE = {obstacle = true, obstacle_demi_tour = true, calcul = true, chemin = true, approche = true, alignement = true, outil = true}

if FieldWorkTask ~= nil and FieldWorkTask.setState ~= nil then
    local baseSetState = FieldWorkTask.setState
    function FieldWorkTask:setState(state)
        if MANOEUVRE[state] then
            self.fpManoeuvre = true
        elseif not MANOEUVRE_SUITE[state] then
            self.fpManoeuvre = nil
        end
        return baseSetState(self, state)
    end
end

local function isRootTask(t)
    return t ~= nil and FieldWorkTaskHarvest ~= nil and FieldWorkTaskHarvest.isRootTask ~= nil and FieldWorkTaskHarvest.isRootTask(t) == true
end

local baseRootTurn = S.rootTurn
function S.rootTurn(vehicle)
    if baseRootTurn(vehicle) then
        return true
    end
    local t = S.taskOf(vehicle)
    return t ~= nil and t.fpManoeuvre == true and not t.harvest.waiting and isRootTask(t)
end

-- m de rang encore à récolter jusqu'à la fin du plan
local function rowsLeft(t)
    local sum = 0
    for k = math.max(1, (t.idx or 1) - 1), #t.wps - 1 do
        if t.an.down[k] then
            sum = sum + MathUtil.vector2Length(t.wps[k + 1].x - t.wps[k].x, t.wps[k + 1].z - t.wps[k].z)
        end
    end
    return sum
end

-- part de trémie déjà récoltée : dans la trémie, plus ce qui traverse encore la machine (retard de remplissage du jeu)
local function cropIn(t, h)
    local c = t.io ~= nil and t.io.harvester ~= nil and t.io:harvester() or nil
    local spec = c ~= nil and c.spec_combine or nil
    if spec == nil or (spec.loadingDelay or 0) <= 0 or spec.loadingDelaySlots == nil or c.getFillUnitCapacity == nil then
        return h.fill
    end
    local inside, capacity = 0, c:getFillUnitCapacity(spec.fillUnitIndex) or 0
    for _, slot in pairs(spec.loadingDelaySlots) do
        if slot.valid then
            inside = inside + (slot.fillLevelDelta or 0)
        end
    end
    return capacity > 0 and math.min(1, h.fill + inside / capacity) or h.fill
end

-- mesure : récolté / m de rang (rowsLeft) depuis le dernier vidage ; dernière bonne valeur gardée (h.fpRowRate, h.fpRowLen).
-- Début de rang : tant que la trémie ne monte pas, les m sont mis de côté (late), comptés au demi-tour suivant, quand la
-- machine finit de se vider dans la trémie
local function learnRowRate(t, h)
    if h.fill == nil or t.wps == nil or t.an == nil or t.an.down == nil or not isRootTask(t) then
        return
    end
    local now = g_time or 0
    if h.fpRowAt ~= nil and now - h.fpRowAt < S.LAST_LOAD_CHECK then
        return
    end
    h.fpRowAt = now
    local fill, left, m = cropIn(t, h), rowsLeft(t), h.fpRow
    if m == nil or fill < m.top - S.LAST_LOAD_EMPTIED then
        h.fpRow = {top = fill, fill = fill, left = left, points = #t.wps, len = 0, gain = 0, late = 0}
        if m ~= nil then
            h.fpNeedBin, h.fpNeedTold = nil, nil -- vidée : la benne n'est plus nécessaire
        end
        return
    end
    local step, gain = m.left - left, fill - m.fill
    if step >= 0 and step <= S.LAST_LOAD_JUMP and gain >= 0 and m.points == #t.wps and not t.io:isDischarging() then
        m.gain = m.gain + gain
        if t.toolCmd ~= "down" or t:inManeuver() then
            m.len, m.late, m.flow = m.len + m.late + step, 0, false
        elseif m.flow or gain > 0 then
            m.len, m.flow = m.len + step, true
            if m.len > S.LAST_LOAD_MEMORY then
                m.len, m.gain = S.LAST_LOAD_MEMORY, m.gain * S.LAST_LOAD_MEMORY / m.len
            end
            if m.len >= S.LAST_LOAD_MEASURE then
                h.fpRowRate, h.fpRowLen = m.gain / m.len, m.len
            end
        else
            m.late = m.late + step
        end
    end
    m.top, m.fill, m.left, m.points = math.max(m.top, fill), fill, left, #t.wps
end

if FieldWorkTaskHarvest ~= nil and FieldWorkTaskHarvest.learnRate ~= nil then
    local baseLearnRate = FieldWorkTaskHarvest.learnRate
    function FieldWorkTaskHarvest.learnRate(task, h)
        baseLearnRate(task, h)
        learnRowRate(task, h)
    end
end

-- benne demandée (seuil atteint, machine arrêtée) : elle reste nécessaire jusqu'au vidage
local function needBin(vehicle)
    local t = S.taskOf(vehicle)
    if t ~= nil and t.harvest ~= nil and isRootTask(t) then
        t.harvest.fpNeedBin = true
    end
end

-- vrai : tout ce qui reste du champ tient dans la trémie, la machine finit sans benne
function S.lastLoad(vehicle)
    local t = S.taskOf(vehicle)
    local h = t ~= nil and t.harvest or nil
    if h == nil or h.waiting or h.fill == nil or (h.fpRow == nil and (h.fhRate or 0) <= 0) or t.wps == nil or t.an == nil or t.an.down == nil or not isRootTask(t)
        or (ADUnloadCall ~= nil and (ADUnloadCall.isRequested(vehicle) or ADUnloadCall.isManual(vehicle))) then
        return false
    end
    local now = g_time or 0
    if h.fpLastLoadAt == nil or now - h.fpLastLoadAt >= S.LAST_LOAD_CHECK then
        h.fpLastLoadAt = now
        local left = rowsLeft(t)
        local rate = h.fpRowRate or math.max(h.fhRate or 0, S.LAST_LOAD_WORST)
        local need = cropIn(t, h) - h.fill + rate * left * (FieldWorkTaskHarvest.ROW_MARGIN or 1)
        local fits = h.fill + need <= (h.fpLastLoad and S.LAST_LOAD_KEEP or h.fpNeedBin and S.LAST_LOAD_BACK or S.LAST_LOAD_FULL)
        local changed = fits ~= (h.fpLastLoad == true)
        local told = not fits and not changed and h.fpNeedBin and h.fpRowRate ~= nil and not h.fpNeedTold -- une fois par vidage
        if changed or told then
            h.fpLastLoad = fits
            h.fpNeedBin, h.fpNeedTold = not fits, not fits
            print(string.format("[AD-Suivi] %s: tremie %.0f %%, encore %.0f m de rang jusqu'a la fin du champ (environ %.0f %%) : %s (%s %.1f %% par 100 m%s)", tostring(vehicle:getName()),
                h.fill * 100, left, need * 100, fits and "tout tient, elle finit sans benne, videe apres" or changed and "ne tient plus, benne appelee comme d'habitude"
                or "ne tient pas, benne gardee jusqu'au vidage", h.fpRowRate ~= nil and "mesure" or "pas encore mesure, compte", rate * 10000,
                h.fpRowRate ~= nil and string.format(" sur %.0f m", h.fpRowLen) or ""))
        end
    end
    return h.fpLastLoad == true
end

if ADHarvestManager ~= nil and ADHarvestManager.isHarvesterActive ~= nil and ADHarvestManager.doesHarvesterNeedUnloading ~= nil then
    local baseActiveLast = ADHarvestManager.isHarvesterActive
    function ADHarvestManager.isHarvesterActive(harvester)
        if S.lastLoad(harvester) then
            return false
        end
        local active = baseActiveLast(harvester)
        if active then
            needBin(harvester)
        end
        return active
    end
    local baseNeedLast = ADHarvestManager.doesHarvesterNeedUnloading
    function ADHarvestManager.doesHarvesterNeedUnloading(harvester, ignorePipe)
        if S.lastLoad(harvester) then
            return false
        end
        local need = baseNeedLast(harvester, ignorePipe)
        if need then
            needBin(harvester)
        end
        if not need and harvester.ad.combineEmptyFirst ~= nil and ADRootHarvester ~= nil and ADRootHarvester.isRoot(harvester)
            and AutoDrive.isPipeOut(harvester) and harvester.ad.noMovementTimer.elapsedTime > 5000 then
            if harvester.ad.fpEndCallLogged ~= harvester.ad.combineEmptyFirst then
                harvester.ad.fpEndCallLogged = harvester.ad.combineEmptyFirst
                print(string.format("[AD-Suivi] %s: champ fini, tremie sous le seuil d'appel : benne appelee quand meme pour la vider", tostring(harvester:getName())))
            end
            return true
        end
        return need
    end
end
-- [FP-FIN benne-laisse-finir]

return S
