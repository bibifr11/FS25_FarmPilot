-- ============================================================================================================
-- FarmPilot : FieldPlanGeometry.lua
-- Géométrie plane du plan de champ : polygones, décalage d'un contour, coins arrondis, découpe, Dubins.
-- 17/11/2026
--
-- Règles appliquées :
-- - pur calcul : aucun appel au jeu, testable hors jeu ;
-- - repère : x et z du monde, angles mathématiques comptés depuis +x vers +z (atan2(dz, dx)) ;
-- - déterministe : aucun tirage, aucun parcours de table par pairs() qui déciderait d'un ordre ;
-- - décalage d'un contour « feu de prairie » : on avance par étapes jusqu'à l'effacement de la prochaine arête,
--   puis les boucles qui se croisent sont séparées et seules celles du bon sens, à la bonne distance, sont gardées ;
-- - les demi-tours sont de simples Dubins (arc, droite, arc) : le catalogue de manœuvres viendra plus tard.
--
-- Branché par : FieldPlanHeadlands.lua, FieldPlanRows.lua, FieldPlanOrder.lua, FieldPlanCoverage.lua,
-- FieldPlanGenerator.lua (table globale FPPlanGeometry).
-- ============================================================================================================

FPPlanGeometry = {}
local G = FPPlanGeometry

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
G.EPS = 1e-9
G.MERGE_DIST = 0.05       -- m : deux sommets plus proches sont fusionnés
G.SPIKE_COS = -0.995      -- demi-tour presque complet sur un sommet = pointe supprimée
G.ARC_STEP = 1.0          -- m : pas des points sur un arc
G.ARC_MAX_ANGLE = math.rad(10)
G.OFFSET_MAX_ITER = 2000

local sqrt, abs, min, max = math.sqrt, math.abs, math.min, math.max
local cos, sin, atan2 = math.cos, math.sin, math.atan2
local PI, TWO_PI = math.pi, 2 * math.pi

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
function G.p(x, z)
    return { x = x, z = z }
end

function G.dist(a, b)
    local dx, dz = b.x - a.x, b.z - a.z
    return sqrt(dx * dx + dz * dz)
end

function G.mod2pi(a)
    local r = a % TWO_PI
    if r < 0 then
        r = r + TWO_PI
    end
    return r
end

-- angle ramené dans ]-pi, pi]
function G.wrap(a)
    local r = G.mod2pi(a)
    if r > PI then
        r = r - TWO_PI
    end
    return r
end

function G.heading(a, b)
    return atan2(b.z - a.z, b.x - a.x)
end

function G.copyPoly(poly)
    local out = {}
    for i = 1, #poly do
        out[i] = { x = poly[i].x, z = poly[i].z }
    end
    return out
end

function G.reverse(poly)
    local out = {}
    local n = #poly
    for i = 1, n do
        out[i] = { x = poly[n + 1 - i].x, z = poly[n + 1 - i].z }
    end
    return out
end

-- aire signée (positive = sens trigonométrique dans le repère x, z)
function G.signedArea(poly)
    local s = 0
    local n = #poly
    for i = 1, n do
        local a = poly[i]
        local b = poly[i % n + 1]
        s = s + (a.x * b.z - b.x * a.z)
    end
    return s / 2
end

function G.area(poly)
    return abs(G.signedArea(poly))
end

function G.length(poly, closed)
    local s = 0
    local n = #poly
    local last = closed and n or n - 1
    for i = 1, last do
        s = s + G.dist(poly[i], poly[i % n + 1])
    end
    return s
end

function G.bbox(polys)
    local x1, z1, x2, z2 = math.huge, math.huge, -math.huge, -math.huge
    for _, poly in ipairs(polys) do
        for _, p in ipairs(poly) do
            x1, z1 = min(x1, p.x), min(z1, p.z)
            x2, z2 = max(x2, p.x), max(z2, p.z)
        end
    end
    return x1, z1, x2, z2
end

function G.centroid(poly)
    local a = G.signedArea(poly)
    if abs(a) < G.EPS then
        local sx, sz = 0, 0
        for _, p in ipairs(poly) do
            sx, sz = sx + p.x, sz + p.z
        end
        return { x = sx / max(1, #poly), z = sz / max(1, #poly) }
    end
    local cx, cz = 0, 0
    local n = #poly
    for i = 1, n do
        local p, q = poly[i], poly[i % n + 1]
        local c = p.x * q.z - q.x * p.z
        cx = cx + (p.x + q.x) * c
        cz = cz + (p.z + q.z) * c
    end
    return { x = cx / (6 * a), z = cz / (6 * a) }
end

-- point dans un polygone (pair-impair)
function G.inside(poly, x, z)
    local c = false
    local n = #poly
    local j = n
    for i = 1, n do
        local a, b = poly[i], poly[j]
        if (a.z > z) ~= (b.z > z) then
            local xi = a.x + (z - a.z) * (b.x - a.x) / (b.z - a.z)
            if x < xi then
                c = not c
            end
        end
        j = i
    end
    return c
end

-- distance d'un point à un segment, et paramètre t (0..1) du pied
function G.distToSegment(px, pz, a, b)
    local dx, dz = b.x - a.x, b.z - a.z
    local l2 = dx * dx + dz * dz
    local t = 0
    if l2 > G.EPS then
        t = ((px - a.x) * dx + (pz - a.z) * dz) / l2
        t = max(0, min(1, t))
    end
    local qx, qz = a.x + t * dx, a.z + t * dz
    local ex, ez = px - qx, pz - qz
    return sqrt(ex * ex + ez * ez), t
end

function G.distToPoly(poly, px, pz, closed)
    local best = math.huge
    local n = #poly
    local last = closed == false and n - 1 or n
    for i = 1, last do
        local d = G.distToSegment(px, pz, poly[i], poly[i % n + 1])
        if d < best then
            best = d
        end
    end
    return best
end

-- intersection propre de deux segments [a,b] et [c,d] : t, u dans ]0,1[ ou nil
function G.segIntersect(a, b, c, d)
    local rx, rz = b.x - a.x, b.z - a.z
    local sx, sz = d.x - c.x, d.z - c.z
    local den = rx * sz - rz * sx
    if abs(den) < 1e-12 then
        return nil
    end
    local qx, qz = c.x - a.x, c.z - a.z
    local t = (qx * sz - qz * sx) / den
    local u = (qx * rz - qz * rx) / den
    if t > 1e-9 and t < 1 - 1e-9 and u > 1e-9 and u < 1 - 1e-9 then
        return t, u
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Nettoyage d'un contour
-- ------------------------------------------------------------------------------------------------------------

-- retire le point de fermeture répété, fusionne les points proches, retire les pointes et les points alignés
function G.clean(poly, mergeDist)
    mergeDist = mergeDist or G.MERGE_DIST
    local pts = {}
    for i = 1, #poly do
        local p = poly[i]
        local last = pts[#pts]
        if last == nil or G.dist(last, p) > mergeDist then
            pts[#pts + 1] = { x = p.x, z = p.z, corner = p.corner }
        end
    end
    while #pts > 1 and G.dist(pts[1], pts[#pts]) <= mergeDist do
        table.remove(pts)
    end
    local changed = true
    local guard = 0
    while changed and #pts >= 3 and guard < 50 do
        changed = false
        guard = guard + 1
        local out = {}
        local n = #pts
        for i = 1, n do
            local a = pts[(i - 2) % n + 1]
            local b = pts[i]
            local c = pts[i % n + 1]
            local ux, uz = b.x - a.x, b.z - a.z
            local vx, vz = c.x - b.x, c.z - b.z
            local lu, lv = sqrt(ux * ux + uz * uz), sqrt(vx * vx + vz * vz)
            local keep = true
            if lu < mergeDist or lv < mergeDist then
                keep = lu >= mergeDist -- garde un seul des deux points trop proches
            else
                local cosA = (ux * vx + uz * vz) / (lu * lv)
                local cross = (ux * vz - uz * vx) / (lu * lv)
                if cosA < G.SPIKE_COS then
                    keep = false -- pointe
                elseif cosA > 0 and abs(cross) < 1e-7 then
                    keep = false -- aligné
                end
            end
            if keep then
                out[#out + 1] = b
            else
                changed = true
            end
        end
        pts = out
    end
    return pts
end

-- polyligne ouverte : fusion des points consécutifs trop proches (le premier et le dernier sont gardés)
function G.cleanOpen(pts, mergeDist)
    mergeDist = mergeDist or G.MERGE_DIST
    local out = {}
    local n = #pts
    for i = 1, n do
        local p = pts[i]
        local last = out[#out]
        if last == nil or G.dist(last, p) > mergeDist then
            out[#out + 1] = p
        elseif i == n and #out > 1 then
            out[#out] = p
        end
    end
    return out
end

-- simplification Douglas-Peucker d'un polygone fermé (garde les vrais coins)
local function dpOpen(pts, i1, i2, tol, keep)
    local a, b = pts[i1], pts[i2]
    local best, bi = -1, nil
    for i = i1 + 1, i2 - 1 do
        local d = G.distToSegment(pts[i].x, pts[i].z, a, b)
        if d > best then
            best, bi = d, i
        end
    end
    if bi ~= nil and best > tol then
        keep[bi] = true
        dpOpen(pts, i1, bi, tol, keep)
        dpOpen(pts, bi, i2, tol, keep)
    end
end

function G.simplify(poly, tol)
    local n = #poly
    if n < 4 then
        return G.copyPoly(poly)
    end
    -- point de départ stable : le plus éloigné du premier point, puis le plus éloigné de celui-ci
    local i0 = 1
    local far, fi = -1, 1
    for i = 1, n do
        local d = G.dist(poly[i0], poly[i])
        if d > far then
            far, fi = d, i
        end
    end
    local far2, fj = -1, 1
    for i = 1, n do
        local d = G.dist(poly[fi], poly[i])
        if d > far2 then
            far2, fj = d, i
        end
    end
    local a, b = min(fi, fj), max(fi, fj)
    if a == b then
        return G.copyPoly(poly)
    end
    -- deux chaînes ouvertes a..b et b..a (en tournant)
    local keep = {}
    keep[a], keep[b] = true, true
    dpOpen(poly, a, b, tol, keep)
    local ext = {}
    for i = b, n do
        ext[#ext + 1] = i
    end
    for i = 1, a do
        ext[#ext + 1] = i
    end
    local extPts = {}
    for k, idx in ipairs(ext) do
        extPts[k] = poly[idx]
    end
    local keep2 = {}
    dpOpen(extPts, 1, #extPts, tol, keep2)
    for k, _ in pairs(keep2) do
        keep[ext[k]] = true
    end
    local out = {}
    for i = 1, n do
        if keep[i] then
            out[#out + 1] = { x = poly[i].x, z = poly[i].z }
        end
    end
    return out
end

-- [FP-DEBUT contour-dents-de-scie]
-- (17/12) contour en dents de scie (détecteur de champ du jeu, bord est du champ 56 au Mechet : sommets aux virages
-- de sens alternés de 30 à 45° sur des arêtes de 3 à 7 m, ±1,3 m autour d'un bord droit). Chaque sommet était un coin
-- vif du 1er tour, avec sa manœuvre, sans la place de la faire. Une suite d'au moins 3 sommets aux virages de sens
-- alternés, reliés par des arêtes courtes (<= maxEdge), est remplacée par son enveloppe côté champ : les creux les
-- plus à l'intérieur sont gardés, les dents qui dépassent retirées. Le contour ne fait que rentrer dans le champ,
-- jamais sortir (rien sur le champ voisin). Suite laissée telle quelle si une dent retirée est à plus de tol de
-- l'enveloppe (vrai décroché) ou si la suite revient en arrière ; une courbe (virages de même sens) et une marche seule
-- (2 sommets, H.flatten) ne sont pas touchées. Renvoie le polygone et le nombre de sommets retirés.
function G.dezigzag(poly, maxEdge, tol)
    local n = #poly
    if n < 5 then
        return G.copyPoly(poly), 0
    end
    local turn = {}
    for i = 1, n do
        local a, b, c = poly[(i - 2) % n + 1], poly[i], poly[i % n + 1]
        turn[i] = G.wrap(G.heading(b, c) - G.heading(a, b))
    end
    local minTurn = math.rad(3)
    local link, all = {}, true
    for i = 1, n do
        local j = i % n + 1
        link[i] = G.dist(poly[i], poly[j]) <= maxEdge and abs(turn[i]) >= minTurn and abs(turn[j]) >= minTurn
            and turn[i] * turn[j] < 0
        all = all and link[i]
    end
    if all then
        return G.copyPoly(poly), 0
    end
    local sig = G.signedArea(poly) >= 0 and 1 or -1 -- côté du champ : à gauche du sens de parcours si l'aire est positive
    local drop, removed = {}, 0
    for i = 1, n do
        if link[i] and not link[(i - 2) % n + 1] then
            local idx, k = { i }, i
            while link[k] do
                k = k % n + 1
                idx[#idx + 1] = k
            end
            local A, Bq = poly[idx[1]], poly[idx[#idx]]
            local dx, dz = Bq.x - A.x, Bq.z - A.z
            local L = sqrt(dx * dx + dz * dz)
            if #idx >= 3 and L > 1e-6 then
                local ux, uz = dx / L, dz / L
                local nx, nz = -uz * sig, ux * sig -- vers l'intérieur du champ
                local T, Sn, mono = {}, {}, true
                for m, id in ipairs(idx) do
                    local p = poly[id]
                    T[m] = (p.x - A.x) * ux + (p.z - A.z) * uz
                    Sn[m] = (p.x - A.x) * nx + (p.z - A.z) * nz
                    if m > 1 and T[m] < T[m - 1] - 0.05 then
                        mono = false
                    end
                end
                if mono then
                    -- enveloppe côté champ (la plus à l'intérieur) : chaque sommet de la suite est dessus ou dehors
                    local hull = {}
                    for m = 1, #idx do
                        while #hull >= 2 do
                            local h1, h2 = hull[#hull - 1], hull[#hull]
                            local cr = (T[h2] - T[h1]) * (Sn[m] - Sn[h1]) - (Sn[h2] - Sn[h1]) * (T[m] - T[h1])
                            if cr >= -1e-9 then
                                table.remove(hull)
                            else
                                break
                            end
                        end
                        hull[#hull + 1] = m
                    end
                    local onHull = {}
                    for _, m in ipairs(hull) do
                        onHull[m] = true
                    end
                    local ok, hi = true, 1
                    for m = 2, #idx - 1 do
                        if not onHull[m] then
                            while hull[hi + 1] < m do
                                hi = hi + 1
                            end
                            local p = poly[idx[m]]
                            if G.distToSegment(p.x, p.z, poly[idx[hull[hi]]], poly[idx[hull[hi + 1]]]) > tol then
                                ok = false
                                break
                            end
                        end
                    end
                    if ok then
                        for m = 2, #idx - 1 do
                            if not onHull[m] and not drop[idx[m]] then
                                drop[idx[m]] = true
                                removed = removed + 1
                            end
                        end
                    end
                end
            end
        end
    end
    local out = {}
    for i = 1, n do
        if not drop[i] then
            out[#out + 1] = { x = poly[i].x, z = poly[i].z }
        end
    end
    if #out < 3 then
        return G.copyPoly(poly), 0
    end
    return out, removed
end
-- [FP-FIN contour-dents-de-scie]

-- ------------------------------------------------------------------------------------------------------------
-- Séparation des boucles d'un contour qui se croise
-- ------------------------------------------------------------------------------------------------------------

-- renvoie la liste des boucles simples obtenues en coupant le contour à chaque croisement
function G.splitLoops(poly, tick)
    local n = #poly
    -- croisements par arête : { t, id }
    local cuts = {}
    for i = 1, n do
        cuts[i] = {}
    end
    local nodes = 0
    for i = 1, n do
        local a, b = poly[i], poly[i % n + 1]
        for j = i + 2, n do
            if not (i == 1 and j == n) then
                local c, d = poly[j], poly[j % n + 1]
                local t, u = G.segIntersect(a, b, c, d)
                if t ~= nil then
                    nodes = nodes + 1
                    local px, pz = a.x + t * (b.x - a.x), a.z + t * (b.z - a.z)
                    table.insert(cuts[i], { t = t, id = nodes, x = px, z = pz })
                    table.insert(cuts[j], { t = u, id = nodes, x = px, z = pz })
                end
            end
        end
        if tick then
            tick(n - i)
        end
    end
    if nodes == 0 then
        return { G.copyPoly(poly) }
    end
    -- suite augmentée
    local seq = {}
    local where = {} -- id -> { indice1, indice2 }
    for i = 1, n do
        seq[#seq + 1] = { x = poly[i].x, z = poly[i].z }
        local list = cuts[i]
        table.sort(list, function(p, q)
            if p.t ~= q.t then
                return p.t < q.t
            end
            return p.id < q.id
        end)
        for _, c in ipairs(list) do
            seq[#seq + 1] = { x = c.x, z = c.z, node = c.id }
            local w = where[c.id]
            if w == nil then
                where[c.id] = { #seq }
            else
                w[2] = #seq
            end
        end
    end
    local m = #seq
    local twin = {}
    for id = 1, nodes do
        local w = where[id]
        twin[w[1]] = w[2]
        twin[w[2]] = w[1]
    end
    local used = {}
    local loops = {}
    for s = 1, m do
        if not used[s] then
            local loop = {}
            local k = s
            local guard = 0
            repeat
                used[k] = true
                loop[#loop + 1] = { x = seq[k].x, z = seq[k].z }
                if twin[k] ~= nil then
                    k = twin[k]
                    used[k] = true
                end
                k = k % m + 1
                guard = guard + 1
            until k == s or guard > 4 * m or (used[k] and twin[k] == nil)
            if #loop >= 3 then
                loops[#loops + 1] = loop
            end
        end
    end
    return loops
end

-- ------------------------------------------------------------------------------------------------------------
-- Décalage d'un contour fermé vers la gauche de ses arêtes (intérieur d'un polygone de sens trigonométrique)
-- ------------------------------------------------------------------------------------------------------------
local function leftNormal(a, b)
    local dx, dz = b.x - a.x, b.z - a.z
    local l = sqrt(dx * dx + dz * dz)
    if l < G.EPS then
        return 0, 0, 0
    end
    return -dz / l, dx / l, l
end

-- renvoie une liste de boucles (même sens que l'entrée), éventuellement vide si le contour disparaît
function G.offsetLeft(poly, d, tick)
    local pts = G.clean(poly)
    if #pts < 3 or d <= 0 then
        return #pts >= 3 and { pts } or {}
    end
    local sign = G.signedArea(pts) >= 0 and 1 or -1
    local remaining = d
    local iter = 0
    while remaining > 1e-9 and iter < G.OFFSET_MAX_ITER do
        iter = iter + 1
        local n = #pts
        if n < 3 then
            return {}
        end
        -- vecteurs de coin
        local mx, mz = {}, {}
        local nx, nz, len = {}, {}, {}
        for i = 1, n do
            nx[i], nz[i], len[i] = leftNormal(pts[i], pts[i % n + 1])
        end
        local bad = false
        for i = 1, n do
            local ip = (i - 2) % n + 1
            local ax, az = nx[ip], nz[ip]
            local bx, bz = nx[i], nz[i]
            local den = 1 + ax * bx + az * bz
            if den < 1e-6 then
                bad = true
                mx[i], mz[i] = 0, 0
            else
                mx[i], mz[i] = (ax + bx) / den, (az + bz) / den
            end
        end
        if bad then
            pts = G.clean(pts)
            continue
        end
        -- prochaine arête qui s'efface
        local step = remaining
        for i = 1, n do
            local j = i % n + 1
            local l = len[i]
            if l > G.EPS then
                local ux, uz = (pts[j].x - pts[i].x) / l, (pts[j].z - pts[i].z) / l
                local rate = (mx[j] - mx[i]) * ux + (mz[j] - mz[i]) * uz
                if rate < -1e-12 then
                    local s = l / -rate
                    if s < step then
                        step = s
                    end
                end
            end
        end
        for i = 1, n do
            pts[i] = { x = pts[i].x + step * mx[i], z = pts[i].z + step * mz[i] }
        end
        remaining = remaining - step
        -- fusion des arêtes effacées
        local merged = {}
        for i = 1, n do
            local p = pts[i]
            local last = merged[#merged]
            if last ~= nil and G.dist(last, p) < 1e-6 then
                last.x, last.z = (last.x + p.x) / 2, (last.z + p.z) / 2
            else
                merged[#merged + 1] = p
            end
        end
        while #merged > 1 and G.dist(merged[1], merged[#merged]) < 1e-6 do
            table.remove(merged)
        end
        pts = G.clean(merged, 1e-6)
        if tick then
            tick(n)
        end
    end
    if #pts < 3 then
        return {}
    end
    -- séparation des boucles et tri
    local loops = G.splitLoops(pts, tick)
    local out = {}
    local tol = max(0.01, d * 0.02)
    for _, loop in ipairs(loops) do
        local a = G.signedArea(loop)
        if a * sign > 1.0 then
            local ok = true
            for _, p in ipairs(loop) do
                if G.distToPoly(poly, p.x, p.z, true) < d - tol then
                    ok = false
                    break
                end
            end
            if ok then
                out[#out + 1] = G.clean(loop)
            end
        end
    end
    -- ordre stable : la plus grande d'abord
    table.sort(out, function(p, q)
        local ap, aq = G.area(p), G.area(q)
        if ap ~= aq then
            return ap > aq
        end
        return p[1].x < q[1].x
    end)
    return out
end

-- décalage vers l'intérieur (d > 0) d'un polygone quel que soit son sens
-- [FP-DEBUT plan-dans-le-champ]
G.INSIDE_TOL = 0.05   -- m : au ras du bord compte encore comme dedans
G.INSIDE_STEP = 0.25  -- m entre deux points vérifiés d'un segment
-- true si tout le segment a-b reste dans le contour (pas seulement ses bouts)
function G.segInside(poly, a, b)
    local n = math.max(1, math.ceil(G.dist(a, b) / G.INSIDE_STEP))
    -- parti de l'intérieur, rien à vérifier avant le premier bord croisé (aucun bord croisé : tout est dedans)
    local k0 = 0
    if G.inside(poly, a.x, a.z) then
        local first = 2
        local rx, rz = b.x - a.x, b.z - a.z
        local m = #poly
        for i = 1, m do
            local c, d = poly[i], poly[i < m and i + 1 or 1]
            local sx, sz = d.x - c.x, d.z - c.z
            local den = rx * sz - rz * sx
            local qx, qz = c.x - a.x, c.z - a.z
            if den > 1e-12 or den < -1e-12 then
                local t, u = (qx * sz - qz * sx) / den, (qx * rz - qz * rx) / den
                if t > -1e-6 and t < first and u > -1e-6 and u < 1 + 1e-6 then
                    first = t
                end
            elseif math.abs(qx * rz - qz * rx) < 1e-6 then
                first = 0 -- bord sur la même droite : tout vérifier
            end
        end
        if first > 1 + 1e-6 then
            return true
        end
        k0 = math.max(0, math.floor(first * n) - 1)
    end
    for k = k0, n do
        local x, z = a.x + (b.x - a.x) * k / n, a.z + (b.z - a.z) * k / n
        if not G.inside(poly, x, z) and G.distToPoly(poly, x, z, true) > G.INSIDE_TOL then
            return false
        end
    end
    return true
end

-- true si tout le contour fermé pts reste dans poly
function G.loopInside(poly, pts)
    for i, p in ipairs(pts) do
        if not G.segInside(poly, p, pts[i % #pts + 1]) then
            return false
        end
    end
    return true
end

-- true si le segment a-b garde margin m avec le bord, sauf à moins de near m d'un des deux bouts du chemin (p0, p1)
function G.segClear(poly, a, b, margin, p0, p1, near)
    local n = math.max(1, math.ceil(G.dist(a, b)))
    for k = 0, n do
        local p = { x = a.x + (b.x - a.x) * k / n, z = a.z + (b.z - a.z) * k / n }
        if G.dist(p, p0) > near and G.dist(p, p1) > near and G.distToPoly(poly, p.x, p.z, true) < margin - 0.1 then
            return false
        end
    end
    return true
end

G.PATH_BIG = 10000 -- points du contour x points du chemin : au-delà, chemin calculé en plusieurs images
-- f() fait une fois et gardé (calcul étalé sans coroutine : une image peut s'arrêter entre deux morceaux) ; petit
-- contour, ou hors calcul étalé : appel simple
G.PATH_STEP = 15    -- points essayés d'un coup, au plus
local function piece(big, sig, f)
    if not big or FPPlan == nil or FPPlan.rp == nil then
        return f()
    end
    local ok, res = FPPlan.memoCall(sig, false, f)
    if not ok then
        error(res, 0)
    end
    return res
end

-- chemin de a à b sans sortir du contour, à margin m du bord (demi-largeur de l'outil) sauf près de ses deux bouts :
-- droit s'il passe, sinon le long du bord à cette distance, par le côté le plus court, puis raccourci là où une droite
-- passe ; passage trop étroit : moitié de la marge, puis 1 m, puis juste dans le champ
-- -> points après a (b compris) ; nil si aucun chemin (a ou b hors du champ)
function G.insidePath(poly, a, b, margin, tick)
    margin = margin or 0
    for _, m in ipairs({ margin, margin / 2, 1, 0.3, 0 }) do
        if m <= margin then
            local near = 2 * m
            local function fits(p, q)
                return G.segInside(poly, p, q) and (m == 0 or G.segClear(poly, p, q, m, a, b, near))
            end
            if fits(a, b) then
                return { b }
            end
            -- 0 : le contour lui-même, toujours possible
            local huge = #poly * #poly > G.PATH_BIG
            local loops = m == 0 and { poly } or piece(huge, "bord|" .. m, function()
                return G.offsetInside(poly, m, tick)
            end)
            for li, loop in ipairs(loops) do
                local pts = { a }
                for _, p in ipairs((G.shortArc(loop, a, b))) do
                    pts[#pts + 1] = p
                end
                pts[#pts + 1] = b
                local big = #pts * #poly > G.PATH_BIG
                local out, i, ok = {}, 1, true
                while i < #pts and ok do
                    if tick then
                        tick(#poly)
                    end
                    local i0 = i
                    -- plus loin point visible d'ici, cherché par paquets de G.PATH_STEP points
                    local j, found = #pts, false
                    while not found do
                        local k0 = j
                        local k = piece(big, string.format("chemin|%s|%d|%d|%d", m, li, i0, k0), function()
                            local k = k0
                            while k > i0 and k > k0 - G.PATH_STEP and not fits(pts[i0], pts[k]) do
                                k = k - 1
                            end
                            return k
                        end)
                        found = k <= i0 or k > k0 - G.PATH_STEP
                        j = k
                    end
                    ok = j > i
                    if ok then
                        out[#out + 1] = pts[j]
                        i = j
                    end
                end
                if ok then
                    return out
                end
            end
        end
    end
    return nil
end
-- [FP-FIN plan-dans-le-champ]

function G.offsetInside(poly, d, tick)
    if G.signedArea(poly) >= 0 then
        return G.offsetLeft(poly, d, tick)
    end
    local loops = G.offsetLeft(G.reverse(poly), d, tick)
    for i, l in ipairs(loops) do
        loops[i] = G.reverse(l)
    end
    return loops
end

-- décalage vers l'extérieur : la plus grande boucle obtenue (contour d'îlot)
function G.offsetOutside(poly, d, tick)
    local ccw = G.signedArea(poly) >= 0
    local p = ccw and G.reverse(poly) or G.copyPoly(poly)
    local loops = G.offsetLeft(p, d, tick)
    if #loops == 0 then
        return nil
    end
    local best = loops[1]
    for i = 2, #loops do
        if G.area(loops[i]) > G.area(best) then
            best = loops[i]
        end
    end
    if ccw then
        best = G.reverse(best)
    end
    return best
end

-- ------------------------------------------------------------------------------------------------------------
-- Coins arrondis
-- ------------------------------------------------------------------------------------------------------------

-- points d'un arc de centre c, rayon r, de l'angle a0 sur un balayage signé da (sans le premier point)
function G.arcPoints(cx, cz, r, a0, da, out, attrs)
    local steps = math.max(1, math.ceil(max(abs(da) * r / G.ARC_STEP, abs(da) / G.ARC_MAX_ANGLE)))
    for k = 1, steps do
        local a = a0 + da * k / steps
        local p = { x = cx + r * cos(a), z = cz + r * sin(a) }
        if attrs then
            for key, v in pairs(attrs) do
                p[key] = v
            end
        end
        out[#out + 1] = p
    end
end

-- polygone à coins vifs -> polyligne fermée aux coins arrondis.
-- radiusFn(i, convexe) donne le rayon voulu au sommet i ; minRadius = en dessous, le coin reste vif (corner = true).
-- renvoie la polyligne et le nombre de coins restés vifs
function G.roundCorners(poly, radiusFn, minRadius)
    local n = #poly
    local ccw = G.signedArea(poly) >= 0
    local turn, tdist, want, isConvex = {}, {}, {}, {}
    local len = {}
    for i = 1, n do
        len[i] = G.dist(poly[i], poly[i % n + 1])
    end
    for i = 1, n do
        local a = poly[(i - 2) % n + 1]
        local b = poly[i]
        local c = poly[i % n + 1]
        local phi = G.wrap(G.heading(b, c) - G.heading(a, b))
        turn[i] = phi
        local convex = (phi > 0) == ccw
        isConvex[i] = convex
        local r = radiusFn(i, convex)
        want[i] = r
        tdist[i] = r * math.tan(abs(phi) / 2)
    end
    -- place disponible sur chaque arête, partagée entre ses deux coins
    local scale = {}
    for i = 1, n do
        scale[i] = 1
    end
    for i = 1, n do
        local j = i % n + 1
        local need = tdist[i] + tdist[j]
        -- (17/11) coin saillant contre coin rentrant : le rentrant cède d'abord sa place (le saillant garde son rayon)
        if need > len[i] and isConvex[i] ~= isConvex[j] then
            local cv, cc = isConvex[i] and i or j, isConvex[i] and j or i
            if tdist[cv] < len[i] and tdist[cc] > G.EPS then
                scale[cc] = min(scale[cc], (len[i] - tdist[cv]) / tdist[cc])
                need = 0
            end
        end
        if need > len[i] and need > G.EPS then
            local s = len[i] / need
            scale[i] = min(scale[i], s)
            scale[j] = min(scale[j], s)
        end
    end
    local out = {}
    local sharp = 0
    for i = 1, n do
        local b = poly[i]
        local phi = turn[i]
        local r = want[i] * scale[i]
        if abs(phi) < 1e-3 or r < 0.05 then
            out[#out + 1] = { x = b.x, z = b.z }
        elseif r < minRadius and abs(phi) > math.rad(20) then
            out[#out + 1] = { x = b.x, z = b.z, corner = true }
            sharp = sharp + 1
        else
            local t = r * math.tan(abs(phi) / 2)
            local a = poly[(i - 2) % n + 1]
            local hin = G.heading(a, b)
            local px, pz = b.x - t * cos(hin), b.z - t * sin(hin)
            -- centre à gauche (virage à gauche) ou à droite
            local side = phi > 0 and 1 or -1
            local cx, cz = px + side * r * -sin(hin), pz + side * r * cos(hin)
            local a0 = atan2(pz - cz, px - cx)
            out[#out + 1] = { x = px, z = pz }
            G.arcPoints(cx, cz, r, a0, phi, out)
        end
    end
    return G.clean(out, 0.05), sharp
end

-- ------------------------------------------------------------------------------------------------------------
-- Polylignes : rééchantillonnage et projection
-- ------------------------------------------------------------------------------------------------------------

-- ajoute des points pour qu'aucun écart ne dépasse step (les sommets d'origine sont gardés)
function G.densify(pts, step, closed)
    local out = {}
    local n = #pts
    local last = closed and n or n - 1
    for i = 1, n do
        out[#out + 1] = pts[i]
        if i <= last then
            local a, b = pts[i], pts[i % n + 1]
            local d = G.dist(a, b)
            local k = math.ceil(d / step)
            for s = 1, k - 1 do
                local t = s / k
                out[#out + 1] = { x = a.x + t * (b.x - a.x), z = a.z + t * (b.z - a.z) }
            end
        end
    end
    return out
end

-- projection d'un point sur une polyligne fermée : indice d'arête, t, point, distance
function G.project(pts, px, pz)
    local best, bi, bt = math.huge, 1, 0
    local n = #pts
    for i = 1, n do
        local d, t = G.distToSegment(px, pz, pts[i], pts[i % n + 1])
        if d < best then
            best, bi, bt = d, i, t
        end
    end
    local a, b = pts[bi], pts[bi % n + 1]
    return bi, bt, { x = a.x + bt * (b.x - a.x), z = a.z + bt * (b.z - a.z) }, best
end

-- abscisse curviligne cumulée d'une polyligne fermée
function G.cumul(pts)
    local s = { 0 }
    local n = #pts
    for i = 1, n do
        s[i + 1] = s[i] + G.dist(pts[i], pts[i % n + 1])
    end
    return s
end

-- point d'une polyligne fermée situé à adv mètres en avant de la projection de (px, pz)
function G.ahead(pts, px, pz, adv)
    local n = #pts
    local i, t = G.project(pts, px, pz)
    local cum = G.cumul(pts)
    local total = cum[n + 1]
    if total <= G.EPS then
        return { x = px, z = pz }
    end
    local s = (cum[i] + t * (cum[i + 1] - cum[i]) + adv) % total
    for k = 1, n do
        if s <= cum[k + 1] then
            local l = cum[k + 1] - cum[k]
            local u = l > G.EPS and (s - cum[k]) / l or 0
            local a, b = pts[k], pts[k % n + 1]
            return { x = a.x + u * (b.x - a.x), z = a.z + u * (b.z - a.z) }
        end
    end
    return { x = pts[1].x, z = pts[1].z }
end

-- tour complet d'une polyligne fermée à partir de la projection de (px, pz) : liste ouverte, premier = dernier
function G.loopFrom(pts, px, pz)
    local n = #pts
    local i, _, q = G.project(pts, px, pz)
    local out = { { x = q.x, z = q.z } }
    for k = 1, n do
        local idx = (i + k - 1) % n + 1
        local p = pts[idx]
        if G.dist(p, out[#out]) > 0.05 then
            out[#out + 1] = { x = p.x, z = p.z, corner = p.corner }
        end
    end
    if G.dist(q, out[#out]) > 0.05 then
        out[#out + 1] = { x = q.x, z = q.z }
    end
    return out
end

-- portion la plus courte d'une polyligne fermée entre les projections de deux points
function G.shortArc(pts, a, b)
    local n = #pts
    local ia, ta, qa = G.project(pts, a.x, a.z)
    local ib, tb, qb = G.project(pts, b.x, b.z)
    local cum = G.cumul(pts)
    local total = cum[n + 1]
    local sa = cum[ia] + ta * (cum[ia + 1] - cum[ia])
    local sb = cum[ib] + tb * (cum[ib + 1] - cum[ib])
    local fwd = (sb - sa) % total
    local out = { qa }
    if fwd <= total - fwd then
        -- en avant : sommets ia+1, ia+2, ... jusqu'à ib (compris)
        if not (ia == ib and tb >= ta) then
            local k = ia
            for _ = 1, n do
                k = k % n + 1
                out[#out + 1] = { x = pts[k].x, z = pts[k].z }
                if k == ib then
                    break
                end
            end
        end
    else
        -- en arrière : sommets ia, ia-1, ... jusqu'à ib+1 (compris)
        if not (ia == ib and tb <= ta) then
            local k = ia
            local stop = ib % n + 1
            for _ = 1, n do
                out[#out + 1] = { x = pts[k].x, z = pts[k].z }
                if k == stop then
                    break
                end
                k = (k - 2) % n + 1
            end
        end
    end
    out[#out + 1] = qb
    return G.cleanOpen(out, 0.05), math.min(fwd, total - fwd)
end

-- ------------------------------------------------------------------------------------------------------------
-- Dubins (chemin le plus court en marche avant : arcs de rayon r et droite)
-- ------------------------------------------------------------------------------------------------------------
local WORDS = { "LSL", "RSR", "LSR", "RSL", "RLR", "LRL" }

local function dubinsWord(word, alpha, beta, d)
    local sa, sb, ca, cb = sin(alpha), sin(beta), cos(alpha), cos(beta)
    local cab = cos(alpha - beta)
    local M = G.mod2pi
    if word == "LSL" then
        local tmp = 2 + d * d - 2 * cab + 2 * d * (sa - sb)
        if tmp < 0 then
            return nil
        end
        local th = atan2(cb - ca, d + sa - sb)
        return M(-alpha + th), sqrt(tmp), M(beta - th)
    elseif word == "RSR" then
        local tmp = 2 + d * d - 2 * cab + 2 * d * (sb - sa)
        if tmp < 0 then
            return nil
        end
        local th = atan2(ca - cb, d - sa + sb)
        return M(alpha - th), sqrt(tmp), M(-beta + th)
    elseif word == "LSR" then
        local tmp = -2 + d * d + 2 * cab + 2 * d * (sa + sb)
        if tmp < 0 then
            return nil
        end
        local p = sqrt(tmp)
        local th = atan2(-ca - cb, d + sa + sb) - atan2(-2, p)
        return M(-alpha + th), p, M(-M(beta) + th)
    elseif word == "RSL" then
        local tmp = d * d - 2 + 2 * cab - 2 * d * (sa + sb)
        if tmp < 0 then
            return nil
        end
        local p = sqrt(tmp)
        local th = atan2(ca + cb, d - sa - sb) - atan2(2, p)
        return M(alpha - th), p, M(beta - th)
    elseif word == "RLR" then
        local tmp = (6 - d * d + 2 * cab + 2 * d * (sa - sb)) / 8
        if abs(tmp) > 1 then
            return nil
        end
        local p = M(TWO_PI - math.acos(tmp))
        local t = M(alpha - atan2(ca - cb, d - sa + sb) + p / 2)
        return t, p, M(alpha - beta - t + p)
    else -- LRL
        local tmp = (6 - d * d + 2 * cab + 2 * d * (sb - sa)) / 8
        if abs(tmp) > 1 then
            return nil
        end
        local p = M(TWO_PI - math.acos(tmp))
        local t = M(-alpha - atan2(ca - cb, d + sa - sb) + p / 2)
        return t, p, M(M(beta) - alpha - t + p)
    end
end

-- suit un mot de Dubins depuis (x, z, h) ; renvoie les points (sans le départ) et la pose finale
local function followWord(word, x, z, h, segs, r, step)
    local pts = {}
    for k = 1, 3 do
        local c = string.sub(word, k, k)
        local l = segs[k] * r
        if l > 1e-6 then
            local n = math.max(1, math.ceil(l / step))
            if c == "S" then
                local sx, sz = x, z
                for s = 1, n do
                    local t = l * s / n
                    pts[#pts + 1] = { x = sx + t * cos(h), z = sz + t * sin(h) }
                end
                x, z = sx + l * cos(h), sz + l * sin(h)
            else
                local side = c == "L" and 1 or -1
                local cx, cz = x - side * r * sin(h), z + side * r * cos(h)
                local a0 = atan2(z - cz, x - cx)
                local da = side * segs[k]
                for s = 1, n do
                    local a = a0 + da * s / n
                    pts[#pts + 1] = { x = cx + r * cos(a), z = cz + r * sin(a) }
                end
                x, z = cx + r * cos(a0 + da), cz + r * sin(a0 + da)
                h = h + da
            end
        end
    end
    return pts, x, z, h
end

-- chemin de Dubins de (p0, h0) à (p1, h1), points espacés d'au plus step (sans le départ, avec l'arrivée)
function G.dubins(p0, h0, p1, h1, r, step)
    step = step or 1.5
    local dx, dz = p1.x - p0.x, p1.z - p0.z
    local D = sqrt(dx * dx + dz * dz)
    local th = atan2(dz, dx)
    local d = D / r
    local alpha, beta = G.mod2pi(h0 - th), G.mod2pi(h1 - th)
    local best, bestLen = nil, math.huge
    for _, w in ipairs(WORDS) do
        local t, p, q = dubinsWord(w, alpha, beta, d)
        if t ~= nil then
            local l = (t + p + q) * r
            if l < bestLen then
                local pts, x, z, h = followWord(w, p0.x, p0.z, h0, { t, p, q }, r, step)
                -- contrôle : l'arrivée doit tomber juste
                if abs(x - p1.x) + abs(z - p1.z) < 0.05 * r + 0.01 and abs(G.wrap(h - h1)) < 0.02 then
                    best, bestLen = pts, l
                end
            end
        end
    end
    if best == nil then
        best = { { x = p1.x, z = p1.z } }
        bestLen = D
    else
        best[#best] = { x = p1.x, z = p1.z }
    end
    return best, bestLen
end

return G
