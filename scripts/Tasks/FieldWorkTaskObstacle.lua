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
function T:vineTurnRadius(p)
    local r0 = tonumber(p.tractorRadius)
    local hitch = p.hitch
    if self.opts ~= nil and self.opts.vineRows ~= nil and FPPlanVines ~= nil and FPPlanVines.TURN_MARGIN ~= nil and r0 ~= nil and r0 > 0
        and (hitch == nil or hitch.kind == nil or hitch.kind == "porte") then
        return math.min(p.turnRadius or math.huge, r0 + FPPlanVines.TURN_MARGIN)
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
    self:setState("obstacle")
    log("%s : obstacle %s en (%.1f, %.1f), rayon %.1f m, %s au point %d : arrêt et attente", self:name(), o.what or "", o.x, o.z, o.r or 0,
        inTurn and "pendant un demi-tour" or "sur un rang", self.idx)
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
    self:invalidRecalc()
end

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

-- manœuvre recalculée (catalogue) de la pose actuelle au début du rang L, l'obstacle en îlot ; true si retenue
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
    local dx, dz = F.moveDir(self.wps, L)
    local ctx = {
        from = { x = ox, z = oz, dir = { x = hx, z = hz } },
        to = { x = w.x, z = w.z, dir = { x = dx, z = dz } },
        turnRadius = self:vineTurnRadius(p), width = p.width, frontMarker = p.frontMarker, backMarker = p.backMarker, hitch = p.hitch,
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
        free = self:liveFree(),
    }
    -- (01/12) vigne : arrivée alignée dans le rang (ligne droite avant le premier piquet)
    local entryMins = self.opts.vineRows ~= nil and FPPlanVines ~= nil and M.bestAligned ~= nil and FPPlanVines.ENTRY_ALIGN or nil
    local ok, cand, why
    if entryMins ~= nil then
        ok, cand, why = pcall(M.bestAligned, ctx, entryMins)
        if ok and cand ~= nil and cand.valid ~= false then
            log("%s : vigne : manœuvre %s, %.1f m droits dans l'axe du rang avant son début", self:name(), tostring(cand.kind), cand.entryMin or 0)
        end
    else
        ok, cand, why = pcall(M.best, ctx)
    end
    if not ok or cand == nil or cand.valid == false then
        log("%s : manœuvre recalculée impossible (%s)", self:name(), tostring(ok and (why or (cand and cand.reason)) or cand))
        return false
    end
    local okP, pts = pcall(O.candidatePoints, {}, ctx, cand)
    if not okP or type(pts) ~= "table" or #pts < 2 then
        return false
    end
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
