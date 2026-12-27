-- [morceau] Turn : demi-tour d'approche et chemin direct. Suite de CatchCombinePipeTaskApproach.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.CatchCombinePipeTaskApproach -- [morceau]
local T, log, nameOf, poseOf = fpp.T, fpp.log, fpp.nameOf, fpp.poseOf -- [morceau]

-- vrai : recherche de demi-tour lancée (état APPROACH)
function T:approachStartTurn(s, why)
    if FPClearSense == nil or FPClearSense.simulate == nil or ADTrackMap == nil then
        return false
    end
    if self.approachFailedAt ~= nil and (g_time or 0) - self.approachFailedAt < T.APPROACH_RETRY
        and MathUtil.vector2Length(s.x - self.approachFailedX, s.z - self.approachFailedZ) < 10 then
        return false
    end
    -- angle à tourner de chaque côté pour avoir la machine devant le nez
    local left = s.toMachine > 0 and s.toMachine or 360 + s.toMachine
    local right = 360 - left
    if math.min(left, right) < T.APPROACH_MIN_TURN_DEG then
        return false
    end
    local scan = s.field ~= nil and ADTrackMap.scans[s.field] or nil
    if scan == nil and s.field ~= nil and ADTrackMap.startScan ~= nil then
        pcall(ADTrackMap.startScan, s.field, s.x, s.z) -- carte du champ faite pour les prochaines fois
        scan = nil
    end
    if scan ~= nil and (scan.pass or 0) < 1 then
        scan = nil
    end
    local sides = left <= right and {{1, left}, {-1, right}} or {{-1, right}, {1, left}}
    local cands = {}
    -- rayons : celui de l'ensemble du calcul de trajet d'abord, puis plus serré jusqu'au braquage du tracteur (la
    -- simulation donne la place prise par la remorque à chaque rayon)
    local radii, wb = self:approachRadii()
    if radii == nil then
        return false
    end
    -- demi-tour complet d'abord : la benne repart par où elle est venue. Ensuite seulement la boucle qui s'arrête
    -- le nez vers la machine (elle peut finir face à la culture : APPROACH_EXIT m libres devant sont exigés)
    for pass = 1, 2 do
        for _, radius in ipairs(radii) do
            for lead = 0, T.APPROACH_LEAD_MAX, T.APPROACH_LEAD_STEP do
                for _, pre in ipairs(T.APPROACH_SWINGS) do
                    for _, sd in ipairs(sides) do
                        local direct = math.min(sd[2], 200)
                        if pass == 1 then
                            cands[#cands + 1] = {radius = radius, lead = lead, pre = pre, side = sd[1], turn = T.APPROACH_FULL_TURN}
                        elseif math.abs(direct - T.APPROACH_FULL_TURN) > 20 then
                            cands[#cands + 1] = {radius = radius, lead = lead, pre = pre, side = sd[1], turn = direct}
                        end
                    end
                end
            end
        end
    end
    -- réglages « éviter la culture » et « limité au champ » : Off = permis ; Strict = jamais ; Moyen = respecté
    -- d'abord, et si aucun demi-tour ne tient, comme Off
    local cropMode, fieldMode = T.approachMode("avoidFruit", self.vehicle), T.approachMode("restrictToField", self.vehicle)
    self.approach = {phase = "search", cropMode = cropMode, fieldMode = fieldMode, allowCrop = cropMode == "off", allowOff = fieldMode == "off", s = s, scan = scan, field = s.field, cands = cands, next = 1, cells = {}, obstacles = {}, read = 0,
        t0 = g_time or 0, frames = 0, refused = {}, why = why, wb = wb}
    -- les cases sous l'ensemble à sa place de départ sont libres (il y est)
    local okP, here = pcall(FPClearSense.simulate, self.vehicle, {{0, 1, 0.1}}, 1)
    if okP and type(here) == "table" and here[1] ~= nil then
        local c = ADTrackMap.SCAN_CELL or 2
        local m = T.APPROACH_MARGIN
        for _, p in ipairs(here[1].poses) do
            local dx, dz = math.sin(p.heading), math.cos(p.heading)
            local along = -p.back - m
            while along <= p.front + m + c / 2 do
                local across = (p.offX or 0) - p.halfW - m
                while across <= (p.offX or 0) + p.halfW + m + c / 2 do
                    local x, z = p.x + dx * along + dz * across, p.z + dz * along - dx * across
                    self.approach.cells[math.floor(x / c) * 100000 + math.floor(z / c)] = "ici"
                    across = across + c / 2
                end
                along = along + c / 2
            end
        end
    end
    self.state = T.STATE_APPROACH
    log(self, "demi-tour avant d'aller a %s (%s) : %d places a essayer sur la carte du champ %s (%s), a gauche %.0f deg, a droite %.0f deg, rayons %.1f a %.1f m, reglages : culture %s, champ %s",
        nameOf(self.combine), tostring(why), #cands, tostring(s.field), scan ~= nil and "scan" or "sol lu, pas encore de scan", left, right, radii[1], radii[#radii], cropMode, fieldMode)
    return true
end

-- rayons de boucle à essayer, du plus large au plus serré, et l'empattement
function T:approachRadii()
    local ok, probe, maxDeg, wb = pcall(FPClearSense.simulate, self.vehicle, {{0, 1, 0.1}}, 1)
    if not ok or probe == nil or maxDeg == nil or wb == nil or maxDeg <= 1 then
        return nil
    end
    local tight = wb / math.tan(math.rad(maxDeg * T.APPROACH_STEER))
    local okR, train = pcall(AutoDrive.getDriverRadius, self.vehicle)
    if not okR or train == nil or train <= tight + 0.5 then
        return {tight}, wb
    end
    return {train, (train + tight) / 2, tight}, wb
end

-- une place : boucle simulée puis contrôlée ; rend les points à rouler
function T:approachTryCandidate(a, cand)
    local radius = cand.radius
    local steer = math.deg(math.atan(a.wb / radius))
    local arc = math.rad(cand.turn) * radius
    local legs = {}
    if cand.lead > 0 then
        legs[#legs + 1] = {0, 1, cand.lead}
    end
    if cand.pre > 0 then
        legs[#legs + 1] = {-steer * cand.side, 1, math.rad(cand.pre) * radius}
        arc = math.rad(cand.turn + cand.pre) * radius
    end
    legs[#legs + 1] = {steer * cand.side, 1, arc}
    legs[#legs + 1] = {0, 1, T.APPROACH_EXIT}
    local res = FPClearSense.simulate(self.vehicle, legs, 1)
    if res == nil or #res < 2 then
        return nil, "simulation impossible"
    end
    local ok, why, x, z = self:approachCheckLoop(a, res)
    if not ok then
        return nil, why, x, z
    end
    -- le capteur mesure le départ (obstacle que la carte ne connaît pas)
    if FPClearSense.roll ~= nil then
        local first = legs[1]
        local need = math.min(first[3], 10)
        local okR, free, _, obstacle = pcall(FPClearSense.roll, self.vehicle, first[1], 1, need)
        if okR and free ~= nil and free < need - 0.05 then
            return nil, "capteur : " .. tostring(obstacle or "obstacle") .. string.format(" a %.1f m", free)
        end
    end
    -- roulé : la boucle et APPROACH_STRAIGHT m droits ; le reste de la droite de sortie est seulement contrôlé
    local points = {}
    local stop = (res[#res].s or 0) - (T.APPROACH_EXIT - T.APPROACH_STRAIGHT)
    for i = 2, #res do
        if (res[i].s or 0) > stop + 0.01 then
            break
        end
        local p = res[i].poses[1]
        points[#points + 1] = {x = p.x, y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, p.x, 1, p.z), z = p.z}
    end
    return points, nil, radius, arc
end

function T:approachEnd(found)
    local a = self.approach
    self.approach = nil
    local x, z = poseOf(self.vehicle)
    if found then
        self.approachTurnedAt, self.approachTurnedX, self.approachTurnedZ = g_time or 0, x, z
    else
        self.approachFailedAt, self.approachFailedX, self.approachFailedZ = g_time or 0, x, z
    end
    if a ~= nil and a.phase ~= "wait" then
        self.waitForCheckTimer.elapsedTime = self.retryDelay or T.RETRY_DELAY_MIN -- nouveau calcul tout de suite
    end
    self.state = T.STATE_DELAY_PATHPLANNING
end

function T:updateApproach(dt)
    local a = self.approach
    local v = self.vehicle
    if a == nil then
        self.state = T.STATE_DELAY_PATHPLANNING
        return
    end
    if a.phase == "search" then
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        a.frames = a.frames + 1
        for _ = 1, T.APPROACH_PER_FRAME do
            local cand = a.cands[a.next]
            if cand == nil then
                local parts = {}
                for r, n in pairs(a.refused) do
                    parts[#parts + 1] = string.format("%s %d", r, n)
                end
                -- Moyen : allégé petit à petit, le hors champ d'abord, la culture ensuite
                local relaxOff = a.fieldMode == "moyen" and not a.allowOff
                local relaxCrop = not relaxOff and a.cropMode == "moyen" and not a.allowCrop
                if relaxCrop or relaxOff then
                    log(self, "aucune place de demi-tour jusqu'a %d m en respectant les reglages (%s) : reglage Moyen, nouvel essai avec %s", T.APPROACH_LEAD_MAX,
                        table.concat(parts, ", "), relaxOff and "le hors champ permis" or "la culture permise")
                    a.allowCrop, a.allowOff = a.allowCrop or relaxCrop, a.allowOff or relaxOff
                    a.next, a.refused, a.relaxed = 1, {}, true
                    return
                end
                log(self, "aucune place de demi-tour jusqu'a %d m (%s ; %d images, %d cases lues au sol) : calcul habituel", T.APPROACH_LEAD_MAX,
                    table.concat(parts, ", "), a.frames, a.read)
                self:approachEnd(false)
                return
            end
            a.next = a.next + 1
            local ok, points, why, p3, p4 = pcall(self.approachTryCandidate, self, a, cand)
            if not ok then
                why, points = tostring(points), nil
            end
            if points ~= nil then
                log(self, "demi-tour choisi : %d m tout droit, ecart de %d deg a %s puis boucle a %s de %.0f deg au rayon de %.1f m, %d places essayees en %d images (%d ms), %d cases lues au sol",
                    cand.lead, cand.pre, cand.side > 0 and "droite" or "gauche", cand.side > 0 and "gauche" or "droite", cand.turn + cand.pre, p3 or 0, a.next - 1, a.frames, (g_time or 0) - a.t0, a.read)
                v.ad.drivePathModule:setWayPoints(points)
                a.phase, a.t1, a.still = "turn", g_time or 0, 0
                return
            end
            local short = tostring(why):match("^capteur") and "capteur" or tostring(why)
            a.refused[short] = (a.refused[short] or 0) + 1
            if a.next <= 7 or short == "capteur" then
                log(self, "place a %d m, rayon %.1f m, ecart %d deg, boucle a %s : refusee (%s%s)", cand.lead, cand.radius, cand.pre, cand.side > 0 and "gauche" or "droite", tostring(why),
                    p3 ~= nil and string.format(" vers %.0f,%.0f", p3, p4) or "")
            end
        end
        return
    elseif a.phase == "turn" then
        local now = g_time or 0
        if v.ad.drivePathModule:isTargetReached() then
            log(self, "demi-tour fini en %.0f s, trajet calcule vers %s", (now - a.t1) / 1000, nameOf(self.combine))
            self:approachEnd(true)
            return
        end
        a.still = (v.lastSpeedReal or 0) <= 0.0002 and a.still + dt or 0
        if a.still > T.APPROACH_STUCK or now - a.t1 > T.APPROACH_TURN_TIMEOUT then
            log(self, "demi-tour arrete (%s), calcul habituel", a.still > T.APPROACH_STUCK and "benne a l'arret" or "trop long")
            self:approachEnd(false)
            return
        end
        v.ad.drivePathModule:update(dt)
        return
    end
    -- attente : la machine vient
    v.ad.specialDrivingModule:stopVehicle()
    v.ad.specialDrivingModule:update(dt)
    a.check = (a.check or 0) + dt
    if a.check < T.APPROACH_WAIT_CHECK then
        return
    end
    a.check = 0
    if self:isInCombinePath() then
        self.approach = nil
        self:startClearWay() -- dans sa voie : se dégager (CatchCombinePipeTaskClear.lua)
        return
    end
    local s = self:readSituation()
    local now = g_time or 0
    local why = nil
    if s.dist < T.APPROACH_WAIT_NEAR then
        why = string.format("elle est a %.0f m", s.dist)
    elseif not (s.onItsWay and s.speed > 0.5) then
        why = "elle ne vient plus vers moi"
    elseif now - a.t0 > T.APPROACH_WAIT_MAX then
        why = "attente trop longue"
    end
    if why ~= nil then
        log(self, "fin de l'attente de %s apres %.0f s (%s), trajet calcule", nameOf(self.combine), (now - a.t0) / 1000, why)
        self.approachWaitedAt = now
        self:approachEnd(false)
        self.approachFailedAt = nil
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement dans la tâche
-- ------------------------------------------------------------------------------------------------------------
local baseStartNewPathFinding = T.startNewPathFinding
function T:startNewPathFinding()
    local started = baseStartNewPathFinding(self)
    if not started or not self:approachApplies() then
        return started
    end
    local ok, s = pcall(self.readSituation, self)
    if not ok or s == nil then
        return started
    end
    self:logSituation(s)
    local pf = self.vehicle.ad.pathFinderModule
    if s.case == "B" and self:approachStartTurn(s, s.why) then
        pf:abort()
        self.newPathFindingCounter = math.max(0, (self.newPathFindingCounter or 1) - 1) -- pas un calcul raté
        return false
    end
    if s.case == "C" and (self.approachWaitedAt == nil or (g_time or 0) - self.approachWaitedAt > 5000) then
        pf:abort()
        self.newPathFindingCounter = math.max(0, (self.newPathFindingCounter or 1) - 1)
        self.approach = {phase = "wait", t0 = g_time or 0}
        self.state = T.STATE_APPROACH
        log(self, "%s vient vers moi (%.0f m, %.1f km/h) : pas de demi-tour, je l'attends", nameOf(self.combine), s.dist, s.speed)
        return false
    end
    pf.fpApproach = s.sameField
    pf.fpApproachT0 = g_time or 0
    return started
end

local baseUpdateNoRouteStates = T.updateNoRouteStates
function T:updateNoRouteStates(dt)
    if self.state == T.STATE_APPROACH then
        self:updateApproach(dt)
        return true
    end
    return baseUpdateNoRouteStates(self, dt)
end

-- texte du HUD
local baseGetI18nInfo = T.getI18nInfo
function T:getI18nInfo()
    if self.state == T.STATE_APPROACH then
        local harvester = AbstractTask.getHarvesterI18n(self.combine)
        if self.approach ~= nil and self.approach.phase == "wait" then
            return "$l10n_AD_task_approach_wait; " .. harvester
        end
        return "$l10n_AD_task_approach_turn; " .. harvester
    end
    return baseGetI18nInfo(self)
end

-- aucun trajet à cause d'un virage trop serré au départ : demi-tour cherché tout de suite
local baseTryNoRouteFallbacks = T.tryNoRouteFallbacks
function T:tryNoRouteFallbacks()
    local pf = self.vehicle.ad.pathFinderModule
    if pf.fpSharpStart ~= nil and self:approachApplies() then
        pf.fpSharpStart = nil
        local ok, s = pcall(self.readSituation, self)
        if ok and s ~= nil and s.sameField and not s.coming and self:approachStartTurn(s, "virage trop serre au depart") then
            return true
        end
    end
    return baseTryNoRouteFallbacks(self)
end

local baseOnRouteFound = T.onRouteFound
function T:onRouteFound()
    local pf = self.vehicle.ad.pathFinderModule
    if pf.fpApproachT0 ~= nil then
        log(self, "trajet vers %s trouve en %d ms%s", nameOf(self.combine), (g_time or 0) - pf.fpApproachT0, pf.fpLongTried and " (trajet plus long essaye)" or "")
        pf.fpApproachT0 = nil
    end
    return baseOnRouteFound(self)
end
