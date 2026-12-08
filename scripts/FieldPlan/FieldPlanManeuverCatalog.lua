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
M.VINE_DEPTH_PEN = 2.0   -- s par mètre de sortie au-delà du bout du rang (vigne, outil porté derrière : demi-tour en 3 temps)
M.MISS_PEN = 0.8         -- s ajoutées par m² manqué dans un coin
M.MISS_PEN_HARVEST = 10  -- (21/11, 1.1.9.5) récolte (ctx.harvest) : culture laissée debout dans un coin bien plus chère ; le coin carré
                         -- avec recul passe avant l'arrondi, l'arrondi seulement quand le carré ne passe pas (Lexion champ 56)
M.ENTRY_MIN = 1.0        -- m de ligne droite avant la baisse, outil porté
M.SHIFT_MARGIN = 0.3     -- m de marge quand on recule une manœuvre faute de place
M.SHIFT_TRIES = 4        -- essais de recul d'une manœuvre faute de place
M.VINE_BACK_STEP = 0.5   -- m, pas du recul droit avant le demi-tour en vigne (outil traîné)
M.SLIDE_STEP = 4.0       -- m, pas du dernier essai (manœuvre cherchée plus en arrière le long de la passe finie)
M.SHIFT_STEP = 2.0       -- m, pas de recul quand la place mesurée droit devant ne dit rien
M.REV_END_MARGIN = 0.4    -- m : un recul final d'outil traîné (demi-tour) finit l'outil autant AVANT le point de
                          -- baisse ; coin carré : pas de marge, l'outil y est au ras du bord (point de baisse exact)
M.SHORT_ALIGN_VINE = { 0.85, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2 } -- (04/12) vigne, outil traîné : demi-tour en 3 temps au bout des rangs, fourrière étroite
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
    -- vigne, outil porté derrière qui peut reculer : rester près des bouts de rang (demi-tour en 3 temps plutôt qu'une ampoule)
    P.compact = P.entryAlign and P.canReverse and not P.m.trailed and (P.m.a or 0) > 0 and ctx.sideToolX == nil or nil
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
    if P.compact and maxU ~= nil and maxU > 0 then
        cost = cost + maxU * M.VINE_DEPTH_PEN
    end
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
-- [FP-DEBUT arracheuse-demi-tours] arracheuse : départs du demi-tour essayés pour l'entrée en avant (pas, nombre)
M.ROOT_STEP = 1.5
M.ROOT_TRIES = 20
-- [FP-FIN arracheuse-demi-tours]
-- [FP-DEBUT arracheuse-demi-tour-loin] demi-tour décalé plus loin dans la fourrière (pas en m, nombre d'essais)
M.ROOT_FAR_STEP = 1.5
M.ROOT_FAR_TRIES = 8
-- [FP-FIN arracheuse-demi-tour-loin]
local function uturns(P, list, alignK, slide)
    local ctx, m = P.ctx, P.m
    local align = m.align * (alignK or 1)
    local Sx = toTractor(m, ctx.from, P.d0)
    local Ex = toTractor(m, ctx.to, P.d1)
    local rel = { x = Ex.x - Sx.x, z = Ex.z - Sx.z }
    local eu, ev = dot(rel, P.d0), dot(rel, left(P.d0))
    local D = abs(ev)
    local frame = { sx = Sx.x, sz = Sx.z, ux = P.d0.x, uz = P.d0.z }
    local cores = S.uturnCores(D, { r = P.r, align = align, trailed = m.trailed, canReverse = P.canReverse,
        vineRadii = ctx.vineRows ~= nil and m.trailed and S.VINE_EQ_RADII or nil })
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
        -- [FP-DEBUT arracheuse-demi-tours] arracheuse (arracheur devant) : entrée en avant, arracheur baissé en entrant
        -- et alignement en roulant (avance braquée, recul, avance), essayée aussi quand aucun candidat ne passe ; le
        -- départ glisse de la fin du rang jusque dans le rang fini (recul d'abord)
        local root = ctx.rootTurn == true and not m.trailed and m.a < 0
        if not (m.trailed or root) or c == nil or (not c.valid and not root) or c.shiftA == nil then
            return nil
        end
        if root then
            -- [FP-DEBUT arracheuse-demi-tour-main] au bout de la ligne en jeu : pas d'entrée en avant (l'arracheur n'arrive
            -- aligné qu'après 6 à 22 m de rang : début du rang laissé)
            if ctx.liveTurn == true then
                return nil
            end
            -- [FP-FIN arracheuse-demi-tour-main]
            if c.valid and (c.reverseLength or 0) < 0.05 then
                return nil
            end
            local a0 = max(0, c.shiftA)
            for k = 0, M.ROOT_TRIES do
                local fe = forwardEntry(core, a0 - k * M.ROOT_STEP)
                if fe ~= nil and fe.valid then
                    M.log("bout de rang (arracheuse) : %s, départ à %.1f m, arracheur baissé en entrant, passe avancée de %.1f m",
                        tostring(fe.kind), a0 - k * M.ROOT_STEP, fe.entryAdvance or 0)
                    return fe
                end
            end
            M.log("bout de rang (arracheuse) : %s, aucune entrée en avant (%d départs essayés)", tostring(core.name), M.ROOT_TRIES + 1)
            return nil
        end
        -- [FP-FIN arracheuse-demi-tours]
        -- (04/12 soir, vigne 249, Hardi Mercury : passe avancée de 8 m, arrêt avant le bout du rang, entrée de travers)
        -- vigne : passe faite jusqu'au bout et recul final gardé (hors des rangs), jamais d'outil aligné en entrant
        if ctx.vineRows ~= nil then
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
    -- (05/12, vigne 249, demi-tour fait à la main rang 4 → 5 : recul droit de 2,5 m dans le couloir fini, puis demi-tour
    -- avant braqué à fond, puis tout droit dans le couloir suivant ; refusé au plan : 11 m droits d'alignement exigés,
    -- donc un recul final dans le couloir) vigne, outil traîné : recul droit d'abord (0 à 2 rayons, par pas), demi-tour,
    -- puis tout droit jusqu'au début de la passe, sans recul final ; l'outil doit y arriver aligné (contrôle de fin)
    if ctx.vineRows ~= nil and m.trailed and P.canReverse and alignK == nil then
        for _, core in ipairs(cores) do
            if core.name == "demi-tour" or core.name == "ampoule" then
                -- (05/12, vigne 249 : recul de 0,4 m choisi, nez du tracteur contre le muret ; à la main : recul jusqu'aux
                -- roues arrière du tracteur au bout du rang) recul essayé d'abord : essieu arrière du tracteur au bout du rang
                -- (outil au piquet de tête), puis les autres du plus court au plus long
                local aRear = -M.VINE_BACK_STEP * math.floor(math.sqrt((Sx.x - ctx.from.x) ^ 2 + (Sx.z - ctx.from.z) ^ 2) / M.VINE_BACK_STEP + 0.5)
                local tries = { aRear }
                local b = 0
                while b >= -2 * P.r - 1e-6 do
                    if math.abs(b - aRear) > 1e-6 then
                        tries[#tries + 1] = b
                    end
                    b = b - M.VINE_BACK_STEP
                end
                for _, a in ipairs(tries) do
                    local lend = a - eu
                    if lend >= 0 then
                        local segs = {}
                        if a < -1e-6 then
                            S.append(segs, { S.line(a) })
                        end
                        S.append(segs, core.segs)
                        S.append(segs, { S.line(lend) })
                        if ev < 0 then
                            segs = S.mirror(segs)
                        end
                        local c = evaluate(P, { kind = core.name .. (a < -1e-6 and "-recul-droit" or ""), start = Sx, segs = segs,
                            startTool = { x = ctx.from.x, z = ctx.from.z }, endTool = { x = ctx.to.x, z = ctx.to.z }, frame = frame })
                        c.shiftA = a
                        if c.valid then
                            list[#list + 1] = c
                            note(c)
                            break
                        end
                    end
                end
            end
        end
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
        -- [FP-DEBUT arracheuse-demi-tour-loin] arracheuse (arracheur devant) : bout de rang en biais, culture des rangs
        -- suivants plus longue que le rang fini : même demi-tour plus loin dans la fourrière déjà récoltée (pas de
        -- M.ROOT_FAR_STEP, M.ROOT_FAR_TRIES au plus), puis tout droit jusqu'au début du rang ; demi-tour calculé au bout
        -- de la ligne seulement (ctx.liveTurn, FieldWorkTaskObstacle), jamais au calcul du plan
        if ctx.rootTurn == true and ctx.liveTurn == true and not m.trailed and m.a < 0 and cand ~= nil and not cand.valid then
            for k = 1, M.ROOT_FAR_TRIES do
                local c2 = build(core, a0 + k * M.ROOT_FAR_STEP, core.name .. "-loin")
                if c2 == nil then
                    break
                end
                if c2.valid then
                    M.log("bout de rang (arracheuse) : %s %.1f m plus loin dans la fourrière, puis tout droit dans le rang",
                        tostring(core.name), k * M.ROOT_FAR_STEP)
                    cand = c2
                    break
                end
            end
        end
        -- [FP-FIN arracheuse-demi-tour-loin]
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
-- ------------------------------------------------------------------------------------------------------------
-- (04/12) Vigne, outil traîné, fourrière trop courte pour les cœurs : demi-tour « en étoile ». Recherche A* hybride
-- sur l'état (tracteur u, v, cap, angle d'attelage) par mouvements courts (STAR.MOVE m, 5 braquages en avant,
-- reculs droits outil aligné comme la conduite les fait) ; dans le couloir fini, recul seulement avant la première
-- marche avant. Le tracé trouvé est rendu en morceaux (arcs et
-- droites) et passe le même contrôle que les autres candidats (evaluate0).
-- ------------------------------------------------------------------------------------------------------------
M.STAR = {
    -- (04/12 soir, vigne 249 : demi-tour en étoile mal suivi, braquage à fond tenu en retard, attelage à 14° au
    -- recul, entrée de couloir de travers sur un piquet) braquage à 80 % au plus (marge pour corriger) ; ligne droite
    -- d'au moins ENTRY_MIN m avant le début du couloir (l'outil finit de s'aligner avant le premier piquet)
    STEP = 0.5, MOVE = 1.0, CHECK_EVERY = 1, STEERS = { -0.8, -0.4, 0, 0.4, 0.8 }, SAMPLE = 0.5, ENTRY_MIN = 4.0, -- STEP = pas du contrôle (FPManeuverCheck.SAMPLE_STEP)
    -- (04/12 soir, vigne 249, Hardi Mercury : étoiles toutes refusées « outil pas aligné à l'entrée (0,51 m) ») but
    -- atteint seulement si l'outil sera aussi dans l'axe du couloir au début de la passe (écart de côté de l'outil
    -- divisé par e à chaque longueur d'attelage en roulant tout droit) : demi-tour plus large, la place est prise
    TOOL_V = 0.2,
    GOAL_V = 0.25, GOAL_H = math.rad(3), ENTRY_TOL = math.rad(3), ANGLE_MARGIN = math.rad(3),
    CELL = 0.25, CELL_A = math.rad(6), REV_K = 1.5, CUSP_M = 4.0, W = 5.0, MAX_NODES = 20000, PLAN_NODES = 60000, MARGIN = 0.1,
    FREE_CELL = 0.2, LANE_MARGIN = 0.15, GOAL_TRIES = 20, TICK_NODES = 100, FRAME_MIN = 8,
}

local function starHeap(h, n)
    h[#h + 1] = n
    local i = #h
    while i > 1 do
        local p = math.floor(i / 2)
        if h[p].f <= h[i].f then break end
        h[p], h[i] = h[i], h[p]
        i = p
    end
end

local function starPop(h)
    local top, last = h[1], h[#h]
    h[#h] = nil
    if #h > 0 then
        h[1] = last
        local i = 1
        while true do
            local l, r, s = 2 * i, 2 * i + 1, i
            if l <= #h and h[l].f < h[s].f then s = l end
            if r <= #h and h[r].f < h[s].f then s = r end
            if s == i then break end
            h[s], h[i] = h[i], h[s]
            i = s
        end
    end
    return top
end

-- un pas ds (signé) à la courbure k ; état { u, v, hd, tu, tv, g } (essieu de l'outil tu, tv ; g = cap tracteur - cap
-- outil), repère du départ ; même modèle que FPManeuverKinematics.simulate (poursuite en avant, recul guidé droit)
local function starStep(m, st, ds, k)
    local dh = k * ds
    local mid = st.hd + dh / 2
    local len = abs(k) > 1e-9 and (2 * math.sin(dh / 2) / k) or ds
    local u, v = st.u + len * math.cos(mid), st.v + len * math.sin(mid)
    local hd = st.hd + dh
    local hu, hv = u - m.h * math.cos(hd), v - m.h * math.sin(hd)
    local tu, tv
    if ds < 0 then
        tu, tv = hu - m.L * math.cos(hd), hv - m.L * math.sin(hd)
    else
        local du, dv = hu - st.tu, hv - st.tv
        local d = math.sqrt(du * du + dv * dv)
        if d < 1e-9 then
            tu, tv = st.tu, st.tv
        else
            tu, tv = hu - m.L * du / d, hv - m.L * dv / d
        end
    end
    return { u = u, v = v, hd = hd, tu = tu, tv = tv, g = K.wrap(hd - atan2(hv - tv, hu - tu)) }
end

-- (04/12) calcul étalé : temps de l'image passé ? (STAR.FRAME_MIN états au moins par image, pour avancer)
local function starFrameOver()
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    if rp == nil or rp.clock == nil then
        return false
    end
    return (rp.clock() - rp.t0) * 1000 >= (rp.budget or 10)
end

-- sv : état gardé de la recherche (calcul étalé) : reprise là où l'image précédente s'est arrêtée
local function starTurn0(P, sv)
    local ctx, m, T = P.ctx, P.m, M.STAR
    local Sx = toTractor(m, ctx.from, P.d0)
    local Ex = toTractor(m, ctx.to, P.d1)
    local l0 = left(P.d0)
    local rel = { x = Ex.x - Sx.x, z = Ex.z - Sx.z }
    local eu, ev = dot(rel, P.d0), dot(rel, l0)
    local side = ev >= 0 and 1 or -1
    local D = abs(ev)
    -- bout des rangs : centre de l'outil en fin de passe ; couloirs à v = 0 et v = D (repère du départ, u le long de la passe)
    local uRow = dot({ x = ctx.from.x - Sx.x, z = ctx.from.z - Sx.z }, P.d0)
    local lh = (ctx.vineSpacing or 3.0) / 2 - T.LANE_MARGIN
    sv = sv or {}
    sv.cache = sv.cache or {}
    local cache = sv.cache
    local fieldIdx = ctx.obstacleAt ~= nil and C.index(ctx.field) or nil
    local function passable(u, v)
        local key = math.floor(u / T.FREE_CELL + 0.5) * 100003 + math.floor(v / T.FREE_CELL + 0.5)
        local c = cache[key]
        if c == nil then
            local x = Sx.x + u * P.d0.x + side * v * l0.x
            local z = Sx.z + u * P.d0.z + side * v * l0.z
            c = C.passable(ctx, x, z) and (ctx.obstacleAt == nil or C.obstacle(ctx, fieldIdx, x, z) == nil)
            cache[key] = c
        end
        return c
    end
    -- strict : hors des couloirs (recul braqué, ou après la première marche avant)
    local function free(u, v, strict)
        if u < uRow then
            if strict then return false end
            if abs(v) > lh and abs(v - D) > lh then return false end
        end
        return passable(u, v)
    end
    local toolW = m.bodyWidth or m.width
    local zT, tl = m.zTool or 0, m.toolLen or 1.5
    local tFront, tRear = zT + tl / 2, tl / 2 - zT
    -- points de contrôle tous les STAR.SAMPLE m au plus (les rangs de vigne sont des îlots fins)
    local function box(cu, cv, h, front, rear, w, strict)
        local c, s, hw = math.cos(h), math.sin(h), w / 2
        local nl = math.max(1, math.ceil((front + rear) / T.SAMPLE))
        local nw = math.max(1, math.ceil(w / T.SAMPLE))
        for i = 0, nl do
            local l = -rear + (front + rear) * i / nl
            for j = 0, nw do
                local k = -hw + w * j / nw
                if (i == 0 or i == nl or j == 0 or j == nw) and not free(cu + l * c - k * s, cv + l * s + k * c, strict) then
                    return false
                end
            end
        end
        return true
    end
    -- (04/12 soir, vigne 249 : étoile du plan refusée en roulant, « point 3 hors du champ ou sur un rang (812.2, 300.4) »)
    -- même test des rangs que la conduite (centres du tracteur et de l'outil, FPPlanVines.rowTest)
    local rowsT = type(ctx.vineRows) == "function" and ctx.vineRows or nil
    local function onRow(u, v)
        return rowsT(Sx.x + u * P.d0.x + side * v * l0.x, Sx.z + u * P.d0.z + side * v * l0.z)
    end
    local function poseOk(st, strict)
        local th = st.hd - st.g
        local tu, tv = st.tu, st.tv
        if rowsT ~= nil and (onRow(st.u, st.v) or onRow(tu, tv)) then
            return false
        end
        return box(st.u, st.v, st.hd, m.tf + T.MARGIN, m.trr + T.MARGIN, m.tw + 2 * T.MARGIN, strict)
            and box(tu, tv, th, tFront + T.MARGIN, tRear + T.MARGIN, toolW + 2 * T.MARGIN, strict)
    end
    local kMax = 1 / max(P.r, 1)
    local start = { u = 0, v = 0, hd = 0, g = 0, tu = -(m.h + m.L), tv = 0, cost = 0, dir = 0, fwd = false }
    local function heur(st)
        return abs(st.v - D) + abs(K.wrap(st.hd - PI)) / kMax
    end
    -- clé numérique de la case de l'état (u, v à CELL près, cap et attelage à CELL_A près, marche avant déjà faite)
    local function key(st)
        local ku = math.floor(st.u / T.CELL + 0.5) + 2048
        local kv = math.floor(st.v / T.CELL + 0.5) + 2048
        local kh = math.floor(K.wrap(st.hd) / T.CELL_A + 0.5) + 32
        local kg = math.floor(st.g / T.CELL_A + 0.5) + 32
        return (((ku * 4096 + kv) * 64 + kh) * 64 + kg) * 2 + (st.fwd and 1 or 0)
    end
    local canYield = ctx.tick ~= nil and (ctx.direct or (FPPlan ~= nil and FPPlan.yieldInPcall ~= nil and FPPlan.yieldInPcall()))
    local nSteps = math.floor(T.MOVE / T.STEP + 0.5)
    if sv.open == nil then
        sv.open, sv.closed, sv.nodes, sv.tries = {}, {}, 0, 0
        start.f = T.W * heur(start)
        starHeap(sv.open, start)
    end
    local open, closed = sv.open, sv.closed
    local nodes, tries, best = sv.nodes, sv.tries, sv.best
    local here = 0
    while #open > 0 and nodes < T.MAX_NODES and tries < T.GOAL_TRIES do
        if here >= T.FRAME_MIN and starFrameOver() then
            sv.nodes, sv.tries, sv.best = nodes, tries, best
            error(FPPlan.PAUSE, 0)
        end
        here = here + 1
        local n = starPop(open)
        local kk = key(n)
        if not closed[kk] then
            closed[kk] = true
            nodes = nodes + 1
            if canYield and nodes % T.TICK_NODES == 0 then
                ctx.tick(M.EVAL_TICK)
            end
            -- but : dans l'axe du couloir suivant, avant le début de la passe ; l'outil finit aligné en roulant tout droit
            -- jusqu'au début de la passe (écart d'attelage divisé par e à chaque longueur d'attelage)
            if abs(n.v - D) <= T.GOAL_V and abs(K.wrap(n.hd - PI)) <= T.GOAL_H and n.u - eu >= T.ENTRY_MIN
                and abs(n.g) * math.exp(-(n.u - eu) / max(m.L + m.h, 0.5)) <= T.ENTRY_TOL
                and (not m.trailed or abs(n.tv - D) * math.exp(-(n.u - eu) / max(m.L, 0.5)) <= T.TOOL_V) then
                -- morceaux : mouvements (fusionnés quand identiques) puis ligne droite jusqu'au début de la passe suivante
                tries = tries + 1
                local chain = {}
                local q = n
                while q.mv ~= nil do
                    table.insert(chain, 1, q.mv)
                    q = q.parent
                end
                local segs = {}
                for _, mv in ipairs(chain) do
                    local last = segs[#segs]
                    if mv.k == 0 then
                        if last ~= nil and last.t == "S" and last.rev == mv.rev then
                            last.len = last.len + T.MOVE
                        else
                            segs[#segs + 1] = S.line(mv.rev and -T.MOVE or T.MOVE)
                        end
                    else
                        local sd = mv.k > 0 and 1 or -1
                        local r = 1 / abs(mv.k)
                        if last ~= nil and last.t == "C" and last.rev == mv.rev and last.side == sd and abs(last.r - r) < 1e-6 then
                            last.ang = last.ang + T.MOVE / r
                        else
                            segs[#segs + 1] = S.arc(sd, T.MOVE / r, mv.rev, r)
                        end
                    end
                end
                segs[#segs + 1] = S.line(n.u - eu)
                if side < 0 then
                    segs = S.mirror(segs)
                end
                local c = evaluate0(P, { kind = "etoile", start = Sx, segs = segs, startTool = { x = ctx.from.x, z = ctx.from.z },
                    endTool = { x = ctx.to.x, z = ctx.to.z }, frame = { sx = Sx.x, sz = Sx.z, ux = P.d0.x, uz = P.d0.z } })
                if best == nil or (c.valid and not best.valid) or (c.valid == best.valid and c.violations < best.violations) then
                    best = c
                end
                if c.valid then
                    break
                end
            end
            for _, dir in ipairs({ 1, -1 }) do
                for _, sf in ipairs(T.STEERS) do
                    local k = sf * kMax
                    local rev = dir < 0
                    -- recul : droit seulement, outil aligné avant de reculer (conduite : recul guidé, FPManeuverKinematics) ;
                    -- couloir fini : recul permis seulement avant toute marche avant
                    local strict = n.fwd and rev
                    if not rev or (sf == 0 and (n.dir == -1 or abs(n.g) <= K.ALIGN_TOL - T.ANGLE_MARGIN)) then
                        local cur, ok = n, true
                        local lim = m.maxAngle - T.ANGLE_MARGIN
                        for i = 1, nSteps do
                            cur = starStep(m, cur, dir * T.STEP, k)
                            if abs(cur.g) > lim then ok = false break end
                            if cur.u < eu or ((i % T.CHECK_EVERY == 0 or i == nSteps) and not poseOk(cur, strict)) then ok = false break end
                        end
                        if ok then
                            local cost = n.cost + T.MOVE * (rev and T.REV_K or 1) + ((n.dir ~= 0 and n.dir ~= dir) and T.CUSP_M or 0)
                            local child = { u = cur.u, v = cur.v, hd = cur.hd, g = cur.g, tu = cur.tu, tv = cur.tv, cost = cost, dir = dir,
                                fwd = n.fwd or not rev, parent = n, mv = { k = k, rev = rev } }
                            if not closed[key(child)] then
                                child.f = cost + T.W * heur(child)
                                starHeap(open, child)
                            end
                        end
                    end
                end
            end
        end
    end
    if best ~= nil then
        best.note = string.format("%d etats", nodes)
    end
    return best, nodes
end

-- une recherche par bout de passe et par plan (ctx.starCache, table du calcul) ; STAR.PLAN_NODES états au plus pour
-- tout le plan (petits PC : le calcul en jeu n'est pas étalé pendant une recherche)
local function starTurn1(P)
    local ctx = P.ctx
    local sc = ctx.starCache
    local k = string.format("%.1f|%.1f|%.1f|%.1f", ctx.from.x, ctx.from.z, ctx.to.x, ctx.to.z)
    if sc ~= nil then
        local hit = sc[k]
        if hit ~= nil then
            return hit.c, hit.n
        end
        if (sc.nodes or 0) >= M.STAR.PLAN_NODES then
            return nil, 0
        end
    end
    -- calcul étalé : recherche reprise d'une image à l'autre (FPPlan.PAUSE), état gardé dans le calcul en cours
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    local sv = nil
    if rp ~= nil then
        rp.starState = rp.starState or {}
        sv = rp.starState[k] or {}
        rp.starState[k] = sv
    end
    local c, n = starTurn0(P, sv)
    if rp ~= nil then
        rp.starState[k] = nil
    end
    if sc ~= nil then
        sc.nodes = (sc.nodes or 0) + (n or 0)
        sc[k] = { c = c, n = n }
    end
    return c, n
end

local function starTurn(P)
    local ctx = P.ctx
    if FPPlan == nil or FPPlan.rp == nil then
        return starTurn1(P)
    end
    local ok, c, n = FPPlan.memoCall(string.format("etoile|%.2f|%.2f", ctx.from.x, ctx.from.z), false, starTurn1, P)
    if not ok then
        error(c, 0)
    end
    return c, n
end

-- [FP-DEBUT Vigne-formes 1.6.5.6]
-- (5/12 14h22, 1.6.5.5, vigne 249 ligne 2 : 9,5 m avant le muret, le U touche le muret, le coin arrondi passe sur un
-- rang, l'étoile n'est pas lancée (branche des coins) : « aucun chemin », alors qu'à la main le demi-tour passe.)
-- Formes fixes de bout de rang en vigne, outil traîné (demi-tours des constructeurs :
-- recul puis U, K en 3 temps, queue de poisson, U commencé tôt, ampoule, trou de serrure). Chaque tracé passe le même
-- contrôle que les autres (evaluate0 : muret, rangs, angle d'attelage, outil aligné à l'entrée) et finit par une ligne
-- droite d'au moins VF.ENTRY m dans l'axe du couloir suivant. Reculs : droits seulement (conduite guidée), dans le
-- couloir fini seulement avant la première marche avant (règle vigne). Calcul étalé comme l'étoile, VF.MAX_EVAL
-- essais au plus par bout de rang ; première bonne de chaque forme gardée, la moins chère prise au tri.
M.VF = {
    R_STEP = 0.5, R_MAX_K = 1.6,      -- rayons essayés : du rayon de braquage à 1,6 fois
    A_STEP = 0.5, A_MAX = 10, BACK_MAX = 3.0, -- avance (ou recul droit dans le couloir fini) avant la forme
    ALIGNS = { 0, 2, 4, 6 },          -- K : avance d'alignement de l'outil avant le recul
    SOFT = { { 0, 1 }, { 20, 2 }, { 40, 2 } }, -- U « tôt » : braquage progressif { angle en degrés, rayon x k }
    ENTRY = 4.0,                       -- m droits au moins dans l'axe du couloir suivant
    MAX_EVAL = 480, PER_SHAPE = 60, LAT_TOL = 0.05, -- essais évalués au plus par bout de rang, et par forme
}

local function vfQuarter(R, sd, bd, k2)
    local b = math.rad(bd)
    if bd <= 0 then
        return { { "A", PI / 2, sd, R } }, R, R
    end
    local R2 = k2 * R
    return { { "A", b, sd, R2 }, { "A", PI / 2 - b, sd, R } }, R2 * math.sin(b) + R * (1 - math.sin(b)), R2 * (1 - math.cos(b)) + R * math.cos(b)
end

-- liste des tracés à essayer : { name, segs (repère u le long de la passe depuis le tracteur en fin de passe, v vers
-- le couloir suivant ; { "L", len } droite, len < 0 recul ; { "A", ang, côté, r } arc avant) }
local function vfTries(P, D, shift)
    local VF, out = M.VF, {}
    local rs = {}
    local r = max(P.r, 1)
    while r <= VF.R_MAX_K * max(P.r, 1) + 1e-6 do
        rs[#rs + 1] = r
        r = r + VF.R_STEP
    end
    -- avances a : 0, +pas … A_MAX puis -pas … -back (recul droit dans le couloir fini)
    local function as(back)
        local t, a = {}, 0
        while a <= VF.A_MAX + 1e-6 do t[#t + 1] = a; a = a + VF.A_STEP end
        a = -VF.A_STEP
        while a >= -back - 1e-6 do t[#t + 1] = a; a = a - VF.A_STEP end
        return t
    end
    local function push(name, pre, body)
        local segs = { { "L", pre } }
        for _, x in ipairs(body) do segs[#segs + 1] = x end
        out[#out + 1] = { name = name, segs = segs }
    end
    -- 1. recul-demi-tour : (recul droit dans le couloir fini, tracteur ramené au bout du rang) puis U
    -- 2. demi-tour-tot : U commencé dès que le tracteur est sorti, braquage progressif
    -- 3. k / k-tot / queue-poisson : quart de tour, alignement, recul droit, quart de tour
    local shapes = {
        { name = "recul-demi-tour", early = true, back = VF.BACK_MAX, kind = "u" },
        { name = "k", early = false, back = 0, kind = "k" },
        { name = "queue-poisson", early = true, back = VF.BACK_MAX, kind = "k", opposite = true },
        { name = "k-tot", early = true, back = VF.BACK_MAX, kind = "k" },
        { name = "demi-tour-tot", early = true, back = 0, kind = "u" },
        { name = "ampoule", early = false, back = 0, kind = "bulb" },
        { name = "serrure", early = true, back = 0, kind = "key" },
        { name = "y", early = true, back = VF.BACK_MAX, kind = "y" }, -- [FP Vigne-Y 1.6.5.8]
    }
    for _, sh in ipairs(shapes) do
        local base = sh.early and shift or 0
        for _, R in ipairs(rs) do
            if sh.kind == "u" then
                for _, sf in ipairs(sh.early and VF.SOFT or { VF.SOFT[1] }) do
                    local q, du, dv = vfQuarter(R, 1, sf[1], sf[2])
                    local mid = D - dv - R
                    if mid >= -1e-6 then
                        for _, a in ipairs(as(sh.back)) do
                            local body = {}
                            for _, x in ipairs(q) do body[#body + 1] = x end
                            body[#body + 1] = { "L", mid }
                            body[#body + 1] = { "A", PI / 2, 1, R }
                            push(sh.name, base + a, body)
                        end
                    end
                end
            elseif sh.kind == "k" then
                local sd = sh.opposite and -1 or 1
                for _, sf in ipairs(sh.early and VF.SOFT or { VF.SOFT[1] }) do
                    local q, du, dv = vfQuarter(R, sd, sf[1], sf[2])
                    for _, a in ipairs(as(sh.back)) do
                        for _, al in ipairs(VF.ALIGNS) do
                            local rv, last
                            if sh.opposite then
                                rv, last = -(D + R + dv + al), { "A", PI / 2, -1, R }
                            else
                                rv, last = (D - R) - (dv + al), { "A", PI / 2, 1, R }
                            end
                            local body = {}
                            for _, x in ipairs(q) do body[#body + 1] = x end
                            body[#body + 1] = { "L", al }
                            body[#body + 1] = { "L", rv }
                            body[#body + 1] = last
                            push(sh.name, base + a, body)
                        end
                    end
                end
            elseif sh.kind == "bulb" and D < 2 * R then
                local t = sqrt(max(0, 4 * R * R - ((D + 2 * R) / 2) ^ 2))
                local al = PI / 2 - atan2(D / 2 + R, t)
                for _, a in ipairs(as(0)) do
                    push(sh.name, base + a, { { "A", al, -1, R }, { "A", PI + 2 * al, 1, R }, { "A", al, -1, R } })
                end
            -- [FP-DEBUT Vigne-Y 1.6.5.8] Y (couloir suivant à moins de 2 rayons) : arc avant, arc ARRIÈRE braqué de l'autre
            -- côté (outil traîné : attelage <= K.REV_CURVE_MAX), arc avant
            elseif sh.kind == "y" and D < 2 * R then
                local phi = atan2(R - D / 2, sqrt(max(0, 4 * R * R - ((2 * R - D) / 2) ^ 2)))
                for _, a in ipairs(as(sh.back)) do
                    push(sh.name, base + a, { { "A", PI / 2 - phi, 1, R }, { "A", -2 * phi, -1, R }, { "A", PI / 2 - phi, 1, R } })
                end
            -- [FP-FIN Vigne-Y 1.6.5.8]
            elseif sh.kind == "key" then
                for _, bd in ipairs({ 20, 30, 45 }) do
                    local b = math.rad(bd)
                    local c = (-2 * R * (1 - math.cos(b)) + 2 * R * math.cos(b) - D) / (2 * math.sin(b))
                    if c >= 0 then
                        for _, a in ipairs(as(0)) do
                            push(sh.name, base + a, { { "A", b, -1, R }, { "L", c }, { "A", PI + 2 * b, 1, R }, { "L", c }, { "A", b, -1, R } })
                        end
                    end
                end
            end
        end
    end
    return out
end

-- bout d'un tracé (repère u, v, cap) ; morceaux de FieldPlanManeuverShapes ; droites de même sens fusionnées
local function vfBuild(segs)
    local u, v, hd = 0, 0, 0
    local out = {}
    for _, s in ipairs(segs) do
        if s[1] == "L" then
            local len = s[2]
            if abs(len) > 1e-6 then
                u, v = u + len * math.cos(hd), v + len * math.sin(hd)
                local last = out[#out]
                if last ~= nil and last.t == "S" and last.rev == (len < 0) then
                    last.len = last.len + abs(len)
                else
                    out[#out + 1] = S.line(len)
                end
            end
        else
            local ang, sd, r = s[2], s[3], s[4]
            local dh = sd * ang
            local ch = 2 * r * math.sin(ang / 2)
            u, v = u + ch * math.cos(hd + dh / 2), v + ch * math.sin(hd + dh / 2)
            hd = hd + dh
            -- [FP Vigne-Y 1.6.5.8] ang < 0 : arc en marche arrière (recul braqué voulu, marqué revCurve)
            local a = S.arc(sd, abs(ang), ang < 0, r)
            if ang < 0 then a.revCurve = true end
            out[#out + 1] = a
        end
    end
    return out, u, v, hd
end

local function vfShapes0(P, sv)
    local ctx, m, VF = P.ctx, P.m, M.VF
    local Sx = toTractor(m, ctx.from, P.d0)
    local Ex = toTractor(m, ctx.to, P.d1)
    local l0 = left(P.d0)
    local rel = { x = Ex.x - Sx.x, z = Ex.z - Sx.z }
    local eu, ev = dot(rel, P.d0), dot(rel, l0)
    local side = ev >= 0 and 1 or -1
    local D = abs(ev)
    -- « tôt » : tracteur juste sorti du rang (outil encore dedans) = recul droit dans le couloir fini depuis la fin de passe
    local tRear = (m.toolLen or 1.5) / 2 - (m.zTool or 0)
    local shift = (m.trr + 0.3) - (m.h + m.L + max(tRear, 0) + 0.2)
    sv.tries = sv.tries or vfTries(P, D, min(0, shift))
    sv.i = sv.i or 0
    sv.n = sv.n or 0
    sv.done = sv.done or {}
    sv.found = sv.found or {}
    sv.per = sv.per or {}
    while sv.i < #sv.tries and sv.n < VF.MAX_EVAL do
        if sv.n > 0 and starFrameOver() then
            error(FPPlan.PAUSE, 0)
        end
        local i = sv.i + 1
        local tr = sv.tries[i]
        -- chaque forme a sa part des essais (une forme qui n'aboutit pas ne prend pas la place des autres)
        if not sv.done[tr.name] and (sv.per[tr.name] or 0) < VF.PER_SHAPE then
            local segs, uE, vE, hE = vfBuild(tr.segs)
            local fin = uE - eu
            if abs(vE - D) <= VF.LAT_TOL and abs(K.wrap(hE - PI)) <= 1e-3 and fin >= VF.ENTRY then
                segs[#segs + 1] = S.line(fin)
                if side < 0 then
                    segs = S.mirror(segs)
                end
                sv.n = sv.n + 1
                sv.per[tr.name] = (sv.per[tr.name] or 0) + 1
                local c = evaluate0(P, { kind = "vigne-" .. tr.name, start = Sx, segs = segs, startTool = { x = ctx.from.x, z = ctx.from.z },
                    endTool = { x = ctx.to.x, z = ctx.to.z }, frame = { sx = Sx.x, sz = Sx.z, ux = P.d0.x, uz = P.d0.z } })
                -- même test des rangs que la conduite (centres du tracteur et de l'outil, comme l'étoile)
                if c.valid and type(ctx.vineRows) == "function" then
                    for _, q in ipairs(c.waypoints) do
                        if ctx.vineRows(q.x, q.z) then c.valid, c.invalid, c.reason, c.violations = false, true, "tracteur sur un rang", 100 break end
                    end
                    if c.valid then
                        for _, q in ipairs(c.toolPath) do
                            if ctx.vineRows(q.x, q.z) then c.valid, c.invalid, c.reason, c.violations = false, true, "outil sur un rang", 100 break end
                        end
                    end
                end
                if c.valid then
                    sv.done[tr.name] = true
                    sv.found[#sv.found + 1] = c
                elseif sv.best == nil or c.violations < sv.best.violations then
                    sv.best = c
                end
            end
        end
        sv.i = i
    end
    return sv.found, sv.best, sv.n
end

local function vfShapes1(P)
    local ctx = P.ctx
    local k = string.format("vf|%.1f|%.1f|%.1f|%.1f", ctx.from.x, ctx.from.z, ctx.to.x, ctx.to.z)
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    local sv = {}
    if rp ~= nil then
        rp.vfState = rp.vfState or {}
        sv = rp.vfState[k] or {}
        rp.vfState[k] = sv
    end
    local found, best, n = vfShapes0(P, sv)
    if rp ~= nil then
        rp.vfState[k] = nil
    end
    return { found = found, best = best, n = n }
end

local function vfShapes(P)
    local ctx = P.ctx
    if FPPlan == nil or FPPlan.rp == nil then
        return vfShapes1(P)
    end
    local ok, res = FPPlan.memoCall(string.format("vformes|%.2f|%.2f|%.2f|%.2f", ctx.from.x, ctx.from.z, ctx.to.x, ctx.to.z), false, vfShapes1, P)
    if not ok then
        error(res, 0)
    end
    return res
end
-- [FP-FIN Vigne-formes 1.6.5.6]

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
            -- contrôle de l'angle d'attelage dit s'ils suffisent) ; (04/12) vigne : alignements encore plus courts
            -- et équerres à des rayons plus larges (outil moins braqué, aligné plus vite)
            local list_ = ctx.vineRows ~= nil and M.SHORT_ALIGN_VINE or M.SHORT_ALIGN
            for _, k in ipairs(list_) do
                if anyValid() then
                    break
                end
                uturns(P, list, k)
            end
        end
        if P.canReverse and not anyValid() then
            uturns(P, list, nil, true)
        end
        if ctx.vineRows ~= nil and P.m.trailed and P.canReverse and not anyValid() then
            -- [FP Vigne-formes 1.6.5.6] formes fixes avant l'étoile
            local vf = vfShapes(P)
            for _, c in ipairs(vf.found) do
                list[#list + 1] = c
            end
            M.log("vigne : formes de bout de rang : %d bonne(s) sur %d essai(s)%s", #vf.found, vf.n or 0,
                (#vf.found == 0 and vf.best ~= nil) and (" ; plus proche " .. tostring(vf.best.kind) .. " : " .. tostring(vf.best.reason)) or "")
            if not anyValid() then
                local c, n = starTurn(P)
                if c ~= nil then
                    list[#list + 1] = c
                    M.log("vigne : demi-tour en etoile %s (%s, %d etats)", c.valid and "trouve" or "refuse", tostring(c.reason or ""), n or 0)
                end
            end
        end
    end
    -- [FP-DEBUT Vigne-formes 1.6.5.6] (5/12, ligne 2 : branche des coins prise, U et étoile jamais essayés) vigne,
    -- outil traîné, rien de bon dans la branche des coins : formes fixes puis étoile aussi
    if ctx.vineRows ~= nil and P.m.trailed and P.canReverse and P.corner then
        local okAny = false
        for _, c in ipairs(list) do
            if c.valid then okAny = true break end
        end
        if not okAny then
            local vf = vfShapes(P)
            for _, c in ipairs(vf.found) do
                list[#list + 1] = c
                okAny = true
            end
            M.log("vigne : formes de bout de rang (coin) : %d bonne(s) sur %d essai(s)", #vf.found, vf.n or 0)
            if not okAny then
                local c, n = starTurn(P)
                if c ~= nil then
                    list[#list + 1] = c
                    M.log("vigne : demi-tour en etoile %s (%s, %d etats)", c.valid and "trouve" or "refuse", tostring(c.reason or ""), n or 0)
                end
            end
        end
    end
    -- [FP-FIN Vigne-formes 1.6.5.6]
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
-- (04/12) calcul étalé : chaque essai = une unité gardée (sinon les essais finis sont refaits à chaque image)
local function bestUnit(ctx, tag)
    if FPPlan == nil or FPPlan.rp == nil then
        return M.best(ctx)
    end
    local ok, c, why = FPPlan.memoCall(string.format("aligne|%s|%.2f|%.2f", tostring(tag), ctx.from.x, ctx.from.z), false, M.best, ctx)
    if not ok then
        error(c, 0)
    end
    return c, why
end

function M.bestAligned(ctx, entryMins)
    if entryMins ~= nil then
        for _, e in ipairs(entryMins) do
            ctx.entryMin = e
            local c, why = bestUnit(ctx, e)
            if c ~= nil and c.valid then
                c.entryMin = e
                return c, why
            end
        end
        ctx.entryMin = nil
    end
    return bestUnit(ctx, "fin")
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
