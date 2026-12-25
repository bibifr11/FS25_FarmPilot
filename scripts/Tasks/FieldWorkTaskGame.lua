-- ============================================================================================================
-- FarmPilot : FieldWorkTaskGame.lua
-- Travail au champ : le lien avec le jeu de la tâche FieldWorkTask (poses du tracteur et de l'outil, conduite,
-- outil, carburant, capteurs, chercheur de chemin). La tâche ne parle au jeu que par cet objet ; les tests hors jeu
-- lui substituent un faux véhicule (même fonctions).
-- 17/11/2026
--
-- Règles appliquées :
-- - point de conduite du tracteur = nœud de direction de l'ouvrier du jeu (getAIDirectionNode, repère de
--   FPToolProfile : repères avant / arrière de l'outil comptés depuis lui) ;
-- - point de travail de l'outil = milieu de ses repères de travail (gauche / droite, et arrière), cap = son nœud racine ;
--   sans repères : la fiche de l'outil (outil supposé dans l'axe) ; outils combinés (faucheuse avant + arrière) :
--   l'outil le plus en arrière, recalé sur le milieu de l'ensemble ;
-- - conduite : braquage demandé en part du maxi, transmis comme l'ouvrier du jeu (AutoDrive.driveInDirection, angle
--   proportionnel) ; en marche arrière le sens du braquage est celui d'AutoDrive en recul (roues à gauche = l'arrière
--   part à gauche) ; empattement lu sur les roues (directrices / fixes), sinon 2,8 m ;
-- - arrêt : ADSpecialDrivingModule (stopVehicle + update), comme les autres tâches ;
-- - capteurs : ceux de FarmPilot (capteur avant, capteur dynamique court ; recul : checkReverseCollision) ;
--   position estimée de l'obstacle : véhicule détecté, sinon devant le capteur ;
-- - chercheur de chemin : PathFinderModule de FarmPilot, au plus près permis (allowPartialPath), jamais de repli qui
--   lève les règles (noFallback : Strict, culture), obstacles en zones interdites (blockedZones), limité au champ et à
--   sa bordure permise (fpArea, 17/11 champ 7 : le chemin de reprise passait par le terrain voisin) ;
-- - champ : point permis = dans le contour du plan (ou bordure praticable opts.outside, bande de 6 m, voir
--   FieldPlanBorder.lua) ; la culture debout dans le champ ne compte que pour la récolte.
--
-- Branché par : FieldWorkTask.lua (FieldWorkTaskGame.new(vehicle, opts) au setUp, quand opts.io est absent).
-- ============================================================================================================

FieldWorkTaskGame = {}
local GM = FieldWorkTaskGame
GM.__index = GM

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
GM.STEER_LIMIT = 30          -- degrés : angle transmis au jeu pour le braquage maxi
GM.ACCEL = 1.0             -- accélérateur au plus, comme l'ouvrier du jeu (AIFieldWorker : 1.0) ; la vitesse reste bornée par la limite donnée au jeu (0,6 avant : broyeur 8,7 m à 4 km/h, Champ 52)
GM.WHEELBASE = 2.8           -- m, quand les roues sont illisibles
GM.OBSTACLE_AHEAD = 4        -- m devant l'avant du tracteur : obstacle supposé là (capteur sans position)
GM.OBSTACLE_RADIUS = 2       -- m
GM.FRONT = 2.5               -- m : avant du tracteur depuis son point de conduite, quand la taille est illisible

local F = FieldWorkTaskFollow
local TT = FieldWorkTaskTool

local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a, b, c = FarmPilotCall(f, ...)
    if ok then
        return a, b, c
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Création
-- ------------------------------------------------------------------------------------------------------------
function GM.new(vehicle, opts)
    local o = setmetatable({}, GM)
    o.vehicle = vehicle
    o.opts = opts or {}
    o.tools = TT.list(vehicle)
    o.node = vehicle.getAIDirectionNode ~= nil and safe(vehicle.getAIDirectionNode, vehicle) or nil
    if o.node == nil then
        o.node = vehicle.components[1].node
    end
    o.mainTool = o:pickMainTool()
    return o
end

-- outil suivi : celui qui a des repères de travail, le plus large
function GM:pickMainTool()
    local best, bestW = nil, -1
    for _, t in ipairs(self.tools) do
        if t.getAIMarkers ~= nil then
            local l, r = safe(t.getAIMarkers, t)
            if l ~= nil and r ~= nil then
                local lx, _, lz = getWorldTranslation(l)
                local rx, _, rz = getWorldTranslation(r)
                local w = math.sqrt((lx - rx) ^ 2 + (lz - rz) ^ 2)
                if w > bestW then
                    best, bestW = t, w
                end
            end
        end
    end
    return best or self.tools[1]
end

function GM:name()
    local sm = self.vehicle.ad ~= nil and self.vehicle.ad.stateModule or nil
    return tostring(sm ~= nil and safe(sm.getName, sm) or "?")
end

function GM:now()
    return g_time or 0
end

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
    local x, _, z = getWorldTranslation(best.node)
    local dx, _, dz = localDirectionToWorld(best.node, 0, 0, 1)
    dx, dz = F.norm(dx, dz)
    if dx * fhx + dz * fhz < 0 then
        dx, dz = -dx, -dz
    end
    return x, z, dx, dz, math.max(self:wheelBase(), bestD), bestD
end
-- [FP-FIN Recul-articule 1.4.3.1]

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

-- ------------------------------------------------------------------------------------------------------------
-- Conduite
-- ------------------------------------------------------------------------------------------------------------
function GM:drive(dt, frac, kmh, forward)
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule
    sdm:releaseVehicle()
    if v.startMotor ~= nil and v.getIsMotorStarted ~= nil and not v:getIsMotorStarted() and v:getCanMotorRun() and not sdm:shouldStopMotor() then
        v:startMotor()
    end
    if v.ad.trailerModule ~= nil then
        v.ad.trailerModule:handleTrailerReversing(not forward)
    end
    local ang = math.rad(math.abs(frac) * GM.STEER_LIMIT)
    local sign = frac >= 0 and 1 or -1
    if not forward then
        sign = -sign -- en recul le jeu tourne à gauche pour lx < 0
    end
    local lx, lz = math.sin(ang) * sign, math.cos(ang)
    -- [FP Capteur-recul-braquage] capteur qui suit la courbe ; roues à gauche : lx >= 0 en avant, lx < 0 en recul
    self.lastSteerAng, self.lastSteerLeft = ang, (lx >= 0) == (forward == true)
    -- [FP-DEBUT Capteur-progressif 1.5.9.0] niveaux 2 à 7 du capteur progressif : vitesse plafonnée dans le sens du capteur (AV / AR)
    -- [FP Capteurs-cotes] plafonds des capteurs gauche (G) et droite (D) aussi, dans les deux sens
    local kmhAsked, capBy = kmh, nil -- [FP Raison-arret 1.6.5.4]
    for _, lab in ipairs({ forward and "AV" or "AR", "G", "D" }) do
        local pc = self.progCaps ~= nil and self.progCaps[lab] or nil
        if pc ~= nil then
            if (g_time or 0) - pc.at <= GM.PROG_CAP_MS then
                if pc.kmh < kmh then capBy = lab end -- [FP Raison-arret 1.6.5.4]
                kmh = math.min(kmh, pc.kmh)
            else
                self.progCaps[lab] = nil
                if self.progLevel ~= nil then self.progLevel[lab] = nil end
            end
        end
    end
    -- [FP-FIN Capteur-progressif 1.5.9.0]
    -- [FP-DEBUT Raison-arret 1.6.5.4] dernière consigne donnée au jeu, pour dire pourquoi il n'avance pas
    self.lastDrive = { at = g_time or 0, asked = kmhAsked, kmh = math.max(0.5, kmh), cap = capBy, frac = frac, forward = forward }
    -- [FP-FIN Raison-arret 1.6.5.4]
    local stored = AutoDrive.smootherDriving
    AutoDrive.smootherDriving = false
    AutoDrive.driveInDirection(v, dt, GM.STEER_LIMIT, GM.ACCEL, 0.2, 90, true, forward, lx, lz, math.max(0.5, kmh), 1)
    AutoDrive.smootherDriving = stored
end

-- [FP-DEBUT Arret-roues-gardees 1.5.9.0]
-- (3/12, « quand un capteur détecte il s'arrête et remet les roues droites, et souvent le véhicule a bougé dans
-- l'inertie ») arrêt : le freinage d'AutoDrive donne un braquage nul, les roues se redressent pendant que le véhicule
-- roule encore sur sa lancée. Le braquage d'avant l'arrêt est gardé (rotatedTime remis après le freinage) : il
-- s'arrête sur sa courbe et la manœuvre reprend où elle en était.
GM.HOLD_KEEP_STEER = true
function GM:hold(dt)
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule
    local rt = GM.HOLD_KEEP_STEER and type(v.rotatedTime) == "number" and v.rotatedTime or nil
    sdm:stopVehicle()
    sdm:update(dt)
    if rt ~= nil then
        v.rotatedTime = rt
    end
end
-- [FP-FIN Arret-roues-gardees 1.5.9.0]

-- ------------------------------------------------------------------------------------------------------------
-- Outil
-- ------------------------------------------------------------------------------------------------------------
function GM:prepareTool()
    TT.prepare(self.tools)
end

function GM:lowerTool()
    TT.lower(self.tools)
end

-- [FP-DEBUT Outil-allume-au-travail 1.5.7.8]
function GM:keepToolOn(skipSprayer)
    -- [FP Bras-repli-cote-pulve] un bras replié seul (FieldWorkTaskArms.lua) : pulvé laissé coupé jusqu'à sa réouverture
    if self.arms ~= nil and self.arms.sprayWasOn then
        return nil
    end
    return TT.keepOn(self.tools, skipSprayer)
end
-- [FP-FIN Outil-allume-au-travail 1.5.7.8]

function GM:raiseTool()
    TT.raise(self.tools)
end

function GM:toolIsLowered()
    return TT.isLowered(self.tools)
end

function GM:toolIsRaised()
    return TT.isRaised(self.tools)
end

function GM:toolSpeedLimit()
    return TT.speedLimit(self.tools)
end

function GM:setPloughSide(leftWorked)
    TT.setPloughSide(self.tools, leftWorked)
end

function GM:finishTool()
    TT.finish(self.tools)
end

-- ------------------------------------------------------------------------------------------------------------
-- Carburant, champ
-- ------------------------------------------------------------------------------------------------------------
-- cuve de l'outil vide : true, ce qui manque ; nil si l'outil n'a pas de cuve
function GM:tankEmpty()
    if not TT.hasTank(self.tools) then
        return nil
    end
    if self.wantFertilizer == nil then
        self.wantFertilizer = TT.fertilizerWanted(self.vehicle) == true
    end
    return TT.tankEmpty(self.tools, self.wantFertilizer)
end

function GM:fuel()
    if ADFuelRun == nil or ADFuelRun.fuelLevel == nil then
        return nil
    end
    return safe(ADFuelRun.fuelLevel, self.vehicle)
end

-- (17/11) seuil du plein pendant le travail, réglage du tracteur « Plein pendant le travail sous » (ADFuelRun.workThreshold) :
-- part du réservoir ; false = Jamais ; nil = seuil de la tâche (FUEL_LOW)
function GM:fuelLow()
    if ADFuelRun == nil or ADFuelRun.workThreshold == nil then
        return nil
    end
    local ok, low = FarmPilotCall(ADFuelRun.workThreshold, self.vehicle)
    if not ok then
        return nil
    end
    if low == nil then
        return false
    end
    return low
end

-- sur le champ ou sur sa bordure permise (sans regarder la culture) : contrôle des manœuvres du plan
function GM:onField(x, z)
    -- (01/12) vigne : un rang n'est jamais un passage (FPPlanVines.rowTest)
    if self.opts.vineRows ~= nil and safe(self.opts.vineRows, x, z) == true then
        return false
    end
    local field = self.opts.field or (self.opts.plan ~= nil and self.opts.plan.boundary) or self.boundary
    if field == nil or FPPlanGeometry == nil or FPPlanGeometry.inside(field, x, z) then
        return true
    end
    return self.opts.outside ~= nil and safe(self.opts.outside, x, z) == true
end

-- point permis (ligne d'approche, recul de dégagement, alignement) : champ ou bordure permise ; dans le champ, la
-- culture debout ne compte que pour la récolte (17/11, champ 7 : l'épandeur travaille SUR la culture, la refuser
-- repoussait le début de la ligne d'approche dehors)
function GM:pointAllowed(x, z)
    if self.opts.vineRows ~= nil and safe(self.opts.vineRows, x, z) == true then
        return false -- (01/12) vigne : jamais sur un rang
    end
    local field = self.opts.field or (self.opts.plan ~= nil and self.opts.plan.boundary) or self.boundary
    local inside = field == nil or FPPlanGeometry == nil or FPPlanGeometry.inside(field, x, z)
    if not inside then
        return self.opts.outside ~= nil and safe(self.opts.outside, x, z) == true
    end
    local kind = self.opts.profile ~= nil and self.opts.profile.kind or nil
    if kind ~= nil and kind ~= "recolte" then
        return true
    end
    if PathFinderModule ~= nil and PathFinderModule.getMapCropAt ~= nil then
        local crop = safe(PathFinderModule.getMapCropAt, x, z)
        if type(crop) == "number" and crop ~= 0 then
            return false
        end
    end
    return true
end

-- zone du chercheur de chemin pendant le travail : le champ et sa bordure permise (onField), rien d'autre ;
-- (01/12) vigne : aussi le passage du tracteur à la vigne (GM.vineCorridor)
function GM.pathArea(io, sx, sz, ax, az)
    local corridor = GM.vineCorridor(io, sx, sz, ax, az)
    local entry = GM.rootEntryCorridor(io, sx, sz, ax, az) -- [FP arracheuse-entree-cote]
    return function(x, z)
        if GM.onField(io, x, z) == true then
            return true
        end
        if entry ~= nil and entry(x, z) == true then
            return true
        end
        return corridor ~= nil and corridor(x, z) == true
    end
end

-- [FP-DEBUT arracheuse-entree-cote] (07/12, 1.6.8.2, Varitron champ 56 : « aucun chemin vers le point 1 », cible
-- (-90, -548) à ~14 m hors du champ, case refusée « champ » : l'arracheur est 9 m devant la machine, elle doit se
-- placer dans le passage pour entrer dans le couloir d'entrée) arracheuse, point visé hors du champ et de sa bordure :
-- elle peut rejoindre le passage par l'herbe ou le chemin, dans une ellipse entre elle et le point visé (mêmes bornes
-- que la vigne), jamais sur un autre champ ; obstacles et cultures restent refusés par le chercheur de chemin
function GM.rootEntryCorridor(io, sx, sz, ax, az)
    if io == nil or sx == nil or ax == nil or io.opts == nil or io.opts.vineRows ~= nil then
        return nil
    end
    if ADRootHarvester == nil or ADRootHarvester.isRoot == nil or safe(ADRootHarvester.isRoot, io.vehicle) ~= true then
        return nil
    end
    if GM.onField(io, ax, az) == true then
        return nil
    end
    local d = math.sqrt((ax - sx) ^ 2 + (az - sz) ^ 2)
    if d > GM.CORRIDOR_MAX then
        return nil
    end
    local lim = d * GM.CORRIDOR_K + GM.CORRIDOR_EXTRA
    if io.fpRootEntryLogged ~= true then
        io.fpRootEntryLogged = true
        print(string.format("[FP-Plan] %s : arracheuse : point visé (%.0f, %.0f) hors du champ et de sa bordure : passage permis par l'herbe ou le chemin jusqu'à lui (%.0f m), jamais sur un autre champ",
            io:name(), ax, az, d))
    end
    return function(x, z)
        if math.sqrt((x - sx) ^ 2 + (z - sz) ^ 2) + math.sqrt((x - ax) ^ 2 + (z - az) ^ 2) > lim then
            return false
        end
        local okMap, other = false, nil
        if PathFinderModule ~= nil and PathFinderModule.getMapOnFieldAt ~= nil then
            okMap, other = pcall(PathFinderModule.getMapOnFieldAt, x, z)
        end
        return not (okMap and other == true)
    end
end
-- [FP-FIN arracheuse-entree-cote]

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
GM.PROG_CAP_MS = 500         -- ms : plafond du niveau gardé tant que le capteur le redit
GM.PROG_RADIUS = 0.5         -- m : rayon de l'obstacle posé au point touché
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

-- niveau (1..PROG_LEVELS, ou PROG_LEVELS + 1 au-delà) pour la distance d
function GM.progLevelOf(d, label)
    for k, b in ipairs(GM.PROG[label or "AV"].bounds) do
        if d < b then
            return k
        end
    end
    return GM.PROG_LEVELS + 1
end

-- nos capteurs affichés à la demande (catégorie « Capteurs FarmPilot » des logs FarmPilot, coupée par défaut)
function GM.sensorDebug()
    -- [FP Capteurs-categorie-FP] nos capteurs : catégorie à nous « Capteurs FarmPilot » (logs FarmPilot de la page
    -- débogage), séparée de la case « Capteurs » d'AutoDrive ; coupée par défaut
    return ADLogSwitches ~= nil and ADLogSwitches.isSet ~= nil and ADLogSwitches.CATS ~= nil and ADLogSwitches.CATS.capteurs ~= nil
        and ADLogSwitches.isSet(ADLogSwitches.CATS.capteurs) == true
end

-- [FP-DEBUT Capteurs-familles]
-- (24/12 : tout était dessiné en vert, impossible de savoir quel capteur on regardait) une couleur par famille ; rouge
-- dans toutes les familles = objet vu ou touché ; avant et recul gardent leurs niveaux (vert loin, rouge près)
GM.SENSOR_COLORS = {
    machine = { 1, 1, 1 },        -- boîtes de la machine : coupe, avant, ventre, arrière, bras de vidange
    passage = { 1, 0.45, 0 },     -- détection : place que le ventre va prendre sur le chemin
    bras = { 1, 0.9, 0 },         -- détection : zone et rayons du bras de vidange
    cotes = { 0.75, 0.35, 1 },    -- côtés et sol : rayons des flancs, jusqu'au sol
    niveaux = { 0.4, 1, 0.4 },    -- nom des capteurs avant et recul
    ancien = { 0.55, 0.55, 0.55 }, -- mesure d'un autre état, nouvelle mesure en cours
    objet = { 1, 0, 0 },          -- collision : objet vu ou touché
}
GM.LABEL_MS = 200 -- ms : un nom pas redonné depuis ce temps n'est plus écrit
FPSensorView = { labels = {} }

-- couleur (r, g, b) d'une famille ; hit : objet vu ou touché
function GM.sensorColor(family, hit)
    local c = hit and GM.SENSOR_COLORS.objet or GM.SENSOR_COLORS[family] or GM.SENSOR_COLORS.machine
    return c[1], c[2], c[3]
end

-- nom écrit à côté d'un capteur (monde), dans sa couleur : version de test, capteurs affichés
function GM.sensorLabel(vehicle, key, x, y, z, text, family, hit)
    if ADTestLogs == nil or not GM.sensorDebug() then
        return
    end
    FPSensorView.labels[tostring(vehicle) .. key] = { t = g_time or 0, x = x, y = y, z = z, text = text, family = family, hit = hit }
end

-- textes écrits au moment du dessin de l'image (jamais pendant le calcul)
function FPSensorView:draw()
    if next(FPSensorView.labels) == nil then
        return
    end
    local now = g_time or 0
    local size = getCorrectTextSize ~= nil and getCorrectTextSize(0.012) or 0.012
    for key, l in pairs(FPSensorView.labels) do
        if now - l.t > GM.LABEL_MS or not GM.sensorDebug() then
            FPSensorView.labels[key] = nil
        elseif Utils ~= nil and Utils.renderTextAtWorldPosition ~= nil then
            local r, g, b = GM.sensorColor(l.family, l.hit)
            Utils.renderTextAtWorldPosition(l.x, l.y, l.z, l.text, size, 0, r, g, b, 1)
        end
    end
end

function FPSensorView:deleteMap()
    FPSensorView.labels = {}
end

if addModEventListener ~= nil then
    addModEventListener(FPSensorView)
end
-- [FP-FIN Capteurs-familles]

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
                local x, _, z = worldToLocal(self.node, wx, wy, wz)
                local a = type(ph.steeringAngle) == "number" and ph.steeringAngle or 0
                local c, s = math.cos(a), math.sin(a)
                local e = z * c + x * s
                a11, a12, a22 = a11 + c * c, a12 + c * e, a22 + e * e
                b1, b2, n = b1 + c * s, b2 + e * s, n + 1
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
function GM:steerPath(px, pz, sens)
    local k, u = self:steerTwist()
    if k == nil then
        return nil
    end
    local x, z, hx, hz = self:tractorPose()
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
function GM:levelRay(fx, fz, dx, dz, half, label, curv, own)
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
        local okB, b = pcall(FPVehicleSense.backRun, self.vehicle, self, GM.PROG[label].bounds[GM.PROG_LEVELS])
        if okB and type(b) == "table" and (best == nil or b.run < best) then
            best, bx, bz = b.run, b.x, b.z
            hitK = GM.progLevelOf(best, label)
            self.rayHitInfo = string.format("%s à %s, bord à %.2f m de l'axe, %s en (%.1f, %.1f)", tostring(b.part), b.side > 0 and "gauche" or "droite", math.abs(b.e), tostring(b.what), bx, bz)
        elseif not okB and not self.backErr then
            self.backErr = true
            print(string.format("[FP-Plan] %s : capteur de recul : vraie largeur illisible (%s), rayons seuls",
                tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), tostring(b)))
        end
        if GM.sensorDebug() then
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
GM.PROG_WHAT = { AV = "devant", AR = "derrière", G = "à gauche", D = "à droite" }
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

-- niveau du capteur progressif pour la distance d (AV ou AR) : obstacle (niveau 1), plafond posé (niveaux 2..7) ou rien
function GM:progressLevel(d, px, pz, label)
    local P = GM.PROG[label]
    local level = GM.progLevelOf(d, label)
    -- [FP-DEBUT Capteur-vigne-5cm] (5/12) en vigne, arrêt seulement sous VINE_STOP (en deçà ça touche) ; de VINE_STOP
    -- au bout du niveau 1 : niveau 2 (1 km/h). Hors vigne : niveaux validés inchangés
    if level == 1 and d >= GM.VINE_STOP and (label == "AV" or label == "AR") and self.opts ~= nil and self.opts.vineRows ~= nil then
        level = 2
    end
    -- [FP-FIN Capteur-vigne-5cm]
    local cap
    if level > GM.PROG_LEVELS then
        -- objet vu plus loin que le dernier niveau (le capteur du jeu l'a vu aussi) : plafond du dernier niveau déjà,
        -- pour arriver aux niveaux à vitesse réduite
        cap = P.kmh[GM.PROG_LEVELS]
    else
        cap = P.kmh[level]
    end
    self.progLevel = self.progLevel or {}
    if level ~= self.progLevel[label] then
        self.progLevel[label] = level
        print(string.format("[FP-Plan] %s : capteur progressif %s : objet à %.2f m, niveau %s (%s)",
            tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), label, d,
            level > GM.PROG_LEVELS and "au-delà" or tostring(level), cap ~= nil and string.format("%d km/h", cap) or "arrêt"))
    end
    if cap ~= nil then
        self.progCaps = self.progCaps or {}
        self.progCaps[label] = { kmh = cap, at = g_time or 0 }
        return nil, true
    end
    return { x = px, z = pz, r = GM.PROG_RADIUS, what = string.format("%s (%.1f m, capteur)", GM.PROG_WHAT[label] or "devant", d) }, true
end
-- [FP-FIN Capteur-progressif 1.5.9.0]

-- [FP-DEBUT Capteurs-toujours-affiches] (5/12) « Capteurs FarmPilot » sur oui : capteurs relus et dessinés à chaque
-- image, même tracteur arrêté (attente, calcul, alignement) ; mesure seulement, aucune réaction ici. Rien si l'option
-- est coupée (petits PC)
function GM:sensorShow()
    if not GM.sensorDebug() then
        return
    end
    local okD, _, _, listL, listR = pcall(self.sideDistances, self)
    if okD then
        self:sideLog(listL, listR)
    end
    -- [FP Capteur-sens-marche] (5/12) capteur AR dessiné seulement en recul, capteur AV seulement en marche avant
    if self:speed() < -0.1 then
        pcall(self.rearRay, self)
    else
        pcall(self.frontRay, self, (self.geo ~= nil and self.geo.front or GM.FRONT))
    end
end
-- [FP-FIN Capteurs-toujours-affiches]

-- [FP-DEBUT Capteur-avant-couple] (5/12 09:30:36, vigne 249, demi-tour rang 5 -> 6 : capteur AV « objet à 0.03 m,
-- arrêt » alors que l'avant était à environ 0,7 m du muret, le tracteur tournant à l'opposé) distance d'un rayon de
-- coin (gauche / droit) du capteur avant, niveaux 1 et 2, recoupée avec les capteurs de proximité du même côté
-- (3/4 avant et avant du flanc) : s'ils mesurent plus loin (FRONT_COUPLE_GAP de plus), leur distance est retenue.
-- Rayon du milieu, ou flanc qui ne voit rien : distance du capteur avant gardée (prudence)
GM.FRONT_COUPLE_GAP = 0.3 -- m
GM.VINE_STOP = 0.05 -- m : vigne, capteurs AV / AR : arrêt sous cette distance (Capteur-vigne-5cm)
function GM:frontCoupled(d)
    local side = self.rayHitSide
    -- (5/12, vérif 1.6.3.9) vigne seulement : hors vigne, capteurs validés inchangés
    if d == nil or side == nil or side == 0 or d >= GM.PROG.AV.bounds[2] or self.opts == nil or self.opts.vineRows == nil then
        return d
    end
    local c = self.sideCache ~= nil and self.sideCache[side > 0 and "G" or "D"] or nil
    local list = c ~= nil and c.list or nil
    if list == nil or list[1] == nil or list[2] == nil then
        return d
    end
    local near = math.min(list[1], list[2])
    if near < d + GM.FRONT_COUPLE_GAP then
        return d
    end
    local now = g_time or 0
    if GM.sensorDebug() and now - (self.coupleLogAt or -1e9) >= 1000 then
        self.coupleLogAt = now
        print(string.format("[FP-Plan] %s : capteur AV %.2f m (rayon %s) contredit par les capteurs de proximité %s (3/4 avant %.2f m, avant %.2f m) : %.2f m retenus",
            tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), d, side > 0 and "gauche" or "droit",
            side > 0 and "gauche" or "droite", list[1], list[2], near))
    end
    return near
end
-- [FP-FIN Capteur-avant-couple]

function GM:obstacle(reverse)
    local ad = self.vehicle.ad
    if ad == nil then
        return nil
    end
    -- [FP Capteurs-cotes] capteurs gauche et droite d'abord (arrêt sous 0,05 m, sinon plafond par niveau jusqu'à 0,75 m)
    local okS, so = pcall(self.sideObstacle, self, reverse)
    if okS and so ~= nil then
        return so
    end
    local hit = false
    if not reverse then
        local okB, b = pcall(self.frontBoxObstacle, self)
        if okB and b ~= nil then
            return b
        end
    end
    if reverse then
        local cdm = ad.collisionDetectionModule
        hit = cdm ~= nil and safe(cdm.checkReverseCollision, cdm) == true
        -- [FP-DEBUT Capteur-progressif 1.5.9.0] capteur progressif à l'arrière aussi (mêmes niveaux)
        -- [FP Capteur-sans-AD] nos rayons tournent toujours (cache PROG_RAY_MS) : objet dans les niveaux = pris
        -- même si le capteur d'AutoDrive ne l'a pas vu
        local okR, d, px, pz = pcall(self.rearRay, self)
        if not okR then
            d = nil
        end
        if d ~= nil and (hit or d < GM.PROG.AR.bounds[GM.PROG_LEVELS]) and not self:vinePlantsOnly(px, pz, "arrière") then
            return (self:progressLevel(d, px, pz, "AR"))
        end
        -- [FP-FIN Capteur-progressif 1.5.9.0]
        if hit then
            local ox, oz, ux, uz = self:toolPose()
            local back = (self.geo ~= nil and self.geo.toolLen or 2) / 2 + GM.OBSTACLE_AHEAD
            local qx, qz = ox - ux * back, oz - uz * back
            -- [FP arracheuse-demi-tour-equerre] outil devant le véhicule (arracheuse, barre de coupe) : obstacle supposé
            -- derrière l'arrière du véhicule (comme rearRay), pas derrière l'outil
            local tx, tz, thx, thz = self:tractorPose()
            if (ox - tx) * thx + (oz - tz) * thz > 0 then
                local bx, bz = self:bodyEnd(-1)
                if bx ~= nil then
                    qx, qz = bx - thx * GM.OBSTACLE_AHEAD, bz - thz * GM.OBSTACLE_AHEAD
                end
            end
            if self:vinePlantsOnly(qx, qz, "arrière") then
                return nil
            end
            return { x = qx, z = qz, r = GM.OBSTACLE_RADIUS, what = "derrière" }
        end
        return nil
    end
    -- [FP-DEBUT Vigne-contact-piquet] (5/12 10:28, 1.6.4.0, vigne 249 ligne 2 : avant contre un piquet, « pieds de
    -- vigne vus, trajet libre de tout rang : il continue », poussait sans avancer) en vigne, objet à moins de VINE_STOP
    -- devant (contact) : obstacle réel, même pied de vigne ou piquet, jamais ignoré ; la suite (contournement, recul de
    -- dégagement) est celle des obstacles
    if self.opts ~= nil and self.opts.vineRows ~= nil then
        local okC, dc, cx, cz = pcall(self.frontRay, self, (self.geo ~= nil and self.geo.front or GM.FRONT))
        -- pieds de vigne et piquets comptés aussi (ignorés par le capteur progressif, 10:31 ligne 4 : AV « rien »)
        local pl = okC and self.rayPlant or nil
        if pl ~= nil and (dc == nil or pl.d < dc) then
            dc, cx, cz = pl.d, pl.x, pl.z
        end
        if okC and dc ~= nil and dc < GM.VINE_STOP and cx ~= nil then
            local nowC = g_time or 0
            if GM.sensorDebug() and nowC - (self.contactLogAt or -1e9) >= 1000 then
            self.contactLogAt = nowC
            print(string.format("[FP-Plan] %s : vigne : contact devant à %.2f m en (%.1f, %.1f) : obstacle, même pied de vigne",
                tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), dc, cx, cz))
            end
            return { x = cx, z = cz, r = GM.PROG_RADIUS, contact = true, what = string.format("contact devant (%.2f m, capteur)", dc) }
        end
    end
    -- [FP-FIN Vigne-contact-piquet]
    local s = ad.sensors
    if s ~= nil then
        if s.frontSensorDynamicShort ~= nil and AutoDrive.getSetting("enableTrafficDetection") >= 1 then
            hit = safe(s.frontSensorDynamicShort.pollInfo, s.frontSensorDynamicShort) == true
        end
        if not hit and s.frontSensor ~= nil then
            hit = safe(s.frontSensor.pollInfo, s.frontSensor) == true
        end
    end
    if not hit then
        -- [FP-DEBUT Capteur-sans-AD]
        -- (3/12 20h44, 1.6.0.2, vigne 249 bout sud-ouest : chemin de secours à travers le muret, le 207 l'a touché
        -- sans aucun arrêt ni « capteur progressif » au journal : le capteur d'AutoDrive ne l'a pas vu, nos rayons ne
        -- tournaient qu'après lui) nos rayons tournent toujours (cache PROG_RAY_MS) : objet dans les niveaux (moins
        -- de 5 m) = vitesse plafonnée ou arrêt, même sans le capteur d'AutoDrive
        local okR, d, px, pz = pcall(self.frontRay, self, (self.geo ~= nil and self.geo.front or GM.FRONT))
        if okR and d ~= nil and d < GM.PROG.AV.bounds[GM.PROG_LEVELS] and not self:vinePlantsOnly(px, pz, "avant") then
            return (self:progressLevel(d, px, pz, "AV"))
        end
        -- [FP-FIN Capteur-sans-AD]
        return nil
    end
    local cdm = ad.collisionDetectionModule
    local other = cdm ~= nil and safe(cdm.getDetectedVehicle, cdm) or nil
    local x, z, hx, hz = self:tractorPose()
    local front = (self.geo ~= nil and self.geo.front or GM.FRONT) + GM.OBSTACLE_AHEAD
    local own = self:isOwnUnloaderAhead(other, other == nil and x + hx * front or nil, z + hz * front)
    if own ~= nil then
        local now = g_time or 0
        if self.ownLogAt == nil or now - self.ownLogAt > 10000 then
            self.ownLogAt = now
            print(string.format("[FP-Plan] %s : %s devant ou a cote est sa propre benne (Décharger moissonneuse) : pas un obstacle",
                tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), tostring(own.getName ~= nil and safe(own.getName, own) or "?")))
        end
        return nil
    end
    if other ~= nil then
        local ox, oz, r = vehiclePos(other)
        if ox ~= nil then
            return { x = ox, z = oz, r = r, what = "véhicule" }
        end
    end
    -- [FP-DEBUT Capteur-progressif 1.5.9.0]
    -- (3/12, vigne 249 bout ouest, 1.5.8.8 : muret vu « obstacle fixe vers (848, 353) », le joueur est passé 1,5 m
    -- devant sans toucher) le capteur d'AutoDrive ne donne pas de position : obstacle supposé à OBSTACLE_AHEAD (4 m)
    -- devant l'avant, rayon 2 m, soit environ 3 m plus loin que l'objet. Capteur progressif par niveaux : rayons vers
    -- l'avant (GM:frontRay) donnent la distance de l'objet ; PROG_LEVELS niveaux (GM.PROG.AV / AR) : niveau 1 (0 à
    -- 0,25 m) = arrêt, obstacle posé au point touché (rayon PROG_RADIUS) ; niveaux 2 à 7 = vitesse plafonnée
    -- GM.PROG[label].kmh[niveau] ; au-delà : plafond du dernier niveau. Rien trouvé par les rayons : comme avant.
    if other == nil then
        local d, px, pz = self:frontRay(front - GM.OBSTACLE_AHEAD)
        d = self:frontCoupled(d)
        if d ~= nil and not self:vinePlantsOnly(px, pz, "avant") then
            return (self:progressLevel(d, px, pz, "AV"))
        end
    end
    -- [FP-FIN Capteur-progressif 1.5.9.0]
    if other == nil then
        local plants, crosswise = self:vinePlantsOnly(x + hx * front, z + hz * front, "avant")
        if plants then
            return nil
        end
        if crosswise then
            return { x = x + hx * front, z = z + hz * front, r = GM.OBSTACLE_RADIUS, what = "pieds de vigne", vinePlants = true }
        end
    end
    return { x = x + hx * front, z = z + hz * front, r = GM.OBSTACLE_RADIUS, what = "devant" }
end

-- (01/12, parcelle 249, 1.5.1.8 : demi-tour-recul vers le rang 3, « obstacle devant » toutes les 2 s en entrant dans
-- le couloir) vigne : le capteur du jeu voit les pieds de vigne au bout du rang ; true si, au point supposé de
-- l'obstacle, la sonde des obstacles fixes sans les pieds de vigne (FPPlanBorder.obstacleAt) ne trouve rien. Les rangs
-- sont tenus par le tracé (au centimètre) ; muret, poteau, arbre et véhicules restent des obstacles.
GM.VINE_PROBE_HALF = 1.5
GM.VINE_VEHICLE_MARGIN = 2.5 -- m de plus autour du point pour un autre véhicule

-- true si un point de l'emprise d'un autre véhicule (pas de son propre attelage) est à moins de r de (px, pz)
function GM:otherVehicleNear(px, pz, r)
    if g_currentMission == nil or g_currentMission.vehicleSystem == nil then
        return false
    end
    local v = self.vehicle
    local myRoot = v.getRootVehicle ~= nil and safe(v.getRootVehicle, v) or v
    for _, o in pairs(g_currentMission.vehicleSystem.vehicles or {}) do
        local root = o.getRootVehicle ~= nil and safe(o.getRootVehicle, o) or o
        if o ~= v and root ~= myRoot and o.isDeleted ~= true then
            for _, p in ipairs(footprint(o) or {}) do
                if (p.x - px) ^ 2 + (p.z - pz) ^ 2 <= r * r then
                    return true
                end
            end
        end
    end
    return false
end
function GM:vinePlantsOnly(px, pz, side)
    if self.opts == nil or self.opts.vineRows == nil or FPPlanBorder == nil or FPPlanBorder.obstacleAt == nil then
        return false
    end
    -- (01/12, vigne 249 : reprise en travers des bouts de rang, « rien d'autre que des pieds de vigne : pas un
    -- obstacle », tracteur planté dans le rang) pieds de vigne ignorés SEULEMENT tracteur dans l'axe d'un couloir ;
    -- en travers ou hors couloir, un pied de vigne reste un obstacle
    if FPPlanVines == nil or FPPlanVines.inLane == nil then
        return false
    end
    local ok, what = pcall(FPPlanBorder.obstacleAt, px, pz, GM.VINE_PROBE_HALF, nil, true)
    if not ok or what ~= nil then
        return false
    end
    -- la sonde ne voit pas les véhicules : un engin (hors son propre attelage) près du point reste un obstacle
    if self:otherVehicleNear(px, pz, GM.VINE_PROBE_HALF + GM.VINE_VEHICLE_MARGIN) then
        return false
    end
    -- seulement des pieds de vigne, tracteur pas dans l'axe : 2e retour true = il doit se repositionner
    local tx, tz, thx, thz = self:tractorPose()
    if not self.vineGateArmed and not FPPlanVines.inLane(self.opts.vineRows, tx, tz, thx, thz) then
        return false, true
    end
    local now = g_time or 0
    if self.vineLogAt == nil or now - self.vineLogAt > 10000 then
        self.vineLogAt = now
        print(string.format("[FP-Plan] %s : capteur %s : rien d'autre que des pieds de vigne en (%.1f, %.1f) : pas un obstacle",
            tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), tostring(side), px, pz))
    end
    return true
end

-- arrêté sans raison connue : obstacle supposé devant (ou derrière)
function GM:stuckObstacle(reverse)
    if reverse then
        local ox, oz, ux, uz = self:toolPose()
        -- [FP Capteur-recul-vraie-largeur] machine à roues folles (Ventor, outil loin devant) : l'objet est derrière la
        -- machine, pas derrière la coupe (24/12 19:06:29 : supposé 4 m devant elle)
        if self:steerTwist() ~= nil then
            local tx, tz, thx, thz = self:tractorPose()
            local bx, bz = self:bodyEnd(-1)
            if bx ~= nil and (ox - tx) * thx + (oz - tz) * thz > 0 then
                return { x = bx - thx, z = bz - thz, r = GM.OBSTACLE_RADIUS, what = "bloqué en recul" }
            end
        end
        return { x = ox - ux * 3, z = oz - uz * 3, r = GM.OBSTACLE_RADIUS, what = "bloqué en recul" }
    end
    local x, z, hx, hz = self:tractorPose()
    local front = (self.geo ~= nil and self.geo.front or GM.FRONT) + 2
    return { x = x + hx * front, z = z + hz * front, r = GM.OBSTACLE_RADIUS, what = "bloqué" }
end

-- ------------------------------------------------------------------------------------------------------------
-- Chercheur de chemin
-- ------------------------------------------------------------------------------------------------------------
-- handle:update(dt) -> "running" | "ok", path | "partial", path | "none"
GM.VINE_PATH_STEP = 2 -- vigne : premier essai au 2e pas des cases fines (PathFinderModule.GRID_FINE_SIZES : 1 m), puis 0,5 m et 0,25 m

function GM:planPath(ax, az, dx, dz, zones, mayCrossCrop)
    local pf = self.vehicle.ad.pathFinderModule
    local io = self
    local h = { done = false }
    -- [FP arracheuse-chemin-rayon-repli] préparation du chercheur mise à part (nouvel essai au rayon du véhicule)
    local function begin(useRoot)
        pf:reset()
        -- [FP-DEBUT arracheuse-chemin-rayon]
        -- (20/12, champ 56, Varitron 470 : chemin « courbe directe » après le dégagement de l'entrée tracé au rayon des
        -- roues (3,6 m), coupe 9 m devant : virages plus serrés que la machine) arracheuse : chemin au rayon du plan
        -- (profil turnRadius), jamais moins que celui du véhicule
        if ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil and ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
            local r = self.opts.profile ~= nil and tonumber(self.opts.profile.turnRadius) or nil
            if useRoot and r ~= nil and r > (pf.realTurnRadius or 0) then
                if not self.rootRadiusLogged then
                    self.rootRadiusLogged = true
                    print(string.format("[FP-Plan] %s : arracheuse : chemin au rayon du plan %.1f m (véhicule %.1f m)", tostring(self.vehicle.getName ~= nil and self.vehicle:getName() or "?"),
                        r, pf.realTurnRadius or 0))
                end
                pf.realTurnRadius = r
                pf.minTurnRadius = r
                h.rootRaised = true
            end
        end
        -- [FP-FIN arracheuse-chemin-rayon]
        pf.allowPartialPath = true
        pf.noFallback = true
        pf.fieldWorkPath = true -- (25/11) escalier de la grille jugé sur la courbure réelle : PathFinderModuleCorners.lua
        -- (21/11, Lexion champ 56 : « aucun chemin vers le point de départ » toutes les 10 s) récolteuse déjà bloquée une
        -- fois par le calcul strict : la culture est évitée d'abord, traversée seulement en dernier recours (secours 3) ;
        -- champ + bordure restent stricts (fpArea), obstacles connus aussi
        if mayCrossCrop then
            pf.noFallback = false
            pf.allowCrop = true
        end
        local list = {}
        for _, zn in ipairs(zones or {}) do
            list[#list + 1] = { x = zn.x, z = zn.z, radius = zn.radius }
        end
        pf.blockedZones = #list > 0 and list or nil
        local sx, y, sz = getWorldTranslation(self.node)
        pf.fpArea = GM.pathArea(self, sx, sz, ax, az) -- (17/11) champ + bordure permise seulement, Strict, voir PathFinderModuleArea.lua
        pf.fpSkipPlants = self.opts.vineRows ~= nil or nil -- (01/12) vigne : pieds de vigne ignorés, les rangs sont dans fpArea
        -- (03/12) vigne : grille fine dès le premier essai (GM.VINE_PATH_STEP), jamais les cases de 9 m qui ne voient pas un muret
        pf.fpStartStep = self.opts.vineRows ~= nil and PathFinderModule ~= nil and PathFinderModule.GRID_SCALES ~= nil
            and #PathFinderModule.GRID_SCALES + GM.VINE_PATH_STEP or nil
        pf:startPathPlanningTo({ x = ax, y = y, z = az }, { x = dx, z = dz })
    end
    begin(true)
    io.pfActive = true
    function h.update(_, dt)
        if not pf:hasFinished() then
            pf:update(dt)
            return "running"
        end
        pf.blockedZones = nil
        pf.fpArea = nil
        pf.fpSkipPlants = nil
        pf.fpStartStep = nil
        io.pfActive = false
        local path = pf:getPath()
        if path == nil or #path < 2 then
            -- [FP-DEBUT arracheuse-chemin-rayon-repli]
            -- (20/12, 1.7.5.3, champ 56, Varitron 470 : point 1488, « virage trop serré pour le train » au départ du
            -- chemin au rayon du plan 6,2 m, 6 min de calcul en boucle, obstacle parti) arracheuse : pas de chemin au
            -- rayon du plan -> un nouvel essai au rayon du véhicule (comme avant), une fois par calcul
            if h.rootRaised and not h.rootRetry then
                h.rootRetry = true
                print(string.format("[FP-Plan] %s : arracheuse : pas de chemin au rayon du plan, nouvel essai au rayon du véhicule",
                    tostring(self.vehicle.getName ~= nil and self.vehicle:getName() or "?")))
                begin(false)
                io.pfActive = true
                return "running"
            end
            -- [FP-FIN arracheuse-chemin-rayon-repli]
            return "none"
        end
        local pts = {}
        for _, p in ipairs(path) do
            pts[#pts + 1] = { x = p.x, z = p.z }
        end
        return pf.partialPath and "partial" or "ok", pts
    end
    return h
end

function GM:abort()
    if self.pfActive then
        local pf = self.vehicle.ad ~= nil and self.vehicle.ad.pathFinderModule or nil
        if pf ~= nil then
            pf.blockedZones = nil
            pf.fpArea = nil
            safe(pf.abort, pf)
        end
        self.pfActive = false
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

return GM
