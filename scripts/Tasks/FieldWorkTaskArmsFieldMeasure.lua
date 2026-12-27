-- [morceau] Measure : mesure des bras par niveau de repli. Suite de FieldWorkTaskArmsField.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskArmsField -- [morceau]
local GM, safe, rootOf = fpp.GM, fpp.safe, fpp.rootOf -- [morceau]
GM.ARMS_FIELD.JOINT_GAP = 0.5    -- m : articulations plus proches que ça = la même
GM.ARMS_FIELD.NARROW = true      -- largeur traitée réduite du bout replié (sinon pulvé coupé pendant tout repli)
GM.ARMS_FIELD.JOINT_MIN_ROT = 1.0  -- rad : rotation de repli à partir de laquelle une pièce est une articulation
GM.ARMS_FIELD.INNER_X = 1.5        -- m du centre : début de la barre du premier tronçon (côté cuve)
GM.ARMS_FIELD.MIN_MOVE_MS = 1000   -- ms : durée d'un mouvement d'articulation au moins (sinon celle de l'animation du jeu)

-- articulations d'un côté, du bout vers la cuve : { x1 > x2 > ... } (m du centre de l'outil, bras ouvert)
function GM.armsFieldLevels(vals, gap)
    local xs = {}
    for _, it in ipairs(vals) do
        if it.kind == "r" and it.fx ~= nil then
            xs[#xs + 1] = it.fx
        end
    end
    if #xs == 0 then
        for _, it in ipairs(vals) do
            if it.fx ~= nil then
                xs[#xs + 1] = it.fx
            end
        end
    end
    table.sort(xs, function(a, b) return a > b end)
    local levels = {}
    for _, x in ipairs(xs) do
        if #levels == 0 or levels[#levels] - x > gap then
            levels[#levels + 1] = x
        end
    end
    return levels
end

-- niveau de repli pour un contact à xc m du centre : articulation la plus au bout qui est avant la pièce touchée,
-- toujours plus loin que le niveau en cours ; #levels + 1 = tout le côté
function GM.armsFieldPick(levels, xc, cur, tol)
    local pick = #levels + 1
    for k, x in ipairs(levels) do
        if x <= xc + tol then
            pick = k
            break
        end
    end
    if pick <= cur then
        pick = cur + 1
    end
    return math.min(pick, #levels + 1)
end

-- une valeur animée est-elle repliée au niveau L ?
local function foldedAt(sd, it, L)
    if L <= 0 then
        return false
    end
    if L > #sd.levels then
        return true
    end
    return (it.fx or 0) >= sd.levels[L] - GM.ARMS_FIELD.JOINT_GAP / 2
end

local function poseVal(it, t)
    local a, b = it.open, it.fold
    local x, y, z = a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t
    if it.kind == "t" then
        setTranslation(it.node, x, y, z)
    else
        setRotation(it.node, x, y, z)
    end
end

local function near3(a, b, tol)
    return a ~= nil and b ~= nil and math.abs(a[1] - b[1]) + math.abs(a[2] - b[2]) + math.abs(a[3] - b[3]) < (tol or 0.002)
end

local function vec3(v)
    if type(v) == "table" and type(v[1]) == "number" and type(v[2]) == "number" and type(v[3]) == "number" then
        return { v[1], v[2], v[3] }
    end
    return nil
end

local function moving(o)
    local f = o.spec_foldable
    return f ~= nil and (f.foldMoveDirection or 0) ~= 0 and f.foldAnimTime ~= nil and f.foldAnimTime > 0.001 and f.foldAnimTime < 0.999
end

-- sorte d'une valeur animée du jeu : "r" rotation, "t" translation, nil autre (échelle, visibilité...) ou inconnue
function GM.armsFieldKind(av)
    for _, key in ipairs({ "name", "startName", "endName" }) do
        local n = type(av) == "table" and av[key] or nil
        if type(n) == "string" then
            n = string.lower(n)
            if string.find(n, "rot", 1, true) then
                return "r"
            end
            if string.find(n, "trans", 1, true) then
                return "t"
            end
            return nil, true
        end
    end
    return nil, false
end

-- rotations des animations de repli, par noeud : { node, open = {rx,ry,rz}, fold = {...}, amp } ; nil + raison sinon.
-- Lu aussi bien outil replié que déplié (jamais pendant le mouvement) : le bout « ouvert » de l'animation est celui
-- où est l'outil quand il est déplié.
function GM.armsFieldReadVals(o)
    local f, av = o.spec_foldable, o.spec_animatedVehicle
    if f == nil or av == nil or type(f.foldingParts) ~= "table" then
        return nil, "outil sans repli"
    end
    if moving(o) then
        return nil, "repli en mouvement"
    end
    local anims = av.animations or {}
    local items, order, nT, nOther, nGuess = {}, {}, 0, 0, 0
    local function add(n, sv, ev, kind, t0, t1)
        sv, ev = vec3(sv), vec3(ev)
        if type(n) ~= "number" or n == 0 or sv == nil or ev == nil then
            return
        end
        if kind == "t" then
            nT = nT + 1
            return
        end
        local it = items[n]
        if it == nil then
            it = { node = n, kind = "r" }
            items[n] = it
            order[#order + 1] = it
        end
        if it.first == nil or t0 < it.first.t then
            it.first = { t = t0, v = sv }
        end
        if it.last == nil or t1 > it.last.t then
            it.last = { t = t1, v = ev }
        end
    end
    for _, fp in ipairs(f.foldingParts) do
        local anim = fp.animationName ~= nil and anims[fp.animationName] or nil
        for _, part in ipairs(anim ~= nil and anim.parts or {}) do
            local t0 = tonumber(part.startTime) or 0
            local t1 = tonumber(part.endTime) or (t0 + (tonumber(part.duration) or 0))
            for _, v in ipairs(type(part.animationValues) == "table" and part.animationValues or {}) do
                if type(v) == "table" then
                    local kind, known = GM.armsFieldKind(v)
                    if kind == nil and known then
                        nOther = nOther + 1
                    else
                        if kind == nil then
                            kind = "r" -- sorte non dite : une rampe se replie par rotation
                            nGuess = nGuess + 1
                        end
                        add(v.node or part.node, v.startValue, v.endValue, kind, t0, t1)
                    end
                end
            end
            add(part.node, part.startRot, part.endRot, "r", t0, t1)
            add(part.node, part.startTrans, part.endTrans, "t", t0, t1)
        end
    end
    if #order == 0 then
        return nil, string.format("aucune rotation lue (%d translation(s), %d autre(s))", nT, nOther)
    end
    -- où est l'outil dans l'animation : au début ou à la fin ?
    local vs, ve = 0, 0
    for _, it in ipairs(order) do
        local rx, ry, rz = getRotation(it.node)
        local cur = { rx, ry, rz }
        local ms, me = near3(cur, it.first.v, 0.02), near3(cur, it.last.v, 0.02)
        if ms ~= me then
            if ms then vs = vs + 1 else ve = ve + 1 end
        end
    end
    local atStart
    if vs ~= ve then
        atStart = vs > ve
    elseif f.foldAnimTime ~= nil then
        atStart = f.foldAnimTime < 0.5
    else
        return nil, "pose de l'outil non reconnue dans l'animation"
    end
    local unfolded = safe(o.getIsUnfolded, o) ~= false
    local openAtStart = (unfolded and atStart) or (not unfolded and not atStart)
    local vals = {}
    for _, it in ipairs(order) do
        it.open = openAtStart and it.first.v or it.last.v
        it.fold = openAtStart and it.last.v or it.first.v
        it.amp = math.abs(it.fold[1] - it.open[1]) + math.abs(it.fold[2] - it.open[2]) + math.abs(it.fold[3] - it.open[3])
        -- durée d'origine du mouvement de cette pièce dans l'animation du jeu (instants en s ou en ms)
        local dur = math.abs(it.last.t - it.first.t)
        if dur < 100 then
            dur = dur * 1000
        end
        it.dur = math.max(GM.ARMS_FIELD.MIN_MOVE_MS, dur)
        if it.amp > 0.002 then
            vals[#vals + 1] = it
        end
    end
    return vals, string.format("%d rotation(s), %d translation(s) laissée(s), %d autre(s), %d de sorte non dite ; outil %s, ouvert %s de l'animation",
        #vals, nT, nOther, nGuess, unfolded and "déplié" or "replié", openAtStart and "au début" or "à la fin"), unfolded
end

-- demi-largeur de travail lue sur les zones de travail et les repères de l'outil (repère de l'outil, bras ouverts)
local function halfWidth(o, root)
    local half = 0
    local spec = o.spec_workArea
    for _, wa in ipairs(spec ~= nil and type(spec.workAreas) == "table" and spec.workAreas or {}) do
        for _, key in ipairs({ "start", "width", "height" }) do
            local n = wa[key]
            if type(n) == "number" and n ~= 0 then
                half = math.max(half, math.abs(localToLocal(n, root, 0, 0, 0)))
            end
        end
    end
    if half < 1 and o.getAIMarkers ~= nil then
        local l, r = safe(o.getAIMarkers, o)
        for _, n in ipairs({ l, r }) do
            if type(n) == "number" and n ~= 0 then
                half = math.max(half, math.abs(localToLocal(n, root, 0, 0, 0)))
            end
        end
    end
    return half
end

-- barre de contact entre deux points du repère de l'outil, collée au noeud (repère du noeud), et son fantôme
local function segment(o, root, node, a, b, side, k)
    local h = GM.ARMS.BAR ~= nil and GM.ARMS.BAR / 2 or 0.05
    local ax, ay, az = localToWorld(root, a[1], a[2], a[3])
    local bx, by, bz = localToWorld(root, b[1], b[2], b[3])
    local p1 = { worldToLocal(node, ax, ay, az) }
    local p2 = { worldToLocal(node, bx, by, bz) }
    local size = math.sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2)
    return { node = node, tool = o, side = side, seg = k, part = tostring(getName(node)),
        x0 = math.min(math.abs(a[1]), math.abs(b[1])), x1 = math.max(math.abs(a[1]), math.abs(b[1])),
        box = { c = { (p1[1] + p2[1]) / 2, (p1[2] + p2[2]) / 2, (p1[3] + p2[3]) / 2 },
            e = { math.abs(p2[1] - p1[1]) / 2 + h, math.abs(p2[2] - p1[2]) / 2 + h, math.abs(p2[3] - p1[3]) / 2 + h }, size = size },
        ghost = { c = { (a[1] + b[1]) / 2, (a[2] + b[2]) / 2, (a[3] + b[3]) / 2 },
            e = { math.abs(b[1] - a[1]) / 2 + h, math.abs(b[2] - a[2]) / 2 + h, math.abs(b[3] - a[3]) / 2 + h }, size = size } }
end

-- relevé complet d'une rampe, repliée ou dépliée (jamais en mouvement) : les rotations sont mises un instant à la
-- pose ouverte pour mesurer, puis remises. Rend { tool, root, sides, list, areas, narrow, full } ou nil + raison.
function GM.armsFieldMeasure(o, halfHint)
    local vals, info, unfolded = GM.armsFieldReadVals(o)
    if vals == nil then
        return nil, info
    end
    local root = rootOf(o)
    if root == nil then
        return nil, "outil sans noeud"
    end
    local m = { tool = o, root = root, list = {}, areas = {}, info = info,
        sides = { gauche = { vals = {}, t = 0, level = 0 }, droite = { vals = {}, t = 0, level = 0 } } }
    for _, it in ipairs(vals) do
        local rx, ry, rz = getRotation(it.node)
        it.saved = { rx, ry, rz }
    end
    for _, it in ipairs(vals) do
        setRotation(it.node, it.open[1], it.open[2], it.open[3])
    end
    local ok, err = pcall(function()
        for _, it in ipairs(vals) do
            local x, y, z = localToLocal(it.node, root, 0, 0, 0)
            it.p, it.fx, it.ft = { x, y, z }, math.abs(x), 0
            local sd = x > 0.3 and m.sides.gauche or (x < -0.3 and m.sides.droite or nil)
            if sd ~= nil then
                sd.vals[#sd.vals + 1] = it
            end
        end
        local half = math.max(tonumber(halfHint) or 0, halfWidth(o, root))
        m.full = half
        for name, sd in pairs(m.sides) do
            local sign = name == "gauche" and 1 or -1
            -- articulations : rotations de grande amplitude, du bout vers la cuve ; une pièce par articulation
            local joints = {}
            for _, it in ipairs(sd.vals) do
                if it.amp >= GM.ARMS_FIELD.JOINT_MIN_ROT then
                    joints[#joints + 1] = it
                end
            end
            sd.levels = GM.armsFieldLevels(joints, GM.ARMS_FIELD.JOINT_GAP)
            sd.reps = {}
            for k, x in ipairs(sd.levels) do
                for _, it in ipairs(joints) do
                    if math.abs(it.fx - x) <= GM.ARMS_FIELD.JOINT_GAP and (sd.reps[k] == nil or it.amp > sd.reps[k].amp + 0.01) then
                        sd.reps[k] = it
                    end
                end
            end
            sd.full = math.max(half, sd.levels[1] or 0)
            -- barres : bout -> articulation 1 -> 2 ... -> cuve
            local n = #sd.levels
            if n > 0 then
                local p1 = sd.reps[1].p
                local dir = { sign, 0, 0 }
                if n >= 2 then
                    local p2 = sd.reps[2].p
                    local d = { p1[1] - p2[1], p1[2] - p2[2], p1[3] - p2[3] }
                    if math.abs(d[1]) > 0.5 then
                        dir = { sign, d[2] / math.abs(d[1]), d[3] / math.abs(d[1]) }
                    end
                end
                local rest = math.max(0, sd.full - math.abs(p1[1]))
                local tip = { p1[1] + dir[1] * rest, p1[2] + dir[2] * rest, p1[3] + dir[3] * rest }
                if rest >= GM.ARMS.MIN_SIZE then
                    m.list[#m.list + 1] = segment(o, root, sd.reps[1].node, tip, p1, name, 1)
                end
                for k = 2, n do
                    m.list[#m.list + 1] = segment(o, root, sd.reps[k].node, sd.reps[k - 1].p, sd.reps[k].p, name, k)
                end
                -- le bout se replie-t-il vers l'avant ? par niveau de repli : à mi-repli, bout plus en avant que bras
                -- ouvert (il balaie devant la rampe)
                local tx, ty, tz = localToWorld(root, tip[1], tip[2], tip[3])
                local lt = { worldToLocal(sd.reps[1].node, tx, ty, tz) }
                sd.fwd, sd.sweep = {}, {}
                for k = 1, n do
                    for _, it in ipairs(sd.vals) do
                        if foldedAt(sd, it, k) then
                            poseVal(it, 0.5)
                        end
                    end
                    local mx, my, mz = localToWorld(sd.reps[1].node, lt[1], lt[2], lt[3])
                    local _, _, zMid = worldToLocal(root, mx, my, mz)
                    for _, it in ipairs(sd.vals) do
                        poseVal(it, 0)
                    end
                    sd.sweep[k] = (zMid or tip[3]) - tip[3]
                    sd.fwd[k] = sd.sweep[k] > 1.0
                end
                local pn = sd.reps[n].p
                local inner = { sign * math.min(GM.ARMS_FIELD.INNER_X, math.abs(pn[1])), pn[2], pn[3] }
                if math.abs(pn[1]) - math.abs(inner[1]) >= GM.ARMS.MIN_SIZE then
                    m.list[#m.list + 1] = segment(o, root, root, pn, inner, name, n + 1)
                end
            end
        end
        -- zones de travail (début, largeur, hauteur) : noeuds de chaque côté, pose ouverte
        local spec = o.spec_workArea
        local seen = {}
        for i, wa in ipairs(GM.ARMS_FIELD.NARROW and spec ~= nil and type(spec.workAreas) == "table" and spec.workAreas or {}) do
            for _, key in ipairs({ "start", "width", "height" }) do
                local nd = wa[key]
                if type(nd) == "number" and nd ~= 0 and not seen[nd] then
                    seen[nd] = true
                    local x, y, z = localToLocal(nd, root, 0, 0, 0)
                    local tx, ty, tz = getTranslation(nd)
                    m.areas[#m.areas + 1] = { node = nd, x = x, y = y, z = z, tr = { tx, ty, tz }, key = key, area = i }
                end
            end
        end
        local l, r = 0, 0
        for _, a in ipairs(m.areas) do
            l = l + (a.x > 0.3 and 1 or 0)
            r = r + (a.x < -0.3 and 1 or 0)
        end
        m.narrow = l > 0 and r > 0
    end)
    for _, it in ipairs(vals) do
        setRotation(it.node, it.saved[1], it.saved[2], it.saved[3])
        it.saved = nil
    end
    if not ok then
        return nil, "erreur " .. tostring(err)
    end
    if #m.sides.gauche.levels == 0 or #m.sides.droite.levels == 0 then
        return nil, string.format("articulations non trouvées (%d à gauche, %d à droite ; %s)", #m.sides.gauche.levels, #m.sides.droite.levels, info)
    end
    GM.armsFieldKnown[tostring(o.configFileName)] = { gauche = m.sides.gauche.levels, droite = m.sides.droite.levels, full = m.full }
    return m, info
end

-- ------------------------------------------------------------------------------------------------------------
-- Largeur réduite demandée par le plan (passage plus étroit que la rampe : entre deux îlots, vers un reste à faire)
-- ------------------------------------------------------------------------------------------------------------
GM.armsFieldKnown = {}   -- par modèle (configFileName) : { gauche = { x1, x2, ... }, droite = { ... }, full = m }
fpp.foldedAt, fpp.poseVal, fpp.moving = foldedAt, poseVal, moving -- [morceau]
