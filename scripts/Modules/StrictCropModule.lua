-- ============================================================================================================
-- FarmPilot : StrictCropModule.lua
-- Bennes des ARRACHEUSES et des MOISSONNEUSES, réglage « éviter la culture » sur Strict : aucun mouvement sur la culture debout.
--
-- Historique :
-- - (25/12) champ 56, Ventor 4150, 7R Gen2 350 + Big Body, 1.8.0.9 : benne garée à 3,4 m de l'axe du rang que la machine
--   allait prendre (10:52:37), appelée goulotte au-dessus du rang pas encore arraché (10:53:10), trajet donné avec
--   5 tronçons dans la culture, puis reculs de 12, 2, 15 et 3 m dedans (10:54:40 à 10:55:38). Le contrôle laissait passer
--   les 12 premiers mètres, les 15 derniers, 20 m autour du bras et 40 % dans les virages ; les reculs ne la
--   regardaient pas.
--
-- - (25/12, 1.8.1.2) même champ, 12:58:41 : trajet en épingle (6 points, 180 degrés sur place) accepté, benne dans la culture à
--   14 km/h de 12:58:46 à 12:58:48. Le contrôle posait le tracteur sur le trait, qui restait sur le récolté ; le vrai demi-tour
--   fait 12 m de large. Et rien ne l'arrêtait en route. Depuis : trajet jugé aussi comme le tracteur le roule (visée et
--   braquage du conducteur), et toute la conduite freinée puis arrêtée avant la culture.
-- - (25/12, 1.8.1.4) benne de moissonneuse rejouée sur la carte du champ 56 : 3 trajets sur 12 passaient encore sur la
--   culture (337 m²). Depuis : mêmes règles que pour l'arracheuse. L'ensileuse garde les siennes.
--
-- Règles (Strict seulement ; Moyen et Off inchangés ; îlots oubliés et culture des champs voisins ignorés comme avant) :
-- - trajet : l'ensemble est posé tous les STEP m le long du trajet, remorque tirée par son attelage, de sa vraie position
--   jusqu'à la place finale, points ajoutés jusqu'au bras compris. Un point de la carrosserie sur la culture debout :
--   trajet refusé. Autre passage de la carte (TRACK_TRIES au plus, sans cet endroit), puis grille, sinon la benne attend ;
-- - tout trajet donné au conducteur par une autre recherche est coupé avant la culture ;
-- - machine qui roule, place visée trop près de la culture debout (rang de 3,3 m, ensemble de 3,17 m) : la place est décalée
--   vers le récolté (SHIFT m à la fois, PLACE_TRIES au plus) ; rien de propre : calcul quand même vers la moins mauvaise,
--   le contrôle du trajet et le frein décident (trajet partiel jusqu'au dernier point propre) ;
-- - machine arrêtée, place sous son bras sur la culture debout : aucun calcul, la benne
--   attend où elle est ; arracheuse pleine : elle est prévenue tout de suite (EmptyHarvesterTaskStuck.lua) ; moissonneuse
--   pleine : elle fait elle-même la place (FieldWorkTaskPocket.lua), la benne recalcule ;
-- - en roulant (trajet, poursuite, avance, recul) : la place de la carrosserie est calculée sur la distance d'arrêt, roues comme
--   elles sont ; la benne ralentit puis s'arrête STOP m avant la culture. Arrêtée 8 s sur son trajet : elle recule et recalcule
--   (sécurité « coincé », DrivePathModuleStuck.lua) ;
-- - recul derrière la remorque : arrêt avant la culture ;
-- - arracheuse arrêtée pas pleine, bras au-dessus de la culture : pas de benne appelée d'elle-même tant que c'est le cas
--   (appel à la main : la benne vient, et attend) ;
-- - recul sur sa propre trace (WaitForCallTaskMakeRoom.lua) : culture lue le long de la trace, sous les roues.
-- Tous réglages : une benne n'attend pas sur les rangs que l'arracheuse va prendre (ROW_AHEAD m).
--
-- Branché par : PathFinderModule (findBlockedStretch, rootTurnTolerates, pipeCropAllowed, trackCropClear, hasFinished,
-- update, startPathPlanningToPipe, startRearFallback), AutoDrive.driveInDirection, ADDrivePathModule (setWayPoints, update, followWaypoints),
-- ADSpecialDrivingModule (driveReverse), ADHarvestManager (update, assignUnloaderToHarvester), EmptyHarvesterTask, CatchCombinePipeTask, WaitForCallTask,
-- ADFieldPark (trainInRow, isSpotAllowed, isGoodWaitingPlace). Après WaitForCallTaskMakeRoom.lua. Lignes [AD-Strict].
-- ============================================================================================================

ADStrictCrop = {}
local S = ADStrictCrop

S.BODY = 0.1          -- m gardés de chaque côté de la carrosserie
S.STEP = 1            -- m entre deux positions de l'ensemble le long du trajet
S.START_NEAR = 15     -- m : points de départ derrière le nez, à cette distance au plus : passés
S.ROLL = 0.5          -- m entre deux positions du tracteur qui roule vraiment (braquage borné)
S.LOCK_S = 0.4        -- s pour braquer à fond
S.DRIVE_SPEED = 3.9   -- m/s comptés pour un trajet pas encore roulé (14 km/h)
S.DRIVE_MORE = 25     -- m roulés au plus en plus de la longueur du trait
S.NEAR_REACH = 30     -- m : en dessous, carrosserie contrôlée à chaque pas
S.AVOID = 2           -- m autour de l'endroit refusé, plus pris par la carte des passages pendant cette recherche
S.TRACK_TRIES = 5     -- autres passages cherchés avant la grille
S.SHIFT = 0.4         -- m : trajet qui frôle la culture, écarté d'autant à la fois
S.SHIFT_TRIES = 6     -- fois au plus
S.PLACE_TRIES = 10    -- fois SHIFT au plus : place visée écartée de la culture, machine qui roule (4 m)
S.PLACE_ROOM = 1.5    -- m de plus voulus entre la place décalée et la culture : en s'y alignant le nez du tracteur déborde
S.CUT = 1             -- m avant la culture : fin d'un trajet coupé
S.MODE_MS = 1000      -- ms entre deux lectures du réglage
S.GUARD_MS = 150      -- ms entre deux lectures derrière la remorque qui recule
S.BRAKE_MS = 100      -- ms entre deux lectures de la place avant la culture, en roulant
S.STOP = 0.6          -- m : arrêt à cette distance de la culture
S.REACT_S = 0.3       -- s roulées avant que le frein morde
S.CREEP = 1.5         -- km/h au moins tant que la culture est plus loin que STOP
S.HALT = 1.5          -- km/h : en dessous, frein serré
S.SOFT = 0.8          -- m/s² : freinage demandé avant la culture, plus doux que ce que le tracteur peut faire chargé
S.AHEAD = 1           -- m regardés à l'arrêt
S.BRAKE = 1.2         -- m/s² de freinage compté
S.STOPPED_MS = 500    -- ms : arrêt devant la culture encore valable
S.LOG_MS = 10000      -- ms entre deux lignes pareilles
S.WATCH_MS = 1000     -- ms entre deux contrôles de la carrosserie en roulant
S.CALL_MS = 1000      -- ms entre deux lectures de la place sous le bras, machine arrêtée
S.CALL_FULL = 0.99    -- trémie pleine : la benne est appelée quand même
S.RETRY_MS = 5000     -- ms entre deux essais quand la place sous le bras est sur la culture
S.ROW_AHEAD = 150     -- m de plan regardés devant la machine
S.ROW_SIDE = 3        -- m de chaque côté de la coupe (comme WaitForCallTaskMakeRoom.lua)
S.ROW_GAP = 0.5       -- m en plus
S.ROW_MS = 1000       -- ms entre deux contrôles d'une benne garée
S.ROW_AGAIN = 30000   -- ms avant de chercher encore une autre place

local function vname(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

local function length2(x, z)
    return MathUtil.vector2Length(x, z)
end

local function isStrict(vehicle)
    return CatchCombinePipeTask.approachMode("avoidFruit", vehicle) == "strict"
end

-- machine de cette benne ; pas encore appelée depuis le chargement : celle du champ où elle va
local function machineOf(vehicle)
    local harvester = ADRootHarvester.harvesterOf(vehicle)
    if harvester == nil and ADFieldPark ~= nil and ADFieldPark.findHarvester ~= nil then
        local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
        harvester = ADFieldPark.findHarvester(vehicle, x, z)
    end
    return harvester
end

local function isForRoot(vehicle)
    return ADRootHarvester.isRoot(machineOf(vehicle)) == true
end

local function isForGrain(vehicle)
    return ADRootHarvester.isGrain(machineOf(vehicle)) == true
end

-- benne d'une arracheuse ou d'une moissonneuse, culture sur Strict
function S.applies(vehicle)
    local ad = vehicle ~= nil and vehicle.ad or nil
    if ad == nil or ADRootHarvester == nil then
        return false
    end
    local now, c = g_time or 0, ad.fpStrictCrop
    if c == nil or now < c.t or now - c.t > S.MODE_MS then
        local mode = ad.stateModule ~= nil and ad.stateModule.getMode ~= nil and ad.stateModule:getMode() or AutoDrive.MODE_UNLOAD
        c = {t = now, v = mode == AutoDrive.MODE_UNLOAD and isStrict(vehicle) and (isForRoot(vehicle) or isForGrain(vehicle))}
        ad.fpStrictCrop = c
    end
    return c.v
end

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
-- des roues au départ, speed : m/s, reach : m regardés au plus ; mêmes résultats que alongLine
local function asDriven(vehicle, E, pose, points, idx, bend, speed, reach)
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

function PathFinderModule:findBlockedStretch(...)
    local i, reason = baseBlockedStretch(self, ...)
    if i ~= nil or not S.judges(self) then
        return i, reason
    end
    local at, x, z, name, _, place = S.sweep(self.vehicle, routeOf(self, false))
    if at == nil or shiftedOff(self, at, x, z, place) then
        return nil
    end
    return math.max(1, math.min(at, #self.wayPoints - 1)), string.format("culture sous %s en %.0f,%.0f", tostring(name), x, z)
end

-- virage : jugé sur la vraie place de la carrosserie (findBlockedStretch plus haut), plus de part tolérée
local baseTurnTolerates = PathFinderModule.rootTurnTolerates
function PathFinderModule:rootTurnTolerates(fruitType, ratio, sliceLength)
    if S.judges(self) then
        return self.rootTurnCurrent ~= nil, nil
    end
    return baseTurnTolerates(self, fruitType, ratio, sliceLength)
end

-- près du bras : seulement la case visée, contrôlée avant (pipeCrop)
local basePipeCropAllowed = PathFinderModule.pipeCropAllowed
function PathFinderModule:pipeCropAllowed(cell)
    if S.judges(self) then
        return self:cellDistance(cell) < 1
    end
    return basePipeCropAllowed(self, cell)
end

-- la recherche reprend après un trajet refusé : carte des passages sans cet endroit (track), sinon grille
local function restart(pf, track)
    pf.fpTrackTried, pf.dubinsGaveUp = not track, true
    pf.fpTrackJob = nil
    pf.isFinished, pf.dubinsDone, pf.smoothDone, pf.smoothStep = false, false, false, 0
    pf.wayPoints = {}
    ADScheduler:addPathfinderVehicle(pf.vehicle)
end

-- carte des passages : un morceau de trace qui passe là où l'ensemble a mordu sur la culture n'est plus pris
local function avoided(pf, a, b)
    local list = pf.fpCropAvoid
    if list == nil then
        return false
    end
    local dx, dz = b.x - a.x, b.z - a.z
    local l2 = dx * dx + dz * dz
    for _, p in ipairs(list) do
        local t = l2 > 0 and math.max(0, math.min(1, ((p.x - a.x) * dx + (p.z - a.z) * dz) / l2)) or 0
        if length2(a.x + dx * t - p.x, a.z + dz * t - p.z) < S.AVOID then
            return true
        end
    end
    return false
end

local baseTrackCrop = PathFinderModule.trackCropClear
function PathFinderModule:trackCropClear(a, b, field)
    return not avoided(self, a, b) and baseTrackCrop(self, a, b, field)
end

local function isRolling(combine)
    return combine ~= nil and combine.components ~= nil and combine:getLastSpeed() > 0.5
end

-- dernier contrôle, quelle que soit la façon dont le trajet a été trouvé
local baseHasFinished = PathFinderModule.hasFinished
function PathFinderModule:hasFinished()
    if not baseHasFinished(self) then
        return false
    end
    local wps = self.wayPoints
    if wps == nil or #wps < 2 or self.fpCropJudged == wps or not S.judges(self) then
        return true
    end
    self.fpCropJudged = wps
    local at, x, z, name, along, place = S.sweep(self.vehicle, routeOf(self, true))
    if at == nil then
        return true
    end
    local grid = self.path ~= nil and #self.path > 0 or self.fpGridAgain == true
    local tries = self.fpCropAvoid ~= nil and #self.fpCropAvoid or 0
    local track = not grid and wps[1].fpTrack == true and tries < S.TRACK_TRIES
        and not avoided(self, place, place) -- même endroit malgré l'exclusion : il est au départ ou à l'arrivée
    -- machine qui roule : le début propre est roulé, nouveau calcul au bout (PathFinderModulePartial.lua)
    local cut = grid and isRolling(self.pipeCombine) and self:usePartialPath(at) and self:trimPartialEnd() and S.sweep(self.vehicle, self.wayPoints) == nil
    print(string.format("[AD-Strict] %s: trajet refuse, %s passerait sur la culture debout en %.0f,%.0f apres %.0f m : %s", vname(self.vehicle), tostring(name), x, z, along,
        cut and "roule jusqu'avant" or grid and "j'attends et je recalcule" or track and "autre passage cherche" or "calcul en grille"))
    if cut then
        self.fpCropJudged = self.wayPoints
        return true
    elseif grid or self.startCell == nil then
        self.wayPoints = {}
        return true
    end
    if track then
        self.fpCropAvoid = self.fpCropAvoid or {}
        table.insert(self.fpCropAvoid, place)
    else
        self.fpGridAgain = true
    end
    restart(self, track)
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Place sous le bras
-- ------------------------------------------------------------------------------------------------------------
-- bande de demi-largeur half, de from à to m le long de dx, dz à partir de x, z : nombre de points de culture debout et le
-- premier ; s'arrête à stop points
local function cropUnder(x, z, dx, dz, from, to, half, stop)
    local n, count, fx, fz = math.ceil((to - from) / S.STEP), 0, nil, nil
    for i = 0, n do
        local u = (to - from) * i / n + from
        for _, v in ipairs({-half, 0, half}) do
            local px, pz = x + dx * u + dz * v, z + dz * u - dx * v
            if hasCrop(px, pz) then
                count, fx, fz = count + 1, fx or px, fz or pz
                if count >= stop then
                    return count, fx, fz
                end
            end
        end
    end
    return count, fx, fz
end

-- machine arrêtée : point de culture debout sous l'ensemble placé sous son bras, ou nil. Aucun trajet propre n'y mène : pas de
-- calcul pour rien
local function pipeCrop(pf)
    local vehicle, combine = pf.vehicle, pf.pipeCombine
    if combine == nil or combine.components == nil then
        return nil
    end
    local place, side = vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:getPipeChasePosition(true)
    if place == nil or side == AutoDrive.CHASEPOS_REAR then
        return nil
    end
    local node = combine.components[2] ~= nil and combine.components[2].node or combine.ad.ADRootNode
    local dx, _, dz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1, node)
    local l = length2(dx, dz)
    if l < 0.01 then
        return nil
    end
    dx, dz = dx / l, dz / l
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local half = ADTrafficYieldModule.getWidth(vehicle) / 2 + S.BODY
    return within(vehicle, function()
        local _, x, z = cropUnder(place.x, place.z, dx, dz, -rear, front, half, 1)
        return x, z
    end)
end

-- machine qui roule : la fin droite du trajet (de l'arrière de la benne à la place visée jusqu'au nez au dernier point) doit
-- passer à côté de la culture debout, avec la largeur que demande aussi le contrôle des tronçons (isFruitStretchClear).
-- Renvoie le décalage (m, + à gauche de la machine) de la place la plus proche qui convient, sinon de la moins mauvaise, un
-- point de culture touché sans lui et s'il en reste ; nil : rien à faire
local function placeShift(pf)
    local vehicle, combine, t, v = pf.vehicle, pf.pipeCombine, pf.target, pf.targetVector
    local l = t ~= nil and v ~= nil and length2(v.x, v.z) or 0
    if l < 0.01 then
        return nil
    end
    local dx, dz = v.x / l, v.z / l
    local list = pf.appendWayPoints or {}
    local last = list[#list] or t
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local to = (last.x - t.x) * dx + (last.z - t.z) * dz
    local half = math.max(ADTrafficYieldModule.getWidth(vehicle) / 2 + S.BODY, pf:getCropHalfWidth() * (1 - 2 * PathFinderModule.CELL_MAX_RATIO))
    return within(vehicle, function()
        local least, x, z = cropUnder(t.x, t.z, dx, dz, -rear, to + front, half, math.huge)
        if least == 0 then
            return nil
        end
        local best = 0
        -- place choisie par une autre recherche (attente dans la ligne) ou machine à vider sur place : jamais déplacée
        if pf.fpPlaceMoves == t and not pf.fpPlaceExact then
            local ok, pipe = FarmPilotCall(AutoDrive.getPipeSide, combine)
            pipe = ok and pipe == 1 and 1 or -1
            local sides = {pipe, -pipe}
            if #list > 1 and not pf.goingBehind then -- à côté de la machine : vers le large seulement
                local cx, _, cz = getWorldTranslation(combine.components[1].node)
                sides = {(last.x - cx) * dz - (last.z - cz) * dx >= 0 and 1 or -1}
            end
            for k = 1, S.PLACE_TRIES do
                for _, side in ipairs(sides) do
                    local o = side * k * S.SHIFT
                    local px, pz = t.x + dz * o, t.z - dx * o
                    local count = cropUnder(px, pz, dx, dz, -rear, to + front, half, math.max(1, least))
                    local roomy = count == 0 and cropUnder(px, pz, dx, dz, -rear, to + front, half + S.PLACE_ROOM, 1) == 0
                    if (count < least or roomy) and PathFinderModule.getMapOnFieldAt(px, pz) == true and pf:isRearTrainBoxFree(px, pz, dx, dz) then
                        least, best = count, o
                        if roomy then
                            return best, x, z, false
                        end
                    end
                end
            end
        end
        return best, x, z, least > 0
    end)
end

-- la place visée et les points ajoutés ensuite sont décalés de ox, oz ; la recherche repart de zéro vers elle (rien n'est
-- encore calculé)
local function movePlace(pf, ox, oz)
    local list = {}
    for i, p in ipairs(pf.appendWayPoints or {}) do
        list[i] = {}
        for k, v in pairs(p) do
            list[i][k] = v
        end
        list[i].x, list[i].z = p.x + ox, p.z + oz
    end
    pf.appendWayPoints = list
    pf.target = {x = pf.target.x + ox, z = pf.target.z + oz}
    pf.fpPlaceMoves = pf.target
    if pf.q1 ~= nil then
        pf.q1[1], pf.q1[2] = pf.target.x, -pf.target.z
    end
    local cell = pf:worldLocationToGridLocation(pf.target.x, pf.target.z)
    pf.targetCell = {x = cell.x, z = cell.z, direction = pf.PP_UP}
    pf.targetAhead = {x = pf.target.x + pf.vectorX.x, z = pf.target.z + pf.vectorX.z}
    pf.targetAheadCell = pf:worldLocationToGridLocation(pf.targetAhead.x, pf.targetAhead.z)
    pf:autoRestart()
end

local function besidePlace(pf)
    local o, x, z, still = placeShift(pf)
    pf.fpPlaceTight = still == true
    if o == nil then
        return
    end
    if o ~= 0 then
        local l = length2(pf.targetVector.x, pf.targetVector.z)
        movePlace(pf, pf.targetVector.z / l * o, -pf.targetVector.x / l * o)
    end
    local ad, now = pf.vehicle.ad, g_time or 0
    local log = ad.fpPlaceLog
    if log == nil or log.o ~= o or log.still ~= still or now - log.t > S.LOG_MS or now < log.t then
        ad.fpPlaceLog = {t = now, o = o, still = still}
        print(string.format("[AD-Strict] %s: place visee pres de %s trop pres de la culture debout (%.0f,%.0f) : %s%s", vname(pf.vehicle), vname(pf.pipeCombine), x, z,
            o ~= 0 and string.format("decalee de %.1f m a %s, en %.0f,%.0f", math.abs(o), o > 0 and "gauche" or "droite", pf.target.x, pf.target.z) or "aucune meilleure a cote",
            still and ", culture encore touchee : calcul quand meme, au plus jusqu'au dernier point propre" or ""))
    end
end

local baseToPipe = PathFinderModule.startPathPlanningToPipe
function PathFinderModule:startPathPlanningToPipe(...)
    self.fpPlaceSeen, self.fpPipeInCrop, self.fpGridAgain, self.fpCropAvoid = nil, nil, nil, nil
    self.fpPlaceTight, self.fpPlaceExact = nil, nil
    local result = baseToPipe(self, ...)
    self.fpPlaceMoves = self.target
    return result
end

-- sans trajet vers la goulotte, la recherche repart derrière la machine : cette place-là est regardée aussi
local baseRearFallback = PathFinderModule.startRearFallback
function PathFinderModule:startRearFallback(...)
    local started = baseRearFallback(self, ...)
    if started then
        self.fpPlaceMoves = self.target
        if isRolling(self.pipeCombine) then
            self.fpPlaceSeen = nil
        end
    end
    return started
end

local baseUpdate = PathFinderModule.update
function PathFinderModule:update(dt)
    if self.goingToPipe and not self.fpPlaceSeen and not self.isFinished and self.startCell ~= nil and (self.delayTime or 0) <= dt and S.judges(self) then
        self.fpPlaceSeen = true
        local x, z
        if isRolling(self.pipeCombine) then
            besidePlace(self)
        else
            x, z = pipeCrop(self)
        end
        if x ~= nil then
            local ad, now = self.vehicle.ad, g_time or 0
            if ad.fpPipeCropLog == nil or now - ad.fpPipeCropLog > 6 * S.LOG_MS or now < ad.fpPipeCropLog then
                ad.fpPipeCropLog = now
                print(string.format("[AD-Strict] %s: la place sous le bras de %s est sur la culture debout (%.0f,%.0f) : pas de trajet, j'attends ici", vname(self.vehicle), vname(self.pipeCombine), x, z))
            end
            self.fpPipeInCrop = {x = x, z = z}
            self.isFinished, self.dubinsDone, self.smoothDone, self.wayPoints = true, true, true, {}
            ADScheduler:removePathfinderVehicle(self.vehicle)
            return
        end
    end
    return baseUpdate(self, dt)
end

-- pas d'autre place ni de calculs en boucle ; machine arrêtée et pleine : elle est prévenue tout de suite (EmptyHarvesterTaskStuck.lua)
local baseParkBeforeRetry = EmptyHarvesterTask.parkBeforeRetry
function EmptyHarvesterTask.parkBeforeRetry(task)
    if task.vehicle.ad.pathFinderModule.fpPipeInCrop ~= nil then
        return false
    end
    return baseParkBeforeRetry(task)
end

local baseEmptyUpdate = EmptyHarvesterTask.update
function EmptyHarvesterTask:update(dt)
    local vehicle = self.vehicle
    vehicle.ad.pathFinderModule.fpPlaceExact = self.state == EmptyHarvesterTask.STATE_PATHPLANNING
    if self.state == EmptyHarvesterTask.STATE_PATHPLANNING and vehicle.ad.pathFinderModule.fpPipeInCrop ~= nil then
        self.pathFinderFailures = math.max(self.pathFinderFailures, EmptyHarvesterTask.MAX_PATHFINDER_FAILURES - 1)
    elseif self.state == EmptyHarvesterTask.STATE_REVERSING and S.stopped(vehicle, -1) then
        self.state = EmptyHarvesterTask.STATE_WAITING -- culture derrière : assez reculé
    end
    return baseEmptyUpdate(self, dt)
end

local baseFallbacks = CatchCombinePipeTask.tryNoRouteFallbacks
function CatchCombinePipeTask:tryNoRouteFallbacks()
    local pf = self.vehicle.ad.pathFinderModule
    if pf.fpPipeInCrop ~= nil or pf.fpPlaceTight then -- la place est en cause : pas de recul pour rien
        self.infoNoPath = true
        self.retryDelay = S.RETRY_MS
        return false
    end
    return baseFallbacks(self)
end

local baseCatchUpdate = CatchCombinePipeTask.update
function CatchCombinePipeTask:update(dt)
    if self.state == CatchCombinePipeTask.STATE_REVERSING and S.stopped(self.vehicle, -1) then
        self.state = CatchCombinePipeTask.STATE_WAIT_BEFORE_FINISH
    end
    return baseCatchUpdate(self, dt)
end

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
