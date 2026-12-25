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

local function name(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

-- de combien décaler la ligne du tracteur (m, positif : au large) pour que le bord de caisse passe au bon endroit sous le
-- bout du bras à l'arrêt : comme ADRootLane.line, mais au point de la caisse qui sera vraiment sous le bras, left m plus loin
function A.shift(vehicle, mode, lane, base, left)
    local ad, combine, box = vehicle.ad, mode.combine, lane.box
    local draw = ADRootLane.drawLength(vehicle, lane)
    local axle = lane.trailer.fpRootAxle or (box.back + box.front) / 2
    local tx, ty, tz = getWorldTranslation(AutoDrive.getDischargeNode(combine))
    local _, _, tipZ = AutoDrive.worldToLocal(combine, tx, ty, tz, base)
    local x, y, z = localToWorld(box.body, lane.side < 0 and box.left or box.right, 0, axle)
    local axleX, _, axleZ = AutoDrive.worldToLocal(combine, x, y, z, base)
    local under = axle + tipZ - (axleZ + left)
    local q = math.max(0, math.min(1, (axle + draw - under) / draw * math.exp(-left / draw)))
    local ends = q * (lane.side * axleX - (lane.L + lane.offset - lane.edge))
    local shift = math.max(-ADRootLane.SHIFT_MAX, math.min(ADRootLane.SHIFT_MAX, -ends / math.max(ADRootLane.SHIFT_LEFT, 1 - q)))
    ad.fpLaneShift, ad.fpLaneShiftFor, ad.fpLaneShiftLoop = shift, combine, g_updateLoopIndex or 0
    return shift, ends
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
    if rest > A.FAR or rest <= near + A.STEP or math.abs(lane.side * ex - line) > A.END_MAX or math.abs(lane.side * mx - line) > ADRootLane.SHIFT_GAP then
        return
    end
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local hx, _, hz = AutoDrive.worldDirectionToLocal(combine, dx, 0, dz, base)
    if hz / math.max(0.01, math.sqrt(hx * hx + hz * hz)) < ADRootLane.FIT_COS then
        return -- encore dans le virage
    end
    local shift, ends = A.shift(vehicle, mode, lane, base, rest - math.max(0, near - A.ROLL))
    local want = line + shift
    local gap = lane.side * mx - want
    local join = math.max(A.JOIN_MIN, math.min(A.JOIN, rest - near))
    local strict = AutoDrive.getSetting("restrictToField", vehicle) == "strict" and AutoDrive.checkIsOnField(last.x, last.y or 0, last.z) == true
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
    if task.fpArriveSaid == nil or math.abs(shift - task.fpArriveSaid) >= ADRootLane.SHIFT_LOG then
        task.fpArriveSaid = shift
        print(string.format("[FarmPilot Arracheuse] %s : à %.1f m de sa place le long de %s, tracteur à %.0f cm %s de sa ligne, bord de caisse prévu à %.0f cm %s de l'endroit voulu : fin du trajet suivie sur la ligne, décalée de %.0f cm %s",
            name(vehicle), rest, name(combine), math.abs(lane.side * mx - line) * 100, lane.side * mx > line and "au large" or "côté machine",
            math.abs(ends) * 100, ends > 0 and "au large" or "côté machine", math.abs(shift) * 100, shift > 0 and "au large" or "vers la machine"))
    end
end

local baseFit = ADRootLane.fitPath
function ADRootLane.fitPath(vehicle, task)
    baseFit(vehicle, task)
    A.step(vehicle, task)
end
-- [FP-FIN benne-arrive-sur-sa-ligne]
