-- [morceau] FieldEnd : fin de champ, trémie à vider, coupe à reprendre. Suite de AutonomousHeader.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADHeaderFlow = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousHeader -- [morceau]
local nameOf, label, log, attacherOf, rootOf, stopHere = fpp.nameOf, fpp.label, fpp.log, fpp.attacherOf, fpp.rootOf, fpp.stopHere -- [morceau]
local noteChosen = fpp.noteChosen -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Champ fini (enveloppe de AutonomousMode.parkWithToolDrop) : true = la moissonneuse appelle la remorque
-- (15/11) ou l'attend sur place (startFieldEndWait) : jamais la fin d'origine par la route avec la barre
-- ------------------------------------------------------------------------------------------------------------
-- near (bouton parking, AutonomousHeaderParkButton.lua) : la remorque vient près de la moissonneuse si elle est loin
-- de son champ ; 2e et 3e valeurs quand rien n'est lancé : pourquoi (« noTrailer », « noTractor »...), la remorque
function ADHeaderFlow.onFieldDone(vehicle, forcedTool, near)
    if forcedTool ~= nil or not ADHeaderFlow.isCombine(vehicle) then
        return false
    end
    local sm = vehicle.ad.stateModule
    if sm:getMode() ~= AutoDrive.MODE_AUTONOMOUS or sm:isActive() then
        return false
    end
    local header = ADHeaderFlow.attachedHeader(vehicle)
    if header == nil then
        return false
    end
    -- (15/11) fin de champ : vidée d'abord, la repose de la barre ensuite (pas pour le bouton parking)
    if not near and ADHeaderFlow.tankLevel(vehicle) >= ADHeaderFlow.tankEmptyMin() then
        ADHeaderFlow.startTankWait(vehicle, header)
        return true
    end
    return ADHeaderFlow.fieldEndTry(vehicle, header, near, false)
end

-- ------------------------------------------------------------------------------------------------------------
-- (15/11) Fin de champ : la moissonneuse se fait d'abord vider
-- ------------------------------------------------------------------------------------------------------------
-- Trémie à TANK_EMPTY_MIN l ou plus (le même seuil que les bennes : ADHarvestManager.COMBINE_LAST_LOAD_MIN) : elle ne
-- bouge pas (moteur tournant, la goulotte doit pouvoir vider) et n'appelle pas encore la remorque ; revérifie toutes
-- les TANK_CHECK ms ; sous le seuil, la suite habituelle (fieldEndTry). Côté bennes : waitsForEmptyTank.
ADHeaderFlow.TANK_EMPTY_MIN = 50       -- l : moins dans la trémie = vide (sans HarvestManagerCombineJob.lua)
ADHeaderFlow.TANK_CHECK = 5000         -- ms entre deux contrôles
ADHeaderFlow.TANK_LOG_EVERY = 12       -- contrôles entre deux lignes du journal (1 min)

function ADHeaderFlow.tankEmptyMin()
    return (ADHarvestManager ~= nil and ADHarvestManager.COMBINE_LAST_LOAD_MIN) or ADHeaderFlow.TANK_EMPTY_MIN
end

-- litres dans la trémie (ce qui se vide par la goulotte)
function ADHeaderFlow.tankLevel(vehicle)
    if AutoDrive.getObjectFillLevels == nil then
        return 0
    end
    local ok, level = FarmPilotCall(AutoDrive.getObjectFillLevels, vehicle)
    return (ok and tonumber(level)) or 0
end

-- true tant que la moissonneuse attend d'être vidée avant de reposer sa barre
function ADHeaderFlow.waitsForEmptyTank(vehicle)
    if vehicle == nil or vehicle.ad == nil or vehicle.ad.fpHeaderTankWait == nil or vehicle.ad.stateModule == nil then
        return false
    end
    local mode = vehicle.ad.modes ~= nil and vehicle.ad.modes[AutoDrive.MODE_AUTONOMOUS] or nil
    return vehicle.ad.stateModule:isActive() and mode ~= nil and mode.headerStage == "tankWait"
end

-- la moissonneuse attend sur place d'être vidée ; true = attente lancée
function ADHeaderFlow.startTankWait(vehicle, header)
    local sm = vehicle.ad.stateModule
    local wait = vehicle.ad.fpHeaderTankWait
    if wait == nil or wait.header ~= header then
        wait = { header = header, checks = 0 }
        vehicle.ad.fpHeaderTankWait = wait
        local level = ADHeaderFlow.tankLevel(vehicle)
        print(string.format("[AD-Coupe] %s: champ fini, %.0f l dans la tremie : attend d'etre videe avant de reposer la coupe %s",
            nameOf(vehicle), level, label(header)))
        log("%s : champ fini, %.0f l dans la trémie : attend d'être vidée avant de reposer « %s »", nameOf(vehicle), level, label(header))
        AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 10000, "AD_autonomous_headerEmptyFirst")
    end
    wait.checks = wait.checks + 1
    if wait.checks > 1 and wait.checks % ADHeaderFlow.TANK_LOG_EVERY == 0 then
        print(string.format("[AD-Coupe] %s: attend toujours d'etre videe avant de reposer la coupe (%.0f l, %d s)", nameOf(vehicle),
            ADHeaderFlow.tankLevel(vehicle), wait.checks * ADHeaderFlow.TANK_CHECK / 1000))
    end
    vehicle.ad.onRouteToRefuel = false
    vehicle.ad.onRouteToRepair = false
    vehicle.ad.restartCP = false
    sm:setStartHelper(false)
    if not sm:isActive() then
        vehicle:startAutoDrive()
        if not sm:isActive() then
            return false -- (FarmPilot ne démarre pas : elle reste quand même où elle est)
        end
    end
    local mode = vehicle.ad.modes[AutoDrive.MODE_AUTONOMOUS]
    mode:reset()
    mode.headerStage = "tankWait"
    mode.headerTask = ADHeaderWaitTask:new(vehicle, function() return ADHeaderFlow.attachedHeader(vehicle) ~= header end, ADHeaderFlow.TANK_CHECK)
    mode.headerTask.textKey = "AD_task_autonomous_headerEmptyFirst"
    mode.headerTask.keepMotor = true
    vehicle.ad.taskModule:addTask(mode.headerTask)
    return true
end

-- fin d'un contrôle : encore pleine, elle attend ; vidée, la repose de la barre
function ADHeaderFlow.tankRetry(mode, result)
    local v = mode.vehicle
    local wait = v.ad.fpHeaderTankWait
    local header = ADHeaderFlow.attachedHeader(v)
    if result ~= "timeout" or header == nil or wait == nil or wait.header ~= header then
        v.ad.fpHeaderTankWait = nil
        print(string.format("[AD-Coupe] %s: attente de la vidange finie (%s), plus de barre a reposer : arret", nameOf(v), tostring(result)))
        stopHere(mode, nil)
        return
    end
    if ADHeaderFlow.tankLevel(v) >= ADHeaderFlow.tankEmptyMin() then
        ADHeaderFlow.startTankWait(v, header)
        return
    end
    v.ad.fpHeaderTankWait = nil
    if wait.nextField then
        -- (28/11) vidée avant le champ suivant : arrêt, puis la suite habituelle du champ fini (champ suivant)
        print(string.format("[AD-Coupe] %s: tremie videe (%d s d'attente), depart vers le champ suivant", nameOf(v), wait.checks * ADHeaderFlow.TANK_CHECK / 1000))
        v.ad.fpBaleContinue = true
        stopHere(mode, nil)
        return
    end
    print(string.format("[AD-Coupe] %s: tremie videe (%d s d'attente), repose de la coupe %s", nameOf(v), wait.checks * ADHeaderFlow.TANK_CHECK / 1000, label(header)))
    local ok, err = FarmPilotCall(ADHeaderFlow.fieldEndTry, v, header, false, false)
    if not ok then
        log("ERREUR fin de champ après la vidange : %s", tostring(err))
        stopHere(mode, nil)
    end
end

-- (15/11) jamais de route avec la barre pour aller la poser : pas de remorque porte-barre vide ou pas de tracteur
-- libre, la moissonneuse reste où elle est (à l'arrêt, moteur coupé comme une attente normale), un message au joueur,
-- et un nouvel essai toutes les FIELD_END_RETRY ms. Plus aucun secours par la route (place de la barre, parking
-- d'origine) : l'enveloppe de parkWithToolDrop et les accroches d'ExternalInterface.lua reçoivent true.
ADHeaderFlow.FIELD_END_RETRY = 60000  -- ms entre deux essais
ADHeaderFlow.FIELD_END_LOG_MAX = 3     -- essais écrits un par un dans le journal, ensuite un sur dix

-- une pose de la barre : par la moissonneuse pour une barre sans remorque (AutonomousHeaderGround.lua), sinon sur
-- une remorque amenée par un tracteur ; near : bouton parking (AutonomousHeaderParkButton.lua, il décide lui-même
-- quand rien n'est lancé : 2e et 3e valeurs, la raison et la remorque) ; retry : nouvel essai pendant l'attente
function ADHeaderFlow.fieldEndTry(vehicle, header, near, retry)
    -- barre sans remorque : posée par la moissonneuse (AutonomousHeaderGround.lua)
    if ADHeaderGround ~= nil and ADHeaderGround.startFieldEnd(vehicle, header) then
        return true
    end
    local started, why, trailer = ADHeaderFlow.startCollect(vehicle, header, false, near, true)
    if started or near then
        return started, why, trailer
    end
    ADHeaderFlow.startFieldEndWait(vehicle, header, why, trailer, retry)
    return true
end

-- la moissonneuse attend sur place avec sa barre (pas de remorque vide, pas de tracteur...) ; true = attente lancée
function ADHeaderFlow.startFieldEndWait(vehicle, header, why, trailer, retry)
    local sm = vehicle.ad.stateModule
    local stay = vehicle.ad.fpHeaderStay
    if not retry or stay == nil or stay.header ~= header then
        stay = { header = header, tries = 0 }
        vehicle.ad.fpHeaderStay = stay
    end
    stay.tries = stay.tries + 1
    if stay.tries <= ADHeaderFlow.FIELD_END_LOG_MAX or stay.tries % 10 == 0 or stay.why ~= why then
        print(string.format("[AD-Coupe] %s: champ fini, barre %s pas reposee (%s) : reste sur place, moteur coupe, nouvel essai dans %d s (essai %d)",
            nameOf(vehicle), label(header), tostring(why), ADHeaderFlow.FIELD_END_RETRY / 1000, stay.tries))
    end
    if stay.tries == 1 or stay.why ~= why then
        log("%s : champ fini, « %s » pas reposée (%s) : reste ici avec la barre, nouvel essai toutes les %d s", nameOf(vehicle), label(header),
            tostring(why), ADHeaderFlow.FIELD_END_RETRY / 1000)
        if why == "noTractor" then
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.WARN, 15000, "AD_autonomous_headerStayNoTractor", label(trailer))
        elseif why == "noTrailer" then
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.WARN, 15000, "AD_autonomous_headerStayNoTrailer")
        else
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.WARN, 15000, "AD_autonomous_headerStay")
        end
    end
    stay.why = why
    vehicle.ad.onRouteToRefuel = false
    vehicle.ad.onRouteToRepair = false
    vehicle.ad.restartCP = false
    sm:setStartHelper(false)
    if not sm:isActive() then
        vehicle:startAutoDrive()
        if not sm:isActive() then
            return false -- (FarmPilot ne démarre pas : elle reste quand même où elle est)
        end
    end
    local mode = vehicle.ad.modes[AutoDrive.MODE_AUTONOMOUS]
    mode:reset()
    mode.headerStage = "fieldEndWait"
    -- fini avant l'heure : la barre n'est plus attelée (dételée par le joueur)
    mode.headerTask = ADHeaderWaitTask:new(vehicle, function() return ADHeaderFlow.attachedHeader(vehicle) ~= header end, ADHeaderFlow.FIELD_END_RETRY)
    mode.headerTask.textKey = "AD_task_autonomous_headerStay"
    vehicle.ad.taskModule:addTask(mode.headerTask)
    return true
end

-- fin de l'attente : nouvel essai, ou arrêt si la barre n'est plus là
function ADHeaderFlow.fieldEndRetry(mode, result)
    local v = mode.vehicle
    local stay = v.ad.fpHeaderStay
    local header = ADHeaderFlow.attachedHeader(v)
    if result ~= "timeout" or header == nil or stay == nil or stay.header ~= header then
        v.ad.fpHeaderStay = nil
        print(string.format("[AD-Coupe] %s: attente de fin de champ finie (%s), plus de barre a reposer : arret", nameOf(v), tostring(result)))
        stopHere(mode, nil)
        return
    end
    local ok, err = FarmPilotCall(ADHeaderFlow.fieldEndTry, v, header, false, true)
    if not ok then
        log("ERREUR fin de champ, nouvel essai : %s", tostring(err))
        stopHere(mode, nil)
        return
    end
    if mode.headerStage ~= "fieldEndWait" then
        if stay.tries > 0 then
            print(string.format("[AD-Coupe] %s: fin d'attente apres %d essai(s), la barre %s va etre reposee", nameOf(v), stay.tries, label(header)))
        end
        v.ad.fpHeaderStay = nil
    end
end

-- (14/11) champ fini, réglage « Se garer à la fin du travail » sur Non : une moissonneuse en mode Autonome qui a sa
-- barre la repose quand même (sur sa remorque, ou à sa place pour une barre sans remorque) et va se garer ;
-- true = lancé. Accroche dans ExternalInterface.lua (onCpFinished, onAIJobFinished).
function ADHeaderFlow.fieldEndAlways(vehicle)
    if vehicle == nil or vehicle.ad == nil or vehicle.ad.stateModule == nil or not ADHeaderFlow.isCombine(vehicle) then
        return false
    end
    if vehicle.ad.stateModule:getMode() ~= AutoDrive.MODE_AUTONOMOUS or ADHeaderFlow.attachedHeader(vehicle) == nil then
        return false
    end
    local started = ADHeaderFlow.onFieldDone(vehicle, nil)
    if started then
        log("%s : champ fini, la barre est reposée même si « Se garer à la fin du travail » est sur Non", nameOf(vehicle))
    end
    return started == true
end

-- la moissonneuse appelle la remorque vide pour reposer sa barre ; swap : changement de barre (au champ suivant ou au
-- départ), la bonne barre est amenée ensuite ; true = lancé ; quiet : pas de message quand rien n'est lancé (fin de
-- champ et bouton parking donnent le leur : startFieldEndWait, AutonomousHeaderParkButton.lua)
function ADHeaderFlow.startCollect(vehicle, header, swap, near, quiet)
    local sm = vehicle.ad.stateModule
    local old = vehicle.ad.fpHeaderJob
    -- (16/11) la remorque du travail en cours, sinon celle d'où vient la barre (AutonomousHeaderGround.lua)
    local preferred = old ~= nil and old.trailer or nil
    if preferred == nil and ADHeaderGround ~= nil and ADHeaderGround.fromTrailer ~= nil and header ~= nil then
        preferred = ADHeaderGround.fromTrailer[header]
    end
    local trailer = ADHeaderFlow.findEmptyTrailer(vehicle, header, preferred)
    if trailer == nil then
        if not quiet then
            log("%s : %s, aucune remorque porte-barre vide", nameOf(vehicle), swap and "changement de barre" or "champ fini")
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_headerNoTrailer")
        end
        return false, "noTrailer"
    end
    if old ~= nil and old.tractor ~= nil and old.tractor.ad ~= nil and old.tractor.ad.fpHeaderJob == old then
        old.tractor.ad.fpHeaderJob = nil
    end
    -- (16/11) d'abord le tracteur qui l'a amenée, s'il est libre (garé par le joueur pendant la récolte compris)
    local tractor, why, chosenBusy = ADHeaderFlow.tractorFor(trailer, vehicle, nil, old ~= nil and old.trailer == trailer and old.tractor or nil)
    if tractor == nil then
        if not quiet then
            log("%s : %s, pas de tracteur pour « %s » (%s)", nameOf(vehicle), swap and "changement de barre" or "champ fini", label(trailer), tostring(why))
            AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_headerNoTractor", label(trailer))
        end
        return false, "noTractor", trailer
    end
    -- (12/11) le tracteur roule encore pour ranger cette remorque (barre prise il y a peu) : il est rappelé
    if tractor.ad.stateModule:isActive() and ADHeaderFlow.isParkingTrailer ~= nil and ADHeaderFlow.isParkingTrailer(tractor, trailer) then
        log("%s : « %s » roule encore avec la remorque vide, il est rappelé", nameOf(vehicle), nameOf(tractor))
        tractor:stopAutoDrive()
    end
    local field = (old ~= nil and old.fieldId) or (sm:getFirstMarker() ~= nil and sm:getFirstMarkerId()) or nil
    if swap then
        -- là où elle est : le champ qu'elle vient de finir (AutonomousHarvesterUnloaders.lua), sinon le marqueur le
        -- plus proche
        field = vehicle.ad.fpHeaderPrevField or (ADHeaderFlow.nearestMarkerId ~= nil and ADHeaderFlow.nearestMarkerId(vehicle)) or field
    end
    if near and ADHeaderFlow.nearField ~= nil then
        field = ADHeaderFlow.nearField(vehicle, field) or field
    end
    if field == nil then
        return false, "noField"
    end
    ADHeaderFlow.endJob(old)
    vehicle.ad.onRouteToRefuel = false
    vehicle.ad.onRouteToRepair = false
    vehicle.ad.restartCP = false
    sm:setStartHelper(false)
    vehicle:startAutoDrive()
    if not sm:isActive() then
        return false, "noStart"
    end
    local mode = vehicle.ad.modes[AutoDrive.MODE_AUTONOMOUS]
    mode:reset()
    noteChosen(vehicle, chosenBusy, tractor)
    local job = ADHeaderFlow.newJob(vehicle, tractor, trailer, header, field, "collect")
    job.swap = swap
    log("%s : %s, appelle « %s » avec « %s »", nameOf(vehicle), swap and "changement de barre" or "champ fini", nameOf(tractor), label(trailer))
    if not ADHeaderFlow.callTractor(job) then
        ADHeaderFlow.endJob(job)
        log("%s : « %s » ne part pas, arrêt", nameOf(vehicle), nameOf(tractor))
        stopHere(mode, "AD_autonomous_headerNoTractor", label(trailer))
        return true
    end
    AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerCall", nameOf(tractor))
    ADHeaderFlow.startWait(mode, "waitCollect", function() return job.trailerReady or job.cancelled end)
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
-- une moissonneuse avec sa barre travaille elle-même
local baseHasWorkTool = ADAutonomousManager.hasWorkTool
function ADAutonomousManager.hasWorkTool(vehicle)
    if baseHasWorkTool(vehicle) then
        return true
    end
    return ADHeaderFlow.isCombine(vehicle) and ADHeaderFlow.attachedHeader(vehicle) ~= nil
end

local baseStart = AutonomousMode.start
function AutonomousMode:start(user)
    local ok, handled = FarmPilotCall(ADHeaderFlow.onStart, self)
    if not ok then
        log("ERREUR départ : %s", tostring(handled))
    elseif handled then
        return
    end
    return baseStart(self, user)
end

local baseHandle = AutonomousMode.handleFinishedTask
function AutonomousMode:handleFinishedTask()
    if self.headerStage ~= nil then
        local ok, err = FarmPilotCall(ADHeaderFlow.handleStage, self)
        if not ok then
            log("ERREUR étape %s : %s", tostring(self.headerStage), tostring(err))
            stopHere(self, nil)
        end
        return
    end
    if self.headerFetch ~= nil and self.fetchStage == "attach" then
        -- barre sur la remorque sans chemin jusqu'à elle : la remorque est déplacée (AutonomousHeaderFollow.lua)
        local ok, handled = FarmPilotCall(ADHeaderFlow.onFetchFailed, self)
        if not ok then
            log("ERREUR attelage de la barre : %s", tostring(handled))
        elseif handled then
            return
        end
    end
    return baseHandle(self)
end

local baseMonitor = AutonomousMode.monitorTasks
function AutonomousMode:monitorTasks(dt)
    baseMonitor(self, dt)
    if self.headerStage ~= nil then
        local ok, err = FarmPilotCall(ADHeaderFlow.monitor, self, dt)
        if not ok then
            log("ERREUR route vers la remorque : %s", tostring(err))
        end
    elseif self.headerFetch ~= nil then
        local ok, err = FarmPilotCall(ADHeaderFlow.fetchMonitor, self, dt) -- calcul du chemin borné (AutonomousHeaderFollow.lua)
        if not ok then
            log("ERREUR attelage de la barre : %s", tostring(err))
        end
    end
end

local baseReset = AutonomousMode.reset
function AutonomousMode:reset()
    baseReset(self)
    self.headerStage = nil
    self.headerTask = nil
    self.headerFetch = nil
    self.headerGoal = nil
    self.routeAhead = nil
    self.dropStuck = nil
    self.headerStopChecked = nil
    self.headerStopBefore = nil
    self.followCut = nil
    self.followBehindLogged = nil
    self.followHold = nil
    self.headerPlanTime = nil
    self.headerBackIn = nil
end

-- attelage de la barre posée sur la remorque : la remorque et son tracteur ne sont pas des obstacles
local baseFetchAttach = AutonomousMode.startFetchAttach
function AutonomousMode:startFetchAttach()
    baseFetchAttach(self)
    local header = self.headerFetch
    local task = self.fetchTask
    if header ~= nil and task ~= nil and task.tool == header then
        local trailer = ADHeaderFlow.trailerOf(header)
        local tractor = trailer ~= nil and rootOf(attacherOf(trailer)) or nil
        task.getExcludedVehiclesForCollisionCheck = function(t)
            if t.state ~= nil and t.state >= ADFetchToolTask.STATE_STOPPING then
                return { header, trailer, tractor }
            end
            return {}
        end
        -- (15/11) rien ne roule dans une culture : le chemin jusqu'à la barre n'utilise jamais le secours qui la
        -- traverse (pas de chemin = la remorque est déplacée, AutonomousHeaderFollow.lua : onFetchFailed)
        if trailer ~= nil then
            task.noFallback = true
            -- (26/11) jamais sur un autre champ que celui à récolter ; remorque posée dans le champ à récolter : sa
            -- culture ne compte pas (AutonomousHeaderYard.lua)
            local fetchJob = self.vehicle.ad.fpHeaderJob
            if fetchJob ~= nil and fetchJob.combine == self.vehicle and ADHeaderFlow.fetchRules ~= nil then
                FarmPilotCall(ADHeaderFlow.fetchRules, task, fetchJob)
            end
        end
        -- (12/11) remorque reculée dans l'entrée du champ : une courbe calculée du chemin jusqu'au cadre, pas de
        -- recherche de chemin (AutonomousHeaderBackIn.lua)
        local job = self.vehicle.ad.fpHeaderJob
        if job ~= nil and job.backIn ~= nil and job.combine == self.vehicle and ADHeaderFlow.backInCurve ~= nil then
            task.presetPath = function(vehicle, hitch)
                return ADHeaderFlow.backInCurve(vehicle, job, hitch)
            end
        end
    end
end

local baseParkWithToolDrop = AutonomousMode.parkWithToolDrop
function AutonomousMode.parkWithToolDrop(vehicle, forcedTool)
    local ok, handled = FarmPilotCall(ADHeaderFlow.onFieldDone, vehicle, forcedTool)
    if not ok then
        log("ERREUR fin de champ : %s", tostring(handled))
    elseif handled then
        return true
    end
    return baseParkWithToolDrop(vehicle, forcedTool)
end
