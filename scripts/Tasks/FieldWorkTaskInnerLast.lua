-- ============================================================================================================
-- FarmPilot : FieldWorkTaskInnerLast.lua
-- Angle rentrant de l'arracheuse : recul jusqu'au coin après le virage. Table globale FieldWorkTaskInnerLast.
-- - la coupe est loin devant le tracteur : dès qu'il recule en tournant, elle balaie sur le côté. Toute sa largeur et
--   l'arrière du corps sont donc contrôlés à chaque point de l'avance et du recul, pas seulement le milieu de la machine ;
-- - après le virage la machine avance en s'écartant un peu du bord, recule écartée d'autant, et revient sur la ligne
--   avant le coin, là où le bord ne gêne plus ;
-- - rien ne tient : nil, la ligne suivante est prise là où finit le virage.
-- Branché par T:innerLast (FieldWorkTaskObstacleInner.lua), qui prête ses fonctions de tracé (tools).
-- ============================================================================================================

FieldWorkTaskInnerLast = {}
local L = FieldWorkTaskInnerLast
L.OUT = { 0.15, 0.3, 0.5 }            -- m : bout de la coupe hors du champ, au plus (0,2 m de débord au 1er tour du plan) ; essayées dans l'ordre, la dernière hors Strict
L.LATEST = { -4, -8, -12 }            -- m : fin du virage direct par rapport à l'angle, au plus tard, quand le premier virage ne permet pas le recul
L.START = { 3, -2, -7 }               -- m après l'angle : fin du virage, au plus loin, avant cette avance (négatif : avant l'angle)
L.ALIGNED = 0.1                       -- m : virage fini quand la coupe est à moins que ça de la ligne
L.AHEAD = { 4, 8, 12, 16, 20, 25, 30 } -- m : avance après le virage avant de reculer, essayée dans l'ordre
L.ASIDE = { 0, 0.5, 1, 1.5, 2.5, 4, 6, 9 } -- m : écart de la ligne vers le champ au bout de cette avance
L.BEND = 2.5                          -- cette avance ne tourne pas plus serré que tant de fois le rayon de braquage
L.GOAL = { 0, 0.5, 1, 2 }             -- m : écart de la ligne pendant le recul, au bout
L.REJOIN = 6                          -- m : longueur, au moins, pour revenir sur la ligne avant le coin
L.WIDER = { 1, 2, 5, 12 }             -- rayons essayés pour le recul (x le rayon de braquage)
L.EXTRA = { 0, 3, 6, 9, 12, 16, 20 }  -- m : recul au-delà du coin, essayé dans l'ordre
L.STEP = 1.5                          -- m entre deux points contrôlés
L.POINTS = { -1, 1, -0.5, 0.5, 0 }    -- points de la coupe contrôlés (x la demi-largeur), les bouts d'abord

-- m hors du champ (négatif : dedans) ; un objet touché compte comme très loin dehors
function L.out(g, x, z)
    for _, o in ipairs(g.dots) do
        if (x - o.x) ^ 2 + (z - o.z) ^ 2 < o.r ^ 2 then
            return math.huge
        end
    end
    local d = math.huge
    for _, s in ipairs(g.segs) do
        d = math.min(d, (FPPlanGeometry.distToSegment(x, z, s[1], s[2])))
    end
    if g.contour ~= nil and not FPPlanGeometry.inside(g.contour, x, z) then
        return d
    end
    return -d
end

-- plus grande sortie (m) de la coupe (centre x, z ; dx, dz : du tracteur vers la coupe) et de l'arrière ; arrêt au-delà de most
function L.pose(g, x, z, dx, dz, most)
    local worst = -math.huge
    for _, p in ipairs(L.POINTS) do
        local s = p * g.width / 2
        worst = math.max(worst, L.out(g, x - dz * s, z + dx * s))
        if worst > most then
            return worst
        end
    end
    local len = math.max(g.fm, g.len or 0)
    return math.max(worst, L.out(g, x - dx * len, z - dz * len))
end

-- la même chose sur tout un trajet ; tools : points de la coupe, tractors : points du tracteur en face
function L.sweep(g, tools, tractors, from, most)
    local worst, lx, lz = -math.huge, nil, nil
    for k = from, #tools do
        local t, c = tools[k], tractors[k]
        if lx == nil or k == #tools or (c.x - lx) ^ 2 + (c.z - lz) ^ 2 >= L.STEP ^ 2 then
            lx, lz = c.x, c.z
            local l = math.max(0.001, math.sqrt((t.x - c.x) ^ 2 + (t.z - c.z) ^ 2))
            worst = math.max(worst, L.pose(g, t.x, t.z, (t.x - c.x) / l, (t.z - c.z) / l, most))
            if worst > most then
                return worst
            end
        end
    end
    return worst
end

-- points de la coupe pendant le recul back du tracteur
function L.header(g, back)
    local list = {}
    for k, w in ipairs(back) do
        local dx, dz = g.vx, g.vz
        local n = back[k + 1]
        if n ~= nil then
            local l = math.max(0.001, math.sqrt((n.x - w.x) ^ 2 + (n.z - w.z) ^ 2))
            dx, dz = (w.x - n.x) / l, (w.z - n.z) / l
        end
        list[k] = { x = w.x + dx * g.fm, z = w.z + dz * g.fm }
    end
    return list
end

-- repère du côté suivant : e m après l'angle, s m vers le champ (côté opposé au bord)
function L.at(g, e, s)
    return { x = g.b.x + g.vx * e + g.sx * s, z = g.b.z + g.vz * e + g.sz * s }
end

-- passage doux de l'écart s0 à l'écart s1 entre e0 et e1, ajouté à list
function L.slide(g, list, e0, s0, e1, s1)
    local n = math.max(1, math.ceil((e1 - e0) / FieldWorkTask.ANGLE_STEP))
    for k = 1, n do
        local t = k / n
        list[#list + 1] = L.at(g, e0 + (e1 - e0) * t, s0 + (s1 - s0) * (1 - math.cos(math.pi * t)) / 2)
    end
end

-- recul de la pose du tracteur c (cap hx, hz vers l'avant de la coupe) jusque dans l'axe du côté suivant, écarté de
-- 0 à aside m ; renvoie points du recul, de la reprise, sortie, m au-delà du coin
function L.back(g, c, hx, hz, aside, most, tools)
    for _, extra in ipairs(L.EXTRA) do
        for _, goal in ipairs(L.GOAL) do
            if goal == 0 or (goal <= aside and extra >= L.REJOIN) then
                local w = L.at(g, -g.fm - extra, goal)
                for _, r in ipairs(L.WIDER) do
                    local best, bestArc = nil, math.rad(FieldWorkTask.INNER_LAST_ARCS)
                    for m = 0, 3 do
                        local p = tools.path(c.x, c.z, -hx, -hz, w.x, w.z, -g.vx, -g.vz, g.R * r, m % 2 == 0 and 1 or -1, m < 2 and 1 or -1)
                        if p ~= nil and p.a1 + p.a2 < bestArc then
                            best, bestArc = p, p.a1 + p.a2
                        end
                    end
                    if best ~= nil then
                        local pts = tools.points(best, FieldWorkTask.ANGLE_STEP)
                        local out = L.sweep(g, L.header(g, pts), pts, 1, most)
                        if out <= most then
                            local resume = { L.at(g, -extra, goal) }
                            if extra > 0 then
                                L.slide(g, resume, -extra, goal, 0, 0)
                            end
                            return pts, resume, out, extra
                        end
                    end
                end
            end
        end
    end
    return nil
end

-- avance et recul essayés depuis la fin de virage base (e1 m après l'angle) ; même réponse que L.plan
function L.try(task, g, pts, base, e1, thx, thz, most, tools)
    local q, p = base[#base], base[#base - 1]
    local off = (q.x - g.b.x) * g.sx + (q.z - g.b.z) * g.sz
    local side = (q.x - p.x) * g.sx + (q.z - p.z) * g.sz
    if math.abs(off) > L.ALIGNED or math.abs(side) > L.ALIGNED then -- encore dans le virage
        return nil
    end
    for _, ahead in ipairs(L.AHEAD) do
        for _, aside in ipairs(L.ASIDE) do
            if aside * math.pi ^ 2 * L.BEND * g.R > 2 * ahead ^ 2 then
                break
            end
            local line = {}
            for k, w in ipairs(base) do
                line[k] = w
            end
            L.slide(g, line, e1, 0, e1 + ahead, aside)
            local track = tools.track(line, g.fm, thx, thz)
            if L.sweep(g, line, track, #base, most) <= most then
                local c, o = track[#track], line[#line]
                local l = math.max(0.001, math.sqrt((c.x - o.x) ^ 2 + (c.z - o.z) ^ 2))
                local back, resume, out = L.back(g, c, (o.x - c.x) / l, (o.z - c.z) / l, aside, most, tools)
                local join = back ~= nil and task:innerJoin(g, 0, resume) or nil
                if join ~= nil then
                    for k = 1, math.max(#pts, #line) do
                        pts[k] = line[k]
                    end
                    return back, resume, join, out
                end
            end
        end
    end
    return nil
end

-- pts : virage de l'outil, allongé ici ; renvoie points du recul (tracteur), de la reprise (outil), suite du plan,
-- sortie (m) de la coupe, sinon nil (pts inchangée)
function L.plan(task, g, pts, thx, thz, strict, tools)
    local function along(p)
        return (p.x - g.b.x) * g.vx + (p.z - g.b.z) * g.vz
    end
    -- côté du champ : celui où la ligne d'avant ne va pas chercher le bord (elle arrive du côté du bord)
    g.sx, g.sz = -g.vz, g.vx
    if g.sx * g.ux + g.sz * g.uz < 0 then
        g.sx, g.sz = -g.sx, -g.sz
    end
    for n = 1, g.clean and 1 or strict and #L.OUT - 1 or #L.OUT do -- clean : 1re valeur seulement
        for _, start in ipairs(L.START) do
            local base = {}
            for k, p in ipairs(pts) do
                base[k] = p
            end
            while #base > 2 and along(base[#base]) > start do -- virage prolongé jusqu'au point du plan : coupé là
                base[#base] = nil
            end
            local back, resume, join, out = L.try(task, g, pts, base, along(base[#base]), thx, thz, L.OUT[n], tools)
            if back ~= nil then
                return back, resume, join, out
            end
        end
    end
    return nil
end

-- le virage choisi ne laisse pas la place du recul au coin : virage direct fini avant l'angle, depuis tout départ de la
-- ligne ; modes : contrôles de l'angle rentrant ; renvoie { pts, first, back, spot, last, resume, join, out, txt } ou nil
function L.later(task, b0, b1, g, pick, modes, points)
    local T, found = FieldWorkTask, nil
    local kept = task.innerPick[b0]
    local turns = {}
    for _, latest in ipairs(pick.spots ~= nil and L.LATEST or {}) do
        local list, q = {}, nil
        g.latest = latest
        for _, s in ipairs(pick.spots) do
            if s.back <= T.INNER_DIRECT_BACK then
                task:innerDirects(g, list, s, s.back, s)
            end
        end
        for _, mode in ipairs(modes) do
            q = q or task:innerBestDirect(g, list, mode)
        end
        turns[#turns + 1] = q
    end
    for n = 1, 2 * #turns do -- d'abord un virage qui garde toute la coupe dans le champ
        local q = turns[(n - 1) % #turns + 1]
        g.clean = n <= #turns
        task.innerPick[b0] = { spot = q.k }
        local first, back = task:innerFirst(b0, b1, g)
        if first ~= nil then
            local pts = points(q, T.ANGLE_STEP)
            local last, resume, join, out = task:innerLast(g, pts, q.thx, q.thz)
            if last ~= nil then
                found = { pts = pts, first = first, back = back, spot = q.k, last = last, resume = resume, join = join, out = out,
                    txt = string.format("virage direct (%.0f° puis %.0f° au rayon %.1f m, droite %.1f m, fini %.1f m avant l'angle)", math.deg(q.a1), math.deg(q.a2), q.R, q.len, -q.e) }
                break
            end
        end
    end
    g.clean = nil
    g.latest = nil
    task.innerPick[b0] = kept
    return found
end
