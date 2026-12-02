ADHudButton = ADInheritsFrom(ADGenericHudElement)

function ADHudButton:new(posX, posY, width, height, primaryAction, secondaryAction, tertiaryAction, quatenaryAction, fithAction, sixthAction, seventhAction, eightthAction, toolTip, state, visible)
    local o = ADHudButton:create()
    o:init(posX, posY, width, height)
    o.primaryAction = primaryAction
    o.secondaryAction = secondaryAction
    o.tertiaryAction = tertiaryAction
    o.quatenaryAction = quatenaryAction
    o.fithAction = fithAction
    o.sixthAction = sixthAction
    o.seventhAction = seventhAction
    o.eightthAction = eightthAction
    o.toolTip = toolTip
    o.state = state
    o.isVisible = visible

    o.layer = 5

    o.images = o:readImages()

    o.ov = g_overlayManager:createOverlay(o.images[o.state], o.position.x, o.position.y, o.size.width, o.size.height)

    return o
end

function ADHudButton:readImages()
    local images = {}
    local counter = 1

    local path = self.primaryAction
    if self.primaryAction == "input_toggleAutomaticPickupTarget" then
        path = "input_toggleAutomaticUnloadTarget"
    end

    local adTextureConfig = g_overlayManager.textureConfigs["ad_gui"]
    while counter <= 20 do
        -- we can't exit early here, because we have gaps e.g. input_startHelper
        local sliceId = path .. "_" .. counter
        if adTextureConfig.slices[sliceId] ~= nil then
            images[counter] = "ad_gui." .. sliceId
        end
        counter = counter + 1
    end
    return images
end

function ADHudButton:onDraw(vehicle, uiScale)
    self:updateState(vehicle)
    if self.isVisible then
        self.ov:render()
    end
end

function ADHudButton:updateState(vehicle)
    local newState = self:getNewState(vehicle)
    self.ov:setSliceId(self.images[newState])
    self.state = newState
end

-- (16/11) icône du mode Autonome selon la machine : 1re image (blanche, à l'arrêt) de input_silomode_N, la jaune
-- (en marche) est la suivante ; slices dans textures/ad_gui.xml
ADHudButton.HARVESTER_ICON = { combine = 13, chopper = 15, root = 17, vine = 19 } -- (02/12) vine : vendangeuse
ADHudButton.ROOT_CROP_WORDS = { "BEET", "POTATO" } -- catégories de la boutique des récolteuses (betteraves, pommes de terre)

-- « combine » (moissonneuse), « chopper » (ensileuse), « root » (récolteuse), « vine » (vendangeuse) ou false ; gardé sur le véhicule
function ADHudButton.harvesterIcon(vehicle)
    if vehicle.fpHarvesterIcon ~= nil then
        -- (02/12) machine sans icône : la coupe de vigne peut être attelée après coup, revue toutes les 5 s
        local now = g_time or 0
        if vehicle.fpHarvesterIcon ~= false or now < (vehicle.fpHarvesterIconT or 0) then
            return vehicle.fpHarvesterIcon
        end
        vehicle.fpHarvesterIconT = now + 5000
        if not (ADFieldWorkMode ~= nil and ADFieldWorkMode.isStraddle ~= nil and ADFieldWorkMode.isStraddle(vehicle)) then
            return false
        end
        vehicle.fpHarvesterIcon = nil
    end
    local kind = false
    local spec = vehicle.spec_combine
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.isStraddle ~= nil and ADFieldWorkMode.isStraddle(vehicle) then
        -- (02/12) vendangeuse (coupe de vigne du jeu sur la machine ou attelée), voir AutonomousFieldWorkHarvest.lua
        kind = "vine"
    elseif spec ~= nil then
        if (vehicle.ad ~= nil and vehicle.ad.isChopper == true) or spec.isBufferCombine == true then
            kind = "chopper"
        else
            kind = "combine"
            local category = ""
            if g_storeManager ~= nil and vehicle.configFileName ~= nil then
                local ok, item = FarmPilotCall(g_storeManager.getItemByXMLFilename, g_storeManager, vehicle.configFileName)
                if ok and item ~= nil and type(item.categoryName) == "string" then
                    category = string.upper(item.categoryName)
                end
            end
            for _, w in ipairs(ADHudButton.ROOT_CROP_WORDS) do
                if string.find(category, w, 1, true) ~= nil then
                    kind = "root"
                end
            end
            if kind == "combine" and vehicle.getFillUnitSupportedFillTypes ~= nil and spec.fillUnitIndex ~= nil and FillType ~= nil then
                -- catégorie d'un mod : la trémie prend des pommes de terre ou des betteraves
                local ok, types = FarmPilotCall(vehicle.getFillUnitSupportedFillTypes, vehicle, spec.fillUnitIndex)
                if ok and type(types) == "table" and ((FillType.POTATO ~= nil and types[FillType.POTATO]) or (FillType.SUGARBEET ~= nil and types[FillType.SUGARBEET])) then
                    kind = "root"
                end
            end
        end
    end
    if kind then
        print(string.format("[FP-Hud] %s : icone du mode Autonome = %s", tostring(vehicle.getName ~= nil and vehicle:getName() or "?"),
            ({ combine = "moissonneuse", chopper = "ensileuse", root = "recolteuse", vine = "vendangeuse" })[kind]))
    end
    vehicle.fpHarvesterIcon = kind
    return kind
end

function ADHudButton:getNewState(vehicle)
    local newState = self.state
    if self.primaryAction == "input_silomode" then
        if vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_DELIVERTO then
            newState = 2
        elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_PICKUPANDDELIVER then
            newState = 3
        elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_UNLOAD then
            newState = 5
        elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_LOAD then
            newState = 4
        elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_BGA then
            newState = 6
        elseif AutoDrive.MODE_COMPACT ~= nil and vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_COMPACT then
            newState = vehicle.ad.stateModule:isActive() and 10 or 9 -- (16/11) mode « Tassage » : tracteur à lame (jaune en marche)
        elseif AutoDrive.MODE_LOADER ~= nil and vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_LOADER then
            newState = vehicle.ad.stateModule:isActive() and 12 or 11 -- (16/11) mode « Chargeur » : chargeuse « A » (jaune en marche)
        elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_AUTONOMOUS then
            -- FarmPilot : tracteur « A » blanc, jaune quand le chauffeur roule ; (16/11) moissonneuse, ensileuse ou
            -- récolteuse « A » quand le véhicule conduit en est une (voir ADHudButton.harvesterIcon)
            local base = ADHudButton.HARVESTER_ICON[ADHudButton.harvesterIcon(vehicle)] or 7
            newState = vehicle.ad.stateModule:isActive() and base + 1 or base
        else
            newState = 1
        end
    end

    if self.primaryAction == "input_record" then
        if vehicle.ad.stateModule:isInCreationMode() then
            newState = 2
            if vehicle.ad.stateModule:isInDualCreationMode() then
                newState = 3
            end
            if vehicle.ad.stateModule:isInSubPrioCreationMode() then
                newState = 4
            end
            if vehicle.ad.stateModule:isInSubPrioDualCreationMode() then
                newState = 5
            end
            if vehicle.ad.stateModule:isInNormalTwoWayCreationMode() then
                newState = 6
            end
            if vehicle.ad.stateModule:isInDualTwoWayCreationMode() then
                newState = 7
            end
            if vehicle.ad.stateModule:isInSubPrioTwoWayCreationMode() then
                newState = 8
            end
            if vehicle.ad.stateModule:isInSubPrioDualTwoWayCreationMode() then
                newState = 9
            end
        else
            newState = 1
        end
        self.isVisible = AutoDrive.isEditorModeEnabled()
    end

    if self.primaryAction == "input_start_stop" then
        if vehicle.ad.stateModule:isActive() or (ADResumeButton ~= nil and ADResumeButton.helperShown(vehicle)) then -- (15/11) allumé aussi quand Courseplay travaille pour le mode Autonome, voir AutonomousResumeButton.lua
            newState = 2
        else
            newState = 1
        end
    end

    if self.primaryAction == "input_debug" then
        if AutoDrive.isEditorModeEnabled() then
            newState = 2
        else
            newState = 1
        end
    end

    if self.primaryAction == "input_showNeighbor" then
        self.isVisible = AutoDrive.isEditorModeEnabled()

        if vehicle.ad.showSelectedDebugPoint == true then
            newState = 2
        else
            newState = 1
        end
    end

    if self.primaryAction == "input_toggleConnection" then
        self.isVisible = AutoDrive.isEditorModeEnabled()
    end

    if self.primaryAction == "input_nextNeighbor" then
        self.isVisible = AutoDrive.isEditorModeEnabled()
    end

    if self.primaryAction == "input_createMapMarker" then
        self.isVisible = AutoDrive.isEditorModeEnabled()
    end

    if self.primaryAction == "input_routesManager" then
        if (AutoDrive.getSetting("enableRoutesManagerOnDediServer") and g_dedicatedServer ~= nil) or g_dedicatedServer == nil then
            self.isVisible = AutoDrive.isEditorModeEnabled()
        end
    end

    if self.primaryAction == "input_removeWaypoint" then
        self.isVisible = AutoDrive.isEditorModeEnabled()
    end

    if self.primaryAction == "input_editMapMarker" then
        self.isVisible = AutoDrive.isEditorModeEnabled()
    end

    if self.primaryAction == "input_removeMapMarker" then
        self.isVisible = AutoDrive.isEditorModeEnabled()
    end

    if self.primaryAction == "input_parkVehicle" then
        local actualParkDestination = vehicle.ad.stateModule:getParkDestinationAtJobFinished()

        if actualParkDestination >= 1 then
            newState = 1
        else
            newState = 2
        end
    end

    if self.primaryAction == "input_startHelper" then
        local usedHelper = vehicle.ad.stateModule:getUsedHelper()
        if vehicle.ad.stateModule:getStartHelper() then
            newState = usedHelper * 2
        else
            newState = (usedHelper * 2) - 1
        end
        self.isVisible = (not AutoDrive.isEditorModeEnabled()) or (AutoDrive.getSetting("wideHUD") and AutoDrive.getSetting("addSettingsToHUD"))
        -- FarmPilot : caché en mode Autonome (Courseplay y est lancé d'office), remplacé par « Parcours Autonome »
        self.isVisible = self.isVisible and vehicle.ad.stateModule:getHudMode() ~= AutoDrive.MODE_AUTONOMOUS
    end

    if self.primaryAction == "input_autonomousCourses" then
        if self.fpFallback then
            -- bouton de secours (ligne « Champ suivant ») : seulement si le HUD n'a pas de case Courseplay
            local inSlot = AutoDrive.Hud ~= nil and AutoDrive.Hud.fpAutonomousInSlot == true
            self.isVisible = vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_AUTONOMOUS and not inSlot
        else
            -- dans la case du bouton Courseplay : mêmes règles d'affichage que lui (case partagée avec l'éditeur)
            self.isVisible = vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_AUTONOMOUS
                and ((not AutoDrive.isEditorModeEnabled()) or (AutoDrive.getSetting("wideHUD") and AutoDrive.getSetting("addSettingsToHUD")))
        end
        -- (1.3.8.9) parcours de l'autre mod : bouton masqué s'il n'est pas chargé
        self.isVisible = self.isVisible and ADFieldWorkMode ~= nil and ADFieldWorkMode.cpInstalled() == true
    end

    if self.fpDeliverGear then
        -- (30/11) roue unique « Charger et livrer » : rien d'autre à calculer, voir DeliverJobs.lua (hudIconState)
        if ADDeliverJobs == nil or ADDeliverJobs.hudIconState == nil then
            self.isVisible = false
            return 1
        end
        return ADDeliverJobs.hudIconState(self, vehicle, 1)
    end
    if self.primaryAction == "input_fpSeederSettings" and self.fpFront then
        -- (1.3.8.3) ligne « Outil avant » : visible seulement si l'outil avant a une cuve à remplir
        local okF, st = FarmPilotCall(ADSeederManager.frontStatus, vehicle, self.fpNext == true)
        st = okF and st or "none"
        self.isVisible = st ~= "none"
        return st == "ok" and 2 or 1
    end
    if self.primaryAction == "input_fpSeederSettings" then
        -- (08/11) roue dentée du semoir : visible seulement si la ligne a un semoir ; 1 = à régler, 2 = validé
        local okS, status = FarmPilotCall(ADSeederManager.status, vehicle, self.fpNext == true)
        status = okS and status or "none"
        if ADSprayerManager ~= nil then status, self.toolTip = ADSprayerManager.hudGear(vehicle, self.fpNext == true, status) end -- épandeur / pulvé : même roue dentée, voir SprayerManager.lua
        if ADBaleLoaderManager ~= nil then status, self.toolTip = ADBaleLoaderManager.hudGear(vehicle, self.fpNext == true, status, self.toolTip) end -- remorque à balles : même roue dentée, voir BaleLoaderManager.lua
        if ADBalerManager ~= nil and ADBalerManager.hudGear ~= nil then status, self.toolTip = ADBalerManager.hudGear(vehicle, self.fpNext == true, status, self.toolTip) end -- (15/11) presse : même roue dentée (zone de recharge), voir BalerManager.lua
        if self.fpTrailer and ADTrailerSwap ~= nil then status, self.toolTip = ADTrailerSwap.hudGear(vehicle) end
        if self.fpTrailer and ADDeliverJobs ~= nil and ADDeliverJobs.gearShown(vehicle) then status, self.toolTip = ADDeliverJobs.hudGear(vehicle) end -- Chargement et livraison : roue « Charger et livrer » autonome (les places des remorques sont dedans), voir DeliverJobs.lua -- ligne « Remorque » : échange de bennes, voir TrailerSwap.lua
        if not self.fpTrailer and not self.fpNext and ADHeaderFlow ~= nil then status, self.toolTip = ADHeaderFlow.hudGear(vehicle, status, self.toolTip) end -- moissonneuse : véhicule de la remorque porte-barre, voir AutonomousHeader.lua
        if not self.fpTrailer and not self.fpNext and ADSiloJob ~= nil then local okS2, st2, tt2 = FarmPilotCall(ADSiloJob.hudGear, vehicle, status, self.toolTip) if okS2 then status, self.toolTip = st2, tt2 end end -- (16/11) Conduire vers : roue « Tassage du silo », voir SiloCompactorTask.lua
        self.isVisible = status ~= "none"
        newState = status == "ok" and 2 or 1
    end

    if self.primaryAction == "input_fpGroundPlan" and FPRouteDraw ~= nil then newState = FPRouteDraw.hudState(self, vehicle) end -- (18/11) bouton « Plan au sol », voir FieldPlan/FieldPlanRouteView.lua
    if self.primaryAction == "input_fpPlanSettings" then self.isVisible = ADFieldPlanGui ~= nil and ADFieldPlanGui.gearShown(vehicle) newState = 1 if self.isVisible and ADFieldPlanGui.needsTool(vehicle) then newState = 2 end self.toolTip = newState == 2 and "gui_fpPlan_tooltipNoTool" or "gui_fpPlan_tooltip" end -- (17/11) roue dentée « Plan du champ » (ligne Champ du mode Autonome), voir Gui/FieldPlanGUI.lua

    if self.primaryAction == "input_bunkerUnloadType" then
        if vehicle.ad.stateModule:getBunkerUnloadTypeIsTrigger() then
            newState = 1
        else
            newState = 2
        end
    end

    if self.primaryAction == "input_toggleAutomaticUnloadTarget" then
        self.isVisible = (vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_PICKUPANDDELIVER or vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_UNLOAD or vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_LOAD)

        if vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_LOAD then            
            if vehicle.ad.stateModule:getAutomaticPickupTarget() then
                newState = 5
            else
                newState = 4
            end
        elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_PICKUPANDDELIVER then
            if vehicle.ad.stateModule:getAutomaticUnloadTarget() then
                newState = 3
            else
                newState = 2
            end
        elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_UNLOAD then
            newState = 2
        end
    end

    if self.primaryAction == "input_toggleAutomaticPickupTarget" then
        if ADFieldPlanGui ~= nil then self.isVisible = not ADFieldPlanGui.gearShown(vehicle) end -- (17/11) mode Autonome : la roue dentée « Plan du champ » prend cette case, voir Gui/FieldPlanGUI.lua
        if vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_LOAD
            or vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_UNLOAD
            or vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_DRIVETO
            or vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_COMPACT -- (16/11) mode « Tassage » : marqueur devant la ligne Silo
            or (AutoDrive.MODE_LOADER ~= nil and vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_LOADER) -- (16/11) mode « Chargeur » : marqueur devant « Prendre »
            then
            newState = 1
        elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_PICKUPANDDELIVER then
            if vehicle.ad.stateModule:getAutomaticPickupTarget() then
                newState = 5
            else
                newState = 4
            end
        elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_DELIVERTO then
            if vehicle.ad.stateModule:getAutomaticUnloadTarget() then
                newState = 3
            else
                newState = 2
            end
        end
    end

    if self.primaryAction == "input_toggleLoadByFillLevel" then
        self.isVisible = vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_LOAD or vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_PICKUPANDDELIVER
        if vehicle.ad.hasAL and #vehicle.ad.stateModule:getSelectedFillTypes() > 1 then
            newState = 3
        elseif #vehicle.ad.stateModule:getSelectedFillTypes() <= 1 then
            newState = 1
        elseif vehicle.ad.stateModule:getLoadByFillLevel() then
            newState = 2
        else
            newState = 3
        end
    end
    if ADDeliverJobs ~= nil and ADDeliverJobs.hudIconState ~= nil then newState = ADDeliverJobs.hudIconState(self, vehicle, newState) end -- Chargement et livraison : icônes marqueur des lignes Charger / Livrer / Attente, voir DeliverJobs.lua

    return newState
end

function ADHudButton:act(vehicle, posX, posY, isDown, isUp, button)
    if self.isVisible then
        vehicle.ad.sToolTip = self.toolTip
        vehicle.ad.nToolTipWait = 5
        vehicle.ad.sToolTipInfo = nil
        vehicle.ad.toolTipIsSetting = false

        if self.primaryAction == "input_parkVehicle" then
            local actualParkDestination = vehicle.ad.stateModule:getParkDestinationAtJobFinished()
            if actualParkDestination >= 1 and ADGraphManager:getMapMarkerById(actualParkDestination) ~= nil then
                vehicle.ad.sToolTipInfo = ADGraphManager:getMapMarkerById(actualParkDestination).name
            end

        end

        if (self.fpDeliverWait or self.primaryAction == "input_toggleAutomaticUnloadTarget" or self.primaryAction == "input_toggleAutomaticPickupTarget") and ADDeliverJobs ~= nil and ADDeliverJobs.hudOn(vehicle) then return ADDeliverJobs.onGear(vehicle, button, isDown, isUp) end -- Chargement et livraison : clic = fenêtre « Charger et livrer », voir DeliverJobs.lua
        if self.primaryAction == "input_toggleAutomaticUnloadTarget" or self.primaryAction == "input_toggleAutomaticPickupTarget" then
            self:actOnIcons(vehicle, posX, posY, isDown, isUp, button)
            return
        end

        if self.primaryAction == "input_fpGroundPlan" and FPRouteDraw ~= nil then return FPRouteDraw.onHudClick(vehicle, button, isDown, isUp) end -- (18/11) plan au sol : clic gauche affiché/caché, clic droit plan entier, voir FieldPlan/FieldPlanRouteView.lua
        if self.primaryAction == "input_fpPlanSettings" and ADFieldPlanGui ~= nil then return ADFieldPlanGui.onGear(vehicle, button, isDown, isUp) end -- (17/11) fenêtre « Plan du champ », voir Gui/FieldPlanGUI.lua

        if self.primaryAction == "input_fpSeederSettings" and self.fpFront then
            -- (1.3.8.3) ligne « Outil avant » : réglages de la cuve frontale (produit, point de remplissage)
            if button == 1 and isUp then
                AutoDrive.onOpenSeederSettings(vehicle, self.fpNext == true, true)
                return true
            end
            if button > 0 and button < 4 and isDown then
                return true, true
            end
            return false
        end
        if self.primaryAction == "input_fpSeederSettings" then
            -- (08/11) fenêtre « Réglages du semoir » pour la ligne de cette roue dentée
            if self.fpDeliverGear then if ADDeliverJobs ~= nil and ADDeliverJobs.gearShown(vehicle) then return ADDeliverJobs.onGear(vehicle, button, isDown, isUp) end return false end -- (30/11) roue unique de la ligne Charger
            if self.fpTrailer and ADDeliverJobs ~= nil and ADDeliverJobs.gearShown(vehicle) then return ADDeliverJobs.onGear(vehicle, button, isDown, isUp) end -- Chargement et livraison : fenêtre « Charger et livrer », voir DeliverJobs.lua
            if self.fpTrailer and ADTrailerSwap ~= nil then return ADTrailerSwap.onGear(vehicle, button, isDown, isUp) end -- ligne « Remorque » : fenêtre « Échange de bennes », voir TrailerSwap.lua
            if not self.fpTrailer and not self.fpNext and ADHeaderFlow ~= nil and ADHeaderFlow.gearShown(vehicle) then return ADHeaderFlow.onGear(vehicle, button, isDown, isUp) end -- moissonneuse : fenêtre « Transport de la barre », voir AutonomousHeader.lua
            if not self.fpTrailer and not self.fpNext and ADSiloJob ~= nil and ADSiloJob.gearShown(vehicle) then return ADSiloJob.onGear(vehicle, button, isDown, isUp) end -- (16/11) fenêtre « Tassage du silo », voir SiloCompactorTask.lua
            if button == 1 and isUp then
                AutoDrive.onOpenSeederSettings(vehicle, self.fpNext == true)
                return true
            end
            if button > 0 and button < 4 and isDown then
                return true, true
            end
            return false
        end

        if button == 1 and isUp and not AutoDrive.leftLSHIFTmodifierKeyPressed and not AutoDrive.leftCTRLmodifierKeyPressed then
            ADInputManager:onInputCall(vehicle, self.primaryAction)
            return true
        elseif (button == 3 or button == 2) and isUp and not AutoDrive.leftLSHIFTmodifierKeyPressed and not AutoDrive.leftCTRLmodifierKeyPressed then
            ADInputManager:onInputCall(vehicle, self.secondaryAction)
            return true
        elseif button == 1 and isUp and AutoDrive.leftLSHIFTmodifierKeyPressed and not AutoDrive.leftCTRLmodifierKeyPressed then
            ADInputManager:onInputCall(vehicle, self.tertiaryAction)
            return true
        elseif (button == 3 or button == 2) and isUp and AutoDrive.leftLSHIFTmodifierKeyPressed and not AutoDrive.leftCTRLmodifierKeyPressed then
            ADInputManager:onInputCall(vehicle, self.quatenaryAction)
            return true
        elseif button == 1 and isUp and not AutoDrive.leftLSHIFTmodifierKeyPressed and AutoDrive.leftCTRLmodifierKeyPressed then
            ADInputManager:onInputCall(vehicle, self.fithAction)
            return true
        elseif (button == 3 or button == 2) and isUp and not AutoDrive.leftLSHIFTmodifierKeyPressed and AutoDrive.leftCTRLmodifierKeyPressed then
            ADInputManager:onInputCall(vehicle, self.sixthAction)
            return true
        elseif button == 1 and isUp and AutoDrive.leftLSHIFTmodifierKeyPressed and AutoDrive.leftCTRLmodifierKeyPressed then
            ADInputManager:onInputCall(vehicle, self.seventhAction)
            return true
        elseif (button == 3 or button == 2) and isUp and AutoDrive.leftLSHIFTmodifierKeyPressed and AutoDrive.leftCTRLmodifierKeyPressed then
            ADInputManager:onInputCall(vehicle, self.eightthAction)
            return true
        end

        if button > 0 and button < 4 and isDown then
            return true, true
        end
    end

    return false
end

function ADHudButton:actOnIcons(vehicle, posX, posY, isDown, isUp, button)
    if button == 1 and isUp and not AutoDrive.leftLSHIFTmodifierKeyPressed then
        if self.primaryAction == "input_toggleAutomaticUnloadTarget" then
            if vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_PICKUPANDDELIVER then
                ADInputManager:onInputCall(vehicle, self.primaryAction)
            elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_LOAD then
                ADInputManager:onInputCall(vehicle, "input_toggleAutomaticPickupTarget")
            end
        end

        if self.primaryAction == "input_toggleAutomaticPickupTarget" then
            if vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_PICKUPANDDELIVER then
                ADInputManager:onInputCall(vehicle, self.primaryAction)
            elseif vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_UNLOAD then
                ADInputManager:onInputCall(vehicle, "input_toggleAutomaticUnloadTarget")
            end
        end

        return true
    end

    return false
end
