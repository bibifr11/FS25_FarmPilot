-- ============================================================================================================
-- FarmPilot : RootHarvesterLane.lua
-- Arracheuses : la place de la benne le long de la machine, et son arrivée (22/12).
--
-- D'où ça vient (22/12, 1.7.8.3, champ 56, Varitron 470) : la place de côté met le MILIEU de la caisse sous le bout
-- du bras (CombineUnloaderMode:getPipeChaseWayPoint) : le bord de la caisse côté machine passe 1,3 m sous le bras.
-- La benne arrive aussi en biais : la poursuite roule droit vers sa place (FollowCombineTask:followChasePoint) ;
-- partie de 50 m derrière, dans la trace de la machine, la remorque coupe sous le bras. Relevé de 18h49 : la machine
-- arrêtée est poussée de 4,6 m et tournée de 7°.
--
-- Règle (arracheuses seulement, machine dépliée et bras sorti ; moissonneuse et ensileuse ne changent pas) :
-- - place : le bord de la caisse côté machine est sous le bout du bras, INSIDE à l'intérieur de la caisse. C'est le 0
--   du réglage « décalage de la goulotte » : en plus il éloigne la benne, tant que le rayon de vidage du jeu tombe
--   encore dans la caisse ; en moins il la rapproche, de NEAR_MAX au plus (le bras est plus bas vers son pied) et en
--   gardant NEAR_GAP avec la machine (un rayon qui tomberait au-delà du bord opposé éloigne la benne de ce qu'il faut
--   pour qu'il tombe dedans, à FAR_IN du bord) ;
-- - le bord de la caisse est mesuré sur la remorque, une fois : rayons vers le bas sur le volume de chargement que le
--   jeu utilise lui-même pour vider (masque FILLABLE, getFillUnitIndexFromNode) ;
-- - bout du bras : le plus près de la machine entre le bout du bras et le point où tombe le rayon de vidage du jeu
--   (dischargeNode.raycast), pour que le jeu voie la caisse ; bras tenu plus haut pendant l'arrivée de la benne
--   (RootHarvesterArm.lua) : c'est le bout du bras dans sa position de vidage qui compte (ADRootArm.atPlacePose) ;
--   Bout réel du bras (24/12, ADRootArm.findEnd) : sur la Ventor la buse s'arrête 71 cm avant le point de vidage du
--   jeu ; la place se règle sur la buse, le rayon de vidage tombe alors vers le milieu de la caisse ;
-- - arrivée : la benne vise un point de sa voie (la droite parallèle à la machine qui passe par sa place), devant
--   elle, et non la place elle-même : elle est dans l'axe avant d'arriver au bras ;
-- - bras pas encore assez haut (RootHarvesterArm.lua) : la benne s'arrête avant le bras et attend ; bras qui ne
--   dégage que la bande de la benne : elle ne passe dessous que dans l'axe de sa voie, sinon elle recule ;
-- - benne déjà sous le bras, qui remonte pour elle (elle repart, ou une partie plus haute de l'attelage vient vers
--   lui) : elle attend sur place qu'il soit assez haut ;
-- - en place : distance réelle du bout du bras dans la caisse et angle de la remorque écrits au journal, une fois le
--   bras en position ; bout du bras hors de la caisse et machine qui ne vide pas : la benne recule et revient
--   (PLACE_RETRY fois au plus) ;
-- - angles de la caisse (CornerSense.lua, 23/12) : les deux angles côté machine, mesurés sur la carrosserie,
--   disent de combien la benne est de travers et à quelle distance de la machine est chacun ; une benne qui
--   arriverait de travers à sa place (partie de trop près pour finir de se redresser) recule d'abord pour arriver
--   droite ; en place, les deux distances sont écrites au journal ;
-- - trait d'alignement (23/12) : le bord de la caisse côté machine est prolongé jusqu'au bout du bras. La distance
--   entre ce trait et le bout du bras est mesurée pendant toute l'arrivée, avec ce qui restera de travers à la
--   place ; la benne décale sa voie d'autant (SHIFT_MAX au plus), vers la machine ou au large ;
-- - benne qui vient par un trajet calculé (vidage à l'arrêt, EmptyHarvesterTask) : la place du trajet a été lue de
--   loin, avant la mesure de l'attelage. Une fois le bras réglé pour elle, la fin du trajet est remise sur la voie ;
-- - vidage à l'arrêt, plus rien ne tombe et le bout du bras (ou le rayon de vidage) est hors de la caisse en travers :
--   la benne recule et revient (PLACE_RETRY fois au plus tant que la trémie ne baisse pas).
--
-- Enveloppes posées au chargement (aucune ligne dans les fichiers d'origine) :
-- CombineUnloaderMode:getPipeChaseWayPoint, CombineUnloaderMode:getSideChaseOffsetX,
-- FollowCombineTask:followChasePoint, ADTaskModule:update. Chargé par register.lua après RootHarvesterArm.lua.
-- ============================================================================================================

ADRootLane = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages / constantes
-- ------------------------------------------------------------------------------------------------------------
ADRootLane.INSIDE = 0.10        -- m : bout du bras à l'intérieur de la caisse, depuis son bord côté machine
ADRootLane.FAR_IN = 0.20        -- m : le rayon de vidage du jeu tombe au moins à ça du bord de caisse opposé
ADRootLane.NEAR_GAP = 0.50      -- m gardés entre le flanc de la machine et l'attelage quand le réglage rapproche la benne
ADRootLane.NEAR_MAX = 0.50      -- m au plus vers la machine par le réglage : le bras descend vers son pied, la ridelle le toucherait
ADRootLane.BOX_OUT = 2.5        -- m : au-delà d'un point de la caisse, on est dehors (doublé si besoin)
ADRootLane.BOX_STEPS = 12       -- coupes en deux pour trouver un bord (moins de 1 mm)
ADRootLane.BOX_ROWS = { 0, 0.6, -0.6 } -- m le long de la caisse : le bord le plus étroit est gardé
ADRootLane.BOX_MIN = 0.8        -- m : largeur de caisse crédible
ADRootLane.BOX_MAX = 4.4
ADRootLane.BODY_HALF = 1.275    -- m : demi-caisse quand la mesure ne répond pas
ADRootLane.WALL = 0.17          -- m : épaisseur de paroi comptée dans ce cas
ADRootLane.BOX_RETRY = 5000     -- ms avant de remesurer une caisse qui n'a pas répondu
ADRootLane.POSE_REFRESH = 500   -- ms entre deux lectures du bout du bras dans sa position de vidage prévue
ADRootLane.LOG_SETTLE = 1000    -- ms : une place tenue aussi longtemps est écrite au journal
ADRootLane.LOOK_MIN = 3         -- m : point visé devant la benne, sur sa voie
ADRootLane.LOOK_MAX = 12
ADRootLane.LOOK_PER_M = 1.2     -- m de plus par mètre d'écart à la voie
ADRootLane.LOOK_AHEAD = 0.4     -- part de la distance restante jusqu'à la place
ADRootLane.ARM_ZONE = 1.0       -- m devant et derrière le bras : la zone du bras
ADRootLane.GATE_BEFORE = 1.5    -- m avant la zone du bras : arrêt du nez de la benne
ADRootLane.GATE_REACT = 0.5     -- s
ADRootLane.GATE_BRAKE = 2.5     -- m/s²
ADRootLane.GATE_FAR = 60        -- m : plus loin, la retenue est oubliée
ADRootLane.AXIS_GAP = 0.35      -- m : dans l'axe de la voie
ADRootLane.AXIS_COS = 0.9945    -- 6°
ADRootLane.BACK_WAIT = 20000    -- ms entre deux reculs demandés
ADRootLane.STOP_SPEED = 0.0002  -- m/ms
ADRootLane.PLACE_STOP_MS = 1500 -- ms à l'arrêt : la place est relevée au journal
ADRootLane.PLACE_RETRY_MS = 3000 -- ms à l'arrêt, bout du bras hors de la caisse : recul
ADRootLane.PLACE_SETTLE_MS = 12000 -- ms au plus : la place est relevée quand le bras a fini de se mettre en position
ADRootLane.PLACE_RETRY = 2
ADRootLane.HOLD_LOG_MS = 5000   -- ms sans retenue sous le bras avant d'en écrire une nouvelle au journal
ADRootLane.SKEW_ARRIVE = 2.5    -- degrés : benne qui arriverait plus de travers que ça à sa place : elle recule d'abord
ADRootLane.STRAIGHT_MIN = 1.5   -- m avant la place : en deçà, plus de recul pour arriver droite
ADRootLane.STRAIGHT_FAR = 25    -- m avant la place : au-delà, l'arrivée n'est pas encore prévue
ADRootLane.STRAIGHT_RETRY = 1   -- reculs pour arriver droite, par venue
ADRootLane.STRAIGHT_GONE = 40   -- m de la place : plus loin, la venue est finie (le compte des reculs repart)
ADRootLane.STUCK_WAIT = 1.0     -- s d'arrêt par les capteurs d'angles devant la machine avant de reculer
ADRootLane.STUCK_RETRY = 1      -- reculs de ce genre, par venue
ADRootLane.SHIFT_MAX = 0.30     -- m : décalage de la voie par le trait d'alignement, au plus
ADRootLane.SHIFT_FAR = 25       -- m avant la place : au-delà, pas encore de décalage
ADRootLane.SHIFT_HOLD = 1.0     -- m avant la place : en deçà, le décalage ne bouge plus
ADRootLane.SHIFT_GAP = 0.60     -- m : tracteur à moins de ça de sa voie, sinon le décalage attend
ADRootLane.SHIFT_LEFT = 0.15    -- part du décalage du tracteur qui arrive au moins au bord de la caisse
ADRootLane.SHIFT_LOG = 0.05     -- m : un décalage qui change d'autant est écrit au journal
ADRootLane.DRAW_SHARE = 0.7     -- part de la longueur de caisse comptée entre l'attelage et l'essieu, s'ils ne sont pas lisibles
ADRootLane.DRAW_MIN = 2.0       -- m
ADRootLane.CREEP_FROM = 0.97    -- part de la caisse (0 arrière, 1 avant) : bout du bras plus en avant = la benne avance encore
ADRootLane.CREEP_TO = 0.85      -- et s'arrête quand il est à ça
ADRootLane.CREEP_MAX = 15       -- m : avance au plus vers le bras, benne à sa place
ADRootLane.CREEP_FIELD = 2.0    -- m devant le nez : encore dans le champ en Strict, sinon elle n'avance pas
ADRootLane.STAY_LOG_MS = 15000  -- ms entre deux lignes « elle ne bouge pas »
ADRootLane.FLOW_STEP = 0.02     -- part de la trémie : elle a baissé d'autant = ça vide vraiment
ADRootLane.FLOW_CUT = 500       -- ms : coulée plus courte que ça = coulée hachée, pas une ligne de journal à chaque fois
ADRootLane.FLOW_NONE = 8000     -- ms sans que la trémie baisse, bout du bras hors de la caisse : la benne se replace
ADRootLane.RAY_EDGE = 0.05      -- m : rayon de vidage à moins de ça du bord de caisse : la coulée est hachée
ADRootLane.FIT_GAP = 0.05       -- m : fin du trajet à plus de ça de la voie : elle y est remise
ADRootLane.FIT_MAX = 1.2        -- m : au-delà, ce n'est pas le même côté ou pas la même place : trajet laissé
ADRootLane.FIT_MIN = 16         -- m de trajet restant au moins
ADRootLane.FIT_FLAT = 9         -- m avant la place : trajet entièrement sur la voie
ADRootLane.FIT_COS = 0.985      -- fin du trajet parallèle à la machine (10°)
ADRootLane.FIT_HALF = 1.5       -- m : demi-largeur de l'ensemble gardée dans le champ du côté du décalage (strict)

local function log(fmt, ...)
    print(string.format("[FarmPilot Arracheuse] " .. fmt, ...))
end

local function vehicleName(vehicle)
    if vehicle ~= nil and vehicle.getName ~= nil then
        local ok, name = pcall(vehicle.getName, vehicle)
        if ok and name ~= nil then
            return tostring(name)
        end
    end
    return "?"
end

local function now()
    return g_time or 0
end

local function terrainAt(x, z)
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

local function rootOf(vehicle)
    if vehicle ~= nil and vehicle.getRootVehicle ~= nil then
        local ok, root = pcall(vehicle.getRootVehicle, vehicle)
        if ok and root ~= nil then
            return root
        end
    end
    return vehicle
end

-- ------------------------------------------------------------------------------------------------------------
-- La caisse : bords du volume de chargement, mesurés sur la remorque
-- ------------------------------------------------------------------------------------------------------------
-- élément de la remorque (component) qui porte le volume de chargement
local function bodyNodeOf(trailer, fillNode)
    local parts = {}
    for _, component in ipairs(trailer.components or {}) do
        parts[component.node] = true
    end
    local node, count = fillNode, 0
    while node ~= nil and node ~= 0 and count < 100 do
        if parts[node] then
            return node
        end
        node = getParent(node)
        count = count + 1
    end
    return trailer.components[1].node
end

function ADRootLane.measureBox(trailer, fillNode)
    local body = bodyNodeOf(trailer, fillNode)
    local fx, fy, fz = localToLocal(fillNode, body, 0, 0, 0)
    local dx, dy, dz = localDirectionToWorld(body, 0, -1, 0)
    local mask = CollisionFlag ~= nil and CollisionFlag.FILLABLE or 4294967295
    -- le même contrôle que le rayon de vidage du jeu (Dischargeable:raycastCallbackDischargeNode)
    local function want(actorId, shapeId)
        if trailer.getFillUnitIndexFromNode ~= nil then
            return (shapeId ~= nil and trailer:getFillUnitIndexFromNode(shapeId) ~= nil) or trailer:getFillUnitIndexFromNode(actorId) ~= nil
        end
        return ADRootArm.ownerOf(actorId) == trailer
    end
    local top = nil
    local function inside(x, z)
        local wx, wy, wz = localToWorld(body, x, fy + 4, z)
        local d, hx, hy, hz = ADRootArm.cast(wx, wy, wz, dx, dy, dz, 10, mask, want)
        if d == nil then
            return false
        end
        local _, ly = worldToLocal(body, hx, hy, hz)
        if top == nil or ly > top then
            top = ly
        end
        return true
    end
    -- distance du point (x0, z0) au bord, dans le sens dir (en travers, ou le long si alongZ)
    local function edge(x0, z0, dir, alongZ)
        local function at(s)
            if alongZ then
                return inside(x0, z0 + dir * s)
            end
            return inside(x0 + dir * s, z0)
        end
        local a, b = 0, ADRootLane.BOX_OUT
        local tries = 0
        while at(b) do
            a, b = b, b * 2
            tries = tries + 1
            if tries > 3 then
                return nil
            end
        end
        for _ = 1, ADRootLane.BOX_STEPS do
            local mid = (a + b) / 2
            if at(mid) then
                a = mid
            else
                b = mid
            end
        end
        return a
    end
    local x0, z0 = nil, nil
    for _, c in ipairs({ { fx, fz }, { 0, fz }, { fx, fz + 0.5 }, { fx, fz - 0.5 }, { 0, fz + 1 }, { 0, fz - 1 } }) do
        if inside(c[1], c[2]) then
            x0, z0 = c[1], c[2]
            break
        end
    end
    local left, right, front, back = nil, nil, nil, nil
    if x0 ~= nil then
        for _, dz0 in ipairs(ADRootLane.BOX_ROWS) do
            if dz0 == 0 or inside(x0, z0 + dz0) then
                local l, r = edge(x0, z0 + dz0, 1, false), edge(x0, z0 + dz0, -1, false)
                if l ~= nil and (left == nil or x0 + l < left) then
                    left = x0 + l
                end
                if r ~= nil and (right == nil or x0 - r > right) then
                    right = x0 - r
                end
            end
        end
        local f, b = edge(x0, z0, 1, true), edge(x0, z0, -1, true)
        front, back = f ~= nil and z0 + f or nil, b ~= nil and z0 - b or nil
    end
    local name = vehicleName(trailer)
    if left ~= nil and right ~= nil and left - right >= ADRootLane.BOX_MIN and left - right <= ADRootLane.BOX_MAX and left > 0.2 and right < -0.2 then
        front, back = front or (fz + 2), back or (fz - 2)
        log("%s : caisse mesurée : %.2f m de large (bord gauche à %.2f m de l'axe, bord droit à %.2f m), %.2f m de long, dessus à %.2f m",
            name, left - right, left, -right, front - back, top or fy)
        return { ok = true, body = body, left = left, right = right, front = front, back = back, top = top or fy }
    end
    local half = math.min(((trailer.size ~= nil and trailer.size.width) or 2.55) / 2, ADRootLane.BODY_HALF) - ADRootLane.WALL
    log("%s : caisse pas mesurée (%s) : demi-caisse comptée à %.2f m d'après la largeur de la remorque, remesure dans %d s", name,
        x0 == nil and "aucun rayon ne touche le volume de chargement" or string.format("bords lus à %s et %s m", tostring(left), tostring(right)),
        half, ADRootLane.BOX_RETRY / 1000)
    return { ok = false, body = body, left = half, right = -half, front = fz + 2, back = fz - 2, top = fy, retry = now() + ADRootLane.BOX_RETRY }
end

function ADRootLane.box(trailer, fillNode)
    local boxes = trailer.fpRootBoxes
    if boxes == nil then
        boxes = {}
        trailer.fpRootBoxes = boxes
    end
    local box = boxes[fillNode]
    if box == nil or (box.retry ~= nil and (now() >= box.retry or now() < box.retry - ADRootLane.BOX_RETRY)) then
        box = ADRootLane.measureBox(trailer, fillNode)
        boxes[fillNode] = box
    end
    return box
end

-- ------------------------------------------------------------------------------------------------------------
-- La voie : distance de l'axe de la machine à l'axe du tracteur de la benne
-- ------------------------------------------------------------------------------------------------------------
-- point où le rayon de vidage du jeu arrive à la hauteur du dessus de la caisse : x, y, z ; nil si pas lisible
function ADRootLane.rayLanding(combine, tip, box)
    local spec = combine.spec_dischargeable
    local entry = nil
    if spec ~= nil and spec.dischargeNodes ~= nil then
        for _, dischargeNode in pairs(spec.dischargeNodes) do
            if dischargeNode.node == tip then
                entry = dischargeNode
                break
            end
        end
    end
    local raycast = entry ~= nil and entry.raycast or nil
    if raycast == nil or raycast.node == nil then
        return nil
    end
    local x, y, z = getWorldTranslation(raycast.node)
    y = y + (raycast.yOffset or 0)
    local dx, dy, dz = 0, -1, 0
    if not raycast.useWorldNegYDirection then
        dx, dy, dz = localDirectionToWorld(raycast.node, 0, -1, 0)
    end
    if dy > -0.2 then
        return nil
    end
    -- dessus de la caisse : sa hauteur au-dessus du sol de la remorque, reportée sous le bras
    local bx, by, bz = localToWorld(box.body, 0, box.top, (box.front + box.back) / 2)
    local drop = y - (terrainAt(x, z) + (by - terrainAt(bx, bz)))
    if drop < 0 then
        drop = 0
    end
    local s = drop / -dy
    return x + dx * s, y + dy * s, z + dz * s
end

-- la voie de la benne de mode le long de sa machine ; nil : pas une arracheuse au travail, pas de caisse
function ADRootLane.lane(mode)
    local combine, vehicle = mode.combine, mode.vehicle
    if combine == nil or vehicle == nil or mode.targetFillUnit == nil or mode.targetFillNode == nil then
        return nil
    end
    if not ADRootHarvester.isRoot(combine) or not ADRootHarvester.isWorking(combine) then
        return nil
    end
    local loop = g_updateLoopIndex or 0
    local c = mode.fpRootLane
    if c ~= nil and c.loop == loop and c.combine == combine and c.fillNode == mode.targetFillNode then
        return c.ok and c or nil
    end
    c = { loop = loop, combine = combine, fillNode = mode.targetFillNode, ok = false }
    mode.fpRootLane = c
    local trailer = g_currentMission.nodeToObject[mode.targetFillNode]
    local tip = AutoDrive.getDischargeNode(combine)
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    if trailer == nil or trailer.components == nil or trailer.components[1] == nil or tip == nil or pipeRoot == nil then
        return nil
    end
    local tx, ty, tz = getWorldTranslation(tip)
    local lx = AutoDrive.worldToLocal(combine, tx, ty, tz, pipeRoot)
    local side = mode.pipeSide
    if side == nil or side == 0 then
        side = AutoDrive.sign(lx)
    end
    local tipX = side * lx
    if tipX < ADRootHarvester.READ_MIN_X then
        return nil -- bout du bras dans l'axe ou de l'autre côté : place d'origine
    end
    local box = ADRootLane.box(trailer, mode.targetFillNode)
    local edge = side < 0 and box.left or -box.right -- bord tourné vers la machine, depuis l'axe de la remorque
    -- bout du bras et point de chute du rayon de vidage, en travers de la machine
    local back = 0 -- [FP benne-bout-reel-du-bras] m entre le point de vidage et le bout réel du bras
    local function readArm()
        local x, y, z = getWorldTranslation(tip)
        local tipAt = side * AutoDrive.worldToLocal(combine, x, y, z, pipeRoot)
        back = ADRootArm ~= nil and ADRootArm.endBack ~= nil and ADRootArm.endBack(combine) or 0
        local rayAt = tipAt
        local rx, ry, rz = ADRootLane.rayLanding(combine, tip, box)
        if rx ~= nil then
            rayAt = side * AutoDrive.worldToLocal(combine, rx, ry, rz, pipeRoot)
        end
        return tipAt, rayAt
    end
    local rayX = nil
    tipX, rayX = readArm()
    local tipBack = back
    -- bras tenu plus haut pendant l'arrivée (RootHarvesterArm.lua) : la voie se règle sur le bras tel qu'il sera au
    -- vidage ; relu toutes les POSE_REFRESH ms
    local t = now()
    local pose = mode.fpRootPose
    if pose == nil or pose.combine ~= combine or pose.fillNode ~= mode.targetFillNode or t < pose.t or t - pose.t >= ADRootLane.POSE_REFRESH then
        pose = { combine = combine, fillNode = mode.targetFillNode, t = t }
        mode.fpRootPose = pose
        if ADRootArm ~= nil and ADRootArm.atPlacePose ~= nil then
            local ok, a, b = ADRootArm.atPlacePose(combine, readArm)
            if ok and a ~= nil and a >= ADRootHarvester.READ_MIN_X then
                pose.tip, pose.ray, pose.back = a, b or a, back
            end
        end
    end
    c.planned = pose.tip ~= nil
    if c.planned then
        tipX, rayX, tipBack = pose.tip, pose.ray, pose.back or 0
    end
    c.side, c.tip, c.ray, c.edge, c.box, c.trailer, c.back = side, tipX, rayX, edge, box, trailer, tipBack
    local endX = tipX - tipBack -- bout réel du bras
    c.L = math.min(endX, rayX) + edge - ADRootLane.INSIDE
    -- réglage de décalage, 0 = cette place. En plus : tant que le rayon de vidage du jeu reste à INSIDE du bord côté
    -- machine (reach : ce dont il tombe au-delà du bout du bras). En moins : NEAR_MAX au plus, tant que le rayon reste
    -- à FAR_IN du bord opposé (far) et l'attelage à NEAR_GAP du flanc de la machine (near). Un rayon qui tomberait
    -- au-delà du bord opposé même à 0 éloigne la benne de ce qu'il faut
    local reach = rayX - math.min(endX, rayX)
    local far = reach + ADRootLane.INSIDE - (box.left - box.right - ADRootLane.FAR_IN)
    local half = math.max(edge, ((vehicle.size ~= nil and vehicle.size.width) or 3) / 2, ((trailer.size ~= nil and trailer.size.width) or 2.55) / 2)
    local near = ((combine.size ~= nil and combine.size.width) or 3) / 2 + ADRootLane.NEAR_GAP + half - c.L
    c.asked = AutoDrive.getSetting("pipeOffset", vehicle) or 0
    c.least = math.max(0, far)
    c.counted = math.max(math.min(0, math.max(far, near, -ADRootLane.NEAR_MAX)), math.min(c.asked, reach))
    c.offset = math.max(far, c.counted)
    c.ok = true
    if vehicle.ad ~= nil then
        -- benne rapprochée : le bras passe au-dessus d'une bande plus large de la caisse (RootHarvesterArm.lua)
        vehicle.ad.fpRootLaneEdge = edge + math.min(0, math.max(-ADRootLane.NEAR_MAX, c.asked))
    end
    return c
end

-- ------------------------------------------------------------------------------------------------------------
-- Le trait d'alignement : le bord de la caisse côté machine, prolongé jusqu'au bout du bras
-- ------------------------------------------------------------------------------------------------------------
-- Une remorque qui n'a pas fini de se redresser arrive de travers : son bord passe à côté de l'endroit voulu alors
-- que le tracteur est bien sur sa voie. Lu à chaque image, benne en approche et machine arrêtée :
-- - now : où passe le trait, tel qu'il est, par rapport à l'endroit voulu sous le bras (m, positif : trop loin de la
--   machine) ;
-- - ends : où il passera à l'arrivée si le tracteur reste sur sa voie (il reste angle x exp(-reste / attelage)) ;
-- - shift : de combien décaler la voie pour qu'il passe où il faut (positif : au large). L'essieu reste où il est
--   quand le tracteur se décale : seule la part 1 - q du décalage arrive au bord de la caisse.
-- placeZ : avance de la place le long de la machine ; nil : rien à lire
function ADRootLane.line(mode, lane, placeZ)
    local combine, vehicle, box = mode.combine, mode.vehicle, lane.box
    local draw = ADRootLane.drawLength(vehicle, lane)
    local axle = lane.trailer.fpRootAxle
    if axle == nil or box.body ~= lane.trailer.components[1].node then
        return nil
    end
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    local toMachine = -lane.side
    local edgeX = toMachine > 0 and box.left or box.right
    local fx, fy, fz = getWorldTranslation(mode.targetFillNode)
    local _, _, underZ = worldToLocal(box.body, fx, fy, fz) -- point de la caisse qui sera sous le bras
    local function across(z)
        local x, y, w = localToWorld(box.body, edgeX, 0, z)
        local mx, _, mz = AutoDrive.worldToLocal(combine, x, y, w, pipeRoot)
        return lane.side * mx, mz
    end
    local axleAt, axleZ = across(axle)
    local underAt, underAtZ = across(underZ)
    if math.abs(underAtZ - axleZ) < 0.3 then
        return nil -- remorque en travers de la machine : pas de trait à lire
    end
    local want = lane.L + lane.offset - lane.edge -- où le bord doit passer, depuis l'axe de la machine
    local tx, ty, tz = getWorldTranslation(AutoDrive.getDischargeNode(combine))
    local _, _, tipZ = AutoDrive.worldToLocal(combine, tx, ty, tz, pipeRoot)
    local vx, vy, vz = getWorldTranslation(vehicle.components[1].node)
    local mx, _, mz = AutoDrive.worldToLocal(combine, vx, vy, vz, pipeRoot)
    local info = { remaining = placeZ - mz, off = lane.side * mx - (lane.L + lane.offset) }
    info.now = axleAt + (underAt - axleAt) / (underAtZ - axleZ) * (tipZ - axleZ) - want
    local q = (axle + draw - underZ) / draw * math.exp(-math.max(0, info.remaining) / draw)
    info.ends = q * (axleAt - want)
    info.shift = -info.ends / math.max(ADRootLane.SHIFT_LEFT, 1 - q)
    return info
end

-- décalage de la voie demandé par le trait d'alignement (m, positif : au large de la machine)
function ADRootLane.shift(mode, lane, placeZ)
    local ad, combine = mode.vehicle.ad, mode.combine
    if ad == nil then
        return 0
    end
    local loop = g_updateLoopIndex or 0
    if ad.fpLaneShiftLoop == loop and ad.fpLaneShiftFor == combine then
        return ad.fpLaneShift or 0
    end
    if ad.fpLaneShiftFor ~= combine then
        ad.fpLaneShift, ad.fpLaneShiftSaid = nil, nil
    end
    ad.fpLaneShiftLoop, ad.fpLaneShiftFor = loop, combine
    local task = ad.taskModule ~= nil and ad.taskModule.getActiveTask ~= nil and ad.taskModule:getActiveTask() or nil
    local backing = task ~= nil and FollowCombineTask ~= nil and task.state ~= nil and task.state == FollowCombineTask.STATE_REVERSING
    local strip = false -- le bras ne dégage que la bande de la benne : elle reste sur sa voie
    if ADRootArm ~= nil and ADRootArm.clearFor ~= nil then
        local _, _, only = ADRootArm.clearFor(combine, mode.vehicle)
        strip = only == true
    end
    local line = nil
    if not backing and not strip and (combine.lastSpeedReal or 0) <= ADRootLane.STOP_SPEED then
        line = ADRootLane.line(mode, lane, placeZ)
    end
    if line == nil or line.remaining > ADRootLane.SHIFT_FAR then
        ad.fpLaneShift, ad.fpLaneShiftSaid = nil, nil
        return 0
    end
    if line.remaining < ADRootLane.SHIFT_HOLD or math.abs(line.off) > ADRootLane.SHIFT_GAP then
        return ad.fpLaneShift or 0
    end
    local shift = math.max(-ADRootLane.SHIFT_MAX, math.min(ADRootLane.SHIFT_MAX, line.shift))
    ad.fpLaneShift = shift
    if math.abs(shift - (ad.fpLaneShiftSaid or 0)) >= ADRootLane.SHIFT_LOG then
        ad.fpLaneShiftSaid = shift
        log("%s : trait d'alignement à %.1f m de sa place le long de %s : le bord de la caisse prolongé passe à %.0f cm %s de l'endroit voulu sous le bout du bras, il y passerait à %.0f cm %s à l'arrivée : la benne se décale de %.0f cm %s%s",
            vehicleName(mode.vehicle), line.remaining, vehicleName(combine),
            math.abs(line.now) * 100, line.now > 0 and "au large" or "côté machine",
            math.abs(line.ends) * 100, line.ends > 0 and "au large" or "côté machine",
            math.abs(shift) * 100, shift > 0 and "au large" or "vers la machine",
            math.abs(line.shift) > ADRootLane.SHIFT_MAX and string.format(" (il en faudrait %.0f)", math.abs(line.shift) * 100) or "")
    end
    return shift
end

-- la place d'origine wp remise sur la voie (même avance le long de la machine) ; nil : place d'origine
function ADRootLane.place(mode, wp, offsetX)
    local lane = ADRootLane.lane(mode)
    if lane == nil or wp == nil then
        return nil
    end
    local combine = mode.combine
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    local lx, _, lz = AutoDrive.worldToLocal(combine, wp.x, wp.y, wp.z, pipeRoot)
    local nx = lane.side * (lane.L + lane.offset + ADRootLane.shift(mode, lane, lz)) + (offsetX or 0)
    local ox, oy, oz = AutoDrive.localDirectionToWorld(combine, nx, 0, lz, pipeRoot)
    local cx, cy, cz = getWorldTranslation(pipeRoot)
    local key = string.format("%s %d %d", tostring(combine), math.floor((lane.L + lane.offset) / 0.05 + 0.5), math.floor(lane.edge / 0.05 + 0.5))
    -- journal : quand la place a tenu LOG_SETTLE (elle bouge de quelques cm pendant que le bras monte)
    local t = now()
    if mode.fpRootLaneKey ~= key then
        mode.fpRootLaneKey, mode.fpRootLaneKeyT = key, t
    end
    if mode.fpRootLaneLog ~= key and (t < mode.fpRootLaneKeyT or t - mode.fpRootLaneKeyT >= ADRootLane.LOG_SETTLE) then
        mode.fpRootLaneLog = key
        log("%s : place le long de %s : bord de caisse côté machine sous le bout du bras, %.0f cm dedans. Axe du tracteur à %.2f m de l'axe de la machine (place d'origine : %.2f m) ; bout du bras à %.2f m, rayon de vidage à %.2f m, bord de caisse à %.2f m de l'axe de la remorque (%s)%s",
            vehicleName(mode.vehicle), vehicleName(combine), (ADRootLane.INSIDE - lane.offset) * 100, lane.L + lane.offset, math.abs(lx), lane.tip - lane.back, lane.ray, lane.edge,
            lane.box.ok and "mesuré" or "pas mesuré, compté d'après la largeur",
            (lane.back > 0 and string.format(" ; bout réel du bras, %.0f cm avant le point de vidage du jeu", lane.back * 100) or "")
                .. (lane.planned and " ; bras compté dans sa position de vidage" or "")
                .. (lane.least > 0.005 and string.format(" ; le rayon de vidage tomberait au-delà de la caisse : benne %.2f m plus loin pour qu'il tombe dedans", lane.least) or "")
                .. (lane.asked ~= 0 and string.format(" ; réglage de décalage %+.2f m : %+.2f m comptés%s", lane.asked, lane.counted,
                    math.abs(lane.asked - lane.counted) < 0.005 and "" or lane.asked > 0 and " (au-delà, le rayon de vidage tomberait à côté de la caisse)" or " (au-delà, la benne serait trop près de la machine ou du pied du bras)") or ""))
    end
    return { x = cx + ox, y = cy + oy, z = cz + oz }
end

local baseGetPipeChaseWayPoint = CombineUnloaderMode.getPipeChaseWayPoint
function CombineUnloaderMode:getPipeChaseWayPoint(offsetX, offsetZ)
    local wayPoint = baseGetPipeChaseWayPoint(self, offsetX, offsetZ)
    local ok, place = FarmPilotCall(ADRootLane.place, self, wayPoint, offsetX)
    if ok and place ~= nil then
        return place
    end
    return wayPoint
end

local baseGetSideChaseOffsetX = CombineUnloaderMode.getSideChaseOffsetX
function CombineUnloaderMode:getSideChaseOffsetX()
    local base = baseGetSideChaseOffsetX(self)
    local ok, lane = FarmPilotCall(ADRootLane.lane, self)
    if ok and lane ~= nil then
        return lane.L + lane.offset
    end
    return base
end

-- ------------------------------------------------------------------------------------------------------------
-- Arrivée le long de la machine : un point de la voie, devant la benne
-- ------------------------------------------------------------------------------------------------------------
-- axe de la machine au sol (dans le sens où AutoDrive la conduit)
local function headingOf(combine)
    local fx, _, fz = AutoDrive.localDirectionToWorld(combine, 0, 0, 1, AutoDrive.getPipeRoot(combine))
    local length = math.sqrt(fx * fx + fz * fz)
    if length < 0.01 then
        return nil
    end
    return fx / length, fz / length
end

-- point à viser à la place de task.chasePos ; nil : la place elle-même
function ADRootLane.aimPoint(task)
    local vehicle, combine, place = task.vehicle, task.combine, task.chasePos
    if vehicle == nil or combine == nil or place == nil or task.chaseSide == nil or task.chaseSide == AutoDrive.CHASEPOS_REAR then
        return nil
    end
    local mode = vehicle.ad ~= nil and vehicle.ad.modes ~= nil and vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
    if mode == nil or mode.combine ~= combine or ADRootLane.lane(mode) == nil then
        return nil
    end
    local fx, fz = headingOf(combine)
    if fx == nil then
        return nil
    end
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local ax, az = vx - place.x, vz - place.z
    local remaining = -(ax * fx + az * fz)      -- m jusqu'à la place, le long de la voie
    local gap = math.abs(ax * fz - az * fx)     -- m d'écart à la voie
    local look = math.max(ADRootLane.LOOK_MIN + ADRootLane.LOOK_PER_M * gap, ADRootLane.LOOK_AHEAD * remaining)
    look = math.min(math.max(look, ADRootLane.LOOK_MIN), ADRootLane.LOOK_MAX)
    if remaining <= look then
        return nil
    end
    local back = remaining - look
    if task.fpLaneAim ~= true then
        task.fpLaneAim = true
        log("%s : arrivée le long de %s par sa voie : place à %.0f m devant, écart à la voie %.1f m", vehicleName(vehicle), vehicleName(combine), remaining, gap)
    end
    return { x = place.x - fx * back, y = place.y, z = place.z - fz * back }
end

local baseFollowChasePoint = FollowCombineTask.followChasePoint
function FollowCombineTask:followChasePoint(dt)
    local ok, aim = FarmPilotCall(ADRootLane.aimPoint, self)
    if not ok or aim == nil then
        return baseFollowChasePoint(self, dt)
    end
    local place = self.chasePos
    self.chasePos = aim
    local okBase, err = pcall(baseFollowChasePoint, self, dt)
    self.chasePos = place
    if not okBase then
        error(err, 0)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Les angles de la caisse côté machine (CornerSense.lua)
-- ------------------------------------------------------------------------------------------------------------
-- distance de l'axe de la machine à l'angle avant et à l'angle arrière de la caisse, du côté tourné vers elle, et
-- angle de la caisse (degrés, positif : l'avant est plus loin de la machine que l'arrière) ; nil : pas mesurée
function ADRootLane.cornerInfo(mode, lane)
    if FPCornerSense == nil or FPCornerSense.body == nil then
        return nil
    end
    local body = FPCornerSense.body(rootOf(mode.vehicle), lane.box.body)
    if body == nil or body.corners == nil then
        return nil
    end
    local combine = mode.combine
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    local function at(corner)
        local x, y, z = localToWorld(body.node, corner[1], 0, corner[2])
        local mx, _, mz = AutoDrive.worldToLocal(combine, x, y, z, pipeRoot)
        return lane.side * mx, mz
    end
    local corners = body.corners
    local lf, lfz = at(corners.FL)
    local lr, lrz = at(corners.RL)
    local rf, rfz = at(corners.FR)
    local rr, rrz = at(corners.RR)
    local info = { front = lf, frontZ = lfz, rear = lr, rearZ = lrz, left = true, width = body.xL - body.xR }
    if rf + rr < lf + lr then
        info.front, info.frontZ, info.rear, info.rearZ, info.left = rf, rfz, rr, rrz, false
    end
    info.length = math.sqrt((info.front - info.rear) ^ 2 + (info.frontZ - info.rearZ) ^ 2)
    if info.length < 0.5 then
        return nil
    end
    info.skew = math.deg(math.asin(math.max(-1, math.min(1, (info.front - info.rear) / info.length))))
    return info
end

-- longueur entre l'attelage et l'essieu de la remorque : ce qu'elle doit rouler tout droit pour perdre 63 % de son
-- angle. Lue comme le capteur de dégagement (FPClearSense.read), sinon une part de la longueur de la caisse
function ADRootLane.drawLength(vehicle, lane)
    local trailer = lane.trailer
    if trailer.fpRootDraw ~= nil then
        return trailer.fpRootDraw
    end
    local draw = nil
    if FPClearSense ~= nil and FPClearSense.read ~= nil then
        local ok, train = pcall(FPClearSense.read, vehicle)
        if ok and type(train) == "table" and type(train.parts) == "table" then
            for _, part in ipairs(train.parts) do
                if part.v == trailer and part.kind == "remorque" and part.hitchL ~= nil and part.axle ~= nil then
                    draw = part.hitchL[2] - part.axle
                    trailer.fpRootAxle = part.axle -- essieu, dans le repère de la remorque
                end
            end
        end
    end
    if draw == nil or draw < ADRootLane.DRAW_MIN or draw > 15 then
        draw = math.max(ADRootLane.DRAW_MIN, ADRootLane.DRAW_SHARE * (lane.box.front - lane.box.back))
    end
    trailer.fpRootDraw = draw
    return draw
end

-- la benne arriverait-elle de travers à sa place ? Tracteur déjà dans l'axe de sa voie, machine arrêtée : la
-- remorque finit de se redresser sur ce qui reste à rouler (angle x exp(-reste / longueur d'attelage)). Trop de
-- travers à l'arrivée : elle recule d'abord (le recul d'origine de la poursuite), puis revient droite
function ADRootLane.arriveStraight(vehicle, task)
    local ad, combine, place = vehicle.ad, task.combine, task.chasePos
    if FollowCombineTask == nil or task.followChasePoint == nil or place == nil or task.chaseSide == nil or task.chaseSide == AutoDrive.CHASEPOS_REAR then
        return
    end
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local lane = mode ~= nil and mode.combine == combine and ADRootLane.lane(mode) or nil
    if lane == nil then
        return
    end
    local fx, fz = headingOf(combine)
    if fx == nil then
        return
    end
    local node = vehicle.components[1].node
    local vx, vy, vz = getWorldTranslation(node)
    local ax, az = vx - place.x, vz - place.z
    local remaining = -(ax * fx + az * fz)
    if math.abs(remaining) > ADRootLane.STRAIGHT_GONE then
        ad.fpLaneStraightN, ad.fpLaneBackN, ad.fpLaneBackSaid = nil, nil, nil
    end
    if task.state ~= FollowCombineTask.STATE_CHASING or (combine.lastSpeedReal or 0) > ADRootLane.STOP_SPEED then
        return
    end
    if remaining < ADRootLane.STRAIGHT_MIN or remaining > ADRootLane.STRAIGHT_FAR then
        return
    end
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    if math.abs(ax * fz - az * fx) > ADRootLane.AXIS_GAP or dx * fx + dz * fz < ADRootLane.AXIS_COS then
        return -- le tracteur n'est pas encore dans l'axe de sa voie
    end
    local corner = ADRootLane.cornerInfo(mode, lane)
    if corner == nil then
        return
    end
    local draw = ADRootLane.drawLength(vehicle, lane)
    local atPlace = math.abs(corner.skew) * math.exp(-remaining / draw)
    if atPlace <= ADRootLane.SKEW_ARRIVE then
        return
    end
    local t = now()
    if (ad.fpLaneStraightN or 0) >= ADRootLane.STRAIGHT_RETRY then
        if ad.fpLaneStraightSaid ~= ad.fpLaneStraightN then
            ad.fpLaneStraightSaid = ad.fpLaneStraightN
            log("%s : caisse encore de travers de %.1f° à %.1f m de sa place le long de %s (%.1f° prévus à l'arrivée) : déjà reculé %d fois pour cette venue, elle continue",
                vehicleName(vehicle), math.abs(corner.skew), remaining, vehicleName(combine), atPlace, ad.fpLaneStraightN)
        end
        return
    end
    ad.fpLaneStraightN = (ad.fpLaneStraightN or 0) + 1
    ad.fpLaneStraightSaid = nil
    task.reverseStartLocation = { x = vx, y = vy, z = vz }
    task.state = FollowCombineTask.STATE_REVERSING
    log("%s : caisse de travers de %.1f° à %.1f m de sa place le long de %s (angle avant côté machine à %.2f m de l'axe de la machine, angle arrière à %.2f m) : elle y arriverait à %.1f°, plus que %.1f° : la benne recule pour arriver droite (%d/%d)",
        vehicleName(vehicle), math.abs(corner.skew), remaining, vehicleName(combine), corner.front, corner.rear, atPlace, ADRootLane.SKEW_ARRIVE,
        ad.fpLaneStraightN, ADRootLane.STRAIGHT_RETRY)
end

-- ------------------------------------------------------------------------------------------------------------
-- En place : relevé au journal, reprise si le bout du bras n'est pas dans la caisse
-- ------------------------------------------------------------------------------------------------------------
-- où est le bout du bras par rapport à la caisse ; nil : la benne n'est pas à sa place
function ADRootLane.placeInfo(mode)
    local lane = ADRootLane.lane(mode)
    if lane == nil then
        return nil
    end
    local combine, box = mode.combine, lane.box
    local tip = AutoDrive.getDischargeNode(combine)
    local tx, ty, tz = getWorldTranslation(tip)
    local bx, _, bz = worldToLocal(box.body, tx, ty, tz)
    local width = box.left - box.right
    local toMachine = -lane.side
    local edgeX = toMachine > 0 and box.left or box.right
    local inside = toMachine * (edgeX - bx)
    local along = (bz - box.back) / math.max(0.1, box.front - box.back)
    if inside < -3 or inside > width + 3 or along < -0.5 or along > 1.5 then
        return nil
    end
    local info = { lane = lane, inside = inside, width = width, along = along, rayInside = inside }
    -- [FP benne-bout-reel-du-bras] bout réel du bras, un peu avant le point de vidage du jeu
    local back = ADRootArm ~= nil and ADRootArm.endBack ~= nil and ADRootArm.endBack(combine) or 0
    inside = inside - back
    info.inside = inside
    -- remorque de travers par rapport à la machine (elle n'a pas fini de se redresser) : degrés
    local ax, _, az = localDirectionToWorld(box.body, 0, 0, 1)
    local mx, _, mz = localDirectionToWorld(AutoDrive.getPipeRoot(combine), 0, 0, 1)
    info.skew = math.abs(math.deg(math.atan2(ax * mz - az * mx, ax * mx + az * mz)))
    if info.skew > 90 then
        info.skew = 180 - info.skew
    end
    -- les deux angles de la caisse côté machine, mesurés sur la carrosserie
    info.corner = ADRootLane.cornerInfo(mode, lane)
    info.tipAt = lane.side * AutoDrive.worldToLocal(combine, tx, ty, tz, AutoDrive.getPipeRoot(combine)) - back
    local rx, ry, rz = ADRootLane.rayLanding(combine, tip, box)
    if rx ~= nil then
        local lx = worldToLocal(box.body, rx, ry, rz)
        info.rayInside = toMachine * (edgeX - lx)
    end
    info.tipIn = inside >= 0 and inside <= width
    info.rayIn = info.rayInside >= 0 and info.rayInside <= width
    if combine.getCurrentDischargeNode ~= nil then
        local node = combine:getCurrentDischargeNode()
        local target = node ~= nil and node.dischargeObject or nil
        info.seen = target ~= nil and (target == lane.trailer or rootOf(target) == rootOf(mode.vehicle))
    end
    if combine.getDischargeState ~= nil and Dischargeable ~= nil then
        info.discharging = combine:getDischargeState() ~= Dischargeable.DISCHARGE_STATE_OFF
    end
    return info
end

function ADRootLane.watchPlace(vehicle, task)
    local ad = vehicle.ad
    local combine = task.combine
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    if mode == nil or mode.combine ~= combine then
        return
    end
    local t = now()
    if (vehicle.lastSpeedReal or 0) > ADRootLane.STOP_SPEED then
        ad.fpLaneStopT, ad.fpLaneSeen = nil, nil
        return
    end
    ad.fpLaneStopT = ad.fpLaneStopT or t
    local stopped = t - ad.fpLaneStopT
    if stopped < ADRootLane.PLACE_STOP_MS or ad.fpLaneSeen == 2 then
        return
    end
    local info = ADRootLane.placeInfo(mode)
    if info == nil then
        return
    end
    if info.seen and info.discharging then
        ad.fpLaneRetries = nil
    end
    -- le bras se met en position de vidage (RootHarvesterArm.lua) : la place est relevée quand il y est
    local arm = combine.ad ~= nil and combine.ad.fpArm or nil
    if arm ~= nil and arm.root == rootOf(vehicle) and arm.tools ~= nil and #arm.tools > 0 and stopped < ADRootLane.PLACE_SETTLE_MS
        and (arm.phase ~= "place" or arm.lowering or arm.rising) then
        return
    end
    if ad.fpLaneSeen == nil then
        ad.fpLaneSeen = 1
        log("%s : en place le long de %s : bout du bras à %.0f cm dans la caisse (voulu %.0f cm, caisse de %.2f m), rayon de vidage à %.0f cm, à %.0f %% de la longueur de la caisse, remorque à %.1f° de l'axe de la machine ; le jeu %s la caisse%s%s%s",
            vehicleName(vehicle), vehicleName(combine), info.inside * 100, (ADRootLane.INSIDE - info.lane.offset) * 100, info.width, info.rayInside * 100, info.along * 100, info.skew,
            info.seen and "voit" or "ne voit pas", info.discharging and ", la machine vide" or ", la machine ne vide pas",
            (arm ~= nil and arm.under ~= nil and arm.top ~= nil) and string.format(" ; dessous du bras à %.2f m du sol, %.2f m au-dessus de ce qu'il a sous lui", arm.under, arm.under - arm.top) or "",
            info.corner ~= nil and string.format(" ; angles de la caisse côté machine (carrosserie de %.2f m de large) : avant à %.2f m de l'axe de la machine, arrière à %.2f m, %.0f cm d'écart entre les deux (%.1f°), bout du bras à %.2f m ; décalage par le trait d'alignement %.0f cm",
                info.corner.width, info.corner.front, info.corner.rear, math.abs(info.corner.front - info.corner.rear) * 100, math.abs(info.corner.skew), info.tipAt or 0, (ad.fpLaneShift or 0) * 100)
                or " ; angles de la caisse pas mesurés")
    end
    if stopped < ADRootLane.PLACE_RETRY_MS then
        return
    end
    ad.fpLaneSeen = 2
    if info.lane.box.ok and (not info.tipIn or not info.rayIn) and not info.seen and not info.discharging
        and FollowCombineTask ~= nil and task.followChasePoint ~= nil and task.state == FollowCombineTask.STATE_CHASING
        and (ad.fpLaneRetries or 0) < ADRootLane.PLACE_RETRY then
        ad.fpLaneRetries = (ad.fpLaneRetries or 0) + 1
        local x, y, z = getWorldTranslation(vehicle.components[1].node)
        task.reverseStartLocation = { x = x, y = y, z = z }
        task.state = FollowCombineTask.STATE_REVERSING
        log("%s : bout du bras hors de la caisse (%.0f cm) et la machine ne vide pas : la benne recule et revient (%d/%d)",
            vehicleName(vehicle), math.min(info.inside, info.rayInside) * 100, ad.fpLaneRetries, ADRootLane.PLACE_RETRY)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Avant le bras : la benne ne s'engage dessous que quand il est assez haut
-- ------------------------------------------------------------------------------------------------------------
-- zone du bras le long de la machine (repère du châssis qui porte le bras) : zMin, zMax, côté, distance du bout
function ADRootLane.armZone(combine)
    local tip = AutoDrive.getDischargeNode(combine)
    local pipeRoot = AutoDrive.getPipeRoot(combine)
    if tip == nil or pipeRoot == nil then
        return nil
    end
    local x, y, z = getWorldTranslation(tip)
    local tx, _, tz = AutoDrive.worldToLocal(combine, x, y, z, pipeRoot)
    local zMin, zMax = tz, tz
    local nodes = combine.spec_pipe ~= nil and combine.spec_pipe.nodes or nil
    local foot = nodes ~= nil and nodes[1] ~= nil and nodes[1].node or nil
    if foot ~= nil and foot ~= 0 then
        local fx, fy, fz = getWorldTranslation(foot)
        local _, _, lz = AutoDrive.worldToLocal(combine, fx, fy, fz, pipeRoot)
        zMin, zMax = math.min(zMin, lz), math.max(zMax, lz)
    end
    return {
        zMin = zMin - ADRootLane.ARM_ZONE, zMax = zMax + ADRootLane.ARM_ZONE, side = tx >= 0 and 1 or -1, tip = math.abs(tx),
        half = ((combine.size ~= nil and combine.size.width) or 3) / 2, pipeRoot = pipeRoot
    }
end

-- true : la benne est retenue cette image
function ADRootLane.hold(vehicle, task, dt)
    local combine = task.combine
    local ad = vehicle.ad
    if ad == nil or ADRootArm == nil or combine == nil or combine.ad == nil or combine.ad.fpArm == nil then
        if ad ~= nil then
            ad.fpArmHold, ad.fpArmHoldHere = nil, nil
        end
        return false
    end
    local clear, why, stripOnly, holdHere = ADRootArm.clearFor(combine, vehicle)
    if holdHere then
        -- déjà sous le bras, qui monte pour elle (elle repart, ou une partie plus haute de l'attelage vient dessous)
        local t = now()
        if ad.fpArmHoldHere == nil or t < ad.fpArmHoldHere or t - ad.fpArmHoldHere > ADRootLane.HOLD_LOG_MS then
            log("%s : sous le bras de %s, qui monte : la benne attend sur place qu'il soit assez haut", vehicleName(vehicle), vehicleName(combine))
        end
        ad.fpArmHoldHere = t
        vehicle.ad.specialDrivingModule:stopVehicle()
        vehicle.ad.specialDrivingModule:update(dt)
        return true
    end
    local zone = ADRootLane.armZone(combine)
    if zone == nil then
        return false
    end
    local node = vehicle.components[1].node
    local nose = CombineUnloaderMode.getNoseAhead ~= nil and CombineUnloaderMode.getNoseAhead(vehicle) or ((vehicle.size ~= nil and vehicle.size.length or 6) / 2)
    local wx, wy, wz = localToWorld(node, 0, 0, nose)
    local lx, _, lz = AutoDrive.worldToLocal(combine, wx, wy, wz, zone.pipeRoot)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local hx, _, hz = AutoDrive.worldDirectionToLocal(combine, dx, 0, dz, zone.pipeRoot)
    local hl = math.sqrt(hx * hx + hz * hz)
    if hl < 0.01 then
        return false
    end
    hx, hz = hx / hl, hz / hl
    local chasing = FollowCombineTask ~= nil and task.followChasePoint ~= nil and task.state == FollowCombineTask.STATE_CHASING
    local backOff = false
    if clear and stripOnly then
        -- le bras ne dégage que la bande de la benne : dessous seulement dans l'axe de la voie ; en poursuite la
        -- benne recule pour y revenir, sur un trajet calculé elle attend avant le bras
        local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
        local lane = mode ~= nil and mode.combine == combine and ADRootLane.lane(mode) or nil
        if lane ~= nil then
            local rx, ry, rz = getWorldTranslation(node)
            local rootX = AutoDrive.worldToLocal(combine, rx, ry, rz, zone.pipeRoot)
            if math.abs(zone.side * rootX - (lane.L + lane.offset)) > ADRootLane.AXIS_GAP or hz < ADRootLane.AXIS_COS then
                clear, why, backOff = false, "le bras ne dégage que la bande de la benne et la benne n'est pas dans l'axe de sa voie", chasing
            end
        end
    end
    if clear then
        if ad.fpArmHold then
            ad.fpArmHold = nil
            log("%s : le bras de %s est en position, la benne repart", vehicleName(vehicle), vehicleName(combine))
        end
        return false
    end
    -- le bras n'est pas prêt : la benne va-t-elle s'engager dessous ?
    if task.STATE_REVERSING ~= nil and task.state == task.STATE_REVERSING then
        return false -- elle recule : elle s'éloigne du bras
    end
    local toArm = zone.side * lx
    if toArm < -zone.half or toArm > zone.tip + 6 then
        return false -- de l'autre côté de la machine, ou loin de sa voie
    end
    local gap = nil
    if hz > 0.3 and lz < zone.zMin then
        gap = zone.zMin - lz -- même sens que la machine, derrière le bras
    elseif hz < -0.3 and lz > zone.zMax then
        gap = lz - zone.zMax -- de face, devant le bras
    end
    if gap == nil or gap > ADRootLane.GATE_FAR then
        ad.fpArmHold = nil
        return false -- déjà sous le bras, de travers, ou loin
    end
    local speed = math.max(0, (vehicle.lastSpeedReal or 0) * 1000)
    local reach = ADRootLane.GATE_BEFORE + speed * ADRootLane.GATE_REACT + speed * speed / (2 * ADRootLane.GATE_BRAKE)
    if not ad.fpArmHold and gap > reach then
        return false
    end
    if backOff then
        local t = now()
        if ad.fpArmBackT == nil or t < ad.fpArmBackT or t - ad.fpArmBackT > ADRootLane.BACK_WAIT then
            ad.fpArmBackT = t
            local x, y, z = getWorldTranslation(node)
            task.reverseStartLocation = { x = x, y = y, z = z }
            task.state = FollowCombineTask.STATE_REVERSING
            log("%s : %s (%s) : la benne recule pour revenir dans l'axe", vehicleName(vehicle), tostring(why), vehicleName(combine))
            return false
        end
    end
    if not ad.fpArmHold then
        ad.fpArmHold = true
        log("%s : arrêt à %.1f m du bras de %s : %s", vehicleName(vehicle), gap, vehicleName(combine), tostring(why))
    end
    vehicle.ad.specialDrivingModule:stopVehicle()
    vehicle.ad.specialDrivingModule:update(dt)
    return true
end

-- true : la benne a été arrêtée cette image, sa tâche ne roule pas ; sinon sa place est relevée quand elle s'arrête
-- benne arrêtée par ses capteurs d'angles devant la machine qu'elle rejoint (partie trop près, tournée vers elle) :
-- au lieu d'attendre là, elle recule une fois (le recul de la tâche, qui donne de la place) et revient par sa voie
function ADRootLane.backOff(vehicle, task)
    local sense = FPCornerSense
    if sense == nil or sense.stopInfo == nil or FollowCombineTask == nil or task.state ~= FollowCombineTask.STATE_CHASING then
        return
    end
    local stopped, object, forwards, seconds = sense.stopInfo(vehicle)
    if not stopped or object == nil or not forwards or seconds < ADRootLane.STUCK_WAIT then
        return
    end
    local combine = task.combine
    if object ~= combine and (object.getRootVehicle == nil or object:getRootVehicle() ~= combine) then
        return
    end
    local ad = vehicle.ad
    if (ad.fpLaneBackN or 0) >= ADRootLane.STUCK_RETRY then
        if ad.fpLaneBackSaid ~= ad.fpLaneBackN then
            ad.fpLaneBackSaid = ad.fpLaneBackN
            log("%s : de nouveau arrêtée par ses capteurs d'angles devant %s, déjà reculé %d fois pour cette venue : elle attend",
                vehicleName(vehicle), vehicleName(combine), ad.fpLaneBackN)
        end
        return
    end
    ad.fpLaneBackN = (ad.fpLaneBackN or 0) + 1
    ad.fpLaneBackSaid = nil
    local vx, vy, vz = getWorldTranslation(vehicle.components[1].node)
    task.reverseStartLocation = { x = vx, y = vy, z = vz }
    task.state = FollowCombineTask.STATE_REVERSING
    log("%s : arrêtée par ses capteurs d'angles devant %s depuis %.0f s : la benne recule pour revenir par sa voie (%d/%d)",
        vehicleName(vehicle), vehicleName(combine), seconds, ad.fpLaneBackN, ADRootLane.STUCK_RETRY)
end

-- ------------------------------------------------------------------------------------------------------------
-- Benne à sa place, vidage à l'arrêt (EmptyHarvesterTask) : elle ne cherche plus le bras en avançant
-- ------------------------------------------------------------------------------------------------------------
-- Dès que rien ne tombait, la tâche faisait avancer la benne tout droit à 8 km/h, jusqu'à 30 m de la machine : un vidage
-- coupé la faisait sortir de sous le bras, puis du champ. Arracheuse et moissonneuse : elle avance seulement si le bout
-- du bras (de la goulotte) est encore devant la caisse à remplir (benne arrêtée trop court, remorque suivante), et en
-- Strict jamais si son nez sortirait du champ. Sinon elle attend sur place ; rien au bout de MAX_STUCK_TIME (60 s) : la
-- tâche recule et revient. Moissonneuse : la ligne de coupe borne toujours l'avance (CombineUnloaderModeCutLine.lua).
-- journal : arracheuse dans sa section, moissonneuse avec les autres lignes de la benne qui la suit
local function stopLog(combine, fmt, ...)
    if ADRootHarvester.isRoot(combine) then
        log(fmt, ...)
    else
        print(string.format("[AD-Poursuite] " .. fmt, ...))
    end
end

local function armWord(combine)
    return ADRootHarvester.isRoot(combine) and "du bras" or "de la goulotte"
end

-- où est le bout du bras le long de la caisse à remplir : part de sa longueur (0 arrière, 1 avant), longueur ; nil : inconnu
function ADRootLane.tipAlong(mode)
    local combine = mode ~= nil and mode.combine or nil
    if combine == nil or mode.targetFillNode == nil or not AutoDrive.isPipeOut(combine)
        or (ADRootHarvester.isRoot(combine) and not ADRootHarvester.isUnfolded(combine)) then
        return nil
    end
    local trailer = g_currentMission.nodeToObject[mode.targetFillNode]
    local tip = AutoDrive.getDischargeNode(combine)
    if trailer == nil or trailer.components == nil or trailer.components[1] == nil or tip == nil then
        return nil
    end
    local box = ADRootLane.box(trailer, mode.targetFillNode)
    local tx, ty, tz = getWorldTranslation(tip)
    local _, _, bz = worldToLocal(box.body, tx, ty, tz)
    local length = math.max(0.1, box.front - box.back)
    return (bz - box.back) / length, length
end

-- nez de la benne encore dans le champ ahead m plus loin
function ADRootLane.noseInField(vehicle, ahead)
    local nose = CombineUnloaderMode.getNoseAhead ~= nil and CombineUnloaderMode.getNoseAhead(vehicle) or ((vehicle.size ~= nil and vehicle.size.length or 6) / 2)
    local x, y, z = localToWorld(vehicle.components[1].node, 0, 0, nose + ahead)
    return AutoDrive.checkIsOnField(x, y, z) == true
end

-- true : la benne attend sur place cette image (rien ne tombe, elle allait avancer)
function ADRootLane.stay(task, dt)
    local vehicle, combine = task.vehicle, task.combine
    if vehicle == nil or vehicle.ad == nil or combine == nil or not ADRootHarvester.isEmptiedAtStop(combine) then
        return false
    end
    local mode = vehicle.ad.modes ~= nil and vehicle.ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local t = now()
    local along, length = nil, nil
    if mode ~= nil and mode.combine == combine then
        if task.fpFillT == nil or t < task.fpFillT or t - task.fpFillT >= ADRootLane.POSE_REFRESH then
            -- remorque pleine : la suivante est à remplir, c'est sur elle que se lit la place
            task.fpFillT = t
            local unit, node, aim = AutoDrive.getNextFreeDischargeableUnit(vehicle)
            if unit ~= nil and node ~= nil and node ~= mode.targetFillNode then
                mode.targetFillUnit, mode.targetFillNode, mode.targetAutoAimTargetNode = unit, node, aim
            end
        end
        along, length = ADRootLane.tipAlong(mode)
    end
    local why = nil
    if along == nil then
        why = "place pas mesurée (bras ou goulotte repliés, ou caisse à remplir pas trouvée)"
    elseif along <= (task.fpCreep and ADRootLane.CREEP_TO or ADRootLane.CREEP_FROM) then
        why = string.format("le bout %s est au-dessus de la caisse ou déjà derrière", armWord(combine))
    elseif (along - 0.5) * length > ADRootLane.CREEP_MAX then
        why = string.format("bout %s à plus de %.0f m devant", armWord(combine), ADRootLane.CREEP_MAX)
    elseif AutoDrive.getSetting("restrictToField", vehicle) == "strict" and not ADRootLane.noseInField(vehicle, ADRootLane.CREEP_FIELD) then
        why = "bord du champ devant son nez, en Strict elle ne sort pas"
    end
    if why == nil then
        if not task.fpCreep then
            task.fpCreep = true
            stopLog(combine, "%s : arrêtée trop court le long de %s (bout %s %.1f m devant le milieu de la caisse) : elle avance jusque dessous",
                vehicleName(vehicle), vehicleName(combine), armWord(combine), (along - 0.5) * length)
        end
        return false
    end
    task.fpCreep = nil
    if task.fpStayT == nil or t < task.fpStayT or t - task.fpStayT >= ADRootLane.STAY_LOG_MS or task.fpStayWhy ~= why then
        task.fpStayT, task.fpStayWhy = t, why
        local level, capacity = AutoDrive.getObjectFillLevels(combine)
        local root = rootOf(combine)
        local out = AutoDrive.isPipeOut(combine)
        stopLog(combine, "%s : %s ne vide pas (%s, moteur %s, trémie %.0f %%, bout %s à %s de la caisse) : la benne ne bouge pas (%s)",
            vehicleName(vehicle), vehicleName(combine),
            ADRootHarvester.isRoot(combine) and (out and "bras sorti" or "bras replié") or (out and "goulotte sortie" or "goulotte repliée"),
            (root.getIsMotorStarted ~= nil and root:getIsMotorStarted()) and "en marche" or "coupé",
            (level or 0) / math.max(1, capacity or 1) * 100, armWord(combine), along ~= nil and string.format("%.0f %%", along * 100) or "?", why)
    end
    vehicle.ad.specialDrivingModule:stopVehicle()
    vehicle.ad.specialDrivingModule:update(dt)
    return true
end

-- appelé par EmptyHarvesterTask:update juste avant de faire avancer la benne (vidage à l'arrêt)
local baseStopAtCutLine = EmptyHarvesterTask.stopAtCutLine
function EmptyHarvesterTask:stopAtCutLine(dt)
    local ok, stays = FarmPilotCall(ADRootLane.stay, self, dt)
    if ok and stays == true then
        return true
    end
    return baseStopAtCutLine ~= nil and baseStopAtCutLine(self, dt) or false
end

-- vidage à l'arrêt : début et fin de chaque coulée au journal ; tant que ça coule, la benne n'est pas « bloquée » (sans
-- ça, un vidage de plus de 60 s la faisait reculer)
function ADRootLane.watchFlow(task)
    if EmptyHarvesterTask == nil or task.state ~= EmptyHarvesterTask.STATE_UNLOADING then
        task.fpFlow, task.fpFlowFill, task.fpFlowT = nil, nil, nil
        return
    end
    local combine = task.combine
    if combine.getDischargeState == nil or Dischargeable == nil then
        return
    end
    local flowing = combine:getDischargeState() ~= Dischargeable.DISCHARGE_STATE_OFF
    local t = now()
    local level, capacity = AutoDrive.getObjectFillLevels(combine)
    local fill = (level or 0) / math.max(1, capacity or 1) * 100
    -- ça vide vraiment : la trémie a baissé de FLOW_STEP. Une coulée hachée (rayon de vidage au bord de la caisse, vue
    -- le 23/12 : 150 coupures en 70 s, trémie toujours à 49 %) ne compte pas
    if task.fpFlowFill == nil or fill > task.fpFlowFill or task.fpFlowFill - fill >= ADRootLane.FLOW_STEP * 100 then
        if task.fpFlowFill ~= nil and fill < task.fpFlowFill then
            task.vehicle.ad.fpLaneOutN = nil
        end
        task.fpFlowFill, task.fpFlowT = fill, t
        if flowing and task.stuckTimer ~= nil then
            task.stuckTimer:timer(false)
        end
    end
    local f = task.fpFlow
    if f ~= nil and f.on == flowing then
        return
    end
    local quiet = false
    if f ~= nil and not flowing and t - f.t < ADRootLane.FLOW_CUT then
        -- coulée hachée : une ligne toutes les STAY_LOG_MS, avec où tombe le rayon de vidage
        quiet = true
        task.fpCuts = (task.fpCuts or 0) + 1
        if task.fpCutsT == nil or t < task.fpCutsT or t - task.fpCutsT >= ADRootLane.STAY_LOG_MS then
            local ad = task.vehicle.ad
            local mode = ad ~= nil and ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
            local info = mode ~= nil and mode.combine == combine and ADRootHarvester.isRoot(combine) and ADRootLane.placeInfo(mode) or nil
            stopLog(combine, "%s : coulée hachée sur %s : %d coupure(s) de moins de %.1f s depuis la dernière ligne, trémie %.0f %%%s",
                vehicleName(task.vehicle), vehicleName(combine), task.fpCuts, ADRootLane.FLOW_CUT / 1000, fill,
                info ~= nil and string.format(" ; bout du bras à %.0f cm dans la caisse, rayon de vidage à %.0f cm (caisse de %.2f m)", info.inside * 100, info.rayInside * 100, info.width) or "")
            task.fpCutsT, task.fpCuts = t, 0
        end
    elseif flowing and f ~= nil and task.fpCutsT ~= nil and t - f.t < ADRootLane.FLOW_NONE then
        quiet = true -- reprise d'une coulée hachée
    end
    if quiet then
        f = nil
    elseif flowing then
        stopLog(combine, "%s : vidage de %s commencé (trémie %.0f %%)", vehicleName(task.vehicle), vehicleName(combine), fill)
    elseif f ~= nil then
        stopLog(combine, "%s : vidage de %s arrêté après %.1f s (trémie %.0f %% -> %.0f %%)", vehicleName(task.vehicle), vehicleName(combine), (t - f.t) / 1000, f.fill, fill)
    end
    task.fpFlow = { on = flowing, t = t, fill = fill }
end

-- vidage à l'arrêt, plus rien ne tombe depuis FLOW_NONE et le bout du bras ou le rayon de vidage est hors de la caisse en
-- travers : attendre n'y changera rien, la benne recule (le recul de la tâche) et sera rappelée à la bonne place
function ADRootLane.replace(vehicle, task)
    local combine, ad = task.combine, vehicle.ad
    if EmptyHarvesterTask == nil or task.state ~= EmptyHarvesterTask.STATE_UNLOADING or task.fpFlowT == nil then
        return
    end
    local t = now()
    if t - task.fpFlowT < ADRootLane.FLOW_NONE or (vehicle.lastSpeedReal or 0) > ADRootLane.STOP_SPEED or (task.fpFlowFill or 0) <= 0.1 then
        return
    end
    local arm = combine.ad ~= nil and combine.ad.fpArm or nil
    if arm ~= nil and arm.root == rootOf(vehicle) and (arm.lowering or arm.rising) then
        return -- le bras n'a pas fini de se mettre en position
    end
    if (ad.fpLaneOutN or 0) >= ADRootLane.PLACE_RETRY then
        return
    end
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    local info = mode ~= nil and mode.combine == combine and ADRootLane.placeInfo(mode) or nil
    if info == nil or not info.lane.box.ok or info.along < 0 or info.along > 1 then
        return
    end
    local ray = info.rayInside
    if ray >= ADRootLane.RAY_EDGE and ray <= info.width - ADRootLane.RAY_EDGE then
        return -- le rayon de vidage est dans la caisse : ce n'est pas la place en travers
    end
    ad.fpLaneOutN = (ad.fpLaneOutN or 0) + 1
    local x, y, z = getWorldTranslation(vehicle.components[1].node)
    task.reverseStartLocation = { x = x, y = y, z = z }
    task.state = EmptyHarvesterTask.STATE_REVERSING
    log("%s : plus rien ne tombe depuis %.0f s le long de %s (trémie %.0f %%), bout du bras à %.0f cm dans la caisse, rayon de vidage à %.0f cm : la benne recule et libère la place (%d/%d) ; elle est rappelée si la machine attend encore",
        vehicleName(vehicle), (t - task.fpFlowT) / 1000, vehicleName(combine), task.fpFlowFill, info.inside * 100, ray * 100, ad.fpLaneOutN, ADRootLane.PLACE_RETRY)
end

-- fin du trajet calculé remise sur la voie : décalage en travers de la machine, complet FIT_FLAT m avant la place, nul là
-- où est la benne. Sert quand le bras et l'attelage ont été mesurés après le calcul du trajet
function ADRootLane.fitPath(vehicle, task)
    local combine, ad = task.combine, vehicle.ad
    if EmptyHarvesterTask == nil or task.state ~= EmptyHarvesterTask.STATE_DRIVING or task.routeIsPartial
        or (combine.lastSpeedReal or 0) > ADRootLane.STOP_SPEED or ad.drivePathModule == nil or ad.drivePathModule.getWayPoints == nil then
        return
    end
    local arm = combine.ad ~= nil and combine.ad.fpArm or nil
    if arm == nil or arm.hAll == nil or arm.root ~= rootOf(vehicle) or arm.phase == "restore" then
        return -- bras pas encore réglé pour cette benne
    end
    local t = now()
    if task.fpFitT ~= nil and t >= task.fpFitT and t - task.fpFitT < ADRootLane.POSE_REFRESH then
        return
    end
    task.fpFitT = t
    local mode = ad.modes ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    if mode == nil or mode.combine ~= combine then
        return
    end
    mode.fpRootPose, mode.fpRootLane = nil, nil -- relue avec la mesure de l'attelage qui vient d'arriver
    local lane = ADRootLane.lane(mode)
    local points, index = ad.drivePathModule:getWayPoints()
    if lane == nil or points == nil or #points < 2 or index == nil then
        return
    end
    local last, before = points[#points], points[#points - 1]
    local base = AutoDrive.getPipeRoot(combine)
    local ex, ez = last.x - before.x, last.z - before.z
    local el = math.sqrt(ex * ex + ez * ez)
    local hx, _, hz = AutoDrive.worldDirectionToLocal(combine, ex, 0, ez, base)
    if el < 0.1 or hz / el < ADRootLane.FIT_COS then
        return
    end
    local lx = AutoDrive.worldToLocal(combine, last.x, last.y or 0, last.z, base)
    local at, want = lane.side * lx, lane.L + lane.offset
    local gap = want - at
    if math.abs(gap) < ADRootLane.FIT_GAP or math.abs(gap) > ADRootLane.FIT_MAX + (lane.back or 0) then -- [FP benne-bout-reel-du-bras] place du bout réel
        return
    end
    -- distance de chaque point à la place, le long du trajet
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local rest, toEnd = 0, {}
    for i = #points, index, -1 do
        local nextPoint = points[i + 1]
        if nextPoint ~= nil then
            rest = rest + math.sqrt((nextPoint.x - points[i].x) ^ 2 + (nextPoint.z - points[i].z) ^ 2)
        end
        toEnd[i] = rest
    end
    local first = points[index]
    if first == nil then
        return
    end
    local total = rest + math.sqrt((first.x - vx) ^ 2 + (first.z - vz) ^ 2)
    if total < ADRootLane.FIT_MIN then
        return
    end
    local dx, _, dz = AutoDrive.localDirectionToWorld(combine, lane.side * gap, 0, 0, base)
    local fade = math.min(25, total - ADRootLane.FIT_FLAT)
    -- « limité au champ » strict : le point décalé reste dans le champ, avec FIT_HALF m de plus du côté du décalage
    local strict = AutoDrive.getSetting("restrictToField", vehicle) == "strict"
    local sx, sz = dx / math.abs(gap) * ADRootLane.FIT_HALF, dz / math.abs(gap) * ADRootLane.FIT_HALF
    local shifted = {}
    for i = index, #points do
        local share = math.max(0, math.min(1, (ADRootLane.FIT_FLAT + fade - toEnd[i]) / fade))
        if share > 0 then
            local moved = {} -- copie : le point d'origine peut servir ailleurs
            for key, value in pairs(points[i]) do
                moved[key] = value
            end
            moved.x, moved.z = moved.x + dx * share, moved.z + dz * share
            if strict and AutoDrive.checkIsOnField(points[i].x, points[i].y or 0, points[i].z) == true
                and AutoDrive.checkIsOnField(moved.x + sx, moved.y or 0, moved.z + sz) ~= true then
                if not task.fpFitEdge then
                    task.fpFitEdge = true
                    log("%s : bras de %s réglé pour elle : fin du trajet à décaler de %.0f cm %s, mais le point décalé (%.0f, %.0f) sortirait du champ : trajet laissé (limité au champ : strict)",
                        vehicleName(vehicle), vehicleName(combine), math.abs(gap) * 100, gap > 0 and "au large" or "vers la machine", moved.x, moved.z)
                end
                return
            end
            shifted[i] = moved
        end
    end
    for i, moved in pairs(shifted) do
        points[i] = moved
    end
    log("%s : bras de %s réglé pour elle : la fin de son trajet passait à %.2f m de l'axe de la machine, la place est à %.2f m : trajet décalé de %.0f cm %s, %.0f m avant d'arriver",
        vehicleName(vehicle), vehicleName(combine), at, want, math.abs(gap) * 100, gap > 0 and "au large" or "vers la machine", total)
end

function ADRootLane.gate(vehicle, task, dt)
    local held = ADRootLane.hold(vehicle, task, dt)
    if vehicle.ad ~= nil and task.combine ~= nil and ADRootHarvester.isEmptiedAtStop(task.combine) then
        ADRootLane.watchFlow(task)
    end
    if not held and vehicle.ad ~= nil and task.combine ~= nil and ADRootHarvester.isRoot(task.combine) then
        ADRootLane.watchPlace(vehicle, task)
        ADRootLane.arriveStraight(vehicle, task)
        ADRootLane.backOff(vehicle, task)
        ADRootLane.fitPath(vehicle, task)
        ADRootLane.replace(vehicle, task)
    end
    return held
end

local baseTaskModuleUpdate = ADTaskModule.update
function ADTaskModule:update(dt)
    local task = self.activeTask
    if task ~= nil and task.update ~= nil and task.combine ~= nil and self.vehicle ~= nil then
        local ok, held = FarmPilotCall(ADRootLane.gate, self.vehicle, task, dt)
        if ok and held == true then
            return
        end
    end
    return baseTaskModuleUpdate(self, dt)
end
