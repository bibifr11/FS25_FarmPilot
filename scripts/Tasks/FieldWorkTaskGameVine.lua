-- [morceau] Vine : capteurs et dévers dans la vigne. Suite de FieldWorkTaskGame.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskGame -- [morceau]
local GM, safe, rootNode = fpp.GM, fpp.safe, fpp.rootNode -- [morceau]

-- (01/12, parcelle 249 : marqueur posé de l'autre côté du chemin, tracteur arrivé à 6 m de la vigne, « aucun chemin
-- vers le point de départ » 8 fois, même en cases de 0,5 m : seules les cases à 3 m du départ étaient permises)
-- vigne (pas de champ du jeu) : le tracteur rejoint la vigne par l'herbe ou le chemin, dans une ellipse entre lui et le
-- point visé (somme des distances au plus CORRIDOR_K x leur écart + CORRIDOR_EXTRA m, jamais plus de CORRIDOR_MAX m
-- d'écart), jamais sur un rang ; obstacles et cultures restent refusés par le chercheur de chemin ; nil hors vigne
GM.CORRIDOR_K = 1.2
GM.CORRIDOR_EXTRA = 12
GM.CORRIDOR_MAX = 80
function GM.vineCorridor(io, sx, sz, ax, az)
    if io == nil or io.opts == nil or io.opts.vineRows == nil or sx == nil or ax == nil then
        return nil
    end
    local d = math.sqrt((ax - sx) ^ 2 + (az - sz) ^ 2)
    if d > GM.CORRIDOR_MAX then
        return nil
    end
    local lim = d * GM.CORRIDOR_K + GM.CORRIDOR_EXTRA
    return function(x, z)
        if math.sqrt((x - sx) ^ 2 + (z - sz) ^ 2) + math.sqrt((x - ax) ^ 2 + (z - az) ^ 2) > lim then
            return false
        end
        return safe(io.opts.vineRows, x, z) ~= true
    end
end

-- [FP-DEBUT Vigne-devers 1.5.8.5]
-- capteur de dévers du tracteur : un outil porté en hauteur penche avec le tracteur ; renvoie le déplacement de côté
-- de l'outil dû au dévers (m, + vers la gauche du tracteur), l'inclinaison (degrés, + = penché à gauche) et la
-- hauteur de l'outil prise (m) ; nil sans outil lisible
function GM:vineSlopeShift()
    local t = self.mainTool
    local tr = self.node
    local root = t ~= nil and rootNode(t) or nil
    if tr == nil or root == nil or not entityExists(root) then
        return nil
    end
    -- hauteur de l'outil au-dessus du sol (pivot du dévers : les roues au sol)
    local wx, wy, wz = getWorldTranslation(root)
    local ground = wy
    if g_currentMission ~= nil and g_currentMission.terrainRootNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, wx, 0, wz) or wy
    end
    local h = math.max(0, wy - ground) + GM.VINE_SLOPE_TOOL_UP
    local ux, _, uz = localDirectionToWorld(tr, 0, 1, 0)
    local lx, _, lz = localDirectionToWorld(tr, 1, 0, 0) -- gauche du tracteur (x local + = gauche dans le jeu)
    -- part du haut du tracteur qui part sur le côté gauche (tracteur penché à gauche = dévers bas à gauche)
    local side = ux * lx + uz * lz
    return h * side, math.deg(math.asin(math.max(-1, math.min(1, side)))), h
end
GM.VINE_SLOPE_TOOL_UP = 0.5  -- m : partie travaillante de l'outil au-dessus de son nœud racine

-- capteurs de rang : rayons à plat (sol du jeu) à la hauteur de travail de l'outil, seuls les pieds de vigne comptent
-- (FPPlanBorder.isPlant) ; renvoie la distance du pied le plus proche (m) ou nil
GM.VINE_RAY_LEN = 3.5        -- m : portée des capteurs de rang
GM.VINE_RAY_SPREAD = { -1.0, 0.0, 1.0 } -- m : rayons le long du tracteur / de l'outil (un pied tous les ~1 m)
function GM:vineRayCb(hitObjectId, x, y, z, distance)
    if hitObjectId ~= nil and hitObjectId ~= 0 and distance ~= nil and (self.vineRayDist == nil or distance < self.vineRayDist)
        and FPPlanBorder ~= nil and FPPlanBorder.isPlant ~= nil and FPPlanBorder.isPlant(hitObjectId) then
        self.vineRayDist = distance
    end
    return true
end

function GM:vineRay(x, y, z, hx, hz, dx, dz)
    if raycastAll == nil then
        return nil
    end
    local best
    for _, a in ipairs(GM.VINE_RAY_SPREAD) do
        self.vineRayDist = nil
        raycastAll(x + hx * a, y, z + hz * a, dx, 0, dz, GM.VINE_RAY_LEN, "vineRayCb", self, 4294967295)
        if GM.sensorDebug() then -- [FP Box-capteurs] capteurs de vigne dessinés : violet rien vu, rouge jusqu'au rang vu
            local draw = (DebugUtil ~= nil and DebugUtil.drawDebugLine) or drawDebugLine
            local l = self.vineRayDist or GM.VINE_RAY_LEN
            local hit = self.vineRayDist ~= nil
            if draw ~= nil then
                local r, g, b = GM.sensorColor("cotes", hit) -- [FP Capteurs-familles]
                pcall(draw, x + hx * a, y, z + hz * a, x + hx * a + dx * l, y, z + hz * a + dz * l, r, g, b)
            end
        end
        if self.vineRayDist ~= nil and (best == nil or self.vineRayDist < best) then
            best = self.vineRayDist
        end
    end
    return best
end

-- capteurs des deux côtés du tracteur (au milieu) et du côté de l'outil (depuis l'outil, là où il est vraiment) ;
-- side = 1 outil à gauche, -1 à droite ; renvoie gauche, droite, outil (m, nil = rien vu)
function GM:vineSensors(side)
    local t = self.mainTool
    local root = t ~= nil and rootNode(t) or nil
    if root == nil or not entityExists(root) then
        return nil
    end
    local x, z, hx, hz = self:tractorPose()
    local lx, lz = hz, -hx -- gauche à plat (FieldWorkTaskFollow : F.left)
    local wx, wy, wz = getWorldTranslation(root)
    local ground = wy
    if g_currentMission ~= nil and g_currentMission.terrainRootNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, wx, 0, wz) or wy
    end
    local h = math.max(wy - ground, 0) + GM.VINE_SLOPE_TOOL_UP
    local gy = ground
    if g_currentMission ~= nil and g_currentMission.terrainRootNode ~= nil and getTerrainHeightAtWorldPos ~= nil then
        gy = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z) or ground
    end
    local dL = self:vineRay(x, gy + h, z, hx, hz, lx, lz)
    local dR = self:vineRay(x, gy + h, z, hx, hz, -lx, -lz)
    local dT = self:vineRay(wx, ground + h, wz, hx, hz, lx * side, lz * side)
    return dL, dR, dT
end
-- [FP-FIN Vigne-devers 1.5.8.5]

