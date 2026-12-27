-- [morceau] Zone : approche de la zone des masses. Suite de AutonomousMassAuto.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADMassAuto = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousMassAuto -- [morceau]
local log, nameOf, kgText, label = fpp.log, fpp.nameOf, fpp.kgText, fpp.label -- [morceau]
ADMassAuto.unreachable = {}            -- (28/11) tracteur → { [masse] = g_time } : masse pas attelée (passage bloqué)
ADMassAuto.OTHER_TRIES = 2             -- autres masses essayées au plus, après un échec, avant l'arrêt

-- (24/11) point de la route de la zone, au moins APPROACH_BACK m avant son point : le point de la destination est sur
-- la ligne des masses, au milieu de la rangée ; y aller amenait le nez du tracteur dans la zone, entre deux places,
-- sans place pour se mettre dans l'axe de la bonne. De là, chemin en face de la place (comme pour un outil).
-- Route plus courte : le point le plus loin trouvé ; aucune route : le point de la zone.
-- (27/11, 1.3.5.3) joueur : « pourquoi je me fais chier à faire un chemin jusqu'à la zone de masse si il décide de faire
-- autre chose ». Le chemin du réseau jusqu'au point de la zone est suivi jusqu'au bout (ZONE_ROUTE_TO_END) ; l'arrêt
-- APPROACH_BACK m avant (24/11) n'est plus pris (essai 21:06 : arrêté 22 m avant, courbe calculée vers l'entrée, bloqué
-- contre le hangar et la coupe à maïs).
ADMassAuto.ZONE_ROUTE_TO_END = true

-- (28/11, 1.3.8.8) fin de la route occupée : le point de la zone est sur la ligne des masses, au milieu de la rangée ;
-- une masse posée là par un autre tracteur (place du milieu) bouchait la fin de la route, le suivant attendait derrière
-- sans fin (ARION 570, « B2500 » à 2,4 m). La route s'arrête au dernier point d'où le tracteur tient sans rien toucher
-- (moitié du tracteur + ROUTE_END_GAP m autour), puis chemin en face de sa place comme avant
ADMassAuto.ROUTE_END_GAP = 2           -- m
ADMassAuto.ROUTE_END_BACK = 40         -- m au plus en arrière sur la route

-- (28/11, 1.3.9.7) seulement ce qui est sur l'axe de la route, devant le tracteur arrêté au point p (cap dirX, dirZ) :
-- une masse dans la place du milieu, un véhicule garé en travers. Avant (1.3.8.8) tout ce qui était à moins de 5 m du
-- point comptait, les masses des places voisines aussi : la route s'arrêtait 5 m avant presque à chaque fois, et la
-- suite (courbe vers l'avant de la masse) passait contre la charrue garée sous le hangar (7R, « Ma$se 2 », 16:37)
ADMassAuto.ROUTE_END_AXIS = 0.25       -- m de chaque côté de l'axe de la route
function ADMassAuto.routeEndClear(vehicle, p, dirX, dirZ)
    if vehicle == nil or ADMassZone.obstacles == nil or dirX == nil then
        return true
    end
    local len = (vehicle.size ~= nil and vehicle.size.length) or 6
    local list = ADMassZone.obstacles(vehicle, nil, p.x, p.z, len + 8, true)
    for _, o in ipairs(list) do
        local ox, oz = o.x - p.x, o.z - p.z
        local along = ox * dirX + oz * dirZ
        local side = math.abs(ox * dirZ - oz * dirX)
        -- demi-largeur de l'obstacle vue de travers de la route (rectangle tourné)
        local cross = math.abs(o.dx * dirZ - o.dz * dirX)
        local reachSide = o.hl * cross + o.hw * math.sqrt(math.max(0, 1 - cross * cross))
        local reachAlong = o.hl * math.sqrt(math.max(0, 1 - cross * cross)) + o.hw * cross
        if side - reachSide <= ADMassAuto.ROUTE_END_AXIS and along + reachAlong >= -len / 2 and along - reachAlong <= len / 2 + ADMassAuto.ROUTE_END_GAP then
            return false
        end
    end
    return true
end

local function wayDir(from, to)
    local dx, dz = to.x - from.x, to.z - from.z
    local l = MathUtil.vector2Length(dx, dz)
    if l < 0.01 then
        return nil
    end
    return dx / l, dz / l
end

-- (30/11) la route s'arrête nez à ZONE_STOP_NOSE m du point de la zone (ligne des masses), puis nouveau calcul vers
-- l'avant de la masse. Jusqu'au point lui-même, le 570 avait le nez contre la masse de la place du milieu (« B2500 à
-- 0 m »), avançait au pas dedans, et le calcul suivant ne trouvait plus aucune case libre autour de lui.
ADMassAuto.ZONE_STOP_NOSE = 5          -- m
function ADMassAuto.zoneStopPoint(zone, vehicle)
    local wp = zone.wp
    local len = (vehicle ~= nil and vehicle.size ~= nil and vehicle.size.length) or 6
    -- nez à ZONE_STOP_NOSE m du bord du carré (le carré commence FRONT_MARGIN m avant le point de la zone)
    local need = ADMassAuto.ZONE_STOP_NOSE + len / 2 + math.max(0, -(zone.near or 0))
    local cur = wp
    local seen = { [wp.id] = true }
    for _ = 1, 60 do
        local inc = cur.incoming ~= nil and cur.incoming[1] or nil
        local p = inc ~= nil and ADGraphManager:getWayPointById(inc) or nil
        if p == nil or p.x == nil or seen[p.id] then
            return nil
        end
        seen[p.id] = true
        cur = p
        local d = MathUtil.vector2Length(wp.x - p.x, wp.z - p.z)
        if d > ADMassAuto.ROUTE_END_BACK then
            return nil
        end
        if d >= need then
            local px, pz = wayDir(p, wp)
            if vehicle == nil or ADMassAuto.routeEndClear(vehicle, p, px, pz) then
                return p
            end
        end
    end
    return nil
end

function ADMassAuto.zoneApproach(zone, vehicle)
    local wp = zone.wp
    if ADMassAuto.ZONE_ROUTE_TO_END then
        local stop = ADMassAuto.zoneStopPoint(zone, vehicle)
        if stop ~= nil then
            return stop
        end
        local inc0 = wp.incoming ~= nil and wp.incoming[1] ~= nil and ADGraphManager:getWayPointById(wp.incoming[1]) or nil
        local ex, ez = nil, nil
        if inc0 ~= nil and inc0.x ~= nil then
            ex, ez = wayDir(inc0, wp)
        end
        if vehicle == nil or ADMassAuto.routeEndClear(vehicle, wp, ex, ez) then
            return wp
        end
        local cur = wp
        local seen = { [wp.id] = true }
        for _ = 1, 60 do
            local inc = cur.incoming ~= nil and cur.incoming[1] or nil
            local p = inc ~= nil and ADGraphManager:getWayPointById(inc) or nil
            if p == nil or p.x == nil or seen[p.id] or MathUtil.vector2Length(wp.x - p.x, wp.z - p.z) > ADMassAuto.ROUTE_END_BACK then
                break
            end
            seen[p.id] = true
            cur = p
            local px, pz = wayDir(p, wp)
            if px == nil then
                px, pz = ex, ez
            end
            if ADMassAuto.routeEndClear(vehicle, p, px, pz) then
                log("%s : fin de la route de la zone « %s » occupée : arrêt au point %s (%.0f m avant), puis en face de la place", nameOf(vehicle),
                    tostring(zone.name), tostring(p.id), MathUtil.vector2Length(wp.x - p.x, wp.z - p.z))
                return p
            end
        end
        return wp
    end
    local cur, best = wp, nil
    local seen = { [wp.id] = true }
    for _ = 1, 60 do
        local inc = cur.incoming ~= nil and cur.incoming[1] or nil
        local p = inc ~= nil and ADGraphManager:getWayPointById(inc) or nil
        if p == nil or p.x == nil or seen[p.id] then
            break
        end
        seen[p.id] = true
        best, cur = p, p
        if MathUtil.vector2Length(wp.x - p.x, wp.z - p.z) >= ADMassAuto.APPROACH_BACK then
            break
        end
    end
    return best or wp
end

-- (28/11) fin de la tâche d'attelage : masse auto, masse d'une zone pas attelée -> une autre ; true si relancé ici
function ADMassAuto.fetchOther(mode)
    local vehicle = mode.vehicle
    local tool = mode.fetchTool
    if mode.fetchStage == "route" or tool == nil or mode.fetchTask == nil or mode.fetchTask.result == nil or mode.fetchTask.result == "ok"
        or mode.fetchSide ~= "front" or not ADAutonomousManager.isMass(tool) or vehicle.ad.isStoppingWithError then
        return false
    end
    local sm = vehicle.ad.stateModule
    local advised = vehicle.ad.fpMassLastAdvised
    if sm.getFpFrontAuto == nil or not sm:getFpFrontAuto() or advised == nil or ADMassZone.zoneOf(tool) == nil then
        return false
    end
    ADMassAuto.unreachable[vehicle] = ADMassAuto.unreachable[vehicle] or {}
    ADMassAuto.unreachable[vehicle][tool] = g_time or 0
    local tries = (vehicle.ad.fpMassOtherTries or 0) + 1
    if tries > ADMassAuto.OTHER_TRIES then
        log("%s : « %s » pas attelée (%s), déjà %d autres masses essayées : arrêt", nameOf(vehicle), label(tool), tostring(mode.fetchTask.result), ADMassAuto.OTHER_TRIES)
        return false
    end
    local candidates = ADMassAuto.zoneMasses(vehicle, ADMassZone.list())
    local best = ADMassAuto.pick(candidates, advised)
    if best == nil then
        -- rien à 1 t près : la plus proche quand même (comme decide)
        local bestD = nil
        for _, c in ipairs(candidates) do
            local dd = math.abs(c.kg - advised)
            if bestD == nil or dd < bestD - 0.5 then
                best, bestD = c, dd
            end
        end
    end
    if best == nil or best.tool == nil then
        log("%s : « %s » pas attelée (%s), aucune autre masse libre dans les zones : arrêt", nameOf(vehicle), label(tool), tostring(mode.fetchTask.result))
        return false
    end
    vehicle.ad.fpMassOtherTries = tries
    log("%s : « %s » pas attelée (%s, passage bloqué) : prend « %s » à la place (%s kg conseillés, essai %d/%d)", nameOf(vehicle), label(tool),
        tostring(mode.fetchTask.result), label(best.tool), kgText(advised), tries, ADMassAuto.OTHER_TRIES)
    mode.fetchTask = nil
    mode.fetchStage = nil
    mode.fetchTool = nil
    mode.fetchSide = "front"
    mode:startFetch(best.tool)
    return true
end
