-- [morceau] Builder : tracé du parcours, place libre, état sauvé. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, G = fpp.O, fpp.G -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Outils : liste de points
-- ------------------------------------------------------------------------------------------------------------
local Builder = {}
Builder.__index = Builder

function O.newBuilder()
    return setmetatable({ wps = {}, pass = 0, down = false }, Builder)
end

function Builder:last()
    return self.wps[#self.wps]
end

function Builder:point(x, z, kind, opts)
    local last = self.wps[#self.wps]
    if last ~= nil and math.abs(last.x - x) + math.abs(last.z - z) < O.MERGE then
        if opts then
            if opts.lower then
                last.lower = true
            end
            if opts.raise then
                last.raise = true
            end
        end
        return last
    end
    if self.tick ~= nil then
        self.tick(4)
    end
    -- zone déjà travaillée (récolte) : le morceau qui arrive ici est tamponné si l'outil est baissé
    if last ~= nil then
        if last.lower then
            self.down = true
        end
        if last.raise then
            self.down = false
        end
        if self.down and self.free ~= nil then
            if self.freePending ~= nil then
                O.freeSync(self)
            end
            self.free:stamp(last, { x = x, z = z }, self.width / 2)
        end
    end
    local wp = { x = x, z = z, kind = kind, row = self.pass, lower = false, raise = false, reverse = self.pendingReverse == true }
    self.pendingReverse = nil
    if opts then
        for k, v in pairs(opts) do
            wp[k] = v
        end
    end
    self.wps[#self.wps + 1] = wp
    return wp
end

-- ligne droite depuis le dernier point jusqu'à (x, z) compris
function Builder:lineTo(x, z, kind, opts, step)
    step = step or O.STEP
    local last = self.wps[#self.wps]
    if last ~= nil then
        local d = math.sqrt((x - last.x) ^ 2 + (z - last.z) ^ 2)
        local n = math.ceil(d / step)
        local lx, lz = last.x, last.z
        -- points intermédiaires : seulement les numéros (ni baisse, ni levée, ni coin)
        local mid = nil
        if opts ~= nil then
            mid = { ring = opts.ring, island = opts.island, block = opts.block }
        end
        for k = 1, n - 1 do
            local t = k / n
            self:point(lx + t * (x - lx), lz + t * (z - lz), kind, mid)
        end
    end
    return self:point(x, z, kind, opts)
end

-- (17/11) état du constructeur, pour essayer deux ordres et garder le meilleur (points copiés : une manœuvre peut
-- encore marquer le dernier point)
function Builder:snapshot()
    local wps = {}
    for i, w in ipairs(self.wps) do
        local c = {}
        for k, v in pairs(w) do
            c[k] = v
        end
        wps[i] = c
    end
    local st = {}
    for k, v in pairs(self.stats or {}) do
        st[k] = v
    end
    local cells, nFree, freeObj = nil, nil, nil
    if self.freePending ~= nil then
        freeObj, nFree = self.freePending[1], self.freePending[2]
    elseif self.free ~= nil and self.free.journal ~= nil then
        -- calcul étalé sans coroutine : zone libre tenue par un journal (Free:roll), pas de copie de la grille
        nFree, freeObj = self.free.len, self.free
    elseif self.free ~= nil then
        cells = {}
        for k, v in pairs(self.free.cells) do
            cells[k] = v
        end
    end
    -- avertissements : la liste entière est gardée (un état remis retrouve les siens, pas ceux d'un autre essai)
    local warnList = nil
    if self.warnings ~= nil then
        warnList = {}
        for i, w in ipairs(self.warnings) do
            warnList[i] = w
        end
    end
    return { wps = wps, stats = st, cells = cells, nFree = nFree, freeObj = freeObj, warnList = warnList, pass = self.pass, down = self.down, pendingReverse = self.pendingReverse,
        rowStartIndex = self.rowStartIndex, nWarn = self.warnings ~= nil and #self.warnings or 0 }
end

function Builder:restore(s)
    local snap = self:snapshot()
    self.wps = s.wps
    self.stats = s.stats
    if self.free ~= nil and s.cells ~= nil then
        self.free.cells = s.cells
    end
    self.pass, self.down, self.pendingReverse, self.rowStartIndex = s.pass, s.down, s.pendingReverse, s.rowStartIndex
    if self.warnings ~= nil and s.warnList ~= nil then
        for i = #self.warnings, 1, -1 do
            self.warnings[i] = nil
        end
        for i, w in ipairs(s.warnList) do
            self.warnings[i] = w
        end
    elseif self.warnings ~= nil then
        for i = #self.warnings, s.nWarn + 1, -1 do
            self.warnings[i] = nil
        end
    end
    return snap
end

-- ------------------------------------------------------------------------------------------------------------
-- Calcul étalé sans coroutine (FPPlan.memoCall) : morceaux du parcours gardés avec l'état du parcours à leur fin.
-- Un morceau fini n'est pas refait à l'image suivante : son état est remis (O.sync) juste avant le premier morceau
-- pas encore fini. Hors calcul étalé : appel direct, rien de gardé.
-- ------------------------------------------------------------------------------------------------------------
function O.sync(bld)
    local s = bld.pendingSnap
    if s == nil then
        return
    end
    bld.pendingSnap = nil
    local wps = {}
    for i, w in ipairs(s.wps) do
        local c = {}
        for k, v in pairs(w) do
            c[k] = v
        end
        wps[i] = c
    end
    bld.wps = wps
    local st = {}
    for k, v in pairs(s.stats) do
        st[k] = v
    end
    bld.stats = st
    if s.freeObj ~= nil then
        -- zone libre : remise seulement quand elle sert (O.freeSync), pas à chaque morceau déjà fait
        bld.free = s.freeObj
        bld.freePending = { s.freeObj, s.nFree }
    elseif bld.free ~= nil and s.cells ~= nil then
        local cells = {}
        for k, v in pairs(s.cells) do
            cells[k] = v
        end
        bld.free.cells = cells
    end
    bld.pass, bld.down, bld.pendingReverse, bld.rowStartIndex = s.pass, s.down, s.pendingReverse, s.rowStartIndex
    if bld.warnings ~= nil and s.warnList ~= nil then
        for i = #bld.warnings, 1, -1 do
            bld.warnings[i] = nil
        end
        for i, w in ipairs(s.warnList) do
            bld.warnings[i] = w
        end
    end
end

-- dernier point du parcours (x, z) sans remettre l'état gardé
function O.lastPoint(bld)
    local s = bld.pendingSnap
    local w
    if s ~= nil then
        w = s.wps[#s.wps]
    else
        w = bld.wps[#bld.wps]
    end
    if w == nil then
        return nil
    end
    return { x = w.x, z = w.z }
end

-- zone libre remise dans l'état attendu (journal), juste avant de servir
function O.freeSync(bld)
    local p = bld.freePending
    if p ~= nil then
        bld.freePending = nil
        bld.free = p[1]
        p[1]:roll(p[2])
    end
end

-- état complet du parcours (avec les avertissements), à remettre par O.sync
function O.fullSnap(bld)
    return bld:snapshot()
end

-- sig : signature du morceau ; fn(a, b, c) : le morceau (4 résultats au plus, jamais modifiés par l'appelant)
function O.region(bld, sig, fn, a, b, c, container)
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    if rp == nil then
        return fn(a, b, c)
    end
    local function body()
        if not container then
            -- (container : morceau fait seulement d'autres morceaux, l'état est remis par le premier qui en a besoin)
            O.sync(bld)
            O.freeSync(bld)
        end
        local r1, r2, r3, r4 = fn(a, b, c)
        O.sync(bld)
        return O.fullSnap(bld), r1, r2, r3, r4
    end
    local ok, snap, r1, r2, r3, r4 = FPPlan.memoCall(sig, false, body)
    if not ok then
        error(snap, 0)
    end
    if rp.lastHit and snap then
        bld.pendingSnap = snap
    end
    -- (01/12) avancement du calcul (HUD « Calcul du plan… x % ») : un morceau de plus fait pour de vrai
    if not rp.lastHit and not container and rp.job ~= nil and rp.job.progressUnits ~= nil then
        rp.regionsDone = (rp.regionsDone or 0) + 1
        local p = 0.08 + 0.89 * math.min(1, rp.regionsDone / rp.job.progressUnits)
        if p > (rp.job.progress or 0) then
            rp.job.progress = p
        end
    end
    return r1, r2, r3, r4
end

-- suite de morceaux dont seul le dernier état sert (lignes d'un bloc) : l'état gardé du morceau d'avant est libéré
function O.regionChain(bld, prev)
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    if rp == nil then
        return nil
    end
    local e = rp.lastEntry
    if prev ~= nil and prev ~= e and prev.res ~= nil then
        prev.res[2] = false
    end
    return e
end

function Builder:polyline(pts, kind, opts)
    for _, p in ipairs(pts) do
        local o = opts
        if p.corner then
            o = {}
            for k, v in pairs(opts or {}) do
                o[k] = v
            end
            o.corner = true
        end
        self:lineTo(p.x, p.z, kind, o)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils : zone libre (déjà récoltée), grille de cases tamponnées
-- ------------------------------------------------------------------------------------------------------------
local Free = {}
Free.__index = Free

function O.newFree(boundary, tick)
    local x1, z1, x2, z2 = G().bbox({ boundary })
    local m = 10
    x1, z1, x2, z2 = x1 - m, z1 - m, x2 + m, z2 + m
    local cell = math.max(1, math.sqrt((x2 - x1) * (z2 - z1) / O.FREE_MAX_CELLS))
    local f = setmetatable({
        x0 = x1, z0 = z1, cell = cell,
        nx = math.ceil((x2 - x1) / cell), nz = math.ceil((z2 - z1) / cell),
        cells = {}, tick = tick,
    }, Free)
    f.fn = function(x, z)
        return f:isFree(x, z)
    end
    return f
end

function Free:isFree(x, z)
    local i = math.floor((x - self.x0) / self.cell)
    local j = math.floor((z - self.z0) / self.cell)
    if i < 0 or j < 0 or i >= self.nx or j >= self.nz then
        return false
    end
    return self.cells[j * self.nx + i + 1] == true
end

-- bande de demi-largeur h le long du segment a -> b
function Free:stamp(a, b, h)
    local dx, dz = b.x - a.x, b.z - a.z
    local L = math.sqrt(dx * dx + dz * dz)
    if L < 1e-6 then
        return
    end
    local ux, uz = dx / L, dz / L
    local nx, nz = -uz, ux
    local s = self.cell * 0.5
    local n = math.ceil(L / s)
    local m = math.ceil(2 * h / s)
    local cells, x0, z0, c, NX, NZ = self.cells, self.x0, self.z0, self.cell, self.nx, self.nz
    -- journal (calcul étalé sans coroutine) : cases nouvelles notées dans l'ordre, voir Free:roll
    local J = self.journal
    if J ~= nil then
        for q = #J, self.len + 1, -1 do
            J[q] = nil
        end
    end
    for k = 0, n do
        local t = L * k / n
        local px, pz = a.x + ux * t, a.z + uz * t
        for q = 0, m do
            local o = -h + 2 * h * q / m
            local i = math.floor((px + nx * o - x0) / c)
            local j = math.floor((pz + nz * o - z0) / c)
            if i >= 0 and j >= 0 and i < NX and j < NZ then
                local key = j * NX + i + 1
                if J == nil then
                    cells[key] = true
                elseif not cells[key] then
                    cells[key] = true
                    J[#J + 1] = key
                end
            end
        end
    end
    if J ~= nil then
        self.len = #J
    end
    if self.tick ~= nil then
        self.tick((n + 1) * (m + 1) / 8)
    end
end

-- (calcul étalé sans coroutine) remet la zone libre dans l'état où le journal avait n cases : la grille n'est jamais
-- copiée, les cases en trop sont retirées (ou remises tant que le journal les a encore)
function Free:roll(n)
    local J, cells = self.journal, self.cells
    if n > #J then
        error("zone libre : journal plus court que l'état demandé", 0)
    end
    for q = self.len, n + 1, -1 do
        cells[J[q]] = nil
    end
    for q = self.len + 1, n do
        cells[J[q]] = true
    end
    self.len = n
end

-- copie de la zone libre dans son état à n cases (essai d'un autre ordre des blocs)
function O.forkFree(f, n)
    local g = O.newFree0(f)
    g.journal, g.len = {}, n
    for q = 1, n do
        local key = f.journal[q]
        g.journal[q] = key
        g.cells[key] = true
    end
    return g
end

function O.newFree0(f)
    local g = setmetatable({ x0 = f.x0, z0 = f.z0, cell = f.cell, nx = f.nx, nz = f.nz, cells = {}, tick = f.tick }, Free)
    g.fn = function(x, z)
        return g:isFree(x, z)
    end
    return g
end

function Free:stampLoop(path, h)
    local n = #path
    for i = 1, n do
        self:stamp(path[i], path[i % n + 1], h)
    end
end
