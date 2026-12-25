-- ============================================================================================================
-- FarmPilot : FieldWorkTaskWait.lua
-- Travail au champ : un véhicule FarmPilot n'est JAMAIS arrêté sans dire pourquoi. Chaque arrêt de la tâche
-- FieldWorkTask (et de ses enveloppes : récolte, ensileuse, poche de vidage, carburant, obstacles...) écrit une
-- trace [FP-Plan] et met la raison dans le HUD.
-- 18/11/2026 (essai en jeu V1.1.3.8, champ 7 : tracteur arrêté au point 469/1130, 0 km/h, sans trace ni texte)
--
-- Règles appliquées :
-- - arrêt = vitesse sous STOPPED_KMH ; compté à partir de WAIT_NOTE ms (les arrêts d'un rebroussement ne disent
--   rien) ; trace « arrêté au point n : raison » une fois, puis « toujours arrêté depuis N s » toutes les
--   WAIT_REPEAT ms ; une nouvelle raison est dite quand elle dure elle aussi WAIT_NOTE ms ; « repart après N s »
--   au départ ;
-- - raison : celle donnée par le code qui arrête le véhicule (task:noteWait(texte), ex. « outil pas relevé avant
--   le recul »), celle de l'arrêt « reste sur place et réessaie » (blocked : « aucun chemin vers le point de
--   départ (essai n) », « Obstacle au demi-tour »...), sinon celle de l'état de la tâche (WAIT_TEXTS), sinon « arrêt (état) » quand la tâche tient le
--   véhicule (io:hold), sinon « n'avance pas » (conduite demandée, véhicule immobile) ;
-- - HUD : texte de la tâche (getI18nInfo, ligne d'état du mode) suivi de « - Arrêt : raison » pendant l'arrêt ;
--   getInfoText rend la même raison ;
-- - la surveillance enveloppe chaque tâche (instance) à sa création, par-dessus toutes les enveloppes de la classe
--   (récolte, ensileuse) : un arrêt décidé avant la conduite du plan est vu aussi.
--
-- Branché par : enveloppe posée au chargement de ce fichier sur FieldWorkTask:new (update de l'instance), :blocked,
-- FieldWorkTask:getI18nInfo, FieldWorkTask:getInfoText et FieldWorkTask:noteWait (bouchon de FieldWorkTask.lua).
-- Chargé après FieldWorkTask.lua (register.lua, liste des tâches).
-- ============================================================================================================

local T = FieldWorkTask
local log = FieldWorkTask.log

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
T.WAIT_NOTE = 2000     -- ms d'arrêt avant la première trace et le texte du HUD
T.WAIT_REPEAT = 12000  -- ms entre deux traces d'un même arrêt
T.WAIT_TEXTS = {
    start = "départ",
    depli = "dépli de l'outil",
    calcul = "calcul du chemin",
    outil = "attend l'outil",
    obstacle = "obstacle, attend qu'il parte",
    obstacle_demi_tour = "Obstacle au demi-tour",
    bloque = "bloqué par un obstacle",
    pause = "en pause",
    carburant = "plein de carburant",
    vide = "cuve vide",
    plein = "trémie pleine, attend une benne",
    attente_benne = "attend une benne",
    poche = "poche de vidage",
    fin = "fin du plan, levée de l'outil",
}

-- ------------------------------------------------------------------------------------------------------------
-- Raison et surveillance
-- ------------------------------------------------------------------------------------------------------------
function T:noteWait(text)
    self.waitReason = text
end

function T:stopReason()
    if self.waitReason ~= nil then
        return self.waitReason
    end
    if (self.state == "bloque" or self.state == "obstacle_demi_tour") and self.blockedReal == false then
        return T.CLEARING_TEXT -- [FP alerte-vraiment-bloque]
    end
    if (self.state == "bloque" or self.state == "obstacle_demi_tour") and self.blockedReason ~= nil then
        return self.blockedReason
    end
    local text = T.WAIT_TEXTS[self.state]
    if text ~= nil then
        return text
    end
    if self.heldThisFrame then
        return string.format("arrêt (%s)", tostring(self.state))
    end
    return string.format("n'avance pas (%s)", tostring(self.state))
end

-- [FP-DEBUT Raison-arret 1.6.5.4]
-- (5/12 13h11, 1.6.5.2, vigne 249 point 236 : « n'avance pas (manoeuvre) », de 2,9 à 0 km/h, aucun capteur à moins de
-- 2,2 m, rien dans le log pour dire pourquoi) arrêt sans frein de la tâche : dernière consigne donnée au jeu, plafond
-- de capteur, braquage, moteur et vitesse de l'outil traîné
function T:logDriveDetail()
    local io = self.io
    if io == nil or self.heldThisFrame then
        return
    end
    local d = io.lastDrive
    local v = io.vehicle
    local motor = "?"
    if v ~= nil and v.getIsMotorStarted ~= nil then
        local okM, on = pcall(v.getIsMotorStarted, v)
        motor = okM and (on and "en marche" or "arrêté") or "?"
    end
    local toolKmh = "?"
    local okT, tool = pcall(function() return io:trailedObject() end)
    if okT and tool ~= nil and tool.lastSpeedReal ~= nil then
        toolKmh = string.format("%.1f", tool.lastSpeedReal * 3600)
    end
    if d == nil then
        log("%s : arrêt sans frein : aucune consigne de conduite donnée (moteur %s)", self:name(), motor)
        return
    end
    log("%s : arrêt sans frein : consigne %.1f km/h (voulu %.1f%s), %s, braquage %.2f, il y a %.1f s ; moteur %s ; outil %s km/h",
        self:name(), d.kmh, d.asked or 0, d.cap ~= nil and (", plafond capteur " .. d.cap) or "", d.forward and "avant" or "arrière",
        d.frac or 0, ((g_time or 0) - (d.at or 0)) / 1000, motor, toolKmh)
end
-- [FP-FIN Raison-arret 1.6.5.4]

function T:watchStop(dt)
    local io = self.io
    if io == nil or self.aborted or self.state == "fini" then
        self.stopWatch, self.stopText = nil, nil
        return
    end
    local now = io:now()
    local kmh = math.abs(io:speed() or 0)
    local w = self.stopWatch
    if kmh >= T.STOPPED_KMH then
        if w ~= nil and w.noted then
            log("%s : repart après %.0f s d'arrêt au point %d (%s)", self:name(), (now - w.start) / 1000, self:getProgress(), tostring(w.reason))
        end
        self.stopWatch, self.stopText = nil, nil
        return
    end
    if w == nil then
        w = { start = now }
        self.stopWatch = w
    end
    local reason = self:stopReason()
    if w.current ~= reason then
        w.current, w.since = reason, now
    end
    local dur = now - w.start
    -- raison nouvelle : dite après WAIT_NOTE ms elle aussi (pas les états d'une image, ni le démarrage)
    if dur < T.WAIT_NOTE or now - w.since < T.WAIT_NOTE then
        return
    end
    self.stopText = reason
    if not w.noted or w.reason ~= reason then
        w.noted, w.reason, w.last = true, reason, now
        log("%s : arrêté au point %d/%d (%s) : %s", self:name(), self:getProgress(), #self.wps, tostring(self.state), reason)
        self:logDriveDetail() -- [FP Raison-arret 1.6.5.4]
    elseif now - w.last >= T.WAIT_REPEAT then
        w.last = now
        log("%s : toujours arrêté depuis %.0f s au point %d/%d (%s) : %s", self:name(), dur / 1000, self:getProgress(), #self.wps, tostring(self.state),
            reason)
        self:logDriveDetail() -- [FP Raison-arret 1.6.5.4]
    end
end

-- io:hold de l'instance : la tâche tient le véhicule cette image
local function wrapHold(task)
    local io = task.io
    if io == nil or task.holdWrapped == io then
        return
    end
    task.holdWrapped = io
    local baseHold = io.hold
    io.hold = function(o, ...)
        task.heldThisFrame = true
        return baseHold(o, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
local baseNew = T.new
function T:new(...)
    local o = baseNew(self, ...)
    -- update de l'instance : par-dessus les enveloppes de la classe (récolte, ensileuse) et sous celles du mode
    o.update = function(task, dt)
        task.waitReason = nil
        task.heldThisFrame = false
        wrapHold(task)
        FieldWorkTask.update(task, dt)
        wrapHold(task)
        task:watchStop(dt)
    end
    return o
end

-- raison d'un arrêt « reste sur place et réessaie » (FieldWorkTaskObstacle.lua : blocked), avec le nombre d'essais
if T.blocked ~= nil then
    local baseBlocked = T.blocked
    function T:blocked(reason, ...)
        if self.blockedReason ~= nil and string.find(self.blockedReason, tostring(reason), 1, true) == 1 then
            self.blockedTries = (self.blockedTries or 1) + 1
        else
            self.blockedTries = 1
        end
        self.blockedReason = tostring(reason) .. (self.blockedTries > 1 and string.format(" (essai %d)", self.blockedTries) or "")
        return baseBlocked(self, reason, ...)
    end
end

local baseI18n = T.getI18nInfo
function T:getI18nInfo()
    local info = baseI18n(self)
    if self.stopText ~= nil then
        return tostring(info or "") .. " - Arrêt : " .. self.stopText
    end
    return info
end

local baseInfo = T.getInfoText
function T:getInfoText()
    if self.stopText ~= nil then
        return self.stopText
    end
    return baseInfo(self)
end

return T
