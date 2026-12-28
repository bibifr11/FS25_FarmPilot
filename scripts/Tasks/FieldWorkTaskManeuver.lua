-- ============================================================================================================
-- FarmPilot : FieldWorkTaskManeuver.lua
-- Travail au champ : quand le chercheur de chemin (marche avant seule) ne trouve rien vers le début d'une ligne,
-- recherche d'une manœuvre avant / arrière (recul tout droit ou en tournant, puis marche avant jusqu'au début de la
-- ligne d'approche).
-- 04/12/2026 (1.6.1.5, REX : « aucun chemin vers le point de départ » alors qu'un recul en tournant sur le chemin,
-- puis la marche avant, menait au rang).
--
-- Règles :
-- - Quand : « aucun chemin » vers le début d'une ligne (FieldWorkTask:onNoPath), avant les replis habituels (ligne
--   courte, repli plus loin sur la ligne, recul de dégagement, arrêt). Une fois par point visé.
-- - Comment : la recherche du créneau (Tasks/FetchFrontToolShunt.lua, ADFrontShunt) : cases de 1 m, marche avant ou
--   arrière, tout droit ou braquée à fond, emprise de tout l'attelage (tracteur + outil, largeur la plus grande),
--   au moins 3 m entre deux changements de sens, fin en marche avant dans l'axe de la ligne d'approche.
-- - Cases permises : celles de la tâche (io:pointAllowed : champ, bordure permise, jamais un rang de vigne), sans
--   obstacle (bâtiment, arbre, muret, véhicule), sans eau. Strict : jamais hors du champ. Vigne : la manœuvre peut
--   sortir sur le chemin ou la route (hors du champ, sans culture debout), même en Strict.
-- - Vigne : jamais de recul dans un couloir entre deux rangs (avant ni arrière de l'attelage), sauf outil traîné tout
--   droit dans le couloir qu'il vient de faire (sur son tracé). Outil traîné : recul tout droit seulement.
-- - Trouvée : tronçons marche avant / marche arrière, puis la ligne d'approche habituelle. Pas trouvée : la suite
--   d'avant.
-- - Journal : « manœuvre avant/arrière ... » (recherche, résultat, longueur, mètres en arrière).
-- - Réglage ON = false : comme avant.
--
-- Branché par : enveloppe sur FieldWorkTask:onNoPath (après FieldWorkTaskEntry.lua) ; une ligne dans
-- FieldWorkTask:updatePlanning (statut « manoeuvre » : queueManeuver).
-- ============================================================================================================

local T = FieldWorkTask
local F = FieldWorkTaskFollow
local M = {}
FieldWorkTaskManeuver = M

M.ON = true
M.MAX_NODES = 30000       -- positions étudiées au plus
M.BOX_MARGIN = 15         -- m autour de la machine et du but
M.BOX_MAX = 90            -- m de côté au plus
M.TRAIL = 2               -- m derrière l'attelage au départ permis d'office
M.MARGIN = 0.3            -- m de chaque côté de l'emprise
M.GOAL_DIST = 1.0         -- m du début de la ligne d'approche
M.GOAL_ANGLE = 8          -- ° de son cap
M.TRAIL_ANGLE = 3         -- ° : outil traîné, recul dans le couloir fini : cap du départ à ça près
M.TRAIL_LATERAL = 0.3     -- m : et sur son tracé à ça près
-- [FP-DEBUT arracheuse-recul-entree-ligne]
M.ROOT_BACK = 12          -- m : arracheuse, recul tout droit permis derrière elle (là où elle vient de passer)
-- [FP-FIN arracheuse-recul-entree-ligne]

local log = FieldWorkTask.log or function(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    print("[FP-Plan] " .. (ok and text or tostring(fmt)))
end

local sqrt, max = math.sqrt, math.max

-- case refusée pour la manœuvre
function M.cellBlocked(task, backZone) -- [FP arracheuse-recul-entree-ligne] backZone(x, z) : passage derrière l'arracheuse
    local io = task.io
    local opts = task.opts or {}
    local vr = opts.vineRows
    local field = opts.field or (opts.plan ~= nil and opts.plan.boundary) or nil
    local inside = function(x, z)
        return field == nil or FPPlanGeometry == nil or FPPlanGeometry.inside(field, x, z) == true
    end
    -- obstacles, eau, culture debout hors du champ (règles du créneau)
    local base = ADFrontShunt ~= nil and ADFrontShunt.makeCellBlocked ~= nil
        and ADFrontShunt.makeCellBlocked({ vehicle = task.vehicle, cropFree = inside }) or nil
    return function(x, z)
        if vr ~= nil and vr(x, z) == true then
            return true -- jamais sur un rang
        end
        if base ~= nil and base(x, z) then
            return true
        end
        if io:pointAllowed(x, z) then
            return false
        end
        -- [FP arracheuse-recul-entree-ligne] recul tout droit derrière l'arracheuse sur son passage : culture debout
        -- permise, seulement dans le contour du champ (Strict respecté ; la bordure reste celle de io:pointAllowed)
        if backZone ~= nil and backZone(x, z) and inside(x, z) then
            return false
        end
        -- vigne : chemin ou route hors du champ permis, même en Strict
        return not (vr ~= nil and not inside(x, z))
    end
end

-- emprise : longueur devant / derrière le point du tracteur, demi-largeur
function M.footprint(task)
    local v = task.vehicle
    local g = task.geo or {}
    local length = (v ~= nil and v.size ~= nil and v.size.length) or 5
    local width = (v ~= nil and v.size ~= nil and v.size.width) or 3
    local offset = (v ~= nil and v.size ~= nil and v.size.lengthOffset) or 0
    local front = length / 2 + offset
    local rear = length / 2 - offset
    local back = g.trailed and ((g.h or 0) + (g.L or 0)) or (g.behind or 0)
    local toolWidth = g.width or 0
    -- [FP Manoeuvre-largeur-cuve] (4/12 18h47, 1.6.1.7, vigne 249, REX + WinAir 9,5 m : emprise de 9,5 m, aucune
    -- manœuvre) pulvé de vigne : bras aériens au-dessus des rangs, emprise à la largeur de la cuve, comme le plan
    -- (hitch.bodyWidth, sinon hitch.tankWidth, sinon FPPlanVines.TANK_DEFAULT)
    local p = g.profile
    if task.opts ~= nil and task.opts.vineRows ~= nil and type(p) == "table" and p.kind == "traitement" then
        local h = type(p.hitch) == "table" and p.hitch or {}
        local bw = tonumber(h.bodyWidth) or tonumber(h.tankWidth) or (FPPlanVines ~= nil and FPPlanVines.TANK_DEFAULT) or nil
        if bw ~= nil and bw < toolWidth then
            toolWidth = bw
        end
    end
    -- [FP arracheuse-arriere-vrai] (28/12, Terra Dos champ 27, point 228 : fiche mesurée depuis le nœud racine, 3 m derrière
    -- le point de conduite ; arrière compté à 5,3 m au lieu de 8,3 m : manœuvre trouvée jusque dans un arbre)
    if g.cutLeads and M.rootRear ~= nil then
        rear = max(rear, M.rootRear(task) or 0)
    end
    return front, max(rear, back), max(width, toolWidth) / 2
end

-- [FP arracheuse-arriere-vrai] m entre le point de conduite et l'arrière de la caisse, d'après la fiche ; nil si illisible
function M.rootRear(task)
    local v = task.vehicle
    local size = v ~= nil and v.size or nil
    if size == nil or tonumber(size.length) == nil or tonumber(size.lengthOffset) == nil or v.rootNode == nil or getWorldTranslation == nil then
        return nil
    end
    local px, pz, hx, hz = task.io:tractorPose()
    local rx, _, rz = getWorldTranslation(v.rootNode)
    return size.length / 2 - size.lengthOffset - ((rx - px) * hx + (rz - pz) * hz)
end

-- [FP-DEBUT arracheuse-recul-entree-ligne] recherche de la manœuvre avant/arrière (aussi pour la comparaison avec le
-- chemin en marche avant de l'arracheuse, plus bas)
function M.search(task, p)
    local pose = task.joinTarget
    local x, z, hx, hz = task.io:tractorPose()
    local front, rear, half = M.footprint(task)
    local vr = task.opts ~= nil and task.opts.vineRows or nil
    local trailed = task.geo ~= nil and task.geo.trailed
    local radius = (task.geo ~= nil and task.geo.profile ~= nil and tonumber(task.geo.profile.turnRadius)) or 6
-- [FP-DEBUT arracheuse-recul-entree-ligne]
    -- (20/12, 1.7.4.7, champ 56, Varitron 470 : « Obstacle au demi-tour » au départ, demi-tour hors du champ alors
    -- qu'une simple marche arrière la mettait sur la ligne ; recherche arrêtée après 3 positions, machine au bord)
    -- arracheuse : bande derrière elle (sa largeur, ROOT_BACK m + son arrière) permise malgré la culture debout,
    -- dans le contour du champ seulement ; obstacles et eau toujours refusés
    local backZone = nil
    if task.geo ~= nil and task.geo.cutLeads then
        local bLen = M.ROOT_BACK + rear + 1
        local bHalf = half + M.MARGIN + 0.5
        backZone = function(cx, cz)
            local dx, dz = cx - x, cz - z
            local along = -(dx * hx + dz * hz)
            local side = dx * -hz + dz * hx
            return along >= -front and along <= bLen and math.abs(side) <= bHalf
        end
        log("%s : arracheuse : recul tout droit permis sur %.0f m derrière elle pour rejoindre la ligne", task:name(), M.ROOT_BACK)
    end
-- [FP-FIN arracheuse-recul-entree-ligne]
    local ctx = {
        start = { x = x, z = z, h = math.atan2(hz, hx) },
        goal = { x = p.ax, z = p.az, h = math.atan2(pose.dz, pose.dx) },
        radius = radius,
        front = front,
        rear = rear,
        halfWidth = half,
        margin = M.MARGIN,
        trail = M.TRAIL,
        boxMargin = M.BOX_MARGIN,
        boxMax = M.BOX_MAX,
        goalDist = M.GOAL_DIST,
        goalAngle = M.GOAL_ANGLE,
        maxNodes = M.MAX_NODES,
        reverseStraight = trailed or nil,
        cellBlocked = M.cellBlocked(task, backZone), -- [FP arracheuse-recul-entree-ligne]
    }
    -- vigne : jamais de recul dans un couloir (avant ni arrière de l'attelage)
    if vr ~= nil and FPPlanVines ~= nil and FPPlanVines.inLane ~= nil then
        local sh = math.atan2(hz, hx)
        ctx.stepOk = function(px, pz, h, dir)
            if dir >= 0 then
                return true
            end
            local c, s = math.cos(h), math.sin(h)
            -- [FP Manoeuvre-traine-couloir-fini] outil traîné : recul tout droit permis dans le couloir qu'il vient de
            -- faire (sur son tracé, même cap qu'au départ)
            if trailed and math.abs(math.atan2(math.sin(h - sh), math.cos(h - sh))) <= math.rad(M.TRAIL_ANGLE)
                and math.abs((px - x) * -hz + (pz - z) * hx) <= M.TRAIL_LATERAL then
                return true
            end
            for _, a in ipairs({ front, 0, -rear }) do
                local ok, inside = pcall(FPPlanVines.inLane, vr, px + a * c, pz + a * s, c, s)
                if ok and inside then
                    return false
                end
            end
            return true
        end
    end
    return ADFrontShunt.newSearch(ctx), front, rear, half, trailed
end
-- [FP-FIN arracheuse-recul-entree-ligne]

-- début de la recherche ; true si lancée (self.planning en état « calcul »)
function M.start(task, p)
    if not M.ON or ADFrontShunt == nil or ADFrontShunt.newSearch == nil or p == nil or p.ax == nil or p.j == nil then
        return false
    end
    local pose = task.joinTarget
    if pose == nil then
        return false
    end
    task.maneuverTried = task.maneuverTried or {}
    if task.maneuverTried[p.j] then
        return false
    end
    task.maneuverTried[p.j] = true
    local s, front, rear, half, trailed = M.search(task, p) -- [FP arracheuse-recul-entree-ligne] calcul mis à part
    if s.done then
        log("%s : manœuvre avant/arrière vers le point %d : pas de recherche (%s)", task:name(), p.j - 1, tostring(s.why))
        return false
    end
    log("%s : aucun chemin en marche avant vers le point %d : recherche d'une manœuvre avant/arrière (emprise %.1f m devant, %.1f m derrière, %.1f m de large, rayon %.1f m%s)",
        task:name(), p.j - 1, front, rear, 2 * half, s.radius, trailed and ", recul tout droit" or "")
    local handle = {}
    function handle.update(_, dt)
        if not ADFrontShunt.step(s, ADFrontShunt.NODES_PER_FRAME) then
            return "running"
        end
        if s.path == nil or #s.path == 0 then
            log("%s : pas de manœuvre avant/arrière vers le point %d (%s, %d positions)", task:name(), p.j - 1, tostring(s.why), s.nodes)
            return "none"
        end
        return "manoeuvre", s.path
    end
    task.planning = { handle = handle, start = task.io:now(), ax = p.ax, az = p.az, why = p.why, zones = p.zones, back = p.back, j = p.j, maneuver = true }
    task:setState("calcul")
    return true
end

-- manœuvre trouvée : tronçons avant / arrière, puis ligne d'approche
function T:queueManeuver(p, path)
    local length, switches, back = ADFrontShunt.summary(path)
    log("%s : manœuvre trouvée vers le point %d : %.0f m dont %.0f m en marche arrière, %d changement(s) de sens", self:name(), p.j - 1, length, back,
        switches)
    local x, z = self.io:tractorPose()
    local trailed = self.geo ~= nil and self.geo.trailed
    local toolBack = 0
    if trailed then
        local px, pz, hx, hz = self.io:tractorPose()
        local ox, oz = self.io:toolPose()
        toolBack = max(0, (px - ox) * hx + (pz - oz) * hz)
    end
    self.obs = nil
    -- [FP outil-baisse-gardee] (28/12, Terra Dos champ 27, point 238 : reprise en plein rang par une marche arrière, la baisse
    -- demandée par startJoin était effacée ici : 145 m roulés coupe levée et arrêtée) baisse au point visé gardée
    local low = self.forceLower
    self:resetDriving()
    self.forceLower = low
    self.joinIdx = p.j
    self.idx = p.j
    self.queue = {}
    local prev = { x = x, z = z, h = nil }
    local i = 1
    while i <= #path do
        local dir = path[i].dir
        local run = { { x = prev.x, z = prev.z, h = prev.h } }
        while i <= #path and path[i].dir == dir do
            run[#run + 1] = path[i]
            i = i + 1
        end
        local last = run[#run]
        if dir < 0 then
            if trailed then
                -- outil traîné : recul tout droit, conduit par l'outil
                local pts = {}
                for _, q in ipairs(run) do
                    local h = q.h or last.h
                    pts[#pts + 1] = { x = q.x - math.cos(h) * toolBack, z = q.z - math.sin(h) * toolBack }
                end
                self:queueLeg(self:virtualLeg(pts, true, "tool", "manoeuvre", F.REVERSE_SPEED_TRAILED, true))
            else
                self:queueLeg(self:virtualLeg(run, true, "tractor", "manoeuvre", F.REVERSE_SPEED, true))
            end
        else
            self:queueLeg(self:virtualLeg(run, false, "tractor", "manoeuvre", F.APPROACH_SPEED, true))
        end
        prev = last
    end
    local pose = self.joinTarget
    self:queueLeg(self:virtualLeg({ { x = prev.x, z = prev.z }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
    self:setState("chemin")
end

-- « aucun chemin » : manœuvre avant/arrière d'abord (sauf nouvel essai avec une ligne d'approche plus courte)
local baseOnNoPath = T.onNoPath
function T:onNoPath(p)
    if p ~= nil and not p.maneuver and p.j ~= nil then
        local short = self.shortApproach ~= nil and self:shortApproach() or 0
        if not (p.back ~= nil and p.back > short + 0.5) and M.start(self, p) then
            return
        end
    end
    return baseOnNoPath(self, p)
end

-- la manœuvre suivante repart de zéro une fois sur le plan
local baseStartLeg = T.startLeg
function T:startLeg(leg)
    if leg ~= nil and not leg.virtual then
        self.maneuverTried = nil
    end
    return baseStartLeg(self, leg)
end

-- [FP-DEBUT arracheuse-recul-entree-ligne]
-- (20/12, champ 56, Varitron 470 : demi-tour hors du champ au départ, une marche arrière suffisait)
-- arracheuse : chemin en marche avant trouvé -> manœuvre avant/arrière calculée aussi ; la plus rapide est gardée.
-- Temps estimé : marche avant du chemin à TRANSIT_SPEED, ralentie à ROOT_TURN_KMH dans les virages (cap qui tourne de
-- plus de ROOT_TURN_DEG en ROOT_TURN_WIN m) ; manœuvre : avant à APPROACH_SPEED, arrière à REVERSE_SPEED,
-- ROOT_SWITCH_S s par changement de sens (arrêt, inversion). Les deux finissent au début de la ligne d'approche.
-- Chemin en marche avant qui sort du champ et de sa bordure (arrêt garanti en route) : marche arrière gardée si trouvée.
M.ROOT_COMPARE = true
M.ROOT_TURN_KMH = 6       -- km/h dans un virage du chemin (traces : demi-tour de 1,9 m de rayon pris à 6 km/h)
M.ROOT_TURN_DEG = 20      -- ° de cap
M.ROOT_TURN_WIN = 5       -- m
M.ROOT_SWITCH_S = 3       -- s par changement de sens

-- temps estimé (s) du chemin en marche avant
function M.forwardTime(path)
    local t, len = 0, 0
    local vT = (F.TRANSIT_SPEED or 15) / 3.6
    local vC = M.ROOT_TURN_KMH / 3.6
    for i = 2, #path do
        local ax, az, bx, bz = path[i - 1].x, path[i - 1].z, path[i].x, path[i].z
        local d = sqrt((bx - ax) ^ 2 + (bz - az) ^ 2)
        len = len + d
        local turn = 0
        -- cap qui tourne autour de ce tronçon (fenêtre de ROOT_TURN_WIN m de chaque côté)
        local j0, j1, w0, w1 = i - 1, i, 0, 0
        while j0 > 1 and w0 < M.ROOT_TURN_WIN do
            w0 = w0 + sqrt((path[j0].x - path[j0 - 1].x) ^ 2 + (path[j0].z - path[j0 - 1].z) ^ 2)
            j0 = j0 - 1
        end
        while j1 < #path and w1 < M.ROOT_TURN_WIN do
            w1 = w1 + sqrt((path[j1 + 1].x - path[j1].x) ^ 2 + (path[j1 + 1].z - path[j1].z) ^ 2)
            j1 = j1 + 1
        end
        if j0 < i - 1 and j1 > i then
            local h0 = math.atan2(path[i - 1].z - path[j0].z, path[i - 1].x - path[j0].x)
            local h1 = math.atan2(path[j1].z - path[i].z, path[j1].x - path[i].x)
            turn = math.abs(math.atan2(math.sin(h1 - h0), math.cos(h1 - h0)))
        end
        t = t + d / ((turn > math.rad(M.ROOT_TURN_DEG)) and vC or vT)
    end
    return t, len
end

-- temps estimé (s) de la manœuvre avant/arrière
function M.maneuverTime(path)
    local length, switches, back = ADFrontShunt.summary(path)
    local t = (length - back) / ((F.APPROACH_SPEED or 10) / 3.6) + back / ((F.REVERSE_SPEED or 6) / 3.6) + switches * M.ROOT_SWITCH_S
    return t, length, switches, back
end
local baseUpdatePlanning = T.updatePlanning
function T:updatePlanning(dt)
    local p = self.planning
    if M.ON and M.ROOT_COMPARE and p ~= nil and p.handle ~= nil and not p.maneuver and not p.rootCompare and p.j ~= nil
        and p.ax ~= nil and self.geo ~= nil and self.geo.cutLeads and ADFrontShunt ~= nil and ADFrontShunt.newSearch ~= nil then
        p.rootCompare = true
        local task, fwd, st = self, p.handle, {}
        p.handle = {}
        function p.handle.update(_, dt2)
            if st.status == nil then
                local status, path = fwd:update(dt2)
                if status == "running" then
                    return "running"
                end
                st.status, st.path = status, path
                if status ~= "ok" or path == nil or #path < 2 or task.joinTarget == nil then
                    return status, path
                end
                st.search = M.search(task, p)
                if st.search == nil or st.search.done then
                    return status, path
                end
            end
            if not ADFrontShunt.step(st.search, ADFrontShunt.NODES_PER_FRAME) then
                return "running"
            end
            local tF, len = M.forwardTime(st.path)
            local outside = nil
            local o = task.opts or {}
            local field = o.field or (o.plan ~= nil and o.plan.boundary) or nil
            for _, q in ipairs(st.path) do
                local inField = field == nil or FPPlanGeometry == nil or FPPlanGeometry.inside(field, q.x, q.z) == true
                local ok, border = pcall(function() return o.outside ~= nil and o.outside(q.x, q.z) == true end)
                if not inField and not (ok and border) then
                    outside = q
                    break
                end
            end
            if outside ~= nil then
                log("%s : arracheuse : le chemin en marche avant vers le point %d sort du champ et de sa bordure en (%.0f, %.0f)", task:name(), p.j - 1,
                    outside.x, outside.z)
                tF = math.huge
            end
            local s = st.search
            if s.path ~= nil and #s.path > 0 then
                local tM, length, switches, back = M.maneuverTime(s.path)
                if tM < tF then
                    log("%s : arracheuse : marche arrière plus rapide vers le point %d : %.0f s (%.0f m dont %.0f m en arrière, %d changement(s) de sens) contre %.0f s en marche avant (%.0f m) : gardée",
                        task:name(), p.j - 1, tM, length, back, switches, tF, len)
                    return "manoeuvre", s.path
                end
                log("%s : arracheuse : marche avant gardée vers le point %d : %.0f s (%.0f m) contre %.0f s avec marche arrière", task:name(), p.j - 1, tF, len, tM)
            else
                log("%s : arracheuse : marche avant gardée vers le point %d : %.0f s (%.0f m) ; pas de manœuvre avec marche arrière (%s)", task:name(), p.j - 1,
                    tF, len, tostring(s.why))
            end
            return st.status, st.path
        end
    end
    return baseUpdatePlanning(self, dt)
end
-- [FP-FIN arracheuse-recul-entree-ligne]

-- [FP-DEBUT arracheuse-avant-arriere-jonction]
-- (20/12, 1.7.5.3, champ 56, Varitron 470 : départ par la jonction directe, marche arrière jamais calculée) arracheuse :
-- avant la jonction directe en marche avant, manœuvre avec marche arrière calculée ; gardée si son temps estimé est
-- plus court que celui de la marche avant (ligne droite + arcs au rayon du plan pour tourner vers le point et s'y
-- aligner, à ROOT_TURN_KMH) ; sinon la jonction habituelle reprend
local baseForwardJoin = T.forwardJoin
function T:forwardJoin(j, ax, az, pose, zones, why, back)
    if M.ON and self.geo ~= nil and self.geo.cutLeads and j ~= nil and pose ~= nil and ADFrontShunt ~= nil
        and ADFrontShunt.newSearch ~= nil and self.joinTarget ~= nil then
        self.rootFirstDone = self.rootFirstDone or {}
        if not self.rootFirstDone[j] then
            self.rootFirstDone[j] = true
            local p = { ax = ax, az = az, j = j, why = why, zones = zones, back = back }
            local s = M.search(self, p)
            if s ~= nil and not s.done then
                local x, z, hx, hz = self.io:tractorPose()
                local r = math.max(ADFrontShunt.MIN_RADIUS, s.radius or 6)
                local d = sqrt((ax - x) ^ 2 + (az - z) ^ 2)
                local bx, bz = (ax - x) / max(d, 0.01), (az - z) / max(d, 0.01)
                local a1 = math.abs(F.angle(hx, hz, bx, bz))
                local a2 = math.abs(F.angle(bx, bz, pose.dx, pose.dz))
                local arcs = r * (a1 + a2)
                local tF = max(0, d - arcs) / ((F.TRANSIT_SPEED or 15) / 3.6) + arcs / (M.ROOT_TURN_KMH / 3.6)
                local task = self
                local handle = {}
                function handle.update(_, dt)
                    if not ADFrontShunt.step(s, ADFrontShunt.NODES_PER_FRAME) then
                        return "running"
                    end
                    if s.path ~= nil and #s.path > 0 then
                        local tM, length, switches, nb = M.maneuverTime(s.path)
                        if tM < tF then
                            log("%s : arracheuse : marche arrière plus rapide vers le point %d : %.0f s (%.0f m dont %.0f m en arrière) contre %.0f s estimées en marche avant : gardée",
                                task:name(), j - 1, tM, length, nb, tF)
                            return "manoeuvre", s.path
                        end
                        log("%s : arracheuse : marche avant estimée plus rapide vers le point %d (%.0f s contre %.0f s)", task:name(), j - 1, tF, tM)
                    else
                        log("%s : arracheuse : pas de manœuvre avec marche arrière vers le point %d (%s), marche avant", task:name(), j - 1, tostring(s.why))
                    end
                    return "none"
                end
                self.planning = { handle = handle, start = self.io:now(), ax = ax, az = az, why = why, zones = zones, back = back, j = j,
                    maneuver = true, rootFirst = true }
                self:setState("calcul")
                return true
            end
        end
    end
    return baseForwardJoin(self, j, ax, az, pose, zones, why, back)
end

-- marche arrière pas gardée : la jonction habituelle reprend (rootFirstDone : une fois par point)
local baseOnNoPathRoot = T.onNoPath
function T:onNoPath(p)
    if p ~= nil and p.rootFirst then
        return self:startJoin(p.j, p.zones, p.why, p.back)
    end
    return baseOnNoPathRoot(self, p)
end

local baseStartLegRoot = T.startLeg
function T:startLeg(leg)
    if leg ~= nil and not leg.virtual then
        self.rootFirstDone = nil
    end
    return baseStartLegRoot(self, leg)
end
-- [FP-FIN arracheuse-avant-arriere-jonction]

return T
