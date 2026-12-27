-- [morceau] Sweep : passage de l'ensemble sur la culture. Suite de StrictCropModule.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.StrictCropModule -- [morceau]
local S, vname, length2 = fpp.S, fpp.vname, fpp.length2 -- [morceau]

-- fn avec les règles de base des bennes (carré d'entrée, champs voisins, îlots oubliés)
local function within(vehicle, fn)
    return PathFinderModule.withEntranceSquares(vehicle, function()
        PathFinderModule.ignoreIsolatedCrop = true
        return fn()
    end, vehicle.ad.pathFinderModule)
end

local function hasCrop(x, z)
    return PathFinderModule.getMapCropAt(x, z) ~= 0
end

-- culture debout en x, z, îlots oubliés à part
function S.cropAt(vehicle, x, z)
    return within(vehicle, function() return hasCrop(x, z) end)
end

local function toWorld(p, lx, lz)
    local s, c = math.sin(p[3]), math.cos(p[3])
    return p[1] + lx * c + lz * s, p[2] - lx * s + lz * c
end

-- ------------------------------------------------------------------------------------------------------------
-- L'ensemble le long d'un trajet
-- ------------------------------------------------------------------------------------------------------------
-- points contrôlés de chaque élément : avant, arrière, essieu (là où la remorque coupe le plus à l'intérieur)
local function probesOf(part)
    local b = part.box
    local half, front, rear = b.hw + S.BODY, b.cz + b.hl, b.cz - b.hl
    local list = {{b.cx - half, front}, {b.cx, front}, {b.cx + half, front}, {b.cx - half, rear}, {b.cx + half, rear}}
    if part.kind == "remorque" then
        list[#list + 1] = {b.cx - half, part.axle}
        list[#list + 1] = {b.cx + half, part.axle}
    end
    return list
end

local function inBox(part, pose, x, z)
    local dx, dz = x - pose[1], z - pose[2]
    local s, c = math.sin(pose[3]), math.cos(pose[3])
    local lx, lz = dx * c - dz * s, dx * s + dz * c
    local b = part.box
    return math.abs(lx - b.cx) <= b.hw + S.BODY + 0.2 and math.abs(lz - b.cz) <= b.hl + 0.3
end

-- essieu tiré : nouvelle position et nouveau cap quand le point tiré va en x, z
local function pulled(ax, az, x, z, length, heading)
    local ux, uz = x - ax, z - az
    local n = math.sqrt(ux * ux + uz * uz)
    if n < 1e-6 then
        ux, uz = math.sin(heading), math.cos(heading)
    else
        ux, uz = ux / n, uz / n
    end
    return x - ux * length, z - uz * length, math.atan2(ux, uz)
end

-- l'ensemble posé sur la carte : pose[i] = x, z, cap de chaque élément
local function newTrain(E, pose)
    local T, start, probes = {pose = pose, n = #E.parts}, {}, {}
    for i, p in ipairs(E.parts) do
        start[i] = {pose[i][1], pose[i][2], pose[i][3]}
        probes[i] = probesOf(p)
    end

    -- remorques et outils portés, le tracteur vient de bouger
    function T.follow()
        for i = 2, #E.parts do
            local p, par = E.parts[i], pose[E.parts[i].parent] or pose[1]
            if p.kind == "remorque" then
                local px, pz = toWorld(par, p.hitchP[1], p.hitchP[2])
                local ex, ez = toWorld(pose[i], p.hitchL[1], p.axle)
                local th
                ex, ez, th = pulled(ex, ez, px, pz, p.hitchL[2] - p.axle, pose[i][3])
                local cx, cz = toWorld({ex, ez, th}, -p.hitchL[1], -p.axle)
                pose[i] = {cx, cz, th}
            else
                local cx, cz = toWorld(par, p.rel[1], p.rel[2])
                pose[i] = {cx, cz, par[3] + p.rel[3]}
            end
        end
    end

    -- premier point de la carrosserie sur la culture debout (celle déjà dessous au départ à part) ; edge : m non comptés de
    -- chaque côté, last : dernier élément regardé
    local function touched(edge, last)
        for i = 1, last or #E.parts do
            for _, q in ipairs(probes[i]) do
                local lx = q[1]
                if edge ~= nil and lx ~= E.parts[i].box.cx then
                    lx = lx > E.parts[i].box.cx and lx - edge or lx + edge
                end
                local wx, wz = toWorld(pose[i], lx, q[2])
                if hasCrop(wx, wz) then
                    local under = false
                    for k, s in ipairs(start) do
                        under = under or inBox(E.parts[k], s, wx, wz)
                    end
                    if not under then
                        return wx, wz, E.parts[i].name
                    end
                end
            end
        end
        return nil
    end
    T.touched = touched
    return T
end

local function posesOf(E)
    local pose = {}
    for i, p in ipairs(E.parts) do
        pose[i] = {p.x, p.z, p.h}
    end
    return pose
end

-- le tracteur suit le trait exactement
local function alongLine(E, pose, points, first)
    local T = newTrain(E, pose)
    local wheelbase = math.max(1, -E.parts[1].rear)
    local ax, az = toWorld(pose[1], 0, -wheelbase)
    local x, z, done = pose[1][1], pose[1][2], 0
    local function moveTo(nx, nz)
        local h
        ax, az, h = pulled(ax, az, nx, nz, wheelbase, pose[1][3])
        pose[1] = {nx, nz, h}
        T.follow()
    end
    for i = first, #points do
        local dx, dz = points[i].x - x, points[i].z - z
        local l = math.sqrt(dx * dx + dz * dz)
        local n = math.max(1, math.ceil(l / S.STEP))
        local sx, sz = x, z
        if l > 0.01 then
            for k = 1, n do
                x, z = sx + dx * k / n, sz + dz * k / n
                moveTo(x, z)
                local wx, wz, name = T.touched()
                if wx ~= nil then
                    return math.max(1, i - 1), wx, wz, name, done + l * k / n, {x = x, z = z}
                end
            end
            done = done + l
        end
    end
    return nil
end

-- repère de conduite, visée et passage au point suivant : ceux du conducteur (DrivePathModule.lua) ; courbure au plus
local function driverOf(vehicle, tractor, maxSteer)
    local dpm, node = vehicle.ad.drivePathModule or {}, 0
    if vehicle.getAISteeringNode ~= nil then
        local _, _, dz = localToLocal(vehicle:getAISteeringNode(), vehicle.components[1].node, 0, 0, 0)
        node = dz
    end
    local bend = math.tan(maxSteer) / tractor.wb
    if tonumber(vehicle.maxTurningRadius) ~= nil and vehicle.maxTurningRadius > 1 then
        bend = math.min(bend, 1 / vehicle.maxTurningRadius)
    end
    return {node = node, bend = bend, look = dpm.min_lookAhead or AutoDrive.getMinLookaheadByVehicleType(vehicle), near = dpm.min_distance or AutoDrive.defineMinDistanceByVehicleType(vehicle)}
end

-- le tracteur comme il roule vraiment : roues tournées vers le point visé, braquage borné. idx : point suivi, bend : courbure
-- des roues au départ, speed : m/s, reach : m regardés au plus, each : appelée à chaque place de l'ensemble (pose) ; mêmes
-- résultats que alongLine
local function asDriven(vehicle, E, pose, points, idx, bend, speed, reach, each)
    local tractor = E.parts[1]
    local T, D = newTrain(E, pose), driverOf(vehicle, tractor, E.maxSteer)
    local rear = tractor.rear
    local total = 0
    for i = math.max(2, idx), #points do
        total = total + length2(points[i].x - points[i - 1].x, points[i].z - points[i - 1].z)
    end
    reach = math.min(reach or math.huge, total + S.DRIVE_MORE)
    local done, unseen, swing = 0, 0, D.bend * S.ROLL / math.max(0.3, speed * S.LOCK_S)
    bend = bend or 0
    while done < reach do
        local nx, nz = toWorld(pose[1], 0, D.node)
        for _ = 1, 4 do
            local a, b = points[idx], points[idx + 1]
            local da = length2(a.x - nx, a.z - nz)
            local pass = da < D.near or b ~= nil and length2(b.x - nx, b.z - nz) < D.near
            if not pass and b ~= nil then
                local l = length2(b.x - a.x, b.z - a.z) * da
                pass = l > 0.01 and ((b.x - a.x) * (a.x - nx) + (b.z - a.z) * (a.z - nz)) / l <= -0.707
            end
            if not pass then
                break
            end
            idx = idx + 1
            if idx > #points then
                return nil
            end
        end
        local tx, tz = points[idx].x, points[idx].z
        local left, i = D.look - length2(tx - nx, tz - nz), idx
        while left > 0.1 and points[i + 1] ~= nil do
            local dx, dz = points[i + 1].x - points[i].x, points[i + 1].z - points[i].z
            local l = math.sqrt(dx * dx + dz * dz)
            if l > 0.1 then
                local u = math.min(left, l) / l
                tx, tz = points[i].x + dx * u, points[i].z + dz * u
            end
            left, i = left - l, i + 1
        end
        local s, c = math.sin(pose[1][3]), math.cos(pose[1][3])
        local dx, dz = tx - nx, tz - nz
        local steer = math.max(-E.maxSteer, math.min(E.maxSteer, math.atan2(dx * c - dz * s, dx * s + dz * c)))
        local want = math.max(-D.bend, math.min(D.bend, math.tan(steer) / tractor.wb))
        bend = bend + math.max(-swing, math.min(swing, want - bend))
        local ax, az = toWorld(pose[1], 0, rear)
        local h = pose[1][3] + bend * S.ROLL
        ax, az = ax + math.sin(h - bend * S.ROLL / 2) * S.ROLL, az + math.cos(h - bend * S.ROLL / 2) * S.ROLL
        local x, z = toWorld({ax, az, h}, 0, -rear)
        pose[1] = {x, z, h}
        T.follow()
        done, unseen = done + S.ROLL, unseen + S.ROLL
        if each ~= nil then
            each()
        end
        if unseen >= S.STEP or reach < S.NEAR_REACH then
            unseen = 0
            local wx, wz, name = T.touched()
            if wx ~= nil then
                return math.max(1, idx - 1), wx, wz, name, done, {x = x, z = z}
            end
        end
    end
    return nil
end

-- premier point du trajet où la carrosserie passe sur la culture debout : numéro du tronçon, x, z, nom de l'élément, m
-- roulés jusque-là, place du tracteur à ce moment ; nil : aucun. Le trait suivi exactement, puis comme le tracteur le roule.
-- Ce qui est déjà sous l'ensemble au départ ne compte pas (rien n'y est écrasé en plus).
function S.sweep(vehicle, points)
    local E = FPClearSense ~= nil and FPClearSense.read(vehicle) or nil
    if E == nil or points == nil or #points < 2 then
        return nil
    end
    local tractor = E.parts[1]
    local pose, first = posesOf(E), 1
    local hx, hz = math.sin(tractor.h), math.cos(tractor.h)
    local pf = vehicle.ad.pathFinderModule
    if pf == nil or pf.startPose == nil then -- le trajet est roulé de là où est l'ensemble, même si son premier point est plus loin
        while first < #points and (points[first].x - tractor.x) * hx + (points[first].z - tractor.z) * hz < 0.5
            and length2(points[first].x - tractor.x, points[first].z - tractor.z) < S.START_NEAR do
            first = first + 1
        end
    else
        local dx, dz = points[2].x - points[1].x, points[2].z - points[1].z
        pose[1] = {points[1].x, points[1].z, math.atan2(dx, dz)}
        first = 2
        for i = 2, #E.parts do
            local p, par = E.parts[i], pose[E.parts[i].parent] or pose[1]
            if p.kind == "remorque" then
                local x, z = toWorld(par, p.hitchP[1], p.hitchP[2])
                x, z = toWorld({x, z, par[3]}, -p.hitchL[1], -p.hitchL[2])
                pose[i] = {x, z, par[3]}
            else
                local x, z = toWorld(par, p.rel[1], p.rel[2])
                pose[i] = {x, z, par[3] + p.rel[3]}
            end
        end
    end
    local again = {}
    for i, p in ipairs(pose) do
        again[i] = {p[1], p[2], p[3]}
    end
    return within(vehicle, function()
        local at, x, z, name, along, place = alongLine(E, pose, points, first)
        if at ~= nil then
            return at, x, z, name, along, place
        end
        return asDriven(vehicle, E, again, points, 2, 0, S.DRIVE_SPEED)
    end)
end

-- ------------------------------------------------------------------------------------------------------------
-- Trajets calculés
-- ------------------------------------------------------------------------------------------------------------
-- cette recherche est jugée ici : benne d'arracheuse ou de moissonneuse, culture évitée en Strict
function S.judges(pf)
    return pf ~= nil and pf.strictFruit == true and pf.vehicle ~= nil and S.applies(pf.vehicle)
end

-- le trajet tel qu'il sera roulé (réseau : jusqu'à son premier point)
local function routeOf(pf, appended)
    local list = {}
    for _, p in ipairs(pf.wayPoints or {}) do
        list[#list + 1] = p
        if pf.goingToNetwork and p.id ~= nil and not p.isPathFinderPoint then
            break
        end
    end
    if not appended and pf.goingToPipe and not pf.partialPath and not pf.goingBehind and pf.appendWayPoints ~= nil then
        for _, p in ipairs(pf.appendWayPoints) do
            list[#list + 1] = p
        end
    end
    return list
end

local baseBlockedStretch = PathFinderModule.findBlockedStretch

-- trajet qui frôle la culture : les deux points du tronçon refusé sont écartés d'elle de SHIFT m, puis tout est jugé de
-- nouveau (obstacles, champ, carrosserie). Vrai : le trajet écarté est propre ; sinon il reste comme il était
local function shiftedOff(pf, at, x, z, place)
    local saved, last, moved = pf.wayPoints, #pf.wayPoints, {}
    if last < 3 or pf.goingToNetwork then
        return false
    end
    for i, p in ipairs(saved) do
        moved[i] = {}
        for k, v in pairs(p) do
            moved[i][k] = v
        end
    end
    pf.wayPoints = moved
    for try = 1, S.SHIFT_TRIES do
        local a, b = moved[math.min(at, last - 1)], moved[math.min(at + 1, last)]
        local dx, dz = b.x - a.x, b.z - a.z
        local l = length2(dx, dz)
        if l < 0.01 then
            break
        end
        local side = ((place.x - x) * dz - (place.z - z) * dx) / l >= 0 and S.SHIFT or -S.SHIFT
        for _, i in ipairs({at, at + 1}) do
            if i > 1 and i < last then -- le départ et l'arrivée restent en place
                moved[i].x, moved[i].z = moved[i].x + dz / l * side, moved[i].z - dx / l * side
            end
        end
        local _
        at, x, z, _, _, place = S.sweep(pf.vehicle, routeOf(pf, false))
        if at == nil then
            if baseBlockedStretch(pf) ~= nil then
                break
            end
            print(string.format("[AD-Strict] %s: trajet qui frolait la culture, ecarte de %.1f m", vname(pf.vehicle), try * S.SHIFT))
            return true
        end
    end
    pf.wayPoints = saved
    return false
end
fpp.within, fpp.hasCrop, fpp.toWorld, fpp.newTrain, fpp.posesOf, fpp.asDriven = within, hasCrop, toWorld, newTrain, posesOf, asDriven -- [morceau]
fpp.routeOf, fpp.baseBlockedStretch, fpp.shiftedOff = routeOf, baseBlockedStretch, shiftedOff -- [morceau]
