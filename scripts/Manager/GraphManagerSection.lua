-- [morceau] Section : sections entre deux carrefours et sélections. Suite de GraphManager.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADGraphManager = nil end -- [morceau]

-- type suivant : primaire -> secondaire -> primaire + intersection -> secondaire + intersection -> primaire, les autres drapeaux sont gardés
function ADGraphManager:getNextPrioFlags(flags)
    -- avec les chemins de terre : primaire -> secondaire -> chemin de terre -> intersections (DirtRoadManager.lua)
    if ADDirtRoads ~= nil then return ADDirtRoads.nextFlags(flags) end
    flags = flags or 0
    local others = bit32.band(flags, bit32.bnot(AutoDrive.FLAG_SUBPRIO + AutoDrive.FLAG_INTERSECTION))
    local subPrio = bit32.band(flags, AutoDrive.FLAG_SUBPRIO) > 0
    local intersection = bit32.band(flags, AutoDrive.FLAG_INTERSECTION) > 0
    if not intersection and not subPrio then
        return others + AutoDrive.FLAG_SUBPRIO
    elseif not intersection then
        return others + AutoDrive.FLAG_INTERSECTION
    elseif not subPrio then
        return others + AutoDrive.FLAG_SUBPRIO + AutoDrive.FLAG_INTERSECTION
    end
    return others
end

function ADGraphManager:getBestOutPoints(vehicle, nodeId)
    local neighbors = {}

    local x, y, z = getWorldTranslation(vehicle.components[1].node)
    local toCheck = self.wayPoints[nodeId]
    local baseDistance = MathUtil.vector2Length(toCheck.x - x, toCheck.z - z)

    if toCheck.out ~= nil then
        for _, outId in pairs(toCheck.out) do
            local out = self.wayPoints[outId]
            local _, _, offsetZ = AutoDrive.worldToLocal(vehicle, out.x, y, out.z)
            if out ~= nil and baseDistance < MathUtil.vector2Length(out.x - x, out.z - z) and offsetZ > 0 then
                table.insert(neighbors, out.id)
            end
        end
    end

    return neighbors
end

--[[
TODO: at the moment only supported for directions:
single connection ahead                    1
single connection backward (not reverse)    2
dual connection                            3
reverse connection                        not tested !!!
]]
function ADGraphManager:getIsWayPointInSection(wayPointId, direction)
    local wayPoint = self:getWayPointById(wayPointId)
    if wayPoint == nil then
        return false
    end

    local connectedIds = {}
    for _, incomingId in pairs(wayPoint.incoming) do
        if not table.contains(connectedIds, incomingId) then
            table.insert(connectedIds, incomingId)
        end
    end
    for _, outId in pairs(wayPoint.out) do
        if not table.contains(connectedIds, outId) then
            table.insert(connectedIds, outId)
        end
    end
    if #connectedIds == 2 and not (direction == 4) then
        -- single or dual connection
        -- check for reverse wayPoint -> if found as connected wayPoint the current is reported as not in section
        -- this is used to treat this wayPoint as last in a section
        local foundReverse = false
        for _, connectedId in pairs(connectedIds) do
            local connectedWayPoint = self:getWayPointById(connectedId)
            foundReverse = foundReverse or ADGraphManager:isReverseRoad(wayPoint, connectedWayPoint)
        end
        return not foundReverse
    elseif #connectedIds == 1 and direction == 4 then
        -- single end -> used for reverse section TODO: to be checked
        return true
    else
        return false
    end
end

--[[
no junction                                return 0
single connection ahead                    return 1
single connection backward (not reverse)    return 2
dual connection                            return 3
reverse connection                         return 4
]]
function ADGraphManager:getIsWayPointJunction(startId, targetId)
    if startId <= 0 or targetId <= 0 then
        return 0
    end

    local wayPointStart = self:getWayPointById(startId)
    local wayPointTarget = self:getWayPointById(targetId)
    if wayPointTarget == nil or wayPointStart == nil then
        return 0
    end

    local startConnectedIds = {}
    local startConnectedIdsIncoming = {}
    local startConnectedIdsOut = {}
    local targetConnectedIds = {}
    local targetConnectedIdsIncoming = {}
    local targetConnectedIdsOut = {}

    local function addConnections(input, connections)
        if connections ~= nil and #input > 0 then
            for _, connectedId in pairs(input) do
                if not table.contains(connections, connectedId) then
                    table.insert(connections, connectedId)
                end
            end
        end
    end

    addConnections(wayPointStart.incoming, startConnectedIds)
    addConnections(wayPointStart.out, startConnectedIds)
    addConnections(wayPointStart.incoming, startConnectedIdsIncoming)
    addConnections(wayPointStart.out, startConnectedIdsOut)

    addConnections(wayPointTarget.incoming, targetConnectedIds)
    addConnections(wayPointTarget.out, targetConnectedIds)
    addConnections(wayPointTarget.incoming, targetConnectedIdsIncoming)
    addConnections(wayPointTarget.out, targetConnectedIdsOut)

    if
        not (table.contains(startConnectedIdsIncoming, targetId) and table.contains(targetConnectedIdsOut, startId)) and
            table.contains(startConnectedIdsOut, targetId) and
            table.contains(targetConnectedIdsIncoming, startId) and
            (#startConnectedIds >= 3) and
            (#targetConnectedIds == 2)
     then
        -- one way ahead
        return 1
    elseif
        table.contains(startConnectedIdsIncoming, targetId) and table.contains(targetConnectedIdsOut, startId) and
            not (table.contains(startConnectedIdsOut, targetId) and table.contains(targetConnectedIdsIncoming, startId)) and
            (#startConnectedIds >= 3) and
            (#targetConnectedIds == 2)
     then
        -- one way backward
        return 2
    elseif
        table.contains(startConnectedIdsIncoming, targetId) and table.contains(targetConnectedIdsOut, startId) and
            table.contains(startConnectedIdsOut, targetId) and
            table.contains(targetConnectedIdsIncoming, startId) and
            (#startConnectedIds >= 3) and
            (#targetConnectedIds == 2)
     then
        -- two way
        return 3
    elseif
        table.contains(startConnectedIdsOut, targetId) and not table.contains(targetConnectedIdsIncoming, startId) and
            (#startConnectedIds >= 3)
     then
        -- reverse
        return 4
    else
        return 0
    end
end

--[[
at the moment only supported for directions:
single connection ahead                    1
single connection backward (not reverse)    2
dual connection                            3
]]
function ADGraphManager:getWayPointsInSection(startId, targetId, direction)
    local previousId = startId
    local nextId = targetId
    local sectionWayPoints = {}

    if direction < 1 or direction > 3 then
        return sectionWayPoints
    end

    if not table.contains(sectionWayPoints, previousId) then
        -- add the first wayPoint
        table.insert(sectionWayPoints, previousId)
    end
    local count = 1
    while count < ADGraphManager.MAX_POINTS_IN_SECTION and self:getIsWayPointInSection(nextId, direction) do
        count = count + 1
        table.insert(sectionWayPoints, nextId)
        local nextwayPoint = self:getWayPointById(nextId)

        if nextwayPoint.incoming[1] ~= nil and nextwayPoint.incoming[1] ~= previousId then
            previousId = nextId
            nextId = nextwayPoint.incoming[1]
        elseif nextwayPoint.incoming[2] ~= nil and nextwayPoint.incoming[2] ~= previousId then
            previousId = nextId
            nextId = nextwayPoint.incoming[2]
        elseif nextwayPoint.out[1] ~= nil and nextwayPoint.out[1] ~= previousId then
            previousId = nextId
            nextId = nextwayPoint.out[1]
        elseif nextwayPoint.out[2] ~= nil and nextwayPoint.out[2] ~= previousId then
            previousId = nextId
            nextId = nextwayPoint.out[2]
        else
            break
        end
    end
    if not table.contains(sectionWayPoints, nextId) then
        -- add the last wayPoint
        table.insert(sectionWayPoints, nextId)
    end
    return sectionWayPoints
end

function ADGraphManager:setConnectionBetweenWayPointsInSection(startNodeId, nextNodeId, wayPointsDirection, sendEvent)
    if wayPointsDirection > 0 and  wayPointsDirection < 4 then
        if sendEvent == nil or sendEvent == true then
            -- Propagating way point deletion all over the network
            AutoDriveSectionEvent.sendEvent(AutoDriveSectionEvent.OPERATION_CONNECTION_DIRECTION, startNodeId, nextNodeId, wayPointsDirection)
        else
            local sectionWayPoints = ADGraphManager:getWayPointsInSection(startNodeId, nextNodeId, wayPointsDirection)

            if sectionWayPoints ~= nil and #sectionWayPoints > 2 then
                for i = 1, #sectionWayPoints - 1 do
                    ADGraphManager:setConnectionBetween(
                        ADGraphManager:getWayPointById(sectionWayPoints[i]),
                        ADGraphManager:getWayPointById(sectionWayPoints[i + 1]),
                        wayPointsDirection,
                        false   -- initiated already by event
                    )
                end
            end
        end
    end
end

function ADGraphManager:setWayPointsFlagsInSection(startNodeId, nextNodeId, flags, sendEvent)
    if sendEvent == nil or sendEvent == true then
        -- Propagating way point deletion all over the network
        AutoDriveSectionEvent.sendEvent(AutoDriveSectionEvent.OPERATION_CONNECTION_FLAGS, startNodeId, nextNodeId, flags)
    else
        local wayPointsDirection = ADGraphManager:getIsWayPointJunction(startNodeId, nextNodeId)
        local sectionWayPoints = ADGraphManager:getWayPointsInSection(startNodeId, nextNodeId, wayPointsDirection)
        if sectionWayPoints ~= nil and #sectionWayPoints > 2 then
            for i = 2, #sectionWayPoints - 1 do
                -- do not set start and end wayPoint as these are the connections to other lines
                ADGraphManager:setWayPointFlags(sectionWayPoints[i], flags, false)
            end
        end
    end
end

function ADGraphManager:deleteWayPointsInSection(startNodeId, nextNodeId, sendEvent)
    if sendEvent == nil or sendEvent == true then
        -- Propagating way point deletion all over the network
        AutoDriveSectionEvent.sendEvent(AutoDriveSectionEvent.OPERATION_CONNECTION_DELETE, startNodeId, nextNodeId)
    else
        local wayPointsDirection = ADGraphManager:getIsWayPointJunction(startNodeId, nextNodeId)
        local sectionWayPoints = ADGraphManager:getWayPointsInSection(startNodeId, nextNodeId, wayPointsDirection)
        if sectionWayPoints ~= nil and #sectionWayPoints > 2 then
            local pointsToDelete = {}
            for i = 2, #sectionWayPoints - 1 do
                table.insert(pointsToDelete, sectionWayPoints[i])
            end

            -- delete last wayPoint if not connected to a junction
            local lastWayPointID = sectionWayPoints[#sectionWayPoints]
            local lastWayPoint = self:getWayPointById(lastWayPointID)
            local connectedIds = {}
            for _, incomingId in pairs(lastWayPoint.incoming) do
                if not table.contains(connectedIds, incomingId) then
                    table.insert(connectedIds, incomingId)
                end
            end
            for _, outId in pairs(lastWayPoint.out) do
                if not table.contains(connectedIds, outId) then
                    table.insert(connectedIds, outId)
                end
            end
            if #connectedIds == 1 then
                table.insert(pointsToDelete, lastWayPointID)
            end

            -- sort the wayPoints to delete in descant order to ensure correct linkage deletion
            local sort_func = function(a, b)
                return a > b
            end
            table.sort(pointsToDelete, sort_func)
            for i = 1, #pointsToDelete do
                ADGraphManager:removeWayPoint(pointsToDelete[i], false)
            end
        end
    end
end

function ADGraphManager:deleteWayPointsInSelection(vehicle, sendEvent)
    if sendEvent == nil or sendEvent == true then
        if vehicle.ad.selectionWayPoints and #vehicle.ad.selectionWayPoints > 0 then
            -- delete the wayPoints
            local pointsToDelete = {}
            for i = 1, #vehicle.ad.selectionWayPoints do
                table.insert(pointsToDelete, vehicle.ad.selectionWayPoints[i])
            end
            -- sort the wayPoints to delete in descant order to ensure correct linkage deletion
            local sort_func = function(a, b)
                return a > b
            end
            table.sort(pointsToDelete, sort_func)
            vehicle.ad.selectionWayPoints = {}
            -- Propagating way points deletion all over the network
            AutoDriveDeleteWayPointsEvent.sendEvent(pointsToDelete)
        end
    end
end

function ADGraphManager:deleteColorSelectionWayPoints()
    -- delete the color selection wayPoints in descant order to ensure correct linkage deletion
    local actualID = self:getWayPointsCount()
    local count = 1
    while count < (10000000) and actualID > 1 do
        count = count + 1
        local wp = ADGraphManager:getWayPointById(actualID)
        if wp.colors ~= nil then
            ADGraphManager:removeWayPoint(actualID, false)
            actualID = self:getWayPointsCount() -- removed a wayPoint so check from highest again
        else
            actualID = actualID - 1
        end
    end
end

function ADGraphManager:removeFieldWaypoints(fieldID)
    local network = self:getWayPoints()
    local pointsToDelete = {}
    for i, wp in pairs(network) do
        if bit32.band(wp.flags, AutoDrive.FLAG_FIELD_POINT) > 0 and wp.fieldID == fieldID then
            table.insert(pointsToDelete, wp.id)
        end
    end
    if #pointsToDelete > 0 then
        -- sort the wayPoints to delete in descant order to ensure correct linkage deletion
        local sort_func = function(a, b)
            return a > b
        end
        table.sort(pointsToDelete, sort_func)

        for i = 1, #pointsToDelete do
            ADGraphManager:removeWayPoint(pointsToDelete[i])
        end
    end
    return #pointsToDelete
end

function ADGraphManager:removeNodesWithFlag(flagToRemove)
    local network = self:getWayPoints()
    local pointsToDelete = {}
    for i, wp in pairs(network) do
        if bit32.band(wp.flags, flagToRemove) > 0 then
            table.insert(pointsToDelete, wp.id)
        end
    end

    -- sort the wayPoints to delete in descant order to ensure correct linkage deletion
    local sort_func = function(a, b)
        return a > b
    end
    table.sort(pointsToDelete, sort_func)

    for i = 1, #pointsToDelete do
        ADGraphManager:removeWayPoint(pointsToDelete[i])
    end
end
