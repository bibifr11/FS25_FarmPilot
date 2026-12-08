-- ============================================================================================================
-- FarmPilot : AutonomousFieldWork.lua
-- Mode Autonome, travail au champ : FarmPilot travaille le champ lui-même avec son propre plan (17/11/2026).
--
-- Règles :
-- - Outils concernés (FPToolProfile.read, kind) : « sol » (déchaumeur, cultivateur, herse, charrue), « semis »
--   (semoir : milieu d'abord, puis fourrières), « traitement » (pulvé, épandeur d'engrais) et « fumier » (épandeur
--   fumier / lisier) : fourrières d'abord (ordre donné par le profil d'outil au plan) ; « herbe » (faucheuse, faneuse,
--   andaineur), « rouleau » et « broyeur » : fourrières d'abord (AutonomousFieldWorkGrass.lua). La récolte continue
--   comme avant (Courseplay, attente ou ouvrier du jeu).
-- - Cuve vide au champ (semoir, pulvé, épandeur) : point retenu, FarmPilot arrêté, puis le plein du mode Autonome
--   (AutonomousMode.onCpEmpty, enveloppé par AutonomousRefill.lua : sortie, plein comme le mode Chargement, retour),
--   reprise EXACTE au point retenu (afterRefill), voir AutonomousFieldWorkTank.lua.
-- - Source du parcours (réglage « Source du parcours », AutonomousFieldWorkSource.lua) : Courseplay = comme avant ;
--   FarmPilot = toujours notre plan ; Auto (défaut) = notre plan si Courseplay n'est pas là ou n'a aucun parcours de
--   la largeur exacte pour ce champ + cet outil.
-- - Arrivée au champ : plan mémorisé pour ce champ + ces outils (FPPlanStore), sinon calcul ÉTALÉ (FPPlan.newJob,
--   job:step à chaque image, tracteur arrêté, message « Calcul du plan… »), entrée comme l'aperçu fpPlan : contour du
--   champ, entrée du champ, profil d'outil, bordure Strict (jamais sur le champ voisin) ; puis plan rangé
--   (FPPlanStore.put) et tâche de travail (FieldWorkTask). Plusieurs tracteurs : AutonomousFieldWorkTeam.lua (équipe),
--   AutonomousFieldWorkShare.lua (morceaux de part, arrivée en cours, aide en fin de part), AutonomousFieldWorkTraffic.lua
--   (attente sur les fourrières), AutonomousFieldWorkNet.lua (multijoueur : plan calculé sur le serveur seulement).
-- - FarmPilot reste actif pendant tout le travail (plus de passage de main par stopAutoDrive).
-- - Fin : la tâche appelle onFinished -> la suite d'un champ fini par AutoDrive.onCpFinished (champ suivant, sinon
--   outil posé à sa place puis tracteur à la sienne), comme la presse et la remorque à balles.
-- - Bloqué (onBlocked) : message « Obstacle au demi-tour » (ou la raison), la tâche reste sur place et réessaie.
-- - Carburant (onFuelLow) : point retenu, plein (ADFuelRun), retour au champ, reprise AU POINT (afterRefill).
-- - Le point (index du plan) est retenu dans le plan rangé à chaque changement : un véhicule ne perd jamais son point
--   (reprise au rechargement, bouton Marche/Arrêt, plein : AutonomousFieldWorkResume.lua).
-- - HUD : ligne d'état « Plan FarmPilot : ligne n/N » pendant le travail (« les lignes » = les passes du milieu).
-- - Fenêtre « Plan du champ » (roue dentée de la ligne Champ) : Gui/FieldPlanGUI.lua + FieldPlan/FieldPlanWindow.lua ;
--   même clé (FPPlanStore.key) et mêmes réglages de base qu'ici : un plan enregistré par la fenêtre est repris à l'arrivée.
-- - Traces privées « [FP-Plan] » (ADTraces.log), rien dans log.txt.
--
-- Contrat avec la tâche (Tasks/FieldWorkTask*.lua) : FieldWorkTask:new(vehicle, plan, vehicleId, startIndex, opts),
-- opts = { onFinished = fn(vehicle), onBlocked = fn(vehicle, raison), onFuelLow = fn(vehicle), onEmpty = fn(vehicle)
-- (cuve vide, demandé à la tâche), profile, islands, outside(x, z) } ; task:getProgress()
-- -> index ; task:pause() / task:resume() ; task:getState() -> texte. onFinished, onFuelLow et onEmpty terminent le
-- travail : la tâche est alors arrêtée ici (abort) ; onBlocked n'arrête rien.
--
-- Branché par une ligne dans : AutonomousMode.lua (reset ; handleFinishedTask : étapes et arrivée au champ ;
-- departToField : pas de lecture des parcours Courseplay), AutonomousFuel.lua (retour du plein : afterRefill),
-- AutonomousResumeButton.lua (clic droit : point oublié). Chargé par register.lua après les fichiers FieldPlan, avec
-- AutonomousFieldWorkSource.lua, AutonomousFieldWorkTeam.lua, AutonomousFieldWorkResume.lua et AutonomousFieldWorkTank.lua.
-- ============================================================================================================

ADFieldWorkMode = { jobs = {} }

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.STEP_BUDGET_MS = 2         -- temps de calcul du plan par image (petits PC)
ADFieldWorkMode.PLAN_TIMEOUT = 600000      -- ms au plus pour le calcul du plan
ADFieldWorkMode.BLOCKED_MESSAGE_GAP = 10000 -- ms entre deux messages « bloqué » d'un même véhicule

-- horloge en secondes pour le budget du calcul (job:step(ms, clock)) ; nil si le jeu n'en donne pas
function ADFieldWorkMode.clockSec()
    if getTimeSec ~= nil then
        local ok, t = pcall(getTimeSec)
        if ok and type(t) == "number" and t > 0 then
            return t
        end
    end
    return nil
end
ADFieldWorkMode.KINDS = { sol = true, semis = true, traitement = true, fumier = true } -- types d'outil concernés
ADFieldWorkMode.FUEL_EMERGENCY = 0.05      -- part du réservoir : plein de carburant pendant le travail seulement en dessous

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end
local trace = ADFieldWorkMode.trace

function ADFieldWorkMode.nameOf(vehicle)
    local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    return sm ~= nil and sm.getName ~= nil and tostring(sm:getName()) or "?"
end
local nameOf = ADFieldWorkMode.nameOf

local function message(vehicle, kind, key, ...)
    if AutonomousMode ~= nil and AutonomousMode.message ~= nil and ADMessagesManager ~= nil then
        FarmPilotCall(AutonomousMode.message, vehicle, ADMessagesManager.messageTypes[kind], kind == "ERROR" and 15000 or 6000, key, ...)
    end
end
ADFieldWorkMode.message = message

-- tout ce qu'il faut pour conduire avec notre plan ; sinon le comportement d'avant
function ADFieldWorkMode.available()
    -- (étape 8) multijoueur : le plan est calculé et conduit sur le serveur seulement
    if g_server == nil and g_client ~= nil then
        return false
    end
    return FieldWorkTask ~= nil and FieldWorkTask.new ~= nil and FPPlan ~= nil and FPPlan.newJob ~= nil
        and FPToolProfile ~= nil and FPToolProfile.read ~= nil and FPPlanStore ~= nil and FPPlanPreview ~= nil
        and FPPlanPreview.fieldUnder ~= nil
end

-- profil de l'outil attelé s'il est concerné (travail du sol), sinon nil
function ADFieldWorkMode.soilProfile(vehicle)
    local ok, profile = FarmPilotCall(FPToolProfile.read, vehicle)
    if not ok or type(profile) ~= "table" or not ADFieldWorkMode.KINDS[profile.kind] then
        return nil
    end
    return profile
end

-- champ du travail : celui du point de destination près du véhicule (ADAutonomousManager.nearField, comme le choix
-- Courseplay : le marqueur d'entrée est souvent juste hors du contour), sinon le champ sous le véhicule ;
-- (18/11) contour = sol de champ continu autour de ce champ (ADFieldWorkMode.boundaryOf) ;
-- renvoie field, numéro, contour {{x,z}} ou nil, raison
function ADFieldWorkMode.fieldOf(vehicle)
    -- (01/12) vigne sans champ du jeu près du véhicule : le plan se fait sur la vigne (AutonomousFieldWork : vineFieldOf)
    local okV, vf = FarmPilotCall(ADFieldWorkMode.vineFieldOf, vehicle)
    if okV and vf ~= nil then
        local vb = ADFieldWorkMode.boundaryOf(vf)
        if vb ~= nil and #vb >= 3 then
            return vf, vf.fieldId, vb
        end
    end
    local field = nil
    if ADAutonomousManager ~= nil and ADAutonomousManager.nearField ~= nil and FieldPointGenerator ~= nil then
        local ok, f = FarmPilotCall(ADAutonomousManager.nearField, vehicle)
        field = ok and f or nil
    end
    if field == nil then
        return FPPlanPreview.fieldUnder(vehicle)
    end
    local num = ADAutonomousManager.fieldNumber(field)
    local boundary = ADFieldWorkMode.boundaryOf(field) -- (18/11) sol de champ continu, voir FieldPlanGround.lua
    if num == nil or boundary == nil or #boundary < 3 then
        return FPPlanPreview.fieldUnder(vehicle)
    end
    return field, num, boundary
end

-- (01/12, vigne de la parcelle 249 : « pas de champ 249 à 100 m, champ le plus proche », plan calculé sur le champ 117
-- à 70 m) marqueur portant un numéro dont le champ du jeu n'est pas trouvé, véhicule hors de tout champ du jeu et
-- vigne à FPPlanVines.FIELD_RANGE m au plus : champ de remplacement de cette vigne (numéro du marqueur). Sinon nil.
ADFieldWorkMode.vineSeen = {}
function ADFieldWorkMode.vineFieldOf(vehicle)
    if FPPlanVines == nil or FPPlanVines.fieldNear == nil or ADAutonomousManager == nil or ADAutonomousManager.markerFieldNumbers == nil then
        return nil
    end
    local wanted = ADAutonomousManager.markerFieldNumbers(vehicle)
    if wanted == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local okM, mf = FarmPilotCall(ADAutonomousManager.markerField, vehicle, x, z)
    if okM and mf ~= nil then
        return nil
    end
    local under = ADAutonomousManager.fieldAt(x, z)
    -- ce que le jeu donne ici (une fois par numéro) : pour savoir pourquoi le champ du marqueur n'est pas trouvé
    if not ADFieldWorkMode.vineSeen[wanted[1]] then
        ADFieldWorkMode.vineSeen[wanted[1]] = true
        local land, landId = nil, nil
        if g_farmlandManager ~= nil and g_farmlandManager.getFarmlandAtWorldPosition ~= nil then
            local okL, fl = FarmPilotCall(g_farmlandManager.getFarmlandAtWorldPosition, g_farmlandManager, x, z)
            land = okL and fl or nil
            landId = land ~= nil and land.id or nil
        end
        local byId = FPFieldGround ~= nil and FPFieldGround.fieldById ~= nil and FPFieldGround.fieldById(wanted[1]) or nil
        local d = nil
        if byId ~= nil then
            local okD, dd = FarmPilotCall(FPFieldGround.distanceTo, byId, x, z)
            d = okD and dd or nil
        end
        trace("%s : marqueur du champ %s sans champ trouvé en (%.0f, %.0f) : parcelle du jeu %s, champ de cette parcelle %s, champ du jeu sous le véhicule %s, champ du jeu numéro %s %s",
            nameOf(vehicle), tostring(wanted[1]), x, z, tostring(landId or "aucune"),
            tostring(land ~= nil and land.field ~= nil and ADAutonomousManager.fieldNumber(land.field) or "aucun"),
            tostring(under ~= nil and ADAutonomousManager.fieldNumber(under) or "aucun"), tostring(wanted[1]),
            byId == nil and "inconnu du jeu" or (d ~= nil and string.format("à %.0f m", d) or "au sol illisible"))
    end
    if under ~= nil then
        return nil
    end
    return FPPlanVines.fieldNear(x, z, wanted[1])
end

-- (18/11) contour du travail : sol de champ continu autour du champ du jeu (FPFieldGround), sinon contour du jeu ;
-- le même pour le plan, la bordure, le chercheur de chemin et la fenêtre
function ADFieldWorkMode.boundaryOf(field)
    if FPFieldGround ~= nil and FPFieldGround.boundaryOf ~= nil then
        local ok, b = FarmPilotCall(FPFieldGround.boundaryOf, field)
        if ok and type(b) == "table" and #b >= 3 then
            return b
        end
    end
    local ok, pts = FarmPilotCall(FieldPointGenerator.getFieldWorldPoints, FieldPointGenerator, field)
    if not ok or type(pts) ~= "table" or #pts < 3 then
        return nil
    end
    local boundary = {}
    for i, p in ipairs(pts) do
        boundary[i] = { x = p.x, z = p.z }
    end
    return boundary
end

-- (étape 8) morceau de part, voir AutonomousFieldWorkShare.lua ; part, from, to, pv du morceau sid (nil si la part n'existe pas dans le plan)
function ADFieldWorkMode.shareRange(work, plan, sid)
    local r = work ~= nil and work.range ~= nil and work.range[sid] or nil
    local part = r ~= nil and r.part or sid
    local pv = plan ~= nil and plan.perVehicle ~= nil and plan.perVehicle[part] or nil
    if pv == nil or type(pv.waypoints) ~= "table" then
        return nil
    end
    local n = #pv.waypoints
    local from = r ~= nil and tonumber(r.from) or 1
    local to = r ~= nil and tonumber(r.to) or n
    return part, math.max(1, math.floor(from)), math.min(n, math.floor(to)), pv
end

local function frameId()
    if g_updateLoopIndex ~= nil then
        return g_updateLoopIndex
    end
    return g_time or 0
end

-- ------------------------------------------------------------------------------------------------------------
-- Remise à zéro (hook AutonomousMode:reset)
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.reset(mode)
    mode.fieldWorkStage = nil -- « plan » (calcul du plan), « work » (tâche de travail)
    mode.fieldWorkCtx = nil
    mode.fieldWorkTask = nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Arrivée au champ (hook AutonomousMode:handleFinishedTask) : true si notre plan prend la main.
-- opts (reprise) : { index = point imposé, key = clé du plan, vid = part du plan, why = texte du journal }
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.onArrival(mode, opts)
    if not ADFieldWorkMode.available() then
        return false
    end
    mode.fpRoad = nil -- (1/12) calcul pendant la route : fini ou repris ici (placeInPlan)
    if ADFieldWorkMode.waitContour(mode, opts) then
        return true
    end
    local ok, taken = FarmPilotCall(ADFieldWorkMode.arrive, mode, opts or {})
    if not ok then
        trace("ERREUR arrivée au champ : %s", tostring(taken))
        return false
    end
    return taken == true
end

function ADFieldWorkMode.arrive(mode, opts)
    local vehicle = mode.vehicle
    if ADFieldWorkMode.sourceSetting() == ADFieldWorkMode.SOURCE_CP then
        return false -- réglage Courseplay : toujours comme avant
    end
    local profile = ADFieldWorkMode.soilProfile(vehicle)
    if profile == nil then
        return false
    end
    local field, fieldNum, boundary = ADFieldWorkMode.fieldOf(vehicle)
    local uid = ADFieldWorkMode.uidOf(vehicle)
    -- un point déjà retenu sur ce champ (plein, reprise) : notre plan, quel que soit le réglage
    local assigned = field ~= nil and ADFieldWorkMode.findAssigned(tostring(fieldNum), uid, profile) or nil
    if assigned ~= nil and assigned.progress == nil and assigned.teamSize <= 1 then
        assigned = nil -- plan d'un seul véhicule pas commencé : l'équipe est refaite (d'autres tracteurs peuvent venir)
    end
    if field ~= nil and FPPlanStale ~= nil then -- (18/11) plan imposé ou point retenu sur un plan périmé (autre champ, autre contour) : FieldPlanStale.lua
        FPPlanStale.checkOpts(vehicle, opts, fieldNum, boundary, opts.key, opts.vid, opts.index)
        if assigned ~= nil and FPPlanStale.checkOpts(vehicle, opts, fieldNum, boundary, assigned.key, assigned.vid, assigned.progress) then
            assigned = nil
        end
    end
    if opts.key == nil and opts.replaced == nil and (assigned == nil or assigned.progress == nil) then
        local source, why = ADFieldWorkMode.sourceFor(vehicle, profile)
        if source ~= "fp" then
            trace("%s : outil « %s » (%s), parcours Courseplay (%s)", nameOf(vehicle), tostring(profile.label), tostring(profile.kind), tostring(why))
            return false
        end
        trace("%s : outil « %s » (%s), plan FarmPilot (%s)", nameOf(vehicle), tostring(profile.label), tostring(profile.kind), tostring(why))
    end
    if field == nil then
        trace("%s : plan FarmPilot, pas de champ ici (%s) : arrêt et attente", nameOf(vehicle), tostring(fieldNum))
        message(vehicle, "ERROR", "AD_autonomous_noField")
        ADFieldWorkMode.stopAndWait(mode)
        return true
    end
    -- reprendre au début (clic droit sur Marche/Arrêt) : point oublié
    local fromStart = vehicle.ad.fpFromStart ~= nil
    vehicle.ad.fpFromStart = nil
    local ctx = { fieldId = tostring(fieldNum), fieldNum = fieldNum, field = field, profile = profile, uid = uid, why = opts.why, replaced = opts.replaced,
        fromStart = fromStart or nil } -- (19/11) « Reprendre au début » : prioritaire sur le point de départ choisi
    -- la part de ce véhicule : plan imposé (reprise), calcul en cours, plan rangé, ou nouvelle équipe
    local found = ADFieldWorkMode.placeInPlan(vehicle, ctx, field, boundary, opts, assigned)
    if found == "busy" then
        message(vehicle, "ERROR", "AD_fpField_busy", ctx.fieldId)
        ADFieldWorkMode.stopAndWait(mode)
        return true
    end
    if found == nil then
        message(vehicle, "ERROR", "AD_fpField_noPlan", ctx.fieldId)
        ADFieldWorkMode.stopAndWait(mode)
        return true
    end
    if opts.index ~= nil then
        ctx.startIndex = math.max(1, math.floor(tonumber(opts.index) or 1))
    elseif fromStart and ctx.restPick == nil then
        ctx.startIndex = 1
        ADFieldWorkMode.setProgress(ctx, nil)
        trace("%s : reprendre au début : plan « %s », part %s au point 1", nameOf(vehicle), ctx.key, ctx.vid)
    else
        ctx.startIndex = ADFieldWorkMode.getProgress(ctx) or 1
    end
    mode.fieldWorkCtx = ctx
    if ctx.restPick ~= nil and ADFieldWorkMode.startRest ~= nil then
        local pick = ctx.restPick
        ctx.restPick = nil
        ADFieldWorkMode.startRest(mode, ctx, "rows", pick.sid, false) -- (17/11) autre largeur : reste recalculé
    elseif ctx.ready then
        ADFieldWorkMode.startWork(mode)
    else
        ADFieldWorkMode.startPlan(mode)
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (28/11) attente du contour du champ (FPFieldGround.mustWait) : tracteur à l'arrêt, puis arrivée refaite
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.waitContour(mode, opts)
    local vehicle = mode.vehicle
    if mode.fpContourDone then
        mode.fpContourDone = nil
        return false
    end
    if FPFieldGround == nil or FPFieldGround.mustWait == nil or ADFieldWorkMode.sourceSetting() == ADFieldWorkMode.SOURCE_CP
        or ADFieldWorkMode.soilProfile(vehicle) == nil or ADAutonomousManager == nil or ADAutonomousManager.nearField == nil then
        return false
    end
    -- [FP-DEBUT Reprise-vigne-sans-contour 1.5.7.8]
    -- (2/12 21h13, 1.5.7.7, 207 V + prétailleuse relancé dans la vigne 249 : « reprise exacte au point 277 » puis
    -- « attente du contour du champ par le jeu » sur le champ du jeu le plus proche (118), outil replié pendant
    -- l'attente, puis départ par la route qui ne traverse pas la vigne : bloqué). Vigne : plan fait sur les rangs,
    -- jamais sur un contour du jeu : pas d'attente, reprise sur place.
    local okV, vf = FarmPilotCall(ADFieldWorkMode.vineFieldOf, vehicle)
    if okV and vf ~= nil then
        return false
    end
    -- [FP-FIN Reprise-vigne-sans-contour 1.5.7.8]
    local okF, field = FarmPilotCall(ADAutonomousManager.nearField, vehicle)
    if not okF or field == nil then
        return false
    end
    local okW, wait = FarmPilotCall(FPFieldGround.mustWait, field, 0)
    if not okW or not wait then
        return false
    end
    trace("%s : attente du contour du champ par le jeu avant le plan (jeu démarré depuis %.0f s)", nameOf(vehicle), (FPFieldGround.clock or 0) / 1000)
    mode.fpContourOpts = opts or {}
    mode.fieldWorkStage = "contour"
    mode.fieldWorkCtx = { contour = true }
    mode.fieldWorkTask = ADFieldContourTask:new(vehicle, field)
    vehicle.ad.taskModule:addTask(mode.fieldWorkTask)
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (29/11) champ de destination déjà travaillé par un AUTRE outil FarmPilot (broyeur au travail, décompacteur envoyé) :
-- il ne part pas ; il attend là où il est (jamais à l'entrée du champ), revoit toutes les BUSY_RECHECK_MS, et part
-- dès que l'autre a fini ou s'est arrêté. Même genre d'outil : rien ne change (équipe, voir AutonomousFieldWorkShare.lua).
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.BUSY_RECHECK_MS = 15000

-- nom du véhicule qui travaille le champ de destination avec un autre genre d'outil, sinon nil
function ADFieldWorkMode.busyBefore(vehicle)
    if ADFieldWorkMode.sourceSetting() == ADFieldWorkMode.SOURCE_CP or ADAutonomousManager == nil
        or ADAutonomousManager.markerFieldNumbers == nil then
        return nil
    end
    local profile = ADFieldWorkMode.soilProfile(vehicle)
    if profile == nil then
        return nil
    end
    local nums = ADAutonomousManager.markerFieldNumbers(vehicle)
    if nums == nil then
        return nil
    end
    local wanted = {}
    for _, n in ipairs(nums) do
        wanted[tostring(n)] = true
    end
    local list = g_currentMission ~= nil and g_currentMission.vehicleSystem ~= nil and g_currentMission.vehicleSystem.vehicles or {}
    for _, v in pairs(list) do
        local m = v ~= vehicle and v.ad ~= nil and v.ad.stateModule ~= nil and ADFieldWorkMode.autonomousModeOf ~= nil
            and ADFieldWorkMode.autonomousModeOf(v) or nil
        local c = m ~= nil and m.fieldWorkCtx or nil
        if c ~= nil and c.fieldId ~= nil and wanted[c.fieldId] and c.profile ~= nil and c.profile.kind ~= profile.kind
            and v.ad.stateModule:isActive() then
            return nameOf(v), c.fieldId
        end
    end
    return nil
end

-- départ vers le champ (AutonomousMode:departToField) : true si on attend sur place
function ADFieldWorkMode.waitBusyField(mode)
    local okB, by, fieldId = FarmPilotCall(ADFieldWorkMode.busyBefore, mode.vehicle)
    if not okB or by == nil then
        return false
    end
    trace("%s : champ %s travaillé par %s avec un autre outil : attente ici avant de partir (pas à l'entrée du champ)",
        nameOf(mode.vehicle), tostring(fieldId), tostring(by))
    message(mode.vehicle, "INFO", "AD_fpField_busy", fieldId)
    mode.fieldWorkStage = "busy"
    mode.fieldWorkCtx = { busy = true, busyField = fieldId } -- pas de fieldId : ce tracteur ne compte pas comme « au travail » sur ce champ
    mode.fieldWorkTask = ADFieldBusyTask:new(mode.vehicle, fieldId)
    mode.vehicle.ad.taskModule:addTask(mode.fieldWorkTask)
    return true
end

ADFieldBusyTask = ADInheritsFrom(AbstractTask)

function ADFieldBusyTask:new(vehicle, fieldId)
    local o = ADFieldBusyTask:create()
    o.taskType = "ADFieldBusyTask"
    o.vehicle = vehicle
    o.fieldId = fieldId
    o.timer = 0
    o.check = 0
    o.done = false
    return o
end

function ADFieldBusyTask:setUp()
    self.timer, self.check = 0, 0
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

function ADFieldBusyTask:update(dt)
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
    if self.done then
        return
    end
    self.timer = self.timer + (dt or 0)
    self.check = self.check + (dt or 0)
    if self.check < ADFieldWorkMode.BUSY_RECHECK_MS then
        return
    end
    self.check = 0
    local ok, by = FarmPilotCall(ADFieldWorkMode.busyBefore, self.vehicle)
    if not ok or by == nil then
        self.done = true
        trace("%s : champ %s libre après %.0f s d'attente : départ", nameOf(self.vehicle), tostring(self.fieldId), self.timer / 1000)
        self.vehicle.ad.taskModule:setCurrentTaskFinished()
    end
end

function ADFieldBusyTask:getI18nInfo()
    return "$l10n_AD_task_fpField_busyWait;" .. string.format(" (%d s)", math.floor((self.timer or 0) / 1000))
end

-- (01/12) texte du HUD pendant le calcul du plan : avancement en % (job.progress, 0 à 1, donné par le calcul ;
-- jamais 100 % avant la fin) ; calcul qui ne le donne pas : secondes écoulées, comme avant
function ADFieldWorkMode.planInfo(job, timer, task)
    local p = job ~= nil and tonumber(job.progress) or nil
    if p == nil then
        return "$l10n_AD_task_fpField_plan;" .. string.format(" (%d s)", math.floor((timer or 0) / 1000))
    end
    p = math.max(0, math.min(99, math.floor(p * 100)))
    if task ~= nil then
        -- un autre essai du plan repart du début : le % affiché ne recule pas
        p = math.max(p, task.fpPct or 0)
        task.fpPct = p
    end
    return "$l10n_AD_task_fpField_plan;" .. string.format(" (%d %%)", p)
end

ADFieldContourTask = ADInheritsFrom(AbstractTask)

function ADFieldContourTask:new(vehicle, field)
    local o = ADFieldContourTask:create()
    o.taskType = "ADFieldContourTask"
    o.vehicle = vehicle
    o.field = field
    o.timer = 0
    o.done = false
    return o
end

function ADFieldContourTask:setUp()
    self.timer = 0
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

function ADFieldContourTask:update(dt)
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
    if self.done then
        return
    end
    self.timer = self.timer + (dt or 0)
    local ok, wait = FarmPilotCall(FPFieldGround.mustWait, self.field, self.timer)
    if not ok or not wait then
        self.done = true
        trace("%s : contour du champ prêt après %.1f s d'attente", nameOf(self.vehicle), self.timer / 1000)
        self.vehicle.ad.taskModule:setCurrentTaskFinished()
    end
end

function ADFieldContourTask:getI18nInfo()
    return "$l10n_AD_task_fpField_plan;" .. " (0 %)" -- (01/12) contour pas encore prêt : calcul pas commencé
end

-- ------------------------------------------------------------------------------------------------------------
-- Calcul du plan : tâche à l'arrêt, calcul partagé (un seul calcul par clé, quel que soit le nombre de tracteurs)
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.startPlan(mode)
    local vehicle, ctx = mode.vehicle, mode.fieldWorkCtx
    trace("%s : champ %s : calcul du plan « %s » (%d véhicule(s))", nameOf(vehicle), ctx.fieldId, ctx.key, ctx.teamSize or 1)
    message(vehicle, "INFO", "AD_fpField_planning", ctx.fieldId)
    mode.fieldWorkStage = "plan"
    if ADFieldWorkMode.jobs[ctx.key] ~= nil then
        ADFieldWorkMode.jobs[ctx.key].road = nil -- (1/12) calcul commencé pendant la route : repris par ce tracteur arrêté
    end
    mode.fieldWorkTask = ADFieldPlanTask:new(vehicle, ctx.key)
    vehicle.ad.taskModule:addTask(mode.fieldWorkTask)
end

-- un pas du calcul de la clé (une fois par image, même si plusieurs tracteurs attendent) ;
-- renvoie « ok » (plan rangé), « wait », ou une raison d'échec
function ADFieldWorkMode.stepJob(key)
    if FPPlanStore.get(key) ~= nil and ADFieldWorkMode.jobs[key] == nil then
        return "ok"
    end
    local entry = ADFieldWorkMode.jobs[key]
    if entry == nil then
        return "perdu"
    end
    local now = frameId()
    if entry.steppedAt == now then
        return "wait"
    end
    entry.steppedAt = now
    entry.steppedTime = g_time or 0 -- (03/12) calcul abandonné (tracteur arrêté) : voir placeInPlan, étape 4
    entry.frames = entry.frames + 1
    local ok, done
    local clock = ADFieldWorkMode.clockSec()
    if clock ~= nil then
        ok, done = FarmPilotCall(entry.job.step, entry.job, ADFieldWorkMode.STEP_BUDGET_MS, ADFieldWorkMode.clockSec)
    else
        ok, done = FarmPilotCall(entry.job.step, entry.job, FPPlan.DEFAULT_BUDGET) -- sans horloge : budget en opérations
    end
    if not ok then
        ADFieldWorkMode.jobs[key] = nil
        trace("plan « %s » : calcul interrompu : %s", key, tostring(done))
        return "erreur"
    end
    if not done then
        return "wait"
    end
    ADFieldWorkMode.jobs[key] = nil
    local okR, plan, why = FarmPilotCall(entry.job.result, entry.job)
    if not okR or plan == nil then
        trace("plan « %s » : pas de plan (%s)", key, tostring(okR and why or plan))
        return "aucun plan"
    end
    FPPlanStore.put(key, plan, entry.settings)
    local cov = plan.coverage or {}
    trace("plan « %s » prêt en %d images : angle %s, couverture %.0f / %.0f m² (manque %.0f, double %.0f), empreinte %s",
        key, entry.frames, tostring(plan.angle), cov.worked or 0, cov.field or 0, cov.missed or 0, cov.overlap or 0, tostring(plan.hash))
    for _, w in ipairs(plan.warnings or {}) do
        trace("plan « %s » : avertissement : %s", key, tostring(w))
    end
    return "ok"
end

ADFieldPlanTask = ADInheritsFrom(AbstractTask)

function ADFieldPlanTask:new(vehicle, key)
    local o = ADFieldPlanTask:create()
    o.taskType = "ADFieldPlanTask"
    o.vehicle = vehicle
    o.key = key
    o.result = nil
    o.timer = 0
    return o
end

function ADFieldPlanTask:setUp()
    self.timer = 0
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

function ADFieldPlanTask:update(dt)
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
    if self.result ~= nil then
        return
    end
    self.timer = self.timer + (dt or 0)
    local r = ADFieldWorkMode.stepJob(self.key)
    if r == "wait" and self.timer >= ADFieldWorkMode.PLAN_TIMEOUT then
        r = "trop long"
    end
    if r ~= "wait" then
        self.result = r
        self.vehicle.ad.taskModule:setCurrentTaskFinished()
    end
end

function ADFieldPlanTask:getI18nInfo()
    local entry = ADFieldWorkMode.jobs[self.key]
    return ADFieldWorkMode.planInfo(entry ~= nil and entry.job or nil, self.timer, self)
end

-- ------------------------------------------------------------------------------------------------------------
-- Travail : la tâche FieldWorkTask sur la part de ce véhicule
-- ------------------------------------------------------------------------------------------------------------
-- lignes de la part (pour le HUD) : ordinal[i] = numéro de la ligne en cours au point i (1..N), N = nombre de lignes
-- (étape 8) seulement les points from..to du morceau
local function rowTable(waypoints, from, to)
    local ordinal, seen, n = {}, {}, 0
    from, to = from or 1, to or #waypoints
    for i = from, to do
        local w = waypoints[i]
        local r = w.row
        if r ~= nil and w.kind == "row" and not seen[r] then
            seen[r] = true
            n = n + 1
        end
        ordinal[i] = math.max(n, 1)
    end
    return ordinal, n
end

-- (étape 8) plan vu par la tâche quand le morceau n'est pas la part entière : points 1..to de la part, sous le nom du
-- morceau (mêmes indices que la part : le point retenu reste le même) ; le reste du plan inchangé
local function shareView(plan, sid, pv, to)
    local wps = {}
    for i = 1, to do
        wps[i] = pv.waypoints[i]
    end
    local copy = {}
    for k, v in pairs(pv) do
        copy[k] = v
    end
    copy.waypoints = wps
    return setmetatable({ perVehicle = { [sid] = copy } }, { __index = plan })
end

function ADFieldWorkMode.startWork(mode)
    local vehicle, ctx = mode.vehicle, mode.fieldWorkCtx
    local plan, settings = FPPlanStore.get(ctx.key)
    if FPPlanShown ~= nil then FarmPilotCall(FPPlanShown.onWorkStart, ctx, plan, settings) end -- (17/11) aperçu au sol = plan conduit : FieldPlanShown.lua
    local part, from, to, pv = ADFieldWorkMode.shareRange(settings ~= nil and settings.fpWork or nil, plan, ctx.vid)
    if pv == nil or #pv.waypoints == 0 then
        trace("%s : plan « %s » sans part « %s » : arrêt et attente", nameOf(vehicle), tostring(ctx.key), tostring(ctx.vid))
        message(vehicle, "ERROR", "AD_fpField_noPlan", ctx.fieldId)
        ADFieldWorkMode.stopAndWait(mode)
        return
    end
    ctx.mode = mode
    if ADFieldWorkMode.applyStraw ~= nil then FarmPilotCall(ADFieldWorkMode.applyStraw, vehicle, ctx.key) end -- (26/11) ligne « Paille » : broyeur ou andain, voir AutonomousFieldWorkStraw.lua
    ctx.part, ctx.from, ctx.to = part, from, to
    ctx.total = to
    ctx.rowOrdinal, ctx.rowCount = rowTable(pv.waypoints, from, to)
    if ctx.replaced ~= nil and FPPlanStale ~= nil then FarmPilotCall(FPPlanStale.applyStart, ctx, pv) end -- (18/11) après un plan périmé : passes déjà faites sautées
    local index = math.max(from, math.floor(ctx.startIndex or 1))
    if ADFieldWorkMode.startPointIndex ~= nil then index = ADFieldWorkMode.startPointIndex(mode, ctx, pv, index, from, to) end -- (19/11) « Point de départ » de la fenêtre, voir AutonomousFieldWorkStartPoint.lua
    if ADFieldWorkMode.headFirstIndex ~= nil then index = ADFieldWorkMode.headFirstIndex(ctx, pv, index, from, to) to = ctx.total end -- (19/11) fourrières d'abord : jamais une ligne avant elles, voir AutonomousFieldWorkHeadFirst.lua
    if ADFieldWorkMode.straightStartIndex ~= nil then index = ADFieldWorkMode.straightStartIndex(mode, ctx, pv, index, from, to) end -- (20/11, 24/11 tous les outils) départ tout droit, jamais de demi-tour, voir AutonomousFieldWorkStartPoint.lua
    if index > ctx.total then
        trace("%s : plan « %s », part %s déjà finie (point %d / %d)", nameOf(vehicle), ctx.key, ctx.vid, index, ctx.total)
        ADFieldWorkMode.setProgress(ctx, nil)
        ADFieldWorkMode.setDone(ctx)
        if not (ADFieldWorkMode.helpAfter ~= nil and ADFieldWorkMode.helpAfter(mode, ctx)) then
            ADFieldWorkMode.finishField(mode)
        end
        return
    end
    ctx.index = index
    ADFieldWorkMode.setProgress(ctx, index)
    -- part restante, vitesse (SprayerManager), voir AutonomousFieldWorkTank.lua
    vehicle.ad.fpFieldWork = { key = ctx.key, vid = ctx.vid, part = part, from = from, to = to }
    local taskPlan = plan
    if part ~= ctx.vid or from ~= 1 or to ~= #pv.waypoints then
        taskPlan = shareView(plan, ctx.vid, pv, to)
    end
    local opts = {
        onFinished = function(v) ADFieldWorkMode.onFinished(mode, ctx) end,
        onBlocked = function(v, why) ADFieldWorkMode.onBlocked(mode, ctx, why) end,
        onFuelLow = function(v) ADFieldWorkMode.onFuelLow(mode, ctx) end,
        onEmpty = function(v) ADFieldWorkMode.onEmpty(mode, ctx) end, -- cuve vide (demandé à la tâche ; sinon surveillé ici)
        onShiftSkip = function(v, a, b) if ADFieldWorkMode.noteShiftSkip ~= nil then ADFieldWorkMode.noteShiftSkip(ctx, a, b) end end, -- (24/11) début de ligne décalé : bout fait à la fin, voir AutonomousFieldWorkHeadFirst.lua
        onVineLeft = function(v, a, b) if ADFieldWorkMode.noteVineLeft ~= nil then ADFieldWorkMode.noteVineLeft(ctx, a, b) end end, -- (02/12) vendangeuse : reste d'un rang fait à la fin, voir AutonomousFieldWorkHarvest.lua
        vineStraddle = plan.vineStraddle == true or nil, -- (02/12) vendangeuse : lignes sur les rangs (FieldPlanVines.straddle)
        -- facultatifs de la tâche : profil de l'outil, îlots du plan, bordure praticable Strict (comme l'entrée du plan)
        profile = ctx.profile,
        -- (21/11) premier départ de la part (aucune progression notée) : nettoyage de la zone de départ avant les
        -- fourrières, moissonneuse seulement (FieldWorkTaskStartClear.lua)
        -- (21/11, 1.2.0.1) et seulement si le départ est vraiment au début de la part : plus de nettoyage en plein
        -- champ quand « Point le plus proche » fait partir plus loin (Lexion champ 56, point 722, après un recalcul)
        startClear = (ctx.startIndex or 1) <= 1 and index <= from,
        islands = type(plan.islands) == "table" and plan.islands or {},
        -- (01/12, vigne 249 : chemin de reprise et ligne d'approche en biais à travers un rang) rangs interdits à la conduite
        vineRows = (function()
            if FPPlanVines == nil or FPPlanVines.rowTestFor == nil then
                return nil
            end
            local okR, test = FarmPilotCall(FPPlanVines.rowTestFor, plan)
            return okR and type(test) == "function" and test or nil
        end)(),
        outside = ctx.field ~= nil and FPPlanPreview.makeOutside ~= nil and FPPlanPreview.makeOutside(ctx.field, nil, vehicle) or nil -- (28/11) Strict : aucune bordure
    }
    -- (03/12) tracteur articulé : pas encore compatible vigne (demi-tours trop larges au bout des rangs)
    local aa = vehicle.spec_articulatedAxis
    if opts.vineRows ~= nil and aa ~= nil and aa.componentJoint ~= nil then
        trace("vigne : tracteur articulé, pas encore compatible vigne : arrêt et attente")
        message(vehicle, "ERROR", "AD_fpField_vineArticulated", ctx.fieldId)
        ADFieldWorkMode.stopAndWait(mode)
        return
    end
    local ok, task = FarmPilotCall(FieldWorkTask.new, FieldWorkTask, vehicle, taskPlan, ctx.vid, index, opts)
    if not ok or task == nil then
        trace("ERREUR tâche de travail : %s", tostring(task))
        message(vehicle, "ERROR", "AD_fpField_noPlan", ctx.fieldId)
        ADFieldWorkMode.stopAndWait(mode)
        return
    end
    ADFieldWorkMode.wrapTask(task, ctx)
    ctx.task = task
    mode.fieldWorkStage = "work"
    mode.fieldWorkTask = task
    trace("%s : champ %s, plan « %s », part %s (%d/%d véhicule(s)) : départ au point %d / %d, ligne %d / %d%s", nameOf(vehicle),
        ctx.fieldId, ctx.key, ctx.vid, ctx.slot or 1, ctx.teamSize or 1, index, ctx.total, ctx.rowOrdinal[index] or 1, ctx.rowCount,
        ctx.why ~= nil and (" (" .. tostring(ctx.why) .. ")") or "")
    message(vehicle, "INFO", "AD_fpField_start", ctx.fieldId, tostring(ctx.rowOrdinal[index] or 1), tostring(ctx.rowCount))
    vehicle.ad.taskModule:addTask(task)
    if ADFieldWorkMode.netChanged ~= nil then
        ADFieldWorkMode.netChanged(ctx.key)
    end
end

-- point retenu à chaque changement, ligne d'état du HUD
function ADFieldWorkMode.wrapTask(task, ctx)
    local baseSetUp = task.setUp
    task.setUp = function(t, ...)
        t.fpSetUp = true -- (étape 8) tâche commencée : voir handleStage
        if baseSetUp ~= nil then
            return baseSetUp(t, ...)
        end
        return nil
    end
    local baseUpdate = task.update
    task.update = function(t, dt)
        if ADFieldWorkMode.traffic ~= nil then ADFieldWorkMode.traffic(ctx, t, dt) end -- (étape 8) attente sur les fourrières
        baseUpdate(t, dt)
        ADFieldWorkMode.noteProgress(ctx, t)
        if ADFieldWorkMode.checkShareEnd ~= nil and ADFieldWorkMode.checkShareEnd(ctx, t) then return end -- (étape 8) morceau raccourci
        if ADFieldWorkMode.watchTank ~= nil then ADFieldWorkMode.watchTank(ctx, t, dt) end
        if ADFieldWorkMode.netTick ~= nil then ADFieldWorkMode.netTick(ctx.key) end -- (étape 8) progression aux clients
    end
    local baseInfo = task.getI18nInfo
    task.getI18nInfo = function(t)
        local info = ""
        if baseInfo ~= nil then
            local ok, s = FarmPilotCall(baseInfo, t)
            info = ok and type(s) == "string" and s or ""
        end
        return ADFieldWorkMode.statusText(ctx) .. (info ~= "" and (" - " .. info) or "")
    end
end

function ADFieldWorkMode.noteProgress(ctx, task)
    if ctx.ended or task.getProgress == nil then
        return
    end
    local ok, index = FarmPilotCall(task.getProgress, task)
    index = ok and tonumber(index) or nil
    if index ~= nil and index ~= ctx.index then
        ctx.index = math.floor(index)
        ADFieldWorkMode.setProgress(ctx, ctx.index)
    end
end

-- « Plan FarmPilot : ligne n/N »
function ADFieldWorkMode.statusText(ctx)
    local n = ctx.rowOrdinal ~= nil and ctx.rowOrdinal[math.max(ctx.from or 1, math.min(ctx.index or 1, ctx.total or 1))] or 1
    return "$l10n_AD_task_fpField_line;" .. string.format(" %d/%d", n or 1, ctx.rowCount or 0)
end

-- pour une fenêtre ou un essai : plan, réglages et ligne en cours du véhicule (nil s'il ne travaille pas)
function ADFieldWorkMode.planOf(vehicle)
    local mode = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.modes ~= nil and AutoDrive.MODE_AUTONOMOUS ~= nil
        and vehicle.ad.modes[AutoDrive.MODE_AUTONOMOUS] or nil
    local ctx = mode ~= nil and mode.fieldWorkCtx or nil
    if ctx == nil then
        return nil
    end
    local plan, settings = FPPlanStore.get(ctx.key)
    return { key = ctx.key, vid = ctx.vid, plan = plan, settings = settings, index = ctx.index, total = ctx.total,
        row = ctx.rowOrdinal ~= nil and ctx.rowOrdinal[ctx.index or 1] or nil, rows = ctx.rowCount, stage = mode.fieldWorkStage }
end

-- ------------------------------------------------------------------------------------------------------------
-- Signaux de la tâche
-- ------------------------------------------------------------------------------------------------------------
-- la tâche est arrêtée ici (elle peut aussi se terminer elle-même ensuite : rien de plus ne se passe)
function ADFieldWorkMode.endTask(mode, ctx)
    ctx.ended = true
    mode.fieldWorkStage = nil
    mode.fieldWorkTask = nil
    mode.fieldWorkCtx = nil
    mode.vehicle.ad.taskModule:abortAllTasks()
end

function ADFieldWorkMode.onFinished(mode, ctx)
    if ctx.ended or mode.fieldWorkCtx ~= ctx then
        return
    end
    ADFieldWorkMode.setProgress(ctx, nil)
    ADFieldWorkMode.setDone(ctx)
    mode.vehicle.ad.fpFieldWork = nil
    ADFieldWorkMode.endTask(mode, ctx)
    if ADFieldWorkMode.netChanged ~= nil then
        ADFieldWorkMode.netChanged(ctx.key)
    end
    -- (étape 8) aide sur ce qui reste aux autres (part arrêtée, ou fin de la part la plus en retard)
    if ADFieldWorkMode.helpAfter ~= nil then
        local okH, helped = FarmPilotCall(ADFieldWorkMode.helpAfter, mode, ctx)
        if okH and helped then
            return
        end
    end
    trace("%s : champ %s, plan « %s », part %s finie : la suite (champ suivant, sinon outil à sa place puis garage)",
        nameOf(mode.vehicle), ctx.fieldId, ctx.key, ctx.vid)
    message(mode.vehicle, "INFO", "AD_fpField_done", ctx.fieldId)
    ADFieldWorkMode.finishField(mode)
end

function ADFieldWorkMode.onBlocked(mode, ctx, why)
    if ctx.ended or mode.fieldWorkCtx ~= ctx then
        return
    end
    local now = g_time or 0
    local turn = type(why) == "string" and (string.find(string.lower(why), "turn", 1, true) ~= nil or string.find(string.lower(why), "demi", 1, true) ~= nil)
    if ctx.blockedAt ~= nil and now >= ctx.blockedAt and now - ctx.blockedAt < ADFieldWorkMode.BLOCKED_MESSAGE_GAP and ctx.blockedWhy == why then
        return
    end
    ctx.blockedAt = now
    ctx.blockedWhy = why
    trace("%s : champ %s, point %s : bloqué (%s), il reste sur place et réessaie", nameOf(mode.vehicle), ctx.fieldId, tostring(ctx.index), tostring(why))
-- [FP-DEBUT Epinard-benne 1.4.3.7]
    -- (29/11) raison aussi dans le journal du mode Autonome (traces_farmpilot.xml pas toujours écrit)
    if ADAutonomousManager ~= nil and ADAutonomousManager.log ~= nil then
        ADAutonomousManager.log("%s : champ %s, point %s : bloqué (%s), reste sur place et réessaie", nameOf(mode.vehicle), tostring(ctx.fieldId),
            tostring(ctx.index), tostring(why))
    end
-- [FP-FIN Epinard-benne 1.4.3.7]
    if turn then
        message(mode.vehicle, "ERROR", "AD_fpField_turnObstacle")
    else
        message(mode.vehicle, "ERROR", "AD_fpField_blocked", tostring(why or "?"))
    end
end

function ADFieldWorkMode.onFuelLow(mode, ctx)
    if ctx.ended or mode.fieldWorkCtx ~= ctx then
        return
    end
    local vehicle = mode.vehicle
    if ctx.task ~= nil then
        ADFieldWorkMode.noteProgress(ctx, ctx.task)
    end
    local level = ADFuelRun ~= nil and ADFuelRun.fuelLevel ~= nil and ADFuelRun.fuelLevel(vehicle) or nil
    -- (17/11) seuil : réglage du tracteur « Plein pendant le travail sous » (Jamais / 5 / 10 / 15 / 20 %, 5 % par défaut)
    local low = ADFieldWorkMode.FUEL_EMERGENCY
    if ADFuelRun ~= nil and ADFuelRun.workThreshold ~= nil then
        local okW, w = FarmPilotCall(ADFuelRun.workThreshold, vehicle)
        if okW then
            low = w
        end
    end
    if level ~= nil and (low == nil or level >= low) then
        -- jamais de plein pendant le travail, sauf sous le seuil : plein à la fin du champ (ADFuelRun.beforeNextField)
        if not ctx.fuelIgnored then
            ctx.fuelIgnored = true
            trace("%s : carburant à %d %% signalé bas : pas de plein pendant le travail (%s)", nameOf(vehicle),
                math.floor(level * 100 + 0.5), low ~= nil and string.format("seulement sous %d %%", math.floor(low * 100 + 0.5)) or "réglage du tracteur : Jamais")
        end
        return
    end
    trace("%s : champ %s : carburant bas (%s) au point %s : plein, puis reprise à ce point", nameOf(vehicle), ctx.fieldId,
        level ~= nil and string.format("%d %%", math.floor(level * 100 + 0.5)) or "?", tostring(ctx.index))
    ADFieldWorkMode.endTask(mode, ctx)
    local started = false
    if ADFuelRun ~= nil then
        local ok, r
        if vehicle.ad.stateModule:isActive() then
            ok, r = FarmPilotCall(ADFuelRun.start, vehicle, "back", string.format("plan FarmPilot, carburant bas au point %s", tostring(ctx.index)))
        else
            ok, r = FarmPilotCall(ADFuelRun.onCpFuelEmpty, vehicle)
        end
        started = ok and r == true
    end
    if not started then
        ADFieldWorkMode.stopAndWait(mode)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Étapes (hook AutonomousMode:handleFinishedTask), fin
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.handleStage(mode)
    local vehicle = mode.vehicle
    local stage, task, ctx = mode.fieldWorkStage, mode.fieldWorkTask, mode.fieldWorkCtx
    mode.fieldWorkTask = nil
    if vehicle.ad.isStoppingWithError or ctx == nil then
        ADFieldWorkMode.stopAndWait(mode)
        return
    end
    if stage == "busy" then
        ADFieldWorkMode.reset(mode) -- (29/11) champ libéré : départ normal vers le champ
        mode:departToField()
        return
    end
    if stage == "contour" then
        local opts = mode.fpContourOpts or {}
        mode.fpContourOpts = nil
        ADFieldWorkMode.reset(mode)
        mode.fpContourDone = true
        if not ADFieldWorkMode.onArrival(mode, opts) then
            mode.fpContourDone = nil
            ADFieldWorkMode.stopAndWait(mode)
        end
        return
    end
    if stage == "rest" and ADFieldWorkMode.finishRest ~= nil then
        ADFieldWorkMode.finishRest(mode, task) -- (17/11) reste recalculé pour une autre largeur
        return
    end
    if stage == "plan" then
        local r = task ~= nil and task.result or "?"
        if r ~= "ok" then
            trace("%s : champ %s : plan « %s » impossible (%s) : arrêt et attente", nameOf(vehicle), ctx.fieldId, ctx.key, tostring(r))
            message(vehicle, "ERROR", "AD_fpField_noPlan", ctx.fieldId)
            ADFieldWorkMode.stopAndWait(mode)
            return
        end
        ADFieldWorkMode.startWork(mode)
    elseif stage == "work" then
        -- (étape 8) fin de l'ancienne tâche alors que la suivante (aide) attend de commencer : rien à faire
        if task ~= nil and not task.fpSetUp and ctx.task == task then
            mode.fieldWorkTask = task
            return
        end
        -- tâche terminée sans signal : fin si elle le dit, sinon arrêt (le point reste retenu)
        local okS, state = FarmPilotCall(task ~= nil and task.getState or function() return "?" end, task)
        state = okS and tostring(state) or "?"
        if state == "finished" or state == "done" then
            ADFieldWorkMode.onFinished(mode, ctx)
            return
        end
        trace("%s : tâche de travail arrêtée (%s) au point %s : arrêt et attente, le point reste retenu", nameOf(vehicle), state, tostring(ctx.index))
        ADFieldWorkMode.stopAndWait(mode)
    else
        ADFieldWorkMode.stopAndWait(mode)
    end
end

function ADFieldWorkMode.stopAndWait(mode)
    local vehicle = mode.vehicle
    ADFieldWorkMode.reset(mode)
    mode.driveToDestinationTask = nil
    vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
end

-- champ fini : FarmPilot arrêté, puis à l'image suivante AutoDrive.onCpFinished (AutonomousBales.lua : afterStop)
function ADFieldWorkMode.finishField(mode)
    local vehicle = mode.vehicle
    ADFieldWorkMode.reset(mode)
    mode.driveToDestinationTask = nil
    if ADBaleCollect ~= nil and ADBaleCollect.finishField ~= nil then
        ADBaleCollect.finishField(mode)
        return
    end
    vehicle.ad.fpBaleContinue = true
    vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(vehicle, ADTaskModule.DONT_PROPAGATE))
end
