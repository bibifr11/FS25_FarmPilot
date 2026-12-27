-- ============================================================================================================
-- FarmPilot : FieldWorkTaskWayClear.lua
-- Travail au champ : machine arrêtée pour de bon devant un engin (« Obstacle au demi-tour », « Obstacle ») : reprise
-- dès que la voie est libre, là où elle s'est arrêtée.
-- 27/12/2026
--
-- (27/12 10h53, 1.8.4.3, champ 27, OptiTraxx : benne partie à 10:53:50, capteur de dégagement « 10 m et plus », mais
-- « obstacle devant » au même point (99.1, -136.6) aux essais de 10:54:00 et 10:54:10 ; repartie en 2 s après un arrêt
-- et une remise en marche.) Le capteur avant (ADSensor.pollInfo) ne mesure qu'un appel sur 10 et rend la mesure
-- d'avant. Dans ces deux états il n'était lu qu'une fois par essai, toutes les 10 s : il rendait encore la benne partie.
-- Chaque essai visait aussi un point plus loin (826 puis 827... 835) : le rang était laissé.
--
-- Règles :
-- - capteur lu à chaque image pendant le blocage, comme pendant l'attente ;
-- - plus rien vu pendant OBSTACLE_CLEAR ms et plus rien à l'endroit des obstacles notés depuis l'arrêt (2 contrôles de
--   suite) : ces obstacles sont oubliés et la machine reprend au point où elle s'est arrêtée la première fois ;
-- - engin conduit (ouvrier, AutoDrive, joueur) toujours là : la machine attend sur place et lui redemande de libérer
--   le passage toutes les RETRY ms, sans viser un point plus loin, pendant WAY_HOLD ms au plus, puis contournement comme
--   avant ;
-- - engin garé que personne ne conduit, objet fixe (arbre, poteau, mur) : contournement comme avant. Vigne et
--   ensileuse : rien de changé.
--
-- Branché par : enveloppes sur FieldWorkTask.onObstacle, .updateObstacle et .startLeg ; registerPlan.lua (en dernier).
-- ============================================================================================================

local T = FieldWorkTask
local log = FieldWorkTask.log

T.WAY_CHECK = 1000    -- ms entre deux contrôles de l'endroit
T.WAY_VEHICLE = 0.5   -- m de plus que le rayon de l'obstacle : engin encore là
T.WAY_NEAR = 15       -- m : obstacles notés au même endroit que celui qui arrête la machine
T.WAY_HOLD = 90000    -- ms d'attente au plus devant un engin conduit, puis contournement comme avant
T.WAY_RESUMES = 2     -- reprises au plus au même point sans avancer (objet que le contrôle de l'endroit ne voit pas)

local function handled(task)
    return task.chopper == nil and (task.opts == nil or task.opts.vineRows == nil)
end

-- ------------------------------------------------------------------------------------------------------------
-- Point du premier arrêt
-- ------------------------------------------------------------------------------------------------------------
local baseOnObstacle = T.onObstacle
function T:onObstacle(o)
    local idx, leg = self.idx, self.leg
    local first = self.wayStop == nil or (leg ~= nil and not leg.virtual)
    baseOnObstacle(self, o)
    if self.obs == nil or self.obs.o == nil or not handled(self) or not first then
        return
    end
    local known = {}
    for _, z in ipairs(self.obstacleZones or {}) do
        known[z] = true
    end
    self.wayStop = { idx = idx, known = known, t = self.io:now() }
end

-- le travail a repris sur le plan : arrêt fini
local baseStartLeg = T.startLeg
function T:startLeg(leg)
    if leg ~= nil and not leg.virtual then
        self.wayStop = nil
    end
    return baseStartLeg(self, leg)
end

-- ------------------------------------------------------------------------------------------------------------
-- Voie libre
-- ------------------------------------------------------------------------------------------------------------
-- engin (hors l'attelage de la machine) à moins de r m du point ; conduit d'abord, sinon garé
local function vehicleAt(task, px, pz, r)
    local game = FarmPilotParts ~= nil and FarmPilotParts.FieldWorkTaskGame or nil
    local footprint = game ~= nil and game.footprint or nil
    if footprint == nil or g_currentMission == nil or g_currentMission.vehicleSystem == nil then
        return nil
    end
    local mine = task.vehicle.getRootVehicle ~= nil and task.vehicle:getRootVehicle() or task.vehicle
    local parked = nil
    for _, v in pairs(g_currentMission.vehicleSystem.vehicles or {}) do
        local root = v.getRootVehicle ~= nil and v:getRootVehicle() or v
        if root ~= mine and v.isDeleted ~= true then
            for _, p in ipairs(footprint(v) or {}) do
                if (p.x - px) ^ 2 + (p.z - pz) ^ 2 <= r * r then
                    if not T.isParked(v) then
                        return "engin"
                    end
                    parked = "gare"
                    break
                end
            end
        end
    end
    return parked
end

-- ce qui est en ce moment à un endroit : "fixe", "engin" (conduit), "gare" ou nil
local function whatAt(task, x, z, r)
    if FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil then
        local ok, what = pcall(FPPlanBorder.obstacleAt, x, z, r)
        if ok and what ~= nil then
            return "fixe"
        end
    end
    local ok, near = pcall(vehicleAt, task, x, z, r + T.WAY_VEHICLE)
    if not ok then
        return "engin"
    end
    return near
end

local function zoneRadius(z)
    return math.max(0.5, (z.radius or 0) - T.ZONE_MARGIN)
end

-- ce qui reste à l'endroit de l'obstacle et de ceux notés depuis l'arrêt
function T:wayHeld()
    local o = self.obs.o
    local held = whatAt(self, o.x, o.z, o.r or 1)
    for _, z in ipairs(self.obstacleZones or {}) do
        if held == "fixe" then
            break
        end
        if not self.wayStop.known[z] then
            local w = whatAt(self, z.x, z.z, zoneRadius(z))
            if w == "fixe" or w == "engin" or held == nil then
                held = w or held
            end
        end
    end
    return held
end

function T:wayResume(now)
    local ws, last = self.wayStop, self.wayLast
    if last ~= nil and math.abs(last.idx - ws.idx) <= 1 and now - last.t <= T.STUCK_MEMORY then
        if last.count >= T.WAY_RESUMES then
            return false
        end
        last.count, last.t = last.count + 1, now
    else
        self.wayLast = { idx = ws.idx, count = 1, t = now }
    end
    local o, keep, gone = self.obs.o, {}, 0
    for _, z in ipairs(self.obstacleZones or {}) do
        -- obstacle noté avant cet arrêt : gardé, sauf tout près et plus rien à son endroit
        if ws.known[z] and ((z.x - o.x) ^ 2 + (z.z - o.z) ^ 2 > T.WAY_NEAR ^ 2 or whatAt(self, z.x, z.z, zoneRadius(z)) ~= nil) then
            keep[#keep + 1] = z
        else
            gone = gone + 1
        end
    end
    self.obstacleZones, self.sightings = keep, {}
    self.blockStill, self.blockedAtPos, self.blockedReal = nil, nil, nil
    self.wayStop = nil
    log("%s : voie libre, plus rien en (%.1f, %.1f) : %d obstacle(s) oublié(s), reprise au point %d où elle s'est arrêtée", self:name(),
        o.x, o.z, gone, ws.idx)
    self:resetDriving()
    if self.an.down[ws.idx - 1] then
        self.obs.inTurn = false
        self:startJoin(ws.idx, self.obstacleZones, "voie libre")
        return true
    end
    -- arrêtée pendant un demi-tour : manœuvre calculée d'ici vers le rang suivant
    local L = self.an.nextLower[math.max(1, ws.idx - 1)]
    if L == nil then
        self.obs = nil
        self.idx = #self.wps + 1
        self:setState("fin")
    elseif not self:catalogDetour(L) then
        self:startJoin(math.min(L + 1, #self.wps), self.obstacleZones, "voie libre")
    end
    return true
end

local baseUpdateObstacle = T.updateObstacle
function T:updateObstacle(dt)
    local ob, ws = self.obs, self.wayStop
    if ob == nil or ob.o == nil or ob.o.x == nil or ob.invalid ~= nil or ws == nil or not handled(self)
        or (self.state ~= "obstacle_demi_tour" and self.state ~= "bloque") then
        return baseUpdateObstacle(self, dt)
    end
    local now = self.io:now()
    if ob.waySeen == nil or self.io:obstacle(false) ~= nil then
        ob.waySeen = now
    elseif now - ob.waySeen >= T.OBSTACLE_CLEAR and now - (ob.wayAt or -1e9) >= T.WAY_CHECK then
        ob.wayAt = now
        ob.wayFree = self:wayHeld() == nil and (ob.wayFree or 0) + 1 or 0
        if ob.wayFree >= 2 and self:wayResume(now) then
            return
        end
    end
    if now - (ob.blockedSince or now) >= T.RETRY and now - ws.t < T.WAY_HOLD and self:wayHeld() == "engin" then
        self.io:hold(dt)
        self:blocked(ob.inTurn and "Obstacle au demi-tour" or "Obstacle sur le rang")
        return
    end
    return baseUpdateObstacle(self, dt)
end
