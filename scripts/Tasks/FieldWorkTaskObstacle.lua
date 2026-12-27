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
T.BACKOFF_SAME = 5          -- m : obstacle revu à moins de ça du précédent = le même (plafond des reculs gardé)
T.RETRY = 10000             -- ms entre deux essais quand rien ne passe

local sqrt, abs, max = math.sqrt, math.abs, math.max
-- [FP arracheuse-coin-large] remis à 1,5 (16/12, 1.7.1.1, champ 56, coin du 1er tour points 636-655 : coupé à 0 le 13/12
-- avec le demi-tour en équerre, qui ne passe pas par ici ; les coins et détours du catalogue restaient au rayon de la
-- fiche 6,2 m : boucle de 270° roulée roues en butée, 3 m hors du tracé, garde-fou, chemin en boucles)

function T:onObstacle(o)
    if o == nil then
        return
    end
-- [FP-DEBUT arracheuse-angle-recul-place]
    -- objet derrière pendant un recul du nettoyage de l'angle : la suite part d'ici si le recul est assez long
    if self.angleShortBack ~= nil and self:angleShortBack(string.format("objet derrière en (%.1f, %.1f)", o.x or 0, o.z or 0)) then
        if math.abs(self.io:speed()) <= FieldWorkTask.STOPPED_KMH then
            self.obs = nil
            self:endLeg()
        end
        return
    end
-- [FP-FIN arracheuse-angle-recul-place]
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
    if self.cornerClean ~= nil and self:cornerClean(b0, b1) then -- [FP arracheuse-nettoyage-angle]
        return
    end
    if self.innerLong ~= nil and self:innerLong() and self:innerLaunch(b0, b1, true) then -- [FP arracheuse-angle-rentrant-direct]
        return
    end
    if self.liveAngleAt ~= nil and self:liveAngleAt(b0) and self:liveAngleGo(b0, b1) then -- [FP angles-toutes-machines]
        return
    end
    if self:vineBackToStake(b0) then -- [FP Vigne-recul-au-piquet]
        return
    end
    if self:rootFinishRow(b0) then -- [FP arracheuse-fin-rang-ramasseuse]
        return
    end
    if self.rootKTurn ~= nil and self:rootKTurn(b1 + 1) then -- [FP arracheuse-demi-tour-equerre]
        self.obs = nil
        return
    end
    self:invalidRecalc()
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldWorkTaskObstacle = fpp -- [morceau]
fpp.F, fpp.T, fpp.log = F, T, log -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleFinish.lua", g_currentModDirectory)) -- fin de rang et fin d'angle de l'arracheuse -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleCornerClean.lua", g_currentModDirectory)) -- nettoyage des angles -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleInner.lua", g_currentModDirectory)) -- angle rentrant -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleVine.lua", g_currentModDirectory)) -- vigne, recul au piquet et entrée de couloir -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleDetour.lua", g_currentModDirectory)) -- demi-tour du catalogue et nouveau calcul -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleBackoff.lua", g_currentModDirectory)) -- recul devant un obstacle et blocage -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleSquare.lua", g_currentModDirectory)) -- demi-tour simulé et zones interdites -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleRootTurn.lua", g_currentModDirectory)) -- demi-tour de l'arracheuse -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleDriveHand.lua", g_currentModDirectory)) -- conduite pas à pas de la manœuvre -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleRootField.lua", g_currentModDirectory)) -- culture, fourrière et bord pour l'arracheuse -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskObstacleCut.lua", g_currentModDirectory)) -- coupe de l'arracheuse au début du rang -- [morceau]
return T
