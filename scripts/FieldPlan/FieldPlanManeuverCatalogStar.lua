-- [morceau] Star : recherche en étoile. Suite de FieldPlanManeuverCatalog.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanManeuverCatalog -- [morceau]
local M, S, K, C, dot, left = fpp.M, fpp.S, fpp.K, fpp.C, fpp.dot, fpp.left -- [morceau]
local toTractor, evaluate0 = fpp.toTractor, fpp.evaluate0 -- [morceau]
local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min -- [morceau]
local atan2 = math.atan2 -- [morceau]
local PI = math.pi -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- ------------------------------------------------------------------------------------------------------------
-- (04/12) Vigne, outil traîné, fourrière trop courte pour les cœurs : demi-tour « en étoile ». Recherche A* hybride
-- sur l'état (tracteur u, v, cap, angle d'attelage) par mouvements courts (STAR.MOVE m, 5 braquages en avant,
-- reculs droits outil aligné comme la conduite les fait) ; dans le couloir fini, recul seulement avant la première
-- marche avant. Le tracé trouvé est rendu en morceaux (arcs et
-- droites) et passe le même contrôle que les autres candidats (evaluate0).
-- ------------------------------------------------------------------------------------------------------------
M.STAR = {
    -- (04/12 soir, vigne 249 : demi-tour en étoile mal suivi, braquage à fond tenu en retard, attelage à 14° au
    -- recul, entrée de couloir de travers sur un piquet) braquage à 80 % au plus (marge pour corriger) ; ligne droite
    -- d'au moins ENTRY_MIN m avant le début du couloir (l'outil finit de s'aligner avant le premier piquet)
    STEP = 0.5, MOVE = 1.0, CHECK_EVERY = 1, STEERS = { -0.8, -0.4, 0, 0.4, 0.8 }, SAMPLE = 0.5, ENTRY_MIN = 4.0, -- STEP = pas du contrôle (FPManeuverCheck.SAMPLE_STEP)
    -- (04/12 soir, vigne 249, Hardi Mercury : étoiles toutes refusées « outil pas aligné à l'entrée (0,51 m) ») but
    -- atteint seulement si l'outil sera aussi dans l'axe du couloir au début de la passe (écart de côté de l'outil
    -- divisé par e à chaque longueur d'attelage en roulant tout droit) : demi-tour plus large, la place est prise
    TOOL_V = 0.2,
    GOAL_V = 0.25, GOAL_H = math.rad(3), ENTRY_TOL = math.rad(3), ANGLE_MARGIN = math.rad(3),
    CELL = 0.25, CELL_A = math.rad(6), REV_K = 1.5, CUSP_M = 4.0, W = 5.0, MAX_NODES = 20000, PLAN_NODES = 60000, MARGIN = 0.1,
    FREE_CELL = 0.2, LANE_MARGIN = 0.15, GOAL_TRIES = 20, TICK_NODES = 100, FRAME_MIN = 8,
}

local function starHeap(h, n)
    h[#h + 1] = n
    local i = #h
    while i > 1 do
        local p = math.floor(i / 2)
        if h[p].f <= h[i].f then break end
        h[p], h[i] = h[i], h[p]
        i = p
    end
end

local function starPop(h)
    local top, last = h[1], h[#h]
    h[#h] = nil
    if #h > 0 then
        h[1] = last
        local i = 1
        while true do
            local l, r, s = 2 * i, 2 * i + 1, i
            if l <= #h and h[l].f < h[s].f then s = l end
            if r <= #h and h[r].f < h[s].f then s = r end
            if s == i then break end
            h[s], h[i] = h[i], h[s]
            i = s
        end
    end
    return top
end

-- un pas ds (signé) à la courbure k ; état { u, v, hd, tu, tv, g } (essieu de l'outil tu, tv ; g = cap tracteur - cap
-- outil), repère du départ ; même modèle que FPManeuverKinematics.simulate (poursuite en avant, recul guidé droit)
local function starStep(m, st, ds, k)
    local dh = k * ds
    local mid = st.hd + dh / 2
    local len = abs(k) > 1e-9 and (2 * math.sin(dh / 2) / k) or ds
    local u, v = st.u + len * math.cos(mid), st.v + len * math.sin(mid)
    local hd = st.hd + dh
    local hu, hv = u - m.h * math.cos(hd), v - m.h * math.sin(hd)
    local tu, tv
    if ds < 0 then
        tu, tv = hu - m.L * math.cos(hd), hv - m.L * math.sin(hd)
    else
        local du, dv = hu - st.tu, hv - st.tv
        local d = math.sqrt(du * du + dv * dv)
        if d < 1e-9 then
            tu, tv = st.tu, st.tv
        else
            tu, tv = hu - m.L * du / d, hv - m.L * dv / d
        end
    end
    return { u = u, v = v, hd = hd, tu = tu, tv = tv, g = K.wrap(hd - atan2(hv - tv, hu - tu)) }
end

-- (04/12) calcul étalé : temps de l'image passé ? (STAR.FRAME_MIN états au moins par image, pour avancer)
local function starFrameOver()
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    if rp == nil or rp.clock == nil then
        return false
    end
    return (rp.clock() - rp.t0) * 1000 >= (rp.budget or 10)
end

-- sv : état gardé de la recherche (calcul étalé) : reprise là où l'image précédente s'est arrêtée
local function starTurn0(P, sv)
    local ctx, m, T = P.ctx, P.m, M.STAR
    local Sx = toTractor(m, ctx.from, P.d0)
    local Ex = toTractor(m, ctx.to, P.d1)
    local l0 = left(P.d0)
    local rel = { x = Ex.x - Sx.x, z = Ex.z - Sx.z }
    local eu, ev = dot(rel, P.d0), dot(rel, l0)
    local side = ev >= 0 and 1 or -1
    local D = abs(ev)
    -- bout des rangs : centre de l'outil en fin de passe ; couloirs à v = 0 et v = D (repère du départ, u le long de la passe)
    local uRow = dot({ x = ctx.from.x - Sx.x, z = ctx.from.z - Sx.z }, P.d0)
    local lh = (ctx.vineSpacing or 3.0) / 2 - T.LANE_MARGIN
    sv = sv or {}
    sv.cache = sv.cache or {}
    local cache = sv.cache
    local fieldIdx = ctx.obstacleAt ~= nil and C.index(ctx.field) or nil
    local function passable(u, v)
        local key = math.floor(u / T.FREE_CELL + 0.5) * 100003 + math.floor(v / T.FREE_CELL + 0.5)
        local c = cache[key]
        if c == nil then
            local x = Sx.x + u * P.d0.x + side * v * l0.x
            local z = Sx.z + u * P.d0.z + side * v * l0.z
            c = C.passable(ctx, x, z) and (ctx.obstacleAt == nil or C.obstacle(ctx, fieldIdx, x, z) == nil)
            cache[key] = c
        end
        return c
    end
    -- strict : hors des couloirs (recul braqué, ou après la première marche avant)
    local function free(u, v, strict)
        if u < uRow then
            if strict then return false end
            if abs(v) > lh and abs(v - D) > lh then return false end
        end
        return passable(u, v)
    end
    local toolW = m.bodyWidth or m.width
    local zT, tl = m.zTool or 0, m.toolLen or 1.5
    local tFront, tRear = zT + tl / 2, tl / 2 - zT
    -- points de contrôle tous les STAR.SAMPLE m au plus (les rangs de vigne sont des îlots fins)
    local function box(cu, cv, h, front, rear, w, strict)
        local c, s, hw = math.cos(h), math.sin(h), w / 2
        local nl = math.max(1, math.ceil((front + rear) / T.SAMPLE))
        local nw = math.max(1, math.ceil(w / T.SAMPLE))
        for i = 0, nl do
            local l = -rear + (front + rear) * i / nl
            for j = 0, nw do
                local k = -hw + w * j / nw
                if (i == 0 or i == nl or j == 0 or j == nw) and not free(cu + l * c - k * s, cv + l * s + k * c, strict) then
                    return false
                end
            end
        end
        return true
    end
    -- (04/12 soir, vigne 249 : étoile du plan refusée en roulant, « point 3 hors du champ ou sur un rang (812.2, 300.4) »)
    -- même test des rangs que la conduite (centres du tracteur et de l'outil, FPPlanVines.rowTest)
    local rowsT = type(ctx.vineRows) == "function" and ctx.vineRows or nil
    local function onRow(u, v)
        return rowsT(Sx.x + u * P.d0.x + side * v * l0.x, Sx.z + u * P.d0.z + side * v * l0.z)
    end
    local function poseOk(st, strict)
        local th = st.hd - st.g
        local tu, tv = st.tu, st.tv
        if rowsT ~= nil and (onRow(st.u, st.v) or onRow(tu, tv)) then
            return false
        end
        return box(st.u, st.v, st.hd, m.tf + T.MARGIN, m.trr + T.MARGIN, m.tw + 2 * T.MARGIN, strict)
            and box(tu, tv, th, tFront + T.MARGIN, tRear + T.MARGIN, toolW + 2 * T.MARGIN, strict)
    end
    local kMax = 1 / max(P.r, 1)
    local start = { u = 0, v = 0, hd = 0, g = 0, tu = -(m.h + m.L), tv = 0, cost = 0, dir = 0, fwd = false }
    local function heur(st)
        return abs(st.v - D) + abs(K.wrap(st.hd - PI)) / kMax
    end
    -- clé numérique de la case de l'état (u, v à CELL près, cap et attelage à CELL_A près, marche avant déjà faite)
    local function key(st)
        local ku = math.floor(st.u / T.CELL + 0.5) + 2048
        local kv = math.floor(st.v / T.CELL + 0.5) + 2048
        local kh = math.floor(K.wrap(st.hd) / T.CELL_A + 0.5) + 32
        local kg = math.floor(st.g / T.CELL_A + 0.5) + 32
        return (((ku * 4096 + kv) * 64 + kh) * 64 + kg) * 2 + (st.fwd and 1 or 0)
    end
    local canYield = ctx.tick ~= nil and (ctx.direct or (FPPlan ~= nil and FPPlan.yieldInPcall ~= nil and FPPlan.yieldInPcall()))
    local nSteps = math.floor(T.MOVE / T.STEP + 0.5)
    if sv.open == nil then
        sv.open, sv.closed, sv.nodes, sv.tries = {}, {}, 0, 0
        start.f = T.W * heur(start)
        starHeap(sv.open, start)
    end
    local open, closed = sv.open, sv.closed
    local nodes, tries, best = sv.nodes, sv.tries, sv.best
    local here = 0
    while #open > 0 and nodes < T.MAX_NODES and tries < T.GOAL_TRIES do
        if here >= T.FRAME_MIN and starFrameOver() then
            sv.nodes, sv.tries, sv.best = nodes, tries, best
            error(FPPlan.PAUSE, 0)
        end
        here = here + 1
        local n = starPop(open)
        local kk = key(n)
        if not closed[kk] then
            closed[kk] = true
            nodes = nodes + 1
            if canYield and nodes % T.TICK_NODES == 0 then
                ctx.tick(M.EVAL_TICK)
            end
            -- but : dans l'axe du couloir suivant, avant le début de la passe ; l'outil finit aligné en roulant tout droit
            -- jusqu'au début de la passe (écart d'attelage divisé par e à chaque longueur d'attelage)
            if abs(n.v - D) <= T.GOAL_V and abs(K.wrap(n.hd - PI)) <= T.GOAL_H and n.u - eu >= T.ENTRY_MIN
                and abs(n.g) * math.exp(-(n.u - eu) / max(m.L + m.h, 0.5)) <= T.ENTRY_TOL
                and (not m.trailed or abs(n.tv - D) * math.exp(-(n.u - eu) / max(m.L, 0.5)) <= T.TOOL_V) then
                -- morceaux : mouvements (fusionnés quand identiques) puis ligne droite jusqu'au début de la passe suivante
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
                segs[#segs + 1] = S.line(n.u - eu)
                if side < 0 then
                    segs = S.mirror(segs)
                end
                local c = evaluate0(P, { kind = "etoile", start = Sx, segs = segs, startTool = { x = ctx.from.x, z = ctx.from.z },
                    endTool = { x = ctx.to.x, z = ctx.to.z }, frame = { sx = Sx.x, sz = Sx.z, ux = P.d0.x, uz = P.d0.z } })
                if best == nil or (c.valid and not best.valid) or (c.valid == best.valid and c.violations < best.violations) then
                    best = c
                end
                if c.valid then
                    break
                end
            end
            for _, dir in ipairs({ 1, -1 }) do
                for _, sf in ipairs(T.STEERS) do
                    local k = sf * kMax
                    local rev = dir < 0
                    -- recul : droit seulement, outil aligné avant de reculer (conduite : recul guidé, FPManeuverKinematics) ;
                    -- couloir fini : recul permis seulement avant toute marche avant
                    local strict = n.fwd and rev
                    if not rev or (sf == 0 and (n.dir == -1 or abs(n.g) <= K.ALIGN_TOL - T.ANGLE_MARGIN)) then
                        local cur, ok = n, true
                        local lim = m.maxAngle - T.ANGLE_MARGIN
                        for i = 1, nSteps do
                            cur = starStep(m, cur, dir * T.STEP, k)
                            if abs(cur.g) > lim then ok = false break end
                            if cur.u < eu or ((i % T.CHECK_EVERY == 0 or i == nSteps) and not poseOk(cur, strict)) then ok = false break end
                        end
                        if ok then
                            local cost = n.cost + T.MOVE * (rev and T.REV_K or 1) + ((n.dir ~= 0 and n.dir ~= dir) and T.CUSP_M or 0)
                            local child = { u = cur.u, v = cur.v, hd = cur.hd, g = cur.g, tu = cur.tu, tv = cur.tv, cost = cost, dir = dir,
                                fwd = n.fwd or not rev, parent = n, mv = { k = k, rev = rev } }
                            if not closed[key(child)] then
                                child.f = cost + T.W * heur(child)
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
    return best, nodes
end

-- une recherche par bout de passe et par plan (ctx.starCache, table du calcul) ; STAR.PLAN_NODES états au plus pour
-- tout le plan (petits PC : le calcul en jeu n'est pas étalé pendant une recherche)
local function starTurn1(P)
    local ctx = P.ctx
    local sc = ctx.starCache
    local k = string.format("%.1f|%.1f|%.1f|%.1f", ctx.from.x, ctx.from.z, ctx.to.x, ctx.to.z)
    if sc ~= nil then
        local hit = sc[k]
        if hit ~= nil then
            return hit.c, hit.n
        end
        if (sc.nodes or 0) >= M.STAR.PLAN_NODES then
            return nil, 0
        end
    end
    -- calcul étalé : recherche reprise d'une image à l'autre (FPPlan.PAUSE), état gardé dans le calcul en cours
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    local sv = nil
    if rp ~= nil then
        rp.starState = rp.starState or {}
        sv = rp.starState[k] or {}
        rp.starState[k] = sv
    end
    local c, n = starTurn0(P, sv)
    if rp ~= nil then
        rp.starState[k] = nil
    end
    if sc ~= nil then
        sc.nodes = (sc.nodes or 0) + (n or 0)
        sc[k] = { c = c, n = n }
    end
    return c, n
end

local function starTurn(P)
    local ctx = P.ctx
    if FPPlan == nil or FPPlan.rp == nil then
        return starTurn1(P)
    end
    local ok, c, n = FPPlan.memoCall(string.format("etoile|%.2f|%.2f", ctx.from.x, ctx.from.z), false, starTurn1, P)
    if not ok then
        error(c, 0)
    end
    return c, n
end
fpp.starHeap, fpp.starPop, fpp.starFrameOver, fpp.starTurn = starHeap, starPop, starFrameOver, starTurn -- [morceau]
