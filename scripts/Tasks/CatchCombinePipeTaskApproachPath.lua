-- [morceau] Path : recherche de trajet vers la machine. Suite de CatchCombinePipeTaskApproach.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.CatchCombinePipeTaskApproach -- [morceau]
local T, nameOf, poseOf, fieldIdAt, E = fpp.T, fpp.nameOf, fpp.poseOf, fpp.fieldIdAt, fpp.E -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- 3. Calcul du trajet : pas de cascade de grilles dans le champ de la machine
-- ------------------------------------------------------------------------------------------------------------
local baseReset = PathFinderModule.reset
function PathFinderModule:reset(...)
    self.fpApproach, self.fpApproachT0, self.fpSharpStart, self.fpLongTried, self.fpLongZone = nil, nil, nil, nil, nil
    self.fpKept, self.fpUseKept = nil, nil
    return baseReset(self, ...)
end

-- cases de APPROACH_FINEST m au plus fin
local baseGridSteps = PathFinderModule.gridSteps
function PathFinderModule:gridSteps()
    local n = baseGridSteps(self)
    if self.fpApproach then
        for step = 1, n do
            if self:getGridScale(step) * (self.realTurnRadius or 0) <= T.APPROACH_FINEST + 0.01 then
                return step
            end
        end
    end
    return n
end

-- appelé par PathFinderModuleVerify.lua quand le trajet a un virage trop serré ; vrai = traité ici
function PathFinderModule:fpApproachSharp(sharp)
    if not self.fpApproach or self.wayPoints == nil then
        return false
    end
    local index = math.max(1, math.min(self.firstSharpIndex or 1, #self.wayPoints))
    local along = 0
    for i = 2, index do
        along = along + MathUtil.vector2Length(self.wayPoints[i].x - self.wayPoints[i - 1].x, self.wayPoints[i].z - self.wayPoints[i - 1].z)
    end
    local p = self.wayPoints[index]
    local radius = self.realTurnRadius or self.minTurnRadius
    if along <= 2 * radius then
        print(string.format("[AD-Approche] %s: virage trop serre a %.0f m du depart (vers %.0f,%.0f) : la benne n'est pas dans le bon sens, pas de grille plus fine, demi-tour d'abord",
            self:getLogName(), along, p.x, p.z))
        self.fpSharpStart = {x = p.x, z = p.z}
        self:abort()
        self.smoothStep = 3
        return true
    end
    if not self.fpLongTried then
        self.fpLongTried = true
        self.fpLongZone = {x = p.x, z = p.z, radius = radius, byCenter = true}
        self.blockedZones = self.blockedZones or {}
        table.insert(self.blockedZones, self.fpLongZone)
        print(string.format("[AD-Approche] %s: trajet court refuse (virage trop serre a %.0f m du depart, vers %.0f,%.0f) : essai d'un trajet plus long qui evite ce virage",
            self:getLogName(), along, p.x, p.z))
        self.isFinished = false
        self:autoRestart()
        return true
    end
    return false
end

-- le trajet plus long n'existe pas : zone retirée, le trajet court revient (roulé jusqu'avant le virage)
local baseExtendRange = PathFinderModule.extendRangeIfTooFar
function PathFinderModule:extendRangeIfTooFar(...)
    if self.fpApproach and self.fpLongZone ~= nil then
        for i = #(self.blockedZones or {}), 1, -1 do
            if self.blockedZones[i] == self.fpLongZone then
                table.remove(self.blockedZones, i)
            end
        end
        if self.blockedZones ~= nil and #self.blockedZones == 0 then
            self.blockedZones = nil
        end
        self.fpLongZone = nil
        print(string.format("[AD-Approche] %s: pas de trajet plus long, retour au trajet court", self:getLogName()))
        self:autoRestart()
        return true
    end
    return baseExtendRange(self, ...)
end
-- [FP-FIN benne-approche-machine]

-- [FP-DEBUT benne-trajet-garde]
-- ============================================================================================================
-- Trajet gardé en réserve. Journal du 23/12, 21:30:07 à 21:37:06 (champ 56) : 30 fois, un trajet entier, contrôlé
-- (culture, bord du champ, obstacles) et sans virage trop serré, est refusé pour ses petits angles (« zigzag »,
-- PathFinderModuleVerify.lua) ; la grille plus fine échoue ensuite à chaque fois et la benne n'a plus de trajet.
-- Règle : ce trajet est gardé, avec le moins d'angles. La grille plus fine donne un trajet entier : il passe avant.
-- Elle ne donne rien, ou seulement un bout de trajet : la benne part avec le trajet gardé.
-- ============================================================================================================
-- appelé par PathFinderModuleVerify.lua (branche « zigzag ») ; angles : petits angles gardés
function PathFinderModule:fpKeepRoute(angles)
    if not self.fpApproach or self.partialPath or self.wayPoints == nil or #self.wayPoints < 2
        or (self.fpKept ~= nil and self.fpKept.angles <= angles) then
        return
    end
    -- les virages ont été arrondis depuis le contrôle : le trajet tel qu'il serait roulé est contrôlé une fois de plus
    local bad, reason = self:findBlockedStretch()
    if bad ~= nil then
        local p = self.wayPoints[bad]
        print(string.format("[AD-Approche] %s: trajet entier en cases de %.1f m pas garde en reserve : %s vers %.0f,%.0f une fois les virages arrondis", self:getLogName(), self.minTurnRadius, tostring(reason), p.x, p.z))
        return
    end
    local points = {}
    for i, p in ipairs(self.wayPoints) do
        points[i] = p
    end
    self.fpKept = {points = points, angles = angles, size = self.minTurnRadius}
end

local function takeKept(pf, why)
    local kept = pf.fpKept
    pf.fpKept, pf.fpSharpStart = nil, nil
    pf.wayPoints = kept.points
    pf.partialPath, pf.completelyBlocked = false, false
    local first, last = kept.points[1], kept.points[#kept.points]
    print(string.format("[AD-Approche] %s: %s : le trajet entier en cases de %.1f m est pris (%d points, %d petits angles, aucun virage trop serre, %.0f,%.0f -> %.0f,%.0f)",
        pf:getLogName(), why, kept.size or 0, #kept.points, kept.angles, first.x, first.z, last.x, last.z))
end

local baseCheckSmoothed = PathFinderModule.checkSmoothedPath
function PathFinderModule:checkSmoothedPath()
    if self.fpUseKept then
        self.fpUseKept = nil
        return false -- déjà contrôlé quand il a été gardé
    end
    local stop = baseCheckSmoothed(self)
    if self.fpKept == nil or not self.isFinished then
        return stop -- rien en réserve, ou la recherche continue
    end
    if self.partialPath or (stop and #(self.wayPoints or {}) == 0) then
        takeKept(self, self.partialPath and "seulement un bout de trajet en cases plus fines" or "trajet refuse en cases plus fines")
        self.smoothStep = 2 -- la fin du trajet (la place le long de la machine) reste à ajouter
        return false
    end
    self.fpKept = nil
    return stop
end

-- aucun chemin dans la grille la plus fine
local baseExtendKept = PathFinderModule.extendRangeIfTooFar
function PathFinderModule:extendRangeIfTooFar(...)
    if self.fpApproach and self.fpKept ~= nil and (self.gridScaleStep or 0) >= self:gridSteps() then
        takeKept(self, "pas de chemin en cases plus fines")
        self.fpUseKept = true
        self.isFinished, self.smoothDone, self.dubinsDone = true, false, false
        self.smoothStep, self.smoothIndex, self.filteredIndex, self.filteredWPs = 2, 1, 1, {}
        return true
    end
    return baseExtendKept(self, ...)
end
-- [FP-FIN benne-trajet-garde]
E.APPROACH_SLIDE_STEP = 2  -- m entre deux places d'alignement essayées
E.APPROACH_SLIDE_BOX = 4.5 -- m : demi-côté de la place contrôlée (case la plus large du calcul)

for _, name in ipairs({"approachApplies", "approachMachineRoute", "readSituation", "logSituation", "approachCellKind", "approachCellObstacle",
    "approachCellFree", "approachCheckLoop", "approachStartTurn", "approachRadii", "approachTryCandidate", "updateApproach"}) do
    E[name] = T[name]
end

-- la place peut recevoir la benne : pas d'obstacle sur APPROACH_SLIDE_BOX m autour, et dans le champ de la machine
-- quand le réglage « limité au champ » est Strict
local function slidePlaceFree(x, z, field, strictField)
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
    local h = E.APPROACH_SLIDE_BOX
    ADTrackMap.scanHits = 0
    overlapBox(x, y + 1.5, z, 0, 0, 0, h, 1.2, h, "scanHit", ADTrackMap, AutoDrive.collisionMaskTerrain, true, true, true, true)
    if ADTrackMap.scanHits > 0 then
        return false, "obstacle"
    end
    if strictField then
        for _, o in ipairs({{0, 0}, {h, 0}, {-h, 0}, {0, h}, {0, -h}}) do
            if fieldIdAt(x + o[1], z + o[2]) ~= field then
                return false, "hors du champ"
            end
        end
    end
    return true
end

local baseToPipeApproach = PathFinderModule.startPathPlanningToPipe
function PathFinderModule:startPathPlanningToPipe(combine, ...)
    self.fpPipeStarts = (self.fpPipeStarts or 0) + 1
    self.fpSlideFor = combine
    local ok, r = pcall(baseToPipeApproach, self, combine, ...)
    self.fpSlideFor = nil
    if not ok then
        error(r, 0)
    end
    return r
end

local baseToApproach = PathFinderModule.startPathPlanningTo
function PathFinderModule:startPathPlanningTo(targetPoint, targetVector, ...)
    local c = self.fpSlideFor
    self.fpSlideFor = nil -- la première place demandée seulement (la place d'alignement)
    -- place derrière la machine (pas à côté de la goulotte) : jamais avancée, elle tomberait contre la machine
    local mode = self.vehicle.ad.modes ~= nil and self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local rear = mode == nil or mode.chasePosIndex == nil or mode.chasePosIndex == AutoDrive.CHASEPOS_REAR
    if c ~= nil and not rear and ADTrackMap ~= nil and targetPoint ~= nil and targetVector ~= nil and c.ad ~= nil and not c.ad.isChopper and c.components ~= nil then
        local ok, point = pcall(function()
            local speed = c.getLastSpeed ~= nil and c:getLastSpeed() or 0
            local mx, mz = poseOf(c)
            local field = fieldIdAt(mx, mz)
            if speed >= 1 or field == nil then
                return nil
            end
            local strictField = T.approachMode("restrictToField", self.vehicle) == "strict"
            local free, why = slidePlaceFree(targetPoint.x, targetPoint.z, field, strictField)
            if free then
                return nil
            end
            local l = math.sqrt(targetVector.x * targetVector.x + targetVector.z * targetVector.z)
            if l < 1e-6 then
                return nil
            end
            local ux, uz = targetVector.x / l, targetVector.z / l
            -- au plus jusqu'au point ajouté ensuite (demi-longueur de la machine derrière la goulotte)
            local train = AutoDrive.getTractorTrainLength(self.vehicle, true, false) * (2 * math.sin(math.pi / 8))
            local total = math.max((c.size ~= nil and c.size.length or 10) / 2 + train, PathFinderModule.PATHFINDER_TARGET_DISTANCE or 7)
            local max = total - (c.size ~= nil and c.size.length or 10) / 2
            local d = E.APPROACH_SLIDE_STEP
            while d <= max + 0.01 do
                local x, z = targetPoint.x + ux * d, targetPoint.z + uz * d
                if slidePlaceFree(x, z, field, strictField) then
                    print(string.format("[AD-Approche] %s: place d'alignement %.0f,%.0f derriere la goulotte de %s refusee (%s) : avancee de %.0f m vers la goulotte, en %.0f,%.0f (alignement plus court)",
                        self:getLogName(), targetPoint.x, targetPoint.z, nameOf(c), tostring(why), d, x, z))
                    return {x = x, y = targetPoint.y, z = z}
                end
                d = d + E.APPROACH_SLIDE_STEP
            end
            print(string.format("[AD-Approche] %s: place d'alignement %.0f,%.0f derriere la goulotte de %s refusee (%s), aucune place libre jusqu'a %.0f m plus pres : pas de place derriere la machine arretee",
                self:getLogName(), targetPoint.x, targetPoint.z, nameOf(c), tostring(why), max))
            return nil
        end)
        if ok and point ~= nil then
            targetPoint = point
        end
    end
    return baseToApproach(self, targetPoint, targetVector, ...)
end
-- [FP-FIN benne-approche-vidage]
