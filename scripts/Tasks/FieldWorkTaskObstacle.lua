-- ============================================================================================================
-- FarmPilot : FieldWorkTaskObstacle.lua
-- Travail au champ : obstacle devant l'attelage (ou derrière en recul), pendant un demi-tour ou sur un rang.
-- 17/11/2026
--
-- Règles appliquées (validées le 17/11) :
-- - arrêt immédiat ; pendant un demi-tour l'outil est déjà levé ; sur un rang il reste baissé pendant l'attente ;
-- - attente ~WAIT ms : l'obstacle part (mobile) = reprise EXACTE, le tronçon en cours continue tel quel ;
-- - obstacle fixe : outil levé, obstacle mémorisé comme un îlot (carré de côté 2 x (rayon + ZONE_MARGIN)) :
--     demi-tour : manœuvre recalculée (FPManeuver.best) depuis la pose actuelle jusqu'au début du rang suivant,
--     avec l'obstacle parmi les îlots ; sinon chercheur de chemin au plus près (Strict) jusqu'à la ligne
--     d'approche du rang suivant, l'obstacle en zone interdite ;
--     rang : on reprend le rang après l'obstacle (premier point à plus de rayon + JUMP_MARGIN m), par le chercheur
--     de chemin ; le bout de rang laissé autour de l'obstacle est écrit au journal ;
-- - rien ne passe : recul sur son tracé (ligne droite derrière, BACKOFF m au plus, sur le champ, hors culture),
--   puis nouvel essai ; toujours rien : reste sur place, état « obstacle_demi_tour » (message « Obstacle au
--   demi-tour ») ou « bloque » sur un rang, opts.onBlocked(vehicle, raison), nouvel essai toutes les RETRY ms ;
-- - jamais de culture debout, jamais le champ voisin : le chercheur de chemin garde le Strict (aucun repli), la
--   manœuvre recalculée est contrôlée sur tout l'attelage, le recul ne sort pas du champ.
--
-- Branché par : FieldWorkTask.lua (méthodes de FieldWorkTask : onObstacle, updateObstacle, onNoPath).
-- ============================================================================================================

local F = FieldWorkTaskFollow
local T = FieldWorkTask
local log = FieldWorkTask.log

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
T.OBSTACLE_WAIT = 10000     -- ms d'attente avant de traiter l'obstacle comme fixe
T.OBSTACLE_CLEAR = 1500     -- ms sans obstacle vu = parti
-- [FP-DEBUT Obstacle-vehicule-gare 1.5.7.8]
T.OBSTACLE_PARKED_WAIT = 3000 -- ms : véhicule garé (personne ne le conduit) -> obstacle fixe
function T.isParked(v)
    if type(v) ~= "table" then
        return false
    end
    local root = v
    if v.getRootVehicle ~= nil then
        local ok, r = pcall(v.getRootVehicle, v)
        if ok and r ~= nil then
            root = r
        end
    end
    if root.getIsAIActive ~= nil then
        local ok, ai = pcall(root.getIsAIActive, root)
        if not ok or ai then
            return false
        end
    end
    if root.ad ~= nil and root.ad.stateModule ~= nil and root.ad.stateModule.isActive ~= nil then
        local ok, on = pcall(root.ad.stateModule.isActive, root.ad.stateModule)
        if not ok or on then
            return false
        end
    end
    if root.getIsControlled ~= nil then
        local ok, c = pcall(root.getIsControlled, root)
        if not ok or c then
            return false -- un joueur est dedans : il peut le bouger
        end
    end
    return root.getIsAIActive ~= nil -- véhicule du jeu lu ; objet inconnu : pas garé
end
-- [FP-FIN Obstacle-vehicule-gare 1.5.7.8]
T.ZONE_MARGIN = 1.5         -- m autour de l'obstacle (îlot, zone interdite)
T.JUMP_MARGIN = 3           -- m après l'obstacle avant de reprendre le rang
T.BACKOFF = 8               -- m de recul au plus pour se dégager
T.BACKOFF_MIN = 2           -- m : moins = pas de recul possible
T.BACKOFF_STEP = 1          -- m entre deux contrôles du recul
-- [FP-DEBUT Degagement-braque 1.6.5.5]
T.BACKOFF_CLEAR = 1.0       -- m gardés avant l'objet vu par le capteur arrière
T.BACKOFF_ZONE_CLEAR = 0.3  -- m de plus que le rayon d'un obstacle mémorisé (rayon déjà élargi de ZONE_MARGIN)
T.BACKOFF_ARC_ANGLE = math.rad(30) -- attelage visé au plus pendant un dégagement braqué (outil traîné)
-- [FP-FIN Degagement-braque 1.6.5.5]
T.BACKOFF_SAME = 5          -- m : obstacle revu à moins de ça du précédent = le même (plafond des reculs gardé)
T.RETRY = 10000             -- ms entre deux essais quand rien ne passe
T.MAX_TRIES = 2             -- essais (calcul, puis après recul) avant de rester sur place
T.ALIGN_MAX = math.rad(10)  -- outil traîné plus en biais que ça : pas de manœuvre recalculée (chemin)

local sqrt, abs, max = math.sqrt, math.abs, math.max

-- ------------------------------------------------------------------------------------------------------------
-- Détection
-- ------------------------------------------------------------------------------------------------------------
-- (02/12 soir) rayon des manœuvres recalculées : en vigne, outil porté, braquage à fond du tracteur + FPPlanVines.TURN_MARGIN
-- (comme le plan) ; ailleurs le rayon du profil
T.VINE_TRAILED_MARGIN = 0.75 -- m : vigne, outil traîné : braquage du tracteur + 0,75 m (3,3 -> 4,05 m, trace à la main ≈ 4 m)
function T:vineTurnRadius(p)
    local r0 = tonumber(p.tractorRadius)
    -- (05/12 11h32, vigne 249, Mercury traîné : demi-tour fait à la main en une passe au braquage du tracteur, rayon
    -- mesuré sur la trace ≈ 4 m au lieu des 5,8 m de l'outil ; rayon des traces validé 11h36) vigne : outil traîné
    -- aussi au braquage du tracteur + TURN_MARGIN ; l'angle d'attelage est contrôlé par la simulation du catalogue
    if self.opts ~= nil and self.opts.vineRows ~= nil and FPPlanVines ~= nil and FPPlanVines.TURN_MARGIN ~= nil and r0 ~= nil and r0 > 0 then
        -- (05/12 12h05 : « les demi-tours sont pris un peu trop serrés », outil traîné) marge VINE_TRAILED_MARGIN
        local margin = (p.hitch ~= nil and p.hitch.kind ~= nil and p.hitch.kind ~= "porte") and T.VINE_TRAILED_MARGIN or FPPlanVines.TURN_MARGIN
        return math.min(p.turnRadius or math.huge, r0 + margin)
    end
    -- [FP manoeuvre-braquage-reel] arracheuse : rayon réel mesuré s'il est plus grand que la fiche
    if self.realTurnRadius ~= nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
        and ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return self:realTurnRadius(p.turnRadius)
    end
    return p.turnRadius
end

function T:onObstacle(o)
    if o == nil then
        return
    end
    local inTurn = self:inManeuver() or (self.leg ~= nil and self.leg.virtual)
    self.obs = { o = o, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = inTurn, tries = 0, backedOff = false, idx = self.idx }
    -- obstacle à plus de BACKOFF_SAME m du dernier : reculs de dégagement recomptés (le même obstacle revu garde le plafond)
    local b = self.backoffObs
    if b == nil or (o.x - b.x) ^ 2 + (o.z - b.z) ^ 2 > T.BACKOFF_SAME * T.BACKOFF_SAME then
        self.backoffTotal = 0
        self.backoffObs = { x = o.x, z = o.z }
    end
    self.stats.obstacles = self.stats.obstacles + 1
    -- [FP Recul-trace-cap] obstacle pendant un recul : point visé au bout du recul et distance qui restait
    if self.leg ~= nil and self.leg.reverse and self.leg.ref ~= nil and self.reverseLeft ~= nil then
        local okR, tx, tz, left = pcall(self.reverseLeft, self, self.leg)
        if okR and left ~= nil then
            log("%s : obstacle pendant le recul (%s) : point visé (%.1f, %.1f), il restait %.2f m", self:name(),
                tostring(self.leg.label or self.leg.maneuver or "plan"), tx, tz, left)
            -- [FP-DEBUT Vigne-piquet-recul-reel 1.6.5.6] (5/12 14h20, 1.6.5.5, vigne 249 ligne 2 : recul de 8 m coupé presque
            -- tout de suite par un piquet, compté 8 m faits : « pas de place pour reculer ») recul de dégagement compté pour ce
            -- qu'il a vraiment fait
            if self.leg.label == "dégagement" and (self.backoffTotal or 0) > 0 then
                self.backoffTotal = max(0, (self.backoffTotal or 0) - left)
                log("%s : recul de dégagement interrompu : %.1f m non faits rendus (%.1f m comptés depuis le dernier travail)", self:name(),
                    left, self.backoffTotal)
            end
            -- [FP-FIN Vigne-piquet-recul-reel 1.6.5.6]
        end
    end
    self:setState("obstacle")
    log("%s : obstacle %s en (%.1f, %.1f), rayon %.1f m, %s au point %d : arrêt et attente", self:name(), o.what or "", o.x, o.z, o.r or 0,
        inTurn and "pendant un demi-tour" or "sur un rang", self.idx)
    -- [FP-DEBUT Vigne-contact-recul] (5/12, 1.6.4.0, vigne 249 : avant contre un piquet, « il ne fait pas de marche
    -- arrière au contact ») contact devant en vigne : recul de dégagement tout de suite (tout droit derrière l'attelage,
    -- jamais fini dans un rang, BACKOFF au plus), puis nouvel essai ; sinon suite habituelle
    if o.contact then
        self.obs.backedOff = true
        log("%s : vigne : contact devant : recul de dégagement avant de recalculer", self:name())
        if self:backoff() then
            return
        end
    end
    -- [FP-FIN Vigne-contact-recul]
end

function T:updateObstacle(dt)
    self.io:hold(dt)
    local ob = self.obs
    if ob == nil then
        self:setState("rang")
        return
    end
    local now = self.io:now()
    if self.state == "obstacle" then
        local rev = self.leg ~= nil and self.leg.reverse or false
        local o = self.io:obstacle(rev)
        if o ~= nil then
            ob.lastSeen = now
            ob.o = o
        elseif now - ob.lastSeen >= T.OBSTACLE_CLEAR then
            log("%s : obstacle parti après %.1f s : reprise au point %d", self:name(), (now - ob.t0) / 1000, self.idx)
            self.obs = nil
            if self.leg ~= nil then
                self:startLegState(self.leg)
            else
                self:setState("rang")
            end
            return
        end
        if now - ob.t0 >= T.OBSTACLE_WAIT and self.chopper ~= nil then
            -- (21/11, 1.1.8.4) minimum d'interaction avec les bennes (appel, recul, positionnement) : une benne qui
            -- gêne le passage recule (FieldWorkTaskMakeWay), sinon tout reste bloqué
            if FieldWorkTaskMakeWay ~= nil and FieldWorkTaskMakeWay.clearWay ~= nil then
                pcall(FieldWorkTaskMakeWay.clearWay, self)
            end
            -- (21/11, 1.1.8.3 champ 13) ensileuse : elle suit le plan point par point ; quelque chose sur son tracé :
            -- elle s'arrête et attend, c'est tout (pas de contournement, pas de rang sauté, pas d'autre point)
            if now - (ob.chopperLog or ob.t0) >= T.OBSTACLE_WAIT then
                ob.chopperLog = now
                log("%s : ensileuse : toujours quelque chose sur son tracé après %.0f s au point %d : elle attend (suit le plan, aucun contournement)",
                    self:name(), (now - ob.t0) / 1000, self.idx)
            end
            return
        end
        -- [FP-DEBUT Obstacle-vehicule-gare 1.5.7.8]
        -- (2/12 21h11, 1.5.7.7, vigne 249) Mach 4R garé devant pendant un demi-tour : 10 s d'attente, demande de passage
        -- (personne pour bouger), encore 10 s : à 16 s le joueur l'a poussé à la main. Véhicule que personne ne conduit
        -- (ni ouvrier du jeu ni AutoDrive) : obstacle fixe au bout de OBSTACLE_PARKED_WAIT, contournement / recul.
        if ob.o ~= nil and ob.o.vehicle ~= nil and not ob.parkedDone and now - ob.t0 >= T.OBSTACLE_PARKED_WAIT and T.isParked(ob.o.vehicle) then
            ob.parkedDone = true
            log("%s : %s garé, personne ne le conduit : obstacle fixe après %.0f s, dégagement", self:name(), tostring(ob.o.what), (now - ob.t0) / 1000)
            self:obstacleRecalc()
            return
        end
        -- [FP-FIN Obstacle-vehicule-gare 1.5.7.8]
        if now - ob.t0 >= T.OBSTACLE_WAIT and ob.o ~= nil and ob.o.vehicle ~= nil and not ob.askedWay then
            -- (22/11, 1.2.2.5) véhicule devant (souvent sa benne qui attend) : on lui demande de reculer, attente encore
            ob.askedWay = true
            ob.t0 = now
            log("%s : %s toujours là après %.0f s : on lui demande de libérer le passage", self:name(), tostring(ob.o.what), T.OBSTACLE_WAIT / 1000)
            if FieldWorkTaskMakeWay ~= nil and FieldWorkTaskMakeWay.clearWay ~= nil then
                pcall(FieldWorkTaskMakeWay.clearWay, self)
            end
            return
        end
        if now - ob.t0 >= T.OBSTACLE_WAIT then
            log("%s : obstacle toujours là après %.0f s : obstacle fixe", self:name(), (now - ob.t0) / 1000)
            self:obstacleRecalc()
        end
        return
    end
    -- reste sur place, nouvel essai de temps en temps
    if now - (ob.blockedSince or now) >= T.RETRY then
        ob.tries = 0
        ob.backedOff = false
        log("%s : nouvel essai après l'obstacle", self:name())
        self:obstacleRecalc()
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Obstacle fixe
-- ------------------------------------------------------------------------------------------------------------
function T:addObstacleZone(o)
    -- [FP-DEBUT Vigne-piquet-recul-reel 1.6.5.6] (5/12 14h20, ligne 2 : piquet touché en se replaçant devenu « îlot de
    -- 4 m », plus aucun demi-tour possible) vigne : un pied de vigne ou un piquet n'est pas un îlot (les rangs sont
    -- déjà dans le plan, la manœuvre ne passe jamais dessus) ; sonde du jeu sans rien d'autre (muret, arbre, engin)
    -- autour du point = pas d'îlot
    if self.opts ~= nil and self.opts.vineRows ~= nil and FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil then
        local half = (FieldWorkTaskGame ~= nil and FieldWorkTaskGame.VINE_PROBE_HALF) or 1.5
        local ok, what = pcall(FPPlanBorder.obstacleAt, o.x, o.z, half, nil, true)
        local veh = false
        if self.io ~= nil and self.io.otherVehicleNear ~= nil then
            local okV, near = pcall(self.io.otherVehicleNear, self.io, o.x, o.z, half + ((FieldWorkTaskGame ~= nil and FieldWorkTaskGame.VINE_VEHICLE_MARGIN) or 2.5))
            veh = okV and near == true
        end
        if ok and what == nil and not veh then
            log("%s : vigne : obstacle en (%.1f, %.1f) = pied de vigne ou piquet seulement : pas d'îlot", self:name(), o.x, o.z)
            return nil
        end
    end
    -- [FP-FIN Vigne-piquet-recul-reel 1.6.5.6]
    local r = (o.r or 1) + T.ZONE_MARGIN
    for _, z in ipairs(self.obstacleZones) do
        if abs(z.x - o.x) + abs(z.z - o.z) < 0.5 then
            return z
        end
    end
    local z = { x = o.x, z = o.z, radius = r }
    self.obstacleZones[#self.obstacleZones + 1] = z
    return z
end

-- îlots du champ + obstacles (carrés)
function T:islandsWithObstacles()
    local list = {}
    for _, isl in ipairs(self.opts.islands or {}) do
        list[#list + 1] = isl
    end
    for _, z in ipairs(self.obstacleZones) do
        local r = z.radius
        list[#list + 1] = { { x = z.x - r, z = z.z - r }, { x = z.x + r, z = z.z - r }, { x = z.x + r, z = z.z + r }, { x = z.x - r, z = z.z + r } }
    end
    return list
end

-- garde-fou de conduite (sortie du champ, écart au tracé) : arrêt, puis on rejoint le rang suivant par le
-- chercheur de chemin (au plus près, sur le champ) ; sinon reste sur place (« Obstacle au demi-tour ») et réessaie
function T:onLeaveGuard(why)
    log("%s : ATTENTION %s (%s, point %d) : arrêt, on rejoint la suite du plan", self:name(), why, tostring(self.state), self.idx)
    if self.toolCmd == "down" then
        self:toolUp("garde-fou", self.idx)
    end
    self.obs = { o = nil, guard = true, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = true, tries = 0, backedOff = false, idx = self.idx }
    self.stats.guards = (self.stats.guards or 0) + 1
    self:startJoin(self:joinIndexFrom(self.idx), self.obstacleZones, "garde-fou")
end

-- manœuvre du plan invalide (points b0 à b1) : traitée comme un obstacle fixe au demi-tour
function T:onInvalidManeuver(b0, b1, name, why)
    self.stats.invalid = self.stats.invalid + 1
    log("%s : ATTENTION manœuvre %s du plan (points %d à %d) %s : jamais conduite telle quelle, manœuvre recalculée", self:name(),
        tostring(name), b0, b1, why)
    self.obs = { o = nil, invalid = { b0 = b0, b1 = b1 }, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = true, tries = 0,
        backedOff = false, idx = b0 }
    self:invalidRecalc()
end

-- (23/11, 1.2.5.0) demi-tour de bout de ligne calculé sur place (comme Courseplay) : même chemin qu'une manœuvre
-- invalide (catalogue depuis la pose réelle, sinon chemin au plus près, sinon « Obstacle au demi-tour »), sans
-- compter d'invalide
function T:onLiveTurn(b0, b1, name)
    self.stats.maneuvers = self.stats.maneuvers + 1
    log("%s : demi-tour calculé sur place après le rang %s (aperçu du plan : %s)", self:name(), tostring(self.wps[math.max(1, b0 - 1)].row),
        tostring(name))
    self.obs = { o = nil, invalid = { b0 = b0, b1 = b1 }, live = true, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = true, tries = 0,
        backedOff = false, idx = b0 }
    if self:vineBackToStake(b0) then -- [FP Vigne-recul-au-piquet]
        return
    end
    self:invalidRecalc()
end

-- [FP-DEBUT Vigne-recul-au-piquet]
-- (05/12 11h31, vigne 249 : « ta première chose quand tu as le signal de bout de vigne c'est de reculer droit pour
-- que le piquet de vigne soit entre les roues AV et AR, de là tu peux calculer ton demi-tour ») vigne : au repère de
-- bout de ligne, recul tout droit dans l'axe du couloir fini jusqu'au milieu de l'empattement au dernier piquet
-- (fin de la passe), puis demi-tour calculé sur place depuis cette pose
T.VINE_STAKE_BACK_MIN = 0.3 -- m : en dessous, pas de recul
T.VINE_STAKE_BACK_MAX = 12  -- m : recul au plus
function T:vineBackToStake(b0)
    if self.opts == nil or self.opts.vineRows == nil then
        return false
    end
    -- (05/12 11h37) tous les outils de vigne sauf la prétailleuse
    if self.vineTaille ~= nil and self:vineTaille() then
        return false
    end
    local a, b = self.wps[b0 - 2], self.wps[b0 - 1]
    if a == nil or b == nil then
        return false
    end
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    local g = self.geo
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    -- [FP-DEBUT Vigne-recul-roues-AR]
    -- recul droit jusqu'à ce que le dernier piquet soit aux roues arrière du tracteur (essieu arrière = point de
    -- conduite), sans limite à l'empattement
    local len = (px - b.x) * dx + (pz - b.z) * dz
    if len < T.VINE_STAKE_BACK_MIN then
        return false
    end
    len = math.min(len, T.VINE_STAKE_BACK_MAX)
    -- [FP-FIN Vigne-recul-roues-AR]
    if self.toolCmd == "down" then
        self:toolUp("bout de rang de vigne", self.idx)
    end
    local leg
    if g.trailed and ox ~= nil then
        local k0 = (ox - b.x) * dx + (oz - b.z) * dz -- recul droit dans l'axe du rang
        leg = self:virtualLeg({ { x = b.x + dx * k0, z = b.z + dz * k0 }, { x = b.x + dx * (k0 - len), z = b.z + dz * (k0 - len) } }, true, "tool", "recul au piquet", F.REVERSE_SPEED_TRAILED, true)
    else
        leg = self:virtualLeg({ { x = px, z = pz }, { x = px - dx * len, z = pz - dz * len } }, true, "tractor", "recul au piquet", F.REVERSE_SPEED, true)
    end
    leg.after = "vineturn"
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = nil
    self:setState("recul")
    log("%s : vigne : recul droit de %.1f m, dernier piquet aux roues arrière, puis demi-tour calculé", self:name(), len)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTourVigne] %s : recul droit de %.1f m au dernier piquet (%.1f, %.1f) avant le demi-tour", self:name(), len, b.x, b.z))
    end
    return true
end
-- [FP-FIN Vigne-recul-au-piquet]

-- manœuvre recalculée (catalogue, contexte réel) jusqu'au premier point après la manœuvre ; sinon chemin au plus près
-- sur le champ ; sinon reste sur place (« Obstacle au demi-tour ») et réessaie
function T:invalidRecalc()
    local ob = self.obs
    ob.tries = ob.tries + 1
    if self.toolCmd == "down" then
        self:toolUp("manœuvre invalide", self.idx)
    end
    self.leg = nil
    self.queue = {}
    local L = ob.invalid.b1 + 1
    if L > #self.wps then
        log("%s : manœuvre invalide en fin de plan : fin du plan", self:name())
        self.obs = nil
        self.idx = #self.wps + 1
        self:setState("fin")
        return
    end
    if self:catalogDetour(L) then
        return
    end
    self:startJoin(math.min(L + 1, #self.wps), self.obstacleZones, "après la manœuvre invalide")
end

function T:obstacleRecalc()
    local ob = self.obs
    if ob.invalid ~= nil then
        self:invalidRecalc()
        return
    end
    ob.tries = ob.tries + 1
    if self.toolCmd == "down" then
        self:toolUp("obstacle fixe", self.idx)
    end
    self.leg = nil
    self.queue = {}
    if ob.o == nil then
        self:startJoin(self:joinIndexFrom(ob.idx or self.idx), self.obstacleZones, "nouvel essai")
        return
    end
    self:addObstacleZone(ob.o)
    -- (24/11, 1.2.8.8, broyeur champ 27 : arbre revu pendant le trajet vers le début du 2e tour de fourrière, tout
    -- le tour 2 se fait outil baissé : « prochain point de baisse » = début des lignes, tour 2 entier sauté) point
    -- visé dans un morceau travaillé : reprise juste après l'obstacle sur le même tour / rang, comme sur un rang
    local target = ob.idx or self.idx
    -- (01/12, vigne 249 rang 10 : chemin vers le début du couloir, en bas du petit bloc, arrêté au coin du muret ;
    -- « reprise après l'obstacle » sautait les 56 m du petit bloc) vigne : le couloir se fait en entier, le chemin
    -- est recalculé autour de l'obstacle jusqu'à son début
    local vineLane = self.opts ~= nil and self.opts.vineRows ~= nil
    if vineLane and ob.inTurn then
        log("%s : vigne : obstacle sur le trajet vers le début du couloir (point %d) : chemin recalculé autour, couloir fait en entier", self:name(), math.max(1, target - 1))
    end
    if not vineLane and ob.inTurn and target ~= nil and target > 1 and self.an.down[target - 1] then
        log("%s : obstacle pendant le trajet vers le point %d (morceau travaillé) : reprise après l'obstacle sur le même tour ou rang", self:name(), target - 1)
        ob.inTurn = false
        ob.idx = target
    end
    if ob.inTurn then
        local L = self.an.nextLower[math.max(1, (ob.idx or self.idx) - 1)]
        if L == nil then
            log("%s : obstacle : plus de rang après, fin du plan", self:name())
            self.obs = nil
            self.idx = #self.wps + 1
            self:setState("fin")
            return
        end
        if self:catalogDetour(L) then
            return
        end
        self:startJoin(math.min(L + 1, #self.wps), self.obstacleZones, "contournement de l'obstacle")
        return
    end
    -- sur un rang : reprise après l'obstacle
    local o = ob.o
    local j, k = self:rowJoinAfter(o, math.max(2, ob.idx or self.idx), 0)
    if j == nil then
        local L = self.an.nextLower[math.max(1, k - 1)]
        j = L ~= nil and math.min(L + 1, #self.wps) or nil
        log("%s : obstacle près du bout du rang : on passe au rang suivant", self:name())
    else
        local a = self.wps[ob.idx - 1] or self.wps[ob.idx]
        log("%s : obstacle sur le rang : reprise au point %d, environ %.0f m de rang laissés autour de l'obstacle", self:name(), j - 1,
            sqrt((self.wps[j - 1].x - a.x) ^ 2 + (self.wps[j - 1].z - a.z) ^ 2))
    end
    self:startJoin(j, self.obstacleZones, "contournement de l'obstacle")
end

-- premier morceau du rang (à partir du morceau k) dont le début est à r + JUMP_MARGIN + extra m après l'obstacle o ;
-- renvoie l'index à rejoindre (ou nil) et le morceau où la recherche s'est arrêtée
function T:rowJoinAfter(o, k, extra)
    while k <= #self.wps and self.an.down[k - 1] do
        local w = self.wps[k]
        local dx, dz = F.moveDir(self.wps, k)
        local along = (w.x - o.x) * dx + (w.z - o.z) * dz
        if along >= (o.r or 1) + T.JUMP_MARGIN + extra and self.an.down[k] then
            return k + 1, k
        end
        k = k + 1
    end
    return nil, k
end

-- (23/11, 1.2.5.0) récolte : culture debout lue sur la carte au moment du demi-tour (au calcul du plan, c'était la
-- zone déjà récoltée prévue) ; une lecture par case de 1 m, gardée le temps d'un calcul. Autres outils : rien (nil)
function T:liveFree()
    local kind = self.opts.profile ~= nil and self.opts.profile.kind or (self.geo.profile ~= nil and self.geo.profile.kind) or nil
    if kind ~= "recolte" or PathFinderModule == nil or PathFinderModule.getMapCropAt == nil then
        return nil
    end
    local memo = {}
    return function(x, z)
        local key = math.floor(x) * 100003 + math.floor(z)
        local v = memo[key]
        if v == nil then
            local ok, crop = pcall(PathFinderModule.getMapCropAt, x, z)
            v = not (ok and type(crop) == "number" and crop ~= 0)
            memo[key] = v
        end
        return v
    end
end

-- [FP Vigne-entree-place] place libre (m) derrière le début de rang w, sens du rang (dx, dz) : premier obstacle ou point
-- hors du sol permis, par pas de ENTRY_ROOM_STEP, ENTRY_ROOM_MAX au plus
T.ENTRY_ROOM_MARGIN = 1.0 -- m gardés avant l'obstacle
T.ENTRY_ROOM_STEP = 0.5
T.ENTRY_ROOM_MAX = 15
function T:vineEntryRoom(w, dx, dz, obstacleAt)
    if w == nil or dx == nil then
        return nil
    end
    local half = math.max(0.8, (self.vehicle ~= nil and self.vehicle.size ~= nil and tonumber(self.vehicle.size.width) or 1.6) / 2)
    local s = T.ENTRY_ROOM_STEP
    while s <= T.ENTRY_ROOM_MAX do
        local x, z = w.x - dx * s, w.z - dz * s
        if not self.io:pointAllowed(x, z) then
            return s - T.ENTRY_ROOM_STEP
        end
        if obstacleAt ~= nil then
            local ok, hit = pcall(obstacleAt, x, z, half)
            if ok and hit ~= nil and hit ~= false then
                return s - T.ENTRY_ROOM_STEP
            end
        end
        s = s + T.ENTRY_ROOM_STEP
    end
    return T.ENTRY_ROOM_MAX
end

-- manœuvre recalculée (catalogue) de la pose actuelle au début du rang L, l'obstacle en îlot ; true si retenue
-- [FP-DEBUT Vigne-demi-tour-etale]
function T.vineClock()
    if getTimeSec ~= nil then
        return getTimeSec()
    end
    return os.clock()
end

-- image suivante d'un demi-tour de vigne en cours de calcul : tracteur arrêté ; fini sans demi-tour = chemin
function T:vineCalcStep()
    local vc = self.vineCalc
    local done = self:catalogDetour(vc.L)
    if self.vineCalc ~= nil then
        return
    end
    if not done then
        self:startJoin(math.min(vc.L + 1, #self.wps), self.obstacleZones, "après le demi-tour de vigne impossible")
    end
end
-- [FP-FIN Vigne-demi-tour-etale]

function T:catalogDetour(L)
    local M, O = FPManeuver, FPPlanOrder
    local g = self.geo
    local field = self.plan ~= nil and self.plan.boundary or nil
    if M == nil or M.best == nil or O == nil or O.candidatePoints == nil or field == nil or g.profile == nil then
        return false
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz, ux, uz = self.io:toolPose()
    if g.trailed and abs(F.angle(hx, hz, ux, uz)) > T.ALIGN_MAX then
        log("%s : outil en biais (%.0f°) : pas de manœuvre recalculée", self:name(), math.deg(F.angle(hx, hz, ux, uz)))
        return false
    end
    local p = g.profile
    local w = self.wps[L]
    local vine = self.opts ~= nil and self.opts.vineRows ~= nil
    local sideX, sideEntry = nil, nil
    if vine and p.vineSide ~= nil and FPPlanVines ~= nil and FPPlanVines.SIDE_REACH ~= nil then
        sideX = p.vineSide == "left" and FPPlanVines.SIDE_REACH or -FPPlanVines.SIDE_REACH
        local fm, bm = tonumber(p.frontMarker), tonumber(p.backMarker)
        if fm ~= nil and bm ~= nil and bm > 0 and fm > bm then
            sideEntry = (fm + bm) / 2 + FPPlanVines.ROW_END_CLEAR + FPPlanVines.LOWER_BEFORE + fm - bm
        end
    end
    -- [FP Vigne-demi-tour-plan] vigne, demi-tour sur place : le demi-tour rangé dans le plan (valide à son calcul) est
    -- suivi tel quel, sans recalcul (le capteur avant veille toujours) ; recalcul seulement s'il était invalide
    if vine then
        local mk = nil
        local inv = self.obs ~= nil and self.obs.live and self.obs.invalid or nil
        for i = inv ~= nil and inv.b0 or 1, inv ~= nil and inv.b1 or 0 do
            if self.wps[i] ~= nil and self.wps[i].liveTurn then
                mk = self.wps[i]
                break
            end
        end
        if mk ~= nil and FieldWorkTask.VINE_PLAN_TURN and not (mk.previewValid and type(mk.preview) == "table" and #mk.preview >= 2) then
            log("%s : vigne : demi-tour du plan pas suivi (valide au calcul %s, %d point(s) d'aperçu) : recalcul", self:name(),
                tostring(mk.previewValid == true), type(mk.preview) == "table" and #mk.preview or 0)
        end
        -- (05/12 11h15, vigne 249 : demi-tours rangés partis loin au bout, à travers le chemin) en vigne comme en champ, le
        -- demi-tour est toujours calculé sur place au bout de la ligne, d'après la vraie pose : jamais repris du plan
        if mk ~= nil and FieldWorkTask.VINE_PLAN_TURN and mk.previewValid and type(mk.preview) == "table" and #mk.preview >= 2 then
            log("%s : vigne : demi-tour du plan suivi sans recalcul (%d points, valide au calcul du plan)", self:name(), #mk.preview)
            -- [FP Vigne-demi-tour-trace] écart entre la vraie pose et le départ du demi-tour du plan
            local q1 = mk.preview[1]
            log("%s : vigne : outil en (%.1f, %.1f) cap %.0f°, départ du demi-tour du plan (%.1f, %.1f), écart %.2f m, fin (%.1f, %.1f), début du rang (%.1f, %.1f)",
                self:name(), ox, oz, math.deg(math.atan2(hz, hx)), q1.x, q1.z, sqrt((ox - q1.x) ^ 2 + (oz - q1.z) ^ 2),
                mk.preview[#mk.preview].x, mk.preview[#mk.preview].z, self.wps[L].x, self.wps[L].z)
            if self:queueDetourPoints(L, mk.preview, mk.maneuver or "demi-tour du plan", sideX) then
                return true
            end
        end
    end
    local dx, dz = F.moveDir(self.wps, L)
    -- [FP-DEBUT Vigne-demi-tour-large]
    -- (05/12 12h08, dessin : le demi-tour serré tout contre le bout des rangs (rouge) ne va pas ; sortir droit
    -- du rang (vert), tourner large en U (bleu), rentrer droit (vert)) vigne, outil traîné : rayon = la moitié de
    -- l'écart entre le couloir fini et le suivant (U complet), jamais sous le rayon de braquage
    local vRad = self:vineTurnRadius(p)
    if vine and g.trailed and vRad ~= nil then
        local lat = math.abs((w.x - ox) * -dz + (w.z - oz) * dx)
        if lat / 2 > vRad and self.vineSmallTurn ~= L then
            vRad = lat / 2
        end
        if self.vineCalc == nil or self.vineCalc.L ~= L then
            log("%s : vigne : demi-tour en U, écart des couloirs %.1f m, rayon %.1f m", self:name(), lat, vRad)
        end
    end
    -- [FP-FIN Vigne-demi-tour-large]
    local ctx = {
        from = { x = ox, z = oz, dir = { x = hx, z = hz } },
        to = { x = w.x, z = w.z, dir = { x = dx, z = dz } },
        turnRadius = vRad, width = p.width, frontMarker = p.frontMarker, backMarker = p.backMarker, hitch = p.hitch,
        canReverse = p.canReverse ~= false, field = field, islands = self:islandsWithObstacles(), outside = self.opts.outside,
        offsetX = p.offsetX,
        -- (23/11, 1.2.5.0) poteaux et arbres près du bord, comme au calcul du plan
        obstacleAt = FPPlanBorder ~= nil and ((self.opts.vineRows ~= nil and FPPlanBorder.vineProbe(FPPlanBorder.obstacleAt)) or FPPlanBorder.obstacleAt) or nil, -- (01/12) vigne : sans les pieds de vigne
        obstacleCache = self.obstacleCache,
        -- (03/12) vigne : sonde des obstacles à 0,25 m de marge ; prétailleuse : brosses comptées et entrée dans le rang
        -- en finissant le virage, comme au calcul du plan (FPPlanOrder.sideEntryAdvance)
        obstHalf = vine and FPManeuverCheck ~= nil and FPManeuverCheck.OBST_HALF_VINE or nil,
        sideToolX = sideX,
        sideEntry = sideEntry,
        vineRows = self.opts.vineRows, -- (03/12) jamais de recul dans un couloir de vigne
        free = self:liveFree(),
        -- [FP-DEBUT arracheuse-demi-tours] arracheuse : entrée en avant dans le rang (FPManeuver, FPManeuverCheck)
        rootTurn = (self.opts.vineRows == nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
            and ADFieldWorkMode.isRootHarvester(self.vehicle, false)) or nil,
        -- [FP-FIN arracheuse-demi-tours]
        liveTurn = true, -- [FP arracheuse-demi-tour-loin] demi-tour calculé au bout de la ligne (pas au plan)
    }
    -- (01/12) vigne : arrivée alignée dans le rang (ligne droite avant le premier piquet)
    local entryMins = self.opts.vineRows ~= nil and FPPlanVines ~= nil and M.bestAligned ~= nil and FPPlanVines.ENTRY_ALIGN or nil
    -- [FP Vigne-entree-place] (4/12 22h08 : « si ya 8 m jusqu'au muret profite de 7 m de place, pas de 4 m ») ligne
    -- droite avant le rang : toute la place libre derrière le début du rang (jusqu'au premier obstacle ou au bord permis)
    -- moins ENTRY_ROOM_MARGIN, essayée d'abord ; sinon les longueurs habituelles
    if entryMins ~= nil then
        local room = self:vineEntryRoom(w, dx, dz, ctx.obstacleAt)
        local want = room ~= nil and math.floor(room - T.ENTRY_ROOM_MARGIN) or nil
        if want ~= nil and want > (entryMins[1] or 0) then
            local list = { want }
            for _, e in ipairs(entryMins) do
                list[#list + 1] = e
            end
            entryMins = list
        end
        if self.vineCalc == nil or self.vineCalc.L ~= L then
            log("%s : vigne : place libre avant le rang %.1f m : ligne droite essayée %s m", self:name(), room or -1, table.concat(entryMins, ", "))
        end
    end
    local ok, cand, why
    -- [FP-DEBUT Vigne-demi-tour-etale]
    -- (05/12, vérification 1.6.4.4) vigne : demi-tour calculé sur place étalé sur plusieurs images (pas de coroutine en
    -- jeu) : calcul rejoué à chaque image (FPPlan.rp, budget FPPlan.REPLAY_BUDGET_MS), recherche en étoile reprise où
    -- elle s'était arrêtée, gardée par la tâche (starCache) ; tracteur arrêté au bout du rang pendant le calcul
    local vc = nil
    if vine and FPPlan ~= nil and FPPlan.PAUSE ~= nil then
        vc = self.vineCalc
        if vc == nil or vc.L ~= L then
            vc = { L = L, rp = { level = { seq = 0, memo = {} }, fresh = 0 }, starCache = {}, frames = 0 }
            self.vineCalc = vc
        end
        ctx.starCache = vc.starCache
        local rp = vc.rp
        rp.level.seq, rp.fresh = 0, 0
        rp.clock = T.vineClock
        rp.t0 = T.vineClock()
        rp.budget = FPPlan.REPLAY_BUDGET_MS or 10
        FPPlan.rp = rp
    end
    -- [FP-FIN Vigne-demi-tour-etale]
    if entryMins ~= nil then
        ok, cand, why = pcall(M.bestAligned, ctx, entryMins)
        if ok and cand ~= nil and cand.valid ~= false then
            log("%s : vigne : manœuvre %s, %.1f m droits dans l'axe du rang avant son début", self:name(), tostring(cand.kind), cand.entryMin or 0)
        end
    else
        ok, cand, why = pcall(M.best, ctx)
    end
    -- [FP-DEBUT Vigne-demi-tour-etale]
    if vc ~= nil then
        FPPlan.rp = nil
        vc.frames = vc.frames + 1
        if not ok and cand == FPPlan.PAUSE then
            return true -- calcul repris à l'image suivante (FieldWorkTask:update -> T:vineCalcStep)
        end
        self.vineCalc = nil
        if ADTraces ~= nil and ADTraces.add ~= nil then
            ADTraces.add(string.format("[AD-DemiTourVigne] %s : demi-tour calculé sur place en %d image(s)", self:name(), vc.frames))
        end
    end
    -- [FP-FIN Vigne-demi-tour-etale]
    -- [FP Vigne-demi-tour-large] U large impossible (muret proche, couloirs écartés) : nouvel essai au rayon serré
    if (not ok or cand == nil or cand.valid == false) and vine and g.trailed and self.vineSmallTurn ~= L
        and (tonumber(ctx.turnRadius) or 0) > (self:vineTurnRadius(p) or 0) + 0.01 then
        self.vineSmallTurn = L
        log("%s : vigne : demi-tour en U de %.1f m impossible : nouvel essai au rayon de braquage %.1f m", self:name(), ctx.turnRadius, self:vineTurnRadius(p) or -1)
        return self:catalogDetour(L)
    end
    if not ok or cand == nil or cand.valid == false then
        log("%s : manœuvre recalculée impossible (%s)", self:name(), tostring(ok and (why or (cand and cand.reason)) or cand))
        -- [FP Vigne-demi-tour-trace] données du recalcul refusé
        log("%s : recalcul refusé : outil (%.1f, %.1f) cap %.0f°, tracteur (%.1f, %.1f), vers (%.1f, %.1f) cap %.0f°, rayon %.1f m, %d îlot(s) dont %d obstacle(s) vu(s), vigne %s",
            self:name(), ox, oz, math.deg(math.atan2(hz, hx)), px, pz, w.x, w.z, math.deg(math.atan2(dz, dx)), tonumber(ctx.turnRadius) or -1,
            #ctx.islands, #self.obstacleZones, tostring(vine))
        for _, z in ipairs(self.obstacleZones) do
            log("%s : recalcul refusé : obstacle vu en (%.1f, %.1f), îlot de %.1f m", self:name(), z.x, z.z, 2 * (z.radius or 0))
        end
        return false
    end
    local okP, pts = pcall(O.candidatePoints, {}, ctx, cand)
    if not okP or type(pts) ~= "table" or #pts < 2 then
        return false
    end
    if vine then
        pts = self:vineEntryOnAxis(pts, w, dx, dz, cand.entryMin)
    end
    -- [FP-DEBUT arracheuse-demi-tours] entrée en avant : manœuvre coupée quand l'arracheur arrive au début du rang ;
    -- la suite du rang est conduite outil baissé (baisse au point L), l'alignement se finit en roulant
    if ctx.rootTurn and cand.entryAdvance ~= nil then
        local cut = nil
        for i = #pts, 2, -1 do
            if pts[i].reverse == true then
                break
            end
            if (pts[i].x - w.x) * dx + (pts[i].z - w.z) * dz >= -0.5 then
                cut = i
            end
        end
        if cut ~= nil and cut < #pts then
            local kept = {}
            for i = 1, cut do
                kept[i] = pts[i]
            end
            log("%s : arracheuse : %s, entrée en avant, arracheur baissé au début du rang (%d points gardés sur %d, passe avancée de %.1f m au calcul)",
                self:name(), tostring(cand.kind), cut, #pts, cand.entryAdvance)
            pts = kept
        end
    end
    -- [FP-FIN arracheuse-demi-tours]
    return self:queueDetourPoints(L, pts, cand.kind, sideX)
end

-- [FP-DEBUT Vigne-entree-sur-l-axe]
-- vigne : la fin du demi-tour finit exactement sur l'axe du couloir suivant (ligne de départ), droite et parallèle,
-- sur la longueur de la ligne droite d'entrée (au moins T.VINE_AXIS_ENTRY) ; raccord de T.VINE_AXIS_BLEND m
T.VINE_AXIS_ENTRY = 4
T.VINE_AXIS_BLEND = 2
T.VINE_AXIS_MAX_SIDE = 2.5 -- m : au-delà, fin du demi-tour laissée telle quelle
function T:vineEntryOnAxis(pts, w, dx, dz, entryMin)
    local E = math.max(T.VINE_AXIS_ENTRY, tonumber(entryMin) or 0)
    local function along(q)
        return ((q.tx or q.x) - w.x) * dx + ((q.tz or q.z) - w.z) * dz
    end
    local function side(q)
        return ((q.tx or q.x) - w.x) * -dz + ((q.tz or q.z) - w.z) * dx
    end
    local last = pts[#pts]
    if last.reverse == true or math.abs(side(last)) > T.VINE_AXIS_MAX_SIDE then
        return pts
    end
    local k = nil
    for i = #pts, 1, -1 do
        if pts[i].reverse == true or along(pts[i]) <= -(E + T.VINE_AXIS_BLEND) then
            k = i
            break
        end
    end
    if k == nil or math.abs(side(pts[k])) > T.VINE_AXIS_MAX_SIDE then
        return pts
    end
    local before = side(last)
    -- outil traîné : sur la droite finale il suit l'axe à la distance tracteur-outil de la fin du demi-tour
    local back = 0
    if last.tx ~= nil then
        back = math.sqrt((last.tx - last.x) ^ 2 + (last.tz - last.z) ^ 2)
    end
    local out = {}
    for i = 1, k do
        out[i] = pts[i]
    end
    local function put(tx, tz, ox, oz)
        local q = {}
        for key, v in pairs(last) do
            q[key] = v
        end
        q.tx, q.tz, q.x, q.z = tx, tz, ox, oz
        q.reverse = false
        out[#out + 1] = q
    end
    -- raccord pts[k] -> axe à -E, échantillonné tous les 1 m
    local pk = pts[k]
    local ax0, az0 = w.x - dx * E, w.z - dz * E
    local otx, otz = ax0 - dx * back, az0 - dz * back
    local span = math.sqrt(((pk.tx or pk.x) - ax0) ^ 2 + ((pk.tz or pk.z) - az0) ^ 2)
    local n = math.max(1, math.ceil(span))
    for j = 1, n - 1 do
        local f = j / n
        put((pk.tx or pk.x) + (ax0 - (pk.tx or pk.x)) * f, (pk.tz or pk.z) + (az0 - (pk.tz or pk.z)) * f,
            pk.x + (otx - pk.x) * f, pk.z + (otz - pk.z) * f)
    end
    for sAx = -E, 0.001, 1 do
        local ax, az = w.x + dx * sAx, w.z + dz * sAx
        put(ax, az, ax - dx * back, az - dz * back)
    end
    log("%s : vigne : fin du demi-tour posée sur l'axe du couloir (%.1f m droits, écart corrigé %.2f m)", self:name(), E, before)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTourVigne] %s : entrée sur l'axe du couloir, %.1f m droits, écart corrigé %.2f m", self:name(), E, before))
    end
    return out
end
-- [FP-FIN Vigne-entree-sur-l-axe]

-- tronçons d'une manœuvre (points outil x, z ; tracteur tx, tz ; reverse) jusqu'au début du rang L ; true si retenue
function T:queueDetourPoints(L, pts, kind, sideX)
    local g = self.geo
    local w = self.wps[L]
    local cand = { kind = kind }
    -- jamais hors du champ (et de sa bordure permise)
    if self.io.onField ~= nil then
        -- outil de côté (prétailleuse) : ses brosses longent le rang, le rang ne compte que pour le tracteur
        local io = self.io
        local sideRows = sideX ~= nil and io.opts ~= nil and io.opts.vineRows or nil
        local function toolOnField(x, z)
            if sideRows == nil then
                return io:onField(x, z)
            end
            io.opts.vineRows = nil
            local okF, r = pcall(io.onField, io, x, z)
            io.opts.vineRows = sideRows
            return okF and r
        end
        for i, q in ipairs(pts) do
            if not toolOnField(q.x, q.z) or (q.tx ~= nil and not io:onField(q.tx, q.tz)) then
                log("%s : manœuvre recalculée %s refusée : point %d hors du champ ou sur un rang (%.1f, %.1f)", self:name(),
                    tostring(cand.kind), i, q.tx or q.x, q.tz or q.z)
                return false
            end
        end
    end
    -- tronçons : un par sens de marche
    local legs, cur, curRev = {}, nil, nil
    local function flush()
        if cur ~= nil and #cur >= 2 then
            local mode = (curRev and g.trailed) and "tool" or "tractor"
            local list = {}
            for _, q in ipairs(cur) do
                if mode == "tool" then
                    list[#list + 1] = { x = q.x, z = q.z }
                else
                    list[#list + 1] = { x = q.tx or q.x, z = q.tz or q.z }
                end
            end
            legs[#legs + 1] = self:virtualLeg(list, curRev, mode, "détour", curRev and F.REVERSE_SPEED or F.TURN_SPEED, true)
            legs[#legs].catalog = true -- (23/11, 1.2.5.0) suivi comme une manœuvre du plan (FieldWorkTask:driveLeg)
        end
    end
    for i, q in ipairs(pts) do
        -- sens du morceau qui mène au point (le premier point prend celui du deuxième) ; (17/11, champ 7) l'ancien
        -- « i > 1 and ... or ... » mettait toute la manœuvre en recul dès que le 1er morceau reculait
        local rev
        if i == 1 then
            rev = pts[2] ~= nil and pts[2].reverse == true
        else
            rev = q.reverse == true
        end
        if cur == nil or rev ~= curRev then
            local last = cur ~= nil and cur[#cur] or nil
            flush()
            cur, curRev = {}, rev
            if last ~= nil then
                cur[1] = last
            end
        end
        cur[#cur + 1] = q
    end
    flush()
    if #legs == 0 then
        return false
    end
    if not legs[#legs].reverse then
        legs[#legs].cusp = false
    end
    for _, leg in ipairs(legs) do
        leg.detourL = L -- [FP manoeuvre-recul-de-travers] début du rang visé, pour un recalcul en cours de manœuvre
        self:queueLeg(leg)
    end
    self.joinIdx = math.min(L + 1, #self.wps)
    self.idx = self.joinIdx
    -- (18/11) rang déjà baissé au point L (baisse du plan dans la manœuvre remplacée) : baisse forcée au point L,
    -- sinon le rang serait fait outil levé
    self.forceLower = (self.an.down[L] and not self.an.lowerAt[L]) and L or nil
    if self.obs ~= nil and self.obs.live then
        log("%s : demi-tour sur place : %s, %d tronçon(s), vers le rang %s", self:name(), tostring(cand.kind), #legs, tostring(w.row))
    else
        log("%s : manœuvre recalculée avec l'obstacle en îlot : %s, %d tronçon(s), vers le rang %s", self:name(), tostring(cand.kind), #legs, tostring(w.row))
    end
    self.obs = nil
    self:setState("manoeuvre")
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (01/12, vigne 249 : tracteur en travers devant les pieds de vigne, ou pas aligné après les redressements, il restait
-- bloqué) vigne : il ne peut pas entrer aligné dans le rang L : il se repositionne. Manœuvre recalculée depuis où il
-- est (FPManeuver.bestAligned : ligne droite dans l'axe avant le premier piquet, aucun point sur un rang ni hors du
-- champ), sinon recul de dégagement puis nouvel essai, sinon chemin au plus près vers la ligne d'approche du rang.
-- Au plus VINE_REPOS_MAX fois par rang, ensuite arrêt (jamais d'entrée de travers).
-- ------------------------------------------------------------------------------------------------------------
T.VINE_REPOS_MAX = 3
T.VINE_REPOS_STILL = 1.0 -- m : moins depuis le repositionnement précédent = pas bougé

function T:vineReposition(L, why)
    if L == nil then
        L = self.an.nextLower[math.max(1, self.idx - 1)]
    end
    -- [FP-DEBUT Vigne-repos-en-cours]
    -- (05/12 12h03, 1.6.4.7 : 3 repositionnements en 120 ms, un par image, sans bouger, chacun remplaçant l'avance ou le
    -- recul du précédent, puis « Pas aligné à l'entrée du rang ») repositionnement en cours pour ce rang, pas fini, et
    -- tracteur pas bougé de VINE_REPOS_STILL m : ni relancé ni compté
    local bx, bz = self.io:tractorPose()
    local busy = self.vineReposBusy
    if busy ~= nil and busy.L == L and bx ~= nil and (self.leg ~= nil or #self.queue > 0)
        and (bx - busy.x) ^ 2 + (bz - busy.z) ^ 2 < T.VINE_REPOS_STILL ^ 2 then
        return
    end
    self.vineReposBusy = { L = L, x = bx, z = bz }
    -- [FP-FIN Vigne-repos-en-cours]
    self.vineAlign = nil
    self.vineGateOk = nil
    self.io.vineGateArmed = false
    self.vineRepos = self.vineRepos or {}
    local n = (self.vineRepos[L or 0] or 0) + 1
    self.vineRepos[L or 0] = n
    self.io:hold(0)
    if self.toolCmd == "down" then
        self:toolUp("repositionnement vigne", self.idx)
    end
    self.obs = { o = nil, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = true, tries = 1, backedOff = false, idx = L ~= nil and L + 1 or self.idx }
    if L == nil or n > T.VINE_REPOS_MAX then
        log("%s : vigne : %s, toujours pas aligné après %d repositionnements : arrêt, jamais d'entrée de travers", self:name(), why, T.VINE_REPOS_MAX)
        self:blocked("Pas aligné à l'entrée du rang")
        return
    end
    log("%s : vigne : %s : repositionnement %d vers l'entrée du rang (point %d)", self:name(), why, n, L)
    self.leg = nil
    self.queue = {}
    -- [FP-DEBUT Vigne-repos-recul-d-abord]
    -- (3/12 18h46, 1.5.9.3, vigne 249 rang 3 : 3 repositionnements dans la même seconde sans bouger, la manœuvre
    -- en avant revoyait aussitôt les pieds de vigne) pas bougé depuis le repositionnement précédent de ce rang :
    -- recul d'abord (hors des rangs, T:backoff), pour avoir la place de s'aligner, puis nouvel essai
    local px, pz = self.io:tractorPose()
    local last = self.vineReposAt
    self.vineReposAt = { L = L, x = px, z = pz }
    if last ~= nil and last.L == L and px ~= nil and (px - last.x) ^ 2 + (pz - last.z) ^ 2 < T.VINE_REPOS_STILL ^ 2 then
        log("%s : vigne : pas bougé depuis le repositionnement précédent : il recule d'abord pour avoir la place de s'aligner", self:name())
        if self:backoff() then
            return
        end
    end
    -- [FP-FIN Vigne-repos-recul-d-abord]
    if self:catalogDetour(L) then
        return
    end
    if self:backoff() then
        return
    end
    self:startJoin(math.min(L + 1, #self.wps), self.obstacleZones, "repositionnement vigne")
end

-- aucun chemin : recul de dégagement, puis nouvel essai ; sinon reste sur place
function T:onNoPath(p)
    local ob = self.obs
    local short = self:shortApproach() -- (17/11) outil traîné : jamais 4 m (zigzag), voir FieldWorkTaskApproach.lua
    if p ~= nil and p.back ~= nil and p.back > short + 0.5 and p.j ~= nil then
        -- pas la place de s'aligner sur la ligne d'approche entière (bord du champ) : ligne courte, l'outil finit
        -- de s'aligner au début du rang
        log("%s : nouvel essai avec une ligne d'approche de %.0f m", self:name(), short)
        self:startJoin(p.j, p.zones, p.why, short)
        return
    end
    if ob == nil then
        -- départ ou reprise sans obstacle connu : on attend et on réessaie
        self.obs = { o = nil, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = false, tries = T.MAX_TRIES, backedOff = true, idx = self.idx,
            blockedSince = self.io:now() }
        self:blocked("aucun chemin vers le point de départ")
        return
    end
    -- obstacle au départ du rang visé (sur sa ligne d'approche) : rang repris plus loin, après l'obstacle
    if ob.o ~= nil and not ob.skipped and p ~= nil and p.j ~= nil and self.an.down[p.j - 1] then
        ob.skipped = true
        local j = self:rowJoinAfter(ob.o, p.j, FieldWorkTask.APPROACH_SHORT + self.geo.behind)
        if j ~= nil and j > p.j then
            log("%s : rang repris au point %d, après l'obstacle (environ %.0f m laissés)", self:name(), j - 1,
                sqrt((self.wps[j - 1].x - self.wps[p.j - 1].x) ^ 2 + (self.wps[j - 1].z - self.wps[p.j - 1].z) ^ 2))
            self:startJoin(j, p.zones, "contournement de l'obstacle")
            return
        end
    end
    if not ob.backedOff and ob.tries < T.MAX_TRIES then
        ob.backedOff = true
        if self:backoff() then
            return
        end
    end
    if ob.o == nil and ob.invalid == nil and not ob.guard then
        self:blocked("aucun chemin vers le point de départ")
    else
        self:blocked(ob.inTurn and "Obstacle au demi-tour" or "Obstacle sur le rang")
    end
end

-- recul en ligne droite derrière l'attelage (sur le champ, hors culture), puis nouvel essai
function T:backoff()
    local g = self.geo
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz, ux, uz = self.io:toolPose()
    local rear = (g.toolLen or 2) / 2
    local len = 0
    while len + T.BACKOFF_STEP <= T.BACKOFF do
        local d = len + T.BACKOFF_STEP
        local rx, rz = ox - ux * (d + rear), oz - uz * (d + rear)
        if not self.io:pointAllowed(rx, rz) then
            break
        end
        len = d
    end
    -- (01/12, vigne 249 : 8 m de recul à chaque nouvel essai, tracteur parti à reculons dans les bois) reculs de
    -- dégagement : BACKOFF m au plus en tout depuis le dernier travail ou le dernier obstacle vu (tout champ)
    local left = T.BACKOFF - (self.backoffTotal or 0)
    if len > left then
        len = math.floor(left)
    end
    if len < T.BACKOFF_MIN then
        log("%s : pas de place pour reculer%s", self:name(), left < T.BACKOFF_MIN and string.format(" (déjà %.0f m reculés depuis le dernier travail)", self.backoffTotal or 0) or "")
        return false
    end
    -- [FP-DEBUT Vigne-pas-de-recul-dans-le-rang 1.5.8.7]
    -- (2/12 22h22, 1.5.8.6, vigne 249 fin du rang 13 : demi-tour impossible, recul de 8 m sur son tracé = dans le rang
    -- qu'il vient de faire, sans rien gagner, puis « Obstacle au demi-tour ») vigne : pas de recul qui finit dans un
    -- couloir entre deux rangs
    local vr = self.opts ~= nil and self.opts.vineRows or nil
    if vr ~= nil and FPPlanVines ~= nil and FPPlanVines.inLane ~= nil then
        local ok, inside = pcall(FPPlanVines.inLane, vr, px - hx * len, pz - hz * len, hx, hz)
        if ok and inside then
            log("%s : vigne : pas de recul de dégagement : il finirait dans le rang", self:name())
            return false
        end
    end
    -- [FP-FIN Vigne-pas-de-recul-dans-le-rang 1.5.8.7]
    self.backoffTotal = (self.backoffTotal or 0) + len
    local leg
    if g.trailed then
        leg = self:virtualLeg({ { x = ox, z = oz }, { x = ox - ux * len, z = oz - uz * len } }, true, "tool", "dégagement", F.REVERSE_SPEED_TRAILED, true)
    else
        leg = self:virtualLeg({ { x = px, z = pz }, { x = px - hx * len, z = pz - hz * len } }, true, "tractor", "dégagement", F.REVERSE_SPEED, true)
    end
    leg.after = "retry"
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = nil
    log("%s : recul de %.0f m sur son tracé pour se dégager", self:name(), len)
    self:setState("recul")
    return true
end

-- [FP-DEBUT Degagement-braque 1.6.5.5]
-- (5/12 13h11-13h12, 1.6.5.2, vigne 249 ligne 8, point 236 : recul de dégagement droit dans l'axe de l'outil, droit
-- dans le muret (798.8, 305.4), deux fois, puis « Obstacle au demi-tour ». Le dégagement doit se réorienter
-- vers où il n'y a aucun obstacle, pas reculer droit puis s'arrêter devant.) Outil traîné : reculs droit, braqués à
-- gauche et à droite (attelage <= 30°, à fond et à moitié) essayés ; chacun suivi par le bout de l'outil, mètre par
-- mètre : sol permis, loin des obstacles mémorisés, et capteur arrière lancé sur la même courbe (5 m). Le plus long
-- libre est pris (à longueur égale le moins braqué) ; moins de BACKOFF_MIN partout = « pas de place pour reculer ».

-- longueur libre d'un recul de l'outil sur un arc de courbure c (c > 0 : vers la gauche du sens de marche arrière)
function T:backoffArcFree(c, maxLen)
    local g = self.geo
    local ox, oz, ux, uz = self.io:toolPose()
    local rear = (g.toolLen or 2) / 2
    local px, pz, dx, dz = ox, oz, -ux, -uz
    local pts = { { x = px, z = pz } }
    local len, why = 0, nil
    while len + T.BACKOFF_STEP <= maxLen do
        local a = c * T.BACKOFF_STEP
        local ca, sa = math.cos(a), math.sin(a)
        local nx, nz = px + dx * T.BACKOFF_STEP, pz + dz * T.BACKOFF_STEP
        local ndx, ndz = dx * ca + dz * sa, dz * ca - dx * sa
        local rx, rz = nx + ndx * rear, nz + ndz * rear
        if not self.io:pointAllowed(rx, rz) then
            why = "hors du sol permis"
            break
        end
        local hit = nil
        for _, zo in ipairs(self.obstacleZones or {}) do
            if sqrt((zo.x - rx) ^ 2 + (zo.z - rz) ^ 2) < (zo.radius or 1) + T.BACKOFF_ZONE_CLEAR then
                hit = zo
                break
            end
        end
        if hit ~= nil then
            why = string.format("obstacle mémorisé en (%.1f, %.1f)", hit.x, hit.z)
            break
        end
        px, pz, dx, dz = nx, nz, ndx, ndz
        pts[#pts + 1] = { x = px, z = pz }
        len = len + T.BACKOFF_STEP
    end
    -- capteur arrière sur la même courbe, depuis le bout de l'outil
    local io = self.io
    if io.levelRay ~= nil then
        if io.rayCache ~= nil then io.rayCache.AR = nil end
        local okR, dR = pcall(io.levelRay, io, ox - ux * rear, oz - uz * rear, -ux, -uz, io:tractorHalf(), "AR", c)
        if io.rayCache ~= nil then io.rayCache.AR = nil end
        if okR and dR ~= nil then
            local cap = math.max(0, math.floor((dR - T.BACKOFF_CLEAR) / T.BACKOFF_STEP) * T.BACKOFF_STEP)
            if len > cap then
                len = cap
                why = string.format("objet vu à %.1f m (capteur)", dR)
                while #pts > len / T.BACKOFF_STEP + 1 do
                    pts[#pts] = nil
                end
            end
        end
    end
    return len, pts, why
end

local baseBackoffArc = T.backoff
function T:backoff()
    local g = self.geo
    if not g.trailed then
        return baseBackoffArc(self)
    end
    local left = T.BACKOFF - (self.backoffTotal or 0)
    local maxLen = math.min(T.BACKOFF, math.floor(left))
    if maxLen < T.BACKOFF_MIN then
        log("%s : pas de place pour reculer (déjà %.0f m reculés depuis le dernier travail)", self:name(), self.backoffTotal or 0)
        return false
    end
    local k = math.tan(T.BACKOFF_ARC_ANGLE) / math.max(g.L or 3, 1)
    local best, bestC, bestPts = -1, 0, nil
    local parts = {}
    for _, c in ipairs({ 0, k, -k, k / 2, -k / 2 }) do
        local len, pts, why = self:backoffArcFree(c, maxLen)
        parts[#parts + 1] = string.format("%s %.0f m%s", c == 0 and "droit" or string.format("%s %.0f°", c > 0 and "gauche" or "droite",
            math.deg(math.atan(math.abs(c) * math.max(g.L or 3, 1)))), len, why ~= nil and (" (" .. why .. ")") or "")
        if len > best then
            best, bestC, bestPts = len, c, pts
        end
    end
    log("%s : dégagement : %s", self:name(), table.concat(parts, ", "))
    if best < T.BACKOFF_MIN then
        log("%s : pas de place pour reculer (aucun sens libre sur %.0f m)", self:name(), T.BACKOFF_MIN)
        return false
    end
    -- vigne : pas de recul qui finit dans un couloir entre deux rangs (règle Vigne-pas-de-recul-dans-le-rang 1.5.8.7)
    local vr = self.opts ~= nil and self.opts.vineRows or nil
    local last = bestPts[#bestPts]
    local prev = bestPts[#bestPts - 1] or bestPts[1]
    if vr ~= nil and FPPlanVines ~= nil and FPPlanVines.inLane ~= nil and last ~= nil then
        local ex, ez = prev.x - last.x, prev.z - last.z
        local n = sqrt(ex * ex + ez * ez)
        if n > 1e-6 then
            local ok, inside = pcall(FPPlanVines.inLane, vr, last.x, last.z, ex / n, ez / n)
            if ok and inside then
                log("%s : vigne : pas de recul de dégagement : il finirait dans le rang", self:name())
                return false
            end
        end
    end
    self.backoffTotal = (self.backoffTotal or 0) + best
    local leg = self:virtualLeg(bestPts, true, "tool", "dégagement", F.REVERSE_SPEED_TRAILED, true)
    leg.after = "retry"
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = nil
    log("%s : recul de %.0f m %s pour se dégager", self:name(), best, bestC == 0 and "droit" or (bestC > 0 and "braqué à gauche" or "braqué à droite"))
    self:setState("recul")
    return true
end
-- [FP-FIN Degagement-braque 1.6.5.5]

-- (21/11, Lexion champ 56) récolteuse (moissonneuse-batteuse ou ensileuse, jamais un autre outil) dont le calcul de
-- chemin vers le début d'une ligne vient d'échouer : le nouvel essai peut traverser la culture en dernier recours
-- (la barre la coupe, rien n'est écrasé par une benne) ; le premier essai reste strict
function T:joinMayCrossCrop()
    local profile = self.opts ~= nil and self.opts.profile or nil
    return type(profile) == "table" and profile.kind == "recolte" and profile.pickup ~= true and (self.joinFails or 0) >= 1
end

function T:blocked(reason)
    self.joinFails = (self.joinFails or 0) + 1
    local ob = self.obs
    ob.blockedSince = self.io:now()
    self:setState(ob.inTurn and "obstacle_demi_tour" or "bloque")
    log("%s : %s : reste sur place, nouvel essai dans %.0f s", self:name(), reason, T.RETRY / 1000)
    -- rappel en dernier : le mode peut arrêter la tâche depuis ce rappel
    if self.opts.onBlocked ~= nil then
        self.opts.onBlocked(self.vehicle, reason)
    end
end

return T
