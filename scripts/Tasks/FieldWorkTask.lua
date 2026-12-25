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
-- Rejoindre un point du plan
-- ------------------------------------------------------------------------------------------------------------
-- morceau k (de k - 1 à k) d'où repartir : un morceau travaillé (ou la ligne qui mène à une baisse) ; dans une
-- manœuvre, une liaison ou un recul : le début du rang suivant ; nil = plus rien à faire
function FieldWorkTask:joinIndexFrom(k)
    local n = #self.wps
    k = math.max(2, math.min(k, n))
    local rev, mode, work = F.segmentMode(self.wps, self.an, k, self.geo.trailed)
    if not rev and mode == "tool" and work then
        return k
    end
    local L = self.an.nextLower[k - 1]
    if L == nil then
        return nil
    end
    return math.min(L + 1, n)
end

-- longueur droite (tracteur) de la ligne d'approche
function FieldWorkTask:approachLength()
    local g = self.geo
    if g.trailed then
        return max(FieldWorkTask.APPROACH_TRAILED_MIN, FieldWorkTask.APPROACH_TRAILED_K * ((g.h or 0) + (g.L or 0)) + 2)
    end
    return max(FieldWorkTask.APPROACH_MIN, g.behind + 2)
end

-- pose voulue au départ du morceau j : outil en wps[j - 1], dans l'axe du morceau ; tracteur (tx, tz)
function FieldWorkTask:joinPose(j)
    local a, b = self.wps[j - 1], self.wps[j]
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    local lx, lz = F.left(dx, dz)
    local g = self.geo
    local tx, tz = a.x + dx * g.behind - lx * g.gx, a.z + dz * g.behind - lz * g.gx
    return { qx = a.x, qz = a.z, dx = dx, dz = dz, tx = tx, tz = tz }
end

function FieldWorkTask:resetDriving()
    self.leg = nil
    self.queue = {}
    self.joinIdx = nil
    self.forceLower = nil
    self.hereLower = nil -- [FP ventor-reprise-sur-place]
    self.lowerTarget = nil
end

-- (24/11, 1.2.8.8) garde-fou : jamais un morceau outil baissé sauté sans le dire. Saut en avant de from à j : les
-- morceaux travaillés laissés sont écrits au journal et notés pour la fin de la part (opts.onShiftSkip, un seul
-- bout gardé, voir AutonomousFieldWorkHeadFirst.lua)
FieldWorkTask.SKIP_NOTE_MIN = 2 -- morceaux travaillés laissés au moins pour le noter
function FieldWorkTask:noteSkippedWork(from, j, why)
    if from == nil or j == nil or j <= from + 1 or self.an == nil or self.an.down == nil then
        return
    end
    local first, last, count = nil, nil, 0
    for k = math.max(1, from - 1), j - 2 do
        if self.an.down[k] then
            first = first or k
            last = k
            count = count + 1
        end
    end
    if count < FieldWorkTask.SKIP_NOTE_MIN then
        return
    end
    log("%s : %s : %d morceau(x) outil baissé laissé(s) (points %d à %d)", self:name(), tostring(why), count, first, last + 1)
    if self.opts ~= nil and self.opts.onShiftSkip ~= nil then
        pcall(self.opts.onShiftSkip, self.vehicle, first, last + 1)
    end
end

-- rejoindre le morceau j ; zones = obstacles à éviter ; why = journal ; back = longueur imposée de la ligne d'approche
function FieldWorkTask:startJoin(j, zones, why, back)
    if self.entryBackFrom == nil then -- passe d'entrée rejointe plus loin puis refaite depuis le bord : rien de laissé
        self:noteSkippedWork(self.idx, j, why)
    end
    self:resetDriving()
    if j == nil then
        log("%s : %s : plus rien à travailler après le point %d", self:name(), tostring(why), self.idx)
        self.idx = #self.wps + 1
        self:setState("fin")
        return
    end
    -- ligne d'approche : tout l'attelage sur le champ ou sa bordure, outil traîné assez long sinon début décalé
    -- (17/11, champ 7), voir FieldWorkTaskApproach.lua
    local pose
    self.joinWhy = why -- (28/11) départ / reprise : pas de place de virage gardée, voir T:arriveReserve
    j, pose, back = self:fitApproach(j, back)
    self.joinWhy = nil
    -- [FP-DEBUT Vigne-reprise-axe-tracteur]
    -- (5/12, vigne 249, Fendt 207 + Mercury traîné : « décalé de -0.7 m », reprise « à côté de la ligne du point 6
    -- (0.8 m de côté) : rejoint en avançant », le tracteur partait à gauche du couloir) en vigne, départ / reprise
    -- jugés et rejoints sur l'axe du TRACTEUR : la ligne du couloir, sans le décalage de l'outil
    local gx0 = self.geo ~= nil and self.geo.gx or 0
    if pose ~= nil and self.opts ~= nil and self.opts.vineRows ~= nil and gx0 ~= 0 and pose.dx ~= nil then
        local plx, plz = F.left(pose.dx, pose.dz)
        pose.tx, pose.tz = pose.tx + plx * gx0, pose.tz + plz * gx0
        log("%s : vigne : %s dans l'axe du tracteur (décalage de l'outil %.1f m ignoré)", self:name(), tostring(why), gx0)
    end
    -- [FP-FIN Vigne-reprise-axe-tracteur]
    self.idx = j
    self.joinIdx = j
    if self.an.down[j - 1] and not self.an.lowerAt[j - 1] then -- (18/11) baisse reportée au bout d'un recul : FieldWorkTaskFollow.lowerAfterReverse
        self.forceLower = j - 1
    end
    self.joinTarget = pose
    local ax, az = pose.tx - pose.dx * back, pose.tz - pose.dz * back
    self:noteApproach(ax, az, pose, back)
    self.shortEntry = nil
    local x, z, hx, hz = self.io:tractorPose()
    if (self.joinFails or 0) > 0 and self:rootWideHere(j, why) then -- [FP ventor-depart-entree] trajet déjà refusé
        return
    end
    -- reprise sur place : outil déjà sur le morceau visé, dans l'axe (arrêté au milieu d'un rang) : on repart d'ici
    -- (19/11, Lexion champ 80 : arrêtée au point 78, outil déjà passé au morceau suivant : demi-tour pour revenir de
    -- plus loin, coupe relevée) : morceaux voisins du même rang cherchés aussi (RESUME_BACK avant, RESUME_AHEAD après)
    do
        local ox, oz, ux, uz = self.io:toolPose()
        local found, fSide, fAlong
        -- (26/11, Lexion champ 80, machine posée à l'entrée face au champ, un peu de côté ou de biais : elle rejoignait
        -- la passe plus loin puis reculait jusqu'au bord) passe d'entrée, outil porté : à l'entrée, à peu près dans
        -- l'axe (ENTRY_GO_ANGLE, ENTRY_GO_SIDE m de côté, de ENTRY_GO_BEFORE m avant le bord à ENTRY_GO_AFTER m
        -- après) : elle part tout droit en coupant et revient sur la ligne en avançant, sans manœuvre
        local prof = self.opts ~= nil and self.opts.profile or nil
        local entryGo = j == 2 and self.wps[1] ~= nil and self.wps[1].kind == "entry" and not self.geo.trailed and prof ~= nil and prof.kind == "recolte"
            and not (FieldWorkTaskChopper ~= nil and FieldWorkTaskChopper.isChopperProfile ~= nil and FieldWorkTaskChopper.isChopperProfile(prof))
        local maxAngle = entryGo and FieldWorkTask.ENTRY_GO_ANGLE or FieldWorkTask.ON_LINE_ANGLE
        local maxSide = entryGo and FieldWorkTask.ENTRY_GO_SIDE or FieldWorkTask.ON_LINE_LATERAL
        local done = 0
        for k = math.max(2, j - FieldWorkTask.RESUME_BACK), math.min(#self.wps, j + FieldWorkTask.RESUME_AHEAD) do
            local a, b = self.wps[k - 1], self.wps[k]
            local sl = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
-- [FP-DEBUT Demi-tour-repli 1.4.4.0]
            -- (29/11, Oxbo MKB-4TR champ 13 : demi-tour du bout du rang 16 impossible, la reprise trouvait la coupe encore
            -- sur la fin du rang 16, repartait dessus sans demi-tour puis visait le rang 17 de travers : braquage à fond,
            -- elle tournait en rond) jamais de reprise sur un morceau situé avant un demi-tour de bout de ligne
            local crossTurn = false
            for m = k, j - 1 do
                if self.wps[m] ~= nil and self.wps[m].liveTurn then
                    crossTurn = true
                    break
                end
            end
-- [FP-FIN Demi-tour-repli 1.4.4.0]
            if sl > 0.01 and not b.reverse and not crossTurn and (k == j or self.an.down[k - 1] == self.an.down[j - 1]) then
                local dx, dz = (b.x - a.x) / sl, (b.z - a.z) / sl
                local tAlong = (ox - a.x) * dx + (oz - a.z) * dz
                local plx, plz = F.left(dx, dz)
                local tSide = abs((ox - a.x) * plx + (oz - a.z) * plz)
                local aligned = abs(F.angle(dx, dz, hx, hz)) <= maxAngle
                    and abs(F.angle(dx, dz, ux, uz)) <= maxAngle
                local minAlong = (entryGo and k == j) and -FieldWorkTask.ENTRY_GO_BEFORE or -0.5
                -- [FP-DEBUT arracheuse-saut-points]
                -- (20/12, champ 56, Varitron 470 : point 212, arbre derrière pendant le demi-tour, coupe déjà dans
                -- l'axe 5,7 m avant le point 215 (0,4 m de côté, 7°) : 2 calculs de 60 s, 1 m gagné à chaque fois)
                -- arracheuse : coupe dans l'axe jusqu'à ROOT_GO_BEFORE m avant le morceau visé : elle repart tout droit
                -- d'ici, les points d'avant (bloqués) sont sautés
                if k == j and self.geo.cutLeads and not entryGo then
                    minAlong = -FieldWorkTask.ROOT_GO_BEFORE
                end
                -- [FP-FIN arracheuse-saut-points]
                local side = (not entryGo or done + tAlong <= FieldWorkTask.ENTRY_GO_AFTER) and maxSide or FieldWorkTask.ON_LINE_LATERAL
                if aligned and tSide <= side and tAlong >= minAlong and tAlong <= sl + 0.5
                    and (tSide <= FieldWorkTask.ON_LINE_LATERAL or abs(F.angle(dx, dz, hx, hz)) <= FieldWorkTask.ON_LINE_ANGLE or entryGo) then
                    found, fSide, fAlong = k, tSide, tAlong
                    break
                end
            end
            if k >= j then
                done = done + sl
            end
        end
        if found ~= nil then
            j = found
            self.idx = j
            self.joinIdx = j
            self.forceLower = nil
            log("%s : %s : outil déjà sur le morceau %d (%.1f m de côté, %.1f m après son début) : on repart d'ici", self:name(), tostring(why),
                j - 1, fSide, fAlong)
            self.joinIdx = nil
            -- morceau travaillé : baisse forcée sur place, le tracteur a déjà pu passer le point suivant (arrêt
            -- carburant après une manœuvre, 17/11)
            if self.an.down[j - 1] and self.toolCmd ~= "down" then
                self.forceLower = j - 1
            end
            self:setState("rang")
            return
        end
    end
    -- ligne courte avec un outil traîné : il finit de s'aligner dans les premiers mètres du rang (tracé)
    if self.geo.trailed and back < self:shortApproach() - 0.5 then
        self.shortEntry = self.an.down[j - 1] and (j - 1) or self.an.nextLower[j - 1]
        log("%s : ligne d'approche courte (%.0f m) : l'outil traîné finira de s'aligner au début du rang", self:name(), back)
    end
    -- déjà sur la ligne, dans l'axe, avec de la place devant : tout droit
    local lx, lz = F.left(pose.dx, pose.dz)
    local lateral = abs((x - pose.tx) * lx + (z - pose.tz) * lz)
    local along = (pose.tx - x) * pose.dx + (pose.tz - z) * pose.dz
    local okHead = abs(F.angle(pose.dx, pose.dz, hx, hz)) <= FieldWorkTask.ON_LINE_ANGLE
    if okHead and self.geo.trailed then
        local _, _, ux, uz = self.io:toolPose()
        okHead = abs(F.angle(pose.dx, pose.dz, ux, uz)) <= FieldWorkTask.ON_LINE_ANGLE
    end
    if okHead and lateral <= FieldWorkTask.ON_LINE_LATERAL and along >= FieldWorkTask.ON_LINE_ROOM then
        log("%s : %s : déjà dans l'axe du point %d (%.1f m de côté, %.0f m devant) : tout droit", self:name(), tostring(why), j - 1, lateral, along)
        self:queueLeg(self:virtualLeg({ { x = x, z = z }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
        -- [FP-DEBUT Reprise-pose-sur-place]
        -- (4/12 17h32, 1.6.1.1, MF 7S.210 + broyeur champ 77 : reprise « point le plus proche », point 664 à 15 m
        -- devant dans l'axe : outil baissé seulement au point, les mètres d'avant restaient à faire) reprise dans l'axe
        -- d'un morceau travaillé, outil dans le champ et sur la ligne : outil baissé tout de suite, il avance en
        -- travaillant jusqu'au point
        if why == "reprise" and self.an.down[j - 1] then
            local ox, oz = self.io:toolPose()
            local field = self.plan ~= nil and self.plan.boundary or nil
            local toolSide = abs((ox - pose.tx) * lx + (oz - pose.tz) * lz)
            local inField = field ~= nil and FPPlanGeometry ~= nil and FPPlanGeometry.inside ~= nil and FPPlanGeometry.inside(field, ox, oz) == true
            if inField and toolSide <= FieldWorkTask.ON_LINE_LATERAL then
                log("%s : reprise : outil dans le champ sur la ligne du point %d (%.1f m de côté) : outil baissé ici, il travaille jusqu'au point", self:name(), j - 1, toolSide)
                self:toolDown("reprise sur place", j - 1)
                self.queue[#self.queue].workDown = true -- vitesse de travail sur ce tronçon (legSpeed)
            end
        end
        -- [FP-FIN Reprise-pose-sur-place]
        self:setState("approche")
        return
    end
    -- (19/11, 1.1.5.9, Lexion champ 80 : départ « Point le plus proche » à côté de la ligne, un peu de biais : demi-tour
    -- de 86 m pour une ligne d'approche derrière elle) : près de la ligne, de biais, point assez loin devant : on la
    -- rejoint en avançant (point de jonction sur la ligne, puis le point visé) ; (24/11, 1.2.8.7, broyeur traîné
    -- champ 27 : départ tout droit choisi à 1,1 m de la ligne, 20 m devant ; outil traîné exclu ici, la ligne
    -- d'approche de 20 m tombait DERRIÈRE le tracteur : boucle de 43 m dans l'herbe) outil traîné aussi : il finit
    -- de s'aligner dans les premiers mètres du rang
    if abs(F.angle(pose.dx, pose.dz, hx, hz)) <= FieldWorkTask.MERGE_ANGLE and lateral <= FieldWorkTask.MERGE_LATERAL
        and along >= FieldWorkTask.MERGE_K * lateral + FieldWorkTask.MERGE_MIN then
        if self.geo.trailed then
            self.shortEntry = self.an.down[j - 1] and (j - 1) or self.an.nextLower[j - 1]
        end
        local m = FieldWorkTask.MERGE_K * lateral + FieldWorkTask.MERGE_MIN * 0.5
        local mx, mz = pose.tx - pose.dx * (along - m), pose.tz - pose.dz * (along - m)
        log("%s : %s : à côté de la ligne du point %d (%.1f m de côté, %.0f m devant, %.0f°) : rejoint en avançant", self:name(), tostring(why), j - 1,
            lateral, along, math.deg(abs(F.angle(pose.dx, pose.dz, hx, hz))))
        self:queueLeg(self:virtualLeg({ { x = x, z = z }, { x = mx, z = mz }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
        self:setState("approche")
        return
    end
    -- (22/11, 1.2.1.7, Lexion champ 56 : reprise de biais près de la ligne, boucle pour revenir 6 m avant le point) :
    -- outil porté, chemin direct qui boucle : la ligne est rejointe plus loin en avançant, voir FieldWorkTaskApproach.lua
    if self:forwardJoin(j, ax, az, pose, zones, why, back) then return end
    if self:directJoin(ax, az, pose, zones, why, back) then return end -- (17/11) courbe directe dans le champ + bordure, voir FieldWorkTaskApproach.lua
    if self:vineYJoin(ax, az, pose, zones, why, back) then return end -- (01/12) vigne : avance dans l'herbe, recul en biais, entrée dans l'axe, voir FieldWorkTaskApproach.lua
    log("%s : %s : chemin vers le point %d (%.0f, %.0f), ligne d'approche de %.0f m, à %.0f m d'ici", self:name(), tostring(why), j - 1,
        pose.qx, pose.qz, back, sqrt((ax - x) ^ 2 + (az - z) ^ 2))
    self.planning = { handle = self.io:planPath(ax, az, pose.dx, pose.dz, zones, self:joinMayCrossCrop()), start = self.io:now(), ax = ax, az = az, why = why, zones = zones,
        back = back, j = j }
    self:setState("calcul")
end

FieldWorkTask.PATH_PROBE_STEP = 0.5 -- m entre deux sondes d'obstacle le long d'un chemin trouvé (vigne)

function FieldWorkTask:updatePlanning(dt)
    self.io:hold(dt)
    local p = self.planning
    local status, path = p.handle:update(dt)
    if status == "running" then
        if self.io:now() - p.start > FieldWorkTask.PLAN_TIMEOUT then
            status = "none"
        else
            return
        end
    end
    self.planning = nil
    if status == "manoeuvre" and self.queueManeuver ~= nil then self:queueManeuver(p, path) return end -- (04/12) manœuvre avant/arrière, voir FieldWorkTaskManeuver.lua
    if (status == "ok" or status == "partial") and path ~= nil and #path >= 2 then
        if status == "ok" then
            self.obs = nil
            self.joinFails = nil
        end
        local len = 0
        for i = 2, #path do
            len = len + sqrt((path[i].x - path[i - 1].x) ^ 2 + (path[i].z - path[i - 1].z) ^ 2)
        end
        if self.checkJoinPath ~= nil and self:checkJoinPath(p, path, len, status) then return end -- (18/11) chemin absurde ou jonction sans fin : FieldWorkTaskEntry.lua
        -- (03/12, vigne 249 : chemin de la grille AD, cases de 9 m, tracé à travers le muret) vigne : muret, poteaux,
        -- arbres sur le chemin trouvé : refusé comme le chemin direct, repli plus loin sur la ligne
        if self.opts ~= nil and self.opts.vineRows ~= nil and self.approachObstacle ~= nil then
            for i = 2, #path do
                local ax0, az0, bx0, bz0 = path[i - 1].x, path[i - 1].z, path[i].x, path[i].z
                local segL = sqrt((bx0 - ax0) ^ 2 + (bz0 - az0) ^ 2)
                local n = math.max(1, math.ceil(segL / FieldWorkTask.PATH_PROBE_STEP))
                for k = 0, n do
                    local qx, qz = ax0 + (bx0 - ax0) * k / n, az0 + (bz0 - az0) * k / n
                    if self:approachObstacle(qx, qz) then
                        log("%s : chemin trouvé refusé : obstacle fixe vers (%.0f, %.0f)", self:name(), qx, qz)
                        self:onNoPath(p)
                        return
                    end
                end
            end
        end
        local pose = self.joinTarget
        self:queueLeg(self:virtualLeg(path, false, "tractor", "chemin", F.TRANSIT_SPEED, status == "partial"))
        if status == "partial" then
            log("%s : chemin au plus près (%.0f m, %d points) : nouveau calcul à l'arrivée", self:name(), len, #path)
            self.queue[#self.queue].rejoin = { zones = p.zones, why = p.why }
        else
            log("%s : chemin trouvé (%.0f m, %d points), puis ligne d'approche", self:name(), len, #path)
            self:queueLeg(self:virtualLeg({ { x = p.ax, z = p.az }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
        end
        self:setState("chemin")
        return
    end
    log("%s : aucun chemin vers le point %d (%s)", self:name(), self.idx - 1, tostring(status))
    self:onNoPath(p)
end

-- ------------------------------------------------------------------------------------------------------------
-- Tronçons
-- ------------------------------------------------------------------------------------------------------------
-- tronçon hors plan (chemin, approche, détour, recul de dégagement) ; cusp = arrêt précis au bout
function FieldWorkTask:virtualLeg(pts, reverse, mode, label, speed, cusp)
    local ref = F.Ref.new(pts)
    return { virtual = true, reverse = reverse, mode = mode, label = label, speed = speed, cusp = cusp ~= false and cusp or false, ref = ref }
end

function FieldWorkTask:queueLeg(leg)
    self.queue[#self.queue + 1] = leg
end

function FieldWorkTask:startLeg(leg)
    -- [FP-DEBUT Vigne-Y 1.6.5.8] recul braqué prévu par le plan (Y de vigne) : l'attelage est déjà ouvert au départ
    -- du recul, voulu ; pas d'avance d'alignement (elle déferait la manœuvre)
    if leg.reverse and leg.mode == "tool" and self.geo.trailed and not leg.aligned and not leg.virtual and leg.ref ~= nil
        and F.curvature ~= nil and self.opts ~= nil and self.opts.vineRows ~= nil then
        local okK, kap = pcall(F.curvature, leg.ref, 0, 3)
        if okK and kap ~= nil and abs(kap) > FieldWorkTask.Y_CURVE_MIN then
            leg.aligned = true
            log("%s : recul braqué prévu (courbure %.2f /m) : pas d'alignement avant", self:name(), kap)
        end
    end
    -- [FP-FIN Vigne-Y 1.6.5.8]
    if leg.reverse and leg.mode == "tool" and self.geo.trailed and not leg.aligned then
        leg.aligned = true
        if self:alignBefore(leg, "avant le recul") then
            return
        end
    end
    self.leg = leg
    -- projection cherchée près du début du tronçon (un tour de fourrière peut repasser près de son départ),
    -- sauf pour un tronçon rejoué après un redressement
    leg.sHint = leg.virtualReplay and leg.sHint or 0
    leg.startTime = self.io:now()
    leg.fbInt = 0
    leg.lastS = nil
    leg.stopped = false
    leg.inT, leg.inO = nil, nil
    if not leg.virtual then
        self:noteManeuver(leg)
        if leg.reverse then
            self:setState("recul")
        elseif leg.mode == "tool" then
            self:setState("rang")
        elseif leg.kind == "link" then
            self:setState("liaison")
        else
            self:setState("manoeuvre")
        end
    else
        if leg.reverse then
            self:setState("recul")
        else
            self:setState(leg.label == "chemin" and "chemin" or (leg.label == "approche" and "approche" or "manoeuvre"))
        end
    end
end

-- début d'une manœuvre du plan : nom, points, reculs (journal, statistiques). (18/11, champ 5 : « points 13 à 12,
-- 0 points ») tronçon de travail qui ne commence pas par la manœuvre (reprise en plein rang, coin arrondi travaillé
-- plus loin sur le tour) : manœuvre comptée depuis son premier point et dite quand on y arrive (FieldWorkTask:driveLeg)
function FieldWorkTask:noteManeuver(leg)
    if leg.maneuver == nil then
        return
    end
    local m0 = leg.k0
    while m0 <= leg.k1 and not F.isManeuverPoint(self.wps[m0]) do
        m0 = m0 + 1
    end
    if m0 > leg.k1 then
        return
    end
    if m0 > leg.k0 and m0 > self.idx then
        leg.maneuverAt = m0
        return
    end
    leg.maneuverAt = nil
    local w = self.wps[m0]
    if self.lastManeuverRow ~= w.row or self.lastManeuverStart == nil or m0 > self.lastManeuverEnd + 1 then
        local rev, n, k = 0, 0, m0
        while k <= #self.wps and F.isManeuverPoint(self.wps[k]) do
            if self.wps[k].reverse then
                rev = rev + sqrt((self.wps[k].x - self.wps[k - 1].x) ^ 2 + (self.wps[k].z - self.wps[k - 1].z) ^ 2)
            end
            n = n + 1
            k = k + 1
        end
        self.lastManeuverRow, self.lastManeuverStart, self.lastManeuverEnd = w.row, m0, k - 1
        self.maneuverInfo = { name = leg.maneuver, start = self.io:now(), k0 = m0, k1 = k - 1, rev = rev }
        self.stats.maneuvers = self.stats.maneuvers + 1
        self.stats.reverseM = self.stats.reverseM + rev
        log("%s : manœuvre %s après le rang %s (points %d à %d, %d points, %.0f m en recul)", self:name(), tostring(leg.maneuver), tostring(w.row),
            m0, k - 1, n, rev)
    end
end

-- tronçon fini : le suivant (file, sinon plan)
function FieldWorkTask:endLeg()
    local leg = self.leg
    self.leg = nil
    self.fpPrevRev = leg.reverse == true -- [FP manoeuvre-braquage-reel] sens du tronçon fini
    if leg.reverse then
        self:logReverseEnd(leg)
        -- [FP-DEBUT manoeuvre-recul-de-travers] arracheuse : recul de manœuvre fini trop de travers (cap > REV_END_MAX_DEG
        -- du tracé) : la suite de la manœuvre est recalculée depuis la vraie position vers le début du rang (sinon elle
        -- sort du tracé de 3 m, arrêt du garde-fou et chemin de repli)
        if self:reverseEndRecalc(leg) then
            return
        end
        -- [FP-FIN manoeuvre-recul-de-travers]
    end
    if leg.virtual then
        self.cutAfterTurn = true -- [FP arracheuse-coupe-au-travail] trajet hors plan fini, coupe pas encore baissée
        if leg.after == "vineturn" and self.obs ~= nil and self.invalidRecalc ~= nil then -- [FP Vigne-recul-au-piquet]
            self:invalidRecalc()
            return
        end
        if leg.toolEv ~= nil then -- [FP angles-toutes-machines] baisse ou levée pas encore faite au bout du tronçon
            self:angleToolEnd(leg)
        end
        if leg.angleDown and self.toolCmd ~= "down" then -- [FP arracheuse-nettoyage-angle] recul fini : outil rebaissé
            self:toolDown("nettoyage de l'angle", self.joinIdx)
        end
        if leg.after == "cornerup" then -- [FP arracheuse-fin-rang-ramasseuse] coin : levée avant le recul au repère
            self:toolUp("coin fini pour la ramasseuse", self.joinIdx)
        end
        if leg.after == "rootfinish" and self.obs ~= nil and self.rootFinishDone ~= nil then -- [FP arracheuse-fin-rang-ramasseuse]
            self:rootFinishDone(leg)
            return
        end
        if leg.after == "rootturn" and self.obs ~= nil and self.invalidRecalc ~= nil then -- [FP arracheuse-fin-rang-ramasseuse]
            local b1 = self.obs.invalid ~= nil and self.obs.invalid.b1 or nil
            if b1 ~= nil and self.rootKTurn ~= nil and self:rootKTurn(b1 + 1) then
                self.obs = nil
            else
                self:invalidRecalc()
            end
            return
        end
        if leg.after == "retry" and self.obs ~= nil then
            self:obstacleRecalc()
            return
        end
        if leg.rejoin ~= nil then
            self:startJoin(self.joinIdx or self.idx, leg.rejoin.zones, "suite du chemin au plus près")
            return
        end
        if #self.queue == 0 and self.joinIdx ~= nil and self.entryBackFrom ~= nil and self.entryBackAfterJoin ~= nil then
            self:entryBackAfterJoin() -- passe d'entrée rejointe plus loin : recul jusqu'au bord, voir FieldWorkTaskApproach.lua
        end
        if #self.queue == 0 and self.joinIdx ~= nil then
            self.idx = self.joinIdx
            self.joinIdx = nil
        end
    else
        self.idx = leg.k1 + 1
        if self.cornerFin ~= nil and self.cornerFinishLegs ~= nil and self:cornerFinishLegs(leg.k1) then -- [FP arracheuse-fin-rang-ramasseuse]
            return
        end
        if self.maneuverInfo ~= nil and leg.k1 >= self.maneuverInfo.k1 then
            local m = self.maneuverInfo
            log("%s : manœuvre %s finie en %.1f s", self:name(), tostring(m.name), (self.io:now() - m.start) / 1000)
            self.maneuverInfo = nil
        end
        -- (18/11) dernier tronçon du plan fini : état « fin » tout de suite (jamais « rang » avec un point au-delà du plan)
        if self.idx > #self.wps and #self.queue == 0 then
            self:finishPlan()
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Outil : baisse, levée
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:toolDown(why, i)
    self.missedLower = nil
    if self.toolCmd ~= "down" then
        self.toolCmd = "down"
        self.toolCmdTime = self.io:now()
        self.io:lowerTool()
        self.stats.lowers = self.stats.lowers + 1
        self.backoffTotal = 0 -- (01/12) reculs de dégagement comptés depuis le dernier travail
        local ox, oz = self.io:toolPose()
        log("%s : outil baissé (%s) au point %s, outil en (%.1f, %.1f), %.1f km/h", self:name(), why, tostring(i), ox, oz, self.io:speed())
    end
end

function FieldWorkTask:toolUp(why, i)
    self.missedLower = nil -- levée voulue (fin du rang, attente, poche, obstacle) : jamais de rattrapage après elle
    if self.toolCmd ~= "up" then
        self.toolCmd = "up"
        self.toolCmdTime = self.io:now()
        self.io:raiseTool()
        self.stats.raises = self.stats.raises + 1
        local ox, oz = self.io:toolPose()
        log("%s : outil relevé (%s) au point %s, outil en (%.1f, %.1f), %.1f km/h", self:name(), why, tostring(i), ox, oz, self.io:speed())
        self:endRowStats(i)
    end
end

-- outil prêt (baissé, déplié, retourné) ; au-delà du délai, on passe outre (journal)
-- (18/11, broyeur Champ 52 : le jeu ne le dit jamais baissé, 5 s d'arrêt à chaque début de rang) : après un premier
-- délai dépassé, l'outil est noté « baisse jamais vue » et l'attente suivante n'est plus que son temps de baisse
-- (+ RAISE_SHORT_EXTRA) ; un outil vu baissé une fois reprend l'attente normale
function FieldWorkTask:toolReady()
    if self.io:toolIsLowered() then
        self.lowerUnseen = nil
        return true
    end
    local wait = max(FieldWorkTask.TOOL_TIMEOUT, 3000 * (self.geo.lowerTime or 1))
    if self.lowerUnseen then
        wait = 1000 * (self.geo.lowerTime or 1) + FieldWorkTask.RAISE_SHORT_EXTRA
    end
    if self.cutPending ~= nil and self:cutPending() then -- [FP arracheuse-coupe-au-travail] baisse et mise en marche relancées
        return false
    end
    if self.toolCmdTime ~= nil and self.io:now() - self.toolCmdTime > wait then
        if not self.toolTimeoutLogged then
            self.toolTimeoutLogged = true
            if self.lowerUnseen then
                log("%s : outil jamais dit baissé par le jeu : %.1f s d'attente (temps de baisse), on continue", self:name(), wait / 1000)
            else
                log("%s : ATTENTION outil pas baissé après %.0f s (%s) : on continue ; ensuite, attente du seul temps de baisse", self:name(), wait / 1000,
                    tostring(FieldWorkTaskTool ~= nil and FieldWorkTaskTool.notLoweredWhy or "?"))
            end
        end
        self.lowerUnseen = true
        return true
    end
    return false
end

-- (18/11, essai épandeur) outil jamais commandé (levé depuis le départ) que le jeu ne dit pas relevé : levée
-- demandée ici, le délai court d'ici (sans heure de commande l'attente était sans fin) ; outil que le jeu ne dit
-- jamais relevé (attelage sans baisse : épandeur, pulvé traîné) : délai court ensuite (lowerTime)
function FieldWorkTask:toolRaised()
    if self.io:toolIsRaised() then
        return true
    end
    local now = self.io:now()
    if self.toolCmdTime == nil then
        self.toolCmdTime = now
        self.io:raiseTool()
        log("%s : outil jamais commandé, pas relevé pour le jeu : levée demandée (au plus %.0f s d'attente)", self:name(),
            max(FieldWorkTask.TOOL_TIMEOUT, 3000 * (self.geo.lowerTime or 1)) / 1000)
    end
    local wait = max(FieldWorkTask.TOOL_TIMEOUT, 3000 * (self.geo.lowerTime or 1))
    if self.raiseUnreported then
        wait = 1000 * (self.geo.lowerTime or 1) + FieldWorkTask.RAISE_SHORT_EXTRA
    end
    if now - self.toolCmdTime > wait then
        if not self.raiseUnreported then
            self.raiseUnreported = true
            log("%s : ATTENTION outil pas relevé pour le jeu après %.0f s : on continue (ensuite %.1f s d'attente au plus)", self:name(), wait / 1000,
                (1000 * (self.geo.lowerTime or 1) + FieldWorkTask.RAISE_SHORT_EXTRA) / 1000)
        end
        return true
    end
    return false
end

-- prochaine baisse atteignable sans recul : indice, point, sens du rang
function FieldWorkTask:nextLowerPoint()
    local leg = self.leg
    if leg == nil or leg.reverse then
        return nil
    end
    local from
    if leg.virtual then
        -- [FP arracheuse-coupe-au-travail] ligne d'approche trop courte après le chemin : baisse sur la fin du chemin
        if self.joinIdx == nil or (#self.queue > 0 and not (self.cutShortQueue ~= nil and self:cutShortQueue())) then
            return nil
        end
        from = self.joinIdx - 1
    else
        from = self.idx - 1
        -- outil encore baissé sur ce morceau : la baisse suivante viendra après la levée (une baisse pas encore
        -- finie reste suivie : arrêt au point tant que l'outil n'est pas prêt)
        if self.an.down[from] == true and self.toolCmd == "down" and self.forceLower == nil then
            local p = self.loweredAt
            if p ~= nil and p <= from and self.wps[p] ~= nil and not self:toolReady() then
                local dx, dz = F.moveDir(self.wps, p)
                return p, self.wps[p], dx, dz
            end
            return nil
        end
    end
    local i = self.an.nextLower[math.max(1, from)]
    -- (26/11, champ 80) baisse au bout d'un recul déjà derrière le point suivi (outil porté devant, points serrés :
    -- le tronçon commence plusieurs points après le rebroussement) : elle reste à faire, sinon toute la passe est
    -- roulée outil levé (2e passe du carré d'entrée en éventail)
    if not leg.virtual and self.toolCmd ~= "down" and self.forceLower == nil and self.missedLower == nil then
        local len = 0
        for k = from, math.max(2, leg.k0 - 1), -1 do
            if not self.an.down[k] or len > FieldWorkTask.LOWER_BEHIND then
                break
            end
            if self.an.lowerAt[k] then
                if self.loweredAt ~= k and (self.wps[k].reverse or self.wps[k - 1].reverse) then
                    i = k
                end
                break
            end
            len = len + sqrt((self.wps[k].x - self.wps[k - 1].x) ^ 2 + (self.wps[k].z - self.wps[k - 1].z) ^ 2)
        end
    end
    if self.forceLower ~= nil and self.forceLower >= from - 1 and (i == nil or self.forceLower < i) then
        i = self.forceLower
    end
    -- (18/11, essai épandeur) baisse forcée dépassée sans baisse (outil trop loin de la ligne) : dit au journal (avant :
    -- tout le tour roulé outil levé sans rien dire)
    if self.forceLower ~= nil and self.forceLower < from - 1 and self.toolCmd ~= "down" and not leg.virtual then
        log("%s : ATTENTION baisse manquée au point %d (outil jamais assez près de la ligne) : le morceau jusqu'à la prochaine baisse reste à faire", self:name(),
            self.forceLower)
        self.missedLower = self.forceLower -- baisse de rattrapage armée, voir catchUpLower
        self.skipFrom, self.skipTo, self.skipLen = self.forceLower, self.forceLower, 0
        self.forceLower = nil
    end
    if i == nil then
        return nil
    end
    local k0 = leg.virtual and (self.joinIdx or i) or self.idx
    for k = math.max(2, k0), i do
        -- (23/11, 1.2.5.0) demi-tour calculé sur place pas encore fait : pas de baisse avant lui (au bout d'une ligne,
        -- le début de la suivante est à côté)
        if self.wps[k].reverse or self.wps[k].liveTurn then
            return nil
        end
    end
    local dx, dz = F.moveDir(self.wps, i)
    return i, self.wps[i], dx, dz
end

-- (01/12) vigne, outil porté : le tracteur suit la ligne de l'outil décalée de son côté (-gx), visée devant le
-- tracteur ; renvoie la part de braquage
FieldWorkTask.VINE_FOLLOW_LOG_MS = 1000
FieldWorkTask.VINE_SLOPE_MAX = 0.3     -- m : vigne, décalage du tracteur au plus pour le dévers (capteur GM:vineSlopeShift)
FieldWorkTask.VINE_SLOPE_SMOOTH = 0.05 -- part de la nouvelle mesure à chaque image (lissage)
FieldWorkTask.VINE_SENSOR_MS = 200     -- ms : capteurs de rang relus
FieldWorkTask.VINE_SENSOR_JUMP = 0.5    -- m : mesure outil -> rang plus loin que ça de la référence = autre rang, écartée
FieldWorkTask.VINE_FLAT_ROLL = 1.0     -- degrés : dévers sous lequel la distance outil -> rang sert de référence
function FieldWorkTask.fmtM(v)
    return v ~= nil and string.format("%.2f m", v) or "rien"
end
function FieldWorkTask:steerVineTractor(leg, kmh, px, pz, hx, hz, ox, oz, ux, uz, e)
    local g = self.geo
    local st = F.Ref.project(leg.ref, px, pz, leg.vsHint, F.WINDOW)
    leg.vsHint = st
    local look = F.clamp(abs(kmh) / 3.6 * F.LOOK_TIME, F.LOOK_MIN, F.LOOK_MAX)
    local sT = st + look
    local lx0, lz0 = F.Ref.point(leg.ref, sT)
    local tdx, tdz = F.Ref.tangent(leg.ref, sT, 1.5)
    local lx, lz = F.left(tdx, tdz)
    local gx = g.gx or 0
    -- [FP-DEBUT Vigne-devers 1.5.8.5]
    -- (2/12 22h02, 1.5.8.1, prétailleuse en dévers bas à gauche : outil légèrement décalé du rang ; bas à droite : bon)
    -- capteurs du tracteur, tous les outils de vigne portés, outil baissé :
    -- - dévers (GM:vineSlopeShift) : l'outil penche avec le tracteur et part de côté de hauteur x inclinaison ;
    -- - rangs (GM:vineSensors) : distance aux pieds de vigne à gauche et à droite du tracteur, et depuis l'outil de
    --   son côté, à sa hauteur de travail. La distance outil -> rang vue à plat (dévers < VINE_FLAT_ROLL) sert de
    --   référence ; ensuite l'écart à cette référence dit de combien l'outil s'est écarté (capteur prioritaire),
    --   sans référence ni pied vu : calcul du dévers seul.
    -- Le tracteur se décale d'autant de l'autre côté (VINE_SLOPE_MAX au plus, lissé) pour garder l'outil sur sa ligne.
    local corr = 0
    if self.toolCmd == "down" and self.io.vineSlopeShift ~= nil then
        local shift, roll, h = self.io:vineSlopeShift()
        if shift ~= nil and self.io.vineSensors ~= nil then
            local side = gx < 0 and -1 or 1 -- outil à droite de la ligne du tracteur si gx < 0
            local now = self.io.now ~= nil and self.io:now() or 0
            local fresh = now - (leg.sensAt or -1e9) >= FieldWorkTask.VINE_SENSOR_MS -- rayons toutes les VINE_SENSOR_MS (petits PC)
            if fresh then
                leg.sensAt = now
                leg.sensL, leg.sensR, leg.sensT = self.io:vineSensors(side)
            end
            -- distance mesurée = référence + side x décalage déjà donné au tracteur - side x écart de l'outil : on retire
            -- le décalage déjà donné (sinon la correction s'annule d'elle-même)
            local dT = leg.sensT
            local done = leg.slopeCorr or 0
            -- pied manquant : les rayons de l'outil touchent le rang suivant (un écartement plus loin) : mesure écartée,
            -- calcul du dévers à la place
            local ref0 = leg.sensRef or self.vineSensRef
            if dT ~= nil and ref0 ~= nil and abs(dT - side * done - ref0) > FieldWorkTask.VINE_SENSOR_JUMP then
                dT = nil
            end
            if fresh and dT ~= nil and abs(roll or 0) < FieldWorkTask.VINE_FLAT_ROLL then
                local sample = dT - side * done
                leg.sensRef = leg.sensRef == nil and sample or leg.sensRef + (sample - leg.sensRef) * FieldWorkTask.VINE_SLOPE_SMOOTH
                self.vineSensRef = leg.sensRef -- gardée d'un rang à l'autre
            end
            local ref = leg.sensRef or self.vineSensRef
            if dT ~= nil and ref ~= nil then
                shift = (ref - dT) * side + done -- outil plus loin de son rang que la référence : il est parti de l'autre côté
                leg.sensUsed = true
            else
                leg.sensUsed = false
            end
        end
        if shift ~= nil then
            shift = F.clamp(shift, -FieldWorkTask.VINE_SLOPE_MAX, FieldWorkTask.VINE_SLOPE_MAX)
            leg.slopeCorr = (leg.slopeCorr or 0) + (shift - (leg.slopeCorr or 0)) * FieldWorkTask.VINE_SLOPE_SMOOTH
            leg.slopeRoll, leg.slopeH = roll, h
            corr = leg.slopeCorr
        end
    end
    local tx, tz = lx0 - lx * (gx + corr), lz0 - lz * (gx + corr)
    -- [FP-FIN Vigne-devers 1.5.8.5]
    local frac = F.steerForward(px, pz, hx, hz, tx, tz, g.wheelBase, g.maxSteer)
    if not leg.vineLogged then
        leg.vineLogged = true
        log("%s : vigne : le tracteur suit la ligne (outil porté derrière dans son axe)", self:name())
    end
    local io = self.io
    local now = io.now ~= nil and io:now() or 0
    if self.toolCmd == "down" and now - (leg.followLogAt or -1e9) >= FieldWorkTask.VINE_FOLLOW_LOG_MS then
        leg.followLogAt = now
        local sx, sz = F.Ref.point(leg.ref, st)
        local cx, cz = F.Ref.tangent(leg.ref, st, 1.5)
        local clx, clz = F.left(cx, cz)
        log("%s : suivi tracteur (vigne) point %d : écart tracteur %.2f m, écart outil %.2f m, %.1f km/h, cap tracteur %.0f°, visée %.1f m, dévers %.1f° (outil à %.1f m), capteurs rang gauche %s droite %s outil %s (réf %s, %s) : tracteur décalé de %.2f m",
            self:name(), self.idx or 0, (px - sx) * clx + (pz - sz) * clz + gx, e or 0, kmh, math.deg(F.angle(cx, cz, hx, hz)), look,
            leg.slopeRoll or 0, leg.slopeH or 0, FieldWorkTask.fmtM(leg.sensL), FieldWorkTask.fmtM(leg.sensR), FieldWorkTask.fmtM(leg.sensT),
            FieldWorkTask.fmtM(leg.sensRef or self.vineSensRef), leg.sensUsed and "capteur" or "calcul du dévers", -corr)
    end
    return frac
end

-- baisse anticipée ; renvoie la vitesse plafond (nil = pas de plafond)
-- [FP ventor-entree] arracheuse à coupe très loin devant (LONG_FRONT)
function FieldWorkTask:longFront()
    local g = self.geo
    return g ~= nil and g.cutLeads == true and -(tonumber(g.behind) or 0) >= FieldWorkTask.LONG_FRONT
end

-- [FP-DEBUT ventor-depart-entree]
-- (24/12, Ventor 4150 champ 56 : coupe au point 1 du dégagement, 2,1 m de côté et 37° de biais ; tous les trajets pour
-- reculer s'aligner refusés (autre champ de l'autre côté du chemin), puis avancée tout droit et coupe à 5,5 m de la
-- ligne : arrêtée) arracheuse à coupe loin devant, passes du dégagement d'entrée, trajet refusé : elle part d'ici en
-- avançant jusqu'à ROOT_WIDE_ANGLE de biais et ENTRY_GO_SIDE m de côté. Seulement sur le bout en avant du point visé
-- (jamais une passe déjà faite). true si elle part.
function FieldWorkTask:rootWideHere(j, why)
    local wps = self.wps
    if not self:longFront() or j == nil or wps[j] == nil or wps[j - 1] == nil or wps[j - 1].rootEntry ~= true or wps[j].reverse then
        return false
    end
    local from = j
    while from > 2 and not wps[from - 1].reverse and not wps[from - 1].liveTurn do
        from = from - 1
    end
    local ox, oz, ux, uz = self.io:toolPose()
    local _, _, hx, hz = self.io:tractorPose()
    for k = from, math.min(#wps, j + FieldWorkTask.RESUME_AHEAD) do
        local a, b = wps[k - 1], wps[k]
        if b.reverse or b.liveTurn then
            break
        end
        local sl = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        if sl > 0.01 and self.an.down[k - 1] and b.rootEntry == true then
            local dx, dz = (b.x - a.x) / sl, (b.z - a.z) / sl
            local lx, lz = F.left(dx, dz)
            local along = (ox - a.x) * dx + (oz - a.z) * dz
            local side = abs((ox - a.x) * lx + (oz - a.z) * lz)
            local biais = math.max(abs(F.angle(dx, dz, hx, hz)), abs(F.angle(dx, dz, ux, uz)))
            local before = (k == from or not self.an.down[k - 2]) and FieldWorkTask.ENTRY_GO_BEFORE or 0.5
            if biais <= FieldWorkTask.ROOT_WIDE_ANGLE and side <= FieldWorkTask.ENTRY_GO_SIDE and along >= -before and along <= sl + 0.5 then
                self.obs = nil
                self:resetDriving()
                self.idx = k
                self.joinIdx = nil
                self.forceLower = self.toolCmd ~= "down" and (k - 1) or nil
                log("%s : %s : degagement d'entree, trajet refuse : depart en avancant sur le morceau %d (coupe %.1f m de cote, %.0f deg de biais), sans recul",
                    self:name(), tostring(why), k - 1, side, math.deg(biais))
                self:setState("rang")
                return true
            end
        end
    end
    return false
end
-- [FP-FIN ventor-depart-entree]

function FieldWorkTask:handleLower(kmh)
    if self.emptyPending or self.fuelPending then
        return nil
    end
    local i, w, dx, dz = self:nextLowerPoint()
    -- (18/11, champ 5) baisse du plan dépassée sans baisse (outil trop loin de la ligne) : dite au journal, rattrapage armé
    local L = self.lowerTarget
    local leg = self.leg
    if L ~= nil and i ~= L and leg ~= nil and not leg.virtual and not leg.reverse and self.toolCmd ~= "down" and self.loweredAt ~= L
        and self.missedLower == nil and self.idx - 1 > L and self.an.down[self.idx - 1] then
        local inStretch = true
        for k = L, self.idx - 1 do
            if not self.an.down[k] then
                inStretch = false
                break
            end
        end
        if inStretch then
            log("%s : ATTENTION baisse manquée au point %d (outil jamais assez près de la ligne) : baisse dès que l'outil revient sur la ligne", self:name(), L)
            self.missedLower = L
            self.skipFrom, self.skipTo, self.skipLen = L, L, 0
        end
    end
    if leg ~= nil and not leg.virtual and i ~= nil then
        self.lowerTarget = i
    end
    -- baisse manquée, morceau de travail en cours outil levé : baisse de rattrapage
    if self.missedLower ~= nil and (i == nil or i > self.idx - 1) and self:catchUpLower() then
        return nil
    end
    if i == nil or i == self.bareHold then -- [FP angles-toutes-machines] coin sans repère : baisse après la manœuvre
        return nil
    end
    -- [FP-DEBUT Vigne-baisse-apres-porte 1.5.7.9]
    -- (2/12 21h12, 1.5.7.7 point 275 : virage fini tout près du rang, outil baissé avant que la porte d'entrée ait
    -- contrôlé l'alignement, plus de contrôle ensuite : entré à 0,40 m / -7°, piquet touché. 1.5.7.8 contrôlait en plein
    -- virage et prenait l'entrée d'en face pour une entrée de travers : retiré.) Vigne : pas de baisse au point d'entrée
    -- d'un rang tant que la porte n'a pas dit « aligné » (ou « déjà dans le rang ») pour ce rang ; le virage continue.
    local vi = self:vineEntry()
    if vi ~= nil and vi == i and self.vineGateOk ~= i then
        if self.vineHoldLog ~= i then
            self.vineHoldLog = i
            log("%s : vigne : baisse au point %d retenue jusqu'au contrôle d'alignement à l'entrée du rang", self:name(), i)
        end
        return nil
    end
    -- [FP-FIN Vigne-baisse-apres-porte 1.5.7.9]
    local ox, oz = self.io:toolPose()
    local along = (w.x - ox) * dx + (w.z - oz) * dz
    local lx, lz = F.left(dx, dz)
    local side = abs((ox - w.x) * lx + (oz - w.z) * lz)
    local lead = max(FieldWorkTask.LOWER_MIN, (self.geo.lowerTime or 1) * abs(kmh) / 3.6 + FieldWorkTask.LOWER_EXTRA)
        + (self.geo.profile ~= nil and tonumber(self.geo.profile.lowerAhead) or 0) -- (17/11) faucheuse avant + arrière : l'avant baisse au début de la ligne
    -- vigne : point de baisse déjà placé 1 m avant le premier piquet (FPPlanVines.lateLower), aucune marge en plus ;
    -- baisse commandée au point = outil au sol plusieurs mètres plus loin (2,5 s à 7,5 km/h = 5 m) : avance = temps
    -- de baisse seul, pour que l'outil touche le sol au point de baisse
    if self.opts ~= nil and self.opts.vineRows ~= nil then
        lead = (self.geo.lowerTime or 1) * abs(kmh) / 3.6
    end
    -- outil dans l'axe du rang (pas au passage d'une boucle ou d'une fourrière voisine)
    local sideMax = max(3, (self.geo.width or 0) * 0.75)
    if self.geo.trailed then
        sideMax = max(FieldWorkTask.LOWER_SIDE, (self.geo.width or 0) * FieldWorkTask.LOWER_SIDE_K) -- (17/11) outil traîné : près de la ligne seulement
    end
    -- tracteur encore loin du point en suivant le plan (boucle d'une manœuvre qui repasse près du début du rang)
    local pathLeft = 0
    if not (self.leg ~= nil and self.leg.virtual) then
        for k = math.max(2, self.idx), i do
            pathLeft = pathLeft + sqrt((self.wps[k].x - self.wps[k - 1].x) ^ 2 + (self.wps[k].z - self.wps[k - 1].z) ^ 2)
            if pathLeft > FieldWorkTask.LOWER_PATH then
                break
            end
        end
    end
    -- (28/11, Lexion champ 77, rang 9 : coupe baissée 9,4 m avant le rang en pleine courbe, cap 63° contre -117°, rang
    -- fait à 7,9 m de sa ligne) récolte, coupe portée : baisse seulement machine dans l'axe du rang (sinon la baisse
    -- de rattrapage la fait à la sortie du virage)
    local headingOk = true
    if self.harvest ~= nil and self.chopper == nil and not self.geo.trailed then
        local _, _, hx, hz = self.io:tractorPose()
        if hx ~= nil and hz ~= nil then
            headingOk = abs(F.angle(dx, dz, hx, hz)) <= FieldWorkTask.LOWER_ANGLE_HARVEST
        end
    end
    -- [FP-DEBUT ventor-baisse-entree]
    -- (24/12, Ventor 4150 champ 56, passes du dégagement d'entrée : coupe 3,0 m de côté et 18° de biais au point de
    -- baisse, à 8,7-10,8 km/h : baisse manquée au point 100, faite au point 102) arracheuse, point de baisse du
    -- dégagement d'entrée : baisse au point même un peu de côté ou de biais (ROOT_LOWER_SIDE_K x largeur,
    -- ROOT_LOWER_ANGLE), et vitesse de travail dans les ROOT_LOWER_SLOW m avant
    -- (jamais pendant un trajet hors plan : coupe posée en traversant)
    local rootLow = w ~= nil and w.rootEntry == true and self:longFront() and not (self.leg ~= nil and self.leg.virtual)
    if rootLow then
        sideMax = max(sideMax, (self.geo.width or 0) * FieldWorkTask.ROOT_LOWER_SIDE_K)
        local _, _, hx, hz = self.io:tractorPose()
        headingOk = hx == nil or hz == nil or abs(F.angle(dx, dz, hx, hz)) <= FieldWorkTask.ROOT_LOWER_ANGLE
    end
    -- [FP-FIN ventor-baisse-entree]
    if self.hereLower == i then -- [FP ventor-reprise-sur-place] côté et biais déjà admis à la reprise (rowUnderCut) : baisse ici
        sideMax, headingOk = math.huge, true
    end
    -- [FP-DEBUT arracheuse-coupe-au-travail]
    if self.leg ~= nil and self.leg.virtual and #self.queue > 0 then -- chemin sans ligne d'approche : avance comptée à la vraie coupe
        lead = lead + self:cutFront()
    end
    if self.loweredAt ~= i and self.cutLate ~= nil and self:cutLate(i, along, dx, dz) then -- début déjà passé : recul
        return nil
    end
    -- [FP-FIN arracheuse-coupe-au-travail]
    if self.loweredAt ~= i and along <= lead and along > -30 and side < sideMax and pathLeft <= FieldWorkTask.LOWER_PATH and headingOk then
        self.loweredAt = i
        self.toolTimeoutLogged = false
        self.cutAfterTurn = nil -- [FP arracheuse-coupe-au-travail]
        if self.geo.isPlough then
            self:ploughSide(i)
        end
        self:toolDown(along > -0.5 and string.format("%.1f m avant le début du rang", max(0, along))
            or string.format("%.1f m après le début du rang", -along), i)
        self:startRowStats(i)
        if self.forceLower == i then
            self.forceLower = nil
            self.hereLower = nil -- [FP ventor-reprise-sur-place]
        end
    end
    -- [FP-DEBUT Vigne-outil-pret-avant-rang 1.5.8.2]
    -- (2/12 21h44 et 21h46, 1.5.8.1, prétailleuse MP 122 : reprise puis sortie de demi-tour, outil baissé 0 à 4 m avant
    -- le rang, le jeu le dit en bas et en route tout de suite, le tracteur entre dans le rang pendant les 2,5 s de
    -- baisse) vigne : à l'entrée du rang, outil commandé en bas depuis moins que son temps de baisse (+ VINE_READY_EXTRA)
    -- = pas prêt : arrêt avant le rang le temps qu'il soit en bas et en route, puis départ
    local vineWait = false
    if self.opts ~= nil and self.opts.vineRows ~= nil and self.loweredAt == i and self.toolCmd == "down" and self.toolCmdTime ~= nil
        and along > -2 then
        vineWait = self.io:now() - self.toolCmdTime < 1000 * (self.geo.lowerTime or 1) + FieldWorkTask.VINE_READY_EXTRA
    end
    if self.loweredAt == i and self.toolCmd == "down" and (vineWait or not self:toolReady()) then
        if along <= FieldWorkTask.LOWER_STOP then
            if not self.waitToolLogged then
                self.waitToolLogged = true
                log("%s : outil pas encore prêt au début du rang %s : arrêt%s", self:name(), tostring(w.row),
                    vineWait and " (vigne : temps de baisse et mise en route avant d'entrer)" or "")
            end
            return 0
        end
    -- [FP-FIN Vigne-outil-pret-avant-rang 1.5.8.2]
        return max(0, (along - FieldWorkTask.LOWER_STOP) * FieldWorkTask.LOWER_SLOW)
    end
    self.waitToolLogged = false
    -- [FP ventor-baisse-entree] dégagement d'entrée : vitesse de travail en arrivant au point de baisse
    if rootLow and self.loweredAt ~= i and along > -2 and along <= FieldWorkTask.ROOT_LOWER_SLOW and self.workSpeed ~= nil then
        local ws = tonumber(self:workSpeed())
        if ws ~= nil and ws > 0 then
            if self.rootLowLog ~= i then
                self.rootLowLog = i
                log("%s : degagement d'entree : point de baisse %d a %.1f m (coupe %.1f m de cote) : vitesse de travail %.1f km/h jusqu'a la baisse",
                    self:name(), i, along, side, ws)
            end
            return ws
        end
    end
    return nil
end

-- (18/11, essai champ 5 : repli du point 5 au point 12, outil traîné à plus de 3 m de la ligne au point de baisse, puis
-- toute la ligne suivie outil levé) un morceau de travail n'est jamais roulé outil levé : baisse manquée, l'outil se
-- baisse dès que (a) on roule en avant sur un morceau de travail du plan (ni manœuvre, ni recul, ni liaison, ni
-- chemin ou approche hors plan) et (b) l'outil est revenu près de la ligne (écart <= tolérance de baisse de l'outil
-- traîné, cap <= CATCHUP_ANGLE) ; le morceau roulé outil levé avant est dit au journal. Renvoie true si l'outil
-- vient d'être baissé ici.
function FieldWorkTask:catchUpLower()
    local leg = self.leg
    local from = self.idx - 1
    local a, b = self.wps[from], self.wps[self.idx]
    local work = leg ~= nil and not leg.virtual and not leg.reverse and leg.mode == "tool" and leg.kind ~= "link" and self.toolCmd ~= "down"
        and a ~= nil and b ~= nil and self.an.down[from] == true and not b.reverse and not F.isManeuverPoint(a) and not F.isManeuverPoint(b)
        and a.kind ~= "link" and b.kind ~= "link"
    if not work then
        if self.skipFrom ~= nil and self.toolCmd ~= "down" then
            local k = math.min(self.skipTo or self.skipFrom, #self.wps)
            log("%s : ATTENTION outil jamais revenu sur la ligne : points %d à %d (%.0f m) roulés outil levé, reste à faire", self:name(),
                self.skipFrom, k, self.skipLen or 0)
        end
        self.skipFrom, self.skipTo, self.skipLen = nil, nil, nil
        if self.toolCmd ~= "down" and not (leg ~= nil and leg.virtual) then
            self.missedLower = nil -- fin du morceau de travail sans retour sur la ligne : la baisse suivante du plan reprend la main
        end
        return false
    end
    if self.state ~= "rang" then
        return false
    end
    if self.skipFrom == nil then
        self.skipFrom, self.skipTo, self.skipLen = from, from, 0
    elseif from > self.skipTo then
        for k = self.skipTo + 1, from do
            self.skipLen = self.skipLen + sqrt((self.wps[k].x - self.wps[k - 1].x) ^ 2 + (self.wps[k].z - self.wps[k - 1].z) ^ 2)
        end
        self.skipTo = from
    end
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    local lx, lz = F.left(dx, dz)
    local ox, oz, ux, uz = self.io:toolPose()
    local side = abs((ox - a.x) * lx + (oz - a.z) * lz)
    local head = abs(F.angle(dx, dz, ux, uz))
    -- (28/11) récolte, coupe portée devant : le cap de l'outil est pris vers la machine (à l'envers) : cap de la machine
    if self.harvest ~= nil and self.chopper == nil and not self.geo.trailed then
        local _, _, hx, hz = self.io:tractorPose()
        if hx ~= nil and hz ~= nil then
            head = abs(F.angle(dx, dz, hx, hz))
        end
    end
    local sideMax = max(FieldWorkTask.LOWER_SIDE, (self.geo.width or 0) * FieldWorkTask.LOWER_SIDE_K)
    local headMax = FieldWorkTask.CATCHUP_ANGLE
    -- (22/11, Big X champ 27 : baisse manquée au point 352 après une reprise en biais, 35 points roulés coupe levée dans
    -- le maïs) récolte (ensileuse, moissonneuse) : coupe large, rattrapage à une demi-largeur et 30° de cap
    local prof = self.geo.profile
    if prof ~= nil and prof.kind == "recolte" then
        sideMax = max(sideMax, (self.geo.width or 0) / 2)
        headMax = max(headMax, FieldWorkTask.CATCHUP_ANGLE_HARVEST)
    end
    if side > sideMax or head > headMax then
        local now = g_time or 0
        if (self.catchUpLogAt or -1e9) + 5000 <= now then
            self.catchUpLogAt = now
            log("%s : rattrapage refusé au point %d : outil à %.1f m de la ligne (max %.1f), cap %.0f° (max %.0f°)", self:name(), from,
                side, sideMax, math.deg(head), math.deg(headMax))
        end
        return false
    end
    -- morceau sauté : du premier point roulé outil levé jusqu'à l'outil
    local skipped = self.skipLen + max(0, (ox - a.x) * dx + (oz - a.z) * dz)
    log("%s : baisse de rattrapage au point %d : outil revenu sur la ligne (%.1f m de côté, cap %.0f°) ; morceau roulé outil levé du point %d jusqu'ici (%.0f m) : reste à faire",
        self:name(), from, side, math.deg(head), self.skipFrom, skipped)
    self.stats.catchUps = (self.stats.catchUps or 0) + 1
    self.stats.skippedM = (self.stats.skippedM or 0) + skipped
    self.skipFrom, self.skipTo, self.skipLen = nil, nil, nil
    self.lowerTarget = nil
    self.loweredAt = nil -- pas d'arrêt « outil pas prêt » en plein rang : il baisse en roulant
    self.forceLower = nil
    self.toolTimeoutLogged = false
    if self.geo.isPlough then
        self:ploughSide(from)
    end
    self:toolDown("rattrapage, outil revenu sur la ligne", from)
    self:startRowStats(from)
    return true
end

-- charrue : côté travaillé = celui du rang précédent (sinon à l'opposé du rang suivant)
function FieldWorkTask:ploughSide(i)
    local w = self.wps[i]
    local dx, dz = F.moveDir(self.wps, i)
    local lx, lz = F.left(dx, dz)
    local prev, nxt = nil, nil
    for k = i - 1, 1, -1 do
        local p = self.wps[k]
        if p.row ~= nil and p.row ~= w.row and (p.kind == "row" or p.kind == "headland") then
            prev = p
            break
        end
    end
    local leftWorked
    if prev ~= nil then
        leftWorked = (prev.x - w.x) * lx + (prev.z - w.z) * lz > 0
    else
        for k = i + 1, #self.wps do
            local p = self.wps[k]
            if p.row ~= nil and p.row ~= w.row and (p.kind == "row" or p.kind == "headland") then
                nxt = p
                break
            end
        end
        leftWorked = nxt ~= nil and (nxt.x - w.x) * lx + (nxt.z - w.z) * lz < 0 or false
    end
    log("%s : charrue : rang %s, côté travaillé à %s", self:name(), tostring(w.row), leftWorked and "gauche" or "droite")
    self.io:setPloughSide(leftWorked)
end

-- ------------------------------------------------------------------------------------------------------------
-- Journal des rangs
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:startRowStats(i)
    self.rowStats = { row = (self.wps[i + 1] or self.wps[i]).row, i = i, n = 0, sum = 0, max = 0, maxSettled = 0, dist = 0, start = self.io:now(), kmh = 0,
        kind = self.wps[i].kind }
end

function FieldWorkTask:recordLateral(e, ds, kmh)
    local st = self.rowStats
    if st == nil or self.toolCmd ~= "down" then
        return
    end
    st.dist = st.dist + ds
    st.kmh = st.kmh + kmh * ds
    local a = abs(e)
    st.n, st.sum, st.max = st.n + 1, st.sum + a, max(st.max, a)
    if st.dist >= FieldWorkTask.SETTLE then
        st.maxSettled = max(st.maxSettled, a)
    end
end

function FieldWorkTask:endRowStats(i)
    local st = self.rowStats
    if st == nil then
        return
    end
    self.rowStats = nil
    self.stats.rows = self.stats.rows + 1
    self.stats.workM = self.stats.workM + st.dist
    self.stats.maxLateral = max(self.stats.maxLateral or 0, st.maxSettled)
    self.lastRow = st
    log("%s : %s %s fini au point %s : %.0f m en %.0f s, écart de l'outil max %.2f m (établi %.2f m), moyen %.2f m, %.1f km/h", self:name(),
        st.kind == "headland" and "tour de fourrière" or "rang", tostring(st.row), tostring(i), st.dist, (self.io:now() - st.start) / 1000, st.max,
        st.maxSettled, st.n > 0 and st.sum / st.n or 0, st.dist > 0 and st.kmh / st.dist or 0)
end

-- ------------------------------------------------------------------------------------------------------------
-- Conduite d'un tronçon
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:legSpeed(leg, s)
    local g = self.geo
    local speed
    if leg.virtual then
        speed = leg.speed or F.TRANSIT_SPEED
        -- [FP Reprise-pose-sur-place] tronçon d'approche roulé outil baissé (reprise sur place) : vitesse de travail
        if leg.workDown and self.toolCmd == "down" then
            speed = min(speed, self:workSpeed())
        end
    elseif leg.reverse then
        speed = g.trailed and F.REVERSE_SPEED_TRAILED or F.REVERSE_SPEED
    elseif leg.mode == "tool" then
        if self.toolCmd == "down" then
            speed = self:workSpeed() -- (17/11) limite de l'outil, régulateur s'il est plus bas, sinon WORK_SPEED : FieldWorkTaskSpeed.lua
        else
            speed = F.APPROACH_SPEED
        end
    elseif leg.kind == "link" then
        speed = F.TRANSIT_SPEED
    else
        speed = F.TURN_SPEED
    end
    if leg.virtual and leg.reverse then
        speed = g.trailed and F.REVERSE_SPEED_TRAILED or F.REVERSE_SPEED
    end
    -- [FP-DEBUT Vigne-vitesse-manoeuvre 1.5.7.7]
    -- (2/12 21h00, log 1.5.7.6, 207 V Vario + prétailleuse, vigne 249) demi-tour remplacé par un chemin : 9,9 km/h
    -- au départ, 4,6 puis 8,3 km/h dans le virage (chemin à TRANSIT_SPEED 15, borné seulement par le rayon).
    -- En vigne, tout tronçon en avant hors travail (demi-tour, chemin, approche) au plus VINE_MOVE_SPEED km/h.
    if self.opts ~= nil and self.opts.vineRows ~= nil and not leg.reverse
        and not (leg.mode == "tool" and self.toolCmd == "down") then
        speed = math.min(speed, FieldWorkTask.VINE_MOVE_SPEED)
        -- roues braquées presque à fond : VINE_LOCK_SPEED km/h (capture 2/12 : accélère braqué à fond et ripe)
        local v = self.vehicle
        if v ~= nil and type(v.rotatedTime) == "number" and type(v.maxRotTime) == "number" and v.maxRotTime > 0.05 then
            local minRot = type(v.minRotTime) == "number" and math.abs(v.minRotTime) > 0.05 and math.abs(v.minRotTime) or v.maxRotTime
            local lim = v.rotatedTime >= 0 and v.maxRotTime or minRot
            if math.abs(v.rotatedTime) >= FieldWorkTask.VINE_LOCK_SHARE * lim then
                speed = math.min(speed, FieldWorkTask.VINE_LOCK_SPEED)
                if not leg.vineLockLogged then
                    leg.vineLockLogged = true
                    log("%s : vigne : roues braquées à %.0f %%, vitesse bornée à %.0f km/h", self:name(), math.abs(v.rotatedTime) / lim * 100, FieldWorkTask.VINE_LOCK_SPEED)
                end
            end
        end
    end
    -- [FP-FIN Vigne-vitesse-manoeuvre 1.5.7.7]
    if not leg.reverse then
        speed = F.curveSpeed(leg.ref, s, max(6, speed / 3.6 * 2), speed)
        local exitBase = speed -- [FP vitesse-sortie-virage]
        -- [FP-DEBUT vitesse-virage-anticipe] virage net devant (pulvé à 25 km/h qui zigzaguait à chaque coin)
        if F.cornerSpeed ~= nil and speed > F.TURN_SPEED then
            local v, d, turn, radius = F.cornerSpeed(leg.ref, s, speed)
            if d ~= nil and v < speed then
                local key = math.floor((s + d) / 10)
                if leg.cornerLogKey ~= key then
                    leg.cornerLogKey = key
                    log("%s : virage à %.0f m (%.0f°, rayon %.1f m) : %.1f -> %.1f km/h", self:name(), d, math.deg(turn), radius, speed, v)
                end
                speed = v
            end
        end
        -- [FP-FIN vitesse-virage-anticipe]
        -- [FP-DEBUT vitesse-sortie-virage]
        if exitBase > F.TURN_SPEED and FieldWorkTask.EXIT_ON then
            speed = self:cornerExitSpeed(leg, s, speed)
        else
            -- courbe lente : point de départ de la remontée progressive tenu à jour
            leg.exitV, leg.exitT = speed, self.io:now()
        end
        -- [FP-FIN vitesse-sortie-virage]
    end
    return speed
end

-- [FP-DEBUT vitesse-sortie-virage]
-- Sortie de virage : pas de remise en vitesse tant que les roues sont braquées (rayon réel des roues x CURVE_SPEED)
-- ou que le tracteur n'est pas dans l'axe de la ligne (EXIT_HEAD_MIN..EXIT_HEAD_MAX degrés) ; ensuite, remise en
-- vitesse progressive (EXIT_ACCEL km/h par s). Seulement au-dessus de TURN_SPEED (manœuvres non touchées).
FieldWorkTask.EXIT_ON = true
FieldWorkTask.EXIT_HEAD_MIN = 5     -- degrés d'écart de cap sans effet
FieldWorkTask.EXIT_HEAD_MAX = 25    -- degrés d'écart de cap = vitesse mini de virage
FieldWorkTask.EXIT_ACCEL = 2        -- km/h par seconde au plus en reprenant de la vitesse
FieldWorkTask.EXIT_STEER_MIN = 0.25 -- part du braquage maxi sans effet (corrections en ligne droite)

function FieldWorkTask:steerShare()
    local v = self.vehicle
    if v ~= nil and type(v.rotatedTime) == "number" and type(v.maxRotTime) == "number" and v.maxRotTime > 0.05 then
        local minRot = type(v.minRotTime) == "number" and math.abs(v.minRotTime) > 0.05 and math.abs(v.minRotTime) or v.maxRotTime
        local lim = v.rotatedTime >= 0 and v.maxRotTime or minRot
        return math.min(1, math.abs(v.rotatedTime) / lim)
    end
    return nil
end

function FieldWorkTask:cornerExitSpeed(leg, s, speed)
    local g, io = self.geo, self.io
    local limit, why = speed, nil
    -- roues braquées : rayon réel
    local share = self:steerShare()
    if share ~= nil and share > FieldWorkTask.EXIT_STEER_MIN then
        local a = share * (g.maxSteer or math.rad(40))
        local radius = (g.wheelBase or 2.8) / math.max(math.tan(a), 1e-3)
        local v = max(F.CORNER_MIN, radius * F.CURVE_SPEED)
        if v < limit then
            limit, why = v, string.format("roues braquées %.0f %% (rayon %.1f m)", share * 100, radius)
        end
    end
    -- tracteur pas dans l'axe de la ligne
    if io.tractorPose ~= nil then
        local _, _, hx, hz = io:tractorPose()
        if hx ~= nil then
            local tx, tz = F.Ref.tangent(leg.ref, s, 1.5)
            local err = math.deg(abs(F.angle(hx, hz, tx, tz)))
            local lo, hi = FieldWorkTask.EXIT_HEAD_MIN, FieldWorkTask.EXIT_HEAD_MAX
            if err > lo then
                local t = math.min(1, (err - lo) / (hi - lo))
                local v = speed - (speed - F.CORNER_MIN) * t
                if v < limit then
                    limit, why = v, string.format("cap à %.0f° de la ligne", err)
                end
            end
        end
    end
    local now = io:now()
    local out = limit
    -- remise en vitesse progressive après un ralentissement (virage devant ou sortie)
    if leg.exitV ~= nil and leg.exitT ~= nil and out > leg.exitV then
        out = min(out, leg.exitV + FieldWorkTask.EXIT_ACCEL * max(0, now - leg.exitT) / 1000)
        if why == nil and out < limit then
            why = "remise en vitesse progressive"
        end
    end
    leg.exitV, leg.exitT = out, now
    if why ~= nil and out < speed then
        local key = why:sub(1, 6) .. math.floor(s / 10)
        if leg.exitLogKey ~= key then
            leg.exitLogKey = key
            log("%s : sortie de virage : %s : %.1f -> %.1f km/h", self:name(), why, speed, out)
        end
    end
    return out
end
-- [FP-FIN vitesse-sortie-virage]
FieldWorkTask.KEEP_ON_MS = 1000 -- ms : contrôle outil en route au travail
FieldWorkTask.VINE_MOVE_SPEED = 6 -- km/h : vigne, en avant hors travail
FieldWorkTask.VINE_LOCK_SPEED = 3 -- km/h : vigne, roues braquées presque à fond
FieldWorkTask.VINE_LOCK_SHARE = 0.8

-- S devant ou juste derrière : la ligne tourne à gauche et à droite entre s - CURVE_S_BACK et s + CURVE_S_AHEAD
function FieldWorkTask:curveIsS(ref, s)
    local step, eps = FieldWorkTask.CURVE_LOOK_STEP, FieldWorkTask.CURVE_S_EPS
    local left, right = false, false
    local d = -FieldWorkTask.CURVE_S_BACK
    while d <= FieldWorkTask.CURVE_S_AHEAD do
        local k = F.curvature(ref, math.max(0, s + d), step)
        if k > eps then left = true elseif k < -eps then right = true end
        if left and right then return true end
        d = d + step
    end
    return false
end

function FieldWorkTask:driveLeg(dt)
    if self.leg ~= nil and self.leg.hand ~= nil and self.driveHand ~= nil then -- [FP arracheuse-equerre]
        return self:driveHand(self.leg, dt)
    end
    local leg, g, io = self.leg, self.geo, self.io
    local px, pz, hx, hz = io:tractorPose()
    local ox, oz, ux, uz = io:toolPose()
    local kmh = io:speed()
    local cx, cz = px, pz
    if leg.mode == "tool" then
        cx, cz = ox, oz
    end
    -- [FP ventor-bras-1er-tour] lu par FieldWorkTaskPipeFold.lua
    io.longFront = self:longFront()
    local wr = self.wps[self.idx]
    if wr ~= nil and (wr.kind ~= "turn" or wr.rootEntry == true) then -- manœuvre d'angle : comme le morceau d'avant
        io.firstRing = wr.ring == 1 or wr.rootEntry == true
    end
    local s, e = F.Ref.project(leg.ref, cx, cz, leg.sHint, F.WINDOW)
    leg.sHint = s
    local ds = leg.lastS ~= nil and abs(s - leg.lastS) or 0
    leg.lastS = s
    local sEnd = leg.ref.sEnd

    -- garde-fou des manœuvres et reculs (pas des rangs en avant, ni du chemin du chercheur qui a ses propres règles) :
    -- jamais hors du champ (et de sa bordure permise), jamais loin du tracé en recul ou en détour
    local guarded = leg.reverse or leg.maneuver ~= nil or leg.label == "détour" or leg.label == "dégagement"
    if guarded and leg.label ~= "chemin" and leg.label ~= "approche" then
        local onField = io.onField
        local why = nil
        -- seulement au passage du bord (un tronçon commencé dehors, par ex. au bout d'un rang du plan, peut y revenir)
        local inT = onField == nil or onField(io, px, pz)
        local inO = onField == nil or not self:toolWatched() or onField(io, ox, oz) -- (17/11) coupe devant : voir toolWatched
        local wasT, wasO = leg.inT, leg.inO
        leg.inT, leg.inO = inT, inO
        -- recul du carré d'entrée prolongé hors du champ par l'entrée (plan, points entryBack) : sortie voulue
        local entryBack = leg.entryBack == true or (leg.reverse and not leg.virtual and leg.k1 ~= nil and self.wps[leg.k1] ~= nil and self.wps[leg.k1].entryBack == true)
        -- [FP arracheuse-recul-entree] passes d'entrée de l'arracheuse (avance et recul par le passage) : sortie voulue
        if not entryBack and not leg.virtual and leg.k1 ~= nil and self.wps[leg.k1] ~= nil and self.wps[leg.k1].rootEntry == true then
            entryBack = true
        end
        if leg.fieldOff then
            entryBack = true -- [FP angles-toutes-machines] « limité au champ » pas contrôlé pour cette manœuvre
        end
        if entryBack then
            -- rien : le tracteur sort par l'entrée, la coupe reste au bord
        elseif wasT == true and not inT and self.angleShortBack ~= nil and self:angleShortBack("bord du champ") then
            -- [FP arracheuse-angle-recul-place] recul de l'angle arrêté au bord : la suite est recalculée d'ici
        elseif wasT == true and not inT and leg.reverse and self:longFront() and s >= sEnd * FieldWorkTask.ANGLE_BACK_ENOUGH
            and self.queue ~= nil and self.queue[1] ~= nil and not self.queue[1].reverse
            and string.find(tostring(leg.label), "angle : recul", 1, true) == 1 then
            -- [FP ventor-angle-courbe] recul du nettoyage de l'angle presque fini et tracteur au bord : la passe suivante
            -- part d'ici, en avant (avant : manœuvre abandonnée, puis chemin cherché vers un point entouré d'obstacles)
            leg.stopped = true
            log("%s : %s : bord du champ atteint par le tracteur en (%.1f, %.1f) après %.1f m sur %.1f m : passe suivante d'ici",
                self:name(), tostring(leg.label), px, pz, s, sEnd)
        elseif wasT == true and not inT then
            why = string.format("tracteur hors du champ en (%.1f, %.1f)", px, pz)
        elseif wasO == true and not inO then
            why = string.format("outil hors du champ en (%.1f, %.1f)", ox, oz)
        elseif (leg.reverse or leg.virtual) and s > 0 and s < sEnd
            and abs(e) > ((leg.angle and not leg.reverse) and FieldWorkTask.OFF_PLAN or FieldWorkTask.MAX_DEVIATION) then -- angle en avant : comme un coin du plan
            why = string.format("%.1f m d'écart au tracé", abs(e))
        end
        if why ~= nil then
            io:hold(dt)
            self:onLeaveGuard(why)
            return
        end
    end

    -- [FP arracheuse-angle-recul-place] recul du nettoyage de l'angle : pas plus loin que le bord du champ pour l'arrière de
    -- la machine, dès qu'il est assez long pour la suite
    if leg.reverse and leg.angleBack ~= nil and not leg.stopped and self:angleRearOut(px, pz, hx, hz) then
        self:angleShortBack("arrière de la machine au bord du champ")
    end

    -- (18/11, champ 52 : bout de fourrière du plan à l'envers après une boucle, outil parti à 105 m de la ligne) :
    -- tronçon du plan en avant perdu, jamais de conduite à l'aveugle
    if not leg.virtual and not leg.reverse and abs(e) > FieldWorkTask.OFF_PLAN and s < sEnd then
        io:hold(dt)
        self:onLeaveGuard(string.format("%.1f m d'écart au plan", abs(e)))
        return
    end
-- [FP-DEBUT arracheuse-angle-rentrant-direct]
    -- virage d'un angle rentrant (en avant, sur l'outil) : loin de son chemin, arrêt et suite du plan, jamais de tours sur place
    if leg.innerTurn and s < sEnd and abs(e) > FieldWorkTask.INNER_LOST then
        io:hold(dt)
        self:onLeaveGuard(string.format("%.1f m d'écart au virage de l'angle rentrant", abs(e)))
        return
    end
-- [FP-FIN arracheuse-angle-rentrant-direct]

    if self:pathGuard(leg, px, pz, ox, oz) then io:hold(dt) return end -- (17/11) chemin / approche : jamais hors du champ + bordure, voir FieldWorkTaskApproach.lua

    -- point visé du plan (sauvegarde)
    if not leg.virtual then
        local k = leg.k1
        for i = leg.k0, leg.k1 do
            if F.legS(leg, i) > s + 0.01 then
                k = i
                break
            end
        end
        self.idx = k
        if leg.maneuverAt ~= nil and k >= leg.maneuverAt then
            self:noteManeuver(leg)
        end
        -- levée au point de levée (outil sur la ligne)
        if leg.mode == "tool" and self.toolCmd == "down" then
            for i = math.max(1, leg.k0 - 1), leg.k1 do
                if self.wps[i].raise and self.raisedAt ~= i and F.legS(leg, i) <= s + F.CUSP_TOL then
                    self.raisedAt = i
                    if not (self.wps[i].rootFinish and self.cornerFinishStart ~= nil and self:cornerFinishStart(i)) then -- [FP arracheuse-fin-rang-ramasseuse]
                        self:toolUp("fin du rang", i)
                    end
                    break
                end
            end
        end
        if leg.mode == "tool" and not leg.reverse and self.toolCmd == "down" then
            self:recordLateral(e, ds, kmh)
        end
    end

    -- recherche d'alignement : finie dès que tracteur et outil sont dans le même axe
    if leg.untilAligned and not leg.stopped then
        local gamma = abs(F.wrap(F.heading(hx, hz) - F.heading(ux, uz)))
        if gamma <= FieldWorkTask.ALIGN_HITCH then
            log("%s : aligné (attelage %.1f°) après %.1f m", self:name(), math.deg(gamma), max(0, s))
            leg.stopped = true
        end
    end

    -- bout du tronçon
    -- [FP manoeuvre-recul-jusqu-au-cap] arracheuse : recul de manœuvre au bout mais pas au cap : prolongé braqué
    if leg.cusp and not leg.stopped and s >= sEnd - F.CUSP_TOL and self:reverseToHeading(leg, dt, px, pz, hx, hz) then
        return
    end
    if leg.cusp then
        if s >= sEnd - F.CUSP_TOL or leg.stopped then
            leg.stopped = true
            io:hold(dt)
            -- [FP-DEBUT Fin-troncon-immobile] position immobile depuis STILL_MS = arrêté, même si la vitesse lue reste figée
            local still = false
            local now = io:now()
            local st = leg.still
            if st == nil or (px - st.x) * (px - st.x) + (pz - st.z) * (pz - st.z) > FieldWorkTask.STILL_DIST * FieldWorkTask.STILL_DIST then
                leg.still = { x = px, z = pz, t = now }
            elseif now - st.t >= FieldWorkTask.STILL_MS then
                still = true
            end
            if still and abs(kmh) > FieldWorkTask.STOPPED_KMH and not leg.stillLogged then
                leg.stillLogged = true
                log("%s : bout du tronçon : immobile depuis %.1f s (vitesse lue %.1f km/h, figée) : compté arrêté", self:name(),
                    (now - st.t) / 1000, kmh)
            end
            if abs(kmh) <= FieldWorkTask.STOPPED_KMH or still then
            -- [FP-FIN Fin-troncon-immobile]
                -- jamais de recul outil baissé
                local nextRev = self:nextLegReverse(leg)
                -- [FP arracheuse-fin-rang-ramasseuse] coin : outil gardé baissé pour l'avance de la ramasseuse (pas de
                -- recul outil baissé : levée avant le recul au repère, endLeg « cornerup »)
                if nextRev and self.cornerFin ~= nil and leg.k1 == self.cornerFin.i then
                    nextRev = false
                end
                if nextRev and self.toolCmd == "down" then
                    self:toolUp("avant un recul", self.idx)
                end
                if nextRev and not self:toolRaised() then
                    self:setState("outil")
                    self:noteWait("outil pas relevé avant le recul")
                    return
                end
                self:endLeg()
            end
            return
        end
    elseif s >= sEnd then
        self:endLeg()
        return
    end

    if leg.toolEv ~= nil and self:angleTool(leg, s, kmh) then -- [FP angles-toutes-machines] outil attendu avant de travailler
        io:hold(dt)
        self:setState("outil")
        self:noteWait("outil pas encore baissé au début du rang")
        return
    end
    local speed = self:legSpeed(leg, s)
    if leg.cusp then
        speed = F.stopSpeed(sEnd - s, speed)
    end
    local cap = self:handleLower(kmh)
    if self.leg ~= leg then -- [FP arracheuse-coupe-au-travail] recul au début du rang lancé
        io:hold(dt)
        return
    end
    -- [FP-DEBUT arracheuse-coupe-au-travail]
    if self.cutWatch ~= nil and self:cutWatch(leg) then
        io:hold(dt)
        if self.leg == leg then
            self:noteWait("coupe pas encore au travail")
        end
        return
    end
    -- [FP-FIN arracheuse-coupe-au-travail]
    -- vigne : pulvé laissé arrêté au départ / à la reprise, mis en route dès que le tracteur roule
    if self.vineSprayWait and self.io.keepToolOn ~= nil and self.io:speed() > 0.5 then
        self.vineSprayWait = nil
        local started = self.io:keepToolOn()
        log("%s : vigne : tracteur en mouvement, outil mis en route (%s)", self:name(), tostring(started))
    end
    -- [FP-DEBUT Outil-allume-au-travail 1.5.7.8] outil baissé au travail : remis en route s'il est arrêté (toutes les KEEP_ON_MS)
    if self.toolCmd == "down" and leg.mode == "tool" and self.io.keepToolOn ~= nil then
        local now = self.io:now()
        if now - (self.keepOnAt or -1e9) >= FieldWorkTask.KEEP_ON_MS then
            self.keepOnAt = now
            local started, refused = self.io:keepToolOn()
            if started ~= nil then
                log("%s : outil baissé mais arrêté : remis en route (%s)", self:name(), started)
            end
            if refused ~= nil and refused ~= self.keepOnRefused then
                log("%s : outil baissé mais arrêté, le jeu refuse la mise en route (%s)", self:name(), refused)
            end
            self.keepOnRefused = refused
        end
    end
    -- [FP-FIN Outil-allume-au-travail 1.5.7.8]
    if cap ~= nil then
        speed = min(speed, cap)
        if cap <= 0 then
            io:hold(dt)
            self:setState("outil")
            self:noteWait("outil pas encore baissé au début du rang")
            return
        end
    end
    if self.state == "outil" then
        self:startLegState(leg)
    end

    local frac
    local W, maxSteer = g.wheelBase, g.maxSteer
    if leg.reverse and leg.mode == "tool" then
        -- outil traîné en recul : angle d'attelage
        local look = max(F.LOOK_REVERSE_TOOL, 1.2 * ((g.L or 0) + 1))
        local gx, gz = F.Ref.point(leg.ref, s + look)
        local gamma
        local kappa = F.curvature(leg.ref, s, look)
        -- (28/11, champ 7, 728 + BiG Pack 1290 : h 0.7 L 4.0, zone de travail (pick-up) à 2.9 m derrière le tracteur,
        -- 1,8 m DEVANT l'essieu de la presse ; recul piloté sur le pick-up comme si c'était l'essieu : fin de recul à
        -- 2,7 m de côté, puis mise en portefeuille et 3 m d'écart) recul piloté sur l'essieu de l'outil, comme en avant
        -- (F.steerForwardTrailed) : point de travail ramené sur l'essieu, écart gx retiré
        local c = (g.behind or ((g.h or 0) + (g.L or 0))) - (g.h or 0) - (g.L or 0)
        local alx, alz = F.left(ux, uz)
        local ax, az = ox + ux * c - alx * (g.gx or 0), oz + uz * c - alz * (g.gx or 0)
        if FieldWorkTask.REVERSE_ON_AXLE then
            gx, gz = F.Ref.point(leg.ref, s + look - c)
        else
            ax, az = ox, oz
        end
        frac, gamma = F.steerReverseTrailed(ax, az, ux, uz, hx, hz, gx, gz, max(g.L or 0, 0.5), look, W, maxSteer, kappa, g.h or 0)
        local nowR = io.now ~= nil and io:now() or 0
        if nowR - (leg.revLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
            leg.revLogAt = nowR
            log("%s : recul traîné point %d : écart %.2f m, %.1f km/h, braquage %.2f, attelage %.1f°", self:name(), self.idx or 0, e or 0, kmh or 0,
                frac or 0, math.deg(gamma or 0))
        end
        if abs(gamma) > F.HITCH_STOP then
            log("%s : ATTENTION angle d'attelage %.0f° en recul (mise en portefeuille) : arrêt, avance pour se réaligner", self:name(),
                math.deg(gamma))
            io:hold(dt)
            self:straighten()
            return
        end
        if abs(gamma) > math.rad(20) then
            speed = min(speed, 1.5)
        end
    elseif leg.reverse then
-- [FP-DEBUT Recul-articule 1.4.3.1]
        -- machine articulée : pilotée depuis sa partie arrière, qui mène en recul (FieldWorkTaskGame : reversePose)
        local rx, rz, rhx, rhz, rW, rOff = nil, nil, nil, nil, nil, nil
        if io.reversePose ~= nil then
            rx, rz, rhx, rhz, rW, rOff = io:reversePose()
        end
        if rx ~= nil then
-- [FP-DEBUT Recul-articule2 1.4.3.2]
            -- visée à au moins RECUL_ARTIC_LOOK empattements : une longue articulée qui vise 3,5 m zigzague
            local tx, tz = F.Ref.point(leg.ref, s + rOff + max(F.LOOK_REVERSE, FieldWorkTask.RECUL_ARTIC_LOOK * rW))
            frac = F.steerReverse(rx, rz, rhx, rhz, tx, tz, rW, maxSteer)
-- [FP-DEBUT Recul-articule3 1.4.3.3]
            -- l'articulation suit en retard : braquage borné et recul lent, sinon elle se casse
            frac = F.clamp(frac, -FieldWorkTask.RECUL_ARTIC_STEER, FieldWorkTask.RECUL_ARTIC_STEER)
            speed = min(speed, FieldWorkTask.RECUL_ARTIC_KMH)
            local nowJ = io.now ~= nil and io:now() or 0
            if ADAutonomousManager ~= nil and ADAutonomousManager.log ~= nil and nowJ - (leg.articJournalAt or -1e9) >= 2000 then
                leg.articJournalAt = nowJ
                ADAutonomousManager.log("%s : recul articulé point %d : écart %.2f m, %.1f km/h, braquage %.2f, arrière à %.1f m, empattement %.1f m",
                    self:name(), self.idx or 0, e or 0, kmh or 0, frac or 0, rOff or 0, rW or 0)
            end
-- [FP-FIN Recul-articule3 1.4.3.3]
            local nowA = io.now ~= nil and io:now() or 0
            if nowA - (leg.articLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
                leg.articLogAt = nowA
                log("%s : recul articulé point %d : écart %.2f m, %.1f km/h, braquage %.2f, arrière à %.1f m, empattement %.1f m", self:name(),
                    self.idx or 0, e or 0, kmh or 0, frac or 0, rOff or 0, rW or 0)
            end
-- [FP-FIN Recul-articule2 1.4.3.2]
        else
-- [FP-FIN Recul-articule 1.4.3.1]
        local tx, tz = F.Ref.point(leg.ref, s + F.LOOK_REVERSE)
        frac = F.steerReverse(px, pz, hx, hz, tx, tz, W, maxSteer)
-- [FP-DEBUT Recul-articule 1.4.3.1]
        end
-- [FP-FIN Recul-articule 1.4.3.1]
    elseif leg.mode == "tool" and g.trailed then
        frac = self:steerTrailedForward(leg, s, e, ds, kmh, ox, oz, ux, uz, hx, hz) -- (17/11) sans oscillation, voir FieldWorkTaskFollow.lua
    elseif leg.mode == "tool" and leg.tref ~= nil and not self:rootCutLeads(leg, s) then -- [FP arracheuse-coupe-dirige]
        -- (1.2.1.3) outil porté baissé dans une manœuvre : le tracteur suit ses points (FieldWorkTaskFollow.buildLeg)
        local st = F.Ref.project(leg.tref, px, pz, leg.tsHint, F.WINDOW)
        leg.tsHint = st
        local tx, tz = F.Ref.point(leg.tref, st + F.LOOK_TURN)
        frac = F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer)
    elseif leg.mode == "tool" and self.opts ~= nil and self.opts.vineRows ~= nil and not g.trailed then
        -- (01/12, vigne 249 : arrive de travers à l'entrée des rangs) vigne, outil porté : le TRACTEUR suit la ligne
        -- (l'outil, dans son axe, suit derrière), jamais l'outil : le tracteur entre aligné dans le rang
        frac = self:steerVineTractor(leg, kmh, px, pz, hx, hz, ox, oz, ux, uz, e)
    elseif leg.mode == "tool" then
        -- l'outil suit la ligne : point visé décalé de la distance tracteur -> outil et de l'écart de l'outil
        -- (28/11, champ 13 : semoir derrière + cultivateur devant, zigzag, outil 2,65 m à côté en moyenne) distance
        -- tracteur -> outil SUIVI mesurée sur place : la fiche donne le milieu de l'ensemble (6,5 m devant à 3 m
        -- derrière : -1,8 m), le semoir suivi est 2,7 m derrière : le point visé tombait derrière le tracteur
        local behind = g.behind or 0
        local live = (px - ox) * hx + (pz - oz) * hz
        if abs(live - behind) > FieldWorkTask.BEHIND_LIVE_GAP then
            if not leg.behindLogged then
                leg.behindLogged = true
                log("%s : outil suivi à %.1f m derrière le tracteur (fiche de l'ensemble : %.1f m) : point visé calé sur l'outil suivi", self:name(), live, behind)
            end
            behind = live
        end
        local look = F.clamp(abs(kmh) / 3.6 * F.LOOK_TIME, F.LOOK_MIN, F.LOOK_MAX)
        -- (28/11, 1.3.6.8, champ 13, 7R + cultivateur avant + semoir arrière : rang 10 après le demi-tour, écart
        -- ±0,7 m et cap ±12° sans jamais s'amortir, visée 3,5 m) outil suivi mesuré sur place (ensemble AV+AR) :
        -- visée d'au moins LIVE_LOOK_WB empattements, plus loin en roulant vite ; les autres outils portés : inchangé
        if behind ~= (g.behind or 0) then
            look = max(look, FieldWorkTask.LIVE_LOOK_WB * (W or 2.8), abs(kmh) / 3.6 * F.LOOK_TIME + (W or 2.8))
        end
        local sT = s + look
        local lx0, lz0 = F.Ref.point(leg.ref, sT)
        local tdx, tdz = F.Ref.tangent(leg.ref, sT, 1.5)
        local lx, lz = F.left(tdx, tdz)
        local tpx, tpz = F.Ref.tangent(leg.ref, s, 1.5)
        local fb = 0
        -- (28/11, 1.3.6.9, champ 13 : outil avant suivi « cap outil 180° », correction toujours à 0) outil dont le repère
        -- regarde vers l'arrière (outil avant) : cap pris à 180° près
        local uA = abs(F.angle(tpx, tpz, ux, uz))
        if behind < 0 and uA > math.pi / 2 then
            uA = math.pi - uA
        end
-- [FP-DEBUT Outil-loin-devant]
        -- (16/12, champ 56, Varitron 470 : arracheur 9 m devant le point de conduite, « serpent » au 1er tour : écart
        -- -2,85 -> +4,85 m dans deux courbes de 9,2 m de rayon, point visé 6 m devant le point de conduite seulement,
        -- décalage intérieur plafonné à 3 m) outil suivi loin devant : point visé à « visée » devant l'OUTIL, décalage
        -- intérieur exact (le point de conduite roule sur le rayon √(R² - d²)), correction de l'écart gelée dans les
        -- courbes serrées (elle relance l'oscillation à la sortie)
        local farD = (behind <= -FieldWorkTask.FRONT_FAR) and -behind or nil
        local farKap = farD ~= nil and F.curvature(leg.ref, s - farD, farD + look) or 0
        local farBend = farD ~= nil and abs(farKap) > FieldWorkTask.FRONT_FAR_FB_CURV
        if uA <= math.rad(F.FB_HEADING_MAX) and not farBend then
-- [FP-FIN Outil-loin-devant]
            leg.fbInt = F.clamp(leg.fbInt - F.FB_INTEGRAL * e * ds, -F.FB_MAX, F.FB_MAX)
            fb = F.clamp(-F.FB_GAIN * e + leg.fbInt, -F.FB_MAX, F.FB_MAX)
        end
        local tx = lx0 + tdx * behind - lx * g.gx + lx * fb
        local tz = lz0 + tdz * behind - lz * g.gx + lz * fb
        -- (28/11, 1.3.6.9, champ 13 et 27 : « sort trop dans les angles », outil avant 5,4 m devant, écart -3,4 m dans les
        -- courbes de 13 m) outil suivi DEVANT le tracteur : le point visé recule sur la courbe (pas sur la tangente, qui
        -- sort à l'extérieur) et passe à l'intérieur de κ·d²/2 (le tracteur roule à l'intérieur de l'outil avant).
        -- Outil derrière : inchangé (le décalage extérieur de la tangente est juste)
-- [FP-DEBUT Outil-loin-devant]
        local farShift, farDirect, farBias = nil, nil, nil
        if farD ~= nil and FieldWorkTask.FRONT_ON_CURVE then
            local ax, az = F.Ref.point(leg.ref, sT)
            local adx, adz = F.Ref.tangent(leg.ref, sT, 1.5)
            local alx, alz = F.left(adx, adz)
            local shift = 0
            if abs(farKap) > 1e-4 then
                local R = 1 / abs(farKap)
                local Rr = (W or 2.8) / math.tan(max(maxSteer or math.rad(40), math.rad(10)))
                if R * R - farD * farD > Rr * Rr then
                    shift = R - math.sqrt(R * R - farD * farD)
                else
                    shift = R - Rr -- courbe plus serrée que ce que l'outil peut suivre : point de conduite au braquage maxi
                end
                shift = F.clamp(shift, 0, FieldWorkTask.FRONT_FAR_SHIFT_MAX) * (farKap > 0 and 1 or -1)
            end
            farShift = shift
            tx = ax + alx * (shift - g.gx + fb)
            tz = az + alz * (shift - g.gx + fb)
            -- (16/12, courbes de 9,2 m du champ 56 : un point de conduite qui vise un point ne laisse pas l'arracheur dans la
            -- courbe) outil loin devant sans décalage de côté : on pilote directement la direction de l'OUTIL. Un point
            -- d devant l'essieu arrière part de biais de b = atan(d·tan(braquage) / empattement) par rapport à la machine :
            -- braquage = celui qui donne à l'outil le cap de la ligne (pris un peu devant, retard des roues) + le retour sur
            -- la ligne sur FRONT_FAR_RETURN m. Le biais (jusqu'à ~65°) laisse l'outil tenir une courbe plus serrée que son
            -- rayon mini en continu.
            if abs(g.gx or 0) < 0.05 then
                local ldx, ldz = F.Ref.tangent(leg.ref, s + abs(kmh) / 3.6 * FieldWorkTask.FRONT_FAR_LEAD, 1.5)
                local llx, llz = F.left(ldx, ldz)
-- [FP-DEBUT arracheuse-suivi-coupe]
                -- (19/12, champ 56, Varitron 470 : coupe 0,7 à 1,6 m à droite de la ligne dans les courbes et à leur
                -- sortie, à 9-10 km/h ; la correction lente de l'écart calculée mais jamais appliquée ici) arracheuse
                -- seule : écart lent rattrapé (intégrale au mètre roulé, aussi dans les courbes), ajouté au retour
                local rootI = 0
                if g.cutLeads then
                    leg.rootInt = F.clamp((leg.rootInt or 0) - FieldWorkTask.ROOT_FOLLOW_INT * e * ds,
                        -FieldWorkTask.ROOT_FOLLOW_INT_MAX, FieldWorkTask.ROOT_FOLLOW_INT_MAX)
                    rootI = leg.rootInt
                end
                local phi = math.atan((-e + rootI) / FieldWorkTask.FRONT_FAR_RETURN)
-- [FP-FIN arracheuse-suivi-coupe]
                local cdx, cdz = ldx * math.cos(phi) + llx * math.sin(phi), ldz * math.cos(phi) + llz * math.sin(phi)
                local ms = max(maxSteer or math.rad(40), math.rad(10))
                local wb = max(W or 2.8, 0.5)
                local bMax = math.atan(farD * math.tan(ms) / wb)
                local b = F.clamp(F.angle(hx, hz, cdx, cdz), -bMax, bMax)
                farDirect = F.clamp(math.atan(wb * math.tan(b) / farD) / ms, -1, 1)
                farBias = b
            end
            if not leg.farLogged then
                leg.farLogged = true
                log("%s : outil suivi loin devant (%.1f m) : point visé devant l'outil, décalage intérieur exact dans les courbes", self:name(), farD)
            end
        elseif behind < 0 and FieldWorkTask.FRONT_ON_CURVE then
-- [FP-FIN Outil-loin-devant]
            local sA = sT + behind
            local ax, az = F.Ref.point(leg.ref, sA)
            local adx, adz = F.Ref.tangent(leg.ref, sA, 1.5)
            local alx, alz = F.left(adx, adz)
            local kap = F.curvature(leg.ref, sA, -behind)
            local shift = F.clamp(kap * behind * behind / 2, -FieldWorkTask.FRONT_SHIFT_MAX, FieldWorkTask.FRONT_SHIFT_MAX)
            tx = ax + alx * (shift - g.gx + fb)
            tz = az + alz * (shift - g.gx + fb)
        end
        frac = farDirect or F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer) -- [FP Outil-loin-devant]
        -- (28/11, champ 13) trace de suivi de l'outil porté (versions privées) : une ligne par seconde, outil baissé
        local now = io.now ~= nil and io:now() or 0
        if self.toolCmd == "down" and now - (leg.followLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
            leg.followLogAt = now
            log("%s : suivi porté point %d : écart %.2f m, %.1f km/h, braquage %.2f, cap tracteur %.0f°, cap outil %.0f° (ligne), correction %.2f m, visée %.1f m, outil à %.1f m devant le tracteur",
                self:name(), self.idx or 0, e, kmh, frac or 0, math.deg(F.angle(tpx, tpz, hx, hz)), math.deg(F.angle(tpx, tpz, ux, uz)), fb, look,
                (ox - px) * hx + (oz - pz) * hz)
-- [FP-DEBUT Outil-loin-devant]
            if farD ~= nil then
                log("%s : outil loin devant point %d : rayon de la ligne %.1f m, %s", self:name(), self.idx or 0,
                    abs(farKap) > 1e-4 and 1 / abs(farKap) or 999, farDirect ~= nil and
                    string.format("direction de l'outil pilotée, biais outil/machine %.0f°%s", math.deg(farBias or 0),
                        g.cutLeads and string.format(", correction lente arracheuse %.2f m", leg.rootInt or 0) or "") or -- [FP arracheuse-suivi-coupe]
                    string.format("décalage intérieur %.2f m, correction %s", farShift or 0, farBend and "gelée (courbe)" or "active"))
            end
-- [FP-FIN Outil-loin-devant]
        end
    else
        local look = F.LOOK_TURN
        -- (23/11, 1.2.5.0) manœuvre du catalogue recalculée (demi-tour sur place, détour d'obstacle) : suivie comme une
        -- manœuvre du plan (visée courte), sinon elle coupe les courbes et dépasse au bout (essai : 1,6 m de trop)
        if (leg.virtual and not leg.catalog) or leg.kind == "link" then
            look = F.clamp(abs(kmh) / 3.6 * F.LOOK_TIME, F.LOOK_MIN, F.LOOK_MAX)
        end
        local tx, tz = F.Ref.point(leg.ref, s + look)
        frac = F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer)
    end
    speed = self:rootSteerWatch(leg, frac, speed, kmh, px, pz, hx, hz, dt) -- [FP manoeuvre-braquage-reel]
    io.pathAhead = (not leg.reverse and leg.mode ~= "tool") and { ref = leg.ref, s = s, t = io:now() } or nil -- (4/12) capteur avant le long du trajet prévu (FieldWorkTaskGame:frontRay)
    io:drive(dt, frac, speed, not leg.reverse)

    -- bloqué (sans arrêt demandé) : traité comme un obstacle
    if abs(kmh) < FieldWorkTask.STOPPED_KMH and speed > 1 then
        self.stuck = (self.stuck or 0) + dt
        if self.stuck >= FieldWorkTask.STUCK_TIME then
            self.stuck = 0
            log("%s : bloqué %.0f s sans avancer", self:name(), FieldWorkTask.STUCK_TIME / 1000)
            self:onObstacle(io:stuckObstacle(leg.reverse))
        end
    else
        self.stuck = 0
    end
end

-- outil traîné en avant sur sa ligne (F.steerForwardTrailed) : point visé selon la vitesse, part lente seulement
-- outil dans l'axe de la ligne
FieldWorkTask.FRONT_ON_CURVE = true -- (28/11, 1.3.6.9) outil suivi devant : point visé sur la courbe, décalé à l'intérieur
FieldWorkTask.FRONT_SHIFT_MAX = 3.0 -- m : décalage intérieur au plus
-- [FP-DEBUT Outil-loin-devant]
FieldWorkTask.FRONT_FAR = 7.0 -- m : outil suivi au moins aussi loin devant le point de conduite (arracheuse automotrice)
FieldWorkTask.FRONT_FAR_SHIFT_MAX = 6.0 -- m : décalage intérieur au plus, outil loin devant
FieldWorkTask.FRONT_FAR_FB_CURV = 1 / 30 -- 1/m : courbe plus serrée = correction de l'écart gelée, outil loin devant
FieldWorkTask.FRONT_FAR_RETURN = 3.0 -- m : outil loin devant, retour sur la ligne (écart rattrapé sur cette distance)
FieldWorkTask.FRONT_FAR_LEAD = 0.15 -- s : outil loin devant, cap de la ligne pris un peu devant (retard des roues)
-- [FP-DEBUT arracheuse-suivi-coupe]
FieldWorkTask.ROOT_FOLLOW_INT = 0.10 -- 1/m : arracheuse, part de l'écart de la coupe rattrapée lentement, par mètre roulé
FieldWorkTask.ROOT_FOLLOW_INT_MAX = 2.0 -- m : arracheuse, correction lente au plus
-- [FP-FIN arracheuse-suivi-coupe]
-- [FP-FIN Outil-loin-devant]
FieldWorkTask.LIVE_LOOK_WB = 2.0 -- (28/11, 1.3.6.8) ensemble AV+AR (outil suivi mesuré sur place) : visée au moins 2 empattements
FieldWorkTask.BEHIND_LIVE_GAP = 1.0 -- (28/11) m : outil porté suivi plus loin que ça de la fiche = distance mesurée sur place
FieldWorkTask.REVERSE_ON_AXLE = true -- (28/11) recul d'un outil traîné piloté sur l'essieu de l'outil, pas sur sa zone de travail
-- [FP-DEBUT Recul-articule2 1.4.3.2]
FieldWorkTask.RECUL_ARTIC_LOOK = 1.5 -- empattements : visée mini en recul d'une machine articulée
-- [FP-DEBUT Recul-articule3 1.4.3.3]
FieldWorkTask.RECUL_ARTIC_LOOK = 2.0 -- (14h06 « ça casse moins mais ça casse encore ») visée plus loin
FieldWorkTask.RECUL_ARTIC_STEER = 0.6 -- part du braquage maxi au plus, recul articulé
FieldWorkTask.RECUL_ARTIC_KMH = 3 -- km/h au plus, recul articulé
-- [FP-FIN Recul-articule3 1.4.3.3]
-- [FP-FIN Recul-articule2 1.4.3.2]
FieldWorkTask.FOLLOW_LOG_MS = 5000 -- trace de suivi de l'outil traîné : une toutes les 5 s (01/12 : 1 s = 60 % des lignes de logs_test)
FieldWorkTask.CURVE_LOOK_K = 0.7 -- (28/11, 1.3.6.9) outil traîné : visée au plus 0,7 x le rayon le plus serré devant (coins)
FieldWorkTask.CURVE_LOOK_STEP = 2 -- m entre deux lectures de la courbure devant
-- (1.3.7.1) visée raccourcie seulement dans un vrai coin : pas dans un S (courbes à gauche et à droite entre
-- CURVE_S_BACK m derrière et CURVE_S_AHEAD m devant), où elle fait zigzaguer l'outil traîné
FieldWorkTask.CURVE_S_AHEAD = 30
FieldWorkTask.CURVE_S_BACK = 20
FieldWorkTask.CURVE_S_EPS = 0.03 -- 1/m : courbure en dessous = droit
FieldWorkTask.NEAR_HITCH_LOOK = 5 -- m : point visé devant le tracteur (au moins), zone de travail près de l'attelage
function FieldWorkTask:steerTrailedForward(leg, s, e, ds, kmh, ox, oz, ux, uz, hx, hz)
    local g = self.geo
    leg.sTool = s
-- [FP-DEBUT Vigne-demi-tour-axe]
    -- (05/12, vigne 249, 207 V Vario + Mercury, log 10:53 : demi-tour du plan juste, mais tracteur arrivé 1,0 m à côté
    -- de la ligne et 38° de travers à l'entrée du couloir, puis bloqué aux piquets : le tracteur visait la ligne de
    -- l'outil 6,8 m devant) vigne, outil traîné relevé : sur la droite finale du demi-tour, le TRACTEUR se met sur
    -- l'axe du couloir, visée courte ; l'outil, derrière lui, arrive dans l'axe
-- [FP-DEBUT Vigne-tracteur-axe]
    -- (05/12, en vigne c'est le tracteur qui suit l'axe, à chaque fois) outil traîné baissé aussi : le
    -- TRACTEUR suit l'axe du couloir sur les lignes droites, l'outil suit derrière (avant : l'essieu de l'outil)
    if self.opts ~= nil and self.opts.vineRows ~= nil and leg.kind ~= "link" then
-- [FP-FIN Vigne-tracteur-axe]
        local sP = s + max(g.behind or 0, 0)
        local step, straight = 0.5, true
        for i = 0, math.floor(FieldWorkTask.VINE_AXIS_LOOK / step) do
            if abs(F.curvature(leg.ref, sP + i * step, step)) > FieldWorkTask.VINE_AXIS_CURV then
                straight = false
                break
            end
        end
        if straight then
            local px, pz = self.io:tractorPose()
            if not leg.vineAxisLogged then
                leg.vineAxisLogged = true
                if ADTraces ~= nil and ADTraces.add ~= nil then
                    ADTraces.add(string.format("[AD-DemiTourVigne] %s : %s : tracteur sur l'axe du couloir (écart outil %.2f m)", self:name(), self.toolCmd == "down" and "passe" or "droite finale du demi-tour", e or 0))
                end
            end
            return self:followOwnLine(leg, px, pz, hx, hz, FieldWorkTask.VINE_AXIS_LOOK, g.wheelBase or 2.8, g.maxSteer or math.rad(40))
        end
    end
-- [FP-FIN Vigne-demi-tour-axe]
    -- zone de travail plus près de l'attelage que de l'essieu de l'outil (broyeur traîné : rouleaux juste derrière
    -- le tracteur, roues loin derrière) : elle suit le tracteur, pas l'essieu. Piloter l'essieu sur la ligne la
    -- faisait onduler (en jeu ±1 m, une vague toutes les 16 s) : le tracteur suit la ligne lui-même.
    if (g.behind or 0) - (g.h or 0) < (g.L or 0) / 2 then
        local look = F.clamp(abs(kmh) / 3.6 * F.LOOK_TIME, FieldWorkTask.NEAR_HITCH_LOOK, F.LOOK_MAX)
        local px, pz = self.io:tractorPose()
        local frac = self:followOwnLine(leg, px, pz, hx, hz, look, g.wheelBase or 2.8, g.maxSteer or math.rad(40))
        local now = self.io.now ~= nil and self.io:now() or 0
        if self.toolCmd == "down" and now - (leg.followLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
            leg.followLogAt = now
            log("%s : suivi traîné (zone de travail près de l'attelage) point %d : écart %.2f m, %.1f km/h, braquage %.2f, visée %.1f m",
                self:name(), self.idx or 0, e, kmh, frac, look)
        end
        return frac
    end
    local look = max(F.LOOK_MIN, F.LOOK_TRAILED * ((g.h or 0) + (g.L or 0)), abs(kmh) / 3.6 * F.LOOK_TIME)
    -- (28/11, 1.3.6.9, champ 27 942 + Momentum 18, champ 56 728 + FraKomb : « sort trop dans les angles », écart
    -- jusqu'à 4,8 m dans les coins de fourrière, visée 15 m pour un coin de 10-13 m de rayon) visée raccourcie là où
    -- la ligne tourne : au plus CURVE_LOOK_K x rayon le plus serré devant, jamais sous LOOK_MIN ; en ligne droite rien
    -- ne change (pas de vague, leçon du 25/11)
    if FieldWorkTask.CURVE_LOOK_K ~= nil and FieldWorkTask.CURVE_LOOK_K > 0 and not self:curveIsS(leg.ref, s) then
        local kMax = 0
        local step = FieldWorkTask.CURVE_LOOK_STEP
        local n = math.floor(look / step)
        for i = 0, n do
            local k = abs(F.curvature(leg.ref, s + i * step, step))
            if k > kMax then kMax = k end
        end
        if kMax > 1e-4 then
            local capped = max(F.LOOK_MIN, FieldWorkTask.CURVE_LOOK_K / kMax)
            if capped < look then
                look = capped
            end
        end
    end
    local tpx, tpz = F.Ref.tangent(leg.ref, s, 1.5)
    if abs(F.angle(tpx, tpz, ux, uz)) <= math.rad(F.FB_HEADING_MAX) and abs(e) < 2 * F.FB_MAX then
        leg.fbInt = F.clamp(leg.fbInt - F.FB_INTEGRAL_TRAILED * e * ds, -F.FB_MAX, F.FB_MAX)
    end
    local frac, gamma, gammaD, sA = F.steerForwardTrailed(leg.ref, leg.sHintA or s, ox, oz, ux, uz, hx, hz, g, look, leg.fbInt)
    leg.sHintA = sA
    -- (1.3.7.2) le tracteur suit la ligne de l'attelage : voir hitchPathSteer
    if FieldWorkTask.HITCH_PATH then
        local hf, hl = self:hitchPathSteer(leg, sA, e, kmh, ox, oz, ux, uz, hx, hz)
        if hf ~= nil then
            frac, look = hf, hl
        end
    end
    -- trace de suivi (versions privées) : une ligne par seconde, outil baissé
    local now = self.io.now ~= nil and self.io:now() or 0
    if self.toolCmd == "down" and now - (leg.followLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
        leg.followLogAt = now
        log("%s : suivi traîné point %d : écart %.2f m, %.1f km/h, braquage %.2f, attelage %.1f° (voulu %.1f°), part lente %.2f m, visée %.1f m",
            self:name(), self.idx or 0, e, kmh, frac, math.deg(gamma or 0), math.deg(gammaD or 0), leg.fbInt or 0, look)
    end
    return self:keepTractorInside(leg, frac, hx, hz, look)
end

-- (1.3.7.2, champ 56 728 + FraKomb : écart 1,6-2 m à chaque sortie de courbe d'une fourrière ondulée, visée 12 m)
-- outil traîné en avant : quand l'outil est sur la ligne, l'attelage passe sur la ligne avancée de L le long de sa
-- tangente, et l'essieu du tracteur h plus loin. Le tracteur suit cette ligne-là (poursuite depuis son essieu, recalé
-- par la géométrie de l'attelage) avec une visée courte ; l'écart restant de l'outil et la part lente décalent la
-- visée sur le côté. Hors jeu : coins et S de 8 à 15 m de rayon 0,4-0,5 m au lieu de 1,5-3,6 m, ligne droite pareille.
-- Pas utilisé quand l'outil est de travers sur la ligne (au-delà de HITCH_PATH_MAX_ANGLE) : l'ancien suivi reprend.
-- (1.3.7.9) coupé : en jeu champ 27 Arion + rouleau, jusqu'à 5 m d'écart dans la fourrière (hors jeu 0,5 m) ; suivi de
-- la 1.3.7.1 (visée sur la ligne de l'outil, raccourcie dans les vrais coins). Ne pas remettre sans essai en jeu validé.
FieldWorkTask.HITCH_PATH = false
FieldWorkTask.VINE_PLAN_TURN = false -- vigne : demi-tour rangé dans le plan jamais suivi tel quel (calcul sur place au bout de la ligne)
FieldWorkTask.VINE_AXIS_LOOK = 3.5   -- m : vigne, visée du tracteur sur la droite finale d'un demi-tour (outil traîné)
FieldWorkTask.VINE_AXIS_CURV = 0.02  -- 1/m : au-dessous, la ligne est droite (rayon > 50 m)
FieldWorkTask.HITCH_PATH_K = 0.3            -- m de décalage de la visée par m d'écart de l'outil
FieldWorkTask.HITCH_PATH_LOOK_MIN = 4.5     -- m
FieldWorkTask.HITCH_PATH_LOOK_ADD = 3.0     -- m ajoutés à la distance parcourue en LOOK_TIME
FieldWorkTask.HITCH_PATH_MAX_ANGLE = math.rad(45)

-- point de la ligne de l'essieu du tracteur à l'abscisse s de la ligne de l'outil
function FieldWorkTask:hitchPathPoint(ref, s, L, h)
    local px, pz = F.Ref.point(ref, s)
    local tx, tz = F.Ref.tangent(ref, s, 1.5)
    local qx, qz = px + tx * L, pz + tz * L
    local p2x, p2z = F.Ref.point(ref, s + 0.5)
    local t2x, t2z = F.Ref.tangent(ref, s + 0.5, 1.5)
    local dx, dz = F.norm(p2x + t2x * L - qx, p2z + t2z * L - qz)
    return qx + dx * h, qz + dz * h, dx, dz
end

function FieldWorkTask:hitchPathSteer(leg, sA, e, kmh, ox, oz, ux, uz, hx, hz)
    local g = self.geo
    local h, L = g.h or 0, max(g.L or 0, 0.5)
    local tpx, tpz = F.Ref.tangent(leg.ref, sA, 1.5)
    if abs(F.angle(tpx, tpz, ux, uz)) > FieldWorkTask.HITCH_PATH_MAX_ANGLE then
        return nil
    end
    -- essieu du tracteur d'après l'attelage : essieu de l'outil + L le long de l'outil + h le long du tracteur
    local c = (g.behind or (h + L)) - h - L
    local gx = g.gx or 0
    local ulx, ulz = F.left(ux, uz)
    local rx, rz = ox + ux * (c + L) - ulx * gx + hx * h, oz + uz * (c + L) - ulz * gx + hz * h
    local look = max(FieldWorkTask.HITCH_PATH_LOOK_MIN, abs(kmh) / 3.6 * F.LOOK_TIME + FieldWorkTask.HITCH_PATH_LOOK_ADD)
    local tx, tz, dx, dz = self:hitchPathPoint(leg.ref, sA + look, L, h)
    local lx, lz = F.left(dx, dz)
    local side = (leg.fbInt or 0) - FieldWorkTask.HITCH_PATH_K * e - gx
    tx, tz = tx + lx * side, tz + lz * side
    return F.steerForward(rx, rz, hx, hz, tx, tz, g.wheelBase or 2.8, g.maxSteer or math.rad(40)), look
end

-- (24/11, champ 27 : broyeur traîné pas aligné au départ, 3 m à côté de sa ligne ; pour le ramener, le tracteur est
-- parti vers l'extérieur, dans les arbres) le tracteur ne quitte jamais le champ et sa bordure permise, ni ne va
-- dans un obstacle fixe (arbre, haie, poteau) pour ramener l'outil traîné sur sa ligne : si le point devant lui
-- (avec ce braquage) n'est pas permis, il suit SA ligne (le tracteur sur le tracé) et l'outil se réaligne petit à
-- petit, quitte à mordre un peu à l'intérieur. Contrôle tous les INSIDE_CHECK_MS ms (petits PC).
FieldWorkTask.INSIDE_AHEAD = 4        -- m devant le tracteur contrôlés
FieldWorkTask.INSIDE_OBST_HALF = 1.5  -- m autour du point contrôlé (obstacles fixes)
FieldWorkTask.INSIDE_CHECK_MS = 250
function FieldWorkTask:keepTractorInside(leg, frac, hx, hz, look)
    local g, io = self.geo, self.io
    if io == nil or io.tractorPose == nil or io.onField == nil then
        return frac
    end
    local now = io.now ~= nil and io:now() or 0
    local c = leg.inside
    local px, pz = io:tractorPose()
    local maxSteer = g.maxSteer or math.rad(40)
    local W = g.wheelBase or 2.8
    if c ~= nil and now - c.t < FieldWorkTask.INSIDE_CHECK_MS then
        if c.hold then
            -- braquage réduit gardé jusqu'au contrôle suivant ; sinon braquage vers la ligne recalculé à chaque image
            -- (une valeur figée entre deux contrôles fait onduler)
            if c.partial then
                return c.f
            end
            return self:followOwnLine(leg, px, pz, hx, hz, look, W, maxSteer)
        end
        return frac
    end
    local d = FieldWorkTask.INSIDE_AHEAD
    local inside = io:onField(px, pz) == true
    -- point devant le tracteur sur l'arc du braquage f : permis ?
    local function allowed(f)
        local delta = f * maxSteer
        local turn = d * math.tan(delta) / W
        local ch, sh = math.cos(turn / 2), math.sin(turn / 2)
        local dx, dz = hx * ch - hz * sh, hz * ch + hx * sh
        local qx, qz = px + dx * d, pz + dz * d
        if io:onField(qx, qz) ~= true then
            return false
        end
        if inside and FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil then
            local ok, what = pcall(FPPlanBorder.obstacleAt, qx, qz, FieldWorkTask.INSIDE_OBST_HALF)
            if ok and what ~= nil then
                return false
            end
        end
        return true
    end
    local bad = not allowed(frac)
    local out = frac
    if bad then
        -- (28/11, champ 58, 728 + Momentum 18, fourrière au bord en Strict : le tracteur suivait sa ligne dès que le
        -- braquage voulu menait au bord, plus aucune correction, outil à 7 m de sa ligne) braquage le plus proche de
        -- celui voulu qui reste permis (entre lui et celui qui suit la ligne), sinon la ligne elle-même
        local own = self:followOwnLine(leg, px, pz, hx, hz, look, W, maxSteer)
        out = own
        for _, t in ipairs(FieldWorkTask.INSIDE_STEPS) do
            local f = frac + (own - frac) * t
            if allowed(f) then
                out = f
                break
            end
        end
        if not (c ~= nil and c.hold) then
            log("%s : outil traîné : le tracteur sortirait du champ ou irait dans un obstacle pour ramener l'outil : braquage réduit à %.2f (voulu %.2f), l'outil se réaligne peu à peu", self:name(), out, frac)
        end
        leg.inside = { t = now, hold = true, f = out, partial = out ~= own }
        return out
    end
    leg.inside = { t = now, hold = false }
    return out
end
FieldWorkTask.INSIDE_STEPS = { 0.25, 0.5, 0.75 } -- part du chemin vers « suit sa ligne » essayée, dans l'ordre

-- braquage du tracteur vers un point devant lui sur la ligne elle-même
-- Abscisse du tracteur = celle de l'outil (leg.sTool, tenue par le suivi du tronçon) + la distance tracteur -> outil.
-- Pas de recherche du tracteur sur la ligne : sans repère elle peut tomber sur un autre passage de la même ligne
-- (tour de fourrière voisin, fin du tour près de son début) et le tracteur suivrait ce passage-là.
function FieldWorkTask:followOwnLine(leg, px, pz, hx, hz, look, W, maxSteer)
    local sP = (leg.sTool or leg.sHint or 0) + max(self.geo.behind or 0, 0)
    local tx, tz = F.Ref.point(leg.ref, sP + max(look, F.LOOK_MIN))
    return F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer)
end

-- manœuvre du plan (points de manœuvre du tronçon et toute la suite de la manœuvre) : marquée invalide, ou un
-- point (outil ou tracteur) hors du champ et de sa bordure permise ; true si elle est remplacée
-- [FP-DEBUT arracheuse-angle-rentrant-avant]
-- tronçon qui finit au point d'arrêt d'un angle rentrant d'arracheuse (repère juste après) : tronçon arrêté au départ
-- de la manœuvre (au moins 2 x la longueur avant l'angle) ; tronçon qui part de ce départ : manœuvre lancée ; sinon nil
function FieldWorkTask:innerCornerBefore(leg)
    local wps = self.wps
    local b0 = leg.k1 + 1
    local w = wps[b0]
    if w == nil or not w.liveTurn or leg.reverse or self.innerCornerStart == nil or self.maneuverChecked[b0] then
        return nil
    end
    local b1 = b0
    while b1 < #wps and F.isManeuverPoint(wps[b1 + 1]) do
        b1 = b1 + 1
    end
    local kS = self:innerCornerStart(b0, b1)
    if kS == nil then
        return nil
    end
    if kS > leg.k0 and kS < leg.k1 then
        local short = F.buildLeg(wps, self.an, leg.k0, self.geo, kS)
        if short ~= nil and short.k1 <= kS then
            log("%s : angle rentrant (point %d) : tronçon arrêté au départ de la manœuvre (point %d)", self:name(), b0 - 1, kS)
            return false, short
        end
        return nil
    end
    if kS <= leg.k0 then
        self.maneuverChecked[b0] = true
        if self:innerCornerSwing(b0, b1) then
            return true
        end
        self.maneuverChecked[b0] = nil
        self.innerCornerOff = self.innerCornerOff or {}
        self.innerCornerOff[b0] = true
    end
    return nil
end
-- [FP-FIN arracheuse-angle-rentrant-avant]

function FieldWorkTask:checkManeuver(leg)
    local wps = self.wps
    local first = nil
    for i = leg.k0, leg.k1 do
        if F.isManeuverPoint(wps[i]) then
            first = i
            break
        end
    end
-- [FP-DEBUT arracheuse-angle-rentrant-avant]
    -- (20/12, Varitron champ 56, point 1593 : « angle rentrant : trop près de l'angle (coupe à -0.1 m) ») le tour finit
    -- à l'angle et le repère de l'angle est le premier point du tronçon suivant : ce tronçon-ci ne le contient pas, le
    -- départ de l'angle rentrant n'était jamais vu avant l'angle. Ici : repère juste après ce tronçon
    if first == nil then
        local rIn, rShort = self:innerCornerBefore(leg)
        if rIn ~= nil then
            return rIn, rShort
        end
    end
-- [FP-FIN arracheuse-angle-rentrant-avant]
    if first == nil then
        return false
    end
    local b0 = first
    while b0 > 2 and F.isManeuverPoint(wps[b0 - 1]) do
        b0 = b0 - 1
    end
    if self.maneuverChecked[b0] then
        return false
    end
    self.maneuverChecked[b0] = true
    local b1 = first
    while b1 < #wps and F.isManeuverPoint(wps[b1 + 1]) do
        b1 = b1 + 1
    end
    -- (23/11, 1.2.5.0) demi-tour du plan à calculer sur place (FieldPlanOrder.lua, O.LIVE_TURNS) : on finit d'abord
    -- la partie du tronçon avant le repère, puis la manœuvre est calculée depuis la vraie pose du tracteur et de l'outil
    if wps[first].liveTurn then
-- [FP-DEBUT arracheuse-angle-rentrant]
        -- angle rentrant d'arracheuse : la manœuvre part avant l'angle (écart en biais puis grand virage, sans recul) ;
        -- on finit le tronçon jusqu'au point de départ, puis on la lance ; sinon comme avant (jusqu'à l'angle)
        local kS = self.innerCornerStart ~= nil and self:innerCornerStart(b0, b1) or nil
        if kS ~= nil and kS > leg.k0 then
            local short = F.buildLeg(wps, self.an, leg.k0, self.geo, kS)
            if short ~= nil and short.k1 <= kS then
                self.maneuverChecked[b0] = nil
                return false, short
            end
            kS = nil
        end
        if kS ~= nil then
            if self:innerCornerSwing(b0, b1) then
                return true
            end
            self.innerCornerOff = self.innerCornerOff or {}
            self.innerCornerOff[b0] = true
        end
-- [FP-FIN arracheuse-angle-rentrant]
        if b0 > leg.k0 then
            local short = F.buildLeg(wps, self.an, leg.k0, self.geo, b0 - 1)
            if short ~= nil and short.k1 < b0 then
                self.maneuverChecked[b0] = nil
                return false, short
            end
        end
        self:onLiveTurn(b0, b1, wps[first].maneuver)
        return true
    end
    local why = nil
    local onField = self.io.onField
    for i = b0, b1 do
        local w = wps[i]
        if w.invalid then
            why = string.format("marquée invalide au point %d", i)
            break
        end
        -- [FP-DEBUT arracheuse-recul-entree] (07/12, 1.6.8.5, Varitron champ 56 : « manœuvre turn du plan (points 14 à 46)
        -- tracteur hors du champ au point 26 » → recul droit remplacé par un demi-tour plus loin) passes d'entrée de
        -- l'arracheuse : la machine sort et entre par le passage, voulu par le plan (recul droit seulement)
        if onField ~= nil and not w.rootEntry then
        -- [FP-FIN arracheuse-recul-entree]
            if (w.tx == nil or self:toolWatched()) and not onField(self.io, w.x, w.z) then
                why = string.format("outil hors du champ au point %d (%.1f, %.1f)", i, w.x, w.z)
                break
            end
            if w.tx ~= nil and not onField(self.io, w.tx, w.tz) then
                why = string.format("tracteur hors du champ au point %d (%.1f, %.1f)", i, w.tx, w.tz)
                break
            end
        end
    end
    if why == nil then
        return false
    end
    -- (21/11, 1.1.9.3, Lexion champ 56) récolte, coupe au travail : le coin invalide est au bout de la passe en
    -- cours. Avant, toute la passe était abandonnée (coupe levée au point de reprise, virage recalculé tout de
    -- suite : la machine « tournait dès qu'elle touchait la culture »). Maintenant la partie droite de la passe est
    -- récoltée jusqu'au coin, puis seul le coin est recalculé (contrôlé de nouveau en arrivant au point b0)
    -- (1.4.0.x, champ 58 728 + Momentum 18 en Strict : coin invalide au bout du tour de fourrière, tout le tour 31
    -- sauté, 980 morceaux outil baissé laissés) même règle pour tous les outils : travail jusqu'au coin, puis le coin
    if leg.mode == "tool" and not leg.reverse and b0 > leg.k0 then
        local short = F.buildLeg(wps, self.an, leg.k0, self.geo, b0 - 1)
        if short ~= nil and short.k1 < b0 then
            self.maneuverChecked[b0] = nil
            log("%s : manœuvre %s du plan (points %d à %d) %s : passe travaillée jusqu'au point %d, le coin sera recalculé là",
                self:name(), tostring(wps[first].maneuver or wps[first].kind), b0, b1, why, b0 - 1)
            return false, short
        end
    end
    self:onInvalidManeuver(b0, b1, wps[first].maneuver or wps[first].kind, why)
    return true
end

-- état affiché d'après le tronçon
function FieldWorkTask:startLegState(leg)
    if leg.reverse then
        self:setState("recul")
    elseif leg.virtual then
        self:setState(leg.label == "chemin" and "chemin" or (leg.label == "approche" and "approche" or "manoeuvre"))
    elseif leg.mode == "tool" then
        self:setState("rang")
    elseif leg.kind == "link" then
        self:setState("liaison")
    else
        self:setState("manoeuvre")
    end
end

-- le tronçon qui suit celui-ci est-il en recul
function FieldWorkTask:nextLegReverse(leg)
    if leg.virtual then
        local nxt = self.queue[1]
        if nxt ~= nil then
            return nxt.reverse == true
        end
        local k = self.joinIdx or self.idx
        return self.wps[k] ~= nil and self.wps[k].reverse == true
    end
    local w = self.wps[leg.k1 + 1]
    return w ~= nil and w.reverse == true
end

-- outil traîné en portefeuille pendant un recul : arrêt, avance pour se réaligner, puis le recul reprend
function FieldWorkTask:straighten()
    local leg = self.leg
    self.leg = nil
    if not leg.virtual then
        -- le tronçon du plan est rejoué depuis la file : il garde ses indices
        leg.virtualReplay = true
    end
    if not self:alignBefore(leg, "mise en portefeuille") then
        -- pas de place devant : le recul reprend tel quel (angle borné par la consigne)
        self:startLeg(leg)
    end
end

-- recherche d'alignement : avance droite (tracteur dans son axe) jusqu'à ce que l'outil traîné soit dans l'axe du
-- tracteur (ALIGN_HITCH), au plus ALIGN_K x (h + L) m, sans sortir du champ ; puis le tronçon leg (le recul).
-- Renvoie false si l'attelage est déjà droit ou s'il n'y a pas la place
-- (17/11) outil surveillé contre la bordure permise : derrière le tracteur (traîné ou porté à l'arrière) ; un outil
-- devant (coupe, behind < 0) dépasse au-dessus du sol comme le générateur l'accepte au bout des passes : seul le
-- tracteur compte (le chercheur de chemin ne contrôle aussi que le véhicule et les côtés du train)
function FieldWorkTask:toolWatched()
    return (self.geo.behind or 0) > 0
end

-- point libre devant pour s'aligner (FieldWorkTaskStuck.lua y ajoute les obstacles mémorisés)
function FieldWorkTask:aheadFree(x, z)
    return self.io:pointAllowed(x, z)
end

function FieldWorkTask:alignBefore(leg, why)
    local g = self.geo
    local x, z, hx, hz = self.io:tractorPose()
    local _, _, ux, uz = self.io:toolPose()
    local gamma = abs(F.wrap(F.heading(hx, hz) - F.heading(ux, uz)))
    if gamma <= FieldWorkTask.ALIGN_HITCH then
        return false
    end
    local maxLen = max(FieldWorkTask.ALIGN_MIN * 2, FieldWorkTask.ALIGN_K * ((g.h or 0) + (g.L or 0)))
    local len = 0
    while len + 1 <= maxLen do
        local d = len + 1 + FieldWorkTask.ALIGN_FRONT
        if not self:aheadFree(x + hx * d, z + hz * d) then -- (17/11) loin des obstacles mémorisés aussi : FieldWorkTaskStuck.lua
            break
        end
        len = len + 1
    end
    if len < FieldWorkTask.ALIGN_MIN then
        log("%s : attelage à %.0f° %s : pas de place devant pour s'aligner, recul tel quel", self:name(), math.deg(gamma), why)
        return false
    end
    local fwd = self:virtualLeg({ { x = x, z = z }, { x = x + hx * len, z = z + hz * len } }, false, "tractor", "alignement", F.ALIGN_SPEED, true)
    fwd.untilAligned = true
    table.insert(self.queue, 1, leg)
    table.insert(self.queue, 1, fwd)
    self.stats.aligns = self.stats.aligns + 1
    log("%s : recherche d'alignement %s : attelage à %.0f°, avance droite (%.0f m au plus)", self:name(), why, math.deg(gamma), len)
    self:startLeg(table.remove(self.queue, 1))
    return true
end

-- [FP Recul-trace-cap] point visé au bout d'un recul et distance qui reste (outil traîné, sinon tracteur)
function FieldWorkTask:reverseLeft(leg)
    local sT = leg.ref.sEnd
    if not leg.virtual and leg.sAt ~= nil and leg.sAt[leg.k1] ~= nil then
        sT = leg.sAt[leg.k1]
    end
    local tx, tz = F.Ref.point(leg.ref, sT)
    local cx, cz
    if leg.mode == "tool" then
        cx, cz = self.io:toolPose()
    else
        cx, cz = self.io:tractorPose()
    end
    return tx, tz, sqrt((cx - tx) ^ 2 + (cz - tz) ^ 2)
end

-- [FP-DEBUT manoeuvre-braquage-reel]
-- Arracheuse, manœuvre calculée sur place (tronçons du catalogue, tracteur) :
-- 1) trace chaque seconde : braquage demandé, courbe réelle des roues, vitesse ;
-- 2) rayon réel mesuré quand le braquage demandé est au maximum (cap tourné / distance roulée) : gardé sur le
--    véhicule, les manœuvres suivantes sont calculées avec ce rayon s'il est plus grand que celui de la fiche ;
-- 3) au changement de sens (avant <-> recul) : roule au pas (STEER_WAIT_KMH) tant que les roues braquent encore,
--    STEER_WAIT_MS au plus, pour que le virage commence au bon braquage.
FieldWorkTask.STEER_WAIT_KMH = 0.5
FieldWorkTask.STEER_WAIT_MS = 4000
FieldWorkTask.STEER_STILL_RAD = math.rad(0.5) -- roues immobiles : moins de 0,5° de mouvement entre deux images
FieldWorkTask.REAL_R_FULL = 0.95              -- braquage demandé compté « au maximum »
FieldWorkTask.REAL_R_DIST = 3                 -- m roulés au maximum pour une mesure
FieldWorkTask.REAL_R_CAP = 2.5                -- rayon mesuré pris jusqu'à 2,5 fois celui de la fiche
-- [FP-DEBUT arracheuse-coupe-dirige]
-- (19/12, champ 56, Varitron 470, 1er tour : tronçon 632-686 qui finit par un coin-poche) arracheuse : la COUPE suit
-- la ligne du plan. Un tronçon outil baissé qui contient plus loin une manœuvre à vrais points tracteur (tx, tz) était
-- piloté en entier sur ces points tracteur (tref) : sur la partie ligne, tx = ligne de l'outil, le tracteur restait
-- sur la ligne et la coupe, 9 m devant, sortait de 5 m au pli du point 636. Sur la partie ligne (avant le premier vrai
-- point tracteur), la coupe dirige ; la manœuvre elle-même garde ses points tracteur. Depuis geo.cutLeads (coupe qui
-- dirige sur tout le plan), l'arracheuse n'a plus de tref : gardé pour une arracheuse sans cutLeads (vigne exclue).
function FieldWorkTask:rootCutLeads(leg, s)
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    if leg.trefFrom == nil then
        leg.trefFrom = leg.k1 + 1
        for i = leg.k0, leg.k1 do
            local w = self.wps[i]
            if w ~= nil and F.isManeuverPoint(w) and w.tx ~= nil and (w.tx - w.x) ^ 2 + (w.tz - w.z) ^ 2 > 0.25 then
                leg.trefFrom = i
                break
            end
        end
        log("%s : arracheuse : la coupe dirige du point %d au point %d, points tracteur de la manœuvre ensuite", self:name(),
            leg.k0, leg.trefFrom - 1)
    end
    local lead = leg.trefFrom > leg.k0 and s < F.legS(leg, leg.trefFrom - 1)
    if lead ~= leg.cutLeadLast then
        leg.cutLeadLast = lead
        if not lead then
            log("%s : arracheuse : manœuvre au point %d : le tracteur suit ses points", self:name(), leg.trefFrom)
        end
    end
    return lead
end
-- [FP-FIN arracheuse-coupe-dirige]

function FieldWorkTask:rootSteerWatch(leg, frac, speed, kmh, px, pz, hx, hz, dt)
    if not leg.virtual or leg.catalog ~= true or leg.mode == "tool" or frac == nil or self.opts == nil or self.opts.vineRows ~= nil
        or ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return speed
    end
    local io = self.io
    local now = io.now ~= nil and io:now() or 0
    local real = nil
    if io.wheelSteer ~= nil then
        local ok, a, left = pcall(io.wheelSteer, io)
        if ok and a ~= nil then
            real = a * (left and 1 or -1)
        end
    end
    -- 3) attente des roues au changement de sens
    if leg.steerWait == nil then
        leg.steerWait = (self.fpPrevRev ~= nil and self.fpPrevRev ~= (leg.reverse == true)) and now or false
        leg.steerWaitLog = false
    end
    if leg.steerWait and real ~= nil then
        local moving = leg.lastReal == nil or math.abs(real - leg.lastReal) > FieldWorkTask.STEER_STILL_RAD
        if moving and now - leg.steerWait < FieldWorkTask.STEER_WAIT_MS then
            speed = math.min(speed, FieldWorkTask.STEER_WAIT_KMH)
        else
            log("%s : manœuvre : changement de sens, roues braquées en %.1f s (%.0f°), le virage commence", self:name(), (now - leg.steerWait) / 1000,
                math.deg(real))
            leg.steerWait = false
        end
    end
    -- roues immobiles (braquage établi) : seules ces images comptent pour la mesure du rayon
    local still = real ~= nil and leg.lastReal ~= nil and math.abs(real - leg.lastReal) <= FieldWorkTask.STEER_STILL_RAD
    leg.lastReal = real
    -- 2) rayon réel au braquage maximum
    local h = math.atan2(hz, hx)
    if still and not leg.steerWait and math.abs(frac) >= FieldWorkTask.REAL_R_FULL and math.abs(kmh or 0) > 0.3 and leg.rrX ~= nil then
        leg.rrD = (leg.rrD or 0) + math.sqrt((px - leg.rrX) ^ 2 + (pz - leg.rrZ) ^ 2)
        leg.rrH = (leg.rrH or 0) + math.abs(F.wrap(h - leg.rrHd))
        if leg.rrD >= FieldWorkTask.REAL_R_DIST and leg.rrH > 0.01 then
            local r = leg.rrD / leg.rrH
            local v = self.vehicle
            local key = leg.reverse and "rev" or "fwd"
            v.fpRealTurnR = v.fpRealTurnR or {}
            v.fpRealTurnR[key] = r
            log("%s : manœuvre : rayon réel mesuré au braquage maximum en %s : %.1f m (fiche %.1f m), %.1f m roulés", self:name(),
                leg.reverse and "recul" or "avant", r, tonumber(self.geo ~= nil and self.geo.profile ~= nil and self.geo.profile.turnRadius) or -1, leg.rrD)
            leg.rrD, leg.rrH = 0, 0
        end
    else
        leg.rrD, leg.rrH = 0, 0
    end
    leg.rrX, leg.rrZ, leg.rrHd = px, pz, h
    -- 1) trace
    if now - (leg.steerLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
        leg.steerLogAt = now
        local k = io.steerCurvature ~= nil and select(2, pcall(io.steerCurvature, io)) or nil
        log("%s : manœuvre %s : braquage demandé %.2f, roues %s, courbe réelle %s, %.1f km/h (plafond %.1f)", self:name(), leg.reverse and "recul" or "avant",
            frac, real ~= nil and string.format("%.0f°", math.deg(real)) or "?", type(k) == "number" and string.format("%.3f/m", k) or "?", kmh or 0, speed or 0)
    end
    return speed
end

-- rayon de demi-tour pour le catalogue : celui de la fiche, ou le rayon réel mesuré s'il est plus grand (arracheuse)
function FieldWorkTask:realTurnRadius(r)
    local m = self.vehicle ~= nil and self.vehicle.fpRealTurnR or nil
    if m == nil or r == nil then
        return r
    end
    local best = math.min(math.max(m.fwd or 0, m.rev or 0), r * FieldWorkTask.REAL_R_CAP)
    if best > r + 0.3 then
        if self.realRLogged ~= best then
            self.realRLogged = best
            log("%s : manœuvre calculée au rayon réel mesuré %.1f m (fiche %.1f m)", self:name(), best, r)
        end
        return best
    end
    return r
end
-- [FP-FIN manoeuvre-braquage-reel]

-- [FP-DEBUT manoeuvre-recul-jusqu-au-cap]
-- Arracheuse, manœuvre calculée sur place : au bout d'un recul (point atteint), si le cap est à plus de
-- REV_HEAD_OK degrés de celui du tracé, le recul continue braqué vers le bon cap (comme à la main : on recule
-- jusqu'à être dans l'axe), REV_HEAD_EXT m au plus, tant que l'arrière reste dans le champ et loin des obstacles.
FieldWorkTask.REV_HEAD_OK = 5      -- degrés : cap bon à la fin du recul
FieldWorkTask.REV_HEAD_EXT = 6     -- m de recul en plus au plus
FieldWorkTask.REV_HEAD_KMH = 2     -- km/h pendant ce recul en plus
FieldWorkTask.REV_HEAD_PROBE = 3   -- m : point contrôlé derrière le véhicule (sens du recul)
FieldWorkTask.REV_HEAD_ON = false -- [FP arracheuse-equerre] coupé : l'arracheuse fait son demi-tour en équerre
function FieldWorkTask:reverseToHeading(leg, dt, px, pz, hx, hz)
    if not FieldWorkTask.REV_HEAD_ON or not leg.reverse or not leg.virtual or leg.catalog ~= true or leg.mode == "tool" or leg.headDone
        or self.opts == nil or self.opts.vineRows ~= nil
        or ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local io, g = self.io, self.geo
    local sT = leg.ref.sEnd
    local dx, dz = F.Ref.tangent(leg.ref, sT, 1.5) -- sens de marche du recul
    local err = F.wrap(F.heading(hx, hz) - F.heading(dx, dz) - math.pi)
    local h = leg.headExt
    local done = math.abs(err) <= math.rad(FieldWorkTask.REV_HEAD_OK)
    local why = nil
    if not done then
        local bx, bz = px + dx * FieldWorkTask.REV_HEAD_PROBE, pz + dz * FieldWorkTask.REV_HEAD_PROBE
        if h ~= nil and math.sqrt((px - h.x) ^ 2 + (pz - h.z) ^ 2) >= FieldWorkTask.REV_HEAD_EXT then
            why = string.format("%.0f m de recul en plus atteints", FieldWorkTask.REV_HEAD_EXT)
        elseif io.pointAllowed ~= nil and not io:pointAllowed(bx, bz) then
            why = "plus de place derrière (bord du champ)"
        elseif self.approachObstacle ~= nil and self:approachObstacle(bx, bz) then
            why = "obstacle derrière"
        end
    end
    if done or why ~= nil then
        leg.headDone = true
        if h ~= nil then
            log("%s : recul prolongé de %.1f m : cap à %.0f° du tracé (%s)", self:name(), math.sqrt((px - h.x) ^ 2 + (pz - h.z) ^ 2),
                math.deg(math.abs(err)), done and "aligné" or why)
        end
        return false
    end
    if h == nil then
        leg.headExt = { x = px, z = pz }
        log("%s : fin de recul à %.0f° du cap du tracé : recul prolongé braqué jusqu'au cap (%.0f m au plus)", self:name(),
            math.deg(math.abs(err)), FieldWorkTask.REV_HEAD_EXT)
    end
    -- point visé dans le sens de marche voulu, depuis la position : braquage qui ramène le cap sur celui du tracé
    local frac = F.steerReverse(px, pz, hx, hz, px + dx * 4, pz + dz * 4, g.wheelBase, g.maxSteer)
    io:drive(dt, frac, math.min(FieldWorkTask.REV_HEAD_KMH, F.REVERSE_SPEED), false)
    return true
end
-- [FP-FIN manoeuvre-recul-jusqu-au-cap]

-- [FP-DEBUT manoeuvre-recul-de-travers]
FieldWorkTask.REV_END_MAX_DEG = 10 -- degrés d'écart de cap toléré à la fin d'un recul de manœuvre
FieldWorkTask.REV_END_TRIES = 2    -- recalculs au plus pour un même bout de rang
function FieldWorkTask:reverseEndRecalc(leg)
    local L = leg.detourL
    if not leg.virtual or leg.catalog ~= true or L == nil or #self.queue == 0 or self.catalogDetour == nil
        or leg.mode == "tool" or self.opts == nil or self.opts.vineRows ~= nil
        or ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local sT = leg.ref.sEnd
    local dx, dz = F.Ref.tangent(leg.ref, sT, 1.5)
    local _, _, hx, hz = self.io:tractorPose()
    local err = math.abs(F.wrap(F.heading(hx, hz) - F.heading(dx, dz) - math.pi))
    if err <= math.rad(FieldWorkTask.REV_END_MAX_DEG) then
        return false
    end
    self.revEndFix = self.revEndFix or {}
    local n = (self.revEndFix[L] or 0) + 1
    if n > FieldWorkTask.REV_END_TRIES then
        log("%s : fin de recul de travers (%.0f°) : déjà %d recalcul(s) pour ce rang, suite de la manœuvre gardée", self:name(), math.deg(err), n - 1)
        return false
    end
    self.revEndFix[L] = n
    if self.rootKHere ~= nil and self:rootKHere(L, "recul fini de travers") then -- [FP arracheuse-demi-tour-depuis-ici]
        return true
    end
    local saved = self.queue
    self.queue = {}
    local ok, done = pcall(self.catalogDetour, self, L)
    if ok and done then
        log("%s : fin de recul de travers (%.0f° du tracé, plus de %d°) : manœuvre recalculée depuis la vraie position vers le début du rang %s (recalcul %d)",
            self:name(), math.deg(err), FieldWorkTask.REV_END_MAX_DEG, tostring(self.wps[L] ~= nil and self.wps[L].row), n)
        return true
    end
    self.queue = saved
    log("%s : fin de recul de travers (%.0f°) : recalcul impossible (%s), suite de la manœuvre gardée", self:name(), math.deg(err),
        ok and "aucune manœuvre" or tostring(done))
    return false
end
-- [FP-FIN manoeuvre-recul-de-travers]

-- fin d'un recul : écart du point suivi (outil traîné, sinon tracteur) au point visé
function FieldWorkTask:logReverseEnd(leg)
    local sT = leg.ref.sEnd
    if not leg.virtual and leg.sAt ~= nil and leg.sAt[leg.k1] ~= nil then
        sT = leg.sAt[leg.k1]
    end
    local tx, tz = F.Ref.point(leg.ref, sT)
    local dx, dz = F.Ref.tangent(leg.ref, sT, 1.5)
    local cx, cz
    if leg.mode == "tool" then
        cx, cz = self.io:toolPose()
    else
        cx, cz = self.io:tractorPose()
    end
    local lx, lz = F.left(dx, dz)
    local along = (cx - tx) * dx + (cz - tz) * dz
    local side = (cx - tx) * lx + (cz - tz) * lz
    local d = sqrt(along * along + side * side)
    local r = self.stats.reverseEnds
    r[#r + 1] = { d = d, along = along, side = side, mode = leg.mode, label = leg.label or leg.maneuver }
    log("%s : fin de recul (%s, %s) : %s à %.2f m du point visé (côté %.2f m, en long %.2f m)", self:name(), tostring(leg.label or leg.maneuver or "plan"),
        leg.mode == "tool" and "outil traîné" or "tracteur", leg.mode == "tool" and "outil" or "tracteur", d, side, along)    -- [FP Recul-trace-cap] cap du point suivi et de l'attelage à la fin du recul (le recul va vers -tangente)
    local _, _, hx, hz = self.io:tractorPose()
    local _, _, ux, uz = self.io:toolPose()
    local fh = leg.mode == "tool" and F.heading(ux, uz) or F.heading(hx, hz)
    log("%s : fin de recul : cap %s %.0f° (tangente du tracé %.0f°, écart %.1f°), attelage %.1f°", self:name(), leg.mode == "tool" and "de l'outil" or "du tracteur",
        math.deg(fh), math.deg(F.heading(dx, dz)), math.deg(F.wrap(fh - F.heading(dx, dz))), math.deg(F.wrap(F.heading(hx, hz) - F.heading(ux, uz))))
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

-- ------------------------------------------------------------------------------------------------------------
-- (01/12, vigne 249 : le tracteur arrivait de travers à l'entrée des rangs, arrêts « obstacle » sur les pieds) vigne,
-- outil porté : quand l'avant du tracteur arrive à VINE_GATE m du premier piquet du rang,
-- tracteur contrôlé dans l'axe du couloir (écart VINE_LAT_OK, cap VINE_ANG_OK). Sinon arrêt et redressement :
-- recul visé sur l'axe (arrière de l'outil jamais sur un obstacle ni hors du sol permis), puis avance visée court
-- sur l'axe jusqu'à la porte, autant de fois qu'il faut (au plus VINE_ALIGN_MAX). Banc tvalign.lua : muret à 8 m du
-- dernier piquet, arrivée 30° et 0,8 m de côté : aligné en 5 redressements.
-- ------------------------------------------------------------------------------------------------------------
-- (02/12) prétailleuse : le plan met le tracteur au milieu du couloir et le bras d'un côté atteint le rang ;
-- le décalage de l'outil (bras déplié à 0,9 m) ne doit pas déplacer le tracteur, sinon l'outil suit la ligne et
-- le bras n'atteint plus le rang
function FieldWorkTask:vineCenterTractor(when)
    local g = self.geo
    local p = self.opts ~= nil and self.opts.profile or nil
    if g == nil or self.opts.vineRows == nil then
        return
    end
-- [FP-DEBUT Vigne-tracteur-axe]
    -- (05/12, vigne 249, Mercury « décalage de l'outil -0.9 m » : passes à côté de l'axe du couloir) vigne : tracteur
    -- au milieu du couloir pour tous les outils, plus seulement la prétailleuse (même règle que le plan)
    local taille = p ~= nil and p.kind == "taille" or g.profile ~= nil and g.profile.kind == "taille"
    if (g.gx or 0) ~= 0 then
        log("%s : vigne : %s(%s) : tracteur au milieu du couloir, décalage de l'outil %.1f m ignoré", self:name(), taille and "prétailleuse " or "", when, g.gx)
        g.gx = 0
    end
-- [FP-FIN Vigne-tracteur-axe]
end

FieldWorkTask.VINE_GATE = 1.0          -- m : avant du tracteur à cette distance du premier piquet : contrôle
FieldWorkTask.VINE_LAT_OK = 0.25       -- m : écart du tracteur à l'axe du couloir accepté (0,10 refusait des entrées qui passaient)
FieldWorkTask.VINE_LAT_OK_TAILLE = 0.08 -- m : prétailleuse (brosses à 0,3 m l'une de l'autre autour du rang)

-- [FP-DEBUT Vigne-outil-pret-avant-rang 1.5.8.2]
-- vigne : départ / reprise : outil mis en route avant de rouler (s'il le peut levé), au lieu d'attendre la baisse
function FieldWorkTask:vineStartToolOn()
    if self.opts == nil or self.opts.vineRows == nil or self.io.keepToolOn == nil then
        return
    end
    self.vineSprayWait = true
    local started, refused = self.io:keepToolOn(true) -- pulvé : jamais à l'arrêt, mis en route à la baisse (en roulant)
    if started ~= nil then
        log("%s : vigne : outil mis en route avant de partir (%s)", self:name(), started)
    elseif refused ~= nil then
        log("%s : vigne : outil pas mis en route avant de partir, le jeu refuse outil levé (%s) : mise en route à la baisse", self:name(), refused)
    end
end
-- [FP-FIN Vigne-outil-pret-avant-rang 1.5.8.2]

function FieldWorkTask:vineTaille()
    local p = self.opts ~= nil and self.opts.profile or nil
    local g = self.geo
    return (p ~= nil and p.kind == "taille") or (g ~= nil and g.profile ~= nil and g.profile.kind == "taille")
end

function FieldWorkTask:vineLatOk()
    return self:vineTaille() and FieldWorkTask.VINE_LAT_OK_TAILLE or FieldWorkTask.VINE_LAT_OK
end

FieldWorkTask.VINE_ANG_OK = math.rad(4) -- cap accepté (02/12 : 2° avant)
FieldWorkTask.VINE_LOOK_FWD = 1.5      -- m : point visé sur l'axe en avançant (redressement)
FieldWorkTask.VINE_LOOK_REV = 1.0      -- m : point visé sur l'axe en reculant
FieldWorkTask.VINE_REV_MAX = 6         -- m de recul au plus par redressement
FieldWorkTask.VINE_REAR_CLEAR = 0.3    -- m : arrière de l'outil jamais plus près d'un obstacle
FieldWorkTask.VINE_ALIGN_MAX = 8       -- redressements au plus, ensuite arrêt (jamais d'entrée de travers)
FieldWorkTask.VINE_STALL = 2.5         -- (02/12) s : recul commandé sans bouger (outil contre les pieds de vigne) = recul fini
FieldWorkTask.VINE_STALL_KMH = 0.3
FieldWorkTask.VINE_GATE_ANG = math.rad(60) -- au-delà (cap) ou VINE_GATE_LAT m (écart) : encore dans le demi-tour
FieldWorkTask.VINE_GATE_LAT = 2.0
FieldWorkTask.VINE_GATE_NEAR_LAT = 3.0 -- (2/12, 1.5.7.9) plus utilisé depuis 1.5.8.0 (baisse retenue jusqu'à la porte, Vigne-baisse-apres-porte)
FieldWorkTask.VINE_GATE_NEAR_ANG = math.rad(100) -- (2/12, 1.5.7.9) plus utilisé depuis 1.5.8.0
FieldWorkTask.VINE_GATE_LOWER = 2.5    -- m : porte au moins à (distance de baisse + ça) du premier piquet, avant la baisse
FieldWorkTask.VINE_ARM_DIST = 12      -- m : avant du tracteur à moins de ça du premier pied, tourné vers le rang : pieds de vigne laissés à la porte
FieldWorkTask.VINE_FWD_KMH = 4
FieldWorkTask.VINE_REV_KMH = 3

-- axe du couloir à l'entrée (ligne du tracteur) : i, point de baisse, direction, premier piquet ; nil hors vigne
function FieldWorkTask:vineEntry()
    if self.opts == nil or self.opts.vineRows == nil or self.geo == nil or self.geo.trailed then
        return nil
    end
    local i, w, dx, dz = self:nextLowerPoint()
    if i == nil or w == nil or self.loweredAt == i then
        return nil
    end
    local lx, lz = F.left(dx, dz)
    local gx = self.geo.gx or 0
    local ax, az = w.x - lx * gx, w.z - lz * gx
    local before = FPPlanVines ~= nil and FPPlanVines.LOWER_BEFORE or 1.0
    -- point de baisse avancé dans le rang (prétailleuse, FPPlanOrder.sideEntryAdvance) : porte au vrai premier pied
    if FPPlanVines ~= nil and FPPlanVines.laneStakeDist ~= nil then
        local d = FPPlanVines.laneStakeDist(self.opts.vineRows, ax, az, dx, dz)
        if d ~= nil and d < before then
            before = d
        end
    end
    return i, ax, az, dx, dz, ax + dx * before, az + dz * before
end

-- écart (m, + = gauche) et cap (rad) du tracteur à l'axe ; distance de l'avant du tracteur au premier piquet
function FieldWorkTask:vinePose(ax, az, dx, dz, qx, qz)
    local px, pz, hx, hz = self.io:tractorPose()
    local lx, lz = F.left(dx, dz)
    local lat = (px - ax) * lx + (pz - az) * lz
    local ang = F.angle(dx, dz, hx, hz)
    local front = self.geo.front or 2
    local dF = (qx - px) * dx + (qz - pz) * dz - front
    return lat, ang, dF, px, pz, hx, hz
end

function FieldWorkTask:vineGate()
    -- capteur (GM:vinePlantsOnly) : tracteur tourné vers l'entrée du rang, la porte l'arrêtera avant le premier pied
    self.io.vineGateArmed = false
    local leg = self.leg
    -- prétailleuse : contrôle aussi à la reprise d'un rang coupé (outil resté commandé en bas dans la coupure) : brosses
    -- à 0,3 m l'une de l'autre, 0,1 m de côté suffit pour taper le premier piquet du morceau suivant
    local taille = self:vineTaille()
    if leg == nil or leg.reverse or self.toolCmd == "down" and not taille then
        return false
    end
    local i, ax, az, dx, dz, qx, qz = self:vineEntry()
    if i == nil or self.vineGateOk == i then
        return false
    end
    local lat, ang, dF = self:vinePose(ax, az, dx, dz, qx, qz)
    -- contrôle avant la baisse de l'outil : à vitesse de travail la baisse part plusieurs mètres avant le rang
    -- (temps de baisse x vitesse) ; une fois l'outil commandé en bas la porte ne contrôlait plus rien et le tracteur
    -- entrait de travers (0,65 m de côté à l'entrée après un demi-tour)
    local kmh = self.io.speed ~= nil and abs(self.io:speed() or 0) or 0
    local gate = max(FieldWorkTask.VINE_GATE, (self.geo.lowerTime or 1) * kmh / 3.6 + FieldWorkTask.VINE_GATE_LOWER)
    -- encore dans le demi-tour (pas tourné vers le rang, ou loin de son axe) : rien à contrôler
    if abs(ang) > FieldWorkTask.VINE_GATE_ANG or abs(lat) > FieldWorkTask.VINE_GATE_LAT then
        return false
    end
    if dF > gate then
        self.io.vineGateArmed = dF <= max(FieldWorkTask.VINE_ARM_DIST, gate + 2) -- (vite : porte au-delà de 12 m)
        return false
    end
    if dF < -2 then
        self.vineGateOk = i -- déjà dans le rang (reprise en plein rang)
        return false
    end
    if abs(lat) <= self:vineLatOk() and abs(ang) <= FieldWorkTask.VINE_ANG_OK then
        self.vineGateOk = i
        self.vineRepos = nil
        log("%s : vigne : tracteur aligné à l'entrée du rang (point %d) : écart %.2f m, cap %.1f°", self:name(), i, lat, math.deg(ang))
        return false
    end
    self.vineAlign = { i = i, ax = ax, az = az, dx = dx, dz = dz, qx = qx, qz = qz, phase = "stop", next = "recul", n = 0, rev = 0 }
    log("%s : vigne : tracteur pas aligné à %.1f m du premier piquet (point %d) : écart %.2f m, cap %.1f° : redressement", self:name(), max(0, dF), i, lat, math.deg(ang))
    self:setState("alignement")
    return true
end

-- (01/12) vigne : true si le trajet des VINE_PATH_AHEAD prochains mètres (tracteur compris) passe sur un rang
FieldWorkTask.VINE_PATH_AHEAD = 8
function FieldWorkTask:vinePathHitsRow()
    local leg, test = self.leg, self.opts ~= nil and self.opts.vineRows or nil
    if leg == nil or leg.ref == nil or test == nil then
        return true
    end
    local x, z
    if leg.mode == "tool" then
        x, z = self.io:toolPose()
    else
        x, z = self.io:tractorPose()
    end
    local st = F.Ref.project(leg.ref, x, z, leg.vsHint or leg.sHint, F.WINDOW)
    local ahead = FieldWorkTask.VINE_PATH_AHEAD + (leg.mode == "tool" and (self.geo.behind or 0) + (self.geo.front or 0) or (self.geo.front or 0))
    local sEnd = leg.ref.sEnd or st
    local s = st
    while s <= math.min(st + ahead, sEnd + (self.geo.front or 0)) do
        local px, pz = F.Ref.point(leg.ref, s)
        local ok, hit = pcall(test, px, pz)
        if ok and hit == true then
            return true
        end
        s = s + 0.5
    end
    return false
end

-- arrière de l'attelage (outil porté) libre : sol permis et aucun obstacle fixe
function FieldWorkTask:vineRearFree(px, pz, hx, hz)
    local g = self.geo
    local back = (g.behind or 0) + (g.toolLen or 2) / 2 + FieldWorkTask.VINE_REAR_CLEAR
    local rx, rz = px - hx * back, pz - hz * back
    if not self.io:pointAllowed(rx, rz) then
        return false
    end
    -- sonde à la largeur du tracteur (muret, poteaux), pieds de vigne ignorés (les rangs sont dans pointAllowed)
    if FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil then
        local half = FPPlanVines ~= nil and FPPlanVines.END_PROBE_HALF or 1.0
        local ok, what = pcall(FPPlanBorder.obstacleAt, rx, rz, half, nil, true)
        if ok and what ~= nil then
            return false
        end
    end
    return true
end

function FieldWorkTask:vineAlignTick(dt)
    local va, io = self.vineAlign, self.io
    io.vineGateArmed = true
    local lat, ang, dF, px, pz, hx, hz = self:vinePose(va.ax, va.az, va.dx, va.dz, va.qx, va.qz)
    local kmh = io:speed()
    local W, maxSteer = self.geo.wheelBase, self.geo.maxSteer
    -- projection du tracteur sur l'axe
    local s = (px - va.ax) * va.dx + (pz - va.az) * va.dz
    if va.phase == "stop" then
        io:hold(dt)
        if abs(kmh) <= FieldWorkTask.STOPPED_KMH then
            va.phase = va.next
            if va.phase == "recul" then
                va.n = va.n + 1
                va.rev = 0
                va.stall = 0
                va.lastS = s
                if va.n > FieldWorkTask.VINE_ALIGN_MAX then
                    self:vineReposition(va.i, string.format("pas aligné après %d redressements (écart %.2f m, cap %.1f°)", FieldWorkTask.VINE_ALIGN_MAX, lat, math.deg(ang)))
                end
            end
        end
        return
    end
    local rev = va.phase == "recul"
    -- en avant, la porte arrête l'avant du tracteur à VINE_GATE m du premier pied : capteur de recul seulement
    local o = rev and io:obstacle(true) or nil
    if o ~= nil then
        io:hold(dt) -- obstacle (véhicule, personne) : attente sur place
        return
    end
    if rev then
        va.rev = va.rev + abs((va.lastS or s) - s)
        va.lastS = s
        local good = abs(lat) <= self:vineLatOk() / 2 and abs(ang) <= FieldWorkTask.VINE_ANG_OK / 2
        -- (02/12, Mach 4R + Disc-O-Vigne, vigne 249 : recul commandé 60 s sans bouger, outil contre des pieds de vigne
        -- que le capteur laisse passer) recul sans mouvement pendant VINE_STALL s : recul fini, comme sans place
        if abs(kmh) < FieldWorkTask.VINE_STALL_KMH then
            va.stall = (va.stall or 0) + dt / 1000
        else
            va.stall = 0
        end
        local stalled = va.stall >= FieldWorkTask.VINE_STALL
        if stalled then
            log("%s : vigne : recul bloqué (immobile %.1f s après %.1f m)", self:name(), va.stall, va.rev)
            if va.rev < 0.2 then
                -- rien gagné en reculant : redresser ici ne donnera rien, manœuvre recalculée depuis où il est
                self:vineReposition(va.i, string.format("recul impossible (écart %.2f m, cap %.1f°)", lat, math.deg(ang)))
                return
            end
        end
        if good or stalled or va.rev >= FieldWorkTask.VINE_REV_MAX or not self:vineRearFree(px, pz, hx, hz) then
            if va.rev < 0.2 and not good and not stalled then
                log("%s : vigne : pas de place pour reculer (arrière de l'outil contre un obstacle ou hors du sol permis)", self:name())
            end
            va.phase, va.next = "stop", "avance"
            io:hold(dt)
            return
        end
        -- (02/12, Mach 4R articulé) machine articulée : pilotée depuis sa partie arrière, visée plus loin, braquage borné
        -- et recul lent (comme le recul des manœuvres, FieldWorkTaskGame : reversePose)
        local rx, rz, rhx, rhz, rW = nil, nil, nil, nil, nil
        if io.reversePose ~= nil then
            rx, rz, rhx, rhz, rW = io:reversePose()
        end
        if rx ~= nil then
            local rs = (rx - va.ax) * va.dx + (rz - va.az) * va.dz
            local look = math.max(FieldWorkTask.VINE_LOOK_REV, FieldWorkTask.RECUL_ARTIC_LOOK * (rW or W))
            local tx, tz = va.ax + va.dx * (rs - look), va.az + va.dz * (rs - look)
            local frac = F.clamp(F.steerReverse(rx, rz, rhx, rhz, tx, tz, rW or W, maxSteer), -FieldWorkTask.RECUL_ARTIC_STEER,
                FieldWorkTask.RECUL_ARTIC_STEER)
            io:drive(dt, frac, math.min(FieldWorkTask.VINE_REV_KMH, FieldWorkTask.RECUL_ARTIC_KMH), false)
            return
        end
        local tx, tz = va.ax + va.dx * (s - FieldWorkTask.VINE_LOOK_REV), va.az + va.dz * (s - FieldWorkTask.VINE_LOOK_REV)
        io:drive(dt, F.steerReverse(px, pz, hx, hz, tx, tz, W, maxSteer), FieldWorkTask.VINE_REV_KMH, false)
        return
    end
    -- avance jusqu'à la porte
    if dF <= FieldWorkTask.VINE_GATE then
        if abs(lat) <= self:vineLatOk() and abs(ang) <= FieldWorkTask.VINE_ANG_OK then
            log("%s : vigne : tracteur aligné après %d redressement(s) (point %d) : écart %.2f m, cap %.1f°", self:name(), va.n, va.i, lat, math.deg(ang))
            self.vineGateOk = va.i
            self.vineAlign = nil
            io.vineGateArmed = false
            self.vineRepos = nil
            if self.leg ~= nil then
                self:startLegState(self.leg)
            end
            return
        end
        log("%s : vigne : redressement %d (point %d) : toujours pas aligné à la porte : écart %.2f m, cap %.1f° (accepté %.2f m, %.1f°)",
            self:name(), va.n, va.i, lat, math.deg(ang), self:vineLatOk(), math.deg(FieldWorkTask.VINE_ANG_OK))
        va.phase, va.next = "stop", "recul"
        io:hold(dt)
        return
    end
    local tx, tz = va.ax + va.dx * (s + FieldWorkTask.VINE_LOOK_FWD), va.az + va.dz * (s + FieldWorkTask.VINE_LOOK_FWD)
    io:drive(dt, F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer), FieldWorkTask.VINE_FWD_KMH, true)
end

return FieldWorkTask
