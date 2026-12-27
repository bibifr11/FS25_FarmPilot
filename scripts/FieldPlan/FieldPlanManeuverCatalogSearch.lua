-- [morceau] Search : recherche par cases pour les coins. Suite de FieldPlanManeuverCatalog.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanManeuverCatalog -- [morceau]
local M, S, K, C, left, toTractor = fpp.M, fpp.S, fpp.K, fpp.C, fpp.left, fpp.toTractor -- [morceau]
local evaluate0, starHeap, starPop, starFrameOver = fpp.evaluate0, fpp.starHeap, fpp.starPop, fpp.starFrameOver -- [morceau]
local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min -- [morceau]
local PI = math.pi -- [morceau]

-- [FP-DEBUT arracheuse-coin-recherche]
-- (17/12) Arracheuse (arracheur devant, peut reculer), coin de fourrière où aucun candidat ne passe (coin carré,
-- boucle, coin-recul, arrondi) : coin cherché pas à pas, recherche A* hybride sur le modèle de l'étoile de la vigne
-- (calcul étalé, budget par coin et par plan). État = essieu arrière (x, z, cap) ; mouvements courts de COIN.MOVE m
-- au rayon du plan et au rayon sans marge, à gauche, à droite et tout droit, en avant et en arrière ; coût = longueur,
-- recul plus cher (REV_K), rebroussement pénalisé (CUSP_M m, MAX_CUSPS au plus). Arracheur levé pendant toute la
-- manœuvre : levée à c1 (coupe du coin comptée jusque-là), baisse à c2 (début de la passe suivante, rien de sauté).
-- Contrôle rapide des poses, mêmes points et mêmes règles que C.sweep : roues sur le récolté (ctx.free), sur la bande
-- de la passe finie ou de la passe suivante, ou sur la bordure permise ; arracheur levé dans le champ ou la bordure
-- (il passe au-dessus de la culture). De chaque état, liaison directe essayée : droite, arc (rayon du plan, sans
-- marge, ou plus large) jusque dans l'axe de la passe suivante, mouvement dans l'axe s'il le faut, puis ligne droite
-- d'au moins P.entry m jusqu'à c2 (en avant, ou en reculant : REV_END) ; le tracé trouvé passe ensuite le vrai
-- contrôle (evaluate0), comme les autres. Arrivée elle-même hors du sol permis (roues de la machine à c2 hors de la
-- bordure, mode strict au 1er tour) : aucune recherche.
-- ------------------------------------------------------------------------------------------------------------
M.COIN = {
    -- mouvement de MOVE m contrôlé tous les STEP m (C.sweep contrôle une pose par mètre) ; case d'état CELL m et
    -- CELL_A ; coût : recul x REV_K, CUSP_M m par rebroussement (MAX_CUSPS au plus), STEER_M m par changement de
    -- braquage sans arrêt ; heuristique (distance à l'arrivée + cap) x W
    MOVE = 1.0, STEP = 1.0, CELL = 0.5, CELL_A = math.rad(7.5), REV_K = 1.5, CUSP_M = 6.0, STEER_M = 1.0, W = 2.0,
    MAX_CUSPS = 4,
    -- budget : MAX_NODES états par coin, PLAN_NODES pour tout le plan (banc : 1 500 suffisent à 99 % des coins
    -- trouvés ; au-delà, presque toujours aucun chemin) ; GOAL_TRIES vrais contrôles (evaluate0) au plus par coin
    -- [FP plan-coin-budget] (18/12, champ 56, coin du 1er tour contre les arbres : chemin à 4 rebroussements trouvé à
    -- 5 581 états, aucun à 1 500) 6 000 par coin, 30 000 pour le plan (calcul étalé, quelques coins seulement y vont)
    MAX_NODES = 6000, PLAN_NODES = 30000, GOAL_TRIES = 30, TICK_NODES = 100, FRAME_MIN = 8,
    -- [FP arracheuse-coin-debord] reprise plus loin / dernier recours : budget à part (LATE_PLAN_NODES pour le plan,
    -- LATE_PHASE_NODES par coin et par essai), pour qu'une pointe sans chemin ne prenne pas le budget des autres coins
    LATE_PLAN_NODES = 6000, LATE_PHASE_NODES = 1500,
    -- sol gardé par case de FREE_CELL m (EDGE_CELL m près du contour et de la limite de la bordure) ; liaison
    -- directe : rayon R_MAX m au plus, droite S_MAX m au plus avant l'arc, EXTRA_MAX m au plus de mouvement dans
    -- l'axe avant la droite d'entrée, arc de LOOP_MAX rad au plus
    FREE_CELL = 0.25, EDGE_CELL = 0.05, R_MAX = 40.0, S_MAX = 25.0, EXTRA_MAX = 12.0, LOOP_MAX = PI + 0.3,
    -- arrivée permise aussi en reculant dans l'axe (droite d'au moins P.entry m jusqu'à c2, comme le coin carré d'un
    -- outil porté) : au 1er tour, contre la limite de la bordure, l'arrière de la machine n'a pas la place d'une
    -- droite d'entrée en avant ; false = arrivée en avant seulement
    REV_END = true,
}

-- sv : état gardé de la recherche (calcul étalé), reprise là où l'image précédente s'est arrêtée
local function coinSearch0(P, X, c1, c2, sv, zc)
    local ctx, m, T = P.ctx, P.m, M.COIN
    local d0, d1 = P.d0, P.d1
    local n0, n1 = left(d0), left(d1)
    local h1 = P.h1
    -- départ : arracheur à c1 (fin de la coupe du coin) ; arrivée : arracheur à c2, dans l'axe de la passe suivante
    local S0 = toTractor(m, c1, d0)
    local G = toTractor(m, c2, d1)
    local rT = FPPlanHeadlands ~= nil and FPPlanHeadlands.tightRadius ~= nil and FPPlanHeadlands.tightRadius(P.r) or P.r
    local radii = { P.r }
    if rT < P.r - 0.05 then
        radii[2] = rT
    else
        rT = P.r
    end
    local entry = P.entry
    -- zone de la manœuvre, comme evaluate0 et C.sweep
    local hwZ = m.width / 2 + C.CORRIDOR_TOL
    local hwW = max(hwZ, m.tw / 2 + C.CORRIDOR_TOL)
    local reachF = m.toolLen / 2 + C.CORRIDOR_TOL
    local reachT = max(0, m.a) + m.tf + C.CORRIDOR_TOL
    local fieldIdx = C.index(ctx.field)
    local free = ctx.free
    -- sol fixe par case de FREE_CELL m (gardé pour tout le plan : les coins des tours successifs se recouvrent) :
    -- 0 interdit (hors de la bordure permise, îlot, obstacle), 1 champ, 2 bordure permise, -1 case à moins d'une
    -- demi-diagonale du contour ou de la limite de la bordure (calculée au point exact, comme C.sweep)
    local sc = ctx.starCache
    local gc = sc ~= nil and (sc.coinGround or {}) or (sv.ground or {})
    local ge = sc ~= nil and (sc.coinEdge or {}) or (sv.edge or {})
    if sc ~= nil then
        sc.coinGround, sc.coinEdge = gc, ge
    else
        sv.ground, sv.edge = gc, ge
    end
    local band = ctx.outsideBand or C.OUTSIDE_BAND
    local fc = T.FREE_CELL
    local edge = 0.75 * fc
    local function groundAt(x, z)
        if C.inside(ctx.field, x, z) then
            return 1
        end
        return C.outsideOk(ctx, x, z, fieldIdx) and 2 or 0
    end
    local function groundCell(kx, kz, key)
        local g = gc[key]
        if g == nil then
            local cx, cz = kx * fc, kz * fc
            local isl = ctx.islands
            if isl ~= nil then
                for i = 1, #isl do
                    if C.inside(isl[i], cx, cz) then
                        g = 0
                        break
                    end
                end
            end
            if g == nil and ctx.obstacleAt ~= nil and C.obstacle(ctx, fieldIdx, cx, cz) ~= nil then
                g = 0
            end
            if g == nil then
                local d = C.distIdx(fieldIdx, cx, cz, band + 1)
                if d <= edge or (ctx.outside ~= nil and abs(d - band) <= edge) then
                    g = -1
                else
                    g = groundAt(cx, cz)
                end
            end
            gc[key] = g
        end
        return g
    end
    -- code d'un point pour ce coin : + 1 arracheur (levé) permis, + 2 roues permises, + 4 roues permises dans l'axe de
    -- la passe suivante, + 8 roues permises dans l'axe de la passe finie ; mêmes règles que C.sweep : bordure permise,
    -- sinon position imposée par les passes (C.imposedByPass) ; culture debout : arracheur levé au-dessus, roues
    -- seulement sur la bande de la passe finie ou de la passe suivante
    local function codeAt(x, z, g)
        if g == 2 or (g == 1 and (free == nil or free(x, z))) then
            return 3
        end
        local rx, rz = x - (zc or c2).x, z - (zc or c2).z -- [FP arracheuse-coin-reprise] bande comptée depuis c2
        local latT, alT = abs(rx * n1.x + rz * n1.z), rx * d1.x + rz * d1.z
        local fx, fz = x - c1.x, z - c1.z
        local latF, alF = abs(fx * n0.x + fz * n0.z), fx * d0.x + fz * d0.z
        if g == 1 then
            if (latF <= hwW and alF <= reachF) or (latT <= hwW + C.ROOT_ENTRY_SPILL and alT >= -reachF) then
                return 3
            end
            return 1
        end
        local inTo = latT <= hwZ and alT >= -reachF and alT <= reachT
        return ((inTo or (latF <= hwZ and alF <= reachF)) and 1 or 0) + (inTo and 4 or 0) + ((latF <= hwZ and alF <= reachT) and 8 or 0)
    end
    -- codes gardés par case pour ce coin ; case au bord du sol permis : point exact
    sv.cache = sv.cache or {}
    local cache = sv.cache
    local function code(x, z)
        local kx, kz = math.floor(x / fc + 0.5), math.floor(z / fc + 0.5)
        local key = kx * 1048576 + kz
        local c = cache[key]
        if c == nil then
            local g = groundCell(kx, kz, key)
            if g < 0 then
                -- case au bord : sol au point (à EDGE_CELL m près, gardé pour le plan)
                local k2 = math.floor(x / T.EDGE_CELL + 0.5) * 16777216 + math.floor(z / T.EDGE_CELL + 0.5)
                local g2 = ge[k2]
                if g2 == nil then
                    g2 = groundAt(x, z)
                    ge[k2] = g2
                end
                return codeAt(x, z, g2)
            end
            c = codeAt(kx * fc, kz * fc, g)
            cache[key] = c
        end
        return c
    end
    local function wheelAt(x, z, a1, a0)
        local c = code(x, z)
        return c % 4 >= 2 or (a1 and c % 8 >= 4) or (a0 and c >= 8)
    end
    local function toolAt(x, z)
        return code(x, z) % 2 == 1
    end
    -- points de contrôle de K.samples (tracteur : 4 coins et milieu de l'avant ; arracheur : avant et arrière réduits)
    local half = max(0.1, (m.bodyWidth or m.width) / 2 - C.EDGE_TOL)
    local hl = max(0.1, m.toolLen / 2 - C.EDGE_TOL)
    local kT = max(1, math.ceil(2 * half / K.EDGE_STEP))
    local hwB = m.tw / 2
    local cos, sin = math.cos, math.sin
    local function poseOk(x, z, h)
        local c, s = cos(h), sin(h)
        local a1 = c * d1.x + s * d1.z > C.AXIS_COS
        local a0 = c * d0.x + s * d0.z > C.AXIS_COS
        local fx, fz = x + m.tf * c, z + m.tf * s
        local bx, bz = x - m.trr * c, z - m.trr * s
        local lx, lz = -s * hwB, c * hwB
        if not wheelAt(fx + lx, fz + lz, a1, a0) or not wheelAt(fx - lx, fz - lz, a1, a0)
            or not wheelAt(bx - lx, bz - lz, a1, a0) or not wheelAt(bx + lx, bz + lz, a1, a0)
            or not wheelAt(fx, fz, a1, a0) then
            return false
        end
        local tx, tz = x - m.a * c + m.ox * s, z - m.a * s - m.ox * c
        for sg = -1, 1, 2 do
            local ex, ez = tx + sg * hl * c, tz + sg * hl * s
            for j = 0, kT do
                local v = -half + 2 * half * j / kT
                if not toolAt(ex - s * v, ez + c * v) then
                    return false
                end
            end
        end
        return true
    end
    -- un pas ds (signé) à la courbure k
    local function move(x, z, h, ds, k)
        local dh = k * ds
        local mid = h + dh / 2
        local len = abs(k) > 1e-9 and (2 * sin(dh / 2) / k) or ds
        return x + len * cos(mid), z + len * sin(mid), h + dh
    end
    -- liaison directe d'un état à l'arrivée : [droite] + arc jusque dans l'axe de la passe suivante + [recul dans
    -- l'axe] + droite d'entrée jusqu'à c2. Rend les liaisons possibles { segs, cost, cusps }, la moins chère d'abord.
    local function links(n)
        local out = {}
        local rx, rz = n.x - G.x, n.z - G.z
        local lat = rx * n1.x + rz * n1.z
        local cosD, sinD = cos(n.h - h1), sin(n.h - h1)
        for sg = -1, 1, 2 do
            for side = -1, 1, 2 do
                local ang = (sg * side * (h1 - n.h)) % (2 * PI)
                if ang > 1e-3 and ang <= T.LOOP_MAX then
                    local opts = {}
                    -- droite s puis arc au rayon R : lat + s.sg.sinD + side.R.(cosD - 1) = 0
                    if abs(sinD) > 0.05 then
                        for _, R in ipairs(radii) do
                            local s = -(lat + side * R * (cosD - 1)) / (sg * sinD)
                            if s >= 0 and s <= T.S_MAX then
                                opts[#opts + 1] = { s = s, R = R }
                            end
                        end
                    end
                    -- arc seul, plus large que le rayon du plan
                    if 1 - cosD > 1e-6 then
                        local R = lat / (side * (1 - cosD))
                        if R > P.r and R <= T.R_MAX then
                            opts[#opts + 1] = { s = 0, R = R }
                        end
                    end
                    for _, o in ipairs(opts) do
                        local qx, qz = n.x + o.s * sg * cos(n.h), n.z + o.s * sg * sin(n.h)
                        local cx, cz = qx - side * o.R * sin(n.h), qz + side * o.R * cos(n.h)
                        local b = (G.x - cx) * d1.x + (G.z - cz) * d1.z
                        -- fin dans l'axe : droite d'au moins entry m jusqu'à c2, en avant (fd = 1) ou en arrière
                        -- (fd = -1 : arrivée en reculant dans l'axe, comme le coin carré), précédée au besoin d'un
                        -- mouvement en sens contraire dans l'axe
                        for fd = 1, T.REV_END and -1 or 1, -2 do
                            local dist = b * fd
                            local extra = max(0, entry - dist)
                            if extra <= T.EXTRA_MAX then
                                local cusps = n.cusps + ((n.dir ~= 0 and n.dir ~= sg) and 1 or 0)
                                local segs = {}
                                if o.s > 1e-3 then
                                    segs[#segs + 1] = S.line(sg * o.s)
                                end
                                segs[#segs + 1] = S.arc(side, ang, sg < 0, o.R)
                                local arcLen = o.s + o.R * ang
                                local fwd, rev = sg > 0 and arcLen or 0, sg < 0 and arcLen or 0
                                if extra > 1e-3 then
                                    segs[#segs + 1] = S.line(-fd * extra)
                                    cusps = cusps + ((sg ~= -fd) and 1 or 0) + 1
                                    if fd > 0 then rev = rev + extra else fwd = fwd + extra end
                                else
                                    cusps = cusps + ((sg ~= fd) and 1 or 0)
                                end
                                segs[#segs + 1] = S.line(fd * (dist + extra))
                                if fd > 0 then fwd = fwd + dist + extra else rev = rev + dist + extra end
                                if cusps <= T.MAX_CUSPS then
                                    out[#out + 1] = { segs = segs, cusps = cusps,
                                        cost = n.cost + fwd + rev * T.REV_K + (cusps - n.cusps) * T.CUSP_M }
                                end
                            end
                        end
                    end
                end
            end
        end
        table.sort(out, function(a, b) return a.cost < b.cost end)
        return out
    end
    -- contrôle rapide d'une liaison
    local function linkOk(n, segs)
        local pts = S.integrate(n.x, n.z, n.h, segs, P.r, T.STEP)
        for i = 2, #pts do
            local p = pts[i]
            if not poseOk(p.x, p.z, p.h) then
                return false
            end
        end
        return true
    end
    local Gp = { x = G.x, z = G.z }
    local function heur(x, z, h)
        local dx, dz = Gp.x - x, Gp.z - z
        return sqrt(dx * dx + dz * dz) + 0.5 * rT * abs(K.wrap(h - h1))
    end
    local function key(x, z, h, dir)
        local kx = math.floor((x - S0.x) / T.CELL + 0.5) + 4096
        local kz = math.floor((z - S0.z) / T.CELL + 0.5) + 4096
        local kh = math.floor(K.wrap(h) / T.CELL_A + 0.5) + 64
        return ((kx * 8192 + kz) * 128 + kh) * 2 + (dir < 0 and 1 or 0)
    end
    local canYield = ctx.tick ~= nil and (ctx.direct or (FPPlan ~= nil and FPPlan.yieldInPcall ~= nil and FPPlan.yieldInPcall()))
    local nSteps = math.max(1, math.floor(T.MOVE / T.STEP + 0.5))
    local curv = { 0 }
    for _, R in ipairs(radii) do
        curv[#curv + 1] = 1 / R
        curv[#curv + 1] = -1 / R
    end
    if sv.open == nil then
        -- arrivée impossible (roues ou arracheur hors du sol permis à c2 ou sur la droite d'entrée) : pas de recherche
        if not poseOk(G.x, G.z, h1) or (not poseOk(G.x - entry * d1.x, G.z - entry * d1.z, h1)
            and not (T.REV_END and poseOk(G.x + entry * d1.x, G.z + entry * d1.z, h1))) then
            return nil, 0, "arrivee impossible"
        end
        sv.open, sv.closed, sv.seen, sv.nodes, sv.tries = {}, {}, {}, 0, 0
        local start = { x = S0.x, z = S0.z, h = P.h0, cost = 0, dir = 0, cusps = 0 }
        start.f = T.W * heur(start.x, start.z, start.h)
        starHeap(sv.open, start)
    end
    local open, closed, seen = sv.open, sv.closed, sv.seen
    local nodes, tries, best, found = sv.nodes, sv.tries, sv.best, nil
    local here = 0
    while #open > 0 and nodes < T.MAX_NODES and tries < T.GOAL_TRIES do
        if here >= T.FRAME_MIN and starFrameOver() then
            sv.nodes, sv.tries, sv.best = nodes, tries, best
            error(FPPlan.PAUSE, 0)
        end
        here = here + 1
        local n = starPop(open)
        local kk = key(n.x, n.z, n.h, n.dir)
        if not closed[kk] then
            closed[kk] = true
            nodes = nodes + 1
            if canYield and nodes % T.TICK_NODES == 0 then
                ctx.tick(M.EVAL_TICK)
            end
            -- liaison directe : la moins chère qui passe le contrôle rapide, puis le vrai contrôle
            for _, l in ipairs(links(n)) do
                if linkOk(n, l.segs) then
                    tries = tries + 1
                    local chain = {}
                    local q = n
                    while q.mv ~= nil do
                        table.insert(chain, 1, q.mv)
                        q = q.parent
                    end
                    local segs = {}
                    for _, mv in ipairs(chain) do
                        local last = segs[#segs]
                        if mv.k == 0 then
                            if last ~= nil and last.t == "S" and last.rev == mv.rev then
                                last.len = last.len + T.MOVE
                            else
                                segs[#segs + 1] = S.line(mv.rev and -T.MOVE or T.MOVE)
                            end
                        else
                            local sd = mv.k > 0 and 1 or -1
                            local r = 1 / abs(mv.k)
                            if last ~= nil and last.t == "C" and last.rev == mv.rev and last.side == sd and abs(last.r - r) < 1e-6 then
                                last.ang = last.ang + T.MOVE / r
                            else
                                segs[#segs + 1] = S.arc(sd, T.MOVE / r, mv.rev, r)
                            end
                        end
                    end
                    for _, sgm in ipairs(l.segs) do
                        segs[#segs + 1] = sgm
                    end
                    local c = evaluate0(P, { kind = "coin-recherche", start = S0, segs = S.append({}, segs), startTool = c1,
                        endTool = c2, corner = X, zoneTo = zc })
                    if best == nil or (c.valid and not best.valid) or (c.valid == best.valid and c.violations < best.violations) then
                        best = c
                    end
                    if c.valid then
                        found = c
                    end
                    break
                end
            end
            if found ~= nil then
                break
            end
            for dir = -1, 1, 2 do
                local rev = dir < 0
                local cusps = n.cusps + ((n.dir ~= 0 and n.dir ~= dir) and 1 or 0)
                if cusps <= T.MAX_CUSPS then
                    for _, k in ipairs(curv) do
                        -- changement de braquage sans arrêt pénalisé (tracé plus lisse à suivre)
                        local cost = n.cost + T.MOVE * (rev and T.REV_K or 1) + ((n.dir ~= 0 and n.dir ~= dir) and T.CUSP_M or 0)
                            + ((n.dir == dir and n.mv ~= nil and n.mv.k ~= k) and T.STEER_M or 0)
                        -- case d'arrivée déjà fermée, ou déjà atteinte moins cher : rien à contrôler
                        local ex, ez, eh = move(n.x, n.z, n.h, dir * T.MOVE, k)
                        local ck = key(ex, ez, eh, dir)
                        local g0 = seen[ck]
                        if not closed[ck] and (g0 == nil or cost < g0 - 1e-9) then
                            local x, z, h, ok = n.x, n.z, n.h, true
                            for _ = 1, nSteps do
                                x, z, h = move(x, z, h, dir * T.STEP, k)
                                if not poseOk(x, z, h) then
                                    ok = false
                                    break
                                end
                            end
                            if ok then
                                seen[ck] = cost
                                local child = { x = x, z = z, h = h, cost = cost, dir = dir, cusps = cusps, parent = n,
                                    mv = { k = k, rev = rev } }
                                child.f = cost + T.W * heur(x, z, h)
                                starHeap(open, child)
                            end
                        end
                    end
                end
            end
        end
    end
    if best ~= nil then
        best.note = string.format("%d etats", nodes)
    end
    local why = found == nil and (nodes >= T.MAX_NODES and "budget du coin" or (tries >= T.GOAL_TRIES and "essais"
        or "aucun chemin")) or nil
    return best, nodes, why
end

-- une recherche par coin et par plan (ctx.starCache, table du calcul) ; COIN.PLAN_NODES états au plus pour tout le plan
local function coinSearch1(P, X, c1, c2, zc)
    local ctx = P.ctx
    local sc = ctx.starCache
    -- coin : départ et arrivée au même point, les caps distinguent les deux sens de parcours
    local k = string.format("coin|%.1f|%.1f|%.1f|%.1f|%.3f|%.3f|%.1f|%.1f", ctx.from.x, ctx.from.z, ctx.to.x, ctx.to.z, P.h0, P.h1, c2.x, c2.z) .. (ctx.cropLast and "|c" or "") .. (ctx.lateSearch and "|l" or "")
    if sc ~= nil then
        local hit = sc[k]
        if hit ~= nil then
            return hit.c, hit.n, hit.why
        end
        if (sc[ctx.lateSearch and "lateNodes" or "coinNodes"] or 0) >= (ctx.lateSearch and M.COIN.LATE_PLAN_NODES or M.COIN.PLAN_NODES) then
            return nil, 0, "budget du plan"
        end
    end
    -- calcul étalé : recherche reprise d'une image à l'autre (FPPlan.PAUSE), état gardé dans le calcul en cours
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    local sv = {}
    if rp ~= nil then
        rp.starState = rp.starState or {}
        sv = rp.starState[k] or {}
        rp.starState[k] = sv
    end
    local c, n, why = coinSearch0(P, X, c1, c2, sv, zc)
    if rp ~= nil then
        rp.starState[k] = nil
    end
    if sc ~= nil then
        local key = ctx.lateSearch and "lateNodes" or "coinNodes"
        sc[key] = (sc[key] or 0) + (n or 0)
        sc[k] = { c = c, n = n, why = why }
    end
    return c, n, why
end
fpp.coinSearch1 = coinSearch1 -- [morceau]
