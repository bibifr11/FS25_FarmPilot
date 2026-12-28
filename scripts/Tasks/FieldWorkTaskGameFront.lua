-- [morceau] Front : obstacle devant, rayons et largeur. Suite de FieldWorkTaskGame.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskGame -- [morceau]
local GM, safe, rootNode = fpp.GM, fpp.safe, fpp.rootNode -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Capteurs
-- ------------------------------------------------------------------------------------------------------------
local function vehiclePos(o)
    local node = rootNode(o)
    if node == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(node)
    local r = 2
    if o.size ~= nil and o.size.length ~= nil then
        r = math.max(o.size.length or 4, o.size.width or 3) / 2
    end
    return x, z, r
end

-- (21/11, 1.1.8.2 champ 13 : la Big X arrêtée par sa propre benne, la 728 qui la suivait en poursuite, puis
-- bloquée) les bennes en « Décharger moissonneuse » qui suivent cette machine ou lui sont attitrées : comme sous
-- Courseplay, jamais un obstacle pour elle
GM.OWN_UNLOADER_NEAR = 8 -- m : capteur touché sans véhicule lu, une de ses bennes à moins de ça du point devant = c'est elle
function GM:ownUnloaders()
    local list = {}
    local v = self.vehicle
    local h = self.harvester ~= nil and self:harvester() or nil
    if AutoDrive == nil or AutoDrive.getAllVehicles == nil or AutoDrive.MODE_UNLOAD == nil then
        return list
    end
    local function mine(c)
        return c ~= nil and (c == v or c == h or (c.getRootVehicle ~= nil and safe(c.getRootVehicle, c) == v))
    end
    local hm = ADHarvestManager
    local assigned = hm ~= nil and hm.getAssignedUnloader ~= nil and h ~= nil and safe(hm.getAssignedUnloader, hm, h) or nil
    local sticky = h ~= nil and h.ad ~= nil and h.ad.stickyUnloader or (v.ad ~= nil and v.ad.stickyUnloader) or nil
    for _, u in pairs(safe(AutoDrive.getAllVehicles) or {}) do
        local mode = u ~= v and u.ad ~= nil and u.ad.modes ~= nil and u.ad.modes[AutoDrive.MODE_UNLOAD] or nil
        local sm = mode ~= nil and u.ad.stateModule or nil
        if sm ~= nil and safe(sm.isActive, sm) == true and safe(sm.getMode, sm) == AutoDrive.MODE_UNLOAD
            and (mine(mode.combine) or u == assigned or u == sticky) then
            list[#list + 1] = u
        end
    end
    return list
end

function GM:isOwnUnloaderAhead(other, fx, fz)
    for _, u in ipairs(self:ownUnloaders()) do
        local parts = u.getChildVehicles ~= nil and safe(u.getChildVehicles, u) or nil
        if type(parts) ~= "table" or #parts == 0 then
            parts = { u }
        end
        for _, p in pairs(parts) do
            if other ~= nil and (p == other or u == other) then
                return u
            end
            if other == nil and fx ~= nil then
                local x, z, r = vehiclePos(p)
                if x ~= nil and math.sqrt((x - fx) ^ 2 + (z - fz) ^ 2) <= r + GM.OWN_UNLOADER_NEAR then
                    return u
                end
            end
        end
    end
    return nil
end

-- (22/11, 1.2.2.5, la Lexion a poussé le tracteur de la benne 5 min : détection d'obstacle obligatoire) détection propre devant l'avant de l'attelage (coupe comprise) : tout véhicule (benne attitrée
-- comprise, tracteur ou remorque) dont un point de l'emprise est dans une boîte devant, de la largeur de l'outil
GM.BOX_AHEAD_MIN = 3       -- m devant l'avant de l'attelage au moins
GM.BOX_AHEAD_TIME = 1.2    -- s de route ajoutées à la longueur de la boîte (vitesse x ça)
GM.BOX_SIDE = 0.4          -- m de plus de chaque côté de la largeur de l'outil
GM.BOX_BACK = 1.0          -- m en arrière de l'avant (véhicule déjà au contact)
GM.BOX_CACHE = 200         -- ms entre deux lectures

local function footprint(o)
    local node = rootNode(o)
    if node == nil then
        return nil
    end
    local sz = o.size or {}
    local w, l, off = (sz.width or 3) / 2, (sz.length or 5) / 2, sz.lengthOffset or 0
    local pts = {}
    for _, q in ipairs({ { 0, 0 }, { w, l }, { -w, l }, { w, -l }, { -w, -l }, { 0, l }, { 0, -l }, { w, 0 }, { -w, 0 } }) do
        local x, _, z = localToWorld(node, q[1], 0, q[2] + off)
        pts[#pts + 1] = { x = x, z = z }
    end
    return pts
end

function GM:frontBoxObstacle()
    local now = g_time or 0
    if self.boxAt ~= nil and now - self.boxAt < GM.BOX_CACHE then
        return self.boxHit
    end
    self.boxAt, self.boxHit = now, nil
    if g_currentMission == nil or g_currentMission.vehicleSystem == nil then
        return nil
    end
    local v = self.vehicle
    local myRoot = v.getRootVehicle ~= nil and safe(v.getRootVehicle, v) or v
    local x, z, hx, hz = self:tractorPose()
    local g = self.geo or {}
    local front = g.front or GM.FRONT
    local ox, oz = self:toolPose()
    local toolAlong = (ox - x) * hx + (oz - z) * hz
    if toolAlong + 0.5 > front then
        front = toolAlong + 0.5 -- coupe devant le tracteur
    end
    local half = math.max(g.width or 3, 3) / 2 + GM.BOX_SIDE
    local mps = math.abs(self:speed()) / 3.6
    local a0, a1 = front - GM.BOX_BACK, front + math.max(GM.BOX_AHEAD_MIN, 1.5 + mps * GM.BOX_AHEAD_TIME)
    for _, o in pairs(g_currentMission.vehicleSystem.vehicles or {}) do
        local root = o.getRootVehicle ~= nil and safe(o.getRootVehicle, o) or o
        if o ~= v and root ~= myRoot and o.isDeleted ~= true then
            local pts = footprint(o)
            for _, p in ipairs(pts or {}) do
                local rx, rz = p.x - x, p.z - z
                local along = rx * hx + rz * hz
                local side = math.abs(rx * hz - rz * hx)
                if along >= a0 and along <= a1 and side <= half then
                    local name = o.getName ~= nil and safe(o.getName, o) or "?"
                    self.boxHit = { x = p.x, z = p.z, r = 1.5, what = "véhicule (" .. tostring(name) .. ", " .. string.format("%.1f", along - front) .. " m devant)", vehicle = o }
                    return self.boxHit
                end
            end
        end
    end
    return nil
end

-- [FP-DEBUT Capteur-progressif 1.5.9.0]
-- capteurs séparés devant (AV) et derrière (AR) : chacun ses niveaux (fin de chaque niveau, m) et ses vitesses
-- (km/h au plus par niveau ; niveau 1 = nil = arrêt) (3/12 18h03 : 0-0,25, 0,25-0,5, 0,5-1, 1-1,5, 1,5-2, 2-3, 3-5)
GM.PROG = {
    AV = { bounds = { 0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 5.0 }, kmh = { nil, 1, 2, 3, 4, 5, 6 } },
    AR = { bounds = { 0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 5.0 }, kmh = { nil, 1, 2, 3, 4, 5, 6 } },
}
GM.PROG_LEVELS = 7
GM.PROG_CHUNK = 0.5          -- m : tronçon de rayon au plus (le capteur suit la courbe)
GM.PROG_LEN = 8              -- m : longueur des rayons
GM.PROG_HEIGHTS = { 0.25, 1.0 } -- m au-dessus du sol (5/12 : rayon bas à 25 cm, voit les murets)
-- [FP-DEBUT Capteur-ignore-trigger] (5/12, champ 80, LEXION 6900 + Convio Flex 1080 : capteur AV « objet à 0.00 m,
-- niveau 1 » sur trailerTrigger6900 / trailerTrigger8900, zones de détection de la moissonneuse elle-même, arrêt
-- « Obstacle au demi-tour » en boucle) un trigger (zone de détection sans matière) n'est pas un obstacle
function GM.isTriggerNode(node)
    if CollisionFlag ~= nil and CollisionFlag.TRIGGER ~= nil and CollisionFlag.getHasGroupFlagSet ~= nil then
        local ok, r = pcall(CollisionFlag.getHasGroupFlagSet, node, CollisionFlag.TRIGGER)
        if ok and r == true then
            return true
        end
    end
    local okN, nm = pcall(getName, node)
    return okN and type(nm) == "string" and string.find(string.lower(nm), "trigger", 1, true) ~= nil
end
-- [FP-FIN Capteur-ignore-trigger]

function GM:frontRayCb(hitObjectId, x, y, z, distance)
    if hitObjectId == nil or hitObjectId == 0 or distance == nil then
        return true
    end
    if g_currentMission ~= nil and hitObjectId == g_currentMission.terrainRootNode then
        return true
    end
    if GM.isTriggerNode(hitObjectId) then
        return true -- [FP Capteur-ignore-trigger] zone de détection, pas un obstacle
    end
    local o = g_currentMission ~= nil and g_currentMission.getNodeObject ~= nil and g_currentMission:getNodeObject(hitObjectId) or nil
    if o ~= nil and o.getRootVehicle ~= nil then
        return true -- engins : boîte devant (frontBoxObstacle)
    end
    if FPPlanBorder ~= nil and FPPlanBorder.isPlant ~= nil and FPPlanBorder.isPlant(hitObjectId, o) then
        -- [FP Vigne-contact-piquet] pied / piquet gardé à part : contact en vigne
        if self.frontRayPlant == nil or distance < self.frontRayPlant then
            self.frontRayPlant, self.frontRayPX, self.frontRayPZ = distance, x, z
        end
        return true -- pieds de vigne : tenus par le tracé
    end
    if self.frontRayDist == nil or distance < self.frontRayDist then
        self.frontRayDist, self.frontRayX, self.frontRayZ = distance, x, z
        self.frontRayObj = hitObjectId -- [FP Capteur-avant-mesure] nom dans la trace
    end
    return true
end

-- [FP-DEBUT Capteur-roues-folles]
-- (24/12, Ventor 4150, 1.8.0.4 : capteurs AV et AR de travers, courbe écrite 0.619/m (rayon 1,6 m) en ligne droite, roues
-- lues à 71° pour 36° au plus) les deux roues de transport tournent librement et leur angle comptait dans la moyenne.
-- Machine qui a des roues folles : elles ne comptent plus, et le mouvement est calculé sur les vraies roues, chacune à sa
-- place et à son angle (l'essieu arrière de la Ventor braque aussi). Machine sans roue folle : rien ne change
function GM:hasFreeWheels()
    if self.freeWheels == nil then
        local spec = self.vehicle ~= nil and self.vehicle.spec_wheels or nil
        if spec == nil or type(spec.wheels) ~= "table" or #spec.wheels == 0 then
            return false
        end
        self.freeWheels = false
        for _, w in ipairs(spec.wheels) do
            if type(w.physics) == "table" and w.physics.versatileYRot == true then
                self.freeWheels = true
            end
        end
    end
    return self.freeWheels
end

-- mouvement de la machine par mètre avancé, au point de conduite : rotation k (1/m, + vers la gauche) et glissement de
-- côté u (m vers la gauche), le mieux accordé à toutes les roues porteuses (aucune ne dérape de côté). nil si la machine
-- n'a pas de roue folle ou si c'est illisible
function GM:steerTwist()
    if self.node == nil or not self:hasFreeWheels() then
        return nil
    end
    return self:wheelTwist(self.node)
end

-- même calcul dans le repère de node ; zMax : seulement les roues derrière cette place (m, repère de node)
function GM:wheelTwist(node, zMax)
    local maxLoad = 0
    for _, w in ipairs(self.vehicle.spec_wheels.wheels) do
        local ph = w.physics
        if type(ph) == "table" and type(ph.restLoad) == "number" then
            maxLoad = math.max(maxLoad, ph.restLoad)
        end
    end
    local a11, a12, a22, b1, b2, n = 0, 0, 0, 0, 0, 0
    for _, w in ipairs(self.vehicle.spec_wheels.wheels) do
        local ph = w.physics
        -- roues d'appui (roues folles, roues de jauge de la coupe) : elles ne guident pas la machine
        local support = type(ph) ~= "table" or ph.versatileYRot == true
            or (maxLoad > 0 and type(ph.restLoad) == "number" and ph.restLoad < 0.25 * maxLoad)
        if not support and w.node ~= nil and ph.positionZ ~= nil then
            local ok, wx, wy, wz = pcall(localToWorld, w.node, ph.positionX or 0, ph.positionY or 0, ph.positionZ)
            if ok and wx ~= nil then
                local x, _, z = worldToLocal(node, wx, wy, wz)
                local a = type(ph.steeringAngle) == "number" and ph.steeringAngle or 0
                if zMax == nil or z < zMax then
                    local c, s = math.cos(a), math.sin(a)
                    local e = z * c + x * s
                    a11, a12, a22 = a11 + c * c, a12 + c * e, a22 + e * e
                    b1, b2, n = b1 + c * s, b2 + e * s, n + 1
                end
            end
        end
    end
    local det = a11 * a22 - a12 * a12
    if n < 3 or det < 1 then
        return nil
    end
    local u, k = (b1 * a22 - b2 * a12) / det, (a11 * b2 - a12 * b1) / det
    local rt = self.vehicle.rotatedTime
    if type(rt) == "number" and math.abs(rt) > 0.02 and rt * k < 0 then
        u, k = -u, -k -- côté donné par le jeu (rotatedTime, + = gauche)
    end
    return math.max(-0.6, math.min(0.6, k)), math.max(-0.6, math.min(0.6, u))
end

-- chemin d'un point de la machine (monde), sens = 1 en avant, -1 en recul : direction de marche (dx, dz) et courbure (1/m,
-- + vers la gauche du sens de marche) à cet endroit ; nil sans roue folle (calcul habituel)
-- body : partie arrière d'une machine articulée (GM:rearBody), son propre chemin
function GM:steerPath(px, pz, sens, body)
    local k, u, x, z, hx, hz
    if body ~= nil then
        k, u, x, z, hx, hz = body.k, body.u, body.x, body.z, body.hx, body.hz
    else
        k, u = self:steerTwist()
        if k == nil then
            return nil
        end
        x, z, hx, hz = self:tractorPose()
    end
    local lz, lx = (px - x) * hx + (pz - z) * hz, (px - x) * hz - (pz - z) * hx
    local vx, vz = u + k * lz, 1 - k * lx
    local v = math.sqrt(vx * vx + vz * vz)
    if v < 0.1 then
        return nil
    end
    local dx, dz, kp = sens * (hx * vz + hz * vx) / v, sens * (hz * vz - hx * vx) / v, sens * k / v
    -- levelRay tourne à la fin de chaque tronçon droit : départ tourné d'un demi-tronçon, la corde suit alors l'arc
    local t = kp * GM.PROG_CHUNK / 2
    local ct, st = math.cos(t), math.sin(t)
    return dx * ct + dz * st, dz * ct - dx * st, kp
end
-- [FP-FIN Capteur-roues-folles]

-- [FP-DEBUT Capteur-recul-articulee]
-- (28/12, 1.8.6.5, Terra Dos 5-40, champ 27, point 228 : elle pousse un tronc en recul, capteur AR à 0,58 m puis plus
-- rien) les rayons partaient dans l'axe de la partie avant ; pliée à l'articulation, son arrière est à côté.
-- Récolteuse articulée : partie arrière là où elle est à cet instant (son propre nœud), bout arrière et demi-largeur de la
-- fiche du jeu, chemin donné par ses propres roues. { x, z, hx, hz (pose), k, u (GM:steerTwist), zB (bout arrière, m),
-- half, top, ex, ez (bout arrière, monde) } ; nil pour toutes les autres machines et en vigne
function GM:rearBody()
    if self.opts ~= nil and self.opts.vineRows ~= nil or self:articulatedSpan() == nil then
        return nil
    end
    local v = self.vehicle
    local root = rootNode(v)
    local joint = v.spec_articulatedAxis.componentJoint
    local ids = type(joint) == "table" and joint.componentIndices or nil
    local sz = v.size
    if root == nil or type(ids) ~= "table" or not entityExists(root) or joint.jointNode == nil or not entityExists(joint.jointNode)
        or type(sz) ~= "table" or type(sz.length) ~= "number" then
        return nil
    end
    local node
    for i = 1, 2 do
        local c = v.components[ids[i]]
        if c ~= nil and c.node ~= nil and c.node ~= root and entityExists(c.node) then
            node = c.node
        end
    end
    if node == nil then
        return nil
    end
    local _, _, zJ = worldToLocal(node, getWorldTranslation(joint.jointNode))
    local zB = (sz.lengthOffset or 0) - sz.length / 2
    if zJ - zB < 1 then
        return nil -- partie devant l'articulation : le nœud racine est déjà à l'arrière
    end
    local x, _, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local n = math.sqrt(dx * dx + dz * dz)
    if n < 0.1 then
        return nil
    end
    dx, dz = dx / n, dz / n
    local k, u = self:wheelTwist(node, zJ)
    if k == nil then
        k, u = self:steerCurvature(), 0
    end
    local top = tonumber(sz.height) or 0
    return { x = x, z = z, hx = dx, hz = dz, k = k, u = u, zB = zB, half = self:tractorHalf(), top = top > 1 and top or 3.5,
        ex = x + dx * zB, ez = z + dz * zB }
end
-- [FP-FIN Capteur-recul-articulee]

-- courbure du trajet (1/m, + vers la gauche du véhicule) d'après le dernier braquage donné au jeu (GM:drive)
function GM:steerCurvature()
    local kr, ur = self:steerTwist() -- [FP Capteur-roues-folles]
    if kr ~= nil then
        return kr / math.sqrt(1 + ur * ur)
    end
    local W = self.geo ~= nil and self.geo.wheelBase or nil
    if W == nil or W <= 0.5 then
        return 0
    end
    -- [FP-DEBUT Capteur-roues-reelles] (4/12 20h13 : le capteur suit la courbe que l'avant du tracteur décrit avec
    -- le braquage RÉEL des roues) angle des roues directrices lu dans le jeu (moyenne des roues qui braquent), côté
    -- donné par rotatedTime (+ = gauche) ; sinon le dernier braquage demandé comme avant
    local real, left = self:wheelSteer()
    if real ~= nil then
        return math.tan(math.min(real, math.rad(60))) / W * (left and 1 or -1)
    end
    -- [FP-FIN Capteur-roues-reelles]
    if self.lastSteerAng == nil then
        return 0
    end
    return math.tan(math.min(self.lastSteerAng, math.rad(60))) / W * (self.lastSteerLeft and 1 or -1)
end

-- braquage réel des roues : angle (rad, >= 0) et gauche (bool), ou nil si illisible
function GM:wheelSteer()
    local v = self.vehicle
    local rt = v ~= nil and v.rotatedTime or nil
    local spec = v ~= nil and v.spec_wheels or nil
    if type(rt) ~= "number" or spec == nil or type(spec.wheels) ~= "table" then
        return nil
    end
    local sum, n = 0, 0
    for _, w in ipairs(spec.wheels) do
        local a = (type(w.physics) == "table" and w.physics.steeringAngle) or w.steeringAngle
        if type(w.physics) == "table" and w.physics.versatileYRot == true then
            a = nil -- [FP Capteur-roues-folles] tourne librement : pas un braquage
        end
        if type(a) == "number" and math.abs(a) > 1e-4 then
            sum, n = sum + math.abs(a), n + 1
        end
    end
    if n == 0 then
        if math.abs(rt) < 1e-4 then
            return 0, true -- roues droites
        end
        return nil
    end
    return sum / n, rt > 0
end

-- distance (m, le long du trajet) et point du plus proche objet fixe depuis (fx, fz) dans le sens (dx, dz) ; le
-- capteur suit la courbe du véhicule (curv, 1/m, + vers la gauche du sens de marche) : PROG_LEVELS niveaux
-- (GM.PROG[label].bounds), en tronçons de PROG_CHUNK m au plus, chacun tourné comme le trajet ; largeur 2 x half (celle du tracteur). Débogage capteurs : niveaux
-- dessinés en jeu (vert loin -> rouge près, niveau touché en blanc) et distance au journal chaque seconde
GM.PROG_RAY_MS = 100         -- ms : rayons relus au plus toutes les PROG_RAY_MS par capteur (petits PC)
-- own : machine à roues folles en recul, vraie largeur mesurée ajoutée (FPVehicleSense.backRun)
-- body : partie arrière d'une machine articulée (GM:rearBody), pour ce même calcul
function GM:levelRay(fx, fz, dx, dz, half, label, curv, own, body)
    if raycastAll == nil or getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return nil
    end
    local now0 = g_time or 0
    self.rayCache = self.rayCache or {}
    local c = self.rayCache[label]
    if c ~= nil and now0 - c.t < GM.PROG_RAY_MS and not GM.sensorDebug() then -- débogage : dessin à chaque image
        self.rayHitSide = c.side
        self.rayPlant = c.plant
        return c.best, c.bx, c.bz
    end
    -- [FP Capteur-largeur-outil] rayons en travers : gauche, milieu, droite comme avant ; largeur de l'outil au bout
    -- (GM:endWidth) : un rayon tous les END_RAY_STEP m environ
    local sides = self.raySides ~= nil and self.raySides[label] or nil
    if sides == nil or sides.half ~= half then
        sides = { -half, 0, half }
    end
    local best, bx, bz, hitK
    local pBest, pbx, pbz -- [FP Vigne-contact-piquet] pied de vigne / piquet le plus proche
    self.rayHitSide = nil -- [FP Capteur-avant-couple] rayon touché : -1 droit, 0 milieu, 1 gauche
    local px, pz, ux, uz = fx, fz, dx, dz
    local marks = {}
    local s0 = 0
    for k = 1, GM.PROG_LEVELS do
        marks[k] = { px, pz, uz, -ux }
        local len = GM.PROG[label].bounds[k] - s0
        local n = math.max(1, math.ceil(len / GM.PROG_CHUNK - 1e-6))
        local L = len / n
        local turn = type(curv) == "number" and curv * L or 0
        local ct, st = math.cos(turn), math.sin(turn)
        for _ = 1, n do
            -- [FP Capteur-avant-trajet] curv fonction : tournant de chaque tronçon pris sur le trajet prévu
            if type(curv) == "function" then
                turn = curv(s0, L)
                ct, st = math.cos(turn), math.sin(turn)
            end
            if best == nil then
                local lx, lz = uz, -ux
                for _, side in ipairs(sides) do
                    local sx, sz = px + lx * side, pz + lz * side
                    local gy = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, sx, 0, sz)
                    for _, h in ipairs(GM.PROG_HEIGHTS) do
                        self.frontRayDist, self.frontRayPlant = nil, nil
                        raycastAll(sx, gy + h, sz, ux, 0, uz, L + 0.05, "frontRayCb", self, 4294967295)
                        if self.frontRayPlant ~= nil and (pBest == nil or s0 + self.frontRayPlant < pBest) then
                            pBest, pbx, pbz = s0 + self.frontRayPlant, self.frontRayPX, self.frontRayPZ
                        end
                        if self.frontRayDist ~= nil and (best == nil or s0 + self.frontRayDist < best) then
                            best, bx, bz = s0 + self.frontRayDist, self.frontRayX, self.frontRayZ
                            self.rayHitSide = side < 0 and -1 or (side > 0 and 1 or 0)
                            -- [FP Capteur-avant-mesure] trace privée : rayon (côté, hauteur), départ, objet touché
                            if GM.sensorDebug() then
                                local okN, nm = pcall(getName, self.frontRayObj)
                                local okP, tx, tz, thx, thz = pcall(self.tractorPose, self)
                                self.rayHitInfo = string.format("rayon %s à %.1f m, parti de (%.1f, %.1f), %s en (%.1f, %.1f), tracteur (%.1f, %.1f) cap %.0f°",
                                    side < 0 and "droit" or (side > 0 and "gauche" or "milieu"), h, sx, sz, okN and tostring(nm) or "?", bx, bz,
                                    okP and tx or 0, okP and tz or 0, okP and math.deg(math.atan2(thx, thz)) or 0)
                            end
                        end
                    end
                end
            end
            px, pz = px + ux * L, pz + uz * L
            s0 = s0 + L
            ux, uz = ux * ct + uz * st, uz * ct - ux * st -- sens tourné vers la gauche du sens de marche
        end
    end
    if best ~= nil then
        hitK = GM.progLevelOf(best, label)
    end
    marks[GM.PROG_LEVELS + 1] = { px, pz, uz, -ux }
    -- au-delà des niveaux : un rayon droit dit seulement « objet plus loin » (pas encore un obstacle)
    if best == nil then
        local lx, lz = uz, -ux
        for _, side in ipairs(sides) do
            local sx, sz = px + lx * side, pz + lz * side
            local gy = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, sx, 0, sz)
            self.frontRayDist = nil
            raycastAll(sx, gy + GM.PROG_HEIGHTS[1], sz, ux, 0, uz, GM.PROG_LEN, "frontRayCb", self, 4294967295)
            if self.frontRayDist ~= nil and (best == nil or s0 + self.frontRayDist < best) then
                best, bx, bz = s0 + self.frontRayDist, self.frontRayX, self.frontRayZ
            end
        end
    end
    -- [FP-DEBUT Capteur-recul-vraie-largeur]
    local halfP, halfN = half, half -- largeur dessinée : à gauche et à droite du sens de marche
    if own and FPVehicleSense ~= nil and FPVehicleSense.backRun ~= nil then
        local okB, b = pcall(FPVehicleSense.backRun, self.vehicle, self, GM.PROG[label].bounds[GM.PROG_LEVELS], body)
        if okB and type(b) == "table" and (best == nil or b.run < best) then
            best, bx, bz = b.run, b.x, b.z
            hitK = GM.progLevelOf(best, label)
            self.rayHitInfo = string.format("%s à %s, bord à %.2f m de l'axe, %s en (%.1f, %.1f)", tostring(b.part), b.side > 0 and "gauche" or "droite", math.abs(b.e), tostring(b.what), bx, bz)
        elseif not okB and not self.backErr then
            self.backErr = true
            print(string.format("[FP-Plan] %s : capteur de recul : vraie largeur illisible (%s), rayons seuls",
                tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), tostring(b)))
        end
        if body == nil and GM.sensorDebug() then
            local okE, eL, eR = pcall(FPVehicleSense.rearEdges, self.vehicle)
            if okE and eL ~= nil then
                halfP, halfN = math.max(half, eR), math.max(half, eL) -- en recul la gauche du sens de marche est la droite de la machine
            end
        end
    end
    -- [FP-FIN Capteur-recul-vraie-largeur]
    if GM.sensorDebug() then
        local draw = (DebugUtil ~= nil and DebugUtil.drawDebugLine) or drawDebugLine
        if draw ~= nil then
            -- [FP-DEBUT Capteur-boite-vitesse] (5/12) boîte dessinée : longueur selon la vitesse (niveaux jusqu'au
            -- premier dont la vitesse permise atteint la vitesse du moment, + 1 niveau de marge), hauteur = celle des
            -- rayons (bas PROG_HEIGHTS[1], haut PROG_HEIGHTS[dernier]) ; dessin seulement, la mesure ne change pas
            local kmhNow = math.abs(self:speed())
            local nDraw = GM.PROG_LEVELS
            for k = 2, GM.PROG_LEVELS do
                local lim = GM.PROG[label].kmh[k]
                if lim ~= nil and lim >= kmhNow then
                    nDraw = math.min(GM.PROG_LEVELS, k + 1)
                    break
                end
            end
            local hLo, hHi = GM.PROG_HEIGHTS[1], GM.PROG_HEIGHTS[#GM.PROG_HEIGHTS]
            for k = 1, nDraw do
                local m, n = marks[k], marks[k + 1]
                local gm = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, m[1], 0, m[2])
                local gn = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, n[1], 0, n[2])
                local t = (k - 1) / (GM.PROG_LEVELS - 1)
                local r, g, b = t, 1 - t, 0
                if k == 1 then r, g, b = 1, 0, 0 end
                if hitK == k then r, g, b = 1, 1, 1 end
                for _, h in ipairs({ hLo, hHi }) do
                    local ym, yn = gm + h, gn + h
                    draw(n[1] - n[3] * halfN, yn, n[2] - n[4] * halfN, n[1] + n[3] * halfP, yn, n[2] + n[4] * halfP, r, g, b)
                    draw(m[1] - m[3] * halfN, ym, m[2] - m[4] * halfN, n[1] - n[3] * halfN, yn, n[2] - n[4] * halfN, r, g, b)
                    draw(m[1] + m[3] * halfP, ym, m[2] + m[4] * halfP, n[1] + n[3] * halfP, yn, n[2] + n[4] * halfP, r, g, b)
                end
                draw(n[1] - n[3] * halfN, gn + hLo, n[2] - n[4] * halfN, n[1] - n[3] * halfN, gn + hHi, n[2] - n[4] * halfN, r, g, b)
                draw(n[1] + n[3] * halfP, gn + hLo, n[2] + n[4] * halfP, n[1] + n[3] * halfP, gn + hHi, n[2] + n[4] * halfP, r, g, b)
            end
            -- [FP-FIN Capteur-boite-vitesse]
            local e = marks[nDraw + 1]
            if e ~= nil then -- [FP Capteurs-familles]
                GM.sensorLabel(self.vehicle, label, e[1], getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, e[1], 0, e[2]) + hHi + 0.3, e[2],
                    (label == "AR" and "Recul" or "Avant") .. (best ~= nil and string.format(" : %.1f m", best) or ""), "niveaux", best ~= nil)
            end
        end
        local now = g_time or 0
        self.levelLogAt = self.levelLogAt or {}
        if now - (self.levelLogAt[label] or -1e9) >= 1000 then
            self.levelLogAt[label] = now
            print(string.format("[FP-Capteur] %s : capteur %s (courbe %.3f/m) : %s", tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"),
                tostring(label), type(curv) == "number" and curv or 0, best ~= nil and string.format("objet à %.2f m, niveau %s (%s)", best, hitK ~= nil and tostring(hitK) or "au-delà du 7", tostring(self.rayHitInfo)) or "rien"))
        end
    end
    self.rayPlant = pBest and { d = pBest, x = pbx, z = pbz } or nil
    self.rayCache[label] = { t = now0, best = best, bx = bx, bz = bz, side = self.rayHitSide, plant = self.rayPlant }
    return best, bx, bz
end

-- avant de l'attelage (front m devant le point de conduite), sur la largeur du tracteur
function GM:frontRay(front)
    -- (3/12 18h00, capture 1.5.9.0 : traits partis de la roue avant, prétailleuse devant) départ du capteur = avant
    -- réel de l'attelage : avant du tracteur (fiche : longueur / 2 + décalage depuis son nœud racine), ou bout de
    -- l'outil porté devant s'il dépasse (comme la boîte des engins, frontBoxObstacle) ; front (ancien départ) si illisible
    local x, z, hx, hz = self:tractorPose()
    local fx, fz = self:bodyEnd(1)
    if fx == nil then
        fx, fz = x + hx * front, z + hz * front
    end
    local ox, oz = self:toolPose()
    local toolEnd = (ox - fx) * hx + (oz - fz) * hz + ((self.geo ~= nil and self.geo.toolLen) or 1) / 2
    -- [FP-DEBUT Capteur-depart-automoteur] (7/12, Varitron 470, 1.6.8.2 : boîtes du capteur dessinées 2 à 3 m devant
    -- l'arracheur ; journal : « outil suivi à -8.9 m » pour une fiche à -6.2 m) machine dont l'outil est elle-même
    -- (automotrice) : ses repères de travail sont devant son avant réel ; le départ reste l'avant de sa fiche.
    -- Outil attelé devant : comme avant (bout de l'outil s'il dépasse)
    local own = self.mainTool == nil or self.mainTool == self.vehicle
    if not own and (ox - x) * hx + (oz - z) * hz > 0 and toolEnd > 0 then
        fx, fz = fx + hx * toolEnd, fz + hz * toolEnd
    end
    if GM.sensorDebug() then
        local d0 = (fx - x) * hx + (fz - z) * hz
        if self.frontStartLog == nil or math.abs(self.frontStartLog - d0) > 0.2 then
            self.frontStartLog = d0
            print(string.format("[FP-Capteur] %s : départ du capteur AV à %.1f m devant le point de conduite (%s ; repères de l'outil à %.1f m, bout %.1f m)",
                tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), d0,
                own and "avant de la fiche, machine automotrice" or "avant de la fiche ou bout de l'outil attelé devant",
                (ox - x) * hx + (oz - z) * hz, (ox - x) * hx + (oz - z) * hz + ((self.geo ~= nil and self.geo.toolLen) or 1) / 2))
        end
    end
    -- [FP-FIN Capteur-depart-automoteur]
    -- [FP Capteur-roues-reelles] passage réel de l'avant : cercle autour du centre du virage (point du tracteur sur son
    -- axe arrière), rayon sqrt(R² + d²) pour l'avant à d m devant, départ tourné de atan(d / R) vers l'intérieur
    local k = self:steerCurvature()
    local dx0, dz0 = hx, hz
    if math.abs(k) > 1e-4 then
        local R = 1 / math.abs(k)
        local d = math.max(0, (fx - x) * hx + (fz - z) * hz)
        local t = math.atan(d / R) * (k > 0 and 1 or -1)
        local ct, st = math.cos(t), math.sin(t)
        dx0, dz0 = hx * ct + hz * st, hz * ct - hx * st -- même sens que levelRay (+ vers la gauche du sens de marche)
        k = (k > 0 and 1 or -1) / math.sqrt(R * R + d * d)
    end
    -- [FP Capteur-largeur-outil] largeur de ce qui est au bout avant (barre de coupe, outil porté devant)
    local half
    -- [FP Capteur-largeur-axe] (7/12, Varitron 470 : « décalage -0.69 m » puis « 0.68 m » d'un virage à l'autre,
    -- largeur 3.81 à 4.88 m pour un outil de 3 m) largeur et décalage mesurés en travers de l'AXE de la machine
    -- (hx, hz), pas en travers du rayon tourné par le braquage
    fx, fz, half = self:endWidth("AV", fx, fz, hx, hz, self:frontHalf()) -- [FP Capteurs-roues-avant]
    -- [FP Capteur-roues-folles] machine à roues folles : vrai chemin de son avant
    local wx, wz, wk = self:steerPath(fx, fz, 1)
    if wx ~= nil then
        dx0, dz0, k = wx, wz, wk
    end
    return self:levelRay(fx, fz, dx0, dz0, half, "AV", k)
end

-- bout avant (sens 1) ou arrière (sens -1) du tracteur d'après sa fiche (size.length, lengthOffset) ; nil si illisible
function GM:bodyEnd(sens)
    local v = self.vehicle
    local root = v ~= nil and rootNode(v) or nil
    local sz = v ~= nil and v.size or nil
    if root == nil or sz == nil or type(sz.length) ~= "number" or not entityExists(root) then
        return nil
    end
    local d = sz.length / 2 + sens * (sz.lengthOffset or 0)
    local x, _, z = localToWorld(root, 0, 0, sens * d)
    return x, z
end

-- capteurs en longueur ; en largeur, celle du tracteur (fiche du véhicule)
function GM:tractorHalf()
    local sz = self.vehicle ~= nil and self.vehicle.size or nil
    return ((sz ~= nil and tonumber(sz.width)) or 2.0) / 2
end

-- [FP-DEBUT Capteurs-roues-avant] (5/12) roues avant souvent moins larges que l'arrière : demi-largeur de l'avant =
-- roues qui braquent (bord extérieur : position + demi-largeur du pneu), lue une fois ; tractorHalf si illisible.
-- Sert au départ du capteur avant et des capteurs de côté de l'avant (3/4 avant, avant)
function GM:frontHalf()
    if self.frontHalfV ~= nil then
        return self.frontHalfV
    end
    local half
    local spec = self.vehicle ~= nil and self.vehicle.spec_wheels or nil
    if spec ~= nil and type(spec.wheels) == "table" and self.node ~= nil then
        for _, w in ipairs(spec.wheels) do
            local ph = w.physics
            if w.node ~= nil and ph ~= nil and ph.positionZ ~= nil and math.abs(ph.rotMax or 0) > 0.01 then
                local ok, x, y, z = pcall(localToWorld, w.node, ph.positionX or 0, ph.positionY or 0, ph.positionZ)
                if ok and x ~= nil then
                    local okL, lx = pcall(worldToLocal, self.node, x, y, z)
                    local wd = tonumber(ph.width) or tonumber(w.width) or 0
                    if okL and type(lx) == "number" then
                        local e = math.abs(lx) + wd / 2
                        if half == nil or e > half then half = e end
                    end
                end
            end
        end
    end
    local full = self:tractorHalf()
    if half == nil or half <= 0.3 or half > full then
        half = full
    end
    self.frontHalfV = half
    if GM.sensorDebug() then print(string.format("[FP-Capteur] %s : demi-largeur avant %.2f m (roues qui braquent), arrière %.2f m",
        tostring(self.vehicle ~= nil and self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), half, full)) end
    return half
end
-- [FP-FIN Capteurs-roues-avant]

-- arrière de l'attelage, vers l'arrière, sur la largeur du tracteur : bout de l'outil s'il est derrière, sinon
-- arrière du tracteur (outil porté devant : prétailleuse)
function GM:rearRay()
    local x, z, hx, hz = self:tractorPose()
    local ox, oz, ux, uz = self:toolPose()
    local back = ((self.geo ~= nil and self.geo.toolLen) or 2) / 2
    local rx, rz, dx, dz = ox - ux * back, oz - uz * back, -ux, -uz
    if (ox - x) * hx + (oz - z) * hz > 0 then
        -- [FP Capteur-recul-articulee] rayons et corps depuis la partie arrière, là où elle est, sur son chemin
        local body = self:rearBody()
        if body ~= nil then
            local ax, az, ak = self:steerPath(body.ex, body.ez, -1, body)
            if ax ~= nil then
                return self:levelRay(body.ex, body.ez, ax, az, body.half, "AR", ak, true, body)
            end
        end
        local bx, bz = self:bodyEnd(-1)
        if bx ~= nil then
            rx, rz, dx, dz = bx, bz, -hx, -hz
        end
    end
    -- en marche arrière le centre du virage reste du même côté du véhicule : courbe inversée dans le sens de marche
    -- [FP Capteur-largeur-outil] largeur de ce qui est au bout arrière (outil derrière, en recul)
    local half
    rx, rz, half = self:endWidth("AR", rx, rz, dx, dz, self:tractorHalf())
    -- [FP Capteur-roues-folles] machine à roues folles : vrai chemin de son arrière (en recul : même chemin, à l'envers)
    local wx, wz, wk = self:steerPath(rx, rz, -1)
    if wx ~= nil then
        return self:levelRay(rx, rz, wx, wz, half, "AR", wk, self.opts == nil or self.opts.vineRows == nil) -- [FP Capteur-recul-vraie-largeur]
    end
    return self:levelRay(rx, rz, dx, dz, half, "AR", -self:steerCurvature())
end

-- [FP-DEBUT Capteur-largeur-outil]
-- Largeur des capteurs avant et arrière au travail du champ : celle de ce qui est au bout de l'attelage (barre de
-- coupe d'une moissonneuse, outil porté devant, outil derrière en recul), dans son état du moment (déplié : largeur
-- de travail ; replié : largeur de transport), jamais moins que la largeur du tracteur (base).
-- Inchangé : vigne (largeur des roues) ; rampes des pulvérisateurs / épandeurs repliables (capteurs de contact des
-- bras) ; attelage sans outil plus large que le tracteur à ce bout.
GM.END_W_MS = 1000           -- ms : largeur relue (dépliage, repli)
GM.END_RAY_STEP = 1.0        -- m : écart entre deux rayons au plus, tant que END_RAY_MAX suffit
GM.END_RAY_MAX = 15          -- rayons en travers au plus (petits PC)
GM.END_HALF_MAX = 20         -- m : garde-fou
GM.END_FOLDED_W = 2.4        -- m : largeur de transport d'un outil replié, au plus (comme le calcul de route)

-- outil replié (plus qu'à moitié) ; faux si illisible ou sans repli
function GM.endFolded(u)
    if ADPathCalculator ~= nil and ADPathCalculator.isToolFolded ~= nil then
        local ok, f = pcall(ADPathCalculator.isToolFolded, u)
        return ok and f == true
    end
    return false
end

-- rampe gérée par les capteurs de contact des bras : outil qui pulvérise / épand et qui se replie
function GM.endIsBoom(u)
    local f = u ~= nil and u.spec_foldable or nil
    return u ~= nil and u.spec_sprayer ~= nil and f ~= nil and type(f.foldingParts) == "table" and #f.foldingParts > 0
end

-- points du bord gauche et droit d'une unité de l'attelage (liste de { x, z }) et son milieu ; nil si illisible
function GM:endUnitPoints(u)
    local root = rootNode(u)
    if root == nil or not entityExists(root) then
        return nil
    end
    local pts = {}
    local folded = GM.endFolded(u)
    local foldable = u.spec_foldable ~= nil and type(u.spec_foldable.foldingParts) == "table" and #u.spec_foldable.foldingParts > 0
    local l, r
    if not folded and u.getAIMarkers ~= nil then
        l, r = safe(u.getAIMarkers, u)
    end
    if l ~= nil and r ~= nil and entityExists(l) and entityExists(r) then
        local lx, _, lz = getWorldTranslation(l)
        local rx, _, rz = getWorldTranslation(r)
        pts[#pts + 1] = { lx, lz }
        pts[#pts + 1] = { rx, rz }
    end
    -- fiche de l'unité : repliée = largeur de transport ; sans repli = sa taille ; dépliée sans repères = sa taille
    local w = u.size ~= nil and tonumber(u.size.width) or nil
    if w ~= nil and u ~= self.vehicle and (folded or not foldable or #pts == 0) then
        if folded then
            w = math.min(w, GM.END_FOLDED_W)
        end
        local off = tonumber(u.size.widthOffset) or 0
        for _, sx in ipairs({ -1, 1 }) do
            local x, _, z = localToWorld(root, off + sx * w / 2, 0, 0)
            pts[#pts + 1] = { x, z }
        end
    end
    if #pts == 0 then
        return nil
    end
    local cx, cz = 0, 0
    for _, p in ipairs(pts) do
        cx, cz = cx + p[1], cz + p[2]
    end
    return pts, cx / #pts, cz / #pts, folded
end

-- départ (x, z) et demi-largeur du capteur label (« AV » / « AR ») parti de (fx, fz) dans le sens (dx, dz), base =
-- demi-largeur du tracteur. Les unités de l'attelage du côté du capteur élargissent à gauche et à droite du rayon ;
-- le départ est recentré sur l'ensemble (outil déporté). Mesure gardée END_W_MS.
function GM:endWidth(label, fx, fz, dx, dz, base)
    if self.opts ~= nil and self.opts.vineRows ~= nil then
        return fx, fz, base -- vigne : monde à part, largeur des roues
    end
    local now = g_time or 0
    self.endW = self.endW or {}
    local c = self.endW[label]
    if c == nil or now - c.t >= GM.END_W_MS or c.base ~= base then
        local left, right = base, base -- m à gauche / à droite du sens du rayon
        local names = {}
        local ok, err = pcall(function()
            local x, z, hx, hz = self:tractorPose()
            local sens = label == "AV" and 1 or -1
            local lx, lz = dz, -dx -- gauche du sens du rayon (comme levelRay)
            local units = self.vehicle.getChildVehicles ~= nil and safe(self.vehicle.getChildVehicles, self.vehicle) or nil
            if type(units) ~= "table" then
                units = { self.vehicle }
            end
            for _, u in pairs(units) do
                if type(u) == "table" and not GM.endIsBoom(u) then
                    local pts, cx, cz, folded = self:endUnitPoints(u)
                    if pts ~= nil and ((cx - x) * hx + (cz - z) * hz) * sens > 0 then
                        local wide = false
                        for _, p in ipairs(pts) do
                            local e = (p[1] - fx) * lx + (p[2] - fz) * lz
                            if e > left then left, wide = e, true end
                            if -e > right then right, wide = -e, true end
                        end
                        if wide then
                            names[#names + 1] = string.format("%s%s", tostring(u.getName ~= nil and safe(u.getName, u) or "?"), folded and " (replié)" or "")
                        end
                    end
                end
            end
        end)
        left, right = math.min(left, GM.END_HALF_MAX), math.min(right, GM.END_HALF_MAX)
        local half, shift = (left + right) / 2, (left - right) / 2
        local sides
        if half > base + 0.05 then
            -- nombre pair d'intervalles : un rayon au milieu, comme avant
            local n = math.ceil(2 * half / GM.END_RAY_STEP / 2) * 2
            n = math.max(2, math.min(n, GM.END_RAY_MAX - 1))
            sides = { half = half }
            for i = 0, n do
                sides[#sides + 1] = -half + 2 * half * i / n
            end
        else
            half, shift = base, 0
        end
        local old = c
        c = { t = now, base = base, half = half, shift = shift, sides = sides }
        self.endW[label] = c
        if not ok or old == nil or math.abs(old.half - half) > 0.1 or math.abs(old.shift - shift) > 0.1 then
            if not ok then
                print(string.format("[FP-Plan] %s : capteur %s : largeur de l'outil illisible (%s), largeur du tracteur gardée",
                    tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), label, tostring(err)))
            elseif sides ~= nil or old ~= nil then
                print(string.format("[FP-Plan] %s : capteur %s : largeur %.2f m (tracteur %.2f m), %d rayons, décalage %.2f m%s",
                    tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), label, half * 2, base * 2,
                    sides ~= nil and #sides or 3, shift, #names > 0 and (" : " .. table.concat(names, ", ")) or " : pas d'outil plus large à ce bout"))
            end
        end
    end
    self.raySides = self.raySides or {}
    self.raySides[label] = c.sides
    if c.shift ~= 0 then
        fx, fz = fx + dz * c.shift, fz - dx * c.shift
    end
    return fx, fz, c.half
end
-- [FP-FIN Capteur-largeur-outil]
fpp.vehiclePos, fpp.footprint = vehiclePos, footprint -- [morceau]
