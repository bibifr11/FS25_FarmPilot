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

function LoaderTask:logStep()
    if self.fpLogState ~= self.state or self.fpLogAction ~= self.action then
        self.fpLogState, self.fpLogAction = self.state, self.action
        log("%s : etape etat %s action %s, godet %d %% (%s), benne %s", nameOf(self.vehicle), tostring(self.state), tostring(self.action),
            math.floor((self.shovelFillLevel or 0) * 100 + 0.5), ADLoaderJob.litersText(self.shovelFilledCapacity or 0), tostring(self.targetTrailer ~= nil))
    end
end
-- [FP-FIN Chargeur-fourche2 1.4.2.3]

local STRAT = { [0] = "AR-gauche", [1] = "AR-droite", [2] = "AV-gauche", [3] = "AV-droite", [4] = "AV", [5] = "AR" }
local SHOVEL = { [0] = "?", [1] = "bas", [2] = "charge", [3] = "route", [4] = "avant-vidage", [5] = "vidage" }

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
if AutoDrive ~= nil and AutoDrive.SMOOTH_SKIP_TASKS ~= nil then
    AutoDrive.SMOOTH_SKIP_TASKS.LoaderTask = true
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
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.LoaderTask = fpp -- [morceau]
fpp.log, fpp.nameOf, fpp.rootOf, fpp.stopped = log, nameOf, rootOf, stopped -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskTrailer.lua", g_currentModDirectory)) -- recherche de la remorque -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskShovel.lua", g_currentModDirectory)) -- godet, grappin et axes -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskRows.lua", g_currentModDirectory)) -- rangée à charger, quantité et fin du travail -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskGear.lua", g_currentModDirectory)) -- sens de marche et direction -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskSilo.lua", g_currentModDirectory)) -- approche du silo en ligne -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskWalls.lua", g_currentModDirectory)) -- mesure des murs et du couloir -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskReverse.lua", g_currentModDirectory)) -- recul depuis le silo -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskPredict.lua", g_currentModDirectory)) -- prévision de trajectoire et rayon -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskTrailerTurn.lua", g_currentModDirectory)) -- demi-tour vers la remorque -- [morceau]
source(Utils.getFilename("scripts/Tasks/LoaderTaskSpace.lua", g_currentModDirectory)) -- place derrière et de côté -- [morceau]
