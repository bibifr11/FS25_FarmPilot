-- [morceau] Tip : position et ouverture pour vider. Suite de TrailerUtil.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.

function AutoDrive.getDistanceToTargetPosition(vehicle)
    -- returns the distance to load destination depending on mode
    local rootVehicle = vehicle.getRootVehicle and vehicle:getRootVehicle()
    if rootVehicle.ad.stateModule:getFirstMarker() == nil then
        return math.huge
    end
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local destination = ADGraphManager:getWayPointById(rootVehicle.ad.stateModule:getFirstMarker().id)

    if rootVehicle.ad.stateModule:getMode() == AutoDrive.MODE_LOAD then
        -- in pickup mode return distance to second destination
        if rootVehicle.ad.stateModule:getSecondMarker() == nil then
            return math.huge
        end
        destination = ADGraphManager:getWayPointById(rootVehicle.ad.stateModule:getSecondMarker().id)
    end
    if destination == nil then
        return math.huge
    end

    local distance = MathUtil.vector2Length(x - destination.x, z - destination.z)
    if rootVehicle and rootVehicle.ad and rootVehicle.ad.drivePathModule and rootVehicle.ad.drivePathModule:getIsReversing() then
        -- if revers driving sub the train length as the vehicle is the last position on the move to target
        local trainLength = AutoDrive.getTractorTrainLength(rootVehicle, true)
        distance = distance - trainLength
    end
    return distance
end

function AutoDrive.getDistanceToUnloadPosition(vehicle)
    -- returns the distance to unload destination depending on mode
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local destination = nil
    local rootVehicle = vehicle.getRootVehicle and vehicle:getRootVehicle()
    local parkUnload = ADParkUnload ~= nil and ADParkUnload.unloadMarker(rootVehicle) or nil -- bouton parking, benne à vider d'abord : la destination notée au départ, voir AutonomousParkUnload.lua
    if parkUnload ~= nil then
        destination = ADGraphManager:getWayPointById(parkUnload.id)
    elseif rootVehicle.ad.stateModule:getMode() == AutoDrive.MODE_DELIVERTO then
        -- in deliver mode only 1st target in HUD is taken
        if rootVehicle.ad.stateModule:getFirstMarker() == nil then
            return math.huge
        end
        destination = ADGraphManager:getWayPointById(rootVehicle.ad.stateModule:getFirstMarker().id)
    elseif rootVehicle.ad.stateModule:getMode() == AutoDrive.MODE_LOAD then
        -- in pickup mode no unload in this mode, so return huge distance
        return math.huge
    else
        if rootVehicle.ad.stateModule:getSecondMarker() == nil then
            return math.huge
        end
        destination = ADGraphManager:getWayPointById(rootVehicle.ad.stateModule:getSecondMarker().id)
    end
    if destination == nil then
        return math.huge
    end
    local distance = MathUtil.vector2Length(x - destination.x, z - destination.z)
    if rootVehicle and rootVehicle.ad and rootVehicle.ad.drivePathModule and rootVehicle.ad.drivePathModule:getIsReversing() then
        -- if revers driving sub the train length as the vehicle is the last position on the move to target
        local trainLength = AutoDrive.getTractorTrainLength(rootVehicle, true)
        distance = distance - trainLength
    end
    return distance
end

function AutoDrive.setTrailerCoverOpen(vehicle, trailers, open)
    if trailers == nil then
        return
    end
    if (AutoDrive.getSetting("autoTrailerCover", vehicle) ~= true) then
        return
    end

    for _, trailer in pairs(trailers) do
        local targetState = 0
        if open then
            targetState = 1
        end
        if trailer.spec_cover ~= nil and trailer.spec_cover.state ~= nil then
            if trailer.spec_cover.covers ~= nil then
                targetState = targetState * #trailer.spec_cover.covers
            end
            if trailer.spec_cover.state ~= targetState and trailer:getIsNextCoverStateAllowed(targetState) then
                trailer:setCoverState(targetState, false)
            end
        end
    end
end

function AutoDrive.setAugerPipeOpen(trailers, open)
    if trailers == nil then
        return
    end

    local targetState = 1
    if open then
        targetState = 2
    end
    for _, trailer in pairs(trailers) do
        if trailer.spec_pipe ~= nil and trailer.spec_pipe.currentState ~= nil and trailer.getIsPipeStateChangeAllowed ~= nil then
            if trailer.spec_pipe.currentState ~= targetState and trailer:getIsPipeStateChangeAllowed(targetState) then
                trailer:setPipeState(targetState, false)
            end
        end
    end
end

function AutoDrive.findGrainBackDoorTipSideIndex(vehicle, trailer)
    local grainDoorSideIndex = 0
    if vehicle == nil or trailer == nil then
        return grainDoorSideIndex
    end
    if trailer.ad ~= nil and trailer.ad.grainDoorSideIndex ~= nil then
        return trailer.ad.grainDoorSideIndex
    end
    local spec = trailer.spec_trailer
    if spec == nil then
        return grainDoorSideIndex
    end
    if trailer.ad == nil then
        trailer.ad = {}
    end
    local tipSideIndex1 = 0
    local tipSideIndex2 = 0
    local dischargeSpeed1 = math.huge
    local dischargeSpeed2 = math.huge
    local backDistance1 = math.huge
    local backDistance2 = math.huge

    for i = 1, spec.tipSideCount, 1 do
        local tipSide = spec.tipSides[i]
        if tipSide.dischargeNodeIndex and tipSide.dischargeNodeIndex > 0 then
            local currentDischargeNode = trailer:getDischargeNodeByIndex(tipSide.dischargeNodeIndex)
            if currentDischargeNode then
                local tx, ty, tz = getWorldTranslation(currentDischargeNode.node)
                local _, _, diffZ = AutoDrive.worldToLocal(trailer, tx, ty, tz + 50)
                -- get the 2 most back doors
                if (diffZ <= backDistance1 or math.abs(diffZ - backDistance1) < 1) and currentDischargeNode.effects and table.count(currentDischargeNode.effects) > 0 then
                    if currentDischargeNode.emptySpeed < dischargeSpeed1 then
                        backDistance2 = backDistance1
                        dischargeSpeed2 = dischargeSpeed1
                        tipSideIndex2 = tipSideIndex1
                        backDistance1 = diffZ
                        dischargeSpeed1 = currentDischargeNode.emptySpeed
                        tipSideIndex1 = i
                    end
                end
            end
        end
    end

    local foundTwoBackDoors = (backDistance1 ~= math.huge) and (math.abs(backDistance2 - backDistance1) < 1)
    if foundTwoBackDoors then
        grainDoorSideIndex = tipSideIndex1
        if dischargeSpeed2 < dischargeSpeed1 then
            grainDoorSideIndex = tipSideIndex2
        end
    end
    trailer.ad.grainDoorSideIndex = grainDoorSideIndex
    return trailer.ad.grainDoorSideIndex
end

function AutoDrive.findAndSetBestTipPoint(vehicle, trailer)
    if trailer.ad == nil then
        trailer.ad = {}
    end

    local dischargeCondition = true
    local spec = trailer.spec_trailer
    if spec == nil then
        return
    end
    if trailer.getCanDischargeToObject ~= nil and trailer.getCurrentDischargeNode ~= nil then
        local canDischargeToObject = trailer:getCanDischargeToObject(trailer:getCurrentDischargeNode())
        dischargeCondition = (not canDischargeToObject)
        if canDischargeToObject then
            local currentDischargeNodeIndex = trailer:getCurrentDischargeNodeIndex()
            local tipSide = spec.dischargeNodeIndexToTipSide[currentDischargeNodeIndex]
            if tipSide and tipSide.index and not tipSide.manualTipToggle then
                if tipSide.index ~= spec.preferedTipSideIndex then
                    trailer:setPreferedTipSide(tipSide.index)
                end
            end
        end
    end
    if (AutoDrive.getSetting("autoTipSide", vehicle) == true) and dischargeCondition and (not vehicle.ad.isLoading) and (not vehicle.ad.isUnloading) and trailer.getCurrentDischargeNode ~= nil and trailer:getCurrentDischargeNode() ~= nil then
        local grainDoorSideIndex = AutoDrive.findGrainBackDoorTipSideIndex(vehicle, trailer)
        if trailer:getCanTogglePreferdTipSide() then
            local dischargeObject, dischargeFillUnitIndex = trailer:getDischargeTargetObject(trailer:getCurrentDischargeNode())
            if dischargeFillUnitIndex == nil then
                -- no discharge target found
                if trailer.spec_dischargeable.isAsyncRaycastActive == false then
                    -- check only if no raycast is ongoing
                    -- change tipside
                    if trailer.ad == nil then
                        trailer.ad = {}
                    end
                    local tipSideIndex = trailer.ad.lastTipSideIndex or 1
                    tipSideIndex = tipSideIndex + 1
                    if grainDoorSideIndex == tipSideIndex then
                        -- skipping grain door
                        tipSideIndex = tipSideIndex + 1
                    end
                    if tipSideIndex > spec.tipSideCount then
                        -- back to first
                        tipSideIndex = 1
                    end
                    if grainDoorSideIndex == tipSideIndex then
                        -- skipping grain door
                        tipSideIndex = tipSideIndex + 1
                    end
                    if tipSideIndex > spec.tipSideCount then
                        -- back to first
                        tipSideIndex = 1
                    end
                    trailer.ad.lastTipSideIndex = tipSideIndex
                    local tipSide = spec.tipSides[tipSideIndex]
                    if not tipSide.manualTipToggle then
                        trailer:setCurrentDischargeNodeIndex(tipSide.dischargeNodeIndex)
                        -- check Dischargeable triggers if already discharge target available
                        local currentDischargeNode = trailer:getCurrentDischargeNode()
                        if currentDischargeNode then
                            local trigger = currentDischargeNode.trigger
                            if trigger and trigger.numObjects > 0 then
                                if currentDischargeNode.dischargeObject then
                                    -- already suitable target available
                                    if currentDischargeNode.effects and table.count(currentDischargeNode.effects) > 0 then
                                        if trailer:getCanDischargeToObject(currentDischargeNode) then
                                            if tipSideIndex ~= spec.preferedTipSideIndex then
                                                trailer:setPreferedTipSide(tipSideIndex)
                                                AutoDrive.debugPrint(vehicle, AutoDrive.DC_TRAILERINFO, "AutoDrive.findAndSetBestTipPoint: trigger found Changed tip side to %s", tipSideIndex)
                                            end
                                        end
                                    end
                                end
                            end
                        else
                            trailer:updateRaycast(currentDischargeNode)
                        end
                    end
                end
            end
        end
    end
end

function AutoDrive.isTrailerInBunkerSiloArea(trailer, trigger)
    if trailer.getCurrentDischargeNode ~= nil then
        local dischargeNode = trailer:getCurrentDischargeNode()
        if dischargeNode ~= nil then
            local x, y, z = getWorldTranslation(dischargeNode.node)
            local tx, _, tz = x, y, z + 1
            if trigger ~= nil and trigger.bunkerSiloArea ~= nil then
                local x1, z1 = trigger.bunkerSiloArea.inner.sx, trigger.bunkerSiloArea.inner.sz
                local x2, z2 = trigger.bunkerSiloArea.inner.wx, trigger.bunkerSiloArea.inner.wz
                local x3, z3 = trigger.bunkerSiloArea.inner.hx, trigger.bunkerSiloArea.inner.hz
                return MathUtil.hasRectangleLineIntersection2D(x1, z1, x2 - x1, z2 - z1, x3 - x1, z3 - z1, x, z, tx - x, tz - z)
            end
        end
    end
    return false
end
