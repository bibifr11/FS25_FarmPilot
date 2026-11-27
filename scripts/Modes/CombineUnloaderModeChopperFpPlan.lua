-- ============================================================================================================
-- FarmPilot : CombineUnloaderModeChopperFpPlan.lua
-- Adaptateur des bennes d'ENSILEUSE : ce que les bennes lisent de l'ensileuse quand c'est notre plan
-- (FieldWorkTask + FieldWorkTaskChopper.lua, mode Autonome) qui la conduit, avec les MÊMES signaux que sous
-- Courseplay. Logique à part de la moissonneuse (CombineUnloaderModeFpPlan.lua). 17/11/2026
--
-- Ce que les bennes d'ensileuse lisent aujourd'hui (Courseplay) et ce qu'elles reçoivent ici :
-- - « Courseplay au travail » : AutoDrive:getIsCPActive(ensileuse) (CombineUnloaderMode : place derrière en virage,
--   décrochement / îlot ; FollowCombineTask : attente du virage, recul ; FollowCombineTaskChopperDrive / UTurn ;
--   HarvestManagerChopperJob : fin de chantier surveillée ; ADHarvestManager.isCombineDriverWorking : rappel des
--   bennes au champ suivant) -> vrai pendant notre plan (tâche au travail) ;
-- - « en virage » : AutoDrive:getIsCPTurning (et AutoDrive.combineIsTurning) -> manœuvre, recul ou liaison du plan ;
-- - « arrête-toi » : AutoDrive:holdCPCombine -> machine arrêtée 200 ms par appel ;
-- - « attend une benne » : AutoDrive:getIsCPWaitingForUnload -> arrêtée sans benne ; « poche » : jamais ;
-- - le PARCOURS (virage à venir et son côté, décrochement, entrée du rang suivant, points rouge et vert du demi-tour,
--   chemin de l'ensileuse au bout du rang, ligne du rang pour le recul parallèle) : les bennes le lisent sur la
--   conduite Courseplay de la machine (getCpDriveStrategy : parcours en cours, point visé, parcours de travail,
--   virage en cours). Ici une VUE du plan avec les mêmes fonctions de lecture : parcours de travail = les points du
--   plan sans les points de manœuvre (point rouge = dernier point avant une manœuvre, point vert = premier après ;
--   angle de fourrière = manœuvre entre deux points de fourrière ; fin de rang vers une liaison = « par chemin
--   calculé ») ; parcours en cours = ce parcours de travail, et en virage celui du virage (point rouge, points de la
--   manœuvre en marche avant, début de la ligne suivante) ; point visé = celui de la tâche. La vue n'est
--   prêtée à la machine QUE pendant l'appel d'une fonction de lecture des bennes (CombineUnloaderModeCourseplay.lua :
--   getCpRowEntry, getCpTurnAhead, getCpCourseShape, readCpRowTurn ; HandleHarvesterTurnTask : getCpCourse,
--   readCpRowLine), puis la fonction d'origine de la machine est remise : le code de lecture est celui d'avant ;
-- - côté de la goulotte, place à côté (capteurs de culture), fin de champ (AutoDrive.onCpFinished) : rien à adapter.
-- Réglage « Source du parcours » = Courseplay (ou ensileuse qui n'est pas à nous) : notre plan ne conduit jamais,
-- chaque fonction rend exactement l'ancienne réponse.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur AutoDrive:getIsCPActive, :getIsCPTurning,
-- :holdCPCombine, :getIsCPWaitingForUnload, :getIsCPCombineInPocket (ExternalInterface.lua), sur les fonctions de
-- lecture citées plus haut, et ADHarvestManager.isCombineDriverWorking. Chargé par register.lua après
-- AutonomousFieldWorkChopper.lua (donc après les enveloppes de la moissonneuse, CombineUnloaderModeFpPlan.lua).
-- ============================================================================================================

ADFpChopperSignals = {}
local S = ADFpChopperSignals

-- ------------------------------------------------------------------------------------------------------------
-- Outils : la tâche de notre plan qui conduit cette ensileuse
-- ------------------------------------------------------------------------------------------------------------
-- tâche « ensileuse » de notre plan qui conduit cette machine (ou le tracteur de l'ensileuse traînée), sinon nil
function S.taskOf(vehicle)
    if vehicle == nil or FieldWorkTaskChopper == nil or type(vehicle) ~= "table" then
        return nil
    end
    local root = vehicle
    if vehicle.getRootVehicle ~= nil then
        local ok, r = pcall(vehicle.getRootVehicle, vehicle)
        if ok and r ~= nil then
            root = r
        end
    end
    local ad = root.ad
    if ad == nil or ad.stateModule == nil or ad.modes == nil or AutoDrive == nil or AutoDrive.MODE_AUTONOMOUS == nil then
        return nil
    end
    if not ad.stateModule:isActive() then
        return nil
    end
    local mode = ad.modes[AutoDrive.MODE_AUTONOMOUS]
    local ctx = mode ~= nil and mode.fieldWorkStage == "work" and mode.fieldWorkCtx or nil
    local task = ctx ~= nil and ctx.task or nil
    if task == nil or task.chopper == nil or task.aborted then
        return nil
    end
    return task
end

function S.isWorking(vehicle)
    local t = S.taskOf(vehicle)
    return t ~= nil and FieldWorkTaskChopper.isWorking(t)
end

function S.isTurning(vehicle)
    local t = S.taskOf(vehicle)
    return t ~= nil and FieldWorkTaskChopper.isTurning(t)
end

function S.isWaiting(vehicle)
    local t = S.taskOf(vehicle)
    return t ~= nil and FieldWorkTaskChopper.isWaiting(t)
end

function S.hold(vehicle, ms)
    local t = S.taskOf(vehicle)
    if t ~= nil then
        FieldWorkTaskChopper.hold(t, ms or 200)
        return true
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Vue du plan, lue comme un parcours Courseplay
-- ------------------------------------------------------------------------------------------------------------
local function isManeuverPoint(w)
    if FieldWorkTaskFollow ~= nil and FieldWorkTaskFollow.isManeuverPoint ~= nil then
        return FieldWorkTaskFollow.isManeuverPoint(w)
    end
    return w ~= nil and (w.kind == "turn" or w.maneuver ~= nil)
end

-- un parcours : liste de { x, z, p (index du plan), turnStart, headlandTurn, rowEnd } ; ixOf() = point visé
local function newCourse(list, ixOf)
    local c = { list = list }
    function c:getNumberOfWaypoints()
        return #list
    end
    function c:getWaypointPosition(i)
        local e = list[math.max(1, math.min(#list, math.floor(tonumber(i) or 1)))]
        if e == nil then
            return 0, 0, 0
        end
        return e.x, 0, e.z
    end
    function c:getCurrentWaypointIx()
        return ixOf()
    end
    function c:isTurnStartAtIx(i)
        local e = list[i]
        return e ~= nil and e.turnStart == true
    end
    function c:isHeadlandTurnAtIx(i)
        local e = list[i]
        return e ~= nil and e.headlandTurn == true
    end
    function c:getWaypoint(i)
        local e = list[i]
        return { isRowEnd = function()
            return e ~= nil and e.rowEnd == true
        end }
    end
    return c
end

-- premier index de liste dont le point du plan est >= p (ou le dernier)
local function firstAtOrAfter(list, p)
    local lo, hi = 1, #list
    if hi == 0 then
        return nil
    end
    if list[hi].p < p then
        return hi
    end
    while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        if list[mid].p < p then
            lo = mid + 1
        else
            hi = mid
        end
    end
    return lo
end

-- la vue d'une tâche (construite une fois : le plan ne change pas pendant le travail)
S.TURN_COURSE_AFTER = 20 -- m de la ligne suivante ajoutés au parcours d'un virage (comme le parcours de virage Courseplay)
function S.buildView(task)
    local wps = task.wps or {}
    local fw = {}
    for p, w in ipairs(wps) do
        if not isManeuverPoint(w) and w.reverse ~= true then
            fw[#fw + 1] = { x = w.x, z = w.z, p = p, kind = w.kind, raise = w.raise == true }
        end
    end
    local turns, uTurns, headlandTurns = 0, 0, 0
    for j = 1, #fw - 1 do
        local a, b = fw[j], fw[j + 1]
        local between = false
        for p = a.p + 1, b.p - 1 do
            if isManeuverPoint(wps[p]) then
                between = true
                break
            end
        end
        if between then
            a.turnStart = true
            turns = turns + 1
            if a.kind == "headland" and b.kind == "headland" then
                b.headlandTurn = true
                headlandTurns = headlandTurns + 1
            else
                uTurns = uTurns + 1
            end
        elseif a.raise and b.kind == "link" then
            a.rowEnd = true
        end
    end
    local view = { fw = fw, task = task, turnCourses = {} }
    view.fwCourse = newCourse(fw, function()
        return firstAtOrAfter(fw, task.idx) or 1
    end)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log("%s : ensileuse : parcours lu par les bennes : %d points de travail sur %d, %d virages (%d de bout de rang, %d angles de fourrière)",
            task:name(), #fw, #wps, turns, uTurns, headlandTurns)
    end
    return view
end

-- parcours d'un virage (point rouge j -> point vert j + 1) : le point rouge, les points de la manœuvre en marche
-- avant, puis TURN_COURSE_AFTER m de la ligne suivante
function S.turnCourse(view, j)
    local tc = view.turnCourses[j]
    if tc ~= nil then
        return tc
    end
    local fw, wps, task = view.fw, view.task.wps, view.task
    local a = fw[j]
    local list = { { x = a.x, z = a.z, p = a.p } }
    local last = fw[j + 1] ~= nil and fw[j + 1].p or a.p
    for p = a.p + 1, last - 1 do
        local w = wps[p]
        if w.reverse ~= true then
            list[#list + 1] = { x = w.x, z = w.z, p = p }
        end
    end
    local walked = 0
    for k = j + 1, #fw do
        local e = fw[k]
        local prev = list[#list]
        walked = walked + math.sqrt((e.x - prev.x) ^ 2 + (e.z - prev.z) ^ 2)
        list[#list + 1] = { x = e.x, z = e.z, p = e.p }
        if k > j + 1 and walked >= S.TURN_COURSE_AFTER then
            break
        end
    end
    tc = newCourse(list, function()
        return firstAtOrAfter(list, task.idx) or 1
    end)
    view.turnCourses[j] = tc
    return tc
end

-- la « conduite Courseplay » vue par les bennes (même forme : parcours en cours et son point visé (ppc), parcours de
-- travail, en virage, contexte du virage)
function S.strategyOf(vehicle)
    local task = S.taskOf(vehicle)
    if task == nil then
        return nil
    end
    local c = task.chopper
    if c.view == nil then
        c.view = S.buildView(task)
    end
    local view = c.view
    local st = c.strategy
    if st == nil then
        st = { fieldWorkCourse = view.fwCourse, fpPlan = true }
        st.ppc = { getCurrentWaypointIx = function()
            return st.current:getCurrentWaypointIx()
        end }
        function st:getCurrentCourse()
            return st.current
        end
        function st:getFieldworkCourse()
            return view.fwCourse
        end
        function st:isTurning()
            return FieldWorkTaskChopper.isTurning(task)
        end
        c.strategy = st
    end
    -- hors virage : le parcours de travail ; en virage : celui du virage, avec son point rouge (dernier point de
    -- travail avant) et son point vert (premier après)
    st.turnContext = nil
    st.current = view.fwCourse
    if FieldWorkTaskChopper.isTurning(task) then
        local nextIx = firstAtOrAfter(view.fw, task.idx)
        if nextIx ~= nil and nextIx > 1 and view.fw[nextIx].p >= task.idx then
            st.turnContext = { turnStartWpIx = nextIx - 1, turnEndWpIx = nextIx }
            st.current = S.turnCourse(view, nextIx - 1)
        end
    end
    return st
end

-- appelle base(...) avec la vue prêtée à la machine (getCpDriveStrategy), puis remet la fonction d'origine
function S.withStrategy(machine, st, base, ...)
    local had = rawget(machine, "getCpDriveStrategy")
    machine.getCpDriveStrategy = function()
        return st
    end
    local r = table.pack(pcall(base, ...))
    machine.getCpDriveStrategy = had
    if not r[1] then
        error(r[2], 0)
    end
    return table.unpack(r, 2, r.n)
end

local function wrapReader(tbl, name, machineOf)
    local base = tbl ~= nil and tbl[name] or nil
    if base == nil then
        return
    end
    tbl[name] = function(a, ...)
        local machine = machineOf(a)
        local st = type(machine) == "table" and S.strategyOf(machine) or nil
        if st == nil then
            return base(a, ...)
        end
        return S.withStrategy(machine, st, base, a, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if AutoDrive ~= nil then
    local baseActive = AutoDrive.getIsCPActive
    if baseActive ~= nil then
        function AutoDrive:getIsCPActive(vehicle)
            if S.isWorking(vehicle) then
                return true
            end
            return baseActive(self, vehicle)
        end
    end

    local baseTurning = AutoDrive.getIsCPTurning
    if baseTurning ~= nil then
        function AutoDrive:getIsCPTurning(vehicle)
            if S.taskOf(vehicle) ~= nil then
                return S.isTurning(vehicle)
            end
            return baseTurning(self, vehicle)
        end
    end

    local baseHold = AutoDrive.holdCPCombine
    if baseHold ~= nil then
        function AutoDrive:holdCPCombine(vehicle)
            if S.hold(vehicle, 200) then
                return
            end
            return baseHold(self, vehicle)
        end
    end

    local baseWaiting = AutoDrive.getIsCPWaitingForUnload
    if baseWaiting ~= nil then
        function AutoDrive:getIsCPWaitingForUnload(vehicle)
            if S.taskOf(vehicle) ~= nil then
                return S.isWaiting(vehicle)
            end
            return baseWaiting(self, vehicle)
        end
    end

    local basePocket = AutoDrive.getIsCPCombineInPocket
    if basePocket ~= nil then
        function AutoDrive:getIsCPCombineInPocket(vehicle)
            if S.taskOf(vehicle) ~= nil then
                return false
            end
            return basePocket(self, vehicle)
        end
    end
end

-- lecture du parcours par les bennes (CombineUnloaderModeCourseplay.lua) : la machine est le 1er argument
if CombineUnloaderMode ~= nil then
    local function first(a)
        return a
    end
    for _, name in ipairs({ "getCpRowEntry", "getCpTurnAhead", "getCpCourseShape", "readCpRowTurn" }) do
        wrapReader(CombineUnloaderMode, name, first)
    end
end

-- demi-tour de la benne en bout de rang (HandleHarvesterTurnTaskHarvesterWay / ReverseToPipe) : la machine est self.combine
if HandleHarvesterTurnTask ~= nil then
    local function combineOf(task)
        return type(task) == "table" and task.combine or nil
    end
    for _, name in ipairs({ "getCpCourse", "readCpRowLine" }) do
        wrapReader(HandleHarvesterTurnTask, name, combineOf)
    end
end

if ADHarvestManager ~= nil and ADHarvestManager.isCombineDriverWorking ~= nil then
    local baseWorking = ADHarvestManager.isCombineDriverWorking
    function ADHarvestManager.isCombineDriverWorking(vehicle)
        if S.isWorking(vehicle) then
            return true
        end
        return baseWorking(vehicle)
    end
end

return S
