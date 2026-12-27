-- [morceau] Link : liaison entre deux blocs, ordre des blocs. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, plog, G = fpp.O, fpp.plog, fpp.G -- [morceau]
O.OUTSIDE_BAND = 6.0      -- m de bordure praticable hors du champ (quand input.outside le permet)

-- ------------------------------------------------------------------------------------------------------------
-- Outils : blocs
-- ------------------------------------------------------------------------------------------------------------

-- parcours d'un bloc pour une entrée (1..4) : liste de { a, b } en coordonnées monde
function O.traverse(frame, block, entry)
    if frame.pipeSide ~= nil and FPPlanHarvest ~= nil then return FPPlanHarvest.traverse(frame, block, entry) end -- (récolte) goulotte vers le récolté, voir FieldPlanHarvest.lua
    local R = FPPlanRows
    local rows = block.rows
    local n = #rows
    local list = {}
    local fromLast = entry > 2
    local lowFirst = entry % 2 == 1
    for i = 1, n do
        local r = fromLast and rows[n + 1 - i] or rows[i]
        local low = lowFirst
        if i % 2 == 0 then
            low = not low
        end
        local ua, ub = r.u1, r.u2
        if not low then
            ua, ub = r.u2, r.u1
        end
        local ax, az = R.toXZ(frame, ua, r.v)
        local bx, bz = R.toXZ(frame, ub, r.v)
        -- (02/12) vigne, prétailleuse (FieldPlanVines : r.row, r.side, r.alt) : le couloir de l'autre côté du rang si,
        -- dans ce sens, le rang n'est pas du côté de l'outil (droite du véhicule = (-dz, dx) dans le repère x, z du jeu)
        if r.alt ~= nil and r.row ~= nil and r.side ~= nil then
            local px, pz = R.toXZ(frame, ua, r.row)
            local s = -(px - ax) * (bz - az) + (pz - az) * (bx - ax)
            if (s > 0) ~= (r.side == "right") then
                local o = r.alt
                ua, ub = o.u1, o.u2
                if not low then
                    ua, ub = o.u2, o.u1
                end
                ax, az = R.toXZ(frame, ua, o.v)
                bx, bz = R.toXZ(frame, ub, o.v)
            end
        end
        list[i] = { a = { x = ax, z = az }, b = { x = bx, z = bz } }
    end
    return list
end

-- coût d'une liaison : par la fourrière intérieure (bouts droits pour la rejoindre et la quitter) ;
-- ringOnly (fourrières déjà récoltées) : les bouts droits traversent la culture, ils coûtent LEG_WEIGHT fois plus ;
-- sinon : la plus courte entre la ligne droite et le chemin par la fourrière
O.LEG_WEIGHT = 6

function O.linkCoster(ring, ringOnly)
    local geo = G()
    if ring == nil then
        return function(a, b)
            return geo.dist(a, b)
        end
    end
    local n = #ring
    local cum = geo.cumul(ring)
    local total = cum[n + 1]
    local cache = {}
    local function proj(p)
        local c = cache[p]
        if c == nil then
            local i, t, _, d = geo.project(ring, p.x, p.z)
            c = { s = cum[i] + t * (cum[i + 1] - cum[i]), d = d }
            cache[p] = c
        end
        return c
    end
    return function(a, b)
        local pa, pb = proj(a), proj(b)
        local arc = math.abs(pa.s - pb.s)
        arc = math.min(arc, total - arc)
        if ringOnly then
            return arc + O.LEG_WEIGHT * (pa.d + pb.d)
        end
        return math.min(geo.dist(a, b), arc + pa.d + pb.d)
    end
end

-- ordre exact des blocs : renvoie { {block, entry} ... }
-- finishWeight / startWeight (facultatifs, 1 par défaut) : poids des distances fin -> finish et start -> début
function O.orderBlocks(frame, blocks, start, finish, tick, ring, ringOnly, windrowSide, finishWeight, startWeight)
    if FPPlan == nil or FPPlan.rp == nil then
        return O.orderBlocks0(frame, blocks, start, finish, tick, ring, ringOnly, windrowSide, finishWeight, startWeight)
    end
    -- (calcul étalé sans coroutine) ordre des blocs gardé comme une unité (FPPlan.memoCall)
    local ok, order = FPPlan.memoCall(string.format("ordre|%.2f|%.2f|%.2f|%.2f|%s|%s", start.x, start.z, finish.x, finish.z,
        tostring(finishWeight), tostring(startWeight)), false, O.orderBlocks0, frame, blocks, start, finish, tick, ring, ringOnly,
        windrowSide, finishWeight, startWeight)
    if not ok then
        error(order, 0)
    end
    return order
end

function O.orderBlocks0(frame, blocks, start, finish, tick, ring, ringOnly, windrowSide, finishWeight, startWeight)
    local nB = #blocks
    if nB == 0 then
        return {}
    end
    local ent, ext = {}, {}
    for b = 1, nB do
        ent[b], ext[b] = {}, {}
        local any = false
        for e = 1, 4 do
            local t = O.traverse(frame, blocks[b], e)
            -- andaineur latéral : seulement les coins qui posent l'andain du côté des lignes suivantes (FieldPlanGrass.lua)
            -- [FP Vigne-ordre-unique] (05/12) vigne, ordre unique : seulement les entrées qui gardent le sens prévu des passes
            if (windrowSide == nil or FPPlanGrass == nil or FPPlanGrass.entryAllowed(t, windrowSide))
                and (blocks[b].vineEntries == nil or blocks[b].vineEntries[e]) then
                ent[b][e] = t[1].a
                ext[b][e] = t[#t].b
                any = true
            end
        end
        if not any then
            for e = 1, 4 do
                local t = O.traverse(frame, blocks[b], e)
                ent[b][e], ext[b][e] = t[1].a, t[#t].b
            end
        end
    end
    local dist = O.linkCoster(ring, ringOnly)
    if nB > O.EXACT_MAX_BLOCKS then
        local done, order = {}, {}
        local pos = start
        for _ = 1, nB do
            local bb, be, bd = nil, nil, math.huge
            for b = 1, nB do
                if not done[b] then
                    for e = 1, 4 do
                        local d = ent[b][e] ~= nil and dist(pos, ent[b][e]) or math.huge
                        if d < bd then
                            bb, be, bd = b, e, d
                        end
                    end
                end
            end
            done[bb] = true
            order[#order + 1] = { block = blocks[bb], entry = be }
            pos = ext[bb][be]
        end
        return order
    end
    -- programmation dynamique : état = (sous-ensemble, dernier bloc, entrée)
    local function key(mask, b, e)
        return mask * 64 + (b - 1) * 4 + e
    end
    local cost, prev = {}, {}
    for b = 1, nB do
        for e = 1, 4 do
            if ent[b][e] ~= nil then
                local k = key(bit32.lshift(1, b - 1), b, e)
                cost[k] = (startWeight or 1) * dist(start, ent[b][e])
            end
        end
    end
    local full = bit32.lshift(1, nB) - 1
    for mask = 1, full do
        for b = 1, nB do
            if bit32.band(mask, bit32.lshift(1, b - 1)) ~= 0 then
                for e = 1, 4 do
                    local c = cost[key(mask, b, e)]
                    if c ~= nil then
                        local p = ext[b][e]
                        for b2 = 1, nB do
                            local bit = bit32.lshift(1, b2 - 1)
                            if bit32.band(mask, bit) == 0 then
                                local m2 = bit32.bor(mask, bit)
                                for e2 = 1, 4 do
                                    local k2 = key(m2, b2, e2)
                                    local c2 = ent[b2][e2] ~= nil and c + dist(p, ent[b2][e2]) or nil
                                    if c2 ~= nil and (cost[k2] == nil or c2 < cost[k2] - 1e-9) then
                                        cost[k2] = c2
                                        prev[k2] = key(mask, b, e)
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
        if tick then
            tick(nB * 4)
        end
    end
    local bestK, bestC = nil, math.huge
    for b = 1, nB do
        for e = 1, 4 do
            local k = key(full, b, e)
            local c = cost[k]
            if c ~= nil then
                c = c + (finish and (finishWeight or 1) * dist(ext[b][e], finish) or 0)
                if c < bestC - 1e-9 then
                    bestK, bestC = k, c
                end
            end
        end
    end
    local order = {}
    local k = bestK
    while k ~= nil do
        local rest = k % 64
        local b = math.floor(rest / 4) + 1
        local e = rest % 4
        if e == 0 then
            e = 4
            b = b - 1
        end
        table.insert(order, 1, { block = blocks[b], entry = e })
        k = prev[k]
    end
    return order
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales : morceaux du parcours
-- ------------------------------------------------------------------------------------------------------------

-- liaison outil levé, par la fourrière intérieure si elle existe
-- distance de (x, z) au contour dans la direction (dx, dz) (math.huge si rien)
local function rayDist(poly, x, z, dx, dz)
    local best = math.huge
    local n = #poly
    for i = 1, n do
        local a, b = poly[i], poly[i % n + 1]
        local ex, ez = b.x - a.x, b.z - a.z
        local den = dx * ez - dz * ex
        if math.abs(den) > 1e-12 then
            local qx, qz = a.x - x, a.z - z
            local t = (qx * ez - qz * ex) / den
            local u = (qx * dz - qz * dx) / den
            if t >= 0 and t < best and u >= 0 and u <= 1 then
                best = t
            end
        end
    end
    return best
end

-- le tracteur peut-il être en (x, z) : dans le champ (0,5 m de tolérance), ou dans la bordure permise
function O.tractorAllowed(bld, x, z)
    local poly = bld.job.boundary
    if G().inside(poly, x, z) then
        return true
    end
    local d = G().distToPoly(poly, x, z, true)
    if d <= 0.5 then
        return true
    end
    local out = bld.job.outside
    return out ~= nil and d <= O.OUTSIDE_BAND and out(x, z) == true
end

-- fin de passe suivie d'une liaison : le tracteur, devant l'outil, doit pouvoir tourner (rayon) sans sortir du champ
-- (ni de la bordure permise) ; sinon la passe est raccourcie d'autant, le manque est compté
function O.roomBeforeLink(bld)
    local last = bld:last()
    local i0 = bld.rowStartIndex
    if last == nil or last.kind ~= "row" or not last.raise or i0 == nil or bld.wps[i0] == nil or (bld.reachAhead or 0) <= 0
        or bld.job.boundary == nil then
        return
    end
    local a = bld.wps[i0]
    local L = G().dist(a, last)
    if L < 1e-6 then
        return
    end
    local dx, dz = (last.x - a.x) / L, (last.z - a.z) / L
    local avail = rayDist(bld.job.boundary, last.x, last.z, dx, dz)
    if bld.job.outside ~= nil then
        avail = avail + O.OUTSIDE_BAND
    end
    local need = bld.reachAhead + bld.radius + O.CONFLICT_MARGIN
    if avail < need and O.shortenEnd(bld, need - avail) ~= nil then
        bld.stats.shortened = bld.stats.shortened + 1
    end
end

-- [FP-DEBUT plan-dans-le-champ] liaison jusqu'à (x, z) : droite si elle reste dans le champ à une demi-largeur du bord, sinon le long du bord à cette distance
function O.lineInside(bld, target, kind, opts)
    local last, field = bld:last(), bld.job.rawBoundary or bld.job.boundary
    local path = nil
    if last ~= nil and field ~= nil and bld.job.vine == nil then
        path = G().insidePath(field, last, target, (bld.width or 0) / 2, bld.tick)
        if path == nil then
            plog("liaison vers (%.0f, %.0f) : aucun chemin dans le champ", target.x, target.z)
        elseif #path > 1 then
            plog("liaison vers (%.0f, %.0f) : la droite sortait du champ ou serrait le bord, passe à distance du bord", target.x, target.z)
        end
    end
    for _, p in ipairs(path or { target }) do
        bld:lineTo(p.x, p.z, kind, opts)
    end
end
-- [FP-FIN plan-dans-le-champ]

function O.link(bld, target, viaRing, kind, opts)
    O.roomBeforeLink(bld)
    local last = bld:last()
    kind = kind or "link"
    if last == nil then
        bld:point(target.x, target.z, kind, opts)
        return
    end
    if G().dist(last, target) < 0.3 then
        return
    end
    if viaRing ~= nil and G().dist(last, target) > 1 then
        local arc = G().shortArc(viaRing, last, target)
        local direct = G().dist(last, target)
        local viaLen = G().dist(last, arc[1]) + G().length(arc, false) + G().dist(arc[#arc], target)
        if bld.ringOnly or viaLen < direct * 3 + 20 then
            -- on rejoint la fourrière en biais, un peu en avant : pas d'arrivée perpendiculaire vers le bord, où
            -- le tracteur (devant un outil traîné) sortirait du champ
            -- distance contrôlée devant l'outil : tracteur + place pour tourner
            local lead = (bld.reachAhead or 0) > 0 and (bld.reachAhead + bld.radius) or 0
            if lead > 0 and #arc >= 2 and bld.job.boundary ~= nil then
                -- premier point du tour (tous les mètres) où le tracteur, au bout de la ligne droite qui y mène,
                -- reste dans le champ (ou dans la bordure permise)
                local pick, seg, pt = nil, nil, nil
                -- sommets suivants du tour : le tracteur, au bout de chaque morceau, doit lui aussi rester permis
                local na = #arc
                local suffixOk = {}
                suffixOk[na + 1] = true
                for j = na, 2, -1 do
                    local p0, p1 = arc[j - 1], arc[j]
                    local d = G().dist(p0, p1)
                    local ok = d < 1e-3 or O.tractorAllowed(bld, p1.x + (p1.x - p0.x) / d * lead, p1.z + (p1.z - p0.z) / d * lead)
                    suffixOk[j] = ok and suffixOk[j + 1]
                end
                for k = 1, #arc - 1 do
                    local p0, p1 = arc[k], arc[k + 1]
                    local L = G().dist(p0, p1)
                    local n = math.max(1, math.ceil(L))
                    for j = 0, n do
                        local t = j / n
                        local q = { x = p0.x + t * (p1.x - p0.x), z = p0.z + t * (p1.z - p0.z) }
                        local d = G().dist(last, q)
                        if d > 1e-3 then
                            local fx = q.x + (q.x - last.x) / d * lead
                            local fz = q.z + (q.z - last.z) / d * lead
                            if suffixOk[k + 1] and O.tractorAllowed(bld, fx, fz) then
                                pick, seg, pt = true, k, q
                                break
                            end
                        end
                    end
                    if pick then
                        break
                    end
                end
                if pick then
                    local trimmed = { pt }
                    for j = seg + 1, #arc do
                        trimmed[#trimmed + 1] = arc[j]
                    end
                    arc = trimmed
                end
            end
            O.lineInside(bld, arc[1], kind, opts) -- [FP plan-dans-le-champ]
            bld:polyline(arc, kind, opts)
        end
    end
    O.lineInside(bld, target, kind, opts)
end

-- (18/11) place d'un coin vif pts[i] (coins « auto », FieldPlanAutoCorner.lua) : back = ligne droite déjà faite
-- depuis le dernier point posé (fin du coin précédent ou début du tour), ahead = côté suivant, nextTurn = angle du
-- coin vif qui le termine (nil si le côté finit sans coin à manœuvrer)
function O.cornerRoom(bld, pts, i, n)
    local geo = G()
    local p, prev, nxt = pts[i], pts[i - 1], pts[i + 1]
    local last = bld:last() or prev
    local h0 = geo.heading(prev, p)
    local back = math.max(0, (p.x - last.x) * math.cos(h0) + (p.z - last.z) * math.sin(h0))
    local nextTurn = nil
    if nxt.corner and i + 1 < n and pts[i + 2] ~= nil then
        nextTurn = math.abs(geo.wrap(geo.heading(nxt, pts[i + 2]) - geo.heading(p, nxt)))
    end
    return { back = back, ahead = geo.dist(p, nxt), nextTurn = nextTurn }
end

-- (18/11) distance au coin p du point de la manœuvre le plus loin (outil et tracteur)
function O.reach(bld, ctx, cand, p)
    local far = 0
    if cand.segs == nil and cand.waypoints == nil then
        return 0
    end
    for _, q in ipairs(O.candidatePoints(bld, ctx, cand)) do
        far = math.max(far, math.sqrt((q.x - p.x) ^ 2 + (q.z - p.z) ^ 2))
        if q.tx ~= nil then
            far = math.max(far, math.sqrt((q.tx - p.x) ^ 2 + (q.tz - p.z) ^ 2))
        end
    end
    return far
end

-- (18/11) virage net au sommet i du tour, caps pris à dist m avant et après (le long du tour) : une marche du
-- contour (deux sommets vifs proches de sens contraires) ne compte que pour son virage réel
function O.netTurn(pts, i, dist)
    local geo = G()
    local n = #pts
    local function walk(k, step)
        local acc = 0
        local j = k
        while acc < dist do
            local nj = j + step
            if nj < 1 or nj > n then
                break
            end
            acc = acc + geo.dist(pts[j], pts[nj])
            j = nj
        end
        return pts[j]
    end
    local a, b = walk(i, -1), walk(i, 1)
    local p = pts[i]
    if geo.dist(a, p) < 1e-3 or geo.dist(p, b) < 1e-3 then
        return math.huge
    end
    return math.abs(geo.wrap(geo.heading(p, b) - geo.heading(a, p)))
end

-- (22/11, 1.2.0.8) longueur droite du côté qui part du coin pts[i] : le long du tour jusqu'au coin vif suivant (ou la
-- fin du tour), en s'arrêtant où le tour tourne de plus de SIDE_AHEAD_DEG par rapport au départ du côté. Le 1er tour
-- est redécoupé tous les 2 m par FieldPlanTreeShift : pts[i + 1] n'est plus le coin suivant (1.2.0.1 mesurait 2 m
-- jusqu'à lui et refusait tous les coins en éventail, « côté suivant trop court (2.1 m) », champ 56)
O.SIDE_AHEAD_DEG = 12
function O.sideAhead(pts, i, n)
    local geo = G()
    local p = pts[i]
    if pts[i + 1] == nil then
        return 0
    end
    local h1 = geo.heading(p, pts[i + 1])
    local ahead = 0
    for k = i, n - 1 do
        local q = pts[k + 1]
        if k > i and math.abs(geo.wrap(geo.heading(pts[k], q) - h1)) > math.rad(O.SIDE_AHEAD_DEG) then
            break
        end
        ahead = ahead + geo.dist(pts[k], q)
        if q.corner then
            break
        end
    end
    return ahead
end

-- un tour de fourrière (ou d'îlot) en entier depuis le point le plus proche de start ;
-- down = l'outil est déjà baissé (enchaînement de tours, entrée outil baissé)
-- (22/11, Big X champ 27) ensileuse, début du 1er tour : départ à moins de START_CORNER_SNAP m d'un coin =
-- départ PILE au coin (le tour commence sur le côté suivant et finit au coin) : plus de manœuvre de coin (« spaghetti »)
-- dès le départ
O.START_CORNER_SNAP = 10
function O.startCornerSnap(bld, path, start, ringIndex, island, down)
    local job = bld ~= nil and bld.job or nil
    -- (22/11, 1.2.1.5) pas de test de down : au départ normal la machine entre outil baissé depuis l'entrée (down = true),
    -- la règle ne jouait jamais ; tour 1 seulement (ringIndex) suffit
    if job == nil or job.chopper ~= true or island ~= nil or ringIndex ~= 1 or type(path) ~= "table" or start == nil then
        return start
    end
    local geo = G()
    local best, bd = nil, O.START_CORNER_SNAP
    for _, p in ipairs(path) do
        if p.corner then
            local d = geo.dist(p, start)
            if d < bd then
                best, bd = p, d
            end
        end
    end
    if best == nil then
        return start
    end
    plog("ensileuse : départ du tour 1 à %.1f m du coin (%.1f, %.1f) : départ au coin, pas de manœuvre de coin au départ", bd, best.x, best.z)
    return { x = best.x, z = best.z, snapped = true }
end

-- (22/11) ensileuse, départ au coin : la bande de l'entrée restait debout. Recul tout droit dans l'axe du
-- 1er tour jusqu'au début de la culture (bord du champ), au plus START_BACK_MAX m (en général 1 à 2 m), coupe levée ;
-- coupe baissée là, puis en avant : la coupe part du début du maïs. Obstacles pendant le recul : capteurs habituels.
O.START_BACK_MAX = 6
O.START_BACK_STEP = 0.5
function O.startBackUp(bld, pts)
    local job = bld ~= nil and bld.job or nil
    if job == nil or job.boundary == nil or pts == nil or #pts < 2 then
        return false
    end
    local geo = G()
    local a, b = pts[1], pts[2]
    local l = geo.dist(a, b)
    if l < 0.01 then
        return false
    end
    local hx, hz = (b.x - a.x) / l, (b.z - a.z) / l
    local d = 0
    local t = O.START_BACK_STEP
    while t <= O.START_BACK_MAX + 1e-6 and geo.inside(job.boundary, a.x - hx * t, a.z - hz * t) do
        d = t
        t = t + O.START_BACK_STEP
    end
    if d < O.START_BACK_STEP then
        plog("ensileuse : départ au coin, culture déjà au bord derrière (recul 0 m)")
        return false
    end
    local last = bld:last()
    if last ~= nil then
        last.raise = true
        last.lower = false
    end
    bld:point(a.x, a.z, "headland", { ring = 1, raise = true })
    bld.pendingReverse = true
    bld:point(a.x - hx * d, a.z - hz * d, "headland", { ring = 1, lower = true }) -- recul, coupe baissée au bout
    bld.pendingReverse = false
    plog("ensileuse : départ au coin, recul de %.1f m dans l'axe du 1er tour jusqu'au début de la culture, puis coupe baissée", d)
    return true
end

-- (24/11, broyeur traîné champ 27) départ du 1er tour : jamais un angle de départ impossible depuis l'entrée. Le
-- tour commence au premier point (dans le sens du tour, au plus START_ALIGN_MAX m plus loin) :
-- - dont les START_ALIGN_AHEAD premiers mètres sont dans la continuité de l'arrivée au champ (chaque morceau à
--   START_ALIGN_DEG° au plus ; 1.2.8.6 : un premier morceau de 2 m suivi d'un coin ne compte plus comme « dans l'axe ») ;
-- - avec derrière lui, tout droit, la place de s'aligner (outil traîné : TRAILED_MIN_K x (h + L) + 2 m, sinon
--   START_ALIGN_ROOM m) sur le champ ou sa bordure permise, sans obstacle fixe (arbre, haie, poteau) ;
-- le tour étant une boucle, le bout sauté est fait à la fin du tour (rien n'est laissé). Aucun point ne va : départ
-- habituel (au plus près de l'entrée). Pas pour l'ensileuse (départ au coin, startCornerSnap), ni avec
-- « Commencer ici » (choix du joueur), ni pour les îlots.
O.START_ALIGN_MAX = 60
O.START_ALIGN_DEG = 45
O.START_ALIGN_ROOM = 6
O.START_ALIGN_K = 2.5
O.START_ALIGN_OBST = 2.5     -- m autour de l'axe (même sonde que la ligne d'approche de la tâche)
O.START_ALIGN_AHEAD = 12     -- m de tour devant le départ qui doivent être dans l'axe
function O.startAligned(bld, path, start, ringIndex, island)
    local job = bld ~= nil and bld.job or nil
    if job == nil or job.chopper == true or job.startPoint ~= nil or island ~= nil or ringIndex ~= 1 or start == nil
        or start.snapped or type(path) ~= "table" or #path < 3 or job.boundary == nil then
        return start
    end
    local last = bld:last()
    -- (1.2.8.6) fourrières d'abord : le parcours commence par un point de fourrière à l'entrée (outil baissé), pas
    -- par une liaison ; seul compte que rien n'ait encore été travaillé
    if last ~= nil and last.kind ~= "link" and #bld.wps > 1 then
        return start -- le 1er tour n'est pas le début du travail
    end
    local geo = G()
    local v = bld.vehicle or {}
    local need = O.START_ALIGN_ROOM
    if type(v.hitch) == "table" and v.hitch.kind ~= "porte" then
        need = math.max(need, O.START_ALIGN_K * ((v.hitch.h or 0) + (v.hitch.L or 0)) + 2)
    end
    local arr = job.arrival
    local cosMax = math.cos(math.rad(O.START_ALIGN_DEG))
    local function allowed(x, z)
        if not geo.inside(job.boundary, x, z) and not (job.outside ~= nil and job.outside(x, z) == true) then
            return false
        end
        if job.obstacleAt ~= nil then
            local ok, what = pcall(job.obstacleAt, x, z, O.START_ALIGN_OBST)
            if ok and what ~= nil then
                return false
            end
        end
        return true
    end
    local pts = geo.loopFrom(path, start.x, start.z)
    local n = #pts
    local walked = 0
    local why1 = nil
    for k = 1, n - 1 do
        local a, b = pts[k], pts[k + 1]
        local l = geo.dist(a, b)
        if k > 1 then
            walked = walked + geo.dist(pts[k - 1], a)
        end
        if walked > O.START_ALIGN_MAX then
            break
        end
        if l > 0.2 then
            local hx, hz = (b.x - a.x) / l, (b.z - a.z) / l
            -- les START_ALIGN_AHEAD m devant : chaque morceau dans l'axe de l'arrivée (sans arrivée : du premier morceau)
            local rx, rz = hx, hz
            if arr ~= nil then
                rx, rz = arr.x, arr.z
            end
            local okAngle = true
            local ahead, m = 0, k
            while m < n and ahead < O.START_ALIGN_AHEAD do
                local p1, p2 = pts[m], pts[m + 1]
                local lm = geo.dist(p1, p2)
                if lm > 0.05 and ((p2.x - p1.x) * rx + (p2.z - p1.z) * rz) / lm < cosMax then
                    okAngle = false
                    break
                end
                ahead = ahead + lm
                m = m + 1
            end
            local okRoom = okAngle
            if okRoom then
                local t = 1
                while t <= need + 1e-6 do
                    if not allowed(a.x - hx * t, a.z - hz * t) then
                        okRoom = false
                        break
                    end
                    t = t + 1
                end
            end
            if okAngle and okRoom then
                if k > 1 then
                    plog("départ du 1er tour décalé de %.0f m (point %d du tour) : %s au point le plus proche de l'entrée ; bout sauté fait à la fin du tour",
                        walked, k, why1 or "pas de départ possible")
                    return { x = a.x, z = a.z, aligned = true }
                end
                return start
            end
            if k == 1 then
                why1 = not okAngle and string.format("angle de départ impossible depuis l'arrivée (plus de %d°)", O.START_ALIGN_DEG)
                    or string.format("pas %.0f m tout droit derrière pour s'aligner (bord, arbre)", need)
            end
        end
    end
    plog("départ du 1er tour : aucun point dans les %d m ne permet un départ aligné (%s) : départ habituel", O.START_ALIGN_MAX, why1 or "aucun morceau dans l'axe de l'arrivée")
    return start
end
