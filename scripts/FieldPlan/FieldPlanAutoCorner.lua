-- ============================================================================================================
-- FarmPilot : FieldPlanAutoCorner.lua
-- Coins de fourrière en style « auto » quand aucune manœuvre du catalogue ne passe : dernier choix avant le repli
-- invalide (qui, à la conduite, serait remplacé par un chemin outil levé, à travers la culture). Table globale
-- FPAutoCorner.
-- 18/11/2026
--
-- Règles appliquées :
-- - style « auto » seulement : « arrondi » et « angle droit » choisis par le joueur ne passent jamais ici ;
-- - appelé seulement quand ni le coin carré, ni la boucle, ni le coin arrondi au rayon ne sont valides : un plan
--   qui avait une manœuvre valide garde exactement la même ;
-- - 1) coupe devant (moissonneuse, récolteuse portée) sur culture à protéger : coin récolté en avançant, recul
--   coupe levée seulement sur le récolté (formes de FieldPlanChopperCorner.lua, valables pour toute coupe devant) ;
-- - 2) arrondi au plus serré QUI PASSE, outil au travail (le coin non coupé reste, compté dans la couverture) :
--   coupe devant : c'est la COUPE qui suit l'arc (tangent aux deux lignes de l'outil, donc au ras du bord), la
--   machine suit derrière sa coupe (poursuite) ; le rayon de la coupe part de celui qui laisse la machine à son
--   rayon de braquage et grandit par ARC_STEP ; outil derrière : arc du tracteur au rayon de braquage + k × ARC_STEP ;
-- - 2 bis) boucle 270° outil au travail (coin rentrant, où tout arrondi coupe le coin hors du champ) : la
--   culture qu'elle balaie est récoltée, la machine ne roule que sur la bande de son outil ;
-- - 3) outil traîné sur un côté trop court pour qu'il se réaligne avant le coin suivant : arrondi au plus serré
--   qui ne sort de rien et ne roule sur aucune culture, seul l'alignement à la reprise manque (il se fait en
--   travaillant sur la passe) ;
-- - jamais plus de place que le côté n'en a (ctx.cornerRoom, posé par FieldPlanOrder.lua : ligne déjà faite avant
--   le coin, côté suivant moins la place du coin vif suivant) ;
-- - contrôle complet par le catalogue (evaluate : champ, bordure permise 6 m, îlots, culture debout) ; aucune
--   manœuvre n'est rendue valide sans ce contrôle ;
-- - pur calcul, déterministe (ordre fixe des essais) ; journal [FP-Plan] via FPManeuver.log.
--
-- - plan rangé d'avant ce fichier avec un coin « auto » invalide et pas encore commencé : recalculé à l'arrivée
--   (staleStored) ; un plan commencé garde son tracé (sa reprise n'est pas perdue).
--
-- Branché par : FieldPlanManeuverCatalog.lua (une ligne dans corners, style auto sans candidat valide),
-- FieldPlanOrder.lua (ctx.cornerRoom), FieldPlanShown.lua (staleBorder : plan rangé périmé). Chargé par register.lua.
-- ============================================================================================================

FPAutoCorner = {}
local AC = FPAutoCorner
AC.COMBINE_CHOPPER_CORNER = false -- (1.2.1.5) coin de l'ensileuse proposé à la moissonneuse : non

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
AC.ARC_STEP = 0.5          -- m : pas d'agrandissement du rayon de l'arrondi
AC.ARC_MAX_EXTRA = 12      -- m : rayon au plus rayon de départ + ARC_MAX_EXTRA
AC.LOOP_MAX_EXTRA = 4      -- m : boucle au travail au plus au rayon de braquage + LOOP_MAX_EXTRA
AC.ROOM_USE = 0.95         -- part de la place mesurée qu'un coin peut prendre
AC.ROOM_MARGIN = 1.0       -- m laissés en plus au coin suivant
AC.TURN_MAX = math.rad(150) -- angle plafonné pour estimer la place du coin suivant
AC.PURSUIT_STEP = 0.25     -- m : pas de la coupe le long de son tracé (poursuite)
AC.PURSUIT_LEAD = 1.0      -- m de ligne droite avant l'arc
AC.PURSUIT_TAIL = 8        -- × distance machine -> coupe : ligne après l'arc au plus, le temps que la machine s'aligne
AC.ALIGN_ANG = math.rad(1) -- machine alignée : cap à moins de ce qu'il faut de la ligne suivante
AC.ALIGN_LAT = 0.05        -- m : et écart latéral à moins de cela
AC.TAIL_ANG = math.rad(3)  -- outil traîné aligné après l'arc (sous la tolérance d'arrivée du catalogue, 4°)
AC.TAIL_LAT = 0.25         -- m : et à moins de cela de sa ligne
AC.CURV_TOL = 1.02         -- tolérance sur le rayon de braquage du tracé de la machine
AC.EVAL_COST = 40          -- opérations comptées par forme évaluée (budget du calcul étalé)
AC.MISALIGN_ONLY = 500     -- note de faute du catalogue quand seul l'alignement à l'arrivée manque (evaluate)
AC.SHARP_TURN = math.rad(100) -- (20/11) coin vif : coin en marche arrière avant tout arrondi
AC.MAX_OX = 0.5            -- m : poursuite seulement pour une coupe centrée (décalage latéral au plus cela)

local abs, max, sqrt = math.abs, math.max, math.sqrt
local sin, cos, atan2 = math.sin, math.cos, math.atan2
local PI = math.pi

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function wrap(a)
    local r = (a + PI) % (2 * PI)
    if r < 0 then
        r = r + 2 * PI
    end
    return r - PI
end

local function add(p, d, k)
    return { x = p.x + k * d.x, z = p.z + k * d.z }
end

-- calcul étalé (petits PC) : chaque essai compte dans le budget du générateur
local function spend(P)
    if P.ctx.tick ~= nil then
        P.ctx.tick(AC.EVAL_COST)
    end
end

local function log(fmt, ...)
    if FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log(fmt, ...)
    end
end

-- angle signé de d0 à d1
local function turnAngle(d0, d1)
    return atan2(d0.x * d1.z - d0.z * d1.x, d0.x * d1.x + d0.z * d1.z)
end

-- place du coin, comptée au CENTRE DE L'OUTIL (là où la passe est coupée et reprise) : en arrivant, ligne droite
-- déjà faite ; en repartant, côté suivant moins ce que prendra le coin vif qui le termine (arc au rayon de braquage,
-- outil derrière compris) ; math.huge si inconnue
local function room(P)
    local r = P.ctx.cornerRoom
    if r == nil then
        return math.huge, math.huge
    end
    local need = 0
    if r.nextTurn ~= nil then
        need = max(0, P.r * math.tan(math.min(r.nextTurn, AC.TURN_MAX) / 2) + P.m.a) + AC.ROOM_MARGIN
    end
    return (r.back or math.huge) * AC.ROOM_USE, math.max(0, (r.ahead or math.huge) - need) * AC.ROOM_USE
end

-- la forme tient-elle dans la place ? (outil au départ pas avant la ligne déjà faite, outil à l'arrivée pas au-delà
-- de la place du côté suivant) ; X = coin des lignes de l'outil
local function fits(P, X, startTool, endTool)
    local back, ahead = room(P)
    local b = -((startTool.x - X.x) * P.d0.x + (startTool.z - X.z) * P.d0.z)
    local a = (endTool.x - X.x) * P.d1.x + (endTool.z - X.z) * P.d1.z
    return b <= back and a <= ahead
end

-- points de conduite { x, z, h } -> morceaux (droites et petits arcs, rayon propre à chacun) ; nil si un morceau
-- tourne plus serré que le rayon de braquage
local function toSegs(pts, r)
    local S = FPManeuverShapes
    local segs = {}
    local lineLen = 0
    for k = 2, #pts do
        local a, b = pts[k - 1], pts[k]
        local ds = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        local dh = wrap(b.h - a.h)
        if ds > 1e-6 then
            if abs(dh) < 1e-5 then
                lineLen = lineLen + ds
            else
                if lineLen > 0 then
                    segs[#segs + 1] = S.line(lineLen)
                    lineLen = 0
                end
                local rr = ds / (2 * sin(abs(dh) / 2))
                if rr < r / AC.CURV_TOL then
                    return nil
                end
                segs[#segs + 1] = S.arc(dh > 0 and 1 or -1, abs(dh), false, rr)
            end
        end
    end
    if lineLen > 0 then
        segs[#segs + 1] = S.line(lineLen)
    end
    return segs
end

-- ------------------------------------------------------------------------------------------------------------
-- Formes
-- ------------------------------------------------------------------------------------------------------------
-- coupe devant (m.a < 0) : la coupe suit ligne d'arrivée, arc de rayon rho tangent aux deux lignes de l'outil,
-- ligne de départ ; la machine (essieu arrière, à av m derrière la coupe) la suit. Renvoie t (forme à évaluer) ou nil.
local function pursuitShape(P, X, rho)
    local m = P.m
    local av = -m.a
    local d0, d1 = P.d0, P.d1
    local psi = turnAngle(d0, d1)
    local side = psi >= 0 and 1 or -1
    local th = abs(psi)
    local tl = rho * math.tan(th / 2)
    local T1 = add(X, d0, -tl)
    -- centre de l'arc, du côté du virage (gauche du cap = (-dz, dx), comme FPManeuverShapes)
    local Cx, Cz = T1.x - side * rho * d0.z, T1.z + side * rho * d0.x
    local F0 = add(T1, d0, -AC.PURSUIT_LEAD)
    local R = add(F0, d0, -av)
    local h = P.h0
    local pts = { { x = R.x, z = R.z, h = h } }
    local function follow(F)
        local vx, vz = F.x - R.x, F.z - R.z
        local l = sqrt(vx * vx + vz * vz)
        if l < 1e-9 then
            return
        end
        R = { x = F.x - av * vx / l, z = F.z - av * vz / l }
        h = atan2(vz, vx)
        local last = pts[#pts]
        if (R.x - last.x) ^ 2 + (R.z - last.z) ^ 2 >= AC.PURSUIT_STEP * AC.PURSUIT_STEP * 0.25 then
            pts[#pts + 1] = { x = R.x, z = R.z, h = h }
        end
    end
    -- ligne d'arrivée
    local n = math.max(1, math.ceil(AC.PURSUIT_LEAD / AC.PURSUIT_STEP))
    for k = 1, n do
        follow(add(F0, d0, AC.PURSUIT_LEAD * k / n))
    end
    -- arc de la coupe
    local a0 = atan2(T1.z - Cz, T1.x - Cx)
    n = math.max(2, math.ceil(th * rho / AC.PURSUIT_STEP))
    for k = 1, n do
        local a = a0 + side * th * k / n
        follow({ x = Cx + rho * cos(a), z = Cz + rho * sin(a) })
    end
    -- ligne de départ, jusqu'à ce que la machine soit alignée derrière sa coupe
    local T2 = add(X, d1, tl)
    local F = T2
    local s = 0
    local maxTail = av * AC.PURSUIT_TAIL
    while s < maxTail do
        s = s + AC.PURSUIT_STEP
        F = add(T2, d1, s)
        follow(F)
        local lat = (R.x - F.x) * d1.z - (R.z - F.z) * d1.x
        if abs(wrap(h - P.h1)) <= AC.ALIGN_ANG and abs(lat) <= AC.ALIGN_LAT then
            break
        end
    end
    if s >= maxTail or not fits(P, X, F0, F) then
        return nil
    end
    local last = pts[#pts]
    if abs(last.x - R.x) + abs(last.z - R.z) > 1e-9 then
        pts[#pts + 1] = { x = R.x, z = R.z, h = h }
    end
    local segs = toSegs(pts, P.r)
    if segs == nil or #segs == 0 then
        return nil
    end
    local T2c = add(X, d1, tl)
    return {
        kind = "coin-arrondi-serre", start = pts[1], segs = segs, startTool = F0, endTool = F, corner = X, working = true,
        coverRaise = add(T1, d0, -m.toolLen / 2 - 1), coverLower = add(T2c, d1, m.toolLen / 2 + 1),
    }
end

-- outil derrière (ou traîné) : arc du tracteur au rayon R, tangent aux deux lignes du tracteur, puis ligne droite
-- jusqu'à ce que l'outil (traîné : il suit en retard) soit aligné sur la ligne suivante
local function wideArcShape(P, X, Xt, R, toTractor, toTool, loose)
    local S, K, C = FPManeuverShapes, FPManeuverKinematics, FPManeuverCheck
    local m, ctx = P.m, P.ctx
    local A1, A2 = toTractor(m, ctx.from, P.d0), toTractor(m, ctx.to, P.d1)
    local segs, start, stop2, T1, T2 = S.cornerArc(A1, P.d0, A2, P.d1, Xt, R)
    for _, sg in ipairs(segs) do
        if sg.t == "C" then
            sg.r = R
        end
    end
    local startTool = toTool(m, start, P.d0)
    local endTool = toTool(m, stop2, P.d1)
    if m.trailed then
        -- ligne d'alignement : allongée par mètre jusqu'à ce que l'outil suive dans l'axe de la ligne suivante ;
        -- loose (dernier recours) : la plus longue qui tient, l'outil finit de s'aligner en travaillant
        local maxTail = AC.PURSUIT_TAIL * (m.h + m.L)
        local aligned = false
        local lastFit = nil
        local ex, ez = S.endPose(start.x, start.z, P.h0, segs, P.r)
        local long = S.append({}, segs)
        S.append(long, { S.line(maxTail) })
        local pts = S.integrate(start.x, start.z, P.h0, long, P.r, C.SAMPLE_STEP)
        local poses = K.simulate(m, pts)
        if ctx.tick ~= nil then
            ctx.tick(#poses / 4)
        end
        local nArc = #long - 1
        for q = 1, #poses do
            local pt = pts[q]
            if pt.seg > nArc or (pt.seg == nArc and q == #poses) then
                local tail = (pt.x - ex) * P.d1.x + (pt.z - ez) * P.d1.z
                if tail >= -1e-6 then
                    tail = math.max(0, tail)
                    local stop = { x = ex + tail * P.d1.x, z = ez + tail * P.d1.z }
                    local want = toTool(m, stop, P.d1)
                    if not fits(P, X, startTool, want) then
                        break
                    end
                    lastFit = { tail = tail, endTool = want }
                    local last = poses[q]
                    local err = sqrt((last.tx - want.x) ^ 2 + (last.tz - want.z) ^ 2)
                    if abs(wrap(last.th - P.h1)) <= AC.TAIL_ANG and err <= AC.TAIL_LAT then
                        aligned = true
                        break
                    end
                end
            end
        end
        if lastFit ~= nil then
            lastFit.segs = S.append(S.append({}, segs), { S.line(lastFit.tail) })
        end
        if lastFit == nil or not (aligned or loose) then
            return nil
        end
        segs, endTool = lastFit.segs, lastFit.endTool
    elseif not fits(P, X, startTool, endTool) then
        return nil
    end
    return {
        kind = "coin-arrondi-large", start = start, segs = segs, startTool = startTool,
        endTool = endTool, corner = Xt, working = true,
        coverRaise = add(toTool(m, T1, P.d0), P.d0, -m.toolLen / 2 - 1),
        coverLower = add(toTool(m, T2, P.d1), P.d1, m.toolLen / 2 + 1),
    }
end

-- boucle 270° au rayon R, outil au travail (forme du catalogue, FPManeuverShapes.cornerLoop)
local function loopShape(P, X, R, toTractor, toTool)
    local S = FPManeuverShapes
    local m, ctx = P.m, P.ctx
    local P1, P2 = toTractor(m, ctx.from, P.d0), toTractor(m, ctx.to, P.d1)
    local segs, start, stop = S.cornerLoop(P1, P.d0, P2, P.d1, R, P.entry)
    if segs == nil then
        return nil
    end
    for _, sg in ipairs(segs) do
        if sg.t == "C" then
            sg.r = R
        end
    end
    local startTool, endTool = toTool(m, start, P.d0), toTool(m, stop, P.d1)
    if not fits(P, X, startTool, endTool) then
        return nil
    end
    return { kind = "boucle-270-travail", start = start, segs = segs, startTool = startTool, endTool = endTool, corner = X, working = true }
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale
-- ------------------------------------------------------------------------------------------------------------
-- P = contexte préparé du catalogue ; list = candidats (complétée) ; X / Xt = coin des lignes de l'outil / du
-- tracteur ; c1 = centre de l'outil au ras du bord en arrivant. Renvoie true si un candidat valide a été ajouté.
function AC.fallback(P, list, X, c1, Xt, evaluate, toTractor, toTool)
    local ctx, m = P.ctx, P.m
    local front = not m.trailed and m.a < 0
    -- 1) coupe devant sur culture : coin récolté en avançant (déjà proposé à l'ensileuse par le catalogue)
    -- (20/11, Lexion champ 76 : arrondi serré en boucle complète, 2 tours pour rejoindre le point) : coin vif
    -- (plus de SHARP_TURN) : le coin en marche arrière est essayé aussi sans culture connue (ctx.free)
    local sharp = abs(turnAngle(P.d0, P.d1)) > AC.SHARP_TURN
    -- (22/11, 1.2.1.5) règle du 21/11 : le coin en trois temps de l'ENSILEUSE n'est jamais réutilisé
    -- pour la moissonneuse (il ne marche pas correctement) ; Lexion champ 56 : coin de la 2e fourrière près de la
    -- maison fait avec lui. Remis seulement si AC.COMBINE_CHOPPER_CORNER = true
    if AC.COMBINE_CHOPPER_CORNER and front and (ctx.free ~= nil or sharp) and not ctx.frontCorner and P.canReverse and FPChopperCorner ~= nil then
        local any = false
        for _, cand in ipairs(FPChopperCorner.candidates(P, X, c1, evaluate, toTractor)) do
            cand.styleOk = true
            list[#list + 1] = cand
            any = any or cand.valid
        end
        if any then
            log("coin auto (%.1f, %.1f) : coin recolte en avancant", X.x, X.z)
            return true
        end
    end
    -- 2) arrondi au plus serré qui passe, outil au travail
    local tries = 0
    if front and abs(m.ox) <= AC.MAX_OX then
        local rho0 = sqrt(P.r * P.r + m.a * m.a)
        local k = 0
        while k * AC.ARC_STEP <= AC.ARC_MAX_EXTRA do
            local rho = rho0 + k * AC.ARC_STEP
            local t = pursuitShape(P, X, rho)
            if t ~= nil then
                tries = tries + 1
                local cand = evaluate(P, t)
                spend(P)
                list[#list + 1] = cand
                if cand.valid then
                    log("coin auto (%.1f, %.1f) : arrondi serre, coupe au rayon %.1f m (%d essai(s))", X.x, X.z, rho, tries)
                    return true
                end
            end
            k = k + 1
        end
    end
    -- (outil traîné : dès le rayon de braquage, l'arc du catalogue n'a pas de ligne d'alignement)
    local k = m.trailed and 0 or 1
    while k * AC.ARC_STEP <= AC.ARC_MAX_EXTRA do
        local R = P.r + k * AC.ARC_STEP
        local t = wideArcShape(P, X, Xt, R, toTractor, toTool)
        if t ~= nil then
            tries = tries + 1
            local cand = evaluate(P, t)
                spend(P)
            list[#list + 1] = cand
            if cand.valid then
                log("coin auto (%.1f, %.1f) : arrondi au rayon %.1f m (%d essai(s))", X.x, X.z, R, tries)
                return true
            end
        end
        k = k + 1
    end
    -- 2 bis) boucle au travail (coin rentrant : tout arrondi coupe le coin hors du champ) : la boucle passe sur la
    -- culture qu'elle récolte, la machine roule sur la bande que son outil récolte
    k = 0
    while k * AC.ARC_STEP <= AC.LOOP_MAX_EXTRA do
        local R = P.r + k * AC.ARC_STEP
        local t = loopShape(P, X, R, toTractor, toTool)
        if t ~= nil then
            tries = tries + 1
            local cand = evaluate(P, t)
                spend(P)
            list[#list + 1] = cand
            if cand.valid then
                log("coin auto (%.1f, %.1f) : boucle au travail au rayon %.1f m", X.x, X.z, R)
                return true
            end
        end
        k = k + 1
    end
    -- 3) outil traîné, côté trop court pour qu'il se réaligne : arrondi au plus serré, outil au travail, qui ne
    -- sort de rien et ne roule sur aucune culture ; seul l'alignement à la reprise manque (il se fait en travaillant)
    if m.trailed then
        k = 0
        while k * AC.ARC_STEP <= AC.ARC_MAX_EXTRA do
            local R = P.r + k * AC.ARC_STEP
            local t = wideArcShape(P, X, Xt, R, toTractor, toTool, true)
            if t ~= nil then
                tries = tries + 1
                local cand = evaluate(P, t)
                spend(P)
                if not cand.valid and cand.violations == AC.MISALIGN_ONLY then
                    cand.valid, cand.invalid = true, false
                    cand.reason = "arrondi au plus serre, outil realigne en travaillant (" .. tostring(cand.reason) .. ")"
                    cand.loose = true
                end
                list[#list + 1] = cand
                if cand.valid then
                    log("coin auto (%.1f, %.1f) : arrondi au plus serre au rayon %.1f m, outil realigne en travaillant", X.x, X.z, R)
                    return true
                end
            end
            k = k + 1
        end
    end
    log("coin auto (%.1f, %.1f) : aucun arrondi ne passe (%d essai(s))", X.x, X.z, tries)
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Plan rangé d'avant (coins « auto » invalides) : recalculé à l'arrivée s'il n'est pas commencé
-- ------------------------------------------------------------------------------------------------------------
function AC.staleStored(key, stored)
    if FPPlanStore == nil or stored == nil or (stored.cornerStyle ~= nil and stored.cornerStyle ~= "auto") then
        return false
    end
    local work = stored.fpWork
    if work ~= nil and type(work.progress) == "table" and next(work.progress) ~= nil then
        return false
    end
    local plan = FPPlanStore.get(key)
    if plan == nil or type(plan.perVehicle) ~= "table" then
        return false
    end
    for id, pv in pairs(plan.perVehicle) do
        for i, w in ipairs(pv.waypoints or {}) do
            if w.invalid and type(w.maneuver) == "string" and (string.sub(w.maneuver, 1, 4) == "coin" or w.maneuver == "boucle-270") then
                log("plan range « %s » : coin invalide (%s, point %d de %s), pas commence : recalcule", tostring(key), w.maneuver, i, tostring(id))
                return true
            end
        end
    end
    return false
end

return AC
