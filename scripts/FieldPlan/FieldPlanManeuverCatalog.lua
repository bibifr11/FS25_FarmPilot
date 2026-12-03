-- ============================================================================================================
-- FarmPilot : FieldPlanManeuverCatalog.lua
-- Manœuvres de bout de rang, partie 4 : le CATALOGUE et la NOTE. Pour un bout de rang (ou un coin de fourrière),
-- calcule toutes les manœuvres possibles, simule l'attelage complet sur chacune, rejette celles qui sortent de la
-- zone permise et garde la meilleure. Table globale FPManeuver.
-- 17/11/2026
--
-- Contrat :
--   FPManeuver.candidates(ctx) -> { { kind, waypoints = { { x, z, reverse, lower, raise }, ... }, cost, valid,
--                                     reason }, ... }   (valides d'abord, par note croissante)
--   FPManeuver.best(ctx) -> cand | nil, raison
--   ctx = { from = { x, z, dir = { x, z } }, to = { x, z, dir }, turnRadius, width, frontMarker, backMarker,
--           hitch = { kind = "porte" | "traine" | "semiporte", h, L }, canReverse, field, islands, free,
--           corner, cornerStyle = "droit" | "arrondi" | "auto" (coins seulement, "auto" par défaut),
--           outside = fonction(x, z) -> bool (facultatif : true si l'on peut rouler HORS du polygone du champ à cet
--           endroit, herbe ou chemin ; en jeu le contrôle Strict ; nil = rester dans le champ),
--           outsideBand = m (défaut 6) : hors du champ, permis seulement à moins de outsideBand du contour,
--           offsetX = m (décalage latéral de l'outil, + = gauche du véhicule, (dz, -dx) pour un cap (dx, dz), x vers l'est et z vers le sud : convention du plan),
--           cornerBounds = polygone (facultatif : bord extérieur de la fourrière en cours, là où l'outil doit aller
--           « au ras » dans un coin ; par défaut le champ, ce qui convient à la fourrière extérieure),
--           tractor = { front, rear, width } (facultatif),
--           frontCorner = true (facultatif, 18/11 : ensileuse, coins en plus de FieldPlanChopperCorner.lua) }
--   from / to : centre de l'outil (point de travail) en fin de passe et en début de passe suivante.
--   Les points rendus sont ceux du POINT DE CONDUITE du tracteur (essieu arrière) ; reverse = le morceau qui mène à
--   ce point se fait en marche arrière ; raise sur le premier point, lower sur le dernier (sauf coin arrondi, où
--   l'outil reste au travail). En plus du contrat : startTool / endTool (centre de l'outil au premier / dernier
--   point : dans un coin ils peuvent différer de from / to, la passe est à couper là), working, time, missed,
--   reverseLength, cusps, toolPath, invalid, rowConflict (raison si la fin de passe ou l'entrée de la suivante
--   met déjà l'attelage hors zone : à corriger dans les passes, pas dans la manœuvre).
--
-- Catalogue : demi-tour (2 quarts + droite), ampoule (oméga, avant seulement), demi-tour en Y (porté), équerre
-- (avance, recul droit, avance ; traîné : avance d'alignement avant le recul), chacun aussi en variante « -recul »
-- (recul d'abord quand la fourrière est trop étroite, puis recul jusqu'au début du rang si besoin) ; coins : coin
-- arrondi (outil au travail), coin carré avec recul (outil jusqu'au coin vif puis jusqu'au bord suivant), boucle 270°.
-- (18/11) outil traîné : le recul final court d'une variante « -recul » est remplacé, si l'avant tient, par « -avant » :
-- pas de recul final, l'outil se baisse en entrant dans la passe et s'aligne en roulant (lowerEarly).
--
-- Règles appliquées :
-- - pur calcul, déterministe (ordre fixe, égalités départagées par l'ordre du catalogue) ;
-- - marche arrière permise pour tous les outils (ctx.canReverse), alignement avant tout recul d'un outil traîné ;
-- - note = temps estimé (marche arrière plus lente, arrêt à chaque rebroussement) + pénalité par mètre de recul
--   + pénalité par m² manqué dans un coin ;
-- - aucun candidat valide : avertissement [FP-Plan] et repli sur le « moins mauvais » marqué invalid = true.
-- - (18/11) coin en style « auto » sans candidat valide : derniers choix de FieldPlanAutoCorner.lua (coin récolté en
--   avançant, arrondi au plus serré qui passe, boucle au travail) avant ce repli.
--
-- Branché par : rien pour l'instant (le générateur l'appellera) ; nécessite FieldPlanManeuverShapes.lua,
-- FieldPlanManeuverKinematics.lua, FieldPlanManeuverCheck.lua chargés avant.
-- ============================================================================================================

FPManeuver = {}
local M = FPManeuver

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
M.V_FWD = 2.8            -- m/s en manœuvre avant (10 km/h)
M.V_REV = 1.4            -- m/s en marche arrière, outil porté
M.V_REV_TRAILED = 1.0    -- m/s en marche arrière, outil traîné
M.CUSP_S = 3.0           -- s perdues à chaque rebroussement
M.REV_PEN = 0.3          -- s ajoutées par mètre de recul (gêne, précision)
M.MISS_PEN = 0.8         -- s ajoutées par m² manqué dans un coin
M.MISS_PEN_HARVEST = 10  -- (21/11, 1.1.9.5) récolte (ctx.harvest) : culture laissée debout dans un coin bien plus chère ; le coin carré
                         -- avec recul passe avant l'arrondi, l'arrondi seulement quand le carré ne passe pas (Lexion champ 56)
M.ENTRY_MIN = 1.0        -- m de ligne droite avant la baisse, outil porté
M.SHIFT_MARGIN = 0.3     -- m de marge quand on recule une manœuvre faute de place
M.SHIFT_TRIES = 4        -- essais de recul d'une manœuvre faute de place
M.SLIDE_STEP = 4.0       -- m, pas du dernier essai (manœuvre cherchée plus en arrière le long de la passe finie)
M.SHIFT_STEP = 2.0       -- m, pas de recul quand la place mesurée droit devant ne dit rien
M.REV_END_MARGIN = 0.4    -- m : un recul final d'outil traîné (demi-tour) finit l'outil autant AVANT le point de
                          -- baisse ; coin carré : pas de marge, l'outil y est au ras du bord (point de baisse exact)
M.SHORT_ALIGN = { 0.85, 0.7, 0.6 } -- outil traîné à l'étroit (équerres, coin carré) : fractions de l'avance d'alignement essayées
M.SNAP_END = 0.8        -- m : recul final plus court que cela évité si la marge le permet
M.FWD_ENTRY_MAX = 15.0   -- m : outil traîné, recul final « court » remplacé par une entrée en avant (outil baissé
                         -- en entrant, aligné en roulant) : au plus ~ un attelage tracteur + outil traîné, ou sa
                         -- distance d'alignement si plus longue ; au-delà, recul gardé ; < 0 : jamais (essais)
M.END_POS_TOL = 0.35     -- m, écart toléré de l'outil sur le début de passe (ou END_POS_REL x largeur)
M.END_POS_REL = 0.08
M.END_ANG_TOL = math.rad(4)
M.CORNER_MIN = math.rad(10)  -- déviation entre passes : en dessous ou au-dessus de 180 - CORNER_MIN, pas un coin
M.ECHO = false
M.EVAL_TICK = 2500         -- (28/11) opérations comptées par manœuvre essayée (pause du calcul étalé)

local S = FPManeuverShapes
local K = FPManeuverKinematics
local C = FPManeuverCheck

local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min
local atan2 = math.atan2
local PI = math.pi

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
function M.log(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
    if M.ECHO then
        print(string.format("[FP-Plan] " .. fmt, ...))
    end
end

local function unit(d)
    local l = sqrt(d.x * d.x + d.z * d.z)
    if l < 1e-9 then
        return { x = 1, z = 0 }
    end
    return { x = d.x / l, z = d.z / l }
end

local function add(p, d, k)
    return { x = p.x + k * d.x, z = p.z + k * d.z }
end

local function dot(a, b)
    return a.x * b.x + a.z * b.z
end

local function left(d)
    return { x = -d.z, z = d.x }
end

-- tracteur (essieu arrière) <-> centre de l'outil, attelage droit, cap d : outil à a m derrière, outil = tracteur + ox × gauche, gauche = (dz, -dx)
local function toTractor(m, p, d)
    return { x = p.x + m.a * d.x - m.ox * d.z, z = p.z + m.a * d.z + m.ox * d.x }
end

local function toTool(m, p, d)
    return { x = p.x - m.a * d.x + m.ox * d.z, z = p.z - m.a * d.z - m.ox * d.x }
end

M.SIDE_LEAD_STEP = 0.5 -- (03/12) m : prétailleuse, virage repoussé par pas après la passe finie
M.SIDE_LEAD_TRIES = 16

local function prepare(ctx)
    local P = { ctx = ctx }
    P.m = K.model(ctx)
    P.r = ctx.turnRadius
    P.d0 = unit(ctx.from.dir)
    P.d1 = unit(ctx.to.dir)
    P.h0 = atan2(P.d0.z, P.d0.x)
    P.h1 = atan2(P.d1.z, P.d1.x)
    P.canReverse = ctx.canReverse ~= false
    P.entry = P.m.trailed and P.m.align or M.ENTRY_MIN
    -- (01/12) vigne : ligne droite dans l'axe du rang avant son début, l'attelage y arrive aligné (sinon le capteur
    -- voit les piquets) ; ctx.entryMin donné par M.bestAligned
    if ctx.entryMin ~= nil and ctx.entryMin > P.entry then
        P.entry = ctx.entryMin
        P.entryAlign = true
    end
    P.vRev = P.m.trailed and M.V_REV_TRAILED or M.V_REV
    P.endMargin = P.m.trailed and M.REV_END_MARGIN or 0
    local dev = abs(K.wrap(P.h1 - P.h0))
    if ctx.corner == nil then
        P.corner = dev > M.CORNER_MIN and dev < PI - M.CORNER_MIN
    else
        P.corner = ctx.corner == true
    end
    return P
end

-- ------------------------------------------------------------------------------------------------------------
-- Évaluation d'un tracé
-- ------------------------------------------------------------------------------------------------------------
-- t = { kind, start = { x, z }, segs, startTool, endTool, working, frame, raise, lower (pour le coin) , corner }
local function evaluate0(P, t)
    local ctx, m, r = P.ctx, P.m, P.r
    if ctx.tick ~= nil and (ctx.direct or (FPPlan ~= nil and FPPlan.yieldInPcall ~= nil and FPPlan.yieldInPcall())) then
        ctx.tick(M.EVAL_TICK) -- (28/11) le catalogue fait 99 % du calcul : pause possible entre deux essais
    end
    local pts = S.integrate(t.start.x, t.start.z, P.h0, t.segs, r, C.SAMPLE_STEP)
    local poses, kreason = K.simulate(m, pts)
    local zone = {
        from = { x = t.startTool.x, z = t.startTool.z, dx = P.d0.x, dz = P.d0.z },
        to = { x = (t.zoneTo or t.endTool).x, z = (t.zoneTo or t.endTool).z, dx = P.d1.x, dz = P.d1.z },
        halfW = m.width / 2, toolLen = m.toolLen, working = t.working,
        workFwd = t.workFwd, -- (18/11) ensileuse : bec baissé en marche avant seulement, voir FieldPlanChopperCorner.lua
        tractorReach = max(0, m.a) + m.tf + C.CORRIDOR_TOL,
    }
    local bad, reason, maxU, rowConflict = C.sweep(ctx, m, poses, zone, t.frame)
    -- l'outil doit être aligné sur la passe suivante à la fin
    local last = poses[#poses]
    local ex, ez = last.tx - t.endTool.x, last.tz - t.endTool.z
    local endErr = sqrt(ex * ex + ez * ez)
    local angErr = abs(K.wrap(last.th - P.h1))
    local endOk = endErr <= max(M.END_POS_TOL, M.END_POS_REL * m.width) and angErr <= M.END_ANG_TOL
    local fwd, rev, cusps = S.measure(t.segs, r)
    local time = fwd / M.V_FWD + rev / P.vRev + cusps * M.CUSP_S
    local missed = 0
    if t.corner ~= nil then
        local arcTool = nil
        if t.working then
            arcTool = {}
            for i = 1, #poses, 2 do
                arcTool[#arcTool + 1] = { x = poses[i].tx, z = poses[i].tz }
            end
            arcTool[#arcTool + 1] = { x = poses[#poses].tx, z = poses[#poses].tz }
        elseif t.workFwd then
            arcTool = C.forwardToolPath(poses) -- (18/11) ensileuse : ce que le bec récolte en avançant
        end
        missed = C.missedCorner({ field = ctx.cornerBounds or ctx.field, islands = ctx.islands }, { X = t.corner, d0 = P.d0, d1 = P.d1, w = m.width, toolLen = m.toolLen,
            raise = t.coverRaise or t.startTool, lower = t.coverLower or t.endTool, arcTool = arcTool })
    end
    local cost = time + rev * M.REV_PEN + missed * (ctx.harvest and M.MISS_PEN_HARVEST or M.MISS_PEN)
    -- points rendus
    local wps = {}
    -- un point sur deux de la simulation (pas S.STEP), plus chaque fin de morceau (rebroussements exacts)
    local keep = math.max(1, math.floor(S.STEP / C.SAMPLE_STEP + 0.5))
    local np = #pts
    for i = 1, np do
        local p = pts[i]
        if (i - 1) % keep == 0 or i == np or pts[i + 1].seg ~= p.seg then
            wps[#wps + 1] = { x = p.x, z = p.z, reverse = p.reverse, lower = false, raise = false }
        end
    end
    if not t.working then
        wps[1].raise = true
        wps[#wps].lower = true
    end
    if t.workFwd then
        C.markForwardLower(wps) -- (18/11) ensileuse : bec baissé dès la marche avant, voir FieldPlanChopperCorner.lua
    end
    local toolPath = {}
    for i = 1, #poses, 2 do
        toolPath[#toolPath + 1] = { x = poses[i].tx, z = poses[i].tz }
    end
    local valid = bad == 0 and kreason == nil and endOk
    local why = kreason or reason
    if why == nil and not endOk then
        why = string.format("outil pas aligne a l'entree (%.2f m, %.1f deg)", endErr, math.deg(angErr))
    end
    if t.note ~= nil then
        why = why ~= nil and (t.note .. " ; " .. why) or t.note
    end
    return {
        kind = t.kind, waypoints = wps, cost = cost, valid = valid, invalid = not valid, reason = why,
        time = time, length = fwd + rev, reverseLength = rev, cusps = cusps, missed = missed,
        violations = bad + (kreason ~= nil and 1000 or 0) + (endOk and 0 or 500),
        maxU = maxU, startTool = t.startTool, endTool = t.endTool, working = t.working == true,
        toolPath = toolPath, segs = t.segs, start = { x = t.start.x, z = t.start.z, h = P.h0 },
        styleOk = t.styleOk ~= false, rowConflict = rowConflict, groundOnly = kreason == nil and endOk,
        workFwd = t.workFwd == true,
    }
end

-- (30/11 soir) calcul étalé sans coroutine : un essai de tracé = une unité gardée (FPPlan.memoCall), rendue en copie
local function evaluate(P, t)
    if FPPlan == nil or FPPlan.rp == nil then
        return evaluate0(P, t)
    end
    local ok, res = FPPlan.memoCall(string.format("ev|%s|%.2f|%.2f|%d", tostring(t.kind), t.start.x, t.start.z, #t.segs), false, evaluate0, P, t)
    if not ok then
        error(res, 0)
    end
    return res
end

-- ------------------------------------------------------------------------------------------------------------
-- Demi-tours
-- ------------------------------------------------------------------------------------------------------------
-- place devant le départ : plus courte distance libre le long du rang, sur toute la largeur de la manœuvre
local function room0(P, Sx, ev)
    local ctx, m = P.ctx, P.m
    local l0 = left(P.d0)
    local hw = m.width / 2
    local v1, v2 = min(0, ev) - hw, max(0, ev) + hw
    local best = math.huge
    local n = max(1, math.ceil((v2 - v1) / 1.0))
    for k = 0, n do
        local v = v1 + (v2 - v1) * k / n
        local o = add(Sx, l0, v)
        if C.passable(ctx, o.x, o.z) then
            local d = C.ray(ctx, o.x, o.z, P.d0.x, P.d0.z)
            if d < best then
                best = d
            end
        end
    end
    if best == math.huge then
        best = 0
    end
    return best
end

-- (calcul étalé sans coroutine) mesure gardée comme une unité (FPPlan.memoCall)
local function room(P, Sx, ev)
    if FPPlan == nil or FPPlan.rp == nil then
        return room0(P, Sx, ev)
    end
    local ok, res = FPPlan.memoCall(string.format("room|%.2f|%.2f|%.2f", Sx.x, Sx.z, ev), false, room0, P, Sx, ev)
    if not ok then
        error(res, 0)
    end
    return res
end

-- alignK (outil traîné, second essai) : fraction de l'avance d'alignement, équerres seulement
-- slide (dernier essai) : la manœuvre est cherchée plus loin en arrière le long de la passe finie, par pas de
-- M.SLIDE_STEP jusqu'au-delà du début de la passe suivante ; le premier candidat valide est gardé
local function uturns(P, list, alignK, slide)
    local ctx, m = P.ctx, P.m
    local align = m.align * (alignK or 1)
    local Sx = toTractor(m, ctx.from, P.d0)
    local Ex = toTractor(m, ctx.to, P.d1)
    local rel = { x = Ex.x - Sx.x, z = Ex.z - Sx.z }
    local eu, ev = dot(rel, P.d0), dot(rel, left(P.d0))
    local D = abs(ev)
    local frame = { sx = Sx.x, sz = Sx.z, ux = P.d0.x, uz = P.d0.z }
    local cores = S.uturnCores(D, { r = P.r, align = align, trailed = m.trailed, canReverse = P.canReverse })
    if alignK ~= nil then
        local eq = {}
        for _, core in ipairs(cores) do
            if string.sub(core.name, 1, 7) == "equerre" then
                eq[#eq + 1] = core
            end
        end
        cores = eq
    end
    local free = nil
    local bestValid = math.huge
    -- nil si le tracé coûte déjà plus que le meilleur candidat valide (contrôle évité : le temps de calcul)
    local function buildWith(core, a, kind, margin)
        if P.entryAlign and a - eu < P.entry - 1e-6 then
            return nil -- (01/12) vigne : pas de ligne droite assez longue dans l'axe avant le rang
        end
        local segs = S.wrapU(core.segs, a, eu, P.entry, align, margin)
        local fwd, rev, cusps = S.measure(segs, P.r)
        if fwd / M.V_FWD + rev / P.vRev + cusps * M.CUSP_S + rev * M.REV_PEN >= bestValid then
            return nil
        end
        if ev < 0 then
            segs = S.mirror(segs)
        end
        local c = evaluate(P, { kind = kind, start = Sx, segs = segs, startTool = { x = ctx.from.x, z = ctx.from.z },
            endTool = { x = ctx.to.x, z = ctx.to.z }, frame = frame })
        c.shiftA = a
        return c
    end
    -- outil traîné : recul final avec marge (outil un peu avant le point de baisse) ; sans marge seulement si la
    -- place manque (l'outil finit alors pile au point de baisse, jamais après)
    local function build(core, a, kind)
        local c = buildWith(core, a, kind, P.endMargin)
        if (c == nil or not c.valid) and P.endMargin > 0 then
            local c0 = buildWith(core, a, kind, 0)
            if c0 ~= nil and c0.valid then
                c = c0
            end
        end
        return c
    end
    -- (18/11) outil traîné : entrée en avant au lieu du recul final court d'une ampoule-recul. Ampoule à a, puis
    -- tout droit dans la passe suivante : l'outil se baisse en y entrant et s'aligne en roulant, la passe commence
    -- là où il est aligné (adv m plus loin, le début est balayé outil baissé). a < 0 : le recul d'abord le long de
    -- la passe finie reste, seulement quand l'ampoule ne tient pas sans lui. nil si l'avant ne tient pas (bordure,
    -- culture : même contrôle que les autres candidats)
    local function forwardEntry(core, a)
        local b = a - eu
        local lend = max(align, b)
        local adv = lend - b
        local segs = {}
        if abs(a) > 1e-6 then
            S.append(segs, { S.line(a) })
        end
        S.append(segs, core.segs)
        S.append(segs, { S.line(lend) })
        if ev < 0 then
            segs = S.mirror(segs)
        end
        local c = evaluate(P, { kind = core.name .. "-avant", start = Sx, segs = segs,
            startTool = { x = ctx.from.x, z = ctx.from.z },
            endTool = { x = ctx.to.x + adv * P.d1.x, z = ctx.to.z + adv * P.d1.z },
            zoneTo = { x = ctx.to.x, z = ctx.to.z }, frame = frame })
        c.lowerEarly = true
        c.entryAdvance = adv
        return c
    end
    -- recul final « court » : au plus M.FWD_ENTRY_MAX, ou la distance d'alignement de l'attelage (+ marge) si elle
    -- est plus longue : un recul de cette taille ne sert qu'à aligner l'outil, ce qu'il fait aussi en roulant
    local function forwardFor(core, c)
        if not m.trailed or c == nil or not c.valid or c.shiftA == nil then
            return nil
        end
        local finalRev = (c.reverseLength or 0) - max(0, -c.shiftA)
        local lim = max(M.FWD_ENTRY_MAX, m.align + P.endMargin)
        if M.FWD_ENTRY_MAX < 0 or finalRev < 0.05 or finalRev > lim then
            return nil
        end
        local fe = nil
        if c.shiftA < -1e-6 then
            fe = forwardEntry(core, 0) -- sans aucun recul si l'ampoule tient
        end
        if fe == nil or not fe.valid then
            fe = forwardEntry(core, c.shiftA)
        end
        if fe.valid then
            M.log("bout de rang : %s (recul final %.1f m) remplacé par %s, outil baissé en entrant, passe avancée de %.1f m",
                tostring(c.kind), finalRev, fe.kind, fe.entryAdvance)
            return fe
        end
        return nil
    end
    -- cœurs du moins cher au plus cher (borne basse : le cœur seul) ; un cœur dont la borne dépasse déjà le
    -- meilleur candidat valide n'est pas essayé (ses variantes reculées coûtent au moins autant)
    for i, core in ipairs(cores) do
        local fwd, rev, cusps = S.measure(core.segs, P.r)
        core.lb = fwd / M.V_FWD + rev / P.vRev + cusps * M.CUSP_S + rev * M.REV_PEN
        core.i = i
    end
    table.sort(cores, function(x, y)
        if abs(x.lb - y.lb) > 1e-9 then
            return x.lb < y.lb
        end
        return x.i < y.i
    end)
    local function note(c)
        if c ~= nil and c.valid and c.cost < bestValid then
            bestValid = c.cost
        end
    end
    if slide then
        local a0 = max(0, eu + P.entry)
        local aMin = min(eu, 0) - 2 * P.r
        local a = a0 - M.SLIDE_STEP
        while a >= aMin do
            for _, core in ipairs(cores) do
                local c = build(core, a, core.name .. "-recul")
                if c ~= nil and c.valid then
                    list[#list + 1] = c
                    local fe = forwardFor(core, c)
                    if fe ~= nil then
                        list[#list + 1] = fe
                    end
                    return
                end
            end
            a = a - M.SLIDE_STEP
        end
        return
    end
    for _, core in ipairs(cores) do
        if core.lb >= bestValid then
            continue
        end
        local a0 = max(0, eu + P.entry)
        local cand = build(core, a0, core.name)
        if ctx.sideEntry ~= nil and cand ~= nil and not cand.valid then
            -- (03/12) prétailleuse entrée essieu au premier pied : le virage commence plus loin après la passe finie
            -- (tracteur sorti du rang), pas à pas tant qu'il est refusé
            for k = 1, M.SIDE_LEAD_TRIES do
                local c2 = build(core, a0 + k * M.SIDE_LEAD_STEP, core.name)
                if c2 == nil then
                    break
                end
                if c2.valid then
                    cand = c2
                    break
                end
            end
        end
        if cand == nil then
            continue
        end
        local first0 = cand
        list[#list + 1] = cand
        if not cand.valid and P.canReverse and cand.groundOnly then
            -- fourrière trop étroite : la même manœuvre reculée d'autant qu'il manque de place
            free = free or room(P, Sx, ev)
            local first = cand
            local function shift(capped)
                local c = first
                local a = a0
                for _ = 1, M.SHIFT_TRIES do
                    local deficit = c.maxU - free + M.SHIFT_MARGIN
                    if deficit <= 0.05 then
                        -- l'obstacle n'est pas droit devant (îlot en biais, bord oblique) : on recule par pas fixes
                        deficit = M.SHIFT_STEP
                    end
                    local before = a
                    a = a - deficit
                    if capped then
                        a = max(a, eu)
                    end
                    if a >= before - 0.01 then
                        break
                    end
                    local cs = build(core, a, core.name .. "-recul")
                    if not m.trailed and a - eu < 0 and a - eu > -M.SNAP_END then
                        -- presque au début du rang : on évite un tout petit recul final si la place le permet
                        local snap = build(core, eu, core.name .. "-recul")
                        if snap ~= nil and snap.valid then
                            cs = snap
                        end
                    end
                    if cs == nil then
                        -- déjà plus cher que le meilleur : reculer davantage coûterait encore plus
                        break
                    end
                    c = cs
                    if c.valid or not c.groundOnly then
                        break
                    end
                end
                return c
            end
            -- récolte, coupe devant : d'abord sans finir dans la culture (la coupe arrive pile au début du rang) ;
            -- sinon la coupe entre baissée dans le rang en finissant le virage, puis recule au début du rang
            local harvestFront = ctx.free ~= nil and m.a < 0
            cand = shift(harvestFront)
            if harvestFront and not cand.valid then
                local c2 = shift(false)
                if c2.valid or c2.violations < cand.violations then
                    cand = c2
                    cand.lowerEarly = true
                end
            end
            if cand.kind ~= core.name then
                list[#list + 1] = cand
            end
            local fe = forwardFor(core, cand)
            if fe ~= nil then
                list[#list + 1] = fe
                note(fe)
            end
        end
        note(list[#list])
        note(first0)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Coins de fourrière
-- ------------------------------------------------------------------------------------------------------------
-- avance possible de l'attelage droit le long de sign x dir, outil centré en p, avant que l'outil (avec son débord
-- toléré) ou le tracteur touche le bord : sign = 1 en avant (fin de passe), -1 en arrière (début de passe)
local function reach(P, p, dir, sign)
    local ctx, m = P.ctx, P.m
    local l = left(dir)
    local best = math.huge
    local d = { x = sign * dir.x, z = sign * dir.z }
    local bounds = { field = ctx.cornerBounds or ctx.field, islands = ctx.islands }
    local ground = { field = ctx.field, islands = ctx.islands, outside = ctx.outside, outsideBand = ctx.outsideBand }
    local tractor = toTractor(m, p, dir)
    local tractorEnd = sign > 0 and m.tf or m.trr
    -- l'outil va au ras du bord de sa fourrière, le tracteur peut déborder sur les fourrières extérieures
    local probes = {
        { add(p, d, max(0.1, m.toolLen / 2 - C.EDGE_TOL)), max(0.1, m.width / 2 - C.EDGE_TOL), bounds },
        { add(tractor, d, tractorEnd), m.tw / 2, ground },
    }
    for _, pr in ipairs(probes) do
        for _, s in ipairs({ -1, 0, 1 }) do
            local q = add(pr[1], l, s * pr[2])
            -- déjà hors du sol permis (passe qui finit au bord) : aucune avance (le rayon ne verrait aucun bord)
            local dist = C.passable(pr[3], q.x, q.z) and C.ray(pr[3], q.x, q.z, d.x, d.z) or 0
            if dist < best then
                best = dist
            end
        end
    end
    return max(0, best - 0.05)
end

local function corners(P, list)
    local ctx, m = P.ctx, P.m
    local X = S.lineCross(ctx.from, P.d0, ctx.to, P.d1)
    if X == nil then
        return false
    end
    local style = ctx.cornerStyle or "auto"
    -- coin des lignes du tracteur (différent de celui de l'outil si l'outil est décalé)
    local Xt = S.lineCross(toTractor(m, ctx.from, P.d0), P.d0, toTractor(m, ctx.to, P.d1), P.d1) or X
    -- famille « à angle droit » : l'outil va au coin vif puis repart au ras du bord précédent
    local c1 = add(ctx.from, P.d0, reach(P, ctx.from, P.d0, 1))
    local c2 = add(ctx.to, P.d1, -reach(P, ctx.to, P.d1, -1))
    local P1, P2 = toTractor(m, c1, P.d0), toTractor(m, c2, P.d1)
    local square = {}
    local segs = S.cornerSquare(P1, P.d0, P2, P.d1, Xt, P.r, P.entry, m.align, 0)
    square[#square + 1] = { kind = "coin-carre", start = P1, segs = segs, startTool = c1, endTool = c2, corner = X }
    local lsegs, lstart, lstop = S.cornerLoop(P1, P.d0, P2, P.d1, P.r, P.entry)
    if lsegs ~= nil then
        square[#square + 1] = { kind = "boucle-270", start = lstart, segs = lsegs, startTool = toTool(m, lstart, P.d0),
            endTool = toTool(m, lstop, P.d1), corner = X }
    else
        M.log("coin : boucle 270 ecartee (%s)", tostring(lstop))
    end
    -- famille « arrondie » : l'outil reste au travail sur un arc au rayon
    local round = {}
    local A1, A2 = toTractor(m, ctx.from, P.d0), toTractor(m, ctx.to, P.d1)
    local asegs, start, stop2, T1, T2 = S.cornerArc(A1, P.d0, A2, P.d1, Xt, P.r)
    -- surface : avant l'arc et après lui, les passes sont couvertes ; on ne mesure qu'autour de l'arc
    round[#round + 1] = { kind = "coin-arrondi", start = start, segs = asegs, startTool = toTool(m, start, P.d0),
        endTool = toTool(m, stop2, P.d1), corner = X, working = true,
        coverRaise = add(toTool(m, T1, P.d0), P.d0, -m.toolLen / 2 - 1),
        coverLower = add(toTool(m, T2, P.d1), P.d1, m.toolLen / 2 + 1) }

    local main, other
    if style == "droit" then
        main, other = square, round
    elseif style == "arrondi" then
        main, other = round, square
    else
        main, other = square, round
        for _, t in ipairs(round) do
            main[#main + 1] = t
        end
        other = {}
        if m.trailed then
            -- outil traîné : le coin carré (recul de l'attelage) seulement si ni l'arrondi ni la boucle ne passent
            for _, t in ipairs(main) do
                if t.kind == "coin-carre" then
                    t.styleOk = false
                    t.note = "outil traîné : recul en dernier recours"
                end
            end
        end
    end
    local anyValid = false
    if ctx.frontCorner and FPChopperCorner ~= nil then
        -- (18/11) ensileuse : coin récolté à l'aller, trois temps, reprise une largeur plus loin (FieldPlanChopperCorner.lua)
        for _, cand in ipairs(FPChopperCorner.candidates(P, X, c1, evaluate, toTractor)) do
            cand.styleOk = style ~= "arrondi"
            list[#list + 1] = cand
            anyValid = anyValid or (cand.valid and cand.styleOk)
        end
    end
    for _, t in ipairs(main) do
        local cand = evaluate(P, t)
        list[#list + 1] = cand
        anyValid = anyValid or cand.valid
    end
    if not anyValid and m.trailed and main == square then
        -- outil traîné, coin carré sans place pour l'avance d'alignement complète : alignements plus courts (le
        -- contrôle de l'angle d'attelage dit s'ils suffisent)
        for _, k in ipairs(M.SHORT_ALIGN) do
            local ssegs = S.cornerSquare(P1, P.d0, P2, P.d1, Xt, P.r, P.entry, k * m.align, 0)
            local cand = evaluate(P, { kind = "coin-carre", start = P1, segs = ssegs, startTool = c1, endTool = c2, corner = X })
            list[#list + 1] = cand
            if cand.valid then
                anyValid = true
                break
            end
        end
    end
    if not anyValid and style == "auto" and FPAutoCorner ~= nil then
        -- (18/11) auto sans manœuvre valide : coin récolté en avançant (coupe devant), puis arrondi au plus serré
        -- qui passe, outil au travail (FieldPlanAutoCorner.lua)
        anyValid = FPAutoCorner.fallback(P, list, X, c1, Xt, evaluate, toTractor, toTool)
    end
    if not anyValid then
        -- le style demandé ne passe pas : on propose l'autre famille, signalée
        for _, t in ipairs(other) do
            t.note = "style " .. style .. " impossible"
            t.styleOk = false
            local cand = evaluate(P, t)
            list[#list + 1] = cand
        end
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
function M.candidates(ctx)
    local P = prepare(ctx)
    local list = {}
    if not (P.corner and corners(P, list)) then
        uturns(P, list)
        local function anyValid()
            for _, c in ipairs(list) do
                if c.valid then
                    return true
                end
            end
            return false
        end
        if P.m.trailed and P.canReverse then
            -- outil traîné sans place pour l'avance d'alignement complète : équerres aux alignements plus courts (le
            -- contrôle de l'angle d'attelage dit s'ils suffisent)
            for _, k in ipairs(M.SHORT_ALIGN) do
                if anyValid() then
                    break
                end
                uturns(P, list, k)
            end
        end
        if P.canReverse and not anyValid() then
            uturns(P, list, nil, true)
        end
    end
    for i, c in ipairs(list) do
        c.order = i
    end
    table.sort(list, function(x, y)
        if x.valid ~= y.valid then
            return x.valid
        end
        if x.valid then
            if x.styleOk ~= y.styleOk then
                return x.styleOk
            end
            if abs(x.cost - y.cost) > 1e-9 then
                return x.cost < y.cost
            end
        else
            if x.violations ~= y.violations then
                return x.violations < y.violations
            end
            if abs(x.cost - y.cost) > 1e-9 then
                return x.cost < y.cost
            end
        end
        return x.order < y.order
    end)
    return list
end

function M.best(ctx)
    if ctx == nil or ctx.from == nil or ctx.to == nil or ctx.field == nil or (ctx.turnRadius or 0) <= 0 then
        return nil, "contexte incomplet"
    end
    local list = M.candidates(ctx)
    local c = list[1]
    if c == nil then
        M.log("manoeuvre : aucun candidat (%.1f, %.1f)", ctx.from.x, ctx.from.z)
        return nil, "aucune manoeuvre"
    end
    if c.valid then
        if c.rowConflict ~= nil then
            M.log("manoeuvre (%.1f, %.1f) : passe a raccourcir, l'attelage y est deja %s", ctx.from.x, ctx.from.z,
                c.rowConflict)
        end
        if not c.styleOk then
            M.log("manoeuvre : style de coin %s impossible, %s retenu (%.1f, %.1f)", tostring(ctx.cornerStyle),
                c.kind, ctx.from.x, ctx.from.z)
        end
        return c, nil
    end
    local why = "aucune manoeuvre valide, " .. c.kind .. " au plus pres : " .. tostring(c.reason)
    local cut = M.stayInside(ctx, c)
    if cut ~= nil then
        why = why .. string.format(" ; trajet arrete au bord apres %d point(s)", cut)
    end
    M.log("ATTENTION manoeuvre (%.1f, %.1f) : %s", ctx.from.x, ctx.from.z, why)
    return c, why
end

-- (01/12) vigne : manœuvre qui finit par une ligne droite d'au moins entryMins[i] m dans l'axe du rang suivant
-- (le plus long qui passe) ; aucune ne passe : manœuvre habituelle
function M.bestAligned(ctx, entryMins)
    if entryMins ~= nil then
        for _, e in ipairs(entryMins) do
            ctx.entryMin = e
            local c, why = M.best(ctx)
            if c ~= nil and c.valid then
                c.entryMin = e
                return c, why
            end
        end
        ctx.entryMin = nil
    end
    return M.best(ctx)
end

-- repli invalide : ses points ne doivent jamais emmener l'attelage hors du sol permis (champ, bordure permise,
-- hors îlots). Le trajet est coupé à la dernière pose permise ; la conduite s'arrête au bout (pas de baisse).
-- Une sortie imposée dès le départ (passe qui finit au bord) est tolérée jusqu'au retour sur le sol permis.
-- Renvoie le nombre de points gardés si le trajet a été coupé.
function M.stayInside(ctx, c)
    local m = K.model(ctx)
    local pts = S.integrate(c.start.x, c.start.z, c.start.h, c.segs, ctx.turnRadius, C.SAMPLE_STEP)
    local poses = K.simulate(m, pts)
    local ground = { field = ctx.field, islands = ctx.islands, outside = ctx.outside, outsideBand = ctx.outsideBand }
    local function ok(p)
        for _, q in ipairs(K.tractorRect(m, p)) do
            if not C.passable(ground, q.x, q.z) then
                return false
            end
        end
        for _, q in ipairs(K.toolRect(m, p, C.EDGE_TOL)) do
            if not C.passable(ground, q.x, q.z) then
                return false
            end
        end
        return true
    end
    local seenOk, lastOk = false, nil
    for i = 1, #poses do
        if ok(poses[i]) then
            seenOk, lastOk = true, i
        elseif seenOk then
            break
        end
    end
    if lastOk == nil or lastOk == #poses then
        return nil
    end
    -- points rendus jusqu'à la pose lastOk (mêmes indices que pts)
    local stopAt = pts[lastOk]
    local wps = {}
    local keep = math.max(1, math.floor(S.STEP / C.SAMPLE_STEP + 0.5))
    for i = 1, lastOk do
        local p = pts[i]
        if (i - 1) % keep == 0 or i == lastOk or pts[i + 1].seg ~= p.seg then
            wps[#wps + 1] = { x = p.x, z = p.z, reverse = p.reverse, lower = false, raise = false }
        end
    end
    wps[1].raise = not c.working
    c.waypoints = wps
    c.truncated = true
    c.cut = lastOk
    local tp = {}
    for i = 1, lastOk, 2 do
        tp[#tp + 1] = { x = poses[i].tx, z = poses[i].tz }
    end
    c.toolPath = tp
    c.stop = { x = stopAt.x, z = stopAt.z }
    c.reason = tostring(c.reason) .. " ; arret au bord"
    return #wps
end

-- enveloppe d'un candidat pour le dessin : une pose tous les every m { tractor, tool, hitch, tx, tz }
-- shrink : retrait de l'outil (C.EDGE_TOL pour retrouver le rectangle contrôlé)
function M.envelope(ctx, cand, every, shrink)
    local m = K.model(ctx)
    local pts = S.integrate(cand.start.x, cand.start.z, cand.start.h, cand.segs, ctx.turnRadius, C.SAMPLE_STEP)
    local poses = K.simulate(m, pts)
    local out = {}
    local k = max(1, math.floor((every or 2) / C.SAMPLE_STEP + 0.5))
    -- repli coupé au bord : l'enveloppe s'arrête où s'arrêtent ses points
    local n = cand.cut ~= nil and min(cand.cut, #poses) or #poses
    for i = 1, n do
        if (i - 1) % k == 0 or i == n then
            local p = poses[i]
            out[#out + 1] = { tractor = K.tractorRect(m, p), tool = K.toolRect(m, p, shrink or 0), reverse = p.reverse,
                hitch = p.hx ~= nil and { x = p.hx, z = p.hz } or nil, tx = p.tx, tz = p.tz }
        end
    end
    return out
end

return M
