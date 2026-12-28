-- ============================================================================================================
-- FarmPilot : RootHarvesterLaneArrive.lua
-- [FP-DEBUT benne-arrive-sur-sa-ligne]
-- Benne qui va vers une arracheuse arrêtée (EmptyHarvesterTask, trajet calculé) : fin du trajet suivie sur la ligne de sa
-- place, bord de caisse corrigé en roulant pour finir ADRootLane.INSIDE sous le bout du bras.
-- Vu le 25/12 (1.8.1.8, Ventor 4150) : bout du bras à 15-20 cm dans la caisse 16 fois, à -7 cm après un demi-tour
-- (20:40:07), à -16 cm le même jour, pour 10 cm voulus. Les deux derniers points du trajet sont à 8 m et plus l'un de
-- l'autre : le tracteur vise un point, pas une ligne, il y arrive de biais et la remorque reste à côté. Le trait
-- d'alignement (ADRootLane.shift) n'était lu qu'à 2,5 m de la place, trop tard.
-- Ici, tracteur presque dans l'axe à moins de FAR m : fin du trajet en points serrés sur la ligne de la place, décalée de
-- ce que demande le trait d'alignement, relue tous les EVERY ms jusqu'à l'arrêt.
-- Seulement les machines dont le bras s'arrête avant leur point de vidage (lane.back : Ventor). Les autres gardent leur
-- arrivée.
-- [FP benne-alignement-roule, 27/12] Vu le 27/12 (1.8.5.7, OptiTraxx) : bout du bras à -37 cm, quatre fois de suite. Le
-- décalage était compté comme si le tracteur était déjà sur sa ligne (il était 57 cm au large), et borné à 30 cm.
-- L'arrivée est maintenant roulée d'avance (A.roll : tracteur qui revient sur sa ligne, remorque tirée derrière), le
-- décalage cherché dessus (A.shift), INWARD au plus vers la machine. Trop court pour y arriver et trajet qui fait une
-- boucle : la boucle est gardée une fois, elle donne la longueur qui manque. L'écart mesuré en place (A.learn) corrige
-- l'essai suivant : la même arrivée n'est plus refaite à l'identique.
-- Branché par : enveloppe de ADRootLane.fitPath (appelée par ADRootLane.gate). Chargé par register.lua après
-- RootHarvesterLane.lua. Lignes [FarmPilot Arracheuse].
-- ============================================================================================================
if ADRootLane == nil or ADRootLane.fitPath == nil then
    return
end

ADRootLaneArrive = {}
local A = ADRootLaneArrive
A.FAR = 20        -- m avant la place : au-delà, trajet calculé tel quel
A.EVERY = 200     -- ms entre deux relectures
A.STEP = 1.0      -- m entre deux points
A.JOIN = 6.0      -- m pour revenir sur la ligne, au plus
A.JOIN_MIN = 3.0  -- m au moins
A.BACK_MIN = 0.05 -- m : le bras s'arrête d'autant avant le point de vidage
A.END_MAX = 1.2   -- m : fin du trajet plus loin de la ligne : pas la même place
A.ROLL = 0.9      -- m roulés entre l'arrivée signalée et l'arrêt (relevé au journal)
A.INWARD = 0.80   -- m : décalage de la ligne du tracteur vers la machine, au plus
A.BESIDE = 0.50   -- m gardés entre le tracteur et le flanc de la machine
A.GAP = 1.0       -- m : tracteur à moins de ça de sa ligne : arrivée calculée
A.COS = 0.94      -- tracteur à moins de 20° de l'axe de la machine : l'arrivée roulée d'avance compte son cap
A.DS = 0.2        -- m : pas de l'arrivée roulée d'avance
A.TURN = 6.5      -- m : rayon de braquage du tracteur, au moins
A.HOLD = 6.0      -- m avant la place : en deçà, le décalage ne bouge plus (il n'arrive plus au bord de la caisse)
A.KEEP = 0.03     -- m : le décalage en cours est gardé tant qu'il arrive à ça près
A.TRIES = 8       -- coupes en deux pour trouver le décalage
A.MISS = 0.08     -- m : le rayon de vidage doit tomber au moins à ça dans la caisse
A.MISS_MAX = 0.25 -- m : écart accepté au plus, même si le rayon tombe loin dans la caisse
A.LOOP = 15       -- m de trajet en plus de la ligne droite : il fait une boucle
A.LOOP_WAIT = 240000 -- ms avant d'accepter une autre boucle pour la même machine
A.LEARN_NEAR = 3.0 -- m : arrêtée plus loin que ça de la fin de son trajet : l'écart ne vient pas de l'arrivée, rien n'est retenu
A.LEARN_MAX = 0.40 -- m : correction retenue d'un essai à l'autre, au plus

local function name(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

-- l'ensemble vu de la machine : en travers (m, positif : au large de la ligne de la place) et le long
function A.pose(vehicle, mode, lane, base)
    local combine, box, line = mode.combine, lane.box, lane.L + lane.offset
    local draw = ADRootLane.drawLength(vehicle, lane)
    local axle = lane.trailer.fpRootAxle or (box.back + box.front) / 2
    local function at(node, x, z)
        local wx, wy, wz = localToWorld(node, x, 0, z)
        local mx, _, mz = AutoDrive.worldToLocal(combine, wx, wy, wz, base)
        return lane.side * mx - line, mz
    end
    local node = vehicle.components[1].node
    local p = { draw = draw }
    p.x, p.z = at(node, 0, 0)
    local fx, fz = at(node, 0, 1)
    p.head = math.atan2(fx - p.x, fz - p.z)
    p.ax, p.az = at(box.body, 0, axle)
    local hx, hz = at(box.body, 0, axle + draw)
    p.hitch = math.max(0, (p.x - hx) * math.sin(p.head) + (p.z - hz) * math.cos(p.head)) -- attelage derrière le repère du tracteur
    local tx, ty, tz = getWorldTranslation(AutoDrive.getDischargeNode(combine))
    local _, _, tipZ = AutoDrive.worldToLocal(combine, tx, ty, tz, base)
    p.tipZ = tipZ
    return p
end

-- arrivée roulée d'avance, ligne décalée de shift, sur left m : où passe le bord de caisse sous le bout du bras à l'arrêt
-- (m, positif : au large de l'endroit voulu)
function A.roll(p, shift, left, look)
    local x, z, head, ax, az = p.x, p.z, p.head, p.ax, p.az
    local ends = z + left
    local hx, hz = x - p.hitch * math.sin(head), z - p.hitch * math.cos(head)
    while z < ends do
        local sin, cos = math.sin(head), math.cos(head)
        local dx = shift - x
        local bend = 2 * (dx * cos - look * sin) / (dx * dx + look * look)
        head = head + math.max(-1 / A.TURN, math.min(1 / A.TURN, bend)) * A.DS
        x, z = x + math.sin(head) * A.DS, z + math.max(0.2, math.cos(head)) * A.DS
        hx, hz = x - p.hitch * math.sin(head), z - p.hitch * math.cos(head)
        local gx, gz = hx - ax, hz - az
        local far = math.max(0.1, math.sqrt(gx * gx + gz * gz))
        local pull = (far - p.draw) / far
        ax, az = ax + gx * pull, az + gz * pull
    end
    local long = hz - az
    if long < 0.3 then
        return ax
    end
    return ax + (hx - ax) / long * (p.tipZ - az)
end

-- de combien décaler la ligne du tracteur (m, positif : au large) pour que le bord de caisse passe au bon endroit sous le
-- bout du bras à l'arrêt ; écart sans décalage ; écart qui reste avec ; held : décalage gardé ; last : décalage en cours
function A.shift(vehicle, mode, lane, base, left, look, held, last)
    local ad, combine = vehicle.ad, mode.combine
    local p = A.pose(vehicle, mode, lane, base)
    local bias = ad.fpArriveBiasFor == combine and ad.fpArriveBias or 0
    local half = ((combine.size ~= nil and combine.size.width) or 3) / 2 + ((vehicle.size ~= nil and vehicle.size.width) or 3) / 2
    local low = -math.max(ADRootLane.SHIFT_MAX, math.min(A.INWARD, lane.L + lane.offset - half - A.BESIDE))
    local high = ADRootLane.SHIFT_MAX
    local ends = A.roll(p, 0, left, look) + bias
    if held == nil and last ~= nil and last >= low and last <= high and math.abs(A.roll(p, last, left, look) + bias) <= A.KEEP then
        held = last -- le décalage en cours arrive déjà au bon endroit : pas d'à-coup de volant
    end
    local a, b = held or low, held or high
    if held ~= nil then
        low, high = held, held
    elseif A.roll(p, low, left, look) + bias >= 0 then
        b = low
    elseif A.roll(p, high, left, look) + bias <= 0 then
        a = high
    end
    for _ = 1, a == b and 0 or A.TRIES do
        local mid = (a + b) / 2
        if A.roll(p, mid, left, look) + bias > 0 then
            b = mid
        else
            a = mid
        end
    end
    if b == low then
        a = low
    elseif a == high then
        b = high
    end
    local shift = (a + b) / 2
    ad.fpLaneShift, ad.fpLaneShiftFor, ad.fpLaneShiftLoop = shift, combine, g_updateLoopIndex or 0
    return shift, ends, A.roll(p, shift, left, look) + bias
end

-- benne en place, bras en position : écart entre l'endroit prévu et l'endroit réel, retenu pour l'essai suivant
function A.learn(vehicle, task)
    local ad, combine = vehicle.ad, task.combine
    local plan = task.fpArrivePlan
    if plan == nil or ad.fpLaneSeen == nil or task.state ~= EmptyHarvesterTask.STATE_UNLOADING then
        return
    end
    task.fpArrivePlan = nil
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local info = mode ~= nil and mode.combine == combine and ADRootLane.placeInfo(mode) or nil
    if info == nil then
        return
    end
    local to, x, _, z = task.fpArriveEnd, getWorldTranslation(vehicle.components[1].node)
    if to ~= nil and math.sqrt((to.x - x) ^ 2 + (to.z - z) ^ 2) > A.LEARN_NEAR then
        return -- arrêtée en chemin (culture, obstacle)
    end
    local real = ADRootLane.INSIDE - info.lane.offset - info.inside
    local before = ad.fpArriveBiasFor == combine and ad.fpArriveBias or 0
    ad.fpArriveBiasFor = combine
    ad.fpArriveBias = math.max(-A.LEARN_MAX, math.min(A.LEARN_MAX, before + real - plan))
    print(string.format("[FarmPilot Arracheuse] %s : arrivée le long de %s : bord de caisse à %+.0f cm de l'endroit voulu (+ = au large), %+.0f prévus ; correction retenue pour la prochaine fois : %+.0f cm",
        name(vehicle), name(combine), real * 100, plan * 100, ad.fpArriveBias * 100))
end

-- true : la place serait ratée d'ici et le trajet calculé fait une boucle avant d'y venir : il est suivi tel quel
function A.keepLoop(vehicle, task, lane, points, index, rest, miss)
    local ad, combine, t = vehicle.ad, task.combine, g_time or 0
    if task.fpArriveHeld then
        return false
    end
    if task.fpArriveLoop == nil then
        local reach = math.max(0, lane.ray - (lane.tip - lane.back))
        local good = math.max(0.02, math.min(A.MISS_MAX, ADRootLane.INSIDE + reach - A.MISS))
        if math.abs(miss) <= good then
            return false
        end
        if ad.fpArriveLoopFor == combine and t >= (ad.fpArriveLoopT or 0) and t - (ad.fpArriveLoopT or 0) < A.LOOP_WAIT then
            return false -- boucle déjà faite : au plus près possible
        end
    end
    local long = 0
    for i = index + 1, #points do
        long = long + math.sqrt((points[i].x - points[i - 1].x) ^ 2 + (points[i].z - points[i - 1].z) ^ 2)
    end
    if long < rest + A.LOOP then
        return false
    end
    if task.fpArriveLoop == nil then
        task.fpArriveLoop = true
        ad.fpArriveLoopFor, ad.fpArriveLoopT = combine, t
        print(string.format("[FarmPilot Arracheuse] %s : à %.1f m de sa place le long de %s, trop court pour s'aligner (il resterait %+.0f cm) : elle fait la boucle du trajet (%.0f m) pour arriver droite",
            name(vehicle), rest, name(combine), miss * 100, long))
    end
    return true
end

-- limité au champ : plus près de la machine que SHIFT_MAX, le bord de la benne passerait sur de la culture debout
function A.cropAt(combine, lane, base, line, shift, mz, from, rest)
    local least = -ADRootLane.SHIFT_MAX
    if shift >= least then
        return false
    end
    local ux, _, uz = AutoDrive.localDirectionToWorld(combine, -lane.side, 0, 0, base)
    local s = from
    while true do
        local ax, _, az = AutoDrive.localToWorld(combine, lane.side * (line + least), 0, mz + s, base)
        local bx, _, bz = AutoDrive.localToWorld(combine, lane.side * (line + shift), 0, mz + s, base)
        if ADRootLane.cropBeside(ax, az, bx, bz, ux, uz) then
            return true
        elseif s >= rest then
            return false
        end
        s = math.min(rest, s + ADRootLane.FIT_LOOK)
    end
end

function A.step(vehicle, task)
    local combine, ad = task.combine, vehicle.ad
    if EmptyHarvesterTask == nil or task.state ~= EmptyHarvesterTask.STATE_DRIVING or task.routeIsPartial
        or (combine.lastSpeedReal or 0) > ADRootLane.STOP_SPEED or ad.drivePathModule == nil then
        return
    end
    local t = g_time or 0
    if task.fpArriveT ~= nil and t >= task.fpArriveT and t - task.fpArriveT < A.EVERY then
        return
    end
    task.fpArriveT = t
    local arm = combine.ad ~= nil and combine.ad.fpArm or nil
    if arm == nil or arm.hAll == nil or arm.root ~= vehicle:getRootVehicle() or arm.phase == "restore" then
        return -- bras pas encore réglé pour cette benne : place pas définitive
    end
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local points, index = ad.drivePathModule:getWayPoints()
    if mode == nil or mode.combine ~= combine or points == nil or index == nil or #points < 2 or points[index] == nil then
        return
    end
    local lane = ADRootLane.lane(mode)
    if lane == nil or (lane.back or 0) < A.BACK_MIN then
        return
    end
    local base, node, last = AutoDrive.getPipeRoot(combine), vehicle.components[1].node, points[#points]
    local vx, vy, vz = getWorldTranslation(node)
    local mx, _, mz = AutoDrive.worldToLocal(combine, vx, vy, vz, base)
    local ex, _, ez = AutoDrive.worldToLocal(combine, last.x, last.y or vy, last.z, base)
    local rest, line = ez - mz, lane.L + lane.offset
    local near = ad.drivePathModule.min_distance or 2.5
    if rest > A.FAR or rest <= near + A.STEP or math.abs(lane.side * ex - line) > A.END_MAX or math.abs(lane.side * mx - line) > A.GAP then
        return
    end
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local hx, _, hz = AutoDrive.worldDirectionToLocal(combine, dx, 0, dz, base)
    if hz / math.max(0.01, math.sqrt(hx * hx + hz * hz)) < A.COS then
        return -- encore dans le virage
    end
    local look = math.max(2, ad.drivePathModule.min_lookAhead or 4)
    local left = rest - math.max(0, near - A.ROLL)
    local shift, ends, miss = A.shift(vehicle, mode, lane, base, left, look, rest < A.HOLD and task.fpArriveShift or nil, task.fpArriveShift)
    local strict = AutoDrive.getSetting("restrictToField", vehicle) == "strict" and AutoDrive.checkIsOnField(last.x, last.y or 0, last.z) == true
    if strict and A.cropAt(combine, lane, base, line, shift, mz, 0, rest) then
        if not task.fpArriveCrop then
            task.fpArriveCrop = true
            print(string.format("[FarmPilot Arracheuse] %s : à %.1f m de sa place le long de %s, culture debout de ce côté : rapprochée de %.0f cm au plus au lieu de %.0f (limité au champ : strict)",
                name(vehicle), rest, name(combine), ADRootLane.SHIFT_MAX * 100, -shift * 100))
        end
        shift, ends, miss = A.shift(vehicle, mode, lane, base, left, look, -ADRootLane.SHIFT_MAX, nil)
    end
    if A.keepLoop(vehicle, task, lane, points, index, rest, miss) then
        return
    end
    local want = line + shift
    local gap = lane.side * mx - want
    local join = math.max(A.JOIN_MIN, math.min(A.JOIN, rest - near))
    local tail, s = {}, math.min(near + A.STEP, rest)
    while true do
        local u = math.min(1, s / join)
        local at = lane.side * (want + gap * (1 - u * u * (3 - 2 * u)))
        local wx, _, wz = AutoDrive.localToWorld(combine, at, 0, mz + s, base)
        if strict then
            local fx, fy, fz = AutoDrive.localToWorld(combine, at + lane.side * ADRootLane.FIT_HALF, 0, mz + s, base)
            if AutoDrive.checkIsOnField(fx, fy, fz) ~= true and want > lane.side * ex then
                if not task.fpArriveEdge then
                    task.fpArriveEdge = true
                    print(string.format("[FarmPilot Arracheuse] %s : fin du trajet vers %s laissée : décalée au large, elle sortirait du champ (limité au champ : strict)", name(vehicle), name(combine)))
                end
                return
            end
        end
        local p = {}
        for key, value in pairs(last) do
            p[key] = value
        end
        p.x, p.z = wx, wz
        tail[#tail + 1] = p
        if s >= rest then
            break
        end
        s = math.min(rest, s + A.STEP)
        if rest - s < 0.3 * A.STEP then
            s = rest
        end
    end
    for i = #points, index, -1 do
        points[i] = nil
    end
    for i, p in ipairs(tail) do
        points[index + i - 1] = p
    end
    task.fpArrivePlan, task.fpArriveHeld, task.fpArriveShift = miss, true, shift
    task.fpArriveEnd = { x = tail[#tail].x, z = tail[#tail].z }
    if task.fpArriveSaid == nil or math.abs(shift - task.fpArriveSaid) >= ADRootLane.SHIFT_LOG then
        task.fpArriveSaid = shift
        print(string.format("[FarmPilot Arracheuse] %s : à %.1f m de sa place le long de %s, tracteur à %.0f cm %s de sa ligne, bord de caisse prévu à %.0f cm %s de l'endroit voulu : fin du trajet suivie sur la ligne, décalée de %.0f cm %s, reste %+.0f cm",
            name(vehicle), rest, name(combine), math.abs(lane.side * mx - line) * 100, lane.side * mx > line and "au large" or "côté machine",
            math.abs(ends) * 100, ends > 0 and "au large" or "côté machine", math.abs(shift) * 100, shift > 0 and "au large" or "vers la machine", miss * 100))
    end
end

local baseFit = ADRootLane.fitPath
function ADRootLane.fitPath(vehicle, task)
    if EmptyHarvesterTask ~= nil then
        if task.state ~= EmptyHarvesterTask.STATE_DRIVING then
            task.fpArriveHeld, task.fpArriveLoop, task.fpArriveShift = nil, nil, nil
            task.fpFitNear, task.fpArriveCrop = nil, nil
        end
        A.learn(vehicle, task)
    end
    baseFit(vehicle, task)
    A.step(vehicle, task)
end
-- [FP-FIN benne-arrive-sur-sa-ligne]
