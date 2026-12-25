CatchCombinePipeTask = ADInheritsFrom(AbstractTask)
CatchCombinePipeTask.debug = false

CatchCombinePipeTask.TARGET_DISTANCE = 15

CatchCombinePipeTask.STATE_PATHPLANNING = {}
CatchCombinePipeTask.STATE_DRIVING = {}
CatchCombinePipeTask.STATE_REVERSING = {}
CatchCombinePipeTask.STATE_DELAY_PATHPLANNING = {}
CatchCombinePipeTask.STATE_WAIT_BEFORE_FINISH = {}
CatchCombinePipeTask.STATE_FINISHED = {}

CatchCombinePipeTask.MAX_REVERSE_DISTANCE = 18
CatchCombinePipeTask.MIN_COMBINE_DISTANCE = 25
CatchCombinePipeTask.MAX_REVERSE_TIME = 5000
CatchCombinePipeTask.MAX_STUCK_TIME = 60000
CatchCombinePipeTask.MAX_COUNT_NEW_PATHFINDING = 20

-- ------------------------------------------------------------------------------------------------------------
-- FarmPilot : ce fichier reste celui d'AutoDrive, avec des lignes d'accroche (commentées « voir … »).
-- Les ajouts sont rangés par sujet dans des fichiers chargés juste après celui-ci (register.lua) :
--   commun (moissonneuse et ensileuse) :
--     CatchCombinePipeTaskClear.lua         laisser passer la machine, aucun trajet : solutions de repli, reculer
--     CatchCombinePipeTaskHandover.lua      la poursuite prend la main (départ direct : commun ; le reste : ensileuse)
--   ensileuse (la benne roule à côté d'elle en continu) :
--     CatchCombinePipeTaskChopperRoute.lua  trajet en morceaux, attente entre deux calculs, sa trace, reculs
--     CatchCombinePipeTaskChopperUTurn.lua  demi-tours : bande, bout de rang, à l'envers, trajet court inutile
-- Lignes d'origine modifiées sur place : départ direct (setUp), attente variable entre deux calculs
-- (STATE_DELAY_PATHPLANNING, addDelayTimer(6000) retiré), arrivée (angle maxAngle, derrière l'ensileuse) ; textes
-- d'état réécrits (getI18nInfo) ; startNewPathFinding garde ses lignes FarmPilot commentées.
-- ------------------------------------------------------------------------------------------------------------

function CatchCombinePipeTask:new(vehicle, combine)
    local o = CatchCombinePipeTask:create()
    o.vehicle = vehicle
    o.combine = combine
    o.state = CatchCombinePipeTask.STATE_DELAY_PATHPLANNING
    o.wayPoints = nil
    o.stuckTimer = AutoDriveTON:new()
    o.reverseTimer = AutoDriveTON:new()
    o.waitTimer = AutoDriveTON:new()
    o.waitForCheckTimer = AutoDriveTON:new()
    o.waitForCheckTimer.elapsedTime = 4000
    o.taskType = "CatchCombinePipeTask"
    o.newPathFindingCounter = 0
    o.retryDelay = CatchCombinePipeTask.RETRY_DELAY_MIN -- ensileuse : attente entre deux calculs, voir CatchCombinePipeTaskChopperRoute.lua
    o.trailers = nil
    CatchCombinePipeTask.setStateNames(o)
    return o
end

function CatchCombinePipeTask:setUp()
    CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:setUp()")
    local angleToCombineHeading = self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:getAngleToCombineHeading()
    local angleToCombine = self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:getAngleToCombine()

    if angleToCombineHeading < 35 and angleToCombine < 90 and AutoDrive.getDistanceBetween(self.vehicle, self.combine) < 60
        and not self.combine.ad.isFixedPipeChopper
        and not (ADFpHarvestSignals ~= nil and ADFpHarvestSignals.rootTurn ~= nil and ADFpHarvestSignals.rootTurn(self.combine)) then -- [FP benne-rejoint-au-passage] jamais suivie dans son demi-tour
        if self:isStraightLineFree() then self:finished() end -- seulement si la ligne droite est libre, voir CatchCombinePipeTaskHandover.lua
    end
    self.trailers, _ = AutoDrive.getAllUnits(self.vehicle)
    AutoDrive.setTrailerCoverOpen(self.vehicle, self.trailers, true)
end

function CatchCombinePipeTask:update(dt)
    if self.combine ~= nil and g_currentMission.nodeToObject[self.combine.components[1].node] == nil then
        self:finished()
        return
    end
    if self.lastState ~= self.state then
        CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update %s -> %s", tostring(self:getStateName(self.lastState)), tostring(self:getStateName()))
        self.lastState = self.state
        self:resetAllTimers()
    end
    self:sampleCombineHeading() -- ensileuse : cap de la machine, voir CatchCombinePipeTaskChopperUTurn.lua

    if self:updateBandTurnState(dt) then return end -- ensileuse : demi-tour dans la bande, voir CatchCombinePipeTaskChopperUTurn.lua

    -- 25/10: called while a full unloader drives out by the entrance where this one waited: it lets it out first
    if (self.state == CatchCombinePipeTask.STATE_DELAY_PATHPLANNING or self.state == CatchCombinePipeTask.STATE_DRIVING)
        and ADFieldPark.holdForExit(self.vehicle, dt, "a l'entree") then
        return
    end

    if CatchCombinePipeTask.fpLetFinish(self) then -- [FP benne-laisse-finir]
        return
    end

    -- [FP-DEBUT benne-attend-arracheuse-alignee] arracheuse en demi-tour de bout de ligne, pas encore droite et avancée
    -- dans son rang : la benne qui est à côté d'elle attend sur place ; [FP benne-attente-bout-demi-tour] la benne
    -- loin d'elle va se garer sur le récolté près du début du rang suivant, puis attend ; ensuite trajet recalculé
    if (self.state == CatchCombinePipeTask.STATE_DELAY_PATHPLANNING or self.state == CatchCombinePipeTask.STATE_DRIVING)
        and ADFpHarvestSignals ~= nil and ADFpHarvestSignals.rootTurn ~= nil
        and (ADFpHarvestSignals.rootTurn(self.combine) or CatchCombinePipeTask.fpRowTooShort(self) or CatchCombinePipeTask.fpRowAheadWait(self)) then
        if not self.fpRootTurnHold then
            self.fpRootTurnHold = true
            self.fpTurnBack = nil
            self.fpTurnWait = self.fpTurnWait or CatchCombinePipeTask.fpStartTurnWait(self) -- déjà partie avant le demi-tour : fpRowAheadWait
            if self.fpTurnWait == nil then
                print(string.format("[AD-Fin] %s: %s en demi-tour, pas encore droite dans son rang : j'attends sur place", tostring(self.vehicle:getName()),
                    tostring(self.combine.getName ~= nil and self.combine:getName() or "?")))
            end
        elseif self.fpRowHold and ADFpHarvestSignals.rootTurn(self.combine) then -- [FP benne-laisse-finir] rang court fini, demi-tour suivant
            self.fpTurnBack = nil
            if self.fpTurnWait == nil or (self.fpTurnWait.phase == "hold" and not self.fpTurnWait.parked) then
                self.fpTurnWait = CatchCombinePipeTask.fpStartTurnWait(self)
            end
        end
        self.fpRowHold = not ADFpHarvestSignals.rootTurn(self.combine)
        if CatchCombinePipeTask.fpUpdateTurnWait(self, dt) or CatchCombinePipeTask.fpTurnMakeRoom(self, dt) then
            return
        end
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        return
    elseif self.fpRootTurnHold then
        self.fpRootTurnHold = nil
        self.fpTurnWait = nil
        self.fpTurnBack = nil
        self.fpShortSince = nil
        self.fpRowHold = nil
        -- [FP-DEBUT benne-rejoint-chaque-rang] manoeuvre finie : les zones évitées pour aller se garer (rang d'avant, places de
        -- demi-tour) ne valent plus, sinon la ligne vers le bras est refusée ("zone interdite") ; un refus ne vaut que pour son rang
        local pf = self.vehicle.ad.pathFinderModule
        if pf.fpTurnZones ~= nil and pf.blockedZones == pf.fpTurnZones then
            print(string.format("[AD-Route] %s: manoeuvre finie, %d zone(s) evitee(s) pour me garer levee(s)", tostring(self.vehicle:getName()), #pf.fpTurnZones))
            pf.blockedZones = nil
        end
        pf.fpTurnZones = nil
        self.fpJoinBlocked = nil
        -- [FP-FIN benne-rejoint-chaque-rang]
        print(string.format("[AD-Fin] %s: %s droite dans son rang : trajet recalculé vers elle", tostring(self.vehicle:getName()),
            tostring(self.combine.getName ~= nil and self.combine:getName() or "?")))
        self.state = CatchCombinePipeTask.STATE_DELAY_PATHPLANNING
        return
    end
    -- [FP-FIN benne-attend-arracheuse-alignee]
    if CatchCombinePipeTask.fpStoppedForMe(self) then -- [FP benne-vitesse-approche]
        return
    end

    local checkForStuck = (self.vehicle.lastSpeedReal <= 0.0002) and (
        self.state == CatchCombinePipeTask.STATE_DRIVING
    )

    if self:updateVehicleBlocked(dt, checkForStuck) then return end -- ensileuse : arrêté contre un véhicule, voir CatchCombinePipeTaskChopperRoute.lua

    self.stuckTimer:timer(checkForStuck, self.MAX_STUCK_TIME, dt)
    if self.stuckTimer:done()
        -- or AutoDrive.getDistanceBetween(self.vehicle, self.combine) < self.MIN_COMBINE_DISTANCE 
        then
        -- got stuck or to close to combine -> reverse
        CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - STATE_DRIVING stuck")
        self.stuckTimer:timer(false)
        local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
        self.reverseStartLocation = {x = x, y = y, z = z}
        self.state = CatchCombinePipeTask.STATE_REVERSING
        return
    end

    if self:checkClearWay() then return end -- dans la voie de la machine : se dégager, voir CatchCombinePipeTaskClear.lua

    if self:checkBesideInPlace() then return end -- ensileuse : déjà à côté d'elle, voir CatchCombinePipeTaskHandover.lua

    if self:checkEndRowUTurn() then return end -- ensileuse : demi-tour de bout de rang, voir CatchCombinePipeTaskChopperUTurn.lua

    if self:updateClearWayStates(dt) then return end -- se dégager, laisser passer, voir CatchCombinePipeTaskClear.lua

    if self:checkCloseRangeBandTurn() then return end -- ensileuse : poursuite bloquée, demi-tour dans la bande, voir CatchCombinePipeTaskChopperUTurn.lua

    if self:checkCloseRange() then return end -- ensileuse proche : la poursuite prend la main, voir CatchCombinePipeTaskHandover.lua
    -- états ajoutés, retirés de la machine à états ci-dessous :
    if self:updateNoRouteStates(dt) then return end -- reculer tout droit, arrêt sans issue, voir CatchCombinePipeTaskClear.lua
    if self:updateOpenReverseState(dt) then return end -- ensileuse : recul pour ouvrir l'angle, voir CatchCombinePipeTaskChopperRoute.lua

    if self.state == CatchCombinePipeTask.STATE_PATHPLANNING then
        if self.vehicle.ad.pathFinderModule:hasFinished() then
            CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - STATE_PATHPLANNING finished")
            self.newPathFindingCounter = 0
            self.wayPoints = self.vehicle.ad.pathFinderModule:getPath()
            self:checkGuidedDeparture() -- ensileuse : aucun chemin, départ guidé, voir CatchCombinePipeTaskChopperRoute.lua
            if self.wayPoints == nil or #self.wayPoints < 1 then
                --restart
                self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:notifyAboutFailedPathfinder()
                if self:tryNoRouteFallbacks() then return end -- aucun trajet : solutions de repli, voir CatchCombinePipeTaskClear.lua
                --AutoDriveMessageEvent.sendMessageOrNotification(self.vehicle, ADMessagesManager.messageTypes.WARN, "$l10n_AD_Driver_of; %s $l10n_AD_cannot_find_path; %s", 5000, self.vehicle.ad.stateModule:getName(), self.combine.ad.stateModule:getName())
                CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - STATE_PATHPLANNING restarting path finder - with delay")
                self.state = CatchCombinePipeTask.STATE_DELAY_PATHPLANNING
                return
            else
                if self:refuseUselessRoute() then return end -- ensileuse : trajet court inutile refusé, voir CatchCombinePipeTaskChopperUTurn.lua
                self:onRouteFound() -- trajet trouvé : compteurs remis à zéro, voir CatchCombinePipeTaskClear.lua
                self.vehicle.ad.drivePathModule:setWayPoints(self.wayPoints)
                self.state = CatchCombinePipeTask.STATE_DRIVING
                return
            end
        else
            self.vehicle.ad.pathFinderModule:update(dt)
            self.vehicle.ad.specialDrivingModule:stopVehicle()
            self.vehicle.ad.specialDrivingModule:update(dt)
            if self:tryBandFirst() then return end -- ensileuse : la bande coupée avant la grille, voir CatchCombinePipeTaskBandFirst.lua
            return
        end
    elseif self.state == CatchCombinePipeTask.STATE_DELAY_PATHPLANNING then
        CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - STATE_DELAY_PATHPLANNING")
        if self.waitForCheckTimer:timer(true, self.retryDelay or CatchCombinePipeTask.RETRY_DELAY_MIN, dt) then -- attente variable (ensileuse), voir CatchCombinePipeTaskChopperRoute.lua
            if self.newPathFindingCounter > self.MAX_COUNT_NEW_PATHFINDING then
                -- prevent deadlock
                self.state = CatchCombinePipeTask.STATE_FINISHED
                return
            end
            if self:startNewPathFinding() then
                -- FarmPilot : l'appel d'origine pathFinderModule:addDelayTimer(6000) a été retiré ici
                self.state = CatchCombinePipeTask.STATE_PATHPLANNING
                return
            end
        end        
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        return
    elseif self.state == CatchCombinePipeTask.STATE_DRIVING then
        -- check if this is still a clever path to follow
        -- do this by distance of the combine to the last location pathfinder started at
        local x, y, z = getWorldTranslation(self.combine.components[1].node)
        local combineTravelDistance = MathUtil.vector2Length(x - self.combinesStartLocation.x, z - self.combinesStartLocation.z)

        if combineTravelDistance > 85 then
            CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - combine travelled - recalculate path")
            self.preplanning = false -- ensileuse : morceau suivant abandonné, voir CatchCombinePipeTaskChopperRoute.lua
            self.waitForCheckTimer.elapsedTime = 4000
            self.state = CatchCombinePipeTask.STATE_DELAY_PATHPLANNING
            return
        else
            if self:checkPreplannedEnd() then return end -- ensileuse : fin d'un morceau, le suivant en calcul, voir CatchCombinePipeTaskChopperRoute.lua
            if self.vehicle.ad.drivePathModule:isTargetReached() then
                -- check if we have actually reached the target or not
                -- accept current location if we are in a good position to start chasing: distance and angle are important here
                CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - STATE_DRIVING TargetReached")
                local angleToCombine = self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:getAngleToCombineHeading()
                local isCorrectSide = self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:isUnloaderOnCorrectSide()
                -- ensileuse : sur sa trace en courbe, angle admis plus grand, côté libre derrière elle : voir CatchCombinePipeTaskHandover.lua
                local maxAngle
                angleToCombine, isCorrectSide, maxAngle = self:checkChopperArrival(angleToCombine, isCorrectSide)
                if angleToCombine < maxAngle and AutoDrive.getDistanceBetween(self.vehicle, self.combine) < 80 and isCorrectSide and self:isBehindChopper() then
                    CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - STATE_DRIVING -> STATE_FINISHED")
                    self:noteHandover() -- ensileuse : passages de main au même endroit, voir CatchCombinePipeTaskHandover.lua
                    self.state = CatchCombinePipeTask.STATE_FINISHED
                    return
                else
                    if self:onArrivalNotHandedOver(dt, angleToCombine, isCorrectSide) then return end -- ensileuse : attente, demi-tour, essais, voir CatchCombinePipeTaskHandover.lua
                    CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - angle or distance to combine too high - recalculate path now")
                    self.state = CatchCombinePipeTask.STATE_DELAY_PATHPLANNING
                    return
                end
            else
                self.vehicle.ad.drivePathModule:update(dt)
                self:updatePreplanning(dt) -- ensileuse : morceau suivant du trajet, voir CatchCombinePipeTaskChopperRoute.lua
            end
        end
    elseif self.state == CatchCombinePipeTask.STATE_REVERSING then
        local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
        local distanceToReverseStart = MathUtil.vector2Length(x - self.reverseStartLocation.x, z - self.reverseStartLocation.z)
        self.reverseTimer:timer(true, self.MAX_REVERSE_TIME, dt)
        if distanceToReverseStart > self.MAX_REVERSE_DISTANCE or self.reverseTimer:done() then
            self.state = CatchCombinePipeTask.STATE_WAIT_BEFORE_FINISH
            return
        else
            self.vehicle.ad.specialDrivingModule:driveReverse(dt, 15, 1, self.vehicle.ad.trailerModule:canBeHandledInReverse())
        end
    elseif self.state == CatchCombinePipeTask.STATE_WAIT_BEFORE_FINISH then
        CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - STATE_WAIT_BEFORE_FINISH")
        self.waitTimer:timer(true, self.MAX_REVERSE_TIME, dt)
        if self.waitTimer:done() then
            self.state = CatchCombinePipeTask.STATE_FINISHED
            return
        else
            self.vehicle.ad.specialDrivingModule:stopVehicle()
            self.vehicle.ad.specialDrivingModule:update(dt)
            return
        end
    elseif self.state == CatchCombinePipeTask.STATE_FINISHED then
        CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:update - STATE_FINISHED")
        self:finished()
        return
    end
end

function CatchCombinePipeTask:abort()
    ADBandTurn.abort(self.vehicle) -- demi-tour dans la bande arrêté (BandTurnModule.lua)
end

function CatchCombinePipeTask:finished(propagate)
    CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:finished()")
    self.vehicle.ad.taskModule:setCurrentTaskFinished(propagate)
end

function CatchCombinePipeTask:startNewPathFinding()
    self.infoOnTrail = false -- status text
    CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:startNewPathFinding()")
    local pipeChasePos, pipeChaseSide = self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:getPipeChasePosition(true)
    local x, _, z = getWorldTranslation(self.combine.components[1].node)
    local targetFieldId = g_farmlandManager:getFarmlandIdAtWorldPosition(pipeChasePos.x, pipeChasePos.z)
    local combineFieldId = g_farmlandManager:getFarmlandIdAtWorldPosition(x, z)

    -- Only chase the rear on low fill levels of the combine. This should prevent getting into unneccessarily tight spots for the final approach to the pipe.
    -- Also for small fields, there is often no purpose in chasing so far behind the combine as it will already start a turn soon

    local cfillLevel, cfillCapacity, _, cfillFreeCapacity = AutoDrive.getObjectFillLevels(self.combine)
    local cFillRatio = cfillCapacity > 0 and cfillLevel / cfillCapacity or 0

    if cFillRatio > 0.91 or cfillFreeCapacity < 0.1 then
        CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:startNewPathFinding() - Combine is almost full - dont chase for active unloading anymore")
        self:finished(ADTaskModule.DONT_PROPAGATE)
        self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:setToWaitForCall()
        return false
    end

    self.newPathFindingCounter = self.newPathFindingCounter + 1 -- used to prevent deadlock

    if self.combine.ad.isChopper or (pipeChaseSide ~= AutoDrive.CHASEPOS_REAR or (targetFieldId == combineFieldId and cFillRatio <= 0.85)) then
    -- if self.combine:getIsBufferCombine() or (pipeChaseSide ~= AutoDrive.CHASEPOS_REAR and targetFieldId == combineFieldId and cFillRatio <= 0.85) then
        -- is chopper or chase not rear and harvester on correct field and filled < 85% - i.e. combine pipe not in fruit
        CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:startNewPathFinding() - chase pos looks good - calculate path to it...")
        self.vehicle.ad.pathFinderModule:reset()
        -- next piece of a route: planned from the end of the piece being driven
        self.vehicle.ad.pathFinderModule.startPose = self.nextStartPose
        self.vehicle.ad.pathFinderModule.edgeOnly = self.edgeOnly == true
        self.vehicle.ad.pathFinderModule:startPathPlanningToPipe(self.combine, false)
        -- use false to enable pathfinder fallback
        -- no clean route in strict: drive part of the way, this task plans again on arrival
        self.vehicle.ad.pathFinderModule.allowPartialPath = true
        self.combinesStartLocation = {}
        self.combinesStartLocation.x, self.combinesStartLocation.y, self.combinesStartLocation.z = getWorldTranslation(self.combine.components[1].node)
        return true
    else
        CatchCombinePipeTask.debugMsg(self.vehicle, "CatchCombinePipeTask:startNewPathFinding() - chase pos looks bad, is not on the same field or combine's fill level is approaching limit - aborting for now")
        self.waitForCheckTimer:timer(false)
    end
    return false
end

function CatchCombinePipeTask:getExcludedVehiclesForCollisionCheck()
    local excludedVehicles = {}
    if self.state == CatchCombinePipeTask.STATE_DRIVING then
        table.insert(excludedVehicles, self.combine:getRootVehicle())
    end
    return excludedVehicles
end

function CatchCombinePipeTask:setStateNames()
    if self.statesToNames == nil then
        self.statesToNames = {}
        for name, id in pairs(CatchCombinePipeTask) do
            if string.sub(name, 1, 6) == "STATE_" then
                self.statesToNames[id] = name
            end
        end
    end
end

function CatchCombinePipeTask:getStateName(state)
    local requestedState = state
    if requestedState == nil then
        requestedState = self.state
    end
    if requestedState == nil then
        Logging.error("[AD] CatchCombinePipeTask: Could not find name for state ->%s<- !", tostring(requestedState))
    end
    return self.statesToNames[requestedState] or ""
end

function CatchCombinePipeTask:resetAllTimers()
    -- self.stuckTimer:timer(false) -- stuckTimer reset by speed changes
    self.reverseTimer:timer(false)
    self.waitTimer:timer(false)
    self.waitForCheckTimer:timer(false)
end

-- textes d'état : réécrits par FarmPilot (machine nommée, attentes, reculs, demi-tours)
function CatchCombinePipeTask:getI18nInfo()
    local harvester = AbstractTask.getHarvesterI18n(self.combine)
    if self.state == CatchCombinePipeTask.STATE_PATHPLANNING then
        return "$l10n_AD_task_plan_to; " .. harvester
    elseif self.state == CatchCombinePipeTask.STATE_DELAY_PATHPLANNING then
        if self.handoverWaitPrinted and (self.handoverTries or 0) >= CatchCombinePipeTask.HANDOVER_TRIES
            and AutoDrive.getDistanceBetween(self.vehicle, self.combine) < CatchCombinePipeTask.HANDOVER_DISTANCE then
            return "$l10n_AD_task_near; " .. harvester .. ", $l10n_AD_task_wait_behind;"
        elseif self.infoNoPath then
            local left = math.max(0, (self.retryDelay or CatchCombinePipeTask.RETRY_DELAY_MIN) - (self.waitForCheckTimer.elapsedTime or 0))
            return "$l10n_AD_task_no_path_retry;" .. string.format(" %d s", math.ceil(left / 1000))
        end
        return "$l10n_AD_task_plan_to; " .. harvester
    elseif self.state == CatchCombinePipeTask.STATE_DRIVING then
        if self.infoAnticipatedWaitAt ~= nil and (g_time or 0) - self.infoAnticipatedWaitAt < 1000 then
            return "$l10n_AD_task_wait_row_entry; " .. harvester
        elseif self.infoOnTrail then
            return "$l10n_AD_task_follow_trail; " .. harvester
        elseif self.preplanning then
            return "$l10n_AD_task_drive_to; " .. harvester .. ", $l10n_AD_task_plan_next;"
        end
        return "$l10n_AD_task_drive_to; " .. harvester .. string.format(" (%d m)", math.floor(AutoDrive.getDistanceBetween(self.vehicle, self.combine)))
    elseif self.state == CatchCombinePipeTask.STATE_OPEN_REVERSE then
        local info = self.infoReverse or {distance = CatchCombinePipeTask.OPEN_REVERSE_DISTANCE}
        if info.blocked then
            return "$l10n_AD_task_blocked_reverse;" .. string.format(" %d m", math.floor(info.distance + 0.5))
        end
        return "$l10n_AD_task_reverse_by;" .. string.format(" %d m ", math.floor(info.distance + 0.5)) .. "$l10n_AD_task_tracks_open_angle;"
    elseif self.state == CatchCombinePipeTask.STATE_BAND_TURN then
        if self.infoEndRowTurn then
            return "$l10n_AD_task_end_row_turn;"
        end
        return "$l10n_AD_task_band_turn_rescue;"
    elseif self.state == CatchCombinePipeTask.STATE_CLEAR_BACK then
        local cb = self.vehicle.ad.clearBack
        return "$l10n_AD_task_clear_back;" .. string.format(" (%d m)", math.floor((cb ~= nil and cb.total or 0) + (self.clearBackLeg or 0) + 0.5))
    elseif self.state == CatchCombinePipeTask.STATE_NO_WAY_WAIT then
        return "$l10n_AD_task_no_way_stopped;"
    elseif self.state == CatchCombinePipeTask.STATE_CLEAR_WAY then
        return "$l10n_AD_task_clear_way_for; " .. harvester
    elseif self.state == CatchCombinePipeTask.STATE_WAIT_PASS_BY then
        return "$l10n_AD_task_let_pass; " .. harvester
    elseif self.state == CatchCombinePipeTask.STATE_REVERSING then
        return "$l10n_AD_task_stuck_reverse;"
    elseif self.state == CatchCombinePipeTask.STATE_WAIT_BEFORE_FINISH then
        return "$l10n_AD_task_waiting_for_room;"
    end
    return "$l10n_AD_task_drive_to; " .. harvester
end

function CatchCombinePipeTask.debugMsg(vehicle, debugText, ...)
    if CatchCombinePipeTask.debug == true then
        AutoDrive.debugMsg(vehicle, debugText, ...)
    else
        AutoDrive.debugPrint(vehicle, AutoDrive.DC_COMBINEINFO, debugText, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT benne-attente-bout-demi-tour] (21/12, champ 56) arracheuse en demi-tour au bout de la ligne : la benne
-- loin d'elle (plus de TURN_WAIT_FAR) ne reste pas à l'autre bout ; elle va se garer sur le récolté, à côté du
-- début du rang suivant, du côté de la goulotte, hors du rang suivant et hors de la place du demi-tour, dans le
-- champ de la machine. Pas de place ou pas de trajet : attente sur place (comme avant). Benne à côté : inchangé.
-- Culture sur Strict (Moyen et Off inchangés) :
-- - rang où la goulotte est au-dessus de la culture (aucun vidage en roulant) : la place est au début du rang d'après, là
--   où la machine revient goulotte sur le récolté ; la benne y va dès ce rang (fpRowAheadWait) et y reste jusque-là ;
-- - pente régulière du champ permise (vu le 25/12 à 18:18:12 : 8,5 %, 1,25 m sous l'ensemble, 40 places refusées) ; talus
--   ou marche refusés ; écart avec la culture : celui des rangs à venir et de la manœuvre, pas celui d'une longue attente ;
-- - toutes les places du rayon sont regardées, étalées sur plusieurs images ;
-- - le trajet évite la place du demi-tour en cours, celle du suivant et le rang en cours.
-- ------------------------------------------------------------------------------------------------------------
CatchCombinePipeTask.TURN_WAIT_FAR = 30       -- m : au-delà, la benne va se garer près du rang suivant
CatchCombinePipeTask.TURN_WAIT_AHEAD = 25     -- m : place visée, le long du rang suivant après son début (hors du demi-tour)
CatchCombinePipeTask.TURN_WAIT_SIDE = 8       -- m : place visée, sur le côté de la goulotte
CatchCombinePipeTask.TURN_WAIT_ROW = 60       -- m du rang suivant gardés libres
CatchCombinePipeTask.TURN_WAIT_ROW_GAP = 3.5  -- m : écart minimum entre la benne et le rang suivant
CatchCombinePipeTask.TURN_WAIT_TURN_GAP = 20  -- m : écart minimum entre la place et l'arracheuse qui tourne
CatchCombinePipeTask.TURN_WAIT_STOP_GAP = 12  -- m : en route, plus près de l'arracheuse en manoeuvre = arrêt (ne jamais la gêner)
CatchCombinePipeTask.TURN_WAIT_SEARCH = 32    -- m autour de la place visée
CatchCombinePipeTask.TURN_WAIT_TRIES = 40     -- places contrôlées au plus (Moyen et Off)
CatchCombinePipeTask.TURN_WAIT_LOOK = 40      -- places regardées par image (Strict)
CatchCombinePipeTask.TURN_WAIT_GROUND = 8     -- dont places lues au sol par image
CatchCombinePipeTask.TURN_WAIT_SLOPE = 0.2    -- pente entre deux points à 2 m environ : au-delà, talus ou marche
CatchCombinePipeTask.TURN_WAIT_CLEAR = 1      -- m sans culture debout autour de la place
CatchCombinePipeTask.TURN_WAIT_PIPE_GAP = 0.3 -- m entre le bout de la goulotte et la benne garée de ce côté
CatchCombinePipeTask.TURN_WAIT_LATER = 32     -- m : place visée après le début du rang d'après (la machine tourne à ce bout ensuite)
CatchCombinePipeTask.TURN_WAIT_LANE = 6.5     -- m entre l'axe du trajet et le rang en cours
CatchCombinePipeTask.TURN_WAIT_ON_CROP = 0.5  -- part de culture sous la goulotte le long du rang : au moins ça, pas de vidage
CatchCombinePipeTask.TURN_WAIT_CUT = 0.3      -- au plus ça : vidage en roulant
CatchCombinePipeTask.TURN_WAIT_REST = 20      -- m de rang en cours au moins pour partir avant le demi-tour
CatchCombinePipeTask.TURN_WAIT_CHECK = 1000   -- ms entre deux lectures du rang en cours

local function turnWaitName(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

-- début et direction du rang suivant de l'arracheuse (points de son plan à partir du point en cours)
function CatchCombinePipeTask.fpNextRow(combine, from)
    local task = ADFpHarvestSignals ~= nil and ADFpHarvestSignals.taskOf ~= nil and ADFpHarvestSignals.taskOf(combine) or nil
    if task == nil or task.wps == nil then
        return nil
    end
    local i0 = math.max(1, math.min(from or task.idx or 1, #task.wps))
    -- point en cours = repère du demi-tour (bout du rang fini) : le rang suivant commence au 1er point « row »
    for i = i0, math.min(i0 + 5, #task.wps) do
        if task.wps[i].kind == "row" then
            i0 = i
            break
        end
    end
    local p1 = task.wps[i0]
    local row, length, p2 = {p1}, 0, nil
    for i = i0 + 1, #task.wps do
        local a, b = task.wps[i - 1], task.wps[i]
        length = length + MathUtil.vector2Length(b.x - a.x, b.z - a.z)
        table.insert(row, b)
        if p2 == nil and length >= 30 then
            p2 = b
        end
        if length >= CatchCombinePipeTask.TURN_WAIT_ROW then
            break
        end
    end
    if p1 == nil or p2 == nil then
        return nil
    end
    local l = MathUtil.vector2Length(p2.x - p1.x, p2.z - p1.z)
    if l < 1 then
        return nil
    end
    return p1, (p2.x - p1.x) / l, (p2.z - p1.z) / l, row, i0
end

local function turnWaitStrict(vehicle)
    return ADStrictCrop ~= nil and ADStrictCrop.applies ~= nil and ADStrictCrop.applies(vehicle) == true
end

-- place prévue au début du rang d'après
function CatchCombinePipeTask.fpWaitsAhead(w)
    return w ~= nil and w.spot ~= nil and w.spot.from ~= nil
end

-- rang qui contient le point i, sinon le premier qui vient : son dernier point, et le premier du rang d'après (nil : dernier rang)
local function rowEnds(plan, i)
    local wps, down = plan.wps, plan.an ~= nil and plan.an.down or nil
    if down == nil then
        return nil
    end
    while i < #wps and not down[i] do
        i = i + 1
    end
    while i < #wps and down[i] do
        i = i + 1
    end
    local last = i
    while i < #wps and not down[i] do
        i = i + 1
    end
    return last, i < #wps and i or nil
end

-- part de culture debout sous la goulotte le long de ces points (side : 1 = à gauche) ; done : rang récolté d'ici là
local function cropUnderPipe(points, side, reach, done, half)
    local seen, crop = 0, 0
    for i = 2, #points do
        local a, b = points[i - 1], points[i]
        local l = MathUtil.vector2Length(b.x - a.x, b.z - a.z)
        if l > 0.5 then
            local ux, uz = (b.x - a.x) / l, (b.z - a.z) / l
            local x, z = (a.x + b.x) / 2 + uz * side * reach, (a.z + b.z) / 2 - ux * side * reach
            if done == nil or ADTrafficYieldModule.distanceToPolyline(done, x, z) > half then
                seen = seen + 1
                crop = crop + (ADFieldPark.hasGrowingCrop(x, z) and 1 or 0)
            end
        end
    end
    return seen > 0 and crop / seen or done ~= nil and 0 or 1
end

-- culture debout entre le rang et la place (du bord du rang au flanc de la benne) : la benne serait de l'autre côté de la culture
local function cropBetween(c, cx, cz, halfW)
    local far = math.abs((cx - c.p.x) * c.dz - (cz - c.p.z) * c.dx)
    local count = 0
    for d = c.half + 1, far - halfW, 2 do
        local x, z = cx - c.dz * c.side * (far - d), cz + c.dx * c.side * (far - d)
        if (c.now == nil or ADTrafficYieldModule.distanceToPolyline(c.now, x, z) > c.half) and ADFieldPark.hasGrowingCrop(x, z) then
            count = count + 1
        end
    end
    return count >= 2
end

-- places à chercher, dans l'ordre. Côté de la goulotte (fixe sur la machine) dans le sens du rang suivant d'abord, puis
-- l'autre côté, sur le récolté. Strict : avant elles, le début du rang d'après quand la goulotte est au-dessus de la culture
-- dans le rang suivant (ou en cours, hors du demi-tour : seulement celle-là) et sur le récolté dans celui d'après
local function turnWaitPlaces(vehicle, combine)
    local p1, dx, dz, row, i1 = CatchCombinePipeTask.fpNextRow(combine)
    if p1 == nil then
        return nil
    end
    local side = AutoDrive.getPipeSide(combine) == AutoDrive.CHASEPOS_RIGHT and -1 or 1
    local gap = CatchCombinePipeTask.TURN_WAIT_ROW_GAP
    if not turnWaitStrict(vehicle) then
        return {{p = p1, dx = dx, dz = dz, side = side, name = "cote goulotte", why = "cote goulotte : ", rows = {{row, gap}}},
            {p = p1, dx = dx, dz = dz, side = -side, name = "cote oppose a la goulotte", why = "autre cote : ", rows = {{row, gap}}}}
    end
    local list, plan = {}, ADFpHarvestSignals.taskOf(combine)
    local turning = ADFpHarvestSignals.rootTurn(combine)
    local ahead = CatchCombinePipeTask.TURN_ZONE_AHEAD
    local hx, _, hz = getWorldTranslation(combine.components[1].node)
    local mx, _, mz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1)
    local turn = turning and {{x = hx, z = hz}, {x = hx + mx * ahead, z = hz + mz * ahead}} or {} -- les deux points de fpTurnCrossed
    local half = (plan.geo ~= nil and tonumber(plan.geo.width) or 3) / 2 + 1 -- m autour de l'axe d'un rang, récoltés avec lui
    local reach = FieldWorkTaskPocketSense ~= nil and FieldWorkTaskPocketSense.pipe ~= nil and FieldWorkTaskPocketSense.pipe(plan).lateral or 5.5
    local first = turning and i1 or math.max(1, plan.idx or 1)
    local last, after = rowEnds(plan, turning and i1 or math.max(1, first - 1))
    if after ~= nil and last >= first then
        local now = turning and {} or {{x = hx, z = hz}}
        for i = first, last do
            now[#now + 1] = plan.wps[i]
        end
        local q, qx, qz, coming = CatchCombinePipeTask.fpNextRow(combine, after)
        list.crop, list.now = cropUnderPipe(now, side, reach) >= CatchCombinePipeTask.TURN_WAIT_ON_CROP, now
        if q ~= nil and list.crop
            and cropUnderPipe(coming, side, reach, now, half) <= CatchCombinePipeTask.TURN_WAIT_CUT then
            local a, b = plan.wps[last - 1] or plan.wps[last], plan.wps[last]
            local l = math.max(0.01, MathUtil.vector2Length(b.x - a.x, b.z - a.z))
            local ends = {{x = b.x, z = b.z}, {x = b.x + (b.x - a.x) / l * ahead, z = b.z + (b.z - a.z) / l * ahead}}
            list[1] = {p = q, dx = qx, dz = qz, side = side, ahead = CatchCombinePipeTask.TURN_WAIT_LATER, from = after, half = half, wps = plan.wps, turn = turn, ends = ends, now = now,
                name = "rang d'apres, cote goulotte", why = "rang d'apres, cote goulotte : ", rows = {{now, gap}, {coming, math.max(gap, reach + CatchCombinePipeTask.TURN_WAIT_PIPE_GAP)}}}
        end
    end
    if turning and list[1] == nil then -- [FP benne-attend-manoeuvre] goulotte sur la culture au rang suivant : jamais placée pour celui-là
        list[#list + 1] = {p = p1, dx = dx, dz = dz, side = side, half = half, turn = turn, name = "cote goulotte", why = "cote goulotte : ",
            rows = {{row, math.max(gap, reach + CatchCombinePipeTask.TURN_WAIT_PIPE_GAP)}}}
        list[#list + 1] = {p = p1, dx = dx, dz = dz, side = -side, half = half, turn = turn, name = "cote oppose a la goulotte", why = "autre cote : ", rows = {{row, gap}}}
    end
    return list
end

-- sol d'une attente courte (Strict) : les règles de ADFieldPark.isGroundFree, avec la pente locale au lieu du dénivelé sous
-- tout l'ensemble, et la culture debout à TURN_WAIT_CLEAR m au lieu de HARVESTER_CLEARANCE
local function turnWaitGround(area, cx, cz, dx, dz, halfW, halfL, roads, py)
    local Y, P = ADTrafficYieldModule, ADFieldPark
    local slope, clearance, savedArea, relaxed = Y.MAX_SLOPE_DIFF, P.HARVESTER_CLEARANCE, P.area, P.relaxed
    Y.MAX_SLOPE_DIFF, P.HARVESTER_CLEARANCE, P.area, P.relaxed = math.huge, CatchCombinePipeTask.TURN_WAIT_CLEAR, area, false
    local ok, h = pcall(P.isGroundFree, cx, cz, dx, dz, halfW, halfL, roads, py)
    Y.MAX_SLOPE_DIFF, P.HARVESTER_CLEARANCE, P.area, P.relaxed = slope, clearance, savedArea, relaxed
    if not ok then
        error(h, 0)
    end
    if h == nil then
        return nil
    end
    local n, before = math.ceil(halfL), {}
    local step, limit = 2 * halfL / n, CatchCombinePipeTask.TURN_WAIT_SLOPE
    for i = 0, n do
        local d, left = -halfL + step * i, nil
        for s = -1, 1 do
            local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, cx + dx * d + dz * s * halfW, py, cz + dz * d - dx * s * halfW)
            if (before[s] ~= nil and math.abs(y - before[s]) > limit * step) or (left ~= nil and math.abs(y - left) > limit * halfW) then
                P.reject = "talus"
                return nil
            end
            before[s], left = y, y
        end
    end
    return h
end

-- place d'attente, ou nil et la raison ; search : recherche étalée (Strict), nil sans raison = à continuer à l'image suivante
function CatchCombinePipeTask.fpFindTurnWaitSpot(vehicle, combine, search)
    local s = search or {}
    if s.list == nil then
        s.list, s.at, s.why = turnWaitPlaces(vehicle, combine), 1, {}
    end
    if s.list == nil then
        return nil, "rang suivant inconnu"
    end
    while s.list[s.at] ~= nil do
        local c = s.list[s.at]
        local spot, why = CatchCombinePipeTask.fpFindTurnWaitSpotSide(vehicle, combine, c, search ~= nil)
        if spot ~= nil then
            spot.side, spot.from, spot.wps, spot.ends, spot.now = c.name, c.from, c.wps, c.ends, c.now
            return spot
        end
        if why == nil then
            return nil
        end
        s.why[#s.why + 1] = c.why .. tostring(why)
        s.at = s.at + 1
    end
    return nil, table.concat(s.why, " ; ")
end

-- c : début du rang (p), son sens, le côté demandé, les rangs à garder libres (rows), les places de demi-tour (turn : en cours, ends : suivant) ;
-- spread : une part par image, reprise où elle en était (nil sans raison : pas finie)
function CatchCombinePipeTask.fpFindTurnWaitSpotSide(vehicle, combine, c, spread)
    local p1, dx, dz, side = c.p, c.dx, c.dz, c.side
    local strict = turnWaitStrict(vehicle)
    -- GIANTS local +x (left) of the heading is (dz, -dx)
    local ahead = c.ahead or CatchCombinePipeTask.TURN_WAIT_AHEAD
    local qx = p1.x + dx * ahead + dz * side * CatchCombinePipeTask.TURN_WAIT_SIDE
    local qz = p1.z + dz * ahead - dx * side * CatchCombinePipeTask.TURN_WAIT_SIDE
    local hx, _, hz = getWorldTranslation(combine.components[1].node)
    local area = ADFieldPark.getHarvesterArea(hx, hz)
    local halfW = ADTrafficYieldModule.getWidth(vehicle) / 2
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local halfL = (front + rear) / 2
    c.roads = c.roads or ADFieldPark.getWayPointsAround(qx, qz, CatchCombinePipeTask.TURN_WAIT_SEARCH + 40)
    c.refused = c.refused or {}
    local tries, looked, why = 0, 0, c.refused
    local function refuse(r)
        why[r] = (why[r] or 0) + 1
    end
    for radius = c.radius or 0, CatchCombinePipeTask.TURN_WAIT_SEARCH, 4 do
        local n = radius == 0 and 1 or math.max(8, math.floor(2 * math.pi * radius / 4))
        for k = c.radius == radius and c.k or 0, n - 1 do
            if spread and strict and (looked >= CatchCombinePipeTask.TURN_WAIT_LOOK or tries >= CatchCombinePipeTask.TURN_WAIT_GROUND) then
                c.radius, c.k = radius, k
                return nil
            end
            looked = looked + 1
            local a = 2 * math.pi * k / n
            local cx, cz = qx + math.sin(a) * radius, qz + math.cos(a) * radius
            local ok = true
            -- du côté demandé du rang suivant (left = (dz, -dx))
            if ((cx - p1.x) * dz - (cz - p1.z) * dx) * side < 1 then
                refuse("autre cote du rang")
                ok = false
            end
            if ok and area ~= nil and PathFinderModule ~= nil and PathFinderModule.isInFieldArea ~= nil and not PathFinderModule.isInFieldArea(area, cx, cz) then
                refuse("hors du champ de la machine")
                ok = false
            end
            if ok and not strict and ADFieldPark.distanceToFootprint(hx, hz, cx, cz, dx, dz, halfW, halfL) < CatchCombinePipeTask.TURN_WAIT_TURN_GAP then
                refuse("place du demi-tour")
                ok = false
            end
            for _, list in ipairs({c.turn or {}, c.ends or {}}) do
                for _, p in ipairs(list) do
                    if ok and ADFieldPark.distanceToFootprint(p.x, p.z, cx, cz, dx, dz, halfW, halfL) < CatchCombinePipeTask.TURN_ZONE + 1 then
                        refuse("place du demi-tour")
                        ok = false
                    end
                end
            end
            if ok and strict and cropBetween(c, cx, cz, halfW) then
                refuse("de l'autre cote de la culture")
                ok = false
            end
            for _, r in ipairs(ok and c.rows or {}) do
                for _, p in ipairs(ok and r[1] or {}) do
                    if ADFieldPark.distanceToFootprint(p.x, p.z, cx, cz, dx, dz, halfW, halfL) < r[2] then
                        refuse("rang suivant")
                        ok = false
                        break
                    end
                end
            end
            if ok then
                tries = tries + 1
                local py = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, cx, 0, cz)
                ADFieldPark.reject = nil
                local dist = MathUtil.vector2Length(cx - qx, cz - qz)
                if strict then
                    if turnWaitGround(area, cx, cz, dx, dz, halfW, halfL, c.roads, py) ~= nil then
                        -- place du tracteur : la remorque est derrière lui, l'ensemble tient dans la place contrôlée
                        return {x = cx + dx * (halfL - front), y = py, z = cz + dz * (halfL - front), dirX = dx, dirZ = dz, dist = dist}
                    end
                elseif ADFieldPark.isGroundFree(cx, cz, dx, dz, halfW, halfL, c.roads, py) ~= nil then
                    return {x = cx, y = py, z = cz, dirX = dx, dirZ = dz, dist = dist}
                end
                refuse(tostring(ADFieldPark.reject or "sol"))
                if not strict and tries >= CatchCombinePipeTask.TURN_WAIT_TRIES then
                    break
                end
            end
        end
        if not strict and tries >= CatchCombinePipeTask.TURN_WAIT_TRIES then
            break
        end
    end
    local parts = {}
    for r, c in pairs(why) do
        parts[#parts + 1] = string.format("%s %d", r, c)
    end
    return nil, "aucune place (" .. table.concat(parts, ", ") .. ")"
end

-- au début du demi-tour : benne loin -> trajet vers la place d'attente ; nil = attente sur place
function CatchCombinePipeTask.fpStartTurnWait(task)
    local vehicle, combine = task.vehicle, task.combine
    local ok, d = pcall(AutoDrive.getDistanceBetween, vehicle, combine)
    if not ok or d == nil or d <= CatchCombinePipeTask.TURN_WAIT_FAR then
        return nil
    end
    local w = {phase = "search", search = turnWaitStrict(vehicle) and {} or nil, d = d}
    CatchCombinePipeTask.fpSearchTurnWait(task, w)
    return w.phase ~= "hold" and w or nil
end

-- une part de la recherche ; place trouvée : calcul du trajet ; aucune : attente sur place
function CatchCombinePipeTask.fpSearchTurnWait(task, w)
    local vehicle, combine = task.vehicle, task.combine
    local okSpot, spot, why = pcall(CatchCombinePipeTask.fpFindTurnWaitSpot, vehicle, combine, w.search)
    if not okSpot then
        why, spot = tostring(spot), nil
    end
    if spot ~= nil then
        CatchCombinePipeTask.fpGoTurnWait(task, w, spot)
    elseif why ~= nil then
        w.phase = "hold"
        print(string.format("[AD-Fin] %s: %s en demi-tour, benne a %.0f m : pas de place d'attente au bout (%s), j'attends sur place",
            turnWaitName(vehicle), turnWaitName(combine), w.d, tostring(why)))
    end
end

-- trajet vers la place trouvée ; Strict : le calcul évite la place du demi-tour en cours, celle du suivant et le rang en cours
function CatchCombinePipeTask.fpGoTurnWait(task, w, spot)
    local vehicle, combine = task.vehicle, task.combine
    local turning = ADFpHarvestSignals.rootTurn(combine)
    print(string.format("[AD-Fin] %s: %s %s, benne a %.0f m : je vais me garer pres du rang suivant en %.0f,%.0f (%s, a %.0f m de la place visee)",
        turnWaitName(vehicle), turnWaitName(combine), turning and "en demi-tour" or "dans un rang goulotte au-dessus de la culture", w.d, spot.x, spot.z, tostring(spot.side), spot.dist))
    local pf = vehicle.ad.pathFinderModule
    pf:reset()
    if turnWaitStrict(vehicle) then
        local x, _, z = getWorldTranslation(vehicle.components[1].node)
        local zones = {}
        local function avoid(ax, az, radius) -- benne ou place déjà dedans : pas évitée, le trajet est contrôlé après
            if MathUtil.vector2Length(ax - x, az - z) > radius + 1 and MathUtil.vector2Length(ax - spot.x, az - spot.z) > radius then
                zones[#zones + 1] = {x = ax, z = az, radius = radius, byCenter = true}
            end
        end
        if turning then
            local hx, _, hz = getWorldTranslation(combine.components[1].node)
            local dx, _, dz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1)
            local ahead = CatchCombinePipeTask.TURN_ZONE_AHEAD
            for i = 0, 2 do -- elle avance encore de 20 m environ avant de tourner
                avoid(hx + dx * ahead * i, hz + dz * ahead * i, CatchCombinePipeTask.TURN_ZONE + 1)
            end
        end
        for _, p in ipairs(spot.ends or {}) do
            avoid(p.x, p.z, CatchCombinePipeTask.TURN_ZONE)
        end
        for _, p in ipairs(spot.now or {}) do -- un point tous les 4 m environ
            avoid(p.x, p.z, CatchCombinePipeTask.TURN_WAIT_LANE)
        end
        pf.blockedZones = #zones > 0 and zones or nil
        pf.fpTurnZones = pf.blockedZones -- [FP benne-rejoint-chaque-rang] valables le temps de cette manoeuvre seulement
    end
    pf:startPathPlanningTo({x = spot.x, y = spot.y, z = spot.z}, {x = spot.dirX, z = spot.dirZ})
    w.spot, w.phase, w.search = spot, "plan", nil
end

-- le trajet vers le début du rang d'après passe-t-il sur le rang en cours ou dans la place du demi-tour suivant ? distance et point
function CatchCombinePipeTask.fpAheadCrossed(vehicle, spot, points)
    local near, x, z = CatchCombinePipeTask.fpWayCrossed(vehicle, points, 1, CatchCombinePipeTask.TURN_ZONE - 1, function(px, pz)
        local d = math.huge
        for _, p in ipairs(spot.ends) do
            d = math.min(d, MathUtil.vector2Length(px - p.x, pz - p.z))
        end
        return d
    end)
    if near == nil and #spot.now > 1 then
        near, x, z = CatchCombinePipeTask.fpWayCrossed(vehicle, points, 1, CatchCombinePipeTask.TURN_WAIT_LANE - 0.5, function(px, pz)
            return ADTrafficYieldModule.distanceToPolyline(spot.now, px, pz)
        end)
    end
    return near, x, z
end

-- machine dans un rang où sa goulotte est au-dessus de la culture (pas de vidage en roulant), benne appelée et loin : elle va dès
-- maintenant au début du rang d'après, et y reste jusqu'à ce que la machine y soit. Place cherchée une fois par rang, sans arrêter
-- la benne. Machine qui attend une benne (pleine, poche) : elle vient comme avant
function CatchCombinePipeTask.fpRowAheadWait(task)
    local vehicle, combine, w = task.vehicle, task.combine, task.fpTurnWait
    local plan = ADFpHarvestSignals.taskOf ~= nil and ADFpHarvestSignals.taskOf(combine) or nil
    if plan == nil or plan.wps == nil or plan.idx == nil or plan.an == nil or plan.an.down == nil or plan.harvest.waiting or plan.harvest.pocket ~= nil
        or not turnWaitStrict(vehicle) or ADRootHarvester == nil or not ADRootHarvester.isRoot(combine) then
        task.fpAhead = nil
        return false
    end
    if CatchCombinePipeTask.fpWaitsAhead(w) and (w.phase ~= "hold" or w.parked) then
        return plan.idx <= w.spot.from and plan.wps == w.spot.wps
    end
    local now, a = g_time or 0, task.fpAhead
    local k = math.max(1, plan.idx - 1)
    local last = plan.an.down[k] and rowEnds(plan, k) or nil
    if a ~= nil and a.row ~= last then
        a.done, a.stay = true, nil -- plus dans ce rang : recherche laissée
    end
    if a == nil or a.done then
        if a ~= nil and not task.fpRootTurnHold and now >= a.t and now - a.t < CatchCombinePipeTask.TURN_WAIT_CHECK or a ~= nil and a.stay then
            return a.stay == true
        end
        local ok, d = pcall(AutoDrive.getDistanceBetween, vehicle, combine)
        a = {t = now, row = a ~= nil and a.row or nil, done = true}
        task.fpAhead = a
        if last == nil or a.row == last or not ok or d == nil or d <= CatchCombinePipeTask.TURN_WAIT_FAR then
            return false
        end
        local hx, _, hz = getWorldTranslation(combine.components[1].node)
        a.row, a.d = last, d
        if MathUtil.vector2Length(plan.wps[last].x - hx, plan.wps[last].z - hz) < CatchCombinePipeTask.TURN_WAIT_REST then
            return false
        end
        a.search, a.done = {}, false
    end
    local ok, spot, why = pcall(CatchCombinePipeTask.fpFindTurnWaitSpot, vehicle, combine, a.search)
    if ok and spot == nil and why == nil then
        return task.fpRootTurnHold == true -- suite à l'image suivante
    end
    a.done = true
    if not ok or spot == nil then
        why = ok and why or tostring(spot)
        -- [FP benne-attend-manoeuvre] pas de vidage dans ce rang : la benne ne la suit pas, sauf si elle est dans son passage
        local list, x, _, z = a.search.list, getWorldTranslation(vehicle.components[1].node)
        a.stay = list ~= nil and list.crop == true and ADTrafficYieldModule.distanceToPolyline(list.now, x, z) > CatchCombinePipeTask.TURN_WAIT_LANE or nil
        if a.stay then
            task.fpTurnWait = {phase = "hold", d = a.d} -- place déjà cherchée ici ; recherchée au demi-tour suivant
            print(string.format("[AD-Fin] %s: %s remonte goulotte au-dessus de la culture : je ne la suis pas dans ce rang, j'attends sur place (%s)", turnWaitName(vehicle), turnWaitName(combine), why))
            return true
        end
        if why ~= "" then
            print(string.format("[AD-Fin] %s: %s dans un rang goulotte au-dessus de la culture, pas de place au bout ou elle revient (%s)", turnWaitName(vehicle), turnWaitName(combine), why))
        end
        return false
    end
    task.fpTurnWait = {d = a.d}
    CatchCombinePipeTask.fpGoTurnWait(task, task.fpTurnWait, spot)
    return true
end

-- true quand la benne roule (ou calcule) vers sa place d'attente ; false = attente sur place
function CatchCombinePipeTask.fpUpdateTurnWait(task, dt)
    local w = task.fpTurnWait
    if w == nil or w.phase == "hold" then
        return false
    end
    local vehicle = task.vehicle
    if w.phase == "search" then
        CatchCombinePipeTask.fpSearchTurnWait(task, w)
        vehicle.ad.specialDrivingModule:stopVehicle()
        vehicle.ad.specialDrivingModule:update(dt)
        return true
    end
    -- en route vers le début du rang d'après pendant que la machine est encore dans son rang : elle n'est pas en manœuvre
    local turning = not CatchCombinePipeTask.fpWaitsAhead(w) or ADFpHarvestSignals.rootTurn(task.combine)
    if w.phase == "plan" then
        local pf = vehicle.ad.pathFinderModule
        if not pf:hasFinished() then
            pf:update(dt)
            vehicle.ad.specialDrivingModule:stopVehicle()
            vehicle.ad.specialDrivingModule:update(dt)
            return true
        end
        local path = pf:getPath()
        if path == nil or #path < 1 then
            w.phase = "hold"
            print(string.format("[AD-Fin] %s: pas de trajet vers la place d'attente %.0f,%.0f, j'attends sur place", turnWaitName(vehicle), w.spot.x, w.spot.z))
            return false
        end
        -- [FP benne-laisse-finir] jamais à travers la place du demi-tour
        local near, nx, nz
        if turning then
            near, nx, nz = CatchCombinePipeTask.fpTurnCrossed(vehicle, task.combine, path, 1)
        end
        if near == nil and CatchCombinePipeTask.fpWaitsAhead(w) then
            near, nx, nz = CatchCombinePipeTask.fpAheadCrossed(vehicle, w.spot, path)
            if near ~= nil then
                w.phase = "hold"
                print(string.format("[AD-Fin] %s: le trajet vers la place d'attente passe a %.0f m du rang ou du prochain demi-tour de %s (en %.0f,%.0f), pas pris", turnWaitName(vehicle),
                    near, turnWaitName(task.combine), nx, nz))
                return false
            end
        end
        if near ~= nil then
            w.phase = "hold"
            print(string.format("[AD-Fin] %s: le trajet vers la place d'attente passe a %.0f m de %s qui tourne (en %.0f,%.0f), j'attends sur place", turnWaitName(vehicle),
                near, turnWaitName(task.combine), nx, nz))
            return false
        end
        vehicle.ad.drivePathModule:setWayPoints(path)
        w.phase = "drive"
        return true
    end
    -- [FP benne-laisse-finir] relu en route : la machine a bougé
    if turning and (w.checkAt == nil or (g_time or 0) - w.checkAt >= CatchCombinePipeTask.TURN_CHECK) then
        w.checkAt = g_time or 0
        local points, index = vehicle.ad.drivePathModule:getWayPoints()
        local near, nx, nz = CatchCombinePipeTask.fpTurnCrossed(vehicle, task.combine, points, index)
        if near ~= nil then
            w.phase = "hold"
            print(string.format("[AD-Fin] %s: la suite de mon trajet passe a %.0f m de %s qui tourne (en %.0f,%.0f), je m'arrete et j'attends sur place", turnWaitName(vehicle),
                near, turnWaitName(task.combine), nx, nz))
            return false
        end
    end
    -- jamais dans la manoeuvre : trop près de l'arracheuse qui tourne, arrêt et attente sur place
    local okD, d = pcall(AutoDrive.getDistanceBetween, vehicle, task.combine)
    if turning and okD and d ~= nil and d < CatchCombinePipeTask.TURN_WAIT_STOP_GAP then
        w.phase = "hold"
        print(string.format("[AD-Fin] %s: a %.0f m de %s en manoeuvre, je m'arrete et j'attends sur place", turnWaitName(vehicle), d, turnWaitName(task.combine)))
        return false
    end
    if vehicle.ad.drivePathModule:isTargetReached() then
        w.phase, w.parked = "hold", CatchCombinePipeTask.fpWaitsAhead(w)
        print(string.format("[AD-Fin] %s: garee pres du rang suivant en %.0f,%.0f, j'attends que %s soit droite dans son rang",
            turnWaitName(vehicle), w.spot.x, w.spot.z, turnWaitName(task.combine)))
        return false
    end
    vehicle.ad.drivePathModule:update(dt)
    return true
end
-- [FP-FIN benne-attente-bout-demi-tour]

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT benne-laisse-finir] (24/12, champ 56, derniers bouts de rang) la benne ne gêne pas l'arracheuse qui manœuvre :
-- - aucun trajet à travers la place du demi-tour (vu à 12:14:21 et 12:15:17 : les deux arrêtées l'une devant l'autre) ;
-- - rang trop court pour qu'elle arrive avant le demi-tour suivant : elle attend sur place ;
-- - déjà trop près devant la machine qui tourne : elle recule une fois tout droit pour lui laisser la place ;
-- - tout le reste du champ tient dans la trémie : elle attend sur place la fin du champ (ADFpHarvestSignals.lastLoad).
-- Machine arrêtée qui attend une benne : elle vient comme avant.
-- ------------------------------------------------------------------------------------------------------------
CatchCombinePipeTask.TURN_CHECK = 500        -- ms entre deux lectures du trajet pendant le demi-tour
CatchCombinePipeTask.TURN_ZONE = 21.5        -- m : axe du trajet à moins de ça du milieu de la machine = dans la place du demi-tour
CatchCombinePipeTask.TURN_ZONE_AHEAD = 10    -- m : la même place, comptée aussi à partir de ce point devant elle
CatchCombinePipeTask.TURN_ROW_SHORT = 40     -- m de rang restant au plus : peut être trop court
CatchCombinePipeTask.TURN_ROW_PACE = 2.5     -- m/s : allure moyenne de la benne
CatchCombinePipeTask.TURN_ROOM = 25          -- m : benne plus près devant la machine qui tourne : elle recule
CatchCombinePipeTask.TURN_ROOM_BACK = 15     -- m de recul au plus
CatchCombinePipeTask.TURN_ROOM_LEAST = 2     -- m libres derrière au moins
CatchCombinePipeTask.TURN_ROOM_SPEED = 8     -- km/h
CatchCombinePipeTask.TURN_ROOM_TIME = 30000  -- ms au plus

-- la suite du trajet passe-t-elle dans la place du demi-tour ? distance et point, sinon nil. Départ déjà dedans : permis
-- tant que le trajet s'en éloigne
function CatchCombinePipeTask.fpTurnCrossed(vehicle, combine, points, index)
    if points == nil or #points < 1 or combine == nil or combine.components == nil then
        return nil
    end
    local hx, _, hz = getWorldTranslation(combine.components[1].node)
    local dx, _, dz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1)
    local ahead = CatchCombinePipeTask.TURN_ZONE_AHEAD
    local function gap(x, z)
        return math.min(MathUtil.vector2Length(x - hx, z - hz), MathUtil.vector2Length(x - hx - dx * ahead, z - hz - dz * ahead))
    end
    return CatchCombinePipeTask.fpWayCrossed(vehicle, points, index, CatchCombinePipeTask.TURN_ZONE, gap)
end

-- premier point du trajet à moins de limit (distance gap(x, z)) ; départ déjà plus près : permis tant que le trajet s'en éloigne
function CatchCombinePipeTask.fpWayCrossed(vehicle, points, index, limit, gap)
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local last = gap(x, z)
    local inside = last < limit
    for i = math.max(1, index or 1), #points do
        local q = points[i]
        local n = math.max(1, math.ceil(MathUtil.vector2Length(q.x - x, q.z - z)))
        for k = 1, n do
            local px, pz = x + (q.x - x) * k / n, z + (q.z - z) * k / n
            local d = gap(px, pz)
            if d >= limit then
                inside = false
            elseif not inside or d < last - 0.2 then
                return d, px, pz
            end
            last = math.max(last, d)
        end
        x, z = q.x, q.z
    end
    return nil
end

-- m jusqu'au bout du rang de la machine et ce bout ; nil hors d'un rang. Encore au premier point du rang : le rang entier
function CatchCombinePipeTask.fpRowAhead(plan)
    local wps, down = plan.wps, plan.an ~= nil and plan.an.down or nil
    if wps == nil or down == nil or plan.idx == nil then
        return nil
    end
    local k = math.max(1, plan.idx - 1)
    if not down[k] then
        k = k + 1
    end
    if k >= #wps or not down[k] then
        return nil
    end
    local left = 0
    while k < #wps and down[k] and left <= CatchCombinePipeTask.TURN_ROW_SHORT do
        left = left + MathUtil.vector2Length(wps[k + 1].x - wps[k].x, wps[k + 1].z - wps[k].z)
        k = k + 1
    end
    return left, wps[k].x, wps[k].z
end

-- arracheuse droite dans son rang, mais au bout avant que la benne y soit : elle tourne de nouveau tout de suite
function CatchCombinePipeTask.fpRowTooShort(task)
    local combine = task.combine
    if not task.fpRootTurnHold or combine == nil or EmptyHarvesterTask.MEET_MIN_SPEED == nil then
        return false -- seulement une benne qui attendait déjà la fin d'un demi-tour
    end
    local speed = combine.getLastSpeed ~= nil and combine:getLastSpeed() or 0
    local now = g_time or 0
    if speed < EmptyHarvesterTask.MEET_MIN_SPEED then
        -- elle repart juste après son demi-tour ; arrêtée pour de bon : la benne vient
        task.fpShortSince = task.fpShortSince or now
        if now - task.fpShortSince > 3000 then
            return false
        end
        speed = EmptyHarvesterTask.MEET_MIN_SPEED
    else
        task.fpShortSince = nil
    end
    local signals = ADFpHarvestSignals
    local plan = signals ~= nil and signals.taskOf(combine) or nil
    if plan == nil or plan.harvest.waiting then
        return false
    end
    local left, ex, ez = CatchCombinePipeTask.fpRowAhead(plan)
    if left == nil or left > CatchCombinePipeTask.TURN_ROW_SHORT then
        return false
    end
    local x, _, z = getWorldTranslation(task.vehicle.components[1].node)
    local coming = MathUtil.vector2Length(ex - x, ez - z) / CatchCombinePipeTask.TURN_ROW_PACE
    if coming <= left / (speed / 3.6) then
        return false
    end
    if task.fpShortLogged ~= plan.idx then
        if task.fpShortLogged == nil or math.abs(plan.idx - task.fpShortLogged) > 5 then
            print(string.format("[AD-Fin] %s: %s droite dans son rang, mais au bout dans %.0f m (il me faut %.0f s) : j'attends sur place", turnWaitName(task.vehicle),
                turnWaitName(combine), left, coming))
        end
        task.fpShortLogged = plan.idx
    end
    return true
end

-- benne arrêtée trop près devant la machine qui tourne : un recul tout droit ; vrai pendant le recul
function CatchCombinePipeTask.fpTurnMakeRoom(task, dt)
    if task.fpRowHold and CatchCombinePipeTask.fpWaitsAhead(task.fpTurnWait) then
        return false -- la machine est encore dans son rang, la benne va au début du rang d'après
    end
    local v, combine = task.vehicle, task.combine
    local r = task.fpTurnBack
    if r == nil then
        local ok, made = pcall(CatchCombinePipeTask.fpTurnRoom, v, combine)
        r = ok and made or {done = true}
        task.fpTurnBack = r
        if not ok then
            print(string.format("[AD-Fin] %s: place derriere pas lue : %s", turnWaitName(v), tostring(made)))
        elseif r.why ~= nil then
            print(string.format("[AD-Fin] %s: %s tourne a %.0f m devant moi, pas de place pour reculer (%s a %.0f m derriere) : j'attends sur place", turnWaitName(v), turnWaitName(combine), r.d, tostring(r.why), r.room))
        elseif not r.done then
            print(string.format("[AD-Fin] %s: %s tourne a %.0f m devant moi : je recule de %.0f m pour lui laisser la place", turnWaitName(v), turnWaitName(combine), r.d, r.room))
        end
    end
    if r.done then
        return false
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    r.ms = r.ms + dt
    if MathUtil.vector2Length(x - r.x, z - r.z) >= r.room or r.ms > CatchCombinePipeTask.TURN_ROOM_TIME or v.ad.collisionDetectionModule:checkReverseCollision() then
        r.done = true
        print(string.format("[AD-Fin] %s: recule de %.1f m, j'attends que %s soit droite dans son rang", turnWaitName(v), MathUtil.vector2Length(x - r.x, z - r.z), turnWaitName(combine)))
        return false
    end
    v.ad.specialDrivingModule.motorShouldNotBeStopped = false
    v.ad.specialDrivingModule.reverseTarget = r.target
    v.ad.specialDrivingModule:driveReverse(dt, CatchCombinePipeTask.TURN_ROOM_SPEED, 1, v.ad.trailerModule:canBeHandledInReverse())
    return true
end

function CatchCombinePipeTask.fpTurnRoom(v, combine)
    local x, _, z = getWorldTranslation(v.components[1].node)
    local dx, _, dz = AutoDrive.localDirectionToWorld(v, 0, 0, 1)
    local hx, _, hz = getWorldTranslation(combine.components[1].node)
    local d = MathUtil.vector2Length(hx - x, hz - z)
    if d >= CatchCombinePipeTask.TURN_ROOM or (hx - x) * dx + (hz - z) * dz <= 0 or EmptyHarvesterTask.rowEndRoom == nil then
        return {done = true}
    end
    local last, lx, ly, lz, bx, bz = CatchCombinePipeTask.getClearBackRear({vehicle = v, getTrainUnits = CatchCombinePipeTask.getTrainUnits})
    local free, why = EmptyHarvesterTask.rowEndRoom(v, last, lx, lz, bx, bz)
    if free < CatchCombinePipeTask.TURN_ROOM_LEAST then
        return {done = true, d = d, room = free, why = why or "?"}
    end
    local room = math.max(CatchCombinePipeTask.TURN_ROOM_LEAST, math.min(free, CatchCombinePipeTask.TURN_ROOM_BACK, CatchCombinePipeTask.TURN_ROOM - d))
    return {x = x, z = z, d = d, room = room, ms = 0, target = {x = lx - bx * 100, y = ly, z = lz - bz * 100}}
end

-- tout le reste du champ tient dans la trémie : la benne en route s'arrête là et attend l'appel de fin de champ
function CatchCombinePipeTask.fpLetFinish(task)
    if ADFpHarvestSignals == nil or ADFpHarvestSignals.lastLoad == nil or not ADFpHarvestSignals.lastLoad(task.combine) then
        return false
    end
    print(string.format("[AD-Fin] %s: le reste du champ tient dans la tremie de %s : je la laisse finir, j'attends sa fin de champ", turnWaitName(task.vehicle), turnWaitName(task.combine)))
    task:finished(ADTaskModule.DONT_PROPAGATE)
    task.vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:setToWaitForCall()
    return true
end

-- texte : elle attend, elle ne roule pas vers la machine
local baseGetI18nInfoTurn = CatchCombinePipeTask.getI18nInfo
function CatchCombinePipeTask:getI18nInfo()
    if self.fpRootTurnHold and (self.state == CatchCombinePipeTask.STATE_DELAY_PATHPLANNING or self.state == CatchCombinePipeTask.STATE_DRIVING)
        and (self.fpTurnWait == nil or self.fpTurnWait.phase ~= "drive") then
        if self.fpRowHold and CatchCombinePipeTask.fpWaitsAhead(self.fpTurnWait) then
            return "$l10n_AD_task_wait_row_entry; " .. AbstractTask.getHarvesterI18n(self.combine) -- elle est dans son rang, pas en demi-tour
        end
        return "$l10n_AD_task_waiting_comma; " .. AbstractTask.getHarvesterI18n(self.combine) .. " $l10n_AD_task_is_turning;"
    end
    return baseGetI18nInfoTurn(self)
end
-- [FP-FIN benne-laisse-finir]

-- [FP-DEBUT benne-vitesse-approche]
-- ============================================================================================================
-- Benne partie vers une arracheuse qui roulait ; l'arracheuse s'arrête au bout de son rang et attend, bras sorti. Avant :
-- trajet jusqu'au bras, puis poursuite comme derrière une machine qui roule (aucun arrêt prévu sous le bras). Elle est
-- rappelée aussitôt comme pour toute arracheuse arrêtée (EmptyHarvesterTask) : trajet jusqu'au bras, arrêt, vidage, recul.
-- Regardé avant chaque calcul de trajet, et à la fin d'un trajet qui s'arrête loin du bras (STOPPED_FAR).
-- ============================================================================================================
CatchCombinePipeTask.STOPPED_FAR = 20 -- m

function CatchCombinePipeTask.fpStoppedForMe(task)
    local combine, vehicle = task.combine, task.vehicle
    local arrived = task.state == CatchCombinePipeTask.STATE_DRIVING and vehicle.ad.drivePathModule:isTargetReached()
    if not arrived and task.state ~= CatchCombinePipeTask.STATE_DELAY_PATHPLANNING then
        return false
    end
    if combine == nil or combine.ad == nil or ADRootHarvester == nil or not ADRootHarvester.isRoot(combine)
        or ADFpHarvestSignals == nil or not ADFpHarvestSignals.isWaitingFull(combine)
        or not AutoDrive.isPipeOut(combine) or combine.ad.noMovementTimer.elapsedTime <= 500 then
        return false
    end
    local mode = vehicle.ad.modes[AutoDrive.MODE_UNLOAD]
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local place = mode:getPipeChasePosition(true)
    local far = place ~= nil and MathUtil.vector2Length(place.x - x, place.z - z) or math.huge
    if arrived and far <= CatchCombinePipeTask.STOPPED_FAR then
        return false
    end
    print(string.format("[AD-Route] %s: %s arretee, bras sorti, elle attend : je viens m'arreter sous le bras (place a %.0f m)", turnWaitName(vehicle), turnWaitName(combine), far))
    task:finished(ADTaskModule.DONT_PROPAGATE)
    mode:setToWaitForCall()
    return true
end
-- [FP-FIN benne-vitesse-approche]
