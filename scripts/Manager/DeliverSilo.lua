-- ============================================================================================================
-- FarmPilot : DeliverSilo.lua
-- Chargement et livraison : tâche « vider un silo couloir » (30/11).
--
-- Règles :
-- - Tâche dont le « Point de départ » est un silo couloir (t.silo = centre de la zone « x:z ») : la benne va au
--   « Point de chargement » (t.point = marqueur choisi, à SILO_RANGE m au plus du silo ; "" = Auto : point du réseau
--   le plus proche du silo), s'arrête et attend d'être pleine (FULL_SHARE). Elle est remplie par un chargeur en mode
--   Chargeur (chargeuse, télescopique, chargeur frontal) réglé sur ce silo, Vider = Benne (Tasks/LoaderTask.lua).
-- - Pleine : elle livre (Livrer à, comme les autres tâches), puis revient tant que le silo n'est pas vide.
-- - Plusieurs bennes : une seule au point ; les autres s'arrêtent à QUEUE_DIST m du point et attendent qu'il se
--   libère (le chargeur ne les prend pas : fpSiloQueued, LoaderTask.lua).
-- - Silo vide (ou fermé) : plus de besoin, la tâche est finie ; une benne au point part avec ce qu'elle a (plus
--   rien depuis EMPTY_WAIT ms), ou va attendre si elle est presque vide.
-- - Benne arrivée au point : le chargeur réglé sur ce silo (Vider = Benne) qui est arrêté démarre tout seul.
-- - Pas de réservation entre bennes sur un silo (toutes peuvent y aller, la file fait l'ordre).
-- - Journal : lignes [FarmPilot Livraison] « silo … ».
--
-- Branché par : DeliverJobs.lua (needOf, sourceFor, startJob, nextTask, onStop, encode/decode : champs 7 et 8),
-- Gui/DeliverTaskGUI.lua (choix du silo et du point), Tasks/LoaderTask.lua (findCloseTrailer : file exclue),
-- enveloppe de DriveToDestinationTask:update posée ici. Chargé par register.lua après LoaderMode.lua.
-- ============================================================================================================

ADDeliverSilo = {}

ADDeliverSilo.SILO_RANGE = 60      -- m entre le point de chargement et le centre du silo (portée du chargeur)
ADDeliverSilo.QUEUE_DIST = 30      -- m : la benne suivante attend à cette distance du point occupé
ADDeliverSilo.AT_POINT = 12        -- m : benne au point
ADDeliverSilo.FULL_SHARE = 0.97    -- part de remplissage : pleine
ADDeliverSilo.EMPTY_WAIT = 20000   -- ms sans rien de plus dans la benne, silo vide : elle part
ADDeliverSilo.FILL_IDLE = 300000   -- (30/11) ms ; (01/12) plus utilisé : au point à remplir, la benne attend le niveau choisi
ADDeliverSilo.MIN_LITERS = 500     -- L : en dessous, le silo est vide (restes que le godet ne prend pas)

local function log(fmt, ...)
    ADDeliverJobs.log(fmt, ...)
end

local function nameOf(vehicle)
    return vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil and tostring(vehicle.ad.stateModule:getName()) or "?"
end

local function posOf(vehicle)
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    return x, z
end

local function dist(x1, z1, x2, z2)
    return MathUtil.vector2Length(x1 - x2, z1 - z2)
end

-- ------------------------------------------------------------------------------------------------------------
-- Silo et point
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverSilo.keyOf(source)
    return string.format("%.2f:%.2f", source.x, source.z)
end

function ADDeliverSilo.isSiloTask(t)
    return t ~= nil and t.silo ~= nil and t.silo ~= ""
end

-- (30/11) Niveau souhaité « Attendre d'être à x % » : la benne attend au point de chargement (n'importe quel marqueur :
-- attente camions au bord du champ...) d'être remplie à x % (chariots à vis, chargeurs...), même file qu'au silo
function ADDeliverSilo.isFillTask(t)
    return t ~= nil and not ADDeliverSilo.isSiloTask(t) and t.cmp == "=" and t.load ~= nil and t.load ~= ""
end

-- part de remplissage où la benne part : « Attendre d'être à x % » (Niveau souhaité), sinon pleine
function ADDeliverSilo.goShare(t)
    if t ~= nil and t.cmp == "=" and (t.pct or 0) > 0 then
        return math.min(ADDeliverSilo.FULL_SHARE, t.pct / 100)
    end
    return ADDeliverSilo.FULL_SHARE
end

-- tâche où la benne attend au point d'être remplie (silo couloir ou point à remplir)
function ADDeliverSilo.isWaitFillTask(t)
    return ADDeliverSilo.isSiloTask(t) or ADDeliverSilo.isFillTask(t)
end

-- source du silo de la tâche (ADLoaderJob.siloSource), ou nil
function ADDeliverSilo.source(t)
    if not ADDeliverSilo.isSiloTask(t) or ADTriggerManager == nil or ADLoaderJob == nil then
        return nil
    end
    local sx, sz = string.match(t.silo, "^([%-%d%.]+):([%-%d%.]+)$")
    sx, sz = tonumber(sx), tonumber(sz)
    if sx == nil then
        return nil
    end
    for _, silo in pairs(ADTriggerManager.getBunkerSilos()) do
        local s = ADLoaderJob.siloSource(silo)
        if s ~= nil and dist(s.x, s.z, sx, sz) < 1 then
            return s
        end
    end
    return nil
end

function ADDeliverSilo.label(t)
    local s = ADDeliverSilo.source(t)
    if s == nil then
        return g_i18n:getText("gui_fp_deliver_siloMissing")
    end
    return ADLoaderJob.sourceLabel(s, false)
end

-- distance du marqueur au silo, nil si le marqueur n'existe pas
function ADDeliverSilo.markerDistance(name, source)
    local m = name ~= nil and name ~= "" and ADGraphManager:getMapMarkerByName(name) or nil
    local wp = m ~= nil and ADGraphManager:getWayPointById(m.id) or nil
    if wp == nil or source == nil then
        return nil
    end
    return dist(wp.x, wp.z, source.x, source.z)
end

-- point de chargement : id du point du réseau, nom ; nil, raison
function ADDeliverSilo.pointId(t, source)
    source = source or ADDeliverSilo.source(t)
    if source == nil then
        return nil, "silo introuvable"
    end
    if t.point ~= nil and t.point ~= "" then
        local d = ADDeliverSilo.markerDistance(t.point, source)
        if d == nil then
            return nil, "marqueur « " .. t.point .. " » introuvable"
        end
        if d > ADDeliverSilo.SILO_RANGE then
            return nil, string.format("marqueur « %s » à %.0f m du silo (%d m au plus)", t.point, d, ADDeliverSilo.SILO_RANGE)
        end
        local m = ADGraphManager:getMapMarkerByName(t.point)
        return m.id, t.point
    end
    local id = ADLoaderJob.nearestWayPoint(source.x, source.z, ADDeliverSilo.SILO_RANGE)
    if id == nil then
        return nil, string.format("aucun point du réseau à %d m du silo", ADDeliverSilo.SILO_RANGE)
    end
    return id, string.format("silo %s (point %s)", tostring(source.number), tostring(id))
end

-- besoin : silo ouvert avec du produit
function ADDeliverSilo.need(vehicle, t)
    local s = ADDeliverSilo.source(t)
    if s == nil then
        return nil, "silo introuvable"
    end
    if ADLoaderJob.siloClosed(s.silo) then
        return nil, "silo fermé (bâche)"
    end
    if (s.liters or 0) < ADDeliverSilo.MIN_LITERS then
        return nil, "silo vide"
    end
    return { key = nil, entry = nil, why = string.format("silo %s : %.0f L", tostring(s.number), s.liters or 0), source = s }
end

-- ------------------------------------------------------------------------------------------------------------
-- File : un seul au point
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverSilo.occupiedBy(pointId, vehicle)
    for _, v in pairs(AutoDrive.getAllVehicles()) do
        if v ~= vehicle and v.ad ~= nil and v.ad.fpSiloAtPoint == pointId and v.ad.stateModule ~= nil and v.ad.stateModule:isActive() then
            return v
        end
    end
    return nil
end

if DriveToDestinationTask ~= nil and DriveToDestinationTask.update ~= nil then
    local baseUpdate = DriveToDestinationTask.update
    function DriveToDestinationTask:update(dt)
        local pid = self.fpSiloPoint
        if pid ~= nil then
            local v = self.vehicle
            local wp = ADGraphManager:getWayPointById(pid)
            local other = ADDeliverSilo.occupiedBy(pid, v)
            if wp ~= nil and other ~= nil then
                local x, z = posOf(v)
                if dist(x, z, wp.x, wp.z) < ADDeliverSilo.QUEUE_DIST then
                    if not v.ad.fpSiloQueued then
                        log("%s : silo : %s est au point de chargement, attend à %d m", nameOf(v), nameOf(other), ADDeliverSilo.QUEUE_DIST)
                    end
                    v.ad.fpSiloQueued = true
                    v.ad.specialDrivingModule:stopVehicle()
                    v.ad.specialDrivingModule:update(dt)
                    return
                end
            end
            if v.ad.fpSiloQueued then
                log("%s : silo : point de chargement libre, y va", nameOf(v))
            end
            v.ad.fpSiloQueued = nil
        end
        return baseUpdate(self, dt)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Chargeur réglé sur ce silo (Vider = Benne) : démarré s'il est arrêté
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverSilo.startLoader(vehicle, source)
    if AutoDrive.MODE_LOADER == nil or source == nil then
        return
    end
    local farm = vehicle.getOwnerFarmId ~= nil and vehicle:getOwnerFarmId() or nil
    local idle
    for _, v in pairs(AutoDrive.getAllVehicles()) do
        local sm = v.ad ~= nil and v.ad.stateModule or nil
        if sm ~= nil and v ~= vehicle and sm:getMode() == AutoDrive.MODE_LOADER and (farm == nil or v.getOwnerFarmId == nil or v:getOwnerFarmId() == farm) then
            local cfg = ADLoaderJob.getCfg(v)
            if cfg.src == ADLoaderJob.SRC_SILO and cfg.dst == ADLoaderJob.DST_TRAILER and cfg.sx ~= nil and dist(cfg.sx, cfg.sz, source.x, source.z) < 1 then
                if sm:isActive() then
                    return -- un chargeur travaille déjà sur ce silo
                end
                idle = idle or v
            end
        end
    end
    if idle == nil then
        ADDeliverJobs.logOnce(vehicle, "siloLoader", "%s : silo %s : aucun chargeur réglé sur ce silo (mode Chargeur, Vider = Benne)", nameOf(vehicle), tostring(source.number))
        return
    end
    local ok, err = FarmPilotCall(function()
        idle.ad.stateModule:getCurrentMode():start(AutoDrive.USER_PLAYER)
    end)
    log("%s : silo %s : chargeur %s démarré%s", nameOf(vehicle), tostring(source.number), nameOf(idle), ok and "" or (" (ERREUR " .. tostring(err) .. ")"))
end

-- ------------------------------------------------------------------------------------------------------------
-- Départ et remplissage
-- ------------------------------------------------------------------------------------------------------------
-- startJob d'une tâche silo : route jusqu'au point (file à QUEUE_DIST m)
function ADDeliverSilo.startJob(mode, job)
    local vehicle = mode.vehicle
    mode.fpPhase = "siloDrive"
    vehicle.ad.fpSiloPoint = job.loadId
    log("%s : silo : va au point de chargement %s", nameOf(vehicle), tostring(job.loadName))
    local task = DriveToDestinationTask:new(vehicle, job.loadId)
    task.fpSiloPoint = job.loadId
    return task
end

-- nextTask, phase « siloDrive » : arrivé au point, attend d'être remplie
function ADDeliverSilo.arrived(mode)
    mode.fpPhase = "siloFill"
    return DeliverSiloFillTask:new(mode.vehicle, mode.fpJob)
end

-- nextTask, phase « siloFill » : remplie (livre) ou silo vide (part avec ce qu'elle a, ou choisit autre chose)
function ADDeliverSilo.filled(mode, share)
    local vehicle = mode.vehicle
    vehicle.ad.fpSiloPoint = nil
    if share > ADDeliverJobs.LOADED_SHARE then
        mode.fpPhase = "load" -- passe à la livraison
        return true
    end
    log("%s : silo : presque rien dans la benne (%d %%), autre tâche ou attente", nameOf(vehicle), math.floor(share * 100))
    mode.fpPhase = nil
    mode.fpJob = nil
    return false
end

function ADDeliverSilo.onStop(vehicle)
    if vehicle ~= nil and vehicle.ad ~= nil then
        vehicle.ad.fpSiloPoint = nil
        vehicle.ad.fpSiloAtPoint = nil
        vehicle.ad.fpSiloQueued = nil
        vehicle.ad.fpLoaderEnd = nil
    end
end

DeliverSiloFillTask = ADInheritsFrom(AbstractTask)

function DeliverSiloFillTask:new(vehicle, job)
    local o = DeliverSiloFillTask:create()
    o.vehicle = vehicle
    o.job = job
    o.lastLevel = -1
    o.sinceChange = 0
    return o
end

function DeliverSiloFillTask:setUp()
    local v = self.vehicle
    v.ad.fpSiloAtPoint = self.job ~= nil and self.job.loadId or nil
    v.ad.specialDrivingModule:stopVehicle()
    self.trailers = AutoDrive.getAllUnits(v)
    AutoDrive.setTrailerCoverOpen(v, self.trailers, true) -- bâche ouverte : le godet peut vider
    self.fill = self.job ~= nil and ADDeliverSilo.isFillTask(self.job.task)
    if self.fill then
        log("%s : « %s » : attend d'être à %d %%", nameOf(v), tostring(self.job.task.load), math.floor(ADDeliverSilo.goShare(self.job.task) * 100))
        return
    end
    local s = self.job ~= nil and ADDeliverSilo.source(self.job.task) or nil
    log("%s : silo : au point de chargement, attend d'être pleine", nameOf(v))
    ADDeliverSilo.startLoader(v, s)
end

function DeliverSiloFillTask:update(dt)
    local v = self.vehicle
    v.ad.specialDrivingModule:stopVehicle()
    v.ad.specialDrivingModule:update(dt)
    local _, share = ADDeliverJobs.loaded(self.trailers)
    self.share = share
    -- (01/12) le chargeur a fini (source vide, quantité atteinte) : part tout de suite, fin de mission après la livraison
    local done = ADLoaderJob ~= nil and ADLoaderJob.takeDone ~= nil and ADLoaderJob.takeDone(v) or nil
    if done ~= nil then
        v.ad.fpLoaderEnd = true
        if share > ADDeliverJobs.LOADED_SHARE then
            log("%s : chargeur fini (%s), part livrer avec %d %%, puis fin de mission", nameOf(v), tostring(done), math.floor(share * 100))
        else
            log("%s : chargeur fini (%s), benne vide (%d %%) : fin de mission", nameOf(v), tostring(done), math.floor(share * 100))
        end
        return self:finished()
    end
    if share >= ADDeliverSilo.goShare(self.job ~= nil and self.job.task or nil) then
        log("%s : benne remplie (%d %%), part livrer", nameOf(v), math.floor(share * 100))
        return self:finished()
    end
    if math.abs(share - self.lastLevel) > 0.001 then
        self.lastLevel = share
        self.sinceChange = 0
    else
        self.sinceChange = self.sinceChange + dt
    end
    if self.fill then
        -- (01/12) plus de départ au bout de FILL_IDLE : la moissonneuse peut revenir bien plus tard ; part seulement au
        -- niveau choisi ou quand le chargeur a fini (signal plus haut)
        return
    end
    if self.sinceChange >= ADDeliverSilo.EMPTY_WAIT then
        self.sinceChange = 0
        local need, why = ADDeliverSilo.need(v, self.job ~= nil and self.job.task or nil)
        if need == nil then
            log("%s : silo : %s, part avec %d %%", nameOf(v), tostring(why), math.floor(share * 100))
            return self:finished()
        end
    end
end

function DeliverSiloFillTask:abort()
    self.vehicle.ad.fpSiloAtPoint = nil
end

function DeliverSiloFillTask:finished()
    self.vehicle.ad.fpSiloAtPoint = nil
    AutoDrive.setTrailerCoverOpen(self.vehicle, self.trailers, false)
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

function DeliverSiloFillTask:getI18nInfo()
    return "$l10n_fp_deliver_siloFill;" .. string.format(" (%d %%)", math.floor((self.share or 0) * 100))
end
