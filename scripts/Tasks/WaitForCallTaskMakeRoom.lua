-- ============================================================================================================
-- FarmPilot : WaitForCallTaskMakeRoom.lua
-- Benne qui attend sur le passage d'une ARRACHEUSE en manœuvre : elle libère la place AVANT que la machine arrive.
--
-- Historique :
-- - (25/12) champ 56, Ventor 4150, 7R Gen2 350 + Big Body, 1.8.0.9 : la benne s'arrête derrière la machine à 10:19:30.
--   L'annonce de la machine ne contient que la suite du rang, pas le recul de 30 m du nettoyage de l'angle. À 10:19:44,
--   machine à 25 m qui recule vers elle : « recul de 0 m », et plus rien ensuite (une seule fois par demi-tour). Machine
--   arrêtée devant elle à 10:19:52, manœuvre recalculée, 27 m de rang laissés. FieldWorkTaskMakeWay.lua (la benne recule
--   quand la machine est déjà bloquée) ne peut jouer qu'après.
--
-- Règles :
-- - les tronçons que la machine a encore à faire (celui en cours et la file de FieldWorkTask, avant et recul) sont lus
--   toutes les CHECK_MS ms ; ensemble dans cette bande : recul juste ce qu'il faut pour en sortir, puis elle reste là ;
-- - recul tout droit s'il y a la place (bord du champ et culture : réglages stricts) et pas de culture derrière. Sinon sur
--   sa propre trace, celle du tracteur en marche avant (CropBackTask.recordTrail) : elle repasse dans ses roues ;
-- - machine en demi-tour à moins de 25 m devant elle : jamais moins que le recul habituel (keepAwayFromTurn : 25 m moins la
--   distance, 15 m au plus) ;
-- - la machine s'approche à moins de NEAR m avant la fin du recul : elle attend, HOLD ms au plus, puis reprend sa manœuvre.
--   Elle n'attend pas si elle s'éloigne de la benne ;
-- - pas assez de place derrière : la benne recule de ce qu'elle peut, une fois par manœuvre ;
-- - une place d'attente n'est jamais prise dans cette bande.
-- Machine arrêtée qui attend d'être vidée : pas concernée (la benne vient). Moissonneuse et ensileuse : inchangé.
--
-- Branché par : WaitForCallTask:updateFieldPark (attente), CatchCombinePipeTask.fpTurnMakeRoom (benne appelée qui attend la
-- fin du demi-tour), ADFieldPark.stayPlace et isSpotAllowed (places), keepAwayFromTurn (WaitForCallTaskFieldPark.lua :
-- turnBack). Après FieldParkModule.lua, WaitForCallTaskPassSignal.lua et CatchCombinePipeTaskApproach.lua.
-- ============================================================================================================

ADMakeRoom = {}
local R = ADMakeRoom

R.CHECK_MS = 500      -- ms entre deux lectures de la manœuvre
R.AHEAD = 150         -- m de manœuvre regardés
R.STEP = 1.5          -- m entre deux points gardés de la manœuvre
R.FAR = 70            -- m : machine plus loin : rien à lire
R.SIDE = 3            -- m de chaque côté de la coupe (comme l'annonce de la machine)
R.BACK = 25           -- m de recul au plus
R.EXTRA = 1           -- m de plus que le juste nécessaire
R.LEAST = 2           -- m : moins de place que ça derrière = pas de recul
R.TURN_LEAST = 3      -- m : recul de keepAwayFromTurn, au moins
R.TURN_MS = 3000      -- ms entre deux essais de ce recul quand il n'y a pas la place
R.SPEED = 8           -- km/h
R.TIME = 40000        -- ms de recul au plus
R.BLOCKED = 3000      -- ms arrêtée par un obstacle derrière
R.NEAR = 12           -- m entre la machine et l'ensemble : la machine attend
R.CLOSER = 4          -- m plus loin sur son tronçon : plus près de l'ensemble = elle s'approche
R.HOLD = 20000        -- ms d'attente de la machine au plus, par recul
R.TRAIL_NEAR = 1.5    -- m entre le tracteur ou la remorque et la trace, au plus
R.TRAIL_BEND = 45     -- degrés de virage de la trace au plus
R.TRAIL_LOOK = 7      -- m : point visé sur la trace, derrière la remorque
R.TRAIL_EDGE = 0.5    -- m : elle est déjà passée là, la carte (cases de 0,5 à 1 m) est lue sous les roues, pas au ras de la caisse

local function vname(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

local function length2(x, z)
    return MathUtil.vector2Length(x, z)
end

-- ------------------------------------------------------------------------------------------------------------
-- La manœuvre de la machine
-- ------------------------------------------------------------------------------------------------------------
-- bande que l'arracheuse va prendre : { lines, half, key, body } ; nil : pas en manœuvre, ou pas une arracheuse
function R.band(harvester)
    if harvester == nil or harvester.components == nil or ADRootHarvester == nil or ADRootHarvester.isRoot == nil or not ADRootHarvester.isRoot(harvester)
        or ADFpHarvestSignals == nil or ADFpHarvestSignals.taskOf == nil then
        return nil
    end
    local task = ADFpHarvestSignals.taskOf(harvester)
    if task == nil or task.harvest == nil or task.harvest.waiting then
        return nil
    end
    local geo = task.geo or {}
    local front, rear = ADTrafficYieldModule.getTrainExtents(harvester)
    front = math.max(front, -(tonumber(geo.behind) or 0))
    local lines, left = {}, R.AHEAD
    local function add(leg, from)
        local r = leg ~= nil and leg.virtual and leg.ref or nil
        if r == nil or (r.n or 0) < 2 or left <= 0 then
            return
        end
        local line, stop, at = {}, math.min(r.sEnd or r.s[r.n], from + left), nil
        local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
        local function put(x, z)
            line[#line + 1] = {x = x, z = z}
            minX, maxX, minZ, maxZ = math.min(minX, x), math.max(maxX, x), math.min(minZ, z), math.max(maxZ, z)
        end
        for i = 1, r.n do
            if r.s[i] > stop + 0.01 then
                break
            elseif r.s[i] >= from - R.STEP and (at == nil or r.s[i] - at >= R.STEP or i == r.n or r.s[i + 1] > stop + 0.01) then
                put(r.x[i], r.z[i])
                at = r.s[i]
            end
        end
        left = left - math.max(0, stop - from)
        local n = #line
        if n >= 2 and stop >= (r.sEnd or r.s[r.n]) - 0.01 and leg.mode ~= "tool" then
            -- points du tracteur : l'arrière (recul) ou l'avant de la machine dépasse du dernier
            local a, b = line[n - 1], line[n]
            local l, over = length2(b.x - a.x, b.z - a.z), leg.reverse and rear or front
            if l > 0.01 then
                put(b.x + (b.x - a.x) / l * over, b.z + (b.z - a.z) / l * over)
            end
        end
        if n > 0 then
            line.minX, line.maxX, line.minZ, line.maxZ = minX, maxX, minZ, maxZ
            lines[#lines + 1] = line
        end
    end
    add(task.leg, task.leg ~= nil and tonumber(task.leg.sHint) or 0)
    for _, leg in ipairs(task.queue or {}) do
        add(leg, 0)
    end
    if #lines == 0 then
        return nil
    end
    local hx, _, hz = getWorldTranslation(harvester.components[1].node)
    local dx, _, dz = AutoDrive.localDirectionToWorld(harvester, 0, 0, 1)
    local width = tonumber(geo.width) or harvester.size ~= nil and harvester.size.width or 3
    return {lines = lines, half = width / 2 + R.SIDE, key = task.queue,
        body = {{x = hx - dx * rear, z = hz - dz * rear}, {x = hx + dx * front, z = hz + dz * front}}}
end

local function inBand(band, x, z, reach)
    for _, line in ipairs(band.lines) do
        if x > line.minX - reach and x < line.maxX + reach and z > line.minZ - reach and z < line.maxZ + reach
            and ADTrafficYieldModule.distanceToPolyline(line, x, z) < reach then
            return true
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- L'ensemble et ce qu'il a derrière lui
-- ------------------------------------------------------------------------------------------------------------
local function unitsOf(vehicle)
    return CatchCombinePipeTask.getTrainUnits({vehicle = vehicle})
end

-- un point de l'ensemble, tous les mètres dans l'axe de chaque élément, vérifie-t-il test(x, z) ?
local function anyOfTrain(vehicle, test)
    for _, unit in ipairs(unitsOf(vehicle)) do
        local _, length = ADTrafficYieldModule.getUnitDimensions(unit)
        local x, _, z = getWorldTranslation(unit.components[1].node)
        local dx, _, dz = AutoDrive.localDirectionToWorld(unit, 0, 0, 1)
        local n = math.max(1, math.ceil(length))
        for i = 0, n do
            local d = length * (i / n - 0.5)
            if test(x + dx * d, z + dz * d) then
                return true
            end
        end
    end
    return false
end

-- la machine s'approche-t-elle de l'ensemble sur son tronçon en cours ?
local function isComing(vehicle, harvester)
    local task = ADFpHarvestSignals.taskOf(harvester)
    local leg = task ~= nil and (task.leg or task.queue ~= nil and task.queue[1]) or nil
    local r = leg ~= nil and leg.virtual and leg.ref or nil
    if r == nil or (r.n or 0) < 2 then
        return true
    end
    local from = leg == task.leg and tonumber(leg.sHint) or 0
    local i = 1
    while i < r.n and r.s[i] < from do
        i = i + 1
    end
    local j = i
    while j < r.n and r.s[j] < from + R.CLOSER do
        j = j + 1
    end
    local now, later = math.huge, math.huge
    anyOfTrain(vehicle, function(x, z)
        now = math.min(now, length2(x - r.x[i], z - r.z[i]))
        later = math.min(later, length2(x - r.x[j], z - r.z[j]))
        return false
    end)
    return later < now
end

-- recul habituel devant une machine en demi-tour (keepAwayFromTurn) : m, 0 si elle est loin ou pas devant
local function usualBack(vehicle, harvester)
    local ok, turning = pcall(AutoDrive.getIsCPTurning, AutoDrive, harvester)
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local dx, dz = ADTrafficYieldModule.getDirection(vehicle)
    local hx, _, hz = getWorldTranslation(harvester.components[1].node)
    if not ok or not turning or (hx - x) * dx + (hz - z) * dz <= 0 then
        return 0
    end
    return math.max(0, math.min(WaitForCallTask.TURN_BACK_MAX or 15, (WaitForCallTask.TURN_KEEP_AWAY or 25) - length2(hx - x, hz - z)))
end

-- m entre la machine et l'ensemble, d'axe à axe
local function gapToMachine(vehicle, band)
    local best = math.huge
    anyOfTrain(vehicle, function(x, z)
        best = math.min(best, ADTrafficYieldModule.distanceToPolyline(band.body, x, z))
        return false
    end)
    return best
end

local function reachOf(vehicle, band)
    return band.half + ADTrafficYieldModule.getWidth(vehicle) / 2 + (WaitForCallTask.SIGNAL_MARGIN or 1)
end

-- ligne derrière le tracteur : points de l'avant vers l'arrière, longueur comptée depuis le tracteur
local function newLine(points)
    local line = {pts = points, s = {0}}
    for i = 2, #points do
        line.s[i] = line.s[i - 1] + length2(points[i].x - points[i - 1].x, points[i].z - points[i - 1].z)
    end
    line.length = line.s[#points]
    return line
end

-- point à s m derrière le tracteur (s < 0 : devant lui) et sens du recul ; au bout : tout droit
local function pointAt(line, s, hx, hz)
    local p = line.pts
    if s < 0 then
        return p[1].x - hx * s, p[1].z - hz * s, -hx, -hz
    end
    local k = 2
    while k < #p and line.s[k] < s do
        k = k + 1
    end
    local a, b = p[k - 1], p[k]
    local l = math.max(0.001, line.s[k] - line.s[k - 1])
    local ux, uz = (b.x - a.x) / l, (b.z - a.z) / l
    return a.x + ux * (s - line.s[k - 1]), a.z + uz * (s - line.s[k - 1]), ux, uz
end

-- m de recul le long de cette ligne pour que tout l'ensemble sorte de la bande ; math.huge : BACK m ne suffisent pas
local function needAlong(vehicle, band, line)
    local hx, hz = ADTrafficYieldModule.getDirection(vehicle)
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local reach = reachOf(vehicle, band)
    local need, s = 0, -front
    while s <= need + rear do
        local x, z = pointAt(line, s, hx, hz)
        if inBand(band, x, z, reach) then
            need = s + 1 + front -- l'avant doit passer derrière ce point
            if need > R.BACK then
                return math.huge
            end
        end
        s = s + 1
    end
    return need
end

-- dans l'axe de la remorque
local function straightLine(vehicle)
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local last, lx, ly, lz, dx, dz = CatchCombinePipeTask.getClearBackRear({vehicle = vehicle, getTrainUnits = CatchCombinePipeTask.getTrainUnits})
    local points = {{x = x, z = z}}
    if last ~= vehicle then
        points[2] = {x = lx, z = lz}
    end
    points[#points + 1] = {x = lx - dx * 60, z = lz - dz * 60}
    local line = newLine(points)
    line.target = {x = lx - dx * 100, y = ly, z = lz - dz * 100}
    line.free, line.why = EmptyHarvesterTask.rowEndRoom(vehicle, last, lx, lz, dx, dz, R.BACK + R.EXTRA)
    line.half, line.rear = (last.size ~= nil and last.size.width or 2.8) / 2, (last.size ~= nil and last.size.length or 8) / 2
    line.x, line.z, line.dx, line.dz = lx, lz, dx, dz
    return line
end

-- culture à moins de most m derrière la remorque, dans son axe, quel que soit le réglage
local function cropBehind(line, most)
    for d = 1, math.min(math.ceil(most), R.BACK) do
        for _, side in ipairs({-line.half, 0, line.half}) do
            local back = line.rear + d
            if PathFinderModule.getMapCropAt(line.x - line.dx * back + line.dz * side, line.z - line.dz * back - line.dx * side) ~= 0 then
                return true
            end
        end
    end
    return false
end

local function isCropAt(vehicle, x, z)
    if ADStrictCrop ~= nil then
        return ADStrictCrop.cropAt(vehicle, x, z)
    end
    return PathFinderModule.getMapCropAt(x, z) ~= 0
end

-- sur la trace du tracteur, derrière lui ; nil : pas de trace, ou l'ensemble n'est plus dessus
local function trailLine(vehicle)
    local trail = vehicle.ad.cropTrail
    if trail == nil or #trail < 3 or not vehicle.ad.trailerModule:canBeHandledInReverse()
        or ADTrafficYieldModule.cannotReverse ~= nil and ADTrafficYieldModule.cannotReverse(vehicle) then
        return nil
    end
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local hx, hz = ADTrafficYieldModule.getDirection(vehicle)
    local at, best = nil, R.TRAIL_NEAR
    for i = #trail, 2, -1 do
        local p, q = trail[i], trail[i - 1]
        local d = length2(p.x - x, p.z - z)
        if d < best and (p.x - q.x) * hx + (p.z - q.z) * hz > 0.7 * length2(p.x - q.x, p.z - q.z) then
            at, best = i, d
        elseif at ~= nil and d > best + R.TRAIL_NEAR then
            break -- la plus récente
        end
    end
    if at == nil then
        return nil
    end
    local points = {{x = x, z = z}}
    for i = at, 1, -1 do
        local p = trail[i]
        if (p.x - x) * hx + (p.z - z) * hz < -0.3 or #points > 1 then
            points[#points + 1] = {x = p.x, z = p.z}
        end
    end
    if #points < 3 then
        return nil
    end
    local line = newLine(points)
    local last, lx, _, lz, bx, bz = CatchCombinePipeTask.getClearBackRear({vehicle = vehicle, getTrainUnits = CatchCombinePipeTask.getTrainUnits})
    if ADTrafficYieldModule.distanceToPolyline(points, lx, lz) > R.TRAIL_NEAR then
        return nil
    end
    local strictField = CatchCombinePipeTask.approachMode("restrictToField", vehicle) == "strict"
    local strictCrop = CatchCombinePipeTask.approachMode("avoidFruit", vehicle) == "strict"
    local _, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local half, bend = (last.size ~= nil and last.size.width or 2.8) / 2, math.cos(math.rad(R.TRAIL_BEND))
    local wheels = half - R.TRAIL_EDGE
    line.trail, line.free = true, R.BACK + R.EXTRA
    for d = 1, R.BACK + R.EXTRA do
        local s = rear + d
        local px, pz, ux, uz = pointAt(line, s, hx, hz)
        if s > line.length then
            line.free, line.why = d - 1, "bout de ma trace"
        elseif -(ux * bx + uz * bz) < bend then
            line.free, line.why = d - 1, "virage de ma trace"
        elseif strictField and not (AutoDrive.checkIsOnField(px - uz * half, 0, pz + ux * half) and AutoDrive.checkIsOnField(px + uz * half, 0, pz - ux * half)) then
            line.free, line.why = d - 1, "bord du champ"
        elseif strictCrop and (isCropAt(vehicle, px, pz) or isCropAt(vehicle, px - uz * wheels, pz + ux * wheels) or isCropAt(vehicle, px + uz * wheels, pz - ux * wheels)) then
            line.free, line.why = d - 1, "culture"
        end
        if line.free < d then
            break
        end
    end
    return line
end

-- ------------------------------------------------------------------------------------------------------------
-- Dans le passage ?
-- ------------------------------------------------------------------------------------------------------------
-- la bande si la machine est en manœuvre près d'ici, et si l'ensemble est dedans
function R.inside(vehicle, harvester)
    if harvester == nil or harvester.components == nil then
        return nil, false
    end
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local hx, _, hz = getWorldTranslation(harvester.components[1].node)
    if length2(hx - x, hz - z) > R.FAR then
        return nil, false
    end
    local band = R.band(harvester)
    if band == nil then
        return nil, false
    end
    local reach = reachOf(vehicle, band)
    return band, anyOfTrain(vehicle, function(px, pz) return inBand(band, px, pz, reach) end)
end

-- recul de keepAwayFromTurn (WaitForCallTaskFieldPark.lua) devant une arracheuse en demi-tour : nil = pas de recul.
-- Rien si elle a déjà libéré la place dans cette manœuvre, rien sous TURN_LEAST m (à 25 m tout juste, « recul de 0 m »
-- comptait pour le recul du demi-tour), et jamais plus loin que le bord du champ ou la culture (réglages stricts).
-- Autres machines : dist, comme avant.
function R.turnBack(owner, vehicle, harvester, dist)
    if ADRootHarvester == nil or ADRootHarvester.isRoot == nil or not ADRootHarvester.isRoot(harvester) then
        return dist
    end
    local now = g_time or 0
    if dist < R.TURN_LEAST or owner.fpTurnBackAt ~= nil and now - owner.fpTurnBackAt < R.TURN_MS then
        return nil
    end
    owner.fpTurnBackAt = now
    local ok, room = pcall(function()
        return R.isMade(owner, harvester) and 0 or math.min(dist, straightLine(vehicle).free)
    end)
    if not ok then
        return dist
    end
    return room >= R.LEAST and room or nil
end

-- vrai : la benne a déjà reculé pour la manœuvre en cours
function R.isMade(owner, harvester)
    local task = ADFpHarvestSignals ~= nil and ADFpHarvestSignals.taskOf ~= nil and ADFpHarvestSignals.taskOf(harvester) or nil
    return task ~= nil and task.queue ~= nil and owner.fpRoomMade == task.queue
end

-- ------------------------------------------------------------------------------------------------------------
-- Le recul (owner : la tâche en cours, il garde l'état)
-- ------------------------------------------------------------------------------------------------------------
function R.start(owner, vehicle, harvester)
    local band, inside = R.inside(vehicle, harvester)
    if band == nil and harvester ~= nil and (owner.fpRoomRefused ~= nil or owner.fpRoomMade ~= nil) and not AutoDrive:getIsCPTurning(harvester) then
        owner.fpRoomRefused, owner.fpRoomMade = nil, nil -- manœuvre finie
    end
    if not inside or owner.fpRoomRefused == band.key then
        return nil
    end
    local line = straightLine(vehicle)
    local need = needAlong(vehicle, band, line)
    local usual = math.max(R.LEAST, usualBack(vehicle, harvester))
    if math.max(usual, need + R.EXTRA) > line.free or cropBehind(line, math.max(usual, need + R.EXTRA)) then
        local trail = trailLine(vehicle)
        if trail ~= nil then
            local along = needAlong(vehicle, band, trail)
            if math.max(usual, along + R.EXTRA) <= trail.free or trail.free > line.free then
                line, need = trail, along
            end
        end
    end
    local gap = gapToMachine(vehicle, band)
    local short = need > line.free
    if short then
        owner.fpRoomRefused = band.key -- une fois par manœuvre
    end
    local head = string.format("[AD-File] %s: %s en manoeuvre va passer ici (elle est a %.0f m)", vname(vehicle), vname(harvester), gap)
    if line.free < R.LEAST then
        print(string.format("%s, pas de place pour reculer (%s a %.0f m derriere)", head, tostring(line.why or "limite"), line.free))
        return nil
    end
    local room = math.min(line.free, math.max(usual, need + R.EXTRA))
    print(string.format("%s : je recule de %.0f m %s pour liberer son passage avant qu'elle arrive%s", head, room, line.trail and "sur ma trace" or "tout droit",
        short and string.format(" (il en faudrait %s, %s plus loin)", need == math.huge and "plus de " .. R.BACK or string.format("%.0f", need), tostring(line.why or "limite")) or ""))
    owner.fpRoomMade = band.key
    local x, y, z = ADTrafficYieldModule.getPosition(vehicle)
    return {harvester = harvester, line = line, x = x, y = y, z = z, room = room, least = math.min(room, usual), ms = 0, checkAt = R.CHECK_MS, blocked = 0, held = 0, gap = gap, coming = gap < R.NEAR and isComing(vehicle, harvester)}
end

-- m de la ligne jusqu'à la dernière remorque
local function lastAlong(vehicle, line)
    local last, lx, ly, lz = CatchCombinePipeTask.getClearBackRear({vehicle = vehicle, getTrainUnits = CatchCombinePipeTask.getTrainUnits})
    local p, s = line.pts, line.s
    local at, best = 0, math.huge
    for i = 1, #p - 1 do
        local vx, vz = p[i + 1].x - p[i].x, p[i + 1].z - p[i].z
        local l2 = vx * vx + vz * vz
        local t = l2 > 0 and math.max(0, math.min(1, ((lx - p[i].x) * vx + (lz - p[i].z) * vz) / l2)) or 0
        local d = length2(lx - p[i].x - vx * t, lz - p[i].z - vz * t)
        if d < best then
            at, best = s[i] + math.sqrt(l2) * t, d
        end
    end
    return at, ly, last
end

-- point visé : loin derrière dans l'axe, ou sur la trace un peu derrière la remorque
local function targetOf(vehicle, f)
    if f.line.target ~= nil then
        return f.line.target
    end
    local at, ly = lastAlong(vehicle, f.line)
    local x, z = pointAt(f.line, at + R.TRAIL_LOOK, 0, 0)
    return {x = x, y = ly, z = z}
end

-- recul sur sa trace en cours : point à d m derrière la dernière remorque et sens du recul ; nil : pas de recul de ce genre
function R.behindOnTrail(vehicle, d)
    local f = vehicle.ad.fpRoomStep
    if f == nil or f.line.target ~= nil or g_time ~= nil and g_time - f.stepAt > R.CHECK_MS then
        return nil
    end
    if f.alongAt ~= g_time then
        local last
        f.alongAt = g_time
        f.along, _, last = lastAlong(vehicle, f.line)
        f.along = f.along + (last.size ~= nil and last.size.length or 8) / 2
    end
    return pointAt(f.line, f.along + d, 0, 0)
end

-- vrai : la benne recule ; faux : fini (la raison est écrite au journal)
function R.step(vehicle, f, dt)
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local moved, why = length2(x - f.x, z - f.z), nil
    f.ms = f.ms + dt
    if f.ms >= f.checkAt then -- d'après sa vraie place, et la manœuvre peut avoir été recalculée
        f.checkAt = f.ms + R.CHECK_MS
        local band, inside = R.inside(vehicle, f.harvester)
        if band == nil then
            why = "manoeuvre finie"
        elseif not inside and moved >= f.least then
            why = "place liberee"
        end
        f.gap = band ~= nil and gapToMachine(vehicle, band) or math.huge
        f.coming = f.gap < R.NEAR and isComing(vehicle, f.harvester)
    end
    f.blocked = vehicle.ad.collisionDetectionModule:checkReverseCollision() and f.blocked + dt or 0
    if why == nil then
        if moved >= f.room then
            why = "fait"
        elseif ADStrictCrop ~= nil and ADStrictCrop.stopped(vehicle, -1) then
            why = "culture derriere"
        elseif f.blocked > R.BLOCKED then
            why = "obstacle derriere"
        elseif f.ms > R.TIME then
            why = "trop long"
        end
    end
    if why ~= nil then
        print(string.format("[AD-File] %s: recule de %.1f m en %.0f s (%s)%s%s", vname(vehicle), moved, f.ms / 1000, why,
            f.gap < math.huge and string.format(", %s est a %.0f m", vname(f.harvester), f.gap) or "",
            f.held > 0 and string.format(", elle m'a attendue %.0f s", f.held / 1000) or ""))
        return false, why
    end
    if f.coming and f.held < R.HOLD and AutoDrive.holdCPCombine ~= nil then
        f.held = f.held + dt
        AutoDrive:holdCPCombine(f.harvester)
    end
    local sdm = vehicle.ad.specialDrivingModule
    sdm.motorShouldNotBeStopped = false
    sdm.reverseTarget = targetOf(vehicle, f)
    vehicle.ad.fpRoomStep, f.stepAt = f, g_time or 0
    sdm:driveReverse(dt, R.SPEED, 1, vehicle.ad.trailerModule:canBeHandledInReverse())
    return true
end

-- vrai : la benne libère le passage (le reste de la tâche ne tourne pas) ; arrêtée depuis peu : ended
function R.update(owner, vehicle, findHarvester, dt)
    local f = owner.fpRoom
    if f == nil then
        local now = g_time or 0
        if owner.fpRoomAt ~= nil and now < owner.fpRoomAt then
            return false
        end
        owner.fpRoomAt = now + R.CHECK_MS
        f = R.start(owner, vehicle, findHarvester())
        if f == nil then
            return false
        end
        owner.fpRoom = f
        return true, "start"
    end
    local going, why = R.step(vehicle, f, dt)
    if going then
        return true
    end
    owner.fpRoom = nil
    if why == "obstacle derriere" or why == "culture derriere" or why == "trop long" then
        local band = R.band(f.harvester)
        owner.fpRoomRefused = band ~= nil and band.key or nil
    end
    return true, "end"
end

-- une erreur est écrite au journal une fois, la suite habituelle continue
local function try(owner, vehicle, findHarvester, dt)
    local ok, busy, what = pcall(R.update, owner, vehicle, findHarvester, dt)
    if ok then
        return busy, what
    end
    if not owner.fpRoomError then
        owner.fpRoomError = true
        print(string.format("[AD-File] %s: manoeuvre de la machine pas lue (%s)", vname(vehicle), tostring(busy)))
    end
    local was = owner.fpRoom ~= nil
    owner.fpRoom = nil
    owner.fpRoomAt = math.huge
    return was, was and "end" or nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Benne en attente
-- ------------------------------------------------------------------------------------------------------------
local baseUpdateFieldPark = WaitForCallTask.updateFieldPark
function WaitForCallTask:updateFieldPark(dt)
    if self.fpRoom ~= nil or self.state == WaitForCallTask.STATE_WAITING or self.state == WaitForCallTask.STATE_CHECK or self.state == WaitForCallTask.STATE_SEARCHING then
        local vehicle = self.vehicle
        local busy, what = try(self, vehicle, function()
            local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
            return ADFieldPark.findHarvester(vehicle, x, z)
        end, dt)
        if what == "start" then
            ADFieldPark.setParked(vehicle, nil)
            self.parkedSpot, self.fpStay, self.search = nil, nil, nil
            self.state = WaitForCallTask.STATE_BACKING_OFF
        elseif what == "end" then
            self.state = WaitForCallTask.STATE_CHECK
            self.checkTimer = AutoDriveTON:new()
            self:hold(dt)
        end
        if busy then
            return
        end
    end
    return baseUpdateFieldPark(self, dt)
end

-- place gardée après un vidage : pas dans la manœuvre en cours
local baseStayPlace = ADFieldPark.stayPlace
function ADFieldPark.stayPlace(vehicle)
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local _, inside = R.inside(vehicle, ADFieldPark.findHarvester(vehicle, x, z))
    if inside then
        return nil, "dans la manoeuvre de la machine"
    end
    return baseStayPlace(vehicle)
end

-- place cherchée : pas dans la manœuvre en cours
local baseAllowed = ADFieldPark.isSpotAllowed
function ADFieldPark.isSpotAllowed(search, cx, cz, dx, dz, queued)
    if search ~= nil and search.harvester ~= nil then
        local now = g_time or 0
        if search.fpBandAt == nil or now - search.fpBandAt > R.CHECK_MS then
            local ok, band = pcall(R.band, search.harvester)
            search.fpBandAt, search.fpBand = now, ok and band or nil
        end
        local band = search.fpBand
        if band ~= nil and inBand(band, cx, cz, band.half + length2(search.halfW or 1.5, search.halfL or 6) + (WaitForCallTask.SIGNAL_MARGIN or 1)) then
            ADFieldPark.reject = "in the harvester's manoeuvre"
            search.stats = search.stats or {}
            search.stats["harvester manoeuvre"] = (search.stats["harvester manoeuvre"] or 0) + 1
            return false
        end
    end
    return baseAllowed(search, cx, cz, dx, dz, queued)
end

-- ------------------------------------------------------------------------------------------------------------
-- Benne appelée qui attend la fin du demi-tour
-- ------------------------------------------------------------------------------------------------------------
local baseTurnMakeRoom = CatchCombinePipeTask.fpTurnMakeRoom
function CatchCombinePipeTask.fpTurnMakeRoom(task, dt)
    local busy = try(task, task.vehicle, function() return task.combine end, dt)
    if busy then
        return true
    end
    if task.fpTurnBack == nil then
        if task.fpRoomMade ~= nil and R.isMade(task, task.combine) then
            return false -- place déjà faite dans cette manœuvre
        end
    end
    return baseTurnMakeRoom(task, dt)
end
