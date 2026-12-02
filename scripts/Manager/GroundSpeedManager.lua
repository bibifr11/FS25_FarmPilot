-- ============================================================================================================
-- FarmPilot : GroundSpeedManager.lua
-- Limitation de vitesse au choix : aucune, selon le sol (et la taille des roues), ou selon le type de route.
--
-- (26/11) Réglage général « Limitation de vitesse », un seul choix à la fois :
-- - Aucune : ni le sol ni le type de route ne limitent la vitesse (virages, intersections… restent) ;
-- - Selon le sol : vitesse du véhicule x pourcentage du sol x facteur roues ;
-- - Routes secondaire et tertiaire : vitesses maxi des secondaires et des tertiaires, comme avant
--   (RoadSpeedManager.lua, DirtRoadManager.lua). C'est le choix par défaut.
-- Le menu n'affiche sous ce choix que les réglages du choix retenu (SettingsPageSpeedMode.lua).
--
-- Sol :
-- - lu sur les couches de texture du terrain, par leur nom (même classement que les ornières d'AutoSwitch) :
--   dur (béton, asphalte, pavés, pierre…), gravier, meuble (tout le reste : terre, herbe…) ;
-- - gardé par case de CELL m : chaque case n'est lue qu'une fois ; les points du réseau sont lus en tâche de fond
--   après le chargement (POINTS_PER_FRAME par image), le reste à la demande.
--
-- Roues :
-- - on prend la plus petite roue qui touche le sol dans tout l'attelage (une petite remorque saute dans un trou
--   qu'un gros tracteur avale) ; les roues en l'air (outil relevé) ne comptent pas ;
-- - une chenille encaisse comme une grande roue : un véhicule à chenilles compte pour WHEEL_BIG ;
-- - facteur = FACTOR_MIN pour une roue de WHEEL_SMALL m ou moins, 100 % pour WHEEL_BIG m ou plus, linéaire entre ;
-- - sur un sol dur, la taille des roues ne compte pas (seul le pourcentage du sol).
--
-- Appliqué au calcul d'itinéraire (temps de trajet de chaque segment) et à la conduite (dès LOOK_AHEAD m avant).
-- Au champ, la vitesse champ du HUD reste seule.
--
-- Traces (seulement si les traces privées sont allumées, FarmPilotTraces.lua) : fichier à part TRACE_FILE, dans
-- tous les modes, pour relire un essai : couches de la carte et leur classement, puis pour chaque véhicule qui
-- roule : sol, couche, type de route, roue retenue, facteur, limites.
--
-- Branché par : register.lua (chargé après RoadSpeedManager.lua), RoadSpeedManager.lua (calcul et conduite),
-- DirtRoadManager.lua (conduite), DrivePathModule.lua (conduite), AutoDrive.lua (update),
-- gui/globalSettingsPage.xml (réglages).
-- ============================================================================================================

ADGroundSpeeds = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADGroundSpeeds.MODE_NONE = 1
ADGroundSpeeds.MODE_GROUND = 2
ADGroundSpeeds.MODE_ROADS = 3

ADGroundSpeeds.CELL = 2                 -- m : taille d'une case de sol
ADGroundSpeeds.LOOK_AHEAD = 30          -- m : ralentir avant d'entrer sur un sol plus lent
ADGroundSpeeds.POINTS_PER_FRAME = 50    -- points du réseau lus par image après le chargement
ADGroundSpeeds.WHEEL_SMALL = 0.8        -- m : diamètre à FACTOR_MIN
ADGroundSpeeds.WHEEL_BIG = 2.0          -- m : diamètre à 100 %
ADGroundSpeeds.FACTOR_MIN = 0.5
ADGroundSpeeds.WHEEL_CACHE_MS = 2000    -- roue retenue recalculée au plus toutes les 2 s par véhicule
ADGroundSpeeds.MIN_SPEED = 5            -- km/h : jamais moins sur un sol

-- (26/11 soir) « dur » = seulement goudron, béton, pavés, dalles ; pierre et roche (grassDirtStones, rock,
-- forestRockRoots, rockyForestGround…) secouent : gravier. Le dur l'emporte (rockFloorTiles = dalles).
ADGroundSpeeds.HARD = { "CONCRETE", "ASPHALT", "PAV", "TILE", "PLATE", "COBBLE", "BRICK", "BETON", "TARMAC" }
ADGroundSpeeds.GRAVEL = { "GRAVEL", "PEBBLE", "BALLAST", "GRIT", "CHIPPING", "KIES", "GRAVIER", "STONE", "ROCK" }

ADGroundSpeeds.TRACE_FILE = "traces_sol.xml"
ADGroundSpeeds.TRACE_LINES = 4000
ADGroundSpeeds.TRACE_DELAY = 5000       -- ms entre deux écritures du fichier
ADGroundSpeeds.TRACE_EVERY = 5000       -- ms : une ligne par véhicule au plus toutes les 5 s, ou au changement de sol

local PERCENTS = { 30, 40, 50, 60, 70, 80, 90, 100 }
local PERCENT_TEXTS = { "30 %", "40 %", "50 %", "60 %", "70 %", "80 %", "90 %", "100 %" }

-- réglage général : un seul choix de limitation
AutoDrive.settings.speedLimitMode = {
    values = { ADGroundSpeeds.MODE_NONE, ADGroundSpeeds.MODE_GROUND, ADGroundSpeeds.MODE_ROADS },
    texts = { "gui_ad_speedLimitMode_none", "gui_ad_speedLimitMode_ground", "gui_ad_speedLimitMode_roads" },
    default = 3,
    current = 3,
    text = "gui_ad_speedLimitMode",
    tooltip = "gui_ad_speedLimitMode_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = false
}

local function percentSetting(name, defaultIndex)
    AutoDrive.settings[name] = {
        values = PERCENTS,
        texts = PERCENT_TEXTS,
        default = defaultIndex,
        current = defaultIndex,
        text = "gui_ad_" .. name,
        tooltip = "gui_ad_" .. name .. "_tooltip",
        translate = false,
        isVehicleSpecific = false,
        isUserSpecific = false
    }
end
percentSetting("groundSpeedHard", 8)    -- 100 %
percentSetting("groundSpeedGravel", 6)  -- 80 %
percentSetting("groundSpeedSoft", 4)    -- 60 %

ADGroundSpeeds.layers = nil             -- { { id, name, kind } }
ADGroundSpeeds.cells = {}               -- case -> { kind, layer }
ADGroundSpeeds.scanNext = nil           -- prochain id de point du réseau à lire
ADGroundSpeeds.wheelCache = setmetatable({}, { __mode = "k" }) -- véhicule -> { t, info }
ADGroundSpeeds.traceState = setmetatable({}, { __mode = "k" }) -- véhicule -> { t, kind, layer, road }
ADGroundSpeeds.traceLines = {}
ADGroundSpeeds.traceDirty = false
ADGroundSpeeds.traceWritten = nil

local KIND_TEXT = { hard = "dur", gravel = "gravier", soft = "meuble" }

-- ------------------------------------------------------------------------------------------------------------
-- Réglages lus
-- ------------------------------------------------------------------------------------------------------------
function ADGroundSpeeds.getMode()
    return AutoDrive.getSetting("speedLimitMode") or ADGroundSpeeds.MODE_ROADS
end

function ADGroundSpeeds.isRoadsMode()
    return ADGroundSpeeds.getMode() == ADGroundSpeeds.MODE_ROADS
end

function ADGroundSpeeds.getPercent(kind)
    local name = kind == "hard" and "groundSpeedHard" or (kind == "gravel" and "groundSpeedGravel" or "groundSpeedSoft")
    return (AutoDrive.getSetting(name) or 100) / 100
end

-- ------------------------------------------------------------------------------------------------------------
-- Traces (fichier à part)
-- ------------------------------------------------------------------------------------------------------------
local function tracesOn()
    return ADTraces ~= nil and ADTraces.isOn ~= nil and ADTraces.isOn()
end

local function writeTraces()
    local dir = AutoDrive.getModSettingsFolder ~= nil and AutoDrive.getModSettingsFolder() or nil
    if dir == nil or createXMLFile == nil then
        return
    end
    createFolder(dir)
    local xml = createXMLFile("FarmPilotGroundTraces", dir .. ADGroundSpeeds.TRACE_FILE, "traces")
    if xml == nil or xml == 0 then
        return
    end
    for i, line in ipairs(ADGroundSpeeds.traceLines) do
        local key = string.format("traces.line(%d)", i - 1)
        setXMLString(xml, key .. "#t", line.t)
        setXMLInt(xml, key .. "#ms", line.ms)
        setXMLString(xml, key .. "#text", line.text)
    end
    saveXMLFile(xml)
    delete(xml)
end

function ADGroundSpeeds.trace(fmt, ...)
    if not tracesOn() then
        return
    end
    local ok, text = FarmPilotCall(string.format, fmt, ...)
    if not ok then
        return
    end
    if ADTestLogs ~= nil and ADTestLogs.addTo ~= nil then
        ADTestLogs.addTo("vitesse_sol", text) -- version de test : logs_test/vitesse_sol.xml remplace TRACE_FILE
        return
    end
    local lines = ADGroundSpeeds.traceLines
    lines[#lines + 1] = { t = getDate ~= nil and getDate("%d/%m %H:%M:%S") or "", ms = math.floor(g_time or 0), text = text }
    while #lines > ADGroundSpeeds.TRACE_LINES do
        table.remove(lines, 1)
    end
    ADGroundSpeeds.traceDirty = true
end

local function flushTraces()
    if not ADGroundSpeeds.traceDirty then
        return
    end
    local now = g_time or 0
    local last = ADGroundSpeeds.traceWritten
    if last ~= nil and now >= last and now - last < ADGroundSpeeds.TRACE_DELAY then
        return
    end
    ADGroundSpeeds.traceWritten = now
    ADGroundSpeeds.traceDirty = false
    FarmPilotCall(writeTraces)
end

-- ------------------------------------------------------------------------------------------------------------
-- Sol
-- ------------------------------------------------------------------------------------------------------------
local function hasToken(name, list)
    for _, t in ipairs(list) do
        if string.find(name, t, 1, true) ~= nil then return true end
    end
    return false
end

local function terrainNode()
    return g_terrainNode or (g_currentMission ~= nil and g_currentMission.terrainRootNode) or nil
end

function ADGroundSpeeds.loadLayers()
    local tn = terrainNode()
    if tn == nil or tn == 0 or getTerrainNumOfLayers == nil or getTerrainLayerName == nil or getTerrainLayerAtWorldPos == nil then
        return false
    end
    ADGroundSpeeds.layers = {}
    for id = 0, getTerrainNumOfLayers(tn) - 1 do
        local raw = tostring(getTerrainLayerName(tn, id) or "")
        local name = string.upper(raw)
        local kind = "soft"
        if hasToken(name, ADGroundSpeeds.GRAVEL) then kind = "gravel" end
        if hasToken(name, ADGroundSpeeds.HARD) then kind = "hard" end
        ADGroundSpeeds.layers[#ADGroundSpeeds.layers + 1] = { id = id, name = raw, kind = kind }
        ADGroundSpeeds.trace("[FP-Sol] couche %d « %s » -> %s", id, raw, KIND_TEXT[kind])
    end
    ADGroundSpeeds.trace("[FP-Sol] %d couches de sol sur la carte", #ADGroundSpeeds.layers)
    return true
end

-- lecture du terrain : sol et couche la plus forte de cet endroit
local function readGround(x, z)
    local tn = terrainNode()
    local w = { hard = 0, gravel = 0, soft = 0 }
    local best, bestV = nil, 0
    for _, l in ipairs(ADGroundSpeeds.layers) do
        local v = getTerrainLayerAtWorldPos(tn, l.id, x, 0, z) or 0
        if v > w[l.kind] then w[l.kind] = v end
        if v > bestV then best, bestV = l, v end
    end
    local kind = "soft"
    if w.hard >= 0.2 or (w.hard > 0 and w.hard >= math.max(w.gravel, w.soft)) then
        kind = "hard"
    elseif w.gravel >= 0.2 or (w.gravel > 0 and w.gravel >= w.soft) then
        kind = "gravel"
    end
    return { kind = kind, layer = best ~= nil and best.name or "?", weight = bestV }
end

-- sol à cette position (gardé par case) ; nil tant que la carte n'est pas chargée
function ADGroundSpeeds.groundAt(x, z)
    if x == nil or z == nil then
        return nil
    end
    if ADGroundSpeeds.layers == nil and not ADGroundSpeeds.loadLayers() then
        return nil
    end
    local cell = ADGroundSpeeds.CELL
    local key = math.floor(x / cell) * 100000 + math.floor(z / cell)
    local g = ADGroundSpeeds.cells[key]
    if g == nil then
        g = readGround(x, z)
        ADGroundSpeeds.cells[key] = g
    end
    return g
end

function ADGroundSpeeds.kindAt(x, z)
    local g = ADGroundSpeeds.groundAt(x, z)
    return g ~= nil and g.kind or "hard"
end

-- (02/12, Le Mechet : route goudronnée lue « gravelPebblesMossPatchyRoad », 18 km/h) : le goudron est un objet
-- posé sur le terrain, la couche dessous est une couche « …Road… » (sous-couche de route, jamais vue sur les
-- chemins dans les traces). Dur seulement si le point du réseau est une route (principale ou secondaire, ni
-- tertiaire ni accès) ET que la couche lue dessous est une couche de route ; sinon la texture décide comme avant
-- (réseau sans drapeaux : chemins, cours et champs gardent leur sol)
function ADGroundSpeeds.isMainRoadPoint(p)
    if p == nil or p.id == nil or p.x == nil then return false end
    if ADAccessRoads ~= nil and ADAccessRoads.isAccess ~= nil and ADAccessRoads.isAccess(p) then return false end
    if ADDirtRoads ~= nil and ADDirtRoads.isDirt(p) then return false end
    local g = ADGroundSpeeds.groundAt(p.x, p.z)
    return g ~= nil and g.layer ~= nil and string.find(string.upper(g.layer), "ROAD", 1, true) ~= nil
end

function ADGroundSpeeds.kindAtPoint(p)
    if ADGroundSpeeds.isMainRoadPoint(p) then return "hard" end
    return ADGroundSpeeds.kindAt(p.x, p.z)
end

-- ------------------------------------------------------------------------------------------------------------
-- Roues
-- ------------------------------------------------------------------------------------------------------------
local function vehicleName(v)
    if v ~= nil and v.getFullName ~= nil then
        local ok, n = FarmPilotCall(v.getFullName, v)
        if ok and n ~= nil then return tostring(n) end
    end
    return "?"
end

local function hasCrawlers(v)
    local spec = v.spec_crawlers
    return spec ~= nil and spec.crawlers ~= nil and #spec.crawlers > 0
end

-- plus petite roue au sol de tout l'attelage : { diameter, name, crawler, detail }
local function measureWheels(vehicle)
    local root = vehicle.rootVehicle or vehicle
    local list = { root }
    if root.getChildVehicles ~= nil then
        local ok, children = FarmPilotCall(root.getChildVehicles, root)
        if ok and type(children) == "table" and #children > 0 then list = children end
    end
    local info = { diameter = nil, name = "?", crawler = false, detail = {} }
    for _, v in ipairs(list) do
        local d, contact = nil, false
        local crawler = hasCrawlers(v)
        if crawler then
            d, contact = ADGroundSpeeds.WHEEL_BIG, true
        else
            local wheels = v.spec_wheels ~= nil and v.spec_wheels.wheels or nil
            for _, wheel in ipairs(wheels or {}) do
                local p = wheel.physics
                if p ~= nil and p.radius ~= nil and p.hasGroundContact then
                    contact = true
                    local wd = p.radius * 2
                    if d == nil or wd < d then d = wd end
                end
            end
        end
        if contact and d ~= nil then
            info.detail[#info.detail + 1] = string.format("%s %s %.2f m", vehicleName(v), crawler and "chenilles" or "roues", d)
            if info.diameter == nil or d < info.diameter then
                info.diameter, info.name, info.crawler = d, vehicleName(v), crawler
            end
        end
    end
    return info
end

function ADGroundSpeeds.wheelInfo(vehicle)
    if vehicle == nil then
        return nil
    end
    local now = g_time or 0
    local c = ADGroundSpeeds.wheelCache[vehicle]
    if c ~= nil and now >= c.t and now - c.t < ADGroundSpeeds.WHEEL_CACHE_MS then
        return c.info
    end
    local ok, info = FarmPilotCall(measureWheels, vehicle)
    if not ok or info == nil then
        info = c ~= nil and c.info or nil
    elseif info.diameter == nil and c ~= nil and c.info ~= nil and c.info.diameter ~= nil then
        info = c.info -- aucune roue au sol (en l'air, pas encore chargé) : on garde la dernière mesure
    end
    ADGroundSpeeds.wheelCache[vehicle] = { t = now, info = info }
    return info
end

-- facteur roues (0.5 à 1) pour ce diamètre ; 1 si inconnu
function ADGroundSpeeds.wheelFactor(diameter)
    if diameter == nil then
        return 1
    end
    local small, big, fmin = ADGroundSpeeds.WHEEL_SMALL, ADGroundSpeeds.WHEEL_BIG, ADGroundSpeeds.FACTOR_MIN
    local t = math.max(0, math.min(1, (diameter - small) / (big - small)))
    return fmin + (1 - fmin) * t
end

-- vitesse maxi sur ce sol (km/h)
function ADGroundSpeeds.speedOnGround(kind, baseSpeed, factor)
    local speed = baseSpeed * ADGroundSpeeds.getPercent(kind)
    if kind ~= "hard" then
        speed = speed * factor
    end
    return math.max(speed, ADGroundSpeeds.MIN_SPEED)
end

-- ------------------------------------------------------------------------------------------------------------
-- Calcul de route (RoadSpeedManager.lua) : vitesse maxi d'un segment a -> b selon le choix
-- ------------------------------------------------------------------------------------------------------------
function ADGroundSpeeds.typeSpeedFunc(vehicle, routeSpeed)
    local mode = ADGroundSpeeds.getMode()
    if mode == ADGroundSpeeds.MODE_NONE then
        return function() return math.huge end
    end
    if mode ~= ADGroundSpeeds.MODE_GROUND then
        return ADRoadSpeeds.typeSpeed
    end
    local info = ADGroundSpeeds.wheelInfo(vehicle)
    local factor = ADGroundSpeeds.wheelFactor(info ~= nil and info.diameter or nil)
    local speeds = {
        hard = ADGroundSpeeds.speedOnGround("hard", routeSpeed, factor),
        gravel = ADGroundSpeeds.speedOnGround("gravel", routeSpeed, factor),
        soft = ADGroundSpeeds.speedOnGround("soft", routeSpeed, factor)
    }
    local kindAtPoint = ADGroundSpeeds.kindAtPoint
    return function(a, b)
        return math.min(speeds[kindAtPoint(a)], speeds[kindAtPoint(b)])
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Conduite (DrivePathModule.lua) : vitesse maxi selon le sol sous le véhicule et devant (LOOK_AHEAD m)
-- ------------------------------------------------------------------------------------------------------------
local function roadTypeText(p)
    if p == nil then return "hors réseau" end
    if ADAccessRoads ~= nil and ADAccessRoads.isAccess ~= nil and ADAccessRoads.isAccess(p) then return "accès" end
    if ADDirtRoads ~= nil and ADDirtRoads.isDirt(p) then return "tertiaire" end
    if ADRoadSpeeds ~= nil and ADRoadSpeeds.isSecondary(p) then return "secondaire" end
    if p.id == nil then return "hors réseau" end
    return "principale"
end

local MODE_TEXT = { "aucune", "sol", "routes" }

function ADGroundSpeeds.getSpeedLimit(drivePathModule, x, y, z)
    local mode = ADGroundSpeeds.getMode()
    local traces = tracesOn()
    if mode ~= ADGroundSpeeds.MODE_GROUND and not traces then
        return math.huge
    end
    local vehicle = drivePathModule ~= nil and drivePathModule.vehicle or nil
    local wayPoints = drivePathModule ~= nil and drivePathModule.wayPoints or nil
    if vehicle == nil or wayPoints == nil or x == nil then
        return math.huge
    end
    if AutoDrive.checkIsOnField(x, y, z) then
        return math.huge -- au champ : vitesse champ du HUD
    end
    local here = ADGroundSpeeds.groundAt(x, z)
    if here == nil then
        return math.huge
    end
    local base = ADDirtRoads ~= nil and ADDirtRoads.routeSpeed(vehicle) or 40
    local info = ADGroundSpeeds.wheelInfo(vehicle)
    local factor = ADGroundSpeeds.wheelFactor(info ~= nil and info.diameter or nil)

    -- sol sous le véhicule, puis devant
    local index = drivePathModule:getCurrentWayPointIndex()
    local hereKind = here.kind
    if ADGroundSpeeds.isMainRoadPoint(wayPoints[index - 1]) and ADGroundSpeeds.isMainRoadPoint(wayPoints[index]) then
        hereKind = "hard"
    end
    local limit = ADGroundSpeeds.speedOnGround(hereKind, base, factor)
    local last = { x = x, z = z }
    local distance = 0
    local k = index
    while wayPoints[k] ~= nil and distance <= ADGroundSpeeds.LOOK_AHEAD do
        local wp = wayPoints[k]
        if wp.x ~= nil then
            distance = distance + MathUtil.vector2Length(wp.x - last.x, wp.z - last.z)
            if distance <= ADGroundSpeeds.LOOK_AHEAD then
                limit = math.min(limit, ADGroundSpeeds.speedOnGround(ADGroundSpeeds.kindAtPoint(wp), base, factor))
            end
            last = wp
        end
        k = k + 1
    end

    if traces then
        local now = g_time or 0
        local st = ADGroundSpeeds.traceState[vehicle]
        local road = roadTypeText(wayPoints[index - 1])
        if st == nil or st.kind ~= here.kind or st.road ~= road or now < st.t or now - st.t >= ADGroundSpeeds.TRACE_EVERY then
            local speed = vehicle.getLastSpeed ~= nil and vehicle:getLastSpeed() or 0
            local roadLimit = math.huge
            if ADRoadSpeeds ~= nil then roadLimit = math.min(roadLimit, ADRoadSpeeds.getSpeedLimit(drivePathModule, true)) end
            if ADDirtRoads ~= nil then roadLimit = math.min(roadLimit, ADDirtRoads.getSpeedLimit(drivePathModule, true)) end
            ADGroundSpeeds.trace("[FP-Sol] %s (%.0f %.0f) | sol %s, couche « %s » %.2f | route %s | roue mini %s | facteur %.2f | mode %s | base %.0f, limite sol %.0f, limite routes %s | roule %.0f km/h | attelage : %s",
                vehicleName(vehicle), x, z, KIND_TEXT[hereKind] .. (hereKind ~= here.kind and " (couche de route sous le goudron)" or ""), here.layer, here.weight or 0, road,
                info ~= nil and info.diameter ~= nil and string.format("%.2f m (%s, %s)", info.diameter, info.name, info.crawler and "chenilles" or "roue") or "inconnue",
                factor, MODE_TEXT[mode] or "?", base, limit, roadLimit == math.huge and "aucune" or string.format("%.0f", roadLimit),
                speed, info ~= nil and table.concat(info.detail, " ; ") or "?")
            ADGroundSpeeds.traceState[vehicle] = { t = now, kind = here.kind, layer = here.layer, road = road }
        end
    end

    if mode ~= ADGroundSpeeds.MODE_GROUND then
        return math.huge
    end
    return limit
end

-- ------------------------------------------------------------------------------------------------------------
-- Hook AutoDrive:update : points du réseau lus en tâche de fond, traces écrites
-- ------------------------------------------------------------------------------------------------------------
function ADGroundSpeeds.update(dt)
    if ADGroundSpeeds.layers == nil and not ADGroundSpeeds.loadLayers() then
        return
    end
    local network = ADGraphManager ~= nil and ADGraphManager:getWayPoints() or nil
    if network ~= nil and ADGroundSpeeds.scanNext ~= false then
        local id = ADGroundSpeeds.scanNext or 1
        local count = #network
        local stop = math.min(count, id + ADGroundSpeeds.POINTS_PER_FRAME - 1)
        while id <= stop do
            local p = network[id]
            if p ~= nil and p.x ~= nil then ADGroundSpeeds.groundAt(p.x, p.z) end
            id = id + 1
        end
        if id > count then
            ADGroundSpeeds.scanNext = false
            if tracesOn() then
                local n = { hard = 0, gravel = 0, soft = 0 }
                for _, p in pairs(network) do
                    if p.x ~= nil then
                        local k = ADGroundSpeeds.kindAt(p.x, p.z)
                        n[k] = n[k] + 1
                    end
                end
                ADGroundSpeeds.trace("[FP-Sol] réseau lu : %d points, dur %d, gravier %d, meuble %d", count, n.hard, n.gravel, n.soft)
            end
        else
            ADGroundSpeeds.scanNext = id
        end
    end
    flushTraces()
end
