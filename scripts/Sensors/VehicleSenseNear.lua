-- [morceau] Near : écart de chaque partie avec les obstacles. Suite de VehicleSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.VehicleSense -- [morceau]
local V, safe, alive, headOf, unitsOf, counts = fpp.V, fpp.safe, fpp.alive, fpp.headOf, fpp.unitsOf, fpp.counts -- [morceau]
local GM, profOf = fpp.GM, fpp.profOf -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]
function V.near:onBox(id)
    if id ~= nil and id ~= 0 then
        local yes, name, kind = counts(self.own, id)
        if yes and (kind == nil or kind == "fixe") then
            self.found, self.name, self.id = true, name, id
            return false
        end
    end
    return true
end

local function fixedMask()
    local f = CollisionFlag
    return (f.DEFAULT or 0) + (f.STATIC_OBJECT or 0) + (f.TREE or 0) + (f.BUILDING or 0)
end

-- un objet fixe dans cette boîte du repère d'une machine ?
local function fixedIn(q, x0, x1, y0, y1, z0, z1)
    if x1 < x0 then
        x0, x1 = x1, x0
    end
    if z1 < z0 then
        z0, z1 = z1, z0
    end
    local wx, wy, wz = localToWorld(q.node, (x0 + x1) / 2, q.g + (y0 + y1) / 2, (z0 + z1) / 2)
    local r = V.near
    r.own, r.found = q.own, false
    q.tests = q.tests + 1
    overlapBox(wx, wy, wz, q.rx, q.ry, q.rz, max(0.005, (x1 - x0) / 2), max(0.005, (y1 - y0) / 2), max(0.005, (z1 - z0) / 2), "onBox", r, fixedMask(), true, true, true, true)
    if r.found then
        q.name, q.id = r.name, r.id
    end
    return r.found
end

local function whatOf(q)
    local tree = CollisionFlag.TREE ~= nil and CollisionFlag.getHasGroupFlagSet ~= nil and safe(CollisionFlag.getHasGroupFlagSet, q.id, CollisionFlag.TREE) == true
    return (tree and "arbre " or "") .. tostring(q.name or "?")
end

-- premier objet le long d'une face : m avant de le toucher (dir > 0 vers l'avant), nil si rien sur reach m
local function faceRun(q, f, dir, reach, shift)
    local a, b = f.i + shift, f.e + shift
    if not fixedIn(q, a, b, f.y0, f.y1, f.z, f.z + dir * reach) then
        return nil
    end
    local what = whatOf(q)
    local lo, hi = 0, reach
    while hi - lo > V.PART_PRECISION do
        local mid = (lo + hi) / 2
        if fixedIn(q, a, b, f.y0, f.y1, f.z, f.z + dir * mid) then hi = mid else lo = mid end
    end
    return lo, what
end

-- bord intérieur des objets devant une face, sur reach m, cherché depuis l'axe de la machine : décalage (m, signé) qui
-- dégage cette face, et ce bord
local function faceNeed(q, f, dir, reach, shift)
    local a, b = f.c + shift, f.e + shift
    local lo, hi = a, b -- lo : rien entre a et lo ; hi : touché entre a et hi
    while abs(hi - lo) > V.PART_PRECISION do
        local mid = (lo + hi) / 2
        if fixedIn(q, a, mid, f.y0, f.y1, f.z, f.z + dir * reach) then hi = mid else lo = mid end
    end
    return lo - b, lo
end

-- objet le plus proche sur le côté d'une partie : m entre son bord et l'objet (moins de 0 : dans sa largeur), x, z
local function sideNear(q, p, side, range)
    local cells = p.cells[side]
    if #cells == 0 then
        return nil
    end
    -- d'abord toute la partie d'un coup
    local eMin, eMax, y0, y1, z0, z1
    for _, c in ipairs(cells) do
        eMin, eMax = min(eMin or side * c.e, side * c.e), max(eMax or side * c.e, side * c.e)
        y0, y1 = min(y0 or c.y0, c.y0), max(y1 or c.y1, c.y1)
        z0, z1 = min(z0 or c.z0, c.z0), max(z1 or c.z1, c.z1)
    end
    if not fixedIn(q, side * max(0, eMin - V.PART_DEEP), side * (eMax + range), y0, y1, z0, z1) then
        return nil
    end
    local best, bx, bz, what = range, nil, nil, nil
    for _, c in ipairs(cells) do
        local from = c.e - side * min(V.PART_DEEP, max(0, side * c.e))
        if fixedIn(q, from, c.e + side * best, c.y0, c.y1, c.z0, c.z1) then
            what = whatOf(q)
            local lo, hi = from, c.e + side * best
            while abs(hi - lo) > V.PART_PRECISION do
                local mid = (lo + hi) / 2
                if fixedIn(q, from, mid, c.y0, c.y1, c.z0, c.z1) then hi = mid else lo = mid end
            end
            best, bx, bz = side * (lo - c.e), lo, (c.z0 + c.z1) / 2
        end
    end
    if bx == nil then
        return nil
    end
    return best, bx, bz, what
end

local function queryOf(vehicle, u, head)
    local prof, stale, rec = profOf(u.v)
    if prof == nil or not alive(rec.node) or overlapBox == nil or getWorldRotation == nil then
        return nil
    end
    local q = { node = rec.node, own = head, g = prof.g, tests = 0, prof = prof, stale = stale, v = u.v }
    q.rx, q.ry, q.rz = getWorldRotation(rec.node)
    return q
end

local function unitQueries(vehicle)
    local head = headOf(vehicle)
    local list = {}
    for _, u in ipairs(unitsOf(vehicle, g_time or 0) or {}) do
        local q = queryOf(vehicle, u, head)
        if q ~= nil then
            list[#list + 1] = q
        end
    end
    return list
end

-- Lecture, mesurée sur place à l'appel (machine arrêtée ou en marche). Objet fixe le plus proche de chaque partie et de
-- chaque côté, à moins de range m : liste de { part, side (1 gauche, -1 droite), dist (m ; 0 ou moins = touche), face
-- (« cote » : à côté de la partie ; « avant », « arriere » : devant ou derrière le morceau qui dépasse, à moins de
-- PART_FACE_RANGE m, dist est alors en long), need (m de décalage de la machine pour ne plus le toucher, + gauche), x, z
-- (monde), what, vehicle, stale } ; liste vide : rien ; nil : parties pas encore mesurées
function V.partsNear(vehicle, range)
    range = range or 1.0
    local list = unitQueries(vehicle)
    if #list == 0 then
        return nil
    end
    local out = {}
    for _, q in ipairs(list) do
        local best = {}
        local function keep(e)
            local k = e.part .. e.side
            if best[k] == nil then
                out[#out + 1] = e
                best[k] = #out
            elseif e.dist < out[best[k]].dist then
                out[best[k]] = e
            end
        end
        local function add(part, side, dist, face, need, x, z, what)
            local wx, _, wz = localToWorld(q.node, x, 0, z)
            keep({ part = part, side = side, dist = dist, face = face, need = need, x = wx, z = wz, what = what, vehicle = q.v, stale = q.stale })
        end
        for _, p in ipairs(q.prof.parts) do
            for side = -1, 1, 2 do
                local d, x, z, what = sideNear(q, p, side, range)
                if d ~= nil then
                    add(p.name, side, d, "cote", d < 0 and side * d or 0, x, z, what)
                end
            end
        end
        local reach = min(range, V.PART_FACE_RANGE)
        for _, f in ipairs(q.prof.faces) do
            local run, what = faceRun(q, f, f.dir, reach, 0)
            if run ~= nil then
                local need, x = faceNeed(q, f, f.dir, reach, 0)
                add(f.part, f.side, run, f.dir > 0 and "avant" or "arriere", need, x, f.z + f.dir * run, what)
            end
        end
    end
    return out
end

-- Lecture, mesurée sur place à l'appel. Ce que chaque partie touchera si la machine se décale de shift m (+ gauche) et
-- roule tout droit de ahead m (moins de 0 : en recul) : liste de { part, side, run (m avant de toucher ; 0 = dès le
-- décalage), need (m de décalage en plus pour que la partie passe, + gauche), x, z (monde), what, vehicle, stale } ;
-- liste vide : tout passe ; nil : parties pas encore mesurées
function V.partsSweep(vehicle, ahead, shift)
    ahead, shift = ahead or 5, shift or 0
    local list = unitQueries(vehicle)
    if #list == 0 then
        return nil
    end
    local dir, reach = ahead < 0 and -1 or 1, abs(ahead)
    local out = {}
    for _, q in ipairs(list) do
        local best = {}
        local function add(part, side, run, need, x, z, what)
            local k = part .. side
            local wx, _, wz = localToWorld(q.node, x, 0, z)
            local e = best[k]
            if e == nil then
                e = { part = part, side = side, run = run, need = need, x = wx, z = wz, what = what, vehicle = q.v, stale = q.stale }
                best[k] = e
                out[#out + 1] = e
                return
            end
            if run < e.run then
                e.run, e.x, e.z, e.what = run, wx, wz, what
            end
            if abs(need) > abs(e.need) then
                e.need = need
            end
        end
        -- le décalage lui-même : place à côté de chaque partie, du côté où elle va
        if abs(shift) > 0.01 then
            local side = shift > 0 and 1 or -1
            for _, p in ipairs(q.prof.parts) do
                local d, x, z, what = sideNear(q, p, side, abs(shift))
                if d ~= nil and d < abs(shift) then
                    add(p.name, side, 0, -side * (abs(shift) - d), x, z, what)
                end
            end
        end
        if reach > 0.01 then
            for _, f in ipairs(q.prof.faces) do
                if f.dir == dir then
                    local run, what = faceRun(q, f, dir, reach, shift)
                    if run ~= nil then
                        local need, x = faceNeed(q, f, dir, reach, shift)
                        add(f.part, f.side, run, need, x, f.z + dir * run, what)
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.run < b.run end)
    return out
end
if GM ~= nil then
    function GM:shape()
        return V.shape(self.vehicle)
    end

    function GM:slip()
        return V.slip(self.vehicle)
    end

    function GM:clearance()
        return V.lastClearance(self.vehicle)
    end

    function GM:parts()
        return V.parts(self.vehicle)
    end

    function GM:partsNear(range)
        return V.partsNear(self.vehicle, range)
    end

    function GM:partsPath()
        return V.partsPath(self.vehicle)
    end

    function GM:partsSweep(ahead, shift)
        return V.partsSweep(self.vehicle, ahead, shift)
    end
end
fpp.fixedMask, fpp.whatOf = fixedMask, whatOf -- [morceau]
