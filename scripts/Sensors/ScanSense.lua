-- ============================================================================================================
-- FarmPilot : ScanSense.lua
-- Scan à la demande autour d'un ensemble (tracteur, outil avant, remorques) : à l'arrêt avant un recul, tout ce qui est à
-- moins de RANGE m de n'importe lequel de ses éléments (ask) ; en roulant, ce qui vient devant lui (ahead).
-- Table globale FPScanSense. 27/12/2026
--
-- - la zone est coupée en carrés de ROOT m, testés avec les objets du jeu (overlapBox) ; un carré vide est fini, un carré
--   touché est coupé en quatre, jusqu'à CELL m : aucun poteau entre deux rayons, rien de caché derrière un autre objet ;
-- - éléments à leur taille mesurée (FPCornerSense), sinon celle du jeu ;
-- - même tri que le capteur de dégagement (FPClearSense.test) : arbres, poteaux, clôtures, bâtiments (« fixe »), autres
--   véhicules arrêtés ou non (« engin »), joueurs et animaux (« vivant ») comptent ; l'ensemble lui-même, le sol, la
--   culture et les zones de détection ne comptent pas ;
-- - rien ne tourne sans demande ; BOXES (arrêt) ou AHEAD_BOXES (en roulant) tests au plus par appel.
--
-- Lecture (ne conduit rien) :
--   local scan, why = FPScanSense.ask(vehicle)  une fois par image, à l'arrêt. nil : pas fini. false : impossible, why dit
--                                               pourquoi. Sinon le scan, gardé KEEP_MS tant que l'ensemble n'a pas bougé
--   scan.front, scan.back, scan.left, scan.right = { m, name, kind, kmh, x, z }  m libres depuis le bord (RANGE : rien vu)
--   local scan, why = FPScanSense.ahead(vehicle)  une fois par image, en roulant. nil : premier tour pas fini. Sinon la
--                                               dernière carte finie, refaite sans arrêt ; scan.age : ms depuis son début.
--                                               RANGE m devant, AHEAD_HALF m de chaque côté, AHEAD_SIDE m autour de l'ensemble ;
--                                               scan.front, back, left et right ne sont pas donnés
--   scan:box(cx, cz, hx, hz, hl, hw)            libre (true / false), objet le plus proche du centre ; cap (hx, hz) unitaire ; carte seule
--   scan:poses(poses, first, last, margin)      premier numéro de pose qui touche, nom, type, élément, km/h ; nil : tout passe,
--                                               hors de la zone regardée aussi.
--                                               test exact près d'un objet. poses[k][i] = { x, z, cap }, i comme FPClearSense.read ; à lire dans l'ordre
--   scan:text(side)                             « arbre à 6.2 m derrière »
-- ============================================================================================================

FPScanSense = {}
local S = FPScanSense
S.__index = S

S.RANGE = 20         -- m regardés autour de chaque élément
S.ROOT = 8           -- m : premiers carrés
S.CELL = 0.25        -- m : plus petits carrés, à l'arrêt
S.AHEAD_CELL = 0.5   -- m : plus petits carrés, en roulant
S.AHEAD_BOXES = 30   -- tests au plus par appel, en roulant
S.AHEAD_HALF = 10    -- m regardés de chaque côté de l'axe, devant
S.AHEAD_SIDE = 3     -- m regardés autour de l'ensemble, en roulant
S.AHEAD_LOST = 1000  -- ms sans appel : carte oubliée
S.BUCKET = 2         -- m : rangement des carrés occupés
S.BOXES = 60         -- tests au plus par appel
S.MAX_BOXES = 8000   -- tests au plus pour un scan
S.Y_LOW = 0.25       -- m au-dessus du sol : plus bas ne compte pas (bordures, ornières)
S.OVER = 0.3         -- m au-dessus de l'ensemble
S.MARGIN = 0.3       -- m autour de chaque élément le long d'un trajet
S.TOUCH = 0.05       -- m : marge pour ce qui est déjà plus près que MARGIN au départ
S.MEASURE_WAIT = 120 -- appels au plus à attendre la mesure de l'ensemble
S.KEEP_MS = 10000    -- ms : scan gardé
S.KEEP_MOVE_MS = 2000 -- ms : gardé moins longtemps quand un engin roule ou qu'un être vivant est là
S.MOVED = 0.5        -- m : ensemble déplacé, scan à refaire
S.MOVING = 1         -- km/h : un engin roule
S.DRAW_MS = 15000    -- ms : scan dessiné
S.DRAW_MAX = 300     -- carrés dessinés au plus

local SIDES = { "front", "back", "left", "right" }
local WORDS = { front = "devant", back = "derrière", left = "à gauche", right = "à droite" }

local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min
local sin, cos = math.sin, math.cos

local function now()
    return g_time or 0
end

local function groundY(x, z)
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

-- point (lx, lz) d'un repère (x, z, cap) vers le monde ; + gauche, + avant
local function toWorld(pose, lx, lz)
    local s, c = sin(pose[3]), cos(pose[3])
    return pose[1] + lx * c + lz * s, pose[2] - lx * s + lz * c
end

local function toLocal(pose, x, z)
    local s, c = sin(pose[3]), cos(pose[3])
    local dx, dz = x - pose[1], z - pose[2]
    return dx * c - dz * s, dx * s + dz * c
end

-- ------------------------------------------------------------------------------------------------------------
-- Un test : ce qui est dans une boîte
-- ------------------------------------------------------------------------------------------------------------
local probe = {}

local function hasGroup(id, flag)
    return flag ~= nil and CollisionFlag.getHasGroupFlagSet ~= nil and CollisionFlag.getHasGroupFlagSet(id, flag) == true
end

local function objectOf(id)
    local mission = g_currentMission
    local object = mission:getNodeObject(id)
    if object == nil then
        local parent = getParent(id)
        if parent ~= nil and parent ~= 0 then
            object = mission:getNodeObject(parent)
        end
    end
    return object
end

-- { name, kind, kmh } si ce nœud compte, false sinon ; lu une fois par scan
local function describe(scan, id)
    local known = scan.known[id]
    if known ~= nil then
        return known
    end
    local C = FPClearSense
    local keep = C.own
    C.own = scan.root
    local ok, skip = pcall(C.test, id)
    C.own = keep
    local what = false
    if ok and skip == false then
        what = { name = tostring(C.hitName or "?"), kind = tostring(C.hitKind or "fixe"), kmh = 0 }
        if what.kind == "fixe" then
            if hasGroup(id, CollisionFlag.TREE) then
                what.name = "arbre"
            elseif hasGroup(id, CollisionFlag.BUILDING) then
                what.name = "bâtiment"
            end
        elseif what.kind == "engin" then
            local object = objectOf(id)
            if object ~= nil and object.getLastSpeed ~= nil then
                what.kmh = abs(object:getLastSpeed() or 0)
            end
        end
    end
    scan.known[id] = what
    return what
end

function probe:onOverlap(id)
    if id == nil or id == 0 then
        return true
    end
    local what = describe(self.scan, id)
    if what == false or (self.skip ~= nil and self.skip[id]) then
        return true
    end
    self.what, self.id = what, id
    if self.ids ~= nil then
        self.ids[id] = true
        return true -- tout ce qui est dans la boîte
    end
    return false -- un seul suffit
end

-- objet dans la boîte de centre (x, z), cap yaw, demi-largeur hw, demi-longueur hl, du sol (lo) au haut (hi) ; nil : rien
local function look(scan, x, z, yaw, hw, hl, lo, hi, skip, ids)
    probe.scan, probe.what, probe.id, probe.skip, probe.ids = scan, nil, nil, skip, ids
    scan.boxes = scan.boxes + 1
    overlapBox(x, (lo + hi) / 2, z, 0, yaw, 0, hw, (hi - lo) / 2, hl, "onOverlap", probe, scan.mask, true, true, true, true)
    return probe.what, probe.id
end

-- ------------------------------------------------------------------------------------------------------------
-- L'ensemble
-- ------------------------------------------------------------------------------------------------------------
-- boîte mesurée d'un élément, au format de FPClearSense ; nil : pas mesuré
local function measured(root, node, sheet, several)
    local K = FPCornerSense
    local body = K ~= nil and K.body(root, node) or nil
    if body == nil or body.rolls == nil or #body.rolls == 0 then
        return nil
    end
    local xR, xL, zB, zF, top = math.huge, -math.huge, math.huge, -math.huge, 0
    for _, r in ipairs(body.rolls) do
        xR, xL, zB, zF, top = min(xR, r.xR), max(xL, r.xL), min(zB, r.zb), max(zF, r.zf), max(top, r.y1)
    end
    if several then
        -- véhicule en plusieurs éléments articulés : jamais plus petit que la taille du jeu
        xR, xL = min(xR, sheet.cx - sheet.hw), max(xL, sheet.cx + sheet.hw)
        zB, zF, top = min(zB, sheet.cz - sheet.hl), max(zF, sheet.cz + sheet.hl), max(top, sheet.h)
    end
    return { cx = (xL + xR) / 2, cz = (zF + zB) / 2, hw = (xL - xR) / 2, hl = (zF - zB) / 2, h = top }
end

-- mesure de l'ensemble finie (ou impossible, ou trop longue) ?
local function measureDone(root, scan)
    local K = FPCornerSense
    if K == nil or root.fpCornerOff == true or raycastAll == nil or scan.waited >= S.MEASURE_WAIT then
        return true
    end
    scan.waited = scan.waited + 1
    return K.measureStep(K.state(root)) == true
end

local function sizeUp(root, scan)
    local E = FPClearSense.read(root)
    if E == nil then
        return false
    end
    scan.E, scan.height = E, 0
    local follows = {}
    for i, p in ipairs(E.parts) do
        local box = measured(root, p.node, p.box, p.v.components ~= nil and #p.v.components > 1)
        p.box, p.measured = box or p.box, box ~= nil
        p.pose = { p.x, p.z, p.h }
        scan.height = max(scan.height, p.box.h)
        if p.parent ~= nil and p.kind == "remorque" then
            follows[p.parent] = true
        end
    end
    for i, p in ipairs(E.parts) do
        -- devant : le tracteur et ce qu'il porte ; derrière : les éléments que rien ne suit
        p.first = p.kind ~= "remorque" and (i == 1 or p.parent == 1)
        p.last = not follows[i] and (p.kind == "remorque" or follows[1] == nil)
    end
    return true
end

-- distance (m) d'un point au bord de l'élément le plus proche ; 0 dedans
local function distance(scan, x, z)
    local best = math.huge
    for _, p in ipairs(scan.E.parts) do
        local lx, lz = toLocal(p.pose, x, z)
        local b = p.box
        local dx, dz = max(0, abs(lx - b.cx) - b.hw), max(0, abs(lz - b.cz) - b.hl)
        best = min(best, sqrt(dx * dx + dz * dz))
    end
    return best
end

-- ------------------------------------------------------------------------------------------------------------
-- La carte
-- ------------------------------------------------------------------------------------------------------------
local function plan(scan)
    local x0, x1, z0, z1 = math.huge, -math.huge, math.huge, -math.huge
    for _, p in ipairs(scan.E.parts) do
        local b = p.box
        for _, sx in ipairs({ -1, 1 }) do
            for _, sz in ipairs({ -1, 1 }) do
                local x, z = toWorld(p.pose, b.cx + sx * b.hw, b.cz + sz * b.hl)
                x0, x1, z0, z1 = min(x0, x), max(x1, x), min(z0, z), max(z1, z)
            end
        end
    end
    local g = S.ROOT
    scan.todo = {}
    for ix = floor((x0 - S.RANGE) / g), floor((x1 + S.RANGE) / g) do
        for iz = floor((z0 - S.RANGE) / g), floor((z1 + S.RANGE) / g) do
            scan.todo[#scan.todo + 1] = { (ix + 0.5) * g, (iz + 0.5) * g, g / 2 }
        end
    end
end

-- le cercle (x, z, r) touche-t-il la zone à regarder ?
local function inZone(scan, x, z, r)
    if not scan.rolling then
        return distance(scan, x, z) - r <= S.RANGE
    end
    local t = scan.E.parts[1]
    local lx, lz = toLocal(t.pose, x, z)
    local ahead = lz - (t.box.cz + t.box.hl)
    return (abs(lx - t.box.cx) - r <= S.AHEAD_HALF and ahead + r >= 0 and ahead - r <= S.RANGE) or distance(scan, x, z) - r <= S.AHEAD_SIDE
end

local function bucketOf(x, z)
    return floor(x / S.BUCKET) * 100003 + floor(z / S.BUCKET)
end

local function keepCell(scan, cell)
    scan.cells[#scan.cells + 1] = cell
    local key = bucketOf(cell.x, cell.z)
    local list = scan.near[key]
    if list == nil then
        list = {}
        scan.near[key] = list
    end
    list[#list + 1] = cell
end

local function mapStep(scan, limit)
    local todo = scan.todo
    while #todo > 0 and scan.boxes < limit do
        local q = todo[#todo]
        todo[#todo] = nil
        local x, z, half = q[1], q[2], q[3]
        if inZone(scan, x, z, half * 1.4143) then
            local lo = groundY(x, z)
            local hi = lo
            if half > scan.cell / 2 then
                for _, sx in ipairs({ -half, half }) do
                    for _, sz in ipairs({ -half, half }) do
                        local y = groundY(x + sx, z + sz)
                        lo, hi = min(lo, y), max(hi, y)
                    end
                end
            end
            local what = look(scan, x, z, 0, half, half, lo + S.Y_LOW, hi + scan.height + S.OVER)
            if what ~= nil then
                if half > scan.cell / 2 then
                    local h = half / 2
                    todo[#todo + 1] = { x - h, z - h, h }
                    todo[#todo + 1] = { x + h, z - h, h }
                    todo[#todo + 1] = { x - h, z + h, h }
                    todo[#todo + 1] = { x + h, z + h, h }
                else
                    keepCell(scan, { x = x, z = z, name = what.name, kind = what.kind, kmh = what.kmh })
                    scan.moving = scan.moving or what.kind == "vivant" or what.kmh > S.MOVING
                end
            end
        end
    end
    return #todo == 0
end

-- place libre de chaque côté : le carré le plus proche dans le passage de l'élément, puis le contact au centimètre
local function sideStep(scan)
    for _, side in ipairs(SIDES) do
        local along = side == "front" or side == "back"
        local sense = (side == "front" or side == "left") and 1 or -1
        local res = { m = S.RANGE }
        for _, p in ipairs(scan.E.parts) do
            if not along or (side == "front" and p.first) or (side == "back" and p.last) then
                local b = p.box
                local face = along and b.hl or b.hw
                local wide = along and b.hw or b.hl
                local list = {}
                for _, c in ipairs(scan.cells) do
                    local lx, lz = toLocal(p.pose, c.x, c.z)
                    lx, lz = lx - b.cx, lz - b.cz
                    local m = (along and lz or lx) * sense - face
                    if abs(along and lx or lz) <= wide + scan.cell * 0.71 and m > -scan.cell then
                        list[#list + 1] = { m = m, c = c }
                    end
                end
                table.sort(list, function(u, v) return u.m < v.m end)
                -- vraiment dans le passage ? contact cherché autour de chaque carré, avec la vraie largeur
                local function hit(m0, m1)
                    local mid, half = sense * (face + (m0 + m1) / 2), max((m1 - m0) / 2, 0.01)
                    local x, z = toWorld(p.pose, b.cx + (along and 0 or mid), b.cz + (along and mid or 0))
                    local g = groundY(x, z)
                    return look(scan, x, z, p.pose[3], along and b.hw or half, along and half or b.hl, g + S.Y_LOW, g + b.h + S.OVER) ~= nil
                end
                local d, cell, seen = nil, nil, -1
                for _, q in ipairs(list) do
                    local from, to = max(0, q.m - scan.cell), q.m + scan.cell
                    if to > seen + 0.05 then -- tranche pas encore regardée
                        if hit(from, to) then
                            local a0, a1 = from, to
                            while a1 - a0 > 0.02 do
                                local half = (a0 + a1) / 2
                                if hit(from, half) then
                                    a1 = half
                                else
                                    a0 = half
                                end
                            end
                            d, cell = a0, q.c
                            break
                        end
                        seen = to
                    end
                end
                if d ~= nil and d < res.m then
                    res = { m = max(0, d), name = cell.name, kind = cell.kind, kmh = cell.kmh, x = cell.x, z = cell.z }
                end
            end
        end
        scan[side] = res
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Demande
-- ------------------------------------------------------------------------------------------------------------
local function hasMoved(scan)
    for _, p in ipairs(scan.E.parts) do
        local x, _, z = getWorldTranslation(p.node)
        if abs(x - p.x) > S.MOVED or abs(z - p.z) > S.MOVED then
            return true
        end
    end
    return false
end

local function log(scan)
    if ADTestLogs == nil or ADTestLogs.log == nil then
        return
    end
    local list = {}
    for _, side in ipairs(SIDES) do
        list[#list + 1] = scan:text(side)
    end
    ADTestLogs.log("capteurs", "[FP-Capteur] %s : scan %d m : %s ; %d carrés occupés, %d tests en %d images", tostring(scan.root:getName()), S.RANGE,
        table.concat(list, ", "), #scan.cells, scan.boxes, scan.calls)
end

local function step(root)
    local scan = root.fpScan
    local t = now()
    if scan ~= nil then
        local gone = scan.sign ~= #root:getChildVehicles() or (scan.E ~= nil and hasMoved(scan))
        local life = scan.at ~= nil and (scan.moving and S.KEEP_MOVE_MS or S.KEEP_MS) or S.KEEP_MS
        if gone or t < scan.from or t - (scan.at or scan.lastT) > life then
            scan = nil
        end
    end
    if scan == nil then
        scan = setmetatable({ root = root, sign = #root:getChildVehicles(), from = t, lastT = t, waited = 0, boxes = 0, calls = 0, known = {}, cells = {}, near = {},
            cell = S.CELL,
            mask = FPCornerSense.mask() }, S)
        root.fpScan = scan
    end
    if scan.at ~= nil then
        return scan
    end
    scan.calls, scan.lastT = scan.calls + 1, t
    if scan.E == nil then
        if not measureDone(root, scan) then
            return nil
        end
        if not sizeUp(root, scan) then
            root.fpScan = nil
            return false, "ensemble illisible"
        end
        plan(scan)
    end
    if not mapStep(scan, scan.boxes + S.BOXES) then
        if scan.boxes > S.MAX_BOXES then
            root.fpScan = nil
            return false, "trop d'objets autour"
        end
        return nil
    end
    if not scan.mapped then
        scan.mapped = true
        return nil -- les côtés à l'image suivante
    end
    sideStep(scan)
    scan.at, scan.todo = t, nil
    log(scan)
    return scan
end

-- en roulant : la dernière carte finie (roll.done) reste lisible pendant que la suivante (roll.scan) se fait
local function rollStep(root)
    local roll = root.fpAhead
    local t = now()
    local sign = #root:getChildVehicles()
    if roll == nil or roll.sign ~= sign or t < roll.t or t - roll.t > S.AHEAD_LOST then
        roll = { sign = sign, waited = 0 }
        root.fpAhead = roll
    end
    roll.t = t
    local scan = roll.scan
    if scan == nil then
        if not measureDone(root, roll) then
            return nil
        end
        scan = setmetatable({ root = root, rolling = true, from = t, boxes = 0, calls = 0, known = {}, cells = {}, near = {}, cell = S.AHEAD_CELL,
            mask = FPCornerSense.mask() }, S)
        if not sizeUp(root, scan) then
            return false, "ensemble illisible"
        end
        plan(scan)
        roll.scan = scan
    end
    scan.calls = scan.calls + 1
    if mapStep(scan, scan.boxes + S.AHEAD_BOXES) then
        scan.at, scan.todo = t, nil
        roll.done, roll.scan = scan, nil
    elseif scan.boxes > S.MAX_BOXES then
        roll.scan, roll.done = nil, nil
        return false, "trop d'objets autour"
    end
    local done = roll.done
    if done ~= nil then
        done.age = t - done.from
    end
    return done
end

local function safely(work, vehicle)
    if overlapBox == nil or CollisionFlag == nil or FPClearSense == nil or FPCornerSense == nil or type(vehicle) ~= "table" then
        return false, "capteurs absents"
    end
    local root = vehicle.getRootVehicle ~= nil and vehicle:getRootVehicle() or vehicle
    if root.fpScanOff then
        return false, "scan coupé"
    end
    local ok, scan, why = pcall(work, root)
    if not ok then
        root.fpScanOff, root.fpScan, root.fpAhead = true, nil, nil
        print(string.format("[FP-Capteur] scan %d m : erreur (%s)", S.RANGE, tostring(scan)))
        return false, "scan coupé"
    end
    return scan, why
end

function S.ask(vehicle)
    return safely(step, vehicle)
end

function S.ahead(vehicle)
    return safely(rollStep, vehicle)
end

-- ------------------------------------------------------------------------------------------------------------
-- Lecture
-- ------------------------------------------------------------------------------------------------------------
function S:box(cx, cz, hx, hz, hl, hw)
    if #self.cells == 0 then
        return true
    end
    local best, bd = nil, nil
    local pad, g = self.cell / 2, S.BUCKET
    local along, across = hl + pad, hw + pad
    local ex, ez = abs(hx) * along + abs(hz) * across, abs(hz) * along + abs(hx) * across
    for ix = floor((cx - ex) / g), floor((cx + ex) / g) do
        for iz = floor((cz - ez) / g), floor((cz + ez) / g) do
            for _, c in ipairs(self.near[ix * 100003 + iz] or {}) do
                local dx, dz = c.x - cx, c.z - cz
                if abs(dx * hx + dz * hz) <= along and abs(dx * hz - dz * hx) <= across then
                    local d = dx * dx + dz * dz
                    if bd == nil or d < bd then
                        best, bd = c, d
                    end
                end
            end
        end
    end
    return best == nil, best
end

local function at(scan, i, pose, margin, skip, ids)
    local b = scan.E.parts[i].box
    local x, z = toWorld(pose, b.cx, b.cz)
    local g = groundY(x, z)
    return look(scan, x, z, pose[3], b.hw + margin, b.hl + margin, g + S.Y_LOW, g + b.h + S.OVER, skip, ids)
end

-- Ce qui est déjà à moins de margin à la place actuelle : compté avec la marge TOUCH ; ce qui touche déjà : pas compté.
-- L'un et l'autre reprennent la marge entière dès que l'élément s'en est écarté.
local function heldAt(scan, margin)
    local known = scan.held ~= nil and scan.held[margin] or nil
    if known ~= nil then
        return { unpack(known) } -- déjà lu pour ce scan ; poses remplace ses entrées sans les modifier
    end
    local held = {}
    for i, p in ipairs(scan.E.parts) do
        local near, touch = {}, {}
        at(scan, i, p.pose, margin, nil, near)
        if next(near) ~= nil then
            at(scan, i, p.pose, S.TOUCH, nil, touch)
        end
        held[i] = { near = near, touch = touch }
    end
    scan.held = scan.held or {}
    scan.held[margin] = held
    return { unpack(held) }
end

function S:poses(poses, first, last, margin)
    margin = margin or S.MARGIN
    if poses.fpHeld == nil then
        poses.fpHeld = heldAt(self, margin)
    end
    local parts = self.E.parts
    for k = first or 1, last or #poses do
        for i, p in ipairs(parts) do
            local pose, b = poses[k][i], p.box
            local x, z = toWorld(pose, b.cx, b.cz)
            -- la carte d'abord : rien à cet endroit, pas de test dans le jeu
            if not self:box(x, z, sin(pose[3]), cos(pose[3]), b.hl + margin, b.hw + margin) then
                local held = poses.fpHeld[i]
                local what = at(self, i, pose, margin, held.near)
                if what == nil and next(held.near) ~= nil then
                    local still, touch = {}, {}
                    at(self, i, pose, margin, nil, still)
                    if next(still) ~= nil then
                        what = at(self, i, pose, S.TOUCH, held.touch)
                        if next(held.touch) ~= nil then
                            at(self, i, pose, S.TOUCH, nil, touch)
                        end
                    end
                    poses.fpHeld[i] = { near = still, touch = touch }
                end
                if what ~= nil then
                    return k, what.name, what.kind, p.kind, what.kmh
                end
            else
                poses.fpHeld[i] = { near = {}, touch = {} } -- écarté de tout
            end
        end
    end
    return nil
end

function S:text(side)
    local r = self[side or "back"]
    if r == nil then
        return "pas mesuré " .. WORDS[side or "back"]
    end
    if r.name == nil then
        return string.format("rien à %d m %s", S.RANGE, WORDS[side or "back"])
    end
    return string.format("%s à %.1f m %s", r.name, r.m, WORDS[side or "back"])
end

-- ------------------------------------------------------------------------------------------------------------
-- Dessin (case « Capteurs FarmPilot »), appelé par CornerSenseView.lua
-- ------------------------------------------------------------------------------------------------------------
function S.draw(root)
    local roll = root.fpAhead
    local rolling = roll ~= nil and roll.done ~= nil and now() - roll.t < S.AHEAD_LOST
    local scan = rolling and roll.done or root.fpScan
    local GM = FieldWorkTaskGame
    if scan == nil or scan.at == nil or now() - scan.at > S.DRAW_MS or DebugUtil == nil or DebugUtil.drawDebugLine == nil then
        return
    end
    local r, g, b = GM.sensorColor("objet", true)
    for i = 1, min(#scan.cells, S.DRAW_MAX) do
        local c = scan.cells[i]
        local y = groundY(c.x, c.z)
        DebugUtil.drawDebugLine(c.x, y + S.Y_LOW, c.z, c.x, y + scan.height, c.z, r, g, b)
    end
    for _, side in ipairs(rolling and {} or SIDES) do
        local along = side == "front" or side == "back"
        local sense = (side == "front" or side == "left") and 1 or -1
        for i, p in ipairs(scan.E.parts) do
            if (side == "back" and p.last) or (side ~= "back" and i == 1) then
                local res, box = scan[side], p.box
                local a, d = sense * (along and box.hl or box.hw), sense * res.m
                local x0, z0 = toWorld(p.pose, box.cx + (along and 0 or a), box.cz + (along and a or 0))
                local x1, z1 = toWorld(p.pose, box.cx + (along and 0 or a + d), box.cz + (along and a + d or 0))
                local y0, y1 = groundY(x0, z0) + 1, groundY(x1, z1) + 1
                r, g, b = GM.sensorColor("niveaux", res.name ~= nil)
                DebugUtil.drawDebugLine(x0, y0, z0, x1, y1, z1, r, g, b)
                GM.sensorLabel(root, "scan " .. side, x1, y1 + 0.5, z1, "Scan : " .. scan:text(side), "niveaux", res.name ~= nil)
                break
            end
        end
    end
end

return S
