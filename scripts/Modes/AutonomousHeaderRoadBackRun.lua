-- [morceau] Run : exécution du recul depuis la route. Suite de AutonomousHeaderRoadBack.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderRoadBack -- [morceau]
local unit, dist, groundY, headerDims, jointAhead = fpp.unit, fpp.dist, fpp.groundY, fpp.headerDims, fpp.jointAhead -- [morceau]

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

-- en route vers le champ, rien de dégagé près du bout : le recul jusqu'à la route d'abord, sinon la marche arrière
-- en biais dans l'entrée du champ ; true = route changée
local baseBackInTry = ADHeaderFlow.backInTry
function ADHeaderFlow.backInTry(mode, job, wayPoints, current)
    if ADHeaderFlow.ROADBACK and ADHeaderRoadBackTask ~= nil then
        local t = mode.vehicle
        local ok, plan, why = FarmPilotCall(ADHeaderFlow.roadBackPlan, t, job, wayPoints, current)
        if not ok then
            log("ERREUR recul de la remorque jusqu'à la route : %s", tostring(plan))
        elseif plan == nil then
            log("%s : pas de recul de la remorque jusqu'à la route (%s)", nameOf(t), tostring(why))
        else
            ADHeaderFlow.roadBackRoute(plan, wayPoints)
            mode.headerRoadBack = plan
            job.roadBack = plan -- la moissonneuse s'arrêtera en face du cadre (followStopIndex)
            job.fieldSpot = { x = plan.entrance.x, z = plan.entrance.z } -- les autres endroits sont cherchés autour de l'entrée
            log("%s : bout de la route encombré côté barre, la remorque sera reculée tout droit jusqu'à la route, la barre en travers du croisement (%.0f, %.0f) face à la moissonneuse ; arrêt %.0f m après le croisement, recul de %.0f m",
                nameOf(t), plan.x, plan.z, plan.stop, plan.back)
            return true
        end
    end
    if baseBackInTry ~= nil then
        return baseBackInTry(mode, job, wayPoints, current)
    end
    return false
end

-- au bout de sa route : true = le recul est lancé
local baseStartBackIn = ADHeaderFlow.startBackIn
function ADHeaderFlow.startBackIn(mode, job)
    local plan = mode.headerRoadBack
    mode.headerRoadBack = nil
    if plan == nil or job.phase ~= "deliver" or ADHeaderRoadBackTask == nil then
        return baseStartBackIn ~= nil and baseStartBackIn(mode, job) or false
    end
    local t = mode.vehicle
    mode.headerBackIn = nil
    job.roadBackPlan = plan
    mode.headerStage = "roadBack"
    mode.headerTask = ADHeaderRoadBackTask:new(t, job.trailer, plan, job)
    t.ad.taskModule:addTask(mode.headerTask)
    AutonomousMode.message(t, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerRoadBack")
    return true
end

local REASONS = { noTrailer = "pas de remorque à pousser", jackknife = "tracteur et remorque trop de travers",
    blocked = "quelque chose derrière la remorque", timeout = "pas fini à temps", badStart = "tracteur pas en place sur le chemin",
    offLane = "tracteur ou remorque dans la culture au bord du chemin" }

-- recul fini (result : voir Tasks/HeaderRoadBackTask.lua)
function ADHeaderFlow.roadBackDone(mode, job, result)
    local t = mode.vehicle
    local plan = job.roadBackPlan
    job.roadBackPlan = nil
    if t.ad.isStoppingWithError or plan == nil then
        job.cancelled = true
        job.roadBack = nil
        ADHeaderFlow.stopHere(mode, nil)
        return
    end
    local why = nil
    if result ~= "ok" then
        why = REASONS[result] or tostring(result)
    else
        local hitch = ADAutonomousManager.frontHitch(job.combine, job.header, true)
        if hitch == nil then
            why = "cadre de la barre introuvable"
        else
            local cosF = -(hitch.dirX * plan.rx + hitch.dirZ * plan.rz)
            local off = (hitch.x - plan.x) * plan.ux + (hitch.z - plan.z) * plan.uz
            local ok, sideWhy = true, nil
            if cosF < math.cos(math.rad(ADHeaderFlow.ROADBACK_FACE + 10)) then
                ok, sideWhy = false, string.format("cadre de la barre à %.0f° de la route", math.deg(math.acos(math.max(-1, math.min(1, cosF)))))
            else
                ok, sideWhy = ADHeaderFlow.roadSideFree(t, job, hitch, false)
                if not ok then
                    sideWhy = string.format("devant le cadre de la barre, sur la route : %s", tostring(sideWhy))
                end
            end
            if ok then
                job.roadPickup = { x = plan.x, z = plan.z, rx = plan.rx, rz = plan.rz, keep = plan.keep, roadId = plan.roadId }
                job.sideBlocked = nil
                log("%s : remorque reculée jusqu'à la route, cadre de la barre à %.1f m de son axe et à %.0f° ; la moissonneuse la prend par la route",
                    nameOf(t), math.abs(off), math.deg(math.acos(math.max(-1, math.min(1, cosF)))))
            else
                why = sideWhy
            end
        end
    end
    if why ~= nil then
        job.roadBack = nil
        log("%s : recul de la remorque jusqu'à la route pas réussi (%s)", nameOf(t), why)
        if result == "badStart" then
            -- rien n'a bougé : l'endroit est jugé comme d'habitude
            if ADHeaderFlow.onArrival(mode, job) then
                return
            end
        elseif ADHeaderFlow.moveOn(mode, job, "recul de la remorque jusqu'à la route pas réussi", true) then
            return
        end
    end
    ADHeaderFlow.tractorWait(mode, job)
end

local baseTractorStage = ADHeaderFlow.tractorStage
function ADHeaderFlow.tractorStage(mode, job, stage, result)
    if stage == "roadBack" then
        ADHeaderFlow.roadBackDone(mode, job, result)
        return
    end
    return baseTractorStage(mode, job, stage, result)
end

-- la remorque va ailleurs : plus de prise par la route
local baseMoveOn = ADHeaderFlow.moveOn
function ADHeaderFlow.moveOn(mode, job, why, plain)
    job.roadPickup = nil
    job.roadBack = nil
    return baseMoveOn(mode, job, why, plain)
end

if AutonomousMode ~= nil and AutonomousMode.reset ~= nil then
    local baseReset = AutonomousMode.reset
    function AutonomousMode:reset()
        baseReset(self)
        self.headerRoadBack = nil
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Moissonneuse : arrêt en face du cadre, approche tout droit, petit recul après l'attelage
-- ------------------------------------------------------------------------------------------------------------
-- pendant qu'elle suit la remorque : son arrêt est sur la route, en face du cadre (au lieu de l'arrêt habituel avant
-- le chemin du champ)
if ADHeaderFlow.followMonitor ~= nil and ADHeaderFlow.followStopIndex ~= nil then
    local followJob, followMode = nil, nil
    local baseFollowMonitor = ADHeaderFlow.followMonitor
    function ADHeaderFlow.followMonitor(mode, job, dt)
        local v = mode.vehicle
        local task = mode.driveToDestinationTask
        local pick = job.roadPickup
        -- (13/11) remorque en place sur la route pendant qu'elle roule encore : elle garde sa route jusqu'à son
        -- arrêt en face du cadre. Lâchée là, une route recalculée d'où elle est pouvait partir par une autre
        -- branche et arriver par l'autre bout de la route, côté rabatteur (essai du 13/11 21:44).
        if pick ~= nil and job.trailerReady and not job.cancelled and task ~= nil and v.ad.taskModule:getActiveTask() == task then
            if not task.fpRoadStop and not mode.followCut and not task.routeIsPartial
                and (task.state == nil or task.state == DriveToDestinationTask.STATE_DRIVING) then
                -- route pas encore coupée : elle l'est maintenant, à son arrêt en face du cadre
                local dpm = v.ad.drivePathModule
                local wayPoints = dpm.wayPoints
                if wayPoints ~= nil and #wayPoints >= 2 then
                    local current = dpm.getCurrentWayPointIndex ~= nil and dpm:getCurrentWayPointIndex() or 1
                    local k = ADHeaderFlow.roadBackCombineStop(pick, wayPoints, current)
                    if k ~= nil and k > current + 1 then
                        if ADHeaderFlow.noteRouteAhead ~= nil then ADHeaderFlow.noteRouteAhead(mode, wayPoints, k) end
                        for q = #wayPoints, k + 1, -1 do
                            wayPoints[q] = nil
                        end
                        mode.followCut = true
                        task.fpRoadStop = true
                        job.combineStop = { x = wayPoints[k].x, z = wayPoints[k].z }
                    end
                end
            end
            if task.fpRoadStop then
                if not task.fpRoadStopSaid then
                    task.fpRoadStopSaid = true
                    local x, _, z = getWorldTranslation(v.components[1].node)
                    log("%s : remorque en place sur la route, elle finit sa route jusqu'à son arrêt en face du cadre de la barre (encore %.0f m avant le croisement)",
                        nameOf(v), (pick.x - x) * pick.rx + (pick.z - z) * pick.rz)
                end
                return
            end
        end
        followJob, followMode = job, mode
        baseFollowMonitor(mode, job, dt)
        followJob, followMode = nil, nil
    end

    local baseStopIndex = ADHeaderFlow.followStopIndex
    function ADHeaderFlow.followStopIndex(wayPoints, current)
        local i, fromEnd, lane = baseStopIndex(wayPoints, current)
        local job = followJob
        local plan = job ~= nil and job.roadBack or nil
        if plan == nil then
            return i, fromEnd, lane
        end
        local k = ADHeaderFlow.roadBackCombineStop(plan, wayPoints, current)
        if k == nil then
            log("%s : sa route ne passe pas en face du cadre de la barre, arrêt habituel", nameOf(job.combine))
            return i, fromEnd, lane
        end
        local length = 0
        for q = k + 1, #wayPoints do
            length = length + dist(wayPoints[q], wayPoints[q - 1])
        end
        log("%s : la barre sera en travers du croisement, arrêt sur la route en face d'elle (%.0f m avant le croisement)", nameOf(job.combine),
            (plan.x - wayPoints[k].x) * plan.rx + (plan.z - wayPoints[k].z) * plan.rz)
        local task = followMode ~= nil and followMode.driveToDestinationTask or nil
        if task ~= nil then
            task.fpRoadStop = true -- sa route finit en face du cadre : gardée quand la remorque est en place (followMonitor)
        end
        return k, length, true
    end
end

-- venue de loin par le réseau (elle n'était pas arrêtée en face du cadre) : la route est lâchée à son arrêt, sur la
-- route, pas à DROP_HANDOVER m de la barre
if ADHeaderFlow.monitor ~= nil then
    local baseMonitor = ADHeaderFlow.monitor
    function ADHeaderFlow.monitor(mode, dt)
        local v = mode.vehicle
        local job = v.ad.fpHeaderJob
        local pick = job ~= nil and job.combine == v and job.roadPickup or nil
        if pick == nil or mode.headerStage ~= "toHeader" then
            return baseMonitor(mode, dt)
        end
        local task = mode.driveToDestinationTask
        if task == nil or v.ad.taskModule:getActiveTask() ~= task then
            return
        end
        local x, _, z = getWorldTranslation(v.components[1].node)
        local ox, oz = pick.x - x, pick.z - z
        local before = ox * pick.rx + oz * pick.rz
        local side = math.abs(ox * pick.rz - oz * pick.rx)
        if before > 0 and before <= pick.keep + ADHeaderFlow.ROADBACK_HANDOVER and side <= ADHeaderFlow.ROADBACK_ROAD_SIDE then
            log("%s : sur la route en face de la barre (%.0f m avant le croisement), on lâche la route", nameOf(v), before)
            task:finished()
            return
        end
        if math.abs(v.lastSpeedReal or 0) < 0.0003 and MathUtil.vector2Length(ox, oz) <= ADHeaderFlow.DROP_STUCK_RANGE then
            mode.dropStuck = (mode.dropStuck or 0) + dt
            if mode.dropStuck >= ADHeaderFlow.DROP_STUCK_TIME then
                log("%s : arrêtée près de la barre (%.0f m), on lâche la route", nameOf(v), MathUtil.vector2Length(ox, oz))
                task:finished()
            end
        else
            mode.dropStuck = 0
        end
    end
end

-- chemin tout prêt de la tâche d'attelage (FetchToolTask.lua : presetPath), quand elle n'est pas déjà dans l'axe du
-- cadre : en ligne droite jusque dans cet axe, puis tout droit jusque devant le cadre ; nil : la suite habituelle.
-- probe : seulement dire si cette approche existe d'où elle est (true), sans rien écrire dans le journal
function ADHeaderFlow.roadBackApproach(vehicle, job, hitch, probe)
    if hitch == nil or hitch.dirX == nil then
        return nil
    end
    local node = vehicle.components[1].node
    local x, _, z = getWorldTranslation(node)
    local fx, _, fz = localDirectionToWorld(node, 0, 0, 1)
    fx, fz = unit(fx, fz)
    local ox, oz = x - hitch.x, z - hitch.z
    local ahead = ox * hitch.dirX + oz * hitch.dirZ
    local side = math.abs(ox * hitch.dirZ - oz * hitch.dirX)
    local stopAt = jointAhead(vehicle, job.header) + ADHeaderFlow.ROADBACK_FINAL
    if fx == nil or ahead < stopAt + 1 or ahead > ADHeaderFlow.ROADBACK_APPROACH_MAX or side > ADHeaderFlow.ROADBACK_ROAD_SIDE
        or -(fx * hitch.dirX + fz * hitch.dirZ) < math.cos(math.rad(ADHeaderFlow.ROADBACK_APPROACH_ANGLE)) then
        if not probe then
            log("%s : pas en face du cadre de la barre (%.0f m devant, %.1f m de côté), approche habituelle", nameOf(vehicle), ahead, side)
        end
        return nil
    end
    local points = {}
    local function add(px, pz)
        points[#points + 1] = { x = px, y = groundY(px, pz), z = pz, isPathFinderPoint = true }
    end
    -- où elle rejoint l'axe du cadre : ROADBACK_END_STRAIGHT m avant le bout, plus près quand elle part de près ou
    -- de côté (la ligne qui l'y mène ne fait pas plus de ROADBACK_JOIN_ANGLE ° avec l'axe)
    local join = math.min(ahead - 1, stopAt + ADHeaderFlow.ROADBACK_END_STRAIGHT, ahead - side / math.tan(math.rad(ADHeaderFlow.ROADBACK_JOIN_ANGLE)))
    if join < stopAt + ADHeaderFlow.ROADBACK_END_STRAIGHT_MIN then
        if not probe then
            log("%s : trop près du cadre de la barre pour se mettre dans son axe (%.0f m devant, %.1f m de côté), approche habituelle", nameOf(vehicle), ahead - stopAt, side)
        end
        return nil
    end
    if probe then
        return true
    end
    add(x, z)
    local jx, jz = hitch.x + hitch.dirX * join, hitch.z + hitch.dirZ * join
    local count = math.max(1, math.ceil(MathUtil.vector2Length(jx - x, jz - z) / 2))
    for k = 1, count do
        add(x + (jx - x) * k / count, z + (jz - z) * k / count)
    end
    local d = join - 2
    while d > stopAt + 0.5 do
        add(hitch.x + hitch.dirX * d, hitch.z + hitch.dirZ * d)
        d = d - 2
    end
    add(hitch.x + hitch.dirX * stopAt, hitch.z + hitch.dirZ * stopAt)
    log("%s : barre sur la route à %.0f m devant, approche tout droit (%.1f m de côté à reprendre)", nameOf(vehicle), ahead - stopAt, side)
    return points
end

-- remorque en place alors que la moissonneuse n'est pas encore en face du cadre (retenue plus tôt derrière la
-- remorque, route lâchée avant son arrêt, route qui tourne, remorque un peu de travers) : elle finit sa route
-- jusqu'à son arrêt en face du cadre, où la route est lâchée (monitor) ; l'approche tout droit part de là. Sans ça
-- l'attelage chercherait un chemin d'où elle est.
-- (13/11) une route qui finit au point de route avant le croisement arrive-t-elle par la route d'où le cadre se voit ?
-- Ses derniers points, jusqu'à l'arrêt de la moissonneuse, sont avant le croisement et sur l'axe de la route. Une
-- route qui arrive par l'autre bout traverse le croisement, là où est la remorque.
function ADHeaderFlow.roadBackArrives(pick, route)
    local n = route ~= nil and #route or 0
    if n < 1 or route[n].id ~= pick.roadId then
        return false
    end
    local keepMin = pick.keep - ADHeaderFlow.ROADBACK_KEEP + ADHeaderFlow.ROADBACK_KEEP_MIN
    for k = n, 1, -1 do
        local ox, oz = pick.x - route[k].x, pick.z - route[k].z
        local before = ox * pick.rx + oz * pick.rz
        if before < 0 or math.abs(ox * pick.rz - oz * pick.rx) > ADHeaderFlow.ROADBACK_ROAD_SIDE then
            return false
        end
        if before >= keepMin then
            return true
        end
    end
    return true -- route courte : elle est déjà sur la route, avant le croisement
end

-- la route de la moissonneuse jusqu'à son arrêt en face du cadre, d'où elle est : true si elle arrive du bon côté.
-- Sinon les autres points de départ devant elle sont essayés (ceux d'AutoDrive, GraphManagerStart.lua) : le
-- premier dont la route arrive du bon côté, la plus courte, est noté comme départ de la route qui suit.
function ADHeaderFlow.roadBackRouteStart(v, pick)
    local route = ADGraphManager:getPathTo(v, pick.roadId)
    if ADHeaderFlow.roadBackArrives(pick, route) then
        return true
    end
    if ADGraphManager.matchingWayPoints == nil or ADGraphManager.setJoinedWayPoint == nil or ADGraphManager.pathFromTo == nil
        or v.ad.frontNode == nil or v.getWayPointIdsInRange == nil then
        return false
    end
    local x, _, z = getWorldTranslation(v.ad.frontNode)
    local dx, _, dz = localDirectionToWorld(v.ad.frontNode, 0, 0, 1)
    local range = ADGraphManager.START_RANGE_MAX or 20
    local ids = v:getWayPointIdsInRange(ADGraphManager.START_RANGE_MIN or 1, range)
    local best, bestCost = nil, math.huge
    local tries = 0
    for _, candidate in ipairs(ADGraphManager:matchingWayPoints({ x = x, z = z }, { x = dx, z = dz }, ids)) do
        if tries >= (ADGraphManager.START_MAX_TRIES or 12) then
            break
        end
        tries = tries + 1
        local out = ADGraphManager.getBestOutPoints ~= nil and ADGraphManager:getBestOutPoints(v, candidate.id) or nil
        local wp = ADGraphManager:pathFromTo(candidate.id, pick.roadId, out, v)
        if ADHeaderFlow.roadBackArrives(pick, wp) then
            local cost = MathUtil.vector2Length(wp[1].x - x, wp[1].z - z)
            for q = 2, #wp do
                cost = cost + dist(wp[q], wp[q - 1])
            end
            if cost < bestCost then
                best, bestCost = candidate.id, cost
            end
        end
    end
    if best == nil then
        return false
    end
    ADGraphManager.setJoinedWayPoint(v, best, range + 10, "le seul devant elle d'où la route arrive en face du cadre de la barre")
    return true
end

if ADHeaderFlow.goToHeader ~= nil then
    local baseGoToHeader = ADHeaderFlow.goToHeader
    function ADHeaderFlow.goToHeader(mode, header)
        local v = mode.vehicle
        local job = v.ad.fpHeaderJob
        local pick = job ~= nil and job.combine == v and job.header == header and job.roadPickup or nil
        local road = pick ~= nil and pick.roadId ~= nil and ADGraphManager:getWayPointById(pick.roadId) or nil
        if road ~= nil then
            local x, _, z = getWorldTranslation(v.components[1].node)
            local before = (pick.x - x) * pick.rx + (pick.z - z) * pick.rz
            if before > pick.keep + ADHeaderFlow.ROADBACK_HANDOVER
                and MathUtil.vector2Length(road.x - x, road.z - z) > (AutonomousMode.FETCH_NEAR_START or 3)
                and not ADHeaderFlow.roadBackApproach(v, job, ADAutonomousManager.frontHitch(v, header, true), true) then
                -- (13/11) la route repart du point qu'elle suivait, et son sens d'arrivée est contrôlé
                if ADHeaderFlow.resumeStart ~= nil then ADHeaderFlow.resumeStart(mode) end
                if not ADHeaderFlow.roadBackRouteStart(v, pick) then
                    log("%s : barre sur la route, mais d'où elle est aucune route ne l'amène en face de son cadre (elle arriverait par l'autre côté du croisement)", nameOf(v))
                    if (job.spotMoves or 0) < ADHeaderFlow.SPOT_MOVES then
                        job.trailerReady = false
                        job.moveRequested = true
                        job.fetchNoPath = true
                        log("%s : « %s » doit déplacer la remorque", nameOf(v), nameOf(job.tractor))
                        AutonomousMode.message(v, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerWaitTrailer", nameOf(job.tractor))
                        ADHeaderFlow.startWait(mode, "waitTrailer", function() return job.trailerReady or job.cancelled end)
                        return
                    end
                    return baseGoToHeader(mode, header)
                end
                log("%s : barre sur la route, pas encore en face de son cadre (%.0f m avant le croisement), finit sa route jusqu'à son arrêt en face de lui", nameOf(v), before)
                mode.headerStage = "toHeader"
                mode.headerGoal = header
                mode.dropStuck = 0
                mode.driveToDestinationTask = DriveToDestinationTask:new(v, pick.roadId)
                if ADDriveGoal ~= nil then ADDriveGoal.set(mode.driveToDestinationTask, "AD_fpGoal_fetch", label(header)) end
                v.ad.taskModule:addTask(mode.driveToDestinationTask)
                return
            end
        end
        return baseGoToHeader(mode, header)
    end
end

if AutonomousMode ~= nil and AutonomousMode.startFetchAttach ~= nil then
    local baseFetchAttach = AutonomousMode.startFetchAttach
    function AutonomousMode:startFetchAttach()
        baseFetchAttach(self)
        local v = self.vehicle
        local job = v.ad.fpHeaderJob
        local task = self.fetchTask
        if job ~= nil and job.roadPickup ~= nil and job.combine == v and task ~= nil and task.tool == job.header and task.presetPath == nil then
            task.presetPath = function(vehicle, hitch)
                return ADHeaderFlow.roadBackApproach(vehicle, job, hitch)
            end
        end
    end
end

if ADFrontFlow ~= nil and ADFrontFlow.fetchRoutePoint ~= nil then
    -- barre sur la route, la moissonneuse en face : pas de détour par le point du réseau « devant l'outil »
    local baseRoutePoint = ADFrontFlow.fetchRoutePoint
    function ADFrontFlow.fetchRoutePoint(vehicle, tool)
        local job = vehicle.ad ~= nil and vehicle.ad.fpHeaderJob or nil
        if job ~= nil and job.roadPickup ~= nil and job.combine == vehicle and job.header == tool then
            return nil
        end
        return baseRoutePoint(vehicle, tool)
    end
end

if ADFrontFlow ~= nil and ADFrontFlow.afterFetch ~= nil and ADFrontBackOffTask ~= nil then
    -- barre prise sur la route : petit recul (la longue sortie en marche arrière remonterait la route avec la barre),
    -- puis le tracteur dégage par le chemin et elle va au champ par le réseau
    local baseAfterFetch = ADFrontFlow.afterFetch
    function ADFrontFlow.afterFetch(mode, tool)
        local v = mode.vehicle
        local job = v.ad.fpHeaderJob
        if job ~= nil and job.roadPickup ~= nil and job.combine == v and job.header == tool and tool ~= nil and mode.fpQueue == nil
            and mode.fetchSide == "front" then
            mode.fetchSide = nil
            job.roadPickup = nil
            job.roadBack = nil
            local back = headerDims(tool) + ADHeaderFlow.ROADBACK_EXIT_MARGIN
            log("%s : « %s » attelée sur la route, recule de %.0f m pour laisser repartir la remorque, puis va au champ par le chemin", nameOf(v), label(tool), back)
            mode.parkStage = "backoff"
            mode.parkThen = "restart"
            mode.backOffTask = ADFrontBackOffTask:new(v, back, false, tool)
            v.ad.taskModule:addTask(mode.backOffTask)
            return true
        end
        return baseAfterFetch(mode, tool)
    end
end
