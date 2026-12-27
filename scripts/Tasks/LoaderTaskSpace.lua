-- [morceau] Space : place derrière et de côté. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf, rootOf, articulated, fpWrap, fpPredict = fpp.log, fpp.nameOf, fpp.rootOf, fpp.articulated, fpp.fpWrap, fpp.fpPredict -- [morceau]
ADLoaderJob.PRED_TIME = 200          -- ms entre deux prévisions (recul de correction)
ADLoaderJob.LINE_PRED_TOL = 0.5   -- prévision « alignée » : écart et cap sous la moitié de la tolérance
ADLoaderJob.LINE_CAP_K_ART = 0.3  -- (1.4.8.7) articulée : gain de l'approche (0,4 sinon), simulé
ADLoaderJob.LINE_AHEAD_BODY = true -- (1.4.8.7) approche : point devant pris sur le cap redressé

function LoaderTask:fpArtShare()
    local v = self.vehicle
    if not articulated(v) then
        return 0
    end
    return ADLoaderJob.fpTurnShare[v] or 0.5
end

-- loi de l'approche du silo (fpLineApproach, point 4), pour la prévision
local function fpSiloAim(P, s, y, t, g)
    local latA = y + ADLoaderJob.LINE_CAP_AHEAD * math.sin(ADLoaderJob.LINE_AHEAD_BODY and (t - P.share * g) or t)
    local capMax = math.rad(ADLoaderJob.LINE_CAP_MAX)
    local want = math.max(-capMax, math.min(capMax, -math.atan((P.art and ADLoaderJob.LINE_CAP_K_ART or ADLoaderJob.LINE_CAP_K) * latA)))
    return fpWrap(want - (t - ADLoaderJob.LINE_BODY * P.share * g))
end

-- prévision de l'approche du silo depuis la pose (s, cote, cap t en rad, articulation g) : alignée à l'entrée ?
function LoaderTask:fpLinePredictOk(s, lat, t, g, forkAhead)
    local now = g_time or 0
    local m = self.fpLinePred
    if m ~= nil and now - m.at < ADLoaderJob.PRED_TIME then
        return m.ok, m.y, m.t
    end
    local tol = ADLoaderJob.LINE_TOL
    if self.shovelOffsetCounter == 0 or (self.highestShovelOffsetCounter ~= nil and self.shovelOffsetCounter > self.highestShovelOffsetCounter) then
        tol = math.min(tol, ADLoaderJob.LINE_TOL_WALL)
    end
    local P = self:fpTurnModel(forkAhead, self.fpLineModel or {})
    self.fpLineModel = P
    P.aim, P.check, P.v, P.vNear, P.nearDist = fpSiloAim, ADLoaderJob.LINE_END, ADLoaderJob.LINE_SPEED / 3.6, 4 / 3.6, 10
    local py, pt = fpPredict(P, s, lat, t, g, 0)
    m = { at = now, y = py, t = pt }
    m.ok = py ~= nil and math.abs(py) <= tol * ADLoaderJob.LINE_PRED_TOL
        and math.abs(math.deg(pt)) <= ADLoaderJob.LINE_HEAD * ADLoaderJob.LINE_PRED_TOL
    if m.ok and not P.art then -- [Chargeur-silo-rigide 1.5.0.8] rigide : châssis prévu sur la ligne aussi
        m.ok = math.abs(py - forkAhead * math.sin(pt)) <= (tol + self:fpBodyTol()) * ADLoaderJob.LINE_PRED_TOL
    end
    self.fpLinePred = m
    return m.ok, py, pt
end
-- [FP-FIN Chargeur-silo-prevision 1.4.8.6]


-- [FP-DEBUT Chargeur-capteurs 1.4.8.2]
-- (30/11 18h36) capteurs autour de la chargeuse : place libre (murs, bâtiments, engins) dans 8 directions, mesurée
-- par rayons horizontaux à plusieurs hauteurs toutes les SPACE_TIME ms pendant la sortie du silo et l'approche de la
-- benne. AV / AVG / AVD partent de la partie avant, G / D / ARG / ARD / AR de la partie arrière. Distances comptées
-- depuis le bord de la machine pour AV et AR. Sert à : arrêter le recul de sortie quand il ne reste plus
-- SPACE_BACK_STOP m derrière ; ne pas braquer en reculant si l'arrière n'a pas SPACE_SWING_MIN m pour se déporter.
ADLoaderJob.SPACE_LEN = 25          -- m de portée
ADLoaderJob.SPACE_HEIGHTS = { 0.6, 1.5 }
ADLoaderJob.SPACE_TIME = 250        -- ms entre deux mesures
ADLoaderJob.SPACE_LOG_TIME = 1000   -- ms entre deux lignes « place libre »

function LoaderTask:fpSpaceCb(hitObjectId, x, y, z, distance)
    if hitObjectId ~= nil and hitObjectId ~= 0 and distance ~= nil then
        local obj = g_currentMission ~= nil and g_currentMission.getNodeObject ~= nil and g_currentMission:getNodeObject(hitObjectId) or nil
        local own = obj ~= nil and (obj == self.vehicle or obj == self.shovel or rootOf(obj) == self.vehicle)
        if not own and (self.fpSpaceDist == nil or distance < self.fpSpaceDist) then
            self.fpSpaceDist = distance
        end
    end
    return true
end

function LoaderTask:fpSpaceRay(x, y, z, dx, dz, mask)
    local best = nil
    -- hauteurs comptées depuis le sol
    if g_terrainNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        y = getTerrainHeightAtWorldPos(g_terrainNode, x, 0, z)
    end
    for _, h in ipairs(ADLoaderJob.SPACE_HEIGHTS) do
        self.fpSpaceDist = nil
        raycastAll(x, y + h, z, dx, 0, dz, ADLoaderJob.SPACE_LEN, "fpSpaceCb", self, mask)
        if self.fpSpaceDist ~= nil and (best == nil or self.fpSpaceDist < best) then
            best = self.fpSpaceDist
        end
    end
    return best or ADLoaderJob.SPACE_LEN
end

-- renvoie { AV, AVG, AVD, G, D, ARG, ARD, AR } en mètres (SPACE_LEN = rien vu), nil si pas mesurable
function LoaderTask:fpSpace()
    local now = g_time or 0
    if self.fpSpaceMem ~= nil and now - self.fpSpaceAt < ADLoaderJob.SPACE_TIME then
        return self.fpSpaceMem
    end
    local v = self.vehicle
    if raycastAll == nil or CollisionFlag == nil or v == nil or v.components == nil or v.components[1] == nil then
        return nil
    end
    local front = (self.fpDirNode ~= nil and self:fpDirNode()) or v.components[1].node
    local rear = self:fpRearNode() -- (1.4.8.5) partie arrière : le composant le plus en arrière vu de la partie avant
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0) + (CollisionFlag.VEHICLE or 0)
    local len = (v.size ~= nil and v.size.length) or 8
    local fx, fy, fz = getWorldTranslation(front)
    local fhx, _, fhz = localDirectionToWorld(front, 0, 0, 1)
    local flx, _, flz = localDirectionToWorld(front, 1, 0, 0)
    local rx, ry, rz = getWorldTranslation(rear)
    local rhx, _, rhz = localDirectionToWorld(rear, 0, 0, 1)
    local rlx, _, rlz = localDirectionToWorld(rear, 1, 0, 0)
    local k = 0.7071
    local sp = {}
    sp.AV = self:fpSpaceRay(fx, fy, fz, fhx, fhz, mask)
    sp.AVG = self:fpSpaceRay(fx, fy, fz, (fhx + flx) * k, (fhz + flz) * k, mask)
    sp.AVD = self:fpSpaceRay(fx, fy, fz, (fhx - flx) * k, (fhz - flz) * k, mask)
    sp.G = self:fpSpaceRay(rx, ry, rz, rlx, rlz, mask)
    sp.D = self:fpSpaceRay(rx, ry, rz, -rlx, -rlz, mask)
    sp.ARG = self:fpSpaceRay(rx, ry, rz, (-rhx + rlx) * k, (-rhz + rlz) * k, mask)
    sp.ARD = self:fpSpaceRay(rx, ry, rz, (-rhx - rlx) * k, (-rhz - rlz) * k, mask)
    sp.AR = self:fpSpaceRay(rx, ry, rz, -rhx, -rhz, mask)
    -- AR compté depuis le bord arrière de la machine
    local _, _, rootZ = worldToLocal(v.components[1].node, rx, ry, rz)
    local off = (v.size ~= nil and v.size.lengthOffset) or 0
    local overhang = math.max(0, rootZ - (off - len / 2))
    if sp.AR < ADLoaderJob.SPACE_LEN then
        sp.AR = math.max(0, sp.AR - overhang)
    end
    sp.lx, sp.lz = rlx, rlz -- (1.4.8.5) vers la gauche de la partie arrière
    self.fpSpaceMem, self.fpSpaceAt = sp, now
    return sp
end

function LoaderTask:fpSpaceLog(sp)
    local now = g_time or 0
    if sp == nil or (self.fpSpaceLogAt ~= nil and now - self.fpSpaceLogAt < ADLoaderJob.SPACE_LOG_TIME) then
        return
    end
    self.fpSpaceLogAt = now
    log("%s : place libre (m) : AV %.1f, AVG %.1f, AVD %.1f, G %.1f, D %.1f, ARG %.1f, ARD %.1f, AR %.1f", nameOf(self.vehicle),
        sp.AV, sp.AVG, sp.AVD, sp.G, sp.D, sp.ARG, sp.ARD, sp.AR)
end
-- [FP-FIN Chargeur-capteurs 1.4.8.2]

-- [FP-DEBUT Chargeur-fin-silo-tas 1.5.2.4]
-- (1/12 20h18, log 1.5.2.0) couloir vide dans le silo, godet à 0 % sur toute la longueur : la fourche s'arrête 0,8 m
-- après le fond et repousse le reste dehors ; le tas poussé derrière le fond n'était ni compté ni repris (passes
-- à vide sans fin). Fond ouvert (rayons libres derrière le fond) : le tas derrière le fond du couloir, sur au plus
-- TAIL_MAX m, compte dans la rangée et la passe de chargement va jusqu'à lui, TAIL_ROOM m avant tout obstacle.
-- Fond fermé (mur) : rien ne change.
ADLoaderJob.TAIL_MAX = 6          -- m après le fond
ADLoaderJob.TAIL_ROOM = 1.5       -- m gardés avant un obstacle derrière le fond
ADLoaderJob.TAIL_MIN_L = 100      -- L : en dessous, tas ignoré
ADLoaderJob.TAIL_HEIGHTS = { 0.5, 1.2 }

-- fond du couloir courant (milieu du couloir) et sens vers le fond
function LoaderTask:fpLaneEnd()
    local e, dx, dz = self:fpLine()
    if e == nil or self.vecH == nil then
        return nil
    end
    local L = MathUtil.vector2Length(self.vecH.x, self.vecH.z)
    return e.x + dx * L, e.z + dz * L, dx, dz
end

-- longueur libre derrière le fond du couloir courant (0 : fond fermé), mesurée une fois par couloir et par outil
function LoaderTask:fpTailRoom()
    if raycastClosest == nil or CollisionFlag == nil or self.targetBunker == nil then
        return 0
    end
    local t = self:fpLaneShiftTable()
    local lane = self.shovelOffsetCounter or 0
    t.tail = t.tail or {}
    local c = t.tail[lane]
    if c ~= nil and c.tool == self.shovel then
        return c.room
    end
    local fx, fz, dx, dz = self:fpLaneEnd()
    if fx == nil then
        return 0
    end
    local m = self:fpMeasureWalls()
    local half = ((m ~= nil and m.W) or self.shovelWidth or 3) / 2
    local gy = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, fx, 0, fz)
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0)
    local len = 1 + ADLoaderJob.TAIL_MAX + ADLoaderJob.TAIL_ROOM
    local hit
    for _, side in ipairs({ -half, 0, half }) do
        for _, h in ipairs(ADLoaderJob.TAIL_HEIGHTS) do
            -- départ 1 m avant le fond : un mur pile au fond est vu
            local x, z = fx - dx * 1 + (-dz) * side, fz - dz * 1 + dx * side
            local d = self:fpRay(x, gy + h, z, dx, dz, len, mask)
            if d ~= nil and (hit == nil or d < hit) then
                hit = d
            end
        end
    end
    local room = ADLoaderJob.TAIL_MAX
    if hit ~= nil then
        room = math.max(0, math.min(ADLoaderJob.TAIL_MAX, hit - 1 - ADLoaderJob.TAIL_ROOM))
    end
    t.tail[lane] = { tool = self.shovel, room = room }
    log("%s : couloir %d : derriere le fond %s", nameOf(self.vehicle), lane,
        hit == nil and string.format("libre sur %.0f m", room) or string.format("obstacle a %.1f m du fond, %.1f m utilisables", hit - 1, room))
    return room
end

-- tas derrière le fond du couloir courant (L), sur la longueur libre
function LoaderTask:fpTailLevel(room)
    if room == nil or room < 0.5 or DensityMapHeightUtil == nil or DensityMapHeightUtil.getFillLevelAtArea == nil then
        return 0
    end
    local fx, fz, dx, dz = self:fpLaneEnd()
    if fx == nil then
        return 0
    end
    local m = self:fpMeasureWalls()
    local half = ((m ~= nil and m.W) or self.shovelWidth or 3) / 2
    local sx, sz = fx - (-dz) * half, fz - dx * half
    local wx, wz = fx + (-dz) * half, fz + dx * half
    local hx, hz = sx + dx * room, sz + dz * room
    local total = 0
    for _, ft in ipairs(self.fpFillTypes or {}) do
        local ok, l = FarmPilotCall(DensityMapHeightUtil.getFillLevelAtArea, ft, sx, sz, wx, wz, hx, hz)
        if ok and type(l) == "number" then
            total = total + l
        end
    end
    return total >= ADLoaderJob.TAIL_MIN_L and total or 0
end
