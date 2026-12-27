-- [morceau] Box : mesure de la benne et ligne d'approche. Suite de RootHarvesterLane.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADRootLane = nil end -- [morceau]
local fpp = FarmPilotParts.RootHarvesterLane -- [morceau]
local log, vehicleName, now = fpp.log, fpp.vehicleName, fpp.now -- [morceau]

local function terrainAt(x, z)
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

-- ------------------------------------------------------------------------------------------------------------
-- La caisse : bords du volume de chargement, mesurés sur la remorque
-- ------------------------------------------------------------------------------------------------------------
-- élément de la remorque (component) qui porte le volume de chargement
local function bodyNodeOf(trailer, fillNode)
    local parts = {}
    for _, component in ipairs(trailer.components or {}) do
        parts[component.node] = true
    end
    local node, count = fillNode, 0
    while node ~= nil and node ~= 0 and count < 100 do
        if parts[node] then
            return node
        end
        node = getParent(node)
        count = count + 1
    end
    return trailer.components[1].node
end

function ADRootLane.measureBox(trailer, fillNode)
    local body = bodyNodeOf(trailer, fillNode)
    local fx, fy, fz = localToLocal(fillNode, body, 0, 0, 0)
    local dx, dy, dz = localDirectionToWorld(body, 0, -1, 0)
    local mask = CollisionFlag ~= nil and CollisionFlag.FILLABLE or 4294967295
    -- le même contrôle que le rayon de vidage du jeu (Dischargeable:raycastCallbackDischargeNode)
    local function want(actorId, shapeId)
        if trailer.getFillUnitIndexFromNode ~= nil then
            return (shapeId ~= nil and trailer:getFillUnitIndexFromNode(shapeId) ~= nil) or trailer:getFillUnitIndexFromNode(actorId) ~= nil
        end
        return ADRootArm.ownerOf(actorId) == trailer
    end
    local top = nil
    local function inside(x, z)
        local wx, wy, wz = localToWorld(body, x, fy + 4, z)
        local d, hx, hy, hz = ADRootArm.cast(wx, wy, wz, dx, dy, dz, 10, mask, want)
        if d == nil then
            return false
        end
        local _, ly = worldToLocal(body, hx, hy, hz)
        if top == nil or ly > top then
            top = ly
        end
        return true
    end
    -- distance du point (x0, z0) au bord, dans le sens dir (en travers, ou le long si alongZ)
    local function edge(x0, z0, dir, alongZ)
        local function at(s)
            if alongZ then
                return inside(x0, z0 + dir * s)
            end
            return inside(x0 + dir * s, z0)
        end
        local a, b = 0, ADRootLane.BOX_OUT
        local tries = 0
        while at(b) do
            a, b = b, b * 2
            tries = tries + 1
            if tries > 3 then
                return nil
            end
        end
        for _ = 1, ADRootLane.BOX_STEPS do
            local mid = (a + b) / 2
            if at(mid) then
                a = mid
            else
                b = mid
            end
        end
        return a
    end
    local x0, z0 = nil, nil
    for _, c in ipairs({ { fx, fz }, { 0, fz }, { fx, fz + 0.5 }, { fx, fz - 0.5 }, { 0, fz + 1 }, { 0, fz - 1 } }) do
        if inside(c[1], c[2]) then
            x0, z0 = c[1], c[2]
            break
        end
    end
    local left, right, front, back = nil, nil, nil, nil
    if x0 ~= nil then
        for _, dz0 in ipairs(ADRootLane.BOX_ROWS) do
            if dz0 == 0 or inside(x0, z0 + dz0) then
                local l, r = edge(x0, z0 + dz0, 1, false), edge(x0, z0 + dz0, -1, false)
                if l ~= nil and (left == nil or x0 + l < left) then
                    left = x0 + l
                end
                if r ~= nil and (right == nil or x0 - r > right) then
                    right = x0 - r
                end
            end
        end
        local f, b = edge(x0, z0, 1, true), edge(x0, z0, -1, true)
        front, back = f ~= nil and z0 + f or nil, b ~= nil and z0 - b or nil
    end
    local name = vehicleName(trailer)
    if left ~= nil and right ~= nil and left - right >= ADRootLane.BOX_MIN and left - right <= ADRootLane.BOX_MAX and left > 0.2 and right < -0.2 then
        front, back = front or (fz + 2), back or (fz - 2)
        log("%s : caisse mesurée : %.2f m de large (bord gauche à %.2f m de l'axe, bord droit à %.2f m), %.2f m de long, dessus à %.2f m",
            name, left - right, left, -right, front - back, top or fy)
        return { ok = true, body = body, left = left, right = right, front = front, back = back, top = top or fy }
    end
    local half = math.min(((trailer.size ~= nil and trailer.size.width) or 2.55) / 2, ADRootLane.BODY_HALF) - ADRootLane.WALL
    log("%s : caisse pas mesurée (%s) : demi-caisse comptée à %.2f m d'après la largeur de la remorque, remesure dans %d s", name,
        x0 == nil and "aucun rayon ne touche le volume de chargement" or string.format("bords lus à %s et %s m", tostring(left), tostring(right)),
        half, ADRootLane.BOX_RETRY / 1000)
    return { ok = false, body = body, left = half, right = -half, front = fz + 2, back = fz - 2, top = fy, retry = now() + ADRootLane.BOX_RETRY }
end

function ADRootLane.box(trailer, fillNode)
    local boxes = trailer.fpRootBoxes
    if boxes == nil then
        boxes = {}
        trailer.fpRootBoxes = boxes
    end
    local box = boxes[fillNode]
    if box == nil or (box.retry ~= nil and (now() >= box.retry or now() < box.retry - ADRootLane.BOX_RETRY)) then
        box = ADRootLane.measureBox(trailer, fillNode)
        boxes[fillNode] = box
    end
    return box
end

-- ------------------------------------------------------------------------------------------------------------
-- La voie : distance de l'axe de la machine à l'axe du tracteur de la benne
-- ------------------------------------------------------------------------------------------------------------
-- point où le rayon de vidage du jeu arrive à la hauteur du dessus de la caisse : x, y, z ; nil si pas lisible
function ADRootLane.rayLanding(combine, tip, box)
    local spec = combine.spec_dischargeable
    local entry = nil
    if spec ~= nil and spec.dischargeNodes ~= nil then
        for _, dischargeNode in pairs(spec.dischargeNodes) do
            if dischargeNode.node == tip then
                entry = dischargeNode
                break
            end
        end
    end
    local raycast = entry ~= nil and entry.raycast or nil
    if raycast == nil or raycast.node == nil then
        return nil
    end
    local x, y, z = getWorldTranslation(raycast.node)
    y = y + (raycast.yOffset or 0)
    local dx, dy, dz = 0, -1, 0
    if not raycast.useWorldNegYDirection then
        dx, dy, dz = localDirectionToWorld(raycast.node, 0, -1, 0)
    end
    if dy > -0.2 then
        return nil
    end
    -- dessus de la caisse : sa hauteur au-dessus du sol de la remorque, reportée sous le bras
    local bx, by, bz = localToWorld(box.body, 0, box.top, (box.front + box.back) / 2)
    local drop = y - (terrainAt(x, z) + (by - terrainAt(bx, bz)))
    if drop < 0 then
        drop = 0
    end
    local s = drop / -dy
    return x + dx * s, y + dy * s, z + dz * s
end

-- la voie de la benne de mode le long de sa machine ; nil : pas une arracheuse au travail, pas de caisse
function ADRootLane.lane(mode)
    local combine, vehicle = mode.combine, mode.vehicle
    if combine == nil or vehicle == nil or mode.targetFillUnit == nil or mode.targetFillNode == nil then
        return nil
    end
    if not ADRootHarvester.isRoot(combine) or not ADRootHarvester.isWorking(combine) then
        return nil
    end
    local loop = g_updateLoopIndex or 0
    local c = mode.fpRootLane
    if c ~= nil and c.loop == loop and c.combine == combine and c.fillNode == mode.targetFillNode then
        return c.ok and c or nil
    end
    c = { loop = loop, combine = combine, fillNode = mode.targetFillNode, ok = false }
    mode.fpRootLane = c
    local trailer = g_currentMission.nodeToObject[mode.targetFillNode]
    local tip = AutoDrive.getDischargeNode(combine)
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    if trailer == nil or trailer.components == nil or trailer.components[1] == nil or tip == nil or pipeRoot == nil then
        return nil
    end
    local tx, ty, tz = getWorldTranslation(tip)
    local lx = AutoDrive.worldToLocal(combine, tx, ty, tz, pipeRoot)
    local side = mode.pipeSide
    if side == nil or side == 0 then
        side = AutoDrive.sign(lx)
    end
    local tipX = side * lx
    if tipX < ADRootHarvester.READ_MIN_X then
        return nil -- bout du bras dans l'axe ou de l'autre côté : place d'origine
    end
    local box = ADRootLane.box(trailer, mode.targetFillNode)
    local edge = side < 0 and box.left or -box.right -- bord tourné vers la machine, depuis l'axe de la remorque
    -- bout du bras et point de chute du rayon de vidage, en travers de la machine
    local back = 0 -- [FP benne-bout-reel-du-bras] m entre le point de vidage et le bout réel du bras
    local function readArm()
        local x, y, z = getWorldTranslation(tip)
        local tipAt = side * AutoDrive.worldToLocal(combine, x, y, z, pipeRoot)
        back = ADRootArm ~= nil and ADRootArm.endBack ~= nil and ADRootArm.endBack(combine) or 0
        local rayAt = tipAt
        local rx, ry, rz = ADRootLane.rayLanding(combine, tip, box)
        if rx ~= nil then
            rayAt = side * AutoDrive.worldToLocal(combine, rx, ry, rz, pipeRoot)
        end
        return tipAt, rayAt
    end
    local rayX = nil
    tipX, rayX = readArm()
    local tipBack = back
    -- bras tenu plus haut pendant l'arrivée (RootHarvesterArm.lua) : la voie se règle sur le bras tel qu'il sera au
    -- vidage ; relu toutes les POSE_REFRESH ms
    local t = now()
    local pose = mode.fpRootPose
    if pose == nil or pose.combine ~= combine or pose.fillNode ~= mode.targetFillNode or t < pose.t or t - pose.t >= ADRootLane.POSE_REFRESH then
        pose = { combine = combine, fillNode = mode.targetFillNode, t = t }
        mode.fpRootPose = pose
        if ADRootArm ~= nil and ADRootArm.atPlacePose ~= nil then
            local ok, a, b = ADRootArm.atPlacePose(combine, readArm)
            if ok and a ~= nil and a >= ADRootHarvester.READ_MIN_X then
                pose.tip, pose.ray, pose.back = a, b or a, back
            end
        end
    end
    c.planned = pose.tip ~= nil
    if c.planned then
        tipX, rayX, tipBack = pose.tip, pose.ray, pose.back or 0
    end
    c.side, c.tip, c.ray, c.edge, c.box, c.trailer, c.back = side, tipX, rayX, edge, box, trailer, tipBack
    local endX = tipX - tipBack -- bout réel du bras
    c.L = math.min(endX, rayX) + edge - ADRootLane.INSIDE
    -- réglage de décalage, 0 = cette place. En plus : tant que le rayon de vidage du jeu reste à INSIDE du bord côté
    -- machine (reach : ce dont il tombe au-delà du bout du bras). En moins : NEAR_MAX au plus, tant que le rayon reste
    -- à FAR_IN du bord opposé (far) et l'attelage à NEAR_GAP du flanc de la machine (near). Un rayon qui tomberait
    -- au-delà du bord opposé même à 0 éloigne la benne de ce qu'il faut
    local reach = rayX - math.min(endX, rayX)
    local far = reach + ADRootLane.INSIDE - (box.left - box.right - ADRootLane.FAR_IN)
    local half = math.max(edge, ((vehicle.size ~= nil and vehicle.size.width) or 3) / 2, ((trailer.size ~= nil and trailer.size.width) or 2.55) / 2)
    local near = ((combine.size ~= nil and combine.size.width) or 3) / 2 + ADRootLane.NEAR_GAP + half - c.L
    c.asked = AutoDrive.getSetting("pipeOffset", vehicle) or 0
    c.least = math.max(0, far)
    c.counted = math.max(math.min(0, math.max(far, near, -ADRootLane.NEAR_MAX)), math.min(c.asked, reach))
    c.offset = math.max(far, c.counted)
    c.ok = true
    if vehicle.ad ~= nil then
        -- benne rapprochée : le bras passe au-dessus d'une bande plus large de la caisse (RootHarvesterArm.lua)
        vehicle.ad.fpRootLaneEdge = edge + math.min(0, math.max(-ADRootLane.NEAR_MAX, c.asked))
    end
    return c
end

-- ------------------------------------------------------------------------------------------------------------
-- Le trait d'alignement : le bord de la caisse côté machine, prolongé jusqu'au bout du bras
-- ------------------------------------------------------------------------------------------------------------
-- Une remorque qui n'a pas fini de se redresser arrive de travers : son bord passe à côté de l'endroit voulu alors
-- que le tracteur est bien sur sa voie. Lu à chaque image, benne en approche et machine arrêtée :
-- - now : où passe le trait, tel qu'il est, par rapport à l'endroit voulu sous le bras (m, positif : trop loin de la
--   machine) ;
-- - ends : où il passera à l'arrivée si le tracteur reste sur sa voie (il reste angle x exp(-reste / attelage)) ;
-- - shift : de combien décaler la voie pour qu'il passe où il faut (positif : au large). L'essieu reste où il est
--   quand le tracteur se décale : seule la part 1 - q du décalage arrive au bord de la caisse.
-- placeZ : avance de la place le long de la machine ; nil : rien à lire
function ADRootLane.line(mode, lane, placeZ)
    local combine, vehicle, box = mode.combine, mode.vehicle, lane.box
    local draw = ADRootLane.drawLength(vehicle, lane)
    local axle = lane.trailer.fpRootAxle
    if axle == nil or box.body ~= lane.trailer.components[1].node then
        return nil
    end
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    local toMachine = -lane.side
    local edgeX = toMachine > 0 and box.left or box.right
    local fx, fy, fz = getWorldTranslation(mode.targetFillNode)
    local _, _, underZ = worldToLocal(box.body, fx, fy, fz) -- point de la caisse qui sera sous le bras
    local function across(z)
        local x, y, w = localToWorld(box.body, edgeX, 0, z)
        local mx, _, mz = AutoDrive.worldToLocal(combine, x, y, w, pipeRoot)
        return lane.side * mx, mz
    end
    local axleAt, axleZ = across(axle)
    local underAt, underAtZ = across(underZ)
    if math.abs(underAtZ - axleZ) < 0.3 then
        return nil -- remorque en travers de la machine : pas de trait à lire
    end
    local want = lane.L + lane.offset - lane.edge -- où le bord doit passer, depuis l'axe de la machine
    local tx, ty, tz = getWorldTranslation(AutoDrive.getDischargeNode(combine))
    local _, _, tipZ = AutoDrive.worldToLocal(combine, tx, ty, tz, pipeRoot)
    local vx, vy, vz = getWorldTranslation(vehicle.components[1].node)
    local mx, _, mz = AutoDrive.worldToLocal(combine, vx, vy, vz, pipeRoot)
    local info = { remaining = placeZ - mz, off = lane.side * mx - (lane.L + lane.offset) }
    info.now = axleAt + (underAt - axleAt) / (underAtZ - axleZ) * (tipZ - axleZ) - want
    local q = (axle + draw - underZ) / draw * math.exp(-math.max(0, info.remaining) / draw)
    info.ends = q * (axleAt - want)
    info.shift = -info.ends / math.max(ADRootLane.SHIFT_LEFT, 1 - q)
    return info
end

-- décalage de la voie demandé par le trait d'alignement (m, positif : au large de la machine)
function ADRootLane.shift(mode, lane, placeZ)
    local ad, combine = mode.vehicle.ad, mode.combine
    if ad == nil then
        return 0
    end
    local loop = g_updateLoopIndex or 0
    if ad.fpLaneShiftLoop == loop and ad.fpLaneShiftFor == combine then
        return ad.fpLaneShift or 0
    end
    if ad.fpLaneShiftFor ~= combine then
        ad.fpLaneShift, ad.fpLaneShiftSaid = nil, nil
    end
    ad.fpLaneShiftLoop, ad.fpLaneShiftFor = loop, combine
    local task = ad.taskModule ~= nil and ad.taskModule.getActiveTask ~= nil and ad.taskModule:getActiveTask() or nil
    local backing = task ~= nil and FollowCombineTask ~= nil and task.state ~= nil and task.state == FollowCombineTask.STATE_REVERSING
    local strip = false -- le bras ne dégage que la bande de la benne : elle reste sur sa voie
    if ADRootArm ~= nil and ADRootArm.clearFor ~= nil then
        local _, _, only = ADRootArm.clearFor(combine, mode.vehicle)
        strip = only == true
    end
    local line = nil
    if not backing and not strip and (combine.lastSpeedReal or 0) <= ADRootLane.STOP_SPEED then
        line = ADRootLane.line(mode, lane, placeZ)
    end
    if line == nil or line.remaining > ADRootLane.SHIFT_FAR then
        ad.fpLaneShift, ad.fpLaneShiftSaid = nil, nil
        return 0
    end
    if line.remaining < ADRootLane.SHIFT_HOLD or math.abs(line.off) > ADRootLane.SHIFT_GAP then
        return ad.fpLaneShift or 0
    end
    local shift = math.max(-ADRootLane.SHIFT_MAX, math.min(ADRootLane.SHIFT_MAX, line.shift))
    ad.fpLaneShift = shift
    if math.abs(shift - (ad.fpLaneShiftSaid or 0)) >= ADRootLane.SHIFT_LOG then
        ad.fpLaneShiftSaid = shift
        log("%s : trait d'alignement à %.1f m de sa place le long de %s : le bord de la caisse prolongé passe à %.0f cm %s de l'endroit voulu sous le bout du bras, il y passerait à %.0f cm %s à l'arrivée : la benne se décale de %.0f cm %s%s",
            vehicleName(mode.vehicle), line.remaining, vehicleName(combine),
            math.abs(line.now) * 100, line.now > 0 and "au large" or "côté machine",
            math.abs(line.ends) * 100, line.ends > 0 and "au large" or "côté machine",
            math.abs(shift) * 100, shift > 0 and "au large" or "vers la machine",
            math.abs(line.shift) > ADRootLane.SHIFT_MAX and string.format(" (il en faudrait %.0f)", math.abs(line.shift) * 100) or "")
    end
    return shift
end

-- [FP-DEBUT bras-un-seul-etat] bras relevé par FarmPilot (FieldWorkTaskPipeFold.lua) : la voie se lit sur le bras déplié
local laneRead = ADRootLane.lane
ADRootLane.lane = function(mode)
    local ad = mode ~= nil and mode.combine ~= nil and mode.combine.ad or nil
    if ad ~= nil and ad.fpArmFold ~= nil and FieldWorkTaskPipeFold ~= nil and FieldWorkTaskPipeFold.unfolded ~= nil then
        return FieldWorkTaskPipeFold.unfolded(ad.fpArmFold, laneRead, mode)
    end
    return laneRead(mode)
end
-- [FP-FIN bras-un-seul-etat]

-- la place d'origine wp remise sur la voie (même avance le long de la machine) ; nil : place d'origine
function ADRootLane.place(mode, wp, offsetX)
    local lane = ADRootLane.lane(mode)
    if lane == nil or wp == nil then
        return nil
    end
    local combine = mode.combine
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    local lx, _, lz = AutoDrive.worldToLocal(combine, wp.x, wp.y, wp.z, pipeRoot)
    local nx = lane.side * (lane.L + lane.offset + ADRootLane.shift(mode, lane, lz)) + (offsetX or 0)
    local ox, oy, oz = AutoDrive.localDirectionToWorld(combine, nx, 0, lz, pipeRoot)
    local cx, cy, cz = getWorldTranslation(pipeRoot)
    local key = string.format("%s %d %d", tostring(combine), math.floor((lane.L + lane.offset) / 0.05 + 0.5), math.floor(lane.edge / 0.05 + 0.5))
    -- journal : quand la place a tenu LOG_SETTLE (elle bouge de quelques cm pendant que le bras monte)
    local t = now()
    if mode.fpRootLaneKey ~= key then
        mode.fpRootLaneKey, mode.fpRootLaneKeyT = key, t
    end
    if mode.fpRootLaneLog ~= key and (t < mode.fpRootLaneKeyT or t - mode.fpRootLaneKeyT >= ADRootLane.LOG_SETTLE) then
        mode.fpRootLaneLog = key
        log("%s : place le long de %s : bord de caisse côté machine sous le bout du bras, %.0f cm dedans. Axe du tracteur à %.2f m de l'axe de la machine (place d'origine : %.2f m) ; bout du bras à %.2f m, rayon de vidage à %.2f m, bord de caisse à %.2f m de l'axe de la remorque (%s)%s",
            vehicleName(mode.vehicle), vehicleName(combine), (ADRootLane.INSIDE - lane.offset) * 100, lane.L + lane.offset, math.abs(lx), lane.tip - lane.back, lane.ray, lane.edge,
            lane.box.ok and "mesuré" or "pas mesuré, compté d'après la largeur",
            (lane.back > 0 and string.format(" ; bout réel du bras, %.0f cm avant le point de vidage du jeu", lane.back * 100) or "")
                .. (lane.planned and " ; bras compté dans sa position de vidage" or "")
                .. (lane.least > 0.005 and string.format(" ; le rayon de vidage tomberait au-delà de la caisse : benne %.2f m plus loin pour qu'il tombe dedans", lane.least) or "")
                .. (lane.asked ~= 0 and string.format(" ; réglage de décalage %+.2f m : %+.2f m comptés%s", lane.asked, lane.counted,
                    math.abs(lane.asked - lane.counted) < 0.005 and "" or lane.asked > 0 and " (au-delà, le rayon de vidage tomberait à côté de la caisse)" or " (au-delà, la benne serait trop près de la machine ou du pied du bras)") or ""))
    end
    return { x = cx + ox, y = cy + oy, z = cz + oz }
end

local baseGetPipeChaseWayPoint = CombineUnloaderMode.getPipeChaseWayPoint
function CombineUnloaderMode:getPipeChaseWayPoint(offsetX, offsetZ)
    local wayPoint = baseGetPipeChaseWayPoint(self, offsetX, offsetZ)
    local ok, place = FarmPilotCall(ADRootLane.place, self, wayPoint, offsetX)
    if ok and place ~= nil then
        return place
    end
    return wayPoint
end

local baseGetSideChaseOffsetX = CombineUnloaderMode.getSideChaseOffsetX
function CombineUnloaderMode:getSideChaseOffsetX()
    local base = baseGetSideChaseOffsetX(self)
    local ok, lane = FarmPilotCall(ADRootLane.lane, self)
    if ok and lane ~= nil then
        return lane.L + lane.offset
    end
    return base
end

-- ------------------------------------------------------------------------------------------------------------
-- Arrivée le long de la machine : un point de la voie, devant la benne
-- ------------------------------------------------------------------------------------------------------------
-- axe de la machine au sol (dans le sens où AutoDrive la conduit)
local function headingOf(combine)
    local fx, _, fz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1, AutoDrive.getPipeRoot(combine))
    local length = math.sqrt(fx * fx + fz * fz)
    if length < 0.01 then
        return nil
    end
    return fx / length, fz / length
end

-- point à viser à la place de task.chasePos ; nil : la place elle-même
function ADRootLane.aimPoint(task)
    local vehicle, combine, place = task.vehicle, task.combine, task.chasePos
    if vehicle == nil or combine == nil or place == nil or task.chaseSide == nil or task.chaseSide == AutoDrive.CHASEPOS_REAR then
        return nil
    end
    local mode = vehicle.ad ~= nil and vehicle.ad.modes ~= nil and vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
    if mode == nil or mode.combine ~= combine or ADRootLane.lane(mode) == nil then
        return nil
    end
    local fx, fz = headingOf(combine)
    if fx == nil then
        return nil
    end
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local ax, az = vx - place.x, vz - place.z
    local remaining = -(ax * fx + az * fz)      -- m jusqu'à la place, le long de la voie
    local gap = math.abs(ax * fz - az * fx)     -- m d'écart à la voie
    local look = math.max(ADRootLane.LOOK_MIN + ADRootLane.LOOK_PER_M * gap, ADRootLane.LOOK_AHEAD * remaining)
    look = math.min(math.max(look, ADRootLane.LOOK_MIN), ADRootLane.LOOK_MAX)
    if remaining <= look then
        return nil
    end
    local back = remaining - look
    if task.fpLaneAim ~= true then
        task.fpLaneAim = true
        log("%s : arrivée le long de %s par sa voie : place à %.0f m devant, écart à la voie %.1f m", vehicleName(vehicle), vehicleName(combine), remaining, gap)
    end
    return { x = place.x - fx * back, y = place.y, z = place.z - fz * back }
end

local baseFollowChasePoint = FollowCombineTask.followChasePoint
function FollowCombineTask:followChasePoint(dt)
    local ok, aim = FarmPilotCall(ADRootLane.aimPoint, self)
    if not ok or aim == nil then
        return baseFollowChasePoint(self, dt)
    end
    local place = self.chasePos
    self.chasePos = aim
    local okBase, err = pcall(baseFollowChasePoint, self, dt)
    self.chasePos = place
    if not okBase then
        error(err, 0)
    end
end
fpp.headingOf = headingOf -- [morceau]
