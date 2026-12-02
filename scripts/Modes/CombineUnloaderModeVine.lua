-- ============================================================================================================
-- FarmPilot : CombineUnloaderModeVine.lua
-- Benne de la VENDANGEUSE (vigne, notre plan) : place de vidage à part. 02/12/2026
--
-- Règles :
-- - Seulement si la machine appelante est une vendangeuse (coupe de vigne du jeu, ADFieldWorkMode.isStraddle),
--   conduite par notre plan de vigne (tâche de récolte FarmPilot avec opts.vineRows), arrêtée cuve pleine
--   (FieldWorkTaskHarvest.isWaitingFull). Sinon : code d'origine, rien ne change (moissonneuses, récolteuses,
--   ensileuse, autres bennes).
-- - La vendangeuse attend à l'entrée d'un rang, dans l'axe, tournée vers le rang (son arrière côté bout de vigne).
--   La benne vient EN TRAVERS au bout de la vigne, derrière elle, à BEHIND_GAP m de son arrière, centre de la benne
--   dans l'axe de la machine. Le tracteur longe le bout des rangs, dans l'herbe, et s'ARRÊTE : il n'avance plus au
--   pas. C'est la vendangeuse qui recule au-dessus de la benne pour vider (fil plans), puis repart en avant.
-- - Si la machine ne recule pas et ne vide pas en WAIT_MACHINE : vidage d'origine (avance au pas).
-- - La benne reste arrêtée jusqu'à ce que la machine soit vide (ou la benne pleine), puis jusqu'à ce que la machine
--   soit revenue en avant (écart >= CLEAR_GAP), HOLD_MAX au plus ; ensuite seulement elle repart.
-- - ADVineUnload.readyPlace(machine) : { gap, width, lateral } une fois la benne arrêtée à sa place, sinon nil.
-- - Sens du tracteur le long du bout des rangs : celui d'où il arrive ; si son couloir touche un rang, l'autre.
-- - Jamais sur un rang : le couloir d'arrêt (benne + tracteur + ligne droite d'arrivée) est contrôlé point par point
--   sur les VRAIS rangs (FPPlanVines.rowTest, pas les rangs fictifs de l'enjambeur), et le chercheur de chemin est
--   limité à « pas sur un rang » (pf.fpArea, PathFinderModuleArea.lua), pieds de vigne ignorés (rangs déjà exclus).
-- - Aucun couloir libre derrière : ancien calcul (goulotte), avec la même limite « pas sur un rang ».
-- - Journal : « [FarmPilot Autonome] [Vendange] … » (place, sens, arrêt, écart mesuré, départ, refus).
--
-- Branché par : enveloppes de PathFinderModule:startPathPlanningToPipe et EmptyHarvesterTask (update, finished,
-- abort) posées au chargement. Chargé par register.lua après CombineUnloaderModeFpPlan.lua et
-- PathFinderModuleArea.lua.
-- ============================================================================================================

ADVineUnload = {}
local VU = ADVineUnload

VU.BEHIND_GAP = 2.0        -- m entre l'arrière de la vendangeuse et le bord proche de la benne (elle recule ça)
VU.APPROACH_BEFORE = 0.0   -- m : centre de la benne ça avant l'axe de la machine (0 = dans l'axe ; plus d'avance au pas)
VU.CLEAR_GAP = 1.5         -- m : après le vidage, la benne repart quand l'arrière de la machine est revenu à ça
VU.WAIT_MACHINE = 60000    -- ms : benne arrêtée, machine qui ne recule pas et ne vide pas -> vidage d'origine (au pas)
VU.HOLD_MAX = 90000        -- ms : attente maximale de ce retour, ensuite elle repart quand même (journal)
VU.STOP_SPEED = 0.0003     -- m/ms (1 km/h) : en dessous, la benne est arrêtée
VU.HEAD_MARGIN = 2.0       -- m libres devant le tracteur arrêté
VU.STRAIGHT_MIN = 8        -- m de ligne droite d'arrivée au moins (benne alignée)
VU.SAMPLE = 1.0            -- m entre deux points contrôlés du couloir
VU.SIDE_MARGIN = 0.3       -- m de chaque côté de la benne, en plus de sa demi-largeur

local function log(fmt, ...)
    if ADAutonomousManager ~= nil and ADAutonomousManager.log ~= nil then
        ADAutonomousManager.log("[Vendange] " .. fmt, ...)
    end
end

local function rootOf(v)
    if v ~= nil and v.getRootVehicle ~= nil then
        local ok, r = pcall(v.getRootVehicle, v)
        if ok and r ~= nil then
            return r
        end
    end
    return v
end

-- tâche de récolte de notre plan de vigne qui conduit cette vendangeuse, arrêtée cuve pleine ; sinon nil
function VU.vineTask(combine)
    if combine == nil or ADFpHarvestSignals == nil or ADFpHarvestSignals.taskOf == nil or FieldWorkTaskHarvest == nil
        or ADFieldWorkMode == nil or ADFieldWorkMode.isStraddle == nil then
        return nil
    end
    local task = ADFpHarvestSignals.taskOf(combine)
    if task == nil or task.opts == nil or task.opts.vineRows == nil then
        return nil
    end
    if not ADFieldWorkMode.isStraddle(rootOf(combine)) then
        return nil
    end
    if not FieldWorkTaskHarvest.isWaitingFull(task) then
        return nil
    end
    return task
end

-- vrais rangs de la vigne du plan (pas les rangs fictifs de l'enjambeur) ; sinon le test de la tâche
function VU.realRows(task)
    local plan = task.plan or (task.opts ~= nil and task.opts.plan) or nil
    if FPPlanVines ~= nil and FPPlanVines.rowTestFor ~= nil and type(plan) == "table" and type(plan.boundary) == "table" then
        local ok, test = pcall(FPPlanVines.rowTestFor, { vine = true, boundary = plan.boundary, vineStraddle = false })
        if ok and type(test) == "function" then
            return test
        end
    end
    return task.opts.vineRows
end

local function onRow(test, x, z)
    local ok, r = pcall(test, x, z)
    return ok and r == true
end

-- couloir de x0 à x1 (le long de h), largeur 2 * half : true si aucun point sur un rang
function VU.corridorFree(test, ax, az, bx, bz, half)
    local dx, dz = bx - ax, bz - az
    local len = math.sqrt(dx * dx + dz * dz)
    if len < 0.01 then
        return not onRow(test, ax, az)
    end
    local ux, uz = dx / len, dz / len
    local px, pz = -uz, ux
    local n = math.max(1, math.ceil(len / VU.SAMPLE))
    for i = 0, n do
        local t = len * i / n
        local cx, cz = ax + ux * t, az + uz * t
        for _, s in ipairs({ -half, 0, half }) do
            if onRow(test, cx + px * s, cz + pz * s) then
                return false
            end
        end
    end
    return true
end

-- longueurs du train : tracteur, benne (première benne, ou le camion lui-même), centre tracteur -> centre benne
function VU.trainGeometry(vehicle)
    local lt = (vehicle.size ~= nil and vehicle.size.length) or 5
    local units = AutoDrive.getAllUnits ~= nil and AutoDrive.getAllUnits(vehicle) or nil
    local trailer = units ~= nil and units[2] or nil
    if trailer == nil then
        local w = (vehicle.size ~= nil and vehicle.size.width) or 2.5
        return { tractorLen = lt, trailerLen = lt, trailerWidth = w, centerToTrailer = 0, trainLen = lt }
    end
    local lr = (trailer.size ~= nil and trailer.size.length) or 7
    local w = (trailer.size ~= nil and trailer.size.width) or 2.55
    local L = AutoDrive.getTractorTrainLength ~= nil and AutoDrive.getTractorTrainLength(vehicle, true, true) or (lt + lr + 1)
    if L == nil or L < lt + lr * 0.5 then
        L = lt + lr + 1
    end
    return { tractorLen = lt, trailerLen = lr, trailerWidth = w, centerToTrailer = L - lt / 2 - lr / 2, trainLen = L }
end

-- place : { target, vector, append, side, sgn, axis } ou nil, raison
-- (fonction pure, sans le jeu : cx, cz centre de la machine, fx, fz son cap, back distance du centre à l'arrière,
-- vx, vz position du tracteur qui arrive, g géométrie du train, test rangs)
function VU.place(cx, cz, fx, fz, back, vx, vz, g, test)
    local sx, sz = -fz, fx -- travers
    local half = g.trailerWidth / 2 + VU.SIDE_MARGIN
    local straight = math.max(VU.STRAIGHT_MIN, g.trainLen)
    -- axe de la benne en travers, à GAP + demi-largeur derrière l'arrière de la machine
    local off = back + VU.BEHIND_GAP + g.trailerWidth / 2
    local lx, lz = cx - fx * off, cz - fz * off
    -- sens du tracteur : celui d'où il arrive d'abord
    local come = (lx - vx) * sx + (lz - vz) * sz
    local dirs = come >= 0 and { 1, -1 } or { -1, 1 }
    for _, sgn in ipairs(dirs) do
        local hx, hz = sx * sgn, sz * sgn
        -- centre de la benne dans l'axe de la machine (APPROACH_BEFORE avant)
        local bx, bz = lx - hx * VU.APPROACH_BEFORE, lz - hz * VU.APPROACH_BEFORE
        local tx, tz = bx + hx * g.centerToTrailer, bz + hz * g.centerToTrailer
        -- couloir : de l'arrière de la benne (au bout de la ligne droite d'arrivée) jusqu'à l'avant du tracteur + marge
        local rearX = bx - hx * (g.trailerLen / 2 + straight)
        local rearZ = bz - hz * (g.trailerLen / 2 + straight)
        local headX = tx + hx * (g.tractorLen / 2 + VU.HEAD_MARGIN)
        local headZ = tz + hz * (g.tractorLen / 2 + VU.HEAD_MARGIN)
        if VU.corridorFree(test, rearX, rearZ, headX, headZ, half) then
            return {
                target = { x = tx - hx * straight, z = tz - hz * straight },
                vector = { x = hx, z = hz },
                append = { x = tx, z = tz },
                side = "arrière", sgn = sgn,
                axis = { x = lx, z = lz },
            }
        end
    end
    return nil, "aucun couloir libre au bout de la vigne derrière la vendangeuse (rangs)"
end

-- repère de la machine : centre, cap unitaire, distance centre -> arrière
function VU.machineFrame(combine)
    local x, _, z = getWorldTranslation(combine.components[1].node)
    local fx, _, fz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1)
    local fl = math.sqrt(fx * fx + fz * fz)
    fx, fz = fx / math.max(fl, 1e-6), fz / math.max(fl, 1e-6)
    local len = (combine.size ~= nil and combine.size.length) or 6
    local lo = (combine.size ~= nil and combine.size.lengthOffset) or 0
    return x, z, fx, fz, len / 2 - lo
end

-- écart mesuré (fonction pure) : rx, rz arrière de la machine, fx, fz son cap, bx, bz centre de la benne, w largeur
-- gap = de l'arrière de la machine au bord proche de la benne (dans l'axe), lateral = centre benne hors de l'axe
function VU.measure(rx, rz, fx, fz, bx, bz, w)
    local dx, dz = bx - rx, bz - rz
    local along = -(dx * fx + dz * fz)
    local lateral = dx * (-fz) + dz * fx
    return along - w / 2, lateral
end

VU.places = {} -- machine -> { vehicle, task, width, placed }

local function trailerOf(vehicle)
    local units = AutoDrive.getAllUnits ~= nil and AutoDrive.getAllUnits(vehicle) or nil
    return (units ~= nil and units[2]) or vehicle
end

local function currentGap(combine, vehicle)
    local x, z, fx, fz, back = VU.machineFrame(combine)
    local t = trailerOf(vehicle)
    local bx, _, bz = getWorldTranslation(t.components[1].node)
    local lo = (t.size ~= nil and t.size.lengthOffset) or 0
    if lo ~= 0 then
        local dx, _, dz = AutoDrive.localDirectionToWorld(t, 0, 0, 1)
        bx, bz = bx + dx * lo, bz + dz * lo
    end
    local w = (t.size ~= nil and t.size.width) or 2.55
    local gap, lateral = VU.measure(x - fx * back, z - fz * back, fx, fz, bx, bz, w)
    return gap, w, lateral
end

-- pour la vendangeuse : la benne est arrêtée à sa place -> { gap, width, lateral } ; sinon nil
function VU.readyPlace(machine)
    local e = VU.places[machine]
    if e == nil or not e.placed or e.vehicle == nil or e.vehicle.lastSpeedReal == nil
        or e.vehicle.lastSpeedReal > VU.STOP_SPEED then
        return nil
    end
    local ok, gap, w, lateral = pcall(currentGap, machine, e.vehicle)
    if not ok or gap == nil then
        return nil
    end
    return { gap = gap, width = w, lateral = lateral }
end

local function forget(vehicle)
    if vehicle == nil or vehicle.ad == nil then
        return
    end
    local e = vehicle.ad.fpVinePlace
    if e ~= nil and e.combine ~= nil and VU.places[e.combine] ~= nil and VU.places[e.combine].vehicle == vehicle then
        VU.places[e.combine] = nil
    end
    vehicle.ad.fpVinePlace = nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppe
-- ------------------------------------------------------------------------------------------------------------
if PathFinderModule ~= nil and PathFinderModule.startPathPlanningToPipe ~= nil then
    local basePipe = PathFinderModule.startPathPlanningToPipe
    function PathFinderModule:startPathPlanningToPipe(combine, chasing, ...)
        local okT, task = pcall(VU.vineTask, combine)
        if not okT or task == nil or chasing then
            return basePipe(self, combine, chasing, ...)
        end
        forget(self.vehicle)
        local test = VU.realRows(task)
        local _, y, _ = getWorldTranslation(combine.components[1].node)
        local x, z, fx, fz, back = VU.machineFrame(combine)
        local vx, _, vz = getWorldTranslation(self.vehicle.components[1].node)
        local g = VU.trainGeometry(self.vehicle)
        local okP, p, why = pcall(VU.place, x, z, fx, fz, back, vx, vz, g, test)
        local name = tostring(self.vehicle.ad ~= nil and self.vehicle.ad.stateModule ~= nil and self.vehicle.ad.stateModule:getName() or "?")
        local cname = tostring(combine.getName ~= nil and combine:getName() or "?")
        if not okP or p == nil then
            log("%s : vers %s : %s, calcul d'origine (goulotte), jamais sur un rang", name, cname, tostring(okP and why or p))
            -- zone posée AVANT le calcul (setupStrictChecks la lit au départ du calcul)
            self.fpArea = function(px, pz) return not onRow(test, px, pz) end
            self.fpSkipPlants = true
            return basePipe(self, combine, chasing, ...)
        end
        log("%s : vers %s cuve pleine : benne en travers au bout de la vigne, %.1f m derrière la machine (axe benne %.1f, %.1f), cap (%.2f, %.2f) le long du bout des rangs, arrêt tracteur (%.1f, %.1f), puis arrêtée : la machine recule (benne %.1f x %.1f m, centre benne à %.1f m du tracteur)",
            name, cname, VU.BEHIND_GAP, p.axis.x, p.axis.z, p.vector.x, p.vector.z, p.append.x, p.append.z,
            g.trailerLen, g.trailerWidth, g.centerToTrailer)
        -- jamais sur un rang (zone du chercheur de chemin, posée AVANT le calcul) ; pieds de vigne ignorés, les rangs
        -- sont exclus de la zone
        self.fpArea = function(px, pz) return not onRow(test, px, pz) end
        self.fpSkipPlants = true
        self:startPathPlanningTo({ x = p.target.x, y = y, z = p.target.z }, { x = p.vector.x, z = p.vector.z })
        table.insert(self.appendWayPoints, { x = p.append.x, y = y, z = p.append.z })
        self.goingToPipe = true
        self.pipeCombine = combine
        self.chasingVehicle = chasing
        local e = { combine = combine, vehicle = self.vehicle, width = g.trailerWidth, placed = false }
        self.vehicle.ad.fpVinePlace = e
        VU.places[combine] = e
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Benne arrêtée à sa place (EmptyHarvesterTask) : plus d'avance au pas, attente du vidage puis du retour en avant
-- de la machine. Autres bennes : update d'origine.
-- ------------------------------------------------------------------------------------------------------------
if EmptyHarvesterTask ~= nil and EmptyHarvesterTask.update ~= nil then
    local baseUpdate = EmptyHarvesterTask.update
    local baseFinished = EmptyHarvesterTask.finished
    local baseAbort = EmptyHarvesterTask.abort

    local function stop(task, dt)
        task.vehicle.ad.specialDrivingModule:stopVehicle()
        task.vehicle.ad.specialDrivingModule:update(dt)
    end

    function EmptyHarvesterTask:update(dt)
        local e = self.vehicle ~= nil and self.vehicle.ad ~= nil and self.vehicle.ad.fpVinePlace or nil
        if e == nil or e.combine ~= self.combine or self.combine == nil
            or (self.state ~= EmptyHarvesterTask.STATE_UNLOADING and self.state ~= EmptyHarvesterTask.STATE_UNLOADING_FINISHED)
            or g_currentMission.nodeToObject[self.combine.components[1].node] == nil then
            return baseUpdate(self, dt)
        end
        if self.lastState ~= self.state then
            self.lastState = self.state
            self:resetAllTimers()
            self.fpVineHold = 0
        end
        local name = tostring(self.vehicle.ad.stateModule ~= nil and self.vehicle.ad.stateModule:getName() or "?")
        if self.state == EmptyHarvesterTask.STATE_UNLOADING then
            self.vehicle.ad.specialDrivingModule.motorShouldNotBeStopped = true
            stop(self, dt)
            if not e.placed then
                e.placed = true
                local ok, gap, w, lateral = pcall(currentGap, self.combine, self.vehicle)
                log("%s : benne arrêtée à sa place, écart %.2f m, largeur %.2f m, hors axe %.2f m : la machine peut reculer",
                    name, ok and gap or -1, ok and w or -1, ok and lateral or -1)
            end
            -- la machine ne vient pas (pas de recul, pas de vidage) : vidage d'origine, au pas
            local okG, gapNow = pcall(currentGap, self.combine, self.vehicle)
            local discharging = self.combine.getDischargeState ~= nil and Dischargeable ~= nil
                and self.combine:getDischargeState() ~= Dischargeable.DISCHARGE_STATE_OFF
            if discharging or (okG and gapNow ~= nil and gapNow < VU.BEHIND_GAP - 0.3) then
                self.fpVineWait = 0
            else
                self.fpVineWait = (self.fpVineWait or 0) + dt
                if self.fpVineWait >= VU.WAIT_MACHINE then
                    log("%s : la machine n'a ni reculé ni vidé en %d s, vidage d'origine (avance au pas)", name,
                        VU.WAIT_MACHINE / 1000)
                    forget(self.vehicle)
                    return baseUpdate(self, dt)
                end
            end
            local combineFill = AutoDrive.getObjectFillLevels(self.combine)
            local _, _, filledToUnload = AutoDrive.getAllFillLevels(self.trailers)
            if combineFill <= 0.1 or filledToUnload then
                log("%s : vidage fini (%s), attente du retour en avant de la machine", name,
                    combineFill <= 0.1 and "machine vide" or "benne pleine")
                self.state = EmptyHarvesterTask.STATE_UNLOADING_FINISHED
            end
            return
        end
        -- STATE_UNLOADING_FINISHED : arrêtée jusqu'à ce que la machine soit revenue en avant
        stop(self, dt)
        self.fpVineHold = (self.fpVineHold or 0) + dt
        local ok, gap = pcall(currentGap, self.combine, self.vehicle)
        if ok and gap ~= nil and gap >= VU.CLEAR_GAP then
            log("%s : machine revenue en avant (écart %.2f m), la benne repart", name, gap)
            self:finished()
        elseif self.fpVineHold >= VU.HOLD_MAX then
            log("%s : machine pas revenue en avant après %d s (écart %.2f m), la benne repart quand même", name,
                VU.HOLD_MAX / 1000, ok and gap or -1)
            self:finished()
        end
    end

    function EmptyHarvesterTask:finished(...)
        forget(self.vehicle)
        return baseFinished(self, ...)
    end

    function EmptyHarvesterTask:abort(...)
        forget(self.vehicle)
        return baseAbort(self, ...)
    end
end
