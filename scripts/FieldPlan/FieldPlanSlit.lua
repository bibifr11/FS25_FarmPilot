-- ============================================================================================================
-- FarmPilot : FieldPlanSlit.lua
-- Fentes du contour d'un champ : petit trou relié au bord (« trou de serrure ») et allers-retours de largeur
-- quasi nulle retirés du contour (18/11/2026).
--
-- Règles appliquées :
-- - certains polygones de champ des cartes contournent un poteau, un pylône ou un arbre isolé par un trou relié au
--   bord par un pont de largeur nulle (le contour descend jusqu'à l'obstacle, en fait le tour et remonte sur ses
--   pas) : le plan voyait une fente du bord jusqu'à l'obstacle, les fourrières la contournaient et les lignes
--   disparaissaient (champ 5 du Mechet, poteau électrique) ;
-- - un petit trou (au plus HOLE_MAX m²) n'est JAMAIS relié au bord : il est retiré du contour (le poteau reste un
--   obstacle ponctuel pour la conduite) ;
-- - plus généralement, tout aller-retour dont l'entrée est plus étroite que WIDTH m et dont la largeur moyenne est
--   sous WIDTH m est retiré, si long qu'il soit ;
-- - un vrai bord n'est pas touché : chemin, haie, encoche plus large que WIDTH m, grand trou (étang, bosquet) relié
--   au bord ; les petits écarts près du bord (moins de MIN_LEN m) non plus ;
-- - pur calcul, déterministe ; traces privées « [FP-Plan] » (ADTraces).
--
-- Branché par : register.lua (liste FieldPlan, après FieldPlanGeometry) ; FieldPlanGround.lua (FG.shape : contour
-- du jeu et du sol continu) ; FieldPlanGenerator.lua (contour reçu, avant la simplification).
-- Testé hors jeu : tools/tests/fieldplan/test_fente_contour.lua.
-- ============================================================================================================

FPPlanSlit = {}
local S = FPPlanSlit

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
S.WIDTH = 1.0        -- m : entrée et largeur moyenne d'une fente
S.HOLE_MAX = 25.0    -- m² : trou au bout de la fente (poteau, pylône, arbre isolé)
S.MIN_LEN = 2.0      -- m : longueur minimale d'une fente (en dessous : petit écart du bord, laissé tel quel)
S.MAX_PASSES = 20    -- fentes retirées au plus par contour

local sqrt, abs = math.sqrt, math.abs

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function trace(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    local text = "[FP-Plan] " .. (ok and s or tostring(fmt))
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(text)
    end
end

local function dist(a, b)
    local dx, dz = b.x - a.x, b.z - a.z
    return sqrt(dx * dx + dz * dz)
end

local function cross(a, b)
    return a.x * b.z - b.x * a.z
end

-- plus longue fente qui part du sommet i : nombre de sommets k du bout (j = i + k), surface, longueur ; ou nil
local function slitFrom(pts, i)
    local n = #pts
    local a = pts[i]
    local s, len = 0, 0
    local best = nil
    for k = 1, n - 3 do
        local j = (i + k - 1) % n + 1
        local prev = pts[(i + k - 2) % n + 1]
        local b = pts[j]
        s = s + cross(prev, b)
        local d = dist(a, b)
        if d > len then
            len = d
        end
        if k >= 2 and d < S.WIDTH and len >= S.MIN_LEN then
            local area = abs(s + cross(b, a)) / 2
            if area <= S.HOLE_MAX + S.WIDTH * len then
                best = { k = k, area = area, len = len }
            end
        end
    end
    return best
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- contour {{x,z}} sans ses fentes (copie) ; nombre de fentes retirées ; name = nom pour les traces (ou nil)
function S.remove(poly, name)
    local pts = {}
    for i, p in ipairs(poly or {}) do
        pts[i] = { x = p.x, z = p.z, corner = p.corner }
    end
    local removed = 0
    while #pts >= 5 and removed < S.MAX_PASSES do
        local n = #pts
        local hit, at = nil, nil
        for i = 1, n do
            local f = slitFrom(pts, i)
            if f ~= nil and (hit == nil or f.k > hit.k) then
                hit, at = f, i
            end
        end
        if hit == nil then
            break
        end
        local a = pts[at]
        local drop = {}
        for k = 1, hit.k - 1 do
            drop[(at + k - 1) % n + 1] = true
        end
        local out = {}
        for i = 1, n do
            if not drop[i] then
                out[#out + 1] = pts[i]
            end
        end
        removed = removed + 1
        trace("contour%s : fente retirée en (%.0f, %.0f), longueur %.1f m, %.1f m² (%d points), trou du bout ignoré (obstacle ponctuel)",
            name ~= nil and (" " .. tostring(name)) or "", a.x, a.z, hit.len, hit.area, hit.k - 1)
        pts = out
    end
    return pts, removed
end
