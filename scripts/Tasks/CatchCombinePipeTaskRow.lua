-- [morceau] Row : rang suivant et place à côté du rang. Suite de CatchCombinePipeTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then CatchCombinePipeTask = nil end -- [morceau]
local fpp = FarmPilotParts.CatchCombinePipeTask -- [morceau]
local rowEnds, turnWaitName, turnWaitStrict = fpp.rowEnds, fpp.turnWaitName, fpp.turnWaitStrict -- [morceau]
CatchCombinePipeTask.TURN_WAIT_ROW = 60       -- m du rang suivant gardés libres
CatchCombinePipeTask.TURN_WAIT_REST = 20      -- m de rang en cours au moins pour partir avant le demi-tour
CatchCombinePipeTask.TURN_WAIT_CHECK = 1000   -- ms entre deux lectures du rang en cours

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

-- place prévue au début du rang d'après
function CatchCombinePipeTask.fpWaitsAhead(w)
    return w ~= nil and w.spot ~= nil and w.spot.from ~= nil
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
CatchCombinePipeTask.TURN_ROW_SHORT = 40     -- m de rang restant au plus : peut être trop court
CatchCombinePipeTask.TURN_ROW_PACE = 2.5     -- m/s : allure moyenne de la benne
CatchCombinePipeTask.TURN_ROOM = 25          -- m : benne plus près devant la machine qui tourne : elle recule
CatchCombinePipeTask.TURN_ROOM_BACK = 15     -- m de recul au plus
CatchCombinePipeTask.TURN_ROOM_LEAST = 2     -- m libres derrière au moins
CatchCombinePipeTask.TURN_ROOM_SPEED = 8     -- km/h
CatchCombinePipeTask.TURN_ROOM_TIME = 30000  -- ms au plus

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
