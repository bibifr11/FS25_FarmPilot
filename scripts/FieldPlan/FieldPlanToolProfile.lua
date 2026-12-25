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

local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end

local function round(v, step)
    return math.floor(v / step + 0.5) * step
end

-- position (x, z) d'un nœud dans le repère d'un autre (x + = gauche, z + = avant)
local attachSwing -- (28/11) défini plus bas, avant pivotAngle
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

local function hasAny(o, list)
    for _, name in ipairs(list) do
        if o[name] ~= nil then
            return true
        end
    end
    return false
end

-- masse (catégorie poids) : jamais un outil, même déclarée bineuse pour le GPS (masse Tenwinkel GPS)
local function isMassObject(o)
    if ADAutonomousManager == nil or ADAutonomousManager.isMass == nil then
        return false
    end
    local ok, mass = call(ADAutonomousManager.isMass, o)
    return ok and mass == true
end

local function isWorkObject(o)
    return o ~= nil and hasAny(o, FPToolProfile.WORK_SPECS) and not isMassObject(o)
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

-- tous les objets de l'attelage, le véhicule compris (ordre stable : celui des attelages du jeu)
local function collect(object, out, depth)
    out[#out + 1] = object
    if depth >= FPToolProfile.MAX_DEPTH then
        return
    end
    for _, impl in ipairs(attachedOf(object)) do
        if impl.object ~= nil then
            collect(impl.object, out, depth + 1)
        end
    end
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

-- « dossier/fichier.xml », pareil que l'outil soit dans un mod ou dans les données du jeu
local function shortConfigName(o)
    local f = o ~= nil and o.configFileName or nil
    if type(f) ~= "string" then
        return nil
    end
    f = f:gsub("\\", "/")
    local a, b = f:match("([^/]+)/([^/]+)$")
    if a ~= nil then
        return a .. "/" .. b
    end
    return f
end

local function configPart(o)
    if type(o.configurations) ~= "table" then
        return ""
    end
    local parts = {}
    for name, index in pairs(o.configurations) do
        local lower = string.lower(tostring(name))
        local keep = true
        for _, word in ipairs(FPToolProfile.IGNORED_CONFIG_WORDS) do
            if string.find(lower, word, 1, true) ~= nil then
                keep = false
                break
            end
        end
        if keep then
            parts[#parts + 1] = tostring(name) .. "=" .. tostring(index)
        end
    end
    if #parts == 0 then
        return ""
    end
    table.sort(parts)
    return "{" .. table.concat(parts, ",") .. "}"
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
FPToolProfile.KIND_DEFAULTS = KIND_DEFAULTS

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

-- ------------------------------------------------------------------------------------------------------------
-- Largeur, décalage, repères avant/arrière
-- ------------------------------------------------------------------------------------------------------------
-- (20/11) position d'un nœud de l'outil o dans le repère ref du tracteur, attelage remis droit (défini plus bas)
local straightXZ

-- { width, offsetX, front, back, source } d'un objet, dans le repère ref du tracteur, ou nil
local function markersOf(o, ref)
    if o.getAIMarkers == nil then
        return nil
    end
    local ok, left, right, back, _, markerWidth = call(o.getAIMarkers, o)
    if not ok or left == nil or right == nil then
        return nil
    end
    -- (20/11) outil traîné : mesuré dans l'axe du tracteur même si l'attelage est en biais (Guapa lu décalé de 3,3 m
    -- tracteur en biais après l'approche)
    local lx, lz = straightXZ(left, o, ref)
    local rx, rz = straightXZ(right, o, ref)
    if lx == nil or rx == nil or lz == nil or rz == nil then
        return nil
    end
    local width = math.abs(lx - rx)
    -- largeur du jeu (fichier de l'outil ou mesurée au chargement, outil déplié) : juste même outil replié
    if type(markerWidth) == "number" and markerWidth > FPToolProfile.MIN_WIDTH then
        width = markerWidth
    end
    local front = math.max(lz, rz)
    local bz = nil
    if back ~= nil then
        local _, z = straightXZ(back, o, ref)
        bz = z
    end
    return { width = width, offsetX = (lx + rx) / 2, front = front, back = bz or math.min(lz, rz), source = "reperes IA", left = left }
end

-- (19/11) zones paille / broyeur de la moissonneuse (éparpilleur, andain) : pas une largeur de coupe (Lexion 6900
-- lue 13,8 m au lieu des 10,8 m de la Convio Flex 1080 : 1er tour à 1,5 m du bord, bande de 3 m entre passages)
local function isStrawArea(workArea)
    if WorkAreaType == nil or workArea.type == nil then
        return false
    end
    return (WorkAreaType.COMBINESWATH ~= nil and workArea.type == WorkAreaType.COMBINESWATH)
        or (WorkAreaType.COMBINECHOPPER ~= nil and workArea.type == WorkAreaType.COMBINECHOPPER)
end

local function aiAreaType(workArea)
    if g_workAreaTypeManager == nil or g_workAreaTypeManager.workAreaTypes == nil or workArea.type == nil then
        return true
    end
    local desc = g_workAreaTypeManager.workAreaTypes[workArea.type]
    return desc == nil or desc.isAIArea == true
end

-- repli : enveloppe des zones de travail de l'objet (zones « IA » du jeu seulement, sinon toutes)
local function workAreasOf(o, ref)
    local spec = o.spec_workArea
    if spec == nil or type(spec.workAreas) ~= "table" or #spec.workAreas == 0 then
        return nil
    end
    local function envelope(onlyAI)
        local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
        local n = 0
        for _, wa in ipairs(spec.workAreas) do
            if (not onlyAI or aiAreaType(wa)) and not isStrawArea(wa) then
                for _, node in ipairs({ wa.start, wa.width, wa.height }) do
                    local x, z = straightXZ(node, o, ref)
                    if x ~= nil and z ~= nil then
                        minX, maxX = math.min(minX, x), math.max(maxX, x)
                        minZ, maxZ = math.min(minZ, z), math.max(maxZ, z)
                        n = n + 1
                    end
                end
            end
        end
        if n == 0 then
            return nil
        end
        return { width = maxX - minX, offsetX = (minX + maxX) / 2, front = maxZ, back = minZ, source = "zones de travail" }
    end
    return envelope(true) or envelope(false)
end

local function isFolded(o)
    local spec = o.spec_foldable
    if spec == nil or spec.foldingParts == nil or #spec.foldingParts == 0 or o.getIsUnfolded == nil then
        return false
    end
    -- (20/11) position intermédiaire (dépliée, levée : Stara Guapa) : dépliée, comme le suivi (FieldWorkTaskUnfold.lua)
    if spec.foldMiddleAnimTime ~= nil and spec.foldAnimTime ~= nil and math.abs(spec.foldAnimTime - spec.foldMiddleAnimTime) < 0.01 then
        return false
    end
    local ok, unfolded = call(o.getIsUnfolded, o)
    return ok and unfolded == false
end

-- ------------------------------------------------------------------------------------------------------------
-- Rayon de l'attelage
-- ------------------------------------------------------------------------------------------------------------
-- Calcul pur (testable hors jeu). Virage établi : le tracteur tourne autour d'un centre, son essieu arrière sur un
-- cercle de rayon r. Chaque outil traîné : attelage à h m derrière l'essieu de l'unité qui le tire, essieu de
-- l'outil à L m derrière l'attelage. L'attelage est sur un cercle de rayon sqrt(r² + h²), l'essieu de l'outil sur
-- un cercle de rayon sqrt(r² + h² - L²) et l'angle d'attelage vaut atan(h / r) + atan(L / rOutil).
-- chain = { { h =, L =, maxAngle = }, ... } (de l'avant vers l'arrière). Rend le plus petit rayon du tracteur
-- (>= r0) pour lequel aucun angle d'attelage ne dépasse son maximum, ou nil si aucun sous MAX_RADIUS.
function FPToolProfile.chainRadius(r0, chain)
    local function fits(R)
        local r = R
        for _, u in ipairs(chain) do
            local rh2 = r * r + u.h * u.h
            if rh2 <= u.L * u.L then
                return false
            end
            local rt = math.sqrt(rh2 - u.L * u.L)
            local gamma = atan(u.h / r) + atan(u.L / rt)
            if gamma > u.maxAngle then
                return false
            end
            r = rt
        end
        return true
    end
    if #chain == 0 or fits(r0) then
        return r0
    end
    local lo, hi = r0, r0
    while not fits(hi) do
        lo = hi
        hi = hi * 1.5
        if hi > FPToolProfile.MAX_RADIUS then
            return nil
        end
    end
    for _ = 1, 30 do
        local mid = (lo + hi) / 2
        if fits(mid) then
            hi = mid
        else
            lo = mid
        end
    end
    return hi
end

local jointTypeNames = nil
local function jointTypeName(jointType)
    if jointTypeNames == nil then
        jointTypeNames = {}
        if AttacherJoints ~= nil and type(AttacherJoints.jointTypeNameToInt) == "table" then
            for name, id in pairs(AttacherJoints.jointTypeNameToInt) do
                jointTypeNames[id] = string.lower(tostring(name))
            end
        end
    end
    return jointTypeNames[jointType]
end

local function inputJoint(o)
    if o.getActiveInputAttacherJoint == nil then
        return nil
    end
    local ok, j = call(o.getActiveInputAttacherJoint, o)
    return ok and j or nil
end

-- centre de l'essieu (moyenne des roues) dans le repère du corps de l'outil, ou nil sans roues
local function axleZ(o)
    local spec = o.spec_wheels
    local root = rootNode(o)
    if spec == nil or type(spec.wheels) ~= "table" or #spec.wheels == 0 or root == nil then
        return nil
    end
    local sum, n = 0, 0
    for _, wheel in ipairs(spec.wheels) do
        local node = wheel.repr or wheel.node
        local _, z = localXZ(node, root)
        if z ~= nil then
            sum, n = sum + z, n + 1
        end
    end
    if n == 0 then
        return nil
    end
    return sum / n
end

-- (28/11) fourrières d'abord : réglage du type de travail ; travail du sol (cultivateur, déchaumeur, herse...)
-- aussi, sauf la charrue (labour : lignes d'abord)
function FPToolProfile.headlandFirstFor(kind, isPlough)
    if kind == "sol" then
        return isPlough ~= true
    end
    local d = KIND_DEFAULTS[kind]
    return d ~= nil and d.headlandFirst == true
end

-- (28/11) rotation Y permise à l'attelage de l'outil (rad, la plus grande des limites baissé / levé), ou nil
attachSwing = function(o)
    if o == nil or o.getAttacherVehicle == nil then
        return nil
    end
    local ok, parent = call(o.getAttacherVehicle, o)
    local spec = ok and parent ~= nil and parent.spec_attacherJoints or nil
    if spec == nil or type(spec.attachedImplements) ~= "table" then
        return nil
    end
    for _, impl in ipairs(spec.attachedImplements) do
        if impl.object == o then
            local lo = type(impl.lowerRotLimit) == "table" and tonumber(impl.lowerRotLimit[2]) or nil
            local up = type(impl.upperRotLimit) == "table" and tonumber(impl.upperRotLimit[2]) or nil
            local a = math.max(math.abs(lo or 0), math.abs(up or 0))
            return a > 0 and a or nil
        end
    end
    return nil
end

-- angle d'attelage permis si l'outil pivote derrière ce qui le tire (traîné ou semi-porté), sinon nil (porté)
local function pivotAngle(o, joint)
    local name = joint ~= nil and jointTypeName(joint.jointType) or nil
    if name ~= nil and string.find(name, "trailer", 1, true) ~= nil then
        return FPToolProfile.TRAILER_MAX_ANGLE, "traine"
    end
    if o.getAITurnRadiusLimitation ~= nil then
        local ok, _, rotationNode = call(o.getAITurnRadiusLimitation, o)
        if ok and rotationNode ~= nil then
            return FPToolProfile.SEMIMOUNTED_MAX_ANGLE, "semiporte"
        end
    end
    -- (28/11) accroché en 3 points mais libre de pivoter sur les bras (limite de rotation Y de l'attelage, outil
    -- baissé) : semi-porté, pivot au point d'attelage
    local swing = attachSwing(o)
    if swing ~= nil and swing >= FPToolProfile.INTERNAL_PIVOT_MIN then
        return math.min(swing, FPToolProfile.SEMIMOUNTED_MAX_ANGLE), "semiporte"
    end
    return nil, nil
end

-- (27/11) outil accroché en 3 points dont le corps pivote sur son propre timon (articulation entre deux parties de
-- l'outil, ex. planteuse semi-portée) : nœud de l'articulation et angle permis, sinon nil
local function internalPivot(o)
    local joints = o ~= nil and o.componentJoints or nil
    if type(joints) ~= "table" then
        return nil, nil
    end
    -- (28/11) n'importe quelle articulation de l'outil (Prios 440 : timon <-> attelage, parties 2 et 3) ; la plus libre
    local best, bestAngle = nil, nil
    for _, j in ipairs(joints) do
        local rl = j.rotLimit
        if type(rl) == "table" and type(rl[2]) == "number" and rl[2] >= FPToolProfile.INTERNAL_PIVOT_MIN and j.jointNode ~= nil
            and (bestAngle == nil or rl[2] > bestAngle) then
            best, bestAngle = j.jointNode, rl[2]
        end
    end
    if best == nil then
        return nil, nil
    end
    return best, math.min(bestAngle, FPToolProfile.SEMIMOUNTED_MAX_ANGLE)
end

-- (20/11) attelage droit : chaque outil pivotant (traîné, semi-porté) entre o et le tracteur est remis dans l'axe de
-- ce qui le tire ; un outil porté suit ce qui le porte. Sans attelage lisible : position réelle.
straightXZ = function(node, o, ref, depth)
    depth = depth or 0
    if node == nil then
        return nil, nil
    end
    local parent = nil
    if o ~= nil and o.getAttacherVehicle ~= nil then
        local ok, p = call(o.getAttacherVehicle, o)
        parent = ok and p or nil
    end
    if parent == nil or depth >= FPToolProfile.MAX_DEPTH then
        return localXZ(node, ref)
    end
    local joint = inputJoint(o)
    local root = rootNode(o)
    if joint ~= nil and joint.node ~= nil and root ~= nil and pivotAngle(o, joint) ~= nil then
        local nx, nz = localXZ(node, root)
        local jx, jz = localXZ(joint.node, root)
        local px, pz = straightXZ(joint.node, parent, ref, depth + 1)
        if nx == nil or jx == nil or px == nil then
            return localXZ(node, ref)
        end
        return px + (nx - jx), pz + (nz - jz)
    end
    return straightXZ(node, parent, ref, depth + 1)
end

-- rayon donné dans le fichier de l'outil (aiTurnRadiusLimitation#radius), ou 0
local function xmlRadius(o)
    if o.getAITurnRadiusLimitation == nil then
        return 0
    end
    local ok, r = call(o.getAITurnRadiusLimitation, o)
    if ok and type(r) == "number" and r > 0 then
        return r
    end
    return 0
end

-- les chaînes d'outils pivotants depuis le tracteur (une par branche), chacune { {h, L, maxAngle, name}, ... }
local function buildChains(vehicle, dirNode, notes)
    local chains = {}
    -- parentRef : nœud de l'unité qui tire (essieu = z parentAxle dans ce repère)
    local function walk(object, parentRef, parentAxle, chain, depth)
        local children = attachedOf(object)
        local any = false
        for _, impl in ipairs(children) do
            local o = impl.object
            if o ~= nil and depth < FPToolProfile.MAX_DEPTH then
                local joint = inputJoint(o)
                local maxAngle, how = pivotAngle(o, joint)
                local az = axleZ(o)
                local root = rootNode(o)
                local _, hz = localXZ(joint ~= nil and joint.node or nil, parentRef)
                local _, jz = localXZ(joint ~= nil and joint.node or nil, root)
                -- outil traîné devant le tracteur (poussé) : ignoré, traité comme porté
                if maxAngle ~= nil and hz ~= nil and hz > parentAxle and depth == 0 then
                    maxAngle = nil
                end
                -- (27/11) accroché en 3 points mais le corps pivote sur l'outil (articulation) : semi-porté, pivot à
                -- l'articulation
                if maxAngle == nil and az ~= nil and root ~= nil then
                    local pnode, pAngle = internalPivot(o)
                    local _, pz = localXZ(pnode, parentRef)
                    local _, pzr = localXZ(pnode, root)
                    if pnode ~= nil and pz ~= nil and pzr ~= nil and pz <= parentAxle then
                        maxAngle, how, hz, jz = pAngle, "semiporte", pz, pzr
                    end
                end
                if maxAngle ~= nil and az ~= nil and hz ~= nil and jz ~= nil then
                    local unit = { h = parentAxle - hz, L = jz - az, maxAngle = maxAngle, name = fullName(o), how = how, object = o }
                    if unit.L > 0.3 then
                        local nextChain = {}
                        for i, u in ipairs(chain) do
                            nextChain[i] = u
                        end
                        nextChain[#nextChain + 1] = unit
                        any = true
                        walk(o, root, az, nextChain, depth + 1)
                    else
                        walk(o, parentRef, parentAxle, chain, depth + 1)
                        any = true
                    end
                else
                    if maxAngle ~= nil then
                        notes[#notes + 1] = "geometrie d'attelage illisible : " .. fullName(o)
                    end
                    walk(o, parentRef, parentAxle, chain, depth + 1)
                    any = true
                end
            end
        end
        if not any and #chain > 0 then
            chains[#chains + 1] = chain
        end
    end
    walk(vehicle, dirNode, 0, {}, 0)
    return chains
end

-- [FP-DEBUT Virage-articule 1.4.3.5]
-- récolteuse articulée (spec_combine + articulation) : rayon de braquage (m) au milieu de la machine, ou nil.
-- Longueur = écart entre les parties la plus en avant et la plus en arrière ; angle = butée de l'articulation
-- (35° si illisible). Deux moitiés égales : R = (L/2) (1 + cos g) / sin g
function FPToolProfile.articulatedRadius(vehicle)
    local aa = vehicle ~= nil and vehicle.spec_articulatedAxis or nil
    if vehicle == nil or vehicle.spec_combine == nil or aa == nil or aa.componentJoint == nil or type(vehicle.components) ~= "table" or #vehicle.components < 2 then
        return nil
    end
    local n0 = vehicle.components[1].node
    if n0 == nil or not entityExists(n0) then
        return nil
    end
    local hx, _, hz = localDirectionToWorld(n0, 0, 0, 1)
    local x0, _, z0 = getWorldTranslation(n0)
    local lo, hi = 0, 0
    for _, c in ipairs(vehicle.components) do
        if c.node ~= nil and entityExists(c.node) then
            local x, _, z = getWorldTranslation(c.node)
            local d = (x - x0) * hx + (z - z0) * hz
            lo, hi = math.min(lo, d), math.max(hi, d)
        end
    end
    local L = hi - lo
    if L < 1.5 or L > 15 then
        return nil
    end
    local g = (type(aa.rotMax) == "number" and aa.rotMax > 0.05 and aa.rotMax < 1.5) and aa.rotMax or math.rad(35)
    return (L / 2) * (1 + math.cos(g)) / math.sin(g)
end
-- [FP-FIN Virage-articule 1.4.3.5]

-- rayon (m) de l'attelage complet avec marge, le détail pour le journal et les chaînes d'outils pivotants
function FPToolProfile.readRadius(vehicle, objects, notes)
    local r0 = vehicle.maxTurningRadius
    if type(r0) ~= "number" or r0 <= 0 then
        r0 = FPToolProfile.DEFAULT_TRACTOR_RADIUS
        notes[#notes + 1] = "rayon du tracteur inconnu : " .. r0 .. " m"
    end
-- [FP-DEBUT Rayon-retour 1.4.3.9]
    -- (29/11 : « remets les rayons de virage comme ils étaient ») rayon articulé retiré du plan : rayon du jeu
-- [FP-FIN Rayon-retour 1.4.3.9]
    local radius, detail = r0, string.format("tracteur %.1f", r0)
    local chains = buildChains(vehicle, directionNode(vehicle), notes)
    for _, chain in ipairs(chains) do
        local r = FPToolProfile.chainRadius(r0, chain)
        local parts = {}
        for _, u in ipairs(chain) do
            parts[#parts + 1] = string.format("%s %s h=%.1f L=%.1f", u.name, u.how, u.h, u.L)
        end
        if r == nil then
            r = FPToolProfile.MAX_RADIUS
            notes[#notes + 1] = "attelage trop long pour l'angle permis, rayon plafonne"
        end
        detail = detail .. string.format(" ; %s -> %.1f", table.concat(parts, " / "), r)
        radius = math.max(radius, r)
    end
    -- rayon des coins arrondis des fourrières : rayon de chaque chaîne d'outils, semi-porté compris
    local corner = r0
    for _, chain in ipairs(chains) do
        -- (30/11) semi-porté compté aussi : la conduite garde l'outil sur la ligne (suivi traîné), un coin plus serré
        -- que son rayon envoie le tracteur dehors (champ 13, semoir semi-porté L=5.8 : coins à 9,3 m pour 13,4 m, tracteur à 7 m de la ligne)
        local r = FPToolProfile.chainRadius(r0, chain)
        corner = math.max(corner, r or FPToolProfile.MAX_RADIUS)
    end
    for _, o in ipairs(objects) do
        local x = xmlRadius(o)
        if x > radius then
            radius = x
            detail = detail .. string.format(" ; fichier %s %.1f", fullName(o), x)
        end
        corner = math.max(corner, x)
    end
    local cornerRadius = round(math.min(corner, radius) * FPToolProfile.RADIUS_MARGIN + FPToolProfile.RADIUS_EXTRA, 0.1)
    return round(radius * FPToolProfile.RADIUS_MARGIN + FPToolProfile.RADIUS_EXTRA, 0.1), detail, chains, cornerRadius, r0
end

-- attelage de l'outil principal : { kind = "porte" | "traine" | "semiporte", h, L }
-- h : essieu de ce qui tire -> point d'attelage (m, + = derrière) ; L : point d'attelage -> essieu de l'outil
-- (0 pour un outil porté). Outil porté sur un outil traîné : l'attelage de l'outil traîné.
function FPToolProfile.hitchOf(vehicle, tool, chains)
    local o, depth = tool, 0
    while o ~= nil and o ~= vehicle and depth < FPToolProfile.MAX_DEPTH do
        for _, chain in ipairs(chains) do
            for _, u in ipairs(chain) do
                if u.object == o then
                    return { kind = u.how, h = round(u.h, 0.1), L = round(u.L, 0.1) }
                end
            end
        end
        local parent = nil
        if o.getAttacherVehicle ~= nil then
            local ok, p = call(o.getAttacherVehicle, o)
            parent = ok and p or nil
        end
        o, depth = parent, depth + 1
    end
    -- porté (ou machine automotrice) : h = distance essieu du tracteur -> attelage de l'outil
    local h = 0
    local joint = tool ~= vehicle and inputJoint(tool) or nil
    if joint ~= nil then
        local _, z = localXZ(joint.node, directionNode(vehicle))
        if z ~= nil then
            h = -z
        end
    end
    return { kind = "porte", h = round(h, 0.1), L = 0 }
end

-- (17/11) largeur physique d'un épandeur étroit (disques, fumier, lisier sans rampe), ou nil (outil aussi large que
-- son travail)
function FPToolProfile.bodyWidthOf(o, kind, width)
    if o == nil or (kind ~= "traitement" and kind ~= "fumier") then
        return nil
    end
    local spec = o.spec_sprayer
    if spec == nil then
        return nil
    end
    local narrow = spec.isManureSpreader == true
    if not narrow and spec.isSlurryTanker == true then
        -- tonne à lisier : à buse (étroite) sauf rampe repliable
        local f = o.spec_foldable
        narrow = f == nil or f.foldingParts == nil or #f.foldingParts == 0
    end
    if not narrow and FillType ~= nil and o.getFillUnitAllowsFillType ~= nil and o.getSprayerFillUnitIndex ~= nil then
        -- engrais solide seulement (pas de liquide) : épandeur à disques
        local okI, idx = call(o.getSprayerFillUnitIndex, o)
        if okI and idx ~= nil then
            local okS, solid = call(o.getFillUnitAllowsFillType, o, idx, FillType.FERTILIZER)
            local okL, liquid = call(o.getFillUnitAllowsFillType, o, idx, FillType.LIQUIDFERTILIZER)
            local okH, herb = call(o.getFillUnitAllowsFillType, o, idx, FillType.HERBICIDE)
            narrow = okS and solid == true and not (okL and liquid == true) and not (okH and herb == true)
        end
    end
    if not narrow then
        return nil
    end
    local w = o.size ~= nil and tonumber(o.size.width) or nil
    if w == nil or w <= 0.5 then
        w = FPToolProfile.NARROW_DEFAULT
    end
    if w >= FPToolProfile.NARROW_RATIO * width then
        return nil
    end
    return round(w, 0.1)
end

-- ------------------------------------------------------------------------------------------------------------
-- Temps de baisse
-- ------------------------------------------------------------------------------------------------------------
-- course de l'attelage (bras du tracteur) + dépliage partiel du milieu (outils repliés en bout de rang)
local function lowerTimeOf(o)
    local t = 0
    if o.getAttacherVehicle ~= nil then
        local ok, parent = call(o.getAttacherVehicle, o)
        if ok and parent ~= nil and parent.getAttacherJointDescFromObject ~= nil then
            local okJ, desc = call(parent.getAttacherJointDescFromObject, parent, o)
            if okJ and desc ~= nil and type(desc.moveDefaultTime) == "number" then
                local allows = true
                if o.getAllowsLowering ~= nil then
                    local okL, a = call(o.getAllowsLowering, o)
                    allows = not okL or a ~= false
                end
                if allows then
                    t = desc.moveDefaultTime / 1000
                end
            end
        end
    end
    local f = o.spec_foldable
    if f ~= nil and type(f.foldMiddleAnimTime) == "number" and type(f.maxFoldAnimDuration) == "number" then
        local unfolded = (f.turnOnFoldDirection or 1) < 0 and 0 or 1
        t = t + f.maxFoldAnimDuration / 1000 * math.abs(unfolded - f.foldMiddleAnimTime)
    end
    return t
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale
-- ------------------------------------------------------------------------------------------------------------
-- FPToolProfile.read(vehicle) -> profile | nil, raison (voir le contrat d'interface du générateur)
function FPToolProfile.read(vehicle)
    if vehicle == nil then
        return nil, "aucun vehicule"
    end
    local objects = {}
    collect(vehicle, objects, 0)
    local work = {}
    local bale = false
    for _, o in ipairs(objects) do
        if isWorkObject(o) then
            work[#work + 1] = o
        elseif hasAny(o, FPToolProfile.BALE_SPECS) then
            bale = true
        end
    end
    if #work == 0 then
        if bale then
            return nil, "presse / balles : deja gere par FarmPilot"
        end
        return nil, "aucun outil de travail"
    end

    local notes = {}
    local kind, isPlough, entrySquare, why = FPToolProfile.kindOf(work)
    if kind == nil then
        return nil, "type d'outil inconnu"
    end

    -- largeur : chaque outil de travail (repères IA, sinon zones de travail), le plus large retenu
    local ref = directionNode(vehicle)
    local measures, seen = {}, {}
    for _, o in ipairs(work) do
        local m = markersOf(o, ref)
        local shared = m ~= nil and m.left ~= nil and seen[m.left] == true
        if m == nil then
            m = workAreasOf(o, ref)
        end
        if m == nil and o.spec_vinePrepruner ~= nil then
            -- (02/12) prétailleuse : ni zone de travail ni repères IA (le jeu pousse le bras vers le rang, détecteur
            -- de vigne) ; largeur fixe, bras à droite de l'outil (repère du tracteur : x > 0 à gauche)
            local ox, oz = localXZ(rootNode(o), ref)
            if ox ~= nil then
                m = { width = FPToolProfile.PREPRUNER_WIDTH, offsetX = ox - FPToolProfile.PREPRUNER_REACH, front = oz + 0.5,
                    back = oz - 0.5, source = "pretailleuse (bras a droite)" }
            end
        end
        -- mêmes repères qu'un objet déjà lu (moissonneuse qui rend ceux de sa coupe) : compté une fois
        if not shared and m ~= nil and m.width >= FPToolProfile.MIN_WIDTH then
            if m.left ~= nil then
                seen[m.left] = true
            end
            m.object = o
            measures[#measures + 1] = m
            if isFolded(o) then
                notes[#notes + 1] = "outil replie : " .. fullName(o) .. " (largeur du jeu, decalage a verifier deplie)"
            end
        end
    end
    local extentMeasures = measures -- repères avant / arrière : tous les outils (manœuvres inchangées)
    -- (19/11) récolte avec une coupe attelée : seule la coupe donne la largeur (la moissonneuse elle-même ne coupe pas)
    if kind == "recolte" and #measures > 1 then
        local cutters = {}
        for _, m in ipairs(measures) do
            if m.object ~= nil and m.object.spec_cutter ~= nil then
                cutters[#cutters + 1] = m
            end
        end
        if #cutters > 0 and #cutters < #measures then
            local dropped = {}
            for _, m in ipairs(measures) do
                if m.object == nil or m.object.spec_cutter == nil then
                    dropped[#dropped + 1] = string.format("%s %.1f m", fullName(m.object), m.width)
                end
            end
            notes[#notes + 1] = "largeur de la coupe seule (ignoré : " .. table.concat(dropped, ", ") .. ")"
            measures = cutters
        end
    end
    if #measures == 0 then
        return nil, "largeur de l'outil introuvable"
    end
    local best = measures[1]
    local front, back = best.front, best.back
    for _, m in ipairs(measures) do
        if m.width > best.width + 0.05 then
            best = m
        end
    end
    for _, m in ipairs(extentMeasures) do
        front = math.max(front, m.front)
        back = math.min(back, m.back)
    end
    -- (19/11) moissonneuse automotrice + coupe : attelage lu sur la moissonneuse (porté, h 0), comme avant
    local hitchObject = best.object
    if kind == "recolte" and best.object ~= nil and best.object.spec_cutter ~= nil and vehicle.spec_combine ~= nil then
        hitchObject = vehicle
    end
    if #measures > 1 then
        local list = {}
        for _, m in ipairs(measures) do
            list[#list + 1] = string.format("%s %.1f m", fullName(m.object), m.width)
        end
        notes[#notes + 1] = "plusieurs outils (" .. table.concat(list, ", ") .. ") : largeur max retenue"
    end

    local turnRadius, radiusDetail, chains, cornerRadius, tractorRadius = FPToolProfile.readRadius(vehicle, objects, notes)
    local hitch = FPToolProfile.hitchOf(vehicle, hitchObject, chains)
    local bodyWidth = FPToolProfile.bodyWidthOf(best.object, kind, best.width)
    -- (04/12) pulvé : largeur de la machine (cuve) gardée à part ; en vigne les bras sont aériens, les manœuvres se
    -- font à cette largeur (FieldPlanGenerator)
    if kind == "traitement" and best.object ~= nil and best.object.spec_sprayer ~= nil and type(best.object.size) == "table" then
        local tw = tonumber(best.object.size.width)
        -- (04/12, vigne 249, WinAir 1000 : largeur du jeu 2,3 m bras repliés compris, aucun demi-tour au bout côté
        -- muret) largeur aux pneus de l'outil quand elle est plus petite : les bras passent au-dessus des rangs
        if ADPathCalculator ~= nil and ADPathCalculator.getWheelsWidth ~= nil then
            local okW, ww = pcall(ADPathCalculator.getWheelsWidth, best.object)
            if okW and type(ww) == "number" and ww > 0.5 and (tw == nil or ww < tw) then
                notes[#notes + 1] = string.format("pulve : largeur aux pneus %.2f m (largeur du jeu %.1f m, bras replies compris)", ww, tw or 0)
                tw = ww
            end
        end
        if tw ~= nil and tw > 0.5 and tw < best.width then
            hitch.tankWidth = round(tw, 0.1)
        end
    end
    if bodyWidth ~= nil then
        hitch.bodyWidth = bodyWidth
        notes[#notes + 1] = string.format("machine etroite : %.1f m de large pour %.1f m de travail (manoeuvres a l'encombrement)", bodyWidth, best.width)
    end

    local lowerTime = 0
    for _, o in ipairs(work) do
        lowerTime = math.max(lowerTime, lowerTimeOf(o))
    end
    if lowerTime <= 0 then
        lowerTime = FPToolProfile.DEFAULT_LOWER_TIME
    end

    -- identifiant : fichiers des outils de travail + configurations, triés (même outil = même id)
    local ids, names = {}, {}
    for _, o in ipairs(work) do
        local k = shortConfigName(o)
        if k ~= nil then
            ids[#ids + 1] = k .. configPart(o)
        end
        names[#names + 1] = fullName(o)
    end
    table.sort(ids)

    local defaults = KIND_DEFAULTS[kind]
    -- (28/11) outil replié : le décalage lu replié est faux (semoir lu à -5,4 m, 0 déplié) ; plan fait outil centré
    local offsetX = round(best.offsetX, FPToolProfile.WIDTH_STEP)
    if best.object ~= nil and isFolded(best.object) and offsetX ~= 0 then
        notes[#notes + 1] = string.format("outil replie : decalage lu replie %.1f m ignore, plan fait outil centre", offsetX)
        offsetX = 0
    end
    local profile = {
        width = round(best.width, FPToolProfile.WIDTH_STEP),
        offsetX = offsetX,
        turnRadius = turnRadius,
        tractorRadius = tractorRadius, -- (02/12) braquage à fond du tracteur, sans marge (vigne : FPPlanVines.TURN_MARGIN)
        tractorWidth = vehicle.size ~= nil and tonumber(vehicle.size.width) or nil, -- (03/12) largeur du tracteur (vigne)
        cornerRadius = cornerRadius, -- (28/11) arrondi des coins de fourrière (semi-porté en butée : suit le tracteur)
        canReverse = true,
        kind = kind,
        headlandFirst = FPToolProfile.headlandFirstFor(kind, isPlough),
        finishAtEntry = defaults.finishAtEntry == true,
        entrySquare = entrySquare == true,
        isPlough = isPlough == true,
        frontMarker = round(front, 0.1),
        backMarker = round(back, 0.1),
        lowerTime = round(lowerTime, 0.1),
        toolId = #ids > 0 and table.concat(ids, "+") or "?",
        label = table.concat(names, " + "),
        hitch = hitch,
        notes = notes -- en plus du contrat : remarques pour le journal et fpOutil
    }
    -- [FP ventor-recul-entree] machine automotrice dont la coupe est très loin devant (LONG_FRONT m et plus, Ventor 4150 :
    -- 10,2 m ; Varitron 470 : 6,2 m, inchangée) : arrière de la machine derrière son point de conduite (demi-longueur),
    -- pour arrêter les reculs du dégagement d'entrée avant qu'il touche un autre champ
    if hitchObject == vehicle and (front + back) / 2 >= FPToolProfile.LONG_FRONT and type(vehicle.size) == "table" and tonumber(vehicle.size.length) ~= nil then
        profile.bodyRear = round(tonumber(vehicle.size.length) / 2, 0.1)
    end
    if FPPlanGrass ~= nil then FPPlanGrass.adjustProfile(profile, { measures = measures, work = work, ref = ref, vehicle = vehicle, chains = chains, localXZ = localXZ }) end -- (17/11) herbe : faucheuses combinées, côté de l'andain (FieldPlanGrass.lua)
    trace("outil %s : %s (%s), largeur %.1f m (%s), decalage %.1f, rayon %.1f m (%s), attelage %s h=%.1f L=%.1f, avant %.1f arriere %.1f, baisse %.1f s",
        profile.toolId, profile.kind, why or "?", profile.width, best.source, profile.offsetX, profile.turnRadius, radiusDetail,
        hitch.kind, hitch.h, hitch.L,
        profile.frontMarker, profile.backMarker, profile.lowerTime)
    for _, n in ipairs(notes) do
        trace("outil %s : %s", profile.toolId, n)
    end
    return profile
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11) Outil avant choisi au HUD, pas encore attelé : profil de l'ensemble au départ
-- ------------------------------------------------------------------------------------------------------------
-- front : la barre de la ligne « Barre » d'une moissonneuse ou d'une ensileuse, ou l'outil de la ligne « Outil
-- avant » d'un tracteur, pas encore attelé (sur sa remorque, par terre). base : nil, ou l'outil déjà retenu
-- { profile, object, attached } (outil attelé, ou outil de la ligne « Outil » pas attelé) auquel il s'ajoute.
-- Largeur et décalage : ceux de l'outil le plus large, lus sur lui seul. Type de travail et identifiant : ceux de
-- l'ensemble (machine + outils), pour que les réglages du plan faits avant le départ soient retrouvés une fois tout
-- attelé. Repères avant / arrière estimés (outil devant la machine). nil, raison si l'outil n'a pas de largeur lisible.
function FPToolProfile.readWithFront(vehicle, front, base)
    if vehicle == nil or front == nil then
        return nil, "aucun outil avant"
    end
    local pf, why = FPToolProfile.read(front)
    if type(pf) ~= "table" then
        return nil, why
    end
    local bp = base ~= nil and type(base.profile) == "table" and base.profile or nil
    local own, onFront = {}, {}
    collect(vehicle, own, 0)
    collect(front, onFront, 0)
    local lists = { own, onFront }
    if vehicle.spec_combine ~= nil then
        -- moissonneuse, ensileuse : la barre choisie remplace celle qui est attelée
        lists = { { vehicle }, onFront }
    elseif bp ~= nil and not base.attached then
        -- outil arrière choisi pas attelé : il remplacera ce qui est attelé
        local onBase = {}
        collect(base.object, onBase, 0)
        lists = { { vehicle }, onBase, onFront }
    end
    local work, seen = {}, {}
    for _, list in ipairs(lists) do
        for _, o in ipairs(list) do
            if not seen[o] and isWorkObject(o) then
                seen[o] = true
                work[#work + 1] = o
            end
        end
    end
    -- le profil de l'outil le plus large (copie : celui de base n'est pas changé)
    local source = pf
    if bp ~= nil and (tonumber(bp.width) or 0) >= (tonumber(pf.width) or 0) then
        source = bp
    end
    local p = {}
    for k, v in pairs(source) do
        p[k] = v
    end
    local notes = {}
    for _, n in ipairs(type(source.notes) == "table" and source.notes or {}) do
        notes[#notes + 1] = n
    end
    p.notes = notes
    local kind, isPlough, entrySquare = FPToolProfile.kindOf(work)
    if kind ~= nil then
        local defaults = KIND_DEFAULTS[kind]
        p.kind = kind
        p.isPlough = isPlough == true
        p.entrySquare = entrySquare == true
        p.headlandFirst = FPToolProfile.headlandFirstFor(kind, isPlough)
        p.finishAtEntry = defaults.finishAtEntry == true
    end
    local ids, names = {}, {}
    for _, o in ipairs(work) do
        local k = shortConfigName(o)
        if k ~= nil then
            ids[#ids + 1] = k .. configPart(o)
        end
        names[#names + 1] = fullName(o)
    end
    table.sort(ids)
    if #ids > 0 then
        p.toolId = table.concat(ids, "+")
    end
    p.label = table.concat(names, " + ")
    local radius, _, chains, cornerR, r0 = FPToolProfile.readRadius(vehicle, own, notes)
    p.turnRadius = math.max(radius, bp ~= nil and tonumber(bp.turnRadius) or 0)
    p.tractorRadius = bp == nil and r0 or nil
    p.tractorWidth = bp == nil and vehicle.size ~= nil and tonumber(vehicle.size.width) or nil
    p.cornerRadius = math.max(cornerR or radius, bp ~= nil and tonumber(bp.cornerRadius or bp.turnRadius) or 0)
    if bp ~= nil then
        p.hitch = bp.hitch -- l'outil arrière décide des manœuvres
    else
        -- outil porté à l'avant (machine automotrice : attelage lu sur la machine, comme attelé)
        local bodyWidth = pf.hitch ~= nil and pf.hitch.bodyWidth or nil
        p.hitch = FPToolProfile.hitchOf(vehicle, vehicle, chains)
        p.hitch.bodyWidth = bodyWidth
    end
    -- repères lus sur l'outil avant seul : remis devant la machine (demi-longueur de la machine)
    local half = ((type(vehicle.size) == "table" and tonumber(vehicle.size.length)) or FPToolProfile.DEFAULT_HARVESTER_LENGTH) / 2
    local front1, back1 = pf.frontMarker + half, pf.backMarker + half
    if bp ~= nil then
        p.frontMarker = round(math.max(bp.frontMarker, front1), 0.1)
        p.backMarker = round(math.min(bp.backMarker, back1), 0.1)
    else
        p.frontMarker = round(front1, 0.1)
        p.backMarker = round(back1, 0.1)
    end
    -- récolte : côté de la goulotte et ensileuse lus sur la machine, pas sur la barre seule
    if vehicle.spec_combine ~= nil and ADFieldWorkMode ~= nil then
        p.pipeSide, p.pipeSideFrom, p.chopper, p.pickup = nil, nil, nil, nil
        if p.kind == "recolte" and p.entrySquare ~= true and ADFieldWorkMode.chopperHeader ~= nil then
            p.chopper = true
            local okH, h = call(ADFieldWorkMode.chopperHeader, front)
            p.pickup = okH and h == "pickup" or false
            if not p.pickup and ADFieldWorkMode.chopperSide ~= nil then
                local okS, side, from = call(ADFieldWorkMode.chopperSide, vehicle)
                p.pipeSide = okS and side or ADFieldWorkMode.CHOPPER_DEFAULT_SIDE
                p.pipeSideFrom = okS and from or "par défaut"
            end
        elseif p.kind == "recolte" and ADFieldWorkMode.pipeSideOf ~= nil then
            local okS, side = call(ADFieldWorkMode.pipeSideOf, vehicle)
            p.pipeSide = okS and side or nil
        end
    end
    p.frontPending = true
    notes[#notes + 1] = "outil avant pas encore attele (" .. fullName(front) .. ") : reperes avant / arriere estimes"
    trace("outil %s : outil avant choisi pas encore attele, profil de l'ensemble (largeur %.1f m, rayon %.1f m, avant %.1f arriere %.1f)",
        p.toolId, p.width, p.turnRadius, p.frontMarker, p.backMarker)
    return p
end
