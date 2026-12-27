-- ============================================================================================================
-- FarmPilot : AutonomousHeaderBackIn.lua
-- Mode Autonome, moissonneuse équipée seule : la remorque porte-barre est RECULÉE dans l'entrée du champ, en biais,
-- pour que la moissonneuse arrive par le chemin et prenne sa barre sans aller plus loin.
--
-- Règle (12/11) :
-- - Quand : au départ, côté du cadre de la barre encombré au bout de la route du champ, et rien de dégagé à moins
--   de BACKIN_PREFER m avant (culture des deux côtés du chemin, étang...). Il faut : le champ d'un côté du chemin et
--   le cadre de la barre de l'autre côté de la remorque ; le chemin qui continue tout droit après l'entrée ; la
--   moissonneuse qui arrive par le même chemin, dans le même sens.
-- - Le tracteur ne tourne pas dans l'entrée : il la dépasse sur le chemin, s'arrête, puis recule en poussant la
--   remorque dans le champ, à BACKIN_ANGLE ° du chemin (Tasks/HeaderBackInTask.lua).
-- - Où : le cadre de la barre regarde le chemin, juste assez loin dans le champ pour que la moissonneuse, qui roule
--   au milieu du chemin, n'ait qu'un virage de (90 - BACKIN_ANGLE) ° puis une ligne droite jusqu'au cadre. Le chemin
--   doit être droit BACKIN_ALIGN m avant ce virage (la moissonneuse y est alignée) : quand le chemin est court avant
--   le point du champ, la remorque entre dans le champ un peu plus loin que ce point.
-- - Remorque en place : la moissonneuse vient par le réseau, lâche la route avant ce virage et suit une courbe
--   calculée jusque devant le cadre (pas de recherche de chemin). Pas de courbe d'où elle est : recherche de chemin,
--   comme avant.
-- - Marche arrière ratée (bloquée, trop de travers, pas finie), ou cadre pas tourné vers le chemin à la fin :
--   endroit suivant, comme un endroit encombré (AutonomousHeaderSpot.lua : moveOn).
-- - La culture sous la remorque et devant le cadre est celle du champ à récolter ; de l'autre côté du chemin, rien
--   ne roule dans la culture : le tracteur s'arrête décalé de BACKIN_BIAS m vers le champ (son nez passe en face
--   pendant la marche arrière), et BACKIN_OTHER_MIN m doivent y être dégagés.
-- - Pas de marche arrière si un obstacle (arbre, clôture, bâtiment, véhicule) est là où la remorque recule et
--   finit, ou devant le cadre.
-- - La remorque finit un peu moins tournée que l'axe de la marche arrière (BACKIN_AXIS_EXTRA). La courbe de la
--   moissonneuse est calculée sur le vrai cadre : si la place manque pour arriver dans son axe, elle arrive jusqu'à
--   10° moins tournée (BACKIN_SLANTS) ou plus près (BACKIN_FINAL_MIN) et finit de s'aligner en avançant dessus.
-- - La moissonneuse lâche sa route dès que cette courbe existe d'où elle est (au plus tôt BACKIN_LEAD m avant le
--   virage, recalculée toutes les BACKIN_RETRY ms), au plus tard au début du virage.
--
-- Règle (16/11, champ 52 : muret en pierre bas le long d'un chemin à une voie, le MF décalé de 1,5 m vers le champ
-- s'est collé au muret et y est resté) : les objets fixes (muret, clôture, poteau, arbre, bâtiment) sont vus AVANT,
-- pas seulement la culture (fixedHit : le masque des objets du capteur avant, qui voit un muret bas) :
-- - Bande où le tracteur et la remorque roulent décalés de BACKIN_BIAS m après l'entrée : un objet fixe dessus
--   (largeur de l'attelage plus BACKIN_BAND_MARGIN m de chaque côté), pas de décalage, le tracteur reste au milieu
--   du chemin. Un objet fixe au milieu du chemin aussi : pas de marche arrière.
-- - Entre le chemin et la place de la remorque reculée (la caisse de la remorque pendant la marche arrière, aux
--   BACKIN_SWEEP de son trajet, et l'axe de la marche arrière) : un objet fixe là, le champ est FERMÉ (muret,
--   clôture entre le chemin et le champ) : pas de marche arrière dans le champ, la barre est reculée en travers du
--   chemin quand c'est possible (AutonomousHeaderCross.lua : crossTry), sinon l'endroit suivant.
-- - De l'autre côté du chemin, là où le nez du tracteur passe pendant la marche arrière : pas d'objet fixe non plus.
-- - Au début de la marche arrière le nez du tracteur part d'abord vers le champ (jusqu'à BACKIN_COUNTER_SWING m
--   au-delà de sa largeur, mesuré hors jeu) : un objet fixe là (muret qui longe le chemin jusqu'à l'arrêt), le
--   champ est fermé aussi.
-- - Le cadre de la barre du côté du champ : pas de marche arrière dans le champ non plus, la barre en travers du
--   chemin est essayée (c'est l'attelage qui convient pour elle).
-- - Marche arrière bloquée BACKIN_STUCK ms sans avancer (objet fixe que le capteur arrière ne voit pas) : arrêt
--   (« stuck »), endroit suivant (Tasks/HeaderBackInTask.lua).
-- - La même marche arrière sert à la barre en travers du chemin (plan.cross : textes et contrôles de la courbe de la
--   moissonneuse, culture des deux côtés).
--
-- Branché par : Modes/AutonomousHeaderSpot.lua (checkRouteStop : backInTry ; moveOn), Modes/AutonomousHeader.lua
-- (tractorStage « toField » : startBackIn, « backIn » : backInDone ; goToHeader et monitor « toHeader » :
-- backInBefore, backInHandover ; startFetchAttach : backInCurve), Tasks/FetchToolTask.lua (chemin tout prêt :
-- presetPath), Modes/AutonomousHeaderCross.lua (backInRig, backInLaneInfo, backInStop, backInTrainHalf, fixedHit,
-- backInBandHit, backInSweepHit, backInBoxHit, backInStraightBefore, backInLane, backInPath, backInRoute ; crossTry
-- appelé ici). Chargé par register.lua après AutonomousHeaderFollow.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.BACKIN = true               -- false : jamais de marche arrière dans l'entrée du champ
ADHeaderFlow.BACKIN_ANGLE = 55           -- ° entre la remorque reculée et le chemin
ADHeaderFlow.BACKIN_START = 9            -- m : au départ, l'essieu de la remorque a dépassé d'autant le point où elle quittera le chemin
ADHeaderFlow.BACKIN_LOOK = 8             -- m : point visé en reculant, sur l'axe, devant l'essieu de la remorque
ADHeaderFlow.BACKIN_SPEED = 5            -- km/h
ADHeaderFlow.BACKIN_MAX_HITCH = 65       -- ° entre tracteur et remorque : au-delà, arrêt
ADHeaderFlow.BACKIN_TIMEOUT = 90000      -- ms de marche arrière au plus
ADHeaderFlow.BACKIN_BLOCKED = 10000      -- ms avec quelque chose derrière : arrêt
ADHeaderFlow.BACKIN_PREFER = 40          -- m : un endroit dégagé à moins de ça du bout de la route passe avant
ADHeaderFlow.BACKIN_JUNCTION_SPAN = 40   -- m du bout de la route : le chemin doit continuer tout droit depuis là
ADHeaderFlow.BACKIN_STRAIGHT = 12        -- ° : chemin droit
ADHeaderFlow.BACKIN_LANE_DEV = 1.5         -- m d'écart à la ligne du chemin, au plus
ADHeaderFlow.BACKIN_LANE_MAX = 120       -- m de chemin regardés après l'entrée
ADHeaderFlow.BACKIN_EDGE_SCAN = 12       -- m : bord du champ cherché jusque-là du milieu du chemin
ADHeaderFlow.BACKIN_EDGE_DEFAULT = 5     -- m : bord pas trouvé
ADHeaderFlow.BACKIN_EDGE_IN = 0.5        -- m : le cadre de la barre est au moins ça après le bord du champ
ADHeaderFlow.BACKIN_OTHER_EXTRA = 1.0    -- (17/11) m de plus en face (le nez passe plus loin que BACKIN_OTHER_MIN, mesuré hors jeu)
ADHeaderFlow.BACKIN_OTHER_MIN = 4.5      -- m dégagés de l'autre côté du chemin (le tracteur y passe le nez)
ADHeaderFlow.BACKIN_BIAS = 1.5           -- m : le tracteur s'arrête décalé d'autant du milieu du chemin, vers le champ (son nez déborde moins en face)
ADHeaderFlow.BACKIN_BIAS_EDGE = 0.5      -- m gardés entre la remorque décalée et la culture du champ
ADHeaderFlow.BACKIN_BIAS_WIDE = true     -- (17/11) décalage jusqu'à la culture quand 1,5 m ne passe pas (false : comme avant)
ADHeaderFlow.BACKIN_BIAS_BEFORE = 15     -- (17/11) m avant l'entrée où le décalage large peut commencer
ADHeaderFlow.BACKIN_BIAS_SLOPE = 5      -- (17/11) m de chemin par m de décalage, au moins
ADHeaderFlow.BACKIN_BIAS_SHIFT = 10      -- m de chemin pour se décaler
ADHeaderFlow.BACKIN_BIAS_FROM = 3        -- m après l'entrée : pas de décalage avant
ADHeaderFlow.BACKIN_ROUTE_STEP = 5       -- m entre les points de la route après l'entrée
ADHeaderFlow.BACKIN_LANE_FIT = 45        -- m après l'entrée : le sens du chemin est pris sur cette longueur
ADHeaderFlow.BACKIN_PAST = 2             -- m : le cadre est au moins ça après le point du champ
ADHeaderFlow.BACKIN_SHIFT_MAX = 30       -- m après le point du champ, au plus
ADHeaderFlow.BACKIN_SLIDE_STEP = 5      -- m entre deux endroits essayés plus loin le long du champ (17/11)
ADHeaderFlow.BACKIN_SLIDE_MAX = 60       -- m plus loin au plus (0 : seulement juste après l'entrée)
ADHeaderFlow.BACKIN_ALIGN = 8            -- m de chemin droit avant le virage de la moissonneuse
ADHeaderFlow.BACKIN_FINAL = 3            -- m entre l'attelage de la moissonneuse et le cadre, au bout de la courbe
ADHeaderFlow.BACKIN_LEAD = 6             -- m : la moissonneuse lâche la route ça avant le début du virage, dès qu'elle a sa courbe
ADHeaderFlow.BACKIN_RETRY = 250          -- ms entre deux calculs de courbe tant qu'elle n'en a pas
ADHeaderFlow.BACKIN_MAX_TURN = 50        -- ° au plus entre le chemin et l'axe d'arrivée sur le cadre
ADHeaderFlow.BACKIN_MAX_REACH = 18       -- m de l'essieu sur l'axe, au plus
ADHeaderFlow.BACKIN_HANDOVER_SIDE = 3    -- m du milieu du chemin, au plus, pour lâcher la route
ADHeaderFlow.BACKIN_OBSTACLE_MARGIN = 0.4 -- m dégagés de chaque côté de la remorque et de la moissonneuse (arbres, clôtures...)
ADHeaderFlow.BACKIN_FINAL_MIN = 1.5      -- m entre l'attelage de la moissonneuse et le cadre quand la place manque pour BACKIN_FINAL
ADHeaderFlow.BACKIN_AXIS_EXTRA = 6       -- ° de plus pour l'axe de la marche arrière : la remorque finit un peu moins tournée que lui
ADHeaderFlow.BACKIN_SLANTS = { 0, 5, 10 } -- ° : la moissonneuse arrive dans l'axe du cadre, sinon moins tournée de ça (l'approche accepte 15°)
ADHeaderFlow.BACKIN_END_STRAIGHT = 4     -- m tout droit au bout de la courbe (ADNoseIn.END_STRAIGHT)
ADHeaderFlow.BACKIN_BAND_MARGIN = 0.15   -- (16/11) m de chaque côté de l'attelage sur la bande où il roule après l'entrée (comme le balayage de la route)
ADHeaderFlow.BACKIN_TRACTOR_FRONT = 4    -- (16/11) m devant le point suivi du tracteur à l'arrêt
ADHeaderFlow.BACKIN_SWEEP = { 0.2, 0.4, 0.6, 0.8 } -- (16/11) parts de la marche arrière où la caisse de la remorque est contrôlée
ADHeaderFlow.BACKIN_SWEEP_MARGIN = 0.25  -- (16/11) m de chaque côté de la caisse pendant la marche arrière (objets fixes)
ADHeaderFlow.BACKIN_STUCK = 20000        -- (16/11) ms de marche arrière sans avancer : bloquée (objet fixe)
ADHeaderFlow.BACKIN_COUNTER_SWING = 1.6  -- (16/11) m : au début de la marche arrière, le nez du tracteur part d'abord vers la place de la remorque, d'autant au-delà de sa largeur

-- ------------------------------------------------------------------------------------------------------------
-- Petits outils
-- ------------------------------------------------------------------------------------------------------------
local function nameOf(v)
    return ADHeaderFlow.vehicleName(v)
end

local function log(fmt, ...)
    ADHeaderFlow.log(fmt, ...)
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

local function unit(x, z)
    local l = MathUtil.vector2Length(x, z)
    if l < 0.001 then
        return nil
    end
    return x / l, z / l
end

local function dist(a, b)
    return MathUtil.vector2Length(a.x - b.x, a.z - b.z)
end

local function groundY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return 0
    end
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

local function hasCrop(x, z)
    return ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z) == true
end

-- ------------------------------------------------------------------------------------------------------------
-- L'attelage : essieu de la remorque, cadre de la barre, moissonneuse
-- ------------------------------------------------------------------------------------------------------------
-- { rx, rz (essieu de la remorque, repère de sa caisse), hx, hz, fdx, fdz (cadre de la barre et vers où il regarde,
-- même repère), side (+1 cadre à gauche, -1 à droite), lt (m de l'attelage à l'essieu), dra (m du point suivi du
-- tracteur à l'essieu, attelage droit), cw, cl, dj (moissonneuse : largeur, longueur, m de son repère à son
-- attelage avant), rc (rayon de sa courbe) } ; nil, raison
function ADHeaderFlow.backInRig(t, job)
    local trailer, header, combine = job.trailer, job.header, job.combine
    local sdm = t.ad ~= nil and t.ad.specialDrivingModule or nil
    if trailer == nil or header == nil or combine == nil or sdm == nil or sdm.getReverseNode == nil then
        return nil, "attelage inconnu"
    end
    local node = sdm:getReverseNode()
    if node == nil or sdm.reverseSolo or t.trailer ~= trailer then
        return nil, "pas d'essieu de remorque à conduire en marche arrière"
    end
    local root = trailer.components[1].node
    local wx, wy, wz = getWorldTranslation(node)
    local rx, _, rz = worldToLocal(root, wx, wy, wz)
    local hitch = ADAutonomousManager.frontHitch(combine, header, true)
    if hitch == nil then
        return nil, "cadre de la barre introuvable"
    end
    local hx, _, hz = worldToLocal(root, hitch.x, hitch.y, hitch.z)
    local fdx, _, fdz = worldDirectionToLocal(root, hitch.dirX, 0, hitch.dirZ)
    if math.abs(fdx) < 0.7 then
        return nil, "barre posée dans l'axe de la remorque"
    end
    local ref = refNode(t)
    local input = trailer.getActiveInputAttacherJoint ~= nil and trailer:getActiveInputAttacherJoint() or nil
    local index = t.getAttacherJointIndexFromObject ~= nil and t:getAttacherJointIndexFromObject(trailer) or nil
    local joint = index ~= nil and t.spec_attacherJoints ~= nil and t.spec_attacherJoints.attacherJoints[index] or nil
    local lt, dra
    if input ~= nil and input.node ~= nil and joint ~= nil and joint.jointTransform ~= nil and ADHeaderFlow.straightHitch ~= nil then
        local jx, jy, jz = getWorldTranslation(joint.jointTransform)
        local _, _, back = worldToLocal(ref, jx, jy, jz)
        local _, az = ADHeaderFlow.straightHitch(trailer, input, root)
        lt = az - rz
        dra = lt - back
    else
        -- sans les points d'attelage : mesuré tel quel (attelage à peu près droit sur la route)
        local _, _, back = worldToLocal(ref, wx, wy, wz)
        dra = -back
        lt = dra - 2
    end
    if lt < 1.5 or dra < lt then
        return nil, "essieu de la remorque mal placé"
    end
    local cw = (combine.size ~= nil and combine.size.width) or ADHeaderFlow.DEFAULT_COMBINE_WIDTH
    local cl = (combine.size ~= nil and combine.size.length) or ADHeaderFlow.DEFAULT_COMBINE_LENGTH
    local dj = cl / 2
    local _, cj = ADAutonomousManager.matchFrontJoints(combine, header, false)
    if cj ~= nil and cj.jointTransform ~= nil then
        local jx, jy, jz = getWorldTranslation(cj.jointTransform)
        local _, _, ahead = worldToLocal(combine.components[1].node, jx, jy, jz)
        if ahead > 0.5 then
            dj = ahead
        end
    end
    local rc = (ADNoseIn ~= nil and ADNoseIn.radius ~= nil) and ADNoseIn.radius(combine) or 9
    return { rx = rx, rz = rz, hx = hx, hz = hz, fdx = fdx, fdz = fdz, side = fdx > 0 and 1 or -1, lt = lt, dra = dra,
        cw = cw, cl = cl, dj = dj, rc = rc }
end

-- le chemin après le point start : les points du réseau qui continuent dans le sens (dx, dz), et la longueur
-- cumulée à chacun
local function laneAhead(start, first, dx, dz)
    local cosMax = math.cos(math.rad(ADHeaderFlow.BACKIN_STRAIGHT))
    local points, lengths = { first }, { dist(first, start) }
    local prev, wp = start, first
    while lengths[#lengths] < ADHeaderFlow.BACKIN_LANE_MAX do
        local best, bestDot = nil, cosMax
        for _, id in ipairs(wp.out or {}) do
            if id ~= prev.id then
                local o = ADGraphManager:getWayPointById(id)
                local ox, oz
                if o ~= nil then
                    ox, oz = unit(o.x - wp.x, o.z - wp.z)
                end
                if ox ~= nil and ox * dx + oz * dz >= bestDot then
                    best, bestDot = o, ox * dx + oz * dz
                end
            end
        end
        if best == nil then
            break
        end
        points[#points + 1] = best
        lengths[#lengths + 1] = lengths[#lengths] + dist(best, wp)
        prev, wp = wp, best
    end
    return points, lengths
end

-- aussi pour AutonomousHeaderRoadBack.lua (remorque reculée tout droit jusqu'à la route)
ADHeaderFlow.backInLaneAhead = laneAhead

-- m de route droite avant son point i : dans l'axe du chemin (jx, jz, ux, uz), à moins de BACKIN_LANE_DEV m
local function straightBefore(route, i, jx, jz, ux, uz)
    local back = 0
    local k = i - 1
    while k >= 1 do
        local ox, oz = route[k].x - jx, route[k].z - jz
        local along = ox * ux + oz * uz
        if math.abs(ox * uz - oz * ux) > ADHeaderFlow.BACKIN_LANE_DEV or along > -back then
            break
        end
        back = -along
        k = k - 1
    end
    return back
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.AutonomousHeaderBackIn = fpp -- [morceau]
fpp.nameOf, fpp.log, fpp.unit, fpp.dist, fpp.groundY, fpp.hasCrop = nameOf, log, unit, dist, groundY, hasCrop -- [morceau]
fpp.laneAhead, fpp.straightBefore = laneAhead, straightBefore -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderBackInCheck.lua", g_currentModDirectory)) -- place libre, bande et train en recul -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderBackInPlan.lua", g_currentModDirectory)) -- calcul de la marche arrière -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderBackInRun.lua", g_currentModDirectory)) -- exécution de la marche arrière -- [morceau]
