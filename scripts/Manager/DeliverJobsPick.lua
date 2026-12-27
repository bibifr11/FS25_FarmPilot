-- [morceau] Pick : choix de la livraison et de la remorque. Suite de DeliverJobs.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADDeliverJobs, DeliverWaitTask = nil end -- [morceau]
local fpp = FarmPilotParts.DeliverJobs -- [morceau]
local safe, nameOf, markerWp, dist, nearMarker, entryMatches = fpp.safe, fpp.nameOf, fpp.markerWp, fpp.dist, fpp.nearMarker, fpp.entryMatches -- [morceau]

-- seuil atteint ? « > 0 % » = vider tout le stock : dès qu'il en reste (même moins de 1 %)
local function overThreshold(t, e)
    if t.cmp == "<" then
        return e.pct < t.pct
    end
    if (t.pct or 0) <= 0 then
        return (e.level or 0) > 0
    end
    return e.pct > t.pct
end
ADDeliverJobs.overThreshold = overThreshold

local function claimedByOther(vehicle, key)
    for v, k in pairs(ADDeliverJobs.claims) do
        local active = type(v) == "table" and v.ad ~= nil and v.ad.stateModule ~= nil and v.ad.stateModule:isActive()
        if not active then
            ADDeliverJobs.claims[v] = nil
        elseif v ~= vehicle and k == key then
            return true
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Remorques
-- ------------------------------------------------------------------------------------------------------------
-- produits pris par une remorque attelée
local function trailersAccept(trailers, ft)
    for _, tr in pairs(trailers or {}) do
        local spec = tr.spec_fillUnit
        if spec ~= nil and spec.fillUnits ~= nil and tr.getFillUnitSupportsFillType ~= nil then
            for i = 1, #spec.fillUnits do
                if safe(tr.getFillUnitSupportsFillType, tr, i, ft) == true then
                    return true
                end
            end
        end
    end
    return false
end

-- réservoirs du moteur (gazole, AdBlue, air...) : { [n° du fillUnit] = true }
local function motorUnits(tr)
    local out = {}
    local spec = tr.spec_motorized
    if spec ~= nil and spec.consumersByFillTypeName ~= nil then
        for _, c in pairs(spec.consumersByFillTypeName) do
            if c.fillUnitIndex ~= nil then
                out[c.fillUnitIndex] = true
            end
        end
    end
    return out
end

-- produit chargé (le plus présent) et part de remplissage
function ADDeliverJobs.loaded(trailers)
    local best, bestLevel, level, cap = nil, 0, 0, 0
    for _, tr in pairs(trailers or {}) do
        local spec = tr.spec_fillUnit
        local own = motorUnits(tr)
        if spec ~= nil and spec.fillUnits ~= nil then
            for iu, u in ipairs(spec.fillUnits) do
                if own[iu] then
                    u = {} -- gazole, AdBlue, air du tracteur : pas un chargement
                end
                level = level + (u.fillLevel or 0)
                cap = cap + (u.capacity or 0)
                if (u.fillLevel or 0) > bestLevel and u.fillType ~= nil then
                    best, bestLevel = u.fillType, u.fillLevel
                end
            end
        end
    end
    return best, cap > 0 and level / cap or 0
end

-- ------------------------------------------------------------------------------------------------------------
-- Choix de la tâche
-- ------------------------------------------------------------------------------------------------------------
local function ftIndexOf(t)
    return g_fillTypeManager ~= nil and t.ft ~= "" and g_fillTypeManager:getFillTypeIndexByName(t.ft) or nil
end

-- point de chargement : marqueur choisi, ou le point avec du stock le plus près du tracteur
local function sourceFor(vehicle, t, ft, entries)
    if t.load ~= "" then
        local wp = markerWp(t.load)
        if wp == nil then
            return nil, "marqueur « " .. t.load .. " » introuvable"
        end
        for _, e in ipairs(entries) do
            if e.kind == "stock" and entryMatches(e, ft) and nearMarker(e, t.load) and e.level <= 0 then
                return nil, t.load .. " vide"
            end
        end
        return wp.id, t.load
    end
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local best, bestD, bestE = nil, math.huge, nil
    for _, e in ipairs(entries) do
        if e.kind == "stock" and entryMatches(e, ft) and e.level > 0 and ADDeliverJobs.ownedByPlayer(e) then -- (25/11) Auto : ses silos seulement
            local id = ADDeliverJobs.markerFor(e.station)
            local x, z = ADDeliverJobs.stationPos(e.station)
            if id ~= nil and x ~= nil and dist(vx, vz, x, z) < bestD then
                best, bestD, bestE = id, dist(vx, vz, x, z), e
            end
        end
    end
    if best == nil then
        return nil, "aucun stock avec un marqueur"
    end
    return best, bestE.name
end

-- point de livraison pour un produit chargé : marqueur choisi, sinon le point le plus bas, sinon le meilleur prix
local function destinationFor(vehicle, t, ft, entries, needEntry)
    if t.deliver ~= "" then
        local wp = markerWp(t.deliver)
        if wp == nil then
            return nil, "marqueur « " .. t.deliver .. " » introuvable"
        end
        return wp.id, t.deliver
    end
    if needEntry ~= nil then
        local id = ADDeliverJobs.markerFor(needEntry.station)
        if id ~= nil then
            return id, needEntry.name
        end
    end
    local station = ADTriggerManager ~= nil and safe(ADTriggerManager.getHighestPayingSellStation, ADTriggerManager, ft) or nil
    if station ~= nil then
        local id, name = ADDeliverJobs.markerFor(station)
        if id ~= nil then
            return id, name
        end
    end
    return nil, "pas de point de livraison avec un marqueur"
end

-- besoin d'une tâche : { key, entry, why } ou nil, raison
local function needOf(vehicle, t, ft, entries)
    if ADDeliverSilo ~= nil and ADDeliverSilo.isSiloTask(t) then
        return ADDeliverSilo.need(vehicle, t)
    end
    if ADDeliverSilo ~= nil and ADDeliverSilo.isFillTask(t) then
        return { key = nil, entry = nil, why = "attente au point " .. t.load } -- toujours : la benne attend d'être remplie
    end
    local best
    for _, e in ipairs(entries) do
        local want = t.cmp == "<" and e.kind == "in" or t.cmp == ">" and e.kind == "stock"
        local place = t.cmp == "<" and t.deliver or t.load
        if want and entryMatches(e, ft) and ((place == "" and ((t.cmp == ">" and ADDeliverJobs.ownedByPlayer(e)) or (t.cmp == "<" and e.consumer))) or (place ~= "" and nearMarker(e, place))) then
            local hit = overThreshold(t, e)
            if hit and not claimedByOther(vehicle, e.key) then
                if best == nil or (t.cmp == "<" and e.pct < best.pct) or (t.cmp == ">" and e.pct > best.pct) then
                    best = e
                end
            end
        end
    end
    if best == nil then
        return nil, "pas de besoin"
    end
    return { key = best.key, entry = best, why = string.format("%s %s %d %% %s %d %%", best.name, best.ftName, best.pct, t.cmp, t.pct) }
end

-- fenêtre : niveaux qui servent à une tâche : { { entry, hit } } (destination pour « < », source pour « > », et la
-- source choisie d'une tâche « < »)
function ADDeliverJobs.levelsOfTask(t, entries)
    local out = {}
    local ft = ftIndexOf(t)
    if ft == nil then
        return out
    end
    for _, e in ipairs(entries or {}) do
        if entryMatches(e, ft) then
            local want = t.cmp == "<" and e.kind == "in" or t.cmp == ">" and e.kind == "stock"
            local place = t.cmp == "<" and t.deliver or t.load
            if want and ((place == "" and ((t.cmp == ">" and ADDeliverJobs.ownedByPlayer(e)) or (t.cmp == "<" and e.consumer))) or (place ~= "" and nearMarker(e, place))) then
                out[#out + 1] = { entry = e, hit = overThreshold(t, e) }
            elseif t.cmp == "<" and t.load ~= "" and e.kind == "stock" and nearMarker(e, t.load) then
                out[#out + 1] = { entry = e, hit = false }
            end
        end
    end
    return out
end

-- job = { task, ft, loadId, loadName, deliverId, deliverName, key, why } ou nil
-- remorques sur les places : { folder, place (libre, si besoin de poser), full (attelée), empty, emptyPlace, fillTypes }
function ADDeliverJobs.swapFor(vehicle, ft, amount)
    if ADTrailerSwap == nil or ADTrailerHitch == nil then
        return nil, "pas d'échange"
    end
    local folder = ADTrailerSwap.folder(vehicle)
    local attached = ADTrailerHitch.attachedTrailers(vehicle)
    if #attached > 1 then
        return nil, "plusieurs remorques attelées"
    end
    local full = attached[1]
    if full ~= nil and not ADTrailerSwap.isEmpty(full) then
        return nil, "remorque attelée pas vide"
    end
    if folder == nil then
        return ADDeliverJobs.fetchAnywhere(vehicle, ft, full, amount)
    end
    local places = ADTrailerSwap.places(folder)
    local free
    for _, p in ipairs(places) do
        p.occupants = ADTrailerSwap.occupants(p, vehicle)
        if full ~= nil and free == nil and #p.occupants == 0 then
            free = p
        end
    end
    if full ~= nil and free == nil then
        return nil, "pas de place libre pour poser la remorque"
    end
    local types = { [ft] = true }
    local empty, emptyPlace = ADTrailerSwap.findEmpty(vehicle, places, types, free)
    if empty == nil then
        return nil, "pas de remorque vide qui prend ce produit sur les places"
    end
    return { folder = folder, place = free, full = full, empty = empty, emptyPlace = emptyPlace, fillTypes = types }
end

-- quantité à transporter pour un besoin (L) : « > » ce qui dépasse le seuil au départ, « < » ce qui manque à l'arrivée
function ADDeliverJobs.amountOf(t, e)
    if e == nil or e.level == nil then
        return nil
    end
    local cap = e.cap or 0
    if t.cmp == ">" then
        return math.max(0, e.level - cap * (t.pct or 0) / 100)
    end
    return math.max(0, cap - e.level)
end

-- remorque adaptée (sans places des remorques) : vide, prend le produit, le tracteur la tire (POWER_PER_TONNE ch par
-- tonne pleine, règle des bennes), et sa taille colle à la quantité : la plus petite qui prend tout, sinon la plus
-- grande. { trailer, capacity, needHp } triés du meilleur au moins bon
function ADDeliverJobs.adaptedTrailers(vehicle, ft, amount)
    local list = safe(ADTrailerHitch.fetchableTrailers, vehicle)
    local hp = ADUnloaderAutoPick ~= nil and safe(ADUnloaderAutoPick.tractorHp, vehicle) or nil
    local perTon = ADUnloaderAutoPick ~= nil and ADUnloaderAutoPick.POWER_PER_TONNE or 5
    local d = g_fillTypeManager ~= nil and g_fillTypeManager:getFillTypeByIndex(ft) or nil
    local mpl = (d ~= nil and d.massPerLiter ~= nil and d.massPerLiter > 0) and d.massPerLiter or 0.001
    local out = {}
    for _, e in ipairs(type(list) == "table" and list or {}) do
        local tr = e.tool
        if tr ~= nil and ADTrailerHitch.isTrailerObject(tr) and ADTrailerSwap.isEmpty(tr) and ADTrailerSwap.accepts(tr, { [ft] = true })
            and not ADTrailerSwap.claimedByOther(vehicle, nil, tr) then
            local cap = 0
            local spec = tr.spec_fillUnit
            for iu, u in ipairs(spec ~= nil and spec.fillUnits or {}) do
                if safe(tr.getFillUnitSupportsFillType, tr, iu, ft) == true then
                    cap = cap + (u.capacity or 0)
                end
            end
            local empty = tr.getDefaultMass ~= nil and safe(tr.getDefaultMass, tr) or 0
            local needHp = ((type(empty) == "number" and empty or 0) + cap * mpl) * perTon
            if cap > 0 and (hp == nil or needHp <= hp) then
                out[#out + 1] = { trailer = tr, capacity = cap, needHp = needHp, distance = e.distance or 0 }
            end
        end
    end
    local want = amount or 0
    table.sort(out, function(a, b)
        local fa, fb = a.capacity >= want, b.capacity >= want
        if fa ~= fb then
            return fa
        end
        if a.capacity ~= b.capacity then
            if fa then
                return a.capacity < b.capacity -- prend tout : la plus petite
            end
            return a.capacity > b.capacity -- aucune ne prend tout : la plus grande
        end
        return a.distance < b.distance
    end)
    return out
end

-- sans places des remorques : la remorque adaptée ; celle attelée (vide) est d'abord posée à sa place de parking
function ADDeliverJobs.fetchAnywhere(vehicle, ft, attached, amount)
    local best = ADDeliverJobs.adaptedTrailers(vehicle, ft, amount)[1]
    if best == nil then
        return nil, "pas de remorque vide adaptée (produit, puissance du tracteur)"
    end
    local drop, dropMarker
    if attached ~= nil then
        drop, dropMarker = ADTrailerHitch.toolToDropFirst(vehicle)
        if drop == nil then
            return nil, "celle attelée n'a pas de place de parking où la poser"
        end
    end
    return { full = nil, drop = drop, dropMarker = dropMarker, empty = best.trailer, fillTypes = { [ft] = true }, anywhere = true }
end

function ADDeliverJobs.pick(vehicle, trailers, cfg, entries, onlyFt)
    local order = {}
    for i, t in ipairs(cfg.tasks) do
        order[#order + 1] = { i = i, t = t }
    end
    table.sort(order, function(a, b)
        if a.t.prio ~= b.t.prio then
            return a.t.prio < b.t.prio
        end
        return a.i < b.i
    end)
    for _, o in ipairs(order) do
        local t = o.t
        local ft = ftIndexOf(t)
        if ADDeliverSilo ~= nil and ADDeliverSilo.isSiloTask(t) then
            -- (30/11) silo couloir : produit du silo, point de chargement près du silo, pas d'échange de remorque
            local need, why = ADDeliverSilo.need(vehicle, t)
            ft = need ~= nil and need.source.fillType or ft
            if need == nil then
                ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (silo) : %s", nameOf(vehicle), o.i, tostring(why))
            elseif onlyFt == nil or onlyFt == ft then
                local loadId, loadName = ADDeliverSilo.pointId(t, need.source)
                local deliverId, deliverName = destinationFor(vehicle, t, ft, entries, nil)
                if not trailersAccept(trailers, ft) then
                    ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (silo) : besoin %s mais la remorque attelée ne prend pas ce produit", nameOf(vehicle), o.i, need.why)
                elseif loadId ~= nil and deliverId ~= nil then
                    return { index = o.i, task = t, ft = ft, loadId = loadId, loadName = loadName, deliverId = deliverId, deliverName = deliverName, key = nil, why = need.why, silo = true }
                else
                    ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (silo) : besoin %s mais %s", nameOf(vehicle), o.i, need.why, tostring(loadId == nil and loadName or deliverName))
                end
            end
        elseif ft ~= nil and (onlyFt == nil or onlyFt == ft) and ADDeliverSilo ~= nil and ADDeliverSilo.isFillTask(t) then
            -- (30/11) « Attendre d'être à x % » : la benne va au marqueur et y attend d'être remplie
            local wp = markerWp(t.load)
            local deliverId, deliverName = destinationFor(vehicle, t, ft, entries, nil)
            if not trailersAccept(trailers, ft) then
                ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (%s, attente au point) : la remorque attelée ne prend pas ce produit", nameOf(vehicle), o.i, t.ft)
            elseif wp ~= nil and deliverId ~= nil then
                return { index = o.i, task = t, ft = ft, loadId = wp.id, loadName = t.load, deliverId = deliverId, deliverName = deliverName, key = nil, why = "attente au point", silo = true }
            else
                ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (%s, attente au point) : %s", nameOf(vehicle), o.i, t.ft, wp == nil and ("marqueur « " .. t.load .. " » introuvable") or tostring(deliverName))
            end
        elseif ft ~= nil and (onlyFt == nil or onlyFt == ft) then
            local accepts = trailersAccept(trailers, ft)
            local need, why = needOf(vehicle, t, ft, entries)
            local swap, swapWhy
            if need ~= nil and not accepts then
                swap, swapWhy = ADDeliverJobs.swapFor(vehicle, ft, ADDeliverJobs.amountOf(t, need.entry))
            end
            if need ~= nil and not accepts and swap == nil then
                ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (%s) : besoin %s mais la remorque attelée ne prend pas ce produit (%s)", nameOf(vehicle), o.i, t.ft, need.why, tostring(swapWhy))
            else
                if need ~= nil then
                    local loadId, loadName = sourceFor(vehicle, t, ft, entries)
                    local deliverId, deliverName = destinationFor(vehicle, t, ft, entries, t.cmp == "<" and need.entry or nil)
                    if loadId ~= nil and deliverId ~= nil then
                        return { index = o.i, task = t, ft = ft, loadId = loadId, loadName = loadName, deliverId = deliverId, deliverName = deliverName, key = need.key, why = need.why, swap = swap }
                    end
                    ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (%s) : besoin %s mais %s", nameOf(vehicle), o.i, t.ft, need.why, tostring(loadId == nil and loadName or deliverName))
                end
            end
        end
    end
    return nil
end

-- tâche qui livre le produit déjà chargé
function ADDeliverJobs.pickLoaded(vehicle, ft, cfg, entries)
    local fallback
    for i, t in ipairs(cfg.tasks) do
        if ftIndexOf(t) == ft then
            local need = needOf(vehicle, t, ft, entries)
            local id, name = destinationFor(vehicle, t, ft, entries, need ~= nil and t.cmp == "<" and need.entry or nil)
            if id ~= nil then
                local job = { index = i, task = t, ft = ft, deliverId = id, deliverName = name, key = need ~= nil and need.key or nil, why = need ~= nil and need.why or "déjà chargée" }
                if need ~= nil then
                    return job
                end
                fallback = fallback or job
            end
        end
    end
    return fallback
end

-- ------------------------------------------------------------------------------------------------------------
-- Déroulé (appelé par PickupAndDeliverMode:getNextTask quand Autonome est Oui)
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverJobs.release(vehicle)
    ADDeliverJobs.claims[vehicle] = nil
end

local function waitWp(vehicle, cfg)
    local wp = markerWp(cfg.wait)
    if wp ~= nil then
        return wp.id
    end
    local sm = vehicle.ad.stateModule
    local park = sm.getParkDestinationAtJobFinished ~= nil and sm:getParkDestinationAtJobFinished() or nil
    local m = park ~= nil and park >= 1 and ADGraphManager:getMapMarkerById(park) or nil
    return m ~= nil and m.id or nil
end

local function setProduct(vehicle, ft)
    local sm = vehicle.ad.stateModule
    safe(sm.setFillType, sm, ft)
    if sm.fillType == ft then
        sm.selectedFillTypes = { ft }
    end
end

-- tâche suivante du mode ; nil = le mode garde son déroulé d'origine (Autonome Non)
function ADDeliverJobs.nextTask(mode)
    local vehicle = mode.vehicle
    local cfg = ADDeliverJobs.config(vehicle)
    if not cfg.on then
        return nil
    end
    local sm = vehicle.ad.stateModule
    local phase = mode.fpPhase
    -- (30/11) silo couloir : au point de chargement, attend d'être pleine, puis livre
    if phase == "siloDrive" and mode.fpJob ~= nil and ADDeliverSilo ~= nil then
        return ADDeliverSilo.arrived(mode)
    end
    if phase == "siloFill" and mode.fpJob ~= nil and ADDeliverSilo ~= nil then
        local _, share = ADDeliverJobs.loaded(AutoDrive.getAllUnits(vehicle))
        if ADDeliverSilo.filled(mode, share) then
            phase = "load"
        elseif vehicle.ad.fpLoaderEnd then
            phase = "deliver" -- (01/12) chargeur fini, benne vide : fin de mission tout de suite
        else
            phase = nil
        end
    end
    if phase == "load" and mode.fpJob ~= nil then
        -- chargé : on livre
        mode.fpPhase = "deliver"
        mode.state = PickupAndDeliverMode.STATE_DELIVER_TO_NEXT_TARGET
        sm:setSecondMarkerByWayPointId(mode.fpJob.deliverId)
        ADDeliverJobs.log("%s : chargé, livre %s à %s", nameOf(vehicle), mode.fpJob.task.ft, tostring(mode.fpJob.deliverName))
        vehicle.ad.isCpFull = false
        return UnloadAtDestinationTask:new(vehicle, mode.fpJob.deliverId)
    end
    if phase == "endDrive" then
        mode.fpPhase = "end"
        return StopAndDisableADTask:new(vehicle)
    end
    if phase == "deliver" then
        if mode.fpJob ~= nil then
            ADDeliverJobs.log("%s : livraison faite (%s)", nameOf(vehicle), mode.fpJob.task.ft)
        end
        ADDeliverJobs.release(vehicle)
        mode.fpJob = nil
        -- (01/12) chargeur fini (DeliverSilo.lua) : fin de mission, au point d'attente (ou de stationnement) s'il y en a un
        if vehicle.ad.fpLoaderEnd then
            vehicle.ad.fpLoaderEnd = nil
            mode.fpPhase = "endDrive"
            local wp = waitWp(vehicle, cfg)
            ADDeliverJobs.log("%s : chargeur fini : fin de mission%s", nameOf(vehicle), wp ~= nil and " (va au point d'attente)" or "")
            if wp ~= nil then
                return DriveToDestinationTask:new(vehicle, wp)
            end
            mode.fpPhase = "end"
            return StopAndDisableADTask:new(vehicle)
        end
    end
    if phase == "dropDrive" and mode.fpDrop ~= nil then
        mode.fpPhase = "drop"
        mode.fpDrop.task = ADDetachToolTask:new(vehicle, mode.fpDrop.trailer)
        return mode.fpDrop.task
    end
    if phase == "drop" and mode.fpDrop ~= nil then
        local d = mode.fpDrop
        mode.fpDrop = nil
        if ADTrailerSwap ~= nil then
            ADTrailerSwap.release(vehicle)
        end
        local result = d.task ~= nil and d.task.result or "?"
        if result == "ok" then
            ADDeliverJobs.log("%s : remorque « %s » posée sur « %s »", nameOf(vehicle), ADTrailerHitch.label(d.trailer), tostring(d.place.marker.name))
            if sm.getFpTrailer ~= nil and sm:getFpTrailer() == d.trailer then
                sm:setFpTrailer(nil)
            end
        else
            ADDeliverJobs.log("%s : remorque pas posée (%s), attend avec", nameOf(vehicle), tostring(result))
            mode.fpNoDrop = true
        end
    end
    if phase == "waitDrive" then
        mode.fpPhase = "wait"
        mode.state = PickupAndDeliverMode.STATE_INIT
        return DeliverWaitTask:new(vehicle, mode.fpWaitWhy)
    end

    -- choisir
    mode.fpJob = nil
    -- remorque prise en Auto : attelée, la ligne Remorque revient en Auto (pas « à atteler au départ »)
    local autoTr = vehicle.ad.fpDeliverAutoTrailer
    if autoTr ~= nil and sm.getFpTrailer ~= nil and sm:getFpTrailer() == autoTr and autoTr.getAttacherVehicle ~= nil and autoTr:getAttacherVehicle() ~= nil then
        sm:setFpTrailer(nil)
        vehicle.ad.fpDeliverAutoTrailer = nil
        vehicle.ad.fpMassTriedFor = nil
    end
    local resumeLoad = sm.fpPickupPhase == "load" -- partie rechargée pendant un chargement (SavegameResume.lua)
    sm.fpPickupPhase = nil
    local entries = ADLevelWatch ~= nil and ADLevelWatch.scan() or {}
    if ADLevelWatch ~= nil then
        ADLevelWatch.entries = entries
    end
    local trailers = AutoDrive.getAllUnits(vehicle)
    local ft, share = ADDeliverJobs.loaded(trailers)
    if ft ~= nil and share > ADDeliverJobs.LOADED_SHARE and resumeLoad and share < 0.95 then
        local again = ADDeliverJobs.pick(vehicle, trailers, cfg, entries, ft)
        if again ~= nil and again.swap == nil then
            ADDeliverJobs.log("%s : partie rechargée pendant le chargement (%d %%), reprend le chargement", nameOf(vehicle), math.floor(share * 100))
            return ADDeliverJobs.startJob(mode, again)
        end
    end
    -- (30/11) un chargeur la remplit (godet vidé dedans depuis moins de 2 min, Tasks/LoaderTask.lua) : attend d'être pleine
    if ft ~= nil and share > ADDeliverJobs.LOADED_SHARE and share < 0.97 and ADLoaderJob ~= nil and ADLoaderJob.isServed ~= nil and ADLoaderJob.isServed(vehicle) then
        ADDeliverJobs.logOnce(vehicle, "served", "%s : un chargeur la remplit (%d %%), attend d'être pleine", nameOf(vehicle), math.floor(share * 100))
        mode.state = PickupAndDeliverMode.STATE_INIT
        mode.fpWaitWhy = "chargeur"
        mode.fpPhase = "wait"
        return DeliverWaitTask:new(vehicle, mode.fpWaitWhy)
    end
    if ft ~= nil and share > ADDeliverJobs.LOADED_SHARE then
        local job = ADDeliverJobs.pickLoaded(vehicle, ft, cfg, entries)
        -- (30/11) silo couloir pas vide et benne pas pleine : retourne se faire remplir (ne part pas à moitié pleine)
        if job ~= nil and ADDeliverSilo ~= nil and ADDeliverSilo.isWaitFillTask(job.task) and share < ADDeliverSilo.goShare(job.task) then
            local again = ADDeliverJobs.pick(vehicle, trailers, cfg, entries, ft)
            if again ~= nil and again.silo and again.task == job.task then
                ADDeliverJobs.log("%s : benne à %d %%, retourne au silo", nameOf(vehicle), math.floor(share * 100))
                return ADDeliverJobs.startJob(mode, again)
            end
        end
        if job ~= nil then
            mode.fpJob = job
            if job.key ~= nil then
                ADDeliverJobs.claims[vehicle] = job.key
            end
            mode.fpPhase = "load" -- déjà chargée : passe directement à la livraison
            return ADDeliverJobs.nextTask(mode)
        end
        ADDeliverJobs.logOnce(vehicle, "loaded", "%s : remorque chargée (%s) sans tâche pour ce produit", nameOf(vehicle), tostring(ft))
    end
    local job = ADDeliverJobs.pick(vehicle, trailers, cfg, entries)
    if job ~= nil then
        ADDeliverJobs.seen[vehicle] = nil
        if job.swap ~= nil then
            return ADDeliverJobs.startSwap(mode, job)
        end
        return ADDeliverJobs.startJob(mode, job)
    end

    -- rien à faire : remorque vide posée sur une place libre, puis attente
    mode.state = PickupAndDeliverMode.STATE_INIT
    mode.fpWaitWhy = "rien à faire"
    local drop = not mode.fpNoDrop and ADDeliverJobs.dropPlan(vehicle) or nil
    if drop ~= nil then
        mode.fpDrop = drop
        mode.fpPhase = "dropDrive"
        ADTrailerSwap.claim(vehicle, drop.place.marker.id, nil)
        ADDeliverJobs.log("%s : rien à faire, pose la remorque « %s » sur « %s »", nameOf(vehicle), ADTrailerHitch.label(drop.trailer), tostring(drop.place.marker.name))
        return DriveToDestinationTask:new(vehicle, drop.place.marker.id)
    end
    local wid = waitWp(vehicle, cfg)
    local wp = wid ~= nil and ADGraphManager:getWayPointById(wid) or nil
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    if wp ~= nil and dist(vx, vz, wp.x, wp.z) > ADDeliverJobs.AT_WAIT then
        mode.fpPhase = "waitDrive"
        ADDeliverJobs.log("%s : rien à faire, va attendre à %s", nameOf(vehicle), tostring(cfg.wait ~= "" and cfg.wait or "la destination de garage"))
        return DriveToDestinationTask:new(vehicle, wid)
    end
    if mode.fpPhase ~= "wait" then
        ADDeliverJobs.log("%s : rien à faire, attend sur place", nameOf(vehicle))
    end
    mode.fpPhase = "wait"
    return DeliverWaitTask:new(vehicle, mode.fpWaitWhy)
end
fpp.setProduct = setProduct -- [morceau]
