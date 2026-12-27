-- ============================================================================================================
-- FarmPilot : FieldPlanChopperCorner.lua
-- Coins de fourrière de l'ENSILEUSE (bec devant la machine, outil porté) : coin récolté dans la direction
-- d'arrivée, manœuvre courte en trois temps, reprise une largeur plus loin. Table globale FPChopperCorner.
-- 18/11/2026
--
-- Règles appliquées :
-- - seulement pour l'ensileuse (input.chopper, posé par le mode Autonome de l'ensileuse) : la moissonneuse et les
--   autres outils gardent exactement leurs coins (aucun appel, mêmes plans, même empreinte) ;
-- - le bec va au ras du bord dans la direction d'arrivée (même point de levée que le coin carré) : le coin est
--   récolté à l'aller ;
-- - la passe suivante reprend juste après la bande que l'on vient de récolter (« une largeur plus loin ») : le bec
--   baisse quand son arrière atteint le bord intérieur de cette bande (moins LOWER_BACK de recouvrement) ; aucun
--   bout de passe n'est à faire depuis le bord, la machine n'a jamais à se mettre dos au bord ;
-- - manœuvre : recul (droit puis braqué), puis marche avant braquée jusqu'à la nouvelle direction, puis droite
--   jusqu'au point de baisse (ou petit recul s'il est dépassé) ; le bec est LEVÉ en recul et BAISSÉ dès la marche
--   avant : ce qu'il balaie en avançant est récolté (la « poche » : la place pour tourner est récoltée avant que la
--   machine y roule), jamais écrasé ; la machine ne roule sur la culture qu'à l'endroit que son bec vient de
--   récolter ;
-- - contrôle par le catalogue (FieldPlanManeuverCheck.lua, zone.workFwd) : machine et bec dans le champ (+ bordure
--   permise), en recul jamais sur la culture debout ; une forme qui sort du champ est rejetée, ce qui écarte la
--   poche dans un coin rentrant ;
-- - recherche déterministe : recul droit de départ pris dans RECUL_STEPS, sens de braquage des deux arcs dans un
--   ordre fixe ; pour chacun, l'angle du recul braqué est cherché (pas SCAN_STEP puis dichotomie) pour que la
--   machine finisse sur la ligne de la passe suivante ; on s'arrête au premier recul de départ qui donne une
--   forme valide (les suivants coûtent plus de recul) ;
-- - calcul étalé (FPPlan.memoCall) : une famille et son recul de départ = une unité gardée d'une image à l'autre ;
-- - angle calculé sur place (ctx.chopperCache) : le style de coin ne change rien aux formes d'ici, elles sont calculées
--   une fois et rendues en copie aux essais suivants du même angle ;
-- - journal [FP-Plan] dans les traces privées (via FPManeuver.log).
--
-- Branché par : FieldPlanManeuverCatalog.lua (coins : une ligne dans corners), FieldPlanManeuverCheck.lua
-- (zone.workFwd), FieldPlanOrder.lua (ctx.frontCorner, baisse au rebroussement), FieldPlanGenerator.lua
-- (input.chopper), FieldPlanHeadlands.lua (coins gardés quand le tour est retourné). Chargé par register.lua avant
-- le catalogue.
-- ============================================================================================================

FPChopperCorner = {}
local CC = FPChopperCorner

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
CC.LOWER_BACK = 0.3                       -- m : recouvrement du bec sur la bande d'arrivée à la reprise
CC.RECUL_STEPS = { 0, 1.5, 3, 4.5, 6, 8 } -- m : reculs droits essayés avant le recul braqué
CC.LATER = { 0, 4, 8, 12, 16, 20 }                -- m : reprise plus loin quand rien ne passe (pointe), en dernier recours
CC.RECUL_STEPS_LONG = { 0, 4, 8, 12, 16, 20, 25, 30, 36 } -- m : reculs droits essayés avec une reprise plus loin
CC.SCAN_STEP = math.rad(3)                -- pas de recherche de l'angle du recul braqué
CC.SCAN_MAX = math.rad(170)               -- angle maximal du recul braqué
CC.BISECT = 24                            -- itérations de dichotomie
CC.SIN_MIN = 0.5                          -- coin très ouvert ou très fermé : la reprise ne recule pas au-delà de 2 largeurs
CC.FOUR_FIX = { math.rad(30), math.rad(45), math.rad(60) } -- angles de l'avant braqué des formes en quatre temps
CC.END_SHIFT = { 0, 0.25, 0.4 }          -- m : machine visée un peu en retrait du bord à la fin de la manœuvre
                                          -- (dans la tolérance d'arrivée du catalogue) : le bec, devant, ne balaie
                                          -- plus au-delà du bord en finissant de tourner ; il rejoint sa ligne sur
                                          -- la droite qui suit
CC.MISS_OK = 0.5                          -- m² : culture laissée au coin tolérée (forme sans recul final)
CC.KIND = "coin-trois-points"

local abs, max, sin = math.abs, math.max, math.sin
local atan2 = math.atan2
local PI = math.pi

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function dot(ax, az, bx, bz)
    return ax * bx + az * bz
end

-- machine sur la ligne de la passe suivante ? écart signé de E à la droite (P2, d1)
local function lateral(E, P2, d1)
    return (E.x - P2.x) * d1.z - (E.z - P2.z) * d1.x
end

-- rotation du cap par un arc (un arc arrière tourne comme l'arc avant du côté opposé)
local function turnOf(seg, ang)
    return (seg.rev and -seg.side or seg.side) * ang
end

-- angle du dernier arc pour finir au cap voulu (rot = rotation déjà faite), ou nil
local function closingAngle(psi, rot, seg)
    local k = seg.rev and -seg.side or seg.side
    local b = ((psi - rot) * k) % (2 * PI)
    if b < 0 then
        b = b + 2 * PI
    end
    if b > 1.5 * PI then
        return nil
    end
    return b
end

-- morceaux d'une famille : recul droit s0, puis les arcs ; arcs[1] a l'angle cherché a, les arcs du milieu un
-- angle fixe (fix), le dernier ferme le cap. Renvoie segs ou nil.
local function build(fam, s0, a, psi)
    local S = FPManeuverShapes
    local segs = { S.line(-s0) }
    local rot = 0
    local n = #fam
    for i, f in ipairs(fam) do
        local ang
        if i == n then
            ang = closingAngle(psi, rot, f)
            if ang == nil then
                return nil
            end
        elseif i == 1 then
            ang = a
        else
            ang = f.fix
        end
        segs[#segs + 1] = S.arc(f.side, ang, f.rev)
        rot = rot + turnOf(f, ang)
    end
    return S.append({}, segs)
end

-- familles de formes pour un virage du côté sg (+1 = cap qui augmente) : trois temps (recul braqué, avant braqué),
-- puis quatre temps (recul braqué, avant braqué d'un angle fixe, recul braqué) quand l'avant d'un seul arc
-- balaierait hors du champ
local function families(sg)
    local list = {}
    for _, s1 in ipairs({ -sg, sg }) do
        for _, s2 in ipairs({ sg, -sg }) do
            list[#list + 1] = { { rev = true, side = s1 }, { rev = false, side = s2 } }
        end
    end
    local four = {}
    for _, fix in ipairs(CC.FOUR_FIX) do
        for _, s1 in ipairs({ -sg, sg }) do
            for _, s3 in ipairs({ -sg, sg }) do
                four[#four + 1] = { { rev = true, side = s1 }, { rev = false, side = sg, fix = fix }, { rev = true, side = s3 } }
            end
        end
    end
    return list, four
end

-- une unité du calcul étalé, gardée d'une image à l'autre ; hors calcul étalé : appel simple
local function unit(sig, fn, ...)
    if FPPlan == nil or FPPlan.rp == nil then
        return fn(...)
    end
    local ok, res = FPPlan.memoCall(sig, false, fn, ...)
    if not ok then
        error(res, 0)
    end
    return res
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale : candidats de coin pour l'ensileuse
-- ------------------------------------------------------------------------------------------------------------
-- P = contexte préparé par le catalogue (ctx, m, r, d0, d1, h0, entry) ; X = coin des lignes de l'outil ;
-- c1 = centre du bec au point de levée (au ras du bord) ; evaluate(P, t) = contrôle du catalogue ;
-- toTractor(m, p, d) = point de conduite pour un centre d'outil. Renvoie la liste des candidats évalués.
local function search(P, X, c1, evaluate, toTractor)
    local S = FPManeuverShapes
    local ctx, m, r = P.ctx, P.m, P.r
    local out = {}
    if m.trailed or m.a >= 0 or ctx.canReverse == false then
        return out
    end
    local d0, d1 = P.d0, P.d1
    local psi = atan2(d0.x * d1.z - d0.z * d1.x, dot(d0.x, d0.z, d1.x, d1.z))
    local th = abs(psi)
    -- reprise : arrière du bec au bord intérieur de la bande d'arrivée (moins le recouvrement)
    local back = (m.width / 2) / max(sin(th), CC.SIN_MIN) + m.toolLen / 2 - CC.LOWER_BACK
    local L2 = { x = X.x + back * d1.x, z = X.z + back * d1.z }
    local P1 = toTractor(m, c1, d0)
    local P2 = toTractor(m, L2, d1)
    local three, four = families(psi >= 0 and 1 or -1)
    local tried, valid = 0, 0
    local curLater = 0
    -- côté intérieur de la passe suivante (perpendiculaire à d1, du côté d'où l'on arrive)
    local k01 = dot(d0.x, d0.z, d1.x, d1.z)
    local inward = { x = -d0.x + k01 * d1.x, z = -d0.z + k01 * d1.z }
    local nl = math.sqrt(inward.x * inward.x + inward.z * inward.z)
    inward = nl > 1e-6 and { x = inward.x / nl, z = inward.z / nl } or { x = -d0.x, z = -d0.z }
    local found = nil -- formes de l'unité en cours
    local function scan(fam, s0, shift)
        local P2t = { x = P2.x + shift * inward.x, z = P2.z + shift * inward.z }
        local function err(a)
            local segs = build(fam, s0, a, psi)
            if segs == nil then
                return nil
            end
            local ex, ez = S.endPose(P1.x, P1.z, P.h0, segs, r)
            return lateral({ x = ex, z = ez }, P2t, d1)
        end
        local prevA, prevE = nil, nil
        local a = 0
        while a <= CC.SCAN_MAX + 1e-9 do
            local e = err(a)
            if e ~= nil and prevE ~= nil and ((e <= 0) ~= (prevE <= 0)) then
                local lo, hi, elo = prevA, a, prevE
                for _ = 1, CC.BISECT do
                    local mid = (lo + hi) / 2
                    local em = err(mid)
                    if em == nil then
                        break
                    end
                    if (em <= 0) == (elo <= 0) then
                        lo, elo = mid, em
                    else
                        hi = mid
                    end
                end
                local ra = (lo + hi) / 2
                local segs = ra > 1e-3 and build(fam, s0, ra, psi) or nil
                if segs ~= nil then
                    local ex, ez = S.endPose(P1.x, P1.z, P.h0, segs, r)
                    local q = dot(P2.x - ex, P2.z - ez, d1.x, d1.z)
                    local list = {}
                    if q < 0 then
                        -- l'arc avant finit déjà au-delà du point de baisse, bec baissé sur la ligne : on continue
                        -- de là (pas de recul pour revenir en arrière)
                        local E = { x = ex - m.a * d1.x + m.ox * d1.z, z = ez - m.a * d1.z - m.ox * d1.x }
                        list[1] = { segs = S.append({}, segs), endTool = E }
                    end
                    if q >= P.entry - 1e-6 then
                        S.append(segs, { S.line(q) })
                    else
                        S.append(segs, S.finalReverse(q, 0, 0))
                    end
                    list[#list + 1] = { segs = segs, endTool = L2 }
                    for _, v in ipairs(list) do
                        local cand = evaluate(P, { kind = CC.KIND, start = P1, segs = v.segs, startTool = c1,
                            endTool = v.endTool, corner = X, workFwd = true })
                        if cand.valid and v.endTool ~= L2 and cand.missed > CC.MISS_OK and curLater == 0 then
                            -- sans recul final, il resterait de la culture dans le coin : refusé
                            cand.valid, cand.invalid = false, true
                            cand.reason = string.format("%.1f m2 laisses dans le coin", cand.missed)
                            cand.violations = cand.violations + 1
                        end
                        if cand.valid and cand.rowConflict ~= nil then
                            -- le contrôle excuse ce qui touche les passes (bec sur la ligne suivante) : ici la
                            -- manœuvre ne doit rien laisser hors du champ, même là
                            cand.valid, cand.invalid = false, true
                            cand.reason = "bord touche (" .. tostring(cand.rowConflict) .. ")"
                            cand.violations = cand.violations + 1
                        end
                        found[#found + 1] = cand
                    end
                end
            end
            prevA, prevE = a, e
            a = a + CC.SCAN_STEP
        end
    end
    local usedLater = 0
    curLater = 0
    for li, later in ipairs(CC.LATER) do
        curLater = later
        if li > 1 then
            -- coin trop fermé (pointe) : la machine ne tient pas derrière son bec au point de baisse prévu ; reprise
            -- plus loin, reculs droits plus longs (le reste du coin laissé est compté dans la note)
            L2 = { x = X.x + (back + later) * d1.x, z = X.z + (back + later) * d1.z }
            P2 = toTractor(m, L2, d1)
        end
        local steps = li > 1 and CC.RECUL_STEPS_LONG or CC.RECUL_STEPS
        for _, shift in ipairs(CC.END_SHIFT) do
            for ig, group in ipairs({ three, four }) do
                for _, s0 in ipairs(steps) do
                    local forms = unit(string.format("ens|%d|%.2f|%d|%.1f", later, shift, ig, s0), function()
                        found = {}
                        for _, fam in ipairs(group) do
                            scan(fam, s0, shift)
                        end
                        return found
                    end)
                    for _, cand in ipairs(forms) do
                        tried = tried + 1
                        out[#out + 1] = cand
                        if cand.valid then
                            valid = valid + 1
                        end
                    end
                    if valid > 0 then
                        break
                    end
                end
                if valid > 0 then
                    break
                end
            end
            if valid > 0 then
                break
            end
        end
        if valid > 0 then
            usedLater = later
            break
        end
    end
    if FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log("coin ensileuse (%.1f, %.1f) : %d forme(s) essayee(s), %d valide(s)%s", X.x, X.z, tried, valid,
            usedLater > 0 and string.format(", reprise %.0f m plus loin (pointe)", usedLater) or "")
    end
    return out
end

-- mêmes formes pour tous les essais d'un angle (coin droit, arrondi, passe raccourcie) : ctx.chopperCache les garde.
-- Copie à chaque fois : le catalogue note et coupe les formes qu'il retient
local function shared(P, X, c1, evaluate, toTractor)
    local cache = P.ctx.chopperCache
    local key = string.format("%.3f|%.3f|%.3f|%.3f|%.4f|%.4f|%.2f", X.x, X.z, c1.x, c1.z, P.h0, P.h1, P.r)
    local list = cache[key]
    if list == nil then
        list = search(P, X, c1, evaluate, toTractor)
        cache[key] = list
    end
    local out = {}
    for i, c in ipairs(list) do
        local q = {}
        for k, v in pairs(c) do
            q[k] = v
        end
        out[i] = q
    end
    return out
end

function CC.candidates(P, X, c1, evaluate, toTractor)
    if P.ctx.chopperCache == nil then
        return search(P, X, c1, evaluate, toTractor)
    end
    return unit("ensileuse", shared, P, X, c1, evaluate, toTractor)
end

return CC
