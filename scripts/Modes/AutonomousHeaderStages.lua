-- [morceau] Stages : étapes du tracteur et de la machine. Suite de AutonomousHeader.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADHeaderFlow = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousHeader -- [morceau]
local nameOf, label, log, isGone, attacherOf, rootOf = fpp.nameOf, fpp.label, fpp.log, fpp.isGone, fpp.attacherOf, fpp.rootOf -- [morceau]
local stopHere = fpp.stopHere -- [morceau]
ADHeaderFlow.stopHere = stopHere

-- départ du tracteur appelé : remorque attelée d'abord (attelage arrière habituel), puis le champ
function ADHeaderFlow.tractorStart(mode, job)
    local t = mode.vehicle
    local sm = t.ad.stateModule
    if (job.phase ~= "deliver" and job.phase ~= "collect") or job.cancelled or isGone(job.trailer) then
        ADHeaderFlow.endJob(job)
        return false
    end
    if not sm:isActive() then
        t:startAutoDrive()
        if not sm:isActive() then
            return true
        end
    end
    mode:reset()
    local attacher = attacherOf(job.trailer)
    if attacher == nil then
        log("%s : va atteler la remorque « %s »", nameOf(t), label(job.trailer))
        mode.fetchSide = nil
        mode:startFetch(job.trailer)
        return true
    end
    if rootOf(attacher) ~= t then
        job.cancelled = true
        log("%s : remorque « %s » attelée ailleurs, arrêt", nameOf(t), label(job.trailer))
        stopHere(mode, "AD_autonomous_headerBusy", label(job.trailer))
        return true
    end
    local marker = ADGraphManager:getMapMarkerById(job.fieldId)
    if marker == nil then
        job.cancelled = true
        stopHere(mode, nil)
        return true
    end
    log("%s : amène « %s » à « %s » (%s)", nameOf(t), label(job.trailer), tostring(marker.name), job.phase)
    AutonomousMode.message(t, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerTrailerGo", tostring(marker.name))
    mode.headerStage = "toField"
    job.trailerLeft = true -- la moissonneuse peut partir derrière (AutonomousHeaderFollow.lua)
    mode.driveToDestinationTask = DriveToDestinationTask:new(t, marker.id)
    if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_headerTrailer", marker.name) end
    t.ad.taskModule:addTask(mode.driveToDestinationTask)
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Étapes (enveloppe de AutonomousMode:handleFinishedTask) : true = fin de tâche prise en charge ici
-- ------------------------------------------------------------------------------------------------------------
function ADHeaderFlow.handleStage(mode)
    local stage = mode.headerStage
    if stage == nil then
        return false
    end
    local v = mode.vehicle
    local job = v.ad.fpHeaderJob
    local task = mode.headerTask
    mode.headerTask = nil
    local result = task ~= nil and task.result or nil
    if stage == "waitTractor" then
        -- changement de barre : un tracteur est libre, la bonne barre est amenée (départ habituel, onStart)
        mode.headerStage = nil
        if result ~= "ok" then
            log("%s : pas de tracteur libre pour la barre suivante (%s), arrêt", nameOf(v), tostring(result))
            stopHere(mode, "AD_autonomous_headerTimeout")
            return true
        end
        mode:reset()
        mode:start()
        return true
    end
    if stage == "tankWait" then
        -- (15/11) fin de champ, trémie pas encore vidée : nouveau contrôle (tankRetry)
        mode.headerStage = nil
        ADHeaderFlow.tankRetry(mode, result)
        return true
    end
    if stage == "fieldEndWait" then
        -- (15/11) fin de champ, pas de remorque vide ou pas de tracteur : nouvel essai (fieldEndRetry)
        mode.headerStage = nil
        ADHeaderFlow.fieldEndRetry(mode, result)
        return true
    end
    if stage == "toHeader" then
        -- au bout de la route vers la barre (ou route lâchée près d'elle) : l'attelage habituel
        local header = mode.headerGoal
        mode.headerStage = nil
        mode.headerGoal = nil
        mode.driveToDestinationTask = nil
        if v.ad.isStoppingWithError or isGone(header) then
            if job ~= nil then
                job.cancelled = true
            end
            log("%s : pas de route jusqu'à la barre, arrêt", nameOf(v))
            stopHere(mode, nil)
            return true
        end
        ADHeaderFlow.startHeaderFetch(mode, header)
        return true
    end
    if job == nil then
        stopHere(mode, nil)
        return true
    end
    if job.tractor == v then
        ADHeaderFlow.tractorStage(mode, job, stage, result)
    else
        ADHeaderFlow.combineStage(mode, job, stage, result)
    end
    return true
end

function ADHeaderFlow.tractorStage(mode, job, stage, result)
    local t = mode.vehicle
    if stage == "toField" then
        mode.driveToDestinationTask = nil
        if t.ad.isStoppingWithError then
            job.cancelled = true
            stopHere(mode, nil)
            return
        end
        if ADHeaderFlow.startBackIn ~= nil and ADHeaderFlow.startBackIn(mode, job) then
            return -- la remorque est reculée dans l'entrée du champ (AutonomousHeaderBackIn.lua)
        end
        if ADHeaderFlow.onArrival(mode, job) then
            return -- demi-tour (AutonomousHeaderSpot.lua)
        end
        if job.phase == "collect" then
            -- fin : il entre dans le champ jusqu'à la moissonneuse, elle ne vient pas à lui (AutonomousHeaderCollect.lua)
            ADHeaderFlow.collectEnter(mode, job)
            return
        end
        ADHeaderFlow.tractorWait(mode, job)
    elseif stage == "turn" then
        if t.ad.isStoppingWithError then
            job.cancelled = true
            stopHere(mode, nil)
            return
        end
        if result ~= "ok" then
            log("%s : déplacement pas fini (%s), attend là", nameOf(t), tostring(result))
        elseif ADHeaderFlow.onArrival(mode, job) then
            return -- pas dégagé ici non plus : endroit suivant (AutonomousHeaderSpot.lua)
        end
        ADHeaderFlow.tractorWait(mode, job)
    elseif stage == "backIn" then
        ADHeaderFlow.backInDone(mode, job, result) -- AutonomousHeaderBackIn.lua
    elseif stage == "intoField" then
        ADHeaderFlow.collectPlaced(mode, job, result) -- AutonomousHeaderCollect.lua
    elseif stage == "intoFieldRetry" then
        ADHeaderFlow.collectRetry(mode, job, result) -- AutonomousHeaderCollect.lua
    elseif stage == "wait" then
        job.trailerReady = false
        if job.collectMove and result == "ok" and not job.cancelled and not job.headerDropped then
            -- la moissonneuse n'a pas trouvé de chemin jusqu'à la remorque : la remorque va à un autre endroit
            ADHeaderFlow.collectMoveOn(mode, job) -- AutonomousHeaderCollect.lua
            return
        end
        if job.moveRequested and result == "ok" and not job.cancelled and not job.headerTaken then
            -- la moissonneuse n'a pas trouvé de chemin jusqu'à la barre : la remorque va ailleurs
            job.moveRequested = nil
            if ADHeaderFlow.moveOn(mode, job, "la moissonneuse n'arrive pas jusqu'à la barre", true) then
                return
            end
            job.cancelled = true
            log("%s : plus d'endroit où mettre la remorque, arrêt", nameOf(t))
            stopHere(mode, nil) -- le message est déjà affiché (moveOn)
            return
        end
        job.moveRequested = nil
        if result ~= "ok" or job.cancelled then
            job.cancelled = true
            log("%s : attente finie sans la moissonneuse (%s), arrêt", nameOf(t), tostring(result))
            stopHere(mode, "AD_autonomous_headerTimeout")
            return
        end
        if job.phase == "deliver" then
            -- barre prise : remorque vide rangée à sa place, puis le tracteur se gare (libre pendant la récolte)
            job.phase = "harvest"
            job.backIn = nil -- la remorque repart de l'entrée du champ (AutonomousHeaderBackIn.lua)
            t.ad.fpHeaderJob = nil
            ADHeaderFlow.parkTrailer(mode, job)
        else
            t.ad.fpHeaderJob = nil -- la moissonneuse garde le sien jusqu'à sa place
            ADHeaderFlow.parkTrailer(mode, job)
        end
    else
        -- « home » : garé avec la remorque vide, il attend l'appel de fin de champ
        mode.driveToDestinationTask = nil
        log("%s : garé avec la remorque vide pendant la récolte", nameOf(t))
        stopHere(mode, nil)
    end
end

function ADHeaderFlow.tractorWait(mode, job)
    local t = mode.vehicle
    job.trailerReady = true
    log("%s : remorque en place, attend la moissonneuse (%s)", nameOf(t), job.phase)
    if job.phase == "deliver" then
        ADHeaderFlow.startWait(mode, "wait", function() return job.headerTaken or job.cancelled or job.moveRequested end)
    else
        ADHeaderFlow.startWait(mode, "wait", function() return job.headerDropped or job.cancelled or job.collectMove end)
    end
end

-- remorque sans place de parking : le tracteur rentre à sa place avec elle
function ADHeaderFlow.goHome(mode, job)
    local t = mode.vehicle
    local park = t.advd ~= nil and t.advd.parkDestination or -1
    local marker = park ~= nil and park >= 1 and ADGraphManager:getMapMarkerById(park) or nil
    if marker == nil then
        log("%s : pas de place de parking, reste au champ", nameOf(t))
        stopHere(mode, nil)
        return
    end
    log("%s : rentre à « %s » avec la remorque", nameOf(t), tostring(marker.name))
    AutonomousMode.message(t, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerHome", tostring(marker.name))
    mode.headerStage = "home"
    t.ad.onRouteToPark = true
    mode.driveToDestinationTask = DriveToDestinationTask:new(t, marker.id)
    if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_park", marker.name) end
    t.ad.taskModule:addTask(mode.driveToDestinationTask)
end

-- barre reposée : la remorque va à sa place et y est dételée, puis le tracteur à la sienne (étapes habituelles de
-- AutonomousMode:handleParkStage, comme parkWithToolDrop, le tracteur roulant déjà)
function ADHeaderFlow.parkTrailer(mode, job)
    local t = mode.vehicle
    local trailer = job.trailer
    local toolPark = trailer.advd ~= nil and trailer.advd.parkDestination or -1
    local toolMarker = toolPark ~= nil and toolPark >= 1 and ADGraphManager:getMapMarkerById(toolPark) or nil
    local tractorPark = t.advd ~= nil and t.advd.parkDestination or -1
    local tractorMarker = tractorPark ~= nil and tractorPark >= 1 and tractorPark ~= toolPark and ADGraphManager:getMapMarkerById(tractorPark) or nil
    if toolMarker == nil or tractorMarker == nil then
        log("%s : remorque ou tracteur sans place de parking, ramené à la place du tracteur", nameOf(t))
        AutonomousMode.message(t, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_dropNoToolPark")
        ADHeaderFlow.goHome(mode, job)
        return
    end
    mode:reset()
    mode.parkStage = "tool"
    mode.parkTool = trailer
    mode.tractorParkId = tractorPark
    mode.driveToDestinationTask = DriveToDestinationTask:new(t, toolMarker.id)
    if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_toolPark", toolMarker.name) end
    t.ad.taskModule:addTask(mode.driveToDestinationTask)
    log("%s : la remorque va à sa place « %s », puis le tracteur à « %s »", nameOf(t), tostring(toolMarker.name), tostring(tractorMarker.name))
end

function ADHeaderFlow.combineStage(mode, job, stage, result)
    local v = mode.vehicle
    if ADHeaderFlow.followStage(mode, job, stage, result) then
        return -- elle suit la remorque (AutonomousHeaderFollow.lua)
    end
    if stage == "waitTrailer" then
        if result ~= "ok" or job.cancelled then
            job.cancelled = true
            if job.fetchNoPath then
                -- pas de chemin jusqu'à la barre et plus d'endroit où déplacer la remorque : le message de l'attelage
                log("%s : pas de chemin jusqu'à la barre, plus d'endroit où déplacer la remorque, arrêt", nameOf(v))
                stopHere(mode, "AD_autonomous_fetchNoPath", label(job.header))
                return
            end
            log("%s : la remorque n'est pas venue (%s), arrêt", nameOf(v), tostring(result))
            stopHere(mode, "AD_autonomous_headerTimeout")
            return
        end
        log("%s : remorque au champ, va atteler la barre", nameOf(v))
        ADHeaderFlow.goToHeader(mode, job.header)
    elseif stage == "waitCollect" then
        if result ~= "ok" or job.cancelled then
            job.cancelled = true
            log("%s : la remorque n'est pas revenue (%s), arrêt", nameOf(v), tostring(result))
            stopHere(mode, "AD_autonomous_headerTimeout")
            return
        end
        -- (14/11) la remorque est venue à côté d'elle (AutonomousHeaderCollect.lua) : elle y va tout droit, jamais par
        -- la route avec la barre
        log("%s : remorque à côté, va poser la barre", nameOf(v))
        ADHeaderFlow.startDrop(mode, job)
    elseif stage == "drop" then
        if result ~= "ok" then
            if ADHeaderFlow.collectDropFailed(mode, job, result) then
                return -- la remorque va à un autre endroit, nouvel essai (AutonomousHeaderCollect.lua)
            end
            job.cancelled = true
            log("%s : barre pas posée (%s), arrêt", nameOf(v), tostring(result))
            stopHere(mode, "AD_autonomous_headerDropFailed", tostring(result))
            return
        end
        local depth = ADHeaderFlow.headerBox(job.header)
        local back = depth + ADHeaderFlow.BACK_MARGIN
        log("%s : barre posée sur « %s », recul de %.0f m", nameOf(v), label(job.trailer), back)
        mode.headerStage = "backoff"
        mode.headerTask = ADFrontBackOffTask:new(v, back, false, nil)
        v.ad.taskModule:addTask(mode.headerTask)
    elseif stage == "backoff" then
        job.headerDropped = true -- le tracteur emmène la remorque
        if job.swap then
            -- changement de barre : la bonne barre est amenée dès qu'un tracteur est libre (souvent le même, une fois
            -- la remorque rangée)
            v.ad.fpHeaderJob = nil
            log("%s : barre reposée, attend un tracteur libre pour la suivante", nameOf(v))
            ADHeaderFlow.startWait(mode, "waitTractor", function() return ADHeaderFlow.readyToDeliver(v) end)
            return
        end
        local park = v.advd ~= nil and v.advd.parkDestination or -1
        local marker = park ~= nil and park >= 1 and ADGraphManager:getMapMarkerById(park) or nil
        if marker == nil then
            log("%s : pas de place de parking, reste ici", nameOf(v))
            stopHere(mode, nil)
            return
        end
        log("%s : va à sa place « %s »", nameOf(v), tostring(marker.name))
        mode.headerStage = "park"
        v.ad.onRouteToPark = true
        mode.driveToDestinationTask = DriveToDestinationTask:new(v, marker.id)
        if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_park", marker.name) end
        v.ad.taskModule:addTask(mode.driveToDestinationTask)
    else
        -- « park »
        mode.driveToDestinationTask = nil
        v.ad.fpHeaderJob = nil
        log("%s : garée", nameOf(v))
        if ADParkButton ~= nil and ADParkButton.onParked ~= nil then ADParkButton.onParked(v) end
        stopHere(mode, nil)
    end
end

function ADHeaderFlow.startDrop(mode, job)
    mode.headerStage = "drop"
    mode.headerTask = ADHeaderDropTask:new(mode.vehicle, job.header, job.trailer)
    mode.vehicle.ad.taskModule:addTask(mode.headerTask)
end

-- ------------------------------------------------------------------------------------------------------------
-- À chaque image (enveloppe de AutonomousMode:monitorTasks) : arrêt du tracteur au départ (côté barre dégagé),
-- route de la moissonneuse vers la barre (attelage) lâchée près d'elle
-- ------------------------------------------------------------------------------------------------------------
function ADHeaderFlow.monitor(mode, dt)
    local v = mode.vehicle
    local job = v.ad.fpHeaderJob
    if mode.headerStage == "toField" and job ~= nil and job.tractor == v then
        ADHeaderFlow.checkRouteStop(mode, job) -- arrêt avant le bout, côté barre dégagé (AutonomousHeaderSpot.lua)
        return
    end
    if mode.headerStage == "follow" and job ~= nil and job.combine == v then
        ADHeaderFlow.followMonitor(mode, job, dt) -- derrière la remorque, arrêt avant le chemin (AutonomousHeaderFollow.lua)
        return
    end
    if mode.headerStage ~= "toHeader" then
        return
    end
    local task = mode.driveToDestinationTask
    if task == nil or v.ad.taskModule:getActiveTask() ~= task then
        return
    end
    -- but : le cadre de la barre à atteler
    local goal, what = mode.headerGoal ~= nil and ADAutonomousManager.frontHitch(v, mode.headerGoal, true) or nil, "barre"
    if goal == nil then
        return
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    local d = MathUtil.vector2Length(goal.x - x, goal.z - z)
    if job ~= nil and job.backIn ~= nil then
        -- remorque reculée dans l'entrée du champ : la route est lâchée sur le chemin, avant le virage vers le cadre
        if ADHeaderFlow.backInHandover(mode, job, task) then
            return
        end
    elseif d <= ADHeaderFlow.DROP_HANDOVER then
        log("%s : près de la %s (%.0f m), on lâche la route", nameOf(v), what, d)
        task:finished()
        return
    end
    if math.abs(v.lastSpeedReal or 0) < 0.0003 and d <= ADHeaderFlow.DROP_STUCK_RANGE then
        mode.dropStuck = (mode.dropStuck or 0) + dt
        if mode.dropStuck >= ADHeaderFlow.DROP_STUCK_TIME then
            log("%s : arrêtée près de la %s (%.0f m), on lâche la route", nameOf(v), what, d)
            task:finished()
        end
    else
        mode.dropStuck = 0
    end
end
