-- [morceau] Maneuver : appel du catalogue et manœuvre d'un passage à l'autre. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, plog, G, unit = fpp.O, fpp.plog, fpp.G, fpp.unit -- [morceau]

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
        outerCorner = corner and bld.outerCorner or nil, -- [FP angle-par-dehors] angle rentrant
        harvest = corner == true and job.harvest == true or nil, -- (21/11, 1.1.9.5) récolte : coin manqué plus cher (MISS_PEN_HARVEST)
        outside = job.outside,
        toolRoom = corner and job.toolRoom or nil, -- [FP outil-place-capteur] Strict : place de l'outil hors du champ
        obstacleAt = job.obstacleAt, -- (21/11, 1.1.9.7) obstacle fixe touché par la manœuvre près du bord : candidat refusé
        obstacleCache = job.obstacleCache,
        obstHalf = job.vine ~= nil and FPManeuverCheck ~= nil and FPManeuverCheck.OBST_HALF_VINE or nil, -- (03/12) vigne : marge 0,25 m
        tick = bld.tick,
        frontCorner = corner == true and job.chopper == true or nil, -- (18/11) ensileuse, voir FieldPlanChopperCorner.lua
        chopperCache = corner and job.chopperCache or nil, -- ensileuse : formes gardées d'un essai à l'autre du même angle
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
    -- [FP-DEBUT plan-dans-le-champ] repère au ras du bord : avancé un peu moins, pour rester dans le champ
    local adv, field = O.LIVE_MARK, bld.job ~= nil and (bld.job.rawBoundary or bld.job.boundary) or nil
    while field ~= nil and adv > O.LIVE_MARK_MIN
        and not G().segInside(field, b, { x = b.x + adv * math.cos(h0), z = b.z + adv * math.sin(h0) }) do
        adv = math.max(O.LIVE_MARK_MIN, adv - 0.05)
    end
    -- fin de ligne posée sur le bord même : reculée d'autant, le repère reste dans le champ
    if field ~= nil and bld.job.vine == nil and G().inside(field, b.x, b.z)
        and not G().segInside(field, b, { x = b.x + adv * math.cos(h0), z = b.z + adv * math.sin(h0) }) then
        b.x, b.z = b.x - adv * math.cos(h0), b.z - adv * math.sin(h0)
    end
    -- [FP-FIN plan-dans-le-champ]
    bld:point(b.x + adv * math.cos(h0), b.z + adv * math.sin(h0), "turn",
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
        local sx, sz = p.x - t * math.cos(h0), p.z - t * math.sin(h0)
        local sg = turn > 0 and 1 or -1
        local cx, cz = sx - sg * R * math.sin(h0), sz + sg * R * math.cos(h0)
        local n = math.max(1, math.ceil(R * phi / O.CORNER_ARC_STEP))
        -- [FP-DEBUT plan-dans-le-champ] arrondi qui coupe hors du champ (coin rentrant) : coin droit
        local fits = true
        if bld.job.boundary ~= nil and bld.job.vine == nil then
            local a = { x = sx, z = sz }
            for k = 1, n do
                local h = h0 + turn * k / n
                local b = { x = cx + sg * R * math.sin(h), z = cz - sg * R * math.cos(h) }
                fits = fits and G().segInside(bld.job.boundary, a, b)
                a = b
            end
        end
        -- [FP-FIN plan-dans-le-champ]
        if fits and t <= O.straightBehind(bld, p, h0) + 0.05 and t <= (o.fanAhead or 0) + 0.05 then
            local wps = bld.wps
            while #wps > 1 and wps[#wps].row == bld.pass and not wps[#wps].lower
                and (wps[#wps].x - sx) * math.cos(h0) + (wps[#wps].z - sz) * math.sin(h0) > 0.05 do
                wps[#wps] = nil
            end
            bld:lineTo(sx, sz, "headland", ring, O.HEADLAND_STEP)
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
fpp.warnManeuver, fpp.emit, fpp.account, fpp.dubinsTurn = warnManeuver, emit, account, dubinsTurn -- [morceau]
