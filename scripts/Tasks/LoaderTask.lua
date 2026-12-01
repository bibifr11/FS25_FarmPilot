-- ============================================================================================================
-- FarmPilot : LoaderTask.lua
-- Tâche du mode « Chargeur » (16/11) : prendre dans la source choisie et vider dans une benne ou au point choisi.
--
-- Base : UnloadBGATask (tâche chargeur d'origine d'AutoDrive : bras, godet, rangées du silo, approche de la benne
-- ou du point). Ce fichier en fait un fils et change seulement :
-- - la source : celle du HUD (silo couloir ou tas au sol), pas le silo le plus proche ; produit fermenté ou non ;
-- - la benne : toute benne arrêtée à moins de TRAILER_RANGE m de la source qui prend le produit, conduite par
--   FarmPilot, garée attelée ou dételée ; la plus proche du chargeur ;
-- - le point de vidage : celui du HUD ; à plus de DIRECT_RANGE m de la source, la tâche s'arrête godet en position
--   route (fpLeave « toPoint » / « toSource ») et le mode fait le trajet par le réseau ;
-- - la fin : quantité vidée atteinte, ou source vide (fpDone) ; plus de message d'erreur « pas de silo » ;
-- - les bras : cherchés aussi sur le chargeur frontal attelé au tracteur (pas seulement tracteur et godet).
--
-- Branché par : Modes/LoaderMode.lua, register.lua (après UnloadBGATask.lua et LoaderJob.lua).
-- ============================================================================================================

LoaderTask = ADInheritsFrom(UnloadBGATask)

local function log(fmt, ...)
    ADLoaderJob.log(fmt, ...)
end

local function nameOf(v)
    return v ~= nil and v.ad ~= nil and v.ad.stateModule ~= nil and tostring(v.ad.stateModule:getName()) or "?"
end

-- source : ADLoaderJob.siloSource / heapSource ; job : vehicle.ad.fpLoaderJob ; atPoint : la tâche démarre au point
-- de vidage (arrivée par la route, godet plein)
function LoaderTask:new(vehicle, source, job, atPoint)
    local o = LoaderTask:create()
    o.vehicle = vehicle
    o.fpSource = source
    o.fpJob = job
    o.fpAtPoint = atPoint == true
    o.fpLoader = true
-- [FP-DEBUT Chargeur-fourche-sol 1.4.2.8]
    o.taskType = "LoaderTask" -- pas de « conduite douce » (UtilFuncsSmoothDrive) : elle ne voit pas le sens de marche
-- [FP-FIN Chargeur-fourche-sol 1.4.2.8]
    return o
end

-- ------------------------------------------------------------------------------------------------------------
-- Source, point, benne
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:getTargetBunker()
    return self.fpSource ~= nil and self.fpSource.bunker or nil
end

function LoaderTask:getTargetUnloadPoint()
    local cfg = ADLoaderJob.getCfg(self.vehicle)
    if cfg.dst ~= ADLoaderJob.DST_POINT or self.shovel == nil then
        return nil -- (godet pas encore trouvé : getCurrentStates d'origine lit son produit)
    end
    return ADLoaderJob.findPoint(cfg.px, cfg.pz)
end

function LoaderTask:pointFar()
    local t = self.targetUnloadTrigger
    if t == nil or self.fpSource == nil then
        return false
    end
    local x, _, z = ADTriggerManager.getTriggerPos(t)
    return MathUtil.vector2Length(x - self.fpSource.x, z - self.fpSource.z) > ADLoaderJob.DIRECT_RANGE
end

local function rootOf(o)
    if o ~= nil and o.getRootVehicle ~= nil then
        local ok, r = pcall(o.getRootVehicle, o)
        if ok and r ~= nil then
            return r
        end
    end
    return o
end

local function stopped(v)
    return v ~= nil and math.abs(v.lastSpeedReal or 0) < 0.0004
end

-- (22/11) benne à l'arrêt depuis STOP_TIME ms (comme AutoDrive d'origine) : pas une benne arrêtée un instant
ADLoaderJob.STOP_TIME = 3000

function LoaderTask:stoppedLong(v)
    self.fpStopSince = self.fpStopSince or {}
    if not stopped(v) then
        self.fpStopSince[v] = nil
        return false
    end
    local now = g_time or 0
    if self.fpStopSince[v] == nil then
        self.fpStopSince[v] = now
    end
    return now - self.fpStopSince[v] >= ADLoaderJob.STOP_TIME
end

-- benne arrêtée près de la source qui prend le produit ; renvoie benne, chauffeur FarmPilot (ou nil)
function LoaderTask:findCloseTrailer()
    self.fpTrailerRoot = nil
    if self.fpSource == nil then
        return nil
    end
    local ft = self.shovel ~= nil and self.shovel.getFillUnitFillType ~= nil and self.shovel:getFillUnitFillType(1) or 0
    if ft == nil or ft <= 0 then
        ft = self.fpSource.fillType or 0
    end
    local vx, _, vz = getWorldTranslation(self.vehicle.components[1].node)
    local best, bestRoot, bestD = nil, nil, math.huge
    for _, v in pairs(AutoDrive.getAllVehicles()) do
        if v ~= self.vehicle and v.spec_trailer ~= nil and v.spec_fillUnit ~= nil and rootOf(v) ~= self.vehicle then
            local tx, _, tz = getWorldTranslation(v.components[1].node)
            local root = rootOf(v)
            if MathUtil.vector2Length(tx - self.fpSource.x, tz - self.fpSource.z) <= ADLoaderJob.TRAILER_RANGE and self:stoppedLong(root)
                and not (root.ad ~= nil and root.ad.fpSiloQueued) -- (30/11) benne en file d'attente d'un silo couloir (DeliverSilo.lua) : pas encore
                and not (root.ad ~= nil and root.ad.trailerModule ~= nil and root.ad.trailerModule.isActiveAtTrigger ~= nil and root.ad.trailerModule:isActiveAtTrigger()) then
                local free = 0
                for i = 1, #v.spec_fillUnit.fillUnits do
                    if ft <= 0 or v:getFillUnitSupportsFillType(i, ft) then
                        free = free + v:getFillUnitFreeCapacity(i, ft > 0 and ft or nil)
                    end
                end
                local d = MathUtil.vector2Length(tx - vx, tz - vz)
                if free >= 10 and d < bestD then
                    best, bestRoot, bestD = v, root, d
                end
            end
        end
    end
    if best == nil then
        return nil
    end
    self.fpTrailerRoot = bestRoot
    local driver = bestRoot ~= best and bestRoot.ad ~= nil and bestRoot.ad.noMovementTimer ~= nil and bestRoot or nil
    if self.fpLastTrailer ~= best then
        self.fpLastTrailer = best
        log("%s : benne trouvee « %s » (%s) a %.0f m", nameOf(self.vehicle), tostring(best.getName ~= nil and best:getName() or "?"),
            driver ~= nil and "avec chauffeur" or "garee", bestD)
    end
    return best, driver
end

function LoaderTask:checkCurrentTrailerStillValid()
    if self.targetTrailer == nil then
        return false
    end
    local root = self.fpTrailerRoot or rootOf(self.targetTrailer)
    local _, _, _, free = AutoDrive.getObjectNonFuelFillLevels(self.targetTrailer)
    return stopped(root) and (free or 0) >= 1
end

function LoaderTask:checkIfPossibleToRestart()
    if self.targetTrailer == nil then
        self.targetTrailer, self.targetDriver = self:findCloseTrailer()
        -- [FP-DEBUT BGA-benne-nil 1.4.2.0]
        -- pas de benne : valeurs 0 sans appel (evite le spam « object == nil » dans log.txt)
        local _, _, _, free = 0, 0, false, 0
        if self.targetTrailer ~= nil then
            _, _, _, free = AutoDrive.getObjectNonFuelFillLevels(self.targetTrailer)
        end
        -- [FP-FIN BGA-benne-nil 1.4.2.0]
        self.trailerLeftCapacity = free
    end
    if self.targetUnloadTrigger == nil then
        self.targetUnloadTrigger = self:getTargetUnloadPoint()
    end
    if self.unloadToTrigger then
        return self.targetUnloadTrigger ~= nil and self.targetUnloadTriggerFree
    end
    return self.targetTrailer ~= nil and (self.trailerLeftCapacity or 0) >= 1
end

-- benne FarmPilot servie par un chargeur : elle ne part pas à moitié pleine entre deux godets (Addon/SiloEmpty.lua)
ADLoaderJob.SERVED_TIME = 120000 -- ms sans godet vidé dedans : plus servie

function ADLoaderJob.isServed(vehicle)
    return vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpLoaderServedUntil ~= nil and (g_time or 0) < vehicle.ad.fpLoaderServedUntil
end

function LoaderTask:markServed(on)
    local root = self.fpTrailerRoot
    if root ~= nil and root.ad ~= nil then
        root.ad.fpLoaderServedUntil = on and ((g_time or 0) + ADLoaderJob.SERVED_TIME) or nil
    end
end

-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
-- (29/11) Fourche à grappin (Albutt...) : tout axe de l'outil autre que bras, rallonge, godet = grappin.
-- Ouvert pendant le travail, refermé à la fin. Fermé = sa position la 1re fois qu'on le voit (gardée sur l'outil) ;
-- ouvert = la butée la plus loin de cette position.
-- Remplissage : arrêt à 98 % comme avant, ou dès STALL_MIN si le godet ne se remplit plus pendant STALL_TIME.
-- Benne : cherchée toutes les SEARCH_TIME ms tant qu'il n'en a pas, avant de vider (avant : seulement au départ).
-- ------------------------------------------------------------------------------------------------------------
ADLoaderJob.STALL_MIN = 0.40
ADLoaderJob.STALL_TIME = 3000
ADLoaderJob.SEARCH_TIME = 250

local GRAB_SKIP = { AXIS_FRONTLOADER_ARM = true, AXIS_FRONTLOADER_ARM2 = true, AXIS_FRONTLOADER_TOOL = true }

function LoaderTask:findGrabs()
    self.fpGrabs = {}
    local o = self.shovel
    local tools = o ~= nil and o.spec_cylindered ~= nil and o.spec_cylindered.movingTools or nil
    if tools == nil then
        return
    end
    o.fpLoaderGrabClosed = o.fpLoaderGrabClosed or {}
    for _, t in pairs(tools) do
-- [FP-DEBUT Chargeur-fourche2 1.4.2.3]
        -- axe sans nom accepté ; AXIS_FRONTLOADER_TOOL de l'outil = grappin s'il n'est pas l'axe qui bascule le godet
        local skip = t.axis ~= nil and GRAB_SKIP[t.axis] and not (t.axis == "AXIS_FRONTLOADER_TOOL" and t ~= self.shovelRotator)
        if t.node ~= nil and not skip then
-- [FP-FIN Chargeur-fourche2 1.4.2.3]
            local g = { owner = o, tool = t }
            if t.rotMin ~= nil and t.rotMax ~= nil and t.rotMax > t.rotMin and t.rotSpeed ~= nil and t.curRot ~= nil then
                g.rot, g.axis, g.min, g.max, g.speed, g.values = true, t.rotationAxis or 1, t.rotMin, t.rotMax, math.abs(t.rotSpeed), t.curRot
            elseif t.transMin ~= nil and t.transMax ~= nil and t.transMax > t.transMin and t.transSpeed ~= nil and t.curTrans ~= nil then
                g.rot, g.axis, g.min, g.max, g.speed, g.values = false, t.translationAxis or 1, t.transMin, t.transMax, math.abs(t.transSpeed), t.curTrans
            end
            if g.axis ~= nil and g.values[g.axis] ~= nil and g.speed > 0 then
                local closed = o.fpLoaderGrabClosed[t]
                if closed == nil then
                    closed = g.values[g.axis]
                    o.fpLoaderGrabClosed[t] = closed
                end
                g.closed = closed
                g.open = math.abs(g.max - closed) >= math.abs(closed - g.min) and g.max or g.min
                self.fpGrabs[#self.fpGrabs + 1] = g
                log("%s : grappin « %s » (ferme %.2f, ouvert %.2f)", nameOf(self.vehicle), tostring(t.axis), g.closed, g.open)
            end
        end
    end
end

-- grappin vers target ; instant = tout de suite (fin du travail)
local function steerGrab(g, target, dt, instant)
    local cur = g.values[g.axis]
    if cur == target then
        return
    end
    local step = instant and math.huge or g.speed * dt
    if math.abs(target - cur) <= step then
        cur = target
    else
        cur = cur + (target > cur and step or -step)
    end
    g.values[g.axis] = math.min(math.max(cur, g.min), g.max)
    local t = g.tool
    if g.rot then
        setRotation(t.node, unpack(t.curRot))
    else
        setTranslation(t.node, unpack(t.curTrans))
    end
    pcall(SpecializationUtil.raiseEvent, g.owner, "onMovingToolChanged", t, g.speed, dt)
    if Cylindered ~= nil and Cylindered.setDirty ~= nil then
        pcall(Cylindered.setDirty, g.owner, t)
    end
    if g.owner.raiseDirtyFlags ~= nil and g.owner.spec_cylindered ~= nil then
        g.owner:raiseDirtyFlags(g.owner.spec_cylindered.cylinderedDirtyFlag)
    end
end

function LoaderTask:moveGrabs(open, dt, instant)
    for _, g in ipairs(self.fpGrabs or {}) do
        steerGrab(g, open and g.open or g.closed, dt or 16, instant)
    end
end

-- arrêt du remplissage : plein, ou au moins STALL_MIN et plus rien n'entre depuis STALL_TIME
function LoaderTask:checkForStopLoading()
    local level = self.shovelFillLevel or 0
    if level >= 0.98 then
        self.fpFillLast = nil
        return true
    end
    if level < ADLoaderJob.STALL_MIN then
        self.fpFillLast = nil
        return false
    end
    local now = g_time or 0
    if self.fpFillLast == nil or level > self.fpFillLast + 0.005 then
        self.fpFillLast, self.fpFillSince = level, now
        return false
    end
    if now - self.fpFillSince >= ADLoaderJob.STALL_TIME then
        log("%s : godet a %d %%, ne se remplit plus : part vider", nameOf(self.vehicle), math.floor(level * 100 + 0.5))
        self.fpFillLast = nil
        return true
    end
    return false
end

-- benne pas encore trouvée : la chercher (sinon il restait arrêté godet plein)
function LoaderTask:searchTrailer()
    if self.unloadToTrigger or self.targetTrailer ~= nil then
        return
    end
    local now = g_time or 0
    if self.fpNextSearch ~= nil and now < self.fpNextSearch then
        return
    end
    self.fpNextSearch = now + ADLoaderJob.SEARCH_TIME
    self.targetTrailer, self.targetDriver = self:findCloseTrailer()
    if self.targetTrailer ~= nil then
        local _, _, _, free = AutoDrive.getObjectNonFuelFillLevels(self.targetTrailer)
        self.trailerLeftCapacity = free or 0
    end
end
-- [FP-FIN Chargeur-fourche 1.4.2.2]

-- ------------------------------------------------------------------------------------------------------------
-- Bras et godet : aussi sur le chargeur frontal (tracteur -> chargeur -> godet)
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:getVehicleShovel()
    UnloadBGATask.getVehicleShovel(self)
    if self.shovel == nil then
        return
    end
    local objects = { self.vehicle }
    for _, impl in pairs(AutoDrive.getAllImplements(self.vehicle, true)) do
        objects[#objects + 1] = impl
    end
    for _, o in ipairs(objects) do
        local tools = o.spec_cylindered ~= nil and o.spec_cylindered.movingTools or nil
        for _, axis in pairs(tools or {}) do
            if axis.axis == "AXIS_FRONTLOADER_ARM" and self.armMain == nil then
                self.armMain = axis
            elseif axis.axis == "AXIS_FRONTLOADER_ARM2" and self.armExtender == nil then
                self.armExtender = axis
            elseif axis.axis == "AXIS_FRONTLOADER_TOOL" and self.shovelRotator == nil then
                self.shovelRotator = axis
            end
        end
    end
    log("%s : godet « %s », bras %s, rallonge %s, godet %s", nameOf(self.vehicle), tostring(self.shovel.getName ~= nil and self.shovel:getName() or "?"),
        tostring(self.armMain ~= nil), tostring(self.armExtender ~= nil), tostring(self.shovelRotator ~= nil))
-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
-- [FP-DEBUT Chargeur-fourche2 1.4.2.3]
    self:fixRotator()
    self:logShovelAxes()
-- [FP-FIN Chargeur-fourche2 1.4.2.3]
    self:findGrabs()
-- [FP-FIN Chargeur-fourche 1.4.2.2]
end

-- [FP-DEBUT Chargeur-fourche2 1.4.2.3]
-- (29/11) Fourche Albutt : grappin pas trouvé en 1.4.2.2, et godet plein à 100 % sans arrêt.
-- - Basculement : si le chargeur a son axe AXIS_FRONTLOADER_TOOL et l'outil aussi, celui du chargeur bascule le
--   godet (UnloadBGATask prenait celui de l'outil, qui peut être le grappin) ; celui de l'outil devient le grappin.
-- - Log de tous les axes de l'outil et du chargeur (une fois par outil), et de la partie repliable.
-- - Partie repliable de l'outil (spec_foldable) : dépliée pendant le travail.
-- - Remplissage lu par réserve (fillUnit) : la plus pleine compte ; litres sans doublon.
-- - Log de chaque étape (état, action, godet %).
local function axesOf(o)
    return o ~= nil and o.spec_cylindered ~= nil and o.spec_cylindered.movingTools or {}
end

function LoaderTask:fixRotator()
    local vehicleTool = nil
    for _, t in pairs(axesOf(self.vehicle)) do
        if t.axis == "AXIS_FRONTLOADER_TOOL" then
            vehicleTool = t
        end
    end
    if vehicleTool == nil or self.shovelRotator == vehicleTool then
        return
    end
    for _, t in pairs(axesOf(self.shovel)) do
        if t == self.shovelRotator then
            log("%s : basculement du godet par le chargeur, l'axe de l'outil devient le grappin", nameOf(self.vehicle))
            self.shovelRotator = vehicleTool
            return
        end
    end
end

function LoaderTask:logShovelAxes()
    local o = self.shovel
    if o == nil or o.fpLoaderAxesLogged then
        return
    end
    o.fpLoaderAxesLogged = true
    local function dump(who, obj)
        for i, t in pairs(axesOf(obj)) do
            log("%s : axe %s n°%s « %s » rot %s..%s (cur %s, axe %s) trans %s..%s, %s", nameOf(self.vehicle), who, tostring(i), tostring(t.axis),
                tostring(t.rotMin), tostring(t.rotMax), tostring(t.curRot ~= nil and t.curRot[t.rotationAxis or 1] or nil), tostring(t.rotationAxis),
                tostring(t.transMin), tostring(t.transMax), t == self.shovelRotator and "bascule" or (t == self.armMain and "bras" or ""))
        end
    end
    dump("chargeur", self.vehicle)
    dump("outil", o)
    local f = o.spec_foldable
    log("%s : outil repliable %s (parties %s, deplie %s)", nameOf(self.vehicle), tostring(f ~= nil), tostring(f ~= nil and f.foldingParts ~= nil and #f.foldingParts or 0),
        tostring(o.getIsUnfolded ~= nil and o:getIsUnfolded() or "?"))
    for i, node in pairs(o.spec_shovel ~= nil and o.spec_shovel.shovelNodes or {}) do
        local u = node.fillUnitIndex
        log("%s : godet noeud %d reserve %s : %.0f / %.0f L", nameOf(self.vehicle), i, tostring(u), o:getFillUnitFillLevel(u) or 0, o:getFillUnitCapacity(u) or 0)
    end
end

-- partie repliable : dépliée au travail
function LoaderTask:unfoldTool()
    local o = self.shovel
    local f = o ~= nil and o.spec_foldable or nil
    if f == nil or f.foldingParts == nil or #f.foldingParts == 0 or o.getIsUnfolded == nil or o:getIsUnfolded() then
        return
    end
    if o.getFoldAnimTime ~= nil and o.setFoldState ~= nil and not self.fpUnfoldAsked then
        self.fpUnfoldAsked = true
        log("%s : deplie l'outil", nameOf(self.vehicle))
        pcall(o.setFoldState, o, f.turnOnFoldDirection or -1, false)
    end
end

-- remplissage : réserve la plus pleine (une réserve partagée par plusieurs noeuds comptée une fois)
function LoaderTask:getShovelFillLevel()
    local ratio = UnloadBGATask.getShovelFillLevel(self)
    local o = self.shovel
    if o == nil or o.spec_shovel == nil then
        return ratio
    end
    local seen, best, liters = {}, 0, 0
    for _, node in pairs(o.spec_shovel.shovelNodes) do
        local u = node.fillUnitIndex
        if u ~= nil and not seen[u] then
            seen[u] = true
            local l, c = o:getFillUnitFillLevel(u) or 0, o:getFillUnitCapacity(u) or 0
            liters = liters + l
            if c > 0 then
                best = math.max(best, l / c)
            end
        end
    end
    self.shovelFilledCapacity = liters
    return best
end

function LoaderTask:logStep()
    if self.fpLogState ~= self.state or self.fpLogAction ~= self.action then
        self.fpLogState, self.fpLogAction = self.state, self.action
        log("%s : etape etat %s action %s, godet %d %% (%s), benne %s", nameOf(self.vehicle), tostring(self.state), tostring(self.action),
            math.floor((self.shovelFillLevel or 0) * 100 + 0.5), ADLoaderJob.litersText(self.shovelFilledCapacity or 0), tostring(self.targetTrailer ~= nil))
    end
end
-- [FP-FIN Chargeur-fourche2 1.4.2.3]

-- ------------------------------------------------------------------------------------------------------------
-- Départ
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:initializeBGA()
    UnloadBGATask.initializeBGA(self)
    if self.state == self.STATE_IDLE then
        return
    end
    local cfg = ADLoaderJob.getCfg(self.vehicle)
    self.unloadToTrigger = cfg.dst == ADLoaderJob.DST_POINT
    self.targetUnloadTrigger = self:getTargetUnloadPoint()
    self.fpFillTypes = self.fpSource.kind == ADLoaderJob.SRC_SILO and ADLoaderJob.siloFillTypes(self.fpSource.silo) or { self.fpSource.fillType }
    self.action = self.ACTION_DRIVETOSILO_COMMON_POINT
    self.shovelFillLevel = self:getShovelFillLevel()
    self:getCurrentStates()
    if self:checkForUnloadCondition() then
        self.action = self.ACTION_DRIVETOUNLOAD
    end
    log("%s : chargeur pret, vide %s, deja vide %s / %s%s", nameOf(self.vehicle), self.unloadToTrigger and "au point" or "en benne",
        ADLoaderJob.litersText(self.fpJob.done), cfg.qty > 0 and ADLoaderJob.litersText(cfg.qty) or "tout", self.fpAtPoint and " (arrive au point)" or "")
end

-- ------------------------------------------------------------------------------------------------------------
-- Rangées : tous les produits de la source (ensilage fermenté ou non)
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:checkForFillLevelInCurrentRow()
    local bunker = self.targetBunker
    local saved = bunker.outputFillType
    local total = 0
    for _, ft in ipairs(self.fpFillTypes or { saved }) do
        bunker.outputFillType = ft
        local ok, l = pcall(UnloadBGATask.checkForFillLevelInCurrentRow, self)
        if ok and type(l) == "number" then
            total = total + l
        end
    end
    bunker.outputFillType = saved
    return total
end

-- toutes les rangées vides : source vide, fin du travail (pas d'arrêt en erreur)
function LoaderTask:setShovelOffsetToNonEmptyRow()
    local level = self:checkForFillLevelInCurrentRow()
-- [FP-DEBUT Chargeur-conduite 1.4.2.4]
    log("%s : silo, rangee %s/%s : %s", nameOf(self.vehicle), tostring(self.shovelOffsetCounter), tostring(self.highestShovelOffsetCounter), ADLoaderJob.litersText(level))
-- [FP-FIN Chargeur-conduite 1.4.2.4]

    local iterations = self.highestShovelOffsetCounter + 1
    while level == 0 and iterations >= 0 do
        iterations = iterations - 1
        if self.shovelOffsetCounter > self.highestShovelOffsetCounter then
            self.shovelOffsetCounter = 0
        else
            self.shovelOffsetCounter = self.shovelOffsetCounter + 1
        end
        level = self:checkForFillLevelInCurrentRow()
    end
    if level == 0 and iterations < 0 then
        log("%s : source vide, fin du travail (%s vides)", nameOf(self.vehicle), ADLoaderJob.litersText(self.fpJob.done))
        self:finishJob("gui_ad_loader_doneEmpty")
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Quantité et fin
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:quantityReached()
    local cfg = ADLoaderJob.getCfg(self.vehicle)
    return cfg.qty > 0 and (self.fpJob.done or 0) >= cfg.qty
end

function LoaderTask:finishJob(key)
    if self.fpDone then
        return
    end
    self.fpDone = true
    self.fpDoneKey = key
    self:markServed(false) -- la benne peut repartir avec ce qu'elle a
-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
    self:moveGrabs(false, nil, true) -- grappin refermé
-- [FP-FIN Chargeur-fourche 1.4.2.2]
    if self.shovel ~= nil and self.shovel.setDischargeState ~= nil then
        self.shovel:setDischargeState(Dischargeable.DISCHARGE_STATE_OFF, true)
    end
    self.state = self.STATE_IDLE
    self:finished()
end

-- litres vidés : baisse du godet pendant le vidage
function LoaderTask:countUnloaded()
    local liters = self.shovelFilledCapacity or 0
    if self.fpLastLiters ~= nil and liters < self.fpLastLiters and self.action ~= nil and self.action >= self.ACTION_DRIVETOUNLOAD_INIT then
        self.fpJob.done = (self.fpJob.done or 0) + (self.fpLastLiters - liters)
    end
    self.fpLastLiters = liters
end

-- quitte la tâche godet en position route, pour un trajet par le réseau (le mode le fait)
function LoaderTask:leaveByRoad(dt, where)
    self.shovelTarget = self.SHOVELSTATE_TRANSPORT
    if self.shovelState ~= self.shovelTarget then
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        return
    end
    log("%s : part par la route vers %s (godet %s)", nameOf(self.vehicle), where == "toPoint" and "le point de vidage" or "la source",
        ADLoaderJob.litersText(self.shovelFilledCapacity))
    self.fpLeave = where
    self.state = self.STATE_IDLE
    self:finished()
end

function LoaderTask:driveToSiloCommonPoint(dt)
    if self:quantityReached() and (self.shovelFillLevel or 0) <= 0.01 then
        log("%s : quantite videe (%s), fin du travail", nameOf(self.vehicle), ADLoaderJob.litersText(self.fpJob.done))
        self:finishJob("gui_ad_loader_doneQty")
        return
    end
    if self.fpAtPoint then
        return self:leaveByRoad(dt, "toSource")
    end
-- [FP-DEBUT Chargeur-conduite 1.4.2.4]
-- [FP-DEBUT Chargeur-direction 1.4.2.6]
    -- (29/11) « marche avant seulement » enlevée : dans le box il doit pouvoir reculer (capture de Fabien 09h54)
-- [FP-FIN Chargeur-direction 1.4.2.6]
-- [FP-FIN Chargeur-conduite 1.4.2.4]
-- [FP-DEBUT Chargeur-fourche-sol 1.4.2.8]
    -- fourche d'abord en bas, puis il avance (avant : il avançait pendant qu'elle redescendait de 6 m)
    self.shovelTarget = self.SHOVELSTATE_LOW
    if self.shovelState ~= self.shovelTarget then
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        return
    end
-- [FP-FIN Chargeur-fourche-sol 1.4.2.8]
    return UnloadBGATask.driveToSiloCommonPoint(self, dt)
end

function LoaderTask:driveToBGAUnloadInit(dt)
    if self.unloadToTrigger and not self.fpAtPoint and self:pointFar() then
        return self:leaveByRoad(dt, "toPoint")
    end
-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
    self:searchTrailer()
-- [FP-FIN Chargeur-fourche 1.4.2.2]
-- [FP-DEBUT Chargeur-benne-manoeuvre 1.4.8.5] benne trouvée : la manoeuvre vers la benne part d'ici (plus de trajet
-- vers un point de départ avec les manoeuvres d'origine)
    if not self.unloadToTrigger and self.targetTrailer ~= nil and self.fpTrailerLine ~= nil and self:fpTrailerLine() ~= nil then
        self.fpTrPhase = nil
        self.fpTrTurned = nil
        self.fpTrWide = nil
        self.fpTrRecN = nil
        self.fpTrHoldUntil = nil
        self.fpTrGiveUpLogged = nil
        self.fpForkInLogged = nil
        self.action = self.ACTION_DRIVETOUNLOAD
        return
    end
-- [FP-FIN Chargeur-benne-manoeuvre 1.4.8.5]
-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
    -- (29/11) fourche en position route (2,1 m) vers la benne, levée (4,7 m) seulement à RAISE_DIST m de la benne
    local r = UnloadBGATask.driveToBGAUnloadInit(self, dt)
-- [FP-DEBUT Chargeur-benne-fourche 1.4.7.1]
    -- distance mesurée de la fourche au bord de la benne (avant : centre à centre, plus de 12 m alors que la fourche
    -- touchait la benne -> arrivée fourche basse à 10 km/h dans la ridelle, log 1.4.6.9 16h45:06)
    self.fpForkInLogged = nil
    if self.action == self.ACTION_DRIVETOUNLOAD_INIT and self.targetTrailer ~= nil and self.shovelTarget == self.SHOVELSTATE_BEFORE_UNLOAD then
        local d = self:fpForkTrailerDist()
        if d ~= nil and d > ADLoaderJob.RAISE_DIST then
            self.shovelTarget = self.SHOVELSTATE_TRANSPORT
        elseif d ~= nil and d < ADLoaderJob.TRAILER_STOP_DIST and self.shovelState ~= self.SHOVELSTATE_BEFORE_UNLOAD then
            -- fourche pas encore levée près de la benne : arrêt le temps qu'elle monte
            self.vehicle.ad.specialDrivingModule:stopVehicle()
            self.vehicle.ad.specialDrivingModule:update(dt)
        end
    end
-- [FP-FIN Chargeur-benne-fourche 1.4.7.1]
    return r
-- [FP-FIN Chargeur-sortie 1.4.2.7]
end

-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
ADLoaderJob.RAISE_DIST = 12 -- m de la benne : fourche levée pour vider

-- [FP-DEBUT Chargeur-benne-fourche 1.4.7.1]
-- (30/11 16h45, log 1.4.6.9, fourche Albutt) Devant la benne, la fourche levée (4,65 m) ne « voyait » jamais la benne :
-- le jeu ne cherche la benne sous un godet que s'il est déjà basculé (Shovel:getIsDischargeNodeActive, facteur de
-- bascule 0 -> pas de rayon). Le chargeur roulait donc vers le centre de la benne jusqu'à la pousser (0 km/h pendant
-- plus de 10 s). Correctif : fourche au-dessus de la benne (dans son gabarit, à TRAILER_IN_MARGIN m des bords) ->
-- vidage (godet basculé par la tâche, le jeu vide alors dans la benne).
ADLoaderJob.TRAILER_IN_MARGIN = 0.5
ADLoaderJob.TRAILER_STOP_DIST = 6 -- m : fourche pas encore levée -> arrêt

-- écarts de la fourche aux bords de la benne (négatif = dedans), nil si illisible
function LoaderTask:fpForkTrailerPos()
    local t = self.targetTrailer
    if t == nil or t.size == nil or self.shovel == nil or self.shovel.spec_shovel == nil then
        return nil
    end
    local node = t.rootNode or (t.components ~= nil and t.components[1] ~= nil and t.components[1].node) or nil
    local fork = self.shovel.spec_shovel.shovelDischargeInfo ~= nil and self.shovel.spec_shovel.shovelDischargeInfo.node or nil
    if node == nil or fork == nil then
        return nil
    end
    local tx, ty, tz = getWorldTranslation(fork)
    local lx, _, lz = worldToLocal(node, tx, ty, tz)
    local w, l, off = t.size.width or 0, t.size.length or 0, t.size.lengthOffset or 0
    return math.abs(lx) - w / 2, math.abs(lz - off) - l / 2
end

function LoaderTask:fpForkTrailerDist()
    local ex, ez = self:fpForkTrailerPos()
    if ex == nil then
        return nil
    end
    return math.sqrt(math.max(ex, 0) ^ 2 + math.max(ez, 0) ^ 2)
end

function LoaderTask:getShovelInTrailerRange()
    if UnloadBGATask.getShovelInTrailerRange(self) then
        return true
    end
    if self.unloadToTrigger then
        return false
    end
    local ex, ez = self:fpForkTrailerPos()
    if ex == nil then
        return false
    end
    local m = ADLoaderJob.TRAILER_IN_MARGIN
    local inside = ex <= -m and ez <= -m
    if inside and not self.fpForkInLogged then
        log("%s : fourche au-dessus de la benne (%.1f m du bord, %.1f m du bout), vide", nameOf(self.vehicle), -ex, -ez)
        self.fpForkInLogged = true
    end
    return inside
end
-- [FP-FIN Chargeur-benne-fourche 1.4.7.1]

-- (29/11) pendant le chargement, pas de « roues décollées » qui lève le bras (la fourche remontait à 3,4 m et
-- restait à 50 %) ; partout ailleurs, sécurité d'origine
function LoaderTask:checkIfAllWheelsOnGround()
    if self.action == self.ACTION_LOAD or self.action == self.ACTION_LOAD_ALIGN then
        return true
    end
    return UnloadBGATask.checkIfAllWheelsOnGround(self)
end
-- [FP-FIN Chargeur-sortie 1.4.2.7]


-- [FP-DEBUT Chargeur-conduite 1.4.2.4]
-- (29/11) L180H articulée : elle reculait en rond avant d'entrer au silo, et ne sortait pas du silo plein.
-- - Aller au silo (actions 0 et 1) : marche avant seulement, plus de manoeuvre en marche arrière qui braque.
-- - Sortie du silo plein (action 6) : marche arrière TOUT DROIT (roues droites), lente, jusqu'au point de sortie
--   (ou quand il s'en éloigne de nouveau, ou après REVERSE_MAX m), puis suite normale.
-- - Logs (demande de Fabien « des logs pour tout ») : changements d'état/action, de stratégie de conduite, de
--   position du godet ; et chaque seconde : vitesse, sens, braquage, cible, godet (hauteur, angle, état), silo
--   (godet dans le silo, rangée, litres dans la rangée), remplissage.
ADLoaderJob.REVERSE_SPEED = 6     -- km/h en sortie de silo
ADLoaderJob.REVERSE_MAX = 40      -- m au plus en marche arrière
ADLoaderJob.TRACE_TIME = 1000     -- ms entre deux lignes de suivi
-- [FP-DEBUT Chargeur-sortie-longue 1.4.8.0]
ADLoaderJob.EXIT_EXTRA = 8        -- m ajoutés au point de sortie du silo
ADLoaderJob.EXIT_REACHED = 2      -- m : point de sortie atteint
ADLoaderJob.EXIT_BLOCK_MIN = 8    -- m reculés avant d'accepter « bloquée derrière »
ADLoaderJob.PRETURN_CLEAR = 2.0   -- m de fourche hors des murs avant de braquer en reculant (1.4.8.5 : 1,5 -> 2)
ADLoaderJob.PRETURN_ANGLE = 45    -- deg : cap visé (avant tourné vers la benne) pendant le recul de sortie
ADLoaderJob.PRETURN_END = 12      -- m de fourche hors des murs : fin du pré-braquage
-- [FP-FIN Chargeur-sortie-longue 1.4.8.0]

local function articulated(v)
    return v.spec_articulatedAxis ~= nil and v.spec_articulatedAxis.rotSpeed ~= nil
end

local STRAT = { [0] = "AR-gauche", [1] = "AR-droite", [2] = "AV-gauche", [3] = "AV-droite", [4] = "AV", [5] = "AR" }
local SHOVEL = { [0] = "?", [1] = "bas", [2] = "charge", [3] = "route", [4] = "avant-vidage", [5] = "vidage" }

-- vers le silo en marche avant : pas de manoeuvre arrière (actions 0 et 1)
function LoaderTask:getDriveStrategyByAngle(angleToTarget, drivingForward, dt)
-- [FP-DEBUT Chargeur-direction 1.4.2.6]
    -- (29/11) plus de « marche avant seulement » : stratégie d'origine (manoeuvres arrière permises)
-- [FP-FIN Chargeur-direction 1.4.2.6]
    return UnloadBGATask.getDriveStrategyByAngle(self, angleToTarget, drivingForward, dt)
end

-- [FP-DEBUT Chargeur-direction 1.4.2.6]
-- (29/11) Chargeuse articulée : direction calculée depuis le point de conduite du jeu (getAIDirectionNode), comme
-- les trajets sur route. Avant : depuis components[1] (une moitié de la chargeuse) -> braquage à fond d'un côté,
-- il s'écartait de la cible (log 09:53 : braquage -1,40, cible 6 -> 12 m).
function LoaderTask:fpDirNode()
    local v = self.vehicle
-- [FP-DEBUT Chargeur-cap-avant 1.4.5.4]
    -- (29/11 21h31, log 1.4.5.2 : « entree de travers, cote -3.39 m, cap -0 deg » alors qu'elle était droite) Sur
    -- les chargeuses articulées (L180H…), le point de conduite du jeu ne tourne pas avec la partie avant : cap et
    -- écart faux, recul demandé pour rien. Cap pris sur la partie avant : le nœud qui porte le bras du chargeur.
    if articulated(v) and self.armMain ~= nil and self.armMain.node ~= nil then
        local ok, front = pcall(getParent, self.armMain.node)
        if ok and front ~= nil and front ~= 0 then
            if self.fpFrontOk == nil then
                -- garde : nœud tourné vers l'avant de la machine (moins de 45 deg du nœud du jeu)
                local fx, _, fz = localDirectionToWorld(front, 0, 0, 1)
                local gx, _, gz = localDirectionToWorld(v.components[1].node, 0, 0, 1)
                local okA, aiNode = pcall(v.getAIDirectionNode, v)
                if okA and aiNode ~= nil and aiNode ~= 0 then
                    gx, _, gz = localDirectionToWorld(aiNode, 0, 0, 1)
                end
                local dot = (fx * gx + fz * gz) / math.max(1e-6, math.sqrt((fx * fx + fz * fz) * (gx * gx + gz * gz)))
                local ang = math.deg(math.acos(math.max(-1, math.min(1, dot))))
                self.fpFrontOk = ang <= 45
                log("%s : partie avant (noeud %s) a %.0f deg du point de conduite du jeu : %s", nameOf(v), tostring(getName(front)), ang,
                    self.fpFrontOk and "cap pris sur la partie avant" or "pas pris, point du jeu garde")
            end
            if self.fpFrontOk then
                return front
            end
        end
    end
-- [FP-FIN Chargeur-cap-avant 1.4.5.4]
    if articulated(v) and v.getAIDirectionNode ~= nil then
        local ok, node = pcall(v.getAIDirectionNode, v)
        if ok and node ~= nil and node ~= 0 then
            return node
        end
    end
    return nil
end

function LoaderTask:getAngleToTarget()
    local node = self:fpDirNode()
    if node == nil then
        return UnloadBGATask.getAngleToTarget(self)
    end
    local x, _, z = getWorldTranslation(node)
    local rx, _, rz = AutoDrive.localDirectionToWorld(self.vehicle, 0, 0, 1, node)
    return AutoDrive.angleBetween({ x = rx, z = rz }, { x = self.targetPoint.x - x, z = self.targetPoint.z - z })
end

function LoaderTask:handleDriveStrategy(dt)
    local node = self:fpDirNode()
    if node == nil then
        return UnloadBGATask.handleDriveStrategy(self, dt)
    end
    local s = self.driveStrategy
    local x, y, z = getWorldTranslation(node)
    local lx, lz, forwards, speed, acc
    if s == self.DRIVESTRATEGY_REVERSE_LEFT or s == self.DRIVESTRATEGY_REVERSE_RIGHT or s == self.DRIVESTRATEGY_FORWARD_LEFT or s == self.DRIVESTRATEGY_FORWARD_RIGHT then
        local back = s == self.DRIVESTRATEGY_REVERSE_LEFT or s == self.DRIVESTRATEGY_REVERSE_RIGHT
        local ox = (s == self.DRIVESTRATEGY_REVERSE_LEFT or s == self.DRIVESTRATEGY_FORWARD_LEFT) and -5 or 5
        local rx, _, rz = AutoDrive.localDirectionToWorld(self.vehicle, ox, 0, back and -5 or 5, node)
        lx, lz = AutoDrive.getDriveDirection(self.vehicle, x + rx, y, z + rz, node)
        forwards, speed, acc = not back, 8, 0.4
    else
        lx, lz = AutoDrive.getDriveDirection(self.vehicle, self.targetPoint.x, y, self.targetPoint.z, node)
        forwards, speed, acc = true, 10, 0.6
        if s == self.DRIVESTRATEGY_REVERSE then
            lx, lz, forwards, speed = -lx, -lz, false, 20
        end
    end
    self:driveInDirection(dt, 30, acc, 0.2, 20, true, forwards, lx, lz, speed, 1)
    if self.vehicle.isServer and self.vehicle.startMotor and self.vehicle.stopMotor then
        if not self.vehicle:getIsMotorStarted() and self.vehicle:getCanMotorRun() and not self.vehicle.ad.specialDrivingModule:shouldStopMotor() then
            self.vehicle:startMotor()
        end
    end
end
-- [FP-FIN Chargeur-direction 1.4.2.6]


-- sortie du silo plein : marche arrière tout droit
function LoaderTask:reverseFromBGALoad(dt)
    if not articulated(self.vehicle) then
        -- [FP-DEBUT Chargeur-sortie-rigide-lente 1.4.9.6]
        -- (30/11 22h11-22h16, log 1.4.9.2, télescopique) sortie du silo en marche arrière jusqu'à 27,4 km/h (vitesse
        -- d'origine 30), emportée par l'élan : action suivante prise à 25,6 km/h, arrêt à 5,1-5,7 m de la benne
        -- (« trop pres de la benne », plus de place pour le recul en tournant, arrivée 2 à 5 m à côté, recul de 10 m).
        -- Même marche arrière qu'à l'origine (même cible, même fin), à REVERSE_SPEED km/h comme les articulées.
        self.shovelTarget = self.SHOVELSTATE_LOW
        self.targetPoint = self:getTargetForShovelOffset(200)
        self.targetPointClose = self:getTargetForShovelOffset(AutoDrive.getVehicleLeadingEdge(nil) + 10)
        local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
        local lx, lz = AutoDrive.getDriveDirection(self.vehicle, self.targetPoint.x, y, self.targetPoint.z)
        AutoDrive.driveInDirection(self.vehicle, dt, 30, 0.6, 0.2, 20, true, false, -lx, -lz, ADLoaderJob.REVERSE_SPEED, 1)
        if MathUtil.vector2Length(x - self.targetPointClose.x, z - self.targetPointClose.z) < 5 then
            self.action = self.ACTION_DRIVETOUNLOAD_INIT
            if self.shovelFillLevel <= 0.01 then
                self.action = self.ACTION_DRIVETOSILO_COMMON_POINT
            end
            if self.shovelOffsetCounter > self.highestShovelOffsetCounter then
                self.shovelOffsetCounter = 0
            else
                self.shovelOffsetCounter = self.shovelOffsetCounter + 1
            end
        end
        return
        -- [FP-FIN Chargeur-sortie-rigide-lente 1.4.9.6]
    end
    self.shovelTarget = self.SHOVELSTATE_LOW
-- [FP-DEBUT Chargeur-sortie-longue 1.4.8.0]
    -- (30/11 18h33, log 1.4.7.7) sortie arrêtée à 5 m du point (recule de 10,9 m) : fourche encore au bout des murs,
    -- le virage vers la benne finissait contre le mur godet levé. Point de sortie EXIT_EXTRA m plus loin, atteint à
    -- EXIT_REACHED m ; bloquée derrière après EXIT_BLOCK_MIN m -> fin de la marche arrière.
    local close = self:getTargetForShovelOffset(AutoDrive.getVehicleLeadingEdge(self.vehicle) + 10 + ADLoaderJob.EXIT_EXTRA)
-- [FP-FIN Chargeur-sortie-longue 1.4.8.0]
    self.targetPointClose = close
    self.targetPoint = close
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    local d = MathUtil.vector2Length(x - close.x, z - close.z)
    if self.fpRevStart == nil then
        self.fpRevStart = { x = x, z = z }
        self.fpRevMin = d
        log("%s : sort du silo en marche arriere tout droit (point de sortie a %.1f m)", nameOf(self.vehicle), d)
    end
    self.fpRevMin = math.min(self.fpRevMin, d)
    local done = MathUtil.vector2Length(x - self.fpRevStart.x, z - self.fpRevStart.z)
    local why = nil
-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
    -- (29/11) il roulait encore en avant (élan du chargement) : le test « s'éloigne » n'est fait qu'une fois qu'il
    -- recule vraiment ; départ et minimum repris à ce moment-là
    local v = self.vehicle
    local backing = (v.movingDirection or 0) < 0 and math.abs((v.lastSpeedReal or 0) * 3600) > 0.5
    if backing and not self.fpRevBacking then
        self.fpRevBacking = true
        self.fpRevStart = { x = x, z = z }
        self.fpRevMin = d
        done = 0
        log("%s : recule maintenant (point de sortie a %.1f m)", nameOf(v), d)
    end
-- [FP-FIN Chargeur-sortie 1.4.2.7]
-- [FP-DEBUT Chargeur-sortie-longue 1.4.8.0]
    local kmhR = math.abs((v.lastSpeedReal or 0) * 3600)
    if self.fpRevBacking and done >= ADLoaderJob.EXIT_BLOCK_MIN and kmhR < 0.5 then
        self.fpRevStill = self.fpRevStill or (g_time or 0)
    else
        self.fpRevStill = nil
    end
    -- pré-braquage : fourche sortie des murs de PRETURN_CLEAR m, benne connue -> recul braqué pour que l'avant se
    -- tourne vers le côté de la benne (cap PRETURN_ANGLE deg depuis l'axe du couloir) ; fin à PRETURN_END m de fourche
    -- dehors (ou point de sortie, bloquée, REVERSE_MAX)
    local pre = nil
    local node = self.fpDirNode ~= nil and self:fpDirNode() or nil
    local e, ldx, ldz = nil, nil, nil
    if self.fpLine ~= nil then
        e, ldx, ldz = self:fpLine()
    end
    local disc = self.shovel ~= nil and self.shovel.spec_shovel ~= nil and self.shovel.spec_shovel.shovelDischargeInfo ~= nil
        and self.shovel.spec_shovel.shovelDischargeInfo.node or nil
    if self.fpRevBacking and node ~= nil and e ~= nil and disc ~= nil then
        local tx, _, tz = getWorldTranslation(disc)
        local sTip = (tx - e.x) * ldx + (tz - e.z) * ldz
        if sTip <= -ADLoaderJob.PRETURN_CLEAR then
            if self.fpPreSide == nil then
                local t = self:findCloseTrailer()
                self.fpPreSide = 0
                if t ~= nil then
                    local cx, _, cz = getWorldTranslation(t.components[1].node)
                    local latT = (cx - e.x) * (-ldz) + (cz - e.z) * ldx
                    self.fpPreSide = latT >= 0 and 1 or -1
                    log("%s : sortie : pre-braquage en reculant, benne cote %s (fourche %.1f m hors des murs)", nameOf(v),
                        latT >= 0 and "+" or "-", -sTip)
                end
            end
            -- [FP-DEBUT Chargeur-benne-manoeuvre 1.4.8.5] godet plein, benne connue : la marche arrière de sortie
            -- s'arrête ici, la manoeuvre vers la benne (recul en tournant calculé) prend la suite
            if self.fpPreSide ~= 0 and (self.shovelFillLevel or 0) > 0.01 then
                why = string.format("fourche %.1f m hors des murs, manoeuvre vers la benne", -sTip)
            end
            -- [FP-FIN Chargeur-benne-manoeuvre 1.4.8.5]
        end
    end
    -- [FP-DEBUT Chargeur-capteurs 1.4.8.2] place libre mesurée autour de la machine
    local sp = self.fpRevBacking and self:fpSpace() or nil
    if sp ~= nil then
        self:fpSpaceLog(sp)
        if pre ~= nil then
            -- l'arrière se déporte du côté opposé à la benne : pas la place -> recul tout droit
            local swing = self.fpPreSide > 0 and sp.ARG or sp.ARD
            if swing ~= nil and swing < ADLoaderJob.SPACE_SWING_MIN then
                if not self.fpPreNoRoom then
                    self.fpPreNoRoom = true
                    log("%s : sortie : pas la place de braquer en reculant (%.1f m libres cote arriere %s), recul tout droit", nameOf(v),
                        swing, self.fpPreSide > 0 and "gauche" or "droit")
                end
                pre = nil
            end
        end
    end
    -- [FP-FIN Chargeur-capteurs 1.4.8.2]
    if why ~= nil then
        -- fin du pré-braquage
    -- [FP-DEBUT Chargeur-capteurs 1.4.8.2]
    elseif sp ~= nil and sp.AR ~= nil and sp.AR < ADLoaderJob.SPACE_BACK_STOP and done >= ADLoaderJob.SPACE_BACK_DONE then
        why = string.format("plus que %.1f m libres derriere", sp.AR)
    -- [FP-FIN Chargeur-capteurs 1.4.8.2]
    elseif d < ADLoaderJob.EXIT_REACHED then
        why = "point de sortie atteint"
    elseif self.fpRevStill ~= nil and (g_time or 0) - self.fpRevStill > 2000 then
        why = "bloquee derriere"
-- [FP-FIN Chargeur-sortie-longue 1.4.8.0]
-- [FP-DEBUT Chargeur-sortie 1.4.2.7] condition fpRevBacking ajoutée
    elseif pre == nil and self.fpRevBacking and d > self.fpRevMin + 2 then
-- [FP-FIN Chargeur-sortie 1.4.2.7]
        why = string.format("s'eloigne du point de sortie (%.1f m)", d)
    elseif done > ADLoaderJob.REVERSE_MAX then
        why = string.format("%.0f m de marche arriere", done)
    end
    if why ~= nil then
        log("%s : fin de la marche arriere : %s, recule de %.1f m", nameOf(self.vehicle), why, done)
        self.fpRevStart = nil
-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
        self.fpRevBacking = nil
-- [FP-FIN Chargeur-sortie 1.4.2.7]
        self.fpRevStill = nil
        self.fpPreSide = nil
        self.fpPreNoRoom = nil

        self.action = self.ACTION_DRIVETOUNLOAD_INIT
        if self.shovelFillLevel <= 0.01 then
            self.action = self.ACTION_DRIVETOSILO_COMMON_POINT
        end
        if self.shovelOffsetCounter > self.highestShovelOffsetCounter then
            self.shovelOffsetCounter = 0
        else
            self.shovelOffsetCounter = self.shovelOffsetCounter + 1
        end
        return
    end
-- [FP-DEBUT Chargeur-sortie-longue 1.4.8.0]
    if pre ~= nil then
        local want = math.rad(ADLoaderJob.PRETURN_ANGLE) * self.fpPreSide
        local wx, wz = pre.dx * math.cos(want) - pre.dz * math.sin(want), pre.dz * math.cos(want) + pre.dx * math.sin(want)
        local px, py, pz = getWorldTranslation(pre.node)
        local lx, lz = AutoDrive.getDriveDirection(v, px - wx * 10, py, pz - wz * 10, pre.node)
        AutoDrive.driveInDirection(v, dt, ADLoaderJob.LINE_BACK_STEER, 0.6, 0.2, 20, true, false, -lx, -lz, ADLoaderJob.LINE_BACK_SPEED, 1)
        return
    end
-- [FP-FIN Chargeur-sortie-longue 1.4.8.0]
    -- (0, 1) en marche arrière = roues droites (même convention que UnloadBGATask : direction inversée)
    AutoDrive.driveInDirection(self.vehicle, dt, 30, 0.6, 0.2, 20, true, false, 0, 1, ADLoaderJob.REVERSE_SPEED, 1)
end

-- logs : événements et suivi chaque seconde
function LoaderTask:trace()
    local v = self.vehicle
    if self.fpLogStrat ~= self.driveStrategy then
        self.fpLogStrat = self.driveStrategy
        log("%s : conduite %s", nameOf(v), tostring(STRAT[self.driveStrategy] or self.driveStrategy))
    end
    if self.fpLogShovel ~= self.shovelState or self.fpLogShovelT ~= self.shovelTarget then
        self.fpLogShovel, self.fpLogShovelT = self.shovelState, self.shovelTarget
        log("%s : godet %s -> vise %s", nameOf(v), tostring(SHOVEL[self.shovelState] or self.shovelState), tostring(SHOVEL[self.shovelTarget] or self.shovelTarget))
    end
    local now = g_time or 0
    if self.fpTraceNext ~= nil and now < self.fpTraceNext then
        return
    end
    self.fpTraceNext = now + ADLoaderJob.TRACE_TIME
    local speed = (v.lastSpeedReal or 0) * 3600
    local sens = (v.movingDirection or 0) > 0 and "AV" or ((v.movingDirection or 0) < 0 and "AR" or "arret")
    local dist, angle = -1, 0
    if self.targetPoint ~= nil then
        local x, _, z = getWorldTranslation(v.components[1].node)
        dist = MathUtil.vector2Length(self.targetPoint.x - x, self.targetPoint.z - z)
        local ok, a = pcall(self.getAngleToTarget, self)
        angle = ok and a or 0
    end
    local h, ang = -1, -1
    if self.shovel ~= nil then
-- [FP-DEBUT Chargeur-fourche-sol 1.4.2.8] trace : vraie hauteur
        local ok1, hh = pcall(UnloadBGATask.getShovelHeight, self) -- (fourche-sol) vraie hauteur
-- [FP-FIN Chargeur-fourche-sol 1.4.2.8]
        h = ok1 and hh or -1
        local ok2, _, dy = pcall(localDirectionToWorld, self.shovel.spec_shovel.shovelDischargeInfo.node, 0, 0, 1)
        ang = ok2 and math.deg(math.acos(dy)) or -1
    end
    local row = -1
    if self.targetBunker ~= nil and self.vecH ~= nil then
        local ok, l = pcall(self.checkForFillLevelInCurrentRow, self)
        row = ok and l or -1
    end
    log("%s : suivi etat %s init-bras %s action %s, %.1f km/h %s, braquage %.2f, conduite %s, cible %.1f m a %.0f deg, godet h %.2f m angle %.0f deg %s->%s, dans silo %s, rangee %s/%s %s, rempli %d %%",
        nameOf(v), tostring(self.state), tostring(self.initAxisState), tostring(self.action), math.abs(speed), sens, v.rotatedTime or 0, tostring(STRAT[self.driveStrategy] or self.driveStrategy), dist, angle, h, ang,
        tostring(SHOVEL[self.shovelState] or self.shovelState), tostring(SHOVEL[self.shovelTarget] or self.shovelTarget), tostring(self.shovelInBunkerArea),
        tostring(self.shovelOffsetCounter), tostring(self.highestShovelOffsetCounter), ADLoaderJob.litersText(row), math.floor((self.shovelFillLevel or 0) * 100 + 0.5))
end
-- [FP-FIN Chargeur-conduite 1.4.2.4]

-- ------------------------------------------------------------------------------------------------------------
-- Boucle
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:update(dt)
    if self.fpDone or self.fpLeave ~= nil then
        return
    end
    -- chauffeur sans minuterie FarmPilot : pas suivi par la tâche d'origine
    if self.targetDriver ~= nil and (self.targetDriver.ad == nil or self.targetDriver.ad.noMovementTimer == nil) then
        self.targetDriver = nil
    end
    local wasState = self.state
    UnloadBGATask.update(self, dt)
    -- [FP-DEBUT Chargeur-moteur 1.5.0.8]
    -- (1/12 18h04) chargeur au travail moteur éteint (éteint pendant l'attente d'une benne, 17h48-17h58) : les
    -- conduites propres au chargeur ne le rallumaient pas. Au travail (ni arrêt ni attente) : moteur rallumé.
    local mv = self.vehicle
    if self.state == self.STATE_ACTIVE and mv.isServer and mv.startMotor ~= nil and mv.getIsMotorStarted ~= nil and not mv:getIsMotorStarted()
        and (mv.getCanMotorRun == nil or mv:getCanMotorRun()) and not mv.ad.specialDrivingModule:shouldStopMotor() then
        local now = g_time or 0
        if self.fpMotorTry == nil or now - self.fpMotorTry >= 2000 then
            self.fpMotorTry = now
            log("%s : moteur eteint au travail (action %s), redemarre", nameOf(mv), tostring(self.action))
            mv:startMotor()
        end
    end
    -- [FP-FIN Chargeur-moteur 1.5.0.8]
    if self.state ~= self.STATE_IDLE then
-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
        self:moveGrabs(true, dt, false) -- grappin ouvert pendant le travail
-- [FP-DEBUT Chargeur-fourche2 1.4.2.3]
        self:unfoldTool()
        self:logStep()
-- [FP-DEBUT Chargeur-conduite 1.4.2.4]
        self:trace()
-- [FP-FIN Chargeur-conduite 1.4.2.4]
-- [FP-FIN Chargeur-fourche2 1.4.2.3]
-- [FP-FIN Chargeur-fourche 1.4.2.2]
        self:countUnloaded()
        if self.targetTrailer ~= nil and not self.unloadToTrigger then
            self:markServed(true)
        end
    end
    if wasState ~= self.state and self.state == self.STATE_WAITING_FOR_RESTART then
        log("%s : attend %s", nameOf(self.vehicle), self.unloadToTrigger and "que le point de vidage ait de la place" or "une benne pres de la source")
    end
end

function LoaderTask:abort()
    self:markServed(false)
-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
    self:moveGrabs(false, nil, true) -- grappin refermé
-- [FP-FIN Chargeur-fourche 1.4.2.2]
    if self.shovel ~= nil and self.shovel.setDischargeState ~= nil then
        self.shovel:setDischargeState(Dischargeable.DISCHARGE_STATE_OFF, true)
    end
end

function LoaderTask:finished()
    self.vehicle.ad.taskModule:setCurrentTaskFinished(ADTaskModule.DONT_PROPAGATE)
end

function LoaderTask:getI18nInfo()
    if self.state == self.STATE_WAITING_FOR_RESTART then
        return self.unloadToTrigger and "$l10n_gui_ad_loader_waitPoint;" or "$l10n_gui_ad_loader_waitTrailer;"
    end
    return "$l10n_gui_ad_loader_working;"
end

-- [FP-DEBUT Chargeur-fourche-sol 1.4.2.8]
-- (29/11) Demandes de Fabien après la 1.4.2.7 :
-- - à vide, fourche au sol pour rouler (position « bas » d'origine = 1,1 m). Position « bas » godet vide :
--   EMPTY_LOW_HEIGHT m. getShovelHeight rend la hauteur réelle + (1,1 - EMPTY_LOW_HEIGHT), et la cible de 1,1 m du
--   code d'origine tombe donc à EMPTY_LOW_HEIGHT. Godet plein : 1,1 m comme avant.
-- - réglage des bras (montée à 6,5 m) fait une seule fois par chargeur : sens des axes gardés sur les axes.
-- - pas de conduite douce pour la tâche chargeur (taskType « LoaderTask » dans SMOOTH_SKIP_TASKS) : en marche
--   arrière demandée alors qu'il roulait encore en avant, elle ne mettait presque pas de gaz (log 10:28).
ADLoaderJob.EMPTY_LOW_HEIGHT = 0.15
if AutoDrive ~= nil and AutoDrive.SMOOTH_SKIP_TASKS ~= nil then
    AutoDrive.SMOOTH_SKIP_TASKS.LoaderTask = true
end

function LoaderTask:getShovelHeight()
    local h = UnloadBGATask.getShovelHeight(self)
    if self.shovelTarget == self.SHOVELSTATE_LOW and (self.shovelFillLevel or 0) <= 0.01 then
        return h + (1.1 - ADLoaderJob.EMPTY_LOW_HEIGHT)
    end
    return h
end

function LoaderTask:handleInitAxis(dt)
    local arm, rot = self.armMain, self.shovelRotator
    local known = arm ~= nil and arm.moveUpSign ~= nil and (rot == nil or (rot.moveUpSign ~= nil and rot.horizontalPosition ~= nil))
        and (self.armExtender == nil or self.armExtender.moveUpSign ~= nil)
    if known then
        if not self.fpInitSkipLogged then
            self.fpInitSkipLogged = true
            log("%s : bras deja regles, pas de montee de la fourche", nameOf(self.vehicle))
        end
        self:handleShovel(dt)
        return true
    end
    return UnloadBGATask.handleInitAxis(self, dt)
end
-- [FP-FIN Chargeur-fourche-sol 1.4.2.8]

-- [FP-DEBUT Chargeur-bras-bas 1.4.3.0]
-- (29/11) Accord de Fabien 12h57 : comme Courseplay, godet plein roulé bras bas (FULL_LOW_HEIGHT m) en sortie de
-- silo (recul, action 6) et vers la benne (action 7), au lieu de 1,1 m (position « bas ») et 2,1 m (position
-- « route »). Levée à 4,7 m inchangée : RAISE_DIST = 12 m
-- se mesure entre les centres des véhicules ; godet à environ 7 m du centre de la benne, comme Courseplay. Même méthode que la fourche vide : la
-- hauteur rendue est décalée pour que la cible d'origine tombe à FULL_LOW_HEIGHT. Trajets par la route
-- (leaveByRoad) et autres actions : inchangés.
ADLoaderJob.FULL_LOW_HEIGHT = 0.3
local fpHeightBeforeBrasBas = LoaderTask.getShovelHeight
function LoaderTask:getShovelHeight()
    local h = fpHeightBeforeBrasBas(self)
    if (self.shovelFillLevel or 0) > 0.01
        and (self.action == self.ACTION_REVERSEFROMLOAD or self.action == self.ACTION_DRIVETOUNLOAD_INIT) then
        if self.shovelTarget == self.SHOVELSTATE_LOW then
            return h + (1.1 - ADLoaderJob.FULL_LOW_HEIGHT)
        elseif self.shovelTarget == self.SHOVELSTATE_TRANSPORT then
            return h + (2.1 - ADLoaderJob.FULL_LOW_HEIGHT)
        end
    end
    return h
end
-- [FP-FIN Chargeur-bras-bas 1.4.3.0]

-- [FP-DEBUT Chargeur-fourche-plate 1.4.4.5]
-- (29/11 soir, log 19h50-19h54 en 1.4.4.4, capture de Fabien : « la fourche ne pose pas au sol et pas droite »,
-- « il démarre pas », « zig-zag en reculant »)
-- Causes :
-- 1. La position « bas » d'origine relève la fourche de 0,3 rad (log : angle 75 deg) et vise 1,1 m. Le décalage de
--    hauteur des 1.4.2.8/1.4.3.0 (getShovelHeight) visait 0,15 m avec la fourche relevée : impossible (pointe au
--    plus bas 0,40 m), donc l'état restait « ? » et il attendait 7 s (minuterie d'origine) avant de partir.
-- 2. Zig-zag : sur l'articulée, l'angle vers la cible bouge de 35 deg quand elle braque ; la stratégie d'origine
--    change alors de sens chaque seconde (AR-gauche / AV) et la marche avant n'a jamais le temps de prendre :
--    il recule sans fin (cible 5 -> 21 m).
-- Correctifs :
-- - Hauteur réelle partout (plus de décalage) ; moveShovelToTarget propre au chargeur (copie de celle d'origine,
--   seules les positions basses changent) : vide = fourche À PLAT (angle horizontal calibré) à FLAT_HEIGHT m ;
--   plein en sortie de silo (action 6) et vers la benne (action 7) = bras bas à FULL_LOW_HEIGHT m, fourche
--   relevée ; position atteinte à HEIGHT_TOL près pour les hauteurs < 1 m.
-- - Articulée : une stratégie de conduite gardée au moins STRAT_HOLD ms (remise à zéro à chaque changement
--   d'action) ; vers le point commun (action 0), marche avant tant que l'angle vers la cible reste sous
--   ART_FWD_ANGLE deg (elle tourne court), manoeuvre arrière seulement au-delà. Autres actions : choix d'origine.
ADLoaderJob.FLAT_HEIGHT = 0.12
ADLoaderJob.DRIVE_EMPTY_HEIGHT = 0.5 -- (1.4.7.7) fourche vide en roulant, hors entrée du silo
ADLoaderJob.LINE_FLAT_DIST = 5 -- (1.4.7.7) fourche à plat au sol à moins de 5 m de l'entrée (approche)
ADLoaderJob.FULL_LOW_HEIGHT = 0.5
ADLoaderJob.HEIGHT_TOL = 0.05
ADLoaderJob.STRAT_HOLD = 3000
ADLoaderJob.ART_FWD_ANGLE = 60

function LoaderTask:getShovelHeight()
    return UnloadBGATask.getShovelHeight(self)
end

function LoaderTask:moveShovelToTarget(_, dt)
    local empty = (self.shovelFillLevel or 0) <= 0.01
    local lowFull = self.action == self.ACTION_REVERSEFROMLOAD or self.action == self.ACTION_DRIVETOUNLOAD_INIT
    if self.shovelTarget == self.SHOVELSTATE_LOADING then
-- [FP-DEBUT Chargeur-ligne-sol 1.4.4.6]
        -- chargement : fourche au sol de la dalle (hauteur mesurée depuis les roues, voir getShovelHeight)
        self.shovelTargetHeight = ADLoaderJob.LOAD_HEIGHT
-- [FP-FIN Chargeur-ligne-sol 1.4.4.6]
        self.shovelTargetAngle = self.shovelRotator.horizontalPosition + self.shovelRotator.moveUpSign * 0.11
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMin
        end
    elseif self.shovelTarget == self.SHOVELSTATE_LOW then
        -- [FP] vide : fourche à plat au sol ; plein en sortie de silo / vers la benne : bras bas, fourche relevée
        if empty then
            -- [FP-DEBUT Chargeur-fourche-route 1.4.7.7]
            -- (30/11 17h57) fourche à 0,10 m sur tout le trajet vers le silo : en tournant elle touche le sol et lève
            -- les roues avant. À plat au sol seulement à l'entrée du silo (fpNearSilo, approche à moins de
            -- LINE_FLAT_DIST m) ; ailleurs DRIVE_EMPTY_HEIGHT m.
            self.shovelTargetHeight = self.fpNearSilo and ADLoaderJob.FLAT_HEIGHT or ADLoaderJob.DRIVE_EMPTY_HEIGHT
            -- [FP-FIN Chargeur-fourche-route 1.4.7.7]
            self.shovelTargetAngle = self.shovelRotator.horizontalPosition
        elseif lowFull then
            self.shovelTargetHeight = ADLoaderJob.FULL_LOW_HEIGHT
            self.shovelTargetAngle = self.shovelRotator.horizontalPosition - self.shovelRotator.moveUpSign * 0.3
        else
            self.shovelTargetHeight = 1.1
            self.shovelTargetAngle = self.shovelRotator.horizontalPosition - self.shovelRotator.moveUpSign * 0.3
        end
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMin
        end
    elseif self.shovelTarget == self.SHOVELSTATE_TRANSPORT then
        -- [FP] plein vers la benne : bras bas
        self.shovelTargetHeight = (lowFull and not empty) and ADLoaderJob.FULL_LOW_HEIGHT or 2.1
        self.shovelTargetAngle = self.shovelRotator.horizontalPosition - self.shovelRotator.moveUpSign * 0.3
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMin
        end
    elseif self.shovelTarget == self.SHOVELSTATE_BEFORE_UNLOAD then
        self.shovelTargetHeight = 4.7
        self.shovelTargetAngle = self.shovelRotator.horizontalPosition - self.shovelRotator.moveUpSign * 0.1
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMax
        end
    elseif self.shovelTarget == self.SHOVELSTATE_UNLOAD then
        self.shovelTargetHeight = 4.7
        self.shovelTargetAngle = self.shovelRotator.horizontalPosition + self.shovelRotator.moveUpSign * 0.5
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMax
        end
    end

    local targetFactorHeight = math.max(5, math.min((math.abs(self:getShovelHeight() - self.shovelTargetHeight) * 200), 100))
    local targetFactorExtender = 0
    --local extenderTargetReached = true
    if self.armExtender ~= nil then
        --if math.abs(self.shovelTargetExtension - self.armExtender.curTrans[self.armExtender.translationAxis]) >= 0.01 then
        --extenderTargetReached = false
        --end
        targetFactorExtender = math.max(5, math.min((math.abs(self.shovelTargetExtension - self.armExtender.curTrans[self.armExtender.translationAxis]) * 100), 70))
    end

    local _, dy, _ = localDirectionToWorld(self.shovel.spec_shovel.shovelDischargeInfo.node, 0, 0, 1)
    local angle = math.acos(dy)
    local shovelTargetAngleReached = false
    if math.abs(angle - self.shovelTargetAngle) <= 0.05 then
        shovelTargetAngleReached = true
    end
    if self.shovelTarget == self.SHOVELSTATE_UNLOAD then
        if (math.abs(self.shovelRotator.curRot[1] - self.shovelRotator.rotMax) <= 0.01 or math.abs(self.shovelRotator.curRot[1] - self.shovelRotator.rotMin) <= 0.01) then
            shovelTargetAngleReached = true
        end
    end
    local targetFactorHorizontal = math.max(1, math.min(self:getAngleBetweenTwoRadValues(angle, self.shovelTargetAngle) * 100, 100))

    --keep shovel in targetPosition
    if not shovelTargetAngleReached then
        local targetRotation = self.shovelRotator.moveUpSign * math.pi
        if (angle - self.shovelTargetAngle) >= 0 then
            targetRotation = self.shovelRotator.moveDownSign * math.pi
        end
        self:steerAxisTo(self.shovelRotator, targetRotation, targetFactorHorizontal, dt)
    end

    if shovelTargetAngleReached and (self.action ~= self.ACTION_UNLOAD) then
        if self:getShovelHeight() >= self.shovelTargetHeight then
            self:steerAxisTo(self.armMain, self.armMain.moveDownSign * math.pi, targetFactorHeight, dt)
            if self.armExtender ~= nil then
                self:steerAxisToTrans(self.armExtender, self.armExtender.moveDownSign * math.pi, targetFactorExtender, dt)
            end
        else
            self:steerAxisTo(self.armMain, self.armMain.moveUpSign * math.pi, targetFactorHeight, dt)
            if self.armExtender ~= nil then
                self:steerAxisToTrans(self.armExtender, self.armExtender.moveUpSign * math.pi, targetFactorExtender, dt)
            end
        end
    end

    local allAxisFullyExtended = false
    if
        (self.armMain ~= nil and (math.abs(self.armMain.curRot[1] - self.armMain.rotMax) <= 0.01 or math.abs(self.armMain.curRot[1] - self.armMain.rotMin) <= 0.01)) and
            (self.armExtender == nil or math.abs(self.armExtender.curTrans[self.armExtender.translationAxis] - self.armExtender.transMax) <= 0.01)
     then
        allAxisFullyExtended = true
    end

    -- [FP] positions basses : tolérance HEIGHT_TOL (à 1 cm près le bras n'y arrivait pas -> attente de 7 s)
    local tol = self.shovelTargetHeight < 1 and ADLoaderJob.HEIGHT_TOL or 0.01
    if ((math.abs(self:getShovelHeight() - self.shovelTargetHeight) <= tol) or (allAxisFullyExtended and (self.shovelTargetHeight > 4 or self.shovelTargetHeight < 0.5)) or (self.action == self.ACTION_UNLOAD)) and shovelTargetAngleReached then
        self.shovelState = self.shovelTarget
    end
end

local fpStratBeforePlate = LoaderTask.getDriveStrategyByAngle
function LoaderTask:getDriveStrategyByAngle(angleToTarget, drivingForward, dt)
    local v = self.vehicle
    if not (v.spec_articulatedAxis ~= nil and v.spec_articulatedAxis.rotSpeed ~= nil) then
        return fpStratBeforePlate(self, angleToTarget, drivingForward, dt)
    end
    local now = g_time or 0
    if self.fpStratAction ~= self.action then
        self.fpStrat = nil
        self.fpStratAction = self.action
    end
    if self.fpStrat ~= nil and now - (self.fpStratAt or 0) < ADLoaderJob.STRAT_HOLD then
        return self.fpStrat
    end
    local new
    if drivingForward and self.action == self.ACTION_DRIVETOSILO_COMMON_POINT then
        if angleToTarget > ADLoaderJob.ART_FWD_ANGLE then
            new = self.DRIVESTRATEGY_REVERSE_LEFT
        elseif angleToTarget < -ADLoaderJob.ART_FWD_ANGLE then
            new = self.DRIVESTRATEGY_REVERSE_RIGHT
        else
            new = self.DRIVESTRATEGY_FORWARDS
        end
    else
        new = fpStratBeforePlate(self, angleToTarget, drivingForward, dt)
    end
    if new ~= self.fpStrat then
        self.fpStrat = new
        self.fpStratAt = now
    end
    self.lastAngleStrategy = new
    return new
end
-- [FP-FIN Chargeur-fourche-plate 1.4.4.5]

-- [FP-DEBUT Chargeur-ligne-sol 1.4.4.6]
-- (29/11 20h35, log 1.4.4.5 + capture de Fabien : entre de travers dans le silo (45 deg), bute, fourche pas au sol,
-- reste à 33 %, avance « contre le silo »). Lu dans Courseplay (FS25_Courseplay.zip.bak) :
--   - CpShovelPositions.setShovelPosition : hauteur du godet mesurée par rapport au chargeur lui-même (son nœud
--     racine), pas au terrain ; chargement 0 à 0,1 m, godet à plat (91-92 deg).
--   - AIDriveStrategyShovelSiloLoader : trajet droit calculé entre l'entrée et le fond de la rangée
--     (Course.createFromTwoWorldPositions), suivi au pure pursuit ; sortie en marche arrière sur la même ligne ;
--     bloqué 15 s dans le silo -> il sort.
-- Causes trouvées :
-- 1. UnloadBGATask:getShovelHeight mesure par rapport au terrain du jeu (getTerrainHeightAtWorldPos). La dalle du
--    silo n'est pas le terrain : la fourche « à -0,02 m » restait au-dessus de la dalle, ne chargeait pas.
-- 2. Alignement d'origine : actions 1 et 2 sautées (points à moins de 4/9 m), action 3 finie dès que l'angle vers un
--    point à 68 m dépasse 177 deg. Sur l'articulée l'angle est pris sur une moitié de la machine (braquée à fond
--    1,40) : l'autre moitié était encore à 45 deg -> entrée de travers.
-- 3. Bloqué à 33 % (0 km/h) : sous STALL_MIN (40 %) rien ne le faisait sortir.
-- Correctifs :
-- - getShovelHeight : hauteur du nœud de vidage au-dessus du sol sous les roues (moyenne centre de roue - rayon),
--   repli sur le terrain si les roues ne sont pas lisibles. Chargement : LOAD_HEIGHT.
-- - Chargeuse articulée : approche en ligne droite comme Courseplay. Ligne = axe de la rangée (entrée E, direction d
--   vers le fond). Point visé sur la ligne LINE_LOOK m devant le chargeur (pure pursuit) ; s'il est à plus de 2 m
--   de côté, il va d'abord au point d'approche LINE_APPROACH m avant l'entrée. Fourche à LINE_END m de l'entrée,
--   alignée (écart <= LINE_TOL m, cap <= LINE_HEAD deg) : arrêt, fourche en position chargement, puis chargement.
--   Arrivé à l'entrée sans être aligné (ou départ dans le silo) : recul tout droit jusqu'au point d'approche.
-- - Chargement : arrêté (< 0,5 km/h) STUCK_TIME ms -> il sort vider (comme Courseplay).
ADLoaderJob.LOAD_HEIGHT = 0.08
ADLoaderJob.LINE_APPROACH = 20
ADLoaderJob.LINE_LOOK = 5
-- [FP-DEBUT Chargeur-visee-longue 1.4.5.7]
-- (log 1.4.5.4 21h49:40-51 : cap 28 -> 8 -> -7 -> -29 -> -40 deg, écart -5,3 -> +1,0 m en 8 m : il dépasse la ligne et
-- arrive de travers à l'entrée) Point visé 10 m devant au lieu de 5 m : la chargeuse articulée rejoint la ligne
-- sans la dépasser.
ADLoaderJob.LINE_LOOK = 10
ADLoaderJob.LINE_APPROACH_ZONE = 5 -- (1.4.5.8) zone du point d'approche, indépendante de la visée
-- [FP-FIN Chargeur-visee-longue 1.4.5.7]
ADLoaderJob.LINE_END = 2
ADLoaderJob.LINE_TOL = 0.5
ADLoaderJob.LINE_HEAD = 8
-- [FP-DEBUT Chargeur-cap-ligne 1.4.6.9]
-- (30/11 16h29, log 1.4.6.8, L180H) Fourche contre le mur à l'entrée alors qu'alignée à 0,48 m / -5 deg (tolérance
-- 0,5 m / 8 deg) : tolérance resserrée. Entrées suivantes à -1,6 m puis -2,2 m / -21 deg : la visée 10 m devant le
-- chargeur ne ramène pas la fourche (5,5 m devant) dans l'axe à temps, et le point d'approche visé derrière lui
-- (écart > 2 m) le fait tourner à 62 deg. Remplacé par un cap voulu : point à LINE_CAP_AHEAD m devant le chargeur,
-- cap = -atan(LINE_CAP_K x écart de ce point), borné à LINE_CAP_MAX deg (simulation : fourche à 0,1 m / 2 deg de
-- l'axe à l'entrée depuis 20 m avec 3 à 6 m d'écart).
ADLoaderJob.LINE_TOL = 0.25
ADLoaderJob.LINE_HEAD = 6
ADLoaderJob.LINE_CAP_AHEAD = 3
ADLoaderJob.LINE_CAP_K = 0.4
ADLoaderJob.LINE_CAP_MAX = 35
-- Recul vers le point d'approche : arrêté si un engin est détecté derrière (capteur arrière d'AutoDrive) ou si la
-- machine ne recule plus (moins de 0,5 km/h pendant LINE_BACK_STUCK ms) : log 1.4.6.8, poussait le tracteur de la
-- benne pendant plus de 20 s.
ADLoaderJob.LINE_BACK_STUCK = 1500
ADLoaderJob.LINE_BACK_WAIT = 10000 -- (1.4.7.1) ms d'attente maxi derrière un engin vu par le capteur
ADLoaderJob.LINE_BACK_MIN = 12 -- (1.4.7.2) recul assez long pour réaligner : bloqué au-delà -> nouvelle approche
ADLoaderJob.LINE_BACK_AHEAD = 3 -- (1.4.7.2) point derrière le chargeur pris pour braquer le recul vers l'axe
ADLoaderJob.LINE_BACK_STEER = 70 -- (1.4.7.5) recul braqué : braquage à fond à 70 deg d'écart (avant 30 : zigzag)
ADLoaderJob.LINE_BACK_SPEED = 4 -- (1.4.7.5) km/h en recul vers le point d'approche (avant 6)
ADLoaderJob.LINE_BACK_K = 0.25 -- (1.4.7.5) recul braqué : gain sur l'écart (avant 0,4)
ADLoaderJob.LINE_BACK_CAP_MAX = 15 -- (1.4.7.5) recul braqué : cap voulu borné à 15 deg (avant 35)
-- (1.4.7.1) couloir décalé vers le milieu du silo quand la fourche bloque à l'entrée à 0 %
ADLoaderJob.LANE_SHIFT_STEP = 0.4
ADLoaderJob.LANE_SHIFT_MAX = 1.6
ADLoaderJob.LANE_STUCK_DEPTH = 5
-- [FP-FIN Chargeur-cap-ligne 1.4.6.9]
ADLoaderJob.LINE_SPEED = 8
ADLoaderJob.STUCK_TIME = 10000

-- sol sous les roues (y monde), nil si illisible
function LoaderTask:fpWheelGroundY()
    local spec = self.vehicle.spec_wheels
    if spec == nil or spec.wheels == nil then
        return nil
    end
    local sum, n = 0, 0
    for _, w in pairs(spec.wheels) do
        local node = w.driveNode or w.repr or w.node
        local r = w.physics ~= nil and tonumber(w.physics.radius) or tonumber(w.radius)
        if node ~= nil and node ~= 0 and r ~= nil and r > 0 then
            local _, y, _ = getWorldTranslation(node)
            sum, n = sum + (y - r), n + 1
        end
    end
    if n == 0 then
        return nil
    end
    return sum / n
end

function LoaderTask:getShovelHeight()
    local ok, gy = pcall(LoaderTask.fpWheelGroundY, self)
    if ok and gy ~= nil then
        local _, y, _ = getWorldTranslation(self.shovel.spec_shovel.shovelDischargeInfo.node)
        return y - gy
    end
    return UnloadBGATask.getShovelHeight(self)
end

-- géométrie de la rangée : entrée E et direction d vers le fond
function LoaderTask:fpLine()
    local e = self:getTargetForShovelOffset(0)
    local i = self:getTargetForShovelOffset(-10)
    local dx, dz = i.x - e.x, i.z - e.z
    local l = math.sqrt(dx * dx + dz * dz)
    if l < 0.1 then
        return nil
    end
    return e, dx / l, dz / l
end

local function lineCoords(e, dx, dz, x, z)
    local rx, rz = x - e.x, z - e.z
    return rx * dx + rz * dz, rx * (-dz) + rz * dx
end

local fpCommonBeforeLigne = LoaderTask.driveToSiloCommonPoint
function LoaderTask:driveToSiloCommonPoint(dt)
    local node = self:fpDirNode()
    -- [FP-DEBUT Chargeur-silo-rigide 1.5.0.8]
    -- (1/12 18h03, log 1.5.0.6, télescopique) machine rigide : approche d'origine, chargement pris à 36 deg de travers
    -- (« action 5 … cible 40.1 m a -36 deg »), encore 14 deg dans le silo : le châssis touche le mur, « bloque 10 s
    -- dans le silo a 0 % ». Maintenant : même approche sur la ligne du couloir que les articulées (alignée avant
    -- d'entrer, sinon recul), cap et écart lus sur le châssis.
    if node == nil and self.shovel ~= nil and self.shovel.spec_shovel ~= nil
        and self.shovel.spec_shovel.shovelDischargeInfo ~= nil and self.vehicle.components ~= nil and self.vehicle.components[1] ~= nil then
        node = self.vehicle.components[1].node
    end
    -- [FP-FIN Chargeur-silo-rigide 1.5.0.8]
    if node == nil then
        return fpCommonBeforeLigne(self, dt)
    end
    -- mêmes contrôles qu'avant (quantité, trajet par la route, fourche d'abord en bas)
    if self:quantityReached() and (self.shovelFillLevel or 0) <= 0.01 then
        log("%s : quantite videe (%s), fin du travail", nameOf(self.vehicle), ADLoaderJob.litersText(self.fpJob.done))
        self:finishJob("gui_ad_loader_doneQty")
        return
    end
    if self.fpAtPoint then
        return self:leaveByRoad(dt, "toSource")
    end
    return self:fpLineApproach(dt, node)
end

-- [FP-DEBUT Chargeur-cap-ligne 1.4.6.9]
-- recul vers le point d'approche : true = arrêter (engin derrière ou machine qui ne recule plus)
function LoaderTask:fpBackBlocked(dt)
-- [FP-DEBUT Chargeur-recul-attente 1.4.7.1]
    -- (30/11 16h43, log 1.4.6.9) le capteur arrière voyait un engin dès le début du recul : recul arrêté, approche
    -- relancée, entrée de travers, recul... des dizaines de fois par seconde (avance / recule). Maintenant : engin
    -- derrière -> arrêt et attente (le recul reprend quand il est parti) ; au-delà de LINE_BACK_WAIT ms, recul repris
    -- (le contrôle « ne recule plus » l'arrête s'il pousse). Machine qui ne recule plus -> attente 3 s puis nouvel essai.
    local v = self.vehicle
    local now = g_time or 0
    if self.fpBackWaitUntil ~= nil then
        if now < self.fpBackWaitUntil then
            return true
        end
        self.fpBackWaitUntil = nil
        self.fpBackStart = now
        self.fpBackSince = nil
    end
    local rs = v.ad ~= nil and v.ad.sensors ~= nil and v.ad.sensors.rearSensor or nil
    if rs ~= nil then
        local ok, hit = pcall(rs.pollInfo, rs)
        if ok and hit then
            self.fpBackSensorSince = self.fpBackSensorSince or now
            if now - self.fpBackSensorSince < ADLoaderJob.LINE_BACK_WAIT then
                if not self.fpBackSensorLogged then
                    log("%s : ligne silo : engin ou obstacle derriere, attend avant de reculer", nameOf(v))
                    self.fpBackSensorLogged = true
                end
                self.fpBackStart = nil
                self.fpBackSince = nil
                return true
            end
            if self.fpBackSensorLogged ~= "repris" then
                log("%s : ligne silo : obstacle toujours vu derriere apres %d s, recul repris doucement", nameOf(v), ADLoaderJob.LINE_BACK_WAIT / 1000)
                self.fpBackSensorLogged = "repris"
            end
        else
            if self.fpBackSensorLogged then
                log("%s : ligne silo : plus rien derriere, recule", nameOf(v))
            end
            self.fpBackSensorSince = nil
            self.fpBackSensorLogged = nil
        end
    end
    local kmh = math.abs((v.lastSpeedReal or 0) * 3600)
    if self.fpBackStart == nil then
        self.fpBackStart = now
    end
    if kmh >= 0.5 or now - self.fpBackStart < 1000 then
        self.fpBackSince = nil
        return false
    end
    self.fpBackSince = self.fpBackSince or now
    if now - self.fpBackSince >= ADLoaderJob.LINE_BACK_STUCK then
        log("%s : ligne silo : ne recule plus (bloque derriere), attend 3 s", nameOf(v))
        self.fpBackSince = nil
        self.fpBackWaitUntil = now + 3000
        return true
    end
    return false
-- [FP-FIN Chargeur-recul-attente 1.4.7.1]
end
-- [FP-FIN Chargeur-cap-ligne 1.4.6.9]

-- [FP-DEBUT Chargeur-silo-rigide 1.5.0.8]
-- machine rigide : écart du châssis accepté en plus de la tolérance du couloir = moitié de ce que le godet dépasse du
-- châssis + LINE_BODY_TOL, borné LINE_BODY_MAX (largeurs illisibles : LINE_BODY_TOL)
function LoaderTask:fpBodyTol()
    local v = self.vehicle
    local wv = v.size ~= nil and tonumber(v.size.width) or nil
    local okW, wf = pcall(self.fpForkRealWidth, self)
    wf = okW and tonumber(wf) or tonumber(self.shovelWidthTool)
    local extra = 0
    if wv ~= nil and wf ~= nil and wf > wv then
        extra = (wf - wv) / 2
    end
    return math.min(ADLoaderJob.LINE_BODY_MAX, ADLoaderJob.LINE_BODY_TOL + extra)
end
-- [FP-FIN Chargeur-silo-rigide 1.5.0.8]

function LoaderTask:fpLineApproach(dt, node)
    local v = self.vehicle
    if self.fpLinePhase ~= "pose" and self:fpLaneProbe() then -- [Chargeur-couloir-sonde 1.5.1.8]
        self.fpLinePre = nil
        self.fpLinePred = nil
    end
    local e, dx, dz = self:fpLine()
    if e == nil then
        return fpCommonBeforeLigne(self, dt)
    end
    local px, py, pz = getWorldTranslation(node)
    local s, lat = lineCoords(e, dx, dz, px, pz)
    local tx, _, tz = getWorldTranslation(self.shovel.spec_shovel.shovelDischargeInfo.node)
    local sTip, latTip = lineCoords(e, dx, dz, tx, tz)
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    local head = math.deg(math.atan2(hx * dz - hz * dx, hx * dx + hz * dz))
    -- [FP-DEBUT Chargeur-fourche-route 1.4.7.7]
    self.fpNearSilo = self.fpLinePhase ~= "recul" and sTip >= -ADLoaderJob.LINE_FLAT_DIST
    -- [FP-FIN Chargeur-fourche-route 1.4.7.7]
    local now = g_time or 0
    if self.fpLineLog == nil or now - self.fpLineLog >= ADLoaderJob.TRACE_TIME then
        self.fpLineLog = now
        log("%s : ligne silo : chargeur %.1f m de l'entree (cote %.2f m), fourche %.1f m (cote %.2f m), cap %.0f deg, phase %s",
            nameOf(v), s, lat, sTip, latTip, head, self.fpLinePhase or "approche")
    end

    -- 1. recul tout droit (entrée atteinte de travers, ou départ dans le silo) jusqu'au point d'approche
    if self.fpLinePhase == "recul" then
        -- [FP-DEBUT Chargeur-recul-braque 1.4.7.2]
        -- (30/11 17h30, log 1.4.7.1) recul tout droit jusqu'à 20 m : le tracteur garé derrière à 18 m l'arrêtait,
        -- attente puis nouvel essai sans fin. Maintenant : recul braqué vers l'axe du silo (même écart repris que
        -- l'approche, sur un point LINE_BACK_AHEAD m derrière) ; bloqué (engin vu ou ne recule plus) alors qu'il a
        -- déjà reculé à LINE_BACK_MIN m de l'entrée : recul fini, nouvelle approche depuis là. Simulation : recul
        -- braqué arrêté à 12 m -> fourche à l'entrée à 0,04 m / 3 deg (droit : 0,29 m / 10 deg).
        local backBlocked = false
        if s > -ADLoaderJob.LINE_APPROACH and s <= -ADLoaderJob.LINE_BACK_MIN then
            backBlocked = self:fpBackBlocked(dt)
            if backBlocked then
                log("%s : ligne silo : bloque derriere a %.1f m de l'entree, assez de place : nouvelle approche", nameOf(v), -s)
                self.fpBackWaitUntil = nil
                self.fpBackSensorSince = nil
                self.fpBackSensorLogged = nil
            end
        end
        -- [FP-DEBUT Chargeur-silo-prevision 1.4.8.6]
        -- recul fini dès que la marche avant prévue d'ici arrive alignée à l'entrée (voir fpLinePredictOk)
        local artG = self:fpArtAngle(node, dx, dz)
        local predOk = false
        self.fpLineRecS = self.fpLineRecS or s
        if not backBlocked and s > -ADLoaderJob.LINE_APPROACH and self.fpLineRecS - s >= ADLoaderJob.LINE_PRED_MIN then
            local py, pt
            predOk, py, pt = self:fpLinePredictOk(s, lat, -math.rad(head), artG, MathUtil.vector2Length(tx - px, tz - pz))
            if predOk then
                log("%s : ligne silo : recul fini a %.1f m de l'entree (recule de %.1f m ; prevision a l'entree : fourche cote %.2f m, cap %.0f deg), nouvelle approche",
                    nameOf(v), -s, self.fpLineRecS - s, py, -math.deg(pt))
            end
        end
        if predOk then
            self.fpLinePhase = nil
            self.fpLineRecS = nil
        elseif s <= -ADLoaderJob.LINE_APPROACH or backBlocked then
        -- [FP-FIN Chargeur-silo-prevision 1.4.8.6]
            if not backBlocked then
                log("%s : ligne silo : recul fini, nouvelle approche", nameOf(v))
            end
            self.fpLinePhase = nil
            self.fpLineRecS = nil
        -- [FP-FIN Chargeur-recul-braque 1.4.7.2]
        elseif self:fpBackBlocked(dt) then
            -- arrêt sur place, le recul reprend quand la voie est libre (Chargeur-recul-attente)
            v.ad.specialDrivingModule:stopVehicle()
            v.ad.specialDrivingModule:update(dt)
            return
        else
            self.shovelTarget = self.SHOVELSTATE_LOW
            -- [FP-DEBUT Chargeur-recul-braque 1.4.7.2]
            local rx, rz = px - hx * ADLoaderJob.LINE_BACK_AHEAD, pz - hz * ADLoaderJob.LINE_BACK_AHEAD
            local _, latR = lineCoords(e, dx, dz, rx, rz)
            -- (1.4.7.5) cap voulu plus doux en arrière (LINE_BACK_K, borné LINE_BACK_CAP_MAX) : zigzag en 1.4.7.3
            local capMaxR = math.rad(ADLoaderJob.LINE_BACK_CAP_MAX)
            local backK, backSteer = ADLoaderJob.LINE_BACK_K, ADLoaderJob.LINE_BACK_STEER
            if not articulated(v) then -- [Chargeur-silo-rigide 1.5.0.8] rigide : recul plus franc vers l'axe (réglé au banc)
                capMaxR, backK, backSteer = math.rad(ADLoaderJob.LINE_BACK_CAP_MAX_RIG), ADLoaderJob.LINE_BACK_K_RIG, ADLoaderJob.LINE_BACK_STEER_RIG
            end
            local wantR = math.max(-capMaxR, math.min(capMaxR, math.atan(backK * latR)))
            -- (1.4.8.6) cap de la machine entière : le saut de la partie avant ne compte plus dans l'écart
            wantR = wantR + ADLoaderJob.LINE_BODY * self:fpArtShare() * artG
            local wxR, wzR = dx * math.cos(wantR) - dz * math.sin(wantR), dz * math.cos(wantR) + dx * math.sin(wantR)
            local bx, bz = px - wxR * 10, pz - wzR * 10
            -- [FP-FIN Chargeur-recul-braque 1.4.7.2]
            local lx, lz = AutoDrive.getDriveDirection(v, bx, py, bz, node)
            -- [FP-DEBUT Chargeur-recul-doux 1.4.7.5]
            -- (30/11 17h44, log 1.4.7.3) recul braqué en zigzag (cap -27 / +46 / -15 / +37 deg) : braquage à fond dès 30 deg
            -- d'écart, trop vif en arrière sur l'articulée. Braquage à fond seulement à LINE_BACK_STEER deg, plus lent.
            self:driveInDirection(dt, backSteer, 0.6, 0.2, 20, true, false, -lx, -lz, ADLoaderJob.LINE_BACK_SPEED, 1)
            -- [FP-FIN Chargeur-recul-doux 1.4.7.5]
            return
        end
    end

    -- [FP-DEBUT Chargeur-murs-fourche 1.4.7.8] couloir le long d'un mur : alignement plus serré (LINE_TOL_WALL)
    local tol = ADLoaderJob.LINE_TOL
    if self.shovelOffsetCounter == 0 or (self.highestShovelOffsetCounter ~= nil and self.shovelOffsetCounter > self.highestShovelOffsetCounter) then
        tol = math.min(tol, ADLoaderJob.LINE_TOL_WALL)
    end
    local aligned = math.abs(latTip) <= tol and math.abs(head) <= ADLoaderJob.LINE_HEAD
    -- [FP-DEBUT Chargeur-silo-redresse 1.4.8.7]
    -- (30/11 20h10, log 1.4.8.6) « aligne (cote 0.05 m, cap -1 deg) », puis à l'arrêt pour poser la fourche la
    -- direction se redresse et la partie avant pivote : fourche à 0,15 m / -3 deg, elle bute sur le bout du mur
    -- (« bloque a l'entree … couloir decale »). Alignement jugé sur la fourche telle qu'elle sera une fois la
    -- machine redressée (cap de la machine entière) ; contrôle refait à l'arrêt, fourche posée.
    local faL = MathUtil.vector2Length(tx - px, tz - pz)
    local tbL = -math.rad(head) - self:fpArtShare() * self:fpArtAngle(node, dx, dz)
    local latTipS, headS = lat + faL * math.sin(tbL), -math.deg(tbL)
    if articulated(v) then
        aligned = math.abs(latTipS) <= tol and math.abs(headS) <= ADLoaderJob.LINE_HEAD
    else
        -- [Chargeur-silo-rigide 1.5.0.8] rigide : le châssis aussi sur la ligne (sinon il frotte le mur, godet aligné)
        aligned = aligned and math.abs(lat) <= tol + self:fpBodyTol()
    end
    -- [FP-FIN Chargeur-silo-redresse 1.4.8.7]
    -- [FP-FIN Chargeur-murs-fourche 1.4.7.8]
    -- 2. au bout de la ligne : alignée -> fourche en chargement puis chargement ; sinon recul
    if sTip >= -ADLoaderJob.LINE_END or self.fpLinePhase == "pose" then
        if aligned or self.fpLinePhase == "pose" then
            if self.fpLinePhase ~= "pose" then
                log("%s : ligne silo : aligne (cote %.2f m, cap %.0f deg ; redressee : cote %.2f m, cap %.0f deg), pose la fourche", nameOf(v), latTip, head, latTipS, headS)
                self.fpLinePhase = "pose"
            end
            self.shovelTarget = self.SHOVELSTATE_LOADING
            if self.shovelState ~= self.shovelTarget then
                v.ad.specialDrivingModule:stopVehicle()
                v.ad.specialDrivingModule:update(dt)
                return
            end
            -- [FP-DEBUT Chargeur-silo-redresse 1.4.8.7]
            -- fourche posée, à l'arrêt : encore alignée ? sinon recul (la nouvelle approche repart d'où elle est)
            -- (articulée : valeurs redressées, comme « aligne » ; redressée ou non à l'arrêt, même mesure)
            local chkLat, chkHead = latTip, head
            if articulated(v) then
                chkLat, chkHead = latTipS, headS
            end
            if math.abs(chkLat) > tol * ADLoaderJob.POSE_TOL or math.abs(chkHead) > ADLoaderJob.LINE_HEAD
                or (not articulated(v) and math.abs(lat) > (tol + self:fpBodyTol()) * ADLoaderJob.POSE_TOL) then -- [Chargeur-silo-rigide 1.5.0.8]
                log("%s : ligne silo : fourche partie de travers a l'arret (cote %.2f m, cap %.0f deg ; redressee : cote %.2f m, cap %.0f deg), recule", nameOf(v), latTip, head, latTipS, headS)
                self.fpLinePhase = "recul"
                self.fpLineRecS = s
                self.fpLinePred = nil
                self.fpBackStart = nil
                self.fpBackSince = nil
                self.fpBackWaitUntil = nil
                self.fpBackSensorSince = nil
                self.fpBackSensorLogged = nil
                v.ad.specialDrivingModule:stopVehicle()
                v.ad.specialDrivingModule:update(dt)
                return
            end
            -- [FP-FIN Chargeur-silo-redresse 1.4.8.7]
            log("%s : ligne silo : fourche posee (h %.2f m), chargement", nameOf(v), self:getShovelHeight())
            self.fpLinePhase = nil
            self.fpLinePre = nil -- (1.4.8.6)
            self.fpStuckSince = nil
            self.action = self.ACTION_LOAD
            return
        end
        log("%s : ligne silo : entree de travers (cote %.2f m, cap %.0f deg), recule", nameOf(v), latTip, head)
        self.fpLinePhase = "recul"
        self.fpLineRecS = s
        self.fpLinePred = nil
        self.fpBackStart = nil
        self.fpBackSince = nil
        self.fpBackWaitUntil = nil
        self.fpBackSensorSince = nil
        self.fpBackSensorLogged = nil
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        return
    end

    -- 3. fourche d'abord en bas (à plat), puis approche
    self.shovelTarget = self.SHOVELSTATE_LOW
    if self.shovelState ~= self.shovelTarget then
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        return
    end

    -- [FP-DEBUT Chargeur-silo-prevision 1.4.8.6]
    -- une fois par approche : si la prévision arrive déjà de travers à l'entrée, recul tout de suite (pas d'aller
    -- jusqu'à l'entrée pour rien) ; pas au-delà du point d'approche
    if not self.fpLinePre and self.fpLinePhase == nil then
        self.fpLinePre = true
        -- (1.4.8.8) seulement tournée vers le silo (log 1.4.8.6 20h15:52 : dos au silo, cap 152 deg, prévision « ? »,
        -- recul quand même) ; départ près de l'entrée compris (log 20h09 : fourche à 2,8 m, contrôle sauté)
        if s > -ADLoaderJob.LINE_APPROACH + ADLoaderJob.LINE_PRED_MIN and sTip < -ADLoaderJob.LINE_END - 0.3
            and math.abs(head) <= ADLoaderJob.LINE_PRE_HEAD then
            self.fpLinePred = nil
            local _, pyP, ptP = self:fpLinePredictOk(s, lat, -math.rad(head), self:fpArtAngle(node, dx, dz), MathUtil.vector2Length(tx - px, tz - pz))
            local bodyP = pyP ~= nil and not articulated(v) and math.abs(pyP - faL * math.sin(ptP)) > tol + self:fpBodyTol() -- [Chargeur-silo-rigide 1.5.0.8]
            if pyP ~= nil and (math.abs(pyP) > tol or math.abs(math.deg(ptP)) > ADLoaderJob.LINE_HEAD or bodyP) then
                log("%s : ligne silo : d'ici l'entree serait de travers (prevision : fourche cote %s m, cap %s deg), recule d'abord", nameOf(v),
                    pyP ~= nil and string.format("%.2f", pyP) or "?", ptP ~= nil and string.format("%.0f", -math.deg(ptP)) or "?")
                self.fpLinePhase = "recul"
                self.fpLineRecS = s
                self.fpLinePred = nil
                self.fpBackStart = nil
                self.fpBackSince = nil
                self.fpBackWaitUntil = nil
                self.fpBackSensorSince = nil
                self.fpBackSensorLogged = nil
                v.ad.specialDrivingModule:stopVehicle()
                v.ad.specialDrivingModule:update(dt)
                return
            end
        end
    end
    -- [FP-FIN Chargeur-silo-prevision 1.4.8.6]
    -- 4. cap voulu vers la ligne (voir Chargeur-cap-ligne)
-- [FP-DEBUT Chargeur-cap-ligne 1.4.6.9]
    local ax, az = px + hx * ADLoaderJob.LINE_CAP_AHEAD, pz + hz * ADLoaderJob.LINE_CAP_AHEAD
    local _, latA = lineCoords(e, dx, dz, ax, az)
    if articulated(v) and ADLoaderJob.LINE_AHEAD_BODY then
        latA = lat + ADLoaderJob.LINE_CAP_AHEAD * math.sin(tbL) -- (1.4.8.7) point devant pris sur le cap redressé
    end
    local want = -math.atan((articulated(v) and ADLoaderJob.LINE_CAP_K_ART or ADLoaderJob.LINE_CAP_K) * latA)
    local capMax = math.rad(ADLoaderJob.LINE_CAP_MAX)
    want = math.max(-capMax, math.min(capMax, want))
    -- (1.4.8.6) cap de la machine entière, comme la prévision (fpSiloAim)
    want = want + ADLoaderJob.LINE_BODY * self:fpArtShare() * self:fpArtAngle(node, dx, dz)
    -- direction voulue = axe de la ligne tourné de want vers le côté « cote positive » (-dz, dx)
    local wx, wz = dx * math.cos(want) - dz * math.sin(want), dz * math.cos(want) + dx * math.sin(want)
    self.targetPoint = { x = px + wx * 10, z = pz + wz * 10 }
-- [FP-FIN Chargeur-cap-ligne 1.4.6.9]
    self.driveStrategy = self.DRIVESTRATEGY_FORWARDS
    local speed = ADLoaderJob.LINE_SPEED
    if sTip > -10 then
        speed = 4
    end
    local lx, lz = AutoDrive.getDriveDirection(v, self.targetPoint.x, py, self.targetPoint.z, node)
    self:driveInDirection(dt, 30, 0.6, 0.2, 20, true, true, lx, lz, speed, 1)
end

-- [FP-DEBUT Chargeur-couloir-mur 1.4.7.1]
-- (30/11 16h29 et 16h44, logs 1.4.6.8 / 1.4.6.9, L180H + fourche Albutt) alignée sur le couloir (0,15 m, 0 deg), la
-- fourche entre de 1 à 2 m puis bloque à 0 % : sur les captures, son bout touche la fin du mur. Le couloir (largeur
-- fourche + réglage, à 0,8 m du bord de la zone du silo) est trop près du mur pour cette fourche. Correctif : blocage
-- à l'entrée (fourche à moins de LANE_STUCK_DEPTH m dans le silo, godet vide) -> ce couloir est décalé de
-- LANE_SHIFT_STEP m vers le milieu du silo (au plus LANE_SHIFT_MAX m, jamais au-delà du milieu), pour tout le travail.
-- [FP-DEBUT Chargeur-couloir-mur2 1.4.7.4]
ADLoaderJob.LANE_WALL_EXTRA = 1.0
ADLoaderJob.fpLaneShiftMem = ADLoaderJob.fpLaneShiftMem or {}
function LoaderTask:fpLaneShiftTable()
    local key = self.targetBunker or self.fpSource or self
    local t = ADLoaderJob.fpLaneShiftMem[key]
    if t == nil then
        t = {}
        ADLoaderJob.fpLaneShiftMem[key] = t
    end
    return t
end
-- [FP-FIN Chargeur-couloir-mur2 1.4.7.4]

-- [FP-DEBUT Chargeur-murs-mesures 1.4.7.5]
-- (30/11 17h49) passage réel entre les deux murs mesuré en jeu à l'entrée (rayons horizontaux depuis le milieu, de
-- WALL_S_FROM à WALL_S_TO m autour de l'entrée, à plusieurs hauteurs : marches comprises), largeur réelle de la fourche
-- mesurée de la même façon ; couloir le long d'un mur = bord de la fourche à WALL_MARGIN m du mur. Chaque silo a sa
-- mesure (gardée pour la partie).
ADLoaderJob.WALL_MARGIN = 0.20 -- (1.4.9.6 : 0,05 -> 0,10 ; 1.5.0.8 : 0,10 -> 0,20, capture 1/12 18h03, roue contre le mur)
ADLoaderJob.LINE_BACK_CAP_MAX_RIG = 45 -- [Chargeur-silo-rigide 1.5.0.8] rigide, recul vers l'axe : cap voulu borné (articulée : 15)
ADLoaderJob.LINE_BACK_K_RIG = 0.5        -- gain sur l'écart (articulée : 0,25)
ADLoaderJob.LINE_BACK_STEER_RIG = 30     -- braquage à fond à 30 deg d'écart (articulée : 70)
ADLoaderJob.LINE_BODY_MAX = 0.25 -- [Chargeur-silo-rigide 1.5.0.8] rigide : plafond de cet écart
ADLoaderJob.LINE_BODY_TOL = 0.10 -- [Chargeur-silo-rigide 1.5.0.8] rigide : écart du châssis accepté en plus de la tolérance du couloir
ADLoaderJob.LINE_TOL_WALL = 0.10 -- (1.4.7.8) écart d'alignement accepté sur un couloir le long d'un mur
ADLoaderJob.WALL_S_FROM = -2
ADLoaderJob.WALL_S_TO = 2
ADLoaderJob.WALL_HEIGHTS = { 0.3, 0.8, 1.5 }
ADLoaderJob.fpWallMem = ADLoaderJob.fpWallMem or {}

function LoaderTask:fpRayCb(hitObjectId, x, y, z, distance)
    if hitObjectId ~= nil and hitObjectId ~= 0 and distance ~= nil then
        local obj = g_currentMission ~= nil and g_currentMission.getNodeObject ~= nil and g_currentMission:getNodeObject(hitObjectId) or nil
        local keep
        if self.fpRayOnly ~= nil then
            keep = obj == self.fpRayOnly or obj == self.vehicle
        else
            -- murs : engins et objets mobiles ignorés (la chargeuse elle-même, une benne...)
            keep = obj == nil or not (obj.isa ~= nil and Vehicle ~= nil and obj:isa(Vehicle))
        end
        if keep and (self.fpRayDist == nil or distance < self.fpRayDist) then
            self.fpRayDist = distance
        end
    end
    return true
end

function LoaderTask:fpRay(x, y, z, dx, dz, len, mask, only)
    self.fpRayDist = nil
    self.fpRayOnly = only
    if raycastAll ~= nil then
        raycastAll(x, y, z, dx, 0, dz, len, "fpRayCb", self, mask)
    else
        raycastClosest(x, y, z, dx, 0, dz, len, "fpRayCb", self, mask)
    end
    self.fpRayOnly = nil
    return self.fpRayDist
end

-- largeur réelle de la fourche (rayons vers la fourche depuis ses côtés), nil si pas mesurable
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3]
-- (30/11 18h51, log 1.4.8.2) fourche repliable : « deplie l'outil » à 18:50:34, murs et fourche mesurés 3 s après
-- (mesure 0,00, gabarit 4,35 m gardé), fourche ouverte plus large : alignée à 0,00 m elle bute au bout du mur.
-- La fourche n'est mesurée qu'OUVERTE (outil déplié), les couloirs le long des murs ne sont posés qu'à ce moment
-- (marge fixe en attendant). Rayons sur toutes les couches de collision (seul l'outil est retenu), de 6 m de chaque
-- côté, grille plus serrée. Mesure ratée sur un outil repliable : FOLD_EXTRA m ajoutés au gabarit. Mesure refaite
-- si l'outil change.
ADLoaderJob.FOLD_EXTRA = 1.0
ADLoaderJob.FORK_RAY_SIDE = 6

function LoaderTask:fpToolOpen()
    local o = self.shovel
    local f = o ~= nil and o.spec_foldable or nil
    if f == nil or f.foldingParts == nil or #f.foldingParts == 0 or o.getIsUnfolded == nil then
        return true
    end
    return o:getIsUnfolded() == true
end
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]

-- [FP-DEBUT Chargeur-fourche-capteur 1.4.8.4]
-- largeur de l'outil (m) mesurée par ADDimensionSensor, nil si pas mesurable ; 2 x le plus grand côté depuis l'axe
function LoaderTask:fpForkSensorWidth()
    local o = self.shovel
    if o == nil or ADDimensionSensor == nil or o.size == nil or o.components == nil or o.components[1] == nil then
        return nil
    end
    if self.fpForkSensorFor == o then
        return self.fpForkSensorW
    end
    self.fpForkSensorFor = o
    self.fpForkSensorW = nil
    local hadAd = o.ad ~= nil
    o.ad = o.ad or {}
    local keep = o.ad.adDimensions
    o.ad.adDimensions = {}
    local ok = pcall(function()
        ADDimensionSensor:new(o):getRealVehicleDimensions()
    end)
    local d = o.ad.adDimensions
    o.ad.adDimensions = keep
    if not hadAd then
        o.ad = nil -- (1.4.8.5) l'outil est rendu comme il était
    end
    local add = AutoDrive.DIMENSION_ADDITION or 0
    local l, r = (d.maxWidthLeft or 0) - add, (d.maxWidthRight or 0) - add
    log("%s : capteur de dimensions sur l'outil : gauche %.2f m, droite %.2f m (%s)", nameOf(self.vehicle), l, r, ok and "ok" or "erreur")
    if ok and l > 0.5 and r > 0.5 then
        self.fpForkSensorW = 2 * math.max(l, r)
    end
    return self.fpForkSensorW
end
-- [FP-FIN Chargeur-fourche-capteur 1.4.8.4]

function LoaderTask:fpForkRealWidth()
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3]
    if not self:fpToolOpen() then
        return nil
    end
    if self.fpForkWFor ~= self.shovel then
        self.fpForkW = nil
        self.fpForkWFor = self.shovel
    end
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]
    if self.fpForkW ~= nil then
        return self.fpForkW > 0 and self.fpForkW or nil
    end
    self.fpForkW = 0
    local fork = self.shovel ~= nil and self.shovel.spec_shovel ~= nil and self.shovel.spec_shovel.shovelDischargeInfo ~= nil and self.shovel.spec_shovel.shovelDischargeInfo.node or nil
    if fork == nil or raycastClosest == nil or CollisionFlag == nil then
        return nil
    end
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3]
    local mask = 4294967295
    local side = ADLoaderJob.FORK_RAY_SIDE
    local x, y, z = getWorldTranslation(fork)
    local ux, _, uz = localDirectionToWorld(fork, 1, 0, 0)
    local fx, _, fz = localDirectionToWorld(fork, 0, 0, 1)
    local half = { 0, 0 }
    for i, sg in ipairs({ 1, -1 }) do
        for back = -2.5, 1.5, 0.25 do
            for dy = -0.5, 1.5, 0.25 do
                local ox, oz = x + fx * back + ux * sg * side, z + fz * back + uz * sg * side
                local d = self:fpRay(ox, y + dy, oz, -ux * sg, -uz * sg, side, mask, self.shovel)
                if d ~= nil then
                    half[i] = math.max(half[i], side - d)
                end
            end
        end
    end
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]
    if half[1] > 0.3 and half[2] > 0.3 then
        self.fpForkW = half[1] + half[2]
        self.fpForkOff = (half[1] - half[2]) / 2
    end
    log("%s : fourche mesuree : largeur %.2f m (jeu %.2f m)", nameOf(self.vehicle), self.fpForkW, self.shovelWidthTool or -1)
    return self.fpForkW > 0 and self.fpForkW or nil
end

function LoaderTask:fpMeasureWalls()
    local key = self.targetBunker
    if key == nil then
        return nil
    end
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3] pas de mesure tant que l'outil n'est pas déplié ; refaite si l'outil change
    if not self:fpToolOpen() then
        return nil
    end
    local mem = ADLoaderJob.fpWallMem[key]
    if mem ~= nil and mem.tool == self.shovel then
        return mem.ok and mem or nil
    end
    mem = { ok = false, tool = self.shovel }
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]
    ADLoaderJob.fpWallMem[key] = mem
    if raycastClosest == nil or CollisionFlag == nil then
        return nil
    end
    local p1, p2 = self:getTargetBunkerLoadingSide()
    local e, dx, dz = self:fpLine()
    if p1 == nil or p2 == nil or e == nil then
        return nil
    end
    local L = MathUtil.vector2Length(p2.x - p1.x, p2.z - p1.z)
    if L < 1 then
        return nil
    end
    local ux, uz = (p2.x - p1.x) / L, (p2.z - p1.z) / L
    -- sens « vers le fond » : celui de la ligne de chargement
    local mx, mz = (p1.x + p2.x) / 2, (p1.z + p2.z) / 2
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0)
    local reach = L / 2 + 2
    local dA, dB = reach, reach
    local hits = 0
    for s = ADLoaderJob.WALL_S_FROM, ADLoaderJob.WALL_S_TO, 0.5 do
        local x, z = mx + dx * s, mz + dz * s
        local ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
        if AutoDrive.getTerrainHeightAtWorldPos ~= nil then
            ground = AutoDrive:getTerrainHeightAtWorldPos(x, z, ground) or ground
        end
        for _, h in ipairs(ADLoaderJob.WALL_HEIGHTS) do
            local a = self:fpRay(x, ground + h, z, -ux, -uz, reach, mask)
            local b = self:fpRay(x, ground + h, z, ux, uz, reach, mask)
            if a ~= nil then
                dA = math.min(dA, a)
                hits = hits + 1
            end
            if b ~= nil then
                dB = math.min(dB, b)
                hits = hits + 1
            end
        end
    end
    if dA >= reach or dB >= reach then
        log("%s : murs du silo pas trouves (%d touches), marge fixe gardee", nameOf(self.vehicle), hits)
        return nil
    end
    -- [FP-DEBUT Chargeur-murs-fourche 1.4.7.8]
    -- (30/11 18h28, log 1.4.7.7) mesure de la fourche ratée (0,00 m), largeur du jeu 4,10 m (zone de chargement seule) :
    -- couloir posé pour 4,10 m et la fourche touche quand même. Largeur gardée = la plus grande de : mesure, zone de
    -- chargement du jeu, gabarit de l'outil (size.width de la fourche). Marge au mur = WALL_MARGIN + LINE_TOL_WALL
    -- (écart d'alignement accepté sur ces couloirs).
    local sizeW = self.shovel ~= nil and self.shovel.size ~= nil and self.shovel.size.width or 0
    local W = math.max(self:fpForkRealWidth() or 0, self.shovelWidthTool or 0, sizeW)
-- [FP-DEBUT Chargeur-fourche-capteur 1.4.8.4]
    -- largeur de l'outil ouvert par le capteur de dimensions déjà dans le mod (plans de contact avancés depuis l'axe
    -- de l'outil jusqu'à ne plus le toucher) ; les dimensions gardées pour la route ne sont pas changées
    local sensorW = self:fpForkSensorWidth()
    W = math.max(W, sensorW or 0)
-- [FP-FIN Chargeur-fourche-capteur 1.4.8.4]
    if W <= 0 then
        W = 3
    end
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3]
    local fold = self.shovel ~= nil and self.shovel.spec_foldable or nil
    if (self.fpForkW or 0) <= 0 and sensorW == nil and fold ~= nil and fold.foldingParts ~= nil and #fold.foldingParts > 0 then
        W = W + ADLoaderJob.FOLD_EXTRA
        log("%s : fourche repliable pas mesuree : %.1f m ajoutes au gabarit", nameOf(self.vehicle), ADLoaderJob.FOLD_EXTRA)
    end
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]
    log("%s : largeur fourche gardee %.2f m (mesure %.2f, capteur %.2f, zone jeu %.2f, gabarit %.2f)", nameOf(self.vehicle), W, self.fpForkW or 0, sensorW or 0, self.shovelWidthTool or 0, sizeW)
    -- [FP-FIN Chargeur-murs-fourche 1.4.7.8]
    local wallA = L / 2 - dA -- depuis p1
    local wallB = L / 2 + dB
    mem.minOffA = wallA + ADLoaderJob.WALL_MARGIN + ADLoaderJob.LINE_TOL_WALL + W / 2
    mem.minOffB = (L - wallB) + ADLoaderJob.WALL_MARGIN + ADLoaderJob.LINE_TOL_WALL + W / 2
    if mem.minOffA > L / 2 or mem.minOffB > L / 2 then
        log("%s : passage %.2f m plus etroit que la fourche %.2f m, marge fixe gardee", nameOf(self.vehicle), wallB - wallA, W)
        return nil
    end
    mem.ok = true
    mem.W = W -- [Chargeur-couloir-sonde 1.5.1.8]
    log("%s : murs mesures : passage %.2f m (zone du silo %.2f m, murs a %.2f / %.2f m des bords), fourche %.2f m, couloirs du bord a %.2f / %.2f m",
        nameOf(self.vehicle), wallB - wallA, L, wallA, L - wallB, W, mem.minOffA, mem.minOffB)
    return mem
end
-- [FP-FIN Chargeur-murs-mesures 1.4.7.5]

-- [FP-DEBUT Chargeur-couloir-sonde 1.5.1.8]
-- (1/12 18h34 et 19h02, traces 1.5.1.4 / 1.5.1.7, télescopique + godet 2,69 m) aligné sur le couloir 0 (0,02 m,
-- -1 deg), bord du godet prévu à 0,45 m du mur, il bute 1 m dans le silo sur les marches du bout du mur droit (godet
-- qui monte de 0,06 à 1,32 m, 0 km/h). Les murs sont mesurés depuis le milieu de l'entrée ; le chemin du godet le
-- long du mur n'était pas regardé. Maintenant, une fois par couloir et par outil : rayons le long des deux bords du
-- chemin du godet (bord + WALL_MARGIN), de LANE_PROBE_BACK m avant l'entrée à LANE_PROBE_IN m dedans, à
-- LANE_PROBE_HEIGHTS m du sol ; un bord touché -> couloir décalé de LANE_PROBE_STEP m vers le milieu, sonde refaite
-- (au plus LANE_SHIFT_MAX). Les deux bords touchés : pas un mur (tas, engin), rien n'est décalé.
ADLoaderJob.LANE_PROBE_BACK = 4
ADLoaderJob.LANE_PROBE_IN = 4
ADLoaderJob.LANE_PROBE_HEIGHTS = { 0.15, 0.4, 0.8, 1.4 }
ADLoaderJob.LANE_PROBE_STEP = 0.2

function LoaderTask:fpLaneProbeSide(e, dx, dz, sgn, half, gy)
    local nx, nz = -dz * sgn, dx * sgn
    local x0 = e.x - dx * ADLoaderJob.LANE_PROBE_BACK + nx * half
    local z0 = e.z - dz * ADLoaderJob.LANE_PROBE_BACK + nz * half
    local len = ADLoaderJob.LANE_PROBE_BACK + ADLoaderJob.LANE_PROBE_IN
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0)
    local best
    for _, h in ipairs(ADLoaderJob.LANE_PROBE_HEIGHTS) do
        local d = self:fpRay(x0, gy + h, z0, dx, dz, len, mask)
        if d ~= nil and (best == nil or d < best) then
            best = d
        end
    end
    return best
end

-- true = couloir changé (la ligne a bougé)
function LoaderTask:fpLaneProbe()
    if raycastClosest == nil or CollisionFlag == nil or self.shovel == nil then
        return false
    end
    local t = self:fpLaneShiftTable()
    local lane = self.shovelOffsetCounter or 0
    t.probe = t.probe or {}
    if t.probe[lane] == self.shovel then
        return false
    end
    local m = self:fpMeasureWalls()
    if m == nil or m.W == nil then
        return false -- murs pas encore mesurés (outil pas ouvert) : sonde plus tard
    end
    t.probe[lane] = self.shovel
    self.fpLaneShift = t
    local gy = self:fpWheelGroundY()
    local half = m.W / 2 + ADLoaderJob.WALL_MARGIN
    local moved = false
    for _ = 1, 20 do
        local e, dx, dz = self:fpLine()
        if e == nil then
            break
        end
        local y = gy or getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, e.x, 0, e.z)
        local hl = self:fpLaneProbeSide(e, dx, dz, 1, half, y)
        local hr = self:fpLaneProbeSide(e, dx, dz, -1, half, y)
        local cur = t[lane] or 0
        if hl == nil and hr == nil then
            log("%s : couloir %d : chemin du godet libre (bords a %.2f m de la ligne, decalage %.1f m)", nameOf(self.vehicle), lane, half, cur)
            break
        end
        if hl ~= nil and hr ~= nil then
            log("%s : couloir %d : les deux bords du chemin touchent (%.1f / %.1f m), pas un mur, rien de decale", nameOf(self.vehicle), lane, hl, hr)
            break
        end
        if cur + ADLoaderJob.LANE_PROBE_STEP > ADLoaderJob.LANE_SHIFT_MAX + 0.01 then
            log("%s : couloir %d : bord du chemin touche a %.1f m, deja decale de %.1f m (au plus)", nameOf(self.vehicle), lane, hl or hr, cur)
            break
        end
        t[lane] = cur + ADLoaderJob.LANE_PROBE_STEP
        moved = true
        log("%s : couloir %d : bord du chemin du godet touche a %.1f m de la sonde (%.1f m avant l'entree), couloir decale de %.1f m vers le milieu",
            nameOf(self.vehicle), lane, hl or hr, ADLoaderJob.LANE_PROBE_BACK, t[lane])
    end
    return moved
end
-- [FP-FIN Chargeur-couloir-sonde 1.5.1.8]

function LoaderTask:fpLaneStuck()
    if (self.shovelFillLevel or 0) > 0.05 then
        return
    end
    local e, dx, dz = self:fpLine()
    if e == nil or self.shovel == nil then
        return
    end
    local tx, _, tz = getWorldTranslation(self.shovel.spec_shovel.shovelDischargeInfo.node)
    local sTip = lineCoords(e, dx, dz, tx, tz)
    if sTip < -1 or sTip > ADLoaderJob.LANE_STUCK_DEPTH then
        return
    end
    self.fpLaneShift = self:fpLaneShiftTable() -- (1.4.7.4) gardé pour ce silo entre deux lancements
    local lane = self.shovelOffsetCounter or 0
    local cur = self.fpLaneShift[lane] or 0
    if cur >= ADLoaderJob.LANE_SHIFT_MAX then
        log("%s : couloir %d deja decale de %.1f m, bloque encore a l'entree (fourche %.1f m dans le silo)", nameOf(self.vehicle), lane, cur, sTip)
        return
    end
    self.fpLaneShift[lane] = cur + ADLoaderJob.LANE_SHIFT_STEP
    log("%s : bloque a l'entree (fourche %.1f m dans le silo, godet vide) : couloir %d decale de %.1f m vers le milieu", nameOf(self.vehicle), sTip, lane, self.fpLaneShift[lane])
end

function LoaderTask:getTargetForShovelOffset(inFront)
    local offsetToUse = self.shovelOffsetCounter
    local fromOtherSide = false
    if self.shovelOffsetCounter > self.highestShovelOffsetCounter then
        offsetToUse = 0
        fromOtherSide = true
    end
    local offset = (self.shovelWidth * (0.5 + offsetToUse)) + self.SHOVEL_WIDTH_OFFSET
    -- [FP-DEBUT Chargeur-couloir-mur2 1.4.7.4]
    -- (30/11 17h44, log 1.4.7.3) fourche alignée à 0,02 m / 1 deg sur le couloir 0, elle bute quand même à l'entrée
    -- (fourche -0,1 m) : le couloir le long d'un mur est trop près de son bout (marches). Couloirs le long d'un mur
    -- (premier de chaque côté) : LANE_WALL_EXTRA m de plus vers le milieu dès le départ ; décalage appris gardé
    -- pour ce silo même après arrêt et relance du travail (avant : perdu, le premier godet butait à chaque fois).
    self.fpLaneShift = self:fpLaneShiftTable()
    local shift = self.fpLaneShift[self.shovelOffsetCounter] or 0
    -- [FP-DEBUT Chargeur-murs-mesures 1.4.7.5]
    -- murs mesurés : couloir le long d'un mur posé à WALL_MARGIN m du mur (fourche réelle), sinon marge fixe 1.4.7.4
    local m = self:fpMeasureWalls()
    if m ~= nil then
        local minOff = (fromOtherSide and m.minOffB or m.minOffA)
        if offsetToUse == 0 then
            offset = minOff
        elseif offset < minOff then
            offset = minOff
        end
    elseif offsetToUse == 0 then
        shift = shift + ADLoaderJob.LANE_WALL_EXTRA
    end
    -- [FP-FIN Chargeur-murs-mesures 1.4.7.5]
    -- [FP-FIN Chargeur-couloir-mur2 1.4.7.4]
    if shift > 0 then
        local p1, p2 = self:getTargetBunkerLoadingSide()
        if p1 ~= nil and p2 ~= nil then
            local half = MathUtil.vector2Length(p1.x - p2.x, p1.z - p2.z) / 2
            if offset < half then
                offset = math.min(offset + shift, half)
            else
                offset = math.max(offset - shift, half)
            end
        end
    end
    return self:getPointXInFrontAndYOffsetFromBunker(inFront, offset, fromOtherSide)
end
-- [FP-FIN Chargeur-couloir-mur 1.4.7.1]

-- chargement : bloqué STUCK_TIME ms -> sort vider
local fpStopBeforeLigne = LoaderTask.checkForStopLoading
function LoaderTask:checkForStopLoading()
    if fpStopBeforeLigne(self) then
        self.fpStuckSince = nil
        return true
    end
    local kmh = math.abs((self.vehicle.lastSpeedReal or 0) * 3600)
    local now = g_time or 0
    if kmh >= 0.5 then
        self.fpStuckSince = nil
        return false
    end
    self.fpStuckSince = self.fpStuckSince or now
    if now - self.fpStuckSince >= ADLoaderJob.STUCK_TIME then
        log("%s : bloque %d s dans le silo a %d %%, sort", nameOf(self.vehicle), ADLoaderJob.STUCK_TIME / 1000,
            math.floor((self.shovelFillLevel or 0) * 100 + 0.5))
-- [FP-DEBUT Chargeur-couloir-mur 1.4.7.1]
        self:fpLaneStuck()
-- [FP-FIN Chargeur-couloir-mur 1.4.7.1]
        self.fpStuckSince = nil
        return true
    end
    return false
end
-- [FP-FIN Chargeur-ligne-sol 1.4.4.6]

-- [FP-DEBUT Chargeur-inverseur2 1.4.4.9]
-- (29/11 21h04, log 1.4.4.7) À-coups AV / AR sans dépasser 1 km/h : la 1.4.4.7 remettait l'inverseur en AVANT à
-- chaque image (1285 fois en une minute). Le jeu, lui, choisit le sens tout seul pour un ouvrier (inverseur
-- automatique : WheelsUtil.updateWheelsPhysics, VehicleMotor:updateGear -> changeDirection(-1) dès que la marche
-- arrière est demandée sous 1 km/h). Les deux se battaient : marche arrière impossible, à-coups.
-- Correctif : l'inverseur n'est touché que si le jeu ne le gère pas (inverseur manuel actif,
-- getIsManualDirectionChangeActive) et il est alors mis dans le sens DEMANDÉ (avant ou arrière), jamais forcé en
-- avant. Logs : réglages lus au départ, sens demandé / inverseur / vitesse chaque seconde, chaque changement.
local function fpWantDir(v)
    if v.ad ~= nil and v.ad.fpWantForward == false then
        return -1
    end
    return 1
end

local fpDriveBeforeInverseur = AutoDrive.driveInDirection
function AutoDrive.driveInDirection(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
    if self ~= nil and self.ad ~= nil and self.ad.fpLoaderGear then
        self.ad.fpWantForward = moveForwards ~= false
        self.ad.fpWantAcc = allowedToDrive and acceleration or 0
-- [FP-DEBUT Chargeur-sens-mesure 1.4.5.3]
        if self.ad.fpSenseFlip then
            -- même braquage des roues, sens de marche donné au jeu inversé
            moveForwards = not (moveForwards ~= false)
            if lx ~= nil then
                lx = -lx
            end
        end
-- [FP-FIN Chargeur-sens-mesure 1.4.5.3]
    end
    return fpDriveBeforeInverseur(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
end

function LoaderTask:fpGearInfo()
    local v = self.vehicle
    local motor = v.getMotor ~= nil and v:getMotor() or nil
    local manual = false
    if v.getIsManualDirectionChangeActive ~= nil then
        local ok, m = pcall(v.getIsManualDirectionChangeActive, v)
        manual = ok and m == true
    end
    local rev = v.spec_drivable ~= nil and v.spec_drivable.reverserDirection or nil
    return motor, manual, rev
end

-- [FP-DEBUT Chargeur-sens-mesure 1.4.5.3]
-- (29/11 21h31, log 1.4.5.2) Marche arrière demandée (gaz 0,6, inverseur du jeu sur -1) : la L180H part en AVANT à
-- 5 km/h, le jeu freine, repart en avant (« avance et s'arrête toutes les 2 s »), fourche remplie dans le silo au
-- lieu de reculer. En 1.4.4.7 (21h02) : marche avant demandée -> 4,5 km/h en arrière. Le sens réel est l'inverse
-- du sens demandé sur cette machine.
-- Correctif : sens mesuré. Gaz demandé, machine qui ACCÉLÈRE dans le sens opposé (plus de SENSE_MIN_KMH km/h et
-- plus vite qu'au début) pendant SENSE_TIME ms -> sens donné au jeu inversé pour cette machine (même braquage des
-- roues). Même contrôle ensuite : si le sens redevient faux, il est remis. Chaque inversion est notée au log.
ADLoaderJob.SENSE_TIME = 2000
ADLoaderJob.SENSE_MAX_FIX = 3
ADLoaderJob.SENSE_MIN_KMH = 1.5

function LoaderTask:fpCheckSense(dt)
-- [FP-DEBUT Chargeur-sens-force 1.4.5.7]
    -- (29/11 21h44-21h50, log 1.4.5.4) Ce n'est pas un sens inversé : le PREMIER sens demandé marche toujours
    -- (21h49:13 AR confirmé, 21h49:41 AV confirmé), mais au changement de sens la machine continue dans l'ancien
    -- (21h49:21 AV demandé -> AR 2 à 5 km/h ; 21h49:52 AR demandé -> AV 2,5 puis 5,2 km/h), alors que l'inverseur
    -- du jeu affiche déjà le nouveau sens. L'inversion mesurée (1.4.5.3) et le verrou (1.4.5.4) sont enlevés.
    -- Correctif : machine qui roule à l'envers du sens demandé (gaz, plus de 1 km/h) pendant SENSE_TIME ms en tout
    -- -> sens remis de force dans la boîte (changeDirection(sens, true) : boîte au neutre puis rapport du bon sens),
    -- au plus SENSE_MAX_FIX fois par demande. Log avec l'état de la boîte (rapport, rapport visé, groupe, ratio).
    local v = self.vehicle
    if v.ad == nil or v.ad.fpWantForward == nil then
        return
    end
    v.ad.fpSenseFlip = nil
    local want = v.ad.fpWantForward and 1 or -1
    local kmh = math.abs((v.lastSpeedReal or 0) * 3600)
    local mv = v.movingDirection or 0
    if self.fpSenseWant ~= want then
        self.fpSenseWant, self.fpSenseWrong, self.fpSenseFixes = want, 0, 0
    end
    local wrong = (v.ad.fpWantAcc or 0) > 0.05 and mv ~= 0 and mv ~= want and kmh >= 1
    if not wrong then
        if mv == want and kmh >= 2 then
            self.fpSenseWrong = 0
        end
        return
    end
    self.fpSenseWrong = (self.fpSenseWrong or 0) + (dt or 0)
    if self.fpSenseWrong < ADLoaderJob.SENSE_TIME or (self.fpSenseFixes or 0) >= ADLoaderJob.SENSE_MAX_FIX then
        return
    end
    self.fpSenseWrong = 0
    self.fpSenseFixes = (self.fpSenseFixes or 0) + 1
    local motor = v.getMotor ~= nil and v:getMotor() or nil
    if motor == nil or motor.changeDirection == nil then
        return
    end
    local function box()
        return string.format("inverseur %s, rapport %s vise %s, groupe %s, ratio %s..%s, sens par rapport %s, par groupe %s",
            tostring(motor.currentDirection), tostring(motor.gear), tostring(motor.targetGear), tostring(motor.activeGearGroupIndex),
            tostring(motor.minGearRatio), tostring(motor.maxGearRatio), tostring(motor.directionChangeUseGear), tostring(motor.directionChangeUseGroup))
    end
    local before = box()
    local ok, err = pcall(motor.changeDirection, motor, want, true)
    log("%s : roule %s a %.1f km/h alors que %s demande, sens remis de force (%d/%d) : avant %s ; apres %s%s", nameOf(v),
        mv > 0 and "AV" or "AR", kmh, want > 0 and "AV" or "AR", self.fpSenseFixes, ADLoaderJob.SENSE_MAX_FIX, before, box(),
        ok and "" or (" ; erreur " .. tostring(err)))
-- [FP-FIN Chargeur-sens-force 1.4.5.7]
end
-- [FP-FIN Chargeur-sens-mesure 1.4.5.3]

function LoaderTask:fpForwardGear(dt)
    local v = self.vehicle
    if v.ad ~= nil then
        v.ad.fpLoaderGear = true
    end
    local motor, manual, rev = self:fpGearInfo()
    if motor == nil then
        return
    end
    if not self.fpGearInfoLogged then
        self.fpGearInfoLogged = true
        log("%s : inverseur au depart : sens %s, inverseur manuel %s, ouvrier %s, sens du poste %s, boite %s, mode inverseur %s, transmission %s, sens inverse mesure %s",
            nameOf(v), tostring(motor.currentDirection), tostring(manual),
            tostring(v.getIsAIActive ~= nil and v:getIsAIActive() or "?"), tostring(rev),
            tostring(motor.gearShiftMode), tostring(motor.directionChangeMode), tostring(motor.transmissionDirection),
            tostring(v.ad ~= nil and v.ad.fpSenseFlip == true))
    end
    local now = g_time or 0
    if now - (self.fpGearTrace or -1e9) >= ADLoaderJob.TRACE_TIME then
        self.fpGearTrace = now
        local mv = v.movingDirection or 0
        log("%s : sens demande %s (gaz %.2f), inverseur %s, roule %s %.1f km/h, inverseur manuel %s, changements FarmPilot %d, sens inverse %s, rapport %s vise %s, groupe %s",
            nameOf(v), fpWantDir(v) > 0 and "AV" or "AR", (v.ad ~= nil and v.ad.fpWantAcc) or 0, tostring(motor.currentDirection),
            mv > 0 and "AV" or (mv < 0 and "AR" or "arret"), math.abs((v.lastSpeedReal or 0) * 3600), tostring(manual), self.fpGearCount or 0,
            tostring(v.ad ~= nil and v.ad.fpSenseFlip == true), tostring(motor.gear), tostring(motor.targetGear),
            tostring(motor.activeGearGroupIndex))
    end
-- [FP-DEBUT Chargeur-sens-mesure 1.4.5.3]
    self:fpCheckSense(dt)
-- [FP-FIN Chargeur-sens-mesure 1.4.5.3]
    -- inverseur automatique (cas normal d'un ouvrier) : le jeu choisit le sens, on n'y touche pas
    if not manual or motor.changeDirection == nil or motor.currentDirection == nil then
        return
    end
    local want = fpWantDir(v)
    if motor.currentDirection ~= want then
        local was = motor.currentDirection
        local ok, err = pcall(motor.changeDirection, motor, want)
        self.fpGearCount = (self.fpGearCount or 0) + 1
        log("%s : inverseur manuel trouve sur %s, mis sur %s (demande %s) : %s", nameOf(v), tostring(was), tostring(want),
            want > 0 and "AV" or "AR", ok and ("maintenant " .. tostring(motor.currentDirection)) or ("erreur " .. tostring(err)))
    end
end

local fpUpdateBeforeInverseur = LoaderTask.update
function LoaderTask:update(dt)
    if not self.fpDone and self.fpLeave == nil then
        self:fpForwardGear(dt)
    elseif self.vehicle.ad ~= nil then
        self.vehicle.ad.fpLoaderGear = nil
    end
    return fpUpdateBeforeInverseur(self, dt)
end

local fpAbortBeforeInverseur = LoaderTask.abort
function LoaderTask:abort()
    if self.vehicle.ad ~= nil then
        self.vehicle.ad.fpLoaderGear = nil
    end
    return fpAbortBeforeInverseur(self)
end

local fpFinishedBeforeInverseur = LoaderTask.finished
function LoaderTask:finished()
    if self.vehicle.ad ~= nil then
        self.vehicle.ad.fpLoaderGear = nil
    end
    return fpFinishedBeforeInverseur(self)
end
-- [FP-FIN Chargeur-inverseur2 1.4.4.9]

-- [FP-DEBUT Chargeur-vidage-benne 1.4.7.3]
-- (30/11 17h34, log 1.4.7.1) fourche au-dessus de la benne à 10 km/h, vidage commencé (action 9) puis abandonné 0,3 s
-- plus tard, godet toujours plein : la benne n'était plus « à l'arrêt » (moins de 1,4 km/h exigé) au moment du vidage,
-- la tâche d'origine l'oublie et repart au silo godet plein. Maintenant :
-- - vers la benne et pendant le vidage (actions 8 et 9) : benne gardée tant qu'elle roule à moins de TRAILER_MOVE_KMH ;
--   benne perdue -> log avec la raison (vitesse, place libre) ;
-- - fourche à moins de TRAILER_SLOW_DIST m de la benne : TRAILER_SLOW_SPEED km/h au plus (plus d'arrivée à 10 km/h).
-- Chargeuse articulée : braquage à fond dès ART_STEER_LIMIT deg d'écart vers la cible (au lieu de 30) pour les
-- manoeuvres vers la benne et le retour (actions 6 et plus) ; approche du silo et chargement inchangés.
ADLoaderJob.TRAILER_MOVE_KMH = 3
ADLoaderJob.TRAILER_SLOW_DIST = 4
ADLoaderJob.TRAILER_SLOW_SPEED = 3
ADLoaderJob.ART_STEER_LIMIT = 15

local fpTrailerValidBeforeVidage = LoaderTask.checkCurrentTrailerStillValid
function LoaderTask:checkCurrentTrailerStillValid()
    if self.targetTrailer == nil then
        return false
    end
    if self.action ~= self.ACTION_DRIVETOUNLOAD and self.action ~= self.ACTION_UNLOAD then
        return fpTrailerValidBeforeVidage(self)
    end
    local root = self.fpTrailerRoot or rootOf(self.targetTrailer)
    local _, _, _, free = AutoDrive.getObjectNonFuelFillLevels(self.targetTrailer)
    local kmh = root ~= nil and math.abs((root.lastSpeedReal or 0) * 3600) or 0
    local ok = kmh < ADLoaderJob.TRAILER_MOVE_KMH and (free or 0) >= 1
    if not ok then
        log("%s : benne perdue en action %s : roule %.1f km/h, place libre %.0f L", nameOf(self.vehicle), tostring(self.action), kmh, free or 0)
    end
    return ok
end

local fpDriveDirBeforeVidage = LoaderTask.driveInDirection
function LoaderTask:driveInDirection(dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
    local v = self.vehicle
    if articulated(v) and (self.action or 0) >= self.ACTION_REVERSEFROMLOAD and self.action ~= self.ACTION_DRIVETOUNLOAD then -- (1.4.7.7) pas vers la benne : ligne benne
        steeringAngleLimit = math.min(steeringAngleLimit or 30, ADLoaderJob.ART_STEER_LIMIT)
    end
    -- [FP-DEBUT Chargeur-benne-recul 1.4.7.7]
    if self.action == self.ACTION_DRIVETOUNLOAD then
        maxSpeed = math.min(maxSpeed or ADLoaderJob.TRAILER_LINE_SPEED, ADLoaderJob.TRAILER_LINE_SPEED)
        if moveForwards == false and self.fpTrPhase == "recul" then -- (1.4.7.8) pas pour la manoeuvre de demi-tour
            steeringAngleLimit = ADLoaderJob.LINE_BACK_STEER
            maxSpeed = math.min(maxSpeed, ADLoaderJob.LINE_BACK_SPEED)
        end
        -- [FP-DEBUT Chargeur-benne-manoeuvre 1.4.8.5]
        if moveForwards == false and (self.fpTrPhase == "retourne" or self.fpTrPhase == "cote") then -- (1.4.9.2 : « cote » aussi, comme la prévision)
            maxSpeed = math.min(maxSpeed, ADLoaderJob.LINE_BACK_SPEED)
        end
        if self.fpLiftMoving then -- (1.4.9.2) godet qui monte en roulant
            maxSpeed = math.min(maxSpeed, ADLoaderJob.LIFT_MOVE_SPEED)
        end
        if self.fpTrHoldUntil ~= nil then
            local now = g_time or 0
            if math.abs((v.lastSpeedReal or 0) * 3600) > 0.5 and now < (self.fpTrHoldMax or 0) then
                self.fpTrHoldUntil = now + ADLoaderJob.TURN_HOLD -- encore en mouvement : l'arrêt compte à partir de l'immobilité
            end
            if now < self.fpTrHoldUntil then
                allowedToDrive = false -- à l'arrêt : seul le braquage se met en place
            else
                self.fpTrHoldUntil = nil
            end
        end
        -- [FP-FIN Chargeur-benne-manoeuvre 1.4.8.5]
    end
    -- [FP-FIN Chargeur-benne-recul 1.4.7.7]
    if self.action == self.ACTION_DRIVETOUNLOAD and self.targetTrailer ~= nil then
        local d = self:fpForkTrailerDist()
        if d ~= nil and d < ADLoaderJob.TRAILER_SLOW_DIST then
            maxSpeed = math.min(maxSpeed or ADLoaderJob.TRAILER_SLOW_SPEED, ADLoaderJob.TRAILER_SLOW_SPEED)
        end
    end
    return fpDriveDirBeforeVidage(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
end
-- [FP-FIN Chargeur-vidage-benne 1.4.7.3]

-- [FP-DEBUT Chargeur-benne-face 1.4.7.4]
-- (30/11 17h45, capture 1.4.7.3) vide dans la benne mais arrive en biais (environ 45 deg). Tâche d'origine : point à
-- 10 m sur le côté de la benne, atteint avec n'importe quel cap, puis tout droit vers le centre de la benne.
-- Maintenant : ligne perpendiculaire au côté de la benne passant par son centre (côté où est la chargeuse, choisi une
-- fois) ; point de départ à TRAILER_LINE_START m du côté ; vers la benne, même cap voulu que l'approche du silo
-- (cap = -atan(LINE_CAP_K x écart d'un point LINE_CAP_AHEAD m devant), borné LINE_CAP_MAX) : la chargeuse arrive face
-- à la benne, fourche au milieu.
ADLoaderJob.TRAILER_LINE_START = 14
ADLoaderJob.TRAILER_SIDE_MOVE = 0.5   -- m : benne déplacée -> côté relu [Chargeur-benne-cote-relu 1.4.9.9]
ADLoaderJob.TRAILER_SIDE_KEEP = 1.5   -- m de l'axe de la benne : en dessous, flanc gardé [Chargeur-benne-cote-stable 1.5.0.0]
ADLoaderJob.TRAILER_SIDE_COS = 0.985  -- benne tournée de plus de 10 deg -> côté relu

-- origine (bord de la benne au milieu), direction vers la benne ; nil si illisible
function LoaderTask:fpTrailerLine()
    local t = self.targetTrailer
    if t == nil then
        return nil
    end
    local node = t.rootNode or (t.components ~= nil and t.components[1] ~= nil and t.components[1].node) or nil
    if node == nil then
        return nil
    end
    local w = (t.size ~= nil and t.size.width) or 2.5
    local off = (t.size ~= nil and t.size.lengthOffset) or 0
    local cx, _, cz = localToWorld(node, 0, 0, off)
    local sx, _, sz = localDirectionToWorld(node, 1, 0, 0)
    -- [FP-DEBUT Chargeur-benne-cote-relu 1.4.9.9]
    -- (30/11 22h36, log 1.4.9.6) « chargeur -10.6 m du bord » puis « -17.4 m » : ligne posée sur le flanc opposé de la
    -- benne (côté choisi une seule fois par benne, à la 1re vue). La machine a roulé dos à la benne, dans le silo.
    -- Maintenant : côté relu à chaque départ vers la benne, et dès que la benne a bougé ou tourné depuis le choix.
    local at = self.fpTrailerSideAt
    if self.fpTrailerSideFor ~= t or at == nil or MathUtil.vector2Length(cx - at.x, cz - at.z) > ADLoaderJob.TRAILER_SIDE_MOVE
        or sx * at.sx + sz * at.sz < ADLoaderJob.TRAILER_SIDE_COS then
        local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
        local d = (x - cx) * sx + (z - cz) * sz
        local side = d >= 0 and 1 or -1
        -- [Chargeur-benne-cote-stable 1.5.0.0] chargeur presque dans l'axe de la benne : flanc gardé (pas de bascule)
        if self.fpTrailerSideFor == t and self.fpTrailerSide ~= nil and math.abs(d) < ADLoaderJob.TRAILER_SIDE_KEEP then
            side = self.fpTrailerSide
        end
        if self.fpTrailerSideFor ~= t or side ~= self.fpTrailerSide then
            log("%s : ligne benne : flanc de la benne choisi (chargeur a %.1f m de l'axe de la benne)", nameOf(self.vehicle), math.abs(d))
        end
        self.fpTrailerSide = side
        self.fpTrailerSideFor = t
        self.fpTrailerSideAt = { x = cx, z = cz, sx = sx, sz = sz }
    end
    -- [FP-FIN Chargeur-benne-cote-relu 1.4.9.9]
    local side = self.fpTrailerSide
    local e = { x = cx + sx * side * w / 2, z = cz + sz * side * w / 2 }
    return e, -sx * side, -sz * side
end

function LoaderTask:getDriveStrategyToTrailerInit(dt)
    self.fpTrailerSideAt = nil -- [Chargeur-benne-cote-relu 1.4.9.9] côté relu à chaque départ vers la benne
    local e, dx, dz = self:fpTrailerLine()
    if e == nil then
        return UnloadBGATask.getDriveStrategyToTrailerInit(self, dt)
    end
    self.targetPoint = { x = e.x - dx * ADLoaderJob.TRAILER_LINE_START, z = e.z - dz * ADLoaderJob.TRAILER_LINE_START }
    return self:getDriveStrategyByAngle(self:getAngleToTarget(), true, dt)
end

-- [FP-DEBUT Chargeur-benne-manoeuvre 1.4.8.5]
-- (30/11 18h53, log 1.4.8.2) vers la benne : 3 fois « pas en face, recule » pour une fourche à 0,35 / 0,34 / 0,02 m
-- de la ligne (cap 33 / 26 / 18 deg) : départ trop près et trop décalé (4,5 m de côté à 14 m), recul de correction
-- toujours arrêté à 14 m. Manoeuvre refaite et réglée sur un banc hors jeu (le code de ce fichier, des centaines de
-- départs, machine rigide ou articulée, rayon / vitesse de braquage faux) :
-- 1. dos à la benne (cap > TRAILER_TURN_HEAD) : RECUL EN TOURNANT braqué à fond, l'avant du côté qui prend le moins
--    de profondeur ; fourche en position route ; rayon réel mesuré pendant l'arc et gardé pour la machine.
-- 2. marche avant sur une courbe qui arrive tangente à la ligne (voir fpForwardAim).
-- 3. fourche à TRAILER_CHECK_DIST m du bord sans être en face : UN recul vers la ligne (TRAILER_RECUL_MAX au plus).
-- Fin des reculs 1 et 3 : PRÉVISION. La marche avant qui suivrait est calculée d'ici (même loi de conduite, rayon,
-- articulation, vitesse de braquage, arrêt pour braquer). Recul 1 : un essai par image (« tourner encore de x deg
-- puis marche avant », PRED_TURNS), arrêt au cap du meilleur essai. Recul 3 : arrêt dès que la prévision arrive en
-- face au point de contrôle.
-- Chargeuse articulée : le cap de la partie avant saute quand le braquage change (log 18:53:11 -> 12 : cap -34 ->
-- -53 deg en 0,5 m). L'articulation est lue (cap avant - cap arrière) ; conduite et décisions sur le cap de la
-- machine entière ; à l'arrêt, part du saut prise par l'avant et vitesse de braquage mesurées et gardées.
-- À chaque changement de sens : arrêt TURN_HOLD ms, le temps de braquer.
ADLoaderJob.TURN_R_DEFAULT = 6       -- m : rayon de braquage si la machine n'en donne pas
ADLoaderJob.TURN_R_FWD = 1.25        -- choix du côté : rayon compté en marche avant = rayon x 1,25
ADLoaderJob.TURN_PHI_MIN = 60        -- deg : le recul en tournant ne descend pas sous ce cap
ADLoaderJob.TURN_PHI_MAX = 135       -- deg : pas de marche avant tant que le cap dépasse cette valeur
ADLoaderJob.TURN_GUARD = 6           -- m du bord de la benne : fin du recul en tournant
ADLoaderJob.TURN_HOLD = 1200         -- ms d'arrêt à chaque changement de sens
ADLoaderJob.TURN_SIDE_STOP = 1.5     -- m libres en diagonale arrière, côté où l'arrière part : en dessous, fin du recul en tournant
ADLoaderJob.TURN_SIDE_FREE = 1.0     -- m : en dessous, côté du recul choisi d'après la place libre
ADLoaderJob.TURN_G_DEFAULT = 0.6     -- rad : articulation maxi si la machine n'en donne pas
ADLoaderJob.TURN_STEER_TIME = 1.5    -- s : du droit au braquage à fond, avant mesure
ADLoaderJob.AIM_MAX = 80             -- deg : angle d'approche de la ligne au plus
ADLoaderJob.AIM_R = 1.1              -- courbe de redressement : rayon de braquage x 1,1
ADLoaderJob.AIM_STRAIGHT = 1         -- m de ligne droite ajoutés à la courbe (plus le temps de braquage)
ADLoaderJob.TRAILER_BACK_CAP = 30    -- deg : cap voulu borné pendant le recul de correction
ADLoaderJob.TRAILER_BACK_K = 0.25    -- (1.4.8.8) recul de correction : gain sur l'écart (avant LINE_BACK_K, 0,25)
ADLoaderJob.TRAILER_BACK_MIN = 2     -- m reculés au moins
ADLoaderJob.TRAILER_BACK_MAX = 35    -- m du bord au plus
ADLoaderJob.TRAILER_RECUL_MAX = 3
ADLoaderJob.TURN_HOLD_MAX = 4000     -- ms au plus à attendre l'arrêt
ADLoaderJob.TURN_START_MAX = 10000   -- ms : pas reculé de 1 m après ce délai -> fin du recul en tournant
ADLoaderJob.PRED_TIME = 200          -- ms entre deux prévisions (recul de correction)
ADLoaderJob.PRED_STEP = 0.1          -- s : pas de la prévision
ADLoaderJob.PRED_STEPS = 350
ADLoaderJob.PRED_TURNS = { 0, 3, 6, 10, 15, 20, 30, 40, 55, 70 } -- deg de plus essayés pendant le recul en tournant
ADLoaderJob.PRED_TURN_MAX = 140      -- deg : pas de marche avant prévue si elle doit tourner de plus que ça
ADLoaderJob.PRED_TOL = 0.6           -- m : prévision « en face » (1.4.8.8 : 0,4 -> 0,6, recul de rattrapage plus court ; TRAILER_TOL 0,8)
ADLoaderJob.PRED_HEAD = 9           -- deg (1.4.8.8 : 6 -> 9 ; TRAILER_HEAD 12)
ADLoaderJob.fpTurnR = ADLoaderJob.fpTurnR or setmetatable({}, { __mode = "k" })
ADLoaderJob.fpTurnG = ADLoaderJob.fpTurnG or setmetatable({}, { __mode = "k" })
ADLoaderJob.fpTurnShare = ADLoaderJob.fpTurnShare or setmetatable({}, { __mode = "k" })
ADLoaderJob.fpTurnRate = ADLoaderJob.fpTurnRate or setmetatable({}, { __mode = "k" })

local function fpWrap(a)
    while a > math.pi do
        a = a - 2 * math.pi
    end
    while a < -math.pi do
        a = a + 2 * math.pi
    end
    return a
end

-- recul en tournant, l'avant du côté side (+1 / -1) : cap de fin (rad) pour que l'arc avant finisse sur la ligne, et
-- profondeur (m) que prennent les deux arcs vers la benne (sert à choisir le côté)
local function fpTurnPlan(side, t, lat, Rr, Rf)
    local yNeed = -side * lat
    local phi1 = math.acos(math.max(-1, math.min(1, (Rf + Rr * math.cos(t) - yNeed) / (Rf + Rr))))
    phi1 = math.max(math.rad(ADLoaderJob.TURN_PHI_MIN), math.min(math.rad(ADLoaderJob.TURN_PHI_MAX), phi1))
    local sinTau = math.sin(math.abs(t))
    if t * side < 0 then
        sinTau = -sinTau -- l'avant est de l'autre côté : il faut passer par « dos à la benne »
    end
    -- écart qui resterait à rattraper en marche avant (cap de fin borné) : compté 3 fois dans la profondeur
    local rest = math.abs(yNeed - (Rf + Rr * math.cos(t) - (Rf + Rr) * math.cos(phi1)))
    return phi1, Rr * (math.sin(phi1) - sinTau) + Rf * math.sin(phi1) + 3 * rest
end

-- MARCHE AVANT vers la benne : écart de cap (rad) à donner au braquage. Cap voulu = angle d'approche de la ligne
-- d'après la distance à la ligne : AIM_MAX deg au loin, puis une courbe de redressement (rayon RA = rayon x
-- AIM_R, plus LS m de ligne droite pour le temps de braquage) qui arrive tangente à la ligne, sans la dépasser.
-- Même loi pour la conduite et pour la prévision.
-- PRÉVISION de la marche avant vers la benne depuis la pose (s, y, t) de la partie avant dans le repère de la ligne
-- (s < 0 avant le bord, y = cote, t = cap en rad), braquage g (articulation en rad, ou braquage -1..1 pour une
-- machine rigide), après hold s d'arrêt. Renvoie la cote de la fourche et le cap au point de contrôle, nil si elle
-- n'y arrive pas.
local function fpForwardAim(P, s, y, t, g)
    -- cap de la machine entière : articulée, celui qu'elle aurait une fois redressée sur place (le cap de la partie
    -- avant saute avec le braquage, pas celui-là)
    local tb = t - P.share * g
    local ay = math.abs(y)
    local sg = y > 0 and 1 or -1
    -- angle d'approche permis à cette distance de la ligne : RA (1 - cos a) + LS sin a = distance
    local a = math.max(0, P.phi + math.asin(math.max(-1, math.min(1, (ay - P.Ra) / P.hyp))))
    local ff = 0
    if a < P.aMax then
        -- sur la courbe de redressement : braquage d'avance (courbure de la courbe)
        ff = sg * P.lim * math.min(1, P.R * math.sin(a) / (P.Ra * math.sin(a) + P.Ls * math.cos(a)))
    else
        a = P.aMax
    end
    return fpWrap(-sg * a - tb) + ff
end

local function fpPredict(P, s, y, t, g, hold)
    local dtS = ADLoaderJob.PRED_STEP
    for i = 1, ADLoaderJob.PRED_STEPS do
        local e = (P.aim or fpForwardAim)(P, s, y, t, g)
        if i == 1 and math.abs(e) > math.rad(ADLoaderJob.PRED_TURN_MAX) then
            return nil -- demi-tour presque complet en marche avant : sens du braquage pas sûr, pas de départ d'ici
        end
        local gc = math.max(-1, math.min(1, e / P.lim)) * P.gmax
        local dg = math.max(-P.rate * dtS, math.min(P.rate * dtS, gc - g))
        g = g + dg
        local v = hold > 0 and 0 or P.v
        if P.vNear ~= nil and s + P.fork * math.cos(t) > -P.nearDist then
            v = P.vNear -- (entrée du silo : plus lent près de l'entrée)
        end
        hold = hold - dtS
        local td
        if P.art then
            td = (v * math.sin(g) + P.lr * dg / dtS) / (P.lf * math.cos(g) + P.lr)
        else
            td = v * g / P.R
        end
        s = s + v * math.cos(t) * dtS
        y = y + v * math.sin(t) * dtS
        t = fpWrap(t + td * dtS)
        if s + P.fork * math.cos(t) >= -P.check then
            return y + P.fork * math.sin(t), t
        end
    end
    return nil
end

-- PRÉVISION de la suite du recul en tournant (braqué à fond, l'avant du côté side) jusqu'à da rad de plus ; renvoie
-- la pose et le braquage à la fin
local function fpPredictBack(P, s, y, t, g, side, da)
    local dtS = ADLoaderJob.PRED_STEP
    local v = -P.vBack
    local turned = 0
    for _ = 1, ADLoaderJob.PRED_STEPS do
        if turned >= da then
            break
        end
        local dg = math.max(-P.rate * dtS, math.min(P.rate * dtS, side * P.gmax - g))
        g = g + dg
        local td
        if P.art then
            td = (v * math.sin(g) + P.lr * dg / dtS) / (P.lf * math.cos(g) + P.lr)
        else
            td = v * g / P.R
        end
        s = s + v * math.cos(t) * dtS
        y = y + v * math.sin(t) * dtS
        t = fpWrap(t + td * dtS)
        turned = turned + math.abs(td * dtS)
    end
    return s, y, t, g
end

-- [FP-DEBUT Chargeur-benne-large 1.4.9.0]
-- (30/11 20h20, log 1.4.8.6) cour courte : entrée du silo à 18 m en face de la benne, sortie du silo à 11,5 m de la
-- benne dos à elle. Recul en tournant de 5 m puis marche avant : arrivée à 3 m avec 31 deg de travers, recul de
-- correction de 16,6 m jusque dans le silo (68 s en tout). Reculer en tournant rapproche de la benne : il manque
-- 6 m de profondeur pour finir le demi-tour en une marche avant. Rejoué sur le banc hors jeu, puis :
-- si aucune fin du recul en tournant n'arrive en face, RECUL DE CÔTÉ : après l'arc, recul tout droit (la machine
-- est alors en travers : elle s'écarte de la ligne sans se rapprocher de la benne), jusqu'à ce que la prévision de
-- la marche avant LARGE arrive en face. Marche avant large : droit vers la tangente du cercle de redressement
-- (rayon x WIDE_R, fin à WIDE_MARGIN m avant le point de contrôle) — elle s'éloigne d'abord de la benne s'il le
-- faut — puis le cercle, puis la loi habituelle. Fourche gardée en position route jusqu'à la fin du cercle (plus
-- d'arrêt de levage en plein virage : log 20h20:41-46, 5 s d'arrêt, articulation revenue à 0, cap -44 -> -51 deg).
-- Seulement : machine articulée, et prévision habituelle très de travers (plus de WIDE_STD_HEAD deg ou WIDE_STD_Y m,
-- sinon le recul de correction est court). Pas de place derrière (capteurs) ou prévision jamais en face : suite
-- comme avant (marche avant, recul de correction). Banc (288 départs de cette cour, 11 à 14 m de la benne) :
-- recul de correction dans 22 cas au lieu de 288, 35 s au lieu de 45 ; il faut environ 20 m libres à côté de la
-- ligne ; avec un obstacle à 17 m, même durée qu'avant.
ADLoaderJob.WIDE_BACKS = { 2, 4, 6, 8, 10, 12 }       -- m de recul de côté essayés
ADLoaderJob.WIDE_TURNS = { 0, 5, 10, 15, 20, 30, 40, 50, 60 } -- deg de plus essayés avant le recul de côté
ADLoaderJob.WIDE_NEAR = 4.5                           -- m du bord de la benne : fin du recul de côté (machine en travers)
ADLoaderJob.WIDE_GUARD = 0.5                          -- m de marge sur WIDE_NEAR dans les essais
ADLoaderJob.WIDE_HEAD_MAX = 115                       -- deg : recul de côté seulement sous ce cap
ADLoaderJob.WIDE_SCORE = 1.3                          -- essai retenu : note au plus (2 = limite « en face »)
ADLoaderJob.WIDE_STOP_SCORE = 1.0                     -- fin du recul de côté : note de la prévision au plus
ADLoaderJob.WIDE_STD_Y = 2                            -- m, deg : recul de côté seulement si la prévision habituelle arrive plus
ADLoaderJob.WIDE_STD_HEAD = 20                        -- de travers que ça (sinon le recul de correction est court)
ADLoaderJob.WIDE_CREEP_COST = 3                       -- choix : + 3 x m dont le recul de côté rapproche de la benne
ADLoaderJob.WIDE_BACK_STOP = 1.5                      -- m libres derrière : fin du recul de côté (4 km/h)
ADLoaderJob.WIDE_TURN_COST = 0.3                      -- choix : m de recul de côté + 0,3 x m d'arc
ADLoaderJob.WIDE_BACK_MAX = 14                        -- m de recul de côté au plus
ADLoaderJob.WIDE_MARGIN = 1.0                         -- m entre la fin du cercle et la ligne droite d'arrivée
ADLoaderJob.WIDE_R = 1.15                             -- cercle de la marche avant large : rayon de braquage x 1,15
ADLoaderJob.WIDE_LEAD = 0.6                           -- braquage d'avance : part du temps de braquage
ADLoaderJob.WIDE_IN = 2                               -- m : retour vers le cercle quand elle est dedans
ADLoaderJob.LIFT_MOVE_HEAD = 30                       -- (1.4.9.2) deg : godet levé en roulant seulement sous ce cap
ADLoaderJob.LIFT_MOVE_SPEED = 3.5                     -- (1.4.9.2) km/h au plus pendant que le godet monte
ADLoaderJob.WIDE_LIFT_HEAD = 15                       -- deg : fourche levée seulement sous ce cap
local function fpWideAim(P, s, y, t, g)
    local Rw = P.R * ADLoaderJob.WIDE_R
    local sC = -(P.check + P.fork + ADLoaderJob.WIDE_MARGIN)
    local sg = y > 0 and 1 or -1
    local ds, dy = sC - s, -Rw + sg * y -- (repère miroir : machine du côté des cotes négatives)
    if s >= sC and dy < 0 then
        return fpForwardAim(P, s, y, t, g) -- cercle fini : loi habituelle
    end
    local D = math.sqrt(ds * ds + dy * dy)
    local tb = -sg * (t - P.share * g)
    local beta, ff = math.pi / 2, 1
    if D >= Rw then
        beta = math.asin(Rw / D)
        -- braquage d'avance : dès que la tangente est à moins de la distance parcourue pendant le braquage
        local x = math.sqrt(D * D - Rw * Rw)
        if x > ADLoaderJob.WIDE_LEAD * P.v * P.gmax / P.rate then
            ff = 0
        end
    else
        beta = beta + math.atan((Rw - D) / ADLoaderJob.WIDE_IN) -- dans le cercle : ressortir
    end
    local want = math.atan2(dy, ds) + beta
    return -sg * (fpWrap(want - tb) - ff * P.lim * P.R / Rw)
end

-- PRÉVISION d'un recul tout droit de b m (braquage ramené à 0) ; renvoie la pose et le braquage à la fin
local function fpPredictBackStraight(P, s, y, t, g, b)
    local dtS = ADLoaderJob.PRED_STEP
    local v = -P.vBack
    local done = 0
    while done < b do
        local dg = math.max(-P.rate * dtS, math.min(P.rate * dtS, -g))
        g = g + dg
        local td
        if P.art then
            td = (v * math.sin(g) + P.lr * dg / dtS) / (P.lf * math.cos(g) + P.lr)
        else
            td = v * g / P.R
        end
        s = s + v * math.cos(t) * dtS
        y = y + v * math.sin(t) * dtS
        t = fpWrap(t + td * dtS)
        done = done - v * dtS
    end
    return s, y, t, g
end
-- [FP-FIN Chargeur-benne-large 1.4.9.0]

local function fpPredScore(py, pt)
    if py == nil then
        return 99
    end
    return math.abs(py) / ADLoaderJob.PRED_TOL + math.abs(math.deg(pt)) / ADLoaderJob.PRED_HEAD
end

-- partie arrière : le composant le plus en arrière vu de la partie avant
function LoaderTask:fpRearNode()
    local v = self.vehicle
    local front = self:fpDirNode() or v.components[1].node
    if self.fpRearFor == front and self.fpRearMem ~= nil then
        return self.fpRearMem
    end
    local rear, rearZ = v.components[1].node, math.huge
    for _, c in ipairs(v.components) do
        if c.node ~= nil then
            local cx, cy, cz = getWorldTranslation(c.node)
            local _, _, lz = worldToLocal(front, cx, cy, cz)
            if lz < rearZ then
                rear, rearZ = c.node, lz
            end
        end
    end
    self.fpRearFor, self.fpRearMem = front, rear
    return rear
end

-- articulation (rad) : cap de la partie avant - cap de la partie arrière, + = l'avant vers les « cote » positives de
-- la ligne (dx, dz) ; 0 si la machine n'est pas articulée
function LoaderTask:fpArtAngle(node, dx, dz)
    if not articulated(self.vehicle) then
        return 0
    end
    local rear = self:fpRearNode()
    if rear == nil or rear == node then
        return 0
    end
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    local bx, _, bz = localDirectionToWorld(rear, 0, 0, 1)
    return fpWrap(math.atan2(bx * dz - bz * dx, bx * dx + bz * dz) - math.atan2(hx * dz - hz * dx, hx * dx + hz * dz))
end

-- rayon de braquage (m) : mesuré pendant un recul en tournant, sinon celui de la machine, sinon TURN_R_DEFAULT
function LoaderTask:fpTurnRadius()
    local v = self.vehicle
    local r = ADLoaderJob.fpTurnR[v]
    if r == nil then
        r = math.max(4, math.min(9, v.maxTurningRadius or ADLoaderJob.TURN_R_DEFAULT))
        if not self.fpTurnRLogged then
            self.fpTurnRLogged = true
            log("%s : rayon de braquage compte %.1f m (machine %s)", nameOf(v), r, tostring(v.maxTurningRadius))
        end
    end
    return r
end

-- modèle de la machine pour la prévision
function LoaderTask:fpTurnModel(forkAhead, into)
    local v = self.vehicle
    local P = into or self.fpTrModel or {} -- (une seule table, remplie à chaque appel)
    if into == nil then
        self.fpTrModel = P
    end
    P.R, P.fork, P.check, P.lim = self:fpTurnRadius(), forkAhead, ADLoaderJob.TRAILER_CHECK_DIST, math.rad(30)
    P.v, P.vBack, P.aMax = ADLoaderJob.TRAILER_LINE_SPEED / 3.6, ADLoaderJob.LINE_BACK_SPEED / 3.6, math.rad(ADLoaderJob.AIM_MAX)
    -- vitesse du braquage du jeu (par seconde)
    local steerSpeed = 1
    if v.getAISteeringSpeed ~= nil then
        local okS, x = pcall(v.getAISteeringSpeed, v)
        if okS and type(x) == "number" and x > 0 then
            steerSpeed = x * 1000
        end
    end
    P.art = articulated(v)
    if P.art then
        local spec = v.spec_articulatedAxis
        local guess = math.max(0.3, math.min(0.9, math.abs(spec.rotMax or ADLoaderJob.TURN_G_DEFAULT)))
        P.gmax = math.max(ADLoaderJob.fpTurnG[v] or 0, guess)
        local share = ADLoaderJob.fpTurnShare[v] or 0.5
        local total = P.R * math.sin(P.gmax)
        P.share = share
        P.lr = share * total
        P.lf = (total - P.lr) / math.cos(P.gmax)
        P.rate = ADLoaderJob.fpTurnRate[v]
        if P.rate == nil then
            P.rate = P.gmax / ADLoaderJob.TURN_STEER_TIME
            if type(spec.rotSpeed) == "number" and spec.rotSpeed ~= 0 then
                P.rate = math.max(0.15, math.min(3, math.abs(spec.rotSpeed) * steerSpeed))
            end
        end
    else
        P.share = 0
        P.gmax = 1
        P.rate = 1 / ADLoaderJob.TURN_STEER_TIME
        if type(v.maxRotTime) == "number" and v.maxRotTime > 0.05 then
            P.rate = math.max(0.2, math.min(5, steerSpeed / v.maxRotTime))
        end
    end
    -- courbe de redressement de la marche avant
    P.Ra = P.R * ADLoaderJob.AIM_R
    P.Ls = ADLoaderJob.AIM_STRAIGHT + P.v * (P.gmax / P.rate) / ADLoaderJob.AIM_R
    P.hyp = math.sqrt(P.Ra * P.Ra + P.Ls * P.Ls)
    P.phi = math.atan2(P.Ra, P.Ls)
    if not self.fpTurnModelLogged then
        self.fpTurnModelLogged = true
        log("%s : prevision : %s, rayon %.1f m, braquage maxi %.0f deg, %.0f deg/s", nameOf(v), P.art and "articulee" or "rigide", P.R,
            P.art and math.deg(P.gmax) or 0, P.art and math.deg(P.rate) or 0)
    end
    return P
end

function LoaderTask:fpTrSetPhase(phase)
    self.fpTrPhase = phase
    self.fpTrHoldUntil = (g_time or 0) + ADLoaderJob.TURN_HOLD
    self.fpTrHoldMax = (g_time or 0) + ADLoaderJob.TURN_HOLD_MAX
    self.fpTrHoldCal = nil
    self.fpTrPred = nil
    self.fpTrPlan = nil
    self.fpBackStart = nil
    self.fpBackSince = nil
    self.fpBackWaitUntil = nil
    self.fpBackSensorSince = nil
    self.fpBackSensorLogged = nil
end

-- cap (deg) par rapport à la ligne benne, nil si pas de ligne
function LoaderTask:fpTrailerHead()
    local e, dx, dz = self:fpTrailerLine()
    local node = self:fpDirNode() or self.vehicle.components[1].node
    if e == nil or node == nil then
        return nil
    end
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    return math.deg(math.atan2(hx * dz - hz * dx, hx * dx + hz * dz))
end

-- vrai tant que la machine doit reculer en tournant (dos à la benne)
function LoaderTask:fpTrailerTurning()
    if self.fpTrPhase == "retourne" then
        return true
    end
    if self.fpTrPhase ~= nil or self.fpTrTurned then
        return false
    end
    local head = self:fpTrailerHead()
    return head ~= nil and math.abs(head) > ADLoaderJob.TRAILER_TURN_HEAD
end

-- place libre (m) du côté où l'arrière se déporte quand l'avant tourne du côté side ; nil sans capteurs
function LoaderTask:fpTurnClear(side, dx, dz, sp)
    if sp == nil or sp.lx == nil then
        return nil
    end
    -- l'arrière se déporte du côté opposé à l'avant
    local rx, rz = -side * (-dz), -side * dx
    if rx * sp.lx + rz * sp.lz > 0 then
        return math.min(sp.G, sp.ARG), true
    end
    return math.min(sp.D, sp.ARD), false
end

-- prévision depuis la pose courante, au plus toutes les PRED_TIME ms ; renvoie en face (bool), note (0 = parfait)
function LoaderTask:fpTrPredict(P, s, lat, t, g)
    local now = g_time or 0
    local m = self.fpTrPred
    if m ~= nil and now - m.at < ADLoaderJob.PRED_TIME then
        return m.ok, m.score, m.y, m.t
    end
    local py, pt = fpPredict(P, s, lat, t, g, ADLoaderJob.TURN_HOLD / 1000)
    m = { at = now, ok = false, score = 99, y = py, t = pt }
    if py ~= nil then
        m.score = math.abs(py) / ADLoaderJob.PRED_TOL + math.abs(math.deg(pt)) / ADLoaderJob.PRED_HEAD
        m.ok = math.abs(py) <= ADLoaderJob.PRED_TOL and math.abs(math.deg(pt)) <= ADLoaderJob.PRED_HEAD
    end
    self.fpTrPred = m
    return m.ok, m.score, m.y, m.t
end

-- pendant le recul en tournant : un essai par appel (« tourner encore de PRED_TURNS deg puis marche avant »), le
-- dernier = « marche avant d'ici ». Renvoie la raison d'arrêter, nil pour continuer.
function LoaderTask:fpTrTurnPlan(P, s, lat, t, g, side)
    local list = ADLoaderJob.PRED_TURNS
    local m = self.fpTrPlan
    if m == nil then
        m = { i = #list }
        self.fpTrPlan = m
    end
    local da = math.rad(list[m.i])
    local hold = ADLoaderJob.TURN_HOLD / 1000
    local tb = math.abs(t - P.share * g) -- cap de la machine entière
    local py, pt
    if da == 0 then
        py, pt = fpPredict(P, s, lat, t, g, hold)
    elseif tb - da >= math.rad(ADLoaderJob.TURN_PHI_MIN) then
        local bs, by, bt, bg = fpPredictBack(P, s, lat, t, g, side, da)
        if -bs >= ADLoaderJob.TURN_GUARD then
            py, pt = fpPredict(P, bs, by, bt, bg, hold)
        end
    end
    local sc = fpPredScore(py, pt)
    if m.best == nil or sc <= m.best then
        -- (à égalité, le moins tourné)
        m.best, m.bestCap, m.bestY, m.bestT = sc, tb - da, py, pt
    end
    if m.i > 1 then
        m.i = m.i - 1
    else
        -- tour d'essais fini : cap d'arrêt = celui du meilleur essai
        if m.best < 99 then
            m.stopCap, m.stopScore = m.bestCap, m.best
            m.stopY, m.stopT = m.bestY, m.bestT -- (1.4.9.0)
            self.fpTrPred = { at = g_time or 0, y = m.bestY, t = m.bestT, score = m.best }
        end
        m.i, m.best = #list, nil
    end
    if m.stopCap ~= nil and tb <= m.stopCap + math.rad(0.5) then
        return m.stopScore <= 2 and "prevision en face" or "prevision au mieux"
    end
    return nil
end

-- [FP-DEBUT Chargeur-benne-large 1.4.9.0]
-- pendant le recul en tournant : un essai par appel « tourner encore de WIDE_TURNS deg, reculer droit de WIDE_BACKS m,
-- puis marche avant large ». Tour d'essais fini : m.done, m.stopCap (cap d'arrêt de l'arc) si un essai arrive en face.
function LoaderTask:fpTrWidePlan(P, s, lat, t, g, side)
    local turns, backs = ADLoaderJob.WIDE_TURNS, ADLoaderJob.WIDE_BACKS
    local m = self.fpTrWideP
    if m == nil then
        m = { i = 1, j = 1 }
        self.fpTrWideP = m
    end
    local tb = math.abs(t - P.share * g)
    for _ = 1, 2 do
    local da, b = math.rad(turns[m.i]), backs[m.j]
    if tb - da >= math.rad(ADLoaderJob.TURN_PHI_MIN) then
        local bs, by, bt, bg = s, lat, t, g
        if da > 0 then
            bs, by, bt, bg = fpPredictBack(P, s, lat, t, g, side, da)
        end
        local sArc = bs
        bs, by, bt, bg = fpPredictBackStraight(P, bs, by, bt, bg, b)
        if -bs >= ADLoaderJob.WIDE_NEAR + ADLoaderJob.WIDE_GUARD then
            P.aim = fpWideAim
            local py, pt = fpPredict(P, bs, by, bt, bg, ADLoaderJob.TURN_HOLD / 1000)
            P.aim = nil
            -- (choix : le moins de recul de côté, sans se rapprocher de la benne)
            local cost = ADLoaderJob.WIDE_TURN_COST * da * P.R + b + ADLoaderJob.WIDE_CREEP_COST * math.max(0, bs - sArc)
            if fpPredScore(py, pt) <= ADLoaderJob.WIDE_SCORE and (m.best == nil or cost < m.best) then
                m.best, m.bestCap, m.bestB = cost, tb - da, b
            end
        end
    end
    m.j = m.j + 1
    if m.j > #backs then
        m.j = 1
        m.i = m.i + 1
        if m.i > #turns then
            m.i = 1
            m.done = true
            m.stopCap, m.stopB = m.bestCap, m.bestB
            m.best, m.bestCap, m.bestB = nil, nil, nil
            break
        end
    end
    end
    return m
end

-- vrai si, d'ici, un recul tout droit puis la marche avant large arrive en face
function LoaderTask:fpTrWideNow(P, s, lat, t, g)
    for _, b in ipairs(ADLoaderJob.WIDE_BACKS) do
        local bs, by, bt, bg = fpPredictBackStraight(P, s, lat, t, g, b)
        if -bs < ADLoaderJob.WIDE_NEAR + ADLoaderJob.WIDE_GUARD then
            return false
        end
        P.aim = fpWideAim
        local py, pt = fpPredict(P, bs, by, bt, bg, ADLoaderJob.TURN_HOLD / 1000)
        P.aim = nil
        if fpPredScore(py, pt) <= ADLoaderJob.WIDE_SCORE then
            return true
        end
    end
    return false
end
-- [FP-FIN Chargeur-benne-large 1.4.9.0]

function LoaderTask:getDriveStrategyToTrailer(dt)
    local e, dx, dz = self:fpTrailerLine()
    local node = self:fpDirNode() or self.vehicle.components[1].node
    if e == nil or node == nil then
        return UnloadBGATask.getDriveStrategyToTrailer(self, dt)
    end
    local v = self.vehicle
    local px, py, pz = getWorldTranslation(node)
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    local s, lat = lineCoords(e, dx, dz, px, pz)
    local headRad = math.atan2(hx * dz - hz * dx, hx * dx + hz * dz)
    local head = math.deg(headRad)
    local t = -headRad -- cap dans le repère de la ligne : + = l'avant vers les « cote » positives
    local sTip, latTip, forkAhead = s, lat, 0
    if self.shovel ~= nil and self.shovel.spec_shovel ~= nil and self.shovel.spec_shovel.shovelDischargeInfo ~= nil then
        local tx, _, tz = getWorldTranslation(self.shovel.spec_shovel.shovelDischargeInfo.node)
        sTip, latTip = lineCoords(e, dx, dz, tx, tz)
        forkAhead = MathUtil.vector2Length(tx - px, tz - pz)
    end
    local now = g_time or 0
    -- articulation lue : cap de la partie avant - cap de la partie arrière
    local g = 0
    local P = self:fpTurnModel(forkAhead)
    if P.art then
        g = self:fpArtAngle(node, dx, dz)
        if math.abs(g) > (ADLoaderJob.fpTurnG[v] or 0) and math.abs(g) > 0.2 and math.abs(g) < 1.0 then
            ADLoaderJob.fpTurnG[v] = math.abs(g)
        end
        -- à l'arrêt pour braquer : part du cap prise par la partie avant, vitesse de braquage (mesurées une fois par arrêt)
        local c = self.fpTrHoldCal
        local still = math.abs((v.lastSpeedReal or 0) * 3600) < 0.3
        if c == nil then
            if self.fpTrHoldUntil ~= nil and still then
                self.fpTrHoldCal = { at = now, g = g, t = t }
            end
        elseif not c.done and (now - c.at >= 600 or not still) then
            c.done = true
            local dgc, dtc = math.abs(fpWrap(g - c.g)), math.abs(fpWrap(t - c.t))
            if still and dgc > 0.1 and now - c.at <= 1000 then
                ADLoaderJob.fpTurnShare[v] = math.max(0.2, math.min(0.8, dtc / dgc))
                ADLoaderJob.fpTurnRate[v] = math.max(0.15, math.min(3, dgc / ((now - c.at) / 1000)))
                log("%s : braquage a l'arret mesure : articulation %.0f deg en %.1f s, la partie avant en prend %.0f %%", nameOf(v),
                    math.deg(dgc), (now - c.at) / 1000, 100 * ADLoaderJob.fpTurnShare[v])
                P = self:fpTurnModel(forkAhead)
            end
        end
    else
        -- braquage du jeu : + = à gauche ; ici + = l'avant vers les « cote » positives (à droite de la ligne)
        local rt = v.rotatedTime or 0
        local full = rt >= 0 and math.abs(v.maxRotTime or 1) or math.abs(v.minRotTime or 1)
        g = -math.max(-1, math.min(1, rt / math.max(0.01, full)))
    end
    local Rr = P.R
    local Rf = Rr * ADLoaderJob.TURN_R_FWD
    local sp = self:fpSpace()
    if self.fpTrLog == nil or now - self.fpTrLog >= ADLoaderJob.TRACE_TIME then
        self.fpTrLog = now
        self:fpSpaceLog(sp)
        log("%s : ligne benne : chargeur %.1f m du bord (cote %.2f m), fourche %.1f m (cote %.2f m), cap %.0f deg, articulation %.0f deg, phase %s",
            nameOf(v), -s, lat, -sTip, latTip, head, P.art and math.deg(g) or 0, self.fpTrPhase or "approche")
    end

    -- 1. dos à la benne : recul en tournant
    if self.fpTrPhase == nil and not self.fpTrTurned and math.abs(head) > ADLoaderJob.TRAILER_TURN_HEAD then
        -- côté où tourner l'avant : celui qui prend le moins de profondeur vers la benne ; pas la place pour
        -- l'arrière de ce côté -> l'autre ; égalité : la place libre, sinon l'avant vers la ligne
        local side = lat > 0 and -1 or 1
        local _, dP = fpTurnPlan(1, t, lat, Rr, Rf)
        local _, dM = fpTurnPlan(-1, t, lat, Rr, Rf)
        local cP, cM = self:fpTurnClear(1, dx, dz, sp), self:fpTurnClear(-1, dx, dz, sp)
        if cP ~= nil and cP < ADLoaderJob.SPACE_SWING_MIN then
            dP = dP + 100
        end
        if cM ~= nil and cM < ADLoaderJob.SPACE_SWING_MIN then
            dM = dM + 100
        end
        if dP < dM - 1 then
            side = 1
        elseif dM < dP - 1 then
            side = -1
        elseif math.abs(lat) < ADLoaderJob.TURN_SIDE_FREE and cP ~= nil and cM ~= nil and cP ~= cM then
            side = cP > cM and 1 or -1
        end
        self:fpTrSetPhase("retourne")
        self.fpTrSide = side
        local _, innerLeft = self:fpTurnClear(side, dx, dz, sp)
        self.fpTrInnerLeft = innerLeft -- côté (de la machine) vers lequel l'arrière part pendant l'arc
        self.fpTrArc = { t0 = now, len = 0 }
        self.fpTrStart = { x = px, z = pz }
        log("%s : ligne benne : dos a la benne (cap %.0f deg, cote %.2f m, %.1f m du bord), recule en tournant l'avant vers les cotes %s, rayon %.1f m (place cote arriere : %s m)",
            nameOf(v), head, lat, -s, side > 0 and "+" or "-", Rr, tostring(side > 0 and cP or cM))
    end
    if self.fpTrPhase == "retourne" then
        local side = self.fpTrSide
        -- rayon réel : longueur parcourue / angle tourné, une fois le braquage en place
        local arc = self.fpTrArc
        if arc.lx ~= nil then
            arc.len = arc.len + MathUtil.vector2Length(px - arc.lx, pz - arc.lz)
        end
        arc.lx, arc.lz = px, pz
        if arc.tA == nil and now - arc.t0 > ADLoaderJob.TURN_HOLD + 1500 then
            arc.tA = t
            arc.len = 0
        end
        local moved = MathUtil.vector2Length(px - self.fpTrStart.x, pz - self.fpTrStart.z)
        local tb = t - P.share * g -- cap de la machine entière (articulée : sans le saut de la partie avant)
        local onSide = tb * side > 0
        -- rayon réel, dès 25 deg tournés braquage en place : sert tout de suite à la prévision
        if arc.tA ~= nil then
            local turned = math.abs(fpWrap(t - arc.tA))
            if turned >= math.rad(25) and arc.len > 1 then
                arc.r = math.max(3, math.min(12, arc.len / turned))
                arc.turned = turned
                ADLoaderJob.fpTurnR[v] = arc.r
                if arc.planR == nil or math.abs(arc.r - arc.planR) > 0.3 then
                    arc.planR = arc.r
                    self.fpTrPlan = nil -- rayon changé : les essais repartent avec le bon
                end
            end
        end
        local why = nil
        if onSide and math.abs(tb) <= math.rad(ADLoaderJob.TURN_PHI_MIN) then
            why = "assez tournee"
        elseif -s < ADLoaderJob.TURN_GUARD then
            why = "trop pres de la benne"
        elseif moved >= 1 and sp ~= nil and sp.AR < ADLoaderJob.SPACE_BACK_STOP then
            why = string.format("plus que %.1f m libres derriere", sp.AR)
        elseif moved >= 1 and self:fpBackBlocked(dt) then
            why = "bloquee derriere"
        elseif moved < 1 and now - arc.t0 > ADLoaderJob.TURN_START_MAX then
            why = "ne recule pas"
        elseif moved >= 1 and sp ~= nil and self.fpTrInnerLeft ~= nil and (self.fpTrInnerLeft and sp.ARG or sp.ARD) < ADLoaderJob.TURN_SIDE_STOP then
            why = string.format("plus que %.1f m libres a l'arriere %s", self.fpTrInnerLeft and sp.ARG or sp.ARD, self.fpTrInnerLeft and "gauche" or "droit")
        elseif onSide and math.abs(tb) <= math.rad(ADLoaderJob.TURN_PHI_MAX) then
            -- prévision : la marche avant d'ici arrive en face, ou tourner plus ne ferait pas mieux -> on y va
            why = self:fpTrTurnPlan(P, s, lat, t, g, side)
            -- [FP-DEBUT Chargeur-benne-large 1.4.9.0] « au mieux » (pas en face) : d'abord chercher un recul de côté
            if why ~= "prevision en face" and P.art then -- (machines articulées seulement : réglé sur le banc pour elles)
                local pl = self.fpTrPlan
                if pl ~= nil and pl.stopScore ~= nil and (pl.stopScore <= 2 or (pl.stopY ~= nil
                    and math.abs(pl.stopY) <= ADLoaderJob.WIDE_STD_Y
                    and math.abs(math.deg(pl.stopT)) <= ADLoaderJob.WIDE_STD_HEAD)) then
                    -- (un arrêt « en face » est prévu plus loin sur l'arc, ou « au mieux » arrive presque en face : le
                    -- recul de correction sera court, rien à chercher)
                else
                    local w = self:fpTrWidePlan(P, s, lat, t, g, side)
                    if not w.done then
                        why = nil
                    elseif w.stopCap ~= nil then
                        why = nil
                        if math.abs(tb) <= w.stopCap + math.rad(0.5) then
                            why = "recul de cote"
                        end
                    end
                end
            end
            -- [FP-FIN Chargeur-benne-large 1.4.9.0]
        end
        -- [Chargeur-benne-large 1.4.9.0] arc fini près de la benne, machine en travers : recul de côté si un essai arrive en face
        if why == "trop pres de la benne" and P.art and onSide and math.abs(tb) <= math.rad(ADLoaderJob.WIDE_HEAD_MAX) and self:fpTrWideNow(P, s, lat, t, g) then
            why = "recul de cote"
        end
        if why ~= nil then
            if arc.r ~= nil then
                log("%s : rayon de braquage mesure %.1f m (%.1f m pour %.0f deg)", nameOf(v), arc.r, arc.len, math.deg(arc.turned))
            end
            local m = self.fpTrPred
            log("%s : ligne benne : recul en tournant fini (%s) : cap %.0f deg, cote %.2f m, %.1f m du bord, recule de %.1f m, prevision fourche cote %s m cap %s deg",
                nameOf(v), why, head, lat, -s, moved, m ~= nil and m.y ~= nil and string.format("%.2f", m.y) or "?",
                m ~= nil and m.t ~= nil and string.format("%.0f", -math.deg(m.t)) or "?")
            if why == "recul de cote" then
                -- [Chargeur-benne-large 1.4.9.0] même sens de marche : pas d'arrêt
                self.fpTrPhase = "cote"
                self.fpTrPred, self.fpTrPlan, self.fpTrWideP = nil, nil, nil
                self.fpBackStart, self.fpBackSince, self.fpBackWaitUntil, self.fpBackSensorSince, self.fpBackSensorLogged = nil, nil, nil, nil, nil
                self.fpTrCote = { x = px, z = pz, tb = tb }
            else
                self:fpTrSetPhase(nil)
                self.fpTrWideP = nil
            end
            self.fpTrTurned = true
        else
            -- braqué à fond, l'avant vers le côté choisi (le cap tourne toujours dans le même sens)
            local cmd = t - side * math.rad(60)
            local wx, wz = dx * math.cos(cmd) - dz * math.sin(cmd), dz * math.cos(cmd) + dx * math.sin(cmd)
            self.targetPoint = { x = px - wx * 10, z = pz - wz * 10 }
            return self.DRIVESTRATEGY_REVERSE
        end
    end

    -- [FP-DEBUT Chargeur-benne-large 1.4.9.0] recul de côté : tout droit, jusqu'à ce que la marche avant large arrive en face
    if self.fpTrPhase == "cote" then
        local c = self.fpTrCote
        local moved = MathUtil.vector2Length(px - c.x, pz - c.z)
        local why = nil
        if -s < ADLoaderJob.WIDE_NEAR then
            why = "trop pres de la benne"
        elseif moved >= ADLoaderJob.WIDE_BACK_MAX then
            why = "recul maxi"
        elseif sp ~= nil and sp.AR < ADLoaderJob.WIDE_BACK_STOP then
            why = string.format("plus que %.1f m libres derriere", sp.AR)
        elseif moved >= 1 and self:fpBackBlocked(dt) then
            why = "bloquee derriere"
        elseif moved >= 0.5 then
            P.aim = fpWideAim
            local _, sc = self:fpTrPredict(P, s, lat, t, g)
            P.aim = nil
            if sc <= ADLoaderJob.WIDE_STOP_SCORE then
                why = "prevision en face"
            elseif moved >= 2 and c.best ~= nil and c.best <= 1.6 and sc > c.best + 0.3 then
                why = "prevision en face, ne s'ameliore plus"
            end
            c.best = math.min(c.best or sc, sc)
        end
        if why ~= nil then
            local m = self.fpTrPred
            log("%s : ligne benne : recul de cote fini (%s) : cap %.0f deg, cote %.2f m, %.1f m du bord, recule de %.1f m, prevision fourche cote %s m cap %s deg",
                nameOf(v), why, head, lat, -s, moved, m ~= nil and m.y ~= nil and string.format("%.2f", m.y) or "?",
                m ~= nil and m.t ~= nil and string.format("%.0f", -math.deg(m.t)) or "?")
            self:fpTrSetPhase(nil)
            self.fpTrWide = true
        else
            self.targetPoint = { x = px - hx * 10, z = pz - hz * 10 } -- braquage ramené droit (comme la prévision)
            return self.DRIVESTRATEGY_REVERSE
        end
    end
    -- [FP-FIN Chargeur-benne-large 1.4.9.0]

    -- 3. recul de correction : jusqu'à ce que la prévision de la marche avant arrive en face
    if self.fpTrPhase == "recul" then
        local moved = (self.fpTrRecS or s) - s
        local why = nil
        if -s >= ADLoaderJob.TRAILER_BACK_MAX then
            why = "recul maxi"
        elseif moved >= 2 and sp ~= nil and sp.AR < ADLoaderJob.SPACE_BACK_STOP then
            why = string.format("plus que %.1f m libres derriere", sp.AR)
        elseif moved >= 2 and self:fpBackBlocked(dt) then
            why = "bloquee derriere"
        elseif moved >= ADLoaderJob.TRAILER_BACK_MIN then
            local ok = self:fpTrPredict(P, s, lat, t, g)
            if ok then
                why = "prevision en face"
            end
        end
        if why ~= nil then
            log("%s : ligne benne : recul fini a %.1f m (%s ; cote %.2f m, cap %.0f deg, recule de %.1f m), nouvelle approche",
                nameOf(v), -s, why, lat, head, moved)
            self:fpTrSetPhase(nil)
        else
            local rx, rz = px - hx * ADLoaderJob.LINE_BACK_AHEAD, pz - hz * ADLoaderJob.LINE_BACK_AHEAD
            local _, latR = lineCoords(e, dx, dz, rx, rz)
            local capMaxR = math.rad(ADLoaderJob.TRAILER_BACK_CAP)
            local wantR = math.max(-capMaxR, math.min(capMaxR, math.atan(ADLoaderJob.TRAILER_BACK_K * latR)))
            local wxR, wzR = dx * math.cos(wantR) - dz * math.sin(wantR), dz * math.cos(wantR) + dx * math.sin(wantR)
            self.targetPoint = { x = px - wxR * 10, z = pz - wzR * 10 }
            return self.DRIVESTRATEGY_REVERSE
        end
    elseif -sTip <= ADLoaderJob.TRAILER_CHECK_DIST and -sTip > 0
        and (math.abs(latTip) > ADLoaderJob.TRAILER_TOL or math.abs(head) > ADLoaderJob.TRAILER_HEAD) then
        if (self.fpTrRecN or 0) < ADLoaderJob.TRAILER_RECUL_MAX then
            self.fpTrRecN = (self.fpTrRecN or 0) + 1
            log("%s : ligne benne : pas en face (fourche cote %.2f m, cap %.0f deg), recul n°%d", nameOf(v), latTip, head, self.fpTrRecN)
            self:fpTrSetPhase("recul")
            self.fpTrWide = nil
            self.fpTrRecS = s
            self.targetPoint = { x = px - hx * 10, z = pz - hz * 10 }
            return self.DRIVESTRATEGY_REVERSE
        elseif not self.fpTrGiveUpLogged then
            self.fpTrGiveUpLogged = true
            log("%s : ligne benne : toujours pas en face apres %d reculs (fourche cote %.2f m, cap %.0f deg), vide comme ca",
                nameOf(v), self.fpTrRecN or 0, latTip, head)
        end
    end

    -- 2. marche avant : point de la ligne visé devant (même loi que la prévision)
    local aim = t + (self.fpTrWide and fpWideAim or fpForwardAim)(P, s, lat, t, g)
    local ax, az = dx * math.cos(aim) - dz * math.sin(aim), dz * math.cos(aim) + dx * math.sin(aim)
    self.targetPoint = { x = px + ax * 10, z = pz + az * 10 }
    return self.DRIVESTRATEGY_FORWARDS
end

-- [Chargeur-benne-large 1.4.9.0] vrai pendant le virage de la marche avant large (fourche encore loin de la benne)
function LoaderTask:fpWideTurning()
    if not self.fpTrWide or self.fpTrPhase ~= nil then
        return false
    end
    local head = self:fpTrailerHead()
    local d = self:fpForkTrailerDist()
    return head ~= nil and math.abs(head) > ADLoaderJob.WIDE_LIFT_HEAD and (d == nil or d > ADLoaderJob.TRAILER_STOP_DIST + 1)
end

-- fourche en position route pendant le recul en tournant (levée ensuite, comme avant)
function LoaderTask:driveToBGAUnload(dt)
    self.fpLiftMoving = nil -- (1.4.9.2)
    if not self.unloadToTrigger and self.targetTrailer ~= nil and (self:fpTrailerTurning() or self.fpTrPhase == "recul" or self.fpTrPhase == "cote" or self:fpWideTurning()) then
        -- (1.4.8.8) aussi pendant le recul de correction : log 1.4.8.6 20h18:10-28, godet monté puis redescendu
        -- (arrêts de 5 s) pendant le recul, à moins de 10 m de la benne
        self.shovelTarget = self.SHOVELSTATE_TRANSPORT
        if self.shovelState ~= self.shovelTarget then
            self.vehicle.ad.specialDrivingModule:stopVehicle()
            self.vehicle.ad.specialDrivingModule:update(dt)
            return
        end
        self.driveStrategy = self:getDriveStrategyToTrailer(dt)
        self:handleDriveStrategy(dt)
        return
    end
    -- [FP-DEBUT Chargeur-benne-leve-en-roulant 1.4.9.2]
    -- (30/11, log 1.4.8.6 20h20:41-46 et 20h21:23-29) godet levé à l'arrêt : 5 s d'arrêt à chaque approche de la
    -- benne. Maintenant levé EN ROULANT : dès que la fourche est à RAISE_DIST m de la benne et la machine presque
    -- en face (LIFT_MOVE_HEAD deg), à LIFT_MOVE_SPEED km/h au plus ; arrêt seulement si elle arrive à
    -- TRAILER_STOP_DIST m sans être en haut. Avant ce point : position route.
    if not self.unloadToTrigger and self.targetTrailer ~= nil and self.shovelState ~= self.SHOVELSTATE_BEFORE_UNLOAD then
        local d, head = self:fpForkTrailerDist(), self:fpTrailerHead()
        if d ~= nil and head ~= nil then
            if d <= ADLoaderJob.RAISE_DIST and (math.abs(head) <= ADLoaderJob.LIFT_MOVE_HEAD or d <= ADLoaderJob.TRAILER_STOP_DIST + 1) then
                self.shovelTarget = self.SHOVELSTATE_BEFORE_UNLOAD
            elseif self.shovelTarget ~= self.SHOVELSTATE_BEFORE_UNLOAD then
                self.shovelTarget = self.SHOVELSTATE_TRANSPORT
            end
            local lifting = self.shovelTarget == self.SHOVELSTATE_BEFORE_UNLOAD
            if (lifting and d < ADLoaderJob.TRAILER_STOP_DIST) or (not lifting and self.shovelState ~= self.shovelTarget) then
                -- pas encore en haut tout près de la benne, ou pas encore en position route : arrêt (comme avant)
                self.vehicle.ad.specialDrivingModule:stopVehicle()
                self.vehicle.ad.specialDrivingModule:update(dt)
                return
            end
            self.fpLiftMoving = lifting
            self.driveStrategy = self:getDriveStrategyToTrailer(dt)
            self:handleDriveStrategy(dt)
            -- (suite d'origine de UnloadBGATask.driveToBGAUnload)
            if self.inShovelRangeTimer:timer(self:getShovelInTrailerRange(), 350, dt) then
                self.action = self.ACTION_UNLOAD
            end
            if self.targetTrailer == nil or (self.trailerLeftCapacity or 1) <= 0.1 then
                self.action = self.ACTION_REVERSEFROMUNLOAD
                self.shovelTarget = self.SHOVELSTATE_BEFORE_UNLOAD
                self.shovel:setDischargeState(Dischargeable.DISCHARGE_STATE_OFF, true)
            end
            return
        end
    end
    -- [FP-FIN Chargeur-benne-leve-en-roulant 1.4.9.2]
    return UnloadBGATask.driveToBGAUnload(self, dt)
end
-- [FP-FIN Chargeur-benne-manoeuvre 1.4.8.5]

-- [FP-DEBUT Chargeur-silo-prevision 1.4.8.6]
-- (30/11 18h50-51, log 1.4.8.2) entrée du silo : « entree de travers (cote 0.13 m, cap -2 deg), recule » puis 12 m
-- de recul jusqu'à LINE_APPROACH pour 3 cm hors tolérance. Rejoué sur le banc hors jeu (mêmes chiffres : -1,51 m /
-- -16 deg puis 0,15 m / -4 deg). Maintenant : pendant le recul, la marche avant vers l'entrée est prévue d'ici
-- (même prévision que pour la benne, avec la loi de l'approche du silo) ; le recul s'arrête dès qu'elle arrive
-- alignée avec de la marge (LINE_PRED_TOL x la tolérance). Recul et approche conduits sur le cap de la machine
-- entière (cap avant - part x articulation).
ADLoaderJob.LINE_PRE_HEAD = 45    -- (1.4.8.8) deg : contrôle « serait de travers » seulement tournée vers le silo
ADLoaderJob.LINE_PRED_MIN = 2     -- m reculés au moins avant d'écouter la prévision
ADLoaderJob.LINE_PRED_TOL = 0.5   -- prévision « alignée » : écart et cap sous la moitié de la tolérance
ADLoaderJob.LINE_CAP_K_ART = 0.3  -- (1.4.8.7) articulée : gain de l'approche (0,4 sinon), simulé
ADLoaderJob.LINE_AHEAD_BODY = true -- (1.4.8.7) approche : point devant pris sur le cap redressé
ADLoaderJob.POSE_TOL = 1.5       -- (1.4.8.7) fourche posée : écart accepté = tolérance x 1,5 (sinon recul)
ADLoaderJob.LINE_BODY = 1         -- 1 = cap de la machine entière, 0 = cap de la partie avant (comme avant)

function LoaderTask:fpArtShare()
    local v = self.vehicle
    if not articulated(v) then
        return 0
    end
    return ADLoaderJob.fpTurnShare[v] or 0.5
end

-- loi de l'approche du silo (fpLineApproach, point 4), pour la prévision
local function fpSiloAim(P, s, y, t, g)
    local latA = y + ADLoaderJob.LINE_CAP_AHEAD * math.sin(ADLoaderJob.LINE_AHEAD_BODY and (t - P.share * g) or t)
    local capMax = math.rad(ADLoaderJob.LINE_CAP_MAX)
    local want = math.max(-capMax, math.min(capMax, -math.atan((P.art and ADLoaderJob.LINE_CAP_K_ART or ADLoaderJob.LINE_CAP_K) * latA)))
    return fpWrap(want - (t - ADLoaderJob.LINE_BODY * P.share * g))
end

-- prévision de l'approche du silo depuis la pose (s, cote, cap t en rad, articulation g) : alignée à l'entrée ?
function LoaderTask:fpLinePredictOk(s, lat, t, g, forkAhead)
    local now = g_time or 0
    local m = self.fpLinePred
    if m ~= nil and now - m.at < ADLoaderJob.PRED_TIME then
        return m.ok, m.y, m.t
    end
    local tol = ADLoaderJob.LINE_TOL
    if self.shovelOffsetCounter == 0 or (self.highestShovelOffsetCounter ~= nil and self.shovelOffsetCounter > self.highestShovelOffsetCounter) then
        tol = math.min(tol, ADLoaderJob.LINE_TOL_WALL)
    end
    local P = self:fpTurnModel(forkAhead, self.fpLineModel or {})
    self.fpLineModel = P
    P.aim, P.check, P.v, P.vNear, P.nearDist = fpSiloAim, ADLoaderJob.LINE_END, ADLoaderJob.LINE_SPEED / 3.6, 4 / 3.6, 10
    local py, pt = fpPredict(P, s, lat, t, g, 0)
    m = { at = now, y = py, t = pt }
    m.ok = py ~= nil and math.abs(py) <= tol * ADLoaderJob.LINE_PRED_TOL
        and math.abs(math.deg(pt)) <= ADLoaderJob.LINE_HEAD * ADLoaderJob.LINE_PRED_TOL
    if m.ok and not P.art then -- [Chargeur-silo-rigide 1.5.0.8] rigide : châssis prévu sur la ligne aussi
        m.ok = math.abs(py - forkAhead * math.sin(pt)) <= (tol + self:fpBodyTol()) * ADLoaderJob.LINE_PRED_TOL
    end
    self.fpLinePred = m
    return m.ok, py, pt
end
-- [FP-FIN Chargeur-silo-prevision 1.4.8.6]
-- [FP-DEBUT Chargeur-benne-recul 1.4.7.7]
ADLoaderJob.TRAILER_LINE_SPEED = 5
ADLoaderJob.TRAILER_CHECK_DIST = 3
ADLoaderJob.TRAILER_TOL = 0.8
ADLoaderJob.TRAILER_HEAD = 12
ADLoaderJob.TRAILER_TURN_HEAD = 100 -- (1.4.8.5 : 60 -> 100) au-delà : recul en tournant pour se mettre face à la benne
-- [FP-FIN Chargeur-benne-recul 1.4.7.7]
-- [FP-FIN Chargeur-benne-face 1.4.7.4]


-- [FP-DEBUT Chargeur-capteurs 1.4.8.2]
-- (30/11 18h36) capteurs autour de la chargeuse : place libre (murs, bâtiments, engins) dans 8 directions, mesurée
-- par rayons horizontaux à plusieurs hauteurs toutes les SPACE_TIME ms pendant la sortie du silo et l'approche de la
-- benne. AV / AVG / AVD partent de la partie avant, G / D / ARG / ARD / AR de la partie arrière. Distances comptées
-- depuis le bord de la machine pour AV et AR. Sert à : arrêter le recul de sortie quand il ne reste plus
-- SPACE_BACK_STOP m derrière ; ne pas braquer en reculant si l'arrière n'a pas SPACE_SWING_MIN m pour se déporter.
ADLoaderJob.SPACE_LEN = 25          -- m de portée
ADLoaderJob.SPACE_HEIGHTS = { 0.6, 1.5 }
ADLoaderJob.SPACE_TIME = 250        -- ms entre deux mesures
ADLoaderJob.SPACE_BACK_STOP = 3     -- m libres derrière : fin du recul de sortie
ADLoaderJob.SPACE_BACK_DONE = 4     -- m reculés au moins avant cet arrêt
ADLoaderJob.SPACE_SWING_MIN = 5     -- m libres en diagonale arrière pour braquer en reculant
ADLoaderJob.SPACE_LOG_TIME = 1000   -- ms entre deux lignes « place libre »

function LoaderTask:fpSpaceCb(hitObjectId, x, y, z, distance)
    if hitObjectId ~= nil and hitObjectId ~= 0 and distance ~= nil then
        local obj = g_currentMission ~= nil and g_currentMission.getNodeObject ~= nil and g_currentMission:getNodeObject(hitObjectId) or nil
        local own = obj ~= nil and (obj == self.vehicle or obj == self.shovel or rootOf(obj) == self.vehicle)
        if not own and (self.fpSpaceDist == nil or distance < self.fpSpaceDist) then
            self.fpSpaceDist = distance
        end
    end
    return true
end

function LoaderTask:fpSpaceRay(x, y, z, dx, dz, mask)
    local best = nil
    -- hauteurs comptées depuis le sol
    if g_terrainNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        y = getTerrainHeightAtWorldPos(g_terrainNode, x, 0, z)
    end
    for _, h in ipairs(ADLoaderJob.SPACE_HEIGHTS) do
        self.fpSpaceDist = nil
        raycastAll(x, y + h, z, dx, 0, dz, ADLoaderJob.SPACE_LEN, "fpSpaceCb", self, mask)
        if self.fpSpaceDist ~= nil and (best == nil or self.fpSpaceDist < best) then
            best = self.fpSpaceDist
        end
    end
    return best or ADLoaderJob.SPACE_LEN
end

-- renvoie { AV, AVG, AVD, G, D, ARG, ARD, AR } en mètres (SPACE_LEN = rien vu), nil si pas mesurable
function LoaderTask:fpSpace()
    local now = g_time or 0
    if self.fpSpaceMem ~= nil and now - self.fpSpaceAt < ADLoaderJob.SPACE_TIME then
        return self.fpSpaceMem
    end
    local v = self.vehicle
    if raycastAll == nil or CollisionFlag == nil or v == nil or v.components == nil or v.components[1] == nil then
        return nil
    end
    local front = (self.fpDirNode ~= nil and self:fpDirNode()) or v.components[1].node
    local rear = self:fpRearNode() -- (1.4.8.5) partie arrière : le composant le plus en arrière vu de la partie avant
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0) + (CollisionFlag.VEHICLE or 0)
    local len = (v.size ~= nil and v.size.length) or 8
    local fx, fy, fz = getWorldTranslation(front)
    local fhx, _, fhz = localDirectionToWorld(front, 0, 0, 1)
    local flx, _, flz = localDirectionToWorld(front, 1, 0, 0)
    local rx, ry, rz = getWorldTranslation(rear)
    local rhx, _, rhz = localDirectionToWorld(rear, 0, 0, 1)
    local rlx, _, rlz = localDirectionToWorld(rear, 1, 0, 0)
    local k = 0.7071
    local sp = {}
    sp.AV = self:fpSpaceRay(fx, fy, fz, fhx, fhz, mask)
    sp.AVG = self:fpSpaceRay(fx, fy, fz, (fhx + flx) * k, (fhz + flz) * k, mask)
    sp.AVD = self:fpSpaceRay(fx, fy, fz, (fhx - flx) * k, (fhz - flz) * k, mask)
    sp.G = self:fpSpaceRay(rx, ry, rz, rlx, rlz, mask)
    sp.D = self:fpSpaceRay(rx, ry, rz, -rlx, -rlz, mask)
    sp.ARG = self:fpSpaceRay(rx, ry, rz, (-rhx + rlx) * k, (-rhz + rlz) * k, mask)
    sp.ARD = self:fpSpaceRay(rx, ry, rz, (-rhx - rlx) * k, (-rhz - rlz) * k, mask)
    sp.AR = self:fpSpaceRay(rx, ry, rz, -rhx, -rhz, mask)
    -- AR compté depuis le bord arrière de la machine
    local _, _, rootZ = worldToLocal(v.components[1].node, rx, ry, rz)
    local off = (v.size ~= nil and v.size.lengthOffset) or 0
    local overhang = math.max(0, rootZ - (off - len / 2))
    if sp.AR < ADLoaderJob.SPACE_LEN then
        sp.AR = math.max(0, sp.AR - overhang)
    end
    sp.lx, sp.lz = rlx, rlz -- (1.4.8.5) vers la gauche de la partie arrière
    self.fpSpaceMem, self.fpSpaceAt = sp, now
    return sp
end

function LoaderTask:fpSpaceLog(sp)
    local now = g_time or 0
    if sp == nil or (self.fpSpaceLogAt ~= nil and now - self.fpSpaceLogAt < ADLoaderJob.SPACE_LOG_TIME) then
        return
    end
    self.fpSpaceLogAt = now
    log("%s : place libre (m) : AV %.1f, AVG %.1f, AVD %.1f, G %.1f, D %.1f, ARG %.1f, ARD %.1f, AR %.1f", nameOf(self.vehicle),
        sp.AV, sp.AVG, sp.AVD, sp.G, sp.D, sp.ARG, sp.ARD, sp.AR)
end
-- [FP-FIN Chargeur-capteurs 1.4.8.2]

-- [FP-DEBUT Chargeur-fin-silo-tas 1.5.2.4]
-- (1/12 20h18, log 1.5.2.0) couloir vide dans le silo, godet à 0 % sur toute la longueur : la fourche s'arrête 0,8 m
-- après le fond et repousse le reste dehors ; le tas poussé derrière le fond n'était ni compté ni repris (passes
-- à vide sans fin). Fond ouvert (rayons libres derrière le fond) : le tas derrière le fond du couloir, sur au plus
-- TAIL_MAX m, compte dans la rangée et la passe de chargement va jusqu'à lui, TAIL_ROOM m avant tout obstacle.
-- Fond fermé (mur) : rien ne change.
ADLoaderJob.TAIL_MAX = 6          -- m après le fond
ADLoaderJob.TAIL_ROOM = 1.5       -- m gardés avant un obstacle derrière le fond
ADLoaderJob.TAIL_MIN_L = 100      -- L : en dessous, tas ignoré
ADLoaderJob.TAIL_HEIGHTS = { 0.5, 1.2 }

-- fond du couloir courant (milieu du couloir) et sens vers le fond
function LoaderTask:fpLaneEnd()
    local e, dx, dz = self:fpLine()
    if e == nil or self.vecH == nil then
        return nil
    end
    local L = MathUtil.vector2Length(self.vecH.x, self.vecH.z)
    return e.x + dx * L, e.z + dz * L, dx, dz
end

-- longueur libre derrière le fond du couloir courant (0 : fond fermé), mesurée une fois par couloir et par outil
function LoaderTask:fpTailRoom()
    if raycastClosest == nil or CollisionFlag == nil or self.targetBunker == nil then
        return 0
    end
    local t = self:fpLaneShiftTable()
    local lane = self.shovelOffsetCounter or 0
    t.tail = t.tail or {}
    local c = t.tail[lane]
    if c ~= nil and c.tool == self.shovel then
        return c.room
    end
    local fx, fz, dx, dz = self:fpLaneEnd()
    if fx == nil then
        return 0
    end
    local m = self:fpMeasureWalls()
    local half = ((m ~= nil and m.W) or self.shovelWidth or 3) / 2
    local gy = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, fx, 0, fz)
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0)
    local len = 1 + ADLoaderJob.TAIL_MAX + ADLoaderJob.TAIL_ROOM
    local hit
    for _, side in ipairs({ -half, 0, half }) do
        for _, h in ipairs(ADLoaderJob.TAIL_HEIGHTS) do
            -- départ 1 m avant le fond : un mur pile au fond est vu
            local x, z = fx - dx * 1 + (-dz) * side, fz - dz * 1 + dx * side
            local d = self:fpRay(x, gy + h, z, dx, dz, len, mask)
            if d ~= nil and (hit == nil or d < hit) then
                hit = d
            end
        end
    end
    local room = ADLoaderJob.TAIL_MAX
    if hit ~= nil then
        room = math.max(0, math.min(ADLoaderJob.TAIL_MAX, hit - 1 - ADLoaderJob.TAIL_ROOM))
    end
    t.tail[lane] = { tool = self.shovel, room = room }
    log("%s : couloir %d : derriere le fond %s", nameOf(self.vehicle), lane,
        hit == nil and string.format("libre sur %.0f m", room) or string.format("obstacle a %.1f m du fond, %.1f m utilisables", hit - 1, room))
    return room
end

-- tas derrière le fond du couloir courant (L), sur la longueur libre
function LoaderTask:fpTailLevel(room)
    if room == nil or room < 0.5 or DensityMapHeightUtil == nil or DensityMapHeightUtil.getFillLevelAtArea == nil then
        return 0
    end
    local fx, fz, dx, dz = self:fpLaneEnd()
    if fx == nil then
        return 0
    end
    local m = self:fpMeasureWalls()
    local half = ((m ~= nil and m.W) or self.shovelWidth or 3) / 2
    local sx, sz = fx - (-dz) * half, fz - dx * half
    local wx, wz = fx + (-dz) * half, fz + dx * half
    local hx, hz = sx + dx * room, sz + dz * room
    local total = 0
    for _, ft in ipairs(self.fpFillTypes or {}) do
        local ok, l = FarmPilotCall(DensityMapHeightUtil.getFillLevelAtArea, ft, sx, sz, wx, wz, hx, hz)
        if ok and type(l) == "number" then
            total = total + l
        end
    end
    return total >= ADLoaderJob.TAIL_MIN_L and total or 0
end

local fpRowBeforeTail = LoaderTask.checkForFillLevelInCurrentRow
function LoaderTask:checkForFillLevelInCurrentRow()
    local level = fpRowBeforeTail(self)
    local ok, room = FarmPilotCall(self.fpTailRoom, self)
    if ok and room ~= nil and room > 0 then
        local ok2, tail = FarmPilotCall(self.fpTailLevel, self, room)
        if ok2 and tail ~= nil and tail > 0 then
            level = level + tail
        end
    end
    return level
end

-- passe de chargement : décidée au début de la passe (tas derrière le fond -> cible prolongée)
local fpLoadBeforeTail = LoaderTask.loadFromBGA
function LoaderTask:loadFromBGA(dt)
    local now = g_time or 0
    if self.fpTailAt == nil or now - self.fpTailAt > 500 then
        self.fpTailUse = 0
        local ok, room = FarmPilotCall(self.fpTailRoom, self)
        if ok and room ~= nil and room > 0 then
            local ok2, tail = FarmPilotCall(self.fpTailLevel, self, room)
            if ok2 and tail ~= nil and tail > 0 then
                self.fpTailUse = room
                log("%s : couloir %d : tas de %s derriere le fond, la passe va %.1f m plus loin", nameOf(self.vehicle),
                    self.shovelOffsetCounter or 0, ADLoaderJob.litersText(tail), room)
            end
        end
    end
    self.fpTailAt = now
    return fpLoadBeforeTail(self, dt)
end

local fpTargetBeforeTail = LoaderTask.getTargetForShovelOffset
function LoaderTask:getTargetForShovelOffset(inFront)
    if self.action == self.ACTION_LOAD and inFront ~= nil and inFront < -1 and (self.fpTailUse or 0) > 0 then
        inFront = inFront - self.fpTailUse
    end
    return fpTargetBeforeTail(self, inFront)
end
-- [FP-FIN Chargeur-fin-silo-tas 1.5.2.4]

-- [FP-DEBUT Chargeur-signal-fin 1.5.2.6]
-- (1/12 20h55, log 1.5.2.0) silo vide (« depart refuse (gui_ad_loader_empty) ») : la benne au point de chargement
-- attendait 90 % puis 4 min sans changement avant de partir. Chargeur fini (silo vide, quantité atteinte) ou refusé
-- car la source est vide : signal posé sur chaque engin arrêté avec une benne près de la source. Le chauffeur de la
-- benne le lit une fois (ADLoaderJob.takeDone) : part vider tout de suite, fin de mission.
ADLoaderJob.DONE_VALID = 300000 -- ms : signal oublié après 5 min

function ADLoaderJob.signalDone(loader, source, why)
    if source == nil or source.x == nil then
        return 0
    end
    local n = 0
    local seen = {}
    for _, v in pairs(AutoDrive.getAllVehicles()) do
        if v ~= loader and v.spec_trailer ~= nil and v.spec_fillUnit ~= nil and v.components ~= nil then
            local root = rootOf(v)
            if root ~= nil and root ~= loader and root.ad ~= nil and not seen[root] then
                local tx, _, tz = getWorldTranslation(v.components[1].node)
                if MathUtil.vector2Length(tx - source.x, tz - source.z) <= ADLoaderJob.TRAILER_RANGE then
                    seen[root] = true
                    root.ad.fpLoaderDone = { at = g_time or 0, why = why }
                    n = n + 1
                    log("%s : fini (%s) : signal a %s de partir vider", nameOf(loader), tostring(why), nameOf(root))
                end
            end
        end
    end
    return n
end

-- lu une fois par le chauffeur de la benne : raison (texte) ou nil
function ADLoaderJob.takeDone(vehicle)
    local d = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpLoaderDone or nil
    if d == nil then
        return nil
    end
    vehicle.ad.fpLoaderDone = nil
    if (g_time or 0) - (d.at or 0) > ADLoaderJob.DONE_VALID then
        return nil
    end
    return d.why
end

local fpFinishBeforeSignal = LoaderTask.finishJob
function LoaderTask:finishJob(key)
    if not self.fpDone and (key == "gui_ad_loader_doneEmpty" or key == "gui_ad_loader_doneQty") then
        FarmPilotCall(ADLoaderJob.signalDone, self.vehicle, self.fpSource, key == "gui_ad_loader_doneEmpty" and "source vide" or "quantite atteinte")
    end
    return fpFinishBeforeSignal(self, key)
end

local fpRefusalBeforeSignal = ADLoaderJob.refusal
function ADLoaderJob.refusal(vehicle, source)
    local key = fpRefusalBeforeSignal(vehicle, source)
    if key == "gui_ad_loader_empty" then
        FarmPilotCall(ADLoaderJob.signalDone, vehicle, source, "source vide au depart")
    end
    return key
end
-- chargeur qui redémarre une prise : ancien signal de fin effacé sur les bennes autour de la source
-- (sinon une benne qui recommence à charger dans les 5 min le lisait et repartait tout de suite)
function ADLoaderJob.clearDone(loader, source)
    if source == nil or source.x == nil then
        return
    end
    for _, v in pairs(AutoDrive.getAllVehicles()) do
        if v ~= loader and v.spec_trailer ~= nil and v.components ~= nil then
            local root = rootOf(v)
            if root ~= nil and root.ad ~= nil and root.ad.fpLoaderDone ~= nil then
                local tx, _, tz = getWorldTranslation(v.components[1].node)
                if MathUtil.vector2Length(tx - source.x, tz - source.z) <= ADLoaderJob.TRAILER_RANGE then
                    root.ad.fpLoaderDone = nil
                    log("%s : reprend une prise : ancien signal de fin efface sur %s", nameOf(loader), nameOf(root))
                end
            end
        end
    end
end

local fpInitBeforeSignal = LoaderTask.initializeBGA
function LoaderTask:initializeBGA()
    FarmPilotCall(ADLoaderJob.clearDone, self.vehicle, self.fpSource)
    return fpInitBeforeSignal(self)
end
-- [FP-FIN Chargeur-signal-fin 1.5.2.6]
