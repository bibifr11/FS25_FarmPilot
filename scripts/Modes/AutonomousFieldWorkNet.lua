-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkNet.lua
-- Mode Autonome, plan du champ en multijoueur : ce que le serveur envoie aux clients, et ce qu'ils en font
-- (17/11/2026).
--
-- Règles :
-- - Le plan est calculé et conduit sur le serveur seulement (ADFieldWorkMode.available : faux chez un client).
-- - Serveur : un plan utilisé par une équipe est envoyé une fois aux clients (ADFieldPlanEvent, de nouveau si son
--   empreinte change) ; l'équipe et la progression (ADFieldTeamEvent) à chaque changement (arrivée, aide, fin de
--   part) et au plus toutes les PERIOD ms pendant le travail.
-- - Client qui rejoint la partie : il reçoit tous les plans où une équipe a encore du travail, puis leur équipe
--   (une ligne dans UserConnectedEvent.lua).
-- - Client : plan rangé en mémoire (FPPlanStore.put, jamais écrit), fpWork mis à jour (fpPlan equipe) ; noms des
--   tracteurs gardés à part (netNames).
-- - Solo : rien n'est envoyé (aucun client distant), rien ne change.
-- - Traces privées « [FP-Plan] ».
--
-- Branché par : AutonomousFieldWork.lua (startWork, onFinished : netChanged ; wrapTask : netTick),
-- AutonomousFieldWorkShare.lua (netChanged), UserConnectedEvent.lua (netSendAll), Events/FieldPlanEvent.lua et
-- Events/FieldTeamEvent.lua (netApplyPlan, netApplyTeam). Chargé par register.lua après AutonomousFieldWorkTraffic.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.NET = {
    PERIOD = 2000, -- ms entre deux envois de progression d'un même plan
}
ADFieldWorkMode.netState = { planSent = {}, teamAt = {} } -- serveur : empreinte envoyée et heure du dernier envoi, par clé
ADFieldWorkMode.netNames = {}                              -- client : nom des tracteurs (identifiant -> nom)

local trace = ADFieldWorkMode.trace
local nameOf = ADFieldWorkMode.nameOf

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function isServer()
    return g_server ~= nil
end

-- au moins un client distant (en solo : aucun envoi)
function ADFieldWorkMode.netHasClients()
    if g_server == nil or g_server.clientConnections == nil then
        return false
    end
    for _, c in pairs(g_server.clientConnections) do
        if c ~= nil and (c.getIsLocal == nil or not c:getIsLocal()) then
            return true
        end
    end
    return false
end

-- équipe d'un plan à envoyer : morceaux, tenants, noms, ordre d'arrivée
function ADFieldWorkMode.netTeamOf(key)
    local plan, settings = FPPlanStore.get(key)
    local work = settings ~= nil and settings.fpWork or nil
    if plan == nil or work == nil then
        return nil
    end
    local team = { shares = {}, order = {} }
    for _, s in ipairs(ADFieldWorkMode.shares(work, plan)) do
        local v = s.owner ~= nil and ADFieldWorkMode.vehicleByUid(s.owner) or nil
        team.shares[#team.shares + 1] = { sid = s.sid, part = s.part, from = s.from, to = s.to, owner = s.owner,
            ownerName = v ~= nil and nameOf(v) or nil, progress = s.progress, done = s.done }
    end
    for i, u in ipairs(work.order or {}) do
        team.order[i] = u
    end
    return team
end

local function sendTeam(key, connection)
    local team = ADFieldWorkMode.netTeamOf(key)
    if team ~= nil and ADFieldTeamEvent ~= nil then
        ADFieldTeamEvent.send(key, team, connection)
    end
end

local function sendPlan(key, connection)
    local plan, settings = FPPlanStore.get(key)
    if plan ~= nil and ADFieldPlanEvent ~= nil then
        ADFieldPlanEvent.send(key, plan, settings, connection)
        return true
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Serveur
-- ------------------------------------------------------------------------------------------------------------
-- équipe changée (arrivée, aide, départ, fin) : plan s'il est nouveau pour les clients, puis l'équipe
function ADFieldWorkMode.netChanged(key)
    if not isServer() or key == nil or not ADFieldWorkMode.netHasClients() then
        return
    end
    local plan = FPPlanStore.get(key)
    if plan == nil then
        return
    end
    local st = ADFieldWorkMode.netState
    local hash = tostring(plan.hash or "")
    if st.planSent[key] ~= hash and sendPlan(key, nil) then
        st.planSent[key] = hash
        trace("multijoueur : plan « %s » envoyé aux clients", key)
    end
    sendTeam(key, nil)
    st.teamAt[key] = g_time or 0
end

-- pendant le travail : progression au plus toutes les PERIOD ms par plan
function ADFieldWorkMode.netTick(key)
    if not isServer() or key == nil then
        return
    end
    local st = ADFieldWorkMode.netState
    local now = g_time or 0
    local last = st.teamAt[key]
    if last ~= nil and now >= last and now - last < ADFieldWorkMode.NET.PERIOD then
        return
    end
    st.teamAt[key] = now
    if not ADFieldWorkMode.netHasClients() then
        return
    end
    if st.planSent[key] == nil then
        ADFieldWorkMode.netChanged(key)
        return
    end
    sendTeam(key, nil)
end

-- client qui rejoint : tous les plans où une équipe a encore du travail, puis leur équipe ; nombre de plans envoyés
function ADFieldWorkMode.netSendAll(connection)
    if not isServer() or connection == nil or FPPlanStore == nil then
        return 0
    end
    FPPlanStore.loadFromXml()
    local keys = {}
    for key, e in pairs(FPPlanStore.entries or {}) do
        local work = e.settings ~= nil and e.settings.fpWork or nil
        if work ~= nil and e.plan ~= nil and next(work.assign or {}) ~= nil and not ADFieldWorkMode.allDone(work, e.plan) then
            keys[#keys + 1] = key
        end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        sendPlan(key, connection)
        sendTeam(key, connection)
    end
    if #keys > 0 then
        trace("multijoueur : client arrivé, %d plan(s) d'équipe envoyé(s)", #keys)
    end
    return #keys
end

-- ------------------------------------------------------------------------------------------------------------
-- Client
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.netApplyPlan(key, plan, settings)
    if key == nil or key == "" or plan == nil then
        return
    end
    local _, old = FPPlanStore.get(key)
    if old ~= nil and old.fpWork ~= nil then
        settings.fpWork = old.fpWork -- l'équipe déjà reçue reste
    end
    FPPlanStore.put(key, plan, settings)
    local n = 0
    for _ in pairs(plan.perVehicle or {}) do
        n = n + 1
    end
    trace("multijoueur : plan « %s » reçu du serveur (%d part(s))", key, n)
end

function ADFieldWorkMode.netApplyTeam(key, team)
    if key == nil or team == nil then
        return
    end
    local _, settings = FPPlanStore.get(key)
    if settings == nil then
        trace("multijoueur : équipe du plan « %s » reçue sans le plan : ignorée", tostring(key))
        return
    end
    local work = { assign = {}, order = {}, progress = {}, done = {}, range = {} }
    for _, s in ipairs(team.shares or {}) do
        if s.sid ~= s.part or s.from ~= 1 then
            work.range[s.sid] = { part = s.part, from = s.from, to = s.to }
        else
            local plan = FPPlanStore.get(key)
            local pv = plan ~= nil and plan.perVehicle ~= nil and plan.perVehicle[s.part] or nil
            if pv ~= nil and #(pv.waypoints or {}) ~= s.to then
                work.range[s.sid] = { part = s.part, from = s.from, to = s.to }
            end
        end
        if s.owner ~= nil then
            work.assign[s.owner] = s.sid
            if s.ownerName ~= nil then
                ADFieldWorkMode.netNames[s.owner] = s.ownerName
            end
        end
        work.progress[s.sid] = s.progress
        work.done[s.sid] = s.done == true or nil
    end
    for i, u in ipairs(team.order or {}) do
        work.order[i] = u
    end
    settings.fpWork = work
end
