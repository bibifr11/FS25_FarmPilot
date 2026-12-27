-- ============================================================================================================
-- FarmPilot : FieldPlanBorder.lua
-- Bordure permise autour d'un champ (herbe, chemin) pour le plan, ses manœuvres et la conduite au champ.
-- 17/11/2026
--
-- Règles appliquées (décidées) :
-- - jamais sur une culture debout ; bordure d'herbe ou de chemin permise ; (18/12) champ voisin permis quand il n'a
--   pas de culture debout (herbe, prairie, chaume, sol nu), comme l'herbe du bord ;
-- - bordure = bande de BAND m autour du contour du champ (même largeur que ctx.outsideBand du catalogue), et dans
--   cette bande : pas un autre champ avec culture debout (gestionnaire de champs du jeu, à défaut
--   ADAutonomousManager.fieldAt), pas de culture debout (ADFieldPark.hasGrowingCrop), pas d'eau, pas d'obstacle
--   fixe (arbre, haie, clôture, bâtiment : boîte de 0,6 à 3,2 m au-dessus du sol, formes réelles, comme
--   TrafficYieldModuleObstacles) ;
-- - léger pour les petits PC : réponse gardée par case de CELL m (les lectures du jeu une seule fois par case,
--   seulement quand on la demande), distance au contour exacte seulement près de la limite de la bande ;
-- - rien de lisible (pas de contour, pas de jeu) : aucune bordure, seul le champ est permis ;
-- - zone de conduite (area) : dans le contour du champ, ou sur sa bordure permise ; elle limite aussi le chercheur
--   de chemin pendant le travail (voir PathFinderModuleField.lua, accroche fpArea) ;
-- - traces privées « [FP-Plan] » (ADTraces) : création de la bordure, premier refus de chaque sorte.
--
-- Branché par : register.lua (liste FieldPlan, après FieldPlanPreview : remplace FPPlanPreview.makeOutside, utilisé
-- par l'aperçu, le mode Autonome, l'équipe et le reste à faire) ; FieldWorkTaskGame.lua (planPath : zone du chercheur
-- de chemin). Testé hors jeu : tools/tests/fieldplan/test_champ7.lua.
-- ============================================================================================================

FPPlanBorder = {}
local B = FPPlanBorder

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
B.BAND = 6.0          -- m : largeur de la bordure permise hors du contour (ctx.outsideBand du catalogue)
B.CELL = 2.0          -- m : case du cache
B.BOX_LOW = 0.6       -- m : bas de la boîte d'obstacle au-dessus du sol (les bordures basses ne comptent pas)
B.BOX_HIGH = 3.2      -- m : haut de la boîte
B.WATER_MARGIN = 0.2  -- m : eau à moins de ça sous le sol = eau
-- [FP-DEBUT Eau-profondeur 1.4.4.4]
-- (29/11, champ 13 : flaque de boue à l'entrée prise pour de l'eau, la benne ne sortait plus) eau qui compte : au
-- moins WATER_DEPTH m de fond (comme le chercheur de chemin, PathFinderModule : 0,5 m) ; flaques et boue : roulables
B.WATER_DEPTH = 0.5
-- [FP-FIN Eau-profondeur 1.4.4.4]

local floor = math.floor

local function trace(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    local text = "[FP-Plan] " .. (ok and s or tostring(fmt))
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(text)
    end
    if B.ECHO then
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
-- champ du jeu en (x, z), nil hors de tout champ
function B.fieldAt(x, z)
    if g_fieldManager ~= nil and g_fieldManager.getFieldAtWorldPosition ~= nil then
        local ok, f = call(g_fieldManager.getFieldAtWorldPosition, g_fieldManager, x, z)
        if ok then
            return f
        end
    end
    if ADAutonomousManager ~= nil and ADAutonomousManager.fieldAt ~= nil then
        local ok, f = call(ADAutonomousManager.fieldAt, x, z)
        if ok then
            return f
        end
    end
    return nil
end

function B.hasCrop(x, z)
    if ADFieldPark == nil or ADFieldPark.hasGrowingCrop == nil then
        return false
    end
    local ok, crop = call(ADFieldPark.hasGrowingCrop, x, z)
    return ok and crop == true
end

local function terrainY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return nil
    end
    local ok, y = call(getTerrainHeightAtWorldPos, g_currentMission.terrainRootNode, x, 0, z)
    return ok and y or nil
end

function B.isWater(x, z)
    local eas = g_currentMission ~= nil and g_currentMission.environmentAreaSystem or nil
    if eas == nil or eas.getWaterYAtWorldPosition == nil then
        return false
    end
    local y = terrainY(x, z)
    if y == nil then
        return false
    end
    local ok, wy = call(eas.getWaterYAtWorldPosition, eas, x, y, z)
-- [FP-DEBUT Eau-profondeur 1.4.4.4]
    return ok and wy ~= nil and wy - y >= B.WATER_DEPTH
-- [FP-FIN Eau-profondeur 1.4.4.4]
end

-- (01/12) pied de vigne (nom de l'objet du jeu, « grape singleton » à la parcelle 249) : en vigne, les rangs sont
-- connus au centimètre (FPPlanVines.rowTest, rangs = îlots du plan) ; la boîte de sonde de 1 à 2,5 m les touchait à
-- chaque bout de rang (tous les demi-tours refusés, ligne d'approche à 0 m)
B.PLANT_NAMES = { "grape" }
local function plantName(n)
    if type(n) ~= "string" then
        return false
    end
    n = string.lower(n)
    for _, p in ipairs(B.PLANT_NAMES) do
        if string.find(n, p, 1, true) ~= nil then
            return true
        end
    end
    return false
end

-- (01/12, 1.5.2.0 : encore « obstacle (grape singleton) » partout) le nom vu au journal est celui de l'objet posé
-- (la vigne, PlaceableVine : spec_vine), pas celui de la pièce touchée : vigne reconnue par son objet, son nom, ou le
-- nom de la pièce ; object facultatif (lu ici sinon)
function B.isPlant(transformId, object)
    if transformId == nil or transformId == 0 then
        return false
    end
    if object == nil and g_currentMission ~= nil and g_currentMission.getNodeObject ~= nil then
        local ok, o = call(g_currentMission.getNodeObject, g_currentMission, transformId)
        object = ok and o or nil
    end
    if type(object) == "table" then
        if object.spec_vine ~= nil then
            return true
        end
        if object.getName ~= nil then
            local ok, n = call(object.getName, object)
            if ok and plantName(n) then
                return true
            end
        end
    end
    if getName ~= nil then
        local ok, n = call(getName, transformId)
        if ok and plantName(n) then
            return true
        end
    end
    return false
end

-- obstacle fixe (arbre, haie, clôture, bâtiment) dans le carré de demi-côté half centré en (x, z) ; nom ou nil
B.hit = { count = 0, name = nil, skipPlants = false }
function B.hit:overlapCallback(transformId)
    if transformId == nil or transformId == 0 or (g_currentMission ~= nil and transformId == g_currentMission.terrainRootNode) then
        return true
    end
    local object = g_currentMission ~= nil and g_currentMission.getNodeObject ~= nil and g_currentMission:getNodeObject(transformId) or nil
    if object ~= nil and object.getRootVehicle ~= nil then
        return true -- véhicule : obstacle mobile, vu par les capteurs pendant la conduite
    end
    if self.skipPlants and B.isPlant(transformId, object) then
        return true -- (01/12) pied de vigne : le rang est contrôlé par sa géométrie
    end
    if object == nil then
        local ignored = ADTrafficYieldModule ~= nil and ADTrafficYieldModule.IGNORED_SHAPE_NAMES or nil
        if ignored ~= nil and getName ~= nil and ignored[getName(transformId)] then
            return true -- bordure de champ
        end
        if ADSensor ~= nil and ADSensor.isElementBlockingVehicle ~= nil then
            local ok, blocking = call(ADSensor.isElementBlockingVehicle, ADSensor, transformId)
            if ok and blocking == false then
                return true -- panneau, déco sans collision
            end
        end
    end
    self.count = self.count + 1
    self.name = object ~= nil and object.getName ~= nil and object:getName() or (getName ~= nil and getName(transformId) or "?")
    return false
end

-- (27/11) hauteur de l'attelage : la plus haute de la machine et de ses outils (taille du jeu, vehicle.size.height) ;
-- nil si inconnue
function B.heightOf(vehicle)
    if vehicle == nil then
        return nil
    end
    local list = { vehicle }
    if vehicle.getChildVehicles ~= nil then
        local ok, kids = call(vehicle.getChildVehicles, vehicle)
        if ok and type(kids) == "table" then
            list = kids
        end
    end
    local best = nil
    for _, v in ipairs(list) do
        local h = type(v) == "table" and type(v.size) == "table" and tonumber(v.size.height) or nil
        if h ~= nil and h > 0.5 and h < 15 and (best == nil or h > best) then
            best = h
        end
    end
    return best
end

-- high (facultatif) : haut de la boîte en m au-dessus du sol (défaut BOX_HIGH) ; skipPlants (01/12) : pieds de vigne
-- ignorés (plan et conduite d'une vigne)
function B.obstacleAt(x, z, half, high, skipPlants)
    if overlapBox == nil or CollisionFlag == nil then
        return nil
    end
    local y = terrainY(x, z)
    if y == nil then
        return nil
    end
    local hy = (math.max(tonumber(high) or B.BOX_HIGH, B.BOX_LOW + 0.2) - B.BOX_LOW) / 2
    local mask = (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0) + (CollisionFlag.BUILDING or 0)
    B.hit.count, B.hit.name, B.hit.skipPlants = 0, nil, skipPlants == true
    local ok = call(overlapBox, x, y + B.BOX_LOW + hy, z, 0, 0, 0, half, hy, half, "overlapCallback", B.hit, mask, true, true, true, true)
    B.hit.skipPlants = false
    if ok and B.hit.count > 0 then
        return tostring(B.hit.name)
    end
    return nil
end

-- [FP-DEBUT outil-place-capteur] coin en Strict : l'outil (jamais le tracteur) peut-il passer hors du champ en (x, z) ?
-- Oui si le sol est lisible, sans culture en croissance ni eau ; les objets fixes sont sondés ensuite par le contrôle
-- (FPManeuverCheck.obstacle). Lecture impossible = non.
function B.toolRoom(x, z)
    if overlapBox == nil or CollisionFlag == nil or ADFieldPark == nil or ADFieldPark.hasGrowingCrop == nil or terrainY(x, z) == nil then
        return false
    end
    local ok, crop = call(ADFieldPark.hasGrowingCrop, x, z)
    return ok == true and crop ~= true and not B.isWater(x, z)
end

-- même réponse, gardée par case de 0,5 m
function B.toolRoomCached()
    local seen = {}
    return function(x, z)
        local gx, gz = math.floor(x * 2), math.floor(z * 2)
        local key = gx * 1000000 + gz
        if seen[key] == nil then
            seen[key] = B.toolRoom((gx + 0.5) / 2, (gz + 0.5) / 2)
        end
        return seen[key]
    end
end
-- [FP-FIN outil-place-capteur]

-- (01/12) sonde d'obstacles d'une vigne : même chose sans les pieds de vigne ; f = sonde de base (x, z, half, high)
function B.vineProbe(f)
    if type(f) ~= "function" then
        return nil
    end
    return function(x, z, half, high)
        return f(x, z, half, high, true)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Contour du champ du jeu (gardé par champ)
-- ------------------------------------------------------------------------------------------------------------
B.boundaries = setmetatable({}, { __mode = "k" })
function B.fieldBoundary(field)
    if field == nil then
        return nil
    end
    local b = B.boundaries[field]
    if b ~= nil then
        return b
    end
    local ok, pts
    if FPFieldGround ~= nil and FPFieldGround.boundaryOf ~= nil then
        ok, pts = call(FPFieldGround.boundaryOf, field) -- (18/11) même contour que le plan (sol continu)
    elseif FieldPointGenerator == nil or FieldPointGenerator.getFieldWorldPoints == nil then
        return nil
    else
        ok, pts = call(FieldPointGenerator.getFieldWorldPoints, FieldPointGenerator, field)
    end
    if not ok or type(pts) ~= "table" or #pts < 3 then
        return nil
    end
    b = {}
    for i, p in ipairs(pts) do
        b[i] = { x = p.x, z = p.z }
    end
    B.boundaries[field] = b
    return b
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- bordure permise du champ `field` (contour `boundary`, lu sur le champ s'il manque) : fonction (x, z) -> bool,
-- true si l'on peut rouler en (x, z) HORS du contour ; opts.band (défaut BAND), opts.name (journal)
function B.make(field, boundary, opts)
    opts = opts or {}
    boundary = boundary or B.fieldBoundary(field)
    local G = FPPlanGeometry
    if boundary == nil or #boundary < 3 or G == nil then
        trace("bordure permise : contour du champ illisible, aucune bordure (seul le champ est permis)")
        return function()
            return false
        end
    end
    local band = opts.band or B.BAND
    local cell = B.CELL
    local hd = cell * 0.7072
    local cache = {}
    local refusals = {}
    local name = opts.name or "champ"
    local function refuse(kind, x, z, what, c)
        if c ~= nil then
            c.why = kind -- [FP releves-reels] sorte du refus gardée sur la case (relevé de la bordure, version de test)
        end
        if not refusals[kind] then
            refusals[kind] = true
            trace("bordure permise (%s) : première case refusée, %s en (%.0f, %.0f)%s", name, kind, x, z, what and (" : " .. what) or "")
        end
    end
    -- case (ix, iz) : { d = distance du centre au contour, ok = sol permis (champ voisin, culture, eau, obstacle) }
    local function cellInfo(ix, iz)
        local key = ix * 100003 + iz
        local c = cache[key]
        if c ~= nil then
            return c
        end
        local cx, cz = (ix + 0.5) * cell, (iz + 0.5) * cell
        c = { d = G.distToPoly(boundary, cx, cz, true), ok = false }
        cache[key] = c
        if c.d - hd > band then
            return c -- hors de la bande : rien à lire
        end
        -- points lus : coins et centre de la case, hors du contour (une case à cheval sur le bord est jugée côté herbe)
        local q = cell / 2
        local pts = {}
        for _, o in ipairs({ { 0, 0 }, { -q, -q }, { q, -q }, { -q, q }, { q, q } }) do
            local x, z = cx + o[1], cz + o[2]
            if not G.inside(boundary, x, z) then
                pts[#pts + 1] = { x, z }
            end
        end
        if #pts == 0 then
            pts[1] = { cx, cz }
        end
        for _, p in ipairs(pts) do
            local f = B.fieldAt(p[1], p[2])
            local crop = B.hasCrop(p[1], p[2])
            if f ~= nil and f ~= field and not (FPFieldGround ~= nil and FPFieldGround.sameGround ~= nil and FPFieldGround.sameGround(field, f)) then -- (18/11) champs du même sol : pas voisins
                -- [FP-DEBUT bordure-champ-voisin]
                -- (18/12) champ voisin sans culture debout (herbe, prairie, chaume, sol nu) : roulable comme l'herbe du
                -- bord ; culture debout : refusé
                if crop then
                    refuse("champ voisin", p[1], p[2], "culture debout", c)
                    return c
                end
                -- [FP-FIN bordure-champ-voisin]
            end
            if crop then
                refuse("culture debout", p[1], p[2], nil, c)
                return c
            end
        end
        if B.isWater(cx, cz) then
            refuse("eau", cx, cz, nil, c)
            return c
        end
        local what = B.obstacleAt(cx, cz, cell / 2)
        if what ~= nil then
            refuse("obstacle", cx, cz, what, c)
            return c
        end
        c.ok = true
        return c
    end
    trace("bordure permise (%s) : bande de %.1f m autour de %d points de contour, sans culture debout (champ voisin compris), eau ni obstacle (cases de %.0f m)",
        name, band, #boundary, cell)
    -- [FP releves-reels] version de test : relevé de toute la bande une fois par champ (scripts/TestLogs/Releves.lua)
    if B.onMake ~= nil then
        B.onMake(field, boundary, name, band, cell, cellInfo)
    end
    return function(x, z)
        local c = cellInfo(floor(x / cell), floor(z / cell))
        if not c.ok then
            return false
        end
        if c.d + hd <= band then
            return true
        end
        return G.distToPoly(boundary, x, z, true) <= band
    end
end

-- zone de conduite : dans le contour, ou sur la bordure permise (outside) ; fonction (x, z) -> bool
function B.area(boundary, outside)
    local G = FPPlanGeometry
    return function(x, z)
        if boundary == nil or G == nil or G.inside(boundary, x, z) then
            return true
        end
        return outside ~= nil and outside(x, z) == true
    end
end

-- remplace la bordure de l'aperçu (tout terrain hors champ accepté sans limite) : même appel, bande limitée
-- (28/11, champ 58 : semoir en Strict, demi-tours dans l'herbe derrière la haie) réglage « Recherche de parcours
-- limité au champ » sur Strict : aucune bordure pour le plan, ses demi-tours et ses manœuvres, ni pour la conduite
-- au champ ; seul le champ est permis. `strict` : true, false, ou un véhicule (ou une liste { vehicle = ... }) à lire.
function B.strictFor(v)
    if AutoDrive == nil or AutoDrive.getSetting == nil then
        return false
    end
    if type(v) == "table" and v.vehicle ~= nil then
        v = v.vehicle
    elseif type(v) == "table" and v[1] ~= nil then
        for _, s in ipairs(v) do
            if B.strictFor(s.vehicle) then
                return true
            end
        end
        return false
    end
    local ok, value = call(AutoDrive.getSetting, "restrictToField", v)
    return ok and value == "strict"
end

-- [FP arracheuse-coin-debord] bordure du réglage Strict : toujours la même fonction, reconnue par le générateur
-- (FPPlan.isStrict : aucun débord permis aux manœuvres)
function B.strictOutside()
    return false
end

if FPPlanPreview ~= nil then
    function FPPlanPreview.makeOutside(field, boundary, strict)
        local num = nil
        if ADAutonomousManager ~= nil and ADAutonomousManager.fieldNumber ~= nil and field ~= nil then
            local ok, n = call(ADAutonomousManager.fieldNumber, field)
            num = ok and n or nil
        end
        if type(strict) == "table" then
            strict = B.strictFor(strict)
        end
        if strict == true then
            trace("bordure permise (champ %s) : aucune, réglage Strict (limité au champ), seul le champ est permis", tostring(num or "?"))
            return B.strictOutside
        end
        return B.make(field, boundary, { name = "champ " .. tostring(num or "?") })
    end
end

return B
