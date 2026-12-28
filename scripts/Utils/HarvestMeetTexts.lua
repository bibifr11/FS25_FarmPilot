-- ============================================================================================================
-- FarmPilot : HarvestMeetTexts.lua
-- Arracheuse et benne : les deux fenêtres disent où la machine vide, et à quelle distance est l'autre.
-- La machine annonce (ad.fpUnloadPlan, Tasks/FieldWorkTaskGoodSide.lua) : en bout de ligne, au prochain rang, ou elle
-- attend déjà en bout de ligne. Textes seulement : rien n'est conduit ici.
-- Chargé après Utils/MachineTexts.lua (registerPlan.lua) : par-dessus les autres textes.
-- ============================================================================================================

ADHarvestMeetTexts = {}
local M = ADHarvestMeetTexts

M.WHERE = { rowEnd = "$l10n_AD_task_empties_row_end;", nextRow = "$l10n_AD_task_empties_next_row;" }

-- au m près de près, de 10 en 10 au loin
function M.meters(d)
    if d == nil then
        return ""
    end
    return string.format("%d m", d < 30 and math.floor(d + 0.5) or math.floor(d / 10 + 0.5) * 10)
end

-- fenêtre de la machine
function M.ofMachine(task)
    local c = task.io ~= nil and task.io.harvester ~= nil and task.io:harvester() or nil
    local p = FieldWorkTaskGoodSide.planFor(c)
    if p == nil then
        return nil
    end
    local text = p.name ~= nil and (p.name .. " : " .. M.meters(p.dist)) or nil
    local where = M.WHERE[p.what]
    if where ~= nil then
        text = where .. (text ~= nil and (" - " .. text) or "")
    end
    return text
end

local baseField = FieldWorkTask.getI18nInfo
function FieldWorkTask:getI18nInfo()
    local info = baseField(self)
    local ok, text = pcall(M.ofMachine, self)
    if ok and text ~= nil then
        return tostring(info or "") .. " - " .. text
    end
    return info
end

-- machine arrêtée au bout de sa ligne pour sa benne : la raison de l'arrêt
local baseReason = FieldWorkTask.stopReason
function FieldWorkTask:stopReason()
    local c = self.io ~= nil and self.io.harvester ~= nil and self.io:harvester() or nil
    local p = self.waitReason == nil and FieldWorkTaskGoodSide.planFor(c) or nil
    if p ~= nil and p.what == "here" and p.name ~= nil then
        return string.format(g_i18n:getText("AD_task_waits_row_end_for"), p.name)
    elseif p ~= nil and p.what == "flow" then
        return g_i18n:getText("AD_task_empties_row_end")
    end
    return baseReason(self)
end

-- fenêtre de la benne
function M.ofUnloader(task)
    local p = FieldWorkTaskGoodSide.planFor(task.combine)
    if p == nil or p.what == nil or p.what == "flow" or p.dist == nil then
        return nil
    end
    local where = M.WHERE[p.what]
    if where == nil then
        where = tostring(task.combine.getName ~= nil and task.combine:getName() or "") .. " $l10n_AD_task_waits_row_end;"
    end
    return where .. " (" .. M.meters(p.dist) .. ")"
end

for _, cls in ipairs({ CatchCombinePipeTask, FollowCombineTask }) do
    local baseInfo = cls.getI18nInfo
    function cls:getI18nInfo()
        local info = baseInfo(self)
        local ok, text = pcall(M.ofUnloader, self)
        if ok and text ~= nil and type(info) == "string" and info ~= "" then
            return info .. " - " .. text
        end
        return info
    end
end

-- benne trop près pour s'aligner sous le bras (Utils/RootHarvesterLaneArrive.lua, A.keepLoop) : elle garde la boucle de
-- son trajet pour arriver droite ; la fenêtre le dit tant que la boucle dure
M.TO_PIPE, M.LOOP = "$l10n_AD_task_drive_to_combine_pipe;", "$l10n_AD_task_loop_to_pipe;"

function M.ofLoop(task, info)
    if not task.fpArriveLoop or task.fpArriveHeld or task.state ~= EmptyHarvesterTask.STATE_DRIVING or type(info) ~= "string" then
        return info
    end
    local from, to = string.find(info, M.TO_PIPE, 1, true)
    if from == nil then
        return info
    end
    return string.sub(info, 1, from - 1) .. M.LOOP .. string.sub(info, to + 1)
end

local baseEmpty = EmptyHarvesterTask.getI18nInfo
function EmptyHarvesterTask:getI18nInfo()
    local info = baseEmpty(self)
    local ok, text = pcall(M.ofLoop, self, info)
    return ok and text or info
end
