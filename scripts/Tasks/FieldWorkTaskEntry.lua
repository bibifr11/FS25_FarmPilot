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

-- chaque jonction repart sans couloir : la ligne d'approche est choisie sur le champ et sa bordure seulement
local baseStartJoin = T.startJoin
function T:startJoin(...)
    if self.io ~= nil then
        self.io.fpCorridors = nil
    end
    local j, _, why = ...
    if self.rootKHereJoin ~= nil and self:rootKHereJoin(j, why) then -- [FP arracheuse-demi-tour-depuis-ici]
        return
    end
    return baseStartJoin(self, ...)
end

local baseStartLeg = T.startLeg
function T:startLeg(leg)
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
            self:resetDriving()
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
