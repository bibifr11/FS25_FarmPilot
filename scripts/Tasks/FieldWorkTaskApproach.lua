-- ============================================================================================================
-- FarmPilot : FieldWorkTaskApproach.lua
-- Travail au champ : rejoindre le début d'une ligne (départ, reprise, garde-fou, liaison d'un outil traîné) sans
-- jamais sortir du champ et de sa bordure permise, et avec un outil traîné déjà droit quand il baisse.
-- 17/11/2026 (essai du champ 7 : épandeur traîné 18 m sorti dans le terrain voisin, zigzag au début de la ligne 1)
--
-- Règles appliquées :
-- - ligne d'approche : tout l'attelage, du début de la ligne d'approche (outil derrière le tracteur) jusqu'au
--   début du rang, sur le champ ou sa bordure permise (io:pointAllowed, contrôlé tous les ROOM_STEP m) ; trop long :
--   raccourcie, jamais un début dehors ;
-- - outil traîné : ligne d'approche d'au moins TRAILED_MIN_K x (h + L) + 2 m (l'attelage s'aligne en 2-3 fois sa
--   longueur) ; pas la place : le début de la ligne est DÉCALÉ sur la ligne elle-même (point de baisse plus loin,
--   au plus SHIFT_MAX m le long de la ligne, coins compris ; le bout laissé est écrit au journal ; un tour de
--   fourrière finit de toute façon sur son début) ; toujours pas la place : ligne courte, l'outil finit
--   de s'aligner sur le rang (suivi sans oscillation, FieldWorkTaskFollow.lua) ;
-- - chemin jusqu'au début de la ligne d'approche : d'abord une courbe de Dubins directe au rayon de l'attelage,
--   gardée seulement si le tracteur et l'outil traîné derrière lui restent sur le champ ou sa bordure (et loin des
--   obstacles connus) ; sinon le chercheur de chemin de FarmPilot, limité à la même zone (fpArea, Strict) ;
-- - liaison du plan vers une ligne, outil traîné : remplacée par ce chemin + ligne d'approche (la liaison du plan
--   arrive en biais, l'outil baissait de travers) ;
-- - pendant un chemin ou une approche : tracteur ou outil qui passe hors du champ + bordure = arrêt, « Obstacle au
--   demi-tour », nouvel essai (jamais le terrain voisin) ;
-- - journal [FP-Plan] : place trouvée, décalage, chemin direct, refus.
--
-- Branché par : FieldWorkTask.lua (startJoin : fitApproach et directJoin ; update : replaceLink ; driveLeg :
-- pathGuard). Chargé après FieldWorkTask.lua (register.lua, liste des tâches).
-- ============================================================================================================

local F = FieldWorkTaskFollow
local T = FieldWorkTask
local log = FieldWorkTask.log
local min, sqrt = math.min, math.sqrt

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
T.TRAILED_MIN_K = 2.5         -- outil traîné : ligne d'approche au moins TRAILED_MIN_K x (h + L) + 2 m, sinon début décalé
T.ROOM_STEP = 1               -- m entre deux contrôles de la ligne d'approche
T.SHIFT_MAX = 30              -- m de décalage au plus du début de la ligne
T.DIRECT_FACTOR = 3           -- chemin direct gardé s'il fait moins de DIRECT_FACTOR x la distance + DIRECT_EXTRA m
T.DIRECT_EXTRA = 40
T.DIRECT_STEP = 1             -- m entre deux points du chemin direct
T.ZONE_CLEAR = 2              -- m de plus autour des obstacles connus
-- (28/11, champ 56, planteuse traînée : début de la ligne d'approche posé au ras de la bordure, le tracteur a fini
-- son demi-tour dans le chemin d'herbe, arrêt « Obstacle au demi-tour » en boucle) outil traîné, tracteur sur le
-- champ : derrière l'outil au début de la ligne d'approche, la place du virage d'arrivée (rayon + ARRIVE_EXTRA m)
-- doit aussi être sur le champ ou sa bordure ; sinon début de la ligne décalé plus loin (bout laissé fait à la fin)
T.ARRIVE_EXTRA = 1

-- ------------------------------------------------------------------------------------------------------------
-- Ligne d'approche
-- ------------------------------------------------------------------------------------------------------------
-- (24/11, champ 27) arbre, haie, poteau sur la ligne d'approche (bordure d'herbe permise mais boisée) : le chercheur
-- de chemin refusait la cible (« emmurée ») et le tracteur roulait un trajet partiel vers les arbres ; même contrôle
-- d'obstacles fixes que le bord du plan (FPPlanBorder.obstacleAt), APPROACH_OBST_HALF m autour de l'axe
T.APPROACH_OBST_HALF = 2.5
T.DIRECT_OBST_ALL = true -- [FP chemin-direct-obstacles] obstacles fixes contrôlés sur le chemin direct de toutes les machines
function T:approachObstacle(x, z)
    if FPPlanBorder == nil or FPPlanBorder.obstacleAt == nil then
        return false
    end
    -- (01/12) vigne : pieds de vigne ignorés (les rangs sont contrôlés par pointAllowed, au centimètre)
    local vine = self.opts ~= nil and self.opts.vineRows ~= nil
    -- (01/12) vigne : sonde à la largeur du tracteur (END_PROBE_HALF), pas 2,5 m : les piquets des rangs voisins,
    -- à 1,25 m de l'axe du couloir, ramenaient la ligne d'approche à 0 m et le tracteur arrivait de travers
    local half = vine and FPPlanVines ~= nil and FPPlanVines.END_PROBE_HALF or T.APPROACH_OBST_HALF
    local ok, what = pcall(FPPlanBorder.obstacleAt, x, z, half, nil, vine)
    return ok and what ~= nil
end

-- longueur droite au plus (<= need) derrière le début du rang (pose de joinPose) où tout l'attelage est permis
function T:approachRoom(pose, need)
    local room = 0
    local s = 0
    while s < need do
        local nxt = min(need, s + T.ROOM_STEP)
        local x, z = pose.qx - pose.dx * nxt, pose.qz - pose.dz * nxt
        if not self.io:pointAllowed(x, z) or self:approachObstacle(x, z) then
            break
        end
        room = nxt
        s = nxt
    end
    return room
end

-- ligne d'approche la plus courte permise : outil traîné TRAILED_MIN_K x (h + L) + 2 m, sinon APPROACH_SHORT
function T:shortApproach()
    local g = self.geo
    if g.trailed then
        return T.TRAILED_MIN_K * ((g.h or 0) + (g.L or 0)) + 2
    end
    return T.APPROACH_SHORT
end

-- ligne d'approche du morceau j : renvoie j (peut-être décalé plus loin sur la ligne), pose, longueur.
-- imposed = longueur imposée (nouvel essai plus court) : seulement raccourcie si elle sort
function T:fitApproach(j, imposed)
    local g = self.geo
    local need = imposed or self:approachLength()
    local pose = self:joinPose(j)
    local reserve = self:arriveReserve()
    local baseRoom = self.approachRoom
    local function roomOf(p, n)
        if reserve <= 0 then
            return baseRoom(self, p, n)
        end
        return math.max(0, baseRoom(self, p, n + reserve) - reserve)
    end
    local room = roomOf(pose, need)
    if reserve > 0 and room < need - 0.5 then
        log("%s : outil traîné : place du virage d'arrivée gardée derrière la ligne d'approche (%.0f m sur le champ ou sa bordure)", self:name(), reserve)
    end
        local minTrailed = self:shortApproach()
    if g.trailed and room < min(need, minTrailed) - 0.5 then
        -- décalage : morceaux suivants de la même ligne (outil baissé, même sens), jusqu'à ce que la place suffise
        local k = j
        local shift = 0
        while k < #self.wps and self.an.down[k] and not self.wps[k + 1].reverse and self.wps[k + 1].kind == self.wps[j].kind
            and not self.wps[k].raise do
            k = k + 1
            local p = self:joinPose(k)
            local a, b = self.wps[k - 2], self.wps[k - 1]
            shift = shift + sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
            if shift > T.SHIFT_MAX then
                break
            end
            local r = roomOf(p, need)
            if r >= min(need, minTrailed) - 0.5 then
                log("%s : outil traîné : pas la place de s'aligner avant le point %d (%.0f m pour %.0f) : début de la ligne décalé de %.0f m (point %d), %.0f m de ligne laissés",
                    self:name(), j - 1, room, minTrailed, shift, k - 1, shift)
                self.stats.shifted = (self.stats.shifted or 0) + shift
                if self.opts ~= nil and self.opts.onShiftSkip ~= nil then
                    pcall(self.opts.onShiftSkip, self.vehicle, j - 1, k - 1) -- (24/11) bout laissé fait à la fin de la part
                end
                return k, p, r
            end
        end
    end
    if room < need - 0.5 then
        log("%s : ligne d'approche raccourcie à %.0f m (%.0f voulus) : sinon elle commencerait hors du champ et de sa bordure", self:name(), room, need)
    end
    return j, pose, room
end

-- place du virage d'arrivée derrière la ligne d'approche : outil traîné, tracteur sur le champ ou sa bordure ; 0 sinon
-- (entrée depuis la route : couloir d'entrée, inchangé)
-- (28/11, champ 58, 728 + Momentum 18 : à chaque départ et reprise, ligne d'approche raccourcie à 0 m ou début de la
-- ligne décalé de 22-25 m, plus de départ direct au point) jamais au départ ni à la reprise : comme avant la 1.3.8.4
T.ARRIVE_RESERVE_SKIP = { ["départ"] = true, ["reprise"] = true, ["reprise après pause"] = true, ["reprise sans plein"] = true }
function T:arriveReserve()
    local g = self.geo
    if not g.trailed or self.io == nil or self.io.tractorPose == nil then
        return 0
    end
    if self.joinWhy ~= nil and T.ARRIVE_RESERVE_SKIP[self.joinWhy] then
        return 0
    end
    local x, z = self.io:tractorPose()
    local on = true
    if self.onFieldPlain ~= nil then
        on = self:onFieldPlain(x, z)
    elseif self.io.onField ~= nil then
        on = self.io:onField(x, z) == true
    end
    if not on then
        return 0
    end
    local r = (g.profile ~= nil and tonumber(g.profile.turnRadius)) or 6
    return r + T.ARRIVE_EXTRA
end

-- ------------------------------------------------------------------------------------------------------------
-- Chemin direct (courbe de Dubins) jusqu'au début de la ligne d'approche
-- ------------------------------------------------------------------------------------------------------------
-- points du chemin si le tracteur et l'outil (traîné : h + L derrière, dans le sens du chemin) restent permis
function T:directPath(ax, az, dx, dz, zones)
    local G = FPPlanGeometry
    local g = self.geo
    if G == nil or G.dubins == nil then
        return nil
    end
    local x, z, hx, hz = self.io:tractorPose()
    local r = (g.profile ~= nil and tonumber(g.profile.turnRadius)) or 6
    local pts, len = G.dubins({ x = x, z = z }, math.atan2(hz, hx), { x = ax, z = az }, math.atan2(dz, dx), r, T.DIRECT_STEP)
    if pts == nil or #pts < 1 then
        return nil
    end
    local dist = sqrt((ax - x) ^ 2 + (az - z) ^ 2)
    if len > T.DIRECT_FACTOR * dist + T.DIRECT_EXTRA then
        return nil
    end
    table.insert(pts, 1, { x = x, z = z })
    local back = g.trailed and ((g.h or 0) + (g.L or 0)) or (g.behind or 0)
    local onField = self.io.onField
    local vine = self.opts ~= nil and self.opts.vineRows ~= nil
    for k = 2, #pts do
        local p, q = pts[k], pts[k - 1]
        for _, zn in ipairs(zones or {}) do
            if sqrt((p.x - zn.x) ^ 2 + (p.z - zn.z) ^ 2) < (zn.radius or 2) + T.ZONE_CLEAR then
                return nil
            end
        end
        local ux, uz = F.norm(p.x - q.x, p.z - q.z)
        local bx, bz = p.x - ux * back, p.z - uz * back
        if not self.io:pointAllowed(p.x, p.z) or not self.io:pointAllowed(bx, bz) then
            return nil
        end
        if onField ~= nil and not onField(self.io, bx, bz) then
            return nil
        end
        -- (01/12, vigne 249 : demi-tour impossible côté muret, chemin direct de secours monté sur le muret bas)
        -- vigne : muret, poteaux, arbres sur le chemin direct (tracteur et outil) : refusé, le chercheur de chemin prend le relais
        -- [FP chemin-direct-obstacles] (07/12, champ 56 : chemin de secours de la Varitron contre la grange) toutes
        -- les machines : chemin direct refusé sur un obstacle fixe (bâtiment, arbre, poteau)
        if (vine or T.DIRECT_OBST_ALL) and (self:approachObstacle(p.x, p.z) or self:approachObstacle(bx, bz)
            or self:approachObstacle((p.x + q.x) / 2, (p.z + q.z) / 2)) then
            log("%s : chemin direct refusé : obstacle fixe vers (%.0f, %.0f)", self:name(), p.x, p.z)
            return nil
        end
        -- vigne : pieds de vigne sur le chemin direct (tracteur ou outil), même hors des rangs connus : refusé
        if vine and (self:directPlantAt(p.x, p.z, ux, uz) or self:directPlantAt(bx, bz, ux, uz)) then
            log("%s : chemin direct refusé : pieds de vigne vers (%.1f, %.1f)", self:name(), p.x, p.z)
            return nil
        end
    end
    return pts
end

-- vigne : true si un pied de vigne est à moins de END_PROBE_HALF m du point (largeur du tracteur) ; dans un
-- couloir, dans l'axe (hx, hz), les pieds des deux rangs voisins sont normaux : pas de refus
function T:directPlantAt(x, z, hx, hz)
    if FPPlanBorder == nil or FPPlanBorder.obstacleAt == nil then
        return false
    end
    if FPPlanVines ~= nil and FPPlanVines.inLane ~= nil and self.opts ~= nil and self.opts.vineRows ~= nil then
        local okL, inside = pcall(FPPlanVines.inLane, self.opts.vineRows, x, z, hx, hz)
        if okL and inside == true then
            return false
        end
    end
    local half = FPPlanVines ~= nil and FPPlanVines.END_PROBE_HALF or 1.0
    local ok, what = pcall(FPPlanBorder.obstacleAt, x, z, half, nil, false)
    return ok and what ~= nil
end

-- chemin direct puis ligne d'approche ; true si retenu
function T:directJoin(ax, az, pose, zones, why, back)
    local pts = self:directPath(ax, az, pose.dx, pose.dz, zones)
    if pts == nil then
        return false
    end
    local len = 0
    for i = 2, #pts do
        len = len + sqrt((pts[i].x - pts[i - 1].x) ^ 2 + (pts[i].z - pts[i - 1].z) ^ 2)
    end
    log("%s : %s : chemin direct vers le point %d (%.0f m), puis ligne d'approche de %.0f m", self:name(), tostring(why), self.idx - 1, len, back)
    if #pts >= 2 and len > 0.5 then
        self:queueLeg(self:virtualLeg(pts, false, "tractor", "chemin", F.TRANSIT_SPEED, false))
    end
    self:queueLeg(self:virtualLeg({ { x = ax, z = az }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
    self:setState(#pts >= 2 and len > 0.5 and "chemin" or "approche")
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (01/12, vigne 249 : bout du rang du bord, muret à 6-8 m : demi-tour refusé hors du champ, chemin direct refusé
-- par le muret, chercheur de chemin sans issue, « Obstacle au demi-tour ») vigne, outil porté : manœuvre en Y. Le
-- tracteur avance dans l'herbe au bout des rangs au-delà du couloir visé, recule en biais vers l'espace libre, puis
-- entre en avant dans l'axe du couloir. Chaque morceau est contrôlé comme le chemin direct (sol permis : rangs,
-- champ, Strict ; muret, poteaux, arbres ; tracteur, avant et arrière de l'outil). Le plus court gardé, essais
-- comptés (jamais de gel).
-- ------------------------------------------------------------------------------------------------------------
T.VINE_Y_FWD_ANG = { 30, 45, 60, 75, 90 } -- degrés tournés en marche avant, au rayon de braquage
T.VINE_Y_FWD_STRAIGHT = { 0, 2, 4, 8 } -- m tout droit ensuite
T.VINE_Y_FWD_PRE = { 0, 1.5, 3 }      -- m tout droit avant l'arc (sortie du rang)
T.VINE_Y_BACK_ANG = { 0, 15, 30, 45, 60, 75, 90 } -- degrés entre le tracteur à la fin du recul et l'axe du couloir
T.VINE_Y_BACK_STRAIGHT = { 0, 1.5, 3, 5 } -- m tout droit avant l'arc d'entrée
T.VINE_Y_REV_K = 1.5                  -- m de recul comptés 1,5 fois
T.VINE_Y_TRIES = 40                   -- reculs contrôlés au plus
T.VINE_Y_REV_TURN = math.rad(150)     -- recul : tourne au plus de ça
T.VINE_Y_DUBINS = 250                 -- reculs de Dubins calculés au plus

-- longueur d'une suite de points
local function ptsLen(pts)
    local len = 0
    for i = 2, #pts do
        len = len + sqrt((pts[i].x - pts[i - 1].x) ^ 2 + (pts[i].z - pts[i - 1].z) ^ 2)
    end
    return len
end

-- points d'un tracé tout droit (pre m), arc (côté sd, rayon r, angle a rad), tout droit (l m) depuis (x, z, h) ;
-- dir = 1 en avant, -1 tracé à l'envers (le tracteur garde son cap, il recule) ; renvoie points (départ compris), fin, cap
local function arcPath(x, z, h, pre, sd, r, a, l, dir)
    local pts = { { x = x, z = z } }
    local function straight(len)
        local n = math.ceil(len / T.DIRECT_STEP)
        for _ = 1, n do
            x, z = x + dir * math.cos(h) * len / n, z + dir * math.sin(h) * len / n
            pts[#pts + 1] = { x = x, z = z }
        end
    end
    straight(pre)
    local arc = r * a
    local n = math.ceil(arc / 0.5)
    for _ = 1, n do
        h = h + dir * sd * (arc / n) / r
        x, z = x + dir * math.cos(h) * arc / n, z + dir * math.sin(h) * arc / n
        pts[#pts + 1] = { x = x, z = z }
    end
    straight(l)
    return pts, x, z, h
end

-- points de Dubins (départ compris) parcourus en avant ; le tracteur regarde dans le sens des points ; true si
-- tracteur, avant et arrière de l'attelage restent permis et loin des obstacles
function T:vineCurveOk(pts, zones)
    local g = self.geo
    local back = (g.behind or 0) + (g.toolLen or 2) / 2
    local front = g.front or 0
    local onField = self.io.onField
    for k = 2, #pts do
        local p, q = pts[k], pts[k - 1]
        for _, zn in ipairs(zones or {}) do
            if sqrt((p.x - zn.x) ^ 2 + (p.z - zn.z) ^ 2) < (zn.radius or 2) + T.ZONE_CLEAR then
                return false
            end
        end
        local ux, uz = F.norm(p.x - q.x, p.z - q.z)
        local bx, bz = p.x - ux * back, p.z - uz * back
        local fx, fz = p.x + ux * front, p.z + uz * front
        if not self.io:pointAllowed(p.x, p.z) or not self.io:pointAllowed(bx, bz) or not self.io:pointAllowed(fx, fz) then
            return false
        end
        if onField ~= nil and not onField(self.io, bx, bz) then
            return false
        end
        if self:approachObstacle(p.x, p.z) or self:approachObstacle(bx, bz) or self:approachObstacle(fx, fz)
            or self:approachObstacle((p.x + q.x) / 2, (p.z + q.z) / 2) then
            return false
        end
    end
    return true
end

-- tracteur posé en (x, z) au cap h : tracteur, avant et arrière de l'outil permis et loin des obstacles (tri rapide)
function T:vinePoseOk(x, z, h)
    local g = self.geo
    local ux, uz = math.cos(h), math.sin(h)
    local back = (g.behind or 0) + (g.toolLen or 2) / 2
    local front = g.front or 0
    for _, k in ipairs({ 0, -back, front }) do
        local px, pz = x + ux * k, z + uz * k
        if not self.io:pointAllowed(px, pz) or self:approachObstacle(px, pz) then
            return false
        end
    end
    return true
end

-- true si la manœuvre en Y est mise dans la file
function T:vineYJoin(ax, az, pose, zones, why, back)
    local G = FPPlanGeometry
    local g = self.geo
    if G == nil or G.dubins == nil or g.trailed or self.opts == nil or self.opts.vineRows == nil then
        return false
    end
    local x, z, hx, hz = self.io:tractorPose()
    local r = (g.profile ~= nil and tonumber(g.profile.turnRadius)) or 6
    local dx, dz = pose.dx, pose.dz
    local ex, ez = F.left(dx, dz)
    local hd = math.atan2(dz, dx)
    local h0 = math.atan2(hz, hx)
    -- fin de la marche avant : tout droit (sortie du rang), arc au rayon de braquage d'un côté ou de l'autre, tout droit
    local w1 = {}
    for _, pre in ipairs(T.VINE_Y_FWD_PRE) do
        for _, sd in ipairs({ 1, -1 }) do
            for _, ang in ipairs(T.VINE_Y_FWD_ANG) do
                for _, l in ipairs(T.VINE_Y_FWD_STRAIGHT) do
                    local pts, px, pz, h = arcPath(x, z, h0, pre, sd, r, math.rad(ang), l, 1)
                    if self:vinePoseOk(px, pz, h) then
                        w1[#w1 + 1] = { x = px, z = pz, h = h, pts = pts, len = pre + r * math.rad(ang) + l }
                    end
                end
            end
        end
    end
    -- fin du recul : tracée à l'envers depuis le début de la ligne d'approche (arc au rayon de braquage, puis tout
    -- droit), tracteur tourné vers le couloir ; la marche avant suivante refait ce tracé à l'endroit
    local w2 = {}
    for _, sd in ipairs({ 1, -1 }) do
        for _, ang in ipairs(T.VINE_Y_BACK_ANG) do
            for _, l in ipairs(T.VINE_Y_BACK_STRAIGHT) do
                local pts, px, pz, h = arcPath(ax, az, hd, 0, sd, r, math.rad(ang), l, -1)
                if self:vinePoseOk(px, pz, h) then
                    local fwd = {}
                    for i = #pts, 1, -1 do
                        fwd[#fwd + 1] = pts[i]
                    end
                    w2[#w2 + 1] = { x = px, z = pz, h = h, pts = fwd, len = r * math.rad(ang) + l }
                end
            end
        end
    end
    -- couples : la fin du recul derrière la fin de la marche avant (il recule vers elle) et la fin de la marche
    -- avant devant la fin du recul ; triés sur une estimation (distance), recul de Dubins calculé seulement pour
    -- les couples essayés (VINE_Y_DUBINS au plus, VINE_Y_TRIES reculs contrôlés au plus : jamais d'à-coup)
    local pairs_ = {}
    for i, a in ipairs(w1) do
        local ux, uz = math.cos(a.h), math.sin(a.h)
        for k, b in ipairs(w2) do
            local vx, vz = a.x - b.x, a.z - b.z
            if vx * ux + vz * uz > 0.5 and vx * math.cos(b.h) + vz * math.sin(b.h) > 0.5 then
                pairs_[#pairs_ + 1] = { a = a, b = b, i = i, k = k, est = a.len + T.VINE_Y_REV_K * sqrt(vx * vx + vz * vz) + b.len }
            end
        end
    end
    table.sort(pairs_, function(p, q) return p.est < q.est end)
    local okW1, okW2 = {}, {}
    local tries, dubins, best = 0, 0, nil
    for _, pr in ipairs(pairs_) do
        if tries >= T.VINE_Y_TRIES or dubins >= T.VINE_Y_DUBINS then
            break
        end
        dubins = dubins + 1
        local rp, rl = G.dubins({ x = pr.b.x, z = pr.b.z }, pr.b.h, { x = pr.a.x, z = pr.a.z }, pr.a.h, r, T.DIRECT_STEP)
        table.insert(rp, 1, { x = pr.b.x, z = pr.b.z })
        if T.totalTurn(rp) <= T.VINE_Y_REV_TURN then
            if okW1[pr.i] == nil then
                okW1[pr.i] = self:vineCurveOk(pr.a.pts, zones)
            end
            if okW1[pr.i] then
                if okW2[pr.k] == nil then
                    okW2[pr.k] = self:vineCurveOk(pr.b.pts, zones)
                end
                if okW2[pr.k] then
                    tries = tries + 1
                    if self:vineCurveOk(rp, zones) then
                        best = { a = pr.a, b = pr.b, rev = rp, revLen = rl }
                        break
                    end
                end
            end
        end
    end
    if best == nil then
        log("%s : %s : vigne : aucune manœuvre en Y vers le point %d (%d essais)", self:name(), tostring(why), self.idx - 1, tries)
        return false
    end
    local rev = {}
    for i = #best.rev, 1, -1 do
        rev[#rev + 1] = best.rev[i]
    end
    log("%s : %s : vigne : manœuvre en Y vers le point %d : avance %.0f m dans l'herbe, recule %.0f m, entre %.0f m dans l'axe du couloir, puis ligne d'approche de %.0f m",
        self:name(), tostring(why), self.idx - 1, best.a.len, best.revLen, best.b.len, back)
    if best.a.len > 0.5 then
        self:queueLeg(self:virtualLeg(best.a.pts, false, "tractor", "chemin", F.TRANSIT_SPEED, true))
    end
    if best.revLen > 0.5 then
        self:queueLeg(self:virtualLeg(rev, true, "tractor", "recul en Y", F.REVERSE_SPEED, true))
    end
    if best.b.len > 0.5 then
        self:queueLeg(self:virtualLeg(best.b.pts, false, "tractor", "chemin", F.TRANSIT_SPEED, false))
    end
    self:queueLeg(self:virtualLeg({ { x = ax, z = az }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
    self:setState(best.a.len > 0.5 and "chemin" or "approche")
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (22/11, 1.2.1.7) Jonction en avant : outil porté, le chemin direct vers la ligne d'approche boucle (machine de biais
-- près de la ligne) : la ligne est rejointe plus loin, en avançant, au rayon de braquage, sans demi-tour, même si un
-- bout de la ligne reste non travaillé (22/11).
-- ------------------------------------------------------------------------------------------------------------
T.FWD_LOOP_TURN = math.rad(200) -- chemin qui tourne de plus que ça au total = boucle
T.FWD_MAX = 60                  -- m de ligne sautés au plus
T.FWD_STEP = 1                  -- m entre deux points essayés sur la ligne
T.FWD_IN_SEG = 25               -- m au plus après le début d'un morceau (baisse visée au début du morceau : handleLower la garde à 30 m derrière)

-- angle total tourné le long des points (rad)
local function totalTurn(pts)
    local tot, ph = 0, nil
    for i = 2, #pts do
        local dx, dz = pts[i].x - pts[i - 1].x, pts[i].z - pts[i - 1].z
        if dx * dx + dz * dz > 1e-6 then
            local h = math.atan2(dz, dx)
            if ph ~= nil then
                local d = h - ph
                while d > math.pi do d = d - 2 * math.pi end
                while d < -math.pi do d = d + 2 * math.pi end
                tot = tot + math.abs(d)
            end
            ph = h
        end
    end
    return tot
end
T.totalTurn = totalTurn

local function isChopper(self)
    local FC = FieldWorkTaskChopper
    return FC ~= nil and FC.isChopperProfile ~= nil and FC.isChopperProfile(self.opts ~= nil and self.opts.profile or nil)
end

-- true si la jonction en avant est engagée
-- (26/11, champ 80, barre prise dans le champ à 22 m de l'entrée : cible de la ligne d'approche du point 1 dans le
-- champ voisin, aucun chemin, passe 1 commencée 17 m plus loin) carré d'entrée, machine déjà dans le champ et pas de
-- chemin direct sans boucle vers le début de la passe : elle rejoint la passe plus loin dans le champ (coupe levée),
-- recule sur la ligne jusqu'à sortir par l'entrée (coupe revenue au bord), puis coupe en avant depuis le bord.
T.ENTRY_BACK_MIN = 6 -- m de passe au moins entre le bord et le point rejoint
T.ENTRY_ZONE_MAX = 60  -- m au plus de la machine au début de la passe pour le départ d'entrée depuis l'extérieur
T.ENTRY_ZONE_HALF = 12 -- m de chaque côté de la droite machine -> début de la passe (hors culture)

-- (26/11, champ 80, machine posée à l'entrée, de biais : cible de la ligne d'approche hors de la zone, chercheur de
-- chemin sans issue, boucles) couloirs du départ d'entrée, en plus de ceux de la jonction : l'entrée du champ (de la
-- machine au début de la passe, culture refusée) et le carré d'entrée (la passe 1 et une largeur de chaque côté,
-- culture permise : c'est celle que les passes d'entrée coupent)
function T:entryCorridors(j, bx, bz, p)
    if self.setJoinCorridors ~= nil then
        self:setJoinCorridors(bx, bz, p)
    end
    local io = self.io
    local wps = self.wps
    local a = wps[j - 1]
    local k = j
    while wps[k + 1] ~= nil and wps[k + 1].kind == "entry" and not wps[k + 1].reverse do
        k = k + 1
    end
    local x, z = io:tractorPose()
    local list = io.fpCorridors or {}
    list[#list + 1] = { ax = x, az = z, bx = a.x, bz = a.z, r = T.ENTRY_ZONE_HALF, what = "entrée du champ" }
    list[#list + 1] = { ax = a.x, az = a.z, bx = wps[k].x, bz = wps[k].z, r = (self.geo.width or 6), crop = true, what = "carré d'entrée" }
    io.fpCorridors = list
end

-- recul d'entrée : positions de la machine pour la coupe sur chaque point de la passe, du point k - 1 (rejoint) au
-- point j - 1 (début de la passe, au bord) ; (x0, z0) = position de départ du recul
function T:entryBackPoints(k, j, x0, z0)
    local g = self.geo
    local wps = self.wps
    local out = { { x = x0, z = z0 } }
    for i = k - 1, j, -1 do
        local c, d = wps[i - 1], wps[i]
        local l2 = sqrt((d.x - c.x) ^ 2 + (d.z - c.z) ^ 2)
        if l2 > 0.01 then
            local ex, ez = (d.x - c.x) / l2, (d.z - c.z) / l2
            local mx, mz = F.left(ex, ez)
            local qx, qz = c.x + ex * g.behind - mx * g.gx, c.z + ez * g.behind - mz * g.gx
            local last = out[#out]
            if sqrt((qx - last.x) ^ 2 + (qz - last.z) ^ 2) > 0.3 then
                out[#out + 1] = { x = qx, z = qz }
            end
        end
    end
    return out
end

-- passe d'entrée rejointe plus loin faute de chemin vers son début (repli, FieldWorkTaskEntry.lua) : à l'arrivée sur
-- la passe, recul sur la ligne jusqu'au bord, puis la passe est refaite en avant depuis son début ; true si le recul
-- est mis dans la file
function T:entryBackAfterJoin()
    local from, k = self.entryBackFrom, self.joinIdx
    local kind = (k ~= nil and self.wps[k - 1] ~= nil) and self.wps[k - 1].kind or nil
    if from == nil or k == nil or k <= from or (kind ~= "entry" and kind ~= "row") then
        return false
    end
    self.entryBackFrom = nil
    local x, z = self.io:tractorPose()
    if kind == "row" and self.io.onField ~= nil then
        -- le recul s'arrête au dernier point où la machine reste sur le champ (contrôle strict compris) : jamais dehors
        local stop = k
        while stop > from do
            local p = self:entryBackPoints(stop, stop - 1, x, z)
            local q = p[#p]
            if #p < 2 or not self.io:onField(q.x, q.z) then
                break
            end
            stop = stop - 1
        end
        if stop > from then
            log("%s : rang rejoint au point %d : recul limité au point %d (bord du champ), points %d à %d laissés", self:name(), k - 1,
                stop - 1, from - 1, stop - 1)
            if self.opts ~= nil and self.opts.onShiftSkip ~= nil then
                pcall(self.opts.onShiftSkip, self.vehicle, from - 1, stop - 1) -- bout laissé fait à la fin de la part
            end
        end
        if stop >= k then
            self.fallbackFrom = nil
            return false
        end
        from = stop
    end
    local pts = self:entryBackPoints(k, from, x, z)
    if #pts < 2 then
        return false
    end
    local rev
    if kind == "row" then
        -- (28/11) début de rang rejoint plus loin : recul sur le rang (garde-fous habituels), rien de laissé
        log("%s : rang rejoint au point %d : recul sur le rang jusqu'à son début, puis coupe en avant depuis le point %d", self:name(), k - 1, from - 1)
        rev = self:virtualLeg(pts, true, "tractor", "recul début de rang", F.REVERSE_SPEED, true)
    else
        log("%s : passe d'entrée rejointe au point %d : recul sur la ligne jusqu'au bord, puis coupe en avant depuis le point %d", self:name(), k - 1, from - 1)
        rev = self:virtualLeg(pts, true, "tractor", "recul d'entrée", F.REVERSE_SPEED, true)
        rev.entryBack = true
    end
    self:queueLeg(rev)
    self.joinIdx = from
    self.forceLower = self.an.down[from - 1] and (from - 1) or nil
    self.fallbackFrom = nil
    return true
end
function T:entryBackJoin(j, ax, az, pose, zones, why, back)
    local g = self.geo
    local wps = self.wps
    if j ~= 2 or wps[j] == nil or wps[j].kind ~= "entry" or pose == nil or pose.tx == nil then
        return false
    end
    local x, z = self.io:tractorPose()
    if sqrt((x - wps[j - 1].x) ^ 2 + (z - wps[j - 1].z) ^ 2) > T.ENTRY_ZONE_MAX then
        return false -- machine loin de l'entrée : départ habituel
    end
    self:entryCorridors(j, ax, az, pose)
    local pts = self:directPath(ax, az, pose.dx, pose.dz, zones)
    if pts ~= nil and totalTurn(pts) <= T.FWD_LOOP_TURN then
        -- chemin direct sans boucle, au rayon de braquage, jusqu'à l'axe de la passe : pris tel quel
        local len = 0
        for i = 2, #pts do
            len = len + sqrt((pts[i].x - pts[i - 1].x) ^ 2 + (pts[i].z - pts[i - 1].z) ^ 2)
        end
        log("%s : %s : carré d'entrée : chemin direct jusqu'à l'axe de la passe (%.0f m), puis tout droit jusqu'au point %d", self:name(), tostring(why), len, j - 1)
        if #pts >= 2 and len > 0.5 then
            self:queueLeg(self:virtualLeg(pts, false, "tractor", "chemin", F.TRANSIT_SPEED, false))
        end
        self:queueLeg(self:virtualLeg({ { x = ax, z = az }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
        self:setState((#pts >= 2 and len > 0.5) and "chemin" or "approche")
        return true
    end
    local along, k = 0, j
    while k <= #wps and wps[k].kind == "entry" and not wps[k].reverse do
        local a, b = wps[k - 1], wps[k]
        local sl = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        along = along + sl
        if sl > 0.01 and along >= T.ENTRY_BACK_MIN then
            local dx, dz = (b.x - a.x) / sl, (b.z - a.z) / sl
            local lx, lz = F.left(dx, dz)
            local p = { qx = b.x, qz = b.z, dx = dx, dz = dz, tx = b.x + dx * g.behind - lx * g.gx, tz = b.z + dz * g.behind - lz * g.gx }
            local r = self:approachRoom(p, back)
            local bx, bz = p.tx - dx * r, p.tz - dz * r
            self:entryCorridors(j, bx, bz, p)
            local q = self:directPath(bx, bz, dx, dz, zones)
            if q ~= nil and totalTurn(q) <= T.FWD_LOOP_TURN then
                local len = 0
                for i = 2, #q do
                    len = len + sqrt((q[i].x - q[i - 1].x) ^ 2 + (q[i].z - q[i - 1].z) ^ 2)
                end
                local backPts = self:entryBackPoints(k, j, p.tx, p.tz)
                if #backPts < 2 then
                    return false
                end
                self.idx = j
                self.joinIdx = j
                self.forceLower = self.an.down[j - 1] and (j - 1) or nil
                self.joinTarget = pose
                self:noteApproach(bx, bz, p, r)
                log("%s : %s : carré d'entrée : passe rejointe %.0f m après le bord (%.0f m de chemin), recul sur la ligne jusqu'au bord, puis coupe en avant depuis le point %d",
                    self:name(), tostring(why), along, len, j - 1)
                if #q >= 2 and len > 0.5 then
                    self:queueLeg(self:virtualLeg(q, false, "tractor", "chemin", F.TRANSIT_SPEED, false))
                end
                if r > 0.5 then
                    self:queueLeg(self:virtualLeg({ { x = bx, z = bz }, { x = p.tx, z = p.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
                end
                local rev = self:virtualLeg(backPts, true, "tractor", "recul d'entrée", F.REVERSE_SPEED, true)
                rev.entryBack = true
                self:queueLeg(rev)
                self:setState((#q >= 2 and len > 0.5) and "chemin" or "approche")
                return true
            end
        end
        k = k + 1
    end
    if self.setJoinCorridors ~= nil then
        self:setJoinCorridors(ax, az, pose)
    end
    log("%s : %s : carré d'entrée : aucun point de la passe ne se rejoint sans boucle, départ habituel", self:name(), tostring(why))
    return false
end

function T:forwardJoin(j, ax, az, pose, zones, why, back)
    local g = self.geo
    if g.trailed or isChopper(self) or j == nil or j < 2 then
        return false
    end
    -- (26/11, champ 80) carré d'entrée : la passe commence au bord du champ, jamais rejointe plus loin (culture
    -- traversée, début de la passe laissé debout)
    if self.wps[j - 1] ~= nil and self.wps[j - 1].kind == "entry" then
        return self:entryBackJoin(j, ax, az, pose, zones, why, back)
    end
    if self.setJoinCorridors ~= nil then
        self:setJoinCorridors(ax, az, pose)
    end
    local pts = self:directPath(ax, az, pose.dx, pose.dz, zones)
    if pts ~= nil and totalTurn(pts) <= T.FWD_LOOP_TURN then
        return false -- chemin direct sans boucle : rien à changer
    end
    local x, z = self.io:tractorPose()
    local kind, down = self.wps[j].kind, self.an.down[j - 1]
    local skipped, k = 0, j
    while k <= #self.wps and skipped < T.FWD_MAX do
        local a, b = self.wps[k - 1], self.wps[k]
        if b.reverse or b.kind ~= kind or self.an.down[k - 1] ~= down or (k > j and a.raise) then
            break
        end
        local sl = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        if sl > 0.01 then
            local dx, dz = (b.x - a.x) / sl, (b.z - a.z) / sl
            local lx, lz = F.left(dx, dz)
            local u = (k == j) and T.FWD_STEP or 0
            while u < sl - 0.5 and u <= T.FWD_IN_SEG and skipped + u <= T.FWD_MAX do
                local qx, qz = a.x + dx * u, a.z + dz * u
                local p = { qx = qx, qz = qz, dx = dx, dz = dz, tx = qx + dx * g.behind - lx * g.gx, tz = qz + dz * g.behind - lz * g.gx }
                local r = self:approachRoom(p, back)
                local bx, bz = p.tx - dx * r, p.tz - dz * r
                if self.setJoinCorridors ~= nil then
                    self:setJoinCorridors(bx, bz, p)
                end
                local q = self:directPath(bx, bz, dx, dz, zones)
                if q ~= nil and totalTurn(q) <= T.FWD_LOOP_TURN then
                    local len = 0
                    for i = 2, #q do
                        len = len + sqrt((q[i].x - q[i - 1].x) ^ 2 + (q[i].z - q[i - 1].z) ^ 2)
                    end
                    self.idx = k
                    self.joinIdx = k
                    self.forceLower = down and (k - 1) or nil
                    self.joinTarget = p
                    self:noteApproach(bx, bz, p, r)
                    self.stats.forwardJoins = (self.stats.forwardJoins or 0) + 1
                    log("%s : %s : chemin direct vers le point %d en boucle : ligne rejointe plus loin en avançant (%.0f m après le point %d, %.0f m de chemin, ligne d'approche de %.0f m), sans demi-tour",
                        self:name(), tostring(why), j - 1, skipped + u, j - 1, len, r)
                    if #q >= 2 and len > 0.5 then
                        self:queueLeg(self:virtualLeg(q, false, "tractor", "chemin", F.TRANSIT_SPEED, false))
                    end
                    if r > 0.5 then
                        self:queueLeg(self:virtualLeg({ { x = bx, z = bz }, { x = p.tx, z = p.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
                    end
                    self:setState((#q >= 2 and len > 0.5) and "chemin" or "approche")
                    return true
                end
                u = u + T.FWD_STEP
            end
            skipped = skipped + sl
        end
        k = k + 1
    end
    if self.setJoinCorridors ~= nil then
        self:setJoinCorridors(ax, az, pose)
    end
    log("%s : %s : chemin direct vers le point %d en boucle, pas de jonction en avant possible sur %.0f m de ligne", self:name(), tostring(why), j - 1, T.FWD_MAX)
    return false
end

-- trace des lignes d'approche (début du tracteur, outil derrière, début du rang) pour les essais
function T:noteApproach(ax, az, pose, back)
    self.approachLog = self.approachLog or {}
    local g = self.geo
    local tb = g.behind or 0
    self.approachLog[#self.approachLog + 1] = { { x = ax, z = az }, { x = ax - pose.dx * tb, z = az - pose.dz * tb }, { x = pose.qx, z = pose.qz } }
    if #self.approachLog > 50 then
        table.remove(self.approachLog, 1)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Liaison du plan vers une ligne, outil traîné
-- ------------------------------------------------------------------------------------------------------------
-- liaison (outil levé, en avant) qui mène à une baisse : remplacée par chemin + ligne d'approche ; true si remplacée
function T:replaceLink(leg)
    if not self.geo.trailed or leg.virtual or leg.reverse or leg.kind ~= "link" then
        return false
    end
    local L = self.an.nextLower[leg.k0 - 1]
    if L == nil or L > leg.k1 + 1 or L + 1 > #self.wps then
        return false
    end
    log("%s : liaison du plan (points %d à %d) vers la ligne au point %d : chemin et ligne d'approche pour l'outil traîné", self:name(), leg.k0,
        leg.k1, L)
    self:startJoin(L + 1, self.obstacleZones, "liaison")
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Garde-fou du chemin et de l'approche
-- ------------------------------------------------------------------------------------------------------------
-- true si la conduite s'arrête (tracteur ou outil sorti du champ + bordure pendant un chemin ou une approche)
function T:pathGuard(leg, px, pz, ox, oz)
    if not leg.virtual or (leg.label ~= "chemin" and leg.label ~= "approche") or self.io.onField == nil then
        return false
    end
    local inT = self.io:onField(px, pz)
    -- outil devant (coupe, behind < 0) : levé au-dessus du sol pendant le chemin, et le chercheur ne contrôle que le
    -- véhicule et les côtés du train : seul le tracteur est surveillé
    -- (28/11, champ 56) entrée tout droit vers le champ (repli) : l'outil traîné suit le tracteur qui rentre, il
    -- n'arrête plus le repli (sinon « Obstacle au demi-tour » sans fin à côté du champ) ; le tracteur reste surveillé
    local inO = not self:toolWatched() or leg.entryBack == true or self.io:onField(ox, oz)
    local wasT, wasO = leg.pgT, leg.pgO
    leg.pgT, leg.pgO = inT, inO
    local why = nil
    if wasT == true and not inT then
        why = string.format("tracteur hors du champ et de sa bordure en (%.1f, %.1f)", px, pz)
    elseif wasO == true and not inO then
        why = string.format("outil hors du champ et de sa bordure en (%.1f, %.1f)", ox, oz)
    end
    if why == nil then
        return false
    end
    if self.rootPathFree ~= nil and self:rootPathFree(why) then -- [FP arracheuse-demi-tour-depuis-ici]
        return false
    end
    log("%s : ATTENTION %s pendant le %s : arrêt, nouvel essai", self:name(), why, leg.label)
    self.leg = nil
    self.queue = {}
    self.obs = { o = nil, guard = true, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = true, tries = T.MAX_TRIES or 2, backedOff = true,
        idx = self.joinIdx or self.idx }
    self.stats.guards = (self.stats.guards or 0) + 1
    self:blocked("Obstacle au demi-tour")
    return true
end

return T
