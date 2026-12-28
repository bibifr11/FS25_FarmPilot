-- ============================================================================================================
-- FarmPilot : AutonomousHeaderFieldAxis.lua
-- Remorque porte-barre posée dans le champ à récolter (aucune place ailleurs) : quel sol, et où la mettre. 27/12/2026
--
-- Avant (1.8.6.2, champ 58, 21h27) : barre à 20 m du bord et à 14 m de l'axe du chemin. Le sol juste devant le
-- chemin n'avait pas le numéro du champ : toutes ses places étaient refusées (« cadre pas face au champ »).
--
-- Règles :
-- - sol du champ = tout le sol d'un seul tenant lu par le plan (FPFieldGround.zones, contour), quel que soit le
--   numéro que le jeu donne à chaque morceau ; zone pas encore lue : numéros seulement, comme avant ;
-- - d'abord en face du chemin : le cadre dans l'axe de l'arrivée de la route, la moissonneuse vient tout droit ;
--   elle n'a pas de quart de tour à faire, la remorque est au plus près du bord. Sinon les autres places, comme avant ;
-- - le tracteur quitte la route assez tôt pour arriver dans le sens de cette place sans boucler dans la culture.
--
-- Appelé par : AutonomousHeaderEntry.lua (isTargetField, isOtherField), AutonomousHeaderYardSpots.lua
-- (findYardSpots), AutonomousHeaderYardField.lua (fieldOnRoute). FIELD_AXIS = false : places comme avant.
-- ============================================================================================================
ADHeaderFlow.FIELD_AXIS = true
ADHeaderFlow.FIELD_AXIS_ANGLE = 15   -- ° au plus entre le cadre et l'arrivée de la route
ADHeaderFlow.FIELD_AXIS_SIDE = 2.5   -- m au plus entre le cadre et l'axe de la route
ADHeaderFlow.FIELD_AXIS_FAR = 30     -- m au plus entre le bout de la route et le cadre
ADHeaderFlow.FIELD_AXIS_FIRST = 1000 -- score retiré : ces places passent avant toutes les autres
ADHeaderFlow.FIELD_AXIS_BACK = 60    -- m de route remontés au plus pour partir vers la place
ADHeaderFlow.FIELD_AXIS_TURN = 150   -- ° de virage au plus (somme) entre la route et la ligne droite de pose

local log = ADHeaderFlow.log

-- ------------------------------------------------------------------------------------------------------------
-- Sol du champ à récolter
-- ------------------------------------------------------------------------------------------------------------
-- cadre du contour, gardé tant que le contour est le même
local boxes = setmetatable({}, { __mode = "k" })
local function boxOf(poly)
    local b = boxes[poly]
    if b == nil then
        b = { minX = math.huge, maxX = -math.huge, minZ = math.huge, maxZ = -math.huge }
        for _, p in ipairs(poly) do
            b.minX, b.maxX = math.min(b.minX, p.x), math.max(b.maxX, p.x)
            b.minZ, b.maxZ = math.min(b.minZ, p.z), math.max(b.maxZ, p.z)
        end
        boxes[poly] = b
    end
    return b
end

local function inside(poly, x, z)
    local b = boxOf(poly)
    if x < b.minX or x > b.maxX or z < b.minZ or z > b.maxZ then
        return false
    end
    local c, j = false, #poly
    for i = 1, #poly do
        local p, q = poly[i], poly[j]
        if ((p.z > z) ~= (q.z > z)) and (x < (q.x - p.x) * (z - p.z) / (q.z - p.z) + p.x) then
            c = not c
        end
        j = i
    end
    return c
end

-- zone du champ n, cherchée une fois par seconde au plus (appelé pour des milliers de points)
local zoneCache, zoneAt = {}, -math.huge
local function zoneOf(FG, n)
    local now = g_time or 0
    if now - zoneAt >= 1000 or now < zoneAt then
        zoneCache, zoneAt = {}, now
    end
    if zoneCache[n] == nil then
        local field = FG.fieldById(n)
        zoneCache[n] = field ~= nil and FG.zones[field] or false
    end
    return zoneCache[n] or nil
end

-- (x, z), déjà sur de la terre de champ, est dans le contour du sol d'un des champs numbers
function ADHeaderFlow.onTargetGround(numbers, x, z)
    local FG = FPFieldGround
    if FG == nil or FG.zones == nil or FG.fieldById == nil then
        return false
    end
    for _, n in ipairs(numbers) do
        local zone = zoneOf(FG, n)
        if zone ~= nil and not zone.failed and zone.boundary ~= nil and #zone.boundary >= 3 and inside(zone.boundary, x, z) then
            return true
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- En face du chemin
-- ------------------------------------------------------------------------------------------------------------
-- cadre (pose) dans l'axe de l'arrivée de la route (job.fieldAxis) : score, le plus petit d'abord ; nil : non
function ADHeaderFlow.fieldAxisScore(job, pose)
    local a = job ~= nil and job.fieldAxis or nil
    if not ADHeaderFlow.FIELD_AXIS or a == nil or pose == nil or pose.dirX == nil then
        return nil
    end
    local cos = pose.dirX * a.dx + pose.dirZ * a.dz
    if cos < math.cos(math.rad(ADHeaderFlow.FIELD_AXIS_ANGLE)) then
        return nil
    end
    local rx, rz = pose.x - a.x, pose.z - a.z
    local along = rx * a.dx + rz * a.dz
    local side = math.abs(rx * a.dz - rz * a.dx)
    -- la moissonneuse tient entre le bout de la route et la barre
    if side > ADHeaderFlow.FIELD_AXIS_SIDE or along > ADHeaderFlow.FIELD_AXIS_FAR
        or along < ADHeaderFlow.fieldFrontDistance(job.combine) then
        return nil
    end
    return along + side + (1 - cos) * 50 - ADHeaderFlow.FIELD_AXIS_FIRST
end

-- somme des virages (°) du plus simple trajet de rayon r : départ (px, pz) sens (hx, hz), arrivée (qx, qz) sens (dx, dz)
local function turning(px, pz, hx, hz, qx, qz, dx, dz, r)
    local best = math.huge
    local full = 2 * math.pi
    local h, e = math.atan2(hz, hx), math.atan2(dz, dx)
    for _, s in ipairs({ 1, -1 }) do
        for _, k in ipairs({ 1, -1 }) do
            -- centres des deux virages, puis la tangente qui les relie
            local ax, az = px - hz * r * s, pz + hx * r * s
            local bx, bz = qx - dz * r * k, qz + dx * r * k
            local vx, vz = bx - ax, bz - az
            local l = math.sqrt(vx * vx + vz * vz)
            local tangent = nil
            if s == k then
                tangent = l > 0.01 and math.atan2(vz, vx) or h
            elseif l >= 2 * r then
                tangent = math.atan2(vz, vx) + s * math.asin(2 * r / l)
            end
            if tangent ~= nil then
                local t1 = (s * (tangent - h)) % full
                local t2 = (k * (e - tangent)) % full
                -- (presque un tour complet : zéro à l'arrondi près)
                t1 = t1 > full - 0.01 and 0 or t1
                t2 = t2 > full - 0.01 and 0 or t2
                best = math.min(best, math.deg(t1 + t2))
            end
        end
    end
    return best
end
ADHeaderFlow.fieldAxisTurning = turning

-- route coupée au dernier point d'où le tracteur rejoint la ligne droite de pose sans boucler ; rend les m coupés,
-- nil : aucun point (coupée comme avant)
function ADHeaderFlow.fieldAxisCut(t, wayPoints, current, spot)
    local n = #wayPoints
    local minIndex = math.max(2, (current or 1) + ADHeaderFlow.MIN_AHEAD)
    local r = 7
    if AutoDrive.getDriverRadius ~= nil then
        local ok, v = FarmPilotCall(AutoDrive.getDriverRadius, t, true)
        if ok and type(v) == "number" and v > 0 then
            r = v
        end
    end
    local straight = (ADHeaderFlow.FIELD_STRAIGHT or {})[2] or 14
    local qx, qz = spot.x - spot.dirX * straight, spot.z - spot.dirZ * straight
    local back = 0
    for i = n, minIndex, -1 do
        local p, q = wayPoints[i - 1], wayPoints[i]
        local hx, hz = q.x - p.x, q.z - p.z
        local l = math.sqrt(hx * hx + hz * hz)
        if l > 0.01 then
            local turn = turning(q.x, q.z, hx / l, hz / l, qx, qz, spot.dirX, spot.dirZ, r)
            if turn <= ADHeaderFlow.FIELD_AXIS_TURN then
                for k = n, i + 1, -1 do
                    wayPoints[k] = nil
                end
                log("place en face du chemin : le tracteur quitte la route %.0f m avant le bout, en (%.0f, %.0f), %.0f° de virage, rayon %.1f m",
                    back, q.x, q.z, turn, r)
                return back
            end
        end
        back = back + l
        if back > ADHeaderFlow.FIELD_AXIS_BACK then
            break
        end
    end
    log("place en face du chemin : aucun départ sans boucle sur %.0f m de route, rayon %.1f m", back, r)
    return nil
end
