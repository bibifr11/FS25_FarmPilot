-- [morceau] Gear : sens de marche et direction. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf = fpp.log, fpp.nameOf -- [morceau]

-- (29/11) pendant le chargement, pas de « roues décollées » qui lève le bras (la fourche remontait à 3,4 m et
-- restait à 50 %) ; partout ailleurs, sécurité d'origine
function LoaderTask:checkIfAllWheelsOnGround()
    if self.action == self.ACTION_LOAD or self.action == self.ACTION_LOAD_ALIGN then
        return true
    end
    return UnloadBGATask.checkIfAllWheelsOnGround(self)
end
-- [FP-FIN Chargeur-sortie 1.4.2.7]
ADLoaderJob.TRACE_TIME = 1000     -- ms entre deux lignes de suivi
ADLoaderJob.PRETURN_END = 12      -- m de fourche hors des murs : fin du pré-braquage
-- [FP-FIN Chargeur-sortie-longue 1.4.8.0]

local function articulated(v)
    return v.spec_articulatedAxis ~= nil and v.spec_articulatedAxis.rotSpeed ~= nil
end

-- vers le silo en marche avant : pas de manoeuvre arrière (actions 0 et 1)
function LoaderTask:getDriveStrategyByAngle(angleToTarget, drivingForward, dt)
-- [FP-DEBUT Chargeur-direction 1.4.2.6]
    -- (29/11) plus de « marche avant seulement » : stratégie d'origine (manoeuvres arrière permises)
-- [FP-FIN Chargeur-direction 1.4.2.6]
    return UnloadBGATask.getDriveStrategyByAngle(self, angleToTarget, drivingForward, dt)
end

-- [FP-DEBUT Chargeur-direction 1.4.2.6]
-- (29/11) Chargeuse articulée : direction calculée depuis le point de conduite du jeu (getAIDirectionNode), comme
-- les trajets sur route. Avant : depuis components[1] (une moitié de la chargeuse) -> braquage à fond d'un côté,
-- il s'écartait de la cible (log 09:53 : braquage -1,40, cible 6 -> 12 m).
function LoaderTask:fpDirNode()
    local v = self.vehicle
-- [FP-DEBUT Chargeur-cap-avant 1.4.5.4]
    -- (29/11 21h31, log 1.4.5.2 : « entree de travers, cote -3.39 m, cap -0 deg » alors qu'elle était droite) Sur
    -- les chargeuses articulées (L180H…), le point de conduite du jeu ne tourne pas avec la partie avant : cap et
    -- écart faux, recul demandé pour rien. Cap pris sur la partie avant : le nœud qui porte le bras du chargeur.
    if articulated(v) and self.armMain ~= nil and self.armMain.node ~= nil then
        local ok, front = pcall(getParent, self.armMain.node)
        if ok and front ~= nil and front ~= 0 then
            if self.fpFrontOk == nil then
                -- garde : nœud tourné vers l'avant de la machine (moins de 45 deg du nœud du jeu)
                local fx, _, fz = localDirectionToWorld(front, 0, 0, 1)
                local gx, _, gz = localDirectionToWorld(v.components[1].node, 0, 0, 1)
                local okA, aiNode = pcall(v.getAIDirectionNode, v)
                if okA and aiNode ~= nil and aiNode ~= 0 then
                    gx, _, gz = localDirectionToWorld(aiNode, 0, 0, 1)
                end
                local dot = (fx * gx + fz * gz) / math.max(1e-6, math.sqrt((fx * fx + fz * fz) * (gx * gx + gz * gz)))
                local ang = math.deg(math.acos(math.max(-1, math.min(1, dot))))
                self.fpFrontOk = ang <= 45
                log("%s : partie avant (noeud %s) a %.0f deg du point de conduite du jeu : %s", nameOf(v), tostring(getName(front)), ang,
                    self.fpFrontOk and "cap pris sur la partie avant" or "pas pris, point du jeu garde")
            end
            if self.fpFrontOk then
                return front
            end
        end
    end
-- [FP-FIN Chargeur-cap-avant 1.4.5.4]
    if articulated(v) and v.getAIDirectionNode ~= nil then
        local ok, node = pcall(v.getAIDirectionNode, v)
        if ok and node ~= nil and node ~= 0 then
            return node
        end
    end
    return nil
end

function LoaderTask:getAngleToTarget()
    local node = self:fpDirNode()
    if node == nil then
        return UnloadBGATask.getAngleToTarget(self)
    end
    local x, _, z = getWorldTranslation(node)
    local rx, _, rz = AutoDrive.localDirectionToWorld(self.vehicle, 0, 0, 1, node)
    return AutoDrive.angleBetween({ x = rx, z = rz }, { x = self.targetPoint.x - x, z = self.targetPoint.z - z })
end

function LoaderTask:handleDriveStrategy(dt)
    local node = self:fpDirNode()
    if node == nil then
        return UnloadBGATask.handleDriveStrategy(self, dt)
    end
    local s = self.driveStrategy
    local x, y, z = getWorldTranslation(node)
    local lx, lz, forwards, speed, acc
    if s == self.DRIVESTRATEGY_REVERSE_LEFT or s == self.DRIVESTRATEGY_REVERSE_RIGHT or s == self.DRIVESTRATEGY_FORWARD_LEFT or s == self.DRIVESTRATEGY_FORWARD_RIGHT then
        local back = s == self.DRIVESTRATEGY_REVERSE_LEFT or s == self.DRIVESTRATEGY_REVERSE_RIGHT
        local ox = (s == self.DRIVESTRATEGY_REVERSE_LEFT or s == self.DRIVESTRATEGY_FORWARD_LEFT) and -5 or 5
        local rx, _, rz = AutoDrive.localDirectionToWorld(self.vehicle, ox, 0, back and -5 or 5, node)
        lx, lz = AutoDrive.getDriveDirection(self.vehicle, x + rx, y, z + rz, node)
        forwards, speed, acc = not back, 8, 0.4
    else
        lx, lz = AutoDrive.getDriveDirection(self.vehicle, self.targetPoint.x, y, self.targetPoint.z, node)
        forwards, speed, acc = true, 10, 0.6
        if s == self.DRIVESTRATEGY_REVERSE then
            lx, lz, forwards, speed = -lx, -lz, false, 20
        end
    end
    self:driveInDirection(dt, 30, acc, 0.2, 20, true, forwards, lx, lz, speed, 1)
    if self.vehicle.isServer and self.vehicle.startMotor and self.vehicle.stopMotor then
        if not self.vehicle:getIsMotorStarted() and self.vehicle:getCanMotorRun() and not self.vehicle.ad.specialDrivingModule:shouldStopMotor() then
            self.vehicle:startMotor()
        end
    end
end
-- [FP-FIN Chargeur-direction 1.4.2.6]
ADLoaderJob.STRAT_HOLD = 3000
ADLoaderJob.ART_FWD_ANGLE = 60

local fpStratBeforePlate = LoaderTask.getDriveStrategyByAngle
function LoaderTask:getDriveStrategyByAngle(angleToTarget, drivingForward, dt)
    local v = self.vehicle
    if not (v.spec_articulatedAxis ~= nil and v.spec_articulatedAxis.rotSpeed ~= nil) then
        return fpStratBeforePlate(self, angleToTarget, drivingForward, dt)
    end
    local now = g_time or 0
    if self.fpStratAction ~= self.action then
        self.fpStrat = nil
        self.fpStratAction = self.action
    end
    if self.fpStrat ~= nil and now - (self.fpStratAt or 0) < ADLoaderJob.STRAT_HOLD then
        return self.fpStrat
    end
    local new
    if drivingForward and self.action == self.ACTION_DRIVETOSILO_COMMON_POINT then
        if angleToTarget > ADLoaderJob.ART_FWD_ANGLE then
            new = self.DRIVESTRATEGY_REVERSE_LEFT
        elseif angleToTarget < -ADLoaderJob.ART_FWD_ANGLE then
            new = self.DRIVESTRATEGY_REVERSE_RIGHT
        else
            new = self.DRIVESTRATEGY_FORWARDS
        end
    else
        new = fpStratBeforePlate(self, angleToTarget, drivingForward, dt)
    end
    if new ~= self.fpStrat then
        self.fpStrat = new
        self.fpStratAt = now
    end
    self.lastAngleStrategy = new
    return new
end
-- [FP-FIN Chargeur-fourche-plate 1.4.4.5]
ADLoaderJob.LINE_BACK_SPEED = 4 -- (1.4.7.5) km/h en recul vers le point d'approche (avant 6)

-- [FP-DEBUT Chargeur-inverseur2 1.4.4.9]
-- (29/11 21h04, log 1.4.4.7) À-coups AV / AR sans dépasser 1 km/h : la 1.4.4.7 remettait l'inverseur en AVANT à
-- chaque image (1285 fois en une minute). Le jeu, lui, choisit le sens tout seul pour un ouvrier (inverseur
-- automatique : WheelsUtil.updateWheelsPhysics, VehicleMotor:updateGear -> changeDirection(-1) dès que la marche
-- arrière est demandée sous 1 km/h). Les deux se battaient : marche arrière impossible, à-coups.
-- Correctif : l'inverseur n'est touché que si le jeu ne le gère pas (inverseur manuel actif,
-- getIsManualDirectionChangeActive) et il est alors mis dans le sens DEMANDÉ (avant ou arrière), jamais forcé en
-- avant. Logs : réglages lus au départ, sens demandé / inverseur / vitesse chaque seconde, chaque changement.
local function fpWantDir(v)
    if v.ad ~= nil and v.ad.fpWantForward == false then
        return -1
    end
    return 1
end

local fpDriveBeforeInverseur = AutoDrive.driveInDirection
function AutoDrive.driveInDirection(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
    if self ~= nil and self.ad ~= nil and self.ad.fpLoaderGear then
        self.ad.fpWantForward = moveForwards ~= false
        self.ad.fpWantAcc = allowedToDrive and acceleration or 0
-- [FP-DEBUT Chargeur-sens-mesure 1.4.5.3]
        if self.ad.fpSenseFlip then
            -- même braquage des roues, sens de marche donné au jeu inversé
            moveForwards = not (moveForwards ~= false)
            if lx ~= nil then
                lx = -lx
            end
        end
-- [FP-FIN Chargeur-sens-mesure 1.4.5.3]
    end
    return fpDriveBeforeInverseur(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
end

function LoaderTask:fpGearInfo()
    local v = self.vehicle
    local motor = v.getMotor ~= nil and v:getMotor() or nil
    local manual = false
    if v.getIsManualDirectionChangeActive ~= nil then
        local ok, m = pcall(v.getIsManualDirectionChangeActive, v)
        manual = ok and m == true
    end
    local rev = v.spec_drivable ~= nil and v.spec_drivable.reverserDirection or nil
    return motor, manual, rev
end

-- [FP-DEBUT Chargeur-sens-mesure 1.4.5.3]
-- (29/11 21h31, log 1.4.5.2) Marche arrière demandée (gaz 0,6, inverseur du jeu sur -1) : la L180H part en AVANT à
-- 5 km/h, le jeu freine, repart en avant (« avance et s'arrête toutes les 2 s »), fourche remplie dans le silo au
-- lieu de reculer. En 1.4.4.7 (21h02) : marche avant demandée -> 4,5 km/h en arrière. Le sens réel est l'inverse
-- du sens demandé sur cette machine.
-- Correctif : sens mesuré. Gaz demandé, machine qui ACCÉLÈRE dans le sens opposé (plus de SENSE_MIN_KMH km/h et
-- plus vite qu'au début) pendant SENSE_TIME ms -> sens donné au jeu inversé pour cette machine (même braquage des
-- roues). Même contrôle ensuite : si le sens redevient faux, il est remis. Chaque inversion est notée au log.
ADLoaderJob.SENSE_TIME = 2000
ADLoaderJob.SENSE_MAX_FIX = 3
ADLoaderJob.SENSE_MIN_KMH = 1.5

function LoaderTask:fpCheckSense(dt)
-- [FP-DEBUT Chargeur-sens-force 1.4.5.7]
    -- (29/11 21h44-21h50, log 1.4.5.4) Ce n'est pas un sens inversé : le PREMIER sens demandé marche toujours
    -- (21h49:13 AR confirmé, 21h49:41 AV confirmé), mais au changement de sens la machine continue dans l'ancien
    -- (21h49:21 AV demandé -> AR 2 à 5 km/h ; 21h49:52 AR demandé -> AV 2,5 puis 5,2 km/h), alors que l'inverseur
    -- du jeu affiche déjà le nouveau sens. L'inversion mesurée (1.4.5.3) et le verrou (1.4.5.4) sont enlevés.
    -- Correctif : machine qui roule à l'envers du sens demandé (gaz, plus de 1 km/h) pendant SENSE_TIME ms en tout
    -- -> sens remis de force dans la boîte (changeDirection(sens, true) : boîte au neutre puis rapport du bon sens),
    -- au plus SENSE_MAX_FIX fois par demande. Log avec l'état de la boîte (rapport, rapport visé, groupe, ratio).
    local v = self.vehicle
    if v.ad == nil or v.ad.fpWantForward == nil then
        return
    end
    v.ad.fpSenseFlip = nil
    local want = v.ad.fpWantForward and 1 or -1
    local kmh = math.abs((v.lastSpeedReal or 0) * 3600)
    local mv = v.movingDirection or 0
    if self.fpSenseWant ~= want then
        self.fpSenseWant, self.fpSenseWrong, self.fpSenseFixes = want, 0, 0
    end
    local wrong = (v.ad.fpWantAcc or 0) > 0.05 and mv ~= 0 and mv ~= want and kmh >= 1
    if not wrong then
        if mv == want and kmh >= 2 then
            self.fpSenseWrong = 0
        end
        return
    end
    self.fpSenseWrong = (self.fpSenseWrong or 0) + (dt or 0)
    if self.fpSenseWrong < ADLoaderJob.SENSE_TIME or (self.fpSenseFixes or 0) >= ADLoaderJob.SENSE_MAX_FIX then
        return
    end
    self.fpSenseWrong = 0
    self.fpSenseFixes = (self.fpSenseFixes or 0) + 1
    local motor = v.getMotor ~= nil and v:getMotor() or nil
    if motor == nil or motor.changeDirection == nil then
        return
    end
    local function box()
        return string.format("inverseur %s, rapport %s vise %s, groupe %s, ratio %s..%s, sens par rapport %s, par groupe %s",
            tostring(motor.currentDirection), tostring(motor.gear), tostring(motor.targetGear), tostring(motor.activeGearGroupIndex),
            tostring(motor.minGearRatio), tostring(motor.maxGearRatio), tostring(motor.directionChangeUseGear), tostring(motor.directionChangeUseGroup))
    end
    local before = box()
    local ok, err = pcall(motor.changeDirection, motor, want, true)
    log("%s : roule %s a %.1f km/h alors que %s demande, sens remis de force (%d/%d) : avant %s ; apres %s%s", nameOf(v),
        mv > 0 and "AV" or "AR", kmh, want > 0 and "AV" or "AR", self.fpSenseFixes, ADLoaderJob.SENSE_MAX_FIX, before, box(),
        ok and "" or (" ; erreur " .. tostring(err)))
-- [FP-FIN Chargeur-sens-force 1.4.5.7]
end
-- [FP-FIN Chargeur-sens-mesure 1.4.5.3]

function LoaderTask:fpForwardGear(dt)
    local v = self.vehicle
    if v.ad ~= nil then
        v.ad.fpLoaderGear = true
    end
    local motor, manual, rev = self:fpGearInfo()
    if motor == nil then
        return
    end
    if not self.fpGearInfoLogged then
        self.fpGearInfoLogged = true
        log("%s : inverseur au depart : sens %s, inverseur manuel %s, ouvrier %s, sens du poste %s, boite %s, mode inverseur %s, transmission %s, sens inverse mesure %s",
            nameOf(v), tostring(motor.currentDirection), tostring(manual),
            tostring(v.getIsAIActive ~= nil and v:getIsAIActive() or "?"), tostring(rev),
            tostring(motor.gearShiftMode), tostring(motor.directionChangeMode), tostring(motor.transmissionDirection),
            tostring(v.ad ~= nil and v.ad.fpSenseFlip == true))
    end
    local now = g_time or 0
    if now - (self.fpGearTrace or -1e9) >= ADLoaderJob.TRACE_TIME then
        self.fpGearTrace = now
        local mv = v.movingDirection or 0
        log("%s : sens demande %s (gaz %.2f), inverseur %s, roule %s %.1f km/h, inverseur manuel %s, changements FarmPilot %d, sens inverse %s, rapport %s vise %s, groupe %s",
            nameOf(v), fpWantDir(v) > 0 and "AV" or "AR", (v.ad ~= nil and v.ad.fpWantAcc) or 0, tostring(motor.currentDirection),
            mv > 0 and "AV" or (mv < 0 and "AR" or "arret"), math.abs((v.lastSpeedReal or 0) * 3600), tostring(manual), self.fpGearCount or 0,
            tostring(v.ad ~= nil and v.ad.fpSenseFlip == true), tostring(motor.gear), tostring(motor.targetGear),
            tostring(motor.activeGearGroupIndex))
    end
-- [FP-DEBUT Chargeur-sens-mesure 1.4.5.3]
    self:fpCheckSense(dt)
-- [FP-FIN Chargeur-sens-mesure 1.4.5.3]
    -- inverseur automatique (cas normal d'un ouvrier) : le jeu choisit le sens, on n'y touche pas
    if not manual or motor.changeDirection == nil or motor.currentDirection == nil then
        return
    end
    local want = fpWantDir(v)
    if motor.currentDirection ~= want then
        local was = motor.currentDirection
        local ok, err = pcall(motor.changeDirection, motor, want)
        self.fpGearCount = (self.fpGearCount or 0) + 1
        log("%s : inverseur manuel trouve sur %s, mis sur %s (demande %s) : %s", nameOf(v), tostring(was), tostring(want),
            want > 0 and "AV" or "AR", ok and ("maintenant " .. tostring(motor.currentDirection)) or ("erreur " .. tostring(err)))
    end
end
ADLoaderJob.TRAILER_SLOW_DIST = 4
ADLoaderJob.TRAILER_SLOW_SPEED = 3
ADLoaderJob.ART_STEER_LIMIT = 15

local fpDriveDirBeforeVidage = LoaderTask.driveInDirection
function LoaderTask:driveInDirection(dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
    local v = self.vehicle
    if articulated(v) and (self.action or 0) >= self.ACTION_REVERSEFROMLOAD and self.action ~= self.ACTION_DRIVETOUNLOAD then -- (1.4.7.7) pas vers la benne : ligne benne
        steeringAngleLimit = math.min(steeringAngleLimit or 30, ADLoaderJob.ART_STEER_LIMIT)
    end
    -- [FP-DEBUT Chargeur-benne-recul 1.4.7.7]
    if self.action == self.ACTION_DRIVETOUNLOAD then
        maxSpeed = math.min(maxSpeed or ADLoaderJob.TRAILER_LINE_SPEED, ADLoaderJob.TRAILER_LINE_SPEED)
        if moveForwards == false and self.fpTrPhase == "recul" then -- (1.4.7.8) pas pour la manoeuvre de demi-tour
            steeringAngleLimit = ADLoaderJob.LINE_BACK_STEER
            maxSpeed = math.min(maxSpeed, ADLoaderJob.LINE_BACK_SPEED)
        end
        -- [FP-DEBUT Chargeur-benne-manoeuvre 1.4.8.5]
        if moveForwards == false and (self.fpTrPhase == "retourne" or self.fpTrPhase == "cote") then -- (1.4.9.2 : « cote » aussi, comme la prévision)
            maxSpeed = math.min(maxSpeed, ADLoaderJob.LINE_BACK_SPEED)
        end
        if self.fpLiftMoving then -- (1.4.9.2) godet qui monte en roulant
            maxSpeed = math.min(maxSpeed, ADLoaderJob.LIFT_MOVE_SPEED)
        end
        if self.fpTrHoldUntil ~= nil then
            local now = g_time or 0
            if math.abs((v.lastSpeedReal or 0) * 3600) > 0.5 and now < (self.fpTrHoldMax or 0) then
                self.fpTrHoldUntil = now + ADLoaderJob.TURN_HOLD -- encore en mouvement : l'arrêt compte à partir de l'immobilité
            end
            if now < self.fpTrHoldUntil then
                allowedToDrive = false -- à l'arrêt : seul le braquage se met en place
            else
                self.fpTrHoldUntil = nil
            end
        end
        -- [FP-FIN Chargeur-benne-manoeuvre 1.4.8.5]
    end
    -- [FP-FIN Chargeur-benne-recul 1.4.7.7]
    if self.action == self.ACTION_DRIVETOUNLOAD and self.targetTrailer ~= nil then
        local d = self:fpForkTrailerDist()
        if d ~= nil and d < ADLoaderJob.TRAILER_SLOW_DIST then
            maxSpeed = math.min(maxSpeed or ADLoaderJob.TRAILER_SLOW_SPEED, ADLoaderJob.TRAILER_SLOW_SPEED)
        end
    end
    return fpDriveDirBeforeVidage(self, dt, steeringAngleLimit, acceleration, slowAcceleration, slowAngleLimit, allowedToDrive, moveForwards, lx, lz, maxSpeed, slowDownFactor)
end
-- [FP-FIN Chargeur-vidage-benne 1.4.7.3]
ADLoaderJob.LIFT_MOVE_SPEED = 3.5                     -- (1.4.9.2) km/h au plus pendant que le godet monte
-- [FP-DEBUT Chargeur-benne-recul 1.4.7.7]
ADLoaderJob.TRAILER_LINE_SPEED = 5
fpp.articulated = articulated -- [morceau]
