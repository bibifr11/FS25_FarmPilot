-- [morceau] Meet : croisement avec la machine qui vient. Suite de CatchCombinePipeTaskApproach.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.CatchCombinePipeTaskApproach -- [morceau]
local T, log, nameOf, poseOf, E = fpp.T, fpp.log, fpp.nameOf, fpp.poseOf, fpp.E -- [morceau]

function E:isInCombinePath()
    return false
end

-- fin du demi-tour ou de l'attente : nouveau calcul vers la goulotte
function E:approachEnd(found)
    self.approach = nil
    local x, z = poseOf(self.vehicle)
    if found then
        self.approachTurnedAt, self.approachTurnedX, self.approachTurnedZ = g_time or 0, x, z
    else
        self.approachFailedAt, self.approachFailedX, self.approachFailedZ = g_time or 0, x, z
    end
    local pf = self.vehicle.ad.pathFinderModule
    pf:reset()
    pf:startPathPlanningToPipe(self.combine, false)
    E.allowPartial(self.vehicle)
    self.state = E.STATE_PATHPLANNING
    self:approachOnStart()
end

-- un calcul vers la goulotte vient d'être lancé par la tâche : la situation d'abord
function E:approachOnStart()
    local pf = self.vehicle.ad.pathFinderModule
    self.approachSeenStart = pf.fpPipeStarts
    if self.state ~= E.STATE_PATHPLANNING or not self:approachApplies() then
        return
    end
    local ok, s = pcall(self.readSituation, self)
    if not ok or s == nil then
        return
    end
    self:logSituation(s)
    if s.case == "B" and self:approachStartTurn(s, s.why) then
        pf:abort()
        self.state = E.STATE_APPROACH
        return
    end
    if s.case == "C" and s.meet ~= nil and E.lineStart ~= nil and E.lineStart(self, s) then
        return -- elle va l'attendre dans sa ligne, côté goulotte
    end
    if s.case == "C" and s.routeGap >= E.APPROACH_LANE and (self.approachWaitedAt == nil or (g_time or 0) - self.approachWaitedAt > 5000) then
        pf:abort()
        self.approach = {phase = "wait", t0 = g_time or 0}
        self.state = E.STATE_APPROACH
        log(self, "%s vient vers moi (%.0f m, %.1f km/h, sa route passe a %.0f m) : pas de calcul vers son ancienne place, je l'attends", nameOf(self.combine), s.dist, s.speed, s.routeGap)
        return
    end
    pf.fpApproach = s.sameField
    pf.fpApproachT0 = g_time or 0
end

local baseSetUpE = E.setUp
function E:setUp(...)
    local r = baseSetUpE(self, ...)
    pcall(self.approachOnStart, self)
    return r
end

local baseUpdateE = E.update
function E:update(dt)
    local pf = self.vehicle.ad.pathFinderModule
    if self.state == E.STATE_APPROACH then
        if self.combine == nil or self.combine.components == nil or g_currentMission.nodeToObject[self.combine.components[1].node] == nil then
            self.approach = nil
            self:finished()
            return
        end
        if self.approach == nil then
            self:approachEnd(false)
            return
        end
        self:updateApproach(dt)
        if self.state ~= E.STATE_APPROACH and self.state ~= E.STATE_PATHPLANNING and self.state ~= E.STATE_DRIVING then
            self.state = E.STATE_APPROACH -- la marche commune a posé un état de l'autre tâche
        end
        return
    end
    if self.state == E.STATE_PATHPLANNING and pf.fpSharpStart ~= nil and pf:hasFinished() and self:approachApplies() then
        -- aucun trajet à cause d'un virage trop serré au départ : demi-tour cherché tout de suite
        pf.fpSharpStart = nil
        local ok, s = pcall(self.readSituation, self)
        if ok and s ~= nil and s.sameField and not s.coming and self:approachStartTurn(s, "virage trop serre au depart") then
            self.state = E.STATE_APPROACH
            return
        end
    end
    local t0 = pf.fpApproachT0
    local r = baseUpdateE(self, dt)
    if self.state == E.STATE_DRIVING and t0 ~= nil and pf.fpApproachT0 ~= nil then
        log(self, "trajet vers %s trouve en %d ms%s", nameOf(self.combine), (g_time or 0) - t0, pf.fpLongTried and " (trajet plus long essaye)" or "")
        pf.fpApproachT0 = nil
    end
    if pf.fpPipeStarts ~= self.approachSeenStart then
        pcall(self.approachOnStart, self)
    end
    return r
end

local baseGetI18nInfoE = E.getI18nInfo
function E:getI18nInfo()
    if self.state == E.STATE_APPROACH then
        local harvester = AbstractTask.getHarvesterI18n(self.combine)
        if self.approach ~= nil and self.approach.phase == "wait" then
            return "$l10n_AD_task_approach_wait; " .. harvester
        end
        return "$l10n_AD_task_approach_turn; " .. harvester
    end
    return baseGetI18nInfoE(self)
end

-- [FP-DEBUT benne-route-machine-roule]
-- ============================================================================================================
-- Arracheuse qui roule pendant que la benne appelée vient vers elle (tâche « décharger la machine »).
-- Vu le 23/12 : la benne visait la place derrière la machine, là où la machine était au moment du calcul. La
-- machine venait vers elle : la benne l'a croisée, a roulé jusqu'à cette ancienne place (174 m), puis est revenue
-- (123 m) à la machine arrêtée au bout de son rang, à 27 m de là où la benne était au départ.
-- 1. Avant de partir : le rang à venir de la machine est lu dans son plan (points où l'outil est baissé). Machine
--    qui roule vers la benne, bout de son rang à moins de MEET_END_NEAR m de la benne : la benne l'attend (cas C) dans
--    sa ligne (bloc benne-attend-dans-la-ligne), sur place si aucune place n'y tient, jusqu'à ce que la machine
--    s'arrête, finisse son rang ou soit là ; machine derrière la benne (cas B) : son demi-tour d'abord. La place où elles se retrouveraient
--    est encore en culture au moment du calcul : aucun trajet n'y mène avant le passage de la machine.
-- 2. En route : la benne a croisé la machine, elle s'en éloigne et la fin de son trajet est à plus de MEET_STALE m
--    derrière la place derrière la machine : elle s'arrête et le trajet est recalculé d'où elle est (demi-tour
--    d'abord s'il le faut, comme à tout calcul). Trajet partiel compris : dans un champ en culture il l'est souvent.
-- Arracheuses seulement, tâche EmptyHarvesterTask seulement. Lignes [AD-Route].
-- ============================================================================================================
E.MEET_END_NEAR = 60  -- m : bout du rang de la machine à moins de ça de la benne : elle l'attend
E.MEET_CLOSER = 10    -- m : le bout du rang doit être plus près de la benne que la machine d'au moins ça
E.MEET_WAIT_MAX = 90  -- s de rang restant : au-delà la benne n'attend pas, elle part vers la machine
E.MEET_MIN_SPEED = 2  -- km/h : la machine roule (pour commencer à l'attendre)
E.MEET_ROW_MAX = 600  -- m de rang lus au plus
E.MEET_CHECK = 500    -- ms entre deux lectures en route
E.MEET_PASSED = 8     -- m : benne à plus de ça derrière le milieu de la machine : elles se sont croisées
E.MEET_STALE = 30     -- m : fin du trajet à plus de ça derrière la place derrière la machine
E.MEET_REST = 30      -- m de trajet restant au moins
E.MEET_HOLD = 1000    -- ms pendant lesquels ça doit rester vrai
E.MEET_MAX = 3        -- recalculs au plus par tâche

local function meetLog(task, text, ...)
    print(string.format("[AD-Route] %s: " .. text, tostring(task.vehicle:getName()), ...))
end

local function isRootMachine(c)
    return c ~= nil and ADRootHarvester ~= nil and ADRootHarvester.isRoot ~= nil and ADRootHarvester.isRoot(c) == true
end

-- rang à venir de la machine : ce qu'il lui reste à rouler jusqu'au bout du rang en cours (points de son plan tant
-- que l'outil y est baissé) et où sera son milieu à ce bout (le plan suit sa coupe, devant elle ; la coupe est
-- comptée au milieu du morceau en cours). nil hors d'un rang de notre plan
function E.meetRow(combine, mx, mz, mdx, mdz)
    local task = ADFpHarvestSignals ~= nil and ADFpHarvestSignals.taskOf ~= nil and ADFpHarvestSignals.taskOf(combine) or nil
    local down = task ~= nil and task.an ~= nil and task.an.down or nil
    if task == nil or task.wps == nil or down == nil or task.idx == nil or #task.wps < 2 then
        return nil
    end
    local k = math.max(2, math.min(task.idx, #task.wps))
    if not down[k - 1] then
        return nil -- manœuvre ou chemin : pas dans un rang
    end
    local first, prev = task.wps[k], task.wps[k - 1]
    local seg = MathUtil.vector2Length(first.x - prev.x, first.z - prev.z)
    local lead = math.max(0, (first.x - mx) * mdx + (first.z - mz) * mdz - seg / 2)
    local left, e = seg / 2, k
    while e < #task.wps and down[e] and left < E.MEET_ROW_MAX do
        left = left + MathUtil.vector2Length(task.wps[e + 1].x - task.wps[e].x, task.wps[e + 1].z - task.wps[e].z)
        e = e + 1
    end
    local last, before = task.wps[e], task.wps[e - 1]
    local ux, uz = last.x - before.x, last.z - before.z
    local ul = math.sqrt(ux * ux + uz * uz)
    if ul < 0.01 then
        ux, uz = mdx, mdz
    else
        ux, uz = ux / ul, uz / ul
    end
    return left, last.x - ux * lead, last.z - uz * lead, e, ux, uz
end

-- règle 1 : la machine roule vers la benne et finit son rang près d'elle
function E.meetRead(self, s)
    if s == nil or not s.sameField or s.speed <= 0 or not isRootMachine(self.combine) then
        return nil
    end
    local left, ex, ez, e, ux, uz = E.meetRow(self.combine, s.mx, s.mz, s.mdx, s.mdz)
    if left == nil then
        return nil
    end
    local m = {left = left, ex = ex, ez = ez, point = e, ux = ux, uz = uz}
    m.endDist = MathUtil.vector2Length(ex - s.x, ez - s.z)
    m.ahead = (s.x - s.mx) * s.mdx + (s.z - s.mz) * s.mdz
    m.seconds = left / (s.speed / 3.6)
    -- attente déjà commencée : elle dure tant que la machine roule dans ce rang (jusqu'à son arrêt ou son demi-tour)
    m.keep = left > 1 and m.endDist <= E.MEET_END_NEAR
    m.wait = m.keep and m.ahead > 0 and s.speed >= E.MEET_MIN_SPEED and m.endDist + E.MEET_CLOSER < s.dist and m.seconds <= E.MEET_WAIT_MAX
    return m
end

local baseSituationMeet = E.readSituation
function E:readSituation()
    local s = baseSituationMeet(self)
    local ok, m = pcall(E.meetRead, self, s)
    local waiting = self.approach ~= nil and self.approach.phase == "wait"
    -- machine derrière la benne : le demi-tour d'abord (elle attend ensuite, le nez vers la sortie), sauf s'il vient
    -- d'être cherché ici sans trouver de place
    if s ~= nil and s.case == "B" and not waiting then
        local failed = self.approachFailedAt ~= nil and (g_time or 0) - self.approachFailedAt < T.APPROACH_RETRY
            and MathUtil.vector2Length(s.x - self.approachFailedX, s.z - self.approachFailedZ) < 10
        if not failed then
            return s
        end
    end
    if ok and m ~= nil and (m.wait or (waiting and m.keep)) then
        s.meet = m
        s.onItsWay = true -- l'attente dure tant que c'est vrai
        if s.case ~= "C" then
            s.case, s.coming = "C", true
            s.why = string.format("la machine vient, bout de son rang (point %d) dans %.0f m et %.0f s, a %.0f m de moi", m.point, m.left, m.seconds, m.endDist)
        end
    end
    return s
end

-- règle 2 : la benne a croisé la machine et la fin de son trajet est loin derrière elle
function E.meetPassed(self)
    local v, c = self.vehicle, self.combine
    if self.state ~= E.STATE_DRIVING or not isRootMachine(c) or c.components == nil
        or v.ad.drivePathModule == nil or v.ad.drivePathModule.getWayPoints == nil then
        return nil
    end
    local points, index = v.ad.drivePathModule:getWayPoints()
    if points == nil or index == nil or #points < 2 then
        return nil
    end
    local x, z, dx, dz = poseOf(v)
    local mx, mz, mdx, mdz = poseOf(c)
    local along = (x - mx) * mdx + (z - mz) * mdz
    if along > -E.MEET_PASSED or dx * mdx + dz * mdz >= 0 then
        return nil -- pas encore croisée, ou la benne roule dans le sens de la machine
    end
    local last = points[#points]
    local back = (c.size ~= nil and c.size.length or 10) / 2 + (PathFinderModule.REAR_FALLBACK_GAP or 8) + AutoDrive.getTractorTrainLength(v, true, false) / 2
    local behind = -((last.x - mx) * mdx + (last.z - mz) * mdz) - back
    if behind < E.MEET_STALE then
        return nil
    end
    local rest, px, pz = 0, x, z
    for i = math.max(1, index), #points do
        rest = rest + MathUtil.vector2Length(points[i].x - px, points[i].z - pz)
        px, pz = points[i].x, points[i].z
    end
    if rest < E.MEET_REST then
        return nil
    end
    return {along = -along, behind = behind, rest = rest, x = last.x, z = last.z}
end

local baseUpdateMeet = E.update
function E:update(dt)
    if self.state == E.STATE_DRIVING and (self.fpMeetN or 0) < E.MEET_MAX then
        self.fpMeetCheck = (self.fpMeetCheck or 0) + dt
        if self.fpMeetCheck >= E.MEET_CHECK then
            self.fpMeetCheck = 0
            local ok, m = pcall(E.meetPassed, self)
            local now = g_time or 0
            if not ok or m == nil then
                self.fpMeetSince = nil
            elseif self.fpMeetSince == nil then
                self.fpMeetSince = now
            elseif now - self.fpMeetSince >= E.MEET_HOLD then
                self.fpMeetSince = nil
                self.fpMeetN = (self.fpMeetN or 0) + 1
                local c = self.combine
                meetLog(self, "%s croisee, elle est %.0f m derriere moi (%.1f km/h) : la fin de mon trajet (%.0f,%.0f) est %.0f m derriere la place derriere elle, encore %.0f m a rouler : je m'arrete ici et je recalcule (%d/%d)",
                    nameOf(c), m.along, c.getLastSpeed ~= nil and c:getLastSpeed() or 0, m.x, m.z, m.behind, m.rest, self.fpMeetN, E.MEET_MAX)
                local pf = self.vehicle.ad.pathFinderModule
                self.vehicle.ad.specialDrivingModule:stopVehicle()
                self.vehicle.ad.specialDrivingModule:update(dt)
                pf:reset()
                pf:startPathPlanningToPipe(c, false)
                E.allowPartial(self.vehicle)
                self.routeIsPartial = false
                self.state = E.STATE_PATHPLANNING
            end
        end
    elseif self.state ~= E.STATE_DRIVING then
        self.fpMeetSince, self.fpMeetCheck = nil, nil
    end
    return baseUpdateMeet(self, dt)
end
-- [FP-FIN benne-route-machine-roule]
fpp.meetLog, fpp.isRootMachine = meetLog, isRootMachine -- [morceau]
