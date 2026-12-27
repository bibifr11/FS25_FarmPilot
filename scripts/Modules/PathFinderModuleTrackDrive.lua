-- ============================================================================================================
-- FarmPilot : PathFinderModuleTrackDrive.lua
-- [FP-DEBUT benne-virage-sur-la-carte]
-- Trajet de la benne vers la goulotte sur le sol récolté, avec la vraie place du tracteur et de sa remorque.
-- Table globale ADTrackDrive.
--
-- Avant : la carte des passages (PathFinderModuleTrackMap.lua) ne sait que sauter d'un point à l'autre, en biais d'au
-- plus 30°. Au coin d'une bande étroite aucun saut ne passe : « aucun passage propre », puis la grille, refusée aussi.
--
-- Règle (seulement quand la carte n'a rien donné, cible trop proche comprise, benne vers la goulotte d'une arracheuse ou d'une moissonneuse, culture
-- sur Strict) :
-- 1. distance de chaque case de 1 m libre (sol du champ sans culture debout) jusqu'à l'approche de la goulotte ; rien ne
--    relie la benne à la machine : dit au journal, pas de calcul pour rien ;
-- 2. l'ensemble avance par pas de STEP m, roues droites, à moitié ou à fond, remorque tirée par son attelage, en suivant ces
--    distances ; un pas est refusé si la carrosserie touche la culture debout, un autre champ, un obstacle, une zone évitée,
--    ou si elle dépasse le bord du champ de plus de GRASS m ;
-- 3. fin droite dans l'axe de la goulotte. Le contrôle Strict du trajet entier (StrictCropModule.lua) reste le dernier mot.
-- Étalé sur les images avec le temps de la carte des passages (ADTrackMap.stepEnd). Raté : la grille, comme avant, et le même
-- calcul n'est pas refait avant AGAIN_MS.
--
-- Chargé après StrictCropModule.lua (registerModes.lua). Logs [AD-Fin].
-- ============================================================================================================
ADTrackDrive = {}
local D = ADTrackDrive
D.STEP = 2.25            -- m par pas
D.GRASS = 4             -- m : carrosserie sur l'herbe au-delà du bord du champ, au plus, sans obstacle
D.NEAR_START = 20       -- m autour du départ : herbe de l'entrée permise
D.APPROACH = {9, 11, 7, 13} -- m avant la place : là où mènent les distances, le premier sur un sol libre
D.STRAIGHT_MIN, D.STRAIGHT_MAX = 6, 20 -- m avant la place : elle s'aligne entre les deux
D.GOAL_SIDE = 0.08      -- m d'écart de l'axe permis par m restant
D.GOAL_ANGLE = 1.2      -- deg d'écart de cap permis par m restant (12 au plus)
D.MIN_WAY = 18          -- m jusqu'à la place : plus court, la grille comme avant
D.MAX_STATES = 6000     -- positions essayées au plus
D.WEIGHT = 1.8          -- poids de la distance restante (cherche d'abord vers la machine)
D.RADIUS_MARGIN = 1.15  -- rayon pris : le plus petit du tracteur, plus cette marge
D.CLEAR = 0.3           -- m gardés de chaque côté de la carrosserie avec un obstacle
D.GRASS_COST = 3        -- m comptés en plus par m roulé, milieu du tracteur sur l'herbe : le moins possible
D.ROOM = {0.8, 0.4}     -- m de plus que la carrosserie : permis, mais le trajet s'en écarte s'il peut
D.FIRM = 0.3            -- m de plus que la carrosserie, exigés d'abord : le tracteur ne suit pas le trait au cm près
D.FIRM_MORE = 0.1       -- m exigés en plus après chaque trajet refusé par le contrôle Strict
D.ROOM_COST = 1.5       -- m comptés en plus par m roulé avec moins de place, pour chaque valeur de ROOM
D.SWING_COST = 0.4      -- m comptés quand les roues changent de côté (trajet sans zigzag)
D.AVOID_COST = 12       -- m comptés en plus par pas à l'endroit d'un trajet refusé par le contrôle Strict
D.TIGHT = 0.4           -- part comptée en plus dans les distances, pour chaque côté pas libre à 2 m (milieu de la bande)
D.MAX_FLOW = 40000      -- cases de 1 m au plus
D.AGAIN_MS = 20000      -- ms avant de refaire un calcul raté, même départ et même arrivée
D.KEEP_MS = 60000       -- ms : distances et lectures gardées pour refaire un trajet refusé
D.WALL = 15             -- m de chaque côté : ligne pas franchie devant l'approche (arrivée par derrière) et derrière la benne
D.MACHINE_SIDE = 1.6    -- m gardés autour de la machine

local fpp = FarmPilotParts.StrictCropModule
local S, within, hasCrop, toWorld, newTrain, posesOf = fpp.S, fpp.within, fpp.hasCrop, fpp.toWorld, fpp.newTrain, fpp.posesOf

-- ------------------------------------------------------------------------------------------------------------
-- Liste ouverte (tas binaire)
-- ------------------------------------------------------------------------------------------------------------
local function push(heap, f, v)
    local k = #heap + 1
    heap[k] = {f, v}
    while k > 1 do
        local up = math.floor(k / 2)
        if heap[up][1] <= heap[k][1] then
            break
        end
        heap[up], heap[k] = heap[k], heap[up]
        k = up
    end
end

local function pop(heap)
    local top, n = heap[1], #heap
    heap[1] = heap[n]
    heap[n] = nil
    n = n - 1
    local k = 1
    while true do
        local l, r, m = k * 2, k * 2 + 1, k
        if l <= n and heap[l][1] < heap[m][1] then m = l end
        if r <= n and heap[r][1] < heap[m][1] then m = r end
        if m == k then
            return top[1], top[2]
        end
        heap[m], heap[k] = heap[k], heap[m]
        k = m
    end
end

local function key(ix, iz)
    return (ix + 50000) * 100000 + iz + 50000
end

local function angleDiff(a, b)
    return math.abs((a - b + math.pi) % (2 * math.pi) - math.pi)
end

-- ------------------------------------------------------------------------------------------------------------
-- Sol
-- ------------------------------------------------------------------------------------------------------------
-- m du sol de champ le plus proche (0 : dessus), GRASS + 0.5 au plus
local function offField(job, x, z)
    if PathFinderModule.getMapOnFieldAt(x, z) then
        return 0
    end
    local k = key(math.floor(x * 2), math.floor(z * 2))
    local d = job.off[k]
    if d == nil then
        d = D.GRASS + 0.5
        for r = 0.5, D.GRASS, 0.5 do
            for a = 0, 7 do
                if PathFinderModule.getMapOnFieldAt(x + math.cos(a * math.pi / 4) * r, z + math.sin(a * math.pi / 4) * r) then
                    d = r
                    break
                end
            end
            if d == r then
                break
            end
        end
        job.off[k] = d
    end
    return d
end

local function nearStart(job, x, z)
    return MathUtil.vector2Length(x - job.sx, z - job.sz) < D.NEAR_START or job.nearRoad ~= nil and job.nearRoad(x, z)
end

local function groundOk(job, x, z)
    if PathFinderModule.getMapOnFieldAt(x, z) then
        return job.pf:isFieldPositionAllowed(x, z, true)
    end
    return nearStart(job, x, z) or offField(job, x, z) <= D.GRASS
end

-- case de 1 m où le milieu du tracteur peut être
local function cellFree(job, ix, iz)
    local k = key(ix, iz)
    local v = job.cells[k]
    if v == nil then
        v = not hasCrop(ix, iz) and groundOk(job, ix, iz)
        for _, w in ipairs(job.walls) do
            local dx, dz = ix - w.x, iz - w.z
            local along = dx * w.dx + dz * w.dz
            v = v and not (along > 0 and along < 3 and math.abs(dx * w.dz - dz * w.dx) < D.WALL)
        end
        if v and job.machine ~= nil then
            -- vu de dessus : sur un dévers, le repère de la machine penche et décalerait tout de plusieurs mètres
            local m = job.machinePose
            local dx, dz = ix - m.x, iz - m.z
            v = math.abs(dx * m.dz - dz * m.dx) > job.machineWidth or math.abs(dx * m.dx + dz * m.dz) > job.machineLength
        end
        v = v and (job.blockedAt == nil or not job.blockedAt(ix, iz)) -- sortie du champ : obstacles (PathFinderModuleTrackExit.lua)
        job.cells[k] = v
    end
    return v
end

-- ------------------------------------------------------------------------------------------------------------
-- 1. Distances sur le sol récolté
-- ------------------------------------------------------------------------------------------------------------
local AROUND = {{1, 0, 1}, {-1, 0, 1}, {0, 1, 1}, {0, -1, 1}, {1, 1, 1.414}, {1, -1, 1.414}, {-1, 1, 1.414}, {-1, -1, 1.414}}

local function flowStep(job)
    local d, c = pop(job.flowHeap)
    local k = key(c[1], c[2])
    if d > job.flow[k] then
        return
    end
    job.flowCount = job.flowCount + 1
    -- la case la plus près de la benne : c'est là que la bande récoltée s'arrête si rien ne les relie
    local toStart = MathUtil.vector2Length(c[1] - job.sx, c[2] - job.sz)
    if toStart < job.flowNear then
        job.flowNear, job.flowX, job.flowZ = toStart, c[1], c[2]
    end
    for _, a in ipairs(AROUND) do
        local ix, iz = c[1] + a[1], c[2] + a[2]
        if cellFree(job, ix, iz) then
            local n = key(ix, iz)
            local more = PathFinderModule.getMapOnFieldAt(ix, iz) and 0 or job.grassCost or D.GRASS_COST
            for t = 1, 4 do
                more = more + (cellFree(job, ix + AROUND[t][1] * 2, iz + AROUND[t][2] * 2) and 0 or D.TIGHT)
            end
            local nd = d + a[3] * (1 + more)
            if job.flow[n] == nil or nd < job.flow[n] then
                job.flow[n] = nd
                push(job.flowHeap, nd, {ix, iz})
            end
        end
    end
end

-- m restants depuis x, z ; nil : loin de tout sol libre relié à la machine
local function remaining(job, x, z)
    local ix, iz = math.floor(x + 0.5), math.floor(z + 0.5)
    for _, r in ipairs({1, 3}) do
        local best = nil
        for i = -r, r do
            for j = -r, r do
                local v = job.flow[key(ix + i, iz + j)]
                if v ~= nil then
                    v = v + math.sqrt(i * i + j * j) * 1.2
                    best = best ~= nil and math.min(best, v) or v
                end
            end
        end
        if best ~= nil then
            return best
        end
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- 2. L'ensemble avance
-- ------------------------------------------------------------------------------------------------------------
-- carrosserie sur un sol permis (les points de S.sweep : coins et essieu de chaque élément)
local function bodyOk(job, pose)
    for i, p in ipairs(job.E.parts) do
        local b = p.box
        for _, lz in ipairs({b.cz + b.hl, b.cz, b.cz - b.hl}) do
            for _, lx in ipairs({b.cx - b.hw, b.cx + b.hw}) do
                local x, z = toWorld(pose[i], lx, lz)
                if not groundOk(job, x, z) then
                    return false
                end
            end
        end
    end
    return true
end

-- aucun obstacle à la place de chaque élément (vraie largeur, CLEAR m de chaque côté), ni zone évitée ; la machine à vider
-- ne compte pas : son bras est au-dessus de la benne, sa place est déjà exclue (cellFree)
local function free(job, pose)
    local pf = job.pf
    local height = pf.vehicleMinHeight / 2
    pf.fpPassMachine = job.machine
    pf.collisionhits = 0
    local hit = false
    for i, p in ipairs(job.E.parts) do
        local b, h = p.box, pose[i][3]
        local x, z = toWorld(pose[i], b.cx, b.cz)
        local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
        overlapBox(x, y + height, z, 0, h, 0, b.hw + D.CLEAR, height, b.hl, "collisionTestCallback", pf, pf.mask, true, true, true, true)
        if pf.collisionhits > 0 or pf:boxHitsBlockedZone(x, z, h, b.hw + D.CLEAR, b.hl) then
            hit = true
            break
        end
    end
    pf.fpPassMachine = nil
    if hit then
        job.hits = job.hits + 1
    end
    return not hit
end

local baseCollision = PathFinderModule.collisionTestCallback
function PathFinderModule:collisionTestCallback(transformId, ...)
    if self.fpPassMachine ~= nil and transformId ~= 0 then
        local object = g_currentMission:getNodeObject(transformId)
        if object ~= nil and object.rootVehicle ~= nil and object.rootVehicle == (self.fpPassMachine.rootVehicle or self.fpPassMachine) then
            return true
        end
    end
    return baseCollision(self, transformId, ...)
end

-- tracteur déplacé de l m avec la courbure bend, remorque derrière ; false : refusé
local function advance(job, pose, bend, l)
    local T, rear = job.train, job.E.parts[1].rear
    local live = T.pose
    for i = 1, T.n do
        live[i] = pose[i]
    end
    local n = math.max(1, math.ceil(l / 0.75))
    local d, near = l / n, 0
    local mids = {}
    for _ = 1, n do
        local ax, az = toWorld(live[1], 0, rear)
        local h = live[1][3] + bend * d
        local m = h - bend * d / 2
        ax, az = ax + math.sin(m) * d, az + math.cos(m) * d
        local x, z = toWorld({ax, az, h}, 0, -rear)
        live[1] = {x, z, h}
        T.follow()
        -- la plus grande marge d'abord : libre avec elle, les autres le sont aussi
        if T.touched(-math.max(D.ROOM[1], job.firm)) ~= nil then
            if T.touched(-job.firm) ~= nil then
                return nil
            end
            for _, more in ipairs(D.ROOM) do
                if T.touched(-more) == nil then
                    break
                end
                near = near + 1
            end
        end
        mids[#mids + 1] = {x = x, z = z}
    end
    if not bodyOk(job, live) then
        return nil
    end
    if not free(job, live) or job.pf:checkSlopeAngle(pose[1][1], pose[1][2], live[1][1], live[1][2]) then
        return nil
    end
    local out = {}
    for i = 1, T.n do
        out[i] = live[i]
    end
    return out, mids, near / n
end

local function stateKey(pose)
    local t = pose[1]
    local turn = pose[2] ~= nil and math.floor(((t[3] - pose[2][3] + math.pi) % (2 * math.pi) - math.pi) / 0.15 + 0.5) or 0
    return string.format("%d_%d_%d_%d", math.floor(t[1] / 0.8), math.floor(t[2] / 0.8), math.floor((t[3] % (2 * math.pi)) / 0.13), turn)
end

-- ------------------------------------------------------------------------------------------------------------
-- 3. Fin droite dans l'axe de la goulotte
-- ------------------------------------------------------------------------------------------------------------
-- écart à l'axe de la place : m avant elle, m de côté
local function toPlace(job, p)
    local dx, dz = job.tx - p[1], job.tz - p[2]
    return dx * job.dir.x + dz * job.dir.z, dx * job.dir.z - dz * job.dir.x
end

-- courbe douce de l'état jusqu'à la place, contrôlée comme le reste ; nil : pas encore dans l'axe, ou refusée
local function finish(job, state)
    local p, v = state.pose[1], job.dir
    local l, side = toPlace(job, p)
    if l < D.STRAIGHT_MIN or l > D.STRAIGHT_MAX or math.abs(side) > l * D.GOAL_SIDE or angleDiff(p[3], job.gh) > math.rad(math.min(12, l * D.GOAL_ANGLE)) then
        return nil
    end
    local ux, uz = math.sin(p[3]) * l, math.cos(p[3]) * l
    local points, n = {}, math.max(2, math.ceil(l))
    for k = 1, n do
        local t = k / n
        local a, b, c, d = 2 * t ^ 3 - 3 * t ^ 2 + 1, t ^ 3 - 2 * t ^ 2 + t, -2 * t ^ 3 + 3 * t ^ 2, t ^ 3 - t ^ 2
        points[k] = {x = a * p[1] + b * ux + c * job.tx + d * v.x * l, z = a * p[2] + b * uz + c * job.tz + d * v.z * l}
    end
    local T, rear = job.train, job.E.parts[1].rear
    for i = 1, T.n do
        T.pose[i] = state.pose[i]
    end
    for _, q in ipairs(points) do
        local ax, az = toWorld(T.pose[1], 0, rear)
        T.pose[1] = {q.x, q.z, math.atan2(q.x - ax, q.z - az)}
        T.follow()
        if T.touched() ~= nil or not bodyOk(job, T.pose) or not free(job, T.pose) then
            return nil
        end
    end
    return points
end

local function routeTo(job, state, tail)
    local chain = {}
    while state ~= nil do
        table.insert(chain, 1, state)
        state = state.from
    end
    local route = {fpToPlace = true}
    local function add(x, z)
        route[#route + 1] = {x = x, y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z), z = z, fpTrack = true}
    end
    add(job.sx, job.sz)
    for _, s in ipairs(chain) do
        for _, m in ipairs(s.mids or {}) do
            add(m.x, m.z)
        end
    end
    for _, q in ipairs(tail) do
        add(q.x, q.z)
    end
    return route
end

-- ------------------------------------------------------------------------------------------------------------
-- Le calcul, par morceaux
-- ------------------------------------------------------------------------------------------------------------
local function newJob(pf)
    local E = FPClearSense ~= nil and FPClearSense.read(pf.vehicle) or nil
    local v = pf.targetVector
    local l = v ~= nil and MathUtil.vector2Length(v.x, v.z) or 0
    if E == nil or l < 0.01 or pf.startPose ~= nil then
        return nil
    end
    local t = E.parts[1]
    local radius = pf.realTurnRadius or pf.minTurnRadius or 9
    local own = tonumber(pf.vehicle.maxTurningRadius)
    if own ~= nil and own > 1 then
        radius = math.min(radius, own * D.RADIUS_MARGIN)
    end
    local job = {pf = pf, E = E, train = newTrain(E, posesOf(E)), sx = t.x, sz = t.z, tx = pf.target.x, tz = pf.target.z,
        dir = {x = v.x / l, z = v.z / l}, bend = 1 / radius, off = {}, crops = {}, fields = {}, cells = {}, flow = {}, flowHeap = {}, flowCount = 0, flowNear = math.huge,
        gh = math.atan2(v.x, v.z), heap = {}, seen = {}, walls = {}, firm = D.FIRM + D.FIRM_MORE * #(pf.fpCropAvoid or {}),  states = 0, hits = 0, left = math.huge, images = 0}
    -- la place elle-même : dernier point ajouté dans l'axe de la cible (la cible est plus loin derrière la machine)
    for _, p in ipairs(pf.appendWayPoints or {}) do
        local dx, dz = p.x - pf.target.x, p.z - pf.target.z
        if math.abs(dx * job.dir.z - dz * job.dir.x) < 0.5 and (p.x - job.tx) * job.dir.x + (p.z - job.tz) * job.dir.z > 0 then
            job.tx, job.tz = p.x, p.z
        end
    end
    local machine = pf.pipeCombine
    if machine ~= nil and machine.components ~= nil and machine.size ~= nil then
        job.machine = machine
        local mx, _, mz = getWorldTranslation(machine.components[1].node)
        local mdx, _, mdz = localDirectionToWorld(machine.components[1].node, 0, 0, 1)
        local flat = math.max(0.01, MathUtil.vector2Length(mdx, mdz))
        job.machinePose = {x = mx, z = mz, dx = mdx / flat, dz = mdz / flat}
        job.machineWidth, job.machineLength = (machine.size.width or 3) / 2 + D.MACHINE_SIDE, (machine.size.length or 10) / 2 + D.MACHINE_SIDE
    end
    -- la benne avance seulement : les distances ne passent ni derrière elle, ni à contresens devant l'approche
    local hx, hz = math.sin(t.h), math.cos(t.h)
    job.walls[1] = {x = t.x - hx * 3, z = t.z - hz * 3, dx = -hx, dz = -hz}
    if pf.fpRoadPlaces ~= nil then -- sortie du champ : toute la route visée (PathFinderModuleTrackExit.lua)
        pf.fpRoadPlaces(job)
        return job
    end
    for _, back in ipairs(D.APPROACH) do
        local gx, gz = job.tx - job.dir.x * back, job.tz - job.dir.z * back
        local ix, iz = math.floor(gx + 0.5), math.floor(gz + 0.5)
        if job.goalWhy == nil then
            job.goalWhy = string.format("%d,%d : %s", ix, iz, hasCrop(ix, iz) and "culture debout" or not groundOk(job, ix, iz) and "sol refuse" or "trop pres de la machine ou de la benne")
        end
        if cellFree(job, ix, iz) then
            job.gx, job.gz = gx, gz
            job.walls[2] = {x = gx + job.dir.x * 1.5, z = gz + job.dir.z * 1.5, dx = job.dir.x, dz = job.dir.z}
            job.cells = {}
            job.flow[key(ix, iz)] = 0
            push(job.flowHeap, 0, {ix, iz})
            break
        end
    end
    return job
end

local function begin(job)
    job.started = true
    local left = remaining(job, job.sx, job.sz)
    local pose = {}
    for i, p in ipairs(posesOf(job.E)) do
        pose[i] = p
    end
    if left ~= nil then
        push(job.heap, left, {pose = pose, g = 0, left = left})
    end
    job.nextBacks = job.backs ~= nil and job.backs(pose) or nil
    return left ~= nil or job.nextBacks ~= nil
end

-- sortie du champ : départs après un recul, un côté par image (PathFinderModuleTrackExit.lua) ; true : tous ajoutés
local function addBacks(job)
    local list = job.nextBacks()
    for _, s in ipairs(list or {}) do
        s.left = remaining(job, s.pose[1][1], s.pose[1][2])
        if s.left ~= nil then
            push(job.heap, s.g + D.WEIGHT * s.left, s)
        end
    end
    return list == nil
end

local function expand(job)
    local _, s = pop(job.heap)
    local k = stateKey(s.pose)
    if job.seen[k] then
        return nil
    end
    job.seen[k] = true
    job.states = job.states + 1
    local p = s.pose[1]
    if s.left < job.left then
        job.left, job.leftX, job.leftZ = s.left, p[1], p[2]
    end
    local tail = (job.finishRoad or finish)(job, s)
    if tail ~= nil then
        return s, tail
    end
    for turn = -2, 2 do
        local pose, mids, near = advance(job, s.pose, job.bend * turn / 2, D.STEP)
        if pose ~= nil then
            local x, z = pose[1][1], pose[1][2]
            local left = remaining(job, x, z)
            if left ~= nil and job.turning ~= nil then
                left = math.max(left, job.turning(pose[1]))
            end
            local avoid = 0
            for _, a in ipairs(job.pf.fpCropAvoid or {}) do
                avoid = MathUtil.vector2Length(a.x - x, a.z - z) < S.AVOID and avoid + D.AVOID_COST or avoid
            end
            if left ~= nil then
                local off = offField(job, x, z) > 0 and (job.grassCost or D.GRASS_COST) or 0
                local g = s.g + D.STEP * (1 + 0.05 * math.abs(turn) + D.ROOM_COST * near + off) + avoid + D.SWING_COST * math.abs(turn - (s.turn or 0)) / 2
                push(job.heap, g + D.WEIGHT * left, {pose = pose, g = g, left = left, from = s, mids = mids, turn = turn})
            end
        end
    end
    return nil
end

-- avance jusqu'à l'heure stopAt ; rend fini, trajet, texte
local function step(job, stopAt)
    local clock = ADTrackMap.clockMs
    job.images = job.images + 1
    if job.gx == nil then
        return true, nil, string.format("pas de place libre derriere la goulotte (%s)", tostring(job.goalWhy))
    end
    while #job.flowHeap > 0 and job.flowCount < D.MAX_FLOW do
        flowStep(job)
        if clock() >= stopAt then
            return false
        end
    end
    if not job.started and not begin(job) then
        return true, nil, string.format("le sol recolte ne relie pas la benne a la machine : il s'arrete en %.0f,%.0f, a %.0f m de la benne",
            job.flowX or job.gx, job.flowZ or job.gz, job.flowNear)
    end
    if job.nextBacks ~= nil then
        if not addBacks(job) then
            return false
        end
        job.nextBacks = nil
    end
    while #job.heap > 0 and job.states < (job.maxStates or D.MAX_STATES) do
        local s, tail = expand(job)
        if s ~= nil then
            local route = routeTo(job, s, tail)
            while s.from ~= nil do
                s = s.from
            end
            job.wonBack = s.back
            return true, route, string.format("largeur du tracteur et de la remorque, marge %.1f m, %d points, %d positions, %d images", job.firm, #route, job.states, job.images)
        end
        if clock() >= stopAt then
            return false
        end
    end
    if job.firm > 0 and not (job.maxStates ~= nil and #job.heap > 0) then -- rien avec cette marge : la carrosserie seule
        job.firm, job.heap, job.seen, job.started, job.before = 0, {}, {}, false, job.states
        job.states = 0
        return false
    end
    return true, nil, string.format("la benne ne passe pas en %.0f,%.0f, a %.0f m de la machine (%d positions, %d refusees par un obstacle, herbe %.1f m au plus)",
        job.leftX or job.sx, job.leftZ or job.sz, job.left, job.states + (job.before or 0), job.hits, D.GRASS)
end

-- même calcul raté il y a peu
local function failedBefore(pf)
    local f = pf.fpDriveFail
    return f ~= nil and (g_time or 0) >= f.t and (g_time or 0) - f.t < D.AGAIN_MS and pf.fpCropAvoid == nil
        and math.abs(f.tx - pf.target.x) < 1 and math.abs(f.tz - pf.target.z) < 1
        and MathUtil.vector2Length(f.sx - pf.start.x, f.sz - pf.start.z) < 1
end

-- le trajet va jusqu'à la place : les points ajoutés d'habitude (cible derrière la machine, place) y sont déjà. La liste reste
-- entière pour la grille si le trajet est refusé ensuite
local baseAppend = PathFinderModule.appendWayPointsNew
function PathFinderModule:appendWayPointsNew(...)
    if self.wayPoints == nil or self.wayPoints.fpToPlace ~= true then
        return baseAppend(self, ...)
    end
    local all = self.appendWayPoints
    self.appendWayPoints = {}
    baseAppend(self, ...)
    self.appendWayPoints = all
end

-- culture et sol lus une fois par calcul (carreaux de 25 cm, plus fins que la carte de culture) : le même endroit est regardé des
-- centaines de fois. fn est appelée avec ces lectures, les vraies sont remises ensuite, même après une erreur
local function remembered(job, fn)
    local cropAt, onFieldAt = PathFinderModule.getMapCropAt, PathFinderModule.getMapOnFieldAt
    local crops, fields = job.crops, job.fields
    PathFinderModule.getMapCropAt = function(x, z)
        local k = key(math.floor(x * 4), math.floor(z * 4))
        local v = crops[k]
        if v == nil then
            v = cropAt(x, z)
            crops[k] = v
        end
        return v
    end
    PathFinderModule.getMapOnFieldAt = function(x, z)
        local k = key(math.floor(x * 4), math.floor(z * 4))
        local v = fields[k]
        if v == nil then
            v = onFieldAt(x, z) == true
            fields[k] = v
        end
        return v
    end
    local ok, done, route, why = pcall(fn)
    PathFinderModule.getMapCropAt, PathFinderModule.getMapOnFieldAt = cropAt, onFieldAt
    if not ok then
        error(done, 0)
    end
    return done, route, why
end

-- m d'ici à la place sous la goulotte (dernier point ajouté) ; la cible est loin derrière la machine, une benne qui attend derrière
-- elle en est toute proche ou déjà devant
local function placeDistance(self)
    local t = self.target
    for _, p in ipairs(self.appendWayPoints or {}) do
        t = p
    end
    return math.max(MathUtil.vector2Length(t.x - self.start.x, t.z - self.start.z),
        MathUtil.vector2Length(self.target.x - self.start.x, self.target.z - self.start.z))
end

-- trajet refusé par le contrôle Strict : même départ, même place, machine à l'arrêt. Les distances et les lectures du calcul
-- d'avant servent encore, seul le passage de l'ensemble est refait
local function takeOver(self, job)
    local past, now = self.fpDrivePast, g_time or 0
    if past == nil or #past.flowHeap > 0 or job.gx == nil or now - past.at > D.KEEP_MS or now < past.at then
        return
    end
    for _, k in ipairs({"gx", "gz", "tx", "tz", "sx", "sz", "machine"}) do
        if past[k] ~= job[k] then
            return
        end
    end
    for _, k in ipairs({"flow", "flowHeap", "flowCount", "flowNear", "flowX", "flowZ", "cells", "off", "crops", "fields"}) do
        job[k] = past[k]
    end
end

-- pour la sortie du champ (PathFinderModuleTrackExit.lua)
D.newJob, D.step, D.finish, D.remembered, D.takeOver, D.cellFree, D.push, D.key = newJob, step, finish, remembered, takeOver, cellFree, push, key
D.bodyOk, D.free, D.offField = bodyOk, free, offField

-- branché derrière la recherche par la carte ; memo : recherche d'une place au champ, pas concernée
local baseTrackRoute = PathFinderModule.trackRoute
function PathFinderModule:trackRoute(stopAt, memo)
    if memo ~= nil then
        return baseTrackRoute(self, stopAt, memo)
    end
    if self.fpDriveJob == nil then
        local done, route, why = baseTrackRoute(self, stopAt)
        if not done or route ~= nil or not self.goingToPipe or not S.judges(self) or failedBefore(self)
            or self.start == nil or placeDistance(self) < D.MIN_WAY then
            return done, route, why
        end
        self.fpDriveJob = within(self.vehicle, function() return newJob(self) end)
        if self.fpDriveJob == nil then
            return done, route, why
        end
        self.fpDriveJob.at = g_time or 0
        takeOver(self, self.fpDriveJob)
        self.fpDriveWhy = why
        return false
    end
    local job = self.fpDriveJob
    self.fpDriveJob = nil -- une erreur dans le calcul ne le laisse pas en place
    local done, route, why = within(self.vehicle, function()
        return remembered(job, function() return step(job, stopAt or math.huge) end)
    end)
    if not done then
        self.fpDriveJob = job
        return false
    end
    job.at = self.fpDrivePast ~= nil and self.fpDrivePast.flow == job.flow and self.fpDrivePast.at or job.at
    self.fpDrivePast = job
    if route == nil then
        self.fpDriveFail = {t = g_time or 0, tx = self.target.x, tz = self.target.z, sx = self.start.x, sz = self.start.z}
        why = string.format("%s ; avec sa vraie largeur : %s", tostring(self.fpDriveWhy), why)
    end
    return true, route, why
end

local baseToPipe = PathFinderModule.startPathPlanningToPipe
function PathFinderModule:startPathPlanningToPipe(...)
    self.fpDriveJob, self.fpDrivePast = nil, nil
    return baseToPipe(self, ...)
end
-- [FP-FIN benne-virage-sur-la-carte]
