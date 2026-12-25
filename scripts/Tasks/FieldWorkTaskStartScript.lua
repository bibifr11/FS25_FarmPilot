-- ============================================================================================================
-- FarmPilot : FieldWorkTaskStartScript.lua
-- Arracheuse : SCRIPT DE DÉBUT, lié au point de début du plan (repère planStart, FieldPlanCourse.lua).
-- Dès que la tâche reçoit le point de début (premier départ de la part, rien de fait), le dégagement de l'entrée est
-- calculé en direct depuis le marqueur d'entrée, puis conduit ; ensuite le plan part de son point de début.
--
-- Dessin du dégagement (simulation du 13/12, entree-arracheuse-pleine-champ56-1312.png), calcul repris de
-- FPPlanOrder.entryRoot :
-- - 2 couloirs droits dans l'axe du marqueur d'entrée (dernier tronçon de la route d'accès) ;
-- - puis 4 bandes le long du bord, chacune faite jusqu'aux couloirs ;
-- - avance arracheur baissé, recul toujours en ligne droite ;
-- - côté du dessin = côté où part le 1er tour depuis l'entrée : départ à droite, dessin à droite ; départ à gauche,
--   dessin à gauche ; jamais de l'autre côté ;
-- - points en avant = arracheur (coupe, repère avant), points en recul = tracteur (comme au plan d'avant) ;
-- - à la fin : rejoint le point de début du plan (startJoin, raccord calculé sur place).
-- Pas la place, pas de contour ou pas de marqueur : pas de dégagement, départ habituel, une ligne au journal.
-- HUD : « Dégagement de l'entrée ». Journal privé [FP-Plan].
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask:update et :getInfoText.
-- Chargé par register.lua après FieldWorkTaskStartClear.lua (son nettoyage de départ n'est pas fait pour l'arracheuse
-- quand ce script prend la main).
-- ============================================================================================================

FieldWorkTaskStartScript = {}
local SS = FieldWorkTaskStartScript

SS.HUD_TEXT = "Dégagement de l'entrée"
SS.GO_ON_MAX = 15      -- [FP arracheuse-entree-zone] m du 1er tour déjà faits au plus pour continuer sans raccord
SS.OBST_HALF = 2       -- m : demi-largeur de la sonde des obstacles fixes (comme au plan)
SS.NO_DRIVE = { calcul = true, depli = true, pause = true, carburant = true, fini = true, fin = true, vide = true }

local abs, max, sqrt = math.abs, math.max, math.sqrt

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function F()
    return FieldWorkTaskFollow
end

local function PK()
    return FieldWorkTaskPocket
end

-- distance tracteur -> arracheur (repère avant de la machine)
local function toolAhead(task)
    local g = task.geo
    local p = g.profile or (task.opts ~= nil and task.opts.profile) or {}
    local fm = tonumber(p.frontMarker)
    if fm ~= nil and fm > 0.5 then
        return fm
    end
    return max(0, -(g.behind or 0))
end

-- points arracheur (avant) -> points tracteur : reculés de la distance tracteur -> arracheur, dans le sens de marche
local function tractorLine(pts, ahead)
    local out = {}
    for i, p in ipairs(pts) do
        local a = pts[i - 1] or p
        local b = pts[i + 1] or p
        if i == 1 then
            a = p
        end
        local hx, hz, l = F().norm(b.x - a.x, b.z - a.z)
        if l == nil or l < 1e-3 then
            hx, hz = out[#out] ~= nil and out[#out].hx or 0, out[#out] ~= nil and out[#out].hz or 0
        end
        out[#out + 1] = { x = p.x - hx * ahead, z = p.z - hz * ahead, hx = hx, hz = hz }
    end
    return out
end

-- passes de FPPlanOrder.entryRoot (liste de points du constructeur) -> étapes : avance (levé hors du champ, baissé
-- dans le champ), levée, recul droit
local function toSteps(wps, ahead)
    local steps = { { op = "stop" } }
    local i, n, k = 1, #wps, 0
    while i <= n do
        local rev = wps[i].reverse == true
        local run = {}
        while i <= n and (wps[i].reverse == true) == rev do
            run[#run + 1] = wps[i]
            i = i + 1
        end
        if rev then
            -- recul : points tracteur, depuis le dernier point d'avance
            local pts = {}
            local last = steps[#steps].lastTractor
            if last ~= nil then
                pts[1] = { x = last.x, z = last.z }
            end
            for _, p in ipairs(run) do
                pts[#pts + 1] = { x = p.x, z = p.z }
            end
            if #pts >= 2 then
                steps[#steps + 1] = { op = "drive", reverse = true, label = string.format("recul droit %d", k), pts = pts }
                steps[#steps + 1] = { op = "stop" }
            end
        else
            k = k + 1
            local line = tractorLine(run, ahead)
            -- arracheur levé jusqu'au premier point dans le champ (kind « entry »), baissé ensuite
            local first = nil
            for j, p in ipairs(run) do
                if p.kind == "entry" or p.lower then
                    first = j
                    break
                end
            end
            first = first or 1
            if first > 1 then
                local pre = {}
                for j = 1, first do
                    pre[#pre + 1] = line[j]
                end
                steps[#steps + 1] = { op = "raise" }
                steps[#steps + 1] = { op = "drive", reverse = false, label = string.format("passe %d jusqu'au champ", k), pts = pre }
                steps[#steps + 1] = { op = "stop" }
            end
            local work = {}
            for j = first, #line do
                work[#work + 1] = line[j]
            end
            steps[#steps + 1] = { op = "lower" }
            if #work >= 2 then
                steps[#steps + 1] = { op = "drive", reverse = false, harvest = true, label = string.format("passe %d", k), pts = work }
            end
            steps[#steps + 1] = { op = "stop" }
            steps[#steps + 1] = { op = "raise", lastTractor = line[#line] }
        end
    end
    return steps, k
end

-- dégagement calculé en direct ; nil + raison si impossible
function SS.build(task)
    local g = task.geo
    local plan = task.plan or {}
    local O = FPPlanOrder
    if O == nil or O.entryRoot == nil or O.newBuilder == nil then
        return nil, "calcul du dégagement absent"
    end
    if type(plan.boundary) ~= "table" or #plan.boundary < 3 then
        return nil, "pas de contour du champ dans le plan"
    end
    if type(plan.entry) ~= "table" or tonumber(plan.entry.x) == nil then
        return nil, "pas de marqueur d'entrée dans le plan"
    end
    local ring = type(plan.headlands) == "table" and plan.headlands[1] or nil
    if type(ring) ~= "table" or #ring < 3 then
        return nil, "pas de 1er tour dans le plan (sens de départ inconnu)"
    end
    local W = g.width or 0
    if W < 1 then
        return nil, "largeur de coupe inconnue"
    end
    local ahead = toolAhead(task)
    local p = g.profile or {}
    local bld = O.newBuilder()
    bld.job = {
        obstacleAt = FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil and function(x, z, half)
            return FPPlanBorder.obstacleAt(x, z, half or SS.OBST_HALF)
        end or nil,
    }
    bld.vehicle = { frontMarker = tonumber(p.frontMarker) or ahead, backMarker = tonumber(p.backMarker), width = W }
    bld.width = W
    local R = PK().turnRadius(task) * (O.ROOT_R_K or 1)
    local okCall, ok = pcall(O.entryRoot, bld, plan.boundary, plan.entry, W, R, ring, true)
    if not okCall then
        return nil, "erreur du calcul : " .. tostring(ok)
    end
    if not ok or #bld.wps < 2 then
        return nil, "pas la place pour les couloirs et les bandes ici"
    end
    local steps, passes = toSteps(bld.wps, ahead)
    local x, z = task.io:tractorPose()
    local first = nil
    for _, st in ipairs(steps) do
        if st.pts ~= nil then
            first = st.pts[1]
            break
        end
    end
-- [FP-DEBUT arracheuse-degagement-place]
    -- passes en avant (points arracheur) : places possibles pour une benne (SS.parkFree)
    local runs, run = {}, nil
    for _, w in ipairs(bld.wps) do
        if w.reverse ~= true and (w.kind == "entry" or w.lower) then
            run = run or {}
            run[#run + 1] = { x = w.x, z = w.z }
        elseif run ~= nil then
            runs[#runs + 1] = run
            run = nil
        end
    end
    if run ~= nil then
        runs[#runs + 1] = run
    end
-- [FP-FIN arracheuse-degagement-place]
    return { wps = bld.wps, runs = runs, steps = steps, i = 1, passes = passes, points = #bld.wps, ahead = ahead, R = R, width = W,
        start = task.io:now(), gap = first ~= nil and sqrt((first.x - x) ^ 2 + (first.z - z) ^ 2) or -1 }
end

-- [FP-DEBUT arracheuse-degagement-place]
-- (19/12) place d'une benne : rectangle sans culture debout (petites plaques oubliées et bande du bord comptées
-- libres, comme les bennes : FieldParkModule.lua), au milieu d'une passe du dessin, dans son axe
SS.PARK_HALF_W = 1.75  -- m : demi-largeur de la place d'une benne
SS.PARK_HALF_L = 8     -- m : demi-longueur (tracteur + benne)
function SS.parkFree(built)
    local P = ADFieldPark
    if P == nil or P.hasGrowingCrop == nil or P.getOutline == nil then
        return false, "lecture du sol absente"
    end
    local why = "aucune passe assez longue"
    for _, run in ipairs(built.runs or {}) do
        local a, b = run[1], run[#run]
        local dx, dz, l = F().norm(b.x - a.x, b.z - a.z)
        if l ~= nil and l >= 2 * SS.PARK_HALF_L then
            local cx, cz = (a.x + b.x) / 2, (a.z + b.z) / 2
            local free = true
            local cache = {}
            for _, p in ipairs(P.getOutline(cx, cz, dx, dz, SS.PARK_HALF_W, SS.PARK_HALF_L)) do
                local okC, crop, fruit = pcall(P.hasGrowingCrop, p[1], p[2])
                if okC and crop then
                    local island = P.isCropIsland ~= nil and P.isCropIsland(fruit, p[1], p[2], cache)
                    local fringe = P.isBorderFringe ~= nil and P.isBorderFringe(p[1], p[2])
                    if not island and not fringe then
                        free = false
                        why = string.format("culture debout en (%.1f, %.1f)", p[1], p[2])
                        break
                    end
                end
            end
            if free then
                return true, { x = cx, z = cz }
            end
        end
    end
    return false, why
end

-- (19/12) premier morceau outil baissé du plan, depuis le point 1, où la culture est encore debout (même lecture que
-- ADFieldWorkMode.nearestUncutStart) ; nil si la culture est illisible ou rien n'est debout
function SS.firstUncut(wps, from) -- [FP arracheuse-degagement-plan] from : premier point regardé (1 par défaut)
    local crop = PathFinderModule ~= nil and PathFinderModule.getMapCropAt or nil
    if crop == nil or type(wps) ~= "table" then
        return nil
    end
    local probe = (ADFieldWorkMode ~= nil and ADFieldWorkMode.UNCUT_PROBE) or 2
    local down = false
    for i = from or 1, #wps - 1 do
        local w, n = wps[i], wps[i + 1]
        if w.lower then down = true end
        if w.raise then down = false end
        if down and not w.reverse and not n.reverse then
            local sx, sz = n.x - w.x, n.z - w.z
            local sl = sqrt(sx * sx + sz * sz)
            if sl > 0.01 then
                local t = math.min(probe, sl / 2) / sl
                local ok, c = pcall(crop, w.x + sx * t, w.z + sz * t)
                if ok and type(c) == "number" and c ~= 0 then
                    return i
                end
            end
        end
    end
    return nil
end
-- [FP-FIN arracheuse-degagement-place]

-- rend la main au plan : point de début (raccord calculé sur place)
local function handback(task, c)
    task.startScript = nil
-- [FP-DEBUT arracheuse-degagement-place]
    -- (19/12) reprise au premier point du plan (depuis le point 1) où la culture est encore debout : rien d'oublié
    -- entre le point 1 et le point de départ ; culture illisible ou tout arraché : point de début du plan (comme avant)
    local k = SS.firstUncut(task.wps)
    local j = k ~= nil and task:joinIndexFrom(k + 1) or nil
    log("%s : dégagement de l'entrée fini (%d passes, %.0f s) : départ du plan au point %s (%s)", task:name(), c.passes,
        (task.io:now() - c.start) / 1000, tostring(j or 2), k ~= nil and "premier point avec la culture debout depuis le point 1"
        or "culture debout pas trouvée : point de début")
    task:resetDriving()
    task:startJoin(j or task:joinIndexFrom(2), nil, "après le dégagement de l'entrée")
-- [FP-FIN arracheuse-degagement-place]
end

local function runStep(task, c, dt)
    local st = c.steps[c.i]
    if st == nil then
        handback(task, c)
        return
    end
    local io = task.io
    local done = false
    if st.op == "stop" then
        io:hold(dt)
        done = abs(io:speed()) <= FieldWorkTask.STOPPED_KMH
    elseif st.op == "lower" then
        io:hold(dt)
        task:toolDown("dégagement de l'entrée", task.idx)
        done = task:toolReady()
    elseif st.op == "raise" then
        io:hold(dt)
        task:toolUp("dégagement de l'entrée", task.idx)
        done = task:toolRaised()
    elseif st.op == "drive" then
        done = PK().driveStep(task, task.harvest or {}, st, dt)
        if st.arrived and not done and st.devLogged then
            -- trop loin du tracé : arrêt du dégagement, le plan reprend (jamais de boucle)
            log("%s : dégagement de l'entrée arrêté (%s : écart au tracé) : départ du plan", task:name(), tostring(st.label))
            io:hold(dt)
            if abs(io:speed()) <= FieldWorkTask.STOPPED_KMH then
                c.i = #c.steps + 1
            end
            return
        end
        if done then
            local px, pz = io:tractorPose()
            local e = st.pts[#st.pts]
            log("%s : dégagement : %s fini, tracteur à %.1f m du bout prévu", task:name(), tostring(st.label),
                sqrt((px - e.x) ^ 2 + (pz - e.z) ^ 2))
        end
    end
    if done then
        c.i = c.i + 1
    end
end

-- signal de début de plan : premier départ, point de début pas encore quitté, plan parcours d'arracheuse
local function startSignal(task)
    local w1 = task.wps ~= nil and task.wps[1] or nil
    if w1 == nil or w1.planStart ~= true or task.plan == nil or task.plan.courseOnly ~= true then
        return false
    end
-- [FP-DEBUT arracheuse-degagement-place]
    -- (19/12, Varitron champ 56 : plan rangé périmé au rechargement, nouveau plan parti au point 6, dégagement jamais
    -- lancé) départ du nouveau plan après un plan périmé (FPPlanStale.applyStart, noté plus bas) : dégagement possible
    -- même hors du point 1 ; toute autre reprise (avancement noté) : jamais, la machine reprend exactement où elle était
    local ad = task.vehicle ~= nil and task.vehicle.ad or nil
    local staleStart = ad ~= nil and ad.fpRootStaleStart == true
    if ad ~= nil then
        ad.fpRootStaleStart = nil
    end
    if not staleStart and (task.opts == nil or task.opts.startClear ~= true or (task.startIndex or 1) > 1 or (task.idx or 2) > 2) then
        return false
    end
-- [FP-FIN arracheuse-degagement-place]
    return ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil and ADFieldWorkMode.isRootHarvester(task.vehicle, false) == true
end

-- à chaque image ; true = l'image est prise
function SS.update(task, dt)
-- [FP-DEBUT arracheuse-degagement-plan]
    -- plan qui porte déjà le dégagement de l'entrée (FieldPlanCourse.entryPoints) : plus de script de début
    if task.plan ~= nil and task.plan.entryInPlan ~= nil and task.startScript == nil and task.fpEntry == nil then
        return SS.planEntry(task)
    end
-- [FP-FIN arracheuse-degagement-plan]
    local c = task.startScript
    if c ~= nil then
        if task.state ~= "manoeuvre" then
            task:setState("manoeuvre")
        end
        runStep(task, c, dt)
        return true
    end
    if task.startScriptDone or SS.NO_DRIVE[task.state] then
        return false
    end
    task.startScriptDone = true
    if not startSignal(task) then
        return false
    end
    task.startClearDone = true -- pas de nettoyage de départ de moissonneuse en plus
    local built, why = SS.build(task)
    if built == nil then
        log("%s : point de début du plan : dégagement de l'entrée impossible (%s) : départ habituel", task:name(), tostring(why))
        return false
    end
-- [FP-DEBUT arracheuse-degagement-place]
    local free, at = SS.parkFree(built)
    if free then
        log("%s : dégagement de l'entrée pas lancé : place libre pour une benne (%.1f m x %.1f m) en (%.1f, %.1f), départ au point %d",
            task:name(), 2 * SS.PARK_HALF_W, 2 * SS.PARK_HALF_L, at.x, at.z, task.idx or 0)
        return false
    end
    log("%s : dégagement de l'entrée lancé : pas de place libre pour une benne à l'entrée (%s), point de départ %d",
        task:name(), tostring(at), task.idx or 0)
-- [FP-FIN arracheuse-degagement-place]
-- [FP-DEBUT arracheuse-degagement-trace]
    -- (19/12, champ 56 : dégagement conduit par ses propres étapes, recul en courbe, tracé jamais affiché) le tracé
    -- dessiné (points de FPPlanOrder.entryRoot, tels quels) est conduit comme le plan, par la conduite du plan
    -- (coupe en avant, tracteur en recul, rebroussements des bandes : F.analyse), et dessiné au sol comme le plan
    -- (FieldWorkTaskDraw dessine task.wps). Fini : le plan reprend (SS.entryDone)
    -- tables rangées par numéro de point (manœuvres contrôlées, angles rentrants, manœuvres essayées) : celles du plan
    -- gardées de côté, vides pendant le tracé, remises à la fin (SS.entryDone)
    task.fpEntry = { wps = task.wps, an = task.an, idx = task.idx, startIndex = task.startIndex,
        maneuverChecked = task.maneuverChecked, innerCornerOff = task.innerCornerOff, maneuverTried = task.maneuverTried }
    task.maneuverChecked, task.innerCornerOff, task.maneuverTried = {}, nil, nil
    task.wps = built.wps
    task.an = F().analyse(task.wps)
    task.idx = 2
    task:resetDriving()
    log("%s : point de début du plan reçu : DÉGAGEMENT DE L'ENTRÉE, tracé dessiné conduit comme le plan depuis (%.1f, %.1f) : %d passes, %d points, coupe %.1f m, arracheur %.1f m devant, rayon %.1f m, début à %.1f m du tracteur",
        task:name(), task.plan.entry.x, task.plan.entry.z, built.passes, built.points, built.width, built.ahead, built.R, built.gap)
    task:startJoin(task:joinIndexFrom(2), nil, "dégagement de l'entrée")
    return true
end

-- tracé du dégagement fini : le plan reprend au premier point avec la culture debout depuis le point 1 (sinon son
-- point de départ) ; true si c'était le dégagement
function SS.entryDone(task)
    local e = task.fpEntry
    if e == nil then
        return false
    end
    task.fpEntry = nil
    task.wps, task.an, task.idx, task.startIndex = e.wps, e.an, e.idx, e.startIndex
    task.maneuverChecked, task.innerCornerOff, task.maneuverTried = e.maneuverChecked or {}, e.innerCornerOff, e.maneuverTried
    task.queue = {}
    task.leg = nil
    task:resetDriving()
    local k = SS.firstUncut(task.wps)
    local j = k ~= nil and task:joinIndexFrom(k + 1) or nil
    log("%s : dégagement de l'entrée fini (tracé dessiné conduit en entier) : départ du plan au point %s (%s)", task:name(), tostring(j or e.idx),
        k ~= nil and "premier point avec la culture debout depuis le point 1" or "culture debout pas trouvée : point de départ")
    task:startJoin(j or task:joinIndexFrom(e.idx), nil, "après le dégagement de l'entrée")
    return true
end
-- [FP-FIN arracheuse-degagement-trace]

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes de FieldWorkTask (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil then
    local baseUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt)
        if not self.aborted and self.geo ~= nil and self.io ~= nil and SS.update(self, dt) then
            return
        end
        baseUpdate(self, dt)
    end

    local baseInfo = FieldWorkTask.getInfoText
    function FieldWorkTask:getInfoText()
        if self.startScript ~= nil then
            return SS.HUD_TEXT
        end
        -- [FP arracheuse-degagement-plan] dégagement posé dans le plan, en cours
        if self.plan ~= nil and self.plan.entryInPlan == true and self.fpEntryEnd ~= nil and (self.idx or 0) <= self.fpEntryEnd then
            return SS.HUD_TEXT
        end
        return baseInfo(self)
    end
end

-- [FP-DEBUT arracheuse-degagement-trace]
-- fin du tracé du dégagement = retour au plan (jamais « fin ») ; avancement noté = point de départ du plan pendant le
-- dégagement (jamais un point du tracé : la reprise au rechargement reste celle du plan)
if FieldWorkTask ~= nil and FieldWorkTask.finishPlan ~= nil and not SS.entryWrapped then
    SS.entryWrapped = true
    local baseFinish = FieldWorkTask.finishPlan
    function FieldWorkTask:finishPlan()
        if self.fpEntry ~= nil and SS.entryDone(self) then
            return
        end
        return baseFinish(self)
    end
    local baseProgress = FieldWorkTask.getProgress
    function FieldWorkTask:getProgress()
        if self.fpEntry ~= nil then
            return self.fpEntry.startIndex
        end
        return baseProgress(self)
    end
end
-- [FP-FIN arracheuse-degagement-trace]

SS.toSteps = toSteps -- (test hors jeu)

-- [FP-DEBUT arracheuse-degagement-plan]
-- passes en avant d'un tracé de dégagement (points arracheur) : places possibles pour une benne (SS.parkFree) ;
-- appelé aussi par le plan (FieldPlanCourse.entryPoints)
function SS.runsOf(wps)
    local runs, run = {}, nil
    for _, w in ipairs(wps or {}) do
        if w.reverse ~= true and (w.kind == "entry" or w.lower) then
            run = run or {}
            run[#run + 1] = { x = w.x, z = w.z }
        elseif run ~= nil then
            runs[#runs + 1] = run
            run = nil
        end
    end
    if run ~= nil then
        runs[#runs + 1] = run
    end
    return runs
end

-- dernier point du dégagement posé dans le plan (points rootEntry depuis le point 1) ; 0 = pas de dégagement
function SS.entryEnd(wps)
    local n = 0
    while type(wps) == "table" and wps[n + 1] ~= nil and wps[n + 1].rootEntry == true do
        n = n + 1
    end
    return n
end

-- dégagement dans le plan : conduit comme le reste du plan (reprise exacte, tracé dessiné au sol) ; au bout du tracé
-- (cible = 1er point du parcours), le parcours reprend au premier point avec la culture debout depuis le début du
-- parcours (raccord calculé sur place), une fois par tâche. Jamais le nettoyage de départ de la moissonneuse.
-- Toujours false : l'image reste à la conduite du plan, sauf l'image du raccord
function SS.planEntry(task)
    task.startClearDone = true
    task.startScriptDone = true
    if task.fpEntryJoined or task.plan.entryInPlan ~= true or SS.NO_DRIVE[task.state] then
        return false
    end
    local E = task.fpEntryEnd
    if E == nil then
        E = SS.entryEnd(task.wps)
        task.fpEntryEnd = E
    end
    local idx = task.idx or 0
    if E < 2 or idx > E + 1 then
        task.fpEntryJoined = true -- pas de dégagement, ou déjà dans le parcours (reprise) : rien
        return false
    end
    local why = nil
    if idx <= E then
        -- départ au point 1 du plan (premier départ, ou clic droit) : une benne a déjà sa place libre à l'entrée,
        -- pas de dégagement (même règle qu'au calcul du plan) ; vu une fois par tâche
        if task.fpEntryChecked or idx > 2 then
            task.fpEntryChecked = true
            return false
        end
        task.fpEntryChecked = true
        local pts = {}
        for i = 1, E do
            pts[i] = task.wps[i]
        end
        local free, at = SS.parkFree({ runs = SS.runsOf(pts) })
        if not free then
            return false
        end
        why = string.format("pas lancé : place libre pour une benne en (%.1f, %.1f)", at.x, at.z)
    end
    task.fpEntryJoined = true
    local k = SS.firstUncut(task.wps, E + 1)
    -- [FP-DEBUT arracheuse-entree-zone] dernier couloir qui continue dans le 1er tour, coupe baissée : pas de raccord, sauf
    -- début du tour déjà fait sur plus de SS.GO_ON_MAX m
    if why == nil and task.wps[E].reverse ~= true and task.wps[E].ring ~= nil and task.toolCmd == "down" then
        local far = 0
        for i = E + 2, k or 0 do
            local a, b = task.wps[i - 1], task.wps[i]
            far = far + sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        end
        if far <= SS.GO_ON_MAX then
            log("%s : dégagement de l'entrée du plan fini (points 1 à %d) : le dernier couloir continue dans le 1er tour, coupe baissée", task:name(), E)
            return false
        end
    end
    -- [FP-FIN arracheuse-entree-zone]
    local j = k ~= nil and task:joinIndexFrom(k + 1) or task:joinIndexFrom(E + 2)
    log("%s : dégagement de l'entrée du plan %s (points 1 à %d) : départ du parcours au point %s (%s)", task:name(), why or "fini", E, tostring(j),
        k ~= nil and "premier point avec la culture debout depuis le début du parcours" or "culture debout pas trouvée : début du parcours")
    task:resetDriving()
    task:startJoin(j, nil, "après le dégagement de l'entrée")
    return true
end
-- [FP-FIN arracheuse-degagement-plan]

-- [FP-DEBUT arracheuse-degagement-place]
-- (19/12) départ du nouveau plan après un plan périmé : noté sur la machine (lu une fois, au startSignal de la tâche suivante)
if FPPlanStale ~= nil and FPPlanStale.applyStart ~= nil and not SS.staleWrapped then
    SS.staleWrapped = true
    local baseApplyStart = FPPlanStale.applyStart
    function FPPlanStale.applyStart(ctx, pv)
        local replaced = ctx ~= nil and ctx.replaced ~= nil and pv ~= nil
        baseApplyStart(ctx, pv)
        local v = ctx ~= nil and ctx.mode ~= nil and ctx.mode.vehicle or nil
        if replaced and v ~= nil and v.ad ~= nil then
            v.ad.fpRootStaleStart = true
        end
    end
end
-- [FP-FIN arracheuse-degagement-place]

return SS
