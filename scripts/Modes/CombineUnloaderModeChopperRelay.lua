-- ============================================================================================================
-- FarmPilot : CombineUnloaderModeChopperRelay.lua
-- Bennes d'ENSILEUSE conduite par notre plan : place derrière au premier tour, relève par la benne suivante.
-- Table globale ADFpChopperRelay. Logique à part de la moissonneuse (aucun effet sur elle). 18/11/2026
--
-- Ce qui existe déjà et qu'on garde (file AutoDrive, HarvestManager.lua, CombineUnloaderModeQueue.lua) :
-- - la benne attitrée roule à côté de l'ensileuse et ne la quitte que PLEINE (FollowCombineTask : filled =
--   plus de place libre) ;
-- - une 2e benne est appelée quand la 1re atteint le seuil « préappel » (réglages callSecondUnloader et
--   preCallLevel) : elle se range derrière la 1re (suiveuse) et prend sa place quand la 1re part (promotion).
--
-- Règles ajoutées (seulement quand notre plan conduit l'ensileuse, ADFpChopperSignals.taskOf) :
-- - premier tour (côté prévu « derrière » dans le plan, FieldPlanUnloadSide.lua) : la benne roule DERRIÈRE
--   l'ensileuse (la goulotte donne sur le bord du champ), en suivi comme en approche ; demi-tour de bout de rang des
--   bennes : leur logique d'avant ;
-- - premier tour : benne remplie au MAXIMUM avant d'être relevée (rien ne change à la règle « pleine ») ;
-- - après le premier tour : la 2e benne est appelée dès CALL_LEVEL (même si l'appel d'une 2e benne est coupé dans
--   les réglages), et la 1re part dès RELAY_LEVEL SI la suiveuse est déjà là (à moins de RELAY_NEAR m de
--   l'ensileuse) ; sinon elle reste jusqu'au plein, comme avant ;
-- - relève : l'ensileuse est prévenue (FieldWorkTaskChopper.startRelay) et ne ralentit ni ne s'arrête tant que la
--   benne promue arrive (au plus RELAY_GRACE ms, benne à moins de RELAY_NEAR m) ;
-- - journal [FP-Plan] (FieldWorkTask.log, traces privées) : place derrière prise / quittée, appel, relève.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur CombineUnloaderMode:isChopperRearHeld et
-- :isRearChaseHeld (CombineUnloaderModeChopperChase.lua), FollowCombineTask:updateStates et AutoDrive.getSetting
-- (deux noms seulement : callSecondUnloader, preCallLevel, pour notre ensileuse). Chargé par register.lua après
-- CombineUnloaderModeChopperFpPlan.lua.
-- ============================================================================================================

ADFpChopperRelay = {}
local R = ADFpChopperRelay

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
R.RELAY_LEVEL = 0.90  -- part de la benne : relève après le premier tour
R.CALL_LEVEL = 0.80   -- part de la benne : appel de la suivante après le premier tour
R.RELAY_NEAR = 40     -- m : suiveuse « déjà là » (de l'ensileuse) ; benne promue attendue à moins de ça
R.RELAY_GRACE = 20000 -- ms : l'ensileuse continue sans benne sous la goulotte pendant la relève, au plus
R.CHECK = 500         -- ms entre deux lectures du remplissage d'une benne
-- (21/11, 1.1.8.9) appel en avance : la suivante est appelée assez tôt pour arriver avant le plein
R.TRAVEL_SPEED = 5    -- m/s moyens d'une benne qui rejoint l'ensileuse
R.TRAVEL_DETOUR = 1.5 -- trajet réel / distance à vol d'oiseau
R.TRAVEL_MARGIN = 20000 -- ms de marge (placement)
R.CALL_MIN = 0.30     -- part de la benne : appel jamais avant

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function nameOf(v)
    if v ~= nil and v.getName ~= nil then
        local ok, n = pcall(v.getName, v)
        if ok then
            return tostring(n)
        end
    end
    return "?"
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils : la tâche de notre plan, le premier tour
-- ------------------------------------------------------------------------------------------------------------
function R.taskOf(combine)
    if combine == nil or ADFpChopperSignals == nil or ADFpChopperSignals.taskOf == nil then
        return nil
    end
    return ADFpChopperSignals.taskOf(combine)
end

-- premier tour (benne prévue derrière) au point en cours de la tâche
function R.firstTour(task)
    if task == nil or FPPlanUnloadSide == nil then
        return false
    end
    return FPPlanUnloadSide.firstTour(task.wps, task.idx)
end

-- benne prévue derrière maintenant
function R.rearPlanned(task)
    if task == nil or FPPlanUnloadSide == nil then
        return false
    end
    local s = FPPlanUnloadSide.sideAt(task.wps, task.idx)
    return s == nil or s == FPPlanUnloadSide.REAR
end

local function distance(a, b)
    if a == nil or b == nil or AutoDrive == nil or AutoDrive.getDistanceBetween == nil then
        return math.huge
    end
    local ok, d = pcall(AutoDrive.getDistanceBetween, a, b)
    return ok and tonumber(d) or math.huge
end

-- part remplie des remorques d'une benne (0..1), nil si illisible
function R.fillOf(trailers)
    if trailers == nil or #trailers == 0 or AutoDrive == nil or AutoDrive.getAllFillLevels == nil then
        return nil
    end
    local ok, level, _, _, free = pcall(AutoDrive.getAllFillLevels, trailers)
    if not ok or level == nil or free == nil then
        return nil
    end
    local cap = level + free
    if cap <= 0 then
        return nil
    end
    return level / cap
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale : la benne attitrée part-elle pour la relève ? (appelée par le suivi, toutes les CHECK ms)
-- ------------------------------------------------------------------------------------------------------------
-- unloader = benne qui suit, mode = son CombineUnloaderMode, combine = ensileuse, trailers = ses remorques
-- renvoie true si elle doit partir maintenant (relève), false sinon
function R.shouldHandOver(unloader, mode, combine, trailers, now)
    local task = R.taskOf(combine)
    if task == nil or R.firstTour(task) then
        return false
    end
    local fill = R.fillOf(trailers)
    if fill == nil or fill < R.RELAY_LEVEL then
        return false
    end
    local follower = mode ~= nil and mode.getFollowingUnloader ~= nil and mode:getFollowingUnloader() or nil
    local d = distance(follower, combine)
    if follower == nil or d > R.RELAY_NEAR then
        if unloader.ad ~= nil and not unloader.ad.fpRelayWaitLogged then
            unloader.ad.fpRelayWaitLogged = true
            log("ensileuse %s : benne %s à %d %%, suivante %s : elle reste jusqu'au plein", nameOf(combine), nameOf(unloader),
                math.floor(fill * 100 + 0.5), follower == nil and "pas encore appelée" or string.format("à %.0f m", d))
        end
        return false
    end
    if unloader.ad ~= nil then
        unloader.ad.fpRelayWaitLogged = nil
    end
    log("ensileuse %s : relève, benne %s part à %d %%, %s (à %.0f m) prend la place", nameOf(combine), nameOf(unloader),
        math.floor(fill * 100 + 0.5), nameOf(follower), d)
    if FieldWorkTaskChopper ~= nil and FieldWorkTaskChopper.startRelay ~= nil then
        FieldWorkTaskChopper.startRelay(task, now, nameOf(follower))
    end
    return true
end

-- benne pleine qui part : si sa suiveuse est déjà là, relève annoncée à l'ensileuse (elle ne s'arrête pas)
function R.announceIfFollower(unloader, mode, combine, now)
    local task = R.taskOf(combine)
    if task == nil then
        return false
    end
    local follower = mode ~= nil and mode.getFollowingUnloader ~= nil and mode:getFollowingUnloader() or nil
    local d = distance(follower, combine)
    if follower == nil or d > R.RELAY_NEAR then
        return false
    end
    log("ensileuse %s : benne %s pleine%s, %s (à %.0f m) prend la place", nameOf(combine), nameOf(unloader),
        R.firstTour(task) and " (premier tour : remplie au maximum)" or "", nameOf(follower), d)
    if FieldWorkTaskChopper ~= nil and FieldWorkTaskChopper.startRelay ~= nil then
        FieldWorkTaskChopper.startRelay(task, now, nameOf(follower))
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
-- place derrière au premier tour
if CombineUnloaderMode ~= nil and CombineUnloaderMode.isChopperRearHeld ~= nil then
    local baseHeld = CombineUnloaderMode.isChopperRearHeld
    -- planningPhase compris : la benne arrive aussi par derrière
    function CombineUnloaderMode:isChopperRearHeld(planningPhase)
        if baseHeld(self, planningPhase) then
            return true
        end
        local task = R.taskOf(self.combine)
        local rear = task ~= nil and R.rearPlanned(task) and not (self.vehicle.ad ~= nil and self.vehicle.ad.endRowTurnActive)
        if self.vehicle.ad ~= nil and rear ~= (self.vehicle.ad.fpRearPlanned == true) and not planningPhase then
            self.vehicle.ad.fpRearPlanned = rear
            log("benne %s : %s l'ensileuse %s (plan : %s)", nameOf(self.vehicle), rear and "derrière" or "retour à côté de",
                nameOf(self.combine), rear and "premier tour, goulotte sur le bord" or "côté récolté")
        end
        return rear
    end
end

if CombineUnloaderMode ~= nil and CombineUnloaderMode.isRearChaseHeld ~= nil then
    local baseRear = CombineUnloaderMode.isRearChaseHeld
    -- place derrière voulue : rester derrière pendant que l'ensileuse avance n'est pas un blocage
    function CombineUnloaderMode:isRearChaseHeld()
        if baseRear(self) then
            return true
        end
        local task = R.taskOf(self.combine)
        return task ~= nil and R.rearPlanned(task)
    end
end

-- relève après le premier tour : la benne part à RELAY_LEVEL quand la suivante est là
if FollowCombineTask ~= nil and FollowCombineTask.updateStates ~= nil then
    local baseStates = FollowCombineTask.updateStates
    function FollowCombineTask:updateStates(dt)
        baseStates(self, dt)
        if self.combine == nil or self.combine.ad == nil or not self.combine.ad.isChopper then
            return
        end
        local now = g_time or 0
        if self.filled then
            -- pleine (premier tour, ou suiveuse pas là à 90 %) : si la suivante est déjà là, l'ensileuse continue aussi
            if not self.fpRelayAnnounced then
                self.fpRelayAnnounced = true
                local mode = self.vehicle.ad ~= nil and self.vehicle.ad.modes ~= nil and AutoDrive ~= nil
                    and self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
                R.announceIfFollower(self.vehicle, mode, self.combine, now)
            end
            return
        end
        if self.fpRelayCheck ~= nil and now - self.fpRelayCheck < R.CHECK then
            return
        end
        self.fpRelayCheck = now
        -- vitesse de remplissage (part par ms), lissée, pour l'appel en avance
        local f = R.fillOf(self.trailers)
        local cad = self.combine.ad
        if f ~= nil then
            if cad.fpFillLast ~= nil and now > cad.fpFillLast.t and f >= cad.fpFillLast.f then
                local rate = (f - cad.fpFillLast.f) / (now - cad.fpFillLast.t)
                cad.fpFillRate = cad.fpFillRate == nil and rate or (cad.fpFillRate * 0.8 + rate * 0.2)
            end
            cad.fpFillLast = { f = f, t = now }
        end
        local mode = self.vehicle.ad ~= nil and self.vehicle.ad.modes ~= nil and AutoDrive ~= nil
            and self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
        if R.shouldHandOver(self.vehicle, mode, self.combine, self.trailers, now) then
            self.filled = true
        end
    end
end

-- part de la benne où appeler la suivante : temps de trajet de la benne libre la plus proche × vitesse de remplissage
function R.callLevel(combine)
    local rate = combine.ad.fpFillRate
    if rate == nil or rate <= 0 or ADHarvestManager == nil or ADHarvestManager.idleUnloaders == nil then
        return 1
    end
    local best = math.huge
    for _, u in pairs(ADHarvestManager.idleUnloaders) do
        best = math.min(best, distance(u, combine))
    end
    if best == math.huge then
        return 1
    end
    local eta = best * R.TRAVEL_DETOUR / R.TRAVEL_SPEED * 1000 + R.TRAVEL_MARGIN
    local level = math.max(R.CALL_MIN, 1 - rate * eta)
    if combine.ad.fpCallLevelLog == nil or math.abs(combine.ad.fpCallLevelLog - level) >= 0.05 then
        combine.ad.fpCallLevelLog = level
        log("ensileuse %s : appel de la suivante à %d %% (benne libre à %.0f m)", nameOf(combine), math.floor(level * 100 + 0.5), best)
    end
    return level
end

-- appel de la suivante dès CALL_LEVEL après le premier tour (lu par ADHarvestManager:update pour cette ensileuse)
if AutoDrive ~= nil and AutoDrive.getSetting ~= nil then
    local baseGet = AutoDrive.getSetting
    function AutoDrive.getSetting(name, vehicle, ...)
        local v = baseGet(name, vehicle, ...)
        if (name == "callSecondUnloader" or name == "preCallLevel") and vehicle ~= nil and type(vehicle) == "table"
            and vehicle.ad ~= nil and vehicle.ad.isChopper then
            local task = R.taskOf(vehicle)
            if task ~= nil and not R.firstTour(task) then
                if name == "callSecondUnloader" then
                    return true
                end
                return math.min(tonumber(v) or 1, R.CALL_LEVEL, R.callLevel(vehicle))
            end
        end
        return v
    end
end

return R
