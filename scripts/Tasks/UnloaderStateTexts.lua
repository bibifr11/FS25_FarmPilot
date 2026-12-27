-- ============================================================================================================
-- FarmPilot : UnloaderStateTexts.lua
-- Benne de récolte : la fenêtre dit ce qu'elle attend vraiment.
--
-- D'où ça vient (27/12, 1.8.4.7, OptiTraxx, champs 26-27) : à 11:53:39 la benne garée affiche « Garé, attend un appel », alors
-- qu'elle attend que l'arracheuse s'éloigne pour repasser du côté récolté (11:53:48).
--
-- Règles :
-- - garée là où elle a vidé une arracheuse encore à côté : elle attend que l'arracheuse parte ;
-- - en attente, chargée sous son seuil de déchargement : son remplissage et le seuil où elle partira ;
-- - sortie du champ : « entrée » ou « proche » est marqué à chaque étape (calcul, route, attente avant un nouvel essai) ;
-- - l'entrée du champ n'a donné aucun trajet : c'est dit devant ;
-- - un obstacle derrière empêche de reculer, elle passe à côté d'un obstacle, ou n'en a pas la place : c'est dit, avec le nom
--   de l'engin.
-- Textes seulement, la conduite ne change pas.
--
-- Branché par : WaitForCallTask:getFieldParkI18nInfo, ExitFieldTask:getExitI18nInfo. Après ExitFieldTaskNearest.lua.
-- ============================================================================================================
local LEVEL_MS = 1000 -- ms entre deux lectures du remplissage (la fenêtre demande son texte à chaque image)

-- texte de la benne sous son seuil, sinon nil
local function belowText(task)
    local now = g_time or 0
    if task.fpLevelAt == nil or now < task.fpLevelAt or now - task.fpLevelAt >= LEVEL_MS then
        task.fpLevelAt = now
        local percent = ADLeaveRule.below(task.vehicle)
        task.fpLevelText = percent ~= nil and string.format("$l10n_AD_task_below_level_1; (%.0f %%, $l10n_AD_task_below_level_2; %.0f %%), $l10n_AD_task_waiting_call_short;",
            percent, ADLeaveRule.threshold(task.vehicle)) or nil
    end
    return task.fpLevelText
end

local WAITING_TEXTS = {["$l10n_AD_task_parked_wait;"] = true, ["$l10n_AD_task_loaded_wait;"] = true}
local baseWaitText = WaitForCallTask.getFieldParkI18nInfo
function WaitForCallTask:getFieldParkI18nInfo(...)
    local text = baseWaitText(self, ...)
    if self.state ~= WaitForCallTask.STATE_WAITING or text ~= nil and not WAITING_TEXTS[text] then
        return text
    elseif self.fpStay and self.fpMachineHere then
        return "$l10n_AD_task_parked_wait_leave;"
    end
    return belowText(self) or text
end

-- point de sortie en cours : "$l10n_...;" de l'entrée ou du plus proche ; nil : pas une benne, ou pas encore choisi
local function exitMark(task)
    local ad = task.vehicle.ad
    local candidate = task.candidates ~= nil and task.candidates[task.candidateIndex] or nil
    if candidate == nil or ad.stateModule:getMode() ~= AutoDrive.MODE_UNLOAD then
        return nil
    end
    return candidate.entrance and "$l10n_AD_task_exit_mark_entrance;" or "$l10n_AD_task_exit_mark_nearest;", ad.fpNearestExit and not candidate.entrance
end

-- " (nom)" d'un engin qui gêne ; rien pour un arbre ou un poteau, leur nom ne dit rien au joueur
local function engine(hit)
    return hit.kind == "engin" and hit.name ~= nil and " (" .. tostring(hit.name) .. ")" or ""
end

local baseExitText = ExitFieldTask.getExitI18nInfo
function ExitFieldTask:getExitI18nInfo(...)
    if self.state == ExitFieldTask.STATE_DELAY_PATHPLANNING and self.fpBothTried and self.parkedAside == nil then
        local left = math.max(0, (self.retryDelay or 1000) - (self.waitForCheckTimer.elapsedTime or 0))
        if self.fpBackHit then
            return "$l10n_AD_task_back_blocked;" .. engine(self.fpBackHit) .. string.format(", $l10n_AD_task_retry_in; %d s", math.ceil(left / 1000))
        end
        return "$l10n_AD_task_no_exit_retry_both;" .. string.format(" %d s", math.ceil(left / 1000))
    end
    if self.state == ExitFieldTask.STATE_BACK_FIRST and self.fpBack ~= nil then
        local mark, failed = exitMark(self)
        return string.format("$l10n_AD_task_reverse_by; %d m. ", math.ceil(self.fpBack.want)) .. (failed and "$l10n_AD_task_nearest_exit_go;" or "$l10n_AD_task_exiting_field;") .. (mark ~= nil and " : " .. mark or "")
    end
    local planning = self.state == ExitFieldTask.STATE_PATHPLANNING
    if planning or self.state == ExitFieldTask.STATE_DRIVING then
        local mark, failed = exitMark(self)
        local aside = not planning and mark ~= nil and self.fpAside or nil
        if aside ~= nil and aside.none and aside.hit ~= nil then
            return "$l10n_AD_task_exit_no_side;" .. engine(aside.hit)
        elseif aside ~= nil and aside.side ~= nil then
            return (aside.side == "gauche" and "$l10n_AD_task_exit_aside_left;" or "$l10n_AD_task_exit_aside_right;") .. " : " .. mark
        end
        if mark ~= nil then
            local text = failed and (planning and "$l10n_AD_task_nearest_exit_plan;" or "$l10n_AD_task_nearest_exit_go;")
                or planning and "$l10n_AD_task_plan_field_exit;" or "$l10n_AD_task_exiting_field;"
            return text .. " : " .. mark .. (planning and string.format(" (%d s)", self:getStateSeconds()) or "")
        end
    end
    local text = baseExitText(self, ...)
    if text ~= nil and self.state == ExitFieldTask.STATE_DELAY_PATHPLANNING and (self.retryDelay or 0) > 1000 and self.parkedAside == nil
        and self.vehicle.ad.stateModule:getMode() == AutoDrive.MODE_UNLOAD and not ExitFieldTask.entranceOnly(self.vehicle) then
        text = text .. " : $l10n_AD_task_exit_mark_nearest;" -- réglage « le plus proche »
    end
    return text
end
