-- [morceau] Grab : approche et prise de la balle. Suite de BaleCollectTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADBaleCollectTask = nil end -- [morceau]
local fpp = FarmPilotParts.BaleCollectTask -- [morceau]
local log, angleBetween, signedAngle = fpp.log, fpp.angleBetween, fpp.signedAngle -- [morceau]

function ADBaleCollectTask:updateDrive(dt)
    if not self:targetStillValid(dt) then
        self:holdVehicle(dt)
        self.target = nil
        self:claim(nil)
        self:setState("find")
        return
    end
    local dpm = self.vehicle.ad.drivePathModule
    if dpm:isTargetReached() then
        self:startApproach()
        return
    end
    if self.timer >= ADBaleCollectTask.DRIVE_TIMEOUT then
        self:holdVehicle(dt)
        self:missed("chemin trop long")
        return
    end
    dpm:update(dt)
end

function ADBaleCollectTask:startApproach()
    self.stuckTimer = 0
    self.bestLateral = nil
    self.lineMaxSpeed = 0
    local dist = self.target ~= nil and self:distanceTo(self.target) or 0
    self.approachTimeout = ADBaleCollectTask.APPROACH_TIMEOUT + dist / (ADBaleCollectTask.FAR_SPEED / 3.6) * 1000
    self:setState("approach")
end

-- pas de chemin : tout droit vers la balle, sur la ligne qui passe par le tracteur ; même suivi de l'ensemble
function ADBaleCollectTask:startDirect(why)
    if self.target == nil then
        return false
    end
    local line = self:makeLine(self.target)
    if line == nil then
        return false
    end
    self.line = line
    local _, _, _, hx, hz = self:tractorPose()
    log("%s : %s : approche directe, tout droit vers la balle à %.0f m (sens %+.0f°, suivi de l'ensemble)", self:name(), tostring(why),
        self:distanceTo(self.target), signedAngle(hx, hz, line.dx, line.dz))
    self:startApproach()
    return true
end

-- sur la ligne : point suivi devant le tracteur, décalé de l'écart du bras dû à la remorque ; le bras passe sur la balle
function ADBaleCollectTask:updateApproach(dt)
    local line = self.line
    if not self:targetStillValid(dt) then
        -- prise entre deux contrôles, ou plus à prendre
        self:holdVehicle(dt)
        self.target = nil
        self:claim(nil)
        self:setState("find")
        return
    end
    local gxw, _, gzw = self:grabPosition()
    local along = (gxw - line.bx) * line.dx + (gzw - line.bz) * line.dz
    -- écart au point visé (décalage de visée compris) pour le suivi ; à la balle pour la trace
    local lateral = (gxw - (line.tx or line.bx)) * line.sx + (gzw - (line.tz or line.bz)) * line.sz
    local baleLateral = (gxw - line.bx) * line.sx + (gzw - line.bz) * line.sz
    if math.abs(along) < 2 and (self.bestLateral == nil or math.abs(baleLateral) < math.abs(self.bestLateral)) then
        self.bestLateral = baleLateral
    end
    local kmh = self:speedKmh()
    self.lineMaxSpeed = math.max(self.lineMaxSpeed or 0, kmh)
    if along > ADBaleCollectTask.PASS_BEYOND then
        self:holdVehicle(dt)
        self:missed(string.format("bras passé à %.1f m de la balle, à %.1f km/h", math.abs(self.bestLateral or baleLateral), kmh))
        return
    end
    if self.timer >= (self.approachTimeout or ADBaleCollectTask.APPROACH_TIMEOUT) then
        self:holdVehicle(dt)
        self:missed("délai dépassé sur la ligne d'approche")
        return
    end
    if math.abs(self.vehicle.lastSpeedReal or 0) < 0.0003 then
        self.stuckTimer = self.stuckTimer + dt
        if self.stuckTimer >= ADBaleCollectTask.STUCK_TIME then
            self:holdVehicle(dt)
            self:missed("bloqué sur la ligne d'approche")
            return
        end
    else
        self.stuckTimer = 0
    end
    local tx, ty, tz, hx, hz = self:tractorPose()
    local s = (tx - line.p0x) * line.dx + (tz - line.p0z) * line.dz
    -- ensemble : l'écart du bras qui ne vient pas du tracteur (remorque en biais, virage coupé) se résorbe tout seul
    -- en ligne droite, sur ARM_DECAY m environ ; la part qui resterait quand le bras arrive à la balle est corrigée
    -- en visant d'autant de l'autre côté de la ligne (seulement tracteur à peu près dans l'axe et bras avant la balle)
    local shift = 0
    if along < 0 and angleBetween(hx, hz, line.dx, line.dz) <= ADBaleCollectTask.ARM_HEADING_MAX then
        local tractorLateral = (tx - line.p0x) * line.sx + (tz - line.p0z) * line.sz
        shift = -ADBaleCollectTask.ARM_GAIN * (lateral - tractorLateral) * math.exp(along / ADBaleCollectTask.ARM_DECAY)
        shift = math.max(-ADBaleCollectTask.ARM_SHIFT_MAX, math.min(ADBaleCollectTask.ARM_SHIFT_MAX, shift))
    end
    local look = math.max(ADBaleCollectTask.LINE_LOOKAHEAD, kmh / 3.6 * ADBaleCollectTask.LOOKAHEAD_TIME)
    local cx = line.p0x + line.dx * (s + look) + line.sx * shift
    local cz = line.p0z + line.dz * (s + look) + line.sz * shift
    local speed = ADBaleCollectTask.APPROACH_SPEED
    if along < -ADBaleCollectTask.FAR_DISTANCE then
        speed = ADBaleCollectTask.FAR_SPEED
    end
    self.lastLateral, self.lastAlong = baleLateral, along
    -- sans contrôle de collision : les capteurs verraient la balle visée (et celles d'à côté) ; ralentissement
    -- seulement si le point suivi est très en biais, progressif
    self.vehicle.ad.specialDrivingModule:driveToPoint(dt, { x = cx, y = ty, z = cz }, speed, false, 0.5, speed, true,
        ADBaleCollectTask.LINE_SLOW_ANGLE, ADBaleCollectTask.LINE_SLOW_FACTOR)
end

--[==[ Mis de côté (15/11) : point suivi sur la ligne au nez du tracteur seulement, coupure à 30 % dès 30° (2 km/h)
    local tx, ty, tz = self:tractorPose()
    local s = (tx - line.p0x) * line.dx + (tz - line.p0z) * line.dz
    local cx = line.p0x + line.dx * (s + ADBaleCollectTask.LINE_LOOKAHEAD)
    local cz = line.p0z + line.dz * (s + ADBaleCollectTask.LINE_LOOKAHEAD)
    local speed = ADBaleCollectTask.APPROACH_SPEED
    if along < -ADBaleCollectTask.FAR_DISTANCE then
        speed = ADBaleCollectTask.FAR_SPEED
    end
    -- sans contrôle de collision : les capteurs verraient la balle visée (et celles d'à côté)
    self.vehicle.ad.specialDrivingModule:driveToPoint(dt, { x = cx, y = ty, z = cz }, speed, false, 0.5, speed, true)
]==]

-- ------------------------------------------------------------------------------------------------------------
-- (15/11) Chargement en roulant
-- ------------------------------------------------------------------------------------------------------------
-- le bras vient d'attraper une balle : trace (vitesse, écart du bras), puis chargement ; depuis la ligne d'approche,
-- il continue tout droit sur la ligne pendant le chargement
function ADBaleCollectTask:startGrab()
    local fromLine = self.state == "approach" and self.line ~= nil
    if self.wrapper then
        -- (15/11) enrubanneuse : suivi de la balle jusqu'à sa pose (updateWrapGrab)
        self.wrapInfo = { start = g_time or 0, finishedTime = 0, noFilmTime = 0 }
        self.nudge = nil
    end
    if fromLine then
        local secs = ((g_time or 0) - (self.chosenAt or g_time or 0)) / 1000
        log(self.wrapper and "%s : balle prise par l'enrubanneuse à %.1f km/h (%.1f au plus sur la ligne), bras à %.2f m de la balle visée (%.1f m avant), %.0f s depuis le choix"
            or "%s : balle attrapée à %.1f km/h (%.1f au plus sur la ligne), bras à %.2f m de la balle visée (%.1f m avant), %.0f s depuis le choix",
            self:name(), self:speedKmh(), self.lineMaxSpeed or 0, math.abs(self.lastLateral or 0), -(self.lastAlong or 0), secs)
        local tx, _, tz = self:tractorPose()
        self.rollLine = self.line
        self.rollStart = { x = tx, z = tz }
        self.rollCheckTimer = ADBaleCollectTask.GRAB_CHECK_INTERVAL
    else
        self.rollLine = nil
    end
    self:setState("grab")
end

-- tout droit pendant le chargement, GRAB_ROLL m au plus ; false = arrêt (ligne finie, balle devant, bord du champ)
function ADBaleCollectTask:updateGrabRoll(dt)
    local line = self.rollLine
    if line == nil then
        return false
    end
    local tx, ty, tz, hx, hz = self:tractorPose()
    local roll = self.wrapper and ADBaleCollectTask.WRAP_ROLL or ADBaleCollectTask.GRAB_ROLL
    if MathUtil.vector2Length(tx - self.rollStart.x, tz - self.rollStart.z) >= roll then
        self.rollLine = nil
        return false
    end
    self.rollCheckTimer = (self.rollCheckTimer or 0) + dt
    if self.rollCheckTimer >= ADBaleCollectTask.GRAB_CHECK_INTERVAL then
        self.rollCheckTimer = 0
        local okB, blocked = FarmPilotCall(self.rollBlocked, self, tx, tz, hx, hz)
        if not okB or blocked then
            self.rollLine = nil
            return false
        end
    end
    local s = (tx - line.p0x) * line.dx + (tz - line.p0z) * line.dz
    local cx = line.p0x + line.dx * (s + ADBaleCollectTask.LINE_LOOKAHEAD)
    local cz = line.p0z + line.dz * (s + ADBaleCollectTask.LINE_LOOKAHEAD)
    local speed = ADBaleCollectTask.GRAB_SPEED
    self.vehicle.ad.specialDrivingModule:driveToPoint(dt, { x = cx, y = ty, z = cz }, speed, false, 0.5, speed, true,
        ADBaleCollectTask.LINE_SLOW_ANGLE, ADBaleCollectTask.LINE_SLOW_FACTOR)
    return true
end

-- arrêt pendant le chargement : balle juste devant le bras (il ne la prendrait pas, occupé) ou devant le tracteur
-- (il la pousserait), ou bord du champ devant
function ADBaleCollectTask:rollBlocked(tx, tz, hx, hz)
    local front = (self.vehicle.size ~= nil and self.vehicle.size.length ~= nil and self.vehicle.size.length / 2) or 2.5
    if not self:isFieldPoint(tx + hx * (front + ADBaleCollectTask.GRAB_FIELD_AHEAD), tz + hz * (front + ADBaleCollectTask.GRAB_FIELD_AHEAD)) then
        return true
    end
    local list = self:obstacleBales()
    local ax, _, az = self:grabPosition()
    for _, c in ipairs(list) do
        local rx, rz = c.x - tx, c.z - tz
        local along = rx * hx + rz * hz
        if along > 0 and along <= front + ADBaleCollectTask.FRONT_LENGTH and math.abs(rx * hz - rz * hx) <= ADBaleCollectTask.BODY_HALF_WIDTH + 0.4 then
            return true
        end
        local qx, qz = c.x - ax, c.z - az
        local alongArm = qx * hx + qz * hz
        if alongArm > -0.5 and alongArm <= ADBaleCollectTask.GRAB_CLEAR and math.abs(qx * hz - qz * hx) <= ADBaleCollectTask.GRAB_CLEAR_SIDE then
            return true
        end
    end
    return false
end
