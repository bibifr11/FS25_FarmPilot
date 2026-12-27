-- ============================================================================================================
-- FarmPilot : ExitFieldTaskNearest.lua
-- Benne de récolte : l'entrée du champ ne donne aucun trajet, elle sort au plus proche.
--
-- D'où ça vient (27/12, 1.8.4.3, OptiTraxx, champs 26-27) : benne pleine au champ, l'entrée essayée toutes les 10 s, sans fin.
--
-- Règles (réglage « Sortie de champ ») :
-- - par défaut : l'entrée d'abord ; pas de trajet : les autres points, du plus proche au plus loin, puis de nouveau l'entrée ;
-- - culture sur Strict : l'entrée avec le calcul à la vraie largeur (la route sur ENTRANCE m), puis au plus proche, puis la
--   grille vers l'entrée ; la grille tout de suite si ce calcul s'arrête loin de l'entrée (trop loin pour lui) ;
-- - « Le plus proche » : le plus proche tout de suite ;
-- - culture sur Strict : la route est rejointe à n'importe quel endroit où elle passe (PathFinderModuleTrackExit.lua) ;
-- - rien devant, mais un trajet après un recul : elle recule d'abord (ExitFieldTaskBack.lua) ;
-- - jamais de sortie forcée à travers la culture : rien trouvé, elle attend RETRY_DELAY et recommence.
-- Les bennes d'ensileuse gardent leur sortie par l'entrée seulement.
--
-- Branché par : ExitFieldTaskExitPoints.lua (startExitPlanning), ExitFieldTask:startExitPlanning, :handleNoExitRoute,
-- :onExitRouteSet, :setUp. Après ExitFieldTaskEntrance.lua. Lignes [AD-Exit].
-- ============================================================================================================
ADNearestExit = {}
local N = ADNearestExit
N.EVERY = 5       -- m entre deux endroits regardés sur la route
N.FIELD = 24      -- m du champ, au plus
N.FIELD_STEP = 4  -- m entre deux lectures autour de l'endroit
N.ENTRANCE = 26   -- m de l'entrée : la route rejointe jusque là, c'est encore sortir par l'entrée
N.ENTRANCE_STATES = 3000 -- positions essayées au plus vers l'entrée, pour chaque marge

-- l'entrée vient d'échouer : vrai si d'autres points peuvent être essayés ; aucun autre : elle attend et réessaie l'entrée
function N.allowed(task)
    if not ExitFieldTask.isCombineUnloader(task.vehicle) or #task.candidates < 2 then
        return false
    end
    task.vehicle.ad.fpNearestExit = true
    return true
end

local function nearField(x, z)
    for r = 0, N.FIELD, N.FIELD_STEP do
        for a = 0, 7 do
            if PathFinderModule.getMapOnFieldAt(x + math.cos(a * math.pi / 4) * r, z + math.sin(a * math.pi / 4) * r) then
                return true
            end
        end
    end
    return false
end

-- la route de l'entrée et du point le plus proche jusqu'à la destination : un endroit tous les EVERY m, près du champ ;
-- entrance (point du réseau) : seulement la route qui part de ce point, à ENTRANCE m au plus
function N.places(task, entrance)
    local v, places, seen = task.vehicle, {}, {}
    local state = v.ad.stateModule
    local x, _, z = getWorldTranslation(v.components[1].node)
    local destination = task.exitDestinationId or state:getSecondWayPoint()
    local starts = entrance ~= nil and {entrance.id} or {task.exitEntranceId or state:getFirstWayPoint() or 0, v:getClosestWayPoint() or 0}
    for _, from in ipairs(starts) do
        local route = from ~= 0 and ADGraphManager:pathFromTo(from, destination, nil, v) or {}
        for i = 1, #route - 1 do
            local a, b = route[i], route[i + 1]
            local dx, dz = b.x - a.x, b.z - a.z
            local length = MathUtil.vector2Length(dx, dz)
            local k = tostring(a.id) .. ">" .. tostring(b.id)
            if length > 0.1 and not seen[k] then
                seen[k] = true
                dx, dz = dx / length, dz / length
                local n = math.max(1, math.ceil(length / N.EVERY))
                for j = 1, n do
                    local px, pz = a.x + dx * length * j / n, a.z + dz * length * j / n
                    local near = entrance ~= nil and MathUtil.vector2Length(px - entrance.x, pz - entrance.z) <= N.ENTRANCE
                        or entrance == nil and MathUtil.vector2Length(px - x, pz - z) <= ExitFieldTask.CANDIDATE_MAX_DISTANCE
                    if near and nearField(px, pz) then
                        places[#places + 1] = {x = px, z = pz, dx = dx, dz = dz, h = math.atan2(dx, dz), id = b.id}
                    end
                end
            end
        end
    end
    return places
end

-- la grille vers l'entrée, une fois par tour d'essais
local function startGrid(task)
    task.fpGridTried, task.fpGridNow = true, true
    task.candidateIndex = 0
    return task:startPathPlanning()
end

-- l'entrée avec le calcul à la vraie largeur ; aucun endroit de la route près du champ : la grille
local function setEntranceRoad(task, candidate)
    local pf = task.vehicle.ad.pathFinderModule
    if task.fpGridNow or task.candidateIndex ~= 1 or not ExitFieldTask.entranceOnly(task.vehicle) then
        return
    end
    local places = N.places(task, candidate.wp)
    if #places == 0 then
        task.fpGridTried, task.fpGridNow = true, true
        return
    end
    task.fpRoad = {list = task.candidates, places = places, axis = N.places(task), only = true, entrance = true, maxStates = N.ENTRANCE_STATES, target = pf.target,
        noBack = ADExitBack.off(task)}
    pf.fpExitRoad = task.fpRoad
    print(string.format("[AD-Exit] %s: sortie par l'entree, %d endroits de la route regardes", tostring(task.vehicle:getName()), #places))
end

local baseStart = ExitFieldTask.startExitPlanning
function ExitFieldTask:startExitPlanning(...)
    local ad = self.vehicle.ad
    if ad.fpNearestExit and not self.directExit and self.candidates ~= nil and self.candidateIndex >= #self.candidates and ExitFieldTask.entranceOnly(self.vehicle) then
        print(string.format("[AD-Exit] %s: ni l'entree du champ ni un autre point (%d) n'ont donne de trajet propre, nouvel essai dans %d s", tostring(self.vehicle:getName()),
            #self.candidates, ExitFieldTask.RETRY_DELAY / 1000))
        self.candidates, ad.fpNearestExit, self.fpBothTried = nil, nil, true -- fpBothTried : texte (UnloaderStateTexts.lua)
        self.retryDelay = ExitFieldTask.RETRY_DELAY
        self.state = ExitFieldTask.STATE_DELAY_PATHPLANNING
        return false
    end
    self.fpBothTried = nil
    if self.candidates == nil then -- nouveau tour d'essais
        self.fpGridTried, self.fpGridNow, self.fpRoad = nil, nil, nil
    end
    local started = baseStart(self, ...)
    local pf = ad.pathFinderModule
    pf.fpExitRoad = nil
    local candidate = self.candidates ~= nil and self.candidates[self.candidateIndex] or nil
    if not started or self.directExit or candidate == nil or not ExitFieldTask.isCombineUnloader(self.vehicle)
        or not ADStrictCrop.judges(pf) then
        return started
    end
    if candidate.entrance then
        setEntranceRoad(self, candidate)
        return started
    end
    if self.fpRoad == nil or self.fpRoad.list ~= self.candidates or self.fpRoad.entrance then
        self.fpRoad = {list = self.candidates, places = N.places(self), only = ad.fpNearestExit == true, past = self.fpRoad, noBack = ADExitBack.off(self)}
        print(string.format("[AD-Exit] %s: sortie au plus proche, %d endroits de la route regardes", tostring(self.vehicle:getName()), #self.fpRoad.places))
    end
    if #self.fpRoad.places > 0 then
        self.fpRoad.target = pf.target
        pf.fpExitRoad = self.fpRoad
    end
    return started
end

-- la route entière a été essayée d'un coup : pas un point après l'autre ensuite
local baseNoRoute = ExitFieldTask.handleNoExitRoute
function ExitFieldTask:handleNoExitRoute(...)
    local road = self.fpRoad
    if road == nil or not road.only and road.back == nil or road.list ~= self.candidates or self.directExit then
        return baseNoRoute(self, ...)
    end
    if road.back ~= nil and not self.fpGridNow then
        ADExitBack.start(self, road.back) -- ExitFieldTaskBack.lua
        return
    end
    if self.fpGridNow then
        if not self.stayOnFieldUsed then -- la grille a fini, herbe du bord comprise
            self.fpGridNow = nil
            if not road.entrance then -- la route entière a déjà été essayée
                self.candidateIndex = #self.candidates
            end
        end
    elseif road.entrance then
        self.stayOnFieldUsed = false
        if road.sure and #self.candidates > 1 then
            self:startPathPlanning() -- au plus proche
        else
            startGrid(self)
        end
        return
    elseif road.failed then
        self.stayOnFieldUsed = false
        if not self.fpGridTried then
            startGrid(self)
            return
        end
        self.candidateIndex = #self.candidates
    end
    return baseNoRoute(self, ...)
end

local baseRouteSet = ExitFieldTask.onExitRouteSet
function ExitFieldTask:onExitRouteSet(...)
    local road = self.vehicle.ad.pathFinderModule.fpExitRoad
    if road ~= nil and road.won ~= nil and self.fpRoad == road then
        if not road.entrance then -- l'entrée reste le point de sortie publié : les autres bennes la connaissent
            self.exitPoint = {x = road.won.x, z = road.won.z, id = road.won.id}
        end
        road.won = nil
    end
    return baseRouteSet(self, ...)
end

local baseSetUp = ExitFieldTask.setUp
function ExitFieldTask:setUp(...)
    self.vehicle.ad.fpNearestExit = nil
    return baseSetUp(self, ...)
end
