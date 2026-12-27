-- [morceau] CornerFan : coins en éventail et coins carrés. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, plog, G, warnManeuver, emit, account = fpp.O, fpp.plog, fpp.G, fpp.warnManeuver, fpp.emit, fpp.account -- [morceau]
local dubinsTurn = fpp.dubinsTurn -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- (21/11, 1.2.0.0, Lexion champ 56) COIN EN ÉVENTAIL de la récolte, 1er tour de fourrière seulement
-- (« c'est pour la première fourrière uniquement »), machine qui peut reculer, coin de 60 à 120° :
--   1. elle arrive coupe baissée tout droit jusqu'au bord, lève, recule sur sa trace ;
--   2. (28/11, champ 77, 1.3.9.2) POCHE : recul sur la trace de la passe du bord jusqu'au point P ; pour chaque
--      passe intérieure j (de la plus intérieure à la 1re), en avant coupe baissée, décalage de j largeurs vers
--      l'intérieur puis tout droit jusqu'au bord, parallèle à la passe du bord ; levée, RECUL jusqu'à P ;
--   3. en avant coupe baissée sur la trace de la passe du bord, virage dans le coin, elle enchaîne sur le tour.
-- Tout point (outil, bords de la coupe) hors du champ, obstacle fixe touché (FPManeuverCheck.obstacle) ou côté
-- suivant trop court : false, le coin habituel (O.corner) est fait.
-- ------------------------------------------------------------------------------------------------------------
O.CORNER_FAN_LENGTH = 20   -- m de passe droite sur le côté suivant
O.CORNER_FAN_MIN_LENGTH = 10 -- (1.2.0.1) m de passe au moins (côté suivant court)
O.CORNER_FAN_SHORT_LENGTH = 2 -- (26/11) m de passe au moins quand le côté suivant est court ou que son bord rentre (28/11, champ 77 en Strict : 5 -> 2, dernier coin du 1er tour près de l'entrée, côté suivant de 10 m)
O.CORNER_FAN_STEP = 1.0    -- m entre deux points
O.CORNER_FAN_MIN_DEG = 60
O.CORNER_FAN_MAX_DEG = 120
O.CORNER_FAN_EDGE = 0.5    -- m de débord toléré de la coupe sur le bord (comme FPManeuverCheck.EDGE_TOL)
O.CORNER_FAN_LOWER_BACK = 5 -- m avant la fin du déjà récolté : baisse de la coupe (jaune)
O.CORNER_FAN_SHIFT_STEP = 0.5 -- (1.2.0.8) m : écart des passes vers l'intérieur essayé à la fois (poteau, arbre au bord)
O.CORNER_FAN_SHIFT_MAX = 5.0  -- (1.2.0.8) m d'écart au plus sur chaque côté (comme FieldPlanTreeShift.SHIFT_MAX)

function O.cornerFan(bld, p, h0, h1, nextP, o)
    local geo = G()
    local job, v = bld.job, bld.vehicle
    if not job.harvest or job.chopper or job.noFan or job.noCornerFan or o == nil or o.ring ~= 1 or o.island ~= nil or v == nil or v.canReverse == false then
        return false
    end
    local w, R = bld.width or 0, math.max(bld.radius or 0, 3)
    if w < 1 or job.boundary == nil then
        return false
    end
    local turn = geo.wrap(h1 - h0)
    local phi = math.abs(turn)
    if phi < math.rad(O.CORNER_FAN_MIN_DEG) or phi > math.rad(O.CORNER_FAN_MAX_DEG) then
        return false
    end
    local sg = turn > 0 and 1 or -1
    local d0 = { x = math.cos(h0), z = math.sin(h0) }
    local d1 = { x = math.cos(h1), z = math.sin(h1) }
    local sinPhi = math.sin(phi)
    local m = math.max(1, #(v.rings or {}))
    local t = R * math.tan(phi / 2)
    -- place sur le côté suivant : arc + passe + 2 m avant le point suivant (coin suivant, ou fin du tour) ; passe
    -- raccourcie jusqu'à CORNER_FAN_MIN_LENGTH s'il le faut (1.2.0.1 : le dernier coin du tour, près de sa fin)
    if nextP == nil then
        return false
    end
    local room = o.fanAhead or geo.dist(p, nextP) -- (1.2.0.8) longueur du côté (O.sideAhead), pas le point suivant
    local Lp = math.min(O.CORNER_FAN_LENGTH, room - t - 2)
    if Lp < O.CORNER_FAN_SHORT_LENGTH then
        plog("coin (%.1f, %.1f) : coin en éventail impossible, côté suivant trop court (%.1f m) : coin habituel", p.x, p.z, room)
        return false
    end
    local poly = job.boundary
    local hw = math.max(0.1, w / 2 - O.CORNER_FAN_EDGE)
    local check = FPManeuverCheck
    local octx = { obstacleAt = job.obstacleAt, obstacleCache = job.obstacleCache }
    local fieldIdx = (check ~= nil and job.obstacleAt ~= nil) and check.index(poly) or nil
    local why = nil
    -- outil au point (x, z), cap h : centre et deux bouts de la coupe dans le champ, pas d'obstacle
    local function ok(x, z, h)
        local lx, lz = -math.sin(h) * hw, math.cos(h) * hw
        for _, q in ipairs({ { x, z }, { x + lx, z + lz }, { x - lx, z - lz }, { x + lx / 2, z + lz / 2 }, { x - lx / 2, z - lz / 2 } }) do
            if not geo.inside(poly, q[1], q[2]) then
                why = string.format("hors du champ en (%.1f, %.1f)", q[1], q[2])
                return false
            end
            if fieldIdx ~= nil then
                local what = check.obstacle(octx, fieldIdx, q[1], q[2])
                if what ~= nil then
                    why = "obstacle (" .. what .. ")"
                    return false
                end
            end
        end
        return true
    end
    -- (1.2.0.8) tout le coin bâti depuis le point q (le coin p, ou p écarté vers l'intérieur d'un poteau, d'un arbre)
    local e = math.max(0, (w / 2) / sinPhi - O.CORNER_FAN_EDGE)
    local n0 = { x = -sg * d0.z, z = sg * d0.x } -- vers l'intérieur, côté qui arrive
    local n1 = { x = -sg * d1.z, z = sg * d1.x } -- vers l'intérieur, côté suivant
    local det = n0.x * n1.z - n0.z * n1.x
    local function build(q, s0, s1)
        -- 1. tout droit jusqu'au bord (coupe au ras du côté suivant) ; côté suivant écarté de s1 : on va jusqu'au bord
        -- d'origine si l'on peut, sinon jusqu'au bord écarté
        local c1 = nil
        local tries = s1 > 0 and { e + s1 / sinPhi, e } or { e }
        -- (26/11, champ 80) coin de biais : au ras du côté suivant un bout de la coupe sortirait du champ et le coin
        -- était refusé ; l'avance s'arrête alors dès que ce bout touche le bord (puis de 0,5 m en 0,5 m plus tôt)
        local eIn = math.min(e, (w / 2 - hw * math.abs(math.cos(phi))) / sinPhi - O.CORNER_FAN_EDGE)
        while eIn > 0 do
            tries[#tries + 1] = eIn
            eIn = eIn - 0.5
        end
        tries[#tries + 1] = 0
        for _, ee in ipairs(tries) do
            local c = { x = q.x + d0.x * ee, z = q.z + d0.z * ee }
            if ok(c.x, c.z, h0) then
                c1 = c
                break
            end
        end
        if c1 == nil then
            return nil, "bord " .. tostring(why)
        end
        -- passe du bord (dernière) : arc au rayon de braquage du côté qui arrive vers le côté suivant, sur la ligne du
        -- tour, puis tout droit Lp m ; le côté suivant y est pris coupe baissée, le tour continue
        local passes, starts = {}, {}
        do
            local A = { x = q.x - d0.x * t, z = q.z - d0.z * t }
            local C = { x = A.x - sg * d0.z * R, z = A.z + sg * d0.x * R }
            local a0 = math.atan2(A.z - C.z, A.x - C.x)
            local pts = { { x = A.x, z = A.z, h = h0 } }
            local nArc = math.max(2, math.ceil(phi * R / O.CORNER_FAN_STEP))
            for k = 1, nArc do
                local th = phi * k / nArc
                local an = a0 + sg * th
                pts[#pts + 1] = { x = C.x + R * math.cos(an), z = C.z + R * math.sin(an), h = h0 + sg * th }
            end
            local B = pts[#pts]
            local nL = math.ceil(Lp / O.CORNER_FAN_STEP)
            for k = 1, nL do
                pts[#pts + 1] = { x = B.x + d1.x * Lp * k / nL, z = B.z + d1.z * Lp * k / nL, h = h1 }
            end
            for i, r in ipairs(pts) do
                if not ok(r.x, r.z, r.h) then
                    local straight = (i - 1 - (nArc + 1)) * Lp / nL
                    if straight < O.CORNER_FAN_SHORT_LENGTH then
                        return nil, "passe du bord " .. tostring(why)
                    end
                    for k = #pts, i, -1 do
                        pts[k] = nil
                    end
                    break
                end
            end
            passes[1] = pts
            starts[1] = A
        end
        -- (28/11, champ 77, « poche » du mod de référence) poches : passe j (1 .. tours - 1)
        -- décalée de j largeurs vers l'intérieur sur le côté qui arrive, tout droit jusqu'au bord, coupe baissée ;
        -- elle dégage la place du virage de la passe du bord. Départ et retour sur la trace de la passe 1 (point P).
        local lk = t + w                -- longueur droite de la poche avant le coin
        local pockets, P = {}, nil
        local aMax = (m - 1) * w
        local Ls = nil
        if m > 1 then
            -- recul le plus court qui reste dans le champ : glissement doux d'abord, plus court si le champ manque
            for _, l in ipairs({ math.max(2 * R, 1.5 * aMax), 2 * R, math.max(R, aMax) }) do
                local Q = { x = q.x - d0.x * (lk + l), z = q.z - d0.z * (lk + l) }
                if ok(Q.x, Q.z, h0) then
                    P, Ls = Q, l
                    break
                end
            end
            if P == nil then
                return nil, "recul " .. tostring(why)
            end
        end
        for j = m - 1, 1, -1 do
            local a = j * w
            local S = { x = q.x + n0.x * a - d0.x * lk, z = q.z + n0.z * a - d0.z * lk }
            -- bout de la poche : au ras du bord du côté suivant (le plus loin possible dans le champ)
            local Ej = nil
            local ee = e + a * math.abs(math.cos(phi)) / sinPhi + 2
            while ee > -lk + 2 do
                local c = { x = q.x + n0.x * a + d0.x * ee, z = q.z + n0.z * a + d0.z * ee }
                if ok(c.x, c.z, h0) then
                    Ej = c
                    break
                end
                ee = ee - 0.5
            end
            if Ej == nil then
                return nil, string.format("poche %d %s", j, tostring(why))
            end
            local pts = {}
            -- glissement en S de P vers S (décalage a), puis tout droit jusqu'à Ej
            local nS = math.max(4, math.ceil(Ls / O.CORNER_FAN_STEP))
            for k = 1, nS do
                local u = k / nS
                local f = u * u * (3 - 2 * u)
                local x = P.x + d0.x * Ls * u + n0.x * a * f
                local z = P.z + d0.z * Ls * u + n0.z * a * f
                pts[#pts + 1] = { x = x, z = z, h = h0 }
            end
            local dS = (Ej.x - S.x) * d0.x + (Ej.z - S.z) * d0.z
            local nT = math.max(1, math.ceil(dS / O.CORNER_FAN_STEP))
            for k = 1, nT do
                pts[#pts + 1] = { x = S.x + (Ej.x - S.x) * k / nT, z = S.z + (Ej.z - S.z) * k / nT, h = h0 }
            end
            for _, r in ipairs(pts) do
                if not ok(r.x, r.z, r.h) then
                    return nil, string.format("poche %d %s", j, tostring(why))
                end
            end
            pockets[#pockets + 1] = pts
        end
        return { c1 = c1, passes = passes, starts = starts, lastA = P or starts[1], P = P, pockets = pockets }
    end
    -- (1.2.0.8, Lexion champ 56, poteau à 9 m du coin) coin bâti sur p ; s'il touche un obstacle, côté qui arrive
    -- écarté de s0 et côté suivant de s1 vers l'intérieur (pas de CORNER_FAN_SHIFT_STEP, écart total le plus petit
    -- d'abord) : la culture au pied de l'obstacle reste debout, comme au 1er tour (FieldPlanTreeShift)
    local built, firstWhy, s0, s1 = nil, nil, 0, 0
    local nS = math.floor(O.CORNER_FAN_SHIFT_MAX / O.CORNER_FAN_SHIFT_STEP + 0.5)
    for total = 0, 2 * nS do
        for k0 = math.max(0, total - nS), math.min(total, nS) do
            local a0, a1 = k0 * O.CORNER_FAN_SHIFT_STEP, (total - k0) * O.CORNER_FAN_SHIFT_STEP
            -- q : (q - p).n0 = a0, (q - p).n1 = a1
            local u = (a0 * n1.z - a1 * n0.z) / det
            local vv = (n0.x * a1 - n1.x * a0) / det
            local res, why2 = build({ x = p.x + u, z = p.z + vv }, a0, a1)
            if res ~= nil then
                built, s0, s1 = res, a0, a1
                break
            end
            firstWhy = firstWhy or why2
            if total == 0 and why2 ~= nil and not why2:find("obstacle", 1, true) then
                break -- pas d'obstacle en cause (hors du champ) : écarter n'y change rien
            end
        end
        if built ~= nil or (total == 0 and firstWhy ~= nil and not firstWhy:find("obstacle", 1, true)) then
            break
        end
    end
    if built == nil then
        plog("coin (%.1f, %.1f) : coin en éventail impossible, %s : coin habituel", p.x, p.z, tostring(firstWhy))
        return false
    end
    if s0 > 0 or s1 > 0 then
        plog("coin (%.1f, %.1f) : coin en éventail écarté d'un obstacle (%s), %.1f m côté qui arrive, %.1f m côté suivant",
            p.x, p.z, tostring(firstWhy), s0, s1)
    end
    local c1, passes, starts, lastA, P, pockets = built.c1, built.passes, built.starts, built.lastA, built.P, built.pockets
    -- trace
    local ring = { ring = o.ring, island = o.island, corner = true }
    local tag = { ring = o.ring, maneuver = "coin-eventail" }
    bld:lineTo(c1.x, c1.z, "headland", ring)
    bld:last().raise = true
    local function rev(x, z)
        local wp = bld:point(x, z, "turn", { reverse = true, maneuver = "coin-eventail" })
        wp.reverse = true
        return wp
    end
    local function revLine(from, to)
        local d = geo.dist(from, to)
        local n = math.max(1, math.ceil(d / O.STEP))
        for k = 1, n do
            rev(from.x + (to.x - from.x) * k / n, from.z + (to.z - from.z) * k / n)
        end
    end
    -- (28/11, croquis 77) 1. tout droit au bord (fait) ; 2. recul ; 3. poche décalée vers l'intérieur jusqu'au bord ;
    -- 4. recul sur la trace de la passe 1 ; 5. en avant sur cette trace, virage dans le coin, le tour continue
    local A0 = starts[1]
    if P ~= nil and #pockets > 0 then
        revLine(c1, P)
        for _, pts in ipairs(pockets) do
            bld.pass = bld.pass + 1
            bld.pendingReverse = false
            for k = 1, #pts do
                local wp = bld:point(pts[k].x, pts[k].z, "headland", tag)
                wp.reverse = false
                if k == 1 then
                    wp.lower = true
                end
            end
            bld:last().raise = true
            for k = #pts - 1, 1, -1 do
                rev(pts[k].x, pts[k].z)
            end
            rev(P.x, P.z)
        end
        bld.pendingReverse = false
        local d = geo.dist(P, A0)
        local n = math.max(1, math.ceil(d / O.STEP))
        for k = 1, n do
            local wp = bld:point(P.x + (A0.x - P.x) * k / n, P.z + (A0.z - P.z) * k / n, "headland", ring)
            wp.reverse = false
            if k == 1 then
                wp.lower = true
            end
        end
    else
        revLine(c1, A0)
    end
    -- passe du bord : arc puis tout droit sur le côté suivant, coupe baissée, le tour continue
    bld.pass = bld.pass + 1
    bld.pendingReverse = false
    local first = passes[1]
    for k = 2, #first do
        local q = first[k]
        local wp = bld:point(q.x, q.z, "headland", ring)
        wp.reverse = false
        if k == 2 and (P == nil or #pockets == 0) then
            wp.lower = true
        end
    end
    o.corner = true
    local st = bld.stats
    st.count = st.count + 1
    st.reverse = st.reverse + 1
    plog("coin (%.1f, %.1f) du 1er tour : coin en éventail (poche), %d poche(s), passe du bord de %.0f m, rayon %.1f m, recul jusqu'à %.1f m du coin",
        p.x, p.z, #pockets, Lp, R, geo.dist(p, lastA))
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11, Lexion champ 80, réglage « coins droit ») COIN DROIT de la récolte, 1er tour, machine qui peut reculer,
-- coin de 60 à 120° :
--   1. passe 1 : elle arrive coupe baissée tout droit jusqu'au bord, lève, recule sur sa trace ;
--   2. passe 2 (et une de plus par tour de fourrière au-delà de 2) : coupe baissée, glissement en S d'une largeur
--      vers l'intérieur puis tout droit, à côté de la passe 1, elle aussi jusqu'au bord ; levée ; recul sur sa trace ;
--   3. en avant, coupe levée, sur la trace de la passe 1, virage au rayon de braquage dans le carré dégagé jusqu'à la
--      ligne du côté suivant ; coupe baissée, le tour continue.
-- Un point (coupe, bouts de la coupe) hors du champ ou sur un obstacle fixe, côté suivant trop court : false (le
-- coin en éventail est essayé, puis le coin habituel).
-- ------------------------------------------------------------------------------------------------------------
O.CORNER_SQUARE_STEP = 1.0   -- m entre deux points
O.CORNER_SQUARE_BACK = 2     -- m de recul en plus du glissement en S
function O.cornerSquare(bld, p, h0, h1, nextP, o)
    local geo = G()
    local job, v = bld.job, bld.vehicle
    if not job.harvest or job.chopper or job.noFan or job.noCornerFan or job.cornerStyle ~= "droit" or o == nil or o.ring ~= 1 or o.island ~= nil or v == nil
        or v.canReverse == false then
        return false
    end
    local w, R = bld.width or 0, math.max(bld.radius or 0, 3)
    if w < 1 or job.boundary == nil or nextP == nil then
        return false
    end
    local turn = geo.wrap(h1 - h0)
    local phi = math.abs(turn)
    if phi < math.rad(O.CORNER_FAN_MIN_DEG) or phi > math.rad(O.CORNER_FAN_MAX_DEG) then
        return false
    end
    local sg = turn > 0 and 1 or -1
    local d0 = { x = math.cos(h0), z = math.sin(h0) }
    local d1 = { x = math.cos(h1), z = math.sin(h1) }
    local n0 = { x = -sg * d0.z, z = sg * d0.x } -- vers l'intérieur du champ, d'équerre au côté qui arrive
    local sinPhi = math.sin(phi)
    local t = R * math.tan(phi / 2)
    local room = o.fanAhead or geo.dist(p, nextP)
    if room < t + 2 then
        plog("coin (%.1f, %.1f) : coin droit impossible, côté suivant trop court (%.1f m)", p.x, p.z, room)
        return false
    end
    local poly = job.boundary
    local hw = math.max(0.1, w / 2 - O.CORNER_FAN_EDGE)
    local check = FPManeuverCheck
    local octx = { obstacleAt = job.obstacleAt, obstacleCache = job.obstacleCache }
    local fieldIdx = (check ~= nil and job.obstacleAt ~= nil) and check.index(poly) or nil
    local why = nil
    local function ok(x, z, h)
        local lx, lz = -math.sin(h) * hw, math.cos(h) * hw
        for _, q in ipairs({ { x, z }, { x + lx, z + lz }, { x - lx, z - lz }, { x + lx / 2, z + lz / 2 }, { x - lx / 2, z - lz / 2 } }) do
            if not geo.inside(poly, q[1], q[2]) then
                why = string.format("hors du champ en (%.1f, %.1f)", q[1], q[2])
                return false
            end
            if fieldIdx ~= nil then
                local what = check.obstacle(octx, fieldIdx, q[1], q[2])
                if what ~= nil then
                    why = "obstacle (" .. what .. ")"
                    return false
                end
            end
        end
        return true
    end
    local function fail(what)
        plog("coin (%.1f, %.1f) : coin droit impossible, %s %s", p.x, p.z, what, tostring(why))
        return false
    end
    -- avance au plus loin vers le bord depuis le point q, cap h0 : dernière position où toute la coupe est dans le champ
    local eMax = (w / 2) / sinPhi + w * math.abs(math.cos(phi)) / sinPhi + 2
    local function reach(q)
        local best = nil
        local u = 0
        while u <= eMax do
            if ok(q.x + d0.x * u, q.z + d0.z * u, h0) then
                best = u
            elseif best ~= nil then
                break
            end
            u = u + 0.5
        end
        return best
    end
    -- passe 1 : tout droit jusqu'au bord
    local e1 = reach(p)
    if e1 == nil then
        return fail("passe 1")
    end
    local c1 = { x = p.x + d0.x * e1, z = p.z + d0.z * e1 }
    -- passes à côté : décalées de j largeurs vers l'intérieur, glissement en S depuis le point de recul
    local nSide = math.max(1, #(v.rings or {}) - 1)
    local sides = {}
    local back = 0
    for j = 1, nSide do
        local c = j * w
        local T = math.max(O.FAN_T_MIN, O.FAN_T_K * math.sqrt(6 * c * math.max(R, 4)))
        back = math.max(back, T + O.CORNER_SQUARE_BACK)
    end
    local S = { x = p.x - d0.x * back, z = p.z - d0.z * back }
    if not ok(S.x, S.z, h0) then
        return fail("recul")
    end
    for j = 1, nSide do
        local c = j * w
        local T = math.max(O.FAN_T_MIN, O.FAN_T_K * math.sqrt(6 * c * math.max(R, 4)))
        local q = { x = p.x + n0.x * c, z = p.z + n0.z * c }
        local e2 = reach(q)
        if e2 == nil then
            return fail(string.format("passe %d", j + 1))
        end
        local L = back + e2
        local n = math.max(2, math.ceil(L / O.CORNER_SQUARE_STEP))
        local pts = {}
        for k = 0, n do
            local u = L * k / n
            local tt = math.max(0, math.min(1, u / T))
            local s = c * tt * tt * (3 - 2 * tt)
            pts[#pts + 1] = { x = S.x + d0.x * u + n0.x * s, z = S.z + d0.z * u + n0.z * s }
        end
        for k = 2, #pts do
            local h = geo.heading(pts[k - 1], pts[k])
            if not ok(pts[k].x, pts[k].z, h) then
                return fail(string.format("passe %d", j + 1))
            end
        end
        sides[#sides + 1] = pts
    end
    -- sortie : trace de la passe 1 jusqu'à A, arc jusqu'à la ligne du côté suivant
    local A = { x = p.x - d0.x * t, z = p.z - d0.z * t }
    local C = { x = A.x + n0.x * R, z = A.z + n0.z * R }
    local a0 = math.atan2(A.z - C.z, A.x - C.x)
    local arc = {}
    local nArc = math.max(2, math.ceil(phi * R / O.CORNER_SQUARE_STEP))
    for k = 1, nArc do
        local th = phi * k / nArc
        local a = a0 + sg * th
        arc[#arc + 1] = { x = C.x + R * math.cos(a), z = C.z + R * math.sin(a), h = h0 + sg * th }
        if not ok(arc[#arc].x, arc[#arc].z, arc[#arc].h) then
            return fail("sortie")
        end
    end
    -- trace
    local ring = { ring = o.ring, island = o.island, corner = true }
    local name = "coin-droit"
    bld:lineTo(c1.x, c1.z, "headland", ring)
    bld:last().raise = true
    local function rev(x, z)
        local wp = bld:point(x, z, "turn", { reverse = true, maneuver = name })
        wp.reverse = true
    end
    local d = geo.dist(c1, S)
    local n = math.max(1, math.ceil(d / O.STEP))
    for k = 1, n do
        rev(c1.x + (S.x - c1.x) * k / n, c1.z + (S.z - c1.z) * k / n)
    end
    for _, pts in ipairs(sides) do
        bld.pass = bld.pass + 1
        bld.pendingReverse = false
        for k = 2, #pts do
            local wp = bld:point(pts[k].x, pts[k].z, "headland", { ring = o.ring, maneuver = name })
            wp.reverse = false
            if k == 2 then
                wp.lower = true -- baisse en marche avant, au premier point après le rebroussement
            end
        end
        bld:last().raise = true
        for k = #pts - 1, 1, -1 do
            rev(pts[k].x, pts[k].z)
        end
    end
    bld.pendingReverse = false
    d = geo.dist(S, A)
    n = math.max(1, math.ceil(d / O.STEP))
    for k = 1, n do
        local wp = bld:point(S.x + (A.x - S.x) * k / n, S.z + (A.z - S.z) * k / n, "turn", { maneuver = name })
        wp.reverse = false
    end
    for k = 1, #arc - 1 do
        local wp = bld:point(arc[k].x, arc[k].z, "turn", { maneuver = name })
        wp.reverse = false
    end
    local last = bld:point(arc[#arc].x, arc[#arc].z, "headland", ring)
    last.reverse = false
    last.lower = true
    o.corner = true
    local st = bld.stats
    st.count = st.count + 1
    st.reverse = st.reverse + 1
    plog("coin (%.1f, %.1f) du 1er tour : coin droit, passe 1 au bord, %d passe(s) à côté jusqu'au bord, recul de %.0f m, sortie au rayon %.1f m",
        p.x, p.z, #sides, back + e1, R)
    return true
end
O.ROOT_POCKET_RADIUS = 1.3    -- (plus utilisé : ancien glissement en S, remplacé par le départ de biais)
O.ROOT_POCKET_STRAIGHT = 3.0  -- (plus utilisé : ancien glissement en S)

-- [FP-DEBUT arracheuse-coin-braque] (19/12, champ 56) après le dégagement, virage braqué vers la ligne suivante, dans
-- le champ, coupe baissée, à la place du coin habituel (retour dans le coin, reculs). La coupe dirige : ses repères
-- suivent un trajet qu'elle peut tenir en braquant : à fond d'un coup (la coupe, devant, part de biais de atan(a/R')),
-- arc au rayon de la coupe braquée à fond (racine(R'² + a²)), puis la ligne suivante pendant que la machine se
-- redresse. Gardé seulement si la machine reste dans le champ et si le bout de la ligne suivante d'avant le virage est
-- déjà dégagé par les bandes ; sinon le coin habituel.
O.ROOT_TURN_K = 1.25      -- rayon du virage = rayon du plan x K (en jeu 1.7.2.6 : ~7,8 m pour 6,2 au plan)
O.ROOT_TURN_MISS = 2.5    -- m² laissés au plus sur la ligne suivante avant le virage

-- trajet de la coupe pour un virage de phi (repère : x le long du côté d'arrivée, y vers l'intérieur, coin en 0) :
-- départ de biais en K = (k, 0), arc de rayon rho de beta à phi, arrivée E sur le côté suivant à t du coin
function O.rootTurnGeo(phi, a, R)
    if phi <= 0 or a <= 0 or R <= 0 then
        return nil
    end
    local Rp = R * O.ROOT_TURN_K
    local beta = math.min(phi, math.atan(a / Rp))
    local rho = math.sqrt(Rp * Rp + a * a)
    local cx = -rho * math.sin(beta) + rho * math.sin(phi)
    local cy = rho * math.cos(beta) - rho * math.cos(phi)
    local sp = math.sin(phi)
    if math.abs(sp) < 1e-6 then
        return nil
    end
    local k = cy * math.cos(phi) / sp - cx
    local ex, ey = k + cx, cy
    return { beta = beta, rho = rho, k = k, t = ex * math.cos(phi) + ey * sp, Rp = Rp,
        ox = k - rho * math.sin(beta), oy = rho * math.cos(beta) }
end
-- [FP-FIN arracheuse-coin-braque]

function O.corner(bld, p, h0, h1, nextP, o)
    local geo = G()
    -- [FP plan-sans-manoeuvre] coin sans manœuvre calculée dans le plan
    if not O.PLAN_CORNERS and bld.job.vine == nil then
        O.cornerPlain(bld, p, h0, h1, o)
        return
    end
    local _, rootTurned = O.rootPocketUnit(bld, p, h0, h1, nextP, o) -- [FP arracheuse-coin-poche] arracheuse, 1er tour : coin dégagé d'abord
    if rootTurned then
        return -- [FP arracheuse-coin-braque] virage braqué déjà posé, la ligne suivante continue
    end
    -- (21/11, 1.2.0.0) récolte, 1er tour : coin en éventail, sinon le coin habituel
    if O.cornerSquare(bld, p, h0, h1, nextP, o) then
        return -- (26/11) récolte, réglage « coins droit » : coin droit en deux passes jusqu'au bord
    end
    if O.cornerFan(bld, p, h0, h1, nextP, o) then
        return
    end
    local cand, why, present, ctx = O.callCatalog(bld, p, h0, p, h1, true)
    -- attelage déjà hors zone en arrivant au coin (outil traîné : le tracteur dépasse le bord) : en mode auto,
    -- essai du coin arrondi ; sinon (ou s'il ne passe pas) passe raccourcie avant le coin, le manque est compté
    if cand ~= nil and cand.rowConflict ~= nil then
        local style = bld.job.cornerStyle
        local done = false
        if style == "auto" then
            local c2, w2, _, ctx2 = O.callCatalog(bld, p, h0, p, h1, true, "arrondi")
            if c2 ~= nil and c2.rowConflict == nil and c2.valid ~= false then
                cand, why, ctx, done = c2, w2, ctx2, true
            end
        end
        if not done then
            local sLen = O.conflictLength(ctx)
            local back = { x = p.x - sLen * math.cos(h0), z = p.z - sLen * math.sin(h0) }
            local c3, w3, _, ctx3 = O.callCatalog(bld, back, h0, p, h1, true, style == "auto" and "droit" or style)
            if c3 ~= nil then
                cand, why, ctx = c3, w3, ctx3
            end
            bld.stats.shortened = bld.stats.shortened + 1
        end
        if cand.rowConflict ~= nil then
            warnManeuver(bld, string.format("coin de fourrière (%.0f, %.0f) : attelage hors zone même raccourci (%s)", p.x, p.z,
                tostring(cand.rowConflict)))
        end
    end
    -- (17/11) auto : coin vif sans manœuvre valide (coin carré qui sort du champ ou passe sur la culture) : coin
    -- arrondi du catalogue s'il passe, l'outil reste au travail
    if cand ~= nil and cand.valid == false and bld.job.cornerStyle == "auto" then
        local c2, w2, p2, ctx2 = O.callCatalog(bld, p, h0, p, h1, true, "arrondi")
        if c2 ~= nil and c2.valid ~= false and c2.rowConflict == nil then
            cand, why, present, ctx = c2, w2, p2, ctx2
        end
    end
    -- (18/11) manœuvre qui s'éloigne du coin (coin carré invalide de 160 m, Champ 52) : arrondi s'il reste près ;
    -- sinon une manœuvre invalide est remplacée par le demi-tour Dubins local (levée -> baisse), une valide (contrôlée
    -- par le catalogue : champ, bordure permise) est gardée et tracée
    if cand ~= nil and ctx ~= nil then
        local lim = O.CORNER_REACH * ((bld.width or 0) + (bld.radius or 0))
        local far = O.reach(bld, ctx, cand, p)
        if far > lim then
            local kind = cand.kind
            local c2, w2, p2, ctx2 = nil, nil, nil, nil
            if bld.job.cornerStyle == "auto" then
                c2, w2, p2, ctx2 = O.callCatalog(bld, p, h0, p, h1, true, "arrondi")
            end
            local kept = false
            if c2 ~= nil and c2.valid ~= false and c2.rowConflict == nil and O.reach(bld, ctx2, c2, p) <= lim then
                cand, why, present, ctx = c2, w2, p2, ctx2
            elseif cand.valid ~= false then
                kept = true -- manœuvre contrôlée par le catalogue (champ, bordure permise) : gardée, tracée
            else
                cand = nil
            end
            plog("coin (%.1f, %.1f) : manœuvre %s trop loin, s'éloigne à %.0f m du coin (limite %.1f m) : %s", p.x, p.z,
                tostring(kind), far, lim, kept and "gardée (valide)" or (cand ~= nil and tostring(cand.kind) or "demi-tour local"))
        end
    end
    local where = string.format("(%.0f, %.0f)", p.x, p.z)
    local ring = { ring = o.ring, island = o.island }
    local hasReverse = false
    local startTool, endTool
    if cand ~= nil and cand.startTool ~= nil and cand.endTool ~= nil then
        startTool, endTool = cand.startTool, cand.endTool
    else
        local phi = math.abs(geo.wrap(h1 - h0))
        local w = bld.width or 0
        local e = math.min(w, (w / 2) / math.max(math.sin(math.min(phi, math.pi / 2)), 0.5))
        local eB = math.min(e, 0.9 * geo.dist(p, nextP))
        startTool = { x = p.x + e * math.cos(h0), z = p.z + e * math.sin(h0) }
        endTool = { x = p.x + eB * math.cos(h1), z = p.z + eB * math.sin(h1) }
    end
    o.corner = true
    -- passe raccourcie : points déjà posés au-delà du point de levée retirés (même passe seulement)
    local wps = bld.wps
    local cx, cz = math.cos(h0), math.sin(h0)
    while #wps > 1 and wps[#wps].row == bld.pass and not wps[#wps].lower
        and (wps[#wps].x - startTool.x) * cx + (wps[#wps].z - startTool.z) * cz > 0.05 do
        wps[#wps] = nil
    end
    bld:lineTo(startTool.x, startTool.z, "headland", o)
    if cand ~= nil and cand.working then
        -- coin arrondi : l'outil reste au travail sur l'arc
        local extra = { maneuver = cand.kind, ring = o.ring, island = o.island }
        if cand.valid == false then
            extra.invalid = true
        end
        hasReverse = emit(bld, O.candidatePoints(bld, ctx, cand), startTool, endTool, "headland", extra)
        bld:lineTo(endTool.x, endTool.z, "headland", ring)
    else
        bld:last().raise = true
        if cand == nil then
            dubinsTurn(bld, startTool, h0, endTool, h1, present)
        else
            local extra = { maneuver = cand.kind }
            if cand.valid == false then
                extra.invalid = true
            end
            hasReverse = emit(bld, O.candidatePoints(bld, ctx, cand), startTool, endTool, "turn", extra)
        end
        bld:point(endTool.x, endTool.z, "headland", { ring = o.ring, island = o.island, lower = true })
    end
    account(bld, cand, why, present, where, "coin de fourrière", hasReverse)
end
O.FAN_T_MIN = 8        -- m : glissement en S au moins
O.FAN_T_K = 1.15       -- marge sur la longueur du S tenue par le rayon de braquage
