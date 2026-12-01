-- ============================================================================================================
-- FarmPilot : FieldPlanCoverage.lua
-- Mesure de couverture d'un plan : surface travaillée, manquée, travaillée deux fois (grille grossière).
-- 17/11/2026
--
-- Règles appliquées :
-- - grille de cases de 1 m (plus grosses sur un très grand champ, au plus 400 000 cases) ;
-- - case du champ = centre dans le contour et hors des îlots (balayage ligne par ligne, pair-impair) ;
-- - chaque passe (même véhicule, même numéro de passe, outil baissé) marque les cases à moins d'une demi-largeur
--   de sa ligne ; une case n'est comptée qu'une fois par passe ; deux passes ou plus = double passage ;
-- - pur calcul, étalé (tick) : aucun à-coup.
--
-- Branché par : FieldPlanGenerator.lua (table globale FPPlanCoverage).
-- ============================================================================================================

FPPlanCoverage = {}
local C = FPPlanCoverage

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
C.CELL = 1.0
C.MAX_CELLS = 400000

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------

-- tableau de n cases à la valeur v, rempli par morceaux (pas d'à-coup sur un grand champ)
local function newArray(n, v, tick)
    local t = {}
    for i = 1, n do
        t[i] = v
        if tick and i % 20000 == 0 then
            tick(2000)
        end
    end
    return t
end

-- cases du champ : cnt[indice] = 0 dans le champ, -1 dehors (indice = j * nx + i + 1)
local function fieldMask(grid, polys, cnt, tick)
    local count = 0
    for j = 0, grid.nz - 1 do
        local z = grid.z0 + (j + 0.5) * grid.cell
        local xs = {}
        for _, poly in ipairs(polys) do
            local n = #poly
            for i = 1, n do
                local a, b = poly[i], poly[i % n + 1]
                if (a.z > z) ~= (b.z > z) then
                    xs[#xs + 1] = a.x + (z - a.z) * (b.x - a.x) / (b.z - a.z)
                end
            end
        end
        table.sort(xs)
        for k = 1, #xs - 1, 2 do
            local i1 = math.max(0, math.ceil((xs[k] - grid.x0) / grid.cell - 0.5))
            local i2 = math.min(grid.nx - 1, math.floor((xs[k + 1] - grid.x0) / grid.cell - 0.5))
            for i = i1, i2 do
                cnt[j * grid.nx + i + 1] = 0
                count = count + 1
            end
        end
        if tick then
            tick(grid.nx / 4 + #xs)
        end
    end
    return count
end

-- marque un segment de passe dans la grille ; flatA / flatB = bout plat (début / fin de passe)
local function stampSegment(grid, cnt, seen, passId, a, b, half, flatA, flatB)
    local x1, x2 = math.min(a.x, b.x) - half, math.max(a.x, b.x) + half
    local z1, z2 = math.min(a.z, b.z) - half, math.max(a.z, b.z) + half
    local i1 = math.max(0, math.floor((x1 - grid.x0) / grid.cell))
    local i2 = math.min(grid.nx - 1, math.floor((x2 - grid.x0) / grid.cell))
    local j1 = math.max(0, math.floor((z1 - grid.z0) / grid.cell))
    local j2 = math.min(grid.nz - 1, math.floor((z2 - grid.z0) / grid.cell))
    local dx, dz = b.x - a.x, b.z - a.z
    local l2 = dx * dx + dz * dz
    local h2 = half * half
    for j = j1, j2 do
        local cz = grid.z0 + (j + 0.5) * grid.cell
        for i = i1, i2 do
            local idx = j * grid.nx + i + 1
            if seen[idx] ~= passId then
                local cx = grid.x0 + (i + 0.5) * grid.cell
                local t = 0
                local keep = true
                if l2 > 1e-12 then
                    t = ((cx - a.x) * dx + (cz - a.z) * dz) / l2
                    if t < 0 then
                        keep = not flatA
                        t = 0
                    elseif t > 1 then
                        keep = not flatB
                        t = 1
                    end
                end
                if keep then
                    local ex, ez = cx - (a.x + t * dx), cz - (a.z + t * dz)
                    if ex * ex + ez * ez <= h2 then
                        seen[idx] = passId
                        local c = cnt[idx]
                        if c < 0 then
                            cnt[idx] = c - 1 -- hors champ : -2, -3...
                        else
                            cnt[idx] = c + 1
                        end
                    end
                end
            end
        end
    end
    return (i2 - i1 + 1) * (j2 - j1 + 1)
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale
-- ------------------------------------------------------------------------------------------------------------

-- boundary, islands : polygones ; vehicles = { {width=, waypoints=} ... }
function C.measure(boundary, islands, vehicles, tick, cellSize)
    local x1, z1, x2, z2 = FPPlanGeometry.bbox({ boundary })
    local area = (x2 - x1) * (z2 - z1)
    local cell = math.max(tonumber(cellSize) or C.CELL, math.sqrt(area / C.MAX_CELLS)) -- (01/12) cellSize : cases plus fines (vigne)
    local grid = {
        cell = cell,
        -- origine décalée d'une fraction de case : un bord de bande ne tombe pas pile sur une rangée de centres
        x0 = x1 - cell + 0.0137 * cell,
        z0 = z1 - cell + 0.0291 * cell,
        nx = math.ceil((x2 - x1) / cell) + 2,
        nz = math.ceil((z2 - z1) / cell) + 2,
    }
    local polys = { boundary }
    for _, isl in ipairs(islands) do
        polys[#polys + 1] = isl
    end
    local total = grid.nx * grid.nz
    local cnt = newArray(total, -1, tick)
    local seen = newArray(total, 0, tick)
    local nField = fieldMask(grid, polys, cnt, tick)
    local passId = 0
    for _, v in ipairs(vehicles) do
        local wps = v.waypoints
        local half = v.width / 2
        -- segments outil baissé, chacun rattaché à la passe de son point d'arrivée
        local segs = {}
        local down = false
        for i = 1, #wps - 1 do
            local p = wps[i]
            if p.lower then
                down = true
            end
            if p.raise then
                down = false
            end
            if down then
                segs[#segs + 1] = { a = p, b = wps[i + 1], row = wps[i + 1].row, i = i }
            end
        end
        for k, s in ipairs(segs) do
            local prev, nxt = segs[k - 1], segs[k + 1]
            local first = prev == nil or prev.row ~= s.row or prev.i ~= s.i - 1
            local last = nxt == nil or nxt.row ~= s.row or nxt.i ~= s.i + 1
            if first then
                passId = passId + 1
            end
            local n = stampSegment(grid, cnt, seen, passId, s.a, s.b, half, first, last)
            if tick then
                tick(n / 4)
            end
        end
    end
    local ca = cell * cell
    local worked, overlap, outside = 0, 0, 0
    for idx = 1, total do
        local c = cnt[idx]
        if c >= 1 then
            worked = worked + 1
            if c >= 2 then
                overlap = overlap + 1
            end
        elseif c < -1 then
            outside = outside + 1
        end
        if tick and idx % 4000 == 0 then
            tick(1000)
        end
    end
    return {
        field = nField * ca,
        worked = worked * ca,
        missed = (nField - worked) * ca,
        overlap = overlap * ca,
        outside = outside * ca,
        cell = cell,
    }, grid, cnt
end

return C
