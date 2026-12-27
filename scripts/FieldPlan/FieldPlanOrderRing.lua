-- [morceau] Ring : tours de fourrière. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, plog, G = fpp.O, fpp.plog, fpp.G -- [morceau]

function O.ring(bld, path, start, ringIndex, island, down)
    local geo = G()
    start = O.startCornerSnap(bld, path, start, ringIndex, island, down)
    start = O.startAligned(bld, path, start, ringIndex, island)
    local pts = geo.loopFrom(path, start.x, start.z)
    if start.snapped and O.startBackUp(bld, pts) then
        down = true -- coupe déjà baissée au point de recul
    end
    bld.pass = bld.pass + 1
    local n = #pts
    local orient = geo.signedArea(pts) -- [FP plan-coin-rentrant] sens du tour : coin rentrant = virage de l'autre sens
    for i, p in ipairs(pts) do
        local o = { ring = ringIndex, island = island, corner = p.corner }
        if i == 1 and not down then
            o.lower = true
        end
        local corner = p.corner and i > 1 and i < n
        if corner then
            local net = O.netTurn(pts, i, math.max(bld.width or 0, 5))
            if net < math.rad(O.FLAT_CORNER_DEG) then
                corner = false
                o.corner = nil
                plog("coin (%.1f, %.1f) du tour %s : virage net %.0f° sous %d°, pas de manœuvre", p.x, p.z,
                    tostring(ringIndex or island), math.deg(net), O.FLAT_CORNER_DEG)
            end
        end
        local last = bld:last()
        local back = false
        if not corner and i > 1 and last ~= nil and not o.lower then
            -- (18/11) garde-fou : jamais un morceau de fourrière à contresens de son tour (point déjà dépassé)
            local h = geo.heading(pts[i - 1], p)
            local along = (p.x - last.x) * math.cos(h) + (p.z - last.z) * math.sin(h)
            if along < -O.BACKTRACK_TOL then
                back = true
                plog("fourrière %s : point (%.1f, %.1f) à %.1f m en arrière du dernier point posé (contresens), retiré",
                    tostring(ringIndex or island), p.x, p.z, -along)
            end
        end
        if corner then
            bld.cornerRoom = O.cornerRoom(bld, pts, i, n) -- (18/11) place du coin auto, voir FieldPlanAutoCorner.lua
            o.fanAhead = O.sideAhead(pts, i, n) -- (22/11, 1.2.0.8) place du coin en éventail sur le côté suivant
            o.sidePts = { pts = pts, i = i, n = n } -- [FP arracheuse-coin-braque] côté suivant point par point
            -- [FP-DEBUT plan-coin-rentrant] (18/12, champ 56, pointe rentrante ouest) coin rentrant du tour : l'intérieur
            -- du virage est hors du champ ; dit au catalogue (devant le coin, c'est le champ, pas un bord)
            local hA, hB = geo.heading(pts[i - 1], p), geo.heading(p, pts[i + 1])
            bld.cornerConcave = (math.sin(hB - hA) * orient < 0) or nil
            O.corner(bld, p, hA, hB, pts[i + 1], o)
            o.sidePts = nil
            bld.cornerConcave = nil
            -- [FP-FIN plan-coin-rentrant]
            bld.cornerRoom = nil
        elseif i == 1 and last ~= nil and last.liveTurn then
            bld:point(p.x, p.z, "headland", o) -- [FP plan-sans-manoeuvre] départ après un repère : la machine y va seule
        elseif not back then
            bld:lineTo(p.x, p.z, "headland", o, O.HEADLAND_STEP)
        end
    end
end

-- avance de la diagonale qui mène au tour ring (outil baissé)
function O.ringAdvance(bld, ring, advance)
    local adv = advance
    if ring.index == 1 and (bld.reachAhead or 0) > 0 then
        -- vers le tour extérieur : diagonale assez longue pour que le tracteur, devant l'outil, reste dans
        -- le champ (écart latéral au plus demi-largeur - 0,5 m au-delà du tour)
        local margin = math.max(0.5, bld.width / 2 - 0.5)
        local D = bld.reachAhead
        if D > margin then
            adv = math.max(adv, bld.width * math.sqrt((D / margin) ^ 2 - 1))
        end
    end
    return adv
end

-- (22/11, 1.2.1.9, Lexion champ 56, coin de la maison : rangs 10, 11, 12 dans 3 blocs, liaisons par la fourrière
-- avec des cassures à 90°, « elle tourne dans tous les sens en bout de ligne ») passage d'un bloc au suivant quand
-- le rang suivant commence près de la fin du rang fait :
--   - dans son prolongement (même cap, même ligne, devant) : tout droit, outil levé, si le tracteur reste permis ;
--   - sinon, à moins de BLOCK_TURN_K x largeur + 2 x rayon : manœuvre de bout de rang du catalogue (rayon de la
--     machine et de son outil), si elle est valide et sans conflit ;
-- sinon nil : liaison habituelle par la fourrière.
O.BLOCK_STRAIGHT_DEG = 10   -- ° d'écart de cap au plus pour « dans le prolongement »
O.BLOCK_STRAIGHT_SIDE = 1.0 -- m d'écart de côté au plus
O.BLOCK_STRAIGHT_MAX = 40   -- m de trou au plus
O.BLOCK_TURN_K = 3

function O.blockJoin(bld, t)
    local last = bld:last()
    local i0 = bld.rowStartIndex
    if last == nil or last.kind ~= "row" or not last.raise or i0 == nil or bld.wps[i0] == nil then
        return nil
    end
    local a = bld.wps[i0]
    local geo = G()
    if geo.dist(a, last) < 1 or geo.dist(t.a, t.b) < 1 then
        return nil
    end
    local h0 = geo.heading(a, last)
    local h1 = geo.heading(t.a, t.b)
    local gap = geo.dist(last, t.a)
    if gap < 0.3 then
        return nil
    end
    -- [FP plan-dans-le-champ] rang suivant de l'autre côté d'une encoche : liaison dans le champ, pas de saut tout droit
    if bld.job ~= nil and bld.job.vine == nil and bld.job.boundary ~= nil and not geo.segInside(bld.job.boundary, last, t.a) then
        return nil
    end
    local dx, dz = math.cos(h0), math.sin(h0)
    local along = (t.a.x - last.x) * dx + (t.a.z - last.z) * dz
    local side = math.abs(-(t.a.x - last.x) * dz + (t.a.z - last.z) * dx)
    if math.abs(geo.wrap(h1 - h0)) <= math.rad(O.BLOCK_STRAIGHT_DEG) and side <= O.BLOCK_STRAIGHT_SIDE and along > 0
        and along <= O.BLOCK_STRAIGHT_MAX then
        local n = math.max(1, math.ceil(gap))
        local okLine = true
        for k = 0, n do
            local q = k / n
            if not O.tractorAllowed(bld, last.x + q * (t.a.x - last.x), last.z + q * (t.a.z - last.z)) then
                okLine = false
                break
            end
        end
        if okLine then
            plog("passage de bloc (%.1f, %.1f) : rang suivant dans le prolongement (%.0f m) : tout droit, outil levé", last.x, last.z, gap)
            bld:lineTo(t.a.x, t.a.z, "link", nil)
            return { start = t.a, early = false }
        end
    end
    local w, R = bld.width or 0, bld.radius or 0
    if gap > O.BLOCK_TURN_K * w + 2 * R then
        return nil
    end
    -- [FP-DEBUT plan-lignes-seules] aucun demi-tour essayé dans le plan : repère seul, calculé sur place
    if not O.PLAN_TURNS and (bld.job == nil or bld.job.vine == nil) then
        plog("passage de bloc (%.1f, %.1f) : rang suivant à %.0f m : repère de bout de rang, demi-tour calculé sur place", last.x, last.z, gap)
        local start0, early0 = O.maneuver(bld, last, h0, t.a, h1, t.b)
        return { start = start0, early = early0 }
    end
    -- [FP-FIN plan-lignes-seules]
    local cand = O.callCatalog(bld, last, h0, t.a, h1, false)
    if cand == nil or cand.valid == false or cand.rowConflict ~= nil then
        plog("passage de bloc (%.1f, %.1f) : pas de manœuvre valide vers le rang suivant (%.0f m) : liaison par la fourrière", last.x, last.z, gap)
        return nil
    end
    plog("passage de bloc (%.1f, %.1f) : rang suivant à %.0f m : manœuvre de bout de rang %s", last.x, last.z, gap, tostring(cand.kind))
    local start, early = O.maneuver(bld, last, h0, t.a, h1, t.b)
    return { start = start, early = early }
end

-- (01/12, broyeur traîné champ 76 : tour 1 fini juste avant un coin, la diagonale vers le tour 2 partait à 90° :
-- braquage à fond, outil à 4,4 m de sa ligne) passage au tour suivant : la diagonale ne doit pas tourner de plus de
-- RING_LINK_DEG° ni à son départ ni à son arrivée. Sinon le tour fini est prolongé sur son propre tracé (déjà
-- travaillé : double passage, rien de laissé), par pas de RING_LINK_STEP m et au plus RING_LINK_MAX m, jusqu'à ce
-- que la diagonale passe (après le coin). Un coin à manœuvre sur le prolongement : pas de prolongement.
-- Renvoie le point de départ du tour suivant, la liste des points du prolongement (ou nil) et true si la diagonale
-- tourne trop (passage à faire par la machine : repère de manœuvre, voir O.ringSeries).
O.RING_LINK_DEG = 35
O.RING_LINK_STEP = 2
O.RING_LINK_MAX = 80
function O.ringLink(bld, prev, ring, cur, adv)
    local geo = G()
    local start = geo.ahead(ring.path, cur.x, cur.z, adv)
    if prev == nil or type(prev.path) ~= "table" or #prev.path < 3 then
        return start, nil
    end
    local limit = math.rad(O.RING_LINK_DEG)
    local function turns(e, st)
        if geo.dist(e, st) < 0.5 then
            return 0, 0
        end
        local e2 = geo.ahead(prev.path, e.x, e.z, 1)
        local s2 = geo.ahead(ring.path, st.x, st.z, 1)
        local hl = geo.heading(e, st)
        return math.abs(geo.wrap(hl - geo.heading(e, e2))), math.abs(geo.wrap(geo.heading(st, s2) - hl))
    end
    local a1, a2 = turns(cur, start)
    if a1 <= limit and a2 <= limit then
        return start, nil
    end
    -- tour suivant avec un coin à manœuvre : son départ fixe l'ordre de ses coins, on n'y touche pas
    for _, p in ipairs(ring.path) do
        if p.corner then
            plog("passage au tour %s : diagonale à %.0f° / %.0f°, tour %s avec coin à manœuvre : laissée telle quelle",
                tostring(ring.index), math.deg(a1), math.deg(a2), tostring(ring.index))
            return start, nil, true
        end
    end
    local cum = geo.cumul(prev.path)
    local maxExt = math.min(O.RING_LINK_MAX, cum[#prev.path + 1] / 2)
    local s = O.RING_LINK_STEP
    while s <= maxExt + 1e-6 do
        local e = geo.ahead(prev.path, cur.x, cur.z, s)
        local st = geo.ahead(ring.path, e.x, e.z, adv)
        local b1, b2 = turns(e, st)
        if b1 <= limit and b2 <= limit then
            -- points du tour fini entre cur et e
            local pts = geo.loopFrom(prev.path, cur.x, cur.z)
            local ext, done = {}, 0
            for k = 2, #pts do
                local l = geo.dist(pts[k - 1], pts[k])
                if done + l >= s - 0.05 then
                    break
                end
                if pts[k].corner then
                    plog("passage au tour %s : diagonale à %.0f° / %.0f°, coin à manœuvre sur le prolongement : laissée telle quelle",
                        tostring(ring.index), math.deg(a1), math.deg(a2))
                    return start, nil, true
                end
                done = done + l
                ext[#ext + 1] = pts[k]
            end
            ext[#ext + 1] = e
            plog("passage au tour %s : diagonale à %.0f° / %.0f° (plus de %d°) : tour %s prolongé de %.0f m sur son tracé, diagonale à %.0f° / %.0f°",
                tostring(ring.index), math.deg(a1), math.deg(a2), O.RING_LINK_DEG, tostring(prev.index), s, math.deg(b1), math.deg(b2))
            return st, ext
        end
        s = s + O.RING_LINK_STEP
    end
    plog("passage au tour %s : diagonale à %.0f° / %.0f°, aucun prolongement de moins de %.0f m ne la redresse : laissée telle quelle",
        tostring(ring.index), math.deg(a1), math.deg(a2), maxExt)
    return start, nil, true
end

-- suite de tours enchaînés outil baissé (diagonale vers le tour suivant, un peu en avant), levée à la fin
O.PASS_BACK_MAX = 60 -- m : recul au plus du départ du tour suivant pour rester dans le champ
function O.ringSeries(bld, rings, from, advance, down)
    local cur = from
    for i, ring in ipairs(rings) do
        local function oneRing()
            -- départ du tour et prolongement du tour d'avant : dans le morceau gardé (trace écrite une seule fois)
            local start, ext, sharp = cur, nil, false
            if i > 1 then
                start, ext, sharp = O.ringLink(bld, rings[i - 1], ring, cur, O.ringAdvance(bld, ring, advance))
            end
            -- [FP-DEBUT plan-sans-manoeuvre] passage trop fermé pour une diagonale outil baissé : outil levé, repère de
            -- manœuvre, la machine rejoint seule le tour suivant
            local passMark = sharp == true and not O.PLAN_CORNERS and bld.job.vine == nil and #bld.wps > 1
            if passMark then
                local b = bld:last()
                local a = bld.wps[#bld.wps - 1]
                b.raise = true
                O.turnMark(bld, G().heading(a, b), "tour suivant")
                plog("passage au tour %s : repère de manœuvre, calculée sur place", tostring(ring.index))
                -- [FP-DEBUT plan-dans-le-champ] tour suivant repris là où la droite depuis le repère reste dans le champ
                local field, back = bld.job.boundary, 0
                local to = start
                while field ~= nil and to ~= nil and not G().segInside(field, b, to) and back < O.PASS_BACK_MAX do
                    back = back + 1
                    to = G().ahead(ring.path, start.x, start.z, -back)
                end
                if to ~= nil and back < O.PASS_BACK_MAX then
                    start = to
                end
                -- [FP-FIN plan-dans-le-champ]
            end
            -- [FP-FIN plan-sans-manoeuvre]
            if ext ~= nil then
                for _, p in ipairs(ext) do
                    bld:lineTo(p.x, p.z, "headland", { ring = rings[i - 1].index }, O.HEADLAND_STEP)
                end
            end
            bld.ringBounds = ring.bounds
            O.ring(bld, ring.path, start, ring.index, nil, (down or i > 1) and not passMark)
            bld.ringBounds = nil
            local l = bld:last()
            if l ~= nil and i == #rings then
                l.raise = true
            end
            return l ~= nil and { x = l.x, z = l.z } or nil
        end
        -- (calcul étalé sans coroutine) un tour = un morceau gardé (O.region)
        local at = O.region(bld, string.format("ring|%d|%s", i, tostring(ring.index)), oneRing)
        cur = at ~= nil and { x = at.x, z = at.z } or nil
    end
end
