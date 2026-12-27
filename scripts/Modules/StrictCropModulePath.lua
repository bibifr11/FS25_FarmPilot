-- [morceau] Path : recherche de trajet et place sous le bras. Suite de StrictCropModule.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.StrictCropModule -- [morceau]
local S, vname, length2, within, hasCrop, routeOf = fpp.S, fpp.vname, fpp.length2, fpp.within, fpp.hasCrop, fpp.routeOf -- [morceau]
local baseBlockedStretch, shiftedOff = fpp.baseBlockedStretch, fpp.shiftedOff -- [morceau]

function PathFinderModule:findBlockedStretch(...)
    local i, reason = baseBlockedStretch(self, ...)
    if i ~= nil or not S.judges(self) then
        return i, reason
    end
    local at, x, z, name, _, place = S.sweep(self.vehicle, routeOf(self, false))
    if at == nil or shiftedOff(self, at, x, z, place) then
        return nil
    end
    return math.max(1, math.min(at, #self.wayPoints - 1)), string.format("culture sous %s en %.0f,%.0f", tostring(name), x, z)
end

-- virage : jugé sur la vraie place de la carrosserie (findBlockedStretch plus haut), plus de part tolérée
local baseTurnTolerates = PathFinderModule.rootTurnTolerates
function PathFinderModule:rootTurnTolerates(fruitType, ratio, sliceLength)
    if S.judges(self) then
        return self.rootTurnCurrent ~= nil, nil
    end
    return baseTurnTolerates(self, fruitType, ratio, sliceLength)
end

-- près du bras : seulement la case visée, contrôlée avant (pipeCrop)
local basePipeCropAllowed = PathFinderModule.pipeCropAllowed
function PathFinderModule:pipeCropAllowed(cell)
    if S.judges(self) then
        return self:cellDistance(cell) < 1
    end
    return basePipeCropAllowed(self, cell)
end

-- la recherche reprend après un trajet refusé : carte des passages sans cet endroit (track), sinon grille
local function restart(pf, track)
    pf.fpTrackTried, pf.dubinsGaveUp = not track, true
    pf.fpTrackJob = nil
    pf.isFinished, pf.dubinsDone, pf.smoothDone, pf.smoothStep = false, false, false, 0
    pf.wayPoints = {}
    ADScheduler:addPathfinderVehicle(pf.vehicle)
end

-- carte des passages : un morceau de trace qui passe là où l'ensemble a mordu sur la culture n'est plus pris
local function avoided(pf, a, b)
    local list = pf.fpCropAvoid
    if list == nil then
        return false
    end
    local dx, dz = b.x - a.x, b.z - a.z
    local l2 = dx * dx + dz * dz
    for _, p in ipairs(list) do
        local t = l2 > 0 and math.max(0, math.min(1, ((p.x - a.x) * dx + (p.z - a.z) * dz) / l2)) or 0
        if length2(a.x + dx * t - p.x, a.z + dz * t - p.z) < S.AVOID then
            return true
        end
    end
    return false
end

local baseTrackCrop = PathFinderModule.trackCropClear
function PathFinderModule:trackCropClear(a, b, field)
    return not avoided(self, a, b) and baseTrackCrop(self, a, b, field)
end

local function isRolling(combine)
    return combine ~= nil and combine.components ~= nil and combine:getLastSpeed() > 0.5
end

-- dernier contrôle, quelle que soit la façon dont le trajet a été trouvé
local baseHasFinished = PathFinderModule.hasFinished
function PathFinderModule:hasFinished()
    if not baseHasFinished(self) then
        return false
    end
    local wps = self.wayPoints
    if wps == nil or #wps < 2 or self.fpCropJudged == wps or not S.judges(self) then
        return true
    end
    self.fpCropJudged = wps
    local at, x, z, name, along, place = S.sweep(self.vehicle, routeOf(self, true))
    if at == nil then
        return true
    end
    local grid = self.path ~= nil and #self.path > 0 or self.fpGridAgain == true
    local tries = self.fpCropAvoid ~= nil and #self.fpCropAvoid or 0
    local track = not grid and wps[1].fpTrack == true and tries < S.TRACK_TRIES
        and not avoided(self, place, place) -- même endroit malgré l'exclusion : il est au départ ou à l'arrivée
    -- machine qui roule : le début propre est roulé, nouveau calcul au bout (PathFinderModulePartial.lua)
    local cut = grid and isRolling(self.pipeCombine) and self:usePartialPath(at) and self:trimPartialEnd() and S.sweep(self.vehicle, self.wayPoints) == nil
    print(string.format("[AD-Strict] %s: trajet refuse, %s passerait sur la culture debout en %.0f,%.0f apres %.0f m : %s", vname(self.vehicle), tostring(name), x, z, along,
        cut and "roule jusqu'avant" or grid and "j'attends et je recalcule" or track and "autre passage cherche" or "calcul en grille"))
    if cut then
        self.fpCropJudged = self.wayPoints
        return true
    elseif grid or self.startCell == nil then
        self.wayPoints = {}
        return true
    end
    if track then
        self.fpCropAvoid = self.fpCropAvoid or {}
        table.insert(self.fpCropAvoid, place)
    else
        self.fpGridAgain = true
    end
    restart(self, track)
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Place sous le bras
-- ------------------------------------------------------------------------------------------------------------
-- bande de demi-largeur half, de from à to m le long de dx, dz à partir de x, z : nombre de points de culture debout et le
-- premier ; s'arrête à stop points
local function cropUnder(x, z, dx, dz, from, to, half, stop)
    local n, count, fx, fz = math.ceil((to - from) / S.STEP), 0, nil, nil
    for i = 0, n do
        local u = (to - from) * i / n + from
        for _, v in ipairs({-half, 0, half}) do
            local px, pz = x + dx * u + dz * v, z + dz * u - dx * v
            if hasCrop(px, pz) then
                count, fx, fz = count + 1, fx or px, fz or pz
                if count >= stop then
                    return count, fx, fz
                end
            end
        end
    end
    return count, fx, fz
end

-- machine arrêtée : point de culture debout sous l'ensemble placé sous son bras, ou nil. Aucun trajet propre n'y mène : pas de
-- calcul pour rien. La place de calcul est une demi-longueur de tracteur plus loin que le vrai arrêt : si elle seule touche la
-- culture, troisième valeur = recul (m) qui la libère, au plus jusqu'au vrai arrêt
local function pipeCrop(pf)
    local vehicle, combine = pf.vehicle, pf.pipeCombine
    if combine == nil or combine.components == nil then
        return nil
    end
    local place, side = vehicle.ad.modes[AutoDrive.MODE_UNLOAD]:getPipeChasePosition(true)
    if place == nil or side == AutoDrive.CHASEPOS_REAR then
        return nil
    end
    local node = combine.components[2] ~= nil and combine.components[2].node or combine.ad.ADRootNode
    local dx, _, dz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1, node)
    local l = length2(dx, dz)
    if l < 0.01 then
        return nil
    end
    dx, dz = dx / l, dz / l
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local half = ADTrafficYieldModule.getWidth(vehicle) / 2 + S.BODY
    return within(vehicle, function()
        local count, x, z = cropUnder(place.x, place.z, dx, dz, -rear, front, half, 1)
        if count == 0 then
            return nil
        end
        for back = 0.5, (vehicle.size ~= nil and vehicle.size.length or 0) / 2, 0.5 do
            if cropUnder(place.x - dx * back, place.z - dz * back, dx, dz, -rear, front, half, 1) == 0 then
                return x, z, back, dx, dz
            end
        end
        return x, z
    end)
end

-- machine qui roule : la fin droite du trajet (de l'arrière de la benne à la place visée jusqu'au nez au dernier point) doit
-- passer à côté de la culture debout, avec la largeur que demande aussi le contrôle des tronçons (isFruitStretchClear).
-- Renvoie le décalage (m, + à gauche de la machine) de la place la plus proche qui convient, sinon de la moins mauvaise, un
-- point de culture touché sans lui et s'il en reste ; nil : rien à faire
local function placeShift(pf)
    local vehicle, combine, t, v = pf.vehicle, pf.pipeCombine, pf.target, pf.targetVector
    local l = t ~= nil and v ~= nil and length2(v.x, v.z) or 0
    if l < 0.01 then
        return nil
    end
    local dx, dz = v.x / l, v.z / l
    local list = pf.appendWayPoints or {}
    local last = list[#list] or t
    local front, rear = ADTrafficYieldModule.getTrainExtents(vehicle)
    local to = (last.x - t.x) * dx + (last.z - t.z) * dz
    local half = math.max(ADTrafficYieldModule.getWidth(vehicle) / 2 + S.BODY, pf:getCropHalfWidth() * (1 - 2 * PathFinderModule.CELL_MAX_RATIO))
    return within(vehicle, function()
        local least, x, z = cropUnder(t.x, t.z, dx, dz, -rear, to + front, half, math.huge)
        if least == 0 then
            return nil
        end
        local best = 0
        -- place choisie par une autre recherche (attente dans la ligne) ou machine à vider sur place : jamais déplacée
        if pf.fpPlaceMoves == t and not pf.fpPlaceExact then
            local ok, pipe = FarmPilotCall(AutoDrive.getPipeSide, combine)
            pipe = ok and pipe == 1 and 1 or -1
            local sides = {pipe, -pipe}
            if #list > 1 and not pf.goingBehind then -- à côté de la machine : vers le large seulement
                local cx, _, cz = getWorldTranslation(combine.components[1].node)
                sides = {(last.x - cx) * dz - (last.z - cz) * dx >= 0 and 1 or -1}
            end
            for k = 1, S.PLACE_TRIES do
                for _, side in ipairs(sides) do
                    local o = side * k * S.SHIFT
                    local px, pz = t.x + dz * o, t.z - dx * o
                    local count = cropUnder(px, pz, dx, dz, -rear, to + front, half, math.max(1, least))
                    local roomy = count == 0 and cropUnder(px, pz, dx, dz, -rear, to + front, half + S.PLACE_ROOM, 1) == 0
                    if (count < least or roomy) and PathFinderModule.getMapOnFieldAt(px, pz) == true and pf:isRearTrainBoxFree(px, pz, dx, dz) then
                        least, best = count, o
                        if roomy then
                            return best, x, z, false
                        end
                    end
                end
            end
        end
        return best, x, z, least > 0
    end)
end

-- la place visée et les points ajoutés ensuite sont décalés de ox, oz ; la recherche repart de zéro vers elle (rien n'est
-- encore calculé)
local function movePlace(pf, ox, oz)
    local list = {}
    for i, p in ipairs(pf.appendWayPoints or {}) do
        list[i] = {}
        for k, v in pairs(p) do
            list[i][k] = v
        end
        list[i].x, list[i].z = p.x + ox, p.z + oz
    end
    pf.appendWayPoints = list
    pf.target = {x = pf.target.x + ox, z = pf.target.z + oz}
    pf.fpPlaceMoves = pf.target
    if pf.q1 ~= nil then
        pf.q1[1], pf.q1[2] = pf.target.x, -pf.target.z
    end
    local cell = pf:worldLocationToGridLocation(pf.target.x, pf.target.z)
    pf.targetCell = {x = cell.x, z = cell.z, direction = pf.PP_UP}
    pf.targetAhead = {x = pf.target.x + pf.vectorX.x, z = pf.target.z + pf.vectorX.z}
    pf.targetAheadCell = pf:worldLocationToGridLocation(pf.targetAhead.x, pf.targetAhead.z)
    pf:autoRestart()
end

local function besidePlace(pf)
    local o, x, z, still = placeShift(pf)
    pf.fpPlaceTight = still == true
    if o == nil then
        return
    end
    if o ~= 0 then
        local l = length2(pf.targetVector.x, pf.targetVector.z)
        movePlace(pf, pf.targetVector.z / l * o, -pf.targetVector.x / l * o)
    end
    local ad, now = pf.vehicle.ad, g_time or 0
    local log = ad.fpPlaceLog
    if log == nil or log.o ~= o or log.still ~= still or now - log.t > S.LOG_MS or now < log.t then
        ad.fpPlaceLog = {t = now, o = o, still = still}
        print(string.format("[AD-Strict] %s: place visee pres de %s trop pres de la culture debout (%.0f,%.0f) : %s%s", vname(pf.vehicle), vname(pf.pipeCombine), x, z,
            o ~= 0 and string.format("decalee de %.1f m a %s, en %.0f,%.0f", math.abs(o), o > 0 and "gauche" or "droite", pf.target.x, pf.target.z) or "aucune meilleure a cote",
            still and ", culture encore touchee : calcul quand meme, au plus jusqu'au dernier point propre" or ""))
    end
end

local baseToPipe = PathFinderModule.startPathPlanningToPipe
function PathFinderModule:startPathPlanningToPipe(...)
    self.fpPlaceSeen, self.fpPipeInCrop, self.fpGridAgain, self.fpCropAvoid = nil, nil, nil, nil
    self.fpPlaceTight, self.fpPlaceExact = nil, nil
    local result = baseToPipe(self, ...)
    self.fpPlaceMoves = self.target
    return result
end

-- sans trajet vers la goulotte, la recherche repart derrière la machine : cette place-là est regardée aussi
local baseRearFallback = PathFinderModule.startRearFallback
function PathFinderModule:startRearFallback(...)
    local started = baseRearFallback(self, ...)
    if started then
        self.fpPlaceMoves = self.target
        if isRolling(self.pipeCombine) then
            self.fpPlaceSeen = nil
        end
    end
    return started
end

local baseUpdate = PathFinderModule.update
function PathFinderModule:update(dt)
    if self.goingToPipe and not self.fpPlaceSeen and not self.isFinished and self.startCell ~= nil and (self.delayTime or 0) <= dt and S.judges(self) then
        self.fpPlaceSeen = true
        local x, z, back, dx, dz
        if isRolling(self.pipeCombine) then
            besidePlace(self)
        else
            x, z, back, dx, dz = pipeCrop(self)
        end
        if back ~= nil then
            movePlace(self, -dx * back, -dz * back)
            print(string.format("[AD-Strict] %s: place de calcul sous le bras de %s sur la culture debout (%.0f,%.0f) : reculee de %.1f m, avant le vrai arret", vname(self.vehicle), vname(self.pipeCombine), x, z, back))
            x = nil
        end
        if x ~= nil then
            local ad, now = self.vehicle.ad, g_time or 0
            if ad.fpPipeCropLog == nil or now - ad.fpPipeCropLog > 6 * S.LOG_MS or now < ad.fpPipeCropLog then
                ad.fpPipeCropLog = now
                print(string.format("[AD-Strict] %s: la place sous le bras de %s est sur la culture debout (%.0f,%.0f) : pas de trajet, j'attends ici", vname(self.vehicle), vname(self.pipeCombine), x, z))
            end
            self.fpPipeInCrop = {x = x, z = z}
            self.isFinished, self.dubinsDone, self.smoothDone, self.wayPoints = true, true, true, {}
            ADScheduler:removePathfinderVehicle(self.vehicle)
            return
        end
    end
    return baseUpdate(self, dt)
end

-- pas d'autre place ni de calculs en boucle ; machine arrêtée et pleine : elle est prévenue tout de suite (EmptyHarvesterTaskStuck.lua)
local baseParkBeforeRetry = EmptyHarvesterTask.parkBeforeRetry
function EmptyHarvesterTask.parkBeforeRetry(task)
    if task.vehicle.ad.pathFinderModule.fpPipeInCrop ~= nil then
        return false
    end
    return baseParkBeforeRetry(task)
end

local baseEmptyUpdate = EmptyHarvesterTask.update
function EmptyHarvesterTask:update(dt)
    local vehicle = self.vehicle
    vehicle.ad.pathFinderModule.fpPlaceExact = self.state == EmptyHarvesterTask.STATE_PATHPLANNING
    if self.state == EmptyHarvesterTask.STATE_PATHPLANNING and vehicle.ad.pathFinderModule.fpPipeInCrop ~= nil then
        self.pathFinderFailures = math.max(self.pathFinderFailures, EmptyHarvesterTask.MAX_PATHFINDER_FAILURES - 1)
    elseif self.state == EmptyHarvesterTask.STATE_REVERSING and S.stopped(vehicle, -1) then
        self.state = EmptyHarvesterTask.STATE_WAITING -- culture derrière : assez reculé
    end
    return baseEmptyUpdate(self, dt)
end

local baseFallbacks = CatchCombinePipeTask.tryNoRouteFallbacks
function CatchCombinePipeTask:tryNoRouteFallbacks()
    local pf = self.vehicle.ad.pathFinderModule
    if pf.fpPipeInCrop ~= nil or pf.fpPlaceTight then -- la place est en cause : pas de recul pour rien
        self.infoNoPath = true
        self.retryDelay = S.RETRY_MS
        return false
    end
    return baseFallbacks(self)
end

local baseCatchUpdate = CatchCombinePipeTask.update
function CatchCombinePipeTask:update(dt)
    if self.state == CatchCombinePipeTask.STATE_REVERSING and S.stopped(self.vehicle, -1) then
        self.state = CatchCombinePipeTask.STATE_WAIT_BEFORE_FINISH
    end
    return baseCatchUpdate(self, dt)
end
