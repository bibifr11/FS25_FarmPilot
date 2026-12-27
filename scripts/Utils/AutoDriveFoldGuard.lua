-- ============================================================================================================
-- FarmPilot : AutoDriveFoldGuard.lua
-- Complément du repli des outils d'AutoDrive (AutoDrive:onUpdate dans Specialization.lua, AutoDrive.foldAllImplements
-- et AutoDrive.getAllImplementsFolded dans AutoDriveUtilFuncs.lua, réglage « Replier les outils »).
--
-- (08/11) Vérifier la fermeture des outils avant de partir : le tracteur partait parfois alors qu'ils n'étaient
-- pas fermés.
-- (08/11) La rampe du Case IH Patriot 4450 se replie mal, reste à la verticale,
-- très haute, et accroche la porte du hangar sur le trajet vers G_Epandeur.
--
-- Règle : à chaque départ (FarmPilot lancé, outil attelé, fin de chargement ou de déchargement), le tracteur reste
-- arrêté, moteur tournant :
--   1. tant qu'un outil bouge encore (repli ou dépli en cours, attelage qui monte ou descend, ordre de repli du jeu
--      en attente, par exemple celui de Courseplay en fin de champ), puis encore 1 s sans aucun mouvement ;
--   2. « Replier les outils » = oui : tant qu'un outil n'est pas complètement replié. Plus de départ au bout de
--      30 s : un repli arrêté en route est relancé vers la position route (l'ordre « bascule » d'AutoDrive ne fait
--      plus rien une fois la moitié du repli passée), l'outil est relevé d'abord si le jeu refuse de replier un outil
--      baissé ; tant qu'il ne se replie pas, message au joueur toutes les minutes ;
--   3. « Replier les outils » = non : un repli vu en cours puis arrêté en route est terminé (jamais de départ à moitié
--      replié) ; un outil déplié qui ne bouge pas reste tel quel (réglage respecté).
--
-- (19/11) Pas de repli quand le départ reprend le travail au champ sur place (Lexion 6900 + Convio Flex 1080 arrêtée
-- en pleine ligne du champ 80 puis remise en marche : « repli refusé, outil allumé » en boucle, elle ne repartait
-- jamais) : étape « plan » ou « travail » du mode Autonome, tâche de travail au champ (FarmPilot) en cours ou en
-- attente, « déjà dans le champ », ou outil allumé et baissé sur un champ. Le garde reste entier pour les départs
-- sur route. Un repli refusé parce que l'outil est allumé : l'outil est éteint d'abord, puis replié.
--
-- (21/11, 1.1.9.6) Machine pleine que le jeu refuse de replier (Lexion 6900, trémie pas vide, lancée vers un autre
-- champ : « Le pliage n'est pas permis quand l'outil est rempli. », départ retenu sans fin) : elle ne retient plus le
-- départ, elle part dépliée (une ligne au journal) : on démarre partout sans avoir à refermer la trémie.
--
-- (21/11) Pas de repli non plus au silo en mode Tassage (MF 7S.210 + Stego 485 Pro, Silo 1 Ferme BGA : rouleau replié
-- par ce garde, tassage outil replié) : tâche de tassage (SiloCompactorTask.lua, task.fpSiloCompact) en cours ou en
-- attente. Elle déplie ses outils elle-même. Le trajet jusqu'au silo garde le repli.
--
-- Appelé au début d'AutoDrive:onUpdate (Specialization.lua, une ligne), avant la mise à jour des tâches : il rend
-- « pas de mise à jour des tâches, arrêter le véhicule » tant qu'il retient le départ.
-- ============================================================================================================

-- (26/12) Plein ou atelier lancé sans arrêt du chauffeur (réservoir bas à la fin du plan, ou pendant le travail) : le
-- repli n'était demandé qu'au démarrage du chauffeur (startAutoDrive), le tracteur partait sur la route outil déplié.
-- Le même contrôle qu'au démarrage est redemandé au départ de ces tâches (ADFoldGuard.beforeRoadTask).

ADFoldGuard = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFoldGuard.MIN_WAIT = 1000       -- ms d'observation au moins à chaque départ (l'ordre de repli de Courseplay arrive après)
ADFoldGuard.SETTLE = 1000         -- ms sans aucun mouvement avant de partir
ADFoldGuard.STALL = 3000          -- ms sans mouvement d'un outil pas replié avant de relancer son repli (puis entre deux essais)
ADFoldGuard.LOGGED_TRIES = 3      -- relances écrites dans le log par outil et par départ (les suivantes avec le message)
ADFoldGuard.PENDING_MAX = 20000   -- ms pendant lesquelles un attelage qui bouge ou un ordre du jeu en attente retient le départ
ADFoldGuard.WARN_EVERY = 60000    -- ms entre deux messages au joueur (le premier après autant d'attente)
ADFoldGuard.SAMPLE = 250          -- ms entre deux lectures du temps d'animation de repli
ADFoldGuard.MOVE_EPS = 0.0001     -- variation du temps d'animation de repli entre deux lectures comptée comme un mouvement
ADFoldGuard.END_EPS = 0.01        -- tolérance aux bouts (replié, déplié, position intermédiaire)
ADFoldGuard.JOINT_STILL = 500     -- ms sans variation de position d'un attelage marqué « en mouvement » : il ne bouge plus

-- ------------------------------------------------------------------------------------------------------------
-- Outils et états
-- ------------------------------------------------------------------------------------------------------------
function ADFoldGuard.nameOf(object)
    if object ~= nil and object.getName ~= nil then
        local ok, name = FarmPilotCall(object.getName, object)
        if ok and name ~= nil then
            return tostring(name)
        end
    end
    return "?"
end

-- pourcentage replié (sens de travail -1 : replié à 1 ; sens +1 : replié à 0)
function ADFoldGuard.foldedPercent(spec)
    local t = spec.foldAnimTime or 0
    if (spec.turnOnFoldDirection or 1) < 0 then
        return math.floor(t * 100 + 0.5)
    end
    return math.floor((1 - t) * 100 + 0.5)
end

-- arrêté entre ses bouts : ni replié, ni déplié, ni à la position intermédiaire (rampe levée dépliée)
function ADFoldGuard.isBetween(spec)
    local t = spec.foldAnimTime or 0
    local e = ADFoldGuard.END_EPS
    if t <= e or t >= 1 - e then
        return false
    end
    return spec.foldMiddleAnimTime == nil or math.abs(t - spec.foldMiddleAnimTime) > e
end

function ADFoldGuard.isFoldAnimPlaying(object, spec)
    if object.getIsAnimationPlaying == nil then
        return false
    end
    for _, part in pairs(spec.foldingParts) do
        if part.animationName ~= nil and object:getIsAnimationPlaying(part.animationName) then
            return true
        end
    end
    return false
end

-- un attelage du convoi (avec un outil dessus) monte ou descend
-- (09/11) le jeu laisse parfois l'indicateur « en mouvement » levé sur un attelage déjà à sa position (il ne le
-- baisse que si la position change) : départ retenu 21 s avec une benne. Un attelage marqué en mouvement compte
-- seulement si sa position a bougé dans la dernière demi-seconde (suivi par départ dans guard.joints).
function ADFoldGuard.isJointMoving(objects, guard, now)
    local moving = false
    for _, object in pairs(objects) do
        local spec = object.spec_attacherJoints
        if spec ~= nil and spec.attacherJoints ~= nil and spec.attachedImplements ~= nil then
            for _, implement in pairs(spec.attachedImplements) do
                local joint = implement.jointDescIndex ~= nil and spec.attacherJoints[implement.jointDescIndex] or nil
                if joint ~= nil and joint.isMoving then
                    if guard == nil or now == nil then
                        return true
                    end
                    guard.joints = guard.joints or {}
                    local alpha = joint.moveAlpha or 0
                    local rec = guard.joints[joint]
                    if rec == nil then
                        rec = {alpha = alpha, changedAt = now}
                        guard.joints[joint] = rec
                    elseif math.abs(alpha - rec.alpha) > ADFoldGuard.MOVE_EPS then
                        rec.alpha, rec.changedAt = alpha, now
                    end
                    if now - rec.changedAt < ADFoldGuard.JOINT_STILL then
                        moving = true
                    end
                end
            end
        end
    end
    return moving
end

-- ordre du jeu en attente (repli « jusqu'au bout » demandé par Courseplay, pas encore accepté par l'outil)
-- (09/11) le jeu n'efface cet ordre que pendant le travail de l'ouvrier : une fois Courseplay arrêté, il reste
-- même quand c'est fait. Un ordre déjà terminé (getIsFinished) ne retient plus le départ.
function ADFoldGuard.isGameOrderPending(vehicle)
    local root = vehicle.rootVehicle or vehicle
    local controller = root.actionController
    if controller == nil or controller.actions == nil then
        return false
    end
    for _, action in pairs(controller.actions) do
        local direction = action.forceDirectionUntilFinished
        if direction ~= nil then
            local finished = false
            if action.getIsFinished ~= nil then
                local ok, f = FarmPilotCall(action.getIsFinished, action, direction)
                finished = ok and f == true
            end
            if not finished then
                return true
            end
        end
    end
    return false
end

function ADFoldGuard.describe(guard)
    local parts = {}
    for object, _ in pairs(guard.parts) do
        if object.spec_foldable ~= nil then
            parts[#parts + 1] = string.format("%s replie a %d %%", ADFoldGuard.nameOf(object), ADFoldGuard.foldedPercent(object.spec_foldable))
        end
    end
    return #parts > 0 and table.concat(parts, ", ") or "pas d'outil repliable"
end

-- ------------------------------------------------------------------------------------------------------------
-- Reprise du travail au champ sur place : pas de repli (rend la raison, ou nil)
-- ------------------------------------------------------------------------------------------------------------
ADFoldGuard.FIELD_TASKS = {"FieldWorkTask", "ADFieldPlanTask"}

function ADFoldGuard.isFieldTask(task)
    if task == nil then
        return false
    end
    if task.inField == true then
        return true -- « déjà dans le champ » (AutonomousMode:departToField)
    end
    for _, name in ipairs(ADFoldGuard.FIELD_TASKS) do
        local class = rawget(_G, name)
        if class ~= nil then
            local mt = getmetatable(task)
            local c = mt ~= nil and mt.__index or nil
            local guardLoop = 0
            while type(c) == "table" and guardLoop < 10 do
                if c == class then
                    return true
                end
                local cmt = getmetatable(c)
                c = cmt ~= nil and cmt.__index or nil
                guardLoop = guardLoop + 1
            end
        end
    end
    return false
end

-- tâches qui quittent le champ sans repasser par le démarrage du chauffeur
ADFoldGuard.ROAD_TASKS = {"RefuelTask", "RepairTask", "ExitFieldTask"}

function ADFoldGuard.isRoadTask(task)
    local mt = task ~= nil and getmetatable(task) or nil
    local class = mt ~= nil and mt.__index or nil
    if class == nil then
        return false
    end
    for _, name in ipairs(ADFoldGuard.ROAD_TASKS) do
        if rawget(_G, name) == class then
            return true
        end
    end
    return false
end

-- outil repliable encore déplié (mêmes exceptions que le contrôle du démarrage : presse et ramasseuse, machine pleine
-- que le jeu refuse de replier)
function ADFoldGuard.isToolUnfolded(objects)
    for _, object in pairs(objects) do
        local spec = object.spec_foldable
        if spec ~= nil and spec.foldingParts ~= nil and #spec.foldingParts > 0 and object.spec_baler == nil and object.spec_baleLoader == nil
            and not AutoDrive.isVehicleFolded(object) then
            local ok, full = FarmPilotCall(ADFoldGuard.filledNoFold, object)
            if not (ok and full) then
                return true
            end
        end
    end
    return false
end

-- (hook ADTaskModule, juste avant setUp de la nouvelle tâche) mode Autonome, outil encore déplié : repli demandé, le
-- départ est retenu par ADFoldGuard.update dès l'image suivante. Réglage « Replier les outils » = non : rien.
function ADFoldGuard.beforeRoadTask(vehicle, task)
    local ad = vehicle.ad
    if not ADFoldGuard.isRoadTask(task) or ad.stateModule:getMode() ~= AutoDrive.MODE_AUTONOMOUS
        or AutoDrive.getSetting("FoldImplements", vehicle) ~= true then
        return false
    end
    local objects = AutoDrive.getAllImplements(vehicle, true) or {}
    if not ADFoldGuard.isToolUnfolded(objects) then
        return false
    end
    AutoDrive.resetFoldState(vehicle)
    local seen = {}
    for _, object in pairs(objects) do
        seen[object] = true
    end
    print(string.format("[AD-Repli] %s: depart vers la route avec l'outil deplie : repli d'abord (%s)", ADFoldGuard.nameOf(vehicle),
        ADFoldGuard.describe({parts = seen})))
    return true
end

-- (21/11) tâche de tassage au silo (SiloCompactorTask.lua) : outils dépliés par la tâche
function ADFoldGuard.isSiloTask(task)
    return task ~= nil and task.fpSiloCompact == true
end

-- outil allumé et baissé (au travail), véhicule sur un champ
function ADFoldGuard.isToolWorking(vehicle, objects)
    if ADAutonomousManager == nil or ADAutonomousManager.fieldAt == nil or vehicle.components == nil or vehicle.components[1] == nil then
        return false
    end
    local working = false
    for _, object in pairs(objects) do
        if object.getIsTurnedOn ~= nil and object.getIsLowered ~= nil and object:getIsTurnedOn() and object:getIsLowered() then
            working = true
            break
        end
    end
    if not working then
        return false
    end
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    return ADAutonomousManager.fieldAt(x, z) ~= nil
end

function ADFoldGuard.fieldResumeReason(vehicle, objects)
    local ad = vehicle.ad
    local mode = ad.stateModule ~= nil and ad.stateModule.getCurrentMode ~= nil and ad.stateModule:getCurrentMode() or nil
    if mode ~= nil then
        if mode.fieldWorkStage == "plan" or mode.fieldWorkStage == "work" then
            return "etape travail au champ (" .. mode.fieldWorkStage .. ")"
        end
        if mode.driveToDestinationTask ~= nil and mode.driveToDestinationTask.inField == true then
            return "deja dans le champ de travail"
        end
    end
    local tm = ad.taskModule
    if tm ~= nil then
        if ADFoldGuard.isFieldTask(tm.activeTask) then
            return "tache de travail au champ en cours"
        end
        if ADFoldGuard.isSiloTask(tm.activeTask) then
            return "tassage au silo en cours"
        end
        if tm.tasks ~= nil and tm.tasks.GetItems ~= nil then
            for _, task in ipairs(tm.tasks:GetItems() or {}) do
                if ADFoldGuard.isFieldTask(task) then
                    return "tache de travail au champ en attente"
                end
                if ADFoldGuard.isSiloTask(task) then
                    return "tassage au silo en attente"
                end
            end
        end
    end
    local ok, working = FarmPilotCall(ADFoldGuard.isToolWorking, vehicle, objects)
    if ok and working then
        return "outil au travail sur le champ"
    end
    return nil
end

-- outil (ou machine) allumé : le jeu refuse de le replier ; rend true s'il a fallu éteindre
function ADFoldGuard.turnOffIfOn(vehicle, object)
    local done = false
    for _, v in ipairs({object, vehicle}) do
        if v ~= nil and v.getIsTurnedOn ~= nil and v.setIsTurnedOn ~= nil and v:getIsTurnedOn() then
            v:setIsTurnedOn(false)
            done = true
        end
    end
    return done
end

-- (21/11, 1.1.9.6) le jeu refuse de replier cette machine parce qu'elle est pleine (trémie de moissonneuse pas vide) :
-- rend true et le contenu en litres. Machine allumée ou baissée : false (le garde l'éteint ou la relève d'abord).
function ADFoldGuard.filledNoFold(object)
    local spec = object.spec_foldable
    if spec == nil or object.getIsFoldAllowed == nil then
        return false
    end
    if object.getIsTurnedOn ~= nil and object:getIsTurnedOn() then
        return false
    end
    if object.getIsLowered ~= nil and object:getIsLowered() then
        return false
    end
    local ok, allowed = FarmPilotCall(object.getIsFoldAllowed, object, -(spec.turnOnFoldDirection or 1), false)
    if not ok or allowed ~= false then
        return false
    end
    local liters = 0
    local fu = object.spec_fillUnit
    if fu ~= nil and fu.fillUnits ~= nil then
        for _, unit in ipairs(fu.fillUnits) do
            liters = liters + (unit.fillLevel or 0)
        end
    end
    return liters > 0.5, liters
end

-- ------------------------------------------------------------------------------------------------------------
-- Relance du repli
-- ------------------------------------------------------------------------------------------------------------
function ADFoldGuard.raiseIfLowered(object)
    if object.getAttacherVehicle == nil or object.getIsLowered == nil then
        return false
    end
    local attacher = object:getAttacherVehicle()
    if attacher == nil or attacher.getAttacherJointIndexFromObject == nil or attacher.setJointMoveDown == nil or not object:getIsLowered() then
        return false
    end
    local index = attacher:getAttacherJointIndexFromObject(object)
    if index == nil then
        return false
    end
    attacher:setJointMoveDown(index, false)
    return true
end

-- ordre direct vers la position route (-sens de travail), sans « bascule » ni position intermédiaire
function ADFoldGuard.relaunchFold(vehicle, object, part, guard, now)
    local spec = object.spec_foldable
    local direction = -(spec.turnOnFoldDirection or 1)
    part.tries = part.tries + 1
    part.lastTry = now
    guard.tries = guard.tries + 1
    if vehicle.startMotor ~= nil and vehicle.getIsMotorStarted ~= nil and not vehicle:getIsMotorStarted() then
        vehicle:startMotor()
    end
    local allowed, warning = true, nil
    if object.getIsFoldAllowed ~= nil then
        allowed, warning = object:getIsFoldAllowed(direction, false)
    end
    local action
    if allowed and object.setFoldState ~= nil then
        if spec.foldMoveDirection == direction and not spec.moveToMiddle then
            -- ordre déjà donné mais l'animation est arrêtée : il faut l'arrêter pour le redonner
            object:setFoldState(0, false)
        end
        object:setFoldState(direction, false)
        part.reason = nil
        action = "je relance le repli vers la position route"
    elseif ADFoldGuard.turnOffIfOn(vehicle, object) then
        part.reason = "outil allume, je l'eteins d'abord" .. (warning ~= nil and (" (" .. tostring(warning) .. ")") or "")
        action = part.reason
    elseif ADFoldGuard.raiseIfLowered(object) then
        part.reason = "outil baisse, je le releve d'abord"
        action = part.reason
    else
        part.reason = warning ~= nil and tostring(warning) or "repli refuse par le jeu"
        action = "repli refuse (" .. part.reason .. ")"
    end
    if part.tries <= ADFoldGuard.LOGGED_TRIES then
        print(string.format("[AD-Repli] %s: %s pas replie (%d %%), immobile depuis %.0f s : %s (essai %d)",
            ADFoldGuard.nameOf(vehicle), ADFoldGuard.nameOf(object), ADFoldGuard.foldedPercent(spec),
            (now - (part.lastMove or guard.armedAt)) / 1000, action, part.tries))
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Départ retenu tant que les outils ne sont pas prêts
-- ------------------------------------------------------------------------------------------------------------
-- rend allowTaskUpdate, shouldStopVehicle (inchangés quand rien ne retient le départ)
function ADFoldGuard.update(vehicle, dt, allowTaskUpdate, shouldStopVehicle)
    local ad = vehicle.ad
    if ad == nil or ad.foldStartTime == nil then
        return allowTaskUpdate, shouldStopVehicle
    end
    local now = g_time or 0
    local guard = ad.foldGuard
    -- nouveau départ : AutoDrive.resetFoldState a remis l'heure de repli
    if ad.foldStartTime > 0 and (guard == nil or guard.armedFor ~= ad.foldStartTime) then
        guard = {armedFor = ad.foldStartTime, armedAt = now, parts = {}, active = true, tries = 0}
        ad.foldGuard = guard
    end
    if guard == nil or not guard.active then
        return allowTaskUpdate, shouldStopVehicle
    end

    local foldOn = AutoDrive.getSetting("FoldImplements", vehicle) == true
    local objects = AutoDrive.getAllImplements(vehicle, true) or {}
    -- reprise du travail au champ sur place : coupe dépliée et machine allumée sont normales, pas de repli
    local okR, resume = FarmPilotCall(ADFoldGuard.fieldResumeReason, vehicle, objects)
    if okR and resume ~= nil then
        guard.active = false
        ad.foldStartTime = 0 -- ni attente ni repli d'AutoDrive (AutoDrive:onUpdate, Specialization.lua)
        local seen = {}
        for _, object in pairs(objects) do
            seen[object] = true
        end
        print(string.format("[AD-Repli] %s: reprise du travail au champ sur place (%s) : pas de repli exige, depart (%s)",
            ADFoldGuard.nameOf(vehicle), resume, ADFoldGuard.describe({parts = seen})))
        local alDelay = ad.ALDelayStartTime ~= nil and AutoDrive.ALDelayTimeout ~= nil and ad.ALDelayStartTime + AutoDrive.ALDelayTimeout >= now
        return not alDelay, shouldStopVehicle or alDelay
    end
    local moving = false
    local blocking = {}
    for _, object in pairs(objects) do
        local spec = object.spec_foldable
        if spec ~= nil and spec.foldingParts ~= nil and #spec.foldingParts > 0 then
            local t = spec.foldAnimTime or 0
            local part = guard.parts[object]
            if part == nil then
                part = {refT = t, refTime = now, tries = 0}
                guard.parts[object] = part
            end
            if now - part.refTime >= ADFoldGuard.SAMPLE then
                part.wasMoving = math.abs(t - part.refT) > ADFoldGuard.MOVE_EPS
                part.refT, part.refTime = t, now
            end
            if part.wasMoving or ADFoldGuard.isFoldAnimPlaying(object, spec) then
                part.lastMove = now
                moving = true
                if (spec.foldMoveDirection or 0) ~= 0 and spec.foldMoveDirection ~= spec.turnOnFoldDirection and not spec.moveToMiddle then
                    part.sawFolding = true
                end
            end
            -- presses et ramasseuses : la logique d'AutoDrive (balles à poser d'abord) garde la main
            if not AutoDrive.isVehicleFolded(object) and object.spec_baler == nil and object.spec_baleLoader == nil
                and (foldOn or (part.sawFolding and ADFoldGuard.isBetween(spec))) then
                -- (21/11, 1.1.9.6) pleine, repli refusé par le jeu : départ dépliée, sans attendre
                local okF, full, liters = FarmPilotCall(ADFoldGuard.filledNoFold, object)
                if okF and full then
                    if not part.fullLogged then
                        part.fullLogged = true
                        print(string.format("[AD-Repli] %s: %s pleine (%.0f l), le jeu refuse le repli : depart sans repli",
                            ADFoldGuard.nameOf(vehicle), ADFoldGuard.nameOf(object), liters or 0))
                    end
                else
                    blocking[#blocking + 1] = object
                end
            end
        end
    end
    if ADFoldGround ~= nil then local okG, holdG = FarmPilotCall(ADFoldGround.step, vehicle, objects, dt); moving = moving or (okG and holdG == true) end -- rampe : points collés au sol recalés même de loin (AutoDriveFoldGround.lua)
    guard.pendingWhy = nil
    if now - guard.armedAt < ADFoldGuard.PENDING_MAX then
        if ADFoldGuard.isJointMoving(objects, guard, now) then
            moving = true
            guard.pendingWhy = "attelage en mouvement"
        elseif ADFoldGuard.isGameOrderPending(vehicle) then
            moving = true
            guard.pendingWhy = "ordre du jeu en attente"
        end
    end
    if moving then
        guard.lastMove = now
    end

    for _, object in ipairs(blocking) do
        local part = guard.parts[object]
        if now - math.max(part.lastMove or guard.armedAt, part.lastTry or 0) >= ADFoldGuard.STALL then
            ADFoldGuard.relaunchFold(vehicle, object, part, guard, now)
        end
    end

    local settled = guard.lastMove == nil or now - guard.lastMove >= ADFoldGuard.SETTLE
    if not moving and settled and #blocking == 0 and now - guard.armedAt >= ADFoldGuard.MIN_WAIT then
        guard.active = false
        if guard.holdLogged or guard.tries > 0 then
            print(string.format("[AD-Repli] %s: outils prets apres %.1f s (%s), depart", ADFoldGuard.nameOf(vehicle), (now - guard.armedAt) / 1000, ADFoldGuard.describe(guard)))
        end
        -- (21/11, 1.1.9.6) une machine pleine laissée dépliée : ni les 30 s d'attente ni le repli d'AutoDrive
        -- (AutoDrive:onUpdate, Specialization.lua), comme pour la reprise au champ
        for _, part in pairs(guard.parts) do
            if part.fullLogged then
                ad.foldStartTime = 0
                local alDelay = ad.ALDelayStartTime ~= nil and AutoDrive.ALDelayTimeout ~= nil and ad.ALDelayStartTime + AutoDrive.ALDelayTimeout >= now
                return not alDelay, shouldStopVehicle or alDelay
            end
        end
        return allowTaskUpdate, shouldStopVehicle
    end

    if not guard.holdLogged and now - guard.armedAt >= ADFoldGuard.MIN_WAIT + ADFoldGuard.SETTLE then
        guard.holdLogged = true
        local why = #blocking > 0 and string.format("%d outil(s) pas replie(s)", #blocking) or (moving and (guard.pendingWhy or "outil en mouvement") or "1 s apres le dernier mouvement")
        print(string.format("[AD-Repli] %s: depart retenu (%s ; %s)", ADFoldGuard.nameOf(vehicle), why, ADFoldGuard.describe(guard)))
    end
    if #blocking > 0 and now - guard.armedAt >= ADFoldGuard.WARN_EVERY and (guard.warnedAt == nil or now - guard.warnedAt >= ADFoldGuard.WARN_EVERY) then
        guard.warnedAt = now
        local object = blocking[1]
        local part = guard.parts[object]
        local txt = string.format(g_i18n:getText("AD_foldWait"), g_i18n:getText("AD_Driver_of"), ADFoldGuard.nameOf(vehicle),
            ADFoldGuard.nameOf(object), ADFoldGuard.foldedPercent(object.spec_foldable), part.reason ~= nil and (" : " .. part.reason) or "")
        print("[AD-Repli] " .. txt)
        AutoDriveMessageEvent.sendMessageOrNotification(vehicle, ADMessagesManager.messageTypes.WARN, txt, 10000)
    end

    -- arrêté moteur tournant : pas de coupure du moteur à l'arrêt pendant un repli
    local sdm = ad.specialDrivingModule
    if sdm ~= nil then
        sdm.motorShouldBeStopped = false
        if sdm.stoppedTimer ~= nil and sdm.stoppedTimer.timer ~= nil then
            sdm.stoppedTimer:timer(false)
        end
    end
    return false, true
end
