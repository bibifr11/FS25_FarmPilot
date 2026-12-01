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
    -- (29/11, Oxbo MKB-4TR, Fabien : « la coupe à l'avant ne suit pas la ligne ») récolteuse articulée sur chenilles :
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
-- (29/11, Oxbo MKB-4TR, Fabien : « les véhicules articulés ont beaucoup de mal en marche arrière ») machine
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
            if b ~= nil then
                local bx, _, bz = getWorldTranslation(b)
                local back = (bx - fx) * ux + (bz - fz) * uz
                fx, fz = fx + ux * back / 2, fz + uz * back / 2
            end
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
    local stored = AutoDrive.smootherDriving
    AutoDrive.smootherDriving = false
    AutoDrive.driveInDirection(v, dt, GM.STEER_LIMIT, GM.ACCEL, 0.2, 90, true, forward, lx, lz, math.max(0.5, kmh), 1)
    AutoDrive.smootherDriving = stored
end

function GM:hold(dt)
    local sdm = self.vehicle.ad.specialDrivingModule
    sdm:stopVehicle()
    sdm:update(dt)
end

-- ------------------------------------------------------------------------------------------------------------
-- Outil
-- ------------------------------------------------------------------------------------------------------------
function GM:prepareTool()
    TT.prepare(self.tools)
end

function GM:lowerTool()
    TT.lower(self.tools)
end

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
    return function(x, z)
        if GM.onField(io, x, z) == true then
            return true
        end
        return corridor ~= nil and corridor(x, z) == true
    end
end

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

function GM:obstacle(reverse)
    local ad = self.vehicle.ad
    if ad == nil then
        return nil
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
        if hit then
            local ox, oz, ux, uz = self:toolPose()
            local back = (self.geo ~= nil and self.geo.toolLen or 2) / 2 + GM.OBSTACLE_AHEAD
            if self:vinePlantsOnly(ox - ux * back, oz - uz * back, "arrière") then
                return nil
            end
            return { x = ox - ux * back, z = oz - uz * back, r = GM.OBSTACLE_RADIUS, what = "derrière" }
        end
        return nil
    end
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
function GM:planPath(ax, az, dx, dz, zones, mayCrossCrop)
    local pf = self.vehicle.ad.pathFinderModule
    local io = self
    local h = { done = false }
    pf:reset()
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
    pf:startPathPlanningTo({ x = ax, y = y, z = az }, { x = dx, z = dz })
    io.pfActive = true
    function h.update(_, dt)
        if not pf:hasFinished() then
            pf:update(dt)
            return "running"
        end
        pf.blockedZones = nil
        pf.fpArea = nil
        pf.fpSkipPlants = nil
        io.pfActive = false
        local path = pf:getPath()
        if path == nil or #path < 2 then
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

return GM
