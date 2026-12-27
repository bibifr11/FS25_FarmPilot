-- [morceau] Choose : manœuvres candidates et choix de la meilleure. Suite de FieldPlanManeuverCatalog.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanManeuverCatalog -- [morceau]
local M, S, K, C, starTurn, uturns = fpp.M, fpp.S, fpp.K, fpp.C, fpp.starTurn, fpp.uturns -- [morceau]
local sideShift, corners, vfShapes = fpp.sideShift, fpp.corners, fpp.vfShapes -- [morceau]
local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min -- [morceau]
local atan2 = math.atan2 -- [morceau]
local PI = math.pi -- [morceau]

local function unit(d)
    local l = sqrt(d.x * d.x + d.z * d.z)
    if l < 1e-9 then
        return { x = 1, z = 0 }
    end
    return { x = d.x / l, z = d.z / l }
end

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

function M.candidates(ctx)
    local P = prepare(ctx)
    local list = {}
    -- [FP angles-toutes-machines] même sens : décalage, pas un demi-tour
    if ctx.sideShift and not P.corner and abs(K.wrap(P.h1 - P.h0)) < PI / 2 then
        sideShift(P, list)
    elseif not (P.corner and corners(P, list)) then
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

