-- ============================================================================================================
-- FarmPilot : BandTourModule.lua
-- Tour du champ par les bandes coupées (ADBandTour). ENSILEUSE seulement (benne qui roule à côté d'elle).
--
-- Ensileuse, réglage strict, aucun trajet trouvé : un trajet en marche avant seulement, par les bandes coupées,
-- jusqu'au point derrière l'ensileuse, en arrivant dans son sens (23/10 : faire le tour du champ par l'intérieur).
-- Recherche sur des poses (position + 16 caps) : pas droits et arcs au rayon de braquage seulement, jamais de recul,
-- chaque mètre contrôlé sans culture sur la demi-largeur de l'attelage, son centre sur le champ. Quand le demi-tour
-- n'a pas la place, la recherche trouve toute seule la boucle par les bandes. Se fait sur plusieurs images (BUDGET ms
-- chacune) ; estimation : la vraie distance par les bandes (ADBandRoute) quand elle est connue.
--
-- Branché par : PathFinderModuleBand.lua (startBandTour : start ; updateBandTour : step).
-- ============================================================================================================

ADBandTour = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADBandTour.HEADINGS = 16
ADBandTour.STEP = 2 -- m of a straight step
ADBandTour.SAMPLE = 0.5 -- m between map samples of the disc
ADBandTour.CELL = 1 -- m, closed set
ADBandTour.BUDGET = 4 -- ms per frame
ADBandTour.MAX_EXPANSIONS = 150000
-- (23/11, champ 27) 10 s -> 30 s : la culture écrasée par les roues ne compte plus comme culture, le sol libre est
-- bien plus grand (9105 points au lieu de 1285 sur la carte de l'essai) et le tour complet de 250 à 300 m demande
-- 21 000 à 29 000 poses, jamais atteintes en jeu jusqu'ici (18 au plus) ; à 4 ms par image, 10 s pouvaient ne pas suffire
ADBandTour.MAX_TIME = 30000 -- ms from the start, the train waits meanwhile
ADBandTour.MAX_COST = 3000 -- m
ADBandTour.GOAL_DISTANCE = 3 -- m around the target
ADBandTour.GOAL_HEADING = math.rad(25) -- around the harvester direction
ADBandTour.START_FREE = 3 -- m from the start not checked (the train stands there)
-- (22/11 17h44, champ 27) départ à l'entrée, sur le chemin ou l'herbe : à moins de START_GRASS m
-- du départ, le centre peut être hors du champ (toujours sans culture ; obstacles contrôlés à la fin par isStretchClear)
ADBandTour.START_GRASS = 5
ADBandTour.TURN_COST = 1.1 -- an arc costs a little more than a straight step
ADBandTour.NO_BAND_PENALTY = 30 -- m added to the estimate where the strips do not reach
-- (22/11 17h25) pas de tour complet : on roule le morceau construit et valable (arcs au rayon,
-- sans culture) jusqu'à la pose la plus proche de la cible, s'il rapproche d'au moins PARTIAL_MIN_GAIN m
ADBandTour.PARTIAL_MIN_GAIN = 10

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function clock()
    if getTimeSec ~= nil then
        return getTimeSec() * 1000
    end
    return os.clock() * 1000
end

-- ------------------------------------------------------------------------------------------------------------
-- Carte : culture et champ (lecture remplacée dans les tests), estimation de la distance restante
-- ------------------------------------------------------------------------------------------------------------
-- map readers (replaced in the tests)
function ADBandTour.cropAt(x, z)
    return PathFinderModule.getMapCropAt(x, z) ~= 0
end

function ADBandTour.onFieldAt(x, z)
    return PathFinderModule.getMapOnFieldAt(x, z) == true
end

-- estimate: real distance through the strips (flood toward the target) when known
function ADBandTour.defaultEstimate(tour, x, z)
    local straight = math.sqrt((x - tour.tx) ^ 2 + (z - tour.tz) ^ 2)
    if tour.flood ~= nil then
        local d = ADBandRoute.getDistance(tour.flood, x, z)
        if d ~= nil then
            return math.max(d, straight)
        end
        return straight + ADBandTour.NO_BAND_PENALTY
    end
    return straight
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils : tas binaire de la liste ouverte
-- ------------------------------------------------------------------------------------------------------------
local function heapPush(heap, item)
    heap[#heap + 1] = item
    local i = #heap
    while i > 1 do
        local p = math.floor(i / 2)
        if heap[p].f <= heap[i].f then
            break
        end
        heap[p], heap[i] = heap[i], heap[p]
        i = p
    end
end

local function heapPop(heap)
    local top = heap[1]
    local last = heap[#heap]
    heap[#heap] = nil
    if #heap > 0 then
        heap[1] = last
        local i = 1
        while true do
            local l, r, s = i * 2, i * 2 + 1, i
            if l <= #heap and heap[l].f < heap[s].f then
                s = l
            end
            if r <= #heap and heap[r].f < heap[s].f then
                s = r
            end
            if s == i then
                break
            end
            heap[s], heap[i] = heap[i], heap[s]
            i = s
        end
    end
    return top
end

-- ------------------------------------------------------------------------------------------------------------
-- Départ de la recherche
-- ------------------------------------------------------------------------------------------------------------
-- start pose x, z, heading (rad, direction sin/cos), target tx, tz and arrival heading th, turn radius, train half width
function ADBandTour.start(x, z, heading, tx, tz, th, radius, halfWidth, flood)
    local tour = {sx = x, sz = z, tx = tx, tz = tz, th = th, radius = radius, flood = flood,
        samples = {}, free = {}, closed = {}, heap = {}, expansions = 0, done = false, startClock = clock()}
    local r = math.floor(halfWidth * 2 + 0.5) / 2
    tour.offsets = {}
    local n = math.ceil(r / ADBandTour.SAMPLE)
    for j = -n, n do
        for i = -n, n do
            local dx, dz = i * ADBandTour.SAMPLE, j * ADBandTour.SAMPLE
            if dx * dx + dz * dz <= r * r + 0.001 then
                tour.offsets[#tour.offsets + 1] = {i, j}
            end
        end
    end
    -- motions: straight, and arcs turning one heading step at the radius
    local dh = 2 * math.pi / ADBandTour.HEADINGS
    tour.arcLength = radius * dh
    local h0 = math.floor(heading / dh + 0.5) % ADBandTour.HEADINGS
    -- (22/11 18h10, champ 27) les 16 caps sont calés sur le cap réel du tracteur au départ : sans ce
    -- décalage, le cap arrondi (jusqu'à 11°) faisait dériver la ligne droite de 2 m en 10 m vers le maïs
    tour.headingOffset = heading - h0 * dh
    local node = {x = x, z = z, h = h0, g = 0, parent = nil}
    node.f = ADBandTour.defaultEstimate(tour, x, z)
    tour.startDistance = math.sqrt((x - tx) ^ 2 + (z - tz) ^ 2)
    tour.refused = {}
    heapPush(tour.heap, node)
    return tour
end

-- ------------------------------------------------------------------------------------------------------------
-- L'attelage tient-il ici ? Mouvements possibles (droit, arc à gauche, arc à droite)
-- ------------------------------------------------------------------------------------------------------------
local function sampleBlocked(tour, si, sj)
    local key = si * 1000003 + sj
    local v = tour.samples[key]
    if v == nil then
        v = ADBandTour.cropAt(si * ADBandTour.SAMPLE, sj * ADBandTour.SAMPLE)
        tour.samples[key] = v
    end
    return v
end

-- the train fits at x, z: centre on the field, no crop in the disc (read on the 0.5 m grid)
function ADBandTour.isFree(tour, x, z)
    local si, sj = math.floor(x / ADBandTour.SAMPLE + 0.5), math.floor(z / ADBandTour.SAMPLE + 0.5)
    local key = si * 1000003 + sj
    local v = tour.free[key]
    if v ~= nil then
        return v
    end
    local onField = ADBandTour.onFieldAt(x, z)
    v = onField
        or math.sqrt((x - tour.sx) ^ 2 + (z - tour.sz) ^ 2) <= ADBandTour.START_GRASS
        -- (22/11 17h58, champ 27) herbe permise aussi dans le carré de 20 m de l'entrée (PathFinderModuleEntrance.lua)
        or (PathFinderModule.isInEntranceSquare ~= nil and PathFinderModule.isInEntranceSquare(x, z))
    -- (23/11, champ 27) herbe et chemin du bord : même règle que la grille (tour.grassAt, jamais un autre champ), sans
    -- obstacle (tour.obstacleAt : haie, arbre). Sans elle, la benne à l'entrée restait enfermée dans le carré de 20 m
    -- (maïs d'un côté, herbe refusée de l'autre) alors que la grille passait par l'herbe le long de la haie
    if not v and tour.grassAt ~= nil and tour.grassAt(x, z) then
        v = true
    end
    local why = not v and "hors champ" or nil
    if v and not onField and tour.obstacleAt ~= nil and tour.obstacleAt(x, z) then
        v = false
        why = "obstacle"
    end
    if v then
        for _, o in ipairs(tour.offsets) do
            if sampleBlocked(tour, si + o[1], sj + o[2]) then
                v = false
                why = "culture"
                break
            end
        end
    end
    tour.free[key] = v
    -- (22/11 17h47) premier point refusé et sa raison, pour la trace [AD-Tour]
    if not v and tour.refused ~= nil then
        tour.refused[why] = (tour.refused[why] or 0) + 1
        if tour.firstRefused == nil then
            tour.firstRefused = {x = x, z = z, why = why, d = math.sqrt((x - tour.sx) ^ 2 + (z - tour.sz) ^ 2)}
        end
    end
    return v
end

-- end pose and points every meter of one motion (turn -1, 0, 1) from x, z, heading index h
local function motion(tour, x, z, h, turn)
    local dh = 2 * math.pi / ADBandTour.HEADINGS
    local a = h * dh + (tour.headingOffset or 0)
    local points = {}
    if turn == 0 then
        local steps = ADBandTour.STEP
        for k = 1, steps do
            points[k] = {x = x + math.sin(a) * k, z = z + math.cos(a) * k}
        end
        return points[#points].x, points[#points].z, h, points, ADBandTour.STEP
    end
    -- centre of the turn beside the train, turn > 0: heading angle grows
    local r = tour.radius
    local cx, cz = x + math.cos(a) * r * turn, z - math.sin(a) * r * turn
    local n = math.max(2, math.ceil(tour.arcLength))
    for k = 1, n do
        local ak = a + turn * dh * k / n
        points[k] = {x = cx - math.cos(ak) * r * turn, z = cz + math.sin(ak) * r * turn}
    end
    return points[n].x, points[n].z, (h + turn) % ADBandTour.HEADINGS, points, tour.arcLength * ADBandTour.TURN_COST
end

local function angleDiff(a, b)
    local d = (a - b) % (2 * math.pi)
    if d > math.pi then
        d = d - 2 * math.pi
    end
    return math.abs(d)
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale : la recherche (sur plusieurs images)
-- ------------------------------------------------------------------------------------------------------------
local function buildPath(tour, node)
    local path = {}
    local n = node
    while n ~= nil do
        if n.points ~= nil then
            for k = #n.points, 1, -1 do
                table.insert(path, 1, n.points[k])
            end
        end
        n = n.parent
    end
    table.insert(path, 1, {x = tour.sx, z = tour.sz})
    return path
end

-- runs the search for budget ms (nil: to the end). Returns true when done; tour.path holds the points if found,
-- else tour.partialPath (morceau valable vers la pose la plus proche) when it brings PARTIAL_MIN_GAIN m closer
function ADBandTour.step(tour, budget)
    if tour.done then
        return true
    end
    local stopAt = budget ~= nil and (clock() + budget) or math.huge
    local dh = 2 * math.pi / ADBandTour.HEADINGS
    local count = 0
    if clock() - tour.startClock > ADBandTour.MAX_TIME then
        tour.timeout = true
        tour.heap = {}
    end
    while #tour.heap > 0 do
        local node = heapPop(tour.heap)
        local key = (math.floor(node.x / ADBandTour.CELL + 0.5) * 100003 + math.floor(node.z / ADBandTour.CELL + 0.5)) * 32 + node.h
        if not tour.closed[key] then
            tour.closed[key] = true
            tour.expansions = tour.expansions + 1
            local goalDistance = math.sqrt((node.x - tour.tx) ^ 2 + (node.z - tour.tz) ^ 2)
            if tour.closest == nil or goalDistance < tour.closest then
                tour.closest = goalDistance
                if node.parent ~= nil then
                    tour.closestNode = node
                end
            end
            -- (22/11 18h28) plus long morceau valable
            if node.parent ~= nil and (tour.longestNode == nil or node.g > tour.longestNode.g) then
                tour.longestNode = node
            end
            if goalDistance <= ADBandTour.GOAL_DISTANCE
                and angleDiff(node.h * dh + (tour.headingOffset or 0), tour.th) <= ADBandTour.GOAL_HEADING then
                tour.done, tour.found = true, true
                tour.path = buildPath(tour, node)
                tour.length = node.g
                break
            end
            if tour.expansions >= ADBandTour.MAX_EXPANSIONS or node.g > ADBandTour.MAX_COST then
                tour.done = true
                break
            end
            for _, turn in ipairs({0, -1, 1}) do
                local ex, ez, eh, points, cost = motion(tour, node.x, node.z, node.h, turn)
                local ok = true
                for _, p in ipairs(points) do
                    if math.sqrt((p.x - tour.sx) ^ 2 + (p.z - tour.sz) ^ 2) > ADBandTour.START_FREE and not ADBandTour.isFree(tour, p.x, p.z) then
                        ok = false
                        break
                    end
                end
                if ok then
                    local child = {x = ex, z = ez, h = eh, g = node.g + cost, parent = node, points = points}
                    child.f = child.g + ADBandTour.defaultEstimate(tour, ex, ez)
                    heapPush(tour.heap, child)
                end
            end
            count = count + 1
            if count % 50 == 0 and clock() >= stopAt then
                return false
            end
        end
    end
    tour.done = true
    if not tour.found then
        tour.goalFree = ADBandTour.isFree(tour, tour.tx, tour.tz)
        local c = tour.closestNode
        if c ~= nil and (tour.startDistance or 0) - (tour.closest or math.huge) >= ADBandTour.PARTIAL_MIN_GAIN then
            tour.partialPath = buildPath(tour, c)
            tour.partialLength = c.g
            tour.partialGain = tour.startDistance - tour.closest
        elseif tour.longestNode ~= nil and tour.longestNode.g >= ADBandTour.PARTIAL_MIN_GAIN then
            -- aucun morceau ne rapproche : le plus long morceau valable pour se dégager, nouveau calcul au bout
            local c = tour.longestNode
            tour.partialPath = buildPath(tour, c)
            tour.partialLength = c.g
            tour.partialGain = tour.startDistance - math.sqrt((c.x - tour.tx) ^ 2 + (c.z - tour.tz) ^ 2)
            tour.partialClear = true
        end
    end
    tour.closestNode, tour.longestNode = nil, nil
    tour.heap, tour.closed, tour.samples, tour.free = {}, nil, nil, nil
    tour.seconds = (clock() - tour.startClock) / 1000
    return true
end
