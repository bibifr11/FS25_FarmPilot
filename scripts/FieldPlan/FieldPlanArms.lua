-- ============================================================================================================
-- FarmPilot : FieldPlanArms.lua
-- Pulvérisateur à rampe : demi-largeur permise de chaque bras le long du plan (obstacles, bord, îlots).
-- 07/12/2026
--
-- Règles appliquées :
-- - le plan ne change pas (lignes, tours, liaisons) ; chaque point reçoit seulement, quand il le faut, armL et/ou
--   armR = demi-largeur permise du bras gauche / droit en mètres depuis le centre de l'outil ; absent = bras ouvert ;
-- - gauche et droite sont celles du véhicule (x local + = gauche, comme le jeu) ; en recul les côtés sont ceux du
--   véhicule, pas ceux du sens de marche ;
-- - espace libre d'un côté = le plus petit de :
--     obstacle fixe (arbre, haie, poteau, bâtiment) sondé dans la bande balayée par le bras, moins MARGIN ;
--     bord du champ (seulement si EDGE_ARMS, et si le bras déborderait de plus de EDGE_TOL) : par défaut le bras
--     déborde du champ sans se replier tant que la sonde ne trouve rien (haie, arbre, clôture, poteau le replient) ;
--     îlot du champ (moins ISLAND_MARGIN) seulement si ISLAND_ARMS : par défaut un îlot (terre nue autour d'un poteau,
--     d'un arbre) ne replie pas le bras, seul l'obstacle que la sonde trouve dedans le replie ; chaque îlot est sondé
--     une fois en entier et le journal dit ce qui y a été trouvé ;
-- - un repli de moins de MIN_FOLD n'est pas demandé ;
-- - la limite est posée AHEAD m avant le passage étroit ; elle est gardée après lui : BEHIND_WORK m sur un morceau
--   travaillé en marche avant (la tâche y suit l'outil : la rampe a passé l'obstacle quand le point est passé),
--   BEHIND m ailleurs (outil levé, raccord, manœuvre, recul : la tâche peut suivre le tracteur, la rampe est
--   derrière lui) ; deux passages étroits à moins de HOLD m l'un de l'autre n'en font qu'un (pas de réouverture
--   entre les deux) ; jamais par-dessus un demi-tour calculé sur place (repère liveTurn) ;
-- - sonde des obstacles : une boîte large d'abord (tout le bras), puis recherche par moitiés seulement s'il y a
--   quelque chose (bandes de SCAN cases, puis moitiés) ; calcul fait par paquets de CHUNK morceaux (unités gardées du calcul étalé) ;
-- - relevé des zones non faites (A.missedZones) : écrit au journal seulement, rien n'est changé dans le plan ;
-- - PUR CALCUL sauf A.probe (lecture du jeu) : A.compute se teste hors jeu avec une sonde donnée.
--
-- API : FPPlanArms.compute(ctx, wps) -> res ; FPPlanArms.apply(wps, res) -> nombre de points limités ;
--       FPPlanArms.describe(res) -> lignes de journal ; FPPlanArms.probe(x, z, ry, halfAcross, halfAlong, low, high) ;
--       FPPlanArms.missedZones(grid, cnt, minArea) -> zones.
-- ctx = { half (demi-largeur ouverte), boundary, islands = { poly... }, probe = fn | nil, call = fn(sig, fn, ...) | nil }
--
-- Lu par : Tasks/FieldWorkTaskArmsField.lua (io:armsFieldLimit). Branché par : FieldPlanGenerator.lua.
-- ============================================================================================================

FPPlanArms = {}
local A = FPPlanArms

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
A.STEP = 0.5           -- m : finesse de la recherche en travers
A.SCAN = 8             -- cases par bande de recherche
A.MARGIN = 0.5         -- m retirés de l'espace libre devant un obstacle
A.EDGE_TOL = 2.0       -- m : débord toléré au-delà du bord du champ sans replier (seulement si EDGE_ARMS)
A.EDGE_ARMS = false    -- true : le bord du champ replie le bras ; false : seul l'obstacle sondé le replie
A.EDGE_KEEP = 0.3      -- m gardés au-delà du bord quand le bras est replié pour lui
A.ISLAND_MARGIN = 0.3  -- m retirés de l'espace libre devant un îlot (seulement si ISLAND_ARMS)
A.ISLAND_ARMS = false  -- true : le bord d'un îlot replie le bras ; false : seul l'obstacle sondé dans l'îlot le replie
A.ISLAND_PAD = 0.5     -- m ajoutés autour d'un îlot pour le sonder
A.ISLAND_LOG = 20      -- îlots écrits au journal au plus
A.MIN_FOLD = 0.75      -- m : repli plus petit que ça = pas de repli
A.AHEAD = 5.0          -- m : limite posée avant le passage étroit
A.BEHIND = 10.0        -- m : limite gardée après le passage étroit, hors travail en marche avant
A.BEHIND_WORK = 3.0    -- m : limite gardée après le passage étroit sur un morceau travaillé en marche avant
A.HOLD = 20.0          -- m : deux passages étroits plus proches que ça = un seul
A.QUANT = 0.5          -- m : valeurs arrondies par en dessous
A.MAX_PIECE = 6.0      -- m : un morceau plus long est sondé en plusieurs boîtes
A.PAD = 0.5            -- m ajoutés aux deux bouts de chaque boîte
A.LOW = 0.5            -- m au-dessus du sol : bas de la boîte fine (un bras passe au-dessus de ce qui est plus bas)
A.HIGH = 2.5           -- m : haut de la boîte fine
A.COARSE_LOW = -3.0    -- m : boîte large, bien plus haute que la fine (terrain en pente sur toute la rampe)
A.COARSE_HIGH = 6.0
A.CHUNK = 25           -- morceaux par unité gardée du calcul étalé
A.LOG_MAX = 40         -- zones écrites au journal au plus
A.ZONE_MIN = 50        -- m² : zone non faite plus petite = pas relevée
A.ZONE_MAX = 12        -- zones non faites écrites au plus

local sqrt, floor, ceil, abs, min, max, huge = math.sqrt, math.floor, math.ceil, math.abs, math.min, math.max, math.huge

-- ------------------------------------------------------------------------------------------------------------
-- Géométrie
-- ------------------------------------------------------------------------------------------------------------
-- polygone -> arêtes à plat { x, z, ex, ez, ... }
local function edgesOf(poly)
    local e = {}
    local n = type(poly) == "table" and #poly or 0
    for i = 1, n do
        local p, q = poly[i], poly[i % n + 1]
        e[#e + 1] = p.x
        e[#e + 1] = p.z
        e[#e + 1] = q.x - p.x
        e[#e + 1] = q.z - p.z
    end
    return e
end

-- demi-droite (ox, oz) + t (ux, uz), t > 0 : distance au premier croisement des arêtes (huge sans croisement) et
-- nombre de croisements (impair : le point est dans le polygone)
local function rayHit(e, ox, oz, ux, uz)
    local best, count = huge, 0
    for k = 1, #e, 4 do
        local ex, ez = e[k + 2], e[k + 3]
        local den = ux * ez - uz * ex
        if abs(den) > 1e-12 then
            local wx, wz = e[k] - ox, e[k + 1] - oz
            local t = (wx * ez - wz * ex) / den
            if t > 1e-9 then
                local r = (wx * uz - wz * ux) / den
                if r >= 0 and r < 1 then
                    count = count + 1
                    if t < best then
                        best = t
                    end
                end
            end
        end
    end
    return best, count
end
A.rayHit = rayHit
A.edgesOf = edgesOf

-- ------------------------------------------------------------------------------------------------------------
-- Morceaux du plan
-- ------------------------------------------------------------------------------------------------------------
-- morceaux i -> i + 1 du plan, groupés en suites continues (run) ; le morceau qui part d'un repère de demi-tour
-- calculé sur place n'est pas conduit tel quel : pas sondé, et il coupe la suite
function A.segments(wps)
    local segs = {}
    local run = 1
    for i = 1, #wps - 1 do
        local a, b = wps[i], wps[i + 1]
        if a.liveTurn then
            run = run + 1
        else
            local dx, dz = b.x - a.x, b.z - a.z
            local L = sqrt(dx * dx + dz * dz)
            if L >= 0.05 then
                segs[#segs + 1] = { i = i, ax = a.x, az = a.z, dx = dx / L, dz = dz / L, L = L, rev = b.reverse == true, run = run }
            end
        end
    end
    return segs
end

-- ------------------------------------------------------------------------------------------------------------
-- Espace libre d'un côté
-- ------------------------------------------------------------------------------------------------------------
-- obstacle dans la bande [0, half] en travers, du côté (lx, lz), le long du bout de morceau centré en (mx, mz) de
-- demi-longueur hl : espace libre (m) et nom de l'obstacle, ou half et nil. st.probes compte les sondes
local function obstacleFree(ctx, st, mx, mz, lx, lz, ry, hl, half)
    local probe = ctx.probe
    if probe == nil then
        return half, nil
    end
    local function box(a, b, low, high)
        st.probes = st.probes + 1
        local c = (a + b) / 2
        return probe(mx + lx * c, mz + lz * c, ry, (b - a) / 2, hl, low, high)
    end
    if box(0, half, A.COARSE_LOW, A.COARSE_HIGH) == nil then
        return half, nil
    end
    -- quelque chose dans la boîte large : bandes de SCAN cases depuis le centre, à la hauteur du bras (chaque bande
    -- à la hauteur de son propre sol), puis première case touchée de la bande, par moitiés
    local n = max(1, ceil(half / A.STEP - 1e-6))
    local c0 = 0
    while c0 < n do
        local c1 = min(n, c0 + A.SCAN)
        local name = box(c0 * A.STEP, min(half, c1 * A.STEP), A.LOW, A.HIGH)
        if name ~= nil then
            local lo, hi = c0, c1 -- (lo, hi] contient un obstacle
            while hi - lo > 1 do
                local mid = floor((lo + hi) / 2)
                local hit = box(lo * A.STEP, mid * A.STEP, A.LOW, A.HIGH)
                if hit ~= nil then
                    hi, name = mid, hit
                else
                    lo = mid
                end
            end
            return max(0, lo * A.STEP - A.MARGIN), tostring(name)
        end
        c0 = c1
    end
    return half, nil -- rien à la hauteur du bras (branches hautes, talus)
end

-- espace libre devant le bord du champ et les îlots, du côté (lx, lz), depuis le point (px, pz)
local function shapeFree(ctx, px, pz, lx, lz, half)
    local free, why = half, nil
    local t, count = rayHit(ctx.edges, px, pz, lx, lz)
    if A.EDGE_ARMS and count % 2 == 1 and t + A.EDGE_TOL < half then
        free, why = t + A.EDGE_KEEP, "bord du champ"
    end
    for _, ie in ipairs(A.ISLAND_ARMS and ctx.islandEdges or {}) do
        local ti, ci = rayHit(ie, px, pz, lx, lz)
        local f = half
        if ci % 2 == 1 then
            f = 0 -- le point est dans l'îlot
        elseif ti < half then
            f = max(0, ti - A.ISLAND_MARGIN)
        end
        if f < free then
            free, why = f, "îlot"
        end
    end
    return free, why
end

-- espace libre à gauche et à droite DU VÉHICULE le long d'un morceau : fl, fr, pourquoi gauche, pourquoi droite
function A.segmentFree(ctx, st, s)
    local half = ctx.half
    -- gauche du sens de marche (x local + = gauche)
    local lx, lz = s.dz, -s.dx
    local ry = math.atan2(s.dx, s.dz)
    local n = max(1, ceil(s.L / A.MAX_PIECE - 1e-6))
    local pl = s.L / n
    local free = { half, half }
    local why = {}
    for side = 1, 2 do
        local sg = side == 1 and 1 or -1
        local ux, uz = lx * sg, lz * sg
        for k = 1, n do
            local s0 = (k - 1) * pl
            local f, w = obstacleFree(ctx, st, s.ax + s.dx * (s0 + pl / 2), s.az + s.dz * (s0 + pl / 2), ux, uz, ry, pl / 2 + A.PAD, half)
            if f < free[side] then
                free[side], why[side] = f, w
            end
            for e = 0, 1 do
                local d = s0 + e * pl
                local f2, w2 = shapeFree(ctx, s.ax + s.dx * d, s.az + s.dz * d, ux, uz, half)
                if f2 < free[side] then
                    free[side], why[side] = f2, w2
                end
            end
        end
    end
    if s.rev then
        return free[2], free[1], why[2], why[1]
    end
    return free[1], free[2], why[1], why[2]
end

-- un paquet de morceaux (unité gardée du calcul étalé) : { { fl, fr, whyL, whyR }, ... } et nombre de sondes
function A.chunk(ctx, segs, k0, k1)
    local st = { probes = 0 }
    local out = {}
    for k = k0, k1 do
        local fl, fr, wl, wr = A.segmentFree(ctx, st, segs[k])
        out[#out + 1] = { fl, fr, wl, wr }
    end
    return { out = out, probes = st.probes }
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale
-- ------------------------------------------------------------------------------------------------------------
-- limite d'un côté le long d'une suite continue : raw[k] (m, nil = libre) aux points d'abscisse s[k] -> lim[k] ;
-- keep[k] : m pendant lesquels la limite reste gardée au point k après un passage étroit (nil : BEHIND)
local function spread(sAt, raw, keep)
    local n = #sAt
    local lim = {}
    local j0, j1 = 1, 0
    for k = 1, n do
        while j0 <= n and sAt[j0] < sAt[k] - A.BEHIND - 1e-6 do
            j0 = j0 + 1
        end
        while j1 < n and sAt[j1 + 1] <= sAt[k] + A.AHEAD + 1e-6 do
            j1 = j1 + 1
        end
        local back = sAt[k] - (keep ~= nil and keep[k] or A.BEHIND) - 1e-6
        local best = nil
        for j = j0, j1 do
            local v = raw[j]
            if v ~= nil and sAt[j] >= back and (best == nil or v < best) then
                best = v
            end
        end
        lim[k] = best
    end
    -- trou court entre deux passages étroits : la limite d'avant est gardée
    local last = nil
    local k = 1
    while k <= n do
        if lim[k] ~= nil then
            last = k
            k = k + 1
        else
            local e = k
            while e <= n and lim[e] == nil do
                e = e + 1
            end
            if last ~= nil and e <= n and sAt[e] - sAt[last] < A.HOLD then
                for j = k, e - 1 do
                    lim[j] = lim[last]
                end
            end
            k = e
        end
    end
    return lim
end

-- ce que la sonde trouve dans chaque îlot (boîte autour de l'îlot, à la hauteur du bras) : pour le journal seulement.
-- Renvoie { { x, z, area, what, probed } ... }
function A.islandsSeen(ctx, islands)
    local out = {}
    for k, isl in ipairs(islands or {}) do
        local x0, x1, z0, z1 = huge, -huge, huge, -huge
        local area = 0
        local n = #isl
        for j = 1, n do
            local a, b = isl[j], isl[j % n + 1]
            x0, x1, z0, z1 = min(x0, a.x), max(x1, a.x), min(z0, a.z), max(z1, a.z)
            area = area + a.x * b.z - b.x * a.z
        end
        local e = { x = (x0 + x1) / 2, z = (z0 + z1) / 2, area = abs(area) / 2, probed = false }
        if n >= 3 and ctx.probe ~= nil then
            e.probed = true
            local what = ctx.probe(e.x, e.z, 0, (x1 - x0) / 2 + A.ISLAND_PAD, (z1 - z0) / 2 + A.ISLAND_PAD, A.LOW, A.HIGH)
            e.what = what ~= nil and tostring(what) or nil
        end
        out[k] = e
    end
    return out
end

-- res = { L = { [i] = m }, R = { [i] = m }, zones = { { side, i0, i1, len, min, why, x, z } }, probes, segments,
--         islands = A.islandsSeen }
-- rien n'est écrit dans wps (voir A.apply) : le calcul peut être rejoué
function A.compute(ctx, wps)
    local half = tonumber(ctx.half) or 0
    local res = { L = {}, R = {}, zones = {}, probes = 0, segments = 0, half = half }
    if half < 1 or type(wps) ~= "table" or #wps < 2 then
        return res
    end
    local c = { half = half, probe = ctx.probe, edges = edgesOf(ctx.boundary), islandEdges = {} }
    for _, isl in ipairs(ctx.islands or {}) do
        c.islandEdges[#c.islandEdges + 1] = edgesOf(isl)
    end
    if #(ctx.islands or {}) > 0 then
        if ctx.call ~= nil then
            res.islands = ctx.call(string.format("bras|%s|ilots", tostring(ctx.id or 1)), A.islandsSeen, c, ctx.islands)
        else
            res.islands = A.islandsSeen(c, ctx.islands)
        end
    end
    local segs = A.segments(wps)
    res.segments = #segs
    -- 1. espace libre de chaque morceau, par paquets
    local free = {}
    local k = 1
    local nChunk = 0
    while k <= #segs do
        local k1 = min(#segs, k + A.CHUNK - 1)
        nChunk = nChunk + 1
        local r
        if ctx.call ~= nil then
            r = ctx.call(string.format("bras|%s|%d|%d", tostring(ctx.id or 1), nChunk, segs[k].i), A.chunk, c, segs, k, k1)
        else
            r = A.chunk(c, segs, k, k1)
        end
        for j, f in ipairs(r.out) do
            free[k + j - 1] = f
        end
        res.probes = res.probes + r.probes
        k = k1 + 1
    end
    -- 2. par point : le plus petit des morceaux qui le touchent ; suites continues
    local rawL, rawR, whyL, whyR, runOf, sOf = {}, {}, {}, {}, {}, {}
    local function note(i, s, f, run, sAt)
        local function one(raw, why, v, w)
            if v < half - A.MIN_FOLD and (raw[i] == nil or v < raw[i]) then
                raw[i], why[i] = v, w
            end
        end
        one(rawL, whyL, f[1], f[3])
        one(rawR, whyR, f[2], f[4])
        runOf[i], sOf[i] = run, sAt
    end
    local runs = {}
    local sAcc, curRun = 0, nil
    for j, s in ipairs(segs) do
        if s.run ~= curRun then
            curRun = s.run
            sAcc = 0
            runs[#runs + 1] = { first = s.i, last = s.i + 1 }
        elseif s.i ~= runs[#runs].last then
            -- point sauté (morceau nul) : même suite, abscisse continue
            runs[#runs].last = s.i
        end
        note(s.i, s, free[j], #runs, sAcc)
        sAcc = sAcc + s.L
        note(s.i + 1, s, free[j], #runs, sAcc)
        runs[#runs].last = s.i + 1
    end
    -- 3. par suite : avance, tenue, arrondi
    -- outil baissé après chaque point (comme la tâche) : le morceau qui arrive au point i est travaillé en marche
    -- avant si l'outil est baissé après le point d'avant et que le point n'est pas en recul
    local down = {}
    local state = false
    for i, w in ipairs(wps) do
        if w.lower then
            state = true
        end
        if w.raise then
            state = false
        end
        down[i] = state
    end
    for r, rn in ipairs(runs) do
        local idx, sAt, keep = {}, {}, {}
        for i = rn.first, rn.last do
            if runOf[i] == r then
                idx[#idx + 1] = i
                sAt[#sAt + 1] = sOf[i]
                keep[#keep + 1] = (down[i - 1] == true and not wps[i].reverse) and min(A.BEHIND, A.BEHIND_WORK) or A.BEHIND
            end
        end
        for side = 1, 2 do
            local raw, why, dst = side == 1 and rawL or rawR, side == 1 and whyL or whyR, side == 1 and res.L or res.R
            local list = {}
            local any = false
            for k2, i in ipairs(idx) do
                list[k2] = raw[i]
                any = any or raw[i] ~= nil
            end
            if any then
                local lim = spread(sAt, list, keep)
                local zone = nil
                for k2, i in ipairs(idx) do
                    local v = lim[k2]
                    if v ~= nil then
                        v = max(0, floor(v / A.QUANT + 1e-6) * A.QUANT)
                        dst[i] = v
                        if zone == nil then
                            zone = { side = side == 1 and "gauche" or "droit", i0 = i, i1 = i, s0 = sAt[k2], s1 = sAt[k2], min = v,
                                x = wps[i].x, z = wps[i].z, why = why[i] }
                            res.zones[#res.zones + 1] = zone
                        else
                            zone.i1, zone.s1 = i, sAt[k2]
                            if v < zone.min then
                                zone.min = v
                            end
                        end
                        -- cause et endroit : le point le plus serré de la zone
                        if raw[i] ~= nil and (zone.tight == nil or raw[i] < zone.tight) then
                            zone.tight, zone.why, zone.x, zone.z = raw[i], why[i], wps[i].x, wps[i].z
                        end
                    else
                        zone = nil
                    end
                end
                -- point collé au précédent (morceau nul, pas sondé) : même limite que lui
                for i = rn.first + 1, rn.last do
                    if runOf[i] ~= r and dst[i] == nil then
                        dst[i] = dst[i - 1]
                    end
                end
            end
        end
    end
    for _, z in ipairs(res.zones) do
        z.len = z.s1 - z.s0
    end
    return res
end

-- écrit armL / armR sur les points (efface les anciennes valeurs) ; nombre de points limités
function A.apply(wps, res)
    local n = 0
    for i, w in ipairs(wps) do
        local l, r = res.L[i], res.R[i]
        w.armL, w.armR = l, r
        if l ~= nil or r ~= nil then
            n = n + 1
        end
    end
    return n
end

-- lignes de journal d'un résultat
function A.describe(res, label)
    local lines = {}
    lines[#lines + 1] = string.format("bras %s : demi-largeur ouverte %.1f m, %d morceau(x) sondé(s), %d sonde(s), %d passage(s) étroit(s)",
        tostring(label or ""), res.half or 0, res.segments or 0, res.probes or 0, #res.zones)
    for k, z in ipairs(res.zones) do
        if k > A.LOG_MAX then
            lines[#lines + 1] = string.format("bras : %d autre(s) passage(s) étroit(s) non écrits", #res.zones - A.LOG_MAX)
            break
        end
        lines[#lines + 1] = string.format("bras %s : points %d à %d (%.0f m), demi-largeur permise %.1f m au plus serré vers (%.1f, %.1f) : %s",
            z.side, z.i0, z.i1, z.len or 0, z.min, z.x, z.z, tostring(z.why or "?"))
    end
    for k, e in ipairs(res.islands or {}) do
        if k > A.ISLAND_LOG then
            lines[#lines + 1] = string.format("bras : %d autre(s) îlot(s) non écrits", #res.islands - A.ISLAND_LOG)
            break
        end
        local what
        if not e.probed then
            what = "pas sondé (sonde absente)"
        elseif e.what ~= nil then
            what = string.format("obstacle « %s » trouvé dedans à la hauteur du bras : le bras se replie pour lui", e.what)
        else
            what = string.format("rien de fixe dedans entre %.1f et %.1f m de haut : bras laissé ouvert (capteurs de contact seuls)", A.LOW, A.HIGH)
        end
        lines[#lines + 1] = string.format("bras : îlot %d vers (%.1f, %.1f), %.0f m² : %s%s", k, e.x, e.z, e.area, what,
            A.ISLAND_ARMS and " ; bord de l'îlot compté aussi" or "")
    end
    return lines
end

-- ------------------------------------------------------------------------------------------------------------
-- Zones non faites (relevé pour le journal)
-- ------------------------------------------------------------------------------------------------------------
-- grid, cnt : grille de FPPlanCoverage.measure (cnt = 0 : case du champ non faite). Zones d'un seul tenant d'au moins
-- minArea m², les plus grandes d'abord : { area, x, z (centre), length, width (axes principaux), n }
function A.missedZones(grid, cnt, minArea)
    local zones = {}
    if type(grid) ~= "table" or type(cnt) ~= "table" then
        return zones
    end
    local nx, nz, cell = grid.nx, grid.nz, grid.cell
    local seen = {}
    local stack = {}
    for start = 1, nx * nz do
        if cnt[start] == 0 and not seen[start] then
            local n, sx, sz, sxx, szz, sxz = 0, 0, 0, 0, 0, 0
            local top = 1
            stack[1] = start
            seen[start] = true
            while top > 0 do
                local idx = stack[top]
                top = top - 1
                local i = (idx - 1) % nx
                local j = (idx - 1 - i) / nx
                n = n + 1
                sx, sz = sx + i, sz + j
                sxx, szz, sxz = sxx + i * i, szz + j * j, sxz + i * j
                if i > 0 and cnt[idx - 1] == 0 and not seen[idx - 1] then
                    seen[idx - 1] = true
                    top = top + 1
                    stack[top] = idx - 1
                end
                if i < nx - 1 and cnt[idx + 1] == 0 and not seen[idx + 1] then
                    seen[idx + 1] = true
                    top = top + 1
                    stack[top] = idx + 1
                end
                if j > 0 and cnt[idx - nx] == 0 and not seen[idx - nx] then
                    seen[idx - nx] = true
                    top = top + 1
                    stack[top] = idx - nx
                end
                if j < nz - 1 and cnt[idx + nx] == 0 and not seen[idx + nx] then
                    seen[idx + nx] = true
                    top = top + 1
                    stack[top] = idx + nx
                end
            end
            local area = n * cell * cell
            if area >= (minArea or A.ZONE_MIN) then
                local mx, mz = sx / n, sz / n
                local vxx, vzz, vxz = sxx / n - mx * mx, szz / n - mz * mz, sxz / n - mx * mz
                local tr, det = vxx + vzz, vxx * vzz - vxz * vxz
                local disc = sqrt(max(0, tr * tr / 4 - det))
                local l1, l2 = tr / 2 + disc, max(0, tr / 2 - disc)
                zones[#zones + 1] = { area = area, n = n, x = grid.x0 + (mx + 0.5) * cell, z = grid.z0 + (mz + 0.5) * cell,
                    length = sqrt(12 * l1 + 1) * cell, width = sqrt(12 * l2 + 1) * cell }
            end
        end
    end
    table.sort(zones, function(a, b)
        return a.area > b.area
    end)
    return zones
end

-- ------------------------------------------------------------------------------------------------------------
-- Lecture du jeu
-- ------------------------------------------------------------------------------------------------------------
-- obstacle fixe dans la boîte centrée en (x, z), tournée de ry (axe z de la boîte = sens de marche), de demi-largeur
-- halfAcross et de demi-longueur halfAlong, entre low et high m au-dessus du sol : nom de l'obstacle ou nil.
-- Mêmes règles que FPPlanBorder.obstacleAt (véhicules, bordures de champ et décor sans collision ignorés)
function A.probe(x, z, ry, halfAcross, halfAlong, low, high)
    if overlapBox == nil or CollisionFlag == nil or FPPlanBorder == nil or FPPlanBorder.hit == nil or getTerrainHeightAtWorldPos == nil
        or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return nil
    end
    local okY, y = pcall(getTerrainHeightAtWorldPos, g_currentMission.terrainRootNode, x, 0, z)
    if not okY or type(y) ~= "number" then
        return nil
    end
    local hy = max(0.1, (high - low) / 2)
    local mask = (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0) + (CollisionFlag.BUILDING or 0)
    local hit = FPPlanBorder.hit
    hit.count, hit.name, hit.skipPlants = 0, nil, false
    local ok = pcall(overlapBox, x, y + low + hy, z, 0, ry, 0, max(0.05, halfAcross), hy, max(0.05, halfAlong), "overlapCallback", hit, mask, true, true, true, true)
    if ok and hit.count > 0 then
        return tostring(hit.name)
    end
    return nil
end

return A
