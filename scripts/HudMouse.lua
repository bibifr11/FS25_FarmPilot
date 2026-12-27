-- [morceau] Mouse : souris sur le HUD et édition du réseau. Suite de Hud.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then AutoDriveHud = nil end -- [morceau]

function AutoDriveHud:isMouseOverHud( x, y)
	--- Checks if a hud element was hit.
    local focusVehicle = AutoDrive.getADFocusVehicle()
	if focusVehicle ~= nil then
        if focusVehicle.ad and focusVehicle.ad.stateModule then
            if AutoDrive.getSetting("showHUD") then
                if AutoDrive.Hud and AutoDrive.Hud.hudElements then
                    for i= 1,#AutoDrive.Hud.hudElements do 
                        if AutoDrive.Hud.hudElements[i]:hit(x, y, 0) then 
                            return true
                        end
                    end
                end
            end
        end
    end
end

function AutoDriveHud:mouseEventOnHudElements(vehicle, posX, posY, isDown, isUp, button)
	-- returns "handled"
	if self.hudElements ~= nil then
		-- Start with highest layer value (last in array), and then iterate backwards.
		for i = #self.hudElements, 1, -1 do
			local element = self.hudElements[i]
			local layer = element.layer
			local mouseEventHandled, silent = element:mouseEvent(vehicle, posX, posY, isDown, isUp, button, layer)
			if mouseEventHandled then
				-- Maybe a PullDownList have been expanded/collapsed, so need to refresh layer sequence
				self:refreshHudElementsLayerSequence()
				if silent == nil or silent == false then
					AutoDrive.playSample(AutoDrive.mouseClickSample, 0.45)
				end
				return true -- handled
			end
		end
	end
	if AutoDrive.pullDownListExpanded > 0 and button >= 1 and button <= 3 and isUp then
		AutoDrive.Hud:closeAllPullDownLists(vehicle)
	end
	if self.isMoving then
		if (button == 1 and isUp) or not AutoDrive.isMouseActiveForHud() then
			self:stopMovingHud()
		else
			self:moveHud(posX, posY)
		end
		return true -- handled
	end
	return false -- not handled
end

function AutoDriveHud:mouseEventHandleSelection(vehicle, isUp, button)
	if
		not AutoDrive.leftLSHIFTmodifierKeyPressed
		and not AutoDrive.leftCTRLmodifierKeyPressed
		and AutoDrive.leftALTmodifierKeyPressed 
		and not AutoDrive.rightSHIFTmodifierKeyPressed
		and vehicle.ad.newcreated == nil
		and vehicle.ad.selectedNodeId ~= nil
		then
		-- selected node and LALT pressed       
		AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent selection start")
        vehicle.ad.selectionRange = vehicle.ad.selectionRange or 1	-- start with 1m range
		AutoDrive.mouseWheelActive = true
		if button == 4 and isUp and vehicle.ad.selectionRange > 1 then
			AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent decrement")
			-- decrement range
			vehicle.ad.selectionActive = true
			vehicle.ad.selectionRange = vehicle.ad.selectionRange - 0.5
			vehicle.ad.selectionWayPoints = self:getSelectionWayPoints(vehicle)
		elseif button == 5 and isUp and vehicle.ad.selectionRange < AutoDrive.drawDistance / 2 then
			AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent increment")
			-- increment range
			vehicle.ad.selectionActive = true
			vehicle.ad.selectionRange = vehicle.ad.selectionRange + 0.5
			vehicle.ad.selectionWayPoints = self:getSelectionWayPoints(vehicle)
		elseif vehicle.ad.selectionActive then
			-- activated again
			vehicle.ad.selectionWayPoints = self:getSelectionWayPoints(vehicle)
		end
		if button == 1 and isUp and vehicle.ad.selectionActive then
			-- delete selected wayPoints
			AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent delete selection")
			ADGraphManager:deleteWayPointsInSelection(vehicle)
			vehicle:resetWayPointsDistance()
			vehicle.ad.selectedNodeId = nil
		end
	else
		-- clear selection wayPoints
		if vehicle.ad.selectionWayPoints and #vehicle.ad.selectionWayPoints > 0 then
			for _, wayPointId in pairs(vehicle.ad.selectionWayPoints) do
				local wayPoint = ADGraphManager:getWayPointById(wayPointId)
				wayPoint.isSelected = false
			end
			vehicle.ad.selectionWayPoints = {}
		end
	end
end

function AutoDriveHud:mouseEventResetSelectedNode(vehicle)
    if
        not AutoDrive.leftLSHIFTmodifierKeyPressed
        and not AutoDrive.leftCTRLmodifierKeyPressed
        and not AutoDrive.leftALTmodifierKeyPressed
        and not AutoDrive.rightSHIFTmodifierKeyPressed
        and vehicle.ad.newcreated ~= nil 
        and vehicle.ad.selectedNodeId == vehicle.ad.newcreated
        then
        -- if LCTRL is not pressed - no auto-connect to previous created new point, disable selected point
        AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent selectedNodeId = nil")
        vehicle.ad.selectedNodeId = nil
        vehicle.ad.newcreated = nil
    end
end

function AutoDriveHud:mouseEventFindHoveredNode(vehicle)
    -- try to get a waypoint in mouse range
    for _, point in pairs(vehicle:getWayPointsInRange(0, AutoDrive.drawDistance)) do
        if AutoDrive.mouseIsAtPos(point, 0.01) then
            vehicle.ad.hoveredNodeId = point.id
            return
        end
    end
end

function AutoDriveHud:mouseEventCreateSplineInterpolation(vehicle)
    if vehicle.ad.selectedNodeId ~= nil and vehicle.ad.selectedNodeId ~= vehicle.ad.hoveredNodeId then
        AutoDrive:createSplineInterpolationBetween(ADGraphManager:getWayPointById(vehicle.ad.selectedNodeId), ADGraphManager:getWayPointById(vehicle.ad.hoveredNodeId))
    end
end

function AutoDriveHud:mouseEventConnectWaypoints(vehicle, connectDual)
    if vehicle.ad.selectedNodeId ~= vehicle.ad.hoveredNodeId then
        local reverseDirection = AutoDrive.rightSHIFTmodifierKeyPressed

        if not table.contains(ADGraphManager:getWayPointById(vehicle.ad.selectedNodeId).out, vehicle.ad.hoveredNodeId) then
            -- connect selected point with hovered point

            if AutoDrive.splineInterpolation ~= nil and AutoDrive.splineInterpolation.valid and AutoDrive.splineInterpolation.waypoints ~= nil and #AutoDrive.splineInterpolation.waypoints > 2 then
                local waypoints = {}
                local lastHeight = ADGraphManager:getWayPointById(vehicle.ad.selectedNodeId).y
                for wpId, wp in pairs(AutoDrive.splineInterpolation.waypoints) do
                    if wpId ~= 1 and wpId < (#AutoDrive.splineInterpolation.waypoints - 1) then
                        if math.abs(wp.y - lastHeight) > 1 then -- prevent point dropping into the ground in case of bridges etc
                            wp.y = lastHeight
                        end
                        table.insert(waypoints, {x=wp.x, y=wp.y, z=wp.z})
                        lastHeight = wp.y
                    end
                end

                ADGraphManager:createSplineConnection(vehicle.ad.selectedNodeId, waypoints, vehicle.ad.hoveredNodeId, connectDual)
            else
                AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent toggleConnectionBetween 1 vehicle.ad.selectedNodeId %d vehicle.ad.hoveredNodeId %d", vehicle.ad.selectedNodeId, vehicle.ad.hoveredNodeId)
                ADGraphManager:toggleConnectionBetween(ADGraphManager:getWayPointById(vehicle.ad.selectedNodeId), ADGraphManager:getWayPointById(vehicle.ad.hoveredNodeId), reverseDirection, connectDual)
            end

            AutoDrive.splineInterpolationUserCurvature = nil
        else
            AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent toggleConnectionBetween 1 vehicle.ad.selectedNodeId %d vehicle.ad.hoveredNodeId %d", vehicle.ad.selectedNodeId, vehicle.ad.hoveredNodeId)
            ADGraphManager:toggleConnectionBetween(ADGraphManager:getWayPointById(vehicle.ad.selectedNodeId), ADGraphManager:getWayPointById(vehicle.ad.hoveredNodeId), reverseDirection, connectDual)
        end
    end    
    AutoDrive.playSample(AutoDrive.selectedWayPointSample, 0.75)
    
    -- unselect point
    AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent unselect point selectedNodeId = nil")
    vehicle.ad.selectedNodeId = nil
    return true
end

function AutoDriveHud:mouseEventSelectWaypoint(vehicle)
    -- select point
    -- no selectedNodeId: hoveredNodeId is now selectedNodeId
    vehicle.ad.selectedNodeId = vehicle.ad.hoveredNodeId
    AutoDrive.splineInterpolationUserCurvature = nil
    AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent select point selectedNodeId %d", vehicle.ad.selectedNodeId)
    
    AutoDrive.playSample(AutoDrive.selectedWayPointSample, 0.75)

    -- color assignment goes in here
    if AutoDrive.getSetting("colorAssignmentMode") and g_server ~= nil and g_client ~= nil and g_dedicatedServer == nil then
        local colorPoint = ADGraphManager:getWayPointById(vehicle.ad.selectedNodeId)
        if colorPoint ~= nil and colorPoint.colors ~= nil then
            AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent point.colors %.3f %.3f %.3f", colorPoint.colors[1], colorPoint.colors[2], colorPoint.colors[3])
            vehicle.ad.selectedColorNodeId = vehicle.ad.selectedNodeId
            vehicle.ad.selectedNodeId = nil
            -- only allowed in single player game
            ADInputManager:input_openColorSettings()
        end
    end
end

function AutoDriveHud:mouseEventSetupAutoConnection(vehicle, isUp, button)
    -- if LCTRL is pressed, you can select a waypoint so that when you will create a new one they will be connected (auto connection to existing waypoint)
    if 
        button == 1
        and isUp
        and not AutoDrive.leftLSHIFTmodifierKeyPressed
        and AutoDrive.leftCTRLmodifierKeyPressed
        and not AutoDrive.leftALTmodifierKeyPressed
        and not AutoDrive.rightSHIFTmodifierKeyPressed
        and vehicle.ad.selectedNodeId == nil
        and vehicle.ad.hoveredNodeId ~= nil
        then
        vehicle.ad.newcreated = vehicle.ad.hoveredNodeId
        vehicle.ad.selectedNodeId = vehicle.ad.newcreated
        AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent auto connection 1 selectedNodeId %d", vehicle.ad.selectedNodeId)
    end
end

function AutoDriveHud:mouseEventSelectOrConnectWaypoint(vehicle, isUp, button)
    -- returns adjustedPaths

    local connectOneWay = not AutoDrive.leftLSHIFTmodifierKeyPressed and not AutoDrive.leftCTRLmodifierKeyPressed and not AutoDrive.leftALTmodifierKeyPressed
    local connectDual = not AutoDrive.leftLSHIFTmodifierKeyPressed and AutoDrive.leftCTRLmodifierKeyPressed and AutoDrive.leftALTmodifierKeyPressed
    if button == 1 and isUp and (connectOneWay or connectDual)
        then
        -- left mouse button to select point / connect to already selected point
        if vehicle.ad.selectedNodeId ~= nil then
            -- point selected - connect
            return self:mouseEventConnectWaypoints(vehicle, connectDual)
        else
            -- select point
            self:mouseEventSelectWaypoint(vehicle)
        end
    end
    return false
end

function AutoDriveHud:mouseEventStartMovingNode(vehicle, isDown, button)
    if
        (button == 2 or button == 3)
        and isDown
        and not AutoDrive.leftLSHIFTmodifierKeyPressed
        and not AutoDrive.leftCTRLmodifierKeyPressed
        and not AutoDrive.leftALTmodifierKeyPressed
        and not AutoDrive.rightSHIFTmodifierKeyPressed
        then
        -- middle or right mouse button to move points - waypoint at mouse position selected to move
        if vehicle.ad.nodeToMoveId == nil then
            vehicle.ad.nodeToMoveId = vehicle.ad.hoveredNodeId
        end
    end
end

function AutoDriveHud:mouseEventMoveNode(vehicle)
    if vehicle.ad.nodeToMoveId ~= nil then
        -- move point at mouse position
        AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent moveNodeToMousePos nodeToMoveId %d", vehicle.ad.nodeToMoveId)
        AutoDrive.moveNodeToMousePos(vehicle.ad.nodeToMoveId)
    end
end

function AutoDriveHud:mouseEventFinishMovingNode(vehicle, isUp, button)
    if
        (button == 2 or button == 3)
        and isUp
        -- leftLSHIFT needed to be checked in changeWayPointPosition
        and not AutoDrive.leftCTRLmodifierKeyPressed
        and not AutoDrive.leftALTmodifierKeyPressed 
        and not AutoDrive.rightSHIFTmodifierKeyPressed
        then
        if vehicle.ad.nodeToMoveId ~= nil then
            -- middle or right mouse button to move points - end of move -> change waypoint coordinates now
            ADGraphManager:changeWayPointPosition(vehicle.ad.nodeToMoveId)
            vehicle.ad.nodeToMoveId = nil
        end
    end
end

function AutoDriveHud:mouseEventToggleWaypointPriority(vehicle, isUp, button, adjustedPaths)
    -- if LSHIFT is pressed, selecting a waypoint will toggle its priority
    if
        button == 1
        and isUp
        and AutoDrive.leftLSHIFTmodifierKeyPressed
        and not AutoDrive.leftCTRLmodifierKeyPressed
        and not AutoDrive.leftALTmodifierKeyPressed
        and not AutoDrive.rightSHIFTmodifierKeyPressed
        and vehicle.ad.hoveredNodeId ~= nil
        and vehicle.ad.selectedNodeId == nil
        and not adjustedPaths
        then
        ADGraphManager:toggleWayPointAsSubPrio(vehicle.ad.hoveredNodeId)
        AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent toggleWayPointAsSubPrio 2 hoveredNodeId %d", vehicle.ad.hoveredNodeId)
    end
end

function AutoDriveHud:mouseEventCreateWaypoint(vehicle, isUp, button)
    if
        vehicle.ad.nodeToMoveId == nil
        and vehicle.ad.hoveredNodeId == nil
        and button == 1
        and isUp
        -- and not AutoDrive.leftLSHIFTmodifierKeyPressed -- sub-priority
        and AutoDrive.leftCTRLmodifierKeyPressed
        -- and not AutoDrive.leftALTmodifierKeyPressed  -- dual connection
        -- and not AutoDrive.rightSHIFTmodifierKeyPressed -- reverse
        then
        local reverseDirection = AutoDrive.rightSHIFTmodifierKeyPressed
        local subPrio = AutoDrive.leftLSHIFTmodifierKeyPressed and not reverseDirection
        local dualConnection = AutoDrive.leftALTmodifierKeyPressed and not reverseDirection

        --For rough depth assertion, we use the closest nodes location as this is roughly in the screen's center
        local closest = vehicle:getClosestWayPoint()
        closest = ADGraphManager:getWayPointById(closest)
        if closest ~= nil then
            local _, _, depth = project(closest.x, closest.y, closest.z)

            local x, y, z = unProject(g_lastMousePosX, g_lastMousePosY, depth)
            -- And just to correct for slope changes, we now set the height to the terrain height
            y = AutoDrive:getTerrainHeightAtWorldPos(x, z)

            local screenX, screenY, depthNew = project(x, y + AutoDrive.drawHeight + AutoDrive.getSetting("lineHeight"), z)

            local maxLoops = 1000
            local minDistance = MathUtil.vector2Length(g_lastMousePosX - screenX, g_lastMousePosY - screenY)
            local minX, minY, minZ = x, y, z
            while minDistance > 0.002 and maxLoops > 0 do
                maxLoops = maxLoops - 1
                if screenY > g_lastMousePosY then
                    depth = depth - 0.0001
                else
                    depth = depth + 0.0001
                end

                x, y, z = unProject(g_lastMousePosX, g_lastMousePosY, depth)
                y = AutoDrive:getTerrainHeightAtWorldPos(x, z)

                screenX, screenY, depthNew = project(x, y + AutoDrive.drawHeight + AutoDrive.getSetting("lineHeight"), z)

                local distance = MathUtil.vector2Length(g_lastMousePosX - screenX, g_lastMousePosY - screenY)
                if distance < minDistance then
                    minX = x
                    minY = y
                    minZ = z
                    minDistance = distance
                end
            end

            if AutoDrive.getSetting("colorAssignmentMode") and g_server ~= nil and g_client ~= nil and g_dedicatedServer == nil then
                -- only allowed in single player game to create the color selection
                AutoDrive.createColorSelectionWayPoints(vehicle)
            else
                local flags = AutoDrive.FLAG_NONE
                if subPrio then
                    flags = AutoDrive.FLAG_SUBPRIO
                end
                local createdId = ADGraphManager:getWayPointsCount() + 1 -- forward calculation for MP and SP
                local out = {}
                local incoming = {}
                local connect = false
                if vehicle.ad.newcreated ~= nil and vehicle.ad.selectedNodeId == vehicle.ad.newcreated then
                    out = {createdId}
                    incoming = {vehicle.ad.selectedNodeId}
                    connect = true
                end

                ADGraphManager:createWayPointWithConnections(minX, minY, minZ, out, incoming, flags, connect, reverseDirection, dualConnection)

                vehicle.ad.newcreated = createdId
                vehicle.ad.selectedNodeId = vehicle.ad.newcreated
                AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent auto connection 2 selectedNodeId %d", vehicle.ad.selectedNodeId)
            end
        end
    end
end

function AutoDriveHud:mouseEventDeleteWaypoint(vehicle, isUp, button, adjustedPaths)
    if
        vehicle.ad.hoveredNodeId ~= nil
        and vehicle.ad.nodeToMoveId == nil
        and vehicle.ad.selectedNodeId == nil
        and not adjustedPaths
        and button == 1
        and isUp
        and not AutoDrive.leftLSHIFTmodifierKeyPressed
        and not AutoDrive.leftCTRLmodifierKeyPressed
        and AutoDrive.leftALTmodifierKeyPressed
        and not AutoDrive.rightSHIFTmodifierKeyPressed
        then
        -- Left alt for deleting the currently hovered node
        AutoDriveHud.debugMsg(vehicle, "AutoDriveHud:mouseEvent removeWayPoint hoveredNodeId %d", vehicle.ad.hoveredNodeId)
        ADGraphManager:removeWayPoint(vehicle.ad.hoveredNodeId)
    end
end

function AutoDriveHud:mouseEvent(vehicle, posX, posY, isDown, isUp, button)
	local mouseActiveForAutoDrive = (AutoDrive.isMouseActiveForHud() or AutoDrive.isMouseActiveForEditor()) and g_inputBinding:getShowMouseCursor()
	if mouseActiveForAutoDrive then
		local mouseEventHandled = false
		if AutoDrive.splineInterpolation ~= nil then
			AutoDrive.splineInterpolation.valid = false
		end
		AutoDrive.mouseWheelActive = false

        if AutoDrive.isMouseActiveForHud() then
    		mouseEventHandled = self:mouseEventOnHudElements(vehicle, posX, posY, isDown, isUp, button)
        end

        if not AutoDrive.isMouseActiveForEditor() then
            -- disable waypoint manipulation
            AutoDrive.resetMouseSelections(vehicle)
        end

        vehicle.ad.hoveredNodeId = nil
        vehicle.ad.sectionWayPoints = {}
        
        local adjustedPaths = false
        if not mouseEventHandled and AutoDrive.isInExtendedEditorMode() and AutoDrive.isMouseActiveForEditor() then
            self:mouseEventHandleSelection(vehicle, isUp, button)
            self:mouseEventResetSelectedNode(vehicle)
            self:mouseEventFindHoveredNode(vehicle)
            self:mouseEventMoveNode(vehicle)

			if vehicle.ad.hoveredNodeId ~= nil then
                -- mouse is hovering over a waypoint
                self:mouseEventCreateSplineInterpolation(vehicle)
                adjustedPaths = self:mouseEventSelectOrConnectWaypoint(vehicle, isUp, button)
                self:mouseEventStartMovingNode(vehicle, isDown, button)
			end
            self:mouseEventFinishMovingNode(vehicle, isUp, button)
            self:mouseEventSetupAutoConnection(vehicle, isUp, button)
            self:mouseEventToggleWaypointPriority(vehicle, isUp, button, adjustedPaths)
            self:mouseEventCreateWaypoint(vehicle, isUp, button)
            self:mouseEventDeleteWaypoint(vehicle, isUp, button, adjustedPaths)
            AutoDrive.handleWayPointSection(vehicle, button, isUp)
		else
			AutoDrive.resetMouseSelections(vehicle)
		end
	else
		AutoDrive.resetMouseSelections(vehicle)
	end

	AutoDrive.mouseWheelActive = AutoDrive.mouseWheelActive or (AutoDrive.pullDownListExpanded ~= 0)
end

function AutoDrive.resetMouseSelections(vehicle)
	if vehicle ~= nil and vehicle.ad ~= nil then
		vehicle.ad.selectedNodeId = nil
		vehicle.ad.nodeToMoveId = nil
		vehicle.ad.hoveredNodeId = nil
		vehicle.ad.newcreated = nil
		vehicle.ad.sectionWayPoints = {}
		vehicle.ad.selectionWayPoints = {}
	end
end

function AutoDrive.handleWayPointSection(vehicle, button, isUp)
	-- AutoDriveHud.debugMsg(vehicle, "AutoDrive.handleWayPointSection vehicle.ad.selectedNodeId %s vehicle.ad.hoveredNodeId %s", tostring(vehicle.ad.selectedNodeId), tostring(vehicle.ad.hoveredNodeId))
    if vehicle.ad.selectedNodeId ~= nil and vehicle.ad.hoveredNodeId ~= nil and vehicle.ad.selectedNodeId ~= vehicle.ad.hoveredNodeId then
        local wayPointsDirection = ADGraphManager:getIsWayPointJunction(vehicle.ad.selectedNodeId, vehicle.ad.hoveredNodeId)
        if wayPointsDirection > 0 and  wayPointsDirection < 4 then
            vehicle.ad.sectionWayPoints = ADGraphManager:getWayPointsInSection(vehicle.ad.selectedNodeId, vehicle.ad.hoveredNodeId, wayPointsDirection)
			-- AutoDriveHud.debugMsg(vehicle, "AutoDrive.handleWayPointSection button %d isUp %s AutoDrive.leftCTRLmodifierKeyPressed %s", button, tostring(isUp), tostring(AutoDrive.leftCTRLmodifierKeyPressed))
            if button == 1 and isUp
                and not AutoDrive.leftLSHIFTmodifierKeyPressed
                and AutoDrive.leftCTRLmodifierKeyPressed
                and not AutoDrive.leftALTmodifierKeyPressed
                and not AutoDrive.rightSHIFTmodifierKeyPressed
                then
                wayPointsDirection = wayPointsDirection + 1
                if wayPointsDirection > 3 then
                    wayPointsDirection = 1
                end
                ADGraphManager:setConnectionBetweenWayPointsInSection(vehicle.ad.selectedNodeId, vehicle.ad.hoveredNodeId, wayPointsDirection)
                vehicle.ad.selectedNodeId = nil -- unselect the current node after action done
            end

            if button == 1 and isUp
                and AutoDrive.leftLSHIFTmodifierKeyPressed
                and not AutoDrive.leftCTRLmodifierKeyPressed
                and not AutoDrive.leftALTmodifierKeyPressed
                and not AutoDrive.rightSHIFTmodifierKeyPressed
                then
                if vehicle.ad.sectionWayPoints ~= nil and #vehicle.ad.sectionWayPoints > 2 then
                    -- 2nd WayPoint is the 1st in section and has the actual Prio ; primaire -> secondaire -> chemin de terre -> primaire + intersection -> secondaire + intersection
                    local sectionWp = ADGraphManager:getWayPointById(vehicle.ad.sectionWayPoints[2])
                    local flags = ADGraphManager:getNextPrioFlags(sectionWp ~= nil and sectionWp.flags or 0)
                    ADGraphManager:setWayPointsFlagsInSection(vehicle.ad.selectedNodeId, vehicle.ad.hoveredNodeId, flags)
                    vehicle.ad.selectedNodeId = nil -- unselect the current node after action done
                end
            end

            if button == 1 and isUp
                and AutoDrive.leftLSHIFTmodifierKeyPressed
                and AutoDrive.leftCTRLmodifierKeyPressed
                and AutoDrive.leftALTmodifierKeyPressed
                and not AutoDrive.rightSHIFTmodifierKeyPressed
                then
                ADGraphManager:deleteWayPointsInSection(vehicle.ad.selectedNodeId, vehicle.ad.hoveredNodeId)
                vehicle.ad.selectedNodeId = nil -- unselect the current node to prevent further deletions nearby by mouse clicks
            end
        end
    end
end

function AutoDrive.moveNodeToMousePos(nodeID)
	local node = ADGraphManager:getWayPointById(nodeID)

	-- First I use project to get a proper depth value for the unproject funtion
	local _, _, depth = project(node.x, node.y + AutoDrive.drawHeight + AutoDrive.getSetting("lineHeight"), node.z)

	if node ~= nil and g_lastMousePosX ~= nil and g_lastMousePosY ~= nil then
		node.x, _, node.z = unProject(g_lastMousePosX, g_lastMousePosY, depth)
		if not AutoDrive.leftLSHIFTmodifierKeyPressed then
			node.y = AutoDrive:getTerrainHeightAtWorldPos(node.x, node.z)
		end
		ADGraphManager:markChanges()
	end
end

function AutoDriveHud:startMovingHud(mouseX, mouseY)
	self.isMoving = true
	self.lastMousePosX = mouseX
	self.lastMousePosY = mouseY
end

function AutoDriveHud:moveHud(posX, posY)
	if self.isMoving then
		local diffX = posX - self.lastMousePosX
		local diffY = posY - self.lastMousePosY
		self:createHudAt(self.posX + diffX, self.posY + diffY)
		self.lastMousePosX = posX
		self.lastMousePosY = posY
	end
end

function AutoDriveHud:stopMovingHud()
	self.isMoving = false
	ADUserDataManager:sendToServer()
end

function AutoDriveHud:getSelectionWayPoints(vehicle)
    local selectionWayPoints = {}
    if vehicle.ad.selectionActive and vehicle.ad.selectedNodeId then
        local selectedWayPoint = ADGraphManager:getWayPointById(vehicle.ad.selectedNodeId)
        for _, elem in pairs(AutoDrive.getWayPointsDistance(vehicle)) do
            local distance = MathUtil.vector2Length(elem.wayPoint.x - selectedWayPoint.x , elem.wayPoint.z - selectedWayPoint.z)
            if distance <= vehicle.ad.selectionRange then
                elem.wayPoint.isSelected = true
                table.insert(selectionWayPoints, elem.wayPoint.id)
            else
                elem.wayPoint.isSelected = false
            end
        end
    end
    return selectionWayPoints
end
