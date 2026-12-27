-- [morceau] Attach : attelage et branchement. Suite de FetchToolTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADFetchToolTask = nil end -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Outil posé sur un porteur
-- ------------------------------------------------------------------------------------------------------------
-- (14/11) l'outil est posé sur un porteur (barre de coupe sur sa remorque porte-barre), pas au sol ; regardé une
-- fois, avant l'attelage (attelé, il n'est plus sur le porteur)
function ADFetchToolTask:isCarried()
    if self.carried == nil then
        self.carried = false
        if ADHeaderFlow ~= nil and ADHeaderFlow.trailerOf ~= nil then
            local ok, trailer = FarmPilotCall(ADHeaderFlow.trailerOf, self.tool)
            self.carried = ok and trailer ~= nil
        end
    end
    return self.carried
end

-- m entre les points d'attelage pour essayer d'atteler
function ADFetchToolTask:attachRange()
    return self:isCarried() and ADFetchToolTask.CARRIED_RANGE or ADFetchToolTask.ATTACH_RANGE
end

-- attelage relevé (le jeu attelle baissé quand rien n'est dit : l'outil posé à 1 m du sol était tiré vers le bas
-- contre son porteur). Mêmes contrôles que l'attelage du jeu ; true = attelé
function ADFetchToolTask:attachRaised(info)
    local vehicle, tool = info.attacherVehicle, info.attachable
    local joints = vehicle.spec_attacherJoints ~= nil and vehicle.spec_attacherJoints.attacherJoints or nil
    local joint = joints ~= nil and joints[info.attacherVehicleJointDescIndex] or nil
    if vehicle.attachImplement == nil or joint == nil or joint.jointIndex ~= 0 then
        return false
    end
    if tool.getActiveInputAttacherJointDescIndex == nil or tool:getActiveInputAttacherJointDescIndex() ~= nil then
        return false
    end
    local ok, err = FarmPilotCall(vehicle.attachImplement, vehicle, tool, info.attachableJointDescIndex, info.attacherVehicleJointDescIndex, nil, nil, false)
    if not ok then
        ADAutonomousManager.log("ERREUR attelage relevé : %s", tostring(err))
    end
    return tool.getAttacherVehicle ~= nil and tool:getAttacherVehicle() == vehicle
end

-- outil relevé tout de suite (attelé par le jeu de la façon habituelle)
function ADFetchToolTask:raiseNow()
    local tool = self.tool
    local attacher = tool.getAttacherVehicle ~= nil and tool:getAttacherVehicle() or nil
    if attacher ~= nil and attacher.getAttacherJointIndexFromObject ~= nil and attacher.setJointMoveDown ~= nil then
        local jointIndex = attacher:getAttacherJointIndexFromObject(tool)
        if jointIndex ~= nil then
            attacher:setJointMoveDown(jointIndex, false)
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Attelage, branchements, outil prêt pour la route
-- ------------------------------------------------------------------------------------------------------------
-- point d'attelage du tracteur et de l'outil retenus pour cet outil (l'attelage avant prend ceux de l'avant)
function ADFetchToolTask:matchPair()
    return ADAutonomousManager.matchJoints(self.vehicle, self.tool, true)
end

-- (11/11) le jeu ne propose pas notre outil (un autre outil plus près d'un autre point d'attelage, position de
-- l'outil pas à jour dans sa liste) : le même contrôle que lui (AttacherJoints.updateVehiclesInAttachRange :
-- distance, hauteur, compatibilité, angle) sur notre point d'attelage et celui de l'outil
function ADFetchToolTask:ownAttachInfo(maxDistanceSq, maxAngle)
    local jointIndex, joint, inputIndex, input = self:matchPair()
    if joint == nil or joint.jointTransform == nil or input == nil or input.node == nil then
        return nil
    end
    if joint.jointIndex ~= nil and joint.jointIndex ~= 0 then
        return nil
    end
    if self.vehicle.getIsAttachingAllowed ~= nil and not self.vehicle:getIsAttachingAllowed(joint) then
        return nil
    end
    if self.tool.getIsInputAttacherActive ~= nil and not self.tool:getIsInputAttacherActive(input) then
        return nil
    end
    local x, y, z = getWorldTranslation(joint.jointTransform)
    local ix, iy, iz = getWorldTranslation(input.node)
    local distSq = (x - ix) * (x - ix) + (z - iz) * (z - iz)
    if distSq >= maxDistanceSq or (y - iy) * (y - iy) >= maxDistanceSq * 4 then
        return nil
    end
    if AttacherJoints.getAttacherJointCompatibility ~= nil then
        local ok, compatible = FarmPilotCall(AttacherJoints.getAttacherJointCompatibility, self.vehicle, joint, self.tool, input)
        if not ok or not compatible then
            return nil
        end
    end
    local d
    if input.attachAngleLimitAxis == 1 then
        d = localDirectionToLocal(input.node, joint.jointTransform, 1, 0, 0)
    elseif input.attachAngleLimitAxis == 2 then
        local _, dy = localDirectionToLocal(input.node, joint.jointTransform, 0, 1, 0)
        d = dy
    else
        local _, _, dz = localDirectionToLocal(input.node, joint.jointTransform, 0, 0, 1)
        d = dz
    end
    if d == nil or d <= maxAngle then
        return nil
    end
    return { attacherVehicle = self.vehicle, attacherVehicleJointDescIndex = jointIndex, attachable = self.tool, attachableJointDescIndex = inputIndex }
end

-- attelage du jeu (comme la touche du joueur) quand l'outil est à portée ; distance : entre les points d'attelage
-- (pour le journal). Raté : self.attachWhy dit ce que le jeu répond.
function ADFetchToolTask:tryAttach(distance)
    local maxDistanceSq = AttacherJoints.MAX_ATTACH_DISTANCE_SQ or 1
    local maxAngle = AttacherJoints.MAX_ATTACH_ANGLE or 0.34202
    local attacherVehicle, attacherJointIndex, attachable, attachableJointIndex, warning = AttacherJoints.updateVehiclesInAttachRange(self.vehicle, maxDistanceSq, maxAngle, true)
    local info
    if attachable == self.tool and attacherVehicle == self.vehicle then
        info = {
            attacherVehicle = attacherVehicle,
            attacherVehicleJointDescIndex = attacherJointIndex,
            attachable = attachable,
            attachableJointDescIndex = attachableJointIndex
        }
    else
        info = self:ownAttachInfo(maxDistanceSq, maxAngle)
        if info == nil then
            if attachable == nil then
                self.attachWhy = warning ~= nil and tostring(warning) or "le jeu ne voit pas l'outil à portée d'attelage"
            else
                self.attachWhy = "le jeu propose un autre attelage"
            end
            return false
        end
    end
    if info.attachable.isAttachAllowed ~= nil then
        local farmId = self.vehicle.getActiveFarm ~= nil and self.vehicle:getActiveFarm() or nil
        local allowed, why = info.attachable:isAttachAllowed(farmId, info.attacherVehicle)
        if not allowed then
            self.attachWhy = why ~= nil and tostring(why) or "attelage refusé par l'outil"
            return false
        end
    end
    local carried = self:isCarried()
    if not (carried and self:attachRaised(info)) then
        local accepted = self.vehicle:attachImplementFromInfo(info)
        local attacher = self.tool.getAttacherVehicle ~= nil and self.tool:getAttacherVehicle() or nil
        if not accepted and attacher ~= self.vehicle then
            self.attachWhy = "attelage refusé par le jeu"
            return false
        end
        if carried then
            self:raiseNow()
        end
    end
    if distance ~= nil and distance > self:attachRange() then
        ADAutonomousManager.log("%s : outil « %s » attelé, le tracteur ne se rapprochait plus (points d'attelage à %.2f m)", tostring(self.vehicle.ad.stateModule:getName()), ADAutonomousManager.toolLabel(self.tool), distance)
    else
        ADAutonomousManager.log("%s : outil « %s » attelé", tostring(self.vehicle.ad.stateModule:getName()), ADAutonomousManager.toolLabel(self.tool))
    end
    self:onAttached()
    return true
end

function ADFetchToolTask:onAttached()
    if self.state ~= ADFetchToolTask.STATE_ATTACHED and ADGraphManager.noteGarageExit ~= nil then
        FarmPilotCall(ADGraphManager.noteGarageExit, self.vehicle, self.tool) -- (18/11) la route suivante sort par le garage de l'outil
    end
    if self.state ~= ADFetchToolTask.STATE_ATTACHED then
        self:setState(ADFetchToolTask.STATE_ATTACHED)
    end
end

-- (07/11) mod d'attelage manuel : flexibles et prise de force branchés comme le joueur
function ADFetchToolTask:connectManual()
    local ok, done = FarmPilotCall(ADAutonomousManager.setManualConnections, self.vehicle, self.tool, true)
    if not ok then
        ADAutonomousManager.log("ERREUR flexibles / prise de force : %s", tostring(done))
    elseif #done > 0 then
        ADAutonomousManager.log("%s : branché (%s)", tostring(self.vehicle.ad.stateModule:getName()), table.concat(done, ", "))
    end
end

-- outil relevé, coupé ; le repli pour la route est celui de FarmPilot (réglage « Replier les outils »)
function ADFetchToolTask:prepareForRoad()
    local tool = self.tool
    if tool.getIsTurnedOn ~= nil and tool:getIsTurnedOn() and tool.setIsTurnedOn ~= nil then
        tool:setIsTurnedOn(false)
    end
    local attacher = tool.getAttacherVehicle ~= nil and tool:getAttacherVehicle() or nil
    if attacher ~= nil and attacher.getAttacherJointIndexFromObject ~= nil and attacher.setJointMoveDown ~= nil then
        local jointIndex = attacher:getAttacherJointIndexFromObject(tool)
        if jointIndex ~= nil then
            attacher:setJointMoveDown(jointIndex, false)
        end
    end
    AutoDrive.resetFoldState(self.vehicle)
    AutoDrive.getAllVehicleDimensions(self.vehicle, true)
end

-- ------------------------------------------------------------------------------------------------------------
-- Fin de la tâche, collisions, texte du HUD
-- ------------------------------------------------------------------------------------------------------------
function ADFetchToolTask:finish(result)
    if self.result ~= nil then
        return
    end
    local pf = self.vehicle.ad ~= nil and self.vehicle.ad.pathFinderModule or nil
    if pf ~= nil and (self.area ~= nil or self.cropFree ~= nil) then
        pf.fpArea = nil
        pf.cropFree = nil
    end
    self.result = result
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end
