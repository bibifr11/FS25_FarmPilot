-- ============================================================================================================
-- FarmPilot : FieldPlanEvent.lua
-- Événement réseau « plan du champ », envoyé par le serveur aux clients (17/11/2026).
--
-- Règles :
-- - Le plan est calculé sur le serveur seulement ; les clients reçoivent de quoi l'afficher (fpPlan equipe) : les
--   réglages utiles (champ, sorte d'outil, véhicules avec leur largeur), l'entrée, les fourrières et les points de
--   chaque part (x, z au centimètre, sorte, ligne, drapeaux baisse / levée / recul / invalide).
-- - Le client le range en mémoire (FPPlanStore.put) : il n'écrit jamais FarmPilot_Plans.xml.
-- - Écriture et lecture dans le même ordre, mêmes types (aller-retour vérifié hors jeu).
--
-- Branché par : AutonomousFieldWorkNet.lua (envoi : plan nouveau pour une équipe, client qui rejoint la partie).
-- ============================================================================================================

ADFieldPlanEvent = {}
ADFieldPlanEvent_mt = Class(ADFieldPlanEvent, Event)

InitEventClass(ADFieldPlanEvent, "ADFieldPlanEvent")

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldPlanEvent.KINDS = { "row", "headland", "turn", "link", "entry", "exit" } -- sortes de points codées sur un octet
ADFieldPlanEvent.FLAG_LOWER = 1
ADFieldPlanEvent.FLAG_RAISE = 2
ADFieldPlanEvent.FLAG_REVERSE = 4
ADFieldPlanEvent.FLAG_INVALID = 8
ADFieldPlanEvent.MAX_POINTS = 60000 -- points au plus par part (sécurité)

local KIND_INDEX = {}
for i, k in ipairs(ADFieldPlanEvent.KINDS) do
    KIND_INDEX[k] = i
end

local function cm(v)
    return math.floor((tonumber(v) or 0) * 100 + 0.5) / 100
end

-- ------------------------------------------------------------------------------------------------------------
-- Création
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanEvent.emptyNew()
    local self = Event.new(ADFieldPlanEvent_mt)
    return self
end

-- key, plan (forme rangée), settings
function ADFieldPlanEvent.new(key, plan, settings)
    local self = ADFieldPlanEvent.emptyNew()
    self.key = key
    self.plan = plan
    self.settings = settings
    return self
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils : écriture / lecture (même ordre, mêmes types)
-- ------------------------------------------------------------------------------------------------------------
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

function ADFieldPlanEvent.writeWaypoints(streamId, wps)
    local n = math.min(#wps, ADFieldPlanEvent.MAX_POINTS)
    streamWriteInt32(streamId, n)
    for i = 1, n do
        local w = wps[i]
        streamWriteInt32(streamId, math.floor((w.x or 0) * 100 + 0.5))
        streamWriteInt32(streamId, math.floor((w.z or 0) * 100 + 0.5))
        local k = KIND_INDEX[w.kind or "row"]
        streamWriteUInt8(streamId, k or 0)
        if k == nil then
            streamWriteString(streamId, tostring(w.kind))
        end
        local flags = 0
        if w.lower then flags = flags + ADFieldPlanEvent.FLAG_LOWER end
        if w.raise then flags = flags + ADFieldPlanEvent.FLAG_RAISE end
        if w.reverse then flags = flags + ADFieldPlanEvent.FLAG_REVERSE end
        if w.invalid then flags = flags + ADFieldPlanEvent.FLAG_INVALID end
        streamWriteUInt8(streamId, flags)
        streamWriteInt32(streamId, tonumber(w.row) ~= nil and math.floor(w.row) or -1)
    end
end

function ADFieldPlanEvent.readWaypoints(streamId)
    local n = streamReadInt32(streamId)
    local wps = {}
    for i = 1, math.max(0, n) do
        local x = streamReadInt32(streamId) / 100
        local z = streamReadInt32(streamId) / 100
        local k = streamReadUInt8(streamId)
        local kind = ADFieldPlanEvent.KINDS[k]
        if kind == nil then
            kind = streamReadString(streamId)
        end
        local flags = streamReadUInt8(streamId)
        local row = streamReadInt32(streamId)
        local w = { x = x, z = z, kind = kind, lower = bit32.band(flags, ADFieldPlanEvent.FLAG_LOWER) ~= 0,
            raise = bit32.band(flags, ADFieldPlanEvent.FLAG_RAISE) ~= 0, reverse = bit32.band(flags, ADFieldPlanEvent.FLAG_REVERSE) ~= 0 }
        if bit32.band(flags, ADFieldPlanEvent.FLAG_INVALID) ~= 0 then
            w.invalid = true
        end
        if row >= 0 then
            w.row = row
        end
        wps[i] = w
    end
    return wps
end

local function sortedIds(t)
    local ids = {}
    for id, _ in pairs(t or {}) do
        ids[#ids + 1] = tostring(id)
    end
    table.sort(ids)
    return ids
end

-- ------------------------------------------------------------------------------------------------------------
-- Réseau
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanEvent:writeStream(streamId, connection)
    local s = self.settings or {}
    local plan = self.plan or {}
    streamWriteString(streamId, tostring(self.key or ""))
    streamWriteString(streamId, tostring(s.fieldId or ""))
    streamWriteString(streamId, tostring(s.kind or ""))
    streamWriteString(streamId, tostring(s.toolLabel or ""))
    local vehicles = s.vehicles or {}
    streamWriteUInt8(streamId, math.min(#vehicles, 255))
    for i = 1, math.min(#vehicles, 255) do
        local v = vehicles[i]
        streamWriteString(streamId, tostring(v.id or ""))
        streamWriteFloat32(streamId, tonumber(v.width) or 0)
        streamWriteFloat32(streamId, tonumber(v.offsetX) or 0)
    end
    local entry = plan.entry or s.entry
    streamWriteBool(streamId, entry ~= nil)
    if entry ~= nil then
        writePoints(streamId, { entry })
    end
    streamWriteString(streamId, tostring(plan.hash or ""))
    streamWriteFloat32(streamId, tonumber(plan.angle) or 0)
    local headlands = plan.headlands or {}
    streamWriteUInt8(streamId, math.min(#headlands, 255))
    for i = 1, math.min(#headlands, 255) do
        writePoints(streamId, headlands[i])
    end
    local ids = sortedIds(plan.perVehicle)
    streamWriteUInt8(streamId, math.min(#ids, 255))
    for i = 1, math.min(#ids, 255) do
        local pv = plan.perVehicle[ids[i]]
        streamWriteString(streamId, ids[i])
        streamWriteFloat32(streamId, tonumber(pv.width) or 0)
        ADFieldPlanEvent.writeWaypoints(streamId, pv.waypoints or {})
    end
    streamWriteUInt8(streamId, math.max(0, math.min(255, math.floor(tonumber(plan.genVersion) or 0)))) -- (19/11) version du générateur
end

function ADFieldPlanEvent:readStream(streamId, connection)
    self.key = streamReadString(streamId)
    local s = { fieldId = streamReadString(streamId), kind = streamReadString(streamId), toolLabel = streamReadString(streamId), vehicles = {} }
    local nv = streamReadUInt8(streamId)
    for i = 1, nv do
        local id = streamReadString(streamId)
        local width = cm(streamReadFloat32(streamId))
        local offsetX = cm(streamReadFloat32(streamId))
        s.vehicles[i] = { id = id, width = width, offsetX = offsetX }
    end
    local plan = { perVehicle = {}, headlands = {} }
    if streamReadBool(streamId) then
        plan.entry = readPoints(streamId)[1]
        s.entry = plan.entry
    end
    plan.hash = streamReadString(streamId)
    plan.angle = cm(streamReadFloat32(streamId))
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
    local gv = streamReadUInt8(streamId)
    plan.genVersion = gv > 0 and gv or nil
    plan.version = 1
    plan.warnings = {}
    self.plan = plan
    self.settings = s
    self:run(connection)
end

-- ------------------------------------------------------------------------------------------------------------
-- Chez le client : plan rangé en mémoire
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanEvent:run(connection)
    if connection ~= nil and connection.getIsServer ~= nil and not connection:getIsServer() then
        return -- venu d'un client : refusé (seul le serveur envoie les plans)
    end
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.netApplyPlan ~= nil then
        ADFieldWorkMode.netApplyPlan(self.key, self.plan, self.settings)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Envoi
-- ------------------------------------------------------------------------------------------------------------
-- serveur -> tous les clients (connection nil) ou un seul
function ADFieldPlanEvent.send(key, plan, settings, connection)
    if g_server == nil then
        return
    end
    local event = ADFieldPlanEvent.new(key, plan, settings)
    if connection ~= nil then
        connection:sendEvent(event)
    else
        g_server:broadcastEvent(event, false)
    end
end
