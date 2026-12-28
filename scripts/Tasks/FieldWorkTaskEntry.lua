-- ============================================================================================================
-- FarmPilot : FieldWorkTaskEntry.lua
-- Travail au champ : rejoindre le début du plan depuis l'entrée du champ (tracteur arrivé par la route d'accès,
-- encore hors du champ et de sa bordure), même zone permise pour la ligne d'approche, le chemin direct, le
-- chercheur de chemin et le garde-fou ; repli quand le chercheur ne trouve rien plusieurs fois de suite.
-- 18/11/2026 (essai en jeu V1.1.3.8, ARION 570 + broyeur Scarabelot Green 9000 traîné 8,7 m, plan du champ 54,
-- entrée « Champ 52 » : ligne d'approche permise par la tâche (champ + bordure 6 m) mais cible refusée par le
-- chercheur de chemin (« cible emmurée »), départ hors zone ; « aucun chemin » et nouvel essai toutes les 10 s
-- sans fin, 0 km/h, rien au HUD)
--
-- Règles appliquées :
-- - couloirs de la jonction (posés à chaque jonction, avant le chemin direct et le chercheur de chemin, effacés au
--   premier tronçon du plan) : permis en plus du champ et de sa bordure, pour la tâche (onField, pointAllowed :
--   chemin direct, garde-fou) ET pour le chercheur de chemin (fpArea) : une seule zone pour tous ;
--   * entrée : tracteur (ou l'outil derrière lui) hors du champ et de sa bordure : couloir droit (ENTRY_HALF m de chaque côté) de
--     l'attelage jusqu'au champ, tout droit devant si le champ y est à moins de ENTRY_MAX m, sinon vers le point
--     du contour le plus proche, ENTRY_INSIDE m dans le champ ;
--   * ligne d'approche : déjà contrôlée sur son axe (champ + bordure) ; tolérance de côté APPROACH_HALF m (cases
--     du chercheur, côtés du train) et l'outil traîné derrière son début ;
--   * jamais sur une culture debout hors du champ (FPPlanBorder.hasCrop) ;
-- - repli après NOPATH_FALLBACK essais sans chemin vers le même point : tracteur hors du champ : entrée tout droit
--   dans le champ (tronçon « chemin » sur le couloir d'entrée) puis nouvel essai depuis le champ ; tracteur sur le
--   champ : au plus près, ligne droite jusqu'au début de la ligne d'approche (tracteur déjà à moins de
--   STRAIGHT_ANGLE du sens de la ligne, tracteur et outil sur le champ ou sa bordure), sinon début de la ligne repris plus loin (au plus SHIFT_FALLBACK m, morceau laissé au journal) ;
--   au-delà : arrêt « aucun chemin » comme avant (raison au HUD, FieldWorkTaskWait.lua), nouvel essai ;
-- - (18/11, essai V1.1.4.1 : chemin de 68 m pour un point à 7 m, il tourne en rond) chemin trouvé ABSURDE (plus de
--   ABSURD_FACTOR fois la distance + ABSURD_EXTRA m ; distance = plus courte courbe au rayon de braquage jusqu'au début de la
--   ligne d'approche dans son sens, demi-tour compris, au moins la ligne droite) : pas pris tel quel, mêmes replis que « aucun chemin » (entrée
--   tout droit, ligne droite, début de la ligne plus loin) ; aucun repli possible, ou déjà essayé pour ce point :
--   chemin gardé, ATTENTION au journal ;
-- - jamais de jonction sans fin : plus de JOIN_MAX chemins vers le même point sans arriver sur le plan : arrêt
--   « jonction impossible » (raison au HUD, nouvel essai comme « aucun chemin ») ;
-- - journal [FP-Plan] : couloirs, repli, essais.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask:startJoin, :directJoin, :onNoPath, :startLeg
-- (18/11 : :checkJoinPath, une ligne dans FieldWorkTask:updatePlanning)
-- et FieldWorkTaskGame.onField / pointAllowed. Chargé après FieldWorkTaskApproach.lua, FieldWorkTaskObstacle.lua et
-- FieldWorkTaskGame.lua (register.lua, liste des tâches).
-- ============================================================================================================

local T = FieldWorkTask
local F = FieldWorkTaskFollow
local log = FieldWorkTask.log
local sqrt, max, min = math.sqrt, math.max, math.min

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
T.ENTRY_HALF = 3.0        -- m de chaque côté du couloir d'entrée
T.ENTRY_MAX = 40          -- m au plus du tracteur au champ (tout droit devant)
T.ENTRY_INSIDE = 4        -- m dans le champ au bout du couloir d'entrée
T.APPROACH_HALF = 3.5     -- m de chaque côté de la ligne d'approche
T.NOPATH_FALLBACK = 2     -- essais sans chemin vers le même point avant le repli
T.SHIFT_FALLBACK = 30     -- m au plus : début de la ligne repris plus loin (repli sur le champ)
T.STRAIGHT_ANGLE = math.rad(35) -- ligne droite du repli : tracteur déjà à peu près dans le sens de la ligne
T.ABSURD_FACTOR = 3       -- chemin plus long que ABSURD_FACTOR × distance + ABSURD_EXTRA : absurde
T.ABSURD_EXTRA = 30       -- m
T.JOIN_MAX = 6            -- chemins vers le même point sans arriver sur le plan avant l'arrêt « jonction impossible »

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function segDist(px, pz, ax, az, bx, bz)
    local dx, dz = bx - ax, bz - az
    local l2 = dx * dx + dz * dz
    local t = 0
    if l2 > 1e-9 then
        t = max(0, min(1, ((px - ax) * dx + (pz - az) * dz) / l2))
    end
    local qx, qz = ax + dx * t - px, az + dz * t - pz
    return sqrt(qx * qx + qz * qz)
end

local function inCorridor(io, x, z)
    local list = io ~= nil and io.fpCorridors or nil
    if list == nil then
        return false
    end
    for _, c in ipairs(list) do
        if segDist(x, z, c.ax, c.az, c.bx, c.bz) <= c.r then
            if c.crop then
                return true -- couloir du carré d'entrée : la culture y est celle que la machine vient couper
            end
            if FPPlanBorder ~= nil and FPPlanBorder.hasCrop ~= nil and FPPlanBorder.hasCrop(x, z) == true then
                return false
            end
            return true
        end
    end
    return false
end

-- point du contour le plus proche
local function nearestOnBoundary(poly, x, z)
    local best, bx, bz = math.huge, nil, nil
    for i = 1, #poly do
        local a, b = poly[i], poly[i % #poly + 1]
        local dx, dz = b.x - a.x, b.z - a.z
        local l2 = dx * dx + dz * dz
        local t = l2 > 1e-9 and max(0, min(1, ((x - a.x) * dx + (z - a.z) * dz) / l2)) or 0
        local qx, qz = a.x + dx * t, a.z + dz * t
        local d = (qx - x) ^ 2 + (qz - z) ^ 2
        if d < best then
            best, bx, bz = d, qx, qz
        end
    end
    return bx, bz
end

-- ------------------------------------------------------------------------------------------------------------
-- Zone : champ + bordure, ou un couloir de la jonction
-- ------------------------------------------------------------------------------------------------------------
local GM = FieldWorkTaskGame
if GM ~= nil then
    local baseOnField = GM.onField
    function GM.onField(io, x, z)
        if baseOnField(io, x, z) then
            return true
        end
        return inCorridor(io, x, z)
    end
    local baseAllowed = GM.pointAllowed
    function GM.pointAllowed(io, x, z)
        if baseAllowed(io, x, z) then
            return true
        end
        return inCorridor(io, x, z)
    end
end

-- sur le champ ou sa bordure, sans les couloirs
function T:onFieldPlain(x, z)
    local io = self.io
    if io.onField == nil then
        return true
    end
    local saved = io.fpCorridors
    io.fpCorridors = nil
    local ok = io:onField(x, z)
    io.fpCorridors = saved
    return ok == true
end

-- point d'entrée : tout droit devant si le champ y est, sinon le point du contour le plus proche ; nil si sur le champ
function T:entryPoint()
    local x, z, hx, hz = self.io:tractorPose()
    if self:onFieldPlain(x, z) then
        return nil
    end
    for s = 1, T.ENTRY_MAX do
        if self:onFieldPlain(x + hx * s, z + hz * s) then
            local e = s + T.ENTRY_INSIDE
            return x + hx * e, z + hz * e, s
        end
    end
    local poly = (self.plan ~= nil and self.plan.boundary) or self.io.boundary
    if poly == nil or #poly < 3 then
        return nil
    end
    local bx, bz = nearestOnBoundary(poly, x, z)
    local dx, dz = F.norm(bx - x, bz - z)
    local d = sqrt((bx - x) ^ 2 + (bz - z) ^ 2)
    if d > T.ENTRY_MAX then
        return nil
    end
    return bx + dx * T.ENTRY_INSIDE, bz + dz * T.ENTRY_INSIDE, d
end

-- couloirs de la jonction vers la ligne d'approche (ax, az) -> (pose.tx, pose.tz)
function T:setJoinCorridors(ax, az, pose)
    local io = self.io
    local g = self.geo
    local list = {}
    io.fpCorridors = nil
    local ex, ez, dist = self:entryPoint()
    local x, z, hx, hz = io:tractorPose()
    local back = (g.trailed and ((g.h or 0) + (g.L or 0)) or (g.behind or 0)) + 2
    if ex == nil and not self:onFieldPlain(x - hx * back, z - hz * back) then
        -- tracteur entré, outil encore sur l'entrée : couloir jusqu'au tracteur
        ex, ez, dist = x + hx * T.ENTRY_INSIDE, z + hz * T.ENTRY_INSIDE, 0
    end
    if ex ~= nil then
        list[#list + 1] = { ax = x - hx * back, az = z - hz * back, bx = ex, bz = ez, r = T.ENTRY_HALF, what = "entrée" }
        if self.entryLogged ~= self.idx then
            self.entryLogged = self.idx
            log("%s : tracteur hors du champ et de sa bordure : couloir d'entrée de %.0f m jusqu'au champ (%.1f, %.1f), même zone pour le chemin direct et le chercheur",
                self:name(), dist or 0, ex, ez)
        end
    end
    local tail = (g.trailed and ((g.h or 0) + (g.L or 0)) or 0) + (g.toolLen or 2) / 2 + (g.behind or 0) + 2
    list[#list + 1] = { ax = ax - pose.dx * tail, az = az - pose.dz * tail, bx = pose.tx, bz = pose.tz, r = T.APPROACH_HALF, what = "approche" }
    io.fpCorridors = list
    return list
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
local baseDirectJoin = T.directJoin
function T:directJoin(ax, az, pose, zones, why, back)
    self:setJoinCorridors(ax, az, pose)
    return baseDirectJoin(self, ax, az, pose, zones, why, back)
end

-- ------------------------------------------------------------------------------------------------------------
-- Du dégagement de l'entrée au premier tour
-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT ventor-premier-tour]
-- (24/12, Ventor 4150 champ 56, 1.8.0.3 16:42 et 1.8.0.4 17:50 : le dernier recul du dégagement vise un point hors du
-- champ, sur le chemin, dans l'axe de la dernière passe ; arrêtée 4 m avant par un arbre, coupe à 9 m du début du 1er
-- tour : « aucune manoeuvre », point visé dans un obstacle, calcul de chemin jusqu'à 60 s par essai, 3 min 20 la 1re
-- fois) arracheuse à coupe loin devant : le dernier recul du dégagement est remplacé par un recul en courbe qui finit dans
-- l'axe du 1er tour, coupe au premier point pas encore coupé ; elle y pose la coupe et part. Déjà sortie, ou reprise
-- depuis le chemin : elle avance d'abord tout droit, juste ce qu'il faut pour ce recul. Arrêtée par un objet pendant le
-- recul : déjà dans l'axe, la coupe est posée là ; sinon nouvel essai d'ici, l'objet évité. Rien de possible : comme avant.
T.FIRST_RADII = { 2.0, 1.6, 1.3, 1.1 } -- x le rayon de braquage : rayons du recul, du plus large au plus serré
T.FIRST_STRAIGHT = { 6, 3 }  -- m tout droit dans l'axe du tour au bout du recul
T.FIRST_STEP = 3             -- m entre deux départs de recul essayés en avançant
T.FIRST_AHEAD = 45           -- m avancés au plus avant le recul
T.FIRST_FAR = 60             -- m : début du tour plus loin que ça : chemin habituel
T.FIRST_RUN = 25             -- m de tour déjà coupés au plus : au-delà, reprise habituelle
T.FIRST_TURN = math.rad(120) -- virage total au plus dans le recul
T.FIRST_CLEAR = 0.4          -- m laissés entre la machine et un objet fixe connu
T.FIRST_RADAR = 45           -- m : objets fixes connus regardés autour de la machine
T.FIRST_TRIES = 4            -- essais au plus par départ de tour
T.FIRST_WAIT = 2500          -- ms arrêtée par un objet pendant ce recul avant de décider
T.FIRST_ON = 0.6             -- m de côté : coupe dans l'axe du tour...
T.FIRST_ON_ANGLE = math.rad(8) -- ... et cap à moins de ça
T.FIRST_LEFT = 8             -- m de tour laissés au plus quand un objet arrête le recul

-- premier morceau du 1er tour, juste après le dégagement de l'entrée, encore à faire : j (morceau j - 1 -> j), j0 (son
-- vrai début, coupé ou non) ; nil si le plan n'a pas de dégagement ou si le tour est déjà commencé plus loin
function T:firstRing()
    local wps, an = self.wps, self.an
    if wps == nil or an == nil or not self:longFront() then
        return nil
    end
    local E = 0
    while wps[E + 1] ~= nil and wps[E + 1].rootEntry == true do
        E = E + 1
    end
    if E < 2 then
        return nil
    end
    local j0
    for k = E + 2, min(#wps, E + 12) do
        local a, b = wps[k - 1], wps[k]
        if an.down[k - 1] and a.ring ~= nil and not a.reverse and not b.reverse and not b.liveTurn
            and (b.x - a.x) ^ 2 + (b.z - a.z) ^ 2 >= 1 then
            j0 = k
            break
        end
    end
    if j0 == nil then
        return nil
    end
    local SS = FieldWorkTaskStartScript
    if SS == nil or SS.firstUncut == nil or PathFinderModule == nil or PathFinderModule.getMapCropAt == nil then
        return j0, j0
    end
    local u = SS.firstUncut(wps, E + 1)
    if u == nil then
        return nil
    end
    local j, run = j0, 0
    while j <= u do
        local a, b = wps[j - 1], wps[j]
        run = run + sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        if run > T.FIRST_RUN or wps[j + 1] == nil or not an.down[j] or wps[j + 1].reverse or wps[j + 1].liveTurn then
            return nil
        end
        j = j + 1
    end
    return j, j0
end

-- morceau du 1er tour où est la coupe, machine dans son axe, pas plus de T.FIRST_LEFT m après le début à faire ; m passés
function T:firstRingOn(j)
    local wps = self.wps
    local ox, oz = self.io:toolPose()
    local _, _, hx, hz = self.io:tractorPose()
    local done = 0
    for k = j, #wps do
        local a, b = wps[k - 1], wps[k]
        if b.reverse or b.liveTurn or not self.an.down[k - 1] or done > T.FIRST_LEFT then
            return nil
        end
        local dx, dz = F.norm(b.x - a.x, b.z - a.z)
        local l = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        local lx, lz = F.left(dx, dz)
        local along = (ox - a.x) * dx + (oz - a.z) * dz
        if along <= l and along >= -0.5 then
            local side = math.abs((ox - a.x) * lx + (oz - a.z) * lz)
            if side <= T.FIRST_ON and math.abs(F.angle(dx, dz, hx, hz)) <= T.FIRST_ON_ANGLE and done + max(0, along) <= T.FIRST_LEFT then
                return k, done + max(0, along)
            end
            return nil
        end
        done = done + l
    end
    return nil
end

-- machine en morceaux { z0, z1, l, r } (repère du point de conduite) : parties mesurées, sinon la fiche du jeu
local function firstShape(task)
    local FA = FieldWorkTaskFieldAvoid
    local ok, list = pcall(function() return FA ~= nil and FA.parts ~= nil and FA.parts(task) or nil end)
    if ok and type(list) == "table" and #list > 0 then
        return list
    end
    local v = task.vehicle
    local px, pz, hx, hz = task.io:tractorPose()
    local size = type(v.size) == "table" and v.size or {}
    local L, W, z = (tonumber(size.length) or 12) / 2, (tonumber(size.width) or 3.5) / 2, 0
    if v.rootNode ~= nil then
        local rx, _, rz = getWorldTranslation(v.rootNode)
        z = (rx - px) * hx + (rz - pz) * hz
    end
    return { { z0 = z - L, z1 = max(z + L, -(task.geo.behind or 0) + 1), l = W, r = W } }
end

-- objets fixes connus : carte du radar et objets déjà rencontrés
local function firstObjects(task, extra)
    local out = {}
    local px, pz = task.io:tractorPose()
    if task.io.radarAround ~= nil then
        for _, c in ipairs(task.io:radarAround(px, pz, T.FIRST_RADAR)) do
            if c.kind == "fixe" then
                out[#out + 1] = c
            end
        end
    end
    for _, z in ipairs(task.obstacleZones or {}) do
        out[#out + 1] = z
    end
    if extra ~= nil and extra.x ~= nil then
        out[#out + 1] = extra
    end
    return out
end

-- la machine tient-elle ici (point de conduite, cap), sans objet connu et sans autre champ sous elle ? crop : ni culture
-- debout sous ses roues
local function firstFree(task, shape, objs, x, z, hx, hz, crop)
    local lx, lz = F.left(hx, hz)
    local rear = 0
    for _, p in ipairs(shape) do
        rear = min(rear, p.z0)
        for _, o in ipairs(objs) do
            local a, b = (o.x - x) * hx + (o.z - z) * hz, (o.x - x) * lx + (o.z - z) * lz
            if a >= p.z0 - T.FIRST_CLEAR and a <= p.z1 + T.FIRST_CLEAR and b <= p.l + T.FIRST_CLEAR and b >= -p.r - T.FIRST_CLEAR then
                return false
            end
        end
    end
    local B, G = FPPlanBorder, FPPlanGeometry
    if B ~= nil and B.hasCrop ~= nil then
        local field = (task.plan ~= nil and task.plan.boundary) or task.io.boundary
        for _, d in ipairs({ rear, 0 }) do
            local qx, qz = x + hx * d, z + hz * d
            local inside = field ~= nil and G ~= nil and G.inside(field, qx, qz)
            if (not inside or crop) and B.hasCrop(qx, qz) == true then
                return false
            end
            if not inside and B.isWater ~= nil and B.isWater(qx, qz) == true then
                return false
            end
        end
    end
    return true
end

-- recul en courbe jusqu'à l'axe du 1er tour, au besoin après une avance tout droit ; true si la machine part
function T:firstRingStart(why, extra)
    local j, j0 = self:firstRing()
    local G = FPPlanGeometry
    if j == nil or G == nil or G.dubins == nil or (self.firstTries or 0) >= T.FIRST_TRIES then
        return false
    end
    local p = self:joinPose(j)
    local x, z, hx, hz = self.io:tractorPose()
    if (x - p.tx) ^ 2 + (z - p.tz) ^ 2 > T.FIRST_FAR ^ 2 then
        return false
    end
    local shape, objs = firstShape(self), firstObjects(self, extra)
    local R = (self.geo.profile ~= nil and tonumber(self.geo.profile.turnRadius)) or 8
    local best
    local ends = {}
    for i, st in ipairs(T.FIRST_STRAIGHT) do -- bout du recul : libre dans l'axe du tour ?
        ends[i] = true
        for d = 0, st do
            ends[i] = ends[i] and firstFree(self, shape, objs, p.tx + p.dx * d, p.tz + p.dz * d, p.dx, p.dz, false)
        end
    end
    for pass = 1, 2 do -- d'abord sans rouler sur la culture debout
        for s = 0, T.FIRST_AHEAD, T.FIRST_STEP do
            local sx, sz = x + hx * s, z + hz * s
            local ok = s == 0
            for d = s - T.FIRST_STEP + 1, s do
                ok = s == 0 or firstFree(self, shape, objs, x + hx * d, z + hz * d, hx, hz, pass == 1)
                if not ok then
                    break
                end
            end
            if not ok then
                break
            end
            for _, k in ipairs(T.FIRST_RADII) do
                for i, st in ipairs(T.FIRST_STRAIGHT) do
                    local ax, az = p.tx + p.dx * st, p.tz + p.dz * st
                    local pts, len
                    if ends[i] then
                        pts, len = G.dubins({ x = ax, z = az }, math.atan2(p.dz, p.dx), { x = sx, z = sz }, math.atan2(hz, hx), R * k, 1)
                    end
                    if pts ~= nil and #pts > 1 then
                        table.insert(pts, 1, { x = ax, z = az })
                        if T.totalTurn(pts) <= T.FIRST_TURN then
                            local free = true
                            for m = 2, #pts do
                                local ux, uz, ul = F.norm(pts[m].x - pts[m - 1].x, pts[m].z - pts[m - 1].z)
                                if (ul == nil or ul > 0.01) and not firstFree(self, shape, objs, pts[m].x, pts[m].z, ux, uz, pass == 1 and m < #pts) then
                                    free = false
                                    break
                                end
                            end
                            if free then
                                best = { s = s, sx = sx, sz = sz, pts = pts, len = len + st, r = R * k }
                                break
                            end
                        end
                    end
                end
                if best ~= nil then
                    break
                end
            end
            if best ~= nil then
                break
            end
        end
        if best ~= nil then
            break
        end
    end
    self.firstTries = (self.firstTries or 0) + 1
    if best == nil then
        log("%s : %s : pas de recul possible jusqu'à l'axe du premier tour (point %d), chemin habituel", self:name(), tostring(why), j - 1)
        if extra ~= nil then
            self.firstTries = T.FIRST_TRIES -- même place, mêmes objets : pas de nouvel essai à chaque image
        end
        return false
    end
    if self.toolCmd == "down" then
        self:toolUp("départ du premier tour", self.idx)
    end
    local rev = {}
    for i = #best.pts, 1, -1 do
        rev[#rev + 1] = best.pts[i]
    end
    rev[#rev + 1] = { x = p.tx, z = p.tz }
    self.obs = nil
    self:resetDriving()
    self.idx, self.joinIdx, self.joinTarget = j, j, p
    self.forceLower = j - 1
    if best.s > 0.5 then
        self:queueLeg(self:virtualLeg({ { x = x, z = z }, { x = best.sx, z = best.sz } }, false, "tractor", "avance avant le premier tour", F.TURN_SPEED, true))
    end
    local leg = self:virtualLeg(rev, true, "tractor", "recul au premier tour", F.REVERSE_SPEED, true)
    leg.firstRing = j
    leg.entryBack = true -- l'arrière sort par l'entrée, comme aux autres reculs du dégagement : sortie voulue
    self:queueLeg(leg)
    log("%s : %s : premier tour : %srecul en courbe de %.0f m (rayon %.1f m) jusque dans l'axe du tour, coupe posée au point %d (%d point(s) déjà coupé(s))",
        self:name(), tostring(why), best.s > 0.5 and string.format("avance de %.0f m, puis ", best.s) or "", best.len, best.r, j - 1, j - j0)
    self:setState("manoeuvre")
    return true
end

-- objet qui arrête ce recul : coupe déjà dans l'axe du tour, elle part d'ici ; sinon nouvel essai d'ici ; true si elle repart
function T:firstRingStopped(o)
    local j = self.leg.firstRing
    local k, left = self:firstRingOn(j)
    if k == nil then
        if o ~= nil and o.x ~= nil then
            self:addObstacleZone(o)
        end
        return self:firstRingStart("recul au premier tour arrêté", o)
    end
    log("%s : recul au premier tour arrêté par un objet, coupe déjà dans l'axe : posée ici, %.1f m après le début", self:name(), left)
    self.obs = nil
    self:resetDriving()
    self.idx = k
    self.forceLower = k - 1
    self:setState("rang")
    return true
end

local baseFirstObstacle = T.updateObstacle
function T:updateObstacle(dt)
    local ob, leg = self.obs, self.leg
    if ob ~= nil and leg ~= nil and leg.firstRing ~= nil and self.state == "obstacle" and (ob.o == nil or ob.o.vehicle == nil) then
        if self.io:now() - ob.t0 >= T.FIRST_WAIT then
            if self.io:obstacle(true) ~= nil and self:firstRingStopped(ob.o) then
                return
            end
        elseif ob.fixedNow then -- objet déjà connu : même décision, pas de recul de dégagement
            self.io:hold(dt)
            return
        end
    end
    return baseFirstObstacle(self, dt)
end

-- dernier recul du dégagement : dernier tronçon de points rootEntry avant le parcours
local function lastEntryBack(task, leg)
    if leg == nil or leg.virtual or not leg.reverse or leg.k1 == nil or not task:longFront() then
        return false
    end
    local wps = task.wps
    local w = wps[leg.k1]
    if w == nil or w.rootEntry ~= true then
        return false
    end
    for k = leg.k1 + 1, leg.k1 + 3 do
        if wps[k] == nil or wps[k].rootEntry ~= true then
            return true
        end
    end
    return false
end

-- point visé dans le début du 1er tour (jonction après le dégagement, reprise), machine pas encore devant lui
function T:firstRingJoin(j, why)
    local f, f0 = self:firstRing()
    if j == nil or f == nil or j < f0 - 3 or j > f + 1 or self:firstRingOn(f) ~= nil then
        return false
    end
    local p = self:joinPose(f)
    local x, z, hx, hz = self.io:tractorPose()
    local lx, lz = F.left(p.dx, p.dz)
    if math.abs((x - p.tx) * lx + (z - p.tz) * lz) <= T.FIRST_ON and math.abs(F.angle(p.dx, p.dz, hx, hz)) <= T.FIRST_ON_ANGLE
        and (x - p.tx) * p.dx + (z - p.tz) * p.dz <= 0 then
        return false -- déjà devant le tour, dans son axe : elle avance
    end
    return self:firstRingStart(why)
end
-- [FP-FIN ventor-premier-tour]

-- [FP-DEBUT ventor-reprise-sur-place]
-- (24/12 21h44, 1.8.0.6, Ventor 4150 champ 56 : 4 reprises au milieu du 5e tour, coupe à moins d'1 m de la ligne, machine à
-- 10-11 degrés de biais ; point pris sous la cabine, 7 à 10 m derrière la coupe : boucle de 77 à 83 m dans la culture pour
-- y ramener la coupe) arracheuse à coupe loin devant, reprise : morceau du même rang sous la coupe, jusqu'à HERE_SIDE m de
-- côté et HERE_ANGLE de biais : coupe baissée sur place, elle repart tout droit et revient sur la ligne en travaillant,
-- sans recul ni demi-tour
T.RESUME_WHY = { ["reprise"] = true, ["reprise après pause"] = true, ["reprise sans plein"] = true }
T.HERE_SIDE = 3.0             -- m de côté au plus
T.HERE_ANGLE = math.rad(45)   -- biais au plus
T.HERE_SIDE_ALL = 1.6         -- [FP arracheuse-reprise-sur-place] les mêmes pour les autres arracheuses (au-delà, au 1er tour,
T.HERE_ANGLE_ALL = math.rad(15) -- la coupe sort du champ avant d'être revenue sur la ligne : chemin comme avant)
T.HERE_REACH = 60             -- m de rang regardés avant et après le point visé
T.HERE_BEFORE = 10            -- m avant le début du rang (comme ROOT_GO_BEFORE)
T.HERE_AFTER = 10             -- m après la fin du rang : rang fini, suite du plan

-- morceau du rang de j sous la coupe : k (fin du morceau), m de côté, biais, m au-delà de la fin du rang ; nil sinon
function T:rowUnderCut(j)
    local wps, down = self.wps, self.an.down
    local function len(k)
        return math.sqrt((wps[k].x - wps[k - 1].x) ^ 2 + (wps[k].z - wps[k - 1].z) ^ 2)
    end
    local first, last, d = j, j, 0
    while first > 2 and d < T.HERE_REACH and down[first - 2] and not wps[first - 1].reverse and not wps[first - 1].liveTurn do
        first = first - 1
        d = d + len(first)
    end
    d = 0
    while last < #wps and d < T.HERE_REACH and down[last] and not wps[last + 1].reverse and not wps[last].liveTurn do
        last = last + 1
        d = d + len(last)
    end
    local rowStart = first <= 2 or not down[first - 2] or wps[first - 1].reverse or wps[first - 1].liveTurn
    local rowEnd = last >= #wps or not down[last] or wps[last + 1].reverse or wps[last].liveTurn
    local ox, oz, ux, uz = self.io:toolPose()
    ux, uz = self:cutHeading(ux, uz) -- [FP outil-baisse-gardee] FieldWorkTaskJoin.lua
    local _, _, hx, hz = self.io:tractorPose()
    local best, bestCost, bestSide, bestAngle, bestPast
    for k = first, last do
        local a, b, sl = wps[k - 1], wps[k], len(k)
        if sl > 0.01 then
            local dx, dz = (b.x - a.x) / sl, (b.z - a.z) / sl
            local lx, lz = F.left(dx, dz)
            local along = (ox - a.x) * dx + (oz - a.z) * dz
            local side = math.abs((ox - a.x) * lx + (oz - a.z) * lz)
            local angle = math.max(math.abs(F.angle(dx, dz, hx, hz)), math.abs(F.angle(dx, dz, ux, uz)))
            local short, past = math.max(0, -along), math.max(0, along - sl)
            if k >= j - T.RESUME_BACK and k <= j + T.RESUME_AHEAD and side <= T.ON_LINE_LATERAL and angle <= T.ON_LINE_ANGLE and short <= 0.5 and past <= 0.5 then
                return k, side, angle, past -- déjà dans l'axe : même morceau que startJoin (« outil déjà sur le morceau »)
            end
            if side <= T.HERE_SIDE and angle <= T.HERE_ANGLE
                and short <= (rowStart and k == first and T.HERE_BEFORE or 0.5) and past <= (rowEnd and k == last and T.HERE_AFTER or 0.5) then
                local cost = side + short + past
                if best == nil or cost < bestCost then
                    best, bestCost, bestSide, bestAngle, bestPast = k, cost, side, angle, past
                end
            end
        end
    end
    return best, bestSide, bestAngle, bestPast
end

function T:resumeHere(j, why)
    -- [FP arracheuse-reprise-sur-place] (28/12 10h39, Terra Dos champ 27, point 228 : coupe 7 m devant le point pris sous la
    -- cabine, à plus de 0,5 m de la ligne : 18 m de recul pour y ramener la coupe, droit dans un arbre) toute arracheuse
    -- dont la coupe dirige, plus seulement celles à coupe loin devant
    if T.RESUME_WHY[why] ~= true or j == nil or j < 2 or self.wps[j] == nil or self.geo == nil or self.geo.cutLeads ~= true
        or not self.an.down[j - 1] or self.wps[j].reverse then
        return false
    end
    local k, side, angle, past = self:rowUnderCut(j)
    if k == nil or (not self:longFront() and (side > T.HERE_SIDE_ALL or angle > T.HERE_ANGLE_ALL)) then
        return false
    end
    self.obs, self.joinFails = nil, nil
    self:resetDriving()
    self.idx = k
    if past <= 0.5 and self.toolCmd ~= "down" then
        self.forceLower, self.hereLower = k - 1, k - 1
    end
    log("%s : %s sur place : coupe sur le morceau %d (%.1f m de côté, %.0f degrés de biais, point demandé %d) : %s, tout droit, sans recul ni demi-tour",
        self:name(), tostring(why), k - 1, side, math.deg(angle), j - 1,
        past > 0.5 and string.format("rang fini (coupe %.1f m après)", past) or "coupe baissée ici")
    self:setState("rang")
    return true
end
-- [FP-FIN ventor-reprise-sur-place]

-- chaque jonction repart sans couloir : la ligne d'approche est choisie sur le champ et sa bordure seulement
local baseStartJoin = T.startJoin
function T:startJoin(...)
    if self.io ~= nil then
        self.io.fpCorridors = nil
    end
    local j, _, why = ...
    if self:resumeHere(j, why) then -- [FP ventor-reprise-sur-place]
        return
    end
    if self.rootKHereJoin ~= nil and self:rootKHereJoin(j, why) then -- [FP arracheuse-demi-tour-depuis-ici]
        return
    end
    if self:firstRingJoin(j, why) then -- [FP ventor-premier-tour]
        return
    end
    return baseStartJoin(self, ...)
end

local baseStartLeg = T.startLeg
function T:startLeg(leg)
    if lastEntryBack(self, leg) and self:firstRingStart("dernier recul du dégagement") then -- [FP ventor-premier-tour]
        leg = table.remove(self.queue, 1)
    end
    if leg ~= nil and not leg.virtual then
        -- premier tronçon du plan : la jonction est finie
        if self.io ~= nil then
            self.io.fpCorridors = nil
        end
        self.noPathKey, self.noPathCount, self.fallbackFrom, self.straightTried = nil, 0, nil, nil
        self.absurdTried, self.joinPaths = nil, nil
    end
    return baseStartLeg(self, leg)
end

-- repli : true s'il est engagé
function T:noPathFallback(p)
    if self.rootWideHere ~= nil and self:rootWideHere(p.j or self.idx, "repli") then -- [FP ventor-depart-entree] coupe déjà à l'entrée : départ d'ici
        return true
    end
    local x, z = self.io:tractorPose()
    if not self:onFieldPlain(x, z) then
        local ex, ez, dist = self:entryPoint()
        if ex ~= nil then
            log("%s : %d essais sans chemin vers le point %d : repli, entrée tout droit dans le champ (%.0f m) puis nouvel essai depuis le champ",
                self:name(), self.noPathCount, (p.j or self.idx) - 1, dist or 0)
            self.obs = nil
            self:resetDriving()
            self.joinIdx = p.j
            self.idx = p.j or self.idx
            local leg = self:virtualLeg({ { x = x, z = z }, { x = ex, z = ez } }, false, "tractor", "chemin", F.APPROACH_SPEED, true)
            leg.rejoin = { zones = p.zones, why = "après l'entrée dans le champ" }
            leg.entryBack = true -- (28/11) l'outil traîné qui suit n'arrête pas l'entrée (FieldWorkTaskApproach.pathGuard)
            self:queueLeg(leg)
            self:setState("chemin")
            return true
        end
        -- (24/11, champ 27) hors du champ sans entrée tout droit (tracteur dans la bordure, cible emmurée par les
        -- arbres) : plus de nouvel essai sans fin vers le même point, début de la ligne repris plus loin (ci-dessous)
    end
    -- sur le champ : au plus près, ligne droite jusqu'au début de la ligne d'approche (une fois par point visé),
    -- tracteur et outil sur le champ ou sa bordure tout du long ; le garde-fou du chemin l'arrête s'il sort
    local pose = self.joinTarget
    local _, _, hx, hz = self.io:tractorPose()
    local headOk = pose ~= nil and p.ax ~= nil and math.abs(F.angle(hx, hz, F.norm(p.ax - x, p.az - z))) <= T.STRAIGHT_ANGLE
        and math.abs(F.angle(hx, hz, pose.dx, pose.dz)) <= T.STRAIGHT_ANGLE
    if headOk and p.j ~= nil and self.straightTried ~= p.j then
        self.straightTried = p.j
        local ok, len = true, sqrt((p.ax - x) ^ 2 + (p.az - z) ^ 2)
        local dx, dz = F.norm(p.ax - x, p.az - z)
        local g = self.geo
        local back = g.trailed and ((g.h or 0) + (g.L or 0)) or (g.behind or 0)
        for s2 = 1, math.floor(len) do
            local qx, qz = x + dx * s2, z + dz * s2
            if not self.io:pointAllowed(qx, qz) or not self.io:pointAllowed(qx - dx * back, qz - dz * back) then
                ok = false
                break
            end
        end
        if ok then
            log("%s : %d essais sans chemin vers le point %d : repli au plus près, ligne droite de %.0f m jusqu'au début de la ligne d'approche",
                self:name(), self.noPathCount, p.j - 1, len)
            self.obs = nil
            local low = self.forceLower -- [FP outil-baisse-gardee] baisse au point visé gardée, voir FieldWorkTaskManeuver
            self:resetDriving()
            self.forceLower = low
            self.joinIdx = p.j
            self.idx = p.j
            self.joinTarget = pose
            if len > 0.5 then
                self:queueLeg(self:virtualLeg({ { x = x, z = z }, { x = p.ax, z = p.az } }, false, "tractor", "chemin", F.APPROACH_SPEED, false))
            end
            self:queueLeg(self:virtualLeg({ { x = p.ax, z = p.az }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
            self:setState("chemin")
            return true
        end
    end
    -- sinon : début de la ligne repris plus loin (même ligne, outil baissé, sans recul)
    local j = p.j
    if self.chopper ~= nil then
        return false -- (21/11, 1.1.8.3) ensileuse : jamais de rang laissé, elle reprend au point du plan
    end
    if j == nil or not self.an.down[j - 1] then
        return false
    end
    self.fallbackFrom = self.fallbackFrom or j
    local shift, k = 0, j
    while k < #self.wps and self.an.down[k] and not self.wps[k + 1].reverse and not self.wps[k].raise do
        k = k + 1
        local a, b = self.wps[k - 2], self.wps[k - 1]
        shift = shift + sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        if shift >= 8 then
            break
        end
    end
    local a0, b0 = self.wps[self.fallbackFrom - 1], self.wps[k - 1]
    local total = sqrt((b0.x - a0.x) ^ 2 + (b0.z - a0.z) ^ 2)
    if k == j or total > T.SHIFT_FALLBACK then
        return false
    end
    log("%s : %d essais sans chemin vers le point %d : repli, début de la ligne repris au point %d (%.0f m laissés depuis le point %d)", self:name(),
        self.noPathCount, j - 1, k - 1, total, self.fallbackFrom - 1)
    -- (26/11) passe du carré d'entrée, coupe portée : rien n'est laissé, la machine recule sur la ligne jusqu'au bord
    -- une fois la passe rejointe (FieldWorkTaskApproach.lua, entryBackAfterJoin)
    local entryBack = self.fallbackFrom == 2 and self.wps[j - 1].kind == "entry" and self.wps[k - 1].kind == "entry" and not self.geo.trailed
        and self.harvest ~= nil
    -- (28/11) début d'un rang, coupe portée : même chose, recul sur le rang jusqu'à son début puis coupe en avant
    -- (champ 77 : demi-tours barre montée gardés dans le champ, 11 à 22 m laissés au début de 6 rangs)
    if not entryBack and self.wps[self.fallbackFrom - 1].kind == "row" and self.wps[k - 1].kind == "row" and not self.geo.trailed
        and self.harvest ~= nil then
        entryBack = true
    end
    if entryBack then
        self.entryBackFrom = self.fallbackFrom
    else
        self.stats.shifted = (self.stats.shifted or 0) + shift
        if self.opts ~= nil and self.opts.onShiftSkip ~= nil then
            pcall(self.opts.onShiftSkip, self.vehicle, j - 1, k - 1) -- (24/11) bout laissé fait à la fin de la part
        end
    end
    self.obs = nil
    self:startJoin(k, p.zones, "repli plus loin sur la ligne")
    return true
end

-- chemin rendu par le chercheur (hook FieldWorkTask:updatePlanning) : true s'il n'est pas pris (repli engagé ou arrêt)
function T:checkJoinPath(p, path, len, status)
    local j = p ~= nil and p.j or self.idx
    self.joinPaths = self.joinPaths or {}
    self.joinPaths[j] = (self.joinPaths[j] or 0) + 1
    if self.joinPaths[j] > T.JOIN_MAX then
        log("%s : %d chemins vers le point %d sans arriver sur le plan : arrêt « jonction impossible », nouvel essai plus tard", self:name(),
            self.joinPaths[j] - 1, j - 1)
        self.joinPaths[j] = 0
        self.obs = { o = nil, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = false, tries = T.MAX_TRIES or 0, backedOff = true, idx = self.idx,
            blockedSince = self.io:now() }
        self:blocked(string.format("jonction impossible vers le point %d", j - 1))
        return true
    end
    if status ~= "ok" or p == nil or p.ax == nil or path == nil or path[1] == nil then
        return false
    end
    -- distance de référence : la plus courte des courbes au rayon de braquage (demi-tour compris), au moins la ligne droite
    local direct = sqrt((p.ax - path[1].x) ^ 2 + (p.az - path[1].z) ^ 2)
    local ref = direct
    local G = FPPlanGeometry
    local pose = self.joinTarget
    if G ~= nil and G.dubins ~= nil and pose ~= nil then
        local x, z, hx, hz = self.io:tractorPose()
        local r = (self.geo ~= nil and self.geo.profile ~= nil and tonumber(self.geo.profile.turnRadius)) or 6
        local ok, _, dl = pcall(G.dubins, { x = x, z = z }, math.atan2(hz, hx), { x = p.ax, z = p.az }, math.atan2(pose.dz, pose.dx), r, 1)
        if ok and type(dl) == "number" then
            ref = math.max(ref, dl)
        end
    end
    if len <= ref * T.ABSURD_FACTOR + T.ABSURD_EXTRA then
        return false
    end
    self.absurdTried = self.absurdTried or {}
    if self.absurdTried[j] then
        log("%s : ATTENTION chemin de %.0f m pour un point à %.0f m, replis déjà essayés : chemin gardé", self:name(), len, direct)
        return false
    end
    self.absurdTried[j] = true
    log("%s : chemin de %.0f m pour un point à %.0f m (%.0f m en courbe au rayon ; plus de %d fois + %d m) : pas pris tel quel, repli", self:name(), len,
        direct, ref, T.ABSURD_FACTOR, T.ABSURD_EXTRA)
    self.noPathKey, self.noPathCount = p.j, T.NOPATH_FALLBACK
    if self:noPathFallback(p) then
        return true
    end
    log("%s : aucun repli possible vers le point %d : chemin de %.0f m gardé", self:name(), j - 1, len)
    return false
end

local baseOnNoPath = T.onNoPath
function T:onNoPath(p)
    local key = p ~= nil and p.j or nil
    if key ~= nil and key == self.noPathKey then
        self.noPathCount = (self.noPathCount or 0) + 1
    else
        self.noPathKey, self.noPathCount = key, 1
    end
    if p ~= nil and self.noPathCount >= T.NOPATH_FALLBACK and self:noPathFallback(p) then
        return
    end
    return baseOnNoPath(self, p)
end

return T
