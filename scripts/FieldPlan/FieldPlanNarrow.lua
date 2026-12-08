-- ============================================================================================================
-- FarmPilot : FieldPlanNarrow.lua
-- Pulvérisateur à rampe : passes en plus dans les zones du champ trop étroites pour la rampe ouverte (pointe, bande,
-- recoin, passage entre deux îlots), bras repliés à la largeur du passage.
-- 07/12/2026
--
-- Règles appliquées :
-- - le plan d'origine n'est pas changé (tours, lignes, ordre) ; les passes en plus sont glissées dedans ;
-- - zone à faire = cases du champ que le plan laisse non faites, d'un seul tenant, d'au moins AREA_MIN m², profonde
--   d'au moins DEPTH_MIN m depuis le déjà fait, avec CLEAR_MIN m de place de chaque côté du milieu de la machine ;
--   une zone plus large que la rampe (plus de WIDE x demi-largeur de place) n'est pas une zone étroite : laissée ;
-- - une passe par zone, au milieu du passage (le plus loin possible des bords), jusqu'au fond : arrêt là où il reste
--   CLEAR_END m de place autour (moins dans un passage plus étroit) ; passage ouvert des deux bouts : jusqu'à l'autre
--   bout ; LEN_MAX m au plus ; ce qu'il reste d'une zone après sa passe est regardé à son tour ;
-- - la passe part d'un point d'un tour ou d'une ligne du plan (jamais d'une manœuvre, d'un recul, d'une entrée), là
--   où le plan s'éloigne de la zone (la machine lui tourne le dos) : celui qui coûte le moins en chemin et en angle ;
--   raccord au rayon de braquage (Dubins) ;
-- - geste : pulvé coupée au point de départ, marche arrière sur la trace de la passe jusqu'au fond de la zone, puis
--   marche avant sur la même trace, pulvé en marche du fond jusqu'à la sortie de la zone, pulvé coupée sur le raccord,
--   retour au point de départ dans le sens du plan, pulvé remise là, et le plan continue (aucune bande oubliée,
--   aucune double dose sur le tour) ;
-- - la baisse est posée sur le premier point en marche avant après le fond (jamais sur un point en recul) ;
-- - en marche arrière l'arrière de la machine dépasse le dernier point de la trace (ctx.rear m) : la trace finit
--   assez tôt pour qu'il reste dans le champ et avant tout obstacle fixe ;
-- - obstacle fixe sur le trajet de la machine : la passe s'arrête avant ;
-- - une passe qui gagne moins de GAIN_MIN m² ou plus courte que WORK_MIN m n'est pas ajoutée ; MAX_PASSES au plus ;
-- - la largeur des bras le long de la passe n'est pas fixée ici : FieldPlanArms.lua la calcule ensuite comme pour
--   tout le plan (bord, îlots, obstacles) ;
-- - couverture : les cases faites par une passe sont comptées avec la largeur que le bord laisse à chaque bras ;
-- - calcul étalé : le travail est coupé en unités courtes (zones du champ ; par zone : place autour et fond, chemins,
--   autre bout d'un passage, chaque essai de passe, pose de la passe) passées à ctx.call, qui garde leur résultat
--   (FPPlan.memoCall) ; ce qui est hors d'une unité est rejoué à chaque image et ne change rien de gardé ; la grille
--   et les totaux ne sont changés que dans l'unité « pose ». ctx.tick est appelé dans les boucles longues ;
-- - PUR CALCUL (sauf la sonde d'obstacles donnée), testable hors jeu.
--
-- API : FPPlanNarrow.compute(ctx, grid, cnt, cov) -> { passes, logs, gained } (cnt et cov sont mis à jour) ;
--       FPPlanNarrow.splice(wps, passes) -> nouvelle liste de points (wps n'est pas changée).
-- ctx = { half, radius, wps, boundary, islands = { poly... }, obstacleAt = fn | nil, obstacleHigh, dubins = fn,
--         rear = m dont l'arrière de la machine dépasse le point qui suit la trace en marche arrière,
--         id (véhicule, pour les signatures), call = fn(sig, fn, ...) | nil (unité gardée), tick = fn(n) | nil }
-- pass = { s (point de départ et de retour), pts = { { x, z } ... } du départ vers le fond, wIdx (sortie de la zone :
--          pulvé en marche entre le fond et ce point), n }
--
-- Branché par : FieldPlanGenerator.lua (après le choix du sens, avant FieldPlanArms). Chargé par register.lua.
-- ============================================================================================================

FPPlanNarrow = {}
local N = FPPlanNarrow

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
N.ON = true           -- false : aucune passe en plus
N.AREA_MIN = 150      -- m² : zone non faite plus petite = laissée
N.DEPTH_MIN = 6       -- m : zone moins profonde depuis le déjà fait = laissée
N.CLEAR_MIN = 2.5     -- m de place de chaque côté du milieu de la machine
N.CLEAR_END = 5.0     -- m de place autour du point le plus au fond
N.WIDE = 1.25         -- x demi-largeur : zone avec plus de place que ça au plus large = pas une zone étroite, laissée
N.LEN_MAX = 200       -- m : passe (recul puis sortie) jamais plus longue
N.MAX_PASSES = 6      -- passes en plus au plus par plan
N.MAX_ZONES = 12      -- zones regardées au plus
N.STEP = 2.0          -- m entre deux points d'une passe
N.CENTER_W = 3.0      -- poids du centrage dans le passage (0 = chemin le plus court)
N.ANGLE_W = 2.0       -- poids de l'angle du retour au plan : rayon x angle x ce nombre, en m de chemin
N.ANGLE_MAX = 110     -- ° : retour au plan plus fermé que ça = refusé
N.LEAD = 2.0          -- m en plus après le raccord
N.REAR_KEEP = 1.0     -- m de marge derrière la machine au fond du recul
N.WORK_MIN = 8.0      -- m : passe utile plus courte = laissée
N.GAIN_MIN = 80       -- m² gagnés au moins
N.SIMPLIFY = 1.0      -- m : nettoyage du trajet relevé sur la grille
N.SMOOTH_MAX = 12     -- lissages au plus pour ramener les virages du trajet au rayon
N.IN_ZONE = 2.0       -- m : le raccord finit d'autant dans la zone, sur le milieu du passage
N.LINK_RATIO = 1.4    -- raccord plus long que ça x la ligne droite (+ LINK_SLACK) = boucle, refusé
N.LINK_SLACK = 2.0
N.MIN_GAP = 0.5       -- m : point du raccord plus près que ça du point de départ = retiré
N.TURN_MAX = 12       -- ° : virage du plan permis entre deux points autour du départ
N.BODY = 1.5          -- m : demi-côté de la sonde d'obstacles sur le trajet de la machine
N.BODY_STOP = 4.0     -- m : arrêt d'autant avant un obstacle
N.EDGE_KEEP = 0.3     -- m : comme FieldPlanArms (bras gardé jusqu'à 0,3 m au-delà du bord)
N.ROW_BASE = 9000     -- numéro de passe des passes en plus (9001, 9002...)

local sqrt, floor, ceil, abs, min, max, huge = math.sqrt, math.floor, math.ceil, math.abs, math.min, math.max, math.huge
local SQ2 = 1.41421356

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- tas binaire, plus petite clé d'abord
local function heapNew()
    return { n = 0, key = {}, val = {} }
end

local function heapPush(h, k, v)
    local n = h.n + 1
    h.n = n
    local key, val = h.key, h.val
    local i = n
    while i > 1 do
        local p = floor(i / 2)
        if key[p] <= k then
            break
        end
        key[i], val[i] = key[p], val[p]
        i = p
    end
    key[i], val[i] = k, v
end

local function heapPop(h)
    local n = h.n
    if n == 0 then
        return nil
    end
    local key, val = h.key, h.val
    local k0, v0 = key[1], val[1]
    local k, v = key[n], val[n]
    key[n], val[n] = nil, nil
    n = n - 1
    h.n = n
    if n > 0 then
        local i = 1
        while true do
            local c = 2 * i
            if c > n then
                break
            end
            if c < n and key[c + 1] < key[c] then
                c = c + 1
            end
            if key[c] >= k then
                break
            end
            key[i], val[i] = key[c], val[c]
            i = c
        end
        key[i], val[i] = k, v
    end
    return k0, v0
end

local function cellOf(grid, x, z)
    local i = floor((x - grid.x0) / grid.cell)
    local j = floor((z - grid.z0) / grid.cell)
    if i < 0 or i >= grid.nx or j < 0 or j >= grid.nz then
        return nil
    end
    return j * grid.nx + i + 1, i, j
end

local function centerOf(grid, idx)
    local i = (idx - 1) % grid.nx
    local j = (idx - 1 - i) / grid.nx
    return grid.x0 + (i + 0.5) * grid.cell, grid.z0 + (j + 0.5) * grid.cell, i, j
end

local function dist2(a, b)
    local dx, dz = b.x - a.x, b.z - a.z
    return sqrt(dx * dx + dz * dz)
end

-- nettoyage d'une ligne brisée (Douglas-Peucker, bouts gardés)
local function simplify(pts, tol)
    local n = #pts
    if n < 3 then
        return pts
    end
    local keep = { [1] = true, [n] = true }
    local stack = { { 1, n } }
    local top = 1
    while top > 0 do
        local i1, i2 = stack[top][1], stack[top][2]
        top = top - 1
        local a, b = pts[i1], pts[i2]
        local dx, dz = b.x - a.x, b.z - a.z
        local l = sqrt(dx * dx + dz * dz)
        local worst, at = 0, nil
        for k = i1 + 1, i2 - 1 do
            local p = pts[k]
            local e
            if l < 1e-9 then
                e = dist2(a, p)
            else
                e = abs((p.x - a.x) * dz - (p.z - a.z) * dx) / l
            end
            if e > worst then
                worst, at = e, k
            end
        end
        if at ~= nil and worst > tol then
            keep[at] = true
            top = top + 1
            stack[top] = { i1, at }
            top = top + 1
            stack[top] = { at, i2 }
        end
    end
    local out = {}
    for k = 1, n do
        if keep[k] then
            out[#out + 1] = pts[k]
        end
    end
    return out
end

-- coins adoucis (chaque coin coupé au quart de ses deux côtés, bouts gardés)
local function soften(pts)
    local n = #pts
    if n < 3 then
        return pts
    end
    local out = { pts[1] }
    for k = 1, n - 1 do
        local a, b = pts[k], pts[k + 1]
        if k > 1 then
            out[#out + 1] = { x = a.x + 0.25 * (b.x - a.x), z = a.z + 0.25 * (b.z - a.z) }
        end
        if k < n - 1 then
            out[#out + 1] = { x = a.x + 0.75 * (b.x - a.x), z = a.z + 0.75 * (b.z - a.z) }
        end
    end
    out[#out + 1] = pts[n]
    return out
end

-- points tous les step m le long d'une ligne brisée (premier et dernier gardés) ; longueur
local function resample(pts, step)
    local out = { { x = pts[1].x, z = pts[1].z } }
    local total = 0
    local carry = 0
    for k = 1, #pts - 1 do
        local a, b = pts[k], pts[k + 1]
        local l = dist2(a, b)
        if l > 1e-9 then
            local s = step - carry
            while s <= l + 1e-9 do
                out[#out + 1] = { x = a.x + (b.x - a.x) * s / l, z = a.z + (b.z - a.z) * s / l }
                s = s + step
            end
            carry = l - (s - step)
            total = total + l
        end
    end
    local last = pts[#pts]
    if dist2(out[#out], last) > 0.3 * step then
        out[#out + 1] = { x = last.x, z = last.z }
    else
        out[#out] = { x = last.x, z = last.z }
    end
    return out, total
end

local function headingOf(a, b)
    return math.atan2(b.z - a.z, b.x - a.x)
end

local function wrapAngle(a)
    local two = 2 * math.pi
    local r = a % two
    if r > math.pi then
        r = r - two
    end
    return r
end

-- virages de la ligne (points tous les STEP m) ramenés au rayon R à partir du point k0 (gardé, comme le dernier) :
-- points intérieurs lissés ; encore trop serré : ligne coupée avant le premier virage trop serré. Renvoie l'indice du
-- dernier point à garder
local function limitTurn(line, k0, R)
    local maxDh = N.STEP / R
    local function turnAt(k)
        return abs(wrapAngle(headingOf(line[k], line[k + 1]) - headingOf(line[k - 1], line[k])))
    end
    for _ = 1, N.SMOOTH_MAX do
        local worst = 0
        for k = k0 + 1, #line - 1 do
            worst = max(worst, turnAt(k))
        end
        if worst <= maxDh then
            return #line
        end
        local moved = {}
        for k = k0 + 1, #line - 1 do
            moved[k] = { x = 0.5 * line[k].x + 0.25 * (line[k - 1].x + line[k + 1].x), z = 0.5 * line[k].z + 0.25 * (line[k - 1].z + line[k + 1].z) }
        end
        for k = k0 + 1, #line - 1 do
            line[k] = moved[k]
        end
    end
    for k = k0 + 1, #line - 1 do
        if turnAt(k) > maxDh then
            return k
        end
    end
    return #line
end

-- ------------------------------------------------------------------------------------------------------------
-- Grille : zones non faites, place autour
-- ------------------------------------------------------------------------------------------------------------
-- zones non faites d'un seul tenant d'au moins minArea m², les plus grandes d'abord ; cells : seulement parmi ces
-- cases (nil : toute la grille) ; skip[idx] : case écartée. zone = { cells, n, i0, i1, j0, j1 }. tick : toutes les
-- 2 000 cases
function N.zones(grid, cnt, skip, cells, minArea, tick)
    local nx, nz = grid.nx, grid.nz
    local need = (minArea or N.AREA_MIN) / (grid.cell * grid.cell)
    local seen = {}
    local zones = {}
    local function fill(start)
        local list = {}
        local stack = { start }
        local top = 1
        seen[start] = true
        local i0, i1, j0, j1 = huge, -huge, huge, -huge
        while top > 0 do
            local idx = stack[top]
            top = top - 1
            list[#list + 1] = idx
            if tick and #list % 2000 == 0 then
                tick(500)
            end
            local i = (idx - 1) % nx
            local j = (idx - 1 - i) / nx
            i0, i1, j0, j1 = min(i0, i), max(i1, i), min(j0, j), max(j1, j)
            local function try(nidx)
                if cnt[nidx] == 0 and not seen[nidx] and not skip[nidx] then
                    seen[nidx] = true
                    top = top + 1
                    stack[top] = nidx
                end
            end
            if i > 0 then
                try(idx - 1)
            end
            if i < nx - 1 then
                try(idx + 1)
            end
            if j > 0 then
                try(idx - nx)
            end
            if j < nz - 1 then
                try(idx + nx)
            end
        end
        if #list >= need then
            zones[#zones + 1] = { cells = list, n = #list, i0 = i0, i1 = i1, j0 = j0, j1 = j1 }
        end
    end
    if cells ~= nil then
        for _, idx in ipairs(cells) do
            if cnt[idx] == 0 and not seen[idx] and not skip[idx] then
                fill(idx)
            end
        end
    else
        for idx = 1, nx * nz do
            if cnt[idx] == 0 and not seen[idx] and not skip[idx] then
                fill(idx)
            end
            if tick and idx % 2000 == 0 then
                tick(500)
            end
        end
    end
    table.sort(zones, function(a, b)
        return a.n > b.n
    end)
    return zones
end

-- place autour de chaque case du champ de la fenêtre w = { i0, i1, j0, j1 } : distance (m) à la case hors champ la
-- plus proche (bord, îlot) ; hors fenêtre : inconnu (très grand). tick : une fois par ligne de cases
function N.clearance(grid, cnt, w, tick)
    local nx = grid.nx
    local BIG = 1e9
    local d = {}
    local perRow = (w.i1 - w.i0 + 1) / 4
    for j = w.j0, w.j1 do
        for i = w.i0, w.i1 do
            local idx = j * nx + i + 1
            d[idx] = cnt[idx] < 0 and 0 or BIG
        end
        if tick then
            tick(perRow)
        end
    end
    local function at(i, j)
        if i < w.i0 or i > w.i1 or j < w.j0 or j > w.j1 then
            return BIG
        end
        return d[j * nx + i + 1]
    end
    for j = w.j0, w.j1 do
        for i = w.i0, w.i1 do
            local idx = j * nx + i + 1
            if d[idx] > 0 then
                d[idx] = min(d[idx], at(i - 1, j) + 1, at(i, j - 1) + 1, at(i - 1, j - 1) + SQ2, at(i + 1, j - 1) + SQ2)
            end
        end
        if tick then
            tick(perRow)
        end
    end
    for j = w.j1, w.j0, -1 do
        for i = w.i1, w.i0, -1 do
            local idx = j * nx + i + 1
            if d[idx] > 0 then
                d[idx] = min(d[idx], at(i + 1, j) + 1, at(i, j + 1) + 1, at(i + 1, j + 1) + SQ2, at(i - 1, j + 1) + SQ2)
            end
        end
        if tick then
            tick(perRow)
        end
    end
    local cell = grid.cell
    for j = w.j0, w.j1 do
        for i = w.i0, w.i1 do
            local idx = j * nx + i + 1
            if d[idx] > 0 and d[idx] < BIG / 2 then
                d[idx] = (d[idx] - 0.5) * cell
            end
        end
    end
    return d
end

-- chemins les moins chers depuis des cases de départ dans la fenêtre ; ok(idx) : case permise ; cost(idx) : poids
-- du pas vers cette case (nil : 1). Renvoie dist[idx] (m pondérés) et parent[idx]. tick : toutes les 200 cases
-- sorties du tas
local function spreadFrom(grid, w, sources, ok, cost, tick)
    local nx = grid.nx
    local cell = grid.cell
    local dist, parent = {}, {}
    local h = heapNew()
    for _, idx in ipairs(sources) do
        dist[idx] = 0
        heapPush(h, 0, idx)
    end
    local popped = 0
    while true do
        local k, idx = heapPop(h)
        if k == nil then
            break
        end
        popped = popped + 1
        if tick and popped % 200 == 0 then
            tick(200)
        end
        if k <= dist[idx] then
            local i = (idx - 1) % nx
            local j = (idx - 1 - i) / nx
            for dj = -1, 1 do
                for di = -1, 1 do
                    local ni, nj = i + di, j + dj
                    if (di ~= 0 or dj ~= 0) and ni >= w.i0 and ni <= w.i1 and nj >= w.j0 and nj <= w.j1 then
                        local nidx = nj * nx + ni + 1
                        if ok(nidx) then
                            local step = ((di ~= 0 and dj ~= 0) and SQ2 or 1) * cell
                            if cost ~= nil then
                                step = step * cost(nidx)
                            end
                            local nd = k + step
                            if nd < (dist[nidx] or huge) then
                                dist[nidx], parent[nidx] = nd, idx
                                heapPush(h, nd, nidx)
                            end
                        end
                    end
                end
            end
        end
    end
    return dist, parent
end

-- ------------------------------------------------------------------------------------------------------------
-- Plan : points de départ possibles
-- ------------------------------------------------------------------------------------------------------------
-- état de la pulvé après chaque point (comme la tâche) et points « simples » : sur un tour ou une ligne, en marche
-- avant, ni manœuvre, ni repère de demi-tour, ni baisse, ni levée
local function routeInfo(wps)
    local down, plain = {}, {}
    local state = false
    for i, w in ipairs(wps) do
        if w.lower then
            state = true
        end
        if w.raise then
            state = false
        end
        down[i] = state
        plain[i] = (w.kind == "headland" or w.kind == "row") and not w.reverse and not w.liveTurn and w.maneuver == nil
            and not w.lower and not w.raise and not w.corner
    end
    for i = 1, #wps do
        local nxt = wps[i + 1]
        if nxt == nil or nxt.reverse or nxt.liveTurn or nxt.maneuver ~= nil then
            plain[i] = false
        end
    end
    return down, plain
end

-- ------------------------------------------------------------------------------------------------------------
-- Largeur laissée à chaque bras, couverture d'une passe
-- ------------------------------------------------------------------------------------------------------------
-- demi-largeur que le bord et les îlots laissent du côté (ux, uz) depuis (x, z) ; sans FieldPlanArms : la place autour
local function sideHalf(ctx, x, z, ux, uz, clrHere)
    local half = ctx.half
    local A = FPPlanArms
    if A == nil or A.rayHit == nil or ctx.edges == nil then
        return min(half, (clrHere or half) + 0.5)
    end
    local free = half
    local t, count = A.rayHit(ctx.edges, x, z, ux, uz)
    if count % 2 == 1 and t < half then
        free = min(free, t + N.EDGE_KEEP)
    end
    for _, ie in ipairs(ctx.islandEdges) do
        local ti, ci = A.rayHit(ie, x, z, ux, uz)
        if ci % 2 == 1 then
            free = 0
        elseif ti < free then
            free = max(0, ti)
        end
    end
    return free
end

-- cases faites par la partie utile d'une passe : pts[k] = { x, z, hl, hr } pour k de k0 à k1 (nil : jusqu'au
-- dernier). apply = false : compte seulement. Renvoie cases gagnées (non faites -> faites), cases repassées, cases
-- hors champ touchées
local function stampPass(grid, cnt, pts, k0, apply, k1)
    local nx = grid.nx
    local cell = grid.cell
    local seen = {}
    local gained, again, outside = 0, 0, 0
    for k = k0, (k1 or #pts) - 1 do
        local a, b = pts[k], pts[k + 1]
        local dx, dz = b.x - a.x, b.z - a.z
        local l = sqrt(dx * dx + dz * dz)
        if l > 1e-6 then
            dx, dz = dx / l, dz / l
            local lx, lz = dz, -dx -- gauche du sens de marche
            local hl, hr = min(a.hl, b.hl), min(a.hr, b.hr)
            local reach = max(hl, hr)
            local i1 = max(0, floor((min(a.x, b.x) - reach - grid.x0) / cell))
            local i2 = min(nx - 1, floor((max(a.x, b.x) + reach - grid.x0) / cell))
            local j1 = max(0, floor((min(a.z, b.z) - reach - grid.z0) / cell))
            local j2 = min(grid.nz - 1, floor((max(a.z, b.z) + reach - grid.z0) / cell))
            for j = j1, j2 do
                local cz = grid.z0 + (j + 0.5) * cell
                for i = i1, i2 do
                    local idx = j * nx + i + 1
                    if not seen[idx] then
                        local cx = grid.x0 + (i + 0.5) * cell
                        local along = (cx - a.x) * dx + (cz - a.z) * dz
                        if along >= -0.5 * cell and along <= l + 0.5 * cell then
                            local lat = (cx - a.x) * lx + (cz - a.z) * lz
                            if lat <= hl and lat >= -hr then
                                seen[idx] = true
                                local c = cnt[idx]
                                if c < 0 then
                                    if c == -1 then
                                        outside = outside + 1
                                    end
                                    if apply then
                                        cnt[idx] = c - 1
                                    end
                                else
                                    if c == 0 then
                                        gained = gained + 1
                                    elseif c == 1 then
                                        again = again + 1
                                    end
                                    if apply then
                                        cnt[idx] = c + 1
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return gained, again, outside
end
N.stampPass = stampPass

-- ------------------------------------------------------------------------------------------------------------
-- Une zone -> une passe
-- ------------------------------------------------------------------------------------------------------------
-- unité de calcul : avec ctx.call, le résultat (une table) est gardé d'une image à l'autre ; sinon appel simple
local function unit(ctx, sig, fn, ...)
    if ctx.call ~= nil then
        return ctx.call(sig, fn, ...)
    end
    return fn(...)
end

-- fond ramené au milieu du passage : de case en case vers plus de place, sans reculer de plus de 2 x clrEnd
-- (au fond d'un passage à bout plat, toutes les cases ont la même place : celle du coin serait prise)
local function centred(grid, w, clr, inZone, clrEnd, t, dm, deep)
    local nx = grid.nx
    local cur = t
    while true do
        local i = (cur - 1) % nx
        local j = (cur - 1 - i) / nx
        local best, bestClr = nil, clr[cur]
        for dj = -1, 1 do
            for di = -1, 1 do
                local ni, nj = i + di, j + dj
                if (di ~= 0 or dj ~= 0) and ni >= w.i0 and ni <= w.i1 and nj >= w.j0 and nj <= w.j1 then
                    local nidx = nj * nx + ni + 1
                    if inZone[nidx] and (dm[nidx] or 0) >= deep - 2 * clrEnd and (clr[nidx] or 0) > bestClr + 1e-9 then
                        best, bestClr = nidx, clr[nidx]
                    end
                end
            end
        end
        if best == nil then
            return cur
        end
        cur = best
    end
end

-- angle entre le sens du plan au point i et la fin du chemin qui revient du fond (0 = la machine sort de la zone
-- dans le sens du plan ; elle y est entrée en marche arrière, dos à la zone)
local function angleAt(grid, wps, lookN, i, idx, par)
    local q = idx
    for _ = 1, lookN do
        if par[q] == nil then
            break
        end
        q = par[q]
    end
    local qx, qz = centerOf(grid, q)
    local p, nxt = wps[i], wps[i + 1]
    local ux, uz = nxt.x - p.x, nxt.z - p.z
    local ul = sqrt(ux * ux + uz * uz)
    local vx, vz = p.x - qx, p.z - qz
    local vl = sqrt(vx * vx + vz * vz)
    if ul < 1e-6 or vl < 1.5 * grid.cell then
        return nil
    end
    return math.acos(max(-1, min(1, (ux * vx + uz * vz) / (ul * vl))))
end

local function lookAhead(ctx, grid)
    return max(3, ceil(max(ctx.radius, 4) / grid.cell))
end

-- poids d'une case pour les chemins : au milieu des passages
local function pathRules(ctx, cnt, clr)
    local cap = max(ctx.half, N.CLEAR_MIN + 1)
    local function okCell(idx)
        return cnt[idx] >= 0 and (clr[idx] or 0) >= N.CLEAR_MIN
    end
    local function costCell(idx)
        local c = min(clr[idx] or 0, cap)
        return 1 + N.CENTER_W * (cap - c) / cap
    end
    return okCell, costCell
end

-- unité 1 d'une zone : place autour, profondeur depuis le déjà fait, fond de la passe.
-- Renvoie { inZone, why } (zone laissée) ou { w, clr, inZone, clrEnd, tip }
function N.zonePlace(ctx, grid, cnt, zone)
    local nx = grid.nx
    local cell = grid.cell
    local half, R = ctx.half, ctx.radius
    -- fenêtre : la zone et de quoi rejoindre le plan autour
    local pad = ceil((half + 3 * R + 10) / cell)
    local w = { i0 = max(0, zone.i0 - pad), i1 = min(nx - 1, zone.i1 + pad), j0 = max(0, zone.j0 - pad), j1 = min(grid.nz - 1, zone.j1 + pad) }
    local clr = N.clearance(grid, cnt, w, ctx.tick)
    -- profondeur de chaque case de la zone depuis le déjà fait
    local inZone = {}
    for _, idx in ipairs(zone.cells) do
        inZone[idx] = true
    end
    local mouth = {}
    for _, idx in ipairs(zone.cells) do
        local i = (idx - 1) % nx
        local j = (idx - 1 - i) / nx
        local touch = (i > 0 and cnt[idx - 1] >= 1) or (i < nx - 1 and cnt[idx + 1] >= 1) or (j > 0 and cnt[idx - nx] >= 1)
            or (j < grid.nz - 1 and cnt[idx + nx] >= 1)
        if touch then
            mouth[#mouth + 1] = idx
        end
    end
    if #mouth == 0 then
        return { inZone = inZone, why = "ne touche aucune partie faite du champ" }
    end
    local depth = spreadFrom(grid, w, mouth, function(idx)
        return inZone[idx] == true
    end, nil, ctx.tick)
    -- fond de la passe : la case la plus profonde qui garde assez de place autour, la mieux centrée
    local clrMax, depthMax = 0, 0
    for _, idx in ipairs(zone.cells) do
        clrMax = max(clrMax, clr[idx] or 0)
        depthMax = max(depthMax, depth[idx] or 0)
    end
    if depthMax < N.DEPTH_MIN then
        return { inZone = inZone, why = string.format("pas assez profonde (%.0f m)", depthMax) }
    end
    if clrMax < N.CLEAR_MIN then
        return { inZone = inZone, why = string.format("trop étroite pour la machine (%.1f m de place au plus large)", clrMax) }
    end
    if clrMax > N.WIDE * half then
        return { inZone = inZone, why = string.format("plus large que la rampe (%.0f m de place au plus large) : pas une zone étroite", clrMax) }
    end
    local clrEnd = max(N.CLEAR_MIN, min(N.CLEAR_END, 0.5 * clrMax))
    local deepest = 0
    for _, idx in ipairs(zone.cells) do
        if (clr[idx] or 0) >= clrEnd and (depth[idx] or 0) > deepest then
            deepest = depth[idx]
        end
    end
    local tip, tipClr = nil, -1
    for _, idx in ipairs(zone.cells) do
        if (clr[idx] or 0) >= clrEnd and (depth[idx] or 0) >= deepest - 2 and clr[idx] > tipClr then
            tip, tipClr = idx, clr[idx]
        end
    end
    if tip == nil or deepest < N.DEPTH_MIN then
        return { inZone = inZone, why = string.format("pas assez profonde là où la machine passe (%.0f m)", deepest) }
    end
    tip = centred(grid, w, clr, inZone, clrEnd, tip, depth, deepest)
    return { w = w, clr = clr, inZone = inZone, clrEnd = clrEnd, tip = tip }
end

-- unité 2 d'une zone : chemins depuis le fond, au milieu des passages, et points du plan d'où partir (les 8
-- meilleurs). Renvoie { parent, cands = { { i, idx, theta, score } ... } }
function N.zonePaths(ctx, grid, cnt, st, place)
    local R = ctx.radius
    local wps = ctx.wps
    local okCell, costCell = pathRules(ctx, cnt, place.clr)
    local dist, parent = spreadFrom(grid, place.w, { place.tip }, okCell, costCell, ctx.tick)
    local lookN = lookAhead(ctx, grid)
    local all = {}
    for idx, i in pairs(st.route) do
        local g = dist[idx]
        if g ~= nil and st.plain[i] and not st.used[i] then
            local theta = angleAt(grid, wps, lookN, i, idx, parent)
            if theta ~= nil and theta <= math.rad(N.ANGLE_MAX) then
                all[#all + 1] = { i = i, idx = idx, theta = theta, score = g + N.ANGLE_W * R * theta }
            end
        end
    end
    table.sort(all, function(a, b)
        if a.score ~= b.score then
            return a.score < b.score
        end
        return a.i < b.i
    end)
    local cands = {}
    for c = 1, min(#all, 8) do
        cands[c] = all[c]
    end
    return { parent = parent, cands = cands }
end

-- unité : fond vu depuis l'entrée e d'un départ : dans un passage ouvert des deux bouts, la passe va jusqu'à l'autre
-- bout au lieu de s'arrêter au milieu. Renvoie {} (même fond) ou { dist, parent } (chemins depuis l'autre fond)
function N.zoneFar(ctx, grid, cnt, zone, place, e)
    local clr, inZone, clrEnd = place.clr, place.inZone, place.clrEnd
    local far = {}
    local d2 = spreadFrom(grid, place.w, { e }, function(idx)
        return inZone[idx] == true
    end, nil, ctx.tick)
    local deep2 = 0
    for _, idx in ipairs(zone.cells) do
        if (clr[idx] or 0) >= clrEnd and (d2[idx] or 0) > deep2 then
            deep2 = d2[idx]
        end
    end
    local tip2, tipClr2 = nil, -1
    for _, idx in ipairs(zone.cells) do
        if (clr[idx] or 0) >= clrEnd and (d2[idx] or 0) >= deep2 - 2 and clr[idx] > tipClr2 then
            tip2, tipClr2 = idx, clr[idx]
        end
    end
    if tip2 ~= nil then
        tip2 = centred(grid, place.w, clr, inZone, clrEnd, tip2, d2, deep2)
    end
    if tip2 ~= nil and tip2 ~= place.tip then
        local okCell, costCell = pathRules(ctx, cnt, clr)
        far.dist, far.parent = spreadFrom(grid, place.w, { tip2 }, okCell, costCell, ctx.tick)
    end
    return far
end

-- unité : un essai de passe depuis un départ possible. Renvoie { pass } ou { why }
function N.tryBuild(ctx, grid, cnt, st, clr, parent, cand)
    local pass, why = N.build(ctx, grid, cnt, st, clr, parent, cand)
    return { pass = pass, why = why }
end

-- st = { down, plain, route (case -> point du plan), used (points déjà pris) } ; tag : début des signatures des
-- unités de cette zone. Renvoie la passe, ou nil et la raison
function N.passFor(ctx, grid, cnt, zone, st, tag)
    tag = tag or "zone"
    local place = unit(ctx, tag .. "|place", N.zonePlace, ctx, grid, cnt, zone)
    st.inZone = place.inZone
    st.clrEnd = place.clrEnd or N.CLEAR_MIN
    if place.why ~= nil then
        return nil, place.why
    end
    local paths = unit(ctx, tag .. "|chemins", N.zonePaths, ctx, grid, cnt, st, place)
    if #paths.cands == 0 then
        return nil, "aucun tour ni ligne du plan ne s'éloigne de la zone à côté d'elle (pas de point d'où y reculer)"
    end
    local lookN = lookAhead(ctx, grid)
    local farOf = {}
    local why = "?"
    for c = 1, #paths.cands do
        local cand = paths.cands[c]
        local par = paths.parent
        local e = cand.idx
        while e ~= nil and not place.inZone[e] do
            e = paths.parent[e]
        end
        if e ~= nil then
            local far = farOf[e]
            if far == nil then
                far = unit(ctx, string.format("%s|bout|%d", tag, e), N.zoneFar, ctx, grid, cnt, zone, place, e)
                farOf[e] = far
            end
            if far.parent ~= nil and far.dist[cand.idx] ~= nil then
                local theta = angleAt(grid, ctx.wps, lookN, cand.i, cand.idx, far.parent)
                if theta ~= nil and theta <= math.rad(N.ANGLE_MAX) then
                    par = far.parent
                    cand = { i = cand.i, idx = cand.idx, theta = theta }
                end
            end
        end
        local try = unit(ctx, string.format("%s|passe|%d", tag, c), N.tryBuild, ctx, grid, cnt, st, place.clr, par, cand)
        if try.pass ~= nil then
            return try.pass
        end
        why = try.why
    end
    return nil, why
end

-- passe depuis un point de départ possible : trajet, raccord, contrôles
function N.build(ctx, grid, cnt, st, clr, parent, cand)
    local half, R = ctx.half, ctx.radius
    local wps = ctx.wps
    local cell = grid.cell
    -- 1. trajet relevé sur la grille, du plan vers le fond (sens du recul)
    local raw = {}
    local q = cand.idx
    while q ~= nil do
        local x, z = centerOf(grid, q)
        raw[#raw + 1] = { x = x, z = z }
        q = parent[q]
    end
    local line, len = resample(soften(soften(simplify(raw, N.SIMPLIFY))), N.STEP)
    local kMax = floor(N.LEN_MAX / N.STEP) + 1
    for k = #line, kMax + 1, -1 do
        line[k] = nil
    end
    -- fin du trajet remise dans l'axe : la case du fond peut être de côté (fond plat) ; les derniers mètres sont
    -- refaits tout droit dans le sens du trajet, tant qu'il reste la place voulue autour, sans sortir de la zone
    local cut = ceil(1.5 * st.clrEnd / N.STEP)
    if #line >= 3 then
        if #line - cut >= 5 then
            for k = #line, #line - cut + 1, -1 do
                line[k] = nil
            end
        end
        local p0, p1 = line[max(1, #line - 3)], line[#line]
        local dx, dz = p1.x - p0.x, p1.z - p0.z
        local dl = sqrt(dx * dx + dz * dz)
        if dl > 1e-6 then
            dx, dz = dx / dl, dz / dl
            for _ = 1, cut + ceil(2.5 * st.clrEnd / N.STEP) do
                local last = line[#line]
                local x, z = last.x + dx * N.STEP, last.z + dz * N.STEP
                local idx = cellOf(grid, x, z)
                if idx == nil or not st.inZone[idx] or (clr[idx] or 0) < st.clrEnd then
                    break
                end
                line[#line + 1] = { x = x, z = z }
            end
        end
        len = (#line - 1) * N.STEP
    end
    -- 2. raccord : il quitte le trajet a m après son début, et au moins IN_ZONE m dans la zone (là le trajet suit le
    -- milieu du passage ; avant, il traverse du déjà fait sans forme utile), et rejoint le plan b m plus loin que le
    -- point trouvé, dans le sens du plan
    local tanHalf = math.tan(cand.theta / 2)
    local a = max(R * tanHalf, 0.75 * R) + 1
    if len < a + N.WORK_MIN then
        return nil, string.format("trajet trop court (%.0f m) pour le raccord", len)
    end
    local kA = min(#line - 1, max(2, floor(a / N.STEP + 0.5) + 1))
    for k = 1, #line do
        local idx = cellOf(grid, line[k].x, line[k].z)
        if idx ~= nil and st.inZone[idx] then
            local kIn = k + ceil(N.IN_ZONE / N.STEP)
            if kIn > kA and (#line - kIn) * N.STEP >= N.WORK_MIN then
                kA = kIn
            end
            break
        end
    end
    local keep = limitTurn(line, kA, R)
    for k = #line, keep + 1, -1 do
        line[k] = nil
    end
    if (#line - kA) * N.STEP < N.WORK_MIN then
        return nil, "trajet trop tordu pour le rayon de braquage"
    end
    local pA = line[kA]
    local hA = headingOf(line[kA + 1], pA) -- sens de la sortie (du fond vers le plan)
    local function usable(i)
        return i >= 1 and st.plain[i] and not st.used[i]
    end
    local function straight(i)
        -- virage du plan au point i (entre i - 1 -> i et i -> i + 1)
        local p0, p1, p2 = wps[i - 1], wps[i], wps[i + 1]
        if p0 == nil or p2 == nil then
            return false
        end
        return abs(wrapAngle(headingOf(p1, p2) - headingOf(p0, p1))) <= math.rad(N.TURN_MAX)
    end
    -- point de départ et de retour essayé de plus en plus loin sur le plan, jusqu'à un raccord sans boucle
    local s, link = nil, nil
    local why = "pas assez de ligne droite après le point trouvé"
    local sTry = cand.i
    local acc = 0
    for try = 0, 3 do
        local b = R * tanHalf + N.LEAD + try * R
        while acc < b and usable(sTry + 1) and straight(sTry) do
            acc = acc + dist2(wps[sTry], wps[sTry + 1])
            sTry = sTry + 1
        end
        if acc < (try == 0 and 0.5 or 1) * b then
            break
        end
        if not straight(sTry) then
            why = "le plan tourne là où la passe le rejoindrait"
            break
        end
        local pS = wps[sTry]
        local pts, linkLen = ctx.dubins(pA, hA, pS, headingOf(pS, wps[sTry + 1]), R, N.STEP)
        local direct = dist2(pS, pA)
        if pts ~= nil and #pts >= 2 and linkLen <= N.LINK_RATIO * direct + N.LINK_SLACK then
            s, link = sTry, pts
            break
        end
        why = string.format("raccord impossible sans boucle (%.0f m pour %.0f m)", linkLen or 0, direct)
    end
    if link == nil then
        return nil, why
    end
    -- 3. trace entière, du point de départ vers le fond (sens du recul) : raccord à l'envers, puis trajet. Le dernier
    -- point du raccord est le point de départ lui-même : pas repris
    local pS = wps[s]
    local pts = {}
    for k = #link - 1, 1, -1 do
        if #pts > 0 or dist2(link[k], pS) >= N.MIN_GAP then
            pts[#pts + 1] = { x = link[k].x, z = link[k].z }
        end
    end
    pts[#pts + 1] = { x = pA.x, z = pA.z }
    local nLink = #pts
    for k = kA + 1, #line do
        pts[#pts + 1] = { x = line[k].x, z = line[k].z }
    end
    -- 4. la machine reste dans le champ avec de la place, pas d'obstacle sur son trajet
    local stop = #pts
    for k, p in ipairs(pts) do
        local idx = cellOf(grid, p.x, p.z)
        local c = idx ~= nil and clr[idx] or nil
        if idx == nil or cnt[idx] < 0 or c == nil or c < N.CLEAR_MIN - cell then
            if k <= nLink then
                return nil, "raccord trop près du bord"
            end
            stop = k - 1
            break
        end
        p.clr = c
        if ctx.obstacleAt ~= nil then
            local what = ctx.obstacleAt(p.x, p.z, N.BODY, ctx.obstacleHigh)
            if what ~= nil then
                if k <= nLink then
                    return nil, string.format("obstacle sur le raccord (%s)", tostring(what))
                end
                stop = k - 1 - ceil(N.BODY_STOP / N.STEP)
                break
            end
        end
    end
    for k = #pts, stop + 1, -1 do
        pts[k] = nil
    end
    -- au fond du recul, l'arrière de la machine dépasse le dernier point : il reste dans le champ (BODY m de place de
    -- chaque côté), sans obstacle
    local rear = max(0, tonumber(ctx.rear) or 0) + N.REAR_KEEP
    while #pts > nLink + 1 do
        local p, o = pts[#pts], pts[#pts - 1]
        local dx, dz = p.x - o.x, p.z - o.z
        local l = sqrt(dx * dx + dz * dz)
        local free = l > 1e-6
        if free then
            dx, dz = dx / l, dz / l
            local u = 0
            while free and u < rear do
                u = min(rear, u + cell)
                local x, z = p.x + dx * u, p.z + dz * u
                local idx = cellOf(grid, x, z)
                if idx == nil or cnt[idx] < 0 or (clr[idx] or 0) < N.BODY then
                    free = false
                elseif ctx.obstacleAt ~= nil and ctx.obstacleAt(x, z, N.BODY, ctx.obstacleHigh) ~= nil then
                    free = false
                end
            end
        end
        if free then
            break
        end
        pts[#pts] = nil
    end
    -- 5. pulvé en marche du fond jusqu'à la sortie de la zone non faite. La baisse est sur le premier point en marche
    -- avant : le morceau entre le fond et lui n'est pas compté
    local wIdx = nil
    for k, p in ipairs(pts) do
        local idx = cellOf(grid, p.x, p.z)
        if idx ~= nil and st.inZone[idx] then
            wIdx = max(1, k - 1)
            break
        end
    end
    local kLow = #pts - 1
    if wIdx == nil or wIdx >= kLow then
        return nil, "le trajet n'entre pas dans la zone"
    end
    local workLen = 0
    for k = wIdx, kLow - 1 do
        workLen = workLen + dist2(pts[k], pts[k + 1])
    end
    if workLen < N.WORK_MIN then
        return nil, string.format("passe utile trop courte (%.0f m)", workLen)
    end
    -- 6. largeur laissée à chaque bras, surface gagnée
    for k = wIdx, #pts do
        local p = pts[k]
        local o = pts[k + 1] ~= nil and pts[k + 1] or pts[k - 1]
        local dx, dz = o.x - p.x, o.z - p.z
        if pts[k + 1] == nil then
            dx, dz = -dx, -dz
        end
        local l = sqrt(dx * dx + dz * dz)
        dx, dz = dx / l, dz / l
        p.hl = sideHalf(ctx, p.x, p.z, dz, -dx, p.clr)
        p.hr = sideHalf(ctx, p.x, p.z, -dz, dx, p.clr)
    end
    local gained = stampPass(grid, cnt, pts, wIdx, false, kLow)
    local ca = cell * cell
    if gained * ca < N.GAIN_MIN then
        return nil, string.format("gain trop petit (%.0f m²)", gained * ca)
    end
    return { s = s, pts = pts, wIdx = wIdx, kLow = kLow, nLink = nLink, theta = cand.theta, work = workLen, from = cand.i }
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale
-- ------------------------------------------------------------------------------------------------------------
-- unité : pose d'une passe. Ses cases sont comptées faites dans cnt, les totaux cov suivent, et ce qu'il reste de la
-- zone (autre bout d'un passage, autre branche) est relevé. SEUL endroit où cnt et cov sont changés : fait une fois.
-- Renvoie { gain (m²), rest = { zone... } }
function N.settle(ctx, grid, cnt, cov, pass, zone, skip)
    local ca = grid.cell * grid.cell
    local gained, again, outside = stampPass(grid, cnt, pass.pts, pass.wIdx, true, pass.kLow)
    if cov ~= nil then
        cov.worked = cov.worked + gained * ca
        cov.missed = cov.missed - gained * ca
        cov.overlap = cov.overlap + again * ca
        cov.outside = cov.outside + outside * ca
    end
    return { gain = gained * ca, rest = N.zones(grid, cnt, skip, zone.cells, N.AREA_MIN, ctx.tick) }
end

-- unité : zones non faites de tout le champ
function N.allZones(ctx, grid, cnt)
    return N.zones(grid, cnt, {}, nil, N.AREA_MIN, ctx.tick)
end

-- cnt (grille de couverture du plan) et cov (ses totaux) sont mis à jour avec les passes ajoutées (unité « pose »).
-- Hors des unités, rien de gardé n'est changé : cette fonction peut être rejouée depuis son début (calcul étalé)
function N.compute(ctx, grid, cnt, cov)
    local res = { passes = {}, logs = {}, gained = 0 }
    local function log(fmt, ...)
        res.logs[#res.logs + 1] = string.format(fmt, ...)
    end
    local wps = ctx.wps
    if not N.ON or type(wps) ~= "table" or #wps < 4 or type(ctx.dubins) ~= "function" or (tonumber(ctx.half) or 0) < N.CLEAR_MIN + 1 then
        return res
    end
    local A = FPPlanArms
    if A ~= nil and A.edgesOf ~= nil then
        ctx.edges = A.edgesOf(ctx.boundary)
        ctx.islandEdges = {}
        for _, isl in ipairs(ctx.islands or {}) do
            ctx.islandEdges[#ctx.islandEdges + 1] = A.edgesOf(isl)
        end
    end
    local down, plain = routeInfo(wps)
    local st = { down = down, plain = plain, route = {}, used = {} }
    for i, w in ipairs(wps) do
        if plain[i] then
            local idx = cellOf(grid, w.x, w.z)
            if idx ~= nil and st.route[idx] == nil then
                st.route[idx] = i
            end
        end
    end
    local ca = grid.cell * grid.cell
    local tag = "etroit|" .. tostring(ctx.id or 1)
    local skip = {}
    -- file : copie (la liste rendue par l'unité est gardée telle quelle d'une image à l'autre)
    local queue = {}
    for k, z in ipairs(unit(ctx, tag .. "|zones", N.allZones, ctx, grid, cnt)) do
        queue[k] = z
    end
    log("passes étroites : %d zone(s) non faite(s) d'au moins %d m²", #queue, N.AREA_MIN)
    local looked = 0
    while #queue > 0 and looked < N.MAX_ZONES and #res.passes < N.MAX_PASSES do
        local zone = queue[1]
        for k = 1, #queue do
            queue[k] = queue[k + 1]
        end
        looked = looked + 1
        local zx, zz = centerOf(grid, zone.cells[1])
        local zTag = string.format("%s|z%d", tag, looked)
        local pass, why = N.passFor(ctx, grid, cnt, zone, st, zTag)
        if pass == nil then
            log("zone étroite de %.0f m² vers (%.0f, %.0f) laissée : %s", zone.n * ca, zx, zz, tostring(why))
            for _, idx in ipairs(zone.cells) do
                skip[idx] = true
            end
        else
            local posed = unit(ctx, zTag .. "|pose", N.settle, ctx, grid, cnt, cov, pass, zone, skip)
            pass.n = #res.passes + 1
            pass.gain = posed.gain
            res.passes[pass.n] = pass
            res.gained = res.gained + pass.gain
            for i = pass.from - 1, pass.s + 1 do
                st.used[i] = true
            end
            local tip = pass.pts[#pass.pts]
            local total = 0
            for k = 1, #pass.pts - 1 do
                total = total + dist2(pass.pts[k], pass.pts[k + 1])
            end
            total = total + dist2(wps[pass.s], pass.pts[1])
            log("passe étroite %d : zone de %.0f m², départ et retour au point %d du plan (angle %.0f°), recul de %.0f m jusqu'à (%.1f, %.1f), raccord %d point(s), %.0f m utiles en ressortant, +%.0f m² faits",
                pass.n, zone.n * ca, pass.s, math.deg(pass.theta), total, tip.x, tip.z, pass.nLink, pass.work, pass.gain)
            -- ce qu'il reste de la zone repasse dans la file
            for _, z in ipairs(posed.rest) do
                queue[#queue + 1] = z
            end
        end
    end
    log("passes étroites : %d passe(s) ajoutée(s), +%.0f m² faits", #res.passes, res.gained)
    return res
end

-- ------------------------------------------------------------------------------------------------------------
-- Passes glissées dans le plan
-- ------------------------------------------------------------------------------------------------------------
local function copyPoint(w)
    local c = {}
    for k, v in pairs(w) do
        c[k] = v
    end
    return c
end

-- nouvelle liste de points : le plan d'origine avec les passes aux bons endroits (wps et ses points ne sont pas changés)
function N.splice(wps, passes)
    local byS = {}
    for _, p in ipairs(passes or {}) do
        byS[p.s] = p
    end
    local down = routeInfo(wps)
    local out = {}
    for i, w in ipairs(wps) do
        local p = byS[i]
        if p == nil then
            out[#out + 1] = w
        else
            local wasDown = down[i]
            local row = N.ROW_BASE + p.n
            -- point de départ : pulvé coupée
            local c = copyPoint(w)
            c.raise = true
            c.narrowStart = p.n
            out[#out + 1] = c
            -- marche arrière sur la trace jusqu'au fond, pulvé coupée
            for _, q in ipairs(p.pts) do
                out[#out + 1] = { x = q.x, z = q.z, kind = "turn", row = row, lower = false, raise = false, reverse = true, narrow = p.n }
            end
            -- marche avant sur la même trace : pulvé en marche du premier point après le fond jusqu'à la sortie de la
            -- zone, puis raccord pulvé coupée
            local kLow = #p.pts - 1
            for k = kLow, 1, -1 do
                local q = p.pts[k]
                out[#out + 1] = { x = q.x, z = q.z, kind = k >= p.wIdx and "headland" or "link", row = row, lower = k == kLow, raise = k == p.wIdx,
                    reverse = false, narrow = p.n }
            end
            -- retour au point de départ, dans le sens du plan : pulvé remise, le plan continue
            local e = copyPoint(w)
            e.reverse = false
            e.lower = wasDown or w.lower == true
            e.raise = false
            e.narrowBack = p.n
            out[#out + 1] = e
        end
    end
    return out
end

return N
