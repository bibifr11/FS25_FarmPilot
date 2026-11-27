-- ============================================================================================================
-- FarmPilot : FieldPlanRows.lua
-- Centre du champ : passes parallèles, découpe autour des îlots, blocs, choix de l'angle, bandes par véhicule.
-- 17/11/2026
--
-- Règles appliquées :
-- - repère tourné : u le long des passes, v en travers ; angle en degrés, 0 = passes le long de +x, 90 = le long de +z
--   (angle pris modulo 180) ;
-- - une passe est la droite v = constante coupée par la limite du centre (fourrière la plus intérieure, côté centre)
--   et par la limite extérieure des tours d'îlots (règle pair-impair, arêtes semi-ouvertes : robuste aux sommets) ;
-- - bout de passe allongé pour que le coin de l'outil touche la fourrière (selon l'angle d'arrivée, borné à 15°),
--   jamais plus loin que la moitié de la bande de fourrière ; sans fourrière, raccourci pour rester dans le champ ;
-- - morceau de passe plus court qu'une largeur : laissé (la fourrière le couvre) ;
-- - blocs : une passe rejoint le bloc ouvert dont la passe précédente la recouvre, si ce recouvrement est unique
--   dans les deux sens ; sinon elle ouvre un bloc (champ en L, en U, îlot) ;
-- - angle automatique (17/11) : lignes parallèles au plus long bord droit du contour (bords relevés sur le contour
--   simplifié à 1 m, arêtes consécutives à moins de 8° réunies) quand ce bord compte (au moins 4 × rayon, 3 largeurs
--   et 15 % du tour du champ) ; un autre grand bord droit (au moins 60 % du plus long) n'est pris que s'il donne une
--   note nettement meilleure (15 %) ; angle arrondi au dixième de degré ;
--   sans grand bord droit (champ rond, très biscornu) : recherche libre sur la note = demi-tours, passes courtes
--   (< 2 × rayon), blocs, angle rasant sur la fourrière, double passage estimé (un bord presque parallèle aux passes
--   coûte un rang qui longe la fourrière) ; essai tous les 10°, puis au degré autour du meilleur ; à note égale, le
--   plus petit angle (déterministe) ;
-- - (17/11) un seul véhicule : le rang recalé (qui recouvre son voisin quand la largeur ne tombe pas juste) est mis du
--   côté où il balaie le moins (moins de double passage) ;
-- - plusieurs véhicules : le centre est coupé en bandes jointives, chaque véhicule reçoit le même nombre de passes
--   à sa largeur (bande proportionnelle à la largeur), le reste en plus dans l'ordre des véhicules ; aucune bande
--   ne chevauche la voisine (le dernier rang d'une bande se recale sur son bord).
--
-- Branché par : FieldPlanGenerator.lua (table globale FPPlanRows).
-- ============================================================================================================

FPPlanRows = {}
local R = FPPlanRows

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
R.MIN_INCIDENCE = math.rad(15)
R.GRAZING = math.rad(30)         -- en dessous : angle rasant pénalisé
R.COARSE_STEP = 10
R.FINE_SPAN = 9
R.SIDE_FACTOR = 0.25             -- lignes latérales à ±l/4 : une lanière oubliée n'est rattrapée que si elle fait
                                 -- au moins un quart de largeur (sinon le rang longerait la fourrière pour rien)
R.SIDE_FULL = 0.45               -- (25/11) hors récolte : lignes latérales presque au bord de l'outil (voir R.rows)
R.OVERLAP_WEIGHT = 1.0           -- note : 1 m² travaillé deux fois = 1/l m de route en plus
R.SIDE_SIMPLIFY = 1.0            -- m : simplification du contour avant la recherche des bords droits
R.SIDE_TOL = math.rad(8)         -- écart de cap toléré le long d'un même bord droit
R.SIDE_MIN_SHARE = 0.15          -- plus long bord droit : au moins cette part du tour du champ
R.SIDE_OTHER = 0.6               -- autres bords droits essayés : au moins 60 % du plus long
R.SIDE_GAIN = 0.85               -- un autre bord n'est pris que si sa note vaut moins de 85 % de celle du plus long

-- ------------------------------------------------------------------------------------------------------------
-- Outils : repère tourné
-- ------------------------------------------------------------------------------------------------------------
function R.frame(angleDeg)
    local a = math.rad(angleDeg)
    return { c = math.cos(a), s = math.sin(a), angle = angleDeg }
end

function R.toUV(f, x, z)
    return x * f.c + z * f.s, -x * f.s + z * f.c
end

function R.toXZ(f, u, v)
    return u * f.c - v * f.s, u * f.s + v * f.c
end

-- arêtes de la limite dans le repère tourné ; loops = contours extérieurs, holes = { {poly, band} }
function R.edges(f, loops, outerBand, holes)
    local list = {}
    local vmin, vmax = math.huge, -math.huge
    local function add(poly, band, isHole)
        local n = #poly
        for i = 1, n do
            local a, b = poly[i], poly[i % n + 1]
            local u1, v1 = R.toUV(f, a.x, a.z)
            local u2, v2 = R.toUV(f, b.x, b.z)
            local l = math.sqrt((u2 - u1) ^ 2 + (v2 - v1) ^ 2)
            if l > 1e-9 then
                list[#list + 1] = { u1 = u1, v1 = v1, u2 = u2, v2 = v2, sin = math.abs(v2 - v1) / l, band = band, hole = isHole }
            end
            if not isHole then
                vmin, vmax = math.min(vmin, v1), math.max(vmax, v1)
            end
        end
    end
    for _, poly in ipairs(loops) do
        add(poly, outerBand, false)
    end
    for _, h in ipairs(holes or {}) do
        add(h.poly, h.band, true)
    end
    return list, vmin, vmax
end

-- coupe la droite v = c par un jeu d'arêtes (contours extérieurs ou îlots) : intervalles { a, b, ea, eb }
function R.clip(edges, c, holes)
    local hits = {}
    for _, e in ipairs(edges) do
        if e.hole == holes and (e.v1 > c) ~= (e.v2 > c) then
            local t = (c - e.v1) / (e.v2 - e.v1)
            hits[#hits + 1] = { u = e.u1 + t * (e.u2 - e.u1), e = e }
        end
    end
    table.sort(hits, function(a, b)
        return a.u < b.u
    end)
    local segs = {}
    for i = 1, #hits - 1, 2 do
        local a, b = hits[i], hits[i + 1]
        if b.u - a.u > 1e-6 then
            segs[#segs + 1] = { a = a.u, b = b.u, ea = a.e, eb = b.e }
        end
    end
    return segs
end

-- union d'intervalles ; à chaque bout on garde l'arête et la ligne (centre = true) qui le donnent
local function union(list)
    table.sort(list, function(p, q)
        if p.a ~= q.a then
            return p.a < q.a
        end
        return p.b > q.b
    end)
    local out = {}
    for _, s in ipairs(list) do
        local last = out[#out]
        if last ~= nil and s.a <= last.b + 1e-6 then
            if s.b > last.b then
                last.b, last.eb, last.cb = s.b, s.eb, s.cb
            end
        else
            out[#out + 1] = { a = s.a, b = s.b, ea = s.ea, eb = s.eb, ca = s.ca, cb = s.cb }
        end
    end
    return out
end

-- A moins H (H trié, disjoint)
local function subtract(A, H)
    local out = {}
    for _, s in ipairs(A) do
        local pieces = { { a = s.a, b = s.b, ea = s.ea, eb = s.eb, ca = s.ca, cb = s.cb } }
        for _, h in ipairs(H) do
            local nextPieces = {}
            for _, p in ipairs(pieces) do
                if h.b <= p.a or h.a >= p.b then
                    nextPieces[#nextPieces + 1] = p
                else
                    if h.a > p.a then
                        nextPieces[#nextPieces + 1] = { a = p.a, b = h.a, ea = p.ea, eb = h.ea, ca = p.ca, cb = h.ca }
                    end
                    if h.b < p.b then
                        nextPieces[#nextPieces + 1] = { a = h.b, b = p.b, ea = h.eb, eb = p.eb, ca = h.cb, cb = p.cb }
                    end
                end
            end
            pieces = nextPieces
        end
        for _, p in ipairs(pieces) do
            out[#out + 1] = p
        end
    end
    return out
end

-- morceaux d'une passe en v : ligne centrale + deux lignes latérales à ±side (dans la bande de l'outil) pour le champ
-- (aucune lanière oubliée le long d'un coin rentrant), moins les îlots coupés sur la ligne centrale
function R.clipRow(edges, v, side)
    local lines = { { c = v, center = true } }
    if side > 0 then
        lines[2] = { c = v - side, center = false }
        lines[3] = { c = v + side, center = false }
    end
    local outer, holes = {}, {}
    for _, l in ipairs(lines) do
        for _, s in ipairs(R.clip(edges, l.c, false)) do
            s.ca, s.cb = l.center, l.center
            outer[#outer + 1] = s
        end
        if l.center then
            -- îlots : ligne centrale seulement (la bande du tour d'îlot tient l'outil à distance de l'obstacle)
            for _, s in ipairs(R.clip(edges, l.c, true)) do
                s.ca, s.cb = true, true
                holes[#holes + 1] = s
            end
        end
    end
    return subtract(union(outer), union(holes))
end

-- allongement d'un bout de passe (négatif = raccourci)
local function extension(e, w)
    local real = math.asin(math.min(1, e.sin))
    if e.band <= 1e-6 then
        -- sans fourrière : le coin de l'outil doit rester dans le champ, avec l'angle réel
        return -(w / 2) / math.tan(math.max(real, math.rad(1)))
    end
    local inc = math.max(R.MIN_INCIDENCE, real)
    return math.min((w / 2) / math.tan(inc), e.band / 2)
end

-- passes d'une bande [lo, hi] de largeur d'outil w : liste de positions v
function R.positions(lo, hi, w, n)
    local out = {}
    if hi - lo < 1e-6 then
        return out
    end
    n = n or math.max(1, math.ceil((hi - lo) / w - 1e-6))
    for i = 0, n - 1 do
        local v = lo + w / 2 + i * w
        if v > hi - w / 2 then
            v = hi - w / 2
        end
        if v < lo + w / 2 and n == 1 then
            v = (lo + hi) / 2
        end
        if #out == 0 or v > out[#out] + 1e-6 then
            out[#out + 1] = v
        end
    end
    return out
end

-- passes coupées : { v, u1, u2 (bouts finaux), raw1, raw2 (avant allongement), sin1, sin2 }
-- outerBand = largeur de la bande de fourrière : les lignes latérales n'en sortent pas
-- sideFactor (25/11) : part de la largeur des lignes latérales (défaut SIDE_FACTOR) ; hors récolte le générateur
-- donne SIDE_FULL : une lanière du centre de plus de (0,5 - SIDE_FULL) x largeur le long d'une fourrière qui ondule
-- reçoit sa ligne (elle recouvre la fourrière au lieu de laisser une bande à personne)
function R.rows(edges, positions, w, tick, outerBand, sideFactor)
    local rows = {}
    local side = 0
    if outerBand ~= nil and outerBand > 0 then
        side = math.max(0, math.min(w * (sideFactor or R.SIDE_FACTOR), outerBand - w / 2))
    end
    for _, v in ipairs(positions) do
        local segs = R.clipRow(edges, v, side)
        for _, s in ipairs(segs) do
            if s.b - s.a >= w then
                local a = s.a - (s.ca and extension(s.ea, w) or 0)
                local b = s.b + (s.cb and extension(s.eb, w) or 0)
                if b - a >= w then
                    rows[#rows + 1] = { v = v, u1 = a, u2 = b, raw1 = s.a, raw2 = s.b, sin1 = s.ea.sin, sin2 = s.eb.sin }
                end
            end
        end
        if tick then
            tick(#edges)
        end
    end
    return rows
end

-- (17/11) passes d'une bande seule : le rang recalé (celui qui recouvre son voisin) est mis du côté où les passes
-- balaient le moins de surface (moins de double) ; à égalité, recalé côté hi (comme R.positions)
function R.alignedRows(edges, lo, hi, step, n, width, tick, outerBand, sideFactor)
    local pos = R.positions(lo, hi, step, n)
    local rowsA = R.rows(edges, pos, width, tick, outerBand, sideFactor)
    if #pos < 2 then
        return rowsA, false
    end
    local mirrored = {}
    for i = #pos, 1, -1 do
        mirrored[#mirrored + 1] = lo + hi - pos[i]
    end
    local rowsB = R.rows(edges, mirrored, width, tick, outerBand, sideFactor)
    local function swept(rows)
        local s = 0
        for _, r in ipairs(rows) do
            s = s + (r.u2 - r.u1)
        end
        return s
    end
    if #rowsB <= #rowsA and swept(rowsB) < swept(rowsA) - 0.5 then
        return rowsB, true
    end
    return rowsA, false
end

-- blocs : liste de { rows = {...} } ; rows triées par v puis u
function R.blocks(rows)
    local byV = {}
    local order = {}
    for _, r in ipairs(rows) do
        if byV[r.v] == nil then
            byV[r.v] = {}
            order[#order + 1] = r.v
        end
        table.insert(byV[r.v], r)
    end
    table.sort(order)
    local blocks = {}
    local open = {}
    for _, v in ipairs(order) do
        local segs = byV[v]
        table.sort(segs, function(a, b)
            return a.u1 < b.u1
        end)
        -- recouvrements
        local hitsOfSeg, hitsOfBlock = {}, {}
        for i, s in ipairs(segs) do
            hitsOfSeg[i] = {}
            for j, b in ipairs(open) do
                local last = b.rows[#b.rows]
                if math.min(last.raw2, s.raw2) - math.max(last.raw1, s.raw1) > 0 then
                    table.insert(hitsOfSeg[i], j)
                    hitsOfBlock[j] = (hitsOfBlock[j] or 0) + 1
                end
            end
        end
        local nextOpen = {}
        for i, s in ipairs(segs) do
            local h = hitsOfSeg[i]
            if #h == 1 and hitsOfBlock[h[1]] == 1 then
                local b = open[h[1]]
                table.insert(b.rows, s)
                nextOpen[#nextOpen + 1] = b
            else
                local b = { rows = { s } }
                blocks[#blocks + 1] = b
                nextOpen[#nextOpen + 1] = b
            end
        end
        open = nextOpen
    end
    for i, b in ipairs(blocks) do
        b.index = i
    end
    return blocks
end

-- ------------------------------------------------------------------------------------------------------------
-- Choix de l'angle
-- ------------------------------------------------------------------------------------------------------------

-- note d'un angle (plus petit = meilleur)
function R.score(angle, loops, outerBand, holes, w, radius, tick)
    local f = R.frame(angle)
    local edges, vmin, vmax = R.edges(f, loops, outerBand, holes)
    if vmax <= vmin then
        return math.huge
    end
    local rows = R.rows(edges, R.positions(vmin, vmax, w), w, tick, outerBand)
    local blocks = R.blocks(rows)
    local turnCost = math.pi * radius + w
    local score = #rows * turnCost + #blocks * (60 + 2 * radius)
    for _, r in ipairs(rows) do
        local len = r.u2 - r.u1
        if len < 2 * radius then
            score = score + turnCost * 0.5 + (2 * radius - len) * 2
        end
        for _, s in ipairs({ r.sin1, r.sin2 }) do
            local inc = math.asin(math.min(1, s))
            if inc < R.GRAZING then
                score = score + 20 * (R.GRAZING - inc) / R.GRAZING + (w / 2) / math.tan(math.max(inc, R.MIN_INCIDENCE)) * 0.5
            end
        end
    end
    -- double passage estimé : surface balayée par les rangs moins la surface du centre
    local swept = 0
    for _, r in ipairs(rows) do
        swept = swept + (r.u2 - r.u1) * w
    end
    local area = 0
    for _, poly in ipairs(loops) do
        area = area + FPPlanGeometry.area(poly)
    end
    for _, h in ipairs(holes or {}) do
        area = area - FPPlanGeometry.area(h.poly)
    end
    score = score + R.OVERLAP_WEIGHT * math.max(0, swept - area) / w
    -- petits blocs : chers à rejoindre pour peu de travail
    for _, b in ipairs(blocks) do
        if #b.rows < 3 then
            score = score + (3 - #b.rows) * turnCost
        end
    end
    return score, #rows, #blocks
end

-- bords droits d'un contour fermé : { {length, angle (degrés, modulo 180)} ... }, du plus long au plus court
function R.straightSides(boundary)
    local geo = FPPlanGeometry
    local pts = geo.simplify(geo.clean(boundary), R.SIDE_SIMPLIFY)
    local n = #pts
    if n < 3 then
        return {}, 0
    end
    local heads, lens = {}, {}
    local perimeter = 0
    for i = 1, n do
        heads[i] = geo.heading(pts[i], pts[i % n + 1])
        lens[i] = geo.dist(pts[i], pts[i % n + 1])
        perimeter = perimeter + lens[i]
    end
    -- départ au sommet qui tourne le plus (un bord n'est jamais coupé en deux par le début de la liste)
    local start, bestTurn = 1, -1
    for i = 1, n do
        local t = math.abs(geo.wrap(heads[i] - heads[(i - 2) % n + 1]))
        if t > bestTurn + 1e-9 then
            start, bestTurn = i, t
        end
    end
    local sides = {}
    local k = 0
    while k < n do
        local i0 = (start + k - 1) % n + 1
        local a = pts[i0]
        local len = lens[i0]
        local b = pts[i0 % n + 1]
        k = k + 1
        while k < n do
            local i = (start + k - 1) % n + 1
            local c = pts[i % n + 1]
            local chord = geo.heading(a, c)
            if math.abs(geo.wrap(heads[i] - chord)) > R.SIDE_TOL or math.abs(geo.wrap(geo.heading(a, b) - chord)) > R.SIDE_TOL then
                break
            end
            len = len + lens[i]
            b = c
            k = k + 1
        end
        local ang = math.deg(geo.heading(a, b)) % 180
        sides[#sides + 1] = { length = len, chord = geo.dist(a, b), angle = math.floor(ang * 10 + 0.5) / 10 % 180 }
    end
    table.sort(sides, function(p, q)
        if math.abs(p.length - q.length) > 1e-6 then
            return p.length > q.length
        end
        return p.angle < q.angle
    end)
    return sides, perimeter
end

-- angle des lignes ; boundary (facultatif) = contour du champ : bords droits d'abord, sinon recherche libre ;
-- renvoie angle, note, longueur du bord droit suivi (nil en recherche libre)
function R.bestAngle(loops, outerBand, holes, w, radius, tick, boundary)
    if boundary ~= nil then
        local sides, perimeter = R.straightSides(boundary)
        local top = sides[1]
        if top ~= nil and top.length >= math.max(4 * radius, 3 * w, R.SIDE_MIN_SHARE * perimeter) then
            local best = top.angle
            local bestScore = R.score(best, loops, outerBand, holes, w, radius, tick)
            local chosen = top
            local refScore = bestScore
            for i = 2, #sides do
                local s = sides[i]
                if s.length < R.SIDE_OTHER * top.length then
                    break
                end
                local gap = math.abs((s.angle - top.angle) % 180)
                if math.min(gap, 180 - gap) > 3 then
                    local sc = R.score(s.angle, loops, outerBand, holes, w, radius, tick)
                    if sc < R.SIDE_GAIN * refScore and sc < bestScore - 1e-6 then
                        best, bestScore, chosen = s.angle, sc, s
                    end
                end
            end
            return best, bestScore, chosen.length
        end
    end
    local best, bestScore = 0, math.huge
    local function try(a)
        a = a % 180
        local s = R.score(a, loops, outerBand, holes, w, radius, tick)
        if s < bestScore - 1e-6 or (math.abs(s - bestScore) <= 1e-6 and a < best) then
            best, bestScore = a, s
        end
    end
    for a = 0, 179, R.COARSE_STEP do
        try(a)
    end
    local center = best
    for d = -R.FINE_SPAN, R.FINE_SPAN do
        if d ~= 0 then
            try(center + d)
        end
    end
    return best, bestScore, nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Bandes par véhicule
-- ------------------------------------------------------------------------------------------------------------

-- vehicles = { {width=} ... } ; renvoie { {lo, hi, n} ... } dans l'ordre des véhicules
function R.bands(vmin, vmax, vehicles)
    local W = vmax - vmin
    local nV = #vehicles
    local bands = {}
    if nV == 1 then
        bands[1] = { lo = vmin, hi = vmax, n = math.max(1, math.ceil(W / vehicles[1].width - 1e-6)) }
        return bands
    end
    local sum = 0
    for _, v in ipairs(vehicles) do
        sum = sum + v.width
    end
    local k = math.floor(W / sum + 1e-9)
    local counts = {}
    local covered = 0
    for i, v in ipairs(vehicles) do
        counts[i] = k
        covered = covered + k * v.width
    end
    -- reste à couvrir : rangs en plus qui débordent le moins (essai de toutes les combinaisons, peu nombreuses),
    -- à débord égal le moins de rangs, puis le premier trouvé (ordre des véhicules : déterministe)
    local rest = W - covered
    if rest > 0.01 then
        local best, bestOver, bestN = nil, math.huge, math.huge
        local extra = {}
        local function search(k, width, n)
            if k > nV then
                if width >= rest - 0.01 then
                    local over = width - rest
                    if over < bestOver - 1e-6 or (math.abs(over - bestOver) <= 1e-6 and n < bestN) then
                        best, bestOver, bestN = table.clone and table.clone(extra) or { table.unpack(extra) }, over, n
                    end
                end
                return
            end
            local wv = vehicles[k].width
            for c = 0, math.ceil(rest / wv) do
                extra[k] = c
                search(k + 1, width + c * wv, n + c)
                if width + c * wv >= rest - 0.01 then
                    break
                end
            end
            extra[k] = 0
        end
        if nV <= 6 then
            search(1, 0, 0)
        end
        if best ~= nil then
            for k = 1, nV do
                counts[k] = counts[k] + (best[k] or 0)
            end
        else
            local i = 1
            while covered < W - 0.01 do
                counts[i] = counts[i] + 1
                covered = covered + vehicles[i].width
                i = i % nV + 1
            end
        end
    end
    local lo = vmin
    for j, v in ipairs(vehicles) do
        local hi = math.min(vmax, lo + counts[j] * v.width)
        bands[j] = { lo = lo, hi = hi, n = counts[j] }
        lo = hi
    end
    return bands
end

return R
