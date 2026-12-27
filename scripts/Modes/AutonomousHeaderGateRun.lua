-- [morceau] Run : exécution à l'entrée du champ. Suite de AutonomousHeaderGate.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderGate -- [morceau]
local unit, groundY, routeLength, coords, world, poseOf = fpp.unit, fpp.groundY, fpp.routeLength, fpp.coords, fpp.world, fpp.poseOf -- [morceau]
local attachedTo, roadIndex = fpp.attachedTo, fpp.roadIndex -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Petits outils
-- ------------------------------------------------------------------------------------------------------------
local function nameOf(v)
    return ADHeaderFlow.vehicleName(v)
end

local function log(fmt, ...)
    ADHeaderFlow.log(fmt, ...)
end

local function label(o)
    return o ~= nil and ADAutonomousManager.toolLabel ~= nil and ADAutonomousManager.toolLabel(o) or "?"
end

-- ------------------------------------------------------------------------------------------------------------
-- Moissonneuse : elle part devant, se range en face de l'entrée, attend la barre
-- ------------------------------------------------------------------------------------------------------------
local function waitTrailer(mode, job)
    ADHeaderFlow.startWait(mode, "waitTrailer", function() return job.trailerReady or job.cancelled end)
end

-- au départ (au lieu d'attendre que la remorque soit partie devant) : true = la manœuvre est lancée
function ADHeaderFlow.gateStart(mode, job)
    local v = mode.vehicle
    local plan, why = ADHeaderFlow.gatePlan(job)
    if plan == nil then
        log("%s : pas de barre amenée devant elle en face de l'entrée (%s)", nameOf(v), tostring(why))
        return false
    end
    local marker = ADGraphManager:getMapMarkerById(job.fieldId)
    job.gate = plan
    job.gateReady = nil
    job.fieldSpot = { x = plan.entrance.x, z = plan.entrance.z } -- les autres endroits sont cherchés autour de l'entrée
    AutonomousMode.message(v, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerGate", nameOf(job.tractor))
    if plan.inPlace then
        job.gateReady = true
        log("%s : déjà en face de l'entrée du champ (%.0f, %.0f), le nez vers le champ : elle attend là, « %s » arrêtera la barre devant elle",
            nameOf(v), plan.x, plan.z, nameOf(job.tractor))
        waitTrailer(mode, job)
        return true
    end
    log("%s : la route passe devant l'entrée du champ (%.0f, %.0f), champ à %s : elle part devant, se range en face de l'entrée (à %.1f m de la route, marche arrière de %.1f m de rayon), « %s » arrêtera la barre devant elle%s",
        nameOf(v), plan.x, plan.z, plan.fieldLeft and "gauche" or "droite", plan.depth, plan.rho, nameOf(job.tractor),
        plan.offset > 0 and string.format(", décalé de %.1f m vers le champ", plan.offset) or "")
    mode.headerStage = "gateDrive"
    mode.gateCut = nil
    mode.gatePlaced = nil
    mode.driveToDestinationTask = DriveToDestinationTask:new(v, marker.id)
    if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_fetch", label(job.header)) end
    v.ad.taskModule:addTask(mode.driveToDestinationTask)
    return true
end

if ADHeaderFlow.startWaitLeave ~= nil then
    local baseWaitLeave = ADHeaderFlow.startWaitLeave
    function ADHeaderFlow.startWaitLeave(mode, job)
        if ADHeaderFlow.GATE and job ~= nil and job.phase == "deliver" and ADHeaderGateBackTask ~= nil and ADHeaderGateInTask ~= nil then
            local ok, started = FarmPilotCall(ADHeaderFlow.gateStart, mode, job)
            if not ok then
                log("ERREUR barre amenée devant la moissonneuse : %s", tostring(started))
                job.gate = nil
            elseif started then
                return
            end
        end
        return baseWaitLeave(mode, job)
    end
end

-- sa route est coupée sur la route devant l'entrée et prolongée tout droit jusqu'au départ de sa marche arrière ;
-- true ; false, raison
function ADHeaderFlow.gateCombineRoute(plan, wayPoints, current)
    local k, sigma = roadIndex(plan, wayPoints, current)
    if k == nil then
        return false, "sa route ne passe pas devant l'entrée"
    end
    local target = plan.rho + ADHeaderFlow.GATE_PAST
    local keep = nil
    for i = k, math.max(current or 1, 1) + 1, -1 do
        local a = coords(plan, wayPoints[i].x, wayPoints[i].z)
        if sigma * a <= target - 2 then
            keep = i
            break
        end
    end
    if keep == nil then
        return false, "déjà trop près de l'entrée"
    end
    for i = #wayPoints, keep + 1, -1 do
        wayPoints[i] = nil
    end
    local a0, q0 = coords(plan, wayPoints[keep].x, wayPoints[keep].z)
    local function add(s)
        local x, z = world(plan, sigma * s, q0)
        wayPoints[#wayPoints + 1] = { x = x, y = groundY(x, z), z = z, isPathFinderPoint = true }
    end
    local s = sigma * a0 + ADHeaderFlow.GATE_ROUTE_STEP
    while s < target - 2 do
        add(s)
        s = s + ADHeaderFlow.GATE_ROUTE_STEP
    end
    add(target)
    plan.sigma = sigma
    return true, sigma
end

-- à chaque image pendant qu'elle va à l'entrée : route connue = coupée devant l'entrée
function ADHeaderFlow.gateMonitor(mode, job, dt)
    local v = mode.vehicle
    local task = mode.driveToDestinationTask
    if task == nil or v.ad.taskModule:getActiveTask() ~= task then
        return
    end
    if job.cancelled then
        task:finished()
        return
    end
    if mode.gateCut or task.routeIsPartial or (task.state ~= nil and task.state ~= DriveToDestinationTask.STATE_DRIVING) then
        return
    end
    local dpm = v.ad.drivePathModule
    local wayPoints = dpm.wayPoints
    if wayPoints == nil or #wayPoints < 2 then
        return
    end
    mode.gateCut = true
    local plan = job.gate
    local current = dpm.getCurrentWayPointIndex ~= nil and dpm:getCurrentWayPointIndex() or 1
    local ok, done, why = false, false, "plus de barre amenée devant elle"
    if plan ~= nil then
        ok, done, why = FarmPilotCall(ADHeaderFlow.gateCombineRoute, plan, wayPoints, current)
    end
    if ok and done then
        mode.gatePlaced = true
        log("%s : s'arrêtera sur la route %.0f m après l'entrée du champ, puis se rangera en face d'elle en marche arrière", nameOf(v),
            plan.rho + ADHeaderFlow.GATE_PAST)
        return
    end
    log("%s : ne se range pas en face de l'entrée (%s), suit la remorque comme d'habitude", nameOf(v), tostring(ok and why or done))
    job.gate = nil
    job.gateReady = nil
    mode.headerStage = "follow"
    mode.followCut = nil
    mode.followHold = nil
end

if ADHeaderFlow.monitor ~= nil then
    local baseMonitor = ADHeaderFlow.monitor
    function ADHeaderFlow.monitor(mode, dt)
        local v = mode.vehicle
        local job = v.ad.fpHeaderJob
        if mode.headerStage == "gateDrive" and job ~= nil and job.combine == v then
            ADHeaderFlow.gateMonitor(mode, job, dt)
            return
        end
        return baseMonitor(mode, dt)
    end
end

local BACK_REASONS = { badStart = "pas dans l'axe de la route au départ", ground = "le sol n'est pas libre en face de l'entrée",
    blocked = "quelque chose derrière elle", timeout = "pas fini à temps", offGround = "un coin dans une culture", noReverse = "pas de marche arrière",
    badPose = "pas assez droite en face de l'entrée" }

if ADHeaderFlow.combineStage ~= nil then
    local baseCombineStage = ADHeaderFlow.combineStage
    function ADHeaderFlow.combineStage(mode, job, stage, result)
        local v = mode.vehicle
        if stage == "gateDrive" then
            mode.driveToDestinationTask = nil
            local placed = mode.gatePlaced
            mode.gatePlaced = nil
            mode.gateCut = nil
            if job.cancelled or v.ad.isStoppingWithError then
                local why = job.cancelled and "la remorque ne vient plus" or "pas de route vers le champ"
                job.cancelled = true
                log("%s : %s, arrêt", nameOf(v), why)
                ADHeaderFlow.stopHere(mode, "AD_autonomous_headerTimeout")
                return
            end
            local plan = job.gate
            if plan == nil or not placed or ADHeaderGateBackTask == nil then
                job.gate = nil
                log("%s : arrêtée avant l'entrée du champ, attend que la remorque soit en place", nameOf(v))
                waitTrailer(mode, job)
                return
            end
            job.gateArrived = true
            mode.headerStage = "gateBack"
            mode.headerTask = ADHeaderGateBackTask:new(v, plan, job)
            v.ad.taskModule:addTask(mode.headerTask)
            return
        end
        if stage == "gateBack" then
            local plan = job.gate
            if job.cancelled or v.ad.isStoppingWithError then
                job.cancelled = true
                ADHeaderFlow.stopHere(mode, "AD_autonomous_headerTimeout")
                return
            end
            if result == "ok" and plan ~= nil then
                local a, q, _, cosField = poseOf(plan, v)
                job.gateReady = true
                log("%s : en place en face de l'entrée du champ (à %.1f m de la route, %.1f m de son axe, à %.0f° de lui), attend la barre", nameOf(v), q, math.abs(a),
                    math.deg(math.acos(math.max(-1, math.min(1, cosField)))))
            else
                log("%s : pas en place en face de l'entrée (%s), attend là que la remorque soit en place", nameOf(v), tostring(BACK_REASONS[result] or result))
                job.gate = nil
                job.gateReady = nil
            end
            waitTrailer(mode, job)
            return
        end
        return baseCombineStage(mode, job, stage, result)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Tracteur : il part derrière la moissonneuse, attend avant l'entrée, arrête le cadre devant elle
-- ------------------------------------------------------------------------------------------------------------
-- la moissonneuse est devant lui sur la route (ou déjà à l'entrée)
local function combineAhead(job)
    local plan = job.gate
    if plan == nil or job.gateReady or job.gateArrived or job.cancelled then
        return true
    end
    local c = job.combine
    local cm = c.ad ~= nil and c.ad.modes ~= nil and c.ad.modes[AutoDrive.MODE_AUTONOMOUS] or nil
    if cm == nil or cm.headerStage ~= "gateDrive" then
        return true -- elle ne va plus à l'entrée : la suite habituelle
    end
    if not cm.gateCut then
        return false -- sa route n'est pas encore connue
    end
    local dpm = c.ad.drivePathModule
    local wayPoints = dpm ~= nil and dpm.wayPoints or nil
    if wayPoints == nil or #wayPoints < 2 then
        return false
    end
    local current = dpm.getCurrentWayPointIndex ~= nil and dpm:getCurrentWayPointIndex() or 1
    return routeLength(wayPoints, current) + ADHeaderFlow.GATE_LEAD <= plan.tractorLength
end

if ADHeaderFlow.tractorStart ~= nil then
    local baseTractorStart = ADHeaderFlow.tractorStart
    function ADHeaderFlow.tractorStart(mode, job)
        local t = mode.vehicle
        if ADHeaderFlow.GATE and job.gate ~= nil and job.phase == "deliver" and not job.cancelled and not job.gateGo
            and attachedTo(job.trailer, t) and not combineAhead(job) then
            local sm = t.ad.stateModule
            if not sm:isActive() then
                t:startAutoDrive()
                if not sm:isActive() then
                    return true
                end
            end
            mode:reset()
            log("%s : remorque attelée, attend que « %s » soit devant lui sur la route (elle se range en face de l'entrée avant qu'il arrive)", nameOf(t),
                nameOf(job.combine))
            ADHeaderFlow.startWait(mode, "gateLeave", function() return combineAhead(job) end)
            return true
        end
        return baseTractorStart(mode, job)
    end
end

-- sur la route réelle du tracteur : index du point où il attend avant l'entrée ; nil, raison
function ADHeaderFlow.gateTractorRoute(plan, wayPoints, current)
    local site, why = ADHeaderFlow.gateSite(wayPoints, current)
    if site == nil then
        return nil, why
    end
    if MathUtil.vector2Length(site.x - plan.x, site.z - plan.z) > 3 or site.rx * plan.rx + site.rz * plan.rz < 0.95 then
        return nil, "il n'arrive pas par le côté prévu"
    end
    for i = site.j, math.max(current or 1, 1) + 1, -1 do
        local a, q = coords(plan, wayPoints[i].x, wayPoints[i].z)
        if -a >= plan.hold then
            if math.abs(q) > ADHeaderFlow.GATE_ROAD_SIDE then
                return nil, "route pas droite avant l'entrée"
            end
            return i
        end
    end
    return nil, "déjà trop près de l'entrée"
end

if ADHeaderFlow.checkRouteStop ~= nil then
    local baseCheckRouteStop = ADHeaderFlow.checkRouteStop
    function ADHeaderFlow.checkRouteStop(mode, job)
        local plan = job.gate
        if plan == nil or mode.headerStopChecked or job.phase ~= "deliver" then
            return baseCheckRouteStop(mode, job)
        end
        local t = mode.vehicle
        local task = mode.driveToDestinationTask
        if task == nil or t.ad.taskModule:getActiveTask() ~= task or task.routeIsPartial
            or (task.state ~= nil and task.state ~= DriveToDestinationTask.STATE_DRIVING) then
            return
        end
        local dpm = t.ad.drivePathModule
        local wayPoints = dpm.wayPoints
        if wayPoints == nil or #wayPoints < 2 then
            return
        end
        local current = dpm.getCurrentWayPointIndex ~= nil and dpm:getCurrentWayPointIndex() or 1
        local ok, index, why = FarmPilotCall(ADHeaderFlow.gateTractorRoute, plan, wayPoints, current)
        if ok and index ~= nil then
            for k = #wayPoints, index + 1, -1 do
                wayPoints[k] = nil
            end
            mode.headerStopChecked = true
            mode.headerGate = plan
            local a = coords(plan, wayPoints[index].x, wayPoints[index].z)
            log("%s : la barre sera prise devant l'entrée du champ, par la moissonneuse rangée en face : il s'arrête %.0f m avant l'entrée tant qu'elle n'est pas en place",
                nameOf(t), -a)
            return
        end
        log("%s : pas de barre amenée devant la moissonneuse (%s), la suite habituelle", nameOf(t), tostring(ok and why or index))
        job.gate = nil
        return baseCheckRouteStop(mode, job)
    end
end

-- où le tracteur s'arrête : le cadre de la barre dans l'axe de la moissonneuse, là où elle est vraiment.
-- { cx, cz (moissonneuse), wx, wz (le long de la route, perpendiculaire à son axe), offset } ; nil, raison
function ADHeaderFlow.gateStop(plan, t, job)
    local combine, rig = job.combine, plan.rig
    local a, q, _, cosField, cx, cz, hx, hz = poseOf(plan, combine)
    if cosField < math.cos(math.rad(ADHeaderFlow.GATE_POSE_ANGLE)) then
        return nil, string.format("la moissonneuse est à %.0f° de l'axe de l'entrée", math.deg(math.acos(math.max(-1, math.min(1, cosField)))))
    end
    if math.abs(a) > ADHeaderFlow.GATE_PLACE_ALONG + 2 then
        return nil, string.format("la moissonneuse est à %.0f m de l'axe de l'entrée", math.abs(a))
    end
    local _, jointQ = coords(plan, cx + hx * rig.dj, cz + hz * rig.dj)
    if jointQ < rig.tw / 2 - plan.offset + ADHeaderFlow.GATE_PASS - 0.3 then
        return nil, string.format("le nez de la moissonneuse est trop près de la route (%.1f m de son axe)", jointQ)
    end
    if jointQ - plan.frameQ > ADHeaderFlow.GATE_GAP_MAX then
        return nil, string.format("la moissonneuse est trop loin de la route (%.0f m)", q)
    end
    -- place prévue du cadre : sur l'axe de la moissonneuse, à plan.frameQ de la route
    local toRoad = -(hx * plan.nx + hz * plan.nz)
    local g = (q - plan.frameQ) / toRoad
    local fx, fz = cx + hx * g, cz + hz * g
    local corridor, why = ADHeaderFlow.entryCorridor(t, job, job.header, fx, fz, hx, hz, 0, ADHeaderFlow.ENTRY_RANGE, 0, false)
    if corridor == nil then
        return nil, string.format("pas d'entrée directe dans l'axe de la moissonneuse (%s)", tostring(why))
    end
    local wx, wz = unit(plan.rx - (plan.rx * hx + plan.rz * hz) * hx, plan.rz - (plan.rx * hx + plan.rz * hz) * hz)
    if wx == nil then
        return nil, "axe de la moissonneuse inconnu"
    end
    return { cx = cx, cz = cz, wx = wx, wz = wz, offset = plan.offset, gap = jointQ - plan.frameQ }
end

-- au bout de sa route (arrêt avant l'entrée) : true = il attend la moissonneuse puis avance jusque devant elle
if ADHeaderFlow.startBackIn ~= nil then
    local baseStartBackIn = ADHeaderFlow.startBackIn
    function ADHeaderFlow.startBackIn(mode, job)
        local plan = mode.headerGate
        mode.headerGate = nil
        if plan == nil or job.phase ~= "deliver" or ADHeaderGateInTask == nil then
            return baseStartBackIn(mode, job)
        end
        local t = mode.vehicle
        mode.headerBackIn = nil
        mode.headerRoadBack = nil
        mode.headerStage = "gateIn"
        mode.headerTask = ADHeaderGateInTask:new(t, job, plan)
        t.ad.taskModule:addTask(mode.headerTask)
        AutonomousMode.message(t, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerGateIn", nameOf(job.combine))
        return true
    end
end

local IN_REASONS = { cancelled = "la moissonneuse n'est pas en place en face de l'entrée", blocked = "quelque chose devant lui", timeout = "pas fini à temps",
    noFrame = "cadre de la barre introuvable" }

-- le tracteur a fini (result : voir Tasks/HeaderGateTask.lua)
function ADHeaderFlow.gateInDone(mode, job, result)
    local t = mode.vehicle
    if t.ad.isStoppingWithError then
        job.cancelled = true
        job.gate = nil
        ADHeaderFlow.stopHere(mode, nil)
        return
    end
    if result == "ok" then
        local hitch = ADAutonomousManager.frontHitch(job.combine, job.header, true)
        local side, angle = 0, 0
        if hitch ~= nil then
            local x, _, z = getWorldTranslation(job.combine.components[1].node)
            local fx, _, fz = localDirectionToWorld(job.combine.components[1].node, 0, 0, 1)
            fx, fz = unit(fx, fz)
            side = math.abs((x - hitch.x) * hitch.dirZ - (z - hitch.z) * hitch.dirX)
            angle = fx ~= nil and math.deg(math.acos(math.max(-1, math.min(1, -(fx * hitch.dirX + fz * hitch.dirZ))))) or 0
        end
        job.gatePickup = true
        job.sideBlocked = nil
        log("%s : barre arrêtée devant la moissonneuse (cadre à %.1f m de son axe, à %.0f°), elle la prend droit devant", nameOf(t), side, angle)
        ADHeaderFlow.tractorWait(mode, job)
        return
    end
    job.gate = nil
    job.gatePickup = nil
    log("%s : barre pas amenée devant la moissonneuse (%s), la suite habituelle", nameOf(t), tostring(IN_REASONS[result] or result))
    if ADHeaderFlow.onArrival(mode, job) then
        return
    end
    ADHeaderFlow.tractorWait(mode, job)
end

if ADHeaderFlow.tractorStage ~= nil then
    local baseTractorStage = ADHeaderFlow.tractorStage
    function ADHeaderFlow.tractorStage(mode, job, stage, result)
        if stage == "gateLeave" then
            local t = mode.vehicle
            job.gateGo = true
            if job.cancelled then
                ADHeaderFlow.stopHere(mode, nil)
                return
            end
            if result ~= "ok" then
                log("%s : la moissonneuse n'est pas passée devant lui (%s), part quand même, la suite habituelle", nameOf(t), tostring(result))
                job.gate = nil
            end
            ADHeaderFlow.tractorStart(mode, job)
            return
        end
        if stage == "gateIn" then
            ADHeaderFlow.gateInDone(mode, job, result)
            return
        end
        return baseTractorStage(mode, job, stage, result)
    end
end

-- la remorque va ailleurs : plus de barre amenée devant la moissonneuse
if ADHeaderFlow.moveOn ~= nil then
    local baseMoveOn = ADHeaderFlow.moveOn
    function ADHeaderFlow.moveOn(mode, job, why, plain)
        job.gate = nil
        job.gatePickup = nil
        return baseMoveOn(mode, job, why, plain)
    end
end

if AutonomousMode ~= nil and AutonomousMode.reset ~= nil then
    local baseReset = AutonomousMode.reset
    function AutonomousMode:reset()
        baseReset(self)
        self.headerGate = nil
        self.gateCut = nil
        self.gatePlaced = nil
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Moissonneuse : la barre est devant elle
-- ------------------------------------------------------------------------------------------------------------
if ADFrontFlow ~= nil and ADFrontFlow.fetchRoutePoint ~= nil then
    -- pas de détour par le point du réseau « devant l'outil »
    local baseRoutePoint = ADFrontFlow.fetchRoutePoint
    function ADFrontFlow.fetchRoutePoint(vehicle, tool)
        local job = vehicle.ad ~= nil and vehicle.ad.fpHeaderJob or nil
        if job ~= nil and job.gatePickup and job.combine == vehicle and job.header == tool then
            return nil
        end
        return baseRoutePoint(vehicle, tool)
    end
end

if ADFrontFlow ~= nil and ADFrontFlow.afterFetch ~= nil then
    -- barre prise : la suite est l'entrée directe (petit recul, le tracteur dégage, tout droit dans le champ)
    local baseAfterFetch = ADFrontFlow.afterFetch
    function ADFrontFlow.afterFetch(mode, tool)
        local v = mode.vehicle
        local job = v.ad.fpHeaderJob
        if job ~= nil and job.combine == v and job.header == tool and (job.gate ~= nil or job.gatePickup) then
            if job.gatePickup then
                log("%s : « %s » attelée en face de l'entrée du champ", nameOf(v), label(tool))
            end
            job.gate = nil
            job.gatePickup = nil
            job.gateReady = nil
        end
        return baseAfterFetch(mode, tool)
    end
end
