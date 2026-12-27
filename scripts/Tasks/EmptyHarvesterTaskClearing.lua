-- ============================================================================================================
-- FarmPilot : EmptyHarvesterTaskClearing.lua
-- [FP-DEBUT benne-attend-degagement]
-- Machine à trémie qui dégage la place de sa benne (FieldWorkTaskPipeClear.lua : reculs et bandes) : la benne appelée roule
-- vers elle, s'arrête avant la zone de ces reculs et vient sous la goulotte quand la machine est en place et l'attend.
-- Vu le 26/12 à 22:13:28 (1.8.3.7) : benne sous le bras entre deux bandes ; la machine recule le long de la remorque (2 cm)
-- puis ne peut plus faire la dernière bande, remorque devant elle ; rien de vidé.
-- 1. Pendant le dégagement : jamais plus près que HOLD des endroits où la machine va encore passer. Déjà plus près et la
--    machine doit encore reculer : la benne recule droit, si ça l'éloigne, jusqu'au bord du champ ou à la culture au plus
--    (Strict). Pas de place derrière : elle reste là, la machine s'arrête sur son capteur.
--    Avant, arracheuse en Strict : au 1er tour (goulotte sur la culture, bord du champ de l'autre côté) la benne ne suit pas la machine de près ; elle
--    s'arrête et la laisse s'éloigner de la longueur de ses reculs. Dégagement décidé avant ça : la machine le commence plus
--    loin sur sa ligne, si sa trémie et le coin suivant le permettent.
-- 2. Place dégagée, machine qui attend : trajet recalculé depuis là vers la goulotte à sa vraie place.
-- 3. Machine immobile BLOCKED_MS sans finir son dégagement : la benne ne l'attend plus, comme avant ce fichier.
-- Vidage commencé : rien ne change. Poche, recul de côté, demi-tours : rien ne change.
-- Benne partie vers la machine quand elle roulait encore (CatchCombinePipeTask) : même attente, puis EmptyHarvesterTask.
-- Branché par : enveloppes de EmptyHarvesterTask et CatchCombinePipeTask (update, getI18nInfo) et de
-- PathFinderModule (pipeTargetMoved, tryLaneOrEdge).
-- Chargé par registerPlan.lua après EmptyHarvesterTaskManoeuvre.lua. Lignes [AD-Route].
-- ============================================================================================================
local E, T = EmptyHarvesterTask, CatchCombinePipeTask
if E == nil or T == nil or ADFpHarvestSignals == nil or FieldWorkTaskPipeClear == nil or PathFinderModule == nil then
    return
end

E.CLEAR_HOLD = 14          -- m libres entre la benne et l'arrière de la machine, au plus loin de ses reculs
E.CLEAR_LENGTH = 12        -- m : longueur de la machine si le jeu ne la donne pas
E.CLEAR_NEAR = 6           -- m plus près que la limite : la benne recule
E.CLEAR_BACK_KMH = 6
E.CLEAR_BACK_MAX = 45      -- m de recul en tout pour un dégagement, jamais plus que la place libre derrière (E.rowEndRoom)
E.CLEAR_FOLLOW = 45        -- m de recul de la machine si ses mesures ne sont pas lisibles
E.CLEAR_FOLLOW_MORE = 10   -- m de plus avant de repartir derrière elle
E.CLEAR_FOLLOW_SIDE = 8    -- m de sa trace : plus loin, la benne n'est pas derrière elle
E.CLEAR_FOLLOW_MS = 1000   -- ms entre deux lectures
E.CLEAR_AGAIN = 60         -- m de la machine : le trajet est recalculé à partir de là
E.CLEAR_BLOCKED_MS = 60000 -- ms
E.CLEAR_PIPE_MS = 20000    -- ms : goulotte attendue au plus ça, machine en place

local function name(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

-- dégagement en cours (pas encore à la place d'attente) : manœuvre, machine en place ; ou nil
local function clearingOf(c)
    if c == nil or c.components == nil then
        return nil
    end
    local plan = ADFpHarvestSignals.taskOf(c)
    local pk = plan ~= nil and plan.harvest ~= nil and plan.harvest.pocket or nil
    if pk == nil or pk.kind ~= "degage" or pk.steps == nil or pk.emptiedAt ~= nil then
        return nil
    end
    return pk, pk.waiting == true
end

-- distance de (x, z) au plus près de l'endroit où est la machine et de ceux où elle va encore passer ; true si elle va reculer
local function reach(c, pk, x, z)
    local mx, _, mz = getWorldTranslation(c.components[1].node)
    local best, back = (x - mx) ^ 2 + (z - mz) ^ 2, false
    for i = pk.i, #pk.steps do
        local st = pk.steps[i]
        if st.op == "wait" then
            break
        end
        local pts = st.pts
        if pts == nil and (st.to == "home" or st.to == "merge") and pk.project.trace ~= nil then
            st.fpAhead = st.fpAhead or FieldWorkTaskPipeClear.endPath(pk.project.trace, pk.project.size, st, 0, st.from) or {}
            pts = st.fpAhead -- tracé au bout des bandes seulement : d'où elle devrait partir
        end
        if st.op == "drive" and pts ~= nil then
            back = back or st.reverse == true
            for _, p in ipairs(pts) do
                best = math.min(best, (x - p.x) ^ 2 + (z - p.z) ^ 2)
            end
        end
    end
    return math.sqrt(best), back
end

local function stand(v, dt)
    v.ad.specialDrivingModule:stopVehicle()
    v.ad.specialDrivingModule:update(dt)
end

-- machine arrêtée depuis BLOCKED_MS à la même étape
local function blocked(self, c, pk)
    local now = g_time or 0
    if self.fpClearStep ~= pk.i or math.abs(c.lastSpeedReal or 0) > 0.0001 or self.fpClearSince == nil then
        self.fpClearStep, self.fpClearSince = pk.i, now
    end
    return now - self.fpClearSince >= E.CLEAR_BLOCKED_MS
end

-- machine en place, elle attend : trajet vers la goulotte d'ici, vers sa vraie place
local function goToPipe(self, v, c)
    self.fpClearOld, self.fpClearHeld, self.fpClearReady = nil, nil, nil
    print(string.format("[AD-Route] %s: %s a fini de degager la place et attend, a %.0f m : trajet recalcule vers sa goulotte",
        name(v), name(c), AutoDrive.getDistanceBetween(v, c)))
    if self.fpClearMode == E then
        self.pathFinderFailures, self.routeIsPartial = 0, false
        v.ad.pathFinderModule:reset()
        v.ad.pathFinderModule:startPathPlanningToPipe(c, false)
        E.allowPartial(v)
        self.state = E.STATE_PATHPLANNING
        return
    end
    local mode = v.ad.modes[AutoDrive.MODE_UNLOAD]
    v.ad.pathFinderModule:abort()
    self.approach = nil
    mode.state = mode.STATE_DRIVE_TO_PIPE
    v.ad.taskModule:addTask(E:new(v, c))
    v.ad.taskModule:setCurrentTaskFinished(ADTaskModule.DONT_PROPAGATE)
end

local function limitOf(c)
    return (c.size ~= nil and c.size.length or E.CLEAR_LENGTH) + E.CLEAR_HOLD
end

-- ------------------------------------------------------------------------------------------------------------
-- Avant le dégagement
-- ------------------------------------------------------------------------------------------------------------
-- machine qui devra dégager la place (mêmes conditions que FieldWorkTaskPipeClear.start) et v derrière elle, trop près :
-- m entre les deux et m qu'il faut ; ou nil. Autre côté récolté (recul de côté prévu, tours suivants) : seulement quand il faut
-- dégager quand même (due). Arracheuses, en Strict : ailleurs la benne peut vider en marche, roues dans la culture.
-- held : déjà vu dans ce tour, une lecture douteuse près d'un coin n'y change rien
local function tooCloseBehind(v, c, plan, due, held)
    local h = plan ~= nil and plan.harvest or nil
    if h == nil or h.pocket ~= nil or h.waiting or h.trail == nil or #h.trail < 2
        or (h.zone ~= "recul" and h.zone ~= "poche") or (plan.state ~= "rang" and not held)
        or (plan.geo ~= nil and plan.geo.trailed) or (plan.opts ~= nil and plan.opts.vineRows ~= nil)
        or not FieldWorkTaskPipeClear.ON or not ADRootHarvester.isRoot(c)
        or not FarmPilotParts.StrictCropModule.S.applies(v) then
        return nil
    end
    local sides = FieldWorkTaskPocketSense.sides(plan)
    if not held and ((h.zone == "poche" and sides.other or sides.pipe) ~= "culture"
        or (sides.other == "recolte" and not due and not (h.fpClearLate ~= nil and plan.idx - h.fpClearLate <= 10))) then
        return nil
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    local mx, _, mz = getWorldTranslation(c.components[1].node)
    -- le long de sa trace, celle de son recul : un coin entre les deux compte
    local trail, best, way, at = h.trail, E.CLEAR_FOLLOW_SIDE, 0, nil
    for i = #trail, 1, -1 do
        way = way + MathUtil.vector2Length(trail[i].x - mx, trail[i].z - mz)
        mx, mz = trail[i].x, trail[i].z
        local d = MathUtil.vector2Length(mx - x, mz - z)
        if d < best then
            best, at = d, way
        end
    end
    if at == nil then
        return nil
    end
    local m = FieldWorkTaskPipeClear.measure(plan, h)
    return at, (m ~= nil and -m.uS or E.CLEAR_FOLLOW) + limitOf(c)
end

-- vrai : la benne s'arrête et laisse la machine s'éloigner
local function letGo(self, v, c, cls)
    if self.state ~= cls.STATE_DRIVING or self.fpTurnWait ~= nil or self.approach ~= nil then
        self.fpClearFar = nil
        return false
    end
    if ADFpHarvestSignals.rootTurn ~= nil and ADFpHarvestSignals.rootTurn(c) then
        return false -- machine en manœuvre : la benne attend ou lui libère le passage comme d'habitude
    end
    local now, f, plan = g_time or 0, self.fpClearFar, ADFpHarvestSignals.taskOf(c)
    if plan ~= nil and plan.harvest ~= nil and plan.harvest.zone == "roule" then
        v.ad.fpClearSeen = nil
    end
    if f ~= nil and plan ~= nil and plan.state ~= "rang" and plan.harvest ~= nil and not plan.harvest.waiting and plan.harvest.pocket == nil then
        return true -- entre deux lignes : la suite se lit sur la prochaine
    end
    if now >= (self.fpClearFarAt or 0) then
        self.fpClearFarAt = now + E.CLEAR_FOLLOW_MS
        local ok, d, need = pcall(tooCloseBehind, v, c, plan, false, plan ~= nil and v.ad.fpClearSeen == plan)
        local keep = ok and d ~= nil and d < need + (f ~= nil and E.CLEAR_FOLLOW_MORE or 0)
        if keep and f == nil then
            f, v.ad.fpClearSeen = {}, plan -- même règle jusqu'à la fin de ce tour, dans les coins aussi
            print(string.format("[AD-Route] %s: %s devra degager la place et reculer, elle est a %.0f m : j'attends qu'elle soit a %.0f m",
                name(v), name(c), d, need + E.CLEAR_FOLLOW_MORE))
        elseif not keep then
            f = nil
        end
        self.fpClearFar = f
    end
    return f ~= nil
end

-- dégagement remis plus loin sur la ligne : la benne appelée est encore dans le recul
local baseStart = FieldWorkTaskPipeClear.start
function FieldWorkTaskPipeClear.start(task, h)
    local c = task.io ~= nil and task.io.harvester ~= nil and task.io:harvester() or nil
    local v = c ~= nil and ADHarvestManager ~= nil and ADHarvestManager.getAssignedUnloader ~= nil and ADHarvestManager:getAssignedUnloader(c) or nil
    if v ~= nil and v.components ~= nil and v.ad ~= nil then
        local ok, late = pcall(function()
            local d, need = tooCloseBehind(v, c, task, true)
            if d == nil or d >= need then
                return false
            end
            local C = FieldWorkTaskPipeClear
            local m = C.measure(task, h)
            if m == nil then
                return false
            end
            local due, part = C.due(task, h, m)
            local r, ahead = math.max(h.rate or 0, h.fhRate or 0), FieldWorkTaskPocket.cornerAhead(task)
            return due == true and h.fill + r * (need - d) + part <= FieldWorkTaskHarvest.FULL and (ahead == nil or ahead > need - d + 5)
        end)
        if ok and late then
            local before = h.fpClearLate
            h.fpClearLate = task.idx
            if before == nil or task.idx - before > 10 or task.idx < before then
                print(string.format("[AD-Route] %s: place a degager, mais %s est encore dans mon recul (%.0f m) : je commence plus loin",
                    name(c), name(v), AutoDrive.getDistanceBetween(v, c)))
            end
            return false
        end
    end
    return baseStart(task, h)
end

-- cls : EmptyHarvesterTask ou CatchCombinePipeTask ; true : l'image est prise, la benne attend (ou recule)
function E.fpHoldForClearing(self, dt, cls)
    local v, c = self.vehicle, self.combine
    local pk, ready = clearingOf(c)
    if pk == nil or pk == self.fpClearLeft then
        self.fpClearHeld = nil
        if pk == nil and letGo(self, v, c, cls) then
            stand(v, dt)
            return true
        end
        return false
    end
    self.fpClearMode, self.fpClearFar = cls, nil
    if self.state ~= cls.STATE_PATHPLANNING and self.state ~= cls.STATE_DRIVING and (cls.STATE_UNLOADING == nil or self.state ~= cls.STATE_UNLOADING) then
        return false
    end
    if ready then
        if self.fpClearOld ~= pk or self.state ~= cls.STATE_DRIVING
            or (self.fpClearHeld == nil and AutoDrive.getDistanceBetween(v, c) > E.CLEAR_AGAIN) then
            return false
        end
        stand(v, dt)
        self.fpClearReady = self.fpClearReady or g_time or 0
        if AutoDrive.isPipeOut(c) or (g_time or 0) - self.fpClearReady >= E.CLEAR_PIPE_MS then
            goToPipe(self, v, c)
        end
        return true
    end
    if cls.STATE_UNLOADING ~= nil and self.state == cls.STATE_UNLOADING and c.getDischargeState ~= nil and c:getDischargeState() ~= Dischargeable.DISCHARGE_STATE_OFF then
        return false
    end
    self.fpClearOld = pk -- place visée avant la fin du dégagement : à revoir
    if self.state == cls.STATE_PATHPLANNING then
        return false
    end
    if blocked(self, c, pk) then
        self.fpClearLeft = pk
        print(string.format("[AD-Route] %s: %s ne bouge plus depuis %.0f s pendant son degagement (etape %d) : je ne l'attends plus",
            name(v), name(c), E.CLEAR_BLOCKED_MS / 1000, pk.i))
        return false
    end
    self.state = cls.STATE_DRIVING -- arrivée trop tôt : la machine ne la compte plus « à sa place »
    local node = v.components[1].node
    local x, _, z = getWorldTranslation(node)
    local limit = limitOf(c)
    local d, back = reach(c, pk, x, z)
    local held = self.fpClearHeld
    if held == nil then
        if d > limit and not v.ad.drivePathModule:isTargetReached() then
            return false
        end
        held = {back = 0}
        self.fpClearHeld = held
        print(string.format("[AD-Route] %s: %s degage la place (etape %d), a %.0f m de ses passages (limite %.0f m) : j'attends qu'elle ait fini",
            name(v), name(c), pk.i, d, limit))
    elseif d > limit + 3 and not held.reversing and not v.ad.drivePathModule:isTargetReached() then
        self.fpClearHeld = nil -- elle ne repasse plus ici : un peu plus près
        return false
    end
    if held.x ~= nil then
        held.back = held.back + math.sqrt((x - held.x) ^ 2 + (z - held.z) ^ 2)
    end
    held.x, held.z = nil, nil
    if back and held.room == nil and d < limit - E.CLEAR_NEAR then
        local last, lx, _, lz, dx, dz = T.getClearBackRear({vehicle = v, getTrainUnits = T.getTrainUnits})
        local why
        held.room, why = E.rowEndRoom(v, last, lx, lz, dx, dz, E.CLEAR_BACK_MAX) -- Strict : bord du champ et culture derrière
        print(string.format("[AD-Route] %s: place pour reculer devant %s : %d m derriere la remorque (%s)", name(v), name(c), held.room, why or "libre"))
    end
    if back and held.back < (held.room or 0) and d < (held.reversing and limit or limit - E.CLEAR_NEAR) then
        local bx, _, bz = localToWorld(node, 0, 0, -5)
        local mx, _, mz = getWorldTranslation(c.components[1].node)
        if (bx - mx) ^ 2 + (bz - mz) ^ 2 > (x - mx) ^ 2 + (z - mz) ^ 2 + 1 then
            if not held.reversing then
                print(string.format("[AD-Route] %s: trop pres de %s qui va reculer (%.0f m), je recule", name(v), name(c), d))
            end
            held.reversing, held.x, held.z = true, x, z
            v.ad.specialDrivingModule:driveReverse(dt, E.CLEAR_BACK_KMH, 1, v.ad.trailerModule:canBeHandledInReverse())
            return true
        end
    end
    held.reversing = nil
    stand(v, dt)
    return true
end

for _, cls in ipairs({E, T}) do
    local baseUpdate, baseInfo = cls.update, cls.getI18nInfo
    function cls:update(dt)
        if self.combine ~= nil and E.fpHoldForClearing(self, dt, cls) then
            return
        end
        return baseUpdate(self, dt)
    end
    function cls:getI18nInfo()
        if self.fpClearHeld ~= nil or self.fpClearFar ~= nil then
            return "$l10n_AD_task_unloading_combine; - $l10n_AD_task_waiting_for_room;"
        end
        return baseInfo(self)
    end
end

-- pendant le dégagement la machine va et vient : le calcul en cours n'est pas repris à chaque recul, la place est revue à la fin
local baseMoved = PathFinderModule.pipeTargetMoved
function PathFinderModule:pipeTargetMoved()
    local pk, ready = clearingOf(self.fpPipeCombine)
    if pk ~= nil and not ready then
        return nil
    end
    return baseMoved(self)
end

-- place dégagée, culture sur Strict : pas de suivi du bord de la culture, qui s'arrête à 10 m derrière la machine (vu le 26/12 à
-- 22:15:26), trop près pour se décaler sous la goulotte ; la carte des passages mène jusqu'à la goulotte
local baseEdge = PathFinderModule.tryLaneOrEdge
function PathFinderModule:tryLaneOrEdge(chasing)
    if not chasing and ADTrackDrive ~= nil and FarmPilotParts.StrictCropModule.S.judges(self) then
        local pk, ready = clearingOf(self.fpPipeCombine)
        if pk ~= nil and ready then
            return
        end
    end
    return baseEdge(self, chasing)
end
-- [FP-FIN benne-attend-degagement]
