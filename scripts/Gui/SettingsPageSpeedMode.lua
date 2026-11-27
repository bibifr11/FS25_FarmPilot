-- ============================================================================================================
-- FarmPilot : SettingsPageSpeedMode.lua
-- Menu Général : sous « Limitation de vitesse », seuls les réglages du choix retenu sont affichés.
--
-- (26/11) Règle :
-- - Aucune : aucun réglage dessous ;
-- - Selon le sol : pourcentages Dur, Gravier, Meuble ;
-- - Routes secondaire et tertiaire : vitesses maxi des tertiaires et des secondaires.
-- L'affichage suit le choix dès qu'on le change, avant même de valider.
--
-- Branché par : register.lua (chargé après SettingsPage.lua), accroche de ADSettingsPage:onOptionChange.
-- Voir GroundSpeedManager.lua.
-- ============================================================================================================

ADSettingsPageSpeedMode = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADSettingsPageSpeedMode.ROWS = {
    groundSpeedHard = 2, groundSpeedGravel = 2, groundSpeedSoft = 2, -- choix « Selon le sol »
    dirtRoadSpeed = 3, secondaryRoadSpeed = 3                         -- choix « Routes »
}

-- ------------------------------------------------------------------------------------------------------------
-- Affichage
-- ------------------------------------------------------------------------------------------------------------
function ADSettingsPageSpeedMode.refresh(page)
    local modeElement = page.settingElements ~= nil and page.settingElements.speedLimitMode or nil
    if modeElement == nil then
        return
    end
    local setting = AutoDrive.settings.speedLimitMode
    local mode = setting.new or setting.current
    local changed = false
    for name, showFor in pairs(ADSettingsPageSpeedMode.ROWS) do
        local element = page.settingElements[name]
        local row = element ~= nil and element.parent or nil
        if row ~= nil and row.setVisible ~= nil then
            local visible = mode == showFor
            if row:getIsVisible() ~= visible then
                row:setVisible(visible)
                changed = true
            end
        end
    end
    if changed and page.boxLayout ~= nil and page.boxLayout.invalidateLayout ~= nil then
        page.boxLayout:invalidateLayout()
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Accroche
-- ------------------------------------------------------------------------------------------------------------
local originalOnOptionChange = ADSettingsPage.onOptionChange
function ADSettingsPage:onOptionChange(state, element)
    originalOnOptionChange(self, state, element)
    if element ~= nil and (element.name == "speedLimitMode" or ADSettingsPageSpeedMode.ROWS[element.name] ~= nil) then
        FarmPilotCall(ADSettingsPageSpeedMode.refresh, self)
    end
end
