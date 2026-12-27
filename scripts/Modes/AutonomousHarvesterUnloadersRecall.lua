-- [morceau] Recall : rappel et retour des bennes. Suite de AutonomousHarvesterUnloaders.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADHarvesterUnloaders = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousHarvesterUnloaders -- [morceau]
local log, nameOf, vehicles, isGone, isChopper, isTeamHarvester = fpp.log, fpp.nameOf, fpp.vehicles, fpp.isGone, fpp.isChopper, fpp.isTeamHarvester -- [morceau]
local uidOf, unloadModeOf, settingsOf = fpp.uidOf, fpp.unloadModeOf, fpp.settingsOf -- [morceau]

-- le champ suivant prévu (marqueur), ou nil
local function nextFieldOf(harvester)
    local sm = harvester.ad.stateModule
    if sm.getFpNextField == nil or sm:getMode() ~= AutoDrive.MODE_AUTONOMOUS then
        return nil
    end
    local nextField = sm:getFpNextField()
    if nextField == nil or nextField.markerIndex == nil or ADGraphManager:getMapMarkerById(nextField.markerIndex) == nil then
        return nil
    end
    return nextField
end

local function kindOf(harvester)
    return isChopper(harvester) and "ensileuse" or "moissonneuse"
end

local function byUid(uid)
    if uid == nil or uid == "" then
        return nil
    end
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    if system ~= nil and system.getVehicleByUniqueId ~= nil then
        local ok, v = FarmPilotCall(system.getVehicleByUniqueId, system, uid)
        if ok and v ~= nil then
            return v
        end
    end
    for _, v in pairs(vehicles()) do
        if uidOf(v) == uid then
            return v
        end
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- (15/11) Rappel de l'équipe quand elle a repris le travail sans benne
-- ------------------------------------------------------------------------------------------------------------
-- une benne est déjà pour ce champ : tracteur actif en « Décharger moissonneuse » vers ce champ ou vers elle, ou une
-- de ses bennes notées encore en route
local function hasUnloaderFor(harvester, marker, entry)
    -- (16/11) moissonneuse : ses bennes restées au champ faute de parking n'empêchent pas le rappel de l'équipe
    local crewCounts = entry ~= nil and isChopper(harvester)
    for _, v in pairs(vehicles()) do
        local sm = v.ad ~= nil and v.ad.stateModule or nil
        if v ~= harvester and sm ~= nil and sm:getMode() == AutoDrive.MODE_UNLOAD and sm:isActive() then
            local mode = unloadModeOf(v)
            if sm:getFirstMarker() == marker or (mode ~= nil and mode.combine == harvester)
                or (crewCounts and entry.crew[v] and sm:getFirstMarker() == entry.old) then
                return true
            end
        end
    end
    return false
end

-- un outil attelé qui n'est ni sa benne ni une masse ; sinon false et la benne attelée
local function otherToolOf(tractor, wanted)
    local list = ADTrailerHitch ~= nil and ADTrailerHitch.attachedTrailers(tractor) or {}
    local own = nil
    for _, o in ipairs(list) do
        if own == nil and ADTrailerHitch.isTrailerObject(o) and (wanted == nil or o == wanted) then
            own = o
        else
            return true
        end
    end
    return false, own
end

-- (16/11) benne encore en fin de chantier : elle vide, ou roule vers le garage (ou dépose sa remorque à sa place)
local function goingHome(v)
    local sm = v.ad.stateModule
    if not sm:isActive() then
        return false
    end
    if v.ad.harvestJobDone or v.ad.fpJobDone ~= nil or v.ad.onRouteToPark or v.ad.fpTrailerDrop ~= nil then
        return true
    end
    local auto = AutoDrive.MODE_AUTONOMOUS ~= nil and v.ad.modes ~= nil and v.ad.modes[AutoDrive.MODE_AUTONOMOUS] or nil
    return sm:getMode() == AutoDrive.MODE_AUTONOMOUS and auto ~= nil and auto.parkStage ~= nil
end

-- nil = repris ; sinon la raison
local function recallOne(harvester, tractor, memo, marker)
    local sm = tractor.ad.stateModule
    local mode = unloadModeOf(tractor)
    if mode == nil then
        return "pas de mode « Décharger moissonneuse »"
    end
    if AutoDrive.getIsEntered ~= nil and AutoDrive:getIsEntered(tractor:getRootVehicle()) then
        return "conduit par le joueur"
    end
    if sm:isActive() or (AutoDrive.getIsCPActive ~= nil and AutoDrive:getIsCPActive(tractor))
        or (tractor.getIsAIActive ~= nil and tractor:getIsAIActive()) then
        return "au travail ailleurs"
    end
    local wanted = memo.trailer ~= nil and byUid(memo.trailer) or nil
    local other, own = otherToolOf(tractor, wanted)
    if other then
        return "un autre outil est attelé"
    end
    if wanted ~= nil and own == nil then
        local attacher = wanted.getAttacherVehicle ~= nil and wanted:getAttacherVehicle() or nil
        if attacher ~= nil then
            return "sa remorque est attelée à un autre véhicule"
        end
    end
    if wanted == nil and own == nil then
        return "pas de benne à atteler"
    end
    if sm:getSecondMarker() == nil then
        return "pas de destination de déchargement"
    end
    tractor.ad.fpModeBeforePark = nil -- (15/11) le mode d'avant une dépose ne revient plus à l'arrêt
    sm:setMode(AutoDrive.MODE_UNLOAD)
    if sm:getMode() ~= AutoDrive.MODE_UNLOAD then
        return "mode refusé"
    end
    sm:setFirstMarker(marker.markerIndex)
    if sm.setFpTrailer ~= nil and sm:getFpTrailer() ~= wanted then
        sm:setFpTrailer(wanted) -- même remorque qu'avant (nil = celle attelée)
    end
    if memo.park ~= nil and sm.setParkDestinationAtJobFinished ~= nil and ADGraphManager:getMapMarkerById(memo.park) ~= nil then
        sm:setParkDestinationAtJobFinished(memo.park)
    end
    tractor.ad.harvestJobDone = nil
    tractor.ad.workingForChopper = nil -- (16/11) ensileuse ou moissonneuse : revu d'après la machine du nouveau champ
    mode:start(AutoDrive.USER_PLAYER)
    if not sm:isActive() then
        return "départ refusé"
    end
    print(string.format("[AD-Chantier] %s: equipe de %s (%s), rappele vers %s (remorque %s)", tostring(tractor:getName()), tostring(harvester:getName()),
        kindOf(harvester), tostring(marker.name), ((wanted or own) ~= nil and ADTrailerHitch ~= nil) and ADTrailerHitch.label(wanted or own) or "?"))
    return nil
end

-- elle a repris le travail à marker sans benne : son équipe à l'arrêt (et ses bennes notées à l'arrêt) y part ;
-- exclude = bennes à laisser ; renvoie le nombre de tracteurs repris
function ADHarvesterUnloaders.recallTeam(harvester, marker, entry, exclude)
    if not isTeamHarvester(harvester) or marker == nil then
        return 0
    end
    local team = ADHarvesterUnloaders.getTeam(harvester)
    if team == nil or next(team) == nil then
        return 0 -- première fois : comme avant
    end
    if hasUnloaderFor(harvester, marker, entry) then
        return 0
    end
    local list, seen = {}, {}
    for uid, memo in pairs(team) do
        local v = byUid(uid)
        if v == nil then
            team[uid] = nil -- vendu
        elseif not isGone(v) and v ~= harvester and not seen[v] and not (exclude ~= nil and exclude[v]) then
            seen[v] = true
            list[#list + 1] = { vehicle = v, memo = memo }
        end
    end
    if entry ~= nil then
        for v in pairs(entry.crew) do
            if not isGone(v) and not seen[v] and not v.ad.stateModule:isActive() and v.ad.stateModule:getMode() == AutoDrive.MODE_UNLOAD then
                seen[v] = true
                list[#list + 1] = { vehicle = v, memo = settingsOf(v) }
            end
        end
    end
    table.sort(list, function(a, b) return nameOf(a.vehicle) < nameOf(b.vehicle) end)
    local count, late = 0, nil
    for _, item in ipairs(list) do
        if goingHome(item.vehicle) then
            -- (16/11) encore en route vers le garage (ou en train de vider) : rappelée à son arrivée
            late = late or {}
            late[item.vehicle] = item.memo
            log("%s : « %s » de son équipe rentre encore au garage, rappelé à son arrivée", nameOf(harvester), nameOf(item.vehicle))
        else
            local ok, why = FarmPilotCall(recallOne, harvester, item.vehicle, item.memo, marker)
            if not ok then
                log("ERREUR rappel de « %s » : %s", nameOf(item.vehicle), tostring(why))
            elseif why ~= nil then
                log("%s : « %s » pas rappelé (%s)", nameOf(harvester), nameOf(item.vehicle), why)
            else
                count = count + 1
                log("%s : aucune benne à « %s », « %s » de son équipe rappelé", nameOf(harvester), tostring(marker.name), nameOf(item.vehicle))
            end
        end
    end
    if count > 0 then
        AutonomousMode.message(harvester, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_unloadersRecall", count, tostring(marker.name))
    end
    if late ~= nil then
        ADHarvesterUnloaders.lateHome[harvester] = { new = marker, since = g_time, list = late, nextTry = 0 }
    end
    return count
end

-- (16/11) bennes de son équipe rentrées au garage après qu'elle a repris le travail : rappelées une à une
local function updateLate(harvester, watch)
    if isGone(harvester) then
        ADHarvesterUnloaders.lateHome[harvester] = nil
        return
    end
    local sm = harvester.ad.stateModule
    if sm:getFirstMarker() ~= watch.new then
        ADHarvesterUnloaders.lateHome[harvester] = nil
        log("%s : son champ a été changé, ses bennes rentrées au garage n'y sont pas rappelées", nameOf(harvester))
        return
    end
    if g_time - watch.since > ADHarvesterUnloaders.FOLLOW_MAX_TIME then
        ADHarvesterUnloaders.lateHome[harvester] = nil
        log("%s : ses bennes ne sont pas rentrées au garage en %d min, pas rappelées", nameOf(harvester), ADHarvesterUnloaders.FOLLOW_MAX_TIME / 60000)
        return
    end
    if g_time < watch.nextTry then
        return
    end
    watch.nextTry = g_time + ADHarvesterUnloaders.RETRY_TIME
    local done = {}
    for v, memo in pairs(watch.list) do
        if isGone(v) then
            done[#done + 1] = v
        elseif not goingHome(v) then
            done[#done + 1] = v
            local ok, why = FarmPilotCall(recallOne, harvester, v, memo, watch.new)
            if not ok then
                log("ERREUR rappel de « %s » : %s", nameOf(v), tostring(why))
            elseif why ~= nil then
                log("%s : « %s » rentré au garage, pas rappelé (%s)", nameOf(harvester), nameOf(v), why)
            else
                log("%s : « %s » rentré au garage, rappelé à « %s »", nameOf(harvester), nameOf(v), tostring(watch.new.name))
                AutonomousMode.message(harvester, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_unloadersRecall", 1, tostring(watch.new.name))
            end
        end
    end
    for _, v in ipairs(done) do
        watch.list[v] = nil
    end
    if next(watch.list) == nil then
        ADHarvesterUnloaders.lateHome[harvester] = nil
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (16/11) Bennes de l'ensileuse arrêtées sur place à son départ
-- ------------------------------------------------------------------------------------------------------------
-- (crochet de ADHarvestManager:fireUnloader) sa 1re destination a changé : la benne attelée et sa suiveuse sont
-- arrêtées sur place ; une benne qui la suivra est notée pour repartir quand elle aura repris le travail
function ADHarvesterUnloaders.noteFired(unloader, harvester)
    if isGone(unloader) then
        return
    end
    local entry = harvester ~= nil and ADHarvesterUnloaders.pending[harvester] or nil
    if entry == nil or not entry.crew[unloader] then
        local _, leader = ADHarvesterUnloaders.staysWithHarvester(unloader)
        entry = leader ~= nil and ADHarvesterUnloaders.pending[leader] or nil
        harvester = leader
    end
    if entry == nil then
        return
    end
    local mode = unloadModeOf(unloader)
    local follower = mode ~= nil and mode.getFollowingUnloader ~= nil and mode:getFollowingUnloader() or nil
    for _, v in ipairs({ unloader, follower }) do
        if v ~= nil and entry.crew[v] and not (entry.fired ~= nil and entry.fired[v]) then
            entry.fired = entry.fired or {}
            entry.fired[v] = true
            log("%s : partie vers « %s », benne « %s » arrêtée sur place, elle repartira quand elle aura repris le travail",
                nameOf(harvester), tostring(entry.new.name), nameOf(v))
        end
    end
end

-- elle a repris le travail : ses bennes arrêtées à son départ redémarrent (1re destination encore l'ancien champ :
-- moveUnloader les envoie ensuite au nouveau, comme ses bennes qui attendaient) ; renvoie leur nombre
local function restartFired(harvester, entry)
    local fired = entry.fired
    entry.fired = nil
    if fired == nil then
        return 0
    end
    local count = 0
    for v in pairs(fired) do
        local sm = not isGone(v) and v.ad.stateModule or nil
        local mode = sm ~= nil and unloadModeOf(v) or nil
        if entry.crew[v] and mode ~= nil and not sm:isActive() and sm:getMode() == AutoDrive.MODE_UNLOAD and sm:getFirstMarker() == entry.old then
            local why = nil
            if AutoDrive.getIsEntered ~= nil and AutoDrive:getIsEntered(v:getRootVehicle()) then
                why = "conduite par le joueur"
            elseif (AutoDrive.getIsCPActive ~= nil and AutoDrive:getIsCPActive(v)) or (v.getIsAIActive ~= nil and v:getIsAIActive()) then
                why = "au travail ailleurs"
            else
                v.ad.harvestJobDone = nil
                local ok, err = FarmPilotCall(mode.start, mode, AutoDrive.USER_PLAYER)
                if not ok then
                    why = "ERREUR " .. tostring(err)
                elseif not sm:isActive() then
                    why = "départ refusé"
                end
            end
            if why ~= nil then
                log("%s : benne « %s » arrêtée à son départ, pas redémarrée (%s)", nameOf(harvester), nameOf(v), why)
            else
                count = count + 1
                print(string.format("[AD-Chantier] %s: arretee au depart de %s (%s), redemarre pour %s", tostring(v:getName()), tostring(harvester:getName()),
                    kindOf(harvester), tostring(entry.new.name)))
            end
        end
    end
    return count
end

-- ------------------------------------------------------------------------------------------------------------
-- Bennes qui la suivront
-- ------------------------------------------------------------------------------------------------------------
-- true (et la moissonneuse) : cette benne garde son chantier, sa moissonneuse a un champ suivant
function ADHarvesterUnloaders.staysWithHarvester(unloader)
    if isGone(unloader) then
        return false
    end
    for harvester, entry in pairs(ADHarvesterUnloaders.pending) do
        if entry.crew[unloader] then
            return true, harvester
        end
    end
    local marker = unloader.ad.stateModule:getFirstMarker()
    if marker == nil then
        return false
    end
    for _, v in pairs(vehicles()) do
        -- (16/11) ensileuse seulement : les bennes de moissonneuse vident puis vont au garage
        if v ~= unloader and v.ad ~= nil and v.ad.stateModule ~= nil and ADHeaderFlow.isCombine(v) and isChopper(v)
            and v.ad.stateModule:getFirstMarker() == marker and nextFieldOf(v) ~= nil then
            return true, v
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- (16/11) Où rentre une benne de moissonneuse à la fin du chantier
-- ------------------------------------------------------------------------------------------------------------
-- point du réseau où elle a été prise (choix automatique), ou nil
function ADHarvesterUnloaders.returnPoint(v)
    local memo = v ~= nil and v.ad ~= nil and v.ad.fpPickedFrom or nil
    if memo == nil or memo.wp == nil or ADGraphManager:getWayPointById(memo.wp) == nil then
        return nil
    end
    return memo.wp
end

-- sa place de parking (le « P » d'AutoDrive), ou nil
local function parkMarkerOf(v)
    local sm = v.ad.stateModule
    local park = sm.getParkDestinationAtJobFinished ~= nil and sm:getParkDestinationAtJobFinished() or nil
    return park ~= nil and park >= 1 and ADGraphManager:getMapMarkerById(park) or nil
end

-- elle a où rentrer : son parking, sinon là où elle a été prise
function ADHarvesterUnloaders.goesHome(v)
    return not isGone(v) and (parkMarkerOf(v) ~= nil or ADHarvesterUnloaders.returnPoint(v) ~= nil)
end
fpp.updateLate, fpp.restartFired = updateLate, restartFired -- [morceau]
