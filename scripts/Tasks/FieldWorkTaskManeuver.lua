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

local log = FieldWorkTask.log or function(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    print("[FP-Plan] " .. (ok and text or tostring(fmt)))
end

local sqrt, max = math.sqrt, math.max

-- case refusée pour la manœuvre
function M.cellBlocked(task)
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
    return front, max(rear, back), max(width, toolWidth) / 2
end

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
    local x, z, hx, hz = task.io:tractorPose()
    local front, rear, half = M.footprint(task)
    local vr = task.opts ~= nil and task.opts.vineRows or nil
    local trailed = task.geo ~= nil and task.geo.trailed
    local radius = (task.geo ~= nil and task.geo.profile ~= nil and tonumber(task.geo.profile.turnRadius)) or 6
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
        cellBlocked = M.cellBlocked(task),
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
    local s = ADFrontShunt.newSearch(ctx)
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
    self:resetDriving()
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

return T
