-- ============================================================================================================
-- FarmPilot : AutonomousHeaderAccess.lua
-- Mode Autonome, moissonneuse équipée seule : le trajet de la moissonneuse BARRE MONTÉE, de sa place devant la
-- remorque porte-barre jusqu'au départ du plan du champ, est calculé AVANT que la place de la remorque soit gardée,
-- puis roulé tel quel après l'attelage.
--
-- Règle (27/11, champ 80 : barre prise sur une place hors de la route, la moissonneuse est entrée tout droit dans
-- le champ à 60 m de l'entrée, le plan commençait à l'entrée de l'autre côté de la luzerne : « plan bloqué ». La
-- remorque peut être posée plus loin, mais le chemin d'accès pour démarrer le plan comme prévu doit être calculé
-- avant) :
-- - Vérification (accessCheck) : départ = la moissonneuse attelée à la barre posée sur la remorque à cette place,
--   reculée comme après l'attelage (profondeur de la barre + ADHeaderFlow.ENTRY_BACKOFF m) ; but = le point de
--   départ du plan et son cap (donné par l'appelant), à GOAL_DIST m et GOAL_ANGLE degrés près, en marche avant.
-- - Recherche : celle du créneau (Tasks/FetchFrontToolShunt.lua), marche avant et arrière, avec l'emprise de la
--   moissonneuse ET de sa barre relevée devant elle (envergure + HEADER_MARGIN m de chaque côté). Corps de la
--   machine : obstacles, eau, autre champ, culture refusés ; la culture du champ à récolter est permise à
--   CROP_NEAR m du but au plus (début du plan, la coupe commence là). Barre relevée : seuls les obstacles en hauteur
--   (arbres, bâtiments, clôtures hautes, véhicules) comptent, elle passe au-dessus des cultures et du bord du champ.
--   Le tracteur, la remorque et la barre (encore ailleurs) ne comptent pas.
-- - Calcul étalé : step(NODES_PER_FRAME) à chaque image, au plus MAX_NODES positions ; zone d'au plus BOX_MAX m.
-- - Trouvé : le trajet (points marche avant / marche arrière) est rendu à l'appelant, qui le range dans
--   job.accessPath. Après l'attelage, la moissonneuse recule comme d'habitude, attend que la remorque soit partie,
--   puis roule ce trajet jusqu'au départ du plan (ADHeaderAccessTask), à la place de l'entrée directe. Le travail
--   est lancé là.
-- - Arrêtée sur le trajet (passage occupé) plus de BLOCKED_TIME ms : le travail est lancé d'où elle est (la suite
--   habituelle du plan, journal).
-- - Journal (barre.xml) : départ et but de chaque vérification, résultat (longueur, mètres en arrière, changements
--   de sens, positions étudiées, cases lues) ou raison du refus ; départ et fin du trajet roulé.
-- - Réglage ON = false : comme avant.
--
-- Branché par : Modes/AutonomousHeaderYard.lua (choix de la place : accessCheck, job.accessPath) ;
-- Modes/AutonomousHeaderEntry.lua (startEntry et ADFrontFlow.afterFetch, enveloppés ici). Chargé par register.lua
-- après AutonomousHeaderEntry.lua.
-- ============================================================================================================

ADHeaderAccess = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADHeaderAccess.ON = true
ADHeaderAccess.HEADER_MARGIN = 0.3     -- m de chaque côté de la barre relevée
ADHeaderAccess.BODY_MARGIN = 0.3       -- m de chaque côté de la machine
ADHeaderAccess.CROP_NEAR = 12          -- m du départ du plan : la culture du champ à récolter y est permise sous la machine
ADHeaderAccess.GOAL_DIST = 1.5         -- m du départ du plan
ADHeaderAccess.GOAL_ANGLE = 15         -- ° du cap du départ du plan
ADHeaderAccess.BOX_MAX = 160           -- m de côté au plus pour la zone lue
ADHeaderAccess.BOX_MARGIN = 15         -- m autour du départ et du but
ADHeaderAccess.MAX_NODES = 25000       -- positions étudiées au plus
ADHeaderAccess.NODES_PER_FRAME = 80    -- conseil pour l'appelant (petits PC : environ 10 ms par image)
ADHeaderAccess.HIGH_Y = 2.0            -- m au-dessus du sol : centre de la boîte lue pour la barre relevée
ADHeaderAccess.HIGH_HALF_Y = 1.0       -- m
ADHeaderAccess.BLOCKED_TIME = 10000    -- ms à l'arrêt sur le trajet roulé
ADHeaderAccess.TIMEOUT = 240000        -- ms pour tout le trajet roulé
ADHeaderAccess.STILL_KMH = 0.5

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function log(fmt, ...)
    ADHeaderFlow.log(fmt, ...)
end

local function nameOf(v)
    return ADHeaderFlow.vehicleName ~= nil and ADHeaderFlow.vehicleName(v) or tostring(v)
end

local function groundY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return 0
    end
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

local function unit(x, z)
    local l = math.sqrt(x * x + z * z)
    if l < 0.001 then
        return nil
    end
    return x / l, z / l
end

-- dimensions : moissonneuse (avant, arrière, demi-largeur depuis son point suivi), barre (profondeur, envergure)
function ADHeaderAccess.dimensions(combine, header)
    local size = combine ~= nil and combine.size or nil
    local length = (size ~= nil and size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH or 11
    local width = (size ~= nil and size.width) or 4
    local offset = (size ~= nil and size.lengthOffset) or 0
    local depth, span = ADHeaderFlow.headerBox(header)
    return { front = length / 2 + offset, rear = length / 2 - offset, halfWidth = width / 2, depth = depth, span = span }
end

-- pose de la moissonneuse (x, z, cap h) attelée à la barre posée en pose, puis reculée de back m
function ADHeaderAccess.startFromPose(pose, dim, back)
    local dx, dz = unit(pose.dirX, pose.dirZ)
    if dx == nil then
        return nil
    end
    local k = dim.depth / 2 + dim.front + (back or 0)
    return { x = pose.x - dx * k, z = pose.z - dz * k, h = math.atan2(dz, dx) }
end

-- ------------------------------------------------------------------------------------------------------------
-- Cases refusées (dans le jeu)
-- ------------------------------------------------------------------------------------------------------------
local function overlap(yield, ignore, x, z, y, halfY)
    if yield == nil or yield.overlapHit == nil then
        return false
    end
    local before = yield.overlapIgnoreVehicle
    yield.overlapIgnoreVehicle = ignore
    local hit = yield:overlapHit(x, groundY(x, z) + y, z, 0, 0.5, halfY, 0.5)
    yield.overlapIgnoreVehicle = before
    return hit
end

local function makeRules(job, goal)
    local combine = job.combine
    local yield = combine ~= nil and combine.ad ~= nil and combine.ad.trafficYieldModule or nil
    -- le tracteur et ce qui y est attelé (remorque, barre) ne comptent pas : ils ne seront plus là
    local ignore = job.tractor
    local area = ADHeaderFlow.fieldArea ~= nil and ADHeaderFlow.fieldArea(job, combine) or nil
    local known = ADHeaderFlow.hasTargetField ~= nil and ADHeaderFlow.hasTargetField(job)
    local near2 = ADHeaderAccess.CROP_NEAR * ADHeaderAccess.CROP_NEAR
    local body = function(x, z)
        if overlap(yield, ignore, x, z, ADFrontShunt.OVERLAP_HEIGHT, ADFrontShunt.OVERLAP_HALF_Y) then
            return true
        end
        if ADHeaderFlow.isWater ~= nil and ADHeaderFlow.isWater(x, z, groundY(x, z)) then
            return true
        end
        if area ~= nil and not area(x, z) then
            return true
        end
        if ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z) then
            local dx, dz = x - goal.x, z - goal.z
            -- près du départ du plan : sa culture (champ à récolter, ou champ inconnu : le départ du plan y est)
            if not (dx * dx + dz * dz <= near2 and (not known or ADHeaderFlow.isTargetField(job, x, z))) then
                return true
            end
        end
        return false
    end
    local high = function(x, z)
        return overlap(yield, ignore, x, z, ADHeaderAccess.HIGH_Y, ADHeaderAccess.HIGH_HALF_Y)
    end
    return body, high
end

-- ------------------------------------------------------------------------------------------------------------
-- Vérification (fonction principale)
-- ------------------------------------------------------------------------------------------------------------
local Check = {}
Check.__index = Check

-- trajet de la moissonneuse barre montée, de la barre posée en pose jusqu'au départ du plan start {x, z, dirX, dirZ}.
-- Rend l'objet de calcul, ou nil et la raison. ctxOverride (bancs hors jeu) : remplace les règles du jeu.
function ADHeaderAccess.check(job, pose, start, ctxOverride)
    if not ADHeaderAccess.ON then
        return nil, "réglage éteint"
    end
    if job == nil or pose == nil or pose.dirX == nil or start == nil or start.dirX == nil then
        return nil, "place de la barre ou départ du plan inconnu"
    end
    local dim = (ctxOverride ~= nil and ctxOverride.dim) or ADHeaderAccess.dimensions(job.combine, job.header)
    local back = dim.depth + (ADHeaderFlow.ENTRY_BACKOFF or 2)
    local from = ADHeaderAccess.startFromPose(pose, dim, back)
    local gx, gz = unit(start.dirX, start.dirZ)
    if from == nil or gx == nil then
        return nil, "sens inconnu"
    end
    return ADHeaderAccess.checkFrom(job, from, { x = start.x, z = start.z, h = math.atan2(gz, gx) }, dim, ctxOverride)
end

-- même calcul depuis une position connue de la moissonneuse from {x, z, h} vers goal {x, z, h}
function ADHeaderAccess.checkFrom(job, from, goal, dim, ctxOverride)
    local combine = job.combine
    dim = dim or ADHeaderAccess.dimensions(combine, job.header)
    local body, high
    if ctxOverride ~= nil then
        body, high = ctxOverride.body, ctxOverride.high
    else
        body, high = makeRules(job, goal)
    end
    local radius = (ctxOverride ~= nil and ctxOverride.radius) or 6
    if ctxOverride == nil and AutoDrive ~= nil and AutoDrive.getDriverRadius ~= nil then
        local ok, r = pcall(AutoDrive.getDriverRadius, combine, true)
        if ok and type(r) == "number" and r > 0 then
            radius = r
        end
    end
    local ctx = {
        start = from, goal = goal, radius = radius,
        front = dim.front + dim.depth, rear = dim.rear, halfWidth = dim.halfWidth,
        parts = {
            { -dim.rear, dim.front, dim.halfWidth, false },
            { dim.front, dim.front + dim.depth, dim.span / 2 + ADHeaderAccess.HEADER_MARGIN - ADHeaderAccess.BODY_MARGIN, true },
        },
        margin = ADHeaderAccess.BODY_MARGIN,
        cellBlocked = body, cellBlockedHigh = high,
        boxMax = ADHeaderAccess.BOX_MAX, boxMargin = ADHeaderAccess.BOX_MARGIN,
        goalDist = ADHeaderAccess.GOAL_DIST, goalAngle = ADHeaderAccess.GOAL_ANGLE,
        maxNodes = ADHeaderAccess.MAX_NODES, trail = 0,
    }
    local o = setmetatable({ job = job, from = from, goal = goal, search = ADFrontShunt.newSearch(ctx) }, Check)
    if ctxOverride == nil then
        log("%s : trajet barre montée à vérifier : de (%.0f, %.0f) au départ du plan (%.0f, %.0f), barre %.1f m",
            nameOf(combine), from.x, from.z, goal.x, goal.z, dim.span)
    end
    return o
end

-- done, ok, res : done = false tant que c'est en cours ; puis ok = true et res = { points, length, back, switches },
-- ou ok = false et res = raison
function Check:step(budget)
    local s = self.search
    if not ADFrontShunt.step(s, budget or ADHeaderAccess.NODES_PER_FRAME) then
        return false
    end
    if s.path == nil or #s.path == 0 then
        local why = string.format("pas de trajet barre montée jusqu'au départ du plan (%s, %d positions, %d cases lues)",
            tostring(s.why), s.nodes, s.cellsRead or 0)
        if self.job ~= nil and self.job.combine ~= nil and ADHeaderFlow.log ~= nil then
            log("%s : %s", nameOf(self.job.combine), why)
        end
        return true, false, why
    end
    local length, switches, back = ADFrontShunt.summary(s.path)
    local points = {}
    for _, p in ipairs(s.path) do
        local wp = { x = p.x, y = groundY(p.x, p.z), z = p.z }
        if p.dir < 0 then
            wp.isReverse = true
        else
            wp.isForward = true
        end
        points[#points + 1] = wp
    end
    local res = { points = points, length = length, back = back, switches = switches, nodes = s.nodes, cells = s.cellsRead or 0,
        from = self.from, goal = self.goal }
    if self.job ~= nil and self.job.combine ~= nil and ADHeaderFlow.log ~= nil then
        log("%s : trajet barre montée trouvé : %.0f m dont %.0f m en marche arrière, %d changement(s) de sens (%d positions, %d cases lues)",
            nameOf(self.job.combine), length, back, switches, s.nodes, s.cellsRead or 0)
    end
    return true, true, res
end

-- nom demandé par l'appelant (choix de la place)
function ADHeaderFlow.accessCheck(job, pose, start)
    return ADHeaderAccess.check(job, pose, start)
end

-- ------------------------------------------------------------------------------------------------------------
-- Tâche : rouler le trajet gardé jusqu'au départ du plan
-- ------------------------------------------------------------------------------------------------------------
ADHeaderAccessTask = ADInheritsFrom(AbstractTask)
ADHeaderAccess.REPLAN_DIST = 2.0       -- m : plus loin du premier point gardé, le trajet est recalculé d'où elle est
ADHeaderAccess.REPLAN_ANGLE = 15       -- ° : idem pour le cap

function ADHeaderAccessTask:new(vehicle, job, path)
    local o = ADHeaderAccessTask:create()
    o.vehicle = vehicle
    o.job = job
    o.path = path
    o.result = nil
    return o
end

local function vehiclePose(v)
    local node = v.components[1].node
    local x, _, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    return { x = x, z = z, h = math.atan2(dz, dx) }
end

local function angleDiff(a, b)
    local d = (a - b) % (2 * math.pi)
    if d > math.pi then
        d = 2 * math.pi - d
    end
    return d
end

function ADHeaderAccessTask:setUp()
    self.timer = 0
    self.still = 0
    self.driving = false
    local here = vehiclePose(self.vehicle)
    local from = self.path.from
    local d = from ~= nil and math.sqrt((here.x - from.x) ^ 2 + (here.z - from.z) ^ 2) or 999
    local a = from ~= nil and math.deg(angleDiff(here.h, from.h)) or 999
    local name = nameOf(self.vehicle)
    if d <= ADHeaderAccess.REPLAN_DIST and a <= ADHeaderAccess.REPLAN_ANGLE then
        log("%s : trajet gardé roulé tel quel (départ à %.1f m et %.0f° de la position prévue)", name, d, a)
        self:drive(self.path.points)
        return
    end
    log("%s : départ à %.1f m et %.0f° de la position prévue, trajet recalculé d'ici jusqu'au départ du plan", name, d, a)
    self.check = ADHeaderAccess.checkFrom(self.job, here, self.path.goal)
end

function ADHeaderAccessTask:drive(points)
    self.driving = true
    self.timer = 0
    self.vehicle.ad.drivePathModule:setWayPoints(points)
end

function ADHeaderAccessTask:update(dt)
    self.timer = self.timer + dt
    if not self.driving then
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        local ok, done, good, res = FarmPilotCall(self.check.step, self.check, ADHeaderAccess.NODES_PER_FRAME)
        if not ok then
            log("ERREUR trajet jusqu'au départ du plan : %s", tostring(done))
            self:finish("blocked")
            return
        end
        if done then
            if good then
                self:drive(res.points)
            else
                -- le trajet gardé reste le meilleur qu'on ait : il est roulé depuis son premier point
                log("%s : recalcul sans trajet, le trajet gardé est roulé", nameOf(self.vehicle))
                self:drive(self.path.points)
            end
        end
        return
    end
    local dpm = self.vehicle.ad.drivePathModule
    if dpm:isTargetReached() then
        self:finish("ok")
        return
    end
    if self.timer > ADHeaderAccess.TIMEOUT then
        self:finish("timeout")
        return
    end
    local speed = math.abs(self.vehicle.lastSpeedReal or 0) * 3600
    if speed < ADHeaderAccess.STILL_KMH and self.timer > 3000 then
        self.still = self.still + dt
        if self.still > ADHeaderAccess.BLOCKED_TIME then
            self:finish("blocked")
            return
        end
    else
        self.still = 0
    end
    dpm:update(dt)
end

function ADHeaderAccessTask:finish(result)
    if self.result ~= nil then
        return
    end
    self.result = result
    log("%s : trajet jusqu'au départ du plan : %s", nameOf(self.vehicle),
        result == "ok" and "arrivée, le travail commence" or (result == "blocked" and "arrêtée en route, le travail est lancé d'ici" or "trop long, le travail est lancé d'ici"))
    local sdm = self.vehicle.ad.specialDrivingModule
    if sdm ~= nil then
        sdm:stopVehicle()
    end
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

function ADHeaderAccessTask:abort()
end

function ADHeaderAccessTask:getI18nInfo()
    return "$l10n_AD_task_autonomous_headerEntry;"
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchements : après l'attelage, le trajet gardé à la place de l'entrée directe
-- ------------------------------------------------------------------------------------------------------------
local function accessPathOf(job, v)
    if not ADHeaderAccess.ON or job == nil or job.combine ~= v then
        return nil
    end
    local path = job.accessPath
    if type(path) ~= "table" or type(path.points) ~= "table" or #path.points == 0 then
        return nil
    end
    return path
end

-- barre attelée : recul habituel (profondeur de la barre + ENTRY_BACKOFF), attente de la remorque, puis départ
if ADFrontFlow ~= nil and ADFrontFlow.afterFetch ~= nil and ADFrontBackOffTask ~= nil then
    local baseAfterFetch = ADFrontFlow.afterFetch
    function ADFrontFlow.afterFetch(mode, tool)
        local v = mode.vehicle
        local job = v.ad.fpHeaderJob
        local path = accessPathOf(job, v)
        if path ~= nil and job.header == tool and tool ~= nil and mode.fpQueue == nil and mode.fetchSide == "front" then
            mode.fetchSide = nil
            local back = ADHeaderFlow.headerBox(tool) + (ADHeaderFlow.ENTRY_BACKOFF or 2)
            log("%s : barre attelée, recule de %.0f m puis prendra le trajet calculé jusqu'au départ du plan (%.0f m)", nameOf(v), back, path.length or 0)
            job.entryShort = { tool = tool, back = back }
            mode.parkStage = "backoff"
            mode.parkThen = "restart"
            mode.backOffTask = ADFrontBackOffTask:new(v, back, false, tool)
            v.ad.taskModule:addTask(mode.backOffTask)
            return true
        end
        return baseAfterFetch(mode, tool)
    end
end

-- départ au champ après la barre prise : le trajet gardé, roulé jusqu'au départ du plan
if ADHeaderFlow.startEntry ~= nil then
    local baseStartEntry = ADHeaderFlow.startEntry
    function ADHeaderFlow.startEntry(mode, job)
        local v = mode.vehicle
        local path = accessPathOf(job, v)
        local sm = v.ad.stateModule
        if path == nil or ADHeaderFlow.attachedHeader(v) ~= job.header or sm:getFirstMarker() == nil then
            return baseStartEntry(mode, job)
        end
        job.accessPath = nil
        local x, _, z = getWorldTranslation(v.components[1].node)
        local p1 = path.points[1]
        log("%s : trajet calculé jusqu'au départ du plan : %.0f m dont %.0f m en marche arrière, départ à %.1f m du premier point",
            nameOf(v), path.length or 0, path.back or 0, math.sqrt((x - p1.x) ^ 2 + (z - p1.z) ^ 2))
        mode.destinationID = sm:getFirstMarker().id
        mode.headerEntry = true
        mode.driveToDestinationTask = ADHeaderAccessTask:new(v, job, path)
        v.ad.taskModule:addTask(mode.driveToDestinationTask)
        local ok, err = FarmPilotCall(ADAutonomousManager.startPrefetch)
        if not ok then
            log("ERREUR lecture des parcours : %s", tostring(err))
        end
        return true
    end
end
