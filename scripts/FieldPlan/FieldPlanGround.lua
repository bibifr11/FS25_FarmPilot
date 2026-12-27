-- ============================================================================================================
-- FarmPilot : FieldPlanGround.lua
-- Contour du champ réellement cultivé (sol de champ continu) autour d'un champ du jeu (18/11/2026).
--
-- Règles appliquées :
-- - le contour du travail n'est pas celui d'un numéro de champ du jeu mais celui du sol de champ continu qui
--   l'entoure, comme le jeu le connaît (FSDensityMapUtil.getFieldDataAtWorldPosition) : des champs achetés et
--   labourés d'un seul tenant (Le Mechet : 52, 53, 54 et 55 réunis par le joueur) ne font qu'un contour ;
-- - on s'arrête où le sol n'est plus du champ (chemin, haie, herbe, bande entre deux champs), à la parcelle d'un
--   autre propriétaire (jamais le champ du voisin, même si son sol touche le nôtre) et, pour un champ cultivé, à la
--   prairie qui le touche (sol de champ pour le jeu) ; les points du champ du jeu lui-même sont toujours pris ;
-- - le numéro (« Champ 52 ») sert seulement à trouver le départ : les points du champ du jeu sur du sol de champ ;
-- - même contour pour tout le monde : plan (générateur), bordure permise, chercheur de chemin pendant le travail,
--   fenêtre et aperçu (FPFieldGround.boundaryOf). Il est déjà simplifié comme le fait le générateur (même
--   fonction, même tolérance) : même nombre de points partout ;
-- - champs du jeu « du même sol » (FPFieldGround.sameGround) : la bordure permise ne les prend pas pour un champ
--   voisin ;
-- - léger : sol lu sur une grille de STEP m (remplissage), bord affiné par dichotomie (REFINE lectures), calcul une
--   fois puis gardé pour chaque champ du jeu de la zone ; calcul étalé sur plusieurs images (STEP_BUDGET lectures
--   par image) quand la destination est connue à l'avance, fini d'un coup seulement si quelqu'un en a besoin tout
--   de suite ;
-- - (19/11) contour du jeu gardé seulement si le sol ne le dépasse nulle part de plus de SAME_OUT : une culture qui
--   déborde de 2-3 m du polygone du jeu (Champ 80, luzerne) laissait sinon une bande debout au 1er tour (sur un
--   grand champ, ou d'un seul côté, l'écart d'aire reste sous SAME_AREA) ;
-- - rien de lisible (pas de carte du sol, champ sans sol de champ, zone trop grande) : contour du champ du jeu,
--   simplifié de la même façon (comme avant) ;
-- - (28/11) d'abord le détecteur de champ du jeu (celui de l'ouvrier : FieldCourseField.generateAtPosition,
--   étalé sur plusieurs images), comme le mod de référence ; il suit le vrai bord du sol, une bande d'herbe entre
--   deux champs le coupe. Refusé (trace) s'il prend un champ d'un autre propriétaire, une prairie touchant un champ
--   cultivé, ou moins de MEMBER_SHARE de notre champ du jeu ; échec ou refus : lecture du sol ci-dessous (secours) ;
-- - traces privées « [FP-Plan] » (ADTraces).
--
-- Branché par : register.lua (liste FieldPlan, après FieldPlanGeometry) ; AutonomousManagerFields.lua (markerField :
-- champ du numéro atteint par son sol) ; AutonomousFieldWork.lua (fieldOf), FieldPlanWindowAhead.lua
-- (destinationField), FieldPlanPreview.lua (fieldUnder), FieldPlanBorder.lua (fieldBoundary, champ voisin).
-- Testé hors jeu : tools/tests/fieldplan/test_champ_destination.lua.
-- ============================================================================================================

FPFieldGround = {}
local FG = FPFieldGround

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FG.STEP = 4.0            -- m : grille de lecture du sol (remplissage)
FG.REFINE = 5            -- (19/11) lectures par point du bord (dichotomie : 4 m -> 0,125 m ; à 0,5 m, le
                         -- débord de 0,2 m du 1er tour pouvait tomber à rien d'un côté)
FG.LINK_STEP = 0.5       -- (28/11) m : lecture du sol entre deux points de grille voisins (bande d'herbe étroite)
FG.GAME_DETECT = true    -- (28/11) détecteur de champ du jeu d'abord, lecture du sol en secours
FG.GAME_BUDGET = 0.00025 -- part de temps donnée au détecteur du jeu à chaque mise à jour (valeur du mod de référence)
FG.GAME_MAX_UPDATES = 600 -- mises à jour du détecteur au plus (étalé : une par image, 10 s environ) ; au-delà : lecture du sol
FG.GAME_SYNC_UPDATES = 400 -- mises à jour d'un coup quand le contour est demandé tout de suite
FG.EDGE_STEP = 2.0       -- (26/12) m : relevés du bord du sol le long du contour du détecteur (Job:onSoil)
FG.EDGE_SCAN = 0.5       -- m : pas de lecture vers le bord
FG.EDGE_REACH = 3.0      -- m : bord cherché au plus à cette distance du contour du détecteur
FG.EDGE_TOL = 0.3        -- m : simplification des relevés d'un côté
FG.EDGE_SLACK = 0.3      -- m : un côté recalé dépasse le bord lu d'autant au plus (lecture du sol par cases)
FG.EDGE_CORNER = 4.0     -- m : sommet recalé au plus à cette distance des relevés de ses deux côtés
FG.MAX_NODES = 40000     -- points de grille au plus (64 ha à 4 m) ; au-delà : contour du champ du jeu
FG.MEMBER_SHARE = 0.5    -- part d'un champ du jeu dans la zone pour qu'il en fasse partie
FG.STEP_BUDGET = 300     -- lectures du sol par image pour un calcul étalé
FG.CORNER_BEVEL = 1.6   -- biseau de coin : au plus 1,6 pas de grille
FG.CORNER_SIDE = 2.5    -- côtés autour du biseau : au moins 2,5 pas de grille
FG.SAME_AREA = 0.05     -- un seul champ du jeu, sol à 5 % de sa surface : son contour du jeu (exact)
FG.SAME_OUT = 0.5       -- (19/11) ... et sol jamais plus de 0,5 m au-delà de ce contour (sinon contour du sol)
FG.TOL = 0.5             -- m : simplification (même valeur que FPPlan.BOUNDARY_TOL, lue si présente)
FG.PREFETCH_MS = 1000    -- ms entre deux regards sur la destination du véhicule conduit

local floor, abs, huge = math.floor, math.abs, math.huge

local function trace(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    local text = "[FP-Plan] " .. (ok and s or tostring(fmt))
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(text)
    end
    if FG.ECHO then
        print(text)
    end
end

local function call(f, ...)
    if FarmPilotCall ~= nil then
        return FarmPilotCall(f, ...)
    end
    return pcall(f, ...)
end

-- ------------------------------------------------------------------------------------------------------------
-- Lectures du jeu (remplaçables par les essais hors jeu)
-- ------------------------------------------------------------------------------------------------------------
-- sol de champ en (x, z)
function FG.isFieldGround(x, z)
    if FSDensityMapUtil == nil or FSDensityMapUtil.getFieldDataAtWorldPosition == nil then
        return false
    end
    local ok, onField = call(FSDensityMapUtil.getFieldDataAtWorldPosition, x, 0, z)
    return ok and onField == true
end

-- propriétaire de la parcelle en (x, z) (nil : inconnu)
function FG.ownerAt(x, z)
    local fm = g_farmlandManager
    if fm == nil or fm.getFarmlandIdAtWorldPosition == nil or fm.getFarmlandOwner == nil then
        return nil
    end
    local ok, id = call(fm.getFarmlandIdAtWorldPosition, fm, x, z)
    if not ok or id == nil then
        return nil
    end
    local okO, owner = call(fm.getFarmlandOwner, fm, id)
    return okO and owner or nil
end

-- sol d'herbe (prairie, luzerne, herbe semée) en (x, z) ; nil si illisible
function FG.isGrass(x, z)
    if PathFinderModule == nil or PathFinderModule.readCropSample == nil then
        return nil
    end
    local ok, _, grass = call(PathFinderModule.readCropSample, x, z)
    if not ok then
        return nil
    end
    -- (28/11, champ 27 : radis fourrager sur le champ 26 cultivé avec le 27, contour coupé à la culture) couvert
    -- végétal = roulable comme l'herbe pour les trajets, mais c'est du champ cultivé, pas une prairie
    if grass == true and AutoDrive ~= nil and AutoDrive.isCoverCrop ~= nil and FSDensityMapUtil ~= nil
        and FSDensityMapUtil.getFruitTypeIndexAtWorldPos ~= nil then
        local okF, fruit = call(FSDensityMapUtil.getFruitTypeIndexAtWorldPos, x, z)
        if okF and fruit ~= nil and fruit ~= 0 then
            local okC, cover = call(AutoDrive.isCoverCrop, fruit)
            if okC and cover == true then
                return false
            end
        end
    end
    return grass == true
end

-- lecture du sol possible
function FG.available()
    return FSDensityMapUtil ~= nil and FSDensityMapUtil.getFieldDataAtWorldPosition ~= nil
end

-- champs du jeu (liste)
function FG.fields()
    local list = {}
    local fm = g_fieldManager
    local src = fm ~= nil and (fm.fields or (fm.getFields ~= nil and fm:getFields())) or nil
    if type(src) == "table" then
        for _, f in pairs(src) do
            list[#list + 1] = f
        end
    end
    return list
end

-- numéro d'un champ du jeu
local function numberOf(field)
    if ADAutonomousManager ~= nil and ADAutonomousManager.fieldNumber ~= nil then
        local ok, n = call(ADAutonomousManager.fieldNumber, field)
        if ok then
            return n
        end
    end
    return field ~= nil and (field.fieldId or field.id) or nil
end

-- champ du jeu portant ce numéro (nil s'il n'existe pas)
function FG.fieldById(num)
    num = tonumber(num)
    if num == nil then
        return nil
    end
    for _, f in ipairs(FG.fields()) do
        if tonumber(numberOf(f)) == num then
            return f
        end
    end
    return nil
end

-- contour du champ du jeu (points du jeu) {{x,z}} ou nil
function FG.gamePolygon(field)
    if field == nil or FieldPointGenerator == nil or FieldPointGenerator.getFieldWorldPoints == nil then
        return nil
    end
    local ok, pts = call(FieldPointGenerator.getFieldWorldPoints, FieldPointGenerator, field)
    if not ok or type(pts) ~= "table" or #pts < 3 then
        return nil
    end
    local out = {}
    for i, p in ipairs(pts) do
        out[i] = { x = p.x, z = p.z }
    end
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils de géométrie
-- ------------------------------------------------------------------------------------------------------------
local function inside(poly, x, z)
    local c, j = false, #poly
    for i = 1, #poly do
        local a, b = poly[i], poly[j]
        if ((a.z > z) ~= (b.z > z)) and (x < (b.x - a.x) * (z - a.z) / (b.z - a.z) + a.x) then
            c = not c
        end
        j = i
    end
    return c
end

local function signedArea(poly)
    local s = 0
    for i = 1, #poly do
        local a, b = poly[i], poly[i % #poly + 1]
        s = s + a.x * b.z - b.x * a.z
    end
    return s / 2
end

-- mise en forme commune (même chaîne que le générateur : nettoyage, simplification, nettoyage, sens direct)
function FG.shape(poly)
    if poly == nil or #poly < 3 then
        return poly
    end
    local G = FPPlanGeometry
    local out = poly
    if FPPlanSlit ~= nil then
        out = FPPlanSlit.remove(out) -- (18/11) petit trou relié au bord, fente de largeur nulle : retirés (FieldPlanSlit.lua)
    end
    if G ~= nil and G.clean ~= nil and G.simplify ~= nil then
        local tol = (FPPlan ~= nil and FPPlan.BOUNDARY_TOL) or FG.TOL
        out = G.clean(out)
        out = G.simplify(out, tol)
        if G.dezigzag ~= nil then -- [FP contour-dents-de-scie] (17/12) même redressement que le générateur
            out = G.dezigzag(out, (FPPlan ~= nil and FPPlan.ZIGZAG_EDGE) or 8.0, (FPPlan ~= nil and FPPlan.ZIGZAG_TOL) or 2.5)
        end
        out = G.clean(out)
    end
    if #out >= 3 and signedArea(out) < 0 then
        local r = {}
        for i = #out, 1, -1 do
            r[#r + 1] = { x = out[i].x, z = out[i].z }
        end
        out = r
    end
    local clean = {}
    for i, p in ipairs(out) do
        clean[i] = { x = p.x, z = p.z }
    end
    return clean
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldPlanGround = fpp -- [morceau]
fpp.FG, fpp.trace, fpp.call, fpp.numberOf, fpp.inside, fpp.signedArea = FG, trace, call, numberOf, inside, signedArea -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanGroundJob.lua", g_currentModDirectory)) -- lecture étalée du contour d'un champ -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanGroundZone.lua", g_currentModDirectory)) -- zone du champ, îlots, bord, distance -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanGroundWatch.lua", g_currentModDirectory)) -- suivi des changements de terrain -- [morceau]
return FG
