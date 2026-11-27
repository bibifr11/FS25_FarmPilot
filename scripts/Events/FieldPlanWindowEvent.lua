-- ============================================================================================================
-- FarmPilot : FieldPlanWindowEvent.lua
-- Événement réseau de la fenêtre « Plan du champ » : réglages du client -> serveur, plan du serveur -> client
-- (17/11/2026).
--
-- Règles :
-- - Multijoueur : le plan est calculé sur le serveur seulement. Le client envoie le véhicule, le numéro de sa
--   demande, l'action (CALC = calculer, SAVE = enregistrer, REBUILD = recalculer à la demande du joueur) et les réglages de la fenêtre ; le serveur calcule avec
--   son propre contexte du véhicule (FPPlanWindow.serverRequest) et répond à CE client : état (« ok », « saved »,
--   « error » ou la clé d'un message), clé du plan, raison d'un échec, et le plan à afficher (empreinte, angle,
--   couverture, fourrières, points de chaque part ; points codés comme ADFieldPlanEvent).
-- - Écriture et lecture dans le même ordre, mêmes types (aller-retour vérifié hors jeu).
-- - (18/11) réglage « Sens des tours » (texte) à la fin des réglages ; sens retenu par le plan (plan.clockwise) à la fin
--   du plan.
-- - Un plan enregistré est en plus envoyé à tous les clients par ADFieldPlanEvent (FPPlanWindow.saveNow).
--
-- Branché par : register.lua (une ligne, avec les autres événements) ; FieldPlan/FieldPlanWindow.lua (envoi et
-- réception).
-- ============================================================================================================

ADFieldPlanWindowEvent = {}
ADFieldPlanWindowEvent_mt = Class(ADFieldPlanWindowEvent, Event)

InitEventClass(ADFieldPlanWindowEvent, "ADFieldPlanWindowEvent")

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldPlanWindowEvent.CALC = 1
ADFieldPlanWindowEvent.SAVE = 2
ADFieldPlanWindowEvent.REBUILD = 3 -- (19/11) bouton « Recalculer le plan » : calcul forcé puis rangé (réponse « rebuilt »)

-- ------------------------------------------------------------------------------------------------------------
-- Création
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanWindowEvent.emptyNew()
    local self = Event.new(ADFieldPlanWindowEvent_mt)
    return self
end

-- client -> serveur
function ADFieldPlanWindowEvent.newRequest(vehicle, request, action, choices)
    local self = ADFieldPlanWindowEvent.emptyNew()
    self.toServer = true
    self.vehicle = vehicle
    self.request = request
    self.action = action
    self.choices = choices or {}
    return self
end

-- serveur -> client
function ADFieldPlanWindowEvent.newReply(request, status, key, plan, reason)
    local self = ADFieldPlanWindowEvent.emptyNew()
    self.toServer = false
    self.request = request
    self.status = status
    self.key = key
    self.plan = plan
    self.reason = reason
    return self
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils : réglages et plan (même ordre, mêmes types)
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanWindowEvent.writeChoices(streamId, c)
    streamWriteUInt8(streamId, math.max(1, math.min(255, math.floor(tonumber(c.tool) or 1))))
    streamWriteBool(streamId, c.headlandFirst == true)
    streamWriteUInt8(streamId, math.max(0, math.min(255, math.floor(tonumber(c.headlandCount) or 0))))
    streamWriteFloat32(streamId, c.angle ~= nil and tonumber(c.angle) or -1)
    streamWriteString(streamId, tostring(c.start or "entry"))
    local p = type(c.point) == "table" and tonumber(c.point.x) ~= nil and tonumber(c.point.z) ~= nil and c.point or nil
    streamWriteBool(streamId, p ~= nil) -- (17/11) départ choisi sur le dessin, au décimètre
    if p ~= nil then
        streamWriteInt32(streamId, math.floor(p.x * 10 + 0.5))
        streamWriteInt32(streamId, math.floor(p.z * 10 + 0.5))
    end
    streamWriteBool(streamId, c.reverse ~= false)
    streamWriteString(streamId, tostring(c.corners or "auto"))
    streamWriteFloat32(streamId, tonumber(c.overlap) or 0.1)
    streamWriteString(streamId, tostring(c.direction or "auto")) -- (18/11) sens des tours
    streamWriteFloat32(streamId, tonumber(c.outer) or 0.2) -- (19/11) débord du 1er tour
end

function ADFieldPlanWindowEvent.readChoices(streamId)
    local c = {}
    c.tool = streamReadUInt8(streamId)
    c.headlandFirst = streamReadBool(streamId)
    c.headlandCount = streamReadUInt8(streamId)
    local a = streamReadFloat32(streamId)
    c.angle = a >= 0 and math.floor(a * 100 + 0.5) / 100 or nil
    c.start = streamReadString(streamId)
    if streamReadBool(streamId) then
        c.point = { x = streamReadInt32(streamId) / 10, z = streamReadInt32(streamId) / 10 }
    end
    c.reverse = streamReadBool(streamId)
    c.corners = streamReadString(streamId)
    c.overlap = math.floor(streamReadFloat32(streamId) * 10 + 0.5) / 10
    c.direction = streamReadString(streamId)
    c.outer = math.floor(streamReadFloat32(streamId) * 10 + 0.5) / 10
    return c
end

local function writePoints(streamId, pts)
    streamWriteInt32(streamId, #pts)
    for _, p in ipairs(pts) do
        streamWriteInt32(streamId, math.floor((p.x or 0) * 100 + 0.5))
        streamWriteInt32(streamId, math.floor((p.z or 0) * 100 + 0.5))
    end
end

local function readPoints(streamId)
    local n = streamReadInt32(streamId)
    local pts = {}
    for i = 1, math.max(0, n) do
        local x = streamReadInt32(streamId) / 100
        local z = streamReadInt32(streamId) / 100
        pts[i] = { x = x, z = z }
    end
    return pts
end

function ADFieldPlanWindowEvent.writePlan(streamId, plan)
    streamWriteBool(streamId, plan ~= nil)
    if plan == nil then
        return
    end
    streamWriteString(streamId, tostring(plan.hash or ""))
    streamWriteFloat32(streamId, tonumber(plan.angle) or 0)
    local cov = plan.coverage or {}
    streamWriteFloat32(streamId, tonumber(cov.worked) or 0)
    streamWriteFloat32(streamId, tonumber(cov.field) or 0)
    streamWriteFloat32(streamId, tonumber(cov.missed) or 0)
    streamWriteFloat32(streamId, tonumber(cov.overlap) or 0)
    local headlands = plan.headlands or {}
    streamWriteUInt8(streamId, math.min(#headlands, 255))
    for i = 1, math.min(#headlands, 255) do
        writePoints(streamId, headlands[i])
    end
    local ids = {}
    for id, _ in pairs(plan.perVehicle or {}) do
        ids[#ids + 1] = tostring(id)
    end
    table.sort(ids)
    streamWriteUInt8(streamId, math.min(#ids, 255))
    for i = 1, math.min(#ids, 255) do
        local pv = plan.perVehicle[ids[i]]
        streamWriteString(streamId, ids[i])
        streamWriteFloat32(streamId, tonumber(pv.width) or 0)
        ADFieldPlanEvent.writeWaypoints(streamId, pv.waypoints or {})
    end
    streamWriteUInt8(streamId, plan.clockwise == nil and 0 or (plan.clockwise and 1 or 2)) -- (18/11) sens retenu
    streamWriteUInt8(streamId, math.max(0, math.min(255, math.floor(tonumber(plan.genVersion) or 0)))) -- (19/11) version du générateur
end

function ADFieldPlanWindowEvent.readPlan(streamId)
    if not streamReadBool(streamId) then
        return nil
    end
    local function cm(v)
        return math.floor(v * 100 + 0.5) / 100
    end
    local plan = { version = 1, headlands = {}, perVehicle = {}, warnings = {} }
    plan.hash = streamReadString(streamId)
    plan.angle = cm(streamReadFloat32(streamId))
    plan.coverage = { worked = streamReadFloat32(streamId), field = streamReadFloat32(streamId), missed = streamReadFloat32(streamId),
        overlap = streamReadFloat32(streamId) }
    local nh = streamReadUInt8(streamId)
    for i = 1, nh do
        plan.headlands[i] = readPoints(streamId)
    end
    local np = streamReadUInt8(streamId)
    for _ = 1, np do
        local id = streamReadString(streamId)
        local width = cm(streamReadFloat32(streamId))
        plan.perVehicle[id] = { width = width, waypoints = ADFieldPlanEvent.readWaypoints(streamId) }
    end
    local cw = streamReadUInt8(streamId)
    if cw > 0 then
        plan.clockwise = cw == 1
    end
    local gv = streamReadUInt8(streamId)
    plan.genVersion = gv > 0 and gv or nil
    return plan
end

-- ------------------------------------------------------------------------------------------------------------
-- Réseau
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanWindowEvent:writeStream(streamId, connection)
    streamWriteBool(streamId, self.toServer == true)
    streamWriteInt32(streamId, math.floor(tonumber(self.request) or 0))
    if self.toServer then
        NetworkUtil.writeNodeObjectId(streamId, NetworkUtil.getObjectId(self.vehicle))
        streamWriteUInt8(streamId, self.action or ADFieldPlanWindowEvent.CALC)
        ADFieldPlanWindowEvent.writeChoices(streamId, self.choices or {})
    else
        streamWriteString(streamId, tostring(self.status or ""))
        streamWriteString(streamId, tostring(self.key or ""))
        streamWriteString(streamId, tostring(self.reason or ""))
        ADFieldPlanWindowEvent.writePlan(streamId, self.plan)
    end
end

function ADFieldPlanWindowEvent:readStream(streamId, connection)
    self.toServer = streamReadBool(streamId)
    self.request = streamReadInt32(streamId)
    if self.toServer then
        self.vehicle = NetworkUtil.getObject(NetworkUtil.readNodeObjectId(streamId))
        self.action = streamReadUInt8(streamId)
        self.choices = ADFieldPlanWindowEvent.readChoices(streamId)
    else
        self.status = streamReadString(streamId)
        self.key = streamReadString(streamId)
        self.reason = streamReadString(streamId)
        self.plan = ADFieldPlanWindowEvent.readPlan(streamId)
    end
    self:run(connection)
end

function ADFieldPlanWindowEvent:run(connection)
    if self.toServer then
        if g_server == nil or self.vehicle == nil or FPPlanWindow == nil then
            return
        end
        FPPlanWindow.serverRequest(connection, self.vehicle, self.request, self.action, self.choices)
    else
        if connection ~= nil and connection.getIsServer ~= nil and not connection:getIsServer() then
            return -- réponse venue d'un client : refusée
        end
        if FPPlanWindow ~= nil then
            FPPlanWindow.clientResult(self.request, self.status, self.key ~= "" and self.key or nil, self.plan, self.reason ~= "" and self.reason or nil)
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Envoi
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanWindowEvent.sendToServer(vehicle, request, action, choices)
    if g_client == nil or g_client.getServerConnection == nil then
        return
    end
    g_client:getServerConnection():sendEvent(ADFieldPlanWindowEvent.newRequest(vehicle, request, action, choices))
end

function ADFieldPlanWindowEvent.sendToClient(connection, request, status, key, plan, reason)
    if connection == nil or connection.sendEvent == nil then
        return
    end
    connection:sendEvent(ADFieldPlanWindowEvent.newReply(request, status, key, plan, reason))
end
