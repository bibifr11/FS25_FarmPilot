-- ============================================================================================================
-- FarmPilot : FieldWorkTaskMakeWay.lua
-- Tâche de travail au champ (plan FarmPilot) : une benne FarmPilot garée qui bloque le passage se dégage.
-- 19/11/2026 (1.1.5.9).
--
-- Cas (Lexion champ 80, 1.1.5.8) : la 7R + remorque attendait l'appel, garée à l'entrée du champ, sur le passage de
-- la Lexion ; le chercheur de chemin la voit comme un obstacle fixe : « aucun chemin vers le point de départ » en
-- boucle, jusqu'au bouton Continuer du joueur.
--
-- Règle :
-- - la machine se dit bloquée (aucun chemin, obstacle au demi-tour ou sur le rang) : chaque benne FarmPilot arrêtée
--   qui attend l'appel (WaitForCallTask) à moins de RADIUS m d'elle recule de BACK m sur son tracé, puis cherche à
--   nouveau sa place (pleine : elle reste où elle a reculé) ;
-- - pas la place de reculer (moins de STUCK m faits) : une benne à son seuil de déchargement part vider (comme le bouton
--   Continuer) ; sous le seuil elle reste au champ et cherche à se pousser du côté récolté (ADLeaveRule.stayAndMove) ; une
--   benne vide reste et le dit dans le journal ;
-- - une même benne n'est relancée qu'après ASK_AGAIN ms ; la machine réessaie son chemin comme avant (10 s).
--
-- Branché par : enveloppe posée au chargement sur FieldWorkTask:blocked (après FieldWorkTaskWait.lua) ;
-- WaitForCallTask (WaitForCallTaskFieldPark.lua) : état STATE_BACKING_OFF existant.
-- ============================================================================================================

local T = FieldWorkTask
local MW = {}
FieldWorkTaskMakeWay = MW

MW.RADIUS = 30          -- m autour de la machine bloquée
MW.BACK = 15            -- m de recul demandés à la benne
MW.BACK_TIMEOUT = 25000 -- ms de recul au plus
MW.STUCK = 3            -- m : recul plus court que ça = pas la place
MW.ASK_AGAIN = 45000    -- ms avant de redemander à la même benne

local log = FieldWorkTask.log or function(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    print("[FP-Plan] " .. (ok and text or tostring(fmt)))
end

local function nameOf(v)
    return v ~= nil and v.getName ~= nil and tostring(v:getName()) or "?"
end

local function posOf(v)
    if v == nil or v.components == nil or v.components[1] == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    return x, z
end

-- benne FarmPilot arrêtée qui attend l'appel : sa tâche, ou nil
local function waitingTask(v)
    local ad = v.ad
    if ad == nil or ad.stateModule == nil or not ad.stateModule:isActive() or ad.taskModule == nil then
        return nil
    end
    local task = ad.taskModule.activeTask
    if task == nil or WaitForCallTask == nil or task.updateFieldPark == nil or task.state == nil then
        return nil
    end
    if (v.lastSpeedReal or 0) > 0.0005 then
        return nil
    end
    return task
end

-- (21/11, 1.1.8.9) ensileuse : seule une benne sur son tracé devant elle recule (appel, recul, positionnement)
MW.AHEAD = 30   -- m devant l'ensileuse
MW.BEHIND = 5   -- m derrière (benne contre l'arrière)
MW.LATERAL = 7  -- m de part et d'autre de son axe
local function onChopperPath(self, x, z, vx, vz)
    if self.chopper == nil then
        return true
    end
    local node = self.vehicle.components[1].node
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local rx, rz = vx - x, vz - z
    local along = rx * dx + rz * dz
    local lateral = math.abs(rx * dz - rz * dx)
    return along >= -MW.BEHIND and along <= MW.AHEAD and lateral <= MW.LATERAL
end

local function hasLoad(task)
    local ok, loaded = pcall(task.hasLoad, task)
    return ok and loaded == true
end

-- benne trop près, pas la place de reculer : à son seuil de déchargement, elle part vider (comme le bouton Continuer)
local function sendAway(v, task, mine, machine)
    if ADLeaveRule ~= nil and ADLeaveRule.stayAndMove(v, task, machine) then
        return -- sous son seuil : elle ne quitte pas le champ (ExitFieldTaskEntrance.lua)
    end
    if not hasLoad(task) then
        log("%s : %s bloque le passage et ne peut pas reculer (vide) : elle reste", mine, nameOf(v))
        return
    end
    local mode = v.ad.stateModule.getCurrentMode ~= nil and v.ad.stateModule:getCurrentMode() or nil
    if mode == nil or mode.continue == nil then
        return
    end
    log("%s : %s bloque le passage et ne peut pas reculer : elle part vider", mine, nameOf(v))
    v.ad.continueByPlayer = true
    pcall(mode.continue, mode)
    v.ad.continueByPlayer = nil
end

-- demande à la benne v (tâche task) de reculer pour libérer le passage
local function askBack(v, task, mine)
    local x, z = posOf(v)
    task.backOffDistance = MW.BACK
    task.backOffTimeout = MW.BACK_TIMEOUT
    task.backOffTargets = nil
    task.backOffStart = { x = x, z = z }
    task.backOffTime = 0
    task.turnBackOff = true -- fin du recul : sa place est cherchée à nouveau (WaitForCallTaskFieldPark.lua)
    task.state = WaitForCallTask.STATE_BACKING_OFF
    log("%s : %s gêne le passage : elle recule de %.0f m", mine, nameOf(v), MW.BACK)
end

-- (24/11) capteur arrière de l'ensileuse (FieldWorkTaskRearSensor.lua) : la benne v, garée qui attend l'appel, recule
-- sur son tracé ; true si demandé (ou déjà en train de reculer)
function MW.askWaiting(v, mine)
    local task = waitingTask(v)
    if task == nil then
        local ad = v.ad
        local t = ad ~= nil and ad.taskModule ~= nil and ad.taskModule.activeTask or nil
        return t ~= nil and WaitForCallTask ~= nil and t.updateFieldPark ~= nil and t.state == WaitForCallTask.STATE_BACKING_OFF
    end
    local x, z = posOf(v)
    v.ad.fpMakeWay = { t = g_time or 0, x = x, z = z }
    askBack(v, task, mine)
    return true
end

function MW.clearWay(self)
    if self.vehicle == nil or g_currentMission == nil or g_currentMission.vehicleSystem == nil then
        return
    end
    local x, z = posOf(self.vehicle)
    if x == nil then
        return
    end
    local now = g_time or 0
    local mine = nameOf(self.vehicle)
    for _, v in pairs(g_currentMission.vehicleSystem.vehicles or {}) do
        if v ~= self.vehicle and v.isDeleted ~= true and v.ad ~= nil and v.getRootVehicle ~= nil and v:getRootVehicle() == v then
            local vx, vz = posOf(v)
            if vx ~= nil and MathUtil.vector2Length(vx - x, vz - z) <= MW.RADIUS and onChopperPath(self, x, z, vx, vz) then
                local task = waitingTask(v)
                if task ~= nil then
                    local asked = v.ad.fpMakeWay
                    if asked == nil or now - asked.t > MW.ASK_AGAIN then
                        v.ad.fpMakeWay = { t = now, x = vx, z = vz, by = self.vehicle }
                        askBack(v, task, mine)
                    elseif not asked.away and task.state ~= WaitForCallTask.STATE_BACKING_OFF
                        and MathUtil.vector2Length(vx - asked.x, vz - asked.z) < MW.STUCK then
                        asked.away = true
                        sendAway(v, task, mine, self)
                    end
                end
            end
        end
    end
end

local baseBlocked = T.blocked
function T:blocked(reason, ...)
    pcall(MW.clearWay, self)
    return baseBlocked(self, reason, ...)
end

return MW
