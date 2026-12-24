-- ============================================================================================================
-- FarmPilot : PathFinderModuleGrid.lua
-- Complément de PathFinderModule : la grille de recherche (A*) et la courbe directe.
-- - Pas de trajet : nouvel essai avec des cases plus petites, 9 m -> 6 m -> 4,5 m -> 2 m -> 1 m -> 0,5 m (22/11) (les virages du trajet
--   final gardent le vrai rayon, voir PathFinderModuleCorners.lua).
-- - Recherche bloquée vers la moissonneuse : plus de pas n'y changerait rien.
-- - (17/11, Lexion vers sa remorque à coupe, champ 5 : 4 grilles de plus en plus fines, 30 s à 10 FPS chacune, cible
--   dans la haie) Recherche bloquée et cible emmurée (toutes les cases vues autour d'elle refusées pour obstacle, pente
--   ou hors de la zone permise) : pas de grille plus fine, échec tout de suite (isTargetWalledIn). Seulement pour
--   les recherches sans secours (pf.noFallback : remorque à coupe), ailleurs les petites cases passent entre les murs.
-- - Liste ouverte de l'A* gardée dans un tas binaire (rapide sur les grandes grilles).
-- - Courbe directe (Dubins) : refusée si elle boucle, ou si, en strict, la bande du train touche la culture.
--
-- Historique : 25/10 06:58, 8 essais c'est trop : recul dès le 4e
-- (une recherche bloquée échoue tout de suite ; la tâche recule ensuite sur ses traces).
--
-- Règle : pas de changement de cible ni de restriction quand la grille s'affine, seulement la taille des cases.
--
-- Branché par PathFinderModule.lua : update (shrinkGrid, isMoreStepsUseful, pop_best_node -> popOpenEntry),
-- setupNew / A* (pushOpenNode), getDubinsPath (checkDirectCurve) ; shrinkGrid aussi par PathFinderModuleVerify.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages et taille des cases
-- ------------------------------------------------------------------------------------------------------------
-- smaller grid cells when no path is found: 9 m -> 6 m -> 4.5 m -> 2 m (turns of the final path keep the real radius)
PathFinderModule.GRID_SCALES = {1, 2 / 3, 1 / 2}
PathFinderModule.GRID_FINEST_SIZE = 2
-- (22/11, champ 27) après 2 m : 1 m puis 0,5 m (entrée de champ en biais, coin de culture au nez)
PathFinderModule.GRID_FINE_SIZES = {2, 1, 0.5, 0.5}
-- (22/11 17h16) le dernier pas refait la grille 0,5 m avec l'emprise réduite (largeur du tracteur, marge 0,2 m)
PathFinderModule.GRID_STEPS = #PathFinderModule.GRID_SCALES + #PathFinderModule.GRID_FINE_SIZES
-- (01/12) vigne seulement (pf.fpSkipPlants) : encore un essai en cases de 0,25 m après 0,5 m (couloirs de 3 m)
PathFinderModule.GRID_VINE_SIZE = 0.25

-- nombre d'essais de grille de cette recherche
function PathFinderModule:gridSteps()
    return PathFinderModule.GRID_STEPS + (self.fpSkipPlants and 1 or 0)
end

function PathFinderModule:getGridScale(step)
    if PathFinderModule.GRID_SCALES[step] ~= nil then
        return PathFinderModule.GRID_SCALES[step]
    end
    if step > PathFinderModule.GRID_STEPS and self.fpSkipPlants then
        return math.min(1, PathFinderModule.GRID_VINE_SIZE / self.realTurnRadius)
    end
    local size = PathFinderModule.GRID_FINE_SIZES[step - #PathFinderModule.GRID_SCALES] or PathFinderModule.GRID_FINEST_SIZE
    return math.min(1, size / self.realTurnRadius)
end

-- ------------------------------------------------------------------------------------------------------------
-- Grille plus fine quand rien n'est trouvé
-- ------------------------------------------------------------------------------------------------------------
-- no path found: same start, target and restrictions, but a finer grid
function PathFinderModule:shrinkGrid()
    local oldSize = self.minTurnRadius
    self.gridScaleStep = self.gridScaleStep + 1
    local scale = self:getGridScale(self.gridScaleStep)
    self.minTurnRadius = self.realTurnRadius * scale
    print(string.format("[AD-Fin] %s: pas de chemin avec des cases de %.1f m, essai avec %.1f m (%s)", self:getLogName(), oldSize, self.minTurnRadius, self:getDiagText()))
    if self.gridScaleStep == PathFinderModule.GRID_STEPS and not self.slimTrain then
        local oldHalf = self.trainHalfWidth or 0
        self.slimTrain = true
        self.trainHalfWidth = self:getSlimTrainWidth() / 2 + PathFinderModule.SLIM_MARGIN
        self:updateCropHalfWidth()
        print(string.format("[AD-Fin] %s: dernier essai, emprise reduite %.2f m -> %.2f m (largeur du tracteur, marge %.1f m)",
            self:getLogName(), oldHalf * 2, self.trainHalfWidth * 2, PathFinderModule.SLIM_MARGIN))
    end

    local angleRad = AutoDrive.normalizeAngle(math.atan2(self.targetVector.z, self.targetVector.x))
    self.vectorX = {x =   math.cos(angleRad) * self.minTurnRadius, z = math.sin(angleRad) * self.minTurnRadius}
    self.vectorZ = {x = - math.sin(angleRad) * self.minTurnRadius, z = math.cos(angleRad) * self.minTurnRadius}

    local vehicleWorldX, _, vehicleWorldZ, vehicleRx, vehicleRz = self:getStartPose()
    local vehicleVector = {x = vehicleRx, z = vehicleRz}
    self.startCell.direction = self:worldDirectionToGridDirection(vehicleVector)

    local vehicleBehindX, vehicleBehindZ = -vehicleRx * self.minTurnRadius, -vehicleRz * self.minTurnRadius
    self.behindStartCell = self:worldLocationToGridLocation(vehicleWorldX + vehicleBehindX, vehicleWorldZ + vehicleBehindZ)
    self.behindStartCell.direction = self:worldDirectionToGridDirection({x = vehicleBehindX, z = vehicleBehindZ}, vehicleVector)
    self.behind = {x = vehicleWorldX + vehicleBehindX, z = vehicleWorldZ + vehicleBehindZ}

    local targetCell = self:worldLocationToGridLocation(self.target.x, self.target.z)
    self.targetCell = {x = AutoDrive.round(targetCell.x), z = AutoDrive.round(targetCell.z), direction = self.PP_UP}
    self.targetAhead = {x = self.target.x + self.vectorX.x, z = self.target.z + self.vectorX.z}
    self.targetAheadCell = self:worldLocationToGridLocation(self.targetAhead.x, self.targetAhead.z)

    -- smaller cells cover less ground per step
    self.max_pathfinder_steps = math.floor(self.max_pathfinder_steps / scale * self:getGridScale(self.gridScaleStep - 1))
    self:autoRestart()
end

-- ------------------------------------------------------------------------------------------------------------
-- Recherche bloquée : plus de pas n'y changerait rien
-- ------------------------------------------------------------------------------------------------------------
-- 25/10 06:58 (8 tries is too many, it must back off by the 4th): a search to the harvester that
-- ended blocked (no more cells to explore, or its own limit) gives the same result with more steps: the 728 ran
-- 9 identical restarts of 8 s (steps 201/400 ... 201/1200) for nothing. Such a search fails at once; the task
-- then backs off along its own tracks after the next failure from the same place
-- accroche de PathFinderModule:update (pas de trajet) : renvoie increaseStepsAllowed
function PathFinderModule:isMoreStepsUseful(increaseStepsAllowed, keepRestrictions)
    if increaseStepsAllowed and keepRestrictions and self.completelyBlocked then
        increaseStepsAllowed = false
        print(string.format("[AD-Fin] %s: pas de chemin, toutes les cases atteignables sont explorees (%d pas sur %d), chercher avec plus de pas ne changerait rien, abandon de ce trajet",
            self:getLogName(), self.steps or 0, self.max_pathfinder_steps or 0))
    end
    return increaseStepsAllowed
end

-- ------------------------------------------------------------------------------------------------------------
-- Destination trop loin : portée de recherche agrandie
-- ------------------------------------------------------------------------------------------------------------
-- Demande joueur (20/11) : une remorque qui ne trouve pas d'itinéraire parce que la destination est trop loin doit
-- chercher plus loin. La portée (nombre de pas de l'A*) était fixée au maximum du réglage dès le départ : « plus de
-- pas » ne s'ouvrait jamais, et la recherche passait à des cases plus fines (même surface, plus lent).
-- Règle : tous les pas utilisés sans que la recherche soit bloquée (des cases restent à explorer) = la cible est
-- hors de portée : la portée double, jusqu'à RANGE_MAX_FACTOR fois la portée normale, avant de changer de cases.
-- Jamais pour un véhicule qui en suit un autre (cible qui bouge). Les pas par image ne changent pas (pas de saccade).
PathFinderModule.RANGE_MAX_FACTOR = 4

-- accroche de PathFinderModule:update (pas de trajet) : true quand la recherche repart avec plus de pas
function PathFinderModule:extendRangeIfTooFar()
    if self.chasingVehicle or self.isSecondChasingVehicle or self.completelyBlocked or self.targetBlocked then
        return false
    end
    local steps, limit = self.steps or 0, self.max_pathfinder_steps or 0
    if limit <= 0 or steps <= limit then
        return false -- pas épuisés : non, autre cause
    end
    self.rangeBaseSteps = self.rangeBaseSteps or limit
    if self.rangeBaseSteps == math.huge then
        return false -- cases déjà affinées : la portée ne grandit plus
    end
    local maxSteps = self.rangeBaseSteps * PathFinderModule.RANGE_MAX_FACTOR
    if limit >= maxSteps then
        return false
    end
    self.max_pathfinder_steps = math.min(limit * 2, maxSteps)
    print(string.format("[AD-Fin] %s: destination hors de portee (%d pas utilises, recherche pas bloquee) : portee agrandie a %d pas (au plus %d)",
        self:getLogName(), steps, self.max_pathfinder_steps, maxSteps))
    self:autoRestart()
    return true
end

-- avant des cases plus fines : la portée agrandie ne sert plus (même surface, plus loin impossible), retour à la
-- portée normale et pas de nouvel agrandissement ensuite (une destination hors d'atteinte ne coûte pas 4 fois plus)
function PathFinderModule:restoreRangeBeforeShrink()
    if self.rangeBaseSteps ~= nil and (self.max_pathfinder_steps or 0) > self.rangeBaseSteps then
        self.max_pathfinder_steps = self.rangeBaseSteps
    end
    self.rangeBaseSteps = math.huge
end

-- ------------------------------------------------------------------------------------------------------------
-- Liste ouverte de l'A* en tas binaire
-- ------------------------------------------------------------------------------------------------------------
-- the open set is mirrored in a binary heap (self.openHeap) ordered by f score,
-- entries whose score changed or which were already taken are skipped
function PathFinderModule:pushOpenNode(node, f)
    local heap = self.openHeap
    local i = #heap + 1
    heap[i] = {f = f, node = node}
    while i > 1 do
        local parent = math.floor(i / 2)
        if heap[parent].f <= heap[i].f then
            break
        end
        heap[parent], heap[i] = heap[i], heap[parent]
        i = parent
    end
end

function PathFinderModule:popOpenEntry()
    local heap = self.openHeap
    local count = #heap
    if count == 0 then
        return nil
    end
    local top = heap[1]
    heap[1] = heap[count]
    heap[count] = nil
    count = count - 1
    local i = 1
    while true do
        local left, right, smallest = i * 2, i * 2 + 1, i
        if left <= count and heap[left].f < heap[smallest].f then
            smallest = left
        end
        if right <= count and heap[right].f < heap[smallest].f then
            smallest = right
        end
        if smallest == i then
            break
        end
        heap[smallest], heap[i] = heap[i], heap[smallest]
        i = smallest
    end
    return top
end

-- ------------------------------------------------------------------------------------------------------------
-- Courbe directe (Dubins)
-- ------------------------------------------------------------------------------------------------------------
-- the direct curve must not loop around to reach a point at a hard angle (the harvester is gone meanwhile),
-- and in strict mode the band swept by the whole train (trailer inside the curves) must be free of crop
PathFinderModule.DIRECT_CURVE_MAX_FACTOR = 2
PathFinderModule.DIRECT_CURVE_MIN_LENGTH = 15
function PathFinderModule:checkDirectCurve(path)
    if path == nil or #path < 2 then
        return ADDubins.EDUBNOPATH
    end
    if not self:isChopperWork() then
        -- (26/11) moissonneuse vers sa barre : pas de boucle non plus, la grille cherche un trajet plus court
        if self.fpNoLoop then
            local a, b = path[1], path[#path]
            local distance = MathUtil.vector2Length(b.x - a.x, b.z - a.z)
            if #path > math.max(PathFinderModule.DIRECT_CURVE_MAX_FACTOR * distance, PathFinderModule.DIRECT_CURVE_MIN_LENGTH) then
                print(string.format("[AD-Fin] %s: courbe directe refusee : %d m pour une cible a %.0f m (boucle)", self:getLogName(), #path, distance))
                return ADDubins.EDUBNOPATH
            end
        end
        return ADDubins.EDUBOK
    end
    local a, b = path[1], path[#path]
    local distance = MathUtil.vector2Length(b.x - a.x, b.z - a.z)
    local length = #path -- samples are 1 m apart
    if length > math.max(PathFinderModule.DIRECT_CURVE_MAX_FACTOR * distance, PathFinderModule.DIRECT_CURVE_MIN_LENGTH) then
        print(string.format("[AD-Fin] %s: courbe directe refusee : %d m pour une cible a %.0f m (boucle)", self:getLogName(), length, distance))
        return ADDubins.EDUBNOPATH
    end
    if (self.strictFruit or self.strictField) then
        local clear, cropAt = self:isGuidedBandClear(path, self.realTurnRadius or self.minTurnRadius, 0)
        if not clear then
            print(string.format("[AD-Fin] %s: courbe directe refusee : culture dans la bande du train a %.0f m", self:getLogName(), cropAt or 0))
            return ADDubins.EDUBNOPATH
        end
    end
    return ADDubins.EDUBOK
end

-- ------------------------------------------------------------------------------------------------------------
-- Cible emmurée : une grille plus fine n'y changerait rien (17/11)
-- ------------------------------------------------------------------------------------------------------------
-- the search ended blocked and every cell seen around the target (the goal area of reachedGoal) was refused for an
-- obstacle, a slope or the field limit (not for crop nor a vehicle, which may move): the target itself is unreachable
function PathFinderModule:isTargetWalledIn()
    -- only the searches that never fall back (the header trailer, the tractor into the field): elsewhere smaller
    -- cells still find their way between buildings
    -- [FP benne-cible-emmuree] aussi vers la goulotte : seulement obstacle ou pente (jamais « hors zone », une grille
    -- plus fine peut trouver une cible au bord du champ) ; la tâche a ses secours (trajet partiel, derrière la machine)
    local pipe = self.goingToPipe and not self.noFallback
    if not (self.noFallback or pipe) or not self.completelyBlocked or self.cachedNodes == nil or self.nodeGoal == nil then
        return false
    end
    -- the target cell itself, tested if the search never got there
    local goal = self.nodeGoal
    if goal.isRestricted == nil and goal.direction ~= nil then
        pcall(self.isDriveableAstar, self, goal)
    end
    local goalRefused = goal.isRestricted == true and not goal.hasFruit and not goal.hasVehicleCollision and (not pipe or goal.hasCollision == true)
    local seen, refused = 0, 0
    for dz = -1, 1 do
        local row = self.cachedNodes[self.nodeGoal.z + dz]
        for dx = -1, 1 do
            local node = row ~= nil and row[self.nodeGoal.x + dx] or nil
            if node ~= nil and node.isRestricted ~= nil and not node.isBlockedGoal then
                seen = seen + 1
                if node.isRestricted and not node.hasFruit and not node.hasVehicleCollision and (not pipe or node.hasCollision == true) then
                    refused = refused + 1
                end
            end
        end
    end
    if goalRefused or (seen > 0 and refused == seen) then
        print(string.format("[AD-Fin] %s: cible %.0f,%.0f emmuree (case de la cible refusee %s, %d/%d case(s) vues autour refusees : obstacle, pente ou hors zone), pas de grille plus fine : abandon tout de suite",
            self:getLogName(), self.target ~= nil and self.target.x or 0, self.target ~= nil and self.target.z or 0, tostring(goalRefused), refused, seen))
        self.goalWalledFor = self.target -- (22/11) la sortie de champ ne force pas la bande vers une cible emmurée
        return true
    end
    return false
end
