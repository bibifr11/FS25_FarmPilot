-- [morceau] Order : ordre et rotation des couloirs. Suite de FieldPlanVines.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanVines -- [morceau]
local V, log = fpp.V, fpp.log -- [morceau]

-- texte d'empreinte de la vigne (plan refait quand les rangs changent)
function V.hashText(vine)
    local parts = { string.format("%.1f", vine.angle) .. (vine.straddle and "E" or "") .. (vine.wide and "W" or "") .. (vine.side == "right" and "R" or (vine.side == "left" and "L" or "")) }
    for _, r in ipairs(vine.rows) do
        parts[#parts + 1] = string.format("%.1f:%.1f:%.1f", r.v, r.u1, r.u2)
        for _, pc in ipairs(r.pieces or {}) do
            parts[#parts + 1] = string.format("|%.1f:%.1f", pc.u1, pc.u2)
        end
    end
    return table.concat(parts, "/")
end

-- ------------------------------------------------------------------------------------------------------------
-- Couloirs, ordre, zones
-- ------------------------------------------------------------------------------------------------------------
-- ordre de n couloirs avec saut : morceaux de 2 x saut couloirs au moins, entrelacés (i + moitié, i) ; chaque
-- demi-tour saute au moins (moitié - 1) couloirs, tout morceau finit au milieu (saut gardé vers le morceau suivant)
-- (01/12, vigne 249 : départ au 5e couloir, pas dans l'angle) départ au couloir du bord (1), puis l'ordre avec saut sur
-- les couloirs 2..n (son premier couloir est au milieu de son morceau : saut de moitié + 1 depuis le bord)
function V.order(n, skip, loose)
    if n <= 2 then
        return V.orderCore(n, skip)
    end
    local out = { 1 }
    for _, i in ipairs(V.orderCore(n - 1, skip, true, loose)) do
        out[#out + 1] = i + 1
    end
    return out
end

-- loose (outil traîné) : skip = saut le plus court voulu (2 rayons) ; morceaux de 2 x saut à 2 x saut + 3 couloirs
-- quand c'est possible (sauts de saut à saut + 2) pour ne pas tourner plus loin que nécessaire
function V.orderCore(n, skip, middleFirst, loose)
    local out = {}
    if n <= 0 then
        return out
    end
    local size = math.max(2, 2 * skip)
    local chunks = math.max(1, math.floor(n / size))
    if loose then
        local c = math.max(1, math.ceil(n / (size + 3)))
        if n / c >= size then
            chunks = c
        end
    end
    local base, extra = math.floor(n / chunks), n % chunks
    local first = 0
    for c = 1, chunks do
        local len = base + (c <= extra and 1 or 0)
        local h = math.ceil(len / 2)
        if len % 2 == 0 then
            for i = 1, h do
                out[#out + 1] = first + h + i
                out[#out + 1] = first + i
            end
        else
            local from = #out
            for i = 1, h - 1 do
                out[#out + 1] = first + i
                out[#out + 1] = first + h + i
            end
            out[#out + 1] = first + h
            -- premier morceau impair après le couloir du bord : pris à l'envers (départ en son milieu, saut gardé)
            if middleFirst and c == 1 then
                local a, b = from + 1, #out
                while a < b do
                    out[a], out[b] = out[b], out[a]
                    a, b = a + 1, b - 1
                end
            end
        end
        first = first + len
    end
    return out
end

-- rotation à ROTATION rangs (outil traîné, un passage par couloir) : tous les couloirs faits, départ au couloir du bord,
-- sauts de ROTATION couloirs, sinon le plus proche au-dessus ; blocs de 2 x ROTATION + 1 couloirs (à 4 : 1, 5, 9, 4, 8, 3, 7,
-- 2, 6) enchaînés à ROTATION couloirs, le reste cherché (sauts R / R+1, puis R+2, puis plus courts) ; petite vigne :
-- sauts plus courts permis
V.ROTATION = 4

-- sauts permis pour le reste, du meilleur au moins bon (à garder accordé à ROTATION)
V.ROTATION_SETS = { { 4, 5 }, { 4, 5, 6 }, { 4, 5, 6, 7 }, { 3, 4, 5, 6, 7 }, { 2, 3, 4, 5, 6, 7 }, { 1, 2, 3, 4, 5, 6, 7 } }

-- (05/12) reste de 1 à 17 couloirs pour ROTATION = 4, calculé hors jeu (pas de recherche pendant le plan)
V.ROTATION_TAIL = { [1] = { 1 }, [2] = { 1, 2 }, [3] = { 1, 2, 3 }, [4] = { 1, 2, 3, 4 }, [5] = { 1, 3, 5, 2, 4 }, [6] = { 1, 3, 5, 2, 4, 6 }, [7] = { 1, 4, 7, 3, 6, 2, 5 }, [8] = { 1, 4, 7, 3, 6, 2, 5, 8 }, [9] = { 1, 5, 9, 4, 8, 3, 7, 2, 6 }, [10] = { 1, 5, 9, 4, 8, 3, 7, 2, 6, 10 }, [11] = { 1, 5, 9, 4, 10, 6, 2, 8, 3, 7, 11 }, [12] = { 1, 5, 10, 4, 9, 3, 7, 11, 6, 2, 8, 12 }, [13] = { 1, 5, 9, 13, 8, 12, 7, 3, 10, 4, 11, 6, 2 }, [14] = { 1, 5, 11, 4, 8, 12, 7, 3, 10, 14, 9, 13, 6, 2 }, [15] = { 1, 5, 12, 8, 4, 11, 15, 10, 14, 9, 13, 6, 2, 7, 3 }, [16] = { 1, 4, 7, 10, 13, 16, 12, 15, 11, 14, 9, 6, 3, 8, 5, 2 }, [17] = { 1, 5, 9, 14, 10, 15, 11, 16, 12, 17, 13, 6, 2, 7, 3, 8, 4 } }

local function rotationSearch(n, jumps)
    local seen, path = { [1] = true }, { 1 }
    local count = 0
    local function dfs()
        if #path == n then
            return true
        end
        count = count + 1
        if count > 100000 then
            return false
        end
        local p = path[#path]
        for _, j in ipairs(jumps) do
            for _, q in ipairs({ p + j, p - j }) do
                if q >= 1 and q <= n and not seen[q] then
                    seen[q] = true
                    path[#path + 1] = q
                    if dfs() then
                        return true
                    end
                    path[#path] = nil
                    seen[q] = nil
                end
            end
        end
        return false
    end
    if dfs() then
        return path
    end
    return nil
end

-- [FP-DEBUT Vigne-ordre-unique]
-- (05/12, vigne 249, Fendt 207 V + Mercury, 16 couloirs en 2 groupes de longueurs différentes : ordre refait groupe
-- par groupe, petit groupe de 5 couloirs tourné à 2) un seul ordre pour toute la vigne : sauts de 3 couloirs, sinon 4,
-- sinon 5 (MIX_JUMPS) ; passage d'un couloir à l'autre seulement par le bout où les deux finissent ensemble (à
-- MIX_END m près) : les passes alternent de sens, la k-ième sort par u2 si k et le sens de départ le disent.
-- Renvoie ordre, entrées permises du bloc (FieldPlanOrder.traverse : 1, 2 = premier couloir de l'ordre, 3, 4 = dernier,
-- choisies pour que chaque passe garde le même sens), sauts ; nil si rien dans le budget
V.MIX_JUMPS = { 3, 4, 5 }
V.MIX_END = 15        -- m : bouts de deux couloirs « ensemble » (comme LEN_GROUP et FieldPlanOrder.VINE_DETACH)
V.MIX_BUDGET = 60000  -- essais au plus pour toute la recherche (petits PC)
function V.rotationMixed(lanes)
    local n = #lanes
    if n < 2 then
        return nil
    end
    local starts = { 1, n }
    for i = 2, n - 1 do
        starts[#starts + 1] = i
    end
    local count = 0
    for _, s in ipairs(starts) do
        for p = 0, 1 do
            local used, out = { [s] = true }, { s }
            local function exitU(i, k)
                local hi = (k % 2 == 1) ~= (p == 1)
                return hi and lanes[i].u2 or lanes[i].u1
            end
            local function dfs()
                count = count + 1
                if count > V.MIX_BUDGET then
                    return false
                end
                if #out == n then
                    return true
                end
                local a, k = out[#out], #out
                local ea = exitU(a, k)
                for _, j in ipairs(V.MIX_JUMPS) do
                    for _, b in ipairs({ a + j, a - j }) do
                        if b >= 1 and b <= n and not used[b] and math.abs(exitU(b, k) - ea) <= V.MIX_END then
                            used[b] = true
                            out[#out + 1] = b
                            if dfs() then
                                return true
                            end
                            used[b] = nil
                            out[#out] = nil
                        end
                    end
                end
                return false
            end
            if dfs() then
                local rev
                if n % 2 == 1 then
                    rev = p == 1 and 3 or 4
                else
                    rev = p == 0 and 3 or 4
                end
                local jumps = {}
                for k = 2, n do
                    jumps[#jumps + 1] = math.abs(out[k] - out[k - 1])
                end
                return out, { [p == 0 and 1 or 2] = true, [rev] = true }, jumps
            end
            if count > V.MIX_BUDGET then
                return nil
            end
        end
    end
    return nil
end
-- [FP-FIN Vigne-ordre-unique]

V.rotationCache = {}

-- ordre gardé par (rotation, n) : la recherche du reste peut prendre ~0,15 s, faite une seule fois
function V.rotationOrder(n)
    if n <= 0 then
        return {}
    end
    local key = tostring(V.ROTATION) .. "|" .. tostring(n)
    local hit = V.rotationCache[key]
    if hit == nil then
        hit = V.rotationOrderCalc(n)
        V.rotationCache[key] = hit
    end
    local copy = {}
    for k, v in ipairs(hit) do
        copy[k] = v
    end
    return copy
end

function V.rotationOrderCalc(n)
    local r = math.max(1, V.ROTATION)
    local size = 2 * r + 1
    -- bloc : 1, 1 + r, 1 + 2r, puis - (r + 1), + r, ... (fini sur size - r + 1 : bloc suivant à r couloirs)
    local block = { 1, 1 + r }
    while #block < size do
        local p = block[#block]
        block[#block + 1] = (#block % 2 == 0) and (p + r) or (p - r - 1)
        if #block == 3 then
            block[3] = 1 + 2 * r
        end
    end
    local out, first = {}, 0
    for _ = 1, math.floor(n / size) - 1 do
        for _, k in ipairs(block) do
            out[#out + 1] = first + k
        end
        first = first + size
    end
    local tail = r == 4 and V.ROTATION_TAIL[n - first] or nil
    if tail ~= nil then
        for _, k in ipairs(tail) do
            out[#out + 1] = first + k
        end
        return out
    end
    for _, jumps in ipairs(V.ROTATION_SETS) do
        local last = rotationSearch(n - first, jumps)
        if last ~= nil then
            for _, k in ipairs(last) do
                out[#out + 1] = first + k
            end
            return out
        end
    end
    log("vigne : rotation à %d rangs introuvable pour %d couloirs, ordre avec saut gardé", r, n)
    return V.order(n, r)
end
