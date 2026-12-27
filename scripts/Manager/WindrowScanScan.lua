-- [morceau] Scan : lecture étalée du champ. Suite de WindrowScan.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowScan = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowScan -- [morceau]
local log, num, typeList, heapReady, levelAt, anyHeapAt = fpp.log, fpp.num, fpp.typeList, fpp.heapReady, fpp.levelAt, fpp.anyHeapAt -- [morceau]
local unit, fieldSet, inZone, rectInside, dist = fpp.unit, fpp.fieldSet, fpp.inZone, fpp.rectInside, fpp.dist -- [morceau]
local floor, ceil, sqrt, min, max, huge = math.floor, math.ceil, math.sqrt, math.min, math.max, math.huge -- [morceau]
ADWindrowScan.log = log

local function typeName(ft)
    if g_fillTypeManager ~= nil and g_fillTypeManager.getFillTypeNameByIndex ~= nil then
        local ok, n = FarmPilotCall(g_fillTypeManager.getFillTypeNameByIndex, g_fillTypeManager, ft)
        if ok and n ~= nil then
            return tostring(n)
        end
    end
    return tostring(ft)
end

local function typeNames(list)
    local names = {}
    for _, ft in ipairs(list) do
        names[#names + 1] = typeName(ft)
    end
    return table.concat(names, ", ")
end

-- abscisses où le contour coupe la ligne z
local function crossings(p, z, out)
    local xs, zs, n = p.xs, p.zs, p.n
    local j = n
    for i = 1, n do
        local zi, zj = zs[i], zs[j]
        if (zi > z) ~= (zj > z) then
            out[#out + 1] = xs[i] + (z - zi) * (xs[j] - xs[i]) / (zj - zi)
        end
        j = i
    end
end

local function fieldsText(list)
    local t = {}
    for _, n in ipairs(list or {}) do
        t[#t + 1] = tostring(n)
    end
    return table.concat(t, " + ")
end

-- lissage : moyenne des points à moins de win m le long de la ligne (bouts d'une ligne ouverte gardés)
local function smoothLine(pts, closed, win)
    local n = #pts
    if n < 3 or win <= 0 then
        return pts
    end
    local seg = {}
    for i = 1, n do
        local j = i + 1
        if j > n then
            j = closed and 1 or nil
        end
        seg[i] = j ~= nil and dist(pts[i], pts[j]) or 0
    end
    local out = {}
    for i = 1, n do
        if not closed and (i == 1 or i == n) then
            out[i] = { pts[i][1], pts[i][2] }
        else
            local sx, sz, c = pts[i][1], pts[i][2], 1
            local d, j = 0, i
            for _ = 1, n - 1 do
                local nj = j + 1
                if nj > n then
                    if not closed then
                        break
                    end
                    nj = 1
                end
                d = d + seg[j]
                if d > win then
                    break
                end
                j = nj
                sx, sz, c = sx + pts[j][1], sz + pts[j][2], c + 1
            end
            d, j = 0, i
            for _ = 1, n - 1 do
                local pj = j - 1
                if pj < 1 then
                    if not closed then
                        break
                    end
                    pj = n
                end
                d = d + seg[pj]
                if d > win then
                    break
                end
                j = pj
                sx, sz, c = sx + pts[j][1], sz + pts[j][2], c + 1
            end
            out[i] = { sx / c, sz / c }
        end
    end
    return out
end

-- points tous les ~spacing m ; ligne fermée : sans le point de fermeture
local function resample(pts, closed, spacing)
    local P = pts
    if closed then
        P = {}
        for i, p in ipairs(pts) do
            P[i] = p
        end
        P[#P + 1] = pts[1]
    end
    local cum = { 0 }
    for i = 2, #P do
        cum[i] = cum[i - 1] + dist(P[i - 1], P[i])
    end
    local L = cum[#P]
    if #P < 2 or L <= 0 then
        return { { x = P[1][1], z = P[1][2] } }
    end
    local m = max(closed and 3 or 1, floor(L / spacing + 0.5))
    local out = {}
    local seg = 1
    for k = 0, closed and m - 1 or m do
        local t = L * k / m
        while seg < #P - 1 and cum[seg + 1] < t do
            seg = seg + 1
        end
        local a, b = P[seg], P[seg + 1]
        local sl = cum[seg + 1] - cum[seg]
        local u = sl > 0 and min(1, max(0, (t - cum[seg]) / sl)) or 0
        out[#out + 1] = { x = a[1] + (b[1] - a[1]) * u, z = a[2] + (b[2] - a[2]) * u }
    end
    return out
end

-- ligne fermée : départ au virage le plus serré (coin du champ), point de départ répété à la fin
local function rotateClosed(out)
    local m = #out
    local best, bi = -2, 1
    for i = 1, m do
        local a, b, c = out[(i - 3) % m + 1], out[i], out[(i + 1) % m + 1]
        local ux, uz = unit(b.x - a.x, b.z - a.z)
        local vx, vz = unit(c.x - b.x, c.z - b.z)
        if ux ~= nil and vx ~= nil then
            local turn = 1 - (ux * vx + uz * vz)
            if turn > best + 1e-9 then
                best, bi = turn, i
            end
        end
    end
    local r = {}
    for k = 0, m - 1 do
        r[#r + 1] = out[(bi - 1 + k) % m + 1]
    end
    r[#r + 1] = { x = r[1].x, z = r[1].z }
    return r
end

local function lineLength(points)
    local L = 0
    for i = 2, #points do
        local dx, dz = points[i].x - points[i - 1].x, points[i].z - points[i - 1].z
        L = L + sqrt(dx * dx + dz * dz)
    end
    return L
end

local function acosDeg(c)
    return math.deg(math.acos(max(-1, min(1, c))))
end

-- ============================================================================================================
-- Le scan (par morceaux)
-- ============================================================================================================
local Scan = {}
Scan.__index = Scan
ADWindrowScan.Scan = Scan

-- fieldNums : numéros des champs du groupe, ensemble { [n] = true } ou liste { n1, n2 } ; fillTypes : produits
-- (ADBalerManager.windrowTypes, liste ou ensemble) ;
-- opts : { step = 1, minLength = 5, gap = 3, edge = 10, alignedGap = 10 } (m)
function ADWindrowScan.newScan(fieldNums, fillTypes, opts)
    opts = type(opts) == "table" and opts or {}
    local self = setmetatable({}, Scan)
    self.step = num(opts.step, ADWindrowScan.STEP, 0.1)
    self.minLength = num(opts.minLength, ADWindrowScan.MIN_LENGTH, 0)
    self.gap = num(opts.gap, ADWindrowScan.GAP, 0)
    self.alignedGap = num(opts.alignedGap, ADWindrowScan.ALIGNED_GAP, 0)
    self.edge = num(opts.edge, ADWindrowScan.EDGE, 0)
    self.spacing = num(opts.pointSpacing, ADWindrowScan.POINT_SPACING, 0.5)
    self.block = max(1, floor(num(opts.block, ADWindrowScan.BLOCK, 1)))
    self.fieldNumsIn = fieldNums
    self.fieldNums = select(2, fieldSet(fieldNums))
    self.fillTypes = typeList(fillTypes)
    self.windrows = {}
    self.done = false
    self.failed = nil
    self.frames, self.reads, self.used, self.budget = 0, 0, 0, ADWindrowScan.BUDGET
    self.cells, self.dropped, self.joined, self.progress = 0, 0, 0, 0
    self.joinedLong = 0
    if coroutine ~= nil and coroutine.create ~= nil then
        self.co = coroutine.create(function()
            self:run()
        end)
    end
    return self
end

-- une image : lit / calcule au plus budget lectures ; true quand c'est fini (scan.windrows rempli)
function Scan:update(budget)
    if self.done then
        return true
    end
    self.budget = max(1, num(budget, ADWindrowScan.BUDGET, 1))
    self.used = 0
    self.frames = self.frames + 1
    if self.co ~= nil then
        self.async = true
        local ok, err = coroutine.resume(self.co)
        if not ok then
            -- repli : sans morceaux si la reprise par morceaux est refusée (le scan repart de zéro)
            if not self.retried and tostring(err):find("yield", 1, true) then
                self.retried = true
                self.co = nil
                log("andains : lecture par morceaux impossible (%s), scan d'un coup", tostring(err))
                return false
            end
            self:fail(err)
        elseif coroutine.status(self.co) == "dead" then
            self.done = true
        end
    else
        self.async = false
        local ok, err = FarmPilotCall(self.run, self)
        if not ok then
            self:fail(err)
        end
        self.done = true
    end
    return self.done
end

function Scan:isDone()
    return self.done
end

function Scan:fail(err)
    self.failed = tostring(err)
    self.windrows = {}
    self.done = true
    log("andains : erreur pendant le scan (champs %s) : %s", fieldsText(self.fieldNums), self.failed)
end

-- n lectures du jeu : attend l'image suivante si le budget de cette image est pris
function Scan:need(n)
    if self.async and self.used > 0 and self.used + n > self.budget then
        coroutine.yield()
    end
    self.used = self.used + n
    self.reads = self.reads + n
end

-- n cases traitées par le calcul
function Scan:work(n)
    self.used = self.used + n * ADWindrowScan.WORK_COST
    if self.async and self.used >= self.budget then
        coroutine.yield()
    end
end

function Scan:run()
    self.windrows = {}
    self.reads, self.cells, self.dropped, self.joined = 0, 0, 0, 0
    self.joinedLong = 0
    if not heapReady() then
        log("andains : lecture du tas au sol indisponible (DensityMapHeightUtil), aucun andain")
        return
    end
    if #self.fillTypes == 0 then
        log("andains : aucun produit d'andain pour cette presse, aucun andain")
        return
    end
    self.zone = ADWindrowScan.zone(self.fieldNumsIn, self.edge)
    self.fieldNums = self.zone.nums
    if #self.zone.missing > 0 then
        log("andains : contour introuvable pour le(s) champ(s) %s", fieldsText(self.zone.missing))
    end
    if #self.zone.groups == 0 then
        log("andains : aucun contour de champ (champs %s), aucun andain", fieldsText(self.fieldNums))
        return
    end
    self:prepareGrid()
    log("andains : scan des champs %s (%s) : zone %.0f x %.0f m, %d blocs de %.0f m, grille %.1f m", fieldsText(self.fieldNums),
        typeNames(self.fillTypes), self.zone.maxX - self.zone.minX, self.zone.maxZ - self.zone.minZ, self.blockTotal,
        self.block * self.step, self.step)
    self:readBlocks()
    self:extract()
    self.progress = 1
    self:report()
end

-- ------------------------------------------------------------------------------------------------------------
-- Grille et blocs utiles
-- ------------------------------------------------------------------------------------------------------------
-- case (i, j) -> clé (j + 1) * W + i + 1 : une colonne et une rangée vides tout autour (voisins sans test de bord)
function Scan:prepareGrid()
    local zone, s, B = self.zone, self.step, self.block
    self.ox = floor(zone.minX / s) * s
    self.oz = floor(zone.minZ / s) * s
    self.nx = max(1, ceil((zone.maxX - self.ox) / s))
    self.nz = max(1, ceil((zone.maxZ - self.oz) / s))
    self.W = self.nx + 2
    self.nbx, self.nbz = ceil(self.nx / B), ceil(self.nz / B)
    self.fg, self.lit, self.ftOf, self.keys = {}, {}, {}, {}
    self.rows, self.blockTotal = {}, 0
    self.zoneCost = 2
    for _, p in ipairs(zone.groups) do
        self.zoneCost = self.zoneCost + p.n / 8
    end
    for _, p in ipairs(zone.others) do
        self.zoneCost = self.zoneCost + p.n / 8
    end
    local bs, e = B * s, self.edge
    for bj = 0, self.nbz - 1 do
        local z0 = self.oz + bj * bs
        local z1 = z0 + bs
        local on = {}
        local zl = z0 - e
        while true do
            for _, p in ipairs(zone.groups) do
                if zl >= p.minZ and zl <= p.maxZ then
                    local xs = {}
                    crossings(p, zl, xs)
                    table.sort(xs)
                    for k = 1, #xs - 1, 2 do
                        local b0 = max(0, floor((xs[k] - e - self.ox) / bs))
                        local b1 = min(self.nbx - 1, floor((xs[k + 1] + e - self.ox) / bs))
                        for bi = b0, b1 do
                            on[bi] = true
                        end
                    end
                    self:work(p.n * 0.5)
                end
            end
            if zl >= z1 + e then
                break
            end
            zl = min(zl + 2, z1 + e)
        end
        local ranges = {}
        local bi = 0
        while bi < self.nbx do
            if on[bi] then
                local b0 = bi
                while bi + 1 < self.nbx and on[bi + 1] do
                    bi = bi + 1
                end
                ranges[#ranges + 1] = { b0, bi }
                self.blockTotal = self.blockTotal + bi - b0 + 1
            end
            bi = bi + 1
        end
        self.rows[bj] = ranges
    end
end

-- produits présents sur le bloc (nil = aucun)
function Scan:presentTypes(x0, z0, x1, z1)
    if DensityMapHeightUtil.getFillTypeAtArea ~= nil then
        self:need(1)
        if anyHeapAt(x0, z0, x1, z0, x0, z1) == false then
            return nil
        end
    end
    local present = nil
    for _, ft in ipairs(self.fillTypes) do
        self:need(1)
        if levelAt(ft, x0, z0, x1, z0, x0, z1) > 0 then
            present = present or {}
            present[#present + 1] = ft
        end
    end
    return present
end

function Scan:readBlocks()
    local s, B = self.step, self.block
    local done = 0
    for bj = 0, self.nbz - 1 do
        for _, r in ipairs(self.rows[bj]) do
            for bi = r[1], r[2] do
                local i0, j0 = bi * B, bj * B
                local i1, j1 = min(self.nx, i0 + B) - 1, min(self.nz, j0 + B) - 1
                local x0, z0 = self.ox + i0 * s, self.oz + j0 * s
                local x1, z1 = self.ox + (i1 + 1) * s, self.oz + (j1 + 1) * s
                local present = self:presentTypes(x0, z0, x1, z1)
                if present ~= nil then
                    self:readCells(i0, j0, i1, j1, present, rectInside(self.zone, x0, z0, x1, z1))
                end
                done = done + 1
                self.progress = 0.8 * done / max(1, self.blockTotal)
            end
        end
    end
end

function Scan:readCells(i0, j0, i1, j1, present, inside)
    local s, W, d = self.step, self.W, ADWindrowScan.CELL_INSET * self.step
    for j = j0, j1 do
        for i = i0, i1 do
            local cx, cz = self.ox + i * s, self.oz + j * s
            local total, best, bestFt = 0, 0, nil
            for _, ft in ipairs(present) do
                self:need(1)
                local l = levelAt(ft, cx + d, cz + d, cx + s - d, cz + d, cx + d, cz + s - d)
                total = total + l
                if l > best then
                    best, bestFt = l, ft
                end
            end
            if total > 0 then
                local keep = inside
                if not keep then
                    self:work(self.zoneCost)
                    keep = inZone(self.zone, cx + s / 2, cz + s / 2)
                end
                if keep then
                    local k = (j + 1) * W + i + 1
                    self.fg[k], self.lit[k], self.ftOf[k] = true, total, bestFt
                    self.keys[#self.keys + 1] = k
                end
            end
        end
    end
end

-- centre de la case d'une clé
function Scan:center(k)
    local W = self.W
    local j = floor(k / W) - 1
    local i = k - (j + 1) * W - 1
    return self.ox + (i + 0.5) * self.step, self.oz + (j + 0.5) * self.step
end

-- andain sous le point (grille lue)
function Scan:fgAt(x, z)
    local i, j = floor((x - self.ox) / self.step), floor((z - self.oz) / self.step)
    if i < 0 or j < 0 or i >= self.nx or j >= self.nz then
        return false
    end
    return self.fg[(j + 1) * self.W + i + 1] == true
end

-- milieu de l'andain en travers de la ligne (litres des cases lues) : l'amincissement laisse la ligne jusqu'à une
-- demi-case à côté du milieu ; pas de correction là où un autre andain est tout près (croisement, andains serrés)
ADWindrowScan.RECENTER_HALF = 2.5    -- m en travers comptés pour le milieu
ADWindrowScan.RECENTER_CLEAR = 3.5   -- m : une case d'andain entre RECENTER_HALF et tant = autre andain, pas de correction
ADWindrowScan.RECENTER_MAX = 1       -- m : correction au plus

function Scan:recenter(points, closed)
    local n = #points
    local last = closed and n - 1 or n
    if last < 2 then
        return points
    end
    local s, W, lit = self.step, self.W, self.lit
    local half, clear, cap = ADWindrowScan.RECENTER_HALF, ADWindrowScan.RECENTER_CLEAR, ADWindrowScan.RECENTER_MAX
    local out = {}
    for idx = 1, last do
        local p = points[idx]
        local a, b
        if closed then
            a, b = points[(idx - 2) % last + 1], points[idx % last + 1]
        else
            a, b = points[max(1, idx - 1)], points[min(last, idx + 1)]
        end
        local tx, tz = unit(b.x - a.x, b.z - a.z)
        local q = { x = p.x, z = p.z }
        if tx ~= nil then
            local rx, rz = -tz, tx
            local i0, i1 = max(0, floor((p.x - clear - self.ox) / s)), min(self.nx - 1, floor((p.x + clear - self.ox) / s))
            local j0, j1 = max(0, floor((p.z - clear - self.oz) / s)), min(self.nz - 1, floor((p.z + clear - self.oz) / s))
            local sw, so, busy = 0, 0, false
            for j = j0, j1 do
                for i = i0, i1 do
                    local l = lit[(j + 1) * W + i + 1]
                    if l ~= nil and l > 0 then
                        local cx, cz = self.ox + (i + 0.5) * s - p.x, self.oz + (j + 0.5) * s - p.z
                        if math.abs(cx * tx + cz * tz) <= s then
                            local across = cx * rx + cz * rz
                            if math.abs(across) <= half then
                                sw, so = sw + l, so + l * across
                            elseif math.abs(across) <= clear then
                                busy = true
                            end
                        end
                    end
                end
            end
            if not busy and sw > 0 then
                local o = max(-cap, min(cap, so / sw))
                q.x, q.z = p.x + rx * o, p.z + rz * o
            end
            self:work((i1 - i0 + 1) * (j1 - j0 + 1))
        end
        out[idx] = q
    end
    if closed then
        out[n] = { x = out[1].x, z = out[1].z }
    end
    return out
end

function Scan:report()
    local lens, total = {}, 0
    for i, w in ipairs(self.windrows) do
        total = total + w.length
        if i <= ADWindrowScan.MAX_LOGGED then
            lens[#lens + 1] = string.format("%.0f%s", w.length, w.closed and " (tour)" or "")
        end
    end
    if #self.windrows > ADWindrowScan.MAX_LOGGED then
        lens[#lens + 1] = "..."
    end
    log("andains : scan fini en %d images (%d lectures, %d cases d'andain) : %d andain(s), longueurs %s m (total %.0f m) ; %d morceau(x) de moins de %.0f m ignoré(s), %d trou(s) réuni(s)%s",
        self.frames, self.reads, self.cells, #self.windrows, #lens > 0 and table.concat(lens, ", ") or "-", total,
        self.dropped, self.minLength, self.joined,
        (self.joinedLong or 0) > 0 and string.format(" dont %d de plus de %.0f m (bouts alignés, jusqu'à %.0f m)", self.joinedLong, self.gap, self.alignedGap) or "")
end
fpp.smoothLine, fpp.resample, fpp.rotateClosed, fpp.lineLength, fpp.acosDeg, fpp.Scan = smoothLine, resample, rotateClosed, lineLength, acosDeg, Scan -- [morceau]
