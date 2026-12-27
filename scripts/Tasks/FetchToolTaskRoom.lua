-- [morceau] Room : place pour manœuvrer et blocage. Suite de FetchToolTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADFetchToolTask = nil end -- [morceau]
local fpp = FarmPilotParts.FetchToolTask -- [morceau]
local ownTrain = fpp.ownTrain -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- (27/11) Créneau en face d'un outil avant posé sur un porteur (Tasks/FetchFrontToolShunt.lua)
-- ------------------------------------------------------------------------------------------------------------
-- true : calcul du créneau commencé (état STATE_SHUNT)
function ADFetchToolTask:shuntStart()
    if ADFrontShunt == nil or not ADFrontShunt.allowed(self) then
        return false
    end
    local _, hitch = self:getJoints()
    local ok, started = FarmPilotCall(ADFrontShunt.start, self, hitch)
    if not ok or not started then
        self.shunt = nil
        return false
    end
    self:setState(ADFetchToolTask.STATE_SHUNT)
    return true
end

-- calcul étalé sur plusieurs images ; trouvé : roulé comme un chemin (arrêté dessus : nouveau calcul) ; rien : la
-- suite d'avant (déplacements tout droit, puis échec)
function ADFetchToolTask:shuntUpdate(dt)
    self:holdVehicle(dt)
    local ok, points = FarmPilotCall(ADFrontShunt.update, self)
    if ok and points == nil then
        return
    end
    self.shunt = nil
    if ok and type(points) == "table" and #points > 0 then
        self.vehicle.ad.drivePathModule:setWayPoints(points)
        self.onCurve = true
        self.curveStuck = 0
        self:setState(ADFetchToolTask.STATE_DRIVING)
        return
    end
    if self:startRoom() then
        return
    end
    self:finish("noPath")
end

-- (09/11) pas de chemin jusque devant l'outil : tout droit en avant (en arrière si l'avant est bloqué), puis nouveau
-- calcul ; false si c'est déjà fait ROOM_MOVES fois ou si les deux côtés sont bloqués
function ADFetchToolTask:startRoom()
    if self.roomMoves >= ADFetchToolTask.ROOM_MOVES then
        return false
    end
    local v = self.vehicle
    local frontBlocked = v.ad.sensors ~= nil and v.ad.sensors.frontSensor ~= nil and v.ad.sensors.frontSensor:pollInfo() == true
    local backBlocked = v.ad.collisionDetectionModule:checkReverseCollision() == true
    -- (30/11) place vraiment libre de chaque côté (bâtiments, silos, outils posés) : il partait tout droit 10 m devant
    -- lui, dans le fond de la cour ou contre un angle de bâtiment ; le côté le plus libre, au plus ROOM_DISTANCE
    local ahead, behind = ADFetchToolTask.ROOM_DISTANCE, ADFetchToolTask.ROOM_DISTANCE
    if ADNoseIn ~= nil and ADNoseIn.freeLength ~= nil then
        local ignore = { self.tool }
        local front = ADAutonomousManager.frontObject ~= nil and ADAutonomousManager.frontObject(v) or nil
        local okA, a = FarmPilotCall(ADNoseIn.freeLength, v, 1, ADFetchToolTask.ROOM_DISTANCE + 1, front, ignore)
        local okB, b = FarmPilotCall(ADNoseIn.freeLength, v, -1, ADFetchToolTask.ROOM_DISTANCE + 1, nil, ignore)
        ahead = okA and a or ahead
        behind = okB and b or behind
    end
    if frontBlocked then
        ahead = 0
    end
    if backBlocked then
        behind = 0
    end
    local dir = ahead >= behind and 1 or -1
    local free = math.max(ahead, behind)
    if free < ADFetchToolTask.ROOM_MIN then
        ADAutonomousManager.log("%s : pas de chemin devant l'outil, pas la place de bouger (libre %.0f m devant, %.0f m derrière)", tostring(v.ad.stateModule:getName()), ahead, behind)
        self.roomMoves = ADFetchToolTask.ROOM_MOVES
        return false
    end
    self.roomMoves = self.roomMoves + 1
    self.roomDir = dir
    self.roomDistance = math.min(ADFetchToolTask.ROOM_DISTANCE, free - 1)
    local x, _, z = getWorldTranslation(v.components[1].node)
    self.roomStart = { x = x, z = z }
    local tx, ty, tz = AutoDrive.localToWorld(v, 0, 0, 100 * dir)
    self.roomTarget = { x = tx, y = ty, z = tz }
    self.roomBlockedTime = 0
    v.ad.specialDrivingModule:releaseVehicle()
    ADAutonomousManager.log("%s : pas de chemin devant l'outil, on %s de %d m tout droit puis nouveau calcul (%d/%d ; libre %.0f m devant, %.0f m derrière)", tostring(v.ad.stateModule:getName()),
        dir > 0 and "avance" or "recule", self.roomDistance, self.roomMoves, ADFetchToolTask.ROOM_MOVES, ahead, behind)
    self:setState(ADFetchToolTask.STATE_ROOM)
    return true
end

function ADFetchToolTask:updateRoom(dt)
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule
    local x, _, z = getWorldTranslation(v.components[1].node)
    local done = MathUtil.vector2Length(x - self.roomStart.x, z - self.roomStart.z)
    local blocked
    if self.roomDir > 0 then
        blocked = v.ad.sensors ~= nil and v.ad.sensors.frontSensor ~= nil and v.ad.sensors.frontSensor:pollInfo() == true
    else
        blocked = v.ad.collisionDetectionModule:checkReverseCollision() == true
    end
    self.roomBlockedTime = blocked and self.roomBlockedTime + dt or 0
    if done >= (self.roomDistance or ADFetchToolTask.ROOM_DISTANCE) or self.roomBlockedTime >= ADFetchToolTask.ROOM_BLOCKED or self.timer >= ADFetchToolTask.ROOM_TIMEOUT then
        ADAutonomousManager.log("%s : %.1f m faits%s, nouveau calcul", tostring(v.ad.stateModule:getName()), done, blocked and " (obstacle)" or "")
        self:holdVehicle(dt)
        self:setState(ADFetchToolTask.STATE_PLAN)
        return
    end
    if blocked then
        self:holdVehicle(dt)
    elseif self.roomDir > 0 then
        sdm:driveToPoint(dt, self.roomTarget, ADFetchToolTask.ROOM_SPEED, false, 0.6, ADFetchToolTask.ROOM_SPEED, true)
    else
        -- même marche arrière que vers l'outil (reverseTo), vers un point loin derrière, tout droit
        sdm.reverseNode = sdm:getReverseNode()
        if sdm.reverseNode == nil then
            self:holdVehicle(dt)
            self:setState(ADFetchToolTask.STATE_PLAN)
            return
        end
        sdm.reverseTarget = self.roomTarget
        sdm.currentWayPointIndex = 0
        sdm.wayPoints = {}
        sdm:getBasicStates()
        sdm:reverseToPoint(dt, ADFetchToolTask.ROOM_SPEED)
    end
end

function ADFetchToolTask:reverseTo(dt, hitch, maxSpeed, distance)
    local sdm = self.vehicle.ad.specialDrivingModule
    sdm.reverseNode = sdm:getReverseNode()
    if sdm.reverseNode == nil then
        self:finish("noJoint")
        return
    end
    if self.aimHitch or (distance ~= nil and distance <= ADFetchToolTask.HITCH_AIM) then
        -- (10/11) derniers mètres, ou outil qui a bougé (pas dans l'axe) : on vise le point d'attelage de l'outil
        -- lui-même ; l'attelage du tracteur, derrière lui dans son axe, y arrive même sans être aligné sur l'outil
        sdm.reverseTarget = { x = hitch.x, y = hitch.y, z = hitch.z }
    else
        -- point de l'axe de l'outil, LOOK_AHEAD m derrière le tracteur (projeté sur l'axe) : le tracteur rejoint l'axe
        -- et s'aligne dessus en reculant, au lieu de viser un point fixe (écart de côté à l'arrivée)
        local rx, _, rz = getWorldTranslation(sdm.reverseNode)
        local along = (rx - hitch.x) * hitch.dirX + (rz - hitch.z) * hitch.dirZ
        local aim = math.max(along - ADFetchToolTask.LOOK_AHEAD, -ADFetchToolTask.AIM_BEHIND)
        sdm.reverseTarget = { x = hitch.x + hitch.dirX * aim, y = hitch.y, z = hitch.z + hitch.dirZ * aim }
    end
    sdm.currentWayPointIndex = 0
    sdm.wayPoints = {}
    sdm:getBasicStates()
    sdm:reverseToPoint(dt, maxSpeed)
end

-- coincé sur la courbe d'entrée (AutonomousMode:onDriveStuck) : elle est lâchée à la prochaine image ; true si
-- c'est bien la courbe qui est suivie
-- (27/11) élan avant la place devant l'outil : nil si les PATHFINDER_TARGET_DISTANCE m habituels sont libres, sinon la
-- longueur libre (1 m au moins) ; un véhicule garé dans l'axe de l'outil, au-delà de la place, le raccourcit
function ADFetchToolTask:freeRunUp(hitch, front)
    local full = (PathFinderModule ~= nil and PathFinderModule.PATHFINDER_TARGET_DISTANCE) or 7
    local length = (self.vehicle.size ~= nil and self.vehicle.size.length) or 6
    local width = (self.vehicle.size ~= nil and self.vehicle.size.width) or 3
    local d = (front.x - hitch.x) * hitch.dirX + (front.z - hitch.z) * hitch.dirZ
    local rear = length / 2 + ADFetchToolTask.CORRIDOR_FRONT_GAP
    local halfWidth = width / 2 + ADFetchToolTask.CORRIDOR_MARGIN
    local own = ownTrain(self.vehicle, self.tool)
    local nearest, who = nil, nil
    for _, v in pairs(AutoDrive.getAllVehicles ~= nil and AutoDrive.getAllVehicles() or {}) do
        if not own[v] then
            local ok, u = FarmPilotCall(ADFetchToolTask.corridorAlong, v, hitch, d, d + full + rear, halfWidth)
            if ok and u ~= nil and (nearest == nil or u < nearest) then
                nearest, who = u, v
            end
        end
    end
    if nearest == nil then
        return nil
    end
    local runUp = math.max(1, math.min(full, math.floor(nearest - d - rear)))
    ADAutonomousManager.log("%s : « %s » garé à %.1f m derrière la place devant « %s » : élan de %d m au lieu de %d m",
        tostring(self.vehicle.ad.stateModule:getName()), ADAutonomousManager.toolLabel ~= nil and ADAutonomousManager.toolLabel(who) or "?",
        nearest - d, ADAutonomousManager.toolLabel(self.tool), runUp, full)
    return runUp
end

-- (27/11) arrêté sur le chemin vers l'outil par un obstacle qui ne part pas (véhicule garé) : nouveau calcul d'ici,
-- BLOCKED_REPLANS fois au plus, puis « pas de chemin » (il attendait sans fin « en file derrière »)
-- (30/11) arrêté pour n'importe quelle raison (angle de bâtiment, outil posé à côté, capteur avant) : compté aussi, il
-- attendait sans fin quand ce n'était pas le module d'approche qui l'arrêtait ; seul un véhicule qui roule (il va
-- partir : croisement, file) ne compte pas
ADFetchToolTask.MOVING_SPEED = 0.5 / 3.6    -- m/s : un véhicule plus rapide que ça est en marche
function ADFetchToolTask:blockerOf()
    local am = self.vehicle.ad.approachModule
    local hit = am ~= nil and am.getHit ~= nil and am:getHit() or nil
    local object = hit ~= nil and hit.object or nil
    local root = object ~= nil and object.getRootVehicle ~= nil and object:getRootVehicle() or object
    local moving = root ~= nil and type(root) == "table" and math.abs((root.lastSpeedReal or 0) * 1000) > ADFetchToolTask.MOVING_SPEED
    local name = root ~= nil and type(root) == "table" and ADAutonomousManager.toolLabel ~= nil and ADAutonomousManager.toolLabel(root) or (hit ~= nil and tostring(hit.name)) or nil
    if name == nil then
        local sensor = self.vehicle.ad.sensors ~= nil and self.vehicle.ad.sensors.frontSensor or nil
        if sensor ~= nil and sensor:pollInfo() == true then
            name = "objet fixe devant (capteur avant)"
        else
            name = "raison inconnue (rien vu devant)"
        end
    end
    return name, moving
end

function ADFetchToolTask:updateBlocked(dt)
    local stopped = math.abs(self.vehicle.lastSpeedReal or 0) < 0.0003
    if not stopped then
        self.blockedTime = 0
        return false
    end
    self.blockedTime = (self.blockedTime or 0) + dt
    if self.blockedTime < ADFetchToolTask.BLOCKED_TIME then
        return false
    end
    local name, moving = self:blockerOf()
    local c = self.vehicle.ad.intersection
    -- retenu au croisement, ou il attend la zone d'un autre (AutonomousYardZone.lua) : une vraie attente, pas un blocage
    if moving or (c ~= nil and (c.holding or c.waited)) or self.vehicle.ad.fpYardWait ~= nil then
        self.blockedTime = ADFetchToolTask.BLOCKED_TIME / 2 -- il attend un véhicule qui roule : on regarde de nouveau un peu plus tard
        return false
    end
    self.blockedTime = 0
    self.blockedReplans = (self.blockedReplans or 0) + 1
    if self.blockedReplans > ADFetchToolTask.BLOCKED_REPLANS then
        ADAutonomousManager.log("%s : toujours arrêté par « %s » sur le chemin vers « %s » : pas de chemin", tostring(self.vehicle.ad.stateModule:getName()),
            name, ADAutonomousManager.toolLabel(self.tool))
        self:finish("noPath")
        return true
    end
    ADAutonomousManager.log("%s : arrêté %d s par « %s » sur le chemin vers « %s » : nouveau calcul d'ici (%d/%d)", tostring(self.vehicle.ad.stateModule:getName()),
        ADFetchToolTask.BLOCKED_TIME / 1000, name, ADAutonomousManager.toolLabel(self.tool), self.blockedReplans, ADFetchToolTask.BLOCKED_REPLANS)
    self.onCurve = false
    self.driveStuck = nil
    self:setState(ADFetchToolTask.STATE_PLAN)
    return true
end

function ADFetchToolTask:onDriveStuck()
    if self.state == ADFetchToolTask.STATE_DRIVING and self.onCurve then
        self.driveStuck = true
        return true
    end
    return false
end
