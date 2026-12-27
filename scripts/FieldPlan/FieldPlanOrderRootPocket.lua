-- [morceau] RootPocket : poche de coin de l'arracheuse. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, plog, G, unit = fpp.O, fpp.plog, fpp.G, fpp.unit -- [morceau]

-- coin vif p d'un tour (cap h0 en arrivant, h1 en repartant) : travail jusqu'au point de levée du candidat
-- (startTool), manœuvre, reprise au point de baisse (endTool) ; coin arrondi du catalogue : l'outil reste baissé.
-- Sans catalogue : côté qui arrive prolongé jusqu'au bord, reprise juste après la bande déjà faite, Dubins.
-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT arracheuse-coin-poche] (18/12, champ 56, Varitron 470) COIN DÉGAGÉ de l'arracheuse, 1er tour seulement,
-- coin saillant de 60 à 120°, machine qui peut reculer (à part du coin en éventail de la moissonneuse).
-- Zone de travail = deux outils : la coupe aux repères avant, la ramasseuse aux repères arrière (toolLen plus loin) ;
-- les deux doivent passer partout. En jeu, sur une ligne, ce sont les repères AVANT qui sont posés sur les points du
-- plan ; dans une manœuvre, le tracteur suit tx, tz.
--   1. passe du bord : tout droit jusqu'à ce que la COUPE arrive au bout du champ du côté suivant (la coupe dirige ;
--      un peu hors du champ permise hors Strict, si la bordure le permet et sans obstacle ; sinon arrêt avant) ; levée ;
--   2. recul droit sur sa trace ;
--   3. bande j (1 .. ROOT_POCKETS) : en avant, coupe baissée sur la trace du bord, départ DE BIAIS (ROOT_POCKET_DIAG_DEG)
--      jusqu'à la ligne d'à côté (j écarts de tour), tout droit jusqu'au bord (coupe au bout comme en 1) ; levée ;
--      recul sur la même trace jusqu'à la trace du bord ;
--   4. le coin habituel (catalogue) part de là, dans le coin dégagé.
-- Le tracteur suit l'arracheur comme une remorque suit son attelage (l'arracheur tient le biais et la ligne, le
-- tracteur s'aligne derrière) ; chaque morceau est contrôlé comme une manœuvre (champ, bordure, obstacle, culture)
-- avant d'être posé ; la première bande qui ne passe pas arrête les bandes. Rend le nombre de bandes faites.
-- ------------------------------------------------------------------------------------------------------------
O.ROOT_POCKETS = 3            -- bandes de dégagement au plus (en plus de la passe du bord)
O.ROOT_POCKET_MIN_DEG = 60
O.ROOT_POCKET_MAX_DEG = 120
O.ROOT_POCKET_EDGE_STEP = 0.25
O.ROOT_POCKET_SIDE_TOL = 0.1  -- m : marge des côtés de l'arracheur sur le contour (tracé du 1er tour au ras)
O.ROOT_POCKET_DIAG_DEG = 25   -- départ de biais de la bande (courbe du tracteur derrière : tan(25°)/6,25 m = rayon 13 m)
O.ROOT_POCKET_LEAD = 4        -- m tout droit sur la trace du bord avant le biais (coupe baissée là, alignée)
O.ROOT_POCKET_ALIGN = 6       -- m tout droit sur la ligne avant le coin du tour suivant (machine réalignée)
O.ROOT_POCKET_PAST = 0.2      -- m : coupe au-delà du dernier point du champ de la bande (la coupe dirige)
O.ROOT_POCKET_BACK_STEP = 0.5 -- m : recul du bout de passe quand la sortie ne passe pas (obstacle, bordure)
O.ROOT_TURN_COVER = 6.0   -- m : bandes dégagées au-delà du point où la coupe rejoint la ligne suivante
O.ROOT_POCKETS_TURN = 6   -- bandes au plus quand le virage en demande plus que ROOT_POCKETS
O.ROOT_TURN_ALIGN_MIN = 3.0 -- m tout droit au moins sur la ligne suivante après le virage (au plus ROOT_POCKET_ALIGN)
O.ROOT_TURN_LINE_TOL = 0.25 -- m : écart à l'axe du coin au-delà duquel le côté suivant n'est plus droit

function O.rootPocket(bld, p, h0, h1, nextP, o)
    local job, v = bld.job, bld.vehicle
    local S, K, C = FPManeuverShapes, FPManeuverKinematics, FPManeuverCheck
    if job == nil or job.rootEntry ~= true or o == nil or o.ring ~= 1 or o.island ~= nil or v == nil or v.canReverse == false
        or bld.cornerConcave or S == nil or K == nil or C == nil or job.boundary == nil or nextP == nil then
        return 0
    end
    local geo = G()
    local turn = geo.wrap(h1 - h0)
    local phi = math.abs(turn)
    if phi < math.rad(O.ROOT_POCKET_MIN_DEG) or phi > math.rad(O.ROOT_POCKET_MAX_DEG) then
        return 0
    end
    local w, R = bld.width or 0, bld.radius or 0
    if w < 1 or R < 1 then
        return 0
    end
    if bld.freePending ~= nil then
        O.freeSync(bld)
    end
    local sg = turn > 0 and 1 or -1
    local d0 = unit(h0)
    local n0 = { x = -sg * d0.z, z = sg * d0.x } -- vers l'intérieur du tour
    local strict = job.strict == true
    local ctx = {
        width = w, frontMarker = v.frontMarker, backMarker = v.backMarker, hitch = v.hitch, offsetX = v.offsetX or 0,
        tractor = v.tractor, canReverse = v.canReverse, turnRadius = R,
        field = job.boundary, islands = job.islandPolys or {}, outside = job.outside,
        obstacleAt = job.obstacleAt, obstacleCache = job.obstacleCache, rootCorner = true, harvest = true,
        edgeTol = (not strict and (job.outerOverlap or 0) > 0) and (job.outerOverlap + 0.3) or nil,
    }
    local m = K.model(ctx)
    local a = -m.a -- tracteur -> centre de l'arracheur (devant)
    if m.trailed or a < 1 or math.abs(m.ox or 0) > 0.05 then
        return 0
    end
    local poly = job.boundary
    local hl, hw = (m.toolLen or 0) / 2, w / 2
    local edge = strict and 0 or (job.outerOverlap or 0)
    local function at(s, off)
        return { x = p.x + d0.x * s + n0.x * off, z = p.z + d0.z * s + n0.z * off }
    end
    -- arracheur (centre c, cap h0) entièrement dans le champ (débord du tour permis hors Strict)
    local function toolIn(c)
        local fx, fz = c.x + d0.x * (hl - edge), c.z + d0.z * (hl - edge)
        local bx, bz = c.x - d0.x * hl, c.z - d0.z * hl
        local s = hw - edge - O.ROOT_POCKET_SIDE_TOL
        for _, q in ipairs({ { fx, fz }, { fx + n0.x * s, fz + n0.z * s }, { fx - n0.x * s, fz - n0.z * s },
            { bx + n0.x * s, bz + n0.z * s }, { bx - n0.x * s, bz - n0.z * s } }) do
            if not geo.inside(poly, q[1], q[2]) then
                return false
            end
        end
        return true
    end
    local sTop = w + hl + 2
    local sLow = -(4 * R + hl + 60)
    -- centre le plus loin, arracheur entier dans le champ, sur la ligne écartée de off (s compté depuis p)
    local function farthest(off)
        local s = sTop
        while s > sLow do
            if toolIn(at(s, off)) then
                return s
            end
            s = s - O.ROOT_POCKET_EDGE_STEP
        end
        return nil
    end
    -- bande de la ligne off (largeur de l'arracheur) : premier et dernier s du champ devant (le bord du côté suivant)
    local function bandEdge(off)
        local first, last = nil, nil
        for k = 0, 6 do
            local u = off - hw + O.ROOT_POCKET_SIDE_TOL + (w - 2 * O.ROOT_POCKET_SIDE_TOL) * k / 6
            local s = sTop + hl
            while s > sLow do
                local q = at(s, u)
                if geo.inside(poly, q.x, q.z) then
                    break
                end
                s = s - O.ROOT_POCKET_EDGE_STEP
            end
            if s > sLow then
                first = first == nil and s or math.min(first, s)
                last = last == nil and s or math.max(last, s)
            end
        end
        return first, last
    end
    local s0 = farthest(0)
    if s0 == nil then
        plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : coin dégagé impossible, arracheur hors du champ au bord", p.x, p.z)
        return 0
    end
    local step = w - (v.headlandOverlap or 0)
    local nRings = #(v.rings or {})
    if nRings == 0 then
        nRings = tonumber(job.headlandCount) or 0
    end
    local maxJ = math.min(O.ROOT_POCKETS, math.max(0, nRings - 1))
    local room = o.fanAhead or geo.dist(p, nextP)
    while maxJ > 0 and (maxJ + 1) * step > room - 2 do
        maxJ = maxJ - 1
    end
    -- [FP arracheuse-coin-braque] bandes jusqu'au point où la coupe rejoindra la ligne suivante (virage possible
    -- seulement hors Strict : l'arrière sort du champ en tournant ; et si le côté suivant est assez long)
    local tg = (not strict) and O.rootTurnGeo(phi, a + hl, R) or nil -- la coupe (avant de l'arracheur) mène
    local whyT0 = strict and "Strict, l'arrière de la machine sortirait du champ" or nil
    -- fin du virage sur la ligne suivante elle-même : longueur du côté qui suit le coin tant qu'il reste droit (à
    -- O.ROOT_TURN_LINE_TOL près de l'axe du coin ; le 1er tour écarté des arbres est redécoupé tous les 0,9 m), sinon la
    -- ligne reprendrait à côté après un pli
    local segRoom = geo.dist(p, nextP)
    if o.sidePts ~= nil then
        local P, k0, kn = o.sidePts.pts, o.sidePts.i, o.sidePts.n
        local e1 = unit(h1)
        local sMax = 0
        for k = k0 + 1, kn do
            local q = P[k]
            local rx, rz = q.x - p.x, q.z - p.z
            local along = rx * e1.x + rz * e1.z
            if math.abs(rz * e1.x - rx * e1.z) > O.ROOT_TURN_LINE_TOL or along < sMax - 0.01 then
                break
            end
            sMax = along
            if q.corner then
                break
            end
        end
        segRoom = math.max(segRoom, sMax)
    end
    local alignT = tg ~= nil and math.min(O.ROOT_POCKET_ALIGN, segRoom - 1 - tg.t) or 0
    if tg ~= nil and alignT < O.ROOT_TURN_ALIGN_MIN then
        whyT0 = string.format("côté suivant trop court (%.1f m pour %.1f m)", segRoom - 1, tg.t + O.ROOT_TURN_ALIGN_MIN)
        tg = nil
    end
    if tg ~= nil and step > 0.5 then
        local need = math.ceil(((tg.t + O.ROOT_TURN_COVER) * math.sin(math.pi - phi) - hw) / step)
        local want = math.min(need, O.ROOT_POCKETS_TURN, math.max(0, nRings - 1))
        while want > maxJ and (want + 1) * step > room - 2 do
            want = want - 1
        end
        maxJ = math.max(maxJ, want)
    end
    -- bandes récoltées par ce coin, pas encore posées : points de l'arracheur (zone libre = à moins de hw)
    local function near(list, x, z)
        local h2 = hw * hw
        for k = 2, #list do
            local pa, pb = list[k - 1], list[k]
            local dx, dz = pb.x - pa.x, pb.z - pa.z
            local L2 = dx * dx + dz * dz
            local t = L2 > 1e-9 and math.max(0, math.min(1, ((x - pa.x) * dx + (z - pa.z) * dz) / L2)) or 0
            local ex, ez = x - pa.x - t * dx, z - pa.z - t * dz
            if ex * ex + ez * ez <= h2 then
                return true
            end
        end
        return false
    end
    local base = bld.free ~= nil and bld.free.fn or nil
    -- contrôle d'un tracé du tracteur (pts) : poses, champ, bordure, obstacles, culture ; extras = bandes faites ici
    local function check(pts, from, working, extras, crop)
        local poses, kreason = K.simulate(m, pts)
        if kreason ~= nil then
            return nil, kreason
        end
        local last = poses[#poses]
        local zone = {
            from = { x = from.x, z = from.z, dx = d0.x, dz = d0.z },
            to = { x = last.tx, z = last.tz, dx = math.cos(last.th or h0), dz = math.sin(last.th or h0) },
            halfW = m.width / 2, toolLen = m.toolLen, working = working,
            tractorReach = math.max(0, m.a) + m.tf + C.CORRIDOR_TOL,
        }
        ctx.free = base ~= nil and function(x, z)
            if base(x, z) then
                return true
            end
            for _, list in ipairs(extras) do
                if near(list, x, z) then
                    return true
                end
            end
            return false
        end or nil
        -- roues plus larges que l'arracheur : permises sur la culture des tours suivants le long des bandes
        ctx.cropLast = crop or nil
        local bad, reason = C.sweep(ctx, m, poses, zone, nil)
        ctx.cropLast = nil
        if bld.tick ~= nil then
            bld.tick(#pts)
        end
        if bad > 0 then
            return nil, reason
        end
        local tool = {}
        for i = 1, #poses, 2 do
            tool[#tool + 1] = { x = poses[i].tx, z = poses[i].tz }
        end
        tool[#tool + 1] = { x = last.tx, z = last.tz }
        return { pts = pts, poses = poses, tool = tool }
    end
    -- recul droit, arracheur de « from » jusqu'à « to » sur la même ligne (cap h0)
    local function backLine(from, to, extras)
        local T = { x = from.x - a * d0.x, z = from.z - a * d0.z }
        local pts = S.integrate(T.x, T.z, h0, { S.line(-geo.dist(from, to)) }, R, C.SAMPLE_STEP)
        return check(pts, from, false, extras, true)
    end
    -- tracteur derrière l'arracheur qui suit la polyligne tool (départ aligné au cap h0) : poursuite d'attelage
    -- (le tracteur va vers l'arracheur, à la distance a) ; refus si la courbe du tracteur dépasse le braquage
    local function follow(tool, dist)
        local a = dist or a -- [FP arracheuse-coin-braque] dist : tracteur -> coupe quand la coupe mène
        local q0 = tool[1]
        local rx, rz = q0.x - a * d0.x, q0.z - a * d0.z
        local pts = { { x = rx, z = rz, h = h0, reverse = false, seg = 1 } }
        local kMax = 1 / R
        local hPrev = h0
        for i = 2, #tool do
            local q = tool[i]
            local dx, dz = q.x - rx, q.z - rz
            local L = math.sqrt(dx * dx + dz * dz)
            local nx, nz = q.x - a * dx / L, q.z - a * dz / L
            local ds = math.sqrt((nx - rx) ^ 2 + (nz - rz) ^ 2)
            local h = math.atan2(dz, dx)
            if ds > 1e-4 and math.abs(geo.wrap(h - hPrev)) / ds > kMax * 1.05 then
                return nil, "biais trop serré pour le braquage"
            end
            rx, rz, hPrev = nx, nz, h
            pts[#pts + 1] = { x = rx, z = rz, h = h, reverse = false, seg = q.seg or 1 }
        end
        return pts
    end
    local function densify(list)
        local out = { { x = list[1].x, z = list[1].z, seg = 1 } }
        for k = 2, #list do
            local pa, pb = list[k - 1], list[k]
            local L = geo.dist(pa, pb)
            local n = math.max(1, math.ceil(L / C.SAMPLE_STEP))
            for i = 1, n do
                out[#out + 1] = { x = pa.x + (pb.x - pa.x) * i / n, z = pa.z + (pb.z - pa.z) * i / n, seg = k - 1 }
            end
        end
        return out
    end
    local function reversed(pts)
        local out = {}
        for i = #pts, 1, -1 do
            local q = pts[i]
            out[#out + 1] = { x = q.x, z = q.z, h = q.h, reverse = true, seg = q.seg }
        end
        return out
    end
    -- bout de passe sur la ligne off, depuis sFrom : coupe (avant de l'arracheur) au dernier point du champ de la
    -- bande ; hors Strict la coupe sort du champ si la bordure le permet et sans obstacle, sinon on
    -- recule le bout (le morceau qui manque reste) ; jamais moins loin que l'arracheur entier dans le champ
    local function passEnd(off, lead, extras)
        local sIn = farthest(off)
        if sIn == nil then
            return nil, "arracheur hors du champ au bord"
        end
        local _, sLast = bandEdge(off)
        local sWant = sIn
        if not strict and sLast ~= nil then
            sWant = math.max(sIn, sLast + O.ROOT_POCKET_PAST - hl)
        end
        local sEnd = sWant
        while sEnd > sIn + 1e-6 do
            local pts = lead(sEnd)
            if pts ~= nil then
                local r = check(pts, pts.fromTool, true, extras, true)
                if r ~= nil then
                    return sEnd, nil, r, sWant
                end
            end
            sEnd = math.max(sIn, sEnd - O.ROOT_POCKET_BACK_STEP)
        end
        local pts, why = lead(sIn)
        if pts == nil then
            return nil, why
        end
        local r, why2 = check(pts, pts.fromTool, true, extras, true)
        if r == nil then
            return nil, why2
        end
        return sIn, nil, r, sWant
    end
    -- 1 : passe du bord (ligne 0) depuis le dernier point posé, jusqu'au bout
    local lastWp = bld.wps[#bld.wps]
    local sStart = math.min(s0 - 12, -12)
    if lastWp ~= nil then
        local sl = (lastWp.x - p.x) * d0.x + (lastWp.z - p.z) * d0.z
        if sl > sStart then
            sStart = math.min(sl, s0 - 2)
        end
    end
    local startTool = at(sStart, 0)
    local ext0 = { lastWp ~= nil and { x = lastWp.x, z = lastWp.z } or startTool, startTool }
    local e1, why1, r1, want1 = passEnd(0, function(sEnd)
        local list = follow(densify({ startTool, at(sEnd, 0) }))
        if list ~= nil then
            list.fromTool = startTool
        end
        return list
    end, { ext0 })
    if e1 == nil then
        plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : coin dégagé impossible, passe du bord : %s", p.x, p.z, tostring(why1))
        return 0
    end
    local c1 = at(e1, 0)
    local ext = { ext0[1], startTool, c1 }
    -- 2-3 : bandes, départs de biais depuis la trace du bord ; ligne j réalignée avant le coin du tour j+1
    local tanB = math.tan(math.rad(O.ROOT_POCKET_DIAG_DEG))
    local tanHalf = math.tan(phi / 2)
    local plans, Pprev = {}, e1 - hl - 1
    for j = 1, maxJ do
        local off = j * step
        local first = bandEdge(off)
        if first == nil then
            break
        end
        local sE = math.min(first - O.ROOT_POCKET_ALIGN, -off * tanHalf - O.ROOT_POCKET_ALIGN)
        local D = off / tanB
        local P = math.min(Pprev, sE - D - O.ROOT_POCKET_LEAD)
        plans[j] = { off = off, P = P, D = D }
        Pprev = P
    end
    if #plans == 0 then
        return 0
    end
    local back, whyB = backLine(c1, at(plans[1].P, 0), { ext })
    if back == nil then
        plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : coin dégagé impossible, recul de %.0f m : %s", p.x, p.z,
            e1 - plans[1].P, tostring(whyB))
        return 0
    end
    local ok, extras = {}, { ext }
    local lastP = plans[1].P
    local done = { { 0, e1 } }
    for j, b in ipairs(plans) do
        local move = nil
        if b.P < lastP - 1e-6 then
            move = backLine(at(lastP, 0), at(b.P, 0), extras)
            if move == nil then
                plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : bande de dégagement %d impossible (recul sur la trace du bord)", p.x, p.z, j)
                break
            end
        end
        local A0 = at(b.P, 0)
        local A1 = at(b.P + O.ROOT_POCKET_LEAD, 0)
        local A2 = at(b.P + O.ROOT_POCKET_LEAD + b.D, b.off)
        local eJ, whyJ, ra = passEnd(b.off, function(sEnd)
            local list, why = follow(densify({ A0, A1, A2, at(sEnd, b.off) }))
            if list ~= nil then
                list.fromTool = A0
            end
            return list, why
        end, extras)
        local rb = nil
        if eJ ~= nil then
            local ex2 = { ext, ra.tool }
            for _, r in ipairs(ok) do
                ex2[#ex2 + 1] = r.fwd.tool
            end
            rb, whyJ = check(reversed(ra.pts), ra.tool[#ra.tool], false, ex2, true)
        end
        if eJ == nil or rb == nil then
            plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : bande de dégagement %d impossible (%s)", p.x, p.z, j, tostring(whyJ))
            break
        end
        ok[#ok + 1] = { move = move, fwd = ra, rev = rb }
        extras[#extras + 1] = ra.tool
        done[#done + 1] = { b.off, eJ }
        lastP = b.P
    end
    -- pose : passe du bord (repères avant posés sur la ligne : bout = centre + hl), recul, bandes
    local function put(r, kind, lower, name)
        local keep = math.max(1, math.floor(S.STEP / C.SAMPLE_STEP + 0.5))
        local pts, poses = r.pts, r.poses
        local np, firstPt = #pts, true
        for i = 2, np do
            local q = pts[i]
            if (i - 1) % keep == 0 or i == np or pts[i + 1].seg ~= q.seg or pts[i + 1].reverse ~= q.reverse then
                local wp = bld:point(poses[i].tx, poses[i].tz, kind, { maneuver = name or "coin-poche", ring = 1 })
                wp.reverse = q.reverse == true
                wp.tx, wp.tz, wp.tractorSet = q.x, q.z, true
                if lower and firstPt then
                    wp.lower = true
                end
                firstPt = false
            end
        end
    end
    bld:lineTo(startTool.x, startTool.z, "headland", { ring = o.ring, island = o.island })
    put(r1, "headland", true)
    bld:last().raise = true
    -- [FP arracheuse-coin-fin-ramasseuse] repère de fin de ligne (coupe au bout) : la fonction de fin de ligne de la
    -- conduite finit pour la ramasseuse si c'est possible, revient au repère, puis le plan reprend (recul de la bande)
    bld:last().rootFinish = true
    bld.pendingReverse = false
    put(back, "turn", false)
    for _, r in ipairs(ok) do
        if r.move ~= nil then
            put(r.move, "turn", false)
        end
        bld.pass = bld.pass + 1
        bld.pendingReverse = false
        put(r.fwd, "headland", true)
        bld:last().raise = true
        bld:last().rootFinish = true -- [FP arracheuse-coin-fin-ramasseuse]
        put(r.rev, "turn", false)
    end
    bld.pass = bld.pass + 1
    bld.pendingReverse = false
    -- reprise en avant sur la trace du bord, arracheur baissé, jusqu'au coin habituel
    local q = at(lastP + 1, 0)
    -- [FP-DEBUT arracheuse-coin-braque] ou virage braqué dans le champ vers la ligne suivante
    local turned, whyT, turnEnd = nil, whyT0, nil
    if tg ~= nil then
        local d1 = unit(h1)
        local n1 = { x = -sg * d1.z, z = sg * d1.x }
        local function loc(x, y)
            return { x = p.x + d0.x * x + n0.x * y, z = p.z + d0.z * x + n0.z * y }
        end
        local E
        local list = { q }
        if tg.k > lastP + 1 + 0.5 then
            list[#list + 1] = loc(tg.k, 0)
        end
        local nArc = math.max(2, math.ceil(tg.rho * (phi - tg.beta) / 0.5))
        for i = (tg.k > lastP + 1 + 0.5) and 1 or 0, nArc do
            local th = tg.beta + (phi - tg.beta) * i / nArc
            list[#list + 1] = loc(tg.ox + tg.rho * math.sin(th), tg.oy - tg.rho * math.cos(th))
        end
        E = list[#list]
        if tg.k <= lastP + 1 then
            whyT = string.format("départ du virage derrière la reprise (%.1f m)", tg.k)
        else
            turnEnd = { x = E.x + d1.x * alignT, z = E.z + d1.z * alignT }
            list[#list + 1] = turnEnd
            local pts, whyF = follow(densify(list), a + hl)
            if pts == nil then
                whyT = whyF
            else
                -- la coupe reste en dedans des lignes du tour (arc dans l'angle) ; machine contrôlée comme les bandes
                local rt, whyC = check(pts, q, true, extras, true)
                if rt == nil then
                    whyT = whyC
                else
                    -- bande du 1er tour autour du coin (jusqu'au début de la bande du 2e tour) : déjà récoltée par la
                    -- passe du bord, les bandes ou le virage ; balayage réel de la coupe (perpendiculaire à la machine :
                    -- en virage elle avance de biais et balaie moins large)
                    local st = 0.5
                    local cov = {}
                    local function key(x, z)
                        return (math.floor(x / st) + 1000000) * 10000000 + (math.floor(z / st) + 1000000)
                    end
                    local function mark(poses)
                        for i = 2, #poses do
                            local A, Bp = poses[i - 1], poses[i]
                            local ha, hb = A.th or h0, Bp.th or h0
                            local la = { x = -math.sin(ha), z = math.cos(ha) }
                            local lb = { x = -math.sin(hb), z = math.cos(hb) }
                            -- ligne de la coupe : devant le centre de l'arracheur
                            local ax, az = A.tx + math.cos(ha) * hl, A.tz + math.sin(ha) * hl
                            local bx, bz = Bp.tx + math.cos(hb) * hl, Bp.tz + math.sin(hb) * hl
                            local Q = { { ax + la.x * hw, az + la.z * hw }, { ax - la.x * hw, az - la.z * hw },
                                { bx - lb.x * hw, bz - lb.z * hw }, { bx + lb.x * hw, bz + lb.z * hw } }
                            local x1, x2, z1, z2 = math.huge, -math.huge, math.huge, -math.huge
                            for _, c in ipairs(Q) do
                                x1, x2, z1, z2 = math.min(x1, c[1]), math.max(x2, c[1]), math.min(z1, c[2]), math.max(z2, c[2])
                            end
                            if x2 - x1 < 30 and z2 - z1 < 30 then
                                local x = (math.floor(x1 / st) + 0.5) * st
                                while x <= x2 do
                                    local z = (math.floor(z1 / st) + 0.5) * st
                                    while z <= z2 do
                                        local pos, neg = false, false
                                        for k = 1, 4 do
                                            local c0, c1 = Q[k], Q[k % 4 + 1]
                                            local cr = (c1[1] - c0[1]) * (z - c0[2]) - (c1[2] - c0[2]) * (x - c0[1])
                                            if cr > 1e-9 then
                                                pos = true
                                            elseif cr < -1e-9 then
                                                neg = true
                                            end
                                        end
                                        if not (pos and neg) then
                                            cov[key(x, z)] = true
                                        end
                                        z = z + st
                                    end
                                    x = x + st
                                end
                            end
                        end
                    end
                    mark(r1.poses)
                    -- ligne du tour déjà faite avant la passe du bord (jusqu'à startTool), coupe sur la ligne
                    local inc = {}
                    local sFrom = math.min(lastP, tg.k, sStart) - 4
                    for si = 0, math.max(1, math.ceil((sStart - sFrom) / 0.5)) do
                        local sv = math.min(sStart, sFrom + si * 0.5)
                        local c = at(sv - hl, 0)
                        inc[#inc + 1] = { tx = c.x, tz = c.z, th = h0 }
                    end
                    mark(inc)
                    for _, r in ipairs(ok) do
                        mark(r.fwd.poses)
                    end
                    mark(rt.poses)
                    local P0 = at(math.min(lastP, tg.k) - 2, 0)
                    local P2 = { x = p.x + d1.x * (tg.t + alignT), z = p.z + d1.z * (tg.t + alignT) }
                    -- au-delà de P0 (avant) et de P2 (après) : passe du bord et suite de la ligne, comptées ailleurs
                    local function segD(x, z, A, Bq, cut0, cut1)
                        local dx, dz = Bq.x - A.x, Bq.z - A.z
                        local L2 = dx * dx + dz * dz
                        local t = L2 > 1e-9 and ((x - A.x) * dx + (z - A.z) * dz) / L2 or 0
                        if (cut0 and t < 0) or (cut1 and t > 1) then
                            return math.huge
                        end
                        t = math.max(0, math.min(1, t))
                        return math.sqrt((x - A.x - t * dx) ^ 2 + (z - A.z - t * dz) ^ 2)
                    end
                    local band1 = step - hw
                    local R0 = math.max(-tg.k, tg.t + alignT) + 2
                    local holes = 0
                    local x = (math.floor((p.x - R0) / st) + 0.5) * st
                    while x <= p.x + R0 do
                        local z = (math.floor((p.z - R0) / st) + 0.5) * st
                        while z <= p.z + R0 do
                            if math.min(segD(x, z, P0, p, true, false), segD(x, z, p, P2, false, true)) <= band1 and geo.inside(poly, x, z)
                                and not cov[key(x, z)] then
                                holes = holes + 1
                                if O.DEBUG_TURN then
                                    local rx, rz = x - p.x, z - p.z
                                    plog("TROU coin (%.1f, %.1f) : le long %.1f, dedans %.1f, d1 %.1f / %.1f", p.x, p.z,
                                        rx * d0.x + rz * d0.z, rx * n0.x + rz * n0.z, rx * d1.x + rz * d1.z, rx * n1.x + rz * n1.z)
                                end
                            end
                            z = z + st
                        end
                        x = x + st
                    end
                    -- coin dégagé par les bandes : le virage braqué est toujours pris (plus de retour au coin habituel)
                    turned = rt
                end
            end
        end
    end
    bld:point(q.x, q.z, "headland", { ring = o.ring, island = o.island, lower = true })
    if turned ~= nil then
        put(turned, "headland", false, "coin-braque")
        -- fin du virage : coupe sur la ligne suivante, la ligne repart de là (pas du centre de l'arracheur)
        bld:point(turnEnd.x, turnEnd.z, "headland", { ring = o.ring, island = o.island })
    end
    -- [FP-FIN arracheuse-coin-braque]
    local miss = {}
    for _, d in ipairs(done) do
        miss[#miss + 1] = string.format("%.1f", d[2])
    end
    plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : coin dégagé, passe du bord + %d bande(s) de biais, bouts à %s m du coin (coupe au bout voulue à %.1f m), recul jusqu'à %.1f m du coin, puis %s",
        p.x, p.z, #ok, table.concat(miss, " / "), want1 or e1, -lastP,
        turned ~= nil and string.format("virage braqué dans le champ (coupe sur la ligne suivante à %.1f m du coin)", tg.t)
            or ("le coin habituel" .. (whyT ~= nil and (" ; virage braqué impossible : " .. whyT) or "")))
    return #ok, turned ~= nil
end
-- [FP-FIN arracheuse-coin-poche]

-- [FP-DEBUT plan-poche-morceau] calcul étalé sans coroutine (jeu) : la poche d'un coin du 1er tour de l'arracheuse
-- est une unité gardée (FPPlan.memoCall). Sans cela elle était refaite à chaque image quand le tour est rejoué
-- (plan bloqué vers 9 %, jeu ralenti). Unité gardée = ce que la poche a ajouté : points posés (et le dernier point
-- d'avant, qu'elle peut marquer), état du parcours, avertissements, cases de la zone libre dans l'ordre du journal.
function O.rootPocketUnit(bld, p, h0, h1, nextP, o)
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    local job = bld.job
    if rp == nil or job == nil or job.rootEntry ~= true or o == nil or o.ring ~= 1 or o.island ~= nil then
        return O.rootPocket(bld, p, h0, h1, nextP, o)
    end
    if bld.freePending ~= nil then
        O.freeSync(bld)
    end
    local function copy(t)
        local c = {}
        for k, v in pairs(t) do
            c[k] = v
        end
        return c
    end
    local n0 = #bld.wps
    local free = bld.free
    local len0 = free ~= nil and free.journal ~= nil and free.len or nil
    local nw0 = bld.warnings ~= nil and #bld.warnings or 0
    local sig = string.format("poche|%.2f|%.2f|%.4f|%.4f|%d|%s", p.x, p.z, h0, h1, n0, tostring(len0))
    local ok, res = FPPlan.memoCall(sig, false, function()
        local r1, r2 = O.rootPocket(bld, p, h0, h1, nextP, o)
        local out = { r1 = r1, r2 = r2, wps = {}, pass = bld.pass, down = bld.down, pendingReverse = bld.pendingReverse,
            rowStartIndex = bld.rowStartIndex, stats = bld.stats ~= nil and copy(bld.stats) or nil, warns = {}, keys = nil }
        for i = math.max(1, n0), #bld.wps do
            out.wps[#out.wps + 1] = copy(bld.wps[i])
        end
        out.first = math.max(1, n0)
        if bld.warnings ~= nil then
            for i = nw0 + 1, #bld.warnings do
                out.warns[#out.warns + 1] = bld.warnings[i]
            end
        end
        if len0 ~= nil and bld.free == free then
            out.keys = {}
            for q = len0 + 1, free.len do
                out.keys[#out.keys + 1] = free.journal[q]
            end
        end
        return out
    end)
    if not ok then
        error(res, 0)
    end
    if not rp.lastHit then
        return res.r1, res.r2 -- poche calculée à cette image : le parcours est déjà dans son état
    end
    -- poche gardée : son résultat remis sur le parcours
    for i = #bld.wps, res.first, -1 do
        bld.wps[i] = nil
    end
    for k, w in ipairs(res.wps) do
        bld.wps[res.first + k - 1] = copy(w)
    end
    bld.pass, bld.down, bld.pendingReverse, bld.rowStartIndex = res.pass, res.down, res.pendingReverse, res.rowStartIndex
    if res.stats ~= nil then
        bld.stats = copy(res.stats)
    end
    if bld.warnings ~= nil then
        for i = #bld.warnings, nw0 + 1, -1 do
            bld.warnings[i] = nil
        end
        for _, w in ipairs(res.warns) do
            bld.warnings[#bld.warnings + 1] = w
        end
    end
    if res.keys ~= nil and free ~= nil and free.journal ~= nil then
        local J, cells = free.journal, free.cells
        for q = #J, free.len + 1, -1 do
            J[q] = nil
        end
        for _, key in ipairs(res.keys) do
            if not cells[key] then
                cells[key] = true
                J[#J + 1] = key
            end
        end
        free.len = #J
    end
    return res.r1, res.r2
end
-- [FP-FIN plan-poche-morceau]
