-- ============================================================================================================
-- FarmPilot : PathFinderModuleTrackExit.lua
-- Sortie du champ d'une benne, culture sur Strict : trajet du champ jusqu'à la route la plus proche.
--
-- D'où ça vient (27/12, 1.8.4.3, champs 26-27) : benne pleine dans le champ, aucun trajet vers l'entrée : elle y arrive par le
-- nord alors que la route repart vers le nord, et la largeur ne suffit pas pour tourner.
--
-- Règle : même calcul que vers la goulotte (vraie place du tracteur et de sa remorque, ADTrackDrive), mais la place à atteindre
-- est toute la route que la benne suivra jusqu'à sa destination, dans son sens : elle la rejoint au premier endroit où elle
-- passe et où elle finit alignée. Culture, bord du champ, arbres, poteaux et pentes contrôlés à chaque pas ; hors du champ
-- seulement à moins de NEAR m de cette route. Le contrôle Strict du trajet entier reste le dernier mot.
-- Vers l'entrée (road.entrance) : la même chose, avec seulement la route tout près de l'entrée.
-- Les obstacles comptent dès les distances : un endroit de la route derrière des arbres ne retient plus la recherche.
-- Rien devant : départ après un recul (remorque dans son axe ou de côté), la tâche recule puis recalcule de sa vraie place.
-- Avant un recul, l'ensemble lit ce qu'il a à 20 m autour de lui (FPScanSense) : rien derrière, BACK_GRASS m d'herbe au plus ;
-- un obstacle : pas plus loin de ce côté, et la fenêtre dit lequel. Pas de lecture : le recul reste dans le champ.
-- Un calcul coupé (temps par point de sortie dépassé) reprend où il en était.
--
-- Branché par : PathFinderModule:update, quand ExitFieldTaskNearest.lua a donné la route (pf.fpExitRoad).
-- Après PathFinderModuleTrackDrive.lua. Lignes [AD-Fin].
-- ============================================================================================================
local D, S = ADTrackDrive, ADStrictCrop
local fpp = FarmPilotParts.StrictCropModule
local within, toWorld, hasCrop = fpp.within, fpp.toWorld, fpp.hasCrop

ADTrackExit = {}
local X = ADTrackExit
X.NEAR = 20          -- m de la route : hors du champ permis
X.CELL = 2           -- m : carreaux de la bande autour de la route
X.TURN_NEAR = 6      -- rayons autour de la route : ses derniers virages comptent dans la distance restante
X.MAX_STATES = 25000 -- positions essayées au plus ; coupé avant par ROOT_CANDIDATE_MAX (RootHarvester.lua) si c'est long
X.KEEP_MS = 60000    -- ms : calcul coupé, repris si c'est le même départ
X.SAME = 0.5         -- m : même départ
X.OBSTACLE = 0.9     -- m : demi-côté regardé au milieu du tracteur ; un objet là touche toujours la carrosserie
X.BACK_STEP = 1.5    -- m entre deux places contrôlées en reculant
X.BACK_EVERY = 1.5   -- m entre deux départs
X.BACK_MAX = 24      -- m de recul au plus
X.BACK_BEND = 65     -- degrés entre tracteur et remorque, au plus : au-delà, reculer la plie davantage
X.BACK_MOVE = 0.1    -- m : pas du recul joué
X.BACK_DAMP = 46     -- m : amortissement de reverseToPoint (1400 par image, 5 km/h, 42 images par seconde)
X.BACK_LOCK = math.rad(21.5) -- roues tournées au plus par m reculé (30 degrés par s)
X.BACK_AIM = math.rad(40) -- pli demandé au plus, et GAIN fois l'écart de la remorque à son axe : reverseToPoint (SpecialDrivingModule.lua)
X.BACK_GAIN = 6
X.BACK_GRASS = 4     -- m d'herbe au plus derrière la remorque, quand rien n'est derrière
X.BACK_CLEAR = 0.3   -- m gardés autour de l'ensemble avec un obstacle derrière
X.SCAN_IMAGES = 300  -- images au plus pour lire autour de l'ensemble
X.BACK_ROAD = 4      -- m : l'arrière ne s'approche pas plus de l'axe de la route
X.BACK_SIDES = {0, 20, -20, 40, -40} -- degrés : axes essayés pour la remorque
X.BACK_AHEAD = 0.5   -- m regardés en plus derrière elle
X.BACK_EDGE = 0.6    -- m sans culture de plus que la carrosserie
X.BACK_TOUCH = 0.05  -- m : culture tout contre elle au départ, jamais plus près que ça ensuite
X.BACK_COST = {30, 1.5, 30, 40} -- m comptés pour un recul, par m reculé, par radian de côté, et sur l'herbe : en avant s'il y a la place
X.GRASS_COST = 1  -- m comptés en plus par m roulé sur l'herbe : elle doit la traverser pour rejoindre la route
X.CLOSE = 60         -- m de la route : arrivé plus près sans finir, c'est la place qui manque, pas le nombre de positions

-- ------------------------------------------------------------------------------------------------------------
-- La route comme place à atteindre ; places : liste de {x, z, dx, dz, id}
-- ------------------------------------------------------------------------------------------------------------
local function cellOf(x, z)
    return D.key(math.floor(x / X.CELL), math.floor(z / X.CELL))
end

-- longueur du plus court trajet d'arcs et de droites de p jusqu'à x, z au cap h, sans regarder le sol : les distances sur le sol ne
-- savent pas qu'il faut encore tourner. bend : courbure ; dx, dz : écart en rayons
local PI2 = 2 * math.pi
local function arc(angle) -- 0 à un tour ; les arrondis juste sous un tour valent 0
    angle = angle % PI2
    return angle > PI2 - 1e-4 and 0 or angle
end

local function turnLength(ph, dx, dz, h)
    local best, d = math.huge, math.sqrt(dx * dx + dz * dz)
    for side = -1, 1, 2 do -- miroir : les mêmes trajets de l'autre côté
        local t = math.atan2(dx, dz) * side
        local a, b = (ph * side - t) % PI2, (h * side - t) % PI2
        local sa, sb, ca, cb, cab = math.sin(a), math.sin(b), math.cos(a), math.cos(b), math.cos(a - b)
        local q = 2 + d * d - 2 * cab + 2 * d * (sa - sb)
        if q < 1e-6 then -- un seul arc
            best = math.min(best, arc(b - a))
        else -- même côté, droite, même côté
            local u = math.atan2(cb - ca, d + sa - sb)
            best = math.min(best, arc(u - a) + math.sqrt(q) + arc(b - u))
        end
        q = -2 + d * d + 2 * cab + 2 * d * (sa + sb)
        if q >= 0 then -- un côté, droite, l'autre côté
            local l = math.sqrt(q)
            local u = math.atan2(-ca - cb, d + sa + sb) - math.atan2(-2, l)
            best = math.min(best, arc(u - a) + l + arc(u - b))
        end
    end
    return best
end

-- objet dans la case, au milieu du tracteur
local function blockedAt(job, x, z)
    local pf = job.pf
    local height = pf.vehicleMinHeight / 2
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
    pf.collisionhits = 0
    overlapBox(x, y + height, z, 0, 0, 0, X.OBSTACLE, height, X.OBSTACLE, "collisionTestCallback", pf, pf.mask, true, true, true, true)
    return pf.collisionhits > 0
end

-- arrière de la remorque : m hors du champ, et m jusqu'à l'axe de la route
local function rearOut(job, box, pose, ahead)
    local out, road = 0, math.huge
    for _, lx in ipairs({box.cx - box.hw, box.cx, box.cx + box.hw}) do
        local x, z = toWorld(pose, lx, box.cz - box.hl - ahead)
        out = math.max(out, D.offField(job, x, z))
        for _, q in ipairs(job.roadAxis or {}) do
            road = math.min(road, MathUtil.vector2Length(q.x - x, q.z - z))
        end
    end
    return out, road
end

-- culture debout à moins de margin m de la carrosserie, sur toute sa longueur ; à moins de under m de la place de départ, à part
function X.onCrop(E, from, pose, margin, under)
    local function atStart(x, z)
        for i, p in ipairs(E.parts) do
            local q, b = from[i], p.box
            local dx, dz, s, c = x - q[1], z - q[2], math.sin(q[3]), math.cos(q[3])
            if math.abs(dx * c - dz * s - b.cx) <= b.hw + under and math.abs(dx * s + dz * c - b.cz) <= b.hl + under then
                return true
            end
        end
        return false
    end
    for i, p in ipairs(E.parts) do
        local b = p.box
        local n = math.ceil((b.hl + margin) * 2)
        for k = 0, n do
            local lz = b.cz - b.hl - margin + (b.hl + margin) * 2 * k / n
            for side = -1, 1 do
                if side ~= 0 or k == 0 or k == n then
                    local x, z = toWorld(pose[i], b.cx + side * (b.hw + margin), lz)
                    if hasCrop(x, z) and not atStart(x, z) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function copyOf(pose)
    local c = {}
    for i = 1, #pose do
        c[i] = pose[i]
    end
    return c
end

-- recul arrêté par un obstacle : le plus proche est gardé pour la fenêtre
local function blockedBy(job, back, side, name, kind)
    local b = job.backHit
    if b == nil or back < b.m or back == b.m and b.name == nil and name ~= nil then
        job.backHit = {m = back, side = side, name = name, kind = kind}
    end
end

-- ce qu'il y a autour de l'ensemble arrêté, lu sur plusieurs images ; vrai : fini (job.scan : la lecture, ou false)
local function scanned(job)
    if job.scan ~= nil then
        return true
    end
    local scan, why = false, "capteur absent"
    if FPScanSense ~= nil then
        scan, why = FPScanSense.ask(job.pf.vehicle)
        job.scanImages = (job.scanImages or 0) + 1
        if scan == nil and job.scanImages < X.SCAN_IMAGES then
            return false
        end
    end
    job.scan = scan or false
    local function side(s)
        return s ~= nil and s.m ~= nil and string.format("%.1f m (%s)", s.m, tostring(s.name)) or "libre"
    end
    print(string.format("[AD-Exit] %s: autour de moi avant de reculer : %s", job.pf:getLogName(), not job.scan and "pas de lecture (" .. tostring(why or "trop long") .. "), recul dans le champ seulement"
        or string.format("devant %s, derriere %s, gauche %s, droite %s", side(scan.front), side(scan.back), side(scan.left), side(scan.right))))
    return true
end

-- un recul joué comme driveReverse le conduit : la remorque vise loin derrière elle, à side de son axe ; le tracteur braque pour
-- l'y mettre, donc une remorque pliée balaie d'abord sur le côté. Arrêt au premier refus
local function backAlong(job, from, last, side, list)
    local E, T = job.E, job.train
    local live, part, rear = T.pose, E.parts[last], E.parts[1].rear
    for i = 1, #from do
        live[i] = from[i]
    end
    local axis, steer, before = from[last][3] + side, 0, nil
    local lock, wheelbase = E.maxSteer, E.parts[1].wb
    local out0, road0 = rearOut(job, part.box, from[last], 0)
    local grass = job.scan and X.BACK_GRASS or 0
    local track = {copyOf(from)}
    if job.scan then
        job.scan:poses(track, 1, 1, X.BACK_CLEAR) -- ce qui touche au départ ne compte pas
    end
    for back = X.BACK_STEP, X.BACK_MAX, X.BACK_STEP do
        for k = 1, math.floor(X.BACK_STEP / X.BACK_MOVE + 0.5) do
            local h, th = live[1][3], live[last][3]
            local off = (th - axis + math.pi) % (2 * math.pi) - math.pi
            local want = off * X.BACK_GAIN + (off - (before or off)) / X.BACK_MOVE * X.BACK_DAMP -- pli voulu, comme reverseToPoint
            before = off
            want = math.max(-X.BACK_AIM, math.min(X.BACK_AIM, want))
            local bend = (h - th + math.pi) % (2 * math.pi) - math.pi
            if math.abs(bend) > math.rad(X.BACK_BEND) then
                return
            end
            local aim = math.max(-lock, math.min(lock, math.atan(math.deg(want - bend) / 4)))
            steer = steer + math.max(-X.BACK_LOCK * X.BACK_MOVE, math.min(X.BACK_LOCK * X.BACK_MOVE, aim - steer))
            local turn = math.tan(steer) / wheelbase * X.BACK_MOVE
            local ax, az = toWorld(live[1], 0, rear)
            local m = h + turn / 2
            local x, z = toWorld({ax - math.sin(m) * X.BACK_MOVE, az - math.cos(m) * X.BACK_MOVE, h + turn}, 0, -rear)
            live[1] = {x, z, h + turn}
            T.follow()
            if k % 5 == 0 and X.onCrop(E, from, live, X.BACK_TOUCH, 0) then
                return
            end
        end
        local out, road = rearOut(job, part.box, live[last], X.BACK_AHEAD)
        if out > math.max(grass, out0) or road < X.BACK_ROAD and road < road0 or T.touched(-X.BACK_EDGE) ~= nil
            or not D.bodyOk(job, live) then
            return
        end
        track[#track + 1] = copyOf(live)
        if job.scan then
            local at, name, kind = job.scan:poses(track, #track, #track, X.BACK_CLEAR)
            if at ~= nil then
                blockedBy(job, back, side, name, kind)
                return
            end
        end
        if not D.free(job, live) then
            blockedBy(job, back, side)
            return
        end
        if back % X.BACK_EVERY == 0 then
            local cost = X.BACK_COST[1] + X.BACK_COST[2] * back + X.BACK_COST[3] * math.abs(side) + (out > out0 and X.BACK_COST[4] or 0)
            list[#list + 1] = {pose = track[#track], g = cost, back = {m = back, side = side, out = math.max(out, out0), track = track, upTo = #track}}
        end
    end
end

-- les départs, un côté à chaque appel ; nil : fini
local function backsOf(job, from)
    local last = nil
    for i, p in ipairs(job.E.parts) do
        if p.kind == "remorque" then
            if last ~= nil or p.parent ~= 1 then
                return nil -- deux remorques : pas de recul
            end
            last = i
        end
    end
    local k = 0
    return last ~= nil and function()
        if not scanned(job) then
            return {}
        end
        k = k + 1
        if X.BACK_SIDES[k] == nil then
            return nil
        end
        local list = {}
        backAlong(job, from, last, math.rad(X.BACK_SIDES[k]), list)
        return list
    end or nil
end

-- m de l'arrière de la remorque hors du champ, maintenant (ExitFieldTaskBack.lua)
function X.rearNow(trailer, box)
    local node = trailer.rootNode or trailer.components[1].node
    local x, _, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    return (rearOut({off = {}}, box, {x, z, math.atan2(dx, dz)}, 0))
end

local function setPlaces(job, places, maxStates, noBack, road)
    job.blockedAt = function(x, z)
        return blockedAt(job, x, z)
    end
    if not noBack then
        job.walls = {}
        job.backs = function(from)
            return backsOf(job, from)
        end
    end
    local band = {}
    local n = math.ceil(X.NEAR / X.CELL)
    for _, p in ipairs(places) do
        for i = -n, n do
            for j = -n, n do
                if i * i + j * j < n * n then
                    band[cellOf(p.x + i * X.CELL, p.z + j * X.CELL)] = true
                end
            end
        end
    end
    job.roadAxis = road
    job.nearRoad = function(x, z)
        return band[cellOf(x, z)] == true
    end
    job.maxStates = maxStates or X.MAX_STATES
    job.goalWhy, job.grassCost = "route", X.GRASS_COST
    for _, p in ipairs(places) do
        local ix, iz = math.floor(p.x + 0.5), math.floor(p.z + 0.5)
        if D.cellFree(job, ix, iz) then
            job.gx, job.gz = job.gx or p.x, job.gz or p.z
            job.flow[D.key(ix, iz)] = 0
            D.push(job.flowHeap, 0, {ix, iz})
        end
    end
    job.turning = function(p)
        local best, near = math.huge, math.huge
        for i = 1, #places, 2 do
            local q = places[i]
            local dx, dz = (q.x - q.dx * D.STRAIGHT_MIN - p[1]) * job.bend, (q.z - q.dz * D.STRAIGHT_MIN - p[2]) * job.bend
            local d = dx * dx + dz * dz
            near = math.min(near, d)
            if d < best * best and d <= X.TURN_NEAR * X.TURN_NEAR then -- plus loin à vol d'oiseau : pas mieux
                best = math.min(best, turnLength(p[3], dx, dz, q.h))
            end
        end
        return near <= X.TURN_NEAR * X.TURN_NEAR and best < math.huge and best / job.bend or 0
    end
    job.finishRoad = function(_, state)
        local p, far = state.pose[1], D.STRAIGHT_MAX + 2
        local kept = {tx = job.tx, tz = job.tz, gh = job.gh, dir = job.dir}
        local tail = nil
        for _, q in ipairs(places) do
            local dx, dz = q.x - p[1], q.z - p[2]
            if dx * dx + dz * dz < far * far and math.sin(p[3]) * q.dx + math.cos(p[3]) * q.dz > 0.9 then
                job.tx, job.tz, job.gh, job.dir = q.x, q.z, q.h, {x = q.dx, z = q.dz}
                tail = D.finish(job, state)
                if tail ~= nil then
                    job.won = q
                    break
                end
            end
        end
        for k, v in pairs(kept) do
            job[k] = v
        end
        return tail
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Le calcul, par morceaux
-- ------------------------------------------------------------------------------------------------------------
local function applies(pf)
    local road = pf.fpExitRoad
    return road ~= nil and road.target == pf.target and not road.failed and not pf.goingToPipe and not pf.isFinished and pf.startCell ~= nil
        and pf.start ~= nil and pf.targetVector ~= nil and not pf:isChopperWork() and S.judges(pf)
end

-- calcul en cours pour ce départ, sinon un nouveau ; nil : pas possible ici
local function jobOf(pf, road)
    local now, avoid = g_time or 0, #(pf.fpCropAvoid or {})
    local x, _, z = getWorldTranslation(pf.vehicle.components[1].node)
    local k = road.kept
    if k ~= nil and k.avoid == avoid and now >= k.t and now - k.t < X.KEEP_MS and MathUtil.vector2Length(k.x - x, k.z - z) < X.SAME then
        k.t = now
        return k.job
    end
    pf.fpRoadPlaces = function(job)
        setPlaces(job, road.places, road.maxStates, road.noBack, road.axis or road.places)
    end
    local ok, job = pcall(within, pf.vehicle, function() return D.newJob(pf) end)
    pf.fpRoadPlaces = nil
    if not ok then
        error(job, 0)
    end
    if job == nil then
        return nil
    end
    job.at = now
    if k ~= nil and k.job.flowHeap ~= nil then -- trajet refusé par le contrôle Strict : les distances servent encore
        pf.fpDrivePast = k.job
        D.takeOver(pf, job)
    end
    local past = road.past ~= nil and road.past.kept or nil
    if k == nil and past ~= nil and now >= past.t and now - past.t < X.KEEP_MS then -- calcul vers l'entrée : le sol déjà lu sert encore
        job.crops, job.fields, job.off = past.job.crops, past.job.fields, past.job.off
    end
    road.kept = {job = job, x = x, z = z, t = now, avoid = avoid}
    return job
end

-- un morceau du calcul ; rend fini, trajet, texte
function X.step(pf, road, stopAt)
    local job = jobOf(pf, road)
    if job == nil then
        return true, nil, "pas possible ici"
    end
    local done, route, why = within(pf.vehicle, function()
        return D.remembered(job, function() return D.step(job, stopAt) end)
    end)
    if not done then
        return false
    end
    why = tostring(why):gsub("pas de place libre derriere la goulotte %(route%)", "aucun endroit libre sur la route"):gsub("de la machine", "de la route"):gsub("a la machine", "a la route")
    if route ~= nil then
        road.won, road.back = job.won, job.wonBack
    end
    road.backHit = route == nil and job.backHit or nil
    road.sure = route == nil and job.started == true and (#job.heap == 0 or job.left < X.CLOSE)
    return true, route, why
end

local baseUpdate = PathFinderModule.update
function PathFinderModule:update(dt)
    if (self.delayTime or 0) <= dt and applies(self) then
        local road = self.fpExitRoad
        local name = road.entrance and "par l'entree" or "au plus proche"
        local ok, done, route, why = pcall(X.step, self, road, ADTrackMap.stepEnd())
        self.fpLastUpdate = g_time -- il calcule : il reste dans la file (RootHarvester.lua)
        if ok and not done then
            return
        end
        if ok and route ~= nil and road.back ~= nil then -- la tâche recule d'abord (ExitFieldTaskNearest.lua)
            print(string.format("[AD-Fin] %s: sortie du champ %s : pas la place devant, trajet trouve apres un recul de %.0f m (%s)", self:getLogName(), name, road.back.m, why))
            self.isFinished, self.dubinsDone, self.smoothDone, self.wayPoints = true, true, true, {}
            ADScheduler:removePathfinderVehicle(self.vehicle)
            return
        end
        if ok and route ~= nil then
            print(string.format("[AD-Fin] %s: sortie du champ %s : rejoint la route en %.0f,%.0f vers le point %s (%s)", self:getLogName(), name, road.won.x, road.won.z, tostring(road.won.id), why))
            self.dubinsDone, self.partialPath = true, false
            self.appendWayPoints = {}
            self.wayPoints = route
            self:appendWayPointsNew()
            self.isFinished = true
            return
        end
        road.failed = true
        print(string.format("[AD-Fin] %s: sortie du champ %s : %s", self:getLogName(), name, ok and tostring(why) or "erreur " .. tostring(done)))
        if road.only then -- la grille ne trouverait rien de plus : elle demande plus de place
            self.isFinished, self.dubinsDone, self.smoothDone, self.wayPoints = true, true, true, {}
            ADScheduler:removePathfinderVehicle(self.vehicle)
            return
        end
    end
    return baseUpdate(self, dt)
end
