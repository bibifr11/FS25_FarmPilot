-- ============================================================================================================
-- FarmPilot : BaleCollectTask.lua
-- Mode Autonome, remorque à balles : ramassage des balles du champ (notre script, sans Courseplay).
--
-- Règle (09/11) :
-- - Remorque en position travail (bras sorti), puis, tant qu'elle n'est pas pleine : la balle à ramasser la plus
--   proche (BaleLoaderManager.findBales : rondes ou carrées selon la remorque, enrubannées ou non selon le réglage).
-- - Le jeu attrape une balle quand elle passe à moins de pickupRange (3 m en général) du nœud du bras, côté bras.
--   On se met donc dans l'axe d'approche avec le décalage du bras : la ligne suivie par le tracteur passe à côté de
--   la balle, de la distance entre l'axe de la remorque et le bras ; le bras passe sur la balle.
-- - Axe d'approche (09/11) : du tracteur vers la balle, ronde ou carrée (le bras prend une balle carrée dans
--   n'importe quel sens) ; la ligne passe par le tracteur, le bras sur la balle. Le chemin jusqu'au début de la ligne
--   (APPROACH_RUN m avant le bras) : chercheur de chemin de FarmPilot ; déjà dans l'axe : pas de chemin, la ligne
--   directement. Chemin refusé (virage trop serré pour la remorque...) : approche directe, tout droit sur la ligne
--   depuis là où il est ; le bras fait le reste. Pareil si le début de la ligne est à moins de MIN_PATH m (balle
--   proche, tracteur pas dans l'axe ; une balle juste devant le tracteur : recul d'abord). Loin de la balle (plus de FAR_DISTANCE m) : FAR_SPEED km/h.
-- - Sur la ligne : APPROACH_SPEED km/h, point suivi LINE_LOOKAHEAD m devant sur la ligne. Le bras bouge = balle
--   prise : arrêt jusqu'à la fin du chargement, puis la balle suivante.
-- - Bras passé PASS_BEYOND m après la balle sans la prendre (ou délai dépassé) : raté, nouvel essai ; après
--   MAX_TRIES essais la balle est laissée (log).
-- - (15/11) Trop près pour s'aligner (champ 77 : balle à 3 m, de biais, pas de chemin, approche directe ratée puis
--   balle collée contre la roue avant, laissée après 2 essais) : il recule pour repartir mieux. Pas de chemin jusqu'à
--   la ligne d'approche et balle à moins d'ALIGN_CLOSE m : recul tout droit d'ALIGN_BACKOFF m puis nouveau calcul,
--   une fois par balle, avant l'approche directe. Balle ratée à moins d'ALIGN_CLOSE m : même recul avant le nouvel
--   essai. MAX_TRIES passe de 2 à 3 (la remorque doit enlever toutes les balles).
-- - Fin : « full » (pleine), « noBales » (plus de balle à ramasser), ou une erreur (« noLoader », « noWork »).
--   La remorque repasse en position transport avant de rendre la main (route vers le dépôt).
-- - (09/11) Départ bloqué : une balle juste devant le tracteur (la suivante d'un rang, celle que le bras charge) bloque
--   le départ du chemin. Le tracteur recule tout droit de BACKOFF_DISTANCE m puis recalcule ; ce n'est pas compté
--   comme un essai raté. Au plus BACKOFF_MAX reculs de suite au même endroit, ensuite essai raté comme avant.
--   Même recul avant de rendre la main pour le dépôt si une balle est juste devant ou si le dernier départ était bloqué.
-- - (09/11) Bouton >> (Continuer) : fin « continue » dès que le bras a fini sa balle, bras rentré ; ensuite dépôt
--   tout de suite, ou champ laissé si la remorque est vide (AutonomousBales.lua).
-- - (15/11) Ensemble, vitesse, ordre (942 + Arcusin AutoStack au champ 5 : 2 km/h, bras passé à 7,5 / 8,2 / 8,9 m
--   des balles, 40 à 57 s par essai, balle laissée après 2 essais, il tournait à côté).
--   Avant : balle proche hors de l'axe (début de ligne à moins de MIN_PATH m) = approche directe, ligne qui part du
--   tracteur : il braquait à fond, la remorque coupait le virage et le bras passait loin ; sur la ligne la vitesse
--   tombait à 30 % dès que le point suivi passait à plus de 30° (6 -> 1,8 km/h) ; balle suivante = la plus proche
--   (+20 m derrière), sans compter le virage : un rang pris dans le désordre, avec des boucles.
--   Maintenant :
--   1. ordre : la balle suivante est celle qui coûte le moins à l'ensemble : mètres roulés jusqu'à ce que le bras
--      passe sur la balle, virage et demi-tour compris (courbe de Dubins au rayon de l'ensemble, celui du chercheur
--      de chemin, depuis PATH_START m devant le tracteur jusqu'à PATH_END m avant le début de la ligne). Plusieurs
--      sens d'approche sont essayés par balle (tous les HEADING_STEP degrés, et la ligne qui part du tracteur) ;
--      début de ligne hors du champ ou ligne qui passe sur une autre balle (sous le tracteur ou la remorque) :
--      coût en plus. Déjà dans l'axe (bras sur la trace de la balle, tracteur et remorque droits) : tout droit, sans
--      chemin ; à coût égal, tout droit (PATH_OVERHEAD m de plus pour un chemin). Une balle dans l'axe devant passe
--      ainsi avant une balle un peu plus proche sur le côté ou derrière : un rang est pris à la suite, sans boucle ;
--   2. ensemble : plus d'approche directe pour une balle proche hors de l'axe. Le début de la ligne est assez loin
--      (behind + APPROACH_RUN m avant la balle) pour que tracteur et remorque soient droits quand le bras arrive, et le
--      chercheur de chemin (rayon et remorque comptés) fait la boucle jusque-là. Sur la ligne, le point suivi est
--      décalé de l'écart du bras qui ne vient pas du tracteur (remorque en biais) : c'est le bras qui est ramené sur la
--      balle, pas seulement le nez du tracteur. Approche directe seulement en dernier recours (pas de chemin), avec ce
--      même suivi ;
--   3. vitesse : APPROACH_SPEED km/h près de la balle, FAR_SPEED km/h loin (plus de FAR_DISTANCE m), chemin à la
--      vitesse du champ ; ralentissement seulement si le point suivi est très en biais, progressif (LINE_SLOW_ANGLE,
--      LINE_SLOW_FACTOR) ; point suivi plus loin quand il roule vite. Le jeu attrape la balle en roulant
--      (BaleLoader.onUpdate : balle dans le déclencheur du bras et à moins de pickupRange, aucun contrôle de vitesse),
--      mais n'en prend pas d'autre tant que le bras charge (getIsBaleGrabbingAllowed) : pendant le chargement il
--      continue tout droit sur la ligne à GRAB_SPEED km/h, GRAB_ROLL m au plus, et s'arrête si une balle est juste
--      devant le bras ou le tracteur, ou si le bord du champ approche.
--   Traces : coût et sens de la balle choisie, vitesse et écart du bras quand il prend la balle (ou la rate).
-- - (15/11) Décalage de visée (réglage de la remorque, roue dentée, 10 cm par défaut) : visée juste, la roue avant
--   droite du tracteur percutait souvent la balle (balle de travers à côté de la roue). La ligne du tracteur passe
--   d'autant plus loin de la balle ; le bras vise ce point (balle un peu plus loin que le bras, toujours dans
--   pickupRange). Suivi et « déjà dans l'axe » comptent l'écart à ce point visé, pas au centre de la balle.
-- - (15/11) Enrubanneuse (BaleWrapperManager.lua) : même tâche, même choix de la balle et même ligne d'approche (bras
--   de l'enrubanneuse, nearestDistance du jeu, décalage de visée). Différences :
--   1. préparation : pose automatique des balles mise (rendue comme avant à la fin), balle déjà en cours finie
--      d'abord, bras mis dans ses limites de repli (dépliée) ;
--   2. balles visées : celles à enrubanner seulement (getIsBaleWrappable) ; les balles enrubannées restent des
--      obstacles (ligne qui passe dessus, balle devant le bras ou le tracteur) mais ne sont jamais visées ;
--   3. balle prise : tout droit WRAP_ROLL m, puis arrêt jusqu'à ce que la machine soit revenue au repos (balle
--      enrubannée puis posée derrière) ; balle finie que le jeu ne pose pas : on la fait poser (FINISH_GRACE ms),
--      zone de pose prise : WRAP_NUDGE m en avant ; plus de WRAP_TIMEOUT ms : arrêt (« noWrap ») ;
--   4. plus de film (avant de viser une balle, ou balle prise qui attend le film) : fin « noFilm » (recharge,
--      AutonomousBales.lua) ;
--   5. fin (plus de balle, >>, plus de film) : machine au repos puis repliée avant la route ;
--   6. titre « Enrubanne les balles (faites/restantes) ».
--
-- Lancé par AutonomousBales.lua (étape « collect »).
-- ============================================================================================================

ADBaleCollectTask = ADInheritsFrom(AbstractTask)

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADBaleCollectTask.APPROACH_SPEED = 10       -- km/h sur la ligne d'approche, près de la balle (6 avant le 15/11)
ADBaleCollectTask.LINE_LOOKAHEAD = 6        -- m : point suivi devant le tracteur, sur la ligne (au moins)
ADBaleCollectTask.LOOKAHEAD_TIME = 1.6      -- s : point suivi plus loin quand il roule plus vite (vitesse x ce temps)
ADBaleCollectTask.LINE_SLOW_ANGLE = 45      -- degrés : ralentissement progressif de 0,75 à 1,5 fois cet angle (20 avant)
ADBaleCollectTask.LINE_SLOW_FACTOR = 0.5    -- part de la vitesse gardée au bout du ralentissement (0,3 avant)
ADBaleCollectTask.ARM_GAIN = 1.0            -- part de l'écart du bras (en plus de celui du tracteur) corrigée sur la ligne
ADBaleCollectTask.ARM_DECAY = 6             -- m : la remorque se remet dans l'axe du tracteur sur à peu près cette longueur
ADBaleCollectTask.ARM_SHIFT_MAX = 1.5       -- m : décalage maxi du point suivi pour ramener le bras
ADBaleCollectTask.ARM_HEADING_MAX = 25      -- degrés : tracteur plus en biais que ça sur la ligne = pas de correction du bras
ADBaleCollectTask.APPROACH_RUN = 12         -- m de ligne droite avant que le bras arrive à la balle (en plus de behind)
ADBaleCollectTask.ON_LINE_DISTANCE = 0.8    -- m : bras à moins de ça de la trace de la balle = déjà dans l'axe (tracteur avant le 15/11)
ADBaleCollectTask.ON_LINE_SLOPE = 0.05      -- m d'écart du bras permis en plus par mètre jusqu'à la balle
ADBaleCollectTask.ON_LINE_ARM_MIN = 4       -- m : bras au moins à ça avant la balle pour la prendre tout droit
ADBaleCollectTask.ON_LINE_ANGLE = 12        -- degrés : tracteur et remorque dans l'axe à moins de ça
ADBaleCollectTask.ON_LINE_LATERAL_COST = 5  -- m de coût par mètre d'écart du bras ou du tracteur à la ligne (tout droit)
ADBaleCollectTask.PASS_BEYOND = 3           -- m : bras passé de ça après la balle sans l'attraper = raté
ADBaleCollectTask.MAX_TRIES = 3             -- essais par balle (2 avant le 15/11)
ADBaleCollectTask.ALIGN_CLOSE = 15          -- m (15/11) : balle plus près que ça, pas de chemin ou ratée = recul d'abord
ADBaleCollectTask.ALIGN_BACKOFF = 15        -- m (15/11) de recul tout droit pour repartir dans l'axe
ADBaleCollectTask.PREPARE_TIMEOUT = 20000   -- ms pour sortir ou rentrer le bras
ADBaleCollectTask.REQUEST_INTERVAL = 5000   -- ms entre deux demandes de sortie du bras
ADBaleCollectTask.APPROACH_TIMEOUT = 60000  -- ms sur la ligne d'approche (+ le temps de rouler jusqu'à la balle)
ADBaleCollectTask.FAR_DISTANCE = 20         -- m : bras plus loin que ça avant la balle = FAR_SPEED
ADBaleCollectTask.FAR_SPEED = 15            -- km/h sur la ligne, loin de la balle (12 avant le 15/11)
ADBaleCollectTask.DRIVE_TIMEOUT = 180000    -- ms sur le chemin jusqu'à la ligne
ADBaleCollectTask.GRAB_TIMEOUT = 30000      -- ms pour que le bras finisse de charger
ADBaleCollectTask.STUCK_TIME = 10000        -- ms arrêté sur la ligne d'approche = bloqué
ADBaleCollectTask.CHECK_INTERVAL = 1000     -- ms entre deux contrôles de la balle visée
ADBaleCollectTask.BACKOFF_DISTANCE = 10     -- m de recul quand une balle bloque le départ du chemin
ADBaleCollectTask.BACKOFF_SPEED = 5         -- km/h en recul
ADBaleCollectTask.BACKOFF_TIMEOUT = 25000   -- ms pour reculer
ADBaleCollectTask.BACKOFF_REAR_BLOCKED = 1500 -- ms de capteur arrière bloqué : recul arrêté là
ADBaleCollectTask.BACKOFF_MAX = 2           -- reculs de suite au même endroit
ADBaleCollectTask.BACKOFF_SAME_PLACE = 15   -- m roulés depuis la fin du dernier recul : le compte repart à zéro
ADBaleCollectTask.FRONT_LENGTH = 8          -- m devant l'avant du tracteur : balle qui gêne le départ vers le dépôt
ADBaleCollectTask.FRONT_HALF_WIDTH = 2.5    -- m de chaque côté de l'axe du tracteur
-- (15/11) choix de la balle : coût pour l'ensemble
ADBaleCollectTask.TURN_RADIUS = 9           -- m : rayon de l'ensemble quand le chercheur de chemin ne le donne pas
ADBaleCollectTask.PATH_START = 7            -- m : le chemin part de là devant le tracteur (comme le chercheur de chemin)
ADBaleCollectTask.PATH_END = 7              -- m : et finit tout droit sur cette longueur avant le début de la ligne
ADBaleCollectTask.HEADING_STEP = 30         -- degrés entre deux sens d'approche essayés pour une balle
ADBaleCollectTask.PATH_OVERHEAD = 10        -- m ajoutés à un chemin (calcul, reprise de la ligne) : à coût égal, tout droit
ADBaleCollectTask.BODY_HALF_WIDTH = 1.6     -- m : autre balle à moins de ça de l'axe de la ligne = sous le tracteur
ADBaleCollectTask.BODY_PENALTY = 60         -- m ajoutés au coût d'une ligne qui passe sur une autre balle
ADBaleCollectTask.OFF_FIELD_PENALTY = 80    -- m ajoutés quand le début de la ligne ou la fin du chemin est hors du champ
-- (15/11) chargement en roulant
ADBaleCollectTask.GRAB_SPEED = 6            -- km/h tout droit pendant que le bras charge
ADBaleCollectTask.GRAB_ROLL = 10            -- m roulés au plus pendant le chargement
ADBaleCollectTask.GRAB_CLEAR = 6            -- m devant le bras : une balle là = arrêt (le bras occupé la raterait)
ADBaleCollectTask.GRAB_CLEAR_SIDE = 1.5     -- m de chaque côté de la trace du bras
ADBaleCollectTask.GRAB_FIELD_AHEAD = 6      -- m devant l'avant du tracteur : hors du champ = arrêt
ADBaleCollectTask.GRAB_CHECK_INTERVAL = 250 -- ms entre deux contrôles pendant le chargement en roulant
-- (15/11) enrubanneuse
ADBaleCollectTask.WRAP_ROLL = 4             -- m tout droit après la prise, puis arrêt jusqu'à la balle posée
ADBaleCollectTask.WRAP_TIMEOUT = 90000      -- ms pour prendre, enrubanner et poser une balle
ADBaleCollectTask.WRAP_NUDGE = 5            -- m en avant quand la zone de pose derrière la machine est prise
ADBaleCollectTask.WRAP_NUDGE_SPEED = 3      -- km/h pour ce petit avancement
ADBaleCollectTask.NO_FILM_WAIT = 1000       -- ms : balle prise qui attend le film depuis ça = plus de film

ADBaleCollectTask.claims = {}   -- [balle] = véhicule : balle visée par une remorque (deux remorques au même champ)

local function log(fmt, ...)
    ADBaleLoaderManager.log(fmt, ...)
end

-- ------------------------------------------------------------------------------------------------------------
-- Création
-- ------------------------------------------------------------------------------------------------------------
-- ctx = { tool (remorque), settings (wrap, deposit), fieldNums (numéros du champ), fieldName }
-- (15/11) ctx.tool peut être une enrubanneuse (o.wrapper) ; ctx.wrapped = balles enrubannées au champ (titre)
function ADBaleCollectTask:new(vehicle, ctx)
    local o = ADBaleCollectTask:create()
    o.taskType = "ADBaleCollectTask"
    o.vehicle = vehicle
    o.loader = ctx.tool
    o.ctx = ctx
    o.wrapper = ADBaleLoaderManager.isWrapper ~= nil and ADBaleWrapper ~= nil and ADBaleLoaderManager.isWrapper(ctx.tool) == true
    o.wrap = ctx.settings ~= nil and ctx.settings.wrap or ADBaleLoaderManager.WRAP_ALL
    o.tries = {}         -- [balle] = essais ratés
    o.left = {}          -- [balle] = true : laissée
    o.alignBackOff = {}  -- [balle] = true : (15/11) déjà reculé pour s'aligner sur elle (pas de chemin)
    o.picked = 0
    o.result = nil
    return o
end

function ADBaleCollectTask:setUp()
    self.timer = 0
    self.checkTimer = 0
    self.state = "prepare"
    self.target = nil
    self.lastRequest = nil
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    if self.wrapper and self.oldAutoDrop == nil then
        -- (15/11) pose automatique : le jeu pose la balle enrubannée tout seul (rendue comme avant à la fin)
        local ok, old = FarmPilotCall(ADBaleWrapper.setAutoDrop, self.loader, true)
        if ok then
            self.oldAutoDrop = old
        end
    end
end

function ADBaleCollectTask:name()
    return tostring(self.vehicle.ad.stateModule:getName())
end

function ADBaleCollectTask:setState(state)
    self.state = state
    self.timer = 0
end

function ADBaleCollectTask:holdVehicle(dt)
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
end

-- vitesse du tracteur (km/h)
function ADBaleCollectTask:speedKmh()
    return math.abs((self.vehicle.lastSpeedReal or 0) * 3600)
end

-- ------------------------------------------------------------------------------------------------------------
-- Géométrie : tracteur, remorque, bras
-- ------------------------------------------------------------------------------------------------------------
local function rootOf(object)
    return object.rootNode or (object.components ~= nil and object.components[1] ~= nil and object.components[1].node) or nil
end

local function normalize(x, z)
    local l = math.sqrt(x * x + z * z)
    if l < 1e-6 then
        return 0, 1
    end
    return x / l, z / l
end

-- position et sens du tracteur
function ADBaleCollectTask:tractorPose()
    local node = self.vehicle.components[1].node
    local x, y, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    dx, dz = normalize(dx, dz)
    return x, y, z, dx, dz
end

-- décalage du bras : gx = côté (axe x de la remorque), behind = distance tracteur -> bras dans le sens de marche
function ADBaleCollectTask:grabGeometry()
    local grabNode = ADBaleLoaderManager.grabber(self.loader)
    local root = rootOf(self.loader)
    if grabNode == nil or root == nil then
        return nil
    end
    local wx, wy, wz = getWorldTranslation(grabNode)
    local gx = worldToLocal(root, wx, wy, wz)
    local _, _, tz = worldToLocal(self.vehicle.components[1].node, wx, wy, wz)
    return gx, -tz
end

function ADBaleCollectTask:grabPosition()
    local grabNode = ADBaleLoaderManager.grabber(self.loader)
    local x, y, z = getWorldTranslation(grabNode)
    return x, y, z
end

-- sens de la remorque
function ADBaleCollectTask:loaderDir()
    local root = rootOf(self.loader)
    local dx, _, dz = localDirectionToWorld(root, 0, 0, 1)
    return normalize(dx, dz)
end

local function angleBetween(ax, az, bx, bz)
    local dot = math.max(-1, math.min(1, ax * bx + az * bz))
    return math.deg(math.acos(dot))
end

-- angle signé (degrés) de a vers b, positif vers l'axe x du monde quand a regarde vers +z
local function signedAngle(ax, az, bx, bz)
    return math.deg(math.atan2(ax * bz - az * bx, ax * bx + az * bz)) * -1
end

-- (15/11) rayon de braquage de l'ensemble : celui du chercheur de chemin (remorque comprise), sinon TURN_RADIUS
function ADBaleCollectTask:turnRadius()
    local pf = self.vehicle.ad.pathFinderModule
    local r = pf ~= nil and (pf.realTurnRadius or pf.minTurnRadius) or nil
    if (type(r) ~= "number" or r <= 0) and AutoDrive.getDriverRadius ~= nil then
        local ok, rr = FarmPilotCall(AutoDrive.getDriverRadius, self.vehicle)
        r = ok and rr or nil
    end
    if type(r) ~= "number" or r <= 0 then
        r = ADBaleCollectTask.TURN_RADIUS
    end
    return r
end

-- ------------------------------------------------------------------------------------------------------------
-- Recul quand le départ est bloqué
-- ------------------------------------------------------------------------------------------------------------
-- (15/11) balles qui gênent (sous le tracteur, devant le bras) : remorque, toutes celles qu'elle pourrait prendre
-- (comme avant) ; enrubanneuse, toutes les balles au sol du champ (les enrubannées aussi, qu'elle ne vise pas)
function ADBaleCollectTask:obstacleBales()
    if self.wrapper then
        return ADBaleLoaderManager.fieldBales(self.ctx.fieldNums)
    end
    return ADBaleLoaderManager.findBales(self.loader, self.ctx.fieldNums, ADBaleLoaderManager.WRAP_ALL, {})
end

-- une balle du champ juste devant le tracteur (FRONT_LENGTH m devant son avant, FRONT_HALF_WIDTH m de chaque côté)
function ADBaleCollectTask:baleInFront()
    local okL, list = FarmPilotCall(self.obstacleBales, self)
    if not okL or type(list) ~= "table" then
        return false
    end
    local tx, _, tz, hx, hz = self:tractorPose()
    local front = (self.vehicle.size ~= nil and self.vehicle.size.length ~= nil and self.vehicle.size.length / 2) or 2.5
    for _, c in ipairs(list) do
        local rx, rz = c.x - tx, c.z - tz
        local along = rx * hx + rz * hz
        local side = math.abs(rx * hz - rz * hx)
        if along > 0 and along <= front + ADBaleCollectTask.FRONT_LENGTH and side <= ADBaleCollectTask.FRONT_HALF_WIDTH then
            return true
        end
    end
    return false
end

-- after = "find" (balle suivante) ou "done" (rendre la main pour le dépôt) ; force : sans limite de nombre
function ADBaleCollectTask:startBackOff(after, why, force, distance)
    local tx, _, tz = self:tractorPose()
    -- compte remis à zéro quand le tracteur a roulé ailleurs depuis la fin du dernier recul
    if self.backOffEnd == nil or MathUtil.vector2Length(tx - self.backOffEnd.x, tz - self.backOffEnd.z) > ADBaleCollectTask.BACKOFF_SAME_PLACE then
        self.backOffCount = 0
    end
    if not force and self.backOffCount >= ADBaleCollectTask.BACKOFF_MAX then
        log("%s : %s, déjà %d recul(s) ici", self:name(), tostring(why), self.backOffCount)
        return false
    end
    self.backOffCount = self.backOffCount + 1
    self.backOffStart = { x = tx, z = tz }
    self.backOffAfter = after
    self.backOffDistance = distance or ADBaleCollectTask.BACKOFF_DISTANCE
    self.rearBlockedTime = 0
    local rx, ry, rz = AutoDrive.localToWorld(self.vehicle, 0, 0, -100)
    self.backOffTarget = { x = rx, y = ry, z = rz }
    self.target = nil
    self:claim(nil)
    self.vehicle.ad.specialDrivingModule:reset()
    log("%s : %s, recul de %d m puis nouveau calcul (recul %d)", self:name(), tostring(why), self.backOffDistance, self.backOffCount)
    self:setState("backoff")
    return true
end

function ADBaleCollectTask:updateBackOff(dt)
    local tx, _, tz = self:tractorPose()
    local done = MathUtil.vector2Length(tx - self.backOffStart.x, tz - self.backOffStart.z)
    local sdm = self.vehicle.ad.specialDrivingModule
    local rearBlocked = self.vehicle.ad.collisionDetectionModule:checkReverseCollision() == true
    self.rearBlockedTime = rearBlocked and (self.rearBlockedTime + dt) or 0
    local rearStop = self.rearBlockedTime >= ADBaleCollectTask.BACKOFF_REAR_BLOCKED
    local timedOut = self.timer >= ADBaleCollectTask.BACKOFF_TIMEOUT
    if done >= (self.backOffDistance or ADBaleCollectTask.BACKOFF_DISTANCE) or rearStop or timedOut then
        log("%s : recul fini (%.1f m%s)", self:name(), done, rearStop and ", arrêté par le capteur arrière" or (timedOut and ", délai dépassé" or ""))
        self.backOffEnd = { x = tx, z = tz }
        sdm:reset()
        self:holdVehicle(dt)
        if self.backOffAfter == "done" then
            self:finished()
        else
            self:setState("find")
        end
        return
    end
    if rearBlocked then
        sdm:stopAndHoldVehicle(dt)
        return
    end
    sdm:releaseVehicle()
    local v = self.vehicle
    if v.startMotor ~= nil and v.getIsMotorStarted ~= nil and not v:getIsMotorStarted() and (v.getCanMotorRun == nil or v:getCanMotorRun()) then
        v:startMotor()
    end
    sdm:reverseToTargetLocation(dt, self.backOffTarget, ADBaleCollectTask.BACKOFF_SPEED)
end

-- ------------------------------------------------------------------------------------------------------------
-- Fin
-- ------------------------------------------------------------------------------------------------------------
function ADBaleCollectTask:finish(result)
    if self.result ~= nil then
        return
    end
    self.result = result
    self.target = nil
    self:claim(nil)
    if self.wrapper then
        local okF, film = FarmPilotCall(ADBaleWrapper.filmText, self.loader)
        log("%s : enrubannage fini (%s), %d balle(s) enrubannée(s) par cette tâche, %d au champ, film : %s", self:name(), tostring(result), self.picked,
            self.ctx.wrapped or self.picked, okF and tostring(film) or "?")
    else
        log("%s : ramassage fini (%s), %d balle(s) ramassée(s), %d chargée(s)", self:name(), tostring(result), self.picked,
            ADBaleLoaderManager.loadedCount(self.loader))
    end
    if result == "noBales" then
        -- (15/11) balles autour pas prises avant de partir, et pourquoi
        local tx, _, tz = self:tractorPose()
        FarmPilotCall(ADBaleLoaderManager.reportMissed, self:name(), self.loader, self.ctx.fieldNums, self.wrap, self:skipList(), tx, tz)
    end
    if result == "full" or result == "noBales" or result == "continue" or result == "noFilm" then
        -- bras rentré avant la route
        self.foldRequested = false
        self:setState("fold")
        return
    end
    self:finished()
end

function ADBaleCollectTask:abort()
    self:claim(nil)
    self:restoreWrapper()
end

function ADBaleCollectTask:finished()
    self:claim(nil)
    self:restoreWrapper()
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

-- (15/11) titre « Ramasse les balles (prises/restantes) » : balles sur la remorque / balles encore à ramasser dans le
-- champ pour cette remorque (rondes ou carrées, enrubannées ou non selon le réglage ; balles laissées après MAX_TRIES
-- essais pas comptées). Le compte du champ est refait toutes les REMAINING_EVERY ms (le titre est lu à chaque image).
ADBaleCollectTask.REMAINING_EVERY = 2000

function ADBaleCollectTask:remainingCount()
    local now = g_time or 0
    if self.remaining ~= nil and now >= (self.remainingTime or 0) and now - self.remainingTime < ADBaleCollectTask.REMAINING_EVERY then
        return self.remaining
    end
    self.remainingTime = now
    if self.loader == nil or self.ctx == nil then
        return self.remaining
    end
    local ok, list = FarmPilotCall(ADBaleLoaderManager.findBales, self.loader, self.ctx.fieldNums, self.wrap, self.left)
    if ok and type(list) == "table" then
        self.remaining = #list
    end
    return self.remaining
end

function ADBaleCollectTask:getI18nInfo()
    if self.state == "planning" then
        return self:getPlanningI18n()
    end
    if self.wrapper then
        -- (15/11) « Enrubanne les balles (faites/restantes) » : balles enrubannées et posées au champ / balles encore à
        -- enrubanner (même compte espacé que la remorque)
        local done = self.ctx ~= nil and self.ctx.wrapped or self.picked
        local left = self:remainingCount()
        if left == nil then
            return "$l10n_AD_task_autonomous_wrap;" .. string.format(" (%d)", done)
        end
        return "$l10n_AD_task_autonomous_wrap;" .. string.format(" (%d/%d)", done, left)
    end
    local loaded = ADBaleLoaderManager.loadedCount(self.loader)
    local remaining = self:remainingCount()
    if remaining == nil then
        return "$l10n_AD_task_autonomous_bales;" .. string.format(" (%d)", loaded)
    end
    return "$l10n_AD_task_autonomous_bales;" .. string.format(" (%d/%d)", loaded, remaining)
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.BaleCollectTask = fpp -- [morceau]
fpp.log, fpp.rootOf, fpp.normalize, fpp.angleBetween, fpp.signedAngle = log, rootOf, normalize, angleBetween, signedAngle -- [morceau]
source(Utils.getFilename("scripts/Tasks/BaleCollectTaskLine.lua", g_currentModDirectory)) -- ligne d'approche d'une balle -- [morceau]
source(Utils.getFilename("scripts/Tasks/BaleCollectTaskChoose.lua", g_currentModDirectory)) -- choix de la balle suivante -- [morceau]
source(Utils.getFilename("scripts/Tasks/BaleCollectTaskGrab.lua", g_currentModDirectory)) -- approche et prise de la balle -- [morceau]
source(Utils.getFilename("scripts/Tasks/BaleCollectTaskWrap.lua", g_currentModDirectory)) -- enrubannage et dépose -- [morceau]
