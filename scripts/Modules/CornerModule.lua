-- ============================================================================================================
-- FarmPilot : CornerModule.lua
-- Virages serrés d'une route du réseau : prendre large, petit recul avant le virage, fin de route trop serrée.
-- Commun à tous les attelages (rien de propre à la moissonneuse ni à l'ensileuse).
--
-- Les virages serrés d'une route du réseau sont conduits « de point en point » : le tracteur braque aux points,
-- arrive en butée de direction, et la remorque coupe l'intérieur : l'attelage sort du chemin ou touche un bâtiment au
-- passage. Un vrai chauffeur prend large, et quand même cela ne passe pas, recule un peu pour prendre le virage plus
-- large.
--
-- Quand une route du réseau est donnée, chaque virage serré est examiné. Un virage est un seul point aigu, ou plusieurs
-- points proches qui tournent du même côté (une courbe dessinée avec beaucoup de points, un demi-tour autour d'une
-- place de parking) : leurs angles s'additionnent. Un virage compte quand il tourne d'au moins BEND_MIN_ANGLE et que
-- son rayon dessiné est plus petit que le rayon de braquage de l'attelage.
--
-- Pour chaque virage :
--   1. candidats : les plus courts chemins au vrai rayon de braquage (arc, droite, arc) d'un point de la route avant
--      le virage à un point de la route après, pour que prendre large à l'entrée ou à la sortie vienne tout seul ;
--   2. la route dessinée est conduite d'abord dans une simulation de tout l'attelage (le tracteur suit la ligne comme
--      AutoDrive, braquage limité à son rayon, la remorque suit son point d'attelage). Les caisses du tracteur et de
--      la remorque sont contrôlées chaque mètre contre les obstacles fixes, les champs (sauf si la route est déjà sur
--      un champ) et le maillage de la route (quand la route est dessus). L'attelage passe : virage gardé tel quel
--      (08/11) ;
--   3. sinon, chaque candidat est simulé de la même façon, le plus grand rayon d'abord ; le premier qui passe
--      remplace le virage ;
--   4. sinon, manœuvre : l'attelage s'arrête à un point avant le virage, recule tout droit de quelques mètres (la
--      place derrière est contrôlée) et prend le virage de là ; (18/11) avec un outil traîné, son angle avec le
--      tracteur est surveillé pendant le recul, et l'outil est redressé en avançant tout droit quand il part de côté ;
--   5. quand rien ne passe, le virage reste tel quel (log « nothing fits »).
-- Les points insérés sont des points de type pathfinder (sans id), comme le fait déjà le contournement d'obstacle.
--
-- Règles :
-- - 08/11 : le virage n'est touché que si c'est nécessaire : l'attelage passe la route dessinée = virage gardé tel
--   quel ;
-- - 08/11 : le plus grand rayon qui passe d'abord (virage plus doux et plus rapide), le vrai rayon en dernier ;
-- - 11/11 : tous les outils attelés comptent, avec ou sans cuve ; dans la simulation le tracteur braque au rayon de
--   ses roues ; quand il peut tourner le virage dessiné, il suit la ligne et seul l'outil ou la remorque derrière est
--   contrôlé sur la route dessinée ;
-- - 07/11 et 08/11 : fin de route trop serrée : manœuvre avant d'arriver ou autre chemin d'arrivée, le plus rapide ;
-- - 18/11 : recul de manœuvre avec un outil traîné (broyeur traîné coincé contre un lampadaire) : le recul part
--   seulement si l'outil est droit (moins de REVERSE_START_ANGLE). Au-delà de REVERSE_ANGLE_MAX pendant le recul,
--   arrêt, STRAIGHTEN_DISTANCE m tout droit en avant pour le redresser, puis le recul reprend vers la même ligne.
--   STRAIGHTEN_MAX redressements au plus, ensuite le virage est pris de là. Jamais plus de STRAIGHTEN_DISTANCE m
--   devant le point d'arrêt (le virage est juste après). La place pour reculer est contrôlée avec une marge de plus
--   de chaque côté (REVERSE_TRAILER_MARGIN, CornerModuleBends.lua).
--
-- Ce fichier : la table, les réglages communs, les outils partagés, la géométrie de l'attelage, les contrôles du
-- terrain, la simulation de l'attelage le long d'une ligne, les plus courts chemins arc-droite-arc, et la conduite à
-- chaque image (recul avant un virage, appel de la manœuvre de fin de route). Le reste, par sujet, dans des fichiers
-- chargés juste après celui-ci (register.lua) :
--   CornerModuleBends.lua         virages de la route : repérer, redessiner plus large, sinon reculer avant
--   CornerModuleEndRoute.lua      fin de route trop serrée : simulation de l'arrivée, autre chemin d'arrivée (détour)
--   CornerModuleEndManoeuvre.lua  manœuvre de fin de route : calcul, puis conduite
--
-- Branché par : Specialization.lua (ADCornerModule:new -> vehicle.ad.cornerModule) ; DrivePathModuleObstacles.lua
-- (prepareRoute -> smoothRoute, handleDrivingModules -> handle, resetDrivingModules -> reset) ;
-- DrivePathModuleStuck.lua (isModuleManoeuvring -> isControlling) ; GraphManager.lua (pathFromTo -> avoidTightEnd,
-- markChanges vide endCache) ; TrafficYieldModule.lua (getTrainRadius -> getWheelRadius).
-- ============================================================================================================

ADCornerModule = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages communs
-- ------------------------------------------------------------------------------------------------------------
ADCornerModule.DEBUG = false -- temporary diagnostic logs for the tests
ADCornerModule.TRACE = false -- (09/11) chaque essai de virage dans le journal (bestPath, CornerModuleBends.lua) : coupé

local atan2 = math.atan2 or math.atan
local PI, TWO_PI = math.pi, 2 * math.pi

ADCornerModule.RADIUS_MAX = 14                 -- m, a larger estimate is a wheel data oddity
ADCornerModule.GROUND_CLEARANCE = 0.4          -- m above the ground where obstacles start (slabs, kerbs, plates do not count)
ADCornerModule.SIM_STEP = 0.5                  -- m per simulated step
ADCornerModule.CHECK_STEP = 1                  -- m between two body checks
ADCornerModule.GROUND_STEP = 2                 -- m between two field / road checks
ADCornerModule.BODY_MARGIN = 0.3               -- m added on each side of the bodies
ADCornerModule.REVERSE_SPEED = 6               -- km/h
ADCornerModule.REVERSE_TIMEOUT = 40000         -- ms
ADCornerModule.REAR_BLOCKED_TIME = 1500        -- ms the rear sensor must stay blocked to stop backing
ADCornerModule.ROAD_RAY_HEIGHT = 3             -- m above the terrain for the road mesh raycast
ADCornerModule.TYPES = {{1, 1}, {-1, -1}, {1, -1}, {-1, 1}} -- arc, straight, arc: turning sides (+1 = increasing angle)
ADCornerModule.FOLLOW_LINE = true               -- (11/11) tracteur qui peut tourner le virage : il suit la ligne dessinée
ADCornerModule.REVERSE_ANGLE_MAX = math.rad(15)   -- (18/11) outil traîné : au-delà pendant le recul, il est redressé
ADCornerModule.REVERSE_START_ANGLE = math.rad(10) -- (18/11) outil traîné : le recul part, ou reprend, en dessous seulement
ADCornerModule.STRAIGHTEN_DISTANCE = 5            -- (18/11) m tout droit en avant pour redresser l'outil (et au plus
                                                  -- devant le point d'arrêt)
ADCornerModule.STRAIGHTEN_MAX = 3                 -- (18/11) redressements au plus ; au-delà, le virage est pris de là
ADCornerModule.STRAIGHTEN_SPEED = 5               -- (18/11) km/h en avant pendant un redressement
ADCornerModule.STRAIGHTEN_TIMEOUT = 15000         -- (18/11) ms au plus pour un redressement
ADCornerModule.STRAIGHTEN_LOOK_AHEAD = 30         -- (18/11) m : point visé loin devant, sur la ligne de recul

-- ------------------------------------------------------------------------------------------------------------
-- Outils partagés (angles, distances, points du réseau)
-- Publiés dans la table (ADCornerModule.wrap...) pour les fichiers CornerModuleBends, EndRoute et EndManoeuvre.
-- ------------------------------------------------------------------------------------------------------------
local function wrap(a)
    a = (a + PI) % TWO_PI
    if a < 0 then
        a = a + TWO_PI
    end
    return a - PI
end
ADCornerModule.wrap = wrap

local function headingOf(dx, dz)
    return atan2(dx, dz)
end
ADCornerModule.headingOf = headingOf

-- body box of one unit seen from its reference point (x, z, heading a): front / rear along the heading, half width
local function bodyBox(unit, x, z, a)
    local root = unit.components[1].node
    local length = unit.size ~= nil and unit.size.length or 6
    local width = unit.size ~= nil and unit.size.width or 3
    local offset = unit.size ~= nil and unit.size.lengthOffset or 0
    local cx, _, cz = localToWorld(root, 0, 0, offset)
    local c = (cx - x) * math.sin(a) + (cz - z) * math.cos(a)
    return {front = c + length / 2, rear = c - length / 2, half = width / 2}
end
ADCornerModule.bodyBox = bodyBox

local function isNetworkPoint(wp)
    return wp ~= nil and wp.id ~= nil and not wp.isPathFinderPoint
end
ADCornerModule.isNetworkPoint = isNetworkPoint

local function segHeading(a, b)
    return headingOf(b.x - a.x, b.z - a.z)
end
ADCornerModule.segHeading = segHeading

local function dist(a, b)
    return MathUtil.vector2Length(b.x - a.x, b.z - a.z)
end
ADCornerModule.dist = dist

-- signed turn at point i of a list (from i-1 -> i to i -> i+1)
local function turnAt(list, i)
    local a, b, c = list[i - 1], list[i], list[i + 1]
    if a == nil or b == nil or c == nil or dist(a, b) < 0.05 or dist(b, c) < 0.05 then
        return 0
    end
    return wrap(segHeading(b, c) - segHeading(a, b))
end
ADCornerModule.turnAt = turnAt

-- ------------------------------------------------------------------------------------------------------------
-- Mise en place
-- ------------------------------------------------------------------------------------------------------------
function ADCornerModule:log(text, ...)
    if ADCornerModule.DEBUG then
        local name = self.vehicle.ad ~= nil and self.vehicle.ad.stateModule ~= nil and self.vehicle.ad.stateModule:getName() or "?"
        print(string.format("[AD-Virage] %s (%s): " .. text, tostring(name), tostring(self.vehicle.id), ...))
    end
end

function ADCornerModule:new(vehicle)
    local o = {}
    setmetatable(o, self)
    self.__index = self
    o.vehicle = vehicle
    o.reversing = false
    o.backTimer = AutoDriveTON:new()
    o.rearBlockedTimer = AutoDriveTON:new()
    o.straightenTimer = AutoDriveTON:new()
    return o
end

function ADCornerModule.isEnabled()
    local enabled = AutoDrive.getSetting("cornerSwingEnabled")
    return enabled == nil or enabled == true or enabled == 1
end

-- ------------------------------------------------------------------------------------------------------------
-- Géométrie de l'attelage (rayon de braquage, attelage, caisses)
-- ------------------------------------------------------------------------------------------------------------
-- (11/11) tous les véhicules de l'attelage, le tracteur en premier, avec ou sans cuve : AutoDrive.getAllUnits ne
-- garde que les outils qui ont une cuve (un déchaumeur, une faucheuse, une charrue, une masse étaient invisibles et
-- l'attelage vu comme « tracteur seul »)
function ADCornerModule.trainUnits(vehicle)
    local root = vehicle.getRootVehicle ~= nil and vehicle:getRootVehicle() or vehicle
    local units, seen = { root }, { [root] = true }
    local function add(list)
        for _, unit in pairs(list or {}) do
            if unit ~= nil and not seen[unit] then
                seen[unit] = true
                units[#units + 1] = unit
            end
        end
    end
    add(AutoDrive.getAllUnits ~= nil and AutoDrive.getAllUnits(root) or nil)
    add(AutoDrive.getAllImplements ~= nil and AutoDrive.getAllImplements(root, false) or nil)
    return units
end

function ADCornerModule:readTrain()
    local width = self.vehicle.size ~= nil and self.vehicle.size.width or 3
    local trailerLength = 0
    local units = ADCornerModule.trainUnits(self.vehicle)
    if units ~= nil then
        for _, unit in pairs(units) do
            if unit.size ~= nil then
                if unit.size.width ~= nil then
                    width = math.max(width, unit.size.width)
                end
                if unit ~= self.vehicle and unit.size.length ~= nil then
                    trailerLength = math.max(trailerLength, unit.size.length)
                end
            end
        end
    end
    self.width = width
    self.trailerLength = trailerLength
    -- turning radius: the vehicle file value (AutoDrive.getDriverRadius) is sometimes far too small
    -- (Patriot 4450: 3.9 m). The steering geometry of the wheels gives a second estimate: the larger one wins.
    self.fileRadius = ADCornerModule.getFileRadius(self.vehicle)
    self.wheelRadius = ADCornerModule.getWheelRadius(self.vehicle)
    self.radius = math.max(self.fileRadius or 0, self.wheelRadius or 0)
    if self.radius < 3 then
        self.radius = 6
    end
    self.radius = math.min(self.radius, ADCornerModule.RADIUS_MAX)
    -- (11/11) dans la simulation, le tracteur braque au rayon de ses roues quand on le connaît (son vrai braquage) :
    -- la valeur du fichier (6,0 m pour un tracteur qui tourne à 4,0 m) l'empêchait de suivre un virage dessiné à
    -- 5,8 m, il sortait de la ligne et le virage était redessiné sans besoin. Le rayon de l'attelage (self.radius)
    -- reste celui qui choisit les virages à examiner et les rayons des virages redessinés ; la remorque est toujours
    -- simulée derrière.
    self.steerRadius = self.radius
    if self.wheelRadius ~= nil and self.wheelRadius >= 3 then
        self.steerRadius = math.min(self.wheelRadius, ADCornerModule.RADIUS_MAX)
    end
    self.height = PathFinderModule.getTrainHeight ~= nil and PathFinderModule.getTrainHeight(self.vehicle) or 3
    local dpm = self.vehicle.ad ~= nil and self.vehicle.ad.drivePathModule or nil
    self.lookAhead = dpm ~= nil and dpm.min_lookAhead or nil
    if self.lookAhead == nil and AutoDrive.getMinLookaheadByVehicleType ~= nil then
        self.lookAhead = AutoDrive.getMinLookaheadByVehicleType(self.vehicle)
    end
    self.lookAhead = math.max(3, self.lookAhead or 5)
    self:readGeometry()
end

-- hitch, trailer axle distance and bodies: the exact geometry of the band turn when a trailer is hitched,
-- else the tractor alone. Reference point: the axle of the tractor (AI direction node)
function ADCornerModule:readGeometry()
    self.geo = nil
    self.geoSource = "tractor alone"
    self.geoWhy = nil
    if self.trailerLength > 0 and ADBandTurn ~= nil and ADBandTurn.getGeometry ~= nil then
        local ok, geo, why = FarmPilotCall(ADBandTurn.getGeometry, self.vehicle)
        if ok and geo == nil then
            self.geoWhy = why -- "pas de remorque a roues": mounted tools only (end manoeuvre: part of the tractor)
        end
        if ok and geo ~= nil and geo.tractorBox ~= nil and geo.trailerBox ~= nil then
            self.geo = {hitch = geo.hitch, trailer = geo.trailer, tractorBox = geo.tractorBox, trailerBox = geo.trailerBox}
            self.geoSource = "measured"
        end
    end
    if self.geo == nil then
        local node = self.vehicle.getAIDirectionNode ~= nil and self.vehicle:getAIDirectionNode() or self.vehicle.components[1].node
        local x, _, z = getWorldTranslation(node)
        local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
        local box = bodyBox(self.vehicle, x, z, headingOf(dx, dz))
        self.geo = {hitch = 0, trailer = 0, tractorBox = box}
        if self.trailerLength > 0 and self.geoWhy == "pas de remorque a roues" then
            -- (11/11) outils portés (sans roues au sol) : ils tournent avec le tracteur, une seule caisse qui les
            -- englobe (comme la manœuvre de fin de route), au lieu d'une remorque estimée
            self.geo.tractorBox = self:mountedBox(x, z, headingOf(dx, dz), box)
            self.geoSource = "mounted tools"
        elseif self.trailerLength > 0 then
            -- trailer seen but not measured: usual proportions (hitch behind the axle, axle at 60 % of the length)
            local L = self.trailerLength
            self.geo.hitch = math.max(0.5, -box.rear - 0.3)
            self.geo.trailer = 0.6 * L
            self.geo.trailerBox = {front = 0.6 * L, rear = -0.4 * L, half = self.width / 2}
            self.geoSource = "estimated"
        end
    end
end

-- tractor body and every tool of the train in one box (tools rigidly mounted on the tractor), seen from x, z, a
function ADCornerModule:mountedBox(x, z, a, tractorBox)
    local box = {front = tractorBox.front, rear = tractorBox.rear, half = tractorBox.half}
    for _, unit in ipairs(ADCornerModule.trainUnits(self.vehicle)) do
        if unit ~= self.vehicle and unit.components ~= nil and unit.components[1] ~= nil then
            local b = bodyBox(unit, x, z, a)
            box.front, box.rear, box.half = math.max(box.front, b.front), math.min(box.rear, b.rear), math.max(box.half, b.half)
        end
    end
    return box
end

-- turning radius from the wheels: wheelbase / tan(max steering angle) + half track (bicycle model),
-- nil when the wheel data is not available. All wheels steered (4WS): half the wheelbase counts.
-- (02/12, REX 4-070 + broyeur porté, sortie du magasin : virage redessiné à 10,3 m pour un tracteur qui tourne à
-- 4,3 m) : AutoDrive.getDriverRadius met 9 m (PathFinderModule.PP_CELL_X) dès qu'un outil est attelé et que rien ne
-- donne plus de 5 m ; ce n'est pas un rayon du véhicule. Ici : rayon des outils et du véhicule déclarés, sans ce
-- remplissage ; sans aucune valeur, 0 : le rayon des roues décide (jamais un rayon fixe de 9 m)
function ADCornerModule.getFileRadius(vehicle)
    local radius = 0
    if AIVehicleUtil ~= nil and AIVehicleUtil.getAttachedImplementsMaxTurnRadius ~= nil then
        radius = math.max(radius, AIVehicleUtil.getAttachedImplementsMaxTurnRadius(vehicle) or 0)
    end
    if vehicle.getAttachedImplements ~= nil and AIVehicleUtil ~= nil and AIVehicleUtil.getMaxToolRadius ~= nil then
        for _, implement in pairs(vehicle:getAttachedImplements()) do
            radius = math.max(radius, AIVehicleUtil.getMaxToolRadius(implement) or 0)
        end
    end
    if vehicle.maxTurningRadius ~= nil then
        radius = math.max(radius, vehicle.maxTurningRadius)
    end
    return radius
end

function ADCornerModule.getWheelRadius(vehicle)
    local spec = vehicle.spec_wheels
    if spec == nil or spec.wheels == nil or vehicle.components == nil or vehicle.components[1] == nil then
        return nil
    end
    local root = vehicle.components[1].node
    local steerMax, steerZ, steerCount, fixedZ, fixedCount = 0, 0, 0, 0, 0
    local xMin, xMax = math.huge, -math.huge
    -- [FP-DEBUT rayon-4rd]
    local steerZMin, steerZMax = math.huge, -math.huge
    -- [FP-FIN rayon-4rd]
    -- [FP-DEBUT ventor-roues-appui 1.6.8.0]
    -- roues d'appui (roues de jauge d'une coupe, roues de transport folles) : elles ne portent pas le véhicule et
    -- ne fixent pas son axe de rotation. Ventor 4150 : 2 roues de coupe (charge 0,4) + 2 roues folles (0,3) à 6-7 m
    -- devant, comptées comme essieu fixe -> empattement 9 m, rayon 13,7 m au lieu de ~6 m.
    local maxLoad = 0
    for _, wheel in pairs(spec.wheels) do
        local physics = wheel.physics or wheel
        if type(physics.restLoad) == "number" then
            maxLoad = math.max(maxLoad, physics.restLoad)
        end
    end
    local steerNodes = {}
    for _, wheel in pairs(spec.wheels) do
        local physics = wheel.physics or wheel
        if wheel.node ~= nil and math.max(math.abs(physics.rotMax or 0), math.abs(physics.rotMin or 0)) > 0.05 then
            steerNodes[wheel.node] = true
        end
    end
    local supportCount, supportWhy = 0, {}
    local function isSupportWheel(wheel, physics)
        if physics.versatileYRot == true then
            return "folle"
        end
        if maxLoad > 0 and type(physics.restLoad) == "number" then
            if physics.restLoad < 0.25 * maxLoad then
                return string.format("charge %.1f/%.1f", physics.restLoad, maxLoad)
            end
            return nil
        end
        -- charge inconnue : roue fixe sur une autre pièce que le châssis, sans roue directrice (coupe relevable)
        if wheel.node ~= root and not steerNodes[wheel.node] then
            return "autre piece"
        end
        return nil
    end
    -- [FP-FIN ventor-roues-appui 1.6.8.0]
    for _, wheel in pairs(spec.wheels) do
        local physics = wheel.physics or wheel
        -- [FP-DEBUT ventor-roues-appui 1.6.8.0]
        local support = nil
        if wheel.node ~= nil and physics.positionX ~= nil and math.max(math.abs(physics.rotMax or 0), math.abs(physics.rotMin or 0)) <= 0.05 then
            support = isSupportWheel(wheel, physics)
            if support ~= nil then
                supportCount = supportCount + 1
                supportWhy[support] = (supportWhy[support] or 0) + 1
            end
        end
        -- [FP-FIN ventor-roues-appui 1.6.8.0]
        if wheel.node ~= nil and physics.positionX ~= nil and support == nil then
            local x, _, z = localToLocal(wheel.node, root, physics.positionX, physics.positionY or 0, physics.positionZ or 0)
            local rot = math.max(math.abs(physics.rotMax or 0), math.abs(physics.rotMin or 0))
            if rot > 0.05 then
                steerMax = math.max(steerMax, rot)
                steerZ, steerCount = steerZ + z, steerCount + 1
                -- [FP-DEBUT rayon-4rd]
                steerZMin, steerZMax = math.min(steerZMin, z), math.max(steerZMax, z)
                -- [FP-FIN rayon-4rd]
            else
                fixedZ, fixedCount = fixedZ + z, fixedCount + 1
            end
            xMin, xMax = math.min(xMin, x), math.max(xMax, x)
        end
    end
    if steerCount == 0 or steerMax <= 0.05 or steerMax >= math.rad(80) then
        return nil
    end
    local wheelbase
    if fixedCount > 0 then
        wheelbase = math.abs(steerZ / steerCount - fixedZ / fixedCount)
    -- [FP-DEBUT rayon-4rd]
    -- toutes les roues braquent (4 roues directrices) : le centre de rotation est entre les essieux, la moitié de
    -- l'écart entre essieux avant et arrière compte
    elseif steerCount >= 2 and steerZMax - steerZMin >= 1 then
        wheelbase = (steerZMax - steerZMin) / 2
    -- [FP-FIN rayon-4rd]
    else
        wheelbase = (vehicle.size ~= nil and vehicle.size.length or 4) * 0.3
    end
    if wheelbase < 1 then
        return nil
    end
    -- [FP-DEBUT rayon-4rd]
    local result = wheelbase / math.tan(steerMax) + (xMax - xMin) / 2
    if vehicle.fpWheelRadiusLogged ~= result then
        vehicle.fpWheelRadiusLogged = result
        print(string.format("[AD-Virage] %s: roues directrices %d, fixes %d, braquage %.0f deg, empattement %.2f m, voie %.2f m, rayon roues %.1f m",
            tostring(vehicle.getName ~= nil and vehicle:getName() or "?"), steerCount, fixedCount, math.deg(steerMax), wheelbase, xMax - xMin, result))
        -- [FP-DEBUT ventor-roues-appui 1.6.8.0]
        if supportCount > 0 then
            local parts = {}
            for why, n in pairs(supportWhy) do
                table.insert(parts, string.format("%d %s", n, why))
            end
            table.sort(parts)
            print(string.format("[AD-Virage] %s: %d roue(s) d'appui pas comptée(s) (%s), rayon du fichier %.1f m",
                tostring(vehicle.getName ~= nil and vehicle:getName() or "?"), supportCount, table.concat(parts, ", "), vehicle.maxTurningRadius or -1))
        end
        -- [FP-FIN ventor-roues-appui 1.6.8.0]
    end
    return result
    -- [FP-FIN rayon-4rd]
end

-- ------------------------------------------------------------------------------------------------------------
-- Contrôles du terrain (obstacles fixes, champ, maillage de la route)
-- ------------------------------------------------------------------------------------------------------------
function ADCornerModule:collisionCallback(node)
    if node == nil or node == 0 or node == g_currentMission.terrainRootNode then
        return true
    end
    local object = g_currentMission.nodeToObject[node]
    if object == nil then
        local parent = getParent(node)
        if parent ~= nil and parent ~= 0 then
            object = g_currentMission.nodeToObject[parent]
        end
    end
    if object ~= nil then
        local root = self.vehicle:getRootVehicle()
        if object == self.vehicle or object == root or AutoDrive:checkIsConnected(root, object) then
            return true
        end
        -- vehicles move: they are not a reason to refuse a bend
        if object.ad ~= nil or object.spec_motorized ~= nil or object.spec_attachable ~= nil then
            return true
        end
    elseif not ADSensor.isElementBlockingVehicle(self, node) then
        return true
    end
    self.hits = self.hits + 1
    if self.hitName == nil then
        self.hitName = getName ~= nil and getName(node) or tostring(node)
    end
    return false
end

function ADCornerModule:roadCallback(hitObjectId, x, y, z, distance)
    if hitObjectId ~= nil and hitObjectId ~= 0 then
        self.roadHit = true
    end
    return false
end

-- true when a road mesh (CollisionFlag.ROAD) lies under the point
function ADCornerModule:isOnRoadMesh(x, z)
    if raycastClosest == nil or CollisionFlag == nil or CollisionFlag.ROAD == nil then
        return false
    end
    self.roadHit = false
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 300, z)
    raycastClosest(x, y + ADCornerModule.ROAD_RAY_HEIGHT, z, 0, -1, 0, ADCornerModule.ROAD_RAY_HEIGHT * 2, "roadCallback", self, CollisionFlag.ROAD)
    return self.roadHit
end

function ADCornerModule:isOnField(x, z)
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 300, z)
    return AutoDrive.checkIsOnField(x, y, z) == true
end

-- one body (box seen from x, z, heading a) against static obstacles
-- (18/11) extra : marge en plus de chaque côté (recul avec un outil traîné), facultative
function ADCornerModule:isBodyClear(x, z, a, box, extra)
    local s, c = math.sin(a), math.cos(a)
    local mid = (box.front + box.rear) / 2
    local cx, cz = x + s * mid, z + c * mid
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, cx, 300, cz)
    self.hits = 0
    self.hitName = nil
    local halfHeight = math.max(0.5, self.height - ADCornerModule.GROUND_CLEARANCE) / 2
    overlapBox(cx, y + ADCornerModule.GROUND_CLEARANCE + halfHeight, cz, 0, a, 0, box.half + ADCornerModule.BODY_MARGIN + (extra or 0), halfHeight, (box.front - box.rear) / 2,
        "collisionCallback", self, AutoDrive.collisionMaskTerrain, true, true, true, true)
    return self.hits == 0
end

-- wide bend: true when the drawn route next to x, z lies on the road mesh (its points are looked at once)
function ADCornerModule:isLineOnRoad(reference, x, z)
    local line = reference.wideLine
    local best, bestD = nil, math.huge
    for k, q in ipairs(line) do
        local d = MathUtil.vector2Length(q.x - x, q.z - z)
        if d < bestD then
            best, bestD = k, d
        end
    end
    if best == nil then
        return false
    end
    reference.wideRoad = reference.wideRoad or {}
    if reference.wideRoad[best] == nil then
        reference.wideRoad[best] = self:isOnRoadMesh(line[best].x, line[best].z)
    end
    return reference.wideRoad[best]
end

-- wheels of one axle (x, z, heading a): on a field / off the road mesh
function ADCornerModule:isAxleGroundOk(x, z, a, half, reference)
    local nx, nz = math.cos(a), -math.sin(a)
    for _, side in ipairs({-1, 1}) do
        local px, pz = x + nx * half * side, z + nz * half * side
        if not reference.onField and self:isOnField(px, pz) then
            return false, "field"
        end
        if reference.onRoad and not self:isOnRoadMesh(px, pz) then
            return false, "off the road"
        end
        -- a wide bend stays on the road: no wheel off the road mesh where the drawn route is on it
        if reference.wideLine ~= nil and not reference.onRoad and not self:isOnRoadMesh(px, pz) and self:isLineOnRoad(reference, px, pz) then
            return false, "off the road (wide bend)"
        end
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Simulation de l'attelage le long d'une ligne de points
-- ------------------------------------------------------------------------------------------------------------
-- one step of ds metres with curvature k: the trailer axle follows the hitch
function ADCornerModule:move(pose, ds, k)
    local x, z, a = pose.x, pose.z, pose.a
    if math.abs(k) < 1e-6 then
        x, z = x + math.sin(a) * ds, z + math.cos(a) * ds
    else
        local na = a + k * ds
        x = x + (math.cos(a) - math.cos(na)) / k
        z = z + (math.sin(na) - math.sin(a)) / k
        a = na
    end
    local tx, tz = pose.tx, pose.tz
    if self.geo.trailer > 0 then
        local hx, hz = x - math.sin(a) * self.geo.hitch, z - math.cos(a) * self.geo.hitch
        local vx, vz = hx - tx, hz - tz
        local l = math.sqrt(vx * vx + vz * vz)
        if l > 1e-6 then
            tx, tz = hx - vx / l * self.geo.trailer, hz - vz / l * self.geo.trailer
        end
    end
    return {x = x, z = z, a = wrap(a), tx = tx, tz = tz}
end

-- train standing straight at x, z, heading a
function ADCornerModule:straightPose(x, z, a)
    local back = self.geo.hitch + self.geo.trailer
    return {x = x, z = z, a = a, tx = x - math.sin(a) * back, tz = z - math.cos(a) * back}
end

function ADCornerModule:trailerHeading(pose)
    local hx, hz = pose.x - math.sin(pose.a) * self.geo.hitch, pose.z - math.cos(pose.a) * self.geo.hitch
    return headingOf(hx - pose.tx, hz - pose.tz)
end

-- checks one simulated pose: bodies against obstacles, axles on the ground allowed
-- (18/11) extra : marge en plus de chaque côté des caisses (facultative, voir isReverseClear)
function ADCornerModule:checkPose(pose, reference, ground, extra)
    local geo = self.geo
    -- (11/11) route dessinée qu'il peut tourner : le tracteur suit la ligne, pas contrôlé (reference.tractorFollowsLine)
    local follows = reference.tractorFollowsLine == true
    if not follows and not self:isBodyClear(pose.x, pose.z, pose.a, geo.tractorBox, extra) then
        return false, "obstacle '" .. tostring(self.hitName) .. "' (tractor)"
    end
    local b = nil
    if geo.trailer > 0 and geo.trailerBox ~= nil then
        b = self:trailerHeading(pose)
        if not self:isBodyClear(pose.tx, pose.tz, b, geo.trailerBox, extra) then
            return false, "obstacle '" .. tostring(self.hitName) .. "' (trailer)"
        end
    end
    if ground then
        local ok, reason = true, nil
        if not follows then
            ok, reason = self:isAxleGroundOk(pose.x, pose.z, pose.a, geo.tractorBox.half, reference)
        end
        if not ok then
            return false, reason .. " (tractor)"
        end
        if b ~= nil then
            ok, reason = self:isAxleGroundOk(pose.tx, pose.tz, b, geo.trailerBox.half, reference)
            if not ok then
                return false, reason .. " (trailer)"
            end
        end
    end
    return true
end

-- drives the train along the points like AutoDrive does (target LOOKAHEAD ahead on the line, steering limited
-- to the turning radius) and checks it every CHECK_STEP metres. Returns clear, reason
function ADCornerModule:simulate(points, start, reference)
    local pose = start
    local kMax = 1 / (self.steerRadius or self.radius) -- (11/11) vrai braquage du tracteur, voir readTrain
    local index = 1 -- segment points[index] -> points[index + 1] the tractor is on
    local total = 0
    for n = 2, #points do
        total = total + MathUtil.vector2Length(points[n].x - points[n - 1].x, points[n].z - points[n - 1].z)
    end
    local maxSteps = math.ceil((total * 1.6 + 20) / ADCornerModule.SIM_STEP)
    local sinceCheck, sinceGround = ADCornerModule.CHECK_STEP, ADCornerModule.GROUND_STEP
    local last = points[#points]
    self.simEnd = nil
    for _ = 1, maxSteps do
        -- progress: projection on the current segment
        while index < #points - 1 do
            local a, b = points[index], points[index + 1]
            local vx, vz = b.x - a.x, b.z - a.z
            local l2 = vx * vx + vz * vz
            if l2 > 1e-6 and ((pose.x - a.x) * vx + (pose.z - a.z) * vz) / l2 < 1 then
                break
            end
            index = index + 1
        end
        local a, b = points[index], points[index + 1]
        local vx, vz = b.x - a.x, b.z - a.z
        local l = math.sqrt(vx * vx + vz * vz)
        if index >= #points - 1 and (pose.x - last.x) * vx + (pose.z - last.z) * vz >= 0 then
            break -- past the last point
        end
        -- target: the point of the line LOOKAHEAD metres from the tractor
        local tx, tz = last.x, last.z
        local remaining = self.lookAhead
        local px, pz = pose.x, pose.z
        if l > 1e-6 then
            local t = math.max(0, math.min(1, ((pose.x - a.x) * vx + (pose.z - a.z) * vz) / (l * l)))
            px, pz = a.x + vx * t, a.z + vz * t
        end
        for n = index + 1, #points do
            local q = points[n]
            local d = MathUtil.vector2Length(q.x - px, q.z - pz)
            if d >= remaining then
                tx, tz = px + (q.x - px) / d * remaining, pz + (q.z - pz) / d * remaining
                break
            end
            remaining = remaining - d
            px, pz = q.x, q.z
        end
        local dx, dz = tx - pose.x, tz - pose.z
        local dist = math.sqrt(dx * dx + dz * dz)
        local k = 0
        if dist > 0.1 then
            local alpha = wrap(headingOf(dx, dz) - pose.a)
            k = 2 * math.sin(alpha) / math.max(dist, 1)
            if math.abs(alpha) > PI / 2 then
                k = (alpha > 0 and 1 or -1) * kMax
            end
        end
        k = math.max(-kMax, math.min(kMax, k))
        pose = self:move(pose, ADCornerModule.SIM_STEP, k)
        if self.traceSink ~= nil then
            self.traceSink[#self.traceSink + 1] = pose
        end
        sinceCheck = sinceCheck + ADCornerModule.SIM_STEP
        sinceGround = sinceGround + ADCornerModule.SIM_STEP
        if sinceCheck >= ADCornerModule.CHECK_STEP then
            sinceCheck = 0
            local ground = sinceGround >= ADCornerModule.GROUND_STEP
            if ground then
                sinceGround = 0
            end
            local ok, reason = self:checkPose(pose, reference, ground)
            if not ok then
                return false, string.format("%s at %.0f,%.0f", reason, pose.x, pose.z)
            end
        end
    end
    -- the tractor must end up on the line: far off = steering could not follow
    local off = MathUtil.vector2Length(pose.x - last.x, pose.z - last.z)
    self.simEnd = pose
    if off > 3 then
        return false, string.format("cannot follow the line (%.1f m off)", off)
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Plus courts chemins arc, droite, arc à un rayon donné (pose : x, z, cap a ; direction sin a, cos a)
-- ------------------------------------------------------------------------------------------------------------
-- centre of the turn on side s (+1: the heading increases)
local function turnCentre(x, z, a, s, r)
    -- left of the direction (sin a, cos a) seen with increasing heading: (cos a, -sin a) * -s ... worked out:
    -- moving on a circle with heading increasing, the centre is at (x + r cos a * s, z - r sin a * s)
    return x + r * math.cos(a) * s, z - r * math.sin(a) * s
end

local function arcAngle(from, to, s)
    -- angle turned from heading 'from' to heading 'to' turning on side s, in [0, 2 pi)
    local d = (to - from) * s
    d = d % TWO_PI
    if d < 0 then
        d = d + TWO_PI
    end
    if d > TWO_PI - 1e-6 then
        d = 0
    end
    return d
end

-- returns {length, turn, s1, s2, a1, a2, c1, c2, t1, t2, straight, heading} or nil
function ADCornerModule.arcLineArc(p, q, r, s1, s2)
    local c1x, c1z = turnCentre(p.x, p.z, p.a, s1, r)
    local c2x, c2z = turnCentre(q.x, q.z, q.a, s2, r)
    local vx, vz = c2x - c1x, c2z - c1z
    local d = math.sqrt(vx * vx + vz * vz)
    local heading
    if s1 == s2 then
        if d < 1e-3 then
            return nil
        end
        heading = headingOf(vx, vz)
    else
        if d < 2 * r then
            return nil
        end
        -- inner tangent: the straight leaves circle 1 and touches circle 2 on the other side
        local phi = headingOf(vx, vz)
        heading = phi + s1 * math.asin(2 * r / d)
    end
    -- tangent points: on circle s, the point where the heading is h lies at centre - r * (cos h * s, -sin h * s)
    local t1x, t1z = c1x - r * math.cos(heading) * s1, c1z + r * math.sin(heading) * s1
    local t2x, t2z = c2x - r * math.cos(heading) * s2, c2z + r * math.sin(heading) * s2
    local straight = (t2x - t1x) * math.sin(heading) + (t2z - t1z) * math.cos(heading)
    if straight < -0.01 then
        return nil
    end
    local a1 = arcAngle(p.a, heading, s1)
    local a2 = arcAngle(heading, q.a, s2)
    return {length = r * (a1 + a2) + math.max(0, straight), turn = a1 + a2, s1 = s1, s2 = s2, a1 = a1, a2 = a2, r = r,
            c1 = {x = c1x, z = c1z}, c2 = {x = c2x, z = c2z}, t1 = {x = t1x, z = t1z}, t2 = {x = t2x, z = t2z},
            straight = math.max(0, straight), heading = heading}
end

-- ------------------------------------------------------------------------------------------------------------
-- Conduite, à chaque image (appelée par followWaypoints, rend true tant que ce module conduit) :
-- recul avant un virage ; la manœuvre de fin de route est dans CornerModuleEndManoeuvre.lua
-- ------------------------------------------------------------------------------------------------------------
function ADCornerModule:isControlling()
    return self.reversing or self.endRun ~= nil
end

function ADCornerModule:stopReversing()
    if self.reversing then
        self.reversing = false
        self.straightenFrom = nil
        self.straightenTarget = nil
        self.trailed = nil
        if self.vehicle.ad ~= nil and self.vehicle.ad.specialDrivingModule ~= nil then
            self.vehicle.ad.specialDrivingModule:reset()
        end
    end
end

function ADCornerModule:reset()
    self:stopReversing()
    self:stopEndManoeuvre()
end

-- (18/11) l'outil traîné : le premier véhicule attelé au tracteur, derrière lui, sur ses roues (comme le cherche
-- ADSpecialDrivingModule:getReverseNode) ; nil sans outil traîné
function ADCornerModule:trailedUnit()
    local v = self.vehicle
    if v.getAttachedImplements == nil or v.components == nil or v.components[1] == nil or worldToLocal == nil then
        return nil
    end
    local root = v.components[1].node
    for _, implement in ipairs(v:getAttachedImplements() or {}) do
        local unit = implement.object
        if unit ~= nil and unit ~= v and unit.spec_wheels ~= nil and unit.components ~= nil and unit.components[1] ~= nil then
            local ux, uy, uz = getWorldTranslation(unit.components[1].node)
            local _, _, lz = worldToLocal(root, ux, uy, uz)
            if lz < 0 then
                return unit
            end
        end
    end
    return nil
end

-- (18/11) angle (rad, signé) entre le tracteur et l'outil traîné, lu sur leurs nœuds dans le jeu
function ADCornerModule:trailerAngle(unit)
    local tx, _, tz = localDirectionToWorld(self.vehicle.components[1].node, 0, 0, 1)
    local ux, _, uz = localDirectionToWorld(unit.components[1].node, 0, 0, 1)
    local angle = wrap(headingOf(tx, tz) - headingOf(ux, uz))
    -- (18/11) nœud d'un outil tourné d'un demi-tour : un attelage ne plie jamais autant
    if math.abs(angle) > math.rad(120) then
        angle = wrap(angle + PI)
    end
    return angle
end

local function unitName(unit)
    if unit.getName ~= nil then
        return tostring(unit:getName())
    end
    return tostring(unit.name)
end

-- (18/11) début d'un redressement : le point visé est loin devant, sur la ligne de recul (STRAIGHTEN_LOOK_AHEAD m),
-- pris une fois. Le tracteur avance presque roues droites et revient dans l'axe de la ligne contrôlée (isReverseClear)
-- au lieu de s'en écarter ; le recul reprend dans l'axe, sans gros coup de volant pour rattraper le cap.
function ADCornerModule:startStraightening(r, back)
    local ahead = ADCornerModule.STRAIGHTEN_LOOK_AHEAD - back
    local tx, tz = r.gx + r.hx * ahead, r.gz + r.hz * ahead
    self.straightenFrom = back
    self.straightenTarget = {x = tx, y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, tx, 300, tz), z = tz}
    self.straightenTimer:timer(false)
end

-- (18/11) redressement de l'outil : tout droit en avant (sans contrôle d'obstacle devant : c'est la route qu'il vient
-- de faire, et le poteau à côté de l'outil l'arrêterait)
function ADCornerModule:driveStraightOn(dt)
    self.vehicle.ad.specialDrivingModule:driveToPoint(dt, self.straightenTarget, 3, false, 0.6, ADCornerModule.STRAIGHTEN_SPEED, true)
end

-- (18/11) fin du recul : le virage est pris de là
function ADCornerModule:endReversing(wp, dpm)
    wp.cornerReverseDone = true
    self:stopReversing()
    dpm:switchToNextWayPoint()
end

function ADCornerModule:handle(dt)
    local dpm = self.vehicle.ad.drivePathModule
    local wp = dpm:getCurrentWayPoint()
    if wp ~= nil and wp.endManoeuvre ~= nil and not wp.endManoeuvreDone then
        return self:driveEndManoeuvre(dt, wp)
    end
    self:stopEndManoeuvre()
    if wp == nil or wp.cornerReverse == nil or wp.cornerReverseDone then
        self:stopReversing()
        return false
    end
    local r = wp.cornerReverse
    local sdm = self.vehicle.ad.specialDrivingModule
    if not self.reversing then
        self.reversing = true
        self.backTimer:timer(false)
        self.rearBlockedTimer:timer(false)
        sdm:reset()
        local tx, tz = r.gx - r.hx * (r.distance + 100), r.gz - r.hz * (r.distance + 100)
        self.reverseTarget = {x = tx, y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, tx, 300, tz), z = tz}
        -- (18/11) outil traîné : son angle avec le tracteur est surveillé pendant tout le recul
        self.trailed = nil
        if self.geo ~= nil and self.geo.trailer > 0 then
            self.trailed = self:trailedUnit()
        end
        self.straightenFrom = nil
        self.straightenCount = 0
        self.needStraight = true
        self.maxTrailerAngle = 0
        if self.trailed ~= nil then
            self:log("manoeuvre: backing up %.0f m before the bend (implement %s at %.0f deg)", r.distance, unitName(self.trailed),
                math.deg(math.abs(self:trailerAngle(self.trailed))))
        else
            self:log("manoeuvre: backing up %.0f m before the bend", r.distance)
        end
    end
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    local back = (r.gx - x) * r.hx + (r.gz - z) * r.hz
    local angle = nil
    if self.trailed ~= nil then
        angle = math.abs(self:trailerAngle(self.trailed))
    end
    -- (18/11) redressement en cours : STRAIGHTEN_DISTANCE m tout droit en avant (jamais plus loin devant le point
    -- d'arrêt), puis le recul reprend
    if self.straightenFrom ~= nil then
        local moved = self.straightenFrom - back
        local stuck = self.straightenTimer:timer(true, ADCornerModule.STRAIGHTEN_TIMEOUT, dt)
        if moved < ADCornerModule.STRAIGHTEN_DISTANCE and back > -ADCornerModule.STRAIGHTEN_DISTANCE and not stuck then
            self:driveStraightOn(dt)
            return true
        end
        self.straightenFrom = nil
        self.straightenTimer:timer(false)
        self.rearBlockedTimer:timer(false)
        -- (18/11) le recul reprend seulement avec l'outil droit, et sans l'élan de la commande d'avant (terme
        -- dérivé de reverseToPoint)
        self.needStraight = true
        sdm.lastAngleToPoint = nil
        self:log("manoeuvre: straightening %d/%d, %.1f m forward%s, implement now at %.0f deg", self.straightenCount, ADCornerModule.STRAIGHTEN_MAX,
            moved, stuck and " (timeout)" or "", math.deg(angle or 0))
    end
    local timedOut = self.backTimer:timer(true, ADCornerModule.REVERSE_TIMEOUT, dt)
    local cdm = self.vehicle.ad.collisionDetectionModule
    local rearBlocked = cdm ~= nil and cdm.checkReverseCollision ~= nil and cdm:checkReverseCollision() == true
    local rearStop = self.rearBlockedTimer:timer(rearBlocked, ADCornerModule.REAR_BLOCKED_TIME, dt)
    if back >= r.distance - 0.5 or rearStop or timedOut then
        local implement = ""
        if self.trailed ~= nil then
            implement = string.format(", %d straightening(s), implement at most %.0f deg", self.straightenCount, math.deg(self.maxTrailerAngle))
        end
        self:log("manoeuvre: backed up %.1f m (rear blocked %s, timeout %s%s), taking the bend", back, tostring(rearStop), tostring(timedOut), implement)
        self:endReversing(wp, dpm)
        return false
    end
    -- (18/11) outil traîné : pas droit pour partir (REVERSE_START_ANGLE), ou il part en portefeuille pendant le recul
    -- (REVERSE_ANGLE_MAX) : arrêt du recul, redressement en avant, STRAIGHTEN_MAX fois au plus
    if angle ~= nil then
        self.maxTrailerAngle = math.max(self.maxTrailerAngle, angle)
        local limit = self.needStraight and ADCornerModule.REVERSE_START_ANGLE or ADCornerModule.REVERSE_ANGLE_MAX
        if angle > limit then
            local why = nil
            if self.straightenCount >= ADCornerModule.STRAIGHTEN_MAX then
                why = string.format("after %d straightening(s)", self.straightenCount)
            elseif back <= 0.5 - ADCornerModule.STRAIGHTEN_DISTANCE then
                why = string.format("%.0f m ahead of the stop point already, no room to straighten it", -back)
            end
            if why ~= nil then
                self:log("manoeuvre: implement at %.0f deg (limit %.0f) %s, backed up %.1f m, stopping here, taking the bend",
                    math.deg(angle), math.deg(limit), why, back)
                self:endReversing(wp, dpm)
                return false
            end
            self.straightenCount = self.straightenCount + 1
            self:startStraightening(r, back)
            self:log("manoeuvre: implement at %.0f deg (limit %.0f) after %.1f m back, straightening %d/%d: %.0f m straight forward",
                math.deg(angle), math.deg(limit), back, self.straightenCount, ADCornerModule.STRAIGHTEN_MAX, ADCornerModule.STRAIGHTEN_DISTANCE)
            self:driveStraightOn(dt)
            return true
        end
        self.needStraight = false
    end
    if rearBlocked then
        sdm:stopAndHoldVehicle(dt)
        return true
    end
    sdm:releaseVehicle()
    if self.vehicle.startMotor ~= nil and not self.vehicle:getIsMotorStarted() and self.vehicle:getCanMotorRun() then
        self.vehicle:startMotor()
    end
    sdm:reverseToTargetLocation(dt, self.reverseTarget, ADCornerModule.REVERSE_SPEED)
    return true
end
