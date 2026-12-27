-- [morceau] RootZone : zone et couloirs d'entrée de l'arracheuse. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, G = fpp.O, fpp.G -- [morceau]
O.ROOT_LANE_LEN = 16.1   -- m d'un couloir seul : une benne attelée y tient (FieldWorkTaskStartScript.parkFree)
O.ROOT_LANE_START = 50   -- m de courbe au plus jusqu'au 1er tour ; plus long : départ refusé

-- zone de l'entrée : carrés de 1 m dans le champ pour chaque place possible des n couloirs autour de celui du marqueur
-- (k couloirs du côté négatif) -> { { k, pts, full } }
function O.rootZone(boundary, at, width, n)
    local geo = G()
    local spots = { most = 0 }
    for k = 0, n - 1 do
        local s0, pts = -(k + 0.5) * width, {}
        for a = 0, O.ROOT_DEPTH - 1 do
            for b = 0, math.floor(n * width) - 1 do
                local p = at(a + 0.5, s0 + b + 0.5)
                if geo.inside(boundary, p.x, p.z) then
                    pts[#pts + 1] = p
                end
            end
        end
        spots[#spots + 1] = { k = k, pts = pts }
        spots.most = math.max(spots.most, #pts)
    end
    return spots
end

-- part de la zone passée sous la coupe en avant (la place la mieux faite)
function O.rootZoneDone(spots, passes, width)
    local segs = {}
    for _, ps in ipairs(passes or {}) do
        for i = 2, #ps.fwd do
            local a, b = ps.fwd[i - 1], ps.fwd[i]
            if a.d >= 0 and b.d >= 0 then
                segs[#segs + 1] = { ax = a.x, az = a.z, dx = b.x - a.x, dz = b.z - a.z }
            end
        end
    end
    local half2, best = (width / 2 + 0.15) ^ 2, 0
    for _, z in ipairs(spots) do
        if #z.pts > 0 and #z.pts >= 0.8 * spots.most then
            local n = 0
            for _, p in ipairs(z.pts) do
                for _, g in ipairs(segs) do
                    local px, pz = p.x - g.ax, p.z - g.az
                    local l2 = g.dx * g.dx + g.dz * g.dz
                    local t = l2 > 1e-9 and math.max(0, math.min(1, (px * g.dx + pz * g.dz) / l2)) or 0
                    if (px - t * g.dx) ^ 2 + (pz - t * g.dz) ^ 2 <= half2 then
                        n = n + 1
                        break
                    end
                end
            end
            best = math.max(best, n / #z.pts)
        end
    end
    return best
end

-- n couloirs droits côte à côte, chacun en avant coupe baissée puis recul droit jusque dans le passage ; le suivant y
-- glisse en S. Le 1er dans l'axe du marqueur, le dernier du côté d'où le 1er tour se rejoint le mieux. c = { boundary,
-- ringPath, at(d, s), blocked, bodyBad, width, n, R, back, rear, ahead, heading, spots, start }
-- -> { passes, order, pts, join, len, from, last, clear } : pts = courbe de départ (nil = aucune), join = point du tour,
-- from = profondeur du départ, last = départ du bout du dernier couloir, sans recul, clear = pas d'angle juste après ;
-- nil si les couloirs ne tiennent pas
function O.rootLanes(c)
    local geo, at, w = G(), c.at, c.width
    -- points en avant : d = 1 depuis la dernière entrée dans le champ (coupe baissée), -1 avant (passage) ; nil si un
    -- point du passage est sur un obstacle connu
    local function mark(fwd)
        local inField = true
        for i = #fwd, 1, -1 do
            local p = fwd[i]
            p.depth = p.d
            inField = inField and geo.inside(c.boundary, p.x, p.z)
            p.d = inField and 1 or -1
            if not inField and c.blocked(p.x, p.z) then
                return nil
            end
        end
        return fwd
    end
    -- couloir au décalage s, depuis le bout du recul du précédent ; nil s'il ne tient pas
    local function lane(prev, s)
        local fwd, u0 = {}, 0
        if prev ~= nil then
            local ds = s - prev.s
            local len = math.max(8, math.ceil(math.pi * math.sqrt(math.abs(ds) * c.R / 2)) + 1)
            for j = 1, len do
                fwd[#fwd + 1] = at(-prev.outU + j, prev.s + ds * (1 - math.cos(math.pi * j / len)) / 2)
            end
            u0 = len - prev.outU + 1
        else
            -- bord de biais : du premier point dans le champ
            while u0 < O.ROOT_DEPTH and not geo.inside(c.boundary, at(u0, s).x, at(u0, s).z) do
                u0 = u0 + 0.5
            end
        end
        local uEnd = math.max(O.ROOT_LANE_LEN, u0 + O.ROOT_STRAIGHT_MIN)
        local u = u0
        while true do
            local p = at(math.min(u, uEnd), s)
            if u > 0 and not geo.inside(c.boundary, p.x, p.z) then
                break
            end
            fwd[#fwd + 1] = p
            if u >= uEnd then
                break
            end
            u = u + O.ROOT_STEP
        end
        if #fwd < 3 or mark(fwd) == nil or fwd[#fwd].d < 0 or fwd[#fwd].depth < O.ROOT_DEPTH / 2 then
            return nil
        end
        local out = { fwd = fwd, s = s, deep = fwd[#fwd].depth, outU = 0, rev = {} }
        for v = math.ceil(out.deep) - 1, 0, -1 do
            out.rev[#out.rev + 1] = at(v, s)
        end
        for v = 1, c.back do
            local p = at(-v, s)
            if c.blocked(p.x, p.z) or c.bodyBad(p, at(-v - c.rear, s)) then
                break
            end
            out.rev[#out.rev + 1] = p
            out.outU = v
        end
        return out
    end
    -- ordres possibles : du marqueur vers un côté puis vers l'autre, le dernier au bord de la zone
    local function tryOrder(order)
        local passes, prev = {}, nil
        for _, k in ipairs(order) do
            local l = lane(prev, k * w)
            if l == nil or (prev ~= nil and prev.outU < O.ROOT_BODY_MIN_BACK) then
                return nil
            end
            passes[#passes + 1] = l
            prev = l
        end
        return passes
    end
    local sets = {}
    for _, z in ipairs(c.spots) do
        if #z.pts >= 0.97 * c.spots.most then
            sets[#sets + 1] = z.k
        end
    end
    local mid = math.floor(c.n / 2)
    table.sort(sets, function(a, b)
        local da, db = math.abs(a - mid), math.abs(b - mid)
        return da < db or (da == db and a < b)
    end)
    local plans = {} -- d'abord les ordres simples, puis (again) ceux qui repassent dans le 1er couloir pour partir de là
    local again = {}
    for _, k in ipairs(sets) do
        local lo, hi = -k, c.n - 1 - k
        for _, side in ipairs({ 1, -1 }) do
            local a, b = side > 0 and lo or hi, side > 0 and hi or lo -- a : fait d'abord, b : le dernier
            if b ~= 0 then
                local order = { 0 }
                for j = 1, math.abs(a) do
                    order[#order + 1] = -side * j
                end
                for j = 1, math.abs(b) do
                    order[#order + 1] = side * j
                end
                plans[#plans + 1] = order
            else
                local order = { 0 }
                for j = 1, math.abs(a) do
                    order[#order + 1] = -side * j
                end
                order[#order + 1] = 0
                again[#again + 1] = order
            end
        end
    end
    local first = nil
    local function free(q)
        return O.joinFree(c.ringPath, q, c.R / (O.ROOT_R_K or 1))
    end
    local curves = {} -- départs déjà calculés, par décalage du couloir et profondeur
    local function depart(orders, from, built, clear)
        local best = nil
        for i, order in ipairs(orders) do
            if built[i] == nil then
                built[i] = tryOrder(order) or false
            end
            local l = built[i] and built[i][#order] or nil
            -- recul partiel : le tracteur recule jusqu'à ce que la coupe soit au point voulu, au plus jusqu'où le passage
            -- le permet
            local d = l ~= nil and (from == 1 and l.deep or math.max(0.5, l.deep * from, c.ahead - l.outU)) or nil
            if l ~= nil and (from == 1 or d < 0.75 * l.deep) then
                local key = string.format("%.2f/%.2f", l.s, d)
                if curves[key] == nil then
                    local P = at(d, l.s)
                    local pts, q, len, good
                    if geo.inside(c.boundary, P.x, P.z) then
                        pts, q, len, good = O.startCurve(c.boundary, c.ringPath, P, c.heading, c.R, O.ROOT_START_ADV, O.ROOT_START_MAX, O.ROOT_LANE_START, free)
                    end
                    curves[key] = pts ~= nil and { pts = pts, q = q, len = len, good = good } or false
                end
                local e = curves[key]
                if e and (e.good or not clear) and (best == nil or e.len < best.len - 0.01) then
                    best = { passes = built[i], order = order, pts = e.pts, join = e.q, len = e.len, from = d, last = from == 1, clear = e.good }
                end
            end
        end
        return best
    end
    local builtP, builtA = {}, {}
    for i, order in ipairs(plans) do
        builtP[i] = tryOrder(order) or false
        first = first or (builtP[i] and { passes = builtP[i], order = order }) or nil
    end
    -- essais, du meilleur au moins bon : ordres simples puis « again », tour rejoint loin d'un angle puis n'importe où ;
    -- départ du bout du dernier couloir, de son milieu, puis du bord du champ
    for k = 0, c.start and 11 or -1 do
        local from = 1 - (k % 3) / 2
        local simple = k % 6 < 3
        local best = depart(simple and plans or again, from, simple and builtP or builtA, k < 6)
        if best ~= nil then
            local l = best.passes[#best.passes]
            if best.last then
                l.rev, l.go = {}, true
            else
                local rev, stop = {}, best.from - c.ahead
                for v = math.ceil(l.deep) - 1, math.ceil(stop), -1 do
                    rev[#rev + 1] = at(v, l.s)
                end
                if #rev == 0 or rev[#rev].d > stop + 0.01 then
                    rev[#rev + 1] = at(stop, l.s)
                end
                l.rev = rev
            end
            return best
        end
    end
    return first
end
-- [FP-FIN arracheuse-entree-zone]
