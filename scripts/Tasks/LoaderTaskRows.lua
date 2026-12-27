-- [morceau] Rows : rangée à charger, quantité et fin du travail. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf, rootOf = fpp.log, fpp.nameOf, fpp.rootOf -- [morceau]

-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
-- (29/11) Fourche à grappin (Albutt...) : tout axe de l'outil autre que bras, rallonge, godet = grappin.
-- Ouvert pendant le travail, refermé à la fin. Fermé = sa position la 1re fois qu'on le voit (gardée sur l'outil) ;
-- ouvert = la butée la plus loin de cette position.
-- Remplissage : arrêt à 98 % comme avant, ou dès STALL_MIN si le godet ne se remplit plus pendant STALL_TIME.
-- Benne : cherchée toutes les SEARCH_TIME ms tant qu'il n'en a pas, avant de vider (avant : seulement au départ).
-- ------------------------------------------------------------------------------------------------------------
ADLoaderJob.STALL_MIN = 0.40
ADLoaderJob.STALL_TIME = 3000

-- arrêt du remplissage : plein, ou au moins STALL_MIN et plus rien n'entre depuis STALL_TIME
function LoaderTask:checkForStopLoading()
    local level = self.shovelFillLevel or 0
    if level >= 0.98 then
        self.fpFillLast = nil
        return true
    end
    if level < ADLoaderJob.STALL_MIN then
        self.fpFillLast = nil
        return false
    end
    local now = g_time or 0
    if self.fpFillLast == nil or level > self.fpFillLast + 0.005 then
        self.fpFillLast, self.fpFillSince = level, now
        return false
    end
    if now - self.fpFillSince >= ADLoaderJob.STALL_TIME then
        log("%s : godet a %d %%, ne se remplit plus : part vider", nameOf(self.vehicle), math.floor(level * 100 + 0.5))
        self.fpFillLast = nil
        return true
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Départ
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:initializeBGA()
    UnloadBGATask.initializeBGA(self)
    if self.state == self.STATE_IDLE then
        return
    end
    local cfg = ADLoaderJob.getCfg(self.vehicle)
    self.unloadToTrigger = cfg.dst == ADLoaderJob.DST_POINT
    self.targetUnloadTrigger = self:getTargetUnloadPoint()
    self.fpFillTypes = self.fpSource.kind == ADLoaderJob.SRC_SILO and ADLoaderJob.siloFillTypes(self.fpSource.silo) or { self.fpSource.fillType }
    self.action = self.ACTION_DRIVETOSILO_COMMON_POINT
    self.shovelFillLevel = self:getShovelFillLevel()
    self:getCurrentStates()
    if self:checkForUnloadCondition() then
        self.action = self.ACTION_DRIVETOUNLOAD
    end
    log("%s : chargeur pret, vide %s, deja vide %s / %s%s", nameOf(self.vehicle), self.unloadToTrigger and "au point" or "en benne",
        ADLoaderJob.litersText(self.fpJob.done), cfg.qty > 0 and ADLoaderJob.litersText(cfg.qty) or "tout", self.fpAtPoint and " (arrive au point)" or "")
end

-- ------------------------------------------------------------------------------------------------------------
-- Rangées : tous les produits de la source (ensilage fermenté ou non)
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:checkForFillLevelInCurrentRow()
    local bunker = self.targetBunker
    local saved = bunker.outputFillType
    local total = 0
    for _, ft in ipairs(self.fpFillTypes or { saved }) do
        bunker.outputFillType = ft
        local ok, l = pcall(UnloadBGATask.checkForFillLevelInCurrentRow, self)
        if ok and type(l) == "number" then
            total = total + l
        end
    end
    bunker.outputFillType = saved
    return total
end

-- toutes les rangées vides : source vide, fin du travail (pas d'arrêt en erreur)
function LoaderTask:setShovelOffsetToNonEmptyRow()
    local level = self:checkForFillLevelInCurrentRow()
-- [FP-DEBUT Chargeur-conduite 1.4.2.4]
    log("%s : silo, rangee %s/%s : %s", nameOf(self.vehicle), tostring(self.shovelOffsetCounter), tostring(self.highestShovelOffsetCounter), ADLoaderJob.litersText(level))
-- [FP-FIN Chargeur-conduite 1.4.2.4]

    local iterations = self.highestShovelOffsetCounter + 1
    while level == 0 and iterations >= 0 do
        iterations = iterations - 1
        if self.shovelOffsetCounter > self.highestShovelOffsetCounter then
            self.shovelOffsetCounter = 0
        else
            self.shovelOffsetCounter = self.shovelOffsetCounter + 1
        end
        level = self:checkForFillLevelInCurrentRow()
    end
    if level == 0 and iterations < 0 then
        log("%s : source vide, fin du travail (%s vides)", nameOf(self.vehicle), ADLoaderJob.litersText(self.fpJob.done))
        self:finishJob("gui_ad_loader_doneEmpty")
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Quantité et fin
-- ------------------------------------------------------------------------------------------------------------
function LoaderTask:quantityReached()
    local cfg = ADLoaderJob.getCfg(self.vehicle)
    return cfg.qty > 0 and (self.fpJob.done or 0) >= cfg.qty
end

function LoaderTask:finishJob(key)
    if self.fpDone then
        return
    end
    self.fpDone = true
    self.fpDoneKey = key
    self:markServed(false) -- la benne peut repartir avec ce qu'elle a
-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
    self:moveGrabs(false, nil, true) -- grappin refermé
-- [FP-FIN Chargeur-fourche 1.4.2.2]
    if self.shovel ~= nil and self.shovel.setDischargeState ~= nil then
        self.shovel:setDischargeState(Dischargeable.DISCHARGE_STATE_OFF, true)
    end
    self.state = self.STATE_IDLE
    self:finished()
end

-- litres vidés : baisse du godet pendant le vidage
function LoaderTask:countUnloaded()
    local liters = self.shovelFilledCapacity or 0
    if self.fpLastLiters ~= nil and liters < self.fpLastLiters and self.action ~= nil and self.action >= self.ACTION_DRIVETOUNLOAD_INIT then
        self.fpJob.done = (self.fpJob.done or 0) + (self.fpLastLiters - liters)
    end
    self.fpLastLiters = liters
end

-- quitte la tâche godet en position route, pour un trajet par le réseau (le mode le fait)
function LoaderTask:leaveByRoad(dt, where)
    self.shovelTarget = self.SHOVELSTATE_TRANSPORT
    if self.shovelState ~= self.shovelTarget then
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        return
    end
    log("%s : part par la route vers %s (godet %s)", nameOf(self.vehicle), where == "toPoint" and "le point de vidage" or "la source",
        ADLoaderJob.litersText(self.shovelFilledCapacity))
    self.fpLeave = where
    self.state = self.STATE_IDLE
    self:finished()
end
ADLoaderJob.STUCK_TIME = 10000

-- [FP-DEBUT Chargeur-couloir-mur 1.4.7.1]
-- (30/11 16h29 et 16h44, logs 1.4.6.8 / 1.4.6.9, L180H + fourche Albutt) alignée sur le couloir (0,15 m, 0 deg), la
-- fourche entre de 1 à 2 m puis bloque à 0 % : sur les captures, son bout touche la fin du mur. Le couloir (largeur
-- fourche + réglage, à 0,8 m du bord de la zone du silo) est trop près du mur pour cette fourche. Correctif : blocage
-- à l'entrée (fourche à moins de LANE_STUCK_DEPTH m dans le silo, godet vide) -> ce couloir est décalé de
-- LANE_SHIFT_STEP m vers le milieu du silo (au plus LANE_SHIFT_MAX m, jamais au-delà du milieu), pour tout le travail.
-- [FP-DEBUT Chargeur-couloir-mur2 1.4.7.4]
ADLoaderJob.LANE_WALL_EXTRA = 1.0

function LoaderTask:getTargetForShovelOffset(inFront)
    local offsetToUse = self.shovelOffsetCounter
    local fromOtherSide = false
    if self.shovelOffsetCounter > self.highestShovelOffsetCounter then
        offsetToUse = 0
        fromOtherSide = true
    end
    local offset = (self.shovelWidth * (0.5 + offsetToUse)) + self.SHOVEL_WIDTH_OFFSET
    -- [FP-DEBUT Chargeur-couloir-mur2 1.4.7.4]
    -- (30/11 17h44, log 1.4.7.3) fourche alignée à 0,02 m / 1 deg sur le couloir 0, elle bute quand même à l'entrée
    -- (fourche -0,1 m) : le couloir le long d'un mur est trop près de son bout (marches). Couloirs le long d'un mur
    -- (premier de chaque côté) : LANE_WALL_EXTRA m de plus vers le milieu dès le départ ; décalage appris gardé
    -- pour ce silo même après arrêt et relance du travail (avant : perdu, le premier godet butait à chaque fois).
    self.fpLaneShift = self:fpLaneShiftTable()
    local shift = self.fpLaneShift[self.shovelOffsetCounter] or 0
    -- [FP-DEBUT Chargeur-murs-mesures 1.4.7.5]
    -- murs mesurés : couloir le long d'un mur posé à WALL_MARGIN m du mur (fourche réelle), sinon marge fixe 1.4.7.4
    local m = self:fpMeasureWalls()
    if m ~= nil then
        local minOff = (fromOtherSide and m.minOffB or m.minOffA)
        if offsetToUse == 0 then
            offset = minOff
        elseif offset < minOff then
            offset = minOff
        end
    elseif offsetToUse == 0 then
        shift = shift + ADLoaderJob.LANE_WALL_EXTRA
    end
    -- [FP-FIN Chargeur-murs-mesures 1.4.7.5]
    -- [FP-FIN Chargeur-couloir-mur2 1.4.7.4]
    if shift > 0 then
        local p1, p2 = self:getTargetBunkerLoadingSide()
        if p1 ~= nil and p2 ~= nil then
            local half = MathUtil.vector2Length(p1.x - p2.x, p1.z - p2.z) / 2
            if offset < half then
                offset = math.min(offset + shift, half)
            else
                offset = math.max(offset - shift, half)
            end
        end
    end
    return self:getPointXInFrontAndYOffsetFromBunker(inFront, offset, fromOtherSide)
end
-- [FP-FIN Chargeur-couloir-mur 1.4.7.1]

-- chargement : bloqué STUCK_TIME ms -> sort vider
local fpStopBeforeLigne = LoaderTask.checkForStopLoading
function LoaderTask:checkForStopLoading()
    if fpStopBeforeLigne(self) then
        self.fpStuckSince = nil
        return true
    end
    local kmh = math.abs((self.vehicle.lastSpeedReal or 0) * 3600)
    local now = g_time or 0
    if kmh >= 0.5 then
        self.fpStuckSince = nil
        return false
    end
    self.fpStuckSince = self.fpStuckSince or now
    if now - self.fpStuckSince >= ADLoaderJob.STUCK_TIME then
        log("%s : bloque %d s dans le silo a %d %%, sort", nameOf(self.vehicle), ADLoaderJob.STUCK_TIME / 1000,
            math.floor((self.shovelFillLevel or 0) * 100 + 0.5))
-- [FP-DEBUT Chargeur-couloir-mur 1.4.7.1]
        self:fpLaneStuck()
-- [FP-FIN Chargeur-couloir-mur 1.4.7.1]
        self.fpStuckSince = nil
        return true
    end
    return false
end
-- [FP-FIN Chargeur-ligne-sol 1.4.4.6]

local fpRowBeforeTail = LoaderTask.checkForFillLevelInCurrentRow
function LoaderTask:checkForFillLevelInCurrentRow()
    local level = fpRowBeforeTail(self)
    local ok, room = FarmPilotCall(self.fpTailRoom, self)
    if ok and room ~= nil and room > 0 then
        local ok2, tail = FarmPilotCall(self.fpTailLevel, self, room)
        if ok2 and tail ~= nil and tail > 0 then
            level = level + tail
        end
    end
    return level
end

-- passe de chargement : décidée au début de la passe (tas derrière le fond -> cible prolongée)
local fpLoadBeforeTail = LoaderTask.loadFromBGA
function LoaderTask:loadFromBGA(dt)
    local now = g_time or 0
    if self.fpTailAt == nil or now - self.fpTailAt > 500 then
        self.fpTailUse = 0
        local ok, room = FarmPilotCall(self.fpTailRoom, self)
        if ok and room ~= nil and room > 0 then
            local ok2, tail = FarmPilotCall(self.fpTailLevel, self, room)
            if ok2 and tail ~= nil and tail > 0 then
                self.fpTailUse = room
                log("%s : couloir %d : tas de %s derriere le fond, la passe va %.1f m plus loin", nameOf(self.vehicle),
                    self.shovelOffsetCounter or 0, ADLoaderJob.litersText(tail), room)
            end
        end
    end
    self.fpTailAt = now
    return fpLoadBeforeTail(self, dt)
end

local fpTargetBeforeTail = LoaderTask.getTargetForShovelOffset
function LoaderTask:getTargetForShovelOffset(inFront)
    if self.action == self.ACTION_LOAD and inFront ~= nil and inFront < -1 and (self.fpTailUse or 0) > 0 then
        inFront = inFront - self.fpTailUse
    end
    return fpTargetBeforeTail(self, inFront)
end
-- [FP-FIN Chargeur-fin-silo-tas 1.5.2.4]

-- [FP-DEBUT Chargeur-signal-fin 1.5.2.6]
-- (1/12 20h55, log 1.5.2.0) silo vide (« depart refuse (gui_ad_loader_empty) ») : la benne au point de chargement
-- attendait 90 % puis 4 min sans changement avant de partir. Chargeur fini (silo vide, quantité atteinte) ou refusé
-- car la source est vide : signal posé sur chaque engin arrêté avec une benne près de la source. Le chauffeur de la
-- benne le lit une fois (ADLoaderJob.takeDone) : part vider tout de suite, fin de mission.
ADLoaderJob.DONE_VALID = 300000 -- ms : signal oublié après 5 min

function ADLoaderJob.signalDone(loader, source, why)
    if source == nil or source.x == nil then
        return 0
    end
    local n = 0
    local seen = {}
    for _, v in pairs(AutoDrive.getAllVehicles()) do
        if v ~= loader and v.spec_trailer ~= nil and v.spec_fillUnit ~= nil and v.components ~= nil then
            local root = rootOf(v)
            if root ~= nil and root ~= loader and root.ad ~= nil and not seen[root] then
                local tx, _, tz = getWorldTranslation(v.components[1].node)
                if MathUtil.vector2Length(tx - source.x, tz - source.z) <= ADLoaderJob.TRAILER_RANGE then
                    seen[root] = true
                    root.ad.fpLoaderDone = { at = g_time or 0, why = why }
                    n = n + 1
                    log("%s : fini (%s) : signal a %s de partir vider", nameOf(loader), tostring(why), nameOf(root))
                end
            end
        end
    end
    return n
end

-- lu une fois par le chauffeur de la benne : raison (texte) ou nil
function ADLoaderJob.takeDone(vehicle)
    local d = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpLoaderDone or nil
    if d == nil then
        return nil
    end
    vehicle.ad.fpLoaderDone = nil
    if (g_time or 0) - (d.at or 0) > ADLoaderJob.DONE_VALID then
        return nil
    end
    return d.why
end

local fpFinishBeforeSignal = LoaderTask.finishJob
function LoaderTask:finishJob(key)
    if not self.fpDone and (key == "gui_ad_loader_doneEmpty" or key == "gui_ad_loader_doneQty") then
        FarmPilotCall(ADLoaderJob.signalDone, self.vehicle, self.fpSource, key == "gui_ad_loader_doneEmpty" and "source vide" or "quantite atteinte")
    end
    return fpFinishBeforeSignal(self, key)
end

local fpRefusalBeforeSignal = ADLoaderJob.refusal
function ADLoaderJob.refusal(vehicle, source)
    local key = fpRefusalBeforeSignal(vehicle, source)
    if key == "gui_ad_loader_empty" then
        FarmPilotCall(ADLoaderJob.signalDone, vehicle, source, "source vide au depart")
    end
    return key
end
-- chargeur qui redémarre une prise : ancien signal de fin effacé sur les bennes autour de la source
-- (sinon une benne qui recommence à charger dans les 5 min le lisait et repartait tout de suite)
function ADLoaderJob.clearDone(loader, source)
    if source == nil or source.x == nil then
        return
    end
    for _, v in pairs(AutoDrive.getAllVehicles()) do
        if v ~= loader and v.spec_trailer ~= nil and v.components ~= nil then
            local root = rootOf(v)
            if root ~= nil and root.ad ~= nil and root.ad.fpLoaderDone ~= nil then
                local tx, _, tz = getWorldTranslation(v.components[1].node)
                if MathUtil.vector2Length(tx - source.x, tz - source.z) <= ADLoaderJob.TRAILER_RANGE then
                    root.ad.fpLoaderDone = nil
                    log("%s : reprend une prise : ancien signal de fin efface sur %s", nameOf(loader), nameOf(root))
                end
            end
        end
    end
end

local fpInitBeforeSignal = LoaderTask.initializeBGA
function LoaderTask:initializeBGA()
    FarmPilotCall(ADLoaderJob.clearDone, self.vehicle, self.fpSource)
    return fpInitBeforeSignal(self)
end
-- [FP-FIN Chargeur-signal-fin 1.5.2.6]
