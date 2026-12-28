-- [morceau] Pose : position, taille et vitesse de l'ensemble. Suite de FieldWorkTaskGame.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskGame -- [morceau]
local GM, F, TT, safe = fpp.GM, fpp.F, fpp.TT, fpp.safe -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Géométrie
-- ------------------------------------------------------------------------------------------------------------
-- empattement : roues directrices (rotMax) contre roues fixes, dans le repère du point de conduite
function GM:wheelBase()
-- [FP-DEBUT Coupe-articulee 1.4.3.4]
    -- (29/11, Oxbo MKB-4TR : « la coupe à l'avant ne suit pas la ligne ») récolteuse articulée sur chenilles :
    -- aucune roue directrice lisible, l'empattement tombait à 2,8 m ; le braquage demandé était trop faible pour
    -- tenir la ligne avec la coupe. Empattement = écart entre la partie avant et la partie arrière. Récolteuses
    -- articulées seulement (tracteurs articulés, chargeuses : inchangés)
    local span = self:articulatedSpan()
    if span ~= nil then
        return span
    end
-- [FP-FIN Coupe-articulee 1.4.3.4]
    local spec = self.vehicle.spec_wheels
    if spec == nil or type(spec.wheels) ~= "table" then
        return GM.WHEELBASE
    end
    local sf, nf, sr, nr = 0, 0, 0, 0
    for _, w in ipairs(spec.wheels) do
        local ph = w.physics
        if w.node ~= nil and ph ~= nil and ph.positionZ ~= nil then
            local ok, x, y, z = FarmPilotCall(localToWorld, w.node, ph.positionX or 0, ph.positionY or 0, ph.positionZ)
            if ok and x ~= nil then
                local _, _, lz = worldToLocal(self.node, x, y, z)
                if math.abs(ph.rotMax or 0) > 0.01 then
                    sf, nf = sf + lz, nf + 1
                else
                    sr, nr = sr + lz, nr + 1
                end
            end
        end
    end
    if nf > 0 and nr > 0 then
        local wb = sf / nf - sr / nr
        if wb > 1 and wb < 8 then
            return wb
        end
    end
    return GM.WHEELBASE
end

-- [FP-DEBUT Coupe-articulee 1.4.3.4]
-- récolteuse articulée : écart (m) entre la partie la plus en avant et la plus en arrière, sinon nil
function GM:articulatedSpan()
    local v = self.vehicle
    local aa = v ~= nil and v.spec_articulatedAxis or nil
    if v == nil or v.spec_combine == nil or aa == nil or aa.componentJoint == nil or type(v.components) ~= "table" or #v.components < 2 then
        return nil
    end
    if self.fpSpan ~= nil then
        return self.fpSpan > 0 and self.fpSpan or nil
    end
    local _, _, hx, hz = self:tractorPose()
    local x0, _, z0 = getWorldTranslation(self.node)
    local lo, hi = 0, 0
    for _, c in ipairs(v.components) do
        if c.node ~= nil and entityExists(c.node) then
            local x, _, z = getWorldTranslation(c.node)
            local d = (x - x0) * hx + (z - z0) * hz
            lo, hi = math.min(lo, d), math.max(hi, d)
        end
    end
    local span = hi - lo
    if span < 1.5 or span > 15 then
        self.fpSpan = -1
        return nil
    end
    self.fpSpan = span
    print(string.format("[FP-Plan] %s : récolteuse articulée, empattement pris entre ses deux parties : %.1f m", tostring(v.getName ~= nil and safe(v.getName, v) or "?"), span))
    return span
end
-- [FP-FIN Coupe-articulee 1.4.3.4]

function GM:maxSteer()
-- [FP-DEBUT Coupe-articulee 1.4.3.4]
    -- récolteuse articulée : braquage maxi = celui de l'articulation
    local aa = self.vehicle.spec_articulatedAxis
    if self:articulatedSpan() ~= nil and aa ~= nil and type(aa.rotMax) == "number" and aa.rotMax > 0.05 and aa.rotMax < 1.5 then
        return aa.rotMax
    end
-- [FP-FIN Coupe-articulee 1.4.3.4]
    local r = self.vehicle.maxRotation
    if type(r) ~= "number" or r <= 0 then
        return math.rad(40)
    end
    if r > 2 * math.pi then
        return math.rad(r)
    end
    return r
end

function GM:geometry(profile)
    if profile == nil and FPToolProfile ~= nil then
        profile = safe(FPToolProfile.read, self.vehicle)
    end
    local g = F.geometry(profile, self:wheelBase(), self:maxSteer())
    if profile == nil then
        g.isPlough = TT.isPlough(self.tools)
    end
    g.isPlough = g.isPlough or TT.isPlough(self.tools)
    local v = self.vehicle
    g.front = (v.size ~= nil and v.size.length ~= nil and v.size.length / 2 + (v.size.lengthOffset or 0)) or GM.FRONT
    -- [FP Vigne-attelage-60] vigne : angle d'attelage voulu en avant jusqu'au plafond des demi-tours prévus
    if self.opts ~= nil and self.opts.vineRows ~= nil and F.HITCH_FWD_MAX_VINE ~= nil then
        g.hitchFwdMax = F.HITCH_FWD_MAX_VINE
    end
    self.geo = g
    if profile ~= nil and profile.followObject ~= nil then self:followCombined(profile) end -- (17/11) faucheuses combinées (FieldPlanGrass.lua)

    return g
end

-- outils combinés (faucheuse avant + arrière) : outil suivi = le plus en arrière, point recalé sur le milieu de
-- l'ensemble (fiche de l'outil : followObject, followShiftX)
function GM:followCombined(profile)
    for _, t in ipairs(self.tools) do
        if t == profile.followObject then
            self.mainTool = t
            self.followShiftX = tonumber(profile.followShiftX) or 0
            return
        end
    end
end

function GM:tractorPose()
    local x, _, z = getWorldTranslation(self.node)
    local dx, _, dz = localDirectionToWorld(self.node, 0, 0, 1)
    dx, dz = F.norm(dx, dz)
    return x, z, dx, dz
end

-- [FP-DEBUT Recul-articule 1.4.3.1]
-- (29/11, Oxbo MKB-4TR : « les véhicules articulés ont beaucoup de mal en marche arrière ») machine
-- articulée en recul : le point de conduite du jeu est sur la partie avant, qui suit ; piloter depuis elle revient à
-- braquer depuis l'arrière (même cause que la chargeuse L180H). En recul, point de conduite = la partie arrière (celle
-- qui mène), son cap, empattement = écart avant -> arrière. Renvoie x, z, hx, hz, empattement, recul du point (m
-- derrière le point de conduite habituel) ; nil pour les autres machines (rien ne change)
function GM:reversePose()
    local v = self.vehicle
    local aa = v ~= nil and v.spec_articulatedAxis or nil
    if aa == nil or aa.componentJoint == nil or type(v.components) ~= "table" or #v.components < 2 then
        return nil
    end
    local fx, fz, fhx, fhz = self:tractorPose()
    local best, bestD = nil, 0.5
    for _, c in ipairs(v.components) do
        if c.node ~= nil and c.node ~= self.node and entityExists(c.node) then
            local x, _, z = getWorldTranslation(c.node)
            local d = -((x - fx) * fhx + (z - fz) * fhz)
            if d > bestD then
                best, bestD = c, d
            end
        end
    end
    if best == nil then
        return nil
    end
    best = self:leadingRear(best)
    local x, _, z = getWorldTranslation(best.node)
    local dx, _, dz = localDirectionToWorld(best.node, 0, 0, 1)
    dx, dz = F.norm(dx, dz)
    if dx * fhx + dz * fhz < 0 then
        dx, dz = -dx, -dz
    end
    return x, z, dx, dz, math.max(self:wheelBase(), bestD), bestD
end
-- [FP-FIN Recul-articule 1.4.3.1]

-- [FP-DEBUT Recul-articule-arriere]
-- (28/12, 1.8.7.0, Terra Dos 5-40, champ 27, point 445 : 0,7 m de part et d'autre de la ligne, braquage à fond d'un côté
-- puis de l'autre) les deux parties ont la même origine dans le modèle, 2,37 m derrière le point de conduite : la plus en
-- arrière trouvée était la partie avant elle-même. Elle pivote à chaque coup de braquage et fait braquer à l'envers.
-- Récolteuse articulée : si la partie trouvée porte le point de conduite, prendre l'autre partie de l'articulation
function GM:leadingRear(best)
    local v = self.vehicle
    if self:articulatedSpan() == nil or v.getParentComponent == nil or safe(v.getParentComponent, v, self.node) ~= best.node then
        return best
    end
    local ids = v.spec_articulatedAxis.componentJoint.componentIndices
    for i = 1, 2 do
        local c = type(ids) == "table" and v.components[ids[i]] or nil
        if c ~= nil and c.node ~= nil and c.node ~= best.node and entityExists(c.node) then
            if self.fpRearTold ~= true then
                self.fpRearTold = true
                print(string.format("[FP-Plan] %s : recul articulé guidé par la partie arrière (partie %d), plus par la partie avant",
                    tostring(v.getName ~= nil and safe(v.getName, v) or "?"), ids[i]))
            end
            return c
        end
    end
    return best
end
-- [FP-FIN Recul-articule-arriere]

local function rootNode(o)
    return o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node) or nil
end

-- (1.3.7.8) trace de l'attelage outil levé (chemin, approche, manœuvre) : position, hauteur au-dessus du sol et
-- vitesse de chaque morceau ; une valeur impossible (nan, sous le sol) dit lequel part en premier quand le jeu
-- remet l'attelage au magasin (« Invalid vehicle translation »)
function GM:trainTrace()
    local parts = {}
    local list = { self.vehicle }
    for _, t in ipairs(self.tools or {}) do
        if t ~= self.vehicle then
            list[#list + 1] = t
        end
    end
    for _, o in ipairs(list) do
        local n = rootNode(o)
        if n ~= nil and entityExists(n) then
            local x, y, z = getWorldTranslation(n)
            local ground = (x == x and z == z) and getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z) or 0
            local name = (o.getName ~= nil and o:getName()) or "?"
            parts[#parts + 1] = string.format("%s (%.1f, %.1f) %.2f m au-dessus du sol, %.1f km/h", tostring(name), x, z, y - ground,
                (o.lastSpeedReal or 0) * 3600)
        end
    end
    return table.concat(parts, " ; ")
end

-- milieu des repères de travail de l'outil suivi (devant : gauche / droite ; derrière : repère arrière)
function GM:toolPose()
    local t = self.mainTool
    local g = self.geo
    if t ~= nil and t.getAIMarkers ~= nil then
        local l, r, b = safe(t.getAIMarkers, t)
        local root = rootNode(t)
        if l ~= nil and r ~= nil and root ~= nil then
            local lx, _, lz = getWorldTranslation(l)
            local rx, _, rz = getWorldTranslation(r)
            local ux, _, uz = localDirectionToWorld(root, 0, 0, 1)
            ux, uz = F.norm(ux, uz)
            -- outil attelé à l'envers du nœud racine : cap pris vers le tracteur
            local px, pz = self:tractorPose()
            local fx, fz = (lx + rx) / 2, (lz + rz) / 2
            if (px - fx) * ux + (pz - fz) * uz < 0 and t ~= self.vehicle then
                ux, uz = -ux, -uz
            end
            -- [FP-DEBUT arracheuse-avant-sur-ligne] arracheuse : l'arracheur est à l'avant des repères ; le point suivi reste
            -- sur les repères avant (sinon le milieu de la machine tient la ligne et l'avant sort en virage)
            local rootFront = ADRootHarvester ~= nil and ADRootHarvester.isRoot ~= nil and safe(ADRootHarvester.isRoot, t) == true
            -- [FP arracheuse-coupe-milieu] (20/12) arracheuse aussi : le MILIEU de la coupe (milieu des repères) tient le trait
            if b ~= nil then
                local bx, _, bz = getWorldTranslation(b)
                local back = (bx - fx) * ux + (bz - fz) * uz
                fx, fz = fx + ux * back / 2, fz + uz * back / 2
                if rootFront and self.fpRootFrontLogged ~= true then
                    self.fpRootFrontLogged = true
                    local px2, pz2 = self:tractorPose()
                    print(string.format("[FP-Plan] %s : arracheuse : point suivi = milieu de la coupe (%.1f m devant le véhicule)",
                        self:name(), (fx - px2) * ux + (fz - pz2) * uz))
                end
            end
            -- [FP-FIN arracheuse-avant-sur-ligne]
            -- outils combinés : milieu de l'ensemble (décalé de followShiftX vers la gauche de l'outil suivi)
            local sx = self.followShiftX or 0
            return fx + uz * sx, fz - ux * sx, ux, uz
        end
    end
    -- sans repères : fiche de l'outil, dans l'axe du tracteur
    local x, z, hx, hz = self:tractorPose()
    local behind, gx = g ~= nil and g.behind or 2, g ~= nil and g.gx or 0
    -- (28/11, champ 7, 728 + BiG Pack 1290 : presse sans repères lue dans l'axe du tracteur, angle d'attelage toujours
    -- 0°, recul aveugle braquage à fond, 2 à 3 m d'écart) outil traîné : cap pris sur le nœud racine de l'outil,
    -- point de travail sur son axe depuis l'attelage (h derrière le tracteur)
    if g ~= nil and g.trailed and GM.TRAILED_ROOT_HEADING then
        local o = self:trailedObject()
        local root = o ~= nil and rootNode(o) or nil
        if root ~= nil and entityExists(root) then
            local ux, _, uz = localDirectionToWorld(root, 0, 0, 1)
            ux, uz = F.norm(ux, uz)
            local rx, _, rz = getWorldTranslation(root)
            if (x - rx) * ux + (z - rz) * uz < 0 then
                ux, uz = -ux, -uz
            end
            local h = g.h or 0
            local jx, jz = x - hx * h, z - hz * h
            local d = math.max(behind - h, 0)
            local ulx, ulz = F.left(ux, uz)
            return jx - ux * d + ulx * gx, jz - uz * d + ulz * gx, ux, uz
        end
    end
    local lx, lz = F.left(hx, hz)
    return x - hx * behind + lx * gx, z - hz * behind + lz * gx, hx, hz
end
GM.TRAILED_ROOT_HEADING = true

-- outil traîné attelé au tracteur (le premier qui n'est pas le tracteur ni un outil avant)
function GM:trailedObject()
    local x, z, hx, hz = self:tractorPose()
    local list = {}
    if self.mainTool ~= nil then list[1] = self.mainTool end
    for _, t in ipairs(self.tools or {}) do list[#list + 1] = t end
    for _, t in ipairs(list) do
        local r = t ~= self.vehicle and rootNode(t) or nil
        if r ~= nil and entityExists(r) then
            local tx, _, tz = getWorldTranslation(r)
            if (tx - x) * hx + (tz - z) * hz < -1 then
                return t
            end
        end
    end
    return nil
end

-- km/h, négatif en recul
function GM:speed()
    local v = self.vehicle
    return (v.lastSpeedReal or 0) * 3600 * (v.movingDirection or 1)
end
fpp.rootNode = rootNode -- [morceau]
