-- ============================================================================================================
-- FarmPilot : FieldPlanPreview.lua
-- Aperçu au sol du plan de champ, par commande console (17/11/2026). Aucun effet sur la conduite.
--
-- Règles :
-- - « fpPlan » : véhicule conduit -> champ sous lui (fonctions de champ de FarmPilot), contour du champ
--   (FieldPointGenerator), entrée du champ si FarmPilot la connaît (marqueur du véhicule ou marqueur portant le
--   numéro du champ, près du contour), profil d'outil (FPToolProfile.read), puis calcul ÉTALÉ (FPPlan.newJob,
--   job:step à chaque image avec un petit budget). Un plan déjà mémorisé pour ce champ + cet outil, avec les mêmes
--   réglages, est repris tel quel (FPPlanStore) ; « fpPlan neuf » force un nouveau calcul.
-- - Dessin au sol à chaque image comme les routes de FarmPilot (FPRouteDraw, FieldPlanRouteDraw.lua) : une ligne
--   continue dans l'ordre de passage, lignes / fourrières / outil levé / reculs / manœuvre invalide dans les couleurs
--   des routes, flèches de sens et points des routes, entrée = marqueur de destination, numéro de chaque ligne ;
--   plusieurs véhicules : les lignes prennent la couleur du véhicule.
-- - Coût d'affichage limité : hauteurs du terrain calculées une fois (étalées sur plusieurs images), seulement à
--   la distance d'affichage des routes autour de la caméra, nombre de liaisons et de textes par image plafonné.
-- - « fpPlan off » efface ; « fpPlan save » mémorise le plan affiché (FPPlanStore.put) ; « fpPlan angle <deg|auto> »,
--   « fpPlan tours <n|auto> », « fpPlan vehicules <n> », « fpPlan coins <auto|arrondi|droit> »,
--   « fpPlan chevauchement <m> » changent un réglage puis relancent ; « fpPlan info » rappelle le bilan du plan
--   affiché (manœuvres, dont avec recul, invalides) ; « fpOutil » écrit le profil de l'outil du véhicule conduit.
-- - Bordure praticable (manœuvres) : hors du polygone du champ, on peut rouler si le point n'est sur AUCUN autre
--   champ (gestionnaire de champs du jeu, à défaut ADAutonomousManager.fieldAt) ; réponse gardée par case de 2 m.
--   (17/11) remplacée par FieldPlanBorder.lua : bande de 6 m, sans culture, eau ni obstacle.
-- - Traces privées « [FP-Plan] » par ADTraces.log (rien dans log.txt) ; la console affiche le résultat des commandes.
--
-- Branché par : register.lua (liste des fichiers FieldPlan) ; addModEventListener (loadMap : commandes et
-- chargement des plans ; deleteMap ; update : calcul étalé ; draw : dessin).
-- ============================================================================================================

FPPlanPreview = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPPlanPreview.STEP_BUDGET_MS = 2      -- temps de calcul du plan par image
FPPlanPreview.HEIGHTS_PER_FRAME = 300 -- hauteurs de terrain lues par image
FPPlanPreview.AXIS_BACK = 4 -- [FP arracheuse-axe-marqueur] m de route remontés pour l'axe du marqueur d'entrée (dernier tronçon)
FPPlanPreview.ENTRY_RANGE = 60        -- m : marqueur pris comme entrée s'il est à moins de cette distance du contour
FPPlanPreview.MAX_VEHICLES = 5

FPPlanPreview.HEADLANDS_BY_KIND = {sol = 2, semis = 2, recolte = 2, traitement = 2, fumier = 2, rouleau = 2, broyeur = 2, herbe = 2, taille = 2} -- 2 tours par défaut pour tous les outils (réglable dans la fenêtre)

FPPlanPreview.OUTSIDE_CELL = 2        -- m : cache de la bordure praticable par case
FPPlanPreview.TURN_BORDER = 6         -- (28/11) m de bordure permise comptés pour le demi-tour (« bande6 »)
-- [FP-DEBUT Fourriere-4-tours 1.4.4.1]
FPPlanPreview.SMALL_HARVESTER_WIDTH = 4.05   -- m : récolteuse à coupe intégrée de 4 m ou moins...
FPPlanPreview.SMALL_HARVESTER_HEADLANDS = 4  -- ... au moins 4 tours de fourrière (29/11)
-- [FP-FIN Fourriere-4-tours 1.4.4.1]
FPPlanPreview.HEADLANDS_MAX = 6       -- (28/11) plafond du nombre de tours ajouté pour la place du demi-tour

-- (28/11) tours de fourrière par défaut : au moins assez pour tourner (bande + bordure >= rayon), hors récolte ;
-- outil étroit à grand rayon (semoir à pommes de terre 3 m, 22 m) : 2 tours = 6 m, aucun demi-tour ne passait
-- (29/11) récolte étroite (moins de 5 m de coupe) : au moins 4 tours, plus de place pour tourner
FPPlanPreview.HARVEST_NARROW_WIDTH = 5
FPPlanPreview.HARVEST_NARROW_HEADLANDS = 4
-- [FP-DEBUT arracheuse-fourriere-6-tours] arracheuse (rootEntry) : 6 tours (18 m pour 3 m de coupe), la machine
-- sans l'arracheur (14 m) tient droite dans la fourrière, arracheur au début du rang, au demi-tour de bout de ligne
FPPlanPreview.ROOT_HEADLANDS = 6
-- [FP-FIN arracheuse-fourriere-6-tours]
function FPPlanPreview.minHeadlands(kind, width)
    width = tonumber(width) or 0
    if kind == "recolte" and width > 0.5 and width < FPPlanPreview.HARVEST_NARROW_WIDTH then
        return FPPlanPreview.HARVEST_NARROW_HEADLANDS
    end
    return 0
end

function FPPlanPreview.headlandsFor(kind, width, radius)
    local n = FPPlanPreview.HEADLANDS_BY_KIND[kind] or 2
    n = math.max(n, FPPlanPreview.minHeadlands(kind, width))
    width, radius = tonumber(width) or 0, tonumber(radius) or 0
    if kind ~= "recolte" and width > 0.5 and radius > 0 then
        local need = math.ceil((radius - FPPlanPreview.TURN_BORDER) / width - 0.05)
        n = math.max(n, math.min(FPPlanPreview.HEADLANDS_MAX, need))
    end
    return n
end
-- une couleur par véhicule quand ils sont plusieurs (lignes du parcours, FPRouteDraw)
FPPlanPreview.VEHICLE_COLORS = {
    {0.1, 0.4, 1}, {0.1, 0.9, 0.2}, {0.9, 0.1, 0.9}, {0.1, 0.9, 0.9}, {1, 0.9, 0.1}
}

-- options choisies à la console (gardées jusqu'à la fermeture de la carte)
FPPlanPreview.options = {angle = nil, headlands = nil, vehicles = 1, corners = "auto", overlap = 0.1}
FPPlanPreview.state = nil

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end

local function call(f, ...)
    if FarmPilotCall ~= nil then
        return FarmPilotCall(f, ...)
    end
    return pcall(f, ...)
end

-- distance du point (x, z) au polygone fermé
local function distToPolygon(poly, x, z)
    local best = math.huge
    local n = #poly
    for i = 1, n do
        local a, b = poly[i], poly[i % n + 1]
        local dx, dz = b.x - a.x, b.z - a.z
        local len2 = dx * dx + dz * dz
        local t = 0
        if len2 > 0 then
            t = math.max(0, math.min(1, ((x - a.x) * dx + (z - a.z) * dz) / len2))
        end
        local px, pz = a.x + t * dx - x, a.z + t * dz - z
        local d = math.sqrt(px * px + pz * pz)
        if d < best then
            best = d
        end
    end
    return best
end

local function hasNumber(name, num)
    if type(name) ~= "string" or num == nil then
        return false
    end
    for n in string.gmatch(name, "%d+") do
        if tonumber(n) == tonumber(num) then
            return true
        end
    end
    return false
end

local function terrainY(x, z)
    if g_currentMission ~= nil and g_currentMission.terrainRootNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
    end
    return 0
end

local function cameraPosition()
    if getCamera ~= nil then
        local ok, cam = pcall(getCamera)
        if ok and cam ~= nil and cam ~= 0 then
            local x, _, z = getWorldTranslation(cam)
            return x, z
        end
    end
    local v = AutoDrive ~= nil and AutoDrive.getControlledVehicle ~= nil and AutoDrive.getControlledVehicle() or nil
    if v ~= nil and v.rootNode ~= nil then
        local x, _, z = getWorldTranslation(v.rootNode)
        return x, z
    end
    return nil
end

-- attelage { kind, h, L } ; remarques { "..." }
local function fmtTable(t)
    if t.kind ~= nil then
        return string.format("%s(h=%.2f,L=%.2f)", tostring(t.kind), tonumber(t.h) or 0, tonumber(t.L) or 0)
    end
    local list = {}
    for _, x in ipairs(t) do
        list[#list + 1] = tostring(x)
    end
    return "[" .. table.concat(list, " | ") .. "]"
end

local function fmtNum(v)
    if type(v) == "number" then
        return string.format("%.2f", v)
    end
    if type(v) == "table" then
        return fmtTable(v)
    end
    return tostring(v)
end

-- ------------------------------------------------------------------------------------------------------------
-- Champ, contour, entrée
-- ------------------------------------------------------------------------------------------------------------
-- champ sous le véhicule : field, numéro, contour {{x,z}} ; sinon nil, raison
function FPPlanPreview.fieldUnder(vehicle)
    if ADAutonomousManager == nil or ADAutonomousManager.fieldAt == nil or FieldPointGenerator == nil then
        return nil, "fonctions de champ absentes"
    end
    local node = vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node or vehicle.rootNode
    local x, _, z = getWorldTranslation(node)
    local field = ADAutonomousManager.fieldAt(x, z)
    if field == nil then
        return nil, "pas de champ sous le véhicule"
    end
    local num = ADAutonomousManager.fieldNumber(field)
    local ok, pts
    if FPFieldGround ~= nil and FPFieldGround.boundaryOf ~= nil then
        ok, pts = call(FPFieldGround.boundaryOf, field) -- (18/11) sol de champ continu, voir FieldPlanGround.lua
    else
        ok, pts = call(FieldPointGenerator.getFieldWorldPoints, FieldPointGenerator, field)
    end
    if not ok or type(pts) ~= "table" or #pts < 3 then
        return nil, "contour du champ illisible"
    end
    local boundary = {}
    for i, p in ipairs(pts) do
        boundary[i] = {x = p.x, z = p.z}
    end
    return field, num, boundary
end

-- entrée connue de FarmPilot : marqueur de destination du véhicule, sinon marqueur portant le numéro du champ,
-- s'il est près du contour ; nil sinon
function FPPlanPreview.findEntry(vehicle, fieldNum, boundary)
    if ADGraphManager == nil then
        return nil
    end
    local sm = vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    local first = sm ~= nil and sm.getFirstMarker ~= nil and sm:getFirstMarker() or nil
    if first ~= nil and first.id ~= nil then
        local wp = ADGraphManager:getWayPointById(first.id)
        if wp ~= nil and distToPolygon(boundary, wp.x, wp.z) <= FPPlanPreview.ENTRY_RANGE then
            return {x = wp.x, z = wp.z, arrive = FPPlanDirection ~= nil and FPPlanDirection.arrivalOf(first.id, boundary, vehicle) or nil,
                axis = FPPlanDirection ~= nil and FPPlanDirection.arrivalOf(first.id, boundary, vehicle, FPPlanPreview.AXIS_BACK) or nil}, first.name -- (18/11) route d'accès prise par le véhicule : sens des tours
        end
    end
    local best, bestD, bestName = nil, math.huge, nil
    for _, marker in pairs(ADGraphManager:getMapMarkers() or {}) do
        if hasNumber(marker.name, fieldNum) and marker.id ~= nil then
            local wp = ADGraphManager:getWayPointById(marker.id)
            if wp ~= nil then
                local d = distToPolygon(boundary, wp.x, wp.z)
                if d <= FPPlanPreview.ENTRY_RANGE and (d < bestD or (d == bestD and marker.id < (best and best.id or math.huge))) then
                    best, bestD, bestName = {x = wp.x, z = wp.z, id = marker.id}, d, marker.name
                end
            end
        end
    end
    if best ~= nil then
        return {x = best.x, z = best.z, arrive = FPPlanDirection ~= nil and FPPlanDirection.arrivalOf(best.id, boundary, vehicle) or nil,
            axis = FPPlanDirection ~= nil and FPPlanDirection.arrivalOf(best.id, boundary, vehicle, FPPlanPreview.AXIS_BACK) or nil}, bestName -- (18/11) route d'accès prise par le véhicule : sens des tours
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Entrée du générateur et réglages
-- ------------------------------------------------------------------------------------------------------------
-- réglages (sauvés avec le plan) et leur signature (même signature = plan mémorisé réutilisable)
local function makeSettings(fieldNum, profile, entry, opts, vehicle)
    local vehicles, toolIds = {}, {}
    local widths = type(opts.widths) == "table" and opts.widths or {} -- (étape 8) fpPlan largeurs : une largeur par véhicule
    local n = math.max(1, math.min(FPPlanPreview.MAX_VEHICLES, math.max(opts.vehicles or 1, #widths)))
    for i = 1, n do
        local id = tostring(profile.toolId or "outil")
        if n > 1 then
            id = id .. "#" .. i
        end
        vehicles[i] = {id = id, width = tonumber(widths[i]) or profile.width, offsetX = profile.offsetX or 0, hitch = profile.hitch,
            frontMarker = profile.frontMarker, backMarker = profile.backMarker, canReverse = profile.canReverse ~= false, tractorRadius = profile.tractorRadius, tractorWidth = profile.tractorWidth,
            bodyRear = profile.bodyRear } -- [FP ventor-recul-entree]
        toolIds[i] = id
    end
    local count = opts.headlands or FPPlanPreview.HEADLANDS_BY_KIND[profile.kind] or 2
-- [FP-DEBUT Fourriere-4-tours 1.4.4.1]
    -- (29/11 : « 4 tours de fourrière minimum pour les engins comme elle avec une coupe de 4 m et moins ») récolteuse
    -- automotrice à coupe intégrée (Oxbo MKB-4TR...) de 4 m de large ou moins : au moins 4 tours, la place du demi-tour
    local minHeadlands = nil
    if vehicle ~= nil and ADHarvesterBuiltIn ~= nil and ADHarvesterBuiltIn.hasBuiltInCutter ~= nil
        and (tonumber(profile.width) or 99) <= FPPlanPreview.SMALL_HARVESTER_WIDTH then
        local okB, builtIn = pcall(ADHarvesterBuiltIn.hasBuiltInCutter, vehicle)
        if okB and builtIn then
            minHeadlands = FPPlanPreview.SMALL_HARVESTER_HEADLANDS
            count = math.max(count, minHeadlands)
        end
    end
-- [FP-FIN Fourriere-4-tours 1.4.4.1]
    local s = {
        fieldId = tostring(fieldNum),
        toolIds = toolIds,
        toolLabel = profile.label,
        kind = profile.kind,
        angle = opts.angle,
        angleAuto = opts.angle == nil,
        headlandCount = count,
        minHeadlands = minHeadlands, -- [FP Fourriere-4-tours]
        headerHarvest = vehicle ~= nil and vehicle.spec_combine ~= nil and ADHeaderFlow ~= nil and ADHeaderFlow.attachedHeader ~= nil
            and ADHeaderFlow.attachedHeader(vehicle) ~= nil or nil, -- [FP Moissonneuse-2-passes-entree]
        headlandFirst = profile.headlandFirst == true,
        finishAtEntry = profile.finishAtEntry == true,
        entrySquare = profile.entrySquare == true,
        windrowSide = profile.windrowSide, -- (17/11) andaineur latéral, voir FieldPlanGrass.lua
        standingCrop = profile.standingCrop, -- (17/11) false : rouleau, broyeur, faneuse, andaineur
        turnRadius = profile.turnRadius,
        cornerStyle = opts.corners or "auto",
        borderFree = (FPPlanBorder ~= nil and FPPlanBorder.strictFor ~= nil and FPPlanBorder.strictFor(vehicle)) and "strict" or "bande6", -- (17/11) bordure limitée (FieldPlanBorder.lua) ; (28/11) Strict : aucune
        overlap = opts.overlap or 0.1,
        vehicles = vehicles,
        entry = entry
    }
    local parts = {
        s.fieldId, table.concat(toolIds, "+"), tostring(s.angle), tostring(count), tostring(s.headlandFirst),
        tostring(s.finishAtEntry), tostring(s.entrySquare), fmtNum(s.turnRadius), s.cornerStyle, fmtNum(s.overlap),
        "bordure=" .. tostring(s.borderFree)
    }
    for _, v in ipairs(vehicles) do
        local h = type(v.hitch) == "table" and (tostring(v.hitch.kind) .. ":" .. fmtNum(v.hitch.h) .. ":" .. fmtNum(v.hitch.L)) or "-"
        parts[#parts + 1] = fmtNum(v.width) .. "/" .. fmtNum(v.offsetX) .. "/" .. h .. "/" .. fmtNum(v.frontMarker) .. "/"
            .. fmtNum(v.backMarker) .. "/" .. tostring(v.canReverse)
    end
    parts[#parts + 1] = entry ~= nil and (fmtNum(entry.x) .. "/" .. fmtNum(entry.z)) or "-"
    if profile.pipeSide ~= nil then s.pipeSide = profile.pipeSide parts[#parts + 1] = "goulotte=" .. tostring(profile.pipeSide) end -- (récolte) voir FieldPlanHarvest.lua
    -- [FP-DEBUT arracheuse-plan] arracheuse : entrée en bandes, aperçus cachés ; à trémie : coins en coin droit
    if vehicle ~= nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
        and ADFieldWorkMode.isRootHarvester(vehicle, false) then
        s.rootEntry = true
        parts[#parts + 1] = "arracheuse"
        -- [FP plan-parcours-arracheuse] réglage de départ : ROOT_HEADLANDS tours ; le joueur peut en mettre moins
        s.headlandCount = tonumber(FPPlanPreview.ROOT_HEADLANDS) or s.headlandCount
        s.minHeadlands = nil
        if s.cornerStyle == "auto" and ADFieldWorkMode.isRootHarvester(vehicle, true) then
            s.cornerStyle = "droit"
            parts[#parts + 1] = "coin=droit"
        end
    end
    -- [FP-FIN arracheuse-plan]
    if profile.chopper == true and profile.entrySquare ~= true and profile.pickup ~= true then
        s.chopper = true -- (18/11) coins de l'ensileuse, voir FieldPlanChopperCorner.lua
        parts[#parts + 1] = "ensileuse"
    end
    s.signature = table.concat(parts, ";")
    return s
end

-- bordure praticable autour du champ `field` : true si (x, z) n'est sur aucun autre champ (cache par case)
function FPPlanPreview.makeOutside(field)
    local cache = {}
    local cell = FPPlanPreview.OUTSIDE_CELL
    local function fieldAtPoint(x, z)
        if g_fieldManager ~= nil and g_fieldManager.getFieldAtWorldPosition ~= nil then
            local ok, f = call(g_fieldManager.getFieldAtWorldPosition, g_fieldManager, x, z)
            if ok then
                return f
            end
        end
        if ADAutonomousManager ~= nil and ADAutonomousManager.fieldAt ~= nil then
            return ADAutonomousManager.fieldAt(x, z)
        end
        return nil
    end
    return function(x, z)
        local key = math.floor(x / cell) * 100003 + math.floor(z / cell)
        local v = cache[key]
        if v == nil then
            local cx, cz = (math.floor(x / cell) + 0.5) * cell, (math.floor(z / cell) + 0.5) * cell
            local f = fieldAtPoint(cx, cz)
            v = f == nil or f == field
            cache[key] = v
        end
        return v
    end
end

local function makeInput(boundary, settings, outside)
    return {
        outside = outside,
        boundary = boundary,
        islands = {},
        entry = settings.entry,
-- [FP-DEBUT Fourriere-4-tours 1.4.4.1]
        headlandCount = math.max(tonumber(settings.headlandCount) or 0, tonumber(settings.minHeadlands) or 0),
        minHeadlands = settings.minHeadlands,
-- [FP-FIN Fourriere-4-tours 1.4.4.1]
        headlandFirst = settings.headlandFirst,
        finishAtEntry = settings.finishAtEntry,
        entrySquare = settings.entrySquare,
        windrowSide = settings.windrowSide,
        standingCrop = settings.standingCrop,
        angle = settings.angle,
        turnRadius = settings.turnRadius,
        cornerStyle = settings.cornerStyle,
        overlap = settings.overlap,
        vehicles = settings.vehicles,
        pipeSide = settings.pipeSide, -- (récolte) côté de la goulotte, voir FieldPlanHarvest.lua
        headerHarvest = settings.headerHarvest, -- [FP Moissonneuse-2-passes-entree]
        rootEntry = settings.rootEntry, -- [FP arracheuse-plan]
        chopper = settings.chopper, -- (18/11) ensileuse : coins à elle, voir FieldPlanChopperCorner.lua
        -- [FP-DEBUT plan-bras] pulvérisateur : demi-largeur permise des bras calculée par le plan (FieldPlanArms.lua)
        arms = settings.kind == "traitement" or nil,
        armsProbe = settings.kind == "traitement" and FPPlanArms ~= nil and FPPlanArms.probe or nil
        -- [FP-FIN plan-bras]
    }
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales : lancement, arrêt, mémorisation
-- ------------------------------------------------------------------------------------------------------------
function FPPlanPreview.start(force)
    local vehicle = AutoDrive ~= nil and AutoDrive.getControlledVehicle ~= nil and AutoDrive.getControlledVehicle() or nil
    if vehicle == nil then
        return "fpPlan : montez dans un véhicule posé sur le champ"
    end
    if FPToolProfile == nil or FPToolProfile.read == nil then
        return "fpPlan : profil d'outil indisponible"
    end
    if FPPlan == nil or FPPlan.newJob == nil then
        return "fpPlan : générateur de plan indisponible"
    end
    local okP, profile, why = call(FPToolProfile.read, vehicle)
    if not okP or profile == nil then
        return "fpPlan : pas de profil d'outil (" .. tostring(okP and why or profile) .. ")"
    end
    local field, fieldNum, boundary = FPPlanPreview.fieldUnder(vehicle)
    if field == nil then
        return "fpPlan : " .. tostring(fieldNum)
    end
    local entry, entryName = FPPlanPreview.findEntry(vehicle, fieldNum, boundary)
    local settings = makeSettings(fieldNum, profile, entry, FPPlanPreview.options, vehicle)
    local key = FPPlanStore.key(settings.fieldId, settings.toolIds)
    local state = {key = key, settings = settings, boundary = boundary, phase = "gen", frames = 0, vehicle = vehicle}
    FPPlanPreview.state = state

    local storedPlan, storedSettings = FPPlanStore.get(key)
    if not force and storedPlan ~= nil and storedSettings ~= nil and (storedSettings.signature == settings.signature
        or (FPPlanShown ~= nil and FPPlanShown.preferStored(key, storedPlan, storedSettings, settings))) then -- (17/11) plan rangé = plan conduit : FieldPlanShown.lua
        state.plan = storedPlan
        state.stored = true
        FPPlanPreview.prepare(state)
        trace("champ %s, outil %s : plan mémorisé repris (%s)", settings.fieldId, tostring(profile.label), key)
        return string.format("fpPlan : champ %s, plan mémorisé repris, %s", settings.fieldId, FPPlanPreview.maneuverText(storedPlan))
    end

    local input0 = makeInput(boundary, settings, FPPlanPreview.makeOutside(field, nil, settings.borderFree == "strict"))
    input0.islands = FPFieldGround ~= nil and FPFieldGround.islandsOf ~= nil and FPFieldGround.islandsOf(field) or {} -- [FP plan-ilots]
    local okJ, job = call(FPPlan.newJob, input0)
    if not okJ or job == nil then
        FPPlanPreview.state = nil
        return "fpPlan : calcul impossible (" .. tostring(job) .. ")"
    end
    state.job = job
    trace("champ %s : %d points de contour, outil %s %.1f m, rayon %.1f m, %d fourrière(s) %s, angle %s, %d véhicule(s), entrée %s",
        settings.fieldId, #boundary, tostring(profile.label), profile.width or 0, profile.turnRadius or 0,
        settings.headlandCount, settings.headlandFirst and "avant" or "après", settings.angle and tostring(settings.angle) or "auto",
        #settings.vehicles, entry ~= nil and string.format("%s (%.0f, %.0f)", tostring(entryName), entry.x, entry.z) or "inconnue")
    return string.format("fpPlan : champ %s, calcul en cours (%s)", settings.fieldId, key)
end

function FPPlanPreview.stop()
    FPPlanPreview.state = nil
    return "fpPlan : aperçu effacé"
end

function FPPlanPreview.save()
    local state = FPPlanPreview.state
    if state == nil or state.plan == nil then
        return "fpPlan save : aucun plan affiché"
    end
    local stored = FPPlanStore.put(state.key, state.plan, state.settings)
    if stored == nil then
        return "fpPlan save : plan non mémorisé"
    end
    state.plan = stored
    state.stored = true
    local client = g_server == nil and g_client ~= nil
    return string.format("fpPlan save : plan mémorisé (%s)%s", state.key,
        client and ", client multijoueur : gardé en mémoire seulement" or ", écrit à la prochaine sauvegarde de la partie")
end

-- ------------------------------------------------------------------------------------------------------------
-- Préparation du dessin (segments, paquets, textes)
-- ------------------------------------------------------------------------------------------------------------
-- bilan des manœuvres d'un plan : « n manœuvres, dont x avec recul, y invalides »
function FPPlanPreview.maneuverText(plan)
    local m = plan ~= nil and plan.maneuvers or nil
    if m == nil then
        -- plan mémorisé sans bilan : compté sur les points
        m = {count = 0, reverse = 0, invalid = 0}
        for _, pv in pairs(plan ~= nil and plan.perVehicle or {}) do
            local inTurn, rev, inv = false, false, false
            for _, w in ipairs(pv.waypoints or {}) do
                if w.kind == "turn" then
                    if not inTurn then
                        m.count = m.count + 1
                        inTurn, rev, inv = true, false, false
                    end
                    if w.reverse and not rev then
                        rev = true
                        m.reverse = m.reverse + 1
                    end
                    if w.invalid and not inv then
                        inv = true
                        m.invalid = m.invalid + 1
                    end
                else
                    inTurn = false
                end
            end
        end
    end
    return string.format("%d manœuvres, dont %d avec recul, %d invalides", m.count or 0, m.reverse or 0, m.invalid or 0)
end

-- plan prêt : parcours dessiné comme les routes (FPRouteDraw.build) ; les hauteurs sont lues ensuite, étalées (update)
function FPPlanPreview.prepare(state)
    local entry = state.settings ~= nil and state.settings.entry or nil
    if FPRouteDraw.previewVehicle ~= nil then state.vehicle = FPRouteDraw.previewVehicle(state) end -- (18/11) aperçu dessiné seulement pour son véhicule, voir FieldPlanRouteView.lua
    local route = FPRouteDraw.build(state.plan, {entry = entry, vehicleColors = FPPlanPreview.VEHICLE_COLORS})
    if FPPlanShown ~= nil then FPPlanShown.addLabels(state, route.labels) end -- (17/11) « pas le plan conduit » : FieldPlanShown.lua
    state.route = route
    state.view = {}
    state.labels = route.labels
    state.heightQueue = FPRouteDraw.heightItems(route)
    state.heightIndex = 1
    state.phase = "heights"
    state.segmentCount = #route.conns
end

-- ------------------------------------------------------------------------------------------------------------
-- Mise à jour : calcul étalé puis hauteurs étalées
-- ------------------------------------------------------------------------------------------------------------
function FPPlanPreview.updateState(state)
    if state.phase == "gen" then
        state.frames = state.frames + 1
        local ok, done = call(state.job.step, state.job, FPPlanPreview.STEP_BUDGET_MS)
        if not ok then
            trace("calcul interrompu : %s", tostring(done))
            FPPlanPreview.state = nil
            return
        end
        if done then
            local okR, plan, why = call(state.job.result, state.job)
            if not okR or plan == nil then
                trace("pas de plan : %s", tostring(okR and why or plan))
                FPPlanPreview.state = nil
                return
            end
            state.plan = plan
            state.job = nil
            local count = 0
            for _, pv in pairs(plan.perVehicle or {}) do
                count = count + #(pv.waypoints or {})
            end
            local cov = plan.coverage or {}
            trace("plan prêt en %d images : angle %s, %d fourrière(s), %d points, couverture %.0f / %.0f m² (manque %.0f, double %.0f), empreinte %s",
                state.frames, tostring(plan.angle), #(plan.headlands or {}), count, cov.worked or 0, cov.field or 0,
                cov.missed or 0, cov.overlap or 0, tostring(plan.hash))
            trace("plan : %s", FPPlanPreview.maneuverText(plan))
            for _, w in ipairs(plan.warnings or {}) do
                trace("avertissement du plan : %s", tostring(w))
            end
            FPPlanPreview.prepare(state)
        end
    elseif state.phase == "heights" then
        local queue = state.heightQueue
        local i = state.heightIndex
        local stop = math.min(#queue, i + FPPlanPreview.HEIGHTS_PER_FRAME - 1)
        for k = i, stop do
            local item = queue[k]
            item.y = terrainY(item.x, item.z) -- sol : ADDrawingManager ajoute la hauteur des routes
        end
        state.heightIndex = stop + 1
        if state.heightIndex > #queue then
            state.heightQueue = nil
            state.phase = "ready"
            trace("aperçu prêt : %d segments, %d textes", state.segmentCount or 0, #state.labels)
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Dessin
-- ------------------------------------------------------------------------------------------------------------
function FPPlanPreview.drawState(state)
    if state.phase ~= "ready" or state.route == nil then
        return
    end
    local cx, cz = cameraPosition()
    if cx == nil then
        return
    end
    state.view = state.view or {}
    if FPRouteDraw.drawPreview ~= nil then FPRouteDraw.drawPreview(state, cx, cz) return end -- (18/11) 30 m / 10 m ou plan entier, voir FieldPlanRouteView.lua
    FPRouteDraw.draw(state.route, state.view, cx, cz)
end

-- ------------------------------------------------------------------------------------------------------------
-- Commandes console
-- ------------------------------------------------------------------------------------------------------------
FPPlanPreview.USAGE = "fpPlan [off | save | neuf | info | angle <deg|auto> | tours <n|auto> | vehicules <n> | coins <auto|arrondi|droit> | chevauchement <m>]"
function FPPlanPreview:consoleCommand(arg1, arg2)
    local a = arg1 ~= nil and string.lower(tostring(arg1)) or ""
    if a == "off" then
        return FPPlanPreview.stop()
    elseif a == "save" then
        return FPPlanPreview.save()
    elseif a == "neuf" then
        return FPPlanPreview.start(true)
    elseif a == "angle" then
        local v = tonumber(arg2 or "")
        FPPlanPreview.options.angle = v ~= nil and (v % 180) or nil
        return FPPlanPreview.start(false)
    elseif a == "tours" then
        local v = tonumber(arg2 or "")
        FPPlanPreview.options.headlands = v ~= nil and math.max(0, math.min(10, math.floor(v))) or nil
        return FPPlanPreview.start(false)
    elseif a == "vehicules" then
        local v = tonumber(arg2 or "") or 1
        FPPlanPreview.options.vehicles = math.max(1, math.min(FPPlanPreview.MAX_VEHICLES, math.floor(v)))
        return FPPlanPreview.start(false)
    elseif a == "coins" then
        local v = arg2 ~= nil and string.lower(tostring(arg2)) or "auto"
        if v ~= "auto" and v ~= "arrondi" and v ~= "droit" then
            return "fpPlan coins <auto|arrondi|droit>"
        end
        FPPlanPreview.options.corners = v
        return FPPlanPreview.start(false)
    elseif a == "chevauchement" then
        local v = tonumber(arg2 or "") or 0.1
        FPPlanPreview.options.overlap = math.max(0, math.floor(v * 10 + 0.5) / 10)
        return FPPlanPreview.start(false)
    elseif a == "info" then
        local state = FPPlanPreview.state
        if state == nil or state.plan == nil then
            return "fpPlan info : aucun plan affiché"
        end
        return "fpPlan : " .. FPPlanPreview.maneuverText(state.plan) .. string.format(", %d avertissement(s)", #(state.plan.warnings or {}))
            .. (FPPlanPreview.vehiclesText ~= nil and (", " .. FPPlanPreview.vehiclesText(state.settings)) or "")
    elseif a == "" then
        return FPPlanPreview.start(false)
    end
    return FPPlanPreview.USAGE
end

function FPPlanPreview:toolCommand()
    local vehicle = AutoDrive ~= nil and AutoDrive.getControlledVehicle ~= nil and AutoDrive.getControlledVehicle() or nil
    if vehicle == nil then
        return "fpOutil : montez dans un véhicule"
    end
    if FPToolProfile == nil or FPToolProfile.read == nil then
        return "fpOutil : profil d'outil indisponible"
    end
    local ok, profile, why = call(FPToolProfile.read, vehicle)
    if not ok or profile == nil then
        return "fpOutil : pas de profil (" .. tostring(ok and why or profile) .. ")"
    end
    local keys = {}
    for k, _ in pairs(profile) do
        keys[#keys + 1] = tostring(k)
    end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do
        parts[#parts + 1] = k .. "=" .. fmtNum(profile[k])
    end
    local text = table.concat(parts, " ")
    trace("profil d'outil : %s", text)
    return "fpOutil : " .. text
end

-- ------------------------------------------------------------------------------------------------------------
-- Événements de la carte
-- ------------------------------------------------------------------------------------------------------------
function FPPlanPreview:loadMap()
    FPPlanPreview.state = nil
    FPPlanPreview.options = {angle = nil, headlands = nil, vehicles = 1, corners = "auto", overlap = 0.1, widths = nil}
    if addConsoleCommand ~= nil then
        addConsoleCommand("fpPlan", "FarmPilot : aperçu du plan du champ (fpPlan [off|save|neuf|info|equipe|largeurs <m> <m>...|angle <deg|auto>|tours <n|auto>|vehicules <n>|coins <auto|arrondi|droit>|chevauchement <m>])", "consoleCommand", FPPlanPreview)
        addConsoleCommand("fpOutil", "FarmPilot : profil de l'outil du véhicule conduit", "toolCommand", FPPlanPreview)
    end
    call(FPPlanStore.loadFromXml)
end

function FPPlanPreview:deleteMap()
    FPPlanPreview.state = nil
    if removeConsoleCommand ~= nil then
        removeConsoleCommand("fpPlan")
        removeConsoleCommand("fpOutil")
    end
    FPPlanStore.reset()
end

function FPPlanPreview:update(dt)
    local state = FPPlanPreview.state
    if state ~= nil and state.phase ~= "ready" then
        call(FPPlanPreview.updateState, state)
    end
end

function FPPlanPreview:draw()
    local state = FPPlanPreview.state
    if state ~= nil and FPRouteDraw.previewShown ~= nil and not FPRouteDraw.previewShown(state) then return end -- (18/11) joueur dans le véhicule de l'aperçu, pas au travail, voir FieldPlanRouteView.lua
    if state ~= nil and state.phase == "ready" then
        call(FPPlanPreview.drawState, state)
    end
end

addModEventListener(FPPlanPreview)
