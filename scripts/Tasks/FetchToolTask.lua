-- ============================================================================================================
-- FarmPilot : FetchToolTask.lua
-- Mode Autonome : tâche « aller atteler l'outil choisi dans le HUD », comme le joueur.
--
-- Règle :
-- - Le tracteur se place devant l'outil, dans son axe (recherche de chemin de FarmPilot), recule avec la marche
--   arrière de FarmPilot jusqu'à ce que le jeu puisse atteler, attelle, relève l'outil et le replie (repli de
--   FarmPilot).
-- - Déjà devant l'outil, dans son axe, le nez à l'opposé : marche arrière tout de suite.
-- - Attelage raté : il avance dans l'axe de l'outil et recommence, au plus RETRIES fois.
-- - (09/11) Pas de chemin jusque devant l'outil (hangar, machines autour) : il avance tout droit de ROOM_DISTANCE m
--   (recule si l'avant est bloqué) et recalcule, au plus ROOM_MOVES fois, avant d'abandonner.
-- - (07/11) mod d'attelage manuel : flexibles et prise de force branchés après l'attelage, comme le joueur.
-- - (14/11) Outil posé sur un porteur (barre de coupe sur sa remorque) : la machine sautait à l'attelage. Elle
--   s'approche jusqu'à CARRIED_RANGE m (au lieu d'ATTACH_RANGE) et l'outil est attelé relevé : il est soulevé du
--   porteur au lieu d'être tiré vers le bas contre lui (isCarried, attachRange, attachRaised).
-- - Le résultat (self.result = "ok" ou la raison de l'échec) est lu par AutonomousMode:handleFinishedTask.
-- - (15/11) Couloir de marche arrière : semoir rangé de travers (35°) dans sa travée, le tracteur se plaçait 18 m
--   devant lui dans cet axe, donc devant la travée voisine, et en reculant butait sur l'outil rangé là (« le jeu
--   propose un autre attelage », raté 3 fois). Avant de se placer devant l'outil, le couloir de la marche arrière
--   (de l'attelage de l'outil à l'avant du tracteur placé devant, largeur du tracteur + CORRIDOR_MARGIN m de chaque
--   côté) est contrôlé : un autre véhicule ou outil dedans = le tracteur se place plus près (son avant
--   CORRIDOR_FRONT_GAP m avant ce véhicule, son arrière au moins FRONT_MIN_REAR m devant l'attelage) ; pas la
--   place = couloir gêné (frontDistance), la route de la place de l'outil est prise si elle existe
--   (AutonomousMode.fetchRoutePoint), sinon comme avant. Journal : « couloir de marche arrière ... ».
-- - (27/11) Outil avant posé sur un porteur (barre de coupe), pas de chemin : créneau calculé à part avant les
--   déplacements tout droit (Tasks/FetchFrontToolShunt.lua, état STATE_SHUNT).
--
-- Branché par : AutonomousMode.lua (startFetchAttach : ADFetchToolTask:new ; fetchRoutePoint et monitorFetchRoute :
-- isReady, readyFor, FRONT_MARGIN).
-- ============================================================================================================

ADFetchToolTask = ADInheritsFrom(AbstractTask)

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFetchToolTask.STATE_PLAN = 1
ADFetchToolTask.STATE_PLANNING = 2
ADFetchToolTask.STATE_DRIVING = 3
ADFetchToolTask.STATE_STOPPING = 4
ADFetchToolTask.STATE_REVERSE = 5
ADFetchToolTask.STATE_ATTACHED = 6
ADFetchToolTask.STATE_FORWARD = 7
ADFetchToolTask.STATE_ROOM = 8
ADFetchToolTask.STATE_SHUNT = 9 -- (27/11) créneau en face d'un outil avant posé sur un porteur (FetchFrontToolShunt.lua)
ADFetchToolTask.STATE_MASS_SHUNT = 10 -- (28/12) petite manœuvre devant une masse de zone (FetchFrontMassShunt.lua)

ADFetchToolTask.FRONT_MARGIN = 12         -- m entre l'avant de l'outil et l'arrière du tracteur placé devant
ADFetchToolTask.FRONT_MIN_REAR = 4        -- m (15/11) : couloir gêné, l'arrière du tracteur placé devant au moins à ça de l'attelage de l'outil
ADFetchToolTask.CORRIDOR_MARGIN = 0.5     -- m (15/11) de chaque côté du tracteur : couloir de la marche arrière
ADFetchToolTask.CORRIDOR_FRONT_GAP = 1    -- m (15/11) entre l'avant du tracteur placé devant et un autre véhicule dans le couloir
ADFetchToolTask.CORRIDOR_STEP = 0.5       -- m (15/11) entre deux points lus sur un autre véhicule
ADFetchToolTask.LOOK_AHEAD = 5            -- m : la marche arrière vise un point de l'axe de l'outil, à cette distance derrière le tracteur
ADFetchToolTask.AIM_BEHIND = 3            -- m : ce point ne va pas plus loin que ça dans l'outil
ADFetchToolTask.READY_LATERAL = 1.5       -- m d'écart à l'axe de l'outil accepté pour reculer tout de suite
ADFetchToolTask.READY_ANGLE = 15          -- ° d'écart à l'axe de l'outil accepté pour reculer tout de suite
ADFetchToolTask.READY_MAX = 30            -- m devant l'outil au plus pour reculer tout de suite
ADFetchToolTask.HITCH_AIM = 4             -- m entre les points d'attelage : la marche arrière vise le point d'attelage de l'outil, plus son axe
ADFetchToolTask.DIRECT_BEARING = 25       -- ° : marche arrière directe si le point d'attelage de l'outil est derrière le tracteur, à moins de ça de son axe
ADFetchToolTask.DIRECT_ANGLE = 40         -- ° entre le tracteur et l'outil au plus pour la marche arrière directe (le jeu attelle jusqu'à 70°)
ADFetchToolTask.DIRECT_MAX = 15           -- m entre les points d'attelage au plus pour la marche arrière directe
ADFetchToolTask.DIRECT_SIDE = 0.6         -- m de côté toujours acceptés (tout près, l'angle ne veut plus rien dire)
ADFetchToolTask.ATTACH_RANGE = 0.8        -- m entre les points d'attelage pour essayer d'atteler
ADFetchToolTask.CARRIED_RANGE = 0.3       -- m : pareil pour un outil posé sur un porteur (le jeu rattrape l'écart d'un coup)
ADFetchToolTask.MISS_MARGIN = 0.6         -- m : la distance remonte de ça après le plus près = raté
ADFetchToolTask.STALL_STEP = 0.03         -- m : se rapprocher de moins que ça du point d'attelage ne compte pas
ADFetchToolTask.STALL_TIME = 1200         -- ms sans se rapprocher : le tracteur bute contre l'outil, on attelle si le jeu le permet (il attelle de plus loin qu'ATTACH_RANGE)
ADFetchToolTask.STALL_GIVE_UP = 8000      -- ms sans se rapprocher ni atteler : on arrête de pousser (attelage raté)
ADFetchToolTask.REVERSE_TIMEOUT = 90000   -- ms
ADFetchToolTask.STOP_TIMEOUT = 8000       -- ms pour s'arrêter avant de reculer
ADFetchToolTask.CURVE_STUCK_TIME = 10000  -- ms arrêté sur la courbe d'entrée (AutonomousNoseIn.lua) : recherche de chemin
ADFetchToolTask.BLOCKED_TIME = 15000      -- ms (27/11) arrêté sur le chemin derrière un véhicule qui ne bouge pas : nouveau calcul
ADFetchToolTask.BLOCKED_REPLANS = 2       -- nouveaux calculs au plus, puis « pas de chemin »
ADFetchToolTask.ATTACHED_TIME = 2500      -- ms après l'attelage (béquilles, relevage) avant de partir
ADFetchToolTask.CONNECT_TIME = 500        -- ms après l'attelage : flexibles et prise de force (mod d'attelage manuel)
ADFetchToolTask.RETRIES = 2               -- attelage raté : on avance dans l'axe et on recommence, au plus ce nombre de fois
ADFetchToolTask.FORWARD_ROOM = 10         -- m d'avance (en plus de la longueur du tracteur) pour reprendre l'axe
ADFetchToolTask.FORWARD_TIMEOUT = 30000   -- ms
ADFetchToolTask.PLANNING_TIMEOUT = 20000  -- ms (30/11) : calcul du chemin vers l'outil, au plus
ADFetchToolTask.FORWARD_MIN = 6           -- m (30/11) : recul d'un nouvel essai, au moins, depuis l'endroit du raté
ADFetchToolTask.ROOM_DISTANCE = 10        -- m tout droit quand il n'y a pas de chemin, avant un nouveau calcul
ADFetchToolTask.ROOM_MIN = 3              -- m (30/11) libres au moins d'un côté pour bouger, sinon « pas de chemin »
ADFetchToolTask.ROOM_MOVES = 2            -- fois au plus
ADFetchToolTask.ROOM_SPEED = 5            -- km/h
ADFetchToolTask.ROOM_BLOCKED = 1500       -- ms bloqué par un obstacle : on s'arrête là
ADFetchToolTask.ROOM_TIMEOUT = 25000      -- ms
ADFetchToolTask.APPROACH_TEXT = "marche arrière" -- journal (attelage avant : « marche avant »)

-- ------------------------------------------------------------------------------------------------------------
-- Création
-- ------------------------------------------------------------------------------------------------------------
-- direct (10/11) : arrivé par la route de la place de l'outil, en marche arrière et à portée : marche arrière tout de
-- suite vers le point d'attelage, même si l'outil a bougé (pas dans l'axe à READY_LATERAL / READY_ANGLE près)
function ADFetchToolTask:new(vehicle, tool, direct)
    local o = ADFetchToolTask:create()
    o.vehicle = vehicle
    o.tool = tool
    o.direct = direct == true
    o.result = nil
    return o
end

function ADFetchToolTask:setUp()
    self.carried = nil
    self.state = ADFetchToolTask.STATE_PLAN
    self.timer = 0
    self.minDistance = math.huge
    self.retries = 0
    self.roomMoves = 0
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

-- pour la route vers l'outil (AutonomousMode) : prêt à reculer ?, distance entre les points d'attelage, à portée
-- d'une marche arrière directe ?
function ADFetchToolTask.readyFor(vehicle, tool)
    local _, joint = ADAutonomousManager.matchJoints(vehicle, tool, true)
    local hitch = ADAutonomousManager.toolHitch(vehicle, tool)
    if hitch == nil or joint == nil or joint.jointTransform == nil then
        return false, nil, false
    end
    local ax, _, az = getWorldTranslation(joint.jointTransform)
    return ADFetchToolTask.isReady(vehicle, hitch), MathUtil.vector2Length(ax - hitch.x, az - hitch.z), ADFetchToolTask.isReachable(vehicle, hitch, ax, az)
end

-- ------------------------------------------------------------------------------------------------------------
-- À chaque image (fonction principale)
-- ------------------------------------------------------------------------------------------------------------
function ADFetchToolTask:holdVehicle(dt)
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
end

-- (30/11) trace de vitesse des manœuvres outil / masse (versions privées) : une ligne par seconde, dans masse.xml
ADFetchToolTask.SPEED_TRACE_MS = 1000
function ADFetchToolTask.speedTrace(vehicle, what)
    if vehicle == nil or vehicle.ad == nil or ADTraces == nil or ADTraces.isOn == nil or not ADTraces.isOn() then
        return
    end
    local now = g_time or 0
    if vehicle.ad.fpSpeedTraceAt ~= nil and now - vehicle.ad.fpSpeedTraceAt < ADFetchToolTask.SPEED_TRACE_MS then
        return
    end
    vehicle.ad.fpSpeedTraceAt = now
    local dpm = vehicle.ad.drivePathModule
    local sd = vehicle.ad.smoothDrive
    local sdm = vehicle.ad.specialDrivingModule
    print(string.format("[FarmPilot Autonome] [Masses] %s : manœuvre %s : roule %.1f km/h (sens %s), limite chemin %s, demandé %s, accélérateur %s",
        tostring(vehicle.ad.stateModule:getName()), tostring(what), math.abs((vehicle.lastSpeedReal or 0) * 3600), tostring(vehicle.movingDirection),
        dpm ~= nil and type(dpm.speedLimit) == "number" and string.format("%.1f (%s)", dpm.speedLimit, tostring(dpm.fpSpeedWhyNow or "?")) or "-",
        sd ~= nil and type(sd.lastTarget) == "number" and string.format("%.1f", sd.lastTarget) or "-",
        sd ~= nil and type(sd.lastPedal) == "number" and string.format("%.2f", sd.lastPedal) or "-"))
end

function ADFetchToolTask:update(dt)
    self.timer = self.timer + dt
    ADFetchToolTask.speedTrace(self.vehicle, "prise d'outil, état " .. tostring(self.state) .. (self.state == ADFetchToolTask.STATE_REVERSE and self.fpGeom ~= nil and (", " .. self.fpGeom) or ""))
    if self.tool == nil or self.tool.isDeleted then
        self:finish("gone")
        return
    end
    local attacher = self.tool.getAttacherVehicle ~= nil and self.tool:getAttacherVehicle() or nil
    if attacher ~= nil and self.state ~= ADFetchToolTask.STATE_ATTACHED then
        if attacher == self.vehicle then
            -- attelé (par le joueur ou par nous)
            self:onAttached()
        else
            self:finish("busy")
        end
        return
    end

    if self.state == ADFetchToolTask.STATE_PLAN then
        self:holdVehicle(dt)
        local _, hitch = self:getJoints()
        if hitch == nil then
            self:finish("noJoint")
            return
        end
        if self:isReadyToReverse(hitch) then
            self.direct = false
            ADAutonomousManager.log("%s : déjà devant l'outil, %s", tostring(self.vehicle.ad.stateModule:getName()), self.APPROACH_TEXT)
            self:setState(ADFetchToolTask.STATE_STOPPING)
            return
        end
        -- (12/11) chemin tout prêt donné par celui qui a créé la tâche (barre sur une remorque reculée dans l'entrée
        -- du champ : la courbe du chemin jusqu'au cadre, Modes/AutonomousHeaderBackIn.lua) ; une seule fois, sinon
        -- la suite habituelle
        if self.presetPath ~= nil then
            local preset = self.presetPath
            self.presetPath = nil
            local ok, path = FarmPilotCall(preset, self.vehicle, hitch)
            if ok and path ~= nil and #path > 0 then
                self.direct = false
                self.vehicle.ad.drivePathModule:setWayPoints(path)
                self.onCurve = true
                self.curveStuck = 0
                self:setState(ADFetchToolTask.STATE_DRIVING)
                return
            end
        end
        -- (10/11) outil avant au fond d'une place prise en marche arrière : une courbe calculée depuis la route qui
        -- passe devant, pas de recherche de chemin ; une seule fois, voir Modes/AutonomousNoseIn.lua
        if self.noseInPlace ~= nil and ADNoseIn ~= nil then
            local place = self.noseInPlace
            self.noseInPlace = nil
            local ok, path, c = FarmPilotCall(ADNoseIn.pathFromVehicle, self.vehicle, place, self.tool, self.noseInAhead, { self.tool })
            if ok and path ~= nil and #path > 0 then
                self.direct = false
                self.vehicle.ad.drivePathModule:setWayPoints(path)
                ADAutonomousManager.log("%s : entrée en courbe vers l'outil (%.0f° puis %.0f°, %.1f m, rayon %.1f m)", tostring(self.vehicle.ad.stateModule:getName()),
                    math.deg(c.arc1), math.deg(c.arc2), c.length, c.radius)
                self.onCurve = true
                self.curveStuck = 0
                self:setState(ADFetchToolTask.STATE_DRIVING)
                return
            end
            ADAutonomousManager.log("%s : pas de courbe d'ici vers l'outil (%s), recherche de chemin", tostring(self.vehicle.ad.stateModule:getName()), ok and "trop serrée, trop longue ou trop loin des routes" or tostring(path))
        end
        if self.direct then
            -- une seule fois : après un déplacement faute de chemin, la règle habituelle
            self.direct = false
            local joint = self:getJoints()
            if joint ~= nil and self:isReachableFrom(hitch, joint.x, joint.z) then
                self.aimHitch = true
                ADAutonomousManager.log("%s : outil pas dans l'axe, %s vers son point d'attelage", tostring(self.vehicle.ad.stateModule:getName()), self.APPROACH_TEXT)
                self:setState(ADFetchToolTask.STATE_STOPPING)
                return
            end
        end
        -- (28/12) masse d'une zone : petite manœuvre avant / arrière d'abord (Tasks/FetchFrontMassShunt.lua) ; rien
        -- trouvé, ou réglage ADMassShunt.ON = false : la suite d'avant
        if ADMassShunt ~= nil and ADMassShunt.start(self, hitch) then
            return
        end
        local front = self:getFrontPoint(hitch)
        local pf = self.vehicle.ad.pathFinderModule
        pf:reset()
        -- (15/11) barre de coupe sur sa remorque : jamais le secours qui traverse la culture (noFallback posé par
        -- Modes/AutonomousHeader.lua, startFetchAttach)
        pf.noFallback = self.noFallback == true
        -- (26/11) barre de coupe sur sa remorque : jamais sur un autre champ que celui à récolter (area) ; remorque
        -- posée dans le champ à récolter : sa culture ne compte pas (cropFree) ; posés par
        -- Modes/AutonomousHeaderYard.lua (fetchRules)
        pf.fpArea = self.area
        pf.cropFree = self.cropFree
        pf.fpCropOff = self.area ~= nil and self.cropFree ~= nil -- (27/12) barre posée dans le champ à récolter : Strict levé
        -- pas de boucle pour rejoindre un point tout proche (elle passait sous l'arbre du bord du chemin)
        pf.fpNoLoop = self.area ~= nil
        -- (27/11, masse « Fendt 3300 », charrue « Diamant 8 » garée derrière sa place) le calcul vise un point d'élan
        -- PATHFINDER_TARGET_DISTANCE m avant la place devant l'outil ; il tombait dans un véhicule garé, le tracteur
        -- s'arrêtait devant et attendait sans fin : l'élan est raccourci jusqu'à un point libre
        local runUp = self:freeRunUp(hitch, front)
        if runUp ~= nil then
            pf.PATHFINDER_TARGET_DISTANCE = runUp
        end
        pf:startPathPlanningTo(front, self:pathHeading(hitch))
        pf.PATHFINDER_TARGET_DISTANCE = nil
        ADAutonomousManager.log("%s : chemin vers l'avant de l'outil (%.0f, %.0f)", tostring(self.vehicle.ad.stateModule:getName()), front.x, front.z)
        self:setState(ADFetchToolTask.STATE_PLANNING)
    elseif self.state == ADFetchToolTask.STATE_PLANNING then
        local pf = self.vehicle.ad.pathFinderModule
        -- (30/11) calcul qui ne finit pas (570 collé à une masse : cases de 0,5 m, plus de 50 s, tracteur figé) :
        -- au-delà de PLANNING_TIMEOUT, compté comme « pas de chemin » (place d'abord, puis nouveau calcul)
        local timedOut = not pf:hasFinished() and self.timer > ADFetchToolTask.PLANNING_TIMEOUT
        if timedOut then
            ADAutonomousManager.log("%s : calcul du chemin vers l'outil trop long (%.0f s), compté sans chemin", tostring(self.vehicle.ad.stateModule:getName()), self.timer / 1000)
        end
        if pf:hasFinished() or timedOut then
            local path = not timedOut and pf:getPath() or nil
            if path == nil or #path == 0 then
                -- (27/11) outil avant posé sur un porteur : créneau calculé à part (Tasks/FetchFrontToolShunt.lua)
                if self:shuntStart() then
                    return
                end
                -- (09/11) un peu de place d'abord, puis nouveau calcul
                if self:startRoom() then
                    return
                end
                self:finish("noPath")
                return
            end
            self.vehicle.ad.drivePathModule:setWayPoints(path)
            self:setState(ADFetchToolTask.STATE_DRIVING)
        else
            pf:update(dt)
            self:holdVehicle(dt)
        end
    elseif self.state == ADFetchToolTask.STATE_DRIVING then
        local dpm = self.vehicle.ad.drivePathModule
        if dpm:isTargetReached() then
            self.onCurve = false
            self:setState(ADFetchToolTask.STATE_STOPPING)
        else
            self.vehicle.ad.fpToolPath = true
            dpm:update(dt)
            self.vehicle.ad.fpToolPath = nil
            if self:updateBlocked(dt) then
                return
            end
            -- la courbe ne regarde pas les obstacles : arrêté dessus trop longtemps (quelque chose sur le passage),
            -- recherche de chemin d'où il est
            if self.onCurve then
                if math.abs(self.vehicle.lastSpeedReal or 0) < 0.0003 then
                    self.curveStuck = (self.curveStuck or 0) + dt
                else
                    self.curveStuck = 0
                end
                if self.curveStuck >= ADFetchToolTask.CURVE_STUCK_TIME or self.driveStuck then
                    ADAutonomousManager.log("%s : arrêté sur la courbe vers l'outil (passage occupé), recherche de chemin", tostring(self.vehicle.ad.stateModule:getName()))
                    self.driveStuck = nil
                    self.onCurve = false
                    self:setState(ADFetchToolTask.STATE_PLAN)
                end
            end
        end
    elseif self.state == ADFetchToolTask.STATE_STOPPING then
        self:holdVehicle(dt)
        if math.abs(self.vehicle.lastSpeedReal) < 0.0015 or self.timer > ADFetchToolTask.STOP_TIMEOUT then
            self.minDistance = math.huge
            self:setState(ADFetchToolTask.STATE_REVERSE)
        end
    elseif self.state == ADFetchToolTask.STATE_REVERSE then
        self:updateReverse(dt)
    elseif self.state == ADFetchToolTask.STATE_FORWARD then
        self:updateForward(dt)
    elseif self.state == ADFetchToolTask.STATE_ROOM then
        self:updateRoom(dt)
    elseif self.state == ADFetchToolTask.STATE_SHUNT then
        self:shuntUpdate(dt)
    elseif self.state == ADFetchToolTask.STATE_MASS_SHUNT then
        ADMassShunt.update(self, dt)
    elseif self.state == ADFetchToolTask.STATE_ATTACHED then
        self:holdVehicle(dt)
        if not self.connected and self.timer >= ADFetchToolTask.CONNECT_TIME then
            self.connected = true
            self:connectManual()
        end
        if self.timer >= ADFetchToolTask.ATTACHED_TIME then
            self:prepareForRoad()
            self:finish("ok")
        end
    end
end

function ADFetchToolTask:setState(state)
    self.state = state
    self.timer = 0
    if state == ADFetchToolTask.STATE_REVERSE then
        -- nouvelle approche : « ne se rapproche plus » repart de zéro
        self.stallDistance = nil
        self.stallTime = 0
    end
end

-- (11/11) faucheuse repliée : le tracteur butait contre l'outil avant ATTACH_RANGE et poussait sans jamais essayer
-- d'atteler, alors que le jeu attelle de plus loin. Renvoie : ne se rapproche plus (on essaie d'atteler), ne se
-- rapproche plus depuis trop longtemps (on arrête de pousser).
function ADFetchToolTask:updateStall(dt, distance)
    if self.stallDistance == nil or distance < self.stallDistance - ADFetchToolTask.STALL_STEP then
        self.stallDistance = distance
        self.stallTime = 0
    else
        self.stallTime = (self.stallTime or 0) + dt
    end
    return self.stallTime >= ADFetchToolTask.STALL_TIME, self.stallTime >= ADFetchToolTask.STALL_GIVE_UP
end

-- arrêté contre l'outil sans pouvoir atteler : une ligne au journal, avec ce que le jeu répond
function ADFetchToolTask:logBlocked(distance)
    ADAutonomousManager.log("%s : n'avance plus, à %.2f m du point d'attelage de l'outil, sans pouvoir atteler (%s)",
        tostring(self.vehicle.ad.stateModule:getName()), distance, tostring(self.attachWhy or "raison inconnue"))
end

-- ------------------------------------------------------------------------------------------------------------
-- Marche arrière vers l'outil, nouvel essai
-- ------------------------------------------------------------------------------------------------------------
-- marche arrière de FarmPilot (ADSpecialDrivingModule:reverseToPoint) vers un point dans l'axe de l'outil ;
-- sans le contrôle de collision arrière, qui verrait l'outil lui-même
function ADFetchToolTask:updateReverse(dt)
    local joint, hitch = self:getJoints()
    if joint == nil then
        self:holdVehicle(dt)
        self:finish("noJoint")
        return
    end
    local distance = MathUtil.vector2Length(joint.x - hitch.x, joint.z - hitch.z)
    -- passé à côté ou au-delà du point d'attelage
    local past = (joint.x - hitch.x) * hitch.dirX + (joint.z - hitch.z) * hitch.dirZ < -ADFetchToolTask.MISS_MARGIN
    if distance < self.minDistance then
        self.minDistance = distance
    end
    local stalled, blocked = self:updateStall(dt, distance)
    local range = self:attachRange()
    if distance <= range or stalled then
        if distance <= range then
            self:holdVehicle(dt)
        end
        if self:tryAttach(distance) then
            return
        end
    end
    if blocked then
        self:logBlocked(distance)
    end
    if past or blocked or (self.minDistance < 3 and distance > self.minDistance + ADFetchToolTask.MISS_MARGIN) then
        self:holdVehicle(dt)
        if self.retries < ADFetchToolTask.RETRIES then
            self.retries = self.retries + 1
            ADAutonomousManager.log("%s : attelage raté (au plus près %.2f m), on avance %s et on recommence (%d/%d)", tostring(self.vehicle.ad.stateModule:getName()), self.minDistance, self.aimHitch and "tout droit" or "dans l'axe", self.retries, ADFetchToolTask.RETRIES)
            self:setState(ADFetchToolTask.STATE_FORWARD)
            return
        end
        if self.aimHitch then
            -- visée directe ratée : la règle habituelle (chemin jusque devant l'outil, puis marche arrière dans son axe)
            self.aimHitch = false
            self.retries = 0
            ADAutonomousManager.log("%s : attelage raté en visant le point d'attelage (au plus près %.2f m), on repasse devant l'outil", tostring(self.vehicle.ad.stateModule:getName()), self.minDistance)
            self:setState(ADFetchToolTask.STATE_PLAN)
            return
        end
        ADAutonomousManager.log("%s : attelage raté (au plus près %.2f m, maintenant %.2f m)", tostring(self.vehicle.ad.stateModule:getName()), self.minDistance, distance)
        self:finish("missed")
        return
    end
    if self.timer > ADFetchToolTask.REVERSE_TIMEOUT then
        self:holdVehicle(dt)
        self:finish("timeout")
        return
    end
    if distance <= range then
        -- à portée mais le jeu n'attelle pas encore : tout doucement
        self:reverseTo(dt, hitch, 1, distance)
    else
        self:reverseTo(dt, hitch, math.min(5, math.max(1.5, distance * 0.6)), distance)
    end
end

-- attelage raté : on avance en reprenant l'axe de l'outil, assez loin pour reculer droit, puis on recommence
function ADFetchToolTask:updateForward(dt)
    local _, hitch = self:getJoints()
    if hitch == nil then
        self:holdVehicle(dt)
        self:finish("noJoint")
        return
    end
    local vx, _, vz = getWorldTranslation(self.vehicle.components[1].node)
    local along = (vx - hitch.x) * hitch.dirX + (vz - hitch.z) * hitch.dirZ
    local room = ((self.vehicle.size ~= nil and self.vehicle.size.length) or 6) + ADFetchToolTask.FORWARD_ROOM
    if self.aimHitch then
        -- (10/11) outil qui a bougé : on s'éloigne tout droit de son point d'attelage, par où on est venu (son axe peut
        -- être en travers de la place), puis on recule de nouveau vers lui
        local away = MathUtil.vector2Length(vx - hitch.x, vz - hitch.z)
        if away >= room or away < 0.1 or self.timer > ADFetchToolTask.FORWARD_TIMEOUT then
            self:setState(ADFetchToolTask.STATE_STOPPING)
            return
        end
        local point = { x = vx + (vx - hitch.x) / away * 8, y = hitch.y, z = vz + (vz - hitch.z) / away * 8 }
        self.vehicle.ad.specialDrivingModule:driveToPoint(dt, point, 4, true, 0.6, 8, true)
        return
    end
    if along >= room or self.timer > ADFetchToolTask.FORWARD_TIMEOUT then
        self:setState(ADFetchToolTask.STATE_STOPPING)
        return
    end
    local aim = math.max(along, 0) + 8
    local point = { x = hitch.x + hitch.dirX * aim, y = hitch.y, z = hitch.z + hitch.dirZ * aim }
    self.vehicle.ad.specialDrivingModule:driveToPoint(dt, point, 4, true, 0.6, 8, true)
end

function ADFetchToolTask:abort()
end

-- tout près de l'outil (arrêt, marche arrière) : l'outil n'est pas un obstacle
function ADFetchToolTask:getExcludedVehiclesForCollisionCheck()
    if self.state ~= nil and self.state >= ADFetchToolTask.STATE_STOPPING and self.tool ~= nil then
        return { self.tool }
    end
    return {}
end

function ADFetchToolTask:getI18nInfo()
    if self.state == ADFetchToolTask.STATE_PLANNING then
        return self:getPlanningI18n()
    end
    if self.state == ADFetchToolTask.STATE_MASS_SHUNT then
        return ADMassShunt.getI18nInfo(self)
    end
    return "$l10n_AD_task_autonomous_fetch;"
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FetchToolTask = fpp -- [morceau]
source(Utils.getFilename("scripts/Tasks/FetchToolTaskPoint.lua", g_currentModDirectory)) -- point d'attelage, couloir et distance -- [morceau]
source(Utils.getFilename("scripts/Tasks/FetchToolTaskRoom.lua", g_currentModDirectory)) -- place pour manœuvrer et blocage -- [morceau]
source(Utils.getFilename("scripts/Tasks/FetchToolTaskAttach.lua", g_currentModDirectory)) -- attelage et branchement -- [morceau]
