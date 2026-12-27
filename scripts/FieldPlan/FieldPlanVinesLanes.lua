-- [morceau] Lanes : couloirs, baisse tardive, décalage de côté. Suite de FieldPlanVines.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanVines -- [morceau]
local V = fpp.V -- [morceau]

-- couloirs d'une vigne pour un outil de largeur `width` : liste de { v, u1, u2 } triée par v ; nil, raison si
-- l'outil ne passe pas
function V.lanes(vine, width, boundary, back, radius, obstacleAt)
    local geo, R = FPPlanGeometry, FPPlanRows
    local f = R.frame(vine.angle)
    local rows = vine.rows
    local need = width + 2 * (V.ROW_HALF + V.SIDE_CLEAR)
    if vine.straddle or vine.wide then
        need = 0 -- (02/12) vendangeuse ; traitement : rampe au-dessus des rangs, tracteur dans le couloir
    end
    if vine.straddle then
        need = 0 -- (02/12) vendangeuse : faite pour l'écart des rangs, roues dans les couloirs (largeur de coupe sans objet)
    end
    local lanes = {}
    local function inside(u, v)
        local x, z = R.toXZ(f, u, v)
        return boundary == nil or geo.inside(boundary, x, z)
    end
    -- dépassement du bout des rangs : arrière de l'outil + END_EXTRA, réduit mètre par mètre tant que le demi-tour
    -- (un rayon devant) ne tient pas dans le contour
    local extra = V.END_EXTRA + math.abs(tonumber(back) or 0)
    -- (04/12, vigne 249 : nez du tracteur contre le muret au bout de la passe, demi-tour impossible) pulvé traîné au-dessus
    -- des rangs : la passe s'arrête au piquet de tête (outil jamais plus loin), le demi-tour recule d'abord dans le couloir
    if vine.wide and vine.trailed then
        extra = 0
    end
    local ahead = tonumber(radius) or 0
    -- (01/12, vigne 249 : muret au bout ouest, poteaux au bout est, demi-tours tous invalides et tracteur arrêté contre
    -- le muret) place libre au-delà du bout des rangs, mètre par mètre : contour, obstacle sondé dans l'axe du couloir
    -- (poteau, muret, arbre), rang d'une autre vigne ; la ligne s'arrête un rayon avant cette limite
    local others = {}
    for _, r in ipairs(vine.others or {}) do
        local fo = R.frame(r.angle)
        local ax, az = R.toXZ(fo, r.u1, r.v)
        local bx, bz = R.toXZ(fo, r.u2, r.v)
        others[#others + 1] = { ax = ax, az = az, bx = bx, bz = bz }
    end
    local function nearOther(x, z)
        for _, o in ipairs(others) do
            local dx, dz = o.bx - o.ax, o.bz - o.az
            local l2 = dx * dx + dz * dz
            local t = l2 > 0 and math.max(0, math.min(1, ((x - o.ax) * dx + (z - o.az) * dz) / l2)) or 0
            local px, pz = o.ax + dx * t, o.az + dz * t
            if (px - x) ^ 2 + (pz - z) ^ 2 < V.OTHER_CLEAR * V.OTHER_CLEAR then
                return true
            end
        end
        return false
    end
    V.endStats = V.endStats or {}
    local function reach(u, dir, v)
        local free, what = extra + ahead, nil
        for s = 1, math.ceil(extra + ahead) do
            local x, z = R.toXZ(f, u + dir * s, v)
            if not inside(u + dir * s, v) then
                free, what = s - 1, nil
                break
            end
            if nearOther(x, z) then
                free, what = s - 1, "rang d'une autre vigne"
                break
            end
            if obstacleAt ~= nil then
                local okO, name = pcall(obstacleAt, x, z, V.END_PROBE_HALF)
                if okO and name ~= nil then
                    free, what = s - 1, tostring(name)
                    break
                end
            end
        end
        -- l'outil sort toujours du rang avant le virage (arrière de l'outil + 1 m), si la place le permet
        local e = math.max(0, math.min(extra, free - ahead))
        if what ~= nil then
            e = math.min(math.max(e, math.abs(tonumber(back) or 0) + V.END_EXTRA), math.max(0, free - 1))
        end
        if what ~= nil then
            V.endStats[#V.endStats + 1] = { what = what, free = free, e = e }
        end
        return u + dir * e
    end
    local function add(v, u1, u2)
        lanes[#lanes + 1] = { v = v, u1 = reach(u1, -1, v), u2 = reach(u2, 1, v), rawU1 = u1, rawU2 = u2 }
    end
    local side = math.max(vine.spacing / 2, need / 2)
    local r1, rn = rows[1], rows[#rows]
    -- (02/12) vendangeuse : pas de ligne hors de la vigne (rien à récolter dans l'herbe du bord)
    -- (04/12 soir, vigne 249, Hardi Mercury : ligne 1 et ligne 16 dans l'herbe entre le dernier rang et le muret,
    -- demi-tours partis dans le pré) pulvé au-dessus des rangs : pas de ligne hors de la vigne non plus
    -- (05/12, vigne 249, Mercury : face extérieure du rang du bord jamais traitée, départ au 2e couloir) pulvé au-dessus
    -- des rangs : couloirs du bord refaits ; ses demi-tours sont jugés comme les autres (contour, rangs, obstacles)
    local outerOk = not vine.straddle
    if outerOk and inside(r1.u1, r1.v - side - width / 2) and inside(r1.u2, r1.v - side - width / 2) then
        add(r1.v - side, r1.u1, r1.u2)
    end
    local narrow = nil
    for i = 1, #rows - 1 do
        local a, b = rows[i], rows[i + 1]
        local gap = b.v - a.v
        if gap < need then
            narrow = narrow == nil and gap or math.min(narrow, gap)
        else
            add((a.v + b.v) / 2, math.min(a.u1, b.u1), math.max(a.u2, b.u2))
        end
    end
    if narrow ~= nil then
        return nil, string.format("outil de %.1f m trop large pour les rangs de vigne (couloir de %.1f m, il faut %.1f m)", width, narrow, need)
    end
    if outerOk and inside(rn.u1, rn.v + side + width / 2) and inside(rn.u2, rn.v + side + width / 2) then
        add(rn.v + side, rn.u1, rn.u2)
    end
    return lanes
end

-- (01/12, 1.5.2.0 parcelle 249 : « baisse trop tôt », outil baissé 5,8 m avant le début de la ligne, elle-même 2,7 m
-- avant les piquets ; règle : 1 m avant les piquets suffit) point de baisse de chaque couloir avancé à LOWER_BEFORE m
-- avant le premier piquet : le début de la ligne (fin du demi-tour) garde sa place, outil levé jusqu'au nouveau point.
-- Fait après la couverture (la bande d'herbe avant le rang n'est pas comptée en moins). Rend le nombre de baisses avancées.
V.LOWER_BEFORE = 1.0
-- (01/12) demi-tour : ligne droite dans l'axe du rang suivant avant son début (outil), la plus longue qui passe ;
-- 4 m = ce que permet un bout de rang de 14 m ; muret à 8 m du dernier piquet : 1 m (l attelage fait 6,8 m)
V.ENTRY_ALIGN = { 4.0, 2.0, 1.0 }
function V.lateLower(wps, vine, lanes)
    if type(wps) ~= "table" or vine == nil or lanes == nil then
        return 0
    end
    local R = FPPlanRows
    local f = R.frame(vine.angle)
    local moved = 0
    local i = 1
    while i < #wps do
        local w, nx = wps[i], wps[i + 1]
        if w.lower == true and not w.reverse and not nx.reverse and nx.raise ~= true then
            local u0, v0 = R.toUV(f, w.x, w.z)
            local u1, v1 = R.toUV(f, nx.x, nx.z)
            local lane = nil
            for _, l in ipairs(lanes) do
                -- (01/12) blocs : plusieurs couloirs sur la même ligne, celui qui contient le point
                if math.abs(v0 - l.v) < 0.6 and math.abs(v1 - l.v) < 0.6 and u0 >= l.u1 - 1 and u0 <= l.u2 + 1 then
                    lane = l
                    break
                end
            end
            if lane ~= nil and lane.rawU1 ~= nil and math.abs(u1 - u0) > 1e-6 then
                local dir = u1 > u0 and 1 or -1
                local ut = dir > 0 and (lane.rawU1 - V.LOWER_BEFORE) or (lane.rawU2 + V.LOWER_BEFORE)
                -- seulement si le point visé est entre le début de la ligne et le point suivant
                if (ut - u0) * dir > 0.2 and (u1 - ut) * dir > 0.2 then
                    local x, z = R.toXZ(f, ut, lane.v)
                    local p = {}
                    for k, val in pairs(nx) do
                        p[k] = val
                    end
                    p.x, p.z, p.lower, p.raise = x, z, true, false
                    w.lower = false
                    table.insert(wps, i + 1, p)
                    moved = moved + 1
                    i = i + 1
                end
            end
        end
        i = i + 1
    end
    return moved
end

-- (02/12 soir) prétailleuse (vine.side) : plan normal (tous les couloirs, milieu du couloir) ; chaque passe droite
-- outil baissé (baisse -> levée, sans recul) est décalée vers le rang du côté de l'outil, tracteur à V.SIDE_REACH du rang
function V.sideShiftOf(vine)
    local half = vine.spacing / 2
    return math.max(0, half - math.min(V.SIDE_REACH, half))
end

function V.sideShift(wps, vine)
    if type(wps) ~= "table" or vine == nil or vine.side == nil then
        return 0
    end
    local sh = V.sideShiftOf(vine)
    if sh <= 0 then
        return 0
    end
    local sg = vine.side == "left" and -1 or 1
    local n, i = 0, 1
    while i <= #wps do
        local a = wps[i]
        if a.lower == true and not a.reverse then
            local j = i + 1
            while j <= #wps and wps[j].raise ~= true and not wps[j].reverse do
                j = j + 1
            end
            local b = wps[j]
            if b ~= nil and b.raise == true and not b.reverse then
                local dx, dz = b.x - a.x, b.z - a.z
                local L = math.sqrt(dx * dx + dz * dz)
                local straight = L > 2
                if straight then
                    for k = i + 1, j - 1 do
                        local w = wps[k]
                        if math.abs((w.x - a.x) * dz - (w.z - a.z) * dx) / L > 0.2 then
                            straight = false
                            break
                        end
                    end
                end
                if straight then
                    -- droite du véhicule = (-dz, dx) (repère x, z du jeu, comme FieldPlanOrder.traverse)
                    local ox, oz = -dz / L * sh * sg, dx / L * sh * sg
                    -- bouts droits du demi-tour dans l'axe de la passe (arrivée et sortie) décalés aussi : le tracteur
                    -- se décale dans la courbe, pas au moment de baisser l'outil
                    local function onLine(w)
                        return w ~= nil and not w.reverse and math.abs((w.x - a.x) * dz - (w.z - a.z) * dx) / L <= 0.2
                    end
                    local k0, k1 = i, j
                    while k0 > 1 and onLine(wps[k0 - 1]) and not wps[k0 - 1].raise do
                        k0 = k0 - 1
                    end
                    while k1 < #wps and onLine(wps[k1 + 1]) and not wps[k1 + 1].lower do
                        k1 = k1 + 1
                    end
                    for k = k0, k1 do
                        wps[k].x, wps[k].z = wps[k].x + ox, wps[k].z + oz
                    end
                    n = n + 1
                end
                i = j
            end
        end
        i = i + 1
    end
    return n
end

-- bloc de lignes du générateur : les couloirs dans l'ordre avec saut ; nil, raison si l'outil ne passe pas
-- (01/12, vigne 249 : petit bloc au bout de certains rangs, après une allée) blocs d'une vigne : morceaux de rangs
-- voisins qui se chevauchent en long ; liste de sous-vignes { angle, rows, spacing, others } (les morceaux des autres
-- blocs comptent comme rangs voisins : bouts de couloir arrêtés avant eux). Une seule sous-vigne si aucun rang n'a
-- d'allée de BLOCK_GAP m.
function V.split(vine)
    local split = false
    for _, r in ipairs(vine.rows) do
        if r.pieces ~= nil then
            split = true
            break
        end
    end
    if not split then
        return { vine }
    end
    local items = {}
    for k, r in ipairs(vine.rows) do
        for _, pc in ipairs(r.pieces or { { u1 = r.u1, u2 = r.u2 } }) do
            items[#items + 1] = { k = k, v = r.v, u1 = pc.u1, u2 = pc.u2 }
        end
    end
    -- réunion : morceaux de deux rangs voisins (ordre des rangs) qui se chevauchent en long
    local parent = {}
    for i = 1, #items do
        parent[i] = i
    end
    local function find(i)
        while parent[i] ~= i do
            parent[i] = parent[parent[i]]
            i = parent[i]
        end
        return i
    end
    for i = 1, #items do
        for j = i + 1, #items do
            local a, b = items[i], items[j]
            if b.k == a.k + 1 and math.min(a.u2, b.u2) - math.max(a.u1, b.u1) > 0 then
                parent[find(j)] = find(i)
            end
        end
    end
    local byRoot, list = {}, {}
    for i, it in ipairs(items) do
        local r = find(i)
        if byRoot[r] == nil then
            byRoot[r] = { items = {} }
            list[#list + 1] = byRoot[r]
        end
        local g = byRoot[r].items
        g[#g + 1] = it
    end
    local out = {}
    for bi, b in ipairs(list) do
        -- deux morceaux d'un même rang dans un bloc (réunis par un rang voisin sans allée) : un seul rang
        local rows, byK = {}, {}
        for _, it in ipairs(b.items) do
            local r = byK[it.k]
            if r == nil then
                r = { v = it.v, u1 = it.u1, u2 = it.u2 }
                byK[it.k] = r
                rows[#rows + 1] = r
            else
                r.u1, r.u2 = math.min(r.u1, it.u1), math.max(r.u2, it.u2)
            end
        end
        table.sort(rows, function(a, c) return a.v < c.v end)
        local others = {}
        for _, o in ipairs(vine.others or {}) do
            others[#others + 1] = o
        end
        for bj, ob in ipairs(list) do
            if bj ~= bi then
                for _, it in ipairs(ob.items) do
                    others[#others + 1] = { angle = vine.angle, v = it.v, u1 = it.u1, u2 = it.u2 }
                end
            end
        end
        -- (02/12) réglages de l'outil gardés dans chaque bloc (côté de la prétailleuse, pulvé un couloir sur deux, outil traîné) :
        -- ils étaient perdus, la prétailleuse roulait au milieu du couloir
        out[#out + 1] = { angle = vine.angle, rows = rows, spacing = vine.spacing, others = #others > 0 and others or nil, straddle = vine.straddle,
            side = vine.side, wide = vine.wide, trailed = vine.trailed, rearY = vine.rearY }
    end
    -- le plus grand bloc d'abord
    table.sort(out, function(a, c) return #a.rows > #c.rows end)
    return out
end
