-- [morceau] Look : obstacle devant les angles et vitesse. Suite de CornerSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.CornerSense -- [morceau]
local K, atan2, now, log, nameOf, firstNode = fpp.K, fpp.atan2, fpp.now, fpp.log, fpp.nameOf, fpp.firstNode -- [morceau]
local sqrt, abs, floor, ceil, max, min = math.sqrt, math.abs, math.floor, math.ceil, math.max, math.min -- [morceau]

-- élément mesuré de l'ensemble de root qui a ce nœud (la mesure avance d'un élément par appel) ; nil : pas prêt
function K.body(root, node)
    if root == nil or root.fpCornerOff == true or raycastAll == nil then
        return nil
    end
    local st = K.state(root)
    if not K.measureStep(st) then
        return nil
    end
    local body = st.byNode[node]
    if body ~= nil and body.ok then
        return body
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- En roulant
-- ------------------------------------------------------------------------------------------------------------
function K.onField(st)
    local t = now()
    if st.fieldT == nil or t < st.fieldT or t - st.fieldT >= K.FIELD_MS then
        st.fieldT, st.field = t, false
        if AutoDrive ~= nil and AutoDrive.checkIsOnField ~= nil then
            local seen = {}
            for _, body in ipairs(st.bodies) do
                if body.index == 1 and not seen[body.vehicle] then
                    seen[body.vehicle] = true
                    local x, y, z = getWorldTranslation(body.node)
                    if AutoDrive.checkIsOnField(x, y, z) then
                        st.field = true
                        break
                    end
                end
            end
        end
    end
    return st.field
end

-- vitesse et rotation d'un élément, d'après sa pose à l'image d'avant
local function motion(body, t)
    local x, y, z = getWorldTranslation(body.node)
    local dx, _, dz = localDirectionToWorld(body.node, 0, 0, 1)
    local flat = sqrt(dx * dx + dz * dz)
    if flat < 0.01 then
        dx, dz, flat = 0, 1, 1
    end
    dx, dz = dx / flat, dz / flat
    local yaw = atan2(dx, dz)
    local last = body.last
    if last == nil then
        last = { x = x, z = z, yaw = yaw, t = t, vx = 0, vz = 0, w = 0 }
        body.last = last
    elseif t ~= last.t then
        local s = (t - last.t) / 1000
        if s > 0 and s <= K.STALE_MS / 1000 then
            local turn = yaw - last.yaw
            if turn > math.pi then
                turn = turn - 2 * math.pi
            elseif turn < -math.pi then
                turn = turn + 2 * math.pi
            end
            -- lissé : la position d'un élément tremble d'une image à l'autre
            last.vx = 0.5 * last.vx + 0.5 * (x - last.x) / s
            last.vz = 0.5 * last.vz + 0.5 * (z - last.z) / s
            last.w = 0.5 * last.w + 0.5 * turn / s
        else
            last.vx, last.vz, last.w = 0, 0, 0
        end
        last.x, last.z, last.yaw, last.t = x, z, yaw, t
    end
    return x, z, dx, dz, last
end

-- vitesse (m/s) qui laisse s'arrêter sur clear mètres
local function stopSpeed(clear)
    if clear <= 0 then
        return 0
    end
    local lag = K.BRAKE * K.REACT
    return -lag + sqrt(lag * lag + 2 * K.BRAKE * clear)
end

-- sens (monde) et vitesse d'un point de l'élément dont way décrit le mouvement. En virage (way.a, way.b : poses de
-- son véhicule au début et au premier pas du trajet simulé), le sens est celui du point sur ce trajet, à l'arrêt
-- aussi ; sinon celui de sa vitesse mesurée, ou l'axe de l'élément s'il ne roule pas
local function pointWay(way, wx, wz)
    local last = way.last
    local rx, rz = wx - way.x, wz - way.z
    local pvx, pvz = last.vx + last.w * rz, last.vz - last.w * rx
    local along = (pvx * way.hx + pvz * way.hz) * way.sense
    local speed = along > K.MOVE_MIN and sqrt(pvx * pvx + pvz * pvz) or max(0, along)
    local a, b = way.a, way.b
    if a ~= nil then
        local dh = b.heading - a.heading
        local sn, cs = math.sin(dh), math.cos(dh)
        local ax, az = wx - a.x, wz - a.z
        local dx, dz = b.x + ax * cs + az * sn - wx, b.z - ax * sn + az * cs - wz
        local flat = sqrt(dx * dx + dz * dz)
        if flat > 0.01 then
            local n = flat * sqrt(1 + way.fy * way.fy)
            return dx / n, way.fy / sqrt(1 + way.fy * way.fy), dz / n, speed
        end
    elseif along > K.MOVE_MIN then
        local dx, dz = pvx / speed, pvz / speed
        local n = sqrt(dx * dx + way.fy * way.fy + dz * dz)
        return dx / n, way.fy / n, dz / n, speed
    end
    return way.fx, way.fy, way.fz, speed
end

local function reach(speed)
    return min(K.RANGE_MAX, max(K.RANGE_MIN, speed * K.REACT + speed * speed / (2 * K.BRAKE) + K.MARGIN + 0.5))
end

K.box = {}

function K.box:onOverlap(id)
    if id ~= nil and id ~= 0 and self.name == nil and (self.skip == nil or not self.skip[id]) then
        local name, kind, object = K.obstacle(self.st, id, nil)
        if name ~= nil then
            self.name, self.kind, self.object = name, kind, object
        end
    end
    return true
end

-- ce qui est déjà dans la place d'un élément
K.held = { ids = {}, n = 0 }

function K.held:onOverlap(id)
    if id ~= nil and id ~= 0 then
        self.ids[id] = true
        self.n = self.n + 1
    end
    return true
end

-- un objet à ne pas toucher dans la boîte qui part du point (wx, wy, wz) dans le sens (dx, dy, dz), de near à far
-- mètres, large de 2 x halfWidth en travers de ce sens et haute de 2 x halfHeight ?
local function probe(st, wx, wy, wz, dx, dy, dz, halfWidth, halfHeight, near, far)
    local box = K.box
    box.st, box.name, box.kind, box.object = st, nil, nil, nil
    local half = (far - near) / 2
    if half <= 0 or halfWidth <= 0 or halfHeight <= 0 then
        return false
    end
    local mid = near + half
    st.boxes = st.boxes + 1
    overlapBox(wx + dx * mid, wy + dy * mid, wz + dz * mid, -atan2(dy, sqrt(dx * dx + dz * dz)), atan2(dx, dz), 0,
        halfWidth, halfHeight, half, "onOverlap", box, K.mask(), true, true, true, true)
    return box.name ~= nil
end

-- la même, devant le rectangle (x0 à x1, y0 à y1 au-dessus du sol, en z) de l'élément
local function sweep(st, body, x0, x1, y0, y1, z, dx, dy, dz, near, far)
    local wx, wy, wz = localToWorld(body.node, (x0 + x1) / 2, body.g + (y0 + y1) / 2, z)
    return probe(st, wx, wy, wz, dx, dy, dz, (x1 - x0) / 2, (y1 - y0) / 2, near, far)
end

-- braquage réel des roues (degrés, + gauche) : moyenne des roues qui braquent, côté donné par rotatedTime ;
-- nil : illisible
function K.steer(root)
    local turned = root.rotatedTime
    local spec = root.spec_wheels
    if type(turned) ~= "number" or spec == nil or type(spec.wheels) ~= "table" then
        return nil
    end
    local sum, count = 0, 0
    for _, wheel in ipairs(spec.wheels) do
        local angle = (type(wheel.physics) == "table" and wheel.physics.steeringAngle) or wheel.steeringAngle
        if type(angle) == "number" and abs(angle) > 1e-4 then
            sum, count = sum + abs(angle), count + 1
        end
    end
    if count == 0 then
        if abs(turned) < 1e-4 then
            return 0
        end
        return nil
    end
    return math.deg(sum / count) * (turned > 0 and 1 or -1)
end

-- trajet simulé de l'ensemble sur sa distance d'arrêt, roues comme elles sont, et sa courbure ; nil : il va droit,
-- ou illisible
local function trackOf(st, sense, speed, bent)
    local simulate = FPClearSense ~= nil and FPClearSense.simulate or nil
    if simulate == nil or st.noTrack then
        return nil
    end
    local steer = K.steer(st.root)
    if steer == nil or (abs(steer) < K.TURN_DEG and not bent) then
        return nil
    end
    local horizon = reach(speed)
    local leg = st.legs[1]
    leg[1], leg[2], leg[3] = steer, sense, horizon
    local ok, track, _, wheelBase = pcall(simulate, st.root, st.legs, horizon / K.ROLL_STEPS)
    if not ok then
        st.noTrack = true
        log("%s : trajet simulé illisible, virages regardés par les faces avant et arrière seulement (%s)", nameOf(st.root), tostring(track))
        return nil
    end
    if type(track) ~= "table" or #track < 2 then
        return nil
    end
    -- courbure du trajet du tracteur (1/m)
    return track, math.tan(math.rad(steer)) / (type(wheelBase) == "number" and wheelBase > 0.5 and wheelBase or 2.8)
end

-- rang, dans les poses du trajet simulé, du véhicule dont le nœud est en (x, z)
local function partAt(poses, x, z)
    for i, pose in ipairs(poses) do
        if abs(pose.x - x) < 0.05 and abs(pose.z - z) < 0.05 then
            return i
        end
    end
    return nil
end

-- place de l'élément quand son véhicule sera entre les poses a et b du trajet (part 0 à 1) : centre de sa boîte (x, z)
-- et cap
local function rollPose(roll, a, b, part)
    local turn = b.heading - a.heading
    if turn > math.pi then
        turn = turn - 2 * math.pi
    elseif turn < -math.pi then
        turn = turn + 2 * math.pi
    end
    local dh = a.heading + turn * part - roll.h0
    local sn, cs = math.sin(dh), math.cos(dh)
    local x = a.x + (b.x - a.x) * part + roll.rx * cs + roll.rz * sn
    local z = a.z + (b.z - a.z) * part - roll.rx * sn + roll.rz * cs
    local yaw = roll.yaw0 + dh
    sn, cs = math.sin(yaw), math.cos(yaw)
    return x + roll.cx * cs + roll.cz * sn, z - roll.cx * sn + roll.cz * cs, yaw
end

-- un objet à ne pas toucher à la place que l'élément occupera quand son véhicule sera entre les poses a et b du
-- trajet (part 0 à 1) ? roll : sa boîte, et sa pose par rapport à celle de son véhicule
local function rollHit(st, roll, a, b, part)
    local x, z, yaw = rollPose(roll, a, b, part)
    local box = K.box
    box.st, box.name, box.kind, box.object = st, nil, nil, nil
    box.skip = roll.skip
    st.boxes = st.boxes + 1
    overlapBox(x, roll.y, z, roll.pitch, yaw, 0,
        roll.hw, roll.hh, roll.hl, "onOverlap", box, K.mask(), true, true, true, true)
    box.skip = nil
    return box.name ~= nil
end

-- note ce qui est déjà dans la place de l'élément (sa boîte sans marge, à sa pose du moment (x, z, yaw))
local function rollHeld(st, roll, x, z, yaw)
    local held = K.held
    if held.n > 0 then
        for id in pairs(held.ids) do
            held.ids[id] = nil
        end
        held.n = 0
    end
    local sn, cs = math.sin(yaw), math.cos(yaw)
    local hw, hl = roll.hw - K.ROLL - K.ROLL_IN, roll.hl - K.ROLL_IN
    if hw > 0 and hl > 0 then
        st.boxes = st.boxes + 1
        overlapBox(x + roll.cx * cs + roll.cz * sn, roll.y, z - roll.cx * sn + roll.cz * cs, roll.pitch, yaw, 0,
            hw, roll.hh, hl, "onOverlap", held, K.mask(), true, true, true, true)
    end
    roll.skip = held.n > 0 and held.ids or nil
end

-- ce que voient les capteurs dans le sens demandé : vitesse permise (m/s) et ce qui limite ; nil : rien vu
function K.look(st, forwards)
    local t = now()
    local sense = forwards and 1 or -1
    local box = K.box
    st.terrain = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    local way = st.way
    local limit, found = nil, nil
    -- vitesse de l'ensemble ; ses éléments (tracteur compris) sont-ils en ligne ?
    local fastest, yawFirst, bent = 0, nil, false
    for _, body in ipairs(st.bodies) do
        if body.ok or (body.index == 1 and (body.pulls or not body.sensed)) then
            local _, _, hx, hz, last = motion(body, t)
            fastest = max(fastest, sqrt(last.vx * last.vx + last.vz * last.vz))
            local yaw = atan2(hx, hz)
            if yawFirst == nil then
                yawFirst = yaw
            elseif abs(math.sin(yaw - yawFirst)) > math.sin(math.rad(K.TURN_DEG)) then
                bent = true
            end
        end
    end
    local track, curve = trackOf(st, sense, fastest, bent)
    st.lookT, st.lookForwards = t, forwards -- pour le dessin (CornerSenseView.lua)
    local turns = st.drawn and {} or nil
    st.turns = turns
    local short = nil -- en virage : ce que les boîtes droites des faces regardent au plus
    if track ~= nil and curve ~= nil and abs(curve) > 1e-4 then
        short = max(K.RANGE_TURN, sqrt(2 * K.CURVE_OFF / abs(curve)))
    end
    for _, body in ipairs(st.bodies) do
        body.gap = nil
        if body.ok and not (body.pulls and st.fieldTask) then
            local face = forwards and body.front or body.rear
            if face.pads ~= nil and #face.pads > 0 then
                way.x, way.z, way.hx, way.hz, way.last = motion(body, t)
                way.fx, way.fy, way.fz = localDirectionToWorld(body.node, 0, 0, sense)
                way.sense = sense
                way.a, way.b = nil, nil
                local root = track ~= nil and firstNode(body.vehicle) or nil
                if root ~= nil then
                    local vx, _, vz = getWorldTranslation(root)
                    local part = partAt(track[1].poses, vx, vz)
                    if part ~= nil then
                        way.a, way.b = track[1].poses[part], track[2].poses[part]
                    end
                end
                -- 1. tout le passage de la face en une boîte, élargie de ce que ses deux bords s'écartent en virage
                local ax, _, az = localToWorld(body.node, face.x0, body.g, face.lead)
                local bx, _, bz = localToWorld(body.node, face.x1, body.g, face.lead)
                local adx, _, adz, aSpeed = pointWay(way, ax, az)
                local bdx, _, bdz, bSpeed = pointWay(way, bx, bz)
                local range = reach(max(aSpeed, bSpeed))
                if short ~= nil then
                    range = min(range, short)
                end
                body.range = range
                local spread = range * max(abs(adx * way.hz - adz * way.hx), abs(bdx * way.hz - bdz * way.hx)) + 0.05
                local depth = (face.lead - face.trail) * sense
                if sweep(st, body, face.x0 - spread, face.x1 + spread, face.y0, face.y1, face.trail, way.fx, way.fy, way.fz, 0, depth + range) then
                    -- 2. plaque par plaque : distance de ce qui est dans son passage
                    for _, pad in ipairs(face.pads) do
                        local cx, _, cz = localToWorld(body.node, (pad.x0 + pad.x1) / 2, body.g, pad.z)
                        local dx, dy, dz, speed = pointWay(way, cx, cz)
                        local far = short ~= nil and min(reach(speed), short) or reach(speed)
                        if sweep(st, body, pad.x0, pad.x1, pad.y0, pad.y1, pad.z, dx, dy, dz, 0, far) then
                            local name, kind, object = box.name, box.kind, box.object
                            local near = 0
                            for _ = 1, K.STEPS do
                                local mid = (near + far) / 2
                                if sweep(st, body, pad.x0, pad.x1, pad.y0, pad.y1, pad.z, dx, dy, dz, near, mid) then
                                    far, name, kind, object = mid, box.name, box.kind, box.object
                                else
                                    near = mid
                                end
                            end
                            local gap = near -- l'objet commence entre near et far : compté au plus près
                            local clear = gap - K.MARGIN
                            if body.gap == nil or gap < body.gap then
                                body.gap, body.gapName = gap, name
                            end
                            local allowed = stopSpeed(clear)
                            if clear > 0 and object ~= nil and object.lastSpeedReal ~= nil then
                                -- engin qui s'éloigne dans le sens de la plaque : sa vitesse s'ajoute, en entier à
                                -- FOLLOW de la marge, de moins en moins plus près (suivi sans à-coups)
                                local node = firstNode(object)
                                if node ~= nil then
                                    local ox, _, oz = localDirectionToWorld(node, 0, 0, 1)
                                    local away = object.lastSpeedReal * 1000 * (object.movingDirection or 1) * (ox * dx + oz * dz)
                                    if away > 0 then
                                        allowed = allowed + away * min(1, clear / K.FOLLOW)
                                    end
                                end
                            end
                            if limit == nil or allowed < limit then
                                limit = allowed
                                found = found or {}
                                found.body, found.point, found.low, found.high = body, pad.point, pad.y0, pad.y1
                                found.gap, found.clear, found.name, found.kind = gap, clear, name, kind
                                found.sideways, found.object = nil, object
                            end
                        end
                    end
                end
            end
        end
    end
    -- 3. en virage : la place que chaque élément va occuper, sur les poses du trajet simulé
    if track ~= nil then
        local first = track[1].poses
        local roll = st.roll
        for _, body in ipairs(st.bodies) do
            local root = body.ok and body.rolls ~= nil and not (body.pulls and st.fieldTask) and firstNode(body.vehicle) or nil
            local part = nil
            if root ~= nil then
                local vx, _, vz = getWorldTranslation(root)
                part = partAt(first, vx, vz)
            end
            for _, place in ipairs(part ~= nil and body.rolls or {}) do
                local zf, zb = place.zf, place.zb
                if zf - zb > 0.2 and place.y1 > K.H_LOW + 0.1 then
                    local bx, _, bz = getWorldTranslation(body.node)
                    local hx, hy, hz = localDirectionToWorld(body.node, 0, 0, 1)
                    local yaw = atan2(hx, hz)
                    roll.cx, roll.cz = (place.xL + place.xR) / 2, (zf + zb) / 2
                    roll.hw, roll.hh, roll.hl = (place.xL - place.xR) / 2 + K.ROLL, (place.y1 - K.H_LOW) / 2, (zf - zb) / 2
                    local _, wy = localToWorld(body.node, roll.cx, body.g + (K.H_LOW + place.y1) / 2, roll.cz)
                    roll.y, roll.pitch = wy, -math.asin(max(-1, min(1, hy)))
                    roll.rx, roll.rz, roll.h0, roll.yaw0 = bx - first[part].x, bz - first[part].z, first[part].heading, yaw
                    rollHeld(st, roll, bx, bz, yaw)
                    local before, seen = track[1], false
                    for k = 2, #track do
                        local step = track[k]
                        if rollHit(st, roll, before.poses[part], step.poses[part], 1) then
                            local name, kind, object = box.name, box.kind, box.object
                            local lo, hi = 0, 1
                            for _ = 1, K.ROLL_CUT do
                                local mid = (lo + hi) / 2
                                if rollHit(st, roll, before.poses[part], step.poses[part], mid) then
                                    hi, name, kind, object = mid, box.name, box.kind, box.object
                                else
                                    lo = mid
                                end
                            end
                            -- near : ce que l'ensemble peut encore rouler avant que l'élément y soit
                            local near = before.s + (step.s - before.s) * lo
                            local clear = near - K.MARGIN
                            local allowed = stopSpeed(clear)
                            seen = true
                            if limit == nil or allowed < limit then
                                limit = allowed
                                found = found or {}
                                found.body, found.point, found.low, found.high = body, "passage en virage", K.H_LOW, place.y1
                                found.gap, found.clear, found.name, found.kind = near, clear, name, kind
                                found.sideways, found.object = true, object
                            end
                            break
                        end
                        before = step
                    end
                    if turns ~= nil then
                        local last = track[#track].poses[part]
                        local x, z, heading = rollPose(roll, last, last, 0)
                        turns[#turns + 1] = { x, roll.y, z, roll.pitch, heading, roll.hw, roll.hh, roll.hl, seen }
                    end
                    roll.skip = nil
                end
            end
        end
    end
    box.st, box.object = nil, nil
    way.last, way.a, way.b = nil, nil, nil
    return limit, found
end

-- vitesse à tenir pour un ensemble avec benne qui roule dans un champ.
-- Rend : false = arrêt ; un nombre = vitesse limite (km/h) ; nil = rien à changer
function K.cap(root, forwards, maxSpeed)
    if raycastAll == nil or overlapBox == nil then
        return nil
    end
    local st = K.state(root)
    if not st.benne then
        return nil
    end
    if not K.onField(st) then
        st.mode = nil
        return nil
    end
    local task = root.ad ~= nil and root.ad.taskModule ~= nil and root.ad.taskModule.activeTask or nil
    st.fieldTask = type(task) == "table" and type(task.io) == "table" -- au travail du champ : capteurs de FieldWorkTaskGame
    K.setFollow(st, K.followed(root))
    if not K.measureStep(st) then
        return nil
    end
    local t = now()
    local limit, found = K.look(st, forwards)
    local who = nameOf(root)
    if limit == nil or limit * 3.6 >= maxSpeed then
        if st.mode ~= nil and (st.seenT == nil or t < st.seenT or t - st.seenT >= K.FREE_MS) then
            if st.mode == "stop" then
                log("%s : voie libre %s, l'ensemble repart après %.0f s d'arrêt", who, forwards and "devant" or "derrière", (t - (st.stopT or t)) / 1000)
            end
            st.mode = nil
        end
        return nil
    end
    st.seenT = t
    local what = string.format("%s de %s, entre %.2f et %.2f m de haut, à %.2f m%s de %s (%s)", found.point, found.body.name, found.low, found.high,
        found.gap, found.sideways and " à rouler" or "", tostring(found.name), tostring(found.kind))
    local slowest = limit * 3.6 <= K.CREEP
    local stop = slowest and (found.clear <= K.CREEP_END or (st.mode == "stop" and st.forwards == forwards and found.clear < K.RESTART))
    if stop then
        st.stopObject, st.stopName = found.object, found.name
        st.stopPart = found.body.pulls and "tracteur" or "remorque"
        if st.mode ~= "stop" or st.forwards ~= forwards then
            st.mode, st.forwards, st.stopT = "stop", forwards, t
            log("%s : arrêt %s : %s ; marge %.2f m", who, forwards and "en marche avant" or "en recul", what, K.MARGIN)
        end
        return false
    end
    local speed = max(limit * 3.6, K.CREEP)
    if st.mode == nil or st.forwards ~= forwards then
        if speed <= maxSpeed - K.SLOW_LOG then
            st.mode, st.forwards = "slow", forwards
            log("%s : ralentit %s : %s ; vitesse limitée à %.1f km/h (demandée %.1f)", who, forwards and "en marche avant" or "en recul", what, speed, maxSpeed)
        end
    elseif st.mode == "stop" then
        st.mode = "slow"
        log("%s : repart doucement %s après %.0f s d'arrêt : %s", who, forwards and "en marche avant" or "en recul", (t - (st.stopT or t)) / 1000, what)
    end
    if speed < maxSpeed then
        return speed
    end
    return nil
end

-- l'ensemble de root est-il arrêté par ses capteurs d'angles en ce moment ? Rend : arrêté (true), l'engin vu (nil si
-- ce n'en est pas un), le sens demandé (true = marche avant), depuis combien de secondes, le nom de ce qui est vu,
-- ce qui l'arrête : « tracteur » (ou son outil avant) ou « remorque »
function K.stopInfo(root)
    local st = root ~= nil and root.fpCorner or nil
    if st == nil or st.mode ~= "stop" or st.seenT == nil then
        return false
    end
    local t = now()
    if t < st.seenT or t - st.seenT > K.STALE_MS then
        return false
    end
    return true, st.stopObject, st.forwards, (t - (st.stopT or t)) / 1000, st.stopName, st.stopPart
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement : toute la conduite passe par AutoDrive.driveInDirection
-- ------------------------------------------------------------------------------------------------------------
local baseDriveInDirection = AutoDrive.driveInDirection
function AutoDrive.driveInDirection(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
    if allowedToDrive and maxSpeed ~= nil and maxSpeed > 0 and self ~= nil and self.fpCornerOff ~= true then
        local ok, result
        if FarmPilotCall ~= nil then
            ok, result = FarmPilotCall(K.cap, self, moveForwards ~= false, maxSpeed)
        else
            ok, result = pcall(K.cap, self, moveForwards ~= false, maxSpeed)
        end
        if not ok then
            self.fpCornerOff = true -- le capteur est coupé pour ce véhicule, il roule comme avant
        elseif result == false then
            allowedToDrive = false
        elseif result ~= nil then
            maxSpeed = result
        end
    end
    return baseDriveInDirection(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
end

