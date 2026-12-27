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
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.CatchCombinePipeTaskApproach = fpp -- [morceau]
fpp.T, fpp.log, fpp.nameOf, fpp.poseOf, fpp.signedAngle, fpp.fieldIdAt = T, log, nameOf, poseOf, signedAngle, fieldIdAt -- [morceau]
fpp.E = E -- [morceau]
source(Utils.getFilename("scripts/Tasks/CatchCombinePipeTaskApproachTurn.lua", g_currentModDirectory)) -- demi-tour d'approche et chemin direct -- [morceau]
source(Utils.getFilename("scripts/Tasks/CatchCombinePipeTaskApproachPath.lua", g_currentModDirectory)) -- recherche de trajet vers la machine -- [morceau]
source(Utils.getFilename("scripts/Tasks/CatchCombinePipeTaskApproachMeet.lua", g_currentModDirectory)) -- croisement avec la machine qui vient -- [morceau]
source(Utils.getFilename("scripts/Tasks/CatchCombinePipeTaskApproachLine.lua", g_currentModDirectory)) -- attente dans la ligne de la machine -- [morceau]
source(Utils.getFilename("scripts/Tasks/CatchCombinePipeTaskApproachRowEnd.lua", g_currentModDirectory)) -- arrêt au bout du rang et recul après vidage -- [morceau]
source(Utils.getFilename("scripts/Tasks/CatchCombinePipeTaskApproachStand.lua", g_currentModDirectory)) -- attente sur place et rang rejoint -- [morceau]
