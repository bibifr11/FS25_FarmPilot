-- [morceau] Ahead : bras de vidange, obstacle devant. Suite de FieldWorkTaskPipe.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTaskPipe = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTaskPipe -- [morceau]
local GM, safe, debugOn = fpp.GM, fpp.safe, fpp.debugOn -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- CONTACT du bras (lien avec le jeu)
-- ------------------------------------------------------------------------------------------------------------
local function rootOf(o)
    return o ~= nil and (o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node)) or nil
end

-- pied et sortie du bras dans le repère de la machine : { bx, by, bz, ex, ey, ez } ou nil
function GM:pipeBar()
    local h = self.harvester ~= nil and self:harvester() or nil
    local root = rootOf(h)
    if root == nil or AutoDrive == nil or AutoDrive.getDischargeNode == nil then
        return nil
    end
    local dn = safe(AutoDrive.getDischargeNode, h)
    if dn == nil or dn == 0 then
        return nil
    end
    local wx, wy, wz = getWorldTranslation(dn)
    local ex, ey, ez = worldToLocal(root, wx, wy, wz)
    -- pied : premier noeud du bras, sinon l'axe de la machine à la hauteur et au niveau de la sortie
    local bx, by, bz = 0, ey, ez
    local sp = h.spec_pipe
    local n1 = sp ~= nil and type(sp.nodes) == "table" and sp.nodes[1] ~= nil and sp.nodes[1].node or nil
    if n1 ~= nil and n1 ~= 0 and entityExists(n1) then
        local px, py, pz = getWorldTranslation(n1)
        bx, by, bz = worldToLocal(root, px, py, pz)
    end
    return { bx, by, bz, ex, ey, ez }, root
end

function GM:pipeCb(id)
    if id == nil or id == 0 or (g_currentMission ~= nil and id == g_currentMission.terrainRootNode) then
        return true
    end
    local mission = g_currentMission
    local o = mission ~= nil and mission.getNodeObject ~= nil and mission:getNodeObject(id) or nil
    if o == nil then
        local p = getParent(id)
        if p ~= nil and p ~= 0 and mission ~= nil and mission.getNodeObject ~= nil then
            o = mission:getNodeObject(p)
        end
    end
    if o ~= nil and o.getRootVehicle ~= nil then
        return true -- véhicules : la benne passe sous le bras
    end
    if CollisionFlag ~= nil and CollisionFlag.getHasGroupFlagSet ~= nil and CollisionFlag.VEHICLE ~= nil then
        local okV, isV = pcall(CollisionFlag.getHasGroupFlagSet, id, CollisionFlag.VEHICLE)
        if okV and isV == true then
            return true -- [FP Bras-vidange-arbre] pièce de véhicule (la machine elle-même, masque DEFAULT)
        end
    end
    if GM.isTriggerNode ~= nil and GM.isTriggerNode(id) then
        return true -- [FP Bras-vidange-arbre] zone de détection
    end
    if FPPlanBorder ~= nil and FPPlanBorder.isPlant ~= nil and FPPlanBorder.isPlant(id, o) then
        return true
    end
    if o == nil and ADSensor ~= nil and ADSensor.isElementBlockingVehicle ~= nil and not ADSensor:isElementBlockingVehicle(id) then
        return true -- panneau, déclencheur
    end
    self.pipeHitName = o ~= nil and tostring(o.getName ~= nil and safe(o.getName, o) or "?") or tostring(getName(id))
    local okP, hx, _, hz = pcall(getWorldTranslation, id)
    if okP and hx ~= nil then
        self.pipeHitX, self.pipeHitZ = hx, hz -- [FP Bras-vidange-ecart] position du tronc touché
    end
    return false
end

-- [FP Bras-vidange-ecart] état du bras pour le journal : état actuel / visé, changement vers « rentré » permis par le jeu
function GM:pipeStateText()
    local h = self.harvester ~= nil and self:harvester() or nil
    local sp = h ~= nil and h.spec_pipe or nil
    if sp == nil then
        return "bras illisible"
    end
    local allowed = h.getIsPipeStateChangeAllowed ~= nil and safe(h.getIsPipeStateChangeAllowed, h, 1)
    return string.format("bras état %s (visé %s, %s états), rentrer permis par le jeu : %s, sorti : %s", tostring(sp.currentState), tostring(sp.targetState),
        tostring(sp.numStates or (type(sp.pipeStates) == "table" and #sp.pipeStates) or "?"), tostring(allowed), tostring(self:pipeIsOut()))
end

-- barre (repère de la machine) contre les objets fixes : nom de l'objet touché ou nil
-- [FP-DEBUT Capteur-boite-buse] (20/12, boîte du tapis à plat, gonflée et décalée du tapis réel) boîte posée sur le
-- tapis réel : du pied (1er noeud du bras) à la buse (point de vidange), inclinée comme lui, relue à chaque lecture ;
-- la couronne (CROWN) reste dans la détection, autour du même tapis ; la boîte dessinée est le tapis lui-même
function GM:pipeTapisBox(bar, root)
    local ax, ay, az = localToWorld(root, bar[1], bar[2], bar[3])
    local bx, by, bz = localToWorld(root, bar[4], bar[5], bar[6])
    local dx, dy, dz = bx - ax, by - ay, bz - az
    local len = sqrt(dx * dx + dz * dz)
    local l3 = sqrt(len * len + dy * dy)
    if l3 < 0.5 then -- [FP Capteur-bras-suit] longueur en pente : un bras relevé est presque vertical
        return nil
    end
    return { cx = (ax + bx) / 2, cy = (ay + by) / 2, cz = (az + bz) / 2, rx = -math.atan2(dy, len), ry = math.atan2(dx, dz),
        ux = dx / l3, uy = dy / l3, uz = dz / l3, hl = l3 / 2 }
end

function GM:pipeTapisDraw(t, r, g, b)
    if t ~= nil and debugOn() and DebugUtil ~= nil and DebugUtil.drawOverlapBox ~= nil then
        DebugUtil.drawOverlapBox(t.cx, t.cy, t.cz, t.rx, t.ry, 0, FieldWorkTaskPipe.BAR_HALF, FieldWorkTaskPipe.BAR_HALF, t.hl, r, g, b)
    end
end

function GM:pipeBarHit(bar, root, color)
    local t = self:pipeTapisBox(bar, root)
    if t == nil or overlapBox == nil or CollisionFlag == nil then
        return nil
    end
    -- [FP Bras-vidange-arbre] la couronne n'a pas de collision, seul le tronc en a : CROWN de chaque côté et au bout ;
    -- masque DEFAULT en plus (arbres et objets posés sur la carte)
    local crown = FieldWorkTaskPipe.CROWN or 0
    local h = crown / 2
    local hw = FieldWorkTaskPipe.BAR_HALF + crown
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0) + (CollisionFlag.BUILDING or 0)
    self.pipeHitName = nil
    overlapBox(t.cx + t.ux * h, t.cy + t.uy * h, t.cz + t.uz * h, t.rx, t.ry, 0, hw, FieldWorkTaskPipe.BAR_HALF_Y, t.hl + h, "pipeCb", self, mask, true, true, true, true)
    local hit = self.pipeHitName ~= nil
    if color ~= nil then
        self:pipeTapisDraw(t, hit and 1 or color[1], hit and 0 or color[2], hit and 0 or color[3])
    end
    return self.pipeHitName
end
-- [FP-FIN Capteur-boite-buse]

-- [FP-DEBUT Bras-vidange-ecart] (16/12, Varitron 470 champ 56 : arbre du bord au niveau du tapis, sur le côté ; le
-- capteur du tapis le voyait mais la machine ne se décalait pas, tapis contre le tronc, roues qui patinent) boîte
-- devant le bras sorti, de sa barre à AHEAD m devant ; tronc vu là, du côté du bras et à portée : écart demandé à la
-- tâche (io.pipeAhead, pris par FieldWorkTaskFieldAvoid) de quoi laisser AHEAD_CLEAR m entre le bout du bras et le tronc
function GM:pipeAheadUpdate(bar, root, name)
    local FPp = FieldWorkTaskPipe
    local now = g_time or 0
    if now - (self.pipeAheadAt or -1e9) < FPp.AHEAD_MS or abs(self:speed()) < FPp.MIN_KMH then
        -- (17/12, boîte qui clignotait : dessinée seulement à la lecture, toutes les AHEAD_MS) dernière boîte redessinée
        -- à chaque image, à sa place dans le repère de la machine
        local b = self.pipeAheadBox
        if b ~= nil and debugOn() and DebugUtil ~= nil and DebugUtil.drawOverlapBox ~= nil then
            local bx, by, bz = localToWorld(root, b.lx, b.ly, b.lz)
            local fx, _, fz = localToWorld(root, 0, b.ly, 1)
            local ox, _, oz = localToWorld(root, 0, b.ly, 0)
            local r, g, bl = GM.sensorColor("bras", b.hit) -- [FP Capteurs-familles]
            DebugUtil.drawOverlapBox(bx, by, bz, 0, math.atan2(fx - ox, fz - oz), 0, b.ex, b.ey, b.ez, r, g, bl)
            local tx, ty, tz = localToWorld(root, b.lx, b.ly + b.ey + 0.3, b.lz + b.ez)
            GM.sensorLabel(self.vehicle, "zone bras", tx, ty, tz, "Zone du bras", "bras", b.hit)
        end
        return
    end
    self.pipeAheadAt = now
    local f0 = FPp.BAR_FROM
    local ix, iz = bar[1] + (bar[4] - bar[1]) * f0, bar[3] + (bar[6] - bar[3]) * f0
    local ex, ez = bar[4], bar[6]
    local side = ex >= 0 and 1 or -1
    local xIn, xOut = min(ix * side, ex * side), max(ix * side, ex * side) + FPp.CROWN
    local up = self.pipeRaised ~= nil and self:pipeRaised()
    if up then
        xIn = 0 -- [FP Capteur-bras-suit] bras relevé au-dessus de la machine : regardé depuis l'axe
    end
    local zFront = max(iz, ez) + FPp.BAR_HALF + FPp.CROWN
    local lcx, lcz = side * (xIn + xOut) / 2, zFront + FPp.AHEAD / 2
    local cy = (bar[2] + bar[5]) / 2
    local wx, wy, wz = localToWorld(root, lcx, cy, lcz)
    local fx, _, fz = localToWorld(root, 0, cy, 1)
    local ox, _, oz = localToWorld(root, 0, cy, 0)
    local ry = math.atan2(fx - ox, fz - oz)
    local hy = FPp.BAR_HALF_Y + abs(bar[5] - bar[2]) / 2
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0) + (CollisionFlag.BUILDING or 0)
    self.pipeHitName, self.pipeHitX, self.pipeHitZ = nil, nil, nil
    overlapBox(wx, wy, wz, 0, ry, 0, (xOut - xIn) / 2, hy, FPp.AHEAD / 2, "pipeCb", self, mask, true, true, true, true)
    self.pipeAheadBox = { lx = lcx, ly = cy, lz = lcz, ex = (xOut - xIn) / 2, ey = hy, ez = FPp.AHEAD / 2, hit = self.pipeHitName ~= nil }
    if debugOn() and DebugUtil ~= nil and DebugUtil.drawOverlapBox ~= nil then
        local hit = self.pipeHitName ~= nil
        local r, g, bl = GM.sensorColor("bras", hit) -- [FP Capteurs-familles]
        DebugUtil.drawOverlapBox(wx, wy, wz, 0, ry, 0, (xOut - xIn) / 2, hy, FPp.AHEAD / 2, r, g, bl)
    end
    if self.pipeHitName == nil then
        return
    end
    -- (17/12, 1.7.1.4 : « LOD0 vu à 1.0 m de l'axe », écart de 6 m, capteur AV « rien » : la position prise était
    -- l'origine de l'objet touché, pas l'endroit touché ; pour une haie ou un groupe d'arbres elle est ailleurs)
    -- bord intérieur de l'obstacle = tranche (en long) la plus proche de l'axe qui touche, puis le plus près devant
    -- dans cette tranche
    local hitName = self.pipeHitName
    local step = FPp.AHEAD_STEP
    local function sliceHit(x0, x1, z0, z1)
        local sx, sy, sz = localToWorld(root, side * (x0 + x1) / 2, cy, (z0 + z1) / 2)
        self.pipeHitName = nil
        overlapBox(sx, sy, sz, 0, ry, 0, (x1 - x0) / 2, hy, (z1 - z0) / 2, "pipeCb", self, mask, true, true, true, true)
        return self.pipeHitName ~= nil
    end
    local xEdge = nil
    local x = xIn
    while x < xOut - 1e-3 do
        if sliceHit(x, min(x + step, xOut), zFront, zFront + FPp.AHEAD) then
            xEdge = x
            break
        end
        x = x + step
    end
    if xEdge == nil then
        return
    end
    local zEdge = zFront + FPp.AHEAD
    local z = zFront
    while z < zFront + FPp.AHEAD - 1e-3 do
        if sliceHit(xEdge, min(xEdge + step, xOut), z, min(z + 2 * step, zFront + FPp.AHEAD)) then
            zEdge = z
            break
        end
        z = z + 2 * step
    end
    self.pipeHitName = hitName
    local lx, lz = xEdge, zEdge
    -- [FP Capteur-distance-cote] (18/12, 1.7.2.2 champ 56 : bord lu 2,2 puis 1,7 / 3,2 / 4,7 m d'une lecture à
    -- l'autre) bord intérieur = le plus proche de l'axe parmi tous les troncs vus dans la boîte (mémoire), pas une
    -- seule tranche
    local mx, mz, nSeen = self:pipeSideNearest(root, side, xIn, xOut, zFront, zFront + FPp.AHEAD)
    if mx ~= nil and mx < lx then
        lx, lz = mx, mz
    end
    local tx, _, tz = localToWorld(root, side * (xEdge + step / 2), cy, zEdge + step)
    local need = abs(ex) + FPp.BAR_HALF + FPp.AHEAD_CLEAR - lx
    -- partie qui doit passer : le bras, compté depuis le point de conduite de la tâche (tractorPose)
    local px, pz, phx, phz = self:tractorPose()
    local bwx, _, bwz = localToWorld(root, ex, cy, max(iz, ez) + FPp.BAR_HALF)
    local lead = (bwx - px) * phx + (bwz - pz) * phz
    if now - (self.pipeAheadLogAt or -1e9) >= 1000 then
        self.pipeAheadLogAt = now
        print(string.format("[FP-Plan] %s : bras de vidange : %s vu à %.1f m devant le bras, bord intérieur à %.1f m de l'axe (bout du bras à %.1f m) : écart de %.1f m demandé%s",
            name, tostring(self.pipeHitName), lz - (max(iz, ez) + FPp.BAR_HALF), lx, abs(ex), max(need, 0),
            up and string.format(" (bras relevé, regardé de %.1f à %.1f m de haut)", cy - hy, cy + hy) or "")) -- [FP Capteur-bras-suit]
    end
    if need > 0 then
        -- [FP Ecart-mesure-ligne] bord intérieur de l'obstacle (monde) et portée du bras : l'écart est recalculé sur la
        -- ligne du plan par FieldWorkTaskFieldAvoid (machine de travers : la boîte, dans l'axe de la machine, se trompe)
        local edx, _, edz = localToWorld(root, side * lx, cy, lz)
        self.pipeAhead = { what = "devant", x = tx, z = tz, r = 1.0, minDv = need, lead = lead, src = "bras de vidange", t = now,
            side = side, seen = nSeen or 0, -- [FP Capteur-distance-cote] côté du bras, troncs vus dans la boîte
            edgeX = edx, edgeZ = edz, reach = abs(ex) + FPp.BAR_HALF, lxAxis = lx }
    end
end
-- [FP-FIN Bras-vidange-ecart]
