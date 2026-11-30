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
-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
    -- (29/11) fourche en position route (2,1 m) vers la benne, levée (4,7 m) seulement à RAISE_DIST m de la benne
    local r = UnloadBGATask.driveToBGAUnloadInit(self, dt)
    if self.action == self.ACTION_DRIVETOUNLOAD_INIT and self.targetTrailer ~= nil and self.shovelTarget == self.SHOVELSTATE_BEFORE_UNLOAD
        and AutoDrive.getDistanceBetween(self.vehicle, self.targetTrailer) > ADLoaderJob.RAISE_DIST then
        self.shovelTarget = self.SHOVELSTATE_TRANSPORT
    end
    return r
-- [FP-FIN Chargeur-sortie 1.4.2.7]
end

-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
ADLoaderJob.RAISE_DIST = 12 -- m de la benne : fourche levée pour vider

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
        return UnloadBGATask.reverseFromBGALoad(self, dt)
    end
    self.shovelTarget = self.SHOVELSTATE_LOW
    local close = self:getTargetForShovelOffset(AutoDrive.getVehicleLeadingEdge(self.vehicle) + 10)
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
    if d < 5 then
        why = "point de sortie atteint"
-- [FP-DEBUT Chargeur-sortie 1.4.2.7] condition fpRevBacking ajoutée
    elseif self.fpRevBacking and d > self.fpRevMin + 2 then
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
            self.shovelTargetHeight = ADLoaderJob.FLAT_HEIGHT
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

function LoaderTask:fpLineApproach(dt, node)
    local v = self.vehicle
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
    local now = g_time or 0
    if self.fpLineLog == nil or now - self.fpLineLog >= ADLoaderJob.TRACE_TIME then
        self.fpLineLog = now
        log("%s : ligne silo : chargeur %.1f m de l'entree (cote %.2f m), fourche %.1f m (cote %.2f m), cap %.0f deg, phase %s",
            nameOf(v), s, lat, sTip, latTip, head, self.fpLinePhase or "approche")
    end

    -- 1. recul tout droit (entrée atteinte de travers, ou départ dans le silo) jusqu'au point d'approche
    if self.fpLinePhase == "recul" then
        if s <= -ADLoaderJob.LINE_APPROACH then
            log("%s : ligne silo : recul fini, nouvelle approche", nameOf(v))
            self.fpLinePhase = nil
        else
            self.shovelTarget = self.SHOVELSTATE_LOW
            local bx, bz = px - hx * 10, pz - hz * 10
            local lx, lz = AutoDrive.getDriveDirection(v, bx, py, bz, node)
            self:driveInDirection(dt, 30, 0.6, 0.2, 20, true, false, -lx, -lz, ADLoaderJob.REVERSE_SPEED, 1)
            return
        end
    end

    local aligned = math.abs(latTip) <= ADLoaderJob.LINE_TOL and math.abs(head) <= ADLoaderJob.LINE_HEAD
    -- 2. au bout de la ligne : alignée -> fourche en chargement puis chargement ; sinon recul
    if sTip >= -ADLoaderJob.LINE_END or self.fpLinePhase == "pose" then
        if aligned or self.fpLinePhase == "pose" then
            if self.fpLinePhase ~= "pose" then
                log("%s : ligne silo : aligne (cote %.2f m, cap %.0f deg), pose la fourche", nameOf(v), latTip, head)
                self.fpLinePhase = "pose"
            end
            self.shovelTarget = self.SHOVELSTATE_LOADING
            if self.shovelState ~= self.shovelTarget then
                v.ad.specialDrivingModule:stopVehicle()
                v.ad.specialDrivingModule:update(dt)
                return
            end
            log("%s : ligne silo : fourche posee (h %.2f m), chargement", nameOf(v), self:getShovelHeight())
            self.fpLinePhase = nil
            self.fpStuckSince = nil
            self.action = self.ACTION_LOAD
            return
        end
        log("%s : ligne silo : entree de travers (cote %.2f m, cap %.0f deg), recule", nameOf(v), latTip, head)
        self.fpLinePhase = "recul"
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

    -- 4. pure pursuit sur la ligne
    local along
-- [FP-DEBUT Chargeur-visee-longue2 1.4.5.8]
    -- zone du point d'approche gardée à 5 m (comme avant la visée à 10 m) : entre 15 et 10 m de l'entrée avec plus de
    -- 2 m d'écart, il ne vise plus le point d'approche derrière lui
    if math.abs(lat) > 2 and s < -ADLoaderJob.LINE_APPROACH + ADLoaderJob.LINE_APPROACH_ZONE then
-- [FP-FIN Chargeur-visee-longue2 1.4.5.8]
        along = -ADLoaderJob.LINE_APPROACH
    else
        along = math.max(s, -ADLoaderJob.LINE_APPROACH) + ADLoaderJob.LINE_LOOK
    end
    self.targetPoint = { x = e.x + dx * along, z = e.z + dz * along }
    self.driveStrategy = self.DRIVESTRATEGY_FORWARDS
    local speed = ADLoaderJob.LINE_SPEED
    if sTip > -10 then
        speed = 4
    end
    local lx, lz = AutoDrive.getDriveDirection(v, self.targetPoint.x, py, self.targetPoint.z, node)
    self:driveInDirection(dt, 30, 0.6, 0.2, 20, true, true, lx, lz, speed, 1)
end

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
