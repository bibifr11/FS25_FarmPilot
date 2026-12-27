-- [morceau] RowEnd : arrêt au bout du rang et recul après vidage. Suite de CatchCombinePipeTaskApproach.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.CatchCombinePipeTaskApproach -- [morceau]
local T, nameOf, poseOf, E, meetLog, isRootMachine = fpp.T, fpp.nameOf, fpp.poseOf, fpp.E, fpp.meetLog, fpp.isRootMachine -- [morceau]
local unloadMode = fpp.unloadMode -- [morceau]

-- [FP-DEBUT benne-recul-bout-de-rang]
-- ============================================================================================================
-- Vidage fini, machine à l'arrêt au bout de son rang : la benne recule de ROW_END_BACK m tout droit et libère la place
-- du demi-tour, puis la tâche se termine tout de suite (la suite, sortie du champ ou attente, est calculée de là).
-- Vu le 23/12 de 22:18:45 à 22:19:31 : la benne vide la machine puis reste 21 s à côté d'elle, calcule sa sortie depuis
-- cette place, et la machine attend 37 s avant de tourner.
-- Arracheuse et moissonneuse conduites par notre plan, vidage à l'arrêt (EmptyHarvesterTask) ou benne venue en suivant
-- (FollowCombineTask). Le bras se lève avant que la benne bouge (RootHarvesterLane.lua). Rien derrière : arrière du
-- train dans le champ (Strict), hors de la culture (Strict), et capteur arrière pendant tout le recul.
-- ============================================================================================================
E.ROW_END_BACK = 15        -- m de recul
E.ROW_END_NEAR = 10        -- m de rang restant au plus : la machine est au bout
E.ROW_END_AFTER = 40       -- m de manœuvre après le rang fini : encore au bout
E.ROW_END_EMPTY = 5        -- % : trémie vidée, benne pas pleine venue en suivant
E.ROW_END_LEAST = 4        -- m libres derrière au moins, sinon la suite habituelle
E.ROW_END_SPEED = 10       -- km/h
E.ROW_END_ROLL = 3         -- km/h : machine arrêtée ou presque
E.ROW_END_SIDE = 30        -- m : la benne est bien à côté de la machine
E.ROW_END_BLOCKED = 5000   -- ms devant un obstacle : elle s'arrête là
E.ROW_END_MAX = 30000      -- ms de recul au plus

-- machine de notre plan au bout d'un rang : fin du rang en cours toute proche, ou rang tout juste fini
function E.atRowEnd(combine)
    if ADRootHarvester == nil or ADRootHarvester.isEmptiedAtStop == nil or not ADRootHarvester.isEmptiedAtStop(combine) then
        return false
    end
    local task = ADFpHarvestSignals ~= nil and ADFpHarvestSignals.taskOf ~= nil and ADFpHarvestSignals.taskOf(combine) or nil
    local down = task ~= nil and task.an ~= nil and task.an.down or nil
    if task == nil or down == nil or task.wps == nil or task.idx == nil or #task.wps < 2 then
        return false
    end
    if (combine.getLastSpeed ~= nil and combine:getLastSpeed() or 0) > E.ROW_END_ROLL then
        return false
    end
    local left = E.meetRow(combine, poseOf(combine))
    if left ~= nil then
        return left <= E.ROW_END_NEAR
    end
    local k, length = math.max(2, math.min(task.idx, #task.wps)), 0
    while k > 2 and not down[k - 1] and length <= E.ROW_END_AFTER do
        length = length + MathUtil.vector2Length(task.wps[k].x - task.wps[k - 1].x, task.wps[k].z - task.wps[k - 1].z)
        k = k - 1
    end
    return down[k - 1] == true and length <= E.ROW_END_AFTER
end

-- place libre derrière le dernier élément, dans son axe : m (most, sinon ROW_END_BACK, au plus), et ce qui limite
function E.rowEndRoom(vehicle, last, lx, lz, dx, dz, most)
    most = most or E.ROW_END_BACK -- [FP benne-libere-manoeuvre]
    local strictField = T.approachMode("restrictToField", vehicle) == "strict"
    local strictCrop = T.approachMode("avoidFruit", vehicle) == "strict"
    local half = (last.size ~= nil and last.size.width or 2.8) / 2
    local rear = (last.size ~= nil and last.size.length or 8) / 2
    if PathFinderModule.forgetMapAround ~= nil then
        local middle = rear + most / 2
        PathFinderModule.forgetMapAround(lx - dx * middle, lz - dz * middle, middle) -- récoltée tout juste
    end
    for d = 1, most do
        for _, side in ipairs({-half, 0, half}) do
            local x, z = lx - dx * (rear + d) + dz * side, lz - dz * (rear + d) - dx * side
            if strictField and not AutoDrive.checkIsOnField(x, 0, z) then
                return d - 1, "bord du champ"
            end
            if strictCrop and PathFinderModule.getMapCropAt(x, z) ~= 0 then
                return d - 1, "culture"
            end
        end
    end
    return most
end

-- vrai : le recul commence (état de recul de la tâche)
function E.rowEndStart(task, state)
    local v, c = task.vehicle, task.combine
    if c == nil or c.components == nil or c.ad == nil or c.ad.isChopper or AutoDrive:getIsCPCombineInPocket(c)
        or AutoDrive.getDistanceBetween(v, c) > E.ROW_END_SIDE or not E.atRowEnd(c) then
        return false
    end
    local last, lx, ly, lz, dx, dz = T.getClearBackRear({vehicle = v, getTrainUnits = T.getTrainUnits})
    local room, why = E.rowEndRoom(v, last, lx, lz, dx, dz)
    if room < E.ROW_END_LEAST then
        meetLog(task, "vidage fini au bout du rang de %s : pas la place de reculer (%s a %d m derriere la remorque)", nameOf(c), tostring(why), room)
        return false
    end
    local x, y, z = getWorldTranslation(v.components[1].node)
    task.fpRowEnd = {x = x, z = z, t = g_time or 0, room = room, blocked = 0, ms = 0, target = {x = lx - dx * 100, y = ly, z = lz - dz * 100}}
    task.reverseStartLocation = {x = x, y = y, z = z}
    task.state = state
    meetLog(task, "vidage fini au bout du rang de %s : je recule de %d m tout droit pour liberer son demi-tour%s, la suite est calculee apres", nameOf(c), room,
        why ~= nil and string.format(" (%s plus loin)", why) or "")
    return true
end

-- le même, une erreur est écrite au journal et la suite habituelle continue
local function rowEndTry(task, state)
    local ok, started = pcall(E.rowEndStart, task, state)
    if not ok then
        meetLog(task, "recul au bout du rang pas fait : %s", tostring(started))
    end
    return ok and started
end

-- vrai : recul fini
function E.rowEndUpdate(task, dt)
    local v, r = task.vehicle, task.fpRowEnd
    local sdm = v.ad.specialDrivingModule
    local x, _, z = getWorldTranslation(v.components[1].node)
    local moved = MathUtil.vector2Length(x - r.x, z - r.z)
    r.ms = r.ms + dt
    r.blocked = v.ad.collisionDetectionModule:checkReverseCollision() and r.blocked + dt or 0
    local why = nil
    if moved >= r.room then
        why = "place liberee"
    elseif r.blocked > E.ROW_END_BLOCKED then
        why = "obstacle derriere"
    elseif r.ms > E.ROW_END_MAX then
        why = "trop long"
    end
    if why ~= nil then
        meetLog(task, "recule de %.1f m en %.0f s (%s) : la suite est calculee d'ici", moved, ((g_time or 0) - r.t) / 1000, why)
        sdm:stopVehicle()
        sdm:update(dt)
        return true
    end
    sdm.motorShouldNotBeStopped = false
    sdm.reverseTarget = r.target
    sdm:driveReverse(dt, E.ROW_END_SPEED, 1, v.ad.trailerModule:canBeHandledInReverse())
    return false
end

local baseUpdateRowEnd = E.update
function E:update(dt)
    if self.fpRowEnd ~= nil then
        if self.state == E.STATE_REVERSING then
            if E.rowEndUpdate(self, dt) then
                self.fpRowEnd = nil
                self:finished()
            end
            return
        end
        self.fpRowEnd = nil
    end
    if self.state == E.STATE_UNLOADING_FINISHED then
        if rowEndTry(self, E.STATE_REVERSING) then
            return
        end
    end
    return baseUpdateRowEnd(self, dt)
end

if FollowCombineTask ~= nil then
    local F = FollowCombineTask
    local baseUpdateRowEndF = F.update
    function F:update(dt)
        if self.fpRowEnd ~= nil then
            if self.state == F.STATE_REVERSING then
                if E.rowEndUpdate(self, dt) then
                    self.fpRowEnd = nil
                    self.state = F.STATE_FINISHED
                end
                return
            end
            self.fpRowEnd = nil
        end
        local before, held = self.state, self.pipeHold ~= nil
        local r = baseUpdateRowEndF(self, dt)
        -- benne pleine, ou trémie vidée et benne pas pleine : elle resterait à côté de la machine qui veut tourner
        local full = before == F.STATE_CHASING and self.state == F.STATE_WAIT_BEFORE_FINISH
        local emptied = held and self.pipeHold == nil and self.state == F.STATE_CHASING and not self.filled and (self.combineFillPercent or 100) <= E.ROW_END_EMPTY
        if full or emptied then
            rowEndTry(self, F.STATE_REVERSING)
        end
        return r
    end
end
-- [FP-FIN benne-recul-bout-de-rang]

-- [FP-DEBUT benne-machine-repartie]
-- ============================================================================================================
-- Arracheuse arrêtée au calcul du trajet, qui repart vers la benne pendant que celle-ci est en route.
-- Vu le 24/12 à 10h37 : trajet calculé vers la machine arrêtée ; 6 s plus tard elle repart dans son rang, la benne
-- garde son trajet le long de la culture, la croise de face du côté du bras, s'arrête à 0,34 m d'elle, puis recule
-- devant elle. L'attente (blocs benne-route-machine-roule et benne-attend-dans-la-ligne) n'est lue qu'au calcul.
-- En route, toutes les MEET_CHECK ms : la machine a bougé de BACK_MOVED m depuis le calcul, elle roule dans son rang, la
-- benne est devant elle et ne va pas dans son sens, et la suite du trajet passe dans sa ligne ou sous son bras quand
-- elle y sera : la benne s'arrête, puis
-- 1. elle va l'attendre dans sa ligne, au bout du rang, dans son sens (E.lineStart), même si ce bout est loin d'elle.
--    Pas le temps de finir de tourner devant elle : la machine s'arrête (AutoDrive:holdCPCombine, comme au vidage)
--    seulement tant que le passage de la benne et le sien se gênent, puis elle repart ;
-- 2. aucune place ou aucun trajet dans la ligne : la machine l'attend et la benne vient à elle arrêtée.
-- BACK_HOLD_MAX ms d'arrêt au plus à chaque fois. Arracheuses conduites par notre plan, tâche EmptyHarvesterTask
-- seulement. Lignes [AD-Route].
-- ============================================================================================================
E.BACK_MOVED = 3         -- m parcourus par la machine depuis le calcul
E.BACK_FACING = 45       -- degrés : moins que ça entre les deux caps = la benne roule dans son sens
E.BACK_MAX = 3           -- arrêts de ce genre au plus par tâche
E.BACK_HALT_MAX = 8000   -- ms pour s'arrêter au plus
E.BACK_PACE = 9          -- km/h : allure de la machine comptée au moins (elle vient de repartir, elle accélère)
E.BACK_WAIT = 1.5        -- fois la durée du rang restant, plus 30 s : attente dans la ligne au plus
E.BACK_START = 5000      -- ms pour redémarrer après l'arrêt demandé
E.BACK_HOLD_MAX = 120000 -- ms d'arrêt de la machine demandés au plus
E.BACK_NO_WAY = 30000    -- ms de calcul au plus, machine arrêtée pour la benne : sans trajet elle repart
E.BACK_STILL = 1000      -- ms sans bouger : la machine est arrêtée pour de bon, sa place de vidage est lue sous le bras

-- côté du bras (1 = à gauche de la machine), bout du bras et gabarit de la benne
function E.backSides(self, mx, mz, mdx, mdz)
    local mode = unloadMode(self)
    if mode == nil or mode.getPipeChaseWayPoint == nil then
        return nil
    end
    local p = mode:getPipeChaseWayPoint(0, mode:getDynamicSideChaseOffsetZ_fromDischargeNode(true))
    local left = (p.x - mx) * mdz - (p.z - mz) * mdx
    local half, front, rear = E.lineSize(self.vehicle)
    local lane = ADRootLane ~= nil and ADRootLane.lane ~= nil and ADRootLane.lane(mode) or nil
    return {side = left >= 0 and 1 or -1, tip = lane ~= nil and lane.tip or math.abs(left) - half + 0.1, half = half, front = front, rear = rear}
end

-- la machine est repartie vers la benne et la suite du trajet la croise : ce qu'il faut écrire au journal ; nil sinon
function E.backRead(self)
    local v, c, aim = self.vehicle, self.combine, self.fpBackAim
    if self.state ~= E.STATE_DRIVING or aim == nil or (self.fpBackN or 0) >= E.BACK_MAX or not isRootMachine(c) or c.components == nil
        or v.ad.drivePathModule == nil or v.ad.drivePathModule.getWayPoints == nil then
        return nil
    end
    local speed = c.getLastSpeed ~= nil and c:getLastSpeed() or 0
    local x, z, dx, dz = poseOf(v)
    local mx, mz, mdx, mdz = poseOf(c)
    local moved = MathUtil.vector2Length(mx - aim.x, mz - aim.z)
    if speed < E.MEET_MIN_SPEED or moved < E.BACK_MOVED or dx * mdx + dz * mdz > math.cos(math.rad(E.BACK_FACING))
        or (x - mx) * mdx + (z - mz) * mdz <= 0 or E.meetRow(c, mx, mz, mdx, mdz) == nil then
        return nil
    end
    local points, index = v.ad.drivePathModule:getWayPoints()
    local g = E.backSides(self, mx, mz, mdx, mdz)
    if points == nil or index == nil or g == nil then
        return nil
    end
    local cross = E.lineCrossing(self, points, g, math.max(1, index), E.LINE_MARGIN_ROLL)
    if cross == nil then
        return nil
    end
    return string.format("a %.0f m de moi, %.1f km/h, %.0f m depuis le calcul de mon trajet : %s", MathUtil.vector2Length(mx - x, mz - z), speed, moved, cross)
end

-- benne arrêtée : dans la ligne au bout du rang, sinon la machine l'attend
function E.backDecide(self)
    local c = self.combine
    local s = self:readSituation()
    if s.speed <= 0.5 or (s.x - s.mx) * s.mdx + (s.z - s.mz) * s.mdz <= 0 then
        meetLog(self, "%s ne vient plus vers moi (%.1f km/h) : trajet calcule", nameOf(c), s.speed)
        self:approachEnd(false)
        self.approachFailedAt = nil
        return
    end
    self:logSituation(s)
    s.meet = E.meetRead(self, s)
    if s.meet ~= nil and s.meet.left > 1 and E.lineStart(self, s) then
        local a = self.approach
        a.back, a.g.pace = true, E.BACK_PACE
        a.waitMax = math.max(E.LINE_WAIT_MAX, s.meet.seconds * E.BACK_WAIT * 1000 + 30000)
        return
    end
    E.backCome(self, "pas de place dans sa ligne")
end

-- la machine l'attend, elle vient à elle : trajet calculé comme vers une machine arrêtée
function E.backCome(self, why)
    meetLog(self, "%s : je demande a %s de m'attendre et je viens a elle", why, nameOf(self.combine))
    self.fpLineN = E.LINE_TRIES
    self.fpBackHold = g_time or 0
    self.approachWaitedAt = g_time or 0
    AutoDrive:holdCPCombine(self.combine)
    -- trajet calculé une fois la machine arrêtée : tant qu'elle roule, le calcul vise la place 23 m derrière elle
    self.approach = {phase = "stopping", t0 = g_time or 0}
    self.state = E.STATE_APPROACH
end

-- en route vers la ligne, relu toutes les MEET_CHECK ms : why = les deux passages se gênent, la machine s'arrête
function E.backPause(self, why)
    local a, now = self.approach, g_time or 0
    if why ~= nil and a.pause == nil and (a.paused or 0) < E.BACK_HOLD_MAX then
        a.pause = now
        meetLog(self, "%s : je demande a %s de m'attendre le temps de passer", why, nameOf(self.combine))
    elseif a.pause ~= nil and (why == nil or (a.paused or 0) >= E.BACK_HOLD_MAX) then
        meetLog(self, "%s peut repartir apres %.0f s d'arret%s", nameOf(self.combine), (now - a.pause) / 1000, why ~= nil and " (trop long)" or "")
        a.pause = nil
        a.stopped = -E.BACK_START -- le temps qu'elle redémarre, elle n'est pas « arrêtée » dans son rang
    end
end

-- arrêt de la machine redemandé à chaque image
function E.backHold(self, dt)
    local a = self.approach
    if self.state == E.STATE_APPROACH and a ~= nil and a.pause ~= nil then
        if a.phase == "drive" then
            a.paused = (a.paused or 0) + dt
            AutoDrive:holdCPCombine(self.combine)
        else
            E.backPause(self, nil)
        end
    end
    if self.fpBackHold == nil then
        return
    end
    local now = g_time or 0
    local coming = self.state == E.STATE_DRIVING or self.state == E.STATE_PATHPLANNING or self.state == E.STATE_APPROACH
    self.fpBackNoWay = self.state == E.STATE_PATHPLANNING and (self.fpBackNoWay or 0) + dt or 0
    coming = coming and self.fpBackNoWay <= E.BACK_NO_WAY -- pas de trajet trouvé : la machine continue son rang
    if coming and now - self.fpBackHold <= E.BACK_HOLD_MAX then
        AutoDrive:holdCPCombine(self.combine)
        return
    end
    meetLog(self, "%s : fin de l'arret demande apres %.0f s (%s)", nameOf(self.combine), (now - self.fpBackHold) / 1000, coming and "trop long" or self.fpBackNoWay > E.BACK_NO_WAY and "pas de trajet" or "je suis arrivee")
    self.fpBackHold = nil
end

local baseGiveUpBack = E.lineGiveUp
function E.lineGiveUp(self, why)
    if self.approach == nil or not self.approach.back then
        return baseGiveUpBack(self, why)
    end
    self.vehicle.ad.pathFinderModule:abort()
    E.backCome(self, string.format("pas d'attente dans la ligne (%s)", tostring(why)))
end

local baseUpdateApproachBack = E.updateApproach
function E:updateApproach(dt)
    local a = self.approach
    if a ~= nil and a.phase == "stopping" then
        local v, still = self.vehicle, self.combine.ad.noMovementTimer
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        local late = (g_time or 0) - a.t0 > E.BACK_HALT_MAX
        if late or (still ~= nil and (still.elapsedTime or 0) > E.BACK_STILL) then
            meetLog(self, "%s %s : trajet calcule vers son bras", nameOf(self.combine), late and "ne s'arrete pas" or "arretee")
            self:approachEnd(false)
            self.approachFailedAt = nil
        end
        return
    end
    if a ~= nil and a.phase == "halt" then
        local v = self.vehicle
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        if (v.lastSpeedReal or 0) <= 0.0002 or (g_time or 0) - a.t0 > E.BACK_HALT_MAX then
            E.backDecide(self)
        end
        return
    end
    return baseUpdateApproachBack(self, dt)
end

local baseOnStartBack = E.approachOnStart
function E:approachOnStart()
    local c = self.combine
    if c ~= nil and c.components ~= nil then
        local x, z = poseOf(c)
        self.fpBackAim = {x = x, z = z}
    end
    return baseOnStartBack(self)
end

local baseUpdateBack = E.update
function E:update(dt)
    if self.state == E.STATE_DRIVING then
        self.fpBackCheck = (self.fpBackCheck or 0) + dt
        if self.fpBackCheck >= E.MEET_CHECK then
            self.fpBackCheck = 0
            local ok, text = pcall(E.backRead, self)
            if ok and text ~= nil then
                self.fpBackN = (self.fpBackN or 0) + 1
                meetLog(self, "%s roule vers moi, %s : je m'arrete et je refais ma route (%d/%d)", nameOf(self.combine), text, self.fpBackN, E.BACK_MAX)
                self.routeIsPartial = false
                self.approach = {phase = "halt", back = true, t0 = g_time or 0}
                self.state = E.STATE_APPROACH
            elseif not ok and not self.fpBackError then
                self.fpBackError = true
                meetLog(self, "lecture en route pas faite : %s", tostring(text))
            end
        end
    else
        self.fpBackCheck = nil
    end
    E.backHold(self, dt)
    return baseUpdateBack(self, dt)
end

local baseGetI18nInfoBack = E.getI18nInfo
function E:getI18nInfo()
    if self.state == E.STATE_APPROACH and self.approach ~= nil and (self.approach.phase == "halt" or self.approach.phase == "stopping") then
        return "$l10n_AD_task_approach_wait; " .. AbstractTask.getHarvesterI18n(self.combine)
    end
    return baseGetI18nInfoBack(self)
end
-- [FP-FIN benne-machine-repartie]
