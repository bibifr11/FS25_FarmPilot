-- [morceau] Rows : andains à suivre et raccords. Suite de WindrowBaleTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowBaleTask = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowBaleTask -- [morceau]
local log, normalize, dist2, angleBetween, segDist = fpp.log, fpp.normalize, fpp.dist2, fpp.angleBetween, fpp.segDist -- [morceau]

-- numéros de champ : ensemble { [n] = true } ou liste { n1, n2 } -> ensemble
function ADWindrowBaleTask.fieldSet(nums)
    local set = {}
    for k, v in pairs(nums or {}) do
        if v == true then
            set[tonumber(k) or k] = true
        elseif type(v) == "number" or type(v) == "string" then
            set[tonumber(v) or v] = true
        end
    end
    return set
end

-- andains de la liste (ceux d'au moins 2 points)
function ADWindrowBaleTask:setRows(list)
    for _, w in ipairs(list) do
        if type(w) == "table" and type(w.points) == "table" and #w.points >= 2 then
            local pts = {}
            for _, p in ipairs(w.points) do
                if type(p) == "table" and tonumber(p.x) ~= nil and tonumber(p.z) ~= nil then
                    pts[#pts + 1] = { x = tonumber(p.x), z = tonumber(p.z) }
                end
            end
            if #pts >= 2 then
                local len = 0
                for i = 2, #pts do
                    len = len + dist2(pts[i].x, pts[i].z, pts[i - 1].x, pts[i - 1].z)
                end
                local closed = w.closed == true
                    or (#pts >= 4 and len > 20 and dist2(pts[1].x, pts[1].z, pts[#pts].x, pts[#pts].z) < 1.0)
                -- (17/11) trous réunis par le balayage (abscisses depuis le premier point)
                local gaps = {}
                for _, g in ipairs(type(w.gaps) == "table" and w.gaps or {}) do
                    if type(g) == "table" and tonumber(g.from) ~= nil and tonumber(g.to) ~= nil and tonumber(g.to) > tonumber(g.from) then
                        gaps[#gaps + 1] = { from = tonumber(g.from), to = tonumber(g.to), len = tonumber(g.len) }
                    end
                end
                self.rows[#self.rows + 1] = { id = w.id ~= nil and w.id or #self.rows + 1, points = pts, length = tonumber(w.length) or len,
                    fillType = w.fillType, liters = w.liters, closed = closed, state = "todo", tries = { 0, 0 }, why = {}, index = #self.rows + 1,
                    gaps = gaps }
            end
        end
    end
    self:findJoins()
end

-- bouts arrêtés contre un autre andain de la liste (le balayage finit l'andain sur l'axe de l'autre, ~1 m dedans) :
-- row.joins[e] = id de l'autre (15/11)
function ADWindrowBaleTask:findJoins()
    for _, row in ipairs(self.rows) do
        row.joins = row.joins or {}
        if not row.closed then
            for e = 1, 2 do
                local p = e == 1 and row.points[1] or row.points[#row.points]
                for _, other in ipairs(self.rows) do
                    if other ~= row and row.joins[e] == nil then
                        for i = 2, #other.points do
                            local a, b = other.points[i - 1], other.points[i]
                            if segDist(p.x, p.z, a.x, a.z, b.x, b.z) < ADWindrowBaleTask.JOIN_DIST then
                                row.joins[e] = other.id
                                break
                            end
                        end
                    end
                end
            end
        end
    end
end

-- tour fermé : coupé (début = fin) sur une partie droite au plus près de (hx, hz) ; sinon au point le plus près
function ADWindrowBaleTask:cutLoop(row, hx, hz)
    local pts = {}
    for i, p in ipairs(row.points) do
        pts[i] = p
    end
    if #pts >= 2 and dist2(pts[1].x, pts[1].z, pts[#pts].x, pts[#pts].z) < 1.0 then
        table.remove(pts)
    end
    local n = #pts
    if n < 4 then
        return
    end
    local function walk(i, step, dist)
        local acc, k = 0, i
        repeat
            local nk = (k - 1 + step) % n + 1
            acc = acc + dist2(pts[k].x, pts[k].z, pts[nk].x, pts[nk].z)
            k = nk
        until acc >= dist or k == i
        return k
    end
    local best, bestD, near, nearD = nil, math.huge, 1, math.huge
    for i = 1, n do
        local d = dist2(pts[i].x, pts[i].z, hx, hz)
        if d < nearD then
            near, nearD = i, d
        end
        if d < bestD then
            local a, b = walk(i, -1, ADWindrowBaleTask.LOOP_STRAIGHT), walk(i, 1, ADWindrowBaleTask.LOOP_STRAIGHT)
            local ax, az = normalize(pts[i].x - pts[a].x, pts[i].z - pts[a].z)
            local bx, bz = normalize(pts[b].x - pts[i].x, pts[b].z - pts[i].z)
            if angleBetween(ax, az, bx, bz) <= ADWindrowBaleTask.LOOP_ANGLE then
                best, bestD = i, d
            end
        end
    end
    local cut = best or near
    local out = {}
    for k = 0, n - 1 do
        out[#out + 1] = pts[(cut - 1 + k) % n + 1]
    end
    out[#out + 1] = { x = pts[cut].x, z = pts[cut].z }
    row.points = out
    if row.cutX == nil or dist2(row.cutX, row.cutZ, pts[cut].x, pts[cut].z) > 0.5 then
        row.cutX, row.cutZ = pts[cut].x, pts[cut].z
        log("%s : tour fermé %s (%.0f m) coupé en (%.0f, %.0f), %s, à %.0f m de l'attelage", self:name(), tostring(row.id), row.length,
            pts[cut].x, pts[cut].z, best ~= nil and "partie droite" or "pas de partie droite", dist2(pts[cut].x, pts[cut].z, hx, hz))
    end
end

-- morceau de l'andain après l'abscisse sig (gardé pour plus tard, s'il est assez long). (18/11) blockedWhy : son bout
-- de coupe ne va pas (arrêt au bord) ; farWhy : son autre bout non plus (déjà laissé) ; les deux : morceau laissé
function ADWindrowBaleTask:splitRow(sig, why, blockedWhy, farWhy)
    local ref = self.ref
    local row = self.line.row
    local from = ref.sE + math.max(0, sig)
    local pts = {}
    for i = 1, ref.n do
        if ref.s[i] >= from then
            pts[#pts + 1] = { x = ref.x[i], z = ref.z[i] }
        end
    end
    local len = 0
    for i = 2, #pts do
        len = len + dist2(pts[i].x, pts[i].z, pts[i - 1].x, pts[i - 1].z)
    end
    if len < ADWindrowBaleTask.MIN_PIECE then
        log("%s : andain %s : %s trop court (%.0f m), pas gardé", self:name(), tostring(row.id), tostring(why), len)
        return
    end
    local id = tostring(row.id) .. "+"
    local gaps = {}
    local fromQ = math.max(0, sig)
    for _, g in ipairs(self.gaps or {}) do
        if g.to > fromQ + 1 then
            gaps[#gaps + 1] = { from = math.max(0, g.from - fromQ), to = g.to - fromQ, len = g.len }
        end
    end
    local piece = { id = id, points = pts, length = len, fillType = row.fillType, state = "todo", tries = { 0, 0 }, why = { blockedWhy, farWhy },
        joins = { nil, self.exitJoin }, index = #self.rows + 1, gaps = gaps }
    self.rows[#self.rows + 1] = piece
    if blockedWhy ~= nil and farWhy ~= nil then
        piece.state = "left"
        log("%s : andain %s : %s laissé (andain %s, %.0f m) : aucun bout faisable (%s / %s)", self:name(), tostring(row.id), tostring(why), id, len,
            tostring(blockedWhy), tostring(farWhy))
        return
    end
    log("%s : andain %s : %s gardé pour plus tard (andain %s, %.0f m%s)", self:name(), tostring(row.id), tostring(why), id, len,
        blockedWhy ~= nil and ", par son autre bout" or "")
end

-- balle posée sur l'andain devant le tracteur
function ADWindrowBaleTask:baleOnRow(bale, baleSig)
    local row = self.line.row
    -- (18/11) où est la balle par rapport au tracteur (devant / de côté), pour le journal
    local tx, _, tz, hx, hz = self:tractorPose()
    local ahead = (bale.x - tx) * hx + (bale.z - tz) * hz - (self.geo ~= nil and self.geo.front or 0)
    local side = (bale.x - tx) * hz - (bale.z - tz) * hx
    log("%s : balle en (%.0f, %.0f) : %.1f m devant l'avant du tracteur, %.1f m de côté ; tracteur en (%.0f, %.0f), cap (%.2f, %.2f)", self:name(),
        bale.x, bale.z, ahead, side, tx, tz, hx, hz)
    if not self.entered then
        log("%s : blocage : balle posée sur la ligne d'approche de l'andain %s (%.0f, %.0f)", self:name(), tostring(row.id), bale.x, bale.z)
        self:dropEnd(row, self.line.e, string.format("balle posée sur la ligne d'approche (%.0f, %.0f)", bale.x, bale.z))
        self:setState("choose")
        return
    end
    log("%s : blocage : balle posée sur l'andain %s à %.0f m du bout d'entrée (%.0f, %.0f) : andain arrêté avant la balle", self:name(), tostring(row.id),
        baleSig, bale.x, bale.z)
    self:splitRow(baleSig + ADWindrowBaleTask.BALE_CLEAR, "morceau après la balle")
    self:endRow("balle devant")
end
