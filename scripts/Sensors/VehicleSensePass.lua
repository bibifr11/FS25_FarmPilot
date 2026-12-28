-- [morceau] Pass : passage prévu des parties et arrière. Suite de VehicleSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.VehicleSense -- [morceau]
local V, atan2, debugOn, log, nameOf, driverName = fpp.V, fpp.atan2, fpp.debugOn, fpp.log, fpp.nameOf, fpp.driverName -- [morceau]
local store, alive, groundY, headOf, unitsOf, partLabel = fpp.store, fpp.alive, fpp.groundY, fpp.headOf, fpp.unitsOf, fpp.partLabel -- [morceau]
local profOf, fixedMask, whatOf = fpp.profOf, fpp.fixedMask, fpp.whatOf -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]

local function sweepText(vehicle, ahead)
    local list = V.partsSweep(vehicle, ahead, 0)
    if list == nil then
        return "pas mesuré"
    end
    if #list == 0 then
        return string.format("rien sur %.0f m", abs(ahead))
    end
    local t = {}
    for _, e in ipairs(list) do
        t[#t + 1] = string.format("%s touche %s dans %.2f m (passe avec %.2f m de décalage à %s)", partLabel(e.part, e.side), e.what, e.run, abs(e.need), e.need > 0 and "gauche" or "droite")
    end
    return table.concat(t, ", ")
end

-- [FP-DEBUT Capteur-passage-ventre]
-- (24/12, Ventor 4150 : ventre de 6,10 m derrière une coupe de 3,50 m, rien ne montrait la place qu'il va prendre)
-- passage du ventre : de chaque côté où la machine est plus large que sa coupe, la bande que ce bord va balayer sur
-- PASS_AHEAD m, devant lui en marche avant, derrière lui en recul, sur le chemin donné par le braquage du moment ;
-- objets fixes cherchés dedans. Mesure et dessin seulement

-- chemin de la machine : pose du point de conduite, rotation k (1/m, + gauche) et glissement u par mètre avancé
local function passPath(io)
    local k, u = nil, nil
    if io.steerTwist ~= nil then
        k, u = io:steerTwist()
    end
    if k == nil then
        k, u = io.steerCurvature ~= nil and io:steerCurvature() or 0, 0
    end
    local x, z, hx, hz = io:tractorPose()
    return { x = x, z = z, hx = hx, hz = hz, k = k, u = u }
end

-- point de la machine (a m devant le point de conduite, b m à sa gauche) après s m avancés (moins de 0 : reculés) :
-- x, z (monde), rotation faite (rad, + gauche)
local function passAt(g, a, b, s)
    local t = g.k * s
    local c, sn = math.cos(t), math.sin(t)
    local A, B = s, g.k * s * s / 2
    if abs(g.k) > 1e-4 then
        A, B = sn / g.k, (1 - c) / g.k
    end
    local f, l = A - g.u * B + a * c - b * sn, B + g.u * A + a * sn + b * c
    return g.x + g.hx * f + g.hz * l, g.z + g.hz * f - g.hx * l, t
end

-- bord de la machine d'un côté, coupe et bras à part : e (m, signé), z (bout avant ou arrière du morceau le plus large,
-- repère du nœud racine), low (bord sous PART_SPLIT m de haut), y1 (dessus) ; nil si pas plus large que la coupe
local function passEdge(prof, side, dir)
    local cut, best = nil, nil
    local list = {}
    for _, p in ipairs(prof.parts) do
        local own = p.name == "ventre" and (side > 0 and p.left or p.right) or nil
        local e = side > 0 and p.xL or p.xR
        if p.name == "coupe" then
            cut = side * e
        elseif p.name ~= "bras" then
            list[#list + 1] = { e = side * e, zF = own ~= nil and own.zF or p.zF, zB = own ~= nil and own.zB or p.zB, low = p.lowL ~= nil and side * (side > 0 and p.lowL or p.lowR) or nil, y1 = p.y1 }
            best = max(best or -1e9, side * e)
        end
    end
    if cut == nil or best == nil or best <= cut + V.PASS_WIDER then
        return nil
    end
    local r = { e = side * best, y1 = V.PART_SPLIT }
    for _, p in ipairs(list) do
        if p.e >= best - V.PASS_WIDER then
            r.z = dir > 0 and max(r.z or p.zF, p.zF) or dir < 0 and min(r.z or p.zB, p.zB)
            r.low = max(r.low or 0, p.low or 0)
            r.y1 = max(r.y1, p.y1)
        end
    end
    r.low = side * r.low
    return r
end

function V.passTick(root, s, now, io)
    if now - (s.passAt or -1e9) < V.PART_WATCH_MS then
        return
    end
    s.passAt = now
    local prof, stale, rec = profOf(root)
    if prof == nil or not alive(rec.node) or io.tractorPose == nil then
        s.pass = nil
        return
    end
    local v = io.speed ~= nil and io:speed() or 0
    if abs(v) > 0.3 then
        s.passDir = v < 0 and -1 or 1
    end
    local dir = s.passDir or 1
    local g = passPath(io)
    local nx, _, nz = getWorldTranslation(rec.node)
    local a0, b0 = (nx - g.x) * g.hx + (nz - g.z) * g.hz, (nx - g.x) * g.hz - (nz - g.z) * g.hx
    local yaw = math.atan2(g.hx, g.hz)
    local q = { node = rec.node, own = headOf(root), tests = 0 }
    local r = V.near
    local pass = { at = now, dir = dir, stale = stale, a0 = a0, b0 = b0 }
    for side = -1, 1, 2 do
        local edge = passEdge(prof, side, dir)
        if edge ~= nil then
            local n = math.ceil(V.PASS_AHEAD / V.PASS_STEP)
            for i = 1, n do
                local d = (i - 1) * V.PASS_STEP
                if edge.run ~= nil or abs(g.k) * d > V.PASS_TURN then
                    break
                end
                for l = 1, 2 do
                    local w = l == 1 and edge.low or edge.e
                    local y0, y1 = l == 1 and V.PART_FOOT or V.PART_SPLIT, l == 1 and V.PART_SPLIT or edge.y1
                    if edge.run == nil and side * w > 0.1 and y1 - y0 > 0.1 then
                        local x, z, t = passAt(g, a0 + edge.z + dir * V.PASS_STEP / 2, b0 + w / 2, dir * d)
                        r.own, r.found = q.own, false
                        overlapBox(x, groundY(x, z) + (y0 + y1) / 2, z, 0, yaw + t, 0, abs(w) / 2, (y1 - y0) / 2, V.PASS_STEP / 2, "onBox", r, fixedMask(), true, true, true, true)
                        if r.found then
                            q.name, q.id = r.name, r.id
                            edge.run, edge.what = d, whatOf(q)
                            edge.x, edge.zw = x, z
                        end
                    end
                end
            end
            pass[side] = edge
            local said = s.passSaid ~= nil and s.passSaid[side] or nil
            if edge.run ~= nil and (said == nil or said.what ~= edge.what or now - said.at > 5000) and (s.passN or 0) < V.PASS_LOG then
                s.passN = (s.passN or 0) + 1
                log("%s : passage du ventre à %s : %s entre %.1f et %.1f m %s lui, sur son chemin (bord à %.2f m de l'axe, courbe %.3f/m)", driverName(root), side > 0 and "gauche" or "droite",
                    edge.what, edge.run, edge.run + V.PASS_STEP, dir > 0 and "devant" or "derrière", side * edge.e, g.k)
            end
            if edge.run ~= nil then
                s.passSaid = s.passSaid or {}
                s.passSaid[side] = { what = edge.what, at = now }
            end
        end
    end
    s.pass = pass
end

-- [FP-DEBUT Capteur-recul-vraie-largeur]
-- (24/12, 1.8.0.5, Ventor 4150, champ 56, point 450 : trémie contre un tronc, capteur de recul à 0,45 m puis plus rien :
-- ses rayons vont à 1,90 m de l'axe, l'arrière dépasse de 3,02 m à gauche, le rayon frôlait le bord du tronc) place
-- derrière la machine sur sa largeur mesurée : chaque morceau tourné vers l'arrière (bout de l'arrière, ventre là où il
-- dépasse), depuis sa propre place, à sa hauteur, sur le chemin donné par le braquage du moment. Sans le bras de vidange
-- (il a son capteur)
local function backFaces(prof)
    if prof.back ~= nil then
        return prof.back
    end
    local all, list = {}, {}
    for _, f in ipairs(prof.faces) do
        if f.dir < 0 and f.part ~= "bras" then
            all[#all + 1] = f
        end
    end
    for _, f in ipairs(all) do
        local hidden = false -- un morceau aussi large plus en arrière passe déjà là
        for _, o in ipairs(all) do
            if o.side == f.side and o.l == f.l and o.z < f.z - 0.01 and o.side * o.e >= f.side * f.e - 0.02 then
                hidden = true
                break
            end
        end
        if not hidden then
            list[#list + 1] = f
        end
    end
    table.sort(list, function(a, b)
        if a.z ~= b.z then return a.z < b.z end
        return a.side * 2 + a.l < b.side * 2 + b.l
    end)
    prof.back = list
    return list
end

-- Lecture. Largeur mesurée du bout arrière : m à gauche et à droite de l'axe ; nil si pas mesuré
function V.rearEdges(vehicle)
    local prof = profOf(vehicle)
    local list = prof ~= nil and backFaces(prof) or {}
    if #list == 0 then
        return nil
    end
    local l, r = 0, 0
    for _, f in ipairs(list) do
        if f.z <= list[1].z + V.BACK_END then
            if f.side > 0 then l = max(l, f.e) else r = max(r, -f.e) end
        end
    end
    return l, r
end

-- Lecture. Premier objet fixe derrière la machine, à moins de reach m à reculer : { run (m à reculer avant de toucher),
-- part, side (1 gauche, -1 droite), e (m, bord du morceau), x, z (monde), what, stale } ; faux : rien ; nil : pas mesuré
-- body : partie arrière d'une machine articulée (GM:rearBody), dans son propre repère, à la place des morceaux mesurés
-- depuis la partie avant (faux dès que la machine se plie)
function V.backRun(vehicle, io, reach, body)
    local st = store(vehicle)
    local now = g_time or 0
    if st == nil or io == nil or io.tractorPose == nil then
        return nil
    end
    local c = st.back
    if c ~= nil and now - c.t < V.BACK_MS and c.reach == reach then
        return c.hit
    end
    if overlapBox == nil then
        return nil
    end
    local faces, stale, g, a0, b0
    if body ~= nil then
        faces, g, a0, b0 = {}, body, 0, 0
        for side = -1, 1, 2 do
            faces[#faces + 1] = { dir = -1, part = "arriere", side = side, l = 1, z = body.zB, i = 0, e = side * body.half, y0 = V.PART_FOOT, y1 = body.top }
        end
    else
        local prof, old, rec = profOf(vehicle)
        if prof == nil or not alive(rec.node) then
            return nil
        end
        faces, stale = backFaces(prof), old
        if #faces == 0 then
            return nil
        end
        g = passPath(io)
        local nx, _, nz = getWorldTranslation(rec.node)
        a0, b0 = (nx - g.x) * g.hx + (nz - g.z) * g.hz, (nx - g.x) * g.hz - (nz - g.z) * g.hx
    end
    c = { t = now, reach = reach, hit = false, n = c ~= nil and c.n or 0, said = c ~= nil and c.said or nil }
    st.back = c
    local yaw = atan2(g.hx, g.hz)
    local r, own = V.near, headOf(vehicle)
    -- machine reculée de d m sur son chemin : objet fixe dans le morceau f, entre xa et xb (m de l'axe), sur ses len
    -- derniers mètres ?
    local function hit(f, xa, xb, d, len)
        local x, z, t = passAt(g, a0 + f.z + len / 2, b0 + (xa + xb) / 2, -d)
        r.own, r.found = own, false
        overlapBox(x, groundY(x, z) + (f.y0 + f.y1) / 2, z, 0, yaw + t, 0, max(0.005, abs(xb - xa) / 2), (f.y1 - f.y0) / 2, max(0.005, len / 2), "onBox", r, fixedMask(), true, true, true, true)
        return r.found
    end
    -- d'abord toute la place d'un coup : le plus souvent il n'y a rien
    local wide, y1, zF, zB, far = 0, 0, nil, nil, 0
    for _, f in ipairs(faces) do
        wide, y1 = max(wide, abs(f.e)), max(y1, f.y1)
        zF, zB = max(zF or f.z, f.z), min(zB or f.z, f.z)
        far = max(far, abs(a0 + f.z))
    end
    wide = wide + 0.2 + reach * (abs(g.u) + abs(g.k) * (far + reach))
    if not hit({ z = zB - reach - 0.5, y0 = -1, y1 = y1 + 1 }, -wide, wide, 0, zF - zB + reach + 1) then
        return c.hit
    end
    local best, bf, bx = reach, nil, nil
    for _, f in ipairs(faces) do
        local d = 0
        while d < best - 0.01 do
            local to = min(best, d + V.BACK_STEP)
            if hit(f, f.i, f.e, to, to - d) then
                local what = whatOf(r)
                local lo, hi = d, to
                while hi - lo > V.PART_PRECISION do
                    local mid = (lo + hi) / 2
                    if hit(f, f.i, f.e, mid, mid - d) then hi = mid else lo = mid end
                end
                -- bord de l'objet du côté de l'axe
                local a, b = f.i, f.e
                while abs(b - a) > V.PART_PRECISION do
                    local mid = (a + b) / 2
                    if hit(f, f.i, mid, hi, hi - d) then b = mid else a = mid end
                end
                best, bf, bx = lo, f, b
                c.hit = { run = best, part = f.part, side = f.side, e = f.e, what = what, stale = stale }
                break
            end
            d = to
        end
    end
    if bf ~= nil then
        local h = c.hit
        h.x, h.z = passAt(g, a0 + bf.z, b0 + bx, -best)
        local level = FieldWorkTaskGame ~= nil and FieldWorkTaskGame.progLevelOf ~= nil and FieldWorkTaskGame.progLevelOf(best, "AR") or floor(best)
        if c.said ~= level and c.n < V.BACK_LOG then
            c.n = c.n + 1
            log("%s : recul : %s (%.2f m de l'axe) à %.2f m de %s en (%.1f, %.1f), courbe %.3f/m%s", driverName(vehicle), partLabel(bf.part, bf.side), abs(bf.e), best, h.what, h.x, h.z, g.k,
                stale and ", largeur d'un autre état" or "")
        end
        c.said = level
    else
        c.said = nil
    end
    return c.hit
end
-- [FP-FIN Capteur-recul-vraie-largeur]

-- les deux parois du passage, à chaque image : orange = libre, rouge à partir de l'objet
local function passDraw(root, pass, io)
    local GM = FieldWorkTaskGame
    local line = DebugUtil ~= nil and DebugUtil.drawDebugLine or drawDebugLine
    if pass == nil or io == nil or line == nil or (g_time or 0) - pass.at > V.PART_WATCH_MS * 3 then
        return
    end
    local g = passPath(io)
    for side = -1, 1, 2 do
        local edge = pass[side]
        if edge ~= nil then
            local px, pz, py
            for i = 0, math.ceil(V.PASS_AHEAD / V.PASS_STEP) do
                local d = i * V.PASS_STEP
                if abs(g.k) * d > V.PASS_TURN then
                    break
                end
                local x, z = passAt(g, pass.a0 + edge.z, pass.b0 + edge.e, pass.dir * d)
                local y = groundY(x, z)
                local r, gr, b = GM.sensorColor("passage", edge.run ~= nil and d > edge.run)
                line(x, y + V.PART_FOOT, z, x, y + V.PART_SPLIT, z, r, gr, b)
                if px ~= nil then
                    line(px, py + V.PART_FOOT, pz, x, y + V.PART_FOOT, z, r, gr, b)
                    line(px, py + V.PART_SPLIT, pz, x, y + V.PART_SPLIT, z, r, gr, b)
                end
                px, py, pz = x, y, z
            end
            if px ~= nil then
                GM.sensorLabel(root, "passage" .. side, px, py + V.PART_SPLIT + 0.3, pz, "Passage du ventre" .. (edge.run ~= nil and string.format(" : %s à %.0f m", edge.what, edge.run) or ""), "passage", edge.run ~= nil)
            end
        end
    end
end
-- [FP-FIN Capteur-passage-ventre]

-- [FP-DEBUT Capteur-parties-dessin]
-- (24/12 : rien à l'écran ne montrait ces capteurs) case « Capteurs FarmPilot » cochée : chaque partie mesurée est dessinée à sa vraie
-- largeur et à sa vraie hauteur, à chaque image ; blanc = libre, rouge = objet à moins de PART_RED m, gris = largeur
-- mesurée dans un autre état (nouvelle mesure en cours). Dessin seulement, rien n'est mesuré ici
local PART_TITLE = { coupe = "Coupe", avant = "Avant", ventre = "Ventre", arriere = "Arrière", bras = "Bras de vidange" }
function V.partDraw(root, io)
    if not debugOn() or DebugUtil == nil or DebugUtil.drawOverlapBox == nil or getWorldRotation == nil then
        return
    end
    local now = g_time or 0
    local st = store(root)
    local seen = st ~= nil and st.vs ~= nil and st.vs.partSeen or {}
    passDraw(root, st ~= nil and st.vs ~= nil and st.vs.pass or nil, io)
    for _, u in ipairs(unitsOf(root, now) or {}) do
        local prof, stale, rec = profOf(u.v)
        if prof ~= nil and alive(rec.node) then
            local rx, ry, rz = getWorldRotation(rec.node)
            for _, p in ipairs(prof.parts) do
                local red = false
                for _, o in pairs(seen) do
                    if o.part == p.name and o.vehicle == u.v and (o.dist or 9) <= V.PART_RED and now - (o.at or -1e9) <= V.PART_WATCH_MS * 2 then
                        red = true
                    end
                end
                -- [FP Capteurs-familles]
                local GM = FieldWorkTaskGame
                local r, g, b = GM.sensorColor(stale and "ancien" or "machine", red)
                local function box(xR, xL, zB, zF)
                    local x, y, z = localToWorld(rec.node, (xL + xR) / 2, prof.g + (p.y0 + p.y1) / 2, (zB + zF) / 2)
                    DebugUtil.drawOverlapBox(x, y, z, rx, ry, rz, abs(xL - xR) / 2, max(0.05, (p.y1 - p.y0) / 2), max(0.05, (zF - zB) / 2), r, g, b)
                end
                local a, c = p.left, p.right
                if a ~= nil and c ~= nil and (abs(a.zF - c.zF) > V.PART_STEP or abs(a.zB - c.zB) > V.PART_STEP) then
                    box(0, p.xL, a.zB, a.zF) -- ventre pas de la même longueur des deux côtés : chaque côté à sa place
                    box(p.xR, 0, c.zB, c.zF)
                else
                    box(p.xR, p.xL, p.zB, p.zF)
                end
                local x, y, z = localToWorld(rec.node, p.name == "bras" and (p.xL + p.xR) / 2 or 0, prof.g + p.y1 + 0.3, (p.zB + p.zF) / 2)
                GM.sensorLabel(u.v, "partie " .. p.name, x, y, z, string.format("%s %.2f m%s", PART_TITLE[p.name] or p.name, abs(p.xL - p.xR), stale and " (mesure en cours)" or ""), stale and "ancien" or "machine", red)
            end
        end
    end
end
-- [FP-FIN Capteur-parties-dessin]

-- machine au champ : objets à moins de PART_WATCH m de chaque partie, une ligne quand un objet arrive, une quand il est
-- passé, une au contact ; à l'arrêt sur un obstacle, ce qui bloque en avant et en recul
function V.partWatch(root, s, now, kmh, task)
    if now - (s.partAt or -1e9) < V.PART_WATCH_MS then
        return
    end
    s.partAt = now
    local near = V.partsNear(root, V.PART_WATCH)
    if near == nil then
        return
    end
    s.partSeen = s.partSeen or {}
    s.partN = s.partN or 0
    local function say(fmt, ...)
        s.partN = s.partN + 1
        if s.partN <= V.PART_LOG then
            log(fmt, ...)
        end
    end
    local function whole(e)
        return e.face == "cote" and "" or (e.face == "avant" and ", juste devant elle" or ", juste derrière elle")
    end
    local function passed(o)
        say("%s : %s a passé %s : au plus près %.2f m, en %.1f s", driverName(root), partLabel(o.part, o.side), tostring(o.what), o.min, (o.at - o.t0) / 1000)
    end
    for _, e in ipairs(near) do
        local k = tostring(nameOf(e.vehicle)) .. e.part .. e.side
        local o = s.partSeen[k]
        if o ~= nil and (o.x - e.x) ^ 2 + (o.z - e.z) ^ 2 > V.PART_OTHER ^ 2 then
            passed(o) -- un autre objet
            o = nil
        end
        if o == nil then
            o = { min = e.dist, t0 = now, side = e.side, part = e.part }
            s.partSeen[k] = o
            say("%s : %s à %.2f m de %s en (%.1f, %.1f)%s%s", driverName(root), partLabel(e.part, e.side), e.dist, e.what, e.x, e.z, whole(e), e.stale and ", largeur d'un autre état" or "")
        end
        o.at, o.min, o.what, o.x, o.z = now, min(o.min, e.dist), e.what, e.x, e.z
        o.dist, o.vehicle = e.dist, e.vehicle -- pour le dessin
        -- machine calée contre l'objet
        if e.dist <= V.PART_TOUCH and kmh < 0.5 then
            o.still = o.still or now
            if not o.touched and now - o.still >= 1000 then
                o.touched = true
                say("%s : %s TOUCHE %s en (%.1f, %.1f)%s ; décalage pour passer : %.2f m à %s", driverName(root), partLabel(e.part, e.side), e.what, e.x, e.z, whole(e),
                    abs(e.need), e.need > 0 and "gauche" or "droite")
            end
        else
            o.still = nil
        end
        -- un objet fixe loin dans la largeur mesurée : cette largeur est fausse
        if e.face == "cote" and e.dist < -V.PART_DOUBT then
            o.deepAt = o.deepAt or now
            if not o.deep and now - o.deepAt >= 1000 then
                o.deep = true
                say("%s : largeur douteuse : %s est à %.2f m à l'intérieur de %s", driverName(root), e.what, -e.dist, partLabel(e.part, e.side))
            end
        else
            o.deepAt = nil
        end
    end
    for k, o in pairs(s.partSeen) do
        if now - o.at >= V.PART_GONE_MS then
            s.partSeen[k] = nil
            passed(o)
        end
    end
    -- arrêt sur un obstacle
    local state = type(task) == "table" and task.state or nil
    if state ~= nil and V.CLEAR_STATES[state] == true then
        s.partStop = s.partStop or now
        if not s.partStopSaid and now - s.partStop >= V.CLEAR_AFTER and now - (s.partStopAt or -1e9) >= V.CLEAR_MIN_MS then
            s.partStopSaid, s.partStopAt = true, now
            say("%s : arrêt (%s), tout droit : en avant %s ; en recul %s", driverName(root), state, sweepText(root, V.PART_SWEEP), sweepText(root, -V.PART_SWEEP))
        end
    else
        s.partStop, s.partStopSaid = nil, nil
    end
end

