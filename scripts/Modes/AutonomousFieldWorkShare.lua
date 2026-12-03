-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkShare.lua
-- Mode Autonome, plusieurs tracteurs sur un champ : morceaux de part, arrivée en cours de travail, aide en fin de
-- part, part d'un tracteur arrêté, reste recalculé pour une autre largeur (17/11/2026).
--
-- Règles :
-- - Le plan n'est jamais recalculé pendant le travail : une part du plan (plan.perVehicle[part]) peut être coupée en
--   morceaux. Morceau = { part, from, to } (fpWork.range[morceau], indices des points de la part) ; sans entrée dans
--   fpWork.range : la part entière (morceau = part). fpWork.assign (tracteur -> morceau), progress et done sont tenus
--   par morceau. Tout est rangé avec le plan (FarmPilot_Plans.xml) : un tracteur reprend toujours SON morceau.
-- - Coupe : seulement au début d'une ligne (point « row » où l'outil baisse), jamais la ligne vers laquelle le tracteur
--   en place est peut-être déjà en train de tourner ; le tracteur en place garde le début (il s'arrête à la levée de
--   la ligne d'avant la coupe), l'autre prend la fin, la plus loin de lui : ils avancent dans le même sens, chacun
--   dans sa bande, sans jamais se croiser. Coupe au plus près de la moitié de ce qui reste (SPLIT_MIN_POINTS de
--   chaque côté au moins).
-- - Tracteur qui arrive alors que l'équipe travaille (ou qu'une part est arrêtée) : il prend d'abord une part
--   arrêtée entière (tracteur arrêté, retiré, ou parti ailleurs), à son point retenu ; sinon la fin de la part la
--   plus en retard. Seulement une part de même largeur et même décalage (WIDTH_TOLERANCE) et même sorte d'outil :
--   les manœuvres et les lignes du plan sont celles de cette largeur.
-- - Largeur différente (17/11) : le reste du morceau le plus en retard est recalculé pour lui (FieldPlanRemainder.lua,
--   étape « rest », calcul étalé) : lignes à SA largeur, même orientation, depuis le bord opposé vers le camarade ;
--   le camarade est coupé à la jonction (fin de sa dernière ligne gardée), chevauchement réglé à la jonction, le
--   surplus réparti entre les lignes du nouveau. Le reste devient une part à lui (part .. "+r", rangée avec le plan).
-- - Fourrières encore à faire d'un camarade coupé (fpWork.restRings) : faites par le DERNIER des deux à finir ses
--   lignes ; le premier quitte le champ (onCpFinished). Le camarade fait les siennes telles quelles ; le nouveau les
--   refait à sa largeur (tours recalculés, part .. "+f") si elles ne sont pas de sa largeur.
-- - Tracteur qui a fini son morceau : même choix (aide), sinon la suite d'un champ fini (AutoDrive.onCpFinished).
--   Le champ est fini quand tous les morceaux le sont.
-- - Tracteur arrêté : son morceau reste à lui (reprise au point retenu) tant qu'un autre ne l'a pas pris ; pris, il
--   revient comme un tracteur qui arrive (part de ce qui reste).
-- - Récolte (moissonneuse, récolteuses) : pas d'aide ni d'arrivée en cours (bennes, culture debout), comme avant.
-- - Traces privées « [FP-Plan] ».
--
-- Branché par : AutonomousFieldWorkTeam.lua (placeInPlan : joinTeam), AutonomousFieldWork.lua (startWork : shareRange ;
-- onFinished : helpAfter ; wrapTask : checkShareEnd). Chargé par register.lua après AutonomousFieldWorkTeam.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.SPLIT_MIN_POINTS = 12        -- points au moins laissés de chaque côté d'une coupe
ADFieldWorkMode.NO_HELP_KINDS = { recolte = true } -- sortes d'outil sans aide ni arrivée en cours

local trace = ADFieldWorkMode.trace
local nameOf = ADFieldWorkMode.nameOf

-- ------------------------------------------------------------------------------------------------------------
-- Outils : morceaux d'un plan (pur calcul, aucun appel au jeu)
-- ------------------------------------------------------------------------------------------------------------
-- ADFieldWorkMode.shareRange(work, plan, sid) -> part, from, to, pv : dans AutonomousFieldWork.lua (sert aussi sans ce fichier)

-- tracteur qui tient le morceau (identifiant), nil sinon
function ADFieldWorkMode.ownerOf(work, sid)
    if work == nil or work.assign == nil then
        return nil
    end
    local best = nil
    for u, s in pairs(work.assign) do
        if s == sid and (best == nil or u < best) then
            best = u
        end
    end
    return best
end

-- tous les morceaux du plan : { sid, part, from, to, owner, progress, done, left } triés par nom
function ADFieldWorkMode.shares(work, plan)
    local list, seen = {}, {}
    local function add(sid)
        if seen[sid] then
            return
        end
        seen[sid] = true
        local part, from, to = ADFieldWorkMode.shareRange(work, plan, sid)
        if part == nil then
            return
        end
        local progress = work ~= nil and work.progress ~= nil and tonumber(work.progress[sid]) or nil
        local done = work ~= nil and work.done ~= nil and work.done[sid] == true
        local at = math.max(from, progress or from)
        local left = done and 0 or math.max(0, to - at + 1)
        list[#list + 1] = { sid = sid, part = part, from = from, to = to, owner = ADFieldWorkMode.ownerOf(work, sid),
            progress = progress, done = done, left = left, at = at }
    end
    local ids = {}
    for id, _ in pairs(plan ~= nil and plan.perVehicle or {}) do
        ids[#ids + 1] = tostring(id)
    end
    for sid, _ in pairs(work ~= nil and work.range or {}) do
        ids[#ids + 1] = tostring(sid)
    end
    table.sort(ids)
    for _, sid in ipairs(ids) do
        add(sid)
    end
    return list
end

-- tous les morceaux finis (champ fini)
function ADFieldWorkMode.allDone(work, plan)
    if work == nil or work.done == nil then
        return false
    end
    local any = false
    for _, s in ipairs(ADFieldWorkMode.shares(work, plan)) do
        any = true
        if not s.done and s.left > 0 then
            return false
        end
    end
    return any
end

-- coupe d'un morceau dont le point visé est cur : S (début de la fin) et E (dernier point du début), ou nil
function ADFieldWorkMode.splitPoint(wps, cur, to)
    local starts = {}
    for i = math.max(1, cur), to do
        local w = wps[i]
        if w ~= nil and w.lower == true and (w.kind == nil or w.kind == "row") then
            starts[#starts + 1] = i
        end
    end
    local minPts = ADFieldWorkMode.SPLIT_MIN_POINTS
    local best, bestGap = nil, nil
    -- starts[1] : la ligne que le tracteur en place va prendre (il tourne peut-être déjà vers elle)
    for k = 2, #starts do
        local s = starts[k]
        local head, tail = s - cur, to - s + 1
        if head >= minPts and tail >= minPts then
            local gap = math.abs(head - tail)
            if best == nil or gap < bestGap then
                best, bestGap = s, gap
            end
        end
    end
    if best == nil then
        return nil
    end
    local e = best - 1
    for j = best - 1, cur, -1 do
        if wps[j].raise == true then
            e = j
            break
        end
    end
    return best, e
end

-- nom libre pour un nouveau morceau
local function newSid(work, plan, part, s)
    local base = tostring(part) .. "@" .. tostring(s)
    local sid, k = base, 1
    while (work.range ~= nil and work.range[sid] ~= nil) or (plan.perVehicle ~= nil and plan.perVehicle[sid] ~= nil) do
        k = k + 1
        sid = base .. "~" .. k
    end
    return sid
end

-- coupe le morceau victim : la fin va à uid ; renvoie le nouveau morceau et son premier point
function ADFieldWorkMode.splitShare(work, plan, victim, uid, s, e)
    work.range = work.range or {}
    work.assign = work.assign or {}
    work.progress = work.progress or {}
    work.done = work.done or {}
    local part, from, to = ADFieldWorkMode.shareRange(work, plan, victim)
    local sid = newSid(work, plan, part, s)
    work.range[sid] = { part = part, from = s, to = to }
    work.range[victim] = { part = part, from = from, to = e }
    local old = work.assign[uid]
    if old ~= nil and old ~= sid then
        work.assign[uid] = nil
    end
    work.assign[uid] = sid
    work.progress[sid] = nil
    work.done[sid] = nil
    return sid, s
end

-- prend le morceau entier (tracteur arrêté) : l'ancien tenant le perd
function ADFieldWorkMode.takeShare(work, sid, uid)
    work.assign = work.assign or {}
    for u, s in pairs(work.assign) do
        if s == sid then
            work.assign[u] = nil
        end
    end
    work.assign[uid] = sid
    return sid
end

-- ------------------------------------------------------------------------------------------------------------
-- Choix d'une part pour un tracteur (arrivée en cours ou aide)
-- ------------------------------------------------------------------------------------------------------------
-- ce tracteur peut-il conduire cette part du plan (même largeur, même décalage, même sorte d'outil)
function ADFieldWorkMode.fits(settings, part, profile)
    local slot = ADFieldWorkMode.slotOf(settings, part)
    local v = slot ~= nil and settings.vehicles[slot] or nil
    if v == nil or profile == nil then
        return false
    end
    if settings.kind ~= nil and profile.kind ~= nil and settings.kind ~= profile.kind then
        return false
    end
    return ADFieldWorkMode.sameWidth(v.width, profile.width) and ADFieldWorkMode.sameWidth(v.offsetX or 0, profile.offsetX or 0)
end

-- le tenant travaille ce plan, ou il est en route vers ce champ (plein, retour) : son morceau n'est pas libre
function ADFieldWorkMode.ownerBusy(owner, key, fieldNum)
    local v = owner ~= nil and ADFieldWorkMode.vehicleByUid(owner) or nil
    if v == nil then
        return false
    end
    local m = ADFieldWorkMode.autonomousModeOf(v)
    local c = m ~= nil and m.fieldWorkCtx or nil
    if c ~= nil and c.key == key and v.ad.stateModule:isActive() then
        return true
    end
    return ADFieldWorkMode.headsTo(v, fieldNum)
end

-- meilleur choix pour uid dans ce plan : { take = true | split = true, sid, s, e, left } ou nil (pur calcul +
-- ownerBusy, qui peut être remplacé dans les essais)
function ADFieldWorkMode.pickShare(key, plan, settings, uid, profile, fieldNum, busy)
    local work = settings ~= nil and settings.fpWork or nil
    if work == nil or plan == nil or (profile ~= nil and ADFieldWorkMode.NO_HELP_KINDS[profile.kind]) then
        return nil
    end
    busy = busy or ADFieldWorkMode.ownerBusy
    local best = nil
    for _, s in ipairs(ADFieldWorkMode.shares(work, plan)) do
        local free = not s.done and s.left > 0 and s.owner ~= uid and not (work.restRings ~= nil and work.restRings[s.sid] ~= nil)
            and not ADFieldWorkMode.restPending(key, s.sid)
        if free and not ADFieldWorkMode.fits(settings, s.part, profile) then
            -- (17/11) autre largeur : lignes du reste recalculées pour lui, depuis le bord opposé
            local prep = ADFieldWorkMode.restPrep(plan, settings, s, profile)
            if prep ~= nil then
                local cand = { rest = true, sid = s.sid, prep = prep, left = s.left, score = s.left }
                if best == nil or cand.score > best.score or (cand.score == best.score and cand.sid < best.sid) then
                    best = cand
                end
            end
        elseif free then
            local cand = nil
            if s.owner == nil or not busy(s.owner, key, fieldNum) then
                cand = { take = true, sid = s.sid, left = s.left, score = s.left + 1e9 }
            else
                local pv = plan.perVehicle[s.part]
                local cut, e = ADFieldWorkMode.splitPoint(pv.waypoints, s.at, s.to)
                if cut ~= nil then
                    cand = { split = true, sid = s.sid, s = cut, e = e, left = s.left, score = s.left }
                end
            end
            if cand ~= nil and (best == nil or cand.score > best.score or (cand.score == best.score and cand.sid < best.sid)) then
                best = cand
            end
        end
    end
    return best
end

-- applique le choix ; renvoie le morceau de uid
function ADFieldWorkMode.applyPick(work, plan, pick, uid)
    if pick.take then
        return ADFieldWorkMode.takeShare(work, pick.sid, uid)
    end
    return (ADFieldWorkMode.splitShare(work, plan, pick.sid, uid, pick.s, pick.e))
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
local function describe(pick, owner)
    if pick.rest then
        return string.format("reste de la part %s recalculé à sa largeur (%d ligne(s) gardée(s) par le camarade, %d pour lui, depuis le bord opposé)",
            pick.sid, pick.prep.keep, pick.prep.n2)
    end
    if pick.take then
        return string.format("part %s arrêtée%s reprise (%d point(s) restant(s))", pick.sid,
            owner ~= nil and (" (" .. tostring(owner) .. ")") or "", pick.left)
    end
    return string.format("fin de la part %s (la plus en retard, %d point(s) restant(s)) à partir du point %d, l'autre s'arrête au point %d",
        pick.sid, pick.left, pick.s, pick.e)
end

-- plans de ce champ où il reste du travail, le plan au travail d'abord
local function candidatePlans(fieldId, fieldNum)
    local list = {}
    FPPlanStore.loadFromXml()
    for key, e in pairs(FPPlanStore.entries or {}) do
        local s = e.settings
        local work = s ~= nil and s.fieldId == fieldId and s.fpWork or nil
        if work ~= nil and e.plan ~= nil and next(work.assign or {}) ~= nil and not ADFieldWorkMode.allDone(work, e.plan) then
            local active, by = false, nil
            for u, _ in pairs(work.assign) do
                local v = ADFieldWorkMode.vehicleByUid(u)
                local m = v ~= nil and ADFieldWorkMode.autonomousModeOf(v) or nil
                local c = m ~= nil and m.fieldWorkCtx or nil
                if c ~= nil and c.key == key and v.ad.stateModule:isActive() then
                    active, by = true, nameOf(v)
                end
            end
            local started = false
            for _, p in pairs(work.progress or {}) do
                if p ~= nil then
                    started = true
                end
            end
            -- (02/12) plan de vigne d'une version plus ancienne : pas repris (recalculé, voir ADFieldWorkMode.vineStale)
            local stale = ADFieldWorkMode.vineStale ~= nil and ADFieldWorkMode.vineStale(e.plan)
            if (active or started) and not stale then
                list[#list + 1] = { key = key, plan = e.plan, settings = s, active = active, by = by }
            end
        end
    end
    table.sort(list, function(a, b)
        if a.active ~= b.active then
            return a.active
        end
        return a.key < b.key
    end)
    return list
end

-- (placeInPlan) tracteur qui arrive : une part de ce qui reste ; true, ou false, clé et tracteur du plan au travail
-- (attente), ou false (aucune équipe sur ce champ : nouvelle équipe)
function ADFieldWorkMode.joinTeam(vehicle, ctx)
    local plans = candidatePlans(ctx.fieldId, ctx.fieldNum)
    local busyKey, busyBy = nil, nil
    for _, c in ipairs(plans) do
        local pick = ADFieldWorkMode.pickShare(c.key, c.plan, c.settings, ctx.uid, ctx.profile, ctx.fieldNum)
        if pick ~= nil and pick.rest then
            ctx.key, ctx.restPick, ctx.ready = c.key, pick, false
            ctx.teamSize = #(c.settings.vehicles or { 1 })
            trace("%s : champ %s : arrive pendant le travail (plan « %s ») : %s", nameOf(vehicle), ctx.fieldId, c.key, describe(pick, nil))
            return true
        end
        if pick ~= nil then
            local work = c.settings.fpWork
            local owner = pick.take and ADFieldWorkMode.ownerOf(work, pick.sid) or nil
            local ownerName = owner ~= nil and ADFieldWorkMode.vehicleByUid(owner) ~= nil and nameOf(ADFieldWorkMode.vehicleByUid(owner)) or owner
            local sid = ADFieldWorkMode.applyPick(work, c.plan, pick, ctx.uid)
            work.order = work.order or {}
            local known = false
            for _, u in ipairs(work.order) do
                if u == ctx.uid then
                    known = true
                end
            end
            if not known then
                work.order[#work.order + 1] = ctx.uid
            end
            local part = ADFieldWorkMode.shareRange(work, c.plan, sid)
            ctx.key, ctx.vid, ctx.ready = c.key, sid, true
            ctx.slot = ADFieldWorkMode.slotOf(c.settings, part) or 1
            ctx.teamSize = #(c.settings.vehicles or { 1 })
            trace("%s : champ %s : arrive pendant le travail (plan « %s ») : %s", nameOf(vehicle), ctx.fieldId, c.key, describe(pick, ownerName))
            if ADFieldWorkMode.netChanged ~= nil then
                ADFieldWorkMode.netChanged(c.key)
            end
            return true
        end
        if c.active and busyKey == nil then
            busyKey, busyBy = c.key, c.by
        end
    end
    return false, busyKey, busyBy
end

-- (onFinished) morceau fini : aide sur ce qui reste ; true si un nouveau morceau est lancé
function ADFieldWorkMode.helpAfter(mode, ctx)
    local plan, settings = FPPlanStore.get(ctx.key)
    local work = settings ~= nil and settings.fpWork or nil
    if work == nil or plan == nil then
        return false
    end
    if ADFieldWorkMode.allDone(work, plan) then
        trace("champ %s, plan « %s » : toutes les parts sont finies", tostring(ctx.fieldId), tostring(ctx.key))
        return false
    end
    -- (17/11) reste partagé entre deux largeurs : le premier qui finit ses lignes quitte le champ, le dernier fait
    -- les fourrières encore à faire, seul
    for rsid, r in pairs(work.restRings or {}) do
        if not (work.done ~= nil and work.done[rsid]) and (r.mate == ctx.vid or r.other == ctx.vid) then
            local partner = r.mate == ctx.vid and r.other or r.mate
            if not (work.done ~= nil and work.done[partner]) then
                trace("%s : champ %s : lignes finies avant son camarade (%s) : il quitte le champ, le dernier fera les fourrières",
                    nameOf(mode.vehicle), tostring(ctx.fieldId), tostring(partner))
                return false
            end
            local base = { fieldId = ctx.fieldId, fieldNum = ctx.fieldNum, field = ctx.field, profile = ctx.profile, uid = ctx.uid,
                key = ctx.key, teamSize = ctx.teamSize, why = "fourrières" }
            if ADFieldWorkMode.fits(settings, ADFieldWorkMode.shareRange(work, plan, rsid) or "", ctx.profile) then
                ADFieldWorkMode.takeShare(work, rsid, ctx.uid)
                base.vid, base.ready = rsid, true
                base.slot = ADFieldWorkMode.slotOf(settings, ADFieldWorkMode.shareRange(work, plan, rsid)) or ctx.slot
                base.startIndex = ADFieldWorkMode.getProgress(base)
                trace("%s : champ %s : dernier à finir ses lignes : il fait les fourrières (%s)", nameOf(mode.vehicle), tostring(ctx.fieldId), rsid)
                mode.fieldWorkCtx = base
                ADFieldWorkMode.startWork(mode)
            else
                trace("%s : champ %s : dernier à finir ses lignes : fourrières %s refaites à sa largeur", nameOf(mode.vehicle), tostring(ctx.fieldId), rsid)
                ADFieldWorkMode.startRest(mode, base, "rings", rsid, true)
            end
            return true
        end
    end
    local pick = ADFieldWorkMode.pickShare(ctx.key, plan, settings, ctx.uid, ctx.profile, ctx.fieldNum)
    if pick == nil then
        trace("%s : champ %s : part %s finie, rien à reprendre pour cet outil (d'autres parts restent aux autres tracteurs)",
            nameOf(mode.vehicle), tostring(ctx.fieldId), tostring(ctx.vid))
        return false
    end
    if pick.rest then
        trace("%s : champ %s : part %s finie, aide : %s", nameOf(mode.vehicle), tostring(ctx.fieldId), tostring(ctx.vid), describe(pick, nil))
        local base = { fieldId = ctx.fieldId, fieldNum = ctx.fieldNum, field = ctx.field, profile = ctx.profile, uid = ctx.uid,
            key = ctx.key, teamSize = ctx.teamSize, why = "aide" }
        ADFieldWorkMode.startRest(mode, base, "rows", pick.sid, true)
        return true
    end
    local owner = pick.take and ADFieldWorkMode.ownerOf(work, pick.sid) or nil
    local sid = ADFieldWorkMode.applyPick(work, plan, pick, ctx.uid)
    local part = ADFieldWorkMode.shareRange(work, plan, sid)
    local nctx = { fieldId = ctx.fieldId, fieldNum = ctx.fieldNum, field = ctx.field, profile = ctx.profile, uid = ctx.uid,
        key = ctx.key, vid = sid, ready = true, slot = ADFieldWorkMode.slotOf(settings, part) or ctx.slot, teamSize = ctx.teamSize,
        why = "aide" }
    nctx.startIndex = ADFieldWorkMode.getProgress(nctx)
    trace("%s : champ %s : part %s finie, aide : %s", nameOf(mode.vehicle), tostring(ctx.fieldId), tostring(ctx.vid), describe(pick, owner))
    if ADFieldWorkMode.netChanged ~= nil then
        ADFieldWorkMode.netChanged(ctx.key)
    end
    mode.fieldWorkCtx = nctx
    ADFieldWorkMode.startWork(mode)
    return true
end

-- (wrapTask) fin du morceau atteinte (morceau raccourci par une coupe pendant le travail) : true si fini
function ADFieldWorkMode.checkShareEnd(ctx, task)
    if ctx.ended or ctx.to == nil or ctx.index == nil then
        return false
    end
    local plan, settings = FPPlanStore.get(ctx.key)
    local _, _, to = ADFieldWorkMode.shareRange(settings ~= nil and settings.fpWork or nil, plan, ctx.vid)
    if to ~= nil and to ~= ctx.to then
        trace("%s : part %s raccourcie par l'aide d'un autre tracteur : fin au point %d (au lieu de %d)", nameOf(ctx.mode ~= nil and ctx.mode.vehicle or nil),
            tostring(ctx.vid), to, ctx.to)
        ctx.to = to
        ctx.total = to
    end
    if ctx.index > ctx.to and ctx.mode ~= nil then
        ADFieldWorkMode.onFinished(ctx.mode, ctx)
        return true
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- (17/11) Autre largeur : reste recalculé (FPPlanRemainder), fourrières faites par le dernier des deux
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.REST_BUDGET = 400 -- opérations de calcul par image

-- calcul d'un reste en cours pour ce morceau (un tracteur à l'étape « rest » sur lui)
function ADFieldWorkMode.restPending(key, sid)
    local vehicles = g_currentMission ~= nil and g_currentMission.vehicleSystem ~= nil and g_currentMission.vehicleSystem.vehicles or {}
    for _, v in pairs(vehicles) do
        local m = ADFieldWorkMode.autonomousModeOf(v)
        local c = m ~= nil and m.fieldWorkStage == "rest" and m.fieldWorkCtx or nil
        if c ~= nil and c.key == key and c.rest ~= nil and c.rest.sid == sid then
            return true
        end
    end
    return false
end

-- frontière et lignes du reste possibles pour ce tracteur sur ce morceau (rapide), sinon nil
function ADFieldWorkMode.restPrep(plan, settings, s, profile)
    if FPPlanRemainder == nil or profile == nil or (settings.kind ~= nil and profile.kind ~= settings.kind) then
        return nil
    end
    local slot = ADFieldWorkMode.slotOf(settings, s.part)
    local mate = slot ~= nil and settings.vehicles[slot] or nil
    if mate == nil then
        return nil
    end
    return (FPPlanRemainder.prepare({ plan = plan, settings = settings, mateWps = plan.perVehicle[s.part].waypoints, cur = s.at, to = s.to,
        mateWidth = mate.width, width = profile.width, overlap = settings.overlap or 0.1 }))
end

function ADFieldWorkMode.restInput(ctx, plan, settings, sid)
    local work = settings.fpWork
    local part, from, to, pv = ADFieldWorkMode.shareRange(work, plan, sid)
    local slot = ADFieldWorkMode.slotOf(settings, part)
    local p = ctx.profile or {}
    local cur = work.progress ~= nil and tonumber(work.progress[sid]) or from
    local outside = nil
    if ctx.field ~= nil and FPPlanPreview ~= nil and FPPlanPreview.makeOutside ~= nil then
        outside = FPPlanPreview.makeOutside(ctx.field, nil, settings.borderFree == "strict")
    end
    return {
        plan = plan, settings = settings, mateWps = pv.waypoints, cur = math.max(from, cur or from), to = to, mateWidth = settings.vehicles[slot].width,
        width = p.width, overlap = settings.overlap or 0.1, boundary = plan.boundary, radius = tonumber(p.turnRadius) or settings.turnRadius,
        cornerStyle = plan.cornerStyle or settings.cornerStyle, outside = outside, slot = slot, entry = plan.entry, clockwise = plan.clockwise ~= false and settings.clockwise ~= false, -- (18/11) sens retenu par le plan (false = anti-horaire)
        vehicle = { id = tostring(p.toolId or "outil"), offsetX = p.offsetX or 0, hitch = p.hitch, frontMarker = p.frontMarker,
            backMarker = p.backMarker, canReverse = p.canReverse ~= false, tractorRadius = p.tractorRadius, tractorWidth = p.tractorWidth },
    }, part, to
end

ADFieldRestTask = ADInheritsFrom(AbstractTask)

function ADFieldRestTask:new(vehicle, job)
    local o = ADFieldRestTask:create()
    o.taskType = "ADFieldRestTask"
    o.vehicle = vehicle
    o.job = job
    o.timer = 0
    return o
end

function ADFieldRestTask:setUp()
    self.timer = 0
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

function ADFieldRestTask:update(dt)
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
    if self.finished then
        return
    end
    self.timer = self.timer + (dt or 0)
    local ok, done = pcall(self.job.step, self.job, ADFieldWorkMode.REST_BUDGET)
    if not ok or done or self.timer >= ADFieldWorkMode.PLAN_TIMEOUT then
        self.finished = true
        self.vehicle.ad.taskModule:setCurrentTaskFinished()
    end
end

function ADFieldRestTask:getI18nInfo()
    return ADFieldWorkMode.planInfo(self.job, self.timer, self) -- (01/12) avancement en %
end

-- lance le calcul : kind « rows » (lignes du reste du morceau sid) ou « rings » (fourrières sid à sa largeur)
function ADFieldWorkMode.startRest(mode, ctx, kind, sid, fromHelp)
    local plan, settings = FPPlanStore.get(ctx.key)
    local input, _, to = ADFieldWorkMode.restInput(ctx, plan, settings, sid)
    ctx.rest = { kind = kind, sid = sid, fromHelp = fromHelp, to = to }
    ctx.vid = nil
    local job = kind == "rings" and FPPlanRemainder.newRingsJob(input) or FPPlanRemainder.newJob(input)
    mode.fieldWorkCtx = ctx
    mode.fieldWorkStage = "rest"
    mode.fieldWorkTask = ADFieldRestTask:new(mode.vehicle, job)
    ADFieldWorkMode.message(mode.vehicle, "INFO", "AD_fpField_planning", ctx.fieldId)
    mode.vehicle.ad.taskModule:addTask(mode.fieldWorkTask)
end

local function uniqueId(plan, base)
    local id, k = base, 1
    while plan.perVehicle[id] ~= nil do
        k = k + 1
        id = base .. "~" .. k
    end
    return id
end

-- range le résultat dans le plan : nouvelle part, camarade coupé à la frontière, fourrières réservées au dernier ;
-- renvoie la nouvelle part, ou nil et « retry » (le camarade a passé la frontière pendant le calcul) ou une raison
function ADFieldWorkMode.applyRest(ctx, out)
    local plan, settings = FPPlanStore.get(ctx.key)
    local work = settings ~= nil and settings.fpWork or nil
    if work == nil then
        return nil, "plan perdu"
    end
    local p = ctx.profile or {}
    local sid = ctx.rest.sid
    local part, from, to, pv = ADFieldWorkMode.shareRange(work, plan, sid)
    if part == nil then
        return nil, "part perdue"
    end
    work.range = work.range or {}
    work.assign = work.assign or {}
    work.done = work.done or {}
    work.restRings = work.restRings or {}
    local newId
    if ctx.rest.kind == "rows" then
        local prep = out.prep
        local cur = work.progress ~= nil and tonumber(work.progress[sid]) or from
        if to ~= ctx.rest.to or (cur ~= nil and cur > prep.e) or work.done[sid] then
            return nil, "retry"
        end
        newId = uniqueId(plan, part .. "+r")
        -- fourrières (et ce qui suit les lignes) : réservées au dernier des deux à finir ses lignes
        for i = prep.lastRowEnd + 1, to do
            if pv.waypoints[i].lower then
                local rsid = part .. "@" .. i
                local k = 1
                while work.range[rsid] ~= nil do
                    k = k + 1
                    rsid = part .. "@" .. i .. "~" .. k
                end
                work.range[rsid] = { part = part, from = i, to = to }
                work.restRings[rsid] = { mate = sid, other = newId }
                break
            end
        end
        work.range[sid] = { part = part, from = from, to = prep.e }
    else
        newId = uniqueId(plan, sid .. "+f")
        work.done[sid] = true
    end
    plan.perVehicle[newId] = { waypoints = out.waypoints, width = p.width, remainder = sid }
    settings.vehicles[#settings.vehicles + 1] = { id = newId, width = p.width, offsetX = p.offsetX or 0, hitch = p.hitch,
        frontMarker = p.frontMarker, backMarker = p.backMarker, canReverse = p.canReverse ~= false, remainder = true, tractorRadius = p.tractorRadius, tractorWidth = p.tractorWidth }
    work.assign[ctx.uid] = newId
    work.order = work.order or {}
    local known = false
    for _, u in ipairs(work.order) do
        if u == ctx.uid then
            known = true
        end
    end
    if not known then
        work.order[#work.order + 1] = ctx.uid
    end
    plan.baseHash = plan.baseHash or plan.hash
    plan.remainders = (tonumber(plan.remainders) or 0) + 1
    plan.hash = tostring(plan.baseHash) .. "/r" .. plan.remainders
    FPPlanStore.put(ctx.key, plan, settings)
    return newId
end

-- (handleStage, étape « rest ») calcul fini : travail sur la nouvelle part, sinon comme sans aide
function ADFieldWorkMode.finishRest(mode, task)
    local ctx = mode.fieldWorkCtx
    local out, why = nil, "calcul interrompu"
    if task ~= nil and task.job ~= nil then
        out, why = task.job:result()
    end
    local newId = nil
    if out ~= nil then
        newId, why = ADFieldWorkMode.applyRest(ctx, out)
        if newId == nil and why == "retry" and not ctx.rest.retried then
            trace("%s : le camarade a passé la frontière pendant le calcul : nouveau calcul", nameOf(mode.vehicle))
            local kind, sid, fromHelp = ctx.rest.kind, ctx.rest.sid, ctx.rest.fromHelp
            ADFieldWorkMode.startRest(mode, ctx, kind, sid, fromHelp)
            ctx.rest.retried = true
            return
        end
    end
    if newId ~= nil then
        local _, settings = FPPlanStore.get(ctx.key)
        local w = out.prep
        if w ~= nil then
            trace("%s : champ %s : reste de %s : %d ligne(s) de %.1f m depuis le bord opposé ; le camarade s'arrête au point %d (jonction : chevauchement %.2f m)",
                nameOf(mode.vehicle), tostring(ctx.fieldId), tostring(ctx.rest.sid), #out.rows, w.w2, w.e, w.overlap)
        else
            trace("%s : champ %s : fourrières %s refaites à %.1f m (%d tour(s))", nameOf(mode.vehicle), tostring(ctx.fieldId),
                tostring(ctx.rest.sid), tonumber(ctx.profile.width) or 0, #(out.rings or {}))
        end
        ctx.vid, ctx.ready, ctx.startIndex = newId, true, 1
        ctx.slot = ADFieldWorkMode.slotOf(settings, newId) or 1
        ctx.teamSize = #settings.vehicles
        ctx.rest = nil
        if ADFieldWorkMode.netChanged ~= nil then
            ADFieldWorkMode.netChanged(ctx.key)
        end
        ADFieldWorkMode.startWork(mode)
        return
    end
    trace("%s : champ %s : reste impossible (%s)", nameOf(mode.vehicle), tostring(ctx.fieldId), tostring(why))
    if ctx.rest ~= nil and ctx.rest.fromHelp then
        ADFieldWorkMode.message(mode.vehicle, "INFO", "AD_fpField_done", ctx.fieldId)
        ADFieldWorkMode.finishField(mode)
    else
        ADFieldWorkMode.message(mode.vehicle, "ERROR", "AD_fpField_busy", ctx.fieldId)
        ADFieldWorkMode.stopAndWait(mode)
    end
end
