-- ============================================================================================================
-- FarmPilot : FieldPlanRemainder.lua
-- Lignes d'une zone « reste » pour un véhicule d'une autre largeur qui rejoint un camarade (17/11/2026).
-- PUR CALCUL, aucun appel au jeu (testable hors jeu).
--
-- Règles appliquées :
-- - zone reste = bande entre la frontière choisie dans les lignes encore à faire du camarade et le bord opposé de sa
--   bande (bord de sa dernière ligne), même orientation de lignes (angle du plan) ;
-- - le camarade garde la ligne en cours, la ligne suivante (il tourne peut-être déjà vers elle) et autant de lignes
--   qu'il faut pour que les deux finissent ensemble (même nombre de lignes au plus près ; à égalité, il en garde plus) ;
-- - le nouveau véhicule travaille avec SA largeur : sa première ligne touche le bord opposé, il avance vers le
--   camarade ; sa dernière ligne recouvre la dernière ligne gardée du camarade d'exactement le chevauchement réglé ;
--   ce qui ne tombe pas juste est réparti également entre ses propres lignes (chacune recouvre un peu plus la
--   suivante, jamais moins que le chevauchement réglé) : ni trou, ni recouvrement en plus à la jonction ;
-- - seulement si les lignes à faire du camarade forment une suite régulière dans un seul sens (un bloc) ; sinon nil ;
-- - lignes coupées par la limite du centre du champ (même bande de fourrières que le générateur : FPPlanRows.edges,
--   FPPlanRows.rows), gardées seulement en face des lignes du camarade (jamais dans un autre bloc) ;
-- - ordre, demi-tours, liaisons : ceux du générateur (FPPlanOrder.assemble, catalogue de manœuvres s'il est chargé),
--   départ au bord opposé, fin des lignes à côté du camarade (job.finish de FPPlanOrder) ;
-- - calcul étalé : job:step(budget) comme FPPlan (coroutine, budget en opérations).
--
-- API : FPPlanRemainder.prepare(input) -> prep | nil, raison ; FPPlanRemainder.newJob(input) -> job ;
--       job:step(budget) -> done ; job:result() -> { waypoints, prep, rows, maneuvers, warnings } | nil, raison ;
--       FPPlanRemainder.centerBand(settings) ; FPPlanRemainder.rowSegments(wps, a, b, frame) ;
--       FPPlanRemainder.newRingsJob(input + slot, entry, clockwise) : fourrières encore à faire du camarade (tours
--       d'origine de son véhicule) refaites à la largeur du dernier des deux à finir (bord extérieur de chaque tour au
--       même endroit, tours plus étroits répartis également), même ordre que le générateur (intérieur -> extérieur,
--       fin près de l'entrée).
-- input = { plan, settings, mateWps, cur (point visé du camarade), to (dernier point de son morceau), mateWidth,
--           width, overlap, boundary, radius, cornerStyle, outside, vehicle = { id, offsetX, hitch, frontMarker,
--           backMarker, canReverse } }
--
-- Branché par : Modes/AutonomousFieldWorkShare.lua (aide d'une autre largeur). Chargé par register.lua juste après
-- FieldPlanGenerator.lua.
-- ============================================================================================================

FPPlanRemainder = {}
local M = FPPlanRemainder

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
M.MIN_SPACING = 0.05     -- m : deux lignes plus proches = pas une suite
M.SPACING_SLACK = 0.1    -- m tolérés au-delà d'une largeur entre deux lignes du camarade
M.DEFAULT_BUDGET = 400   -- opérations par pas
M.U_MARGIN = 1.0         -- m : lignes gardées seulement en face de celles du camarade (± largeur + ça)

local function R()
    return FPPlanRows
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- bande des fourrières (distance du contour au centre), comme le générateur : tours à tour de rôle entre les
-- véhicules du plan d'origine (pas ceux ajoutés pour un reste), chevauchement entre tours
function M.centerBand(settings)
    local n = tonumber(settings ~= nil and settings.headlandCount) or 0
    local vs = {}
    for _, v in ipairs(settings ~= nil and settings.vehicles or {}) do
        if not v.remainder then
            vs[#vs + 1] = v
        end
    end
    local ov = tonumber(settings ~= nil and settings.overlap) or 0.1
    if n <= 0 or #vs == 0 then
        return 0
    end
    local offset, inner = 0, 0
    for k = 1, n do
        local w = tonumber(vs[(k - 1) % #vs + 1].width) or 0
        inner = offset + w
        offset = offset + w - ov
    end
    return math.max(0.1, inner - ov / 2)
end

-- lignes (suite de points « row » finie par la levée ; la baisse peut être dans la manœuvre d'avant) commençant
-- entre a et b : { i1 (premier point), i2 (levée), v, u1, u2 }
function M.rowSegments(wps, a, b, frame)
    local list = {}
    local i = math.max(1, a)
    b = math.min(b, #wps)
    -- point a au milieu d'une ligne : cette ligne n'est pas comptée (elle est en cours)
    while i <= b and i > 1 and wps[i].kind == "row" and wps[i - 1].kind == "row" and not wps[i - 1].raise do
        i = i + 1
    end
    while i <= b do
        if wps[i].kind == "row" then
            local j = i
            while j < b and not wps[j].raise and wps[j + 1].kind == "row" do
                j = j + 1
            end
            if wps[j].raise then
                local sv, n, umin, umax = 0, 0, math.huge, -math.huge
                for k = i, j do
                    local u, v = R().toUV(frame, wps[k].x, wps[k].z)
                    sv = sv + v
                    n = n + 1
                    umin = math.min(umin, u)
                    umax = math.max(umax, u)
                end
                list[#list + 1] = { i1 = i, i2 = j, v = sv / n, u1 = umin, u2 = umax }
            end
            i = j + 1
        else
            i = i + 1
        end
    end
    return list
end

-- ------------------------------------------------------------------------------------------------------------
-- Frontière et positions des lignes (rapide : pas de géométrie du champ)
-- ------------------------------------------------------------------------------------------------------------
function M.prepare(input)
    local plan = input.plan
    if plan == nil or plan.angle == nil then
        return nil, "plan sans angle"
    end
    local frame = R().frame(plan.angle)
    local w1, w2 = tonumber(input.mateWidth) or 0, tonumber(input.width) or 0
    local o = math.max(0, tonumber(input.overlap) or 0)
    if w1 <= 0 or w2 <= o then
        return nil, "largeur inconnue"
    end
    local segs = M.rowSegments(input.mateWps, input.cur, input.to, frame)
    if #segs < 2 then
        return nil, "moins de deux lignes à faire"
    end
    local dir = segs[2].v > segs[1].v and 1 or -1
    for k = 1, #segs - 1 do
        local d = (segs[k + 1].v - segs[k].v) * dir
        if d < M.MIN_SPACING or d > w1 + M.SPACING_SLACK then
            return nil, "lignes du camarade pas d'un seul bloc"
        end
    end
    local F = segs[#segs].v + dir * w1 / 2
    local s2 = w2 - o
    local best = nil
    for keep = 1, #segs - 1 do
        local E = segs[keep].v + dir * w1 / 2
        local G = (F - E) * dir + o
        local n2 = math.max(1, math.ceil((G - w2) / s2 - 1e-6) + 1)
        local score = math.abs(keep - n2)
        if best == nil or score < best.score or (score == best.score and keep > best.keep) then
            best = { keep = keep, E = E, G = G, n2 = n2, score = score }
        end
    end
    local positions = {}
    local base = best.E - dir * o
    if best.n2 == 1 then
        positions[1] = base + dir * w2 / 2
    else
        local step = (best.G - w2) / (best.n2 - 1)
        for i = 0, best.n2 - 1 do
            positions[#positions + 1] = base + dir * (w2 / 2 + i * step)
        end
    end
    local umin, umax = math.huge, -math.huge
    for k = best.keep + 1, #segs do
        umin = math.min(umin, segs[k].u1)
        umax = math.max(umax, segs[k].u2)
    end
    return {
        frame = frame, dir = dir, keep = best.keep, e = segs[best.keep].i2, lastRowEnd = segs[#segs].i2, segs = segs,
        E = best.E, F = F, n2 = best.n2, positions = positions, uMin = umin, uMax = umax, w1 = w1, w2 = w2, overlap = o,
        mateRows = best.keep, step = best.n2 > 1 and (best.G - w2) / (best.n2 - 1) or nil
    }
end

-- ------------------------------------------------------------------------------------------------------------
-- Calcul complet (étalé)
-- ------------------------------------------------------------------------------------------------------------
local function run(job, tick)
    local input = job.input
    local prep, why = M.prepare(input)
    if prep == nil then
        error({ reason = why })
    end
    local geo, rows = FPPlanGeometry, R()
    local H = M.centerBand(input.settings)
    local loops = { input.boundary }
    if H > 0 then
        loops = geo.offsetInside(input.boundary, H, tick)
        if #loops == 0 then
            error({ reason = "aucune place pour les lignes" })
        end
    end
    local edges = rows.edges(prep.frame, loops, H, nil)
    local sorted = {}
    for i, p in ipairs(prep.positions) do
        sorted[i] = p
    end
    table.sort(sorted)
    local all = rows.rows(edges, sorted, prep.w2, tick, H)
    local kept = {}
    local margin = prep.w2 + M.U_MARGIN
    for _, r in ipairs(all) do
        if math.min(r.u2, prep.uMax + margin) - math.max(r.u1, prep.uMin - margin) > 0 then
            kept[#kept + 1] = r
        end
    end
    if #kept == 0 then
        error({ reason = "aucune ligne dans la zone reste" })
    end
    local blocks = rows.blocks(kept)
    -- départ : ligne du bord opposé, au bout le plus proche de la fin des lignes du camarade
    local far = prep.positions[#prep.positions]
    local first = nil
    for _, r in ipairs(kept) do
        if first == nil or math.abs(r.v - far) < math.abs(first.v - far) then
            first = r
        end
    end
    local lastSeg = prep.segs[#prep.segs]
    local mateEnd = input.mateWps[lastSeg.i2]
    local mu = R().toUV(prep.frame, mateEnd.x, mateEnd.z)
    local u = math.abs(first.u1 - mu) <= math.abs(first.u2 - mu) and first.u1 or first.u2
    local ex, ez = R().toXZ(prep.frame, u, first.v)
    -- fin : ligne voisine du camarade, côté où il finit ses lignes
    local fx, fz = R().toXZ(prep.frame, mu, prep.positions[1])
    local warnings = {}
    local shared = {
        islandPolys = {}, allRings = {}, cornerStyle = input.cornerStyle or "auto", outside = input.vine ~= nil and input.outside or nil, warnings = warnings,
        entry = { x = ex, z = ez }, finish = { x = fx, z = fz }, boundary = input.boundary, innerRingPath = input.plan.headlands ~= nil and input.plan.headlands[#input.plan.headlands] or nil,
        radius = tonumber(input.radius) or 7, frame = prep.frame, headlandFirst = false, finishAtEntry = false,
        standingCrop = input.settings ~= nil and input.settings.standingCrop or nil,
    }
    local v = input.vehicle or {}
    local pv = { id = v.id or "reste", width = prep.w2, offsetX = v.offsetX or 0, hitch = v.hitch, frontMarker = v.frontMarker,
        backMarker = v.backMarker, canReverse = v.canReverse ~= false, rings = {}, islands = {}, blocks = blocks, square = false }
    local wps, st = FPPlanOrder.assemble(shared, pv, tick)
    job.out = { waypoints = wps, prep = prep, rows = kept, maneuvers = st, warnings = warnings, centerBand = H }
end

-- ------------------------------------------------------------------------------------------------------------
-- Fourrières du camarade refaites à la largeur du dernier (tours d'origine du véhicule slot)
-- ------------------------------------------------------------------------------------------------------------
-- centres (décalage depuis le contour) des tours à la largeur w2 couvrant chaque tour du slot : bord extérieur
-- au même endroit ; plusieurs tours répartis également si l'outil est plus étroit
function M.ringTargets(settings, slot, w2, overlap)
    local vs = {}
    for _, v in ipairs(settings ~= nil and settings.vehicles or {}) do
        if not v.remainder then
            vs[#vs + 1] = v
        end
    end
    local n = tonumber(settings ~= nil and settings.headlandCount) or 0
    local o = math.max(0, tonumber(overlap) or 0)
    local out = {}
    if #vs == 0 or w2 <= o then
        return out
    end
    local offset = 0
    for k = 1, n do
        local idx = (k - 1) % #vs + 1
        local w = tonumber(vs[idx].width) or 0
        if idx == slot then
            local m = w2 >= w - 1e-6 and 1 or (math.ceil((w - w2) / (w2 - o) - 1e-6) + 1)
            for i = 0, m - 1 do
                local c = m == 1 and (offset + w2 / 2) or (offset + w2 / 2 + i * (w - w2) / (m - 1))
                out[#out + 1] = { center = c, ring = k, band = { offset, offset + w } }
            end
        end
        offset = offset + w - o
    end
    return out
end

local function runRings(job, tick)
    local input = job.input
    local w2 = tonumber(input.width) or 0
    local targets = M.ringTargets(input.settings, input.slot, w2, input.overlap)
    if #targets == 0 then
        error({ reason = "aucune fourrière à refaire" })
    end
    local widths, map = {}, {}
    local cur = 0
    for i, t in ipairs(targets) do
        local edge = t.center - w2 / 2
        if edge - cur > 0.01 then
            widths[#widths + 1] = { width = edge - cur, overlap = 0 }
        end
        local nxt = targets[i + 1]
        local ov = 0
        if nxt ~= nil and nxt.center - w2 / 2 < edge + w2 then
            ov = edge + w2 - (nxt.center - w2 / 2)
        end
        widths[#widths + 1] = { width = w2, overlap = ov }
        map[#widths] = i
        cur = edge + w2 - ov
    end
    local warnings = {}
    local built = FPPlanHeadlands.buildField(input.boundary, widths, tonumber(input.radius) or 7, input.clockwise ~= false, tick, warnings,
        input.cornerStyle or "auto", nil, true) -- (18/11) sens du plan (input.clockwise), coins vifs gardés dans les deux sens
    local rings = {}
    for k, r in ipairs(built) do
        if map[k] ~= nil then
            r.index = #rings + 1
            r.vehicle = 1
            if FPManeuver ~= nil then
                local o = r.offset - r.width / 2
                r.bounds = o > 0.05 and (FPPlanGeometry.offsetInside(input.boundary, o, tick)[1] or input.boundary) or input.boundary
            end
            rings[#rings + 1] = r
        end
    end
    if #rings == 0 then
        error({ reason = "fourrières impossibles à cette largeur" })
    end
    local shared = {
        islandPolys = {}, allRings = {}, cornerStyle = input.cornerStyle or "auto", outside = input.vine ~= nil and input.outside or nil, warnings = warnings,
        entry = input.entry or input.plan.entry, boundary = input.boundary, innerRingPath = rings[#rings].path,
        radius = tonumber(input.radius) or 7, frame = R().frame(input.plan.angle or 0), headlandFirst = false, finishAtEntry = false,
        standingCrop = input.settings ~= nil and input.settings.standingCrop or nil,
    }
    local v = input.vehicle or {}
    local pv = { id = v.id or "fourrieres", width = w2, offsetX = v.offsetX or 0, hitch = v.hitch, frontMarker = v.frontMarker,
        backMarker = v.backMarker, canReverse = v.canReverse ~= false, rings = rings, islands = {}, blocks = {}, square = false }
    local wps, st = FPPlanOrder.assemble(shared, pv, tick)
    job.out = { waypoints = wps, rings = rings, targets = targets, maneuvers = st, warnings = warnings }
end

local Job = {}
Job.__index = Job

-- fourrières du camarade (slot) refaites à la largeur width : même job étalé
function M.newRingsJob(input)
    local job = M.newJob(input)
    job.fn = function()
        runRings(job, job.tick)
    end
    return job
end

function M.newJob(input)
    local job = setmetatable({ input = input, done = false, used = 0, budget = M.DEFAULT_BUDGET }, Job)
    local function tick(n)
        job.used = job.used + (n or 1)
        if job.co ~= nil and job.used >= job.budget and (FPPlan ~= nil and FPPlan.canPause ~= nil and FPPlan.canPause()) then -- (30/11) comme FPPlan
            job.used = 0
            coroutine.yield()
        end
    end
    job.tick = tick
    job.fn = function()
        run(job, tick)
    end
    return job
end

function Job:step(budget)
    if self.done then
        return true
    end
    self.budget = budget or M.DEFAULT_BUDGET
    self.used = 0
    local ok, err
    if coroutine == nil then
        -- (30/11 soir) pas de coroutine dans le jeu : calcul du reste fait d'un coup (court : un morceau de champ)
        ok, err = pcall(self.fn)
        self.done = true
    else
        if self.co == nil then
            self.co = coroutine.create(self.fn)
            if FPPlan ~= nil and FPPlan.ownThreads ~= nil then
                FPPlan.ownThreads[self.co] = true
            end
        end
        ok, err = coroutine.resume(self.co)
        if coroutine.status(self.co) == "dead" then
            self.done = true
        end
    end
    if not ok then
        self.done = true
        self.out = nil
        self.reason = type(err) == "table" and err.reason or ("erreur de calcul : " .. tostring(err))
    end
    return self.done
end

function Job:result()
    if not self.done then
        return nil, "calcul en cours"
    end
    if self.out == nil then
        return nil, self.reason or "aucune ligne"
    end
    return self.out
end

-- raccourci : tout d'un coup (tests) ; rings = true : fourrières
function M.generate(input, rings)
    local job = rings and M.newRingsJob(input) or M.newJob(input)
    local guard = 0
    while not job:step(100000) and guard < 100000 do
        guard = guard + 1
    end
    return job:result()
end

return M
