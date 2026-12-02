-- ============================================================================================================
-- FarmPilot : UnloaderPickEvent.lua
-- Événement réseau « bennes choisies à la main » d'une moissonneuse ou d'une ensileuse (02/12).
--
-- Règle : la fenêtre (Gui/UnloaderPickGUI.lua) envoie la liste entière au serveur (texte « tracteur|remorque,…;… »,
-- voir Modes/UnloaderPick.lua) ; le serveur la pose (ADUnloaderPick.set) puis la renvoie aux clients, qui la posent
-- aussi (affichage de la fenêtre). Le choix des bennes se fait sur le serveur.
--
-- Branché par : UnloaderPickGUI.lua (ADUnloaderPickEvent.send).
-- ============================================================================================================

ADUnloaderPickEvent = {}
ADUnloaderPickEvent_mt = Class(ADUnloaderPickEvent, Event)

InitEventClass(ADUnloaderPickEvent, "ADUnloaderPickEvent")

function ADUnloaderPickEvent.emptyNew()
    local self = Event.new(ADUnloaderPickEvent_mt)
    return self
end

function ADUnloaderPickEvent.new(vehicle, text)
    local self = ADUnloaderPickEvent.emptyNew()
    self.vehicle = vehicle
    self.text = text or ""
    return self
end

function ADUnloaderPickEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObjectId(streamId, NetworkUtil.getObjectId(self.vehicle))
    streamWriteString(streamId, self.text or "")
end

function ADUnloaderPickEvent:readStream(streamId, connection)
    self.vehicle = NetworkUtil.getObject(NetworkUtil.readNodeObjectId(streamId))
    self.text = streamReadString(streamId)
    self:run(connection)
end

function ADUnloaderPickEvent:run(connection)
    if self.vehicle == nil or ADUnloaderPick == nil then
        return
    end
    ADUnloaderPick.set(self.vehicle, self.text)
    if g_server ~= nil and connection ~= nil and not connection:getIsServer() then
        g_server:broadcastEvent(ADUnloaderPickEvent.new(self.vehicle, self.text), nil, connection, self.vehicle)
    end
end

-- client (ou serveur local) -> serveur
function ADUnloaderPickEvent.send(vehicle, text)
    if g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADUnloaderPickEvent.new(vehicle, text))
    end
end
