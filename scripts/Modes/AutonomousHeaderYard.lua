-- ============================================================================================================
-- FarmPilot : AutonomousHeaderYard.lua
-- Mode Autonome, moissonneuse équipée seule : au départ, rien de dégagé le long de la route du champ (chemin étroit
-- entre deux haies, bout de la route en virage) : la remorque porte-barre est posée sur une place libre HORS de la
-- route, près du bout (cour de ferme, aire en béton, pré), et la moissonneuse y vient prendre sa barre.
--
-- Règle (15/11, champ 77 : le MF est resté au bout du chemin, de travers dans l'herbe contre la culture, la Lexion
-- n'arrivait pas devant le cadre ; « il y a pourtant de la place pour se stationner », l'aire en béton devant le
-- hangar ; choix 1) :
-- - Quand : rien de dégagé le long de la route (arrêt A, AutonomousHeaderSpot.lua) et pas de marche arrière dans
--   l'entrée du champ ; ou, une fois arrivé, côté de la barre encombré (avant le demi-tour par le réseau et avant
--   l'endroit plus loin sur le réseau). Une seule fois par amenée.
-- - Où : à moins de YARD_RADIUS m du bout de la route du champ, tous les YARD_STEP m, YARD_HEADINGS caps essayés.
-- - Place gardée seulement si :
--   - l'attelage entier (tracteur + remorque, YARD_HALF_WIDTH m de chaque côté de son axe) est hors de tout champ
--     (jamais dans la culture, jamais sur la terre d'un champ), hors de l'eau, sans marche (fossé, talus), sans
--     obstacle (bâtiment, clôture, arbre, véhicule), et à YARD_LANE_CLEAR m au moins de l'axe de toute route du
--     réseau (il ne bloque pas le chemin) ;
--   - le côté du cadre de la barre est dégagé comme partout ailleurs (isSideFree : place de la moissonneuse et son
--     approche) et ne touche pas la terre d'un AUTRE champ que celui à récolter ;
--   - la moissonneuse peut ensuite rejoindre le champ avec sa barre (afterPickupOk).
-- - Ordre : la plus proche du bout de la route d'abord, un cap qui demande de tourner beaucoup par rapport à la route
--   compte YARD_TURN_COST m de plus par degré. Au plus YARD_SPOTS places, à YARD_APART m au moins l'une de l'autre.
-- - Trouvée au départ : la route du tracteur est coupée YARD_LEAD m avant le point de route le plus proche de la
--   place, puis il y va par la recherche de chemin (jamais le secours qui traverse la culture), place par place
--   (ADHeaderPlaceTask). Arrivé : le côté de la barre est contrôlé de nouveau sur place (onArrival).
-- - Pas de chemin jusqu'à aucune place : comme avant (demi-tour par le réseau, puis endroit plus loin).
-- - Réglage YARD = false : comme avant.
--
-- (26/11) Dernier recours : place DANS le champ à récolter. Champ 80 : chemin en cul-de-sac, rien de dégagé le long du
-- chemin, le côté de la barre donnait sur le champ d'en face. « Au pire on mord dans le champ, le tracteur dans
-- l'alignement du champ, la moissonneuse derrière. »
-- - Quand : calculé un peu avant d'arriver (route connue, AutonomousHeaderSpot.lua, checkRouteStop : fieldOnRoute),
--   quand rien n'est dégagé le long de la route ni hors de la route, AVANT toute marche arrière de la remorque
--   (entrée du champ, croisement, en travers du chemin), gardées en secours ; ou une fois arrivé, côté de la barre
--   encombré, après la place hors de la route et le demi-tour par le réseau, AVANT l'endroit plus loin sur le
--   réseau et avant d'attendre au bout de la route (moveOn : fieldSpotTry). Une seule fois par amenée. Champ à
--   récolter inconnu : pas de place dans le champ.
-- - Où : le point suivi du tracteur dans le champ à récolter, à moins de FIELD_RADIUS m du bout de la route, tous
--   les FIELD_STEP m, FIELD_HEADINGS caps ; la plus proche du bout d'abord, dans le sens d'arrivée d'abord.
-- - Place gardée seulement si : tout l'attelage est dans le champ à récolter ou hors de tout champ (jamais un autre
--   champ, jamais la culture d'un autre champ), hors de l'eau, sans marche, sans obstacle, pas sur une route du
--   réseau ; le côté du cadre est dégagé, la culture du champ à récolter ne comptant pas (job.inField) ; la
--   moissonneuse rejoint le champ avec sa barre (elle y est déjà).
-- - Le tracteur y va par la recherche de chemin, la culture du champ à récolter ne comptant pas pour lui jusqu'à
--   ce qu'il soit ressorti du champ (t.ad.fpCropFree, PathFinderModuleEntrance.lua), jamais sur un autre champ
--   (pf.fpArea). La moissonneuse vient prendre sa barre avec les mêmes règles (ADHeaderFlow.fetchRules).
-- - Réglage FIELD_SPOT = false : comme avant.
--
-- Branché par : Modes/AutonomousHeaderSpot.lua (checkRouteStop : yardOnRoute ; moveOn et onArrival, enveloppés ici),
-- Modes/AutonomousHeader.lua (tractorStage, enveloppé ici : étape « yard »). Tâche : Tasks/HeaderDropTask.lua
-- (ADHeaderPlaceTask, avec label et i18n). Chargé par register.lua après AutonomousHeaderRoadBack.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.YARD = true              -- place hors de la route près du bout quand rien ne va le long de la route
ADHeaderFlow.YARD_RADIUS = 70         -- m autour du bout de la route du champ
ADHeaderFlow.YARD_STEP = 3            -- m entre deux places essayées
ADHeaderFlow.YARD_HEADINGS = 16       -- caps essayés par place
ADHeaderFlow.YARD_HALF_WIDTH = 2.0    -- m de chaque côté de l'axe de l'attelage
ADHeaderFlow.YARD_FRONT = 3           -- m devant le point suivi du tracteur
ADHeaderFlow.YARD_LANE_CLEAR = 2.0    -- m au moins entre l'attelage et l'axe d'une route du réseau
ADHeaderFlow.YARD_TURN_COST = 0.15    -- m de plus par degré entre le cap de la place et la route
ADHeaderFlow.YARD_SPOTS = 5           -- places essayées au plus
ADHeaderFlow.YARD_APART = 6           -- m entre deux places proposées
ADHeaderFlow.YARD_CHECKS = 800        -- places contrôlées au plus (côté de la barre)
ADHeaderFlow.YARD_LEAD = 15           -- m de route avant le point le plus proche de la place : le tracteur s'y arrête
ADHeaderFlow.YARD_ROOM = { 6, 12, 18 } -- (26/11 soir) m de place en plus essayés devant le cadre pour choisir le cap de la remorque ({} : premier cap qui passe)
ADHeaderFlow.YARD_FIT_GAIN = 4    -- (26/11 21:24) m de trajet que vaut 1 m de marge pour la moissonneuse au classement final des places
ADHeaderFlow.YARD_OPEN_GAIN = 2   -- (26/11 soir) m de trajet acceptés en plus par m d'espace libre autour de la place (0 : au plus près du bout)
ADHeaderFlow.YARD_OPEN_MAX = 21    -- m : espace libre compté au plus
ADHeaderFlow.YARD_ALIGN_GAIN = 12  -- (26/11 soir) m de marge que vaut un couloir qui débouche droit sur une route (0 : pas compté)
ADHeaderFlow.YARD_ALIGN_REACH = 15 -- m : la route compte si le bout du couloir en est à moins
ADHeaderFlow.YARD_AHEAD = 15          -- (26/11 soir) m sans obstacle devant le tracteur à la place : il en repart en marche avant (0 : pas contrôlé)
ADHeaderFlow.YARD_SKEW = 15           -- (26/11 soir) ° : côté du cadre contrôlé aussi remorque arrivée de biais de cet angle (0 : pas contrôlé)
-- (27/11) place hors de la route, « axe d'abord » : 25 m droits libres devant le cadre (jusqu'à la route s'il y en a une
-- plus près), largeur de la moissonneuse ; sinon la place est refusée, quel que soit le cap (0 : pas contrôlé)
ADHeaderFlow.YARD_SIDE_MAX = 20 -- m au plus contrôlés devant le cadre (couloir côté barre)
ADHeaderFlow.YARD_AXIS = 20
ADHeaderFlow.YARD_AXIS_SIDE = 0.5     -- m en plus de chaque côté de la moissonneuse
ADHeaderFlow.YARD_TALL = 8            -- m de haut lus au-dessus du sol pour l'axe et l'espace libre (toit d'une serre vide dedans)
-- (27/11) le tracteur finit sa pose en ligne droite sur au moins YARD_STRAIGHT m (2 longueurs d'attelage, bornées)
ADHeaderFlow.YARD_STRAIGHT = { 20, 36 } -- m au moins, au plus ({} : comme avant)
ADHeaderFlow.YARD_NO_STRAIGHT_COST = 100 -- m de plus au classement pour une place sans ligne droite de fin de pose
ADHeaderFlow.UNBLOCK_BACK = { 10, 6, 3 } -- (26/11 soir) m de recul droit essayés, le plus long d'abord, quand aucun trajet ne part de là ({} : aucun)
ADHeaderFlow.UNBLOCK_AHEAD = 6        -- m devant le tracteur : un objet fixe là = il est enfermé
ADHeaderFlow.FIELD_SPOT = true        -- (26/11) dernier recours : place dans le champ à récolter
ADHeaderFlow.FIELD_RADIUS = 48        -- m autour du bout de la route du champ
ADHeaderFlow.FIELD_STEP = 4           -- m entre deux places essayées
ADHeaderFlow.FIELD_HEADINGS = 8       -- caps essayés par place
ADHeaderFlow.FIELD_CHECKS = 300       -- places contrôlées au plus (côté de la barre)
ADHeaderFlow.FIELD_TRIES = 1500       -- places essayées au plus (attelage entier), les plus proches du bout d'abord
ADHeaderFlow.FIELD_NEAR_START = 12    -- m autour du départ d'un trajet toujours permis (arrêté au bord d'un champ)
ADHeaderFlow.FIELD_START_TIME = 120000 -- ms après l'attelage de la barre dans le champ : la culture du champ ne compte pas pour la moissonneuse
ADHeaderFlow.FIELD_HOLD_TIME = 600000 -- ms au plus pendant lesquelles la culture du champ ne compte pas pour le tracteur de la remorque
ADHeaderFlow.FIELD_MOVES = 2          -- autres places essayées dans le champ une fois la remorque dedans
ADHeaderFlow.FIELD_APART = 8          -- m autour d'une place du champ déjà essayée
ADHeaderFlow.FIELD_OFF_ROAD = 5       -- m au moins du réseau : la remorque est posée dans le champ, pas sur un chemin qui le traverse
-- (26/11 soir) place dans le champ à récolter : le cadre de la barre regarde l'intérieur du champ, le chemin est
-- derrière lui. La moissonneuse vient du chemin, attelle face au champ et part de là. false : n'importe quel sens
ADHeaderFlow.FIELD_FACING = true
ADHeaderFlow.FIELD_STRAIGHT = { 20, 14, 8 } -- (28/11) m de fin de pose en ligne droite dans le champ, le plus long d'abord
ADHeaderFlow.FIELD_FACING_HEADINGS = 16 -- caps essayés par place (le plus droit face au champ passe d'abord)
ADHeaderFlow.FIELD_FACING_RADIUS = 36 -- m autour du bout de la route du champ
ADHeaderFlow.FIELD_AHEAD = { 4, 10 }  -- m devant le cadre : le champ à récolter y est encore
ADHeaderFlow.FIELD_EDGE_MAX = 34      -- m au plus entre le cadre et le bord du champ derrière lui
ADHeaderFlow.FIELD_EDGE_STEP = 1      -- m entre deux points lus derrière le cadre
ADHeaderFlow.FIELD_NEAR_COST = 0.2    -- m de plus par m entre la place et le bout de la route
ADHeaderFlow.FIELD_SKEW_SIDE = 6      -- m à gauche et à droite du cadre où le bord du champ est lu aussi
ADHeaderFlow.FIELD_SKEW_RANGE = 8     -- m autour de la distance lue derrière le cadre
ADHeaderFlow.FIELD_SKEW_COST = 1.5    -- m de plus par m d'écart entre ces deux lectures (remorque de biais par rapport au bord)
ADHeaderFlow.FIELD_FRONT_GAP = 2      -- m en plus de FRONT_MIN_REAR entre la barre et le nez de la moissonneuse placée devant
ADHeaderFlow.FIELD_TURN_ROOM = 1      -- m en plus du rayon de la moissonneuse entre sa place devant la barre et le bord du champ

local function nameOf(v)
    return ADHeaderFlow.vehicleName(v)
end

local function log(fmt, ...)
    ADHeaderFlow.log(fmt, ...)
end

local function unit(x, z)
    local l = MathUtil.vector2Length(x, z)
    if l < 0.001 then
        return nil
    end
    return x / l, z / l
end

-- GIANTS : +x local (à gauche) du cap (dx, dz) = (dz, -dx)
local function toWorld(px, pz, dx, dz, lx, lz)
    return px + dz * lx + dx * lz, pz - dx * lx + dz * lz
end

local function groundY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return 0
    end
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

local function refNode(t)
    if t.getAISteeringNode ~= nil then
        local node = t:getAISteeringNode()
        if node ~= nil then
            return node
        end
    end
    return t.components[1].node
end

local function onField(x, z)
    return AutoDrive.checkIsOnField ~= nil and AutoDrive.checkIsOnField(x, groundY(x, z), z) == true
end

-- ------------------------------------------------------------------------------------------------------------
-- Routes du réseau autour
-- ------------------------------------------------------------------------------------------------------------
local function laneSegments(cx, cz, radius)
    local segs = {}
    local all = ADGraphManager.getWayPoints ~= nil and ADGraphManager:getWayPoints() or nil
    for _, wp in pairs(all or {}) do
        if MathUtil.vector2Length(wp.x - cx, wp.z - cz) <= radius then
            for _, outId in pairs(wp.out or {}) do
                local o = ADGraphManager:getWayPointById(outId)
                if o ~= nil then
                    table.insert(segs, { ax = wp.x, az = wp.z, bx = o.x, bz = o.z })
                end
            end
            if wp.out == nil or next(wp.out) == nil then
                table.insert(segs, { ax = wp.x, az = wp.z, bx = wp.x, bz = wp.z })
            end
        end
    end
    return segs
end

-- distance à la route la plus proche ; ensuite : le sens de ce bout de route (nil : point seul) et son départ
local function laneDistance(segs, x, z)
    local best, bdx, bdz, bax, baz = math.huge, nil, nil, nil, nil
    for _, s in ipairs(segs) do
        local vx, vz = s.bx - s.ax, s.bz - s.az
        local l2 = vx * vx + vz * vz
        local u = l2 > 0.0001 and math.max(0, math.min(1, ((x - s.ax) * vx + (z - s.az) * vz) / l2)) or 0
        local d = MathUtil.vector2Length(x - (s.ax + vx * u), z - (s.az + vz * u))
        if d < best then
            best = d
            bax, baz = s.ax, s.az
            if l2 > 0.0001 then
                local l = math.sqrt(l2)
                bdx, bdz = vx / l, vz / l
            else
                bdx, bdz = nil, nil
            end
        end
    end
    return best, bdx, bdz, bax, baz
end

ADHeaderFlow.YARD_ROAD_STOP = 3 -- (27/11) m : le couloir devant le cadre s'arrête quand son axe touche une route du réseau (0 : jamais)
local roadCache = { key = nil, segs = nil }

-- (27/11) distance, le long de l'axe (x, z) -> (dx, dz), où l'axe touche une route du réseau ; nil si pas avant maxAlong
function ADHeaderFlow.yardRoadAlong(x, z, dx, dz, maxAlong)
    if (ADHeaderFlow.YARD_ROAD_STOP or 0) <= 0 or ADGraphManager == nil then
        return nil
    end
    local key = string.format("%d:%d", math.floor(x / 40), math.floor(z / 40))
    if roadCache.key ~= key then
        roadCache.key = key
        roadCache.segs = laneSegments(x, z, 120)
    end
    local along = 2
    while along <= maxAlong do
        if laneDistance(roadCache.segs, x + dx * along, z + dz * along) <= ADHeaderFlow.YARD_ROAD_STOP then
            return along
        end
        along = along + 1
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11 soir) Place dans le champ à récolter : cadre face au champ, chemin derrière
-- ------------------------------------------------------------------------------------------------------------
-- m entre l'attelage de la barre et le milieu de la moissonneuse placée devant elle, remorque dans le champ : au plus
-- près (elle arrive déjà dans l'axe, en marche avant), pour mordre le moins possible dans le champ
function ADHeaderFlow.fieldFrontDistance(combine)
    local length = (combine ~= nil and combine.size ~= nil and combine.size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH
    local rear = (ADFetchToolTask ~= nil and ADFetchToolTask.FRONT_MIN_REAR) or 4
    return length / 2 + rear + ADHeaderFlow.FIELD_FRONT_GAP
end

-- (27/11) place hors de la route : m devant le cadre à garder libres. Essai du 27/11 16:33 (champ 80) : couloir de
-- 19 m accepté, mais la recherche de chemin vise 7 m plus loin que la place de la moissonneuse (11,6 m), en plein
-- dans la serre : « cible emmurée », aucun chemin, remorque renvoyée dans le champ. Couloir = place de la moissonneuse
-- + cible de la recherche de chemin + son rayon de braquage.
function ADHeaderFlow.yardSideDepth(combine)
    local runUp = (PathFinderModule ~= nil and PathFinderModule.PATHFINDER_TARGET_DISTANCE) or 7
    local radius = (combine ~= nil and AutoDrive.getDriverRadius ~= nil and AutoDrive.getDriverRadius(combine, true)) or 7
    local depth = ADHeaderFlow.fieldFrontDistance(combine) + runUp + radius
    -- (27/11, essai 1.3.4.3 : environ 25 m, place de 20 moissonneuses jugée encombrée) : 20 m au plus, la cible de la
    -- recherche de chemin (place + runUp) restant dedans ; le créneau de la moissonneuse rattrape les cas serrés
    local maxDepth = ADHeaderFlow.YARD_SIDE_MAX or 0
    if maxDepth > 0 then
        depth = math.min(depth, math.max(maxDepth, ADHeaderFlow.fieldFrontDistance(combine) + runUp))
    end
    return depth
end

-- m derrière le cadre à garder libres pour elle
function ADHeaderFlow.fieldSideDepth(combine)
    local length = (combine ~= nil and combine.size ~= nil and combine.size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH
    return ADHeaderFlow.fieldFrontDistance(combine) + length / 2
end

-- le cadre (pose) regarde l'intérieur du champ à récolter : m entre lui et le bord du champ derrière lui ; nil, raison
local function fieldFacing(job, pose, minEdge)
    for _, a in ipairs(ADHeaderFlow.FIELD_AHEAD) do
        if not ADHeaderFlow.isTargetField(job, pose.x + pose.dirX * a, pose.z + pose.dirZ * a) then
            return nil, "cadre pas face au champ"
        end
    end
    local a = 0
    while a <= ADHeaderFlow.FIELD_EDGE_MAX do
        if not ADHeaderFlow.isTargetField(job, pose.x - pose.dirX * a, pose.z - pose.dirZ * a) then
            if a < (minEdge or 0) then
                return nil, "pas la place de tourner entre le bord du champ et la barre"
            end
            -- le bord du champ est-il bien d'équerre derrière le cadre ? même lecture FIELD_SKEW_SIDE m à gauche et à
            -- droite : l'écart entre les deux (m) dit de combien la remorque serait de biais par rapport au bord
            local side = {}
            for i, sign in ipairs({ -1, 1 }) do
                local sx, sz = pose.x - pose.dirZ * sign * ADHeaderFlow.FIELD_SKEW_SIDE, pose.z + pose.dirX * sign * ADHeaderFlow.FIELD_SKEW_SIDE
                local b = math.max(0, a - ADHeaderFlow.FIELD_SKEW_RANGE)
                side[i] = a + ADHeaderFlow.FIELD_SKEW_RANGE
                while b <= a + ADHeaderFlow.FIELD_SKEW_RANGE do
                    if not ADHeaderFlow.isTargetField(job, sx - pose.dirX * b, sz - pose.dirZ * b) then
                        side[i] = b
                        break
                    end
                    b = b + ADHeaderFlow.FIELD_EDGE_STEP
                end
            end
            return a, math.abs(side[1] - side[2])
        end
        a = a + ADHeaderFlow.FIELD_EDGE_STEP
    end
    return nil, "bord du champ trop loin derrière le cadre"
end

-- m au moins entre le cadre et le bord du champ derrière lui : la moissonneuse vient du chemin, fait son quart de
-- tour sur la terre du champ à récolter (un rayon) et se retrouve droite devant la barre, sans boucle
local function fieldMinEdge(job)
    local radius = 7
    if AutoDrive.getDriverRadius ~= nil and job.combine ~= nil then
        local ok, r = FarmPilotCall(AutoDrive.getDriverRadius, job.combine, true)
        if ok and type(r) == "number" and r > 0 then
            radius = r
        end
    end
    return ADHeaderFlow.fieldFrontDistance(job.combine) + radius + ADHeaderFlow.FIELD_TURN_ROOM
end

local function nearestWayPointId(x, z)
    local all = ADGraphManager.getWayPoints ~= nil and ADGraphManager:getWayPoints() or nil
    local best, bestD = nil, math.huge
    for _, wp in pairs(all or {}) do
        local d = MathUtil.vector2Length(wp.x - x, wp.z - z)
        if d < bestD then
            best, bestD = wp.id, d
        end
    end
    return best
end

-- ------------------------------------------------------------------------------------------------------------
-- Une place : l'attelage entier hors de la route et hors des champs, côté de la barre dégagé
-- ------------------------------------------------------------------------------------------------------------
-- ok, raison
-- inField (26/11) : place dans le champ à récolter, sa terre et sa culture sont permises
local function trainFree(t, job, model, segs, x, z, dx, dz, inField)
    local halfW = ADHeaderFlow.YARD_HALF_WIDTH
    local front = ADHeaderFlow.YARD_FRONT
    local back = -model.length
    local prevH = nil
    local along = front
    while along >= back - 0.001 do
        local rowH = nil
        for _, across in ipairs({ -halfW, 0, halfW }) do
            local px, pz = toWorld(x, z, dx, dz, across, along)
            if not (inField and ADHeaderFlow.isTargetField(job, px, pz)) then
                if ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(px, pz) then
                    return false, "culture"
                end
                if onField(px, pz) and not ADHeaderFlow.isBareFieldOk(px, pz) then
                    return false, "champ"
                end
            end
            local h = groundY(px, pz)
            if ADHeaderFlow.isWater(px, pz, h) then
                return false, "eau"
            end
            if laneDistance(segs, px, pz) < ADHeaderFlow.YARD_LANE_CLEAR then
                return false, "route"
            end
            if across == 0 then
                rowH = h
            end
        end
        if prevH ~= nil and math.abs(rowH - prevH) > ADHeaderFlow.MAX_STEP_RISE then
            return false, "fossé ou talus"
        end
        prevH = rowH
        along = along - ADHeaderFlow.SAMPLE_STEP
    end
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield ~= nil and yield.overlapHit ~= nil then
        local cx, cz = toWorld(x, z, dx, dz, 0, (front + back) / 2)
        local ry = MathUtil.getYRotationFromDirection(dx, dz)
        local ignored = yield.overlapIgnoreVehicle
        yield.overlapIgnoreVehicle = job.header
        local hit = yield:overlapHit(cx, groundY(cx, cz) + 1.8, cz, ry, halfW, 1.5, (front - back) / 2)
        yield.overlapIgnoreVehicle = ignored
        if hit then
            return false, "obstacle"
        end
    end
    return true, nil
end

-- l'approche de la moissonneuse ne passe pas sur la terre d'un autre champ que celui à récolter
local function approachOnOtherField(job, pose)
    local width = ADHeaderFlow.DEFAULT_HEADER_WIDTH
    if job.header ~= nil and job.header.size ~= nil then
        local _, span = ADHeaderFlow.headerBox(job.header)
        width = span
    end
    local combine = job.combine
    local length = (combine ~= nil and combine.size ~= nil and combine.size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH
    local halfW = width / 2 + ADHeaderFlow.SIDE_MARGIN
    local depth = length + ADHeaderDropTask.APPROACH + ADHeaderFlow.SIDE_EXTRA
    if (job.inField or job.yardShort) and ADHeaderFlow.FIELD_FACING then
        depth = ADHeaderFlow.fieldSideDepth(combine)
    end
    local bx, bz = -pose.dirX, -pose.dirZ
    local along = 1
    while along <= depth do
        local across = -halfW
        while across <= halfW + 0.001 do
            local x, z = toWorld(pose.x, pose.z, bx, bz, across, along)
            if onField(x, z) and not (ADHeaderFlow.isTargetField ~= nil and ADHeaderFlow.isTargetField(job, x, z))
                and not ADHeaderFlow.isBareFieldOk(x, z) then
                return true
            end
            across = across + 4
        end
        along = along + 4
    end
    return false
end

-- (26/11 soir) place hors de la route : le tracteur a YARD_AHEAD m sans obstacle devant lui (il repart en marche
-- avant), et le côté du cadre reste libre remorque arrivée de biais de YARD_SKEW ° d'un côté ou de l'autre
local function yardLeaveOk(t, job, model, c)
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if ADHeaderFlow.YARD_AHEAD > 0 and yield ~= nil and yield.overlapHit ~= nil then
        local from = ADHeaderFlow.YARD_FRONT
        local mid = from + ADHeaderFlow.YARD_AHEAD / 2
        local x, z = toWorld(c.x, c.z, c.dx, c.dz, 0, mid)
        local ignored = yield.overlapIgnoreVehicle
        yield.overlapIgnoreVehicle = job.header
        local hit = yield:overlapHit(x, groundY(x, z) + 1.8, z, MathUtil.getYRotationFromDirection(c.dx, c.dz),
            ADHeaderFlow.YARD_HALF_WIDTH, 1.5, ADHeaderFlow.YARD_AHEAD / 2)
        yield.overlapIgnoreVehicle = ignored
        if hit then
            return false, "pas de sortie devant le tracteur"
        end
    end
    if ADHeaderFlow.YARD_SKEW > 0 then
        for _, sign in ipairs({ -1, 1 }) do
            local a = math.rad(ADHeaderFlow.YARD_SKEW) * sign
            local dx, dz = c.dx * math.cos(a) + c.dz * math.sin(a), c.dz * math.cos(a) - c.dx * math.sin(a)
            -- la remorque pivote autour de l'attelage : cadre prévu pour le tracteur tourné de cet angle, au même point
            local pose = ADHeaderFlow.predictPose(model, c.x, c.z, dx, dz)
            local ok, why = ADHeaderFlow.isSideFree(t, job.combine, job.header, pose, 0)
            if not ok then
                return false, tostring(why) .. " (remorque de biais)"
            end
        end
    end
    return true
end

-- (27/11) obstacle dans une boîte haute (0,3 m à YARD_TALL m) : voit aussi une serre par son toit quand la boîte est dedans
local function tallHit(t, job, x, z, ry, halfX, halfZ)
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield == nil or yield.overlapHit == nil then
        return false
    end
    local halfY = (ADHeaderFlow.YARD_TALL - 0.3) / 2
    local ignored = yield.overlapIgnoreVehicle
    yield.overlapIgnoreVehicle = job.header
    local hit = yield:overlapHit(x, groundY(x, z) + 0.3 + halfY, z, ry, halfX, halfY, halfZ)
    yield.overlapIgnoreVehicle = ignored
    return hit, yield.overlapHitName
end

-- (27/11) « axe d'abord » : devant le cadre (pose), YARD_AXIS m droits libres de la largeur de la moissonneuse, ou
-- jusqu'à la route d'où elle vient si elle est plus près : ni obstacle, ni culture, ni autre champ, ni eau.
-- ok, raison, longueur lue
function ADHeaderFlow.yardAxisOk(t, job, pose)
    if (ADHeaderFlow.YARD_AXIS or 0) <= 0 or pose == nil or pose.dirX == nil then
        return true, nil, 0
    end
    local bx, bz = -pose.dirX, -pose.dirZ
    local len = ADHeaderFlow.YARD_AXIS
    if ADHeaderFlow.yardRoadAlong ~= nil then
        local road = ADHeaderFlow.yardRoadAlong(pose.x, pose.z, bx, bz, len)
        if road ~= nil then
            len = math.max(road, ADHeaderFlow.fieldFrontDistance(job.combine) + 2)
        end
    end
    local width = (job.combine ~= nil and job.combine.size ~= nil and job.combine.size.width) or 4
    local halfW = width / 2 + ADHeaderFlow.YARD_AXIS_SIDE
    local along = 1
    while along <= len + 0.001 do
        for _, across in ipairs({ -halfW, 0, halfW }) do
            local x, z = toWorld(pose.x, pose.z, bx, bz, across, along)
            if ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z)
                and not (job.yardCropOk and ADHeaderFlow.isTargetField(job, x, z)) then
                return false, "axe : culture", along
            end
            if onField(x, z) and not ADHeaderFlow.isBareFieldOk(x, z) and not ADHeaderFlow.isTargetField(job, x, z) then
                return false, "axe : champ", along
            end
            if ADHeaderFlow.isWater(x, z, groundY(x, z)) then
                return false, "axe : eau", along
            end
        end
        along = along + 2
    end
    local cx, cz = toWorld(pose.x, pose.z, bx, bz, 0, (1 + len) / 2)
    local hit, name = tallHit(t, job, cx, cz, MathUtil.getYRotationFromDirection(bx, bz), halfW, (len - 1) / 2)
    if hit then
        return false, "axe : obstacle (" .. tostring(name or "?") .. ")", len
    end
    return true, nil, len
end

-- (27/11) ligne droite de fin de pose : m de ligne droite libres derrière la place (tracteur en x, z, cap dx, dz) pour
-- l'attelage entier, le plus long d'abord ; 0 : aucun (pose comme avant)
local function yardStraight(t, job, model, x, z, dx, dz)
    local range = ADHeaderFlow.YARD_STRAIGHT or {}
    if #range < 2 then
        return 0
    end
    local want = math.max(range[1], math.min(range[2], 2 * model.length))
    -- (27/11 essai 1.3.3.9 : 0 m partout, la ligne lue allait jusque dans la culture de l'autre côté du chemin) :
    -- le plus long d'abord, puis plus court, jamais moins d'une longueur d'attelage
    local tries = { want }
    for _, len in ipairs({ 28, 20, model.length }) do
        if len < tries[#tries] and len >= model.length then
            table.insert(tries, len)
        end
    end
    -- (27/11, essai 1.3.4.3 : (741,-89) cap 112°, 0 m : la ligne traversait le chemin jusqu'à la culture d'en face)
    -- le tracteur vient de la route : la ligne droite peut commencer sur elle, rien n'est lu au-delà
    local road = ADHeaderFlow.yardRoadAlong ~= nil and ADHeaderFlow.yardRoadAlong(x, z, -dx, -dz, tries[1] + model.length) or nil
    if road ~= nil and road < tries[1] then
        local roadTries = {}
        for _, len in ipairs(tries) do
            if len < road then
                table.insert(roadTries, len)
            end
        end
        table.insert(roadTries, 1, road)
        tries = roadTries
    end
    for _, len in ipairs(tries) do
        local far = len + model.length
        if road ~= nil then
            far = math.min(far, road)
        end
        local ok = true
        local along = model.length
        while ok and along <= far + 0.001 do
            for _, across in ipairs({ -ADHeaderFlow.YARD_HALF_WIDTH, 0, ADHeaderFlow.YARD_HALF_WIDTH }) do
                local px, pz = toWorld(x, z, dx, dz, across, -along)
                if (ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(px, pz))
                    or (onField(px, pz) and not ADHeaderFlow.isBareFieldOk(px, pz))
                    or ADHeaderFlow.isWater(px, pz, groundY(px, pz)) then
                    ok = false
                    break
                end
            end
            along = along + 2
        end
        if ok and far > model.length + 0.5 then
            local cx, cz = toWorld(x, z, dx, dz, 0, -(model.length + far) / 2)
            local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
            if yield ~= nil and yield.overlapHit ~= nil then
                local ignored = yield.overlapIgnoreVehicle
                yield.overlapIgnoreVehicle = job.header
                ok = not yield:overlapHit(cx, groundY(cx, cz) + 1.8, cz, MathUtil.getYRotationFromDirection(dx, dz),
                    ADHeaderFlow.YARD_HALF_WIDTH, 1.5, (far - model.length) / 2)
                yield.overlapIgnoreVehicle = ignored
            end
        end
        if ok then
            return len
        end
    end
    return 0
end

-- places hors de la route autour de (cx, cz) ; refDx, refDz : sens de la route en arrivant (nil : aucun)
-- { { x, z, dirX, dirZ, d }, ... } (vide : aucune) ; 2e valeur : raisons des refus comptées
-- (26/11) place dans le champ déjà essayée (job.rejected), FIELD_APART m autour
local function fieldRejected(job, x, z)
    for _, r in ipairs(job.rejected or {}) do
        if MathUtil.vector2Length(r.x - x, r.z - z) < ADHeaderFlow.FIELD_APART then
            return true
        end
    end
    return false
end

-- inField (26/11) : places dans le champ à récolter (le point suivi du tracteur dans ce champ)
function ADHeaderFlow.findYardSpots(t, job, cx, cz, refDx, refDz, inField)
    local spots, refused = {}, {}
    local model = ADHeaderFlow.trainModel(t, job.trailer, job.header)
    if model == nil then
        refused["attelage inconnu"] = 1
        return spots, refused
    end
    -- (26/11 soir) dans le champ : seulement les places où le cadre regarde l'intérieur du champ
    local facing = inField and ADHeaderFlow.FIELD_FACING and ADHeaderFlow.isTargetField ~= nil
    local radius = inField and (facing and ADHeaderFlow.FIELD_FACING_RADIUS or ADHeaderFlow.FIELD_RADIUS) or ADHeaderFlow.YARD_RADIUS
    local segs = laneSegments(cx, cz, radius + model.length + 20)
    local minEdge = facing and fieldMinEdge(job) or 0
    local function refuse(why)
        why = tostring(why)
        refused[why] = (refused[why] or 0) + 1
    end
    -- (26/11) points du réseau autour de la recherche, lus une fois (le réseau entier n'est plus parcouru à chaque place)
    local around = nil
    local function nearId(x, z)
        if around == nil then
            around = {}
            local all = ADGraphManager.getWayPoints ~= nil and ADGraphManager:getWayPoints() or nil
            local reach = radius + model.length + 60
            for _, wp in pairs(all or {}) do
                if wp.x ~= nil and wp.id ~= nil and math.abs(wp.x - cx) <= reach and math.abs(wp.z - cz) <= reach then
                    around[#around + 1] = wp
                end
            end
        end
        local best, bestD = nil, math.huge
        for _, wp in ipairs(around) do
            local d = MathUtil.vector2Length(wp.x - x, wp.z - z)
            if d < bestD then
                best, bestD = wp.id, d
            end
        end
        return best or nearestWayPointId(x, z)
    end
    local candidates = {}
    local step = inField and ADHeaderFlow.FIELD_STEP or ADHeaderFlow.YARD_STEP
    local headings = inField and (facing and ADHeaderFlow.FIELD_FACING_HEADINGS or ADHeaderFlow.FIELD_HEADINGS) or ADHeaderFlow.YARD_HEADINGS
    local maxChecks = inField and ADHeaderFlow.FIELD_CHECKS or ADHeaderFlow.YARD_CHECKS
    -- le point suivi du tracteur : hors de tout champ et de la culture (place hors de la route), ou dans le champ à
    -- récolter (place dans le champ)
    local function startOk(px, pz)
        if inField then
            return ADHeaderFlow.isTargetField(job, px, pz)
        end
        return not (ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(px, pz))
            and (not onField(px, pz) or ADHeaderFlow.isBareFieldOk(px, pz))
    end
    -- (26/11 soir) place hors de la route : d'abord là où il y a le plus d'espace libre autour (ni culture ni champ
    -- interdit), pas seulement au plus près du bout. Distance de chaque case de la grille à la première case prise.
    local openAt = nil
    if not inField and ADHeaderFlow.YARD_OPEN_GAIN > 0 then
        local n = math.floor((radius + ADHeaderFlow.YARD_OPEN_MAX) / step)
        local dist = {}
        local big = ADHeaderFlow.YARD_OPEN_MAX
        for i = -n, n do
            local row = {}
            dist[i] = row
            for j = -n, n do
                local ox, oz = cx + i * step, cz + j * step
                -- (27/11) les obstacles comptent aussi (serre vue par son toit), plus seulement la culture
                row[j] = (startOk(ox, oz) and not tallHit(t, job, ox, oz, 0, step / 2, step / 2)) and big or 0
            end
        end
        local diag = step * 1.4142
        local function relax(i, j, di, dj, cost)
            local row = dist[i + di]
            local v = row ~= nil and row[j + dj] or nil
            if v ~= nil and v + cost < dist[i][j] then
                dist[i][j] = v + cost
            end
        end
        for i = -n, n do
            for j = -n, n do
                relax(i, j, -1, 0, step); relax(i, j, 0, -1, step); relax(i, j, -1, -1, diag); relax(i, j, -1, 1, diag)
            end
        end
        for i = n, -n, -1 do
            for j = n, -n, -1 do
                relax(i, j, 1, 0, step); relax(i, j, 0, 1, step); relax(i, j, 1, 1, diag); relax(i, j, 1, -1, diag)
            end
        end
        openAt = function(ox, oz)
            local row = dist[math.floor(ox / step + 0.5)]
            return row ~= nil and row[math.floor(oz / step + 0.5)] or 0
        end
    end
    local rx = -radius
    while rx <= radius do
        local rz = -radius
        while rz <= radius do
            local d = MathUtil.vector2Length(rx, rz)
            local px, pz = cx + rx, cz + rz
            -- le point suivi du tracteur lui-même dans la culture, sur un champ ou sur la route : aucun cap ne va
            if d <= radius and startOk(px, pz) and laneDistance(segs, px, pz) >= ADHeaderFlow.YARD_LANE_CLEAR
                and not (inField and fieldRejected(job, px, pz)) then
                for k = 0, headings - 1 do
                    local a = 2 * math.pi * k / headings
                    local dx, dz = math.sin(a), math.cos(a)
                    local turn = 0
                    if refDx ~= nil then
                        turn = math.deg(math.acos(math.max(-1, math.min(1, dx * refDx + dz * refDz))))
                    end
                    local score = d + turn * ADHeaderFlow.YARD_TURN_COST
                    if openAt ~= nil then
                        score = score - openAt(rx, rz) * ADHeaderFlow.YARD_OPEN_GAIN
                    end
                    local keep = true
                    if facing then
                        -- au plus près du bord du champ (le moins de culture écrasée), puis au plus près du bout de la route
                        local edge, whyNot = fieldFacing(job, ADHeaderFlow.predictPose(model, px, pz, dx, dz), minEdge)
                        if edge == nil then
                            keep = false
                            refuse(whyNot)
                        else
                            score = edge + (whyNot or 0) * ADHeaderFlow.FIELD_SKEW_COST + d * ADHeaderFlow.FIELD_NEAR_COST + turn * 0.01
                        end
                    end
                    if keep then
                        table.insert(candidates, { x = cx + rx, z = cz + rz, dx = dx, dz = dz, d = d, score = score })
                    end
                end
            end
            rz = rz + step
        end
        rx = rx + step
    end
    table.sort(candidates, function(a, b) return a.score < b.score end)
    local checks = 0
    local tries = 0
    for _, c in ipairs(candidates) do
        local apart = true
        for _, s in ipairs(spots) do
            if MathUtil.vector2Length(s.x - c.x, s.z - c.z) < ADHeaderFlow.YARD_APART then
                apart = false
                break
            end
        end
        if apart then
            tries = tries + 1
            if inField and tries > ADHeaderFlow.FIELD_TRIES then
                break -- (26/11) calcul borné : une seule image du jeu
            end
            local ok, why = trainFree(t, job, model, segs, c.x, c.z, c.dx, c.dz, inField)
            if not ok then
                refuse(why)
            else
                checks = checks + 1
                if checks > maxChecks then
                    break
                end
                local pose = ADHeaderFlow.predictPose(model, c.x, c.z, c.dx, c.dz)
                ok, why = ADHeaderFlow.isSideFree(t, job.combine, job.header, pose, ADHeaderFlow.PREDICT_MARGIN)
                if ok and not inField then
                    ok, why = yardLeaveOk(t, job, model, c)
                end
                if ok and not inField then
                    ok, why = ADHeaderFlow.yardAxisOk(t, job, pose)
                end
                if ok and approachOnOtherField(job, pose) then
                    ok, why = false, "autre champ"
                end
                if ok and ADHeaderFlow.afterPickupOk ~= nil then
                    ok, why = ADHeaderFlow.afterPickupOk(t, job, pose, nil, nil, nil, ADHeaderFlow.PREDICT_MARGIN, nearId(pose.x, pose.z))
                end
                if ok then
                    local sx, sz = c.x, c.z
                    if facing then
                        -- la grille est large (FIELD_STEP m) : la même place glissée vers le bord du champ, au plus
                        -- près d'abord, tant que la moissonneuse garde la place de tourner
                        local k = ADHeaderFlow.FIELD_STEP - 1
                        while k >= 1 do
                            local nx, nz = c.x - pose.dirX * k, c.z - pose.dirZ * k
                            local near = ADHeaderFlow.predictPose(model, nx, nz, c.dx, c.dz)
                            if startOk(nx, nz) and fieldFacing(job, near, minEdge) ~= nil
                                and trainFree(t, job, model, segs, nx, nz, c.dx, c.dz, inField)
                                and ADHeaderFlow.isSideFree(t, job.combine, job.header, near, ADHeaderFlow.PREDICT_MARGIN)
                                and not approachOnOtherField(job, near) then
                                sx, sz = nx, nz
                                break
                            end
                            k = k - 1
                        end
                    end
                    local bdx, bdz, room, fit = c.dx, c.dz, nil, nil
                    if not inField and #ADHeaderFlow.YARD_ROOM > 0 then
                        -- (26/11 soir) même endroit, tous les caps : celui qui laisse le plus de place à la
                        -- moissonneuse devant le cadre (largeur et profondeur), pas le premier qui passe
                        local function roomOf(p)
                            local r = 0
                            for _, extra in ipairs(ADHeaderFlow.YARD_ROOM) do
                                if not ADHeaderFlow.isSideFree(t, job.combine, job.header, p, ADHeaderFlow.PREDICT_MARGIN + extra) then
                                    break
                                end
                                r = extra
                            end
                            return r
                        end
                        -- la moissonneuse arrive par le réseau : le couloir devant le cadre doit déboucher sur une
                        -- route, dans son sens, pour qu'elle se présente droit sans manœuvre
                        local reach = ADHeaderFlow.fieldSideDepth(job.combine)
                        local function alignOf(p)
                            local best = 0
                            for _, far in ipairs({ reach, reach + 8, reach + 16 }) do
                                local qx, qz = p.x - p.dirX * far, p.z - p.dirZ * far
                                local dist, ldx, ldz = laneDistance(segs, qx, qz)
                                if ldx ~= nil and dist < ADHeaderFlow.YARD_ALIGN_REACH then
                                    local v = math.abs(ldx * p.dirX + ldz * p.dirZ) * (1 - dist / ADHeaderFlow.YARD_ALIGN_REACH)
                                    best = math.max(best, v)
                                end
                            end
                            return best
                        end
                        room = roomOf(pose)
                        fit = room + alignOf(pose) * ADHeaderFlow.YARD_ALIGN_GAIN
                        for k = 0, headings - 1 do
                            local a = 2 * math.pi * k / headings
                            local dx, dz = math.sin(a), math.cos(a)
                            if (math.abs(dx - c.dx) > 0.01 or math.abs(dz - c.dz) > 0.01) then
                                local c2 = { x = c.x, z = c.z, dx = dx, dz = dz, d = c.d }
                                if trainFree(t, job, model, segs, c.x, c.z, dx, dz, inField) then
                                    local p2 = ADHeaderFlow.predictPose(model, c.x, c.z, dx, dz)
                                    if ADHeaderFlow.isSideFree(t, job.combine, job.header, p2, ADHeaderFlow.PREDICT_MARGIN)
                                        and yardLeaveOk(t, job, model, c2) and not approachOnOtherField(job, p2)
                                        and ADHeaderFlow.yardAxisOk(t, job, p2)
                                        and (ADHeaderFlow.afterPickupOk == nil
                                            or ADHeaderFlow.afterPickupOk(t, job, p2, nil, nil, nil, ADHeaderFlow.PREDICT_MARGIN, nearId(p2.x, p2.z))) then
                                        local r = roomOf(p2)
                                        local f = r + alignOf(p2) * ADHeaderFlow.YARD_ALIGN_GAIN
                                        if f > fit + 0.01 then
                                            bdx, bdz, room, fit = dx, dz, r, f
                                        end
                                    end
                                end
                            end
                        end
                    end
                    local straight = (not inField) and yardStraight(t, job, model, sx, sz, bdx, bdz) or nil
                    if room ~= nil and room <= 0 then
                        -- (27/11) « 0 m de marge » : la moissonneuse n'a pas la place de manœuvrer, place refusée
                        refuse("côté de la barre : 0 m de marge pour la moissonneuse")
                    else
                    table.insert(spots, { x = sx, z = sz, dirX = bdx, dirZ = bdz, d = c.d, room = room, fit = fit, order = #spots, straight = straight })
                    if #spots >= ADHeaderFlow.YARD_SPOTS * (room ~= nil and 2 or 1) then
                        break
                    end
                    end
                else
                    refuse("côté de la barre : " .. tostring(why))
                end
            end
        end
    end
    -- hors de la route : d'abord la place qui laisse le plus de marge à la moissonneuse
    if not inField and #spots > 1 and spots[1].room ~= nil then
        table.sort(spots, function(a, b)
            local ka = a.d - a.room * ADHeaderFlow.YARD_FIT_GAIN - (a.fit - a.room)
            local kb = b.d - b.room * ADHeaderFlow.YARD_FIT_GAIN - (b.fit - b.room)
            -- (27/11) sans ligne droite de fin de pose, la remorque arrive de biais : ces places passent après
            ka = ka + ((a.straight or 1) > 0 and 0 or ADHeaderFlow.YARD_NO_STRAIGHT_COST)
            kb = kb + ((b.straight or 1) > 0 and 0 or ADHeaderFlow.YARD_NO_STRAIGHT_COST)
            if math.abs(ka - kb) > 0.01 then return ka < kb end
            return a.order < b.order
        end)
        while #spots > ADHeaderFlow.YARD_SPOTS do
            table.remove(spots)
        end
    end
    return spots, refused
end

local function refusedText(refused)
    local list = {}
    for why, n in pairs(refused or {}) do
        table.insert(list, { why = why, n = n })
    end
    table.sort(list, function(a, b) return a.n > b.n end)
    local parts = {}
    for i = 1, math.min(5, #list) do
        table.insert(parts, string.format("%s x%d", list[i].why, list[i].n))
    end
    return #parts > 0 and table.concat(parts, ", ") or "aucune place essayée"
end

local function spotsText(spots)
    local parts = {}
    for _, s in ipairs(spots) do
        table.insert(parts, string.format("(%.0f, %.0f) cap %.0f° à %.0f m%s", s.x, s.z, math.deg(math.atan2(s.dirX, s.dirZ)), s.d,
            (s.room ~= nil and string.format(", %d m de marge pour la moissonneuse, alignement %.0f", s.room, (s.fit or 0) - s.room) or "")
            .. (s.straight ~= nil and string.format(", fin de pose droite %d m", s.straight) or "")))
    end
    return table.concat(parts, " ; ")
end

-- le tracteur va aux places, une par une
local function startYardPlace(mode, job, spots)
    local t = mode.vehicle
    job.yardTried = true
    job.yardSpots = nil
    job.yardList = spots -- (27/11) gardées : si la place prise ne va pas une fois posée, les autres d'abord
    -- (27/11) trajet de la moissonneuse jusqu'au départ du plan calculé d'avance (AutonomousHeaderPlanStart.lua)
    job.accessPath = spots[1] ~= nil and spots[1].access or nil
    job.backIn = nil
    AutonomousMode.message(t, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerYard")
    mode.headerStage = "yard"
    local task = ADHeaderPlaceTask:new(t, job.combine, job.header, job.trailer, spots)
    -- le trajet de la moissonneuse suit la place que le tracteur essaie
    task.onSpot = function(spot)
        job.accessPath = spot.access
    end
    task.align = true -- (27/11) fin de pose alignée (ADHeaderPlaceTask:startAlign)
    -- (27/11, essai 1.3.4.4) point de la route quitté pour aller à la place : la sortie à vide y revient
    local rx, _, rz = getWorldTranslation(t.components[1].node)
    job.yardRoad = { x = rx, z = rz }
    task.job = job
    task.label = "va poser la remorque hors de la route"
    task.i18n = "$l10n_AD_task_autonomous_headerYard;"
    mode.headerTask = task
    t.ad.taskModule:addTask(task)
end

-- (27/11) d'abord le trajet de la moissonneuse jusqu'au départ du plan, place par place (AutonomousHeaderPlanStart.lua)
local function startYard(mode, job, spots)
    job.yardTried = true
    job.yardSpots = nil
    if ADHeaderFlow.startYardAccess ~= nil then
        local ok, started = FarmPilotCall(ADHeaderFlow.startYardAccess, mode, job, spots)
        if ok and started then
            return
        end
    end
    startYardPlace(mode, job, spots)
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11) Dernier recours : place dans le champ à récolter
-- ------------------------------------------------------------------------------------------------------------
-- (x, z) est permis pour un trajet de la remorque porte-barre ou de la moissonneuse vers sa barre : partout sauf sur
-- la terre d'un autre champ de la carte que celui à récolter ; les premiers mètres autour du départ restent permis
function ADHeaderFlow.fieldArea(job, v)
    local sx, sz = nil, nil
    if v ~= nil and v.components ~= nil and v.components[1] ~= nil then
        local wx, _, wz = getWorldTranslation(v.components[1].node)
        sx, sz = wx, wz
    end
    return function(x, z)
        if not ADHeaderFlow.isOtherField(job, x, z) or ADHeaderFlow.isBareFieldOk(x, z) then
            return true
        end
        return sx ~= nil and MathUtil.vector2Length(x - sx, z - sz) < ADHeaderFlow.FIELD_NEAR_START
    end
end

-- la culture du champ à récolter ne compte pas en (x, z)
function ADHeaderFlow.fieldCropFree(job)
    return function(x, z)
        return ADHeaderFlow.isTargetField(job, x, z)
    end
end

-- règles du trajet de la moissonneuse vers sa barre posée sur la remorque (Modes/AutonomousHeader.lua,
-- startFetchAttach ; lues par Tasks/FetchToolTask.lua) : jamais sur un autre champ ; remorque dans le champ à
-- récolter : sa culture ne compte pas
function ADHeaderFlow.fetchRules(task, job)
    if not ADHeaderFlow.FIELD_SPOT or task == nil or job == nil or job.phase ~= "deliver"
        or ADHeaderFlow.hasTargetField == nil or not ADHeaderFlow.hasTargetField(job) then
        return
    end
    task.area = ADHeaderFlow.fieldArea(job, job.combine)
    -- (lu sur place aussi : la remorque est dans le champ même si job.inField a été perdu)
    if job.inField or job.yardCropOk or ADHeaderFlow.parkedInField(job, job.trailer) then
        task.cropFree = ADHeaderFlow.fieldCropFree(job)
    elseif job.combine ~= nil and job.combine.ad ~= nil then
        job.combine.ad.fpCropFree = nil -- remorque ressortie du champ : la culture compte de nouveau
    end
end

-- v est dans le champ à récolter (champ connu seulement)
function ADHeaderFlow.inTargetField(job, v)
    if job == nil or v == nil or v.components == nil or v.components[1] == nil or v.components[1].node == nil
        or ADHeaderFlow.hasTargetField == nil or not ADHeaderFlow.hasTargetField(job) then
        return false
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    return ADHeaderFlow.isTargetField(job, x, z)
end

-- v est posé dans le champ à récolter, hors du réseau (un chemin du réseau qui traverse la terre du champ ne compte
-- pas : de là il repart par le réseau comme d'habitude)
function ADHeaderFlow.parkedInField(job, v)
    if not ADHeaderFlow.inTargetField(job, v) then
        return false
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    local id = nearestWayPointId(x, z)
    local wp = id ~= nil and ADGraphManager:getWayPointById(id) or nil
    return wp == nil or MathUtil.vector2Length(wp.x - x, wp.z - z) > ADHeaderFlow.FIELD_OFF_ROAD
end

-- barre attelée dans le champ à récolter : la moissonneuse rejoint le début de son plan d'où elle est, la culture de
-- son champ ne compte pas pendant FIELD_START_TIME ms au plus
if ADFrontFlow ~= nil and ADFrontFlow.afterFetch ~= nil then
    local baseAfterFetch = ADFrontFlow.afterFetch
    function ADFrontFlow.afterFetch(mode, tool)
        local v = mode.vehicle
        local job = v.ad ~= nil and v.ad.fpHeaderJob or nil
        if ADHeaderFlow.FIELD_SPOT and job ~= nil and job.combine == v and job.header == tool and tool ~= nil then
            local ok, inside = FarmPilotCall(ADHeaderFlow.inTargetField, job, v)
            if ok and inside and (job.inField or ADHeaderFlow.parkedInField(job, job.trailer)) then
                v.ad.fpCropFree = { fn = ADHeaderFlow.fieldCropFree(job), job = job, untilTime = (g_time or 0) + ADHeaderFlow.FIELD_START_TIME }
            end
        end
        return baseAfterFetch(mode, tool)
    end
end

-- places dans le champ à récolter autour de (cx, cz), sens d'arrivée (fx, fz) : liste (vide : aucune), refus
local function findFieldSpots(t, job, cx, cz, fx, fz)
    -- le côté du cadre est jugé comme il le sera une fois la remorque dans le champ
    local before = job.inField
    job.inField = true
    local ok, spots, refused = FarmPilotCall(ADHeaderFlow.findYardSpots, t, job, cx, cz, fx, fz, true)
    job.inField = before
    if not ok then
        log("%s : ERREUR places dans le champ à récolter : %s", nameOf(t), tostring(spots))
        return {}, {}
    end
    return spots, refused
end

-- le tracteur va aux places dans le champ à récolter, une par une
local function startFieldSpot(mode, job, spots)
    local t = mode.vehicle
    job.fieldSpots = nil
    job.inField = true
    job.backIn = nil
    t.ad.fpCropFree = { fn = ADHeaderFlow.fieldCropFree(job), job = job, untilTime = (g_time or 0) + ADHeaderFlow.FIELD_HOLD_TIME }
    AutonomousMode.message(t, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerInField")
    mode.headerStage = "yard"
    -- (28/11, essai 1.4.0.0 champ 7 : place (-394, -49) cap -23° à 9 m du bout de la route, le tracteur y est entré
    -- tout droit cap opposé : remorque à l'envers, cadre côté culture, la Lexion a attelé dos au champ) : fin de pose
    -- en ligne droite dans le champ, dans le sens de la place ; arrivée à l'envers refusée (ADHeaderPlaceTask)
    for _, sp in ipairs(spots) do
        if sp.straight == nil and sp.dirX ~= nil then
            for _, len in ipairs(ADHeaderFlow.FIELD_STRAIGHT) do
                local ok = true
                local along = 0
                while ok and along <= len + 0.001 do
                    if not ADHeaderFlow.isTargetField(job, sp.x - sp.dirX * along, sp.z - sp.dirZ * along) then
                        ok = false
                    end
                    along = along + 2
                end
                if ok then
                    sp.straight = len
                    break
                end
            end
        end
    end
    local task = ADHeaderPlaceTask:new(t, job.combine, job.header, job.trailer, spots)
    task.checkHeading = true
    task.label = "va poser la remorque dans le champ à récolter"
    task.i18n = "$l10n_AD_task_autonomous_headerInField;"
    task.area = ADHeaderFlow.fieldArea(job, t)
    mode.headerTask = task
    t.ad.taskModule:addTask(task)
end

local function fieldSpotAllowed(job)
    return ADHeaderFlow.FIELD_SPOT and job.phase == "deliver" and not job.fieldSpotTried
        and ADHeaderFlow.hasTargetField ~= nil and ADHeaderFlow.hasTargetField(job)
end
ADHeaderFlow.fieldSpotAllowed = fieldSpotAllowed

-- la remorque est déjà dans le champ à récolter et l'endroit ne va pas (côté du cadre encombré, ou la moissonneuse
-- n'arrive pas jusqu'à la barre) : elle n'en ressort pas en ligne droite à travers la culture. Autre place dans le
-- champ, FIELD_MOVES fois au plus (trajet calculé) ; sinon elle reste là et la moissonneuse vient la prendre.
local function fieldMoveOn(mode, job, why, plain)
    local t = mode.vehicle
    local text = plain and tostring(why) or string.format("côté de la barre encombré (%s)", tostring(why))
    job.inField = true
    job.backIn = nil
    job.fieldSpots = nil
    ADHeaderFlow.rejectSpot(job, t)
    if (job.fieldMoves or 0) < ADHeaderFlow.FIELD_MOVES then
        job.fieldMoves = (job.fieldMoves or 0) + 1
        local x, _, z = getWorldTranslation(refNode(t))
        local fx, _, fz = localDirectionToWorld(refNode(t), 0, 0, 1)
        local spots, refused = findFieldSpots(t, job, x, z, fx, fz)
        if #spots > 0 then
            log("%s : %s, autre place dans le champ à récolter : %s", nameOf(t), text, spotsText(spots))
            startFieldSpot(mode, job, spots)
            return true
        end
        log("%s : %s, pas d'autre place dans le champ à récolter à moins de %.0f m (%s)", nameOf(t), text, ADHeaderFlow.FIELD_RADIUS, refusedText(refused))
    end
    log("%s : %s, la remorque reste dans le champ à récolter", nameOf(t), text)
    AutonomousMode.message(t, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_headerSideBlocked")
    return false
end

-- arrivé, côté de la barre encombré (AutonomousHeaderSpot.lua, moveOn) ; true : le tracteur va poser la remorque
-- dans le champ à récolter
function ADHeaderFlow.fieldSpotTry(mode, job, why)
    if not fieldSpotAllowed(job) then
        return false
    end
    job.fieldSpotTried = true
    local t = mode.vehicle
    local x, _, z = getWorldTranslation(refNode(t))
    local cx, cz = x, z
    if job.fieldSpot ~= nil then
        cx, cz = job.fieldSpot.x, job.fieldSpot.z
    end
    local fx, _, fz = localDirectionToWorld(refNode(t), 0, 0, 1)
    local spots, refused = findFieldSpots(t, job, cx, cz, fx, fz)
    if #spots == 0 then
        log("%s : %s, pas de place dans le champ à récolter à moins de %.0f m (%s)", nameOf(t), tostring(why), ADHeaderFlow.FIELD_RADIUS, refusedText(refused))
        return false
    end
    job.spotMoves = (job.spotMoves or 0) + 1
    log("%s : %s, remorque posée dans le champ à récolter : %s", nameOf(t), tostring(why), spotsText(spots))
    startFieldSpot(mode, job, spots)
    return true
end

-- route coupée YARD_LEAD m avant le point le plus proche de la place (x, z) ; rend les m coupés
local function cutRouteBefore(wayPoints, current, x, z)
    local n = #wayPoints
    local minIndex = math.max(2, (current or 1) + ADHeaderFlow.MIN_AHEAD)
    local k, bestD = n, math.huge
    for i = minIndex, n do
        local d = MathUtil.vector2Length(wayPoints[i].x - x, wayPoints[i].z - z)
        if d < bestD then
            k, bestD = i, d
        end
    end
    local cut = k
    local back = 0
    while cut > minIndex and back < ADHeaderFlow.YARD_LEAD do
        back = back + MathUtil.vector2Length(wayPoints[cut].x - wayPoints[cut - 1].x, wayPoints[cut].z - wayPoints[cut - 1].z)
        cut = cut - 1
    end
    local fromEnd = 0
    for i = n, cut + 1, -1 do
        fromEnd = fromEnd + MathUtil.vector2Length(wayPoints[i].x - wayPoints[i - 1].x, wayPoints[i].z - wayPoints[i - 1].z)
        wayPoints[i] = nil
    end
    return fromEnd
end

-- au départ, rien le long de la route ni hors de la route (AutonomousHeaderSpot.lua, checkRouteStop), avant toute
-- marche arrière de la remorque ; true : place trouvée dans le champ à récolter, la route est coupée avant elle
function ADHeaderFlow.fieldOnRoute(mode, job, wayPoints, current)
    if not fieldSpotAllowed(job) then
        return false
    end
    job.fieldSpotTried = true
    local t = mode.vehicle
    local n = #wayPoints
    local e = wayPoints[n]
    local rdx, rdz = unit(e.x - wayPoints[n - 1].x, e.z - wayPoints[n - 1].z)
    local spots, refused = findFieldSpots(t, job, e.x, e.z, rdx, rdz)
    if #spots == 0 then
        log("%s : pas de place dans le champ à récolter à moins de %.0f m du bout (%s)", nameOf(t), ADHeaderFlow.FIELD_RADIUS, refusedText(refused))
        return false
    end
    job.fieldSpot = job.fieldSpot or { x = e.x, z = e.z }
    local fromEnd = cutRouteBefore(wayPoints, current, spots[1].x, spots[1].z)
    job.fieldSpots = spots
    mode.headerStopBefore = fromEnd
    log("%s : rien de dégagé au bord du champ, remorque posée dans le champ à récolter : %s ; arrêt %.0f m avant le bout, puis y va",
        nameOf(t), spotsText(spots), fromEnd)
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Au départ : rien le long de la route (AutonomousHeaderSpot.lua, checkRouteStop)
-- ------------------------------------------------------------------------------------------------------------
-- true : place trouvée, la route est coupée avant elle (le tracteur y va en arrivant)
-- (26/11 soir) Place hors de la route : couloir court pour la moissonneuse devant le cadre (YARD_SHORT, comme dans le
-- champ) ; aucune place sans toucher de culture : nouvelle recherche où ce couloir peut mordre le bord du champ à
-- récolter (YARD_TARGET_CROP), la remorque elle-même reste hors de toute culture. false = comme avant.
ADHeaderFlow.YARD_SHORT = true
ADHeaderFlow.YARD_TARGET_CROP = true
local baseFindYardSpots = ADHeaderFlow.findYardSpots
function ADHeaderFlow.findYardSpots(t, job, cx, cz, refDx, refDz, inField)
    if inField or job == nil then
        return baseFindYardSpots(t, job, cx, cz, refDx, refDz, inField)
    end
    job.yardShort = ADHeaderFlow.YARD_SHORT or nil
    job.yardCropOk = nil
    local spots, refused = baseFindYardSpots(t, job, cx, cz, refDx, refDz, inField)
    if #spots == 0 and ADHeaderFlow.YARD_TARGET_CROP and job.phase == "deliver"
        and ADHeaderFlow.hasTargetField ~= nil and ADHeaderFlow.hasTargetField(job) then
        job.yardCropOk = true
        local more, moreRefused = baseFindYardSpots(t, job, cx, cz, refDx, refDz, inField)
        if #more > 0 then
            log("%s : aucune place hors de la route sans toucher la culture (%s) : la moissonneuse mordra le bord du champ à récolter pour prendre sa barre",
                nameOf(t), refusedText(refused))
            return more, moreRefused
        end
        job.yardCropOk = nil
    end
    if #spots == 0 then
        job.yardShort = nil
    end
    return spots, refused
end

function ADHeaderFlow.yardOnRoute(mode, job, wayPoints, current)
    if not ADHeaderFlow.YARD or job.phase ~= "deliver" or job.yardTried then
        return false
    end
    local t = mode.vehicle
    local n = #wayPoints
    local e = wayPoints[n]
    local rdx, rdz = unit(e.x - wayPoints[n - 1].x, e.z - wayPoints[n - 1].z)
    local spots, refused = ADHeaderFlow.findYardSpots(t, job, e.x, e.z, rdx, rdz)
    if #spots == 0 then
        job.yardTried = true -- (pas la peine de chercher de nouveau en arrivant)
        log("%s : pas de place hors de la route à moins de %.0f m du bout (%s)", nameOf(t), ADHeaderFlow.YARD_RADIUS, refusedText(refused))
        return false
    end
    job.fieldSpot = job.fieldSpot or { x = e.x, z = e.z }
    -- point de route le plus proche de la 1re place, puis YARD_LEAD m avant
    local first = spots[1]
    local minIndex = math.max(2, (current or 1) + ADHeaderFlow.MIN_AHEAD)
    local k, bestD = n, math.huge
    for i = minIndex, n do
        local d = MathUtil.vector2Length(wayPoints[i].x - first.x, wayPoints[i].z - first.z)
        if d < bestD then
            k, bestD = i, d
        end
    end
    local cut = k
    local back = 0
    while cut > minIndex and back < ADHeaderFlow.YARD_LEAD do
        back = back + MathUtil.vector2Length(wayPoints[cut].x - wayPoints[cut - 1].x, wayPoints[cut].z - wayPoints[cut - 1].z)
        cut = cut - 1
    end
    local fromEnd = 0
    for i = n, cut + 1, -1 do
        fromEnd = fromEnd + MathUtil.vector2Length(wayPoints[i].x - wayPoints[i - 1].x, wayPoints[i].z - wayPoints[i - 1].z)
        wayPoints[i] = nil
    end
    job.yardSpots = spots
    mode.headerStopBefore = fromEnd
    log("%s : rien de dégagé le long de la route, place hors de la route près du bout : %s ; arrêt %.0f m avant le bout, puis y va",
        nameOf(t), spotsText(spots), fromEnd)
    return true
end

-- arrivé au bout de la route coupée : il va à la place hors de la route
local baseOnArrival = ADHeaderFlow.onArrival
function ADHeaderFlow.onArrival(mode, job)
    if job.yardSpots ~= nil and not job.yardTried and job.phase == "deliver" then
        log("%s : va poser la remorque hors de la route", nameOf(mode.vehicle))
        startYard(mode, job, job.yardSpots)
        return true
    end
    -- (26/11) arrivé au bout de la route coupée : il va à la place dans le champ à récolter
    if job.fieldSpots ~= nil and job.phase == "deliver" then
        log("%s : va poser la remorque dans le champ à récolter", nameOf(mode.vehicle))
        job.spotMoves = (job.spotMoves or 0) + 1
        startFieldSpot(mode, job, job.fieldSpots)
        return true
    end
    return baseOnArrival(mode, job)
end

-- arrivé, côté de la barre encombré : place hors de la route d'abord (une fois), puis comme avant
local baseMoveOn = ADHeaderFlow.moveOn
function ADHeaderFlow.moveOn(mode, job, why, plain)
    -- (26/11) tracteur ou remorque déjà dans le champ à récolter : pas de départ en ligne droite vers le réseau
    if ADHeaderFlow.FIELD_SPOT and job.phase == "deliver"
        and (ADHeaderFlow.parkedInField(job, mode.vehicle) or ADHeaderFlow.parkedInField(job, job.trailer)) then
        return fieldMoveOn(mode, job, why, plain)
    end
    job.inField = nil -- (26/11) la place dans le champ à récolter n'a pas été gardée : règles habituelles
    if job.fieldSpots ~= nil then
        -- places calculées de loin jamais atteintes (bloqué avant) : elles seront recalculées d'où il est
        job.fieldSpots = nil
        job.fieldSpotTried = nil
    end
    local hold = mode.vehicle.ad.fpCropFree
    if hold ~= nil then
        -- resté hors du champ à récolter : sa culture compte de nouveau ; dedans : gardé jusqu'à ce qu'il en soit sorti
        local hx, _, hz = getWorldTranslation(refNode(mode.vehicle))
        if hold.fn(hx, hz) then
            hold.entered = true
        elseif not hold.entered then
            mode.vehicle.ad.fpCropFree = nil
        end
    end
    -- (27/11, essai 1.3.3.9 : côté du cadre encombré à la 1re place, le tracteur est parti faire 559 m de demi-tour
    -- par le réseau alors que 2 autres places étaient à quelques mètres) : les places hors de la route suivantes d'abord
    if job.phase == "deliver" and job.yardList ~= nil then
        local list = job.yardList
        job.yardList = nil
        local x, _, z = getWorldTranslation(refNode(mode.vehicle))
        local k, best = nil, math.huge
        for i, s in ipairs(list) do
            local d = MathUtil.vector2Length(s.x - x, s.z - z)
            if d < best then
                k, best = i, d
            end
        end
        local rest = {}
        for i = (k or 0) + 1, #list do
            table.insert(rest, list[i])
        end
        if #rest > 0 then
            log("%s : côté de la barre encombré (%s), place hors de la route suivante : %s", nameOf(mode.vehicle), tostring(why), spotsText(rest))
            startYard(mode, job, rest)
            return true
        end
    end
    if ADHeaderFlow.YARD and job.phase == "deliver" and not job.yardTried
        and (job.spotMoves or 0) < ADHeaderFlow.SPOT_MOVES then
        local t = mode.vehicle
        local x, _, z = getWorldTranslation(refNode(t))
        local cx, cz = x, z
        if job.fieldSpot ~= nil then
            cx, cz = job.fieldSpot.x, job.fieldSpot.z
        end
        local fx, _, fz = localDirectionToWorld(refNode(t), 0, 0, 1)
        local spots, refused = ADHeaderFlow.findYardSpots(t, job, cx, cz, fx, fz)
        job.yardTried = true
        local text = plain and tostring(why) or string.format("côté de la barre encombré (%s)", tostring(why))
        if #spots > 0 then
            ADHeaderFlow.rejectSpot(job, t)
            job.spotMoves = (job.spotMoves or 0) + 1
            log("%s : %s, place hors de la route près du bout : %s", nameOf(t), text, spotsText(spots))
            startYard(mode, job, spots)
            return true
        end
        log("%s : %s, pas de place hors de la route à moins de %.0f m (%s)", nameOf(t), text, ADHeaderFlow.YARD_RADIUS, refusedText(refused))
    end
    return baseMoveOn(mode, job, why, plain)
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11) Départ du tracteur d'un chemin en cul-de-sac
-- ------------------------------------------------------------------------------------------------------------
-- Champ 80 : barre prise, le tracteur est le nez vers le bout d'un chemin sans issue, sa route de retour repart
-- derrière lui. Il fait demi-tour par l'entrée du champ à récolter (le contournement d'AutoDrive le calcule) : la
-- culture de CE champ ne compte pas pour lui pendant DEAD_END_TIME ms au plus, ou jusqu'à ce qu'il en soit ressorti.
-- Jamais par un autre champ (règle Strict d'AutoDrive, inchangée).
ADHeaderFlow.DEAD_END_TURN = true
ADHeaderFlow.DEAD_END_RANGE = 200     -- m : un point du réseau devant lui plus loin que ça = le chemin continue
ADHeaderFlow.DEAD_END_NODES = 400     -- points du réseau suivis au plus
ADHeaderFlow.DEAD_END_NEAR = 6        -- m au plus entre le tracteur et le réseau
ADHeaderFlow.DEAD_END_ALIGN = 0.7     -- cosinus au moins entre son cap et la route (± 45°) : il est SUR la route
ADHeaderFlow.DEAD_END_TIME = 180000   -- ms

-- le tracteur est sur le réseau et aucun point devant lui ne mène à plus de DEAD_END_RANGE m
function ADHeaderFlow.atDeadEnd(t)
    local ref = refNode(t)
    local x, _, z = getWorldTranslation(ref)
    local fx, _, fz = localDirectionToWorld(ref, 0, 0, 1)
    local startId = nearestWayPointId(x, z)
    local start = startId ~= nil and ADGraphManager:getWayPointById(startId) or nil
    if start == nil or MathUtil.vector2Length(start.x - x, start.z - z) > ADHeaderFlow.DEAD_END_NEAR then
        return false
    end
    -- il est sur l'axe d'une liaison de ce point (posé hors de la route à côté d'une route qui continue : non)
    local aligned = false
    local function along(ax, az, bx, bz)
        local dx, dz = unit(bx - ax, bz - az)
        if dx ~= nil and math.abs(dx * fx + dz * fz) >= ADHeaderFlow.DEAD_END_ALIGN then
            aligned = true
        end
    end
    for _, outId in pairs(start.out or {}) do
        local o = ADGraphManager:getWayPointById(outId)
        if o ~= nil then
            along(start.x, start.z, o.x, o.z)
        end
    end
    for _, inId in pairs(start.incoming or {}) do
        local o = ADGraphManager:getWayPointById(inId)
        if o ~= nil then
            along(o.x, o.z, start.x, start.z)
        end
    end
    if not aligned then
        return false
    end
    local seen = { [startId] = true }
    local queue = {}
    for _, outId in pairs(start.out or {}) do
        local o = ADGraphManager:getWayPointById(outId)
        if o ~= nil and (o.x - x) * fx + (o.z - z) * fz > 1 then
            seen[outId] = true
            table.insert(queue, o)
        end
    end
    local head, count = 1, 0
    while queue[head] ~= nil do
        local wp = queue[head]
        head = head + 1
        count = count + 1
        if count > ADHeaderFlow.DEAD_END_NODES or MathUtil.vector2Length(wp.x - x, wp.z - z) > ADHeaderFlow.DEAD_END_RANGE then
            return false
        end
        for _, outId in pairs(wp.out or {}) do
            if not seen[outId] then
                seen[outId] = true
                local o = ADGraphManager:getWayPointById(outId)
                if o ~= nil then
                    table.insert(queue, o)
                end
            end
        end
    end
    return true
end

-- barre prise, le tracteur repart avec la remorque vide
function ADHeaderFlow.deadEndLeave(mode, job)
    local t = mode.vehicle
    local hold = t.ad.fpCropFree
    if hold ~= nil and hold.job == job then
        -- remorque posée dans le champ à récolter : il en ressort, DEAD_END_TIME ms au plus à partir de maintenant
        hold.untilTime = (g_time or 0) + ADHeaderFlow.DEAD_END_TIME
        return
    end
    t.ad.fpCropFree = nil -- (reste d'un travail d'avant)
    if not ADHeaderFlow.DEAD_END_TURN or ADHeaderFlow.hasTargetField == nil
        or not ADHeaderFlow.hasTargetField(job) or not ADHeaderFlow.atDeadEnd(t) then
        return
    end
    t.ad.fpCropFree = { fn = ADHeaderFlow.fieldCropFree(job), job = job, untilTime = (g_time or 0) + ADHeaderFlow.DEAD_END_TIME }
    log("%s : chemin en cul-de-sac, demi-tour par l'entrée du champ à récolter permis (sa culture ne compte pas pendant %.0f s)",
        nameOf(t), ADHeaderFlow.DEAD_END_TIME / 1000)
end

-- travail fini ou annulé : la culture compte de nouveau pour le tracteur et la moissonneuse
if ADHeaderFlow.endJob ~= nil then
    local baseEndJob = ADHeaderFlow.endJob
    function ADHeaderFlow.endJob(job)
        if job ~= nil then
            for _, v in ipairs({ job.tractor, job.combine }) do
                if v ~= nil and v.ad ~= nil and v.ad.fpCropFree ~= nil and v.ad.fpCropFree.job == job then
                    v.ad.fpCropFree = nil
                end
            end
        end
        return baseEndJob(job)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11 soir) Tracteur enfermé : aucun trajet ne part de là
-- ------------------------------------------------------------------------------------------------------------
-- un objet fixe juste devant le tracteur et de la place derrière la remorque : recul droit et court, une fois par
-- amenée, puis les places sont cherchées de nouveau d'où il est. true : il recule
function ADHeaderFlow.unblockStart(mode, job)
    local t = mode.vehicle
    if job.unblockTried or job.phase ~= "deliver" or ADFrontBackOffTask == nil or #ADHeaderFlow.UNBLOCK_BACK == 0 then
        return false
    end
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield == nil or yield.overlapHitStatic == nil or yield.overlapHit == nil then
        return false
    end
    local node = refNode(t)
    local x, _, z = getWorldTranslation(node)
    local fx, _, fz = localDirectionToWorld(node, 0, 0, 1)
    local dx, dz = unit(fx, fz)
    if dx == nil then
        return false
    end
    local ry = MathUtil.getYRotationFromDirection(dx, dz)
    local ahead = ADHeaderFlow.UNBLOCK_AHEAD
    local ax, az = toWorld(x, z, dx, dz, 0, ADHeaderFlow.YARD_FRONT + ahead / 2)
    if not yield:overlapHitStatic(ax, groundY(ax, az) + 1.8, az, ry, ADHeaderFlow.YARD_HALF_WIDTH, 1.5, ahead / 2) then
        return false -- rien devant lui : ce n'est pas ça qui manque
    end
    local what = yield.overlapHitName
    local model = ADHeaderFlow.trainModel(t, job.trailer, job.header)
    local rear = model ~= nil and model.length or 12
    for _, back in ipairs(ADHeaderFlow.UNBLOCK_BACK) do
        local bx, bz = toWorld(x, z, dx, dz, 0, -(rear + 0.5 + back / 2))
        local ignored = yield.overlapIgnoreVehicle
        yield.overlapIgnoreVehicle = job.header
        local hit = yield:overlapHit(bx, groundY(bx, bz) + 1.8, bz, ry, ADHeaderFlow.YARD_HALF_WIDTH, 1.5, back / 2)
        yield.overlapIgnoreVehicle = ignored
        if not hit then
            job.unblockTried = true
            log("%s : enfermé (« %s » à moins de %.0f m devant lui), recule tout droit de %.0f m puis cherche de nouveau une place",
                nameOf(t), tostring(what or "objet fixe"), ADHeaderFlow.YARD_FRONT + ahead, back)
            mode.headerStage = "unblock"
            mode.headerTask = ADFrontBackOffTask:new(t, back, false, nil)
            t.ad.taskModule:addTask(mode.headerTask)
            return true
        end
    end
    log("%s : enfermé (« %s » devant lui), pas la place de reculer derrière la remorque", nameOf(t), tostring(what or "objet fixe"))
    return false
end

-- recul fini : places cherchées de nouveau d'où il est, sinon il attend là
function ADHeaderFlow.unblockDone(mode, job)
    local t = mode.vehicle
    if t.ad.isStoppingWithError then
        job.cancelled = true
        ADHeaderFlow.stopHere(mode, nil)
        return
    end
    job.fieldSpots = nil
    job.fieldSpotTried = nil
    if ADHeaderFlow.moveOn(mode, job, "dégagé par un recul", true) then
        return
    end
    ADHeaderFlow.tractorWait(mode, job)
end

-- (26/11 soir) remorque posée dans le champ à récolter : la moissonneuse se place au plus près devant la barre
if ADFetchToolTask ~= nil and ADFetchToolTask.frontDistance ~= nil then
    local baseFrontDistance = ADFetchToolTask.frontDistance
    function ADFetchToolTask.frontDistance(vehicle, tool, hitch)
        local d, who, blocked, at = baseFrontDistance(vehicle, tool, hitch)
        local job = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpHeaderJob or nil
        if ADHeaderFlow.FIELD_FACING and job ~= nil and job.combine == vehicle and job.header == tool and job.phase == "deliver"
            and (job.inField or job.yardShort or ADHeaderFlow.parkedInField(job, job.trailer)) then
            local short = ADHeaderFlow.fieldFrontDistance(vehicle)
            if short < d then
                if job.frontLogged ~= short then
                    job.frontLogged = short
                    log("%s : %s, elle se place à %.1f m devant la barre (au lieu de %.1f m)", nameOf(vehicle),
                        job.yardShort and not job.inField and "remorque hors de la route" or "remorque dans le champ à récolter", short, d)
                end
                return short, nil, false, nil
            end
        end
        return d, who, blocked, at
    end
end

-- fin de l'étape « yard » (tracteur)
local baseTractorStage = ADHeaderFlow.tractorStage
function ADHeaderFlow.tractorStage(mode, job, stage, result)
    if stage == "wait" and job.phase == "deliver" and result == "ok" and job.headerTaken and not job.cancelled
        and not job.moveRequested then
        FarmPilotCall(ADHeaderFlow.deadEndLeave, mode, job)
    end
    if stage == "unblock" then
        return ADHeaderFlow.unblockDone(mode, job)
    end
    if stage == "yardcheck" then
        local passed = job.accessPassed
        job.accessPassed = nil
        if result == "ok" and passed ~= nil and #passed > 0 then
            startYardPlace(mode, job, passed)
            return
        end
        local t = mode.vehicle
        log("%s : aucune place hors de la route avec un trajet de la moissonneuse jusqu'au départ du plan (%s)", nameOf(t), tostring(result))
        job.yardList = nil
        if ADHeaderFlow.moveOn(mode, job, "aucune place hors de la route avec un trajet jusqu'au départ du plan", true) then
            return
        end
        ADHeaderFlow.tractorWait(mode, job)
        return
    end
    if stage ~= "yard" then
        return baseTractorStage(mode, job, stage, result)
    end
    local t = mode.vehicle
    if result == "ok" or t.ad.isStoppingWithError then
        if result == "ok" then
            log("%s : remorque posée %s", nameOf(t), job.inField and "dans le champ à récolter" or "hors de la route")
        end
        -- comme un demi-tour fini : côté de la barre contrôlé sur place, sinon endroit suivant
        return baseTractorStage(mode, job, "turn", result)
    end
    log("%s : pas de chemin jusqu'aux places %s (%s)", nameOf(t), job.inField and "dans le champ à récolter" or "hors de la route", tostring(result))
    if ADHeaderFlow.unblockStart(mode, job) then
        return
    end
    if ADHeaderFlow.moveOn(mode, job, job.inField and "pas de chemin jusqu'à la place dans le champ à récolter" or "pas de chemin jusqu'à la place hors de la route", true) then
        return
    end
    ADHeaderFlow.tractorWait(mode, job)
end

-- ------------------------------------------------------------------------------------------------------------
-- Diagnostic privé de la place de la remorque (traces allumées seulement) : fichier diag_barre.xml
-- ------------------------------------------------------------------------------------------------------------
-- Une entrée par recherche de place (hors de la route ou dans le champ), les DIAG_KEEP dernières :
-- - carte du sol autour du centre de la recherche, une lettre par case de DIAG_STEP m (ligne = z, colonne = x) :
--   L route du réseau, X obstacle, M culture du champ à récolter, m autre culture, T champ à récolter sans culture,
--   f sol d'un autre champ permis (herbe, chaume), F sol d'un autre champ refusé, W eau, . libre ;
-- - les objets rencontrés (nom, nombre de cases) ;
-- - chaque contrôle du côté du cadre (place du cadre, sens, accepté ou raison, objet) ;
-- - les totaux de refus et les places retenues.
-- Rien n'est calculé ni écrit quand les traces sont éteintes.
ADHeaderFlow.DIAG_FILE = "diag_barre.xml"
ADHeaderFlow.DIAG_STEP = 2
ADHeaderFlow.DIAG_KEEP = 6
ADHeaderFlow.DIAG_SIDES = 400
ADHeaderFlow.diagSearches = {}
do
    local sides = nil -- contrôles du côté du cadre de la recherche en cours

    local function diagOn()
        return ADTraces ~= nil and ADTraces.isOn ~= nil and ADTraces.isOn() and createXMLFile ~= nil
            and AutoDrive ~= nil and AutoDrive.getModSettingsFolder ~= nil
    end

    local function groundMap(t, job, cx, cz, radius)
        local rows, objects = {}, {}
        local step = ADHeaderFlow.DIAG_STEP
        local segs = laneSegments(cx, cz, radius + 20)
        local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
        local hasTarget = ADHeaderFlow.hasTargetField ~= nil and ADHeaderFlow.hasTargetField(job)
        local ignored = yield ~= nil and yield.overlapIgnoreVehicle or nil
        if yield ~= nil then
            yield.overlapIgnoreVehicle = job.header
        end
        local z = cz - radius
        while z <= cz + radius + 0.001 do
            local cells = {}
            local x = cx - radius
            while x <= cx + radius + 0.001 do
                local c = "."
                local h = groundY(x, z)
                local crop = ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z)
                local target = hasTarget and ADHeaderFlow.isTargetField(job, x, z)
                if laneDistance(segs, x, z) < ADHeaderFlow.YARD_LANE_CLEAR then
                    c = "L"
                elseif yield ~= nil and yield.overlapHit ~= nil and yield:overlapHit(x, h + 0.3 + (ADHeaderFlow.YARD_TALL - 0.3) / 2, z, 0, step / 2, (ADHeaderFlow.YARD_TALL - 0.3) / 2, step / 2) then
                    c = "X"
                    local name = tostring(yield.overlapHitName or "?")
                    objects[name] = (objects[name] or 0) + 1
                elseif crop then
                    c = target and "M" or "m"
                elseif target then
                    c = "T"
                elseif onField(x, z) then
                    c = ADHeaderFlow.isBareFieldOk(x, z) and "f" or "F"
                elseif ADHeaderFlow.isWater(x, z, h) then
                    c = "W"
                end
                cells[#cells + 1] = c
                x = x + step
            end
            rows[#rows + 1] = { z = z, text = table.concat(cells) }
            z = z + step
        end
        if yield ~= nil then
            yield.overlapIgnoreVehicle = ignored
        end
        local names = {}
        for name, n in pairs(objects) do
            names[#names + 1] = string.format("%s x%d", name, n)
        end
        table.sort(names)
        return rows, table.concat(names, ", ")
    end

    local function writeDiag()
        local dir = AutoDrive.getModSettingsFolder()
        if dir == nil then
            return
        end
        if createFolder ~= nil then
            createFolder(dir)
        end
        local file = dir .. ADHeaderFlow.DIAG_FILE
        if ADTestLogs ~= nil and ADTestLogs.folder ~= nil and ADTestLogs.folder() ~= nil then
            file = ADTestLogs.folder() .. "barre_carte.xml" -- version de test : dans logs_test/
        end
        local xml = createXMLFile("FarmPilotDiagBarre", file, "diag")
        if xml == nil or xml == 0 then
            return
        end
        setXMLString(xml, "diag#legende", "carte : ligne = z, colonne = x (x0 + colonne x pas) ; L route, X obstacle, M culture du champ a recolter, m autre culture, T champ a recolter sans culture, f autre champ permis (herbe, chaume), F autre champ refuse, W eau, . libre")
        for i, s in ipairs(ADHeaderFlow.diagSearches) do
            local key = string.format("diag.recherche(%d)", i - 1)
            for name, value in pairs(s.attrs) do
                setXMLString(xml, key .. "#" .. name, tostring(value))
            end
            for j, row in ipairs(s.rows or {}) do
                local rk = string.format("%s.carte.l(%d)", key, j - 1)
                setXMLString(xml, rk .. "#z", string.format("%.0f", row.z))
                setXMLString(xml, rk .. "#c", row.text)
            end
            for j, side in ipairs(s.sides or {}) do
                local sk = string.format("%s.cadre(%d)", key, j - 1)
                setXMLString(xml, sk .. "#x", string.format("%.1f", side.x))
                setXMLString(xml, sk .. "#z", string.format("%.1f", side.z))
                setXMLString(xml, sk .. "#cap", string.format("%.0f", side.cap))
                setXMLString(xml, sk .. "#marge", string.format("%.1f", side.extra))
                setXMLString(xml, sk .. "#resultat", side.why)
                if side.object ~= nil then
                    setXMLString(xml, sk .. "#objet", side.object)
                end
            end
        end
        saveXMLFile(xml)
        delete(xml)
    end

    local baseSide = ADHeaderFlow.isSideFree
    function ADHeaderFlow.isSideFree(tractor, combine, header, pose, extra)
        local ok, why, object = baseSide(tractor, combine, header, pose, extra)
        if sides ~= nil and #sides < ADHeaderFlow.DIAG_SIDES and pose ~= nil and pose.dirX ~= nil then
            sides[#sides + 1] = { x = pose.x, z = pose.z, cap = math.deg(math.atan2(pose.dirX, pose.dirZ)), extra = extra or 0,
                why = ok and "libre" or tostring(why), object = object ~= nil and tostring(object) or nil }
        end
        return ok, why, object
    end

    local baseFind = ADHeaderFlow.findYardSpots
    function ADHeaderFlow.findYardSpots(t, job, cx, cz, refDx, refDz, inField)
        if job == nil or not diagOn() then
            return baseFind(t, job, cx, cz, refDx, refDz, inField)
        end
        sides = {}
        local spots, refused = baseFind(t, job, cx, cz, refDx, refDz, inField)
        local found = sides
        sides = nil
        local ok, err = pcall(function()
            local radius = inField and (ADHeaderFlow.FIELD_FACING and ADHeaderFlow.FIELD_FACING_RADIUS or ADHeaderFlow.FIELD_RADIUS) or ADHeaderFlow.YARD_RADIUS
            radius = radius + 10
            local model = ADHeaderFlow.trainModel(t, job.trailer, job.header)
            local combine = job.combine
            local span = ADHeaderFlow.DEFAULT_HEADER_WIDTH
            if job.header ~= nil and job.header.size ~= nil then
                local _, s = ADHeaderFlow.headerBox(job.header)
                span = s
            end
            local env = g_currentMission ~= nil and g_currentMission.environment or nil
            local rows, objects = groundMap(t, job, cx, cz, radius)
            local entry = { rows = rows, sides = found, attrs = {
                heure = env ~= nil and env.dayTime ~= nil and string.format("%02d:%02d", math.floor(env.dayTime / 3600000), math.floor(env.dayTime / 60000) % 60) or "?",
                ms = g_time or 0,
                tracteur = nameOf(t),
                genre = inField and "dans le champ a recolter" or "hors de la route",
                centreX = string.format("%.1f", cx), centreZ = string.format("%.1f", cz),
                x0 = string.format("%.1f", cx - radius), z0 = string.format("%.1f", cz - radius), pas = ADHeaderFlow.DIAG_STEP,
                sensRouteX = string.format("%.2f", refDx or 0), sensRouteZ = string.format("%.2f", refDz or 0),
                longueurAttelage = model ~= nil and string.format("%.1f", model.length) or "?",
                longueurMoissonneuse = combine ~= nil and combine.size ~= nil and string.format("%.1f", combine.size.length or 0) or "?",
                envergureBarre = string.format("%.1f", span),
                couloirCourt = tostring(job.yardShort == true or job.inField == true),
                couloirSurCulture = tostring(job.yardCropOk == true),
                champConnu = tostring(ADHeaderFlow.hasTargetField ~= nil and ADHeaderFlow.hasTargetField(job)),
                objets = objects,
                refus = (function()
                    local parts = {}
                    for why, n in pairs(refused or {}) do
                        parts[#parts + 1] = string.format("%s x%d", tostring(why), n)
                    end
                    table.sort(parts)
                    return table.concat(parts, ", ")
                end)(),
                places = #spots > 0 and spotsText(spots) or "aucune",
            } }
            local list = ADHeaderFlow.diagSearches
            list[#list + 1] = entry
            while #list > ADHeaderFlow.DIAG_KEEP do
                table.remove(list, 1)
            end
            writeDiag()
        end)
        if not ok and ADTraces.log ~= nil then
            ADTraces.log("[AD-Diag] diag_barre : %s", tostring(err))
        end
        return spots, refused
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11 soir) Moissonneuse vers sa barre posée hors de la route ou dans le champ : point de sortie du réseau
-- ------------------------------------------------------------------------------------------------------------
-- Avant : le point du réseau le plus proche de l'avant de la barre. Elle y arrivait à quelques mètres de sa place,
-- de travers, sans la place de tourner (essai du 26/11 20:54 : 45 s de calcul, aucun chemin). Maintenant : elle
-- quitte le réseau plus tôt, au point d'où une courbe large mène devant la barre : au moins FETCH_WIDE_RADII rayons
-- de braquage avant sa place, le moins de virage possible (sens de la route puis sens d'arrivée face au cadre), sans
-- culture ni champ interdit sur la ligne droite jusqu'à sa place. Aucun point : comme avant.
ADHeaderFlow.FETCH_WIDE = true
ADHeaderFlow.FETCH_WIDE_RADII = 3
ADHeaderFlow.FETCH_WIDE_MIN = 20    -- m au moins avant sa place (rayon court : 3 rayons ne suffisent pas à se présenter droit)
ADHeaderFlow.FETCH_WIDE_RANGE = 80
function ADHeaderFlow.wideFetchPoint(vehicle, tool, job)
    if ADFetchToolTask == nil or ADFetchToolTask.frontDistance == nil then
        return nil
    end
    -- la barre est un outil avant : son point d'attelage avant (frontHitch), comme ADFrontFlow.fetchRoutePoint
    local hitch = ADAutonomousManager.frontHitch ~= nil and ADAutonomousManager.frontHitch(vehicle, tool) or nil
    if hitch == nil and ADAutonomousManager.toolHitch ~= nil then
        hitch = ADAutonomousManager.toolHitch(vehicle, tool)
    end
    if hitch == nil or vehicle.components == nil or vehicle.components[1] == nil then
        return nil
    end
    local d = ADFetchToolTask.frontDistance(vehicle, tool, hitch)
    if d == nil then
        return nil
    end
    local tx, tz = hitch.x + hitch.dirX * d, hitch.z + hitch.dirZ * d
    local hx, hz = -hitch.dirX, -hitch.dirZ
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local radius = (AutoDrive.getDriverRadius ~= nil and AutoDrive.getDriverRadius(vehicle, true)) or 7
    local minD, maxD = math.max(radius * ADHeaderFlow.FETCH_WIDE_RADII, ADHeaderFlow.FETCH_WIDE_MIN), ADHeaderFlow.FETCH_WIDE_RANGE
    local cropOk = job.inField or job.yardCropOk
    local function lineFree(ax, az)
        local len = MathUtil.vector2Length(tx - ax, tz - az)
        local n = math.max(1, math.floor(len / 3))
        for i = 1, n do
            local x, z = ax + (tx - ax) * i / n, az + (tz - az) * i / n
            local crop = ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z)
            if crop and not (cropOk and ADHeaderFlow.isTargetField(job, x, z)) then
                return false
            end
            if ADHeaderFlow.isOtherField(job, x, z) and not ADHeaderFlow.isBareFieldOk(x, z) then
                return false
            end
        end
        return true
    end
    local function angle(ax, az, bx, bz)
        return math.acos(math.max(-1, math.min(1, ax * bx + az * bz)))
    end
    local list = ADGraphManager.fpGetWayPointsNear ~= nil and ADGraphManager:fpGetWayPointsNear(tx, tz, maxD) or ADGraphManager:getWayPoints()
    local best, bestCost, bestDist = nil, math.huge, nil
    for _, wp in pairs(list or {}) do
        local dist = wp.x ~= nil and MathUtil.vector2Length(wp.x - tx, wp.z - tz) or math.huge
        if dist >= minD and dist <= maxD and MathUtil.vector2Length(wp.x - vx, wp.z - vz) > 10 then
            local o = nil
            for _, outId in pairs(wp.out or {}) do
                o = ADGraphManager:getWayPointById(outId)
                if o ~= nil then
                    break
                end
            end
            if o ~= nil then
                local lx, lz = unit(o.x - wp.x, o.z - wp.z)
                -- sens de marche : elle vient de là où elle est
                if lx * (wp.x - vx) + lz * (wp.z - vz) < 0 then
                    lx, lz = -lx, -lz
                end
                local bx, bz = unit(tx - wp.x, tz - wp.z)
                local cost = dist + radius * (angle(lx, lz, bx, bz) + angle(bx, bz, hx, hz))
                if cost < bestCost and lineFree(wp.x, wp.z) then
                    best, bestCost, bestDist = wp, cost, dist
                end
            end
        end
    end
    return best, bestDist
end

if ADFrontFlow ~= nil and ADFrontFlow.fetchRoutePoint ~= nil then
    local baseRoutePoint = ADFrontFlow.fetchRoutePoint
    function ADFrontFlow.fetchRoutePoint(vehicle, tool)
        local wp, kind, a, b, c = baseRoutePoint(vehicle, tool)
        local job = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpHeaderJob or nil
        if ADHeaderFlow.FETCH_WIDE and wp ~= nil and kind == "front" and job ~= nil and job.combine == vehicle and job.header == tool
            and job.phase == "deliver" and (job.yardShort or job.inField) then
            local ok, wide, dist = FarmPilotCall(ADHeaderFlow.wideFetchPoint, vehicle, tool, job)
            if ADTraces ~= nil and ADTraces.log ~= nil then
                ADTraces.log("[AD-Barre] %s : sortie du réseau en courbe large : %s (point habituel %s)", nameOf(vehicle),
                    ok and (wide ~= nil and string.format("point %s à %.0f m", tostring(wide.id), dist or -1) or "aucun point") or ("erreur " .. tostring(wide)), tostring(wp.id))
            end
            if ok and wide ~= nil and wide ~= wp then
                log("%s : quitte le réseau au point %s, à %.0f m de sa place devant la barre (courbe large), pas au point %s tout près",
                    nameOf(vehicle), tostring(wide.id), dist or -1, tostring(wp.id))
                return wide, kind, a, b, c
            end
        end
        return wp, kind, a, b, c
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (27/11, essai 1.3.4.3 champ 80 : place sans ligne droite, tracteur arrivé en virage, plié à 90° de la remorque,
-- puis coincé contre la barre montée sur la moissonneuse à la sortie) : fin de pose alignée. Une fois arrêté à la
-- place, le tracteur avance tout droit jusqu'à ce que la remorque soit dans son axe (Tasks/HeaderDropTask.lua,
-- ADHeaderPlaceTask, STATE_ALIGN), seulement si devant lui est libre : ni culture, ni champ, ni eau, ni obstacle.
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.YARD_ALIGN_ANGLE = 45 -- ° au plus entre le tracteur et la remorque à la fin de la pose (27/11 : 42° suffisent)
ADHeaderFlow.YARD_ALIGN_KEEP = 8   -- m gardés libres devant le tracteur une fois aligné (sortie)
ADHeaderFlow.YARD_ALIGN_MAX = 12   -- m au plus d'avancée tout droit pour aligner (0 : comme avant)
ADHeaderFlow.YARD_ALIGN_FRONT = 4  -- m entre le point de référence du tracteur et son avant

-- devant le tracteur (x, z, cap dx dz), len m libres de la largeur de l'attelage : ok, raison
function ADHeaderFlow.yardAheadFree(t, job, x, z, dx, dz, len)
    local front = ADHeaderFlow.YARD_ALIGN_FRONT
    local along = front
    while along <= front + len + 0.001 do
        for _, across in ipairs({ -ADHeaderFlow.YARD_HALF_WIDTH, 0, ADHeaderFlow.YARD_HALF_WIDTH }) do
            local px, pz = toWorld(x, z, dx, dz, across, along)
            if ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(px, pz) then
                return false, "culture"
            end
            if onField(px, pz) and not ADHeaderFlow.isBareFieldOk(px, pz) then
                return false, "champ"
            end
            if ADHeaderFlow.isWater(px, pz, groundY(px, pz)) then
                return false, "eau"
            end
        end
        along = along + 2
    end
    local cx, cz = toWorld(x, z, dx, dz, 0, front + len / 2)
    local hit, what = tallHit(t, job, cx, cz, MathUtil.getYRotationFromDirection(dx, dz), ADHeaderFlow.YARD_HALF_WIDTH, len / 2)
    if hit then
        return false, "obstacle « " .. tostring(what) .. " »"
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (27/11, essai 1.3.4.4 champ 80 : barre prise, remorque vide à sa place hors de la route ; la route vers sa place
-- partait du point du réseau devant le tracteur, la serre à 4 m : marche arrière de 4 m puis bloqué) : sortie à vide
-- calculée. Le tracteur retourne d'abord par la recherche de chemin (obstacles, culture et champs évités) au point de
-- la route d'où il était venu (job.yardRoad), puis la route habituelle vers la place de la remorque. Pas de chemin :
-- la route habituelle, comme avant (journal).
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.YARD_EXIT = true      -- false : comme avant
ADHeaderFlow.YARD_EXIT_NEAR = 12   -- m : déjà si près de la route, la route habituelle

ADHeaderYardExitTask = ADInheritsFrom(AbstractTask)

function ADHeaderYardExitTask:new(vehicle, job, target, dirX, dirZ)
    local o = ADHeaderYardExitTask:create()
    o.vehicle, o.job, o.target, o.dirX, o.dirZ = vehicle, job, target, dirX, dirZ
    o.state, o.timer, o.result = 1, 0, nil
    return o
end

function ADHeaderYardExitTask:setUp()
    local pf = self.vehicle.ad.pathFinderModule
    pf:reset()
    pf.noFallback = true
    pf.cropCombine = self.job.combine
    pf:startPathPlanningTo({ x = self.target.x, y = 0, z = self.target.z }, { x = self.dirX, z = self.dirZ })
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

function ADHeaderYardExitTask:update(dt)
    self.timer = self.timer + dt
    local v = self.vehicle
    if self.state == 1 then
        local pf = v.ad.pathFinderModule
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        if not pf:hasFinished() then
            pf:update(dt)
            return
        end
        local path = pf:getPath()
        if path == nil or #path == 0 then
            self:finish("noPath")
            return
        end
        log("%s : sortie à vide calculée jusqu'à la route (%.0f, %.0f), %d points", nameOf(v), self.target.x, self.target.z, #path)
        v.ad.drivePathModule:setWayPoints(path)
        self.state, self.timer = 2, 0
    else
        local dpm = v.ad.drivePathModule
        if dpm:isTargetReached() then
            self:finish("ok")
        elseif self.timer > 120000 then
            self:finish("timeout")
        else
            dpm:update(dt)
        end
    end
end

function ADHeaderYardExitTask:finish(result)
    if self.result ~= nil then
        return
    end
    local pf = self.vehicle.ad.pathFinderModule
    pf.cropCombine = nil
    self.result = result
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

function ADHeaderYardExitTask:abort()
end

function ADHeaderYardExitTask:getI18nInfo()
    return "$l10n_AD_task_autonomous_headerYard;"
end

local baseParkTrailerExit = ADHeaderFlow.parkTrailer
function ADHeaderFlow.parkTrailer(mode, job)
    local road = job ~= nil and job.yardRoad or nil
    if job ~= nil then
        job.yardRoad = nil
    end
    local t = mode.vehicle
    if ADHeaderFlow.YARD_EXIT and road ~= nil and not job.inField and job.phase == "harvest" and not job.headerDropped then
        local x, _, z = getWorldTranslation(t.components[1].node)
        local d = MathUtil.vector2Length(road.x - x, road.z - z)
        if d > ADHeaderFlow.YARD_EXIT_NEAR then
            log("%s : remorque vide, sortie calculée jusqu'à la route (%.0f m) avant la route habituelle", nameOf(t), d)
            mode.headerStage = "yardexit"
            mode.yardExitJob = job
            local task = ADHeaderYardExitTask:new(t, job, road, (road.x - x) / d, (road.z - z) / d)
            mode.headerTask = task
            t.ad.taskModule:addTask(task)
            return
        end
    end
    return baseParkTrailerExit(mode, job)
end

local baseHandleStageExit = ADHeaderFlow.handleStage
function ADHeaderFlow.handleStage(mode)
    if mode.headerStage ~= "yardexit" then
        return baseHandleStageExit(mode)
    end
    local task = mode.headerTask
    local job = mode.yardExitJob
    mode.headerTask, mode.headerStage, mode.yardExitJob = nil, nil, nil
    local result = task ~= nil and task.result or nil
    if result ~= "ok" then
        log("%s : pas de sortie calculée jusqu'à la route (%s), route habituelle", nameOf(mode.vehicle), tostring(result))
    end
    if job ~= nil then
        baseParkTrailerExit(mode, job)
    end
    return true
end
