-- ============================================================================================================
-- FarmPilot : ExitFieldTaskBack.lua
-- Sortie du champ d'une benne, culture sur Strict : recul court avant de partir.
--
-- D'où ça vient (27/12, 1.8.5.0, champs 26-27) : benne pleine, le nez trop près de la culture pour tourner : aucun trajet en
-- avant, elle restait sur place.
--
-- Règle : PathFinderModuleTrackExit.lua trouve un trajet seulement après un recul de N m (place derrière contrôlée : culture,
-- bord du champ, route, obstacles) ; la benne recule d'autant, sa remorque dans son axe ou de côté, puis la sortie est
-- recalculée de sa vraie place. Dans le champ d'abord ; sinon BACK_GRASS m d'herbe au plus, contrôlés aussi en roulant.
-- Juste avant de reculer, l'ensemble regarde de nouveau autour de lui (FPScanSense) : un engin arrivé derrière, pas de recul ;
-- pas de lecture, pas de recul dans l'herbe (dans le champ, les capteurs d'angles arrêtent).
-- TIMES reculs au plus avant de rouler ; arrêtée par un obstacle ou la culture derrière : calcul en avant seulement pendant
-- AGAIN ms, l'engin derrière peut repartir. Jamais de recul dans la vigne.
--
-- Branché par : ExitFieldTaskNearest.lua (handleNoExitRoute, road.noBack), ExitFieldTask:update, :handleNoExitRoute, :onExitRouteSet. Après
-- ExitFieldTaskNearest.lua. Lignes [AD-Exit].
-- ============================================================================================================
ADExitBack = {}
local B = ADExitBack
B.SPEED = 5        -- km/h
B.TIMES = 3        -- reculs au plus avant de rouler
B.BLOCKED = 3000   -- ms arrêtée par un obstacle derrière
B.TIME = 60000     -- ms au plus
B.LEAST = 1        -- m : moins, le recul n'a rien donné
B.AGAIN = 20000    -- ms avant de reculer de nouveau, après un recul qui n'a rien donné
B.LOOK = 8000      -- ms au plus pour regarder derrière avant de partir (une cour chargée se lit en 3 à 5 s)

ExitFieldTask.STATE_BACK_FIRST = 10

-- vrai : le calcul cherche en avant seulement
function B.off(task)
    local vehicle = task.vehicle
    local trailers = vehicle.ad.trailerModule
    local harvester = vehicle.ad.lastHarvester
    local now = g_time or 0
    return task.fpNoBack ~= nil and now >= task.fpNoBack and now - task.fpNoBack < B.AGAIN or (task.fpBackCount or 0) >= B.TIMES or trailers == nil or not trailers:canBeHandledInReverse()
        or harvester ~= nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.isStraddle ~= nil and ADFieldWorkMode.isStraddle(harvester) == true
end

-- trajet trouvé après un recul (back : m, side = côté, out = m d'herbe derrière) : elle recule
function B.start(task, back)
    local vehicle = task.vehicle
    local last, x, y, z, dx, dz = CatchCombinePipeTask.getClearBackRear({vehicle = vehicle, getTrainUnits = CatchCombinePipeTask.getTrainUnits})
    task.fpBackCount = (task.fpBackCount or 0) + 1
    local side = math.atan2(dx, dz) + back.side
    local box = nil
    for _, p in ipairs(FPClearSense ~= nil and (FPClearSense.read(vehicle) or {}).parts or {}) do
        box = p.kind == "remorque" and p.box or box
    end
    task.fpBack = {last = last, x = x, z = z, want = back.m, out = back.out, box = box, ms = 0, blocked = 0, look = back.track ~= nil and FPScanSense ~= nil and 0 or nil, track = back.track, upTo = back.upTo,
        target = {x = x - math.sin(side) * 100, y = y, z = z - math.cos(side) * 100}}
    task.fpRootPlanStart, task.fpRootCandKey = nil, nil -- le temps de calcul repart de la nouvelle place (RootHarvester.lua)
    task.state = ExitFieldTask.STATE_BACK_FIRST
    print(string.format("[AD-Exit] %s: pas la place de tourner devant, je recule de %.1f m (%.0f degres de cote, %.1f m d'herbe au plus) puis je recalcule la sortie (recul %d/%d)",
        tostring(vehicle:getName()), back.m, math.deg(back.side), back.out, task.fpBackCount, B.TIMES))
end

-- dernier regard derrière avant de reculer ; rend vrai tant que la lecture n'est pas finie, puis ce qui gêne
local function lookBehind(vehicle, b, dt)
    local scan = FPScanSense.ask(vehicle)
    b.look = b.look + dt
    if scan == nil and b.look < B.LOOK then
        return true
    end
    b.look = nil
    if not scan then
        return false, b.out > 0 and "pas de lecture derriere" or nil
    end
    local track = {} -- une liste neuve pour chaque lecture
    for i = 1, b.upTo do
        track[i] = b.track[i]
    end
    local at, name = scan:poses(track, 1, b.upTo, ADTrackExit.BACK_CLEAR)
    if at ~= nil then
        return false, "obstacle derriere : " .. tostring(name)
    end
    return false
end

local function run(task, dt)
    local vehicle, b = task.vehicle, task.fpBack
    local sdm = vehicle.ad.specialDrivingModule
    local seen = nil
    if b.look ~= nil then
        local wait
        wait, seen = lookBehind(vehicle, b, dt)
        if wait then
            sdm:stopVehicle()
            sdm:update(dt)
            return
        end
    end
    local x, _, z = getWorldTranslation(b.last.components[1].node)
    local moved = MathUtil.vector2Length(x - b.x, z - b.z)
    b.ms = b.ms + dt
    b.blocked = vehicle.ad.collisionDetectionModule:checkReverseCollision() and b.blocked + dt or 0
    local why = seen or b.blocked > B.BLOCKED and "obstacle derriere" or ADStrictCrop.stopped(vehicle, -1) and "culture derriere"
        or b.box ~= nil and ADTrackExit.rearNow(b.last, b.box) > b.out and "bord du champ derriere" or b.ms > B.TIME and "temps depasse" or nil
    if moved < b.want and why == nil then
        sdm.motorShouldNotBeStopped = false
        sdm.reverseTarget = b.target
        sdm:driveReverse(dt, B.SPEED, 1, true)
        return
    end
    sdm:stopVehicle()
    sdm:update(dt)
    if (vehicle.lastSpeedReal or 0) > 0.0002 and b.ms < B.TIME + 5000 then
        return
    end
    print(string.format("[AD-Exit] %s: recule de %.1f m sur %.0f%s, sortie recalculee d'ici", tostring(vehicle:getName()), moved, b.want, why ~= nil and " (" .. why .. ")" or ""))
    task.fpNoBack = moved < B.LEAST and (g_time or 0) or nil
    task.fpBack, task.candidates = nil, nil
    vehicle.ad.fpNearestExit = nil
    task.state = ExitFieldTask.STATE_DELAY_PATHPLANNING
end

local baseUpdate = ExitFieldTask.update
function ExitFieldTask:update(dt)
    if self.state == ExitFieldTask.STATE_BACK_FIRST and self.fpBack ~= nil then
        self:publishFieldExit()
        run(self, dt)
        return
    end
    return baseUpdate(self, dt)
end

-- obstacle qui empêche de reculer, pour la fenêtre (UnloaderStateTexts.lua)
local baseNoRoute = ExitFieldTask.handleNoExitRoute
function ExitFieldTask:handleNoExitRoute(...)
    local road = self.fpRoad
    if road ~= nil and road.list == self.candidates and not self.fpGridNow then
        self.fpBackHit = road.back == nil and (road.backHit or not road.entrance and self.fpBackHit) or nil
    end
    return baseNoRoute(self, ...)
end

local baseRouteSet = ExitFieldTask.onExitRouteSet
function ExitFieldTask:onExitRouteSet(...)
    self.fpBackCount, self.fpNoBack, self.fpBackHit = nil, nil, nil
    return baseRouteSet(self, ...)
end
