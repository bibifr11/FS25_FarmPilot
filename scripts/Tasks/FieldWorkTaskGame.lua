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
GM.PROG_CAP_MS = 500         -- ms : plafond du niveau gardé tant que le capteur le redit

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
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldWorkTaskGame = fpp -- [morceau]
fpp.GM, fpp.F, fpp.TT, fpp.safe = GM, F, TT, safe -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskGamePose.lua", g_currentModDirectory)) -- position, taille et vitesse de l'ensemble -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskGameFront.lua", g_currentModDirectory)) -- obstacle devant, rayons et largeur -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskGameSide.lua", g_currentModDirectory)) -- obstacle sur les côtés -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskGameView.lua", g_currentModDirectory)) -- affichage des capteurs -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskGameObstacle.lua", g_currentModDirectory)) -- obstacle retenu et contournement -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskGameVine.lua", g_currentModDirectory)) -- capteurs et dévers dans la vigne -- [morceau]
return GM
