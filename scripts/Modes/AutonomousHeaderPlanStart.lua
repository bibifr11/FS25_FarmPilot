-- ============================================================================================================
-- FarmPilot : AutonomousHeaderPlanStart.lua
-- Mode Autonome, moissonneuse équipée seule : la place de la remorque porte-barre hors de la route n'est validée
-- que si le trajet de la moissonneuse barre montée, de sa place devant la barre jusqu'au départ prévu du plan, est
-- trouvé AVANT que la remorque soit posée.
--
-- Règle (27/11, essai 1.3.3.9 champ 80 : barre attelée, puis entrée tout droit dans l'axe de la remorque à 59 m du
-- départ du plan, virage de 109° impossible, « plan bloqué (aucun chemin vers le point de départ) ») :
-- « on peut chercher plus loin, mais alors il faut calculer préalablement le chemin d'accès pour démarrer comme
-- c'est prévu ».
-- - Départ prévu du plan (planStartPose) : plan rangé du champ pour la moissonneuse et cette barre (FPPlanStore,
--   clé « champ|barre+moissonneuse »), point où le travail reprend (avancement rangé, sinon point 1), cap vers le
--   point suivant. Pas de plan rangé : pas de contrôle, la place est validée comme avant (journal).
-- - Places hors de la route : essayées dans l'ordre (ADHeaderYardAccessTask), tracteur arrêté, calcul étalé sur
--   les images (ADHeaderFlow.accessCheck, Modes/AutonomousHeaderAccess.lua) ; la première qui a un trajet complet
--   est gardée, son trajet rangé dans job.accessPath (roulé après l'attelage). Aucune : repli habituel (moveOn).
-- - Journal par place : « trajet jusqu'au départ du plan : OK (… m) » ou « refusé : raison ».
-- - Réglage ACCESS = false : comme avant.
--
-- Branché par : Modes/AutonomousHeaderYard.lua (startYard ; tractorStage : étape « yardcheck »). Chargé par
-- register.lua après AutonomousHeaderYard.lua.
-- ============================================================================================================

ADHeaderFlow.ACCESS = true            -- trajet jusqu'au départ du plan contrôlé avant de poser la remorque
ADHeaderFlow.ACCESS_BUDGET = 80       -- pas de recherche par image (petits PC : ~10 ms)
ADHeaderFlow.ACCESS_TIMEOUT = 90000   -- ms au plus pour toutes les places
ADHeaderFlow.ACCESS_KEEP = 3          -- places avec trajet gardées au plus (le tracteur peut ne pas atteindre la 1re)
ADHeaderFlow.ACCESS_NEXT_MIN = 2      -- m au moins entre le point de départ et le point qui donne le cap

local function log(fmt, ...)
    ADHeaderFlow.log(fmt, ...)
end

local function nameOf(v)
    return ADHeaderFlow.vehicleName(v)
end

-- « dossier/fichier.xml » en minuscules : nom du fichier seul
local function baseName(o)
    local f = o ~= nil and o.configFileName or nil
    if type(f) ~= "string" then
        return nil
    end
    return string.lower(f:match("([^/\\]+)$") or f)
end

-- départ prévu du plan : { x, z, dirX, dirZ, index, key } ; nil, raison
function ADHeaderFlow.planStartPose(job)
    if FPPlanStore == nil or FPPlanStore.get == nil or job == nil or job.combine == nil or job.header == nil then
        return nil, "plans indisponibles"
    end
    local ok, list = FarmPilotCall(ADAutonomousManager.markerFieldNumbers, job.combine)
    local fieldNum = ok and type(list) == "table" and list[1] or nil
    if fieldNum == nil then
        return nil, "champ inconnu"
    end
    local hName, cName = baseName(job.header), baseName(job.combine)
    if hName == nil or cName == nil then
        return nil, "barre ou moissonneuse inconnue"
    end
    FPPlanStore.get("") -- lit le fichier des plans une fois
    local prefix = tostring(fieldNum) .. "|"
    local found = nil
    for key, e in pairs(FPPlanStore.entries or {}) do
        local low = string.lower(tostring(key))
        if low:sub(1, #prefix) == prefix and low:find(hName, 1, true) ~= nil and low:find(cName, 1, true) ~= nil
            and type(e) == "table" and type(e.plan) == "table" then
            if found == nil or tostring(key) < tostring(found.key) then
                found = e
            end
        end
    end
    if found == nil then
        return nil, string.format("pas de plan rangé pour le champ %s avec cette barre", tostring(fieldNum))
    end
    local vid, pv = nil, nil
    for id, v in pairs(found.plan.perVehicle or {}) do
        if type(v) == "table" and type(v.waypoints) == "table" and #v.waypoints >= 2 and (vid == nil or tostring(id) < vid) then
            vid, pv = tostring(id), v
        end
    end
    if pv == nil then
        return nil, "plan rangé vide"
    end
    local work = found.settings ~= nil and found.settings.fpWork or nil
    if work ~= nil and work.done ~= nil and work.done[vid] then
        return nil, "plan rangé déjà fini (refait à l'arrivée)"
    end
    local index = work ~= nil and work.progress ~= nil and tonumber(work.progress[vid]) or 1
    index = math.max(1, math.min(#pv.waypoints - 1, math.floor(index)))
    local w = pv.waypoints[index]
    for j = index + 1, #pv.waypoints do
        local n = pv.waypoints[j]
        local d = MathUtil.vector2Length(n.x - w.x, n.z - w.z)
        if d >= ADHeaderFlow.ACCESS_NEXT_MIN then
            return { x = w.x, z = w.z, dirX = (n.x - w.x) / d, dirZ = (n.z - w.z) / d, index = index, key = found.key }
        end
    end
    return nil, "plan rangé sans direction au départ"
end

-- ------------------------------------------------------------------------------------------------------------
-- Tâche du tracteur : places essayées une par une, tracteur arrêté
-- ------------------------------------------------------------------------------------------------------------
ADHeaderYardAccessTask = ADInheritsFrom(AbstractTask)

function ADHeaderYardAccessTask:new(vehicle, job, spots, start, model)
    local o = ADHeaderYardAccessTask:create()
    o.vehicle = vehicle
    o.job = job
    o.spots = spots
    o.start = start
    o.model = model
    o.index = 0
    o.check = nil
    o.timer = 0
    o.passed = nil
    o.result = nil
    return o
end

function ADHeaderYardAccessTask:setUp()
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

function ADHeaderYardAccessTask:hold(dt)
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
end

function ADHeaderYardAccessTask:spotName(s)
    return string.format("(%.0f, %.0f) cap %.0f°", s.x, s.z, math.deg(math.atan2(s.dirX, s.dirZ)))
end

function ADHeaderYardAccessTask:update(dt)
    self:hold(dt)
    self.timer = self.timer + dt
    local name = nameOf(self.vehicle)
    if self.timer > ADHeaderFlow.ACCESS_TIMEOUT then
        log("%s : trajet jusqu'au départ du plan : calcul trop long (%.0f s), place suivante abandonnée", name, self.timer / 1000)
        self:finish(self.passed ~= nil and "ok" or "timeout")
        return
    end
    if self.check == nil then
        self.index = self.index + 1
        local s = self.spots[self.index]
        if s == nil or (self.passed ~= nil and #self.passed >= ADHeaderFlow.ACCESS_KEEP) then
            self:finish(self.passed ~= nil and "ok" or "none")
            return
        end
        local pose = ADHeaderFlow.predictPose(self.model, s.x, s.z, s.dirX, s.dirZ)
        local ok, chk, why = FarmPilotCall(ADHeaderFlow.accessCheck, self.job, pose, self.start)
        if not ok or chk == nil then
            log("%s : place %s : trajet jusqu'au départ du plan refusé : %s", name, self:spotName(s), tostring(ok and why or chk))
            return
        end
        self.check = chk
        return
    end
    local ok, done, good, res = FarmPilotCall(self.check.step, self.check, ADHeaderFlow.ACCESS_BUDGET)
    if not ok then
        log("ERREUR trajet jusqu'au départ du plan : %s", tostring(done))
        self.check = nil
        return
    end
    if not done then
        return
    end
    self.check = nil
    local s = self.spots[self.index]
    if good then
        log("%s : place %s : trajet jusqu'au départ du plan (point %d) OK (%.0f m%s)", name, self:spotName(s), self.start.index or 1,
            tonumber(type(res) == "table" and res.length or 0) or 0,
            type(res) == "table" and (res.back or 0) > 0 and string.format(", dont %.0f m en marche arrière", res.back) or "")
        s.access = res
        -- (27/11, essai 1.3.4.1 : 1re place OK mais le tracteur n'a pas trouvé de chemin jusqu'à elle, la remorque est
        -- partie dans le champ) : les places suivantes sont contrôlées aussi, le tracteur les essaie dans l'ordre
        self.passed = self.passed or {}
        table.insert(self.passed, s)
    else
        log("%s : place %s : trajet jusqu'au départ du plan refusé : %s", name, self:spotName(s), tostring(res))
    end
end

function ADHeaderYardAccessTask:finish(result)
    if self.result ~= nil then
        return
    end
    self.result = result
    self.job.accessPassed = self.passed -- lu par AutonomousHeaderYard.lua (tractorStage, étape « yardcheck »)
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

function ADHeaderYardAccessTask:abort()
end

function ADHeaderYardAccessTask:getI18nInfo()
    return "$l10n_AD_task_autonomous_headerYard;"
end

-- contrôle lancé (true) ou pas possible (false : la place est validée comme avant)
function ADHeaderFlow.startYardAccess(mode, job, spots)
    if not ADHeaderFlow.ACCESS or ADHeaderFlow.accessCheck == nil or job.inField or job.phase ~= "deliver" then
        return false
    end
    local t = mode.vehicle
    local start, why = ADHeaderFlow.planStartPose(job)
    if start == nil then
        log("%s : trajet jusqu'au départ du plan pas contrôlé (%s), place validée comme avant", nameOf(t), tostring(why))
        return false
    end
    local model = ADHeaderFlow.trainModel(t, job.trailer, job.header)
    if model == nil then
        return false
    end
    log("%s : départ du plan point %d en (%.0f, %.0f) cap %.0f° : trajet de la moissonneuse barre montée contrôlé pour %d place(s)",
        nameOf(t), start.index or 1, start.x, start.z, math.deg(math.atan2(start.dirX, start.dirZ)), #spots)
    mode.headerStage = "yardcheck"
    local task = ADHeaderYardAccessTask:new(t, job, spots, start, model)
    mode.headerTask = task
    t.ad.taskModule:addTask(task)
    return true
end
