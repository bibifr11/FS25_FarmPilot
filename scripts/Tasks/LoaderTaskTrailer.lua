-- [morceau] Trailer : recherche de la remorque. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf, rootOf, stopped = fpp.log, fpp.nameOf, fpp.rootOf, fpp.stopped -- [morceau]

-- benne arrêtée près de la source qui prend le produit ; renvoie benne, chauffeur FarmPilot (ou nil)
function LoaderTask:findCloseTrailer()
    self.fpTrailerRoot = nil
    if self.fpSource == nil then
        return nil
    end
    local ft = self.shovel ~= nil and self.shovel.getFillUnitFillType ~= nil and self.shovel:getFillUnitFillType(1) or 0
    if ft == nil or ft <= 0 then
        ft = self.fpSource.fillType or 0
    end
    local vx, _, vz = getWorldTranslation(self.vehicle.components[1].node)
    local best, bestRoot, bestD = nil, nil, math.huge
    for _, v in pairs(AutoDrive.getAllVehicles()) do
        if v ~= self.vehicle and v.spec_trailer ~= nil and v.spec_fillUnit ~= nil and rootOf(v) ~= self.vehicle then
            local tx, _, tz = getWorldTranslation(v.components[1].node)
            local root = rootOf(v)
            if MathUtil.vector2Length(tx - self.fpSource.x, tz - self.fpSource.z) <= ADLoaderJob.TRAILER_RANGE and self:stoppedLong(root)
                and not (root.ad ~= nil and root.ad.fpSiloQueued) -- (30/11) benne en file d'attente d'un silo couloir (DeliverSilo.lua) : pas encore
                and not (root.ad ~= nil and root.ad.trailerModule ~= nil and root.ad.trailerModule.isActiveAtTrigger ~= nil and root.ad.trailerModule:isActiveAtTrigger()) then
                local free = 0
                for i = 1, #v.spec_fillUnit.fillUnits do
                    if ft <= 0 or v:getFillUnitSupportsFillType(i, ft) then
                        free = free + v:getFillUnitFreeCapacity(i, ft > 0 and ft or nil)
                    end
                end
                local d = MathUtil.vector2Length(tx - vx, tz - vz)
                if free >= 10 and d < bestD then
                    best, bestRoot, bestD = v, root, d
                end
            end
        end
    end
    if best == nil then
        return nil
    end
    self.fpTrailerRoot = bestRoot
    local driver = bestRoot ~= best and bestRoot.ad ~= nil and bestRoot.ad.noMovementTimer ~= nil and bestRoot or nil
    if self.fpLastTrailer ~= best then
        self.fpLastTrailer = best
        log("%s : benne trouvee « %s » (%s) a %.0f m", nameOf(self.vehicle), tostring(best.getName ~= nil and best:getName() or "?"),
            driver ~= nil and "avec chauffeur" or "garee", bestD)
    end
    return best, driver
end

function LoaderTask:checkCurrentTrailerStillValid()
    if self.targetTrailer == nil then
        return false
    end
    local root = self.fpTrailerRoot or rootOf(self.targetTrailer)
    local _, _, _, free = AutoDrive.getObjectNonFuelFillLevels(self.targetTrailer)
    return stopped(root) and (free or 0) >= 1
end

function LoaderTask:checkIfPossibleToRestart()
    if self.targetTrailer == nil then
        self.targetTrailer, self.targetDriver = self:findCloseTrailer()
        -- [FP-DEBUT BGA-benne-nil 1.4.2.0]
        -- pas de benne : valeurs 0 sans appel (evite le spam « object == nil » dans log.txt)
        local _, _, _, free = 0, 0, false, 0
        if self.targetTrailer ~= nil then
            _, _, _, free = AutoDrive.getObjectNonFuelFillLevels(self.targetTrailer)
        end
        -- [FP-FIN BGA-benne-nil 1.4.2.0]
        self.trailerLeftCapacity = free
    end
    if self.targetUnloadTrigger == nil then
        self.targetUnloadTrigger = self:getTargetUnloadPoint()
    end
    if self.unloadToTrigger then
        return self.targetUnloadTrigger ~= nil and self.targetUnloadTriggerFree
    end
    return self.targetTrailer ~= nil and (self.trailerLeftCapacity or 0) >= 1
end
ADLoaderJob.SEARCH_TIME = 250

-- benne pas encore trouvée : la chercher (sinon il restait arrêté godet plein)
function LoaderTask:searchTrailer()
    if self.unloadToTrigger or self.targetTrailer ~= nil then
        return
    end
    local now = g_time or 0
    if self.fpNextSearch ~= nil and now < self.fpNextSearch then
        return
    end
    self.fpNextSearch = now + ADLoaderJob.SEARCH_TIME
    self.targetTrailer, self.targetDriver = self:findCloseTrailer()
    if self.targetTrailer ~= nil then
        local _, _, _, free = AutoDrive.getObjectNonFuelFillLevels(self.targetTrailer)
        self.trailerLeftCapacity = free or 0
    end
end
-- [FP-FIN Chargeur-fourche 1.4.2.2]

-- [FP-DEBUT Chargeur-benne-fourche 1.4.7.1]
-- (30/11 16h45, log 1.4.6.9, fourche Albutt) Devant la benne, la fourche levée (4,65 m) ne « voyait » jamais la benne :
-- le jeu ne cherche la benne sous un godet que s'il est déjà basculé (Shovel:getIsDischargeNodeActive, facteur de
-- bascule 0 -> pas de rayon). Le chargeur roulait donc vers le centre de la benne jusqu'à la pousser (0 km/h pendant
-- plus de 10 s). Correctif : fourche au-dessus de la benne (dans son gabarit, à TRAILER_IN_MARGIN m des bords) ->
-- vidage (godet basculé par la tâche, le jeu vide alors dans la benne).
ADLoaderJob.TRAILER_IN_MARGIN = 0.5

-- écarts de la fourche aux bords de la benne (négatif = dedans), nil si illisible
function LoaderTask:fpForkTrailerPos()
    local t = self.targetTrailer
    if t == nil or t.size == nil or self.shovel == nil or self.shovel.spec_shovel == nil then
        return nil
    end
    local node = t.rootNode or (t.components ~= nil and t.components[1] ~= nil and t.components[1].node) or nil
    local fork = self.shovel.spec_shovel.shovelDischargeInfo ~= nil and self.shovel.spec_shovel.shovelDischargeInfo.node or nil
    if node == nil or fork == nil then
        return nil
    end
    local tx, ty, tz = getWorldTranslation(fork)
    local lx, _, lz = worldToLocal(node, tx, ty, tz)
    local w, l, off = t.size.width or 0, t.size.length or 0, t.size.lengthOffset or 0
    return math.abs(lx) - w / 2, math.abs(lz - off) - l / 2
end

function LoaderTask:fpForkTrailerDist()
    local ex, ez = self:fpForkTrailerPos()
    if ex == nil then
        return nil
    end
    return math.sqrt(math.max(ex, 0) ^ 2 + math.max(ez, 0) ^ 2)
end

function LoaderTask:getShovelInTrailerRange()
    if UnloadBGATask.getShovelInTrailerRange(self) then
        return true
    end
    if self.unloadToTrigger then
        return false
    end
    local ex, ez = self:fpForkTrailerPos()
    if ex == nil then
        return false
    end
    local m = ADLoaderJob.TRAILER_IN_MARGIN
    local inside = ex <= -m and ez <= -m
    if inside and not self.fpForkInLogged then
        log("%s : fourche au-dessus de la benne (%.1f m du bord, %.1f m du bout), vide", nameOf(self.vehicle), -ex, -ez)
        self.fpForkInLogged = true
    end
    return inside
end
-- [FP-FIN Chargeur-benne-fourche 1.4.7.1]

-- [FP-DEBUT Chargeur-vidage-benne 1.4.7.3]
-- (30/11 17h34, log 1.4.7.1) fourche au-dessus de la benne à 10 km/h, vidage commencé (action 9) puis abandonné 0,3 s
-- plus tard, godet toujours plein : la benne n'était plus « à l'arrêt » (moins de 1,4 km/h exigé) au moment du vidage,
-- la tâche d'origine l'oublie et repart au silo godet plein. Maintenant :
-- - vers la benne et pendant le vidage (actions 8 et 9) : benne gardée tant qu'elle roule à moins de TRAILER_MOVE_KMH ;
--   benne perdue -> log avec la raison (vitesse, place libre) ;
-- - fourche à moins de TRAILER_SLOW_DIST m de la benne : TRAILER_SLOW_SPEED km/h au plus (plus d'arrivée à 10 km/h).
-- Chargeuse articulée : braquage à fond dès ART_STEER_LIMIT deg d'écart vers la cible (au lieu de 30) pour les
-- manoeuvres vers la benne et le retour (actions 6 et plus) ; approche du silo et chargement inchangés.
ADLoaderJob.TRAILER_MOVE_KMH = 3

local fpTrailerValidBeforeVidage = LoaderTask.checkCurrentTrailerStillValid
function LoaderTask:checkCurrentTrailerStillValid()
    if self.targetTrailer == nil then
        return false
    end
    if self.action ~= self.ACTION_DRIVETOUNLOAD and self.action ~= self.ACTION_UNLOAD then
        return fpTrailerValidBeforeVidage(self)
    end
    local root = self.fpTrailerRoot or rootOf(self.targetTrailer)
    local _, _, _, free = AutoDrive.getObjectNonFuelFillLevels(self.targetTrailer)
    local kmh = root ~= nil and math.abs((root.lastSpeedReal or 0) * 3600) or 0
    local ok = kmh < ADLoaderJob.TRAILER_MOVE_KMH and (free or 0) >= 1
    if not ok then
        log("%s : benne perdue en action %s : roule %.1f km/h, place libre %.0f L", nameOf(self.vehicle), tostring(self.action), kmh, free or 0)
    end
    return ok
end
