-- ============================================================================================================
-- FarmPilot : WaitForCallTaskNextPass.lua
-- Benne pas pleine qui attend là où elle a vidé une ARRACHEUSE, alors que la machine doit repasser à cet endroit (vidage du
-- côté pas encore récolté, dans la place dégagée) : elle repasse du côté récolté et attend là.
--
-- D'où ça vient (27/12, 1.8.4.3, OptiTraxx, champs 26-27) : vidage au point 632, la benne reste en 99,-161. Le tour suivant
-- de la machine (point 829) passe à 2 m de l'axe de la benne. La règle « elle prend un rang ici » (StrictCropModuleGuard.lua) ne
-- regarde que 150 m de plan : à 10:49 la benne recule de 6 m et cherche une place le long du bord. À 10:50 « no clean path to a
-- free spot, waiting here » : la bande à un autre stade, devant elle, comptait comme de la culture debout.
--
-- Règles :
-- - passages à venir de la machine : tout ce qui reste de fourrière, et les rangs des ROWS m qui viennent ;
-- - elle ne bouge que si l'ensemble serait à moins de TOUCH m de la carrosserie de la machine qui repasse, et une fois la machine
--   à AWAY m ;
-- - recul tout droit de ce qu'il faut (0 à BACK_MAX m), puis avance en S jusqu'à une place parallèle, à ROOM m au moins des
--   passages à venir. Tout est contrôlé : culture (zéro), obstacles, 4 m d'herbe au plus au-delà du bord ;
-- - après le recul, la suite est recalculée de sa vraie place ;
-- - rien trouvé : elle reste, nouvel essai AGAIN ms plus tard, et les règles d'avant jouent toujours ;
-- - place refusée dès la fin du vidage (machine à moins de 150 m de plan) : même recherche, avant celle le long du bord.
-- - machine arrêtée derrière elle au champ, qui lui demande de se pousser (FieldWorkTaskAskMove.lua) : même recherche, tout de
--   suite, benne vide comprise, machine de travail quelconque, et jamais en reculant vers la machine.
-- Sans demande : benne vide, moissonneuse, ensileuse inchangées. La recherche est faite par morceaux, une part à chaque image.
--
-- Branché par : WaitForCallTask:updateFieldPark, WaitForCallTask:stayParked, ADStrictCrop.inRowsAhead,
-- ADFieldPark.hasGrowingCrop. Après StrictCropModule.lua. Lignes [AD-File].
-- ============================================================================================================

local S, fpp = ADStrictCrop, FarmPilotParts ~= nil and FarmPilotParts.StrictCropModule or nil
if S == nil or fpp == nil or fpp.newTrain == nil or WaitForCallTask == nil then
    return
end

ADNextPass = {}
local N = ADNextPass

N.CHECK_MS = 3000     -- ms entre deux lectures du plan
N.AGAIN = 15000       -- ms avant un nouvel essai
N.ROWS = 600          -- m de plan regardés pour les rangs
N.NEAR = 60           -- m autour de la benne : passages gardés
N.TOUCH = 0.8         -- m entre la machine qui repasse et l'ensemble : moins = elle s'en va
N.ROOM = 1.2          -- m gardés à la nouvelle place, au moins
N.WANT = 2.0          -- m voulus
N.AWAY = 20           -- m entre la machine et l'ensemble avant de partir
N.HOLD = 25000        -- ms au plus à attendre que la machine s'éloigne, place refusée
N.ONCE = 60000        -- ms entre deux essais après une place refusée
N.ASK_MS = 2000       -- ms : demande de la machine plus vieille = finie
N.ASK_AGAIN = 5000    -- ms entre deux essais sur demande
N.ASK_TURNS = 2       -- m : la machine passe à plus que ça : pas la peine de bouger
N.BACK_STEP = 3
N.BACK_MAX = 24       -- m de recul au plus à la fois
N.BACK_LEAST = 2
N.TURNS = 3           -- reculs au plus par essai
N.BEND = 8            -- degrés entre tracteur et remorque : plus plié, pas de recul tout droit
N.RADIUS = {1.2, 1.7} -- x le plus petit rayon du tracteur
N.RADIUS_LEAST = 7
N.ANGLE_STEP = 5      -- degrés : angles du S essayés, de 10 à ANGLE_MAX
N.ANGLE_MAX = 70
N.TAILS = {6, 10, 14, 18} -- m tout droit à la fin
N.TAIL_BEND = 6       -- degrés : remorque presque droite à la fin
N.POINT = 0.5         -- m entre deux points du trajet
N.EDGE = 0.2          -- m de plus que la carrosserie sans culture
N.CLEAR = 0.3         -- m de chaque côté sans obstacle
N.ROAD = 15           -- m entre la place et un point du réseau (entrée du champ) : plus près, seulement faute de mieux
N.ROAD_COST = 60
N.GRASS = 4           -- m au-delà du bord du champ, au plus
N.GUESS_FRAME = 15    -- places regardées par image
N.GRASS_FRAME = 3     -- dont celles dont tout le sol est lu
N.TRIES = 200         -- trajets joués au plus, un par image
N.SPEED = 5           -- km/h en recul
N.TIME = 60000        -- ms par mouvement au plus
N.BLOCKED = 3000      -- ms arrêtée par un obstacle derrière

local toWorld, hasCrop = fpp.toWorld, fpp.hasCrop
local floor, sin, cos, abs, rad = math.floor, math.sin, math.cos, math.abs, math.rad

local function vname(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

local function angleDiff(a, b)
    return (a - b + math.pi) % (2 * math.pi) - math.pi
end

-- ------------------------------------------------------------------------------------------------------------
-- Les passages à venir
-- ------------------------------------------------------------------------------------------------------------
-- tronçons {ax, az, bx, bz} que la machine va encore travailler à moins de NEAR m de x, z ; demi-largeur de la machine
-- asked : tâche de la machine qui demande le passage (n'importe quel travail au champ), avec ce qu'elle a devant elle tout de suite
function N.passes(harvester, x, z, asked)
    if harvester == nil or harvester.components == nil or asked == nil and (ADRootHarvester == nil or not ADRootHarvester.isRoot(harvester)
        or ADFpHarvestSignals == nil or ADFpHarvestSignals.taskOf == nil) then
        return nil
    end
    local task = asked or ADFpHarvestSignals.taskOf(harvester)
    local wps, down = task ~= nil and task.wps or nil, task ~= nil and task.an ~= nil and task.an.down or nil
    if wps == nil or down == nil or task.harvest ~= nil and task.harvest.waiting then
        return nil -- machine arrêtée qui attend d'être vidée : la benne vient
    end
    local list, along, last, lh = {}, 0, nil, nil
    for i = math.max(1, task.idx or 1), #wps - 1 do
        local a, b = wps[i], wps[i + 1]
        along = along + MathUtil.vector2Length(b.x - a.x, b.z - a.z)
        if down[i] and (abs(a.x - x) < N.NEAR and abs(a.z - z) < N.NEAR or abs(b.x - x) < N.NEAR and abs(b.z - z) < N.NEAR)
            and (b.kind == "headland" or along < N.ROWS) then
            local h = math.atan2(b.x - a.x, b.z - a.z)
            if last ~= nil and last[3] == a.x and last[4] == a.z and abs(angleDiff(h, lh)) < 0.02 then
                last[3], last[4] = b.x, b.z -- même droite : un seul tronçon
            else
                last, lh = {a.x, a.z, b.x, b.z}, h
                list[#list + 1] = last
            end
        end
    end
    if asked ~= nil then
        local hx, _, hz = getWorldTranslation(harvester.components[1].node)
        local w = wps[math.max(1, math.min(#wps, task.idx or 1))]
        list[#list + 1] = {hx, hz, w.x, w.z}
        local band = ADMakeRoom ~= nil and ADMakeRoom.band(harvester) or nil -- manœuvre en cours
        for _, line in ipairs(band ~= nil and band.lines or {}) do
            for i = 1, #line - 1 do
                list[#list + 1] = {line[i].x, line[i].z, line[i + 1].x, line[i + 1].z}
            end
        end
    end
    local width = task.geo ~= nil and tonumber(task.geo.width) or 0
    return list, math.max(width, harvester.size ~= nil and harvester.size.width or 3) / 2
end

local function toLines(lines, x, z)
    local best, at = math.huge, nil
    for _, l in ipairs(lines) do
        local vx, vz = l[3] - l[1], l[4] - l[2]
        local l2 = vx * vx + vz * vz
        local t = l2 > 0 and math.max(0, math.min(1, ((x - l[1]) * vx + (z - l[2]) * vz) / l2)) or 0
        local dx, dz = x - l[1] - vx * t, z - l[2] - vz * t
        local d = dx * dx + dz * dz
        if d < best then
            best, at = d, l
        end
    end
    return math.sqrt(best), at
end

-- m entre la machine sur ces passages et la carrosserie posée en pose ; least : arrêté dès que c'est moins
local function gapOf(E, pose, lines, half, least)
    local best, stop = math.huge, least ~= nil and least + half or -1
    for i, p in ipairs(E.parts) do
        local b = p.box
        for _, lx in ipairs({b.cx - b.hw, b.cx, b.cx + b.hw}) do
            for k = 0, 4 do
                local x, z = toWorld(pose[i], lx, b.cz + b.hl * (k / 2 - 1))
                best = math.min(best, (toLines(lines, x, z)))
                if best < stop then
                    return best - half
                end
            end
        end
    end
    return best - half
end

-- ------------------------------------------------------------------------------------------------------------
-- Sol et obstacles
-- ------------------------------------------------------------------------------------------------------------
-- sur le champ où est la benne (un champ voisin compte comme dehors)
local function onOwnField(job, x, z)
    if not PathFinderModule.getMapOnFieldAt(x, z) then
        return false
    end
    if ADUnloaderOtherField == nil or ADUnloaderOtherField.fieldIdAt == nil then
        return true
    end
    if job.field == nil then
        local p = job.pose[1]
        job.field = ADUnloaderOtherField.fieldIdAt(p[1], p[2]) or false
    end
    return job.field == false or ADUnloaderOtherField.fieldIdAt(x, z) == job.field
end

-- m jusqu'au champ (0 : dessus), GRASS + 1 au plus ; gardé par case de 0,5 m
local function offField(job, x, z)
    local k = floor(x * 2) * 100000 + floor(z * 2)
    local d = job.off[k]
    if d ~= nil then
        return d
    end
    d = onOwnField(job, x, z) and 0 or N.GRASS + 1
    for r = 1, d > 0 and N.GRASS or 0 do
        for a = 0, 7 do
            if d > r and onOwnField(job, x + cos(a * math.pi / 4) * r, z + sin(a * math.pi / 4) * r) then
                d = r
            end
        end
    end
    job.off[k] = d
    return d
end

-- m d'herbe sous la carrosserie au plus
local function grassOf(job, pose)
    local most = 0
    for i, p in ipairs(job.E.parts) do
        local b = p.box
        for _, lz in ipairs({b.cz + b.hl, b.cz, b.cz - b.hl}) do
            for _, lx in ipairs({b.cx - b.hw, b.cx + b.hw}) do
                local x, z = toWorld(pose[i], lx, lz)
                most = math.max(most, offField(job, x, z))
            end
        end
    end
    return most
end

-- vrai : un point du réseau à moins de ROAD m de l'ensemble
local function isByRoad(job, pose)
    if job.roads == nil then
        job.roads = ADFieldPark.getWayPointsAround ~= nil and ADFieldPark.getWayPointsAround(job.pose[1][1], job.pose[1][2], N.NEAR + N.ROAD) or {}
    end
    for _, w in ipairs(job.roads) do
        for _, p in ipairs(pose) do
            if MathUtil.vector2Length(w.x - p[1], w.z - p[2]) < N.ROAD then
                return true
            end
        end
    end
    return false
end

local function isObstacle(job, pose)
    local module = job.vehicle.ad.trafficYieldModule
    for i, p in ipairs(job.E.parts) do
        local b = p.box
        local x, z = toWorld(pose[i], b.cx, b.cz)
        local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
        if module:overlapHit(x, y + 2.3, z, pose[i][3], b.hw + N.CLEAR, 1.7, b.hl) then
            return true
        end
    end
    return false
end

local function copy(pose)
    local out = {}
    for i, p in ipairs(pose) do
        out[i] = {p[1], p[2], p[3]}
    end
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- La recherche
-- ------------------------------------------------------------------------------------------------------------
-- S depuis pose (x, z, cap) : arc du côté side, arc de retour jusqu'au cap de fin, tail m tout droit
local function curve(pose, side, angle, radius, last, tail)
    local x, z, h = pose[1], pose[2], pose[3]
    local points, step = {}, N.POINT
    local function run(bend, l)
        local n = math.max(1, math.ceil(l / step))
        local d = l / n
        for _ = 1, n do
            local m = h + bend * d / 2
            x, z, h = x + sin(m) * d, z + cos(m) * d, h + bend * d
            points[#points + 1] = {x = x, z = z}
        end
    end
    run(side / radius, angle * radius)
    local back = angleDiff(last, h)
    if abs(back) > 0.001 then
        run((back > 0 and 1 or -1) / radius, abs(back) * radius)
    end
    run(0, tail)
    return points
end

-- fin de ce S, sans ses points
local function curveEnd(pose, side, angle, radius, last, tail)
    local x, z, h = pose[1], pose[2], pose[3]
    local function arc(bend) -- corde de l'arc
        local chord = 2 * radius * sin(abs(bend) / 2)
        x, z, h = x + sin(h + bend / 2) * chord, z + cos(h + bend / 2) * chord, h + bend
    end
    arc(side * angle)
    arc(angleDiff(last, h))
    return {x + sin(h) * tail, z + cos(h) * tail, h}
end

-- place de tout l'ensemble, droit, tracteur en pose
local function straightAt(E, tractor)
    local pose = {tractor}
    for i = 2, #E.parts do
        local p, par = E.parts[i], pose[E.parts[i].parent] or tractor
        if p.kind == "remorque" then
            local x, z = toWorld(par, p.hitchP[1], p.hitchP[2])
            x, z = toWorld({x, z, par[3]}, -p.hitchL[1], -p.hitchL[2])
            pose[i] = {x, z, par[3]}
        else
            local x, z = toWorld(par, p.rel[1], p.rel[2])
            pose[i] = {x, z, par[3] + p.rel[3]}
        end
    end
    return pose
end

function N.newJob(vehicle, harvester, asked)
    local E = FPClearSense ~= nil and FPClearSense.read(vehicle) or nil
    if E == nil then
        return nil
    end
    local pose = fpp.posesOf(E)
    local lines, half = N.passes(harvester, pose[1][1], pose[1][2], asked)
    if lines == nil or #lines == 0 then
        return nil
    end
    local job = {most = asked == nil and N.BACK_MAX or 0, vehicle = vehicle, harvester = harvester, E = E, pose = pose, lines = lines, half = half, off = {}, backs = {}, list = {}, tried = 0, images = 0}
    job.gap = gapOf(E, pose, lines, half)
    -- cap de fin : celui du passage le plus près, dans le sens où est la benne
    local h = pose[1][3]
    local _, l = toLines(lines, pose[1][1], pose[1][2])
    local lh = math.atan2(l[3] - l[1], l[4] - l[2])
    if abs(angleDiff(lh, h)) > math.pi / 2 then
        lh = lh + math.pi
    end
    job.last = abs(angleDiff(lh, h)) < rad(25) and lh or h
    local own = tonumber(vehicle.maxTurningRadius)
    job.radius = math.max(N.RADIUS_LEAST, own ~= nil and own > 1 and own or N.RADIUS_LEAST)
    -- 1. reculs possibles, puis toutes les fins de S
    job.guess = {}
    for _, factor in ipairs(N.RADIUS) do
        for angle = 10, N.ANGLE_MAX, N.ANGLE_STEP do
            for _, tail in ipairs(N.TAILS) do
                job.guess[#job.guess + 1] = {1, rad(angle), job.radius * factor, tail}
                job.guess[#job.guess + 1] = {-1, rad(angle), job.radius * factor, tail}
            end
        end
    end
    job.at = 1
    return job
end

-- place de l'ensemble après un recul tout droit de back m ; nil : culture, obstacle ou bord en chemin
local function backed(job, back)
    local pose = copy(job.pose)
    if back == 0 then
        return pose
    end
    for i = 2, #pose do
        if abs(angleDiff(pose[i][3], pose[1][3])) > rad(N.BEND) then
            return nil
        end
    end
    local T = fpp.newTrain(job.E, copy(job.pose))
    local lh = pose[#pose][3]
    for i, p in ipairs(pose) do
        T.pose[i][1], T.pose[i][2] = p[1] - sin(lh) * back, p[2] - cos(lh) * back
    end
    if T.touched(-N.EDGE) ~= nil or grassOf(job, T.pose) > math.max(1, grassOf(job, job.pose)) or isObstacle(job, T.pose) then
        return nil
    end
    return copy(T.pose)
end

-- le trajet joué avec sa remorque : place de fin ; nil : refusé
local function play(job, from, points)
    local T = fpp.newTrain(job.E, copy(from))
    local rear, most = job.E.parts[1].rear, math.max(1, grassOf(job, from))
    for i, q in ipairs(points) do
        local ax, az = toWorld(T.pose[1], 0, rear)
        T.pose[1] = {q.x, q.z, math.atan2(q.x - ax, q.z - az)}
        T.follow()
        if i % 2 == 0 or i == #points then
            if T.touched(-N.EDGE) ~= nil or grassOf(job, T.pose) > math.max(most, N.GRASS) then
                return nil
            end
            if (i % 4 == 0 or i == #points) and isObstacle(job, T.pose) then
                return nil
            end
        end
    end
    for i = 2, T.n do
        if abs(angleDiff(T.pose[i][3], T.pose[1][3])) > rad(N.TAIL_BEND) and job.E.parts[i].kind == "remorque" then
            return nil
        end
    end
    local gap = gapOf(job.E, T.pose, job.lines, job.half)
    return gap >= N.ROOM and T.pose or nil, gap
end

-- une part du travail ; "encore", "trouve" (job.best), "rien"
function N.step(job)
    job.images = job.images + 1
    if job.sorted == nil then
        -- un recul après l'autre
        local back = (#job.backs) * N.BACK_STEP
        if job.from == nil then
            local pose = back <= job.most and backed(job, back) or nil
            if pose == nil then
                table.sort(job.list, function(a, b) return a.cost < b.cost end)
                job.sorted = 0
                return "encore"
            end
            job.from, job.at = pose, 1
            job.backs[#job.backs + 1] = pose
            return "encore"
        end
        local read = 0
        for _ = 1, N.GUESS_FRAME do
            local g = job.guess[job.at]
            if g == nil then
                job.from = nil
                return "encore"
            end
            job.at = job.at + 1
            local start = job.from[1]
            local pose = straightAt(job.E, curveEnd(start, g[1], g[2], g[3], job.last, g[4]))
            local gap = gapOf(job.E, pose, job.lines, job.half, N.ROOM)
            if gap >= N.ROOM then
                read = read + 1
                local grass = grassOf(job, pose)
                if grass <= N.GRASS then
                    back = (#job.backs - 1) * N.BACK_STEP
                    job.list[#job.list + 1] = {back = back, from = job.from, g = g, gap = gap, grass = grass,
                        cost = math.max(0, N.WANT - gap) * 15 + grass * 6 + back * 1.5 + (g[2] * g[3] * 2 + g[4]) * 0.5 + math.deg(g[2]) * 0.1
                            + (isByRoad(job, pose) and N.ROAD_COST or 0)}
                end
                if read >= N.GRASS_FRAME then
                    return "encore"
                end
            end
        end
        return "encore"
    end
    job.sorted = job.sorted + 1
    local c = job.list[job.sorted]
    if c == nil or job.sorted > N.TRIES then
        return "rien"
    end
    local points = curve(c.from[1], c.g[1], c.g[2], c.g[3], job.last, c.g[4])
    local pose, gap = play(job, c.from, points)
    if pose == nil then
        return "encore"
    end
    for _, p in ipairs(points) do
        p.y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, p.x, 1, p.z)
    end
    c.points, c.pose, c.gap = points, pose, gap
    job.best = c
    return "trouve"
end

-- ------------------------------------------------------------------------------------------------------------
-- Déroulé
-- ------------------------------------------------------------------------------------------------------------
local function machineGap(vehicle, harvester)
    local hx, _, hz = getWorldTranslation(harvester.components[1].node)
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local dx, dz = ADTrafficYieldModule.getDirection(vehicle)
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local t = math.max(-rear, math.min(front, (hx - x) * dx + (hz - z) * dz))
    return MathUtil.vector2Length(hx - x - dx * t, hz - z - dz * t) - (harvester.size ~= nil and harvester.size.length or 10) / 2
end

-- la benne est-elle dans un passage à venir ? m d'écart avec la machine qui y passera
function N.gapHere(vehicle, harvester, asked)
    local E = FPClearSense ~= nil and FPClearSense.read(vehicle) or nil
    if E == nil then
        return nil
    end
    local pose = fpp.posesOf(E)
    local lines, half = N.passes(harvester, pose[1][1], pose[1][2], asked)
    if lines == nil or #lines == 0 then
        return nil
    end
    return gapOf(E, pose, lines, half)
end

local function stop(task, dt)
    task.vehicle.ad.specialDrivingModule:stopVehicle()
    task.vehicle.ad.specialDrivingModule:update(dt)
end

local function begin(task, f)
    f.job = N.newJob(task.vehicle, f.harvester, f.asked)
    f.phase, f.ms = "calcul", 0
    return f.job ~= nil
end

local function finish(task, f, text)
    print(string.format("[AD-File] %s: %s", vname(task.vehicle), text))
    task.fpNext = nil
    task.fpNextAt = (g_time or 0) + N.AGAIN
    if task.fpStay then
        task.state = WaitForCallTask.STATE_WAITING
    elseif f.phase ~= "calcul" or f.turns > 0 then -- place refusée et l'ensemble a bougé : la recherche habituelle repart d'ici
        task.state = WaitForCallTask.STATE_CHECK
        task.checkTimer = AutoDriveTON:new()
        task.search = nil
    end
end

local function setState(task, f, state)
    task.state, f.state = state, state
end

-- la recherche habituelle repart, arrêté
local function toCheck(task)
    task.fpRoom, task.search = nil, nil
    task.state = WaitForCallTask.STATE_CHECK
    task.checkTimer = AutoDriveTON:new()
end

-- demande de la machine en cours : {by = machine, task = sa tâche, t = heure}
local function askOf(task)
    local ask, now = task.fpNextAsk, g_time or 0
    if ask ~= nil and (now < ask.t or now - ask.t > N.ASK_MS or ask.by.components == nil) then
        task.fpNextAsk, ask = nil, nil
    end
    return ask
end

-- demande de la machine harvester (sa tâche de travail fieldTask), arrêtée par cette benne au champ. Vrai : la benne s'en occupe
function N.ask(vehicle, harvester, fieldTask)
    local ad = vehicle ~= nil and vehicle.ad or nil
    local task = ad ~= nil and ad.stateModule ~= nil and ad.stateModule:isActive() and ad.taskModule ~= nil and ad.taskModule.activeTask or nil
    if task == nil or task.updateFieldPark == nil or task.state == nil or task.fpNextError then
        return false
    end
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    if not PathFinderModule.getMapOnFieldAt(x, z) then
        return false -- au champ seulement
    end
    local hx, _, hz = getWorldTranslation(harvester.components[1].node)
    local dx, dz = ADTrafficYieldModule.getDirection(vehicle)
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local along = (hx - x) * dx + (hz - z) * dz
    if along > front then
        return false -- machine devant son nez : elle recule comme avant
    end
    task.fpNextAsk = {by = harvester, task = fieldTask, t = g_time or 0, behind = along < -rear}
    return true, task.fpNext ~= nil and task.fpNext.asked ~= nil and task.fpNext.phase ~= "calcul"
end

-- début sur demande ; vrai : la benne s'en occupe
local function startAsked(task, ask, dt)
    local vehicle, now = task.vehicle, g_time or 0
    local st = task.state
    if st == WaitForCallTask.STATE_DRIVING or st == WaitForCallTask.STATE_TO_ENTRANCE or st == WaitForCallTask.STATE_VERGE then
        return false -- déjà en route
    end
    -- jamais de recul vers la machine
    if st == WaitForCallTask.STATE_BACKING_OFF or task.fpRoom ~= nil then
        if not ask.behind then
            return false -- machine à côté : ce recul la libère
        end
        toCheck(task)
    end
    if ask.behind then
        task.fpRoomAt = now + N.ASK_AGAIN
    end
    if task.fpNextAskAt ~= nil and now >= task.fpNextAskAt - N.ASK_AGAIN and now < task.fpNextAskAt then
        return false
    end
    task.fpNextAskAt = now + N.ASK_AGAIN
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local gap = N.gapHere(vehicle, ask.by, ask.task)
    if gap == nil or gap >= N.ASK_TURNS then
        return false
    end
    local f = {harvester = ask.by, asked = ask.task, behind = ask.behind, before = vehicle.ad.fpMakeWay, turns = 0, gap = gap, state = task.state}
    if not begin(task, f) then
        return false
    end
    print(string.format("[AD-File] %s: %s est arretee derriere moi et me demande de me pousser (%.0f,%.0f) : j'avance du cote recolte", vname(vehicle), vname(ask.by), x, z))
    vehicle.ad.fpMakeWay = {t = now, x = x, z = z, by = ask.by, away = true} -- FieldWorkTaskMakeWay.lua : pas de recul demandé en plus
    task.fpNext, task.fpNextRefused = f, nil
    return true
end

-- machine en demi-tour à moins de TURN_KEEP_AWAY m : la benne en route s'arrête, comme keepAwayFromTurn
-- (WaitForCallTaskFieldPark.lua), sauf si elle est elle-même dans cette manœuvre : elle continue d'en sortir
local function turnsNear(task, f)
    if AutoDrive.getIsCPTurning == nil or not AutoDrive:getIsCPTurning(f.harvester) then
        f.turnSaid = nil
        return false
    end
    local x, _, z = ADTrafficYieldModule.getPosition(task.vehicle)
    local hx, _, hz = getWorldTranslation(f.harvester.components[1].node)
    local d = MathUtil.vector2Length(hx - x, hz - z)
    if d >= WaitForCallTask.TURN_KEEP_AWAY then
        return false
    end
    local _, inside = ADMakeRoom.inside(task.vehicle, f.harvester)
    if inside then
        return false
    end
    if not f.turnSaid then
        f.turnSaid = true
        print(string.format("[AD-File] %s: %s fait demi-tour a %.0f m : je m'arrete le temps qu'elle finisse", vname(task.vehicle), vname(f.harvester), d))
    end
    return true
end

-- vrai : la benne se déplace ou cherche (le reste de l'attente ne tourne pas)
function N.update(task, dt)
    local vehicle, now = task.vehicle, g_time or 0
    local f, ask = task.fpNext, askOf(task)
    if f ~= nil and f.asked == nil and ask ~= nil then -- la machine est arrivée pendant ce temps
        if f.phase == "avance" then
            f.asked = ask.task
        else
            task.fpNext, f = nil, nil
        end
    end
    if f == nil and ask ~= nil then
        if not startAsked(task, ask, dt) then
            return false
        end
        f = task.fpNext
    elseif f == nil then
        local waiting = task.fpStay and task.state == WaitForCallTask.STATE_WAITING
        local refused = task.fpNextRefused ~= nil and (task.state == WaitForCallTask.STATE_CHECK or task.state == WaitForCallTask.STATE_SEARCHING)
        if not waiting and not refused then
            task.fpNextRefused = nil
            return false
        elseif waiting and task.fpNextAt ~= nil and now < task.fpNextAt then
            return false
        end
        task.fpNextAt = now + N.CHECK_MS
        local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
        local harvester = ADFieldPark.findHarvester(vehicle, x, z)
        if harvester == nil or harvester.components == nil then
            task.fpNextRefused, task.fpMachineHere = nil, nil
            return false
        end
        local near = machineGap(vehicle, harvester) < N.AWAY
        task.fpMachineHere = task.fpMachineHere and near or nil -- partie : elle n'attend plus que l'appel
        if refused and near and now - task.fpNextRefused < N.HOLD then
            stop(task, dt)
            return true
        end
        task.fpNextRefused = nil
        local gap = N.gapHere(vehicle, harvester)
        if gap == nil or gap >= N.TOUCH or near then
            return false
        end
        f = {harvester = harvester, turns = 0, gap = gap, state = task.state}
        if not begin(task, f) then
            return false
        end
        print(string.format("[AD-File] %s: %s doit repasser ici (%.0f,%.0f), a %.1f m de moi : je repasse du cote recolte", vname(vehicle), vname(harvester), x, z, math.max(0, gap)))
        task.fpNext = f
    end
    if task.state ~= f.state then -- la machine lui a demandé de reculer, ou elle est appelée
        task.fpNext = nil
        return false
    end
    if f.phase ~= "calcul" and f.asked == nil and turnsNear(task, f) then
        stop(task, dt)
        return true
    end
    f.ms = f.ms + dt
    if f.phase == "calcul" then
        stop(task, dt)
        local what
        fpp.within(vehicle, function() what = N.step(f.job) end)
        if what == "encore" then
            return true
        end
        local job = f.job
        f.job = nil
        if what == "rien" and f.asked ~= nil then
            local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
            -- derrière, à son seuil : la demande suivante la fait partir vider ; à côté : le recul déjà demandé compte toujours
            vehicle.ad.fpMakeWay = f.behind and {t = now, x = x, z = z, by = f.harvester} or f.before
            task.fpNext = nil
            print(string.format("[AD-File] %s: pas de place ou me pousser pour %s (%d places vues, %d images), nouvel essai dans %d s", vname(vehicle),
                vname(f.harvester), #job.list, job.images, N.ASK_AGAIN / 1000))
            return true
        elseif what == "rien" then
            finish(task, f, string.format("pas de place trouvee du cote recolte (%d places vues, recul de %d m possible, %d images) : je reste ici, nouvel essai dans %d s",
                #job.list, math.max(0, #job.backs - 1) * N.BACK_STEP, job.images, N.AGAIN / 1000))
            return true
        end
        f.best = job.best
        local e = f.best.pose[1]
        print(string.format("[AD-File] %s: place du cote recolte en %.0f,%.0f, a %.1f m du passage de %s (recul %d m, puis %.0f m en avant, %d images)",
            vname(vehicle), e[1], e[2], f.best.gap, vname(f.harvester), f.best.back, #f.best.points * N.POINT, job.images))
        ADFieldPark.setParked(vehicle, nil)
        task.parkedSpot = nil
        f.ms = 0
        f.x, _, f.z = ADTrafficYieldModule.getPosition(vehicle)
        if f.best.back >= N.BACK_LEAST and f.turns < N.TURNS then
            f.turns, f.phase, f.blocked = f.turns + 1, "recul", 0
            setState(task, f, WaitForCallTask.STATE_BACKING_OFF)
            local last, lx, ly, lz, dx, dz = CatchCombinePipeTask.getClearBackRear({vehicle = vehicle, getTrainUnits = CatchCombinePipeTask.getTrainUnits})
            f.target = {x = lx - dx * 100, y = ly, z = lz - dz * 100}
        elseif f.best.back < N.BACK_LEAST then
            f.phase = "avance"
            setState(task, f, WaitForCallTask.STATE_DRIVING)
            vehicle.ad.drivePathModule:setWayPoints(f.best.points)
        else
            finish(task, f, string.format("toujours pas de place sans reculer apres %d reculs : je reste ici", f.turns))
        end
        return true
    elseif f.phase == "recul" then
        local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
        local moved = MathUtil.vector2Length(x - f.x, z - f.z)
        f.blocked = vehicle.ad.collisionDetectionModule:checkReverseCollision() and f.blocked + dt or 0
        if moved >= f.best.back or f.blocked > N.BLOCKED or f.ms > N.TIME or S.stopped(vehicle, -1) then
            stop(task, dt)
            if (vehicle.lastSpeedReal or 0) < 0.0002 or f.ms > N.TIME then
                if not begin(task, f) then
                    finish(task, f, string.format("recule de %.1f m, plus rien a liberer ici", moved))
                end
            end
            return true
        end
        local sdm = vehicle.ad.specialDrivingModule
        sdm.motorShouldNotBeStopped = false
        sdm.reverseTarget = f.target
        sdm:driveReverse(dt, N.SPEED, 1, vehicle.ad.trailerModule:canBeHandledInReverse())
        return true
    end
    -- avance
    if f.ms > N.TIME * 2 and not vehicle.ad.drivePathModule:isTargetReached() then
        print(string.format("[AD-File] %s: pas arrivee a la place du cote recolte apres %.0f s : je cherche a nouveau d'ici", vname(vehicle), f.ms / 1000))
        task.fpNext, task.fpStay = nil, nil
        toCheck(task)
        stop(task, dt)
        return true
    elseif vehicle.ad.drivePathModule:isTargetReached() then
        local x, y, z = ADTrafficYieldModule.getPosition(vehicle)
        local dx, dz = ADTrafficYieldModule.getDirection(vehicle)
        local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
        local middle = (front - rear) / 2
        task.parkedSpot = {x = x, y = y, z = z, dirX = dx, dirZ = dz, cx = x + dx * middle, cz = z + dz * middle, halfL = (front + rear) / 2 + 0.5, harvester = f.harvester}
        ADFieldPark.setParked(vehicle, task.parkedSpot, false)
        vehicle.ad.fpNextSpot = {x = x, z = z}
        local gap = N.gapHere(vehicle, f.harvester, f.asked)
        task.fpStay, task.fpMachineHere = true, nil
        finish(task, f, string.format("garee du cote recolte en %.0f,%.0f%s, j'attends l'appel de %s", x, z,
            gap ~= nil and string.format(", %s passera a %.1f m", vname(f.harvester), gap) or "", vname(f.harvester)))
        stop(task, dt)
    else
        vehicle.ad.drivePathModule:update(dt)
    end
    return true
end

local baseUpdateFieldPark = WaitForCallTask.updateFieldPark
function WaitForCallTask:updateFieldPark(dt)
    if not self.fpNextError then
        local ok, busy = pcall(N.update, self, dt)
        if not ok then
            -- une erreur est écrite au journal une fois, la suite habituelle continue
            self.fpNextError, self.fpNext = true, nil
            print(string.format("[AD-File] %s: passage du cote recolte pas fait (%s)", vname(self.vehicle), tostring(busy)))
            if self.state == WaitForCallTask.STATE_BACKING_OFF or self.state == WaitForCallTask.STATE_DRIVING then
                self.state = WaitForCallTask.STATE_WAITING
            end
        elseif busy then
            return
        end
    end
    return baseUpdateFieldPark(self, dt)
end

-- place refusée à la fin du vidage : le côté récolté d'abord
local baseStayParked = WaitForCallTask.stayParked
function WaitForCallTask:stayParked(module)
    local stays = baseStayParked(self, module)
    local now, ad = g_time or 0, self.vehicle.ad
    local x, _, z = ADTrafficYieldModule.getPosition(self.vehicle)
    local harvester = not stays and self.loaded and ADFieldPark.findHarvester(self.vehicle, x, z) or nil
    if harvester ~= nil and N.gapHere(self.vehicle, harvester) ~= nil and (ad.fpNextOnce == nil or now < ad.fpNextOnce or now - ad.fpNextOnce > N.ONCE) then
        ad.fpNextOnce = now
        self.fpNextRefused = now
    end
    return stays
end

-- places et trajets de stationnement (FieldParkModule*.lua) : bande à un autre stade comptée comme récoltée pour une benne,
-- comme sur la carte des passages (PathFinderModuleOtherStage.lua). Sans ça, à 10:50 : « crop at x=101 z=-165 », aucun trajet
local baseGrowing = ADFieldPark.hasGrowingCrop
function ADFieldPark.hasGrowingCrop(x, z)
    local crop, fruit = baseGrowing(x, z)
    if crop and ADOtherStage ~= nil and ADOtherStage.active and ADOtherStage.isHarvested(x, z) then
        return false
    end
    return crop, fruit
end

-- garée là exprès : l'écart exact avec la machine compte, pas la bande large des rangs à venir
local baseInRows = S.inRowsAhead
function S.inRowsAhead(vehicle, harvester)
    local spot = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpNextSpot or nil
    if spot ~= nil then
        local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
        if MathUtil.vector2Length(x - spot.x, z - spot.z) < 1.5 then
            local ok, gap = pcall(N.gapHere, vehicle, harvester)
            if ok and (gap == nil or gap >= N.TOUCH) then
                return false
            end
        else
            vehicle.ad.fpNextSpot = nil
        end
    end
    return baseInRows(vehicle, harvester)
end
