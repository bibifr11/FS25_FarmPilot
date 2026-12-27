-- [morceau] FillTypes : produits acceptés. Suite de TrailerUtil.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.

-- reworked, removed old GC and other stuff
function AutoDrive.fillTypesMatch(vehicle, fillTrigger, workTool, allowedFillTypes, fillUnit)
    if fillTrigger ~= nil then
        local fillUnits = workTool:getFillUnits()

        local fillTypesToCheck = {}
        if allowedFillTypes ~= nil then
            fillTypesToCheck = allowedFillTypes
        else
            if vehicle.ad.stateModule:getFillType() == nil or vehicle.ad.stateModule:getFillType() == FillType.UNKNOWN then
                return false
            end
            fillTypesToCheck = vehicle.ad.stateModule:getSelectedFillTypes()
        end

        -- go through the single fillUnits and check:
        -- does the trigger support the tools filltype ?
        -- does the trigger support the single fillUnits filltype ?
        -- does the trigger and the fillUnit match the selectedFilltype or do they ignore it ?
        for i = 1, #fillUnits do
            if fillUnit == nil or i == fillUnit then
                for index, _ in pairs(workTool:getFillUnitSupportedFillTypes(i)) do
                    for _, allowedFillType in pairs(fillTypesToCheck) do
                        if index == allowedFillType and index ~= FillType.UNKNOWN then
                            --loadTriggers
                            if fillTrigger.fillTypes and fillTrigger.fillTypes[allowedFillType] then
                                return true
                            end

                            --fillTriggers
                            if fillTrigger.sourceObject and fillTrigger.sourceObject.getFillUnitSupportedFillTypes then
                                local fillTypes = fillTrigger.sourceObject:getFillUnitSupportedFillTypes(1)
                                if fillTypes[allowedFillType] then
                                    return true
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return false
end

-- return list of fillTypes which are supported to be unloaded, additional sowing, sprayer, saltSpreader
function AutoDrive.getValidSupportedFillTypes(vehicle, excludedVehicles)
    if vehicle == nil then
        return {}
    end
    local supportedFillTypes = {}
    local function getsupportedFillTypes(object, fillUnitIndex)
        if object and fillUnitIndex and fillUnitIndex > 0 then
            if object.getFillUnitSupportedFillTypes ~= nil then
                for fillType, supported in pairs(object:getFillUnitSupportedFillTypes(fillUnitIndex)) do
                    if supported and not table.contains(supportedFillTypes, fillType) then
                        table.insert(supportedFillTypes, fillType)
                    end
                end
            end
        end
    end
    -- dischargeable Units
    local dischargeableUnits = AutoDrive.getAllDischargeableUnits(vehicle, true)
    if dischargeableUnits and #dischargeableUnits > 0 then
        for i = 1, #dischargeableUnits do
            local dischargeableUnit = dischargeableUnits[i]
            if dischargeableUnit and dischargeableUnit.object and dischargeableUnit.fillUnitIndex and (excludedVehicles == nil or not table.contains(excludedVehicles, dischargeableUnit.object)) then
                getsupportedFillTypes(dischargeableUnit.object, dischargeableUnit.fillUnitIndex)
            end
        end
    end
    -- sowing / fertilizing other tools
    local trailers, _ = AutoDrive.getAllUnits(vehicle)
    if trailers then
        for _, trailer in pairs(trailers) do
            if trailer.getFillUnits and (excludedVehicles == nil or not table.contains(excludedVehicles, trailer)) then
                for fillUnitIndex, fillUnit in pairs(trailer:getFillUnits()) do

                    if trailer.spec_sowingMachine and trailer.getSowingMachineFillUnitIndex and trailer:getSowingMachineFillUnitIndex() > 0 then
                        if trailer:getSowingMachineFillUnitIndex() == fillUnitIndex then
                            getsupportedFillTypes(trailer, fillUnitIndex)
                        end
                    end
                    if trailer.spec_sprayer and trailer.getSprayerFillUnitIndex and trailer:getSprayerFillUnitIndex() > 0 then
                        if trailer:getSprayerFillUnitIndex() == fillUnitIndex then
                            getsupportedFillTypes(trailer, fillUnitIndex)
                        end
                    end
                    if trailer.spec_saltSpreader and trailer.spec_saltSpreader.fillUnitIndex and trailer.spec_saltSpreader.fillUnitIndex > 0 then
                        if trailer.spec_saltSpreader.fillUnitIndex == fillUnitIndex then
                            getsupportedFillTypes(trailer, fillUnitIndex)
                        end
                    end
                    if trailer.spec_treePlanter and trailer.spec_treePlanter.fillUnitIndex and trailer.spec_treePlanter.fillUnitIndex > 0 then
                        if trailer.spec_treePlanter.fillUnitIndex == fillUnitIndex then
                            getsupportedFillTypes(trailer, fillUnitIndex)
                        end
                    end
                    if fillUnit and fillUnit.exactFillRootNode then
                        if trailer.getFillUnitSupportedFillTypes and trailer.getFillUnitCapacity and trailer:getFillUnitCapacity(fillUnitIndex) > 0 then
                            local fillTypes = trailer:getFillUnitSupportedFillTypes(fillUnitIndex)
                            if fillTypes[FillType.SEEDS]
                                or fillTypes[FillType.FERTILIZER]
                                or fillTypes[FillType.LIQUIDFERTILIZER]
                                or fillTypes[FillType.HERBICIDE]
                            then
                                -- consider fillable tanks
                                getsupportedFillTypes(trailer, fillUnitIndex)
                            end
                        end
                    end
                end
            end
        end
    end
    return supportedFillTypes
end

-- return list of fillTypes which are supported to be un-/loaded, additional sowing, sprayer, saltSpreader
-- only AL fillTypes if present in one implement !
function AutoDrive.getValidSupportedFillTypesALfirst(vehicle)
    if vehicle == nil then
        return {}
    end
    local hasAL = false
    local supportedFillTypes = {}
    local trailers, trailerCount = AutoDrive.getAllUnits(vehicle)
    if trailers then
        for _, trailer in ipairs(trailers) do
            if AutoDrive:hasAL(trailer) then
                hasAL = true
                local alFillTypes = AutoDrive:getALFillTypes(trailer)
                if alFillTypes ~= nil and #alFillTypes > 0 then
                    for _, fillType in ipairs(alFillTypes) do
                        table.insert(supportedFillTypes, fillType.fillTypeID)
                    end
                    break
                end
            end
        end
    end
    if not hasAL then
        supportedFillTypes = AutoDrive.getValidSupportedFillTypes(vehicle)
    end
    return supportedFillTypes, hasAL
end

function AutoDrive.setValidSupportedFillType(vehicle, excludedImplementIndex)
    if vehicle == nil or vehicle.ad == nil or vehicle.ad.stateModule == nil or AutoDrive.isFirstRun == nil then
        return
    end

    local ret = false
    local currentFillType = vehicle.ad.stateModule:getFillType()
    local newFillType = FillType.UNKNOWN
    local alFillType = nil
    local excludedVehicles = nil

    -- try to find AL fillType
    local trailers, _ = AutoDrive.getAllUnits(vehicle)

    -- get all vehicles attached to the excludedImplementIndex
    if excludedImplementIndex and vehicle.getAttachedImplements ~= nil then
        local attachedImplements = vehicle:getAttachedImplements()
        if attachedImplements and table.count(attachedImplements) > 0 then
            local excludedImplement = attachedImplements[excludedImplementIndex]
            if excludedImplement and excludedImplement.object then
                excludedVehicles = AutoDrive.getTrailersOfImplement(vehicle, excludedImplement.object)
            end
        end
    end

    vehicle.ad.hasAL = false
    if trailers then
        for _, trailer in ipairs(trailers) do
            if AutoDrive:hasAL(trailer) and (excludedVehicles == nil or not table.contains(excludedVehicles, trailer)) then
                vehicle.ad.hasAL = true
                alFillType = AutoDrive:getALCurrentFillType(trailer)
                if alFillType ~= nil then
                    -- first found is sufficient
                    ret = true
                    newFillType = alFillType
                    break
                end
            end
        end
    end

    -- no AL fillType found - continue with fillUnits
    if alFillType == nil then
        local supportedFillTypes = AutoDrive.getValidSupportedFillTypes(vehicle, excludedVehicles)

        if supportedFillTypes and #supportedFillTypes > 0 then
            if table.contains(supportedFillTypes, currentFillType) then
                newFillType = currentFillType
            else
                -- HUD FillType is different, so set the first supported
                ret = true
                newFillType = supportedFillTypes[1]
            end
        end
    end
    if (currentFillType ~= newFillType) then
        vehicle.ad.stateModule:setFillType(newFillType)
    end

    return ret
end

function AutoDrive:setValidSupportedFillTypesForAllVehicles()
    -- This is called once via AutoDrive:init. We initially suppress filltype updates to deal with 
    -- the random order of onPostAttachImplement calls. This function repeats those suppressed calls.
    for _, vehicle in pairs(self:getAllVehicles()) do
        AutoDrive.setValidSupportedFillType(vehicle)
    end
end
