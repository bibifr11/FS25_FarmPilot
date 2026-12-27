-- [morceau] Vine : demi-tours de vigne en éventail. Suite de FieldPlanManeuverCatalog.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanManeuverCatalog -- [morceau]
local M, S, K, dot, left, toTractor = fpp.M, fpp.S, fpp.K, fpp.dot, fpp.left, fpp.toTractor -- [morceau]
local evaluate0, starFrameOver = fpp.evaluate0, fpp.starFrameOver -- [morceau]
local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min -- [morceau]
local atan2 = math.atan2 -- [morceau]
local PI = math.pi -- [morceau]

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
fpp.vfShapes = vfShapes -- [morceau]
