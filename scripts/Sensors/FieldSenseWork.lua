-- [morceau] Work : travail fait, bords et restes de culture. Suite de FieldSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldSense -- [morceau]
local S, GM, log, store, alive, fieldOf = fpp.S, fpp.GM, fpp.log, fpp.store, fpp.alive, fpp.fieldOf -- [morceau]
local isHarvest, cropAt = fpp.isHarvest, fpp.cropAt -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]
S.log = log

-- valeurs qui diffèrent entre deux états : liste d'indices, ou nil
local function differs(a, b)
    local d
    for i = 1, max(#a, #b) do
        if a[i] ~= b[i] then
            d = d or {}
            d[#d + 1] = i
        end
    end
    return d
end

-- ------------------------------------------------------------------------------------------------------------
-- Travail fait et bord du travail
-- ------------------------------------------------------------------------------------------------------------
local function newSide()
    return { n = 0, nOver = 0, sumOver = 0, maxOver = 0, nGap = 0, maxGap = 0, nFree = 0 }
end

local function newAgg()
    return { lines = 0, n = 0, done = 0, already = 0, miss = 0, unk = 0, g = newSide(), d = newSide() }
end

local function newWork()
    return { pend = {}, rel = {}, nRel = 0, todo = {}, done = {}, nTodo = 0, nDone = 0, row = newAgg(), job = newAgg(), acc = 0, tickAcc = 0,
        bad = 0, blind = 0, cropLines = 0 }
end

local function workOf(io)
    local w = io.fsWork
    if w == nil then
        w = newWork()
        io.fsWork = w
    end
    return w
end

-- état réduit aux couches que l'outil change (texte)
local function reduce(rel, v)
    local t = {}
    for i = 1, #v do
        if rel[i] then
            t[#t + 1] = tostring(v[i])
        end
    end
    return table.concat(t, ":")
end

local function relChanged(rel, a, b)
    for i = 1, max(#a, #b) do
        if rel[i] and a[i] ~= b[i] then
            return true
        end
    end
    return false
end

local function learn(w, key, k)
    local set = w[key]
    if set[k] == nil then
        local nKey = key == "todo" and "nTodo" or "nDone"
        if w[nKey] >= S.LEARN_MAX then
            return
        end
        w[nKey] = w[nKey] + 1
        set[k] = 0
    end
    set[k] = set[k] + 1
end

-- « T » à faire, « D » fait, « U » inconnu, d'après les états appris
local function classOf(w, v)
    if w.nRel == 0 then
        return "U"
    end
    local k = reduce(w.rel, v)
    local d, t = w.done[k], w.todo[k]
    if d ~= nil and t == nil then
        return "D"
    end
    if t ~= nil and d == nil then
        return "T"
    end
    return "U"
end

-- place des outils le long du cap, depuis le point de l'outil : le plus en avant, le plus en arrière (m)
local function extent(io, x, z, ux, uz)
    local sMax, sMin
    local function take(n)
        if n ~= nil and alive(n) then
            local px, _, pz = getWorldTranslation(n)
            local s = (px - x) * ux + (pz - z) * uz
            sMax = (sMax == nil or s > sMax) and s or sMax
            sMin = (sMin == nil or s < sMin) and s or sMin
        end
    end
    for _, t in ipairs(type(io.tools) == "table" and io.tools or {}) do
        if type(t) == "table" and t.getAIMarkers ~= nil then
            local ok, l, r, b = pcall(t.getAIMarkers, t)
            if ok then
                take(l)
                take(r)
                take(b)
            end
        end
    end
    if sMax == nil then
        local len = type(io.geo) == "table" and tonumber(io.geo.toolLen) or 2
        return 0.5, -len - 0.5
    end
    return sMax, sMin
end

local function layLine(io, w, x, z, ux, uz, half, harvest)
    local sMax, sMin = extent(io, x, z, ux, uz)
    local a = sMax + S.WORK_AHEAD
    local cx, cz = x + ux * a, z + uz * a
    local lx, lz = uz, -ux
    local probes = {}
    local function add(s, side)
        local px, pz = cx + lx * s, cz + lz * s
        local q = { x = px, z = pz, side = side, b = S.read(px, pz) }
        if harvest then
            q.cb = cropAt(px, pz)
        end
        probes[#probes + 1] = q
    end
    local n = S.WORK_N
    for i = 1, n do
        add(-half + (i - 0.5) * 2 * half / n, "c")
    end
    local k = floor(S.EDGE_HALF / S.EDGE_STEP + 0.5)
    for i = -k, k do
        add(half + i * S.EDGE_STEP, "g")
        add(-half - i * S.EDGE_STEP, "d")
    end
    w.pend[#w.pend + 1] = { cx = cx, cz = cz, probes = probes, mid = (sMax + sMin) / 2, rear = sMin, trav = 0 }
end

-- bord du travail d'un côté de l'outil, d'après les sondes serrées lues AVANT le passage : « recouvrement » (cm
-- de l'outil sur du déjà fait), « manque » (cm restés à faire entre l'outil et le déjà fait, relus APRÈS), « libre »
-- (rien de fait de ce côté), ou nil (illisible)
local function sideEdge(w, probes, side, half, cropLine)
    local list = {}
    for _, q in ipairs(probes) do
        if q.side == side and q.o ~= nil then
            local e = side == "g" and (q.o - half) or (-q.o - half)
            local c
            if cropLine then
                c = (q.cb == true and "T") or (q.cb == false and "D") or "U"
            else
                c = classOf(w, q.b)
            end
            list[#list + 1] = { e = e, c = c, q = q }
        end
    end
    if #list < 5 then
        return nil
    end
    table.sort(list, function(a, b) return a.e > b.e end) -- du dehors vers le dedans
    if list[1].c == "T" and list[2].c == "T" then
        return { kind = "libre", cm = 0 }
    end
    if list[1].c ~= "D" then
        return nil
    end
    local edge
    for i = 2, #list do
        if list[i].c == "T" then
            edge = (list[i - 1].e + list[i].e) / 2
            break
        elseif list[i].c ~= "D" then
            return nil
        end
    end
    if edge == nil then
        -- fait sur toute la fenêtre : recouvrement d'au moins la fenêtre
        return { kind = "recouvrement", cm = floor(-list[#list].e * 100 + 0.5), more = true }
    end
    if edge <= 0 then
        return { kind = "recouvrement", cm = floor(-edge * 100 + 0.5) }
    end
    -- bord du déjà fait en dehors de l'outil : bande restée à faire, comptée sur les sondes relues inchangées
    local left = 0
    for _, it in ipairs(list) do
        if it.e > 0 and it.e < edge then
            local q = it.q
            local same
            if cropLine then
                same = q.ca == true
            else
                same = q.a ~= nil and not relChanged(w.rel, q.b, q.a)
            end
            if same then
                left = left + 1
            end
        end
    end
    return { kind = "manque", cm = floor(left * S.EDGE_STEP * 100 + 0.5) }
end

local function addSide(a, e)
    if e == nil then
        return
    end
    a.n = a.n + 1
    if e.kind == "recouvrement" then
        a.nOver, a.sumOver, a.maxOver = a.nOver + 1, a.sumOver + e.cm, max(a.maxOver, e.cm)
    elseif e.kind == "manque" then
        if e.cm > 0 then
            a.nGap, a.maxGap = a.nGap + 1, max(a.maxGap, e.cm)
        else
            a.nOver = a.nOver + 1
        end
    else
        a.nFree = a.nFree + 1
    end
end

local function sideText(a)
    if a.n == 0 then
        return "pas de mesure"
    end
    local t = {}
    if a.nOver > 0 then
        t[#t + 1] = string.format("recouvrement moyen %d cm, au plus %d (%d mesures)", floor(a.sumOver / a.nOver + 0.5), a.maxOver, a.nOver)
    end
    if a.nGap > 0 then
        t[#t + 1] = string.format("manque au plus %d cm (%d fois)", a.maxGap, a.nGap)
    end
    if #t == 0 then
        return "rien de fait de ce côté"
    end
    return table.concat(t, ", ")
end

local function pct(a, n)
    return n > 0 and floor(a * 100 / n + 0.5) or 0
end

local function aggText(a)
    return string.format("%d lignes de sondes : travail fait %d %%, déjà fait %d %%, manque %d %%, non classé %d %% ; bord gauche : %s ; bord droit : %s",
        a.lines, pct(a.done, a.n), pct(a.already, a.n), pct(a.miss, a.n), pct(a.unk, a.n), sideText(a.g), sideText(a.d))
end

-- ligne relue : apprentissage, comptes du rang et du champ, bords, alerte
local function closeLine(io, w, p, half, harvest)
    local cropLine = false
    for _, q in ipairs(p.probes) do
        q.a = S.read(q.x, q.z)
        if harvest then
            q.ca = cropAt(q.x, q.z)
            cropLine = cropLine or q.cb == true
        end
        q.under = q.o ~= nil and abs(q.o) <= half - S.WORK_IN
        q.diff = differs(q.b, q.a)
    end
    -- apprentissage : ligne où la plupart des sondes sous l'outil ont changé
    local nU, nC, per = 0, 0, {}
    for _, q in ipairs(p.probes) do
        if q.under then
            nU = nU + 1
            if q.diff ~= nil then
                nC = nC + 1
                for _, i in ipairs(q.diff) do
                    per[i] = (per[i] or 0) + 1
                end
            end
        end
    end
    if nU >= S.LEARN_MIN and nC >= nU * S.LEARN_PART then
        local grew = {}
        for i, c in pairs(per) do
            if c >= nC * S.LEARN_CH and not w.rel[i] then
                w.rel[i] = true
                w.nRel = w.nRel + 1
                grew[#grew + 1] = i
            end
        end
        if #grew > 0 then
            table.sort(grew)
            local names = {}
            for _, i in ipairs(grew) do
                names[#names + 1] = S.valueName(i)
            end
            w.todo, w.done, w.nTodo, w.nDone = {}, {}, 0, 0
            log("%s : travail fait : l'outil change %s (appris sur %d sondes sur %d)%s", io:name(), table.concat(names, ", "), nC, nU,
                S.cell ~= nil and string.format(" ; maille de la carte du sol %.2f m", S.cell) or "")
        end
        for _, q in ipairs(p.probes) do
            if q.under and relChanged(w.rel, q.b, q.a) then
                learn(w, "todo", reduce(w.rel, q.b))
                learn(w, "done", reduce(w.rel, q.a))
            end
        end
    end
    if cropLine then
        w.cropLines = w.cropLines + 1
    end
    if not cropLine and w.nRel == 0 then
        -- rien d'appris : pas de compte ; une ligne au journal quand cela dure
        w.blind = w.blind + S.WORK_STEP
        if w.blind >= S.BLIND_M and not w.blindLogged then
            w.blindLogged = true
            log("%s : travail fait : l'outil ne change rien de ce que le capteur lit (culture, état, tas au sol, %d couches du sol) sur %d m : pas de mesure pour cet outil",
                io:name(), S.ch ~= nil and #S.ch or 0, floor(w.blind))
        end
        return
    end
    local st = { n = 0, done = 0, already = 0, miss = 0, unk = 0 }
    for _, q in ipairs(p.probes) do
        if q.under then
            local c
            if cropLine and q.cb ~= nil then
                c = (not q.cb and "already") or (q.ca == true and "miss") or "done"
            elseif w.nRel > 0 and relChanged(w.rel, q.b, q.a) then
                c = "done"
            else
                local k = classOf(w, q.b)
                c = (k == "D" and "already") or (k == "T" and "miss") or "unk"
            end
            st.n = st.n + 1
            st[c] = st[c] + 1
        end
    end
    st.left = sideEdge(w, p.probes, "g", half, cropLine)
    st.right = sideEdge(w, p.probes, "d", half, cropLine)
    st.at = g_time or 0
    io.fsWorkLast = st
    if GM.sensorDebug ~= nil and GM.sensorDebug() then
        local function side(e)
            return e == nil and "pas de mesure" or (e.kind == "libre" and "rien de fait" or string.format("%s %d cm", e.kind, e.cm))
        end
        print(string.format("[FP-Capteur] %s : ligne de sondes : %d sous l'outil, %d faites, %d déjà faites, %d manquées, %d non classées ; bord gauche : %s ; bord droit : %s",
            io:name(), st.n, st.done, st.already, st.miss, st.unk, side(st.left), side(st.right)))
    end
    for _, a in ipairs({ w.row, w.job }) do
        a.lines = a.lines + 1
        a.n, a.done, a.already, a.miss, a.unk = a.n + st.n, a.done + st.done, a.already + st.already, a.miss + st.miss, a.unk + st.unk
        addSide(a.g, st.left)
        addSide(a.d, st.right)
    end
    -- alerte : outil baissé, sol resté « à faire »
    if st.n >= S.LEARN_MIN and st.done == 0 and st.miss >= st.n * S.LEARN_PART then
        w.bad = w.bad + 1
        if w.bad == S.BAD_LINES then
            w.badLogged = true
            log("%s : travail fait : outil baissé mais le travail ne se fait pas (%d sondes sur %d restées à faire, %d lignes de suite, %.0f m)",
                io:name(), st.miss, st.n, w.bad, w.bad * S.WORK_STEP)
        end
    elseif st.done > 0 then
        if w.badLogged then
            log("%s : travail fait : le travail reprend après %d lignes sans travail", io:name(), w.bad)
        end
        w.bad, w.badLogged = 0, false
    end
end

-- lignes en attente : passage de l'outil (place de chaque sonde sous l'outil), relecture derrière lui
local function passLines(io, w, x, z, ux, uz, half, harvest, moved)
    local lx, lz = uz, -ux
    local i = 1
    while i <= #w.pend do
        local p = w.pend[i]
        local d = (p.cx - x) * ux + (p.cz - z) * uz
        p.trav = p.trav + moved
        if not p.crossed and d <= p.mid then
            p.crossed = true
            for _, q in ipairs(p.probes) do
                q.o = (q.x - x) * lx + (q.z - z) * lz
            end
        end
        if p.crossed and d <= p.rear - S.WORK_BEHIND then
            table.remove(w.pend, i)
            closeLine(io, w, p, half, harvest)
        elseif p.trav > S.WORK_KEEP then
            table.remove(w.pend, i)
        else
            i = i + 1
        end
    end
end

-- l'outil ne travaille plus (levé, manœuvre, recul) : les lignes déjà derrière lui sont relues, les autres oubliées
local function dropLines(io, w, half, harvest)
    local x, z, ux, uz = io:toolPose()
    local pend = w.pend
    w.pend = {}
    if x == nil then
        return
    end
    for _, p in ipairs(pend) do
        local d = (p.cx - x) * ux + (p.cz - z) * uz
        if p.crossed and d <= p.rear - 0.3 then
            closeLine(io, w, p, half, harvest)
        end
    end
end

local function rowLine(io, w, st)
    local a = w.row
    if a.lines > 0 then
        log("%s : rang %s : %s", io:name(), tostring(type(st) == "table" and st.row or "?"), aggText(a))
    end
    w.row = newAgg()
end

function S.workTick(io, f, task, ds, frac, forward, man, low)
    local w = workOf(io)
    if task ~= nil and task.lastRow ~= w.rowRef then
        rowLine(io, w, task.lastRow)
        w.rowRef = task.lastRow
    end
    local half = type(io.geo) == "table" and tonumber(io.geo.width) ~= nil and io.geo.width / 2 or nil
    if half == nil or half < 0.3 then
        return
    end
    local harvest = isHarvest(io)
    if not (low and not man and forward == true) then
        if #w.pend > 0 then
            dropLines(io, w, half, harvest)
        end
        w.acc, w.tickAcc, w.tx = 0, 0, nil
        return
    end
    local x, z, ux, uz = io:toolPose()
    if x == nil or ux == nil then
        return
    end
    local moved = w.tx ~= nil and sqrt((x - w.tx) ^ 2 + (z - w.tz) ^ 2) or 0
    if moved > S.JUMP then
        moved, w.pend = 0, {}
    end
    w.tx, w.tz = x, z
    w.acc, w.tickAcc = w.acc + moved, w.tickAcc + moved
    if w.tickAcc >= S.WORK_TICK then
        passLines(io, w, x, z, ux, uz, half, harvest, w.tickAcc)
        w.tickAcc = 0
    end
    if w.acc >= S.WORK_STEP and abs(frac or 0) <= S.WORK_STRAIGHT and #w.pend < S.WORK_MAX then
        w.acc = 0
        layLine(io, w, x, z, ux, uz, half, harvest)
    end
end

-- Lecture. Dernière ligne relue : { n (sondes sous l'outil), done, already, miss, unk, left, right (bords : kind
-- « recouvrement », « manque » ou « libre », cm), at }, puis comptes du rang en cours et du champ (mêmes noms + lines)
function GM:workDone()
    local w = self.fsWork
    if w == nil then
        return nil
    end
    return self.fsWorkLast, w.row, w.job
end

-- état du sol en (x, z) pour l'outil de cette machine : « fait », « à faire » ou « inconnu »
function S.stateAt(io, x, z)
    if isHarvest(io) and cropAt(x, z) == true then
        return "à faire"
    end
    local w = io.fsWork
    if w == nil or w.nRel == 0 then
        return "inconnu"
    end
    local c = classOf(w, S.read(x, z))
    return (c == "T" and "à faire") or (c == "D" and "fait") or "inconnu"
end

-- bord du travail devant l'outil, à la demande, pour tous les outils : mêmes entrées et même réponse que GM:cropEdge
-- ((x, z) milieu de l'outil, (hx, hz) cap, half demi-largeur de travail, ahead m devant). Récolte d'une culture
-- debout : GM:cropEdge. Autres outils : états appris pendant le travail ; nil tant que rien n'est appris
function GM:workEdge(x, z, hx, hz, half, ahead)
    if half == nil then
        return nil
    end
    local w = self.fsWork
    if isHarvest(self) and self.cropEdge ~= nil then
        local r = self:cropEdge(x, z, hx, hz, half, ahead)
        if r ~= nil and (r.ok or r.cover > 0 or w == nil or w.nRel == 0) then
            return r
        end
    end
    if w == nil or w.nRel == 0 then
        return nil
    end
    local cx, cz = x + hx * (ahead or 2), z + hz * (ahead or 2)
    local lx, lz = hz, -hx
    local step = S.EDGE_STEP
    local from, to = -half - S.EDGE_EXTRA, half + S.EDGE_EXTRA
    local prev, edges, nIn, nTodo, known = nil, {}, 0, 0, 0
    local s = from
    while s <= to + 1e-6 do
        local c = classOf(w, S.read(cx + lx * s, cz + lz * s))
        local todo = prev
        if c ~= "U" then
            todo = c == "T"
            known = known + 1
        end
        if s >= -half and s <= half then
            nIn = nIn + 1
            if todo then
                nTodo = nTodo + 1
            end
        end
        if prev ~= nil and todo ~= nil and todo ~= prev then
            edges[#edges + 1] = { s = s - step / 2, into = todo and "gauche" or "droite" }
        end
        prev = todo
        s = s + step
    end
    if known == 0 then
        return nil
    end
    local shift, best = nil, nil
    for _, e in ipairs(edges) do
        local target = e.into == "gauche" and -half or half
        local d = e.s - target
        if best == nil or abs(d) < best then
            best, shift = abs(d), d
        end
    end
    return { ok = shift ~= nil, cover = nIn > 0 and nTodo / nIn or 0, edges = edges, shift = shift }
end

-- ------------------------------------------------------------------------------------------------------------
-- Carte des manques en fin de champ
-- ------------------------------------------------------------------------------------------------------------
-- croisements des contours avec la ligne z (triés) : dedans = nombre impair à gauche du point
local function crossings(polys, z)
    local xs = {}
    for _, poly in ipairs(polys) do
        local n = #poly
        local j = n
        for i = 1, n do
            local a, b = poly[i], poly[j]
            if (a.z > z) ~= (b.z > z) then
                xs[#xs + 1] = a.x + (z - a.z) * (b.x - a.x) / (b.z - a.z)
            end
            j = i
        end
    end
    table.sort(xs)
    return xs
end

local function inXs(xs, x, e)
    local c = false
    for i = 1, #xs do
        if abs(xs[i] - x) < e then
            return false
        end
        if xs[i] < x then
            c = not c
        else
            break
        end
    end
    return c
end

-- plaques de points voisins restés à faire : { n, x, z (milieu), area }, les plus grandes d'abord
local function patches(job)
    local cells, list = job.todo, {}
    local seen = {}
    for key, c in pairs(cells) do
        if not seen[key] then
            local stack, n, sx, sz = { c }, 0, 0, 0
            seen[key] = true
            while #stack > 0 do
                local cur = table.remove(stack)
                n, sx, sz = n + 1, sx + cur.x, sz + cur.z
                for _, o in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
                    local k2 = (cur.ix + o[1]) .. ":" .. (cur.iz + o[2])
                    if cells[k2] ~= nil and not seen[k2] then
                        seen[k2] = true
                        stack[#stack + 1] = cells[k2]
                    end
                end
            end
            if n >= S.MISS_MIN then
                list[#list + 1] = { n = n, x = sx / n, z = sz / n, area = n * job.step * job.step }
            end
        end
    end
    table.sort(list, function(a, b)
        if a.n ~= b.n then
            return a.n > b.n
        end
        return a.x < b.x
    end)
    return list
end

local function missFinish(job)
    job.finished = true
    local list = patches(job)
    local inPatch = 0
    for _, p in ipairs(list) do
        inPatch = inPatch + p.n
    end
    local keep = {}
    for i = 1, min(#list, S.MISS_KEEP) do
        keep[i] = list[i]
    end
    local res = { at = g_time or 0, step = job.step, cells = job.n, todo = job.nTodo, unknown = job.nUnk,
        todoPct = job.n > 0 and job.nTodo * 100 / job.n or 0, unknownPct = job.n > 0 and job.nUnk * 100 / job.n or 0,
        patches = keep, patchCount = #list, patchArea = inPatch * job.step * job.step }
    local st = store(job.vehicle)
    if st ~= nil then
        st.miss = res
    end
    local t = {}
    for i = 1, min(#keep, 3) do
        t[i] = string.format("%.0f m² vers (%.0f, %.0f)", keep[i].area, keep[i].x, keep[i].z)
    end
    log("%s : fin de champ : %d points lus (un tous les %.1f m), resté à faire %.1f %%, non classé %.1f %%, %d plaque(s) de %d points ou plus%s",
        job.name, job.n, job.step, res.todoPct, res.unknownPct, #list, S.MISS_MIN, #t > 0 and (" : " .. table.concat(t, ", ")) or "")
    if job.onDone ~= nil then
        pcall(job.onDone, res)
    end
    return res
end

-- lit au plus « budget » points de la grille ; true quand la grille est finie
local function missStep(job, budget)
    local e = S.MISS_EDGE
    while budget > 0 do
        if job.iz > job.nz then
            return true
        end
        local z = job.z0 + (job.iz - 0.5) * job.step
        if job.rowIz ~= job.iz then
            job.rowIz = job.iz
            job.xs, job.xsA, job.xsB = crossings(job.polys, z), crossings(job.polys, z - e), crossings(job.polys, z + e)
            job.ix = 1
        end
        while job.ix <= job.nx and budget > 0 do
            local x = job.x0 + (job.ix - 0.5) * job.step
            if inXs(job.xs, x, e) and inXs(job.xsA, x, 0) and inXs(job.xsB, x, 0) then
                budget = budget - 1
                local c = job.classify(x, z)
                job.n = job.n + 1
                if c == "T" then
                    job.nTodo = job.nTodo + 1
                    job.todo[job.ix .. ":" .. job.iz] = { ix = job.ix, iz = job.iz, x = x, z = z }
                elseif c ~= "D" then
                    job.nUnk = job.nUnk + 1
                end
            end
            job.ix = job.ix + 1
        end
        if job.ix > job.nx then
            job.iz = job.iz + 1
        end
    end
    return job.iz > job.nz
end

-- lance la carte des manques du champ de cette machine (étalée sur plusieurs images) ; onDone(résultat) facultatif.
-- Renvoie false quand rien ne peut être classé (aucun état appris et pas de récolte de culture debout)
function S.missStart(io, onDone)
    local field = fieldOf(io)
    if field == nil then
        return false
    end
    local w = io.fsWork
    local classify
    if isHarvest(io) and (w == nil or w.cropLines > 0 or w.nRel == 0) and FPPlanBorder ~= nil and FPPlanBorder.hasCrop ~= nil then
        classify = function(x, z)
            return cropAt(x, z) == true and "T" or "D"
        end
    elseif w ~= nil and w.nRel > 0 then
        classify = function(x, z)
            return classOf(w, S.read(x, z))
        end
    else
        return false
    end
    local polys = { field }
    local isl = type(io.opts) == "table" and io.opts.islands or nil
    for _, it in ipairs(type(isl) == "table" and isl or {}) do
        local p = type(it) == "table" and (it.poly or it) or nil
        if type(p) == "table" and #p >= 3 and type(p[1]) == "table" and p[1].x ~= nil then
            polys[#polys + 1] = p
        end
    end
    local x0, x1, z0, z1 = math.huge, -math.huge, math.huge, -math.huge
    for _, p in ipairs(field) do
        x0, x1, z0, z1 = min(x0, p.x), max(x1, p.x), min(z0, p.z), max(z1, p.z)
    end
    local step = max(S.MISS_STEP, sqrt(max(1, (x1 - x0) * (z1 - z0)) / S.MISS_MAX))
    local job = { vehicle = io.vehicle, name = io:name(), polys = polys, classify = classify, onDone = onDone, step = step, x0 = x0, z0 = z0,
        nx = max(1, floor((x1 - x0) / step + 0.5)), nz = max(1, floor((z1 - z0) / step + 0.5)), ix = 1, iz = 1, n = 0, nTodo = 0, nUnk = 0,
        todo = {} }
    local st = store(io.vehicle)
    if st ~= nil then
        if st.missJob ~= nil then
            st.missJob.cancelled = true
        end
        st.missJob = job
    end
    local mission = g_currentMission
    if mission == nil or mission.addUpdateable == nil or mission.removeUpdateable == nil then
        missStep(job, math.huge)
        missFinish(job)
        return true
    end
    job.update = function(self)
        local ok, done = true, true
        if not self.cancelled then
            ok, done = pcall(missStep, self, S.MISS_FRAME)
        end
        if not ok or done then
            mission:removeUpdateable(self)
            if ok and not self.cancelled then
                pcall(missFinish, self)
            end
        end
    end
    mission:addUpdateable(job)
    return true
end

-- Lecture. Dernière carte des manques de ce véhicule : { at, step, cells, todo, unknown, todoPct, unknownPct,
-- patches = { { n, x, z, area } }, patchCount, patchArea } ; nil tant qu'aucune n'est finie
function S.missMap(vehicle)
    local st = store(vehicle)
    return st ~= nil and st.miss or nil
end
fpp.aggText, fpp.dropLines, fpp.rowLine = aggText, dropLines, rowLine -- [morceau]
