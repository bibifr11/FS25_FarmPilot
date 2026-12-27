-- [morceau] Blocks : blocs de rangs. Suite de FieldPlanVines.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanVines -- [morceau]
local V, log = fpp.V, fpp.log -- [morceau]

-- largeur des allées entre blocs (journal) : plus courte et plus longue
local function gapsOf(vine)
    local lo, hi = math.huge, 0
    for _, r in ipairs(vine.rows) do
        local p = r.pieces
        for k = 2, #(p or {}) do
            local g = p[k].u1 - p[k - 1].u2
            lo, hi = math.min(lo, g), math.max(hi, g)
        end
    end
    return lo, hi
end

function V.blocks(vine, width, radius, boundary, back, obstacleAt)
    local subs = V.split(vine)
    if #subs <= 1 then
        return V.blockOne(subs[1] or vine, width, radius, boundary, back, obstacleAt)
    end
    local lo, hi = gapsOf(vine)
    log("vigne : %d blocs séparés par une allée de %.1f à %.1f m (blocs si %.0f m au moins), chaque bloc fini avant le suivant", #subs, lo, hi, V.BLOCK_GAP)
    local blocks, lanes = {}, {}
    for bi, sv in ipairs(subs) do
        if #sv.rows >= 1 then
            sv.spacing = sv.spacing or vine.spacing
            local b, why, l = V.blockOne(sv, width, radius, boundary, back, obstacleAt)
            if b == nil then
                return nil, why
            end
            for _, bk in ipairs(b) do
                bk.index = #blocks + 1
                blocks[#blocks + 1] = bk
            end
            for _, ln in ipairs(l or {}) do
                lanes[#lanes + 1] = ln
            end
            log("vigne : bloc %d, %d rang(s), %d couloir(s)", bi, #sv.rows, #(l or {}))
        end
    end
    table.sort(lanes, function(a, c) if math.abs(a.v - c.v) > 0.01 then return a.v < c.v end return a.u1 < c.u1 end)
    return blocks, nil, lanes
end

function V.blockOne(vine, width, radius, boundary, back, obstacleAt)
    V.endStats = {}
    local lanes, why = V.lanes(vine, width, boundary, back, radius, obstacleAt)
    if #V.endStats > 0 then
        local by, minFree = {}, math.huge
        for _, st in ipairs(V.endStats) do
            by[st.what] = (by[st.what] or 0) + 1
            minFree = math.min(minFree, st.free)
        end
        local parts = {}
        for w, n in pairs(by) do
            parts[#parts + 1] = string.format("%s %d", w, n)
        end
        table.sort(parts)
        log("vigne : %d bout(s) de couloir raccourci(s) avant un obstacle (%s), place libre la plus courte %.0f m au-delà du bout des rangs",
            #V.endStats, table.concat(parts, ", "), minFree)
    end
    if lanes == nil then
        return nil, why
    end
    -- (02/12) traitement large (au moins WIDE_TWO écarts) : un couloir sur deux (couloirs entre les rangs 1-2, 3-4…,
    -- plus le dernier si le nombre de rangs est impair), aucun couloir hors de la vigne
    local every = 1
    if vine.wide and not vine.straddle and (tonumber(width) or 0) >= V.WIDE_TWO * vine.spacing then
        every = 2
        local inner = {}
        for _, l in ipairs(lanes) do
            if l.v > vine.rows[1].v and l.v < vine.rows[#vine.rows].v then
                inner[#inner + 1] = l
            end
        end
        -- (03/12, vigne 249, WinAir 9,5 m : bras dans les deux couloirs voisins, passages un couloir sur deux) outil qui
        -- couvre N >= 3 couloirs (son couloir + les voisins) : un passage tous les N couloirs, le premier au milieu de
        -- ses N couloirs, le dernier couloir toujours couvert
        every = math.max(2, math.floor((tonumber(width) or 0) / (V.WIDE_LANE_K * vine.spacing)))
        local kept = {}
        if every == 2 then
            for i = 1, #inner, 2 do
                kept[#kept + 1] = inner[i]
            end
            if #inner > 0 and #inner % 2 == 0 then
                kept[#kept + 1] = inner[#inner] -- nombre de rangs impair : le dernier rang avec le dernier couloir
            end
        else
            local h = math.floor((every - 1) / 2)
            local last = 0
            for i = math.min(1 + h, #inner), #inner, every do
                kept[#kept + 1] = inner[i]
                last = i
            end
            if last > 0 and last + h < #inner then
                kept[#kept + 1] = inner[math.max(last + 1, #inner - h)]
            end
        end
        log("vigne : traitement de %.1f m : un passage tous les %d couloirs (%d sur %d)", width, every, #kept, #lanes)
        lanes = kept
    end
    -- (02/12) prétailleuse (vine.side) : un passage par RANG ; chaque rang garde ses deux couloirs (v et alt), le sens
    -- de passage choisit celui qui met le rang du côté de l'outil (FieldPlanOrder.traverse) ; ligne du tracteur à
    -- V.SIDE_REACH du rang (pas au milieu du couloir : les brosses n'atteignaient pas le rang)
    local sideRows = nil
    if V.SIDE_ONE_PASS and vine.side ~= nil and not vine.straddle and every == 1 then
        sideRows = {}
        local half, tol = vine.spacing / 2, V.SIDE_LANE * vine.spacing
        local function laneAt(v)
            local best, bd = nil, tol
            for i, l in ipairs(lanes) do
                local d = math.abs(l.v - v)
                if d <= bd then
                    best, bd = i, d
                end
            end
            return best
        end
        local alone = 0
        for _, r in ipairs(vine.rows) do
            local a, b = laneAt(r.v - half), laneAt(r.v + half)
            if a ~= nil or b ~= nil then
                local la, lb = lanes[a or b], b ~= nil and a ~= nil and lanes[b] or nil
                local reach = math.min(V.SIDE_REACH, half)
                local function toward(lv)
                    return r.v + (lv >= r.v and reach or -reach)
                end
                local e = { v = toward(la.v), u1 = la.u1, u2 = la.u2, lane = a or b, row = r.v, side = vine.side }
                if lb ~= nil then
                    e.alt = { v = toward(lb.v), u1 = lb.u1, u2 = lb.u2, lane = b }
                else
                    alone = alone + 1
                end
                sideRows[#sideRows + 1] = e
            end
        end
        log("vigne : prétailleuse à %s : un passage par rang (%d rangs, %d sans couloir de l'autre côté), tracteur à %.2f m du rang",
            vine.side == "right" and "droite" or "gauche", #sideRows, alone, math.min(V.SIDE_REACH, half))
    end
    local step = math.max(0.5, vine.spacing * every)
    -- saut : assez de couloirs pour un demi-tour en avant (2 rayons), moitié - 1 au moins
    local skip = math.max(1, math.min(vine.trailed and V.SKIP_MAX_TRAILED or V.SKIP_MAX, math.ceil(2 * radius / step) + 1))
    if vine.straddle then
        -- (02/12) vendangeuse : 3 rangs si le demi-tour en avant y tient (2 rayons), sinon 6
        skip = V.STRADDLE_SKIPS[#V.STRADDLE_SKIPS]
        for _, k in ipairs(V.STRADDLE_SKIPS) do
            if k * step >= 2 * radius then
                skip = k
                break
            end
        end
    end
    local loose = vine.trailed and not vine.straddle or nil
    if loose then
        -- (02/12) outil traîné : demi-tour en avant, saut le plus court = 2 rayons (au plus SKIP_MAX_TRAILED)
        skip = math.max(1, math.min(V.SKIP_MAX_TRAILED, math.ceil(2 * radius / step)))
        -- (03/12, vigne 249, Rex + WinAir : demi-tour fait à la main vers le passage voisin, 3 couloirs plus loin :
        -- arc en avant, recul court dans la fourrière, avant dans le couloir) traitement qui couvre 3 couloirs ou plus :
        -- passage voisin, jamais 3 passages plus loin (27 m)
        if every >= 3 then
            skip = 1
        end
    end
    local seq = vine.rearY or (loose and every >= 3)
    -- (05/12) pulvé traîné qui passe dans chaque couloir (Mercury) : rotation à ROTATION rangs
    local rotation = loose and every == 1 and sideRows == nil and not vine.rearY
    local order
    local vineEntries = nil -- [FP Vigne-ordre-unique] entrées permises du bloc (ordre unique), nil = toutes
    if rotation then
        order = V.rotationOrder(#lanes)
        local jumps = {}
        for k = 2, #order do
            jumps[#jumps + 1] = math.abs(order[k] - order[k - 1])
        end
        log("vigne : rotation à %d rangs, %d couloirs, ordre %s, sauts %s", V.ROTATION, #order,
            table.concat(order, ","), table.concat(jumps, ","))
    else
        order = V.order(sideRows ~= nil and #sideRows or #lanes, skip, loose)
    end
    -- (05/12, vigne 249 : 9 longs couloirs et 5 courts, passes des deux longueurs mêlées : deux passages de 70 m à travers
    -- la vigne, refusés) couloirs de longueurs différentes (bouts à plus de LEN_GROUP m) : chaque groupe de couloirs
    -- voisins de même longueur fini avant le suivant (remontée par un couloir déjà fait entre deux, FPPlanOrder.vineVia)
    if not seq and sideRows == nil and not vine.straddle and #lanes > 2 then
        local groups, cur = {}, { 1 }
        for i = 2, #lanes do
            local a, b = lanes[i - 1], lanes[i]
            if math.abs(a.u1 - b.u1) > V.LEN_GROUP or math.abs(a.u2 - b.u2) > V.LEN_GROUP then
                groups[#groups + 1] = cur
                cur = {}
            end
            cur[#cur + 1] = i
        end
        groups[#groups + 1] = cur
-- [FP-DEBUT Vigne-ordre-unique]
        local mixOrder, mixJumps = nil, nil
        if #groups > 1 and rotation then
            mixOrder, vineEntries, mixJumps = V.rotationMixed(lanes)
            if mixOrder ~= nil then
                log("vigne : %d groupes de couloirs de longueurs différentes : un seul ordre %s, sauts %s (passages par le bout commun)",
                    #groups, table.concat(mixOrder, ","), table.concat(mixJumps, ","))
                order = mixOrder
            else
                vineEntries = nil
                log("vigne : %d groupes de couloirs : aucun ordre unique à sauts de 3 à 5, chaque groupe fini avant le suivant", #groups)
            end
        end
        if #groups > 1 and mixOrder == nil then
-- [FP-FIN Vigne-ordre-unique]
            order = {}
            for gi, g in ipairs(groups) do
                local og = rotation and V.rotationOrder(#g) or V.order(#g, skip, loose)
                -- groupe suivi d'un autre : fini sur son couloir voisin du groupe suivant (passage court entre les deux)
                if gi < #groups and #g >= 4 and not rotation then
                    og = { 1 }
                    for _, k in ipairs(V.orderCore(#g - 2, skip, true, loose)) do
                        og[#og + 1] = k + 1
                    end
                    og[#og + 1] = #g
                end
                for _, k in ipairs(og) do
                    order[#order + 1] = g[k]
                end
            end
            log("vigne : %d groupes de couloirs de longueurs différentes, chacun fini avant le suivant", #groups)
        end
    end
    if seq and sideRows == nil and not vine.straddle then
        -- outil porté derrière qui peut reculer : couloir voisin, demi-tour en 3 temps au bout des rangs ; traitement
        -- traîné qui couvre 3 couloirs ou plus : passage voisin
        order = {}
        for i = 1, #lanes do
            order[i] = i
        end
    end
    local rows = {}
    for k, i in ipairs(order) do
        local l = sideRows ~= nil and sideRows[i] or lanes[i]
        rows[k] = { v = l.v, u1 = l.u1, u2 = l.u2, raw1 = l.u1, raw2 = l.u2, sin1 = 1, sin2 = 1, lane = sideRows ~= nil and l.lane or i,
            row = l.row, side = l.side, alt = l.alt }
    end
    local jump = math.huge
    for k = 2, #order do
        jump = math.min(jump, math.abs(order[k] - order[k - 1]))
    end
    log("vigne : %d rangs espacés de %.1f m, %d couloir(s), demi-tours vers un couloir à %s couloir(s) au moins (rayon %.1f m)", #vine.rows,
        vine.spacing, #lanes, #order > 1 and tostring(jump) or "-", radius)
    if #rows == 0 then
        return {}, nil, lanes
    end
    return { { rows = rows, index = 1, vine = true, vineEntries = vineEntries } }, nil, lanes -- [FP Vigne-ordre-unique] vineEntries
end
