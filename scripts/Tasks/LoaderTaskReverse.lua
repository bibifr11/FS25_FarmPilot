-- [morceau] Reverse : recul depuis le silo. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf, articulated = fpp.log, fpp.nameOf, fpp.articulated -- [morceau]

function LoaderTask:driveToBGAUnloadInit(dt)
    if self.unloadToTrigger and not self.fpAtPoint and self:pointFar() then
        return self:leaveByRoad(dt, "toPoint")
    end
-- [FP-DEBUT Chargeur-fourche 1.4.2.2]
    self:searchTrailer()
-- [FP-FIN Chargeur-fourche 1.4.2.2]
-- [FP-DEBUT Chargeur-benne-manoeuvre 1.4.8.5] benne trouvée : la manoeuvre vers la benne part d'ici (plus de trajet
-- vers un point de départ avec les manoeuvres d'origine)
    if not self.unloadToTrigger and self.targetTrailer ~= nil and self.fpTrailerLine ~= nil and self:fpTrailerLine() ~= nil then
        self.fpTrPhase = nil
        self.fpTrTurned = nil
        self.fpTrWide = nil
        self.fpTrRecN = nil
        self.fpTrHoldUntil = nil
        self.fpTrGiveUpLogged = nil
        self.fpForkInLogged = nil
        self.action = self.ACTION_DRIVETOUNLOAD
        return
    end
-- [FP-FIN Chargeur-benne-manoeuvre 1.4.8.5]
-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
    -- (29/11) fourche en position route (2,1 m) vers la benne, levée (4,7 m) seulement à RAISE_DIST m de la benne
    local r = UnloadBGATask.driveToBGAUnloadInit(self, dt)
-- [FP-DEBUT Chargeur-benne-fourche 1.4.7.1]
    -- distance mesurée de la fourche au bord de la benne (avant : centre à centre, plus de 12 m alors que la fourche
    -- touchait la benne -> arrivée fourche basse à 10 km/h dans la ridelle, log 1.4.6.9 16h45:06)
    self.fpForkInLogged = nil
    if self.action == self.ACTION_DRIVETOUNLOAD_INIT and self.targetTrailer ~= nil and self.shovelTarget == self.SHOVELSTATE_BEFORE_UNLOAD then
        local d = self:fpForkTrailerDist()
        if d ~= nil and d > ADLoaderJob.RAISE_DIST then
            self.shovelTarget = self.SHOVELSTATE_TRANSPORT
        elseif d ~= nil and d < ADLoaderJob.TRAILER_STOP_DIST and self.shovelState ~= self.SHOVELSTATE_BEFORE_UNLOAD then
            -- fourche pas encore levée près de la benne : arrêt le temps qu'elle monte
            self.vehicle.ad.specialDrivingModule:stopVehicle()
            self.vehicle.ad.specialDrivingModule:update(dt)
        end
    end
-- [FP-FIN Chargeur-benne-fourche 1.4.7.1]
    return r
-- [FP-FIN Chargeur-sortie 1.4.2.7]
end

-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
ADLoaderJob.RAISE_DIST = 12 -- m de la benne : fourche levée pour vider


-- [FP-DEBUT Chargeur-conduite 1.4.2.4]
-- (29/11) L180H articulée : elle reculait en rond avant d'entrer au silo, et ne sortait pas du silo plein.
-- - Aller au silo (actions 0 et 1) : marche avant seulement, plus de manoeuvre en marche arrière qui braque.
-- - Sortie du silo plein (action 6) : marche arrière TOUT DROIT (roues droites), lente, jusqu'au point de sortie
--   (ou quand il s'en éloigne de nouveau, ou après REVERSE_MAX m), puis suite normale.
-- - Logs (demande « des logs pour tout ») : changements d'état/action, de stratégie de conduite, de
--   position du godet ; et chaque seconde : vitesse, sens, braquage, cible, godet (hauteur, angle, état), silo
--   (godet dans le silo, rangée, litres dans la rangée), remplissage.
ADLoaderJob.REVERSE_SPEED = 6     -- km/h en sortie de silo
ADLoaderJob.REVERSE_MAX = 40      -- m au plus en marche arrière
-- [FP-DEBUT Chargeur-sortie-longue 1.4.8.0]
ADLoaderJob.EXIT_EXTRA = 8        -- m ajoutés au point de sortie du silo
ADLoaderJob.EXIT_REACHED = 2      -- m : point de sortie atteint
ADLoaderJob.EXIT_BLOCK_MIN = 8    -- m reculés avant d'accepter « bloquée derrière »
ADLoaderJob.PRETURN_CLEAR = 2.0   -- m de fourche hors des murs avant de braquer en reculant (1.4.8.5 : 1,5 -> 2)
ADLoaderJob.PRETURN_ANGLE = 45    -- deg : cap visé (avant tourné vers la benne) pendant le recul de sortie


-- sortie du silo plein : marche arrière tout droit
function LoaderTask:reverseFromBGALoad(dt)
    if not articulated(self.vehicle) then
        -- [FP-DEBUT Chargeur-sortie-rigide-lente 1.4.9.6]
        -- (30/11 22h11-22h16, log 1.4.9.2, télescopique) sortie du silo en marche arrière jusqu'à 27,4 km/h (vitesse
        -- d'origine 30), emportée par l'élan : action suivante prise à 25,6 km/h, arrêt à 5,1-5,7 m de la benne
        -- (« trop pres de la benne », plus de place pour le recul en tournant, arrivée 2 à 5 m à côté, recul de 10 m).
        -- Même marche arrière qu'à l'origine (même cible, même fin), à REVERSE_SPEED km/h comme les articulées.
        self.shovelTarget = self.SHOVELSTATE_LOW
        self.targetPoint = self:getTargetForShovelOffset(200)
        self.targetPointClose = self:getTargetForShovelOffset(AutoDrive.getVehicleLeadingEdge(nil) + 10)
        local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
        local lx, lz = AutoDrive.getDriveDirection(self.vehicle, self.targetPoint.x, y, self.targetPoint.z)
        AutoDrive.driveInDirection(self.vehicle, dt, 30, 0.6, 0.2, 20, true, false, -lx, -lz, ADLoaderJob.REVERSE_SPEED, 1)
        if MathUtil.vector2Length(x - self.targetPointClose.x, z - self.targetPointClose.z) < 5 then
            self.action = self.ACTION_DRIVETOUNLOAD_INIT
            if self.shovelFillLevel <= 0.01 then
                self.action = self.ACTION_DRIVETOSILO_COMMON_POINT
            end
            if self.shovelOffsetCounter > self.highestShovelOffsetCounter then
                self.shovelOffsetCounter = 0
            else
                self.shovelOffsetCounter = self.shovelOffsetCounter + 1
            end
        end
        return
        -- [FP-FIN Chargeur-sortie-rigide-lente 1.4.9.6]
    end
    self.shovelTarget = self.SHOVELSTATE_LOW
-- [FP-DEBUT Chargeur-sortie-longue 1.4.8.0]
    -- (30/11 18h33, log 1.4.7.7) sortie arrêtée à 5 m du point (recule de 10,9 m) : fourche encore au bout des murs,
    -- le virage vers la benne finissait contre le mur godet levé. Point de sortie EXIT_EXTRA m plus loin, atteint à
    -- EXIT_REACHED m ; bloquée derrière après EXIT_BLOCK_MIN m -> fin de la marche arrière.
    local close = self:getTargetForShovelOffset(AutoDrive.getVehicleLeadingEdge(self.vehicle) + 10 + ADLoaderJob.EXIT_EXTRA)
-- [FP-FIN Chargeur-sortie-longue 1.4.8.0]
    self.targetPointClose = close
    self.targetPoint = close
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    local d = MathUtil.vector2Length(x - close.x, z - close.z)
    if self.fpRevStart == nil then
        self.fpRevStart = { x = x, z = z }
        self.fpRevMin = d
        log("%s : sort du silo en marche arriere tout droit (point de sortie a %.1f m)", nameOf(self.vehicle), d)
    end
    self.fpRevMin = math.min(self.fpRevMin, d)
    local done = MathUtil.vector2Length(x - self.fpRevStart.x, z - self.fpRevStart.z)
    local why = nil
-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
    -- (29/11) il roulait encore en avant (élan du chargement) : le test « s'éloigne » n'est fait qu'une fois qu'il
    -- recule vraiment ; départ et minimum repris à ce moment-là
    local v = self.vehicle
    local backing = (v.movingDirection or 0) < 0 and math.abs((v.lastSpeedReal or 0) * 3600) > 0.5
    if backing and not self.fpRevBacking then
        self.fpRevBacking = true
        self.fpRevStart = { x = x, z = z }
        self.fpRevMin = d
        done = 0
        log("%s : recule maintenant (point de sortie a %.1f m)", nameOf(v), d)
    end
-- [FP-FIN Chargeur-sortie 1.4.2.7]
-- [FP-DEBUT Chargeur-sortie-longue 1.4.8.0]
    local kmhR = math.abs((v.lastSpeedReal or 0) * 3600)
    if self.fpRevBacking and done >= ADLoaderJob.EXIT_BLOCK_MIN and kmhR < 0.5 then
        self.fpRevStill = self.fpRevStill or (g_time or 0)
    else
        self.fpRevStill = nil
    end
    -- pré-braquage : fourche sortie des murs de PRETURN_CLEAR m, benne connue -> recul braqué pour que l'avant se
    -- tourne vers le côté de la benne (cap PRETURN_ANGLE deg depuis l'axe du couloir) ; fin à PRETURN_END m de fourche
    -- dehors (ou point de sortie, bloquée, REVERSE_MAX)
    local pre = nil
    local node = self.fpDirNode ~= nil and self:fpDirNode() or nil
    local e, ldx, ldz = nil, nil, nil
    if self.fpLine ~= nil then
        e, ldx, ldz = self:fpLine()
    end
    local disc = self.shovel ~= nil and self.shovel.spec_shovel ~= nil and self.shovel.spec_shovel.shovelDischargeInfo ~= nil
        and self.shovel.spec_shovel.shovelDischargeInfo.node or nil
    if self.fpRevBacking and node ~= nil and e ~= nil and disc ~= nil then
        local tx, _, tz = getWorldTranslation(disc)
        local sTip = (tx - e.x) * ldx + (tz - e.z) * ldz
        if sTip <= -ADLoaderJob.PRETURN_CLEAR then
            if self.fpPreSide == nil then
                local t = self:findCloseTrailer()
                self.fpPreSide = 0
                if t ~= nil then
                    local cx, _, cz = getWorldTranslation(t.components[1].node)
                    local latT = (cx - e.x) * (-ldz) + (cz - e.z) * ldx
                    self.fpPreSide = latT >= 0 and 1 or -1
                    log("%s : sortie : pre-braquage en reculant, benne cote %s (fourche %.1f m hors des murs)", nameOf(v),
                        latT >= 0 and "+" or "-", -sTip)
                end
            end
            -- [FP-DEBUT Chargeur-benne-manoeuvre 1.4.8.5] godet plein, benne connue : la marche arrière de sortie
            -- s'arrête ici, la manoeuvre vers la benne (recul en tournant calculé) prend la suite
            if self.fpPreSide ~= 0 and (self.shovelFillLevel or 0) > 0.01 then
                why = string.format("fourche %.1f m hors des murs, manoeuvre vers la benne", -sTip)
            end
            -- [FP-FIN Chargeur-benne-manoeuvre 1.4.8.5]
        end
    end
    -- [FP-DEBUT Chargeur-capteurs 1.4.8.2] place libre mesurée autour de la machine
    local sp = self.fpRevBacking and self:fpSpace() or nil
    if sp ~= nil then
        self:fpSpaceLog(sp)
        if pre ~= nil then
            -- l'arrière se déporte du côté opposé à la benne : pas la place -> recul tout droit
            local swing = self.fpPreSide > 0 and sp.ARG or sp.ARD
            if swing ~= nil and swing < ADLoaderJob.SPACE_SWING_MIN then
                if not self.fpPreNoRoom then
                    self.fpPreNoRoom = true
                    log("%s : sortie : pas la place de braquer en reculant (%.1f m libres cote arriere %s), recul tout droit", nameOf(v),
                        swing, self.fpPreSide > 0 and "gauche" or "droit")
                end
                pre = nil
            end
        end
    end
    -- [FP-FIN Chargeur-capteurs 1.4.8.2]
    if why ~= nil then
        -- fin du pré-braquage
    -- [FP-DEBUT Chargeur-capteurs 1.4.8.2]
    elseif sp ~= nil and sp.AR ~= nil and sp.AR < ADLoaderJob.SPACE_BACK_STOP and done >= ADLoaderJob.SPACE_BACK_DONE then
        why = string.format("plus que %.1f m libres derriere", sp.AR)
    -- [FP-FIN Chargeur-capteurs 1.4.8.2]
    elseif d < ADLoaderJob.EXIT_REACHED then
        why = "point de sortie atteint"
    elseif self.fpRevStill ~= nil and (g_time or 0) - self.fpRevStill > 2000 then
        why = "bloquee derriere"
-- [FP-FIN Chargeur-sortie-longue 1.4.8.0]
-- [FP-DEBUT Chargeur-sortie 1.4.2.7] condition fpRevBacking ajoutée
    elseif pre == nil and self.fpRevBacking and d > self.fpRevMin + 2 then
-- [FP-FIN Chargeur-sortie 1.4.2.7]
        why = string.format("s'eloigne du point de sortie (%.1f m)", d)
    elseif done > ADLoaderJob.REVERSE_MAX then
        why = string.format("%.0f m de marche arriere", done)
    end
    if why ~= nil then
        log("%s : fin de la marche arriere : %s, recule de %.1f m", nameOf(self.vehicle), why, done)
        self.fpRevStart = nil
-- [FP-DEBUT Chargeur-sortie 1.4.2.7]
        self.fpRevBacking = nil
-- [FP-FIN Chargeur-sortie 1.4.2.7]
        self.fpRevStill = nil
        self.fpPreSide = nil
        self.fpPreNoRoom = nil

        self.action = self.ACTION_DRIVETOUNLOAD_INIT
        if self.shovelFillLevel <= 0.01 then
            self.action = self.ACTION_DRIVETOSILO_COMMON_POINT
        end
        if self.shovelOffsetCounter > self.highestShovelOffsetCounter then
            self.shovelOffsetCounter = 0
        else
            self.shovelOffsetCounter = self.shovelOffsetCounter + 1
        end
        return
    end
-- [FP-DEBUT Chargeur-sortie-longue 1.4.8.0]
    if pre ~= nil then
        local want = math.rad(ADLoaderJob.PRETURN_ANGLE) * self.fpPreSide
        local wx, wz = pre.dx * math.cos(want) - pre.dz * math.sin(want), pre.dz * math.cos(want) + pre.dx * math.sin(want)
        local px, py, pz = getWorldTranslation(pre.node)
        local lx, lz = AutoDrive.getDriveDirection(v, px - wx * 10, py, pz - wz * 10, pre.node)
        AutoDrive.driveInDirection(v, dt, ADLoaderJob.LINE_BACK_STEER, 0.6, 0.2, 20, true, false, -lx, -lz, ADLoaderJob.LINE_BACK_SPEED, 1)
        return
    end
-- [FP-FIN Chargeur-sortie-longue 1.4.8.0]
    -- (0, 1) en marche arrière = roues droites (même convention que UnloadBGATask : direction inversée)
    AutoDrive.driveInDirection(self.vehicle, dt, 30, 0.6, 0.2, 20, true, false, 0, 1, ADLoaderJob.REVERSE_SPEED, 1)
end
ADLoaderJob.SPACE_BACK_DONE = 4     -- m reculés au moins avant cet arrêt
