-- ============================================================================================================
-- FarmPilot : FieldPlanTreeShift.lua
-- Plan du champ : le 1er tour de fourrière s'écarte des arbres, poteaux et bâtiments du bord du champ.
-- 19/11/2026 (1.1.6.0).
--
-- Cas (Lexion champ 80, 1.1.5.8) : la coupe déborde de 20 cm au-delà du bord ; un arbre au ras du champ, la Lexion
-- le tape sur le 1er tour (« obstacle durant le chemin »).
--
-- Règle :
-- - au calcul du plan, le long du 1er tour (points tous les STEP m), le bord extérieur de l'outil est sondé (boîte
--   d'obstacle fixe de FieldPlanBorder : arbre, haie, clôture, bâtiment, de 0,6 à 3,2 m au-dessus du sol ; les
--   véhicules ne comptent pas) ;
-- - un obstacle touché : le tour s'écarte vers l'intérieur du champ, par pas de SHIFT_STEP m, jusqu'à ce que l'outil
--   passe (au plus SHIFT_MAX m), avec une pente douce avant et après (RAMP m de long par m d'écart) ;
-- - seul ce morceau du tour bouge ; le reste du plan est inchangé (la culture au pied de l'arbre reste debout) ;
-- - hors jeu (pas de sonde) : rien ne change ;
-- - traces [FP-Plan] : nombre d'endroits écartés, écart maxi, nom de l'obstacle.
-- - (26/11, Lexion champ 80, 1.4.0.7 : deux arbres à 3 m À L'INTÉRIEUR du contour lu, coupe dans l'arbre) le contour
--   du jeu passe parfois derrière les arbres du bord : toute la moitié extérieure de la coupe est sondée (du bout
--   jusqu'à INNER m de la ligne de conduite), sans trou entre deux sondes (STEP et pas de côté = côté de la boîte).
--
-- Branché par : FieldPlanGenerator.lua (après les fourrières, input.obstacleAt) ; AutonomousFieldWorkTeam.lua
-- (makeInput : FPPlanBorder.obstacleAt). Chargé par register.lua (liste FieldPlan, avant FieldPlanGenerator).
-- ============================================================================================================

FPPlanTreeShift = {}
local S = FPPlanTreeShift

S.STEP = 0.9          -- m entre deux points sondés (côté de la boîte : aucun trou le long du tour)
S.PROBE_HALF = 0.45   -- m : demi-côté de la boîte de sonde
S.PROBES = { 0.0, 0.35 } -- m vers l'extérieur depuis le bord extérieur de l'outil (bord et bout de la coupe : -0,45 à +0,8 m)
S.SHIFT_STEP = 0.5    -- m d'écart essayés à la fois
S.SHIFT_MAX = 6.5     -- m d'écart au plus
S.HIGH = 4.5          -- m : haut de la sonde si la hauteur de l'attelage est inconnue
S.HIGH_MARGIN = 0.3   -- m au-dessus de l'attelage (27/11 : hauteur lue sur la machine et ses outils)
S.INNER = 1.5         -- m de la ligne de conduite : la coupe est sondée de là jusqu'à son bout extérieur
S.RAMP = 4.0          -- m de long par m d'écart (entrée et sortie de l'écart)

local sqrt, max, abs = math.sqrt, math.max, math.abs

local function signedArea(pts)
    local a = 0
    local n = #pts
    for i = 1, n do
        local p, q = pts[i], pts[i % n + 1]
        a = a + p.x * q.z - q.x * p.z
    end
    return a / 2
end

-- points tous les STEP m au plus (points d'origine gardés avec leurs champs)
local function densify(path, step)
    local out = {}
    local n = #path
    for i = 1, n do
        local p, q = path[i], path[i % n + 1]
        out[#out + 1] = p
        local d = sqrt((q.x - p.x) ^ 2 + (q.z - p.z) ^ 2)
        local k = math.floor(d / step)
        for j = 1, k - 1 do
            local t = j / k
            out[#out + 1] = { x = p.x + (q.x - p.x) * t, z = p.z + (q.z - p.z) * t }
        end
    end
    return out
end

-- normale vers l'intérieur au point i (boucle fermée)
local function inward(pts, i, sign)
    local n = #pts
    local a, b = pts[(i - 2) % n + 1], pts[i % n + 1]
    local dx, dz = b.x - a.x, b.z - a.z
    local l = sqrt(dx * dx + dz * dz)
    if l < 1e-6 then
        return 0, 0
    end
    dx, dz = dx / l, dz / l
    return -dz * sign, dx * sign
end

-- path : 1er tour (boucle fermée), width : largeur de l'outil ; obstacleAt(x, z, half) -> nom ou nil
-- vehHigh (facultatif) : hauteur de l'attelage en m ; field (facultatif) : contour du champ
-- rend le nouveau tour (ou path s'il ne change pas), le nombre d'endroits écartés, l'écart maxi, un nom d'obstacle,
-- la hauteur sondée
function S.apply(path, width, obstacleAt, vehHigh, field)
    local high = (vehHigh ~= nil and vehHigh > 0) and (vehHigh + S.HIGH_MARGIN) or S.HIGH
    if type(obstacleAt) ~= "function" or path == nil or #path < 3 then
        return path, 0, 0, nil, high
    end
    local pts = densify(path, S.STEP)
    local n = #pts
    local sign = signedArea(pts) >= 0 and 1 or -1
    local half = width / 2
    local need, nx, nz = {}, {}, {}
    local anyName = nil
    local function blocked(i, s)
        local px, pz = pts[i].x, pts[i].z
        for _, t in ipairs(S.PROBES) do
            local d = half + t - s -- distance vers l'extérieur depuis la ligne de conduite
            local ok, name = pcall(obstacleAt, px - nx[i] * d, pz - nz[i] * d, S.PROBE_HALF, high)
            if ok and name ~= nil then
                return name
            end
        end
        -- moitié extérieure de la coupe, en dedans du bout (arbre à l'intérieur du contour lu)
        local t = half - 2 * S.PROBE_HALF
        while t >= S.INNER do
            local d = t - s
            local ok, name = pcall(obstacleAt, px - nx[i] * d, pz - nz[i] * d, S.PROBE_HALF, high)
            if ok and name ~= nil then
                return name
            end
            t = t - 2 * S.PROBE_HALF
        end
        return nil
    end
    local hits = 0
    for i = 1, n do
        nx[i], nz[i] = inward(pts, i, sign)
        need[i] = 0
        if nx[i] ~= 0 or nz[i] ~= 0 then
            local name = blocked(i, 0)
            if name ~= nil then
                anyName = anyName or name
                local s = S.SHIFT_STEP
                while s < S.SHIFT_MAX and blocked(i, s) ~= nil do
                    s = s + S.SHIFT_STEP
                end
                need[i] = math.min(s, S.SHIFT_MAX)
                hits = hits + 1
            end
        end
    end
    if hits == 0 then
        return path, 0, 0, nil, high
    end
    -- longueur cumulée (boucle) pour la pente
    local acc = { 0 }
    for i = 2, n do
        acc[i] = acc[i - 1] + sqrt((pts[i].x - pts[i - 1].x) ^ 2 + (pts[i].z - pts[i - 1].z) ^ 2)
    end
    local total = acc[n] + sqrt((pts[1].x - pts[n].x) ^ 2 + (pts[1].z - pts[n].z) ^ 2)
    local shift = {}
    local maxShift, places = 0, 0
    for i = 1, n do
        local s = 0
        for j = 1, n do
            if need[j] > 0 then
                local d = abs(acc[i] - acc[j])
                d = math.min(d, total - d)
                s = max(s, need[j] - d / S.RAMP)
            end
        end
        shift[i] = s
        maxShift = max(maxShift, s)
    end
    -- (28/11, semoir champ 58, pointe sud le long de la haie : l'écart vers « l'intérieur » d'un point de la pointe
    -- partait de l'autre côté, le 1er tour sortait du champ et coupait le coin) un point écarté reste toujours dans
    -- le tour d'origine ; sinon l'écart est réduit jusqu'à ce qu'il y reste (au pire le point ne bouge pas)
    local function inside(x, z)
        local c = false
        local m = #path
        local j = m
        for k = 1, m do
            local a, b = path[k], path[j]
            if ((a.z > z) ~= (b.z > z)) and (x < (b.x - a.x) * (z - a.z) / (b.z - a.z) + a.x) then
                c = not c
            end
            j = k
        end
        return c
    end
    -- et, contour du champ connu : le point écarté y reste, pas plus près du bord qu'avant
    local geo = FPPlanGeometry
    local function keeps(i, s)
        local x, z = pts[i].x + nx[i] * s, pts[i].z + nz[i] * s
        if not inside(x, z) then
            return false
        end
        if field ~= nil and geo ~= nil and #field >= 3 then
            if not geo.inside(field, x, z) then
                return false
            end
            local _, _, _, d1 = geo.project(field, x, z)
            local _, _, _, d0 = geo.project(field, pts[i].x, pts[i].z)
            if d1 ~= nil and d0 ~= nil and d1 < d0 - 0.05 then
                return false
            end
        end
        return true
    end
    for i = 1, n do
        local s = shift[i]
        while s > 0.01 and not keeps(i, s) do
            s = s - S.SHIFT_STEP
        end
        if s < shift[i] then
            shift[i] = math.max(0, s)
        end
    end
    maxShift = 0
    for i = 1, n do
        maxShift = max(maxShift, shift[i])
    end
    local out = {}
    local inShift = false
    for i = 1, n do
        local p = pts[i]
        if shift[i] > 0.01 then
            if not inShift then
                places = places + 1
            end
            inShift = true
            local q = { x = p.x + nx[i] * shift[i], z = p.z + nz[i] * shift[i] }
            for k, v in pairs(p) do
                if k ~= "x" and k ~= "z" then
                    q[k] = v
                end
            end
            out[i] = q
        else
            inShift = false
            out[i] = p
        end
    end
    return out, places, maxShift, anyName, high
end

return S
