-- ============================================================================================================
-- FarmPilot : PathFinderModuleVerify.lua
-- Complément de PathFinderModule : contrôle du trajet trouvé.
-- Les cases peuvent être plus larges qu'une bande libre : un trajet trouvé sur la grille peut encore traverser la
-- culture ou un obstacle. Après le lissage, chaque tronçon est contrôlé (obstacles, zones interdites, culture par
-- tranches de 4 m, limite du champ) ; s'il est refusé : grille plus fine, sinon trajet partiel, départ guidé, ou
-- attente et nouvel essai (strict). Les virages trop serrés sont arrondis au vrai rayon (PathFinderModuleCorners.lua).
--
-- Historique : 25/10, sortie vers le réseau : les derniers mètres sont aussi jugés pour
-- les obstacles (un mur ou un poteau au bout du trajet).
--
-- Règle (strict) : mieux vaut attendre et recalculer que traverser la culture ; les premiers mètres (où le train est
-- déjà) et les derniers (près de la cible) ne sont pas jugés.
--
-- Branché par PathFinderModule.lua : smoothResultingPPPath_Refined (checkSmoothedPath, isFruitStretchClear) ;
-- isStretchClear aussi par DriveToVehicleTask.lua et les fichiers Band, Corners, Edge.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
PathFinderModule.FRUIT_SLICE_LENGTH = 4
PathFinderModule.ZIGZAG_MAX_KEPT = 2

-- ------------------------------------------------------------------------------------------------------------
-- Tronçon droit dégagé
-- ------------------------------------------------------------------------------------------------------------
-- straight stretch a -> b: obstacles, blocked zones, crops and field limit, as the shortcut check does
-- inner: optional unit vector towards the turn centre, the trailer cuts inside a turn
-- narrow: corridor of the train only (used to verify a whole path, hedges and trees along it are normal)
-- crop along a -> b, judged in short slices: a local bite into the crop must not vanish in the average of a long stretch
function PathFinderModule:isFruitStretchClear(a, b, halfWidth)
    local vectorX, vectorZ = b.x - a.x, b.z - a.z
    local length = math.sqrt(vectorX * vectorX + vectorZ * vectorZ)
    if length < 0.05 then
        return true
    end
    local angleRad = AutoDrive.normalizeAngle(math.atan2(-vectorZ, vectorX))
    local leftAngle = AutoDrive.normalizeAngle(angleRad + math.rad(-90))
    local rightAngle = AutoDrive.normalizeAngle(angleRad + math.rad(90))
    local slices = math.max(1, math.ceil(length / PathFinderModule.FRUIT_SLICE_LENGTH))
    local cosL, sinL = math.cos(leftAngle), math.sin(leftAngle)
    local cosR, sinR = math.cos(rightAngle), math.sin(rightAngle)
    for k = 0, slices - 1 do
        local sx, sz = a.x + vectorX * k / slices, a.z + vectorZ * k / slices
        local ex, ez = a.x + vectorX * (k + 1) / slices, a.z + vectorZ * (k + 1) / slices
        local c1X, c1Z = sx - cosL * halfWidth, sz + sinL * halfWidth
        local c2X, c2Z = ex - cosL * halfWidth, ez + sinL * halfWidth
        local c4X, c4Z = sx - cosR * halfWidth, sz + sinR * halfWidth
        local filter = self:getCropFilter()
        if filter ~= nil or self.goingToNetwork or self.strictFruit then
            local ratio, found = PathFinderModule.getMapCropRatio(filter, c1X, c1Z, c2X, c2Z, c4X, c4Z)
            -- same rule as the grid cells: the train may run along the crop edge, not into it
            if ratio > PathFinderModule.CELL_MAX_RATIO then
                local fruitType = found ~= nil and g_fruitTypeManager:getFruitTypeByIndex(found) or nil
-- [FP-DEBUT benne-virage-racines]
                local tolerated, why = self:rootTurnTolerates(fruitType, ratio, length / slices)
                if not tolerated then
                    return false, "culture " .. tostring(fruitType ~= nil and fruitType.name or "") .. (why or "")
                end
-- [FP-FIN benne-virage-racines]
            end
        end
    end
    return true
end

function PathFinderModule:isStretchClear(a, b, inner, narrow, obstaclesOnly)
    local vectorX, vectorZ = b.x - a.x, b.z - a.z
    local length = math.sqrt(vectorX * vectorX + vectorZ * vectorZ)
    if length < 0.05 then
        return true
    end
    local angleRad = AutoDrive.normalizeAngle(math.atan2(-vectorZ, vectorX))
    local leftAngle = AutoDrive.normalizeAngle(angleRad + math.rad(-90))
    local rightAngle = AutoDrive.normalizeAngle(angleRad + math.rad(90))
    local halfWidth = self.trainHalfWidth or 3
    local midX, midZ = a.x + vectorX / 2, a.z + vectorZ / 2
    -- same corridor as the shortcut check of the grid path, at least the train width
    local boxHalf = math.max(self.minTurnRadius * PathFinderModule.GRID_SIZE_FACTOR + 1.5, halfWidth + 0.5)
    if narrow then
        boxHalf = halfWidth + 0.5
    end
    -- trees on the grass are not always seen: wider corridor off the field in reduced grids
    if self:isOffFieldReduced(midX, midZ) then
        boxHalf = boxHalf + PathFinderModule.OFF_FIELD_EXTRA_MARGIN
    end
    local boxX, boxZ = midX, midZ
    if inner ~= nil then
        boxHalf = boxHalf + PathFinderModule.CORNER_INNER_MARGIN / 2
        boxX = boxX + inner.x * PathFinderModule.CORNER_INNER_MARGIN / 2
        boxZ = boxZ + inner.z * PathFinderModule.CORNER_INNER_MARGIN / 2
    end
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, boxX, 1, boxZ)

    self.collisionhits = 0
    overlapBox(boxX, y + self.vehicleMinHeight / 2, boxZ, 0, angleRad, 0, length / 2 + 1, self.vehicleMinHeight / 2, boxHalf, "collisionTestCallback", self, self.mask, true, true, true, true)
    if self.collisionhits > 0 or self:boxHitsBlockedZone(boxX, boxZ, angleRad, length / 2 + 1, boxHalf) then
        return false, "obstacle"
    end
    if obstaclesOnly then
        return true
    end
    if self:checkSlopeAngle(a.x, a.z, b.x, b.z) then
        return false, "pente"
    end

    if self.avoidFruitSetting and not self.fallBackMode3 then
        local clear, reason = self:isFruitStretchClear(a, b, self.cropHalfWidth or halfWidth)
        if not clear then
            return false, reason
        end
    end

    if self.restrictToField and not (self.fallBackMode1 or self.fallBackMode2) then
        local sideHalf = halfWidth - self:getTrainMargin()
        local sideX, sideZ = math.cos(leftAngle) * sideHalf, -math.sin(leftAngle) * sideHalf
        for _, t in ipairs({0, 0.5, 1}) do
            local px, pz = a.x + vectorX * t, a.z + vectorZ * t
            for _, sign in ipairs({1, -1}) do
                local allowed, onOtherField = self:isTrainSideAllowed(px + sideX * sign, pz + sideZ * sign)
                if not allowed then
                    return false, onOtherField and "bord du champ (autre champ)" or "bord du champ (hors champ)"
                end
            end
        end
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Objets déjà au contact du train là où il est (18/11)
-- ------------------------------------------------------------------------------------------------------------
-- tracteur arrêté sous un arbre ou contre une haie : ses branches touchent déjà la boîte du train, le premier tronçon
-- était refusé pour elles et aucun trajet ne partait (champ 52, presse coincée dans un coin, « obstacle » à 1 m).
-- Ces objets-là (ids) ne comptent pas au départ ; tout autre objet compte toujours.
PathFinderModule.START_TOUCH_MARGIN = 0.5 -- m autour du tracteur
function PathFinderModule:objectsTouchingStart()
    local ids = {}
    local vehicle = self.vehicle
    if vehicle == nil or vehicle.components == nil or vehicle.components[1] == nil or overlapBox == nil
        or localDirectionToWorld == nil or getTerrainHeightAtWorldPos == nil then
        return ids
    end
    local node = vehicle.components[1].node
    local x, _, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local halfLength = ((vehicle.size ~= nil and vehicle.size.length) or 5) / 2 + PathFinderModule.START_TOUCH_MARGIN
    local halfWidth = (self.trainHalfWidth or ((vehicle.size ~= nil and vehicle.size.width or 3) / 2)) + PathFinderModule.START_TOUCH_MARGIN
    local offset = (vehicle.size ~= nil and vehicle.size.lengthOffset) or 0
    local cx, cz = x + dx * offset, z + dz * offset
    local angleRad = AutoDrive.normalizeAngle(math.atan2(-dz, dx))
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, cx, 1, cz)
    local probe = {}
    probe.touchCallback = function(_, transformId)
        if transformId ~= 0 and transformId ~= g_currentMission.terrainRootNode then
            local o = g_currentMission.getNodeObject ~= nil and g_currentMission:getNodeObject(transformId) or nil
            if o == nil or o.rootVehicle ~= vehicle then
                ids[transformId] = true
            end
        end
        return true
    end
    overlapBox(cx, y + self.vehicleMinHeight / 2, cz, 0, angleRad, 0, halfLength, self.vehicleMinHeight / 2, halfWidth, "touchCallback", probe, self.mask, true, true, true, true)
    local n = 0
    for _ in pairs(ids) do
        n = n + 1
    end
    if n > 0 then
        print(string.format("[AD-Fin] %s: %d objet(s) deja au contact du train au depart (%.0f,%.0f) : pas comptes au debut du trajet", self:getLogName(), n, x, z))
    end
    return ids
end

-- ------------------------------------------------------------------------------------------------------------
-- Premier tronçon refusé d'un trajet
-- ------------------------------------------------------------------------------------------------------------
-- the first meters (at the vehicle) and the last meters (next to the target) are not judged
PathFinderModule.VERIFY_SKIP_START = 12
PathFinderModule.START_CROP_RADIUS = 4
PathFinderModule.START_CROP_AHEAD = 1 -- m ahead of the tractor node where crop may still be (its own front)
PathFinderModule.VERIFY_CROP_START = 3 -- forage harvester, strict: crop judged from here on (12 m before)
PathFinderModule.VERIFY_SKIP_END = 15
function PathFinderModule:findBlockedStretch()
    local wps = self.wayPoints
    if wps == nil then
        return nil
    end
    -- distances along the route: the first and last meters are not judged (start turn, approach)
    local total = 0
    for i = 1, #wps - 1 do
        total = total + MathUtil.vector2Length(wps[i + 1].x - wps[i].x, wps[i + 1].z - wps[i].z)
    end
    local skipFrom, skipTo = PathFinderModule.VERIFY_SKIP_START, total - PathFinderModule.VERIFY_SKIP_END
    if self:isChopperWork() and (self.strictFruit or self.strictField) then
        -- strict: no turn through the crop at the start either, only the train's own place is left out
        skipFrom = PathFinderModule.VERIFY_CROP_START
    end
    if self.partialPath or self.goingBehind then
        -- a partial route stops before the target: its end is where the vehicle waits, it is judged too;
        -- behind the harvester is cut ground, nothing to leave out there
        skipTo = total
    end
    local done = 0
    local startIds = nil
-- [FP-DEBUT benne-virage-racines]
    local rootTurns = self:rootTurnSegments()
-- [FP-FIN benne-virage-racines]
    for i = 1, #wps - 1 do
        local a, b = wps[i], wps[i + 1]
        local dx, dz = b.x - a.x, b.z - a.z
        local length = math.sqrt(dx * dx + dz * dz)
        local from = math.max(0, skipFrom - done)
        local to = math.min(length, skipTo - done)
        -- start turn: crop and field edge not judged, obstacles still are ; (18/11) except the ones the train already
        -- touches where it stands (branches above the tractor: champ 52, the baler stuck in a corner)
        local startTo = math.min(length, skipFrom - done, skipTo - done)
        if startTo > 0.5 then
            local pb = {x = a.x + dx * startTo / length, z = a.z + dz * startTo / length}
            if startIds == nil then
                startIds = self:objectsTouchingStart()
            end
            self.ignoreHitIds = startIds
            local okStart = self:isStretchClear(a, pb, nil, true, true)
            self.ignoreHitIds = nil
            if not okStart then
                return i, "obstacle"
            end
        end
        -- 25/10, exit to the network: the last meters are judged for obstacles too. A wall or a post
        -- between the field and the road is thinner than a cell, the coarse grid drives through it
        if self.exitToNetwork then
            local endFrom = math.max(0, skipTo - done, startTo)
            if length - endFrom > 0.5 then
                local pa = {x = a.x + dx * endFrom / length, z = a.z + dz * endFrom / length}
                if not self:isStretchClear(pa, b, nil, true, true) then
                    return i, "obstacle (approche)"
                end
            end
        end
        done = done + length
        if to - from > 0.5 then
            local pa = {x = a.x + dx * from / length, z = a.z + dz * from / length}
            local pb = {x = a.x + dx * to / length, z = a.z + dz * to / length}
-- [FP-DEBUT benne-virage-racines]
            self.rootTurnCurrent = rootTurns ~= nil and rootTurns.segTurn[i] or nil
            local clear, reason = self:isStretchClear(pa, pb, nil, true)
            self.rootTurnCurrent = nil
-- [FP-FIN benne-virage-racines]
            if not clear then
                return i, reason
            end
        end
    end
-- [FP-DEBUT benne-virage-racines]
    self:rootTurnReport(rootTurns)
-- [FP-FIN benne-virage-racines]
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Contrôle du trajet lissé (fonction principale)
-- ------------------------------------------------------------------------------------------------------------
-- accroche de smoothResultingPPPath_Refined (fin du lissage) ; true = smoothResultingPPPath_Refined s'arrête là
-- (22/11 17h25, champ 27) ensileuse, strict : en cases fines la grille tourne plus court que le
-- tracteur ; son morceau partiel garde des angles que l'attelage coupe dans le maïs. D'abord le tour par la bande
-- (arcs au rayon réel, chaque mètre sans culture) : complet, sinon le morceau valable le plus proche (BandTourModule).
-- Une fois par place (TOUR_RETRY_*) : ensuite l'ancien morceau de grille.
function PathFinderModule:tourBeforeGridPartial(why)
    if not (self.strictFruit or self.strictField) or not self:isChopperWork() then
        return false
    end
    if (self.minTurnRadius or 0) >= (self.realTurnRadius or 0) - 0.01 then
        return false -- cases au rayon réel : la grille respecte déjà le braquage
    end
    if not self:startBandTour() then
        return false
    end
    print(string.format("[AD-Tour] %s: %s en cases de %.1f m (rayon reel %.1f m), tour au rayon de braquage d'abord", self:getLogName(), why, self.minTurnRadius or 0, self.realTurnRadius or 0))
    self.isFinished = false
    self.smoothDone = false
    self.dubinsDone = false
    return true
end

function PathFinderModule:checkSmoothedPath()
    -- the cells can be wider than a free strip: a path found on the grid may still cross crop or an obstacle
    -- (15/11) benne de moissonneuse, strict, grille fine : escalier de la grille lissé le long du couloir, gain d'un
    -- trajet partiel mesuré le long du trajet (PathFinderModuleCorners.lua, PathFinderModulePartial.lua)
    local corridor = self:useCorridorSmoothing() and not self.chasingVehicle and not self.isSecondChasingVehicle
    self.partialAlongRoute = corridor
    -- (25/11, champ 13, broyeur : « aucun chemin vers le point de départ ») trajet d'un outil dans son champ : une
    -- ligne en biais dans le champ libre faisait le même escalier, refusé comme virages trop serrés ; même lissage
    -- et même jugement sur la courbure réelle (le reste, trajet partiel et virage large, ne change pas)
    local curve = corridor or (self:useFieldWorkSmoothing() and not self.chasingVehicle and not self.isSecondChasingVehicle)
    if curve then
        self:smoothAlongCorridor()
    end
    if self.gridScaleStep ~= nil and not self.chasingVehicle and not self.isSecondChasingVehicle then
        local badIndex, reason = self:findBlockedStretch()
        if badIndex ~= nil then
            local p = self.wayPoints[badIndex]
            if self.gridScaleStep < self:gridSteps() then
                print(string.format("[AD-Fin] %s: trajet en cases de %.1f m refuse (%s vers %.0f,%.0f), recalcul plus fin", self:getLogName(), self.minTurnRadius, tostring(reason), p.x, p.z))
                self.isFinished = false
                self:shrinkGrid()
                return true
            end
            if corridor then
                print(string.format("[AD-Fin] %s: troncon refuse (%s vers %.0f,%.0f, %.0f m le long du trajet), trajet partiel jusqu'avant lui", self:getLogName(), tostring(reason), p.x, p.z, self:alongRouteGain(p)))
            end
            if self:tourBeforeGridPartial("troncon refuse") then
                -- (22/11) ensileuse : le tour au rayon de braquage (complet ou morceau valable) avant le morceau de grille
                self.smoothStep = 3
                return true
            elseif (self.strictFruit or self.strictField) and self:usePartialPath(badIndex) then
                -- the clean beginning of the route is kept, the task plans again on arrival
            elseif (self.strictFruit or self.strictField) and self:tryGuidedDeparture() then
                self.smoothDone = true
                return true
            elseif (self.strictFruit or self.strictField) and self:tryGuidedDeparture(true) then
                -- (23/11) culture au premier virage : on part tout droit sur le sol coupé, le demi-tour
                -- (ou le tour du champ) se calcule plus loin, là où il y a de la place
                self.smoothDone = true
                return true
            elseif self.strictFruit or self.strictField then
                -- strict: better wait and plan again than drive through the crop, the calling task retries
                print(string.format("[AD-Fin] %s: aucun trajet propre (%s vers %.0f,%.0f), strict : attente et nouvel essai", self:getLogName(), tostring(reason), p.x, p.z))
                self:dumpSearchMap("trajet refuse", self.wayPoints, p)
                self:abortOrTour()
                self.smoothStep = 3
                return true
            else
                print(string.format("[AD-Fin] %s: trajet en cases de %.1f m garde malgre %s vers %.0f,%.0f (pas mieux)", self:getLogName(), self.minTurnRadius, tostring(reason), p.x, p.z))
            end
        end
        if self.partialPath and not self:trimPartialEnd() then
            if self:tryGuidedDeparture() then
                self.smoothDone = true
                return true
            end
            print(string.format("[AD-Fin] %s: trajet partiel sans point d'arret propre (face a la moissonneuse ou emprise dans la culture), attente et nouvel essai", self:getLogName()))
            self.partialFailCount = (self.partialFailCount or 0) + 1
            if self.partialFailCount >= PathFinderModule.PARTIAL_FACING_LIFT_FAILURES and not self.partialFacingLifted and self:isChopperWork() then
                self.partialFacingLifted = true
                print(string.format("[AD-Fin] %s: %d attentes de suite, regle face a la moissonneuse levee", self:getLogName(), self.partialFailCount))
            end
            self:abortOrTour()
            self.smoothStep = 3
            return true
        end
        -- a route leaves: the next wait counts from zero again
        self.partialFailCount = 0
        self.partialFacingLifted = false
        self.guidedInRow = 0
        self.guidedLimitPrinted = false
    end
    if self.gridScaleStep ~= nil and self.gridScaleStep > 1 then
        local kept, sharp = self:roundCornersToTurnRadius()
        kept, sharp = kept or 0, sharp or 0
        -- (22/11 17h34, champ 27) en cases plus petites que le
        -- rayon réel, un angle gardé (pas la place de l'arrondir) est coupé par l'attelage : le tour au rayon d'abord
        if kept > 0 and self:tourBeforeGridPartial(string.format("%d angle(s) garde(s)", kept)) then
            self.smoothStep = 3
            return true
        end
        if curve then
            -- (15/11) virages jugés sur la courbure réelle, pas sur les pas de la grille
            local tight, first, angle, length, places = self:findTightCurves()
            -- (15/11) un vrai virage serré avec de la place à côté : virage au rayon du train, élargi dans l'espace libre
            if tight > 0 and self:widenTightCurves() > 0 then
                tight, first, angle, length, places = self:findTightCurves()
            end
            if tight ~= sharp or tight > 0 then
                print(string.format("[AD-Fin] %s: courbure reelle : %d virage(s) trop serre(s) pour le rayon de %.1f m (au lieu de %d angle(s) de grille)%s", self:getLogName(), tight,
                    self.realTurnRadius or self.minTurnRadius, sharp, tight > 0 and string.format(", le pire %.0f deg sur %.0f m, vers %s", angle, length, places) or ""))
            end
            sharp = tight
            self.firstSharpIndex = first
        end
        -- [FP benne-approche-machine] benne dans le champ de la machine : virage trop serré au départ = demi-tour d'abord,
        -- plus loin = un essai de trajet plus long (CatchCombinePipeTaskApproach.lua)
        if sharp > 0 and self.fpApproachSharp ~= nil and self:fpApproachSharp(sharp) then
            return true
        end
        -- a corner too sharp for the train cannot be driven: finer grid, and on the finest one no route (strict)
        if sharp > 0 and self.gridScaleStep < self:gridSteps() then
            print(string.format("[AD-Fin] %s: %d virage(s) trop serre(s) en cases de %.1f m, recalcul plus fin", self:getLogName(), sharp, self.minTurnRadius))
            self.isFinished = false
            self:shrinkGrid()
            return true
        elseif sharp > 0 and self:tourBeforeGridPartial("virage trop serre") then
            self.smoothStep = 3
            return true
        elseif sharp > 0 and (self.strictFruit or self.strictField) and self:usePartialBeforeSharp() then
            -- the route is driven up to the corner, planned again there
        elseif sharp > 0 and (self.strictFruit or self.strictField) and self:tryGuidedDeparture() then
            self.smoothDone = true
            return true
        elseif sharp > 0 and (self.strictFruit or self.strictField) and self:tryGuidedDeparture(true) then
            self.smoothDone = true
            return true
        elseif sharp > 0 and (self.strictFruit or self.strictField) then
            print(string.format("[AD-Fin] %s: %d virage(s) trop serre(s) pour le train meme en cases de %.1f m, strict : attente et nouvel essai", self:getLogName(), sharp, self.minTurnRadius))
            self:dumpSearchMap("virages trop serres", self.wayPoints, nil)
            self:abortOrTour()
            self.smoothStep = 3
            return true
        end
        -- zigzag: the points of a coarse grid fall badly in the free strip, a finer grid follows it
        if kept > PathFinderModule.ZIGZAG_MAX_KEPT and self.gridScaleStep < self:gridSteps() then
            print(string.format("[AD-Fin] %s: zigzag en cases de %.1f m (%d angles), recalcul plus fin", self:getLogName(), self.minTurnRadius, kept))
            if self.fpKeepRoute ~= nil then self:fpKeepRoute(kept) end -- gardé si la grille plus fine ne donne rien (CatchCombinePipeTaskApproach.lua)
            self.isFinished = false
            self:shrinkGrid()
            return true
        end
    end
    -- a whole route leaves: the further departures count from zero again
    if not self.partialPath then
        self.guidedLossInRow = 0
    end
    return false
end
