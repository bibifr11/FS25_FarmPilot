-- [morceau] Walls : mesure des murs et du couloir. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf, lineCoords = fpp.log, fpp.nameOf, fpp.lineCoords -- [morceau]
-- (1.4.7.1) couloir décalé vers le milieu du silo quand la fourche bloque à l'entrée à 0 %
ADLoaderJob.LANE_SHIFT_STEP = 0.4
ADLoaderJob.LANE_SHIFT_MAX = 1.6
ADLoaderJob.LANE_STUCK_DEPTH = 5
-- [FP-FIN Chargeur-cap-ligne 1.4.6.9]

-- [FP-DEBUT Chargeur-murs-mesures 1.4.7.5]
-- (30/11 17h49) passage réel entre les deux murs mesuré en jeu à l'entrée (rayons horizontaux depuis le milieu, de
-- WALL_S_FROM à WALL_S_TO m autour de l'entrée, à plusieurs hauteurs : marches comprises), largeur réelle de la fourche
-- mesurée de la même façon ; couloir le long d'un mur = bord de la fourche à WALL_MARGIN m du mur. Chaque silo a sa
-- mesure (gardée pour la partie).
ADLoaderJob.WALL_MARGIN = 0.20 -- (1.4.9.6 : 0,05 -> 0,10 ; 1.5.0.8 : 0,10 -> 0,20, capture 1/12 18h03, roue contre le mur)
ADLoaderJob.LINE_TOL_WALL = 0.10 -- (1.4.7.8) écart d'alignement accepté sur un couloir le long d'un mur
ADLoaderJob.WALL_S_FROM = -2
ADLoaderJob.WALL_S_TO = 2
ADLoaderJob.WALL_HEIGHTS = { 0.3, 0.8, 1.5 }
ADLoaderJob.fpWallMem = ADLoaderJob.fpWallMem or {}

function LoaderTask:fpRayCb(hitObjectId, x, y, z, distance)
    if hitObjectId ~= nil and hitObjectId ~= 0 and distance ~= nil then
        local obj = g_currentMission ~= nil and g_currentMission.getNodeObject ~= nil and g_currentMission:getNodeObject(hitObjectId) or nil
        local keep
        if self.fpRayOnly ~= nil then
            keep = obj == self.fpRayOnly or obj == self.vehicle
        else
            -- murs : engins et objets mobiles ignorés (la chargeuse elle-même, une benne...)
            keep = obj == nil or not (obj.isa ~= nil and Vehicle ~= nil and obj:isa(Vehicle))
        end
        if keep and (self.fpRayDist == nil or distance < self.fpRayDist) then
            self.fpRayDist = distance
        end
    end
    return true
end

function LoaderTask:fpRay(x, y, z, dx, dz, len, mask, only)
    self.fpRayDist = nil
    self.fpRayOnly = only
    if raycastAll ~= nil then
        raycastAll(x, y, z, dx, 0, dz, len, "fpRayCb", self, mask)
    else
        raycastClosest(x, y, z, dx, 0, dz, len, "fpRayCb", self, mask)
    end
    self.fpRayOnly = nil
    return self.fpRayDist
end

-- largeur réelle de la fourche (rayons vers la fourche depuis ses côtés), nil si pas mesurable
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3]
-- (30/11 18h51, log 1.4.8.2) fourche repliable : « deplie l'outil » à 18:50:34, murs et fourche mesurés 3 s après
-- (mesure 0,00, gabarit 4,35 m gardé), fourche ouverte plus large : alignée à 0,00 m elle bute au bout du mur.
-- La fourche n'est mesurée qu'OUVERTE (outil déplié), les couloirs le long des murs ne sont posés qu'à ce moment
-- (marge fixe en attendant). Rayons sur toutes les couches de collision (seul l'outil est retenu), de 6 m de chaque
-- côté, grille plus serrée. Mesure ratée sur un outil repliable : FOLD_EXTRA m ajoutés au gabarit. Mesure refaite
-- si l'outil change.
ADLoaderJob.FOLD_EXTRA = 1.0
ADLoaderJob.FORK_RAY_SIDE = 6

function LoaderTask:fpToolOpen()
    local o = self.shovel
    local f = o ~= nil and o.spec_foldable or nil
    if f == nil or f.foldingParts == nil or #f.foldingParts == 0 or o.getIsUnfolded == nil then
        return true
    end
    return o:getIsUnfolded() == true
end
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]

-- [FP-DEBUT Chargeur-fourche-capteur 1.4.8.4]
-- largeur de l'outil (m) mesurée par ADDimensionSensor, nil si pas mesurable ; 2 x le plus grand côté depuis l'axe
function LoaderTask:fpForkSensorWidth()
    local o = self.shovel
    if o == nil or ADDimensionSensor == nil or o.size == nil or o.components == nil or o.components[1] == nil then
        return nil
    end
    if self.fpForkSensorFor == o then
        return self.fpForkSensorW
    end
    self.fpForkSensorFor = o
    self.fpForkSensorW = nil
    local hadAd = o.ad ~= nil
    o.ad = o.ad or {}
    local keep = o.ad.adDimensions
    o.ad.adDimensions = {}
    local ok = pcall(function()
        ADDimensionSensor:new(o):getRealVehicleDimensions()
    end)
    local d = o.ad.adDimensions
    o.ad.adDimensions = keep
    if not hadAd then
        o.ad = nil -- (1.4.8.5) l'outil est rendu comme il était
    end
    local add = AutoDrive.DIMENSION_ADDITION or 0
    local l, r = (d.maxWidthLeft or 0) - add, (d.maxWidthRight or 0) - add
    log("%s : capteur de dimensions sur l'outil : gauche %.2f m, droite %.2f m (%s)", nameOf(self.vehicle), l, r, ok and "ok" or "erreur")
    if ok and l > 0.5 and r > 0.5 then
        self.fpForkSensorW = 2 * math.max(l, r)
    end
    return self.fpForkSensorW
end
-- [FP-FIN Chargeur-fourche-capteur 1.4.8.4]

function LoaderTask:fpForkRealWidth()
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3]
    if not self:fpToolOpen() then
        return nil
    end
    if self.fpForkWFor ~= self.shovel then
        self.fpForkW = nil
        self.fpForkWFor = self.shovel
    end
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]
    if self.fpForkW ~= nil then
        return self.fpForkW > 0 and self.fpForkW or nil
    end
    self.fpForkW = 0
    local fork = self.shovel ~= nil and self.shovel.spec_shovel ~= nil and self.shovel.spec_shovel.shovelDischargeInfo ~= nil and self.shovel.spec_shovel.shovelDischargeInfo.node or nil
    if fork == nil or raycastClosest == nil or CollisionFlag == nil then
        return nil
    end
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3]
    local mask = 4294967295
    local side = ADLoaderJob.FORK_RAY_SIDE
    local x, y, z = getWorldTranslation(fork)
    local ux, _, uz = localDirectionToWorld(fork, 1, 0, 0)
    local fx, _, fz = localDirectionToWorld(fork, 0, 0, 1)
    local half = { 0, 0 }
    for i, sg in ipairs({ 1, -1 }) do
        for back = -2.5, 1.5, 0.25 do
            for dy = -0.5, 1.5, 0.25 do
                local ox, oz = x + fx * back + ux * sg * side, z + fz * back + uz * sg * side
                local d = self:fpRay(ox, y + dy, oz, -ux * sg, -uz * sg, side, mask, self.shovel)
                if d ~= nil then
                    half[i] = math.max(half[i], side - d)
                end
            end
        end
    end
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]
    if half[1] > 0.3 and half[2] > 0.3 then
        self.fpForkW = half[1] + half[2]
        self.fpForkOff = (half[1] - half[2]) / 2
    end
    log("%s : fourche mesuree : largeur %.2f m (jeu %.2f m)", nameOf(self.vehicle), self.fpForkW, self.shovelWidthTool or -1)
    return self.fpForkW > 0 and self.fpForkW or nil
end

function LoaderTask:fpMeasureWalls()
    local key = self.targetBunker
    if key == nil then
        return nil
    end
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3] pas de mesure tant que l'outil n'est pas déplié ; refaite si l'outil change
    if not self:fpToolOpen() then
        return nil
    end
    local mem = ADLoaderJob.fpWallMem[key]
    if mem ~= nil and mem.tool == self.shovel then
        return mem.ok and mem or nil
    end
    mem = { ok = false, tool = self.shovel }
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]
    ADLoaderJob.fpWallMem[key] = mem
    if raycastClosest == nil or CollisionFlag == nil then
        return nil
    end
    local p1, p2 = self:getTargetBunkerLoadingSide()
    local e, dx, dz = self:fpLine()
    if p1 == nil or p2 == nil or e == nil then
        return nil
    end
    local L = MathUtil.vector2Length(p2.x - p1.x, p2.z - p1.z)
    if L < 1 then
        return nil
    end
    local ux, uz = (p2.x - p1.x) / L, (p2.z - p1.z) / L
    -- sens « vers le fond » : celui de la ligne de chargement
    local mx, mz = (p1.x + p2.x) / 2, (p1.z + p2.z) / 2
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0)
    local reach = L / 2 + 2
    local dA, dB = reach, reach
    local hits = 0
    for s = ADLoaderJob.WALL_S_FROM, ADLoaderJob.WALL_S_TO, 0.5 do
        local x, z = mx + dx * s, mz + dz * s
        local ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
        if AutoDrive.getTerrainHeightAtWorldPos ~= nil then
            ground = AutoDrive:getTerrainHeightAtWorldPos(x, z, ground) or ground
        end
        for _, h in ipairs(ADLoaderJob.WALL_HEIGHTS) do
            local a = self:fpRay(x, ground + h, z, -ux, -uz, reach, mask)
            local b = self:fpRay(x, ground + h, z, ux, uz, reach, mask)
            if a ~= nil then
                dA = math.min(dA, a)
                hits = hits + 1
            end
            if b ~= nil then
                dB = math.min(dB, b)
                hits = hits + 1
            end
        end
    end
    if dA >= reach or dB >= reach then
        log("%s : murs du silo pas trouves (%d touches), marge fixe gardee", nameOf(self.vehicle), hits)
        return nil
    end
    -- [FP-DEBUT Chargeur-murs-fourche 1.4.7.8]
    -- (30/11 18h28, log 1.4.7.7) mesure de la fourche ratée (0,00 m), largeur du jeu 4,10 m (zone de chargement seule) :
    -- couloir posé pour 4,10 m et la fourche touche quand même. Largeur gardée = la plus grande de : mesure, zone de
    -- chargement du jeu, gabarit de l'outil (size.width de la fourche). Marge au mur = WALL_MARGIN + LINE_TOL_WALL
    -- (écart d'alignement accepté sur ces couloirs).
    local sizeW = self.shovel ~= nil and self.shovel.size ~= nil and self.shovel.size.width or 0
    local W = math.max(self:fpForkRealWidth() or 0, self.shovelWidthTool or 0, sizeW)
-- [FP-DEBUT Chargeur-fourche-capteur 1.4.8.4]
    -- largeur de l'outil ouvert par le capteur de dimensions déjà dans le mod (plans de contact avancés depuis l'axe
    -- de l'outil jusqu'à ne plus le toucher) ; les dimensions gardées pour la route ne sont pas changées
    local sensorW = self:fpForkSensorWidth()
    W = math.max(W, sensorW or 0)
-- [FP-FIN Chargeur-fourche-capteur 1.4.8.4]
    if W <= 0 then
        W = 3
    end
-- [FP-DEBUT Chargeur-fourche-ouverte 1.4.8.3]
    local fold = self.shovel ~= nil and self.shovel.spec_foldable or nil
    if (self.fpForkW or 0) <= 0 and sensorW == nil and fold ~= nil and fold.foldingParts ~= nil and #fold.foldingParts > 0 then
        W = W + ADLoaderJob.FOLD_EXTRA
        log("%s : fourche repliable pas mesuree : %.1f m ajoutes au gabarit", nameOf(self.vehicle), ADLoaderJob.FOLD_EXTRA)
    end
-- [FP-FIN Chargeur-fourche-ouverte 1.4.8.3]
    log("%s : largeur fourche gardee %.2f m (mesure %.2f, capteur %.2f, zone jeu %.2f, gabarit %.2f)", nameOf(self.vehicle), W, self.fpForkW or 0, sensorW or 0, self.shovelWidthTool or 0, sizeW)
    -- [FP-FIN Chargeur-murs-fourche 1.4.7.8]
    local wallA = L / 2 - dA -- depuis p1
    local wallB = L / 2 + dB
    mem.minOffA = wallA + ADLoaderJob.WALL_MARGIN + ADLoaderJob.LINE_TOL_WALL + W / 2
    mem.minOffB = (L - wallB) + ADLoaderJob.WALL_MARGIN + ADLoaderJob.LINE_TOL_WALL + W / 2
    if mem.minOffA > L / 2 or mem.minOffB > L / 2 then
        log("%s : passage %.2f m plus etroit que la fourche %.2f m, marge fixe gardee", nameOf(self.vehicle), wallB - wallA, W)
        return nil
    end
    mem.ok = true
    mem.W = W -- [Chargeur-couloir-sonde 1.5.1.8]
    log("%s : murs mesures : passage %.2f m (zone du silo %.2f m, murs a %.2f / %.2f m des bords), fourche %.2f m, couloirs du bord a %.2f / %.2f m",
        nameOf(self.vehicle), wallB - wallA, L, wallA, L - wallB, W, mem.minOffA, mem.minOffB)
    return mem
end
-- [FP-FIN Chargeur-murs-mesures 1.4.7.5]

-- [FP-DEBUT Chargeur-couloir-sonde 1.5.1.8]
-- (1/12 18h34 et 19h02, traces 1.5.1.4 / 1.5.1.7, télescopique + godet 2,69 m) aligné sur le couloir 0 (0,02 m,
-- -1 deg), bord du godet prévu à 0,45 m du mur, il bute 1 m dans le silo sur les marches du bout du mur droit (godet
-- qui monte de 0,06 à 1,32 m, 0 km/h). Les murs sont mesurés depuis le milieu de l'entrée ; le chemin du godet le
-- long du mur n'était pas regardé. Maintenant, une fois par couloir et par outil : rayons le long des deux bords du
-- chemin du godet (bord + WALL_MARGIN), de LANE_PROBE_BACK m avant l'entrée à LANE_PROBE_IN m dedans, à
-- LANE_PROBE_HEIGHTS m du sol ; un bord touché -> couloir décalé de LANE_PROBE_STEP m vers le milieu, sonde refaite
-- (au plus LANE_SHIFT_MAX). Les deux bords touchés : pas un mur (tas, engin), rien n'est décalé.
ADLoaderJob.LANE_PROBE_BACK = 4
ADLoaderJob.LANE_PROBE_IN = 4
ADLoaderJob.LANE_PROBE_HEIGHTS = { 0.15, 0.4, 0.8, 1.4 }
ADLoaderJob.LANE_PROBE_STEP = 0.2

function LoaderTask:fpLaneProbeSide(e, dx, dz, sgn, half, gy)
    local nx, nz = -dz * sgn, dx * sgn
    local x0 = e.x - dx * ADLoaderJob.LANE_PROBE_BACK + nx * half
    local z0 = e.z - dz * ADLoaderJob.LANE_PROBE_BACK + nz * half
    local len = ADLoaderJob.LANE_PROBE_BACK + ADLoaderJob.LANE_PROBE_IN
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0)
    local best
    for _, h in ipairs(ADLoaderJob.LANE_PROBE_HEIGHTS) do
        local d = self:fpRay(x0, gy + h, z0, dx, dz, len, mask)
        if d ~= nil and (best == nil or d < best) then
            best = d
        end
    end
    return best
end

-- true = couloir changé (la ligne a bougé)
function LoaderTask:fpLaneProbe()
    if raycastClosest == nil or CollisionFlag == nil or self.shovel == nil then
        return false
    end
    local t = self:fpLaneShiftTable()
    local lane = self.shovelOffsetCounter or 0
    t.probe = t.probe or {}
    if t.probe[lane] == self.shovel then
        return false
    end
    local m = self:fpMeasureWalls()
    if m == nil or m.W == nil then
        return false -- murs pas encore mesurés (outil pas ouvert) : sonde plus tard
    end
    t.probe[lane] = self.shovel
    self.fpLaneShift = t
    local gy = self:fpWheelGroundY()
    local half = m.W / 2 + ADLoaderJob.WALL_MARGIN
    local moved = false
    for _ = 1, 20 do
        local e, dx, dz = self:fpLine()
        if e == nil then
            break
        end
        local y = gy or getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, e.x, 0, e.z)
        local hl = self:fpLaneProbeSide(e, dx, dz, 1, half, y)
        local hr = self:fpLaneProbeSide(e, dx, dz, -1, half, y)
        local cur = t[lane] or 0
        if hl == nil and hr == nil then
            log("%s : couloir %d : chemin du godet libre (bords a %.2f m de la ligne, decalage %.1f m)", nameOf(self.vehicle), lane, half, cur)
            break
        end
        if hl ~= nil and hr ~= nil then
            log("%s : couloir %d : les deux bords du chemin touchent (%.1f / %.1f m), pas un mur, rien de decale", nameOf(self.vehicle), lane, hl, hr)
            break
        end
        if cur + ADLoaderJob.LANE_PROBE_STEP > ADLoaderJob.LANE_SHIFT_MAX + 0.01 then
            log("%s : couloir %d : bord du chemin touche a %.1f m, deja decale de %.1f m (au plus)", nameOf(self.vehicle), lane, hl or hr, cur)
            break
        end
        t[lane] = cur + ADLoaderJob.LANE_PROBE_STEP
        moved = true
        log("%s : couloir %d : bord du chemin du godet touche a %.1f m de la sonde (%.1f m avant l'entree), couloir decale de %.1f m vers le milieu",
            nameOf(self.vehicle), lane, hl or hr, ADLoaderJob.LANE_PROBE_BACK, t[lane])
    end
    return moved
end
-- [FP-FIN Chargeur-couloir-sonde 1.5.1.8]

function LoaderTask:fpLaneStuck()
    if (self.shovelFillLevel or 0) > 0.05 then
        return
    end
    local e, dx, dz = self:fpLine()
    if e == nil or self.shovel == nil then
        return
    end
    local tx, _, tz = getWorldTranslation(self.shovel.spec_shovel.shovelDischargeInfo.node)
    local sTip = lineCoords(e, dx, dz, tx, tz)
    if sTip < -1 or sTip > ADLoaderJob.LANE_STUCK_DEPTH then
        return
    end
    self.fpLaneShift = self:fpLaneShiftTable() -- (1.4.7.4) gardé pour ce silo entre deux lancements
    local lane = self.shovelOffsetCounter or 0
    local cur = self.fpLaneShift[lane] or 0
    if cur >= ADLoaderJob.LANE_SHIFT_MAX then
        log("%s : couloir %d deja decale de %.1f m, bloque encore a l'entree (fourche %.1f m dans le silo)", nameOf(self.vehicle), lane, cur, sTip)
        return
    end
    self.fpLaneShift[lane] = cur + ADLoaderJob.LANE_SHIFT_STEP
    log("%s : bloque a l'entree (fourche %.1f m dans le silo, godet vide) : couloir %d decale de %.1f m vers le milieu", nameOf(self.vehicle), sTip, lane, self.fpLaneShift[lane])
end
