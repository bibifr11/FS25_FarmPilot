-- ============================================================================================================
-- FarmPilot : FieldWorkTaskDraw.lua
-- Travail au champ : le trajet devant le véhicule dessiné au sol (prochains points du plan, manœuvre à venir), avec
-- le rendu des routes de FarmPilot (ADDrawingManager : lignes, flèches, points).
-- 17/11/2026 ; 18/11/2026 : points dessinés comme le trajet d'un véhicule (sphère sur une tige, FPRouteDraw.drawPoint) ;
-- 18/11/2026 : plan au sol affiché par défaut, seulement pour le véhicule où est le joueur, 30 m / 10 m ou plan entier.
-- 18/11/2026 : point en cours (compteur du HUD) marqué d'une sphère rouge qui avance avec le véhicule (D.drawCurrent) ;
-- 19/11 : 2 points en avance (D.CURRENT_AHEAD).
--
-- Règles appliquées :
-- - interrupteur général du plan au sol (FieldPlanRouteView.lua : bouton du HUD, « fpSol », réglage du joueur
--   sauvegardé, allumé par défaut) ; « fpTrajet [on|off] » reste un raccourci de « fpSol [on|off] » ; décision dans
--   FieldWorkTaskDraw.enabled(vehicle) = FPRouteDraw.shownFor : allumé ET véhicule où est assis le joueur (à pied
--   ou dans un autre véhicule : rien) ; éteint : aucun appel de dessin ;
-- - trajet dessiné = ligne de travail de l'outil (x, z des points du plan) : BEHIND m derrière l'outil, AHEAD m devant,
--   mesurés le long du plan, dernier morceau coupé à la distance ; « plan entier » : tout le parcours du véhicule
--   (FPRouteDraw.build sur les points de la tâche, une fois par tâche, hauteurs lues HEIGHTS_PER_FRAME par image) ;
-- - seul le plan CONDUIT (points de la tâche) est dessiné pour un véhicule au travail : l'aperçu de ce véhicule
--   (fenêtre du plan, fpPlan) n'est pas dessiné tant que la tâche est active (FPRouteDraw.previewShown,
--   FieldWorkTaskDraw.isWorking) ; même dessin que le plan dessiné (FPRouteDraw.drawPoint, FieldPlanRouteDraw.lua)
--   = celui du trajet d'un véhicule qui roule : à chaque point, ligne au sol, tige, sphère à 4 m, ligne en l'air,
--   flèche de sens sur chaque morceau ; couleurs : lignes (ad_color_singleConnection), fourrières
--   (ad_color_dualConnection) ;
-- - manœuvre (demi-tour, coin, recul : point de manœuvre ou recul, outil levé) : couleur à part
--   (ad_color_subPrioSingleConnection) ; dessinée EN ENTIER dès que son début est à moins de MANEUVER_RANGE m
--   (18/11 : -1 = jamais, la fenêtre reste à 30 m devant ; le plan entier la montre) ;
--   reculs en couleur des routes en marche arrière (ad_color_reverseConnection), flèches dans le sens de marche ;
-- - léger : la fenêtre de points (pure, FieldWorkTaskDraw.window) n'est recalculée que quand l'index du plan avance
--   ou que l'outil a roulé REFRESH_MOVE m ; hauteurs du terrain lues à ce moment-là ; à chaque image on ne fait que
--   reposer les mêmes lignes (ADDrawingManager ne redessine que ce qui change) ; points du plan trop serrés
--   regroupés (MIN_STEP), morceaux longs coupés (STEP) ;
-- - rien hors travail : tâche arrêtée, finie, ou qui n'est plus la tâche du véhicule = plus rien ;
-- - traces privées « [FP-Plan] » (ADTraces) : allumage, extinction ; aucune ligne dans log.txt.
-- Limite : en multijoueur, la tâche ne tourne que sur le serveur : seul l'hôte voit le trajet.
--
-- Branché par : FieldWorkTask:update (FieldWorkTask.lua, FieldWorkTaskDraw.track(self)) ; register.lua (après
-- FieldWorkTaskGame) ; addModEventListener (loadMap / deleteMap : commande console ; draw : dessin).
-- Testé hors jeu : tools/tests/fieldplan/test_fieldwork_draw.lua.
-- ============================================================================================================

FieldWorkTaskDraw = {}
local D = FieldWorkTaskDraw

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
D.AHEAD = 30            -- m de trajet dessinés devant l'outil, le long du plan (comme FPRouteDraw.VIEW_AHEAD)
D.BEHIND = 10           -- m derrière (comme FPRouteDraw.VIEW_BEHIND)
D.MANEUVER_RANGE = -1   -- m : manœuvre dessinée en entier quand son début est à moins de ça (-1 : jamais)
D.MANEUVER_MAX = 250    -- m au plus d'une manœuvre dessinée
D.STEP = 8              -- m : morceau plus long coupé (une sphère par morceau, comme FPRouteDraw.STEP)
D.MIN_STEP = 3          -- m : points du plan plus serrés regroupés (comme FPRouteDraw.MIN_STEP)
D.REFRESH_MOVE = 2      -- m roulés par l'outil avant de recalculer la fenêtre
D.REFRESH_MS = 250      -- ms au moins entre deux lectures de la position
D.STALE_MS = 2000       -- ms sans mise à jour (et plus tâche active du véhicule) : plus dessinée
D.HEIGHTS_PER_FRAME = 300 -- plan entier : hauteurs du terrain lues par image
D.SCALE = 1             -- épaisseur des lignes et flèches (comme les routes)
D.COLORS = {            -- clés des couleurs des routes de FarmPilot, puis valeur de secours
    work = {"ad_color_singleConnection", {0, 1, 0}},
    maneuver = {"ad_color_subPrioSingleConnection", {1, 0.531, 0.14}},
    reverse = {"ad_color_reverseConnection", {0, 0.569, 0.835}},
    headland = {"ad_color_dualConnection", {0, 0, 1}},
    point = {"ad_color_nextNode", {1, 0.7, 0}},
}

D.tasks = {}            -- [vehicle] = { task, seen = g_time, win = fenêtre, idx, px, pz, checked, full = plan entier }

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local sqrt, max, min = math.sqrt, math.max, math.min

local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        local ok, s = pcall(string.format, fmt, ...)
        ADTraces.add("[FP-Plan] " .. (ok and s or tostring(fmt)))
    end
end

local function now()
    return g_time or 0
end

local function dist(ax, az, bx, bz)
    return sqrt((bx - ax) ^ 2 + (bz - az) ^ 2)
end

-- morceau j (de j - 1 à j) : manœuvre ? (point de manœuvre ou recul, outil levé sur le morceau)
local function isManeuver(wps, down, j)
    local w = wps[j]
    if w == nil then
        return false
    end
    if w.reverse == true then
        return true
    end
    local man = w.kind == "turn" or w.maneuver ~= nil
    return man and not (down ~= nil and down[j - 1] == true)
end
D.isManeuver = isManeuver

-- même style que le plan dessiné (FPRouteDraw) : travail -> ligne ou fourrière, manœuvre -> outil levé
local ROUTE_STYLE = { work = "row", headland = "headland", maneuver = "lifted", reverse = "reverse", point = "point" }

local function color(key)
    if FPRouteDraw ~= nil and FPRouteDraw.color ~= nil and ROUTE_STYLE[key] ~= nil then
        return FPRouteDraw.color(ROUTE_STYLE[key])
    end
    local c = D.COLORS[key] or D.COLORS.work
    local cur = AutoDrive ~= nil and AutoDrive.currentColors ~= nil and AutoDrive.currentColors[c[1]] or nil
    if cur ~= nil and cur[1] ~= nil then
        return cur[1], cur[2], cur[3]
    end
    return c[2][1], c[2][2], c[2][3]
end

-- ------------------------------------------------------------------------------------------------------------
-- Fenêtre de points (PUR CALCUL, testable hors jeu)
-- ------------------------------------------------------------------------------------------------------------
-- wps = points du plan, idx = point visé (task.idx), px, pz = outil (nil : début du morceau idx), down = outil baissé
-- par morceau (FieldWorkTaskFollow.analyse(wps).down, facultatif)
-- -> { segs = { {ax, az, bx, bz, man = bool, rev = bool, to = j, point = bool}, ... }, maneuvers = { {a, b, d, inside}, ... },
--      maneuver = la 1re (ou nil), first = index du 1er point du plan, last = index du dernier point du plan }
function D.window(wps, idx, px, pz, down)
    local n = #wps
    local out = { segs = {}, first = nil, last = nil, maneuver = nil }
    if n < 2 then
        return out
    end
    local i = max(2, min(idx or 2, n))
    local a, b = wps[i - 1], wps[i]
    -- curseur : l'outil projeté sur le morceau i
    local t = 0
    if px ~= nil then
        local dx, dz = b.x - a.x, b.z - a.z
        local l2 = dx * dx + dz * dz
        if l2 > 1e-9 then
            t = max(0, min(1, ((px - a.x) * dx + (pz - a.z) * dz) / l2))
        end
    end
    local cx, cz = a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t

    -- polyligne : { x, z, j (morceau qui y mène), plan = point du plan }
    local pts = {}
    -- derrière : on remonte BEHIND m
    local back = {}
    local left = D.BEHIND
    local lx, lz = cx, cz
    local j = i - 1
    while j >= 1 and left > 0 do
        local w = wps[j]
        local d = dist(lx, lz, w.x, w.z)
        if d >= left then
            local f = left / d
            back[#back + 1] = { x = lx + (w.x - lx) * f, z = lz + (w.z - lz) * f, j = j + 1, plan = false }
            left = 0
        else
            back[#back + 1] = { x = w.x, z = w.z, j = j, plan = true, k = j }
            left = left - d
            lx, lz = w.x, w.z
            j = j - 1
        end
    end
    for k = #back, 1, -1 do
        pts[#pts + 1] = back[k]
    end
    local first = i -- 1er point du plan dessiné (i : aucun derrière l'outil)
    for _, p in ipairs(back) do
        if p.k ~= nil and p.k < first then
            first = p.k
        end
    end
    out.first = first
    pts[#pts + 1] = { x = cx, z = cz, j = i, plan = false, cursor = true }

    -- devant : AHEAD m, manœuvres proches dessinées en entier
    local d = 0
    lx, lz = cx, cz
    local manEnd = nil -- dernier morceau de la manœuvre en cours de dessin
    out.maneuvers = {}
    local function openManeuver(j0, dj, inside)
        local e = j0
        while e < n and isManeuver(wps, down, e + 1) do
            e = e + 1
        end
        local m = { a = j0, b = e, d = dj, inside = inside }
        out.maneuvers[#out.maneuvers + 1] = m
        out.maneuver = out.maneuver or m
        return e
    end
    j = i
    while j <= n do
        local w = wps[j]
        local seg = dist(lx, lz, w.x, w.z)
        if isManeuver(wps, down, j) and (manEnd == nil or j > manEnd) and d <= D.MANEUVER_RANGE then
            -- déjà dedans (morceau visé) ou début à moins de MANEUVER_RANGE m : en entier
            manEnd = openManeuver(j, d, j == i and t > 0)
        end
        local forced = manEnd ~= nil and j <= manEnd and d < D.AHEAD + D.MANEUVER_MAX
        if not forced and d + seg >= D.AHEAD then
            local f = seg > 1e-9 and (D.AHEAD - d) / seg or 0
            if f > 1e-6 then
                pts[#pts + 1] = { x = lx + (w.x - lx) * f, z = lz + (w.z - lz) * f, j = j, plan = false }
            end
            out.last = j - 1
            break
        end
        pts[#pts + 1] = { x = w.x, z = w.z, j = j, plan = true, k = j }
        out.last = j
        d = d + seg
        lx, lz = w.x, w.z
        j = j + 1
    end

    -- morceaux : regroupés (MIN_STEP), coupés (STEP)
    local function flags(p)
        local w = wps[p.j]
        return isManeuver(wps, down, p.j), w ~= nil and w.reverse == true
    end
    local kept = { pts[1] }
    for k = 2, #pts do
        local p, q = pts[k], kept[#kept]
        local m1, r1 = flags(p)
        local nx = pts[k + 1]
        local change = true
        if nx ~= nil then
            local m2, r2 = flags(nx)
            change = m1 ~= m2 or r1 ~= r2
        end
        if k == #pts or change or p.cursor or dist(q.x, q.z, p.x, p.z) >= D.MIN_STEP then
            kept[#kept + 1] = p
        end
    end
    for k = 2, #kept do
        local p, q = kept[k - 1], kept[k]
        local man, rev = flags(q)
        local len = dist(p.x, p.z, q.x, q.z)
        -- (23/11, 1.2.5.1) demi-tour calculé sur place : pas de trait droit du repère au début de la ligne suivante (le
        -- demi-tour est dessiné à part : prévu, puis calculé, voir D.liveTurnSegs et D.computed)
        local pw = wps[q.j - 1]
        if pw ~= nil and pw.liveTurn then
            len = 0
        end
        if len > 1e-6 then
            local parts = max(1, math.ceil(len / D.STEP - 1e-9))
            for s = 1, parts do
                local f0, f1 = (s - 1) / parts, s / parts
                out.segs[#out.segs + 1] = {
                    ax = p.x + (q.x - p.x) * f0, az = p.z + (q.z - p.z) * f0,
                    bx = p.x + (q.x - p.x) * f1, bz = p.z + (q.z - p.z) * f1,
                    man = man, rev = rev, to = q.j, point = s == parts and q.plan == true,
                    head = wps[q.j] ~= nil and wps[q.j].kind == "headland",
                }
            end
        end
    end
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- (23/11, 1.2.5.1) Trajets calculés pendant le travail : demi-tour calculé sur place, détour d'obstacle, chemin,
-- approche, alignement, dégagement (tronçons « virtuels » de la tâche, FieldWorkTask:virtualLeg). Ils n'existent pas
-- dans le plan : dessinés à part, même rendu que les manœuvres du plan (couleur des manœuvres, reculs dans la couleur
-- des marches arrière, flèches dans le sens de marche), effacés au fur et à mesure qu'ils sont roulés. Tous les
-- travaux au plan passent par là (sol, semis, épandage, herbe, récolte, ensileuse, poche de vidage).
-- Avant le bout de ligne, le demi-tour PRÉVU (aperçu du plan, w.preview) est montré dès qu'il entre dans la fenêtre ;
-- il est remplacé par le vrai dès qu'il est calculé.
-- ------------------------------------------------------------------------------------------------------------
D.COMPUTED_MAX = 250    -- m au plus de trajets calculés dessinés

-- points -> morceaux (regroupés MIN_STEP, coupés STEP) ajoutés à segs ; pts = { {x, z, rev}, ... } (rev : morceau
-- qui mène au point en recul) ; renvoie la longueur ajoutée
function D.addPolyline(segs, pts, budget)
    local kept = { pts[1] }
    for k = 2, #pts do
        local p, q = pts[k], kept[#kept]
        local nx = pts[k + 1]
        if k == #pts or (nx ~= nil and (nx.rev == true) ~= (p.rev == true)) or (q.rev == true) ~= (p.rev == true)
            or dist(q.x, q.z, p.x, p.z) >= D.MIN_STEP then
            kept[#kept + 1] = p
        end
    end
    local total = 0
    for k = 2, #kept do
        local p, q = kept[k - 1], kept[k]
        local len = dist(p.x, p.z, q.x, q.z)
        if budget ~= nil and total + len > budget then
            break
        end
        total = total + len
        if len > 1e-6 then
            local parts = max(1, math.ceil(len / D.STEP - 1e-9))
            for s = 1, parts do
                local f0, f1 = (s - 1) / parts, s / parts
                segs[#segs + 1] = {
                    ax = p.x + (q.x - p.x) * f0, az = p.z + (q.z - p.z) * f0,
                    bx = p.x + (q.x - p.x) * f1, bz = p.z + (q.z - p.z) * f1,
                    man = true, rev = q.rev == true, point = s == parts,
                }
            end
        end
    end
    return total
end

-- demi-tour prévu (aperçu du plan) du premier repère de demi-tour sur place entre les points i0 et i1 ; nil sans aperçu
-- (plan relu d'une sauvegarde)
function D.liveTurnSegs(wps, i0, i1)
    for k = max(2, i0 or 2), min(#wps, i1 or #wps) do
        local w = wps[k]
        if w.liveTurn then
            if type(w.preview) ~= "table" or #w.preview < 2 then
                return nil
            end
            local segs = {}
            D.addPolyline(segs, w.preview, nil)
            return segs, k
        end
    end
    return nil
end

-- tronçons calculés de la tâche (en cours, puis file) -> morceaux, la partie déjà roulée du tronçon en cours retirée
function D.computedSegs(task)
    local legs = {}
    if task.leg ~= nil and task.leg.virtual then
        legs[1] = task.leg
    end
    for _, l in ipairs(task.queue or {}) do
        if l.virtual then
            legs[#legs + 1] = l
        end
    end
    if #legs == 0 then
        return nil
    end
    local F = FieldWorkTaskFollow
    local segs, budget = {}, D.COMPUTED_MAX
    for li, leg in ipairs(legs) do
        local r = leg.ref
        if r ~= nil and r.n >= 2 and budget > 0 then
            local sFrom = (li == 1 and leg == task.leg) and (leg.lastS or leg.sHint) or nil
            local pts = {}
            if sFrom ~= nil and sFrom > 0 and F ~= nil and F.Ref ~= nil then
                local x, z = F.Ref.point(r, sFrom)
                pts[1] = { x = x, z = z, rev = leg.reverse }
            else
                sFrom = nil
            end
            for i = 1, r.n do
                if r.s[i] <= r.sEnd + 1e-6 and (sFrom == nil or r.s[i] > sFrom) then
                    pts[#pts + 1] = { x = r.x[i], z = r.z[i], rev = leg.reverse }
                end
            end
            if #pts >= 2 then
                budget = budget - D.addPolyline(segs, pts, budget)
            end
        end
    end
    return segs
end

-- morceaux calculés à jour (refaits quand les tronçons changent ou que le véhicule a roulé REFRESH_MOVE m) ; hauteurs
-- lues ici seulement
function D.computed(e)
    local task = e.task
    local pocket = FieldWorkTaskPocketDraw ~= nil and FieldWorkTaskPocketDraw.computed(e) or nil -- vidage de la trémie
    if pocket ~= nil then
        e.comp = nil
        return pocket
    end
    local leg = task.leg
    local first = (leg ~= nil and leg.virtual) and leg or (task.queue ~= nil and task.queue[1]) or nil
    if first == nil or not first.virtual then
        e.comp = nil
        return nil
    end
    local n = #(task.queue or {})
    local s = (leg ~= nil and leg.virtual) and (leg.lastS or leg.sHint or 0) or 0
    local c = e.comp
    if c ~= nil and c.first == first and c.n == n and math.abs(s - c.s) < D.REFRESH_MOVE then
        return c
    end
    local segs = D.computedSegs(task) or {}
    for _, g in ipairs(segs) do
        g.ay = D.groundY(g.ax, g.az)
        g.by = D.groundY(g.bx, g.bz)
    end
    c = { first = first, n = n, s = s, segs = segs }
    if e.comp == nil then
        trace("trajet calculé au sol : %d morceaux (%s)", #segs, tostring(first.label))
    end
    e.comp = c
    return c
end

-- ------------------------------------------------------------------------------------------------------------
-- Interrupteur
-- ------------------------------------------------------------------------------------------------------------
local function cameraXZ()
    if getCamera == nil or getWorldTranslation == nil then
        return nil
    end
    local ok, cam = pcall(getCamera)
    if not ok or cam == nil or cam == 0 then
        return nil
    end
    local x, _, z = getWorldTranslation(cam)
    return x, z
end

local function vehicleXZ(vehicle)
    local node = vehicle ~= nil and (vehicle.rootNode or (vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node)) or nil
    if node == nil or getWorldTranslation == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(node)
    return x, z
end

-- trajet dessiné pour ce véhicule ? (interrupteur général et véhicule où est le joueur, FieldPlanRouteView.lua)
function D.enabled(vehicle)
    return FPRouteDraw ~= nil and FPRouteDraw.shownFor ~= nil and FPRouteDraw.shownFor(vehicle) or false
end

local function groundOn()
    return FPRouteDraw == nil or FPRouteDraw.isEnabled == nil or FPRouteDraw.isEnabled()
end

-- ------------------------------------------------------------------------------------------------------------
-- Suivi des tâches (appelé par FieldWorkTask:update)
-- ------------------------------------------------------------------------------------------------------------
function D.track(task)
    local v = task ~= nil and task.vehicle or nil
    if v == nil then
        return
    end
    local e = D.tasks[v]
    if e == nil or e.task ~= task then
        e = { task = task }
        D.tasks[v] = e
    end
    e.seen = now()
end

-- tâche encore au travail ?
function D.isActive(e)
    local task = e.task
    if task == nil or task.aborted or task.state == "fini" or task.wps == nil or #task.wps < 2 then
        return false
    end
    if now() - (e.seen or 0) <= D.STALE_MS then
        return true
    end
    local v = task.vehicle
    local tm = v ~= nil and v.ad ~= nil and v.ad.taskModule or nil
    return tm ~= nil and tm.getActiveTask ~= nil and tm:getActiveTask() == task
end

-- ce véhicule conduit-il un plan ? (seul le plan conduit est alors dessiné, FPRouteDraw.previewShown)
function D.isWorking(vehicle)
    local e = vehicle ~= nil and D.tasks[vehicle] or nil
    return e ~= nil and D.isActive(e)
end

function D.anyActive()
    for _, e in pairs(D.tasks) do
        if D.isActive(e) then
            return true
        end
    end
    return false
end

-- position de l'outil (ligne de travail) ; sinon tracteur
local function toolXZ(task)
    local io = task.io
    if io ~= nil and io.toolPose ~= nil then
        local ok, x, z = pcall(io.toolPose, io)
        if ok and x ~= nil then
            return x, z
        end
    end
    if io ~= nil and io.tractorPose ~= nil then
        local ok, x, z = pcall(io.tractorPose, io)
        if ok and x ~= nil then
            return x, z
        end
    end
    return nil
end

local function groundY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return 0
    end
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end
D.groundY = groundY

-- fenêtre à jour : index avancé ou outil qui a roulé ; hauteurs lues ici seulement
function D.refresh(e, force)
    local task = e.task
    local t = now()
    if not force and e.win ~= nil and e.idx == task.idx and e.checked ~= nil and t - e.checked < D.REFRESH_MS then
        return e.win
    end
    e.checked = t
    local px, pz = toolXZ(task)
    if not force and e.win ~= nil and e.idx == task.idx and (px == nil or (e.px ~= nil and dist(px, pz, e.px, e.pz) < D.REFRESH_MOVE)) then
        return e.win
    end
    local down = task.an ~= nil and task.an.down or nil
    local win = D.window(task.wps, task.idx, px, pz, down)
    -- (23/11, 1.2.5.1) demi-tour prévu montré dans la fenêtre tant qu'aucun trajet n'est calculé
    if not (task.leg ~= nil and task.leg.virtual) and #(task.queue or {}) == 0 and win.last ~= nil then
        local extra = D.liveTurnSegs(task.wps, task.idx, win.last + 1)
        for _, g in ipairs(extra or {}) do
            win.segs[#win.segs + 1] = g
        end
    end
    for _, s in ipairs(win.segs) do
        s.ay = groundY(s.ax, s.az)
        s.by = groundY(s.bx, s.bz)
    end
    e.win, e.idx, e.px, e.pz = win, task.idx, px, pz
    return win
end

-- ------------------------------------------------------------------------------------------------------------
-- Dessin (ADDrawingManager : comme les routes de FarmPilot)
-- ------------------------------------------------------------------------------------------------------------
-- comme le plan (FPRouteDraw.drawPoint) : chaque morceau = un point du trajet (ligne, flèche, tige, sphère, ligne en
-- l'air) ; sans FPRouteDraw : lignes et flèches seules
function D.drawWindow(win)
    local DM = ADDrawingManager
    local arrowPos = DM.arrows.position.start
    local R = FPRouteDraw
    local off = R ~= nil and R.drawPoint ~= nil and R.stemOffset() or nil
    for _, s in ipairs(win.segs) do
        local key = s.rev and "reverse" or (s.man and "maneuver" or (s.head and "headland" or "work"))
        local r, g, b = color(key)
        if off ~= nil then
            R.drawPoint(DM, s.ax, s.ay, s.az, s.bx, s.by, s.bz, r, g, b, arrowPos, off)
        else
            DM:addLineTask(s.ax, s.ay, s.az, s.bx, s.by, s.bz, D.SCALE, r, g, b)
            DM:addArrowTask(s.ax, s.ay, s.az, s.bx, s.by, s.bz, D.SCALE, arrowPos, r, g, b)
        end
    end
end

-- plan entier : tout le parcours du véhicule (points de la tâche), dessiné comme le plan (FPRouteDraw.draw) ; construit
-- une fois par tâche, hauteurs lues HEIGHTS_PER_FRAME par image (fenêtre 30 / 10 m en attendant)
function D.drawFull(e)
    local R = FPRouteDraw
    local task = e.task
    local full = e.full
    if full == nil or full.wps ~= task.wps then
        local route = R.build({ perVehicle = { plan = { waypoints = task.wps } } }, {})
        full = { wps = task.wps, route = route, view = {}, queue = R.heightItems(route), qi = 1 }
        e.full = full
        trace("plan entier au sol : %d points", #route.conns)
    end
    if full.queue ~= nil then
        local q, i = full.queue, full.qi
        local stop = min(#q, i + D.HEIGHTS_PER_FRAME - 1)
        for k = i, stop do
            q[k].y = groundY(q[k].x, q[k].z)
        end
        full.qi = stop + 1
        if full.qi > #q then
            full.queue = nil
        else
            D.drawWindow(D.refresh(e))
            return
        end
    end
    local cx, cz = cameraXZ()
    if cx == nil then
        cx, cz = vehicleXZ(task.vehicle)
    end
    if cx ~= nil then
        R.draw(full.route, full.view, cx, cz)
    end
end

-- point en cours (celui du compteur du HUD, task:getProgress) : sphère rouge sur sa tige, qui avance avec le
-- véhicule ; hauteur du terrain lue seulement quand le point change
D.CURRENT_SCALE = 4.5   -- taille de la sphère du point en cours (les autres : FPRouteDraw.SPHERE_SCALE)
D.CURRENT_ALPHA = 0.6
D.CURRENT_AHEAD = 2 -- points du plan entre le compteur et le point rouge

function D.drawCurrent(e)
    local task = e.task
    local wps = task.wps
    local idx = task.getProgress ~= nil and task:getProgress() or task.idx
    -- (19/11) CURRENT_AHEAD points en avance sur le compteur : on se repère mieux devant le tracteur
    if wps ~= nil and idx ~= nil then
        idx = math.min(#wps, idx + D.CURRENT_AHEAD)
    end
    local w = wps ~= nil and idx ~= nil and wps[idx] or nil
    if w == nil then
        return
    end
    if e.curIdx ~= idx or e.curY == nil then
        e.curIdx, e.curY = idx, groundY(w.x, w.z)
    end
    local DM = ADDrawingManager
    local R = FPRouteDraw
    local off = R ~= nil and R.stemOffset ~= nil and R.stemOffset() or 4
    local y = e.curY + off
    DM:addLineTask(w.x, e.curY, w.z, w.x, y, w.z, D.SCALE, 1, 0, 0)
    DM:addSphereTask(w.x, y, w.z, D.CURRENT_SCALE, 1, 0, 0, D.CURRENT_ALPHA)
end

-- (20/11) On/Off coupé : plan gardé dessiné tant que le véhicule reste sur le champ (à moins de KEEP_DIST m d'un
-- point du plan, contrôlé toutes les KEEP_MS ms) ; plan fini ou véhicule parti : oublié comme avant
D.KEEP_DIST = 30
D.KEEP_MS = 1000
function D.keepOnField(v, e)
    local task = e.task
    if task == nil or task.state == "fini" or task.wps == nil or #task.wps < 2 then
        return false
    end
    local t = now()
    if e.keepAt ~= nil and t - e.keepAt < D.KEEP_MS then
        return e.keep == true
    end
    e.keepAt = t
    local x, z = vehicleXZ(v)
    e.keep = false
    if x ~= nil then
        local d2 = D.KEEP_DIST * D.KEEP_DIST
        for _, w in ipairs(task.wps) do
            if (w.x - x) ^ 2 + (w.z - z) ^ 2 <= d2 then
                e.keep = true
                break
            end
        end
    end
    return e.keep
end

function D.drawAll()
    if ADDrawingManager == nil then
        return
    end
    local R = FPRouteDraw
    local full = R ~= nil and R.isFullView ~= nil and R.isFullView() and R.build ~= nil
    for v, e in pairs(D.tasks) do
        if not D.isActive(e) and not D.keepOnField(v, e) then
            D.tasks[v] = nil
        elseif D.enabled(v) then
            if full then
                D.drawFull(e)
            else
                D.drawWindow(D.refresh(e))
            end
            local comp = D.computed(e) -- (23/11, 1.2.5.1) trajets calculés (demi-tour sur place, détour, chemin...)
            if comp ~= nil then
                D.drawWindow(comp)
            end
            D.drawCurrent(e)
        else
            e.win = nil
            e.full = nil
            e.comp = nil
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Commande console (cachée) : raccourci de « fpSol » (interrupteur général du plan au sol)
-- ------------------------------------------------------------------------------------------------------------
function D:consoleCommand(arg1)
    local a = arg1 ~= nil and string.lower(tostring(arg1)) or ""
    local R = FPRouteDraw
    if R == nil or R.setEnabled == nil then
        return "fpTrajet : plan au sol indisponible"
    end
    if a == "on" then
        R.setEnabled(true)
    elseif a == "off" then
        R.setEnabled(false)
    elseif a == "" then
        R.toggle()
    else
        return "fpTrajet [on | off]"
    end
    if not R.isEnabled() then
        for _, e in pairs(D.tasks) do
            e.win, e.full = nil, nil
        end
    end
    return "fpTrajet : plan au sol " .. (R.stateText ~= nil and R.stateText() or (R.isEnabled() and "affiché" or "caché"))
end

function D:loadMap()
    D.tasks = {}
    if addConsoleCommand ~= nil then
        addConsoleCommand("fpTrajet", "FarmPilot : plan au sol (raccourci de fpSol : fpTrajet [on|off])", "consoleCommand", D)
    end
end

function D:deleteMap()
    D.tasks = {}
    if removeConsoleCommand ~= nil then
        removeConsoleCommand("fpTrajet")
    end
end

function D:draw()
    if next(D.tasks) == nil or not groundOn() then
        return
    end
    if FarmPilotCall ~= nil then
        local ok, err = FarmPilotCall(D.drawAll)
        if not ok and not D.errorLogged then
            D.errorLogged = true
            trace("erreur d'affichage du trajet : %s", tostring(err))
        end
    else
        D.drawAll()
    end
end

if addModEventListener ~= nil then
    addModEventListener(D)
end
