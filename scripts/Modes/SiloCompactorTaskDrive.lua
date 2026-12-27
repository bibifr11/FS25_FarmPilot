-- [morceau] Drive : tâche de tassage dans le silo. Suite de SiloCompactorTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADSiloJob, ADSiloTools = nil end -- [morceau]
local fpp = FarmPilotParts.SiloCompactorTask -- [morceau]
local log, nameOf, names = fpp.log, fpp.nameOf, fpp.names -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- (21/11) Dépli / repli des outils de silo (lame, rouleau) : même lecture que FieldWorkTaskUnfold.lua
-- ------------------------------------------------------------------------------------------------------------
ADSiloTools.FOLD_MIN = 1000             -- ms d'attente au moins (le mouvement commence à l'image suivante)
ADSiloTools.FOLD_TIMEOUT = 30000        -- ms au plus, puis suite (ATTENTION au journal)
ADSiloTools.names = names

-- ------------------------------------------------------------------------------------------------------------
-- Tâche du tasseur
-- ------------------------------------------------------------------------------------------------------------
SiloCompactTask = ADInheritsFrom(AbstractTask)

SiloCompactTask.STATE_IN = 1            -- aller dans le couloir (outil baissé)
SiloCompactTask.STATE_OUT = 2           -- retour à l'entrée (outil levé)
SiloCompactTask.STATE_TO_WAIT = 3
SiloCompactTask.STATE_WAITING = 4
SiloCompactTask.STATE_UNFOLD = 5        -- (21/11) dépli des outils avant la première descente, tracteur arrêté
SiloCompactTask.STATE_FOLD = 6          -- (21/11) repli des outils à la fin, tracteur arrêté

function SiloCompactTask:new(vehicle, silo)
    local o = SiloCompactTask:create()
    o.vehicle = vehicle
    o.silo = silo
    o.fpSiloCompact = true
    return o
end

SiloCompactTask.PUSH_DIFF = 0.3 -- m : tas plus haut côté entrée que côté fond = la lame pousse dans le fond

-- (21/11) recul dans l'axe du couloir
SiloCompactTask.BACK_LOOK = 4.5         -- m, point visé derrière le tracteur sur l'axe du couloir
SiloCompactTask.BACK_STEER_FULL = 45    -- ° vers le point visé pour braquer à fond (AIVehicleUtil.driveInDirection)
SiloCompactTask.BACK_STEER_MAX = 15     -- ° au plus vers le point visé : un tiers du braquage
SiloCompactTask.BACK_MAX_HEADING = 10   -- °, écart de cap avec l'axe : il se redresse
SiloCompactTask.BACK_MAX_OFFSET = 1     -- m, écart avec l'axe : il se redresse
SiloCompactTask.FIX_STOP_TIME = 2000    -- ms au plus pour s'arrêter avant de repartir en avant
SiloCompactTask.FIX_DIST = 6            -- m au plus en marche avant pour se redresser
SiloCompactTask.FIX_MIN_DIST = 1.5      -- m au moins, puis fin dès qu'il est droit (FIX_OK_HEADING)
SiloCompactTask.FIX_OK_HEADING = 3      -- °, cap redressé (l'écart avec l'axe se rattrape en reculant)
SiloCompactTask.FIX_MAX_TIME = 12000    -- ms au plus en marche avant
SiloCompactTask.FIX_SPEED = 4           -- km/h
SiloCompactTask.FIX_GRACE = 2           -- m de recul en plus de la marche avant faite, avant un autre redressement :
                                        -- il gagne toujours vers la sortie, jamais de va-et-vient qui l'enfonce
SiloCompactTask.FIX_LOOK = 25           -- m, point visé loin devant sur l'axe : il remet son cap droit sans
                                        -- partir de travers dans l'autre sens

-- couloirs selon la largeur de travail (refaits une fois les outils dépliés : la largeur Auto se mesure dépliée)
function SiloCompactTask:buildLanes()
    local v = self.vehicle
    local x, _, z = getWorldTranslation(v.components[1].node)
    local w = ADSiloTools.workWidth(v, self.cfg)
    local minAcross = w / 2 + ADSiloCompactor.WALL_MARGIN
    local maxAcross = self.g.width - minAcross
    self.lanes = {}
    if maxAcross <= minAcross then
        self.lanes = { self.g.width / 2 }
    else
        local n = math.max(1, math.ceil((maxAcross - minAcross) / (w * ADSiloCompactor.LANE_OVERLAP)) + 1)
        for i = 1, n do
            table.insert(self.lanes, minAcross + (maxAcross - minAcross) * (i - 1) / math.max(1, n - 1))
        end
    end
    local localAcross = ADSiloCompactor.toLocal(self.g, x, z)
    self.lane = 1
    for i, a in ipairs(self.lanes) do
        if math.abs(a - localAcross) < math.abs(self.lanes[self.lane] - localAcross) then
            self.lane = i
        end
    end
    self.laneWidth = w
end

function SiloCompactTask:setUp()
    local v = self.vehicle
    self.cfg = ADSiloJob.getCfg(v)
    local g0 = ADSiloCompactor.getGeometry(self.silo)
    local x, _, z = getWorldTranslation(v.components[1].node)
    local across, along = ADSiloCompactor.toLocal(g0, x, z)
    local flip
    if along < 0 or along > g0.length then
        flip = along > g0.length -- dehors : entrée = bout le plus proche
    else
        -- dedans : l'entrée est derrière lui s'il est entré en avant
        local dx, _, dz = AutoDrive.localDirectionToWorld(v, 0, 0, 1)
        flip = (dx * g0.vx + dz * g0.vz) < 0
    end
    self.g = ADSiloCompactor.getEntryGeometry(self.silo, flip)
    self.hasWall = ADSiloCompactor.hasBackWall(self.silo)
    self.reverseIn = self.cfg.dir == ADSiloJob.DIR_REVERSE
    -- (16/11) travail autonome : aller lame en tête lame baissée (pousse au fond ou égalise, choisi
    -- à chaque passage, voir decideBlade), retour en marche arrière lame levée ; le rouleau tasse dans les deux sens
    local blade = ADSiloTools.hasBlade(v)
    self.hasBladeTool = blade
    self.hasRollerTool = ADSiloTools.hasRoller(v)
    if blade and not self.hasWall and self.cfg.push == ADSiloJob.PUSH_WALL then
        log("%s : silo traversant, rien pour pousser contre : egalise seulement", nameOf(v))
    end
    if blade and self.cfg.push ~= ADSiloJob.PUSH_NONE then
        -- l'aller se fait lame en tête : marche avant lame devant, marche arrière lame derrière
        self.bladeFront = ADSiloTools.bladeAtFront(v) ~= false
        self.reverseIn = not self.bladeFront
    end
    -- bout de l'aller : mur moins outil et marge (silo à fond), bord du silo (traversant)
    if self.hasWall then
        self.inAlong = self.g.length - ADSiloCompactor.END_MARGIN - ADSiloTools.overhang(v, not self.reverseIn)
    else
        self.inAlong = self.g.length - 0.5
    end
    self.inAlong = math.max(4, self.inAlong)
    self.outAlong = -(ADSiloTools.overhang(v, self.reverseIn) + 3)
    -- couloirs
    self:buildLanes()
    self.silo.fpCompactor = v
    self.silo.fpLastTrailerTime = self.silo.fpLastTrailerTime or g_time
    self.fullMsgSent = false
    self.done = false
    local _, alongNow = ADSiloCompactor.toLocal(self.g, x, z)
    -- arrivé au fond (ancien lancement par un marqueur au fond) : il commence par ressortir
    local first = alongNow > 5 and SiloCompactTask.STATE_OUT or SiloCompactTask.STATE_IN
    -- (21/11) outils repliés : dépli d'abord, tracteur arrêté, puis premier état
    local folded = ADSiloTools.foldStep(v, true, g_time)
    if #folded > 0 then
        ADSiloTools.lower(v, false)
        self.foldStep = { unfold = true, start = g_time, nextState = first }
        self:setState(SiloCompactTask.STATE_UNFOLD)
        log("%s : outils replies (%s) : depli avant la premiere descente dans le couloir, tracteur arrete", nameOf(v), names(folded))
    else
        self:setState(first)
    end
    log("%s : tasse le silo (%s, %.0f x %.0f m, %d couloirs de %.1f m, entree %s, lame %s, %.0f t, tassage %d %%)", nameOf(v),
        self.hasWall and "a fond" or "traversant", self.g.width, self.g.length, #self.lanes, self.laneWidth or 0, self.reverseIn and "en marche arriere" or "en marche avant",
        not blade and "aucune" or (self.cfg.push == ADSiloJob.PUSH_NONE and "levee (tasse sans pousser)" or "pousse ou egalise selon le tas") .. (self.hasRollerTool and ", rouleau" or ""),
        (v.getTotalMass ~= nil and v:getTotalMass(false) or 0), ADSiloCompactor.getCompactedPercent(self.silo))
end

function SiloCompactTask:setState(state)
    local old = self.state
    self.state = state
    self.stateSince = g_time
    self.stuckTimer = 0
    self.enteredLane = false
    self.leftSilo = false
    self.backFix = nil
    self.backFixEnd = nil
    self.backFixCount = 0
    if state == SiloCompactTask.STATE_TO_WAIT and old ~= SiloCompactTask.STATE_TO_WAIT then
        self.waitPlace = nil
    end
    local v = self.vehicle
    -- (21/11) régime moteur au plus haut dans le silo (aller, retour, sortie), normal ailleurs
    ADSiloTools.setFullPower(v, state == SiloCompactTask.STATE_IN or state == SiloCompactTask.STATE_OUT or state == SiloCompactTask.STATE_TO_WAIT)
    if state == SiloCompactTask.STATE_IN then
        self.bladeMode, self.bladeHeight = self:decideBlade()
        ADSiloTools.setKind(v, "roller", true)
        ADSiloTools.setKind(v, "blade", self.bladeMode == "push" or self.bladeMode == "level")
    elseif state == SiloCompactTask.STATE_OUT then
        ADSiloTools.setKind(v, "blade", false) -- retour : lame levée, le rouleau continue de tasser
    elseif state == SiloCompactTask.STATE_TO_WAIT or state == SiloCompactTask.STATE_WAITING then
        if old == SiloCompactTask.STATE_IN or old == SiloCompactTask.STATE_OUT then
            ADSiloTools.lower(v, false)
        end
    end
end

-- hauteur du tas (m au-dessus du sol du silo) en un point du couloir ; nil si inconnue
function SiloCompactTask:heapAt(across, along)
    if DensityMapHeightUtil == nil or DensityMapHeightUtil.getHeightAtWorldPos == nil then
        return nil
    end
    local p = ADSiloCompactor.point(self.g, across, along)
    local ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, p.x, 0, p.z)
    local ok, y = pcall(DensityMapHeightUtil.getHeightAtWorldPos, p.x, ground, p.z)
    if not ok or y == nil then
        return nil
    end
    return math.max(0, y - ground)
end

-- passage lame baissée : « push » (pousser dans le fond), « level » (égaliser à la hauteur moyenne du tas), « up »
-- (lame levée) ou nil (pas de lame) ; et la hauteur de la lame au-dessus du sol
function SiloCompactTask:decideBlade()
    if not self.hasBladeTool then
        return nil, 0
    end
    if self.cfg.push == ADSiloJob.PUSH_NONE then
        return "up", 0
    end
    local across = self.lanes[self.lane]
    local L = self.inAlong
    local front, back, all, nF, nB = 0, 0, 0, 0, 0
    for i = 0, 4 do
        local hf = self:heapAt(across, L * (0.10 + 0.08 * i))
        local hb = self:heapAt(across, L * (0.58 + 0.08 * i))
        if hf ~= nil then front, nF = front + hf, nF + 1 end
        if hb ~= nil then back, nB = back + hb, nB + 1 end
    end
    local mode, height
    if nF == 0 or nB == 0 then
        -- hauteur du tas inconnue : comme avant (pousse si silo à fond)
        mode = self.hasWall and "push" or "level"
        height = self.cfg.blade
    else
        front, back = front / nF, back / nB
        all = (front + back) / 2
        if self.hasWall and (self.cfg.push == ADSiloJob.PUSH_WALL or front > back + SiloCompactTask.PUSH_DIFF) then
            mode, height = "push", self.cfg.blade
        else
            mode, height = "level", math.max(self.cfg.blade, all)
        end
        log("%s : couloir %d, tas %.2f m cote entree / %.2f m cote fond : %s (lame a %.2f m)", nameOf(self.vehicle), self.lane, front, back,
            mode == "push" and "pousse dans le fond" or "egalise", height)
    end
    return mode, height
end

-- dans le silo ou en train d'en sortir : les bennes attendent
function SiloCompactTask:isInSilo()
    if self.state == SiloCompactTask.STATE_IN or self.state == SiloCompactTask.STATE_OUT or self.state == SiloCompactTask.STATE_TO_WAIT then
        return true
    end
    return ADSiloCompactor.vehicleDistance(self.g, self.vehicle) <= 0
end

function SiloCompactTask:distanceTo(point)
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    return MathUtil.vector2Length(x - point.x, z - point.z)
end

function SiloCompactTask:isStuck(dt)
    if self.vehicle.lastSpeedReal ~= nil and self.vehicle.lastSpeedReal * 3600 < 0.5 then
        self.stuckTimer = self.stuckTimer + dt
    else
        self.stuckTimer = 0
    end
    return self.stuckTimer > ADSiloCompactor.STUCK_TIME or g_time - self.stateSince > ADSiloCompactor.LEG_MAX_TIME
end

-- (21/11) vitesse de tassage du réglage (km/h) ; en marche arrière 1 km/h de moins, SPEED_REV_MAX au plus
function SiloCompactTask:speedFwd()
    return (self.cfg ~= nil and self.cfg.speed) or ADSiloCompactor.SPEED_FWD
end

function SiloCompactTask:speedRev()
    return math.max(ADSiloJob.SPEEDS[1], math.min(ADSiloJob.SPEED_REV_MAX, self:speedFwd() - 1))
end

-- avance vers un point, en avant ou en arrière ; true = arrivé
function SiloCompactTask:go(dt, point, reverse, speed)
    local sdm = self.vehicle.ad.specialDrivingModule
    if reverse then
        local reached = sdm:reverseToTargetLocation(dt, point, speed or self:speedRev())
        return reached or self:distanceTo(point) < 2.5
    end
    sdm:driveToPoint(dt, point, speed or self:speedFwd(), false, 0.5, speed or self:speedFwd(), true)
    return self:distanceTo(point) < 2.5
end

SiloCompactTask.WAIT_ROAD_CLEAR = 8     -- (21/11) m, aucune route AutoDrive plus près de la place d'attente
SiloCompactTask.WAIT_ROAD_SCAN = 60     -- m, points du réseau regardés autour de la place

local function segDist(px, pz, ax, az, bx, bz)
    local dx, dz = bx - ax, bz - az
    local l2 = dx * dx + dz * dz
    local t = l2 > 0 and math.max(0, math.min(1, ((px - ax) * dx + (pz - az) * dz) / l2)) or 0
    local cx, cz = ax + dx * t, az + dz * t
    return math.sqrt((px - cx) ^ 2 + (pz - cz) ^ 2)
end

-- (21/11) distance de la route AutoDrive la plus proche (points et liaisons) ; math.huge si aucune
function SiloCompactTask.roadDistance(p)
    if ADGraphManager == nil or ADGraphManager.getWayPointsInRange == nil then
        return math.huge
    end
    local best = math.huge
    local ok, ids = FarmPilotCall(ADGraphManager.getWayPointsInRange, ADGraphManager, p, -1, SiloCompactTask.WAIT_ROAD_SCAN)
    for _, id in ipairs(ok and ids or {}) do
        local wp = ADGraphManager:getWayPointById(id)
        if wp ~= nil and wp.x ~= nil then
            best = math.min(best, MathUtil.vector2Length(wp.x - p.x, wp.z - p.z))
            for _, outId in pairs(wp.out or {}) do
                local o = ADGraphManager:getWayPointById(outId)
                if o ~= nil and o.x ~= nil then
                    best = math.min(best, segDist(p.x, p.z, wp.x, wp.z, o.x, o.z))
                end
            end
        end
    end
    return best
end

-- place « sur le côté » : le côté sans route à moins de WAIT_ROAD_CLEAR m (le plus loin des routes si les deux sont
-- libres) ; aucun côté libre : marqueur d'attente choisi s'il y en a un, sinon le côté le plus loin des routes
function SiloCompactTask:chooseWaitSide()
    local sides = {
        { name = "gauche", p = ADSiloCompactor.point(self.g, -ADSiloCompactor.WAIT_SIDE, -ADSiloCompactor.WAIT_ALONG) },
        { name = "droit", p = ADSiloCompactor.point(self.g, self.g.width + ADSiloCompactor.WAIT_SIDE, -ADSiloCompactor.WAIT_ALONG) } }
    for _, sd in ipairs(sides) do
        sd.road = math.min(1e6, SiloCompactTask.roadDistance(sd.p)) -- 1e6 : aucune route autour
    end
    local nearLeft = self.lanes[self.lane] < self.g.width / 2
    -- à égalité (aucune route des deux côtés), le côté du couloir comme avant
    table.sort(sides, function(a, b)
        if math.abs(a.road - b.road) < 0.01 then
            return (a.name == "gauche") == nearLeft
        end
        return a.road > b.road
    end)
    local best = sides[1]
    local function d(x) return x >= 1e6 and "aucune" or string.format("%.0f m", x) end
    local left = sides[1].name == "gauche" and sides[1] or sides[2]
    local right = sides[1].name == "droit" and sides[1] or sides[2]
    if best.road < SiloCompactTask.WAIT_ROAD_CLEAR then
        local m = ADSiloJob.markerPoint(self.cfg.marker)
        if m ~= nil then
            log("%s : place d'attente : route AutoDrive a moins de %d m des deux cotes (gauche %s, droit %s) : marqueur « %s »", nameOf(self.vehicle),
                SiloCompactTask.WAIT_ROAD_CLEAR, d(left.road), d(right.road), tostring(self.cfg.marker))
            return m
        end
        log("%s : ATTENTION place d'attente : route AutoDrive a moins de %d m des deux cotes, aucun marqueur d'attente : cote %s (route a %s)", nameOf(self.vehicle),
            SiloCompactTask.WAIT_ROAD_CLEAR, best.name, d(best.road))
        return best.p
    end
    log("%s : place d'attente cote %s de l'entree (route la plus proche %s, autre cote %s)", nameOf(self.vehicle), best.name, d(best.road), d(sides[2].road))
    return best.p
end

function SiloCompactTask:waitTarget()
    if self.cfg.wait == ADSiloJob.WAIT_MARKER then
        local p = ADSiloJob.markerPoint(self.cfg.marker)
        if p ~= nil and ADSiloCompactor.distanceTo(self.g, p.x, p.z) > 3 and ADSiloCompactor.distanceTo(self.g, p.x, p.z) < ADSiloJob.WAIT_MARKER_RANGE then
            return p
        end
    end
    -- (21/11) côté choisi une fois par sortie (setState remet le choix à zéro)
    if self.waitPlace == nil then
        self.waitPlace = self:chooseWaitSide()
    end
    return self.waitPlace
end

-- (21/11) position dans le couloir : avancée sur l'axe, écart avec l'axe (m), écart de cap (°) avec le sens où le
-- tracteur regarde quand il recule hors du silo (vers le fond)
function SiloCompactTask:laneState(across)
    local v = self.vehicle
    local x, _, z = getWorldTranslation(v.components[1].node)
    local a, along = ADSiloCompactor.toLocal(self.g, x, z)
    local fx, _, fz = AutoDrive.localDirectionToWorld(v, 0, 0, 1)
    local dot = fx * self.g.vx + fz * self.g.vz
    local cross = fx * self.g.vz - fz * self.g.vx
    return along, a - across, math.deg(math.atan2(cross, dot))
end

-- (21/11) recul dans l'axe du couloir jusqu'à toAlong (vers l'entrée) ; true = arrivé. Point visé à BACK_LOOK m
-- derrière sur l'axe, braquage limité ; trop de travers : arrêt, marche avant dans le couloir, puis recul
function SiloCompactTask:reverseInLane(dt, across, toAlong)
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule
    local T = SiloCompactTask
    local along, offset, heading = self:laneState(across)
    local fix = self.backFix
    if fix == nil and along <= toAlong + 0.5 then
        return true
    end
    -- après un redressement : recul d'au moins la marche avant faite + FIX_GRACE avant d'en refaire un (il gagne
    -- toujours vers la sortie, au plus un redressement tous les FIX_GRACE m)
    local grace = self.backFixEnd ~= nil and along > self.backFixEnd
    if fix == nil and not grace and (math.abs(heading) > T.BACK_MAX_HEADING or math.abs(offset) > T.BACK_MAX_OFFSET) then
        self.backFixCount = (self.backFixCount or 0) + 1
        fix = { stage = "stop", since = g_time, along = along, start = along }
        self.backFix = fix
        log("%s : recul couloir %d de travers (cap %.1f deg, ecart %.2f m de l'axe, a %.1f m de l'entree) : arret, marche avant dans le couloir pour se redresser (%d)",
            nameOf(v), self.lane, heading, offset, along, self.backFixCount)
    end
    if fix ~= nil then
        if fix.stage == "stop" then
            sdm:stopVehicle()
            sdm:update(dt)
            if (v.lastSpeedReal or 0) * 3600 < 0.5 or g_time - fix.since > T.FIX_STOP_TIME then
                fix.stage, fix.since, fix.along = "forward", g_time, along
            end
            return false
        end
        -- marche avant vers un point sur l'axe devant lui, sans dépasser le bout de l'aller
        local moved = along - fix.along
        local straight = math.abs(heading) <= T.FIX_OK_HEADING
        local done = moved >= T.FIX_DIST or (moved >= T.FIX_MIN_DIST and straight) or along >= self.inAlong - 0.5 or g_time - fix.since > T.FIX_MAX_TIME
        if done then
            log("%s : redresse de %.1f m en marche avant (cap %.1f deg, ecart %.2f m) : recul a nouveau", nameOf(v), moved, heading, offset)
            self.backFix = nil
            self.backFixEnd = fix.start - T.FIX_GRACE -- là où il avait commencé, moins FIX_GRACE
            self.stuckTimer = 0
            return false
        end
        local p = ADSiloCompactor.point(self.g, across, along + T.FIX_LOOK) -- direction seulement ; arrêt avant inAlong
        sdm:driveToPoint(dt, p, T.FIX_SPEED, false, 0.5, T.FIX_SPEED, true)
        return false
    end
    -- recul : point visé sur l'axe du couloir, derrière lui
    local cdm = v.ad.collisionDetectionModule
    if cdm ~= nil and cdm.checkReverseCollision ~= nil and cdm:checkReverseCollision() then
        sdm:stopAndHoldVehicle(dt)
        return false
    end
    local p = ADSiloCompactor.point(self.g, across, along - T.BACK_LOOK)
    local node = v.getAIDirectionNode ~= nil and v:getAIDirectionNode() or v.components[1].node
    local lx, lz = AutoDrive.getDriveDirection(v, p.x, p.y, p.z, node)
    lx, lz = -lx, -lz -- même convention que le recul seul d'AutoDrive (ADSpecialDrivingModule:reverseToPoint)
    local angle = math.deg(math.acos(math.max(-1, math.min(1, lz))))
    if angle > T.BACK_STEER_MAX then
        local a = math.rad(T.BACK_STEER_MAX)
        lx, lz = (lx >= 0 and 1 or -1) * math.sin(a), math.cos(a)
    end
    if sdm.releaseVehicle ~= nil then
        sdm:releaseVehicle()
    end
    if v.startMotor ~= nil and v.getIsMotorStarted ~= nil and not v:getIsMotorStarted() and (v.getCanMotorRun == nil or v:getCanMotorRun()) then
        v:startMotor()
    end
    local stored = AutoDrive.smootherDriving
    AutoDrive.smootherDriving = false
    AutoDrive.driveInDirection(v, dt, T.BACK_STEER_FULL, 0.4, 0.2, 20, true, false, lx, lz, self:speedRev(), 1)
    AutoDrive.smootherDriving = stored
    return false
end

-- (21/11) retour vers la sortie du silo : en marche arrière dans l'axe (aller en marche avant), sinon en avant
function SiloCompactTask:goOut(dt, across)
    if not self.reverseIn then
        return self:reverseInLane(dt, across, self.outAlong)
    end
    return self:go(dt, ADSiloCompactor.point(self.g, across, self.outAlong), false)
end

-- (21/11) tracteur et outils côté silo sortis du silo (bout ouvert de l'entrée)
function SiloCompactTask:isOutOfSilo()
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    local _, along = ADSiloCompactor.toLocal(self.g, x, z)
    return along + ADSiloTools.overhang(self.vehicle, not self.reverseIn) <= 0
end

-- (21/11) retour bloqué encore dans le silo : il reste dans l'axe de son couloir et continue de reculer (jamais de
-- demi-tour dans le silo) ; journal au plus une fois par STUCK_TIME
function SiloCompactTask:holdBackInLane(why)
    local v = self.vehicle
    self.stuckTimer = 0
    self.stateSince = g_time
    if self.backStuckLog == nil or g_time - self.backStuckLog >= ADSiloCompactor.STUCK_TIME then
        self.backStuckLog = g_time
        local cdm = v.ad ~= nil and v.ad.collisionDetectionModule or nil
        local okC, hit = false, nil
        if cdm ~= nil and cdm.checkReverseCollision ~= nil then
            okC, hit = FarmPilotCall(cdm.checkReverseCollision, cdm)
        end
        log("%s : %s bloque dans le silo (couloir %d, obstacle detecte derriere : %s) : reste dans l'axe et continue %s, pas de demi-tour", nameOf(v),
            why, self.lane, okC and (hit and "oui" or "non") or "?", self.reverseIn and "en marche avant" or "en marche arriere")
    end
end

-- (21/11) dépli (début) ou repli (fin) des outils, tracteur arrêté
function SiloCompactTask:updateFold(dt)
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule
    sdm:stopVehicle()
    sdm:update(dt)
    local st = self.foldStep
    local elapsed = g_time - st.start
    local waiting = ADSiloTools.foldStep(v, st.unfold, g_time)
    if elapsed < ADSiloTools.FOLD_MIN then
        return
    end
    if #waiting > 0 and elapsed < ADSiloTools.FOLD_TIMEOUT then
        return
    end
    if #waiting > 0 then
        log("%s : ATTENTION %s toujours %s apres %.0f s (%s) : suite quand meme", nameOf(v), names(waiting), st.unfold and "replie" or "deplie",
            elapsed / 1000, st.unfold and "depli refuse par le jeu ?" or "repli refuse par le jeu ?")
    else
        log("%s : outils %s en %.1f s", nameOf(v), st.unfold and "deplies" or "replies", elapsed / 1000)
    end
    self.foldStep = nil
    if st.unfold then
        local before = self.laneWidth
        self:buildLanes()
        if before ~= nil and math.abs((self.laneWidth or 0) - before) > 0.05 then
            log("%s : largeur de travail mesuree depliee %.1f m (%.1f m replie) : %d couloirs", nameOf(v), self.laneWidth or 0, before, #self.lanes)
        end
        self:setState(st.nextState)
    else
        self:finished()
    end
end

-- le point est-il derrière le tracteur
function SiloCompactTask:isBehind(point)
    local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
    local _, _, lz = AutoDrive.worldToLocal(self.vehicle, point.x, y, point.z)
    return lz < 0
end

function SiloCompactTask:update(dt)
    if self.done then
        return
    end
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule

    if self.state == SiloCompactTask.STATE_UNFOLD or self.state == SiloCompactTask.STATE_FOLD then
        self:updateFold(dt)
        return
    end

    if not ADSiloCompactor.isFilling(self.silo) then
        log("%s : silo plus en remplissage (etat %s), fin du tassage", nameOf(v), tostring(self.silo.state))
        AutoDriveMessageEvent.sendMessageOrNotification(v, ADMessagesManager.messageTypes.INFO, "$l10n_AD_Driver_of; %s: $l10n_AD_fp_silo_compactDone;", 5000, v.ad.stateModule:getName())
        self:finished()
        return
    end

    local percent = ADSiloCompactor.getCompactedPercent(self.silo)
    if self.silo.fpTrailerNear and (self.state == SiloCompactTask.STATE_IN or self.state == SiloCompactTask.STATE_OUT) then
        log("%s : benne en approche, sort du silo (tassage %d %%)", nameOf(v), percent)
        self:setState(SiloCompactTask.STATE_TO_WAIT)
    end

    local across = self.lanes[self.lane]
    if self.state == SiloCompactTask.STATE_IN then
        local entry = ADSiloCompactor.point(self.g, across, 3)
        local far = ADSiloCompactor.point(self.g, across, self.inAlong)
        if not self.enteredLane and self:distanceTo(entry) < 2.5 then
            self.enteredLane = true
        end
        local aim = self.enteredLane and far or entry
        local reached = self:go(dt, aim, self.reverseIn)
        if self.bladeMode == "push" or self.bladeMode == "level" then
            ADSiloTools.holdBlade(v, self.bladeHeight or self.cfg.blade)
        end
        if (self.enteredLane and (reached and aim == far or self:isStuck(dt))) or (not self.enteredLane and g_time - self.stateSince > ADSiloCompactor.LEG_MAX_TIME) then
            self:setState(SiloCompactTask.STATE_OUT)
        end

    elseif self.state == SiloCompactTask.STATE_OUT then
        local back = self:goOut(dt, across)
        if not back and self:isStuck(dt) then
            -- (21/11) bloqué : couloir suivant seulement une fois sorti du silo, sinon il continue de reculer dans l'axe
            if self:isOutOfSilo() then
                back = true
            else
                self:holdBackInLane("retour")
            end
        end
        if back then
            self.lane = (self.lane % #self.lanes) + 1
            if self.lane == 1 then
                log("%s : un tour du silo, tassage %d %%", nameOf(v), percent)
                if percent >= 100 and g_time - (self.silo.fpLastTrailerTime or 0) > ADSiloCompactor.IDLE_TIME then
                    self:setState(SiloCompactTask.STATE_TO_WAIT)
                    return
                end
            end
            self:setState(SiloCompactTask.STATE_IN)
        end

    elseif self.state == SiloCompactTask.STATE_TO_WAIT then
        -- d'abord tout droit hors du silo dans son couloir (jamais en biais vers un mur), puis la place d'attente
        if not self.leftSilo then
            local out = self:goOut(dt, across)
            if not out and self:isStuck(dt) then
                -- (21/11) bloqué encore dans le silo : il continue tout droit vers la sortie, jamais de demi-tour
                if self:isOutOfSilo() then
                    out = true
                else
                    self:holdBackInLane("sortie vers la place d'attente")
                end
            end
            if out then
                self.leftSilo = true
                self.stuckTimer = 0
            end
        else
            local target = self:waitTarget()
            if self:go(dt, target, self:isBehind(target)) or self:isStuck(dt) then
                self:setState(SiloCompactTask.STATE_WAITING)
            end
        end

    elseif self.state == SiloCompactTask.STATE_WAITING then
        sdm:stopVehicle()
        sdm:update(dt)
        local trailerInside = false
        for _, other in pairs(AutoDrive.getAllVehicles()) do
            if other ~= v and other.ad ~= nil and other.ad.stateModule ~= nil and other.ad.stateModule:isActive()
                and ADSiloCompactor.vehicleDistance(self.g, other) <= 0 then
                trailerInside = true
                break
            end
        end
        local busy = self.silo.fpTrailerNear or trailerInside
        if busy then
            self.stateSince = g_time
        elseif percent >= 100 and g_time - (self.silo.fpLastTrailerTime or 0) > ADSiloCompactor.IDLE_TIME then
            if not self.fullMsgSent then
                self.fullMsgSent = true
                log("%s : silo tasse a 100 %%, bachage possible (fait par le joueur)%s", nameOf(v), self.cfg.stop and ", arret demande" or "")
                AutoDriveMessageEvent.sendMessageOrNotification(v, ADMessagesManager.messageTypes.INFO, "$l10n_AD_Driver_of; %s: $l10n_AD_fp_silo_canCover;", 8000, v.ad.stateModule:getName())
                if self.cfg.stop then
                    self:finished()
                    return
                end
            end
        elseif g_time - self.stateSince > 3000 then
            self.fullMsgSent = percent >= 100 and self.fullMsgSent
            log("%s : plus de benne, reprend le tassage couloir %d (tassage %d %%)", nameOf(v), self.lane, percent)
            self:setState(SiloCompactTask.STATE_IN)
        end
    end
end

function SiloCompactTask:abort()
    ADSiloTools.setFullPower(self.vehicle, false)
    if self.state == SiloCompactTask.STATE_IN then
        ADSiloTools.lower(self.vehicle, false)
    end
    if self.silo ~= nil and self.silo.fpCompactor == self.vehicle then
        self.silo.fpCompactor = nil
    end
end

function SiloCompactTask:finished()
    -- (21/11) fin du tassage : outils relevés puis repliés, tracteur arrêté, avant de les ramener ou de se garer
    if self.state ~= SiloCompactTask.STATE_FOLD then
        local v = self.vehicle
        local unfolded = ADSiloTools.foldStep(v, false, g_time)
        if #unfolded > 0 then
            ADSiloTools.lower(v, false)
            self.foldStep = { unfold = false, start = g_time }
            self:setState(SiloCompactTask.STATE_FOLD)
            log("%s : fin du tassage : repli de %s avant de ramener les outils ou de se garer", nameOf(v), names(unfolded))
            return
        end
    end
    self.done = true
    self:abort()
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

function SiloCompactTask:getI18nInfo()
    local p = string.format(" (%d %%)", ADSiloCompactor.getCompactedPercent(self.silo))
    if self.state == SiloCompactTask.STATE_WAITING or self.state == SiloCompactTask.STATE_TO_WAIT then
        return "$l10n_AD_fp_silo_waiting;" .. p
    end
    return "$l10n_AD_fp_silo_compacting;" .. p
end
