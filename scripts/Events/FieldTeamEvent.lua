-- ============================================================================================================
-- FarmPilot : FieldTeamEvent.lua
-- Événement réseau « équipe et progression d'un plan du champ », envoyé par le serveur aux clients (17/11/2026).
--
-- Règles :
-- - Pour une clé de plan : chaque morceau de part (nom, part, premier et dernier point, tracteur qui le tient, son
--   nom, point retenu, fini), et l'ordre d'arrivée des tracteurs.
-- - Petit et fréquent : envoyé à chaque changement d'équipe (arrivée, aide, fin de part) et toutes les
--   AutonomousFieldWorkNet.lua PERIOD ms pendant le travail ; au client qui rejoint la partie avec le plan.
-- - Le client met à jour fpWork du plan rangé en mémoire (fpPlan equipe, fenêtre du plan) ; il ne conduit rien.
-- - Écriture et lecture dans le même ordre, mêmes types (aller-retour vérifié hors jeu).
--
-- Branché par : AutonomousFieldWorkNet.lua.
-- ============================================================================================================

ADFieldTeamEvent = {}
ADFieldTeamEvent_mt = Class(ADFieldTeamEvent, Event)

InitEventClass(ADFieldTeamEvent, "ADFieldTeamEvent")

-- ------------------------------------------------------------------------------------------------------------
-- Création
-- ------------------------------------------------------------------------------------------------------------
function ADFieldTeamEvent.emptyNew()
    local self = Event.new(ADFieldTeamEvent_mt)
    return self
end

-- team = { shares = { { sid, part, from, to, owner, ownerName, progress, done }, ... }, order = { uid, ... } }
function ADFieldTeamEvent.new(key, team)
    local self = ADFieldTeamEvent.emptyNew()
    self.key = key
    self.team = team
    return self
end

-- ------------------------------------------------------------------------------------------------------------
-- Réseau
-- ------------------------------------------------------------------------------------------------------------
function ADFieldTeamEvent:writeStream(streamId, connection)
    local team = self.team or {}
    local shares = team.shares or {}
    local order = team.order or {}
    streamWriteString(streamId, tostring(self.key or ""))
    local n = math.min(#shares, 255)
    streamWriteUInt8(streamId, n)
    for i = 1, n do
        local s = shares[i]
        streamWriteString(streamId, tostring(s.sid or ""))
        streamWriteString(streamId, tostring(s.part or ""))
        streamWriteInt32(streamId, math.floor(tonumber(s.from) or 1))
        streamWriteInt32(streamId, math.floor(tonumber(s.to) or 0))
        streamWriteString(streamId, s.owner ~= nil and tostring(s.owner) or "")
        streamWriteString(streamId, s.ownerName ~= nil and tostring(s.ownerName) or "")
        streamWriteInt32(streamId, math.floor(tonumber(s.progress) or 0))
        streamWriteBool(streamId, s.done == true)
    end
    local no = math.min(#order, 255)
    streamWriteUInt8(streamId, no)
    for i = 1, no do
        streamWriteString(streamId, tostring(order[i]))
    end
end

function ADFieldTeamEvent:readStream(streamId, connection)
    self.key = streamReadString(streamId)
    local team = { shares = {}, order = {} }
    local n = streamReadUInt8(streamId)
    for i = 1, n do
        local s = {}
        s.sid = streamReadString(streamId)
        s.part = streamReadString(streamId)
        s.from = streamReadInt32(streamId)
        s.to = streamReadInt32(streamId)
        local owner = streamReadString(streamId)
        local ownerName = streamReadString(streamId)
        local progress = streamReadInt32(streamId)
        s.done = streamReadBool(streamId)
        s.owner = owner ~= "" and owner or nil
        s.ownerName = ownerName ~= "" and ownerName or nil
        s.progress = progress > 0 and progress or nil
        team.shares[i] = s
    end
    local no = streamReadUInt8(streamId)
    for i = 1, no do
        team.order[i] = streamReadString(streamId)
    end
    self.team = team
    self:run(connection)
end

-- ------------------------------------------------------------------------------------------------------------
-- Chez le client : équipe mise à jour
-- ------------------------------------------------------------------------------------------------------------
function ADFieldTeamEvent:run(connection)
    if connection ~= nil and connection.getIsServer ~= nil and not connection:getIsServer() then
        return -- venu d'un client : refusé
    end
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.netApplyTeam ~= nil then
        ADFieldWorkMode.netApplyTeam(self.key, self.team)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Envoi
-- ------------------------------------------------------------------------------------------------------------
-- serveur -> tous les clients (connection nil) ou un seul
function ADFieldTeamEvent.send(key, team, connection)
    if g_server == nil then
        return
    end
    local event = ADFieldTeamEvent.new(key, team)
    if connection ~= nil then
        connection:sendEvent(event)
    else
        g_server:broadcastEvent(event, false)
    end
end
