-- [morceau] Fetch : aller chercher l'outil. Suite de AutonomousMode.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then AutonomousMode = nil end -- [morceau]

-- point du réseau où aller avant l'attelage, et pourquoi (« marker » ou « front ») ; nil : directement à l'attelage
function AutonomousMode.fetchRoutePoint(vehicle, tool)
    local hitch = ADAutonomousManager.toolHitch(vehicle, tool)
    if hitch == nil then
        return nil
    end
    if ADFetchToolTask.isReady(vehicle, hitch) then
        return nil
    end
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local function startHere(wp)
        return MathUtil.vector2Length(wp.x - vx, wp.z - vz) <= AutonomousMode.FETCH_NEAR_START
    end
    -- 1) la place de parking de l'outil, s'il y est
    local park = tool.advd ~= nil and tool.advd.parkDestination or -1
    local marker = park ~= nil and park >= 1 and ADGraphManager:getMapMarkerById(park) or nil
    local mwp = marker ~= nil and ADGraphManager:getWayPointById(marker.id) or nil
    local placeFallback = nil
    if mwp ~= nil and MathUtil.vector2Length(mwp.x - hitch.x, mwp.z - hitch.z) <= AutonomousMode.FETCH_MARKER_NEAR and not startHere(mwp) then
        -- (09/11) seulement si l'outil y est rangé dans l'axe : en travers, la route de la place bute sur l'outil
        local inPlace, lateral, angle = AutonomousMode.toolInPlace(mwp, hitch)
        if inPlace then
            return mwp, "marker", marker.name
        end
        -- (15/11) de travers, mais pas trop, dans une place prise en marche arrière : sa route quand même, la marche
        -- arrière lâche la route et vise le point d'attelage (monitorFetchRoute, ADFetchToolTask direct)
        local okN, near = FarmPilotCall(AutonomousMode.toolNearPlace, mwp, hitch)
        if okN and near then
            ADAutonomousManager.log("%s : « %s » de travers dans sa place « %s » (écart %.1f m, angle %.0f°) : route de sa place, puis marche arrière vers son point d'attelage",
                tostring(vehicle.ad.stateModule:getName()), ADAutonomousManager.toolLabel(tool), tostring(marker.name), lateral or -1, angle or -1)
            return mwp, "marker", marker.name
        end
        ADAutonomousManager.log("%s : « %s » pas rangé dans l'axe de sa place « %s » (écart %.1f m, angle %.0f°) : route vers le point du réseau devant l'outil",
            tostring(vehicle.ad.stateModule:getName()), ADAutonomousManager.toolLabel(tool), tostring(marker.name), lateral or -1, angle or -1)
        placeFallback = marker
    end
    -- (10/11) pas à sa place (ou pas de place à lui), mais rangé au fond d'une place prise en marche arrière : par la
    -- route de cette place, qui amène le tracteur en marche arrière devant lui (pas de demi-tour devant la place)
    local okP, place = FarmPilotCall(AutonomousMode.reversePlaceOf, hitch)
    local pwp = okP and place ~= nil and ADGraphManager:getWayPointById(place.id) or nil
    if pwp ~= nil and pwp.x ~= nil and pwp ~= mwp and not startHere(pwp) then
        ADAutonomousManager.log("%s : « %s » est rangé dans la place « %s » : repris par la route de cette place", tostring(vehicle.ad.stateModule:getName()),
            ADAutonomousManager.toolLabel(tool), tostring(place.name))
        return pwp, "marker", place.name
    end
    -- 2) le point du réseau le plus proche de l'avant de l'outil
    -- (15/11) couloir de la marche arrière contrôlé (FetchToolTask.lua, frontDistance) : tracteur placé plus près si
    -- un autre outil est dans le couloir ; pas la place : la route de la place de l'outil s'il en a une
    local length = (vehicle.size ~= nil and vehicle.size.length) or 6
    local d = length + ADFetchToolTask.FRONT_MARGIN
    local okD, dd, who, blocked, at = FarmPilotCall(ADFetchToolTask.frontDistance, vehicle, tool, hitch)
    if okD and dd ~= nil then
        d = dd
        if blocked and placeFallback ~= nil then
            ADAutonomousManager.log("%s : couloir de marche arrière devant « %s » gêné par « %s » (à %.1f m de son attelage) : route de sa place « %s »",
                tostring(vehicle.ad.stateModule:getName()), ADAutonomousManager.toolLabel(tool), tostring(who), at or -1, tostring(placeFallback.name))
            return mwp, "marker", placeFallback.name
        end
    end
    local fx, fz = hitch.x + hitch.dirX * d, hitch.z + hitch.dirZ * d
    local best, bestDistance = nil, AutonomousMode.FETCH_ROUTE_RANGE
    -- (14/11) seulement les cases de 100 m autour (GraphManagerGrid.lua), pas tout le réseau
    for _, wp in pairs(ADGraphManager.fpGetWayPointsNear ~= nil and ADGraphManager:fpGetWayPointsNear(fx, fz, bestDistance) or ADGraphManager:getWayPoints()) do
        local dist = MathUtil.vector2Length(wp.x - fx, wp.z - fz)
        local along = (wp.x - hitch.x) * hitch.dirX + (wp.z - hitch.z) * hitch.dirZ
        if dist < bestDistance and along >= AutonomousMode.FETCH_ROUTE_CLEAR then
            best, bestDistance = wp, dist
        end
    end
    if best ~= nil and not startHere(best) then
        return best, "front"
    end
    return nil
end

-- (07/11) aller atteler l'outil choisi : par le réseau, puis devant l'outil, marche arrière, attelage
function AutonomousMode:startFetch(tool)
    local vehicle = self.vehicle
    local name = tostring(vehicle.ad.stateModule:getName())
    self.fetchTool = tool
    self.fetchStuckTimer = 0
    vehicle.ad.onRouteToPark = false
    local okR, wp, kind, markerName, nosePlace, noseAhead = FarmPilotCall(self.fetchSide == "front" and ADFrontFlow.fetchRoutePoint or AutonomousMode.fetchRoutePoint, vehicle, tool) -- (10/11) avant : AutonomousFront.lua
    if not okR then
        ADAutonomousManager.log("ERREUR route vers l'outil : %s", tostring(wp))
        wp, nosePlace, noseAhead = nil, nil, nil
    end
    self.fetchNoseIn = nosePlace -- outil avant au fond d'une place prise en marche arrière : entrée en courbe, voir AutonomousNoseIn.lua
    self.fetchNoseAhead = noseAhead -- ... et m entre le fond de la place et le bout de l'outil (rangé devant un autre)
    AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_fetchGo", ADAutonomousManager.toolLabel(tool))
    if wp ~= nil then
        if kind == "marker" then
            ADAutonomousManager.log("%s : va chercher « %s » par le réseau, vers sa place « %s »", name, ADAutonomousManager.toolLabel(tool), tostring(markerName))
        else
            ADAutonomousManager.log("%s : va chercher « %s » par le réseau, point %s devant l'outil", name, ADAutonomousManager.toolLabel(tool), tostring(wp.id))
        end
        self.fetchStage = "route"
        self.fetchPlace = kind == "marker" and wp or nil
        self.driveToDestinationTask = DriveToDestinationTask:new(vehicle, wp.id)
        if ADDriveGoal ~= nil then ADDriveGoal.set(self.driveToDestinationTask, "AD_fpGoal_fetch", ADAutonomousManager.toolLabel(tool)) end -- but affiché dans l'ATH, voir DriveGoal.lua
        vehicle.ad.taskModule:addTask(self.driveToDestinationTask)
    else
        ADAutonomousManager.log("%s : va chercher « %s »", name, ADAutonomousManager.toolLabel(tool))
        self:startFetchAttach()
    end
end

-- sur la route vers l'outil : dans son axe et assez près (ou arrêté devant lui) -> attelage
function AutonomousMode:monitorFetchRoute(dt)
    local task = self.driveToDestinationTask
    if self.fetchStage ~= "route" or task == nil or self.vehicle.ad.taskModule:getActiveTask() ~= task or self.fetchTool == nil then
        return
    end
    local T = self.fetchSide == "front" and ADFetchFrontToolTask or ADFetchToolTask -- (10/11) avant : FetchFrontToolTask.lua
    local ready, distance, reachable = T.readyFor(self.vehicle, self.fetchTool)
    if distance == nil then
        return
    end
    local name = tostring(self.vehicle.ad.stateModule:getName())
    if ready and distance <= AutonomousMode.FETCH_HANDOVER then
        ADAutonomousManager.log("%s : devant l'outil par le réseau (%.1f m), %s", name, distance, T.APPROACH_TEXT)
        task:finished()
        return
    end
    -- (10/11) outil qui a bougé dans sa place : la route mène où il était, plus où il est. En marche arrière dans la
    -- place, son point d'attelage derrière le tracteur et à portée : on lâche la route et on recule vers lui
    local inPlace
    if self.fetchSide == "front" then
        inPlace = ADFrontFlow.forwardInPlace(self.vehicle, self.fetchPlace)
    else
        inPlace = AutonomousMode.reversingInPlace(self.vehicle, self.fetchPlace)
    end
    if reachable and distance <= AutonomousMode.FETCH_HANDOVER and inPlace then
        ADAutonomousManager.log("%s : outil pas dans l'axe (%.1f m), on lâche la route et on vise son point d'attelage", name, distance)
        task:finished()
        return
    end
    -- (pas en route vers le point d'où une courbe entre dans la place : arrêté par la circulation, il y va quand même,
    -- la courbe ne part que de là)
    if self.fetchNoseIn == nil and math.abs(self.vehicle.lastSpeedReal or 0) < 0.0003 and distance <= AutonomousMode.FETCH_STUCK_RANGE then
        self.fetchStuckTimer = (self.fetchStuckTimer or 0) + dt
        if self.fetchStuckTimer >= AutonomousMode.FETCH_STUCK_TIME then
            ADAutonomousManager.log("%s : arrêté près de l'outil sur le réseau (%.1f m), on finit sans la route", name, distance)
            task:finished()
        end
    else
        self.fetchStuckTimer = 0
    end
end

function AutonomousMode:startFetchAttach()
    self.fetchStage = "attach"
    self.fetchPlace = nil
    self.driveToDestinationTask = nil
    local T = self.fetchSide == "front" and ADFetchFrontToolTask or ADFetchToolTask -- (10/11) avant : FetchFrontToolTask.lua
    self.fetchTask = T:new(self.vehicle, self.fetchTool, true)
    self.fetchTask.noseInPlace = self.fetchNoseIn
    self.fetchTask.noseInAhead = self.fetchNoseAhead
    self.fetchNoseIn = nil
    self.fetchNoseAhead = nil
    self.vehicle.ad.taskModule:addTask(self.fetchTask)
end

-- étapes : « route » (par le réseau) -> « attach » (devant l'outil, marche arrière, attelage) -> départ au champ
function AutonomousMode:handleFetchStage()
    local vehicle = self.vehicle
    local name = tostring(vehicle.ad.stateModule:getName())
    local stage = self.fetchStage
    if stage == "route" then
        self.driveToDestinationTask = nil
        if vehicle.ad.isStoppingWithError then
            self.fetchStage = nil
            vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
            return
        end
        self:startFetchAttach()
        return
    end
    local tool = self.fetchTool
    local result = self.fetchTask ~= nil and self.fetchTask.result or "?"
    self.fetchTask = nil
    self.fetchStage = nil
    self.fetchTool = nil
    local label = tool ~= nil and ADAutonomousManager.toolLabel(tool) or "?"
    if result == "ok" and ADFrontFlow ~= nil and ADFrontFlow.afterFetch(self, tool) then return end -- fin du travail : masse reprise, voir AutonomousFront.lua
    if result == "ok" then
        ADAutonomousManager.log("%s : outil « %s » attelé, départ vers le champ", name, label)
        AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_fetchDone", label)
        -- départ normal du mode Autonome (l'outil choisi est maintenant attelé)
        self:start()
    else
        ADAutonomousManager.log("%s : outil « %s » pas attelé (%s), arrêt", name, label, tostring(result))
        AutonomousMode.message(vehicle, ADMessagesManager.messageTypes.ERROR, 15000, AutonomousMode.FETCH_FAIL_KEYS[result] or "AD_autonomous_fetchFailed", label)
        vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
    end
end
