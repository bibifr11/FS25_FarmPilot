-- ============================================================================================================
-- FarmPilot : FetchFrontMassShunt.lua
-- Petite manœuvre avant / arrière pour se mettre en face d'une masse rangée dans une zone des masses.
--
-- Pourquoi (28/12, « Ma$se 2 », journal de 11h49) : la route de la zone s'arrête à une dizaine de mètres des masses,
-- le tracteur déjà tourné vers elles mais de travers. La place habituelle en face de l'outil (longueur + 12 m, plus
-- l'élan) est alors derrière lui, et la recherche de chemin ne fait que de la marche avant : grande boucle de 45 m.
--
-- Règle :
-- - Quand : masse d'une zone, tracteur sans rien d'attelé, avant la recherche de chemin habituelle. Au plus TRIES
--   fois par attelage. Tracteur articulé ou conduit à l'envers : comme avant.
-- - Comment : la recherche du créneau (Tasks/FetchFrontToolShunt.lua), pour l'essieu arrière du tracteur. But : dans
--   l'axe de la masse, le nez vers elle, à GAP_MIN à GAP_MAX m entre les deux attelages.
-- - Trajet suivi ici, sens par sens, à SPEED km/h, arrêt complet à chaque changement de sens.
-- - Obstacle : toute la place du tracteur est relue CHECK_AHEAD m devant lui sur le trajet, plus la bande juste au
--   bout du tracteur dans le sens de la marche (stripFree) et le capteur arrière en reculant. Occupée : arrêt ; plus de
--   BLOCKED_TIME ms : nouveau calcul. Rien n'est supposé libre derrière le tracteur (trail = 0).
-- - Fenêtre : avance, recule, ou attend que le passage se libère (getI18nInfo).
-- - Au bout : la marche avant habituelle vers la masse (STATE_STOPPING puis STATE_REVERSE). Pas assez droit :
--   nouveau calcul.
-- - Rien trouvé, ou plus de MAX_LENGTH m : recherche de chemin habituelle (la boucle).
-- - Réglage ON = false : comme avant.
--
-- Branché par : Tasks/FetchToolTask.lua (STATE_PLAN : start ; STATE_MASS_SHUNT : update).
-- ============================================================================================================

ADMassShunt = {}

ADMassShunt.ON = true
ADMassShunt.TRIES = 2                       -- manœuvres calculées au plus par attelage
ADMassShunt.GAP_MIN = 5                     -- m entre les deux attelages, au bout de la manœuvre
ADMassShunt.GAP_MAX = 11
ADMassShunt.GOAL_SIDE = 0.6                 -- m de l'axe de la masse
ADMassShunt.GOAL_ANGLE = 6                  -- ° de l'axe de la masse
ADMassShunt.MIN_SEGMENT = 4                 -- m au moins entre deux changements de sens
ADMassShunt.FINAL_FORWARD = 2               -- m de marche avant au moins pour finir
ADMassShunt.MAX_NODES = 20000               -- positions étudiées au plus
ADMassShunt.MAX_LENGTH = 35                 -- m de manœuvre au plus
ADMassShunt.SPEED = 4                       -- km/h
ADMassShunt.LOOK = 2.5                      -- m : point visé en avance sur le trajet
ADMassShunt.END_MARGIN = 0.2                -- m avant le bout d'un morceau : arrêt
ADMassShunt.CHECK_AHEAD = 3                 -- m contrôlés devant (ou derrière) le tracteur sur le trajet
ADMassShunt.STRIP = 0.55                    -- m du bout du tracteur au milieu de la bande lue
ADMassShunt.START_NEAR = 2                  -- m du départ : bande lue aussi pendant le calcul
ADMassShunt.CHECK_MS = 300                  -- ms entre deux contrôles
ADMassShunt.BLOCKED_TIME = 10000            -- ms arrêté par un obstacle
ADMassShunt.TIMEOUT = 90000                 -- ms pour toute la manœuvre
ADMassShunt.OFF_PATH = 1.2                  -- m d'écart au trajet : nouveau calcul
ADMassShunt.END_LATERAL = 1.0               -- m d'écart à l'axe de la masse accepté au bout
ADMassShunt.END_ANGLE = 12                  -- ° d'écart accepté au bout

local function log(fmt, ...)
    ADAutonomousManager.log(fmt, ...)
end

local function nameOf(v)
    return tostring(v.ad.stateModule:getName())
end

-- essieu arrière (point suivi) : position et cap
local function poseOf(v, node)
    local x, y, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(v.components[1].node, 0, 0, 1)
    return x, z, math.atan2(dz, dx), y
end

function ADMassShunt.allowed(task)
    local v = task.vehicle
    if not ADMassShunt.ON or task.side ~= "front" or (task.massTries or 0) >= ADMassShunt.TRIES then
        return false
    end
    if ADFrontShunt == nil or ADMassZone == nil or not ADAutonomousManager.isMass(task.tool) or ADMassZone.zoneOf(task.tool) == nil then
        return false
    end
    if v.getAttachedImplements ~= nil and #v:getAttachedImplements() > 0 then
        return false
    end
    return v.spec_articulatedAxis == nil or v.spec_articulatedAxis.componentJoint == nil
end

-- écart du tracteur (essieu en x, z, cap h) à la masse : m le long de son axe entre les deux attelages, m de côté, rad
function ADMassShunt.offset(m, x, z, h)
    local hitch = m.hitch
    local ox, oz = x - hitch.x, z - hitch.z
    local cosA = -(math.cos(h) * hitch.dirX + math.sin(h) * hitch.dirZ)
    return ox * hitch.dirX + oz * hitch.dirZ - m.jointAhead, math.abs(ox * hitch.dirZ - oz * hitch.dirX), math.acos(math.max(-1, math.min(1, cosA)))
end

-- bande d'environ 1 m juste au bout du tracteur (essieu en x, z, cap h) dans le sens dir : libre ? Les cases sous le
-- tracteur au départ sont permises au calcul : un mur collé à lui tombe dedans et ne serait pas vu sans cette lecture.
function ADMassShunt.stripFree(m, x, z, h, dir)
    local ctx = m.ctx
    local a = dir > 0 and ctx.front + ADMassShunt.STRIP or -ctx.rear - ADMassShunt.STRIP
    local c, s = math.cos(h), math.sin(h)
    local half = math.max(0, ctx.halfWidth - 0.5)
    for i = -1, 1 do
        local b = i * half
        if ctx.cellBlocked(x + a * c - b * s, z + a * s + b * c) then
            return false
        end
    end
    return true
end

local function begin(task, hitch)
    local v = task.vehicle
    if AutoDrive.isReverseDriving ~= nil and AutoDrive.isReverseDriving(v) then
        return false
    end
    local joint = task:getJoints()
    local node = v.ad.specialDrivingModule:getReverseNode()
    if joint == nil or node == nil then
        return false
    end
    local x, z, h = poseOf(v, node)
    local c, s = math.cos(h), math.sin(h)
    local bx, _, bz = getWorldTranslation(v.components[1].node)
    local base = (bx - x) * c + (bz - z) * s   -- m du milieu du tracteur devant l'essieu
    local size = v.size or {}
    local length, offset = size.length or 6, size.lengthOffset or 0
    local radius = 6
    if AutoDrive.getDriverRadius ~= nil then
        local r = AutoDrive.getDriverRadius(v, true)
        if type(r) == "number" and r > 0 then
            radius = r
        end
    end
    local m = {
        hitch = hitch, node = node, radius = radius,
        jointAhead = (joint.x - x) * c + (joint.z - z) * s,
        ctx = {
            start = { x = x, z = z, h = h },
            radius = radius,
            front = base + offset + length / 2,
            rear = length / 2 - base - offset,
            halfWidth = (size.width or 3) / 2,
            cellBlocked = ADFrontShunt.makeCellBlocked(task),
            trail = 0, -- derrière le tracteur : contrôlé, jamais supposé libre
            minSegment = ADMassShunt.MIN_SEGMENT,
            finalForward = ADMassShunt.FINAL_FORWARD,
            maxNodes = ADMassShunt.MAX_NODES,
        },
    }
    local mid = (ADMassShunt.GAP_MIN + ADMassShunt.GAP_MAX) / 2 + m.jointAhead
    m.ctx.goal = { x = hitch.x + hitch.dirX * mid, z = hitch.z + hitch.dirZ * mid, h = math.atan2(-hitch.dirZ, -hitch.dirX) }
    local maxAngle = math.rad(ADMassShunt.GOAL_ANGLE)
    m.ctx.goalOk = function(px, pz, ph)
        local gap, side, angle = ADMassShunt.offset(m, px, pz, ph)
        return gap >= ADMassShunt.GAP_MIN and gap <= ADMassShunt.GAP_MAX and side <= ADMassShunt.GOAL_SIDE and angle <= maxAngle
    end
    m.ctx.remaining = function(px, pz, ph)
        local gap, side, angle = ADMassShunt.offset(m, px, pz, ph)
        local along = math.max(0, ADMassShunt.GAP_MIN - gap, gap - ADMassShunt.GAP_MAX)
        return math.max(math.sqrt(along * along + side * side), angle * radius)
    end
    local seen = {}
    m.ctx.stepOk = function(px, pz, ph, dir)
        if (px - x) ^ 2 + (pz - z) ^ 2 > ADMassShunt.START_NEAR ^ 2 then
            return true
        end
        local key = string.format("%.1f %.1f %.2f %d", px, pz, ph, dir)
        if seen[key] == nil then
            seen[key] = ADMassShunt.stripFree(m, px, pz, ph, dir)
        end
        return seen[key]
    end
    m.search = ADFrontShunt.newSearch(m.ctx)
    task.massShunt = m
    return true
end

-- calcul commencé : true
function ADMassShunt.start(task, hitch)
    if not ADMassShunt.allowed(task) then
        return false
    end
    task.massTries = (task.massTries or 0) + 1
    local ok, started = FarmPilotCall(begin, task, hitch)
    if not ok or not started then
        task.massShunt = nil
        return false
    end
    log("%s : petite manœuvre vers « %s », calcul (%d/%d)", nameOf(task.vehicle), ADAutonomousManager.toolLabel(task.tool), task.massTries, ADMassShunt.TRIES)
    task:setState(ADFetchToolTask.STATE_MASS_SHUNT)
    return true
end

-- fin sans succès : retry = nouveau calcul d'ici s'il reste un essai, sinon la recherche de chemin habituelle
local function giveUp(task, why, retry)
    task.massShunt = nil
    if not retry then
        task.massTries = ADMassShunt.TRIES
    end
    log("%s : petite manœuvre arrêtée (%s), %s", nameOf(task.vehicle), why,
        task.massTries < ADMassShunt.TRIES and "nouveau calcul d'ici" or "recherche de chemin habituelle")
    task:setState(ADFetchToolTask.STATE_PLAN)
end

-- trajet trouvé -> morceaux d'un seul sens : { dir, poses, length, s }
function ADMassShunt.segments(start, path)
    local list, last = {}, start
    for _, p in ipairs(path) do
        local seg = list[#list]
        if seg == nil or seg.dir ~= p.dir then
            seg = { dir = p.dir, poses = { { x = last.x, z = last.z, h = last.h, s = 0 } }, length = 0, s = 0 }
            list[#list + 1] = seg
        end
        local q = seg.poses[#seg.poses]
        seg.length = seg.length + math.sqrt((p.x - q.x) ^ 2 + (p.z - q.z) ^ 2)
        seg.poses[#seg.poses + 1] = { x = p.x, z = p.z, h = p.h, s = seg.length }
        last = p
    end
    return list
end

-- point du morceau à s m de son début (prolongé tout droit après le bout)
function ADMassShunt.pointAt(seg, s)
    local poses = seg.poses
    local e = poses[#poses]
    if s >= seg.length then
        local over = (s - seg.length) * seg.dir
        return e.x + over * math.cos(e.h), e.z + over * math.sin(e.h), e.h
    end
    for i = 2, #poses do
        local a, b = poses[i - 1], poses[i]
        if s <= b.s then
            local t = math.max(0, (s - a.s) / math.max(0.001, b.s - a.s))
            return a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t, b.h
        end
    end
    return e.x, e.z, e.h
end

-- avance le long du morceau (jamais en arrière) ; renvoie l'écart au trajet
function ADMassShunt.project(seg, x, z)
    local best, at = math.huge, seg.s
    local s = seg.s
    while s <= math.min(seg.s + 1.5, seg.length + 0.5) do
        local px, pz = ADMassShunt.pointAt(seg, s)
        local d = (px - x) ^ 2 + (pz - z) ^ 2
        if d < best then
            best, at = d, s
        end
        s = s + 0.05
    end
    seg.s = at
    return math.sqrt(best)
end

-- part du braquage maxi (-1 à 1, + vers la gauche du tracteur, axe x du jeu) pour rejoindre (x, z) vu de l'essieu
function ADMassShunt.steer(px, pz, h, x, z, radius)
    local dx, dz = x - px, z - pz
    local side = dx * math.sin(h) - dz * math.cos(h)
    local d2 = math.max(0.25, dx * dx + dz * dz)
    return math.max(-1, math.min(1, 2 * side / d2 * radius))
end

-- place du tracteur libre sur les CHECK_AHEAD m suivants ? (cases relues à chaque contrôle)
local function pathFree(task, m, seg, x0, z0, h0)
    if not ADMassShunt.stripFree(m, x0, z0, h0, seg.dir) then
        return false
    end
    if seg.dir < 0 and task.vehicle.ad.collisionDetectionModule:checkReverseCollision() == true then
        return false
    end
    local fresh = setmetatable({ cells = {}, cellsHigh = {}, cellsRead = 0 }, { __index = m.done })
    for a = 1, ADMassShunt.CHECK_AHEAD do
        local s = seg.s + a
        if s > seg.length then
            break
        end
        local x, z, h = ADMassShunt.pointAt(seg, s)
        if not ADFrontShunt.poseFree(fresh, x, z, h) then
            return false
        end
    end
    return true
end

local function drive(task, m, seg, x, z, h, y, dt)
    local v = task.vehicle
    local sdm = v.ad.specialDrivingModule
    local tx, tz = ADMassShunt.pointAt(seg, seg.s + ADMassShunt.LOOK)
    local f = ADMassShunt.steer(x, z, h, tx, tz, m.radius)
    local speed = math.max(1.5, math.min(ADMassShunt.SPEED, 1.5 + 2 * (seg.length - seg.s)))
    -- le jeu braque selon l'angle du point donné, à fond à l'angle limite de la conduite (30° en avant)
    if seg.dir > 0 then
        local a = math.rad(30) * f
        local gx, _, gz = localToWorld(v.components[1].node, 10 * math.sin(a), 0, 10 * math.cos(a))
        sdm:driveToPoint(dt, { x = gx, y = y, z = gz }, 1, false, 0.6, speed, true, 45)
        return
    end
    local full = 60
    if v.maxRotation then
        full = v.maxRotation > 2 * math.pi and v.maxRotation or math.deg(v.maxRotation)
    end
    local a = math.rad(math.min(80, full)) * f
    sdm.reverseNode = m.node
    sdm.reverseSolo = true
    local gx, _, gz = localToWorld(v:getAIDirectionNode(), 10 * math.sin(a), 0, -10 * math.cos(a))
    sdm.reverseTarget = { x = gx, y = y, z = gz }
    sdm.currentWayPointIndex = 0
    sdm.wayPoints = {}
    sdm:getBasicStates()
    sdm:reverseToPoint(dt, speed)
end

-- une image du calcul
local function compute(task, m)
    if not ADFrontShunt.step(m.search, ADFrontShunt.NODES_PER_FRAME) then
        return
    end
    local path = m.search.path
    if path == nil or #path == 0 or #path * ADFrontShunt.STEP > ADMassShunt.MAX_LENGTH then
        giveUp(task, "rien ne passe : " .. tostring(m.search.why or "trop long"), false)
        return
    end
    local length, switches, back = ADFrontShunt.summary(path)
    log("%s : petite manœuvre trouvée : %.0f m dont %.0f m en marche arrière, %d changement(s) de sens (%d positions)", nameOf(task.vehicle),
        length, back, switches, m.search.nodes)
    m.done = m.search
    m.search = nil
    m.segs = ADMassShunt.segments(m.ctx.start, path)
    m.at = 1
    m.stopping = false
    m.blocked = 0
    task.timer = 0
end

-- au bout : assez droit devant la masse ?
local function arrive(task, m, x, z, h)
    local gap, side, angle = ADMassShunt.offset(m, x, z, h)
    angle = math.deg(angle)
    if side > ADMassShunt.END_LATERAL or angle > ADMassShunt.END_ANGLE then
        giveUp(task, string.format("pas assez droit : %.1f m, %.0f°", side, angle), true)
        return
    end
    log("%s : en face de la masse (à %.1f m, écart %.1f m, %.0f°), marche avant", nameOf(task.vehicle), gap, side, angle)
    task.massShunt = nil
    task:setState(ADFetchToolTask.STATE_STOPPING)
end

local function follow(task, m, dt)
    local v = task.vehicle
    local x, z, h, y = poseOf(v, m.node)
    local seg = m.segs[m.at]
    if m.stopping then
        task:holdVehicle(dt)
        if math.abs(v.lastSpeedReal or 0) < 0.0001 then
            m.stopping = false
            m.at = m.at + 1
            m.checkIn = 0
            if m.segs[m.at] == nil then
                arrive(task, m, x, z, h)
            end
        end
        return
    end
    local off = ADMassShunt.project(seg, x, z)
    if off > ADMassShunt.OFF_PATH then
        giveUp(task, string.format("à %.1f m du trajet", off), true)
        return
    end
    if seg.s >= seg.length - ADMassShunt.END_MARGIN then
        m.stopping = true
        task:holdVehicle(dt)
        return
    end
    m.checkIn = (m.checkIn or 0) - dt
    if m.checkIn <= 0 then
        m.checkIn = ADMassShunt.CHECK_MS
        m.free = pathFree(task, m, seg, x, z, h)
    end
    if m.free then
        m.blocked = 0
        drive(task, m, seg, x, z, h, y, dt)
        return
    end
    task:holdVehicle(dt)
    m.blocked = m.blocked + dt
    if m.blocked > ADMassShunt.BLOCKED_TIME then
        giveUp(task, "passage occupé", true)
    end
end

function ADMassShunt.update(task, dt)
    local m = task.massShunt
    if m == nil then
        task:setState(ADFetchToolTask.STATE_PLAN)
        return
    end
    local ok, err
    if m.search ~= nil then
        task:holdVehicle(dt)
        ok, err = FarmPilotCall(compute, task, m)
    elseif task.timer > ADMassShunt.TIMEOUT then
        giveUp(task, "trop long", true)
        return
    else
        ok, err = FarmPilotCall(follow, task, m, dt)
    end
    if not ok then
        giveUp(task, "erreur : " .. tostring(err), false)
    end
end

-- texte de la fenêtre : ce qu'il fait, ce qu'il attend
function ADMassShunt.getI18nInfo(task)
    local m = task.massShunt
    if m == nil or m.segs == nil then
        return task:getPlanningI18n()
    end
    if (m.blocked or 0) > 0 then
        return "$l10n_AD_task_massShunt_wait;"
    end
    local seg = m.segs[m.at]
    if seg ~= nil and seg.dir < 0 then
        return "$l10n_AD_task_massShunt_back;"
    end
    return "$l10n_AD_task_massShunt_forward;"
end
