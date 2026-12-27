-- [morceau] Guard : arrêt avant la culture et rangs à venir. Suite de StrictCropModule.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.StrictCropModule -- [morceau]
local S, vname, length2, isStrict, within, hasCrop = fpp.S, fpp.vname, fpp.length2, fpp.isStrict, fpp.within, fpp.hasCrop -- [morceau]
local toWorld, newTrain, posesOf, asDriven = fpp.toWorld, fpp.newTrain, fpp.posesOf, fpp.asDriven -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Appel : machine arrêtée (obstacle), pas pleine, bras au-dessus de la culture
-- ------------------------------------------------------------------------------------------------------------
local function pipeOverCrop(harvester)
    local task = ADFpHarvestSignals ~= nil and ADFpHarvestSignals.taskOf ~= nil and ADFpHarvestSignals.taskOf(harvester) or nil
    if task == nil or task.io == nil or task.harvest == nil or task.harvest.waiting or FieldWorkTaskPipe == nil or FieldWorkTaskPipe.cropFree == nil then
        return false
    end
    local fill, capacity = AutoDrive.getObjectFillLevels(harvester)
    if capacity == nil or capacity <= 0 or fill / capacity >= S.CALL_FULL then
        return false
    end
    local x, z, hx, hz = task.io:tractorPose()
    return FieldWorkTaskPipe.cropFree(task, x, z, hx, hz) == false
end

function S.holdsCall(manager, harvester)
    if harvester == nil or harvester.ad == nil or ADRootHarvester == nil or not ADRootHarvester.isRoot(harvester)
        or harvester.ad.noMovementTimer == nil or harvester.ad.noMovementTimer.elapsedTime <= 500 then
        return false
    end
    local now, c = g_time or 0, harvester.ad.fpCropHold
    if c ~= nil and now >= c.t and now - c.t < S.CALL_MS then
        return c.v
    end
    local strict, others = false, false
    for _, u in pairs(manager.idleUnloaders or {}) do
        if u.ad.stateModule:getFirstMarker() == harvester.ad.stateModule:getFirstMarker() then
            local mine = isStrict(u)
            strict, others = strict or mine, others or not mine
        end
    end
    local hold = strict and not others and pipeOverCrop(harvester)
    if hold and not (c ~= nil and c.v) then
        print(string.format("[AD-Strict] %s: arretee, pas pleine, bras au-dessus de la culture debout : pas de benne appelee tant qu'elle est la", vname(harvester)))
    end
    harvester.ad.fpCropHold = {t = now, v = hold}
    return hold
end

-- appel automatique seulement : une benne appelée à la main (touche) vient, et attend à sa place si le bras est sur la culture
local baseManagerUpdate = ADHarvestManager.update
function ADHarvestManager:update(...)
    S.automatic = true
    baseManagerUpdate(self, ...)
    S.automatic = false
end

local baseAssign = ADHarvestManager.assignUnloaderToHarvester
function ADHarvestManager:assignUnloaderToHarvester(harvester)
    if S.automatic and S.holdsCall(self, harvester) then
        return
    end
    return baseAssign(self, harvester)
end

-- ------------------------------------------------------------------------------------------------------------
-- Conduite
-- ------------------------------------------------------------------------------------------------------------
-- culture debout juste devant le tracteur (dir 1) ou derrière la dernière remorque (dir -1 : dans son axe, ou le long de sa
-- trace quand elle recule dessus, WaitForCallTaskMakeRoom.lua) : m, ou nil
local function cropNext(vehicle, dir)
    local units = CatchCombinePipeTask.getTrainUnits({vehicle = vehicle})
    local unit = dir > 0 and vehicle or units[#units]
    local width, length = ADTrafficYieldModule.getUnitDimensions(unit)
    local x, _, z = getWorldTranslation(unit.components[1].node)
    local dx, _, dz = AutoDrive.localDirectionToWorld(unit, 0, 0, dir)
    local speed = math.abs(vehicle.lastSpeedReal or 0) * 1000
    local reach = S.AHEAD + speed * speed / (2 * S.BRAKE)
    return within(vehicle, function()
        local d = 0.5
        while d <= reach + 0.01 do
            local a = length / 2 + d
            local px, pz, ux, uz, half = x + dx * a, z + dz * a, dx, dz, width / 2
            if dir < 0 and ADMakeRoom ~= nil then
                local tx, tz, vx, vz = ADMakeRoom.behindOnTrail(vehicle, d)
                if tx ~= nil then
                    px, pz, ux, uz, half = tx, tz, vx, vz, half - ADMakeRoom.TRAIL_EDGE
                end
            end
            for _, o in ipairs({-half, 0, half}) do
                if hasCrop(px + uz * o, pz - ux * o) then
                    return d
                end
            end
            d = d + 0.5
        end
        return nil
    end)
end

-- m que l'ensemble peut rouler avant que sa carrosserie touche la culture debout, au plus sa distance d'arrêt ; nil : libre.
-- En avant : sur son trajet, sinon vers le point visé (lx, lz) ; en recul : roues comme elles sont. Et point touché
local function cropOnWay(vehicle, forward, lx, lz, onPath)
    local E = FPClearSense ~= nil and FPClearSense.read(vehicle) or nil
    if E == nil then
        return nil
    end
    local pose, tractor = posesOf(E), E.parts[1]
    local speed = math.abs(vehicle.lastSpeedReal or 0) * 1000
    local reach = S.STOP + S.AHEAD + speed * S.REACT_S + speed * speed / (2 * S.SOFT)
    local steer = FPCornerSense ~= nil and FPCornerSense.steer ~= nil and FPCornerSense.steer(vehicle) or 0
    local bend = math.tan(math.rad(steer)) / tractor.wb
    return within(vehicle, function()
        if forward then
            local dpm = vehicle.ad.drivePathModule
            local points, idx = onPath and dpm.wayPoints or nil, onPath and dpm.currentWayPoint or 2
            if points == nil or points[idx] == nil then
                local fx, fz = toWorld(pose[1], lx * 100, lz * 100)
                points, idx = {{x = tractor.x, z = tractor.z}, {x = fx, z = fz}}, 2
            end
            local _, x, z, name, d = asDriven(vehicle, E, pose, points, idx, bend, math.max(1, speed), reach)
            return d, x, z, name
        end
        local T, d = newTrain(E, pose), 0
        while d < reach do
            local ax, az = toWorld(pose[1], 0, tractor.rear)
            local h = pose[1][3] - bend * S.ROLL
            ax, az = ax - math.sin(h + bend * S.ROLL / 2) * S.ROLL, az - math.cos(h + bend * S.ROLL / 2) * S.ROLL
            local x, z = toWorld({ax, az, h}, 0, -tractor.rear)
            pose[1] = {x, z, h}
            T.follow()
            d = d + S.ROLL
            -- recul sur sa trace (driveReverse) : la remorque est regardée par S.guard, ici le nez du tracteur qui tourne
            local wx, wz, name = T.touched(S.reversing and ADMakeRoom ~= nil and ADMakeRoom.TRAIL_EDGE or nil, S.reversing and 1 or nil)
            if wx ~= nil then
                return d, wx, wz, name
            end
        end
        return nil
    end)
end

-- vitesse permise (km/h) avant la culture ; nil : rien sur son passage ; 0 : arrêt
function S.limit(vehicle, forward, lx, lz, onPath)
    local ad, now, dir = vehicle.ad, g_time or 0, forward and 1 or -1
    local g = ad.fpCropBrake
    if g == nil or g.dir ~= dir or now < g.t or now - g.t >= S.BRAKE_MS then
        local d, x, z, name = cropOnWay(vehicle, forward, lx, lz, onPath)
        g = {t = now, dir = dir, d = d, x = x, z = z, name = name}
        ad.fpCropBrake = g
    end
    if g.d == nil then
        return nil
    end
    -- roulé depuis la lecture, et pendant que le frein mord
    local v = math.abs(vehicle.lastSpeedReal or 0) * 1000
    local left = g.d - S.STOP - v * ((now - g.t) / 1000 + S.REACT_S)
    local limit = left <= 0 and 0 or math.max(S.CREEP, 3.6 * math.sqrt(2 * S.SOFT * left))
    if limit == 0 then
        ad.fpCropStop = {t = now, dir = dir}
    end
    local log = ad.fpCropBrakeLog
    if log == nil or log.dir ~= dir or log.stop ~= (limit == 0) or now < log.t or now - log.t > S.LOG_MS then
        ad.fpCropBrakeLog = {t = now, dir = dir, stop = limit == 0}
        print(string.format("[AD-Strict] %s: culture debout en %.1f,%.1f sous %s dans %.1f m (%s, %.0f km/h) : %s", vname(vehicle), g.x, g.z, tostring(g.name), g.d,
            not forward and "recul" or onPath and "trajet" or "poursuite", math.abs(vehicle.lastSpeedReal or 0) * 3600,
            limit == 0 and "je m'arrete" or string.format("%.0f km/h au plus", limit)))
    end
    return limit
end

-- toute la conduite passe ici, en avant comme en recul : freine puis s'arrête avant la culture
local baseDriveIn = AutoDrive.driveInDirection
function AutoDrive.driveInDirection(vehicle, dt, steeringLimit, acceleration, slowAcceleration, slowAngle, allowed, forward, lx, lz, maxSpeed, slowFactor)
    if allowed and maxSpeed ~= nil and maxSpeed > 0 and S.applies(vehicle) then
        local limit = S.limit(vehicle, forward, lx, lz, S.onPath)
        local speed = math.abs(vehicle.lastSpeedReal or 0) * 3600
        if limit == 0 and speed <= S.HALT then
            vehicle.ad.specialDrivingModule:stopAndHoldVehicle(dt)
            return
        elseif limit ~= nil then
            maxSpeed = math.min(maxSpeed, math.max(1, limit))
            if speed > limit + 0.5 then
                acceleration = -math.max(0.4, math.min(1, (speed - limit) * 0.3))
            end
        end
    end
    return baseDriveIn(vehicle, dt, steeringLimit, acceleration, slowAcceleration, slowAngle, allowed, forward, lx, lz, maxSpeed, slowFactor)
end

local baseFollow = ADDrivePathModule.followWaypoints
function ADDrivePathModule:followWaypoints(dt)
    S.onPath = true
    baseFollow(self, dt)
    S.onPath = false
end

-- vrai : arrêt devant la culture (le déplacement demandé n'est pas fait)
function S.guard(vehicle, dir, dt)
    if not S.applies(vehicle) then
        return false
    end
    local ad, now = vehicle.ad, g_time or 0
    local g = ad.fpCropGuard
    if g == nil or g.dir ~= dir or now < g.t or now - g.t >= S.GUARD_MS then
        g = {t = now, dir = dir, d = cropNext(vehicle, dir)}
        ad.fpCropGuard = g
    end
    if g.d == nil then
        return false
    end
    ad.fpCropStop = {t = now, dir = dir}
    if ad.fpCropGuardLog == nil or ad.fpCropGuardLog.dir ~= dir or now - ad.fpCropGuardLog.t > S.LOG_MS or now < ad.fpCropGuardLog.t then
        ad.fpCropGuardLog = {t = now, dir = dir}
        local x, _, z = getWorldTranslation(vehicle.components[1].node)
        print(string.format("[AD-Strict] %s: culture debout a %.1f m %s, je m'arrete (%.0f,%.0f)", vname(vehicle), g.d, dir > 0 and "devant" or "derriere", x, z))
    end
    ad.specialDrivingModule:stopVehicle()
    ad.specialDrivingModule:update(dt)
    return true
end

-- vrai : arrêtée devant la culture à l'instant dans ce sens
function S.stopped(vehicle, dir)
    local s, now = vehicle.ad.fpCropStop, g_time or 0
    return s ~= nil and s.dir == dir and now >= s.t and now - s.t < S.STOPPED_MS
end

local baseReverse = ADSpecialDrivingModule.driveReverse
function ADSpecialDrivingModule:driveReverse(dt, ...)
    if S.guard(self.vehicle, -1, dt) then
        return
    end
    S.reversing = true
    baseReverse(self, dt, ...)
    S.reversing = false
end

-- trajet donné au conducteur : jamais plus loin que la culture
local function cutBefore(vehicle, wayPoints)
    local list = {}
    for _, p in ipairs(wayPoints) do
        if p.id ~= nil and not p.isPathFinderPoint then
            break -- réseau de routes
        end
        list[#list + 1] = p
    end
    local at, x, z, name, along = S.sweep(vehicle, list)
    if at == nil then
        return wayPoints
    end
    local vx, vy, vz = getWorldTranslation(vehicle.components[1].node)
    local out, left = {}, math.max(0, along - S.CUT)
    local px, pz = vx, vz
    for i = 1, at do
        local p = list[i]
        local l = length2(p.x - px, p.z - pz)
        if l > left then
            break
        end
        out[#out + 1] = p
        left, px, pz = left - l, p.x, p.z
    end
    if #out < 2 then
        local dx, _, dz = AutoDrive.localDirectionToWorld(vehicle, 0, 0, 1)
        out = {{x = vx, y = vy, z = vz, isPathFinderPoint = true}, {x = vx + dx * 0.1, y = vy, z = vz + dz * 0.1, isPathFinderPoint = true}}
    end
    print(string.format("[AD-Strict] %s: %s passerait sur la culture debout en %.0f,%.0f : trajet coupe avant (%d points sur %d)", vname(vehicle), tostring(name), x, z, #out, #wayPoints))
    return out
end

local baseSetWayPoints = ADDrivePathModule.setWayPoints
function ADDrivePathModule:setWayPoints(wayPoints)
    local v = self.vehicle
    if wayPoints ~= nil and #wayPoints > 1 and v.ad.pathFinderModule ~= nil and v.ad.pathFinderModule.fpCropJudged ~= wayPoints and S.applies(v) then
        wayPoints = cutBefore(v, wayPoints)
    end
    return baseSetWayPoints(self, wayPoints)
end

-- capteur : carrosserie sur la culture debout en roulant (ne doit jamais s'écrire)
local baseDriveUpdate = ADDrivePathModule.update
function ADDrivePathModule:update(dt)
    local v, now = self.vehicle, g_time or 0
    if (v.lastSpeedReal or 0) > 0.0003 and (v.ad.fpCropWatch == nil or now < v.ad.fpCropWatch or now - v.ad.fpCropWatch >= S.WATCH_MS) then
        v.ad.fpCropWatch = now
        if S.applies(v) then
            S.watch(v)
        end
    end
    return baseDriveUpdate(self, dt)
end

function S.watch(vehicle)
    local E = FPClearSense ~= nil and FPClearSense.read(vehicle) or nil
    if E == nil then
        return
    end
    within(vehicle, function()
        for _, p in ipairs(E.parts) do
            local b = p.box
            for _, lz in ipairs({b.cz - b.hl, b.cz, b.cz + b.hl}) do
                for _, lx in ipairs({b.cx - b.hw, b.cx, b.cx + b.hw}) do
                    local x, z = toWorld({p.x, p.z, p.h}, lx, lz)
                    if hasCrop(x, z) then
                        print(string.format("[AD-Strict] %s: %s est sur la culture debout en %.1f,%.1f (%.0f km/h)", vname(vehicle), tostring(p.name), x, z, (vehicle.lastSpeedReal or 0) * 3600))
                        return
                    end
                end
            end
        end
    end)
end

-- ------------------------------------------------------------------------------------------------------------
-- Attente
-- ------------------------------------------------------------------------------------------------------------
-- rangs que l'arracheuse va prendre dans les ROW_AHEAD m qui viennent : liste de lignes, demi-largeur ; nil : aucun
function S.rowsAhead(harvester)
    if harvester == nil or harvester.components == nil or ADRootHarvester == nil or not ADRootHarvester.isRoot(harvester)
        or ADFpHarvestSignals == nil or ADFpHarvestSignals.taskOf == nil then
        return nil
    end
    local task = ADFpHarvestSignals.taskOf(harvester)
    local down = task ~= nil and task.an ~= nil and task.an.down or nil
    if down == nil or task.wps == nil or #task.wps < 2 or task.harvest ~= nil and task.harvest.waiting then
        return nil
    end
    local hx, _, hz = getWorldTranslation(harvester.components[1].node)
    local lines, line, left = {}, nil, S.ROW_AHEAD
    local k = math.max(2, math.min(task.idx or 2, #task.wps))
    for i = k - 1, #task.wps - 1 do
        local a, b = task.wps[i], task.wps[i + 1]
        local dx, dz = b.x - a.x, b.z - a.z
        local l = length2(dx, dz)
        if i == k - 1 and l > 0.01 then -- à partir de la machine
            local t = math.max(0, math.min(1, ((hx - a.x) * dx + (hz - a.z) * dz) / (l * l)))
            a = {x = a.x + dx * t, z = a.z + dz * t}
            l = l * (1 - t)
        end
        if l > left then
            local t = left / l
            b = {x = a.x + (b.x - a.x) * t, z = a.z + (b.z - a.z) * t}
        end
        if down[i] then
            if line == nil then
                line = {a}
                lines[#lines + 1] = line
            end
            line[#line + 1] = b
        else
            line = nil
        end
        left = left - l
        if left <= 0 then
            break
        end
    end
    if #lines == 0 then
        return nil
    end
    local width = task.geo ~= nil and tonumber(task.geo.width) or harvester.size ~= nil and harvester.size.width or 3
    return lines, width / 2 + S.ROW_SIDE
end

-- la bande (centre x, z, sens dx, dz, de -rear à +front m) touche-t-elle un de ces rangs ?
local function onRows(lines, reach, x, z, dx, dz, front, rear)
    local d = -rear
    while true do
        local u = math.min(d, front)
        for _, line in ipairs(lines) do
            if ADTrafficYieldModule.distanceToPolyline(line, x + dx * u, z + dz * u) < reach then
                return true
            end
        end
        if d >= front then
            return false
        end
        d = d + 1
    end
end

function S.inRowsAhead(vehicle, harvester)
    local lines, half = S.rowsAhead(harvester)
    if lines == nil then
        return false
    end
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local dx, dz = ADTrafficYieldModule.getDirection(vehicle)
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    return onRows(lines, half + ADTrafficYieldModule.getWidth(vehicle) / 2 + S.ROW_GAP, x, z, dx, dz, front, rear)
end

local baseTrainInRow = ADFieldPark.trainInRow
function ADFieldPark.trainInRow(vehicle, harvester)
    return baseTrainInRow(vehicle, harvester) or S.inRowsAhead(vehicle, harvester)
end

local baseSpotAllowed = ADFieldPark.isSpotAllowed
function ADFieldPark.isSpotAllowed(search, cx, cz, dx, dz, queued)
    if search ~= nil and dx ~= nil and dz ~= nil then
        local now = g_time or 0
        if search.fpRowsAt == nil or now < search.fpRowsAt or now - search.fpRowsAt > S.ROW_MS then
            search.fpRowsAt = now
            search.fpRows, search.fpRowsHalf = S.rowsAhead(search.harvester)
        end
        local halfL = search.halfL or 6
        if search.fpRows ~= nil and onRows(search.fpRows, search.fpRowsHalf + (search.halfW or 1.9), cx, cz, dx, dz, halfL, halfL) then
            ADFieldPark.reject = "on the harvester's next rows"
            search.stats = search.stats or {}
            search.stats["harvester next rows"] = (search.stats["harvester next rows"] or 0) + 1
            return false
        end
    end
    return baseSpotAllowed(search, cx, cz, dx, dz, queued)
end

-- trajet vers une place : la carrosserie sur toute sa longueur, départ compris ; sinon une autre place est cherchée
local baseCrosses = WaitForCallTask.pathCrossesCrop
function WaitForCallTask:pathCrossesCrop(wayPoints, pathFinder)
    if baseCrosses(self, wayPoints, pathFinder) then
        return true
    end
    if wayPoints == nil or #wayPoints < 2 or not S.applies(self.vehicle) then
        return false
    end
    local at, x, z, name = S.sweep(self.vehicle, wayPoints)
    if at == nil then
        return false
    end
    print(string.format("[AD-Strict] %s: place refusee, %s passerait sur la culture debout en %.0f,%.0f pour y aller", vname(self.vehicle), tostring(name), x, z))
    return true
end

local baseGoodPlace = ADFieldPark.isGoodWaitingPlace
function ADFieldPark.isGoodWaitingPlace(vehicle)
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    if S.inRowsAhead(vehicle, ADFieldPark.findHarvester(vehicle, x, z)) then
        return false, "on the harvester's next rows"
    end
    return baseGoodPlace(vehicle)
end

-- benne garée : elle part avant que la machine arrive ; recul arrêté par la culture : fini
local baseUpdateFieldPark = WaitForCallTask.updateFieldPark
function WaitForCallTask:updateFieldPark(dt)
    local vehicle, now = self.vehicle, g_time or 0
    if self.state == WaitForCallTask.STATE_BACKING_OFF and self.backOffTargets == nil and S.stopped(vehicle, -1) then
        self.backOffTimeout = 0
    elseif self.state == WaitForCallTask.STATE_WAITING and (self.fpRowsAt == nil or now < self.fpRowsAt or now - self.fpRowsAt >= S.ROW_MS)
        and (self.fpRowsLeft == nil or now - self.fpRowsLeft >= S.ROW_AGAIN) then
        self.fpRowsAt = now
        local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
        local harvester = ADFieldPark.findHarvester(vehicle, x, z)
        if S.inRowsAhead(vehicle, harvester) then
            self.fpRowsLeft = now
            print(string.format("[AD-File] %s: %s va prendre un rang ici (%.0f,%.0f) : je me gare ailleurs avant qu'elle arrive", vname(vehicle), vname(harvester), x, z))
            ADFieldPark.setParked(vehicle, nil)
            self.parkedSpot = nil
            self.state = WaitForCallTask.STATE_CHECK
            self.checkTimer = AutoDriveTON:new()
        end
    end
    return baseUpdateFieldPark(self, dt)
end
