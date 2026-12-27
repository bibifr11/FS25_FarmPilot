-- [morceau] Line : attente dans la ligne de la machine. Suite de CatchCombinePipeTaskApproach.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.CatchCombinePipeTaskApproach -- [morceau]
local T, nameOf, poseOf, signedAngle, fieldIdAt, E = fpp.T, fpp.nameOf, fpp.poseOf, fpp.signedAngle, fpp.fieldIdAt, fpp.E -- [morceau]
local meetLog = fpp.meetLog -- [morceau]

-- [FP-DEBUT benne-attend-dans-la-ligne]
-- ============================================================================================================
-- Où la benne attend une arracheuse qui vient finir son rang près d'elle (cas C, bout du rang connu).
-- Vu le 23/12 à 22h16 : elle attendait 53 s là où son demi-tour finissait, en travers, de l'autre côté du rang. La
-- machine arrêtée au bout, il lui restait 148 m de détour et 48 s de route pour venir sous le bras.
-- 1. La place de vidage est connue d'avance : celle de maintenant, reportée au bout du rang (E.meetRow). La benne va
--    l'attendre LINE_BACK m derrière cette place, tournée dans le sens de la machine, LINE_SIDE m plus au large : le
--    bras passe à côté d'elle. Place libre sur toute la longueur de l'ensemble (carte du champ, réglages du joueur).
-- 2. Le trajet vers la place est le calcul habituel. Il ne coupe la ligne de la machine que si l'ensemble a fini de
--    passer LINE_MARGIN s avant elle ; relu en route : benne en retard, elle s'arrête avant la ligne et l'attend là.
-- 3. Machine arrêtée : la benne avance droit jusque sous le bras (petit décalage puis LINE_FLAT m droits), sans calcul.
-- Aucune place, aucun trajet, ou croisement trop juste : elle attend où elle est, comme avant. Lignes [AD-Route].
-- ============================================================================================================
E.LINE_BACK = {32, 38, 26, 44} -- m derrière la place de vidage (le tracteur)
E.LINE_SIDE = {3, 4, 5, 2.5}   -- m plus au large que la place de vidage : la machine passe à plus de 1,5 m d'elle, bras compris
E.LINE_GAP = 0.8               -- m gardés au moins entre le bout du bras et le flanc de la benne
E.LINE_FREE = 0.4              -- m libres autour de l'ensemble à sa place
E.LINE_PLAN_MAX = 10000        -- ms de calcul au plus, toutes places comprises
E.LINE_SPEED = 2.5             -- m/s : vitesse moyenne de la benne comptée pour croiser la machine
E.LINE_START = 3               -- s : démarrage de la benne
E.LINE_MARGIN = 8              -- s entre la fin du passage de la benne et l'arrivée de la machine
E.LINE_MARGIN_ROLL = 2         -- s : la même, relue en route (benne ralentie)
E.LINE_ENTERED = 4             -- m avant que le nez soit dans la ligne de la machine : trop court pour s'arrêter, elle finit de passer
E.LINE_CLEAR = 0.5             -- m gardés au moins entre un coin du tracteur en virage et la machine ou son bras
E.LINE_STOPPED = 1500          -- ms sans bouger : la machine est arrêtée
E.LINE_GONE = 3000             -- ms hors de son rang en roulant : elle ne s'arrête pas ici
E.LINE_WAIT_MAX = 150000       -- ms d'attente au plus
E.LINE_STUCK = 20000           -- ms sans bouger en route : nouveau calcul
E.LINE_FLAT = 8                -- m droits avant la place de vidage
E.LINE_AHEAD = 20              -- m : place de vidage au moins à ça devant la benne
E.LINE_RADIUS = 12             -- m : décalage jamais plus serré
E.LINE_AXIS = 15               -- degrés entre la benne et la machine au plus
E.LINE_TRIES = 2               -- venues dans la ligne au plus par tâche
E.LINE_END = 6                 -- m entre la fin du trajet et la place au plus (le calcul peut se rabattre derrière la machine)

local function unloadMode(task)
    local mode = task.vehicle.ad.modes ~= nil and task.vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
    return mode ~= nil and mode.combine == task.combine and mode or nil
end

local function groundY(x, z)
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
end

-- largeur, avant et arrière de l'ensemble depuis le milieu du tracteur, en ligne droite
function E.lineSize(vehicle)
    local half = (vehicle.size ~= nil and vehicle.size.width or 3) / 2
    for _, unit in ipairs(AutoDrive.getAllUnits(vehicle) or {}) do
        if unit.size ~= nil and unit.size.width ~= nil then
            half = math.max(half, unit.size.width / 2)
        end
    end
    local front = (vehicle.size ~= nil and vehicle.size.length or 6) / 2
    return half, front, math.max(front, AutoDrive.getTractorTrainLength(vehicle, true, false) - front)
end

-- carte du champ pour contrôler une place ou une bande ; « Moyen » y est respecté comme « Strict »
function E.lineMap(self, field)
    return {cells = {}, obstacles = {}, read = 0, field = field, scan = field ~= nil and ADTrackMap ~= nil and ADTrackMap.scans[field] or nil,
        allowCrop = T.approachMode("avoidFruit", self.vehicle) == "off", allowOff = T.approachMode("restrictToField", self.vehicle) == "off"}
end

-- bande de demi-largeur half le long de (ux, uz), de from à to m ; faux, raison, endroit
function E.lineFree(self, a, x, z, ux, uz, half, from, to)
    local along = from
    while true do
        local d = math.min(along, to)
        for _, side in ipairs({-half, 0, half}) do
            local px, pz = x + ux * d + uz * side, z + uz * d - ux * side
            local free, why = self:approachCellFree(a, px, pz)
            if not free and why == "culture" and PathFinderModule.getMapCropAt(px, pz) == 0 and fieldIdAt(px, pz) == a.field then
                free = true -- récoltée depuis le dernier passage de la carte
            end
            if not free then
                return false, why, px, pz
            end
        end
        if along >= to then
            return true
        end
        along = along + 1
    end
end

-- places d'attente libres : une par écart (LINE_SIDE), la première de LINE_BACK qui tient
function E.linePlaces(self, s)
    local m, mode = s.meet, unloadMode(self)
    if mode == nil or mode.getPipeChaseWayPoint == nil or ADTrackMap == nil then
        return nil, "pas de place de vidage connue"
    end
    local p = mode:getPipeChaseWayPoint(0, mode:getDynamicSideChaseOffsetZ_fromDischargeNode(true))
    local rx, rz = p.x - s.mx, p.z - s.mz
    local along, left = rx * s.mdx + rz * s.mdz, rx * s.mdz - rz * s.mdx
    local side, across = left >= 0 and 1 or -1, math.abs(left)
    if across < ADRootHarvester.READ_MIN_X then
        return nil, "bras dans l'axe de la machine"
    end
    local half, front, rear = E.lineSize(self.vehicle)
    local lane = ADRootLane ~= nil and ADRootLane.lane ~= nil and ADRootLane.lane(mode) or nil
    local tip = lane ~= nil and lane.tip or across - half + 0.1
    local a = E.lineMap(self, s.machineField)
    local places, refused = {}, nil
    for _, wide in ipairs(E.LINE_SIDE) do
        local extra = math.max(wide, tip + E.LINE_GAP + half - across)
        for _, back in ipairs(E.LINE_BACK) do
            local d, o = along - back, side * (across + extra)
            local x, z = m.ex + m.ux * d + m.uz * o, m.ez + m.uz * d - m.ux * o
            local free, why, wx, wz = E.lineFree(self, a, x, z, m.ux, m.uz, half + E.LINE_FREE, -rear, front)
            if free then
                places[#places + 1] = {x = x, z = z, back = back, extra = extra}
                break
            end
            refused = refused or string.format("%s vers %.0f,%.0f", tostring(why), wx, wz)
        end
    end
    if #places == 0 then
        return nil, refused or "aucune place"
    end
    return places, nil, {side = side, across = across, along = along, tip = tip, half = half, rear = rear, front = front}
end

-- le trajet, à partir du point first, coupe-t-il la ligne de la machine, bras compris ? Les quatre coins du tracteur sont
-- regardés dans le sens où il roule : son nez dépasse en entrant de travers dans la ligne. nil : non, ou au moins margin s
-- avant elle ; sinon la raison et à combien de m
function E.lineCrossing(self, points, g, first, margin)
    local c = self.combine
    local mx, mz, mdx, mdz = poseOf(c)
    local left, ex, ez, _, ux, uz = E.meetRow(c, mx, mz, mdx, mdz)
    if left == nil then
        ex, ez, ux, uz = mx, mz, mdx, mdz -- plus dans son rang : sa place de maintenant
    end
    local halfLength = (c.size ~= nil and c.size.length or 14) / 2 + 2
    local halfWidth = (c.size ~= nil and c.size.width or 3.5) / 2 + E.LINE_CLEAR
    local at = (mx - ex) * ux + (mz - ez) * uz
    local speed = math.max(g.pace or 5, c.getLastSpeed ~= nil and c:getLastSpeed() or 0) / 3.6 * 1.15
    local x, z = poseOf(self.vehicle)
    local driven, least = 0, nil
    for n = first, #points do
        local p = points[n]
        local length = MathUtil.vector2Length(p.x - x, p.z - z)
        local steps = length > 0.01 and math.ceil(length) or 0
        local dx, dz = (p.x - x) / math.max(length, 0.01), (p.z - z) / math.max(length, 0.01)
        for i = 1, steps do
            local px, pz = x + (p.x - x) * i / steps, z + (p.z - z) * i / steps
            local inside, along = false, math.huge
            for _, corner in ipairs({{g.front, -g.half}, {g.front, g.half}, {-g.front, -g.half}, {-g.front, g.half}, {0, 0}}) do
                local cx, cz = px + dx * corner[1] + dz * corner[2] - ex, pz + dz * corner[1] - dx * corner[2] - ez
                local far, out = cx * ux + cz * uz, (cx * uz - cz * ux) * g.side -- m le long du rang ; m du côté du bras
                if out > -halfWidth and out < g.tip + E.LINE_CLEAR and far > at - halfLength - 2 and far < halfLength + 1 then
                    inside, along = true, math.min(along, far)
                end
            end
            if inside then
                local mine = E.LINE_START + (driven + length * i / steps + g.front + g.rear) / E.LINE_SPEED
                local its = left ~= nil and (along - halfLength - at) / speed or 0
                if its < mine + margin then
                    return string.format("il coupe sa ligne vers %.0f,%.0f : passage fini dans %.0f s, elle y est dans %.0f s", px, pz, mine, math.max(0, its)), driven + length * i / steps
                end
                least = math.min(least or math.huge, its - mine)
            end
        end
        driven, x, z = driven + length, p.x, p.z
    end
    return nil, driven, least
end

function E.linePlan(self)
    local a = self.approach
    a.next = a.next + 1
    local p = a.places[a.next]
    if p == nil then
        return false
    end
    local pf = self.vehicle.ad.pathFinderModule
    pf:reset()
    pf:startPathPlanningTo({x = p.x, y = groundY(p.x, p.z), z = p.z}, {x = a.ux, z = a.uz})
    pf.goingToPipe, pf.pipeCombine, pf.fruitToCheck = true, self.combine, a.fruit
    pf.fpApproach, pf.fpApproachT0, pf.allowPartialPath = true, nil, false
    return true
end

-- vrai : la benne va attendre la machine dans sa ligne (état APPROACH)
function E.lineStart(self, s)
    if (self.fpLineN or 0) >= E.LINE_TRIES then
        return false
    end
    self.fpLineN = (self.fpLineN or 0) + 1
    local ok, places, why, g = pcall(E.linePlaces, self, s)
    if not ok then
        places, why = nil, tostring(places)
    end
    if places == nil then
        meetLog(self, "aucune place pour attendre %s dans sa ligne, au bout de son rang (point %d, %.0f,%.0f) : %s", nameOf(self.combine), s.meet.point, s.meet.ex, s.meet.ez, tostring(why))
        return false
    end
    local pf = self.vehicle.ad.pathFinderModule
    local fruit = pf.fruitToCheck
    pf:abort()
    self.approach = {line = true, phase = "plan", t0 = g_time or 0, places = places, next = 0, g = g, ux = s.meet.ux, uz = s.meet.uz, fruit = fruit, gap = s.routeGap}
    self.state = E.STATE_APPROACH
    local p = places[1]
    meetLog(self, "%s vient (%.0f m, %.1f km/h), bout de son rang (point %d) en %.0f,%.0f dans %.0f s : je vais l'attendre dans sa ligne en %.0f,%.0f, dans son sens, %.0f m derriere la place de vidage et %.1f m plus au large (%d place(s) libre(s))",
        nameOf(self.combine), s.dist, s.speed, s.meet.point, s.meet.ex, s.meet.ez, s.meet.seconds, p.x, p.z, p.back, p.extra, #places)
    E.linePlan(self)
    return true
end

-- pas de place ou pas de trajet : elle attend où elle est, comme avant ; dans la voie de la machine, calcul habituel
function E.lineGiveUp(self, why)
    local a = self.approach
    self.fpLineN = E.LINE_TRIES
    self.vehicle.ad.pathFinderModule:abort()
    meetLog(self, "pas d'attente dans la ligne de %s (%s) : %s", nameOf(self.combine), why, a.gap >= E.APPROACH_LANE and "je l'attends ici" or "calcul habituel")
    if a.gap >= E.APPROACH_LANE then
        self.approach = {phase = "wait", t0 = g_time or 0}
    else
        self.approachWaitedAt = g_time or 0
        self:approachEnd(false)
        self.approachFailedAt = nil
    end
end

-- machine arrêtée : tout droit jusque sous le bras ; nil et la raison si ça ne tient pas
function E.lineDock(self)
    local v, c, mode = self.vehicle, self.combine, unloadMode(self)
    if mode == nil then
        return nil, "machine changee"
    end
    local place, index = mode:getPipeChasePosition(true)
    if place == nil or index == AutoDrive.CHASEPOS_REAR then
        return nil, "pas de place sous le bras"
    end
    local x, z, dx, dz = poseOf(v)
    local mx, mz, ux, uz = poseOf(c)
    return E.lineCurve(self, place, ux, uz, x, z, dx, dz, fieldIdAt(mx, mz))
end

-- la courbe de (x, z), cap (dx, dz), jusqu'à la place de vidage, machine dans le sens (ux, uz) ; nil et la raison sinon.
-- early : machine pas encore là, la ligne droite de la fin n'est pas contrôlée (la même d'où que la benne vienne)
function E.lineCurve(self, place, ux, uz, x, z, dx, dz, field, early)
    local cos, sin = dx * ux + dz * uz, dx * uz - dz * ux
    if cos < math.cos(math.rad(E.LINE_AXIS)) then
        return nil, string.format("benne de travers de %.0f deg", math.deg(math.acos(math.max(-1, math.min(1, cos)))))
    end
    local rest = (place.x - x) * ux + (place.z - z) * uz
    if rest < E.LINE_AHEAD then
        return nil, string.format("place de vidage a %.0f m devant moi, il faut %.0f m", rest, E.LINE_AHEAD)
    end
    local gap, slope = (x - place.x) * uz - (z - place.z) * ux, sin / cos -- écart à la voie, + = à gauche
    local length = rest - E.LINE_FLAT
    -- décalage sans à-coup : même place et même cap au départ, dans l'axe à l'arrivée
    local function shift(t)
        if t >= 1 then
            return 0
        end
        return gap * (1 - t ^ 3 * (10 - 15 * t + 6 * t * t)) + slope * length * (t - t ^ 3 * (6 - 8 * t + 3 * t * t))
    end
    local bend = 0
    for i = 0, 20 do
        local t = i / 20
        bend = math.max(bend, math.abs(gap * (-60 * t + 180 * t ^ 2 - 120 * t ^ 3) + slope * length * (-36 * t + 96 * t ^ 2 - 60 * t ^ 3)) / (length * length))
    end
    if bend > 1 / E.LINE_RADIUS then
        return nil, string.format("%.1f m a gagner vers la machine en %.0f m : virage de %.0f m de rayon", math.abs(gap), length, 1 / bend)
    end
    local half, front = E.lineSize(self.vehicle)
    local a = E.lineMap(self, field)
    if PathFinderModule.forgetMapAround ~= nil then
        PathFinderModule.forgetMapAround((x + place.x) / 2, (z + place.z) / 2, rest / 2 + 5) -- la machine vient d'y passer
    end
    local points, count = {}, math.max(2, math.ceil(rest / 1.5))
    for i = 1, count do
        local d = rest * i / count
        local o = shift(d / length)
        local px, pz = place.x - ux * (rest - d) + uz * o, place.z - uz * (rest - d) - ux * o
        points[i] = {x = px, y = groundY(px, pz), z = pz}
        local free, why, wx, wz = E.lineFree(self, a, px, pz, ux, uz, half, 0, i == count and front or 0)
        if not free and not (early and d > length) then
            return nil, string.format("%s vers %.0f,%.0f", tostring(why), wx, wz)
        end
    end
    points[count] = place
    return points, nil, rest, gap
end

function E.updateLine(self, dt)
    local a, v = self.approach, self.vehicle
    local sdm, pf, now = v.ad.specialDrivingModule, v.ad.pathFinderModule, g_time or 0
    if a.phase == "plan" then
        sdm:stopVehicle()
        sdm:update(dt)
        if not pf:hasFinished() then
            if now - a.t0 > E.LINE_PLAN_MAX then
                E.lineGiveUp(self, "calcul du trajet trop long")
                return
            end
            pf:update(dt)
            return
        end
        local path, p, why = pf:getPath(), a.places[a.next], nil
        if p == nil then
            why = "plus de place"
        elseif path == nil or #path == 0 or pf.partialPath or MathUtil.vector2Length(path[#path].x - p.x, path[#path].z - p.z) > E.LINE_END then
            why = "aucun trajet"
        else
            local cross, length, least = E.lineCrossing(self, path, a.g, 1, E.LINE_MARGIN)
            if cross == nil or a.back then
                if cross ~= nil then
                    length = 0 -- la longueur entière, pas jusqu'au croisement
                    for i = 2, #path do
                        length = length + MathUtil.vector2Length(path[i].x - path[i - 1].x, path[i].z - path[i - 1].z)
                    end
                end
                v.ad.drivePathModule:setWayPoints(path)
                a.phase, a.t1, a.still, a.place = "drive", now, 0, p
                meetLog(self, "trajet de %.0f m vers ma place dans la ligne (%.0f,%.0f), trouve en %d ms%s", length, p.x, p.z, now - a.t0,
                    cross ~= nil and string.format(" ; %s, elle m'attendra s'il le faut", cross)
                    or least ~= nil and string.format(" ; je passe devant %s %.0f s avant elle", nameOf(self.combine), least) or "")
                return
            end
            why = cross
        end
        a.why = why
        if p ~= nil then
            meetLog(self, "place %.0f,%.0f dans la ligne laissee : %s", p.x, p.z, why)
        end
        if not E.linePlan(self) then
            E.lineGiveUp(self, why)
        end
        return
    end
    if a.phase == "drive" then
        if not v.ad.drivePathModule:isTargetReached() then
            a.still = (v.lastSpeedReal or 0) <= 0.0002 and a.still + dt or 0
            if a.still > E.LINE_STUCK then
                meetLog(self, "arretee depuis %.0f s en allant dans la ligne de %s : nouveau calcul", a.still / 1000, nameOf(self.combine))
                self:approachEnd(false)
                self.approachFailedAt = nil
                return
            end
            a.check = (a.check or 0) + dt
            if a.check >= E.MEET_CHECK then
                a.check = 0
                local points, index = v.ad.drivePathModule:getWayPoints()
                local why, distance = nil, nil
                if points ~= nil and index ~= nil and E.meetRow(self.combine, poseOf(self.combine)) ~= nil then
                    why, distance = E.lineCrossing(self, points, a.g, math.max(1, index), E.LINE_MARGIN_ROLL)
                end
                if a.back then
                    E.backPause(self, why)
                elseif why ~= nil and distance > E.LINE_ENTERED then
                    a.gap = math.huge -- elle s'arrête avant sa ligne
                    E.lineGiveUp(self, "en retard : " .. why)
                    return
                end
            end
            v.ad.drivePathModule:update(dt)
            return
        end
        a.phase, a.t2 = "line", now
        local x, z, dx, dz = poseOf(v)
        meetLog(self, "dans la ligne de %s en %.0f,%.0f apres %.0f s, a %.0f deg de son sens : j'attends qu'elle s'arrete", nameOf(self.combine), x, z, (now - a.t1) / 1000,
            math.abs(signedAngle(a.ux, a.uz, dx, dz)))
    end
    sdm:stopVehicle()
    sdm:update(dt)
    local c = self.combine
    local rolling = (c.getLastSpeed ~= nil and c:getLastSpeed() or 0) > 0.5
    a.stopped = rolling and 0 or (a.stopped or 0) + dt
    a.gone = rolling and E.meetRow(c, poseOf(c)) == nil and (a.gone or 0) + dt or 0
    local why = nil
    if a.stopped >= E.LINE_STOPPED then
        local ok, points, reason, rest, gap = pcall(E.lineDock, self)
        if ok and points ~= nil then
            meetLog(self, "%s arretee : j'avance tout droit sous le bras, %.0f m, %.1f m a gagner vers elle (attente de %.0f s dans la ligne)", nameOf(c), rest, math.abs(gap), (now - a.t2) / 1000)
            pf:abort()
            self.approach, self.approachWaitedAt = nil, now
            self.wayPoints, self.routeIsPartial = points, false
            v.ad.drivePathModule:setWayPoints(points)
            self.state = E.STATE_DRIVING
            return
        end
        why = "arretee, mais pas tout droit : " .. tostring(ok and reason or points)
        if E.standAgain(self, why) then
            return
        end
    elseif a.gone >= E.LINE_GONE then
        why = "elle a quitte son rang sans s'arreter"
    elseif now - a.t2 > (a.waitMax or E.LINE_WAIT_MAX) then
        why = "attente trop longue"
    end
    if why ~= nil then
        meetLog(self, "fin de l'attente de %s dans la ligne apres %.0f s (%s), trajet calcule", nameOf(c), (now - a.t2) / 1000, why)
        self.approachWaitedAt = now
        self:approachEnd(false)
        self.approachFailedAt = nil
    end
end

local baseUpdateApproachLine = E.updateApproach
function E:updateApproach(dt)
    if self.approach ~= nil and self.approach.line then
        E.updateLine(self, dt)
        return
    end
    return baseUpdateApproachLine(self, dt)
end

local baseGetI18nInfoLine = E.getI18nInfo
function E:getI18nInfo()
    if self.state == E.STATE_APPROACH and self.approach ~= nil and self.approach.line then
        return (self.approach.phase == "line" and "$l10n_AD_task_approach_line_wait; " or "$l10n_AD_task_approach_line_go; ") .. AbstractTask.getHarvesterI18n(self.combine)
    end
    return baseGetI18nInfoLine(self)
end
-- [FP-FIN benne-attend-dans-la-ligne]
fpp.unloadMode = unloadMode -- [morceau]
