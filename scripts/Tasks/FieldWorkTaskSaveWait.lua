-- ============================================================================================================
-- FarmPilot : FieldWorkTaskSaveWait.lua
-- Machine à trémie arrêtée pour être vidée : l'attente survit à la sauvegarde. Table globale FieldWorkTaskSaveWait.
-- - sauvegarde (et bouton Marche/Arrêt) : l'état de l'étape « fieldwork » dit qu'elle attend, et le niveau de la trémie :
--   « attente=80 », « attente-sans-place=99 » (goulotte pas au-dessus du récolté) ;
-- - reprise : elle reste arrêtée sur place, goulotte sortie, jusqu'à ce qu'elle soit vidée. Trémie déjà vidée, ou niveau
--   plus bas qu'à l'arrêt (vidée à la main entre-temps) : elle repart, comme avant ;
-- - vidage en cours à la sauvegarde : même attente, elle repart quand il est fini ;
-- - sauvegardes d'avant (« poche », « plein ») : comprises comme une attente.
-- Pas en vigne (vidage au bout du rang, sa propre manœuvre).
-- Branché par : enveloppes de ADFieldWorkMode.stageData / .resumeStage (AutonomousFieldWorkResume.lua) et
-- .forgetProgress (AutonomousFieldWorkTeam.lua), de FieldWorkTaskHarvest.update et de FieldWorkTaskFullStop.keepUntilEmpty.
-- ============================================================================================================

FieldWorkTaskSaveWait = {}
local W = FieldWorkTaskSaveWait

W.LOWER = 0.02        -- part de la trémie : plus bas que ça sous le niveau noté = vidée entre-temps
W.VALID = 600000      -- ms : reprise pas arrivée jusqu'à la machine dans ce temps = oubliée

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function pct(v)
    return math.floor((v or 0) * 100 + 0.5)
end

local function isVine(task)
    return task.opts ~= nil and task.opts.vineRows ~= nil
end

-- état à écrire pour cette tâche ; nil : l'état habituel
function W.stateOf(task)
    local h = task ~= nil and task.harvest or nil
    if h == nil or isVine(task) then
        return nil
    end
    local pocket = FieldWorkTaskPocket ~= nil and FieldWorkTaskPocket.isWaiting(task)
    if h.waiting ~= true and not pocket then
        return h.pocket ~= nil and "vers-la-place" or nil -- manœuvre de vidage en route : pas une attente
    end
    return string.format("%s=%d", h.waiting and h.noPlace and "attente-sans-place" or "attente", pct(h.fill))
end

-- attente pas encore reprise par la machine : même écriture
function W.pendingState(vehicle)
    local w = vehicle.ad ~= nil and vehicle.ad.fpHarvestWait or nil
    if w == nil or w.fill == nil then
        return w ~= nil and "plein" or nil
    end
    return string.format("%s=%d", w.noPlace and "attente-sans-place" or "attente", pct(w.fill))
end

-- état lu : { fill = niveau noté ou nil, noPlace } ; nil : pas une attente
function W.read(state)
    if state == "poche" or state == "plein" then
        return {}
    end
    local kind, fill = string.match(tostring(state or ""), "^(attente[%a%-]*)=(%d+)$")
    if kind == nil then
        return nil
    end
    return { fill = tonumber(fill) / 100, noPlace = kind == "attente-sans-place" }
end

-- première image de la tâche : l'attente reprend ?
function W.start(task, h)
    local ad = task.vehicle ~= nil and task.vehicle.ad or nil
    local w = ad ~= nil and ad.fpHarvestWait or nil
    local st = task.state
    if w == nil or st == "calcul" or st == "depli" or st == "pause" or st == "carburant" then
        return -- rien à reprendre, ou machine pas encore prête (elle ne roule pas)
    end
    ad.fpHarvestWait = nil
    local now = task.io:now()
    if h.waiting or h.pocket ~= nil or isVine(task) or (g_time or 0) - w.at > W.VALID then
        return
    end
    h.fill = task.io:harvestFill() or h.fill
    if h.fill == nil or h.fill <= FieldWorkTaskFullStop.EMPTY or (w.fill ~= nil and h.fill < w.fill - W.LOWER) then
        log("%s : attendait d'être vidée, trémie maintenant à %d %% : le travail reprend", task:name(), pct(h.fill))
        return
    end
    h.saveWait = {}
    h.waiting, h.waitStart, h.waitLogged = true, now, now
    h.noPlace, h.noPlaceTry = w.noPlace == true, now
    h.savedState, h.savedEmptyPending = task.state, task.emptyPending
    h.pipeSince = now
    task:setState("plein")
    log("%s : attendait d'être vidée (trémie %d %%) : elle reste arrêtée au point %d jusqu'à la fin du vidage", task:name(), pct(h.fill), task.idx)
end

-- attente reprise : true = elle reste
function W.keep(task, h)
    local w = h.saveWait
    if w == nil then
        return false
    end
    local S, now = FieldWorkTaskFullStop, task.io:now()
    if h.noPlace and FieldWorkTaskHarvest.rollingAllowed(task) then
        h.noPlace = false -- la goulotte donne maintenant sur du récolté : la benne peut venir
    end
    if task.io:isDischarging() then
        w.flowAt = now
    end
    if (h.fill or 1) <= S.EMPTY or (w.flowAt ~= nil and h.fill < S.ENOUGH and now - w.flowAt >= S.IDLE) then
        h.saveWait = nil
        return false
    end
    return true
end

local baseKeep = FieldWorkTaskFullStop.keepUntilEmpty
function FieldWorkTaskFullStop.keepUntilEmpty(task, h)
    local stay = baseKeep(task, h)
    return W.keep(task, h) or stay
end

local baseUpdate = FieldWorkTaskHarvest.update
function FieldWorkTaskHarvest.update(task, h, dt)
    W.start(task, h)
    return baseUpdate(task, h, dt)
end

-- ------------------------------------------------------------------------------------------------------------
-- Étape « fieldwork » : état écrit, état repris
-- ------------------------------------------------------------------------------------------------------------
if ADFieldWorkMode ~= nil and ADFieldWorkMode.stageData ~= nil and ADFieldWorkMode.resumeStage ~= nil then
    local baseData = ADFieldWorkMode.stageData
    function ADFieldWorkMode.stageData(vehicle, mode)
        local data = baseData(vehicle, mode)
        local ctx = mode.fieldWorkCtx
        if data == nil then
            return nil
        end
        local state = W.pendingState(vehicle)
        if state == nil and mode.fieldWorkStage == "work" and ctx ~= nil and ctx.task ~= nil then
            local ok, s = FarmPilotCall(W.stateOf, ctx.task)
            state = ok and s or nil
        end
        local d = state ~= nil and ADFieldWorkMode.decodeStage(data) or nil
        if d == nil then
            return data
        end
        return ADFieldWorkMode.encodeStage(d.index, state, d.vid, d.key, d.hash)
    end

    local baseResume = ADFieldWorkMode.resumeStage
    function ADFieldWorkMode.resumeStage(mode, data)
        local d = ADFieldWorkMode.decodeStage(data)
        local w = d ~= nil and W.read(d.state) or nil
        local ad = mode.vehicle.ad
        if w ~= nil then
            w.at = g_time or 0
        end
        ad.fpHarvestWait = w
        local taken = baseResume(mode, data)
        if not taken then
            ad.fpHarvestWait = nil
        end
        return taken
    end

    -- « Reprendre au début » : l'attente est oubliée aussi
    local baseForget = ADFieldWorkMode.forgetProgress
    if baseForget ~= nil then
        function ADFieldWorkMode.forgetProgress(vehicle, ...)
            vehicle.ad.fpHarvestWait = nil
            return baseForget(vehicle, ...)
        end
    end
end

return W
