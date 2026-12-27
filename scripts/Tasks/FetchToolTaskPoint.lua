-- [morceau] Point : point d'attelage, couloir et distance. Suite de FetchToolTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADFetchToolTask = nil end -- [morceau]
local fpp = FarmPilotParts.FetchToolTask -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Points d'attelage, place devant l'outil
-- ------------------------------------------------------------------------------------------------------------
-- attelage arrière du tracteur et point d'attelage de l'outil (positions monde) ; nil si l'outil ne va plus
function ADFetchToolTask:getJoints()
    local _, joint, _, input = ADAutonomousManager.matchJoints(self.vehicle, self.tool, true)
    if joint == nil or joint.jointTransform == nil or input == nil then
        return nil
    end
    local ax, ay, az = getWorldTranslation(joint.jointTransform)
    local hitch = ADAutonomousManager.toolHitch(self.vehicle, self.tool)
    if hitch == nil then
        return nil
    end
    return { x = ax, y = ay, z = az }, hitch
end

-- point devant l'outil, dans son axe, où le tracteur se place avant de reculer
function ADFetchToolTask:getFrontPoint(hitch)
    local d, who, blocked, at = ADFetchToolTask.frontDistance(self.vehicle, self.tool, hitch)
    if who ~= nil and self.corridorLogged ~= who then
        self.corridorLogged = who
        local length = (self.vehicle.size ~= nil and self.vehicle.size.length) or 6
        if blocked then
            ADAutonomousManager.log("%s : couloir de marche arrière gêné par « %s » à %.1f m de l'attelage de « %s », pas la place de se mettre devant : placé comme avant (%.1f m)",
                tostring(self.vehicle.ad.stateModule:getName()), tostring(who), at or -1, ADAutonomousManager.toolLabel(self.tool), d)
        else
            ADAutonomousManager.log("%s : couloir de marche arrière : « %s » à %.1f m de l'attelage de « %s », tracteur placé plus près (%.1f m au lieu de %.1f m)",
                tostring(self.vehicle.ad.stateModule:getName()), tostring(who), at or -1, ADAutonomousManager.toolLabel(self.tool), d, length + ADFetchToolTask.FRONT_MARGIN)
        end
    end
    return { x = hitch.x + hitch.dirX * d, y = hitch.y, z = hitch.z + hitch.dirZ * d }
end

-- ------------------------------------------------------------------------------------------------------------
-- (15/11) Couloir de la marche arrière
-- ------------------------------------------------------------------------------------------------------------
-- le tracteur, l'outil et tout ce qui y est attelé : jamais un obstacle
local function ownTrain(vehicle, tool)
    local set = {}
    for _, root in ipairs({ vehicle, tool }) do
        if root ~= nil then
            set[root] = true
            local ok, list = FarmPilotCall(AutoDrive.getAllImplements, root, true)
            if ok and type(list) == "table" then
                for _, v in pairs(list) do
                    set[v] = true
                end
            end
        end
    end
    return set
end

-- partie d'un véhicule dans le couloir (axe de l'outil, de fromAlong à toAlong m devant son attelage, halfWidth m de
-- chaque côté) : la plus petite distance le long de l'axe, ou nil
function ADFetchToolTask.corridorAlong(v, hitch, fromAlong, toAlong, halfWidth)
    if v == nil or v.isDeleted == true or v.components == nil or v.components[1] == nil or v.components[1].node == nil
        or v.size == nil or v.size.length == nil or v.size.width == nil then
        return nil
    end
    local node = v.components[1].node
    local length, width = v.size.length, v.size.width
    local cx, _, cz = localToWorld(node, 0, 0, v.size.lengthOffset or 0)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local len = MathUtil.vector2Length(dx, dz)
    if len < 0.001 then
        return nil
    end
    dx, dz = dx / len, dz / len
    -- loin du couloir : pas lu
    local radius = 0.5 * math.sqrt(length * length + width * width)
    local u0 = (cx - hitch.x) * hitch.dirX + (cz - hitch.z) * hitch.dirZ
    local w0 = (cx - hitch.x) * hitch.dirZ - (cz - hitch.z) * hitch.dirX
    if u0 + radius < fromAlong or u0 - radius > toAlong or math.abs(w0) - radius > halfWidth then
        return nil
    end
    local nl = math.max(1, math.ceil(length / ADFetchToolTask.CORRIDOR_STEP))
    local nw = math.max(1, math.ceil(width / ADFetchToolTask.CORRIDOR_STEP))
    local best = nil
    for i = 0, nl do
        local a = -length / 2 + length * i / nl
        for j = 0, nw do
            local b = -width / 2 + width * j / nw
            local px, pz = cx + dx * a + dz * b, cz + dz * a - dx * b
            local u = (px - hitch.x) * hitch.dirX + (pz - hitch.z) * hitch.dirZ
            local w = (px - hitch.x) * hitch.dirZ - (pz - hitch.z) * hitch.dirX
            if u >= fromAlong and u <= toAlong and math.abs(w) <= halfWidth and (best == nil or u < best) then
                best = u
            end
        end
    end
    return best
end

-- distance de l'attelage de l'outil où se place le tracteur (son centre) avant de reculer, et ce qui gêne :
-- d, nom du véhicule dans le couloir (nil : couloir libre), couloir gêné (pas la place de se mettre plus près),
-- distance de ce véhicule le long de l'axe
function ADFetchToolTask.frontDistance(vehicle, tool, hitch)
    local length = (vehicle.size ~= nil and vehicle.size.length) or 6
    local width = (vehicle.size ~= nil and vehicle.size.width) or 3
    local d = length + ADFetchToolTask.FRONT_MARGIN
    local halfWidth = width / 2 + ADFetchToolTask.CORRIDOR_MARGIN
    local toAlong = d + length / 2 + ADFetchToolTask.CORRIDOR_FRONT_GAP
    local own = ownTrain(vehicle, tool)
    local nearest, who = nil, nil
    for _, v in pairs(AutoDrive.getAllVehicles ~= nil and AutoDrive.getAllVehicles() or {}) do
        if not own[v] then
            local ok, u = FarmPilotCall(ADFetchToolTask.corridorAlong, v, hitch, 0.5, toAlong, halfWidth)
            if ok and u ~= nil and (nearest == nil or u < nearest) then
                nearest, who = u, v
            end
        end
    end
    if nearest == nil then
        return d, nil, false, nil
    end
    local name = ADAutonomousManager.toolLabel ~= nil and ADAutonomousManager.toolLabel(who) or "?"
    local fit = nearest - length / 2 - ADFetchToolTask.CORRIDOR_FRONT_GAP
    if fit >= length / 2 + ADFetchToolTask.FRONT_MIN_REAR then
        return math.min(d, fit), name, false, nearest
    end
    return d, name, true, nearest
end

-- déjà devant l'outil, dans son axe, le nez à l'opposé : on recule tout de suite
function ADFetchToolTask.isReady(vehicle, hitch)
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local rx, _, rz = AutoDrive.localDirectionToWorld(vehicle, 0, 0, 1)
    local ox, oz = vx - hitch.x, vz - hitch.z
    local along = ox * hitch.dirX + oz * hitch.dirZ
    local lateral = math.abs(ox * hitch.dirZ - oz * hitch.dirX)
    local len = MathUtil.vector2Length(rx, rz)
    if len < 0.001 then
        return false
    end
    local cosA = (rx * hitch.dirX + rz * hitch.dirZ) / len
    return along > 0 and along <= ADFetchToolTask.READY_MAX and lateral <= ADFetchToolTask.READY_LATERAL
        and cosA >= math.cos(math.rad(ADFetchToolTask.READY_ANGLE))
end

function ADFetchToolTask:isReadyToReverse(hitch)
    return ADFetchToolTask.isReady(self.vehicle, hitch)
end

-- (10/11) méthodes reprises par l'attelage avant (FetchFrontToolTask.lua) : portée de la visée directe, sens du
-- tracteur au bout du chemin (ici le nez à l'opposé de l'outil)
function ADFetchToolTask:isReachableFrom(hitch, ax, az)
    return ADFetchToolTask.isReachable(self.vehicle, hitch, ax, az)
end

function ADFetchToolTask:pathHeading(hitch)
    return { x = hitch.dirX, z = hitch.dirZ }
end

-- (10/11) outil qui a bougé dans sa place : le point d'attelage de l'outil est derrière le tracteur, à portée d'une
-- marche arrière qui le vise directement (ax, az : attelage arrière du tracteur). Pas besoin d'être dans l'axe de l'outil.
function ADFetchToolTask.isReachable(vehicle, hitch, ax, az)
    local fx, _, fz = AutoDrive.localDirectionToWorld(vehicle, 0, 0, 1)
    local len = MathUtil.vector2Length(fx, fz)
    if len < 0.001 then
        return false
    end
    fx, fz = fx / len, fz / len
    local dx, dz = hitch.x - ax, hitch.z - az
    local distance = MathUtil.vector2Length(dx, dz)
    local behind = -(dx * fx + dz * fz)
    local side = math.abs(dx * fz - dz * fx)
    local cosA = fx * hitch.dirX + fz * hitch.dirZ
    return distance <= ADFetchToolTask.DIRECT_MAX and behind > -ADFetchToolTask.DIRECT_SIDE
        and side <= math.max(ADFetchToolTask.DIRECT_SIDE, distance * math.sin(math.rad(ADFetchToolTask.DIRECT_BEARING)))
        and cosA >= math.cos(math.rad(ADFetchToolTask.DIRECT_ANGLE))
end
fpp.ownTrain = ownTrain -- [morceau]
