-- ============================================================================================================
-- FarmPilot : AutonomousHeaderGate.lua
-- Mode Autonome, moissonneuse équipée seule : la moissonneuse ATTEND EN FACE DE L'ENTRÉE DU CHAMP, de l'autre côté
-- de la route, le nez vers le champ ; le tracteur reste sur la route et arrête la remorque porte-barre devant elle,
-- le cadre de la barre de son côté. Elle prend la barre droit devant, recule un peu, laisse repartir le tracteur
-- par la route, puis entre tout droit dans le champ (AutonomousHeaderEntry.lua). Aucune marche arrière de la
-- remorque, aucune recherche de chemin.
--
-- Règle (13/11) :
-- - Quand : au départ, la route du tracteur passe DEVANT l'entrée du champ (route droite sur GATE_BASE m au moins,
--   le point du champ sur son côté, la route qui continue tout droit après l'entrée). Essayé AVANT tout le reste
--   (arrêt avant le bout, recul jusqu'au croisement, marche arrière en biais) : rien n'est écrit pour un endroit,
--   tout est lu sur les routes et sur le terrain.
-- - Par où passe le tracteur : la remorque est sur la route, dans son sens ; le cadre de la barre doit regarder
--   l'autre côté de la route (pas le champ). Si le tracteur arrive par le mauvais bout, la manœuvre n'est pas
--   faite ici (la suite habituelle).
-- - Il faut aussi : le champ à récolter droit devant le cadre, à moins d'ENTRY_RANGE m, le couloir praticable sur
--   la largeur de la barre (AutonomousHeaderEntry.lua : entryCorridor) ; en face de l'entrée, la place de la
--   moissonneuse (ni culture debout, ni eau, ni fossé, ni obstacle) : là où elle se range, là où elle attend, là
--   où elle recule avec la barre.
-- - La moissonneuse part DEVANT le tracteur, sans attendre la remorque. Elle suit sa route, dépasse l'entrée du
--   rayon de sa marche arrière, puis recule en quart de cercle de l'autre côté de la route jusque dans l'axe de
--   l'entrée, le nez vers le champ (Tasks/HeaderGateTask.lua). Elle attend là, son attelage à GATE_GAP m de la
--   place du cadre. Déjà garée en face de l'entrée au départ : elle n'en bouge pas.
-- - Le tracteur ne part pas avant que la moissonneuse soit devant lui sur la route (GATE_LEAD m d'avance). Il
--   s'arrête GATE_HOLD m avant l'entrée tant qu'elle n'est pas en place, puis avance tout droit, décalé de
--   GATE_OFFSET m vers le champ quand le bord de la route est libre, et s'arrête quand le cadre de la barre est
--   dans l'axe de la moissonneuse, là où elle est vraiment (Tasks/HeaderGateTask.lua).
-- - Barre prise : petit recul, le tracteur repart par la route, entrée directe dans le champ (inchangé :
--   AutonomousHeaderEntry.lua, AutonomousHeaderClear.lua).
-- - Pas possible ou pas réussi (la raison est dans le journal) : la suite habituelle reprend d'où chacun est.
-- - Réglage GATE = false : comme avant.
--
-- Branché par : Modes/AutonomousHeaderFollow.lua (startWaitLeave, enveloppé ici), Modes/AutonomousHeader.lua
-- (tractorStart, tractorStage, combineStage, monitor, AutonomousMode:reset, enveloppés ici),
-- Modes/AutonomousHeaderSpot.lua (checkRouteStop, moveOn, enveloppés ici), Modes/AutonomousHeaderBackIn.lua
-- (startBackIn, enveloppé ici), Modes/AutonomousFront.lua (afterFetch et fetchRoutePoint, enveloppés ici). Chargé
-- par register.lua après AutonomousHeaderRoadBack.lua et avant AutonomousHeaderHookup.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.GATE = true                 -- false : jamais de barre amenée devant la moissonneuse en face de l'entrée
ADHeaderFlow.GATE_SPAN = 40              -- m du bout de la route du tracteur : la route droite devant l'entrée finit avant
ADHeaderFlow.GATE_BASE = 12              -- m de route droite au moins avant l'entrée
ADHeaderFlow.GATE_CHORD_DEV = 0.75       -- m d'écart au plus à la ligne, sur cette longueur
ADHeaderFlow.GATE_SIDE_MIN = 3           -- m du point du champ à l'axe de la route, au moins (sinon le champ est au bout de la route)
ADHeaderFlow.GATE_SIDE_MAX = 25          -- m au plus
ADHeaderFlow.GATE_BEHIND = 3             -- m : l'entrée est au plus ça avant le dernier point droit de la route
ADHeaderFlow.GATE_AHEAD = 25             -- m après ce point, au plus
ADHeaderFlow.GATE_STRAIGHT = 12          -- ° : route droite après l'entrée
ADHeaderFlow.GATE_ROAD_DEV = 1.5         -- m d'écart à l'axe de la route, au plus, après l'entrée
ADHeaderFlow.GATE_BEYOND_MAX = 80        -- m de route regardés après l'entrée
ADHeaderFlow.GATE_ROAD_SIDE = 4          -- m de l'axe de la route, au plus, pour un point de route de la moissonneuse
ADHeaderFlow.GATE_ROAD_ANGLE = 15        -- ° au plus entre sa route et la route, là
ADHeaderFlow.GATE_REACH = 40             -- m de part et d'autre de l'entrée où sa route est cherchée
ADHeaderFlow.GATE_FACE = 25              -- ° au plus entre le cadre de la barre et la perpendiculaire à la route
ADHeaderFlow.GATE_GAP = 3                -- m entre l'attelage de la moissonneuse qui attend et le cadre de la barre
ADHeaderFlow.GATE_GAP_MAX = 12           -- m au plus (moissonneuse déjà garée en face)
ADHeaderFlow.GATE_PASS = 1.5             -- m entre le nez de la moissonneuse et le flanc du tracteur qui passe
ADHeaderFlow.GATE_OFFSET = 1             -- m : le tracteur passe décalé d'autant vers le champ, bord de route libre
ADHeaderFlow.GATE_VERGE = 0.3            -- m de bord libre en plus des roues du tracteur décalé
ADHeaderFlow.GATE_RADIUS = 1.15          -- rayon de la marche arrière de la moissonneuse = son rayon de braquage x ça
ADHeaderFlow.GATE_PAST = 1               -- m : sa route dépasse d'autant le début de sa marche arrière
ADHeaderFlow.GATE_ALIGN_RUN = 4          -- m de recul en plus dans l'axe de l'entrée, pour finir droite
ADHeaderFlow.GATE_STEP = 0.5             -- m entre deux points du chemin de sa marche arrière
ADHeaderFlow.GATE_ROAD_EDGE = 1          -- m de l'axe de la route : plus près, le sol n'est pas contrôlé (la route)
ADHeaderFlow.GATE_WHEEL_MARGIN = 0.5     -- m de chaque côté de la moissonneuse (sol : culture, eau, fossé)
ADHeaderFlow.GATE_OBSTACLE_MARGIN = 0.4  -- m de chaque côté (arbres, clôtures...)
ADHeaderFlow.GATE_HOLD_GAP = 4           -- m entre le tracteur arrêté avant l'entrée et la moissonneuse qui manœuvre
ADHeaderFlow.GATE_LEAD = 20              -- m d'avance de la moissonneuse, par la route, pour que le tracteur parte
ADHeaderFlow.GATE_POSE_ANGLE = 15        -- ° au plus entre la moissonneuse en place et la perpendiculaire à la route
ADHeaderFlow.GATE_PLACE_ALONG = 8        -- m de l'axe de l'entrée, au plus, pour une moissonneuse déjà garée en face
ADHeaderFlow.GATE_PLACE_MAX = 25         -- m de la route, au plus
ADHeaderFlow.GATE_WAIT = 600000          -- ms d'attente du tracteur avant l'entrée, au plus
ADHeaderFlow.GATE_ROUTE_STEP = 5         -- m entre les points ajoutés à la route de la moissonneuse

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

local function routeLength(route, from)
    local l = 0
    for k = math.max(from or 1, 1) + 1, #route do
        l = l + dist(route[k], route[k - 1])
    end
    return l
end

-- repère de l'entrée : a = m le long de la route (dans le sens du tracteur) depuis l'axe de l'entrée, q = m de
-- l'axe de la route vers l'autre côté (à l'opposé du champ)
local function coords(site, x, z)
    local ox, oz = x - site.x, z - site.z
    return ox * site.rx + oz * site.rz, ox * site.nx + oz * site.nz
end

local function world(site, a, q)
    return site.x + site.rx * a + site.nx * q, site.z + site.rz * a + site.nz * q
end

-- place et cap d'un véhicule dans ce repère : a, q, cosinus avec le sens de la route, cosinus avec le sens « vers
-- le champ », x, z
local function poseOf(site, vehicle)
    local node = vehicle.components[1].node
    local x, _, z = getWorldTranslation(node)
    local fx, _, fz = localDirectionToWorld(node, 0, 0, 1)
    fx, fz = unit(fx, fz)
    if fx == nil then
        fx, fz = site.rx, site.rz
    end
    local a, q = coords(site, x, z)
    return a, q, fx * site.rx + fz * site.rz, -(fx * site.nx + fz * site.nz), x, z, fx, fz
end
ADHeaderFlow.gatePose = poseOf
ADHeaderFlow.gateCoords = coords
ADHeaderFlow.gateWorld = world

local function attachedTo(trailer, t)
    local attacher = trailer ~= nil and trailer.getAttacherVehicle ~= nil and trailer:getAttacherVehicle() or nil
    if attacher == nil then
        return false
    end
    local root = attacher.getRootVehicle ~= nil and attacher:getRootVehicle() or attacher
    return root == t or attacher == t
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.AutonomousHeaderGate = fpp -- [morceau]
fpp.unit, fpp.dist, fpp.groundY, fpp.routeLength, fpp.coords, fpp.world = unit, dist, groundY, routeLength, coords, world -- [morceau]
fpp.poseOf, fpp.attachedTo = poseOf, attachedTo -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderGateSite.lua", g_currentModDirectory)) -- lieu et chemin de recul à l'entrée du champ -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderGateRun.lua", g_currentModDirectory)) -- exécution à l'entrée du champ -- [morceau]
