-- [morceau] Approach : arrivée sous le bras. Suite de RootHarvesterLane.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADRootLane = nil end -- [morceau]
local fpp = FarmPilotParts.RootHarvesterLane -- [morceau]
local log, vehicleName, now, rootOf, headingOf = fpp.log, fpp.vehicleName, fpp.now, fpp.rootOf, fpp.headingOf -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Les angles de la caisse côté machine (CornerSense.lua)
-- ------------------------------------------------------------------------------------------------------------
-- distance de l'axe de la machine à l'angle avant et à l'angle arrière de la caisse, du côté tourné vers elle, et
-- angle de la caisse (degrés, positif : l'avant est plus loin de la machine que l'arrière) ; nil : pas mesurée
function ADRootLane.cornerInfo(mode, lane)
    if FPCornerSense == nil or FPCornerSense.body == nil then
        return nil
    end
    local body = FPCornerSense.body(rootOf(mode.vehicle), lane.box.body)
    if body == nil or body.corners == nil then
        return nil
    end
    local combine = mode.combine
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    local function at(corner)
        local x, y, z = localToWorld(body.node, corner[1], 0, corner[2])
        local mx, _, mz = AutoDrive.worldToLocal(combine, x, y, z, pipeRoot)
        return lane.side * mx, mz
    end
    local corners = body.corners
    local lf, lfz = at(corners.FL)
    local lr, lrz = at(corners.RL)
    local rf, rfz = at(corners.FR)
    local rr, rrz = at(corners.RR)
    local info = { front = lf, frontZ = lfz, rear = lr, rearZ = lrz, left = true, width = body.xL - body.xR }
    if rf + rr < lf + lr then
        info.front, info.frontZ, info.rear, info.rearZ, info.left = rf, rfz, rr, rrz, false
    end
    info.length = math.sqrt((info.front - info.rear) ^ 2 + (info.frontZ - info.rearZ) ^ 2)
    if info.length < 0.5 then
        return nil
    end
    info.skew = math.deg(math.asin(math.max(-1, math.min(1, (info.front - info.rear) / info.length))))
    return info
end

-- longueur entre l'attelage et l'essieu de la remorque : ce qu'elle doit rouler tout droit pour perdre 63 % de son
-- angle. Lue comme le capteur de dégagement (FPClearSense.read), sinon une part de la longueur de la caisse
function ADRootLane.drawLength(vehicle, lane)
    local trailer = lane.trailer
    if trailer.fpRootDraw ~= nil then
        return trailer.fpRootDraw
    end
    local draw = nil
    if FPClearSense ~= nil and FPClearSense.read ~= nil then
        local ok, train = pcall(FPClearSense.read, vehicle)
        if ok and type(train) == "table" and type(train.parts) == "table" then
            for _, part in ipairs(train.parts) do
                if part.v == trailer and part.kind == "remorque" and part.hitchL ~= nil and part.axle ~= nil then
                    draw = part.hitchL[2] - part.axle
                    trailer.fpRootAxle = part.axle -- essieu, dans le repère de la remorque
                end
            end
        end
    end
    if draw == nil or draw < ADRootLane.DRAW_MIN or draw > 15 then
        draw = math.max(ADRootLane.DRAW_MIN, ADRootLane.DRAW_SHARE * (lane.box.front - lane.box.back))
    end
    trailer.fpRootDraw = draw
    return draw
end

-- la benne arriverait-elle de travers à sa place ? Tracteur déjà dans l'axe de sa voie, machine arrêtée : la
-- remorque finit de se redresser sur ce qui reste à rouler (angle x exp(-reste / longueur d'attelage)). Trop de
-- travers à l'arrivée : elle recule d'abord (le recul d'origine de la poursuite), puis revient droite
function ADRootLane.arriveStraight(vehicle, task)
    local ad, combine, place = vehicle.ad, task.combine, task.chasePos
    if FollowCombineTask == nil or task.followChasePoint == nil or place == nil or task.chaseSide == nil or task.chaseSide == AutoDrive.CHASEPOS_REAR then
        return
    end
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local lane = mode ~= nil and mode.combine == combine and ADRootLane.lane(mode) or nil
    if lane == nil then
        return
    end
    local fx, fz = headingOf(combine)
    if fx == nil then
        return
    end
    local node = vehicle.components[1].node
    local vx, vy, vz = getWorldTranslation(node)
    local ax, az = vx - place.x, vz - place.z
    local remaining = -(ax * fx + az * fz)
    if math.abs(remaining) > ADRootLane.STRAIGHT_GONE then
        ad.fpLaneStraightN, ad.fpLaneBackN, ad.fpLaneBackSaid = nil, nil, nil
    end
    if task.state ~= FollowCombineTask.STATE_CHASING or (combine.lastSpeedReal or 0) > ADRootLane.STOP_SPEED then
        return
    end
    if remaining < ADRootLane.STRAIGHT_MIN or remaining > ADRootLane.STRAIGHT_FAR then
        return
    end
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    if math.abs(ax * fz - az * fx) > ADRootLane.AXIS_GAP or dx * fx + dz * fz < ADRootLane.AXIS_COS then
        return -- le tracteur n'est pas encore dans l'axe de sa voie
    end
    local corner = ADRootLane.cornerInfo(mode, lane)
    if corner == nil then
        return
    end
    local draw = ADRootLane.drawLength(vehicle, lane)
    local atPlace = math.abs(corner.skew) * math.exp(-remaining / draw)
    if atPlace <= ADRootLane.SKEW_ARRIVE then
        return
    end
    local t = now()
    if (ad.fpLaneStraightN or 0) >= ADRootLane.STRAIGHT_RETRY then
        if ad.fpLaneStraightSaid ~= ad.fpLaneStraightN then
            ad.fpLaneStraightSaid = ad.fpLaneStraightN
            log("%s : caisse encore de travers de %.1f° à %.1f m de sa place le long de %s (%.1f° prévus à l'arrivée) : déjà reculé %d fois pour cette venue, elle continue",
                vehicleName(vehicle), math.abs(corner.skew), remaining, vehicleName(combine), atPlace, ad.fpLaneStraightN)
        end
        return
    end
    ad.fpLaneStraightN = (ad.fpLaneStraightN or 0) + 1
    ad.fpLaneStraightSaid = nil
    task.reverseStartLocation = { x = vx, y = vy, z = vz }
    task.state = FollowCombineTask.STATE_REVERSING
    log("%s : caisse de travers de %.1f° à %.1f m de sa place le long de %s (angle avant côté machine à %.2f m de l'axe de la machine, angle arrière à %.2f m) : elle y arriverait à %.1f°, plus que %.1f° : la benne recule pour arriver droite (%d/%d)",
        vehicleName(vehicle), math.abs(corner.skew), remaining, vehicleName(combine), corner.front, corner.rear, atPlace, ADRootLane.SKEW_ARRIVE,
        ad.fpLaneStraightN, ADRootLane.STRAIGHT_RETRY)
end

-- ------------------------------------------------------------------------------------------------------------
-- En place : relevé au journal, reprise si le bout du bras n'est pas dans la caisse
-- ------------------------------------------------------------------------------------------------------------
-- où est le bout du bras par rapport à la caisse ; nil : la benne n'est pas à sa place
function ADRootLane.placeInfo(mode)
    local lane = ADRootLane.lane(mode)
    if lane == nil then
        return nil
    end
    local combine, box = mode.combine, lane.box
    local tip = AutoDrive.getDischargeNode(combine)
    local tx, ty, tz = getWorldTranslation(tip)
    local bx, _, bz = worldToLocal(box.body, tx, ty, tz)
    local width = box.left - box.right
    local toMachine = -lane.side
    local edgeX = toMachine > 0 and box.left or box.right
    local inside = toMachine * (edgeX - bx)
    local along = (bz - box.back) / math.max(0.1, box.front - box.back)
    if inside < -3 or inside > width + 3 or along < -0.5 or along > 1.5 then
        return nil
    end
    local info = { lane = lane, inside = inside, width = width, along = along, rayInside = inside }
    -- [FP benne-bout-reel-du-bras] bout réel du bras, un peu avant le point de vidage du jeu
    local back = ADRootArm ~= nil and ADRootArm.endBack ~= nil and ADRootArm.endBack(combine) or 0
    inside = inside - back
    info.inside = inside
    -- remorque de travers par rapport à la machine (elle n'a pas fini de se redresser) : degrés
    local ax, _, az = localDirectionToWorld(box.body, 0, 0, 1)
    local mx, _, mz = localDirectionToWorld(AutoDrive.getPipeRoot(combine), 0, 0, 1)
    info.skew = math.abs(math.deg(math.atan2(ax * mz - az * mx, ax * mx + az * mz)))
    if info.skew > 90 then
        info.skew = 180 - info.skew
    end
    -- les deux angles de la caisse côté machine, mesurés sur la carrosserie
    info.corner = ADRootLane.cornerInfo(mode, lane)
    info.tipAt = lane.side * AutoDrive.worldToLocal(combine, tx, ty, tz, AutoDrive.getPipeRoot(combine)) - back
    local rx, ry, rz = ADRootLane.rayLanding(combine, tip, box)
    if rx ~= nil then
        local lx = worldToLocal(box.body, rx, ry, rz)
        info.rayInside = toMachine * (edgeX - lx)
    end
    info.tipIn = inside >= 0 and inside <= width
    info.rayIn = info.rayInside >= 0 and info.rayInside <= width
    if combine.getCurrentDischargeNode ~= nil then
        local node = combine:getCurrentDischargeNode()
        local target = node ~= nil and node.dischargeObject or nil
        info.seen = target ~= nil and (target == lane.trailer or rootOf(target) == rootOf(mode.vehicle))
    end
    if combine.getDischargeState ~= nil and Dischargeable ~= nil then
        info.discharging = combine:getDischargeState() ~= Dischargeable.DISCHARGE_STATE_OFF
    end
    return info
end

function ADRootLane.watchPlace(vehicle, task)
    local ad = vehicle.ad
    local combine = task.combine
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    if mode == nil or mode.combine ~= combine then
        return
    end
    local t = now()
    if (vehicle.lastSpeedReal or 0) > ADRootLane.STOP_SPEED then
        ad.fpLaneStopT, ad.fpLaneSeen = nil, nil
        return
    end
    ad.fpLaneStopT = ad.fpLaneStopT or t
    local stopped = t - ad.fpLaneStopT
    if stopped < ADRootLane.PLACE_STOP_MS or ad.fpLaneSeen == 2 then
        return
    end
    local info = ADRootLane.placeInfo(mode)
    if info == nil then
        return
    end
    if info.seen and info.discharging then
        ad.fpLaneRetries = nil
    end
    -- le bras se met en position de vidage (RootHarvesterArm.lua) : la place est relevée quand il y est
    local arm = combine.ad ~= nil and combine.ad.fpArm or nil
    if arm ~= nil and arm.root == rootOf(vehicle) and arm.tools ~= nil and #arm.tools > 0 and stopped < ADRootLane.PLACE_SETTLE_MS
        and (arm.phase ~= "place" or arm.lowering or arm.rising) then
        return
    end
    if ad.fpLaneSeen == nil then
        ad.fpLaneSeen = 1
        log("%s : en place le long de %s : bout du bras à %.0f cm dans la caisse (voulu %.0f cm, caisse de %.2f m), rayon de vidage à %.0f cm, à %.0f %% de la longueur de la caisse, remorque à %.1f° de l'axe de la machine ; le jeu %s la caisse%s%s%s",
            vehicleName(vehicle), vehicleName(combine), info.inside * 100, (ADRootLane.INSIDE - info.lane.offset) * 100, info.width, info.rayInside * 100, info.along * 100, info.skew,
            info.seen and "voit" or "ne voit pas", info.discharging and ", la machine vide" or ", la machine ne vide pas",
            (arm ~= nil and arm.under ~= nil and arm.top ~= nil) and string.format(" ; dessous du bras à %.2f m du sol, %.2f m au-dessus de ce qu'il a sous lui", arm.under, arm.under - arm.top) or "",
            info.corner ~= nil and string.format(" ; angles de la caisse côté machine (carrosserie de %.2f m de large) : avant à %.2f m de l'axe de la machine, arrière à %.2f m, %.0f cm d'écart entre les deux (%.1f°), bout du bras à %.2f m ; décalage par le trait d'alignement %.0f cm",
                info.corner.width, info.corner.front, info.corner.rear, math.abs(info.corner.front - info.corner.rear) * 100, math.abs(info.corner.skew), info.tipAt or 0, (ad.fpLaneShift or 0) * 100)
                or " ; angles de la caisse pas mesurés")
    end
    if stopped < ADRootLane.PLACE_RETRY_MS then
        return
    end
    ad.fpLaneSeen = 2
    if info.lane.box.ok and (not info.tipIn or not info.rayIn) and not info.seen and not info.discharging
        and FollowCombineTask ~= nil and task.followChasePoint ~= nil and task.state == FollowCombineTask.STATE_CHASING
        and (ad.fpLaneRetries or 0) < ADRootLane.PLACE_RETRY then
        ad.fpLaneRetries = (ad.fpLaneRetries or 0) + 1
        local x, y, z = getWorldTranslation(vehicle.components[1].node)
        task.reverseStartLocation = { x = x, y = y, z = z }
        task.state = FollowCombineTask.STATE_REVERSING
        log("%s : bout du bras hors de la caisse (%.0f cm) et la machine ne vide pas : la benne recule et revient (%d/%d)",
            vehicleName(vehicle), math.min(info.inside, info.rayInside) * 100, ad.fpLaneRetries, ADRootLane.PLACE_RETRY)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Avant le bras : la benne ne s'engage dessous que quand il est assez haut
-- ------------------------------------------------------------------------------------------------------------
-- zone du bras le long de la machine (repère du châssis qui porte le bras) : zMin, zMax, côté, distance du bout
function ADRootLane.armZone(combine)
    local tip = AutoDrive.getDischargeNode(combine)
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    if tip == nil or pipeRoot == nil then
        return nil
    end
    local x, y, z = getWorldTranslation(tip)
    local tx, _, tz = AutoDrive.worldToLocal(combine, x, y, z, pipeRoot)
    local zMin, zMax = tz, tz
    local nodes = combine.spec_pipe ~= nil and combine.spec_pipe.nodes or nil
    local foot = nodes ~= nil and nodes[1] ~= nil and nodes[1].node or nil
    if foot ~= nil and foot ~= 0 then
        local fx, fy, fz = getWorldTranslation(foot)
        local _, _, lz = AutoDrive.worldToLocal(combine, fx, fy, fz, pipeRoot)
        zMin, zMax = math.min(zMin, lz), math.max(zMax, lz)
    end
    return {
        zMin = zMin - ADRootLane.ARM_ZONE, zMax = zMax + ADRootLane.ARM_ZONE, side = tx >= 0 and 1 or -1, tip = math.abs(tx),
        half = ((combine.size ~= nil and combine.size.width) or 3) / 2, pipeRoot = pipeRoot
    }
end
