-- ============================================================================================================
-- FarmPilot : FieldWorkTaskAskMove.lua
-- Au champ : une machine arrêtée derrière une benne qui attend lui demande tout de suite de se pousser.
--
-- D'où ça vient (27/12, 1.8.4.3, OptiTraxx, champs 26-27) : machine arrêtée à 3 m derrière la benne à 10:51:58. Après 10 s,
-- FieldWorkTaskMakeWay.lua lui demande de RECULER de 15 m : la benne vient toucher la machine, qui recule aussi, puis plus rien.
--
-- Règle : dès que l'obstacle vu est l'ensemble d'une benne en attente, demande toutes les EVERY ms. La benne part en avant, du
-- côté récolté (ADNextPass.ask, WaitForCallTaskNextPass.lua). Pendant ce temps la machine attend, HOLD ms au plus : pas de recul,
-- pas de morceau de rang laissé. Machine devant le nez de la benne, ou benne hors du champ : comme avant.
-- La fenêtre des deux véhicules le dit. Pas pour l'ensileuse (elle suit ses bennes), ni en vigne.
--
-- Branché par : FieldWorkTask:updateObstacle, :stopReason, WaitForCallTask:getI18nInfo. Chargé par registerPlan.lua, après les
-- tâches et avant MachineTexts.lua.
-- ============================================================================================================
local T = FieldWorkTask
if T == nil or T.updateObstacle == nil or ADNextPass == nil then
    return
end

ADAskMove = {}
local A = ADAskMove
A.EVERY = 500    -- ms entre deux demandes
A.HOLD = 90000   -- ms d'attente au plus pour une même benne
A.KEEP = 30      -- m : la benne vue reste celle à qui on parle, même quand le capteur ne la nomme plus

local function rootOf(v)
    return v ~= nil and v.getRootVehicle ~= nil and v:getRootVehicle() or v
end

local function nameOf(v)
    return v ~= nil and v.getName ~= nil and tostring(v:getName()) or "?"
end

local function near(a, b)
    if a == nil or b == nil or a.components == nil or b.components == nil then
        return false
    end
    local ax, _, az = getWorldTranslation(a.components[1].node)
    local bx, _, bz = getWorldTranslation(b.components[1].node)
    return MathUtil.vector2Length(ax - bx, az - bz) <= A.KEEP
end

function A.step(task)
    local ob, now = task.obs, g_time or 0
    if ob == nil or task.chopper ~= nil or task.vehicle == nil or task.opts ~= nil and task.opts.vineRows ~= nil then
        return
    end
    local ask = task.fpAskMove
    local seen = ob.o ~= nil and rootOf(ob.o.vehicle) or nil
    if seen ~= nil and seen ~= task.vehicle and seen.ad ~= nil and (ask == nil or ask.v ~= seen) then
        ask = {v = seen, from = now}
        task.fpAskMove = ask
    end
    if ask == nil then
        return
    elseif not near(ask.v, task.vehicle) then
        task.fpAskMove = nil
        return
    end
    if ask.at ~= nil and now - ask.at > 5000 then -- autre arrêt derrière la même benne
        ask.from, ask.said = now, nil
    end
    if ask.at == nil or now < ask.at or now - ask.at >= A.EVERY then
        ask.at = now
        ask.heard, ask.moving = ADNextPass.ask(ask.v, task.vehicle, task)
        if ask.heard and not ask.said then
            ask.said = true
            print(string.format("[FP-Plan] %s : %s est sur mon passage : je lui demande de se pousser", nameOf(task.vehicle), nameOf(ask.v)))
        end
    end
    if ask.heard and ask.moving and now - ask.from < A.HOLD then -- elle s'en va : la machine attend, sans rien recalculer
        ob.t0, ob.fixedNow = now, nil
        if ob.blockedSince ~= nil then
            ob.blockedSince = now
        end
    end
end

local baseUpdate = T.updateObstacle
function T:updateObstacle(dt)
    local ok, why = pcall(A.step, self)
    if not ok and not A.failed then
        A.failed = true
        print("[FP-Plan] demande de passage pas faite : " .. tostring(why))
    end
    return baseUpdate(self, dt)
end

local baseReason = T.stopReason
function T:stopReason()
    local ask = self.fpAskMove
    if ask ~= nil and ask.heard and self.obs ~= nil and self.waitReason == nil
        and (self.obs.o == nil or self.obs.o.vehicle ~= nil and rootOf(self.obs.o.vehicle) == ask.v) then
        return g_i18n:getText("AD_task_asks_to_move") .. " " .. nameOf(ask.v)
    end
    return baseReason(self)
end

local baseInfo = WaitForCallTask.getI18nInfo
function WaitForCallTask:getI18nInfo()
    local f = self.fpNext
    if f ~= nil and f.harvester ~= nil then
        return "$l10n_AD_task_moves_for; " .. nameOf(f.harvester)
    end
    return baseInfo(self)
end
