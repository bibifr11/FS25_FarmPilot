-- [morceau] Join : rejoindre le rang. Suite de FieldWorkTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTask = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTask -- [morceau]
local F, log = fpp.F, fpp.log -- [morceau]
local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Rejoindre un point du plan
-- ------------------------------------------------------------------------------------------------------------
-- morceau k (de k - 1 à k) d'où repartir : un morceau travaillé (ou la ligne qui mène à une baisse) ; dans une
-- manœuvre, une liaison ou un recul : le début du rang suivant ; nil = plus rien à faire
function FieldWorkTask:joinIndexFrom(k)
    local n = #self.wps
    k = math.max(2, math.min(k, n))
    local rev, mode, work = F.segmentMode(self.wps, self.an, k, self.geo.trailed)
    if not rev and mode == "tool" and work then
        return k
    end
    local L = self.an.nextLower[k - 1]
    if L == nil then
        return nil
    end
    return math.min(L + 1, n)
end

-- longueur droite (tracteur) de la ligne d'approche
function FieldWorkTask:approachLength()
    local g = self.geo
    if g.trailed then
        return max(FieldWorkTask.APPROACH_TRAILED_MIN, FieldWorkTask.APPROACH_TRAILED_K * ((g.h or 0) + (g.L or 0)) + 2)
    end
    return max(FieldWorkTask.APPROACH_MIN, g.behind + 2)
end

-- pose voulue au départ du morceau j : outil en wps[j - 1], dans l'axe du morceau ; tracteur (tx, tz)
function FieldWorkTask:joinPose(j)
    local a, b = self.wps[j - 1], self.wps[j]
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    local lx, lz = F.left(dx, dz)
    local g = self.geo
    local tx, tz = a.x + dx * g.behind - lx * g.gx, a.z + dz * g.behind - lz * g.gx
    return { qx = a.x, qz = a.z, dx = dx, dz = dz, tx = tx, tz = tz }
end

function FieldWorkTask:resetDriving()
    self.leg = nil
    self.queue = {}
    self.joinIdx = nil
    self.forceLower = nil
    self.hereLower = nil -- [FP ventor-reprise-sur-place]
    self.lowerTarget = nil
end

-- (24/11, 1.2.8.8) garde-fou : jamais un morceau outil baissé sauté sans le dire. Saut en avant de from à j : les
-- morceaux travaillés laissés sont écrits au journal et notés pour la fin de la part (opts.onShiftSkip, un seul
-- bout gardé, voir AutonomousFieldWorkHeadFirst.lua)
FieldWorkTask.SKIP_NOTE_MIN = 2 -- morceaux travaillés laissés au moins pour le noter
function FieldWorkTask:noteSkippedWork(from, j, why)
    if from == nil or j == nil or j <= from + 1 or self.an == nil or self.an.down == nil then
        return
    end
    local first, last, count = nil, nil, 0
    for k = math.max(1, from - 1), j - 2 do
        if self.an.down[k] then
            first = first or k
            last = k
            count = count + 1
        end
    end
    if count < FieldWorkTask.SKIP_NOTE_MIN then
        return
    end
    log("%s : %s : %d morceau(x) outil baissé laissé(s) (points %d à %d)", self:name(), tostring(why), count, first, last + 1)
    if self.opts ~= nil and self.opts.onShiftSkip ~= nil then
        pcall(self.opts.onShiftSkip, self.vehicle, first, last + 1)
    end
end

-- [FP outil-baisse-gardee] (28/12, Terra Dos champ 27, point 238 : coupe attelée devant, son cap est pris vers la machine,
-- « attelage 179,9° » au journal : coupe sur la ligne et dans l'axe, jugée à 180° de biais, reprise sur place refusée et recul
-- de 10 m) arracheuse à coupe attelée devant : cap de la coupe remis dans le sens de la marche
function FieldWorkTask:cutHeading(ux, uz)
    local g = self.geo
    if g ~= nil and g.cutLeads == true and not g.trailed and (tonumber(g.behind) or 0) < 0 then
        local _, _, hx, hz = self.io:tractorPose()
        if ux * hx + uz * hz < 0 then
            return -ux, -uz
        end
    end
    return ux, uz
end

-- rejoindre le morceau j ; zones = obstacles à éviter ; why = journal ; back = longueur imposée de la ligne d'approche
function FieldWorkTask:startJoin(j, zones, why, back)
    if self.entryBackFrom == nil then -- passe d'entrée rejointe plus loin puis refaite depuis le bord : rien de laissé
        self:noteSkippedWork(self.idx, j, why)
    end
    self:resetDriving()
    if j == nil then
        log("%s : %s : plus rien à travailler après le point %d", self:name(), tostring(why), self.idx)
        self.idx = #self.wps + 1
        self:setState("fin")
        return
    end
    -- ligne d'approche : tout l'attelage sur le champ ou sa bordure, outil traîné assez long sinon début décalé
    -- (17/11, champ 7), voir FieldWorkTaskApproach.lua
    local pose
    self.joinWhy = why -- (28/11) départ / reprise : pas de place de virage gardée, voir T:arriveReserve
    j, pose, back = self:fitApproach(j, back)
    self.joinWhy = nil
    -- [FP-DEBUT Vigne-reprise-axe-tracteur]
    -- (5/12, vigne 249, Fendt 207 + Mercury traîné : « décalé de -0.7 m », reprise « à côté de la ligne du point 6
    -- (0.8 m de côté) : rejoint en avançant », le tracteur partait à gauche du couloir) en vigne, départ / reprise
    -- jugés et rejoints sur l'axe du TRACTEUR : la ligne du couloir, sans le décalage de l'outil
    local gx0 = self.geo ~= nil and self.geo.gx or 0
    if pose ~= nil and self.opts ~= nil and self.opts.vineRows ~= nil and gx0 ~= 0 and pose.dx ~= nil then
        local plx, plz = F.left(pose.dx, pose.dz)
        pose.tx, pose.tz = pose.tx + plx * gx0, pose.tz + plz * gx0
        log("%s : vigne : %s dans l'axe du tracteur (décalage de l'outil %.1f m ignoré)", self:name(), tostring(why), gx0)
    end
    -- [FP-FIN Vigne-reprise-axe-tracteur]
    self.idx = j
    self.joinIdx = j
    if self.an.down[j - 1] and not self.an.lowerAt[j - 1] then -- (18/11) baisse reportée au bout d'un recul : FieldWorkTaskFollow.lowerAfterReverse
        self.forceLower = j - 1
    end
    self.joinTarget = pose
    local ax, az = pose.tx - pose.dx * back, pose.tz - pose.dz * back
    self:noteApproach(ax, az, pose, back)
    self.shortEntry = nil
    local x, z, hx, hz = self.io:tractorPose()
    if (self.joinFails or 0) > 0 and self:rootWideHere(j, why) then -- [FP ventor-depart-entree] trajet déjà refusé
        return
    end
    -- reprise sur place : outil déjà sur le morceau visé, dans l'axe (arrêté au milieu d'un rang) : on repart d'ici
    -- (19/11, Lexion champ 80 : arrêtée au point 78, outil déjà passé au morceau suivant : demi-tour pour revenir de
    -- plus loin, coupe relevée) : morceaux voisins du même rang cherchés aussi (RESUME_BACK avant, RESUME_AHEAD après)
    do
        local ox, oz, ux, uz = self.io:toolPose()
        ux, uz = self:cutHeading(ux, uz) -- [FP outil-baisse-gardee]
        local found, fSide, fAlong
        -- (26/11, Lexion champ 80, machine posée à l'entrée face au champ, un peu de côté ou de biais : elle rejoignait
        -- la passe plus loin puis reculait jusqu'au bord) passe d'entrée, outil porté : à l'entrée, à peu près dans
        -- l'axe (ENTRY_GO_ANGLE, ENTRY_GO_SIDE m de côté, de ENTRY_GO_BEFORE m avant le bord à ENTRY_GO_AFTER m
        -- après) : elle part tout droit en coupant et revient sur la ligne en avançant, sans manœuvre
        local prof = self.opts ~= nil and self.opts.profile or nil
        local entryGo = j == 2 and self.wps[1] ~= nil and self.wps[1].kind == "entry" and not self.geo.trailed and prof ~= nil and prof.kind == "recolte"
            and not (FieldWorkTaskChopper ~= nil and FieldWorkTaskChopper.isChopperProfile ~= nil and FieldWorkTaskChopper.isChopperProfile(prof))
        local maxAngle = entryGo and FieldWorkTask.ENTRY_GO_ANGLE or FieldWorkTask.ON_LINE_ANGLE
        local maxSide = entryGo and FieldWorkTask.ENTRY_GO_SIDE or FieldWorkTask.ON_LINE_LATERAL
        local done = 0
        for k = math.max(2, j - FieldWorkTask.RESUME_BACK), math.min(#self.wps, j + FieldWorkTask.RESUME_AHEAD) do
            local a, b = self.wps[k - 1], self.wps[k]
            local sl = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
-- [FP-DEBUT Demi-tour-repli 1.4.4.0]
            -- (29/11, Oxbo MKB-4TR champ 13 : demi-tour du bout du rang 16 impossible, la reprise trouvait la coupe encore
            -- sur la fin du rang 16, repartait dessus sans demi-tour puis visait le rang 17 de travers : braquage à fond,
            -- elle tournait en rond) jamais de reprise sur un morceau situé avant un demi-tour de bout de ligne
            local crossTurn = false
            for m = k, j - 1 do
                if self.wps[m] ~= nil and self.wps[m].liveTurn then
                    crossTurn = true
                    break
                end
            end
-- [FP-FIN Demi-tour-repli 1.4.4.0]
            if sl > 0.01 and not b.reverse and not crossTurn and (k == j or self.an.down[k - 1] == self.an.down[j - 1]) then
                local dx, dz = (b.x - a.x) / sl, (b.z - a.z) / sl
                local tAlong = (ox - a.x) * dx + (oz - a.z) * dz
                local plx, plz = F.left(dx, dz)
                local tSide = abs((ox - a.x) * plx + (oz - a.z) * plz)
                local aligned = abs(F.angle(dx, dz, hx, hz)) <= maxAngle
                    and abs(F.angle(dx, dz, ux, uz)) <= maxAngle
                local minAlong = (entryGo and k == j) and -FieldWorkTask.ENTRY_GO_BEFORE or -0.5
                -- [FP-DEBUT arracheuse-saut-points]
                -- (20/12, champ 56, Varitron 470 : point 212, arbre derrière pendant le demi-tour, coupe déjà dans
                -- l'axe 5,7 m avant le point 215 (0,4 m de côté, 7°) : 2 calculs de 60 s, 1 m gagné à chaque fois)
                -- arracheuse : coupe dans l'axe jusqu'à ROOT_GO_BEFORE m avant le morceau visé : elle repart tout droit
                -- d'ici, les points d'avant (bloqués) sont sautés
                if k == j and self.geo.cutLeads and not entryGo then
                    minAlong = -FieldWorkTask.ROOT_GO_BEFORE
                end
                -- [FP-FIN arracheuse-saut-points]
                local side = (not entryGo or done + tAlong <= FieldWorkTask.ENTRY_GO_AFTER) and maxSide or FieldWorkTask.ON_LINE_LATERAL
                if aligned and tSide <= side and tAlong >= minAlong and tAlong <= sl + 0.5
                    and (tSide <= FieldWorkTask.ON_LINE_LATERAL or abs(F.angle(dx, dz, hx, hz)) <= FieldWorkTask.ON_LINE_ANGLE or entryGo) then
                    found, fSide, fAlong = k, tSide, tAlong
                    break
                end
            end
            if k >= j then
                done = done + sl
            end
        end
        if found ~= nil then
            j = found
            self.idx = j
            self.joinIdx = j
            self.forceLower = nil
            log("%s : %s : outil déjà sur le morceau %d (%.1f m de côté, %.1f m après son début) : on repart d'ici", self:name(), tostring(why),
                j - 1, fSide, fAlong)
            self.joinIdx = nil
            -- morceau travaillé : baisse forcée sur place, le tracteur a déjà pu passer le point suivant (arrêt
            -- carburant après une manœuvre, 17/11)
            if self.an.down[j - 1] and self.toolCmd ~= "down" then
                self.forceLower = j - 1
            end
            self:setState("rang")
            return
        end
    end
    -- ligne courte avec un outil traîné : il finit de s'aligner dans les premiers mètres du rang (tracé)
    if self.geo.trailed and back < self:shortApproach() - 0.5 then
        self.shortEntry = self.an.down[j - 1] and (j - 1) or self.an.nextLower[j - 1]
        log("%s : ligne d'approche courte (%.0f m) : l'outil traîné finira de s'aligner au début du rang", self:name(), back)
    end
    -- déjà sur la ligne, dans l'axe, avec de la place devant : tout droit
    local lx, lz = F.left(pose.dx, pose.dz)
    local lateral = abs((x - pose.tx) * lx + (z - pose.tz) * lz)
    local along = (pose.tx - x) * pose.dx + (pose.tz - z) * pose.dz
    local okHead = abs(F.angle(pose.dx, pose.dz, hx, hz)) <= FieldWorkTask.ON_LINE_ANGLE
    if okHead and self.geo.trailed then
        local _, _, ux, uz = self.io:toolPose()
        okHead = abs(F.angle(pose.dx, pose.dz, ux, uz)) <= FieldWorkTask.ON_LINE_ANGLE
    end
    if okHead and lateral <= FieldWorkTask.ON_LINE_LATERAL and along >= FieldWorkTask.ON_LINE_ROOM then
        log("%s : %s : déjà dans l'axe du point %d (%.1f m de côté, %.0f m devant) : tout droit", self:name(), tostring(why), j - 1, lateral, along)
        self:queueLeg(self:virtualLeg({ { x = x, z = z }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
        -- [FP-DEBUT Reprise-pose-sur-place]
        -- (4/12 17h32, 1.6.1.1, MF 7S.210 + broyeur champ 77 : reprise « point le plus proche », point 664 à 15 m
        -- devant dans l'axe : outil baissé seulement au point, les mètres d'avant restaient à faire) reprise dans l'axe
        -- d'un morceau travaillé, outil dans le champ et sur la ligne : outil baissé tout de suite, il avance en
        -- travaillant jusqu'au point
        if why == "reprise" and self.an.down[j - 1] then
            local ox, oz = self.io:toolPose()
            local field = self.plan ~= nil and self.plan.boundary or nil
            local toolSide = abs((ox - pose.tx) * lx + (oz - pose.tz) * lz)
            local inField = field ~= nil and FPPlanGeometry ~= nil and FPPlanGeometry.inside ~= nil and FPPlanGeometry.inside(field, ox, oz) == true
            if inField and toolSide <= FieldWorkTask.ON_LINE_LATERAL then
                log("%s : reprise : outil dans le champ sur la ligne du point %d (%.1f m de côté) : outil baissé ici, il travaille jusqu'au point", self:name(), j - 1, toolSide)
                self:toolDown("reprise sur place", j - 1)
                self.queue[#self.queue].workDown = true -- vitesse de travail sur ce tronçon (legSpeed)
            end
        end
        -- [FP-FIN Reprise-pose-sur-place]
        self:setState("approche")
        return
    end
    -- (19/11, 1.1.5.9, Lexion champ 80 : départ « Point le plus proche » à côté de la ligne, un peu de biais : demi-tour
    -- de 86 m pour une ligne d'approche derrière elle) : près de la ligne, de biais, point assez loin devant : on la
    -- rejoint en avançant (point de jonction sur la ligne, puis le point visé) ; (24/11, 1.2.8.7, broyeur traîné
    -- champ 27 : départ tout droit choisi à 1,1 m de la ligne, 20 m devant ; outil traîné exclu ici, la ligne
    -- d'approche de 20 m tombait DERRIÈRE le tracteur : boucle de 43 m dans l'herbe) outil traîné aussi : il finit
    -- de s'aligner dans les premiers mètres du rang
    if abs(F.angle(pose.dx, pose.dz, hx, hz)) <= FieldWorkTask.MERGE_ANGLE and lateral <= FieldWorkTask.MERGE_LATERAL
        and along >= FieldWorkTask.MERGE_K * lateral + FieldWorkTask.MERGE_MIN then
        if self.geo.trailed then
            self.shortEntry = self.an.down[j - 1] and (j - 1) or self.an.nextLower[j - 1]
        end
        local m = FieldWorkTask.MERGE_K * lateral + FieldWorkTask.MERGE_MIN * 0.5
        local mx, mz = pose.tx - pose.dx * (along - m), pose.tz - pose.dz * (along - m)
        log("%s : %s : à côté de la ligne du point %d (%.1f m de côté, %.0f m devant, %.0f°) : rejoint en avançant", self:name(), tostring(why), j - 1,
            lateral, along, math.deg(abs(F.angle(pose.dx, pose.dz, hx, hz))))
        self:queueLeg(self:virtualLeg({ { x = x, z = z }, { x = mx, z = mz }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
        self:setState("approche")
        return
    end
    -- (22/11, 1.2.1.7, Lexion champ 56 : reprise de biais près de la ligne, boucle pour revenir 6 m avant le point) :
    -- outil porté, chemin direct qui boucle : la ligne est rejointe plus loin en avançant, voir FieldWorkTaskApproach.lua
    if self:forwardJoin(j, ax, az, pose, zones, why, back) then return end
    if self:directJoin(ax, az, pose, zones, why, back) then return end -- (17/11) courbe directe dans le champ + bordure, voir FieldWorkTaskApproach.lua
    if self:vineYJoin(ax, az, pose, zones, why, back) then return end -- (01/12) vigne : avance dans l'herbe, recul en biais, entrée dans l'axe, voir FieldWorkTaskApproach.lua
    log("%s : %s : chemin vers le point %d (%.0f, %.0f), ligne d'approche de %.0f m, à %.0f m d'ici", self:name(), tostring(why), j - 1,
        pose.qx, pose.qz, back, sqrt((ax - x) ^ 2 + (az - z) ^ 2))
    self.planning = { handle = self.io:planPath(ax, az, pose.dx, pose.dz, zones, self:joinMayCrossCrop()), start = self.io:now(), ax = ax, az = az, why = why, zones = zones,
        back = back, j = j }
    self:setState("calcul")
end

FieldWorkTask.PATH_PROBE_STEP = 0.5 -- m entre deux sondes d'obstacle le long d'un chemin trouvé (vigne)

function FieldWorkTask:updatePlanning(dt)
    self.io:hold(dt)
    local p = self.planning
    local status, path = p.handle:update(dt)
    if status == "running" then
        if self.io:now() - p.start > FieldWorkTask.PLAN_TIMEOUT then
            status = "none"
        else
            return
        end
    end
    self.planning = nil
    if status == "manoeuvre" and self.queueManeuver ~= nil then self:queueManeuver(p, path) return end -- (04/12) manœuvre avant/arrière, voir FieldWorkTaskManeuver.lua
    if (status == "ok" or status == "partial") and path ~= nil and #path >= 2 then
        if status == "ok" then
            self.obs = nil
            self.joinFails = nil
        end
        local len = 0
        for i = 2, #path do
            len = len + sqrt((path[i].x - path[i - 1].x) ^ 2 + (path[i].z - path[i - 1].z) ^ 2)
        end
        if self.checkJoinPath ~= nil and self:checkJoinPath(p, path, len, status) then return end -- (18/11) chemin absurde ou jonction sans fin : FieldWorkTaskEntry.lua
        -- (03/12, vigne 249 : chemin de la grille AD, cases de 9 m, tracé à travers le muret) vigne : muret, poteaux,
        -- arbres sur le chemin trouvé : refusé comme le chemin direct, repli plus loin sur la ligne
        if self.opts ~= nil and self.opts.vineRows ~= nil and self.approachObstacle ~= nil then
            for i = 2, #path do
                local ax0, az0, bx0, bz0 = path[i - 1].x, path[i - 1].z, path[i].x, path[i].z
                local segL = sqrt((bx0 - ax0) ^ 2 + (bz0 - az0) ^ 2)
                local n = math.max(1, math.ceil(segL / FieldWorkTask.PATH_PROBE_STEP))
                for k = 0, n do
                    local qx, qz = ax0 + (bx0 - ax0) * k / n, az0 + (bz0 - az0) * k / n
                    if self:approachObstacle(qx, qz) then
                        log("%s : chemin trouvé refusé : obstacle fixe vers (%.0f, %.0f)", self:name(), qx, qz)
                        self:onNoPath(p)
                        return
                    end
                end
            end
        end
        local pose = self.joinTarget
        self:queueLeg(self:virtualLeg(path, false, "tractor", "chemin", F.TRANSIT_SPEED, status == "partial"))
        if status == "partial" then
            log("%s : chemin au plus près (%.0f m, %d points) : nouveau calcul à l'arrivée", self:name(), len, #path)
            self.queue[#self.queue].rejoin = { zones = p.zones, why = p.why }
        else
            log("%s : chemin trouvé (%.0f m, %d points), puis ligne d'approche", self:name(), len, #path)
            self:queueLeg(self:virtualLeg({ { x = p.ax, z = p.az }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
        end
        self:setState("chemin")
        return
    end
    log("%s : aucun chemin vers le point %d (%s)", self:name(), self.idx - 1, tostring(status))
    self:onNoPath(p)
end
