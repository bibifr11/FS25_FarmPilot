-- [morceau] Choose : choix du tracteur et de la remorque. Suite de AutonomousUnloaderAutoPick.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADUnloaderAutoPick = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousUnloaderAutoPick -- [morceau]
local trace, safe, nameOf, vehicles, isGone, farmOf = fpp.trace, fpp.safe, fpp.nameOf, fpp.vehicles, fpp.isGone, fpp.farmOf -- [morceau]
local posOf, markerPos, dist, unloadModeOf, driverOf, fillTypeDesc = fpp.posOf, fpp.markerPos, fpp.dist, fpp.unloadModeOf, fpp.driverOf, fpp.fillTypeDesc -- [morceau]
local fillTypeLabel, destinationFor, recallRunning = fpp.fillTypeLabel, fpp.destinationFor, fpp.recallRunning -- [morceau]
ADUnloaderAutoPick.nextScan = 0

local function trailerName(o)
    if ADTrailerHitch ~= nil and ADTrailerHitch.label ~= nil then
        return tostring(safe(ADTrailerHitch.label, o) or nameOf(o))
    end
    return nameOf(o)
end

local function isChopper(h)
    return (h.ad ~= nil and h.ad.isChopper == true) or (h.spec_combine ~= nil and h.spec_combine.isBufferCombine == true)
end

local function rootOf(v)
    if v ~= nil and v.getRootVehicle ~= nil then
        return safe(v.getRootVehicle, v) or v
    end
    return v
end

-- ------------------------------------------------------------------------------------------------------------
-- Remorques et tracteurs
-- ------------------------------------------------------------------------------------------------------------
local function massPerLiter(ft)
    local d = fillTypeDesc(ft)
    local m = d ~= nil and d.massPerLiter or nil
    if type(m) ~= "number" or m <= 0 then
        return ADUnloaderAutoPick.DEFAULT_MASS_PER_LITER
    end
    return m
end

-- { trailer, capacity (l), empty (t), full (t), needHp } ; nil et la raison si elle ne convient pas
-- emptying (17/11) : benne d'un tracteur qui finit de vider avant de venir (AutonomousUnloaderReclaim.lua) : son
-- chargement ne compte pas
function ADUnloaderAutoPick.trailerInfo(o, ft, emptying)
    if ADHeaderFlow ~= nil and ADHeaderFlow.isHeaderTrailer ~= nil and ADHeaderFlow.isHeaderTrailer(o) then
        return nil, "remorque porte-barre"
    end
    if o.spec_dischargeable == nil or o.spec_trailer == nil then
        return nil, "ne bascule pas"
    end
    if o.spec_pipe ~= nil or o.spec_baleLoader ~= nil or o.spec_sprayer ~= nil or o.spec_manureSpreader ~= nil then
        return nil, "pas une benne"
    end
    local units = o.getFillUnits ~= nil and safe(o.getFillUnits, o) or nil
    if type(units) ~= "table" then
        return nil, "pas de remplissage"
    end
    local capacity, current = 0, 0
    for i = 1, #units do
        if safe(o.getFillUnitSupportsFillType, o, i, ft) then
            capacity = capacity + (safe(o.getFillUnitCapacity, o, i) or 0)
            local level = emptying and 0 or (safe(o.getFillUnitFillLevel, o, i) or 0)
            if level > ADUnloaderAutoPick.MIN_LITERS then
                if safe(o.getFillUnitFillType, o, i) ~= ft then
                    return nil, "chargée d'un autre produit"
                end
                current = current + level
            end
        end
    end
    if capacity <= 0 then
        return nil, "ne prend pas " .. fillTypeLabel(ft)
    end
    if current >= capacity - ADUnloaderAutoPick.MIN_LITERS then
        return nil, "pleine"
    end
    local mpl = massPerLiter(ft)
    local empty = o.getDefaultMass ~= nil and safe(o.getDefaultMass, o) or nil
    if type(empty) ~= "number" or empty <= 0 then
        local total = o.getTotalMass ~= nil and safe(o.getTotalMass, o, true) or nil
        empty = type(total) == "number" and math.max(0, total - current * mpl) or 0
    end
    local full = empty + capacity * mpl
    return { trailer = o, capacity = capacity, empty = empty, full = full, needHp = full * ADUnloaderAutoPick.POWER_PER_TONNE }
end

-- puissance du moteur en ch, ou nil
function ADUnloaderAutoPick.tractorHp(v)
    local motor = v.getMotor ~= nil and safe(v.getMotor, v) or nil
    local kw = motor ~= nil and motor.peakMotorPower or nil
    if type(kw) == "number" and kw > 0 then
        return kw * ADUnloaderAutoPick.KW_TO_HP
    end
    -- sans moteur lisible : la fiche du magasin (en ch)
    if g_storeManager ~= nil and g_storeManager.getItemByXMLFilename ~= nil and v.configFileName ~= nil then
        local item = safe(g_storeManager.getItemByXMLFilename, g_storeManager, v.configFileName)
        local hp = item ~= nil and item.specs ~= nil and tonumber(item.specs.power) or nil
        if hp ~= nil and hp > 0 then
            return hp
        end
    end
    return nil
end

-- ce qui est attelé directement au tracteur, masses à part : liste
local function hitchedOf(v)
    local list = {}
    if v.getAttachedImplements == nil then
        return list
    end
    local implements = safe(v.getAttachedImplements, v)
    for _, impl in ipairs(type(implements) == "table" and implements or {}) do
        local o = impl.object
        if o ~= nil and not (ADAutonomousManager ~= nil and ADAutonomousManager.isMass ~= nil and ADAutonomousManager.isMass(o)) then
            list[#list + 1] = o
        end
    end
    return list
end

-- (16/11) le joueur est dans une benne sur le champ (tracteur conduit par lui, remorque attelée qui prend le produit,
-- sur un champ à moins de PLAYER_RANGE m de la machine) : elle compte comme une benne qui la sert, pas d'appel d'une
-- autre. Renvoie le tracteur et sa remorque, ou nil
function ADUnloaderAutoPick.playerUnloader(h, ft)
    if AutoDrive.getIsEntered == nil then
        return nil
    end
    local hx, hz = posOf(driverOf(h))
    local drv = driverOf(h)
    for _, v in pairs(vehicles()) do
        if v ~= h and v ~= drv and v.getAttachedImplements ~= nil and v.spec_motorized ~= nil
            and not (ADHeaderFlow ~= nil and ADHeaderFlow.isCombine ~= nil and ADHeaderFlow.isCombine(v))
            and safe(AutoDrive.getIsEntered, AutoDrive, rootOf(v)) == true then
            local x, z, y = posOf(v)
            local onField = x ~= nil and AutoDrive.checkIsOnField ~= nil and safe(AutoDrive.checkIsOnField, x, y or 0, z) == true
            if onField and dist(x, z, hx, hz) <= ADUnloaderAutoPick.PLAYER_RANGE then
                for _, o in ipairs(hitchedOf(v)) do
                    local info, why = ADUnloaderAutoPick.trailerInfo(o, ft)
                    if info ~= nil or why == "pleine" then
                        return v, o
                    end
                end
            end
        end
    end
    return nil
end

-- tracteurs réservés : équipe d'une autre machine, tracteur d'une remorque porte-barre ; remorques choisies
local function reservations(h)
    local teamOf, headerTractor, chosenBy = {}, {}, {}
    for _, v in pairs(vehicles()) do
        local sm = v.ad ~= nil and v.ad.stateModule or nil
        if sm ~= nil and not isGone(v) then
            if v ~= h and v ~= driverOf(h) and ADHarvesterUnloaders ~= nil and ADHarvesterUnloaders.getTeam ~= nil then
                local team = ADHarvesterUnloaders.getTeam(v)
                for uid in pairs(team or {}) do
                    teamOf[uid] = v
                end
            end
            -- (02/12) tracteurs choisis à la main pour une autre machine (UnloaderPick.lua)
            if v ~= h and v.ad.fpUnloaderPick ~= nil then
                for _, p in ipairs(v.ad.fpUnloaderPick) do
                    teamOf[p.tractor] = v
                end
            end
            if sm.getFpHeaderTractor ~= nil then
                local t = safe(sm.getFpHeaderTractor, sm)
                if t ~= nil then
                    headerTractor[t] = true
                end
            end
            if sm.getFpTrailer ~= nil then
                local t = safe(sm.getFpTrailer, sm)
                if t ~= nil then
                    chosenBy[t] = v
                end
            end
        end
    end
    return teamOf, headerTractor, chosenBy
end

-- tracteur parti d'ici, arrêté sans avoir attelé sa remorque (aller la chercher a raté)
local function failedLaunch(v)
    local since = ADUnloaderAutoPick.launched[v]
    if since == nil then
        return false
    end
    if g_time - since > ADUnloaderAutoPick.LAUNCH_GUARD then
        ADUnloaderAutoPick.launched[v] = nil
        return false
    end
    local sm = v.ad.stateModule
    if sm:isActive() then
        return false
    end
    local t = sm.getFpTrailer ~= nil and sm:getFpTrailer() or nil
    return t ~= nil and t.getAttacherVehicle ~= nil and t:getAttacherVehicle() ~= v
end

-- pourquoi ce tracteur n'est pas pris (nil s'il peut l'être)
local function tractorRefusal(v, h, farmId, teamOf, headerTractor)
    local sm = v.ad.stateModule
    if unloadModeOf(v) == nil then
        return "pas de mode « Décharger moissonneuse »"
    end
    if ADHeaderFlow ~= nil and ADHeaderFlow.isTractor ~= nil and not ADHeaderFlow.isTractor(v) then
        return "pas un tracteur"
    end
    if AutoDrive.getIsEntered ~= nil and AutoDrive:getIsEntered(rootOf(v)) then
        return "conduit par le joueur"
    end
    -- (17/11) il ne lui reste que vider puis garage, ou garage : libre (AutonomousUnloaderReclaim.lua)
    local home = ADUnloaderReclaim ~= nil and ADUnloaderReclaim.homeStage(v) or nil
    if v.ad.fpReclaim ~= nil or v.ad.fpReclaimPending ~= nil then
        return string.format("déjà repris pour « %s »", nameOf((v.ad.fpReclaim or v.ad.fpReclaimPending).h))
    end
    if home == nil and (sm:isActive() or (AutoDrive.getIsCPActive ~= nil and AutoDrive:getIsCPActive(v))
        or (v.getIsAIActive ~= nil and v:getIsAIActive())) then
        return "actif (FarmPilot, Courseplay ou ouvrier)"
    end
    if v.ad.fpHeaderJob ~= nil or headerTractor[v] then
        return "tracteur de la remorque porte-barre"
    end
    local uid = v.getUniqueId ~= nil and safe(v.getUniqueId, v) or nil
    local owner = uid ~= nil and teamOf[tostring(uid)] or nil
    if owner ~= nil then
        return string.format("équipe de « %s »", nameOf(owner))
    end
    local refusedAt = ADUnloaderAutoPick.refusedStart[v]
    if refusedAt ~= nil and g_time - refusedAt <= ADUnloaderAutoPick.LAUNCH_GUARD then
        return string.format("départ refusé au dernier choix, pas repris avant %d min", ADUnloaderAutoPick.LAUNCH_GUARD / 60000)
    end
    if failedLaunch(v) then
        return string.format("remorque pas attelée au dernier départ, pas repris avant %d min", ADUnloaderAutoPick.LAUNCH_GUARD / 60000)
    end
    if home == nil and v.getLastSpeed ~= nil and (safe(v.getLastSpeed, v) or 0) > 1 then
        return "roule"
    end
    return nil, home
end

-- ------------------------------------------------------------------------------------------------------------
-- Choix des couples
-- ------------------------------------------------------------------------------------------------------------
-- couples { tractor, trailer, info, hp, dest, destHow, attached } (wanted au plus) ; refus (journal) ; noDest
function ADUnloaderAutoPick.choose(h, fieldMarker, ft, wanted)
    local farmId = farmOf(h) or farmOf(driverOf(h))
    local fx, fz = markerPos(fieldMarker)
    local dests = ADUnloaderAutoPick.destinations(ft, farmId, fx, fz)
    local teamOf, headerTractor, chosenBy = reservations(h)
    -- (02/12) tracteurs et remorques choisis à la main (clic droit sur le bouton Appel auto des bennes) : seulement
    -- eux, autant de bennes que de tracteurs choisis (UnloaderPick.lua)
    local only = ADUnloaderPick ~= nil and ADUnloaderPick.filterFor(h) or nil
    if only ~= nil then
        wanted = only.count
    end
    local refusals = {}
    local function refuse(v, why)
        refusals[#refusals + 1] = string.format("« %s » : %s", nameOf(v), why)
    end

    -- remorques de la ferme qui conviennent (attelées ou non)
    local trailerOk = {}
    local freeTrailers = {}
    for _, o in pairs(vehicles()) do
        local attacher = o.getAttacherVehicle ~= nil and o:getAttacherVehicle() or nil
        if not isGone(o) and ADTrailerHitch ~= nil and ADTrailerHitch.isTrailerObject(o) and farmOf(o) == farmId
            and (only == nil or ADUnloaderPick.trailerAllowed(only, o, attacher)) then
            local emptying = attacher ~= nil and ADUnloaderReclaim ~= nil and ADUnloaderReclaim.homeStage(attacher) == "unload"
            local info, why = ADUnloaderAutoPick.trailerInfo(o, ft, emptying)
            if info == nil then
                refuse(o, why)
            elseif attacher ~= nil and (attacher.ad == nil or attacher.ad.stateModule == nil or rootOf(o) ~= attacher) then
                refuse(o, string.format("attelée à « %s »", nameOf(attacher)))
            elseif chosenBy[o] ~= nil and chosenBy[o] ~= attacher and attacher ~= nil then
                refuse(o, string.format("choisie par « %s »", nameOf(chosenBy[o])))
            else
                trailerOk[o] = info
                info.onlyFor = attacher == nil and chosenBy[o] or nil -- choisie par un tracteur : seulement pour lui
                if only ~= nil and attacher == nil and only.trailerOf[o] ~= nil then
                    info.onlyFor = only.trailerOf[o] -- (02/12) choisie à la main avec ce tracteur
                end
                if attacher == nil then
                    freeTrailers[#freeTrailers + 1] = info
                end
            end
        end
    end

    -- tracteurs de la ferme à l'arrêt
    local attachedPairs, freeTractors = {}, {}
    local noDest = 0
    for _, v in pairs(vehicles()) do
        if not isGone(v) and v ~= h and v ~= driverOf(h) and v.ad ~= nil and v.ad.stateModule ~= nil and v.spec_motorized ~= nil
            and v.spec_combine == nil and not (ADHeaderFlow ~= nil and ADHeaderFlow.isCombine(v)) and farmOf(v) == farmId
            and rootOf(v) == v and (only == nil or only.tractors[v]) then
            local why, home = tractorRefusal(v, h, farmId, teamOf, headerTractor)
            local hp = nil
            local hitched = why == nil and hitchedOf(v) or {}
            local own = nil
            if why == nil then
                if #hitched > 1 then
                    why = "plusieurs outils attelés"
                elseif #hitched == 1 then
                    own = hitched[1]
                    if trailerOk[own] == nil then
                        why = string.format("« %s » attelé ne convient pas", trailerName(own))
                    elseif only ~= nil and not ADUnloaderPick.ownAllowed(only, v, own) then
                        why = string.format("« %s » attelé n'est pas une des remorques choisies", trailerName(own))
                    end
                end
            end
            if why == nil then
                hp = ADUnloaderAutoPick.tractorHp(v)
                if hp == nil then
                    why = "puissance inconnue"
                end
            end
            if why == nil and own ~= nil and hp < trailerOk[own].needHp then
                why = string.format("%d ch, trop faible pour sa remorque attelée « %s » (%.1f t pleine, %d ch au moins)", math.floor(hp + 0.5),
                    trailerName(own), trailerOk[own].full, math.ceil(trailerOk[own].needHp))
            end
            local dest, destHow = nil, nil
            if why == nil then
                dest, destHow = destinationFor(v, dests)
                if dest == nil then
                    why = "pas de destination de déchargement pour " .. fillTypeLabel(ft)
                    noDest = noDest + 1
                end
            end
            if why ~= nil then
                refuse(v, why)
            else
                local vx, vz = posOf(v)
                local entry = { tractor = v, hp = hp, dest = dest, destHow = destHow, x = vx, z = vz, home = home }
                if own ~= nil then
                    entry.trailer, entry.info, entry.attached = own, trailerOk[own], true
                    entry.d = dist(vx, vz, fx, fz)
                    attachedPairs[#attachedPairs + 1] = entry
                else
                    freeTractors[#freeTractors + 1] = entry
                end
            end
        end
    end

    -- 1. tracteurs déjà attelés à une remorque qui convient, les plus près du champ
    table.sort(attachedPairs, function(a, b) return a.d < b.d end)
    local chosen = {}
    for _, p in ipairs(attachedPairs) do
        if #chosen < wanted then
            chosen[#chosen + 1] = p
        end
    end
    -- 2. remorques dételées, les plus près du champ : chacune prend le plus petit tracteur qui suffit
    for _, info in ipairs(freeTrailers) do
        local tx, tz = posOf(info.trailer)
        info.x, info.z, info.d = tx, tz, dist(tx, tz, fx, fz)
    end
    table.sort(freeTrailers, function(a, b) return a.d < b.d end)
    local used = {}
    for _, info in ipairs(freeTrailers) do
        if #chosen >= wanted then
            break
        end
        local best, free, strong = nil, 0, 0
        for _, t in ipairs(freeTractors) do
            local allowed = not used[t] and (info.onlyFor == nil or info.onlyFor == t.tractor)
            free = free + (allowed and 1 or 0)
            if allowed and t.hp >= info.needHp then -- jamais un tracteur trop faible pour cette remorque pleine
                strong = strong + 1
                if ADAutonomousManager.matchJoints(t.tractor, info.trailer, true) ~= nil then
                    if best == nil or t.hp < best.hp - 0.5
                        or (math.abs(t.hp - best.hp) <= 0.5 and dist(t.x, t.z, info.x, info.z) < dist(best.x, best.z, info.x, info.z)) then
                        best = t
                    end
                end
            end
        end
        if best ~= nil then
            used[best] = true
            chosen[#chosen + 1] = { tractor = best.tractor, hp = best.hp, dest = best.dest, destHow = best.destHow, trailer = info.trailer, info = info, attached = false,
                home = best.home }
        else
            local why = (info.onlyFor ~= nil and free == 0) and string.format("choisie par « %s », pas libre", nameOf(info.onlyFor))
                or free == 0 and "plus de tracteur libre" or (strong == 0 and "aucun tracteur libre assez puissant" or "attelage d'aucun tracteur assez puissant du bon type")
            refuse(info.trailer, string.format("%s (%.1f t pleine, %d ch au moins)", why, info.full, math.ceil(info.needHp)))
        end
    end
    return chosen, refusals, (dests.stock == nil and dests.sale == nil) and noDest > 0
end

-- ------------------------------------------------------------------------------------------------------------
-- Départ d'un couple (comme le rappel d'équipe, AutonomousHarvesterUnloaders.lua : recallOne)
-- ------------------------------------------------------------------------------------------------------------
-- nil = parti ; sinon la raison
function ADUnloaderAutoPick.launch(h, pair, fieldMarker)
    if pair.home ~= nil and ADUnloaderReclaim ~= nil then
        local why = ADUnloaderReclaim.take(h, pair, fieldMarker) -- (17/11) il rentrait au garage : vidé d'abord, voir AutonomousUnloaderReclaim.lua
        if why == nil then
            ADUnloaderAutoPick.picked[pair.tractor] = h
        end
        return why
    end
    local v = pair.tractor
    local sm = v.ad.stateModule
    local mode = unloadModeOf(v)
    v.ad.fpModeBeforePark = nil -- le mode d'avant une dépose ne revient plus à l'arrêt
    sm:setMode(AutoDrive.MODE_UNLOAD)
    if sm:getMode() ~= AutoDrive.MODE_UNLOAD then
        return "mode refusé"
    end
    sm:setFirstMarker(fieldMarker.markerIndex)
    if sm:getSecondMarker() ~= pair.dest then
        sm:setSecondMarker(pair.dest.markerIndex)
    end
    local prevTrailer = sm.getFpTrailer ~= nil and sm:getFpTrailer() or nil
    if sm.setFpTrailer ~= nil and prevTrailer ~= pair.trailer then
        sm:setFpTrailer(pair.trailer)
    end
    -- parking : celui du tracteur, gardé tel quel
    -- (16/11) point du réseau le plus proche de l'endroit où il est pris : sans parking, il y retourne à la fin du
    -- chantier de la moissonneuse (AutonomousHarvesterUnloaders.lua : returnPoint)
    local wp = v.getClosestWayPoint ~= nil and safe(v.getClosestWayPoint, v) or nil
    if type(wp) == "number" and wp >= 1 then
        v.ad.fpPickedFrom = { wp = wp, chopper = isChopper(h) }
        trace("%s:   %s pris pres du point %d du reseau (retour la-bas en fin de chantier s'il n'a pas de parking)", nameOf(h), nameOf(v), wp)
    end
    v.ad.harvestJobDone = nil
    mode:start(AutoDrive.USER_PLAYER)
    if not sm:isActive() then
        -- (28/11) départ refusé : la remorque ne lui reste pas réservée (sinon aucun autre tracteur ne la prend)
        if sm.setFpTrailer ~= nil and pair.trailer ~= nil and sm:getFpTrailer() == pair.trailer and not pair.attached then
            sm:setFpTrailer(prevTrailer ~= pair.trailer and prevTrailer or nil)
        end
        return "départ refusé"
    end
    ADUnloaderAutoPick.launched[v] = g_time
    ADUnloaderAutoPick.picked[v] = h
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Une machine
-- ------------------------------------------------------------------------------------------------------------
-- message au joueur une fois par champ
local function tellOnce(h, w, key, ...)
    if w.told[key] then
        return
    end
    w.told[key] = true
    if AutonomousMode ~= nil and AutonomousMode.message ~= nil then
        FarmPilotCall(AutonomousMode.message, h, ADMessagesManager.messageTypes.INFO, 10000, key, ...)
    end
end

local function setField(w, key)
    if w.field ~= key then
        w.field = key
        w.told = {}
    end
end

-- récolte cumulée : une coupure courte (angle, recul, demi-tour, passage hors du champ) ne remet pas le compte à zéro.
-- Vu le 28/12 (1.8.6.5, Terra Dos, champ 27) : jamais 20 s de suite, aucune benne choisie pendant 13 min
function ADUnloaderAutoPick.countWork(h, w)
    local working, why = ADUnloaderAutoPick.isHarvesting(h)
    local t, step = g_time, w.seen ~= nil and g_time - w.seen or 0
    w.seen = t
    if working then
        if step > 0 and step <= 2 * ADUnloaderAutoPick.SCAN_TIME and w.working then
            w.worked = (w.worked or 0) + step
        end
        w.last, w.working = t, true
        return true
    end
    w.working = false
    if w.last ~= nil and t - w.last > ADUnloaderAutoPick.PAUSE_MAX then
        w.last, w.worked = nil, 0
    end
    if w.last ~= nil and not w.served and (w.worked or 0) < ADUnloaderAutoPick.WORK_TIME
        and (w.pauseLog == nil or t - w.pauseLog >= ADUnloaderAutoPick.PAUSE_LOG) then
        w.pauseLog = t
        trace("%s: recolte interrompue (%s), %.0f s vues sur %.0f avant de choisir une benne", nameOf(h), tostring(why),
            (w.worked or 0) / 1000, ADUnloaderAutoPick.WORK_TIME / 1000)
    end
    return false
end

function ADUnloaderAutoPick.check(h)
    local w = ADUnloaderAutoPick.watch[h]
    if w == nil then
        w = { worked = 0, nextTry = 0, field = nil, told = {} }
        ADUnloaderAutoPick.watch[h] = w
    end
    if not ADUnloaderAutoPick.countWork(h, w) then
        return
    end
    if not ADUnloaderAutoPick.isEnabled(h) then
        -- (19/11) réglage « Appel auto des bennes » sur Non : aucun choix automatique pour cette machine
        if not w.offTold then
            w.offTold = true
            trace("%s: appel auto des bennes sur Non : pas de benne choisie automatiquement", nameOf(h))
        end
        w.worked = 0
        return
    end
    w.offTold = nil
    -- [FP-DEBUT bennes-apres-entree] passes d'entrée pas finies : aucune benne choisie ni envoyée avant leur fin
    if ADFpHarvestSignals ~= nil and ((ADFpHarvestSignals.entryPending ~= nil and ADFpHarvestSignals.entryPending(h))
        or (ADFpHarvestSignals.rootTurn ~= nil and ADFpHarvestSignals.rootTurn(h))) then -- [FP benne-attend-arracheuse-alignee]
        return -- la récolte vue compte quand même : la benne part dès la fin
    end
    -- [FP-FIN bennes-apres-entree]
    if (w.worked or 0) < ADUnloaderAutoPick.WORK_TIME or g_time < w.nextTry then
        return
    end
    if recallRunning(h) then
        return -- le rappel de son équipe passe en premier
    end
    -- servie par une benne (appelée, ou même 1re destination) : rien, sans chercher le champ (relevé léger)
    w.served = ADUnloaderAutoPick.hasUnloader(h, nil)
    if w.served then
        return
    end
    local name = nameOf(h)
    local marker, how, fieldLabel = ADUnloaderAutoPick.fieldMarker(h)
    if marker == nil then
        setField(w, "?" .. tostring(fieldLabel))
        if not w.told["AD_autonomous_unloadersAutoNoField"] then
            trace("%s: pas de benne choisie automatiquement, %s", name, tostring(how))
        end
        tellOnce(h, w, "AD_autonomous_unloadersAutoNoField", tostring(fieldLabel))
        w.nextTry = g_time + ADUnloaderAutoPick.RETRY_TIME
        return
    end
    setField(w, marker)
    if marker ~= h.ad.stateModule:getFirstMarker() and ADUnloaderAutoPick.hasUnloader(h, marker) then
        return
    end
    local ft = ADUnloaderAutoPick.harvestFillType(h)
    if ft == nil then
        return -- rien encore dans la trémie ni dans la coupe
    end
    -- (16/11) le joueur est dans une benne sur le champ : pas d'appel d'une autre
    local playerTractor, playerTrailer = ADUnloaderAutoPick.playerUnloader(h, ft)
    if playerTractor ~= nil then
        if w.playerTold ~= playerTractor then
            w.playerTold = playerTractor
            trace("%s: le joueur est dans la benne « %s » (%s) sur le champ, pas de benne choisie automatiquement", name, nameOf(playerTractor), trailerName(playerTrailer))
        end
        w.nextTry = g_time + ADUnloaderAutoPick.SCAN_TIME
        return
    end
    w.playerTold = nil
    w.nextTry = g_time + ADUnloaderAutoPick.RETRY_TIME
    local chopper = isChopper(h)
    local wanted = chopper and ADUnloaderAutoPick.CHOPPER_COUNT or ADUnloaderAutoPick.COMBINE_COUNT
    trace("%s: %s sans benne a %s (%s), %s : choix automatique de %d benne(s)", name, chopper and "ensileuse" or "moissonneuse",
        tostring(marker.name), how, fillTypeLabel(ft), wanted)
    local list, refusals, noDest = ADUnloaderAutoPick.choose(h, marker, ft, wanted)
    for _, r in ipairs(refusals) do
        trace("%s:   refus %s", name, r)
    end
    -- sa 1re destination = ce champ, sinon elle n'appelle pas ses bennes (même 1re destination)
    local sm = h.ad.stateModule
    if #list > 0 and sm:getFirstMarker() ~= marker then
        if sm:isActive() then
            trace("%s: FarmPilot la conduit, sa 1re destination ne change pas : pas de benne choisie", name)
            return
        end
        trace("%s: 1re destination %s -> %s (ses bennes l'appellent par la 1re destination)", name, tostring(sm:getFirstMarker() ~= nil and sm:getFirstMarker().name or "-"),
            tostring(marker.name))
        sm:setFirstMarker(marker.markerIndex)
    end
    local count = 0
    -- (28/11, 1.3.9.3, Lexion champ 77 : MF 7S.210 choisi toutes les minutes, « départ refusé », 7R jamais essayé)
    -- départ refusé : ce tracteur est écarté LAUNCH_GUARD ms et les autres sont essayés tout de suite
    local tries = 0
    while true do
        local refused = 0
        for _, pair in ipairs(list) do
            local ok, why = FarmPilotCall(ADUnloaderAutoPick.launch, h, pair, marker)
            if ok and why ~= nil then
                ADUnloaderAutoPick.refusedStart[pair.tractor] = g_time
                refused = refused + 1
            end
            local ratio = pair.info.full > 0 and pair.hp / pair.info.full or 0
            if not ok then
                trace("%s:   ERREUR depart de %s : %s", name, nameOf(pair.tractor), tostring(why))
            elseif why ~= nil then
                trace("%s:   %s pas parti (%s)", name, nameOf(pair.tractor), why)
            else
                count = count + 1
                trace("%s:   %s choisi%s : %d ch, remorque %s%s, %.1f t pleine (%.1f t a vide + %d l), %.1f ch/t (%d ch au moins), vidage %s (%s)",
                    name, nameOf(pair.tractor), pair.home == "unload" and " (rentrait au garage, vide d'abord)" or (pair.home == "park" and " (rentrait au garage)" or ""),
                    math.floor(pair.hp + 0.5), trailerName(pair.trailer), pair.attached and " (attelee)" or " (a atteler)",
                    pair.info.full, pair.info.empty, math.floor(pair.info.capacity + 0.5), ratio, math.ceil(pair.info.needHp),
                    tostring(pair.dest.name), tostring(pair.destHow))
            end
        end
        tries = tries + 1
        if count > 0 or refused == 0 or tries >= ADUnloaderAutoPick.RETRY_SAME_ROUND then
            break
        end
        trace("%s: %d départ(s) refusé(s) : autres tracteurs essayés tout de suite", name, refused)
        list, refusals, noDest = ADUnloaderAutoPick.choose(h, marker, ft, wanted)
        for _, r in ipairs(refusals) do
            trace("%s:   refus %s", name, r)
        end
        if #list == 0 then
            break
        end
    end
    if count > 0 then
        trace("%s: %d benne(s) choisie(s) automatiquement pour %s", name, count, tostring(marker.name))
        if AutonomousMode ~= nil and AutonomousMode.message ~= nil then
            FarmPilotCall(AutonomousMode.message, h, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_unloadersAuto", count, tostring(marker.name))
        end
        w.told = {}
        return
    end
    if noDest then
        trace("%s: aucune destination de dechargement pour %s, nouvel essai dans %d s", name, fillTypeLabel(ft), ADUnloaderAutoPick.RETRY_TIME / 1000)
        tellOnce(h, w, "AD_autonomous_unloadersAutoNoDest", fillTypeLabel(ft))
    else
        trace("%s: aucune benne qui convient, nouvel essai dans %d s", name, ADUnloaderAutoPick.RETRY_TIME / 1000)
        tellOnce(h, w, "AD_autonomous_unloadersAutoNone", tostring(marker.name))
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Relevé (serveur, toutes les SCAN_TIME)
-- ------------------------------------------------------------------------------------------------------------
function ADUnloaderAutoPick.update(dt)
    if g_server == nil or g_time < ADUnloaderAutoPick.nextScan then
        return
    end
    ADUnloaderAutoPick.nextScan = g_time + ADUnloaderAutoPick.SCAN_TIME
    local seen = {}
    for _, list in ipairs({ ADHarvestManager.harvesters or {}, ADHarvestManager.idleHarvesters or {} }) do
        for _, h in pairs(list) do
            if not seen[h] and not isGone(h) and h.ad ~= nil and h.ad.stateModule ~= nil and h.spec_combine ~= nil then
                seen[h] = true
                local ok, err = FarmPilotCall(ADUnloaderAutoPick.check, h)
                if not ok then
                    trace("%s: ERREUR choix automatique des bennes : %s", nameOf(h), tostring(err))
                end
            end
        end
    end
    for h in pairs(ADUnloaderAutoPick.watch) do
        if not seen[h] then
            ADUnloaderAutoPick.watch[h] = nil
        end
    end
    for v in pairs(ADUnloaderAutoPick.launched) do
        if isGone(v) then
            ADUnloaderAutoPick.launched[v] = nil
        end
    end
    for v, h in pairs(ADUnloaderAutoPick.picked) do
        if isGone(v) or isGone(h) then
            ADUnloaderAutoPick.picked[v] = nil
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppe (posée au chargement)
-- ------------------------------------------------------------------------------------------------------------
if ADHarvestManager ~= nil and ADHarvestManager.update ~= nil then
    local baseUpdate = ADHarvestManager.update
    function ADHarvestManager:update(dt)
        local ok, err = FarmPilotCall(ADUnloaderAutoPick.update, dt)
        if not ok then
            ADUnloaderAutoPick.watch = {}
            print("[AD-Chantier] ERREUR choix automatique des bennes : " .. tostring(err))
        end
        return baseUpdate(self, dt)
    end
end
