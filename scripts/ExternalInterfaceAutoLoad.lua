-- [morceau] AutoLoad : chargement automatique (AL). Suite de ExternalInterface.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.

-- Autoloader
function AutoDrive:hasAL(object)
    if object == nil then
        return false
    end
    local ret = false
    ret = ret or (object.spec_aPalletAutoLoader ~= nil and object.spec_aPalletAutoLoader.loadArea ~= nil and object.spec_aPalletAutoLoader.loadArea["baseNode"] ~= nil)
    if object.spec_universalAutoload ~= nil then
        local rootVehicle = object.getRootVehicle and object:getRootVehicle()
        if rootVehicle and not rootVehicle.spec_locomotive then
            ret = ret or (object.spec_universalAutoload.isAutoloadAvailable and not object.spec_universalAutoload.autoloadDisabled)
        end
    end
    return ret
end

function AutoDrive:setALDelay(vehicle)
    if not vehicle then
        return
    end
    local trailers, trailerCount = AutoDrive.getAllUnits(vehicle)
    local hasAL = false
    if trailers and trailerCount > 0 then
        for _, trailer in pairs(trailers) do
            hasAL = hasAL or AutoDrive:hasAL(trailer)
        end
    end
    if vehicle.ad == nil then
        vehicle.ad = {}
    end
    if hasAL then
        vehicle.ad.ALDelayStartTime = g_time
    else
        vehicle.ad.ALDelayStartTime = 0
    end
end

--[[
    STOPPED = 1,
    RUNNING = 2
]]

function AutoDrive:setALOn(object)
    if not AutoDrive:hasAL(object) then
        return false
    end
    local spec = object.spec_aPalletAutoLoader
    if spec and object.SetLoadingState then
        -- set loading state On
        AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:setALOn SetLoadingState 2")
        object:SetLoadingState(2)
    end
    spec = object.spec_universalAutoload
    if spec and object.ualStartLoad then
        local rootVehicle = object.getRootVehicle and object:getRootVehicle()
        if rootVehicle and rootVehicle.lastSpeedReal < 0.0005 then
            -- loading not possible during movement
            -- set loading state On
            AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:setALOn ualStartLoad")
            if object.ualSetMaterialTypeIndex and object.ualStartLoad then
                local fillTypeID = rootVehicle.ad.stateModule:getFillType()
                object:ualSetMaterialTypeIndex(fillTypeID)
                -- need to set the fillType before ualStartLoad as it resets always to ALL
                object:ualStartLoad()
            end
        end
    end
end

function AutoDrive:setALOff(object)
    if not AutoDrive:hasAL(object) then
        return false
    end

    local spec = object.spec_aPalletAutoLoader
    if spec and object.SetLoadingState then
        -- set loading state off
        AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:setALOff SetLoadingState 1")
        object:SetLoadingState(1)
    end
    local spec = object.spec_universalAutoload
    if spec and object.ualStopLoad then
        -- set loading state off
        AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:setALOff ualStopLoad")
        if object.ualStopLoad then
            object:ualStopLoad()
        end
    end
end

function AutoDrive.activateALTrailers(vehicle, trailers)
    if vehicle == nil or trailers == nil then
        return false
    end
    AutoDrive.debugPrint(vehicle, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:activateALTrailers")
    if #trailers > 0 then
        for _, trailer in ipairs(trailers) do
            AutoDrive:setALOn(trailer)
        end
    end
end

function AutoDrive.deactivateALTrailers(vehicle, trailers)
    if vehicle == nil or trailers == nil then
        return false
    end
    AutoDrive.debugPrint(vehicle, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:deactivateTrailerAL")
    if #trailers > 0 then
        for _, trailer in ipairs(trailers) do
            AutoDrive:setALOff(trailer)
        end
    end
end

--[[
APalletAutoLoaderTipsides = {
    LEFT = 1,
    RIGHT = 2,
    MIDDLE = 3,
    BACK = 4
}
    values = {0, 1, 2, 3, 4},
    texts = {"gui_ad_AL_off", "gui_ad_AL_center", "gui_ad_AL_left", "gui_ad_AL_behind", "gui_ad_AL_right"},

]]
-- TODO: unload in rear
function AutoDrive:unloadAL(object)
    if object == nil or not AutoDrive:hasAL(object) then
        return false
    end
    AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL start")
    local rootVehicle = object:getRootVehicle()
    -- spec_aPalletAutoLoader
    local spec = object.spec_aPalletAutoLoader
    if spec and object.SetTipside and object.unloadAll then
        local unloadPositions = {
            3,
            1,
            4,
            2
        }

        local unloadPositionSetting = AutoDrive.getSetting("ALUnload", rootVehicle)
        AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL spec_aPalletAutoLoader unloadPositionSetting %s", tostring(unloadPositionSetting))
        if unloadPositionSetting ~= nil and unloadPositionSetting > 0 then
            local unloadPosition = unloadPositions[unloadPositionSetting]
            AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL spec_aPalletAutoLoader unloadPosition %s", tostring(unloadPosition))
            if unloadPosition ~= nil then
                -- should unload
                AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL spec_aPalletAutoLoader should unload")
                if object.setAllTensionBeltsActive ~= nil then
                    object:setAllTensionBeltsActive(false, false)
                end
                if object.SetTipside and object.unloadAll then
                    AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL spec_aPalletAutoLoader SetTipside unloadPosition %s", tostring(unloadPosition))
                    if unloadPosition > 0 then
                        object:SetTipside(unloadPosition)
                    end
                    -- set loading state off
                    object:unloadAll()
                end
            end
        end
    end
    -- spec_universalAutoload
    local spec = object.spec_universalAutoload
    if spec and object.ualUnload then
        local unloadPositions = {
            "center",
            "left",
            "behind",
            "right"
        }
        local unloadPositionSetting = AutoDrive.getSetting("ALUnload", rootVehicle)
        AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL spec_universalAutoload unloadPositionSetting %s", tostring(unloadPositionSetting))
        if unloadPositionSetting ~= nil and unloadPositionSetting > 0 then
            local unloadPosition = unloadPositions[unloadPositionSetting]
            AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL spec_universalAutoload unloadPosition %s", tostring(unloadPosition))
            if unloadPosition ~= nil and string.len(unloadPosition) > 0 then
                if unloadPositionSetting == 1 then
                    -- center unload - unfasten belts only
                    if object.setAllTensionBeltsActive ~= nil then
                        AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL spec_universalAutoload setAllTensionBeltsActive")
                        object:setAllTensionBeltsActive(false, false)
                    end
                else
                    AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL spec_universalAutoload ualUnload")
                    if object.ualSetUnloadPosition and object.ualUnload then
                        object:ualSetUnloadPosition(unloadPosition)
                        object:ualUnload()
                    end
                end
            end
        end
    end
    AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadAL end")
end

function AutoDrive:unloadALAll(vehicle) -- used by UnloadAtDestinationTask
    if vehicle == nil then
        return false
    end
    local trailers, trailerCount = AutoDrive.getAllUnits(vehicle)
    AutoDrive.debugPrint(vehicle, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:unloadALAll trailerCount %s", tostring(trailerCount))
    if trailers and trailerCount > 0 then
        for i=1, trailerCount do
            AutoDrive:unloadAL(trailers[i])
        end
    end
end

function AutoDrive:getALObjectFillLevels(object) -- used by getIsFillUnitEmpty, getIsFillUnitFull, getObjectFillLevels, getAllFillLevels
    if object == nil then
        Logging.error("[AD] AutoDrive.getALObjectFillLevels object == nil")
        return 0, 0, false, 0
    end
    local rootVehicle = object:getRootVehicle()
    if rootVehicle == nil then
        Logging.error("[AD] AutoDrive.getALObjectFillLevels rootVehicle == nil")
        return 0, 0, false, 0
    end
    AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:getALObjectFillLevels object.spec_aPalletAutoLoader %s object.spec_universalAutoload %s", tostring(object.spec_aPalletAutoLoader), tostring(object.spec_universalAutoload))
    local fillCapacity = 0
    local fillLevel = 0
    local fillFreeCapacity = 0
    if AutoDrive:hasAL(object) then
        if object.spec_aPalletAutoLoader and object.getFillUnitCapacity and object.getFillUnitFillLevel and object.getFillUnitFreeCapacity then
            fillCapacity = object:getFillUnitCapacity()
            fillLevel = object:getFillUnitFillLevel()
            fillFreeCapacity = object:getFillUnitFreeCapacity()
        elseif object.spec_universalAutoload and object.ualGetFillUnitCapacity and object.ualGetFillUnitFillLevel and object.ualGetFillUnitFreeCapacity then
            fillCapacity = object:ualGetFillUnitCapacity()
            fillLevel = object:ualGetFillUnitFillLevel()
            fillFreeCapacity = object:ualGetFillUnitFreeCapacity()
        end
        AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:getALObjectFillLevels fillCapacity %s fillLevel %s fillFreeCapacity %s", tostring(fillCapacity), tostring(fillLevel), tostring(fillFreeCapacity))
    end
    local filledToUnload = AutoDrive.isUnloadFillLevelReached(rootVehicle, fillLevel, fillFreeCapacity, fillCapacity)
    AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:getALObjectFillLevels filledToUnload %s ", tostring(filledToUnload))
    return fillLevel, fillCapacity, filledToUnload, fillFreeCapacity
end

function AutoDrive:getALFillTypes(object) -- used by PullDownList, getSupportedFillTypesOfAllUnitsAlphabetically
    if object == nil then
        return {}
    end
    local fillTypes = {}

    -- spec_aPalletAutoLoader
    local spec = object.spec_aPalletAutoLoader
    if spec and AutoDrive:hasAL(object) and object.GetAutoloadTypes then
        local autoLoadTypes = object:GetAutoloadTypes()
        if autoLoadTypes and table.count(autoLoadTypes) > 0 then
            for i = 1, table.count(autoLoadTypes) do
                if autoLoadTypes[i].nameTranslated then
                    table.insert(fillTypes, autoLoadTypes[i].nameTranslated)
                end
            end
        end
    end
    -- spec_universalAutoload
    local spec = object.spec_universalAutoload
    if spec and AutoDrive:hasAL(object) then
        AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:getALFillTypes spec_universalAutoload retrieve fillTypes...")
        for index, fillType in ipairs(g_fillTypeManager:getFillTypes()) do
            if fillType.isBaleType or fillType.isPalletType or (fillType.palletFilename ~= nil) then
                table.insert(fillTypes, {fillTypeID = index, fillTypeName = fillType.title})
            end
        end
    end
    AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:getALFillTypes #fillTypes %s", tostring(#fillTypes))
    return fillTypes
end

function AutoDrive:getALCurrentFillType(object) -- used by onEnterVehicle, onPostAttachImplement
    if object == nil then
        return nil
    end
    -- spec_aPalletAutoLoader
    local spec = object.spec_aPalletAutoLoader
    if spec and AutoDrive:hasAL(object) and spec.currentautoLoadTypeIndex then
        return spec.currentautoLoadTypeIndex
    end
    -- spec_universalAutoload
    local spec = object.spec_universalAutoload
    if spec and AutoDrive:hasAL(object) then
        AutoDrive.debugPrint(object, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:getALCurrentFillType spec_universalAutoload function not supported!")
        local rootVehicle = object.getRootVehicle and object:getRootVehicle()
        if rootVehicle then
            return rootVehicle.ad.stateModule:getFillType()
        else
            return AutoDrive.UAL_FILLTYPE_ALL -- assume all fillTypes in UAL
        end
    end
    return nil
end

function AutoDrive:setALFillType(vehicle, fillTypeID) -- used by PullDownList
    if vehicle == nil or fillTypeID == nil then
        return false
    end
    AutoDrive.debugPrint(vehicle, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:setALFillType")
    local trailers, trailerCount = AutoDrive.getAllUnits(vehicle)
    if trailers and trailerCount > 0 then
        local rootVehicle = trailers[1].getRootVehicle and trailers[1]:getRootVehicle()
        if rootVehicle then
            rootVehicle.ad.ALCurrentFillTypeID = fillTypeID
        end

        for _, trailer in ipairs(trailers) do
            -- spec_aPalletAutoLoader
            local spec = trailer.spec_aPalletAutoLoader
            if spec and AutoDrive:hasAL(trailer) and trailer.SetLoadingState and trailer.SetAutoloadType then
                AutoDrive.debugPrint(vehicle, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:setALFillType spec_aPalletAutoLoader fillTypeID %s", tostring(fillTypeID))
                -- set loading state off
                trailer:SetLoadingState(1)
                trailer:SetAutoloadType(fillTypeID)
            end
            -- spec_universalAutoload
            local spec = trailer.spec_universalAutoload
            if spec and AutoDrive:hasAL(trailer) then
                AutoDrive.debugPrint(vehicle, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:setALFillType spec_universalAutoload function not supported!")
                if trailer.ualSetMaterialTypeIndex then
                    trailer:ualSetMaterialTypeIndex(fillTypeID)
                end
            end
        end
    end
end

function AutoDrive.objectsToLoadAvailable(vehicle, trailers)
    if vehicle == nil or trailers == nil then
        return false
    end
    local objectsToLoadAvailable = false
    AutoDrive.debugPrint(vehicle, AutoDrive.DC_EXTERNALINTERFACEINFO, "AutoDrive:objectsToLoadAvailable")
    if #trailers > 0 then
        for _, trailer in ipairs(trailers) do
            -- spec_universalAutoload
            local spec = trailer.spec_universalAutoload
            if spec and AutoDrive:hasAL(trailer) then
                if trailer.ualGetTotalAvailableCount then
                    objectsToLoadAvailable = objectsToLoadAvailable or trailer:ualGetTotalAvailableCount() > 0
                end
            end
        end
    end
    return objectsToLoadAvailable
end
