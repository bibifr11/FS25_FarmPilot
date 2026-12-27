-- [morceau] Place : marche arrière et place de l'outil. Suite de AutonomousMode.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then AutonomousMode = nil end -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Aller atteler l'outil choisi dans le HUD
-- ------------------------------------------------------------------------------------------------------------
-- (07/11) routes existantes pour aller devant l'outil : toujours par le
-- réseau d'abord : vers la place de parking de l'outil s'il y est (routes en marche arrière dans la place), sinon vers
-- le point du réseau le plus proche de l'avant de l'outil ; la recherche de chemin ne sert qu'à finir

-- (10/11) place prise en marche arrière : le réseau n'écrit pas ce bout de route dans les « incoming » du point où il
-- arrive (c'est ce qui en fait une marche arrière, voir ADGraphManager:isReverseRoad). Table « point d'arrivée ->
-- point de départ » de ces bouts de route, refaite quand le nombre de points change ou après REVERSE_INDEX_AGE ms
-- (30 s : la refaire coûte jusqu'à 25 ms sur un très grand réseau, 37 000 points)
AutonomousMode.REVERSE_INDEX_AGE = 30000

-- le point d'où part la marche arrière qui arrive à wp ; nil s'il n'y en a pas
function AutonomousMode.reversePrevious(wp)
    local index = AutonomousMode.reverseIndex
    local count = ADGraphManager.getWayPointsCount ~= nil and ADGraphManager:getWayPointsCount() or nil
    local now = g_time or 0
    if index == nil or index.count ~= count or now < index.time or now - index.time > AutonomousMode.REVERSE_INDEX_AGE then
        index = { count = count, time = now, prev = {} }
        for _, p in pairs(ADGraphManager:getWayPoints()) do
            if p.out ~= nil then
                for _, outId in pairs(p.out) do
                    local target = ADGraphManager:getWayPointById(outId)
                    if target ~= nil and (target.incoming == nil or not table.contains(target.incoming, p.id)) then
                        local known = index.prev[outId]
                        if known == nil or p.id < known then
                            index.prev[outId] = p.id
                        end
                    end
                end
            end
        end
        AutonomousMode.reverseIndex = index
    end
    local id = index.prev[wp.id]
    return id ~= nil and ADGraphManager:getWayPointById(id) or nil
end

-- le point d'avant sur la route qui arrive à wp, et true si ce bout de route se prend en marche arrière
local function previousPoint(wp)
    local inc = wp.incoming ~= nil and wp.incoming[1] or nil
    local p = inc ~= nil and ADGraphManager:getWayPointById(inc) or nil
    if p ~= nil then
        return p, false
    end
    p = AutonomousMode.reversePrevious(wp)
    return p, p ~= nil
end

-- axe d'une place (sens de la route qui y arrive) : derniers FETCH_PLACE_AXIS m de route avant le point de la place ;
-- nil sans route qui arrive. 3e valeur : true si cette route se prend en marche arrière (10/11 : ces places-là
-- n'avaient pas d'axe)
function AutonomousMode.placeAxis(mwp)
    local prev, cur, reverse = nil, mwp, false
    for _ = 1, 20 do
        local p, byReverse = previousPoint(cur)
        if p == nil or p == mwp then
            break
        end
        if prev == nil then
            reverse = byReverse
        end
        prev, cur = p, p
        if MathUtil.vector2Length(mwp.x - p.x, mwp.z - p.z) >= AutonomousMode.FETCH_PLACE_AXIS then
            break
        end
    end
    if prev == nil then
        return nil
    end
    local hx, hz = mwp.x - prev.x, mwp.z - prev.z
    local len = MathUtil.vector2Length(hx, hz)
    if len < 0.5 then
        return nil
    end
    return hx / len, hz / len, reverse
end

-- place prise en marche arrière : le point du réseau où cette marche arrière commence (le tracteur y arrive en marche
-- avant) ; nil si la place se prend en marche avant ou n'a pas de route
function AutonomousMode.placeReverseStart(mwp)
    local cur, start = mwp, nil
    for _ = 1, 60 do
        local p, byReverse = previousPoint(cur)
        if p == nil or p == mwp or not byReverse then
            break
        end
        start, cur = p, p
    end
    return start
end

-- (10/11) le tracteur recule dans la place : en marche arrière sur la route, dans l'axe de la place (pas encore dans
-- le virage qui y mène : la ligne droite jusqu'à l'outil couperait le coin)
function AutonomousMode.reversingInPlace(vehicle, mwp)
    local dpm = vehicle.ad ~= nil and vehicle.ad.drivePathModule or nil
    if mwp == nil or dpm == nil or dpm.getIsReversing == nil or dpm:getIsReversing() ~= true then
        return false
    end
    local hx, hz = AutonomousMode.placeAxis(mwp)
    if hx == nil then
        return false
    end
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local fx, _, fz = AutoDrive.localDirectionToWorld(vehicle, 0, 0, 1)
    local len = MathUtil.vector2Length(fx, fz)
    if len < 0.001 then
        return false
    end
    local lateral = math.abs((vx - mwp.x) * hz - (vz - mwp.z) * hx)
    local cosA = -(fx * hx + fz * hz) / len
    return lateral <= ADFetchToolTask.READY_LATERAL and cosA >= math.cos(math.rad(ADFetchToolTask.READY_ANGLE))
end

-- (09/11) outil rangé dans l'axe de sa place ? axe = derniers FETCH_PLACE_AXIS m de route avant le point de la place.
-- true, écart du point d'attelage à l'axe (m), angle de l'outil avec l'axe (°) ; sans route qui arrive : true
function AutonomousMode.toolInPlace(mwp, hitch)
    local hx, hz = AutonomousMode.placeAxis(mwp)
    if hx == nil then
        return true
    end
    local ox, oz = hitch.x - mwp.x, hitch.z - mwp.z
    local lateral = math.abs(ox * hz - oz * hx)
    local cosA = math.min(1, math.abs(hitch.dirX * hx + hitch.dirZ * hz))
    local angle = math.deg(math.acos(cosA))
    return lateral <= AutonomousMode.FETCH_PLACE_LATERAL and angle <= AutonomousMode.FETCH_PLACE_ANGLE, lateral, angle
end

-- (15/11) outil de travers dans sa place, mais assez près pour la route de la place : place prise en marche arrière,
-- point d'attelage à moins de FETCH_PLACE_NEAR_LATERAL m de son axe, outil tourné de moins de FETCH_PLACE_NEAR_ANGLE°,
-- son attelage vers la sortie de la place
function AutonomousMode.toolNearPlace(mwp, hitch)
    local hx, hz, reverse = AutonomousMode.placeAxis(mwp)
    if hx == nil or not reverse then
        return false
    end
    local ox, oz = hitch.x - mwp.x, hitch.z - mwp.z
    local lateral = math.abs(ox * hz - oz * hx)
    local out = -(hitch.dirX * hx + hitch.dirZ * hz)
    return lateral <= AutonomousMode.FETCH_PLACE_NEAR_LATERAL and out >= math.cos(math.rad(AutonomousMode.FETCH_PLACE_NEAR_ANGLE))
end

-- (10/11) la place prise en marche arrière où un outil est rangé, même si elle ne lui est pas attribuée (faucheuse
-- arrière au fond d'une travée, faucheuse avant devant elle) : le marqueur, ou nil. L'outil est dans l'axe de la
-- place (toolInPlace), pas au-delà du fond, son point d'attelage tourné vers la sortie. hitch : son point d'attelage
-- (toolHitch pour un outil arrière, frontHitch pour un outil avant : direction vers le tracteur)
AutonomousMode.FETCH_PLACE_BEYOND = 3   -- m : point d'attelage au plus à ça au-delà du point de la place
function AutonomousMode.reversePlaceOf(hitch)
    local best, bestLateral = nil, math.huge
    for _, marker in pairs(ADGraphManager:getMapMarkers()) do
        local mwp = ADGraphManager:getWayPointById(marker.id)
        if mwp ~= nil and mwp.x ~= nil and MathUtil.vector2Length(mwp.x - hitch.x, mwp.z - hitch.z) <= AutonomousMode.FETCH_MARKER_NEAR then
            local hx, hz, reverse = AutonomousMode.placeAxis(mwp)
            if hx ~= nil and reverse then
                local inPlace, lateral = AutonomousMode.toolInPlace(mwp, hitch)
                local along = (hitch.x - mwp.x) * hx + (hitch.z - mwp.z) * hz
                local out = -(hitch.dirX * hx + hitch.dirZ * hz)
                -- (pas plus loin devant la place que le début de sa marche arrière : posé dans la cour, ce n'est pas rangé)
                local start = AutonomousMode.placeReverseStart(mwp)
                local depth = start ~= nil and MathUtil.vector2Length(start.x - mwp.x, start.z - mwp.z) or 0
                if inPlace and along <= AutonomousMode.FETCH_PLACE_BEYOND and along >= -depth and out >= math.cos(math.rad(AutonomousMode.FETCH_PLACE_ANGLE))
                    and lateral < bestLateral then
                    best, bestLateral = marker, lateral
                end
            end
        end
    end
    return best
end
