-- ============================================================================================================
-- FarmPilot : EmptyHarvesterTaskStuck.lua
-- [FP-DEBUT benne-coincee-demande]
-- Benne d'une arracheuse qui ne trouve aucun chemin vers la goulotte : « bouge, je suis coincée ».
-- Règle :
--   - après MAX_PATHFINDER_FAILURES calculs sans chemin de suite (EmptyHarvesterTask.lua), et SEULEMENT si
--     l'arracheuse est pleine (trémie >= STUCK_FULL_RATIO), la benne pose une demande sur l'arracheuse :
--     harvester.ad.fpMoveRequest = {unloader = benne, x, z (benne), since (g_time), failures}
--   - arracheuse pas pleine : aucune demande, rien ne change.
--   - la demande est effacée dès que la benne a un chemin, ou à la fin de sa tâche.
-- Le mouvement de l'arracheuse (lire fpMoveRequest et bouger vers une place que la benne peut atteindre) est dans
-- la section arracheuse, pas ici.
-- Logs : lignes [AD-Vider] (section bennes).
-- ============================================================================================================

EmptyHarvesterTask.STUCK_FULL_RATIO = 0.99
EmptyHarvesterTask.STUCK_CHECK_MS = 2000

local function vname(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

local function fillRatio(combine)
    if AutoDrive.getObjectFillLevels == nil then
        return 0
    end
    local ok, fill, cap = pcall(AutoDrive.getObjectFillLevels, combine)
    if not ok or cap == nil or cap <= 0 then
        return 0
    end
    return (fill or 0) / cap
end

function EmptyHarvesterTask.fpClearMoveRequest(task, why)
    local combine = task.combine
    if combine ~= nil and combine.ad ~= nil and combine.ad.fpMoveRequest ~= nil and combine.ad.fpMoveRequest.unloader == task.vehicle then
        combine.ad.fpMoveRequest = nil
        print(string.format("[AD-Vider] %s: demande « bouge » a %s effacee (%s)", vname(task.vehicle), vname(combine), tostring(why)))
    end
    task.fpStuckNotFullLogged = nil
end

function EmptyHarvesterTask.fpCheckStuck(task)
    local combine = task.combine
    if combine == nil or combine.ad == nil or ADRootHarvester == nil or not ADRootHarvester.isRoot(combine) then
        return
    end
    if task.state ~= EmptyHarvesterTask.STATE_PATHPLANNING then
        if task.state == EmptyHarvesterTask.STATE_DRIVING then
            EmptyHarvesterTask.fpClearMoveRequest(task, "chemin trouve")
        end
        return
    end
    if (task.pathFinderFailures or 0) < EmptyHarvesterTask.MAX_PATHFINDER_FAILURES then
        return
    end
    local req = combine.ad.fpMoveRequest
    if req ~= nil and req.unloader == task.vehicle then
        req.failures = task.pathFinderFailures
        return
    end
    local now = g_time or 0
    if task.fpStuckCheckAt ~= nil and now < task.fpStuckCheckAt then
        return
    end
    task.fpStuckCheckAt = now + EmptyHarvesterTask.STUCK_CHECK_MS
    local ratio = fillRatio(combine)
    if ratio < EmptyHarvesterTask.STUCK_FULL_RATIO then
        if not task.fpStuckNotFullLogged then
            task.fpStuckNotFullLogged = true
            print(string.format("[AD-Vider] %s: aucun chemin vers %s apres %d essais, arracheuse pas pleine (%.0f %%) : pas de demande « bouge »",
                vname(task.vehicle), vname(combine), task.pathFinderFailures, ratio * 100))
        end
        return
    end
    if req ~= nil then
        return -- une autre benne a deja demande
    end
    local x, _, z = getWorldTranslation(task.vehicle.components[1].node)
    combine.ad.fpMoveRequest = {unloader = task.vehicle, x = x, z = z, since = now, failures = task.pathFinderFailures}
    print(string.format("[AD-Vider] %s: bouge je suis coincee : aucun chemin vers %s apres %d essais, arracheuse pleine (%.0f %%), demande posee (benne en %.0f,%.0f)",
        vname(task.vehicle), vname(combine), task.pathFinderFailures, ratio * 100, x, z))
end

local baseUpdate = EmptyHarvesterTask.update
function EmptyHarvesterTask:update(dt)
    baseUpdate(self, dt)
    EmptyHarvesterTask.fpCheckStuck(self)
end

local baseFinished = EmptyHarvesterTask.finished
function EmptyHarvesterTask:finished(...)
    EmptyHarvesterTask.fpClearMoveRequest(self, "fin de la tache")
    return baseFinished(self, ...)
end

local baseAbort = EmptyHarvesterTask.abort
function EmptyHarvesterTask:abort(...)
    EmptyHarvesterTask.fpClearMoveRequest(self, "tache arretee")
    return baseAbort(self, ...)
end
-- [FP-FIN benne-coincee-demande]
