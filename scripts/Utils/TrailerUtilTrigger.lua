-- [morceau] Trigger : points de chargement et de vidage. Suite de TrailerUtil.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.

function AutoDrive.getTriggerAndTrailerPairs(vehicle, dt)
    AutoDrive.debugPrint(vehicle, AutoDrive.DC_TRAILERINFO, "AutoDrive.getTriggerAndTrailerPairs start...")
    local trailerTriggerPairs = {}
    -- local trailers, _ = AutoDrive.getTrailersOf(vehicle, false)
    local trailers, _ = AutoDrive.getAllUnits(vehicle)
    local maxTriggerDistance = AutoDrive.getMaxTriggerDistance(vehicle)
    if trailers then
        for _, trailer in ipairs(trailers) do
            if trailer.getFillUnits ~= nil then
                local fillUnits = trailer:getFillUnits()
                local trailerX, _, trailerZ = getWorldTranslation(trailer.components[1].node)
                for _, trigger in pairs(ADTriggerManager:getLoadTriggers()) do
                    local triggerX, _, triggerZ = ADTriggerManager.getTriggerPos(trigger)
                    if triggerX ~= nil then
                        local distance = MathUtil.vector2Length(triggerX - trailerX, triggerZ - trailerZ)
                        if distance <= maxTriggerDistance then
                            AutoDrive.debugPrint(trailer, AutoDrive.DC_TRAILERINFO, "AutoDrive.getTriggerAndTrailerPairs distance %s", tostring(distance))
                            vehicle.ad.debugTrigger = trigger
                            local allowedFillTypes = vehicle.ad.stateModule:getSelectedFillTypes()

                            -- seeds, fertilizer, liquidfertilizer should always be loaded if in trigger available
                            if #fillUnits > 1 then
                                local fillTypeName = g_fillTypeManager:getFillTypeNameByIndex(vehicle.ad.stateModule:getFillType())
                                AutoDrive.debugPrint(trailer, AutoDrive.DC_TRAILERINFO, "AutoDrive.getTriggerAndTrailerPairs #fillUnits > 1 fillTypeName %s", tostring(fillTypeName))
                                if fillTypeName == 'SEEDS' or fillTypeName == 'FERTILIZER' or fillTypeName == 'LIQUIDFERTILIZER' then
                                    -- seeds, fertilizer, liquidfertilizer
                                    allowedFillTypes = {}
                                    table.insert(allowedFillTypes, g_fillTypeManager:getFillTypeIndexByName('SEEDS'))
                                    table.insert(allowedFillTypes, g_fillTypeManager:getFillTypeIndexByName('FERTILIZER'))
                                    table.insert(allowedFillTypes, g_fillTypeManager:getFillTypeIndexByName('LIQUIDFERTILIZER'))
                                end
                            end

                            local fillLevels = {}
                            if trigger.source ~= nil and trigger.source.getAllFillLevels ~= nil then
                                fillLevels, _ = trigger.source:getAllFillLevels(vehicle:getActiveFarm())
                                AutoDrive.debugPrint(trailer, AutoDrive.DC_TRAILERINFO, "AutoDrive.getTriggerAndTrailerPairs fillLevels %s", tostring(fillLevels))
                            end

                            local hasRequiredFillType = false
                            for i = 1, #fillUnits do
                                local hasFill = trigger.hasInfiniteCapacity
                                local isFillAllowed = false
                                local availableFillLevels = {}

                                hasRequiredFillType = AutoDrive.fillTypesMatch(vehicle, trigger, trailer, allowedFillTypes, i)
                                local isNotFilled = trailer:getFillUnitFreeCapacity(i) > 0.1

                                AutoDrive.debugPrint(trailer, AutoDrive.DC_TRAILERINFO, "AutoDrive.getTriggerAndTrailerPairs hasRequiredFillType %s isNotFilled %s", tostring(hasRequiredFillType), tostring(isNotFilled))

                                for _, allowedFillType in pairs(allowedFillTypes) do
                                    if trailer:getFillUnitSupportsFillType(i, allowedFillType) and trailer:getFillUnitAllowsFillType(i, allowedFillType) then
                                        if fillLevels[allowedFillType] ~= nil then
                                            isFillAllowed = true
                                            if trigger.hasInfiniteCapacity then
                                                availableFillLevels[allowedFillType] = -1
                                            elseif fillLevels[allowedFillType] ~= nil and fillLevels[allowedFillType] > 0 then
                                                hasFill = true
                                                availableFillLevels[allowedFillType] = fillLevels[allowedFillType]
                                            end
                                        end
                                    end
                                end
                                AutoDrive.debugPrint(trailer, AutoDrive.DC_TRAILERINFO, "AutoDrive.getTriggerAndTrailerPairs isFillAllowed %s hasFill %s", tostring(isFillAllowed), tostring(hasFill))

                                local trailerIsInRange = AutoDrive.trailerIsInTriggerList(trailer, trigger, i)
                                if trailer.inRangeTimers == nil then
                                    trailer.inRangeTimers = {}
                                end
                                if trailer.inRangeTimers[i] == nil then
                                    trailer.inRangeTimers[i] = {}
                                end
                                if trailer.inRangeTimers[i][trigger] == nil then
                                    trailer.inRangeTimers[i][trigger] = AutoDriveTON:new()
                                end
                                AutoDrive.debugPrint(trailer, AutoDrive.DC_TRAILERINFO, "AutoDrive.getTriggerAndTrailerPairs trailerIsInRange %s", tostring(trailerIsInRange))

                                local timerDone = trailer.inRangeTimers[i][trigger]:timer(trailerIsInRange, 200, dt) -- vehicle.ad.stateModule:getFieldSpeedLimit()*100

                                if timerDone and hasRequiredFillType and isNotFilled and isFillAllowed then
                                    AutoDrive.debugPrint(trailer, AutoDrive.DC_TRAILERINFO, "AutoDrive.getTriggerAndTrailerPairs timerDone %s trigger %s fillUnitIndex %s", tostring(timerDone), tostring(trigger), tostring(i))
                                    local pair = {trailer = trailer, trigger = trigger, fillUnitIndex = i, hasFill = hasFill, fillLevels = availableFillLevels}
                                    table.insert(trailerTriggerPairs, pair)
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    AutoDrive.debugPrint(vehicle, AutoDrive.DC_TRAILERINFO, "AutoDrive.getTriggerAndTrailerPairs end #trailerTriggerPairs %s", tostring(#trailerTriggerPairs))
    return trailerTriggerPairs
end

function AutoDrive.trailerIsInTriggerList(trailer, trigger, fillUnitIndex)
    -- LoadTrigger
    if trigger ~= nil and trigger.fillableObjects ~= nil then
        for _, fillableObject in pairs(trigger.fillableObjects) do
            if fillableObject == trailer or (fillableObject.object ~= nil and fillableObject.object == trailer and fillableObject.fillUnitIndex == fillUnitIndex) then
                --print("trailerIsInTriggerList")
                return true
            end
        end
    end

    -- FillTrigger
    local activatable = true
    if trigger.getIsActivatable ~= nil then
        activatable = trigger:getIsActivatable(trailer)
    end

    if trigger ~= nil and trigger.validFillableObject ~= nil and trigger.validFillableFillUnitIndex ~= nil and activatable then
        --print("Activateable: " .. tostring(activatable) .. " isLoading: " .. tostring(trigger.isLoading))
        if activatable and trigger.validFillableObject == trailer and trigger.validFillableFillUnitIndex == fillUnitIndex then
            --print("Is trailer and correctFillUnitIndex: " .. fillUnitIndex)
            return true
        end
    end

    return false
end

function AutoDrive.checkForContinueOnEmptyLoadTrigger(vehicle)
    return AutoDrive.getSetting("continueOnEmptySilo") or ((AutoDrive.getSetting("rotateTargets", vehicle) == AutoDrive.RT_ONLYPICKUP or AutoDrive.getSetting("rotateTargets", vehicle) == AutoDrive.RT_PICKUPANDDELIVER) and AutoDrive.getSetting("useFolders"))
end

function AutoDrive.getWaterTrailerInWater(vehicle, trailers)
    if vehicle ~= nil and trailers ~= nil then
        for _, trailer in pairs(trailers) do
            local spec = trailer.spec_waterTrailer
            if spec ~= nil and spec.waterFillNode ~= nil then
                local isInWater = trailer.isInWater
                local fillUnits = trailer:getFillUnits()
                for i = 1, #fillUnits do
                    local isNotFilled = not AutoDrive.getIsFillUnitFull(trailer, i)
                    local allowedFillType = vehicle.ad.stateModule:getFillType() == FillType.WATER
                    if isInWater and isNotFilled and allowedFillType then
                        return trailer
                    end
                end
            end
        end
    end
    return nil
end

function AutoDrive.startFillTrigger(trailers)
    local tempFillTrigger = nil
    if trailers == nil then
        return tempFillTrigger
    end
    local wasAtTrigger = false
    local fillingTrailer = nil
    for _, trailer in pairs(trailers) do
        local spec = trailer.spec_fillUnit
        if spec and spec.fillTrigger and spec.fillTrigger.triggers and #spec.fillTrigger.triggers >0 then
            local rootVehicle = trailer:getRootVehicle()
            for _, trigger in ipairs(spec.fillTrigger.triggers) do
                local fillType = trigger:getCurrentFillType()
                if table.contains(rootVehicle.ad.stateModule:getSelectedFillTypes(), fillType) then
                    local fillUnitIndex
                    for _fillUnitIndex, _ in pairs(trailer:getFillUnits()) do
                        if trailer:getFillUnitAllowsFillType(_fillUnitIndex, fillType) then
                            wasAtTrigger = true
                            if trailer:getFillUnitFreeCapacity(_fillUnitIndex) > 0 then
                                fillUnitIndex = _fillUnitIndex
                                break
                            end
                        end
                    end
                    if fillUnitIndex then
                        if trigger:getIsActivatable(rootVehicle) then
                            if not spec.fillTrigger.isFilling then
                                AutoDrive.debugPrint(rootVehicle, AutoDrive.DC_TRAILERINFO, "AutoDrive.startFillTrigger currentTrigger %s #triggers %s", tostring(spec.fillTrigger.currentTrigger), tostring(#spec.fillTrigger.triggers))
                                spec:setFillUnitIsFilling(true)
                            end
                            if spec.fillTrigger.isFilling and spec.fillTrigger.currentTrigger ~= nil then
                                if spec.fillTrigger.stoppedTimer == nil then
                                    spec.fillTrigger.stoppedTimer = AutoDriveTON:new()
                                end
                                tempFillTrigger = spec.fillTrigger
                                fillingTrailer = trailer
                            end
                        end
                    end
                end
            end
        end
    end
    return tempFillTrigger, wasAtTrigger, fillingTrailer
end

function AutoDrive.startLoadTreePlanter(trailers)
    local ret = nil
    if trailers == nil then
        return ret
    end
    for _, trailer in pairs(trailers) do
        local rootVehicle = trailer:getRootVehicle()
        local spec = trailer.spec_treePlanter
        if spec ~= nil and spec.nearestSaplingPallet ~= nil then
            for _, fillUnit in ipairs(spec.nearestSaplingPallet:getFillUnits()) do
                if fillUnit and fillUnit.fillType == rootVehicle.ad.stateModule:getFillType() then
                    spec.activatable:run()
                    ret = spec
                    break
                end
            end
        end
    end
    return ret
end

function AutoDrive.isInRangeToLoadUnloadTarget(vehicle)
    if vehicle == nil or vehicle.ad == nil or vehicle.ad.stateModule == nil or vehicle.ad.drivePathModule == nil then
        return false
    end
    local ret = false
    local rootVehicle = vehicle.getRootVehicle and vehicle:getRootVehicle()
    if rootVehicle then
        if rootVehicle.spec_locomotive and rootVehicle.ad and rootVehicle.ad.trainModule then
            ret = rootVehicle.ad.trainModule:isInRangeToLoadUnloadTarget(vehicle)
        else
            ret =
                    (
                        ((rootVehicle.ad.stateModule:getCurrentMode():shouldLoadOnTrigger() == true) and AutoDrive.getDistanceToTargetPosition(vehicle) <= AutoDrive.getMaxTriggerDistance(vehicle))
                        or
                        ((rootVehicle.ad.stateModule:getCurrentMode():shouldUnloadAtTrigger() == true) and AutoDrive.getDistanceToUnloadPosition(vehicle) <= AutoDrive.getMaxTriggerDistance(vehicle))
                    )
        end
    end
    return ret
end

function AutoDrive.isBaleUnloading(trailer)
    local spec = trailer.spec_baleLoader
    if spec then
        if spec.emptyState ~= BaleLoader.EMPTY_NONE then
           return true
        end
    end
end
