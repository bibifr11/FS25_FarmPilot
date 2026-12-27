-- [morceau] Create : contenu des listes. Suite de PullDownList.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADPullDownList = nil end -- [morceau]

-- FarmPilot mode Autonome : la 2e liste (destination de déchargement des autres modes) devient « Champ suivant »
function ADPullDownList:isFpNextField(vehicle)
    return self.type == ADPullDownList.TYPE_UNLOAD and vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil
        and vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_AUTONOMOUS and vehicle.ad.stateModule.getFpNextField ~= nil
end

-- FarmPilot mode Autonome : la 3e liste (types de produit des autres modes) devient « Outil » à aller atteler
-- Chargement et livraison : ligne du produit devenue « Attente » (voir DeliverJobs.lua)
function ADPullDownList:fpDeliverRow(vehicle)
    return self.type == ADPullDownList.TYPE_FILLTYPE and not self.fpTrailer and not self.fpNext and not self.fpFront and not self.fpHeader and ADDeliverJobs ~= nil and ADDeliverJobs.hudOn(vehicle)
end

-- (29/11) Chargement et livraison : lignes Charger / Livrer / Attente fixes (réglées par la roue dentée, le clic
-- ouvre sa fenêtre, voir act) : pas de flèche de menu déroulant
function ADPullDownList:fpDeliverFixed(vehicle)
    return self:fpDeliverRow(vehicle) or (self.type ~= ADPullDownList.TYPE_FILLTYPE and ADDeliverJobs ~= nil and ADDeliverJobs.hudOn(vehicle))
end

-- modes avec benne : ligne « Outil avant » réduite à « aucun / Masse auto », voir Modes/MassAutoModes.lua
function ADPullDownList:fpModesFront(vehicle)
    return self.fpFront == true and not self.fpNext and not self.fpHeader and ADMassAutoModes ~= nil and ADMassAutoModes.rowOn(vehicle)
end

function ADPullDownList:isFpTool(vehicle)
    if self.fpTrailer then
        -- (09/11) ligne « Remorque » des modes avec benne : même liste, remorques dételées, voir TrailerHitch.lua
        return ADTrailerHitch ~= nil and ADTrailerHitch.isTrailerMode(vehicle)
    end
    if self:fpModesFront(vehicle) then
        return true
    end
    return self.type == ADPullDownList.TYPE_FILLTYPE and vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil
        and vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_AUTONOMOUS and vehicle.ad.stateModule.getFpTool ~= nil
end

-- (07/11) 4e ligne « Outil suivant » (fpNext, mode Autonome seulement) : même liste, pour le champ suivant
function ADPullDownList:fpGetTool(vehicle)
    if self.fpTrailer then
        return vehicle.ad.stateModule.getFpTrailer ~= nil and vehicle.ad.stateModule:getFpTrailer() or nil
    end
    if self.fpFront then
        if self:fpModesFront(vehicle) then
            return nil -- modes avec benne : pas d'outil avant à aller atteler, seulement « Masse auto »
        end
        -- (10/11) lignes « Outil avant » / « Outil avant suivant », voir AutonomousManagerFront.lua
        if vehicle.ad.stateModule.getFpFrontTool == nil then
            return nil
        end
        return self.fpNext and vehicle.ad.stateModule:getFpNextFrontTool() or (not self.fpNext and vehicle.ad.stateModule:getFpFrontTool()) or nil
    end
    if self.fpNext then
        return vehicle.ad.stateModule.getFpNextTool ~= nil and vehicle.ad.stateModule:getFpNextTool() or nil
    end
    return vehicle.ad.stateModule:getFpTool()
end

-- (17/11) ligne « Outil avant » d'un tracteur : dernier choix « Masse auto » (la masse suit le poids de l'outil, voir
-- Modes/AutonomousMassAuto.lua)
function ADPullDownList:fpMassAutoRow(vehicle)
    return self.fpFront and not self.fpNext and not self.fpHeader and not self.fpTrailer and ADMassAuto ~= nil
        and vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule.getFpFrontAuto ~= nil
        and not (ADHeaderFlow ~= nil and ADHeaderFlow.isCombine ~= nil and ADHeaderFlow.isCombine(vehicle))
end

function ADPullDownList:fpMassAutoOn(vehicle)
    return self:fpMassAutoRow(vehicle) and vehicle.ad.stateModule:getFpFrontAuto()
end

-- outils possédés dételés qui s'attellent à l'arrière de ce tracteur ; 1re ligne : celui attelé (rien à atteler),
-- pour l'outil suivant : le même
function ADPullDownList:createSelection_FpTool(vehicle)
    local ok, list
    if self.fpTrailer then
        ok, list = FarmPilotCall(ADTrailerHitch.fetchableTrailers, vehicle)
        if ok and ADLoadPoint ~= nil then local okF, fit = FarmPilotCall(ADLoadPoint.trailerOptions, vehicle); if okF and fit ~= nil then list = fit end end -- remorques adaptées seulement, voir HudLoadPoint.lua
    elseif self:fpModesFront(vehicle) then
        ok, list = true, {}
    elseif self.fpFront then
        ok, list = FarmPilotCall(ADAutonomousManager.fetchableFrontTools, vehicle)
    else
        ok, list = FarmPilotCall(ADAutonomousManager.fetchableTools, vehicle)
    end
    if not ok then
        list = {}
    end
    self.fpToolList = {}
    self.options = {}
    self.options[1] = {}
    self.options[1][1] = {displayName = g_i18n:getText(self.fpHeader and "AD_header_listAuto" or (self.fpTrailer and ADTrailerHitch.key(vehicle, "AD_trailer_listNone") or (self.fpNext and "AD_autonomous_nextToolListNone" or "AD_autonomous_toolListNone"))), returnValue = 0} -- fpHeader : lignes « Barre », voir HudHarvester.lua
    for i, e in ipairs(list) do
        self.fpToolList[i] = e
        self.options[1][i + 1] = {displayName = e.name, returnValue = i}
    end
    if self:fpMassAutoRow(vehicle) then
        self.options[1][#list + 2] = {displayName = g_i18n:getText("AD_autonomous_massAuto"), returnValue = -1} -- (17/11) « Masse auto »
    end
    self.fpToolOptions = true
end

-- retour aux types de produit après le mode Autonome
function ADPullDownList:restoreFillTypeOptions()
    if self.fpToolOptions then
        self.fpToolOptions = nil
        self.fpToolList = nil
        self:createSelection_FillType()
        self:sortFillTypes()
    end
end

function ADPullDownList:createSelection()
    self.fakeGroupIDs = {}
    self.fakeGroupIDs[1] = 1
    if self.type == ADPullDownList.TYPE_TARGET then
        self:createSelection_Target()
        self:sortCurrentItems()
    elseif self.type == ADPullDownList.TYPE_UNLOAD then
        self:createSelection_Target()
        self:sortCurrentItems()
    elseif self.type == ADPullDownList.TYPE_FILLTYPE then
        self:createSelection_FillType()
        self:sortFillTypes()
    end

end

function ADPullDownList:createSelection_Target()
    local useFolders = AutoDrive.getSetting("useFolders")

    self.options = {}
    if useFolders then
        self:sortGroups()
    else
        self.options[1] = {}
    end

    if #self.options == 0 then
        self.options[1] = {}
    end

    for markerID, marker in pairs(ADGraphManager:getMapMarkers()) do
        if useFolders then
            table.insert(self.options[self.groups[marker.group]], {displayName = marker.name, returnValue = markerID})
        else
            table.insert(self.options[1], {displayName = marker.name, returnValue = markerID})
        end
    end
end

function ADPullDownList:sortGroups()
    self.options = {}

    local sort_func = function(a, b)
        a = string.lower(tostring(a))
        b = string.lower(tostring(b))
        local patt = "^(.-)%s*(%d+)$"
        local _, _, col1, num1 = a:find(patt)
        local _, _, col2, num2 = b:find(patt)
        if (col1 and col2) and col1 == col2 then
            return tonumber(num1) < tonumber(num2)
        end
        return a < b
    end

    local inverseTable = {}
    for groupName, groupID in pairs(ADGraphManager:getGroups()) do
        inverseTable[groupID] = groupName
    end

    table.sort(inverseTable, sort_func)

    self.options[1] = {}
    self.groups = {}
    self.groups["All"] = 1
    self.fakeGroupIDs = {}
    self.fakeGroupIDs[1] = 1

    local i = 2
    for _, groupName in pairs(inverseTable) do
        if groupName ~= "All" then
            self.options[i] = {}
            self.groups[groupName] = i
            self.fakeGroupIDs[i] = ADGraphManager:getGroupByName(groupName)
            i = i + 1
        end
    end
end

function ADPullDownList:createSelection_FillType()
    local supportedFillTypes = nil
    self.autoLoadFillTypes = nil
	local vehicle = AutoDrive.getADFocusVehicle()

    if vehicle ~= nil then
        local trailers, _ = AutoDrive.getAllUnits(vehicle)
        if trailers then
            for _, trailer in ipairs(trailers) do
                if AutoDrive:hasAL(trailer) then
                    local alFillTypes = AutoDrive:getALFillTypes(trailer)
                    if alFillTypes ~= nil and #alFillTypes > 0 then
                        -- self.autoLoadFillTypes is either nil or it contains items. It is never empty.
                        self.autoLoadFillTypes = alFillTypes
                        break
                    end
                end
            end
        end
        if self.autoLoadFillTypes == nil then
            supportedFillTypes = AutoDrive.getValidSupportedFillTypes(vehicle)
            if ADLoadPoint ~= nil then supportedFillTypes = ADLoadPoint.fillTypeOptions(vehicle) or supportedFillTypes end -- produits du point de chargement, voir HudLoadPoint.lua
        end
    end

    self.options = {}
    self.options[1] = {}
    local fillTypeIndex = 1
    local itemListIndex = 1
    local lastIndexReached = false
    self.options[1][itemListIndex] = {displayName = "", returnValue = 0} -- default empty list
    if self.autoLoadFillTypes ~= nil then
        -- AutoLoad
        self.options[1][itemListIndex] = {displayName = g_i18n:getText("gui_ad_Text_all"), returnValue = AutoDrive.UAL_FILLTYPE_ALL}
        -- AutoDrive.UAL_FILLTYPE_ALL is for all fillTypes in UAL
        -- 1st entry in list is key for all filltypes
        itemListIndex = itemListIndex + 1
        for _, fillType in ipairs(self.autoLoadFillTypes) do
            self.options[1][itemListIndex] = {displayName = fillType.fillTypeName, returnValue = fillType.fillTypeID}
            itemListIndex = itemListIndex + 1
        end
    else
        while not lastIndexReached do
            if g_fillTypeManager:getFillTypeByIndex(fillTypeIndex) ~= nil then
                if (not AutoDriveHud:has_value(AutoDrive.ItemFilterList, fillTypeIndex)) and (supportedFillTypes == nil or table.contains(supportedFillTypes, fillTypeIndex)) then
                    self.options[1][itemListIndex] = {displayName = g_fillTypeManager:getFillTypeByIndex(fillTypeIndex).title, returnValue = fillTypeIndex}
                    itemListIndex = itemListIndex + 1
                end
            else
                lastIndexReached = true
            end
            fillTypeIndex = fillTypeIndex + 1
        end
    end
end

function ADPullDownList:getNewState(vehicle)
    local newState = self.state
    local newSelection = self.selected
    if self.type == ADPullDownList.TYPE_TARGET then
        self:getNewState_Target(vehicle)
    elseif self.type == ADPullDownList.TYPE_UNLOAD then
        self:getNewState_Unload(vehicle)
    elseif self.type == ADPullDownList.TYPE_FILLTYPE then
        self:getNewState_FillType(vehicle)
    end

    return newState, newSelection
end

function ADPullDownList:getNewState_Target(vehicle)
    local newState = self.state
    local newSelection = self.selected
    if self.state == ADPullDownList.STATE_COLLAPSED then
        local markerSelected = vehicle.ad.stateModule:getFirstMarkerId()
        if markerSelected ~= nil and markerSelected >= 1 and ADGraphManager:getMapMarkerById(markerSelected) ~= nil then
            self.text = ADGraphManager:getMapMarkerById(markerSelected).name
        else
            self.text = ""
        end
        if ADStateModule ~= nil and ADStateModule.fieldLineText ~= nil then self.text = ADStateModule.fieldLineText(vehicle) or self.text end
        if ADDeliverJobs ~= nil and ADDeliverJobs.hudRowText ~= nil then self.text = ADDeliverJobs.hudRowText(vehicle, "load") or self.text end -- Chargement et livraison : « Charger : … », voir DeliverJobs.lua -- (14/11) garé après son dernier champ : « Champ : aucun », voir StateModuleFieldClear.lua
    end
    return newState, newSelection
end

function ADPullDownList:getNewState_Unload(vehicle)
    local newState = self.state
    local newSelection = self.selected
    if self.state == ADPullDownList.STATE_COLLAPSED and self:isFpNextField(vehicle) then
        local nextField = vehicle.ad.stateModule:getFpNextField()
        if nextField ~= nil then
            self.text = string.format(g_i18n:getText("AD_autonomous_nextField"), nextField.name)
        else
            self.text = g_i18n:getText("AD_autonomous_nextFieldNone")
        end
    elseif self.state == ADPullDownList.STATE_COLLAPSED then
        local markerSelected = vehicle.ad.stateModule:getSecondMarker()
        if markerSelected ~= nil then
            self.text = markerSelected.name
        else
            self.text = ""
        end
        if ADDeliverJobs ~= nil and ADDeliverJobs.hudRowText ~= nil then self.text = ADDeliverJobs.hudRowText(vehicle, "deliver") or self.text end -- Chargement et livraison : « Livrer : … », voir DeliverJobs.lua
    end
    return newState, newSelection
end

function ADPullDownList:getNewState_FillType(vehicle)
    local newState = self.state
    local newSelection = self.selected
    if self:fpDeliverRow(vehicle) then -- Chargement et livraison : « Attente : … », voir DeliverJobs.lua
        if self.state == ADPullDownList.STATE_COLLAPSED then self.text = ADDeliverJobs.hudRowText(vehicle, "wait") or self.text end
        return newState, newSelection
    end
    if self:isFpTool(vehicle) then
        if self.state == ADPullDownList.STATE_COLLAPSED and self.fpTrailer then
            local trailer = self:fpGetTool(vehicle)
            self.text = trailer ~= nil and string.format(g_i18n:getText(ADTrailerHitch.key(vehicle, "AD_trailer_row")), ADTrailerHitch.label(trailer)) or g_i18n:getText(ADTrailerHitch.key(vehicle, "AD_trailer_rowNone")) -- (15/11) Conduire : « Atteler : ... »
            if ADLoadPoint ~= nil then self.text = ADLoadPoint.trailerRowText(vehicle) or self.text end -- remorque adaptée aux produits choisis, voir HudLoadPoint.lua
        elseif self.state == ADPullDownList.STATE_COLLAPSED and self.fpHeader and ADHarvesterHud ~= nil then
            self.text = ADHarvesterHud.collapsedText(self, vehicle) -- lignes « Barre » (moissonneuse, ensileuse), voir HudHarvester.lua
        elseif self.state == ADPullDownList.STATE_COLLAPSED and self.fpFront then
            local tool = self:fpGetTool(vehicle)
            if self:fpMassAutoOn(vehicle) then
                self.text = string.format(g_i18n:getText("AD_autonomous_frontTool"), g_i18n:getText("AD_autonomous_massAuto")) -- (17/11) « Masse auto »
            elseif tool ~= nil then
                local okL, label = FarmPilotCall(ADAutonomousManager.frontLabel, tool)
                self.text = string.format(g_i18n:getText(self.fpNext and "AD_autonomous_nextFrontTool" or "AD_autonomous_frontTool"), okL and label or ADAutonomousManager.toolLabel(tool))
            else
                self.text = g_i18n:getText(self.fpNext and "AD_autonomous_nextFrontToolNone" or "AD_autonomous_frontToolNone")
            end
        elseif self.state == ADPullDownList.STATE_COLLAPSED then
            local tool = self:fpGetTool(vehicle)
            if tool ~= nil then
                local okL, label = FarmPilotCall(ADAutonomousManager.toolShortLabel, tool)
                self.text = string.format(g_i18n:getText(self.fpNext and "AD_autonomous_nextTool" or "AD_autonomous_tool"), okL and label or ADAutonomousManager.toolLabel(tool))
            else
                self.text = g_i18n:getText(self.fpNext and "AD_autonomous_nextToolNone" or "AD_autonomous_toolNone")
            end
        end
        return newState, newSelection
    end
    self:restoreFillTypeOptions()
    if self.state == ADPullDownList.STATE_COLLAPSED then
        if self.autoLoadFillTypes ~= nil then
            local currentFillTypeID = vehicle.ad.stateModule:getFillType()
            if currentFillTypeID == AutoDrive.UAL_FILLTYPE_ALL then
                self.text = self.options[1][1].displayName -- first item in list is for all fillTypes in UAL
            else
                self.text = g_fillTypeManager:getFillTypeTitleByIndex(currentFillTypeID) or ""
            end
        else
            local fillType = g_fillTypeManager:getFillTypeByIndex(vehicle.ad.stateModule:getFillType())
            if fillType and vehicle.ad.stateModule:getFillType() ~= g_fillTypeManager:getFillTypeIndexByName('UNKNOWN') then
                self.text = fillType.title
            else
                self.text = ""
            end
        end
    end
    return newState, newSelection
end
