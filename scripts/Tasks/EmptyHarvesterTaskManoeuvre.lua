-- ============================================================================================================
-- FarmPilot : EmptyHarvesterTaskManoeuvre.lua
-- [FP-DEBUT benne-attend-manoeuvre]
-- Arracheuse conduite par notre plan, en manœuvre (demi-tour, angle, recul, retour vers sa ligne au départ) : aucune
-- benne ne vient sous la goulotte et aucune ne lui demande de s'arrêter.
-- Vu le 25/12 à 19:34:33 (1.8.1.7) : benne appelée machine arrêtée, au départ du travail ; la machine recule pour
-- reprendre sa ligne ; la benne lui demande de l'attendre (19:35:02) et la vide en pleine manœuvre, 94 s d'arrêt.
-- 1. Benne en calcul ou en route vers la machine arrêtée (EmptyHarvesterTask) : dès que la machine manœuvre, elle passe à
--    la marche vers une machine qui roule (CatchCombinePipeTask), qui sait attendre : place prise d'avance pour le rang où
--    la goulotte revient sur le récolté, dans le sens de ce rang ; recul si elle gêne ; sinon attente sur place. Trajet
--    calculé quand la machine est droite dans son rang.
-- 2. Départ du travail : la machine est en manœuvre jusqu'à son premier rang (avant : seulement une fois en mouvement).
-- Machine qui attend une benne (pleine, vidage au bout du rang, poche) : elle n'est pas en manœuvre, rien ne change.
-- Benne déjà sous le bras (vidage commencé) : elle finit.
-- Branché par : enveloppes de FieldWorkTask:setState (après CombineUnloaderModeFpPlan.lua) et de EmptyHarvesterTask:update.
-- Chargé par register.lua après CombineUnloaderModeFpPlan.lua. Lignes [AD-Route].
-- ============================================================================================================
local E = EmptyHarvesterTask
if E == nil or CatchCombinePipeTask == nil or FieldWorkTask == nil or ADFpHarvestSignals == nil or ADFpHarvestSignals.rootTurn == nil then
    return
end

local START = {calcul = true, chemin = true, approche = true, alignement = true, outil = true, depli = true, obstacle = true, bloque = true}

local baseSetState = FieldWorkTask.setState
function FieldWorkTask:setState(state)
    local r = baseSetState(self, state)
    if state == "rang" then
        self.fpRowSeen = true
    elseif not self.fpRowSeen and START[state] then
        self.fpManoeuvre = true -- lu par ADFpHarvestSignals.rootTurn (arracheuse seulement)
    end
    return r
end

local function name(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

-- machine en manœuvre, benne pas encore arrivée
function E.fpMustWait(task)
    local c = task.combine
    if c == nil or c.components == nil or (task.state ~= E.STATE_PATHPLANNING and task.state ~= E.STATE_DRIVING and task.state ~= E.STATE_APPROACH) then
        return false
    end
    local plan = ADFpHarvestSignals.taskOf(c)
    return plan ~= nil and plan.harvest ~= nil and plan.harvest.pocket == nil and ADFpHarvestSignals.rootTurn(c)
end

local baseUpdate = E.update
function E:update(dt)
    if not E.fpMustWait(self) then
        return baseUpdate(self, dt)
    end
    local v, c = self.vehicle, self.combine
    local mode = v.ad.modes[AutoDrive.MODE_UNLOAD]
    print(string.format("[AD-Route] %s: %s en manoeuvre (%s), a %.0f m : je ne vais pas sous sa goulotte et je ne l'arrete pas, je me place pour le rang ou elle remonte goulotte sur le recolte",
        name(v), name(c), tostring(ADFpHarvestSignals.taskOf(c).state), AutoDrive.getDistanceBetween(v, c)))
    if E.fpClearMoveRequest ~= nil then
        E.fpClearMoveRequest(self, "machine en manoeuvre")
    end
    v.ad.pathFinderModule:abort()
    v.ad.specialDrivingModule:stopVehicle()
    v.ad.specialDrivingModule:update(dt)
    self.approach = nil
    mode.state = mode.STATE_DRIVE_TO_COMBINE
    v.ad.taskModule:addTask(CatchCombinePipeTask:new(v, c))
    v.ad.taskModule:setCurrentTaskFinished(ADTaskModule.DONT_PROPAGATE)
end
-- [FP-FIN benne-attend-manoeuvre]
