-- [FP-DEBUT benne-approche-machine]
-- ============================================================================================================
-- FarmPilot : CatchCombinePipeTaskApproach.lua
-- Benne vers une moissonneuse, une arracheuse ou une autre machine (pas l'ensileuse) : la situation est lue avant
-- le calcul du trajet.
-- 1. Situation : pose de la benne, pose, vitesse et route à venir de la machine (points de son plan). Cas :
--    A  la machine est devant la benne : trajet habituel ;
--    B  la machine est derrière la benne et ne vient pas vers elle : demi-tour d'abord ;
--    C  la machine vient vers la benne : pas de demi-tour, la benne l'attend (elle se dégage de sa voie comme
--       d'habitude, CatchCombinePipeTaskClear.lua) puis le trajet est calculé quand elle est là.
-- 2. Demi-tour (cas B, ou trajet refusé pour un virage trop serré au départ) : boucle en marche avant au rayon de
--    l'ensemble, simulée avec les remorques (FPClearSense.simulate), demi-tour complet d'abord (180°, retour par où la benne est venue), cherchée en s'éloignant du départ (avance
--    droite de 0 à APPROACH_LEAD_MAX m, boucle simple puis en poire, un côté puis l'autre). Chaque pose de chaque élément est contrôlée sur la
--    carte du champ (cases récoltées sans obstacle du scan, îlots oubliés permis ; case inconnue : lue au sol),
--    loin de la machine et de sa route. La première boucle qui tient est roulée ; le capteur mesure le départ.
--    Réglages « éviter la culture » et « limité au champ » : Strict = jamais sur la culture / hors du champ ; Off =
--    permis ; Moyen = respecté d'abord, et si aucune boucle ne tient, allégé petit à petit (hors champ permis, puis
--    culture permise). Obstacle : jamais.
--    Aucune boucle : le calcul habituel reprend (dégagement au capteur, CatchCombinePipeTaskSenseClear.lua).
-- 3. Trajet (benne dans le champ de la machine) : cases de APPROACH_FINEST m au plus fin ; virage trop serré près du
--    départ = pas de grille plus fine, demi-tour ; virage trop serré plus loin = un essai de trajet plus long qui
--    évite ce virage, puis la suite habituelle (trajet jusqu'avant le virage).
-- Lignes [AD-Approche] : situation, cas, places essayées, durées.
-- Chargé en dernier (register.lua), après FieldParkModuleTrackMap.lua et Sensors/ClearSense.lua.
-- ============================================================================================================
CatchCombinePipeTask.STATE_APPROACH = {}
CatchCombinePipeTask.APPROACH_BEHIND_DEG = 100   -- machine à plus de cet angle du nez de la benne : derrière elle
CatchCombinePipeTask.APPROACH_MIN_TURN_DEG = 60  -- en dessous, pas de demi-tour à faire
CatchCombinePipeTask.APPROACH_ROUTE = 80         -- m de route de la machine lus dans son plan
CatchCombinePipeTask.APPROACH_COMING = 15        -- m : route de la machine à moins de ça de la benne = elle vient
CatchCombinePipeTask.APPROACH_LEAD_STEP = 6      -- m entre deux places de demi-tour essayées
CatchCombinePipeTask.APPROACH_LEAD_MAX = 60      -- m : place de demi-tour la plus loin
CatchCombinePipeTask.APPROACH_STEER = 0.85       -- part du braquage maximal (marge pour suivre la courbe)
CatchCombinePipeTask.APPROACH_STRAIGHT = 6       -- m droits après la boucle (remorque alignée)
CatchCombinePipeTask.APPROACH_EXIT = 10          -- m libres exigés devant le nez à la fin de la boucle (place pour repartir)
CatchCombinePipeTask.APPROACH_FULL_TURN = 180    -- degrés : demi-tour complet essayé d'abord (retour par où la benne est venue)
CatchCombinePipeTask.APPROACH_MARGIN = 0.4       -- m autour de chaque élément
CatchCombinePipeTask.APPROACH_ROUTE_GAP = 6      -- m gardés avec la route de la machine
CatchCombinePipeTask.APPROACH_MACHINE_GAP = 12   -- m gardés avec la machine
CatchCombinePipeTask.APPROACH_SWINGS = {0, 30, 60} -- degrés : écart du côté opposé avant la boucle (boucle en poire, couloir étroit)
CatchCombinePipeTask.APPROACH_PER_FRAME = 3      -- places essayées par image
CatchCombinePipeTask.APPROACH_TURN_TIMEOUT = 90000
CatchCombinePipeTask.APPROACH_STUCK = 5000       -- ms sans bouger pendant la boucle : abandon
CatchCombinePipeTask.APPROACH_RETRY = 60000      -- ms avant un nouvel essai de demi-tour au même endroit
CatchCombinePipeTask.APPROACH_WAIT_NEAR = 15     -- m : la machine est là, fin de l'attente
CatchCombinePipeTask.APPROACH_WAIT_MAX = 120000  -- ms d'attente au plus
CatchCombinePipeTask.APPROACH_WAIT_CHECK = 500
CatchCombinePipeTask.APPROACH_FINEST = 2         -- m : cases les plus fines dans le champ de la machine

local T = CatchCombinePipeTask
local atan2 = math.atan2 or math.atan

local function log(task, text, ...)
    print(string.format("[AD-Approche] %s: " .. text, tostring(task.vehicle:getName()), ...))
end

local function nameOf(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "la machine")
end

local function poseOf(vehicle)
    local node = vehicle.components[1].node
    local x, _, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local l = math.sqrt(dx * dx + dz * dz)
    if l < 1e-6 then
        return x, z, 0, 1
    end
    return x, z, dx / l, dz / l
end

-- angle signé (degrés, + = à gauche du cap) entre le cap (dx, dz) et le vecteur (vx, vz) ; gauche = (dz, -dx)
local function signedAngle(dx, dz, vx, vz)
    return math.deg(atan2(vx * dz - vz * dx, vx * dx + vz * dz))
end

local function fieldIdAt(x, z)
    if ADUnloaderOtherField ~= nil and ADUnloaderOtherField.fieldIdAt ~= nil and AutoDrive.checkIsOnField(x, 0, z) then
        local ok, id = pcall(ADUnloaderOtherField.fieldIdAt, x, z)
        if ok then
            return id
        end
    end
    return nil
end

-- distance d'un point à une suite de points
local function distToLine(pts, x, z)
    local best = math.huge
    for i = 1, #pts do
        local a, b = pts[i], pts[i + 1] or pts[i]
        local ux, uz = b.x - a.x, b.z - a.z
        local l2 = ux * ux + uz * uz
        local t = l2 > 1e-6 and math.max(0, math.min(1, ((x - a.x) * ux + (z - a.z) * uz) / l2)) or 0
        local px, pz = a.x + ux * t, a.z + uz * t
        local d = math.sqrt((x - px) * (x - px) + (z - pz) * (z - pz))
        if d < best then
            best = d
        end
    end
    return best
end

-- ------------------------------------------------------------------------------------------------------------
-- 1. Situation
-- ------------------------------------------------------------------------------------------------------------
function T:approachApplies()
    local c = self.combine
    return c ~= nil and c.ad ~= nil and not c.ad.isChopper and not AutoDrive.isChopperUnloading(self.vehicle)
end

-- route à venir de la machine : points de son plan depuis le point en cours (APPROACH_ROUTE m), sinon sa droite
function T:approachMachineRoute(mx, mz, mdx, mdz)
    local pts = {{x = mx, z = mz}}
    local task = ADFpHarvestSignals ~= nil and ADFpHarvestSignals.taskOf ~= nil and ADFpHarvestSignals.taskOf(self.combine) or nil
    if task ~= nil and task.wps ~= nil and #task.wps > 0 then
        local i0 = math.max(1, math.min(task.idx or 1, #task.wps))
        local length = 0
        for i = i0, #task.wps do
            local p, q = pts[#pts], task.wps[i]
            length = length + MathUtil.vector2Length(q.x - p.x, q.z - p.z)
            pts[#pts + 1] = {x = q.x, z = q.z}
            if length >= T.APPROACH_ROUTE then
                break
            end
        end
        if #pts > 1 then
            return pts, "plan"
        end
    end
    pts[2] = {x = mx + mdx * T.APPROACH_ROUTE, z = mz + mdz * T.APPROACH_ROUTE}
    return pts, "cap"
end

function T:readSituation()
    local v, c = self.vehicle, self.combine
    local x, z, dx, dz = poseOf(v)
    local mx, mz, mdx, mdz = poseOf(c)
    local speed = c.getLastSpeed ~= nil and c:getLastSpeed() or 0
    local route, routeFrom = self:approachMachineRoute(mx, mz, mdx, mdz)
    local s = {x = x, z = z, dx = dx, dz = dz, mx = mx, mz = mz, mdx = mdx, mdz = mdz, speed = speed, route = route, routeFrom = routeFrom}
    s.dist = MathUtil.vector2Length(mx - x, mz - z)
    s.toMachine = signedAngle(dx, dz, mx - x, mz - z)   -- où est la machine par rapport au nez de la benne
    s.heading = signedAngle(dx, dz, mdx, mdz)            -- cap de la machine par rapport à celui de la benne
    s.routeGap = distToLine(route, x, z)
    -- la machine vient : elle roule, sa route passe près de la benne, et la benne est devant elle
    local ahead = (x - mx) * mdx + (z - mz) * mdz
    local onItsWay = s.routeGap < T.APPROACH_COMING and ahead > 0
    s.onItsWay = onItsWay
    s.coming = speed > 0.5 and onItsWay and s.dist > T.APPROACH_WAIT_NEAR + 5
    -- machine juste derrière la benne, dans le même sens : elle arrive ou elle est là, pas de demi-tour
    s.followed = onItsWay and math.abs(s.heading) < 90
    s.field = fieldIdAt(x, z)
    s.machineField = fieldIdAt(mx, mz)
    s.sameField = s.field ~= nil and s.field == s.machineField
    local turned = self.approachTurnedAt ~= nil and (g_time or 0) - self.approachTurnedAt < T.APPROACH_RETRY
        and MathUtil.vector2Length(x - self.approachTurnedX, z - self.approachTurnedZ) < 10
    if not s.sameField then
        s.case, s.why = "A", "benne hors du champ de la machine"
    elseif s.coming then
        s.case, s.why = "C", "la machine vient vers la benne"
    elseif s.followed then
        s.case, s.why = "A", "la machine est derriere la benne dans le meme sens, sur sa route"
    elseif math.abs(s.toMachine) > T.APPROACH_BEHIND_DEG and not turned then
        s.case, s.why = "B", "la machine est derriere la benne"
    else
        s.case, s.why = "A", turned and "demi-tour deja fait ici" or "la machine est devant la benne"
    end
    return s
end

function T:logSituation(s)
    log(self, "situation : %s a %.0f m, a %.0f deg du nez de la benne, son cap a %.0f deg du mien, %.1f km/h, sa route (%s) passe a %.0f m de moi, meme champ %s -> cas %s (%s)",
        nameOf(self.combine), s.dist, s.toMachine, s.heading, s.speed, s.routeFrom, s.routeGap, tostring(s.sameField), s.case, s.why)
end

-- ------------------------------------------------------------------------------------------------------------
-- 2. Demi-tour cherché sur la carte du champ
-- ------------------------------------------------------------------------------------------------------------
-- nature d'une case de la carte (SCAN_CELL m) : dans le champ de la benne ou non, culture ou non. Case du dernier
-- scan : récoltée sans obstacle ou îlot oublié = dans le champ, sans culture ; case « culture » = dans le champ,
-- culture. Case inconnue du scan (récoltée depuis, hors du champ, ou pas de scan) : lue au sol ; l'îlot oublié n'est
-- cherché que dans le champ, la culture d'un champ voisin reste de la culture ET du hors champ.
-- Renvoie « libre », « ici » (sous l'ensemble au départ) ou une table {inField, crop}, et la clé de la case.
function T:approachCellKind(a, x, z)
    local c = ADTrackMap ~= nil and ADTrackMap.SCAN_CELL or 2
    local ix, iz = math.floor(x / c), math.floor(z / c)
    local key = ix * 100000 + iz
    local known = a.cells[key]
    if known ~= nil then
        return known, key
    end
    local kind
    local scan = a.scan
    if scan ~= nil and (scan.harvested[key] or (scan.islandSet ~= nil and scan.islandSet[key])) then
        kind = "libre"
    elseif scan ~= nil and scan.cropSet ~= nil and scan.cropSet[key] then
        kind = {inField = true, crop = true}
    else
        local cx, cz = ix * c + c / 2, iz * c + c / 2
        a.read = a.read + 1
        local inField = fieldIdAt(cx, cz) == a.field and PathFinderModule.getMapOnFieldAt(cx, cz) == true
        local crop = PathFinderModule.getMapCropAt(cx, cz) ~= 0
        if crop and inField and ADFieldPark ~= nil and ADFieldPark.isCropIsland ~= nil then
            a.islandCache = a.islandCache or {}
            local okI, isl = pcall(ADFieldPark.isCropIsland, PathFinderModule.getMapCropAt(cx, cz), cx, cz, a.islandCache)
            if okI and isl == true then
                crop = false
            end
        end
        kind = {inField = inField, crop = crop}
        if inField and not crop then
            kind.obstacle = self:approachCellObstacle(a, key, cx, cz)
        end
    end
    a.cells[key] = kind
    return kind, key
end

-- obstacle fixe dans la case, lu au sol comme le scan (une fois par case)
function T:approachCellObstacle(a, key, cx, cz)
    local known = a.obstacles[key]
    if known ~= nil then
        return known
    end
    local c = ADTrackMap.SCAN_CELL or 2
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, cx, 1, cz)
    ADTrackMap.scanHits = 0
    overlapBox(cx, y + 1.5, cz, 0, 0, 0, c / 2, 1.2, c / 2, "scanHit", ADTrackMap, AutoDrive.collisionMaskTerrain, true, true, true, true)
    known = ADTrackMap.scanHits > 0
    a.obstacles[key] = known
    return known
end

-- la case peut être roulée avec les réglages en cours ; sinon la raison. Hors du champ : seulement si a.allowOff ;
-- culture (du champ ou d'un champ voisin) : seulement si a.allowCrop ; les deux règles tiennent ensemble ; un
-- obstacle n'est jamais permis
function T:approachCellFree(a, x, z)
    local kind, key = self:approachCellKind(a, x, z)
    if kind == "libre" or kind == "ici" then
        return true
    end
    if not kind.inField and not a.allowOff then
        return false, "hors champ"
    end
    if kind.crop and not a.allowCrop then
        return false, "culture"
    end
    if kind.obstacle == nil then
        local c = ADTrackMap.SCAN_CELL or 2
        kind.obstacle = self:approachCellObstacle(a, key, math.floor(x / c) * c + c / 2, math.floor(z / c) * c + c / 2)
    end
    if kind.obstacle then
        return false, "obstacle"
    end
    return true
end

-- toutes les poses d'une boucle simulée tiennent ? sinon la raison et l'endroit
function T:approachCheckLoop(a, res)
    local m = T.APPROACH_MARGIN
    local c = ADTrackMap ~= nil and ADTrackMap.SCAN_CELL or 2
    for _, st in ipairs(res) do
        for pi, p in ipairs(st.poses) do
            local dx, dz = math.sin(p.heading), math.cos(p.heading)
            local off, hw = p.offX or 0, p.halfW + m
            if pi == 1 then
                if MathUtil.vector2Length(p.x - a.s.mx, p.z - a.s.mz) < T.APPROACH_MACHINE_GAP then
                    return false, "trop pres de la machine", p.x, p.z
                end
                if st.s > 0 and distToLine(a.s.route, p.x, p.z) < T.APPROACH_ROUTE_GAP + hw then
                    return false, "sur la route de la machine", p.x, p.z
                end
            end
            -- bords de la boîte, un point tous les SCAN_CELL / 2 m
            local along = -p.back - m
            while true do
                local a2 = math.min(along, p.front + m)
                for _, side in ipairs({off + hw, off, off - hw}) do
                    local x, z = p.x + dx * a2 + dz * side, p.z + dz * a2 - dx * side
                    local free, whyNot = self:approachCellFree(a, x, z)
                    if not free then
                        return false, whyNot or "sol", x, z
                    end
                end
                if along >= p.front + m then
                    break
                end
                along = along + c / 2
            end
        end
    end
    return true
end

-- réglage du joueur : « off », « moyen » ou « strict »
function T.approachMode(name, vehicle)
    local ok, value = pcall(AutoDrive.getSetting, name, vehicle)
    if not ok or value == nil or value == false then
        return "off"
    end
    return value == "strict" and "strict" or "moyen"
end

-- vrai : recherche de demi-tour lancée (état APPROACH)
function T:approachStartTurn(s, why)
    if FPClearSense == nil or FPClearSense.simulate == nil or ADTrackMap == nil then
        return false
    end
    if self.approachFailedAt ~= nil and (g_time or 0) - self.approachFailedAt < T.APPROACH_RETRY
        and MathUtil.vector2Length(s.x - self.approachFailedX, s.z - self.approachFailedZ) < 10 then
        return false
    end
    -- angle à tourner de chaque côté pour avoir la machine devant le nez
    local left = s.toMachine > 0 and s.toMachine or 360 + s.toMachine
    local right = 360 - left
    if math.min(left, right) < T.APPROACH_MIN_TURN_DEG then
        return false
    end
    local scan = s.field ~= nil and ADTrackMap.scans[s.field] or nil
    if scan == nil and s.field ~= nil and ADTrackMap.startScan ~= nil then
        pcall(ADTrackMap.startScan, s.field, s.x, s.z) -- carte du champ faite pour les prochaines fois
        scan = nil
    end
    if scan ~= nil and (scan.pass or 0) < 1 then
        scan = nil
    end
    local sides = left <= right and {{1, left}, {-1, right}} or {{-1, right}, {1, left}}
    local cands = {}
    -- rayons : celui de l'ensemble du calcul de trajet d'abord, puis plus serré jusqu'au braquage du tracteur (la
    -- simulation donne la place prise par la remorque à chaque rayon)
    local radii, wb = self:approachRadii()
    if radii == nil then
        return false
    end
    -- demi-tour complet d'abord : la benne repart par où elle est venue. Ensuite seulement la boucle qui s'arrête
    -- le nez vers la machine (elle peut finir face à la culture : APPROACH_EXIT m libres devant sont exigés)
    for pass = 1, 2 do
        for _, radius in ipairs(radii) do
            for lead = 0, T.APPROACH_LEAD_MAX, T.APPROACH_LEAD_STEP do
                for _, pre in ipairs(T.APPROACH_SWINGS) do
                    for _, sd in ipairs(sides) do
                        local direct = math.min(sd[2], 200)
                        if pass == 1 then
                            cands[#cands + 1] = {radius = radius, lead = lead, pre = pre, side = sd[1], turn = T.APPROACH_FULL_TURN}
                        elseif math.abs(direct - T.APPROACH_FULL_TURN) > 20 then
                            cands[#cands + 1] = {radius = radius, lead = lead, pre = pre, side = sd[1], turn = direct}
                        end
                    end
                end
            end
        end
    end
    -- réglages « éviter la culture » et « limité au champ » : Off = permis ; Strict = jamais ; Moyen = respecté
    -- d'abord, et si aucun demi-tour ne tient, comme Off
    local cropMode, fieldMode = T.approachMode("avoidFruit", self.vehicle), T.approachMode("restrictToField", self.vehicle)
    self.approach = {phase = "search", cropMode = cropMode, fieldMode = fieldMode, allowCrop = cropMode == "off", allowOff = fieldMode == "off", s = s, scan = scan, field = s.field, cands = cands, next = 1, cells = {}, obstacles = {}, read = 0,
        t0 = g_time or 0, frames = 0, refused = {}, why = why, wb = wb}
    -- les cases sous l'ensemble à sa place de départ sont libres (il y est)
    local okP, here = pcall(FPClearSense.simulate, self.vehicle, {{0, 1, 0.1}}, 1)
    if okP and type(here) == "table" and here[1] ~= nil then
        local c = ADTrackMap.SCAN_CELL or 2
        local m = T.APPROACH_MARGIN
        for _, p in ipairs(here[1].poses) do
            local dx, dz = math.sin(p.heading), math.cos(p.heading)
            local along = -p.back - m
            while along <= p.front + m + c / 2 do
                local across = (p.offX or 0) - p.halfW - m
                while across <= (p.offX or 0) + p.halfW + m + c / 2 do
                    local x, z = p.x + dx * along + dz * across, p.z + dz * along - dx * across
                    self.approach.cells[math.floor(x / c) * 100000 + math.floor(z / c)] = "ici"
                    across = across + c / 2
                end
                along = along + c / 2
            end
        end
    end
    self.state = T.STATE_APPROACH
    log(self, "demi-tour avant d'aller a %s (%s) : %d places a essayer sur la carte du champ %s (%s), a gauche %.0f deg, a droite %.0f deg, rayons %.1f a %.1f m, reglages : culture %s, champ %s",
        nameOf(self.combine), tostring(why), #cands, tostring(s.field), scan ~= nil and "scan" or "sol lu, pas encore de scan", left, right, radii[1], radii[#radii], cropMode, fieldMode)
    return true
end

-- rayons de boucle à essayer, du plus large au plus serré, et l'empattement
function T:approachRadii()
    local ok, probe, maxDeg, wb = pcall(FPClearSense.simulate, self.vehicle, {{0, 1, 0.1}}, 1)
    if not ok or probe == nil or maxDeg == nil or wb == nil or maxDeg <= 1 then
        return nil
    end
    local tight = wb / math.tan(math.rad(maxDeg * T.APPROACH_STEER))
    local okR, train = pcall(AutoDrive.getDriverRadius, self.vehicle)
    if not okR or train == nil or train <= tight + 0.5 then
        return {tight}, wb
    end
    return {train, (train + tight) / 2, tight}, wb
end

-- une place : boucle simulée puis contrôlée ; rend les points à rouler
function T:approachTryCandidate(a, cand)
    local radius = cand.radius
    local steer = math.deg(math.atan(a.wb / radius))
    local arc = math.rad(cand.turn) * radius
    local legs = {}
    if cand.lead > 0 then
        legs[#legs + 1] = {0, 1, cand.lead}
    end
    if cand.pre > 0 then
        legs[#legs + 1] = {-steer * cand.side, 1, math.rad(cand.pre) * radius}
        arc = math.rad(cand.turn + cand.pre) * radius
    end
    legs[#legs + 1] = {steer * cand.side, 1, arc}
    legs[#legs + 1] = {0, 1, T.APPROACH_EXIT}
    local res = FPClearSense.simulate(self.vehicle, legs, 1)
    if res == nil or #res < 2 then
        return nil, "simulation impossible"
    end
    local ok, why, x, z = self:approachCheckLoop(a, res)
    if not ok then
        return nil, why, x, z
    end
    -- le capteur mesure le départ (obstacle que la carte ne connaît pas)
    if FPClearSense.roll ~= nil then
        local first = legs[1]
        local need = math.min(first[3], 10)
        local okR, free, _, obstacle = pcall(FPClearSense.roll, self.vehicle, first[1], 1, need)
        if okR and free ~= nil and free < need - 0.05 then
            return nil, "capteur : " .. tostring(obstacle or "obstacle") .. string.format(" a %.1f m", free)
        end
    end
    -- roulé : la boucle et APPROACH_STRAIGHT m droits ; le reste de la droite de sortie est seulement contrôlé
    local points = {}
    local stop = (res[#res].s or 0) - (T.APPROACH_EXIT - T.APPROACH_STRAIGHT)
    for i = 2, #res do
        if (res[i].s or 0) > stop + 0.01 then
            break
        end
        local p = res[i].poses[1]
        points[#points + 1] = {x = p.x, y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, p.x, 1, p.z), z = p.z}
    end
    return points, nil, radius, arc
end

function T:approachEnd(found)
    local a = self.approach
    self.approach = nil
    local x, z = poseOf(self.vehicle)
    if found then
        self.approachTurnedAt, self.approachTurnedX, self.approachTurnedZ = g_time or 0, x, z
    else
        self.approachFailedAt, self.approachFailedX, self.approachFailedZ = g_time or 0, x, z
    end
    if a ~= nil and a.phase ~= "wait" then
        self.waitForCheckTimer.elapsedTime = self.retryDelay or T.RETRY_DELAY_MIN -- nouveau calcul tout de suite
    end
    self.state = T.STATE_DELAY_PATHPLANNING
end

function T:updateApproach(dt)
    local a = self.approach
    local v = self.vehicle
    if a == nil then
        self.state = T.STATE_DELAY_PATHPLANNING
        return
    end
    if a.phase == "search" then
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        a.frames = a.frames + 1
        for _ = 1, T.APPROACH_PER_FRAME do
            local cand = a.cands[a.next]
            if cand == nil then
                local parts = {}
                for r, n in pairs(a.refused) do
                    parts[#parts + 1] = string.format("%s %d", r, n)
                end
                -- Moyen : allégé petit à petit, le hors champ d'abord, la culture ensuite
                local relaxOff = a.fieldMode == "moyen" and not a.allowOff
                local relaxCrop = not relaxOff and a.cropMode == "moyen" and not a.allowCrop
                if relaxCrop or relaxOff then
                    log(self, "aucune place de demi-tour jusqu'a %d m en respectant les reglages (%s) : reglage Moyen, nouvel essai avec %s", T.APPROACH_LEAD_MAX,
                        table.concat(parts, ", "), relaxOff and "le hors champ permis" or "la culture permise")
                    a.allowCrop, a.allowOff = a.allowCrop or relaxCrop, a.allowOff or relaxOff
                    a.next, a.refused, a.relaxed = 1, {}, true
                    return
                end
                log(self, "aucune place de demi-tour jusqu'a %d m (%s ; %d images, %d cases lues au sol) : calcul habituel", T.APPROACH_LEAD_MAX,
                    table.concat(parts, ", "), a.frames, a.read)
                self:approachEnd(false)
                return
            end
            a.next = a.next + 1
            local ok, points, why, p3, p4 = pcall(self.approachTryCandidate, self, a, cand)
            if not ok then
                why, points = tostring(points), nil
            end
            if points ~= nil then
                log(self, "demi-tour choisi : %d m tout droit, ecart de %d deg a %s puis boucle a %s de %.0f deg au rayon de %.1f m, %d places essayees en %d images (%d ms), %d cases lues au sol",
                    cand.lead, cand.pre, cand.side > 0 and "droite" or "gauche", cand.side > 0 and "gauche" or "droite", cand.turn + cand.pre, p3 or 0, a.next - 1, a.frames, (g_time or 0) - a.t0, a.read)
                v.ad.drivePathModule:setWayPoints(points)
                a.phase, a.t1, a.still = "turn", g_time or 0, 0
                return
            end
            local short = tostring(why):match("^capteur") and "capteur" or tostring(why)
            a.refused[short] = (a.refused[short] or 0) + 1
            if a.next <= 7 or short == "capteur" then
                log(self, "place a %d m, rayon %.1f m, ecart %d deg, boucle a %s : refusee (%s%s)", cand.lead, cand.radius, cand.pre, cand.side > 0 and "gauche" or "droite", tostring(why),
                    p3 ~= nil and string.format(" vers %.0f,%.0f", p3, p4) or "")
            end
        end
        return
    elseif a.phase == "turn" then
        local now = g_time or 0
        if v.ad.drivePathModule:isTargetReached() then
            log(self, "demi-tour fini en %.0f s, trajet calcule vers %s", (now - a.t1) / 1000, nameOf(self.combine))
            self:approachEnd(true)
            return
        end
        a.still = (v.lastSpeedReal or 0) <= 0.0002 and a.still + dt or 0
        if a.still > T.APPROACH_STUCK or now - a.t1 > T.APPROACH_TURN_TIMEOUT then
            log(self, "demi-tour arrete (%s), calcul habituel", a.still > T.APPROACH_STUCK and "benne a l'arret" or "trop long")
            self:approachEnd(false)
            return
        end
        v.ad.drivePathModule:update(dt)
        return
    end
    -- attente : la machine vient
    v.ad.specialDrivingModule:stopVehicle()
    v.ad.specialDrivingModule:update(dt)
    a.check = (a.check or 0) + dt
    if a.check < T.APPROACH_WAIT_CHECK then
        return
    end
    a.check = 0
    if self:isInCombinePath() then
        self.approach = nil
        self:startClearWay() -- dans sa voie : se dégager (CatchCombinePipeTaskClear.lua)
        return
    end
    local s = self:readSituation()
    local now = g_time or 0
    local why = nil
    if s.dist < T.APPROACH_WAIT_NEAR then
        why = string.format("elle est a %.0f m", s.dist)
    elseif not (s.onItsWay and s.speed > 0.5) then
        why = "elle ne vient plus vers moi"
    elseif now - a.t0 > T.APPROACH_WAIT_MAX then
        why = "attente trop longue"
    end
    if why ~= nil then
        log(self, "fin de l'attente de %s apres %.0f s (%s), trajet calcule", nameOf(self.combine), (now - a.t0) / 1000, why)
        self.approachWaitedAt = now
        self:approachEnd(false)
        self.approachFailedAt = nil
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement dans la tâche
-- ------------------------------------------------------------------------------------------------------------
local baseStartNewPathFinding = T.startNewPathFinding
function T:startNewPathFinding()
    local started = baseStartNewPathFinding(self)
    if not started or not self:approachApplies() then
        return started
    end
    local ok, s = pcall(self.readSituation, self)
    if not ok or s == nil then
        return started
    end
    self:logSituation(s)
    local pf = self.vehicle.ad.pathFinderModule
    if s.case == "B" and self:approachStartTurn(s, s.why) then
        pf:abort()
        self.newPathFindingCounter = math.max(0, (self.newPathFindingCounter or 1) - 1) -- pas un calcul raté
        return false
    end
    if s.case == "C" and (self.approachWaitedAt == nil or (g_time or 0) - self.approachWaitedAt > 5000) then
        pf:abort()
        self.newPathFindingCounter = math.max(0, (self.newPathFindingCounter or 1) - 1)
        self.approach = {phase = "wait", t0 = g_time or 0}
        self.state = T.STATE_APPROACH
        log(self, "%s vient vers moi (%.0f m, %.1f km/h) : pas de demi-tour, je l'attends", nameOf(self.combine), s.dist, s.speed)
        return false
    end
    pf.fpApproach = s.sameField
    pf.fpApproachT0 = g_time or 0
    return started
end

local baseUpdateNoRouteStates = T.updateNoRouteStates
function T:updateNoRouteStates(dt)
    if self.state == T.STATE_APPROACH then
        self:updateApproach(dt)
        return true
    end
    return baseUpdateNoRouteStates(self, dt)
end

-- texte du HUD
local baseGetI18nInfo = T.getI18nInfo
function T:getI18nInfo()
    if self.state == T.STATE_APPROACH then
        local harvester = AbstractTask.getHarvesterI18n(self.combine)
        if self.approach ~= nil and self.approach.phase == "wait" then
            return "$l10n_AD_task_approach_wait; " .. harvester
        end
        return "$l10n_AD_task_approach_turn; " .. harvester
    end
    return baseGetI18nInfo(self)
end

-- aucun trajet à cause d'un virage trop serré au départ : demi-tour cherché tout de suite
local baseTryNoRouteFallbacks = T.tryNoRouteFallbacks
function T:tryNoRouteFallbacks()
    local pf = self.vehicle.ad.pathFinderModule
    if pf.fpSharpStart ~= nil and self:approachApplies() then
        pf.fpSharpStart = nil
        local ok, s = pcall(self.readSituation, self)
        if ok and s ~= nil and s.sameField and not s.coming and self:approachStartTurn(s, "virage trop serre au depart") then
            return true
        end
    end
    return baseTryNoRouteFallbacks(self)
end

local baseOnRouteFound = T.onRouteFound
function T:onRouteFound()
    local pf = self.vehicle.ad.pathFinderModule
    if pf.fpApproachT0 ~= nil then
        log(self, "trajet vers %s trouve en %d ms%s", nameOf(self.combine), (g_time or 0) - pf.fpApproachT0, pf.fpLongTried and " (trajet plus long essaye)" or "")
        pf.fpApproachT0 = nil
    end
    return baseOnRouteFound(self)
end

-- ------------------------------------------------------------------------------------------------------------
-- 3. Calcul du trajet : pas de cascade de grilles dans le champ de la machine
-- ------------------------------------------------------------------------------------------------------------
local baseReset = PathFinderModule.reset
function PathFinderModule:reset(...)
    self.fpApproach, self.fpApproachT0, self.fpSharpStart, self.fpLongTried, self.fpLongZone = nil, nil, nil, nil, nil
    self.fpKept, self.fpUseKept = nil, nil
    return baseReset(self, ...)
end

-- cases de APPROACH_FINEST m au plus fin
local baseGridSteps = PathFinderModule.gridSteps
function PathFinderModule:gridSteps()
    local n = baseGridSteps(self)
    if self.fpApproach then
        for step = 1, n do
            if self:getGridScale(step) * (self.realTurnRadius or 0) <= T.APPROACH_FINEST + 0.01 then
                return step
            end
        end
    end
    return n
end

-- appelé par PathFinderModuleVerify.lua quand le trajet a un virage trop serré ; vrai = traité ici
function PathFinderModule:fpApproachSharp(sharp)
    if not self.fpApproach or self.wayPoints == nil then
        return false
    end
    local index = math.max(1, math.min(self.firstSharpIndex or 1, #self.wayPoints))
    local along = 0
    for i = 2, index do
        along = along + MathUtil.vector2Length(self.wayPoints[i].x - self.wayPoints[i - 1].x, self.wayPoints[i].z - self.wayPoints[i - 1].z)
    end
    local p = self.wayPoints[index]
    local radius = self.realTurnRadius or self.minTurnRadius
    if along <= 2 * radius then
        print(string.format("[AD-Approche] %s: virage trop serre a %.0f m du depart (vers %.0f,%.0f) : la benne n'est pas dans le bon sens, pas de grille plus fine, demi-tour d'abord",
            self:getLogName(), along, p.x, p.z))
        self.fpSharpStart = {x = p.x, z = p.z}
        self:abort()
        self.smoothStep = 3
        return true
    end
    if not self.fpLongTried then
        self.fpLongTried = true
        self.fpLongZone = {x = p.x, z = p.z, radius = radius, byCenter = true}
        self.blockedZones = self.blockedZones or {}
        table.insert(self.blockedZones, self.fpLongZone)
        print(string.format("[AD-Approche] %s: trajet court refuse (virage trop serre a %.0f m du depart, vers %.0f,%.0f) : essai d'un trajet plus long qui evite ce virage",
            self:getLogName(), along, p.x, p.z))
        self.isFinished = false
        self:autoRestart()
        return true
    end
    return false
end

-- le trajet plus long n'existe pas : zone retirée, le trajet court revient (roulé jusqu'avant le virage)
local baseExtendRange = PathFinderModule.extendRangeIfTooFar
function PathFinderModule:extendRangeIfTooFar(...)
    if self.fpApproach and self.fpLongZone ~= nil then
        for i = #(self.blockedZones or {}), 1, -1 do
            if self.blockedZones[i] == self.fpLongZone then
                table.remove(self.blockedZones, i)
            end
        end
        if self.blockedZones ~= nil and #self.blockedZones == 0 then
            self.blockedZones = nil
        end
        self.fpLongZone = nil
        print(string.format("[AD-Approche] %s: pas de trajet plus long, retour au trajet court", self:getLogName()))
        self:autoRestart()
        return true
    end
    return baseExtendRange(self, ...)
end
-- [FP-FIN benne-approche-machine]

-- [FP-DEBUT benne-trajet-garde]
-- ============================================================================================================
-- Trajet gardé en réserve. Journal du 23/12, 21:30:07 à 21:37:06 (champ 56) : 30 fois, un trajet entier, contrôlé
-- (culture, bord du champ, obstacles) et sans virage trop serré, est refusé pour ses petits angles (« zigzag »,
-- PathFinderModuleVerify.lua) ; la grille plus fine échoue ensuite à chaque fois et la benne n'a plus de trajet.
-- Règle : ce trajet est gardé, avec le moins d'angles. La grille plus fine donne un trajet entier : il passe avant.
-- Elle ne donne rien, ou seulement un bout de trajet : la benne part avec le trajet gardé.
-- ============================================================================================================
-- appelé par PathFinderModuleVerify.lua (branche « zigzag ») ; angles : petits angles gardés
function PathFinderModule:fpKeepRoute(angles)
    if not self.fpApproach or self.partialPath or self.wayPoints == nil or #self.wayPoints < 2
        or (self.fpKept ~= nil and self.fpKept.angles <= angles) then
        return
    end
    -- les virages ont été arrondis depuis le contrôle : le trajet tel qu'il serait roulé est contrôlé une fois de plus
    local bad, reason = self:findBlockedStretch()
    if bad ~= nil then
        local p = self.wayPoints[bad]
        print(string.format("[AD-Approche] %s: trajet entier en cases de %.1f m pas garde en reserve : %s vers %.0f,%.0f une fois les virages arrondis", self:getLogName(), self.minTurnRadius, tostring(reason), p.x, p.z))
        return
    end
    local points = {}
    for i, p in ipairs(self.wayPoints) do
        points[i] = p
    end
    self.fpKept = {points = points, angles = angles, size = self.minTurnRadius}
end

local function takeKept(pf, why)
    local kept = pf.fpKept
    pf.fpKept, pf.fpSharpStart = nil, nil
    pf.wayPoints = kept.points
    pf.partialPath, pf.completelyBlocked = false, false
    local first, last = kept.points[1], kept.points[#kept.points]
    print(string.format("[AD-Approche] %s: %s : le trajet entier en cases de %.1f m est pris (%d points, %d petits angles, aucun virage trop serre, %.0f,%.0f -> %.0f,%.0f)",
        pf:getLogName(), why, kept.size or 0, #kept.points, kept.angles, first.x, first.z, last.x, last.z))
end

local baseCheckSmoothed = PathFinderModule.checkSmoothedPath
function PathFinderModule:checkSmoothedPath()
    if self.fpUseKept then
        self.fpUseKept = nil
        return false -- déjà contrôlé quand il a été gardé
    end
    local stop = baseCheckSmoothed(self)
    if self.fpKept == nil or not self.isFinished then
        return stop -- rien en réserve, ou la recherche continue
    end
    if self.partialPath or (stop and #(self.wayPoints or {}) == 0) then
        takeKept(self, self.partialPath and "seulement un bout de trajet en cases plus fines" or "trajet refuse en cases plus fines")
        self.smoothStep = 2 -- la fin du trajet (la place le long de la machine) reste à ajouter
        return false
    end
    self.fpKept = nil
    return stop
end

-- aucun chemin dans la grille la plus fine
local baseExtendKept = PathFinderModule.extendRangeIfTooFar
function PathFinderModule:extendRangeIfTooFar(...)
    if self.fpApproach and self.fpKept ~= nil and (self.gridScaleStep or 0) >= self:gridSteps() then
        takeKept(self, "pas de chemin en cases plus fines")
        self.fpUseKept = true
        self.isFinished, self.smoothDone, self.dubinsDone = true, false, false
        self.smoothStep, self.smoothIndex, self.filteredIndex, self.filteredWPs = 2, 1, 1, {}
        return true
    end
    return baseExtendKept(self, ...)
end
-- [FP-FIN benne-trajet-garde]

-- [FP-DEBUT benne-approche-vidage]
-- ============================================================================================================
-- La même marche pour la tâche « décharger la machine » (EmptyHarvesterTask : la machine a appelé la benne) :
-- situation lue à chaque nouveau calcul vers la goulotte, demi-tour d'abord (cas B, ou virage trop serré au
-- départ), attente quand la machine vient vers la benne et que la benne n'est pas dans sa voie (cas C), pas de
-- cascade de grilles dans le champ de la machine.
-- Place d'alignement (derrière la goulotte d'une machine arrêtée) refusée par un obstacle ou le bord du champ :
-- avancée vers la goulotte jusqu'à la première place libre (alignement plus court) au lieu d'aucun trajet.
-- Vaut pour tout calcul vers la goulotte (cette tâche et CatchCombinePipeTask), sauf la place derrière la machine.
-- ============================================================================================================
local E = EmptyHarvesterTask
E.STATE_APPROACH = {}
E.APPROACH_LANE = 5        -- m : route de la machine à moins de ça = la benne est dans sa voie, pas d'attente sur place
E.APPROACH_SLIDE_STEP = 2  -- m entre deux places d'alignement essayées
E.APPROACH_SLIDE_BOX = 4.5 -- m : demi-côté de la place contrôlée (case la plus large du calcul)

for _, name in ipairs({"approachApplies", "approachMachineRoute", "readSituation", "logSituation", "approachCellKind", "approachCellObstacle",
    "approachCellFree", "approachCheckLoop", "approachStartTurn", "approachRadii", "approachTryCandidate", "updateApproach"}) do
    E[name] = T[name]
end

function E:isInCombinePath()
    return false
end

-- fin du demi-tour ou de l'attente : nouveau calcul vers la goulotte
function E:approachEnd(found)
    self.approach = nil
    local x, z = poseOf(self.vehicle)
    if found then
        self.approachTurnedAt, self.approachTurnedX, self.approachTurnedZ = g_time or 0, x, z
    else
        self.approachFailedAt, self.approachFailedX, self.approachFailedZ = g_time or 0, x, z
    end
    local pf = self.vehicle.ad.pathFinderModule
    pf:reset()
    pf:startPathPlanningToPipe(self.combine, false)
    E.allowPartial(self.vehicle)
    self.state = E.STATE_PATHPLANNING
    self:approachOnStart()
end

-- un calcul vers la goulotte vient d'être lancé par la tâche : la situation d'abord
function E:approachOnStart()
    local pf = self.vehicle.ad.pathFinderModule
    self.approachSeenStart = pf.fpPipeStarts
    if self.state ~= E.STATE_PATHPLANNING or not self:approachApplies() then
        return
    end
    local ok, s = pcall(self.readSituation, self)
    if not ok or s == nil then
        return
    end
    self:logSituation(s)
    if s.case == "B" and self:approachStartTurn(s, s.why) then
        pf:abort()
        self.state = E.STATE_APPROACH
        return
    end
    if s.case == "C" and s.meet ~= nil and E.lineStart ~= nil and E.lineStart(self, s) then
        return -- elle va l'attendre dans sa ligne, côté goulotte
    end
    if s.case == "C" and s.routeGap >= E.APPROACH_LANE and (self.approachWaitedAt == nil or (g_time or 0) - self.approachWaitedAt > 5000) then
        pf:abort()
        self.approach = {phase = "wait", t0 = g_time or 0}
        self.state = E.STATE_APPROACH
        log(self, "%s vient vers moi (%.0f m, %.1f km/h, sa route passe a %.0f m) : pas de calcul vers son ancienne place, je l'attends", nameOf(self.combine), s.dist, s.speed, s.routeGap)
        return
    end
    pf.fpApproach = s.sameField
    pf.fpApproachT0 = g_time or 0
end

local baseSetUpE = E.setUp
function E:setUp(...)
    local r = baseSetUpE(self, ...)
    pcall(self.approachOnStart, self)
    return r
end

local baseUpdateE = E.update
function E:update(dt)
    local pf = self.vehicle.ad.pathFinderModule
    if self.state == E.STATE_APPROACH then
        if self.combine == nil or self.combine.components == nil or g_currentMission.nodeToObject[self.combine.components[1].node] == nil then
            self.approach = nil
            self:finished()
            return
        end
        if self.approach == nil then
            self:approachEnd(false)
            return
        end
        self:updateApproach(dt)
        if self.state ~= E.STATE_APPROACH and self.state ~= E.STATE_PATHPLANNING and self.state ~= E.STATE_DRIVING then
            self.state = E.STATE_APPROACH -- la marche commune a posé un état de l'autre tâche
        end
        return
    end
    if self.state == E.STATE_PATHPLANNING and pf.fpSharpStart ~= nil and pf:hasFinished() and self:approachApplies() then
        -- aucun trajet à cause d'un virage trop serré au départ : demi-tour cherché tout de suite
        pf.fpSharpStart = nil
        local ok, s = pcall(self.readSituation, self)
        if ok and s ~= nil and s.sameField and not s.coming and self:approachStartTurn(s, "virage trop serre au depart") then
            self.state = E.STATE_APPROACH
            return
        end
    end
    local t0 = pf.fpApproachT0
    local r = baseUpdateE(self, dt)
    if self.state == E.STATE_DRIVING and t0 ~= nil and pf.fpApproachT0 ~= nil then
        log(self, "trajet vers %s trouve en %d ms%s", nameOf(self.combine), (g_time or 0) - t0, pf.fpLongTried and " (trajet plus long essaye)" or "")
        pf.fpApproachT0 = nil
    end
    if pf.fpPipeStarts ~= self.approachSeenStart then
        pcall(self.approachOnStart, self)
    end
    return r
end

local baseGetI18nInfoE = E.getI18nInfo
function E:getI18nInfo()
    if self.state == E.STATE_APPROACH then
        local harvester = AbstractTask.getHarvesterI18n(self.combine)
        if self.approach ~= nil and self.approach.phase == "wait" then
            return "$l10n_AD_task_approach_wait; " .. harvester
        end
        return "$l10n_AD_task_approach_turn; " .. harvester
    end
    return baseGetI18nInfoE(self)
end

-- la place peut recevoir la benne : pas d'obstacle sur APPROACH_SLIDE_BOX m autour, et dans le champ de la machine
-- quand le réglage « limité au champ » est Strict
local function slidePlaceFree(x, z, field, strictField)
    local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
    local h = E.APPROACH_SLIDE_BOX
    ADTrackMap.scanHits = 0
    overlapBox(x, y + 1.5, z, 0, 0, 0, h, 1.2, h, "scanHit", ADTrackMap, AutoDrive.collisionMaskTerrain, true, true, true, true)
    if ADTrackMap.scanHits > 0 then
        return false, "obstacle"
    end
    if strictField then
        for _, o in ipairs({{0, 0}, {h, 0}, {-h, 0}, {0, h}, {0, -h}}) do
            if fieldIdAt(x + o[1], z + o[2]) ~= field then
                return false, "hors du champ"
            end
        end
    end
    return true
end

local baseToPipeApproach = PathFinderModule.startPathPlanningToPipe
function PathFinderModule:startPathPlanningToPipe(combine, ...)
    self.fpPipeStarts = (self.fpPipeStarts or 0) + 1
    self.fpSlideFor = combine
    local ok, r = pcall(baseToPipeApproach, self, combine, ...)
    self.fpSlideFor = nil
    if not ok then
        error(r, 0)
    end
    return r
end

local baseToApproach = PathFinderModule.startPathPlanningTo
function PathFinderModule:startPathPlanningTo(targetPoint, targetVector, ...)
    local c = self.fpSlideFor
    self.fpSlideFor = nil -- la première place demandée seulement (la place d'alignement)
    -- place derrière la machine (pas à côté de la goulotte) : jamais avancée, elle tomberait contre la machine
    local mode = self.vehicle.ad.modes ~= nil and self.vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local rear = mode == nil or mode.chasePosIndex == nil or mode.chasePosIndex == AutoDrive.CHASEPOS_REAR
    if c ~= nil and not rear and ADTrackMap ~= nil and targetPoint ~= nil and targetVector ~= nil and c.ad ~= nil and not c.ad.isChopper and c.components ~= nil then
        local ok, point = pcall(function()
            local speed = c.getLastSpeed ~= nil and c:getLastSpeed() or 0
            local mx, mz = poseOf(c)
            local field = fieldIdAt(mx, mz)
            if speed >= 1 or field == nil then
                return nil
            end
            local strictField = T.approachMode("restrictToField", self.vehicle) == "strict"
            local free, why = slidePlaceFree(targetPoint.x, targetPoint.z, field, strictField)
            if free then
                return nil
            end
            local l = math.sqrt(targetVector.x * targetVector.x + targetVector.z * targetVector.z)
            if l < 1e-6 then
                return nil
            end
            local ux, uz = targetVector.x / l, targetVector.z / l
            -- au plus jusqu'au point ajouté ensuite (demi-longueur de la machine derrière la goulotte)
            local train = AutoDrive.getTractorTrainLength(self.vehicle, true, false) * (2 * math.sin(math.pi / 8))
            local total = math.max((c.size ~= nil and c.size.length or 10) / 2 + train, PathFinderModule.PATHFINDER_TARGET_DISTANCE or 7)
            local max = total - (c.size ~= nil and c.size.length or 10) / 2
            local d = E.APPROACH_SLIDE_STEP
            while d <= max + 0.01 do
                local x, z = targetPoint.x + ux * d, targetPoint.z + uz * d
                if slidePlaceFree(x, z, field, strictField) then
                    print(string.format("[AD-Approche] %s: place d'alignement %.0f,%.0f derriere la goulotte de %s refusee (%s) : avancee de %.0f m vers la goulotte, en %.0f,%.0f (alignement plus court)",
                        self:getLogName(), targetPoint.x, targetPoint.z, nameOf(c), tostring(why), d, x, z))
                    return {x = x, y = targetPoint.y, z = z}
                end
                d = d + E.APPROACH_SLIDE_STEP
            end
            print(string.format("[AD-Approche] %s: place d'alignement %.0f,%.0f derriere la goulotte de %s refusee (%s), aucune place libre jusqu'a %.0f m plus pres : pas de place derriere la machine arretee",
                self:getLogName(), targetPoint.x, targetPoint.z, nameOf(c), tostring(why), max))
            return nil
        end)
        if ok and point ~= nil then
            targetPoint = point
        end
    end
    return baseToApproach(self, targetPoint, targetVector, ...)
end
-- [FP-FIN benne-approche-vidage]

-- [FP-DEBUT benne-route-machine-roule]
-- ============================================================================================================
-- Arracheuse qui roule pendant que la benne appelée vient vers elle (tâche « décharger la machine »).
-- Vu le 23/12 : la benne visait la place derrière la machine, là où la machine était au moment du calcul. La
-- machine venait vers elle : la benne l'a croisée, a roulé jusqu'à cette ancienne place (174 m), puis est revenue
-- (123 m) à la machine arrêtée au bout de son rang, à 27 m de là où la benne était au départ.
-- 1. Avant de partir : le rang à venir de la machine est lu dans son plan (points où l'outil est baissé). Machine
--    qui roule vers la benne, bout de son rang à moins de MEET_END_NEAR m de la benne : la benne l'attend (cas C) dans
--    sa ligne (bloc benne-attend-dans-la-ligne), sur place si aucune place n'y tient, jusqu'à ce que la machine
--    s'arrête, finisse son rang ou soit là ; machine derrière la benne (cas B) : son demi-tour d'abord. La place où elles se retrouveraient
--    est encore en culture au moment du calcul : aucun trajet n'y mène avant le passage de la machine.
-- 2. En route : la benne a croisé la machine, elle s'en éloigne et la fin de son trajet est à plus de MEET_STALE m
--    derrière la place derrière la machine : elle s'arrête et le trajet est recalculé d'où elle est (demi-tour
--    d'abord s'il le faut, comme à tout calcul). Trajet partiel compris : dans un champ en culture il l'est souvent.
-- Arracheuses seulement, tâche EmptyHarvesterTask seulement. Lignes [AD-Route].
-- ============================================================================================================
E.MEET_END_NEAR = 60  -- m : bout du rang de la machine à moins de ça de la benne : elle l'attend
E.MEET_CLOSER = 10    -- m : le bout du rang doit être plus près de la benne que la machine d'au moins ça
E.MEET_WAIT_MAX = 90  -- s de rang restant : au-delà la benne n'attend pas, elle part vers la machine
E.MEET_MIN_SPEED = 2  -- km/h : la machine roule (pour commencer à l'attendre)
E.MEET_ROW_MAX = 600  -- m de rang lus au plus
E.MEET_CHECK = 500    -- ms entre deux lectures en route
E.MEET_PASSED = 8     -- m : benne à plus de ça derrière le milieu de la machine : elles se sont croisées
E.MEET_STALE = 30     -- m : fin du trajet à plus de ça derrière la place derrière la machine
E.MEET_REST = 30      -- m de trajet restant au moins
E.MEET_HOLD = 1000    -- ms pendant lesquels ça doit rester vrai
E.MEET_MAX = 3        -- recalculs au plus par tâche

local function meetLog(task, text, ...)
    print(string.format("[AD-Route] %s: " .. text, tostring(task.vehicle:getName()), ...))
end

local function isRootMachine(c)
    return c ~= nil and ADRootHarvester ~= nil and ADRootHarvester.isRoot ~= nil and ADRootHarvester.isRoot(c) == true
end

-- rang à venir de la machine : ce qu'il lui reste à rouler jusqu'au bout du rang en cours (points de son plan tant
-- que l'outil y est baissé) et où sera son milieu à ce bout (le plan suit sa coupe, devant elle ; la coupe est
-- comptée au milieu du morceau en cours). nil hors d'un rang de notre plan
function E.meetRow(combine, mx, mz, mdx, mdz)
    local task = ADFpHarvestSignals ~= nil and ADFpHarvestSignals.taskOf ~= nil and ADFpHarvestSignals.taskOf(combine) or nil
    local down = task ~= nil and task.an ~= nil and task.an.down or nil
    if task == nil or task.wps == nil or down == nil or task.idx == nil or #task.wps < 2 then
        return nil
    end
    local k = math.max(2, math.min(task.idx, #task.wps))
    if not down[k - 1] then
        return nil -- manœuvre ou chemin : pas dans un rang
    end
    local first, prev = task.wps[k], task.wps[k - 1]
    local seg = MathUtil.vector2Length(first.x - prev.x, first.z - prev.z)
    local lead = math.max(0, (first.x - mx) * mdx + (first.z - mz) * mdz - seg / 2)
    local left, e = seg / 2, k
    while e < #task.wps and down[e] and left < E.MEET_ROW_MAX do
        left = left + MathUtil.vector2Length(task.wps[e + 1].x - task.wps[e].x, task.wps[e + 1].z - task.wps[e].z)
        e = e + 1
    end
    local last, before = task.wps[e], task.wps[e - 1]
    local ux, uz = last.x - before.x, last.z - before.z
    local ul = math.sqrt(ux * ux + uz * uz)
    if ul < 0.01 then
        ux, uz = mdx, mdz
    else
        ux, uz = ux / ul, uz / ul
    end
    return left, last.x - ux * lead, last.z - uz * lead, e, ux, uz
end

-- règle 1 : la machine roule vers la benne et finit son rang près d'elle
function E.meetRead(self, s)
    if s == nil or not s.sameField or s.speed <= 0 or not isRootMachine(self.combine) then
        return nil
    end
    local left, ex, ez, e, ux, uz = E.meetRow(self.combine, s.mx, s.mz, s.mdx, s.mdz)
    if left == nil then
        return nil
    end
    local m = {left = left, ex = ex, ez = ez, point = e, ux = ux, uz = uz}
    m.endDist = MathUtil.vector2Length(ex - s.x, ez - s.z)
    m.ahead = (s.x - s.mx) * s.mdx + (s.z - s.mz) * s.mdz
    m.seconds = left / (s.speed / 3.6)
    -- attente déjà commencée : elle dure tant que la machine roule dans ce rang (jusqu'à son arrêt ou son demi-tour)
    m.keep = left > 1 and m.endDist <= E.MEET_END_NEAR
    m.wait = m.keep and m.ahead > 0 and s.speed >= E.MEET_MIN_SPEED and m.endDist + E.MEET_CLOSER < s.dist and m.seconds <= E.MEET_WAIT_MAX
    return m
end

local baseSituationMeet = E.readSituation
function E:readSituation()
    local s = baseSituationMeet(self)
    local ok, m = pcall(E.meetRead, self, s)
    local waiting = self.approach ~= nil and self.approach.phase == "wait"
    -- machine derrière la benne : le demi-tour d'abord (elle attend ensuite, le nez vers la sortie), sauf s'il vient
    -- d'être cherché ici sans trouver de place
    if s ~= nil and s.case == "B" and not waiting then
        local failed = self.approachFailedAt ~= nil and (g_time or 0) - self.approachFailedAt < T.APPROACH_RETRY
            and MathUtil.vector2Length(s.x - self.approachFailedX, s.z - self.approachFailedZ) < 10
        if not failed then
            return s
        end
    end
    if ok and m ~= nil and (m.wait or (waiting and m.keep)) then
        s.meet = m
        s.onItsWay = true -- l'attente dure tant que c'est vrai
        if s.case ~= "C" then
            s.case, s.coming = "C", true
            s.why = string.format("la machine vient, bout de son rang (point %d) dans %.0f m et %.0f s, a %.0f m de moi", m.point, m.left, m.seconds, m.endDist)
        end
    end
    return s
end

-- règle 2 : la benne a croisé la machine et la fin de son trajet est loin derrière elle
function E.meetPassed(self)
    local v, c = self.vehicle, self.combine
    if self.state ~= E.STATE_DRIVING or not isRootMachine(c) or c.components == nil
        or v.ad.drivePathModule == nil or v.ad.drivePathModule.getWayPoints == nil then
        return nil
    end
    local points, index = v.ad.drivePathModule:getWayPoints()
    if points == nil or index == nil or #points < 2 then
        return nil
    end
    local x, z, dx, dz = poseOf(v)
    local mx, mz, mdx, mdz = poseOf(c)
    local along = (x - mx) * mdx + (z - mz) * mdz
    if along > -E.MEET_PASSED or dx * mdx + dz * mdz >= 0 then
        return nil -- pas encore croisée, ou la benne roule dans le sens de la machine
    end
    local last = points[#points]
    local back = (c.size ~= nil and c.size.length or 10) / 2 + (PathFinderModule.REAR_FALLBACK_GAP or 8) + AutoDrive.getTractorTrainLength(v, true, false) / 2
    local behind = -((last.x - mx) * mdx + (last.z - mz) * mdz) - back
    if behind < E.MEET_STALE then
        return nil
    end
    local rest, px, pz = 0, x, z
    for i = math.max(1, index), #points do
        rest = rest + MathUtil.vector2Length(points[i].x - px, points[i].z - pz)
        px, pz = points[i].x, points[i].z
    end
    if rest < E.MEET_REST then
        return nil
    end
    return {along = -along, behind = behind, rest = rest, x = last.x, z = last.z}
end

local baseUpdateMeet = E.update
function E:update(dt)
    if self.state == E.STATE_DRIVING and (self.fpMeetN or 0) < E.MEET_MAX then
        self.fpMeetCheck = (self.fpMeetCheck or 0) + dt
        if self.fpMeetCheck >= E.MEET_CHECK then
            self.fpMeetCheck = 0
            local ok, m = pcall(E.meetPassed, self)
            local now = g_time or 0
            if not ok or m == nil then
                self.fpMeetSince = nil
            elseif self.fpMeetSince == nil then
                self.fpMeetSince = now
            elseif now - self.fpMeetSince >= E.MEET_HOLD then
                self.fpMeetSince = nil
                self.fpMeetN = (self.fpMeetN or 0) + 1
                local c = self.combine
                meetLog(self, "%s croisee, elle est %.0f m derriere moi (%.1f km/h) : la fin de mon trajet (%.0f,%.0f) est %.0f m derriere la place derriere elle, encore %.0f m a rouler : je m'arrete ici et je recalcule (%d/%d)",
                    nameOf(c), m.along, c.getLastSpeed ~= nil and c:getLastSpeed() or 0, m.x, m.z, m.behind, m.rest, self.fpMeetN, E.MEET_MAX)
                local pf = self.vehicle.ad.pathFinderModule
                self.vehicle.ad.specialDrivingModule:stopVehicle()
                self.vehicle.ad.specialDrivingModule:update(dt)
                pf:reset()
                pf:startPathPlanningToPipe(c, false)
                E.allowPartial(self.vehicle)
                self.routeIsPartial = false
                self.state = E.STATE_PATHPLANNING
            end
        end
    elseif self.state ~= E.STATE_DRIVING then
        self.fpMeetSince, self.fpMeetCheck = nil, nil
    end
    return baseUpdateMeet(self, dt)
end
-- [FP-FIN benne-route-machine-roule]

-- [FP-DEBUT benne-attend-dans-la-ligne]
-- ============================================================================================================
-- Où la benne attend une arracheuse qui vient finir son rang près d'elle (cas C, bout du rang connu).
-- Vu le 23/12 à 22h16 : elle attendait 53 s là où son demi-tour finissait, en travers, de l'autre côté du rang. La
-- machine arrêtée au bout, il lui restait 148 m de détour et 48 s de route pour venir sous le bras.
-- 1. La place de vidage est connue d'avance : celle de maintenant, reportée au bout du rang (E.meetRow). La benne va
--    l'attendre LINE_BACK m derrière cette place, tournée dans le sens de la machine, LINE_SIDE m plus au large : le
--    bras passe à côté d'elle. Place libre sur toute la longueur de l'ensemble (carte du champ, réglages du joueur).
-- 2. Le trajet vers la place est le calcul habituel. Il ne coupe la ligne de la machine que si l'ensemble a fini de
--    passer LINE_MARGIN s avant elle ; relu en route : benne en retard, elle s'arrête avant la ligne et l'attend là.
-- 3. Machine arrêtée : la benne avance droit jusque sous le bras (petit décalage puis LINE_FLAT m droits), sans calcul.
-- Aucune place, aucun trajet, ou croisement trop juste : elle attend où elle est, comme avant. Lignes [AD-Route].
-- ============================================================================================================
E.LINE_BACK = {32, 38, 26, 44} -- m derrière la place de vidage (le tracteur)
E.LINE_SIDE = {3, 4, 5, 2.5}   -- m plus au large que la place de vidage : la machine passe à plus de 1,5 m d'elle, bras compris
E.LINE_GAP = 0.8               -- m gardés au moins entre le bout du bras et le flanc de la benne
E.LINE_FREE = 0.4              -- m libres autour de l'ensemble à sa place
E.LINE_PLAN_MAX = 10000        -- ms de calcul au plus, toutes places comprises
E.LINE_SPEED = 2.5             -- m/s : vitesse moyenne de la benne comptée pour croiser la machine
E.LINE_START = 3               -- s : démarrage de la benne
E.LINE_MARGIN = 8              -- s entre la fin du passage de la benne et l'arrivée de la machine
E.LINE_MARGIN_ROLL = 2         -- s : la même, relue en route (benne ralentie)
E.LINE_ENTERED = 4             -- m avant que le nez soit dans la ligne de la machine : trop court pour s'arrêter, elle finit de passer
E.LINE_CLEAR = 0.5             -- m gardés au moins entre un coin du tracteur en virage et la machine ou son bras
E.LINE_STOPPED = 1500          -- ms sans bouger : la machine est arrêtée
E.LINE_GONE = 3000             -- ms hors de son rang en roulant : elle ne s'arrête pas ici
E.LINE_WAIT_MAX = 150000       -- ms d'attente au plus
E.LINE_STUCK = 20000           -- ms sans bouger en route : nouveau calcul
E.LINE_FLAT = 8                -- m droits avant la place de vidage
E.LINE_AHEAD = 20              -- m : place de vidage au moins à ça devant la benne
E.LINE_RADIUS = 12             -- m : décalage jamais plus serré
E.LINE_AXIS = 15               -- degrés entre la benne et la machine au plus
E.LINE_TRIES = 2               -- venues dans la ligne au plus par tâche
E.LINE_END = 6                 -- m entre la fin du trajet et la place au plus (le calcul peut se rabattre derrière la machine)

local function unloadMode(task)
    local mode = task.vehicle.ad.modes ~= nil and task.vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
    return mode ~= nil and mode.combine == task.combine and mode or nil
end

local function groundY(x, z)
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 1, z)
end

-- largeur, avant et arrière de l'ensemble depuis le milieu du tracteur, en ligne droite
function E.lineSize(vehicle)
    local half = (vehicle.size ~= nil and vehicle.size.width or 3) / 2
    for _, unit in ipairs(AutoDrive.getAllUnits(vehicle) or {}) do
        if unit.size ~= nil and unit.size.width ~= nil then
            half = math.max(half, unit.size.width / 2)
        end
    end
    local front = (vehicle.size ~= nil and vehicle.size.length or 6) / 2
    return half, front, math.max(front, AutoDrive.getTractorTrainLength(vehicle, true, false) - front)
end

-- carte du champ pour contrôler une place ou une bande ; « Moyen » y est respecté comme « Strict »
function E.lineMap(self, field)
    return {cells = {}, obstacles = {}, read = 0, field = field, scan = field ~= nil and ADTrackMap ~= nil and ADTrackMap.scans[field] or nil,
        allowCrop = T.approachMode("avoidFruit", self.vehicle) == "off", allowOff = T.approachMode("restrictToField", self.vehicle) == "off"}
end

-- bande de demi-largeur half le long de (ux, uz), de from à to m ; faux, raison, endroit
function E.lineFree(self, a, x, z, ux, uz, half, from, to)
    local along = from
    while true do
        local d = math.min(along, to)
        for _, side in ipairs({-half, 0, half}) do
            local px, pz = x + ux * d + uz * side, z + uz * d - ux * side
            local free, why = self:approachCellFree(a, px, pz)
            if not free and why == "culture" and PathFinderModule.getMapCropAt(px, pz) == 0 and fieldIdAt(px, pz) == a.field then
                free = true -- récoltée depuis le dernier passage de la carte
            end
            if not free then
                return false, why, px, pz
            end
        end
        if along >= to then
            return true
        end
        along = along + 1
    end
end

-- places d'attente libres : une par écart (LINE_SIDE), la première de LINE_BACK qui tient
function E.linePlaces(self, s)
    local m, mode = s.meet, unloadMode(self)
    if mode == nil or mode.getPipeChaseWayPoint == nil or ADTrackMap == nil then
        return nil, "pas de place de vidage connue"
    end
    local p = mode:getPipeChaseWayPoint(0, mode:getDynamicSideChaseOffsetZ_fromDischargeNode(true))
    local rx, rz = p.x - s.mx, p.z - s.mz
    local along, left = rx * s.mdx + rz * s.mdz, rx * s.mdz - rz * s.mdx
    local side, across = left >= 0 and 1 or -1, math.abs(left)
    if across < ADRootHarvester.READ_MIN_X then
        return nil, "bras dans l'axe de la machine"
    end
    local half, front, rear = E.lineSize(self.vehicle)
    local lane = ADRootLane ~= nil and ADRootLane.lane ~= nil and ADRootLane.lane(mode) or nil
    local tip = lane ~= nil and lane.tip or across - half + 0.1
    local a = E.lineMap(self, s.machineField)
    local places, refused = {}, nil
    for _, wide in ipairs(E.LINE_SIDE) do
        local extra = math.max(wide, tip + E.LINE_GAP + half - across)
        for _, back in ipairs(E.LINE_BACK) do
            local d, o = along - back, side * (across + extra)
            local x, z = m.ex + m.ux * d + m.uz * o, m.ez + m.uz * d - m.ux * o
            local free, why, wx, wz = E.lineFree(self, a, x, z, m.ux, m.uz, half + E.LINE_FREE, -rear, front)
            if free then
                places[#places + 1] = {x = x, z = z, back = back, extra = extra}
                break
            end
            refused = refused or string.format("%s vers %.0f,%.0f", tostring(why), wx, wz)
        end
    end
    if #places == 0 then
        return nil, refused or "aucune place"
    end
    return places, nil, {side = side, across = across, along = along, tip = tip, half = half, rear = rear, front = front}
end

-- le trajet, à partir du point first, coupe-t-il la ligne de la machine, bras compris ? Les quatre coins du tracteur sont
-- regardés dans le sens où il roule : son nez dépasse en entrant de travers dans la ligne. nil : non, ou au moins margin s
-- avant elle ; sinon la raison et à combien de m
function E.lineCrossing(self, points, g, first, margin)
    local c = self.combine
    local mx, mz, mdx, mdz = poseOf(c)
    local left, ex, ez, _, ux, uz = E.meetRow(c, mx, mz, mdx, mdz)
    if left == nil then
        ex, ez, ux, uz = mx, mz, mdx, mdz -- plus dans son rang : sa place de maintenant
    end
    local halfLength = (c.size ~= nil and c.size.length or 14) / 2 + 2
    local halfWidth = (c.size ~= nil and c.size.width or 3.5) / 2 + E.LINE_CLEAR
    local at = (mx - ex) * ux + (mz - ez) * uz
    local speed = math.max(g.pace or 5, c.getLastSpeed ~= nil and c:getLastSpeed() or 0) / 3.6 * 1.15
    local x, z = poseOf(self.vehicle)
    local driven, least = 0, nil
    for n = first, #points do
        local p = points[n]
        local length = MathUtil.vector2Length(p.x - x, p.z - z)
        local steps = length > 0.01 and math.ceil(length) or 0
        local dx, dz = (p.x - x) / math.max(length, 0.01), (p.z - z) / math.max(length, 0.01)
        for i = 1, steps do
            local px, pz = x + (p.x - x) * i / steps, z + (p.z - z) * i / steps
            local inside, along = false, math.huge
            for _, corner in ipairs({{g.front, -g.half}, {g.front, g.half}, {-g.front, -g.half}, {-g.front, g.half}, {0, 0}}) do
                local cx, cz = px + dx * corner[1] + dz * corner[2] - ex, pz + dz * corner[1] - dx * corner[2] - ez
                local far, out = cx * ux + cz * uz, (cx * uz - cz * ux) * g.side -- m le long du rang ; m du côté du bras
                if out > -halfWidth and out < g.tip + E.LINE_CLEAR and far > at - halfLength - 2 and far < halfLength + 1 then
                    inside, along = true, math.min(along, far)
                end
            end
            if inside then
                local mine = E.LINE_START + (driven + length * i / steps + g.front + g.rear) / E.LINE_SPEED
                local its = left ~= nil and (along - halfLength - at) / speed or 0
                if its < mine + margin then
                    return string.format("il coupe sa ligne vers %.0f,%.0f : passage fini dans %.0f s, elle y est dans %.0f s", px, pz, mine, math.max(0, its)), driven + length * i / steps
                end
                least = math.min(least or math.huge, its - mine)
            end
        end
        driven, x, z = driven + length, p.x, p.z
    end
    return nil, driven, least
end

function E.linePlan(self)
    local a = self.approach
    a.next = a.next + 1
    local p = a.places[a.next]
    if p == nil then
        return false
    end
    local pf = self.vehicle.ad.pathFinderModule
    pf:reset()
    pf:startPathPlanningTo({x = p.x, y = groundY(p.x, p.z), z = p.z}, {x = a.ux, z = a.uz})
    pf.goingToPipe, pf.pipeCombine, pf.fruitToCheck = true, self.combine, a.fruit
    pf.fpApproach, pf.fpApproachT0, pf.allowPartialPath = true, nil, false
    return true
end

-- vrai : la benne va attendre la machine dans sa ligne (état APPROACH)
function E.lineStart(self, s)
    if (self.fpLineN or 0) >= E.LINE_TRIES then
        return false
    end
    self.fpLineN = (self.fpLineN or 0) + 1
    local ok, places, why, g = pcall(E.linePlaces, self, s)
    if not ok then
        places, why = nil, tostring(places)
    end
    if places == nil then
        meetLog(self, "aucune place pour attendre %s dans sa ligne, au bout de son rang (point %d, %.0f,%.0f) : %s", nameOf(self.combine), s.meet.point, s.meet.ex, s.meet.ez, tostring(why))
        return false
    end
    local pf = self.vehicle.ad.pathFinderModule
    local fruit = pf.fruitToCheck
    pf:abort()
    self.approach = {line = true, phase = "plan", t0 = g_time or 0, places = places, next = 0, g = g, ux = s.meet.ux, uz = s.meet.uz, fruit = fruit, gap = s.routeGap}
    self.state = E.STATE_APPROACH
    local p = places[1]
    meetLog(self, "%s vient (%.0f m, %.1f km/h), bout de son rang (point %d) en %.0f,%.0f dans %.0f s : je vais l'attendre dans sa ligne en %.0f,%.0f, dans son sens, %.0f m derriere la place de vidage et %.1f m plus au large (%d place(s) libre(s))",
        nameOf(self.combine), s.dist, s.speed, s.meet.point, s.meet.ex, s.meet.ez, s.meet.seconds, p.x, p.z, p.back, p.extra, #places)
    E.linePlan(self)
    return true
end

-- pas de place ou pas de trajet : elle attend où elle est, comme avant ; dans la voie de la machine, calcul habituel
function E.lineGiveUp(self, why)
    local a = self.approach
    self.fpLineN = E.LINE_TRIES
    self.vehicle.ad.pathFinderModule:abort()
    meetLog(self, "pas d'attente dans la ligne de %s (%s) : %s", nameOf(self.combine), why, a.gap >= E.APPROACH_LANE and "je l'attends ici" or "calcul habituel")
    if a.gap >= E.APPROACH_LANE then
        self.approach = {phase = "wait", t0 = g_time or 0}
    else
        self.approachWaitedAt = g_time or 0
        self:approachEnd(false)
        self.approachFailedAt = nil
    end
end

-- machine arrêtée : tout droit jusque sous le bras ; nil et la raison si ça ne tient pas
function E.lineDock(self)
    local v, c, mode = self.vehicle, self.combine, unloadMode(self)
    if mode == nil then
        return nil, "machine changee"
    end
    local place, index = mode:getPipeChasePosition(true)
    if place == nil or index == AutoDrive.CHASEPOS_REAR then
        return nil, "pas de place sous le bras"
    end
    local x, z, dx, dz = poseOf(v)
    local mx, mz, ux, uz = poseOf(c)
    return E.lineCurve(self, place, ux, uz, x, z, dx, dz, fieldIdAt(mx, mz))
end

-- la courbe de (x, z), cap (dx, dz), jusqu'à la place de vidage, machine dans le sens (ux, uz) ; nil et la raison sinon.
-- early : machine pas encore là, la ligne droite de la fin n'est pas contrôlée (la même d'où que la benne vienne)
function E.lineCurve(self, place, ux, uz, x, z, dx, dz, field, early)
    local cos, sin = dx * ux + dz * uz, dx * uz - dz * ux
    if cos < math.cos(math.rad(E.LINE_AXIS)) then
        return nil, string.format("benne de travers de %.0f deg", math.deg(math.acos(math.max(-1, math.min(1, cos)))))
    end
    local rest = (place.x - x) * ux + (place.z - z) * uz
    if rest < E.LINE_AHEAD then
        return nil, string.format("place de vidage a %.0f m devant moi, il faut %.0f m", rest, E.LINE_AHEAD)
    end
    local gap, slope = (x - place.x) * uz - (z - place.z) * ux, sin / cos -- écart à la voie, + = à gauche
    local length = rest - E.LINE_FLAT
    -- décalage sans à-coup : même place et même cap au départ, dans l'axe à l'arrivée
    local function shift(t)
        if t >= 1 then
            return 0
        end
        return gap * (1 - t ^ 3 * (10 - 15 * t + 6 * t * t)) + slope * length * (t - t ^ 3 * (6 - 8 * t + 3 * t * t))
    end
    local bend = 0
    for i = 0, 20 do
        local t = i / 20
        bend = math.max(bend, math.abs(gap * (-60 * t + 180 * t ^ 2 - 120 * t ^ 3) + slope * length * (-36 * t + 96 * t ^ 2 - 60 * t ^ 3)) / (length * length))
    end
    if bend > 1 / E.LINE_RADIUS then
        return nil, string.format("%.1f m a gagner vers la machine en %.0f m : virage de %.0f m de rayon", math.abs(gap), length, 1 / bend)
    end
    local half, front = E.lineSize(self.vehicle)
    local a = E.lineMap(self, field)
    if PathFinderModule.forgetMapAround ~= nil then
        PathFinderModule.forgetMapAround((x + place.x) / 2, (z + place.z) / 2, rest / 2 + 5) -- la machine vient d'y passer
    end
    local points, count = {}, math.max(2, math.ceil(rest / 1.5))
    for i = 1, count do
        local d = rest * i / count
        local o = shift(d / length)
        local px, pz = place.x - ux * (rest - d) + uz * o, place.z - uz * (rest - d) - ux * o
        points[i] = {x = px, y = groundY(px, pz), z = pz}
        local free, why, wx, wz = E.lineFree(self, a, px, pz, ux, uz, half, 0, i == count and front or 0)
        if not free and not (early and d > length) then
            return nil, string.format("%s vers %.0f,%.0f", tostring(why), wx, wz)
        end
    end
    points[count] = place
    return points, nil, rest, gap
end

function E.updateLine(self, dt)
    local a, v = self.approach, self.vehicle
    local sdm, pf, now = v.ad.specialDrivingModule, v.ad.pathFinderModule, g_time or 0
    if a.phase == "plan" then
        sdm:stopVehicle()
        sdm:update(dt)
        if not pf:hasFinished() then
            if now - a.t0 > E.LINE_PLAN_MAX then
                E.lineGiveUp(self, "calcul du trajet trop long")
                return
            end
            pf:update(dt)
            return
        end
        local path, p, why = pf:getPath(), a.places[a.next], nil
        if p == nil then
            why = "plus de place"
        elseif path == nil or #path == 0 or pf.partialPath or MathUtil.vector2Length(path[#path].x - p.x, path[#path].z - p.z) > E.LINE_END then
            why = "aucun trajet"
        else
            local cross, length, least = E.lineCrossing(self, path, a.g, 1, E.LINE_MARGIN)
            if cross == nil or a.back then
                if cross ~= nil then
                    length = 0 -- la longueur entière, pas jusqu'au croisement
                    for i = 2, #path do
                        length = length + MathUtil.vector2Length(path[i].x - path[i - 1].x, path[i].z - path[i - 1].z)
                    end
                end
                v.ad.drivePathModule:setWayPoints(path)
                a.phase, a.t1, a.still, a.place = "drive", now, 0, p
                meetLog(self, "trajet de %.0f m vers ma place dans la ligne (%.0f,%.0f), trouve en %d ms%s", length, p.x, p.z, now - a.t0,
                    cross ~= nil and string.format(" ; %s, elle m'attendra s'il le faut", cross)
                    or least ~= nil and string.format(" ; je passe devant %s %.0f s avant elle", nameOf(self.combine), least) or "")
                return
            end
            why = cross
        end
        a.why = why
        if p ~= nil then
            meetLog(self, "place %.0f,%.0f dans la ligne laissee : %s", p.x, p.z, why)
        end
        if not E.linePlan(self) then
            E.lineGiveUp(self, why)
        end
        return
    end
    if a.phase == "drive" then
        if not v.ad.drivePathModule:isTargetReached() then
            a.still = (v.lastSpeedReal or 0) <= 0.0002 and a.still + dt or 0
            if a.still > E.LINE_STUCK then
                meetLog(self, "arretee depuis %.0f s en allant dans la ligne de %s : nouveau calcul", a.still / 1000, nameOf(self.combine))
                self:approachEnd(false)
                self.approachFailedAt = nil
                return
            end
            a.check = (a.check or 0) + dt
            if a.check >= E.MEET_CHECK then
                a.check = 0
                local points, index = v.ad.drivePathModule:getWayPoints()
                local why, distance = nil, nil
                if points ~= nil and index ~= nil and E.meetRow(self.combine, poseOf(self.combine)) ~= nil then
                    why, distance = E.lineCrossing(self, points, a.g, math.max(1, index), E.LINE_MARGIN_ROLL)
                end
                if a.back then
                    E.backPause(self, why)
                elseif why ~= nil and distance > E.LINE_ENTERED then
                    a.gap = math.huge -- elle s'arrête avant sa ligne
                    E.lineGiveUp(self, "en retard : " .. why)
                    return
                end
            end
            v.ad.drivePathModule:update(dt)
            return
        end
        a.phase, a.t2 = "line", now
        local x, z, dx, dz = poseOf(v)
        meetLog(self, "dans la ligne de %s en %.0f,%.0f apres %.0f s, a %.0f deg de son sens : j'attends qu'elle s'arrete", nameOf(self.combine), x, z, (now - a.t1) / 1000,
            math.abs(signedAngle(a.ux, a.uz, dx, dz)))
    end
    sdm:stopVehicle()
    sdm:update(dt)
    local c = self.combine
    local rolling = (c.getLastSpeed ~= nil and c:getLastSpeed() or 0) > 0.5
    a.stopped = rolling and 0 or (a.stopped or 0) + dt
    a.gone = rolling and E.meetRow(c, poseOf(c)) == nil and (a.gone or 0) + dt or 0
    local why = nil
    if a.stopped >= E.LINE_STOPPED then
        local ok, points, reason, rest, gap = pcall(E.lineDock, self)
        if ok and points ~= nil then
            meetLog(self, "%s arretee : j'avance tout droit sous le bras, %.0f m, %.1f m a gagner vers elle (attente de %.0f s dans la ligne)", nameOf(c), rest, math.abs(gap), (now - a.t2) / 1000)
            pf:abort()
            self.approach, self.approachWaitedAt = nil, now
            self.wayPoints, self.routeIsPartial = points, false
            v.ad.drivePathModule:setWayPoints(points)
            self.state = E.STATE_DRIVING
            return
        end
        why = "arretee, mais pas tout droit : " .. tostring(ok and reason or points)
        if E.standAgain(self, why) then
            return
        end
    elseif a.gone >= E.LINE_GONE then
        why = "elle a quitte son rang sans s'arreter"
    elseif now - a.t2 > (a.waitMax or E.LINE_WAIT_MAX) then
        why = "attente trop longue"
    end
    if why ~= nil then
        meetLog(self, "fin de l'attente de %s dans la ligne apres %.0f s (%s), trajet calcule", nameOf(c), (now - a.t2) / 1000, why)
        self.approachWaitedAt = now
        self:approachEnd(false)
        self.approachFailedAt = nil
    end
end

local baseUpdateApproachLine = E.updateApproach
function E:updateApproach(dt)
    if self.approach ~= nil and self.approach.line then
        E.updateLine(self, dt)
        return
    end
    return baseUpdateApproachLine(self, dt)
end

local baseGetI18nInfoLine = E.getI18nInfo
function E:getI18nInfo()
    if self.state == E.STATE_APPROACH and self.approach ~= nil and self.approach.line then
        return (self.approach.phase == "line" and "$l10n_AD_task_approach_line_wait; " or "$l10n_AD_task_approach_line_go; ") .. AbstractTask.getHarvesterI18n(self.combine)
    end
    return baseGetI18nInfoLine(self)
end
-- [FP-FIN benne-attend-dans-la-ligne]

-- [FP-DEBUT benne-recul-bout-de-rang]
-- ============================================================================================================
-- Vidage fini, machine à l'arrêt au bout de son rang : la benne recule de ROW_END_BACK m tout droit et libère la place
-- du demi-tour, puis la tâche se termine tout de suite (la suite, sortie du champ ou attente, est calculée de là).
-- Vu le 23/12 de 22:18:45 à 22:19:31 : la benne vide la machine puis reste 21 s à côté d'elle, calcule sa sortie depuis
-- cette place, et la machine attend 37 s avant de tourner.
-- Arracheuse et moissonneuse conduites par notre plan, vidage à l'arrêt (EmptyHarvesterTask) ou benne venue en suivant
-- (FollowCombineTask). Le bras se lève avant que la benne bouge (RootHarvesterLane.lua). Rien derrière : arrière du
-- train dans le champ (Strict), hors de la culture (Strict), et capteur arrière pendant tout le recul.
-- ============================================================================================================
E.ROW_END_BACK = 15        -- m de recul
E.ROW_END_NEAR = 10        -- m de rang restant au plus : la machine est au bout
E.ROW_END_AFTER = 40       -- m de manœuvre après le rang fini : encore au bout
E.ROW_END_EMPTY = 5        -- % : trémie vidée, benne pas pleine venue en suivant
E.ROW_END_LEAST = 4        -- m libres derrière au moins, sinon la suite habituelle
E.ROW_END_SPEED = 10       -- km/h
E.ROW_END_ROLL = 3         -- km/h : machine arrêtée ou presque
E.ROW_END_SIDE = 30        -- m : la benne est bien à côté de la machine
E.ROW_END_BLOCKED = 5000   -- ms devant un obstacle : elle s'arrête là
E.ROW_END_MAX = 30000      -- ms de recul au plus

-- machine de notre plan au bout d'un rang : fin du rang en cours toute proche, ou rang tout juste fini
function E.atRowEnd(combine)
    if ADRootHarvester == nil or ADRootHarvester.isEmptiedAtStop == nil or not ADRootHarvester.isEmptiedAtStop(combine) then
        return false
    end
    local task = ADFpHarvestSignals ~= nil and ADFpHarvestSignals.taskOf ~= nil and ADFpHarvestSignals.taskOf(combine) or nil
    local down = task ~= nil and task.an ~= nil and task.an.down or nil
    if task == nil or down == nil or task.wps == nil or task.idx == nil or #task.wps < 2 then
        return false
    end
    if (combine.getLastSpeed ~= nil and combine:getLastSpeed() or 0) > E.ROW_END_ROLL then
        return false
    end
    local left = E.meetRow(combine, poseOf(combine))
    if left ~= nil then
        return left <= E.ROW_END_NEAR
    end
    local k, length = math.max(2, math.min(task.idx, #task.wps)), 0
    while k > 2 and not down[k - 1] and length <= E.ROW_END_AFTER do
        length = length + MathUtil.vector2Length(task.wps[k].x - task.wps[k - 1].x, task.wps[k].z - task.wps[k - 1].z)
        k = k - 1
    end
    return down[k - 1] == true and length <= E.ROW_END_AFTER
end

-- place libre derrière le dernier élément, dans son axe : m (most, sinon ROW_END_BACK, au plus), et ce qui limite
function E.rowEndRoom(vehicle, last, lx, lz, dx, dz, most)
    most = most or E.ROW_END_BACK -- [FP benne-libere-manoeuvre]
    local strictField = T.approachMode("restrictToField", vehicle) == "strict"
    local strictCrop = T.approachMode("avoidFruit", vehicle) == "strict"
    local half = (last.size ~= nil and last.size.width or 2.8) / 2
    local rear = (last.size ~= nil and last.size.length or 8) / 2
    if PathFinderModule.forgetMapAround ~= nil then
        local middle = rear + most / 2
        PathFinderModule.forgetMapAround(lx - dx * middle, lz - dz * middle, middle) -- récoltée tout juste
    end
    for d = 1, most do
        for _, side in ipairs({-half, 0, half}) do
            local x, z = lx - dx * (rear + d) + dz * side, lz - dz * (rear + d) - dx * side
            if strictField and not AutoDrive.checkIsOnField(x, 0, z) then
                return d - 1, "bord du champ"
            end
            if strictCrop and PathFinderModule.getMapCropAt(x, z) ~= 0 then
                return d - 1, "culture"
            end
        end
    end
    return most
end

-- vrai : le recul commence (état de recul de la tâche)
function E.rowEndStart(task, state)
    local v, c = task.vehicle, task.combine
    if c == nil or c.components == nil or c.ad == nil or c.ad.isChopper or AutoDrive:getIsCPCombineInPocket(c)
        or AutoDrive.getDistanceBetween(v, c) > E.ROW_END_SIDE or not E.atRowEnd(c) then
        return false
    end
    local last, lx, ly, lz, dx, dz = T.getClearBackRear({vehicle = v, getTrainUnits = T.getTrainUnits})
    local room, why = E.rowEndRoom(v, last, lx, lz, dx, dz)
    if room < E.ROW_END_LEAST then
        meetLog(task, "vidage fini au bout du rang de %s : pas la place de reculer (%s a %d m derriere la remorque)", nameOf(c), tostring(why), room)
        return false
    end
    local x, y, z = getWorldTranslation(v.components[1].node)
    task.fpRowEnd = {x = x, z = z, t = g_time or 0, room = room, blocked = 0, ms = 0, target = {x = lx - dx * 100, y = ly, z = lz - dz * 100}}
    task.reverseStartLocation = {x = x, y = y, z = z}
    task.state = state
    meetLog(task, "vidage fini au bout du rang de %s : je recule de %d m tout droit pour liberer son demi-tour%s, la suite est calculee apres", nameOf(c), room,
        why ~= nil and string.format(" (%s plus loin)", why) or "")
    return true
end

-- le même, une erreur est écrite au journal et la suite habituelle continue
local function rowEndTry(task, state)
    local ok, started = pcall(E.rowEndStart, task, state)
    if not ok then
        meetLog(task, "recul au bout du rang pas fait : %s", tostring(started))
    end
    return ok and started
end

-- vrai : recul fini
function E.rowEndUpdate(task, dt)
    local v, r = task.vehicle, task.fpRowEnd
    local sdm = v.ad.specialDrivingModule
    local x, _, z = getWorldTranslation(v.components[1].node)
    local moved = MathUtil.vector2Length(x - r.x, z - r.z)
    r.ms = r.ms + dt
    r.blocked = v.ad.collisionDetectionModule:checkReverseCollision() and r.blocked + dt or 0
    local why = nil
    if moved >= r.room then
        why = "place liberee"
    elseif r.blocked > E.ROW_END_BLOCKED then
        why = "obstacle derriere"
    elseif r.ms > E.ROW_END_MAX then
        why = "trop long"
    end
    if why ~= nil then
        meetLog(task, "recule de %.1f m en %.0f s (%s) : la suite est calculee d'ici", moved, ((g_time or 0) - r.t) / 1000, why)
        sdm:stopVehicle()
        sdm:update(dt)
        return true
    end
    sdm.motorShouldNotBeStopped = false
    sdm.reverseTarget = r.target
    sdm:driveReverse(dt, E.ROW_END_SPEED, 1, v.ad.trailerModule:canBeHandledInReverse())
    return false
end

local baseUpdateRowEnd = E.update
function E:update(dt)
    if self.fpRowEnd ~= nil then
        if self.state == E.STATE_REVERSING then
            if E.rowEndUpdate(self, dt) then
                self.fpRowEnd = nil
                self:finished()
            end
            return
        end
        self.fpRowEnd = nil
    end
    if self.state == E.STATE_UNLOADING_FINISHED then
        if rowEndTry(self, E.STATE_REVERSING) then
            return
        end
    end
    return baseUpdateRowEnd(self, dt)
end

if FollowCombineTask ~= nil then
    local F = FollowCombineTask
    local baseUpdateRowEndF = F.update
    function F:update(dt)
        if self.fpRowEnd ~= nil then
            if self.state == F.STATE_REVERSING then
                if E.rowEndUpdate(self, dt) then
                    self.fpRowEnd = nil
                    self.state = F.STATE_FINISHED
                end
                return
            end
            self.fpRowEnd = nil
        end
        local before, held = self.state, self.pipeHold ~= nil
        local r = baseUpdateRowEndF(self, dt)
        -- benne pleine, ou trémie vidée et benne pas pleine : elle resterait à côté de la machine qui veut tourner
        local full = before == F.STATE_CHASING and self.state == F.STATE_WAIT_BEFORE_FINISH
        local emptied = held and self.pipeHold == nil and self.state == F.STATE_CHASING and not self.filled and (self.combineFillPercent or 100) <= E.ROW_END_EMPTY
        if full or emptied then
            rowEndTry(self, F.STATE_REVERSING)
        end
        return r
    end
end
-- [FP-FIN benne-recul-bout-de-rang]

-- [FP-DEBUT benne-machine-repartie]
-- ============================================================================================================
-- Arracheuse arrêtée au calcul du trajet, qui repart vers la benne pendant que celle-ci est en route.
-- Vu le 24/12 à 10h37 : trajet calculé vers la machine arrêtée ; 6 s plus tard elle repart dans son rang, la benne
-- garde son trajet le long de la culture, la croise de face du côté du bras, s'arrête à 0,34 m d'elle, puis recule
-- devant elle. L'attente (blocs benne-route-machine-roule et benne-attend-dans-la-ligne) n'est lue qu'au calcul.
-- En route, toutes les MEET_CHECK ms : la machine a bougé de BACK_MOVED m depuis le calcul, elle roule dans son rang, la
-- benne est devant elle et ne va pas dans son sens, et la suite du trajet passe dans sa ligne ou sous son bras quand
-- elle y sera : la benne s'arrête, puis
-- 1. elle va l'attendre dans sa ligne, au bout du rang, dans son sens (E.lineStart), même si ce bout est loin d'elle.
--    Pas le temps de finir de tourner devant elle : la machine s'arrête (AutoDrive:holdCPCombine, comme au vidage)
--    seulement tant que le passage de la benne et le sien se gênent, puis elle repart ;
-- 2. aucune place ou aucun trajet dans la ligne : la machine l'attend et la benne vient à elle arrêtée.
-- BACK_HOLD_MAX ms d'arrêt au plus à chaque fois. Arracheuses conduites par notre plan, tâche EmptyHarvesterTask
-- seulement. Lignes [AD-Route].
-- ============================================================================================================
E.BACK_MOVED = 3         -- m parcourus par la machine depuis le calcul
E.BACK_FACING = 45       -- degrés : moins que ça entre les deux caps = la benne roule dans son sens
E.BACK_MAX = 3           -- arrêts de ce genre au plus par tâche
E.BACK_HALT_MAX = 8000   -- ms pour s'arrêter au plus
E.BACK_PACE = 9          -- km/h : allure de la machine comptée au moins (elle vient de repartir, elle accélère)
E.BACK_WAIT = 1.5        -- fois la durée du rang restant, plus 30 s : attente dans la ligne au plus
E.BACK_START = 5000      -- ms pour redémarrer après l'arrêt demandé
E.BACK_HOLD_MAX = 120000 -- ms d'arrêt de la machine demandés au plus
E.BACK_NO_WAY = 30000    -- ms de calcul au plus, machine arrêtée pour la benne : sans trajet elle repart
E.BACK_STILL = 1000      -- ms sans bouger : la machine est arrêtée pour de bon, sa place de vidage est lue sous le bras

-- côté du bras (1 = à gauche de la machine), bout du bras et gabarit de la benne
function E.backSides(self, mx, mz, mdx, mdz)
    local mode = unloadMode(self)
    if mode == nil or mode.getPipeChaseWayPoint == nil then
        return nil
    end
    local p = mode:getPipeChaseWayPoint(0, mode:getDynamicSideChaseOffsetZ_fromDischargeNode(true))
    local left = (p.x - mx) * mdz - (p.z - mz) * mdx
    local half, front, rear = E.lineSize(self.vehicle)
    local lane = ADRootLane ~= nil and ADRootLane.lane ~= nil and ADRootLane.lane(mode) or nil
    return {side = left >= 0 and 1 or -1, tip = lane ~= nil and lane.tip or math.abs(left) - half + 0.1, half = half, front = front, rear = rear}
end

-- la machine est repartie vers la benne et la suite du trajet la croise : ce qu'il faut écrire au journal ; nil sinon
function E.backRead(self)
    local v, c, aim = self.vehicle, self.combine, self.fpBackAim
    if self.state ~= E.STATE_DRIVING or aim == nil or (self.fpBackN or 0) >= E.BACK_MAX or not isRootMachine(c) or c.components == nil
        or v.ad.drivePathModule == nil or v.ad.drivePathModule.getWayPoints == nil then
        return nil
    end
    local speed = c.getLastSpeed ~= nil and c:getLastSpeed() or 0
    local x, z, dx, dz = poseOf(v)
    local mx, mz, mdx, mdz = poseOf(c)
    local moved = MathUtil.vector2Length(mx - aim.x, mz - aim.z)
    if speed < E.MEET_MIN_SPEED or moved < E.BACK_MOVED or dx * mdx + dz * mdz > math.cos(math.rad(E.BACK_FACING))
        or (x - mx) * mdx + (z - mz) * mdz <= 0 or E.meetRow(c, mx, mz, mdx, mdz) == nil then
        return nil
    end
    local points, index = v.ad.drivePathModule:getWayPoints()
    local g = E.backSides(self, mx, mz, mdx, mdz)
    if points == nil or index == nil or g == nil then
        return nil
    end
    local cross = E.lineCrossing(self, points, g, math.max(1, index), E.LINE_MARGIN_ROLL)
    if cross == nil then
        return nil
    end
    return string.format("a %.0f m de moi, %.1f km/h, %.0f m depuis le calcul de mon trajet : %s", MathUtil.vector2Length(mx - x, mz - z), speed, moved, cross)
end

-- benne arrêtée : dans la ligne au bout du rang, sinon la machine l'attend
function E.backDecide(self)
    local c = self.combine
    local s = self:readSituation()
    if s.speed <= 0.5 or (s.x - s.mx) * s.mdx + (s.z - s.mz) * s.mdz <= 0 then
        meetLog(self, "%s ne vient plus vers moi (%.1f km/h) : trajet calcule", nameOf(c), s.speed)
        self:approachEnd(false)
        self.approachFailedAt = nil
        return
    end
    self:logSituation(s)
    s.meet = E.meetRead(self, s)
    if s.meet ~= nil and s.meet.left > 1 and E.lineStart(self, s) then
        local a = self.approach
        a.back, a.g.pace = true, E.BACK_PACE
        a.waitMax = math.max(E.LINE_WAIT_MAX, s.meet.seconds * E.BACK_WAIT * 1000 + 30000)
        return
    end
    E.backCome(self, "pas de place dans sa ligne")
end

-- la machine l'attend, elle vient à elle : trajet calculé comme vers une machine arrêtée
function E.backCome(self, why)
    meetLog(self, "%s : je demande a %s de m'attendre et je viens a elle", why, nameOf(self.combine))
    self.fpLineN = E.LINE_TRIES
    self.fpBackHold = g_time or 0
    self.approachWaitedAt = g_time or 0
    AutoDrive:holdCPCombine(self.combine)
    -- trajet calculé une fois la machine arrêtée : tant qu'elle roule, le calcul vise la place 23 m derrière elle
    self.approach = {phase = "stopping", t0 = g_time or 0}
    self.state = E.STATE_APPROACH
end

-- en route vers la ligne, relu toutes les MEET_CHECK ms : why = les deux passages se gênent, la machine s'arrête
function E.backPause(self, why)
    local a, now = self.approach, g_time or 0
    if why ~= nil and a.pause == nil and (a.paused or 0) < E.BACK_HOLD_MAX then
        a.pause = now
        meetLog(self, "%s : je demande a %s de m'attendre le temps de passer", why, nameOf(self.combine))
    elseif a.pause ~= nil and (why == nil or (a.paused or 0) >= E.BACK_HOLD_MAX) then
        meetLog(self, "%s peut repartir apres %.0f s d'arret%s", nameOf(self.combine), (now - a.pause) / 1000, why ~= nil and " (trop long)" or "")
        a.pause = nil
        a.stopped = -E.BACK_START -- le temps qu'elle redémarre, elle n'est pas « arrêtée » dans son rang
    end
end

-- arrêt de la machine redemandé à chaque image
function E.backHold(self, dt)
    local a = self.approach
    if self.state == E.STATE_APPROACH and a ~= nil and a.pause ~= nil then
        if a.phase == "drive" then
            a.paused = (a.paused or 0) + dt
            AutoDrive:holdCPCombine(self.combine)
        else
            E.backPause(self, nil)
        end
    end
    if self.fpBackHold == nil then
        return
    end
    local now = g_time or 0
    local coming = self.state == E.STATE_DRIVING or self.state == E.STATE_PATHPLANNING or self.state == E.STATE_APPROACH
    self.fpBackNoWay = self.state == E.STATE_PATHPLANNING and (self.fpBackNoWay or 0) + dt or 0
    coming = coming and self.fpBackNoWay <= E.BACK_NO_WAY -- pas de trajet trouvé : la machine continue son rang
    if coming and now - self.fpBackHold <= E.BACK_HOLD_MAX then
        AutoDrive:holdCPCombine(self.combine)
        return
    end
    meetLog(self, "%s : fin de l'arret demande apres %.0f s (%s)", nameOf(self.combine), (now - self.fpBackHold) / 1000, coming and "trop long" or self.fpBackNoWay > E.BACK_NO_WAY and "pas de trajet" or "je suis arrivee")
    self.fpBackHold = nil
end

local baseGiveUpBack = E.lineGiveUp
function E.lineGiveUp(self, why)
    if self.approach == nil or not self.approach.back then
        return baseGiveUpBack(self, why)
    end
    self.vehicle.ad.pathFinderModule:abort()
    E.backCome(self, string.format("pas d'attente dans la ligne (%s)", tostring(why)))
end

local baseUpdateApproachBack = E.updateApproach
function E:updateApproach(dt)
    local a = self.approach
    if a ~= nil and a.phase == "stopping" then
        local v, still = self.vehicle, self.combine.ad.noMovementTimer
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        local late = (g_time or 0) - a.t0 > E.BACK_HALT_MAX
        if late or (still ~= nil and (still.elapsedTime or 0) > E.BACK_STILL) then
            meetLog(self, "%s %s : trajet calcule vers son bras", nameOf(self.combine), late and "ne s'arrete pas" or "arretee")
            self:approachEnd(false)
            self.approachFailedAt = nil
        end
        return
    end
    if a ~= nil and a.phase == "halt" then
        local v = self.vehicle
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        if (v.lastSpeedReal or 0) <= 0.0002 or (g_time or 0) - a.t0 > E.BACK_HALT_MAX then
            E.backDecide(self)
        end
        return
    end
    return baseUpdateApproachBack(self, dt)
end

local baseOnStartBack = E.approachOnStart
function E:approachOnStart()
    local c = self.combine
    if c ~= nil and c.components ~= nil then
        local x, z = poseOf(c)
        self.fpBackAim = {x = x, z = z}
    end
    return baseOnStartBack(self)
end

local baseUpdateBack = E.update
function E:update(dt)
    if self.state == E.STATE_DRIVING then
        self.fpBackCheck = (self.fpBackCheck or 0) + dt
        if self.fpBackCheck >= E.MEET_CHECK then
            self.fpBackCheck = 0
            local ok, text = pcall(E.backRead, self)
            if ok and text ~= nil then
                self.fpBackN = (self.fpBackN or 0) + 1
                meetLog(self, "%s roule vers moi, %s : je m'arrete et je refais ma route (%d/%d)", nameOf(self.combine), text, self.fpBackN, E.BACK_MAX)
                self.routeIsPartial = false
                self.approach = {phase = "halt", back = true, t0 = g_time or 0}
                self.state = E.STATE_APPROACH
            elseif not ok and not self.fpBackError then
                self.fpBackError = true
                meetLog(self, "lecture en route pas faite : %s", tostring(text))
            end
        end
    else
        self.fpBackCheck = nil
    end
    E.backHold(self, dt)
    return baseUpdateBack(self, dt)
end

local baseGetI18nInfoBack = E.getI18nInfo
function E:getI18nInfo()
    if self.state == E.STATE_APPROACH and self.approach ~= nil and (self.approach.phase == "halt" or self.approach.phase == "stopping") then
        return "$l10n_AD_task_approach_wait; " .. AbstractTask.getHarvesterI18n(self.combine)
    end
    return baseGetI18nInfoBack(self)
end
-- [FP-FIN benne-machine-repartie]

-- [FP-DEBUT benne-deja-dans-la-ligne]
-- ============================================================================================================
-- Benne appelée alors qu'elle est déjà en place pour l'arracheuse : dans le sens de la machine, sur la bande récoltée, en
-- arrière du bout de son rang (elle y est restée après le vidage précédent, WaitForCallTaskPassSignal.lua). Elle attend là
-- que la machine s'arrête, puis avance tout droit sous le bras. Trop près pour rejoindre le bras en douceur : elle recule
-- d'abord tout droit de ce qui manque. Sinon la marche habituelle.
-- Vu le 24/12 de 11:06:59 à 11:08:36 : la benne en -102,-613, le rang suivant à 3 m, le bout suivant à 6 m.
-- ============================================================================================================
E.STAND_BACK = {0, 3, 6, 9, 12, 15} -- m de recul essayés
E.STAND_SIDE = 20                   -- m plus au large que la place de vidage au plus
E.STAND_REST = 60                   -- m derrière la place de vidage au plus
E.STAND_FLAT = 2                    -- m : place prévue comptée plus près d'autant (la machine s'arrête un peu avant ou après)
E.STAND_SPEED = 6                   -- km/h de recul
E.STAND_WAIT = 60000                -- ms d'attente en plus du rang qui reste

-- le plus petit recul tout droit d'où la benne rejoint la place de vidage ; nil et la raison sinon
function E.standBack(self, place, ux, uz, field, early)
    local x, z, dx, dz = poseOf(self.vehicle)
    local why = nil
    for _, back in ipairs(E.STAND_BACK) do
        local points, reason = E.lineCurve(self, place, ux, uz, x - dx * back, z - dz * back, dx, dz, field, early)
        if points ~= nil then
            local w = {back = back, x = x, z = z, ms = 0, blocked = 0}
            if back > 0 then
                local last, lx, ly, lz, bx, bz = T.getClearBackRear({vehicle = self.vehicle, getTrainUnits = T.getTrainUnits})
                local room, limit = E.rowEndRoom(self.vehicle, last, lx, lz, bx, bz)
                if room < back then
                    return nil, string.format("il faut reculer de %d m, %s a %d m derriere", back, tostring(limit), room)
                end
                w.target = {x = lx - bx * 100, y = ly, z = lz - bz * 100}
            end
            return w
        end
        why = reason
    end
    return nil, why
end

-- place de vidage au bout du rang en cours, et combien il faut reculer pour la rejoindre tout droit ; nil : pas en place
function E.standRead(self, s)
    if s == nil or not s.sameField or not isRootMachine(self.combine) then
        return nil
    end
    local left, ex, ez, point, ux, uz = E.meetRow(self.combine, s.mx, s.mz, s.mdx, s.mdz)
    local mode = unloadMode(self)
    if left == nil or mode == nil or mode.getPipeChaseWayPoint == nil or (s.speed < E.MEET_MIN_SPEED and left > E.ROW_END_NEAR) then
        return nil -- arrêtée au milieu de son rang : la benne va à elle
    end
    local x, z, dx, dz = poseOf(self.vehicle)
    if dx * ux + dz * uz < math.cos(math.rad(E.LINE_AXIS)) or (x - s.mx) * ux + (z - s.mz) * uz <= 0 then
        return nil
    end
    local p = mode:getPipeChaseWayPoint(0, mode:getDynamicSideChaseOffsetZ_fromDischargeNode(true))
    local rx, rz = p.x - s.mx, p.z - s.mz
    local along, lateral = rx * s.mdx + rz * s.mdz, rx * s.mdz - rz * s.mdx
    local side, across = lateral >= 0 and 1 or -1, math.abs(lateral)
    if across < ADRootHarvester.READ_MIN_X then
        return nil
    end
    local half, front, rear = E.lineSize(self.vehicle)
    local lane = ADRootLane ~= nil and ADRootLane.lane ~= nil and ADRootLane.lane(mode) or nil
    local tip = lane ~= nil and lane.tip or across - half + 0.1
    -- au large du bras sur toute sa longueur, même un peu de travers
    local out = ((x - ex) * uz - (z - ez) * ux) * side
    local slant = (dx * uz - dz * ux) * side
    local least = math.min(out + slant * front, out - slant * rear)
    if least - half < tip + E.LINE_GAP or out - across > E.STAND_SIDE then
        return nil
    end
    local place = {x = ex + ux * along + uz * side * across, z = ez + uz * along - ux * side * across}
    local rest = (place.x - x) * ux + (place.z - z) * uz
    if rest > E.STAND_REST then
        return nil
    end
    local aim = {x = place.x - ux * E.STAND_FLAT, z = place.z - uz * E.STAND_FLAT}
    local w, why = E.standBack(self, aim, ux, uz, s.machineField, true)
    if w == nil then
        return nil, why
    end
    w.rest, w.extra, w.left, w.point, w.ex, w.ez = rest, out - across, left, point, ex, ez
    return w
end

-- vrai : elle attend la machine là où elle est
function E.standStart(self, s)
    if self.fpStood then
        return false
    end
    local w, why = E.standRead(self, s)
    if w == nil then
        if why ~= nil then
            meetLog(self, "deja dans le sens de %s, mais pas d'ici : %s", nameOf(self.combine), why)
        end
        return false
    end
    self.fpStood = true
    self.vehicle.ad.pathFinderModule:abort()
    local now = g_time or 0
    self.approach = {line = true, phase = w.back > 0 and "standback" or "line", stand = w, t0 = now, t2 = now, gap = s.routeGap,
        waitMax = math.max(E.LINE_WAIT_MAX, w.left / math.max(1, s.speed / 3.6) * 1000 + E.STAND_WAIT)}
    self.state = E.STATE_APPROACH
    meetLog(self, "deja en place pour %s (bout de son rang, point %d, en %.0f,%.0f, dans %.0f m) : place de vidage a %.0f m devant moi, %.1f m a gagner vers elle ; %s, puis j'attends qu'elle s'arrete",
        nameOf(self.combine), w.point, w.ex, w.ez, w.left, w.rest, w.extra, w.back > 0 and string.format("je recule d'abord de %d m", w.back) or "je reste ici")
    return true
end

-- machine arrêtée ailleurs que prévu, trop près pour avancer d'ici : une fois, elle recule de ce qui manque
function E.standAgain(self, why)
    local a, mode = self.approach, unloadMode(self)
    if a == nil or a.stand == nil or a.again or mode == nil then
        return false
    end
    a.again = true
    local place, index = mode:getPipeChasePosition(true)
    if place == nil or index == AutoDrive.CHASEPOS_REAR then
        return false
    end
    local mx, mz, ux, uz = poseOf(self.combine)
    local ok, w = pcall(E.standBack, self, place, ux, uz, fieldIdAt(mx, mz))
    if not ok or w == nil or w.back <= 0 then
        return false
    end
    a.stand, a.phase = w, "standback"
    meetLog(self, "%s %s : je recule de %d m", nameOf(self.combine), why, w.back)
    return true
end

local baseOnStartStand = E.approachOnStart
function E:approachOnStart()
    if self.state == E.STATE_PATHPLANNING and not self.fpStood and self:approachApplies() then
        local ok, s = pcall(self.readSituation, self)
        local done, started = pcall(E.standStart, self, ok and s or nil)
        if done and started then
            self.approachSeenStart = self.vehicle.ad.pathFinderModule.fpPipeStarts
            return
        elseif not done then
            self.fpStood = true
            meetLog(self, "place actuelle pas lue : %s", tostring(started))
        end
    end
    return baseOnStartStand(self)
end

local baseUpdateApproachStand = E.updateApproach
function E:updateApproach(dt)
    local a = self.approach
    if a ~= nil and a.phase == "standback" then
        local v, w = self.vehicle, a.stand
        local sdm = v.ad.specialDrivingModule
        local x, _, z = getWorldTranslation(v.components[1].node)
        local moved = MathUtil.vector2Length(x - w.x, z - w.z)
        w.ms = w.ms + dt
        w.blocked = v.ad.collisionDetectionModule:checkReverseCollision() and w.blocked + dt or 0
        if moved >= w.back or w.blocked > E.ROW_END_BLOCKED or w.ms > E.ROW_END_MAX then
            meetLog(self, "recule de %.1f m%s : j'attends que %s s'arrete", moved, w.blocked > 0 and " (obstacle derriere)" or "", nameOf(self.combine))
            sdm:stopVehicle()
            sdm:update(dt)
            a.phase, a.t2 = "line", g_time or 0
            return
        end
        sdm.motorShouldNotBeStopped = false
        sdm.reverseTarget = w.target
        sdm:driveReverse(dt, E.STAND_SPEED, 1, v.ad.trailerModule:canBeHandledInReverse())
        return
    end
    return baseUpdateApproachStand(self, dt)
end

local baseGetI18nInfoStand = E.getI18nInfo
function E:getI18nInfo()
    if self.state == E.STATE_APPROACH and self.approach ~= nil and self.approach.phase == "standback" then
        return "$l10n_AD_task_approach_line_wait; " .. AbstractTask.getHarvesterI18n(self.combine)
    end
    return baseGetI18nInfoStand(self)
end
-- [FP-FIN benne-deja-dans-la-ligne]

-- [FP-DEBUT benne-rejoint-au-passage]
-- ============================================================================================================
-- Arracheuses conduites par notre plan. Vu le 25/12 de 19:08 à 19:18 (Ventor 4150, rangs de 80 à 115 m, 30 à 47 s) :
-- 1. benne garée devant, dans le sens du rang, côté goulotte : quand la machine arrivait à sa hauteur, elle calculait une
--    boucle de 148 m pour revenir derrière, le rang était fini avant. Elle attend maintenant que la place sous le bras
--    passe devant elle, et la poursuite prend la main (comme au départ direct, CatchCombinePipeTask:setUp).
-- 2. fin de ce rang : la machine reste au bout de sa ligne tant qu'elle vide dans cette benne (JOIN_HOLD au plus).
-- 3. benne qui suivait la machine sans pouvoir être remplie : dès le demi-tour, elle va se garer près du rang suivant
--    au lieu de reculer et d'attendre un nouvel appel (rang suivant perdu).
-- 4. benne arrivée au bout de son trajet loin du bras d'une machine arrêtée : nouveau calcul vers le bras (FAR_TRIES).
-- Lignes [AD-Route].
-- ============================================================================================================
T.JOIN_ANGLE = 35       -- degrés entre la benne et la machine au plus (départ direct)
T.JOIN_WIDE = 12        -- m d'écart à la voie sous le bras au plus
T.JOIN_LEAD = 5         -- m : la place sous le bras est au moins à ça devant la benne (et au moins à l'écart de voie)
T.JOIN_GONE = 25        -- m : place partie plus loin que ça devant : trajet calculé
T.JOIN_LEFT = 12        -- m de rang restant au moins pour partir
T.JOIN_STILL = 8000     -- ms : machine arrêtée plus longtemps que ça : trajet calculé vers elle
T.JOIN_CHECK = 100      -- ms entre deux lectures
T.JOIN_END = 8          -- m du bout du rang : la machine s'arrête si elle vide
T.JOIN_HOLD = 60000     -- ms d'arrêt au bout du rang au plus
T.JOIN_START = 12000    -- ms : benne en place et rien ne tombe, la machine repart
E.FAR_PLACE = 12        -- m de la place sous le bras : la benne n'est pas arrivée
E.FAR_TRIES = 2

local function rollsInRow(c)
    local S = ADFpHarvestSignals
    return isRootMachine(c) and S ~= nil and S.taskOf ~= nil and S.taskOf(c) ~= nil and not S.rootTurn(c)
end

-- "attend" : la place sous le bras est encore derrière la benne ; "part" : elle est devant elle ; nil : pas ce cas
function T.joinRead(self)
    local c, mode = self.combine, unloadMode(self)
    if mode == nil or c == nil or c.components == nil or not rollsInRow(c) or mode.getPipeChaseWayPoint == nil then
        return nil
    end
    local s = self:readSituation()
    local still = c.ad.noMovementTimer ~= nil and c.ad.noMovementTimer.elapsedTime or 0
    if not s.sameField or still > T.JOIN_STILL or math.abs(s.heading) > T.JOIN_ANGLE or not ADFpHarvestSignals.rollingAllowed(c) then
        return nil
    end
    local left = E.meetRow(c, s.mx, s.mz, s.mdx, s.mdz)
    if left == nil then
        return nil
    end
    local p = mode:getPipeChaseWayPoint(0, mode:getDynamicSideChaseOffsetZ_fromDischargeNode(true))
    local along = (p.x - s.x) * s.mdx + (p.z - s.z) * s.mdz -- m jusqu'à la place, dans le sens de la machine
    local across = (p.x - s.mx) * s.mdz - (p.z - s.mz) * s.mdx
    local mine = (s.x - s.mx) * s.mdz - (s.z - s.mz) * s.mdx
    local wide = math.abs(mine - across)
    if mine * across <= 0 or math.abs(mine) < math.abs(across) - 1 or wide > T.JOIN_WIDE or along > T.JOIN_GONE then
        return nil
    end
    if along < math.max(T.JOIN_LEAD, wide) then
        return "attend", s, left
    end
    return left >= T.JOIN_LEFT and "part" or nil, s, left, along, wide
end

local baseStartJoin = T.startNewPathFinding
function T:startNewPathFinding()
    local ok, what, s, left = pcall(T.joinRead, self)
    if ok and what ~= nil and not self.fpJoinBlocked then
        self.approach = {phase = "wait", t0 = g_time or 0, join = true}
        self.state = T.STATE_APPROACH
        meetLog(self, "deja en place dans le sens de %s, cote goulotte (elle est a %.0f m, encore %.0f m de rang) : je pars quand son bras passe devant moi", nameOf(self.combine), s.dist, left)
        return false
    end
    return baseStartJoin(self)
end

local baseUpdateApproachJoin = T.updateApproach
function T:updateApproach(dt)
    local a = self.approach
    if a == nil or a.phase ~= "wait" or self.fpJoinBlocked or self:isInCombinePath() then
        return baseUpdateApproachJoin(self, dt)
    end
    a.joinMs = (a.joinMs or T.JOIN_CHECK) + dt
    if a.joinMs >= T.JOIN_CHECK then
        a.joinMs = 0
        local ok, what, s, left, along, wide = pcall(T.joinRead, self)
        a.joinSaid = ok and what or nil
        if a.joinSaid == "part" then
            local mode = unloadMode(self)
            local pos, side = mode:getPipeChasePosition()
            local clear, why = side ~= AutoDrive.CHASEPOS_REAR, "place de cote prise"
            if clear then
                clear, why = FollowCombineTask.isChaseLineClear(self.vehicle, self.combine, pos, side)
            end
            if clear then
                meetLog(self, "le bras de %s est a %.0f m devant moi, ecart a la voie %.1f m, encore %.0f m de rang : je la rejoins en roulant", nameOf(self.combine), along, wide, left)
                self.vehicle.ad.fpRowJoin = self.combine
                self.approach = nil
                self.state = T.STATE_FINISHED
                return
            end
            self.fpJoinBlocked = true -- pour ce rang seulement (remis à zéro à la fin de la manoeuvre suivante)
            meetLog(self, "je ne peux pas rejoindre %s d'ici (%s) : trajet calcule ; benne en %.1f,%.1f, place en %.1f,%.1f, zones du calculateur %d, zones apprises %d, essai au prochain rang",
                nameOf(self.combine), tostring(why), s.x, s.z, pos ~= nil and pos.x or 0, pos ~= nil and pos.z or 0,
                #(self.vehicle.ad.pathFinderModule.blockedZones or {}), #(PathFinderModule.learnedZones or {}))
        end
    end
    if a.joinSaid == "attend" and (g_time or 0) - a.t0 <= T.APPROACH_WAIT_MAX then
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        return
    end
    return baseUpdateApproachJoin(self, dt)
end

if FollowCombineTask ~= nil then
    local F = FollowCombineTask

    local baseSetUpJoin = F.setUp
    function F:setUp(...)
        self.fpRowJoined = self.vehicle.ad.fpRowJoin ~= nil and self.vehicle.ad.fpRowJoin == self.combine or nil
        self.vehicle.ad.fpRowJoin = nil
        return baseSetUpJoin(self, ...)
    end

    -- au bout du rang, benne sous le bras : la machine attend la fin du vidage avant son demi-tour
    local function holdAtRowEnd(self, dt)
        local c = self.combine
        if self.filled or (self.combineFillPercent or 0) <= 1 or (self.fpRowHeld or 0) > T.JOIN_HOLD or not rollsInRow(c) then
            return
        end
        local mx, mz, mdx, mdz = poseOf(c)
        local left = E.meetRow(c, mx, mz, mdx, mdz)
        if left == nil or left > T.JOIN_END or self.chasePos == nil then
            return
        end
        if self.pipeHold == nil then
            local x, z = poseOf(self.vehicle)
            local there = self.chaseSide ~= AutoDrive.CHASEPOS_REAR and MathUtil.vector2Length(self.chasePos.x - x, self.chasePos.z - z) < 3
            self.fpRowIdle = (self.fpRowIdle or 0) + dt
            if not there or self.fpRowIdle > T.JOIN_START then
                return
            end
        end
        if self.fpRowHeld == nil then
            meetLog(self, "bout du rang de %s, tremie %.0f %% : elle reste la le temps de vider", nameOf(c), self.combineFillPercent or 0)
        end
        self.fpRowHeld = (self.fpRowHeld or 0) + dt
        AutoDrive:holdCPCombine(c)
    end

    -- machine en demi-tour, rien vidé : se garer près du rang suivant ; vrai : la tâche a changé
    local function parkAtTurn(self)
        local v, c, mode = self.vehicle, self.combine, unloadMode(self)
        local waits = self.state == F.STATE_REVERSING or self.state == F.STATE_WAIT_BEFORE_FINISH or self.state == F.STATE_WAIT_FOR_TURN
        if not waits or self.filled or self.fpFilledHere or self.fpRowEnd ~= nil or mode == nil or mode.state ~= mode.STATE_ACTIVE_UNLOAD_COMBINE
            or not isRootMachine(c) or ADFpHarvestSignals == nil or not ADFpHarvestSignals.rootTurn(c)
            or AutoDrive.getDistanceBetween(v, c) <= T.TURN_WAIT_FAR then
            return false
        end
        meetLog(self, "%s en demi-tour, rien vide dans ce rang : je vais me garer pres du suivant", nameOf(c))
        self:clearTurnFlags()
        mode.state = mode.STATE_DRIVE_TO_COMBINE
        v.ad.taskModule:addTask(T:new(v, c))
        v.ad.taskModule:setCurrentTaskFinished(ADTaskModule.DONT_PROPAGATE)
        return true
    end

    local baseUpdateJoin = F.update
    function F:update(dt)
        if self.combine ~= nil and self.combine.components ~= nil then
            self.fpFilledHere = self.fpFilledHere or self.pipeHold ~= nil
            local ok, gone = pcall(parkAtTurn, self)
            if ok and gone then
                return
            end
            local okHold, why = true, gone
            if self.fpRowJoined then
                okHold, why = pcall(holdAtRowEnd, self, dt)
            end
            if not (ok and okHold) and not self.fpJoinError then
                self.fpJoinError = true
                meetLog(self, "bout de rang pas lu : %s", tostring(why or gone))
            end
        end
        return baseUpdateJoin(self, dt)
    end
end

-- machine arrêtée, fin du trajet loin du bras : la benne n'est pas arrivée
local baseUpdateFar = E.update
function E:update(dt)
    local v, c = self.vehicle, self.combine
    if self.state == E.STATE_DRIVING and not self.routeIsPartial and (self.fpFarN or 0) < E.FAR_TRIES and isRootMachine(c) and c.components ~= nil
        and v.ad.drivePathModule:isTargetReached() and (c.getLastSpeed == nil or c:getLastSpeed() <= 0.5) then
        local mode = unloadMode(self)
        local place, side = nil, nil
        if mode ~= nil then
            place, side = mode:getPipeChasePosition(true)
        end
        local x, z = poseOf(v)
        local gap = place ~= nil and side ~= AutoDrive.CHASEPOS_REAR and MathUtil.vector2Length(place.x - x, place.z - z) or 0
        if gap > E.FAR_PLACE then
            self.fpFarN = (self.fpFarN or 0) + 1
            meetLog(self, "au bout du trajet, mais a %.0f m de la place sous le bras de %s : nouveau calcul (%d/%d)", gap, nameOf(c), self.fpFarN, E.FAR_TRIES)
            self:approachEnd(false)
            self.approachFailedAt = nil
            return
        end
    end
    return baseUpdateFar(self, dt)
end
-- [FP-FIN benne-rejoint-au-passage]
