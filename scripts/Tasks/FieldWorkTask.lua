-- ============================================================================================================
-- FarmPilot : FieldWorkTask.lua
-- Travail au champ par FarmPilot seul : la tâche qui conduit le plan du champ (FPPlan, FPManeuver) d'un tracteur
-- et de son outil de travail du sol, du premier point (ou du point de reprise) jusqu'au dernier.
-- 17/11/2026
--
-- Contrat (étape 3) :
--   FieldWorkTask:new(vehicle, plan, vehicleId, startIndex, opts)
--     opts = { onFinished = fn(vehicle), onBlocked = fn(vehicle, raison), onFuelLow = fn(vehicle), onEmpty = fn(vehicle) }
--     (+ facultatif : profile = FPToolProfile.read, islands = îlots du champ, outside = fn(x, z) bordure
--      praticable, workSpeed = km/h, io = véhicule simulé des tests)
--   task:getProgress() -> index du point visé dans plan.perVehicle[vehicleId].waypoints (sauvegarde ; repris tel
--     quel en startIndex)
--   task:pause() / task:resume() ; task:getState() -> "approche", "chemin", "calcul", "rang", "manoeuvre",
--     "recul", "liaison", "outil", "obstacle", "obstacle_demi_tour", "bloque", "pause", "carburant", "vide", "fin", "fini"
--
-- Règles appliquées :
-- - FarmPilot reste aux commandes du début à la fin : aucun passage de main ;
-- - départ / reprise : le point visé est rejoint aligné (ligne d'approche, plus longue pour un outil traîné, pour
--   qu'il soit droit quand il baisse) ; loin ou mal placé : chercheur de chemin de FarmPilot (au plus près, Strict,
--   jamais de repli qui lève le Strict) jusqu'au début de la ligne d'approche. Reprise dans une manœuvre ou une
--   liaison : on rejoint le début du rang suivant (une manœuvre n'est jamais rejouée à moitié) ; reprise dans un
--   rang : on rejoint le début du morceau en cours, outil baissé là (aucun manque, au plus un morceau refait) ;
-- - suivi : voir FieldWorkTaskFollow.lua (outil sur la ligne en travail, tracteur sur ses points en manœuvre,
--   reculs du plan en marche arrière, outil traîné guidé par l'angle d'attelage, en ligne ou en courbe) ;
-- - recul d'un outil traîné : recherche d'alignement avant (avance droite jusqu'à un attelage < ALIGN_HITCH, sans
--   sortir du champ) ; angle d'attelage au-delà de HITCH_STOP (mise en portefeuille) : arrêt, avance pour se
--   réaligner, puis le recul reprend ; écart de l'outil au point visé tracé à la fin de chaque recul ;
-- - outil (FieldWorkTaskTool.lua) : baissé (déplié, en route) en avance de lowerTime x vitesse avant le point de
--   baisse ; pas encore prêt au début du rang : ralentit puis s'arrête au point, jamais de travail à moitié ;
--   relevé au point de levée ; jamais de recul outil baissé ; charrue retournée outil levé, côté travaillé selon le
--   rang précédent ; (18/11) baisse du plan suivie d'un recul (demi-tour-recul) : reportée au bout du recul, au
--   début du rang (FieldWorkTaskFollow.lowerAfterReverse), aussi après une manœuvre recalculée ;
-- - obstacle (FieldWorkTaskObstacle.lua) : arrêt, attente ~10 s, reprise exacte s'il part ; sinon manœuvre
--   recalculée avec l'obstacle en îlot, sinon chemin au plus près, sinon recul sur son tracé, sinon reste sur place
--   (« Obstacle au demi-tour ») et réessaie ; jamais de culture debout, jamais le champ voisin ;
-- - carburant sous FUEL_LOW (FieldWorkTaskFuel.lua) : jamais en pleine manœuvre (pas de baisse en attendant) ;
--   arrêt au point, outil levé, véhicule arrêté, puis opts.onFuelLow(vehicle) une fois ; getProgress = ce point ;
-- - cuve vide (semence, engrais choisi, produit du pulvé ou de l'épandeur) : jamais en pleine manœuvre (la manœuvre
--   finit, arrêt avant de baisser au début de la ligne suivante) ; sur une ligne : arrêt au point même ; outil
--   levé, véhicule arrêté, puis opts.onEmpty(vehicle) une fois ; getProgress = point où le travail s'est arrêté ;
-- - fin : dernier point, outil relevé, opts.onFinished(vehicle) une fois ;
-- - pause / reprise sans perdre le point ; véhicule déplacé pendant la pause : on rejoint le point ;
-- - journal [FP-Plan] (traces privées) : départ, chaque rang (longueur, écart latéral max et moyen de l'outil,
--   vitesse), chaque manœuvre (nom, reculs, durée), chaque baisse / levée (position, vitesse, avance), obstacles,
--   carburant, fin.
--
-- - (17/11, champ 7) ligne d'approche jamais dehors, début décalé pour un outil traîné sans place, chemin direct ou
--   chercheur limité au champ + bordure, liaison d'un outil traîné remplacée : FieldWorkTaskApproach.lua ;
-- - (17/11, 2e essai champ 7) obstacle revu au même endroit = fixe, outil en biais aligné avant une manœuvre
--   recalculée : FieldWorkTaskStuck.lua ; vitesse de travail (limite de l'outil, régulateur, sinon 15 km/h) :
--   FieldWorkTaskSpeed.lua ; bordure surveillée sur le tracteur et sur un outil derrière lui (toolWatched) ;
--
-- - (18/11, essai épandeur traîné) outil replié au départ : dépli puis géométrie relue (FieldWorkTaskUnfold.lua) ;
--   chaque arrêt dit pourquoi, trace [FP-Plan] et HUD (FieldWorkTaskWait.lua) ; levée jamais attendue sans fin
--   (toolRaised) ; baisse forcée manquée dite au journal (nextLowerPoint) ;
--
-- Branché par : AutonomousFieldWork*.lua (ADFieldWorkMode) ; fichiers chargés dans l'ordre FieldWorkTaskFollow,
-- FieldWorkTask, FieldWorkTaskObstacle, FieldWorkTaskApproach, FieldWorkTaskStuck, FieldWorkTaskFuel,
-- FieldWorkTaskTool, FieldWorkTaskGame, FieldWorkTaskSpeed, FieldWorkTaskUnfold, FieldWorkTaskWait,
-- FieldWorkTaskDraw (après AbstractTask et FieldPlan).
-- ============================================================================================================

FieldWorkTask = ADInheritsFrom(AbstractTask)

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FieldWorkTask.APPROACH_MIN = 6          -- m de ligne d'approche (tracteur) au moins, outil porté
FieldWorkTask.APPROACH_TRAILED_K = 4    -- outil traîné : APPROACH_TRAILED_K x (attelage + timon) + 2 m, au moins... (17/11 : 4, champ 7)
FieldWorkTask.APPROACH_TRAILED_MIN = 12 -- ... ça
FieldWorkTask.APPROACH_SHORT = 4        -- m : ligne d'approche raccourcie au plus jusqu'à ça (début hors du champ)
FieldWorkTask.ON_LINE_ANGLE = math.rad(10)   -- tracteur (et outil traîné) dans l'axe à moins de ça
FieldWorkTask.ON_LINE_LATERAL = 1.0     -- m : tracteur à moins de ça de la ligne = déjà dessus
FieldWorkTask.ENTRY_GO_ANGLE = math.rad(35) -- (26/11) passe d'entrée : départ tout droit si la machine est à moins de ça de l'axe...
FieldWorkTask.ENTRY_GO_SIDE = 3.0     -- ... à moins de ça de côté...
FieldWorkTask.ANGLE_BACK_ENOUGH = 0.6 -- [FP ventor-angle-courbe] part du recul de l'angle à partir de laquelle il peut s'arrêter au bord
FieldWorkTask.LONG_FRONT = 9.6 -- [FP ventor-entree] m : arracheuse dont la coupe est au moins aussi loin devant le point de conduite (Ventor 4150 : 10,2 ; Varitron 470 : 6,2, inchangée)
FieldWorkTask.ROOT_WIDE_ANGLE = math.rad(45) -- [FP ventor-depart-entree] degres de biais admis au départ du dégagement d'entrée d'une arracheuse, après un trajet refusé
FieldWorkTask.ROOT_LOWER_SIDE_K = 1.5 -- [FP ventor-baisse-entree] écart de côté admis à la baisse du dégagement d'entrée (x largeur)
FieldWorkTask.ROOT_LOWER_ANGLE = math.rad(45) -- [FP ventor-baisse-entree] biais admis à la baisse du dégagement d'entrée
FieldWorkTask.ROOT_LOWER_SLOW = 20 -- [FP ventor-baisse-entree] m avant le point de baisse du dégagement roulés à la vitesse de travail
FieldWorkTask.ENTRY_GO_BEFORE = 12    -- ... au plus ça avant le bord du champ...
FieldWorkTask.ENTRY_GO_AFTER = 6      -- ... ou au plus ça après
FieldWorkTask.ON_LINE_ROOM = 3          -- m de ligne au moins devant le tracteur
FieldWorkTask.MERGE_LATERAL = 4.0       -- (19/11, 1.1.5.9) m : rejoindre la ligne en avançant si le tracteur est à moins de ça d'elle...
FieldWorkTask.MERGE_ANGLE = math.rad(35) -- ... à moins de ça de son axe...
FieldWorkTask.MERGE_K = 4               -- ... et le point visé au moins à MERGE_K x écart + MERGE_MIN m devant
FieldWorkTask.MERGE_MIN = 6
FieldWorkTask.RESUME_BACK = 3           -- reprise sur place : morceaux cherchés avant le point visé
FieldWorkTask.RESUME_AHEAD = 15         -- et après lui (outil déjà passé plus loin sur le rang)
FieldWorkTask.ROOT_GO_BEFORE = 10       -- [FP arracheuse-saut-points] m : arracheuse, coupe dans l'axe au plus ça avant le morceau visé
FieldWorkTask.NEAR_PATH = 1.5           -- m : reprise sur place si le point suivi est à moins de ça de son tracé
FieldWorkTask.LOWER_MIN = 1.0           -- m : baisse commandée au moins à ça du point de baisse
FieldWorkTask.LOWER_EXTRA = 0.5         -- m ajoutés à l'avance (lowerTime x vitesse)
FieldWorkTask.LOWER_SIDE = 3.0          -- m : outil traîné à moins de ça (ou LOWER_SIDE_K x largeur) de la ligne pour baisser (17/11 : 0,75 x largeur, l'épandeur de 18 m baissait à 8 m de la ligne)
FieldWorkTask.LOWER_SIDE_K = 0.15
FieldWorkTask.CATCHUP_ANGLE_HARVEST = math.rad(30) -- (22/11) récolte : rattrapage jusqu'à ce cap
FieldWorkTask.CATCHUP_ANGLE = math.rad(15) -- (18/11) baisse de rattrapage : outil dans l'axe du morceau à moins de ça
FieldWorkTask.LOWER_ANGLE_HARVEST = math.rad(30) -- (28/11) récolte, coupe portée : baisse au début du rang seulement à moins de ce cap
FieldWorkTask.LOWER_PATH = 30.0          -- m : chemin du plan restant jusqu'au point de baisse au plus (17/11 : ampoule-recul, outil baissé au bout du recul puis toute la boucle baissée)
FieldWorkTask.LOWER_BEHIND = 15 -- m au plus entre une baisse au bout d'un recul déjà dépassée et le point suivi
FieldWorkTask.LOWER_STOP = 0.3          -- m : outil pas prêt à moins de ça du début du rang = arrêt
FieldWorkTask.LOWER_SLOW = 2.0          -- km/h par m restant quand l'outil n'est pas encore prêt
FieldWorkTask.VINE_READY_EXTRA = 500    -- ms : vigne, attente après le temps de baisse avant d'entrer dans le rang
FieldWorkTask.TOOL_TIMEOUT = 4000       -- ms au moins d'attente de l'outil (3 x lowerTime sinon) avant de passer outre
FieldWorkTask.RAISE_SHORT_EXTRA = 500   -- ms : outil que le jeu ne dit jamais relevé, attente lowerTime + ça (18/11)
FieldWorkTask.STOPPED_KMH = 0.3         -- km/h : arrêté
-- [FP-DEBUT Fin-troncon-immobile] (5/12, champ 77 7R + Imants, vigne 249 207 V + Mercury : vitesse lue figée à 1,4 / 0,6 km/h,
-- machine immobile, bout de tronçon jamais fini) arrêté aussi quand la position ne bouge plus pendant STILL_MS
FieldWorkTask.STILL_MS = 1000           -- ms immobile = arrêté (bout de tronçon)
FieldWorkTask.STILL_DIST = 0.05         -- m : déplacement en dessous = immobile
-- [FP-FIN Fin-troncon-immobile]
FieldWorkTask.SETTLE = 3                -- m de rang avant de compter l'écart « établi » (entrée du rang)
FieldWorkTask.STUCK_TIME = 15000        -- ms sans avancer (sans arrêt demandé) = obstacle
FieldWorkTask.FUEL_LOW = 0.05           -- part du réservoir
FieldWorkTask.FUEL_CHECK = 1000         -- ms entre deux lectures du carburant (et de la cuve)
FieldWorkTask.PAUSE_MOVED = 1.5         -- m : déplacé pendant la pause = on rejoint le point
FieldWorkTask.PAUSE_TURNED = math.rad(15)
FieldWorkTask.ALIGN_HITCH = math.rad(3) -- recherche d'alignement : angle d'attelage visé avant un recul
FieldWorkTask.ALIGN_K = 4               -- m d'avance au plus par m d'attelage (h + L)
FieldWorkTask.ALIGN_MIN = 2             -- m : moins de place devant = recul sans alignement
FieldWorkTask.ALIGN_FRONT = 3           -- m devant le tracteur qui doivent rester sur le champ
FieldWorkTask.Y_CURVE_MIN = 0.05        -- [FP Vigne-Y 1.6.5.8] 1/m : recul plus courbé que ça au départ = recul braqué prévu
FieldWorkTask.PLAN_TIMEOUT = 60000      -- ms de calcul du chercheur de chemin au plus
FieldWorkTask.MAX_DEVIATION = 3         -- m d'écart au tracé au-delà desquels la conduite s'arrête (hors chemin)
FieldWorkTask.INNER_LOST = 6            -- m : virage d'un angle rentrant d'arracheuse, écart au chemin au plus
FieldWorkTask.OFF_PLAN = 10             -- m : rang, fourrière ou manœuvre du plan, outil (ou tracteur) plus loin que ça de la ligne = arrêt, on rejoint la suite du plan

local F = FieldWorkTaskFollow
local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt

local function log(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    local text = "[FP-Plan] " .. (ok and s or tostring(fmt))
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(text)
    end
    if FieldWorkTask.ECHO then
        print(text)
    end
end
FieldWorkTask.log = log

-- ------------------------------------------------------------------------------------------------------------
-- Création
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:new(vehicle, plan, vehicleId, startIndex, opts)
    local o = FieldWorkTask:create()
    o.taskType = "FieldWorkTask"
    o.vehicle = vehicle
    o.plan = plan
    o.vehicleId = vehicleId
    o.opts = opts or {}
    local pv = plan ~= nil and plan.perVehicle ~= nil and plan.perVehicle[vehicleId] or nil
    o.wps = pv ~= nil and pv.waypoints or {}
    o.an = F.analyse(o.wps)
    if (o.an.cuspFixed or 0) > 0 then -- [FP arracheuse-bande-rebroussement]
        log("%s : passes d'entrée : %d début(s) de bande remis en fin de recul (point noté en marche avant derrière la machine)",
            tostring(vehicle ~= nil and vehicle.getName ~= nil and vehicle:getName() or vehicleId), o.an.cuspFixed)
    end
    o.startIndex = math.max(1, math.min(tonumber(startIndex) or 1, math.max(1, #o.wps)))
    o.idx = math.max(2, o.startIndex)
    o.io = o.opts.io
    o.state = "start"
    o.queue = {}
    o.leg = nil
    o.toolCmd = "up"
    o.obstacleZones = {}
    o.maneuverChecked = {}
    o.obstacleCache = {} -- (23/11, 1.2.5.0) sondes poteaux/arbres des demi-tours calculés sur place
    o.stats = { rows = 0, maneuvers = 0, reverseM = 0, lowers = 0, raises = 0, obstacles = 0, startTime = nil, workM = 0, aligns = 0, invalid = 0,
        reverseEnds = {} }
    return o
end

function FieldWorkTask:setUp()
    if self.io == nil and FieldWorkTaskGame ~= nil then
        self.io = FieldWorkTaskGame.new(self.vehicle, self.opts)
    end
    -- contour du champ pour les contrôles « sur le champ » du lien avec le jeu
    if self.io.boundary == nil and self.plan ~= nil then
        self.io.boundary = self.plan.boundary
    end
    self.geo = self.io:geometry(self.opts.profile)
    -- [FP-DEBUT arracheuse-coupe-dirige] (19/12, champ 56, Varitron 470 : coupe à 5 m de la ligne au 1er tour, tracteur
    -- sur la ligne) arracheuse : la COUPE dirige sur tout le plan en avant (rangs, fourrières, manœuvres), jamais les
    -- points tracteur ; en arrière : inchangé
    if self.opts.vineRows == nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
        and ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        self.geo.cutLeads = true
        log("%s : arracheuse : la coupe dirige sur tout le plan en avant (manœuvres comprises), points tracteur seulement en recul", self:name())
    end
    -- [FP-FIN arracheuse-coupe-dirige]
    self:vineCenterTractor("départ")
    self.timer = 0
    self.stats.startTime = self.io:now()
    local g = self.geo
    log("%s : travail au champ, %d points, départ au point %d/%d, outil %s %.1f m (%s, h %.1f L %.1f), outil à %.1f m derrière, décalé de %.1f m, baisse %.1f s, empattement %.1f m",
        self:name(), #self.wps, self.startIndex, #self.wps, tostring(g.label or "?"), g.width or 0, g.trailed and "traîné" or "porté", g.h or 0,
        g.L or 0, g.behind, g.gx, g.lowerTime or 0, g.wheelBase or 0)
    if #self.wps < 2 then
        log("%s : plan vide, rien à faire", self:name())
        self:finishPlan()
        return
    end
    if self.boomUnfoldLater ~= nil and self:boomUnfoldLater() then -- (28/11) bras repliés tant qu'ils toucheraient le bord, voir FieldWorkTaskUnfold.lua
        self:startJoin(self:joinIndexFrom(self.idx), nil, self.startIndex > 1 and "reprise" or "départ")
        return
    end
    self.io:prepareTool()
    if self.startUnfold ~= nil and self:startUnfold() then return end
    self:vineStartToolOn() -- (18/11) outil replié au départ : dépli, puis géométrie relue, voir FieldWorkTaskUnfold.lua
    self:startJoin(self:joinIndexFrom(self.idx), nil, self.startIndex > 1 and "reprise" or "départ")
end

-- raison d'un arrêt pour la trace et le HUD (18/11) ; remplacée par FieldWorkTaskWait.lua
function FieldWorkTask:noteWait(_) end

function FieldWorkTask:name()
    if self.io ~= nil and self.io.name ~= nil then
        return self.io:name()
    end
    return tostring(self.vehicleId)
end

function FieldWorkTask:setState(state)
    if self.state ~= state then
        self.state = state
        self.stateTime = self.io:now()
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Contrat
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:getProgress()
    return math.min(self.idx, #self.wps)
end

function FieldWorkTask:pause()
    if self.state == "pause" or self.state == "fini" then
        return
    end
    self.pausedFrom = self.state
    local x, z, hx, hz = self.io:tractorPose()
    self.pausePose = { x = x, z = z, hx = hx, hz = hz }
    self:setState("pause")
    log("%s : pause au point %d", self:name(), self.idx)
end

function FieldWorkTask:resume()
    if self.state ~= "pause" then
        return
    end
    local x, z, hx, hz = self.io:tractorPose()
    local p = self.pausePose
    local moved = sqrt((x - p.x) ^ 2 + (z - p.z) ^ 2)
    local turned = abs(F.angle(p.hx, p.hz, hx, hz))
    self.state = self.pausedFrom or "rang"
    self.pausedFrom = nil
    if moved > FieldWorkTask.PAUSE_MOVED or turned > FieldWorkTask.PAUSE_TURNED then
        log("%s : reprise après pause, véhicule déplacé (%.1f m, %.0f°) : on rejoint le point %d", self:name(), moved, math.deg(turned), self.idx)
        self:resetDriving()
        self:startJoin(self:joinIndexFrom(self.idx), self.obstacleZones, "reprise après pause")
    else
        log("%s : reprise après pause au point %d", self:name(), self.idx)
    end
end

function FieldWorkTask:getState()
    return self.state
end

FieldWorkTask.CLEARING_TEXT = "Calcul en cours pour dégagement" -- [FP alerte-vraiment-bloque]

function FieldWorkTask:getInfoText()
    -- [FP alerte-vraiment-bloque] message d'obstacle seulement si la machine ne bouge plus
    if (self.state == "obstacle_demi_tour" or self.state == "bloque") and self.blockedReal == false then
        return FieldWorkTask.CLEARING_TEXT
    end
    if self.state == "obstacle_demi_tour" then
        return "Obstacle au demi-tour"
    elseif self.state == "bloque" then
        return "Obstacle"
    end
    return nil
end

-- [FP-DEBUT Temps-restant 1.6.6.8] ligne du haut de l'ATH : « 295/1132 - Reste 1 h 12 - 74 % »
-- Temps restant = longueur du plan qui reste / vitesse moyenne mesurée depuis le départ ou la reprise (demi-tours et
-- arrêts compris ; hors pause, plein, attente de remplissage, calcul et dépli) ; vitesse de travail tant que la mesure
-- est trop courte. % restant = longueur qui reste / longueur du plan. Texte refait toutes les 5 s seulement.
FieldWorkTask.ETA_REFRESH = 5000 -- ms
FieldWorkTask.ETA_MIN_TIME = 60  -- s de mesure avant de prendre la vitesse moyenne
FieldWorkTask.ETA_MIN_DIST = 50  -- m parcourus sur le plan avant de prendre la vitesse moyenne
FieldWorkTask.ETA_IDLE = { pause = true, carburant = true, fini = true, vide = true, calcul = true, fin = true, depli = true }

-- longueurs cumulées du plan (calculées une fois)
function FieldWorkTask:etaCum()
    if self.etaCumWps ~= self.wps then
        local cum, d = { 0 }, 0
        for i = 2, #self.wps do
            local a, b = self.wps[i - 1], self.wps[i]
            if a.x ~= nil and a.z ~= nil and b.x ~= nil and b.z ~= nil then
                d = d + sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
            end
            cum[i] = d
        end
        self.etaCumTab, self.etaCumWps = cum, self.wps
    end
    return self.etaCumTab
end

-- temps de travail mesuré (appelé par update)
function FieldWorkTask:etaTick(dt)
    if FieldWorkTask.ETA_IDLE[self.state] or #self.wps < 2 then
        return
    end
    local i = min(self.idx, #self.wps)
    if self.etaFrom == nil or i < self.etaFrom then
        self.etaFrom, self.etaRun = i, 0
    end
    self.etaRun = self.etaRun + (tonumber(dt) or 0) / 1000
end

function FieldWorkTask:etaText()
    local n = #self.wps
    local now = self.io ~= nil and self.io.now ~= nil and self.io:now() or 0
    if self.etaStr ~= nil and now - (self.etaAt or 0) < FieldWorkTask.ETA_REFRESH then
        return self.etaStr
    end
    local cum = n >= 2 and self:etaCum() or nil
    local total = cum ~= nil and cum[n] or 0
    if total <= 0 then
        return nil
    end
    local i = min(self.idx, n)
    local left = max(0, total - (cum[i] or 0))
    local done = self.etaFrom ~= nil and max(0, (cum[i] or 0) - (cum[self.etaFrom] or 0)) or 0
    local mps, how
    if (self.etaRun or 0) >= FieldWorkTask.ETA_MIN_TIME and done >= FieldWorkTask.ETA_MIN_DIST then
        mps, how = done / self.etaRun, "moyenne mesurée"
    else
        local kmh = self.workSpeed ~= nil and tonumber(self:workSpeed()) or nil
        mps, how = (kmh ~= nil and kmh > 0 and kmh or 10) / 3.6, "vitesse de travail"
    end
    local mins = math.ceil(left / max(mps, 0.3) / 60)
    local t = mins >= 60 and string.format("%d h %02d", math.floor(mins / 60), mins % 60) or string.format("%d min", mins)
    local text = string.format("Reste %s - %d %%", t, math.floor(left / total * 100 + 0.5))
    if text ~= self.etaStr then
        log("%s : %s (point %d/%d, %.0f m sur %.0f m, %.1f km/h %s, %.0f s mesurées)", self:name(), text, i, n, left, total,
            mps * 3.6, how, self.etaRun or 0)
    end
    self.etaStr, self.etaAt = text, now
    return text
end
-- [FP-FIN Temps-restant 1.6.6.8]

function FieldWorkTask:getI18nInfo()
    if self.state == "calcul" then
        return self:getPlanningI18n()
    end
    local eta = self:etaText() -- [FP Temps-restant 1.6.6.8]
    return string.format("%d/%d", math.min(self.idx, #self.wps), #self.wps) .. (eta ~= nil and (" - " .. eta) or "")
end

-- arrêt par le mode (bouton, fin, carburant), y compris depuis un rappel appelé dans update : rien n'est remis à
-- nil, getProgress reste lisible
function FieldWorkTask:abort()
    if self.aborted then
        return
    end
    self.aborted = true
    log("%s : tâche arrêtée au point %d (%s)", self:name(), math.min(self.idx, #self.wps), tostring(self.state))
    if self.io ~= nil and self.io.abort ~= nil then
        pcall(self.io.abort, self.io)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Fin du plan
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:finishPlan()
    self:setState("fin")
end

function FieldWorkTask:updateEnd(dt)
    self.io:hold(dt)
    if self.toolCmd == "down" then
        self:toolUp("fin du plan", #self.wps)
    end
    if not self:toolRaised() then
        self:noteWait("fin du plan : levée de l'outil")
        return
    end
    self:setState("fini")
    self.idx = #self.wps
    local st = self.stats
    log("%s : plan fini en %.0f s : %d rang(s) (%.0f m travaillés, écart établi max %.2f m), %d manœuvre(s) (%.0f m en recul), %d baisse(s), %d levée(s), %d obstacle(s)",
        self:name(), (self.io:now() - (st.startTime or 0)) / 1000, st.rows, st.workM, st.maxLateral or 0, st.maneuvers, st.reverseM, st.lowers, st.raises,
        st.obstacles)
    self.io:finishTool()
    -- rappel en dernier : le mode peut arrêter la tâche (abort) depuis ce rappel
    if self.opts.onFinished ~= nil and not self.finishedCalled then
        self.finishedCalled = true
        self.opts.onFinished(self.vehicle)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Carburant
-- ------------------------------------------------------------------------------------------------------------
-- en manœuvre (ou en recul) : on attend la fin de la manœuvre
function FieldWorkTask:inManeuver()
    local leg = self.leg or self.queue[1]
    if leg == nil then
        -- entre deux tronçons : le prochain point du plan dit si l'on est dans une manœuvre
        local w = self.wps[self.idx]
        return w ~= nil and (w.reverse == true or (F.isManeuverPoint(w) and not self.an.down[self.idx - 1]))
    end
    if leg.reverse then
        return true
    end
    if leg.virtual then
        return leg.label ~= "chemin" and leg.label ~= "approche"
    end
    return leg.mode ~= "tool" and leg.kind ~= "link"
end

-- checkFuel / updateFuel : FieldWorkTaskFuel.lua

-- cuve vide : hors manœuvre, arrêt au point (outil levé), puis rappel une fois véhicule arrêté
function FieldWorkTask:checkEmpty(dt)
    if self.emptyCalled or self.io.tankEmpty == nil then
        return false
    end
    self.tankTimer = (self.tankTimer or 0) + dt
    if self.tankTimer < FieldWorkTask.FUEL_CHECK and not self.emptyPending then
        return false
    end
    self.tankTimer = 0
    local empty, what = self.io:tankEmpty()
    if not empty then
        return false
    end
    if self:inManeuver() then
        if not self.emptyPending then
            -- pas de baisse en attendant : arrêt avant le début de la ligne suivante
            self.emptyPending = true
            log("%s : cuve vide (%s) pendant une manœuvre : arrêt après la manœuvre", self:name(), tostring(what))
        end
        return false
    end
    self.emptyAt = math.min(self.idx, #self.wps)
    log("%s : cuve vide (%s) : arrêt au point %d, outil levé", self:name(), tostring(what), self.emptyAt)
    if self.toolCmd == "down" then
        self:toolUp("cuve vide", self.idx)
    end
    self.leg = nil
    self.queue = {}
    self:setState("vide")
    self.io:hold(dt)
    return true
end

function FieldWorkTask:updateEmpty(dt)
    self.io:hold(dt)
    if self.emptyCalled then
        return
    end
    if abs(self.io:speed()) > FieldWorkTask.STOPPED_KMH or not self:toolRaised() then
        return
    end
    self.emptyCalled = true
    self.idx = self.emptyAt or self.idx
    log("%s : arrêté, outil levé : cuve vide signalée, reprise au point %d", self:name(), self:getProgress())
    -- rappel en dernier : le mode arrête la tâche (abort) depuis ce rappel
    if self.opts.onEmpty ~= nil then
        self.opts.onEmpty(self.vehicle)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- À chaque image
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:update(dt)
    if FieldWorkTaskDraw ~= nil then FieldWorkTaskDraw.track(self) end -- (17/11) trajet dessiné devant le véhicule, voir FieldWorkTaskDraw.lua
    if self.aborted then
        return
    end
    if self.io ~= nil and self.io.sensorShow ~= nil then pcall(self.io.sensorShow, self.io) end -- [FP Capteurs-toujours-affiches]
    if self.geo == nil then
        self:setUp()
    end
    self:etaTick(dt) -- [FP Temps-restant 1.6.6.8]
    local st = self.state
    if st == "vide" then
        self:updateEmpty(dt)
        return
    end
    if st == "carburant" and self.updateFuel ~= nil then self:updateFuel(dt) return end -- (17/11) arrêt pour le plein, voir FieldWorkTaskFuel.lua
    if st == "pause" or st == "carburant" or st == "fini" then
        self.io:hold(dt)
        return
    end
    if st == "fin" then
        self:updateEnd(dt)
        return
    end
    if st == "calcul" then
        self:updatePlanning(dt)
        return
    end
    if st == "depli" and self.updateUnfold ~= nil then self:updateUnfold(dt) return end
    if self.unfoldLater and self.checkBoomUnfold ~= nil and self:checkBoomUnfold(dt) then return end -- (28/11) bras dépliés dès qu'ils ont la place -- (18/11) dépli de l'outil au départ, voir FieldWorkTaskUnfold.lua
    if self.vineCalc ~= nil and self.vineCalcStep ~= nil then -- [FP Vigne-demi-tour-etale] calcul en cours : arrêté
        self.io:hold(dt)
        self:vineCalcStep()
        return
    end
    if self.turnCalc ~= nil then -- [FP angles-toutes-machines] manœuvre en cours de calcul : arrêté
        self.io:hold(dt)
        self:turnCalcStep()
        return
    end
    if st == "obstacle" or st == "obstacle_demi_tour" or st == "bloque" then
        self:updateObstacle(dt)
        return
    end
    -- (1.3.7.8) outil levé hors rang : une trace par seconde de l'attelage (le suivi traîné ne trace qu'outil baissé)
    if self.toolCmd ~= "down" and (st == "chemin" or st == "approche" or st == "manoeuvre") and self.io.trainTrace ~= nil then
        local now = self.io.now ~= nil and self.io:now() or 0
        if now - (self.trainLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
            self.trainLogAt = now
            local ok, txt = pcall(self.io.trainTrace, self.io)
            if ok and txt ~= nil and txt ~= "" then
                log("%s : %s point %d : %s", self:name(), st, self.idx or 0, txt)
            end
        end
    end
    if self:checkFuel(dt) then
        return
    end
    if self:checkEmpty(dt) then
        return
    end
    if self.leg == nil then
        if #self.queue > 0 then
            self:startLeg(table.remove(self.queue, 1))
        elseif self.idx > #self.wps then
            self:finishPlan()
            self.io:hold(dt)
            return
        else
            local leg = F.buildLeg(self.wps, self.an, self.idx, self.geo)
            if leg == nil then
                self:finishPlan()
                self.io:hold(dt)
                return
            end
            if self:replaceLink(leg) then return end -- (17/11) liaison vers une ligne, outil traîné : chemin + ligne d'approche, voir FieldWorkTaskApproach.lua
            -- manœuvre du plan invalide ou hors du champ : jamais conduite telle quelle
            local replaced, short = self:checkManeuver(leg)
            if replaced then
                self.io:hold(dt)
                return
            end
            if short ~= nil then
                leg = short -- (21/11, 1.1.9.3) passe récoltée jusqu'au coin invalide
            end
            self:startLeg(leg)
        end
    end
    -- (01/12) vigne : tracteur aligné dans l'axe du rang avant le premier piquet, sinon redressement sur place
    if self.vineAlign ~= nil or self:vineGate() then
        self:vineAlignTick(dt)
        return
    end
    -- obstacle devant (ou derrière en recul)
    local o = self.io:obstacle(self.leg.reverse)
    if o ~= nil and o.vinePlants and not self:vinePathHitsRow() then
        -- (01/12, 1.5.3.4 vigne 249 : repositionnement pendant l'approche, pieds des rangs voisins vus en tournant)
        -- trajet des prochains mètres sur aucun rang : les pieds vus sont à côté, il continue
        local now = self.io:now()
        if now - (self.vineSideLogAt or -1e9) >= 10000 then
            self.vineSideLogAt = now
            log("%s : vigne : pieds de vigne vus en (%.1f, %.1f), trajet libre de tout rang : il continue", self:name(), o.x, o.z)
        end
        o = nil
    end
    if o ~= nil and o.vinePlants then
        -- (01/12) vigne : pieds de vigne sur le trajet, tracteur pas dans l'axe d'un couloir : il se repositionne
        self.io:hold(dt)
        local i
        if self.leg.virtual and self.joinIdx ~= nil and self.an.down[self.joinIdx - 1] then
            i = self.joinIdx - 1 -- reprise au milieu d'un couloir : ce couloir, pas le suivant
        else
            i = self:nextLowerPoint()
        end
        self:vineReposition(i, string.format("pieds de vigne sur le trajet en (%.1f, %.1f), tracteur pas aligné", o.x, o.z))
        return
    end
    if o ~= nil then
        self.io:hold(dt)
        self:onObstacle(o)
        return
    end
    if self.angleAhead ~= nil then -- [FP angles-toutes-machines] prochain angle préparé en roulant
        self:angleAhead()
    end
    self:driveLeg(dt)
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldWorkTask = fpp -- [morceau]
fpp.F, fpp.log = F, log -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskJoin.lua", g_currentModDirectory)) -- rejoindre le rang -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskLeg.lua", g_currentModDirectory)) -- début et fin de chaque morceau de parcours -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskLower.lua", g_currentModDirectory)) -- baisse et levée de l'outil -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskLegSpeed.lua", g_currentModDirectory)) -- vitesse et place devant -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskDrive.lua", g_currentModDirectory)) -- conduite d'un morceau de parcours -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskSteer.lua", g_currentModDirectory)) -- direction, outil traîné et virage intérieur -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskReverse.lua", g_currentModDirectory)) -- marche arrière jusqu'au cap -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskVine.lua", g_currentModDirectory)) -- conduite dans la vigne -- [morceau]
return FieldWorkTask
