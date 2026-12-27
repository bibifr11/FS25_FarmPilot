-- [morceau] Turns : demi-tours en U, décalages de côté, formes de l'arracheuse. Suite de FieldPlanManeuverCatalog.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanManeuverCatalog -- [morceau]
local M, S, K, C, add, dot = fpp.M, fpp.S, fpp.K, fpp.C, fpp.add, fpp.dot -- [morceau]
local left, toTractor, evaluate = fpp.left, fpp.toTractor, fpp.evaluate -- [morceau]
local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min -- [morceau]
local PI = math.pi -- [morceau]

M.SIDE_LEAD_STEP = 0.5 -- (03/12) m : prétailleuse, virage repoussé par pas après la passe finie
M.SIDE_LEAD_TRIES = 16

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
            endTool = { x = ctx.to.x, z = ctx.to.z }, frame = frame,
            quick = slide and ctx.free == nil }) -- slide : essais refusés jamais gardés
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

-- [FP-DEBUT angles-toutes-machines] ligne suivante dans le même sens, décalée sur le côté (bout de liaison à côté du
-- rang) : recul droit s'il manque de la place, puis S vers la ligne ; manœuvre calculée sur place seulement
M.SHIFT_ANGLES = { math.rad(20), math.rad(35), math.rad(50) }
M.SHIFT_BACK_MAX = 25   -- m de recul droit au plus
M.SHIFT_SIDE_MAX = 25   -- m de côté au plus

local function sideShift(P, list)
    local ctx, m, r = P.ctx, P.m, P.r
    local Sx = toTractor(m, ctx.from, P.d0)
    local Ex = toTractor(m, ctx.to, P.d1)
    local rel = { x = Ex.x - Sx.x, z = Ex.z - Sx.z }
    local eu, ev = dot(rel, P.d0), dot(rel, left(P.d0))
    if abs(ev) > M.SHIFT_SIDE_MAX then
        return
    end
    local side = ev >= 0 and 1 or -1
    local dh = side * K.wrap(P.h1 - P.h0) -- + : la ligne tourne du côté où on va
    local angles = {}
    if abs(ev) < 2 * r then
        angles[1] = math.acos(max(-1, 1 - abs(ev) / (2 * r))) + max(0, dh) -- deux arcs, sans ligne droite entre eux
    end
    for _, a in ipairs(M.SHIFT_ANGLES) do
        angles[#angles + 1] = a
    end
    for _, a in ipairs(angles) do
        local a2 = a - dh
        if a > 0.01 and a2 > 0.01 and a < PI / 2 then
            local arcs = { S.arc(side, a), S.line(0), S.arc(-side, a2) }
            local x0, z0 = S.endPose(0, 0, 0, arcs, r)
            local len = (abs(ev) - side * z0) / math.sin(a)
            if len > -0.02 then
                len = max(0, len)
                arcs[2] = S.line(len)
                local b = eu - P.entry - (x0 + len * math.cos(a))
                if b >= 0 or (P.canReverse and -b <= M.SHIFT_BACK_MAX) then
                    local c = evaluate(P, { kind = b < 0 and "decalage-recul" or "decalage", start = Sx,
                        segs = { S.line(b), arcs[1], arcs[2], arcs[3], S.line(P.entry) }, startTool = { x = ctx.from.x, z = ctx.from.z },
                        endTool = { x = ctx.to.x, z = ctx.to.z }, frame = { sx = Sx.x, sz = Sx.z, ux = P.d0.x, uz = P.d0.z } })
                    list[#list + 1] = c
                end
            end
        end
    end
end
-- [FP-FIN angles-toutes-machines]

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

-- [FP-DEBUT arracheuse-coin-formes] arracheuse (coupe devant, peut reculer), coin de fourrière sans candidat
-- valide : formes à plusieurs rebroussements, outil levé dès le coin (c1) et baissé au début de la passe suivante
-- (c2), fermées exactement sur l'axe de la passe suivante (S.cornerClose). Chaque forme est essayée au rayon du plan
-- puis au rayon sans la marge ; la première valide est gardée. Essais bornés par coin (MAX_EVAL).
-- Formes (virage à gauche ; miroir à droite ; f = part de l'angle du coin, m = droite du milieu en m) :
-- - K : avance braquée vers l'intérieur (f), recul droit (m), recul braqué de l'autre côté jusqu'au cap suivant ;
-- - carre : un seul arc avant au rayon sans marge, la droite d'avant pouvant être un recul (recul d'abord) ;
-- - KO : avance braquée au-delà du cap suivant (+e degrés), recul droit (m), recul braqué du même côté (-e) ;
-- - T3 : trois temps, avance (f1), recul braqué de l'autre côté (f2), avance (reste) ; T3R : recul, avance, recul ;
-- - KR : recul braqué vers l'extérieur d'abord (f), avance droite (m), avance braquée vers l'intérieur ;
-- - DR : deux reculs braqués vers l'extérieur séparés par une avance droite (m), le coin-recul sans sa longue
--   avance au-delà du coin.
M.ROOT_SHAPES = {
    MAX_EVAL = 30,     -- essais au plus par coin
    FALLBACK_EVAL = 2, -- arrivée imposée refusée (aucune forme ne peut passer) : essais pour le repli le moins mauvais
    S_MIN = -20, S_MAX = 12, B_MAX = 20, -- m : droites d'avant et d'après permises (au-delà, écarté sans contrôle)
    LIST = {
        { "K", 0.6, 0 }, { "K", 0.75, 0 }, { "carre" }, { "K", 0.75, 1.5 }, { "K", 0.75, 3 }, { "KO", 20, 0 },
        { "K", 0.75, 5 }, { "T3", 0.5, 0.25 }, { "T3R", 0.25, 0.5 }, { "KR", 0.25, 0 }, { "KR", 0.25, 1.5 },
        { "KR", 0.4, 0 }, { "KR", 0.4, 3 }, { "KR", 0.5, 3 }, { "DR", 0.5, 5 },
    },
    KIND = { K = "coin-K", carre = "coin-carre-serre", KO = "coin-K-au-dela", T3 = "coin-trois-temps",
        T3R = "coin-trois-temps-recul", KR = "coin-recul-d-abord", DR = "coin-deux-reculs" },
}

-- morceaux du milieu d'une forme (virage à gauche de psi), rayon rr (nil : rayon du plan)
local function rootShapeMid(sh, psi, rr)
    local f, g = sh[2], sh[3]
    if sh[1] == "K" then
        return { S.arc(1, f * psi, false, rr), S.line(-g), S.arc(-1, (1 - f) * psi, true, rr) }
    elseif sh[1] == "carre" then
        return rr ~= nil and { S.arc(1, psi, false, rr) } or nil -- au rayon du plan : déjà le coin carré
    elseif sh[1] == "KO" then
        local e = math.rad(f)
        return { S.arc(1, psi + e, false, rr), S.line(-g), S.arc(1, e, true, rr) }
    elseif sh[1] == "T3" then
        return { S.arc(1, f * psi, false, rr), S.arc(-1, g * psi, true, rr), S.arc(1, (1 - f - g) * psi, false, rr) }
    elseif sh[1] == "T3R" then
        return { S.arc(-1, f * psi, true, rr), S.arc(1, g * psi, false, rr), S.arc(-1, (1 - f - g) * psi, true, rr) }
    elseif sh[1] == "KR" then
        return { S.arc(-1, f * psi, true, rr), S.line(g), S.arc(1, (1 - f) * psi, false, rr) }
    elseif sh[1] == "DR" then
        return { S.arc(-1, f * psi, true, rr), S.line(g), S.arc(-1, (1 - f) * psi, true, rr) }
    end
    return nil
end

-- [FP-DEBUT arracheuse-coin-reprise] point de baisse le plus loin sur la passe suivante : l'arrière de l'outil
-- reste ROOT_LOWER_OVERLAP m dans ce qui est déjà récolté (bande que la passe finie vient de faire jusqu'à c1, tours
-- précédents, hors du tour) ; au-delà, de la culture serait sautée. La manœuvre peut finir là au lieu de c2 (outil au
-- bord du tour) : la machine n'a plus à reculer jusque contre la bordure. Jamais plus loin que la place du côté suivant.
M.ROOT_LOWER_OVERLAP = 1.0
M.ROOT_LOWER_STEP = 0.25
M.ROOT_LOWER_MAX = 15.0
local function rootLower(P, c1, c2)
    local ctx, m = P.ctx, P.m
    local hw, hl = m.width / 2, m.toolLen / 2
    local l0, l1 = left(P.d0), left(P.d1)
    local bounds = ctx.cornerBounds or ctx.field
    local function done(x, z)
        if not C.inside(bounds, x, z) then
            return true
        end
        local rx, rz = x - c1.x, z - c1.z
        return abs(rx * l0.x + rz * l0.z) <= hw and rx * P.d0.x + rz * P.d0.z <= hl
    end
    local sMax = M.ROOT_LOWER_MAX
    local room = ctx.cornerRoom
    if room ~= nil and room.ahead ~= nil then
        sMax = min(sMax, max(0, room.ahead - m.width) - ((c2.x - ctx.to.x) * P.d1.x + (c2.z - ctx.to.z) * P.d1.z))
    end
    local back = hl - M.ROOT_LOWER_OVERLAP
    local best, s = nil, 0
    while s <= sMax do
        local tx, tz = c2.x + s * P.d1.x - back * P.d1.x, c2.z + s * P.d1.z - back * P.d1.z
        for v = -1, 1, 0.5 do
            local k = v * (hw - 0.1)
            if not done(tx + k * l1.x, tz + k * l1.z) then
                return best
            end
        end
        best = s
        s = s + M.ROOT_LOWER_STEP
    end
    return best
end
-- [FP-FIN arracheuse-coin-reprise]

local function rootShapes0(P, list, P1, P2, c1, c2, X, zoneTo)
    local ctx, m, RS = P.ctx, P.m, M.ROOT_SHAPES
    local psi = abs(K.wrap(P.h1 - P.h0))
    local rT = FPPlanHeadlands ~= nil and FPPlanHeadlands.tightRadius ~= nil and FPPlanHeadlands.tightRadius(P.r) or nil
    if rT ~= nil and rT > P.r - 0.05 then
        rT = nil
    end
    -- pose d'arrivée imposée (tracteur au début de la passe suivante) refusée par le même contrôle que les tracés
    -- (pose comptée comme dernière) : aucune forme ne peut passer, seulement quelques essais pour le repli
    local poses = K.simulate(m, { { x = P2.x, z = P2.z, h = P.h1, reverse = false }, { x = P2.x, z = P2.z, h = P.h1, reverse = false } })
    local bad, why = C.sweep(ctx, m, poses, {
        from = { x = c1.x, z = c1.z, dx = P.d0.x, dz = P.d0.z }, to = { x = (zoneTo or c2).x, z = (zoneTo or c2).z, dx = P.d1.x, dz = P.d1.z },
        halfW = m.width / 2, toolLen = m.toolLen, tractorReach = max(0, m.a) + m.tf + C.CORRIDOR_TOL,
    }, nil)
    local maxEval = bad > 0 and RS.FALLBACK_EVAL or RS.MAX_EVAL
    local n, best = 0, nil
    for _, sh in ipairs(RS.LIST) do
        for _, rr in ipairs({ false, rT or false }) do
            if n >= maxEval then
                break
            end
            local mid = rootShapeMid(sh, psi, rr or nil)
            local segs, s, b = nil, 0, 0
            if mid ~= nil then
                segs, s, b = S.cornerClose(P1, P.d0, P2, P.d1, mid, P.r)
            end
            if segs ~= nil and s >= RS.S_MIN and s <= RS.S_MAX and abs(b) <= RS.B_MAX then
                n = n + 1
                local cand = evaluate(P, { kind = RS.KIND[sh[1]], start = P1, segs = segs, startTool = c1, endTool = c2, corner = X, zoneTo = zoneTo })
                if cand.valid then
                    list[#list + 1] = cand
                    M.log("coin-formes : %s %s%s valide (%.1f, %.1f) apres %d essai(s)", sh[1], tostring(sh[2] or ""),
                        rr and " (rayon sans marge)" or "", ctx.from.x, ctx.from.z, n)
                    return true
                elseif best == nil or cand.violations < best.violations then
                    best = cand
                end
            end
        end
    end
    M.log("coin-formes : rien apres %d essai(s) (%.1f, %.1f)%s", n, ctx.from.x, ctx.from.z, bad > 0 and (", arrivee imposee " .. tostring(why)) or "")
    return false, best
end
-- [FP-FIN arracheuse-coin-formes]

-- [FP-DEBUT arracheuse-coin-reprise] formes essayées d'abord jusqu'au point de baisse le plus loin (rootLower), puis
-- jusqu'à c2 ; bande de la passe suivante comptée depuis c2 dans les deux cas
local function rootShapes(P, list, P1, P2, c1, c2, X)
    local m = P.m
    local far = rootLower(P, c1, c2)
    local best = nil
    if far ~= nil and far > M.ROOT_LOWER_STEP then
        local c2f = add(c2, P.d1, far)
        local ok, b = rootShapes0(P, list, P1, toTractor(m, c2f, P.d1), c1, c2f, X, c2)
        if ok then
            return true
        end
        best = b
    end
    local ok, b = rootShapes0(P, list, P1, P2, c1, c2, X, nil)
    if ok then
        return true
    end
    if b ~= nil and (best == nil or b.violations < best.violations) then
        best = b
    end
    if best ~= nil then
        list[#list + 1] = best
    end
    return false
end
-- [FP-FIN arracheuse-coin-reprise]
fpp.uturns, fpp.sideShift, fpp.reach, fpp.rootLower, fpp.rootShapes0, fpp.rootShapes = uturns, sideShift, reach, rootLower, rootShapes0, rootShapes -- [morceau]
