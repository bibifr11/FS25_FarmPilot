-- [FP-DEBUT benne-degagement-capteur]
-- ============================================================================================================
-- FarmPilot : CatchCombinePipeTaskSenseClear.lua
-- Benne sans trajet : dégagement au capteur (FPClearSense, distances au bord réel de l'ensemble).
-- - Deux échecs de trajet au même endroit : essais de braquage (gauche à fond, mi-gauche, droit, mi-droite, droite à
--   fond), en avant et en recul. Pour chacun, distance roulable avant contact (attelage compris) ; en Strict, aussi
--   la distance avant la culture (jamais une roue dans la culture). Le braquage qui dégage le plus est pris.
-- - Un pas roulé (5 m au plus, arrêt à SENSE_MARGIN du contact), puis nouveau calcul de trajet. On recommence
--   jusqu'à trouver un trajet, SENSE_MAX_LEGS pas au plus. Plus de place : arrêt et attente (STATE_NO_WAY_WAIT).
-- - Sans FPClearSense : le recul droit habituel (CatchCombinePipeTaskClear.lua) reste.
-- Chargé après CatchCombinePipeTaskClear.lua et Sensors/ClearSense.lua (FPClearSense, fil Capteurs) (register.lua).
-- ============================================================================================================
CatchCombinePipeTask.STATE_SENSE_CLEAR = {}
CatchCombinePipeTask.SENSE_STEERS = {0, -0.5, 0.5, -1, 1} -- part du braquage maximal (ordre = préférence à égalité)
CatchCombinePipeTask.SENSE_LEG_MAX = 5          -- m par pas
CatchCombinePipeTask.SENSE_MIN = 0.5            -- m : en dessous, ce braquage ne dégage rien
CatchCombinePipeTask.SENSE_MARGIN = 0.3         -- m gardés avant le contact ou la culture
CatchCombinePipeTask.SENSE_MAX_LEGS = 10
CatchCombinePipeTask.SENSE_SPEED = 4            -- km/h
CatchCombinePipeTask.SENSE_CHECK = 250          -- ms entre deux mesures en roulant
CatchCombinePipeTask.SENSE_STUCK_TIME = 3000    -- ms sans bouger : pas fini
CatchCombinePipeTask.SENSE_LEG_TIMEOUT = 20000  -- ms
CatchCombinePipeTask.SENSE_AIM = 4              -- m : point visé sur l'arc du braquage (en avant)
CatchCombinePipeTask.SENSE_LIMIT = 30           -- deg : braquage maximal donné à AutoDrive.driveInDirection

local function senseName(task)
    return tostring(task.vehicle:getName())
end

local function senseAvailable()
    return FPClearSense ~= nil and FPClearSense.roll ~= nil
end

-- distance qu'on peut rouler avec ce braquage (deg) dans ce sens (1 avant, -1 recul), culture comprise en Strict
function CatchCombinePipeTask:senseReach(steer, dir, max)
    local ok, free, crop, obstacle, _, maxDeg = pcall(FPClearSense.roll, self.vehicle, steer, dir, max + CatchCombinePipeTask.SENSE_MARGIN)
    if ok and maxDeg ~= nil and maxDeg > 0 then
        self.senseMaxDeg = maxDeg
    end
    if not ok or free == nil then
        return 0, "mesure impossible"
    end
    local d = free - CatchCombinePipeTask.SENSE_MARGIN
    local why = obstacle ~= nil and tostring(obstacle) or nil
    local pf = self.vehicle.ad.pathFinderModule
    if pf ~= nil and pf.strictFruit and crop ~= nil and crop - CatchCombinePipeTask.SENSE_MARGIN < d then
        d = crop - CatchCombinePipeTask.SENSE_MARGIN
        why = "culture"
    end
    -- Strict limité au champ : jamais un coin de l'ensemble hors du champ
    if pf ~= nil and pf.strictField and d > 0 then
        local edge = self:senseFieldReach(steer, dir, d)
        if edge < d then
            d, why = edge, "bord du champ"
        end
    end
    return math.max(0, math.min(d, max)), why
end

-- distance roulable sur l'arc avant qu'un coin de l'ensemble sorte du champ (pas de SENSE_FIELD_STEP m) :
-- FPClearSense.arcPoses rend la pose simulée de chaque élément (tracteur, remorques à leur angle réel) ; les 4 coins
-- de chaque boîte sont testés à leur propre pose. Sans arcPoses : aucune distance (Strict champ = on ne bouge pas).
CatchCombinePipeTask.SENSE_FIELD_STEP = 0.25
function CatchCombinePipeTask:senseFieldReach(steer, dir, max)
    if FPClearSense.arcPoses == nil then
        return 0
    end
    local v = self.vehicle
    local s = CatchCombinePipeTask.SENSE_FIELD_STEP
    while s <= max + 0.001 do
        local ok, poses = pcall(FPClearSense.arcPoses, v, steer, dir, s)
        if not ok or type(poses) ~= "table" or #poses == 0 then
            return math.max(0, s - CatchCombinePipeTask.SENSE_FIELD_STEP)
        end
        for _, p in ipairs(poses) do
            local dx, dz = math.sin(p.heading), math.cos(p.heading)
            local off = p.offX or 0
            for _, c in ipairs({{p.front, off + p.halfW}, {p.front, off - p.halfW}, {-p.back, off + p.halfW}, {-p.back, off - p.halfW}}) do
                local cx, cz = p.x + dx * c[1] + dz * c[2], p.z + dz * c[1] - dx * c[2]
                if not AutoDrive.checkIsOnField(cx, 0, cz) then
                    return math.max(0, s - CatchCombinePipeTask.SENSE_FIELD_STEP)
                end
            end
        end
        s = s + CatchCombinePipeTask.SENSE_FIELD_STEP
    end
    return max
end

function CatchCombinePipeTask:getSenseClear()
    local sc = self.vehicle.ad.senseClear
    if sc ~= nil and (g_time or 0) - sc.t > CatchCombinePipeTask.CLEAR_BACK_MEMORY then
        self.vehicle.ad.senseClear = nil
        return nil
    end
    return sc
end

-- point visé sur l'arc du braquage, depuis la position actuelle
function CatchCombinePipeTask:senseAim(steer, dir)
    if FPClearSense.arcPoint ~= nil then
        local ok, x, z = pcall(FPClearSense.arcPoint, self.vehicle, steer, dir, CatchCombinePipeTask.SENSE_AIM)
        if ok and x ~= nil then
            local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
            return {x = x, y = y, z = z}
        end
    end
    -- arc du braquage (+ = gauche), empattement pris à la moitié de la longueur du tracteur
    local s = CatchCombinePipeTask.SENSE_AIM
    local wheelBase = math.max(2, (self.vehicle.size ~= nil and self.vehicle.size.length or 5) * 0.5)
    local k = math.tan(math.rad(steer)) / wheelBase
    local fwd, lat = s, 0
    if math.abs(k) > 1e-4 then
        fwd, lat = math.sin(s * k) / k, (1 - math.cos(s * k)) / k
    end
    local x, y, z = localToWorld(self.vehicle.components[1].node, lat, 0, fwd * dir)
    return {x = x, y = y, z = z}
end

-- vrai : un pas démarre ; faux : plus de place (attente) ; nil : pas de capteur (recul droit habituel)
function CatchCombinePipeTask:trySenseClear(noRoute)
    if not senseAvailable() then
        return nil
    end
    if noRoute == nil or noRoute.count < CatchCombinePipeTask.CLEAR_BACK_FAILS then
        return false
    end
    local sc = self:getSenseClear()
    if sc == nil then
        sc = {legs = 0, total = 0, t = g_time or 0, over = false}
        self.vehicle.ad.senseClear = sc
    end
    if sc.over then
        return false
    end
    self:senseReach(0, 1, CatchCombinePipeTask.SENSE_LEG_MAX) -- lit le braquage maximal des roues (maxDeg)
    local maxSteer = self.senseMaxDeg or 30
    local best, parts = nil, {}
    -- remorque articulée (dolly) : pas de recul, comme le recul droit (getClearBackBlock)
    local dirs = {1, -1}
    if ADTrafficYieldModule ~= nil and ADTrafficYieldModule.cannotReverse ~= nil then
        local okR, articulated = pcall(ADTrafficYieldModule.cannotReverse, self.vehicle)
        if okR and articulated then
            dirs = {1}
            parts[#parts + 1] = "recul interdit (remorque articulee)"
        end
    end
    for _, dir in ipairs(dirs) do
        for _, f in ipairs(CatchCombinePipeTask.SENSE_STEERS) do
            -- jamais défaire le pas précédent (aller-retour sur place)
            if not (sc.last ~= nil and sc.last.dir == -dir and sc.last.f == f) then
                local d, why = self:senseReach(f * maxSteer, dir, CatchCombinePipeTask.SENSE_LEG_MAX)
                parts[#parts + 1] = string.format("%s %+.0f deg %.2f m%s", dir > 0 and "AV" or "AR", f * maxSteer, d, why ~= nil and (" (" .. why .. ")") or "")
                if best == nil or d > best.d + 0.05 then
                    best = {dir = dir, f = f, steer = f * maxSteer, d = d}
                end
            end
        end
    end
    print(string.format("[AD-Fin] %s: degagement au capteur, pas %d : %s", senseName(self), sc.legs + 1, table.concat(parts, " ; ")))
    if best == nil or best.d < CatchCombinePipeTask.SENSE_MIN then
        sc.over = true
        local why = string.format("aucun braquage ne degage %.1f m", CatchCombinePipeTask.SENSE_MIN)
        self.vehicle.ad.clearBack = {total = sc.total, t = g_time or 0, over = true, why = "degagement au capteur : " .. why}
        print(string.format("[AD-Fin] %s: degagement au capteur fini (%d pas, %.1f m) : %s", senseName(self), sc.legs, sc.total, why))
        return false
    end
    print(string.format("[AD-Fin] %s: degagement au capteur : %s braquage %+.0f deg sur %.2f m", senseName(self),
        best.dir > 0 and "en avant" or "en recul", best.steer, best.d))
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    self.senseLeg = {dir = best.dir, f = best.f, steer = best.steer, dist = best.d, sx = x, sz = z, lx = x, lz = z, time = 0, stuck = 0, check = 0}
    sc.t = g_time or 0
    if self.state == CatchCombinePipeTask.STATE_PATHPLANNING or self.preplanning then
        self.vehicle.ad.pathFinderModule:reset()
        self.preplanning = false
    end
    self.state = CatchCombinePipeTask.STATE_SENSE_CLEAR
    return true
end

-- recul d'un pas. Tout droit : point visé loin derrière, dans l'axe du dernier élément (comme le recul droit,
-- CatchCombinePipeTaskClear.lua). Un point à SENSE_AIM m du tracteur est devant l'essieu de la remorque : la conduite
-- guidée (reverseToTargetLocation) le croit atteint et ne roule pas (journaux des 22 et 23/12 : « 0.00 m gagnes »).
-- Roues braquées : braquage tenu fixe, celui que le capteur a mesuré
function CatchCombinePipeTask:senseDriveBack(dt, leg, speed)
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule
    leg.rear = v.ad.collisionDetectionModule ~= nil and v.ad.collisionDetectionModule:checkReverseCollision() == true
    if leg.f == 0 or AutoDrive.isReverseDriving(v) then
        if leg.target == nil then
            local _, lx, ly, lz, dx, dz = self:getClearBackRear()
            leg.target = {x = lx - dx * 100, y = ly, z = lz - dz * 100}
        end
        sdm.reverseTarget = leg.target
        sdm:driveReverse(dt, speed, 1, v.ad.trailerModule:canBeHandledInReverse())
        return
    end
    sdm.isReversing = true
    if leg.rear then
        sdm:stopAndHoldVehicle(dt)
        return
    end
    sdm:releaseVehicle()
    if v.startMotor ~= nil and not v:getIsMotorStarted() and v:getCanMotorRun() and not sdm:shouldStopMotor() then
        v:startMotor()
    end
    v.ad.trailerModule:handleTrailerReversing(true)
    -- en recul le jeu braque à gauche pour lx négatif (AIVehicleUtil.driveInDirection)
    local angle = math.rad(math.min(1, math.abs(leg.f)) * CatchCombinePipeTask.SENSE_LIMIT)
    local lx = leg.f > 0 and -math.sin(angle) or math.sin(angle)
    local smooth = AutoDrive.smootherDriving
    AutoDrive.smootherDriving = false
    AutoDrive.driveInDirection(v, dt, CatchCombinePipeTask.SENSE_LIMIT, 1, 0.2, 20, true, false, lx, math.cos(angle), speed, 1)
    AutoDrive.smootherDriving = smooth
end

function CatchCombinePipeTask:updateSenseClear(dt)
    local leg = self.senseLeg
    local sc = self:getSenseClear() or {legs = 0, total = 0, t = g_time or 0, over = false}
    local sdm = self.vehicle.ad.specialDrivingModule
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    local moved = MathUtil.vector2Length(x - leg.sx, z - leg.sz)
    leg.time = leg.time + dt
    if MathUtil.vector2Length(x - leg.lx, z - leg.lz) > 0.1 then
        leg.lx, leg.lz, leg.stuck = x, z, 0
    else
        leg.stuck = leg.stuck + dt
    end
    local reason = nil
    if moved >= leg.dist - 0.02 then
        reason = string.format("%.2f m faits", moved)
    elseif leg.stuck > CatchCombinePipeTask.SENSE_STUCK_TIME then
        reason = leg.rear and "ne bouge plus (capteur arriere occupe)" or "ne bouge plus"
    elseif leg.time > CatchCombinePipeTask.SENSE_LEG_TIMEOUT then
        reason = "pas trop long"
    else
        leg.check = leg.check + dt
        if leg.check >= CatchCombinePipeTask.SENSE_CHECK then
            leg.check = 0
            local d, why = self:senseReach(leg.steer, leg.dir, leg.dist - moved)
            if d <= 0.02 then
                reason = string.format("contact a %.2f m (%s)", CatchCombinePipeTask.SENSE_MARGIN, tostring(why))
            end
        end
    end
    if reason == nil then
        local speed = CatchCombinePipeTask.SENSE_SPEED
        if leg.dir > 0 then
            sdm:driveToPoint(dt, self:senseAim(leg.steer, leg.dir), speed, false, 0.5, speed)
        else
            self:senseDriveBack(dt, leg, speed)
        end
        return
    end
    sdm:stopVehicle()
    sdm:update(dt)
    sc.legs = sc.legs + 1
    sc.total = sc.total + moved
    sc.t = g_time or 0
    sc.last = {dir = leg.dir, f = leg.f}
    print(string.format("[AD-Fin] %s: degagement au capteur, pas %d : %s %+.0f deg, %.2f m gagnes (%.1f m en tout) : %s, nouveau calcul",
        senseName(self), sc.legs, leg.dir > 0 and "avant" or "recul", leg.steer, moved, sc.total, reason))
    if sc.legs >= CatchCombinePipeTask.SENSE_MAX_LEGS then
        sc.over = true
        self.vehicle.ad.clearBack = {total = sc.total, t = g_time or 0, over = true, why = string.format("degagement au capteur : %d pas faits", sc.legs)}
    end
    self.senseLeg = nil
    self.retryDelay = CatchCombinePipeTask.RETRY_DELAY_MIN
    self.lastFailure = nil
    self.waitForCheckTimer.elapsedTime = 4000
    self.state = CatchCombinePipeTask.STATE_DELAY_PATHPLANNING
end

-- branchements
local baseUpdateNoRouteStates = CatchCombinePipeTask.updateNoRouteStates
function CatchCombinePipeTask:updateNoRouteStates(dt)
    if self.state == CatchCombinePipeTask.STATE_SENSE_CLEAR then
        self:updateSenseClear(dt)
        return true
    end
    return baseUpdateNoRouteStates(self, dt)
end

-- au lieu du recul droit quand le capteur de dégagement existe
local baseTryClearBack = CatchCombinePipeTask.tryClearBack
function CatchCombinePipeTask:tryClearBack(noRoute)
    local r = self:trySenseClear(noRoute)
    if r ~= nil then
        return r
    end
    return baseTryClearBack(self, noRoute)
end

-- trajet trouvé : le dégagement est oublié
local baseOnRouteFound = CatchCombinePipeTask.onRouteFound
function CatchCombinePipeTask:onRouteFound()
    if self.vehicle.ad.senseClear ~= nil then
        print(string.format("[AD-Fin] %s: trajet trouve apres le degagement au capteur (%d pas, %.1f m)", senseName(self),
            self.vehicle.ad.senseClear.legs, self.vehicle.ad.senseClear.total))
        self.vehicle.ad.senseClear = nil
    end
    return baseOnRouteFound(self)
end
-- [FP-FIN benne-degagement-capteur]
