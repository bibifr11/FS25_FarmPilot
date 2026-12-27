-- [morceau] Fetch : aller chercher la coupe. Suite de AutonomousHeader.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADHeaderFlow = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousHeader -- [morceau]
local nameOf, label, log, attacherOf, stopHere, noteChosen = fpp.nameOf, fpp.label, fpp.log, fpp.attacherOf, fpp.stopHere, fpp.noteChosen -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Départ (enveloppe de AutonomousMode:start) : true = départ pris en charge ici
-- ------------------------------------------------------------------------------------------------------------
function ADHeaderFlow.onStart(mode)
    local v = mode.vehicle
    local job = v.ad.fpHeaderJob
    if job ~= nil and job.tractor == v then
        return ADHeaderFlow.tractorStart(mode, job)
    end
    if not ADHeaderFlow.isCombine(v) then
        return false
    end
    local header = ADHeaderFlow.attachedHeader(v)
    if header ~= nil then
        -- (16/11) travail de la barre resté d'avant (amenée annulée, tracteur garé au bouton parking, champ fini
        -- depuis) : la barre attelée compte comme prise sur sa remorque, le tracteur est libéré
        -- (AutonomousHeaderNextField.lua : settleJob). Avant, au champ suivant, elle attendait que le tracteur garé
        -- « ait dégagé » et ne partait jamais.
        if job ~= nil and job.combine == v and ADHeaderFlow.settleJob ~= nil then
            local okS, settled = FarmPilotCall(ADHeaderFlow.settleJob, mode, job, header)
            if not okS then
                log("ERREUR travail de la barre resté d'avant : %s", tostring(settled))
            else
                job = settled
            end
        end
        if job ~= nil and job.phase == "deliver" and job.header == header and not job.headerTaken then
            -- barre prise : le tracteur rentre (étape « wait » du tracteur), départ normal au champ
            job.headerTaken = true
            -- (12/11) le tracteur dégage d'abord avec la remorque vide, elle repart ensuite (AutonomousHeaderClear.lua)
            if ADHeaderFlow.startClearWait ~= nil and ADHeaderFlow.startClearWait(mode, job) then
                return true
            end
            log("%s : barre « %s » prise, départ normal au champ", nameOf(v), label(header))
            return false
        end
        -- barre attelée qui ne va pas (autre barre choisie, ne coupe pas la culture) : reposée, puis la bonne
        -- (AutonomousHeaderChoice.lua)
        -- (15/11) la moissonneuse garde son travail « harvest » (barre prise, récolte) jusqu'à la fin du champ : au
        -- champ suivant, la « Barre suivante » est prise quand même ; cet ancien travail est terminé par la pose
        -- (startCollect ou AutonomousHeaderGround.lua : startSwap), sa remorque reste la préférée
        local changeable = job == nil or (job.phase == "harvest" and job.combine == v)
        if changeable and ADHeaderFlow.swapFor ~= nil then
            local other = ADHeaderFlow.swapFor(v, header)
            if other ~= nil then
                log("%s : barre « %s » à changer pour « %s »", nameOf(v), label(header), label(other))
                AutonomousMode.message(v, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerSwap", label(other))
                -- barre sans remorque (coupe à maïs...) : posée par la moissonneuse (AutonomousHeaderGround.lua)
                if ADHeaderGround ~= nil and ADHeaderGround.startSwap(mode, v, header, other) then
                    return true
                end
                if ADHeaderFlow.startCollect(v, header, true) then
                    return true
                end
            end
        end
        -- (16/11) départ au champ suivant : la remorque porte-barre change de champ avec la moissonneuse (barre
        -- reposée dessus au champ fini, tracteur rappelé du garage s'il le faut, puis amenée au champ suivant) ;
        -- personne de libre : elle attend sur place avec un message (AutonomousHeaderNextField.lua : nextFieldCarry)
        if changeable and v.ad.fpHeaderPrevField ~= nil and ADHeaderFlow.nextFieldCarry ~= nil then
            local okC, handled = FarmPilotCall(ADHeaderFlow.nextFieldCarry, mode, header)
            if not okC then
                log("ERREUR remorque porte-barre au champ suivant : %s", tostring(handled))
                handled = nil
            end
            if handled ~= nil then
                return handled
            end
        end
        -- (17/11) une moissonneuse ne quitte jamais un champ avec la coupe montée : départ d'un champ qui n'est pas sa
        -- destination = barre reposée sur sa remorque ici, remorque amenée ensuite ; personne de libre = elle reste
        -- (AutonomousHeaderLeave.lua : departCarry)
        if changeable and v.ad.fpHeaderPrevField == nil and ADHeaderFlow.departCarry ~= nil then
            local okD, handled = FarmPilotCall(ADHeaderFlow.departCarry, mode, header)
            if not okD then
                log("ERREUR départ du champ avec la coupe : %s", tostring(handled))
                handled = nil
            end
            if handled ~= nil then
                return handled
            end
        end
        -- (15/11) départ au champ suivant (fpHeaderPrevField : AutonomousHarvesterUnloaders.lua) avec une barre prise
        -- sur une remorque : elle ne passe pas sur la route (ni entrée directe, ni route assez large,
        -- AutonomousHeaderEntry.lua : headerTravelOk) : reposée sur sa remorque, le tracteur la ré-amène au champ
        -- suivant (même flux que le changement de barre). Jamais de départ par le réseau sans ce contrôle.
        if changeable and v.ad.fpHeaderPrevField ~= nil and ADHeaderFlow.headerTravelOk ~= nil
            and ADHeaderGround ~= nil and ADHeaderGround.cameFromTrailer(v, header) then
            local okT, fits, why = FarmPilotCall(ADHeaderFlow.headerTravelOk, v, header)
            if not okT then
                log("ERREUR contrôle de la route vers le champ suivant : %s", tostring(fits))
                fits, why = false, "erreur"
            end
            if fits then
                log("%s : champ suivant, la barre « %s » peut y aller (%s)", nameOf(v), label(header), tostring(why))
            else
                print(string.format("[AD-Coupe] %s: champ suivant, la barre %s ne passe pas (%s) : reposee sur sa remorque, le tracteur la ramene",
                    nameOf(v), label(header), tostring(why)))
                log("%s : champ suivant, « %s » ne passe pas (%s) : reposée sur sa remorque puis ré-amenée", nameOf(v), label(header), tostring(why))
                AutonomousMode.message(v, ADMessagesManager.messageTypes.INFO, 10000, "AD_autonomous_headerCarry", label(header))
                if ADHeaderFlow.startCollect(v, header, true) then
                    return true
                end
                -- pas de remorque vide ou pas de tracteur : elle ne part pas avec la barre
                print(string.format("[AD-Coupe] %s: champ suivant, barre %s pas reposee (pas de remorque vide ou de tracteur) : reste sur place", nameOf(v), label(header)))
                AutonomousMode.message(v, ADMessagesManager.messageTypes.ERROR, 15000, "AD_autonomous_headerCarryStay", label(header))
                if v.ad.stateModule:isActive() then
                    v:stopAutoDrive()
                end
                return true
            end
        end
        return false
    end
    -- (15/11) relancée à la main pendant l'amenée : son tracteur roule encore pour ce travail, elle le reprend
    -- (AutonomousHeaderFollow.lua : rejoin)
    if job ~= nil and job.combine == v and job.phase == "deliver" and not job.cancelled and not job.headerTaken
        and ADHeaderFlow.rejoin ~= nil and ADHeaderFlow.rejoin(mode, job) then
        return true
    end
    local found, why = ADHeaderFlow.findHeader(v)
    if found == nil then
        if why ~= nil then
            local key = why == "chosenBusy" and "AD_autonomous_headerChosenGone" or "AD_autonomous_headerNoCrop"
            local crop = ADHeaderFlow.cropName ~= nil and ADHeaderFlow.cropName(v) or "?"
            AutonomousMode.message(v, ADMessagesManager.messageTypes.ERROR, 12000, key, crop)
            log("%s : départ refusé, aucune barre (%s, culture %s)", nameOf(v), why, crop)
            if v.ad.stateModule:isActive() then
                v:stopAutoDrive()
            end
            return true
        end
        return false -- pas de barre : refus habituel (aucun outil de travail)
    end
    local sm = v.ad.stateModule
    if sm:getFirstMarker() == nil then
        return false
    end
    local tractor, why, chosenBusy = nil, nil, nil
    if found.trailer ~= nil then
        tractor, why, chosenBusy = ADHeaderFlow.tractorFor(found.trailer, v)
        -- (16/11) changement de champ : le tracteur attend encore à côté ou part ranger la remorque où la barre vient
        -- d'être posée ; il est arrêté et l'amène directement au champ suivant (comme startCollect pour la remorque
        -- vide). Un tracteur qui amène cette remorque à une autre moissonneuse n'est pas touché.
        local tJob = tractor ~= nil and tractor.ad.fpHeaderJob or nil
        if tractor ~= nil and tractor.ad.stateModule:isActive() and attacherOf(found.trailer) ~= nil
            and ((tJob ~= nil and (tJob.headerDropped or tJob.cancelled))
                or (tJob == nil and ADHeaderFlow.isParkingTrailer ~= nil and ADHeaderFlow.isParkingTrailer(tractor, found.trailer))) then
            log("%s : « %s » range encore « %s », il l'amène directement à « %s »", nameOf(v), nameOf(tractor), label(found.trailer),
                tostring(sm:getFirstMarker().name))
            tractor:stopAutoDrive()
        end
        if tractor == nil then
            local key = why == "busy" and "AD_autonomous_headerBusy" or "AD_autonomous_headerNoTractor"
            AutonomousMode.message(v, ADMessagesManager.messageTypes.ERROR, 12000, key, label(found.trailer))
            log("%s : départ refusé, remorque « %s » : %s", nameOf(v), label(found.trailer), tostring(why))
            if sm:isActive() then
                v:stopAutoDrive()
            end
            return true
        end
    end
    if not sm:isActive() then
        v:startAutoDrive()
        if not sm:isActive() then
            return true
        end
    end
    mode:reset()
    v.ad.fpAutonomousCourse = nil
    v.ad.fpAutonomousAI = nil
    if found.trailer == nil then
        log("%s : barre « %s » posée par terre, va l'atteler", nameOf(v), label(found.header))
        ADHeaderFlow.goToHeader(mode, found.header)
        return true
    end
    noteChosen(v, chosenBusy, tractor)
    local job = ADHeaderFlow.newJob(v, tractor, found.trailer, found.header, sm:getFirstMarkerId(), "deliver")
    log("%s : barre « %s » sur « %s », « %s » l'amène à « %s »", nameOf(v), label(found.header), label(found.trailer),
        nameOf(tractor), tostring(sm:getFirstMarker().name))
    if not ADHeaderFlow.callTractor(job) then
        ADHeaderFlow.endJob(job)
        log("%s : « %s » ne part pas", nameOf(v), nameOf(tractor))
        stopHere(mode, "AD_autonomous_headerNoTractor", label(found.trailer))
        return true
    end
    AutonomousMode.message(v, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerWaitTrailer", nameOf(tractor))
    ADHeaderFlow.startWaitLeave(mode, job) -- elle part derrière la remorque (AutonomousHeaderFollow.lua)
    return true
end

function ADHeaderFlow.startWait(mode, stage, isDone)
    mode.headerStage = stage
    mode.headerTask = ADHeaderWaitTask:new(mode.vehicle, isDone, ADHeaderFlow.WAIT_TIMEOUT)
    mode.vehicle.ad.taskModule:addTask(mode.headerTask)
end

-- point du réseau le plus proche de (x, z), et sa distance
local function nearestWayPoint(x, z)
    local best, bestD = nil, math.huge
    local all = ADGraphManager.getWayPoints ~= nil and ADGraphManager:getWayPoints() or nil
    for _, wp in pairs(all or {}) do
        if wp.x ~= nil and wp.id ~= nil then
            local d = MathUtil.vector2Length(wp.x - x, wp.z - z)
            if d < bestD then
                best, bestD = wp, d
            end
        end
    end
    return best, bestD
end

-- la moissonneuse rejoint la barre (sur sa remorque ou par terre) : tout près, ou quand l'attelage avant a sa propre
-- route jusqu'à elle, l'attelage habituel tout de suite ; sinon d'abord par le réseau jusqu'au point le plus proche
-- de la barre (étape « toHeader », route lâchée près d'elle : monitor)
function ADHeaderFlow.goToHeader(mode, header)
    local v = mode.vehicle
    -- (13/11) route vers le champ lâchée en chemin : celle-ci repart du point qu'elle suivait (AutonomousHeaderFollow.lua)
    if ADHeaderFlow.resumeStart ~= nil then ADHeaderFlow.resumeStart(mode) end
    local hitch = ADAutonomousManager.frontHitch(v, header, true)
    if hitch ~= nil then
        local x, _, z = getWorldTranslation(v.components[1].node)
        local d = MathUtil.vector2Length(hitch.x - x, hitch.z - z)
        local own = false
        if ADFrontFlow ~= nil and ADFrontFlow.fetchRoutePoint ~= nil then
            local ok, wp, _, _, nosePlace = FarmPilotCall(ADFrontFlow.fetchRoutePoint, v, header)
            own = ok and (wp ~= nil or nosePlace ~= nil)
        end
        local target = nil
        if d > ADHeaderFlow.FETCH_DIRECT and not own then
            target = nearestWayPoint(hitch.x, hitch.z)
        end
        -- (12/11) remorque reculée dans l'entrée du champ : par le réseau jusqu'au chemin, même de près ; la route
        -- est lâchée avant le virage vers le cadre (monitor, AutonomousHeaderBackIn.lua)
        local lanePoint = ADHeaderFlow.backInBefore ~= nil and ADHeaderFlow.backInBefore(v, v.ad.fpHeaderJob) or nil
        if lanePoint ~= nil then
            target = lanePoint
        end
        if target ~= nil and MathUtil.vector2Length(target.x - x, target.z - z) > (AutonomousMode.FETCH_NEAR_START or 3) then
            log("%s : barre « %s » à %.0f m, y va par le réseau (point %s)", nameOf(v), label(header), d, tostring(target.id))
            mode.headerStage = "toHeader"
            mode.headerGoal = header
            mode.dropStuck = 0
            mode.driveToDestinationTask = DriveToDestinationTask:new(v, target.id)
            if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_fetch", label(header)) end
            v.ad.taskModule:addTask(mode.driveToDestinationTask)
            return
        end
    end
    ADHeaderFlow.startHeaderFetch(mode, header)
end

-- la moissonneuse va atteler la barre : par le réseau, puis en face, marche avant (AutonomousMode:startFetch,
-- côté « front ») ; ensuite recul et départ normal (ADFrontFlow.afterFetch, puis AutonomousMode:start)
function ADHeaderFlow.startHeaderFetch(mode, header)
    mode.headerStage = nil
    mode.routeAhead = nil
    mode.headerFetch = header
    mode.fetchSide = "front"
    if ADHeaderGround ~= nil then ADHeaderGround.remember(mode.vehicle, header) end -- par terre : reposée là, voir AutonomousHeaderGround.lua
    local trailer = ADHeaderFlow.trailerOf(header)
    if trailer ~= nil then
        ADHeaderFlow.rememberMount(trailer, header) -- sur une remorque : reposée au même endroit (lockPose)
    end
    mode:startFetch(header)
end
