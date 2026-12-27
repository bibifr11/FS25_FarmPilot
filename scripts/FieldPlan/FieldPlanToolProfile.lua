-- ============================================================================================================
-- FarmPilot : FieldPlanToolProfile.lua
-- Générateur de champ, bloc B : la fiche de l'outil attelé (largeur, décalage, rayon de l'attelage, type de
-- travail, repères avant/arrière, temps de baisse, identifiant). LECTURE SEULE : rien n'est modifié sur le
-- véhicule, rien ne change dans la conduite.
--
-- 17/11/2026.
--
-- Règles appliquées :
-- - Largeur et décalage lus dans le jeu (repères IA gauche/droite de l'outil, sinon zones de travail), au pas de
--   0,1 m ; aucun appel à Courseplay (FarmPilot et Courseplay totalement séparés).
-- - Plusieurs outils de travail (avant + arrière) : la plus grande largeur est retenue, et c'est signalé.
-- - Rayon : celui de l'attelage complet (rayon du tracteur, puis pour chaque outil traîné la longueur
--   attelage -> essieu et l'angle d'attelage permis), plus une petite marge.
-- - Type de travail d'après les spécialisations du jeu ; fourrières d'abord pour récolte / traitement / fumier /
--   herbe (faucheuse, faneuse, andaineur : jamais « recolte ») / rouleau / broyeur, milieu d'abord pour travail du
--   sol et semis ; herbe : faucheuses combinées et côté de l'andain dans FieldPlanGrass.lua ; le rouleau finit à l'entrée du champ ; carré
--   d'entrée pour moissonneuse et récolteuses (pommes de terre, betteraves), jamais pour l'ensileuse.
-- - Marche arrière permise pour tous les outils.
-- - Attelage de l'outil principal (porté / traîné / semi-porté, h et L) transmis au plan pour les manœuvres.
-- - (17/11) Encombrement physique : épandeur à disques (engrais solide), épandeur de fumier, tonne à lisier sans
--   rampe repliable : la machine est bien plus étroite que sa largeur de travail ; hitch.bodyWidth = largeur du jeu
--   (size.width) sert aux manœuvres (sorties du champ, culture), la largeur de travail au recouvrement seulement.
--   Pulvérisateur à rampe, semoir, faucheuse, cultivateur... : aussi larges que leur largeur de travail (rien).
-- - Identifiant de l'outil stable d'une partie à l'autre : fichiers des outils + configurations (pas l'id réseau).
-- - Presse, remorque à balles, enrubanneuse : déjà gérées par FarmPilot, pas de fiche.
--
-- Branché par : FieldPlanPreview.lua (commandes console fpPlan / fpOutil). Contrat : FPToolProfile.read(vehicle).
-- ============================================================================================================

FPToolProfile = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPToolProfile.WIDTH_STEP = 0.1            -- m, pas de la largeur
FPToolProfile.MIN_WIDTH = 0.5             -- m, en dessous : largeur introuvable
FPToolProfile.DEFAULT_TRACTOR_RADIUS = 6.5 -- m, quand le jeu ne donne pas le rayon du tracteur
FPToolProfile.LONG_FRONT = 9.6 -- [FP ventor-recul-entree] m : coupe au moins aussi loin devant le point de conduite
FPToolProfile.DEFAULT_HARVESTER_LENGTH = 9 -- m, moissonneuse sans longueur connue (barre choisie pas encore attelée)
FPToolProfile.RADIUS_MARGIN = 1.25        -- rayon retenu = rayon de l'attelage x marge (24/11 : 1.1 -> 1.25, attelage lourd qui braque moins que le jeu ne le dit)
FPToolProfile.RADIUS_EXTRA = 0.5          -- m ajoutés après la marge (arrondi du suivi) (24/11 : 0.3 -> 0.5)
FPToolProfile.MAX_RADIUS = 60             -- m, au-delà : attelage jugé impossible, rayon plafonné et signalé
FPToolProfile.TRAILER_MAX_ANGLE = math.rad(60)     -- angle d'attelage permis, outil traîné (timon)
FPToolProfile.SEMIMOUNTED_MAX_ANGLE = math.rad(45) -- angle permis, outil semi-porté (3 points + roues)
FPToolProfile.INTERNAL_PIVOT_MIN = math.rad(10)    -- (27/11) articulation dans l'outil : pivotant à partir de cet angle
FPToolProfile.DEFAULT_LOWER_TIME = 1.0    -- s, quand rien n'est lu
FPToolProfile.NARROW_RATIO = 0.6          -- (17/11) machine plus étroite que 60 % de sa largeur de travail : encombrement à part
FPToolProfile.NARROW_DEFAULT = 3.0        -- m, encombrement d'un épandeur quand le jeu ne donne pas size.width
FPToolProfile.PREPRUNER_WIDTH = 1.0      -- (02/12) m : prétailleuse (le jeu ne lui donne ni zone de travail ni repères IA)
FPToolProfile.PREPRUNER_REACH = 0.9      -- m : bras de la prétailleuse à droite de son attelage (Provitis MP122 : -1,35 à -0,5 m)
FPToolProfile.MAX_DEPTH = 6               -- profondeur max des outils attelés

-- spécialisations des outils de travail (presse et balles à part : déjà gérées par FarmPilot)
FPToolProfile.WORK_SPECS = {
    "spec_plow", "spec_plowPacker", "spec_cultivator", "spec_roller", "spec_weeder", "spec_mulcher",
    "spec_stonePicker", "spec_ridgeFormer", "spec_sowingMachine", "spec_treePlanter", "spec_sprayer",
    "spec_mower", "spec_tedder", "spec_windrower", "spec_combine", "spec_cutter",
    "spec_vinePrepruner" -- (02/12) prétailleuse de vigne
}
FPToolProfile.BALE_SPECS = { "spec_baler", "spec_baleLoader", "spec_baleWrapper" }

-- catégories de la boutique qui précisent le type de récolte
FPToolProfile.SQUARE_CATEGORIES = { POTATOHARVESTING = true, BEETHARVESTING = true, HARVESTERS = true, VEGETABLEHARVESTING = true }
FPToolProfile.FORAGE_CATEGORIES = { FORAGEHARVESTERS = true, FORAGEHARVESTERCUTTERS = true }

-- configurations sans effet sur le travail (couleur, décor...) : hors de l'identifiant
FPToolProfile.IGNORED_CONFIG_WORDS = { "color", "colour", "design", "license", "wrap", "decal", "paint", "rim" }

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local atan = math.atan

local function call(f, ...)
    if FarmPilotCall ~= nil then
        return FarmPilotCall(f, ...)
    end
    return pcall(f, ...)
end

local function round(v, step)
    return math.floor(v / step + 0.5) * step
end
local function localXZ(node, ref)
    if node == nil or ref == nil or localToLocal == nil then
        return nil, nil
    end
    local ok, x, _, z = call(localToLocal, node, ref, 0, 0, 0)
    if not ok or type(x) ~= "number" or type(z) ~= "number" then
        return nil, nil
    end
    return x, z
end

local function rootNode(object)
    return object ~= nil and object.components ~= nil and object.components[1] ~= nil and object.components[1].node or nil
end

-- repère du tracteur : nœud de direction IA (essieu arrière), sinon le corps
local function directionNode(vehicle)
    if vehicle.getAIDirectionNode ~= nil then
        local ok, n = call(vehicle.getAIDirectionNode, vehicle)
        if ok and n ~= nil then
            return n
        end
    end
    return rootNode(vehicle)
end

local function attachedOf(object)
    if object == nil or object.getAttachedImplements == nil then
        return {}
    end
    local ok, list = call(object.getAttachedImplements, object)
    if not ok or type(list) ~= "table" then
        return {}
    end
    return list
end

local function storeCategory(o)
    if g_storeManager == nil or g_storeManager.getItemByXMLFilename == nil or o == nil or o.configFileName == nil then
        return nil
    end
    local ok, item = call(g_storeManager.getItemByXMLFilename, g_storeManager, o.configFileName)
    if ok and item ~= nil and type(item.categoryName) == "string" then
        return string.upper(item.categoryName)
    end
    return nil
end

local function fullName(o)
    if o ~= nil and o.getFullName ~= nil then
        local ok, n = call(o.getFullName, o)
        if ok and n ~= nil and n ~= "" then
            return tostring(n)
        end
    end
    return tostring(o ~= nil and o.configFileName or "?")
end

-- ------------------------------------------------------------------------------------------------------------
-- Type de travail
-- ------------------------------------------------------------------------------------------------------------
local KIND_DEFAULTS = {
    sol = { headlandFirst = false }, semis = { headlandFirst = false },
    recolte = { headlandFirst = true }, traitement = { headlandFirst = true }, fumier = { headlandFirst = true },
    rouleau = { headlandFirst = true, finishAtEntry = true }, broyeur = { headlandFirst = true },
    taille = { headlandFirst = true }, herbe = { headlandFirst = true }
}

local function isForageHarvester(o)
    if o.ad ~= nil and o.ad.isChopper == true then
        return true
    end
    local cat = storeCategory(o)
    if cat ~= nil and FPToolProfile.FORAGE_CATEGORIES[cat] then
        return true
    end
    if cat ~= nil and FPToolProfile.SQUARE_CATEGORIES[cat] then
        return false
    end
    -- ensileuse : pas de trémie (le jeu la marque « buffer »)
    return o.spec_combine ~= nil and o.spec_combine.isBufferCombine == true
end

-- kind, isPlough, entrySquare, description courte de la règle qui a décidé
function FPToolProfile.kindOf(objects)
    local has = function(spec)
        for _, o in ipairs(objects) do
            if o[spec] ~= nil then
                return o
            end
        end
        return nil
    end
    local harvester = has("spec_combine")
    if harvester ~= nil or has("spec_cutter") ~= nil then
        local forage = false
        if harvester ~= nil then
            forage = isForageHarvester(harvester)
        end
        for _, o in ipairs(objects) do
            local cat = storeCategory(o)
            if cat ~= nil and FPToolProfile.FORAGE_CATEGORIES[cat] then
                forage = true
            end
        end
        return "recolte", false, not forage, forage and "ensileuse" or "moissonneuse / recolteuse"
    end
    if has("spec_sowingMachine") ~= nil or has("spec_treePlanter") ~= nil then
        return "semis", false, false, "semoir / planteuse"
    end
    if has("spec_plow") ~= nil then
        return "sol", true, false, "charrue"
    end
    local sprayer = has("spec_sprayer")
    if sprayer ~= nil then
        local s = sprayer.spec_sprayer
        if s.isSlurryTanker == true or s.isManureSpreader == true then
            return "fumier", false, false, "epandeur fumier / lisier"
        end
        return "traitement", false, false, "pulve / epandeur engrais"
    end
    if has("spec_mower") ~= nil or has("spec_tedder") ~= nil or has("spec_windrower") ~= nil then
        return "herbe", false, false, "faucheuse / faneuse / andaineur"
    end
    if has("spec_vinePrepruner") ~= nil then
        return "taille", false, false, "pretailleuse"
    end
    if has("spec_mulcher") ~= nil then
        return "broyeur", false, false, "broyeur"
    end
    if has("spec_cultivator") ~= nil or has("spec_weeder") ~= nil or has("spec_stonePicker") ~= nil
        or has("spec_ridgeFormer") ~= nil or has("spec_plowPacker") ~= nil then
        return "sol", false, false, "travail du sol"
    end
    if has("spec_roller") ~= nil then
        return "rouleau", false, false, "rouleau"
    end
    return nil, false, false, nil
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldPlanToolProfile = fpp -- [morceau]
fpp.call, fpp.round, fpp.localXZ, fpp.rootNode, fpp.directionNode, fpp.attachedOf = call, round, localXZ, rootNode, directionNode, attachedOf -- [morceau]
fpp.fullName, fpp.KIND_DEFAULTS = fullName, KIND_DEFAULTS -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanToolProfileChain.lua", g_currentModDirectory)) -- chaîne d'attelage, rayon et articulation -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanToolProfileRead.lua", g_currentModDirectory)) -- lecture complète d'un ensemble -- [morceau]
