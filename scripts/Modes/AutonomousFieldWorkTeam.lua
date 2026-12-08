-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkTeam.lua
-- Mode Autonome, travail du sol : la part du plan de chaque tracteur, et son point retenu (17/11/2026).
--
-- Règles :
-- - Un plan par champ + outil(s) (FPPlanStore.key) ; un tracteur seul : clé « champ|outil », part = l'outil (même
--   plan que l'aperçu fpPlan, un plan mémorisé par « fpPlan save » est repris s'il a la même largeur).
-- - Plusieurs tracteurs FarmPilot avec un outil de travail du sol envoyés au même champ (mode Autonome en marche,
--   point de destination du champ, source du parcours FarmPilot) : UN plan partagé, calculé une fois pour N
--   véhicules avec la largeur de chacun ; chaque tracteur prend sa part (perVehicle « outil#n »).
-- - Attribution stable : ordre d'arrivée mémorisé dans le plan (réglages du plan, fpWork.order / fpWork.assign :
--   identifiant du tracteur -> part). Le premier arrivé a la part 1, les autres dans l'ordre où ils arriveront
--   (distance au premier). Un tracteur déjà dans le plan reprend toujours SA part.
-- - Champ déjà travaillé par une équipe FarmPilot dont ce tracteur ne fait pas partie : il rejoint l'équipe avec une
--   part de ce qui reste (AutonomousFieldWorkShare.lua : part arrêtée reprise, sinon fin de la part la plus en retard,
--   sans recalcul) ; aucune part possible (largeur ou outil différents) : arrêt et attente avec un message (jamais
--   deux tracteurs sur la même zone).
-- - (étape 8) « part » = morceau d'une part du plan (fpWork.range[part] = { part, from, to }, voir
--   AutonomousFieldWorkShare.lua) ; fpWork.assign / progress / done sont tenus par ce morceau.
-- - Point retenu par part (fpWork.progress) dans le plan rangé, écrit avec la partie : jamais perdu (plein, reprise,
--   bouton Marche/Arrêt) ; oublié en fin de part et au clic droit « Reprendre au début ».
--
-- Branché par : AutonomousFieldWork.lua (arrivée au champ, travail), AutonomousFieldWorkResume.lua (clic droit).
-- Chargé par register.lua après AutonomousFieldWork.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.MAX_TEAM = 5          -- véhicules au plus dans un plan partagé
ADFieldWorkMode.WIDTH_TOLERANCE = 0.05 -- m : largeur / décalage « identiques » (pas de 0,1 m)

local trace = ADFieldWorkMode.trace
local nameOf = ADFieldWorkMode.nameOf

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- identifiant du tracteur d'une partie à l'autre
function ADFieldWorkMode.uidOf(vehicle)
    if vehicle ~= nil and vehicle.getUniqueId ~= nil then
        local ok, u = FarmPilotCall(vehicle.getUniqueId, vehicle)
        if ok and u ~= nil and u ~= "" then
            return tostring(u)
        end
    end
    return "nom:" .. nameOf(vehicle)
end

local function allVehicles()
    return g_currentMission ~= nil and g_currentMission.vehicleSystem ~= nil and g_currentMission.vehicleSystem.vehicles or {}
end

function ADFieldWorkMode.vehicleByUid(uid)
    for _, v in pairs(allVehicles()) do
        if v.ad ~= nil and v.ad.stateModule ~= nil and ADFieldWorkMode.uidOf(v) == uid then
            return v
        end
    end
    return nil
end

local vehicleByUid = ADFieldWorkMode.vehicleByUid

function ADFieldWorkMode.autonomousModeOf(v)
    return v.ad ~= nil and v.ad.modes ~= nil and AutoDrive.MODE_AUTONOMOUS ~= nil and v.ad.modes[AutoDrive.MODE_AUTONOMOUS] or nil
end

local autonomousModeOf = ADFieldWorkMode.autonomousModeOf

-- mode Autonome en marche vers ce champ (numéro du point de destination)
function ADFieldWorkMode.headsTo(v, fieldNum)
    local sm = v.ad ~= nil and v.ad.stateModule or nil
    if sm == nil or not sm:isActive() or sm:getMode() ~= AutoDrive.MODE_AUTONOMOUS then
        return false
    end
    local nums = ADAutonomousManager.markerFieldNumbers ~= nil and ADAutonomousManager.markerFieldNumbers(v) or nil
    for _, n in ipairs(nums or {}) do
        if tonumber(n) == tonumber(fieldNum) then
            return true
        end
    end
    return false
end

local headsTo = ADFieldWorkMode.headsTo

local function distance(a, b)
    local ax, _, az = getWorldTranslation(a.components ~= nil and a.components[1].node or a.rootNode)
    local bx, _, bz = getWorldTranslation(b.components ~= nil and b.components[1].node or b.rootNode)
    return math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2)
end

local function same(a, b)
    return math.abs((tonumber(a) or 0) - (tonumber(b) or 0)) <= ADFieldWorkMode.WIDTH_TOLERANCE
end
ADFieldWorkMode.sameWidth = same

local function fmtNum(v)
    if type(v) == "number" then
        return string.format("%.2f", v)
    end
    if type(v) == "table" and v.kind ~= nil then
        return string.format("%s(h=%.2f,L=%.2f)", tostring(v.kind), tonumber(v.h) or 0, tonumber(v.L) or 0)
    end
    return tostring(v)
end

local function slotOf(settings, vid)
    for i, v in ipairs(settings.vehicles or {}) do
        if v.id == vid then
            return i
        end
    end
    return nil
end
ADFieldWorkMode.slotOf = slotOf

-- part du plan (clé de plan.perVehicle) d'un morceau
local function partOf(work, sid)
    local r = work ~= nil and work.range ~= nil and work.range[sid] or nil
    return r ~= nil and r.part or sid
end

local function entries()
    FPPlanStore.loadFromXml()
    return FPPlanStore.entries or {}
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages du plan et entrée du générateur (mêmes valeurs que l'aperçu fpPlan)
-- ------------------------------------------------------------------------------------------------------------
-- slots = { { id, profile }, ... } dans l'ordre d'arrivée
function ADFieldWorkMode.makeSettings(fieldNum, slots, entry)
    local vehicles, toolIds = {}, {}
    local kind = slots[1].profile.kind
    local first = slots[1].profile
    for i, s in ipairs(slots) do
        local p = s.profile
        vehicles[i] = { id = s.id, width = p.width, offsetX = p.offsetX or 0, hitch = p.hitch, frontMarker = p.frontMarker,
            backMarker = p.backMarker, canReverse = p.canReverse ~= false, tractorRadius = p.tractorRadius, tractorWidth = p.tractorWidth }
        toolIds[i] = s.id
    end
    local radius, cornerRadius = 0, 0
    for _, s in ipairs(slots) do
        radius = math.max(radius, tonumber(s.profile.turnRadius) or 0)
        cornerRadius = math.max(cornerRadius, tonumber(s.profile.cornerRadius or s.profile.turnRadius) or 0) -- (28/11)
    end
    local byKind = FPPlanPreview.HEADLANDS_BY_KIND or {}
    local s = {
        fieldId = tostring(fieldNum), toolIds = toolIds, toolLabel = first.label, kind = kind, angle = nil, angleAuto = true,
        headlandCount = FPPlanPreview.headlandsFor ~= nil and FPPlanPreview.headlandsFor(kind, first.width, radius) or byKind[kind] or 2, headlandFirst = first.headlandFirst == true, finishAtEntry = first.finishAtEntry == true,
        entrySquare = first.entrySquare == true, turnRadius = radius, cornerRadius = cornerRadius < radius - 0.05 and cornerRadius or nil, cornerStyle = "auto", borderFree = (FPPlanBorder ~= nil and FPPlanBorder.strictFor ~= nil and FPPlanBorder.strictFor(slots)) and "strict" or "bande6", overlap = 0.1, -- (17/11) bordure limitée ; (28/11) Strict : aucune bordure
        vehicles = vehicles, entry = entry
    }
    -- (27/11) hauteur de l'attelage (machine et outils) : arbres du bord sondés jusque-là (FieldPlanTreeShift.lua)
    for _, sl in ipairs(slots) do
        local h = FPPlanBorder ~= nil and FPPlanBorder.heightOf ~= nil and FPPlanBorder.heightOf(sl.vehicle) or nil
        if h ~= nil and (s.fpHeight == nil or h > s.fpHeight) then
            s.fpHeight = h
        end
    end
    local parts = {
        s.fieldId, table.concat(toolIds, "+"), tostring(s.angle), tostring(s.headlandCount), tostring(s.headlandFirst),
        tostring(s.finishAtEntry), tostring(s.entrySquare), fmtNum(s.turnRadius), s.cornerStyle, fmtNum(s.overlap),
        "bordure=" .. tostring(s.borderFree)
    }
    if s.cornerRadius ~= nil then
        parts[#parts + 1] = "arrondi=" .. fmtNum(s.cornerRadius) -- (28/11) rayon des coins de fourrière
    end
    for _, v in ipairs(vehicles) do
        local h = type(v.hitch) == "table" and (tostring(v.hitch.kind) .. ":" .. fmtNum(v.hitch.h) .. ":" .. fmtNum(v.hitch.L)) or "-"
        parts[#parts + 1] = fmtNum(v.width) .. "/" .. fmtNum(v.offsetX) .. "/" .. h .. "/" .. fmtNum(v.frontMarker) .. "/"
            .. fmtNum(v.backMarker) .. "/" .. tostring(v.canReverse)
    end
    parts[#parts + 1] = entry ~= nil and (fmtNum(entry.x) .. "/" .. fmtNum(entry.z)) or "-"
    s.signature = table.concat(parts, ";")
    return s
end

function ADFieldWorkMode.makeInput(boundary, settings, outside)
    return {
        outside = outside, boundary = boundary, islands = {}, entry = settings.entry, headlandCount = settings.headlandCount,
        headlandFirst = settings.headlandFirst, finishAtEntry = settings.finishAtEntry, entrySquare = settings.entrySquare,
        angle = settings.angle, turnRadius = settings.turnRadius, cornerRadius = settings.cornerRadius, cornerStyle = settings.cornerStyle, overlap = settings.overlap,
        outerOverlap = settings.outerOverlap, -- (19/11) débord du 1er tour (réglage de la fenêtre du plan ; nil : 0,2)
        obstacleAt = FPPlanBorder ~= nil and FPPlanBorder.obstacleAt or nil, -- (19/11) 1er tour écarté des arbres (FieldPlanTreeShift.lua)
        obstacleHigh = settings.fpHeight, -- (27/11) hauteur de l'attelage (nil : FPPlanTreeShift.HIGH)
        -- [FP-DEBUT plan-bras] pulvérisateur : demi-largeur permise des bras calculée par le plan (FieldPlanArms.lua)
        arms = settings.kind == "traitement" or nil,
        armsProbe = settings.kind == "traitement" and FPPlanArms ~= nil and FPPlanArms.probe or nil,
        -- [FP-FIN plan-bras]
        vehicles = settings.vehicles
    }
end

-- ------------------------------------------------------------------------------------------------------------
-- Point retenu (réglages du plan rangé, ou du calcul en cours)
-- ------------------------------------------------------------------------------------------------------------
local function workOf(key)
    local job = ADFieldWorkMode.jobs[key]
    if job ~= nil then
        return job.settings.fpWork
    end
    local _, settings = FPPlanStore.get(key)
    return settings ~= nil and settings.fpWork or nil
end

function ADFieldWorkMode.getProgress(ctx)
    local work = workOf(ctx.key)
    local i = work ~= nil and work.progress ~= nil and tonumber(work.progress[ctx.vid]) or nil
    return i ~= nil and math.max(1, math.floor(i)) or nil
end

function ADFieldWorkMode.setProgress(ctx, index)
    local work = workOf(ctx.key)
    if work == nil then
        return
    end
    work.progress = work.progress or {}
    work.progress[ctx.vid] = index
    if index ~= nil and work.done ~= nil then
        work.done[ctx.vid] = nil
    end
end

function ADFieldWorkMode.setDone(ctx)
    local work = workOf(ctx.key)
    if work ~= nil then
        work.done = work.done or {}
        work.done[ctx.vid] = true
    end
end

-- (clic droit « Reprendre au début ») points de ce tracteur oubliés dans tous les plans ; nombre de points oubliés
function ADFieldWorkMode.forgetProgress(vehicle)
    local uid = ADFieldWorkMode.uidOf(vehicle)
    local n = 0
    local function forget(work)
        local vid = work ~= nil and work.assign ~= nil and work.assign[uid] or nil
        if vid ~= nil and work.progress ~= nil and work.progress[vid] ~= nil then
            work.progress[vid] = nil
            n = n + 1
        end
    end
    for _, e in pairs(entries()) do
        forget(e.settings ~= nil and e.settings.fpWork or nil)
    end
    for _, j in pairs(ADFieldWorkMode.jobs) do
        forget(j.settings.fpWork)
    end
    if n > 0 then
        trace("%s : reprendre au début : %d point(s) retenu(s) oublié(s)", nameOf(vehicle), n)
    end
    return n
end

-- ------------------------------------------------------------------------------------------------------------
-- Part déjà attribuée
-- ------------------------------------------------------------------------------------------------------------
-- une autre part du plan est tenue par un tracteur en route ou au travail sur ce champ
local function teamActive(work, uid, fieldNum)
    for u, _ in pairs(work.assign or {}) do
        if u ~= uid then
            local v = vehicleByUid(u)
            if v ~= nil and headsTo(v, fieldNum) then
                return true
            end
        end
    end
    return false
end

-- { key, vid, slot, teamSize, progress } : part de ce tracteur dans un plan rangé de ce champ, encore valable
-- (même largeur ; point retenu, ou plan d'un seul véhicule, ou équipe encore au travail) ; nil sinon
function ADFieldWorkMode.findAssigned(fieldId, uid, profile)
    local best = nil
    for key, e in pairs(entries()) do
        local s = e.settings
        local work = s ~= nil and s.fieldId == fieldId and s.fpWork or nil
        local vid = work ~= nil and work.assign ~= nil and work.assign[uid] or nil
        local part = vid ~= nil and partOf(work, vid) or nil
        local slot = part ~= nil and slotOf(s, part) or nil
        local v = slot ~= nil and s.vehicles[slot] or nil
        local done = vid ~= nil and work.done ~= nil and work.done[vid] == true
        if v ~= nil and not done and e.plan ~= nil and e.plan.perVehicle ~= nil and e.plan.perVehicle[part] ~= nil
            and same(v.width, profile.width) and same(v.offsetX, profile.offsetX or 0) then
            local progress = work.progress ~= nil and work.progress[vid] or nil
            local valid = progress ~= nil or #s.vehicles == 1 or teamActive(work, uid, fieldId)
            if valid and (best == nil or (best.progress == nil and progress ~= nil) or (best.progress == nil and key < best.key)) then
                best = { key = key, vid = vid, slot = slot, teamSize = #s.vehicles, progress = progress }
            end
        end
    end
    return best
end

-- ------------------------------------------------------------------------------------------------------------
-- Équipe : ce tracteur, puis les autres tracteurs FarmPilot (outil sol) envoyés au même champ
-- ------------------------------------------------------------------------------------------------------------
local function eligibleOther(v)
    local setting = ADFieldWorkMode.sourceSetting()
    if setting == ADFieldWorkMode.SOURCE_FP then
        return true
    end
    -- Auto : seulement si Courseplay ne peut pas le prendre (absent) ; Courseplay installé : il décidera à son arrivée
    return setting == ADFieldWorkMode.SOURCE_AUTO and (not ADFieldWorkMode.cpInstalled()
        or ADAutonomousManager.hasCp == nil or not ADAutonomousManager.hasCp(v))
end

function ADFieldWorkMode.team(vehicle, profile, fieldNum)
    local slots = { { vehicle = vehicle, profile = profile, uid = ADFieldWorkMode.uidOf(vehicle) } }
    local others = {}
    for _, v in pairs(allVehicles()) do
        if v ~= vehicle and v.ad ~= nil and v.ad.stateModule ~= nil and headsTo(v, fieldNum) then
            local m = autonomousModeOf(v)
            if (m == nil or m.fieldWorkCtx == nil) and eligibleOther(v) then
                local p = ADFieldWorkMode.soilProfile(v)
                -- (30/11) même travail seulement : un broyeur et un semoir au même champ ne partagent pas un plan
                if p ~= nil and p.kind == profile.kind then
                    others[#others + 1] = { vehicle = v, profile = p, uid = ADFieldWorkMode.uidOf(v), d = distance(vehicle, v) }
                end
            end
        end
    end
    table.sort(others, function(a, b)
        if a.d ~= b.d then
            return a.d < b.d
        end
        return a.uid < b.uid
    end)
    for _, o in ipairs(others) do
        if #slots < ADFieldWorkMode.MAX_TEAM then
            slots[#slots + 1] = o
        end
    end
    local n = #slots
    for i, s in ipairs(slots) do
        local tool = tostring(s.profile.toolId or "outil")
        s.tool = tool
        s.id = n > 1 and (tool .. "#" .. i) or tool
    end
    return slots
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale : la part de ce tracteur. Remplit ctx (key, vid, slot, teamSize, ready) ;
-- true, « busy » (champ pris par une autre équipe) ou nil (aucun plan possible)
-- ------------------------------------------------------------------------------------------------------------
-- plan de vigne rangé d'une version des plans de vigne plus ancienne (voir FPPlanStale.sameInput)
function ADFieldWorkMode.vineStale(plan)
    return type(plan) == "table" and plan.vine == true and FPPlanVines ~= nil and FPPlanVines.PLAN_VERSION ~= nil
        and (tonumber(plan.vineGen) or 1) < FPPlanVines.PLAN_VERSION
end

function ADFieldWorkMode.placeInPlan(vehicle, ctx, field, boundary, opts, assigned)
    local uid = ctx.uid
    ADFieldWorkMode.purgeRoadJobs()
    -- 1) reprise : plan et part imposés
    if opts.key ~= nil and opts.vid ~= nil then
        local plan, settings = FPPlanStore.get(opts.key)
        local w = settings ~= nil and settings.fpWork or nil
        local part = partOf(w, opts.vid)
        -- (étape 8) morceau repris entre-temps par un autre tracteur, ou fini : pas imposé, part cherchée de nouveau
        local holder = ADFieldWorkMode.ownerOf ~= nil and ADFieldWorkMode.ownerOf(w, opts.vid) or nil
        local taken = (holder ~= nil and holder ~= uid) or (w ~= nil and w.done ~= nil and w.done[opts.vid] == true)
        -- (28/11) réglage Strict, plan rangé fait avec la bordure de 6 m : pas repris tel quel, recalculé dans le champ seul
        local strictOld = plan ~= nil and settings ~= nil and settings.borderFree ~= "strict" and FPPlanBorder ~= nil
            and FPPlanBorder.strictFor ~= nil and FPPlanBorder.strictFor(vehicle)
        -- (02/12) plan de vigne d'une version plus ancienne (réglage de la ligne changé) : pas repris tel quel, recalculé
        -- et repris là où il est (sinon la reprise au bouton rejouait l'ancienne ligne)
        local vineOld = not taken and not strictOld and ADFieldWorkMode.vineStale(plan)
        if vineOld then
            trace("%s : plan « %s » : plan de vigne version %s, version actuelle %s : recalculé, reprise sur place", nameOf(vehicle),
                tostring(opts.key), tostring(plan.vineGen or 1), tostring(FPPlanVines.PLAN_VERSION))
            opts.index = nil
            taken = true
            ctx.recalcHere = true
        elseif taken then
            trace("%s : part %s du plan « %s » reprise par un autre tracteur ou finie : la part est recherchée de nouveau",
                nameOf(vehicle), tostring(opts.vid), tostring(opts.key))
            opts.index = nil
        elseif strictOld then
            trace("%s : réglage Strict, plan « %s » fait avec la bordure hors champ : recalculé dans le champ seul", nameOf(vehicle), tostring(opts.key))
            opts.index = nil
            taken = true
            ctx.recalcHere = true -- [Reprise-recalcul-sur-place 1.5.2.2] plan refait en cours de travail : reprise là où il est
        elseif plan ~= nil and plan.perVehicle ~= nil and plan.perVehicle[part] ~= nil and ADFieldWorkMode.jobs[opts.key] == nil then
            ctx.key, ctx.vid, ctx.ready = opts.key, opts.vid, true
            ctx.teamSize = #(settings ~= nil and settings.vehicles or { 1 })
            ctx.slot = settings ~= nil and slotOf(settings, part) or 1
            if settings ~= nil then
                settings.fpWork = settings.fpWork or { assign = {}, order = {}, progress = {}, done = {} }
                settings.fpWork.assign = settings.fpWork.assign or {}
                settings.fpWork.assign[uid] = opts.vid
            end
            return true
        end
        if not taken then
            trace("%s : plan « %s » introuvable à la reprise : la part est recherchée de nouveau (point %s gardé)", nameOf(vehicle),
                tostring(opts.key), tostring(opts.index))
            -- [FP-DEBUT Reprise-recalcul-sur-place 1.5.2.2]
            -- (1/12 20h06, 728 Vario + Momentum 18, champ 52, Strict) plan introuvable à la reprise, recalculé : plan
            -- neuf sans avancement -> « champ pas commencé », départ au point 1/2250 alors qu'il semait. Plan refait en
            -- cours de travail : reprise impérativement là où il est (point du plan le plus proche, voir StartPoint).
            ctx.recalcHere = true
            opts.index = nil -- point de l'ancien plan : sans sens dans le nouveau
            -- [FP-FIN Reprise-recalcul-sur-place 1.5.2.2]
        end
    end
    -- 2) calcul en cours où ce tracteur a déjà sa part (équipe formée par le premier arrivé)
    for key, j in pairs(ADFieldWorkMode.jobs) do
        local vid = j.settings.fieldId == ctx.fieldId and j.settings.fpWork.assign[uid] or nil
        if vid ~= nil then
            ctx.key, ctx.vid, ctx.ready = key, vid, false
            ctx.teamSize, ctx.slot = #j.settings.vehicles, slotOf(j.settings, partOf(j.settings.fpWork, vid))
            trace("%s : champ %s : part %s du plan « %s » en cours de calcul", nameOf(vehicle), ctx.fieldId, vid, key)
            return true
        end
    end
    -- 3) part déjà attribuée dans un plan rangé
    if assigned ~= nil and FPPlanBorder ~= nil and FPPlanBorder.strictFor ~= nil and FPPlanBorder.strictFor(vehicle) then
        local _, st = FPPlanStore.get(assigned.key)
        if st ~= nil and st.borderFree ~= "strict" then
            assigned = nil -- (28/11) réglage Strict, plan rangé fait avec la bordure hors champ : recalculé plus bas
        end
    end
    if assigned ~= nil and ADFieldWorkMode.vineStale(FPPlanStore.get(assigned.key)) then
        trace("%s : plan « %s » : plan de vigne d'une version plus ancienne : recalculé", nameOf(vehicle), tostring(assigned.key))
        assigned = nil
        ctx.recalcHere = true
    end
    if assigned ~= nil then
        ctx.key, ctx.vid, ctx.ready, ctx.slot, ctx.teamSize = assigned.key, assigned.vid, true, assigned.slot, assigned.teamSize
        return true
    end
    -- 4) champ pris par une équipe FarmPilot dont ce tracteur ne fait pas partie (un calcul que plus personne ne
    -- fait avancer est jeté : 03/12, tracteur arrêté au bouton pendant le calcul, le champ restait pris)
    for key, j in pairs(ADFieldWorkMode.jobs) do
        if j.settings.fieldId == ctx.fieldId and j.road == nil and (g_time or 0) - (j.steppedTime or 0) > ADFieldWorkMode.ROAD_ORPHAN_MS then
            ADFieldWorkMode.jobs[key] = nil
            trace("plan « %s » : calcul abandonné (plus avancé depuis %d s) : jeté", tostring(key), math.floor(((g_time or 0) - (j.steppedTime or 0)) / 1000))
        end
    end
    for key, j in pairs(ADFieldWorkMode.jobs) do
        if j.settings.fieldId == ctx.fieldId then
            trace("%s : champ %s : plan « %s » en calcul pour une autre équipe : attente", nameOf(vehicle), ctx.fieldId, key)
            return "busy"
        end
    end
    -- (étape 8) équipe déjà au travail (ou part arrêtée) : une part dans ce qui reste, sans recalcul
    local joined, busyKey, busyBy = false, nil, nil
    if ADFieldWorkMode.joinTeam ~= nil and not ctx.road then
        joined, busyKey, busyBy = ADFieldWorkMode.joinTeam(vehicle, ctx)
    end
    if joined then
        return true
    end
    if busyKey ~= nil then
        trace("%s : champ %s déjà travaillé par %s (plan « %s »), aucune part possible pour cet outil : attente", nameOf(vehicle),
            ctx.fieldId, tostring(busyBy), tostring(busyKey))
        return "busy"
    end
    for _, v in pairs(allVehicles()) do
        local m = v ~= vehicle and autonomousModeOf(v) or nil
        local c = m ~= nil and m.fieldWorkCtx or nil
        if c ~= nil and c.fieldId == ctx.fieldId and v.ad.stateModule:isActive() then
            trace("%s : champ %s déjà travaillé par %s (plan « %s ») : attente", nameOf(vehicle), ctx.fieldId, nameOf(v), tostring(c.key))
            return "busy"
        end
    end
    -- 5) nouvelle équipe : plan rangé de même géométrie repris, sinon calcul
    local slots = ADFieldWorkMode.team(vehicle, ctx.profile, ctx.fieldNum)
    local rawTools, ids = {}, {}
    for i, s in ipairs(slots) do
        rawTools[i] = s.tool
        ids[i] = s.id
    end
    local key = FPPlanStore.key(ctx.fieldId, rawTools)
    local work = { assign = {}, order = {}, progress = {}, done = {} }
    for i, s in ipairs(slots) do
        work.assign[s.uid] = s.id
        work.order[i] = s.uid
    end
    ctx.key, ctx.vid, ctx.slot, ctx.teamSize = key, ids[1], 1, #slots
    local plan, stored = FPPlanStore.get(key)
    local reuse = plan ~= nil and stored ~= nil and type(stored.vehicles) == "table" and #stored.vehicles == #slots
        and not (FPPlanShown ~= nil and FPPlanShown.staleBorder(key, stored)) -- (17/11) plan fait avec l'ancienne bordure : recalculé
        and not (FPPlanStale ~= nil and not FPPlanStale.reusable(key, plan, stored, ctx.fieldId, boundary)) -- (18/11) autre contour : recalculé
    -- (28/11) réglage Strict et plan rangé fait avec la bordure de 6 m (demi-tours hors champ possibles) : recalculé
    if reuse and stored.borderFree ~= "strict" and FPPlanBorder ~= nil and FPPlanBorder.strictFor ~= nil and FPPlanBorder.strictFor(slots) then
        trace("%s : champ %s : réglage Strict, plan « %s » fait avec la bordure hors champ : recalculé dans le champ seul", nameOf(vehicle), ctx.fieldId, key)
        reuse = false
    end
    for i, s in ipairs(slots) do
        local v = reuse and stored.vehicles[i] or nil
        if v == nil or v.id ~= s.id or not same(v.width, s.profile.width) or not same(v.offsetX, s.profile.offsetX or 0)
            or plan.perVehicle == nil or plan.perVehicle[s.id] == nil then
            reuse = false
        end
    end
    local names = {}
    for _, s in ipairs(slots) do
        names[#names + 1] = string.format("%s (%s, %.1f m)", nameOf(s.vehicle), s.id, tonumber(s.profile.width) or 0)
    end
    local entry, entryName = FPPlanPreview.findEntry(vehicle, ctx.fieldNum, boundary)
    local settings, input
    if FPPlanShown ~= nil then
        local kept = FPPlanStale ~= nil and FPPlanStale.storedFor ~= nil and FPPlanStale.storedFor(key, stored) or stored -- (28/11) plan périmé jeté : ses réglages
        settings, input = FPPlanShown.newInput(ctx.fieldNum, slots, entry, boundary, field, kept) -- (17/11) réglages de la fenêtre gardés
    else
        settings = ADFieldWorkMode.makeSettings(ctx.fieldNum, slots, entry)
        input = ADFieldWorkMode.makeInput(boundary, settings, FPPlanPreview.makeOutside(field, nil, settings.borderFree == "strict"))
        input.islands = FPFieldGround ~= nil and FPFieldGround.islandsOf ~= nil and FPFieldGround.islandsOf(field) or {} -- [FP plan-ilots]
    end
    if reuse and FPPlanStale ~= nil and not FPPlanStale.sameInput(key, plan, stored, input) then
        reuse = false -- (18/11) plan pas commencé, entrée du calcul changée (arrivée, sens des tours) : refait, voir FieldPlanStale.lua
    end
    if reuse and ctx.road then
        ctx.ready = true -- (1/12) pendant la route : plan rangé laissé tel quel, repris à l'arrivée
        return true
    end
    if reuse then
        local old = stored.fpWork
        local sameTeam = old ~= nil and old.assign ~= nil and not (ADFieldWorkMode.allDone ~= nil and ADFieldWorkMode.allDone(old, plan))
        if sameTeam then
            for u, id in pairs(work.assign) do
                if old.assign[u] ~= id then
                    sameTeam = false
                end
            end
        end
        if not sameTeam then
            stored.fpWork = work
        end
        ctx.ready = true
        trace("champ %s : plan rangé « %s » repris pour %s%s", ctx.fieldId, key, table.concat(names, ", "), sameTeam and "" or " (nouvelle attribution)")
        return true
    end
    settings.fpWork = work
    if FPPlanStale ~= nil then FPPlanStale.note(settings, boundary) end -- (18/11) empreinte du contour, voir FieldPlanStale.lua
    local okJ, job = FarmPilotCall(FPPlan.newJob, input)
    if not okJ or job == nil then
        trace("champ %s : calcul du plan impossible (%s)", ctx.fieldId, tostring(job))
        return nil
    end
    ADFieldWorkMode.jobs[key] = { job = job, settings = settings, frames = 0, road = ctx.road and (g_time or 0) or nil, steppedTime = g_time or 0 }
    ctx.ready = false
    trace("champ %s : nouveau plan « %s », %d fourrière(s) %s, entrée %s, véhicules dans l'ordre d'arrivée : %s", ctx.fieldId, key,
        settings.headlandCount, settings.headlandFirst and "avant" or "après",
        entry ~= nil and string.format("%s (%.0f, %.0f)", tostring(entryName), entry.x, entry.z) or "inconnue", table.concat(names, ", "))
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (1/12) Plan calculé pendant la route vers le champ (hook AutonomousMode:monitorTasks, à chaque image tant que le
-- tracteur roule vers sa destination). Dès que le champ du marqueur de destination a son contour, la part de ce
-- tracteur est cherchée comme à l'arrivée (placeInPlan, sans rejoindre une équipe ni toucher un plan rangé) : un
-- nouveau plan est calculé en roulant (un pas par image). À l'arrivée, placeInPlan retrouve le calcul en cours (étape
-- 2) ou le plan rangé (étape 5). Rien n'est fait si le champ a déjà un travail en cours, une part pour ce tracteur ou
-- un calcul d'une autre équipe. Un calcul laissé en route (tracteur arrêté, autre destination) est jeté
-- (purgeRoadJobs) : il ne bloque jamais le champ.
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.ROAD_KINDS = { sol = true, semis = true, traitement = true, fumier = true, rouleau = true, broyeur = true, taille = true }
ADFieldWorkMode.ROAD_RETRY_MS = 2000  -- ms entre deux essais tant que le contour du champ n'est pas prêt
ADFieldWorkMode.ROAD_ORPHAN_MS = 5000 -- ms sans pas de calcul : le calcul commencé en route est jeté

function ADFieldWorkMode.purgeRoadJobs()
    local now = g_time or 0
    for key, j in pairs(ADFieldWorkMode.jobs) do
        if j.road ~= nil and now - j.road > ADFieldWorkMode.ROAD_ORPHAN_MS then
            ADFieldWorkMode.jobs[key] = nil
            trace("plan « %s » : calcul commencé pendant la route laissé en plan (tracteur arrêté ou autre destination) : jeté", tostring(key))
        end
    end
end

-- le champ a un plan rangé commencé et pas fini (une équipe y travaille ou s'y est arrêtée)
local function fieldHasWork(fieldId)
    for _, e in pairs(entries()) do
        local s = e.settings
        local work = s ~= nil and s.fieldId == fieldId and s.fpWork or nil
        if work ~= nil and e.plan ~= nil and next(work.progress or {}) ~= nil
            and not (ADFieldWorkMode.allDone ~= nil and ADFieldWorkMode.allDone(work, e.plan)) then
            return true
        end
    end
    return false
end

function ADFieldWorkMode.roadPrepare(mode)
    local vehicle = mode.vehicle
    if vehicle == nil or vehicle.ad == nil or not vehicle.isServer or not ADFieldWorkMode.available() then
        return
    end
    local sm = vehicle.ad.stateModule
    local marker = sm ~= nil and sm.getFirstMarker ~= nil and sm:getFirstMarker() or nil
    local task = mode.driveToDestinationTask
    if marker == nil or marker.id == nil or task == nil or task.destinationID ~= marker.id then
        return -- pas en route vers le marqueur du champ
    end
    local now = g_time or 0
    local rp = mode.fpRoad
    if rp == nil or rp.marker ~= marker.id then
        rp = { marker = marker.id, nextTry = 0 }
        mode.fpRoad = rp
    end
    -- calcul en cours : un pas par image
    if rp.key ~= nil then
        local j = ADFieldWorkMode.jobs[rp.key]
        if j == nil then
            rp.key, rp.done = nil, true
            return
        end
        if j.road ~= nil then
            j.road = now
        end
        local res = ADFieldWorkMode.stepJob(rp.key)
        if res ~= "wait" then
            trace("%s : plan « %s » calculé pendant la route : %s", nameOf(vehicle), tostring(rp.key), tostring(res))
            rp.key, rp.done = nil, true
        end
        return
    end
    if rp.done or now < rp.nextTry then
        return
    end
    rp.nextTry = now + ADFieldWorkMode.ROAD_RETRY_MS
    local setting = ADFieldWorkMode.sourceSetting()
    if setting == ADFieldWorkMode.SOURCE_CP or (setting ~= ADFieldWorkMode.SOURCE_FP and ADFieldWorkMode.cpInstalled()) then
        rp.done = true -- source du parcours pas encore sûre : décidé à l'arrivée
        return
    end
    local profile = ADFieldWorkMode.soilProfile(vehicle)
    if profile == nil or not ADFieldWorkMode.ROAD_KINDS[profile.kind] or FPFieldGround == nil or FPFieldGround.fieldById == nil
        or FPFieldGround.mustWait == nil then
        rp.done = true
        return
    end
    local nums = ADAutonomousManager.markerFieldNumbers(vehicle)
    local field = nums ~= nil and #nums == 1 and FPFieldGround.fieldById(nums[1]) or nil
    if field == nil then
        rp.done = true -- marqueur sans numéro de champ, ou plusieurs champs : décidé à l'arrivée
        return
    end
    if FPFieldGround.mustWait(field, 0) then
        return -- contour pas prêt : nouvel essai plus tard
    end
    local fieldNum = ADAutonomousManager.fieldNumber(field)
    local boundary = ADFieldWorkMode.boundaryOf(field)
    if fieldNum == nil or boundary == nil or #boundary < 3 then
        rp.done = true
        return
    end
    local fieldId, uid = tostring(fieldNum), ADFieldWorkMode.uidOf(vehicle)
    if FPPlanPreview.findEntry(vehicle, fieldNum, boundary) == nil or fieldHasWork(fieldId)
        or ADFieldWorkMode.findAssigned(fieldId, uid, profile) ~= nil then
        rp.done = true -- entrée inconnue, travail en cours ou part déjà attribuée : décidé à l'arrivée
        return
    end
    local ctx = { fieldId = fieldId, fieldNum = fieldNum, field = field, profile = profile, uid = uid, road = true }
    local found = ADFieldWorkMode.placeInPlan(vehicle, ctx, field, boundary, {}, nil)
    if found == true and not ctx.ready and ctx.key ~= nil and ADFieldWorkMode.jobs[ctx.key] ~= nil then
        rp.key = ctx.key
        trace("%s : en route vers le champ %s : plan « %s » calculé en roulant", nameOf(vehicle), fieldId, tostring(ctx.key))
    else
        rp.done = true
        trace("%s : en route vers le champ %s : pas de calcul d'avance (%s)", nameOf(vehicle), fieldId,
            found == true and "plan déjà rangé" or tostring(found))
    end
end
