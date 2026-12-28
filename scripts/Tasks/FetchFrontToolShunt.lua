-- ============================================================================================================
-- FarmPilot : FetchFrontToolShunt.lua
-- Mode Autonome : la machine qui va atteler un outil AVANT posé sur un porteur (barre de coupe sur sa remorque)
-- se met devant lui en créneau quand la recherche de chemin habituelle ne trouve rien.
--
-- Règle (27/11, champ 80 : remorque posée près d'une serre, la moissonneuse devait arriver droit dans l'axe de la
-- barre sur 25 m, l'axe finissait dans la serre ; recherche de chemin en marche avant seule, cases de 4,6 m, « cible
-- emmurée », arrêt) :
-- - Quand : outil avant posé sur un porteur, la recherche de chemin habituelle n'a rien trouvé (avant les déplacements
--   tout droit de FetchToolTask.lua). Au plus TRIES fois par attelage.
-- - Comment : petite recherche à part, cases de CELL m, cap par pas de 360 / HEADINGS degrés, la machine avance OU
--   recule par pas de STEP m, tout droit ou braquée à fond (rayon de braquage x RADIUS_GAIN). Chaque position est
--   contrôlée sur toute l'emprise de la machine (longueur et largeur réelles + MARGINS m de chaque côté : la première
--   marge, puis la plus petite si rien ne passe, la case lue n'étant qu'une boîte de CELL m). Une case est
--   refusée : obstacle (bâtiment, arbre, clôture, véhicule, la remorque et la barre comprises), eau, culture (sauf la
--   culture du champ à récolter quand elle est permise), terre d'un autre champ (mêmes règles que la recherche de
--   chemin, task.area / task.cropFree). Les cases sous la machine au départ et sur les TRAIL_FREE m derrière elle
--   sont permises (elle y est, elle vient d'y passer).
-- - But : la place habituelle en face de l'outil (FetchToolTask.lua : getFrontPoint), le nez vers lui, à GOAL_DIST m
--   et GOAL_ANGLE degrés près, atteinte en marche avant après au moins FINAL_FORWARD m de marche avant. Jamais moins
--   de MIN_SEGMENT m entre deux changements de sens.
-- - Zone lue : le rectangle autour de la machine et de la place, BOX_MARGIN m de plus de chaque côté, au plus
--   BOX_MAX m de côté. Calcul étalé sur plusieurs images (NODES_PER_FRAME positions par image), au plus MAX_NODES.
-- - Un changement de sens coûte SWITCH_COST m, un mètre en arrière REVERSE_COST m : le plus simple d'abord.
-- - Trouvé : trajet de points tous les STEP m, marqués marche avant / marche arrière (comme les demi-tours en Y),
--   roulé par le module de conduite habituel ; au bout, la marche avant vers le cadre habituelle. Arrêtée en route
--   (passage occupé) : nouveau calcul.
-- - Pas trouvé : la suite d'avant (déplacements tout droit, puis la remorque est déplacée).
-- - Journal : « [Barre] ... créneau ... » (recherche, résultat, longueur, nombre de reculs).
-- - Réglage ON = false : comme avant.
--
-- Branché par : Tasks/FetchToolTask.lua (STATE_PLANNING, pas de chemin : shuntStart ; état STATE_SHUNT : shuntUpdate).
-- ============================================================================================================

ADFrontShunt = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFrontShunt.ON = true
ADFrontShunt.TRIES = 2              -- créneaux calculés au plus par attelage
ADFrontShunt.CELL = 1               -- m : côté d'une case lue
ADFrontShunt.HEADINGS = 72          -- caps (5°)
ADFrontShunt.STEP = 1               -- m par pas
ADFrontShunt.RADIUS_GAIN = 1.15     -- rayon de braquage x ça (marge sur le braquage réel)
ADFrontShunt.MIN_RADIUS = 5         -- m au moins
ADFrontShunt.MARGINS = { 0.4, 0.1 } -- m de chaque côté de la machine : la première, puis la suivante si rien ne passe
ADFrontShunt.SAMPLE = 0.8           -- m entre deux points contrôlés de l'emprise
ADFrontShunt.TRAIL_FREE = 12        -- m derrière la machine au départ (là où elle vient de passer) : permis
ADFrontShunt.GOAL_DIST = 1.0        -- m de la place en face de l'outil
ADFrontShunt.GOAL_ANGLE = 8         -- ° du cap de la place
ADFrontShunt.FINAL_FORWARD = 3      -- m de marche avant au moins pour finir
ADFrontShunt.MIN_SEGMENT = 3        -- m au moins entre deux changements de sens
ADFrontShunt.BOX_MARGIN = 20        -- m autour de la machine et de la place
ADFrontShunt.BOX_MAX = 100          -- m de côté au plus
ADFrontShunt.REVERSE_COST = 1.5     -- coût d'un mètre en arrière
ADFrontShunt.SWITCH_COST = 6        -- coût d'un changement de sens (m)
ADFrontShunt.TURN_COST = 0.1        -- coût en plus d'un mètre braqué
ADFrontShunt.NODES_PER_FRAME = 300  -- positions étudiées par image
ADFrontShunt.MAX_NODES = 40000      -- positions étudiées au plus
ADFrontShunt.OVERLAP_HEIGHT = 1.8   -- m au-dessus du sol : centre de la boîte lue
ADFrontShunt.OVERLAP_HALF_Y = 1.5   -- m

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local TWO_PI = 2 * math.pi

local function wrap(a)
    a = a % TWO_PI
    if a < 0 then
        a = a + TWO_PI
    end
    return a
end

local function angleDiff(a, b)
    local d = wrap(a - b)
    if d > math.pi then
        d = TWO_PI - d
    end
    return d
end

-- tas binaire (coût le plus petit d'abord)
local function heapPush(h, item)
    h[#h + 1] = item
    local i = #h
    while i > 1 do
        local p = math.floor(i / 2)
        if h[p].f <= h[i].f then
            break
        end
        h[p], h[i] = h[i], h[p]
        i = p
    end
end

local function heapPop(h)
    local n = #h
    if n == 0 then
        return nil
    end
    local top = h[1]
    h[1] = h[n]
    h[n] = nil
    n = n - 1
    local i = 1
    while true do
        local l, r = 2 * i, 2 * i + 1
        local m = i
        if l <= n and h[l].f < h[m].f then
            m = l
        end
        if r <= n and h[r].f < h[m].f then
            m = r
        end
        if m == i then
            break
        end
        h[m], h[i] = h[i], h[m]
        i = m
    end
    return top
end

-- ------------------------------------------------------------------------------------------------------------
-- Recherche (sans le jeu : testable hors jeu)
-- ------------------------------------------------------------------------------------------------------------
-- ctx : start {x, z, h}, goal {x, z, h} (h : angle de (dx, dz) = (cos h, sin h)), radius, front, rear, halfWidth
-- (emprise par rapport au point suivi), cellBlocked(x, z) -> bool. Crée l'objet de recherche.
-- (27/11) En plus, facultatif : ctx.parts = { { a0, a1, halfWidth, high } ... } (emprise en plusieurs morceaux, le long
-- de l'axe de a0 à a1 m ; high = morceau en hauteur, la barre relevée : lu par ctx.cellBlockedHigh), ctx.boxMax,
-- ctx.boxMargin, ctx.goalDist, ctx.goalAngle (°), ctx.maxNodes, ctx.minSegment, ctx.finalForward (m),
-- ctx.goalOk(x, z, h) -> bool et ctx.remaining(x, z, h) -> m (but qui n'est pas un point : FetchFrontMassShunt.lua).
function ADFrontShunt.newSearch(ctx)
    local s = { ctx = ctx, open = {}, closed = {}, cells = {}, cellsHigh = {}, nodes = 0, done = false, path = nil }
    local cell = ADFrontShunt.CELL
    local margin = ctx.boxMargin or ADFrontShunt.BOX_MARGIN
    local minX = math.min(ctx.start.x, ctx.goal.x) - margin
    local maxX = math.max(ctx.start.x, ctx.goal.x) + margin
    local minZ = math.min(ctx.start.z, ctx.goal.z) - margin
    local maxZ = math.max(ctx.start.z, ctx.goal.z) + margin
    local boxMax = ctx.boxMax or ADFrontShunt.BOX_MAX
    if maxX - minX > boxMax or maxZ - minZ > boxMax then
        s.done = true
        s.why = "trop loin"
        return s
    end
    s.box = { minX = minX, maxX = maxX, minZ = minZ, maxZ = maxZ }
    -- emprise : points relatifs (le long, en travers, en hauteur)
    local pts = {}
    local extra = ctx.margin or ADFrontShunt.MARGINS[1]
    local parts = ctx.parts or { { -ctx.rear, ctx.front, ctx.halfWidth, false } }
    for _, part in ipairs(parts) do
        local a0, a1, hw, high = part[1], part[2], part[3] + extra, part[4] == true
        local length = a1 - a0
        local nl = math.max(1, math.ceil(length / ADFrontShunt.SAMPLE))
        local nw = math.max(1, math.ceil(2 * hw / ADFrontShunt.SAMPLE))
        for i = 0, nl do
            local a = a0 + length * i / nl
            for j = 0, nw do
                local b = -hw + 2 * hw * j / nw
                -- l'intérieur ne sert à rien : bords seulement (et l'axe)
                if i == 0 or i == nl or j == 0 or j == nw or j == math.floor(nw / 2) then
                    pts[#pts + 1] = { a, b, high }
                end
            end
        end
    end
    s.points = pts
    -- cases sous la machine au départ et sur les TRAIL_FREE m qu'elle vient de faire en ligne droite : permises
    s.startFree = {}
    local c, sn = math.cos(ctx.start.h), math.sin(ctx.start.h)
    local back = 0
    while back <= (ctx.trail or ADFrontShunt.TRAIL_FREE) + 0.001 do
        local ox, oz = ctx.start.x - back * c, ctx.start.z - back * sn
        for _, p in ipairs(pts) do
            local x = ox + p[1] * c - p[2] * sn
            local z = oz + p[1] * sn + p[2] * c
            s.startFree[math.floor((x - minX) / cell) * 4096 + math.floor((z - minZ) / cell)] = true
        end
        back = back + cell
    end
    s.radius = math.max(ADFrontShunt.MIN_RADIUS, ctx.radius * ADFrontShunt.RADIUS_GAIN)
    local first = { x = ctx.start.x, z = ctx.start.z, h = wrap(ctx.start.h), g = 0, dir = 0, run = 0, parent = nil }
    first.f = ADFrontShunt.heuristic(s, first)
    heapPush(s.open, first)
    return s
end

function ADFrontShunt.heuristic(s, n)
    if s.ctx.remaining ~= nil then
        return s.ctx.remaining(n.x, n.z, n.h)
    end
    local g = s.ctx.goal
    local d = MathUtil and MathUtil.vector2Length and MathUtil.vector2Length(n.x - g.x, n.z - g.z) or math.sqrt((n.x - g.x) ^ 2 + (n.z - g.z) ^ 2)
    return d + 0.5 * s.radius * angleDiff(n.h, g.h)
end

local function cellFree(s, x, z, high)
    local b = s.box
    if x < b.minX or x > b.maxX or z < b.minZ or z > b.maxZ then
        return false
    end
    local cell = ADFrontShunt.CELL
    local ix, iz = math.floor((x - b.minX) / cell), math.floor((z - b.minZ) / cell)
    local key = ix * 4096 + iz
    local cache = high and s.cellsHigh or s.cells
    local v = cache[key]
    if v == nil then
        if s.startFree[key] then
            v = true
        else
            local f = high and (s.ctx.cellBlockedHigh or s.ctx.cellBlocked) or s.ctx.cellBlocked
            local ok, blocked = pcall(f, b.minX + (ix + 0.5) * cell, b.minZ + (iz + 0.5) * cell)
            v = ok and not blocked
        end
        cache[key] = v
        s.cellsRead = (s.cellsRead or 0) + 1
    end
    return v
end

function ADFrontShunt.poseFree(s, x, z, h)
    local c, sn = math.cos(h), math.sin(h)
    for _, p in ipairs(s.points) do
        if not cellFree(s, x + p[1] * c - p[2] * sn, z + p[1] * sn + p[2] * c, p[3]) then
            return false
        end
    end
    return true
end

local function nodeKey(s, n)
    local cell = ADFrontShunt.CELL
    local hb = math.floor(n.h / (TWO_PI / ADFrontShunt.HEADINGS) + 0.5) % ADFrontShunt.HEADINGS
    local ix = math.floor((n.x - s.box.minX) / cell + 0.5)
    local iz = math.floor((n.z - s.box.minZ) / cell + 0.5)
    local key = ((ix * 4096 + iz) * 128 + hb) * 4 + n.dir + 1
    if s.ctx.minSegment ~= nil then
        -- même place, mais pas encore le droit de changer de sens : une autre position
        key = key * 16 + math.min(15, math.floor(math.min(n.run, s.ctx.minSegment) + 0.5))
    end
    return key
end

local function isGoal(s, n)
    local g = s.ctx.goal
    if n.dir ~= 1 or n.run < (s.ctx.finalForward or ADFrontShunt.FINAL_FORWARD) - 0.01 then
        return false
    end
    if s.ctx.goalOk ~= nil then
        return s.ctx.goalOk(n.x, n.z, n.h)
    end
    local dx, dz = n.x - g.x, n.z - g.z
    local gd = s.ctx.goalDist or ADFrontShunt.GOAL_DIST
    return dx * dx + dz * dz <= gd * gd
        and angleDiff(n.h, g.h) <= math.rad(s.ctx.goalAngle or ADFrontShunt.GOAL_ANGLE)
end

-- une suite de pas ; true quand c'est fini (s.path : trouvé)
function ADFrontShunt.step(s, budget)
    if s.done then
        return true
    end
    local step = ADFrontShunt.STEP
    local k = 1 / s.radius
    local n0 = s.nodes
    while s.nodes - n0 < budget do
        local n = heapPop(s.open)
        if n == nil then
            s.done = true
            s.why = "aucune manoeuvre"
            return true
        end
        local key = nodeKey(s, n)
        if not s.closed[key] then
            s.closed[key] = true
            s.nodes = s.nodes + 1
            if isGoal(s, n) then
                s.done = true
                s.path = ADFrontShunt.collect(n)
                return true
            end
            if s.nodes >= (s.ctx.maxNodes or ADFrontShunt.MAX_NODES) then
                s.done = true
                s.why = "trop long a calculer"
                return true
            end
            for _, dir in ipairs({ 1, -1 }) do
                -- pas de bout de trajet plus court que MIN_SEGMENT m entre deux changements de sens
                local switchOk = n.dir == 0 or n.dir == dir or n.run >= (s.ctx.minSegment or ADFrontShunt.MIN_SEGMENT) - 0.01
                -- (04/12) ctx.reverseStraight : recul tout droit seulement (outil traîné, FieldWorkTaskManeuver.lua)
                local curves = (dir < 0 and s.ctx.reverseStraight) and { 0 } or { 0, k, -k }
                for _, curv in ipairs(switchOk and curves or {}) do
                    local dh = curv * step * dir
                    local mid = n.h + dh / 2
                    local x = n.x + step * dir * math.cos(mid)
                    local z = n.z + step * dir * math.sin(mid)
                    local h = wrap(n.h + dh)
                    -- (04/12) ctx.stepOk(x, z, h, dir) : refus en plus (vigne : pas de recul dans un couloir)
                    if ADFrontShunt.poseFree(s, x, z, h) and (s.ctx.stepOk == nil or s.ctx.stepOk(x, z, h, dir)) then
                        local g = n.g + step * (dir < 0 and ADFrontShunt.REVERSE_COST or 1) + (curv ~= 0 and ADFrontShunt.TURN_COST or 0)
                        if n.dir ~= 0 and n.dir ~= dir then
                            g = g + ADFrontShunt.SWITCH_COST
                        end
                        local m = { x = x, z = z, h = h, g = g, dir = dir, run = (n.dir == dir) and n.run + step or step, parent = n }
                        if not s.closed[nodeKey(s, m)] then
                            m.f = g + ADFrontShunt.heuristic(s, m)
                            heapPush(s.open, m)
                        end
                    end
                end
            end
        end
    end
    return false
end

-- le chemin trouvé, du départ (exclu) au but : {x, z, h, dir}
function ADFrontShunt.collect(n)
    local list = {}
    while n ~= nil and n.parent ~= nil do
        table.insert(list, 1, { x = n.x, z = n.z, h = n.h, dir = n.dir })
        n = n.parent
    end
    return list
end

-- longueur, nombre de changements de sens, mètres en arrière
function ADFrontShunt.summary(path)
    local length, switches, back = 0, 0, 0
    for i, p in ipairs(path) do
        length = length + ADFrontShunt.STEP
        if p.dir < 0 then
            back = back + ADFrontShunt.STEP
        end
        if i > 1 and path[i - 1].dir ~= p.dir then
            switches = switches + 1
        end
    end
    return length, switches, back
end

-- ------------------------------------------------------------------------------------------------------------
-- Dans le jeu
-- ------------------------------------------------------------------------------------------------------------
local function groundY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return 0
    end
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

-- case refusée pour la machine v (règles de la recherche de chemin de la tâche)
local function makeCellBlocked(task)
    local v = task.vehicle
    local yield = v.ad ~= nil and v.ad.trafficYieldModule or nil
    local half = ADFrontShunt.CELL / 2
    return function(x, z)
        local h = groundY(x, z)
        if yield ~= nil and yield.overlapHit ~= nil then
            local ignored = yield.overlapIgnoreVehicle
            yield.overlapIgnoreVehicle = nil
            local hit = yield:overlapHit(x, h + ADFrontShunt.OVERLAP_HEIGHT, z, 0, half, ADFrontShunt.OVERLAP_HALF_Y, half)
            yield.overlapIgnoreVehicle = ignored
            if hit then
                return true
            end
        end
        if ADHeaderFlow ~= nil and ADHeaderFlow.isWater ~= nil and ADHeaderFlow.isWater(x, z, h) then
            return true
        end
        if task.area ~= nil and not task.area(x, z) then
            return true
        end
        if ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z) then
            if task.cropFree == nil or not task.cropFree(x, z) then
                return true
            end
        end
        return false
    end
end

ADFrontShunt.makeCellBlocked = makeCellBlocked -- (04/12) aussi pour la manœuvre avant/arrière au champ (FieldWorkTaskManeuver.lua)

local function log(fmt, ...)
    if ADHeaderFlow ~= nil and ADHeaderFlow.log ~= nil then
        ADHeaderFlow.log(fmt, ...)
    elseif ADAutonomousManager ~= nil and ADAutonomousManager.log ~= nil then
        ADAutonomousManager.log(fmt, ...)
    end
end

local function nameOf(v)
    return tostring(v.ad ~= nil and v.ad.stateModule ~= nil and v.ad.stateModule:getName() or "?")
end

-- la tâche peut-elle essayer un créneau ? (outil avant posé sur un porteur)
function ADFrontShunt.allowed(task)
    return ADFrontShunt.ON and task.side == "front" and task.isCarried ~= nil and task:isCarried()
        and (task.shuntTries or 0) < ADFrontShunt.TRIES
end

-- début du calcul ; false si pas possible
function ADFrontShunt.start(task, hitch)
    local v = task.vehicle
    if v == nil or v.components == nil or v.components[1] == nil or hitch == nil then
        return false
    end
    task.shuntTries = (task.shuntTries or 0) + 1
    local node = v.components[1].node
    local x, _, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local front = task:getFrontPoint(hitch)
    local length = (v.size ~= nil and v.size.length) or 10
    local width = (v.size ~= nil and v.size.width) or 4
    local offset = (v.size ~= nil and v.size.lengthOffset) or 0
    local radius = 6
    if AutoDrive.getDriverRadius ~= nil then
        local ok, r = pcall(AutoDrive.getDriverRadius, v, true)
        if ok and type(r) == "number" and r > 0 then
            radius = r
        end
    end
    local ctx = {
        start = { x = x, z = z, h = math.atan2(dz, dx) },
        goal = { x = front.x, z = front.z, h = math.atan2(-hitch.dirZ, -hitch.dirX) },
        radius = radius,
        front = length / 2 + offset,
        rear = length / 2 - offset,
        halfWidth = width / 2,
        cellBlocked = makeCellBlocked(task),
        margin = ADFrontShunt.MARGINS[1],
        marginIndex = 1,
    }
    task.shunt = ADFrontShunt.newSearch(ctx)
    task.shuntY = front.y
    log("%s : pas de chemin habituel jusqu'à la barre, calcul d'un créneau (de %.0f, %.0f vers %.0f, %.0f, longueur %.1f m, largeur %.1f m, rayon %.1f m), essai %d/%d",
        nameOf(v), x, z, front.x, front.z, length, width, task.shunt.radius, task.shuntTries, ADFrontShunt.TRIES)
    return true
end

-- à chaque image pendant le calcul : nil (en cours), ou le trajet (points du module de conduite), ou false (rien)
function ADFrontShunt.update(task)
    local s = task.shunt
    if s == nil then
        return false
    end
    if not ADFrontShunt.step(s, ADFrontShunt.NODES_PER_FRAME) then
        return nil
    end
    task.shunt = nil
    local v = task.vehicle
    if (s.path == nil or #s.path == 0) and s.why == "aucune manoeuvre" then
        local i = (s.ctx.marginIndex or 1) + 1
        if ADFrontShunt.MARGINS[i] ~= nil then
            log("%s : pas de créneau avec %.1f m de marge (%d positions), nouvel essai avec %.1f m", nameOf(v), s.ctx.margin or 0, s.nodes, ADFrontShunt.MARGINS[i])
            s.ctx.marginIndex = i
            s.ctx.margin = ADFrontShunt.MARGINS[i]
            task.shunt = ADFrontShunt.newSearch(s.ctx)
            return nil
        end
    end
    if s.path == nil or #s.path == 0 then
        log("%s : pas de créneau possible devant la barre (%s, %d positions, %d cases lues)", nameOf(v), tostring(s.why), s.nodes, s.cellsRead or 0)
        return false
    end
    local length, switches, back = ADFrontShunt.summary(s.path)
    log("%s : créneau trouvé : %.0f m dont %.0f m en marche arrière, %d changement(s) de sens (%d positions, %d cases lues)",
        nameOf(v), length, back, switches, s.nodes, s.cellsRead or 0)
    local points = {}
    for _, p in ipairs(s.path) do
        local wp = { x = p.x, y = (groundY(p.x, p.z) ~= 0 and groundY(p.x, p.z)) or task.shuntY or 0, z = p.z }
        if p.dir < 0 then
            wp.isReverse = true
        else
            wp.isForward = true
        end
        points[#points + 1] = wp
    end
    return points
end
