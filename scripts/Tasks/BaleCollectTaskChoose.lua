-- [morceau] Choose : choix de la balle suivante. Suite de BaleCollectTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADBaleCollectTask = nil end -- [morceau]
local fpp = FarmPilotParts.BaleCollectTask -- [morceau]
local log, normalize, angleBetween, signedAngle, aimedGx = fpp.log, fpp.normalize, fpp.angleBetween, fpp.signedAngle, fpp.aimedGx -- [morceau]

-- (15/11) longueur de la courbe la plus courte (Dubins, rayon rho) de (x0, z0) sens h à (x1, z1) sens d ;
-- sans le module Dubins : droite + arcs, une boucle en plus si c'est trop près pour tourner
local function curveLength(x0, z0, hx, hz, x1, z1, dx, dz, rho)
    if ADDubins ~= nil and ADDubins.dubins_shortest_path ~= nil then
        local path = { qi = {}, param = {} }
        local q0 = { x0, -z0, math.atan2(-hz, hx) }
        local q1 = { x1, -z1, math.atan2(-dz, dx) }
        local ok, res = FarmPilotCall(ADDubins.dubins_shortest_path, ADDubins, path, q0, q1, rho)
        if ok and res == ADDubins.EDUBOK and path.param[3] ~= nil then
            return (path.param[1] + path.param[2] + path.param[3]) * rho
        end
    end
    local ex, ez = x1 - x0, z1 - z0
    local dist = math.sqrt(ex * ex + ez * ez)
    local ux, uz = normalize(ex, ez)
    local turn = math.rad(angleBetween(hx, hz, ux, uz) + angleBetween(ux, uz, dx, dz))
    local len = dist + rho * turn
    if dist < 2 * rho and turn > math.pi / 2 then
        len = len + math.pi * rho
    end
    return len
end

-- ------------------------------------------------------------------------------------------------------------
-- Choix de la balle et de la ligne d'approche
-- ------------------------------------------------------------------------------------------------------------
function ADBaleCollectTask:skipList()
    local skip = {}
    for b, _ in pairs(self.left) do
        skip[b] = true
    end
    for b, v in pairs(ADBaleCollectTask.claims) do
        if v ~= self.vehicle then
            if v == nil or v.isDeleted or v.ad == nil or not v.ad.stateModule:isActive() then
                ADBaleCollectTask.claims[b] = nil
            else
                skip[b] = true
            end
        end
    end
    return skip
end

function ADBaleCollectTask:candidates()
    local list, onField = ADBaleLoaderManager.findBales(self.loader, self.ctx.fieldNums, self.wrap, self:skipList())
    return list, onField
end

-- (15/11) balle suivante : celle qui coûte le moins à l'ensemble, en mètres roulés jusqu'à ce que le bras passe sur
-- elle. Pour chaque balle : tout droit si le tracteur est déjà dans l'axe, sinon chemin (courbe au rayon de
-- l'ensemble) jusqu'au début d'une ligne, dans HEADING_STEP sens essayés. Renvoie { c, line, cost, onLine, why }
-- obstacles : balles qu'une ligne ne doit pas passer sous le tracteur (par défaut list ; enrubanneuse : toutes)
function ADBaleCollectTask:chooseBale(list, geo, obstacles)
    obstacles = obstacles or list
    local tx, _, tz, hx, hz = self:tractorPose()
    local sx0, sz0 = tx + hx * ADBaleCollectTask.PATH_START, tz + hz * ADBaleCollectTask.PATH_START
    local fixed = ADBaleCollectTask.PATH_START + ADBaleCollectTask.PATH_END
    local best = nil
    local steps = math.max(1, math.floor(360 / ADBaleCollectTask.HEADING_STEP + 0.5))
    local armX, _, armZ = self:grabPosition()
    for _, c in ipairs(list) do
        -- 1. tout droit : ligne qui part du bras (un rang suit ainsi la trace des balles, sans zigzag), du tracteur,
        --    ou droit devant ; écarts du bras et du tracteur à la ligne comptés en plus
        local adx, adz = self:approachDir(c, aimedGx(geo))
        for i = 1, 3 do
            local dx, dz = normalize(c.x - armX, c.z - armZ)
            if i == 2 then
                dx, dz = adx, adz
            elseif i == 3 then
                dx, dz = hx, hz
            end
            local direct = self:lineFor(c, dx, dz, geo)
            if self:isOnLine(direct) then
                local along = (direct.p0x - tx) * dx + (direct.p0z - tz) * dz
                local armLateral = math.abs((armX - direct.tx) * direct.sx + (armZ - direct.tz) * direct.sz)
                local tractorLateral = math.abs((tx - direct.p0x) * direct.sx + (tz - direct.p0z) * direct.sz)
                local cost = along + geo.behind + ADBaleCollectTask.ON_LINE_LATERAL_COST * math.max(armLateral, tractorLateral)
                if best == nil or cost < best.cost then
                    local why = nil
                    if self:lineHitsBale(direct, c, obstacles, -along) then
                        cost = cost + ADBaleCollectTask.BODY_PENALTY
                        why = "autre balle sur la ligne"
                    end
                    if best == nil or cost < best.cost then
                        best = { c = c, line = direct, cost = cost, onLine = true, why = why }
                    end
                end
            end
        end
        -- 2. chemin jusqu'au début d'une ligne : sens du tracteur tourné de k x HEADING_STEP, et la ligne du tracteur
        for k = 0, steps do
            local dx, dz = adx, adz
            if k < steps then
                local a = math.rad(k * ADBaleCollectTask.HEADING_STEP)
                local ca, sa = math.cos(a), math.sin(a)
                dx, dz = hx * ca + hz * sa, -hx * sa + hz * ca
            end
            local line = self:lineFor(c, dx, dz, geo)
            local ex, ez = line.ax - dx * ADBaleCollectTask.PATH_END, line.az - dz * ADBaleCollectTask.PATH_END
            local cost = fixed + ADBaleCollectTask.PATH_OVERHEAD + curveLength(sx0, sz0, hx, hz, ex, ez, dx, dz, geo.rho) + line.back + geo.behind
            if best == nil or cost < best.cost then
                -- contrôles plus coûteux seulement pour une ligne qui peut passer devant
                local why = nil
                if not self:isFieldPoint(line.ax, line.az) or not self:isFieldPoint(ex, ez) then
                    cost = cost + ADBaleCollectTask.OFF_FIELD_PENALTY
                    why = "début de ligne hors du champ"
                end
                if (best == nil or cost < best.cost) and self:lineHitsBale(line, c, obstacles, -line.back) then
                    cost = cost + ADBaleCollectTask.BODY_PENALTY
                    why = (why ~= nil and (why .. ", ") or "") .. "autre balle sur la ligne"
                end
                if best == nil or cost < best.cost then
                    best = { c = c, line = line, cost = cost, onLine = false, why = why }
                end
            end
        end
    end
    if best ~= nil then
        best.turn = signedAngle(hx, hz, best.line.dx, best.line.dz)
    end
    return best
end

function ADBaleCollectTask:claim(bale)
    for b, v in pairs(ADBaleCollectTask.claims) do
        if v == self.vehicle then
            ADBaleCollectTask.claims[b] = nil
        end
    end
    if bale ~= nil then
        ADBaleCollectTask.claims[bale] = self.vehicle
    end
end

-- balle visée ratée : nouvel essai, ou laissée après MAX_TRIES
function ADBaleCollectTask:missed(why)
    local bale = self.target ~= nil and self.target.bale or nil
    local close = nil
    if bale ~= nil then
        self.tries[bale] = (self.tries[bale] or 0) + 1
        if self.tries[bale] >= ADBaleCollectTask.MAX_TRIES then
            self.left[bale] = true
            log("%s : balle laissée après %d essais (%s)", self:name(), self.tries[bale], tostring(why))
        else
            log("%s : balle ratée (%s), nouvel essai", self:name(), tostring(why))
            -- (15/11) ratée tout près (collée contre le tracteur, de biais) : recul pour repartir dans l'axe
            local d = self:distanceTo(self.target)
            if d < ADBaleCollectTask.ALIGN_CLOSE then
                close = d
            end
        end
    end
    self.target = nil
    self:claim(nil)
    self:setState("find")
    if close ~= nil then
        self:startBackOff("find", string.format("balle ratée à %.0f m du tracteur, trop près pour reprendre l'axe", close), false, ADBaleCollectTask.ALIGN_BACKOFF)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- À chaque image (fonction principale)
-- ------------------------------------------------------------------------------------------------------------
function ADBaleCollectTask:update(dt)
    self.timer = self.timer + dt
    local loader = self.loader
    if loader == nil or loader.isDeleted or not ADBaleLoaderManager.isAttached(loader, self.vehicle) then
        self:holdVehicle(dt)
        self:finish("noLoader")
        return
    end
    -- le bras attrape une balle (visée ou non) : chargement (en roulant depuis la ligne d'approche, sinon arrêté)
    -- (pas pendant le recul : le bras finit de se replier, on ne vise rien)
    if self.state ~= "grab" and self.state ~= "prepare" and self.state ~= "fold" and self.state ~= "backoff" and ADBaleLoaderManager.isBusy(loader) then
        self.countBefore = self.countBefore or ADBaleLoaderManager.loadedCount(loader)
        self:startGrab()
    end

    -- >> : fin demandée, une fois la balle en cours chargée (pas pendant un recul)
    if self.depositRequested and self.result == nil and self.state ~= "grab" and self.state ~= "backoff" then
        self:holdVehicle(dt)
        self:finish("continue")
        return
    end

    if self.state == "prepare" then
        self:holdVehicle(dt)
        if self.wrapper and ADBaleLoaderManager.isBusy(loader) then
            -- (15/11) balle déjà sur l'enrubanneuse (reprise, retour de la recharge) : finie et posée d'abord
            log("%s : une balle est déjà sur l'enrubanneuse (%s) : finie et posée d'abord", self:name(), ADBaleWrapper.stateText(loader))
            self:startGrab()
        elseif self.wrapper and not ADBaleWrapper.filmAvailable(loader) then
            -- (15/11) pas de film : pas la peine de déplier, recharge d'abord
            log("%s : pas de film sur l'enrubanneuse (%s)", self:name(), ADBaleWrapper.filmText(loader))
            self:finish("noFilm")
        elseif ADBaleLoaderManager.isInWorkPosition(loader) then
            self:setState("find")
        elseif self.timer >= ADBaleCollectTask.PREPARE_TIMEOUT then
            log(self.wrapper and "%s : l'enrubanneuse ne se déplie pas (bras hors de ses limites de repli)" or "%s : le bras de la remorque ne sort pas", self:name())
            self:finish("noWork")
        elseif not ADBaleLoaderManager.isBusy(loader) and not ADBaleLoaderManager.isUnloading(loader)
            and (self.lastRequest == nil or self.timer - self.lastRequest >= ADBaleCollectTask.REQUEST_INTERVAL) then
            -- même commande que la touche du jeu ; redemandée si le bras n'est toujours pas sorti
            self.lastRequest = self.timer
            ADBaleLoaderManager.setWorkPosition(loader, true)
        end
    elseif self.state == "find" then
        self:holdVehicle(dt)
        self:updateFind()
    elseif self.state == "planning" then
        self:updatePlanning(dt)
    elseif self.state == "drive" then
        self:updateDrive(dt)
    elseif self.state == "approach" then
        self:updateApproach(dt)
    elseif self.state == "backoff" then
        self:updateBackOff(dt)
    elseif self.state == "grab" and self.wrapper then
        self:updateWrapGrab(dt)
    elseif self.state == "fold" and self.wrapper then
        self:updateWrapFold(dt)
    elseif self.state == "grab" then
        if not self:updateGrabRoll(dt) then
            self:holdVehicle(dt)
        end
        if not ADBaleLoaderManager.isBusy(loader) or self.timer >= ADBaleCollectTask.GRAB_TIMEOUT then
            local now = ADBaleLoaderManager.loadedCount(loader)
            if now > (self.countBefore or now) or self.target ~= nil and ADBaleLoaderManager.rejectReason(loader, self.target.bale, self.wrap) ~= nil then
                self.picked = self.picked + math.max(1, now - (self.countBefore or now))
            end
            self.countBefore = nil
            self.target = nil
            self.rollLine = nil
            self:claim(nil)
            self:setState("find")
        end
    elseif self.state == "fold" then
        self:holdVehicle(dt)
        if not ADBaleLoaderManager.isInWorkPosition(loader) or self.timer >= ADBaleCollectTask.PREPARE_TIMEOUT then
            -- départ vers le dépôt bloqué par une balle juste devant : recul d'abord
            if not self.finalBackOffDone and (self.lastStartObstructed or self:baleInFront()) then
                self.finalBackOffDone = true
                if self:startBackOff("done", "balle ou obstacle juste devant le tracteur avant de repartir", true) then
                    return
                end
            end
            self:finished()
        elseif not ADBaleLoaderManager.isBusy(loader) and not self.foldRequested then
            self.foldRequested = ADBaleLoaderManager.setWorkPosition(loader, false)
        end
    end
end

-- balle suivante, ou fin
function ADBaleCollectTask:updateFind()
    local loader = self.loader
    if ADBaleLoaderManager.isFull(loader) then
        self:finish("full")
        return
    end
    local list, onField = self:candidates()
    self.onField = onField
    if #list == 0 then
        self:finish("noBales")
        return
    end
    -- (15/11) enrubanneuse sans film (et des balles à enrubanner) : pas de balle prise qui resterait bloquée sur la
    -- machine, recharge d'abord
    if self.wrapper and not ADBaleWrapper.filmAvailable(loader) then
        log("%s : plus de film sur l'enrubanneuse (%s), %d balle(s) encore à enrubanner", self:name(), ADBaleWrapper.filmText(loader), #list)
        self:finish("noFilm")
        return
    end
    local geo = self:trainGeometry()
    if geo == nil then
        log("%s : la remorque n'a pas de bras (nœud grabNode) : arrêt", self:name())
        self:finish("noWork")
        return
    end
    -- (15/11) enrubanneuse : les balles déjà enrubannées du champ comptent aussi comme obstacles sur la ligne
    local obstacles = nil
    if self.wrapper then
        local okO, all = FarmPilotCall(self.obstacleBales, self)
        obstacles = okO and all or nil
    end
    local plan = self:chooseBale(list, geo, obstacles)
    if plan == nil then
        self:finish("noBales")
        return
    end
    local c, line = plan.c, plan.line
    self.target = c
    self.line = line
    self.chosenAt = g_time or 0
    self:claim(c.bale)
    -- la plus proche, pour la trace (choix différent = virage évité)
    local nearestDist = math.huge
    for _, o in ipairs(list) do
        nearestDist = math.min(nearestDist, self:distanceTo(o))
    end
    local costText = string.format("coût %.0f m, sens %+.0f°%s%s", plan.cost, plan.turn or 0,
        plan.why ~= nil and (", " .. plan.why) or "",
        nearestDist < self:distanceTo(c) - 0.5 and string.format(", la plus proche à %.0f m", nearestDist) or "")
    if plan.onLine then
        log("%s : balle à %.0f m, déjà dans l'axe (bras à %.1f m de côté, visée décalée de %.0f cm), %s", self:name(), self:distanceTo(c), line.gx, (line.aim or 0) * 100, costText)
        self:startApproach()
        return
    end
    local pf = self.vehicle.ad.pathFinderModule
    pf:reset()
    pf:startPathPlanningTo({ x = line.ax, y = c.y, z = line.az }, { x = line.dx, z = line.dz })
    log("%s : balle à %.0f m (%d %s), %s, chemin vers la ligne d'approche (bras à %.1f m de côté, visée décalée de %.0f cm, %.1f m derrière le tracteur, rayon %.1f m)",
        self:name(), self:distanceTo(c), #list, self.wrapper and "à enrubanner" or "à ramasser", costText, line.gx, (line.aim or 0) * 100, line.behind, geo.rho)
    self:setState("planning")
end

--[==[ Mis de côté (15/11) : balle proche hors de l'axe = approche directe depuis le tracteur (il braquait à fond,
-- la remorque coupait le virage, bras passé à 7,5 / 8,2 / 8,9 m de la balle) ; le chemin fait maintenant la boucle
ADBaleCollectTask.MIN_PATH = 20             -- m : début de la ligne plus près que ça du tracteur = approche directe

    -- début de la ligne trop près pour un chemin (la ligne passe par le tracteur) : approche directe
    local tx, _, tz = self:tractorPose()
    if MathUtil.vector2Length(line.ax - tx, line.az - tz) < ADBaleCollectTask.MIN_PATH then
        -- une balle juste devant le tracteur : recul d'abord (le tracteur la pousserait)
        if self:baleInFront() and self:startBackOff("find", "balle proche juste devant le tracteur") then
            return
        end
        self:startDirect("balle proche, pas dans l'axe")
        return
    end
]==]

function ADBaleCollectTask:distanceTo(c)
    local tx, _, tz = self:tractorPose()
    return MathUtil.vector2Length(c.x - tx, c.z - tz)
end

-- la balle visée est-elle toujours à prendre ? (contrôle espacé)
function ADBaleCollectTask:targetStillValid(dt)
    self.checkTimer = self.checkTimer + dt
    if self.checkTimer < ADBaleCollectTask.CHECK_INTERVAL then
        return true
    end
    self.checkTimer = 0
    if self.target == nil then
        return false
    end
    return ADBaleLoaderManager.rejectReason(self.loader, self.target.bale, self.wrap) == nil
end

function ADBaleCollectTask:updatePlanning(dt)
    local pf = self.vehicle.ad.pathFinderModule
    if not pf:hasFinished() then
        pf:update(dt)
        self:holdVehicle(dt)
        return
    end
    local path = pf:getPath()
    if path == nil or #path < 2 then
        self:holdVehicle(dt)
        self.lastStartObstructed = pf.startObstructed == true
        if self.lastStartObstructed and self:startBackOff("find", "départ du chemin bloqué juste devant le tracteur") then
            return
        end
        -- (15/11) balle trop près pour s'aligner : recul d'abord (une fois par balle), puis nouveau calcul
        local tb = self.target ~= nil and self.target.bale or nil
        if tb ~= nil and not self.alignBackOff[tb] and self:distanceTo(self.target) < ADBaleCollectTask.ALIGN_CLOSE then
            self.alignBackOff[tb] = true
            if self:startBackOff("find", string.format("pas de chemin jusqu'à la ligne d'approche, balle à %.0f m : trop près pour s'aligner", self:distanceTo(self.target)), false, ADBaleCollectTask.ALIGN_BACKOFF) then
                return
            end
        end
        if self:startDirect("pas de chemin jusqu'à la ligne d'approche") then
            return
        end
        self:missed("pas de chemin jusqu'à la ligne d'approche")
        return
    end
    self.lastStartObstructed = false
    self.vehicle.ad.drivePathModule:setWayPoints(path)
    self:setState("drive")
end
