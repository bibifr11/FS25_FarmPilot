-- ============================================================================================================
-- FarmPilot : FieldPlanOrder.lua
-- Ordre de travail et points de passage d'un véhicule : carré d'entrée, fourrières, îlots, blocs, sortie.
-- 17/11/2026
--
-- Règles appliquées :
-- - fourrières d'abord (récolte, traitement, fumier, herbe, rouleau, broyeur) : tours de l'extérieur vers l'intérieur,
--   puis tours d'îlots, puis les blocs ; sinon (sol, semis) : blocs, tours d'îlots, puis tours de l'intérieur vers
--   l'extérieur, le dernier tour finissant près de l'entrée ;
-- - chaque tour commence au plus près de l'endroit où l'on est ; passage au tour suivant par une diagonale
--   (outil baissé), un peu en avant ;
-- - ordre des blocs et coin d'attaque : calcul exact (programmation dynamique sur les sous-ensembles, jusqu'à
--   10 blocs ; au-delà, le plus proche d'abord) ; départ au plus près, fin au plus près de l'entrée ; aucun tirage ;
-- - liaisons entre blocs : par la fourrière la plus intérieure (outil levé, kind = "link") ;
-- - demi-tours de bout de passe et coins vifs de fourrière : catalogue de manœuvres FPManeuver.best(ctx) quand il
--   est chargé (kind = "turn", reverse = true sur les reculs, maneuver = nom du candidat) ; sinon Dubins au rayon
--   du véhicule ; candidat invalide (ou aucun) : avertissement avec la position, points marqués invalid = true ;
-- - points de manœuvre : x, z = centre de l'outil (tracé du catalogue simulé à nouveau, même pas, mêmes points),
--   tx, tz = tracteur (essieu arrière) rendu par le catalogue ; reverse = le morceau qui mène au point est en recul ;
-- - baisse / levée de l'outil : aux bouts du travail (convention du plan) ; les drapeaux lower / raise des points
--   d'une manœuvre ne sont pas repris ;
-- - coin vif de fourrière (corner = true, réglage cornerStyle « droit » ou coin trop serré) : la passe est coupée
--   au point de levée du candidat (startTool), reprise au point de baisse (endTool) ; coin arrondi du catalogue
--   (working) : l'outil reste baissé sur l'arc ; ctx.cornerBounds = bord extérieur du tour en cours ;
--   sans catalogue : côté qui arrive prolongé d'une demi-largeur / sin(angle), reprise juste après la bande faite ;
-- - bordure praticable (input.outside, fonction facultative) passée au catalogue (ctx.outside) ;
-- - rowConflict (attelage déjà hors zone en bout de passe) : passe raccourcie d'environ outil -> bout du tracteur
--   + marge, manœuvre redemandée ; le manque reste compté (la couverture lit les points) ; lowerEarly : baisse à
--   l'entrée de l'outil dans la passe suivante ;
-- - standingCrop = false (rouleau, broyeur, faneuse, andaineur : aucune culture debout à protéger) : pas de zone
--   libre, les manœuvres peuvent passer partout dans le champ ;
-- - récolte (fourrières d'abord) : zone libre pour les manœuvres = ce qui est déjà récolté selon l'ordre du plan
--   (grille légère : chaque morceau travaillé outil baissé y est tamponné au fil de l'assemblage, et toutes les
--   fourrières au début des rangs) ; ailleurs : pas de restriction de culture (free = nil) ; (17/11) hors récolte, la
--   bande d'une demi-largeur le long du contour (coins arrondis de la fourrière extérieure) compte aussi comme libre ;
-- - décalage latéral de l'outil (offsetX, + = gauche) : les points restent la ligne de travail de l'outil ; chaque
--   point reçoit aussi tx, tz = position du tracteur (outil − offsetX × gauche du véhicule ; en recul le véhicule
--   regarde à l'opposé du déplacement) ; dans les manœuvres, tracteur du catalogue tel quel (le catalogue tient compte de offsetX) ;
-- - outil : lower = true au premier point d'une passe, raise = true au dernier ; la récolte entre outil baissé
--   depuis l'entrée ;
-- - andaineur latéral (job.windrowSide) : coin d'attaque de chaque bloc choisi pour que l'andain tombe du côté des
--   lignes suivantes (FieldPlanGrass.lua) ;
-- - finishAtEntry : le dernier passage continue outil baissé jusqu'à l'entrée (kind = "exit") ;
-- - endPoint (« Finir ici ») : fin des blocs pesée END_WEIGHT fois plus que le trajet, dernier tour (sol) fini à sa
--   hauteur ; l'ordre des fourrières / lignes reste celui de l'outil ;
-- - startPoint (« Commencer ici ») : le plan commence directement au départ, sans trajet depuis l'entrée (l'approche
--   est celle de la tâche, par le chercheur de chemin : jamais de culture debout traversée) ; fourrières d'abord :
--   premier tour commencé à hauteur du point ; sinon départ des blocs pesé END_WEIGHT fois ; fin près de l'entrée ;
-- - entrySquare : carré de 20 × 20 m récolté d'abord à l'entrée (kind = "entry"), par le premier véhicule seulement ;
-- - points tous les 4 m en ligne droite, plus serrés en courbe.
--
-- Branché par : FieldPlanGenerator.lua (table globale FPPlanOrder).
-- ============================================================================================================

FPPlanOrder = {}
local O = FPPlanOrder

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
O.STEP = 4.0              -- m entre deux points en ligne droite (lignes)
O.HEADLAND_STEP = 3.0     -- (17/11) m entre deux points sur les fourrières (plus serrés sur les arcs : 1 m)
O.CURVE_STEP = 1.5        -- m entre deux points dans un demi-tour
O.MERGE = 0.2             -- m : points plus proches fusionnés
O.LIVE_MARK = 0.3         -- m : (23/11) repère du demi-tour sur place après la fin du rang
O.VINE_PLAN_TURNS = false -- (05/12) vigne : aucun demi-tour dans le plan (ni aperçu, ni essai), seulement le repère liveTurn ; calculé sur place au bout de la ligne
-- [FP-DEBUT plan-lignes-seules] toutes les machines : aucun demi-tour de bout de ligne dans le plan (ni aperçu, ni
-- essai, ni raccourci de ligne), seulement le repère liveTurn ; calculé sur place au bout de la ligne
O.PLAN_TURNS = false
-- [FP-FIN plan-lignes-seules]
-- [FP-DEBUT plan-sans-manoeuvre] toutes les machines hors vigne : aucune manœuvre de coin ni de passage de tour dans le
-- plan ; virage de fourrière jusqu'à CORNER_STOP_DEG arrondi au rayon de braquage, outil baissé ; plus fermé : point
-- d'arrêt (planStop) et repère liveTurn, la manœuvre est calculée sur place par la machine
O.PLAN_CORNERS = false
O.CORNER_STOP_DEG = 45
O.CORNER_ARC_STEP = 1.0   -- m entre deux points d'un virage arrondi
-- [FP-FIN plan-sans-manoeuvre]
O.LIVE_TURNS = true       -- (23/11, 1.2.5.0) demi-tours de bout de ligne calculés sur place, pas écrits dans le plan
O.EXACT_MAX_BLOCKS = 10
O.SQUARE_SIZE = 20
O.FREE_MAX_CELLS = 300000 -- cases au plus dans la grille de zone libre (cases de 1 m ou plus)
O.MAX_WARNINGS = 8        -- avertissements de manœuvre détaillés par véhicule (au-delà : un résumé)
O.MANEUVER_COST = 60      -- opérations comptées par appel au catalogue de manœuvres
O.INVALID_SHORTEN_STEP = 3   -- m : (28/11) pas de raccourcissement des deux passes quand aucun demi-tour ne tient
O.INVALID_SHORTEN_TRIES = 6  -- au plus 18 m
O.CONFLICT_MARGIN = 0.5   -- m ajoutés quand une passe est raccourcie pour laisser place à l'attelage
O.FLAT_CORNER_DEG = 25    -- (18/11) coin vif dont le virage net (mesuré sur une largeur d'outil de part et d'autre)
                          -- est sous cet angle : pas de manœuvre, la fourrière continue (arrondi au rayon : manque < 0,5 m²)
O.CORNER_REACH = 2        -- (18/11) une manœuvre de coin ne s'éloigne pas du coin de plus de CORNER_REACH × (largeur
                          -- + rayon) : coin carré normal d'un outil traîné 8,7 m au rayon 6,6 m = 23 m, limite 30,6 m
O.BACKTRACK_TOL = 0.3     -- (18/11) m : point de fourrière en arrière du dernier point posé (contresens) au-delà : retiré

-- (18/11) trace [FP-Plan] (générateur chargé ou non)
local function plog(fmt, ...)
    if FPPlan ~= nil and FPPlan.log ~= nil then
        FPPlan.log(fmt, ...)
    end
end
O.OUTSIDE_BAND = 6.0      -- m de bordure praticable hors du champ (quand input.outside le permet)
O.FREE_END_WEIGHT = 0.1   -- (17/11) fourrières d'abord sans fin imposée : poids de la fin près de l'entrée
O.END_WEIGHT = 20         -- « Finir ici » : poids de la distance fin -> point choisi dans l'ordre des blocs

local function G()
    return FPPlanGeometry
end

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

-- ------------------------------------------------------------------------------------------------------------
-- Outils : manœuvres (bouts de rang, coins de fourrière)
-- ------------------------------------------------------------------------------------------------------------
local function unit(h)
    return { x = math.cos(h), z = math.sin(h) }
end

function O.callCatalog(bld, from, h0, to, h1, corner, style)
    -- (05/12, vigne 249 : chaque demi-tour invalide coûte 2 à 14 s, essayé deux fois de suite : essai puis manœuvre) vigne :
    -- dernier appel gardé, rendu tel quel si rien n'a bougé (mêmes points, même plan en cours)
    local key = nil
    if bld.job ~= nil and bld.job.vine ~= nil then
        key = string.format("%.3f|%.3f|%.4f|%.3f|%.3f|%.4f|%s|%s|%d", from.x, from.z, h0, to.x, to.z, h1, tostring(corner),
            tostring(style), #bld.wps)
        local last = bld.ccLast
        if last ~= nil and last.key == key then
            return last[1], last[2], last[3], last[4]
        end
    end
    local r1, r2, r3, r4 = O.callCatalog0(bld, from, h0, to, h1, corner, style)
    if key ~= nil then
        bld.ccLast = { key = key, r1, r2, r3, r4 }
    end
    return r1, r2, r3, r4
end

function O.callCatalog0(bld, from, h0, to, h1, corner, style)
    local M = FPManeuver
    if M == nil or M.best == nil then
        return nil, nil, false, nil
    end
    local job = bld.job
    if bld.freePending ~= nil then
        O.freeSync(bld)
    end
    local ctx = {
        from = { x = from.x, z = from.z, dir = unit(h0) },
        to = { x = to.x, z = to.z, dir = unit(h1) },
        turnRadius = bld.radius,
        sideEntry = bld.sideEntry, -- (03/12) prétailleuse : passe suivante commencée à l'essieu au premier pied (O.sideEntryAdvance)
        width = bld.width,
        frontMarker = bld.vehicle.frontMarker,
        backMarker = bld.vehicle.backMarker,
        hitch = bld.vehicle.hitch,
        offsetX = bld.vehicle.offsetX or 0,
        sideToolX = bld.vehicle.sideToolX,
        vineRows = O.vineRowsOf(bld), -- (03/12) vigne : jamais de recul dans un couloir (FPManeuverCheck)
        vineSpacing = job.vine ~= nil and job.vine.spacing or nil, -- (04/12) demi-tour en étoile : largeur des couloirs
        starCache = job.vine ~= nil and O.starCacheOf(job) or nil, -- (04/12) demi-tour en étoile : une recherche par bout
        tractor = bld.vehicle.tractor,
        canReverse = bld.vehicle.canReverse,
        field = job.boundary,
        islands = job.islandPolys or {},
        free = bld.free ~= nil and bld.free.fn or nil,
        corner = corner == true,
        cornerStyle = corner and (style or job.cornerStyle) or nil,
        cornerBounds = corner and bld.ringBounds or nil,
        cornerRoom = corner and bld.cornerRoom or nil, -- (18/11) longueur des deux côtés du coin, voir FieldPlanAutoCorner.lua
        cornerConcave = corner and bld.cornerConcave or nil, -- [FP plan-coin-rentrant] coin rentrant du tour (O.ring)
        harvest = corner == true and job.harvest == true or nil, -- (21/11, 1.1.9.5) récolte : coin manqué plus cher (MISS_PEN_HARVEST)
        outside = job.outside,
        obstacleAt = job.obstacleAt, -- (21/11, 1.1.9.7) obstacle fixe touché par la manœuvre près du bord : candidat refusé
        obstacleCache = job.obstacleCache,
        obstHalf = job.vine ~= nil and FPManeuverCheck ~= nil and FPManeuverCheck.OBST_HALF_VINE or nil, -- (03/12) vigne : marge 0,25 m
        tick = bld.tick,
        frontCorner = corner == true and job.chopper == true or nil, -- (18/11) ensileuse, voir FieldPlanChopperCorner.lua
        rootTurn = (corner ~= true and job.rootEntry == true) or nil, -- [FP arracheuse-demi-tours] entrée en avant (FPManeuver)
        rootCorner = (corner == true and job.rootEntry == true) or nil, -- [FP arracheuse-coin-recul] coin de fourrière d'arracheuse
        -- [FP arracheuse-coin-debord] coin d'arracheuse : le 1er tour roule déjà jusqu'à son débord hors du contour
        -- (réglage « Débord 1re fourrière »), roues comprises (+ 0,3 m, marge des roues du contrôle) ; même bande
        -- permise aux manœuvres du coin, même là où la bordure est refusée (champ voisin collé) ; jamais en Strict
        -- (sortie du champ interdite)
        edgeTol = (corner == true and job.rootEntry == true and job.strict ~= true and (job.outerOverlap or 0) > 0)
            and (job.outerOverlap + 0.3) or nil,
    }
    -- [FP-DEBUT arracheuse-coin-recherche] coin d'arracheuse cherché pas à pas : une recherche par coin et par plan
    if ctx.rootCorner and ctx.starCache == nil then
        ctx.starCache = O.starCacheOf(job)
    end
    -- [FP-FIN arracheuse-coin-recherche]
    -- (01/12) vigne : arrivée alignée dans le rang suivant (FPManeuver.bestAligned)
    local entryMins = job.vine ~= nil and FPPlanVines ~= nil and not corner and FPPlanVines.ENTRY_ALIGN or nil
    local best = entryMins ~= nil and function(cx) return M.bestAligned(cx, entryMins) end or M.best
    -- (29/11, champ 13 : jeu figé 30 s pendant le calcul) en jeu, pas de pause possible dans un pcall : le catalogue
    -- (99 % du calcul) tournait d'une traite. (30/11) appel protégé avec pauses (FPPlan.pcallYield) : pauses permises,
    -- une erreur du catalogue reste limitée à cette manœuvre.
    local direct = bld.tick ~= nil and FPPlan ~= nil and FPPlan.pcallYield ~= nil and not FPPlan.yieldInPcall()
        and FPPlan.canPause ~= nil and FPPlan.canPause()
    ctx.direct = direct or nil
    local ok, c, w
    if FPPlan ~= nil and FPPlan.rp ~= nil then
        -- (30/11 soir) calcul étalé sans coroutine : une manœuvre = une unité gardée (FPPlan.memoCall)
        ok, c, w = FPPlan.memoCall(string.format("best|%.2f|%.2f|%.2f|%.2f|%.3f|%.3f|%s|%s|%s", from.x, from.z, to.x, to.z, h0, h1,
            tostring(corner), tostring(ctx.cornerStyle), tostring(FPManeuver ~= nil and FPManeuver.FWD_ENTRY_MAX)) .. (entryMins ~= nil and "|vigneAxe" or ""), true, best, ctx)
    elseif direct then
        ok, c, w = FPPlan.pcallYield(best, ctx)
    else
        ok, c, w = pcall(best, ctx)
    end
    if bld.tick ~= nil then
        bld.tick(O.MANEUVER_COST)
    end
    if not ok then
        return nil, tostring(c), true, ctx
    end
    if c ~= nil and (type(c.waypoints) ~= "table" or #c.waypoints == 0) then
        return nil, w or "candidat vide", true, ctx
    end
    return c, w, true, ctx
end

-- points d'un candidat : x, z = centre de l'outil ; tx, tz = tracteur (essieu arrière) quand le catalogue le donne.
-- Le catalogue rend le tracteur : le tracé est simulé à nouveau (même pas, mêmes points gardés) pour avoir l'outil.
function O.candidatePoints(bld, ctx, cand)
    local S, K, C = FPManeuverShapes, FPManeuverKinematics, FPManeuverCheck
    local out = {}
    if cand.segs ~= nil and cand.start ~= nil and S ~= nil and K ~= nil and C ~= nil and S.integrate ~= nil
        and K.simulate ~= nil and K.model ~= nil then
        local pts = S.integrate(cand.start.x, cand.start.z, cand.start.h, cand.segs, ctx.turnRadius, C.SAMPLE_STEP)
        local poses = K.simulate(K.model(ctx), pts)
        local keep = math.max(1, math.floor(S.STEP / C.SAMPLE_STEP + 0.5))
        local np = #pts
        for i = 1, np do
            local p = pts[i]
            if (i - 1) % keep == 0 or i == np or pts[i + 1].seg ~= p.seg then
                local q = poses[i]
                out[#out + 1] = { x = q.tx, z = q.tz, tx = p.x, tz = p.z, reverse = i > 1 and p.reverse == true }
            end
        end
        if cand.workFwd and C.markForwardLower ~= nil then
            C.markForwardLower(out) -- (18/11) ensileuse : bec baissé dès la marche avant, levé avant chaque recul
        end
        if bld.tick ~= nil then
            bld.tick(np)
        end
        return out
    end
    for _, p in ipairs(cand.waypoints) do
        out[#out + 1] = { x = p.x, z = p.z, reverse = p.reverse == true }
    end
    return out
end

local function warnManeuver(bld, text)
    local st = bld.stats
    st.warned = st.warned + 1
    if st.warned <= O.MAX_WARNINGS and bld.warnings ~= nil then
        bld.warnings[#bld.warnings + 1] = text
    end
end

-- ajoute les points d'un candidat (sans ceux qui tombent sur from / to) ; renvoie true s'il y a un recul
local function emit(bld, pts, from, to, kind, extra)
    local hasReverse = false
    local n = #pts
    for k, p in ipairs(pts) do
        local skip = (k == 1 and math.abs(p.x - from.x) + math.abs(p.z - from.z) < O.MERGE)
            or (k == n and math.abs(p.x - to.x) + math.abs(p.z - to.z) < O.MERGE)
        if skip and k == n and p.reverse then
            -- arrivée en recul sur le point d'arrivée (posé ensuite par l'appelant) : il garde le sens du morceau
            bld.pendingReverse = true
            hasReverse = true
        end
        if not skip then
            local opts = { reverse = p.reverse }
            for key, v in pairs(extra) do
                opts[key] = v
            end
            local wp = bld:point(p.x, p.z, kind, opts)
            if p.reverse then
                wp.reverse = true
                hasReverse = true
            end
            if p.lower then
                wp.lower = true -- (18/11) ensileuse : baisse et levée dans la manœuvre (FieldPlanChopperCorner.lua)
            end
            if p.raise then
                wp.raise = true
            end
            if p.tx ~= nil then
                wp.tx, wp.tz, wp.tractorSet = p.tx, p.tz, true
            end
        end
    end
    return hasReverse
end

-- bilan et avertissements d'une manœuvre
local function account(bld, cand, why, present, where, what, hasReverse)
    local st = bld.stats
    st.count = st.count + 1
    if hasReverse then
        st.reverse = st.reverse + 1
    end
    if not present then
        return
    end
    if cand == nil then
        st.invalid = st.invalid + 1
        warnManeuver(bld, string.format("%s %s : aucune manœuvre (%s), demi-tour simple à vérifier", what, where, tostring(why or "?")))
    elseif cand.valid == false then
        st.invalid = st.invalid + 1
        warnManeuver(bld, string.format("%s %s : manœuvre %s invalide (%s)", what, where, tostring(cand.kind),
            tostring(cand.reason or why or "?")))
    end
end

-- repli : Dubins au rayon du véhicule (outil levé)
local function dubinsTurn(bld, from, h0, to, h1, invalid)
    local pts = G().dubins(from, h0, to, h1, bld.radius, O.CURVE_STEP)
    for k = 1, #pts - 1 do
        local wp = bld:point(pts[k].x, pts[k].z, "turn", nil)
        if invalid then
            wp.invalid = true
        end
    end
end

-- manœuvre de bout de rang de (from, cap h0) à (to, cap h1) : points kind = "turn" entre les deux (ni from ni to)
-- longueur à retirer d'une passe en conflit : de l'outil à l'avant (ou l'arrière) du tracteur, plus une marge
function O.conflictLength(ctx)
    local K = FPManeuverKinematics
    if K == nil or K.model == nil then
        return (ctx.width or 6) + O.CONFLICT_MARGIN
    end
    local m = K.model(ctx)
    return math.abs(m.a) + math.max(m.tf or 0, m.trr or 0) + O.CONFLICT_MARGIN
end

O.ENTRY_LOWER_TOL = 0.3 -- m : (18/11) entrée en avant d'un outil traîné, écart latéral de l'outil à la baisse

-- recule la fin de la passe en cours de s m (points retirés, nouvelle fin outil levé) ; renvoie la nouvelle fin
function O.shortenEnd(bld, s)
    local i0 = bld.rowStartIndex
    local wps = bld.wps
    if i0 == nil or wps[i0] == nil then
        return nil
    end
    local a, b = wps[i0], wps[#wps]
    local L = G().dist(a, b)
    local newLen = L - s
    if newLen < bld.width then
        return nil
    end
    local ux, uz = (b.x - a.x) / L, (b.z - a.z) / L
    while #wps > i0 + 1 and ((wps[#wps].x - a.x) * ux + (wps[#wps].z - a.z) * uz) > newLen - 1e-6 do
        wps[#wps] = nil
    end
    local e = bld:point(a.x + ux * newLen, a.z + uz * newLen, "row", { block = b.block })
    e.raise = true
    return { x = e.x, z = e.z }
end

-- manœuvre de bout de rang de (from, cap h0) à (to, cap h1) : points kind = "turn" entre les deux (ni from ni to).
-- rowConflict (l'attelage est déjà hors zone en fin de passe ou à l'entrée de la suivante) : fin de la passe
-- reculée, puis début de la suivante avancé, d'environ la distance outil -> bout du tracteur, et nouvel essai ;
-- lowerEarly : la coupe entre baissée dans la passe suivante puis recule, la baisse est mise à son entrée.
-- Renvoie le début de la passe suivante (avancé ou non) et true si l'outil est déjà baissé.
-- (03/12, vigne 249, demi-tour à la main au bout côté muret) prétailleuse portée à l'avant : le tracteur est droit dès
-- que ses roues arrière entrent dans le rang ; l'outil (toujours en route) entre en finissant le virage. La passe
-- suivante commence donc essieu arrière au premier pied (outil à zc devant), au lieu de tout l'attelage aligné avant
-- le rang (4,7 m de plus, pas la place devant un muret). Rend la distance d'avance le long de la passe, ou 0.
O.SIDE_ENTRY_SCAN = 14   -- m : premier pied cherché jusque-là devant le début de la passe
O.SIDE_ENTRY_STEP = 0.1
-- (04/12) demi-tours en étoile déjà cherchés pendant ce calcul (FPManeuver, starTurn1)
function O.starCacheOf(job)
    -- calcul étalé : la table du job est refaite à chaque image ; gardée dans le calcul en cours
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    if rp ~= nil then
        rp.starCache = rp.starCache or {}
        return rp.starCache
    end
    job.starCache = job.starCache or {}
    return job.starCache
end

function O.vineRowsOf(bld)
    local job = bld.job
    if job == nil or job.vine == nil or FPPlanVines == nil or FPPlanVines.rowTest == nil then
        return nil
    end
    bld.vineRowsTest = bld.vineRowsTest or FPPlanVines.rowTest(job.vine)
    return bld.vineRowsTest
end

function O.sideEntryAdvance(bld, to, h1)
    local job, veh = bld.job, bld.vehicle
    if job == nil or job.vine == nil or veh == nil or veh.sideToolX == nil or FPPlanVines == nil or FPPlanVines.rowTest == nil then
        return 0
    end
    local fm, bm = tonumber(veh.frontMarker), tonumber(veh.backMarker)
    if fm == nil or bm == nil or bm <= 0 or fm <= bm then
        return 0 -- outil pas devant le tracteur
    end
    local zc = (fm + bm) / 2
    bld.sideRowTest = bld.sideRowTest or FPPlanVines.rowTest(job.vine)
    local test = bld.sideRowTest
    local dx, dz = math.cos(h1), math.sin(h1)
    local half = (job.vine.spacing or 3) / 2
    local s = 0
    while s <= O.SIDE_ENTRY_SCAN do
        local x, z = to.x + s * dx, to.z + s * dz
        if test(x - dz * half, z + dx * half) or test(x + dz * half, z - dx * half) then
            -- s : ROW_END_CLEAR avant le premier pied d'un des deux rangs du couloir ; essieu arrière au pied = outil à zc devant
            return math.max(0, s + FPPlanVines.ROW_END_CLEAR + zc)
        end
        s = s + O.SIDE_ENTRY_STEP
    end
    return 0
end

-- [FP-DEBUT plan-sans-manoeuvre]
-- repère de manœuvre LIVE_MARK m après le dernier point posé, au cap h0 : point d'arrêt (planStop) pour un coin, point
-- de manœuvre (planTurn) pour un bout de ligne ou un passage de tour ; mêmes repères que FieldPlanCourse.lua
function O.turnMark(bld, h0, why)
    local b = bld:last()
    if b == nil then
        return
    end
    if why == "coin" then
        b.planStop = true
    else
        b.planTurn = true
    end
    bld:point(b.x + O.LIVE_MARK * math.cos(h0), b.z + O.LIVE_MARK * math.sin(h0), "turn",
        { liveTurn = true, maneuver = "live", preview = {}, courseMark = why })
    bld.stats.liveOnly = (bld.stats.liveOnly or 0) + 1
end

-- longueur droite déjà posée, outil baissé, derrière le dernier point (cap h0, même passe)
function O.straightBehind(bld, p, h0)
    local wps = bld.wps
    local far = 0
    for k = #wps, 1, -1 do
        local w = wps[k]
        if w.row ~= bld.pass or w.kind ~= "headland" then
            break
        end
        local dx, dz = p.x - w.x, p.z - w.z
        local along = dx * math.cos(h0) + dz * math.sin(h0)
        if along < far - 0.01 or math.abs(-dx * math.sin(h0) + dz * math.cos(h0)) > O.MERGE then
            break
        end
        far = along
        if w.lower then
            break
        end
    end
    return far
end

-- coin d'un tour sans manœuvre calculée : arrondi au rayon de braquage (virage peu fermé, ou coins « arrondi » choisis),
-- s'il a la place sur les deux côtés ; sinon point d'arrêt au sommet et repère, le côté suivant repart du sommet
function O.cornerPlain(bld, p, h0, h1, o)
    local turn = G().wrap(h1 - h0)
    local phi = math.abs(turn)
    local R = bld.radius or 0
    local ring = { ring = o.ring, island = o.island }
    if phi <= math.rad(O.CORNER_STOP_DEG) or bld.job.cornerStyle == "arrondi" then
        local t = R * math.tan(math.min(phi, math.rad(179)) / 2)
        if t <= O.straightBehind(bld, p, h0) + 0.05 and t <= (o.fanAhead or 0) + 0.05 then
            local wps = bld.wps
            local sx, sz = p.x - t * math.cos(h0), p.z - t * math.sin(h0)
            while #wps > 1 and wps[#wps].row == bld.pass and not wps[#wps].lower
                and (wps[#wps].x - sx) * math.cos(h0) + (wps[#wps].z - sz) * math.sin(h0) > 0.05 do
                wps[#wps] = nil
            end
            bld:lineTo(sx, sz, "headland", ring, O.HEADLAND_STEP)
            local sg = turn > 0 and 1 or -1
            local cx, cz = sx - sg * R * math.sin(h0), sz + sg * R * math.cos(h0)
            local n = math.max(1, math.ceil(R * phi / O.CORNER_ARC_STEP))
            for k = 1, n do
                local h = h0 + turn * k / n
                bld:point(cx + sg * R * math.sin(h), cz - sg * R * math.cos(h), "headland", ring)
            end
            return
        end
    end
    o.corner = true
    bld:lineTo(p.x, p.z, "headland", o, O.HEADLAND_STEP)
    bld:last().raise = true
    O.turnMark(bld, h0, "coin")
    bld:point(p.x, p.z, "headland", { ring = o.ring, island = o.island, lower = true })
    plog("coin (%.1f, %.1f) du tour %s, virage %.0f° : point d'arrêt, manœuvre calculée sur place", p.x, p.z,
        tostring(o.ring or o.island), math.deg(phi))
end
-- [FP-FIN plan-sans-manoeuvre]

function O.maneuver(bld, from, h0, to, h1, nextEnd)
    local to0 = to
    local adv = O.sideEntryAdvance(bld, to, h1)
    if adv > 0.05 then
        to = { x = to.x + adv * math.cos(h1), z = to.z + adv * math.sin(h1) }
    end
    bld.sideEntry = adv > 0.05 and adv or nil
    if bld.sideEntry ~= nil and bld.stats ~= nil then
        -- couverture : l'outil (toujours en route) travaille ce bout en finissant le virage (FieldPlanGenerator, 6.)
        bld.stats.sideCover = bld.stats.sideCover or {}
        local sc = bld.stats.sideCover
        sc[#sc + 1] = { to0.x, to0.z, to.x, to.z }
    end
    if bld.job ~= nil and bld.job.vine ~= nil and not O.VINE_PLAN_TURNS then
        -- (05/12) vigne comme en champ : le plan ne range que les passes ; au bout de la ligne un repère seul, le demi-tour
        -- est calculé sur place depuis la vraie pose du tracteur (FieldWorkTask:checkManeuver)
        local mx, mz = from.x + O.LIVE_MARK * math.cos(h0), from.z + O.LIVE_MARK * math.sin(h0)
        bld:point(mx, mz, "turn", { liveTurn = true, vineLive = true, maneuver = "live", preview = {} })
        plog("vigne : bout de ligne (%.1f, %.1f) cap %.0f° -> début (%.1f, %.1f) cap %.0f° : demi-tour calculé sur place, pas dans le plan",
            from.x, from.z, math.deg(h0), to.x, to.z, math.deg(h1))
        return to, false
    end
    -- [FP-DEBUT plan-lignes-seules] toutes les machines comme la vigne : le plan ne range que les passes ; au bout de la
    -- ligne un repère seul, le demi-tour est calculé sur place depuis la vraie pose de la machine
    if not O.PLAN_TURNS then
        O.turnMark(bld, h0, "bout de ligne") -- [FP plan-sans-manoeuvre]
        plog("bout de ligne (%.1f, %.1f) cap %.0f° -> début (%.1f, %.1f) cap %.0f° : demi-tour calculé sur place, pas dans le plan",
            from.x, from.z, math.deg(h0), to.x, to.z, math.deg(h1))
        return to, false
    end
    -- [FP-FIN plan-lignes-seules]
    local cand, why, present, ctx = O.callCatalog(bld, from, h0, to, h1, false)
    local tries = 0
    -- (05/12, vigne 249 : rang 1 arrêté 8,8 m avant le bout côté muret, « l'attelage y est deja dans un ilot ») vigne :
    -- la passe va toujours jusqu'au piquet de tête, jamais raccourcie pour l'attelage (le tracteur est dans le couloir)
    if bld.job ~= nil and bld.job.vine ~= nil then
        tries = 2
    end
    while cand ~= nil and cand.rowConflict ~= nil and tries < 2 do
        tries = tries + 1
        local sLen = O.conflictLength(ctx)
        local moved = false
        if tries == 1 then
            local e = O.shortenEnd(bld, sLen)
            if e ~= nil then
                from, moved = e, true
            end
        elseif nextEnd ~= nil and G().dist(to, nextEnd) > sLen + bld.width then
            to = { x = to.x + sLen * math.cos(h1), z = to.z + sLen * math.sin(h1) }
            moved = true
        end
        if moved then
            bld.stats.shortened = bld.stats.shortened + 1
            cand, why, present, ctx = O.callCatalog(bld, from, h0, to, h1, false)
        end
    end
    -- (28/11) aucun demi-tour valide en bout de ligne (champ 58, semoir rayon 13,5 m) : les deux passes sont
    -- raccourcies pas à pas jusqu'à ce qu'un demi-tour tienne dans le champ ; sinon tout est remis comme avant
    -- (04/12) vigne : jamais (la passe va jusqu'au piquet de tête, et chaque essai raté refait tout le catalogue)
    if cand ~= nil and cand.valid == false and bld.rowStartIndex ~= nil and not (bld.job ~= nil and bld.job.vine ~= nil) then
        local i0 = bld.rowStartIndex
        local saved = {}
        for k = i0, #bld.wps do
            saved[#saved + 1] = bld.wps[k]
        end
        local from0, to0, total = from, to, 0
        local found = false
        for _ = 1, O.INVALID_SHORTEN_TRIES do
            local e = O.shortenEnd(bld, O.INVALID_SHORTEN_STEP)
            if e == nil then
                break
            end
            total = total + O.INVALID_SHORTEN_STEP
            from = e
            if nextEnd ~= nil and G().dist(to0, nextEnd) > total + bld.width then
                to = { x = to0.x + total * math.cos(h1), z = to0.z + total * math.sin(h1) }
            end
            local c2, w2, p2, ctx2 = O.callCatalog(bld, from, h0, to, h1, false)
            if c2 ~= nil and c2.valid ~= false then
                cand, why, present, ctx = c2, w2, p2, ctx2
                found = true
                break
            end
        end
        if found then
            bld.stats.shortened = bld.stats.shortened + 1
            plog("bout de ligne (%.1f, %.1f) : aucun demi-tour dans le champ, lignes raccourcies de %.0f m : %s valide",
                from0.x, from0.z, total, tostring(cand.kind))
        else
            for k = #bld.wps, i0, -1 do
                bld.wps[k] = nil
            end
            for k, w in ipairs(saved) do
                bld.wps[i0 + k - 1] = w
            end
            from, to = from0, to0
        end
    end
    -- (18/11) entrée en avant (outil traîné) : la passe suivante doit être assez longue pour l'avance, sinon le
    -- recul court est gardé
    if cand ~= nil and cand.entryAdvance ~= nil and nextEnd ~= nil
        and G().dist(to, nextEnd) < cand.entryAdvance + (bld.width or 0) and FPManeuver ~= nil then
        local keep = FPManeuver.FWD_ENTRY_MAX
        FPManeuver.FWD_ENTRY_MAX = -1
        -- appel protégé : le réglage est remis même si le calcul étalé s'arrête ici (FPPlan.PAUSE)
        local okC, c2, w2, p2, ctx2 = pcall(O.callCatalog, bld, from, h0, to, h1, false)
        FPManeuver.FWD_ENTRY_MAX = keep
        if not okC then
            error(c2, 0)
        end
        if c2 ~= nil then
            plog("bout de ligne (%.1f, %.1f) : passe suivante trop courte pour entrer en avant, %s gardé", from.x, from.z,
                tostring(c2.kind))
            cand, why, present, ctx = c2, w2, p2, ctx2
        end
    end
    local where = string.format("(%.0f, %.0f)", from.x, from.z)
    local hasReverse = false
    local early = false
    if O.LIVE_TURNS then
        -- (23/11, 1.2.5.0) demi-tour calculé sur place : un seul repère entre la fin du rang et le début du suivant ;
        -- le tracteur calcule sa manœuvre en y arrivant, depuis sa vraie pose (FieldWorkTask:checkManeuver). Les points
        -- du candidat font l'aperçu (preview), rangé avec le plan et écrit dans son fichier (FPPlanStore) ; en vigne il est
        -- roulé tel quel (FieldWorkTaskObstacle.lua)
        local preview = {}
        if cand ~= nil and ctx ~= nil then
            local okP, pts
            if FPPlan.rp ~= nil then
                okP, pts = FPPlan.memoCall("pts", true, O.candidatePoints, bld, ctx, cand) -- (30/11 soir) unité gardée, calcul étalé sans coroutine
            else
                okP, pts = FPPlan.pcallYield(O.candidatePoints, bld, ctx, cand) -- (30/11) candidatePoints fait des pauses (bld.tick) : pas dans un pcall simple
            end
            if okP and type(pts) == "table" then
                for _, p in ipairs(pts) do
                    preview[#preview + 1] = { x = p.x, z = p.z, tx = p.tx, tz = p.tz, reverse = p.reverse == true } -- [FP Vigne-demi-tour-plan] tracteur aussi
                    hasReverse = hasReverse or p.reverse == true
                end
            end
        end
        -- repère juste après la fin du rang, dans son prolongement (le milieu entre deux rangs éloignés peut tomber hors
        -- du champ, par ex. entre les deux bras d'un champ en U)
        local mx, mz = from.x + O.LIVE_MARK * math.cos(h0), from.z + O.LIVE_MARK * math.sin(h0)
        -- startsReverse : la manœuvre prévue commence par un recul, le rang se finit à l'arrêt (sinon le tracteur arrive
        -- au bout à pleine vitesse et dépasse de plusieurs mètres avant de reculer)
        local startsReverse = preview[2] ~= nil and preview[2].reverse == true
        bld:point(mx, mz, "turn", { liveTurn = true, maneuver = cand ~= nil and cand.kind or "dubins", preview = preview,
            startsReverse = startsReverse or nil, previewValid = (cand ~= nil and cand.valid ~= false) or nil })
        if cand ~= nil and cand.rowConflict ~= nil then
            warnManeuver(bld, string.format("bout de ligne %s : ligne à raccourcir (%s)", where, tostring(cand.rowConflict)))
        end
        account(bld, cand, why, present, where, "bout de ligne", hasReverse)
        return to, false
    end
    if cand == nil then
        dubinsTurn(bld, from, h0, to, h1, present)
    else
        local extra = { maneuver = cand.kind }
        if cand.valid == false then
            extra.invalid = true
        end
        local first = #bld.wps + 1
        local to0 = to
        if cand.entryAdvance ~= nil and cand.endTool ~= nil then
            -- (18/11) outil traîné entré en avant (sans recul court) : la passe commence où l'outil est aligné
            to = { x = cand.endTool.x, z = cand.endTool.z }
        end
        hasReverse = emit(bld, O.candidatePoints(bld, ctx, cand), from, to, "turn", extra)
        if cand.lowerEarly then
            -- premier point où l'outil, en avant, est entré dans la passe suivante ; entrée en avant d'un outil traîné :
            -- outil presque dans l'axe (O.ENTRY_LOWER_TOL), le reste de l'alignement se fait outil baissé en roulant
            local dx, dz = math.cos(h1), math.sin(h1)
            local tol = cand.entryAdvance ~= nil and O.ENTRY_LOWER_TOL or bld.width / 2
            for k = first, #bld.wps do
                local w = bld.wps[k]
                local rx, rz = w.x - to0.x, w.z - to0.z
                if not w.reverse and math.abs(-rx * dz + rz * dx) <= tol and rx * dx + rz * dz >= -0.1 then
                    w.lower = true
                    early = true
                    break
                end
            end
        end
        if cand.rowConflict ~= nil then
            warnManeuver(bld, string.format("bout de ligne %s : ligne à raccourcir (%s)", where, tostring(cand.rowConflict)))
        end
    end
    account(bld, cand, why, present, where, "bout de ligne", hasReverse)
    return to, early
end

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

-- coin vif p d'un tour (cap h0 en arrivant, h1 en repartant) : travail jusqu'au point de levée du candidat
-- (startTool), manœuvre, reprise au point de baisse (endTool) ; coin arrondi du catalogue : l'outil reste baissé.
-- Sans catalogue : côté qui arrive prolongé jusqu'au bord, reprise juste après la bande déjà faite, Dubins.
-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT arracheuse-coin-poche] (18/12, champ 56, Varitron 470) COIN DÉGAGÉ de l'arracheuse, 1er tour seulement,
-- coin saillant de 60 à 120°, machine qui peut reculer (à part du coin en éventail de la moissonneuse).
-- Zone de travail = deux outils : la coupe aux repères avant, la ramasseuse aux repères arrière (toolLen plus loin) ;
-- les deux doivent passer partout. En jeu, sur une ligne, ce sont les repères AVANT qui sont posés sur les points du
-- plan ; dans une manœuvre, le tracteur suit tx, tz.
--   1. passe du bord : tout droit jusqu'à ce que la COUPE arrive au bout du champ du côté suivant (la coupe dirige ;
--      un peu hors du champ permise hors Strict, si la bordure le permet et sans obstacle ; sinon arrêt avant) ; levée ;
--   2. recul droit sur sa trace ;
--   3. bande j (1 .. ROOT_POCKETS) : en avant, coupe baissée sur la trace du bord, départ DE BIAIS (ROOT_POCKET_DIAG_DEG)
--      jusqu'à la ligne d'à côté (j écarts de tour), tout droit jusqu'au bord (coupe au bout comme en 1) ; levée ;
--      recul sur la même trace jusqu'à la trace du bord ;
--   4. le coin habituel (catalogue) part de là, dans le coin dégagé.
-- Le tracteur suit l'arracheur comme une remorque suit son attelage (l'arracheur tient le biais et la ligne, le
-- tracteur s'aligne derrière) ; chaque morceau est contrôlé comme une manœuvre (champ, bordure, obstacle, culture)
-- avant d'être posé ; la première bande qui ne passe pas arrête les bandes. Rend le nombre de bandes faites.
-- ------------------------------------------------------------------------------------------------------------
O.ROOT_POCKETS = 3            -- bandes de dégagement au plus (en plus de la passe du bord)
O.ROOT_POCKET_MIN_DEG = 60
O.ROOT_POCKET_MAX_DEG = 120
O.ROOT_POCKET_EDGE_STEP = 0.25
O.ROOT_POCKET_SIDE_TOL = 0.1  -- m : marge des côtés de l'arracheur sur le contour (tracé du 1er tour au ras)
O.ROOT_POCKET_DIAG_DEG = 25   -- départ de biais de la bande (courbe du tracteur derrière : tan(25°)/6,25 m = rayon 13 m)
O.ROOT_POCKET_LEAD = 4        -- m tout droit sur la trace du bord avant le biais (coupe baissée là, alignée)
O.ROOT_POCKET_ALIGN = 6       -- m tout droit sur la ligne avant le coin du tour suivant (machine réalignée)
O.ROOT_POCKET_PAST = 0.2      -- m : coupe au-delà du dernier point du champ de la bande (la coupe dirige)
O.ROOT_POCKET_BACK_STEP = 0.5 -- m : recul du bout de passe quand la sortie ne passe pas (obstacle, bordure)
O.ROOT_POCKET_RADIUS = 1.3    -- (plus utilisé : ancien glissement en S, remplacé par le départ de biais)
O.ROOT_POCKET_STRAIGHT = 3.0  -- (plus utilisé : ancien glissement en S)

-- [FP-DEBUT arracheuse-coin-braque] (19/12, champ 56) après le dégagement, virage braqué vers la ligne suivante, dans
-- le champ, coupe baissée, à la place du coin habituel (retour dans le coin, reculs). La coupe dirige : ses repères
-- suivent un trajet qu'elle peut tenir en braquant : à fond d'un coup (la coupe, devant, part de biais de atan(a/R')),
-- arc au rayon de la coupe braquée à fond (racine(R'² + a²)), puis la ligne suivante pendant que la machine se
-- redresse. Gardé seulement si la machine reste dans le champ et si le bout de la ligne suivante d'avant le virage est
-- déjà dégagé par les bandes ; sinon le coin habituel.
O.ROOT_TURN_K = 1.25      -- rayon du virage = rayon du plan x K (en jeu 1.7.2.6 : ~7,8 m pour 6,2 au plan)
O.ROOT_TURN_COVER = 6.0   -- m : bandes dégagées au-delà du point où la coupe rejoint la ligne suivante
O.ROOT_TURN_MISS = 2.5    -- m² laissés au plus sur la ligne suivante avant le virage
O.ROOT_POCKETS_TURN = 6   -- bandes au plus quand le virage en demande plus que ROOT_POCKETS
O.ROOT_TURN_ALIGN_MIN = 3.0 -- m tout droit au moins sur la ligne suivante après le virage (au plus ROOT_POCKET_ALIGN)
O.ROOT_TURN_LINE_TOL = 0.25 -- m : écart à l'axe du coin au-delà duquel le côté suivant n'est plus droit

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

function O.rootPocket(bld, p, h0, h1, nextP, o)
    local job, v = bld.job, bld.vehicle
    local S, K, C = FPManeuverShapes, FPManeuverKinematics, FPManeuverCheck
    if job == nil or job.rootEntry ~= true or o == nil or o.ring ~= 1 or o.island ~= nil or v == nil or v.canReverse == false
        or bld.cornerConcave or S == nil or K == nil or C == nil or job.boundary == nil or nextP == nil then
        return 0
    end
    local geo = G()
    local turn = geo.wrap(h1 - h0)
    local phi = math.abs(turn)
    if phi < math.rad(O.ROOT_POCKET_MIN_DEG) or phi > math.rad(O.ROOT_POCKET_MAX_DEG) then
        return 0
    end
    local w, R = bld.width or 0, bld.radius or 0
    if w < 1 or R < 1 then
        return 0
    end
    if bld.freePending ~= nil then
        O.freeSync(bld)
    end
    local sg = turn > 0 and 1 or -1
    local d0 = unit(h0)
    local n0 = { x = -sg * d0.z, z = sg * d0.x } -- vers l'intérieur du tour
    local strict = job.strict == true
    local ctx = {
        width = w, frontMarker = v.frontMarker, backMarker = v.backMarker, hitch = v.hitch, offsetX = v.offsetX or 0,
        tractor = v.tractor, canReverse = v.canReverse, turnRadius = R,
        field = job.boundary, islands = job.islandPolys or {}, outside = job.outside,
        obstacleAt = job.obstacleAt, obstacleCache = job.obstacleCache, rootCorner = true, harvest = true,
        edgeTol = (not strict and (job.outerOverlap or 0) > 0) and (job.outerOverlap + 0.3) or nil,
    }
    local m = K.model(ctx)
    local a = -m.a -- tracteur -> centre de l'arracheur (devant)
    if m.trailed or a < 1 or math.abs(m.ox or 0) > 0.05 then
        return 0
    end
    local poly = job.boundary
    local hl, hw = (m.toolLen or 0) / 2, w / 2
    local edge = strict and 0 or (job.outerOverlap or 0)
    local function at(s, off)
        return { x = p.x + d0.x * s + n0.x * off, z = p.z + d0.z * s + n0.z * off }
    end
    -- arracheur (centre c, cap h0) entièrement dans le champ (débord du tour permis hors Strict)
    local function toolIn(c)
        local fx, fz = c.x + d0.x * (hl - edge), c.z + d0.z * (hl - edge)
        local bx, bz = c.x - d0.x * hl, c.z - d0.z * hl
        local s = hw - edge - O.ROOT_POCKET_SIDE_TOL
        for _, q in ipairs({ { fx, fz }, { fx + n0.x * s, fz + n0.z * s }, { fx - n0.x * s, fz - n0.z * s },
            { bx + n0.x * s, bz + n0.z * s }, { bx - n0.x * s, bz - n0.z * s } }) do
            if not geo.inside(poly, q[1], q[2]) then
                return false
            end
        end
        return true
    end
    local sTop = w + hl + 2
    local sLow = -(4 * R + hl + 60)
    -- centre le plus loin, arracheur entier dans le champ, sur la ligne écartée de off (s compté depuis p)
    local function farthest(off)
        local s = sTop
        while s > sLow do
            if toolIn(at(s, off)) then
                return s
            end
            s = s - O.ROOT_POCKET_EDGE_STEP
        end
        return nil
    end
    -- bande de la ligne off (largeur de l'arracheur) : premier et dernier s du champ devant (le bord du côté suivant)
    local function bandEdge(off)
        local first, last = nil, nil
        for k = 0, 6 do
            local u = off - hw + O.ROOT_POCKET_SIDE_TOL + (w - 2 * O.ROOT_POCKET_SIDE_TOL) * k / 6
            local s = sTop + hl
            while s > sLow do
                local q = at(s, u)
                if geo.inside(poly, q.x, q.z) then
                    break
                end
                s = s - O.ROOT_POCKET_EDGE_STEP
            end
            if s > sLow then
                first = first == nil and s or math.min(first, s)
                last = last == nil and s or math.max(last, s)
            end
        end
        return first, last
    end
    local s0 = farthest(0)
    if s0 == nil then
        plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : coin dégagé impossible, arracheur hors du champ au bord", p.x, p.z)
        return 0
    end
    local step = w - (v.headlandOverlap or 0)
    local nRings = #(v.rings or {})
    if nRings == 0 then
        nRings = tonumber(job.headlandCount) or 0
    end
    local maxJ = math.min(O.ROOT_POCKETS, math.max(0, nRings - 1))
    local room = o.fanAhead or geo.dist(p, nextP)
    while maxJ > 0 and (maxJ + 1) * step > room - 2 do
        maxJ = maxJ - 1
    end
    -- [FP arracheuse-coin-braque] bandes jusqu'au point où la coupe rejoindra la ligne suivante (virage possible
    -- seulement hors Strict : l'arrière sort du champ en tournant ; et si le côté suivant est assez long)
    local tg = (not strict) and O.rootTurnGeo(phi, a + hl, R) or nil -- la coupe (avant de l'arracheur) mène
    local whyT0 = strict and "Strict, l'arrière de la machine sortirait du champ" or nil
    -- fin du virage sur la ligne suivante elle-même : longueur du côté qui suit le coin tant qu'il reste droit (à
    -- O.ROOT_TURN_LINE_TOL près de l'axe du coin ; le 1er tour écarté des arbres est redécoupé tous les 0,9 m), sinon la
    -- ligne reprendrait à côté après un pli
    local segRoom = geo.dist(p, nextP)
    if o.sidePts ~= nil then
        local P, k0, kn = o.sidePts.pts, o.sidePts.i, o.sidePts.n
        local e1 = unit(h1)
        local sMax = 0
        for k = k0 + 1, kn do
            local q = P[k]
            local rx, rz = q.x - p.x, q.z - p.z
            local along = rx * e1.x + rz * e1.z
            if math.abs(rz * e1.x - rx * e1.z) > O.ROOT_TURN_LINE_TOL or along < sMax - 0.01 then
                break
            end
            sMax = along
            if q.corner then
                break
            end
        end
        segRoom = math.max(segRoom, sMax)
    end
    local alignT = tg ~= nil and math.min(O.ROOT_POCKET_ALIGN, segRoom - 1 - tg.t) or 0
    if tg ~= nil and alignT < O.ROOT_TURN_ALIGN_MIN then
        whyT0 = string.format("côté suivant trop court (%.1f m pour %.1f m)", segRoom - 1, tg.t + O.ROOT_TURN_ALIGN_MIN)
        tg = nil
    end
    if tg ~= nil and step > 0.5 then
        local need = math.ceil(((tg.t + O.ROOT_TURN_COVER) * math.sin(math.pi - phi) - hw) / step)
        local want = math.min(need, O.ROOT_POCKETS_TURN, math.max(0, nRings - 1))
        while want > maxJ and (want + 1) * step > room - 2 do
            want = want - 1
        end
        maxJ = math.max(maxJ, want)
    end
    -- bandes récoltées par ce coin, pas encore posées : points de l'arracheur (zone libre = à moins de hw)
    local function near(list, x, z)
        local h2 = hw * hw
        for k = 2, #list do
            local pa, pb = list[k - 1], list[k]
            local dx, dz = pb.x - pa.x, pb.z - pa.z
            local L2 = dx * dx + dz * dz
            local t = L2 > 1e-9 and math.max(0, math.min(1, ((x - pa.x) * dx + (z - pa.z) * dz) / L2)) or 0
            local ex, ez = x - pa.x - t * dx, z - pa.z - t * dz
            if ex * ex + ez * ez <= h2 then
                return true
            end
        end
        return false
    end
    local base = bld.free ~= nil and bld.free.fn or nil
    -- contrôle d'un tracé du tracteur (pts) : poses, champ, bordure, obstacles, culture ; extras = bandes faites ici
    local function check(pts, from, working, extras, crop)
        local poses, kreason = K.simulate(m, pts)
        if kreason ~= nil then
            return nil, kreason
        end
        local last = poses[#poses]
        local zone = {
            from = { x = from.x, z = from.z, dx = d0.x, dz = d0.z },
            to = { x = last.tx, z = last.tz, dx = math.cos(last.th or h0), dz = math.sin(last.th or h0) },
            halfW = m.width / 2, toolLen = m.toolLen, working = working,
            tractorReach = math.max(0, m.a) + m.tf + C.CORRIDOR_TOL,
        }
        ctx.free = base ~= nil and function(x, z)
            if base(x, z) then
                return true
            end
            for _, list in ipairs(extras) do
                if near(list, x, z) then
                    return true
                end
            end
            return false
        end or nil
        -- roues plus larges que l'arracheur : permises sur la culture des tours suivants le long des bandes
        ctx.cropLast = crop or nil
        local bad, reason = C.sweep(ctx, m, poses, zone, nil)
        ctx.cropLast = nil
        if bld.tick ~= nil then
            bld.tick(#pts)
        end
        if bad > 0 then
            return nil, reason
        end
        local tool = {}
        for i = 1, #poses, 2 do
            tool[#tool + 1] = { x = poses[i].tx, z = poses[i].tz }
        end
        tool[#tool + 1] = { x = last.tx, z = last.tz }
        return { pts = pts, poses = poses, tool = tool }
    end
    -- recul droit, arracheur de « from » jusqu'à « to » sur la même ligne (cap h0)
    local function backLine(from, to, extras)
        local T = { x = from.x - a * d0.x, z = from.z - a * d0.z }
        local pts = S.integrate(T.x, T.z, h0, { S.line(-geo.dist(from, to)) }, R, C.SAMPLE_STEP)
        return check(pts, from, false, extras, true)
    end
    -- tracteur derrière l'arracheur qui suit la polyligne tool (départ aligné au cap h0) : poursuite d'attelage
    -- (le tracteur va vers l'arracheur, à la distance a) ; refus si la courbe du tracteur dépasse le braquage
    local function follow(tool, dist)
        local a = dist or a -- [FP arracheuse-coin-braque] dist : tracteur -> coupe quand la coupe mène
        local q0 = tool[1]
        local rx, rz = q0.x - a * d0.x, q0.z - a * d0.z
        local pts = { { x = rx, z = rz, h = h0, reverse = false, seg = 1 } }
        local kMax = 1 / R
        local hPrev = h0
        for i = 2, #tool do
            local q = tool[i]
            local dx, dz = q.x - rx, q.z - rz
            local L = math.sqrt(dx * dx + dz * dz)
            local nx, nz = q.x - a * dx / L, q.z - a * dz / L
            local ds = math.sqrt((nx - rx) ^ 2 + (nz - rz) ^ 2)
            local h = math.atan2(dz, dx)
            if ds > 1e-4 and math.abs(geo.wrap(h - hPrev)) / ds > kMax * 1.05 then
                return nil, "biais trop serré pour le braquage"
            end
            rx, rz, hPrev = nx, nz, h
            pts[#pts + 1] = { x = rx, z = rz, h = h, reverse = false, seg = q.seg or 1 }
        end
        return pts
    end
    local function densify(list)
        local out = { { x = list[1].x, z = list[1].z, seg = 1 } }
        for k = 2, #list do
            local pa, pb = list[k - 1], list[k]
            local L = geo.dist(pa, pb)
            local n = math.max(1, math.ceil(L / C.SAMPLE_STEP))
            for i = 1, n do
                out[#out + 1] = { x = pa.x + (pb.x - pa.x) * i / n, z = pa.z + (pb.z - pa.z) * i / n, seg = k - 1 }
            end
        end
        return out
    end
    local function reversed(pts)
        local out = {}
        for i = #pts, 1, -1 do
            local q = pts[i]
            out[#out + 1] = { x = q.x, z = q.z, h = q.h, reverse = true, seg = q.seg }
        end
        return out
    end
    -- bout de passe sur la ligne off, depuis sFrom : coupe (avant de l'arracheur) au dernier point du champ de la
    -- bande ; hors Strict la coupe sort du champ si la bordure le permet et sans obstacle, sinon on
    -- recule le bout (le morceau qui manque reste) ; jamais moins loin que l'arracheur entier dans le champ
    local function passEnd(off, lead, extras)
        local sIn = farthest(off)
        if sIn == nil then
            return nil, "arracheur hors du champ au bord"
        end
        local _, sLast = bandEdge(off)
        local sWant = sIn
        if not strict and sLast ~= nil then
            sWant = math.max(sIn, sLast + O.ROOT_POCKET_PAST - hl)
        end
        local sEnd = sWant
        while sEnd > sIn + 1e-6 do
            local pts = lead(sEnd)
            if pts ~= nil then
                local r = check(pts, pts.fromTool, true, extras, true)
                if r ~= nil then
                    return sEnd, nil, r, sWant
                end
            end
            sEnd = math.max(sIn, sEnd - O.ROOT_POCKET_BACK_STEP)
        end
        local pts, why = lead(sIn)
        if pts == nil then
            return nil, why
        end
        local r, why2 = check(pts, pts.fromTool, true, extras, true)
        if r == nil then
            return nil, why2
        end
        return sIn, nil, r, sWant
    end
    -- 1 : passe du bord (ligne 0) depuis le dernier point posé, jusqu'au bout
    local lastWp = bld.wps[#bld.wps]
    local sStart = math.min(s0 - 12, -12)
    if lastWp ~= nil then
        local sl = (lastWp.x - p.x) * d0.x + (lastWp.z - p.z) * d0.z
        if sl > sStart then
            sStart = math.min(sl, s0 - 2)
        end
    end
    local startTool = at(sStart, 0)
    local ext0 = { lastWp ~= nil and { x = lastWp.x, z = lastWp.z } or startTool, startTool }
    local e1, why1, r1, want1 = passEnd(0, function(sEnd)
        local list = follow(densify({ startTool, at(sEnd, 0) }))
        if list ~= nil then
            list.fromTool = startTool
        end
        return list
    end, { ext0 })
    if e1 == nil then
        plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : coin dégagé impossible, passe du bord : %s", p.x, p.z, tostring(why1))
        return 0
    end
    local c1 = at(e1, 0)
    local ext = { ext0[1], startTool, c1 }
    -- 2-3 : bandes, départs de biais depuis la trace du bord ; ligne j réalignée avant le coin du tour j+1
    local tanB = math.tan(math.rad(O.ROOT_POCKET_DIAG_DEG))
    local tanHalf = math.tan(phi / 2)
    local plans, Pprev = {}, e1 - hl - 1
    for j = 1, maxJ do
        local off = j * step
        local first = bandEdge(off)
        if first == nil then
            break
        end
        local sE = math.min(first - O.ROOT_POCKET_ALIGN, -off * tanHalf - O.ROOT_POCKET_ALIGN)
        local D = off / tanB
        local P = math.min(Pprev, sE - D - O.ROOT_POCKET_LEAD)
        plans[j] = { off = off, P = P, D = D }
        Pprev = P
    end
    if #plans == 0 then
        return 0
    end
    local back, whyB = backLine(c1, at(plans[1].P, 0), { ext })
    if back == nil then
        plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : coin dégagé impossible, recul de %.0f m : %s", p.x, p.z,
            e1 - plans[1].P, tostring(whyB))
        return 0
    end
    local ok, extras = {}, { ext }
    local lastP = plans[1].P
    local done = { { 0, e1 } }
    for j, b in ipairs(plans) do
        local move = nil
        if b.P < lastP - 1e-6 then
            move = backLine(at(lastP, 0), at(b.P, 0), extras)
            if move == nil then
                plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : bande de dégagement %d impossible (recul sur la trace du bord)", p.x, p.z, j)
                break
            end
        end
        local A0 = at(b.P, 0)
        local A1 = at(b.P + O.ROOT_POCKET_LEAD, 0)
        local A2 = at(b.P + O.ROOT_POCKET_LEAD + b.D, b.off)
        local eJ, whyJ, ra = passEnd(b.off, function(sEnd)
            local list, why = follow(densify({ A0, A1, A2, at(sEnd, b.off) }))
            if list ~= nil then
                list.fromTool = A0
            end
            return list, why
        end, extras)
        local rb = nil
        if eJ ~= nil then
            local ex2 = { ext, ra.tool }
            for _, r in ipairs(ok) do
                ex2[#ex2 + 1] = r.fwd.tool
            end
            rb, whyJ = check(reversed(ra.pts), ra.tool[#ra.tool], false, ex2, true)
        end
        if eJ == nil or rb == nil then
            plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : bande de dégagement %d impossible (%s)", p.x, p.z, j, tostring(whyJ))
            break
        end
        ok[#ok + 1] = { move = move, fwd = ra, rev = rb }
        extras[#extras + 1] = ra.tool
        done[#done + 1] = { b.off, eJ }
        lastP = b.P
    end
    -- pose : passe du bord (repères avant posés sur la ligne : bout = centre + hl), recul, bandes
    local function put(r, kind, lower, name)
        local keep = math.max(1, math.floor(S.STEP / C.SAMPLE_STEP + 0.5))
        local pts, poses = r.pts, r.poses
        local np, firstPt = #pts, true
        for i = 2, np do
            local q = pts[i]
            if (i - 1) % keep == 0 or i == np or pts[i + 1].seg ~= q.seg or pts[i + 1].reverse ~= q.reverse then
                local wp = bld:point(poses[i].tx, poses[i].tz, kind, { maneuver = name or "coin-poche", ring = 1 })
                wp.reverse = q.reverse == true
                wp.tx, wp.tz, wp.tractorSet = q.x, q.z, true
                if lower and firstPt then
                    wp.lower = true
                end
                firstPt = false
            end
        end
    end
    bld:lineTo(startTool.x, startTool.z, "headland", { ring = o.ring, island = o.island })
    put(r1, "headland", true)
    bld:last().raise = true
    -- [FP arracheuse-coin-fin-ramasseuse] repère de fin de ligne (coupe au bout) : la fonction de fin de ligne de la
    -- conduite finit pour la ramasseuse si c'est possible, revient au repère, puis le plan reprend (recul de la bande)
    bld:last().rootFinish = true
    bld.pendingReverse = false
    put(back, "turn", false)
    for _, r in ipairs(ok) do
        if r.move ~= nil then
            put(r.move, "turn", false)
        end
        bld.pass = bld.pass + 1
        bld.pendingReverse = false
        put(r.fwd, "headland", true)
        bld:last().raise = true
        bld:last().rootFinish = true -- [FP arracheuse-coin-fin-ramasseuse]
        put(r.rev, "turn", false)
    end
    bld.pass = bld.pass + 1
    bld.pendingReverse = false
    -- reprise en avant sur la trace du bord, arracheur baissé, jusqu'au coin habituel
    local q = at(lastP + 1, 0)
    -- [FP-DEBUT arracheuse-coin-braque] ou virage braqué dans le champ vers la ligne suivante
    local turned, whyT, turnEnd = nil, whyT0, nil
    if tg ~= nil then
        local d1 = unit(h1)
        local n1 = { x = -sg * d1.z, z = sg * d1.x }
        local function loc(x, y)
            return { x = p.x + d0.x * x + n0.x * y, z = p.z + d0.z * x + n0.z * y }
        end
        local E
        local list = { q }
        if tg.k > lastP + 1 + 0.5 then
            list[#list + 1] = loc(tg.k, 0)
        end
        local nArc = math.max(2, math.ceil(tg.rho * (phi - tg.beta) / 0.5))
        for i = (tg.k > lastP + 1 + 0.5) and 1 or 0, nArc do
            local th = tg.beta + (phi - tg.beta) * i / nArc
            list[#list + 1] = loc(tg.ox + tg.rho * math.sin(th), tg.oy - tg.rho * math.cos(th))
        end
        E = list[#list]
        if tg.k <= lastP + 1 then
            whyT = string.format("départ du virage derrière la reprise (%.1f m)", tg.k)
        else
            turnEnd = { x = E.x + d1.x * alignT, z = E.z + d1.z * alignT }
            list[#list + 1] = turnEnd
            local pts, whyF = follow(densify(list), a + hl)
            if pts == nil then
                whyT = whyF
            else
                -- la coupe reste en dedans des lignes du tour (arc dans l'angle) ; machine contrôlée comme les bandes
                local rt, whyC = check(pts, q, true, extras, true)
                if rt == nil then
                    whyT = whyC
                else
                    -- bande du 1er tour autour du coin (jusqu'au début de la bande du 2e tour) : déjà récoltée par la
                    -- passe du bord, les bandes ou le virage ; balayage réel de la coupe (perpendiculaire à la machine :
                    -- en virage elle avance de biais et balaie moins large)
                    local st = 0.5
                    local cov = {}
                    local function key(x, z)
                        return (math.floor(x / st) + 1000000) * 10000000 + (math.floor(z / st) + 1000000)
                    end
                    local function mark(poses)
                        for i = 2, #poses do
                            local A, Bp = poses[i - 1], poses[i]
                            local ha, hb = A.th or h0, Bp.th or h0
                            local la = { x = -math.sin(ha), z = math.cos(ha) }
                            local lb = { x = -math.sin(hb), z = math.cos(hb) }
                            -- ligne de la coupe : devant le centre de l'arracheur
                            local ax, az = A.tx + math.cos(ha) * hl, A.tz + math.sin(ha) * hl
                            local bx, bz = Bp.tx + math.cos(hb) * hl, Bp.tz + math.sin(hb) * hl
                            local Q = { { ax + la.x * hw, az + la.z * hw }, { ax - la.x * hw, az - la.z * hw },
                                { bx - lb.x * hw, bz - lb.z * hw }, { bx + lb.x * hw, bz + lb.z * hw } }
                            local x1, x2, z1, z2 = math.huge, -math.huge, math.huge, -math.huge
                            for _, c in ipairs(Q) do
                                x1, x2, z1, z2 = math.min(x1, c[1]), math.max(x2, c[1]), math.min(z1, c[2]), math.max(z2, c[2])
                            end
                            if x2 - x1 < 30 and z2 - z1 < 30 then
                                local x = (math.floor(x1 / st) + 0.5) * st
                                while x <= x2 do
                                    local z = (math.floor(z1 / st) + 0.5) * st
                                    while z <= z2 do
                                        local pos, neg = false, false
                                        for k = 1, 4 do
                                            local c0, c1 = Q[k], Q[k % 4 + 1]
                                            local cr = (c1[1] - c0[1]) * (z - c0[2]) - (c1[2] - c0[2]) * (x - c0[1])
                                            if cr > 1e-9 then
                                                pos = true
                                            elseif cr < -1e-9 then
                                                neg = true
                                            end
                                        end
                                        if not (pos and neg) then
                                            cov[key(x, z)] = true
                                        end
                                        z = z + st
                                    end
                                    x = x + st
                                end
                            end
                        end
                    end
                    mark(r1.poses)
                    -- ligne du tour déjà faite avant la passe du bord (jusqu'à startTool), coupe sur la ligne
                    local inc = {}
                    local sFrom = math.min(lastP, tg.k, sStart) - 4
                    for si = 0, math.max(1, math.ceil((sStart - sFrom) / 0.5)) do
                        local sv = math.min(sStart, sFrom + si * 0.5)
                        local c = at(sv - hl, 0)
                        inc[#inc + 1] = { tx = c.x, tz = c.z, th = h0 }
                    end
                    mark(inc)
                    for _, r in ipairs(ok) do
                        mark(r.fwd.poses)
                    end
                    mark(rt.poses)
                    local P0 = at(math.min(lastP, tg.k) - 2, 0)
                    local P2 = { x = p.x + d1.x * (tg.t + alignT), z = p.z + d1.z * (tg.t + alignT) }
                    -- au-delà de P0 (avant) et de P2 (après) : passe du bord et suite de la ligne, comptées ailleurs
                    local function segD(x, z, A, Bq, cut0, cut1)
                        local dx, dz = Bq.x - A.x, Bq.z - A.z
                        local L2 = dx * dx + dz * dz
                        local t = L2 > 1e-9 and ((x - A.x) * dx + (z - A.z) * dz) / L2 or 0
                        if (cut0 and t < 0) or (cut1 and t > 1) then
                            return math.huge
                        end
                        t = math.max(0, math.min(1, t))
                        return math.sqrt((x - A.x - t * dx) ^ 2 + (z - A.z - t * dz) ^ 2)
                    end
                    local band1 = step - hw
                    local R0 = math.max(-tg.k, tg.t + alignT) + 2
                    local holes = 0
                    local x = (math.floor((p.x - R0) / st) + 0.5) * st
                    while x <= p.x + R0 do
                        local z = (math.floor((p.z - R0) / st) + 0.5) * st
                        while z <= p.z + R0 do
                            if math.min(segD(x, z, P0, p, true, false), segD(x, z, p, P2, false, true)) <= band1 and geo.inside(poly, x, z)
                                and not cov[key(x, z)] then
                                holes = holes + 1
                                if O.DEBUG_TURN then
                                    local rx, rz = x - p.x, z - p.z
                                    plog("TROU coin (%.1f, %.1f) : le long %.1f, dedans %.1f, d1 %.1f / %.1f", p.x, p.z,
                                        rx * d0.x + rz * d0.z, rx * n0.x + rz * n0.z, rx * d1.x + rz * d1.z, rx * n1.x + rz * n1.z)
                                end
                            end
                            z = z + st
                        end
                        x = x + st
                    end
                    -- coin dégagé par les bandes : le virage braqué est toujours pris (plus de retour au coin habituel)
                    turned = rt
                end
            end
        end
    end
    bld:point(q.x, q.z, "headland", { ring = o.ring, island = o.island, lower = true })
    if turned ~= nil then
        put(turned, "headland", false, "coin-braque")
        -- fin du virage : coupe sur la ligne suivante, la ligne repart de là (pas du centre de l'arracheur)
        bld:point(turnEnd.x, turnEnd.z, "headland", { ring = o.ring, island = o.island })
    end
    -- [FP-FIN arracheuse-coin-braque]
    local miss = {}
    for _, d in ipairs(done) do
        miss[#miss + 1] = string.format("%.1f", d[2])
    end
    plog("coin (%.1f, %.1f) du 1er tour (arracheuse) : coin dégagé, passe du bord + %d bande(s) de biais, bouts à %s m du coin (coupe au bout voulue à %.1f m), recul jusqu'à %.1f m du coin, puis %s",
        p.x, p.z, #ok, table.concat(miss, " / "), want1 or e1, -lastP,
        turned ~= nil and string.format("virage braqué dans le champ (coupe sur la ligne suivante à %.1f m du coin)", tg.t)
            or ("le coin habituel" .. (whyT ~= nil and (" ; virage braqué impossible : " .. whyT) or "")))
    return #ok, turned ~= nil
end
-- [FP-FIN arracheuse-coin-poche]

-- [FP-DEBUT plan-poche-morceau] calcul étalé sans coroutine (jeu) : la poche d'un coin du 1er tour de l'arracheuse
-- est une unité gardée (FPPlan.memoCall). Sans cela elle était refaite à chaque image quand le tour est rejoué
-- (plan bloqué vers 9 %, jeu ralenti). Unité gardée = ce que la poche a ajouté : points posés (et le dernier point
-- d'avant, qu'elle peut marquer), état du parcours, avertissements, cases de la zone libre dans l'ordre du journal.
function O.rootPocketUnit(bld, p, h0, h1, nextP, o)
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    local job = bld.job
    if rp == nil or job == nil or job.rootEntry ~= true or o == nil or o.ring ~= 1 or o.island ~= nil then
        return O.rootPocket(bld, p, h0, h1, nextP, o)
    end
    if bld.freePending ~= nil then
        O.freeSync(bld)
    end
    local function copy(t)
        local c = {}
        for k, v in pairs(t) do
            c[k] = v
        end
        return c
    end
    local n0 = #bld.wps
    local free = bld.free
    local len0 = free ~= nil and free.journal ~= nil and free.len or nil
    local nw0 = bld.warnings ~= nil and #bld.warnings or 0
    local sig = string.format("poche|%.2f|%.2f|%.4f|%.4f|%d|%s", p.x, p.z, h0, h1, n0, tostring(len0))
    local ok, res = FPPlan.memoCall(sig, false, function()
        local r1, r2 = O.rootPocket(bld, p, h0, h1, nextP, o)
        local out = { r1 = r1, r2 = r2, wps = {}, pass = bld.pass, down = bld.down, pendingReverse = bld.pendingReverse,
            rowStartIndex = bld.rowStartIndex, stats = bld.stats ~= nil and copy(bld.stats) or nil, warns = {}, keys = nil }
        for i = math.max(1, n0), #bld.wps do
            out.wps[#out.wps + 1] = copy(bld.wps[i])
        end
        out.first = math.max(1, n0)
        if bld.warnings ~= nil then
            for i = nw0 + 1, #bld.warnings do
                out.warns[#out.warns + 1] = bld.warnings[i]
            end
        end
        if len0 ~= nil and bld.free == free then
            out.keys = {}
            for q = len0 + 1, free.len do
                out.keys[#out.keys + 1] = free.journal[q]
            end
        end
        return out
    end)
    if not ok then
        error(res, 0)
    end
    if not rp.lastHit then
        return res.r1, res.r2 -- poche calculée à cette image : le parcours est déjà dans son état
    end
    -- poche gardée : son résultat remis sur le parcours
    for i = #bld.wps, res.first, -1 do
        bld.wps[i] = nil
    end
    for k, w in ipairs(res.wps) do
        bld.wps[res.first + k - 1] = copy(w)
    end
    bld.pass, bld.down, bld.pendingReverse, bld.rowStartIndex = res.pass, res.down, res.pendingReverse, res.rowStartIndex
    if res.stats ~= nil then
        bld.stats = copy(res.stats)
    end
    if bld.warnings ~= nil then
        for i = #bld.warnings, nw0 + 1, -1 do
            bld.warnings[i] = nil
        end
        for _, w in ipairs(res.warns) do
            bld.warnings[#bld.warnings + 1] = w
        end
    end
    if res.keys ~= nil and free ~= nil and free.journal ~= nil then
        local J, cells = free.journal, free.cells
        for q = #J, free.len + 1, -1 do
            J[q] = nil
        end
        for _, key in ipairs(res.keys) do
            if not cells[key] then
                cells[key] = true
                J[#J + 1] = key
            end
        end
        free.len = #J
    end
    return res.r1, res.r2
end
-- [FP-FIN plan-poche-morceau]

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
            bld:polyline(arc, kind, opts)
        end
    end
    bld:lineTo(target.x, target.z, kind, opts)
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

function O.ring(bld, path, start, ringIndex, island, down)
    local geo = G()
    start = O.startCornerSnap(bld, path, start, ringIndex, island, down)
    start = O.startAligned(bld, path, start, ringIndex, island)
    local pts = geo.loopFrom(path, start.x, start.z)
    if start.snapped and O.startBackUp(bld, pts) then
        down = true -- coupe déjà baissée au point de recul
    end
    bld.pass = bld.pass + 1
    local n = #pts
    local orient = geo.signedArea(pts) -- [FP plan-coin-rentrant] sens du tour : coin rentrant = virage de l'autre sens
    for i, p in ipairs(pts) do
        local o = { ring = ringIndex, island = island, corner = p.corner }
        if i == 1 and not down then
            o.lower = true
        end
        local corner = p.corner and i > 1 and i < n
        if corner then
            local net = O.netTurn(pts, i, math.max(bld.width or 0, 5))
            if net < math.rad(O.FLAT_CORNER_DEG) then
                corner = false
                o.corner = nil
                plog("coin (%.1f, %.1f) du tour %s : virage net %.0f° sous %d°, pas de manœuvre", p.x, p.z,
                    tostring(ringIndex or island), math.deg(net), O.FLAT_CORNER_DEG)
            end
        end
        local last = bld:last()
        local back = false
        if not corner and i > 1 and last ~= nil and not o.lower then
            -- (18/11) garde-fou : jamais un morceau de fourrière à contresens de son tour (point déjà dépassé)
            local h = geo.heading(pts[i - 1], p)
            local along = (p.x - last.x) * math.cos(h) + (p.z - last.z) * math.sin(h)
            if along < -O.BACKTRACK_TOL then
                back = true
                plog("fourrière %s : point (%.1f, %.1f) à %.1f m en arrière du dernier point posé (contresens), retiré",
                    tostring(ringIndex or island), p.x, p.z, -along)
            end
        end
        if corner then
            bld.cornerRoom = O.cornerRoom(bld, pts, i, n) -- (18/11) place du coin auto, voir FieldPlanAutoCorner.lua
            o.fanAhead = O.sideAhead(pts, i, n) -- (22/11, 1.2.0.8) place du coin en éventail sur le côté suivant
            o.sidePts = { pts = pts, i = i, n = n } -- [FP arracheuse-coin-braque] côté suivant point par point
            -- [FP-DEBUT plan-coin-rentrant] (18/12, champ 56, pointe rentrante ouest) coin rentrant du tour : l'intérieur
            -- du virage est hors du champ ; dit au catalogue (devant le coin, c'est le champ, pas un bord)
            local hA, hB = geo.heading(pts[i - 1], p), geo.heading(p, pts[i + 1])
            bld.cornerConcave = (math.sin(hB - hA) * orient < 0) or nil
            O.corner(bld, p, hA, hB, pts[i + 1], o)
            o.sidePts = nil
            bld.cornerConcave = nil
            -- [FP-FIN plan-coin-rentrant]
            bld.cornerRoom = nil
        elseif i == 1 and last ~= nil and last.liveTurn then
            bld:point(p.x, p.z, "headland", o) -- [FP plan-sans-manoeuvre] départ après un repère : la machine y va seule
        elseif not back then
            bld:lineTo(p.x, p.z, "headland", o, O.HEADLAND_STEP)
        end
    end
end

-- avance de la diagonale qui mène au tour ring (outil baissé)
function O.ringAdvance(bld, ring, advance)
    local adv = advance
    if ring.index == 1 and (bld.reachAhead or 0) > 0 then
        -- vers le tour extérieur : diagonale assez longue pour que le tracteur, devant l'outil, reste dans
        -- le champ (écart latéral au plus demi-largeur - 0,5 m au-delà du tour)
        local margin = math.max(0.5, bld.width / 2 - 0.5)
        local D = bld.reachAhead
        if D > margin then
            adv = math.max(adv, bld.width * math.sqrt((D / margin) ^ 2 - 1))
        end
    end
    return adv
end

-- (22/11, 1.2.1.9, Lexion champ 56, coin de la maison : rangs 10, 11, 12 dans 3 blocs, liaisons par la fourrière
-- avec des cassures à 90°, « elle tourne dans tous les sens en bout de ligne ») passage d'un bloc au suivant quand
-- le rang suivant commence près de la fin du rang fait :
--   - dans son prolongement (même cap, même ligne, devant) : tout droit, outil levé, si le tracteur reste permis ;
--   - sinon, à moins de BLOCK_TURN_K x largeur + 2 x rayon : manœuvre de bout de rang du catalogue (rayon de la
--     machine et de son outil), si elle est valide et sans conflit ;
-- sinon nil : liaison habituelle par la fourrière.
O.BLOCK_STRAIGHT_DEG = 10   -- ° d'écart de cap au plus pour « dans le prolongement »
O.BLOCK_STRAIGHT_SIDE = 1.0 -- m d'écart de côté au plus
O.BLOCK_STRAIGHT_MAX = 40   -- m de trou au plus
O.BLOCK_TURN_K = 3

function O.blockJoin(bld, t)
    local last = bld:last()
    local i0 = bld.rowStartIndex
    if last == nil or last.kind ~= "row" or not last.raise or i0 == nil or bld.wps[i0] == nil then
        return nil
    end
    local a = bld.wps[i0]
    local geo = G()
    if geo.dist(a, last) < 1 or geo.dist(t.a, t.b) < 1 then
        return nil
    end
    local h0 = geo.heading(a, last)
    local h1 = geo.heading(t.a, t.b)
    local gap = geo.dist(last, t.a)
    if gap < 0.3 then
        return nil
    end
    local dx, dz = math.cos(h0), math.sin(h0)
    local along = (t.a.x - last.x) * dx + (t.a.z - last.z) * dz
    local side = math.abs(-(t.a.x - last.x) * dz + (t.a.z - last.z) * dx)
    if math.abs(geo.wrap(h1 - h0)) <= math.rad(O.BLOCK_STRAIGHT_DEG) and side <= O.BLOCK_STRAIGHT_SIDE and along > 0
        and along <= O.BLOCK_STRAIGHT_MAX then
        local n = math.max(1, math.ceil(gap))
        local okLine = true
        for k = 0, n do
            local q = k / n
            if not O.tractorAllowed(bld, last.x + q * (t.a.x - last.x), last.z + q * (t.a.z - last.z)) then
                okLine = false
                break
            end
        end
        if okLine then
            plog("passage de bloc (%.1f, %.1f) : rang suivant dans le prolongement (%.0f m) : tout droit, outil levé", last.x, last.z, gap)
            bld:lineTo(t.a.x, t.a.z, "link", nil)
            return { start = t.a, early = false }
        end
    end
    local w, R = bld.width or 0, bld.radius or 0
    if gap > O.BLOCK_TURN_K * w + 2 * R then
        return nil
    end
    -- [FP-DEBUT plan-lignes-seules] aucun demi-tour essayé dans le plan : repère seul, calculé sur place
    if not O.PLAN_TURNS and (bld.job == nil or bld.job.vine == nil) then
        plog("passage de bloc (%.1f, %.1f) : rang suivant à %.0f m : repère de bout de rang, demi-tour calculé sur place", last.x, last.z, gap)
        local start0, early0 = O.maneuver(bld, last, h0, t.a, h1, t.b)
        return { start = start0, early = early0 }
    end
    -- [FP-FIN plan-lignes-seules]
    local cand = O.callCatalog(bld, last, h0, t.a, h1, false)
    if cand == nil or cand.valid == false or cand.rowConflict ~= nil then
        plog("passage de bloc (%.1f, %.1f) : pas de manœuvre valide vers le rang suivant (%.0f m) : liaison par la fourrière", last.x, last.z, gap)
        return nil
    end
    plog("passage de bloc (%.1f, %.1f) : rang suivant à %.0f m : manœuvre de bout de rang %s", last.x, last.z, gap, tostring(cand.kind))
    local start, early = O.maneuver(bld, last, h0, t.a, h1, t.b)
    return { start = start, early = early }
end

-- (01/12, broyeur traîné champ 76 : tour 1 fini juste avant un coin, la diagonale vers le tour 2 partait à 90° :
-- braquage à fond, outil à 4,4 m de sa ligne) passage au tour suivant : la diagonale ne doit pas tourner de plus de
-- RING_LINK_DEG° ni à son départ ni à son arrivée. Sinon le tour fini est prolongé sur son propre tracé (déjà
-- travaillé : double passage, rien de laissé), par pas de RING_LINK_STEP m et au plus RING_LINK_MAX m, jusqu'à ce
-- que la diagonale passe (après le coin). Un coin à manœuvre sur le prolongement : pas de prolongement.
-- Renvoie le point de départ du tour suivant, la liste des points du prolongement (ou nil) et true si la diagonale
-- tourne trop (passage à faire par la machine : repère de manœuvre, voir O.ringSeries).
O.RING_LINK_DEG = 35
O.RING_LINK_STEP = 2
O.RING_LINK_MAX = 80
function O.ringLink(bld, prev, ring, cur, adv)
    local geo = G()
    local start = geo.ahead(ring.path, cur.x, cur.z, adv)
    if prev == nil or type(prev.path) ~= "table" or #prev.path < 3 then
        return start, nil
    end
    local limit = math.rad(O.RING_LINK_DEG)
    local function turns(e, st)
        if geo.dist(e, st) < 0.5 then
            return 0, 0
        end
        local e2 = geo.ahead(prev.path, e.x, e.z, 1)
        local s2 = geo.ahead(ring.path, st.x, st.z, 1)
        local hl = geo.heading(e, st)
        return math.abs(geo.wrap(hl - geo.heading(e, e2))), math.abs(geo.wrap(geo.heading(st, s2) - hl))
    end
    local a1, a2 = turns(cur, start)
    if a1 <= limit and a2 <= limit then
        return start, nil
    end
    -- tour suivant avec un coin à manœuvre : son départ fixe l'ordre de ses coins, on n'y touche pas
    for _, p in ipairs(ring.path) do
        if p.corner then
            plog("passage au tour %s : diagonale à %.0f° / %.0f°, tour %s avec coin à manœuvre : laissée telle quelle",
                tostring(ring.index), math.deg(a1), math.deg(a2), tostring(ring.index))
            return start, nil, true
        end
    end
    local cum = geo.cumul(prev.path)
    local maxExt = math.min(O.RING_LINK_MAX, cum[#prev.path + 1] / 2)
    local s = O.RING_LINK_STEP
    while s <= maxExt + 1e-6 do
        local e = geo.ahead(prev.path, cur.x, cur.z, s)
        local st = geo.ahead(ring.path, e.x, e.z, adv)
        local b1, b2 = turns(e, st)
        if b1 <= limit and b2 <= limit then
            -- points du tour fini entre cur et e
            local pts = geo.loopFrom(prev.path, cur.x, cur.z)
            local ext, done = {}, 0
            for k = 2, #pts do
                local l = geo.dist(pts[k - 1], pts[k])
                if done + l >= s - 0.05 then
                    break
                end
                if pts[k].corner then
                    plog("passage au tour %s : diagonale à %.0f° / %.0f°, coin à manœuvre sur le prolongement : laissée telle quelle",
                        tostring(ring.index), math.deg(a1), math.deg(a2))
                    return start, nil, true
                end
                done = done + l
                ext[#ext + 1] = pts[k]
            end
            ext[#ext + 1] = e
            plog("passage au tour %s : diagonale à %.0f° / %.0f° (plus de %d°) : tour %s prolongé de %.0f m sur son tracé, diagonale à %.0f° / %.0f°",
                tostring(ring.index), math.deg(a1), math.deg(a2), O.RING_LINK_DEG, tostring(prev.index), s, math.deg(b1), math.deg(b2))
            return st, ext
        end
        s = s + O.RING_LINK_STEP
    end
    plog("passage au tour %s : diagonale à %.0f° / %.0f°, aucun prolongement de moins de %.0f m ne la redresse : laissée telle quelle",
        tostring(ring.index), math.deg(a1), math.deg(a2), maxExt)
    return start, nil, true
end

-- suite de tours enchaînés outil baissé (diagonale vers le tour suivant, un peu en avant), levée à la fin
function O.ringSeries(bld, rings, from, advance, down)
    local cur = from
    for i, ring in ipairs(rings) do
        local function oneRing()
            -- départ du tour et prolongement du tour d'avant : dans le morceau gardé (trace écrite une seule fois)
            local start, ext, sharp = cur, nil, false
            if i > 1 then
                start, ext, sharp = O.ringLink(bld, rings[i - 1], ring, cur, O.ringAdvance(bld, ring, advance))
            end
            -- [FP-DEBUT plan-sans-manoeuvre] passage trop fermé pour une diagonale outil baissé : outil levé, repère de
            -- manœuvre, la machine rejoint seule le tour suivant
            local passMark = sharp == true and not O.PLAN_CORNERS and bld.job.vine == nil and #bld.wps > 1
            if passMark then
                local b = bld:last()
                local a = bld.wps[#bld.wps - 1]
                b.raise = true
                O.turnMark(bld, G().heading(a, b), "tour suivant")
                plog("passage au tour %s : repère de manœuvre, calculée sur place", tostring(ring.index))
            end
            -- [FP-FIN plan-sans-manoeuvre]
            if ext ~= nil then
                for _, p in ipairs(ext) do
                    bld:lineTo(p.x, p.z, "headland", { ring = rings[i - 1].index }, O.HEADLAND_STEP)
                end
            end
            bld.ringBounds = ring.bounds
            O.ring(bld, ring.path, start, ring.index, nil, (down or i > 1) and not passMark)
            bld.ringBounds = nil
            local l = bld:last()
            if l ~= nil and i == #rings then
                l.raise = true
            end
            return l ~= nil and { x = l.x, z = l.z } or nil
        end
        -- (calcul étalé sans coroutine) un tour = un morceau gardé (O.region)
        local at = O.region(bld, string.format("ring|%d|%s", i, tostring(ring.index)), oneRing)
        cur = at ~= nil and { x = at.x, z = at.z } or nil
    end
end

-- (04/12) vigne : passe détachée (elle ne commence pas au bout où la précédente finit : couloir qui ne va pas
-- jusqu'au bout, allée entre deux blocs de rangs). Prise dans le bon sens si son autre bout y est ; sinon le
-- tracteur remonte, outil levé, par le couloir de la passe précédente (demi-tour dans ce même couloir au bout où
-- elle finit), sinon par celui d'avant, et attaque la passe par le bout où il arrive. Jamais hors du champ.
-- Prétailleuse (rang d'un seul côté) : rien (le sens de la passe compte).
O.VIA_TRIES = 6       -- (05/12) vigne : couloirs déjà faits essayés pour remonter outil levé
O.VINE_DETACH = 15
function O.vineDetached(bld, list, radius)
    local job = bld.job
    if job == nil or job.vine == nil or job.vine.side ~= nil or #list < 2 then
        return list
    end
    local h = G().heading(list[1].a, list[1].b)
    local ux, uz = math.cos(h), math.sin(h)
    local function al(p)
        return p.x * ux + p.z * uz
    end
    local X = math.max(O.VINE_DETACH, 3 * (radius or 0))
    local function flip(t)
        local c = {}
        for k, v in pairs(t) do
            c[k] = v
        end
        c.a, c.b = t.b, t.a
        return c
    end
    local out = {}
    for i, t in ipairs(list) do
        local r = t
        if i >= 2 then
            local E = out[i - 1].b
            if math.abs(al(t.a) - al(E)) > X then
                if math.abs(al(t.b) - al(E)) <= X then
                    r = flip(t)
                else
                    local far = out[i - 1].a
                    if math.abs(al(t.b) - al(far)) < math.abs(al(t.a) - al(far)) then
                        r = flip(t)
                    else
                        r = flip(flip(t))
                    end
                    r.via = true
                end
            end
        end
        out[i] = r
    end
    return out
end

-- (04/12) vigne : remontée par un couloir déjà fait (O.vineDetached) ; renvoie comme O.maneuver, nil si aucun
-- couloir ne permet un demi-tour valide
function O.vineVia(bld, list, i, h0, t, h1)
    local E = bld:last()
    local lanes = {}
    local P = list[i - 1]
    lanes[#lanes + 1] = { entry = P.b, exit = P.a }
    -- (05/12, vigne 249 : aucun des deux derniers couloirs ne permettait de remonter) puis tous les couloirs déjà faits,
    -- du plus proche au plus loin (au plus VIA_TRIES), entrée par leur bout le plus proche
    local done = {}
    for k = i - 2, 1, -1 do
        local Q = list[k]
        local mid = { x = (Q.a.x + Q.b.x) / 2, z = (Q.a.z + Q.b.z) / 2 }
        local hq = G().heading(Q.a, Q.b)
        local side = math.abs((E.x - mid.x) * -math.sin(hq) + (E.z - mid.z) * math.cos(hq))
        done[#done + 1] = { Q = Q, d = side }
    end
    table.sort(done, function(x, y) return x.d < y.d end)
    -- (05/12) couloir où l'on est déjà (à moins d'un demi-écart, celui qu'on vient de finir, essayé en premier) : pas
    -- d'essai en double, 4 à 5 s pour rien
    local sp = bld.job.vine.spacing or 3
    local near = {}
    for _, q in ipairs(done) do
        if q.d >= 0.5 * sp then
            near[#near + 1] = q
        end
    end
    done = near
    for k = 1, math.min(#done, O.VIA_TRIES) do
        local Q = done[k].Q
        if G().dist(Q.a, E) <= G().dist(Q.b, E) then
            lanes[#lanes + 1] = { entry = Q.a, exit = Q.b }
        else
            lanes[#lanes + 1] = { entry = Q.b, exit = Q.a }
        end
    end
    for k, L in ipairs(lanes) do
        local hv = G().heading(L.entry, L.exit)
        -- (05/12) entrée au point même où l'on est (couloir qu'on vient de finir, pris à l'envers) : demi-tour impossible,
        -- essai inutile et cher
        local c = nil
        if G().dist(L.entry, E) >= 1.0 then
            c = O.callCatalog(bld, E, h0, L.entry, hv, false)
        end
        if c ~= nil and c.valid ~= false then
            plog("vigne : passe %d détachée : remontée outil levé par le couloir %s (%.0f, %.0f) -> (%.0f, %.0f)", i,
                k == 1 and "de la passe précédente" or "déjà fait", L.entry.x, L.entry.z, L.exit.x, L.exit.z)
            local s1 = O.maneuver(bld, E, h0, L.entry, hv, L.exit)
            bld:point(s1.x, s1.z, "link", nil)
            bld:lineTo(L.exit.x, L.exit.z, "link", nil)
            return O.maneuver(bld, bld:last(), hv, t.a, h1, t.b)
        end
    end
    plog("vigne : passe %d détachée : aucun demi-tour vers un couloir déjà fait, manœuvre directe", i)
    return nil
end

-- (05/12, vigne 249, Fendt 207 V + Mercury : demi-tour au bout côté muret impossible au rayon réel) vigne : demi-tour
-- vers la passe prévue invalide = passe plus loin de VINE_JUMPS couloirs dans l'ordre (3, puis 4, puis 5), parmi les
-- passes pas encore faites dans le même sens ; la première dont le demi-tour est valide prend la place de la passe
-- prévue (échange dans la liste). Rend le rang de la passe prise, nil si rien n'est changé
O.VINE_JUMPS = { 3, 4, 5 }
O.VINE_END_SAME = 10 -- m : écart le long des rangs au plus entre fin de passe et début de la suivante (même bout)
function O.vineEscalate(bld, list, i, h0)
    local job = bld.job
    if job == nil or job.vine == nil or job.vine.side ~= nil or i < 2 or i >= #list then
        return nil
    end
    local t, prev = list[i], list[i - 1]
    local E = bld:last()
    local h1 = G().heading(t.a, t.b)
    -- seulement un demi-tour de bout de rang (début de la passe au même bout que la fin de la précédente) : une liaison
    -- longue (autre groupe de couloirs) coûte trop cher à essayer et a sa propre remontée (vineVia)
    if math.abs((t.a.x - E.x) * math.cos(h0) + (t.a.z - E.z) * math.sin(h0)) > O.VINE_END_SAME then
        return nil
    end
    local c = O.callCatalog(bld, E, h0, t.a, h1, false)
    if c == nil or c.valid ~= false then
        return nil
    end
    local sp = job.vine.spacing or 3
    local nx, nz = -math.sin(h0), math.cos(h0)
    local function lanesFrom(Q)
        local mx, mz = (Q.a.x + Q.b.x) / 2, (Q.a.z + Q.b.z) / 2
        return math.floor(math.abs((mx - E.x) * nx + (mz - E.z) * nz) / sp + 0.5)
    end
    local cand = {}
    for j = i + 1, #list do
        local Q = list[j]
        if not Q.via and math.cos(G().heading(Q.a, Q.b) - h1) > 0.9 then
            cand[#cand + 1] = { j = j, n = lanesFrom(Q) }
        end
    end
    for _, want in ipairs(O.VINE_JUMPS) do
        for _, q in ipairs(cand) do
            if q.n == want then
                local Q = list[q.j]
                local cq = O.callCatalog(bld, E, h0, Q.a, G().heading(Q.a, Q.b), false)
                if cq ~= nil and cq.valid ~= false then
                    plog("vigne : passe %d : demi-tour vers la passe prévue invalide (%s) : passe à %d couloirs prise à sa place",
                        i, tostring(c.reason), want)
                    list[i], list[q.j] = Q, t
                    return q.j
                end
            end
        end
    end
    plog("vigne : passe %d : demi-tour invalide (%s), aucune passe à 3, 4 ou 5 couloirs ne passe", i, tostring(c.reason))
    return nil, true
end

-- choix de vigne gardés pendant tout le calcul étalé (FPPlan.rp), sinon pour ce calcul seul
function O.vineDecisions(bld)
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    local box = rp or bld
    box.vineDec = box.vineDec or {}
    return box.vineDec
end

-- remet un choix sur la liste des passes : swap = échange avec la passe j ; flip = passe i et suivantes retournées
function O.vineApply(list, i, d, bld, radius)
    if d == nil or list[i].otherEnd then
        return
    end
    if d.swap ~= nil and list[d.swap] ~= nil then
        list[i], list[d.swap] = list[d.swap], list[i]
    elseif d.flip then
        -- passe i retournée ; les suivantes remises dans le bon sens depuis sa nouvelle fin (O.vineDetached : sens et
        -- remontées recalculés, un autre groupe de couloirs n'est pas retourné pour rien)
        local tail = { O.vineFlip(list[i]) }
        tail[1].otherEnd = true
        for k = i + 1, #list do
            local c = O.vineFlip(O.vineFlip(list[k]))
            c.via = nil
            tail[#tail + 1] = c
        end
        tail = O.vineDetached(bld, tail, radius)
        for k = i, #list do
            list[k] = tail[k - i + 1]
        end
    end
end

-- passe prise dans l'autre sens (copie)
function O.vineFlip(t)
    local c = {}
    for k, v in pairs(t) do
        c[k] = v
    end
    c.a, c.b = t.b, t.a
    return c
end

-- passes d'un ensemble de blocs dans l'ordre donné ;
-- islands (récolte) : chaque tour d'îlot est fait au bout du premier rang qui arrive sur lui (on y arrive en récoltant)
function O.rows(bld, frame, order, radius, viaRing, islands, width)
    local rowNo = 0
    local pending = islands or {}
    local done = {}
    local afterIsland = false
    local chain = nil
    for bi, item in ipairs(order) do
        local list = O.vineDetached(bld, O.traverse(frame, item.block, item.entry), radius)
        local dec = O.vineDecisions(bld)
        for i = 1, #list do
            -- (05/12) vigne : choix déjà faits pour cette passe (échange, autre bout) remis avant le morceau gardé : le calcul
            -- étalé rejoue les morceaux finis sans les refaire, la liste doit rester la même d'un pas à l'autre
            O.vineApply(list, i, dec[bi .. "|" .. i], bld, radius)
            local t = list[i]
            local function oneRow()
                local doneK = nil
                local start, lowered = t.a, false
                local blockTurn = nil
                if i == 1 and not afterIsland then
                    blockTurn = O.blockJoin(bld, t)
                end
                if blockTurn ~= nil then
                    start, lowered = blockTurn.start, blockTurn.early
                elseif i == 1 or afterIsland then
                    O.link(bld, t.a, (i == 1) and viaRing or nil, "link")
                    afterIsland = false
                else
                    -- manœuvre de bout de rang : de la fin de la passe précédente au début de celle-ci
                    local prev = list[i - 1]
                    local h0 = G().heading(prev.a, prev.b)
                    local early, viaStart = nil, nil
                    -- (05/12) vigne sans demi-tour dans le plan : pas d'essai de demi-tour, l'ordre des passes reste celui demandé
                    if not t.via and not t.otherEnd and O.VINE_PLAN_TURNS then
                        local k, stuck = O.vineEscalate(bld, list, i, h0)
                        if k ~= nil then
                            dec[bi .. "|" .. i] = { swap = k }
                            t = list[i]
                        elseif stuck then
                            -- (05/12, vigne 249, coin du muret) aucun demi-tour d'un côté : passe prise par l'autre bout de la
                            -- vigne, remontée outil levé par un couloir déjà fait ; les passes suivantes retournées (sens gardé)
                            local tf = O.vineFlip(t)
                            local vs, ve = O.vineVia(bld, list, i, h0, tf, G().heading(tf.a, tf.b))
                            if vs ~= nil then
                                O.vineApply(list, i, { flip = true }, bld, radius)
                                dec[bi .. "|" .. i] = { flip = true }
                                t = list[i]
                                viaStart, early = vs, ve
                                plog("vigne : passe %d prise par l'autre bout de la vigne", i)
                            end
                        end
                    end
                    local h1 = G().heading(t.a, t.b)
                    if viaStart == nil and (t.via or t.otherEnd) then
                        viaStart, early = O.vineVia(bld, list, i, h0, t, h1)
                    end
                    if viaStart ~= nil then
                        start = viaStart
                    else
                        start, early = O.maneuver(bld, bld:last(), h0, t.a, h1, t.b)
                    end
                    lowered = early
                end
                bld.pass = bld.pass + 1
                rowNo = rowNo + 1
                bld:point(start.x, start.z, "row", { lower = not lowered, block = bi })
                bld.rowStartIndex = #bld.wps
                bld:lineTo(t.b.x, t.b.z, "row", { block = bi })
                bld:last().raise = true
                for k, isl in ipairs(pending) do
                    if not done[k] then
                        local _, _, q, d = G().project(isl.path, t.b.x, t.b.z)
                        if d <= width + 1 then
                            doneK = k
                            O.link(bld, q, nil, "link")
                            O.ring(bld, isl.path, q, 0, isl.index, false)
                            bld:last().raise = true
                            afterIsland = true
                            break
                        end
                    end
                end
                return rowNo, afterIsland, doneK
            end
            -- (calcul étalé sans coroutine) une ligne et sa manœuvre = un morceau gardé (O.region)
            local doneK
            rowNo, afterIsland, doneK = O.region(bld, string.format("row|%d|%d", bi, i), oneRow)
            if doneK ~= nil then
                done[doneK] = true
            end
            chain = O.regionChain(bld, chain)
        end
    end
    -- îlot qu'aucun rang n'a touché : fait à la fin
    local rest = {}
    for k, isl in ipairs(pending) do
        if not done[k] then
            rest[#rest + 1] = isl
        end
    end
    return rowNo, rest
end

-- carré d'entrée : passes perpendiculaires au bord, la plus proche de l'entrée d'abord
function O.entrySquare(bld, boundary, entry, width, radius)
    local geo = G()
    local i = geo.project(boundary, entry.x, entry.z)
    local a, b = boundary[i], boundary[i % #boundary + 1]
    local h = geo.heading(a, b)
    local tx, tz = math.cos(h), math.sin(h)
    local nx, nz = -tz, tx
    -- normale vers l'intérieur
    if not geo.inside(boundary, entry.x + nx * 2, entry.z + nz * 2) then
        nx, nz = -nx, -nz
    end
    local half = O.SQUARE_SIZE / 2
    local offs = FPPlanRows.positions(-half, half, width)
    table.sort(offs, function(p, q)
        if math.abs(p) ~= math.abs(q) then
            return math.abs(p) < math.abs(q)
        end
        return p < q
    end)
    local prev = nil
    local inward = true
    for _, c in ipairs(offs) do
        local px, pz = entry.x + c * tx, entry.z + c * tz
        -- la passe va du bord jusqu'à 20 m, coupée au contour du champ
        local d0, d1 = 0, O.SQUARE_SIZE
        while d0 < d1 and not geo.inside(boundary, px + nx * d0, pz + nz * d0) do
            d0 = d0 + 0.5
        end
        if d1 - d0 >= width then
            local s = { x = px + nx * (d0 + 0.5), z = pz + nz * (d0 + 0.5) }
            local e = { x = px + nx * d1, z = pz + nz * d1 }
            if not inward then
                s, e = e, s
            end
            if prev ~= nil then
                local pts = geo.dubins(prev.b, geo.heading(prev.a, prev.b), s, geo.heading(s, e), radius, O.CURVE_STEP)
                for k = 1, #pts - 1 do
                    bld:point(pts[k].x, pts[k].z, "turn", nil)
                end
            end
            bld.pass = bld.pass + 1
            if prev == nil then
                -- on entre outil baissé depuis l'entrée
                bld:point(entry.x, entry.z, "entry", { lower = true })
                bld:lineTo(s.x, s.z, "entry", nil)
            else
                bld:point(s.x, s.z, "entry", { lower = true })
            end
            bld:lineTo(e.x, e.z, "entry", nil)
            bld:last().raise = true
            prev = { a = s, b = e }
            inward = not inward
        end
    end
end

-- (21/11, 1.1.9.5, Lexion champ 56) carré d'entrée de la RÉCOLTE en éventail, au lieu des
-- passes aller-retour reliées par des demi-tours dans la culture (« spaghetti ») :
-- - toutes les passes partent du point d'entrée (au bord, dans le champ) ; passe i : coupe baissée, glissement en S
--   doux jusqu'à son décalage le long du bord (une largeur de coupe de plus à chaque passe, la plus proche de l'entrée
--   d'abord), puis tout droit vers l'intérieur jusqu'à FAN_LENGTH m au moins ; coupe levée ; RECUL sur sa trace jusqu'au
--   point d'entrée ; passe suivante ; la dernière passe n'a pas de recul (le plan continue depuis son bout) ;
-- - au moins FAN_WIDTH m dégagés en largeur (passes = largeur / largeur de coupe, arrondi au-dessus, au moins 2) ;
-- - une passe qui sortirait du champ est retirée ; moins de 2 passes possibles : ancien carré d'entrée (false).
O.FAN_LENGTH = 20      -- m de passe droite vers l'intérieur, au moins
O.FAN_WIDTH = 15       -- m dégagés en largeur, au moins
O.FAN_STEP = 1.0       -- m entre deux points d'une passe
O.FAN_T_MIN = 8        -- m : glissement en S au moins
O.FAN_FIRST_MORE = 4   -- m en plus pour la passe 1
O.FAN_NEXT_LESS = 8    -- m en moins pour les passes suivantes
O.FAN_BACK_MAX = 10    -- m de recul hors du champ par l'entrée, au plus
O.FAN_OTHER = 2        -- (29/11) passes de l'autre côté de l'entrée (une largeur de coupe chacune)
O.FAN_T_K = 1.15       -- marge sur la longueur du S tenue par le rayon de braquage

function O.entryFan(bld, boundary, entry, width, radius, ringPath, twoPasses)
    local geo = G()
    if boundary == nil or entry == nil or (width or 0) < 1 then
        return false
    end
    local i = geo.project(boundary, entry.x, entry.z)
    local a, b = boundary[i], boundary[i % #boundary + 1]
    local h = geo.heading(a, b)
    local tx, tz = math.cos(h), math.sin(h)
    local nx, nz = -tz, tx
    if not geo.inside(boundary, entry.x + nx * 2, entry.z + nz * 2) then
        nx, nz = -nx, -nz
    end
    -- point de départ : premier point dans le champ en entrant
    local d0 = 0
    while d0 < 10 and not geo.inside(boundary, entry.x + nx * d0, entry.z + nz * d0) do
        d0 = d0 + 0.5
    end
    local P0 = { x = entry.x + nx * (d0 + 0.5), z = entry.z + nz * (d0 + 0.5) }
    local n = math.max(2, math.ceil(O.FAN_WIDTH / width - 1e-6))
    -- [FP-DEBUT Moissonneuse-2-passes-entree] (5/12, champ 80, LEXION 6900 + Convio Flex 1080 : 4 passes d'entrée,
    -- 2 en éventail + FAN_OTHER de l'autre côté) moissonneuse (coupe attelée, hors ensileuse) : 2 passes
    -- d'entrée, rien de l'autre côté ; arracheuse et récolteuses sans coupe attelée inchangées
    if twoPasses then
        n = 2
    end
    -- [FP-FIN Moissonneuse-2-passes-entree]
    -- décalages le long du bord : 0, puis une largeur de plus à chaque passe, du côté où le champ continue
    local function sideRoom(sg)
        local k = 0
        for j = 1, n - 1 do
            local c = sg * j * width
            if geo.inside(boundary, P0.x + tx * c + nx * O.FAN_LENGTH, P0.z + tz * c + nz * O.FAN_LENGTH) then
                k = k + 1
            end
        end
        return k
    end
    local sg = sideRoom(1) >= sideRoom(-1) and 1 or -1
    -- départ du 1er tour depuis l'entrée (O.entryStart) : passes du côté où part le tour, à place égale
    local q0, q1 = nil, nil
    if ringPath ~= nil and #ringPath >= 3 then
        q0 = select(3, geo.project(ringPath, P0.x, P0.z))
        q1 = geo.ahead(ringPath, P0.x, P0.z, 2)
        local along = (q1.x - q0.x) * tx + (q1.z - q0.z) * tz
        local pref = along >= 0 and 1 or -1
        if sideRoom(pref) >= sideRoom(-pref) then
            sg = pref
        end
    end
    local passes = {}
    local function makePass(j, c)
        local T = c == 0 and 0 or math.max(O.FAN_T_MIN, O.FAN_T_K * math.sqrt(6 * math.abs(c) * math.max(radius or 5, 4)))
        -- passe 1 (tout droit) un peu plus longue, passes suivantes un peu plus courtes (essai en jeu du 26/11)
        local L = math.max(O.FAN_LENGTH, T + width) + (j == 0 and O.FAN_FIRST_MORE or -O.FAN_NEXT_LESS)
        L = math.max(L, T + 2)
        local pts = {}
        local ok = true
        local m = math.ceil(L / O.FAN_STEP)
        for k = 0, m do
            local u = L * k / m
            local t = T > 0 and math.max(0, math.min(1, u / T)) or 1
            local v = c * t * t * (3 - 2 * t)
            local x, z = P0.x + nx * u + tx * v, P0.z + nz * u + tz * v
            if not geo.inside(boundary, x, z) then
                ok = false
                break
            end
            pts[#pts + 1] = { x = x, z = z }
        end
        return ok and pts or nil
    end
    local straight = false
    for j = 0, n - 1 do
        local pts = makePass(j, sg * j * width)
        if pts ~= nil then
            passes[#passes + 1] = pts
            straight = straight or j == 0
        end
    end
    -- (29/11) l'autre côté de l'entrée aussi : FAN_OTHER passes (au moins 2 largeurs), faites juste après la passe tout
    -- droit, la plus proche d'abord : la place des tracteurs et des remorques qui entrent est dégagée des deux côtés
    local other = {}
    if #passes >= 2 and not twoPasses then -- [FP Moissonneuse-2-passes-entree]
        for j = 1, O.FAN_OTHER do
            local pts = makePass(j, -sg * j * width)
            if pts == nil then
                break
            end
            other[#other + 1] = pts
        end
        local first = straight and 2 or 1 -- après la passe tout droit
        for k = #other, 1, -1 do
            table.insert(passes, first, other[k])
        end
    end
    if #passes < 2 then
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("carre d'entree en eventail impossible (%d passe(s) dans le champ) : carre d'entree habituel", #passes)
        end
        return false
    end
    -- distance de la coupe devant la machine (repères de l'outil) + retrait du point d'entrée dans le champ
    local backOut = 0
    local bv = bld.vehicle or {}
    if type(bv.frontMarker) == "number" and type(bv.backMarker) == "number" and (bv.frontMarker + bv.backMarker) / 2 > 0.5 then
        backOut = math.min(O.FAN_BACK_MAX, math.ceil((bv.frontMarker + bv.backMarker) / 2 + d0 + 0.5))
    end
    for j, pts in ipairs(passes) do
        bld.pass = bld.pass + 1
        bld.pendingReverse = false
        -- passe 1 : baisse au point d'entrée ; suivantes : le recul finit au point d'entrée (rebroussement, gardé en
        -- recul), la baisse est posée au point suivant, en marche avant (jamais de baisse pendant un recul)
        local k0 = j == 1 and 1 or 2
        for k = k0, #pts do
            local wp = bld:point(pts[k].x, pts[k].z, "entry", nil)
            wp.reverse = false
            if k == k0 then
                wp.lower = true
            end
        end
        bld:last().raise = true
        if j < #passes or q0 ~= nil then
            -- recul sur sa trace jusqu'au point d'entrée, coupe levée
            for k = #pts - 1, 1, -1 do
                local wp = bld:point(pts[k].x, pts[k].z, "turn", { reverse = true })
                wp.reverse = true
            end
            -- le recul continue hors du champ par l'entrée, jusqu'à ce que la coupe (portée devant) soit revenue au
            -- bord : la passe suivante coupe depuis le bord. Arrêt avant un obstacle connu.
            for u = 1, backOut do
                local x, z = P0.x - nx * u, P0.z - nz * u
                local job = bld.job
                if job ~= nil and job.obstacleAt ~= nil then
                    local okCall, what = pcall(job.obstacleAt, x, z, 2)
                    if okCall and what ~= nil then
                        break
                    end
                end
                local wp = bld:point(x, z, "turn", { reverse = true, entryBack = true })
                wp.reverse = true
                wp.entryBack = true
            end
        end
    end
    bld.pendingReverse = false
    if FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log("carre d'entree en eventail : %d passes de %.1f m depuis (%.1f, %.1f) dont %d de l'autre cote, avance puis recul", #passes, width, P0.x, P0.z, #other)
    end
    if q0 ~= nil then
        return true, P0, math.atan2(nz, nx)
    end
    return true
end

-- [FP-DEBUT arracheuse-plan] (06/12, Varitron champ 56) ENTRÉE DES ARRACHEUSES : dégager vite une zone le long du bord
-- pour que les bennes entrent et stationnent, en avançant et en reculant seulement (aucun demi-tour dans le champ).
-- [FP-DEBUT arracheuse-entree-droite] (07/12) recul toujours en ligne droite, jamais dans un virage :
--   1. deux couloirs droits côte à côte depuis l'entrée, perpendiculaires au bord, sur ROOT_DEPTH m, chacun en avant
--      puis recul droit jusqu'au passage (glissement en S d'une largeur dans le passage entre les deux) ;
--   2. bandes parallèles au bord, du côté où part le 1er tour, à partir du rang 2 (le rang 1 reste à la fourrière) :
--      la 1re part du passage sur la ligne du 2e couloir et tourne EN AVANT au rayon, les suivantes glissent en S
--      d'une largeur vers l'intérieur ; chacune va tout droit jusqu'à ROOT_LEN m au moins puis recule tout droit
--      jusqu'au bout de son virage ;
--   3. le 1er tour part du bout du dernier recul (O.entryStart), sur du récolté, sans revenir au passage.
-- [FP-FIN arracheuse-entree-droite]
-- Un virage ou un glissement qui passerait hors du champ, ou sur un obstacle connu du passage : bande retirée.
-- Aucune bande possible : false (entrée habituelle).
O.ROOT_DEPTH = 15     -- m dégagés en profondeur depuis le bord (carré de 15 x 15 m à l'entrée)
O.ROOT_BANDS = 4      -- bandes le long du bord (rangs 2 à 5) après les 2 couloirs : tout le carré de 15 m [FP arracheuse-bandes-pleines]
O.ROOT_LEN = 20       -- m dégagés le long du bord
O.ROOT_STEP = 1.0     -- m entre deux points
O.ROOT_STRAIGHT_MIN = 6 -- [FP arracheuse-entree-droite] m droits au moins après le virage ou le S d'une bande
O.ROOT_START_ADV = 6  -- [FP arracheuse-entree-droite] m d'avance sur le 1er tour au moins depuis le dernier recul
O.ROOT_BANDS_MIN = 3  -- [FP arracheuse-bandes-pleines] bandes du côté du 1er tour en dessous desquelles l'autre côté est essayé
O.ROOT_ACROSS_MIN = 30 -- [FP arracheuse-bandes-pleines] degrés au moins entre les bandes et l'axe des couloirs [FP arracheuse-entree-zone] 45 -> 30
O.ROOT_START_MAX = 50 -- [FP arracheuse-bandes-pleines] m d'avance au plus : 4 bandes = 12 m à rattraper au rayon réel
O.ROOT_BAND_TOL = 1.0 -- [FP arracheuse-bandes-bord] m d'écart permis entre une bande droite et son rang (bord qui tourne)
O.ROOT_BODY_OUT = 2.0  -- [FP ventor-recul-entree] m hors du contour au-delà desquels le corps de la machine est contrôlé au recul
O.ROOT_BODY_MIN_BACK = 3  -- [FP ventor-recul-entree] m de recul hors du champ au moins pour partir de là vers le 2e couloir
O.ROOT_BODY_STEP = 1.0 -- [FP ventor-recul-entree] m entre deux points contrôlés sur le corps
O.ROOT_R_K = 1.75     -- [FP arracheuse-bandes-bord] rayon des liaisons d'entrée = rayon du plan x K (07/12 1.6.9.3 champ 56 : Varitron
                      -- plafonnée à 0,092-0,098/m en vrai, soit ~10-11 m, pour 6,2 m au plan : 1re bande à 5,7 m de la ligne)
-- [FP-DEBUT arracheuse-entree-zone]
-- (25/12) zone de l'entrée dégagée dans tous les champs, quelle que soit la machine : ROOT_ZONE_W m de large sur
-- ROOT_DEPTH m, dans l'axe d'arrivée au marqueur. Trois cas, d'après la place et l'angle entre l'arrivée et le bord que
-- suit le 1er tour (dans son sens) :
--   1. arrivée le long du bord (moins de ROOT_ACROSS_MIN) : couloirs seuls, le dernier du côté où part le 1er tour, sans
--      recul : il continue coupe baissée dans le 1er tour ;
--   2. arrivée de travers, avec la place (ROOT_BANDS_MIN bandes au moins et la zone faite à ROOT_ZONE_MIN) : 2 couloirs
--      puis les bandes, comme avant ;
--   3. sinon : couloirs seuls, départ en courbe coupe baissée depuis le bout du dernier, sinon après un recul partiel.
O.ROOT_ZONE_W = 9        -- m de large
O.ROOT_ZONE_MIN = 0.9    -- part de la zone faite par les couloirs et les bandes pour les garder
O.ROOT_LANE_LEN = 16.1   -- m d'un couloir seul : une benne attelée y tient (FieldWorkTaskStartScript.parkFree)
O.ROOT_LANE_START = 50   -- m de courbe au plus jusqu'au 1er tour ; plus long : départ refusé
O.ROOT_JOIN_CLEAR = 15   -- m sans angle après le point où le 1er tour est rejoint, si possible
-- [FP-FIN arracheuse-entree-zone]

-- [FP arracheuse-entree-zone] zone = { start = le 1er tour part de l'entrée, ring = son numéro } : couloirs seuls permis (cas
-- 1 et 3) ; écrits au retour : zone.mode, zone.join (point du 1er tour rejoint, nil = pas de départ d'ici), zone.clear (pas
-- d'angle juste après) et zone.angle
function O.entryRoot(bld, boundary, entry, width, radius, ringPath, sideOnly, zone) -- [FP script-debut-arracheuse] sideOnly : bandes du côté du départ seulement
    local geo = G()
    if boundary == nil or entry == nil or (width or 0) < 1 then
        -- [FP-DEBUT arracheuse-plan-refait]
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse impossible : contour %s, entree %s, largeur %s", tostring(boundary ~= nil), tostring(entry ~= nil), tostring(width))
        end
        -- [FP-FIN arracheuse-plan-refait]
        return false
    end
    local R = math.max(radius or 5, 3)
    local i = geo.project(boundary, entry.x, entry.z)
    -- [FP-DEBUT arracheuse-entree-droite] entrée près d'un coin ou bord en biais : parmi le côté le plus proche et ses
    -- deux voisins, dans les deux sens, garder la direction d'entrée qui donne le plus long couloir dans le champ
    local nB = #boundary
    local best = nil
    for _, k in ipairs({ i, (i - 2) % nB + 1, i % nB + 1 }) do
        local a, b = boundary[k], boundary[k % nB + 1]
        local hk = geo.heading(a, b)
        local ctx, ctz = math.cos(hk), math.sin(hk)
        for _, sgn in ipairs({ 1, -1 }) do
            local cnx, cnz = -ctz * sgn, ctx * sgn
            local cd0 = 0
            while cd0 < 10 and not geo.inside(boundary, entry.x + cnx * cd0, entry.z + cnz * cd0) do
                cd0 = cd0 + 0.5
            end
            local nIn = 0
            for u = 0, O.ROOT_DEPTH, O.ROOT_STEP do
                if not geo.inside(boundary, entry.x + cnx * (cd0 + 0.5 + u), entry.z + cnz * (cd0 + 0.5 + u)) then
                    break
                end
                nIn = nIn + 1
            end
            -- à couloir égal : le côté le plus proche d'abord, puis le moins d'avance hors du champ
            local score = nIn * 100 - cd0 - (k == i and 0 or 1)
            if nIn > 0 and (best == nil or score > best.score) then
                best = { score = score, tx = ctx, tz = ctz, nx = cnx, nz = cnz, d0 = cd0 }
            end
        end
    end
    if best == nil then
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse impossible : aucune direction d'entree dans le champ depuis (%.1f, %.1f)", entry.x, entry.z)
        end
        return false
    end
    local tx, tz, nx, nz, d0 = best.tx, best.tz, best.nx, best.nz, best.d0
    -- [FP-FIN arracheuse-entree-droite]
    -- [FP-DEBUT arracheuse-recul-entree] (07/12, 1.6.8.5 champ 56 : couloirs perpendiculaires au bord, reculs de 11 m
    -- en travers du chemin d'accès jusque dans l'herbe d'en face) couloirs dans l'axe de la route d'accès quand elle
    -- est connue (entry.arrive), à 50° au plus de la normale au bord et aussi long dans le champ : la machine recule
    -- dans le chemin par où elle est arrivée
    -- [FP-DEBUT arracheuse-axe-marqueur] (07/12, 1.6.9.0 champ 56 : route d'accès qui tourne avant le marqueur, axe
    -- pris sur 15 m refusé) axes essayés dans l'ordre : dernier tronçon de route qui arrive au marqueur d'entrée
    -- (≈ 4 m, entry.axis), puis la route d'accès sur 15 m (entry.arrive) ; le premier accepté est gardé
    local axes = {}
    local ax = entry.axis
    if type(ax) == "table" and tonumber(ax.x) ~= nil and tonumber(ax.z) ~= nil then
        local dx, dz = entry.x - ax.x, entry.z - ax.z
        if tonumber(ax.dx) ~= nil and tonumber(ax.dz) ~= nil then
            dx, dz = ax.dx, ax.dz -- cap marqueur - tronçon, pris avant de ramener l'entrée sur le contour
        end
        axes[#axes + 1] = { ux = dx, uz = dz, name = string.format("du marqueur d'entree depuis (%.1f, %.1f)", ax.x, ax.z) }
    end
    local arr = type(entry.arrive) == "table" and tonumber(entry.arrive.x) ~= nil and tonumber(entry.arrive.z) ~= nil and entry.arrive or nil
    if arr ~= nil then
        axes[#axes + 1] = { ux = entry.x - arr.x, uz = entry.z - arr.z, name = "de la route d'acces" }
    end
    for _, cand in ipairs(axes) do
        local ux, uz = cand.ux, cand.uz
        local ul = math.sqrt(ux * ux + uz * uz)
        if ul > 1 then
            ux, uz = ux / ul, uz / ul
            local cosA = ux * nx + uz * nz
            local ad0 = 0
            while ad0 < 10 and not geo.inside(boundary, entry.x + ux * ad0, entry.z + uz * ad0) do
                ad0 = ad0 + 0.5
            end
            local aIn = 0
            for u = 0, O.ROOT_DEPTH, O.ROOT_STEP do
                if not geo.inside(boundary, entry.x + ux * (ad0 + 0.5 + u), entry.z + uz * (ad0 + 0.5 + u)) then
                    break
                end
                aIn = aIn + 1
            end
            local bestIn = math.floor(best.score / 100 + 1e-6)
            if ad0 <= 3 and aIn >= bestIn then
                nx, nz, d0 = ux, uz, ad0
                -- côté des bandes : perpendiculaire à l'axe, du même sens que le bord
                local ptx, ptz = uz, -ux
                if ptx * tx + ptz * tz < 0 then
                    ptx, ptz = -ptx, -ptz
                end
                tx, tz = ptx, ptz
                if FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : couloirs dans l'axe %s (%.0f deg de la normale au bord)", cand.name, math.deg(math.acos(math.min(1, cosA))))
                end
                break
            elseif FPManeuver ~= nil and FPManeuver.log ~= nil then
                FPManeuver.log("entree arracheuse : axe %s refuse (%.0f deg de la normale, %d m dans le champ pour %d, entree a %.1f m)",
                    cand.name, math.deg(math.acos(math.max(-1, math.min(1, cosA)))), aIn, bestIn, ad0)
            end
        end
    end
    -- [FP-FIN arracheuse-axe-marqueur]
    -- [FP-FIN arracheuse-recul-entree]
    local P0 = { x = entry.x + nx * (d0 + 0.5), z = entry.z + nz * (d0 + 0.5) }
    -- côté des bandes : celui où part le 1er tour, sinon celui où le champ continue
    local function room(sg)
        local k = 0
        for u = 2, O.ROOT_LEN, 2 do
            if geo.inside(boundary, P0.x + tx * sg * u + nx * width, P0.z + tz * sg * u + nz * width) then
                k = k + 1
            end
        end
        return k
    end
    local sg = room(1) >= room(-1) and 1 or -1
    if ringPath ~= nil and #ringPath >= 3 then
        local q0 = select(3, geo.project(ringPath, P0.x, P0.z))
        local q1 = geo.ahead(ringPath, P0.x, P0.z, 2)
        local pref = ((q1.x - q0.x) * tx + (q1.z - q0.z) * tz) >= 0 and 1 or -1
        sg = pref -- [FP arracheuse-axe-marqueur] toujours le sens du 1er tour
    end
    local job = bld.job
    local function blocked(x, z)
        if job ~= nil and job.obstacleAt ~= nil then
            local okCall, what = pcall(job.obstacleAt, x, z, 2)
            return okCall and what ~= nil
        end
        return false
    end
    -- [FP-DEBUT ventor-recul-entree] (24/12, Ventor 4150 champ 56 : coupe 10,2 m devant, arrière 7,5 m derrière,
    -- passage d'entrée de 16 m : le recul qui ramène la coupe au bord mettait l'arrière dans la culture de l'autre champ,
    -- et le recul des bandes butait sur un arbre) corps de la machine, du point de conduite p jusqu'à l'arrière q (dans
    -- le sens du recul) : refusé dès qu'un morceau à plus de ROOT_BODY_OUT m hors du contour est sur un obstacle connu
    -- ou sur un autre champ (champ du jeu ou culture debout)
    local bodyRear = tonumber((bld.vehicle or {}).rear)
    local function otherField(x, z)
        if FPPlanBorder == nil then
            return false
        end
        if FPPlanBorder.fieldAt ~= nil then
            local okF, f = pcall(FPPlanBorder.fieldAt, x, z)
            if okF and f ~= nil then
                return true
            end
        end
        if FPPlanBorder.hasCrop ~= nil then
            local okC, c = pcall(FPPlanBorder.hasCrop, x, z)
            if okC and c == true then
                return true
            end
        end
        return false
    end
    local function bodyBad(p, q)
        if bodyRear == nil or bodyRear <= 0 then
            return false
        end
        local L = math.sqrt((q.x - p.x) ^ 2 + (q.z - p.z) ^ 2)
        local n = math.max(1, math.ceil(L / O.ROOT_BODY_STEP))
        for k = 0, n do
            local x, z = p.x + (q.x - p.x) * k / n, p.z + (q.z - p.z) * k / n
            if not geo.inside(boundary, x, z) and geo.distToPoly(boundary, x, z, true) > O.ROOT_BODY_OUT
                and (blocked(x, z) or otherField(x, z)) then
                return true, x, z
            end
        end
        return false
    end
    local bodyStops = 0
    -- [FP-FIN ventor-recul-entree]
    -- point à la profondeur d (le long de la normale) et au décalage s (le long du bord, côté sg)
    local function at(d, s)
        return { x = P0.x + nx * d + tx * sg * s, z = P0.z + nz * d + tz * sg * s, d = d, s = s } -- [FP arracheuse-entree-droite] s gardé
    end
    -- recul hors du champ par l'entrée : la machine entière revient au passage, et assez loin pour le virage de la
    -- bande la plus près du bord
    local bv = bld.vehicle or {}
    local backOut = 0
    if type(bv.frontMarker) == "number" and type(bv.backMarker) == "number" and (bv.frontMarker + bv.backMarker) / 2 > 0.5 then
        backOut = math.ceil((bv.frontMarker + bv.backMarker) / 2 + d0 + 0.5)
    end
    backOut = math.min(O.FAN_BACK_MAX, math.max(backOut, math.ceil(R - width / 2 + 1)))
    -- [FP-DEBUT arracheuse-entree-droite]
    -- passes : { fwd = points en marche avant, rev = points en marche arrière } ; points { x, z, d }
    local passes = {}
    -- longueur d'un glissement en S d'une largeur sans dépasser le rayon (courbe en cosinus : courbure max h·π²/2L²)
    local sLen = math.max(8, math.ceil(math.pi * math.sqrt(width * R / 2)) + 1)
    local function sCurve(d0, s0, dd, ds, along, n)
        -- along = true : avance le long du bord (s) en glissant de dd en profondeur ; sinon avance en profondeur
        local pts = {}
        for j = 1, n do
            local u = j / n
            local k = (1 - math.cos(math.pi * u)) / 2
            if along then
                pts[#pts + 1] = at(d0 + dd * k, s0 + sLen * u)
            else
                pts[#pts + 1] = at(d0 + sLen * u, s0 + ds * k)
            end
        end
        return pts
    end
    local nS = math.max(4, math.ceil(sLen / O.ROOT_STEP))
    -- 1. deux couloirs droits (s = 0 puis s = une largeur)
    local back2 = math.max(backOut, sLen)
    local function corridor(s, startPts, back)
        local fwd = {}
        for _, p in ipairs(startPts or {}) do
            fwd[#fwd + 1] = p
        end
        if #fwd > 0 then
            -- du bout du S (dans le passage) jusqu'au bord, tout droit
            for u = math.floor(fwd[#fwd].d) + 1, -1 do
                fwd[#fwd + 1] = at(u, s)
            end
        end
        -- [FP-DEBUT arracheuse-entree-cote] partie droite après un S fait dans le champ ; recul droit sur la ligne
        local u0 = #fwd > 0 and math.max(0, math.floor(fwd[#fwd].d) + 1) or 0
        local uEnd = math.max(O.ROOT_DEPTH, u0 + O.ROOT_STRAIGHT_MIN)
        local nIn, lastU = 0, nil
        for u = u0, uEnd, O.ROOT_STEP do
            local p = at(u, s)
            if not geo.inside(boundary, p.x, p.z) then
                break
            end
            fwd[#fwd + 1] = p
            nIn = nIn + 1
            lastU = u
        end
        if nIn < 3 then
            return nil
        end
        local rev = {}
        for u = lastU - O.ROOT_STEP, 0, -O.ROOT_STEP do
            rev[#rev + 1] = at(u, s)
        end
        -- [FP-FIN arracheuse-entree-cote]
        local full = true
        local outU, bodyStop = 0, false -- [FP ventor-recul-entree] m reculés hors du champ, arrêt à cause du corps
        for u = 1, back do
            local p = at(-u, s)
            if blocked(p.x, p.z) then
                full = false
                break
            end
            -- [FP ventor-recul-entree] arrière de la machine sur un autre champ ou un obstacle : recul arrêté ici
            local bad, bx, bz = bodyBad(p, at(-u - (bodyRear or 0), s))
            if bad then
                full = false
                bodyStop = true
                bodyStops = bodyStops + 1
                if FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : recul du couloir arrete a %d m hors du champ : arriere de la machine (%.1f m) sur un autre champ ou un obstacle en (%.1f, %.1f)", u - 1, bodyRear, bx, bz)
                end
                break
            end
            rev[#rev + 1] = p
            outU = u
        end
        return { fwd = fwd, rev = rev, s = s, full = full, outU = outU, bodyStop = bodyStop }
    end
    -- [FP-DEBUT arracheuse-bandes-bord] repère des bandes : le bord que suit le 1er tour (son tracé, dans son sens), ou
    -- le même tracé à rebours pour le côté opposé ; sans tracé du tour : repère des couloirs (comme avant)
    local prefSide = sg
    local ringRev = (ringPath ~= nil and #ringPath >= 3) and geo.reverse(ringPath) or nil
    local function bandFrame(side, off)
        off = off or 4
        if ringRev == nil then
            return { ox = P0.x, oz = P0.z, tx = tx * side, tz = tz * side, nx = nx, nz = nz, off = 0 }
        end
        local path = side == prefSide and ringPath or ringRev
        local a = geo.ahead(path, P0.x, P0.z, off)
        local b = geo.ahead(path, P0.x, P0.z, off + O.ROOT_LEN)
        local h = geo.heading(a, b)
        local btx, btz = math.cos(h), math.sin(h)
        local bnx, bnz = -btz, btx
        if not geo.inside(boundary, a.x + bnx * width, a.z + bnz * width) then
            bnx, bnz = -bnx, -bnz
        end
        return { ox = a.x, oz = a.z, tx = btx, tz = btz, nx = bnx, nz = bnz, off = off }
    end
    -- point à dd m vers l'intérieur du tracé du 1er tour et à s m le long du bord ; d = 1 dans le champ, -1 dehors
    local function bat(Fr, dd, ss)
        local x, z = Fr.ox + Fr.nx * dd + Fr.tx * ss, Fr.oz + Fr.nz * dd + Fr.tz * ss
        return { x = x, z = z, d = geo.inside(boundary, x, z) and 1 or -1, s = ss, dd = dd }
    end
    -- liaison permise : dans le champ, ou dehors (passage) sans obstacle si allowOut ; pose d sur chaque point
    local function pathOk(pts, allowOut)
        for _, p in ipairs(pts) do
            if geo.inside(boundary, p.x, p.z) then
                p.d = 1
            elseif allowOut and not blocked(p.x, p.z) then
                p.d = -1
            else
                return false
            end
        end
        return true
    end
    -- [FP-FIN arracheuse-bandes-bord]
    -- [FP-DEBUT arracheuse-entree-cote] bandes du côté où elles tiennent : les deux côtés essayés, le plus de passes gardé
    -- [FP arracheuse-bandes-bord] couloirs (repère de l'entrée) : 2e couloir du côté sg, sinon de l'autre côté
    local function corridors()
    local c1 = corridor(0, nil, backOut)
    if c1 == nil then
        -- [FP-DEBUT arracheuse-plan-refait]
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse impossible : couloir de moins de 3 points dans le champ depuis (%.1f, %.1f)", P0.x, P0.z)
        end
        -- [FP-FIN arracheuse-plan-refait]
        return nil
    end
    -- le 2e couloir : recul du 1er prolongé dans le passage pour y glisser d'une largeur en S, sans toucher la culture
    local c2 = nil
    do
        -- [FP-DEBUT arracheuse-entree-cote] [FP arracheuse-recul-entree] d'abord : le S d'une largeur se fait en avant,
        -- depuis le bout du recul du 1er couloir, et se finit dans le champ arracheur baissé (jamais de recul en courbe)
        -- [FP ventor-recul-entree] recul du 1er couloir raccourci pour le corps de la machine : le S part de là où il
        -- s'arrête (2e couloir gardé), au lieu d'abandonner le 2e couloir
        local short = c1.bodyStop == true and c1.outU >= O.ROOT_BODY_MIN_BACK
        if c2 == nil and (c1.full == true or short) then
            local f = sCurve(short and -c1.outU or -backOut, 0, 0, width, false, nS)
            for _, p in ipairs(f) do
                if (p.d < 0 and blocked(p.x, p.z)) or (p.d >= 0 and not geo.inside(boundary, p.x, p.z)) then
                    f = nil
                    break
                end
            end
            if f ~= nil then
                c2 = corridor(width, f, backOut)
                if c2 ~= nil and FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : 2e couloir avec son S en avant dans le champ (%d m), recul court dans le passage", sLen)
                end
            end
        end
        -- [FP-FIN arracheuse-entree-cote]
        -- [FP arracheuse-recul-entree] S dans le passage seulement si le S dans le champ ne tient pas
        local okBack = c2 == nil and c1.full == true
        for u = backOut + 1, back2 do
            local p = at(-u, 0)
            if blocked(p.x, p.z) then
                okBack = false
                break
            end
        end
        local sPts = okBack and sCurve(-back2, 0, 0, width, false, nS) or nil
        if sPts ~= nil then
            for _, p in ipairs(sPts) do
                if blocked(p.x, p.z) then
                    sPts = nil
                    break
                end
            end
        end
        if sPts ~= nil then
            for u = backOut + 1, back2 do
                c1.rev[#c1.rev + 1] = at(-u, 0)
            end
            c2 = corridor(width, sPts, backOut)
        end
    end
    return c1, c2
    end
    local function build()
    local passes = {}
    local side = sg -- [FP arracheuse-bandes-bord] côté des bandes (bord du 1er tour ou bord opposé)
    local c1, c2 = corridors()
    if c1 == nil then
        return nil
    end
    if c2 == nil then
        sg = -side
        local e1, e2 = corridors()
        if e1 ~= nil and e2 ~= nil then
            c1, c2 = e1, e2
        else
            sg = side
        end
    end
    passes[#passes + 1] = c1
    if c2 ~= nil then
        passes[#passes + 1] = c2
    elseif FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log("entree arracheuse : 2e couloir impossible ici (passage trop court ou obstacle), un seul couloir")
    end
    local sLine = c2 ~= nil and width or 0 -- ligne du couloir d'où part la 1re bande
    -- [FP-DEBUT arracheuse-bandes-bord] (07/12, 1.6.9.3 champ 56 : bandes perpendiculaires aux couloirs, en biais sur
    -- le bord) 2. bandes PARALLÈLES AU BORD que suit le 1er tour (dans son sens ; l'autre bord si côté opposé), à partir
    -- du rang 2 (le rang 1 = 1er tour) ; liaisons en avant au rayon R (Dubins), recul tout droit sur la bande seulement
    local F = bandFrame(side)
    local nb = O.ROOT_BANDS + 1
    -- [FP-DEBUT arracheuse-bandes-pleines] bandes toujours en travers des couloirs, jamais le long : bord de ce côté
    -- à moins de 45° de l'axe des couloirs (axe du marqueur couché) = pas de bande de ce côté (l'autre côté est essayé)
    if math.abs(F.tx * nx + F.tz * nz) > math.cos(math.rad(O.ROOT_ACROSS_MIN)) then
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse : bord de ce cote a %.0f deg de l'axe des couloirs : bandes le long des couloirs refusees",
                math.deg(math.acos(math.min(1, math.abs(F.tx * nx + F.tz * nz)))))
        end
        nb = 1
    end
    -- [FP-FIN arracheuse-bandes-pleines]
    local bands = 0
    local lastRevEnd = nil -- { dd, s } du bout du dernier recul de bande (repère du bord)
    local bandEnd = nil -- s commun du bout des bandes
    local hT = math.atan2(F.tz, F.tx)
    -- [FP-DEBUT arracheuse-bandes-pleines] bord des couloirs sur la ligne d'une bande : s du bord extérieur des couloirs
    -- (côté des bandes) ; la bande est reculée jusque-là puis refaite en entier, rien de laissé entre couloirs et bande
    local function corridorEdge(Fr, dd, sMax)
        local sC = nil
        for i = 1, #passes do
            for _, p in ipairs(passes[i].band ~= true and passes[i].fwd or {}) do
                local ddx, ddz = p.x - Fr.ox, p.z - Fr.oz
                local pn, ps = ddx * Fr.nx + ddz * Fr.nz, ddx * Fr.tx + ddz * Fr.tz
                if p.d >= 0 and math.abs(pn - dd) <= width / 2 and ps + width / 2 < sMax and (sC == nil or ps + width / 2 > sC) then
                    sC = ps + width / 2
                end
            end
        end
        return sC
    end
    -- [FP-FIN arracheuse-bandes-pleines]
    -- [FP-DEBUT arracheuse-recul-tracteur] (16/12, 1.7.0.6 champ 56 : « fin de recul (plan, tracteur) » puis « outil
    -- suivi à -9,0 m » : en avant le point suivi est l'arracheur, au recul c'est le tracteur, 9 m derrière ; recul fini
    -- tracteur au bord des couloirs = arracheur 9 m plus loin, baissé à 9 m du début, passes de 2 m) points de recul
    -- = tracteur : recul jusqu'à ce que l'ARRACHEUR soit au point voulu (tracteur toolAhead m plus loin en arrière),
    -- dehors permis sans obstacle ; renvoie les points et le s où l'arracheur finit
    local toolAhead = (type(bv.frontMarker) == "number" and bv.frontMarker > 0.5) and bv.frontMarker or 0
    local function revTractor(Fr, dd, sFrom, sTool)
        local rev, sEnd = {}, nil
        local ss = sFrom - O.ROOT_STEP
        while ss > sTool - toolAhead - 0.01 do
            local p = bat(Fr, dd, ss)
            if p.d < 0 and blocked(p.x, p.z) then
                break
            end
            -- [FP ventor-recul-entree] arrière de la machine sur un autre champ ou un obstacle : recul arrêté ici, la
            -- passe suivante repart de là
            local bad, bx, bz = bodyBad(p, bat(Fr, dd, ss - (bodyRear or 0)))
            if bad then
                bodyStops = bodyStops + 1
                if FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : recul de bande arrete : arriere de la machine (%.1f m) sur un autre champ ou un obstacle en (%.1f, %.1f)", bodyRear, bx, bz)
                end
                break
            end
            rev[#rev + 1] = p
            sEnd = ss
            ss = ss - O.ROOT_STEP
        end
        local pEnd = bat(Fr, dd, sTool - toolAhead)
        if sEnd ~= nil and sEnd - (sTool - toolAhead) < O.ROOT_STEP and not (pEnd.d < 0 and blocked(pEnd.x, pEnd.z))
            and not bodyBad(pEnd, bat(Fr, dd, sTool - toolAhead - (bodyRear or 0))) then -- [FP ventor-recul-entree]
            rev[#rev + 1] = pEnd
            sEnd = sTool - toolAhead
        end
        if #rev == 0 then
            rev[1] = bat(Fr, dd, sTool)
            return rev, sTool
        end
        return rev, sEnd + toolAhead
    end
    -- [FP-FIN arracheuse-recul-tracteur]
    for k = 1, nb - 1 do
        local dd = k * width
        local from, hFrom, sFrom, allowOut
        if lastRevEnd == nil then
            -- 1re bande : depuis le passage sur la ligne du 2e couloir, virage en avant jusqu'à la bande
            from = at(-backOut + 1, sLine)
            hFrom = math.atan2(nz, nx)
            sFrom = (from.x - F.ox) * F.tx + (from.z - F.oz) * F.tz
            allowOut = true
        else
            -- repère recalé sur le bord au départ de la bande précédente (bord qui tourne : chaque bande reste droite)
            from = bat(lastRevEnd.F, lastRevEnd.dd, lastRevEnd.s)
            hFrom = math.atan2(lastRevEnd.F.tz, lastRevEnd.F.tx)
            F = bandFrame(side, lastRevEnd.off + (lastRevEnd.sLink or lastRevEnd.s)) -- [FP arracheuse-bandes-pleines] recalé au bout de la liaison, pas au bord des couloirs
            hT = math.atan2(F.tz, F.tx)
            sFrom = (from.x - F.ox) * F.tx + (from.z - F.oz) * F.tz
            allowOut = false
        end
        local link, sA = nil, nil
        for ss = math.max(0, math.floor(sFrom) + 2), math.floor(sFrom) + math.ceil(4 * R), O.ROOT_STEP do
            local q = bat(F, dd, ss)
            if geo.inside(boundary, q.x, q.z) then
                local pts, len = geo.dubins(from, hFrom, q, hT, R, O.ROOT_STEP)
                if pts ~= nil and #pts >= 2 and len <= O.ENTRY_START_K * geo.dist(from, q) + 2 and pathOk(pts, allowOut) then
                    link, sA = pts, ss
                    break
                end
            end
        end
        local fwd = {}
        local n0 = 0 -- [FP arracheuse-bandes-pleines]
        if link ~= nil then
            if lastRevEnd == nil then
                -- du bout du recul du 2e couloir jusqu'au départ du virage : tout droit dans le passage
                fwd[#fwd + 1] = from
            end
            for _, p in ipairs(link) do
                fwd[#fwd + 1] = p
            end
            n0 = #fwd
            -- bandes côte à côte jusqu'au même bout : celui de la dernière bande (S de liaison estimé), ROOT_LEN au moins
            bandEnd = bandEnd or (F.off + math.max(O.ROOT_LEN, sA + 2 * math.sqrt(math.max(0, R * width - width * width / 4)) + 2 + O.ROOT_STRAIGHT_MIN)) -- [FP arracheuse-bandes-pleines] chaque S repart du bord des couloirs
            local sEnd = math.max(bandEnd - F.off, sA + O.ROOT_STRAIGHT_MIN)
            for ss = sA + O.ROOT_STEP, sEnd, O.ROOT_STEP do
                local p = bat(F, dd, ss)
                if not geo.inside(boundary, p.x, p.z) then
                    break
                end
                -- bord qui tourne : la bande droite s'arrête quand elle s'écarte de plus de ROOT_BAND_TOL m de son rang
                if ringRev ~= nil and math.abs(geo.distToPoly(ringPath, p.x, p.z) - dd) > O.ROOT_BAND_TOL then
                    break
                end
                fwd[#fwd + 1] = p
            end
            if #fwd - n0 < 2 then
                link = nil
            end
        end
        if link ~= nil then
            -- [FP-DEBUT arracheuse-bandes-pleines] liaison, recul droit jusqu'au bord des couloirs, bande entière en avant
            -- depuis ce bord, recul droit jusqu'au même bord (départ de la bande suivante)
            local sC = corridorEdge(F, dd, sA - 1)
            if sC ~= nil then
                for ss = sC, sA, O.ROOT_STEP do
                    if not geo.inside(boundary, bat(F, dd, ss).x, bat(F, dd, ss).z) then
                        sC = nil
                        break
                    end
                end
            end
            local sB = sA
            if sC ~= nil then
                -- [FP arracheuse-recul-tracteur] la liaison continue tout droit jusqu'à ce que le tracteur soit aussi
                -- sur la ligne de la bande (arracheur toolAhead + 2 m plus loin), recul du tracteur jusqu'à l'arracheur au
                -- bord des couloirs
                local fwd1 = {}
                for i = 1, n0 do
                    fwd1[i] = fwd[i]
                end
                for i = n0 + 1, #fwd do
                    if fwd[i].s > sA + toolAhead + 2 + 0.01 then
                        break
                    end
                    fwd1[#fwd1 + 1] = fwd[i]
                end
                local rev1, sTool1 = revTractor(F, dd, fwd1[#fwd1].s or sA, sC)
                sC = math.min(sTool1, sA)
                local straight = { bat(F, dd, sC) }
                for ss = sC + O.ROOT_STEP, sA - 0.01, O.ROOT_STEP do
                    straight[#straight + 1] = bat(F, dd, ss)
                end
                for i = n0 + 1, #fwd do
                    straight[#straight + 1] = fwd[i]
                end
                passes[#passes + 1] = { fwd = fwd1, rev = rev1, band = true }
                fwd = straight
                sB = sC
                if FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : bande %d reculee jusqu'au bord des couloirs (%.1f m) puis faite en entier", k + 1, sA - sC)
                end
            end
            -- [FP-FIN arracheuse-bandes-pleines]
            -- recul tout droit sur la partie droite seulement, jusqu'au bout de la liaison (ou au bord des couloirs)
            local sLast = fwd[#fwd].s
            local rev, sToolB = revTractor(F, dd, sLast, sB) -- [FP arracheuse-recul-tracteur] arracheur fini en sB
            sB = sToolB
            passes[#passes + 1] = { fwd = fwd, rev = rev, band = true }
            lastRevEnd = { dd = dd, s = sB, sLink = sA, F = F, off = F.off }
            bands = bands + 1
        else
            if FPManeuver ~= nil and FPManeuver.log ~= nil then
                FPManeuver.log("entree arracheuse : bande %d (%.1f m du bord) impossible ici, laissee a la fourriere", k + 1, dd + width / 2)
            end
            break -- les bandes suivantes partent du bout de celle-ci : pas de bande sans la précédente
        end
    end
    -- [FP-FIN arracheuse-bandes-bord]
    return { passes = passes, c2 = c2, bands = bands, lastRevEnd = lastRevEnd, score = bands * 2 + (c2 ~= nil and 1 or 0) }
    end
    local pref = sg
    local best = nil
    -- [FP arracheuse-bandes-autre-cote] bandes du côté du 1er tour ; l'autre côté seulement si celui du 1er tour n'a
    -- pas la place pour toutes les bandes (et seulement s'il en tient plus)
    for _, side in ipairs(sideOnly == true and { pref } or { pref, -pref }) do -- [FP script-debut-arracheuse] départ à droite : dessin à droite, à gauche : à gauche
        if side ~= pref and best ~= nil and best.bands >= O.ROOT_BANDS_MIN then -- [FP arracheuse-bandes-pleines] 3 bandes au moins du côté du 1er tour
            break
        end
        sg = side
        local r = build()
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse : cote %s (%s) : %s", side == pref and "du 1er tour" or "oppose", side > 0 and "+" or "-",
                r ~= nil and string.format("%d couloir(s), %d bande(s)", r.c2 ~= nil and 2 or 1, r.bands) or "impossible")
        end
        if r ~= nil and (best == nil or r.score > best.score) then
            r.sg = side
            best = r
        end
    end
    if best == nil then
        return false
    end
    -- [FP-DEBUT arracheuse-entree-zone]
    local lanes = nil
    if zone ~= nil and ringPath ~= nil and #ringPath >= 3 then
        zone.mode, zone.join = 2, nil
        local n = math.max(2, math.ceil(O.ROOT_ZONE_W / width - 0.05))
        local F0 = bandFrame(pref)
        zone.angle = math.deg(math.acos(math.max(-1, math.min(1, F0.tx * nx + F0.tz * nz)))) -- arrivée / bord du 1er tour, dans son sens
        sg = 1 -- s signé : + du côté de (tx, tz)
        local spots = O.rootZone(boundary, at, width, n)
        local done = O.rootZoneDone(spots, best.passes, width)
        if best.bands < O.ROOT_BANDS_MIN or done < O.ROOT_ZONE_MIN then
            lanes = O.rootLanes({ boundary = boundary, ringPath = ringPath, at = at, blocked = blocked, bodyBad = bodyBad, width = width, n = n, R = R,
                back = backOut, rear = bodyRear or 0, ahead = (type(bv.frontMarker) == "number" and bv.frontMarker > 0.5) and bv.frontMarker or 0,
                heading = math.atan2(nz, nx), spots = spots, start = zone.start == true })
            local laneDone = lanes ~= nil and O.rootZoneDone(spots, lanes.passes, width) or 0
            if lanes ~= nil and laneDone <= done and (lanes.pts == nil or best.bands >= O.ROOT_BANDS_MIN or laneDone < done - 0.05) then
                lanes = nil -- rien de plus dégagé : comme avant
            end
            if lanes ~= nil then
                zone.mode = (zone.angle < O.ROOT_ACROSS_MIN and lanes.last == true) and 1 or 3
                zone.join, zone.clear = lanes.join, lanes.clear
            end
            if FPManeuver ~= nil and FPManeuver.log ~= nil then
                FPManeuver.log("entree arracheuse : zone de %.1f x %d m : %.0f %% faite avec %d bande(s), bord du 1er tour a %.0f deg de l'arrivee : %s", n * width, O.ROOT_DEPTH,
                    done * 100, best.bands, zone.angle, lanes == nil and "couloirs et bandes gardes" or string.format("%d couloirs (%s), zone %.0f %%, %s", #lanes.passes,
                        table.concat(lanes.order, " "), laneDone * 100, lanes.pts == nil and "pas de depart d'ici vers le 1er tour" or
                        string.format("depart vers le 1er tour a %.0f m du bord, courbe de %.0f m", lanes.from, lanes.len)))
            end
        end
    end
    sg = best.sg
    if lanes ~= nil then
        best = { passes = lanes.passes, c2 = true, bands = 0, sg = pref }
    end
    -- [FP-FIN arracheuse-entree-zone]
    local passes, c2, bands, lastRevEnd = best.passes, best.c2, best.bands, best.lastRevEnd
    -- [FP-FIN arracheuse-entree-cote]
    if bands < 1 and lanes == nil and FPManeuver ~= nil and FPManeuver.log ~= nil then -- [FP arracheuse-entree-zone] couloirs seuls : dit plus haut
        FPManeuver.log("entree arracheuse : aucune bande le long du bord ici (cote trop court), couloirs droits seuls")
    end
    -- 3. points du plan : avance (outil baissé dans le champ, levé au bout), recul droit
    local firstWp = #bld.wps + 1 -- [FP arracheuse-depart-cote-degage]
    for _, ps in ipairs(passes) do
        bld.pass = bld.pass + 1
        bld.pendingReverse = false
        local lowered = false
        for _, p in ipairs(ps.fwd) do
            local inField = p.d >= 0
            local prev = bld:last()
            local wp = bld:point(p.x, p.z, inField and "entry" or "turn", nil)
            -- [FP arracheuse-bande-rebroussement] 1er point fusionné avec le dernier point du recul : il reste en recul
            -- (rebroussement), sinon le morceau qui y mène est conduit en avant vers un point derrière la machine
            if wp ~= prev or wp.reverse ~= true then
                wp.reverse = false
            end
            wp.rootEntry = true -- [FP arracheuse-recul-entree] passe d'entrée d'arracheuse : conduite telle quelle
            if inField and not lowered then
                wp.lower = true
                lowered = true
            end
        end
        if ps.go ~= true then -- [FP arracheuse-entree-zone] dernier couloir qui continue dans le 1er tour : coupe gardée baissée
            bld:last().raise = true
        end
        for _, p in ipairs(ps.rev) do
            local wp = bld:point(p.x, p.z, "turn", { reverse = true })
            wp.reverse = true
            wp.rootEntry = true -- [FP arracheuse-recul-entree]
            if p.d < 0 then
                wp.entryBack = true
            end
        end
    end
    bld.pendingReverse = false
    -- [FP-DEBUT arracheuse-entree-zone] départ du 1er tour : courbe coupe baissée depuis le dernier couloir
    if lanes ~= nil then
        if lanes.pts ~= nil then
            bld.pass = bld.pass + 1
            for k, p in ipairs(lanes.pts) do
                local wp = bld:point(p.x, p.z, "headland", { ring = zone.ring or 1 })
                wp.reverse = false
                wp.rootEntry = true
                if k == 1 then
                    wp.entryStart = true
                    wp.lower = lanes.last ~= true
                end
            end
        end
        return true
    end
    -- [FP-FIN arracheuse-entree-zone]
    if FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log("entree arracheuse : %d couloir(s) droit(s) de %.0f m puis %d bande(s) de %.1f m le long du bord a partir du rang 2, depuis (%.1f, %.1f), recul droit seulement (passage %d m, S %d m), %d recul(s) arretes avant l'arriere de la machine (%s m)",
            c2 ~= nil and 2 or 1, O.ROOT_DEPTH, bands, width, P0.x, P0.z, back2, sLen, bodyStops, tostring(bodyRear)) -- [FP ventor-recul-entree]
    end
    -- [FP-DEBUT arracheuse-depart-cote-degage] (16/12, 1.7.0.6 champ 56 : bandes posées de l'autre côté, le 1er tour
    -- part sur la culture au lieu du côté dégagé) bandes du côté opposé au 1er tour : noté sur le 1er point, le choix
    -- du sens des tours (FieldPlanDirection.better) garde le sens qui part du côté dégagé
    if bands > 0 and sg ~= pref and bld.wps[firstWp] ~= nil then
        bld.wps[firstWp].rootOpposite = true
    end
    -- [FP-FIN arracheuse-depart-cote-degage]
    if ringPath ~= nil then
        if lastRevEnd ~= nil then -- [FP arracheuse-bandes-pleines] des deux côtés : départ du bout du dernier recul (plus de saut jusqu'à l'entrée)
            -- le 1er tour part du bout du dernier recul, cap le long du bord
            return true, bat(lastRevEnd.F, lastRevEnd.dd, lastRevEnd.s), math.atan2(lastRevEnd.F.tz, lastRevEnd.F.tx), -- [FP arracheuse-bandes-bord]
                sg ~= pref and P0 or nil, math.atan2(nz, nx) -- [FP arracheuse-bandes-pleines] côté opposé : repli depuis l'entrée
        end
        return true, P0, math.atan2(nz, nx)
    end
    return true
end
-- [FP-FIN arracheuse-entree-droite]
-- [FP-FIN arracheuse-plan]

-- (26/11, Lexion champ 80 : éventail d'entrée, liaison, coin voisin en éventail, tout dans les mêmes 40 m) récolte
-- hors ensileuse : après le carré d'entrée en éventail (dernière passe reculée aussi jusqu'à l'entrée), le 1er tour
-- part de l'entrée : courbe coupe baissée du point d'entrée jusqu'au tour, dans le sens du tour ; le tour commence
-- au bout de la courbe, le bout sauté (et le coin voisin de l'entrée) est fait à la fin du tour.
-- Renvoie le point de départ du tour, ou nil (courbe hors du champ : rien n'est posé).
O.ENTRY_START_MIN = 6   -- m d'avance sur le tour au moins
O.ENTRY_START_MAX = 30  -- m d'avance au plus
O.ENTRY_START_K = 1.6   -- longueur de courbe au plus = K x distance droite + 2 m (pas de boucle)

-- [FP-DEBUT arracheuse-entree-zone]
-- courbe de (P0, cap h0) jusqu'au tour, dans son sens, sans sortir du champ, de adv à maxAdv m plus loin sur le tour
-- -> points, point du tour rejoint, longueur ; nil si aucune. free(q) : point du tour préféré (4e valeur : true si trouvé),
-- sinon le premier qui se rejoint
function O.startCurve(boundary, ringPath, P0, h0, radius, adv, maxAdv, maxLen, free)
    local geo = G()
    local other = nil
    while adv <= maxAdv do
        local q = geo.ahead(ringPath, P0.x, P0.z, adv)
        local q2 = geo.ahead(ringPath, P0.x, P0.z, adv + 1)
        local pts = geo.dubins(P0, h0, q, geo.heading(q, q2), radius, O.FAN_STEP)
        if pts ~= nil and #pts >= 2 then
            local len, prev = 0, P0
            for _, p in ipairs(pts) do
                len = len + geo.dist(prev, p)
                prev = p
            end
            local ok = len <= O.ENTRY_START_K * geo.dist(P0, q) + 2 and len <= (maxLen or len)
            local good = ok and (free == nil or free(q))
            if ok and (good or other == nil) then
                for _, p in ipairs(pts) do
                    if not geo.inside(boundary, p.x, p.z) then
                        ok = false
                        break
                    end
                end
                if ok and good then
                    return pts, q, len, true
                elseif ok then
                    other = { pts = pts, q = q, len = len }
                end
            end
        end
        adv = adv + 2
    end
    if other ~= nil then
        return other.pts, other.q, other.len, false
    end
    return nil
end

-- le 1er tour peut commencer en q : pas d'angle (plus de FPPlanCourse.CORNER_DEG) dans les O.ROOT_JOIN_CLEAR m qui
-- suivent, et la place d'arrondir les petits virages voisins au rayon radius (sinon point d'arrêt juste après la courbe)
function O.joinFree(ringPath, q, radius)
    local geo = G()
    local n = #ringPath
    local i = geo.project(ringPath, q.x, q.z)
    local corner = FPPlanCourse ~= nil and FPPlanCourse.CORNER_DEG or 45
    for _, way in ipairs({ 1, -1 }) do
        local d, prev = 0, q
        for k = 1, n do
            local j = way > 0 and (i + k - 1) % n + 1 or (i - k) % n + 1
            local b, c = ringPath[j], ringPath[way > 0 and j % n + 1 or (j - 2) % n + 1]
            d = d + geo.dist(prev, b)
            if d > O.ROOT_JOIN_CLEAR then
                break
            end
            if geo.dist(prev, b) > 0.05 and geo.dist(b, c) > 0.05 then
                local deg = math.abs(math.deg(geo.wrap(geo.heading(b, c) - geo.heading(prev, b))))
                if (deg > corner and way > 0) or (deg > 3 and deg <= corner and k == 1 and d < 2 * radius * math.tan(math.rad(deg) / 2) + 0.1) then
                    return false
                end
            end
            prev = b
        end
    end
    return true
end

-- zone de l'entrée : carrés de 1 m dans le champ pour chaque place possible des n couloirs autour de celui du marqueur
-- (k couloirs du côté négatif) -> { { k, pts, full } }
function O.rootZone(boundary, at, width, n)
    local geo = G()
    local spots = { most = 0 }
    for k = 0, n - 1 do
        local s0, pts = -(k + 0.5) * width, {}
        for a = 0, O.ROOT_DEPTH - 1 do
            for b = 0, math.floor(n * width) - 1 do
                local p = at(a + 0.5, s0 + b + 0.5)
                if geo.inside(boundary, p.x, p.z) then
                    pts[#pts + 1] = p
                end
            end
        end
        spots[#spots + 1] = { k = k, pts = pts }
        spots.most = math.max(spots.most, #pts)
    end
    return spots
end

-- part de la zone passée sous la coupe en avant (la place la mieux faite)
function O.rootZoneDone(spots, passes, width)
    local segs = {}
    for _, ps in ipairs(passes or {}) do
        for i = 2, #ps.fwd do
            local a, b = ps.fwd[i - 1], ps.fwd[i]
            if a.d >= 0 and b.d >= 0 then
                segs[#segs + 1] = { ax = a.x, az = a.z, dx = b.x - a.x, dz = b.z - a.z }
            end
        end
    end
    local half2, best = (width / 2 + 0.15) ^ 2, 0
    for _, z in ipairs(spots) do
        if #z.pts > 0 and #z.pts >= 0.8 * spots.most then
            local n = 0
            for _, p in ipairs(z.pts) do
                for _, g in ipairs(segs) do
                    local px, pz = p.x - g.ax, p.z - g.az
                    local l2 = g.dx * g.dx + g.dz * g.dz
                    local t = l2 > 1e-9 and math.max(0, math.min(1, (px * g.dx + pz * g.dz) / l2)) or 0
                    if (px - t * g.dx) ^ 2 + (pz - t * g.dz) ^ 2 <= half2 then
                        n = n + 1
                        break
                    end
                end
            end
            best = math.max(best, n / #z.pts)
        end
    end
    return best
end

-- n couloirs droits côte à côte, chacun en avant coupe baissée puis recul droit jusque dans le passage ; le suivant y
-- glisse en S. Le 1er dans l'axe du marqueur, le dernier du côté d'où le 1er tour se rejoint le mieux. c = { boundary,
-- ringPath, at(d, s), blocked, bodyBad, width, n, R, back, rear, ahead, heading, spots, start }
-- -> { passes, order, pts, join, len, from, last, clear } : pts = courbe de départ (nil = aucune), join = point du tour,
-- from = profondeur du départ, last = départ du bout du dernier couloir, sans recul, clear = pas d'angle juste après ;
-- nil si les couloirs ne tiennent pas
function O.rootLanes(c)
    local geo, at, w = G(), c.at, c.width
    -- points en avant : d = 1 depuis la dernière entrée dans le champ (coupe baissée), -1 avant (passage) ; nil si un
    -- point du passage est sur un obstacle connu
    local function mark(fwd)
        local inField = true
        for i = #fwd, 1, -1 do
            local p = fwd[i]
            p.depth = p.d
            inField = inField and geo.inside(c.boundary, p.x, p.z)
            p.d = inField and 1 or -1
            if not inField and c.blocked(p.x, p.z) then
                return nil
            end
        end
        return fwd
    end
    -- couloir au décalage s, depuis le bout du recul du précédent ; nil s'il ne tient pas
    local function lane(prev, s)
        local fwd, u0 = {}, 0
        if prev ~= nil then
            local ds = s - prev.s
            local len = math.max(8, math.ceil(math.pi * math.sqrt(math.abs(ds) * c.R / 2)) + 1)
            for j = 1, len do
                fwd[#fwd + 1] = at(-prev.outU + j, prev.s + ds * (1 - math.cos(math.pi * j / len)) / 2)
            end
            u0 = len - prev.outU + 1
        else
            -- bord de biais : du premier point dans le champ
            while u0 < O.ROOT_DEPTH and not geo.inside(c.boundary, at(u0, s).x, at(u0, s).z) do
                u0 = u0 + 0.5
            end
        end
        local uEnd = math.max(O.ROOT_LANE_LEN, u0 + O.ROOT_STRAIGHT_MIN)
        local u = u0
        while true do
            local p = at(math.min(u, uEnd), s)
            if u > 0 and not geo.inside(c.boundary, p.x, p.z) then
                break
            end
            fwd[#fwd + 1] = p
            if u >= uEnd then
                break
            end
            u = u + O.ROOT_STEP
        end
        if #fwd < 3 or mark(fwd) == nil or fwd[#fwd].d < 0 or fwd[#fwd].depth < O.ROOT_DEPTH / 2 then
            return nil
        end
        local out = { fwd = fwd, s = s, deep = fwd[#fwd].depth, outU = 0, rev = {} }
        for v = math.ceil(out.deep) - 1, 0, -1 do
            out.rev[#out.rev + 1] = at(v, s)
        end
        for v = 1, c.back do
            local p = at(-v, s)
            if c.blocked(p.x, p.z) or c.bodyBad(p, at(-v - c.rear, s)) then
                break
            end
            out.rev[#out.rev + 1] = p
            out.outU = v
        end
        return out
    end
    -- ordres possibles : du marqueur vers un côté puis vers l'autre, le dernier au bord de la zone
    local function tryOrder(order)
        local passes, prev = {}, nil
        for _, k in ipairs(order) do
            local l = lane(prev, k * w)
            if l == nil or (prev ~= nil and prev.outU < O.ROOT_BODY_MIN_BACK) then
                return nil
            end
            passes[#passes + 1] = l
            prev = l
        end
        return passes
    end
    local sets = {}
    for _, z in ipairs(c.spots) do
        if #z.pts >= 0.97 * c.spots.most then
            sets[#sets + 1] = z.k
        end
    end
    local mid = math.floor(c.n / 2)
    table.sort(sets, function(a, b)
        local da, db = math.abs(a - mid), math.abs(b - mid)
        return da < db or (da == db and a < b)
    end)
    local plans = {} -- d'abord les ordres simples, puis (again) ceux qui repassent dans le 1er couloir pour partir de là
    local again = {}
    for _, k in ipairs(sets) do
        local lo, hi = -k, c.n - 1 - k
        for _, side in ipairs({ 1, -1 }) do
            local a, b = side > 0 and lo or hi, side > 0 and hi or lo -- a : fait d'abord, b : le dernier
            if b ~= 0 then
                local order = { 0 }
                for j = 1, math.abs(a) do
                    order[#order + 1] = -side * j
                end
                for j = 1, math.abs(b) do
                    order[#order + 1] = side * j
                end
                plans[#plans + 1] = order
            else
                local order = { 0 }
                for j = 1, math.abs(a) do
                    order[#order + 1] = -side * j
                end
                order[#order + 1] = 0
                again[#again + 1] = order
            end
        end
    end
    local first = nil
    local function free(q)
        return O.joinFree(c.ringPath, q, c.R / (O.ROOT_R_K or 1))
    end
    local curves = {} -- départs déjà calculés, par décalage du couloir et profondeur
    local function depart(orders, from, built, clear)
        local best = nil
        for i, order in ipairs(orders) do
            if built[i] == nil then
                built[i] = tryOrder(order) or false
            end
            local l = built[i] and built[i][#order] or nil
            -- recul partiel : le tracteur recule jusqu'à ce que la coupe soit au point voulu, au plus jusqu'où le passage
            -- le permet
            local d = l ~= nil and (from == 1 and l.deep or math.max(0.5, l.deep * from, c.ahead - l.outU)) or nil
            if l ~= nil and (from == 1 or d < 0.75 * l.deep) then
                local key = string.format("%.2f/%.2f", l.s, d)
                if curves[key] == nil then
                    local P = at(d, l.s)
                    local pts, q, len, good
                    if geo.inside(c.boundary, P.x, P.z) then
                        pts, q, len, good = O.startCurve(c.boundary, c.ringPath, P, c.heading, c.R, O.ROOT_START_ADV, O.ROOT_START_MAX, O.ROOT_LANE_START, free)
                    end
                    curves[key] = pts ~= nil and { pts = pts, q = q, len = len, good = good } or false
                end
                local e = curves[key]
                if e and (e.good or not clear) and (best == nil or e.len < best.len - 0.01) then
                    best = { passes = built[i], order = order, pts = e.pts, join = e.q, len = e.len, from = d, last = from == 1, clear = e.good }
                end
            end
        end
        return best
    end
    local builtP, builtA = {}, {}
    for i, order in ipairs(plans) do
        builtP[i] = tryOrder(order) or false
        first = first or (builtP[i] and { passes = builtP[i], order = order }) or nil
    end
    -- essais, du meilleur au moins bon : ordres simples puis « again », tour rejoint loin d'un angle puis n'importe où ;
    -- départ du bout du dernier couloir, de son milieu, puis du bord du champ
    for k = 0, c.start and 11 or -1 do
        local from = 1 - (k % 3) / 2
        local simple = k % 6 < 3
        local best = depart(simple and plans or again, from, simple and builtP or builtA, k < 6)
        if best ~= nil then
            local l = best.passes[#best.passes]
            if best.last then
                l.rev, l.go = {}, true
            else
                local rev, stop = {}, best.from - c.ahead
                for v = math.ceil(l.deep) - 1, math.ceil(stop), -1 do
                    rev[#rev + 1] = at(v, l.s)
                end
                if #rev == 0 or rev[#rev].d > stop + 0.01 then
                    rev[#rev + 1] = at(stop, l.s)
                end
                l.rev = rev
            end
            return best
        end
    end
    return first
end
-- [FP-FIN arracheuse-entree-zone]

function O.entryStart(bld, boundary, ringPath, P0, h0, radius, ringIndex, minAdv)
    local adv = minAdv or O.ENTRY_START_MIN -- [FP arracheuse-plan] arracheuse : reprise au bout des bandes déjà faites
    local maxAdv = math.max(minAdv ~= nil and O.ROOT_START_MAX or O.ENTRY_START_MAX, adv) -- [FP arracheuse-plan] borne fixe (sans minAdv : 30 m comme avant) [FP arracheuse-bandes-pleines] arracheuse : 50 m
    local pts, q, len = O.startCurve(boundary, ringPath, P0, h0, radius, adv, maxAdv) -- [FP arracheuse-entree-zone] même calcul, partagé
    if pts ~= nil then
        bld.pass = bld.pass + 1
        bld.pendingReverse = false
        for k, p in ipairs(pts) do
            local wp = bld:point(p.x, p.z, "headland", { ring = ringIndex })
            wp.reverse = false
            if k == 1 then
                wp.lower = true
                wp.entryStart = true
            end
        end
        bld.pass = bld.pass - 1
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("depart du 1er tour depuis l'entree : courbe de %.0f m coupe baissee jusqu'au tour en (%.1f, %.1f)", len, q.x, q.z)
        end
        return q
    end
    if FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log("depart du 1er tour depuis l'entree impossible (courbe hors du champ) : liaison habituelle")
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Assemblage du parcours d'un véhicule
-- ------------------------------------------------------------------------------------------------------------

-- job = données du plan ; v = { id, width, rings, islands, blocks, square }
function O.assemble(job, v, tick)
    local geo = G()
    local bld = O.newBuilder()
    bld.tick = tick
    bld.job = job
    bld.vehicle = v
    bld.width = v.width
    bld.radius = job.radius
    -- distance outil -> avant du tracteur (attelage droit) : repères de l'outil, sinon attelage, + 3,5 m de tracteur
    local fm, bm = v.frontMarker, v.backMarker
    local behind = 2
    if type(fm) == "number" and type(bm) == "number" and fm > bm + 0.1 then
        behind = -(fm + bm) / 2
    elseif type(v.hitch) == "table" and v.hitch.kind ~= "porte" then
        behind = (v.hitch.h or 0) + (v.hitch.L or 0)
    end
    bld.reachAhead = math.max(0, behind + 3.5)
    bld.warnings = job.warnings
    bld.stats = { count = 0, reverse = 0, invalid = 0, warned = 0, shortened = 0 }
    -- récolte avec catalogue de manœuvres : zone déjà récoltée tenue à jour au fil du parcours
    if job.headlandFirst and job.standingCrop ~= false and FPManeuver ~= nil and job.boundary ~= nil then
        local rp = FPPlan ~= nil and FPPlan.rp or nil
        if rp ~= nil then
            -- calcul étalé sans coroutine : la même zone libre d'une image à l'autre, tenue par son journal
            rp.frees = rp.frees or {}
            local key = tostring(rp.asmKey)
            local f = rp.frees[key]
            if f == nil then
                f = O.newFree(job.boundary, tick)
                f.journal, f.len = {}, 0
                rp.frees[key] = f
            end
            f.tick = tick
            bld.free = f
            bld.freePending = { f, 0 } -- début du parcours : rien de travaillé
        else
            bld.free = O.newFree(job.boundary, tick)
        end
    end
    -- fourrières déjà travaillées (récolte) : les liaisons passent toujours par elles, jamais dans la culture
    bld.ringOnly = job.headlandFirst
    local entry = job.entry
    local innerPath = job.innerRingPath
    local radius = job.radius
    local advance = math.max(radius, 2 * v.width)
    local frame = job.frame

    -- le parcours part de l'entrée (liaison jusqu'au premier travail, sauf récolte qui y baisse l'outil)
    if not v.square and not (job.headlandFirst and #v.rings > 0) and job.startPoint == nil then
        bld:point(entry.x, entry.z, "link", nil)
    end

    local entryStartAt = nil
    local function entryPart()
        local entryStartAt = nil
    if v.square then
        -- (21/11, 1.1.9.5) récolte avec recul possible : carré d'entrée en éventail, avance puis recul (pas de spaghetti)
        local fromEntry = job.harvest and not job.chopper and job.headlandFirst and job.startPoint == nil
            and #v.rings > 0 and v.rings[1].index == 1
        local okFan, P0, h0 = false, nil, nil
        -- [FP-DEBUT arracheuse-plan] arracheuse : entrée en bandes depuis le bord ; moissonneuse, ensileuse inchangées
        local rootEntry = false
        local P1, h1 = nil, nil -- [FP arracheuse-bandes-pleines]
        if job.rootEntry and job.harvest and not job.chopper and v.canReverse ~= false then
            okFan, P0, h0, P1, h1 = O.entryRoot(bld, job.boundary, entry, v.width, radius * O.ROOT_R_K, fromEntry and v.rings[1].path or nil) -- [FP arracheuse-bandes-bord] rayon réel
            rootEntry = okFan
        end
        -- [FP-DEBUT arracheuse-plan-refait]
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree : arracheuse %s, recolte %s, ensileuse %s, recul %s, bandes %s", tostring(job.rootEntry), tostring(job.harvest),
                tostring(job.chopper), tostring(v.canReverse), tostring(rootEntry))
        end
        -- [FP-FIN arracheuse-plan-refait]
        -- [FP-FIN arracheuse-plan]
        if not okFan and job.harvest and not job.noFan and v.canReverse ~= false then
            -- [FP Moissonneuse-2-passes-entree] moissonneuse (coupe attelée, hors ensileuse) : 2 passes d'entrée
            local twoPasses = job.headerHarvest == true and not job.chopper
            if twoPasses and FPManeuver ~= nil and FPManeuver.log ~= nil then
                FPManeuver.log("moissonneuse (coupe attelee) : carre d'entree en eventail de 2 passes")
            end
            okFan, P0, h0 = O.entryFan(bld, job.boundary, entry, v.width, radius, fromEntry and v.rings[1].path or nil, twoPasses)
        end
        if not okFan then
            O.entrySquare(bld, job.boundary, entry, v.width, radius)
        elseif P0 ~= nil then
            entryStartAt = O.entryStart(bld, job.boundary, v.rings[1].path, P0, h0, rootEntry and radius * O.ROOT_R_K or radius, v.rings[1].index, -- [FP arracheuse-bandes-bord] rayon réel
                rootEntry and O.ROOT_START_ADV or nil) or false -- [FP arracheuse-plan] [FP arracheuse-entree-droite] départ du bout du dernier recul
            if entryStartAt == false and rootEntry and P1 ~= nil then -- [FP arracheuse-bandes-pleines] bandes de l'autre côté : sinon depuis l'entrée
                entryStartAt = O.entryStart(bld, job.boundary, v.rings[1].path, P1, h1, radius * O.ROOT_R_K, v.rings[1].index, O.ROOT_START_ADV) or false
            end
        end
    end
        return entryStartAt
    end
    -- (calcul étalé sans coroutine) entrée, tours, lignes, îlots : morceaux gardés (O.region)
    entryStartAt = O.region(bld, "entry", entryPart)
    if type(entryStartAt) == "table" then
        local c = {}
        for k, x in pairs(entryStartAt) do
            c[k] = x
        end
        entryStartAt = c
    end

    local function doIslands(list)
        for k, isl in ipairs(list) do
            O.region(bld, string.format("isl|%d|%s", k, tostring(isl.index)), function()
                local from = bld:last() or entry
                local _, _, q = geo.project(isl.path, from.x, from.z)
                O.link(bld, q, innerPath, "link")
                O.ring(bld, isl.path, q, 0, isl.index, false)
                bld:last().raise = true
            end)
        end
    end

    -- récolte : les tours d'îlots se font au fil des rangs ; sol : après le centre
    local function doCenter(start, withIslands)
        if bld.free ~= nil then
            O.region(bld, "stamp", function()
            -- toutes les fourrières (de tous les véhicules) sont faites avant les rangs
            for _, r in ipairs(job.allRings or {}) do
                bld.free:stampLoop(r.path, r.width / 2)
            end
            -- (17/11) hors récolte : les coins arrondis de la fourrière extérieure laissent un peu de culture au ras
            -- du bord ; on peut y manœuvrer (bande d'une demi-largeur le long du contour)
            if not job.harvest and job.boundary ~= nil and #v.rings > 0 and v.rings[1].index == 1 then
                bld.free:stampLoop(job.boundary, v.rings[1].width / 2)
            end
            end)
        end
        -- job.finish : point où finir les lignes (reste d'un camarade : à côté de lui), sinon l'entrée
        -- job.endPoint (« Finir ici ») : fin des lignes vers le point choisi (pesée fort quand rien ne vient après)
        local endRows = job.finish or job.endPoint or entry
        local weight = job.finish == nil and job.endPoint ~= nil and (job.headlandFirst or #v.rings == 0) and O.END_WEIGHT or nil
        local sWeight = nil
        if job.startPoint ~= nil and (not job.headlandFirst or #v.rings == 0) then
            start, sWeight = job.startPoint, O.END_WEIGHT -- (17/11) « Commencer ici » : lignes commencées au point choisi
        end
        if weight == nil and job.headlandFirst and job.finish == nil and job.endPoint == nil and not job.finishAtEntry then
            -- (17/11) fourrières d'abord, fin libre : les lignes partent au plus près de la fin des fourrières (pas de
            -- grande liaison en travers du champ) ; la fin près de l'entrée ne sert plus qu'à départager
            weight = O.FREE_END_WEIGHT
        end
        local isles = withIslands and v.islands or nil
        if weight == O.FREE_END_WEIGHT and #v.blocks > 0 then
            -- (17/11) deux ordres essayés : départ au plus près (court) et fin près de l'entrée (d'origine) ; le court est
            -- gardé sauf s'il donne plus de manœuvres invalides
            if FPPlan ~= nil and FPPlan.rp ~= nil then
                -- calcul étalé sans coroutine : chaque ordre est un morceau gardé ; le second part de l'état d'avant
                -- avec sa propre zone libre (copie faite une fois)
                local rp = FPPlan.rp
                local before = bld.pendingSnap
                if before == nil then
                    before = O.fullSnap(bld)
                    bld.pendingSnap = before
                end
                local mainFree = before.freeObj
                local restA, invA = O.region(bld, "ordreA", function()
                    local orderA = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, weight, sWeight)
                    local _, r = O.rows(bld, frame, orderA, radius, innerPath, isles, v.width)
                    O.sync(bld)
                    return r, bld.stats.invalid
                end, nil, nil, nil, true)
                local snapA = bld.pendingSnap or O.fullSnap(bld)
                local beforeB = {}
                for k, x in pairs(before) do
                    beforeB[k] = x
                end
                if mainFree ~= nil then
                    local key = tostring(rp.asmKey) .. "|B"
                    local fork = rp.frees[key]
                    if fork == nil then
                        fork = O.forkFree(mainFree, before.nFree)
                        rp.frees[key] = fork
                    end
                    beforeB.freeObj = fork
                end
                bld.pendingSnap = beforeB
                local restB, invB = O.region(bld, "ordreB", function()
                    local orderB = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, nil, sWeight)
                    local _, r = O.rows(bld, frame, orderB, radius, innerPath, isles, v.width)
                    O.sync(bld)
                    return r, bld.stats.invalid
                end, nil, nil, nil, true)
                if invA <= invB then
                    bld.pendingSnap = snapA
                    bld.freePending = nil
                    return restA
                end
                return restB
            end
            local before = bld:snapshot()
            local orderA = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, weight, sWeight)
            local _, restA = O.rows(bld, frame, orderA, radius, innerPath, isles, v.width)
            local invA = bld.stats.invalid
            local afterA = bld:restore(before)
            local orderB = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, nil, sWeight)
            local _, restB = O.rows(bld, frame, orderB, radius, innerPath, isles, v.width)
            if invA <= bld.stats.invalid then
                bld:restore(afterA)
                return restA
            end
            return restB
        end
        local order = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, weight, sWeight)
        local _, rest = O.rows(bld, frame, order, radius, innerPath, isles, v.width)
        return rest
    end

    if job.headlandFirst then
        local from = O.lastPoint(bld) or entry
        if #v.rings > 0 then
            local down = false
            -- (calcul étalé sans coroutine) approche du premier tour : un morceau gardé (O.region)
            from, down = O.region(bld, "approche", function()
            local from = bld:last() or entry
            local down = false
            if bld:last() == nil and job.startPoint ~= nil and v.rings[1].index == 1 then
                -- (17/11) « Commencer ici » : premier tour commencé à hauteur du point, sans trajet depuis l'entrée
                from = select(3, geo.project(v.rings[1].path, job.startPoint.x, job.startPoint.z))
            elseif bld:last() == nil and v.rings[1].index ~= 1 then
                -- tour intérieur : on rejoint son tour outil levé, sans travailler les tours des autres
                bld:point(entry.x, entry.z, "link", nil)
                O.link(bld, select(3, geo.project(v.rings[1].path, entry.x, entry.z)), nil, "link")
            elseif bld:last() == nil then
                -- la machine entre outil baissé depuis l'entrée
                bld.pass = bld.pass + 1
                bld:point(entry.x, entry.z, "headland", { lower = true, ring = v.rings[1].index })
                bld.pass = bld.pass - 1
                down = true
            elseif entryStartAt then
                from = entryStartAt
                down = true
            else
                O.link(bld, select(3, geo.project(v.rings[1].path, from.x, from.z)), nil, "link")
            end
            local c = {}
            for k, x in pairs(from) do
                c[k] = x
            end
            return c, down
            end)
            local c = {}
            for k, x in pairs(from) do
                c[k] = x
            end
            from = c
            O.ringSeries(bld, v.rings, from, advance, down)
        end
        doIslands(doCenter(O.lastPoint(bld) or entry, true))
    else
        doCenter(O.lastPoint(bld) or entry, false)
        doIslands(v.islands)
        if #v.rings > 0 then
            local inner = {}
            for i = #v.rings, 1, -1 do
                inner[#inner + 1] = v.rings[i]
            end
            local from = O.lastPoint(bld) or entry
            -- le dernier tour (extérieur) doit finir près de l'entrée (ou du point « Finir ici ») : on commence
            -- chaque tour à sa hauteur
            local target = job.endPoint or entry
            local _, _, q = geo.project(inner[1].path, target.x, target.z)
            if job.endPoint == nil and geo.dist(from, entry) > 2 * geo.dist(from, q) then
                -- un peu en avant sur le tour : arrivée en biais, le tracteur ne file pas vers le bord
                q = geo.ahead(inner[1].path, from.x, from.z, bld.reachAhead or 0)
            elseif #inner > 1 then
                -- (18/11) départ reculé des diagonales qui suivent : le dernier tour finit à hauteur de l'entrée (ou
                -- du point « Finir ici »), pas une diagonale plus loin
                local back = 0
                for i = 2, #inner do
                    back = back + O.ringAdvance(bld, inner[i], advance)
                end
                q = geo.ahead(inner[1].path, q.x, q.z, -back)
            end
            O.region(bld, "vers-tours", function()
                O.link(bld, q, innerPath, "link")
            end)
            O.ringSeries(bld, inner, q, advance)
        end
    end

    O.sync(bld)
    O.freeSync(bld)
    if job.finishAtEntry and #bld.wps > 0 then
        -- le dernier passage continue outil baissé jusqu'à l'entrée
        local last = bld:last()
        last.raise = false
        local outerFinal = not job.headlandFirst and #v.rings > 0 and v.rings[1].index == 1
        local via = innerPath
        if outerFinal then
            via = nil -- déjà sur la fourrière extérieure : tout droit jusqu'à l'entrée
        end
        -- (17/11) rouleau : sortie lisse jusqu'à l'entrée quand elle reste dans le champ (FieldPlanGrass.lua)
        local smooth = job.headlandFirst and FPPlanGrass ~= nil and FPPlanGrass.exitPath(job.boundary, bld.wps, entry, radius) or nil
        if smooth ~= nil then
            for k = 2, #smooth do
                bld:point(smooth[k].x, smooth[k].z, "exit", nil)
            end
        else
            O.link(bld, entry, via, "exit", nil)
        end
        bld:last().raise = true
    end
    -- [FP-DEBUT plan-sans-manoeuvre] points de début et de fin du parcours
    if job.vine == nil and #bld.wps > 0 then
        bld.wps[1].planStart = true
        bld.wps[#bld.wps].planEnd = true
    end
    -- [FP-FIN plan-sans-manoeuvre]
    O.tractorPositions(bld.wps, v.offsetX or 0)
    if tick then
        tick(2 * #bld.wps)
    end
    local st = bld.stats
    if st.warned > O.MAX_WARNINGS and job.warnings ~= nil then
        job.warnings[#job.warnings + 1] = string.format("véhicule %s : %d autre(s) manœuvre(s) à vérifier", tostring(v.id),
            st.warned - O.MAX_WARNINGS)
    end
    return bld.wps, { count = st.count, reverse = st.reverse, invalid = st.invalid, shortened = st.shortened, sideCover = st.sideCover }
end

-- position du tracteur pour chaque point (tx, tz) : outil décalé de offsetX vers la gauche du véhicule
function O.tractorPositions(wps, offsetX)
    local n = #wps
    for i, w in ipairs(wps) do
        if w.tractorSet then
            -- point de manœuvre : tracteur donné par le catalogue (outil supposé centré)
            w.tractorSet = nil
        elseif offsetX == 0 or n < 2 then
            w.tx, w.tz = w.x, w.z
        else
            local a, b
            local nxt = wps[i + 1]
            if nxt ~= nil and (nxt.reverse == true) == (w.reverse == true) or i == 1 then
                a, b = w, nxt
            else
                a, b = wps[i - 1], w
            end
            local dx, dz = b.x - a.x, b.z - a.z
            local L = math.sqrt(dx * dx + dz * dz)
            if L < 1e-6 then
                w.tx, w.tz = w.x, w.z
            else
                dx, dz = dx / L, dz / L
                if b.reverse == true then
                    dx, dz = -dx, -dz -- en recul le véhicule regarde à l'opposé du déplacement
                end
                -- gauche du véhicule (x vers l'est, z vers le sud) : (dz, -dx)
                w.tx, w.tz = w.x - offsetX * dz, w.z + offsetX * dx
            end
        end
    end
end

return O
