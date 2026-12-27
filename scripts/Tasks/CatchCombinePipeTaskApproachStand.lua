-- [morceau] Stand : attente sur place et rang rejoint. Suite de CatchCombinePipeTaskApproach.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.CatchCombinePipeTaskApproach -- [morceau]
local T, nameOf, poseOf, fieldIdAt, E, meetLog = fpp.T, fpp.nameOf, fpp.poseOf, fpp.fieldIdAt, fpp.E, fpp.meetLog -- [morceau]
local isRootMachine, unloadMode = fpp.isRootMachine, fpp.unloadMode -- [morceau]

-- [FP-DEBUT benne-deja-dans-la-ligne]
-- ============================================================================================================
-- Benne appelée alors qu'elle est déjà en place pour l'arracheuse : dans le sens de la machine, sur la bande récoltée, en
-- arrière du bout de son rang (elle y est restée après le vidage précédent, WaitForCallTaskPassSignal.lua). Elle attend là
-- que la machine s'arrête, puis avance tout droit sous le bras. Trop près pour rejoindre le bras en douceur : elle recule
-- d'abord tout droit de ce qui manque. Sinon la marche habituelle.
-- Vu le 24/12 de 11:06:59 à 11:08:36 : la benne en -102,-613, le rang suivant à 3 m, le bout suivant à 6 m.
-- ============================================================================================================
E.STAND_BACK = {0, 3, 6, 9, 12, 15} -- m de recul essayés
E.STAND_SIDE = 20                   -- m plus au large que la place de vidage au plus
E.STAND_REST = 60                   -- m derrière la place de vidage au plus
E.STAND_FLAT = 2                    -- m : place prévue comptée plus près d'autant (la machine s'arrête un peu avant ou après)
E.STAND_SPEED = 6                   -- km/h de recul
E.STAND_WAIT = 60000                -- ms d'attente en plus du rang qui reste

-- le plus petit recul tout droit d'où la benne rejoint la place de vidage ; nil et la raison sinon
function E.standBack(self, place, ux, uz, field, early)
    local x, z, dx, dz = poseOf(self.vehicle)
    local why = nil
    for _, back in ipairs(E.STAND_BACK) do
        local points, reason = E.lineCurve(self, place, ux, uz, x - dx * back, z - dz * back, dx, dz, field, early)
        if points ~= nil then
            local w = {back = back, x = x, z = z, ms = 0, blocked = 0}
            if back > 0 then
                local last, lx, ly, lz, bx, bz = T.getClearBackRear({vehicle = self.vehicle, getTrainUnits = T.getTrainUnits})
                local room, limit = E.rowEndRoom(self.vehicle, last, lx, lz, bx, bz)
                if room < back then
                    return nil, string.format("il faut reculer de %d m, %s a %d m derriere", back, tostring(limit), room)
                end
                w.target = {x = lx - bx * 100, y = ly, z = lz - bz * 100}
            end
            return w
        end
        why = reason
    end
    return nil, why
end

-- place de vidage au bout du rang en cours, et combien il faut reculer pour la rejoindre tout droit ; nil : pas en place
function E.standRead(self, s)
    if s == nil or not s.sameField or not isRootMachine(self.combine) then
        return nil
    end
    local left, ex, ez, point, ux, uz = E.meetRow(self.combine, s.mx, s.mz, s.mdx, s.mdz)
    local mode = unloadMode(self)
    if left == nil or mode == nil or mode.getPipeChaseWayPoint == nil or (s.speed < E.MEET_MIN_SPEED and left > E.ROW_END_NEAR) then
        return nil -- arrêtée au milieu de son rang : la benne va à elle
    end
    local x, z, dx, dz = poseOf(self.vehicle)
    if dx * ux + dz * uz < math.cos(math.rad(E.LINE_AXIS)) or (x - s.mx) * ux + (z - s.mz) * uz <= 0 then
        return nil
    end
    local p = mode:getPipeChaseWayPoint(0, mode:getDynamicSideChaseOffsetZ_fromDischargeNode(true))
    local rx, rz = p.x - s.mx, p.z - s.mz
    local along, lateral = rx * s.mdx + rz * s.mdz, rx * s.mdz - rz * s.mdx
    local side, across = lateral >= 0 and 1 or -1, math.abs(lateral)
    if across < ADRootHarvester.READ_MIN_X then
        return nil
    end
    local half, front, rear = E.lineSize(self.vehicle)
    local lane = ADRootLane ~= nil and ADRootLane.lane ~= nil and ADRootLane.lane(mode) or nil
    local tip = lane ~= nil and lane.tip or across - half + 0.1
    -- au large du bras sur toute sa longueur, même un peu de travers
    local out = ((x - ex) * uz - (z - ez) * ux) * side
    local slant = (dx * uz - dz * ux) * side
    local least = math.min(out + slant * front, out - slant * rear)
    if least - half < tip + E.LINE_GAP or out - across > E.STAND_SIDE then
        return nil
    end
    local place = {x = ex + ux * along + uz * side * across, z = ez + uz * along - ux * side * across}
    local rest = (place.x - x) * ux + (place.z - z) * uz
    if rest > E.STAND_REST then
        return nil
    end
    local aim = {x = place.x - ux * E.STAND_FLAT, z = place.z - uz * E.STAND_FLAT}
    local w, why = E.standBack(self, aim, ux, uz, s.machineField, true)
    if w == nil then
        return nil, why
    end
    w.rest, w.extra, w.left, w.point, w.ex, w.ez = rest, out - across, left, point, ex, ez
    return w
end

-- vrai : elle attend la machine là où elle est
function E.standStart(self, s)
    if self.fpStood then
        return false
    end
    local w, why = E.standRead(self, s)
    if w == nil then
        if why ~= nil then
            meetLog(self, "deja dans le sens de %s, mais pas d'ici : %s", nameOf(self.combine), why)
        end
        return false
    end
    self.fpStood = true
    self.vehicle.ad.pathFinderModule:abort()
    local now = g_time or 0
    self.approach = {line = true, phase = w.back > 0 and "standback" or "line", stand = w, t0 = now, t2 = now, gap = s.routeGap,
        waitMax = math.max(E.LINE_WAIT_MAX, w.left / math.max(1, s.speed / 3.6) * 1000 + E.STAND_WAIT)}
    self.state = E.STATE_APPROACH
    meetLog(self, "deja en place pour %s (bout de son rang, point %d, en %.0f,%.0f, dans %.0f m) : place de vidage a %.0f m devant moi, %.1f m a gagner vers elle ; %s, puis j'attends qu'elle s'arrete",
        nameOf(self.combine), w.point, w.ex, w.ez, w.left, w.rest, w.extra, w.back > 0 and string.format("je recule d'abord de %d m", w.back) or "je reste ici")
    return true
end

-- machine arrêtée ailleurs que prévu, trop près pour avancer d'ici : une fois, elle recule de ce qui manque
function E.standAgain(self, why)
    local a, mode = self.approach, unloadMode(self)
    if a == nil or a.stand == nil or a.again or mode == nil then
        return false
    end
    a.again = true
    local place, index = mode:getPipeChasePosition(true)
    if place == nil or index == AutoDrive.CHASEPOS_REAR then
        return false
    end
    local mx, mz, ux, uz = poseOf(self.combine)
    local ok, w = pcall(E.standBack, self, place, ux, uz, fieldIdAt(mx, mz))
    if not ok or w == nil or w.back <= 0 then
        return false
    end
    a.stand, a.phase = w, "standback"
    meetLog(self, "%s %s : je recule de %d m", nameOf(self.combine), why, w.back)
    return true
end

local baseOnStartStand = E.approachOnStart
function E:approachOnStart()
    if self.state == E.STATE_PATHPLANNING and not self.fpStood and self:approachApplies() then
        local ok, s = pcall(self.readSituation, self)
        local done, started = pcall(E.standStart, self, ok and s or nil)
        if done and started then
            self.approachSeenStart = self.vehicle.ad.pathFinderModule.fpPipeStarts
            return
        elseif not done then
            self.fpStood = true
            meetLog(self, "place actuelle pas lue : %s", tostring(started))
        end
    end
    return baseOnStartStand(self)
end

local baseUpdateApproachStand = E.updateApproach
function E:updateApproach(dt)
    local a = self.approach
    if a ~= nil and a.phase == "standback" then
        local v, w = self.vehicle, a.stand
        local sdm = v.ad.specialDrivingModule
        local x, _, z = getWorldTranslation(v.components[1].node)
        local moved = MathUtil.vector2Length(x - w.x, z - w.z)
        w.ms = w.ms + dt
        w.blocked = v.ad.collisionDetectionModule:checkReverseCollision() and w.blocked + dt or 0
        if moved >= w.back or w.blocked > E.ROW_END_BLOCKED or w.ms > E.ROW_END_MAX then
            meetLog(self, "recule de %.1f m%s : j'attends que %s s'arrete", moved, w.blocked > 0 and " (obstacle derriere)" or "", nameOf(self.combine))
            sdm:stopVehicle()
            sdm:update(dt)
            a.phase, a.t2 = "line", g_time or 0
            return
        end
        sdm.motorShouldNotBeStopped = false
        sdm.reverseTarget = w.target
        sdm:driveReverse(dt, E.STAND_SPEED, 1, v.ad.trailerModule:canBeHandledInReverse())
        return
    end
    return baseUpdateApproachStand(self, dt)
end

local baseGetI18nInfoStand = E.getI18nInfo
function E:getI18nInfo()
    if self.state == E.STATE_APPROACH and self.approach ~= nil and self.approach.phase == "standback" then
        return "$l10n_AD_task_approach_line_wait; " .. AbstractTask.getHarvesterI18n(self.combine)
    end
    return baseGetI18nInfoStand(self)
end
-- [FP-FIN benne-deja-dans-la-ligne]

-- [FP-DEBUT benne-rejoint-au-passage]
-- ============================================================================================================
-- Arracheuses conduites par notre plan. Vu le 25/12 de 19:08 à 19:18 (Ventor 4150, rangs de 80 à 115 m, 30 à 47 s) :
-- 1. benne garée devant, dans le sens du rang, côté goulotte : quand la machine arrivait à sa hauteur, elle calculait une
--    boucle de 148 m pour revenir derrière, le rang était fini avant. Elle attend maintenant que la place sous le bras
--    passe devant elle, et la poursuite prend la main (comme au départ direct, CatchCombinePipeTask:setUp).
-- 2. fin de ce rang : la machine reste au bout de sa ligne tant qu'elle vide dans cette benne (JOIN_HOLD au plus).
-- 3. benne qui suivait la machine sans pouvoir être remplie : dès le demi-tour, elle va se garer près du rang suivant
--    au lieu de reculer et d'attendre un nouvel appel (rang suivant perdu).
-- 4. benne arrivée au bout de son trajet loin du bras d'une machine arrêtée : nouveau calcul vers le bras (FAR_TRIES).
-- Lignes [AD-Route].
-- ============================================================================================================
T.JOIN_ANGLE = 35       -- degrés entre la benne et la machine au plus (départ direct)
T.JOIN_WIDE = 12        -- m d'écart à la voie sous le bras au plus
T.JOIN_LEAD = 5         -- m : la place sous le bras est au moins à ça devant la benne (et au moins à l'écart de voie)
T.JOIN_GONE = 25        -- m : place partie plus loin que ça devant : trajet calculé
T.JOIN_LEFT = 12        -- m de rang restant au moins pour partir
T.JOIN_STILL = 8000     -- ms : machine arrêtée plus longtemps que ça : trajet calculé vers elle
T.JOIN_CHECK = 100      -- ms entre deux lectures
T.JOIN_END = 8          -- m du bout du rang : la machine s'arrête si elle vide
T.JOIN_HOLD = 60000     -- ms d'arrêt au bout du rang au plus
T.JOIN_START = 12000    -- ms : benne en place et rien ne tombe, la machine repart
T.WAIT_NO_FLOW = 15000  -- ms : machine arrêtée qui attend, benne arrêtée près du bras et rien ne tombe : elle se replace
E.FAR_PLACE = 12        -- m de la place sous le bras : la benne n'est pas arrivée
E.FAR_TRIES = 2

local function rollsInRow(c)
    local S = ADFpHarvestSignals
    return isRootMachine(c) and S ~= nil and S.taskOf ~= nil and S.taskOf(c) ~= nil and not S.rootTurn(c)
end

-- "attend" : la place sous le bras est encore derrière la benne ; "part" : elle est devant elle ; nil : pas ce cas
function T.joinRead(self)
    local c, mode = self.combine, unloadMode(self)
    if mode == nil or c == nil or c.components == nil or not rollsInRow(c) or mode.getPipeChaseWayPoint == nil then
        return nil
    end
    local s = self:readSituation()
    local still = c.ad.noMovementTimer ~= nil and c.ad.noMovementTimer.elapsedTime or 0
    if not s.sameField or still > T.JOIN_STILL or math.abs(s.heading) > T.JOIN_ANGLE or not ADFpHarvestSignals.rollingAllowed(c) then
        return nil
    end
    local left = E.meetRow(c, s.mx, s.mz, s.mdx, s.mdz)
    if left == nil then
        return nil
    end
    local p = mode:getPipeChaseWayPoint(0, mode:getDynamicSideChaseOffsetZ_fromDischargeNode(true))
    local along = (p.x - s.x) * s.mdx + (p.z - s.z) * s.mdz -- m jusqu'à la place, dans le sens de la machine
    local across = (p.x - s.mx) * s.mdz - (p.z - s.mz) * s.mdx
    local mine = (s.x - s.mx) * s.mdz - (s.z - s.mz) * s.mdx
    local wide = math.abs(mine - across)
    if mine * across <= 0 or math.abs(mine) < math.abs(across) - 1 or wide > T.JOIN_WIDE or along > T.JOIN_GONE then
        return nil
    end
    if along < math.max(T.JOIN_LEAD, wide) then
        return "attend", s, left
    end
    return left >= T.JOIN_LEFT and "part" or nil, s, left, along, wide
end

local baseStartJoin = T.startNewPathFinding
function T:startNewPathFinding()
    local ok, what, s, left = pcall(T.joinRead, self)
    if ok and what ~= nil and not self.fpJoinBlocked then
        self.approach = {phase = "wait", t0 = g_time or 0, join = true}
        self.state = T.STATE_APPROACH
        meetLog(self, "deja en place dans le sens de %s, cote goulotte (elle est a %.0f m, encore %.0f m de rang) : je pars quand son bras passe devant moi", nameOf(self.combine), s.dist, left)
        return false
    end
    return baseStartJoin(self)
end

local baseUpdateApproachJoin = T.updateApproach
function T:updateApproach(dt)
    local a = self.approach
    if a == nil or a.phase ~= "wait" or self.fpJoinBlocked or self:isInCombinePath() then
        return baseUpdateApproachJoin(self, dt)
    end
    a.joinMs = (a.joinMs or T.JOIN_CHECK) + dt
    if a.joinMs >= T.JOIN_CHECK then
        a.joinMs = 0
        local ok, what, s, left, along, wide = pcall(T.joinRead, self)
        a.joinSaid = ok and what or nil
        if a.joinSaid == "part" then
            local mode = unloadMode(self)
            local pos, side = mode:getPipeChasePosition()
            local clear, why = side ~= AutoDrive.CHASEPOS_REAR, "place de cote prise"
            if clear then
                clear, why = FollowCombineTask.isChaseLineClear(self.vehicle, self.combine, pos, side)
            end
            if clear then
                meetLog(self, "le bras de %s est a %.0f m devant moi, ecart a la voie %.1f m, encore %.0f m de rang : je la rejoins en roulant", nameOf(self.combine), along, wide, left)
                self.vehicle.ad.fpRowJoin = self.combine
                self.approach = nil
                self.state = T.STATE_FINISHED
                return
            end
            self.fpJoinBlocked = true -- pour ce rang seulement (remis à zéro à la fin de la manoeuvre suivante)
            meetLog(self, "je ne peux pas rejoindre %s d'ici (%s) : trajet calcule ; benne en %.1f,%.1f, place en %.1f,%.1f, zones du calculateur %d, zones apprises %d, essai au prochain rang",
                nameOf(self.combine), tostring(why), s.x, s.z, pos ~= nil and pos.x or 0, pos ~= nil and pos.z or 0,
                #(self.vehicle.ad.pathFinderModule.blockedZones or {}), #(PathFinderModule.learnedZones or {}))
        end
    end
    if a.joinSaid == "attend" and (g_time or 0) - a.t0 <= T.APPROACH_WAIT_MAX then
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        return
    end
    return baseUpdateApproachJoin(self, dt)
end

if FollowCombineTask ~= nil then
    local F = FollowCombineTask

    local baseSetUpJoin = F.setUp
    function F:setUp(...)
        self.fpRowJoined = self.vehicle.ad.fpRowJoin ~= nil and self.vehicle.ad.fpRowJoin == self.combine or nil
        self.vehicle.ad.fpRowJoin = nil
        return baseSetUpJoin(self, ...)
    end

    local G, S = FieldWorkTaskGoodSide, ADFpHarvestSignals

    -- machine qui attend au bout de son rang, bras sorti, benne arrêtée et rien ne tombe : elle recule une fois, puis revient
    -- par un trajet calculé vers la machine arrêtée ; vrai : fait
    local function backAgain(self, dt)
        local v, c = self.vehicle, self.combine
        local t = S ~= nil and S.taskOf ~= nil and S.taskOf(c) or nil
        local waits = t ~= nil and t.harvest.forBenne ~= nil and t.harvest.waiting and self.state == F.STATE_CHASING and self.startedChasing
            and self.pipeHold == nil and not self.filled and not self.fpBackedAgain and not v.ad.fpArmHold and AutoDrive.isPipeOut(c)
            and not t.io:isDischarging() and v.lastSpeedReal <= 0.0002
        self.fpNoFlow = waits and (self.fpNoFlow or 0) + dt or 0
        if self.fpNoFlow < T.WAIT_NO_FLOW then
            return false
        end
        self.fpBackedAgain = true
        local x, y, z = getWorldTranslation(v.components[1].node)
        self.reverseStartLocation = {x = x, y = y, z = z}
        self.state = F.STATE_REVERSING
        meetLog(self, "%s attend au bout de son rang, je suis pres du bras et rien ne tombe depuis %.0f s : je recule et je reviens", nameOf(c), T.WAIT_NO_FLOW / 1000)
        return true
    end

    -- au bout du rang, benne sous le bras : la machine attend la fin du vidage avant son demi-tour
    local function holdAtRowEnd(self, dt)
        local c = self.combine
        if self.filled or (self.combineFillPercent or 0) <= 1 or (self.fpRowHeld or 0) > T.JOIN_HOLD or not rollsInRow(c) then
            return
        end
        local mx, mz, mdx, mdz = poseOf(c)
        local left = E.meetRow(c, mx, mz, mdx, mdz)
        if left == nil or left > T.JOIN_END or self.chasePos == nil then
            return
        end
        if self.pipeHold == nil then
            local x, z = poseOf(self.vehicle)
            local there = self.chaseSide ~= AutoDrive.CHASEPOS_REAR and MathUtil.vector2Length(self.chasePos.x - x, self.chasePos.z - z) < 3
            if G ~= nil and G.waitsAtEnd(S.taskOf(c), S.taskOf(c).harvest) then
                return -- elle s'arrête d'elle-même au bout du rang et attend : la remorque finit de se redresser
            end
            self.fpRowIdle = (self.fpRowIdle or 0) + dt
            if not there or self.fpRowIdle > T.JOIN_START then
                return
            end
        end
        if self.fpRowHeld == nil then
            meetLog(self, "bout du rang de %s, tremie %.0f %% : elle reste la le temps de vider", nameOf(c), self.combineFillPercent or 0)
        end
        self.fpRowHeld = (self.fpRowHeld or 0) + dt
        AutoDrive:holdCPCombine(c)
    end

    -- machine en demi-tour, rien vidé : se garer près du rang suivant ; vrai : la tâche a changé
    local function parkAtTurn(self)
        local v, c, mode = self.vehicle, self.combine, unloadMode(self)
        local waits = self.state == F.STATE_REVERSING or self.state == F.STATE_WAIT_BEFORE_FINISH or self.state == F.STATE_WAIT_FOR_TURN
        if not waits or self.filled or self.fpFilledHere or self.fpRowEnd ~= nil or mode == nil or mode.state ~= mode.STATE_ACTIVE_UNLOAD_COMBINE
            or not isRootMachine(c) or ADFpHarvestSignals == nil or not ADFpHarvestSignals.rootTurn(c)
            or AutoDrive.getDistanceBetween(v, c) <= T.TURN_WAIT_FAR then
            return false
        end
        meetLog(self, "%s en demi-tour, rien vide dans ce rang : je vais me garer pres du suivant", nameOf(c))
        self:clearTurnFlags()
        mode.state = mode.STATE_DRIVE_TO_COMBINE
        v.ad.taskModule:addTask(T:new(v, c))
        v.ad.taskModule:setCurrentTaskFinished(ADTaskModule.DONT_PROPAGATE)
        return true
    end

    local baseUpdateJoin = F.update
    function F:update(dt)
        if self.combine ~= nil and self.combine.components ~= nil then
            self.fpFilledHere = self.fpFilledHere or self.pipeHold ~= nil
            local ok, gone = pcall(parkAtTurn, self)
            if ok and gone then
                return
            end
            local okHold, why = true, gone
            if self.fpRowJoined then
                okHold, why = pcall(holdAtRowEnd, self, dt)
            end
            if okHold then
                okHold, why = pcall(backAgain, self, dt)
            end
            if not (ok and okHold) and not self.fpJoinError then
                self.fpJoinError = true
                meetLog(self, "bout de rang pas lu : %s", tostring(why or gone))
            end
        end
        return baseUpdateJoin(self, dt)
    end
end

-- machine arrêtée, fin du trajet loin du bras : la benne n'est pas arrivée
local baseUpdateFar = E.update
function E:update(dt)
    local v, c = self.vehicle, self.combine
    if self.state == E.STATE_DRIVING and not self.routeIsPartial and (self.fpFarN or 0) < E.FAR_TRIES and isRootMachine(c) and c.components ~= nil
        and v.ad.drivePathModule:isTargetReached() and (c.getLastSpeed == nil or c:getLastSpeed() <= 0.5) then
        local mode = unloadMode(self)
        local place, side = nil, nil
        if mode ~= nil then
            place, side = mode:getPipeChasePosition(true)
        end
        local x, z = poseOf(v)
        local gap = place ~= nil and side ~= AutoDrive.CHASEPOS_REAR and MathUtil.vector2Length(place.x - x, place.z - z) or 0
        if gap > E.FAR_PLACE then
            self.fpFarN = (self.fpFarN or 0) + 1
            meetLog(self, "au bout du trajet, mais a %.0f m de la place sous le bras de %s : nouveau calcul (%d/%d)", gap, nameOf(c), self.fpFarN, E.FAR_TRIES)
            self:approachEnd(false)
            self.approachFailedAt = nil
            return
        end
    end
    return baseUpdateFar(self, dt)
end
-- [FP-FIN benne-rejoint-au-passage]
