-- [morceau] Shovel : godet, grappin et axes. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf = fpp.log, fpp.nameOf -- [morceau]

local GRAB_SKIP = { AXIS_FRONTLOADER_ARM = true, AXIS_FRONTLOADER_ARM2 = true, AXIS_FRONTLOADER_TOOL = true }

function LoaderTask:findGrabs()
    self.fpGrabs = {}
    local o = self.shovel
    local tools = o ~= nil and o.spec_cylindered ~= nil and o.spec_cylindered.movingTools or nil
    if tools == nil then
        return
    end
    o.fpLoaderGrabClosed = o.fpLoaderGrabClosed or {}
    for _, t in pairs(tools) do
-- [FP-DEBUT Chargeur-fourche2 1.4.2.3]
        -- axe sans nom accepté ; AXIS_FRONTLOADER_TOOL de l'outil = grappin s'il n'est pas l'axe qui bascule le godet
        local skip = t.axis ~= nil and GRAB_SKIP[t.axis] and not (t.axis == "AXIS_FRONTLOADER_TOOL" and t ~= self.shovelRotator)
        if t.node ~= nil and not skip then
-- [FP-FIN Chargeur-fourche2 1.4.2.3]
            local g = { owner = o, tool = t }
            if t.rotMin ~= nil and t.rotMax ~= nil and t.rotMax > t.rotMin and t.rotSpeed ~= nil and t.curRot ~= nil then
                g.rot, g.axis, g.min, g.max, g.speed, g.values = true, t.rotationAxis or 1, t.rotMin, t.rotMax, math.abs(t.rotSpeed), t.curRot
            elseif t.transMin ~= nil and t.transMax ~= nil and t.transMax > t.transMin and t.transSpeed ~= nil and t.curTrans ~= nil then
                g.rot, g.axis, g.min, g.max, g.speed, g.values = false, t.translationAxis or 1, t.transMin, t.transMax, math.abs(t.transSpeed), t.curTrans
            end
            if g.axis ~= nil and g.values[g.axis] ~= nil and g.speed > 0 then
                local closed = o.fpLoaderGrabClosed[t]
                if closed == nil then
                    closed = g.values[g.axis]
                    o.fpLoaderGrabClosed[t] = closed
                end
                g.closed = closed
                g.open = math.abs(g.max - closed) >= math.abs(closed - g.min) and g.max or g.min
                self.fpGrabs[#self.fpGrabs + 1] = g
                log("%s : grappin « %s » (ferme %.2f, ouvert %.2f)", nameOf(self.vehicle), tostring(t.axis), g.closed, g.open)
            end
        end
    end
end

-- grappin vers target ; instant = tout de suite (fin du travail)
local function steerGrab(g, target, dt, instant)
    local cur = g.values[g.axis]
    if cur == target then
        return
    end
    local step = instant and math.huge or g.speed * dt
    if math.abs(target - cur) <= step then
        cur = target
    else
        cur = cur + (target > cur and step or -step)
    end
    g.values[g.axis] = math.min(math.max(cur, g.min), g.max)
    local t = g.tool
    if g.rot then
        setRotation(t.node, unpack(t.curRot))
    else
        setTranslation(t.node, unpack(t.curTrans))
    end
    pcall(SpecializationUtil.raiseEvent, g.owner, "onMovingToolChanged", t, g.speed, dt)
    if Cylindered ~= nil and Cylindered.setDirty ~= nil then
        pcall(Cylindered.setDirty, g.owner, t)
    end
    if g.owner.raiseDirtyFlags ~= nil and g.owner.spec_cylindered ~= nil then
        g.owner:raiseDirtyFlags(g.owner.spec_cylindered.cylinderedDirtyFlag)
    end
end

function LoaderTask:moveGrabs(open, dt, instant)
    for _, g in ipairs(self.fpGrabs or {}) do
        steerGrab(g, open and g.open or g.closed, dt or 16, instant)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Bras et godet : aussi sur le chargeur frontal (tracteur -> chargeur -> godet)
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:getVehicleShovel()
    UnloadBGATask.getVehicleShovel(self)
    if self.shovel == nil then
        return
    end
    local objects = { self.vehicle }
    for _, impl in pairs(AutoDrive.getAllImplements(self.vehicle, true)) do
        objects[#objects + 1] = impl
    end
    for _, o in ipairs(objects) do
        local tools = o.spec_cylindered ~= nil and o.spec_cylindered.movingTools or nil
        for _, axis in pairs(tools or {}) do
            if axis.axis == "AXIS_FRONTLOADER_ARM" and self.armMain == nil then
                self.armMain = axis
            elseif axis.axis == "AXIS_FRONTLOADER_ARM2" and self.armExtender == nil then
                self.armExtender = axis
            elseif axis.axis == "AXIS_FRONTLOADER_TOOL" and self.shovelRotator == nil then
                self.shovelRotator = axis
            end
        end
    end
    log("%s : godet « %s », bras %s, rallonge %s, godet %s", nameOf(self.vehicle), tostring(self.shovel.getName ~= nil and self.shovel:getName() or "?"),
        tostring(self.armMain ~= nil), tostring(self.armExtender ~= nil), tostring(self.shovelRotator ~= nil))
-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
-- [FP-DEBUT Chargeur-fourche2 1.4.2.3]
    self:fixRotator()
    self:logShovelAxes()
-- [FP-FIN Chargeur-fourche2 1.4.2.3]
    self:findGrabs()
-- [FP-FIN Chargeur-fourche 1.4.2.2]
end

-- [FP-DEBUT Chargeur-fourche2 1.4.2.3]
-- (29/11) Fourche Albutt : grappin pas trouvé en 1.4.2.2, et godet plein à 100 % sans arrêt.
-- - Basculement : si le chargeur a son axe AXIS_FRONTLOADER_TOOL et l'outil aussi, celui du chargeur bascule le
--   godet (UnloadBGATask prenait celui de l'outil, qui peut être le grappin) ; celui de l'outil devient le grappin.
-- - Log de tous les axes de l'outil et du chargeur (une fois par outil), et de la partie repliable.
-- - Partie repliable de l'outil (spec_foldable) : dépliée pendant le travail.
-- - Remplissage lu par réserve (fillUnit) : la plus pleine compte ; litres sans doublon.
-- - Log de chaque étape (état, action, godet %).
local function axesOf(o)
    return o ~= nil and o.spec_cylindered ~= nil and o.spec_cylindered.movingTools or {}
end

function LoaderTask:fixRotator()
    local vehicleTool = nil
    for _, t in pairs(axesOf(self.vehicle)) do
        if t.axis == "AXIS_FRONTLOADER_TOOL" then
            vehicleTool = t
        end
    end
    if vehicleTool == nil or self.shovelRotator == vehicleTool then
        return
    end
    for _, t in pairs(axesOf(self.shovel)) do
        if t == self.shovelRotator then
            log("%s : basculement du godet par le chargeur, l'axe de l'outil devient le grappin", nameOf(self.vehicle))
            self.shovelRotator = vehicleTool
            return
        end
    end
end

function LoaderTask:logShovelAxes()
    local o = self.shovel
    if o == nil or o.fpLoaderAxesLogged then
        return
    end
    o.fpLoaderAxesLogged = true
    local function dump(who, obj)
        for i, t in pairs(axesOf(obj)) do
            log("%s : axe %s n°%s « %s » rot %s..%s (cur %s, axe %s) trans %s..%s, %s", nameOf(self.vehicle), who, tostring(i), tostring(t.axis),
                tostring(t.rotMin), tostring(t.rotMax), tostring(t.curRot ~= nil and t.curRot[t.rotationAxis or 1] or nil), tostring(t.rotationAxis),
                tostring(t.transMin), tostring(t.transMax), t == self.shovelRotator and "bascule" or (t == self.armMain and "bras" or ""))
        end
    end
    dump("chargeur", self.vehicle)
    dump("outil", o)
    local f = o.spec_foldable
    log("%s : outil repliable %s (parties %s, deplie %s)", nameOf(self.vehicle), tostring(f ~= nil), tostring(f ~= nil and f.foldingParts ~= nil and #f.foldingParts or 0),
        tostring(o.getIsUnfolded ~= nil and o:getIsUnfolded() or "?"))
    for i, node in pairs(o.spec_shovel ~= nil and o.spec_shovel.shovelNodes or {}) do
        local u = node.fillUnitIndex
        log("%s : godet noeud %d reserve %s : %.0f / %.0f L", nameOf(self.vehicle), i, tostring(u), o:getFillUnitFillLevel(u) or 0, o:getFillUnitCapacity(u) or 0)
    end
end

-- partie repliable : dépliée au travail
function LoaderTask:unfoldTool()
    local o = self.shovel
    local f = o ~= nil and o.spec_foldable or nil
    if f == nil or f.foldingParts == nil or #f.foldingParts == 0 or o.getIsUnfolded == nil or o:getIsUnfolded() then
        return
    end
    if o.getFoldAnimTime ~= nil and o.setFoldState ~= nil and not self.fpUnfoldAsked then
        self.fpUnfoldAsked = true
        log("%s : deplie l'outil", nameOf(self.vehicle))
        pcall(o.setFoldState, o, f.turnOnFoldDirection or -1, false)
    end
end

-- remplissage : réserve la plus pleine (une réserve partagée par plusieurs noeuds comptée une fois)
function LoaderTask:getShovelFillLevel()
    local ratio = UnloadBGATask.getShovelFillLevel(self)
    local o = self.shovel
    if o == nil or o.spec_shovel == nil then
        return ratio
    end
    local seen, best, liters = {}, 0, 0
    for _, node in pairs(o.spec_shovel.shovelNodes) do
        local u = node.fillUnitIndex
        if u ~= nil and not seen[u] then
            seen[u] = true
            local l, c = o:getFillUnitFillLevel(u) or 0, o:getFillUnitCapacity(u) or 0
            liters = liters + l
            if c > 0 then
                best = math.max(best, l / c)
            end
        end
    end
    self.shovelFilledCapacity = liters
    return best
end

-- [FP-DEBUT Chargeur-fourche-sol 1.4.2.8]
-- (29/11) Demandes après la 1.4.2.7 :
-- - à vide, fourche au sol pour rouler (position « bas » d'origine = 1,1 m). Position « bas » godet vide :
--   EMPTY_LOW_HEIGHT m. getShovelHeight rend la hauteur réelle + (1,1 - EMPTY_LOW_HEIGHT), et la cible de 1,1 m du
--   code d'origine tombe donc à EMPTY_LOW_HEIGHT. Godet plein : 1,1 m comme avant.
-- - réglage des bras (montée à 6,5 m) fait une seule fois par chargeur : sens des axes gardés sur les axes.
-- - pas de conduite douce pour la tâche chargeur (taskType « LoaderTask » dans SMOOTH_SKIP_TASKS) : en marche
--   arrière demandée alors qu'il roulait encore en avant, elle ne mettait presque pas de gaz (log 10:28).
ADLoaderJob.EMPTY_LOW_HEIGHT = 0.15

function LoaderTask:getShovelHeight()
    local h = UnloadBGATask.getShovelHeight(self)
    if self.shovelTarget == self.SHOVELSTATE_LOW and (self.shovelFillLevel or 0) <= 0.01 then
        return h + (1.1 - ADLoaderJob.EMPTY_LOW_HEIGHT)
    end
    return h
end

function LoaderTask:handleInitAxis(dt)
    local arm, rot = self.armMain, self.shovelRotator
    local known = arm ~= nil and arm.moveUpSign ~= nil and (rot == nil or (rot.moveUpSign ~= nil and rot.horizontalPosition ~= nil))
        and (self.armExtender == nil or self.armExtender.moveUpSign ~= nil)
    if known then
        if not self.fpInitSkipLogged then
            self.fpInitSkipLogged = true
            log("%s : bras deja regles, pas de montee de la fourche", nameOf(self.vehicle))
        end
        self:handleShovel(dt)
        return true
    end
    return UnloadBGATask.handleInitAxis(self, dt)
end
-- [FP-FIN Chargeur-fourche-sol 1.4.2.8]

-- [FP-DEBUT Chargeur-bras-bas 1.4.3.0]
-- (29/11) Accord 12h57 : comme Courseplay, godet plein roulé bras bas (FULL_LOW_HEIGHT m) en sortie de
-- silo (recul, action 6) et vers la benne (action 7), au lieu de 1,1 m (position « bas ») et 2,1 m (position
-- « route »). Levée à 4,7 m inchangée : RAISE_DIST = 12 m
-- se mesure entre les centres des véhicules ; godet à environ 7 m du centre de la benne, comme Courseplay. Même méthode que la fourche vide : la
-- hauteur rendue est décalée pour que la cible d'origine tombe à FULL_LOW_HEIGHT. Trajets par la route
-- (leaveByRoad) et autres actions : inchangés.
ADLoaderJob.FULL_LOW_HEIGHT = 0.3
local fpHeightBeforeBrasBas = LoaderTask.getShovelHeight
function LoaderTask:getShovelHeight()
    local h = fpHeightBeforeBrasBas(self)
    if (self.shovelFillLevel or 0) > 0.01
        and (self.action == self.ACTION_REVERSEFROMLOAD or self.action == self.ACTION_DRIVETOUNLOAD_INIT) then
        if self.shovelTarget == self.SHOVELSTATE_LOW then
            return h + (1.1 - ADLoaderJob.FULL_LOW_HEIGHT)
        elseif self.shovelTarget == self.SHOVELSTATE_TRANSPORT then
            return h + (2.1 - ADLoaderJob.FULL_LOW_HEIGHT)
        end
    end
    return h
end
-- [FP-FIN Chargeur-bras-bas 1.4.3.0]

-- [FP-DEBUT Chargeur-fourche-plate 1.4.4.5]
-- (29/11 soir, log 19h50-19h54 en 1.4.4.4, capture : « la fourche ne pose pas au sol et pas droite »,
-- « il démarre pas », « zig-zag en reculant »)
-- Causes :
-- 1. La position « bas » d'origine relève la fourche de 0,3 rad (log : angle 75 deg) et vise 1,1 m. Le décalage de
--    hauteur des 1.4.2.8/1.4.3.0 (getShovelHeight) visait 0,15 m avec la fourche relevée : impossible (pointe au
--    plus bas 0,40 m), donc l'état restait « ? » et il attendait 7 s (minuterie d'origine) avant de partir.
-- 2. Zig-zag : sur l'articulée, l'angle vers la cible bouge de 35 deg quand elle braque ; la stratégie d'origine
--    change alors de sens chaque seconde (AR-gauche / AV) et la marche avant n'a jamais le temps de prendre :
--    il recule sans fin (cible 5 -> 21 m).
-- Correctifs :
-- - Hauteur réelle partout (plus de décalage) ; moveShovelToTarget propre au chargeur (copie de celle d'origine,
--   seules les positions basses changent) : vide = fourche À PLAT (angle horizontal calibré) à FLAT_HEIGHT m ;
--   plein en sortie de silo (action 6) et vers la benne (action 7) = bras bas à FULL_LOW_HEIGHT m, fourche
--   relevée ; position atteinte à HEIGHT_TOL près pour les hauteurs < 1 m.
-- - Articulée : une stratégie de conduite gardée au moins STRAT_HOLD ms (remise à zéro à chaque changement
--   d'action) ; vers le point commun (action 0), marche avant tant que l'angle vers la cible reste sous
--   ART_FWD_ANGLE deg (elle tourne court), manoeuvre arrière seulement au-delà. Autres actions : choix d'origine.
ADLoaderJob.FLAT_HEIGHT = 0.12
ADLoaderJob.DRIVE_EMPTY_HEIGHT = 0.5 -- (1.4.7.7) fourche vide en roulant, hors entrée du silo
ADLoaderJob.FULL_LOW_HEIGHT = 0.5
ADLoaderJob.HEIGHT_TOL = 0.05

function LoaderTask:getShovelHeight()
    return UnloadBGATask.getShovelHeight(self)
end

function LoaderTask:moveShovelToTarget(_, dt)
    local empty = (self.shovelFillLevel or 0) <= 0.01
    local lowFull = self.action == self.ACTION_REVERSEFROMLOAD or self.action == self.ACTION_DRIVETOUNLOAD_INIT
    if self.shovelTarget == self.SHOVELSTATE_LOADING then
-- [FP-DEBUT Chargeur-ligne-sol 1.4.4.6]
        -- chargement : fourche au sol de la dalle (hauteur mesurée depuis les roues, voir getShovelHeight)
        self.shovelTargetHeight = ADLoaderJob.LOAD_HEIGHT
-- [FP-FIN Chargeur-ligne-sol 1.4.4.6]
        self.shovelTargetAngle = self.shovelRotator.horizontalPosition + self.shovelRotator.moveUpSign * 0.11
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMin
        end
    elseif self.shovelTarget == self.SHOVELSTATE_LOW then
        -- [FP] vide : fourche à plat au sol ; plein en sortie de silo / vers la benne : bras bas, fourche relevée
        if empty then
            -- [FP-DEBUT Chargeur-fourche-route 1.4.7.7]
            -- (30/11 17h57) fourche à 0,10 m sur tout le trajet vers le silo : en tournant elle touche le sol et lève
            -- les roues avant. À plat au sol seulement à l'entrée du silo (fpNearSilo, approche à moins de
            -- LINE_FLAT_DIST m) ; ailleurs DRIVE_EMPTY_HEIGHT m.
            self.shovelTargetHeight = self.fpNearSilo and ADLoaderJob.FLAT_HEIGHT or ADLoaderJob.DRIVE_EMPTY_HEIGHT
            -- [FP-FIN Chargeur-fourche-route 1.4.7.7]
            self.shovelTargetAngle = self.shovelRotator.horizontalPosition
        elseif lowFull then
            self.shovelTargetHeight = ADLoaderJob.FULL_LOW_HEIGHT
            self.shovelTargetAngle = self.shovelRotator.horizontalPosition - self.shovelRotator.moveUpSign * 0.3
        else
            self.shovelTargetHeight = 1.1
            self.shovelTargetAngle = self.shovelRotator.horizontalPosition - self.shovelRotator.moveUpSign * 0.3
        end
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMin
        end
    elseif self.shovelTarget == self.SHOVELSTATE_TRANSPORT then
        -- [FP] plein vers la benne : bras bas
        self.shovelTargetHeight = (lowFull and not empty) and ADLoaderJob.FULL_LOW_HEIGHT or 2.1
        self.shovelTargetAngle = self.shovelRotator.horizontalPosition - self.shovelRotator.moveUpSign * 0.3
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMin
        end
    elseif self.shovelTarget == self.SHOVELSTATE_BEFORE_UNLOAD then
        self.shovelTargetHeight = 4.7
        self.shovelTargetAngle = self.shovelRotator.horizontalPosition - self.shovelRotator.moveUpSign * 0.1
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMax
        end
    elseif self.shovelTarget == self.SHOVELSTATE_UNLOAD then
        self.shovelTargetHeight = 4.7
        self.shovelTargetAngle = self.shovelRotator.horizontalPosition + self.shovelRotator.moveUpSign * 0.5
        if self.armExtender ~= nil then
            self.shovelTargetExtension = self.armExtender.transMax
        end
    end

    local targetFactorHeight = math.max(5, math.min((math.abs(self:getShovelHeight() - self.shovelTargetHeight) * 200), 100))
    local targetFactorExtender = 0
    --local extenderTargetReached = true
    if self.armExtender ~= nil then
        --if math.abs(self.shovelTargetExtension - self.armExtender.curTrans[self.armExtender.translationAxis]) >= 0.01 then
        --extenderTargetReached = false
        --end
        targetFactorExtender = math.max(5, math.min((math.abs(self.shovelTargetExtension - self.armExtender.curTrans[self.armExtender.translationAxis]) * 100), 70))
    end

    local _, dy, _ = localDirectionToWorld(self.shovel.spec_shovel.shovelDischargeInfo.node, 0, 0, 1)
    local angle = math.acos(dy)
    local shovelTargetAngleReached = false
    if math.abs(angle - self.shovelTargetAngle) <= 0.05 then
        shovelTargetAngleReached = true
    end
    if self.shovelTarget == self.SHOVELSTATE_UNLOAD then
        if (math.abs(self.shovelRotator.curRot[1] - self.shovelRotator.rotMax) <= 0.01 or math.abs(self.shovelRotator.curRot[1] - self.shovelRotator.rotMin) <= 0.01) then
            shovelTargetAngleReached = true
        end
    end
    local targetFactorHorizontal = math.max(1, math.min(self:getAngleBetweenTwoRadValues(angle, self.shovelTargetAngle) * 100, 100))

    --keep shovel in targetPosition
    if not shovelTargetAngleReached then
        local targetRotation = self.shovelRotator.moveUpSign * math.pi
        if (angle - self.shovelTargetAngle) >= 0 then
            targetRotation = self.shovelRotator.moveDownSign * math.pi
        end
        self:steerAxisTo(self.shovelRotator, targetRotation, targetFactorHorizontal, dt)
    end

    if shovelTargetAngleReached and (self.action ~= self.ACTION_UNLOAD) then
        if self:getShovelHeight() >= self.shovelTargetHeight then
            self:steerAxisTo(self.armMain, self.armMain.moveDownSign * math.pi, targetFactorHeight, dt)
            if self.armExtender ~= nil then
                self:steerAxisToTrans(self.armExtender, self.armExtender.moveDownSign * math.pi, targetFactorExtender, dt)
            end
        else
            self:steerAxisTo(self.armMain, self.armMain.moveUpSign * math.pi, targetFactorHeight, dt)
            if self.armExtender ~= nil then
                self:steerAxisToTrans(self.armExtender, self.armExtender.moveUpSign * math.pi, targetFactorExtender, dt)
            end
        end
    end

    local allAxisFullyExtended = false
    if
        (self.armMain ~= nil and (math.abs(self.armMain.curRot[1] - self.armMain.rotMax) <= 0.01 or math.abs(self.armMain.curRot[1] - self.armMain.rotMin) <= 0.01)) and
            (self.armExtender == nil or math.abs(self.armExtender.curTrans[self.armExtender.translationAxis] - self.armExtender.transMax) <= 0.01)
     then
        allAxisFullyExtended = true
    end

    -- [FP] positions basses : tolérance HEIGHT_TOL (à 1 cm près le bras n'y arrivait pas -> attente de 7 s)
    local tol = self.shovelTargetHeight < 1 and ADLoaderJob.HEIGHT_TOL or 0.01
    if ((math.abs(self:getShovelHeight() - self.shovelTargetHeight) <= tol) or (allAxisFullyExtended and (self.shovelTargetHeight > 4 or self.shovelTargetHeight < 0.5)) or (self.action == self.ACTION_UNLOAD)) and shovelTargetAngleReached then
        self.shovelState = self.shovelTarget
    end
end

-- [FP-DEBUT Chargeur-ligne-sol 1.4.4.6]
-- (29/11 20h35, log 1.4.4.5 + capture : entre de travers dans le silo (45 deg), bute, fourche pas au sol,
-- reste à 33 %, avance « contre le silo »). Lu dans Courseplay (FS25_Courseplay.zip.bak) :
--   - CpShovelPositions.setShovelPosition : hauteur du godet mesurée par rapport au chargeur lui-même (son nœud
--     racine), pas au terrain ; chargement 0 à 0,1 m, godet à plat (91-92 deg).
--   - AIDriveStrategyShovelSiloLoader : trajet droit calculé entre l'entrée et le fond de la rangée
--     (Course.createFromTwoWorldPositions), suivi au pure pursuit ; sortie en marche arrière sur la même ligne ;
--     bloqué 15 s dans le silo -> il sort.
-- Causes trouvées :
-- 1. UnloadBGATask:getShovelHeight mesure par rapport au terrain du jeu (getTerrainHeightAtWorldPos). La dalle du
--    silo n'est pas le terrain : la fourche « à -0,02 m » restait au-dessus de la dalle, ne chargeait pas.
-- 2. Alignement d'origine : actions 1 et 2 sautées (points à moins de 4/9 m), action 3 finie dès que l'angle vers un
--    point à 68 m dépasse 177 deg. Sur l'articulée l'angle est pris sur une moitié de la machine (braquée à fond
--    1,40) : l'autre moitié était encore à 45 deg -> entrée de travers.
-- 3. Bloqué à 33 % (0 km/h) : sous STALL_MIN (40 %) rien ne le faisait sortir.
-- Correctifs :
-- - getShovelHeight : hauteur du nœud de vidage au-dessus du sol sous les roues (moyenne centre de roue - rayon),
--   repli sur le terrain si les roues ne sont pas lisibles. Chargement : LOAD_HEIGHT.
-- - Chargeuse articulée : approche en ligne droite comme Courseplay. Ligne = axe de la rangée (entrée E, direction d
--   vers le fond). Point visé sur la ligne LINE_LOOK m devant le chargeur (pure pursuit) ; s'il est à plus de 2 m
--   de côté, il va d'abord au point d'approche LINE_APPROACH m avant l'entrée. Fourche à LINE_END m de l'entrée,
--   alignée (écart <= LINE_TOL m, cap <= LINE_HEAD deg) : arrêt, fourche en position chargement, puis chargement.
--   Arrivé à l'entrée sans être aligné (ou départ dans le silo) : recul tout droit jusqu'au point d'approche.
-- - Chargement : arrêté (< 0,5 km/h) STUCK_TIME ms -> il sort vider (comme Courseplay).
ADLoaderJob.LOAD_HEIGHT = 0.08

function LoaderTask:getShovelHeight()
    local ok, gy = pcall(LoaderTask.fpWheelGroundY, self)
    if ok and gy ~= nil then
        local _, y, _ = getWorldTranslation(self.shovel.spec_shovel.shovelDischargeInfo.node)
        return y - gy
    end
    return UnloadBGATask.getShovelHeight(self)
end
