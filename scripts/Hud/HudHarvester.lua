-- ============================================================================================================
-- FarmPilot : HudHarvester.lua
-- HUD du mode Autonome pour une moissonneuse ou une ensileuse (ébauche 11/11) : 4 lignes au lieu des lignes d'outils.
--
-- Règle (11/11) :
-- - De haut en bas : Champ (numéro) / Barre / Champ suivant / Barre suivante.
-- - Champ : le champ de la machine ET celui de ses bennes (mode « Décharger moissonneuse », même 1re destination) ;
--   au champ suivant, ses bennes la suivent (Modes/AutonomousHarvesterUnloaders.lua).
-- - Barre : « Auto (selon la culture) » par défaut, ou une barre de la ferme (coupe, coupe à maïs, bec d'ensileuse),
--   d'après la culture du champ (Modes/AutonomousHeaderChoice.lua). Roue dentée : le tracteur de la remorque
--   porte-barre (Gui/HeaderTractorGUI.lua). Ligne fermée : texte court (« Barre : auto (culture) », « Barre
--   suivante : auto »), la ligne du HUD est étroite.
-- - Barre suivante : « Auto » par défaut, devient « Barre » au champ suivant.
-- - Les lignes « Outil » et « Outil suivant » (arrière) ne sont pas montrées : une moissonneuse n'a pas d'outil arrière.
-- - Les deux lignes « Barre » reprennent les listes « Outil avant » (même choix enregistré, même événement réseau).
--
-- Branché par : Hud.lua (fpRowKind « harvester » : rangées, lignes « Barre » à la place des lignes d'outils),
-- Hud/PullDownList.lua (texte de la ligne fermée, 1re ligne de la liste). Chargé par register.lua après Hud.lua.
-- ============================================================================================================

ADHarvesterHud = {}

-- ------------------------------------------------------------------------------------------------------------
-- Quel HUD
-- ------------------------------------------------------------------------------------------------------------
function ADHarvesterHud.isHarvesterHud(vehicle)
    return vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil
        and vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_AUTONOMOUS
        and ADHeaderFlow ~= nil and ADHeaderFlow.isCombine(vehicle)
end

local baseRowKind = AutoDriveHud.fpRowKind
function AutoDriveHud.fpRowKind(vehicle)
    if ADHarvesterHud.isHarvesterHud(vehicle) then
        return "harvester"
    end
    return baseRowKind(vehicle)
end

-- ------------------------------------------------------------------------------------------------------------
-- Lignes « Barre » et « Barre suivante » (Hud.lua : createHud)
-- ------------------------------------------------------------------------------------------------------------
function ADHarvesterHud.addRows(hud, rowHeader, rowNextHeader)
    local x = hud.posX + 2 * hud.gapWidth + hud.buttonWidth
    local w = hud.iconWidth * 6 + hud.gapWidth * 5
    local header = ADPullDownList:new(x, rowHeader, w, hud.listItemHeight, ADPullDownList.TYPE_FILLTYPE, 1)
    header.fpFront = true
    header.fpHeader = true
    header.order = 2
    table.insert(hud.hudElements, header)
    -- (18/12) ligne « Barre suivante » raccourcie d'une icône : bouton de vidage à droite (addUnloadCallButton)
    local wNext = (ADUnloadCall ~= nil and AutoDrive.settings.unloadCallMode ~= nil) and (w - hud.iconWidth - hud.gapWidth) or w
    local nextHeader = ADPullDownList:new(x, rowNextHeader, wNext, hud.listItemHeight, ADPullDownList.TYPE_FILLTYPE, 1)
    nextHeader.fpFront = true
    nextHeader.fpNext = true
    nextHeader.fpHeader = true
    nextHeader.order = 4
    table.insert(hud.hudElements, nextHeader)
    ADHarvesterHud.addAutoCallButton(hud, rowNextHeader)
    ADHarvesterHud.addUnloadCallButton(hud, rowNextHeader, x + w - hud.iconWidth)
end

-- ------------------------------------------------------------------------------------------------------------
-- (18/12) Bouton de vidage de la moissonneuse, même ligne que l'appel des bennes, à droite
-- ------------------------------------------------------------------------------------------------------------
-- Réglage de la machine unloadCallMode (Settings.lua, Modes/HarvestUnloadCall.lua). Icône unloadCallMode_1 (pastille
-- A verte, Automatique) / _2 (pastille M jaune, Manuel) de textures/ad_gui.xml.
-- Clic droit : Automatique <-> Manuel. Clic gauche : en Manuel, appel d'une benne pour vider (événement au serveur) ;
-- en Automatique, rien. Caché pour l'ensileuse.
function ADHarvesterHud.addUnloadCallButton(hud, row, posX)
    if ADHudSettingsButton == nil or ADUnloadCall == nil or AutoDrive.settings.unloadCallMode == nil then
        return
    end
    local button = ADHudSettingsButton:new(posX, row, hud.iconWidth, hud.iconHeight, "unloadCallMode", "gui_ad_unloadCallMode", 1, true)
    local baseUpdate = button.updateState
    button.updateState = function(self, vehicle)
        baseUpdate(self, vehicle)
        if self.isVisible and not ADUnloadCall.applies(vehicle) then
            self.isVisible = false
        end
    end
    button.act = function(self, vehicle, posX, posY, isDown, isUp, mouseButton)
        if not self.isVisible or not ADUnloadCall.applies(vehicle) then
            return false
        end
        local manual = ADUnloadCall.isManual(vehicle)
        vehicle.ad.sToolTip = manual and "gui_ad_unloadCallManualHud" or "gui_ad_unloadCallAutoHud"
        vehicle.ad.nToolTipWait = 5
        vehicle.ad.sToolTipInfo = nil
        vehicle.ad.toolTipIsSetting = false
        if not isUp then
            return false
        end
        if mouseButton == 3 or mouseButton == 2 then
            local state = AutoDrive.getSettingState("unloadCallMode", vehicle) == 2 and 1 or 2
            AutoDrive.setSettingState("unloadCallMode", state, vehicle)
            AutoDriveUpdateSettingsEvent.sendEvent(vehicle)
            print(string.format("[FP-Hud] %s: vidage %s (clic droit)", tostring(vehicle:getName()), state == 2 and "Manuel" or "Automatique"))
        elseif mouseButton == 1 then
            if manual and ADUnloadCallEvent ~= nil then
                ADUnloadCallEvent.send(vehicle)
                print(string.format("[FP-Hud] %s: clic gauche vidage Manuel : appel pour vider envoye", tostring(vehicle:getName())))
            else
                print(string.format("[FP-Hud] %s: clic gauche vidage Automatique : rien", tostring(vehicle:getName())))
            end
        end
        return false
    end
    table.insert(hud.hudElements, button)
end

-- ------------------------------------------------------------------------------------------------------------
-- (19/11) Bouton « Appel auto des bennes » (Oui/Non) à gauche de la ligne « Barre suivante »
-- ------------------------------------------------------------------------------------------------------------
-- Réglage de la machine autoCallUnloaders (Settings.lua), le même que dans les paramètres « Décharger moissonneuse ».
-- Clic : Oui <-> Non (ADHudSettingsButton, événement réseau des réglages). Icône de la benne (slices
-- autoCallUnloaders_1/2 de textures/ad_gui.xml) : (02/12) blanche avec la roue dentée sur Oui, rouge sur Non ;
-- l'info-bulle donne la valeur. Clic droit : fenêtre « Bennes de la machine » (Gui/UnloaderPickGUI.lua).
ADHarvesterHud.OFF_COLOR = {1, 1, 1, 1} -- (02/12) l'image rouge porte déjà la couleur
ADHarvesterHud.ON_COLOR = {1, 1, 1, 1}
function ADHarvesterHud.addAutoCallButton(hud, row)
    if ADHudSettingsButton == nil or AutoDrive.settings.autoCallUnloaders == nil then
        return
    end
    local button = ADHudSettingsButton:new(hud.posX + hud.gapWidth, row, hud.iconWidth, hud.iconHeight, "autoCallUnloaders", "gui_ad_autoCallUnloaders", 2, true)
    local baseUpdate = button.updateState
    button.updateState = function(self, vehicle)
        baseUpdate(self, vehicle)
        local c = self.state == 1 and ADHarvesterHud.OFF_COLOR or ADHarvesterHud.ON_COLOR
        if self.ov ~= nil and self.ov.setColor ~= nil then
            self.ov:setColor(c[1], c[2], c[3], c[4])
        end
    end
    -- (02/12) clic droit : fenêtre « Bennes de la machine » (tracteurs et remorques choisis), voir UnloaderPickGUI.lua
    local baseAct = button.act
    button.act = function(self, vehicle, posX, posY, isDown, isUp, mouseButton)
        if self.isVisible and (mouseButton == 3 or mouseButton == 2) and isUp and ADUnloaderPickGui ~= nil then
            ADUnloaderPickGui.open(vehicle)
            return false
        end
        return baseAct(self, vehicle, posX, posY, isDown, isUp, mouseButton)
    end
    table.insert(hud.hudElements, button)
end

-- ------------------------------------------------------------------------------------------------------------
-- Textes
-- ------------------------------------------------------------------------------------------------------------
-- ligne fermée : « Barre : Coupe (9 m) », « Barre : auto (culture) »
function ADHarvesterHud.collapsedText(list, vehicle)
    local tool = list:fpGetTool(vehicle)
    if tool ~= nil then
        local okL, label = FarmPilotCall(ADAutonomousManager.frontLabel, tool)
        return string.format(g_i18n:getText(list.fpNext and "AD_header_nextLine" or "AD_header_line"), okL and label or ADAutonomousManager.toolLabel(tool))
    end
    return g_i18n:getText(list.fpNext and "AD_header_nextLineAuto" or "AD_header_lineAuto")
end

-- ------------------------------------------------------------------------------------------------------------
-- (29/11) Automoteur qui coupe lui-même (récolteuse à épinards, arracheuse automotrice : la coupe fait partie du
-- véhicule) : pas de barre à atteler, les lignes « Barre » et « Barre suivante » sont masquées (dessin et clic).
-- ------------------------------------------------------------------------------------------------------------
function ADHarvesterHud.noHeaderNeeded(vehicle)
    return vehicle ~= nil and vehicle.spec_cutter ~= nil
end

local baseIsFpTool = ADPullDownList.isFpTool
function ADPullDownList:isFpTool(vehicle)
    if self.fpHeader and ADHarvesterHud.noHeaderNeeded(vehicle) then
        return false
    end
    return baseIsFpTool(self, vehicle)
end
