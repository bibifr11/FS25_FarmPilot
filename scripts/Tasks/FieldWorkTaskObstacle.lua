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
T.BLOCK_TRIES = 3           -- [FP alerte-vraiment-bloque] essais de suite sans bouger avant le message d'obstacle
T.BLOCK_MOVE = 1            -- [FP alerte-vraiment-bloque] m : en dessous, la machine n'a pas bougé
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
        -- [FP-DEBUT arracheuse-demi-tour-large] demi-tour plus large que le braquage maxi : ROOT_TURN_MARGIN m de plus
        -- (machine longue : manœuvre en proportion, roues jamais en butée, suivi plus juste)
        local r = self:realTurnRadius(p.turnRadius)
        if r ~= nil and T.ROOT_TURN_MARGIN > 0 then
            local wide = r + T.ROOT_TURN_MARGIN
            if self.rootWideLogged ~= wide then
                self.rootWideLogged = wide
                log("%s : arracheuse : demi-tour calculé au rayon %.1f m (braquage %.1f m + %.1f m)", self:name(), wide, r, T.ROOT_TURN_MARGIN)
            end
            return wide
        end
        -- [FP-FIN arracheuse-demi-tour-large]
        return r
    end
    return p.turnRadius
end
T.ROOT_TURN_MARGIN = 1.5 -- [FP arracheuse-demi-tour-large] m ajoutés au rayon des manœuvres du catalogue de l'arracheuse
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

-- [FP-DEBUT arracheuse-fin-rang-ramasseuse]
-- arracheuse (coupe devant, ramasseuse derrière) : le plan finit la ligne à la coupe et pose le repère de fin de
-- ligne. Au repère : si c'est possible (machine sur le champ, Strict compris, pas
-- d'obstacle connu ; roues dans leurs traces du rang), avance tout droit, outil baissé, jusqu'à ce que la ramasseuse (repères arrière) ait passé le bout
-- de la ligne de ROOT_FINISH_OVER ; puis demi-tour dans la fourrière depuis là. Si ce demi-tour n'y a pas la place :
-- recul droit de la même longueur (pose de la fin de ligne) et demi-tour recalculé depuis là (rootturn, endLeg)
T.ROOT_FINISH_MIN = 0.3  -- m : en dessous, rien à finir
T.ROOT_FINISH_MAX = 8    -- m : avance au plus
T.ROOT_FINISH_OVER = 0.3 -- m : ramasseuse au-delà du bout de la ligne
T.ROOT_FINISH_MARGIN = 0.5 -- m : marge devant la machine
function T:rootFinishRow(b0)
    if self.opts == nil or self.opts.vineRows ~= nil or self.geo == nil or self.geo.trailed then
        return false
    end
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local a, b = self.wps[b0 - 2], self.wps[b0 - 1]
    local tool = self.io.mainTool
    if a == nil or b == nil or tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return false
    end
    local okM, _, _, mb = pcall(tool.getAIMarkers, tool)
    if not okM or mb == nil then
        return false
    end
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    local bx, _, bz = getWorldTranslation(mb)
    local need = (b.x - bx) * dx + (b.z - bz) * dz + T.ROOT_FINISH_OVER
    if need < T.ROOT_FINISH_MIN then
        return false
    end
    need = math.min(need, T.ROOT_FINISH_MAX)
    local fm = ox ~= nil and math.max(0, (ox - px) * hx + (oz - pz) * hz) or 0
    local half = T.Y_HALF or 1.6
    local v = self.vehicle
    if v ~= nil and v.size ~= nil then
        half = math.max(half, (tonumber(v.size.width) or 0) / 2)
    end
    local lx, lz = F.left(hx, hz)
    local io = self.io
    local function ok(k)
        local fx, fz = px + hx * (k + fm + T.ROOT_FINISH_MARGIN), pz + hz * (k + fm + T.ROOT_FINISH_MARGIN)
        for _, q in ipairs({ -half, 0, half }) do
            local x, z = fx + lx * q, fz + lz * q
            if io.onField ~= nil and not io:onField(x, z) then
                return false, "hors du champ"
            end
            for _, zn in ipairs(self.obstacleZones or {}) do
                if zn.x ~= nil and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
                    return false, "obstacle"
                end
            end
        end
        -- roues : dans les traces qu'elles ont faites dans le rang (tout droit dans l'axe), pas de contrôle de culture
        return true
    end
    local len, why = 0, nil
    local k = 0.5
    while k <= need + 0.01 do
        local good, w = ok(math.min(k, need))
        if not good then
            why = w
            break
        end
        len = math.min(k, need)
        k = k + 0.5
    end
    if len < T.ROOT_FINISH_MIN then
        log("%s : arracheuse : fin du rang %s pour la ramasseuse (%.1f m) impossible (%s), demi-tour depuis ici", self:name(), tostring(b.row), need,
            tostring(why))
        return false
    end
    -- coupe levée au point de levée : rebaissée pour que la ramasseuse travaille jusqu'au bout (rien à couper devant)
    if self.toolCmd ~= "down" then
        self:toolDown("fin du rang pour la ramasseuse", self.idx)
    end
    local leg = self:virtualLeg({ { x = px, z = pz }, { x = px + dx * len, z = pz + dz * len } }, false, "tractor", "fin du rang", F.TURN_SPEED, true)
    leg.after = "rootfinish"
    leg.finishLen = len
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = nil
    self:setState("manoeuvre")
    log("%s : arracheuse : rang %s fini pour la ramasseuse : avance droite de %.1f m outil baissé (besoin %.1f m%s), puis demi-tour", self:name(),
        tostring(b.row), len, need, why ~= nil and (", arrêt : " .. why) or "")
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTour] %s : arracheuse : fin de rang %s pour la ramasseuse, avance %.1f m / %.1f m", self:name(), tostring(b.row), len, need))
    end
    return true
end

-- coins du 1er tour (passe du bord et bandes) : le plan pose wp.rootFinish sur le point de levée, coupe au bout du
-- champ, suivi du recul de la bande. Au point de levée : outil gardé baissé, à la fin du tronçon avance droite jusqu'à
-- ce que la ramasseuse dépasse l'endroit où était la coupe de ROOT_FINISH_OVER (si possible : io:onField = champ et
-- bordure permise hors Strict, contour seul en Strict ; hors obstacles connus ; sinon avance raccourcie ou rien), puis
-- levée, recul droit de la même longueur jusqu'au repère, puis la suite du plan (recul de la bande)
function T:rootFinishFree(px, pz, hx, hz, need)
    local ox, oz = self.io:toolPose()
    local fm = ox ~= nil and math.max(0, (ox - px) * hx + (oz - pz) * hz) or 0
    local half = T.Y_HALF or 1.6
    local v = self.vehicle
    if v ~= nil and v.size ~= nil then
        half = math.max(half, (tonumber(v.size.width) or 0) / 2)
    end
    local lx, lz = F.left(hx, hz)
    local io = self.io
    local function ok(k)
        local fx, fz = px + hx * (k + fm + T.ROOT_FINISH_MARGIN), pz + hz * (k + fm + T.ROOT_FINISH_MARGIN)
        for _, q in ipairs({ -half, 0, half }) do
            local x, z = fx + lx * q, fz + lz * q
            if io.onField ~= nil and not io:onField(x, z) then
                return false, "hors du champ"
            end
            for _, zn in ipairs(self.obstacleZones or {}) do
                if zn.x ~= nil and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
                    return false, "obstacle"
                end
            end
        end
        return true
    end
    local len, why = 0, nil
    local k = 0.5
    while k <= need + 0.01 do
        local good, w = ok(math.min(k, need))
        if not good then
            why = w
            break
        end
        len = math.min(k, need)
        k = k + 0.5
    end
    return len, why
end

function T:cornerFinishStart(i)
    local w = self.wps[i]
    if w == nil or not w.rootFinish or self.geo == nil or self.geo.trailed or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        return false
    end
    local tool = self.io.mainTool
    if tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return false
    end
    local okM, ml, mr, mb = pcall(tool.getAIMarkers, tool)
    if not okM or ml == nil or mr == nil or mb == nil then
        return false
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local lx, _, lz = getWorldTranslation(ml)
    local rx, _, rz = getWorldTranslation(mr)
    local bx, _, bz = getWorldTranslation(mb)
    local need = ((lx + rx) / 2 - bx) * hx + ((lz + rz) / 2 - bz) * hz + T.ROOT_FINISH_OVER
    if need < T.ROOT_FINISH_MIN then
        return false
    end
    need = math.min(need, T.ROOT_FINISH_MAX)
    self.cornerFin = { i = i, need = need }
    log("%s : arracheuse : coin, point de levée %s : outil gardé baissé, fin pour la ramasseuse (%.1f m) au bout du tronçon", self:name(), tostring(i), need)
    return true
end

-- fin du tronçon du plan qui finit au point de levée : avance droite, levée, recul jusqu'au repère, suite du plan
function T:cornerFinishLegs(k1)
    local cf = self.cornerFin
    if cf == nil or k1 < cf.i then
        return false
    end
    self.cornerFin = nil
    if k1 > cf.i then -- tronçon qui ne finit pas au point de levée : pas d'avance, levée comme avant
        self:toolUp("fin du rang", cf.i)
        return false
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local len, why = self:rootFinishFree(px, pz, hx, hz, cf.need)
    if len < T.ROOT_FINISH_MIN then
        log("%s : arracheuse : coin, fin pour la ramasseuse impossible (%s), outil levé, suite du plan", self:name(), tostring(why))
        self:toolUp("coin, fin impossible", cf.i)
        return false
    end
    local fwd = self:virtualLeg({ { x = px, z = pz }, { x = px + hx * len, z = pz + hz * len } }, false, "tractor", "fin du coin", F.TURN_SPEED, true)
    fwd.after = "cornerup"
    local back = self:virtualLeg({ { x = px + hx * len, z = pz + hz * len }, { x = px, z = pz } }, true, "tractor", "recul au repère", F.REVERSE_SPEED, true)
    self.queue = { fwd, back }
    self.joinIdx = math.min(cf.i + 1, #self.wps)
    self:setState("manoeuvre")
    log("%s : arracheuse : coin fini pour la ramasseuse : avance droite de %.1f m outil baissé (besoin %.1f m%s), levée, recul de %.1f m, suite du plan au point %d",
        self:name(), len, cf.need, why ~= nil and (", arrêt : " .. why) or "", len, self.joinIdx)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTour] %s : arracheuse : coin, fin pour la ramasseuse %.1f m / %.1f m", self:name(), len, cf.need))
    end
    return true
end

-- fin de l'avance : demi-tour dans la fourrière depuis là ; garde de quoi reculer si ce demi-tour n'a pas la place
function T:rootFinishDone(leg)
    local obs = self.obs
    local b1 = obs ~= nil and obs.invalid ~= nil and obs.invalid.b1 or nil
    if self.toolCmd == "down" then
        self:toolUp("fin du rang d'arracheuse", self.idx)
    end
    if b1 ~= nil and self.rootKTurn ~= nil and self:rootKTurn(b1 + 1) then
        local q = self.queue[1]
        if q ~= nil and q.hand ~= nil and q.hand.y ~= nil then
            q.hand.y.finishBack = { len = leg.finishLen or 0, obs = obs }
        end
        self.obs = nil
        return
    end
    self:rootFinishBack(leg.finishLen or 0, obs, "demi-tour du catalogue")
end

-- recul droit de len m (retour au bout de la ligne de la coupe), puis demi-tour recalculé (rootturn, endLeg)
function T:rootFinishBack(len, obs, why)
    self.leg = nil
    self.queue = {}
    self.fpRootTurn = nil
    self.obs = obs
    if len < T.ROOT_FINISH_MIN or obs == nil then
        self:invalidRecalc()
        return
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local leg = self:virtualLeg({ { x = px, z = pz }, { x = px - hx * len, z = pz - hz * len } }, true, "tractor", "recul avant demi-tour", F.REVERSE_SPEED, true)
    leg.after = "rootturn"
    self.queue = { leg }
    self.joinIdx = nil
    self:setState("recul")
    log("%s : arracheuse : pas de demi-tour depuis la fin du rang (%s) : recul droit de %.1f m puis demi-tour recalculé", self:name(), why, len)
end
-- [FP-FIN arracheuse-fin-rang-ramasseuse]

-- [FP-DEBUT arracheuse-nettoyage-angle]
-- Arracheuse, point d'arrêt du plan à un angle droit (planStop, tour de fourrière) : nettoyage de l'angle en 3 passes,
-- la coupe dirige (repères avant sur les lignes) :
-- 1) passe 1 : tout droit sur la ligne du tour jusqu'au bord (coupe au bord), puis la ramasseuse au bout si c'est
--    possible ; recul dans les traces jusqu'au départ des passes (ANGLE_BACK m avant l'angle) ;
-- 2) passe 2 : décalage d'une largeur vers l'intérieur (courbe douce, jamais plus serrée que le rayon), tout droit
--    jusqu'au bord, ramasseuse au bout si possible ; recul dans les traces jusqu'au départ des passes ;
-- 3) reprise : tout droit puis virage au rayon de braquage vers le côté suivant, et suite du plan sur ce côté.
-- Outil baissé en avant, levé avant chaque recul (bout de tronçon). Bord : io:onField (champ + bordure permise hors
-- Strict, contour seul en Strict), obstacles connus.
T.ANGLE_EDGE_MAX = 20   -- m : passe jusqu'au bord, au plus
T.ANGLE_OVERLAP = 0.1   -- m : recouvrement entre passe 1 et passe 2
T.ANGLE_STEP = 0.25     -- m : pas des points calculés
T.ANGLE_AFTER = 2       -- m : droite après le virage avant de rejoindre le plan
T.ANGLE_LEN_K = 2       -- [FP arracheuse-angle-longueur] (19/12) départ des passes : au moins ça x la longueur de la machine avant l'angle
T.ANGLE_SHORT_LANE = 2  -- m : [FP arracheuse-angle-recul-place] recul raccourci : passe 2 sur sa ligne au moins à ça de l'angle
T.ANGLE_SHORT_SIDE = 0.3 -- m : [FP arracheuse-angle-recul-place] coupe comptée sur la ligne du tour à moins de ça de côté
T.ANGLE_SHORT_AGAIN = 2 -- m : [FP arracheuse-angle-recul-place] suite pas trouvée d'ici : nouvel essai après ça de recul
T.ANGLE_REAR = 5        -- m au moins : [FP arracheuse-angle-recul-place] arrière de la machine derrière le point de conduite

-- distance jusqu'au bord pour la coupe (coins avant de la coupe sur le champ, hors obstacles) depuis c, cap u
function T:angleEdge(cx, cz, ux, uz, half)
    local lx, lz = F.left(ux, uz)
    local io = self.io
-- [FP-DEBUT arracheuse-angle-longueur]
    local o = io ~= nil and io.opts or self.opts or {}
    local contour = o.field or (o.plan ~= nil and o.plan.boundary) or (io ~= nil and io.boundary) or nil
    if FPPlanGeometry == nil or FPPlanGeometry.inside == nil or type(contour) ~= "table" or #contour < 3 then
        contour = nil
    end
-- [FP-FIN arracheuse-angle-longueur]
    local len = 0
    local k = T.ANGLE_STEP
    while k <= T.ANGLE_EDGE_MAX + 0.01 do
        for _, q in ipairs({ -half, 0, half }) do
            local x, z = cx + ux * k + lx * q, cz + uz * k + lz * q
-- [FP-DEBUT arracheuse-angle-longueur]
            -- (19/12, Varitron champ 56 : nettoyage de l'angle fini hors du champ) bord = contour du champ seul, jamais
            -- la bordure permise : la coupe et la ramasseuse s'arrêtent au contour
            if contour ~= nil then
                if not FPPlanGeometry.inside(contour, x, z) then
                    return len
                end
            elseif io.onField ~= nil and not io:onField(x, z) then
                return len
            end
-- [FP-FIN arracheuse-angle-longueur]
            for _, zn in ipairs(self.obstacleZones or {}) do
                if zn.x ~= nil and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
                    return len
                end
            end
        end
        len = k
        k = k + T.ANGLE_STEP
    end
    return len
end

-- points du tracteur quand la coupe suit pts (machine rigide, tracteur fm derrière la coupe), départ cap u
local function tractorTrack(pts, fm, ux, uz)
    local out = {}
    local tx, tz = pts[1].x - ux * fm, pts[1].z - uz * fm
    for _, c in ipairs(pts) do
        local hx, hz = F.norm(c.x - tx, c.z - tz)
        tx, tz = c.x - hx * fm, c.z - hz * fm
        out[#out + 1] = { x = tx, z = tz }
    end
    return out
end

local function reversed(pts)
    local out = {}
    for i = #pts, 1, -1 do
        out[#out + 1] = pts[i]
    end
    return out
end

function T:cornerClean(b0, b1)
    local b = self.wps[b0 - 1]
    local a = self.wps[b0 - 2]
    if b == nil or a == nil or not b.planStop or self.geo == nil or self.geo.trailed or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        return false
    end
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local tool = self.io.mainTool
    if tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return false
    end
    local okM, ml, mr, mb = pcall(tool.getAIMarkers, tool)
    if not okM or ml == nil or mr == nil or mb == nil then
        return false
    end
    -- côté suivant : premier point du plan à plus de 1 m de l'angle
    local nxt, ni = nil, nil
    for k = b1 + 1, math.min(#self.wps, b1 + 40) do
        local w = self.wps[k]
        if w ~= nil and not w.reverse and (w.x - b.x) ^ 2 + (w.z - b.z) ^ 2 > 1 then
            nxt, ni = w, k
            break
        end
    end
    if nxt == nil then
        return false
    end
    local ux, uz = F.norm(b.x - a.x, b.z - a.z)
    local vx, vz = F.norm(nxt.x - b.x, nxt.z - b.z)
    local lx, lz = F.left(ux, uz)
    local side = (vx * lx + vz * lz) >= 0 and 1 or -1 -- côté de l'intérieur (vers le côté suivant)
    local ix, iz = lx * side, lz * side
    -- angle saillant seulement (droit devant après l'angle = hors du tour) ; angle rentrant : rien ici
    local width0 = tonumber(self.geo.width) or 3
    local loop = {}
    for k = 1, #self.wps do
        local w = self.wps[k]
        if w.ring ~= nil and w.ring == b.ring and not F.isManeuverPoint(w) and not w.reverse then
            loop[#loop + 1] = w
        end
    end
    if #loop >= 3 then
        local qx, qz = b.x + ux * width0, b.z + uz * width0
        local inside = false
        local j = #loop
        for k = 1, #loop do
            local pk, pj = loop[k], loop[j]
            if ((pk.z > qz) ~= (pj.z > qz)) and (qx < (pj.x - pk.x) * (qz - pk.z) / (pj.z - pk.z) + pk.x) then
                inside = not inside
            end
            j = k
        end
        if inside then
            log("%s : point d'arrêt %d : angle rentrant, pas de nettoyage d'angle", self:name(), b0 - 1)
            return false
        end
    end
    local px, pz = self.io:tractorPose()
    local lxm, _, lzm = getWorldTranslation(ml)
    local rxm, _, rzm = getWorldTranslation(mr)
    local bxm, _, bzm = getWorldTranslation(mb)
    local fx, fz = (lxm + rxm) / 2, (lzm + rzm) / 2 -- coupe
    local fm = math.max(1, (fx - px) * ux + (fz - pz) * uz)
    local back = math.max(0, (fx - bxm) * ux + (fz - bzm) * uz) -- coupe -> ramasseuse
    local width = tonumber(self.geo.width) or 3
    local half = width / 2
    local R = (self.geo.profile ~= nil and tonumber(self.geo.profile.turnRadius)) or 6.2
    local d = math.max(0.5, width - T.ANGLE_OVERLAP)
    local Ls = math.pi * math.sqrt(d * R / 2) -- courbe de décalage au rayon R au plus
    local Lb = math.max(Ls + 1, R + 1)        -- départ des passes : Lb m avant l'angle (coupe)
-- [FP-DEBUT arracheuse-angle-longueur]
    -- (19/12, Varitron champ 56 : passes parties 10,4 m avant l'angle) au moins ANGLE_LEN_K fois la longueur de la machine
    local vLen = self.vehicle ~= nil and self.vehicle.size ~= nil and tonumber(self.vehicle.size.length) or nil
    if vLen ~= nil and vLen > 0 then
        Lb = math.max(Lb, T.ANGLE_LEN_K * vLen)
    end
-- [FP-FIN arracheuse-angle-longueur]
-- [FP-DEBUT arracheuse-angle-trace]
    -- (20/12, Varitron champ 56, point 700 : recul de la passe 1 en ligne droite sur 40 m, tracteur sorti du champ
    -- sur le bord courbe, puis « Obstacle au demi-tour ») avant l'angle, les passes et les reculs suivent la ligne
    -- du plan (ses points, en arrière depuis l'angle) au lieu d'une droite ; après l'angle : droite comme avant
    local ref = { { x = b.x, z = b.z, d = 0 } }
    do
        local need = Lb + fm + 2
        local acc = 0
        local k = b0 - 2
        while acc < need and k >= 1 do
            local w = self.wps[k]
            if w == nil or w.reverse or F.isManeuverPoint(w) or (b.ring ~= nil and w.ring ~= b.ring) then
                break
            end
            local q = ref[#ref]
            local dd = math.sqrt((w.x - q.x) ^ 2 + (w.z - q.z) ^ 2)
            if dd > 0.05 then
                acc = acc + dd
                ref[#ref + 1] = { x = w.x, z = w.z, d = acc }
            end
            k = k - 1
        end
        if acc < need then
            local q = ref[#ref]
            local hx, hz = ux, uz
            if #ref >= 2 then
                hx, hz = F.norm(ref[#ref - 1].x - q.x, ref[#ref - 1].z - q.z)
            end
            ref[#ref + 1] = { x = q.x - hx * (need - acc), z = q.z - hz * (need - acc), d = need }
        end
    end
    local function refAt(s)
        local back = -s
        for k = 2, #ref do
            if ref[k].d >= back then
                local p0, p1 = ref[k - 1], ref[k]
                local t = (back - p0.d) / math.max(1e-6, p1.d - p0.d)
                local hx, hz = F.norm(p0.x - p1.x, p0.z - p1.z) -- sens de marche
                return p0.x + (p1.x - p0.x) * t, p0.z + (p1.z - p0.z) * t, hx, hz
            end
        end
        local q, r = ref[#ref], ref[#ref - 1] or ref[#ref]
        local hx, hz = F.norm(r.x - q.x, r.z - q.z)
        if hx == 0 and hz == 0 then
            hx, hz = ux, uz
        end
        local over = back - q.d
        return q.x - hx * over, q.z - hz * over, hx, hz
    end
    local function P(s, l)
        if s >= 0 or #ref < 2 then
            return { x = b.x + ux * s + ix * l, z = b.z + uz * s + iz * l }
        end
        local x, z, hx, hz = refAt(s)
        local nx, nz = F.left(hx, hz)
        return { x = x + nx * side * l, z = z + nz * side * l }
    end
-- [FP-FIN arracheuse-angle-trace]
    -- passe 1 : de la coupe actuelle au bord, sur la ligne du tour
    local s0 = (fx - b.x) * ux + (fz - b.z) * uz
    -- bord : celui du champ, au plus le bord de la bande du tour (coupe à une demi-largeur après l'angle)
    local edge1 = s0 + self:angleEdge(fx, fz, ux, uz, half)
    local e1 = math.max(s0, math.min(edge1, half))
    local p1 = {}
    local s = s0
    while s < e1 do
        p1[#p1 + 1] = P(s, 0)
        s = s + T.ANGLE_STEP
    end
    p1[#p1 + 1] = P(e1, 0)
    -- ramasseuse au bout (si possible)
    -- la coupe ne dépasse jamais le bord mesuré (contour en Strict)
    local fin1 = math.min(self:rootFinishFree(P(e1, 0).x - ux * fm, P(e1, 0).z - uz * fm, ux, uz, back + T.ROOT_FINISH_OVER), math.max(0, edge1 - e1))
    if fin1 >= T.ROOT_FINISH_MIN then
        p1[#p1 + 1] = P(e1 + fin1, 0)
    end
-- [FP-DEBUT arracheuse-angle-recul-place]
    -- recul le plus court : passe 2 sur sa ligne ANGLE_SHORT_LANE m avant l'angle, reprise en entier avant l'angle
    local turnA = math.acos(F.clamp(ux * vx + uz * vz, -1, 1))
    local tanMin = R * math.tan(math.min(turnA, math.rad(170)) / 2) + 1 -- le virage de la reprise commence devant la coupe
    local LbMin = math.min(Lb, math.max(Ls + T.ANGLE_SHORT_LANE, R + 1, tanMin))
    -- passe 2 et reprise depuis un départ à Lb m avant l'angle ; lat : écart de la coupe à la ligne du tour au départ de
    -- la reprise (recul de la passe 2 raccourci)
    local function rest(Lb, lat)
        local side0 = lat or 0
        local back0 = side0 > 0 and math.pi * math.sqrt(side0 * R / 2) or 0 -- retour sur la ligne du tour, au rayon R au plus
        local function latAt(s)
            local t = back0 > 0 and (s + Lb) / back0 or 1
            return t < 1 and side0 * (1 + math.cos(math.pi * t)) / 2 or 0
        end
        -- passe 2 : courbe de décalage depuis le départ des passes, puis droite au bord
        local p2 = {}
        s = -Lb
        while s < -Lb + Ls do
            local t = (s + Lb) / Ls
            p2[#p2 + 1] = P(s, d * (1 - math.cos(math.pi * t)) / 2)
            s = s + T.ANGLE_STEP
        end
        local c2 = P(-Lb + Ls, d)
-- [FP-DEBUT arracheuse-angle-passe2-bout]
        -- (20/12, Varitron champ 56, points 680 et 700 : « passe 2 bord -2.0 m ») le bord était mesuré au plus 20 m
        -- (ANGLE_EDGE_MAX) depuis la fin de la courbe de décalage, à 22 m avant l'angle depuis le départ à 2 x la longueur :
        -- la passe 2 s'arrêtait avant l'angle. Mesure depuis au plus 5 m avant l'angle, sur la passe 2 (même sondage)
        local sM = math.max(-Lb + Ls, -5)
        local cM = P(sM, d)
        local edge2 = sM + self:angleEdge(cM.x, cM.z, ux, uz, half)
        log("%s : nettoyage de l'angle : passe 2 bord mesuré depuis %.1f m avant l'angle : %.1f m", self:name(), -sM, edge2)
-- [FP-FIN arracheuse-angle-passe2-bout]
        local e2 = math.min(edge2, half)
        while s < e2 do
            p2[#p2 + 1] = P(s, d)
            s = s + T.ANGLE_STEP
        end
        p2[#p2 + 1] = P(e2, d)
        local fin2 = math.min(self:rootFinishFree(P(e2, d).x - ux * fm, P(e2, d).z - uz * fm, ux, uz, back + T.ROOT_FINISH_OVER), math.max(0, edge2 - e2))
        if fin2 >= T.ROOT_FINISH_MIN then
            p2[#p2 + 1] = P(e2 + fin2, d)
        end
        -- reprise : droite jusqu'à R avant l'angle, virage au rayon R vers le côté suivant, droite, puis le plan
        local turn = math.acos(F.clamp(ux * vx + uz * vz, -1, 1)) -- angle de l'angle (rad)
        local n = math.max(4, math.ceil(R * turn / T.ANGLE_STEP))
        -- arc tangent aux deux côtés : centre à R de chaque côté
        local tanL = R * math.tan(math.min(turn, math.rad(170)) / 2)
        local sx, sz = b.x - ux * tanL, b.z - uz * tanL
-- [FP-DEBUT arracheuse-angle-trace]
        do
            local q = P(-tanL, 0)
            sx, sz = q.x, q.z
        end
-- [FP-FIN arracheuse-angle-trace]
        local cx, cz = sx + ix * R, sz + iz * R
        local p3 = {}
        s = -Lb
        while s < -tanL do
            p3[#p3 + 1] = P(s, latAt(s))
            s = s + T.ANGLE_STEP
        end
        local ex, ez = b.x + vx * tanL, b.z + vz * tanL
        local a0 = math.atan2(sz - cz, sx - cx)
        local da = math.atan2(ez - cz, ex - cx) - a0
        da = (da + math.pi) % (2 * math.pi) - math.pi -- plus court, du début à la fin du virage
        for k = 0, n do
            local ang = a0 + da * k / n
            p3[#p3 + 1] = { x = cx + R * math.cos(ang), z = cz + R * math.sin(ang) }
        end
        -- point du plan où reprendre : premier point du côté suivant au-delà de la fin du virage + ANGLE_AFTER
        local join = nil
        for k = ni, math.min(#self.wps, ni + 60) do
            local w = self.wps[k]
            if w.reverse or F.isManeuverPoint(w) then
                break
            end
            if (w.x - b.x) * vx + (w.z - b.z) * vz >= tanL + T.ANGLE_AFTER then
                join = k
                break
            end
        end
        if join == nil then
            log("%s : nettoyage de l'angle : côté suivant trop court (moins de %.1f m), arrêt du plan comme avant", self:name(), tanL + T.ANGLE_AFTER)
            return nil
        end
        local jw = self.wps[join]
        local s3 = 0.5
        while s3 < (jw.x - ex) * vx + (jw.z - ez) * vz do
            p3[#p3 + 1] = { x = ex + vx * s3, z = ez + vz * s3 }
            s3 = s3 + T.ANGLE_STEP
        end
-- [FP-DEBUT arracheuse-angle-rentrant-direct]
        -- côté suivant court qui finit à un angle rentrant : la reprise passe les deux angles d'un seul virage en S
        local innerS = nil
        if side0 == 0 and self:innerLong() then
            local sp, sj = self:innerReprise(ni, join, Lb, P, refAt)
            if sp ~= nil then
                p3, join = sp, sj
                innerS = true
            end
        end
-- [FP-FIN arracheuse-angle-rentrant-direct]
        -- [FP-DEBUT ventor-angle-courbe]
        -- (24/12, Ventor 4150 champ 56, point 835 : bord courbe avant l'angle, coupe 10 m devant ; le recul de la passe 2
        -- finissait dans le prolongement du cap de l'angle, plusieurs mètres hors de la ligne : tracteur sorti du champ,
        -- manœuvre abandonnée) départ de la passe 2 : tracteur sur la ligne du plan, derrière la coupe, comme au bout du
        -- recul de la passe 1
        local u2x, u2z = ux, uz
        -- [FP arracheuse-angle-rentrant-direct] pareil pour toute arracheuse quand la reprise est en S (elle part de là)
        if innerS or self.longFront ~= nil and self:longFront() then
            local q = P(-(Lb + fm), 0)
            local hx, hz = F.norm(p2[1].x - q.x, p2[1].z - q.z)
            if hx ~= 0 or hz ~= 0 then
                u2x, u2z = hx, hz
            end
            log("%s : nettoyage de l'angle : départ de la passe 2 à %.0f° du cap de l'angle (ligne courbe)", self:name(),
                math.deg(math.abs(F.angle(ux, uz, u2x, u2z))))
        end
        local t2 = tractorTrack(p2, fm, u2x, u2z)
        -- [FP-FIN ventor-angle-courbe]
        return { p2 = p2, p3 = p3, t2 = t2, join = join, innerS = innerS, e2 = e2, fin2 = fin2, back0 = back0, tanL = tanL }
    end
    local q0 = rest(Lb)
    if q0 == nil then
        return false
    end
-- [FP-FIN arracheuse-angle-recul-place]
    -- tronçons (la coupe suit les lignes en avant ; recul du tracteur dans ses traces)
    local t1 = tractorTrack(p1, fm, ux, uz)
-- [FP-DEBUT arracheuse-angle-trace]
    -- recul passe 1 : dans les traces, le long de la ligne du plan jusqu'au départ des passes (tracteur)
    local r1 = reversed(t1)
    do
        local sT = math.min(s0, 0) - fm - T.ANGLE_STEP
        while sT > -(Lb + fm) do
            r1[#r1 + 1] = P(sT, 0)
            sT = sT - T.ANGLE_STEP
        end
        r1[#r1 + 1] = P(-(Lb + fm), 0)
    end
-- [FP-FIN arracheuse-angle-trace]
    local legs = {}
    local function fwd(pts, label)
        local l = self:virtualLeg(pts, false, "tool", label, F.TURN_SPEED, true)
        l.workDown = true
        legs[#legs + 1] = l
    end
    local function rev(pts, label)
        local l = self:virtualLeg(pts, true, "tractor", label, F.REVERSE_SPEED, true)
        l.angleDown = true -- outil rebaissé au bout du recul
        legs[#legs + 1] = l
        return l
    end
    local function resume(q)
        fwd(q.p3, "angle : reprise")
-- [FP-DEBUT arracheuse-angle-sans-coupure]
        -- (20/12, Varitron champ 56 : arrêt entre la manœuvre d'angle et la reprise du plan) tronçon de reprise sans arrêt
        -- au bout (cusp) : la machine enchaîne sur le plan en roulant ; la vitesse du plan reprend au tronçon suivant
        legs[#legs].cusp = false
        legs[#legs].innerTurn = q.innerS -- [FP arracheuse-angle-rentrant-direct] garde-fou de FieldWorkTask.lua
-- [FP-FIN arracheuse-angle-sans-coupure]
    end
    -- passe 2, son recul et la reprise, départ Lp m avant l'angle
    local function second(q, Lp)
        fwd(q.p2, "angle : passe 2")
        local l = rev(reversed(q.t2), "angle : recul passe 2")
-- [FP-DEBUT arracheuse-angle-recul-place]
        -- recul arrêté Lc m avant l'angle : reprise d'ici, si la coupe a la place de revenir sur la ligne du tour
        l.angleBack = { full = Lp, min = math.min(Lp, tanMin), name = "reprise", from = function(Lc, any)
            local t = F.clamp((Lp - Lc) / Ls, 0, 1)
            local lat = d * (1 - math.cos(math.pi * t)) / 2
            if lat < T.ANGLE_SHORT_SIDE then
                lat = 0
            end
            local r = rest(Lc, lat)
            if r == nil or Lc - r.back0 < r.tanL or (q.innerS and not r.innerS and not any) then
                return nil
            end
            legs = {}
            resume(r)
            return legs, r.join
        end }
-- [FP-FIN arracheuse-angle-recul-place]
        resume(q)
    end
    fwd(p1, "angle : passe 1")
    local l1 = rev(r1, "angle : recul passe 1")
-- [FP-DEBUT arracheuse-angle-recul-place]
    -- recul arrêté Lc m avant l'angle (objet derrière, bord du champ) : passe 2 et reprise calculées d'ici
    l1.angleBack = { full = Lb, min = LbMin, name = "passe 2", from = function(Lc, any)
        local r = rest(Lc)
        -- reprise en S prévue : pas de recul raccourci qui ne laisse plus la place du S (any : objet qui ne part pas)
        if r == nil or (q0.innerS and not r.innerS and not any) then
            return nil
        end
        legs = {}
        second(r, Lc)
        return legs, r.join
    end, direct = function(Lc) -- objet qui reste là, trop près pour la passe 2 : reprise seule, d'ici
        local r = Lc >= tanMin and rest(Lc) or nil
        if r == nil then
            return nil
        end
        legs = {}
        resume(r)
        return legs, r.join
    end }
-- [FP-FIN arracheuse-angle-recul-place]
    second(q0, Lb)
    if self.toolCmd ~= "down" then
        self:toolDown("nettoyage de l'angle", b0 - 1)
    end
    self.leg = nil
    self.queue = legs
    self.joinIdx = q0.join
    self.obs = nil
    self:setState("manoeuvre")
    log("%s : nettoyage de l'angle (point %d, %.0f°) : passe 1 %.1f m (bord %.1f m, ramasseuse +%.1f m), passe 2 décalée de %.1f m %.1f m (ramasseuse +%.1f m), départ des passes %.1f m avant l'angle, reprise au rayon %.1f m, suite du plan au point %d",
        self:name(), b0 - 1, math.deg(turnA), e1 - s0 + fin1, e1, fin1, d, q0.e2 + Lb + q0.fin2, q0.fin2, Lb, R, q0.join)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTour] %s : nettoyage de l'angle point %d : passe 1 bord %.1f m +%.1f, passe 2 bord %.1f m +%.1f, reprise R %.1f, suite %d",
            self:name(), b0 - 1, e1, fin1, q0.e2, q0.fin2, R, q0.join))
    end
    return true
end

-- [FP-DEBUT arracheuse-angle-recul-place]
-- (25/12, Ventor 4150 champ 56, points 1822 et 1977 : benne ou objet derrière pendant le recul de la passe 1, 22 m puis
-- 18 m déjà reculés sur 30 : 10 s d'attente, nettoyage abandonné, rang repris 27 m plus loin) longueur du recul selon la
-- place derrière la machine : arrêté par un objet ou par le bord du champ, il s'arrête là et la suite (passe 2 ou reprise)
-- est recalculée d'ici, dès qu'il reste assez de longueur pour que les passes soient sur leurs lignes avant l'angle
-- (LbMin). Moins que ça : attente, comme avant. Renvoie true si la suite part d'ici.
function T:angleShortBack(why)
    local leg = self.leg
    local ab = leg ~= nil and leg.reverse and leg.angleBack or nil
    if ab == nil or leg.ref == nil then
        return false
    end
    if ab.stop and not leg.shortBack then -- [FP arracheuse-coupe-au-travail] recul au début du rang : fini ici
        leg.shortBack = true
        leg.stopped = true
        log("%s : %s : %s, recul arrêté %.1f m plus tôt que prévu", self:name(), tostring(leg.label), why,
            math.max(0, leg.ref.sEnd - (leg.lastS or 0)))
    end
    if not leg.shortBack then
        local left = math.max(0, leg.ref.sEnd - (leg.lastS or 0))
        local Lc = ab.full - left
        if Lc < ab.min then
            if not leg.shortLog then
                leg.shortLog = true
                log("%s : %s : %s, %.1f m avant l'angle : trop court pour la suite (%.1f m au moins), attente", self:name(), tostring(leg.label),
                    why, Lc, ab.min)
            end
            return false
        end
        if ab.failAt ~= nil and Lc < ab.failAt + T.ANGLE_SHORT_AGAIN then
            return false
        end
        local legs, join = ab.from(Lc)
        if legs == nil or #legs == 0 then
            ab.failAt = Lc
            return false
        end
        leg.shortBack = true
        leg.stopped = true
        self.queue = legs
        self.joinIdx = join
        log("%s : %s : %s, recul arrêté %.1f m avant l'angle (%.1f m prévus) : %s d'ici", self:name(), tostring(leg.label), why, Lc,
            ab.full, ab.name)
    end
    return true
end

-- arrière de la machine (tracteur en px, pz, cap hx, hz) hors du champ, bordure permise comprise (Strict : contour)
function T:angleRearOut(px, pz, hx, hz)
    if self.io.onField == nil then
        return false
    end
    local v = self.vehicle
    local size = v ~= nil and v.size or nil
    local rear = T.ANGLE_REAR
    if size ~= nil and tonumber(size.length) ~= nil then
        local ox, oz = self.io:toolPose()
        local front = (ox - px) * hx + (oz - pz) * hz + self:rootCutAhead(ox, oz, hx, hz)
        if v.rootNode ~= nil and getWorldTranslation ~= nil and tonumber(size.lengthOffset) ~= nil then
            local rx, _, rz = getWorldTranslation(v.rootNode)
            front = math.max(front, size.length / 2 + size.lengthOffset + (rx - px) * hx + (rz - pz) * hz)
        end
        rear = math.max(rear, size.length - front)
    end
    return not self.io:onField(px - hx * rear, pz - hz * rear)
end

-- objet qui ne part pas derrière un recul de la passe 1 trop court pour la passe 2 : reprise vers le côté suivant d'ici,
-- coupe baissée, sans passe 2 (avant : manœuvre du catalogue conduite par le tracteur, côté suivant commencé 10 m trop loin)
function T:angleDirect()
    local leg = self.leg
    local ab = leg ~= nil and leg.reverse and leg.angleBack or nil
    if ab == nil or ab.stop or leg.ref == nil then
        return false
    end
    local Lc = ab.full - math.max(0, leg.ref.sEnd - (leg.lastS or 0))
    local legs, join = nil, nil
    local what = ab.name
    if Lc >= ab.min then
        legs, join = ab.from(Lc, true)
    end
    if legs == nil then
        what = "reprise sans passe 2"
        if ab.direct ~= nil then
            legs, join = ab.direct(Lc)
        end
    end
    if legs == nil or #legs == 0 then
        return false
    end
    log("%s : %s : objet toujours derrière, %.1f m avant l'angle : %s d'ici", self:name(), tostring(leg.label), Lc, what)
    self.leg = nil
    self.obs = nil
    self.queue = legs
    self.joinIdx = join
    self:toolDown("nettoyage de l'angle", join)
    self:setState("manoeuvre")
    return true
end
-- [FP-FIN arracheuse-angle-recul-place]
-- [FP-FIN arracheuse-nettoyage-angle]

-- [FP-DEBUT arracheuse-angle-rentrant]
-- Arracheuse, point d'arrêt du plan à un angle rentrant (le champ continue tout droit après l'angle, le côté suivant
-- part vers l'intérieur de l'angle) : pas de recul. Au départ (au moins ANGLE_LEN_K fois la longueur de la machine
-- avant l'angle, sur la passe du tour), la coupe s'écarte en biais du côté opposé au virage d'une largeur (ligne 2),
-- sinon de deux largeurs (ligne 3) si le virage ne tient pas dans le champ ; puis grand virage au rayon de braquage
-- tangent à cette ligne et au côté suivant, et suite du plan sur ce côté. Sens du virage quelconque (gauche ou droite).
-- Bord : contour du champ seul, obstacles connus. Sinon : comme avant (passe jusqu'à l'angle).
-- Outil devant (innerLong) : départ, lancement et repli dans le bloc arracheuse-angle-rentrant-direct
T.INNER_SEARCH = 400   -- points du plan regardés en arrière, au plus, pour le départ
T.INNER_LANES = { 1, 2 } -- écart essayé, en largeurs, dans l'ordre

-- géométrie de l'angle rentrant au point d'arrêt b0 - 1 (nil si ce n'est pas un angle rentrant d'arracheuse)
function T:innerCornerGeom(b0, b1)
    local b = self.wps[b0 - 1]
    local a = self.wps[b0 - 2]
    if b == nil or a == nil or not b.planStop or self.geo == nil or self.geo.trailed or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        return nil
    end
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return nil
    end
    local nxt, ni = nil, nil
    for k = b1 + 1, math.min(#self.wps, b1 + 40) do
        local w = self.wps[k]
        if w ~= nil and not w.reverse and (w.x - b.x) ^ 2 + (w.z - b.z) ^ 2 > 1 then
            nxt, ni = w, k
            break
        end
    end
    if nxt == nil then
        return nil
    end
    local ux, uz = F.norm(b.x - a.x, b.z - a.z)
    local vx, vz = F.norm(nxt.x - b.x, nxt.z - b.z)
    local lx, lz = F.left(ux, uz)
    local side = (vx * lx + vz * lz) >= 0 and 1 or -1
    local ix, iz = lx * side, lz * side
    local sinT = vx * ix + vz * iz
    local cosT = vx * ux + vz * uz
    if sinT < 0.2 then
        return nil
    end
    -- angle rentrant : même test que le nettoyage d'angle (droit devant après l'angle = dans le tour)
    local width = tonumber(self.geo.width) or 3
    local loop = {}
    for k = 1, #self.wps do
        local w = self.wps[k]
        if w.ring ~= nil and w.ring == b.ring and not F.isManeuverPoint(w) and not w.reverse then
            loop[#loop + 1] = w
        end
    end
    if #loop < 3 then
        return nil
    end
    local qx, qz = b.x + ux * width, b.z + uz * width
    local inside = false
    local j = #loop
    for k = 1, #loop do
        local pk, pj = loop[k], loop[j]
        if ((pk.z > qz) ~= (pj.z > qz)) and (qx < (pj.x - pk.x) * (qz - pk.z) / (pj.z - pk.z) + pk.x) then
            inside = not inside
        end
        j = k
    end
    if not inside then
        return nil
    end
    local R = (self.geo.profile ~= nil and tonumber(self.geo.profile.turnRadius)) or 6.2
    local d = math.max(0.5, width - T.ANGLE_OVERLAP)
-- [FP-DEBUT arracheuse-angle-rentrant-depart]
    -- (20/12) départ de l'angle rentrant : juste la distance qu'il faut au rayon pour l'écart d'une largeur et le
    -- virage (plus de « 2 x la longueur », qui est pour l'angle saillant seulement) ; écart de 2 largeurs essayé
    -- seulement s'il reste la place
    local vLen = self.vehicle ~= nil and self.vehicle.size ~= nil and tonumber(self.vehicle.size.length) or nil
    local Ls1 = math.pi * math.sqrt(d * R / 2)
    local sc1 = ((R - d) * cosT - R) / sinT
    local Lb = Ls1 - sc1 + 0.5
-- [FP-FIN arracheuse-angle-rentrant-depart]
    return { b = b, ux = ux, uz = uz, vx = vx, vz = vz, ix = ix, iz = iz, sinT = sinT, cosT = cosT, R = R, width = width,
        d = d, Lb = Lb, ni = ni, len = vLen }
end

-- point du plan où lancer l'angle rentrant (au moins Lb m avant l'angle, sur la même droite du tour), sinon nil
-- [FP-DEBUT arracheuse-angle-rentrant-biais]
-- (20/12) trajet de l'angle rentrant : depuis le point de départ, biais en ligne droite vers l'extérieur, jusqu'au
-- grand virage au rayon R (bas du virage sur la ligne décalée d'1 largeur, sinon 2), en avant sans recul, puis montée
-- sur le côté suivant. Le départ peut être sur le côté d'avant (côté court) : premier point du plan, en remontant,
-- d'où ce trajet tient dans le champ sans biais trop fort au départ.
T.INNER_MAX_BACK = 60      -- m : distance du plan remontée, au plus, pour chercher le départ
T.INNER_MAX_KINK = 35      -- ° : biais au départ, au plus, par rapport au cap
T.INNER_MAX_ARC = 200      -- ° : virage, au plus (au-delà : boucle, refusée)

-- trajet de la coupe depuis (Fx, Fz), cap (hx, hz), écart lane largeurs ; renvoie pts, join, infos ou nil, raison
function T:innerCornerPath(g, Fx, Fz, hx, hz, lane, maxKink)
    local b, R = g.b, g.R
    local off = lane * g.d
    local sc = ((R - off) * g.cosT - R) / g.sinT
    local cx, cz = b.x + g.ux * sc + g.ix * (R - off), b.z + g.uz * sc + g.iz * (R - off)
    local nx, nz = -g.sinT * g.ux + g.cosT * g.ix, -g.sinT * g.uz + g.cosT * g.iz
    local t2x, t2z = cx - nx * R, cz - nz * R
    local dx, dz = Fx - cx, Fz - cz
    local D = math.sqrt(dx * dx + dz * dz)
    if D <= R + 0.5 then
        return nil, string.format("départ trop près du virage (%.1f m du centre, rayon %.1f m)", D, R)
    end
    local sig = (g.ux * g.iz - g.uz * g.ix) >= 0 and 1 or -1
    local phi, beta = math.atan2(dz, dx), math.acos(R / D)
    local thT, Tx, Tz = nil, nil, nil
    for _, th in ipairs({ phi + beta, phi - beta }) do
        local x, z = cx + R * math.cos(th), cz + R * math.sin(th)
        if (x - Fx) * (-sig * math.sin(th)) + (z - Fz) * (sig * math.cos(th)) > 0 then
            thT, Tx, Tz = th, x, z
        end
    end
    if thT == nil then
        return nil, "pas de tangente"
    end
    local Lx, Lz = F.norm(Tx - Fx, Tz - Fz)
    local kink = math.deg(math.acos(F.clamp(Lx * hx + Lz * hz, -1, 1)))
    if kink > (maxKink or T.INNER_MAX_KINK) then
        return nil, string.format("biais trop fort au départ (%.0f°)", kink)
    end
    local th2 = math.atan2(t2z - cz, t2x - cx)
    local da = ((th2 - thT) * sig) % (2 * math.pi)
    if math.deg(da) > T.INNER_MAX_ARC then
        return nil, string.format("virage de %.0f° (boucle)", math.deg(da))
    end
    local pts = {}
    local Ld = math.sqrt((Tx - Fx) ^ 2 + (Tz - Fz) ^ 2)
    local s = 0
    while s < Ld do
        pts[#pts + 1] = { x = Fx + Lx * s, z = Fz + Lz * s }
        s = s + T.ANGLE_STEP
    end
    local n = math.max(4, math.ceil(R * da / T.ANGLE_STEP))
    for k = 0, n do
        local ang = thT + sig * da * k / n
        pts[#pts + 1] = { x = cx + R * math.cos(ang), z = cz + R * math.sin(ang) }
    end
    local vx, vz = g.vx, g.vz
    local e2 = (t2x - b.x) * vx + (t2z - b.z) * vz
    local join = nil
    for k = g.ni, math.min(#self.wps, g.ni + 60) do
        local w = self.wps[k]
        if w.reverse or F.isManeuverPoint(w) then
            break
        end
        if (w.x - b.x) * vx + (w.z - b.z) * vz >= math.max(0, e2) + T.ANGLE_AFTER then
            join = k
            break
        end
    end
    if join == nil then
        return nil, "côté suivant trop court"
    end
    local jw = self.wps[join]
    local toJ = (jw.x - t2x) * vx + (jw.z - t2z) * vz
    local s3 = T.ANGLE_STEP
    while s3 < toJ do
        pts[#pts + 1] = { x = t2x + vx * s3, z = t2z + vz * s3 }
        s3 = s3 + T.ANGLE_STEP
    end
    return pts, join, { off = off, diag = Ld, kink = kink, arc = math.deg(da) }
end

function T:innerCornerStart(b0, b1)
    if self.innerCornerOff ~= nil and self.innerCornerOff[b0] then
        return nil
    end
    if self.liveAngleAt ~= nil and self:liveAngleAt(b0) then -- [FP angles-toutes-machines] FieldWorkTaskAngles.lua
        return self:liveAngleStart(b0, b1)
    end
    if self:innerLong() then -- [FP arracheuse-angle-rentrant-direct]
        return self:innerStart(b0, b1)
    end
    local g = self:innerCornerGeom(b0, b1)
    if g == nil then
        return nil
    end
    local back = 0
    for k = b0 - 2, math.max(2, b0 - T.INNER_SEARCH), -1 do
        local w, wp = self.wps[k], self.wps[k - 1]
        if w == nil or wp == nil or w.reverse or F.isManeuverPoint(w) or w.ring ~= g.b.ring then
            return nil
        end
        local nx2 = self.wps[k + 1]
        back = back + math.sqrt((nx2.x - w.x) ^ 2 + (nx2.z - w.z) ^ 2)
        if back > T.INNER_MAX_BACK then
            return nil
        end
        local hx, hz = F.norm(w.x - wp.x, w.z - wp.z)
        for _, lane in ipairs(T.INNER_LANES) do
            local pts = self:innerCornerPath(g, w.x, w.z, hx, hz, lane)
            if pts ~= nil and self:innerPathFree(pts, {}, g.width / 2) then
                return k, g
            end
        end
    end
    return nil
end
-- [FP-FIN arracheuse-angle-rentrant-biais]

-- point libre pour la machine : dans le contour du champ seul, hors obstacles connus
function T:innerFree(x, z)
    local io = self.io
    local o = io ~= nil and io.opts or self.opts or {}
    local contour = o.field or (o.plan ~= nil and o.plan.boundary) or (io ~= nil and io.boundary) or nil
    if FPPlanGeometry ~= nil and FPPlanGeometry.inside ~= nil and type(contour) == "table" and #contour >= 3 then
        if not FPPlanGeometry.inside(contour, x, z) then
            return false
        end
    elseif io ~= nil and io.onField ~= nil and not io:onField(x, z) then
        return false
    end
    for _, zn in ipairs(self.obstacleZones or {}) do
        if zn.x ~= nil and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
            return false
        end
    end
    return true
end

-- chemin libre : coupe et tracteur (bords à une demi-largeur), point par point ; renvoie true ou le point bloquant
function T:innerPathFree(pts, track, half)
    for _, list in ipairs({ pts, track }) do
        for k = 1, #list do
            local p, q = list[k], list[math.min(#list, k + 1)]
            if k == #list then
                p, q = list[math.max(1, k - 1)], list[k]
            end
            local hx, hz = F.norm(q.x - p.x, q.z - p.z)
            local lx, lz = F.left(hx, hz)
            local c = list[k]
            for _, s in ipairs({ -half, 0, half }) do
                if not self:innerFree(c.x + lx * s, c.z + lz * s) then
                    return false, c
                end
            end
        end
    end
    return true
end

-- [FP-DEBUT arracheuse-angle-rentrant-direct]
-- (24/12, Ventor 4150 champ 56, points 842, 872, 1068 et 1099 : biais refusé au lancement, « départ trop près du virage
-- (8.0 m du centre, rayon 8.1 m) », puis boucle de 270° dans la culture) le départ était cherché avec le point de l'outil
-- au point du plan et lancé depuis les repères avant, plus loin : ici même point (outil) pour la recherche et le
-- lancement, avec INNER_MARGIN m de marge, et le passage du tracteur contrôlé dès la recherche.
-- Ordre : biais d'1 largeur, puis de 2 (innerCornerPath) ; pas la place : virage direct vers le côté suivant, en avant
-- (arc, droite, arc au rayon de braquage), jamais de boucle.
-- Arracheuses et récolteuses de légumes, outil devant (innerLong).
T.INNER_MARGIN = 1          -- m : la machine peut partir d'autant plus loin que le point de départ cherché
T.INNER_LAUNCH_KINK = 45    -- ° : biais au départ, au plus, au lancement (recherche : INNER_MAX_KINK)
T.INNER_TOL = 0.3           -- m : bord du champ, tolérance (hors Strict) sur la demi-largeur de l'outil
T.INNER_NEAR = 60           -- m autour de l'angle : bords du champ regardés
T.INNER_START_LESS = 0.3    -- m : machine déjà trop près d'un bord au départ (ligne courbe) : pas plus près que ceci en moins
T.INNER_DIRECT_BACK = 40    -- m avant l'angle : départ du virage direct, au plus tôt
T.INNER_DIRECT_EARLY = 16   -- m avant l'angle : fin du virage direct dans l'axe du côté suivant, au plus tôt
T.INNER_DIRECT_END = 34     -- m après l'angle : fin du virage direct sur le côté suivant, au plus loin
T.INNER_DIRECT_STEP = 1     -- m entre deux points contrôlés d'un virage direct (le double au premier contrôle)
T.INNER_DIRECT_GRID = 2     -- m entre deux fins essayées sur le côté suivant
T.INNER_DIRECT_TRIES = 500  -- virages directs contrôlés, au plus, du meilleur au moins bon
T.INNER_DIRECT_ARC = 170    -- ° : chaque arc, au plus (au-delà : boucle)
T.INNER_DIRECT_SUM = 270    -- ° : total des deux arcs, au plus
T.INNER_WIDER = { 1, 1.25, 1.5, 2 } -- rayons essayés pour le virage direct (x le rayon de braquage)
T.INNER_CRAB = { 3, 8 }     -- ° : outil porté devant, angle entre son chemin et le tracteur au plus : celui du virage au rayon de
                            -- braquage tenu longtemps + ceci, essayés dans l'ordre (au-delà du 1er, il s'écarte un peu du chemin)
T.INNER_LEAST = 1           -- m : rien de libre, virage gardé si le tracteur reste à la demi-largeur de travail moins ceci du bord
T.INNER_S_AFTER = 3         -- m après le recul de la passe 2 : début du virage en S, au plus tôt
T.INNER_CELL = 0.3          -- m : demi-taille d'un point du radar
T.INNER_BACK = 45           -- m : distance du plan remontée, au plus, pour chercher le départ
T.INNER_FRONT = 1           -- m : outil au moins aussi loin devant le point de conduite

-- toutes les arracheuses et récolteuses de légumes (ADFieldWorkMode.isRootHarvester : geo.cutLeads) dont l'outil est devant
-- le point de conduite ; traînée ou outil derrière : virages d'angle d'avant
function T:innerLong()
    local g = self.geo
    return g ~= nil and g.cutLeads == true and not g.trailed and -(tonumber(g.behind) or 0) >= T.INNER_FRONT
end

-- contrôles essayés dans l'ordre : { corps entier dans le champ ou non (le corps dépasse alors du bord autant qu'au
-- premier tour du plan, pas plus), tolérance (m) } ; Strict : corps dans le champ d'abord
local function innerModes(self)
    local c1, c2 = math.rad(T.INNER_CRAB[1]), math.rad(T.INNER_CRAB[2])
    if T.rootFieldSetting ~= nil and T.rootFieldSetting(self.vehicle) == "strict" then
        return { { body = true, tol = 0.05, crab = c1 }, { body = false, tol = 0.05, crab = c1 }, { body = false, tol = 0.05, crab = c2 } }, true
    end
    return { { body = false, tol = T.INNER_TOL, crab = c1 }, { body = false, tol = T.INNER_TOL, crab = c2 } }, false
end

-- bords du champ et objets autour de l'angle ; radar : objets fixes vus maintenant par le radar en plus
function T:innerView(g, radar)
    local io = self.io
    local o = io ~= nil and io.opts or self.opts or {}
    local contour = o.field or (o.plan ~= nil and o.plan.boundary) or (io ~= nil and io.boundary) or nil
    g.contour = type(contour) == "table" and #contour >= 3 and contour or nil
    g.segs, g.dots = {}, {}
    if g.contour ~= nil then
        local n = #contour
        for i = 1, n do
            local p, q = contour[i], contour[i % n + 1]
            if FPPlanGeometry.distToSegment(g.b.x, g.b.z, p, q) < T.INNER_NEAR then
                g.segs[#g.segs + 1] = { p, q }
            end
        end
    end
    for _, zn in ipairs(self.obstacleZones or {}) do
        if zn.x ~= nil then
            g.dots[#g.dots + 1] = { x = zn.x, z = zn.z, r = zn.radius or 1 }
        end
    end
    if radar and io ~= nil and io.radarAround ~= nil then
        local px, pz = io:tractorPose()
        local ok, cells = pcall(io.radarAround, io, px, pz, T.RT_RANGE)
        local top = io.radarHeight ~= nil and io:radarHeight() or nil
        for _, c in ipairs(ok and type(cells) == "table" and cells or {}) do
            if c.kind == "fixe" and (c.hi or 0) >= T.RT_LOW and (top == nil or (c.lo or 0) <= top) then
                g.dots[#g.dots + 1] = { x = c.x, z = c.z, r = T.INNER_CELL }
            end
        end
    end
end

-- distance (m) au bord du champ ou à l'objet le plus proche, et ce bord
-- pad : place de plus à garder autour des objets
local function innerClear(g, x, z, pad)
    local best, at = math.huge, nil
    for _, s in ipairs(g.segs) do
        local d = FPPlanGeometry.distToSegment(x, z, s[1], s[2])
        if d < best then
            best, at = d, s
        end
    end
    for _, o in ipairs(g.dots) do
        best = math.min(best, math.sqrt((x - o.x) ^ 2 + (z - o.z) ^ 2) - o.r - (pad or 0))
    end
    return best, at
end

-- demi-largeur du corps de la machine, mesurée si possible (Ventor : 3 m de chaque côté pour 3,3 m de travail)
function T:innerBodyHalf(width)
    local v = self.vehicle
    local half = math.max(width / 2, v ~= nil and v.size ~= nil and (tonumber(v.size.width) or 0) / 2 or 0)
    if FPVehicleSense ~= nil and FPVehicleSense.rearEdges ~= nil then
        local ok, l, r = pcall(FPVehicleSense.rearEdges, v)
        if ok and l ~= nil and r ~= nil then
            half = math.max(half, l, r)
        end
    end
    return half
end

-- passage du tracteur, outil sur pts puis sur le côté suivant (le tracteur finit de tourner fm derrière l'outil), et plus
-- grand angle (rad) entre le chemin de l'outil et le cap du tracteur
local function innerTrack(g, pts, hx, hz, step)
    local line = {}
    for k, p in ipairs(pts) do
        line[k] = p
    end
    local e = pts[#pts]
    local s = (e.x - g.b.x) * g.vx + (e.z - g.b.z) * g.vz
    step = step or T.ANGLE_STEP
    local d = step
    while d <= 2 * g.fm and s + d <= g.sideLen do
        line[#line + 1] = { x = e.x + g.vx * d, z = e.z + g.vz * d }
        d = d + step
    end
    local track = tractorTrack(line, g.fm, hx, hz)
    local low = 1
    for k = 2, #line do
        local ax, az = F.norm(line[k].x - line[k - 1].x, line[k].z - line[k - 1].z)
        local bx, bz = F.norm(line[k].x - track[k].x, line[k].z - track[k].z)
        low = math.min(low, ax * bx + az * bz)
    end
    return track, math.acos(math.max(-1, low))
end

-- point par point (au début, pas plus près qu'au départ) : outil à une demi-largeur de travail des bords et des objets ; tracteur :
-- son corps à côté des objets, et du bord du champ aussi si mode.body ; sinon pas plus près du bord qu'au premier tour
-- (à une demi-largeur de travail : le corps y passe déjà le long du champ) ;
-- renvoie true, ou false et le point bloquant ; all : va au bout et renvoie la plus petite distance (négative : dehors)
function T:innerWayFree(g, pts, track, mode, all)
    local low = math.huge
    for n, list in ipairs({ pts, track }) do
        local half = n == 2 and mode.body and g.body or g.width / 2
        local pad = n == 2 and g.body - half or 0
        local need = half - (n == 1 and mode.tol or 0) -- tolérance : l'outil seul
        local hot = not all and g.hot or nil -- bord qui a bloqué l'essai d'avant : regardé d'abord, seul
        for pass = hot ~= nil and 1 or 2, 2 do
            local floor = nil -- place exigée : celle du départ tant que la machine n'a pas eu toute la place une fois
            for k, c in ipairs(list) do
                local d, at
                if pass == 1 and k > 1 then
                    d, at = FPPlanGeometry.distToSegment(c.x, c.z, hot[1], hot[2]), hot
                else
                    d, at = innerClear(g, c.x, c.z, pad)
                end
                if (all or k == 1) and g.contour ~= nil and not FPPlanGeometry.inside(g.contour, c.x, c.z) then
                    d = -d
                end
                if d >= need then
                    floor = need
                elseif floor == nil then
                    floor = math.min(need, d - T.INNER_START_LESS)
                end
                if not all and d < floor then
                    g.hot = at
                    return false, c
                end
                low = math.min(low, d)
            end
        end
    end
    return true, nil, low
end

-- arc (sens a), droite, arc (sens c) au rayon R, en avant, de la pose 0 à la pose 1 ; sens 1 = vers la gauche ;
-- renvoie { arc1, droite, arc2, h0, cap de la droite, sens... } ou nil
local function forwardPath(x0, z0, h0x, h0z, x1, z1, h1x, h1z, R, a, c)
    local l0x, l0z = F.left(h0x, h0z)
    local l1x, l1z = F.left(h1x, h1z)
    local sg = (h0x * l0z - h0z * l0x) >= 0 and 1 or -1
    local ax, az = x0 + l0x * a * R, z0 + l0z * a * R
    local bx, bz = x1 + l1x * c * R, z1 + l1z * c * R
    local dx, dz = bx - ax, bz - az
    local D = math.sqrt(dx * dx + dz * dz)
    if D < 0.01 or (a ~= c and D < 2 * R) then
        return nil
    end
    local ph, len = math.atan2(dz, dx), D
    if a ~= c then
        ph = ph + a * sg * math.asin(2 * R / D)
        len = math.sqrt(D * D - 4 * R * R)
    end
    local t0, t1 = math.atan2(h0z, h0x), math.atan2(h1z, h1x)
    local function turn(from, to, s)
        local t = ((to - from) * s) % (2 * math.pi)
        return t > 2 * math.pi - 0.002 and 0 or t
    end
    local q = { a = a * sg, c = c * sg, t0 = t0, ph = ph, len = len, R = R, x0 = x0, z0 = z0 }
    q.a1, q.a2 = turn(t0, ph, q.a), turn(ph, t1, q.c)
    return q
end

local function forwardPoints(q, step)
    local pts = {}
    local x, z = q.x0, q.z0
    local function arc(t, s, total)
        local cx, cz = x - s * q.R * math.sin(t), z + s * q.R * math.cos(t)
        local n = math.max(1, math.ceil(q.R * total / step))
        for k = 1, n do
            local h = t + s * total * k / n
            x, z = cx + s * q.R * math.sin(h), cz - s * q.R * math.cos(h)
            pts[#pts + 1] = { x = x, z = z }
        end
    end
    pts[1] = { x = x, z = z }
    if q.a1 > 0.001 then
        arc(q.t0, q.a, q.a1)
    end
    if q.len > 0.05 then
        local n = math.max(1, math.ceil(q.len / step))
        local sx, sz = x, z
        for k = 1, n do
            x, z = sx + math.cos(q.ph) * q.len * k / n, sz + math.sin(q.ph) * q.len * k / n
            pts[#pts + 1] = { x = x, z = z }
        end
    end
    if q.a2 > 0.001 then
        arc(q.ph, q.c, q.a2)
    end
    return pts
end

-- virages directs possibles du point s de l'outil (sens de marche hx, hz ; cap du tracteur thx, thz) au côté suivant,
-- ajoutés à list ; lost : m de ligne pas suivis avant l'angle ; k : repère de l'appelant
function T:innerDirects(g, list, s, lost, k)
    local maxA, maxS = math.rad(T.INNER_DIRECT_ARC), math.rad(T.INNER_DIRECT_SUM)
    for e = -T.INNER_DIRECT_EARLY, math.min(T.INNER_DIRECT_END, g.sideLen - T.ANGLE_AFTER), T.INNER_DIRECT_GRID do
        for m = 0, 4 * #T.INNER_WIDER - 1 do
            local a, c = m % 2 == 0 and 1 or -1, m % 4 < 2 and 1 or -1
            local R = g.R * T.INNER_WIDER[math.floor(m / 4) + 1]
            local q = forwardPath(s.x, s.z, s.hx, s.hz, g.b.x + g.vx * e, g.b.z + g.vz * e, g.vx, g.vz, R, a, c)
            if q ~= nil and q.a1 <= maxA and q.a2 <= maxA and q.a1 + q.a2 <= maxS then
                q.e, q.k, q.thx, q.thz = e, k, s.thx, s.thz
                q.cost = lost + math.max(0, e) + 0.5 * (R * (q.a1 + q.a2) + q.len)
                list[#list + 1] = q
            end
        end
    end
end

-- premier virage direct libre, du meilleur au moins bon, sinon nil ; least : celui qui reste le plus loin des bords
function T:innerBestDirect(g, list, mode, least)
    table.sort(list, function(p, q)
        return p.cost < q.cost
    end)
    local best = nil
    for i = 1, math.min(#list, T.INNER_DIRECT_TRIES) do
        local q = list[i]
        local free, low = false, -math.huge
        for fine = 2, 1, -1 do
            free, low = false, -math.huge
            if fine == 1 or q.crab == nil or q.crab <= g.maxCrab + mode.crab then
                local pts = forwardPoints(q, T.INNER_DIRECT_STEP * fine)
                local track, crab = innerTrack(g, pts, q.thx, q.thz, T.INNER_DIRECT_STEP * fine)
                q.crab = crab
                if crab <= g.maxCrab + mode.crab then
                    free, _, low = self:innerWayFree(g, pts, track, mode, least)
                end
            end
            if not free or least then
                break
            end
        end
        if least then
            -- pas de place : celui qui reste le plus loin du bord et des objets
            if low > (best ~= nil and best.low + 0.2 or -math.huge) then
                q.low, best = low, q
            end
        elseif free then
            return q
        end
    end
    return best
end

-- cap du tracteur (fm derrière l'outil) en chaque point d'une ligne suivie par l'outil, dans le sens de marche
local function tractorHeadings(line, fm, hx, hz)
    local track = tractorTrack(line, fm, hx, hz)
    for k, p in ipairs(line) do
        p.thx, p.thz = F.norm(p.x - track[k].x, p.z - track[k].z)
    end
end

-- géométrie de l'angle, longueur du côté suivant et distance outil -> tracteur
function T:innerAt(b0, b1, radar)
    local g = self:innerCornerGeom(b0, b1)
    if g == nil or FPPlanGeometry == nil or FPPlanGeometry.distToSegment == nil then
        return nil
    end
    local px, pz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    if ox == nil then
        return nil
    end
    g.fm = math.max(1, math.sqrt((ox - px) ^ 2 + (oz - pz) ^ 2))
    g.maxCrab = math.atan(g.fm / g.R)
    g.sideLen = 0
    for k = g.ni, math.min(#self.wps, g.ni + 60) do
        local w = self.wps[k]
        if w.reverse or F.isManeuverPoint(w) then
            break
        end
        -- côté suivant : tant qu'il reste sur la droite de l'angle (1 m d'écart au plus)
        if math.abs((w.x - g.b.x) * -g.vz + (w.z - g.b.z) * g.vx) > 1 then
            break
        end
        g.sideLen = (w.x - g.b.x) * g.vx + (w.z - g.b.z) * g.vz
        if g.sideLen > T.INNER_DIRECT_END + 2 * g.fm then
            break
        end
    end
    g.body = self:innerBodyHalf(g.width)
    self:innerView(g, radar)
    return g
end

-- point du plan après e m du côté suivant (suite du plan) et points jusqu'à lui ajoutés à pts
function T:innerJoin(g, e, pts)
    for k = g.ni, math.min(#self.wps, g.ni + 60) do
        local w = self.wps[k]
        if w.reverse or F.isManeuverPoint(w) then
            break
        end
        local s = (w.x - g.b.x) * g.vx + (w.z - g.b.z) * g.vz
        if s >= math.max(0, e) + T.ANGLE_AFTER then
            local d = e + T.ANGLE_STEP
            while d < s do
                pts[#pts + 1] = { x = g.b.x + g.vx * d, z = g.b.z + g.vz * d }
                d = d + T.ANGLE_STEP
            end
            return k
        end
    end
    return nil
end

-- point du plan où quitter la ligne : biais d'1 largeur, puis de 2, puis virage direct ; from : pas avant ce point
function T:innerStart(b0, b1, from, lanesOnly)
    self.innerPick = self.innerPick or {}
    local pick = self.innerPick[b0]
    if pick ~= nil and from == nil then
        return pick.k or nil
    end
    local g = self:innerAt(b0, b1, false)
    if g == nil then
        return nil
    end
    local spots = {}
    local back = 0
    for k = b0 - 1, math.max(2, (from or 0) + 1, b0 - T.INNER_SEARCH), -1 do
        local w, wp, nx = self.wps[k], self.wps[k - 1], self.wps[k + 1]
        if w == nil or wp == nil or w.reverse or F.isManeuverPoint(w) or w.ring ~= g.b.ring then
            break
        end
        if k < b0 - 1 then
            back = back + math.sqrt((nx.x - w.x) ^ 2 + (nx.z - w.z) ^ 2)
        end
        if back > T.INNER_BACK then
            break
        end
        local hx, hz = F.norm(w.x - wp.x, w.z - wp.z)
        if hx ~= 0 or hz ~= 0 then
            spots[#spots + 1] = { k = k, back = back, x = w.x, z = w.z, hx = hx, hz = hz }
        end
    end
    local line = {}
    for k = #spots, 1, -1 do
        line[#line + 1] = spots[k]
    end
    if #line > 0 then
        tractorHeadings(line, g.fm, line[1].hx, line[1].hz)
    end
    local found = nil
    local modes = innerModes(self)
    for i = 1, #modes * #T.INNER_LANES do
        local lane = T.INNER_LANES[(i - 1) % #T.INNER_LANES + 1]
        local mode = modes[math.ceil(i / #T.INNER_LANES)]
        for _, s in ipairs(spots) do
            local pts = self:innerCornerPath(g, s.x, s.z, s.hx, s.hz, lane)
            if pts ~= nil and self:innerCornerPath(g, s.x + s.hx * T.INNER_MARGIN, s.z + s.hz * T.INNER_MARGIN, s.hx, s.hz, lane) ~= nil
                and self:innerWayFree(g, pts, (innerTrack(g, pts, s.thx, s.thz)), mode) then
                found = { k = s.k, lane = lane, spot = s }
                break
            end
        end
        if found ~= nil then
            break
        end
    end
    if found == nil and not lanesOnly then
        local list = {}
        for _, s in ipairs(spots) do
            if s.back <= T.INNER_DIRECT_BACK then
                self:innerDirects(g, list, s, s.back, s)
            end
        end
        for _, mode in ipairs(modes) do
            local q = self:innerBestDirect(g, list, mode)
            if q ~= nil then
                found = { k = q.k.k, direct = true, spot = q.k }
                break
            end
        end
    end
    if from == nil then
        self.innerPick[b0] = found or { k = false }
        log("%s : angle rentrant (point %d) : %s", self:name(), b0 - 1, found == nil and "pas de départ libre avant l'angle, virage direct cherché à l'angle"
            or string.format("départ au point %d, %s", found.k, found.lane ~= nil and string.format("biais de %d largeur(s)", found.lane) or "pas la place pour le biais, virage direct"))
    end
    return found ~= nil and found.k or nil
end

-- virage depuis la pose de l'outil p (sens de marche hx, hz ; cap du tracteur thx, thz) : biais d'1 largeur, puis de 2 (si
-- lanes), puis virage direct ; least : au plus loin des bords et des objets quand rien n'est libre ;
-- renvoie points, suite du plan, texte, sinon nil
function T:innerChoose(g, p, name, lanes, least)
    local modes = innerModes(self)
    for i = 1, lanes and not least and #modes * #T.INNER_LANES or 0 do
        local lane = T.INNER_LANES[(i - 1) % #T.INNER_LANES + 1]
        local pts, join, info = self:innerCornerPath(g, p.x, p.z, p.thx, p.thz, lane, T.INNER_LAUNCH_KINK)
        local why = tostring(join)
        if pts ~= nil then
            local track, crab = innerTrack(g, pts, p.thx, p.thz)
            local free, at = self:innerWayFree(g, pts, track, modes[math.ceil(i / #T.INNER_LANES)])
            if free then
                return pts, join, string.format("biais de %d largeur(s) (%.1f m, %.0f° au départ), virage de %.0f° au rayon %.1f m, tracteur à %.0f° du chemin au plus",
                    lane, info.diag, info.kink, info.arc, g.R, math.deg(crab))
            end
            why = string.format("hors du champ ou obstacle vers (%.1f, %.1f)", at.x, at.z)
        end
        log("%s : biais de %d largeur(s) impossible : %s", name, lane, why)
    end
    local list = {}
    self:innerDirects(g, list, p, 0, nil)
    local q, note = nil, ""
    if least then
        q = self:innerBestDirect(g, list, modes[#modes], true)
        if q ~= nil and q.low < g.width / 2 - T.INNER_LEAST then
            q = nil
        end
        note = q ~= nil and string.format(", au plus près %.1f m du bord ou d'un objet", q.low) or ""
    else
        for _, mode in ipairs(modes) do
            q = q or self:innerBestDirect(g, list, mode)
        end
    end
    if q == nil then
        return nil
    end
    local pts = forwardPoints(q, T.ANGLE_STEP)
    local join = self:innerJoin(g, q.e, pts)
    if join == nil then
        return nil
    end
    return pts, join, string.format("virage direct (%.0f° puis %.0f° au rayon %.1f m, droite %.1f m, côté suivant repris à %.1f m, tracteur à %.0f° du chemin au plus)%s",
        math.deg(q.a1), math.deg(q.a2), q.R, q.len, q.e, math.deg(q.crab), note)
end

-- machine relancée trop près de l'angle, rien de libre en avant d'ici : recul dans la ligne du plan (déjà passée) jusqu'au
-- départ trouvé par innerStart ; renvoie les points du tracteur, sinon nil
function T:innerBackUp(b0, g, spot, px, pz, s0)
    local from, to = g.fm - s0, spot.back + g.fm
    if to - from < 1 then
        return nil
    end
    local pts = { { x = px, z = pz } }
    local d, next = 0, from + 1
    for k = b0 - 2, 2, -1 do
        local w, nx = self.wps[k], self.wps[k + 1]
        if w.reverse or F.isManeuverPoint(w) or w.ring ~= g.b.ring then
            return nil
        end
        local dd = math.sqrt((nx.x - w.x) ^ 2 + (nx.z - w.z) ^ 2)
        while dd > 0.01 and next <= d + dd do
            local t = (next - d) / dd
            local x, z = nx.x + (w.x - nx.x) * t, nx.z + (w.z - nx.z) * t
            if not self:innerFree(x, z) then
                return nil
            end
            pts[#pts + 1] = { x = x, z = z }
            if next >= to then
                return pts
            end
            next = math.min(to, next + 1)
        end
        d = d + dd
    end
    return nil
end

-- manœuvre lancée depuis la pose de l'outil ; atCorner : au repère de l'angle (rien de lancé avant)
function T:innerLaunch(b0, b1, atCorner)
    local g = self:innerAt(b0, b1, true)
    if g == nil then
        return false
    end
    local px, pz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    local hx, hz = F.norm(ox - px, oz - pz)
    local s0 = (ox - g.b.x) * g.ux + (oz - g.b.z) * g.uz
    if atCorner and (self.innerPick == nil or self.innerPick[b0] == nil) then
        self:innerStart(b0, b1)
    end
    local pick = self.innerPick ~= nil and self.innerPick[b0] or {}
    -- sens de marche de l'outil : la ligne du plan ; cap du tracteur : le vrai
    local p = { x = ox, z = oz, hx = g.ux, hz = g.uz, thx = hx, thz = hz }
    if not atCorner and pick.spot ~= nil then
        p.hx, p.hz = pick.spot.hx, pick.spot.hz
    end
    local name = string.format("%s : angle rentrant (point %d)", self:name(), b0 - 1)
    local pts, join, txt = self:innerChoose(g, p, name, not atCorner and not pick.direct, false)
    local back = nil
    if pts == nil and pick.spot ~= nil then
        back = self:innerBackUp(b0, g, pick.spot, px, pz, s0)
        if back ~= nil then
            pts, join, txt = self:innerChoose(g, pick.spot, name, not pick.direct, false)
        end
    end
    if pts == nil then
        back = nil
        local _, strict = innerModes(self)
        if atCorner and not strict then
            pts, join, txt = self:innerChoose(g, p, name, false, true)
        end
    end
    if pts == nil then
        log("%s : aucun virage en avant possible d'ici (%.1f m avant l'angle)", name, -s0)
        return false
    end
    local legs = {}
    if back ~= nil then
        local l = self:virtualLeg(back, true, "tractor", "angle rentrant : recul", F.REVERSE_SPEED, true)
        l.angleDown = true -- outil rebaissé au bout du recul
        legs[1] = l
        txt = string.format("recul de %.1f m dans la ligne, puis ", pick.spot.back + s0) .. txt
    end
    local l = self:virtualLeg(pts, false, "tool", "angle rentrant", F.TURN_SPEED, false)
    l.workDown = true
    l.innerTurn = true -- garde-fou de FieldWorkTask.lua
    legs[#legs + 1] = l
    if back == nil and self.toolCmd ~= "down" then
        self:toolDown("angle rentrant", b0 - 1)
    end
    self.stats.maneuvers = self.stats.maneuvers + 1
    self.leg = nil
    self.queue = legs
    self.joinIdx = join
    self.obs = nil
    self:setState("manoeuvre")
    log("%s, %.0f° : %s, départ %.1f m avant l'angle, suite du plan au point %d", name, math.deg(math.acos(F.clamp(g.cosT, -1, 1))), txt,
        back ~= nil and pick.spot.back or -s0, join)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTour] %s : %s, depart %.1f m, suite %d", name, txt, -s0, join))
    end
    return true
end

-- reprise du nettoyage d'un angle saillant suivi d'un côté court et d'un angle rentrant : si le biais ne peut pas partir
-- après la reprise (point join), un seul virage en S de la ligne d'avant au côté d'après ; P, refAt : ligne d'avant
-- (s m avant l'angle) ; Lb : départ des passes ; renvoie points de la reprise et suite du plan, sinon nil
function T:innerReprise(ni, join, Lb, P, refAt)
    local b0 = nil
    for k = ni, math.min(#self.wps, join + 40) do
        if F.isManeuverPoint(self.wps[k]) then
            b0 = k
            break
        end
    end
    if b0 == nil or not self.wps[b0].liveTurn then
        return nil
    end
    local b1 = b0
    while b1 < #self.wps and F.isManeuverPoint(self.wps[b1 + 1]) do
        b1 = b1 + 1
    end
    local g = self:innerAt(b0, b1, true)
    if g == nil or self:innerStart(b0, b1, join, true) ~= nil then
        return nil
    end
    local line = {}
    local s = -Lb
    while s < 0.01 do
        local p = P(s, 0)
        p.s = s
        local _, _, hx, hz = refAt(s)
        p.hx, p.hz = hx, hz
        line[#line + 1] = p
        s = s + 1
    end
    -- le tracteur est sur la ligne du plan, derrière l'outil, au bout du recul de la passe 2
    local t0 = P(-(Lb + g.fm), 0)
    local t0x, t0z = F.norm(line[1].x - t0.x, line[1].z - t0.z)
    tractorHeadings(line, g.fm, t0x, t0z)
    local list = {}
    for _, p in ipairs(line) do
        if p.s >= T.INNER_S_AFTER - Lb then -- la machine se remet d'abord dans l'axe après le recul
            self:innerDirects(g, list, p, 0, -p.s) -- ligne d'avant déjà faite par la passe 1 : rien de perdu à partir tôt
        end
    end
    local q = nil
    for _, mode in ipairs(innerModes(self)) do
        q = q or self:innerBestDirect(g, list, mode)
    end
    if q == nil then
        log("%s : nettoyage de l'angle : côté suivant court puis angle rentrant (point %d) : pas de virage en S libre", self:name(), b0 - 1)
        return nil
    end
    local pts = {}
    s = -Lb
    while s < -q.k do
        pts[#pts + 1] = P(s, 0)
        s = s + T.ANGLE_STEP
    end
    for _, p in ipairs(forwardPoints(q, T.ANGLE_STEP)) do
        pts[#pts + 1] = p
    end
    local j = self:innerJoin(g, q.e, pts)
    if j == nil then
        return nil
    end
    log("%s : nettoyage de l'angle : côté suivant court puis angle rentrant (point %d) : reprise en S, départ %.1f m avant l'angle, %.0f° puis %.0f° au rayon %.1f m, droite %.1f m, côté d'après repris à %.1f m, tracteur à %.0f° du chemin au plus",
        self:name(), b0 - 1, q.k, math.deg(q.a1), math.deg(q.a2), q.R, q.len, q.e, math.deg(q.crab))
    return pts, j
end
-- [FP-FIN arracheuse-angle-rentrant-direct]

-- lancé au départ (coupe vers Lb avant l'angle) : écart en biais, grand virage, suite du plan ; true si lancé
function T:innerCornerSwing(b0, b1)
    if self.liveAngleAt ~= nil and self:liveAngleAt(b0) then -- [FP angles-toutes-machines] FieldWorkTaskAngles.lua
        return self:liveAngleGo(b0, b1)
    end
    if self:innerLong() then -- [FP arracheuse-angle-rentrant-direct]
        return self:innerLaunch(b0, b1)
    end
    local g = self:innerCornerGeom(b0, b1)
    if g == nil then
        return false
    end
    local tool = self.io.mainTool
    if tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return false
    end
    local okM, ml, mr = pcall(tool.getAIMarkers, tool)
    if not okM or ml == nil or mr == nil then
        return false
    end
    local b, ux, uz, ix, iz, vx, vz, R = g.b, g.ux, g.uz, g.ix, g.iz, g.vx, g.vz, g.R
    local px, pz = self.io:tractorPose()
    local lxm, _, lzm = getWorldTranslation(ml)
    local rxm, _, rzm = getWorldTranslation(mr)
    local fx, fz = (lxm + rxm) / 2, (lzm + rzm) / 2
    local fm = math.max(1, (fx - px) * ux + (fz - pz) * uz)
    local half = g.width / 2
    local s0 = (fx - b.x) * ux + (fz - b.z) * uz
    local l0 = (fx - b.x) * ix + (fz - b.z) * iz
    local function P(s, l)
        return { x = b.x + ux * s + ix * l, z = b.z + uz * s + iz * l }
    end
-- [FP-DEBUT arracheuse-angle-rentrant-biais]
    local hx, hz = F.norm(fx - px, fz - pz)
    local why = "pas essayé"
    for _, lane in ipairs(T.INNER_LANES) do
        local pts, join, info = self:innerCornerPath(g, fx, fz, hx, hz, lane)
        if pts == nil then
            why = string.format("écart de %d largeur(s) : %s", lane, tostring(join))
            log("%s : angle rentrant (point %d) : %s, essai suivant", self:name(), b0 - 1, why)
        else
            local track = tractorTrack(pts, fm, hx, hz)
            local free, at = self:innerPathFree(pts, track, half)
            if not free then
                why = string.format("écart de %d largeur(s) : virage hors du champ ou dans un obstacle vers (%.1f, %.1f)", lane, at.x, at.z)
                log("%s : angle rentrant (point %d) : %s, essai suivant", self:name(), b0 - 1, why)
            else
-- [FP-DEBUT arracheuse-angle-sans-coupure]
                local l = self:virtualLeg(pts, false, "tool", "angle rentrant", F.TURN_SPEED, false)
-- [FP-FIN arracheuse-angle-sans-coupure]
                l.workDown = true
                if self.toolCmd ~= "down" then
                    self:toolDown("angle rentrant", b0 - 1)
                end
                self.stats.maneuvers = self.stats.maneuvers + 1
                self.leg = nil
                self.queue = { l }
                self.joinIdx = join
                self.obs = nil
                self:setState("manoeuvre")
                log("%s : angle rentrant (point %d, %.0f°) : départ %.1f m avant l'angle (coupe à %.1f m de la ligne, longueur machine %s m), biais %.1f m (%.0f° au départ), bas du virage à %d largeur(s) (%.1f m), virage %.0f° au rayon %.1f m, suite du plan au point %d, sans recul",
                    self:name(), b0 - 1, math.deg(math.acos(F.clamp(g.cosT, -1, 1))), -s0, l0, tostring(g.len), info.diag, info.kink, lane, info.off, info.arc, R, join)
                if ADTraces ~= nil and ADTraces.add ~= nil then
                    ADTraces.add(string.format("[AD-DemiTour] %s : angle rentrant point %d : depart %.1f m, biais %.1f m, ecart %d (%.1f m), virage %.0f, R %.1f, suite %d",
                        self:name(), b0 - 1, -s0, info.diag, lane, info.off, info.arc, R, join))
                end
                return true
            end
        end
    end
-- [FP-FIN arracheuse-angle-rentrant-biais]
    log("%s : angle rentrant (point %d) : %s, passe jusqu'à l'angle comme avant", self:name(), b0 - 1, why)
    return false
end
-- [FP-FIN arracheuse-angle-rentrant]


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

-- [FP-DEBUT arracheuse-coin-cap-cible]
-- (17/12, champ 56, coin 636-655 du 1er tour) le point qui suit une manœuvre invalide peut être un petit raccord
-- (1,6 m vers l'est) qui ne suit pas la passe (vers le sud-sud-est) : le coin recalculé visait ce cap et faisait
-- une boucle. Point visé = premier point dont le morceau suivant suit le sens de la passe sur les mètres d'après.
T.TARGET_STRAY_LEN = 2.5            -- m : morceau plus court = raccord possible
T.TARGET_AHEAD = 6.0                -- m : longueur de passe qui donne son sens
T.TARGET_STRAY_ANG = math.rad(35)   -- écart de cap au-delà duquel le raccord est sauté
T.TARGET_SKIP_MAX = 3

function T:steadyTarget(L)
    local wps = self.wps
    local L0 = L
    for _ = 1, T.TARGET_SKIP_MAX do
        local a, b = wps[L], wps[L + 1]
        if a == nil or b == nil or b.invalid or b.maneuver ~= nil and b.maneuver ~= a.maneuver then
            break
        end
        local sl = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        if sl >= T.TARGET_STRAY_LEN or sl < 1e-6 then
            break
        end
        local k = L + 1
        while wps[k + 1] ~= nil and sqrt((wps[k].x - b.x) ^ 2 + (wps[k].z - b.z) ^ 2) < T.TARGET_AHEAD do
            k = k + 1
        end
        local c = wps[k]
        local dl = sqrt((c.x - b.x) ^ 2 + (c.z - b.z) ^ 2)
        if dl < T.TARGET_AHEAD * 0.5 then
            break
        end
        local ang = abs(F.angle((b.x - a.x) / sl, (b.z - a.z) / sl, (c.x - b.x) / dl, (c.z - b.z) / dl))
        if ang <= T.TARGET_STRAY_ANG then
            break
        end
        L = L + 1
    end
    if L ~= L0 then
        log("%s : après la manœuvre invalide, point %d sauté (raccord de %.1f m hors du sens de la passe) : coin recalculé vers le point %d",
            self:name(), L0, sqrt((wps[L0 + 1].x - wps[L0].x) ^ 2 + (wps[L0 + 1].z - wps[L0].z) ^ 2), L)
    end
    return L
end
-- [FP-FIN arracheuse-coin-cap-cible]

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
    local L = self:steadyTarget(ob.invalid.b1 + 1)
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
    if self:angleDirect() then -- [FP arracheuse-angle-recul-place]
        return
    end
    ob.tries = ob.tries + 1
    if self.toolCmd == "down" then
        self:toolUp("obstacle fixe", self.idx)
    end
    -- [FP arracheuse-demi-tour-equerre] obstacle fixe pendant le demi-tour de l'arracheuse : suite recalculée sur place
    if self.leg ~= nil and self.leg.hand ~= nil and self.rootKReplan ~= nil and self:rootKReplan(ob) then
        return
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
    elseif not vine and not ctx.rootTurn and self.turnBest ~= nil then -- [FP angles-toutes-machines] réglages et radar
        local used, free
        ok, cand, why, used, free = self:turnBest(ctx, L)
        if ok == "suite" then
            return true -- essai suivant à l'image suivante (FieldWorkTask:update -> T:turnCalcStep)
        end
        ctx, self.turnFieldOff = used, free or nil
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
    local fieldOff = self.turnFieldOff -- [FP angles-toutes-machines] limité au champ : pas contrôlé pour cette manœuvre
    self.turnFieldOff = nil
    -- jamais hors du champ (et de sa bordure permise)
    if self.io.onField ~= nil and not fieldOff then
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
            legs[#legs].fieldOff = fieldOff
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
    -- [FP-DEBUT alerte-vraiment-bloque] (24/12) message au joueur seulement quand la machine est vraiment bloquée :
    -- BLOCK_TRIES essais de suite sans avoir bougé de BLOCK_MOVE m ; avant : « Calcul en cours pour dégagement »
    local bx, bz = self.io:tractorPose()
    local at = self.blockedAtPos
    if at ~= nil and bx ~= nil and (bx - at.x) ^ 2 + (bz - at.z) ^ 2 < T.BLOCK_MOVE ^ 2 then
        self.blockStill = (self.blockStill or 1) + 1
    else
        self.blockStill = 1
        self.blockedAtPos = bx ~= nil and { x = bx, z = bz } or nil
    end
    self.blockedReal = self.blockStill >= T.BLOCK_TRIES
    -- [FP-FIN alerte-vraiment-bloque]
    self:setState(ob.inTurn and "obstacle_demi_tour" or "bloque")
    log("%s : %s : reste sur place, nouvel essai dans %.0f s (essai %d sans bouger%s)", self:name(), reason, T.RETRY / 1000,
        self.blockStill, self.blockedReal and ", alerte" or ", pas d'alerte")
    -- rappel en dernier : le mode peut arrêter la tâche depuis ce rappel
    if self.opts.onBlocked ~= nil and self.blockedReal then
        self.opts.onBlocked(self.vehicle, reason)
    end
end

-- [FP-DEBUT arracheuse-demi-tour-equerre]
-- Arracheuse (machine longue, arracheur loin devant) : demi-tour de bout de ligne dans la fourrière, comme à la main :
-- 1) sortie du rang, avance braquée à fond jusqu'à être alignée le long du bord (cap ~90° du rang) ;
-- 2) avance ou recul droit le long du bord jusqu'au point d'où le recul braqué finit dans l'axe du rang suivant ;
-- 3) recul braqué (rayon recalculé à chaque image) jusqu'à être droite dans l'axe du rang suivant ;
-- 4) si l'arracheur a passé le début du rang : recul droit dans l'axe ;
-- 5) outil baissé machine droite, entrée tout droit ; le suivi du rang reprend la main une fois dans le rang.
-- La fourrière de l'arracheuse a 6 tours (FPPlanPreview.ROOT_HEADLANDS) : la machine sans l'arracheur tient droite
-- dedans. Tout est choisi sur place (machine à l'arrêt au bout du rang) en simulant la machine : machine entière sur le
-- champ et jamais sur la culture pas encore arrachée (sauf le rang où elle entre). Si les essais habituels ne tiennent
-- pas : essais larges (droite avant ou arrière d'abord, virage d'un côté ou de l'autre, caps et rayons variés), puis
-- demi-tour en deux temps (arrêt avant l'obstacle connu ou le bord, suite recalculée là). Obstacle fixe vu par le
-- capteur avant ou arrière pendant le demi-tour (obstacleRecalc) : zone posée au point touché, suite recalculée depuis
-- où elle est (E_REPLAN_MAX fois au plus). Sans solution : demi-tour du catalogue depuis où elle est. Tant qu'elle
-- n'est pas droite et avancée dans son rang : aucune benne (fpRootTurn).
T.KT_ON = true
T.Y_DS = 0.4                 -- m : pas de la simulation
T.Y_LA = 1.5                 -- m : visée de l'arracheur sur l'axe du rang (entrée)
T.E_T1 = { 90, 100, 80, 110 } -- degrés essayés pour le 1er virage, côté du rang suivant (90 = le long du bord)
T.E_FWD_K = { 1.3, 1.15, 1 }  -- virage avant pris plus large que le braquage maxi quand la place le permet (le plus large d'abord)
T.E_PRE_MAX = 14             -- m : avance droite au plus avant le 1er virage
T.E_PRE_ADD = { 0, 0.5, 1, 2, 3, 4.5 } -- m ajoutés à l'avance qui finit l'arracheur juste avant le rang
T.E_RHO = 1.15               -- recul braqué prévu à 1,15 x le rayon mini (marge si la machine braque moins que prévu)
T.E_RHO_TRY = { 1.05, 1.15, 1.3, 1.5, 1.75 } -- après le virage (rayon réel mesuré) : rayons de recul essayés
T.E_GAP = 0.5                -- m : arracheur arrêté à 0,5 m avant le début du rang
T.E_REV_MAX = 30             -- m : recul braqué au plus
T.E_BACK_MAX = 15            -- m : recul droit au plus
T.E_FREEZE = math.rad(10)    -- recul braqué : braquage gardé sous 10° de l'axe
T.E_DONE = math.rad(1)       -- virage / recul fini à 1° du cap visé
T.E_MARGIN = 0.5             -- m : marge du calcul autour de la machine (bord du champ, obstacles)
T.E_MARGIN_LATE = 0.25       -- m : marge du recalcul après le virage (pose et rayon réels connus)
T.E_REPLAN_MAX = 5           -- recalculs du demi-tour après un obstacle fixe, au plus
T.E_PREFIX_BACK = 1.0        -- m : arrêt avant un obstacle connu, pour un demi-tour en deux temps
T.E_ZONE_R = 0.5             -- m : zone d'un obstacle du champ, au-delà de son rayon (voir yZoneList)
T.E_HIT_PUSH = 0.5           -- m : centre de la zone du point touché, poussé derrière ce point
T.E_HIT_R = 1.0              -- m : rayon de cette zone (de 0,5 m devant le point touché à 1,5 m derrière)
T.E_REPLAN_PSI_MIN = 3       -- ° : machine presque dans l'axe : pas de recalcul ici (catalogue)
T.E_REPLAN_CAP = { 120, 105, 90, 75, 60, 45, 35, 25 } -- ° de l'axe visés au bout du virage avant recalculé
T.E_REPLAN_RHO = { 1.05, 1.3, 1.75 } -- rayon du recul braqué recalculé / rayon mini
T.E_BROAD_FWDK = { 1 }       -- rayon du virage avant des essais larges / rayon mini
T.E_BROAD_ADD = { 0, 2, 4.5 } -- m ajoutés à l'avance calculée, essais larges
T.E_BROAD_AFTER = 40         -- essais larges encore faits après le 1er qui tient, puis le meilleur est pris
T.E_REPLAN_PER_FRAME = 2     -- essais par image au recalcul (machine arrêtée, petits PC)
T.E_PLAN_BUDGET_MS = 6       -- ms de calcul par image au plus, machine arrêtée (essais enchaînés dans ce temps)
T.E_PLAN_MAX_PER_FRAME = 40  -- essais par image au plus
T.E_LAT_OK = 0.05            -- m : avance le long du bord finie quand le recul est prévu à 5 cm de l'axe
T.Y_REAR = 7                 -- m au moins : arrière de la machine derrière le point de conduite
T.Y_HALF = 1.6               -- m au moins : demi-largeur de la machine
T.Y_WHEEL_IN = 0.3           -- m : milieu des roues à 0,3 m en dedans du bord de la machine
T.Y_AXLE_BACK = 1.5          -- m : essieu arrière à 1,5 m en avant de l'arrière de la machine
T.Y_IN = 10                  -- m d'arracheur dans le rang avant de rendre la main au suivi du rang
T.Y_IN_MAX = 25              -- m : main rendue au plus tard
T.Y_IN_FAST = 3              -- m : main rendue dès 3 m si outil au travail et machine bien dans l'axe
T.Y_IN_ROW = 0.3             -- m : milieu des repères à ça après le début du rang du plan : main rendue aussi (mêmes conditions)
T.Y_ALIGN_FAST = math.rad(2) -- ° : machine à 2° de l'axe au plus pour la main rendue tôt
T.Y_LAT_FAST = 0.10          -- m : milieu de la zone de travail à 10 cm de l'axe au plus pour la main rendue tôt
T.Y_ALIGN = math.rad(5)      -- machine dans l'axe à 5° près pour rendre la main
T.Y_SLOW = math.rad(15)      -- dernier bout du virage au pas
T.Y_FWD_KMH = 5
T.Y_SLOW_KMH = 2
T.Y_REV_KMH = 3
T.Y_IN_KMH = 3
T.Y_LOWER_LEAD = 0.5         -- m : baisse commandée quand l'avant de la zone de travail est à 0,5 m du début du rang
T.Y_LOST = 1.5               -- m : zone de travail à plus de 1,5 m de l'axe pendant l'entrée : abandon
T.Y_ROW_MARGIN = 0.6         -- m : rang où il entre = largeur de travail / 2 + ça (culture permise dedans)
T.KT_LAT_MAX = 15            -- m : rang suivant plus loin que ça sur le côté : pas de demi-tour dans la fourrière

-- simulation : repère plan (x, y = -z du jeu), cap « gauche positive » (F.heading)
local function yCopy(s)
    return { x = s.x, y = s.y, th = s.th }
end

local function yMove(s, d, k)
    s.th = s.th + d * k
    s.x = s.x + d * math.cos(s.th)
    s.y = s.y + d * math.sin(s.th)
end

-- point à d m devant le point de conduite, sur l'axe du rang suivant : a (0 = début du rang, + = dans le rang), écart
local function yRow(Y, s, d)
    d = d or Y.fc
    local dx = s.x + d * math.cos(s.th)
    local dy = s.y + d * math.sin(s.th)
    local rx, ry = dx - Y.sx, dy - Y.sy
    return rx * Y.ux + ry * Y.uy, -rx * Y.uy + ry * Y.ux, dx, dy
end

-- cap de la machine par rapport à l'axe du rang suivant (gauche positive)
local function yPsi(Y, s)
    return F.wrap(s.th - math.atan2(Y.uy, Y.ux))
end

-- braquage (-1..1, + = roues à gauche) qui mène le milieu de la zone de travail sur l'axe du rang
local function yFrac(Y, s)
    local a, _, dx, dy = yRow(Y, s)
    local tx, ty = Y.sx + Y.ux * (a + T.Y_LA), Y.sy + Y.uy * (a + T.Y_LA)
    local ang = F.clamp(F.wrap(math.atan2(ty - dy, tx - dx) - s.th), -1.4, 1.4)
    return F.clamp(math.tan(ang) / Y.fc * Y.R, -1, 1)
end

-- écart du point de conduite à l'axe à la fin d'un recul braqué au rayon rho jusqu'à être droite dans l'axe
local function eRevEnd(Y, s, rho)
    local _, e = yRow(Y, s, 0)
    local psi = yPsi(Y, s)
    local sg = psi >= 0 and 1 or -1
    return e - sg * rho * (1 - math.cos(psi)), psi, sg, e
end

-- enfoncement (m) de la machine (rectangle avant fm, arrière rear, demi-largeur half, marge mg) dans la zone z ;
-- <= 0 : dehors
local function yZonePen(Y, s, z, mg)
    local c, sn = math.cos(s.th), math.sin(s.th)
    local dx, dy = z.x - s.x, -z.z - s.y
    local a = dx * c + dy * sn
    local b = -dx * sn + dy * c
    local ea = math.max(0, a - ((Y.front or Y.fm) + mg), -(Y.rear + mg) - a)
    local eb = math.max(0, math.abs(b) - (Y.half + mg))
    return (z.radius or 1) - math.sqrt(ea * ea + eb * eb)
end
T.yZonePen = yZonePen

-- zones vues par ce demi-tour : celles du champ (sauf celles posées par un recalcul de ce demi-tour, remplacées par
-- la zone au point touché par le capteur, Y.hz)
-- Les zones du champ sont centrées sur le point touché avec la marge des autres calculs (ZONE_MARGIN) : ici rayon
-- ramené à E_ZONE_R au-delà de l'objet (la marge du calcul s'ajoute), sinon un arbre vu au demi-tour d'avant bouche
-- les suivants
local function yZoneList(Y)
    local t = {}
    Y.zd = Y.zd or {}
    for _, z in ipairs(Y.zones or {}) do
        if Y.skip == nil or not Y.skip[z] then
            local d = Y.zd[z]
            if d == nil then
                local r = (z.radius or 1) - (T.ZONE_MARGIN or 1.5) + T.E_ZONE_R
                d = { x = z.x, z = z.z, radius = math.max(T.E_ZONE_R, math.min(z.radius or 1, r)) }
                Y.zd[z] = d
            end
            t[#t + 1] = d
        end
    end
    for _, z in ipairs(Y.hz or {}) do
        t[#t + 1] = z
    end
    for _, z in ipairs(Y.rz or {}) do -- [FP arracheuse-demi-tour-radar] objets vus par le radar
        if not (Y.noEngin and z.kind == "engin") then -- [FP arracheuse-attend-engin] essai à blanc sans les engins
            t[#t + 1] = z
        end
    end
    return t
end

-- machine permise : coins de la machine (arracheur compris) sur le champ (contour, bordure permise, Strict compris,
-- marge mg du calcul), hors des obstacles vus (zones) ; roues jamais sur la culture pas encore arrachée (l'arracheur
-- levé passe au-dessus) ; permis : le couloir du rang qu'elle vient de finir (machine plus large que le rang) et, à
-- l'entrée (entering), le rang où elle entre ; sinon seulement son tout début
function T:yOk(Y, s, entering, mg)
    local io = self.io
    local c, sn = math.cos(s.th), math.sin(s.th)
    mg = mg or 0
    for _, off in ipairs({ Y.fieldFront or Y.front or Y.fm, 0, -Y.rear }) do
        for _, q in ipairs({ -Y.half, Y.half }) do
            local qm = q + (q > 0 and mg or -mg)
            local om = off < 0 and off - mg or off
            local xm, ym = s.x + om * c - qm * sn, s.y + om * sn + qm * c
            if io.onField ~= nil and not self:rootFieldFree(Y) and not io:onField(xm, -ym) then -- [FP arracheuse-demi-tour-fourriere]
                return false, "hors du champ"
            end
        end
    end
    -- obstacles connus : distance exacte du rectangle de la machine au cercle de la zone ; au départ d'un recalcul la
    -- machine peut déjà être dans la zone (arrêtée au capteur) : seulement refusé si elle s'y enfonce
    for _, z in ipairs(yZoneList(Y)) do
        local p0 = Y.pen0 ~= nil and Y.pen0[z] or -99
        local pen = yZonePen(Y, s, z, 0)
        if (p0 + mg > 0 and pen > p0 + 0.01) or (p0 + mg <= 0 and pen + mg > 0) then
            return false, "obstacle"
        end
    end
    -- roues : avant (point de conduite) et arrière, voie = largeur - T.Y_WHEEL_IN
    for _, off in ipairs({ 0, -Y.rearAxle }) do
        for _, q in ipairs({ -Y.half + T.Y_WHEEL_IN, Y.half - T.Y_WHEEL_IN }) do
            local x = s.x + off * c - q * sn
            local y = s.y + off * sn + q * c
            if io.pointAllowed ~= nil and not io:pointAllowed(x, -y) and not self:rootCropFree(Y, x, -y) then -- [FP arracheuse-demi-tour-fourriere]
                local rx, ry = x - Y.sx, y - Y.sy
                local a = rx * Y.ux + ry * Y.uy
                local lat = -rx * Y.uy + ry * Y.ux
                local inRow = a >= -0.5 and math.abs(lat) <= Y.rowHalf and (entering or a <= 0.3)
                local cx, cy = x - Y.cx, y - Y.cy
                local latc = -cx * Y.cuy + cy * Y.cux
                -- bord en biais : la culture d'à côté (que les roues chevauchent déjà le long du rang) finit plus loin
                local lim = Y.fm + 0.3 + (Y.dEnd or 0) * math.min(1, math.abs(latc) / math.max(1, math.abs(Y.latN or 3)))
                local inLane = cx * Y.cux + cy * Y.cuy <= lim and math.abs(latc) <= Y.half + 0.3
                if not inRow and not inLane then
                    return false, "culture"
                end
            end
        end
    end
    return true
end

-- un essai : avance droite pre, virage t1 vers side, droite le long du bord, recul braqué, recul droit, entrée.
-- Renvoie le plan (avec les tracés) ou nil, raison
-- c : { t1 = degrés du virage avant (0 : aucun), add = m ajoutés à l'avance calculée, side, fwdK = rayon du virage
-- avant / rayon mini, pre = avance (+) ou recul (-) droit imposé, from = pose de départ, rhoK = recul braqué / rayon mini }
function T:eSim(Y, c)
    local t1, side, from, rhoK = c.t1 or 0, c.side or Y.side, c.from, c.rhoK
    local Rf = Y.R * (c.fwdK or 1)
    local pre = c.pre or 0
    if c.pre == nil and from == nil then
        -- avance droite qui finit l'arracheur juste avant le début du rang (essai à blanc sans contrôle)
        local s0 = yCopy(Y.start)
        local th0 = s0.th
        while (s0.th - th0) * side < math.rad(t1) do
            yMove(s0, T.Y_DS, side / Rf)
        end
        local rho = Y.R * T.E_RHO
        local eEnd, psi = eRevEnd(Y, s0, rho)
        local sp = math.sin(psi)
        if math.abs(sp) < 0.3 then
            return nil, "cap"
        end
        yMove(s0, -eEnd / sp, 0)
        local _, psi2, sg = eRevEnd(Y, s0, rho)
        local n = 0
        while math.abs(psi2) > T.E_DONE and n < 200 do
            yMove(s0, -math.min(T.Y_DS, math.abs(psi2) * rho), sg / rho)
            psi2 = yPsi(Y, s0)
            n = n + 1
        end
        pre = math.max(0, yRow(Y, s0, Y.fk or Y.fm) + T.E_GAP + 0.2) + (c.add or 0)
        if pre > T.E_PRE_MAX + (Y.cropBack or 0) then -- [FP arracheuse-demi-tour-bord-biais] + recalage sur la culture
            return nil, "avance"
        end
    end
    local s = yCopy(from or Y.start)
    local paths = { efwd = {}, estr = {}, erev = {}, eback = {}, ein = {} }
    local dist = 0
    local function addPt(k)
        local t = paths[k]
        t[#t + 1] = { x = s.x, z = -s.y }
    end
    local function step(k, d, kk)
        yMove(s, d, kk)
        dist = dist + math.abs(d)
        addPt(k)
        return self:yOk(Y, s, k == "ein", c.mg or T.E_MARGIN)
    end
    addPt("efwd")
    -- c.stopAtZone : avance et virage simulés jusqu'à un obstacle connu ou le bord ; rend la pose E_PREFIX_BACK m avant
    local hist = {}
    local function prefix(why, preDone, th0)
        if not c.stopAtZone or (why ~= "obstacle" and why ~= "hors du champ") then
            return nil, why
        end
        local k = math.floor(T.E_PREFIX_BACK / T.Y_DS + 0.5)
        local hp = hist[#hist - k]
        if hp == nil then
            return nil, why
        end
        local pts = {}
        for i = 1, hp.n do
            pts[i] = paths.efwd[i]
        end
        return { prefix = true, pose = hp.s, pre = hp.pre, t1 = th0 ~= nil and math.deg((hp.s.th - th0) * side) or 0, side = side,
            fwdK = c.fwdK or 1, dist = hp.dist, paths = { efwd = pts } }
    end
    local function keep(preDone)
        hist[#hist + 1] = { s = yCopy(s), pre = preDone, dist = dist, n = #paths.efwd }
    end
    keep(0)
    local n = math.floor(math.abs(pre) / T.Y_DS + 0.5)
    for i = 1, n do
        local ok, why = step("efwd", pre >= 0 and T.Y_DS or -T.Y_DS, 0)
        if not ok then return prefix(why) end
        keep(i * T.Y_DS * (pre >= 0 and 1 or -1))
    end
    local th0 = s.th
    while (s.th - th0) * side < math.rad(t1) do
        local ok, why = step("efwd", T.Y_DS, side / Rf)
        if not ok then return prefix(why, nil, th0) end
        keep(pre)
    end
    -- échec plus loin (droite, recul, entrée) : arrêt à la fin du virage, suite recalculée là
    local function late(why)
        if not c.stopAtZone or #hist < 2 then
            return nil, why
        end
        local hp = hist[#hist]
        local pts = {}
        for i = 1, hp.n do
            pts[i] = paths.efwd[i]
        end
        return { prefix = true, late = true, pose = hp.s, pre = pre, t1 = t1, side = side, fwdK = c.fwdK or 1, dist = hp.dist,
            paths = { efwd = pts } }
    end
    -- droite le long du bord jusqu'au point de départ du recul braqué
    local rho = Y.R * (rhoK or T.E_RHO)
    local eEnd, psi = eRevEnd(Y, s, rho)
    local sp = math.sin(psi)
    if math.abs(sp) < 0.3 then
        return late("cap")
    end
    local L = -eEnd / sp
    addPt("estr")
    local m = math.floor(math.abs(L) / T.Y_DS + 0.5)
    for _ = 1, m do
        local ok, why = step("estr", L >= 0 and T.Y_DS or -T.Y_DS, 0)
        if not ok then return late(why) end
    end
    -- recul braqué jusqu'à être droite dans l'axe
    addPt("erev")
    local _, psi2, sg = eRevEnd(Y, s, rho)
    local rv = 0
    while math.abs(psi2) > T.E_DONE and rv < T.E_REV_MAX do
        local d = math.min(T.Y_DS, math.abs(psi2) * rho)
        local ok, why = step("erev", -d, sg / rho)
        if not ok then return late(why) end
        rv = rv + d
        psi2 = yPsi(Y, s)
    end
    if math.abs(psi2) > T.E_DONE then
        return late("recul")
    end
    local _, eF = yRow(Y, s, 0)
    -- recul droit si l'arracheur a passé le début du rang
    addPt("eback")
    local back = 0
    local aF = yRow(Y, s, Y.fk or Y.fm)
    while aF > -T.E_GAP do
        local ok, why = step("eback", -T.Y_DS, 0)
        if not ok then return late(why) end
        back = back + T.Y_DS
        aF = yRow(Y, s, Y.fk or Y.fm)
        if back > T.E_BACK_MAX then return late("recul droit") end
    end
    local pose = yCopy(s)
    -- entrée : milieu de la zone de travail conduit sur l'axe jusqu'à Y_IN m dans le rang
    addPt("ein")
    for i = 1, math.floor((T.Y_IN + (Y.fk or Y.fm) + 10) / T.Y_DS) do
        yMove(s, T.Y_DS, yFrac(Y, s) / Y.R)
        addPt("ein")
        if i % 3 == 0 then
            local ok, why = self:yOk(Y, s, true, c.mg or T.E_MARGIN)
            if not ok then return late("entrée " .. why) end
        end
        if yRow(Y, s) >= T.Y_IN then
            break
        end
    end
    local score = dist + 0.1 * (t1 > 0 and math.abs(t1 - 90) or 0) + 2 * math.abs(eF) + 3 * back + 10 * (T.E_FWD_K[1] - (c.fwdK or 1))
    return { t1 = t1, pre = pre, side = side, fwdK = c.fwdK or 1, L = L, rv = rv, back = back, e = eF, dist = dist, score = score,
        rho = rho, pose = pose, paths = paths }
end

-- tracé du demi-tour dessiné au sol (FieldWorkTaskDraw.computedSegs lit leg.ref) : tronçons encore à faire
function T:yDrawRefs(Y)
    local P = Y.plan
    if P == nil or F.Ref == nil or F.Ref.new == nil then
        return
    end
    local legs = { self.leg }
    for _, l in ipairs(self.queue) do
        legs[#legs + 1] = l
    end
    for _, l in ipairs(legs) do
        local h = l ~= nil and l.hand or nil
        local pts = h ~= nil and P.paths[h.kind] or nil
        if pts ~= nil and #pts >= 2 then
            l.ref = F.Ref.new(pts)
            l.sHint, l.lastS = 0, nil
        end
    end
end

-- [FP-DEBUT arracheuse-coupe-reelle]
-- m entre le point suivi de l'outil (ox, oz : milieu des repères) et la coupe (repères avant), dans l'axe ; 0 si illisible
function T:rootCutAhead(ox, oz, hx, hz)
    local tool = self.io.mainTool
    if tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return 0
    end
    local ok, l, r = pcall(tool.getAIMarkers, tool)
    if not ok or l == nil or r == nil then
        return 0
    end
    local lx, _, lz = getWorldTranslation(l)
    local rx, _, rz = getWorldTranslation(r)
    return F.clamp(((lx + rx) / 2 - ox) * hx + ((lz + rz) / 2 - oz) * hz, 0, 8)
end
-- [FP-FIN arracheuse-coupe-reelle]

-- demi-tour dans la fourrière vers le rang qui commence au point L, machine en (px, pz), cap (hx, hz) : mesures de la
-- machine, début et axe du rang, obstacles, réglages, bord de la culture
function T:rootKMake(L, w, dx, dz, px, pz, hx, hz, ox, oz, fm, side)
    local v = self.vehicle
    local size = v ~= nil and v.size or nil
    local rear, half = T.Y_REAR, T.Y_HALF
    -- [FP-DEBUT arracheuse-coupe-reelle] le point suivi de l'outil est le milieu des repères (coupe et ramasseuse) : la
    -- coupe est plus en avant (2,75 m, Varitron). Elle compte pour le début du rang (recul, baisse) et l'avant de la machine
    local fk = fm + self:rootCutAhead(ox, oz, hx, hz)
    local front = fk
    if size ~= nil then
        local len = tonumber(size.length) or 0
        if v.rootNode ~= nil and getWorldTranslation ~= nil and tonumber(size.lengthOffset) ~= nil then
            -- gabarit de la fiche, centré sur le nœud racine (1,5 m devant le point de conduite, Varitron)
            local rx, _, rz = getWorldTranslation(v.rootNode)
            front = math.max(front, len / 2 + size.lengthOffset + (rx - px) * hx + (rz - pz) * hz)
        end
        rear = math.max(rear, len - front)
        half = math.max(half, (tonumber(size.width) or 0) / 2)
    end
    -- [FP-FIN arracheuse-coupe-reelle]
    -- milieu de la zone de travail : entre les repères avant (arracheur) et le repère arrière
    local back = 0
    local tool = self.io.mainTool
    if tool ~= nil and tool.getAIMarkers ~= nil and getWorldTranslation ~= nil then
        local okM, _, _, mb = pcall(tool.getAIMarkers, tool)
        if okM and mb ~= nil then
            local bx, _, bz = getWorldTranslation(mb)
            back = math.max(0, math.min(fm, (ox - bx) * hx + (oz - bz) * hz))
        end
    end
    local fc = math.max(1, fm - back / 2)
    local width = tonumber(self.geo.width) or 3
    local R = self.ktR or (v ~= nil and v.fpKtR) or tonumber(self.geo.profile ~= nil and self.geo.profile.turnRadius) or 6.2
    if self.toolCmd == "down" then
        self:toolUp("demi-tour dans la fourrière", self.idx)
    end
    local Y = { L = L, side = side, fm = fm, fk = fk, front = front, fc = fc, rear = rear, half = half, R = R, rearAxle = math.max(1, rear - T.Y_AXLE_BACK),
        zones = self.obstacleZones, sx = w.x, sy = -w.z, ux = dx, uy = -dz,
        row = w.row, ci = 0, rowHalf = width / 2 + T.Y_ROW_MARGIN }
    Y.cx, Y.cy, Y.cux, Y.cuy = px, -pz, hx, -hz -- couloir du rang qu'elle vient de finir
    self:radarTurnZones(Y, true) -- [FP arracheuse-demi-tour-radar]
    self:rootTurnModes(Y) -- [FP arracheuse-demi-tour-fourriere]
    self:rootCropStart(Y, width) -- [FP arracheuse-demi-tour-bord-biais]
    -- début du rang suivant plus loin que le bout de celui-ci (bord en biais) : de combien, et à quelle distance de côté
    Y.dEnd = math.max(0, (Y.sx - Y.cx) * Y.cux + (Y.sy - Y.cy) * Y.cuy - fm)
    Y.latN = -(Y.sx - Y.cx) * Y.cuy + (Y.sy - Y.cy) * Y.cux
    -- [FP arracheuse-coupe-reelle] coupe déjà au-dessus du bord au départ : le bord du champ compte pour le milieu des
    -- repères, comme avant ; obstacles : toujours la machine entière
    local io = self.io
    if io.onField ~= nil then
        local lx, lz = F.left(hx, hz)
        local d = Y.front + T.E_MARGIN
        for _, q in ipairs({ -Y.half - T.E_MARGIN, Y.half + T.E_MARGIN }) do
            if not io:onField(px + hx * d + lx * q, pz + hz * d + lz * q) then
                Y.fieldFront = Y.fm
            end
        end
    end
    return Y
end

function T:rootKTurn(L)
    if not T.KT_ON or self.opts == nil or self.opts.vineRows ~= nil or self.geo == nil or self.geo.trailed then
        return false
    end
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local w = self.wps[L]
    if w == nil then
        return false
    end
    local dx, dz = F.moveDir(self.wps, L)
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    if hx * dx + hz * dz > -0.8 then
        log("%s : demi-tour dans la fourrière : rang %s pas en sens inverse (%.0f°), demi-tour du catalogue", self:name(), tostring(w.row),
            math.deg(math.acos(F.clamp(hx * dx + hz * dz, -1, 1))))
        return false
    end
    local lx, lz = F.left(hx, hz)
    local lat = (w.x - px) * lx + (w.z - pz) * lz
    if math.abs(lat) < 0.5 or math.abs(lat) > T.KT_LAT_MAX then
        log("%s : demi-tour dans la fourrière : rang %s à %.1f m de côté, demi-tour du catalogue", self:name(), tostring(w.row), lat)
        return false
    end
    local side = lat > 0 and 1 or -1
    local fm = (ox - px) * hx + (oz - pz) * hz -- arracheur devant le point de conduite (m)
    if fm < 1 then
        log("%s : demi-tour dans la fourrière : arracheur pas devant (%.1f m), demi-tour du catalogue", self:name(), fm)
        return false
    end
    local Y = self:rootKMake(L, w, dx, dz, px, pz, hx, hz, ox, oz, fm, side)
    Y.cands = {}
    for _, k in ipairs(T.E_FWD_K) do
        for _, add in ipairs(T.E_PRE_ADD) do
            for _, t1 in ipairs(T.E_T1) do
                Y.cands[#Y.cands + 1] = { t1 = t1, add = add, side = side, fwdK = k }
            end
        end
    end
    self.leg = nil
    self.queue = {}
    Y.cands0 = Y.cands -- [FP arracheuse-demi-tour-fourriere] essais habituels, repris en Moyen basculé Off
    local steps = { { "eplan", false }, { "efwd", false }, { "estr", false }, { "erev", true }, { "eback", true }, { "ein", false } }
    for _, st in ipairs(steps) do
        local leg = self:virtualLeg({ { x = px, z = pz }, { x = px + hx, z = pz + hz } }, st[2], "tractor", "demi-tour",
            st[2] and F.REVERSE_SPEED or F.TURN_SPEED, true)
        leg.hand = { kind = st[1], y = Y, L = L, side = side, dx = dx, dz = dz }
        leg.detourL = L
        self:queueLeg(leg)
    end
    self.joinIdx = math.min(L + 1, #self.wps)
    self.idx = self.joinIdx
    self.forceLower = nil -- baisse faite par le demi-tour, machine droite au début du rang
    self.fpRootTurn = true -- aucune benne tant qu'elle n'est pas droite et avancée dans son rang
    self:rootTurnTrace(nil) -- [FP arracheuse-demi-tour-radar] trace du demi-tour (début)
    log("%s : demi-tour dans la fourrière vers le rang %s (%s, %.1f m de côté, coupe %.1f m devant, milieu des repères %.1f m devant, point conduit sur l'axe %.1f m devant, avant de la machine %.1f m, arrière %.1f m, demi-largeur %.1f m, rayon %.1f m)",
        self:name(), tostring(w.row), side > 0 and "à gauche" or "à droite", math.abs(lat), Y.fk, fm, Y.fc, Y.front, Y.rear, Y.half, Y.R)
    self:setState("manoeuvre")
    return true
end

-- demi-tour abandonné : demi-tour du catalogue depuis où il est (baisse au début du rang par le plan)
function T:kTurnAbort(h, why)
    -- [FP arracheuse-fin-rang-ramasseuse] pas la place après l'avance de fin de rang : recul et nouvel essai
    local fb = h ~= nil and h.kind == "eplan" and h.y ~= nil and h.y.finishBack or nil
    if fb ~= nil then
        h.y.finishBack = nil
        self:rootFinishBack(fb.len, fb.obs, why)
        return
    end
    log("%s : demi-tour dans la fourrière arrêté (%s) : demi-tour recalculé depuis où il est", self:name(), why)
    if h.y ~= nil and h.y.here and self.kHere ~= nil then -- [FP arracheuse-demi-tour-depuis-ici] pas refait d'ici
        self.kHere.fx, self.kHere.fz = self.io:tractorPose()
        self.kHere.ft = self.io:now()
    end
    self:rootTurnTrace("bloqué", h) -- [FP arracheuse-demi-tour-radar]
    self.leg = nil
    self.queue = {}
    self.fpRootTurn = nil
    local L = h.L
    self.forceLower = (self.an.down[L] and not self.an.lowerAt[L]) and L or nil
    if not self:catalogDetour(L) then
        self:startJoin(math.min(L + 1, #self.wps), self.obstacleZones, "après le demi-tour dans la fourrière")
    end
end

-- essais larges depuis la pose où elle est (cap psi par rapport à l'axe du rang suivant) : droite avant ou arrière,
-- virage avant éventuel d'un côté ou de l'autre jusqu'à un cap le long du bord, droite, recul braqué jusqu'à l'axe ;
-- plusieurs rayons au virage et au recul. Sert après un obstacle et quand les essais habituels ne tiennent pas
local function yBroadCands(Y, psi, list)
    local cands = {}
    -- depuis la pose où elle est : droite avant ou arrière, virage avant éventuel jusqu'à un cap le long du bord,
    -- droite, recul braqué jusqu'à l'axe ; plusieurs rayons au virage et au recul
    local pres = list or { 0, -2, -4, -6, 2, 4 }
    local adds = { 0 }
    if psi > math.rad(135) then
        table.insert(pres, 1, false) -- avance calculée (arracheur juste avant le rang), plus un peu
        adds = T.E_BROAD_ADD
    end
    for _, pre in ipairs(pres) do
      for _, add in ipairs(pre == false and adds or { 0 }) do
        -- virage avant du côté du rang suivant (cap ramené vers l'axe) ou de l'autre côté (cap écarté de l'axe, pour
        -- reprendre le recul braqué ailleurs)
        local t1s = { { 0, Y.side } }
        for _, tgt in ipairs(T.E_REPLAN_CAP) do
            local t1 = math.floor(math.deg(psi) - tgt + 0.5)
            if t1 >= 5 then
                t1s[#t1s + 1] = { t1, Y.side }
            elseif psi <= math.rad(135) and -t1 >= 5 then
                t1s[#t1s + 1] = { -t1, -Y.side }
            end
        end
        for _, ts in ipairs(t1s) do
            local t1 = ts[1]
            for _, k in ipairs(t1 > 0 and T.E_BROAD_FWDK or { 1 }) do
                for _, rk in ipairs(T.E_REPLAN_RHO) do
                    if not (pre == false and t1 == 0) then
                        cands[#cands + 1] = { t1 = t1, add = add, side = ts[2], fwdK = k, pre = pre or nil, rhoK = rk, mg = T.E_MARGIN_LATE }
                    end
                end
            end
        end
        -- machine encore face au bout du rang : virage de l'autre côté aussi (côté déjà arraché)
        if psi > math.rad(135) then
            for _, t1 in ipairs(T.E_T1) do
                for _, k in ipairs(T.E_BROAD_FWDK) do
                    for _, rk in ipairs(T.E_REPLAN_RHO) do
                        cands[#cands + 1] = { t1 = t1, add = add, side = -Y.side, fwdK = k, pre = pre or nil, rhoK = rk, mg = T.E_MARGIN_LATE }
                    end
                end
            end
        end
      end
    end
    return cands
end

-- [FP-DEBUT arracheuse-attend-engin]
-- Demi-tour de l'arracheuse impossible seulement à cause d'un engin (sa benne qui finit de se remplir à côté d'elle) :
-- elle attend au bout du rang qu'il s'éloigne et refait le calcul, au lieu d'un demi-tour de secours à l'étroit
T.EW_TRY = 1000      -- ms entre deux calculs pendant l'attente
T.EW_ASK = 10000     -- ms engin immobile (vidage fini) : on lui demande de libérer le passage
T.EW_STILL = 30000   -- ms engin immobile (vidage fini) : attente finie, suite habituelle
T.EW_MAX = 120000    -- ms d'attente en tout, au plus
T.EW_MOVED = 0.5     -- m : engin qui a bougé

local function firstEngin(Y)
    for _, z in ipairs(Y.rz or {}) do -- triés du plus proche
        if z.kind == "engin" then
            return z
        end
    end
    return nil
end

-- fin d'une série d'essais : true si elle est reprise autrement (à blanc sans les engins, ou après l'attente)
function T:rootEnginWait(Y)
    local w, now = Y.ew, self.io:now()
    if w == nil then
        if Y.plan ~= nil then
            return false
        end
        local z, seen = firstEngin(Y), false
        for k in pairs(Y.why or {}) do
            seen = seen or string.find(k, "obstacle", 1, true) ~= nil
        end
        if z == nil or not seen then
            return false
        end
        Y.ew = { step = "sans", why = Y.why, name = tostring(z.name or "?"), t0 = now }
        Y.noEngin, Y.ci, Y.why = true, 0, {}
        return true
    end
    if w.step == "sans" then
        Y.noEngin = nil
        if Y.plan == nil then
            w.step = "non" -- pas la place même sans l'engin : suite habituelle
            Y.why = w.why
            return false
        end
        w.step, w.hold, w.still, w.nextAt = "attente", true, now, now + T.EW_TRY
        Y.plan, Y.firstOk, Y.ci, Y.why = nil, nil, 0, {}
        log("%s : demi-tour dans la fourrière : %s sur le passage, le demi-tour tient sans lui : attend qu'il s'éloigne", self:name(), w.name)
        return true
    end
    if w.step == "attente" then
        if Y.plan ~= nil then
            log("%s : demi-tour dans la fourrière : passage libre après %.0f s d'attente", self:name(), (now - w.t0) / 1000)
            w.step = "fini"
            return false
        end
        w.hold, w.nextAt = true, now + T.EW_TRY
        return true
    end
    return false
end

-- attente : true tant que le calcul n'est pas à refaire
function T:rootEnginHold(Y)
    local w, io = Y.ew, self.io
    local now = io:now()
    self:radarTurnZones(Y, false)
    self:noteWait("attend que " .. w.name .. " s'éloigne pour faire son demi-tour")
    local z = firstEngin(Y)
    if z ~= nil then
        w.name = tostring(z.name or w.name)
        if w.x == nil or math.sqrt((z.x - w.x) ^ 2 + (z.z - w.z) ^ 2) > T.EW_MOVED then
            w.x, w.z, w.still = z.x, z.z, now
        end
    end
    if io.isDischarging ~= nil then
        local okD, d = pcall(io.isDischarging, io)
        if okD and d == true then
            w.still = now -- elle se vide encore dedans
        end
    end
    if not w.asked and now - w.still >= T.EW_ASK then
        w.asked = true
        log("%s : demi-tour dans la fourrière : %s immobile depuis %.0f s : on lui demande de libérer le passage", self:name(), w.name, (now - w.still) / 1000)
        if FieldWorkTaskMakeWay ~= nil and FieldWorkTaskMakeWay.clearWay ~= nil then
            pcall(FieldWorkTaskMakeWay.clearWay, self)
        end
    end
    if now - w.still >= T.EW_STILL or now - w.t0 >= T.EW_MAX then
        log("%s : demi-tour dans la fourrière : %s toujours là après %.0f s : demi-tour cherché autour de lui", self:name(), w.name, (now - w.t0) / 1000)
        w.step, w.hold = "non", nil
        Y.ci, Y.plan, Y.firstOk, Y.why = 0, nil, nil, {}
        return false
    end
    if z ~= nil and now < w.nextAt then
        return true
    end
    w.hold = nil
    Y.ci, Y.plan, Y.firstOk, Y.why = 0, nil, nil, {}
    return false
end
-- [FP-FIN arracheuse-attend-engin]

-- [FP-DEBUT arracheuse-demi-tour-depuis-ici]
-- Arracheuse mal placée après un demi-tour raté (garde-fou, recul fini de travers, chemin arrêté au bord du champ) :
-- demi-tour avec recul calculé depuis où elle est, quel que soit son cap. Avant : chemin en marche avant seulement,
-- qui faisait le tour par le bord du champ, arrêté au même endroit et recalculé pareil sans fin
T.KH_ON = true
T.KH_ALONG = 40       -- m : début du rang plus loin que ça dans l'axe : chemin habituel
T.KH_PRE = { 0, -3, -6, -9, -12, 3, 6, 9 } -- m : avances (+) et reculs (-) droits essayés d'abord
T.KH_BOTH = math.rad(60) -- cap à moins de ça de l'axe : virage essayé des deux côtés
T.KH_STRAIGHT = math.rad(10) -- déjà devant le rang à ça de l'axe...
T.KH_STRAIGHT_LAT = 0.5 -- m : ... et à ça de côté : pas de manœuvre
T.KH_SAME = 2         -- m : pas refait depuis la même place après un échec...
T.KH_AGAIN = 20000    -- ms : ... avant ce temps
T.KH_MAX = 6          -- reprises au plus pour un même rang
T.KH_WHY = { ["garde-fou"] = true, ["nouvel essai"] = true, ["après le demi-tour dans la fourrière"] = true,
    ["après la manœuvre invalide"] = true, ["contournement de l'obstacle"] = true }

function T:isRootTurner()
    return T.KT_ON and self.opts ~= nil and self.opts.vineRows == nil and self.geo ~= nil and not self.geo.trailed
        and ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil and ADFieldWorkMode.isRootHarvester(self.vehicle, false)
end

function T:rootKHere(L, why)
    if not T.KH_ON or L == nil or not self:isRootTurner() then
        return false
    end
    local w = self.wps[L]
    if w == nil or w.kind ~= "row" or not self.an.down[L] or (L > 1 and self.an.down[L - 1]) then
        return false -- pas un début de rang
    end
    local now = self.io:now()
    local px, pz, hx, hz = self.io:tractorPose()
    local kh = self.kHere
    if kh == nil or kh.L ~= L then
        kh = { L = L, n = 0 }
        self.kHere = kh
    end
    if kh.fx ~= nil and now - kh.ft < T.KH_AGAIN and math.sqrt((px - kh.fx) ^ 2 + (pz - kh.fz) ^ 2) < T.KH_SAME then
        return false
    end
    if kh.n >= T.KH_MAX then
        if not kh.logged then
            kh.logged = true
            log("%s : demi-tour depuis ici vers le rang %s : déjà %d reprises, chemin habituel", self:name(), tostring(w.row), kh.n)
        end
        return false
    end
    local dx, dz = F.moveDir(self.wps, L)
    local ox, oz = self.io:toolPose()
    local fm = (ox - px) * hx + (oz - pz) * hz
    local lx, lz = F.left(dx, dz)
    local lat, along = (px - w.x) * lx + (pz - w.z) * lz, (px - w.x) * dx + (pz - w.z) * dz
    if fm < 1 or math.abs(lat) > T.KT_LAT_MAX or math.abs(along) > T.KH_ALONG then
        log("%s : demi-tour depuis ici (%s) : rang %s à %.1f m de côté et %.1f m dans l'axe : chemin habituel", self:name(), why, tostring(w.row), lat, -along)
        return false
    end
    -- virage qui ramène le cap sur l'axe : à droite si elle regarde à gauche de l'axe
    local turn = F.wrap(F.heading(hx, hz) - F.heading(dx, dz))
    if math.abs(turn) < T.KH_STRAIGHT and math.abs(lat) < T.KH_STRAIGHT_LAT and along + fm < 0 then
        return false -- déjà devant son rang, droite : elle avance dedans par le chemin habituel
    end
    kh.n = kh.n + 1
    if self.toolCmd == "down" then
        self:toolUp("demi-tour depuis ici", self.idx)
    end
    local side = turn > 0 and -1 or 1
    local Y = self:rootKMake(L, w, dx, dz, px, pz, hx, hz, ox, oz, fm, side)
    Y.here, Y.replans = true, 0
    local psi = math.abs(turn)
    Y.cands = yBroadCands(Y, psi, T.KH_PRE)
    if psi < T.KH_BOTH then
        Y.side = -side
        for _, c in ipairs(yBroadCands(Y, psi, T.KH_PRE)) do
            if c.t1 > 0 then
                Y.cands[#Y.cands + 1] = c
            end
        end
        Y.side = side
    end
    self.obs = nil
    self:resetDriving()
    self.joinIdx = math.min(L + 1, #self.wps)
    self.idx = self.joinIdx
    self.forceLower = nil
    self.fpRootTurn = true -- aucune benne tant qu'elle n'est pas droite et avancée dans son rang
    self:rootTurnTrace(nil)
    log("%s : demi-tour avec recul depuis ici vers le rang %s (%s) : machine à %.0f° de l'axe, %.1f m de côté, %.1f m avant le début du rang, coupe %.1f m devant (%d essais, reprise %d)",
        self:name(), tostring(w.row), why, math.deg(psi), lat, -along, Y.fk, #Y.cands, kh.n)
    self:rootKRequeue({ L = L, side = side, dx = dx, dz = dz }, Y)
    return true
end

-- chemin en marche avant vers le début d'un rang (startJoin, point visé j) : demi-tour avec recul depuis ici d'abord
function T:rootKHereJoin(j, why)
    if j == nil or not T.KH_WHY[why or ""] then
        return false
    end
    return self:rootKHere(j - 1, why)
end

-- chemin qui sort du champ et de sa bordure : « limité au champ » sur Off, l'arracheuse continue ; sur Moyen, arrêtée
-- une fois, elle continue ensuite (obstacles toujours regardés) ; Strict : toujours arrêtée
function T:rootPathFree(why)
    if not self:isRootTurner() then
        return false
    end
    local m = T.rootFieldSetting(self.vehicle)
    if m == "strict" then
        return false
    end
    local key = self.joinIdx or self.idx
    if m == true and self.pathLeft ~= key then
        self.pathLeft = key
        return false
    end
    log("%s : %s pendant le chemin : limité au champ %s, elle continue", self:name(), why, m == false and "Off" or "Moyen (déjà arrêtée une fois)")
    return true
end
-- [FP-FIN arracheuse-demi-tour-depuis-ici]

-- obstacle fixe pendant ce demi-tour (FieldWorkTaskObstacle.lua, obstacleRecalc) : l'obstacle devient une zone
-- interdite et le demi-tour est recalculé depuis où la machine est (au plus E_REPLAN_MAX fois par demi-tour)
function T:rootKReplan(ob)
    local leg = self.leg
    local h = leg ~= nil and leg.hand or nil
    if h == nil or h.y == nil or ob == nil or ob.o == nil then
        return false
    end
    local Y = h.y
    Y.replans = (Y.replans or 0) + 1
    if Y.replans > T.E_REPLAN_MAX then
        log("%s : demi-tour dans la fourrière : obstacle encore, %d recalculs déjà faits : demi-tour du catalogue", self:name(), T.E_REPLAN_MAX)
        self.fpRootTurn = nil
        return false
    end
    local zf = self:addObstacleZone(ob.o)
    Y.zones = self.obstacleZones
    self:radarTurnZones(Y, true) -- [FP arracheuse-demi-tour-radar]
    local px, pz, hx, hz = self.io:tractorPose()
    local s = { x = px, y = -pz, th = F.heading(hx, hz) }
    -- zone du demi-tour : au point touché, poussée à l'opposé du bout de la machine qui l'a vu (l'objet est derrière
    -- ce point) ; la zone du champ (rayon + marge, centrée sur le point touché) reste pour les autres calculs
    Y.hz, Y.skip = Y.hz or {}, Y.skip or {}
    if zf ~= nil then
        Y.skip[zf] = true
    end
    local endD = leg.reverse and -Y.rear or (Y.front or Y.fm)
    local ex, ez = px + hx * endD, pz + hz * endD
    local dx, dz = ob.o.x - ex, ob.o.z - ez
    local dl = math.sqrt(dx * dx + dz * dz)
    if dl < 0.05 then
        dx, dz, dl = (leg.reverse and -hx or hx), (leg.reverse and -hz or hz), 1
    end
    if (ob.o.r or 0) > T.E_HIT_R then
        -- capteur sans position (point supposé à quelques mètres) : zone du bout de la machine à ce point
        Y.hz[#Y.hz + 1] = { x = ob.o.x, z = ob.o.z, radius = math.max(T.E_HIT_R, dl) }
    else
        Y.hz[#Y.hz + 1] = { x = ob.o.x + dx / dl * T.E_HIT_PUSH, z = ob.o.z + dz / dl * T.E_HIT_PUSH, radius = T.E_HIT_R }
    end
    local psi = math.abs(yPsi(Y, s))
    Y.cands = {}
    if psi <= math.rad(T.E_REPLAN_PSI_MIN) then
        log("%s : demi-tour dans la fourrière : obstacle avec la machine presque dans l'axe : demi-tour du catalogue", self:name())
        self.fpRootTurn = nil
        return false
    end
    Y.cands = yBroadCands(Y, psi)
    log("%s : obstacle fixe en (%.1f, %.1f) pendant le demi-tour dans la fourrière (%s, machine à %.0f° de l'axe) : demi-tour recalculé depuis ici, l'obstacle évité (%d essais)",
        self:name(), ob.o.x, ob.o.z, tostring(h.kind), math.deg(psi), #Y.cands)
    self.obs = nil
    self:rootKRequeue(h, Y)
    return true
end

-- demi-tour recalculé depuis la pose où elle est (Y.cands déjà posés) : tous les tronçons remis en file
function T:rootKRequeue(h, Y)
    local px, pz, hx, hz = self.io:tractorPose()
    Y.ci, Y.plan, Y.start, Y.tight, Y.firstOk = 0, nil, nil, nil, nil
    Y.ew, Y.noEngin = nil, nil -- [FP arracheuse-attend-engin]
    Y.candsR = Y.cands -- [FP arracheuse-demi-tour-fourriere] essais du recalcul, repris en Moyen basculé Off
    self.leg = nil
    self.queue = {}
    local steps = { { "eplan", false }, { "efwd", false }, { "estr", false }, { "erev", true }, { "eback", true }, { "ein", false } }
    for _, st in ipairs(steps) do
        local l = self:virtualLeg({ { x = px, z = pz }, { x = px + hx, z = pz + hz } }, st[2], "tractor", "demi-tour",
            st[2] and F.REVERSE_SPEED or F.TURN_SPEED, true)
        l.hand = { kind = st[1], y = Y, L = h.L, side = h.side, dx = h.dx, dz = h.dz }
        l.detourL = h.L
        self:queueLeg(l)
    end
    self:setState("manoeuvre")
end

-- en route, la suite ne tient plus (bord, culture, obstacle connu, rayon réel) : suite recalculée depuis où elle est
-- (essais larges, E_REPLAN_MAX fois au plus avec les obstacles), sinon demi-tour du catalogue
function T:kTurnRetry(h, why)
    local Y = h.y
    local px, pz, hx, hz = self.io:tractorPose()
    local psi = math.abs(yPsi(Y, { x = px, y = -pz, th = F.heading(hx, hz) }))
    if (Y.replans or 0) < T.E_REPLAN_MAX and psi > math.rad(T.E_REPLAN_PSI_MIN) then
        Y.replans = (Y.replans or 0) + 1
        Y.cands = yBroadCands(Y, psi)
        log("%s : demi-tour dans la fourrière, %s : suite recalculée depuis ici (machine à %.0f° de l'axe, %d essais)", self:name(), why,
            math.deg(psi), #Y.cands)
        self:rootKRequeue(h, Y)
        return
    end
    self:kTurnAbort(h, why)
end

-- arrêt puis tronçon suivant
local function eStop(self, io, dt)
    io:hold(dt)
    if math.abs(io:speed()) < 0.3 then
        self:endLeg()
    end
end

function T:driveHand(leg, dt)
    local h = leg.hand
    local Y = h.y
    local io = self.io
    local px, pz, hx, hz = io:tractorPose()
    local s = { x = px, y = -pz, th = F.heading(hx, hz) }
    if h.kind ~= "eplan" then
        self:radarTurnZones(Y, false, s) -- [FP arracheuse-demi-tour-radar]
    end
    io.pathAhead = nil
    if leg.ref ~= nil and leg.ref.n >= 2 and F.Ref.project ~= nil then -- partie déjà roulée effacée du dessin
        local okP, sP = pcall(F.Ref.project, leg.ref, px, pz, leg.sHint or 0, F.WINDOW)
        if okP and type(sP) == "number" then
            leg.sHint, leg.lastS = sP, sP
        end
    end
    if h.kind == "eplan" then
        io:hold(dt)
        if math.abs(io:speed()) >= 0.3 then
            return
        end
        if Y.start == nil then
            Y.start = yCopy(s)
            Y.why = {}
            Y.pen0 = {}
            for _, z in ipairs(yZoneList(Y)) do
                Y.pen0[z] = yZonePen(Y, s, z, 0)
            end
        end
        if Y.ew ~= nil and Y.ew.hold and self:rootEnginHold(Y) then -- [FP arracheuse-attend-engin]
            return
        end
        -- quelques essais par image (petits PC)
        local c
        local t0, nMin, n = T.vineClock(), ((Y.replans ~= nil or Y.broad) and T.E_REPLAN_PER_FRAME or 1), 0
        while n < T.E_PLAN_MAX_PER_FRAME and (n < nMin or (T.vineClock() - t0) * 1000 < T.E_PLAN_BUDGET_MS) do
            n = n + 1
            Y.ci = Y.ci + 1
            c = Y.cands[Y.ci]
            if c == nil then
                break
            end
            local r, why = self:eSim(Y, c)
            if r ~= nil and r.prefix then
                Y.prefixes[#Y.prefixes + 1] = r
            elseif r ~= nil and (Y.plan == nil or r.score < Y.plan.score) then
                Y.plan = r
                Y.firstOk = Y.firstOk or Y.ci
            elseif r == nil then
                Y.why[why or "?"] = (Y.why[why or "?"] or 0) + 1
            end
            if (Y.replans ~= nil or Y.broad) and Y.firstOk ~= nil and Y.ci - Y.firstOk >= T.E_BROAD_AFTER then
                c = nil -- assez d'essais larges après le 1er qui tient
                break
            end
        end
        if c ~= nil then
            return
        end
        if self:rootEnginWait(Y) then -- [FP arracheuse-attend-engin]
            return
        end
        local P = Y.plan
        -- [FP arracheuse-fin-rang-ramasseuse] après l'avance de fin de rang : seulement un demi-tour avec la marge
        -- habituelle ; sinon recul de l'avance et demi-tour calculé depuis la fin de la ligne (tous les essais)
        if P == nil and Y.replans == nil and not Y.offFallback and Y.cands0 ~= nil and (Y.finishBack ~= nil or Y.tight)
            and (Y.cropMode == true or Y.fieldMode == true) then
            -- [FP arracheuse-demi-tour-rapide] réglage sur Moyen : les essais habituels échouent : bascule Off tout de
            -- suite (essais habituels refaits sans contrôle), avant le recul de fin de rang et les essais larges
            Y.offFallback = true
            local t = {}
            for k, nb in pairs(Y.why) do
                t[#t + 1] = string.format("%s %d", k, nb)
            end
            Y.ci, Y.cands, Y.why = 0, Y.cands0, {}
            log("%s : demi-tour dans la fourrière : aucune solution (%s), réglage Moyen : bascule Off (%s%s), nouvel essai", self:name(), table.concat(t, ", "),
                Y.cropMode == true and "culture pas contrôlée" or "", Y.fieldMode == true and ((Y.cropMode == true and ", " or "") .. "bord du champ pas contrôlé") or "")
            return
        end
        if P == nil and Y.finishBack ~= nil and Y.replans == nil then
            self:kTurnAbort(h, "pas de demi-tour avec la marge habituelle après la fin du rang")
            return
        end
        if P == nil and not Y.tight and Y.replans == nil then
            -- rien avec la marge de braquage au recul : nouvel essai au plus juste (le recul braqué suit le rayon réel)
            Y.tight = true
            Y.ci = 0
            for _, cc in ipairs(Y.cands) do
                cc.rhoK = cc.rhoK or 1
            end
            log("%s : demi-tour dans la fourrière : aucune solution avec %.0f %% de marge de braquage au recul, nouvel essai au plus juste", self:name(), (T.E_RHO - 1) * 100)
            return
        end
        if P == nil and not Y.broad and Y.replans == nil then
            -- toujours rien : essais larges (droite avant ou arrière, virage d'un côté ou de l'autre, cap et rayons
            -- variés), comme après un obstacle
            Y.broad = true
            Y.ci = 0
            Y.cands = yBroadCands(Y, math.abs(yPsi(Y, Y.start)))
            log("%s : demi-tour dans la fourrière : aucune solution avec les essais habituels, %d essais larges", self:name(), #Y.cands)
            return
        end
        if P == nil and Y.replans == nil and not Y.prefixA then
            -- obstacle connu ou bord du champ sur le passage : demi-tour en deux temps. Avance et virage habituels
            -- jusqu'à E_PREFIX_BACK m de l'obstacle ou du bord, puis suite calculée depuis là (manœuvre de plus)
            Y.prefixA, Y.ci, Y.prefixes = true, 0, {}
            Y.cands = {}
            for _, k in ipairs(T.E_FWD_K) do
                for _, add in ipairs(T.E_PRE_ADD) do
                    for _, t1 in ipairs(T.E_T1) do
                        Y.cands[#Y.cands + 1] = { t1 = t1, add = add, side = Y.side, fwdK = k, stopAtZone = true }
                    end
                end
            end
            return
        end
        if P == nil and Y.prefixA and not Y.prefixB then
            Y.prefixB = true
            Y.prefixList = {}
            -- les arrêts les plus avancés dans le virage d'abord, 3 au plus
            table.sort(Y.prefixes, function(a, b) return a.t1 > b.t1 end)
            for i = 1, math.min(3, #Y.prefixes) do
                Y.prefixList[i] = Y.prefixes[i]
            end
        end
        if P == nil and Y.prefixB and #(Y.prefixList or {}) > 0 and not Y.prefixFound then
            -- suite depuis l'arrêt suivant de la liste (essais larges, quelques-uns par image)
            local pf = Y.prefixList[1]
            if Y.pcands == nil then
                Y.pcands, Y.pci = yBroadCands(Y, math.abs(yPsi(Y, pf.pose))), 0
                Y.pen0save = Y.pen0
                Y.pen0 = {}
                for _, z in ipairs(yZoneList(Y)) do
                    Y.pen0[z] = yZonePen(Y, pf.pose, z, 0)
                end
            end
            local t0, n = T.vineClock(), 0
            while n < T.E_PLAN_MAX_PER_FRAME and (n < T.E_REPLAN_PER_FRAME or (T.vineClock() - t0) * 1000 < T.E_PLAN_BUDGET_MS) do
                n = n + 1
                Y.pci = Y.pci + 1
                local cc = Y.pcands[Y.pci]
                if cc == nil then
                    break
                end
                cc.from = pf.pose
                local r = self:eSim(Y, cc)
                if r ~= nil and (Y.pbest == nil or r.score < Y.pbest.score) then
                    Y.pbest = r
                    Y.pfirst = Y.pfirst or Y.pci
                end
                if Y.pfirst ~= nil and Y.pci - Y.pfirst >= T.E_BROAD_AFTER then
                    Y.pci = #Y.pcands
                    break
                end
            end
            if Y.pci < #Y.pcands then
                return
            end
            Y.pen0 = Y.pen0save
            if Y.pbest ~= nil then
                Y.prefixFound = true
                pf.next = Y.pbest
                Y.plan = pf
                P = pf
            else
                table.remove(Y.prefixList, 1)
                Y.pcands, Y.pbest, Y.pfirst = nil, nil, nil
                return
            end
        end
        if P == nil and not Y.offFallback and (Y.replans ~= nil and Y.candsR or Y.cands0) ~= nil and (Y.cropMode == true or Y.fieldMode == true) then
            -- [FP arracheuse-demi-tour-fourriere] réglage sur Moyen : on a essayé, ça échoue : on bascule Off (culture et / ou
            -- bord du champ plus contrôlés pour ce demi-tour), essais habituels refaits. Strict : jamais
            Y.offFallback = true
            local t = {}
            for k, n in pairs(Y.why) do
                t[#t + 1] = string.format("%s %d", k, n)
            end
            Y.ci, Y.cands, Y.why = 0, (Y.replans ~= nil and Y.candsR or Y.cands0), {} -- recalcul après obstacle compris
            log("%s : demi-tour dans la fourrière : aucune solution (%s), réglage Moyen : bascule Off (%s%s), nouvel essai", self:name(), table.concat(t, ", "),
                Y.cropMode == true and "culture pas contrôlée" or "", Y.fieldMode == true and ((Y.cropMode == true and ", " or "") .. "bord du champ pas contrôlé") or "")
            return
        end
        if P == nil then
            local t = {}
            for k, n in pairs(Y.why) do
                t[#t + 1] = string.format("%s %d", k, n)
            end
            self:kTurnAbort(h, "pas la place dans la fourrière sans sortir du champ ni rouler la culture (" .. table.concat(t, ", ") .. ")")
            return
        end
        if P.prefix then
            -- deux temps : avance et virage jusqu'avant l'obstacle connu, puis suite recalculée sur place
            local first = self.queue[1]
            local rl = self:virtualLeg({ { x = px, z = pz }, { x = px + hx, z = pz + hz } }, false, "tractor", "demi-tour", F.TURN_SPEED, true)
            rl.hand = { kind = "erestart", y = Y, L = h.L, side = h.side, dx = h.dx, dz = h.dz }
            rl.detourL = h.L
            self.queue = { first, rl }
            self:yDrawRefs(Y)
            self:endLeg()
            local nx = P.next
            log("%s : demi-tour dans la fourrière calculé en deux temps (obstacle connu ou bord sur le passage) : %.1f m %s, virage %s de %d° au rayon %.1f m, arrêt %.1f m avant, puis suite recalculée sur place (prévue : %.1f m %s, virage de %d°, recul braqué %.1f m)",
                self:name(), math.abs(P.pre), P.pre >= 0 and "en avant" or "en arrière", P.side == h.side and "côté rang suivant" or "côté opposé",
                math.floor(P.t1 + 0.5), Y.R * P.fwdK, T.E_PREFIX_BACK, math.abs(nx.pre), nx.pre >= 0 and "en avant" or "en arrière", nx.t1, nx.rv)
            return
        end
        self:yDrawRefs(Y)
        self:endLeg()
        log("%s : demi-tour dans la fourrière calculé : %.1f m %s, virage %s de %d° au rayon %.1f m, %.1f m %s le long du bord, recul braqué %.1f m (rayon %.1f m), recul droit %.1f m, machine prévue droite à %.2f m de l'axe (%d essai(s))",
            self:name(), math.abs(P.pre), P.pre >= 0 and "en avant" or "en arrière", P.side == h.side and "côté rang suivant" or "côté opposé", P.t1,
            Y.R * P.fwdK, math.abs(P.L), P.L >= 0 and "en avant" or "en arrière", P.rv, P.rho, P.back, P.e, #Y.cands)
        return
    end
    if h.kind == "erestart" then
        io:hold(dt)
        if math.abs(io:speed()) >= 0.3 then
            return
        end
        Y.replans = Y.replans or 0
        Y.cands = yBroadCands(Y, math.abs(yPsi(Y, s)))
        log("%s : demi-tour dans la fourrière : arrêt avant l'obstacle ou le bord (machine à %.0f° de l'axe), suite recalculée (%d essais)",
            self:name(), math.deg(math.abs(yPsi(Y, s))), #Y.cands)
        self:rootKRequeue(h, Y)
        return
    end
    local P = Y.plan
    if h.kind == "efwd" then
        if h.prev == nil then
            h.prev, h.turned, h.dist, h.px, h.pz, h.pre = s.th, 0, 0, px, pz, 0
        end
        local step = math.sqrt((px - h.px) ^ 2 + (pz - h.pz) ^ 2)
        h.px, h.pz = px, pz
        if h.pre < math.abs(P.pre) - 0.1 then
            local dir = P.pre >= 0 and 1 or -1
            h.pre = h.pre + step
            h.prev = s.th
            leg.reverse = dir < 0 -- capteur arrière en recul
            local s2 = yCopy(s)
            yMove(s2, math.max(0, math.min(0.5, math.abs(P.pre) - h.pre)) * dir, 0) -- jamais au-delà de l'avance prévue
            local ok, why = self:yOk(Y, s2)
            if not ok then
                io:hold(dt)
                self:kTurnRetry(h, (dir > 0 and "avance" or "recul") .. " droit : " .. why)
                return
            end
            io:drive(dt, F.clamp(-F.wrap(s.th - Y.start.th) * 3 * dir, -1, 1), dir > 0 and T.Y_FWD_KMH or T.Y_REV_KMH, dir > 0)
            return
        end
        leg.reverse = false
        h.turned = h.turned + F.wrap(s.th - h.prev) * P.side
        h.prev = s.th
        h.dist = h.dist + step
        h.fracDist = (h.fracDist or 0) + step * math.abs(h.frac or (1 / (P.fwdK or 1)))
        local rem = math.rad(P.t1) - h.turned
        if h.ending or rem <= T.E_DONE then
            if not h.ending then
                h.ending = true
                if h.turned > 0.3 then
                    local Rm = h.dist / h.turned
                    Y.R = Rm * h.fracDist / math.max(h.dist, 0.1) -- braquage maxi estimé (braquage moyen utilisé)
                    if (P.fwdK or 1) == 1 then
                        self.ktR = Y.R
                        if self.vehicle ~= nil then
                            self.vehicle.fpKtR = Y.R -- rayon réel gardé pour les demi-tours suivants (même après relance)
                        end
                    end
                    log("%s : demi-tour dans la fourrière, virage fini : %.0f° tournés sur %.1f m (rayon réel %.1f m, braquage maxi estimé %.1f m)",
                        self:name(), math.deg(h.turned), h.dist, Rm, Y.R)
                end
            end
            eStop(self, io, dt)
            return
        end
        local ok, why = self:yOk(Y, s)
        if not ok then
            io:hold(dt)
            self:kTurnRetry(h, "virage : " .. why)
            return
        end
        -- rayon tenu : braquage corrigé par le rayon mesuré depuis le début du virage (machine qui tourne plus large
        -- ou plus court que prévu)
        local frac = 1 / (P.fwdK or 1)
        if h.turned > math.rad(15) and h.dist > 1 then
            local Rm = h.dist / h.turned
            frac = (h.fracDist / h.dist) * Rm / (Y.R * (P.fwdK or 1))
        end
        h.frac = F.clamp(frac, 0.3, 1)
        io:drive(dt, P.side * h.frac, rem < T.Y_SLOW and T.Y_SLOW_KMH or T.Y_FWD_KMH, true)
        return
    end
    if h.kind == "estr" then
        -- suite recalculée au rayon réel mesuré, depuis la pose réelle : un rayon de recul essayé par image
        if h.rhoK == nil then
            io:hold(dt)
            if math.abs(io:speed()) >= 0.3 then
                return
            end
            h.k = (h.k or 0) + 1
            local k = T.E_RHO_TRY[h.k]
            if k ~= nil then
                local r = self:eSim(Y, { t1 = 0, pre = 0, side = P.side, from = s, rhoK = k, mg = T.E_MARGIN_LATE })
                if r ~= nil and (h.best == nil or r.score < h.best.score) then
                    h.best, h.bestK = r, k
                end
                return
            end
            if h.best == nil then
                self:kTurnRetry(h, string.format("pas la place pour le recul au rayon réel %.1f m", Y.R))
                return
            end
            h.rhoK = h.bestK
            h.best.t1, h.best.pre, h.best.side, h.best.fwdK = P.t1, P.pre, P.side, P.fwdK
            Y.plan = h.best
            P = h.best
            self:yDrawRefs(Y)
            log("%s : demi-tour dans la fourrière, suite au rayon réel %.1f m : %.1f m %s le long du bord, recul braqué %.1f m (rayon %.1f m), recul droit %.1f m",
                self:name(), Y.R, math.abs(P.L), P.L >= 0 and "en avant" or "en arrière", P.rv, P.rho, P.back)
        end
        -- le long du bord : arrêt quand le recul braqué (rayon prévu) finit sur l'axe
        local rho = Y.R * h.rhoK
        local eEnd, psi = eRevEnd(Y, s, rho)
        local sp = math.sin(psi)
        local Lr = math.abs(sp) > 0.2 and -eEnd / sp or 0
        if h.dir == nil then
            h.dir = Lr >= 0 and 1 or -1
            h.th0 = s.th
            h.dist, h.px, h.pz = 0, px, pz
        end
        h.dist = h.dist + math.sqrt((px - h.px) ^ 2 + (pz - h.pz) ^ 2)
        h.px, h.pz = px, pz
        if h.ending or Lr * h.dir <= T.E_LAT_OK or h.dist > math.abs(P.L) + 5 then
            if not h.ending then
                h.ending = true
                log("%s : demi-tour dans la fourrière, %.1f m %s le long du bord (prévu %.1f m), recul prévu à %.2f m de l'axe",
                    self:name(), h.dist, h.dir > 0 and "en avant" or "en arrière", math.abs(P.L), eEnd)
            end
            eStop(self, io, dt)
            return
        end
        local s2 = yCopy(s)
        yMove(s2, math.max(0, math.min(0.5, Lr * h.dir)) * h.dir, 0) -- jamais au-delà de la droite prévue
        local ok, why = self:yOk(Y, s2)
        if not ok then
            h.ending = true
            log("%s : demi-tour dans la fourrière, le long du bord arrêté (%s) à %.1f m, recul prévu à %.2f m de l'axe", self:name(), why, h.dist, eEnd)
            eStop(self, io, dt)
            return
        end
        local hold = F.clamp(-F.wrap(s.th - h.th0) * 3 * h.dir, -1, 1) -- en recul, braquage inversé pour tenir le cap
        leg.reverse = h.dir < 0 -- capteur arrière en recul
        io:drive(dt, hold, math.abs(Lr) < 1.5 and T.Y_SLOW_KMH or T.Y_REV_KMH, h.dir > 0)
        return
    end
    if h.kind == "erev" then
        if h.dist == nil then
            h.dist, h.px, h.pz = 0, px, pz
        end
        h.dist = h.dist + math.sqrt((px - h.px) ^ 2 + (pz - h.pz) ^ 2)
        h.px, h.pz = px, pz
        local psi = yPsi(Y, s)
        if not h.ending and (math.abs(psi) <= T.E_DONE or (h.sg ~= nil and psi * h.sg < 0) or h.dist > T.E_REV_MAX) then
            h.ending = true
            local _, e = yRow(Y, s, 0)
            log("%s : demi-tour dans la fourrière, recul braqué fini : %.1f m (prévu %.1f m), machine à %.1f° de l'axe, %.2f m de l'axe",
                self:name(), h.dist, P.rv, math.deg(psi), e)
        end
        if h.ending then
            eStop(self, io, dt)
            return
        end
        -- rayon qui finit sur l'axe, recalculé à chaque image ; sous E_FREEZE, braquage gardé
        local sg = psi >= 0 and 1 or -1
        h.sg = h.sg or sg
        if math.abs(psi) > T.E_FREEZE or h.frac == nil then
            local _, e = yRow(Y, s, 0)
            local den = sg * (1 - math.cos(psi))
            local rho = den ~= 0 and e / den or -1
            local frac
            if rho <= 0 then
                frac = sg
            else
                frac = sg * F.clamp(Y.R / rho, 0, 1)
            end
            h.frac = frac
        end
        local frac = h.frac
        if math.abs(psi) <= T.E_FREEZE and math.abs(frac) < 0.15 then
            frac = sg * 0.15
        end
        local s2 = yCopy(s)
        yMove(s2, -0.5, frac / Y.R)
        local ok, why = self:yOk(Y, s2, true)
        if not ok then
            io:hold(dt)
            self:kTurnRetry(h, "recul braqué : " .. why)
            return
        end
        leg.reverse = true
        io:drive(dt, frac, math.abs(psi) < T.Y_SLOW and T.Y_SLOW_KMH or T.Y_REV_KMH, false)
        return
    end
    if h.kind == "eback" then
        local aF = yRow(Y, s, Y.fk or Y.fm)
        if h.dist == nil then
            h.dist, h.px, h.pz = 0, px, pz
        end
        h.dist = h.dist + math.sqrt((px - h.px) ^ 2 + (pz - h.pz) ^ 2)
        h.px, h.pz = px, pz
        if h.ending or aF <= -T.E_GAP or h.dist > T.E_BACK_MAX then
            if not h.ending then
                h.ending = true
                if h.dist > 0.2 then
                    log("%s : demi-tour dans la fourrière, recul droit dans l'axe : %.1f m, arracheur à %.1f m du début du rang", self:name(), h.dist, -aF)
                end
            end
            eStop(self, io, dt)
            return
        end
        local s2 = yCopy(s)
        yMove(s2, -0.5, 0)
        local ok, why = self:yOk(Y, s2)
        if not ok then
            h.ending = true
            log("%s : demi-tour dans la fourrière, recul droit arrêté (%s) : arracheur %.1f m dans le rang", self:name(), why, aF)
            eStop(self, io, dt)
            return
        end
        -- recul droit : cap tenu sur l'axe (en recul, roues à gauche = cap vers la droite)
        leg.reverse = true
        io:drive(dt, F.clamp(yPsi(Y, s) * 3, -1, 1), T.Y_SLOW_KMH, false)
        return
    end
    -- ein : avance droite, milieu de la zone de travail conduit sur l'axe du rang suivant
    local a, e = yRow(Y, s)
    local aFront = yRow(Y, s, Y.fk or Y.fm) -- [FP arracheuse-coupe-reelle] la coupe (repères avant), pas le milieu des repères
    local herr = math.abs(yPsi(Y, s))
    if h.chk == nil or h.chk >= 10 then
        h.chk = 0
        local ok, why = self:yOk(Y, s, true)
        if not ok and a < 0 then
            io:hold(dt)
            self:kTurnRetry(h, "entrée : " .. why)
            return
        end
    end
    h.chk = h.chk + 1
    if a >= 0 and math.abs(e) > T.Y_LOST then
        io:hold(dt)
        self:kTurnAbort(h, string.format("zone de travail à %.1f m de l'axe du rang", e))
        return
    end
    local L = h.L
    self:rootEdgeAlign(h, Y, aFront, herr) -- [FP arracheuse-demi-tour-radar] coupe calée sur le bord du rang avant la baisse
    if aFront >= -T.Y_LOWER_LEAD and self.toolCmd ~= "down" and self.an.down[L] then
        self.loweredAt = L
        self.toolTimeoutLogged = false
        self:toolDown(string.format("demi-tour dans la fourrière, coupe à %.1f m du début du demi-tour (%.1f m avant le début du rang du plan), milieu à %.2f m de l'axe, machine à %.1f° de l'axe", math.max(0, -aFront), (Y.cropBack or 0) - aFront, e, math.deg(herr)), L)
        self:startRowStats(L)
        self.forceLower = nil
    end
    if h.logged == nil and a >= 0 then
        h.logged = true
        log("%s : demi-tour dans la fourrière : milieu de la zone de travail au début du rang %s à %.2f m de l'axe, machine à %.1f° de l'axe", self:name(), tostring(Y.row), e, math.deg(herr))
    end
    -- [FP arracheuse-coupe-reelle] main rendue dès que le milieu des repères a passé le début du rang du plan (la coupe est
    -- alors 3 m dedans)
    local aRow = yRow(Y, s, Y.fm) - (Y.cropBack or 0)
    local fast = (a >= T.Y_IN_FAST or (Y.fk > Y.fm and aRow >= T.Y_IN_ROW)) and herr <= T.Y_ALIGN_FAST and math.abs(e) <= T.Y_LAT_FAST and self.toolCmd == "down"
        and self:toolReady() -- [FP arracheuse-demi-tour-rapide] outil au travail, dans l'axe : vitesse de travail tout de suite
    if (a >= T.Y_IN and herr <= T.Y_ALIGN) or a >= T.Y_IN_MAX or fast then
        local w = self.wps[L]
        local k = math.min(L + 1, #self.wps)
        while k < #self.wps and ((self.wps[k].x - w.x) * h.dx + (self.wps[k].z - w.z) * h.dz) <= a - (Y.cropBack or 0) + 1 do
            k = k + 1
        end
        self.joinIdx = k
        self.fpRootTurn = nil
        log("%s : demi-tour dans la fourrière fini : coupe %.1f m dans le rang, %.2f m de l'axe, machine à %.1f° de l'axe : suivi du rang au point %d, bennes permises",
            self:name(), aFront - (Y.cropBack or 0), e, math.deg(herr), k)
        self:rootTurnTrace("fini", h) -- [FP arracheuse-demi-tour-radar]
        self:endLeg()
        return
    end
    if self.toolCmd == "down" and aFront >= 0 and not self:toolReady() then
        io:hold(dt)
        return
    end
    leg.reverse = false
    io:drive(dt, yFrac(Y, s), T.Y_IN_KMH, true)
end
-- [FP-FIN arracheuse-demi-tour-equerre]

-- [FP-DEBUT arracheuse-demi-tour-radar]
-- Demi-tour de l'arracheuse en bout de rang : ce que voit le radar (FieldWorkTaskRadar, 20 m autour : arbres, poteaux,
-- murets, engins) devient des zones d'obstacle du demi-tour, comme les obstacles déjà connus. Le choix (chaque essai
-- simulé, machine entière arracheur compris) et la conduite (machine regardée 0,5 m devant à chaque image, recalcul
-- sinon) les évitent. Cases voisines regroupées en cercles ; rafraîchies toutes les RT_MS ms pendant le demi-tour.
-- Case jamais vue = rien (le radar regarde tout autour en 2 s).
T.RT_ON = true
T.RT_MS = 250          -- ms entre deux lectures du radar pendant le demi-tour
T.RT_RANGE = 20        -- m autour du tracteur
T.RT_MERGE = 0.6       -- m : case à moins de ça d'un groupe = même groupe
T.RT_SPAN = 1.0        -- m : un groupe ne dépasse pas ça de côté (un muret = une file de petits cercles, pas un grand)
T.RT_MAX = 120         -- groupes au plus (les plus proches)
T.RT_LOW = 0.2         -- m : objet plus bas que ça au-dessus du sol ignoré
T.RT_CELL = 0.25       -- m : demi-case du radar ajoutée au rayon du groupe
T.RT_KINDS = { fixe = true, engin = true }

function T:radarTurnZones(Y, force, s)
    local io = self.io
    if not T.RT_ON or Y == nil or io == nil or io.radarAround == nil then
        return
    end
    local now = io.now ~= nil and io:now() or 0
    if not force and Y.rzAt ~= nil and now - Y.rzAt < T.RT_MS then
        return
    end
    Y.rzAt = now
    local px, pz = io:tractorPose()
    local okA, cells = pcall(io.radarAround, io, px, pz, T.RT_RANGE)
    if not okA or type(cells) ~= "table" then
        return
    end
    local top = io.radarHeight ~= nil and io:radarHeight() or nil
    local groups = {}
    for _, c in ipairs(cells) do -- triées du plus proche
        if T.RT_KINDS[c.kind] and (c.hi or 0) >= T.RT_LOW and (top == nil or (c.lo or 0) <= top) then
            local g
            for _, q in ipairs(groups) do
                if c.x >= q.x1 - T.RT_MERGE and c.x <= q.x2 + T.RT_MERGE and c.z >= q.z1 - T.RT_MERGE and c.z <= q.z2 + T.RT_MERGE
                    and math.max(q.x2, c.x) - math.min(q.x1, c.x) <= T.RT_SPAN and math.max(q.z2, c.z) - math.min(q.z1, c.z) <= T.RT_SPAN then
                    g = q
                    break
                end
            end
            if g == nil then
                if #groups >= T.RT_MAX then
                    break
                end
                g = { x1 = c.x, x2 = c.x, z1 = c.z, z2 = c.z, n = 0, kind = c.kind, name = c.name }
                groups[#groups + 1] = g
            end
            g.x1, g.x2 = math.min(g.x1, c.x), math.max(g.x2, c.x)
            g.z1, g.z2 = math.min(g.z1, c.z), math.max(g.z2, c.z)
            g.n = g.n + 1
        end
    end
    local zs = {}
    Y.pen0 = Y.pen0 or {}
    if s == nil then
        local hx, hz
        px, pz, hx, hz = io:tractorPose()
        s = { x = px, y = -pz, th = F.heading(hx, hz) }
    end
    for _, g in ipairs(groups) do
        local z = { x = (g.x1 + g.x2) / 2, z = (g.z1 + g.z2) / 2, radius = math.sqrt((g.x2 - g.x1) ^ 2 + (g.z2 - g.z1) ^ 2) / 2 + T.RT_CELL,
            radar = true, kind = g.kind, name = g.name }
        zs[#zs + 1] = z
        if s and Y.pen0 ~= nil then
            -- machine déjà dedans (objet vu tard) : seulement refusé si elle s'y enfonce
            Y.pen0[z] = math.max(-99, T.yZonePen(Y, s, z, 0))
        end
    end
    Y.rz = zs
    if force or (Y.rzLogN ~= #zs and now - (Y.rzLogAt or -1e9) >= 2000) then
        Y.rzLogN, Y.rzLogAt = #zs, now
        local near = zs[1]
        log("%s : demi-tour : radar, %d objet(s) à moins de %.0f m%s", self:name(), #zs, T.RT_RANGE,
            near ~= nil and string.format(" (le plus proche : %s %s en (%.1f, %.1f), rayon %.1f m)", tostring(near.kind), tostring(near.name or "?"), near.x, near.z, near.radius) or "")
    end
end

-- Entrée du rang suivant : bord de la culture mesuré devant la coupe (GM:cropEdge) quand l'arracheur arrive à
-- RT_EDGE_AT m du début du rang, machine dans l'axe ; décalage de RT_EDGE_MIN à RT_EDGE_MAX m : axe du rang suivi
-- décalé d'autant (une fois), la coupe arrive sur le bord du rang avant la baisse
T.RT_EDGE_AT = 4       -- m : arracheur à ça du début du rang : mesure
T.RT_EDGE_MIN = 0.15   -- m : moins = rien (recouvrement du plan)
T.RT_EDGE_MAX = 0.6    -- m : plus = mesure pas crue (trou dans la culture, autre rang)
T.RT_EDGE_COVER = 0.3  -- part de la coupe au moins déjà sur la culture
T.RT_EDGE_HEAD = math.rad(5)

function T:rootEdgeAlign(h, Y, aFront, herr)
    local io = self.io
    if h.edgeDone or io == nil or io.cropEdge == nil or aFront < -T.RT_EDGE_AT or aFront >= -T.Y_LOWER_LEAD or herr > T.RT_EDGE_HEAD then
        return
    end
    h.edgeDone = true
    local ox, oz = io:toolPose()
    local _, _, hx, hz = io:tractorPose()
    local half = (tonumber(self.geo ~= nil and self.geo.width) or 3) / 2
    local ahead = math.max(2, -aFront + 1) + math.max(0, (Y.fk or Y.fm) - Y.fm) -- depuis le milieu des repères
    local okE, r = pcall(io.cropEdge, io, ox, oz, hx, hz, half, ahead)
    if not okE or type(r) ~= "table" then
        log("%s : demi-tour : bord du rang %s pas lisible avant la baisse", self:name(), tostring(Y.row))
        return
    end
    local sh = tonumber(r.shift)
    if not r.ok or sh == nil then
        log("%s : demi-tour : aucun bord de culture devant la coupe (rang %s, %.0f %% de la coupe sur la culture) : axe du plan gardé", self:name(), tostring(Y.row), (r.cover or 0) * 100)
        return
    end
    if math.abs(sh) < T.RT_EDGE_MIN or math.abs(sh) > T.RT_EDGE_MAX or (r.cover or 0) < T.RT_EDGE_COVER then
        log("%s : demi-tour : bord du rang %s mesuré à %.2f m (%.0f %% de la coupe sur la culture) : axe du plan gardé", self:name(), tostring(Y.row), sh, (r.cover or 0) * 100)
        return
    end
    -- + = gauche de la coupe (cap hx, hz) ; repère du calcul : y = -z
    Y.sx, Y.sy = Y.sx + sh * hz, Y.sy + sh * hx
    log("%s : demi-tour : bord du rang %s mesuré à %.2f m %s : axe décalé d'autant avant la baisse (%.0f %% de la coupe sur la culture)",
        self:name(), tostring(Y.row), math.abs(sh), sh > 0 and "à gauche" or "à droite", (r.cover or 0) * 100)
end

-- trace privée d'un demi-tour (GM:turnTraceStart / turnTraceEnd) : result nil = début
function T:rootTurnTrace(result, h)
    local io = self.io
    if io == nil then
        return
    end
    if result == nil then
        if io.turnTraceStart ~= nil then
            pcall(io.turnTraceStart, io, "demi-tour équerre")
        end
        return
    end
    if io.turnTraceEnd == nil then
        return
    end
    local Y = h ~= nil and h.y or nil
    local ox, oz = io:toolPose()
    if Y ~= nil and Y.sx ~= nil then
        pcall(io.turnTraceEnd, io, result, Y.sx, -Y.sy, Y.ux, -Y.uy, ox, oz)
    else
        pcall(io.turnTraceEnd, io, result, nil, nil, nil, nil, ox, oz)
    end
end
-- [FP-FIN arracheuse-demi-tour-radar]

-- [FP-DEBUT arracheuse-demi-tour-bord-biais]
-- culture du rang suivant qui commence avant le début du rang (bord de la culture en biais) : capteur de culture
-- sur toute la largeur de la coupe, en arrière du début du rang ; début du demi-tour recalé sur la culture la plus en
-- arrière (recul plus long, coupe baissée avant la culture)
T.RT_BACK_MAX = 12     -- m : recalage en arrière au plus
T.RT_BACK_STEP = 0.25  -- m : pas du capteur le long du rang
T.RT_BACK_LAT = 0.25   -- m : pas du capteur en travers de la coupe
T.RT_BACK_SIDE = 0.3   -- m : regardé aussi de chaque côté de la coupe (axe recalé ensuite, machine pas parfaitement droite)
T.RT_BACK_OUT = 0.5    -- m : ce que la culture vue seulement à côté de la coupe ajoute au plus
T.RT_BACK_GAP = 1.0    -- m sans culture après la dernière trouvée : fin de la recherche (restes isolés pas suivis)
T.RT_BACK_PAD = 0.3    -- m : marge derrière la culture la plus en arrière (coupe au sol avant elle)
T.RT_BACK_MIN = 0.2    -- m : en dessous, rien n'est changé
function T:rootCropStart(Y, width)
    local B = FPPlanBorder
    if B == nil or B.hasCrop == nil then
        return
    end
    local hw = math.max(0.5, (tonumber(width) or 3) / 2)
    local dx, dz = Y.ux, -Y.uy
    local lx, lz = dz, -dx
    local x0, z0 = Y.sx, -Y.sy
    -- culture la plus en arrière du début du rang, sur w m de part et d'autre de l'axe (nil : aucune)
    local function edge(w)
        local last, d, n = nil, 0, math.max(1, math.ceil(2 * w / T.RT_BACK_LAT))
        while d <= T.RT_BACK_MAX + 1e-6 and d - (last or 0) <= T.RT_BACK_GAP do
            for k = 0, n do
                local sl = -w + 2 * w * k / n
                local okC, c = pcall(B.hasCrop, x0 - dx * d + lx * sl, z0 - dz * d + lz * sl)
                if okC and c == true then
                    last = d
                    break
                end
            end
            d = d + T.RT_BACK_STEP
        end
        return last
    end
    local inCut, wide = edge(hw), edge(hw + T.RT_BACK_SIDE)
    if inCut == nil and wide == nil then
        return -- aucune culture au début du rang ni derrière
    end
    local last = math.max(inCut or 0, math.min(wide or 0, (inCut or 0) + T.RT_BACK_OUT)) + T.RT_BACK_PAD
    if last < T.RT_BACK_MIN then
        return
    end
    Y.sx, Y.sy = Y.sx - Y.ux * last, Y.sy - Y.uy * last
    Y.cropBack = last
    log("%s : demi-tour : culture du rang %s dès %.2f m avant le début du rang (capteur sur %.1f m de coupe), %.2f m avec %.1f m de chaque côté : début du demi-tour recalé de %.2f m en arrière",
        self:name(), tostring(Y.row), inCut or 0, hw * 2, wide or 0, T.RT_BACK_SIDE, last)
end
-- [FP-FIN arracheuse-demi-tour-bord-biais]

-- [FP-DEBUT arracheuse-demi-tour-fourriere]
-- Demi-tour de l'arracheuse : la fourrière est déjà arrachée (tours faits avant les rangs). Les petits restes de culture
-- qu'elle a laissés (pieds isolés, bords) ne bloquent plus le demi-tour : les roues ne comptent la culture que dans la
-- partie des rangs, à l'intérieur du dernier tour du plan. Tours pas encore faits (rangs d'abord) : rien de changé.
-- Réglages du véhicule « éviter la culture » (avoidFruit) et « limité au champ » (restrictToField) respectés :
-- Off = pas contrôlé ; Moyen = contrôlé (restes de culture de la fourrière arrachée pas comptés), et si aucun
-- demi-tour ne tient, bascule Off pour ce demi-tour ; Strict = toujours contrôlé, toute culture comptée.
-- Obstacles (connus et radar) toujours contrôlés.
local function settingOf(v, name)
    if AutoDrive == nil or AutoDrive.getSetting == nil then
        return true
    end
    local ok, val = pcall(AutoDrive.getSetting, name, v)
    if not ok or val == nil then
        return true
    end
    return val
end

function T.rootFieldSetting(v)
    return settingOf(v, "restrictToField")
end

function T:rootTurnModes(Y)
    Y.cropMode = settingOf(self.vehicle, "avoidFruit")
    Y.fieldMode = settingOf(self.vehicle, "restrictToField")
    local function txt(m)
        return m == false and "Off" or (m == "strict" and "Strict" or "Moyen")
    end
    log("%s : demi-tour : réglages éviter la culture %s, limité au champ %s", self:name(), txt(Y.cropMode), txt(Y.fieldMode))
end

function T:rootFieldFree(Y)
    local m = Y ~= nil and Y.fieldMode
    return m == false or (m == true and Y.offFallback == true)
end

function T:rootCropFree(Y, x, z)
    local m = Y ~= nil and Y.cropMode
    if m == nil then
        m = true
    end
    if m == false or (m == true and Y.offFallback) then
        return true
    end
    if m == "strict" then
        return false
    end
    return self:rootInHeadland(x, z)
end

function T:rootInHeadland(x, z)
    local hz = self.rootHeadZone
    if hz == nil then
        hz = { ok = false }
        self.rootHeadZone = hz
        local wps, maxRing, firstRow, lastHead = self.wps or {}, 0, nil, nil
        for k, w in ipairs(wps) do
            if w.kind == "headland" and tonumber(w.ring) ~= nil then
                maxRing = math.max(maxRing, tonumber(w.ring))
                lastHead = k
            elseif w.kind == "row" and firstRow == nil then
                firstRow = k
            end
        end
        if maxRing > 0 and firstRow ~= nil and lastHead ~= nil and lastHead < firstRow then
            local ring = {}
            for _, w in ipairs(wps) do
                if w.kind == "headland" and tonumber(w.ring) == maxRing and not w.reverse then
                    ring[#ring + 1] = { x = w.x, z = w.z }
                end
            end
            if #ring >= 3 then
                hz.ok, hz.ring, hz.lastHead = true, ring, lastHead
                log("%s : demi-tour : fourrière de %d tour(s) déjà arrachée, restes de culture dedans pas comptés", self:name(), maxRing)
            end
        end
    end
    if not hz.ok or (self.idx or 0) <= hz.lastHead then
        return false
    end
    local inside, ring = false, hz.ring
    local j = #ring
    for k = 1, #ring do
        local a, b = ring[k], ring[j]
        if (a.z > z) ~= (b.z > z) and x < (b.x - a.x) * (z - a.z) / (b.z - a.z) + a.x then
            inside = not inside
        end
        j = k
    end
    return not inside
end
-- [FP-FIN arracheuse-demi-tour-fourriere]

-- [FP-DEBUT arracheuse-coupe-au-travail]
-- Arracheuses et récolteuses de légumes, coupe devant (innerLong) : la coupe entre dans la culture baissée et en marche.
-- (25/12, Ventor 4150 champ 56, 1.8.0.9 : après un chemin sans ligne d'approche, coupe baissée au début même de la ligne,
-- 11,6 km/h, point 1831 ; après un virage du catalogue conduit par le tracteur, coupe baissée 10 m après le début du
-- côté suivant, point 1979 : 4 m de culture laissés)
-- 1) chemin suivi d'une ligne d'approche trop courte : baisse déjà sur la fin du chemin, comptée à la vraie coupe ;
-- 2) coupe pas encore baissée et déjà CUT_LATE m après le début, culture debout derrière elle : recul au début ;
-- 3) au travail : coupe pas baissée ou pas en marche plus de CUT_OFF_MS : arrêt, baisse et mise en marche relancées,
--    CUT_TRIES fois au plus ; la culture passée entre-temps est reprise en reculant.
T.CUT_QUEUE = 1      -- m : ligne d'approche plus courte que ça = pas de place pour baisser dessus
T.CUT_NEAR = 8       -- m : fin du chemin ou du virage : la coupe ne se baisse et ne recule que là
T.CUT_LATE = 1.5     -- m : coupe plus loin que ça après le début sans travailler = recul
T.CUT_LATE_MAX = 25  -- m : recul au début du rang, au plus
T.CUT_ANGLE = math.rad(35) -- biais de la machine au plus pour ce recul
T.CUT_ALIGNED = math.rad(12) -- virage pas fini : recul tout de suite seulement sous ce biais, sinon à la fin du virage
T.CUT_SIDE = 4       -- m : écart de côté du tracteur au plus pour ce recul
T.CUT_OFF_MS = 1500  -- ms : coupe commandée en bas et pas au travail plus longtemps que ça = arrêt
T.CUT_AGAIN_MS = 1500 -- ms entre deux relances
T.CUT_TRIES = 4

-- moins de CUT_NEAR m avant le bout du tronçon hors plan en cours (au départ, l'outil peut être sur le rang par hasard)
function T:cutLegNear()
    local leg = self.leg
    return leg ~= nil and leg.ref ~= nil and leg.ref.sEnd - (leg.lastS or 0) <= T.CUT_NEAR
end

-- file finie par une ligne d'approche trop courte pour y baisser la coupe (chemin puis 0 m)
function T:cutShortQueue()
    if not self:innerLong() or self.opts ~= nil and self.opts.vineRows ~= nil or not self:cutLegNear() then
        return false
    end
    local len = 0
    for _, l in ipairs(self.queue) do
        if not l.virtual or l.reverse or l.label ~= "approche" or l.ref == nil then
            return false
        end
        len = len + l.ref.sEnd
    end
    return len <= T.CUT_QUEUE
end

-- distance de la vraie coupe devant le point suivi de l'outil (milieu des repères)
function T:cutFront()
    local ox, oz = self.io:toolPose()
    local _, _, hx, hz = self.io:tractorPose()
    return self:rootCutAhead(ox, oz, hx, hz)
end

-- culture debout sur les len premiers m du rang depuis (x, z), sens dx, dz ; pas de lecture possible : oui
function T:cutCropLeft(x, z, dx, dz, len)
    local B = FPPlanBorder
    if B == nil or B.hasCrop == nil then
        return true
    end
    local lx, lz = F.left(dx, dz)
    local q = (tonumber(self.geo.width) or 3) / 4
    local n = 0
    for d = 0.5, len, 0.5 do
        for i = -1, 1 do
            local ok, c = pcall(B.hasCrop, x + dx * d + lx * q * i, z + dz * d + lz * q * i)
            if ok and c == true then
                n = n + 1
            end
        end
    end
    return n >= 3
end

-- recul pour remettre la coupe devant le point (x, z) du rang (sens dx, dz), dont elle est over m trop loin ; ensuite
-- baisse au point i du plan et suite au point i + 1. true si le recul part
function T:cutBack(i, over, x, z, dx, dz, why)
    local w = self.wps[i + 1]
    if w == nil or over > T.CUT_LATE_MAX or self.cutBackAt == i or w.reverse or F.isManeuverPoint(w) then
        return false
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    local lx, lz = F.left(dx, dz)
    local lat = (px - x) * lx + (pz - z) * lz
    local virtual = self.leg ~= nil and self.leg.virtual
    if virtual and not self:cutLegNear() or math.abs(F.angle(dx, dz, hx, hz)) > (virtual and T.CUT_ALIGNED or T.CUT_ANGLE) or math.abs(lat) > (virtual and 1 or T.CUT_SIDE)
        or not self:cutCropLeft(x, z, dx, dz, over) then
        return false
    end
    -- le tracteur recule sur la ligne du rang prolongée, coupe devant le début de sa course de baisse
    local fm = (ox - px) * dx + (oz - pz) * dz
    local goal = -fm - self:cutFront() - FieldWorkTask.LOWER_MIN - FieldWorkTask.LOWER_EXTRA
    local from = (px - x) * dx + (pz - z) * dz
    local blend = math.max(3, 6 * math.abs(lat))
    local pts, t = { { x = px, z = pz } }, 0.5
    while from - t > goal do
        local k = F.clamp(1 - t / blend, 0, 1)
        local s, l = from - t, lat * k * k * (3 - 2 * k)
        local qx, qz = x + dx * s + lx * l, z + dz * s + lz * l
        local free = self.io.onField == nil or self.io:onField(qx, qz)
        for _, zn in ipairs(self.obstacleZones or {}) do
            free = free and (zn.x == nil or (qx - zn.x) ^ 2 + (qz - zn.z) ^ 2 > (zn.radius or 1) ^ 2)
        end
        if not free then
            break
        end
        pts[#pts + 1] = { x = qx, z = qz }
        t = t + 0.5
    end
    if t < T.CUT_LATE then
        log("%s : coupe %.1f m après le début du rang au point %d (%s) : pas de place derrière pour reculer, départ d'ici", self:name(), over, i, why)
        self.cutBackAt = i
        return false
    end
    if self.toolCmd == "down" then
        self:toolUp("recul au début du rang", i)
    end
    local leg = self:virtualLeg(pts, true, "tractor", "début du rang", F.REVERSE_SPEED, true)
    leg.angleBack = { stop = true }
    self.cutBackAt = i
    self.obs = nil
    self.cutAfterTurn = nil
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = i + 1
    self.loweredAt = nil
    self.missedLower, self.lowerTarget = nil, nil
    self.forceLower = i
    self:setState("manoeuvre")
    log("%s : coupe %.1f m après le début du rang au point %d sans travailler (%s) : recul de %.1f m, puis départ coupe baissée", self:name(), over, i,
        why, t)
    return true
end

-- coupe pas encore baissée au point de baisse i, along m avant lui (négatif : après) : true si un recul part ou s'il
-- faut d'abord finir le virage
function T:cutLate(i, along, dx, dz)
    local leg = self.leg
    if leg == nil or self.toolCmd == "down" or not self:innerLong() or (self.opts ~= nil and self.opts.vineRows ~= nil)
        or -along < T.CUT_LATE or self.hereLower == i or not (leg.virtual or self.cutAfterTurn) or self.cutBackAt == i then
        return false -- reprise sur place : la coupe se baisse là où elle est
    end
    local w = self.wps[i]
    if w.rootEntry == true then
        return false -- dégagement d'entrée : ses propres règles (ventor-baisse-entree)
    end
    if self:cutBack(i, -along, w.x, w.z, dx, dz, "baisse pas faite avant") then
        return true
    end
    -- virage pas fini, machine encore trop en biais pour reculer sur le rang : pas de baisse au milieu du rang, recul après
    if leg.virtual and self.cutBackAt ~= i and leg.ref ~= nil and (leg.lastS or 0) < leg.ref.sEnd - T.CUT_LATE and -along < T.CUT_LATE_MAX then
        return self:cutCropLeft(w.x, w.z, dx, dz, -along)
    end
    return false
end

-- relances en cours : toolReady attend leur fin avant de passer outre
function T:cutPending()
    return self.cutOff ~= nil and self:innerLong()
end

-- pendant le travail : true tant que la machine doit attendre sa coupe (ou qu'un recul part)
function T:cutWatch(leg)
    if self.toolCmd ~= "down" or leg.reverse or leg.mode ~= "tool" or self.lowerUnseen or self.toolCmdTime == nil
        or not self:innerLong() or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        self.cutOff = nil
        return false
    end
    local now = self.io:now()
    local c = self.cutOff
    if self.io:toolIsLowered() then
        self.cutOff = nil
        if c ~= nil and c.tries > 0 then
            local ox, oz = self.io:toolPose()
            local over = math.sqrt((ox - c.x) ^ 2 + (oz - c.z) ^ 2)
            log("%s : coupe de nouveau au travail après %.1f s et %d relance(s), %.1f m passés sans récolter", self:name(), (now - c.t) / 1000,
                c.tries, over)
            local i = self.idx - 1
            if over >= T.CUT_LATE and not leg.virtual and self.an.down[i] and self.wps[i + 1] ~= nil then
                local dx, dz = F.norm(self.wps[i + 1].x - self.wps[i].x, self.wps[i + 1].z - self.wps[i].z)
                self.cutBackAt = nil
                return self:cutBack(i, over, c.x, c.z, dx, dz, "coupe arrêtée")
            end
        end
        return false
    end
    if now - self.toolCmdTime < 1000 * (self.geo.lowerTime or 1) or self.cutGaveUp == self.toolCmdTime then
        return false -- baisse en cours, ou coupe jamais dite au travail : on continue comme avant
    end
    if c == nil then
        local ox, oz = self.io:toolPose()
        self.cutOff = { t = now, x = ox, z = oz, tries = 0, last = now }
        return false
    end
    if now - c.t < T.CUT_OFF_MS then
        return false
    end
    if now - c.last >= T.CUT_AGAIN_MS then
        if c.tries >= T.CUT_TRIES then
            log("%s : ATTENTION coupe toujours pas au travail après %d relances (%s) : on continue", self:name(), c.tries,
                tostring(FieldWorkTaskTool ~= nil and FieldWorkTaskTool.notLoweredWhy or "?"))
            self.cutGaveUp = self.toolCmdTime
            self.cutOff = nil
            return false
        end
        c.tries, c.last = c.tries + 1, now
        log("%s : coupe commandée en bas mais pas au travail (%s) : arrêt, relance %d", self:name(),
            tostring(FieldWorkTaskTool ~= nil and FieldWorkTaskTool.notLoweredWhy or "?"), c.tries)
        self.io:lowerTool()
        if self.io.keepToolOn ~= nil then
            self.io:keepToolOn()
        end
    end
    return c.tries > 0
end
-- [FP-FIN arracheuse-coupe-au-travail]

return T
