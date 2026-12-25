-- ============================================================================================================
-- FarmPilot : FarmPilotPerf.lua
-- Commande console « fpPerf » : mesure le temps que prend FarmPilot à chaque image et l'écrit dans log.txt (14/11).
--
-- D'où ça vient : retour d'un joueur le 14/11 (ralentissements avec 3 moissonneuses et 9 tracteurs). Sans mesure, on
-- ne sait pas si le temps part dans FarmPilot, dans un autre mod ou dans le jeu : le joueur lance « fpPerf » dans la
-- console (touche ²), laisse tourner, puis envoie son log.txt.
--
-- Règle :
-- - « fpPerf » : mesure 60 s ; « fpPerf 120 » : 120 s (10 à 600) ; « fpPerf stop » : arrête ;
-- - toutes les 10 s une ligne « [FarmPilot Perf] » : images par seconde du jeu, ms par image prises par FarmPilot
--   (véhicules, général dont calcul de chemin, affichage), pic, recherches du point le plus proche et calculs de
--   route ; puis les véhicules les plus lourds ; à la fin, la moyenne de toute la mesure ;
-- - rien n'est mesuré tant que la commande n'est pas lancée : les enveloppes ne sont posées qu'au lancement et
--   enlevées à la fin.
--
-- Enveloppes (seulement pendant la mesure) : AutoDrive:update, AutoDrive:draw, AutoDrive:onUpdate,
-- AutoDrive:onUpdateTick, AutoDrive:onDrawUIInfo, ADScheduler:update, ADGraphManager:pathFromTo, getPathTo.
-- Les recherches du point le plus proche sont comptées par GraphManagerGrid.lua. Commande posée au chargement de la
-- carte (AutoDrive:loadMap), enlevée à sa fermeture (AutoDrive:deleteMap). Chargé par register.lua.
-- (07/12) Écouteurs de FarmPilot mesurés aussi (dessins au sol, aperçu, fenêtre du plan, pesée...) ; durée réelle
-- des images (horloge, pas le dt du jeu, plafonné quand le jeu rame) ; version de test seulement (ADTestLogs
-- présent) : mesure lancée toute seule quand le jeu reste sous AUTO_FPS images/s, puis pause AUTO_PAUSE_MS.
-- ============================================================================================================

ADFarmPilotPerf = {}

ADFarmPilotPerf.DEFAULT_SECONDS = 60
ADFarmPilotPerf.MIN_SECONDS = 10
ADFarmPilotPerf.MAX_SECONDS = 600
ADFarmPilotPerf.REPORT_INTERVAL = 10000 -- ms entre deux lignes
ADFarmPilotPerf.TOP_VEHICLES = 5

ADFarmPilotPerf.active = false

-- [FP-DEBUT Perf-auto]
ADFarmPilotPerf.AUTO_FPS = 15            -- images/s sous lesquelles le jeu est dit lent
ADFarmPilotPerf.AUTO_SLOW_MS = 5000      -- ms d'images lentes cumulées avant de lancer la mesure
ADFarmPilotPerf.AUTO_SECONDS = 30        -- durée de la mesure automatique
ADFarmPilotPerf.AUTO_PAUSE_MS = 120000   -- ms après une mesure automatique avant la suivante
ADFarmPilotPerf.AUTO_GAP_MS = 2000       -- image plus longue (pause, menu, chargement) : pas comptée
-- écouteurs de FarmPilot comptés dans le temps du mod (update / draw)
ADFarmPilotPerf.LISTENERS = { "FieldWorkTaskDraw", "FPDrivePathDraw", "FPFieldGround", "FPPlanPreview", "FPPlanWindow",
    "ADAddon", "ADAddonRearTool", "ADAddonWeighing" }
-- montrés à part, déjà dans le temps général (appelés depuis AutoDrive:update)
ADFarmPilotPerf.DETAILS = { { "ADTraces", "update" }, { "ADTestLogs", "update" }, { "ADTestLogs", "flush" } }
-- [FP-FIN Perf-auto]

-- horloge en ms (la plus fine disponible)
function ADFarmPilotPerf.now()
    if getTimeSec ~= nil then
        return getTimeSec() * 1000
    end
    if netGetTime ~= nil then
        return netGetTime()
    end
    return g_time or 0
end

local function log(fmt, ...)
    local line = "[FarmPilot Perf] " .. string.format(fmt, ...)
    print(line)
    if ADTestLogs ~= nil and ADTestLogs.add ~= nil then
        pcall(ADTestLogs.add, line)
    end
end

local function newWindow()
    return {
        frames = 0, frameMs = 0,
        vehicles = 0, global = 0, pathfinder = 0, draw = 0,
        peak = 0, frameFp = 0, listeners = 0, realMs = 0,
        byPart = {},
        closestN = 0, closestMs = 0, routeN = 0, routeMs = 0,
        byVehicle = {}, active = {}
    }
end

-- temps ajouté à la mesure en cours (what : "closest", "route")
function ADFarmPilotPerf.add(what, ms)
    local w = ADFarmPilotPerf.window
    if w == nil then
        return
    end
    if what == "closest" then
        w.closestN = w.closestN + 1
        w.closestMs = w.closestMs + ms
    elseif what == "route" then
        w.routeN = w.routeN + 1
        w.routeMs = w.routeMs + ms
    end
end

local function addFrameTime(w, part, ms)
    w[part] = w[part] + ms
    w.frameFp = w.frameFp + ms
end

local function vehicleName(vehicle)
    if vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil and vehicle.ad.stateModule.getName ~= nil then
        local ok, n = pcall(vehicle.ad.stateModule.getName, vehicle.ad.stateModule)
        if ok and n ~= nil then
            return tostring(n)
        end
    end
    if vehicle ~= nil and vehicle.getName ~= nil then
        local ok, n = pcall(vehicle.getName, vehicle)
        if ok and n ~= nil then
            return tostring(n)
        end
    end
    return "?"
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au lancement, enlevées à la fin)
-- ------------------------------------------------------------------------------------------------------------
ADFarmPilotPerf.wrapped = {}

local function wrap(target, name, makeWrapper)
    local base = target[name]
    if type(base) ~= "function" then
        return
    end
    local wrapper = makeWrapper(base)
    target[name] = wrapper
    table.insert(ADFarmPilotPerf.wrapped, { target = target, name = name, base = base, wrapper = wrapper })
end

local function timed(part)
    return function(base)
        return function(self, ...)
            local w = ADFarmPilotPerf.window
            if w == nil then
                return base(self, ...)
            end
            local t0 = ADFarmPilotPerf.now()
            local a, b, c, d = base(self, ...)
            addFrameTime(w, part, ADFarmPilotPerf.now() - t0)
            return a, b, c, d
        end
    end
end

local function timedVehicle(base)
    return function(self, ...)
        local w = ADFarmPilotPerf.window
        if w == nil then
            return base(self, ...)
        end
        local t0 = ADFarmPilotPerf.now()
        local a, b, c, d = base(self, ...)
        local ms = ADFarmPilotPerf.now() - t0
        addFrameTime(w, "vehicles", ms)
        w.byVehicle[self] = (w.byVehicle[self] or 0) + ms
        if self.ad ~= nil and self.ad.stateModule ~= nil and self.ad.stateModule.isActive ~= nil and self.ad.stateModule:isActive() then
            w.active[self] = true
        end
        return a, b, c, d
    end
end

local function timedSub(what)
    return function(base)
        return function(self, ...)
            local w = ADFarmPilotPerf.window
            if w == nil then
                return base(self, ...)
            end
            -- getPathTo appelle pathFromTo : un seul calcul compté
            if w.inSub == what then
                return base(self, ...)
            end
            w.inSub = what
            local t0 = ADFarmPilotPerf.now()
            local ok, a, b, c, d = pcall(base, self, ...)
            local ms = ADFarmPilotPerf.now() - t0
            w.inSub = nil
            if not ok then
                error(a, 0)
            end
            if what == "pathfinder" then
                w.pathfinder = w.pathfinder + ms
            else
                ADFarmPilotPerf.add(what, ms)
            end
            return a, b, c, d
        end
    end
end

-- écouteur (name = « Table.update ») : compté dans le temps du mod si counted, sinon montré à part seulement
local function timedNamed(name, counted)
    return function(base)
        return function(...)
            local w = ADFarmPilotPerf.window
            if w == nil then
                return base(...)
            end
            local t0 = ADFarmPilotPerf.now()
            local a, b, c, d = base(...)
            local ms = ADFarmPilotPerf.now() - t0
            if counted then
                addFrameTime(w, "listeners", ms)
            end
            w.byPart[name] = (w.byPart[name] or 0) + ms
            return a, b, c, d
        end
    end
end

-- AutoDrive:update : une fois par image ; sert aussi à mesurer la durée d'une image du jeu
local function frameWrapper(base)
    return function(self, dt, ...)
        local perf = ADFarmPilotPerf
        if perf.window ~= nil then
            perf.endFrame(dt)
        end
        local w = perf.window
        if w == nil then
            return base(self, dt, ...)
        end
        local t0 = perf.now()
        local a, b, c, d = base(self, dt, ...)
        addFrameTime(w, "global", perf.now() - t0)
        return a, b, c, d
    end
end

function ADFarmPilotPerf.installWrappers()
    if #ADFarmPilotPerf.wrapped > 0 then
        return
    end
    wrap(AutoDrive, "update", frameWrapper)
    wrap(AutoDrive, "draw", timed("draw"))
    wrap(AutoDrive, "onUpdate", timedVehicle)
    wrap(AutoDrive, "onUpdateTick", timedVehicle)
    wrap(AutoDrive, "onDrawUIInfo", timed("draw"))
    if ADScheduler ~= nil then
        wrap(ADScheduler, "update", timedSub("pathfinder"))
    end
    if ADGraphManager ~= nil then
        wrap(ADGraphManager, "pathFromTo", timedSub("route"))
        wrap(ADGraphManager, "getPathTo", timedSub("route"))
    end
    for _, tname in ipairs(ADFarmPilotPerf.LISTENERS) do
        local t = _G[tname]
        if type(t) == "table" then
            wrap(t, "update", timedNamed(tname .. ".update", true))
            wrap(t, "draw", timedNamed(tname .. ".draw", true))
        end
    end
    for _, e in ipairs(ADFarmPilotPerf.DETAILS) do
        local t = _G[e[1]]
        if type(t) == "table" then
            wrap(t, e[2], timedNamed(e[1] .. "." .. e[2], false))
        end
    end
end

-- enlevées seulement si personne n'a enveloppé par-dessus (sinon elles restent, sans rien mesurer)
function ADFarmPilotPerf.removeWrappers()
    for i = #ADFarmPilotPerf.wrapped, 1, -1 do
        local e = ADFarmPilotPerf.wrapped[i]
        if e.target[e.name] == e.wrapper then
            e.target[e.name] = e.base
            table.remove(ADFarmPilotPerf.wrapped, i)
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Mesure
-- ------------------------------------------------------------------------------------------------------------
function ADFarmPilotPerf.start(seconds)
    ADFarmPilotPerf.installWrappers()
    ADFarmPilotPerf.active = true
    ADFarmPilotPerf.lastFrameAt = nil
    ADFarmPilotPerf.window = newWindow()
    ADFarmPilotPerf.total = newWindow()
    ADFarmPilotPerf.remaining = seconds * 1000
    ADFarmPilotPerf.untilReport = ADFarmPilotPerf.REPORT_INTERVAL
    ADFarmPilotPerf.seconds = seconds
    local count = 0
    if ADGraphManager ~= nil and ADGraphManager.getWayPoints ~= nil and ADGraphManager:getWayPoints() ~= nil then
        count = #ADGraphManager:getWayPoints()
    end
    log("mesure lancée pour %d s (réseau : %d points), une ligne toutes les %d s", seconds, count, ADFarmPilotPerf.REPORT_INTERVAL / 1000)
end

function ADFarmPilotPerf.stop(why)
    if not ADFarmPilotPerf.active then
        return
    end
    local t = ADFarmPilotPerf.total
    if t ~= nil and t.frames > 0 then
        ADFarmPilotPerf.report(t, "fin de la mesure (" .. tostring(why) .. "), moyenne")
    else
        log("fin de la mesure (%s), aucune image mesurée", tostring(why))
    end
    ADFarmPilotPerf.active = false
    ADFarmPilotPerf.window = nil
    ADFarmPilotPerf.total = nil
    ADFarmPilotPerf.removeWrappers()
end

local function merge(into, w)
    for _, k in ipairs({ "frames", "frameMs", "vehicles", "global", "pathfinder", "draw", "closestN", "closestMs", "routeN", "routeMs", "listeners", "realMs" }) do
        into[k] = into[k] + w[k]
    end
    if w.peak > into.peak then
        into.peak = w.peak
    end
    for v, ms in pairs(w.byVehicle) do
        into.byVehicle[v] = (into.byVehicle[v] or 0) + ms
    end
    for v in pairs(w.active) do
        into.active[v] = true
    end
    for k, ms in pairs(w.byPart) do
        into.byPart[k] = (into.byPart[k] or 0) + ms
    end
end

-- fin d'une image (appelé au début de l'image suivante)
function ADFarmPilotPerf.endFrame(dt)
    local w = ADFarmPilotPerf.window
    if w == nil then
        return
    end
    local t = ADFarmPilotPerf.now()
    local real = ADFarmPilotPerf.lastFrameAt ~= nil and t - ADFarmPilotPerf.lastFrameAt or (dt or 0)
    ADFarmPilotPerf.lastFrameAt = t
    if w.started then
        w.frames = w.frames + 1
        w.frameMs = w.frameMs + (dt or 0)
        w.realMs = w.realMs + real
        if w.frameFp > w.peak then
            w.peak = w.frameFp
        end
    end
    w.started = true
    w.frameFp = 0
    ADFarmPilotPerf.untilReport = ADFarmPilotPerf.untilReport - real
    ADFarmPilotPerf.remaining = ADFarmPilotPerf.remaining - real
    if ADFarmPilotPerf.untilReport <= 0 then
        ADFarmPilotPerf.untilReport = ADFarmPilotPerf.REPORT_INTERVAL
        if w.frames > 0 then
            ADFarmPilotPerf.report(w, string.format("%.0f s", w.realMs / 1000))
            merge(ADFarmPilotPerf.total, w)
        end
        local fresh = newWindow()
        fresh.started = true
        ADFarmPilotPerf.window = fresh
    end
    if ADFarmPilotPerf.remaining <= 0 then
        ADFarmPilotPerf.stop(string.format("%d s", ADFarmPilotPerf.seconds))
    end
end

function ADFarmPilotPerf.report(w, title)
    local n = math.max(w.frames, 1)
    local fpMs = (w.vehicles + w.global + w.draw + w.listeners) / n
    local frame = (w.realMs > 0 and w.realMs or w.frameMs) / n
    local fps = frame > 0 and 1000 / frame or 0
    local nActive = 0
    for _ in pairs(w.active) do
        nActive = nActive + 1
    end
    log("%s : %.0f images/s (%.1f ms par image, reste du jeu et autres mods %.1f ms) ; FarmPilot %.2f ms par image (%.0f %%) = véhicules %.2f (%d en route) + général %.2f (dont calcul de chemin %.2f) + affichage %.2f + écouteurs %.2f ; pic %.1f ms ; point le plus proche : %d %s, %.1f ms ; routes : %d %s, %.1f ms",
        title, fps, frame, math.max(0, frame - fpMs), fpMs, frame > 0 and fpMs / frame * 100 or 0, w.vehicles / n, nActive, w.global / n, w.pathfinder / n, w.draw / n, w.listeners / n, w.peak,
        w.closestN, w.closestN == 1 and "recherche" or "recherches", w.closestMs, w.routeN, w.routeN == 1 and "calcul" or "calculs", w.routeMs)
    local list = {}
    for v, ms in pairs(w.byVehicle) do
        list[#list + 1] = { v = v, ms = ms }
    end
    table.sort(list, function(a, b) return a.ms > b.ms end)
    if #list > 0 then
        local parts = {}
        for i = 1, math.min(#list, ADFarmPilotPerf.TOP_VEHICLES) do
            parts[#parts + 1] = string.format("%s %.2f ms", vehicleName(list[i].v), list[i].ms / n)
        end
        log("  plus lourds (ms par image) : %s", table.concat(parts, ", "))
    end
    local byPart = {}
    for k, ms in pairs(w.byPart) do
        byPart[#byPart + 1] = { k = k, ms = ms }
    end
    table.sort(byPart, function(a, b) return a.ms > b.ms end)
    if #byPart > 0 then
        local parts = {}
        for i = 1, #byPart do
            parts[#parts + 1] = string.format("%s %.2f ms", byPart[i].k, byPart[i].ms / n)
        end
        log("  écouteurs et traces (ms par image) : %s", table.concat(parts, ", "))
    end
end

-- commande console : fpPerf [secondes|stop]
function ADFarmPilotPerf:consoleCommand(arg)
    if arg ~= nil and string.lower(tostring(arg)) == "stop" then
        if not ADFarmPilotPerf.active then
            return "fpPerf : aucune mesure en cours"
        end
        ADFarmPilotPerf.stop("arrêtée")
        return "fpPerf : mesure arrêtée, résultat dans log.txt"
    end
    local seconds = tonumber(arg) or ADFarmPilotPerf.DEFAULT_SECONDS
    seconds = math.floor(math.max(ADFarmPilotPerf.MIN_SECONDS, math.min(ADFarmPilotPerf.MAX_SECONDS, seconds)))
    if ADFarmPilotPerf.active then
        ADFarmPilotPerf.stop("relancée")
    end
    ADFarmPilotPerf.start(seconds)
    return string.format("fpPerf : mesure de %d s lancée, lignes [FarmPilot Perf] dans log.txt", seconds)
end

-- commande posée au chargement de la carte, enlevée à sa fermeture
local baseLoadMap = AutoDrive.loadMap
function AutoDrive:loadMap(...)
    local a, b, c, d = baseLoadMap(self, ...)
    if addConsoleCommand ~= nil then
        addConsoleCommand("fpPerf", "FarmPilot : mesure le temps pris par FarmPilot (fpPerf [secondes|stop])", "consoleCommand", ADFarmPilotPerf)
    end
    return a, b, c, d
end

local baseDeleteMap = AutoDrive.deleteMap
function AutoDrive:deleteMap(...)
    if ADFarmPilotPerf.active then
        ADFarmPilotPerf.stop("carte fermée")
    end
    if removeConsoleCommand ~= nil then
        removeConsoleCommand("fpPerf")
    end
    return baseDeleteMap(self, ...)
end

-- [FP-DEBUT Perf-auto] version de test seulement : mesure lancée toute seule quand le jeu rame
ADFarmPilotPerf.auto = { slowMs = 0, last = nil, pauseUntil = 0 }

-- une image de plus (ms = durée réelle) : true quand il faut lancer la mesure (PUR CALCUL, testable hors jeu)
function ADFarmPilotPerf.autoStep(a, t, ms, active)
    if active or ms == nil or ms > ADFarmPilotPerf.AUTO_GAP_MS then
        a.slowMs = 0
        return false
    end
    if ms > 1000 / ADFarmPilotPerf.AUTO_FPS then
        a.slowMs = a.slowMs + ms
    else
        a.slowMs = math.max(0, a.slowMs - ms)
    end
    if a.slowMs >= ADFarmPilotPerf.AUTO_SLOW_MS and t >= a.pauseUntil then
        a.slowMs = 0
        a.pauseUntil = t + ADFarmPilotPerf.AUTO_SECONDS * 1000 + ADFarmPilotPerf.AUTO_PAUSE_MS
        return true
    end
    return false
end

-- [FP-DEBUT Perf-image-longue] version de test seulement : chaque image longue (gel) a sa ligne, avec la part de
-- FarmPilot dedans (véhicule par véhicule et général), pour savoir si le gel vient de FarmPilot, d'un autre mod ou du jeu.
-- Les images de plus de AUTO_GAP_MS ne comptent pas pour la mesure automatique, mais elles ont leur ligne ici.
ADFarmPilotPerf.LONG_FRAME_MS = 250      -- image plus longue : une ligne « image longue »
ADFarmPilotPerf.LONG_TOP = 3             -- véhicules nommés dans la ligne
ADFarmPilotPerf.longFrame = { installed = false, vehicles = 0, global = 0, byVehicle = {}, what = {} }

local function longFrameReset(lf)
    lf.vehicles = 0
    lf.global = 0
    lf.byVehicle = {}
    lf.what = {}
end

-- ce que fait le véhicule (tâche et état), lu après sa mise à jour
local function vehicleTask(vehicle)
    local ad = vehicle ~= nil and vehicle.ad or nil
    if ad == nil or ad.taskModule == nil then
        return "?"
    end
    local task = ad.taskModule.activeTask
    if task == nil then
        return "aucune tâche"
    end
    local name = "?"
    if task.getI18nInfo ~= nil then
        local ok, n = pcall(task.getI18nInfo, task)
        if ok and n ~= nil then
            name = tostring(n)
        end
    end
    return string.format("%s, état %s", name, tostring(task.state))
end

-- enveloppes posées une fois (version de test) : AutoDrive:update (général) et AutoDrive:onUpdate / onUpdateTick (véhicules)
function ADFarmPilotPerf.installLongFrame()
    local lf = ADFarmPilotPerf.longFrame
    if lf.installed or AutoDrive == nil then
        return
    end
    lf.installed = true
    local function wrapVehicle(name)
        local base = AutoDrive[name]
        if type(base) ~= "function" then
            return
        end
        AutoDrive[name] = function(self, ...)
            local t0 = ADFarmPilotPerf.now()
            local a, b, c, d = base(self, ...)
            local ms = ADFarmPilotPerf.now() - t0
            lf.vehicles = lf.vehicles + ms
            lf.byVehicle[self] = (lf.byVehicle[self] or 0) + ms
            if ms >= ADFarmPilotPerf.LONG_FRAME_MS / 2 then
                lf.what[self] = vehicleTask(self)
            end
            return a, b, c, d
        end
    end
    wrapVehicle("onUpdate")
    wrapVehicle("onUpdateTick")
    local baseUpdate = AutoDrive.update
    if type(baseUpdate) == "function" then
        AutoDrive.update = function(self, ...)
            local t0 = ADFarmPilotPerf.now()
            local a, b, c, d = baseUpdate(self, ...)
            lf.global = lf.global + (ADFarmPilotPerf.now() - t0)
            return a, b, c, d
        end
    end
end

-- fin d'une image de ms ms (réelles) : ligne si elle est longue, puis remise à zéro
function ADFarmPilotPerf.longFrameStep(ms)
    local lf = ADFarmPilotPerf.longFrame
    if ms ~= nil and ms >= ADFarmPilotPerf.LONG_FRAME_MS then
        local fp = lf.vehicles + lf.global
        local list = {}
        for v, vms in pairs(lf.byVehicle) do
            list[#list + 1] = { v = v, ms = vms }
        end
        table.sort(list, function(a, b) return a.ms > b.ms end)
        local parts = {}
        for i = 1, math.min(#list, ADFarmPilotPerf.LONG_TOP) do
            local e = list[i]
            local what = lf.what[e.v]
            parts[#parts + 1] = string.format("%s %.0f ms%s", vehicleName(e.v), e.ms, what ~= nil and (" (" .. what .. ")") or "")
        end
        log("image longue : %.0f ms ; FarmPilot %.0f ms (véhicules %.0f, général %.0f) ; reste du jeu et autres mods %.0f ms ; plus lourds : %s",
            ms, fp, lf.vehicles, lf.global, math.max(0, ms - fp), #parts > 0 and table.concat(parts, ", ") or "aucun")
    end
    longFrameReset(lf)
end
-- [FP-FIN Perf-image-longue]

ADFarmPilotPerf.autoListener = {}
function ADFarmPilotPerf.autoListener:update(dt)
    if ADTestLogs == nil or ADTestLogs.add == nil or g_currentMission == nil then
        return
    end
    ADFarmPilotPerf.installLongFrame()
    local a = ADFarmPilotPerf.auto
    local t = ADFarmPilotPerf.now()
    local ms = a.last ~= nil and t - a.last or nil
    a.last = t
    ADFarmPilotPerf.longFrameStep(ms)
    if ADFarmPilotPerf.autoStep(a, t, ms, ADFarmPilotPerf.active) then
        log("jeu sous %d images/s depuis %.0f s : mesure automatique de %d s", ADFarmPilotPerf.AUTO_FPS,
            ADFarmPilotPerf.AUTO_SLOW_MS / 1000, ADFarmPilotPerf.AUTO_SECONDS)
        ADFarmPilotPerf.start(ADFarmPilotPerf.AUTO_SECONDS)
    end
end

if addModEventListener ~= nil then
    addModEventListener(ADFarmPilotPerf.autoListener)
end
-- [FP-FIN Perf-auto]
