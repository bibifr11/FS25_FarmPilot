-- ============================================================================================================
-- FarmPilot : RootHarvesterArmText.lua
-- Fenêtre de la benne : quand elle s'arrête devant le bras d'une arracheuse parce qu'il est trop bas pour elle, le
-- texte dit pourquoi et de combien, au lieu de « Conduire vers la buse de l'arracheuse ».
--
-- D'où ça vient (27/12, 1.8.4.2, OptiTraxx, benne arrêtée 4,8 m avant le bras) : la raison n'était écrite qu'au journal.
-- Lecture seule : ADRootArm.clearFor et combine.ad.fpArm (RootHarvesterArmHold.lua), vehicle.ad.fpArmHold
-- (RootHarvesterLaneStay.lua). Enveloppes de getI18nInfo des trois tâches de la benne.
-- Chargé par registerPlan.lua avant MachineTexts.lua.
-- ============================================================================================================
if ADRootArm == nil or ADRootArm.clearFor == nil then
    return
end

ADRootArmText = {}
ADRootArmText.STEP = 3 -- cm : un manque qui change de moins que ça garde le texte affiché (pas d'envoi réseau à chaque image)

-- cm qui manquent sous le bras pour que cette benne passe ; nil : elle n'est pas arrêtée pour ça
function ADRootArmText.missing(vehicle, combine)
    local ad, st = vehicle ~= nil and vehicle.ad or nil, combine ~= nil and combine.ad ~= nil and combine.ad.fpArm or nil
    if ad == nil or not ad.fpArmHold or st == nil or st.rising or st.under == nil then
        return nil -- roule encore, ou bras qui monte pour elle
    end
    local top = st.hSure or st.hWide or st.hAll
    if top == nil or ADRootArm.clearFor(combine, vehicle) then
        return nil
    end
    local cm = math.ceil((top + ADRootArm.MIN_CLEAR - st.under) * 100 - 0.01)
    return cm > 0 and cm or nil
end

function ADRootArmText.info(task)
    local cm = ADRootArmText.missing(task.vehicle, task.combine)
    if cm == nil then
        task.fpArmTextCm = nil
        return nil
    end
    if task.fpArmTextCm == nil or math.abs(cm - task.fpArmTextCm) >= ADRootArmText.STEP then
        task.fpArmTextCm = cm
    end
    return "$l10n_AD_task_unloading_combine; - $l10n_AD_task_arm_too_low; " .. task.fpArmTextCm .. " cm"
end

for _, cls in pairs({ EmptyHarvesterTask, CatchCombinePipeTask, FollowCombineTask }) do
    local baseInfo = cls.getI18nInfo
    function cls:getI18nInfo()
        local ok, text = pcall(ADRootArmText.info, self)
        if ok and text ~= nil then
            return text
        end
        return baseInfo(self)
    end
end
