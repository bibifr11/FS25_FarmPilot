-- [morceau] Site : lieu et chemin de recul à l'entrée du champ. Suite de AutonomousHeaderGate.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderGate -- [morceau]
local unit, dist, groundY, routeLength, coords, world = fpp.unit, fpp.dist, fpp.groundY, fpp.routeLength, fpp.coords, fpp.world -- [morceau]
local poseOf, attachedTo = fpp.poseOf, fpp.attachedTo -- [morceau]

local function hasCrop(x, z)
    return ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z) == true
end

local function isWater(x, z, h)
    return ADHeaderFlow.isWater ~= nil and ADHeaderFlow.isWater(x, z, h) == true
end

local function headerDims(header)
    if ADHeaderFlow.headerBox ~= nil then
        return ADHeaderFlow.headerBox(header)
    end
    local size = header ~= nil and header.size or nil
    local w, l = size ~= nil and size.width or 9, size ~= nil and size.length or 3
    return math.min(w, l), math.max(w, l)
end

-- boîte (centre, sens, demi-largeur, demi-longueur), de 0,3 m à 3,3 m au-dessus du sol : un obstacle fixe dedans ?
local function boxHit(t, cx, cz, dx, dz, halfWidth, halfLength)
    local yield = t ~= nil and t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield == nil or yield.overlapHitStatic == nil then
        return false
    end
    return yield:overlapHitStatic(cx, groundY(cx, cz) + 1.8, cz, MathUtil.getYRotationFromDirection(dx, dz), halfWidth, 1.5, halfLength) == true,
        yield.overlapHitName
end

-- ------------------------------------------------------------------------------------------------------------
-- L'attelage : de quel côté de la remorque est le cadre, la moissonneuse
-- ------------------------------------------------------------------------------------------------------------
-- { hx, hz (cadre de la barre, repère de la caisse de la remorque), fdx, fdz (vers où il regarde), side (+1 cadre à
-- gauche), cw, cl, dj (moissonneuse : largeur, longueur, m de son repère à son attelage avant), rc (son rayon), tw
-- (largeur du tracteur), tl (longueur de la remorque), depth, span (barre) } ; nil, raison
local function gateRig(job)
    local t, trailer, header, combine = job.tractor, job.trailer, job.header, job.combine
    if t == nil or trailer == nil or header == nil or combine == nil or trailer.components == nil then
        return nil, "attelage inconnu"
    end
    local hitch = ADAutonomousManager.frontHitch(combine, header, true)
    if hitch == nil then
        return nil, "cadre de la barre introuvable"
    end
    local root = trailer.components[1].node
    local hx, _, hz = worldToLocal(root, hitch.x, hitch.y, hitch.z)
    local fdx, _, fdz = worldDirectionToLocal(root, hitch.dirX, 0, hitch.dirZ)
    if math.abs(fdx) < 0.7 then
        return nil, "barre posée dans l'axe de la remorque"
    end
    local cw = (combine.size ~= nil and combine.size.width) or ADHeaderFlow.DEFAULT_COMBINE_WIDTH
    local cl = (combine.size ~= nil and combine.size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH
    local dj = cl / 2
    local _, cj = ADAutonomousManager.matchFrontJoints(combine, header, false)
    if cj ~= nil and cj.jointTransform ~= nil then
        local jx, jy, jz = getWorldTranslation(cj.jointTransform)
        local _, _, ahead = worldToLocal(combine.components[1].node, jx, jy, jz)
        if ahead > 0.5 then
            dj = ahead
        end
    end
    local rc = (ADNoseIn ~= nil and ADNoseIn.radius ~= nil) and ADNoseIn.radius(combine) or 9
    local depth, span = headerDims(header)
    return { hx = hx, hz = hz, fdx = fdx, fdz = fdz, side = fdx > 0 and 1 or -1, cw = cw, cl = cl, dj = dj, rc = rc,
        tw = (t.size ~= nil and t.size.width) or 2.8, tf = ((t.size ~= nil and t.size.length) or 6) / 2 + 1,
        tl = (trailer.size ~= nil and trailer.size.length) or 12, depth = depth, span = span }
end

-- ------------------------------------------------------------------------------------------------------------
-- L'entrée : la route qui passe devant, où elle est par rapport au point du champ
-- ------------------------------------------------------------------------------------------------------------
-- route : la route du tracteur vers le point du champ. { x, z (l'entrée : le point du champ ramené sur l'axe de la
-- route), rx, rz (sens du tracteur sur la route), nx, nz (vers l'autre côté de la route), fieldLeft, j, k (dernier
-- tronçon droit de la route : fin, début), side (m du point du champ à la route), entrance } ; nil, raison
function ADHeaderFlow.gateSite(route, current)
    local n = route ~= nil and #route or 0
    if n < 4 then
        return nil, "route trop courte"
    end
    local E = route[n]
    local first = math.max(current or 1, 1)
    local fromEnd = 0
    local j = n - 1
    while j > first + 1 and fromEnd <= ADHeaderFlow.GATE_SPAN do
        fromEnd = fromEnd + dist(route[j + 1], route[j])
        local k, length = j, 0
        while k > first and length < ADHeaderFlow.GATE_BASE do
            length = length + dist(route[k], route[k - 1])
            k = k - 1
        end
        if length >= ADHeaderFlow.GATE_BASE then
            local rx, rz = unit(route[j].x - route[k].x, route[j].z - route[k].z)
            local straight = rx ~= nil
            if straight then
                for i = k + 1, j - 1 do
                    local ox, oz = route[i].x - route[j].x, route[i].z - route[j].z
                    if math.abs(ox * rz - oz * rx) > ADHeaderFlow.GATE_CHORD_DEV then
                        straight = false
                        break
                    end
                end
            end
            if straight then
                local ox, oz = E.x - route[j].x, E.z - route[j].z
                local along = ox * rx + oz * rz
                local left = ox * rz - oz * rx -- GIANTS : la gauche du cap (rx, rz) = (rz, -rx)
                if math.abs(left) >= ADHeaderFlow.GATE_SIDE_MIN then
                    if math.abs(left) > ADHeaderFlow.GATE_SIDE_MAX then
                        return nil, string.format("point du champ à %.0f m de la route", math.abs(left))
                    end
                    if along < -ADHeaderFlow.GATE_BEHIND or along > ADHeaderFlow.GATE_AHEAD then
                        return nil, "l'entrée du champ n'est pas au bord de la route droite"
                    end
                    local s = left > 0 and 1 or -1
                    return { x = route[j].x + rx * along, z = route[j].z + rz * along, rx = rx, rz = rz, nx = -s * rz, nz = s * rx,
                        fieldLeft = s > 0, j = j, k = k, side = math.abs(left), entrance = { x = E.x, z = E.z } }
                end
            end
        end
        j = j - 1
    end
    return nil, "pas de route droite qui passe devant l'entrée du champ"
end

-- m de route droite après l'entrée (le réseau qui continue dans l'axe), comptés depuis l'axe de l'entrée
local function roadBeyond(site, route)
    local q = site.j
    local wp = route[q].id ~= nil and ADGraphManager:getWayPointById(route[q].id) or nil
    while wp == nil and q > site.k do
        q = q - 1
        wp = route[q].id ~= nil and ADGraphManager:getWayPointById(route[q].id) or nil
    end
    if wp == nil then
        return 0
    end
    local cosMax = math.cos(math.rad(ADHeaderFlow.GATE_STRAIGHT))
    local prevId = route[q - 1] ~= nil and route[q - 1].id or nil
    local best = coords(site, wp.x, wp.z)
    local guard = 0
    while guard < 200 and best <= ADHeaderFlow.GATE_BEYOND_MAX do
        guard = guard + 1
        local nextWp, nextDot = nil, cosMax
        for _, id in pairs(wp.out or {}) do
            if id ~= prevId then
                local o = ADGraphManager:getWayPointById(id)
                local dx, dz
                if o ~= nil then
                    dx, dz = unit(o.x - wp.x, o.z - wp.z)
                end
                if dx ~= nil and dx * site.rx + dz * site.rz >= nextDot then
                    nextWp, nextDot = o, dx * site.rx + dz * site.rz
                end
            end
        end
        if nextWp == nil then
            break
        end
        local a, side = coords(site, nextWp.x, nextWp.z)
        if math.abs(side) > ADHeaderFlow.GATE_ROAD_DEV then
            break
        end
        best = math.max(best, a)
        prevId, wp = wp.id, nextWp
    end
    return best
end

-- sur une route de la moissonneuse : index de son dernier point sur la route qui passe devant l'entrée, et son sens
-- (+1 : comme le tracteur, -1 : en face) ; nil : elle n'y passe pas
local function roadIndex(site, route, current)
    local cosA = math.cos(math.rad(ADHeaderFlow.GATE_ROAD_ANGLE))
    local best, sigma = nil, nil
    for k = math.max(current or 1, 1) + 1, #route do
        local p = route[k]
        local a, q = coords(site, p.x, p.z)
        local dx, dz = unit(p.x - route[k - 1].x, p.z - route[k - 1].z)
        local d = dx ~= nil and dx * site.rx + dz * site.rz or 0
        if math.abs(q) <= ADHeaderFlow.GATE_ROAD_SIDE and math.abs(a) <= ADHeaderFlow.GATE_REACH and math.abs(d) >= cosA
            and (sigma == nil or (d > 0) == (sigma > 0)) then
            best, sigma = k, d > 0 and 1 or -1
        elseif best ~= nil then
            break
        end
    end
    if best == nil then
        return nil
    end
    local a = coords(site, route[best].x, route[best].z)
    if sigma * a < -ADHeaderFlow.GATE_AHEAD then
        return nil -- elle quitte la route bien avant l'entrée
    end
    return best, sigma
end

-- ------------------------------------------------------------------------------------------------------------
-- La marche arrière de la moissonneuse : de la route jusque dans l'axe de l'entrée, de l'autre côté
-- ------------------------------------------------------------------------------------------------------------
-- (a0, q0) : où elle est sur la route, sigma : son sens. Points du chemin (du départ vers le fond), m à avancer
-- d'abord si elle n'a pas assez dépassé l'entrée, m de la route où le chemin finit
function ADHeaderFlow.gateBackPath(plan, a0, q0, sigma)
    local rho, step = plan.rho, ADHeaderFlow.GATE_STEP
    local points = {}
    local function add(a, q)
        local x, z = world(plan, a, q)
        points[#points + 1] = { x = x, y = groundY(x, z), z = z, a = a, q = q }
    end
    -- 1) tout droit en arrière jusqu'au début du quart de cercle
    local s = math.max(sigma * a0, rho)
    while s > rho + 0.001 do
        add(sigma * s, q0)
        s = s - step
    end
    -- 2) le quart de cercle : de la route à l'axe de l'entrée
    local count = math.max(2, math.ceil(rho * math.pi / 2 / step))
    for i = 0, count do
        local th = (math.pi / 2) * i / count
        add(sigma * rho * (1 - math.sin(th)), q0 + rho * (1 - math.cos(th)))
    end
    -- 3) tout droit dans l'axe de l'entrée
    local backTo = math.max(plan.depth, q0 + rho) + ADHeaderFlow.GATE_ALIGN_RUN
    local q = q0 + rho + step
    while q <= backTo + 0.001 do
        add(0, q)
        q = q + step
    end
    return points, math.max(rho - sigma * a0, 0), backTo
end

-- le sol sous la moissonneuse le long de ce chemin (elle recule : son avant regarde d'où elle vient) : true ; false,
-- raison (« culture », « eau », « fossé ou talus », « obstacle (nom) »)
local CORNERS = { { -1, 1 }, { 1, 1 }, { -1, 0 }, { 1, 0 }, { -1, -1 }, { 1, -1 }, { 0, -1 } }
function ADHeaderFlow.gateGround(t, plan, points)
    local rig = plan.rig
    local halfW, half = rig.cw / 2 + ADHeaderFlow.GATE_WHEEL_MARGIN, rig.cl / 2
    local every = math.max(1, math.floor(1.5 / ADHeaderFlow.GATE_STEP + 0.5))
    local previous = nil
    local i = 1
    while i <= #points do
        local p = points[i]
        local tx, tz = unit(points[math.min(i + 1, #points)].x - points[math.max(i - 1, 1)].x,
            points[math.min(i + 1, #points)].z - points[math.max(i - 1, 1)].z)
        if tx ~= nil then
            local fx, fz = -tx, -tz
            local lx, lz = fz, -fx
            local row = {}
            for c, corner in ipairs(CORNERS) do
                local x = p.x + lx * halfW * corner[1] + fx * half * corner[2]
                local z = p.z + lz * halfW * corner[1] + fz * half * corner[2]
                local _, q = coords(plan, x, z)
                local h = groundY(x, z)
                if q >= ADHeaderFlow.GATE_ROAD_EDGE then
                    if hasCrop(x, z) then
                        return false, "culture"
                    end
                    if isWater(x, z, h) then
                        return false, "eau"
                    end
                end
                if previous ~= nil and previous[c] ~= nil and math.abs(h - previous[c]) > ADHeaderFlow.MAX_STEP_RISE then
                    return false, "fossé ou talus"
                end
                row[c] = h
            end
            previous = row
            local hit, name = boxHit(t, p.x, p.z, fx, fz, rig.cw / 2 + ADHeaderFlow.GATE_OBSTACLE_MARGIN, half)
            if hit then
                return false, string.format("obstacle (%s)", tostring(name or "?"))
            end
        end
        if i == #points then
            break
        end
        i = math.min(i + every, #points)
    end
    return true, nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Le plan
-- ------------------------------------------------------------------------------------------------------------
-- route prévue du tracteur avec la remorque jusqu'au point du champ (remorque pas encore attelée : depuis le point
-- du réseau le plus proche d'elle)
local function tractorRoute(job, markerId)
    local t, trailer = job.tractor, job.trailer
    if attachedTo(trailer, t) then
        return ADGraphManager:getPathTo(t, markerId)
    end
    local x, _, z = getWorldTranslation(trailer.components[1].node)
    local best, bestD = nil, math.huge
    local all = ADGraphManager.getWayPoints ~= nil and ADGraphManager:getWayPoints() or nil
    for _, wp in pairs(all or {}) do
        if wp.x ~= nil and wp.id ~= nil then
            local d = MathUtil.vector2Length(wp.x - x, wp.z - z)
            if d < bestD then
                best, bestD = wp, d
            end
        end
    end
    if best == nil or ADGraphManager.pathFromTo == nil then
        return ADGraphManager:getPathTo(t, markerId)
    end
    return ADGraphManager:pathFromTo(best.id, markerId)
end

-- la moissonneuse est déjà garée en face de l'entrée, le nez vers le champ
local function inPlace(plan, combine)
    local a, q, _, cosField = poseOf(plan, combine)
    return math.abs(a) <= ADHeaderFlow.GATE_PLACE_ALONG and q <= ADHeaderFlow.GATE_PLACE_MAX
        and q - plan.rig.dj >= plan.rig.tw / 2 - plan.offset + ADHeaderFlow.GATE_PASS
        and cosField >= math.cos(math.rad(ADHeaderFlow.GATE_POSE_ANGLE))
end

-- le bord de la route côté champ, là où le tracteur et la remorque s'arrêtent décalés : libre ?
local function vergeFree(site, rig, shift, ahead)
    local side = -(rig.tw / 2 + shift + ADHeaderFlow.GATE_VERGE)
    local a = -rig.tl - 2
    while a <= ahead do
        local x, z = world(site, a, side)
        local h = groundY(x, z)
        local cx, cz = world(site, a, 0)
        if hasCrop(x, z) or isWater(x, z, h) or math.abs(h - groundY(cx, cz)) > ADHeaderFlow.MAX_STEP_RISE then
            return false
        end
        a = a + 2
    end
    return true
end

-- plan de la manœuvre, fait au départ de la moissonneuse ; nil, raison
function ADHeaderFlow.gatePlan(job)
    local t, combine, header = job.tractor, job.combine, job.header
    local marker = ADGraphManager:getMapMarkerById(job.fieldId)
    if marker == nil or marker.id == nil then
        return nil, "pas de point du champ"
    end
    if not ADHeaderFlow.ENTRY or ADHeaderFlow.entryCorridor == nil or ADHeaderFlow.roadSideFree == nil then
        return nil, "entrée directe dans le champ coupée"
    end
    local rig, why = gateRig(job)
    if rig == nil then
        return nil, why
    end
    -- 1) la route du tracteur passe devant l'entrée
    local route = tractorRoute(job, marker.id)
    if route == nil or #route < 4 then
        return nil, "route du tracteur inconnue"
    end
    local plan
    plan, why = ADHeaderFlow.gateSite(route, 1)
    if plan == nil then
        return nil, why
    end
    plan.rig = rig
    plan.tractorLength = routeLength(route, 1)
    -- 2) par où passe le tracteur : remorque dans le sens de la route, le cadre regarde l'autre côté (pas le champ)
    local lx, lz = plan.rz, -plan.rx
    local fx, fz = unit(rig.fdx * lx + rig.fdz * plan.rx, rig.fdx * lz + rig.fdz * plan.rz)
    if fx == nil or fx * plan.nx + fz * plan.nz < math.cos(math.rad(ADHeaderFlow.GATE_FACE)) then
        return nil, "le cadre de la barre regarderait le champ : il faudrait arriver par l'autre bout de la route"
    end
    -- 3) la route continue tout droit après l'entrée : la place du tracteur arrêté
    local ahead = rig.tl / 2 - rig.hz + 5 -- m du cadre au point suivi du tracteur, à peu près (remorque pas encore attelée)
    local beyond = roadBeyond(plan, route)
    local need = ahead + rig.tf + 2
    -- 4) décalage vers le champ, où la moissonneuse attend
    plan.offset = (ADHeaderFlow.GATE_OFFSET > 0 and vergeFree(plan, rig, ADHeaderFlow.GATE_OFFSET, ahead + rig.tf)) and ADHeaderFlow.GATE_OFFSET or 0
    plan.frameQ = math.abs(rig.hx) - plan.offset
    plan.depth = rig.dj + math.max(plan.frameQ + ADHeaderFlow.GATE_GAP, rig.tw / 2 - plan.offset + ADHeaderFlow.GATE_PASS + 0.5)
    plan.rho = rig.rc * ADHeaderFlow.GATE_RADIUS
    plan.hold = plan.rho + ADHeaderFlow.GATE_PAST + rig.cl / 2 + ADHeaderFlow.GATE_HOLD_GAP + rig.tf
    -- 5) le champ droit devant le cadre, le couloir praticable sur la largeur de la barre
    local frameX, frameZ = world(plan, 0, plan.frameQ)
    local corridor
    corridor, why = ADHeaderFlow.entryCorridor(t, job, header, frameX, frameZ, -plan.nx, -plan.nz, 0, ADHeaderFlow.ENTRY_RANGE,
        ADHeaderFlow.PREDICT_MARGIN, false)
    if corridor == nil then
        return nil, string.format("pas d'entrée directe depuis la route (%s)", tostring(why))
    end
    -- 6) en face de l'entrée : là où la moissonneuse attend et recule avec la barre
    local ok
    ok, why = ADHeaderFlow.roadSideFree(t, job, { x = frameX, y = groundY(frameX, frameZ), z = frameZ, dirX = plan.nx, dirZ = plan.nz }, true)
    if not ok then
        return nil, string.format("en face de l'entrée, pas la place de la moissonneuse (%s)", tostring(why))
    end
    -- 7) la moissonneuse : déjà en face, ou sa route passe par là et elle a la place de se ranger
    if inPlace(plan, combine) then
        plan.inPlace = true
    else
        local own = ADGraphManager:getPathTo(combine, marker.id)
        local k, sigma = nil, nil
        if own ~= nil and #own >= 2 then
            k, sigma = roadIndex(plan, own, 1)
        end
        if k == nil then
            return nil, "la moissonneuse n'arrive pas par la route qui passe devant l'entrée"
        end
        local _, q0 = coords(plan, own[k].x, own[k].z)
        local points = ADHeaderFlow.gateBackPath(plan, sigma * (plan.rho + ADHeaderFlow.GATE_PAST), q0, sigma)
        ok, why = ADHeaderFlow.gateGround(t, plan, points)
        if not ok then
            return nil, string.format("en face de l'entrée, pas la place de se ranger en marche arrière (%s)", tostring(why))
        end
        if sigma > 0 then
            need = math.max(need, plan.rho + ADHeaderFlow.GATE_PAST + rig.cl / 2 + 1)
        end
        plan.sigma = sigma
        plan.ownLength = routeLength(own, 1)
    end
    if beyond < need then
        return nil, string.format("la route ne continue pas assez loin après l'entrée (%.0f m, il en faut %.0f)", beyond, need)
    end
    plan.beyond = beyond
    return plan
end
fpp.roadIndex = roadIndex -- [morceau]
