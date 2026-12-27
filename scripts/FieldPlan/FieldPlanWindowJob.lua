-- [morceau] Job : calcul, sauvegarde et reprise du plan de la fenêtre. Suite de FieldPlanWindow.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FPPlanWindow = nil end -- [morceau]
local fpp = FarmPilotParts.FieldPlanWindow -- [morceau]
local trace, call, copy = fpp.trace, fpp.call, fpp.copy -- [morceau]
FPPlanWindow.trace = trace

local function clockSec()
    if getTimeSec ~= nil then
        local ok, t = pcall(getTimeSec)
        if ok and type(t) == "number" and t > 0 then
            return t
        end
    end
    if os ~= nil and os.clock ~= nil then
        return os.clock()
    end
    return nil
end

local function hasClock()
    return clockSec() ~= nil
end

local function isClient()
    return g_server == nil and g_client ~= nil
end
FPPlanWindow.isClient = isClient

-- calcul du plan pour les choix en cours : plan rangé repris (même signature), sinon calcul étalé ou demande au serveur
-- force (19/11, bouton Recalculer) : plan rangé ignoré, calcul complet avec le générateur actuel
-- opening (28/11) : ouverture de la fenêtre, rien n'a été demandé : un plan rangé pour ce champ et ces outils est
-- montré tel quel, même fait par le travail (sans les réglages de la fenêtre dans sa signature) ; aucun calcul
function FPPlanWindow.recalc(state, force, opening)
    if state.ctx == nil then
        return
    end
    state.rebuild = force == true or nil -- un autre réglage pendant le recalcul : le recalcul demandé est abandonné
    state.pending = nil
    state.job = nil
    state.plan = nil
    state.reason = nil
    state.stored = false
    state.saved = nil
    state.message = nil
    state.frames = 0
    state.version = state.version + 1
    local okR, key, settings, input = call(FPPlanWindow.request, state.ctx, state.choices)
    if not okR or key == nil then
        state.phase = "error"
        state.reason = tostring(key)
        trace("fenêtre du plan : réglages illisibles (%s)", tostring(key))
        return
    end
    state.key, state.settings, state.input = key, settings, input
    local plan, stored = FPPlanStore.get(key)
    local same = plan ~= nil and type(stored) == "table" and stored.signature == settings.signature
    local asIs = not same and opening == true and plan ~= nil and type(stored) == "table"
    if not force and (same or asIs) then
        state.plan = plan
        state.stored = true
        state.phase = "ready"
        if FPPlanStale ~= nil and FPPlanStale.outdated ~= nil and FPPlanStale.outdated(plan) then
            -- (19/11) générateur plus ancien : montré tel quel, marqué « plus valable » ; refait seulement à l'usage
            -- (départ ou reprise du travail, FieldPlanStale.lua) ou au clic sur « Recalculer le plan »
            state.message = "gui_fpPlan_outdated"
            trace("fenêtre du plan : plan rangé « %s » d'une ancienne version du générateur : sera refait à l'usage", key)
            return
        end
        if asIs then
            trace("fenêtre du plan : plan rangé « %s » montré tel quel à l'ouverture (%s), calcul seulement sur demande", key,
                type(stored.fpWindow) == "table" and "autres réglages" or "fait par le travail")
            return
        end
        trace("fenêtre du plan : plan enregistré « %s » repris", key)
        return
    end
    if isClient() and not state.server then
        state.phase = "calc"
        FPPlanWindow.nextRequest = FPPlanWindow.nextRequest + 1
        state.request = FPPlanWindow.nextRequest
        if ADFieldPlanWindowEvent ~= nil then
            ADFieldPlanWindowEvent.sendToServer(state.vehicle, state.request, ADFieldPlanWindowEvent.CALC, state.choices)
        end
        trace("fenêtre du plan : calcul demandé au serveur (demande %d, « %s »)", state.request, key)
        return
    end
    local okJ, job = call(FPPlan.newJob, input)
    if not okJ or job == nil then
        state.phase = "error"
        state.reason = tostring(job)
        trace("fenêtre du plan : calcul impossible (%s)", tostring(job))
        return
    end
    state.job = job
    state.phase = "calc"
    trace("fenêtre du plan : calcul de « %s » (%s)", key, FPPlanWindow.choicesText(state.choices))
end

-- un pas du calcul (une fois par image) ; true quand l'état a changé
function FPPlanWindow.step(state)
    if state == nil or state.phase ~= "calc" or state.job == nil then
        return false
    end
    state.frames = state.frames + 1
    local ok, done
    if hasClock() then
        ok, done = call(state.job.step, state.job, FPPlanWindow.STEP_MS, clockSec)
    else
        ok, done = call(state.job.step, state.job, FPPlanWindow.STEP_OPS)
    end
    if not ok then
        state.job = nil
        state.phase = "error"
        state.reason = tostring(done)
        state.version = state.version + 1
        trace("fenêtre du plan : calcul interrompu (%s)", tostring(done))
        return true
    end
    if not done then
        return false
    end
    local okR, plan, why = call(state.job.result, state.job)
    state.job = nil
    state.version = state.version + 1
    if not okR or plan == nil then
        state.phase = "error"
        state.reason = tostring(okR and why or plan)
        if state.rebuild then
            state.rebuild = nil
            state.rebuildReply = "error"
        end
        trace("fenêtre du plan : pas de plan (%s)", state.reason)
        return true
    end
    state.plan = plan
    state.phase = "ready"
    local cov = plan.coverage or {}
    trace("fenêtre du plan : « %s » prêt en %d images, angle %s, sens %s, couverture %.0f / %.0f m² (manque %.0f, double %.0f)", state.key,
        state.frames, tostring(plan.angle), plan.clockwise == nil and "?" or (plan.clockwise and "horaire" or "antihoraire"), cov.worked or 0,
        cov.field or 0, cov.missed or 0, cov.overlap or 0)
    if state.rebuild then
        FPPlanWindow.finishRebuild(state)
    end
    return true
end

-- un tracteur travaille ce plan (ou le mode Autonome le calcule) : enregistrement refusé
function FPPlanWindow.inUse(key)
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.jobs ~= nil and ADFieldWorkMode.jobs[key] ~= nil then
        return true
    end
    local list = g_currentMission ~= nil and g_currentMission.vehicleSystem ~= nil and g_currentMission.vehicleSystem.vehicles or {}
    for _, v in pairs(list) do
        local m = v.ad ~= nil and v.ad.modes ~= nil and AutoDrive ~= nil and AutoDrive.MODE_AUTONOMOUS ~= nil and v.ad.modes[AutoDrive.MODE_AUTONOMOUS] or nil
        local c = m ~= nil and m.fieldWorkCtx or nil
        if c ~= nil and c.key == key and not c.ended then
            return true
        end
    end
    return false
end

-- range le plan affiché ; renvoie true/false et la clé du message
function FPPlanWindow.save(state)
    if state ~= nil and state.pending then
        -- (21/11, 1.2.0.1) réglages changés pas encore calculés : Enregistrer = Recalculer (calcul puis rangement)
        return FPPlanWindow.rebuild(state)
    end
    local ok, msg = FPPlanWindow.saveNow(state)
    if state ~= nil then
        state.message = msg
        state.version = state.version + 1
    end
    return ok, msg
end

-- reset (19/11, bouton Recalculer) : avancement des tracteurs toujours oublié, même si l'empreinte ne change pas
function FPPlanWindow.saveNow(state, reset)
    if state == nil or state.plan == nil or state.key == nil then
        return false, "gui_fpPlan_calc"
    end
    if isClient() and not state.server then
        if ADFieldPlanWindowEvent ~= nil then
            ADFieldPlanWindowEvent.sendToServer(state.vehicle, state.request or 0, ADFieldPlanWindowEvent.SAVE, state.choices)
        end
        trace("fenêtre du plan : enregistrement de « %s » demandé au serveur", state.key)
        return true, "gui_fpPlan_saving"
    end
    if FPPlanWindow.inUse(state.key) then
        trace("fenêtre du plan : « %s » en cours d'utilisation, enregistrement refusé", state.key)
        return false, "gui_fpPlan_busy"
    end
    local oldPlan, oldSettings = FPPlanStore.get(state.key)
    local settings = copy(state.settings)
    if not reset and oldPlan ~= nil and oldSettings ~= nil and oldPlan.hash == state.plan.hash and oldSettings.fpWork ~= nil then
        settings.fpWork = oldSettings.fpWork -- même plan : les points retenus restent valables
    else
        settings.fpWork = nil
        if oldSettings ~= nil and oldSettings.fpWork ~= nil then
            trace("fenêtre du plan : « %s » remplacé, points retenus des tracteurs oubliés", state.key)
        end
    end
    local stored = FPPlanStore.put(state.key, state.plan, settings)
    if stored == nil then
        return false, "gui_fpPlan_failed"
    end
    state.plan = stored
    state.stored = true
    state.saved = true
    trace("fenêtre du plan : plan « %s » enregistré (empreinte %s, %s), repris par le mode Autonome pour ce champ + ces outils",
        state.key, tostring(stored.hash), FPPlanWindow.choicesText(state.choices))
    if g_server ~= nil and ADFieldPlanEvent ~= nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.netHasClients ~= nil and ADFieldWorkMode.netHasClients() then
        ADFieldPlanEvent.send(state.key, stored, settings) -- les clients gardent le plan en mémoire (fpPlan equipe, fenêtre)
    end
    return true, "gui_fpPlan_saved"
end

-- (19/11) bouton « Recalculer le plan » : le plan du champ + outils de la fenêtre est recalculé avec le générateur
-- actuel et les réglages affichés, puis rangé à la place de l'ancien (même clé) quand le calcul étalé est fini
-- (FPPlanWindow.finishRebuild) ; avancement remis à zéro (départ selon « Point de départ »). Seul chemin de recalcul
-- d'un plan rangé : jamais automatique. Client : demandé au serveur (REBUILD), qui range et envoie à tous
-- (ADFieldPlanEvent, comme Enregistrer). Renvoie true/false et la clé du message.
function FPPlanWindow.rebuild(state)
    local ok, msg = FPPlanWindow.rebuildNow(state)
    if state ~= nil then
        state.message = msg
        state.version = state.version + 1
    end
    return ok, msg
end

function FPPlanWindow.rebuildNow(state)
    if state == nil or state.ctx == nil then
        return false, state ~= nil and state.error or "gui_fpPlan_noField"
    end
    if isClient() and not state.server then
        state.job = nil
        state.phase = "calc"
        FPPlanWindow.nextRequest = FPPlanWindow.nextRequest + 1
        state.request = FPPlanWindow.nextRequest
        if ADFieldPlanWindowEvent ~= nil then
            ADFieldPlanWindowEvent.sendToServer(state.vehicle, state.request, ADFieldPlanWindowEvent.REBUILD, state.choices)
        end
        trace("fenêtre du plan : recalcul du plan demandé au serveur (demande %d)", state.request)
        return true, "gui_fpPlan_rebuilding"
    end
    local okR, key = call(FPPlanWindow.request, state.ctx, state.choices)
    if okR and key ~= nil and FPPlanWindow.inUse(key) then
        trace("fenêtre du plan : « %s » en cours d'utilisation, recalcul refusé", key)
        return false, "gui_fpPlan_rebuildBusy"
    end
    FPPlanWindow.recalc(state, true)
    if state.phase == "error" then
        state.rebuild = nil
        return false, "gui_fpPlan_rebuildFailed"
    end
    trace("fenêtre du plan : recalcul de « %s » demandé par le joueur", tostring(state.key))
    return true, "gui_fpPlan_rebuilding"
end

-- calcul du bouton Recalculer fini : rangé à la place de l'ancien (refusé si un tracteur s'est mis au travail entre-temps)
function FPPlanWindow.finishRebuild(state)
    state.rebuild = nil
    local msg
    if FPPlanWindow.inUse(state.key) then
        trace("fenêtre du plan : « %s » en cours d'utilisation, recalcul refusé", state.key)
        msg = "gui_fpPlan_rebuildBusy"
    else
        local oldPlan = FPPlanStore.get(state.key)
        local ok, m = FPPlanWindow.saveNow(state, true)
        msg = ok and "gui_fpPlan_rebuilt" or m
        if ok then
            trace("fenêtre du plan : plan recalculé à la demande du joueur, « %s » (empreinte %s -> %s), avancement remis à zéro",
                state.key, tostring(oldPlan ~= nil and oldPlan.hash or "aucune"), tostring(state.plan.hash))
        end
    end
    state.message = msg
    state.rebuildReply = msg == "gui_fpPlan_rebuilt" and "rebuilt" or msg
    state.version = state.version + 1
    return msg == "gui_fpPlan_rebuilt"
end

-- dessin au sol du plan affiché (comme fpPlan)
function FPPlanWindow.groundPreview(state)
    if state == nil or state.plan == nil or FPPlanPreview == nil or FPPlanPreview.prepare == nil then
        return false
    end
    local s = { key = state.key, settings = state.settings, boundary = state.ctx.boundary, plan = state.plan, phase = "gen", frames = 0, stored = state.stored, vehicle = state.vehicle } -- (18/11) vehicle : aperçu dessiné seulement pour le véhicule de la fenêtre, voir FieldPlanRouteView.lua
    if FPPlanShown ~= nil then call(FPPlanShown.windowPreview, s, state) end -- (17/11) dit s'il n'est pas le plan conduit : FieldPlanShown.lua
    local ok, err = call(FPPlanPreview.prepare, s)
    if not ok then
        trace("fenêtre du plan : aperçu au sol impossible (%s)", tostring(err))
        return false
    end
    FPPlanPreview.state = s
    trace("fenêtre du plan : aperçu au sol de « %s »", tostring(state.key))
    return true
end

function FPPlanWindow.close(state)
    if state ~= nil then
        state.job = nil
        state.closed = true
    end
    if FPPlanWindow.active == state then
        FPPlanWindow.active = nil
    end
end

if addModEventListener ~= nil then
    addModEventListener(FPPlanWindow)
end
