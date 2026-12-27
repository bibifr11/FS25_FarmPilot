-- [morceau] Corners : coins. Suite de FieldPlanManeuverCatalog.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanManeuverCatalog -- [morceau]
local M, S, K, C, add, left = fpp.M, fpp.S, fpp.K, fpp.C, fpp.add, fpp.left -- [morceau]
local toTractor, evaluate, reach, rootLower, rootShapes0, rootShapes = fpp.toTractor, fpp.evaluate, fpp.reach, fpp.rootLower, fpp.rootShapes0, fpp.rootShapes -- [morceau]
local coinSearch1 = fpp.coinSearch1 -- [morceau]
local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min -- [morceau]

local function toTool(m, p, d)
    return { x = p.x - m.a * d.x + m.ox * d.z, z = p.z - m.a * d.z - m.ox * d.x }
end
M.ROOT_LATE_EXTRA = 6.0 -- [FP arracheuse-coin-debord] m : reprise décalée au plus d'autant quand la machine n'y tient pas
M.ROOT_LATE_STEP = 1.5
-- [FP angle-par-dehors] essais, dans l'ordre : distance du virage au sommet (largeurs d'outil), penché (degrés, voir
-- S.cornerOuter : toujours négatif, le ventre du virage est du côté d'où vient la machine, puis elle revient dans
-- l'alignement de l'autre côté), rayon de l'écart et du retour (en rayons de braquage), part de l'avance d'alignement ;
-- le plus doux d'abord, le plus court ensuite ; très grand rayon : outil étroit au ras du bord
M.OUTER_TRIES = { { 0, -10, 1.5, 0.8 }, { 0, -20, 1.5, 0.8 }, { 0, -20, 1.5, 0.6 }, { 0, -20, 2, 0.6 },
    { 0, -30, 1.5, 0.6 }, { 0, -30, 2, 0.6 }, { 0, -35, 1.5, 0.6 }, { 0, -35, 2, 0.6 }, { 0, -40, 1.5, 0.6 },
    { 0, -30, 1, 0.6 }, { 0, -40, 1, 0.6 }, { 0, -10, 10 }, { 0, -20, 10 } }
M.ROOT_SEARCH_ROOM = 1.5 -- m récoltés hors du tour + bordure permise : en dessous (1er tour en mode strict), pas de recherche pas à pas

-- [FP-DEBUT arracheuse-coin-recherche] coin d'arracheuse cherché pas à pas (défini plus bas, après l'étoile)
local coinSearch
-- [FP-FIN arracheuse-coin-recherche]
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
    -- [FP-DEBUT plan-coin-rentrant] (18/12, champ 56) coin rentrant : devant le coin et derrière la passe suivante,
    -- c'est l'intérieur du champ, pas un bord ; l'outil s'arrête au coin (les deux bandes s'y recouvrent déjà) et la
    -- passe suivante reprend au coin (prolongés jusqu'au bord d'en face, ils traversaient le champ sur 50 m)
    if ctx.cornerConcave then
        c1 = { x = ctx.from.x, z = ctx.from.z }
        c2 = { x = ctx.to.x, z = ctx.to.z }
    end
    -- [FP-FIN plan-coin-rentrant]
    local P1, P2 = toTractor(m, c1, P.d0), toTractor(m, c2, P.d1)
    -- [FP-DEBUT angle-par-dehors] angle rentrant : recul, virage par l'extérieur (ventre au début), recul jusqu'à
    -- l'angle ; la grande boucle dans le champ seulement si aucun essai ne tient (côté trop court pour reculer)
    if ctx.outerCorner and ctx.cornerConcave and P.canReverse and S.cornerOuter ~= nil then
        local why = nil
        for _, o in ipairs(M.OUTER_TRIES) do
            local osegs, w = S.cornerOuter(P1, P.d0, P2, P.d1, P.r, o[1] * m.width, math.rad(o[2]), o[3] * P.r, m.trailed and m.align * (o[4] or 1) or 0)
            if osegs == nil then
                why = why or w
            else
                local cand = evaluate(P, { kind = "angle-par-dehors", start = P1, segs = osegs, startTool = c1, endTool = c2, corner = X })
                if cand.valid and cand.rowConflict ~= nil then
                    cand.valid, cand.reason = false, "recul plus long que le côté"
                end
                list[#list + 1] = cand
                if cand.valid then
                    return true
                end
                why = cand.reason or why
            end
        end
        M.log("angle rentrant : virage par l'exterieur impossible (%s), grande boucle", tostring(why))
    end
    -- [FP-FIN angle-par-dehors]
    local square = {}
    local segs = S.cornerSquare(P1, P.d0, P2, P.d1, Xt, P.r, P.entry, m.align, 0)
    square[#square + 1] = { kind = "coin-carre", start = P1, segs = segs, startTool = c1, endTool = c2, corner = X }
    local lsegs, lstart, lstop = S.cornerLoop(P1, P.d0, P2, P.d1, P.r, P.entry)
    -- [FP arracheuse-coin-sans-boucle] arracheuse, coin recalculé sur place à faible déviation : pas de boucle
    local devC = abs(K.wrap(P.h1 - P.h0))
    if lsegs ~= nil and ctx.rootTurn == true and ctx.liveTurn == true and devC < M.ROOT_LOOP_MIN then
        lsegs, lstop = nil, string.format("arracheuse, coin de %.0f deg seulement", math.deg(devC))
    end
    if lsegs ~= nil then
        square[#square + 1] = { kind = "boucle-270", start = lstart, segs = lsegs, startTool = toTool(m, lstart, P.d0),
            endTool = toTool(m, lstop, P.d1), corner = X }
    else
        M.log("coin : boucle 270 ecartee (%s)", tostring(lstop))
    end
    -- [FP-DEBUT arracheuse-coin-recul] arracheuse (coupe devant, peut reculer) : coin fini en avançant coupe baissée,
    -- recul braqué vers l'extérieur, entrée droite dans la passe suivante ; au rayon du plan puis au rayon de
    -- braquage sans la marge quand la place manque (1er tour contre la bordure)
    if ctx.rootCorner and m.a < 0 and not m.trailed and P.canReverse and S.cornerBack ~= nil then
        local rTight = FPPlanHeadlands ~= nil and FPPlanHeadlands.tightRadius ~= nil and FPPlanHeadlands.tightRadius(P.r) or nil
        if rTight ~= nil and rTight > P.r - 0.05 then
            rTight = nil
        end
        for _, rr in ipairs({ false, rTight or false }) do
            local bsegs = S.cornerBack(P1, P.d0, P2, P.d1, P.r, P.entry, rr or nil)
            if bsegs ~= nil then
                square[#square + 1] = { kind = "coin-recul", start = P1, segs = bsegs, startTool = c1, endTool = c2, corner = X, workFwd = true }
            end
        end
    end
    -- [FP-FIN arracheuse-coin-recul]
    -- famille « arrondie » : l'outil reste au travail sur un arc au rayon
    local round = {}
    local A1, A2 = toTractor(m, ctx.from, P.d0), toTractor(m, ctx.to, P.d1)
    local asegs, start, stop2, T1, T2 = S.cornerArc(A1, P.d0, A2, P.d1, Xt, P.r)
    -- surface : avant l'arc et après lui, les passes sont couvertes ; on ne mesure qu'autour de l'arc
    round[#round + 1] = { kind = "coin-arrondi", start = start, segs = asegs, startTool = toTool(m, start, P.d0),
        endTool = toTool(m, stop2, P.d1), corner = X, working = true,
        zoneTo = (ctx.rootCorner and m.a < 0) and c2 or nil, -- [FP arracheuse-coin-recul] passe suivante comptée depuis le coin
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
    -- [FP-DEBUT arracheuse-coin-formes]
    if not anyValid and ctx.rootCorner and m.a < 0 and not m.trailed and P.canReverse and main == square and S.cornerClose ~= nil then
        anyValid = rootShapes(P, list, P1, P2, c1, c2, X)
    end
    -- [FP-FIN arracheuse-coin-formes]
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
    -- [FP-DEBUT plan-coin-rentrant-fond] (18/12, champ 56) arracheuse, coin rentrant : l'arrondi laisse un triangle
    -- debout au fond du coin ; essayé seulement après le coin droit roues sur la culture du tour suivant (plus bas)
    local deferOther = not anyValid and ctx.cornerConcave and ctx.rootCorner and m.a < 0 and not m.trailed and P.canReverse
        and main == square or false
    -- [FP-FIN plan-coin-rentrant-fond]
    if not anyValid and not deferOther then
        -- le style demandé ne passe pas : on propose l'autre famille, signalée
        for _, t in ipairs(other) do
            t.note = "style " .. style .. " impossible"
            t.styleOk = false
            local cand = evaluate(P, t)
            list[#list + 1] = cand
        end
    end
    -- [FP-DEBUT arracheuse-coin-recherche] arracheuse (coupe devant, peut reculer) : aucun candidat valide (pas même
    -- l'autre famille), coin cherché pas à pas en dernier recours ; gardé seulement s'il passe le contrôle
    if ctx.rootCorner and m.a < 0 and not m.trailed and P.canReverse and coinSearch ~= nil then
        local okAny = false
        for _, c in ipairs(list) do
            -- [FP arracheuse-coin-poche] un arrondi au travail de l'autre style ne compte pas : l'outil devant sort
            -- de la passe suivante en fin d'arc et laisse une bande debout ; la recherche passe avant lui
            if c.valid and not (c.styleOk == false and c.working) then
                okAny = true
                break
            end
        end
        if not okAny then
            -- [FP arracheuse-coin-reprise] d'abord jusqu'au point de baisse le plus loin (rootLower), puis jusqu'à c2 ;
            -- pas de recherche quand rien n'est récolté hors du tour et que la bordure est interdite (1er tour en mode
            -- strict : aucun chemin sans rouler sur la culture ou sortir du champ, la machine fait 10 m de long)
            local fi = C.index(ctx.field)
            local dd = C.distIdx(fi, X.x, X.z, 50)
            local sd = (P.d0.x * P.d1.z - P.d0.z * P.d1.x) >= 0 and 1 or -1
            local band = 0
            for _, l in ipairs({ left(P.d0), left(P.d1) }) do
                -- 1 m hors du champ, côté extérieur de chaque côté du coin
                local qx, qz = X.x - sd * l.x * (dd + 1), X.z - sd * l.z * (dd + 1)
                if not C.inside(ctx.field, qx, qz) and C.outsideOk(ctx, qx, qz, fi) then
                    band = ctx.outsideBand or C.OUTSIDE_BAND
                end
            end
            local room = dd - m.width / 2 + band
            local far = rootLower(P, c1, c2)
            local c, n, why
            if room < M.ROOT_SEARCH_ROOM then
                why = string.format("place %.1f m", room)
            else
                if far ~= nil and far > M.ROOT_LOWER_STEP then
                    c, n, why = coinSearch(P, X, c1, add(c2, P.d1, far), c2)
                end
                if c == nil or not c.valid then
                    c, n, why = coinSearch(P, X, c1, c2)
                end
            end
            if c ~= nil and c.valid then
                list[#list + 1] = c
            end
            if c ~= nil and c.valid then
                M.log("coin (arracheuse) (%.1f, %.1f) : recherche trouvee, %d rebroussement(s), %d etats", ctx.from.x, ctx.from.z,
                    c.cusps or 0, n or 0)
            else
                M.log("coin (arracheuse) (%.1f, %.1f) : recherche sans chemin (%s%s, %d etats)", ctx.from.x, ctx.from.z,
                    tostring(why), c ~= nil and (" ; plus proche : " .. tostring(c.reason)) or "", n or 0)
            end
        end
    end
    -- [FP-FIN arracheuse-coin-recherche]
    -- [FP-DEBUT arracheuse-coin-debord] arracheuse, toujours aucun chemin (1er tour contre une bordure refusée : champ
    -- voisin collé ; tracteur 9 m derrière la coupe) : reprise de la passe suivante un peu plus loin que le début de la
    -- culture, d'abord en K puis pas à pas ; le bout sauté reste debout (au plus M.ROOT_LATE_EXTRA m sur une largeur) ;
    -- jamais hors de la bordure
    if ctx.rootCorner and m.a < 0 and not m.trailed and P.canReverse then
        local found = nil
        for _, c in ipairs(list) do
            if c.valid then
                found = c
                break
            end
        end
        local searched = found == nil
        local far = rootLower(P, c1, c2) or 0
        local whys = {}
        local ex = 0
        -- 1) sans culture, reprise plus loin ; 2) dernier recours : mêmes essais, roues permises sur la culture des
        -- tours suivants (ctx.cropLast, jamais hors du champ ni sur le champ voisin), reprise au début de la culture d'abord
        -- [FP plan-coin-rentrant-fond] coin rentrant : roues sur la culture d'abord (coin fini jusqu'au fond), reprise
        -- plus loin ensuite (bout de passe laissé debout)
        for _, phase in ipairs(deferOther and { 2, 1 } or { 1, 2 }) do
            if found ~= nil then
                break
            end
            ctx.cropLast = phase == 2 or nil
            ctx.lateSearch = true
            ex = phase == 1 and M.ROOT_LATE_STEP or 0
            local spent = 0
            if phase == 2 then
                for _, t in ipairs(main) do
                    local cand = evaluate(P, t)
                    list[#list + 1] = cand
                    if cand.valid and found == nil then
                        found = cand
                    end
                end
            end
            while found == nil and ex <= M.ROOT_LATE_EXTRA + 1e-6 and spent < M.COIN.LATE_PHASE_NODES do
                local c2f = add(c2, P.d1, far + ex)
                if main == square and S.cornerClose ~= nil then
                    local n0 = #list
                    if rootShapes0(P, list, P1, toTractor(m, c2f, P.d1), c1, c2f, X, c2) then
                        for q = n0 + 1, #list do
                            if list[q].valid then
                                found = list[q]
                                break
                            end
                        end
                    end
                end
                if found == nil and coinSearch ~= nil then
                    local c, nn, why = coinSearch(P, X, c1, c2f, c2)
                    spent = spent + (nn or 0)
                    if c ~= nil and c.valid then
                        list[#list + 1] = c
                        found = c
                    else
                        whys[#whys + 1] = string.format("%s+%.1f m : %s (%d etats)", phase == 2 and "culture " or "", far + ex,
                            tostring(why), nn or 0)
                    end
                end
                ex = ex + M.ROOT_LATE_STEP
            end
        end
        local crop = ctx.cropLast == true
        ctx.cropLast = nil
        ctx.lateSearch = nil
        -- [FP-DEBUT plan-coin-rentrant-fond] coin rentrant sans coin droit même roues sur la culture : l'arrondi, signalé
        if found == nil and deferOther then
            for _, t in ipairs(other) do
                t.note = "style " .. style .. " impossible"
                t.styleOk = false
                list[#list + 1] = evaluate(P, t)
            end
        end
        -- [FP-FIN plan-coin-rentrant-fond]
        if searched then
            if found ~= nil and crop then
                found.note = "roues sur la culture du tour suivant (dernier recours)"
                M.log("coin (arracheuse) (%.1f, %.1f) : %s, roues sur la culture du tour suivant (dernier recours)",
                    ctx.from.x, ctx.from.z, tostring(found.kind))
            elseif found ~= nil then
                M.log("coin (arracheuse) (%.1f, %.1f) : %s, reprise %.1f m apres le debut de la culture", ctx.from.x,
                    ctx.from.z, tostring(found.kind), ex - M.ROOT_LATE_STEP)
            else
                M.log("coin (arracheuse) (%.1f, %.1f) : reprise plus loin sans chemin : %s", ctx.from.x, ctx.from.z,
                    table.concat(whys, " ; "))
            end
        end
    end
    -- [FP-FIN arracheuse-coin-debord]
    return true
end

coinSearch = function(P, X, c1, c2, zc)
    local ctx = P.ctx
    if FPPlan == nil or FPPlan.rp == nil then
        return coinSearch1(P, X, c1, c2, zc)
    end
    local ok, c, n, why = FPPlan.memoCall(string.format("coinrec|%.2f|%.2f|%.2f|%.2f|%.3f|%.3f|%.2f|%.2f", ctx.from.x, ctx.from.z, ctx.to.x,
        ctx.to.z, P.h0, P.h1, c2.x, c2.z) .. (ctx.cropLast and "|c" or "") .. (ctx.lateSearch and "|l" or ""),
        false, coinSearch1, P, X, c1, c2, zc)
    if not ok then
        error(c, 0)
    end
    return c, n, why
end
-- [FP-FIN arracheuse-coin-recherche]
fpp.corners = corners -- [morceau]
