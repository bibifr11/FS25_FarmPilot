-- [morceau] Extract : extraction des andains. Suite de WindrowScan.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowScan = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowScan -- [morceau]
local log, unit, dist, smoothLine, resample, rotateClosed = fpp.log, fpp.unit, fpp.dist, fpp.smoothLine, fpp.resample, fpp.rotateClosed -- [morceau]
local lineLength, acosDeg, Scan = fpp.lineLength, fpp.acosDeg, fpp.Scan -- [morceau]
local floor, ceil, sqrt, min, max, huge = math.floor, math.ceil, math.sqrt, math.min, math.max, math.huge -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Extraction : squelette, graphe, andains
-- ------------------------------------------------------------------------------------------------------------
function Scan:extract()
    local W, s = self.W, self.step
    local fg = self.fg
    local OFF = { -W, -W + 1, 1, W + 1, W, W - 1, -1, -W - 1 }   -- 8 voisins, dans l'ordre du tour
    local OFF4 = { -W, 1, W, -1 }
    local keys = self.keys
    table.sort(keys)
    self.cells = #keys

    -- 1) trous d'une case (le long ou en travers)
    local added, addList = {}, {}
    for idx, k in ipairs(keys) do
        for _, d in ipairs(OFF4) do
            local c = k + d
            if not fg[c] and not added[c] and ((fg[c - 1] and fg[c + 1]) or (fg[c - W] and fg[c + W])) then
                added[c] = true
                addList[#addList + 1] = c
            end
        end
        if idx % 128 == 0 then
            self:work(128)
        end
    end
    for _, c in ipairs(addList) do
        fg[c] = true
        keys[#keys + 1] = c
    end
    table.sort(keys)

    -- 2) amincissement : on enlève, côté par côté, les cases de bord dont le retrait ne coupe rien (nombre de
    --    connexité de Yokoi = 1), sauf les bouts (un seul voisin)
    local sk, list = {}, {}
    for i, k in ipairs(keys) do
        sk[k] = true
        list[i] = k
    end
    local function removable(k)
        local n1 = sk[k - W] and 1 or 0
        local n2 = sk[k - W + 1] and 1 or 0
        local n3 = sk[k + 1] and 1 or 0
        local n4 = sk[k + W + 1] and 1 or 0
        local n5 = sk[k + W] and 1 or 0
        local n6 = sk[k + W - 1] and 1 or 0
        local n7 = sk[k - 1] and 1 or 0
        local n8 = sk[k - W - 1] and 1 or 0
        if n1 + n2 + n3 + n4 + n5 + n6 + n7 + n8 < 2 then
            return false
        end
        local c1, c2, c3, c4, c5, c6, c7, c8 = 1 - n1, 1 - n2, 1 - n3, 1 - n4, 1 - n5, 1 - n6, 1 - n7, 1 - n8
        return (c1 - c1 * c2 * c3) + (c3 - c3 * c4 * c5) + (c5 - c5 * c6 * c7) + (c7 - c7 * c8 * c1) == 1
    end
    local changed = true
    while changed do
        changed = false
        for _, d in ipairs(OFF4) do
            local cand = {}
            for idx, k in ipairs(list) do
                if sk[k] and not sk[k + d] then
                    cand[#cand + 1] = k
                end
                if idx % 256 == 0 then
                    self:work(64)
                end
            end
            for idx, k in ipairs(cand) do
                if removable(k) then
                    sk[k] = nil
                    changed = true
                end
                if idx % 128 == 0 then
                    self:work(128)
                end
            end
        end
        local nl = {}
        for _, k in ipairs(list) do
            if sk[k] then
                nl[#nl + 1] = k
            end
        end
        list = nl
    end

    -- 3) graphe : nœuds = bouts (1 voisin) et croisements (3 voisins ou plus, cases voisines réunies) ; arêtes =
    --    chaînes de cases entre deux nœuds ; boucles sans nœud à part
    local deg = {}
    for idx, k in ipairs(list) do
        local c = 0
        for _, d in ipairs(OFF) do
            if sk[k + d] then
                c = c + 1
            end
        end
        deg[k] = c
        if idx % 128 == 0 then
            self:work(128)
        end
    end
    local nodes, nodeOf = {}, {}
    for _, k in ipairs(list) do
        if nodeOf[k] == nil and (deg[k] >= 3 or deg[k] == 1) then
            local node = { id = #nodes + 1, px = { k }, deg = 0 }
            nodes[#nodes + 1] = node
            nodeOf[k] = node
            if deg[k] >= 3 then
                local stack = { k }
                while #stack > 0 do
                    local p = table.remove(stack)
                    for _, d in ipairs(OFF) do
                        local q = p + d
                        if sk[q] and deg[q] >= 3 and nodeOf[q] == nil then
                            nodeOf[q] = node
                            node.px[#node.px + 1] = q
                            stack[#stack + 1] = q
                        end
                    end
                end
            end
            local sx, sz = 0, 0
            for _, p in ipairs(node.px) do
                local x, z = self:center(p)
                sx, sz = sx + x, sz + z
            end
            node.x, node.z = sx / #node.px, sz / #node.px
        end
    end
    local edges, visited, direct = {}, {}, {}
    local function addEdge(a, b, px, ring)
        local e = { id = #edges + 1, a = a, b = b, px = px, ring = ring, alive = true }
        edges[#edges + 1] = e
        return e
    end
    for _, node in ipairs(nodes) do
        for _, p in ipairs(node.px) do
            for _, d in ipairs(OFF) do
                local q = p + d
                if sk[q] then
                    local other = nodeOf[q]
                    if other ~= nil then
                        if other ~= node then
                            local key = min(node.id, other.id) * 1000000 + max(node.id, other.id)
                            if not direct[key] then
                                direct[key] = true
                                addEdge(node, other, {})
                            end
                        end
                    elseif not visited[q] then
                        local chain = { q }
                        visited[q] = true
                        local prev, cur, stop = p, q, nil
                        while true do
                            local nxt = nil
                            for _, d2 in ipairs(OFF) do
                                local r = cur + d2
                                if sk[r] and r ~= prev then
                                    nxt = r
                                    break
                                end
                            end
                            if nxt == nil then
                                break
                            end
                            if nodeOf[nxt] ~= nil then
                                stop = nodeOf[nxt]
                                break
                            end
                            if visited[nxt] then
                                break
                            end
                            visited[nxt] = true
                            chain[#chain + 1] = nxt
                            prev, cur = cur, nxt
                        end
                        if stop ~= nil then
                            addEdge(node, stop, chain)
                        end
                        self:work(#chain)
                    end
                end
            end
        end
    end
    for _, k in ipairs(list) do
        if deg[k] == 2 and nodeOf[k] == nil and not visited[k] then
            visited[k] = true
            local chain = { k }
            local first = nil
            for _, d in ipairs(OFF) do
                if sk[k + d] then
                    first = k + d
                    break
                end
            end
            local prev, cur = k, first
            while cur ~= nil and cur ~= k and not visited[cur] and nodeOf[cur] == nil do
                visited[cur] = true
                chain[#chain + 1] = cur
                local nxt = nil
                for _, d in ipairs(OFF) do
                    local r = cur + d
                    if sk[r] and r ~= prev then
                        nxt = r
                        break
                    end
                end
                prev, cur = cur, nxt
            end
            if cur == k and #chain >= 3 then
                addEdge(nil, nil, chain, true)
            end
            self:work(#chain)
        end
    end
    for _, e in ipairs(edges) do
        local pts, inner = {}, {}
        if e.a ~= nil then
            pts[1] = { e.a.x, e.a.z }
        end
        for _, k in ipairs(e.px) do
            local x, z = self:center(k)
            pts[#pts + 1] = { x, z }
            inner[#inner + 1] = { x, z }
        end
        if e.b ~= nil then
            pts[#pts + 1] = { e.b.x, e.b.z }
        end
        e.pts, e.inner = pts, inner
        local L = 0
        for i = 2, #pts do
            L = L + dist(pts[i - 1], pts[i])
        end
        if e.ring and #pts > 1 then
            L = L + dist(pts[#pts], pts[1])
        end
        e.len = L
        if not e.ring then
            e.a.deg = e.a.deg + 1
            e.b.deg = e.b.deg + 1
        end
    end
    self:work(#edges * 4)

    -- 4) nettoyage : bavures (branche courte vers un bout libre depuis un croisement), petites boucles, doublons
    local function kill(e)
        e.alive = false
        e.a.deg = e.a.deg - 1
        e.b.deg = e.b.deg - 1
    end
    local spur, loopMin = ADWindrowScan.SPUR, ADWindrowScan.LOOP_MIN
    for _ = 1, 3 do
        local removed = false
        local cand = {}
        for _, e in ipairs(edges) do
            if e.alive and not e.ring then
                if e.a == e.b then
                    if e.len < loopMin then
                        kill(e)
                        removed = true
                    end
                elseif e.len < spur and (e.a.deg == 1 or e.b.deg == 1) then
                    cand[#cand + 1] = e
                end
            end
        end
        table.sort(cand, function(a, b)
            if a.len ~= b.len then
                return a.len < b.len
            end
            return a.id < b.id
        end)
        for _, e in ipairs(cand) do
            if e.alive and ((e.a.deg == 1 and e.b.deg >= 3) or (e.b.deg == 1 and e.a.deg >= 3)) then
                kill(e)
                removed = true
            end
        end
        local seen = {}
        for _, e in ipairs(edges) do
            if e.alive and not e.ring and e.a ~= e.b then
                local key = min(e.a.id, e.b.id) * 1000000 + max(e.a.id, e.b.id)
                local o = seen[key]
                if o ~= nil and max(o.len, e.len) < loopMin then
                    if e.len > o.len then
                        kill(e)
                    else
                        kill(o)
                        seen[key] = e
                    end
                    removed = true
                elseif o == nil then
                    seen[key] = e
                end
            end
        end
        self:work(#edges * 2)
        if not removed then
            break
        end
    end

    -- 5) aux croisements : les deux branches qui se suivent le mieux vont ensemble
    local dirDist = ADWindrowScan.DIR_DIST
    local function portDir(port)
        local pts = port.edge.pts
        local n = #pts
        local i0, i1, st = 1, n, 1
        if port.side == 2 then
            i0, i1, st = n, 1, -1
        end
        local x0, z0 = pts[i0][1], pts[i0][2]
        local fx, fz = pts[i1][1], pts[i1][2]
        for i = i0 + st, i1, st do
            local dx, dz = pts[i][1] - x0, pts[i][2] - z0
            if dx * dx + dz * dz >= dirDist * dirDist then
                fx, fz = pts[i][1], pts[i][2]
                break
            end
        end
        -- (17/11) branche assez longue : sens pris de DIR_NEAR à DIR_FAR m du croisement (pas le coude du squelette)
        local nearP, farP = nil, nil
        local dn, df = ADWindrowScan.DIR_NEAR, ADWindrowScan.DIR_FAR
        for i = i0 + st, i1, st do
            local dx, dz = pts[i][1] - x0, pts[i][2] - z0
            local d2 = dx * dx + dz * dz
            if nearP == nil and d2 >= dn * dn then
                nearP = pts[i]
            end
            if d2 >= df * df then
                farP = pts[i]
                break
            end
        end
        if nearP ~= nil and farP ~= nil then
            local ux, uz = unit(farP[1] - nearP[1], farP[2] - nearP[2])
            if ux ~= nil then
                return ux, uz
            end
        end
        local ux, uz = unit(fx - x0, fz - z0)
        return ux or 0, uz or 0
    end
    for _, node in ipairs(nodes) do
        node.ports = {}
    end
    for _, e in ipairs(edges) do
        if e.alive and not e.ring then
            e.port = { { edge = e, side = 1, node = e.a }, { edge = e, side = 2, node = e.b } }
            e.a.ports[#e.a.ports + 1] = e.port[1]
            e.b.ports[#e.b.ports + 1] = e.port[2]
        end
    end
    for _, node in ipairs(nodes) do
        local P = node.ports
        if #P >= 2 then
            local limit = #P == 2 and ADWindrowScan.MAX_TURN_2 or ADWindrowScan.MAX_TURN
            for _, p in ipairs(P) do
                p.dx, p.dz = portDir(p)
            end
            local cand = {}
            for i = 1, #P - 1 do
                for j = i + 1, #P do
                    local dev = acosDeg(-(P[i].dx * P[j].dx + P[i].dz * P[j].dz))
                    if dev <= limit then
                        cand[#cand + 1] = { i, j, dev }
                    end
                end
            end
            table.sort(cand, function(a, b)
                if a[3] ~= b[3] then
                    return a[3] < b[3]
                end
                if a[1] ~= b[1] then
                    return a[1] < b[1]
                end
                return a[2] < b[2]
            end)
            for _, c in ipairs(cand) do
                local p, q = P[c[1]], P[c[2]]
                if p.mate == nil and q.mate == nil then
                    p.mate, q.mate = q, p
                end
            end
            self:work(#P * #P)
        end
    end

    -- 6) traits : arêtes enchaînées par les paires ; bout libre = nœud qui n'a plus que cette branche
    -- (15/11) le milieu d'un croisement (centre des cases réunies) est tiré vers la branche qui s'y arrête : un andain
    -- qui traverse le croisement va de case en case sans lui ; une branche qui s'y arrête finit sur l'axe de
    -- l'andain qui traverse (là où son axe le coupe)
    local strokes, used = {}, {}
    local function push(pts, p)
        local last = pts[#pts]
        if last == nil or math.abs(last[1] - p[1]) > 1e-6 or math.abs(last[2] - p[2]) > 1e-6 then
            pts[#pts + 1] = { p[1], p[2] }
        end
    end
    local function append(pts, list, forward)
        local i0, i1, st = 1, #list, 1
        if not forward then
            i0, i1, st = #list, 1, -1
        end
        for i = i0, i1, st do
            push(pts, list[i])
        end
    end
    -- point de la branche à d m au moins du nœud (le dernier sinon)
    local function pointFrom(port, d)
        local pts = port.edge.pts
        local n = #pts
        local i0, i1, st = 1, n, 1
        if port.side == 2 then
            i0, i1, st = n, 1, -1
        end
        local o = pts[i0]
        for i = i0 + st, i1, st do
            if dist(o, pts[i]) >= d then
                return pts[i]
            end
        end
        return pts[i1]
    end
    -- bout d'un trait au nœud du port (port sans paire)
    local function endPoint(port)
        local node = port.node
        if node.deg <= 1 then
            return { node.x, node.z }
        end
        local a = pointFrom(port, 0.5)
        local b = pointFrom(port, 3)
        local dx, dz = unit(a[1] - b[1], a[2] - b[2])
        if dx == nil then
            return { node.x, node.z }
        end
        for _, q in ipairs(node.ports) do
            if q ~= port and q.mate ~= nil and q.mate ~= port then
                local p1, p2 = pointFrom(q, 2), pointFrom(q.mate, 2)
                local ex, ez = p2[1] - p1[1], p2[2] - p1[2]
                local den = dx * ez - dz * ex
                local el = sqrt(ex * ex + ez * ez)
                if el > 0 and math.abs(den) > 0.3 * el then
                    local t = ((p1[1] - a[1]) * ez - (p1[2] - a[2]) * ex) / den
                    if t >= -1 and t <= 4 then
                        return { a[1] + dx * t, a[2] + dz * t }
                    end
                end
            end
        end
        local t = max(0, min(3, (node.x - a[1]) * dx + (node.z - a[2]) * dz))
        return { a[1] + dx * t, a[2] + dz * t }
    end
    local function walk(e, side)
        local pts = {}
        local startNode = side == 1 and e.a or e.b
        local st = { pts = pts, freeStart = startNode.deg == 1, freeEnd = false, closed = false }
        local first = e
        if e.port[side].mate == nil then
            push(pts, endPoint(e.port[side]))
        end
        while true do
            used[e] = true
            append(pts, e.inner, side == 1)
            local out = e.port[3 - side]
            local m = out.mate
            if m == nil then
                st.freeEnd = out.node.deg == 1
                push(pts, endPoint(out))
                break
            end
            if used[m.edge] then
                if m.edge == first then
                    st.closed = true
                    st.freeStart = false
                end
                break
            end
            e, side = m.edge, m.side
        end
        return st
    end
    for _, e in ipairs(edges) do
        if e.alive and not e.ring then
            for side = 1, 2 do
                if not used[e] and e.port[side].mate == nil then
                    strokes[#strokes + 1] = walk(e, side)
                end
            end
        end
    end
    for _, e in ipairs(edges) do
        if e.alive and not used[e] then
            if e.ring then
                local pts = {}
                append(pts, e.inner, true)
                strokes[#strokes + 1] = { pts = pts, closed = true, freeStart = false, freeEnd = false }
                used[e] = true
            else
                strokes[#strokes + 1] = walk(e, 1)
            end
        end
    end
    self:work(#edges * 4)

    -- 7) bouts libres prolongés dans l'axe tant qu'il y a de l'andain (l'amincissement raccourcit les bouts)
    local function inner(pts, atStart, d)
        local n = #pts
        local i0, i1, st = 1, n, 1
        if not atStart then
            i0, i1, st = n, 1, -1
        end
        local e = pts[i0]
        for i = i0 + st, i1, st do
            if dist(e, pts[i]) >= d then
                return pts[i]
            end
        end
        return pts[i1]
    end
    local function tangent(pts, atStart)
        local e = atStart and pts[1] or pts[#pts]
        local q = inner(pts, atStart, 3)
        return unit(e[1] - q[1], e[2] - q[2])
    end
    local ext, half = ADWindrowScan.END_EXTEND, 0.5 * s
    for _, st in ipairs(strokes) do
        if not st.closed and #st.pts >= 2 then
            for _, atStart in ipairs({ true, false }) do
                if (atStart and st.freeStart) or (not atStart and st.freeEnd) then
                    local tx, tz = tangent(st.pts, atStart)
                    if tx ~= nil then
                        local e = atStart and st.pts[1] or st.pts[#st.pts]
                        local best, d = 0, half
                        while d <= ext + 1e-6 do
                            if self:fgAt(e[1] + tx * d, e[2] + tz * d) then
                                best = d
                            else
                                break
                            end
                            d = d + half
                        end
                        if best > 0 then
                            local p = { e[1] + tx * best, e[2] + tz * best }
                            if atStart then
                                table.insert(st.pts, 1, p)
                            else
                                st.pts[#st.pts + 1] = p
                            end
                        end
                    end
                end
            end
        end
    end

    -- 8) trous de moins de gap m : deux bouts libres face à face réunis (le plus court d'abord)
    local ends = {}
    for si, st in ipairs(strokes) do
        st.index = si
        local L = 0
        for i = 2, #st.pts do
            L = L + dist(st.pts[i - 1], st.pts[i])
        end
        st.len = L
        if not st.closed and #st.pts >= 2 then
            for _, atStart in ipairs({ true, false }) do
                if (atStart and st.freeStart) or (not atStart and st.freeEnd) then
                    local tx, tz = tangent(st.pts, atStart)
                    if tx ~= nil then
                        local e = atStart and st.pts[1] or st.pts[#st.pts]
                        local en = { st = st, atStart = atStart, x = e[1], z = e[2], tx = tx, tz = tz, id = #ends + 1 }
                        ends[#ends + 1] = en
                        if atStart then
                            st.endS = en
                        else
                            st.endE = en
                        end
                    end
                end
            end
        end
    end
    local maxD = self.gap + s
    local cosJoin = math.cos(math.rad(ADWindrowScan.JOIN_ANGLE))
    -- (17/11) trous plus longs (jusqu'à alignedGap m) : seulement entre deux bouts alignés (sens pris plus loin)
    local maxA = max(self.alignedGap + s, maxD)
    local cosAlign = math.cos(math.rad(ADWindrowScan.ALIGN_ANGLE))
    local latA = ADWindrowScan.ALIGN_LATERAL
    for _, en in ipairs(ends) do
        local q = inner(en.st.pts, en.atStart, ADWindrowScan.ALIGN_DIR_DIST)
        en.lx, en.lz = unit(en.x - q[1], en.z - q[2])
        if en.lx == nil then
            en.lx, en.lz = en.tx, en.tz
        end
    end
    local bsize = max(self.alignedGap > self.gap and maxA or maxD, 0.5)
    local buckets = {}
    local function bkey(bx, bz)
        return (bx + 100000) * 1000000 + bz + 100000
    end
    for _, en in ipairs(ends) do
        local k = bkey(floor(en.x / bsize), floor(en.z / bsize))
        buckets[k] = buckets[k] or {}
        table.insert(buckets[k], en)
    end
    local pairsList = {}
    if self.gap > 0 or self.alignedGap > 0 then
        for _, a in ipairs(ends) do
            local bx, bz = floor(a.x / bsize), floor(a.z / bsize)
            for ox = -1, 1 do
                for oz = -1, 1 do
                    for _, b in ipairs(buckets[bkey(bx + ox, bz + oz)] or {}) do
                        if b.id > a.id then
                            local dx, dz = b.x - a.x, b.z - a.z
                            local d = sqrt(dx * dx + dz * dz)
                            local face = -(a.tx * b.tx + a.tz * b.tz)
                            local ok, long = false, false
                            if self.gap > 0 and d <= maxD and face >= cosJoin then
                                ok = d < 1.5 * s
                                if not ok then
                                    local ux, uz = dx / d, dz / d
                                    ok = (a.tx * ux + a.tz * uz) >= cosJoin and -(b.tx * ux + b.tz * uz) >= cosJoin
                                end
                            end
                            if not ok and self.alignedGap > 0 and d <= maxA and d >= 1e-6 then
                                -- bouts alignés : face à face, la ligne qui les relie dans l'axe des deux, et chaque
                                -- bout sur l'axe de l'autre (deux andains parallèles voisins : jamais)
                                local ux, uz = dx / d, dz / d
                                local faceL = -(a.lx * b.lx + a.lz * b.lz)
                                local offA = math.abs(dx * a.lz - dz * a.lx)
                                local offB = math.abs(dx * b.lz - dz * b.lx)
                                if faceL >= cosAlign and (a.lx * ux + a.lz * uz) >= cosAlign and -(b.lx * ux + b.lz * uz) >= cosAlign
                                    and offA <= latA and offB <= latA then
                                    ok, long = true, true
                                    face = faceL
                                end
                            end
                            if ok then
                                pairsList[#pairsList + 1] = { a = a, b = b, d = d, long = long, cost = d + (1 - face) * 5 }
                            end
                        end
                    end
                end
            end
        end
    end
    table.sort(pairsList, function(p, q)
        if p.cost ~= q.cost then
            return p.cost < q.cost
        end
        if p.a.id ~= q.a.id then
            return p.a.id < q.a.id
        end
        return p.b.id < q.b.id
    end)
    local parent, chainLen = {}, {}
    local function root(i)
        while parent[i] ~= nil and parent[i] ~= i do
            i = parent[i]
        end
        return i
    end
    for _, st in ipairs(strokes) do
        parent[st.index] = st.index
        chainLen[st.index] = st.len
    end
    local function joinedLog(pr)
        pr.a.gapLen, pr.b.gapLen = pr.d, pr.d
        if pr.long then
            self.joinedLong = self.joinedLong + 1
            log("andains : trou de %.1f m réuni en (%.0f, %.0f) - (%.0f, %.0f) : bouts alignés (plus de %.0f m)", pr.d, pr.a.x, pr.a.z, pr.b.x, pr.b.z, self.gap)
        end
    end
    for _, pr in ipairs(pairsList) do
        local a, b = pr.a, pr.b
        if a.partner == nil and b.partner == nil then
            local ra, rb = root(a.st.index), root(b.st.index)
            if ra ~= rb then
                a.partner, b.partner = b, a
                parent[rb] = ra
                chainLen[ra] = chainLen[ra] + chainLen[rb]
                self.joined = self.joined + 1
                joinedLog(pr)
            elseif chainLen[ra] >= 4 * max(self.gap, self.minLength) then
                a.partner, b.partner = b, a   -- tour de fourrière coupé une fois : refermé
                self.joined = self.joined + 1
                joinedLog(pr)
            end
        end
    end
    self:work(#ends * 8)

    -- chaînes de traits
    local chains, done = {}, {}
    local gapMark = ADWindrowScan.GAP_MARK
    local function chainFrom(st0, enterAtStart)
        local pts = {}
        local gaps = {}
        local cur, inStart = st0, enterAtStart
        local closed = false
        while true do
            done[cur] = true
            local sp = cur.pts
            local i0, i1, step = 1, #sp, 1
            if not inStart then
                i0, i1, step = #sp, 1, -1
            end
            for i = i0, i1, step do
                local last = pts[#pts]
                if last == nil or dist(last, sp[i]) > 1e-6 then
                    pts[#pts + 1] = sp[i]
                end
            end
            local exitEnd = inStart and cur.endE or cur.endS
            if exitEnd == nil or exitEnd.partner == nil then
                break
            end
            local nx = exitEnd.partner
            if done[nx.st] then
                closed = nx.st == st0
                break
            end
            -- trou réuni : ses deux bouts gardés (abscisses sur la ligne finale, plus bas)
            if (exitEnd.gapLen or 0) > gapMark then
                gaps[#gaps + 1] = { exitEnd.x, exitEnd.z, nx.x, nx.z, exitEnd.gapLen }
            end
            cur, inStart = nx.st, nx.atStart
        end
        return { pts = pts, closed = closed, gaps = gaps }
    end
    for _, st in ipairs(strokes) do
        if not done[st] then
            if st.closed then
                done[st] = true
                chains[#chains + 1] = { pts = st.pts, closed = true }
            elseif st.endS == nil or st.endS.partner == nil then
                chains[#chains + 1] = chainFrom(st, true)
            elseif st.endE == nil or st.endE.partner == nil then
                chains[#chains + 1] = chainFrom(st, false)
            end
        end
    end
    for _, st in ipairs(strokes) do
        if not done[st] then
            chains[#chains + 1] = chainFrom(st, true)
        end
    end

    -- 9) ligne lissée, un point tous les ~spacing m ; morceaux trop courts ignorés
    -- (17/11) trous réunis : abscisses de leurs deux bouts sur la ligne finale (projection)
    local function along(points, x, z)
        local best, bestS, acc = huge, 0, 0
        for i = 2, #points do
            local a, b = points[i - 1], points[i]
            local ex, ez = b.x - a.x, b.z - a.z
            local l2 = ex * ex + ez * ez
            local l = sqrt(l2)
            local t = l2 > 0 and max(0, min(1, ((x - a.x) * ex + (z - a.z) * ez) / l2)) or 0
            local px, pz = a.x + ex * t - x, a.z + ez * t - z
            local d = px * px + pz * pz
            if d < best then
                best, bestS = d, acc + l * t
            end
            acc = acc + l
        end
        return bestS
    end
    local function gapsAlong(points, list)
        local out = {}
        for _, g in ipairs(list or {}) do
            local s1, s2 = along(points, g[1], g[2]), along(points, g[3], g[4])
            out[#out + 1] = { from = min(s1, s2), to = max(s1, s2), len = g[5] }
        end
        table.sort(out, function(p, q) return p.from < q.from end)
        return out
    end
    local windrows = {}
    for _, c in ipairs(chains) do
        local pts = c.pts
        if #pts >= 2 then
            local sm = smoothLine(pts, c.closed, ADWindrowScan.SMOOTH)
            local points = resample(sm, c.closed, self.spacing)
            if c.closed and #points >= 3 then
                points = rotateClosed(points)
            end
            points = self:recenter(points, c.closed)
            local L = lineLength(points)
            if L >= self.minLength and #points >= 2 then
                windrows[#windrows + 1] = { points = points, length = L, closed = c.closed, liters = 0, byType = {},
                    gaps = (not c.closed) and gapsAlong(points, c.gaps) or {} }
            else
                self.dropped = self.dropped + 1
            end
            self:work(#pts * 4)
        else
            self.dropped = self.dropped + 1
        end
    end

    -- 10) litres et produit : chaque case lue va à l'andain le plus proche (à moins de LITERS_RADIUS m)
    local R = ADWindrowScan.LITERS_RADIUS
    local pb = {}
    for wi, w in ipairs(windrows) do
        for _, p in ipairs(w.points) do
            local k = bkey(floor(p.x / R), floor(p.z / R))
            pb[k] = pb[k] or {}
            table.insert(pb[k], { p.x, p.z, wi })
        end
    end
    for idx, k in ipairs(self.keys) do
        local l = self.lit[k]
        if l ~= nil and l > 0 then
            local x, z = self:center(k)
            local bx, bz = floor(x / R), floor(z / R)
            local best, bw = R * R, nil
            for ox = -1, 1 do
                for oz = -1, 1 do
                    for _, q in ipairs(pb[bkey(bx + ox, bz + oz)] or {}) do
                        local dx, dz = q[1] - x, q[2] - z
                        local d2 = dx * dx + dz * dz
                        if d2 <= best then
                            best, bw = d2, q[3]
                        end
                    end
                end
            end
            if bw ~= nil then
                local w = windrows[bw]
                w.liters = w.liters + l
                local ft = self.ftOf[k]
                if ft ~= nil then
                    w.byType[ft] = (w.byType[ft] or 0) + l
                end
            end
        end
        if idx % 64 == 0 then
            self:work(64 * 4)
        end
    end
    for i, w in ipairs(windrows) do
        w.id = i
        local bestL = -1
        for _, ft in ipairs(self.fillTypes) do
            local l = w.byType[ft] or 0
            if l > bestL then
                bestL, w.fillType = l, ft
            end
        end
        w.byType = nil
    end
    self.windrows = windrows
end
