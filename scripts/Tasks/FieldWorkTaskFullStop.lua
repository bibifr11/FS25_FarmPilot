-- ============================================================================================================
-- FarmPilot : FieldWorkTaskFullStop.lua
-- Arracheuse pleine : quand s'arrêter et quand repartir. Table globale FieldWorkTaskFullStop.
-- - pleine dans une manœuvre, coupe baissée (nettoyage de l'angle) : arrêt tout de suite, plus rien ne rentre ;
-- - presque pleine au bout d'une ligne, remplissage au mètre pas mesuré (reprise) : arrêt avant le coin ;
-- - vidage commencé : elle reste arrêtée jusqu'à la fin, quelle que soit la benne (chauffeur ou joueur).
-- Branché par FieldWorkTaskHarvest.lua (FH.update, FH.rowTooLong).
-- ============================================================================================================

FieldWorkTaskFullStop = {}
local S = FieldWorkTaskFullStop

S.NEAR_FULL = 0.90    -- part de la trémie : pas de coin de plus tant que le remplissage au mètre n'est pas mesuré
S.EMPTY = 0.05        -- part de la trémie : vidée
S.ENOUGH = 0.75       -- part : dessous et plus rien ne coule depuis IDLE, la benne a fini
S.IDLE = 4000         -- ms sans rien qui coule : vidage fini

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function pct(v)
    return math.floor((v or 0) * 100 + 0.5)
end

local function FH()
    return FieldWorkTaskHarvest
end

-- trémie pleine dans une manœuvre : arrêt sur place ? (coupe levée : la manœuvre se finit d'abord, comme avant)
function S.stopNow(task)
    return task.toolCmd == "down" and FH().isRootTask(task) and not FH().entryPending(task)
end

-- bout de ligne : la suite est comptée comme ne tenant pas
function S.beforeCorner(task, h)
    if h.fullStopIdx == task.idx or not task:inManeuver() then
        return false
    end
    h.fullStopIdx = task.idx
    if h.fill == nil or h.fill < S.NEAR_FULL or (h.fhRate or 0) > 1e-6 or not FH().isRootTask(task) or FH().stopUnloadOnly(task)
        or FH().entryPending(task) then
        return false
    end
    h.need = 1 - h.fill
    h.rootStopHere = true
    log("%s : bout de ligne, trémie %d %%, remplissage au mètre pas encore mesuré : arrêt ici, avant la suite", task:name(), pct(h.fill))
    return true
end

-- machine arrêtée pleine, vidage commencé : true = elle reste
function S.keepUntilEmpty(task, h)
    if not FH().isRootTask(task) then
        return false
    end
    local now = task.io:now()
    if task.io:isDischarging() and (h.fill or 1) > S.EMPTY then
        if h.flowAt == nil then
            log("%s : vidage commencé (trémie %d %%) : reste arrêtée jusqu'à la fin", task:name(), pct(h.fill))
        end
        h.flowAt = now
    end
    if h.flowAt == nil then
        return false
    end
    if (h.fill or 1) <= S.EMPTY or (h.fill < S.ENOUGH and now - h.flowAt >= S.IDLE) then
        log("%s : vidage fini (trémie %d %%)", task:name(), pct(h.fill))
        h.flowAt = nil
        return false
    end
    return true
end

return S
