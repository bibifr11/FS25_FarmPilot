-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkTraffic.lua
-- Mode Autonome, plusieurs tracteurs sur un champ : attente sur les fourrières (17/11/2026).
--
-- Règles :
-- - Seulement entre tracteurs du même plan (même champ, même équipe) ; les autres obstacles restent ceux de la tâche
--   (FieldWorkTaskObstacle.lua).
-- - Chaque tracteur a une phase : « ligne » (outil baissé, loin du bout), « bout » (outil baissé, à moins de
--   LOOKAHEAD m de la levée), « manœuvre » (outil levé : demi-tour, liaison, approche). Zone d'un tracteur en bout ou
--   en manœuvre = ses points (outil et tracteur) jusqu'au début de la ligne suivante : là où il va tourner.
-- - Priorité : manœuvre > ligne > bout ; entre deux tracteurs en bout : ordre d'arrivée dans l'équipe. Un tracteur en
--   bout attend (tâche en pause, outil baissé, à l'arrêt) quand un tracteur de plus haute priorité est dans sa zone,
--   ou quand leurs zones se touchent (CLEAR m + demi-largeurs). Jamais d'arrêt en pleine manœuvre : une fois le
--   demi-tour commencé, il est fini.
-- - Reprise quand c'est libre depuis RESUME_DELAY ms ; au-delà de MAX_WAIT ms d'attente, reprise quand même (la tâche
--   garde ses arrêts d'obstacle) : jamais deux tracteurs bloqués l'un par l'autre.
-- - Contrôle tous les CHECK_PERIOD ms (petits PC). Traces privées « [FP-Plan] ».
--
-- Branché par : AutonomousFieldWork.lua (wrapTask : ADFieldWorkMode.traffic avant chaque pas de la tâche).
-- Chargé par register.lua après AutonomousFieldWorkShare.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.TRAFFIC = {
    LOOKAHEAD = 10,       -- m avant la levée : la manœuvre à venir est regardée
    CLEAR = 4,            -- m de marge entre deux tracés (en plus des demi-largeurs d'outil)
    ZONE_POINTS = 80,     -- points au plus dans une zone
    CHECK_PERIOD = 250,   -- ms entre deux contrôles
    RESUME_DELAY = 1000,  -- ms de voie libre avant de repartir
    MAX_WAIT = 60000,     -- ms d'attente au plus
    PAUSE_STATES = { rang = true, work = true }, -- états de la tâche où l'on peut s'arrêter (sur une ligne)
    TURN_STATES = { manoeuvre = true, recul = true, liaison = true },
}
local T = ADFieldWorkMode.TRAFFIC
local PRIORITY = { manoeuvre = 3, ligne = 2, bout = 1 }

local trace = ADFieldWorkMode.trace
local nameOf = ADFieldWorkMode.nameOf

-- ------------------------------------------------------------------------------------------------------------
-- Outils (pur calcul)
-- ------------------------------------------------------------------------------------------------------------
-- outil baissé entre le point i - 1 et le point i (dernier drapeau avant i)
function ADFieldWorkMode.toolDownAt(wps, i)
    for j = math.min(i - 1, #wps), 1, -1 do
        local w = wps[j]
        if w.raise then
            return false
        end
        if w.lower then
            return true
        end
    end
    return false
end

local function dist(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2)
end

-- phase et zone d'un tracteur au point visé i ; stateName = état de la tâche (facultatif)
function ADFieldWorkMode.trafficPhase(wps, i, stateName, lookahead)
    local n = #wps
    if n == 0 or i > n then
        return "ligne", nil
    end
    i = math.max(1, i)
    local down = ADFieldWorkMode.toolDownAt(wps, i)
    local phase = "manoeuvre"
    local startZone = i
    if down and not (stateName ~= nil and T.TURN_STATES[stateName]) then
        -- distance jusqu'à la levée
        local d, j = 0, i
        while j <= n and not wps[j].raise do
            if j > i then
                d = d + dist(wps[j - 1], wps[j])
            end
            j = j + 1
        end
        if j > n then
            return "ligne", nil
        end
        if j > i then
            d = d + dist(wps[j - 1], wps[j])
        end
        if d > (lookahead or T.LOOKAHEAD) then
            return "ligne", nil
        end
        phase = "bout"
        startZone = j
    end
    -- zone : jusqu'au début de la ligne suivante (inclus)
    local zone = {}
    local k = startZone
    while k <= n and #zone < T.ZONE_POINTS do
        local w = wps[k]
        zone[#zone + 1] = { x = w.x, z = w.z }
        if w.tx ~= nil and w.tz ~= nil then
            zone[#zone + 1] = { x = w.tx, z = w.tz }
        end
        if k > startZone and w.lower then
            break
        end
        k = k + 1
    end
    return phase, zone
end

local function nearZone(zone, p, clear)
    for _, q in ipairs(zone or {}) do
        if dist(p, q) < clear then
            return true
        end
    end
    return false
end

local function zonesTouch(a, b, clear)
    if a == nil or b == nil then
        return false
    end
    for _, p in ipairs(a) do
        if nearZone(b, p, clear) then
            return true
        end
    end
    return false
end

local function priority(t)
    return PRIORITY[t.phase] or 2
end

-- me / others = { phase, zone, pos = {x, z}, rank, width, name } ; renvoie « wait », raison ou « go »
function ADFieldWorkMode.trafficDecide(me, others)
    if me.phase ~= "bout" then
        return "go"
    end
    for _, o in ipairs(others) do
        local higher = priority(o) > priority(me) or (priority(o) == priority(me) and (o.rank or 99) < (me.rank or 99))
        if higher then
            local clear = T.CLEAR + ((me.width or 0) + (o.width or 0)) / 2
            if o.pos ~= nil and nearZone(me.zone, o.pos, clear) then
                return "wait", string.format("%s dans la zone de manœuvre (%s)", tostring(o.name), o.phase)
            end
            if zonesTouch(me.zone, o.zone, clear) then
                return "wait", string.format("%s va manœuvrer au même bout (%s)", tostring(o.name), o.phase)
            end
        end
    end
    return "go"
end

-- ------------------------------------------------------------------------------------------------------------
-- Lien avec le jeu
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.vehiclePos(v)
    local node = v.components ~= nil and v.components[1] ~= nil and v.components[1].node or v.rootNode
    if node == nil or getWorldTranslation == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(node)
    return { x = x, z = z }
end

local function rankOf(work, uid)
    for i, u in ipairs(work ~= nil and work.order or {}) do
        if u == uid then
            return i
        end
    end
    return 99
end

local function stateOf(task)
    if task == nil or task.getState == nil then
        return nil
    end
    local ok, s = pcall(task.getState, task)
    return ok and s or nil
end

-- description d'un tracteur au travail pour la décision
local function describe(ctx, work)
    local task = ctx.task
    local state = stateOf(task)
    local wps = task ~= nil and task.wps or nil
    if wps == nil then
        local plan = FPPlanStore.get(ctx.key)
        local pv = plan ~= nil and plan.perVehicle ~= nil and plan.perVehicle[ctx.part or ctx.vid] or nil
        wps = pv ~= nil and pv.waypoints or {}
    end
    local phase, zone = ADFieldWorkMode.trafficPhase(wps, ctx.index or 1, state)
    local v = ctx.mode ~= nil and ctx.mode.vehicle or nil
    return { phase = phase, zone = zone, pos = v ~= nil and ADFieldWorkMode.vehiclePos(v) or nil, rank = rankOf(work, ctx.uid),
        width = ctx.profile ~= nil and tonumber(ctx.profile.width) or 0, name = nameOf(v), state = state }
end

-- autres tracteurs au travail sur le même plan
local function teammates(ctx)
    local list = {}
    local vehicles = g_currentMission ~= nil and g_currentMission.vehicleSystem ~= nil and g_currentMission.vehicleSystem.vehicles or {}
    for _, v in pairs(vehicles) do
        local m = ADFieldWorkMode.autonomousModeOf ~= nil and ADFieldWorkMode.autonomousModeOf(v) or nil
        local c = m ~= nil and m.fieldWorkCtx or nil
        if c ~= nil and c ~= ctx and c.key == ctx.key and m.fieldWorkStage == "work" and not c.ended and v.ad.stateModule:isActive() then
            list[#list + 1] = c
        end
    end
    return list
end

local function release(ctx, task, why)
    ctx.trafficWait = nil
    if task.resume ~= nil then
        task:resume()
    end
    trace("%s : fourrière libre, reprise (%s)", nameOf(ctx.mode ~= nil and ctx.mode.vehicle or nil), why)
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale (avant chaque pas de la tâche)
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.traffic(ctx, task, dt)
    if ctx.ended or task == nil then
        return
    end
    local now = g_time or 0
    local w = ctx.trafficWait
    if w == nil and ctx.trafficAt ~= nil and now >= ctx.trafficAt and now - ctx.trafficAt < T.CHECK_PERIOD then
        return
    end
    ctx.trafficAt = now
    local others = teammates(ctx)
    if #others == 0 then
        if w ~= nil then
            release(ctx, task, "plus aucun autre tracteur au travail")
        end
        return
    end
    local _, settings = FPPlanStore.get(ctx.key)
    local work = settings ~= nil and settings.fpWork or nil
    local me = describe(ctx, work)
    if w ~= nil then
        me.phase = "bout" -- en attente : toujours au bout de sa ligne
        if me.zone == nil then
            local _, zone = ADFieldWorkMode.trafficPhase(task.wps or {}, ctx.index or 1, "rang", math.huge)
            me.zone = zone
        end
    end
    local list = {}
    for _, c in ipairs(others) do
        list[#list + 1] = describe(c, work)
    end
    local decision, why = ADFieldWorkMode.trafficDecide(me, list)
    if w == nil then
        local ignoring = ctx.trafficIgnoreUntil ~= nil and now < ctx.trafficIgnoreUntil
        if decision == "wait" and not ignoring and (me.state == nil or T.PAUSE_STATES[me.state]) then
            ctx.trafficWait = { since = now, clearSince = nil, why = why }
            if task.pause ~= nil then
                task:pause()
            end
            trace("%s : bout de ligne au point %s : attente, %s", me.name, tostring(ctx.index), tostring(why))
        end
        return
    end
    if now - w.since >= T.MAX_WAIT then
        ctx.trafficIgnoreUntil = now + T.MAX_WAIT
        release(ctx, task, string.format("attente de %d s dépassée", math.floor(T.MAX_WAIT / 1000)))
        return
    end
    if decision == "go" then
        w.clearSince = w.clearSince or now
        if now - w.clearSince >= T.RESUME_DELAY then
            release(ctx, task, string.format("après %.0f s", (now - w.since) / 1000))
        end
    else
        w.clearSince = nil
    end
end
