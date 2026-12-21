-- ============================================================================================================
-- FarmPilot : UnloadCallEvent.lua
-- Événement réseau « appel pour vider » d'une moissonneuse en vidage Manuel (18/12).
--
-- Règle : clic gauche sur le bouton de vidage du HUD (Hud/HudHarvester.lua) -> le serveur note la demande
-- (ADUnloadCall.request, Modes/HarvestUnloadCall.lua) ; c'est le serveur qui attribue les bennes (ADHarvestManager).
--
-- Branché par : HudHarvester.lua (ADUnloadCallEvent.send).
-- ============================================================================================================

ADUnloadCallEvent = {}
ADUnloadCallEvent_mt = Class(ADUnloadCallEvent, Event)

InitEventClass(ADUnloadCallEvent, "ADUnloadCallEvent")

function ADUnloadCallEvent.emptyNew()
    local self = Event.new(ADUnloadCallEvent_mt)
    return self
end

function ADUnloadCallEvent.new(vehicle)
    local self = ADUnloadCallEvent.emptyNew()
    self.vehicle = vehicle
    return self
end

function ADUnloadCallEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObjectId(streamId, NetworkUtil.getObjectId(self.vehicle))
end

function ADUnloadCallEvent:readStream(streamId, connection)
    self.vehicle = NetworkUtil.getObject(NetworkUtil.readNodeObjectId(streamId))
    self:run(connection)
end

function ADUnloadCallEvent:run(connection)
    if self.vehicle == nil or ADUnloadCall == nil or g_server == nil then
        return
    end
    ADUnloadCall.request(self.vehicle)
end

-- client (ou serveur local) -> serveur
function ADUnloadCallEvent.send(vehicle)
    if g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADUnloadCallEvent.new(vehicle))
    end
end
