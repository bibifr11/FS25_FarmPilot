-- FarmPilot : AutonomousHeaderSpotSpread.lua
-- Recherche de la place de la remorque porte-barre étalée sur plusieurs images.
--
-- Au départ vers le champ, ADHeaderFlow.checkRouteStop (AutonomousHeaderSpot.lua, enveloppé dans
-- AutonomousHeaderGateRun.lua) cherche où poser la remorque : le long de la route, puis hors de la route
-- (findYardSpots, deux passes), puis dans le champ à récolter. Fait d'un coup, ce calcul pouvait figer le jeu
-- plusieurs secondes (perf.xml du 27/12 : une image de 12,6 s).
--
-- Le jeu n'a pas la bibliothèque coroutine : le calcul est rejoué à chaque image, chaque morceau déjà fait est
-- rendu tel quel (ADHeaderFlow.spreadCall, unités gardées dans l'ordre des appels, comme FPPlan.memoCall), un
-- morceau neuf n'est commencé que s'il reste du temps dans l'image. Quand le temps manque, le calcul s'arrête
-- (erreur ADHeaderFlow.SPREAD_PAUSE), ce qu'il avait changé est remis comme avant (champs du travail et du mode,
-- points de la route, lignes de log), et il reprend à l'image suivante. Les places choisies sont les mêmes
-- qu'avant : mêmes contrôles, même ordre.
--
-- Pendant le calcul, le tracteur attend sur place et la fenêtre le dit (AD_task_fpHeaderSpotSearch).
-- Chargé par registerModes.lua après AutonomousHeaderGate.lua et AutonomousHeaderStuck.lua.
-- ------------------------------------------------------------------------------------------------------------

ADHeaderFlow.SPREAD = true              -- false : comme avant (tout dans la même image)
ADHeaderFlow.SPREAD_BUDGET_MS = 8       -- ms de calcul neuf par image, comptées à partir du premier morceau neuf (la relecture des morceaux faits n'en prend pas ; un morceau commencé est fini)
ADHeaderFlow.SPREAD_PAUSE = { "pause du calcul étalé de la place de la barre" }

local function nowMs()
    if getTimeSec ~= nil then
        return getTimeSec() * 1000
    end
    return 0
end

local function pack(...)
    return { n = select("#", ...), ... }
end

local unpackR = unpack or table.unpack

function ADHeaderFlow.isSpreadPause(err)
    return err == ADHeaderFlow.SPREAD_PAUSE
end

-- calcul en cours : { level = { seq, memo }, deadline, fresh, buf }
ADHeaderFlow.spreadRun = nil

-- unité gardée : rendue telle quelle si elle est déjà faite, sinon faite (si le temps le permet) et gardée.
-- mayPause false : jamais de pause en entrant (unité appelée sous FarmPilotCall, qui prendrait la pause pour une erreur)
local function unitCall(tag, mayPause, fn, ...)
    local S = ADHeaderFlow.spreadRun
    if S == nil then
        return fn(...)
    end
    local lvl = S.level
    lvl.seq = lvl.seq + 1
    local seq = lvl.seq
    local e = lvl.memo[seq]
    if e ~= nil and e.tag ~= tag then
        -- le calcul n'a pas pris le même chemin qu'à l'image d'avant : la suite est refaite
        for i = #lvl.memo, seq, -1 do
            lvl.memo[i] = nil
        end
        e = nil
        S.diverged = S.diverged + 1
    end
    if e ~= nil and e.done then
        if e.notes ~= nil then
            for _, f in ipairs(e.notes) do
                f()
                S.notes[#S.notes + 1] = f
            end
        end
        if e.logs ~= nil then
            for _, l in ipairs(e.logs) do
                S.buf[#S.buf + 1] = l
            end
        end
        return unpackR(e.res, 1, e.res.n)
    end
    if e == nil then
        if S.deadline == nil then
            -- (27/12) premier morceau neuf de l'image : le temps compte à partir d'ici
            local now = nowMs()
            S.replayMs = now - S.start
            S.deadline = now + ADHeaderFlow.SPREAD_BUDGET_MS
        elseif mayPause and S.fresh > 0 and nowMs() >= S.deadline then
            lvl.seq = seq - 1
            error(ADHeaderFlow.SPREAD_PAUSE, 0)
        end
        e = { tag = tag, done = false, child = { seq = 0, memo = {} } }
        lvl.memo[seq] = e
    end
    e.child.seq = 0
    S.level = e.child
    local outer = S.buf
    S.buf = {}
    local outerNotes = S.notes
    S.notes = {}
    local child = e.child
    local t0 = nowMs()
    local r = pack(pcall(fn, ...))
    local spent = nowMs() - t0
    if child.seq == 0 then
        -- morceau sans morceau dedans : le plus long de l'image, et le temps par sorte de morceau (mesure)
        if spent > S.slowMs then
            S.slowMs, S.slowTag = spent, tag
        end
        local k = S.tags[tag]
        if k == nil then
            k = { ms = 0, n = 0 }
            S.tags[tag] = k
        end
        k.ms, k.n = k.ms + spent, k.n + 1
    end
    S.level = lvl
    local logs = S.buf
    S.buf = outer
    local notes = S.notes
    S.notes = outerNotes
    for _, f in ipairs(notes) do
        outerNotes[#outerNotes + 1] = f
    end
    if not r[1] then
        for _, l in ipairs(logs) do
            outer[#outer + 1] = l
        end
        error(r[2], 0)
    end
    e.done = true
    e.child = nil
    e.logs = #logs > 0 and logs or nil
    e.notes = #notes > 0 and notes or nil
    for _, l in ipairs(logs) do
        outer[#outer + 1] = l
    end
    e.res = pack(unpackR(r, 2, r.n))
    S.fresh = S.fresh + 1
    return unpackR(e.res, 1, e.res.n)
end

function ADHeaderFlow.spreadCall(tag, fn, ...)
    return unitCall(tag, true, fn, ...)
end

-- (27/12) effet de bord à refaire quand le morceau qui l'a fait est relu (relevé du diagnostic) : fait tout de
-- suite, puis gardé avec le morceau en cours
function ADHeaderFlow.spreadNote(f)
    f()
    local S = ADHeaderFlow.spreadRun
    if S ~= nil then
        S.notes[#S.notes + 1] = f
    end
end

-- (27/12) calculs de marche arrière (appelés sous FarmPilotCall par backInTry et crossTry) : unités gardées sans
-- pause en entrant ; ils ne changent ni le travail ni la route (backInRoute, roadBackRoute le font ensuite)
for _, name in ipairs({ "backInPlan", "roadBackPlan", "crossPlan" }) do
    local basePlan = ADHeaderFlow[name]
    if basePlan ~= nil then
        ADHeaderFlow[name] = function(...)
            if ADHeaderFlow.spreadRun == nil then
                return basePlan(...)
            end
            return unitCall(name, false, basePlan, ...)
        end
    end
end

-- recherche de la route : une unité (elle laisse job.roadWhy, rendu avec elle)
if ADHeaderFlow.findRouteStop ~= nil then
    local baseFindRouteStop = ADHeaderFlow.findRouteStop
    local function findRouteStopUnit(t, job, wayPoints, current)
        local i, fromEnd, endWhy = baseFindRouteStop(t, job, wayPoints, current)
        return i, fromEnd, endWhy, job.roadWhy
    end
    function ADHeaderFlow.findRouteStop(t, job, wayPoints, current)
        if ADHeaderFlow.spreadRun == nil then
            return baseFindRouteStop(t, job, wayPoints, current)
        end
        local i, fromEnd, endWhy, roadWhy = ADHeaderFlow.spreadCall("route", findRouteStopUnit, t, job, wayPoints, current)
        job.roadWhy = roadWhy
        return i, fromEnd, endWhy
    end
end

local function copyKeys(tbl)
    local c = {}
    for k, v in pairs(tbl) do
        c[k] = v
    end
    return c
end

local function restoreKeys(tbl, saved)
    for k in pairs(tbl) do
        if saved[k] == nil then
            tbl[k] = nil
        end
    end
    for k, v in pairs(saved) do
        tbl[k] = v
    end
end

local function logNow(l)
    ADAutonomousManager.log(unpackR(l, 1, l.n))
end

-- pause pas renouvelée depuis HOLD_MAX ms : le calcul ne vit plus (travail retiré), le tracteur repart
local HOLD_MAX = 1000
local function holding(task)
    return task ~= nil and task.fpSpreadHold ~= nil and (g_time or 0) - task.fpSpreadHold < HOLD_MAX
end
ADHeaderFlow.spreadHolding = holding

local function holdTask(task, on)
    if task ~= nil then
        task.fpSpreadHold = on and (g_time or 0) or nil
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppe de checkRouteStop : un morceau du calcul par image, le tracteur arrêté tant que ce n'est pas fini
-- ------------------------------------------------------------------------------------------------------------
if ADHeaderFlow.checkRouteStop ~= nil then
    local baseCheckRouteStop = ADHeaderFlow.checkRouteStop
    function ADHeaderFlow.checkRouteStop(mode, job)
        if not ADHeaderFlow.SPREAD or ADHeaderFlow.spreadRun ~= nil or job == nil
            or mode.headerStopChecked or job.phase ~= "deliver" then
            return baseCheckRouteStop(mode, job)
        end
        local t = mode.vehicle
        local task = mode.driveToDestinationTask
        local sp = job.fpSpread
        if sp ~= nil and sp.task ~= task then
            -- la route a changé (nouvelle tâche) : le calcul repart de zéro
            holdTask(sp.task, false)
            job.fpSpread = nil
            sp = nil
        end
        local dpm = t.ad ~= nil and t.ad.drivePathModule or nil
        local wayPoints = dpm ~= nil and dpm.wayPoints or nil
        if task == nil or wayPoints == nil then
            return baseCheckRouteStop(mode, job)
        end
        if sp == nil then
            sp = { task = task, level = { seq = 0, memo = {} }, frames = 0, longest = 0, started = g_time or 0 }
            job.fpSpread = sp
        end
        local savedJob, savedMode, savedPoints = copyKeys(job), copyKeys(mode), copyKeys(wayPoints)
        local start = nowMs()
        local S = { level = sp.level, deadline = nil, fresh = 0, buf = {}, notes = {}, diverged = 0, slowMs = 0, slowTag = nil,
            start = start, replayMs = nil, tags = {} }
        sp.level.seq = 0
        local rawLog = ADAutonomousManager.log
        ADAutonomousManager.log = function(...)
            S.buf[#S.buf + 1] = pack(...)
        end
        ADHeaderFlow.spreadRun = S
        local r = pack(pcall(baseCheckRouteStop, mode, job))
        ADHeaderFlow.spreadRun = nil
        ADAutonomousManager.log = rawLog
        local spent = nowMs() - start
        sp.frames = sp.frames + 1
        sp.longest = math.max(sp.longest, spent)
        sp.diverged = (sp.diverged or 0) + S.diverged
        if S.slowMs > (sp.slowMs or 0) then
            sp.slowMs, sp.slowTag = S.slowMs, S.slowTag
        end
        sp.replayMs = (sp.replayMs or 0) + (S.replayMs or spent)
        sp.newMs = (sp.newMs or 0) + spent - (S.replayMs or spent)
        sp.tags = sp.tags or {}
        for tag, k in pairs(S.tags) do
            local a = sp.tags[tag]
            if a == nil then
                a = { ms = 0, n = 0 }
                sp.tags[tag] = a
            end
            a.ms, a.n = a.ms + k.ms, a.n + k.n
        end
        if not r[1] and r[2] == ADHeaderFlow.SPREAD_PAUSE then
            -- pas fini : tout est remis comme avant, le tracteur attend, la suite à l'image suivante
            restoreKeys(job, savedJob)
            restoreKeys(mode, savedMode)
            restoreKeys(wayPoints, savedPoints)
            job.fpSpread = sp
            holdTask(task, true)
            return
        end
        job.fpSpread = nil
        holdTask(task, false)
        for _, l in ipairs(S.buf) do
            logNow(l)
        end
        if not r[1] then
            -- erreur du calcul : écrite, la route reste comme elle est (va au bout)
            restoreKeys(wayPoints, savedPoints)
            mode.headerStopChecked = true
            ADHeaderFlow.log("%s : ERREUR recherche de la place de la remorque : %s", ADHeaderFlow.vehicleName(t), tostring(r[2]))
            return
        end
        if sp.frames > 1 then
            ADHeaderFlow.log("%s : place de la remorque cherchée en %d images (%.1f s d'attente), image la plus longue %.0f ms, morceau le plus long %.0f ms (%s)%s",
                ADHeaderFlow.vehicleName(t), sp.frames, ((g_time or 0) - sp.started) / 1000, sp.longest, sp.slowMs or 0, tostring(sp.slowTag),
                sp.diverged > 0 and string.format(", %d reprise(s) d'un autre chemin", sp.diverged) or "")
            -- (27/12) où passe le temps : calcul neuf, relecture des morceaux faits, sortes de morceaux les plus lourdes
            local list = {}
            for tag, k in pairs(sp.tags or {}) do
                list[#list + 1] = { tag = tag, ms = k.ms, n = k.n }
            end
            table.sort(list, function(a, b) return a.ms > b.ms end)
            local parts = {}
            for i = 1, math.min(6, #list) do
                parts[#parts + 1] = string.format("%s %.0f ms (%d)", list[i].tag, list[i].ms, list[i].n)
            end
            ADHeaderFlow.log("%s : temps de la recherche : calcul neuf %.0f ms, relecture %.0f ms (%.1f ms par image) ; plus lourds : %s",
                ADHeaderFlow.vehicleName(t), sp.newMs or 0, sp.replayMs or 0, (sp.replayMs or 0) / sp.frames, table.concat(parts, ", "))
        end
        return unpackR(r, 2, r.n)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Le tracteur attend sur place pendant le calcul, et la fenêtre le dit
-- ------------------------------------------------------------------------------------------------------------
if DriveToDestinationTask ~= nil and DriveToDestinationTask.updateArrival ~= nil then
    local baseArrival = DriveToDestinationTask.updateArrival
    function DriveToDestinationTask:updateArrival(dt)
        if holding(self) then
            local sdm = self.vehicle.ad.specialDrivingModule
            sdm:stopVehicle()
            sdm:update(dt)
            return true
        end
        return baseArrival(self, dt)
    end
end

if DriveToDestinationTask ~= nil and DriveToDestinationTask.getI18nInfo ~= nil then
    local baseInfo = DriveToDestinationTask.getI18nInfo
    function DriveToDestinationTask:getI18nInfo()
        if holding(self) then
            return "$l10n_AD_task_fpHeaderSpotSearch;"
        end
        return baseInfo(self)
    end
end

-- arrêté pour le calcul, le tracteur n'est pas « bloqué devant un objet fixe » (AutonomousHeaderStuck.lua)
if ADHeaderFlow.stuckMonitor ~= nil then
    local baseStuckMonitor = ADHeaderFlow.stuckMonitor
    function ADHeaderFlow.stuckMonitor(mode, dt)
        local job = mode.vehicle ~= nil and mode.vehicle.ad ~= nil and mode.vehicle.ad.fpHeaderJob or nil
        if job ~= nil and job.fpSpread ~= nil and holding(job.fpSpread.task)
            and mode.vehicle.ad.taskModule ~= nil and mode.vehicle.ad.taskModule:getActiveTask() == job.fpSpread.task then
            mode.stuckTime, mode.stuckCheck = 0, 0
            return
        end
        return baseStuckMonitor(mode, dt)
    end
end
