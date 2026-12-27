-- [morceau] Plan : répartition des bennes entre machines. Suite de AutonomousHarvesterUnloaders.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADHarvesterUnloaders = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousHarvesterUnloaders -- [morceau]
local log, nameOf, vehicles, isGone, isChopper, isTeamHarvester = fpp.log, fpp.nameOf, fpp.vehicles, fpp.isGone, fpp.isChopper, fpp.isTeamHarvester -- [morceau]
local unloadModeOf, updateLate, restartFired = fpp.unloadModeOf, fpp.updateLate, fpp.restartFired -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- La moissonneuse
-- ------------------------------------------------------------------------------------------------------------
-- une autre machine qui récolte encore ce champ
local function otherHarvesterOn(harvester, marker)
    for _, v in pairs(vehicles()) do
        if v ~= harvester and v.ad ~= nil and v.ad.stateModule ~= nil and ADHeaderFlow.isCombine(v)
            and v.ad.stateModule:getFirstMarker() == marker
            and (v.ad.stateModule:isActive() or v.ad.stateModule:getMode() == AutoDrive.MODE_AUTONOMOUS) then
            return v
        end
    end
    return nil
end

-- au travail (Courseplay ou l'ouvrier du jeu ; FarmPilot sur la route ne compte pas)
local function isWorking(harvester)
    if ADHarvestManager ~= nil and ADHarvestManager.isCombineDriverWorking ~= nil and AutoDrive.getIsCPActive ~= nil then
        return ADHarvestManager.isCombineDriverWorking(harvester) == true
    end
    if AutoDrive.getIsCPActive ~= nil and AutoDrive:getIsCPActive(harvester) then
        return true
    end
    return harvester.getIsAIActive ~= nil and harvester:getIsAIActive() == true and not harvester.ad.stateModule:isActive()
end

-- (16/11, champ 52 → 7) « au travail » au nouveau champ seulement quand elle y est : Courseplay relancé sur l'ancien
-- parcours au champ fini ne rappelle plus les bennes. Champ inconnu (pas de numéro pour sa 1re destination) : comme avant
local function isWorkingAtNewField(harvester)
    if not isWorking(harvester) then
        return false
    end
    -- [FP-DEBUT bennes-apres-entree] passes d'entrée pas finies : son équipe n'est pas encore rappelée
    if ADFpHarvestSignals ~= nil and ADFpHarvestSignals.entryPending ~= nil and ADFpHarvestSignals.entryPending(harvester) then
        return false
    end
    -- [FP-FIN bennes-apres-entree]
    if AutonomousMode == nil or AutonomousMode.alreadyInField == nil or ADAutonomousManager == nil
        or ADAutonomousManager.markerFieldNumbers == nil or ADAutonomousManager.fieldAt == nil then
        return true
    end
    local okW, wanted = FarmPilotCall(ADAutonomousManager.markerFieldNumbers, harvester)
    if not okW or wanted == nil then
        return true
    end
    local okIn, inField = FarmPilotCall(AutonomousMode.alreadyInField, harvester)
    if okIn and inField then
        if harvester.ad ~= nil then harvester.ad.fpNotAtNewFieldLogged = nil end
        return true
    end
    if harvester.ad ~= nil and harvester.ad.fpNotAtNewFieldLogged ~= true then
        harvester.ad.fpNotAtNewFieldLogged = true
        log("%s : au travail mais pas encore au nouveau champ, les bennes attendent", nameOf(harvester))
    end
    return false
end

-- relevé régulier : les moissonneuses au travail notent leurs bennes
local function scanTeams()
    if g_time < ADHarvesterUnloaders.nextTeamScan then
        return
    end
    ADHarvesterUnloaders.nextTeamScan = g_time + ADHarvesterUnloaders.TEAM_SCAN_TIME
    for _, v in pairs(vehicles()) do
        if isTeamHarvester(v) and isWorking(v) then
            ADHarvesterUnloaders.rememberTeam(v, v.ad.stateModule:getFirstMarker())
        end
    end
end

-- suivi « pending » : l'ensileuse y met toutes ses bennes ; la moissonneuse seulement celles à l'arrêt et celles qui
-- restent au champ faute de parking (les autres vident puis vont au garage, rappelées avec l'équipe)
local function takesInCrew(harvester, v)
    if isChopper(harvester) then
        return true
    end
    return not (v.ad.stateModule:isActive() and ADHarvesterUnloaders.goesHome(v))
end

-- (départ au champ suivant) les bennes de l'ancien champ sont notées : elles suivront quand elle sera prête ;
-- renvoie leur nombre
function ADHarvesterUnloaders.plan(harvester, oldMarker, newMarker)
    local name = nameOf(harvester)
    local before = ADHarvesterUnloaders.pending[harvester]
    local crew, count = {}, 0
    -- repartie avant d'avoir repris le travail : ses bennes d'avant restent les siennes
    if before ~= nil then
        for v in pairs(before.crew) do
            if not isGone(v) and v.ad.stateModule:getMode() == AutoDrive.MODE_UNLOAD and v.ad.stateModule:getFirstMarker() == before.old
                and takesInCrew(harvester, v) then
                crew[v] = true
                count = count + 1
            end
        end
    end
    local old = (before ~= nil and count > 0) and before.old or oldMarker
    if old == oldMarker then
        local other = otherHarvesterOn(harvester, oldMarker)
        if other ~= nil then
            ADHarvesterUnloaders.pending[harvester] = nil
            log("%s : « %s » encore récolté par « %s », les bennes y restent", name, tostring(oldMarker.name), nameOf(other))
            AutonomousMode.message(harvester, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_unloadersStay", tostring(oldMarker.name))
            return 0
        end
        local home = {}
        for _, v in pairs(vehicles()) do
            local sm = v.ad ~= nil and v.ad.stateModule or nil
            if v ~= harvester and sm ~= nil and not crew[v] and sm:getMode() == AutoDrive.MODE_UNLOAD and sm:getFirstMarker() == oldMarker then
                if takesInCrew(harvester, v) then
                    crew[v] = true
                    count = count + 1
                else
                    home[#home + 1] = v
                end
            end
        end
        if #home > 0 then
            log("%s : champ fini, %d benne(s) de « %s » vident puis rentrent au garage ; son équipe sera rappelée à « %s » quand elle aura repris le travail",
                name, #home, tostring(oldMarker.name), tostring(newMarker.name))
        end
        -- (16/11) les bennes en attente au champ fini ne sont plus vues par ADHarvestManager (sa 1re destination est
        -- déjà le champ suivant) : elles rentrent tout de suite. Celle qui la sert est laissée à ADHarvestManager
        -- (reste de la trémie d'abord, règle 7A+).
        table.sort(home, function(a, b) return nameOf(a) < nameOf(b) end)
        for _, v in ipairs(home) do
            local mode = unloadModeOf(v)
            local served = mode ~= nil and mode.combine == harvester and harvester.ad.combineJobTold ~= nil
            if mode ~= nil and mode.onHarvesterJobDone ~= nil and not v.ad.harvestJobDone and not served then
                log("%s : benne « %s » en attente au champ fini : elle rentre (vider si chargée, puis garage)", name, nameOf(v))
                local ok, err = FarmPilotCall(mode.onHarvesterJobDone, mode, harvester)
                if not ok then
                    log("ERREUR benne renvoyée au garage : %s", tostring(err))
                end
            end
        end
    end
    if count == 0 then
        ADHarvesterUnloaders.pending[harvester] = nil
        return 0
    end
    ADHarvesterUnloaders.pending[harvester] = { old = old, new = newMarker, crew = crew, since = g_time, ready = false, nextTry = 0 }
    log("%s : %d benne(s) de « %s » la suivront à « %s » quand elle aura repris le travail", name, count, tostring(old.name), tostring(newMarker.name))
    AutonomousMode.message(harvester, ADMessagesManager.messageTypes.INFO, 8000, ADMachineTexts.key("AD_autonomous_unloadersWait", harvester), count, tostring(newMarker.name))
    return count
end

-- ------------------------------------------------------------------------------------------------------------
-- La moissonneuse a repris le travail : chaque benne passe au nouveau champ
-- ------------------------------------------------------------------------------------------------------------
-- true = réglé pour cette benne (partie, ou laissée) ; false = occupée, nouvel essai plus tard
local function moveUnloader(harvester, unloader, entry)
    if isGone(unloader) then
        return true
    end
    local sm = unloader.ad.stateModule
    if sm:getMode() ~= AutoDrive.MODE_UNLOAD or sm:getFirstMarker() ~= entry.old then
        return true -- réglée autrement entre-temps
    end
    local name, field = nameOf(unloader), tostring(entry.new.name)
    local mode = unloader.ad.modes ~= nil and unloader.ad.modes[AutoDrive.MODE_UNLOAD] or nil
    if mode == nil or not sm:isActive() then
        sm:setFirstMarker(entry.new.markerIndex)
        log("%s : benne « %s » à l'arrêt, sa 1re destination passe à « %s »", nameOf(harvester), name, field)
        return true
    end
    local state = mode.state
    if state ~= nil and (state == mode.STATE_DRIVE_TO_UNLOAD or state == mode.STATE_EXIT_FIELD or state == mode.STATE_PARK) then
        -- elle finit ce qu'elle fait ; partie vider : elle reviendra au nouveau champ (1re destination)
        sm:setFirstMarker(entry.new.markerIndex)
        if state ~= mode.STATE_PARK then
            unloader.ad.harvestJobDone = nil
        end
        log("%s : benne « %s » %s, puis « %s »", nameOf(harvester), name, state == mode.STATE_PARK and "rentre au parking" or "vide d'abord", field)
        return true
    end
    if state == nil or (state ~= mode.STATE_WAIT_TO_BE_CALLED and state ~= mode.STATE_DRIVE_TO_START) then
        return false -- sous une goulotte, en manœuvre : pas maintenant
    end
    sm:setFirstMarker(entry.new.markerIndex)
    unloader.ad.harvestJobDone = nil
    unloader.ad.taskModule:abortAllTasks()
    if mode.leaveUnloaderQueue ~= nil then
        mode:leaveUnloaderQueue("suit la moissonneuse au champ suivant")
    end
    if ADHarvestManager ~= nil and ADHarvestManager.unregisterAsUnloader ~= nil then
        ADHarvestManager:unregisterAsUnloader(unloader) -- pas d'appel pendant la route
    end
    mode.combine = nil
    mode.followingUnloader = nil
    mode.targetUnloader = nil
    local task = DriveToDestinationTask:new(unloader, entry.new.id)
    if ADDriveGoal ~= nil then
        ADDriveGoal.set(task, "AD_fpGoal_back", entry.new.name)
    end
    mode.state = mode.STATE_DRIVE_TO_START
    mode.activeTask = task
    unloader.ad.taskModule:addTask(task)
    log("%s : benne « %s » part de « %s » vers « %s »", nameOf(harvester), name, tostring(entry.old.name), field)
    return true
end

local function drop(harvester, why)
    local entry = ADHarvesterUnloaders.pending[harvester]
    ADHarvesterUnloaders.pending[harvester] = nil
    if entry ~= nil and why ~= nil then
        log("%s : %s, ses bennes restent à « %s »", isGone(harvester) and "moissonneuse" or nameOf(harvester), why, tostring(entry.old.name))
    end
end

local function updateEntry(harvester, entry)
    if isGone(harvester) then
        drop(harvester, "moissonneuse supprimée")
        return
    end
    local sm = harvester.ad.stateModule
    if sm:getMode() ~= AutoDrive.MODE_AUTONOMOUS or sm:getFirstMarker() ~= entry.new then
        drop(harvester, "son champ a été changé")
        return
    end
    if g_time - entry.since > ADHarvesterUnloaders.FOLLOW_MAX_TIME then
        drop(harvester, string.format("pas repris le travail en %d min", ADHarvesterUnloaders.FOLLOW_MAX_TIME / 60000))
        return
    end
    if not entry.ready then
        -- même attente que ADHarvestManager (depuis sa fin de champ) : les bennes changent de champ dans la même
        -- image que son « nouveau chantier », juste avant, pour qu'aucune ne soit vue réglée sur un autre champ
        local since = harvester.ad.combineJobSince or entry.since
        if g_time - since < ADHarvesterUnloaders.READY_GUARD or not isWorkingAtNewField(harvester) then
            return
        end
        local other = otherHarvesterOn(harvester, entry.old)
        if other ~= nil then
            ADHarvesterUnloaders.pending[harvester] = nil
            restartFired(harvester, entry) -- (16/11) ses bennes arrêtées à son départ reprennent là-bas, pour l'autre machine
            log("%s : « %s » récolté par « %s », les bennes y restent", nameOf(harvester), tostring(entry.old.name), nameOf(other))
            AutonomousMode.message(harvester, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_unloadersStay", tostring(entry.old.name))
            ADHarvesterUnloaders.recallTeam(harvester, entry.new, nil, entry.crew) -- (15/11) son équipe à l'arrêt, sans ces bennes-là
            return
        end
        entry.ready = true
        entry.nextTry = 0
        restartFired(harvester, entry) -- (16/11) d'abord ses bennes arrêtées à son départ : elles la suivent, l'équipe n'est pas rappelée
        local count = 0
        for _ in pairs(entry.crew) do
            count = count + 1
        end
        -- (15/11) aucune benne pour le nouveau champ : son équipe et ses bennes à l'arrêt repartent (les bennes reprises
        -- ont alors le nouveau champ en 1re destination, moveUnloader les laisse)
        -- (16/11) moissonneuse : ses bennes restées au champ suivent, son équipe rentrée au garage est rappelée aussi
        local recalled = ADHarvesterUnloaders.recallTeam(harvester, entry.new, entry, (not isChopper(harvester)) and entry.crew or nil)
        if recalled == 0 then
            log("%s : au travail à « %s », ses %d benne(s) la rejoignent", nameOf(harvester), tostring(entry.new.name), count)
            AutonomousMode.message(harvester, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_unloadersFollow", count, tostring(entry.new.name))
        end
    end
    if g_time < entry.nextTry then
        return
    end
    entry.nextTry = g_time + ADHarvesterUnloaders.RETRY_TIME
    local crew = {}
    for unloader in pairs(entry.crew) do
        crew[#crew + 1] = unloader
    end
    for _, unloader in ipairs(crew) do
        local ok, done = FarmPilotCall(moveUnloader, harvester, unloader, entry)
        if not ok then
            log("ERREUR benne au champ suivant : %s", tostring(done))
            done = true
        end
        if done then
            entry.crew[unloader] = nil
        end
    end
    if next(entry.crew) == nil then
        ADHarvesterUnloaders.pending[harvester] = nil
    end
end

-- (15/11) partie sans benne qui la suit : quand elle a repris le travail, son équipe est rappelée
local function updateWatch(harvester, watch)
    ADHarvesterUnloaders.recallWatch[harvester] = nil
    if isGone(harvester) or ADHarvesterUnloaders.pending[harvester] ~= nil then
        return
    end
    local sm = harvester.ad.stateModule
    if sm:getMode() ~= AutoDrive.MODE_AUTONOMOUS or sm:getFirstMarker() ~= watch.new then
        return -- son champ a été changé
    end
    if g_time - watch.since > ADHarvesterUnloaders.FOLLOW_MAX_TIME then
        log("%s : pas repris le travail en %d min, son équipe n'est pas rappelée", nameOf(harvester), ADHarvesterUnloaders.FOLLOW_MAX_TIME / 60000)
        return
    end
    local since = harvester.ad.combineJobSince or watch.since
    if g_time - since < ADHarvesterUnloaders.READY_GUARD or not isWorkingAtNewField(harvester) then
        ADHarvesterUnloaders.recallWatch[harvester] = watch -- pas encore au travail : on attend
        return
    end
    ADHarvesterUnloaders.recallTeam(harvester, watch.new, nil, nil)
end

-- (à chaque image, avant ADHarvestManager:update) suivi des moissonneuses parties au champ suivant
function ADHarvesterUnloaders.update(dt)
    scanTeams() -- (15/11) équipe de chaque moissonneuse au travail
    if next(ADHarvesterUnloaders.recallWatch) ~= nil then
        local watched = {}
        for harvester, watch in pairs(ADHarvesterUnloaders.recallWatch) do
            watched[#watched + 1] = { harvester = harvester, watch = watch }
        end
        for _, w in ipairs(watched) do
            updateWatch(w.harvester, w.watch)
        end
    end
    if next(ADHarvesterUnloaders.lateHome) ~= nil then
        local lates = {}
        for harvester, watch in pairs(ADHarvesterUnloaders.lateHome) do
            lates[#lates + 1] = { harvester = harvester, watch = watch }
        end
        for _, l in ipairs(lates) do
            updateLate(l.harvester, l.watch)
        end
    end
    if next(ADHarvesterUnloaders.pending) == nil then
        return
    end
    local list = {}
    for harvester in pairs(ADHarvesterUnloaders.pending) do
        list[#list + 1] = harvester
    end
    for _, harvester in ipairs(list) do
        local entry = ADHarvesterUnloaders.pending[harvester]
        if entry ~= nil then
            updateEntry(harvester, entry)
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
-- départ au champ suivant
local baseGoToNextField = AutonomousMode.goToNextField
function AutonomousMode.goToNextField(vehicle)
    local harvester = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil and ADHeaderFlow.isCombine(vehicle)
    local sm = harvester and vehicle.ad.stateModule or nil
    local oldMarker = sm ~= nil and sm:getFirstMarker() or nil
    -- (28/11, Lexion champ 77 : 2568 l dans la trémie, benne renvoyée au garage, partie pleine vers le champ 7)
    -- champ suivant avec du grain : d'abord vidée sur place (même attente qu'en fin de champ), le départ ensuite
    if harvester and ADHeaderFlow.startTankWait ~= nil and sm:getMode() == AutoDrive.MODE_AUTONOMOUS and not sm:isActive()
        and sm.getFpNextField ~= nil and sm:getFpNextField() ~= nil and ADHeaderFlow.tankLevel(vehicle) >= ADHeaderFlow.tankEmptyMin() then
        local header = ADHeaderFlow.attachedHeader(vehicle)
        if header ~= nil and ADHeaderFlow.startTankWait(vehicle, header) then
            vehicle.ad.fpHeaderTankWait.nextField = true
            log("%s : champ suivant « %s » après la vidange de la trémie", nameOf(vehicle), tostring(sm:getFpNextField().name))
            return true
        end
    end
    if harvester then
        vehicle.ad.fpHeaderPrevField = sm:getFirstMarkerId()
        FarmPilotCall(ADHarvesterUnloaders.rememberTeam, vehicle, oldMarker) -- (15/11) ses bennes encore là sont notées
    end
    local result = baseGoToNextField(vehicle)
    if harvester then
        vehicle.ad.fpHeaderPrevField = nil
        local newMarker = sm:getFirstMarker()
        if oldMarker ~= nil and newMarker ~= nil and newMarker ~= oldMarker then
            local ok, err = FarmPilotCall(ADHarvesterUnloaders.plan, vehicle, oldMarker, newMarker)
            if not ok then
                log("ERREUR bennes au champ suivant : %s", tostring(err))
            end
            -- (15/11) aucune benne ne la suit et elle a une équipe : rappelée quand elle aura repris le travail
            ADHarvesterUnloaders.recallWatch[vehicle] = nil
            local team = ADHarvesterUnloaders.getTeam(vehicle)
            if ADHarvesterUnloaders.pending[vehicle] == nil and team ~= nil and next(team) ~= nil and isTeamHarvester(vehicle) then
                ADHarvesterUnloaders.recallWatch[vehicle] = { new = newMarker, since = g_time }
                log("%s : aucune benne ne la suit, son équipe sera rappelée à « %s » quand elle aura repris le travail", nameOf(vehicle), tostring(newMarker.name))
            end
        end
    end
    return result
end

-- fin de chantier d'une benne qui suivra sa machine (ensileuse ; moissonneuse : seulement celle qui reste au champ
-- faute de parking) : pas de parking (vide elle attend au champ, chargée elle vide puis revient), voir
-- CombineUnloaderModeJobDone.lua.
-- (16/11) benne de moissonneuse sans parking : elle retourne là où elle a été prise (ADHarvesterUnloaders.returnPoint).
-- Le code est commun avec l'ensileuse : limité à la moissonneuse (machine du chantier, ou celle du choix automatique).
local function jobIsCombine(mode)
    local v = mode.vehicle
    local harvester = mode.fpJobHarvester or (v.ad.fpJobDone ~= nil and v.ad.fpJobDone.harvester or nil) or mode.combine
    if harvester ~= nil then
        return not isChopper(harvester)
    end
    -- (16/11) machine inconnue (partie rechargée) : seulement si le choix a noté une moissonneuse ; pas noté = rien
    return v.ad.fpPickedFrom ~= nil and v.ad.fpPickedFrom.chopper == false
end

-- son point de départ, comme un marqueur (id = point du réseau, nom affiché)
local function returnMarkerOf(mode)
    local wp = ADHarvesterUnloaders.returnPoint(mode.vehicle)
    if wp == nil or not jobIsCombine(mode) then
        return nil
    end
    local name = "point de départ"
    if g_i18n ~= nil and g_i18n.hasText ~= nil and g_i18n:hasText("AD_fpReturnPoint") then
        name = g_i18n:getText("AD_fpReturnPoint")
    end
    return { id = wp, name = name, fpReturn = true }
end
ADHarvesterUnloaders.returnMarkerOf = returnMarkerOf

if CombineUnloaderMode ~= nil and CombineUnloaderMode.getParkAfterJobMarker ~= nil then
    local baseParkMarker = CombineUnloaderMode.getParkAfterJobMarker
    function CombineUnloaderMode:getParkAfterJobMarker()
        local ok, stays = FarmPilotCall(ADHarvesterUnloaders.staysWithHarvester, self.vehicle)
        if ok and stays then
            return nil
        end
        local marker = baseParkMarker(self)
        if marker == nil then
            local okR, back = FarmPilotCall(returnMarkerOf, self)
            if okR and back ~= nil then
                return back
            end
        end
        return marker
    end

    -- (16/11) retour au point de départ : pas de dépose de la remorque à sa place (il faudrait une place au tracteur),
    -- le tracteur y rentre avec elle
    local baseParkTask = CombineUnloaderMode.getParkAfterJobTask
    if baseParkTask ~= nil then function CombineUnloaderMode:getParkAfterJobTask(reason)
        local marker = self:getParkAfterJobMarker()
        if marker == nil or not marker.fpReturn then
            return baseParkTask(self, reason)
        end
        print(string.format("[AD-Chantier] %s: %s, pas de parking attribue : je retourne la ou j'ai ete prise (point %d du reseau)",
            tostring(self.vehicle:getName()), tostring(reason), marker.id))
        self.state = self.STATE_PARK
        self.vehicle.ad.onRouteToPark = true
        self.parkAfterJobName = marker.name
        local task = DriveToDestinationTask:new(self.vehicle, marker.id)
        if ADDriveGoal ~= nil then ADDriveGoal.set(task, "AD_fpGoal_park", marker.name) end
        return task
    end end

    local baseJobDone = CombineUnloaderMode.onHarvesterJobDone
    function CombineUnloaderMode:onHarvesterJobDone(harvester)
        if harvester ~= nil then
            self.fpJobHarvester = harvester -- (16/11) moissonneuse ou ensileuse : voir jobIsCombine
        end
        local v = self.vehicle
        local first = not v.ad.harvestJobDone
        if first then
            local ok, stays, leader = FarmPilotCall(ADHarvesterUnloaders.staysWithHarvester, v)
            if ok and stays and leader ~= nil and isChopper(leader) then -- (16/11) moissonneuse : message plus bas
                log("%s : champ fini, la benne « %s » ne rentre pas, elle la suivra au champ suivant", nameOf(leader), nameOf(v))
            end
        end
        local r = baseJobDone(self, harvester)
        -- (16/11) benne de moissonneuse sans parking ni point de départ connu : elle reste au champ, le joueur est prévenu
        if first and harvester ~= nil and not isChopper(harvester) and not ADHarvesterUnloaders.goesHome(v) then
            local told = v.ad.fpNoParkTold
            local field = v.ad.stateModule:getFirstMarker()
            if told == nil or told.harvester ~= harvester or told.field ~= field then
                v.ad.fpNoParkTold = { harvester = harvester, field = field }
                log("%s : champ fini, la benne « %s » n'a pas de place de parking (ni de point de départ connu) : %s", nameOf(harvester), nameOf(v),
                    v.ad.harvestJobDone and "elle vide puis revient au champ" or "elle reste au champ")
                AutonomousMode.message(v, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_unloaderNoPark")
            end
        end
        return r
    end
end

-- (16/11) benne arrêtée sur place par ADHarvestManager (ensileuse partie au champ suivant) : notée
if ADHarvestManager ~= nil and ADHarvestManager.fireUnloader ~= nil then
    local baseFire = ADHarvestManager.fireUnloader
    function ADHarvestManager:fireUnloader(unloader, harvester)
        local ok, err = FarmPilotCall(ADHarvesterUnloaders.noteFired, unloader, harvester)
        if not ok then
            log("ERREUR benne arrêtée au départ : %s", tostring(err))
        end
        return baseFire(self, unloader, harvester)
    end
end

-- suivi à chaque image, avant le choix des bennes par ADHarvestManager
if ADHarvestManager ~= nil and ADHarvestManager.update ~= nil then
    local baseUpdate = ADHarvestManager.update
    function ADHarvestManager:update(dt)
        local ok, err = FarmPilotCall(ADHarvesterUnloaders.update, dt)
        if not ok then
            ADHarvesterUnloaders.pending = {}
            ADHarvesterUnloaders.recallWatch = {}
            ADHarvesterUnloaders.lateHome = {}
            log("ERREUR suivi des bennes au champ suivant : %s", tostring(err))
        end
        return baseUpdate(self, dt)
    end
end

-- (15/11) son équipe dans la sauvegarde de la moissonneuse (#fpUnloaderTeam)
if ADSavegameResume ~= nil then
    local baseSave = ADSavegameResume.save
    function ADSavegameResume.save(stateModule, xmlFile, key, ...)
        if baseSave ~= nil then
            baseSave(stateModule, xmlFile, key, ...)
        end
        local ok, err = FarmPilotCall(function()
            local vehicle = stateModule.vehicle
            local text = vehicle ~= nil and ADHarvesterUnloaders.teamToString(ADHarvesterUnloaders.getTeam(vehicle)) or nil
            if text ~= nil then
                xmlFile:setValue(key .. "#fpUnloaderTeam", text)
            end
            -- (16/11) point du réseau où la benne a été prise (choix automatique)
            local wp = vehicle ~= nil and ADHarvesterUnloaders.returnPoint(vehicle) or nil
            if wp ~= nil then
                xmlFile:setValue(key .. "#fpPickedFrom", wp)
                -- (16/11) ensileuse ou moissonneuse, pour garder les deux séparées après rechargement
                local memo = vehicle.ad ~= nil and vehicle.ad.fpPickedFrom or nil
                if memo ~= nil and memo.chopper ~= nil then
                    xmlFile:setValue(key .. "#fpPickedFromChopper", memo.chopper == true)
                end
            end
        end)
        if not ok then
            log("ERREUR sauvegarde de l'équipe de bennes : %s", tostring(err))
        end
    end

    local baseLoad = ADSavegameResume.load
    function ADSavegameResume.load(stateModule, xmlFile, key, ...)
        if baseLoad ~= nil then
            baseLoad(stateModule, xmlFile, key, ...)
        end
        local vehicle = stateModule.vehicle
        if vehicle ~= nil and vehicle.ad ~= nil then
            local ok, text = FarmPilotCall(xmlFile.getValue, xmlFile, key .. "#fpUnloaderTeam")
            vehicle.ad.fpUnloaderTeam = ok and ADHarvesterUnloaders.teamFromString(text) or nil
            local okP, wp = FarmPilotCall(xmlFile.getValue, xmlFile, key .. "#fpPickedFrom")
            vehicle.ad.fpPickedFrom = (okP and type(wp) == "number" and wp >= 1) and { wp = wp } or nil
            if vehicle.ad.fpPickedFrom ~= nil then
                local okC, chopper = FarmPilotCall(xmlFile.getValue, xmlFile, key .. "#fpPickedFromChopper")
                if okC and type(chopper) == "boolean" then
                    vehicle.ad.fpPickedFrom.chopper = chopper
                end
            end
        end
    end
end
