-- [morceau] Remote : textes, liste des véhicules et multijoueur. Suite de FieldPlanWindow.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FPPlanWindow = nil end -- [morceau]
local fpp = FarmPilotParts.FieldPlanWindow -- [morceau]
local trace, call, text, copy = fpp.trace, fpp.call, fpp.text, fpp.copy -- [morceau]
local decimal = FPPlanWindow.decimal

-- ------------------------------------------------------------------------------------------------------------
-- Textes de la fenêtre (en-tête, véhicules, couverture, état)
-- ------------------------------------------------------------------------------------------------------------
function FPPlanWindow.subtitle(state)
    local ctx = state.ctx
    if ctx == nil then
        return text("gui_fpPlan_title")
    end
    return text("gui_fpPlan_subtitle", ctx.fieldId, decimal((ctx.area or 0) / 10000, 1))
end

local function vehicleName(v)
    if v == nil then
        return "?"
    end
    if v.getName ~= nil then
        local ok, n = call(v.getName, v)
        if ok and type(n) == "string" and n ~= "" then
            return n
        end
    end
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.nameOf ~= nil then
        return ADFieldWorkMode.nameOf(v)
    end
    return "?"
end

-- { {name, width, color} ... } dans l'ordre du plan
function FPPlanWindow.vehicleRows(state)
    local rows = {}
    local s = state.settings
    if s == nil or state.ctx == nil then
        return rows
    end
    local slots = FPPlanWindow.slots(state.ctx, state.choices.tool)
    for i, v in ipairs(s.vehicles or {}) do
        local slot = slots[i]
        local label = slot ~= nil and slot.profile ~= nil and slot.profile.label or nil
        local name = vehicleName(slot ~= nil and slot.vehicle or nil)
        rows[i] = { id = v.id, name = label ~= nil and (name .. " + " .. tostring(label)) or name, width = text("gui_fpPlan_meters", decimal(v.width, 1)),
            color = FPPlanWindow.VEHICLE_COLORS[(i - 1) % #FPPlanWindow.VEHICLE_COLORS + 1] }
    end
    return rows
end

-- « Couverture 99,6 % · manque 0,4 % · double 1,1 % »
function FPPlanWindow.coverageText(plan)
    local cov = plan ~= nil and plan.coverage or nil
    local field = cov ~= nil and tonumber(cov.field) or 0
    if field <= 0 then
        return ""
    end
    local function pct(v)
        return decimal(100 * (tonumber(v) or 0) / field, 1) .. " %"
    end
    local worked = math.max(0, field - (tonumber(cov.missed) or 0))
    return text("gui_fpPlan_coverage", pct(worked), pct(cov.missed), pct(cov.overlap))
end

-- message de la fenêtre (calcul, erreur, enregistré) ; "" si rien à dire
function FPPlanWindow.statusText(state)
    if state.error ~= nil then
        return text(state.error)
    end
    if state.message ~= nil then
        return text(state.message)
    end
    if state.phase == "calc" then
        return text("gui_fpPlan_calc")
    end
    if state.phase == "error" then
        return text("gui_fpPlan_failed", tostring(state.reason or "?"))
    end
    return ""
end

-- ------------------------------------------------------------------------------------------------------------
-- Serveur (multijoueur) : demandes des clients
-- ------------------------------------------------------------------------------------------------------------
-- demande d'un client : calcul (action CALC) ou enregistrement (SAVE) avec ses réglages
function FPPlanWindow.serverRequest(connection, vehicle, request, action, choices)
    local state = FPPlanWindow.remote[connection]
    if state == nil or state.vehicle ~= vehicle or state.closed then
        state = FPPlanWindow.open(vehicle, { noCalc = true })
        state.server = true
        state.connection = connection
        FPPlanWindow.remote[connection] = state
    end
    state.request = request
    if state.ctx == nil then
        FPPlanWindow.reply(state, state.error or "gui_fpPlan_noField")
        return
    end
    local c = copy(choices)
    if state.ctx.tools[c.tool or 1] == nil then
        c.tool = 1
    end
    local before = state.choices ~= nil and FPPlanWindow.choicesText(state.choices) or ""
    state.choices = c
    if action == ADFieldPlanWindowEvent.REBUILD then -- (19/11) bouton Recalculer du client
        state.saveWhenReady = nil
        state.rebuildReply = nil
        local ok, msg = FPPlanWindow.rebuild(state)
        if not ok then
            FPPlanWindow.reply(state, msg)
        elseif state.phase ~= "calc" then
            FPPlanWindow.finishRemote(state)
        end
        return
    end
    local same = before == FPPlanWindow.choicesText(c) and state.plan ~= nil
    if action == ADFieldPlanWindowEvent.SAVE then
        if same then
            local ok, msg = FPPlanWindow.save(state)
            FPPlanWindow.reply(state, ok and "saved" or msg)
            return
        end
        state.saveWhenReady = true
    end
    if not same then
        FPPlanWindow.recalc(state)
    end
    if state.phase ~= "calc" then
        FPPlanWindow.finishRemote(state)
    end
end

-- calcul fini sur le serveur : réponse au client (et enregistrement s'il était demandé)
function FPPlanWindow.finishRemote(state)
    if state.rebuildReply ~= nil then -- (19/11) bouton Recalculer : « rebuilt », refus ou erreur
        local r = state.rebuildReply
        state.rebuildReply = nil
        FPPlanWindow.reply(state, r)
        return
    end
    if state.phase == "error" then
        state.saveWhenReady = nil
        FPPlanWindow.reply(state, "error")
        return
    end
    if state.saveWhenReady then
        state.saveWhenReady = nil
        local ok, msg = FPPlanWindow.save(state)
        FPPlanWindow.reply(state, ok and "saved" or msg)
        return
    end
    FPPlanWindow.reply(state, "ok")
end

function FPPlanWindow.reply(state, status)
    if ADFieldPlanWindowEvent ~= nil and state.connection ~= nil then
        ADFieldPlanWindowEvent.sendToClient(state.connection, state.request or 0, status, state.key, state.plan, state.reason)
    end
end

-- réponse du serveur, chez le client
function FPPlanWindow.clientResult(request, status, key, plan, reason)
    local state = FPPlanWindow.active
    if state == nil or state.request ~= request then
        return
    end
    state.version = state.version + 1
    if status == "ok" or status == "saved" or status == "rebuilt" then
        if plan ~= nil then
            state.plan = plan
            state.phase = "ready"
        end
        if status == "saved" or status == "rebuilt" then
            state.saved = true
            state.message = status == "rebuilt" and "gui_fpPlan_rebuilt" or "gui_fpPlan_saved"
            if plan ~= nil and key ~= nil then
                FPPlanStore.put(key, plan, state.settings) -- en mémoire seulement (le client n'écrit jamais le fichier)
            end
        end
    elseif status == "error" then
        state.phase = "error"
        state.reason = reason
    else
        state.message = status -- clé d'un message (refusé, pas de champ...)
        if state.phase == "calc" then
            state.phase = state.plan ~= nil and "ready" or "error"
        end
    end
    trace("fenêtre du plan : réponse du serveur à la demande %d : %s", request, tostring(status))
end
fpp.decimal = decimal -- [morceau]
