-- [morceau] Stay : attente, recul et place gardée. Suite de RootHarvesterLane.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADRootLane = nil end -- [morceau]
local fpp = FarmPilotParts.RootHarvesterLane -- [morceau]
local log, vehicleName, now, rootOf = fpp.log, fpp.vehicleName, fpp.now, fpp.rootOf -- [morceau]

-- true : la benne est retenue cette image
function ADRootLane.hold(vehicle, task, dt)
    local combine = task.combine
    local ad = vehicle.ad
    if ad == nil or ADRootArm == nil or combine == nil or combine.ad == nil or combine.ad.fpArm == nil then
        if ad ~= nil then
            ad.fpArmHold, ad.fpArmHoldHere = nil, nil
        end
        return false
    end
    local clear, why, stripOnly, holdHere = ADRootArm.clearFor(combine, vehicle)
    if holdHere then
        -- déjà sous le bras, qui monte pour elle (elle repart, ou une partie plus haute de l'attelage vient dessous)
        local t = now()
        if ad.fpArmHoldHere == nil or t < ad.fpArmHoldHere or t - ad.fpArmHoldHere > ADRootLane.HOLD_LOG_MS then
            log("%s : sous le bras de %s, qui monte : la benne attend sur place qu'il soit assez haut", vehicleName(vehicle), vehicleName(combine))
        end
        ad.fpArmHoldHere = t
        vehicle.ad.specialDrivingModule:stopVehicle()
        vehicle.ad.specialDrivingModule:update(dt)
        return true
    end
    local zone = ADRootLane.armZone(combine)
    if zone == nil then
        return false
    end
    local node = vehicle.components[1].node
    local nose = CombineUnloaderMode.getNoseAhead ~= nil and CombineUnloaderMode.getNoseAhead(vehicle) or ((vehicle.size ~= nil and vehicle.size.length or 6) / 2)
    local wx, wy, wz = localToWorld(node, 0, 0, nose)
    local lx, _, lz = AutoDrive.worldToLocal(combine, wx, wy, wz, zone.pipeRoot)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local hx, _, hz = AutoDrive.worldDirectionToLocal(combine, dx, 0, dz, zone.pipeRoot)
    local hl = math.sqrt(hx * hx + hz * hz)
    if hl < 0.01 then
        return false
    end
    hx, hz = hx / hl, hz / hl
    local chasing = FollowCombineTask ~= nil and task.followChasePoint ~= nil and task.state == FollowCombineTask.STATE_CHASING
    local backOff = false
    if clear and stripOnly then
        -- le bras ne dégage que la bande de la benne : dessous seulement dans l'axe de la voie ; en poursuite la
        -- benne recule pour y revenir, sur un trajet calculé elle attend avant le bras
        local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
        local lane = mode ~= nil and mode.combine == combine and ADRootLane.lane(mode) or nil
        if lane ~= nil then
            local rx, ry, rz = getWorldTranslation(node)
            local rootX = AutoDrive.worldToLocal(combine, rx, ry, rz, zone.pipeRoot)
            if math.abs(zone.side * rootX - (lane.L + lane.offset)) > ADRootLane.AXIS_GAP or hz < ADRootLane.AXIS_COS then
                clear, why, backOff = false, "le bras ne dégage que la bande de la benne et la benne n'est pas dans l'axe de sa voie", chasing
            end
        end
    end
    if clear then
        if ad.fpArmHold then
            ad.fpArmHold = nil
            log("%s : le bras de %s est en position, la benne repart", vehicleName(vehicle), vehicleName(combine))
        end
        return false
    end
    -- le bras n'est pas prêt : la benne va-t-elle s'engager dessous ?
    if task.STATE_REVERSING ~= nil and task.state == task.STATE_REVERSING then
        return false -- elle recule : elle s'éloigne du bras
    end
    local toArm = zone.side * lx
    if toArm < -zone.half or toArm > zone.tip + 6 then
        return false -- de l'autre côté de la machine, ou loin de sa voie
    end
    local gap = nil
    if hz > 0.3 and lz < zone.zMin then
        gap = zone.zMin - lz -- même sens que la machine, derrière le bras
    elseif hz < -0.3 and lz > zone.zMax then
        gap = lz - zone.zMax -- de face, devant le bras
    end
    if gap == nil or gap > ADRootLane.GATE_FAR then
        ad.fpArmHold = nil
        return false -- déjà sous le bras, de travers, ou loin
    end
    local speed = math.max(0, (vehicle.lastSpeedReal or 0) * 1000)
    local reach = ADRootLane.GATE_BEFORE + speed * ADRootLane.GATE_REACT + speed * speed / (2 * ADRootLane.GATE_BRAKE)
    if not ad.fpArmHold and gap > reach then
        return false
    end
    if backOff then
        local t = now()
        if ad.fpArmBackT == nil or t < ad.fpArmBackT or t - ad.fpArmBackT > ADRootLane.BACK_WAIT then
            ad.fpArmBackT = t
            local x, y, z = getWorldTranslation(node)
            task.reverseStartLocation = { x = x, y = y, z = z }
            task.state = FollowCombineTask.STATE_REVERSING
            log("%s : %s (%s) : la benne recule pour revenir dans l'axe", vehicleName(vehicle), tostring(why), vehicleName(combine))
            return false
        end
    end
    if not ad.fpArmHold then
        ad.fpArmHold = true
        log("%s : arrêt à %.1f m du bras de %s : %s", vehicleName(vehicle), gap, vehicleName(combine), tostring(why))
    end
    vehicle.ad.specialDrivingModule:stopVehicle()
    vehicle.ad.specialDrivingModule:update(dt)
    return true
end

-- true : la benne a été arrêtée cette image, sa tâche ne roule pas ; sinon sa place est relevée quand elle s'arrête
-- benne arrêtée par ses capteurs d'angles devant la machine qu'elle rejoint (partie trop près, tournée vers elle) :
-- au lieu d'attendre là, elle recule une fois (le recul de la tâche, qui donne de la place) et revient par sa voie
function ADRootLane.backOff(vehicle, task)
    local sense = FPCornerSense
    if sense == nil or sense.stopInfo == nil or FollowCombineTask == nil or task.state ~= FollowCombineTask.STATE_CHASING then
        return
    end
    local stopped, object, forwards, seconds = sense.stopInfo(vehicle)
    if not stopped or object == nil or not forwards or seconds < ADRootLane.STUCK_WAIT then
        return
    end
    local combine = task.combine
    if object ~= combine and (object.getRootVehicle == nil or object:getRootVehicle() ~= combine) then
        return
    end
    local ad = vehicle.ad
    if (ad.fpLaneBackN or 0) >= ADRootLane.STUCK_RETRY then
        if ad.fpLaneBackSaid ~= ad.fpLaneBackN then
            ad.fpLaneBackSaid = ad.fpLaneBackN
            log("%s : de nouveau arrêtée par ses capteurs d'angles devant %s, déjà reculé %d fois pour cette venue : elle attend",
                vehicleName(vehicle), vehicleName(combine), ad.fpLaneBackN)
        end
        return
    end
    ad.fpLaneBackN = (ad.fpLaneBackN or 0) + 1
    ad.fpLaneBackSaid = nil
    local vx, vy, vz = getWorldTranslation(vehicle.components[1].node)
    task.reverseStartLocation = { x = vx, y = vy, z = vz }
    task.state = FollowCombineTask.STATE_REVERSING
    log("%s : arrêtée par ses capteurs d'angles devant %s depuis %.0f s : la benne recule pour revenir par sa voie (%d/%d)",
        vehicleName(vehicle), vehicleName(combine), seconds, ad.fpLaneBackN, ADRootLane.STUCK_RETRY)
end

-- ------------------------------------------------------------------------------------------------------------
-- Benne à sa place, vidage à l'arrêt (EmptyHarvesterTask) : elle ne cherche plus le bras en avançant
-- ------------------------------------------------------------------------------------------------------------
-- Dès que rien ne tombait, la tâche faisait avancer la benne tout droit à 8 km/h, jusqu'à 30 m de la machine : un vidage
-- coupé la faisait sortir de sous le bras, puis du champ. Arracheuse et moissonneuse : elle avance seulement si le bout
-- du bras (de la goulotte) est encore devant la caisse à remplir (benne arrêtée trop court, remorque suivante), et en
-- Strict jamais si son nez sortirait du champ. Sinon elle attend sur place ; rien au bout de MAX_STUCK_TIME (60 s) : la
-- tâche recule et revient. Moissonneuse : la ligne de coupe borne toujours l'avance (CombineUnloaderModeCutLine.lua).
-- journal : arracheuse dans sa section, moissonneuse avec les autres lignes de la benne qui la suit
local function stopLog(combine, fmt, ...)
    if ADRootHarvester.isRoot(combine) then
        log(fmt, ...)
    else
        print(string.format("[AD-Poursuite] " .. fmt, ...))
    end
end

local function armWord(combine)
    return ADRootHarvester.isRoot(combine) and "du bras" or "de la goulotte"
end

-- où est le bout du bras le long de la caisse à remplir : part de sa longueur (0 arrière, 1 avant), longueur ; nil : inconnu
function ADRootLane.tipAlong(mode)
    local combine = mode ~= nil and mode.combine or nil
    if combine == nil or mode.targetFillNode == nil or not AutoDrive.isPipeOut(combine)
        or (ADRootHarvester.isRoot(combine) and not ADRootHarvester.isUnfolded(combine)) then
        return nil
    end
    local trailer = g_currentMission.nodeToObject[mode.targetFillNode]
    local tip = AutoDrive.getDischargeNode(combine)
    if trailer == nil or trailer.components == nil or trailer.components[1] == nil or tip == nil then
        return nil
    end
    local box = ADRootLane.box(trailer, mode.targetFillNode)
    local tx, ty, tz = getWorldTranslation(tip)
    local _, _, bz = worldToLocal(box.body, tx, ty, tz)
    local length = math.max(0.1, box.front - box.back)
    return (bz - box.back) / length, length
end

-- nez de la benne encore dans le champ ahead m plus loin
function ADRootLane.noseInField(vehicle, ahead)
    local nose = CombineUnloaderMode.getNoseAhead ~= nil and CombineUnloaderMode.getNoseAhead(vehicle) or ((vehicle.size ~= nil and vehicle.size.length or 6) / 2)
    local x, y, z = localToWorld(vehicle.components[1].node, 0, 0, nose + ahead)
    return AutoDrive.checkIsOnField(x, y, z) == true
end

-- true : la benne attend sur place cette image (rien ne tombe, elle allait avancer)
function ADRootLane.stay(task, dt)
    local vehicle, combine = task.vehicle, task.combine
    if vehicle == nil or vehicle.ad == nil or combine == nil or not ADRootHarvester.isEmptiedAtStop(combine) then
        return false
    end
    local mode = vehicle.ad.modes ~= nil and vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local t = now()
    local along, length = nil, nil
    if mode ~= nil and mode.combine == combine then
        if task.fpFillT == nil or t < task.fpFillT or t - task.fpFillT >= ADRootLane.POSE_REFRESH then
            -- remorque pleine : la suivante est à remplir, c'est sur elle que se lit la place
            task.fpFillT = t
            local unit, node, aim = AutoDrive.getNextFreeDischargeableUnit(vehicle)
            if unit ~= nil and node ~= nil and node ~= mode.targetFillNode then
                mode.targetFillUnit, mode.targetFillNode, mode.targetAutoAimTargetNode = unit, node, aim
            end
        end
        along, length = ADRootLane.tipAlong(mode)
    end
    local why = nil
    if along == nil then
        why = "place pas mesurée (bras ou goulotte repliés, ou caisse à remplir pas trouvée)"
    elseif along <= (task.fpCreep and ADRootLane.CREEP_TO or ADRootLane.CREEP_FROM) then
        why = string.format("le bout %s est au-dessus de la caisse ou déjà derrière", armWord(combine))
    elseif (along - 0.5) * length > ADRootLane.CREEP_MAX then
        why = string.format("bout %s à plus de %.0f m devant", armWord(combine), ADRootLane.CREEP_MAX)
    elseif AutoDrive.getSetting("restrictToField", vehicle) == "strict" and not ADRootLane.noseInField(vehicle, ADRootLane.CREEP_FIELD) then
        why = "bord du champ devant son nez, en Strict elle ne sort pas"
    end
    if why == nil then
        if not task.fpCreep then
            task.fpCreep = true
            stopLog(combine, "%s : arrêtée trop court le long de %s (bout %s %.1f m devant le milieu de la caisse) : elle avance jusque dessous",
                vehicleName(vehicle), vehicleName(combine), armWord(combine), (along - 0.5) * length)
        end
        return false
    end
    task.fpCreep = nil
    if task.fpStayT == nil or t < task.fpStayT or t - task.fpStayT >= ADRootLane.STAY_LOG_MS or task.fpStayWhy ~= why then
        task.fpStayT, task.fpStayWhy = t, why
        local level, capacity = AutoDrive.getObjectFillLevels(combine)
        local root = rootOf(combine)
        local out = AutoDrive.isPipeOut(combine)
        stopLog(combine, "%s : %s ne vide pas (%s, moteur %s, trémie %.0f %%, bout %s à %s de la caisse) : la benne ne bouge pas (%s)",
            vehicleName(vehicle), vehicleName(combine),
            ADRootHarvester.isRoot(combine) and (out and "bras sorti" or "bras replié") or (out and "goulotte sortie" or "goulotte repliée"),
            (root.getIsMotorStarted ~= nil and root:getIsMotorStarted()) and "en marche" or "coupé",
            (level or 0) / math.max(1, capacity or 1) * 100, armWord(combine), along ~= nil and string.format("%.0f %%", along * 100) or "?", why)
    end
    vehicle.ad.specialDrivingModule:stopVehicle()
    vehicle.ad.specialDrivingModule:update(dt)
    return true
end

-- appelé par EmptyHarvesterTask:update juste avant de faire avancer la benne (vidage à l'arrêt)
local baseStopAtCutLine = EmptyHarvesterTask.stopAtCutLine
function EmptyHarvesterTask:stopAtCutLine(dt)
    local ok, stays = FarmPilotCall(ADRootLane.stay, self, dt)
    if ok and stays == true then
        return true
    end
    return baseStopAtCutLine ~= nil and baseStopAtCutLine(self, dt) or false
end

-- vidage à l'arrêt : début et fin de chaque coulée au journal ; tant que ça coule, la benne n'est pas « bloquée » (sans
-- ça, un vidage de plus de 60 s la faisait reculer)
function ADRootLane.watchFlow(task)
    if EmptyHarvesterTask == nil or task.state ~= EmptyHarvesterTask.STATE_UNLOADING then
        task.fpFlow, task.fpFlowFill, task.fpFlowT = nil, nil, nil
        return
    end
    local combine = task.combine
    if combine.getDischargeState == nil or Dischargeable == nil then
        return
    end
    local flowing = combine:getDischargeState() ~= Dischargeable.DISCHARGE_STATE_OFF
    local t = now()
    local level, capacity = AutoDrive.getObjectFillLevels(combine)
    local fill = (level or 0) / math.max(1, capacity or 1) * 100
    -- ça vide vraiment : la trémie a baissé de FLOW_STEP. Une coulée hachée (rayon de vidage au bord de la caisse, vue
    -- le 23/12 : 150 coupures en 70 s, trémie toujours à 49 %) ne compte pas
    if task.fpFlowFill == nil or fill > task.fpFlowFill or task.fpFlowFill - fill >= ADRootLane.FLOW_STEP * 100 then
        if task.fpFlowFill ~= nil and fill < task.fpFlowFill then
            task.vehicle.ad.fpLaneOutN = nil
        end
        task.fpFlowFill, task.fpFlowT = fill, t
        if flowing and task.stuckTimer ~= nil then
            task.stuckTimer:timer(false)
        end
    end
    local f = task.fpFlow
    if f ~= nil and f.on == flowing then
        return
    end
    local quiet = false
    if f ~= nil and not flowing and t - f.t < ADRootLane.FLOW_CUT then
        -- coulée hachée : une ligne toutes les STAY_LOG_MS, avec où tombe le rayon de vidage
        quiet = true
        task.fpCuts = (task.fpCuts or 0) + 1
        if task.fpCutsT == nil or t < task.fpCutsT or t - task.fpCutsT >= ADRootLane.STAY_LOG_MS then
            local ad = task.vehicle.ad
            local mode = ad ~= nil and ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
            local info = mode ~= nil and mode.combine == combine and ADRootHarvester.isRoot(combine) and ADRootLane.placeInfo(mode) or nil
            stopLog(combine, "%s : coulée hachée sur %s : %d coupure(s) de moins de %.1f s depuis la dernière ligne, trémie %.0f %%%s",
                vehicleName(task.vehicle), vehicleName(combine), task.fpCuts, ADRootLane.FLOW_CUT / 1000, fill,
                info ~= nil and string.format(" ; bout du bras à %.0f cm dans la caisse, rayon de vidage à %.0f cm (caisse de %.2f m)", info.inside * 100, info.rayInside * 100, info.width) or "")
            task.fpCutsT, task.fpCuts = t, 0
        end
    elseif flowing and f ~= nil and task.fpCutsT ~= nil and t - f.t < ADRootLane.FLOW_NONE then
        quiet = true -- reprise d'une coulée hachée
    end
    if quiet then
        f = nil
    elseif flowing then
        stopLog(combine, "%s : vidage de %s commencé (trémie %.0f %%)", vehicleName(task.vehicle), vehicleName(combine), fill)
    elseif f ~= nil then
        stopLog(combine, "%s : vidage de %s arrêté après %.1f s (trémie %.0f %% -> %.0f %%)", vehicleName(task.vehicle), vehicleName(combine), (t - f.t) / 1000, f.fill, fill)
    end
    task.fpFlow = { on = flowing, t = t, fill = fill }
end

-- vidage à l'arrêt, plus rien ne tombe depuis FLOW_NONE et le bout du bras ou le rayon de vidage est hors de la caisse en
-- travers : attendre n'y changera rien, la benne recule (le recul de la tâche) et sera rappelée à la bonne place
function ADRootLane.replace(vehicle, task)
    local combine, ad = task.combine, vehicle.ad
    if EmptyHarvesterTask == nil or task.state ~= EmptyHarvesterTask.STATE_UNLOADING or task.fpFlowT == nil then
        return
    end
    local t = now()
    if t - task.fpFlowT < ADRootLane.FLOW_NONE or (vehicle.lastSpeedReal or 0) > ADRootLane.STOP_SPEED or (task.fpFlowFill or 0) <= 0.1 then
        return
    end
    local arm = combine.ad ~= nil and combine.ad.fpArm or nil
    if arm ~= nil and arm.root == rootOf(vehicle) and (arm.lowering or arm.rising) then
        return -- le bras n'a pas fini de se mettre en position
    end
    if (ad.fpLaneOutN or 0) >= ADRootLane.PLACE_RETRY then
        return
    end
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local info = mode ~= nil and mode.combine == combine and ADRootLane.placeInfo(mode) or nil
    if info == nil or not info.lane.box.ok or info.along < 0 or info.along > 1 then
        return
    end
    local ray = info.rayInside
    if ray >= ADRootLane.RAY_EDGE and ray <= info.width - ADRootLane.RAY_EDGE then
        return -- le rayon de vidage est dans la caisse : ce n'est pas la place en travers
    end
    ad.fpLaneOutN = (ad.fpLaneOutN or 0) + 1
    local x, y, z = getWorldTranslation(vehicle.components[1].node)
    task.reverseStartLocation = { x = x, y = y, z = z }
    task.state = EmptyHarvesterTask.STATE_REVERSING
    log("%s : plus rien ne tombe depuis %.0f s le long de %s (trémie %.0f %%), bout du bras à %.0f cm dans la caisse, rayon de vidage à %.0f cm : la benne recule et libère la place (%d/%d) ; elle est rappelée si la machine attend encore",
        vehicleName(vehicle), (t - task.fpFlowT) / 1000, vehicleName(combine), task.fpFlowFill, info.inside * 100, ray * 100, ad.fpLaneOutN, ADRootLane.PLACE_RETRY)
end

-- limité au champ : le bord de l'ensemble, décalé, passerait sur de la culture debout que le trajet d'avant évitait.
-- was -> now : un point du trajet avant et après ; ux, uz : vers où il est décalé
function ADRootLane.cropBeside(wasX, wasZ, nowX, nowZ, ux, uz)
    local half = ADRootLane.FIT_HALF
    return ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(nowX + ux * half, nowZ + uz * half)
        and not ADFieldPark.hasGrowingCrop(wasX + ux * half, wasZ + uz * half)
end

-- le même contrôle le long du trajet décalé ; shifted : points décalés, par numéro
function ADRootLane.cropOnShift(points, shifted, first, ux, uz)
    for i = first + 1, #points do
        local a, b = points[i - 1], points[i]
        local c, d = shifted[i - 1] or a, shifted[i]
        if d ~= nil then
            local n = math.max(1, math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2) / ADRootLane.FIT_LOOK))
            for k = 1, n do
                local f = k / n
                local x, z = c.x + (d.x - c.x) * f, c.z + (d.z - c.z) * f
                if ADRootLane.cropBeside(a.x + (b.x - a.x) * f, a.z + (b.z - a.z) * f, x, z, ux, uz) then
                    return x, z
                end
            end
        end
    end
    return nil
end

-- fin du trajet calculé remise sur la voie : décalage en travers de la machine, complet FIT_FLAT m avant la place, nul là
-- où est la benne. Sert quand le bras et l'attelage ont été mesurés après le calcul du trajet
function ADRootLane.fitPath(vehicle, task)
    local combine, ad = task.combine, vehicle.ad
    if EmptyHarvesterTask == nil or task.state ~= EmptyHarvesterTask.STATE_DRIVING or task.routeIsPartial
        or (combine.lastSpeedReal or 0) > ADRootLane.STOP_SPEED or ad.drivePathModule == nil or ad.drivePathModule.getWayPoints == nil then
        return
    end
    local arm = combine.ad ~= nil and combine.ad.fpArm or nil
    if arm == nil or arm.hAll == nil or arm.root ~= rootOf(vehicle) or arm.phase == "restore" then
        return -- bras pas encore réglé pour cette benne
    end
    if task.fpArriveHeld then
        return -- [FP benne-alignement-roule] fin du trajet déjà tenue sur la ligne (RootHarvesterLaneArrive.lua)
    end
    local t = now()
    if task.fpFitT ~= nil and t >= task.fpFitT and t - task.fpFitT < ADRootLane.POSE_REFRESH then
        return
    end
    task.fpFitT = t
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    if mode == nil or mode.combine ~= combine then
        return
    end
    mode.fpRootPose, mode.fpRootLane = nil, nil -- relue avec la mesure de l'attelage qui vient d'arriver
    local lane = ADRootLane.lane(mode)
    local points, index = ad.drivePathModule:getWayPoints()
    if lane == nil or points == nil or #points < 2 or index == nil then
        return
    end
    local last, before = points[#points], points[#points - 1]
    local base = AutoDrive.getPipeRoot(combine)
    local ex, ez = last.x - before.x, last.z - before.z
    local el = math.sqrt(ex * ex + ez * ez)
    local hx, _, hz = AutoDrive.worldDirectionToLocal(combine, ex, 0, ez, base)
    if el < 0.1 or hz / el < ADRootLane.FIT_COS then
        return
    end
    local lx = AutoDrive.worldToLocal(combine, last.x, last.y or 0, last.z, base)
    local at, want = lane.side * lx, lane.L + lane.offset
    local gap = want - at
    if math.abs(gap) < ADRootLane.FIT_GAP or math.abs(gap) > ADRootLane.FIT_MAX + (lane.back or 0) then -- [FP benne-bout-reel-du-bras] place du bout réel
        return
    end
    -- distance de chaque point à la place, le long du trajet
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local rest, toEnd = 0, {}
    for i = #points, index, -1 do
        local nextPoint = points[i + 1]
        if nextPoint ~= nil then
            rest = rest + math.sqrt((nextPoint.x - points[i].x) ^ 2 + (nextPoint.z - points[i].z) ^ 2)
        end
        toEnd[i] = rest
    end
    local first = points[index]
    if first == nil then
        return
    end
    local total = rest + math.sqrt((first.x - vx) ^ 2 + (first.z - vz) ^ 2)
    if total < ADRootLane.FIT_MIN then
        return
    end
    local dx, _, dz = AutoDrive.localDirectionToWorld(combine, lane.side * gap, 0, 0, base)
    -- [FP benne-alignement-roule] vers la machine : sur la voie bien plus tôt, la remorque a le temps de suivre
    local flat = ADRootLane.FIT_FLAT
    if gap < 0 and not task.fpFitNear then
        flat = math.max(flat, math.min(ADRootLane.FIT_FLAT_FAR, total * 0.55))
    end
    local fade = math.min(25, total - flat)
    -- « limité au champ » strict : le point décalé reste dans le champ, avec FIT_HALF m de plus du côté du décalage
    local strict = AutoDrive.getSetting("restrictToField", vehicle) == "strict"
    local sx, sz = dx / math.abs(gap) * ADRootLane.FIT_HALF, dz / math.abs(gap) * ADRootLane.FIT_HALF
    local shifted = {}
    for i = index, #points do
        local share = math.max(0, math.min(1, (flat + fade - toEnd[i]) / fade))
        if share > 0 then
            local moved = {} -- copie : le point d'origine peut servir ailleurs
            for key, value in pairs(points[i]) do
                moved[key] = value
            end
            moved.x, moved.z = moved.x + dx * share, moved.z + dz * share
            if strict and AutoDrive.checkIsOnField(points[i].x, points[i].y or 0, points[i].z) == true
                and AutoDrive.checkIsOnField(moved.x + sx, moved.y or 0, moved.z + sz) ~= true then
                if not task.fpFitEdge then
                    task.fpFitEdge = true
                    log("%s : bras de %s réglé pour elle : fin du trajet à décaler de %.0f cm %s, mais le point décalé (%.0f, %.0f) sortirait du champ : trajet laissé (limité au champ : strict)",
                        vehicleName(vehicle), vehicleName(combine), math.abs(gap) * 100, gap > 0 and "au large" or "vers la machine", moved.x, moved.z)
                end
                return
            end
            shifted[i] = moved
        end
    end
    if strict and flat > ADRootLane.FIT_FLAT then
        local cx, cz = ADRootLane.cropOnShift(points, shifted, index, dx / math.abs(gap), dz / math.abs(gap))
        if cx ~= nil then
            log("%s : le long de %s, trajet décalé %.0f m avant d'arriver : il passerait sur la culture en (%.0f, %.0f) : décalé seulement %.0f m avant",
                vehicleName(vehicle), vehicleName(combine), flat, cx, cz, ADRootLane.FIT_FLAT)
            task.fpFitNear, task.fpFitT = true, nil -- refait à l'image suivante, plus court
            return
        end
    end
    for i, moved in pairs(shifted) do
        points[i] = moved
    end
    log("%s : bras de %s réglé pour elle : la fin de son trajet passait à %.2f m de l'axe de la machine, la place est à %.2f m : trajet décalé de %.0f cm %s, %.0f m avant d'arriver",
        vehicleName(vehicle), vehicleName(combine), at, want, math.abs(gap) * 100, gap > 0 and "au large" or "vers la machine", total)
end

function ADRootLane.gate(vehicle, task, dt)
    local held = ADRootLane.hold(vehicle, task, dt)
    if vehicle.ad ~= nil and task.combine ~= nil and ADRootHarvester.isEmptiedAtStop(task.combine) then
        ADRootLane.watchFlow(task)
    end
    if not held and vehicle.ad ~= nil and task.combine ~= nil and ADRootHarvester.isRoot(task.combine) then
        ADRootLane.watchPlace(vehicle, task)
        ADRootLane.arriveStraight(vehicle, task)
        ADRootLane.backOff(vehicle, task)
        ADRootLane.fitPath(vehicle, task)
        ADRootLane.replace(vehicle, task)
    end
    return held
end

local baseTaskModuleUpdate = ADTaskModule.update
function ADTaskModule:update(dt)
    local task = self.activeTask
    if task ~= nil and task.update ~= nil and task.combine ~= nil and self.vehicle ~= nil then
        local ok, held = FarmPilotCall(ADRootLane.gate, self.vehicle, task, dt)
        if ok and held == true then
            return
        end
    end
    return baseTaskModuleUpdate(self, dt)
end
