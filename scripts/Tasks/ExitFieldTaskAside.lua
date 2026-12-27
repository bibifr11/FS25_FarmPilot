-- ============================================================================================================
-- FarmPilot : ExitFieldTaskAside.lua
-- Benne de récolte qui sort du champ : un obstacle devant, elle passe à côté sans s'arrêter.
--
-- D'où ça vient (27/12, 1.8.5.1) : l'écart en roulant (AvoidModule.lua) n'existe que sur le réseau de routes. Dans un champ, un
-- poteau ou un engin arrêté sur le trajet arrêtait la benne.
--
-- Règle :
-- - pendant la sortie, les RANGE m à venir sont joués comme le tracteur les roule, remorque derrière, et comparés à ce que les
--   capteurs voient (FPScanSense.ahead) toutes les EVERY ms ;
-- - quelque chose touche : le même trajet est essayé décalé, à gauche et à droite, du plus petit écart au plus grand. Un côté
--   est pris s'il est libre pour le tracteur et pour la remorque : obstacles, culture, bord du champ, autre champ, pente ;
-- - le trajet décalé remplace l'ancien sans arrêt, et y revient une fois l'obstacle passé ;
-- - aucun côté : elle ralentit en continuant de chercher, s'arrête avant l'obstacle et recalcule la sortie (TRIES fois au même
--   endroit ; ensuite les capteurs d'angles seuls l'arrêtent) ;
-- - un engin qui roule n'est pas évité : les capteurs freinent et il passe.
-- Le réseau de routes garde son propre écart. Pas dans la vigne, ni pour les bennes d'ensileuse.
--
-- Branché par : ExitFieldTask:updateExitDriving, :onExitRouteSet, ADDrivePathModule:applyDrivingModulesSpeedLimit. Après
-- ExitFieldTaskBack.lua. Textes : UnloaderStateTexts.lua. Lignes [AD-Exit].
-- ============================================================================================================
ADExitAside = {}
local A = ADExitAside
A.RANGE = 20         -- m de trajet regardés devant
A.EVERY = 250        -- ms entre deux contrôles
A.CLEAR = 0.15       -- m autour de l'ensemble : en dessous, le trajet est changé
A.ROOM = {0.3, 0.15} -- m gardés avec l'obstacle en passant à côté : le premier d'abord
A.CROP = 0.2         -- m gardés avec la culture debout en passant à côté : le tracteur ne suit pas le trait au cm près
A.OFFSETS = {0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 5, 6, 7} -- m d'écart essayés : le dernier contourne une machine arrêtée en travers
A.POINT = 1          -- m entre deux points du trajet décalé
A.RAMP = 5           -- m au moins pour s'écarter, et pour revenir
A.RAMP_LEAST = 3     -- m : retour au plus court, quand la route est tout près
A.BEFORE = 1         -- m : tout l'écart est fait avant l'obstacle
A.AFTER = 1          -- m de plus que l'ensemble, avant de revenir
A.STOP = 2.5         -- m : arrêt à cette distance
A.SOFT = 0.8         -- m/s² : freinage compté
A.SLOW = 3           -- km/h au moins tant que l'arrêt n'est pas atteint
A.ROLLING = 1        -- km/h : un engin plus rapide n'est pas évité
A.STILL = 1000       -- ms arrêtée avant de recalculer
A.TRIES = 2          -- nouveaux calculs au même endroit
A.SAME = 10          -- m : même endroit
A.FORGET = 60000     -- ms : après, l'endroit est essayé de nouveau

local fpp = FarmPilotParts.StrictCropModule
local D, within, posesOf, asDriven = ADTrackDrive, fpp.within, fpp.posesOf, fpp.asDriven

local function length2(x, z)
    return MathUtil.vector2Length(x, z)
end

local function nameOf(vehicle)
    return tostring(vehicle.getName ~= nil and vehicle:getName() or "?")
end

-- benne d'arracheuse ou de moissonneuse, hors vigne
function A.applies(vehicle)
    local harvester = vehicle.ad.lastHarvester
    return FPScanSense ~= nil and FPScanSense.ahead ~= nil and FPClearSense ~= nil and ExitFieldTask.isCombineUnloader(vehicle)
        and not (harvester ~= nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.isStraddle ~= nil and ADFieldWorkMode.isStraddle(harvester) == true)
end

-- ------------------------------------------------------------------------------------------------------------
-- Le trajet joué
-- ------------------------------------------------------------------------------------------------------------
-- places de l'ensemble tous les S.ROLL m, sur reach m ; et m roulés avant la culture, si elle est touchée
local function drive(vehicle, E, points, index, reach)
    local steer = FPCornerSense ~= nil and FPCornerSense.steer ~= nil and FPCornerSense.steer(vehicle) or 0
    local bend = math.tan(math.rad(steer)) / E.parts[1].wb
    local pose = posesOf(E)
    local list = {}
    local function keep()
        local c = {}
        for i = 1, #pose do
            c[i] = pose[i]
        end
        list[#list + 1] = c
    end
    keep()
    local _, _, _, _, crop = asDriven(vehicle, E, pose, points, index, bend, math.max(1, math.abs(vehicle.lastSpeedReal or 0) * 1000), reach, keep)
    return list, crop
end

-- fn avec les règles des bennes ; noCrop : la culture ne compte pas (réglage Off ou Moyen, le trajet la traverse déjà)
local function onGround(vehicle, noCrop, fn)
    return within(vehicle, function()
        if not noCrop then
            return fn()
        end
        local cropAt = PathFinderModule.getMapCropAt
        PathFinderModule.getMapCropAt = function() return 0 end
        local ok, result = pcall(fn)
        PathFinderModule.getMapCropAt = cropAt
        if not ok then
            error(result, 0)
        end
        return result
    end)
end

-- m de la carrosserie hors du champ ; nil : sur un autre champ
local function offField(pf, cache, E, pose)
    local out = 0
    for i, p in ipairs(E.parts) do
        local b = p.box
        for _, lz in ipairs({b.cz + b.hl, b.cz, b.cz - b.hl}) do
            for _, lx in ipairs({b.cx - b.hw, b.cx + b.hw}) do
                local x, z = fpp.toWorld(pose[i], lx, lz)
                local off = D.offField(cache, x, z)
                if off == 0 and not pf:isFieldPositionAllowed(x, z, true) then
                    return nil
                end
                out = math.max(out, off)
            end
        end
    end
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- Le trajet décalé
-- ------------------------------------------------------------------------------------------------------------
-- la suite du trajet hors du réseau de routes, depuis le tracteur : liste de {x, z, s, p}, s en m, p : point d'origine suivant
local function ahead(vehicle, points, index)
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local line = {{x = x, z = z, s = 0, p = points[index]}}
    for i = index, #points do
        local p = points[i]
        if p.id ~= nil and p.isPathFinderPoint ~= true or p.cornerReverse ~= nil or p.endManoeuvre ~= nil then -- route, ou manœuvre
            break
        end
        local l = length2(p.x - x, p.z - z)
        if l > 0.05 then
            line[#line + 1] = {x = p.x, z = p.z, s = line[#line].s + l, p = p, i = i}
            x, z = p.x, p.z
        end
    end
    return line
end

-- x, z à s m, et point d'origine suivant
local function at(line, s, k)
    k = k or 2
    while k < #line and line[k].s < s do
        k = k + 1
    end
    local a, b = line[k - 1], line[k]
    local t = math.max(0, math.min(1, (s - a.s) / (b.s - a.s)))
    return a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t, k
end

-- trajet décalé de offset m (gauche : positif), tout l'écart entre full et back ; nil : la route est trop près pour s'écarter.
-- Rend les points, et le m où il est revenu
local function shifted(vehicle, points, index, offset, full, back)
    local line = ahead(vehicle, points, index)
    if #line < 2 then
        return nil
    end
    local radius = 1.3 * (tonumber(vehicle.maxTurningRadius) ~= nil and vehicle.maxTurningRadius > 1 and vehicle.maxTurningRadius or AutoDrive.getDriverRadius(vehicle))
    local ramp = math.max(A.RAMP, math.pi * math.sqrt(radius * math.abs(offset) / 2))
    local stop = math.min(back + ramp, line[#line].s) -- la route est trop près : elle revient plus vite, le trajet joué dit si ça passe
    if stop - back < A.RAMP_LEAST then
        back = stop - A.RAMP_LEAST
        if back < A.RAMP_LEAST then
            return nil
        end
        full = math.min(full, back)
    end
    local start = math.max(0, full - ramp)
    ramp = stop - back
    local list = {}
    for i = 1, index - 1 do
        list[i] = points[i]
    end
    local k = 2
    for s = A.POINT, stop, A.POINT do
        local x, z
        x, z, k = at(line, s, k)
        local ax, az = at(line, math.max(0, s - 1.5))
        local bx, bz = at(line, math.min(line[#line].s, s + 1.5))
        local l = math.max(0.01, length2(bx - ax, bz - az))
        local part = 1
        if s < full then
            part = s <= start and 0 or (1 - math.cos(math.pi * (s - start) / (full - start))) / 2
        elseif s > back then
            part = (1 + math.cos(math.pi * (s - back) / ramp)) / 2
        end
        local p = {}
        for key, v in pairs(line[k].p) do
            p[key] = v
        end
        p.x, p.z = x + (bz - az) / l * offset * part, z - (bx - ax) / l * offset * part
        p.y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, p.x, 1, p.z)
        list[#list + 1] = p
    end
    local count = #list
    for i = index, #points do
        local later = i >= (line[k].i or index)
        if later and (line[k].i ~= i or line[k].s > stop + 0.3) then
            list[#list + 1] = points[i]
        end
    end
    return list, stop, count
end

-- m du devant du tracteur à l'arrière de la dernière remorque
local function trainLength(E)
    local t, last = E.parts[1], E.parts[#E.parts]
    local fx, fz = fpp.toWorld({t.x, t.z, t.h}, 0, t.box.cz + t.box.hl)
    local rx, rz = fpp.toWorld({last.x, last.z, last.h}, 0, last.box.cz - last.box.hl)
    return length2(fx - rx, fz - rz)
end

-- pourquoi ce trajet décalé est refusé ; nil : libre
local function refused(vehicle, scan, E, list, index, reach, room, allowed)
    local pf = vehicle.ad.pathFinderModule
    local poses, crop = drive(vehicle, E, list, index, reach)
    if crop ~= nil then
        return "culture"
    end
    if scan:poses(poses, 1, #poses, room) ~= nil then
        return "obstacle"
    end
    local cache, job = {off = {}}, {pf = pf, E = E, hits = 0}
    for i = 2, #poses, 2 do
        local out = offField(pf, cache, E, poses[i])
        if out == nil or out > allowed then
            return "bord du champ"
        end
        if i * ADStrictCrop.ROLL > A.RANGE / 2 and not D.free(job, poses[i]) then -- plus loin que la lecture
            return "obstacle"
        end
        if i > 4 and pf:checkSlopeAngle(poses[i - 4][1][1], poses[i - 4][1][2], poses[i][1][1], poses[i][1][2]) then
            return "pente"
        end
    end
    for i = 2, #poses do
        if ADTrackExit.onCrop(E, poses[1], poses[i], A.CROP, A.CROP + 0.1) then
            return "culture"
        end
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- En roulant
-- ------------------------------------------------------------------------------------------------------------
-- le trajet touche-t-il ce que les capteurs voient ? "culture" : hors Strict, il la traverse. Sinon nil, ou {m, name, kind, part}, x et z du tracteur à cet endroit
local function look(vehicle, scan, E, points, index)
    local poses, crop = drive(vehicle, E, points, index, A.RANGE)
    if crop ~= nil and not ADStrictCrop.applies(vehicle) then
        return "culture"
    end
    local n, name, kind, part, kmh = scan:poses(poses, 1, #poses, A.CLEAR)
    if n == nil or kmh ~= nil and kmh > A.ROLLING or kind == "vivant" then
        return nil
    end
    local pf, cache, out = vehicle.ad.pathFinderModule, {off = {}}, D.GRASS
    for i = 1, #poses, 4 do -- le trajet d'origine en sort plus : la sortie elle-même
        out = math.max(out, offField(pf, cache, E, poses[i]) or 0)
    end
    return {m = (n - 1) * ADStrictCrop.ROLL, name = name, kind = kind, part = part, out = out, x = poses[n][1][1], z = poses[n][1][2]}
end

-- un écart essayé à cette image ; le même écart à gauche puis à droite, du plus petit au plus grand
local function try(vehicle, a, scan, E)
    local dpm, hit = vehicle.ad.drivePathModule, a.hit
    local n = #A.OFFSETS * 2
    local room = A.ROOM[math.floor(a.try / n) + 1]
    if room == nil then
        return false, "aucun cote libre"
    end
    local k = a.try % n
    a.try = a.try + 1
    local offset = A.OFFSETS[math.floor(k / 2) + 1] * (k % 2 == 0 and 1 or -1)
    local d, length = math.max(0, hit.m - length2(E.parts[1].x - a.x, E.parts[1].z - a.z)), trainLength(E)
    local early = hit.part == "remorque" and length / 2 or 0 -- la remorque touche : l'écart plus tôt
    local list, stop, count = shifted(vehicle, dpm.wayPoints, dpm:getCurrentWayPointIndex(), offset, math.max(1, d - early - A.BEFORE), d + length + A.AFTER)
    if list == nil then
        a.why[offset] = "route trop pres"
        return nil
    end
    local why = refused(vehicle, scan, E, list, dpm:getCurrentWayPointIndex(), math.max(stop, d) + length + A.AFTER, room, hit.out)
    if why ~= nil then
        a.why[offset] = why
        return nil
    end
    dpm.wayPoints = list
    dpm.minDistanceToNextWp = math.huge
    a.past, a.side, a.search, a.none = list[count], offset > 0 and "gauche" or "droite", nil, nil
    print(string.format("[AD-Exit] %s: %s (%s) devant a %.1f m : je passe a cote par la %s, ecart %.1f m, sans m'arreter", nameOf(vehicle), tostring(hit.name),
        tostring(hit.kind), d, a.side, math.abs(offset)))
    return true
end

local function whyText(a)
    local n, out = {}, {}
    for offset, why in pairs(a.why) do
        local k = (offset > 0 and "gauche " or "droite ") .. why
        n[k] = (n[k] or 0) + 1
    end
    for k, v in pairs(n) do
        out[#out + 1] = k .. " x" .. v
    end
    table.sort(out)
    return table.concat(out, ", ")
end

-- arrêtée devant : la sortie est recalculée d'ici ; faux : assez essayé à cet endroit
local function planAgain(task, a)
    local now, b = g_time or 0, task.fpAsideStop
    if b == nil or now < b.t or now - b.t > A.FORGET or length2(b.x - a.hit.x, b.z - a.hit.z) > A.SAME then
        b = {x = a.hit.x, z = a.hit.z, n = 0}
        task.fpAsideStop = b
    end
    b.n, b.t = b.n + 1, now
    if b.n > A.TRIES then
        return false
    end
    print(string.format("[AD-Exit] %s: pas la place de passer a cote de %s (%s), arret et nouveau calcul de la sortie (%d/%d)", nameOf(task.vehicle), tostring(a.hit.name),
        whyText(a), b.n, A.TRIES))
    task.candidates = nil
    task.vehicle.ad.fpNearestExit = nil
    task.fpAside = nil
    task.state = ExitFieldTask.STATE_DELAY_PATHPLANNING
    return true
end

local function givenUp(task, hit)
    local b, now = task.fpAsideStop, g_time or 0
    return b ~= nil and b.n > A.TRIES and now >= b.t and now - b.t < A.FORGET and length2(b.x - hit.x, b.z - hit.z) < A.SAME
end

-- vrai : l'image est prise (arrêt, ou nouveau calcul)
function A.tick(task, dt)
    local vehicle = task.vehicle
    local dpm, now = vehicle.ad.drivePathModule, g_time or 0
    local index = dpm:getCurrentWayPointIndex()
    if dpm.wayPoints == nil or dpm.wayPoints[index] == nil or dpm:getIsReversing() then
        return false
    end
    local scan = FPScanSense.ahead(vehicle)
    if not scan then
        return false
    end
    local a = task.fpAside
    if a == nil then
        a = {t = -A.EVERY, why = {}}
        task.fpAside = a
    end
    if a.past ~= nil then -- revenue sur son trajet
        local before = false
        for i = index, math.min(#dpm.wayPoints, index + 80) do
            before = before or dpm.wayPoints[i] == a.past
        end
        if not before then
            a.past, a.side = nil, nil
        end
    end
    if a.search then
        local ok = onGround(vehicle, a.noCrop, function() return try(vehicle, a, scan, FPClearSense.read(vehicle)) end)
        if ok == false then
            a.search, a.none = nil, true
        end
    elseif now < a.t or now - a.t >= A.EVERY then
        a.t = now
        local function see()
            return look(vehicle, scan, FPClearSense.read(vehicle), dpm.wayPoints, index)
        end
        a.noCrop = nil
        local hit = onGround(vehicle, false, see)
        if hit == "culture" then
            a.noCrop = true
            hit = onGround(vehicle, true, see)
        end
        if hit ~= nil and not givenUp(task, hit) then
            local x, _, z = getWorldTranslation(vehicle.components[1].node)
            a.hit, a.x, a.z, a.try, a.search, a.why, a.left = hit, x, z, 0, true, {}, hit.m
        else
            a.hit, a.none = nil, nil
        end
    end
    if (a.none or a.search) and a.hit ~= nil then -- elle freine déjà pendant qu'elle cherche, si l'obstacle est tout près
        local x, _, z = getWorldTranslation(vehicle.components[1].node)
        a.left = a.hit.m - length2(x - a.x, z - a.z)
        if a.left <= A.STOP then
            vehicle.ad.specialDrivingModule:stopVehicle()
            vehicle.ad.specialDrivingModule:update(dt)
        end
        a.still = (vehicle.lastSpeedReal or 0) < 0.0002 and (a.still or 0) + dt or 0 -- arrêtée ici, ou plus tôt par ses capteurs
        if a.none and a.still > A.STILL then
            a.still = 0
            planAgain(task, a)
            return true
        end
        return a.left <= A.STOP
    end
    return false
end

-- km/h au plus devant un obstacle sans côté libre ; nil : rien
function A.limit(vehicle)
    local task = vehicle.ad.taskModule:getActiveTask()
    local a = task ~= nil and task.fpAside or nil
    if a == nil or not (a.none or a.search) or a.hit == nil or a.left == nil or task.state ~= ExitFieldTask.STATE_DRIVING then
        return nil
    end
    return math.max(A.SLOW, 3.6 * math.sqrt(2 * A.SOFT * math.max(0, a.left - A.STOP)))
end

local baseDriving = ExitFieldTask.updateExitDriving
function ExitFieldTask:updateExitDriving(dt)
    if baseDriving(self, dt) then
        return true
    end
    if self.vehicle.ad.drivePathModule:isTargetReached() or not A.applies(self.vehicle) then
        return false
    end
    return A.tick(self, dt)
end

local baseRouteSet = ExitFieldTask.onExitRouteSet
function ExitFieldTask:onExitRouteSet(...)
    self.fpAside = nil
    return baseRouteSet(self, ...)
end

local baseLimit = ADDrivePathModule.applyDrivingModulesSpeedLimit
function ADDrivePathModule:applyDrivingModulesSpeedLimit(dt)
    baseLimit(self, dt)
    local limit = A.limit(self.vehicle)
    if limit ~= nil then
        self.speedLimit = math.min(self.speedLimit, limit)
    end
end
