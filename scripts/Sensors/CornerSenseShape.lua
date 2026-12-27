-- [morceau] Shape : forme de la machine et relevé des points. Suite de CornerSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.CornerSense -- [morceau]
local K, log, nameOf, firstNode, isTrigger = fpp.K, fpp.log, fpp.nameOf, fpp.firstNode, fpp.isTrigger -- [morceau]
local sqrt, abs, floor, ceil, max, min = math.sqrt, math.abs, math.floor, math.ceil, math.max, math.min -- [morceau]

local function terrainAt(x, z)
    local mission = g_currentMission
    if mission ~= nil and mission.terrainRootNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        return getTerrainHeightAtWorldPos(mission.terrainRootNode, x, 0, z)
    end
    return 0
end

local function ownMask()
    return CollisionFlag ~= nil and CollisionFlag.VEHICLE or 4294967295
end

-- ce qui est touché appartient-il à la machine suivie ? (son véhicule, ou une collision accrochée sous un de ses éléments)
local function ofFollowed(st, id, object)
    local machine = st.follow
    if object ~= nil then
        if object == machine then
            return true
        end
        if object.getRootVehicle ~= nil then
            local ok, top = pcall(object.getRootVehicle, object)
            if ok and top == machine then
                return true
            end
        end
    end
    local known = st.followKnown[id]
    if known ~= nil then
        return known
    end
    local node, found = id, false
    for _ = 1, K.FOLLOW_UP do
        if node == nil or node == 0 then
            break
        end
        if st.followNodes[node] then
            found = true
            break
        end
        node = getParent(node)
    end
    st.followKnown[id] = found
    return found
end

local function castOwn(st, body, x, y, z, dx, dy, dz, length)
    local ray = K.ray
    ray.st, ray.body, ray.best = st, body, nil
    st.rays = st.rays + 1
    raycastAll(x, y, z, dx, dy, dz, length, "onOwn", ray, ownMask())
    return ray.best
end

-- ce qui compte comme un objet à ne pas toucher : nom, type (« fixe » / « engin »), véhicule
function K.obstacle(st, id, shapeId)
    if id == st.terrain or K.nodeBody(st, id) ~= nil then
        return nil
    end
    if shapeId ~= nil and shapeId ~= id and isTrigger(shapeId) then
        return nil
    end
    local mission = g_currentMission
    local object = mission ~= nil and mission.getNodeObject ~= nil and mission:getNodeObject(id) or nil
    if object == nil and getParent ~= nil then
        local parent = getParent(id)
        if parent ~= nil and parent ~= 0 and mission ~= nil and mission.getNodeObject ~= nil then
            object = mission:getNodeObject(parent)
        end
    end
    if st.follow ~= nil and ofFollowed(st, id, object) then
        return nil
    end
    local sense = FPClearSense
    if sense ~= nil and sense.test ~= nil then
        -- même tri que le capteur de dégagement
        local keep = sense.own
        sense.own = st.root
        local ok, skip = pcall(sense.test, id)
        sense.own = keep
        if ok then
            if skip ~= false then
                return nil
            end
            return tostring(sense.hitName or "?"), tostring(sense.hitKind or "fixe"), object
        end
    end
    if isTrigger(id) then
        return nil
    end
    if object ~= nil and object.getRootVehicle ~= nil then
        local ok, other = pcall(object.getRootVehicle, object)
        if ok and other == st.root then
            return nil
        end
        return nameOf(object), "engin", object
    end
    local okName, name = pcall(getName, id)
    return okName and tostring(name) or "?", "fixe", nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Mesure d'un élément sur sa propre carrosserie
-- ------------------------------------------------------------------------------------------------------------
-- profil d'une face : pour chaque colonne (en travers) et chaque hauteur, où commence la carrosserie
local function profile(st, body, zFrom, dir, length)
    local face = { z = {} }
    local dx, dy, dz = localDirectionToWorld(body.node, 0, 0, dir)
    for i, x in ipairs(body.xs) do
        local column, top = {}, 0
        for j, h in ipairs(body.hs) do
            local wx, wy, wz = localToWorld(body.node, x, body.g + h, zFrom)
            local d = castOwn(st, body, wx, wy, wz, dx, dy, dz, length)
            if d ~= nil then
                column[j] = zFrom + dir * d
                top = j
            end
        end
        -- sous une partie en surplomb (roues, châssis) : comptée à l'aplomb de ce qui est au-dessus ;
        -- au-dessus de la plus haute partie de la colonne : rien
        for j = top - 1, 1, -1 do
            if column[j] == nil then
                column[j] = column[j + 1]
            end
        end
        column.top = top
        face.z[i] = column
    end
    return face
end

-- le plus avancé (sens +1) ou le plus reculé (sens -1) d'une colonne ; nil : colonne vide
local function columnEnd(column, sense)
    local best = nil
    for j = 1, column.top do
        local z = column[j]
        if z ~= nil and (best == nil or (z - best) * sense > 0) then
            best = z
        end
    end
    return best
end

local function pointName(i, count, forwards)
    local face = forwards and "avant" or "arrière"
    if i == 1 then
        return "angle " .. face .. " droit"
    elseif i == count then
        return "angle " .. face .. " gauche"
    end
    return "face " .. face
end

-- plaques d'une face : pour chaque colonne, les hauteurs voisines où la carrosserie commence au même endroit.
-- Chaque plaque : sa largeur (x0 à x1), sa hauteur au-dessus du sol (y0 à y1), où elle commence (z)
local function buildPads(body, face, sense)
    local pads = {}
    local count, heights = #body.xs, #body.hs
    for i = 1, count do
        local column = face.z[i]
        local x0 = i == 1 and (body.xR - K.SIDE) or (body.xs[i - 1] + body.xs[i]) / 2
        local x1 = i == count and (body.xL + K.SIDE) or (body.xs[i] + body.xs[i + 1]) / 2
        if body.pulls then
            -- bord du capot entre deux colonnes : chaque plaque déborde de SIDE
            x0, x1 = max(body.xR - K.SIDE, x0 - K.SIDE), min(body.xL + K.SIDE, x1 + K.SIDE)
        end
        local j = 1
        while j <= column.top do
            local z, last = column[j], j
            while last < column.top and abs(column[last + 1] - column[last]) <= K.BAND do
                last = last + 1
                if (column[last] - z) * sense > 0 then
                    z = column[last]
                end
            end
            local y0 = j == 1 and min(K.H_LOW, body.hs[1]) or (body.hs[j - 1] + body.hs[j]) / 2
            local y1 = last == heights and body.top or (body.hs[last] + body.hs[last + 1]) / 2
            pads[#pads + 1] = { x0 = x0, x1 = x1, y0 = y0, y1 = y1, z = z, point = pointName(i, count, sense > 0) }
            face.x0, face.x1 = face.x0 ~= nil and min(face.x0, x0) or x0, face.x1 ~= nil and max(face.x1, x1) or x1
            face.y0, face.y1 = face.y0 ~= nil and min(face.y0, y0) or y0, face.y1 ~= nil and max(face.y1, y1) or y1
            if face.lead == nil or (z - face.lead) * sense > 0 then
                face.lead = z
            end
            if face.trail == nil or (z - face.trail) * sense < 0 then
                face.trail = z
            end
            j = last + 1
        end
    end
    face.pads = pads
end

-- roues du tracteur (les rayons ne les voient pas) : chacune ajoute ce qui dépasse la carrosserie à la face avant et à
-- la face arrière ; body.wheels : leur emprise { xL, xR, zF, zB, top } ; nil sans roue lisible
local function addWheels(body)
    local spec = body.vehicle.spec_wheels
    if spec == nil or type(spec.wheels) ~= "table" then
        return
    end
    local all = nil
    for _, wheel in ipairs(spec.wheels) do
        local physics = wheel.physics
        if type(physics) == "table" and wheel.node ~= nil and physics.positionX ~= nil and physics.positionZ ~= nil
            and type(physics.radius) == "number" and physics.radius > 0.2 then
            local x, _, z = localToLocal(wheel.node, body.node, physics.positionX, physics.positionY or 0, physics.positionZ)
            local half, r = (tonumber(physics.width) or K.WHEEL_WIDTH) / 2, physics.radius
            local left = x >= 0
            local outer = left and x + half or x - half
            local high = min(2 * r, body.top)
            all = all or { xL = outer, xR = outer, zF = z + r, zB = z - r, top = high }
            all.xL, all.xR = max(all.xL, x + half), min(all.xR, x - half)
            all.zF, all.zB, all.top = max(all.zF, z + r), min(all.zB, z - r), max(all.top, high)
            local x0, x1 = body.xL, outer + K.SIDE
            if not left then
                x0, x1 = outer - K.SIDE, body.xR
            end
            if x1 - x0 > K.SIDE + 0.01 and high > K.H_LOW + 0.1 then
                local name = left and "roue gauche" or "roue droite"
                for sense, face in pairs({ [1] = body.front, [-1] = body.rear }) do
                    local lead = z + sense * r
                    face.pads[#face.pads + 1] = { x0 = x0, x1 = x1, y0 = K.H_LOW, y1 = high, z = lead, point = name, wheel = true }
                    face.x0, face.x1 = min(face.x0 or x0, x0), max(face.x1 or x1, x1)
                    face.y0, face.y1 = min(face.y0 or K.H_LOW, K.H_LOW), max(face.y1 or high, high)
                    if face.lead == nil or (lead - face.lead) * sense > 0 then
                        face.lead = lead
                    end
                    if face.trail == nil or (lead - face.trail) * sense < 0 then
                        face.trail = lead
                    end
                end
            end
        end
    end
    body.wheels = all
end

-- place de l'élément, en une ou plusieurs boîtes { xL, xR, zf, zb, y1 } : regardée en virage, et dessinée
local function buildRolls(body)
    local c = body.corners
    local zf, zb = max(c.FL[2], c.FR[2]), min(c.RL[2], c.RR[2])
    body.rolls = { { xL = body.xL, xR = body.xR, zf = zf, zb = zb, y1 = body.top } }
    if not body.tractor then
        return
    end
    -- capot : les colonnes de la face avant qui dépassent les ailes
    local x0, x1, y1 = nil, nil, 0
    for _, pad in ipairs(body.front.pads) do
        if pad.z > zf + K.NOSE and not pad.wheel then
            x0, x1 = x0 ~= nil and min(x0, pad.x0) or pad.x0, x1 ~= nil and max(x1, pad.x1) or pad.x1
            y1 = max(y1, pad.y1)
        end
    end
    if x0 ~= nil and body.zF - zf > 0.2 then
        body.rolls[#body.rolls + 1] = { xL = min(x1, body.xL), xR = max(x0, body.xR), zf = body.zF, zb = zf, y1 = y1 }
    end
    local w = body.wheels
    if w ~= nil and w.xL - w.xR > body.xL - body.xR + 0.02 then
        body.rolls[#body.rolls + 1] = { xL = w.xL, xR = w.xR, zf = w.zF, zb = w.zB, y1 = w.top }
    end
end

function K.measure(st, body)
    local node, vehicle = body.node, body.vehicle
    local size = type(vehicle.size) == "table" and vehicle.size or {}
    local width, length = tonumber(size.width) or 3, tonumber(size.length) or 6
    local height = tonumber(size.height) or 4
    if height < 1 or height > 6 then
        height = 4
    end
    body.done = true
    body.sheetWidth, body.sheetLength = width, length
    -- où chercher : la boîte de la fiche du jeu, vue depuis cet élément
    local first = firstNode(vehicle)
    local sx, sy, sz = localToWorld(first, tonumber(size.widthOffset) or 0, 0, tonumber(size.lengthOffset) or 0)
    local cx, _, cz = worldToLocal(node, sx, sy, sz)
    local hw, hl = width / 2 + K.WIN_SIDE, length / 2 + K.WIN_END
    local ox, oy, oz = getWorldTranslation(node)
    local g = terrainAt(ox, oz) - oy -- le sol, dans le repère de l'élément
    body.g = g
    local raysBefore = st.rays
    -- 1. par le dessus : emprise et hauteurs
    local reach = height + 1.5
    local dx, dy, dz = localDirectionToWorld(node, 0, -1, 0)
    local cols, rows = max(2, floor(2 * hw / K.COL + 0.5)), max(2, floor(2 * hl / K.ROW + 0.5))
    local xMin, xMax, zMin, zMax, top = nil, nil, nil, nil, nil
    local rowTop, rowZ = {}, {}
    for r = 0, rows do
        local z = cz - hl + r * (2 * hl / rows)
        for c = 0, cols do
            local x = cx - hw + c * (2 * hw / cols)
            local wx, wy, wz = localToWorld(node, x, g + reach, z)
            local d = castOwn(st, body, wx, wy, wz, dx, dy, dz, reach - K.LOW_CUT)
            if d ~= nil then
                local h = reach - d
                xMin, xMax = xMin ~= nil and min(xMin, x) or x, xMax ~= nil and max(xMax, x) or x
                zMin, zMax = zMin ~= nil and min(zMin, z) or z, zMax ~= nil and max(zMax, z) or z
                top = top ~= nil and max(top, h) or h
                if rowTop[r] == nil then
                    rowZ[#rowZ + 1] = r
                    rowTop[r] = h
                else
                    rowTop[r] = max(rowTop[r], h)
                end
            end
        end
    end
    if top == nil then
        body.ok = false
        return false
    end
    -- 2. bords gauche et droit, au centimètre : rayons en travers sur cinq coupes
    local xL, xR = nil, nil
    local lx, ly, lz = localDirectionToWorld(node, -1, 0, 0)
    local span = (xMax - xMin) + 1.0
    local picks = min(5, #rowZ)
    for k = 1, picks do
        local r = rowZ[max(1, min(#rowZ, floor((k - 0.5) * #rowZ / picks) + 1))]
        local z = cz - hl + r * (2 * hl / rows)
        local hTop = rowTop[r]
        for _, h in ipairs({ hTop * 0.3, hTop * 0.5, hTop * 0.75, hTop - 0.08 }) do
            if h >= K.LOW_CUT then
                local wx, wy, wz = localToWorld(node, xMax + 0.5, g + h, z)
                local d = castOwn(st, body, wx, wy, wz, lx, ly, lz, span)
                if d ~= nil and (xL == nil or xMax + 0.5 - d > xL) then
                    xL = xMax + 0.5 - d
                end
                wx, wy, wz = localToWorld(node, xMin - 0.5, g + h, z)
                d = castOwn(st, body, wx, wy, wz, -lx, -ly, -lz, span)
                if d ~= nil and (xR == nil or xMin - 0.5 + d < xR) then
                    xR = xMin - 0.5 + d
                end
            end
        end
    end
    xL, xR = xL or (xMax + K.COL / 2), xR or (xMin - K.COL / 2)
    if xL - xR < 0.3 then
        body.ok = false
        return false
    end
    body.xL, body.xR, body.top = xL, xR, top
    -- 3. profils avant et arrière
    local across = xL - xR - 2 * K.EDGE_IN
    local nx = max(2, min(body.pulls and K.PULL_MAX or K.FACE_MAX, ceil(across / (body.pulls and K.PULL_STEP or K.FACE_STEP)) + 1))
    body.xs = {}
    for i = 1, nx do
        body.xs[i] = xR + K.EDGE_IN + (i - 1) * across / (nx - 1)
    end
    body.hs = {}
    local high = top - K.TOP_IN
    if high <= K.H_LOW + 0.2 then
        body.hs[1] = max(K.LOW_CUT, high)
    else
        local nh = max(2, min(K.H_MAX, ceil((high - K.H_LOW) / K.H_STEP) + 1))
        for j = 1, nh do
            body.hs[j] = K.H_LOW + (j - 1) * (high - K.H_LOW) / (nh - 1)
        end
    end
    local run = (zMax - zMin) + 2.0
    body.front = profile(st, body, zMax + 1.0, -1, run)
    body.rear = profile(st, body, zMin - 1.0, 1, run)
    buildPads(body, body.front, 1)
    buildPads(body, body.rear, -1)
    -- 4. les quatre angles : { en travers, en long } dans le repère de l'élément
    local zF, zB = zMax + K.ROW / 2, zMin - K.ROW / 2
    local fl, fr = columnEnd(body.front.z[nx], 1), columnEnd(body.front.z[1], 1)
    local rl, rr = columnEnd(body.rear.z[nx], -1), columnEnd(body.rear.z[1], -1)
    body.corners = { FL = { xL, fl or zF }, FR = { xR, fr or zF }, RL = { xL, rl or zB }, RR = { xR, rr or zB } }
    body.zF, body.zB = max(fl or zF, fr or zF), min(rl or zB, rr or zB)
    for i = 1, nx do
        local f, b = columnEnd(body.front.z[i], 1), columnEnd(body.rear.z[i], -1)
        if f ~= nil and f > body.zF then
            body.zF = f
        end
        if b ~= nil and b < body.zB then
            body.zB = b
        end
    end
    local pads = #body.front.pads
    if body.tractor and body.index == 1 then
        addWheels(body)
    end
    buildRolls(body)
    body.ok = true
    if body.wheels ~= nil then
        log("%s : roues de %s : %.2f m de large, %.2f m de haut au plus, %s", nameOf(st.root), body.name, body.wheels.xL - body.wheels.xR,
            body.wheels.top, #body.front.pads > pads and "plus larges que la carrosserie : comptées" or "dans la largeur de la carrosserie")
    end
    log("%s : %s mesuré sur sa carrosserie : %.2f m de large (fiche du jeu %.2f), %.2f m de long (fiche %.2f), %.2f m de haut ; angles avant à %.2f m (gauche) et %.2f m (droit) de son origine, angles arrière à %.2f m et %.2f m ; %d plaques à l'avant, %d à l'arrière, %d rayons de mesure",
        nameOf(st.root), body.name, xL - xR, width, body.zF - body.zB, length, top, body.corners.FL[2], body.corners.FR[2],
        -body.corners.RL[2], -body.corners.RR[2], #body.front.pads, #body.rear.pads, st.rays - raysBefore)
    return true
end

-- un élément de plus par appel ; true : tout l'ensemble est mesuré
function K.measureStep(st)
    if st.ready then
        return true
    end
    if raycastAll == nil then
        return false
    end
    for _, body in ipairs(st.bodies) do
        if not body.done then
            if not K.measure(st, body) then
                log("%s : %s pas mesuré (aucun rayon ne touche sa carrosserie) : pas de capteur d'angle sur cet élément", nameOf(st.root), body.name)
            end
            return false
        end
    end
    st.ready = true
    return true
end
