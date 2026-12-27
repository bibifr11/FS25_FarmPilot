-- [morceau] Side : obstacle sur les côtés. Suite de FieldWorkTaskGame.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskGame -- [morceau]
local GM, safe = fpp.GM, fpp.safe -- [morceau]


-- [FP-DEBUT Capteurs-cotes]
-- (3/12 21h25) deuxième série de capteurs, à gauche et à droite du tracteur :
-- - obstacle : mêmes niveaux que l'avant et l'arrière, mais de 0,05 à 0,75 m ; freinage toujours, en ligne droite aussi ;
-- - positionnement : distance à l'objet le plus proche de chaque côté (jusqu'à SIDE_LEN), depuis le 3/4 avant, l'avant,
--   le milieu, l'arrière et le 3/4 arrière du flanc : il sait où il est par rapport à l'obstacle ; coins (3/4) en
--   rayon à 45° vers l'avant / l'arrière.
-- Comptent : tout objet fixe, les pieds de vigne et les autres engins ; pas le sol ni son propre attelage. Dans l'axe
-- d'un couloir de vigne, les pieds de vigne sont mesurés mais ne freinent pas.
GM.PROG.G = { bounds = { 0.05, 0.1, 0.2, 0.3, 0.4, 0.5, 0.75 }, kmh = { nil, 1, 2, 3, 4, 5, 6 } }
GM.PROG.D = { bounds = { 0.05, 0.1, 0.2, 0.3, 0.4, 0.5, 0.75 }, kmh = { nil, 1, 2, 3, 4, 5, 6 } }
GM.SIDE_LEN = 5.0            -- m : portée des rayons de côté (positionnement)
GM.SIDE_END_LOW = 0.1        -- m : rayon bas des côtés, hauteur au-dessus du sol au bout (Capteurs-cotes-sol)
GM.SIDE_INSET = 0.3          -- m : points avant et arrière du flanc, en retrait des bouts du tracteur
GM.SIDE_POINTS = { "3/4 avant", "avant", "milieu", "arrière", "3/4 arrière" }

function GM:sideRayCb(hitObjectId, x, y, z, distance)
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
        local v = self.vehicle
        local myRoot = v.getRootVehicle ~= nil and safe(v.getRootVehicle, v) or v
        local root = safe(o.getRootVehicle, o) or o
        if o == v or root == myRoot then
            return true -- son propre attelage
        end
    end
    if self.sideRayDist == nil or distance < self.sideRayDist then
        self.sideRayDist, self.sideRayX, self.sideRayZ = distance, x, z
        self.sideRayObj = hitObjectId -- [FP Capteurs-cotes-sol] nom dans la trace des côtés
    end
    -- objet le plus proche hors pieds de vigne (freinage dans un couloir de vigne)
    if (self.sideRayDistNP == nil or distance < self.sideRayDistNP)
        and not (FPPlanBorder ~= nil and FPPlanBorder.isPlant ~= nil and FPPlanBorder.isPlant(hitObjectId, o)) then
        self.sideRayDistNP, self.sideRayXNP, self.sideRayZNP = distance, x, z
    end
    return true
end

-- side = 1 gauche, -1 droite : distance (m) de l'objet le plus proche sur ce flanc, son point, et la distance depuis
-- chaque point du flanc (3/4 avant, avant, milieu, arrière, 3/4 arrière ; nil = rien sur SIDE_LEN m). Relu au plus toutes les
-- PROG_RAY_MS (sauf débogage : dessin à chaque image)
function GM:sideRays(side)
    if raycastAll == nil or getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return nil
    end
    local label = side == 1 and "G" or "D"
    local now = g_time or 0
    self.sideCache = self.sideCache or {}
    local c = self.sideCache[label]
    if c ~= nil and now - c.t < GM.PROG_RAY_MS and not GM.sensorDebug() then
        return c.best, c.bx, c.bz, c.list, c.np
    end
    local x, z, hx, hz = self:tractorPose()
    local lx, lz = hz * side, -hx * side -- gauche à plat : (hz, -hx)
    local fx, fz = self:bodyEnd(1)
    local rx, rz = self:bodyEnd(-1)
    if fx == nil or rx == nil then
        fx, fz, rx, rz = x + hx * 1.5, z + hz * 1.5, x - hx * 1.5, z - hz * 1.5
    end
    -- coins (3/4 avant et 3/4 arrière : rayon à 45° vers l'avant / l'arrière), flanc (avant, milieu, arrière : rayon
    -- droit vers le côté)
    local q = math.sqrt(0.5)
    local pts = {
        { fx, fz, (lx + hx) * q, (lz + hz) * q },
        { fx - hx * GM.SIDE_INSET, fz - hz * GM.SIDE_INSET, lx, lz },
        { (fx + rx) / 2, (fz + rz) / 2, lx, lz },
        { rx + hx * GM.SIDE_INSET, rz + hz * GM.SIDE_INSET, lx, lz },
        { rx, rz, (lx - hx) * q, (lz - hz) * q },
    }
    local half = self:tractorHalf()
    local len = GM.SIDE_LEN
    local best, bx, bz
    local np -- objet le plus proche hors pieds de vigne : { d, x, z }
    local list = {}
    local pos = {} -- [FP Capteurs-cotes-courbe] point touché de chaque rayon
    -- [FP-DEBUT Capteurs-cotes-sol] (5/12, vigne 249 : muret à 2-3 m à droite, « droite … rien », traits verts à
    -- travers le muret) rayons plus à plat depuis le départ (sol plus bas côté obstacle = rayon au-dessus de lui) : le
    -- bas part à 0,4 m et finit à SIDE_END_LOW au-dessus du sol au bout (il balaie jusqu'au sol), le haut garde sa
    -- hauteur au-dessus du sol aux deux bouts. Distance rendue à plat. Trace privée : objet touché et hauteur, ou sol
    -- au bout par rapport au départ
    local info = GM.sensorDebug() and {} or nil
    -- [FP-FIN Capteurs-cotes-sol]
    local draw = GM.sensorDebug() and ((DebugUtil ~= nil and DebugUtil.drawDebugLine) or drawDebugLine) or nil
    for i, p in ipairs(pts) do
        local hp = i <= 2 and self:frontHalf() or half -- [FP Capteurs-roues-avant] 3/4 avant et avant : largeur de l'avant
        local sx, sz = p[1] + lx * hp, p[2] + lz * hp
        local gy = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, sx, 0, sz)
        local di
        local ex, ez = sx + p[3] * len, sz + p[4] * len
        local okE, ey = pcall(getTerrainHeightAtWorldPos, g_currentMission.terrainRootNode, ex, 0, ez)
        ey = okE and type(ey) == "number" and ey or gy
        local dy, nrm
        for hi, h in ipairs(GM.PROG_HEIGHTS) do
            dy = (ey + (hi == 1 and GM.SIDE_END_LOW or h) - gy - h) / len
            nrm = math.sqrt(1 + dy * dy)
            self.sideRayDist, self.sideRayDistNP = nil, nil
            raycastAll(sx, gy + h, sz, p[3] / nrm, dy / nrm, p[4] / nrm, len * nrm, "sideRayCb", self, 4294967295)
            if self.sideRayDist ~= nil then self.sideRayDist = self.sideRayDist / nrm end
            if self.sideRayDistNP ~= nil then self.sideRayDistNP = self.sideRayDistNP / nrm end
            if self.sideRayDistNP ~= nil and (np == nil or self.sideRayDistNP < np.d) then
                np = { d = self.sideRayDistNP, x = self.sideRayXNP, z = self.sideRayZNP }
            end
            if self.sideRayDist ~= nil and (di == nil or self.sideRayDist < di) then
                di = self.sideRayDist
                pos[i] = { self.sideRayX, self.sideRayZ }
                if info ~= nil then
                    local okN, nm = pcall(getName, self.sideRayObj)
                    info[i] = string.format("%s à %.1f m", okN and tostring(nm) or "?", h)
                end
                if best == nil or di < best then
                    best, bx, bz = di, self.sideRayX, self.sideRayZ
                end
            end
        end
        list[i] = di
        if info ~= nil and di == nil then
            info[i] = string.format("sol au bout %+.2f m", ey - gy)
        end
        if draw ~= nil then
            local l = di or len
            local r, g, b = GM.sensorColor("cotes") -- [FP Capteurs-familles]
            if di ~= nil then
                local k = GM.progLevelOf(di, label)
                local t = math.min(1, (k - 1) / GM.PROG_LEVELS) -- rouge près, couleur des côtés au-delà des niveaux
                r, g, b = 1 - t + t * r, t * g, t * b
            end
            if i == 3 then
                GM.sensorLabel(self.vehicle, "cote" .. label, sx + p[3] * l, gy + GM.PROG_HEIGHTS[1] + 0.3, sz + p[4] * l,
                    (side == 1 and "Côté gauche et sol" or "Côté droit et sol") .. (di ~= nil and string.format(" : %.1f m", di) or ""), "cotes")
            end
            local dyL = (ey + GM.SIDE_END_LOW - gy - GM.PROG_HEIGHTS[1]) / len
            pcall(draw, sx, gy + GM.PROG_HEIGHTS[1], sz, sx + p[3] * l, gy + GM.PROG_HEIGHTS[1] + dyL * l, sz + p[4] * l, r, g, b)
        end
    end
    self.sideCache[label] = { t = now, best = best, bx = bx, bz = bz, list = list, np = np, pos = pos, info = info }
    return best, bx, bz, list, np
end

-- positionnement : distances à gauche et à droite (m, nil = rien) et le détail par point du flanc
function GM:sideDistances()
    local dL, _, _, listL = self:sideRays(1)
    local dR, _, _, listR = self:sideRays(-1)
    return dL, dR, listL, listR
end

-- capteurs des flancs : objet dans les niveaux = arrêt (niveau 1) ou vitesse plafonnée, en ligne droite aussi
-- [FP-DEBUT Capteurs-cotes-courbe] (4/12 21h15, vigne 249, entrée de rang braquée à gauche : poteau à droite contre
-- l'avant droit, « capteur progressif D : 0.00 m, arrêt », alors que l'avant s'en écartait) en virage, le flanc qui
-- s'écarte (à droite quand le tracteur tourne à gauche, et l'inverse ; en recul le sens de rotation s'inverse) ne
-- compte que par ses points arrière (3/4 arrière, arrière : la queue du tracteur balaie vers l'extérieur) ; ligne
-- droite : tout compte, comme avant
GM.SIDE_TURN_CURV = 0.02 -- 1/m : en dessous, ligne droite
function GM:sideAway(reverse)
    local ok, k = pcall(self.steerCurvature, self)
    if not ok or type(k) ~= "number" or math.abs(k) < GM.SIDE_TURN_CURV then
        return nil
    end
    local yawLeft = (k > 0) == (reverse ~= true)
    return yawLeft and "D" or "G"
end
-- [FP-FIN Capteurs-cotes-courbe]

-- trace des côtés (capteurs dessinés), une fois par seconde [FP Capteurs-toujours-affiches]
function GM:sideLog(listL, listR)
    if GM.sensorDebug() then
        local now = g_time or 0
        if self.sideLogAt == nil or now - self.sideLogAt >= 1000 then
            self.sideLogAt = now
            local inf -- [FP Capteurs-cotes-sol]
            local function fmt(list)
                local t = {}
                for i, n in ipairs(GM.SIDE_POINTS) do
                    t[#t + 1] = string.format("%s %s", n, list ~= nil and list[i] ~= nil and string.format("%.2f m", list[i]) or "rien")
                    if inf ~= nil and inf[i] ~= nil then t[#t] = t[#t] .. " (" .. inf[i] .. ")" end
                end
                return table.concat(t, ", ")
            end
            local cG, cD = self.sideCache ~= nil and self.sideCache.G or nil, self.sideCache ~= nil and self.sideCache.D or nil
            inf = cG ~= nil and cG.info or nil
            local sG = fmt(listL)
            inf = cD ~= nil and cD.info or nil
            print(string.format("[FP-Capteur] %s : côtés : gauche %s ; droite %s",
                tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), sG, fmt(listR)))
        end
    end
end

function GM:sideObstacle(reverse)
    local dL, dR, listL, listR = self:sideDistances()
    self:sideLog(listL, listR)
    -- (vérification 3/12 : prétaille, rang à 1,30 m du centre = flanc à moins de 0,75 m ; couloir étroit sous 0,05 m)
    -- tracteur dans l'axe d'un couloir de vigne : les pieds de vigne ne freinent pas (rangs tenus par le tracé, comme
    -- à l'avant), ils restent mesurés ; tout autre objet freine
    local inVineLane = false
    local vr = self.opts ~= nil and self.opts.vineRows or nil
    if vr ~= nil and FPPlanVines ~= nil and FPPlanVines.inLane ~= nil then
        local tx, tz, thx, thz = self:tractorPose()
        local okL, inside = pcall(FPPlanVines.inLane, vr, tx, tz, thx, thz)
        inVineLane = okL and inside == true
    end
    local stop
    local away = not inVineLane and self:sideAway(reverse) or nil
    for _, s in ipairs({ { 1, "G", dL }, { -1, "D", dR } }) do
        local c = self.sideCache ~= nil and self.sideCache[s[2]] or nil
        local d, px, pz = s[3], c ~= nil and c.bx or 0, c ~= nil and c.bz or 0
        if away == s[2] and c ~= nil and c.list ~= nil then
            -- flanc qui s'écarte : points arrière seulement
            d = nil
            for i = 4, 5 do
                local di = c.list[i]
                if di ~= nil and (d == nil or di < d) then
                    d = di
                    local q = c.pos ~= nil and c.pos[i] or nil
                    px, pz = q ~= nil and q[1] or px, q ~= nil and q[2] or pz
                end
            end
            if d == nil and s[3] ~= nil and s[3] < GM.PROG[s[2]].bounds[GM.PROG_LEVELS]
                and (GM.sensorDebug() or (ADTraces ~= nil and ADTraces.isOn ~= nil and safe(ADTraces.isOn) == true)) then
                local now = g_time or 0
                if self.sideAwayLogAt == nil or now - self.sideAwayLogAt >= 2000 then
                    self.sideAwayLogAt = now
                    print(string.format("[FP-Plan] %s : capteur %s : objet à %.2f m sur l'avant du flanc, ignoré (virage, ce flanc s'en écarte)",
                        tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), s[2], s[3]))
                end
            end
        elseif inVineLane then
            local np = c ~= nil and c.np or nil
            d, px, pz = np ~= nil and np.d or nil, np ~= nil and np.x or 0, np ~= nil and np.z or 0
        end
        if d ~= nil and d < GM.PROG[s[2]].bounds[GM.PROG_LEVELS] then
            local o = self:progressLevel(d, px, pz, s[2])
            stop = stop or o
        elseif self.progLevel ~= nil then
            self.progLevel[s[2]] = nil
        end
    end
    return stop
end
-- [FP-FIN Capteurs-cotes]
