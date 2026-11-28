-- ============================================================================================================
-- FarmPilot : MassZoneManager.lua
-- Mode Autonome : la zone des masses (17/11).
--
-- Règle :
-- - Une destination faite dans l'éditeur devient une zone des masses par le bouton « Zone des masses » de la
--   fenêtre de modification de la destination (EnterTargetNameGUI.lua). Le même bouton la retire.
-- - La zone est un carré blanc dessiné au sol (HUD ouvert ou éditeur), juste après le point, dans l'axe de la route qui
--   y arrive : PLACES places côte à côte, les masses toutes posées le point d'attelage vers la destination. Le
--   tracteur vient et repart par la route de la destination, et arrive sur chaque place le nez en avant.
-- - Les masses posées dans le carré (même à la main, même mal alignées) sont celles que « Masse auto » peut prendre ;
--   une masse posée par FarmPilot va dans une place libre.
-- - Une destination prise en marche arrière, ou sans route, ne peut pas être une zone des masses (message).
-- - Les zones sont gardées dans la sauvegarde (FarmPilot_Masses.xml), par nom de destination (renommée : suivie).
--
-- Branché par : AutoDrive.lua (draw : dessin ; saveToXml : sauvegarde), EnterTargetNameGUI.lua (bouton),
-- Modes/AutonomousMassAuto.lua (masses de la zone, place libre).
-- ============================================================================================================

ADMassZone = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADMassZone.FILE_NAME = "FarmPilot_Masses.xml"
ADMassZone.PLACES = 5                -- places côte à côte
ADMassZone.PLACE_WIDTH = 1.9         -- m par place (masse jusqu'à 1,2 m de large + marge) ; (28/11) 1,8 → 1,9 : 10 cm de plus entre les masses
ADMassZone.ROW_DISTANCE = 0          -- m entre la destination et la ligne des points d'attelage : (18/11) au niveau du point (20 m avant : carré trop loin, derrière un talus à Ma$se)
ADMassZone.ROW_DEPTH = 1.5           -- m de profondeur de la rangée (longueur d'une masse + marge) ; (25/11) zone de 1,8 m de profondeur en tout
ADMassZone.FRONT_MARGIN = 0.3        -- m dessinés devant les points d'attelage
ADMassZone.ENTRY = 6                 -- m devant la place (en plus du tracteur et de la masse) où le chemin arrive ; (28/11) 3 → 6 si la place devant est libre (tracteur centré), sinon ENTRY_MIN
ADMassZone.ENTRY_MIN = 3             -- m : tout droit le plus court (pas la place pour ENTRY)
ADMassZone.EXIT_MARGIN = 4           -- m de recul en plus du tracteur et de la masse après la dépose
ADMassZone.INSIDE_MARGIN = 3         -- m autour du carré : une masse posée là compte dans la zone ; (28/11) 1,5 → 3 : une masse poussée hors du carré se reprend là où elle est
ADMassZone.CLEAR_FROM = 0.5          -- m (28/11) devant l'attelage avant : début du couloir du tracteur qui doit être libre
ADMassZone.CLEAR_GAP = 0.3           -- m (28/11) entre le couloir du tracteur et une autre masse (ou un véhicule posé)
ADMassZone.CLEAR_STEP = 0.4          -- m entre deux points vérifiés du couloir
ADMassZone.SLOT_FREE = 0.9           -- m : un objet à moins de ça du milieu d'une place la prend
ADMassZone.COLOR = { 1, 1, 1 }

ADMassZone.zones = {}                -- [nom de la destination] = { places }
ADMassZone.loaded = false

local function log(fmt, ...)
    if ADAutonomousManager ~= nil and ADAutonomousManager.log ~= nil then
        ADAutonomousManager.log("[Masses] " .. fmt, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Zones
-- ------------------------------------------------------------------------------------------------------------
function ADMassZone.isZone(name)
    ADMassZone:loadFromXml()
    return name ~= nil and ADMassZone.zones[name] ~= nil
end

-- { name, marker, wp, hx, hz (axe d'arrivée), px, pz (côté), places = { { x, y, z, dirX, dirZ, index } }, corners }
-- ou nil, raison (« marker », « axis », « reverse »)
function ADMassZone.geometry(name)
    local marker = name ~= nil and ADGraphManager:getMapMarkerByName(name) or nil
    local wp = marker ~= nil and ADGraphManager:getWayPointById(marker.id) or nil
    if wp == nil or wp.x == nil then
        return nil, "marker"
    end
    local hx, hz, reverse = AutonomousMode.placeAxis(wp)
    if hx == nil then
        return nil, "axis"
    end
    if reverse then
        return nil, "reverse"
    end
    local cfg = ADMassZone.zones[name] or {}
    local n = cfg.places or ADMassZone.PLACES
    local w = ADMassZone.PLACE_WIDTH
    local px, pz = -hz, hx
    local g = { name = name, marker = marker, wp = wp, hx = hx, hz = hz, px = px, pz = pz, places = {} }
    local rx, rz = wp.x + hx * ADMassZone.ROW_DISTANCE, wp.z + hz * ADMassZone.ROW_DISTANCE
    -- places du milieu vers les côtés : la plus proche de l'axe d'abord
    local order = {}
    for i = 1, n do
        order[#order + 1] = { i = i, off = (i - (n + 1) / 2) * w }
    end
    table.sort(order, function(a, b)
        if math.abs(math.abs(a.off) - math.abs(b.off)) > 0.01 then
            return math.abs(a.off) < math.abs(b.off)
        end
        return a.off > b.off
    end)
    for _, o in ipairs(order) do
        g.places[#g.places + 1] = { x = rx + px * o.off, y = wp.y, z = rz + pz * o.off, dirX = -hx, dirZ = -hz, index = o.i, offset = o.off }
    end
    local half = n * w / 2
    local near = ADMassZone.ROW_DISTANCE - ADMassZone.FRONT_MARGIN
    local far = ADMassZone.ROW_DISTANCE + ADMassZone.ROW_DEPTH
    local function pt(along, side)
        return { x = wp.x + hx * along + px * side, z = wp.z + hz * along + pz * side }
    end
    g.corners = { pt(near, -half), pt(near, half), pt(far, half), pt(far, -half) }
    g.near, g.far, g.half = near, far, half
    return g
end

-- zones valides : liste de géométries
function ADMassZone.list()
    ADMassZone:loadFromXml()
    local out = {}
    for name, _ in pairs(ADMassZone.zones) do
        local g = ADMassZone.geometry(name)
        if g ~= nil then
            out[#out + 1] = g
        end
    end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end

-- le point (x, z) est-il dans le carré (avec la marge) ?
function ADMassZone.contains(g, x, z)
    local dx, dz = x - g.wp.x, z - g.wp.z
    local along = dx * g.hx + dz * g.hz
    local side = dx * g.px + dz * g.pz
    local m = ADMassZone.INSIDE_MARGIN
    return along >= g.near - m and along <= g.far + m and math.abs(side) <= g.half + m
end

-- bouton de la fenêtre de la destination : ajoute ou retire la zone ; renvoie true (ajoutée), false (retirée) ou
-- nil, raison (pas possible)
function ADMassZone.toggle(name)
    ADMassZone:loadFromXml()
    if name == nil then
        return nil, "marker"
    end
    ADMassZone.drawCache = nil
    if ADMassZone.zones[name] ~= nil then
        ADMassZone.zones[name] = nil
        log("zone des masses retirée : « %s »", tostring(name))
        return false
    end
    ADMassZone.zones[name] = { places = ADMassZone.PLACES }
    local g, why = ADMassZone.geometry(name)
    if g == nil then
        ADMassZone.zones[name] = nil
        log("« %s » ne peut pas être une zone des masses (%s)", tostring(name), tostring(why))
        return nil, why
    end
    log("zone des masses : « %s », %d places de %.1f m, à %.0f m du point", tostring(name), #g.places, ADMassZone.PLACE_WIDTH, ADMassZone.ROW_DISTANCE)
    return true
end

-- destination supprimée : la zone aussi
function ADMassZone.remove(name)
    ADMassZone:loadFromXml()
    if name ~= nil and ADMassZone.zones[name] ~= nil then
        ADMassZone.zones[name] = nil
        ADMassZone.drawCache = nil
        log("destination supprimée : zone des masses « %s » retirée", tostring(name))
    end
end

-- destination renommée : la zone suit
function ADMassZone.rename(oldName, newName)
    ADMassZone:loadFromXml()
    if oldName == nil or newName == nil or oldName == newName or ADMassZone.zones[oldName] == nil then
        return
    end
    ADMassZone.zones[newName] = ADMassZone.zones[oldName]
    ADMassZone.zones[oldName] = nil
    ADMassZone.drawCache = nil
    log("zone des masses renommée : « %s » -> « %s »", tostring(oldName), tostring(newName))
end

-- ------------------------------------------------------------------------------------------------------------
-- Masses et places
-- ------------------------------------------------------------------------------------------------------------
local function posOf(o)
    if o == nil or o.components == nil or o.components[1] == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(o.components[1].node)
    return x, z
end

-- zone qui contient cet objet (géométrie) ou nil
function ADMassZone.zoneOf(o, zones)
    local x, z = posOf(o)
    if x == nil then
        return nil
    end
    for _, g in ipairs(zones or ADMassZone.list()) do
        if ADMassZone.contains(g, x, z) then
            return g
        end
    end
    return nil
end

-- (28/11, 1.3.7.5) obstacles pour le couloir : comme ADNoseIn.obstacles, mais une masse compte pour sa vraie taille
-- (MASS_HALF_W x MASS_HALF_L au plus) : la taille déclarée de certaines masses (3 m) la faisait déborder sur les places
-- voisines, toutes les masses autour étaient « coincées » et le tracteur reprenait sans fin celle qu'il venait de poser
ADMassZone.MASS_HALF_W = 0.7
ADMassZone.MASS_HALF_L = 0.8
function ADMassZone.obstacles(vehicle, ignore, x, z, range, all)
    local list = {}
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    if system == nil or system.vehicles == nil then
        return list
    end
    local own = { [vehicle] = true }
    if AutoDrive.getAllImplements ~= nil then
        for _, o in pairs(AutoDrive.getAllImplements(vehicle, true) or {}) do
            own[o] = true
        end
    end
    for _, o in pairs(ignore or {}) do
        own[o] = true
    end
    for _, v in pairs(system.vehicles) do
        local node = v.components ~= nil and v.components[1] ~= nil and v.components[1].node or nil
        if not own[v] and not v.isDeleted and node ~= nil then
            local vx, _, vz = getWorldTranslation(node)
            if MathUtil.vector2Length(vx - x, vz - z) <= range then
                local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
                local len = MathUtil.vector2Length(dx, dz)
                if len > 0.001 then
                    dx, dz = dx / len, dz / len
                    local size = v.size or {}
                    local hl, hw, offset = (size.length or 3) / 2, (size.width or 3) / 2, size.lengthOffset or 0
                    local mass = ADAutonomousManager ~= nil and ADAutonomousManager.isMass ~= nil and ADAutonomousManager.isMass(v)
                    if mass then
                        hl, hw, offset = math.min(hl, ADMassZone.MASS_HALF_L), math.min(hw, ADMassZone.MASS_HALF_W), 0
                    end
                    -- (28/11, 1.3.7.6) masse bien rangée dans sa place (recalée) : ne gêne pas la place voisine (toutes les
                    -- masses de la zone étaient « coincées »)
                    if all or not (mass and ADMassZone.wellPlaced(v)) then
                        list[#list + 1] = { x = vx + dx * offset, z = vz + dz * offset, dx = dx, dz = dz, hl = hl, hw = hw }
                    end
                end
            end
        end
    end
    return list
end

-- (28/11) couloir du tracteur libre ? Le tracteur au point d'attelage (x, z), le corps vers (outX, outZ) : de CLEAR_FROM
-- m jusqu'au tracteur entier + ENTRY m (la fin du chemin, tout droit), sur toute sa largeur, rien à moins de CLEAR_GAP m
-- (masses voisines de travers ou poussées : il les poussait encore, une masse coincée derrière les autres ne se
-- reprenait plus). ignore : véhicules à ne pas compter (la masse visée, celle portée). Tracteurs en marche pas comptés
-- (ils s'en vont). true, ou false, nom de ce qui gêne
function ADMassZone.approachClear(vehicle, x, z, outX, outZ, ignore, entry)
    if ADNoseIn == nil or ADNoseIn.obstacles == nil or ADNoseIn.pointsClear == nil then
        return true
    end
    local len = (vehicle.size ~= nil and vehicle.size.length) or 6
    local w = (vehicle.size ~= nil and vehicle.size.width) or 3
    local far = len + (entry or ADMassZone.ENTRY_MIN)
    local skip = {}
    for _, o in ipairs(ignore or {}) do
        skip[#skip + 1] = o
    end
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    for _, v in pairs(system ~= nil and system.vehicles or {}) do
        if v ~= vehicle and v.ad ~= nil and v.ad.stateModule ~= nil and v.ad.stateModule:isActive() then
            skip[#skip + 1] = v
            if AutoDrive.getAllImplements ~= nil then
                for _, o in pairs(AutoDrive.getAllImplements(v, true) or {}) do
                    skip[#skip + 1] = o
                end
            end
        end
    end
    local list = ADMassZone.obstacles(vehicle, skip, x + outX * far / 2, z + outZ * far / 2, far + 6)
    if #list == 0 then
        return true
    end
    local sideX, sideZ = -outZ, outX
    local points = {}
    local step = ADMassZone.CLEAR_STEP
    local nw = math.max(1, math.ceil(w / step))
    local along = ADMassZone.CLEAR_FROM
    while along <= far + 0.01 do
        for i = 0, nw do
            local s = -w / 2 + w * i / nw
            points[#points + 1] = { x = x + outX * along + sideX * s, z = z + outZ * along + sideZ * s }
        end
        along = along + step
    end
    if ADNoseIn.pointsClear(points, list, ADMassZone.CLEAR_GAP) then
        return true
    end
    return false
end

-- place libre de la zone (la plus proche de l'axe d'abord) : rien à moins de SLOT_FREE m du milieu de la place ;
-- exclude : véhicules à ne pas compter (le tracteur et ce qu'il porte) ; taken : places déjà visées { {x, z} }
function ADMassZone.freePlace(g, exclude, taken)
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    local skip = {}
    for _, v in ipairs(exclude or {}) do
        skip[v] = true
    end
    local half = ADMassZone.ROW_DEPTH / 2
    for _, p in ipairs(g.places) do
        -- milieu de la place : derrière le point d'attelage, dans la profondeur de la rangée
        local cx, cz = p.x - p.dirX * half, p.z - p.dirZ * half
        local free = true
        for _, t in ipairs(taken or {}) do
            if MathUtil.vector2Length(t.x - p.x, t.z - p.z) < ADMassZone.PLACE_WIDTH / 2 then
                free = false
            end
        end
        if free and system ~= nil and system.vehicles ~= nil then
            for _, v in pairs(system.vehicles) do
                if not skip[v] and v.components ~= nil and v.components[1] ~= nil and not v.isDeleted then
                    local vx, vz = posOf(v)
                    if vx ~= nil then
                        local dx, dz = vx - cx, vz - cz
                        local along = math.abs(dx * p.dirX + dz * p.dirZ)
                        local side = math.abs(dx * p.dirZ - dz * p.dirX)
                        if along <= half + ADMassZone.SLOT_FREE and side <= ADMassZone.PLACE_WIDTH / 2 then
                            free = false
                            break
                        end
                    end
                end
            end
        end
        -- (28/11) tracteur large (roues jumelées) : pas une place où il toucherait les masses voisines
        if free and exclude ~= nil and exclude[1] ~= nil and not ADMassZone.approachClear(exclude[1], p.x, p.z, p.dirX, p.dirZ, exclude) then
            free = false
        end
        if free then
            return p
        end
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- (28/11) Recalage : une masse posée ou poussée de travers dans la zone se remet d'elle-même au milieu de sa place,
-- dans l'axe, attelage vers la route (comme la coupe sur sa remorque) : prête pour la prochaine prise. Seulement quand
-- elle ne bouge plus, qu'aucun véhicule n'est autour (SETTLE_CLEAR m) et qu'aucun tracteur ne va la chercher
-- ------------------------------------------------------------------------------------------------------------
ADMassZone.SETTLE_PERIOD = 2000      -- ms entre deux vérifications
ADMassZone.SETTLE_STILL = 2          -- vérifications de suite immobile et seule avant de la recaler
ADMassZone.SETTLE_CLEAR = 7          -- m : aucun tracteur moteur allumé (ni ce qu'il tire) aussi près
ADMassZone.SETTLE_POS = 0.08         -- m : écart du point d'attelage à partir duquel on recale
ADMassZone.SETTLE_ANGLE = 3          -- ° : écart d'axe à partir duquel on recale
ADMassZone.SETTLE_MAX = 4            -- m : plus loin de toute place libre : laissée où elle est
ADMassZone.settleTimer = 0
ADMassZone.settleStill = {}

local function massHitch(v)
    local inputs = v.spec_attachable ~= nil and v.spec_attachable.inputAttacherJoints or nil
    local input = inputs ~= nil and inputs[1] or nil
    if input == nil or input.node == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(input.node)
    local dx, _, dz = localDirectionToWorld(input.node, -1, 0, 0)
    local len = MathUtil.vector2Length(dx, dz)
    if len < 0.001 then
        return nil
    end
    return { x = x, z = z, dirX = dx / len, dirZ = dz / len }
end

-- véhicule moteur allumé, ou outil d'un tel véhicule (un véhicule garé moteur coupé ne pousse rien)
function ADMassZone.isRunning(v)
    local root = v.getRootVehicle ~= nil and v:getRootVehicle() or v
    return root ~= nil and root.getIsMotorStarted ~= nil and root:getIsMotorStarted() == true
end

-- masse posée au milieu d'une place, dans l'axe (à SETTLE_POS x 3 m et SETTLE_ANGLE x 2 ° près)
function ADMassZone.wellPlaced(v)
    if v.getAttacherVehicle ~= nil and v:getAttacherVehicle() ~= nil then
        return false
    end
    local h = massHitch(v)
    local g = h ~= nil and ADMassZone.zoneOf(v) or nil
    if g == nil then
        return false
    end
    for _, p in ipairs(g.places) do
        if MathUtil.vector2Length(h.x - p.x, h.z - p.z) <= ADMassZone.SETTLE_POS * 3
            and h.dirX * p.dirX + h.dirZ * p.dirZ >= math.cos(math.rad(ADMassZone.SETTLE_ANGLE * 2)) then
            return true
        end
    end
    return false
end

local function attachedOrWanted(v, system)
    if v.getAttacherVehicle ~= nil and v:getAttacherVehicle() ~= nil then
        return true
    end
    for _, t in pairs(system.vehicles) do
        if t ~= v and t.ad ~= nil and t.ad.stateModule ~= nil and t.ad.stateModule:isActive() then
            local mode = t.ad.modes ~= nil and t.ad.modes[AutoDrive.MODE_AUTONOMOUS] or nil
            if mode ~= nil and mode.fetchTool == v then
                return true
            end
        end
    end
    return false
end

function ADMassZone.settle(dt)
    if g_server == nil or ADAutonomousManager == nil or ADAutonomousManager.isMass == nil then
        return
    end
    ADMassZone.settleTimer = ADMassZone.settleTimer + (dt or 0)
    if ADMassZone.settleTimer < ADMassZone.SETTLE_PERIOD then
        return
    end
    ADMassZone.settleTimer = 0
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    if system == nil or system.vehicles == nil then
        return
    end
    local zones = ADMassZone.list()
    if #zones == 0 then
        return
    end
    local masses, others = {}, {}
    for _, v in pairs(system.vehicles) do
        if not v.isDeleted and v.components ~= nil and v.components[1] ~= nil then
            local x, z = posOf(v)
            if ADAutonomousManager.isMass(v) and not (v.getAttacherVehicle ~= nil and v:getAttacherVehicle() ~= nil) then
                local h = massHitch(v)
                if h ~= nil then
                    masses[#masses + 1] = { v = v, h = h, x = x, z = z }
                end
            elseif ADMassZone.isRunning(v) then
                others[#others + 1] = { x = x, z = z, r = math.max((v.size ~= nil and v.size.length or 6), (v.size ~= nil and v.size.width or 3)) / 2 }
            end
        end
    end
    local seen = {}
    for _, m in ipairs(masses) do
        local v = m.v
        seen[v] = true
        local g = ADMassZone.zoneOf(v, zones)
        local ok = g ~= nil and not attachedOrWanted(v, system) and math.abs(v.lastSpeedReal or 0) < 0.0003
        if ok then
            for _, o in ipairs(others) do
                if MathUtil.vector2Length(o.x - m.x, o.z - m.z) < ADMassZone.SETTLE_CLEAR + o.r then
                    ok = false
                    break
                end
            end
        end
        -- place visée : la plus proche de son point d'attelage, sans autre masse dedans
        local best, bestD = nil, nil
        if ok then
            for _, p in ipairs(g.places) do
                local d = MathUtil.vector2Length(m.h.x - p.x, m.h.z - p.z)
                if bestD == nil or d < bestD then
                    local taken = false
                    for _, o in ipairs(masses) do
                        if o ~= m and MathUtil.vector2Length(o.h.x - p.x, o.h.z - p.z) < ADMassZone.PLACE_WIDTH / 2 then
                            taken = true
                            break
                        end
                    end
                    if not taken then
                        best, bestD = p, d
                    end
                end
            end
            ok = best ~= nil and bestD <= ADMassZone.SETTLE_MAX
        end
        local angle = 0
        if ok then
            local cosA = math.max(-1, math.min(1, m.h.dirX * best.dirX + m.h.dirZ * best.dirZ))
            angle = math.deg(math.acos(cosA))
            ok = bestD > ADMassZone.SETTLE_POS or angle > ADMassZone.SETTLE_ANGLE
        end
        if not ok then
            ADMassZone.settleStill[v] = nil
        else
            ADMassZone.settleStill[v] = (ADMassZone.settleStill[v] or 0) + 1
            if ADMassZone.settleStill[v] >= ADMassZone.SETTLE_STILL and #v.components == 1 then
                ADMassZone.settleStill[v] = nil
                local node = v.components[1].node
                local rx, ry, rz = getWorldTranslation(node)
                -- (28/11) angle pris de l'axe de la masse, pas des angles d'Euler (au-delà de 90° ils sont retournés : la
                -- masse tournait plusieurs fois avant d'être droite)
                local fx, _, fz = localDirectionToWorld(node, 0, 0, 1)
                local yaw = math.atan2(fx, fz)
                local delta = math.atan2(best.dirX, best.dirZ) - math.atan2(m.h.dirX, m.h.dirZ)
                local c, s = math.cos(delta), math.sin(delta)
                local ox, oz = rx - m.h.x, rz - m.h.z
                local nx, nz = best.x + ox * c + oz * s, best.z - ox * s + oz * c
                local ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, rx, 0, rz)
                local ny = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, nx, 0, nz) + (ry - ground) + 0.05
                if v.removeFromPhysics ~= nil then
                    v:removeFromPhysics()
                end
                setWorldTranslation(node, nx, ny, nz)
                setWorldRotation(node, 0, yaw + delta, 0)
                if v.addToPhysics ~= nil then
                    v:addToPhysics()
                end
                if ADAutonomousManager.log ~= nil then
                    ADAutonomousManager.log("Zone des masses « %s » : « %s » recalée dans la place %d (écart %.2f m, %.0f°)", tostring(g.name),
                        ADAutonomousManager.toolLabel ~= nil and ADAutonomousManager.toolLabel(v) or "masse", best.index or 0, bestD, angle)
                end
            end
        end
    end
    for v in pairs(ADMassZone.settleStill) do
        if not seen[v] then
            ADMassZone.settleStill[v] = nil
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Dessin (AutoDrive:draw) : carré blanc au sol, traits entre les places, ligne d'accès depuis la destination
-- ------------------------------------------------------------------------------------------------------------
local function terrainY(x, z)
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z) + 0.1
end

local function line(a, b)
    local c = ADMassZone.COLOR
    ADDrawingManager:addLineTask(a.x, terrainY(a.x, a.z), a.z, b.x, terrainY(b.x, b.z), b.z, 1, c[1], c[2], c[3])
end

function ADMassZone.shouldDraw()
    if g_currentMission == nil or g_currentMission.terrainRootNode == nil or ADDrawingManager == nil then
        return false
    end
    if AutoDrive.isEditorModeEnabled ~= nil and AutoDrive.isEditorModeEnabled() then
        return true
    end
    local vehicle = AutoDrive.getControlledVehicle ~= nil and AutoDrive.getControlledVehicle() or nil
    return vehicle ~= nil and vehicle.ad ~= nil and AutoDrive.getSetting("showHUD") == true
end

ADMassZone.DRAW_REFRESH = 2000       -- ms : zones recalculées pour le dessin (pas à chaque image)

function ADMassZone.draw()
    if next(ADMassZone.zones) == nil and ADMassZone.loaded or not ADMassZone.shouldDraw() then
        return
    end
    local now = g_time or 0
    local cache = ADMassZone.drawCache
    if cache == nil or now - cache.time > ADMassZone.DRAW_REFRESH or now < cache.time then
        cache = { time = now, list = ADMassZone.list() }
        ADMassZone.drawCache = cache
    end
    for _, g in ipairs(cache.list) do
        local c = g.corners
        line(c[1], c[2])
        line(c[2], c[3])
        line(c[3], c[4])
        line(c[4], c[1])
        -- séparations des places
        local n = #g.places
        for i = 1, n - 1 do
            local side = -g.half + i * ADMassZone.PLACE_WIDTH
            local a = { x = g.wp.x + g.hx * g.near + g.px * side, z = g.wp.z + g.hz * g.near + g.pz * side }
            local b = { x = g.wp.x + g.hx * g.far + g.px * side, z = g.wp.z + g.hz * g.far + g.pz * side }
            line(a, b)
        end
        -- accès : de la destination au bord du carré
        line({ x = g.wp.x, z = g.wp.z }, { x = g.wp.x + g.hx * g.near, z = g.wp.z + g.hz * g.near })
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Sauvegarde (FarmPilot_Masses.xml dans la sauvegarde)
-- ------------------------------------------------------------------------------------------------------------
local function savegameFile()
    if g_currentMission == nil or g_currentMission.missionInfo == nil then
        return nil
    end
    local path = g_currentMission.missionInfo.savegameDirectory
    if path == nil then
        return nil
    end
    return path .. "/" .. ADMassZone.FILE_NAME
end

-- (28/11) le vrai dossier de la partie (savegameN), jamais la sauvegarde temporaire : pendant une sauvegarde,
-- savegameDirectory peut donner tempsavegame, où le fichier n'est pas encore écrit
local function realSavegameFile()
    local info = g_currentMission ~= nil and g_currentMission.missionInfo or nil
    if info ~= nil and info.savegameIndex ~= nil and getUserProfileAppPath ~= nil then
        return getUserProfileAppPath() .. "savegame" .. tostring(info.savegameIndex) .. "/" .. ADMassZone.FILE_NAME
    end
    return savegameFile()
end

-- (20/11) lu seulement quand la sauvegarde est connue, et relu si la partie change : lu trop tôt (dossier de la
-- sauvegarde pas encore connu), les zones restaient vides et la sauvegarde suivante écrivait un fichier vide
function ADMassZone:loadFromXml()
    local file = realSavegameFile()
    if file == nil then
        return
    end
    -- (25/11) même partie = même missionInfo : pendant la sauvegarde, le jeu peut donner un autre dossier
    -- (sauvegarde temporaire) ; ce n'est pas une autre partie, on ne relit pas
    local mission = g_currentMission.missionInfo
    if (self.loaded and self.loadedMission == mission) or self.failedFile == file then
        return
    end
    self.zones = {}
    if not fileExists(file) then
        self.loaded = true
        self.loadedFile = file
        self.loadedMission = mission
        log("pas de %s dans la sauvegarde : aucune zone des masses", ADMassZone.FILE_NAME)
        return
    end
    local xml = loadXMLFile("fpMasses", file)
    if xml == nil or xml == 0 then
        log("ERREUR lecture de %s : zones pas chargées (fichier gardé tel quel)", tostring(file))
        self.failedFile = file
        return
    end
    local i = 0
    while true do
        local key = string.format("farmPilotMasses.zone(%d)", i)
        if not hasXMLProperty(xml, key) then
            break
        end
        local name = getXMLString(xml, key .. "#marker")
        if name ~= nil and name ~= "" then
            self.zones[name] = { places = getXMLInt(xml, key .. "#places") or ADMassZone.PLACES }
        end
        i = i + 1
    end
    delete(xml)
    self.loaded = true
    self.loadedFile = file
    self.loadedMission = mission
    log("%d zone(s) des masses chargée(s) depuis %s", i, ADMassZone.FILE_NAME)
end

function ADMassZone:saveToXml()
    -- (28/11) zones jamais lues pendant la partie (ni HUD ni masse utilisés) : lues ici avant d'écrire. Avant, la
    -- sauvegarde sautait l'écriture et le jeu refaisait le dossier sans le fichier : toutes les zones perdues
    -- (27/11 21:36, partie courte sans masse)
    if not self.loaded then
        self:loadFromXml()
    end
    local file = savegameFile()
    -- (20/11) seulement la partie vraiment lue (fichier lu ou absent) : jamais une liste vide par-dessus des zones pas
    -- lues. (25/11) Comparé à la partie (missionInfo), plus au chemin du fichier : le jeu sauvegarde parfois dans un
    -- autre dossier puis le met à la place ; le chemin différent faisait sauter l'écriture, et le fichier disparaissait
    -- de la sauvegarde (zones à refaire à chaque redémarrage)
    if not self.loaded or file == nil or self.loadedMission ~= g_currentMission.missionInfo then
        log("zones des masses pas enregistrées (%s)", not self.loaded and "jamais lues" or (file == nil and "dossier de la sauvegarde inconnu" or "autre partie"))
        return
    end
    local xml = createXMLFile("fpMasses", file, "farmPilotMasses")
    if xml == nil or xml == 0 then
        return
    end
    local names = {}
    for name, _ in pairs(self.zones) do
        names[#names + 1] = name
    end
    table.sort(names)
    for i, name in ipairs(names) do
        local key = string.format("farmPilotMasses.zone(%d)", i - 1)
        setXMLString(xml, key .. "#marker", name)
        setXMLInt(xml, key .. "#places", self.zones[name].places or ADMassZone.PLACES)
    end
    saveXMLFile(xml)
    delete(xml)
    log("%d zone(s) des masses enregistrée(s) dans %s", #names, tostring(file))
end
