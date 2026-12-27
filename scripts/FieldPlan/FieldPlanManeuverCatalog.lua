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
-- [FP arracheuse-coin-sans-boucle] arracheuse, coin recalculé sur place : pas de boucle 270 sous cette déviation
-- (un coude du bord de quelques dizaines de degrés se fait en suivant le bord, pas en faisant un tour complet)
M.ROOT_LOOP_MIN = math.rad(60)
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
    local bad, reason, maxU, rowConflict = 0, nil, nil, nil
    if t.quick then
        -- seule la validité compte : quelques poses d'abord, arrêt à la première faute (même réponse, moins de calcul)
        if kreason == nil then
            bad, reason, maxU, rowConflict = C.sweep(ctx, m, poses, zone, t.frame, C.CHECK_COARSE)
            if bad == 0 then
                bad, reason, maxU, rowConflict = C.sweep(ctx, m, poses, zone, t.frame, C.CHECK_EVERY)
            end
        end
    else
        bad, reason, maxU, rowConflict = C.sweep(ctx, m, poses, zone, t.frame)
    end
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
    local ok, res = FPPlan.memoCall(string.format("ev|%s|%.2f|%.2f|%d%s", tostring(t.kind), t.start.x, t.start.z, #t.segs, P.ctx.cropLast and "|c" or ""), false, evaluate0, P, t)
    if not ok then
        error(res, 0)
    end
    return res
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldPlanManeuverCatalog = fpp -- [morceau]
fpp.M, fpp.S, fpp.K, fpp.C, fpp.add, fpp.dot = M, S, K, C, add, dot -- [morceau]
fpp.left, fpp.toTractor, fpp.evaluate0, fpp.evaluate = left, toTractor, evaluate0, evaluate -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanManeuverCatalogStar.lua", g_currentModDirectory)) -- recherche en étoile -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanManeuverCatalogTurns.lua", g_currentModDirectory)) -- demi-tours en U, décalages de côté, formes de l'arracheuse -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanManeuverCatalogSearch.lua", g_currentModDirectory)) -- recherche par cases pour les coins -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanManeuverCatalogCorners.lua", g_currentModDirectory)) -- coins -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanManeuverCatalogVine.lua", g_currentModDirectory)) -- demi-tours de vigne en éventail -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanManeuverCatalogChoose.lua", g_currentModDirectory)) -- manœuvres candidates et choix de la meilleure -- [morceau]
return M
