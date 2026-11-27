-- ============================================================================================================
-- FarmPilot : DeliverJobsEvent.lua
-- Événement réseau « réglages Charger et livrer autonome », envoyé au serveur.
--
-- Fenêtre Gui/DeliverJobsGUI.lua (Valider) : texte codé (DeliverJobs.lua : encode). Le serveur l'enregistre dans
-- l'état du véhicule (StateModuleTrailer.lua : setFpDeliverJobs), qui part ensuite chez les clients.
-- Même forme que TrailerSwapEvent.lua.
-- ============================================================================================================

ADDeliverJobsEvent = {}
ADDeliverJobsEvent_mt = Class(ADDeliverJobsEvent, Event)

InitEventClass(ADDeliverJobsEvent, "ADDeliverJobsEvent")

function ADDeliverJobsEvent.emptyNew()
    local self = Event.new(ADDeliverJobsEvent_mt)
    return self
end

function ADDeliverJobsEvent.new(vehicle, text)
    local self = ADDeliverJobsEvent.emptyNew()
    self.vehicle = vehicle
    self.text = text or ""
    return self
end

function ADDeliverJobsEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObjectId(streamId, NetworkUtil.getObjectId(self.vehicle))
    streamWriteString(streamId, self.text or "")
end

function ADDeliverJobsEvent:readStream(streamId, connection)
    self.vehicle = NetworkUtil.getObject(NetworkUtil.readNodeObjectId(streamId))
    self.text = streamReadString(streamId)
    self:run(connection)
end

-- sur le serveur : réglages enregistrés
function ADDeliverJobsEvent:run(connection)
    if g_server == nil or self.vehicle == nil or self.vehicle.ad == nil or self.vehicle.ad.stateModule == nil
        or self.vehicle.ad.stateModule.setFpDeliverJobs == nil then
        return
    end
    local cfg = ADDeliverJobs.decode(self.text)
    self.vehicle.ad.stateModule:setFpDeliverJobs(ADDeliverJobs.encode(cfg))
    ADDeliverJobs.log("%s : réglages enregistrés, Autonome %s, %d tâche(s), attente %s", tostring(self.vehicle.ad.stateModule:getName()),
        cfg.on and "Oui" or "Non", #cfg.tasks, cfg.wait ~= "" and cfg.wait or "destination de garage")
end

-- client (ou serveur local) -> serveur
function ADDeliverJobsEvent.send(vehicle, text)
    if g_client ~= nil then
        g_client:getServerConnection():sendEvent(ADDeliverJobsEvent.new(vehicle, text))
    end
end
