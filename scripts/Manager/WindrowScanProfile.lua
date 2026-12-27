-- [morceau] Profile : profil en travers et quantité restante. Suite de WindrowScan.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowScan = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowScan -- [morceau]
local num, typeList, heapReady, levelAt, anyHeapAt, unit = fpp.num, fpp.typeList, fpp.heapReady, fpp.levelAt, fpp.anyHeapAt, fpp.unit -- [morceau]
local inPoly, distPoly, inZone, rectInside = fpp.inPoly, fpp.distPoly, fpp.inZone, fpp.rectInside -- [morceau]
local floor, ceil, sqrt, min, max, huge = math.floor, math.ceil, math.sqrt, math.min, math.max, math.huge -- [morceau]
ADWindrowScan.typeList = typeList

-- parallélogramme centré sur x, z : hl le long de (dx, dz), hw en travers (comme ADBalerManager.hasWindrow)
local function centeredArea(x, z, dx, dz, hl, hw)
    local px, pz = -dz, dx
    local sx, sz = x - dx * hl - px * hw, z - dz * hl - pz * hw
    return sx, sz, sx + px * 2 * hw, sz + pz * 2 * hw, sx + dx * 2 * hl, sz + dz * 2 * hl
end

-- ============================================================================================================
-- Lectures directes (suivi de l'andain, fin du champ)
-- ============================================================================================================
-- profil en travers : litres par bande de CROSS_STEP m sur ± halfSpan ; nil si rien (ou lecture impossible)
local function crossProfile(x, z, dirX, dirZ, fillTypes, halfSpan)
    if not heapReady() or tonumber(x) == nil or tonumber(z) == nil then
        return nil
    end
    local dx, dz = unit(dirX, dirZ)
    if dx == nil then
        return nil
    end
    halfSpan = num(halfSpan, ADWindrowScan.HALF_SPAN, 0)
    if halfSpan <= 0 then
        return nil
    end
    local hl = ADWindrowScan.CROSS_HALF_LEN
    local present = {}
    for _, ft in ipairs(typeList(fillTypes)) do
        if levelAt(ft, centeredArea(x, z, dx, dz, hl, halfSpan)) > 0 then
            present[#present + 1] = ft
        end
    end
    if #present == 0 then
        return nil
    end
    local rx, rz = -dz, dx
    local n = max(1, ceil(2 * halfSpan / ADWindrowScan.CROSS_STEP - 1e-6))
    local w = 2 * halfSpan / n
    local prof = {}
    for i = 1, n do
        local lat = -halfSpan + (i - 0.5) * w
        local sum = 0
        for _, ft in ipairs(present) do
            sum = sum + levelAt(ft, centeredArea(x + rx * lat, z + rz * lat, dx, dz, hl, w / 2))
        end
        prof[i] = sum
    end
    return prof, n, w, halfSpan
end

-- morceaux d'andain en travers (une bande vide au milieu tolérée), de gauche à droite : { c (milieu pondéré par les
-- litres), lo, hi (bords), l (litres), cutLo / cutHi (touche le bord de la lecture) }
local function crossSplit(prof, n, w, halfSpan)
    local pieces = {}
    local i = 1
    while i <= n do
        if prof[i] > 0 then
            local first, last = i, i
            local j = i + 1
            while j <= n and (prof[j] > 0 or (j + 1 <= n and prof[j + 1] > 0)) do
                if prof[j] > 0 then
                    last = j
                end
                j = j + 1
            end
            local sw, sl = 0, 0
            for k = first, last do
                local lat = -halfSpan + (k - 0.5) * w
                sw = sw + prof[k]
                sl = sl + prof[k] * lat
            end
            pieces[#pieces + 1] = { c = sl / sw, l = sw, lo = -halfSpan + (first - 1) * w, hi = -halfSpan + last * w,
                cutLo = first == 1, cutHi = last == n }
            i = last + 1
        else
            i = i + 1
        end
    end
    return pieces
end

-- écart latéral (m, + = droite de la direction) du milieu de l'andain en travers de la direction au point x, z ;
-- nil = pas d'andain sur ± halfSpan. Deuxième valeur : litres de l'andain retenu sur la bande lue.
function ADWindrowScan.centerOffset(x, z, dirX, dirZ, fillTypes, halfSpan)
    local prof, n, w, hs = crossProfile(x, z, dirX, dirZ, fillTypes, halfSpan)
    if prof == nil then
        return nil
    end
    -- morceau d'andain le plus proche de la direction
    local best, bestD, bestL = nil, huge, 0
    for _, p in ipairs(crossSplit(prof, n, w, hs)) do
        if math.abs(p.c) < bestD - 1e-9 then
            best, bestD, bestL = p.c, math.abs(p.c), p.l
        end
    end
    return best, bestL
end

-- (17/11) tous les morceaux d'andain en travers de la direction au point x, z (+ = à droite, comme centerOffset) :
-- liste de gauche à droite { c, lo, hi, l, cutLo, cutHi } (voir crossSplit) ; nil = pas d'andain sur ± halfSpan
function ADWindrowScan.crossPieces(x, z, dirX, dirZ, fillTypes, halfSpan)
    local prof, n, w, hs = crossProfile(x, z, dirX, dirZ, fillTypes, halfSpan)
    if prof == nil then
        return nil
    end
    local pieces = crossSplit(prof, n, w, hs)
    if #pieces == 0 then
        return nil
    end
    return pieces
end

-- litres de tas (produits de la presse) sur le parallélogramme centré sur x, z : halfLen le long de la direction,
-- halfWidth en travers (même lecture que ADBalerManager.hasWindrow)
function ADWindrowScan.amountAt(x, z, dirX, dirZ, fillTypes, halfLen, halfWidth)
    if not heapReady() or tonumber(x) == nil or tonumber(z) == nil then
        return 0
    end
    local dx, dz = unit(dirX, dirZ)
    if dx == nil then
        dx, dz = 0, 1
    end
    halfLen = num(halfLen, ADWindrowScan.HALF_LEN, 0)
    halfWidth = num(halfWidth, ADWindrowScan.HALF_WIDTH, 0)
    local total = 0
    for _, ft in ipairs(typeList(fillTypes)) do
        total = total + levelAt(ft, centeredArea(x, z, dx, dz, halfLen, halfWidth))
    end
    return total
end

-- reste-t-il un andain sur les champs du groupe ? (contrôle rapide d'un coup, par grands blocs ; minLiters :
-- ANY_MIN_LITERS par défaut, en dessous ce sont des restes)
function ADWindrowScan.anyLeft(fieldNums, fillTypes, minLiters)
    if not heapReady() then
        return false
    end
    local types = typeList(fillTypes)
    if #types == 0 then
        return false
    end
    minLiters = num(minLiters, ADWindrowScan.ANY_MIN_LITERS, 0)
    local zone = ADWindrowScan.zone(fieldNums, ADWindrowScan.EDGE)
    if #zone.groups == 0 then
        return false
    end
    local w, h = zone.maxX - zone.minX, zone.maxZ - zone.minZ
    local bs = max(ADWindrowScan.ANY_BLOCK, sqrt(w * h / ADWindrowScan.ANY_MAX_BLOCKS))
    local nbx, nbz = max(1, ceil(w / bs)), max(1, ceil(h / bs))
    local reach = zone.edge + bs * 0.75
    local function litersIn(x0, z0, x1, z1)
        local sum = 0
        for _, ft in ipairs(types) do
            sum = sum + levelAt(ft, x0, z0, x1, z0, x0, z1)
        end
        return sum
    end
    for bj = 0, nbz - 1 do
        for bi = 0, nbx - 1 do
            local x0, z0 = zone.minX + bi * bs, zone.minZ + bj * bs
            local x1, z1 = min(x0 + bs, zone.maxX), min(z0 + bs, zone.maxZ)
            local cx, cz = (x0 + x1) / 2, (z0 + z1) / 2
            local near = false
            for _, p in ipairs(zone.groups) do
                if inPoly(p, cx, cz) or distPoly(p, cx, cz) <= reach then
                    near = true
                    break
                end
            end
            if near and anyHeapAt(x0, z0, x1, z0, x0, z1) ~= false and litersIn(x0, z0, x1, z1) >= minLiters then
                if rectInside(zone, x0, z0, x1, z1) then
                    return true
                end
                -- bloc au bord : seulement les morceaux de 4 m qui comptent pour le groupe
                local sub, inside = 4, 0
                local sz = z0
                while sz < z1 - 1e-6 do
                    local sx = x0
                    while sx < x1 - 1e-6 do
                        local ex, ez = min(sx + sub, x1), min(sz + sub, z1)
                        if inZone(zone, (sx + ex) / 2, (sz + ez) / 2) then
                            inside = inside + litersIn(sx, sz, ex, ez)
                            if inside >= minLiters then
                                return true
                            end
                        end
                        sx = sx + sub
                    end
                    sz = sz + sub
                end
            end
        end
    end
    return false
end
