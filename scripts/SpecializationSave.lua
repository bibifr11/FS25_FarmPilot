-- [morceau] Save : chargement, sauvegarde et réseau multijoueur. Suite de Specialization.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.

function AutoDrive.initSpecialization()
    -- print("Calling AutoDrive initSpecialization")
    local schema = Vehicle.xmlSchema
    schema:setXMLSpecializationType("AutoDrive")

    schema:register(XMLValueType.FLOAT, "vehicle.AutoDrive#followDistance", "Follow distance for harveste unloading", 1)
    schema:setXMLSpecializationType()

    local schemaSavegame = Vehicle.xmlSchemaSavegame

    for settingName, setting in pairs(AutoDrive.settings) do
        if setting.isVehicleSpecific then
            schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#" .. settingName, setting.text, setting.default)
        end
    end

    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#groups", "groups")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#mode", "mode")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#firstMarker", "firstMarker")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#secondMarker", "secondMarker")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#fpNextField", "FarmPilot Autonome: next field")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#firstMarkerName", "firstMarker name")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#secondMarkerName", "secondMarker name")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpNextFieldName", "FarmPilot Autonome: next field name")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#parkDestinationName", "parkDestination name")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpTool", "FarmPilot Autonome: tool to attach (unique id)")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpNextTool", "FarmPilot Autonome: tool for the next field (unique id)")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpFrontTool", "FarmPilot Autonome: front tool or weight to attach (unique id)")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpNextFrontTool", "FarmPilot Autonome: front tool for the next field (unique id)")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpMassReturn", "FarmPilot Autonome: weight left at its place, taken back at the end (unique id)")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#fpParkSense", "FarmPilot: sense of the first headland of this harvester (+1 / -1), for the unloaders parking along the border")
    schemaSavegame:register(XMLValueType.FLOAT, "vehicles.vehicle(?).AutoDrive#fpParkSenseX", "FarmPilot: where that sense was read (x)")
    schemaSavegame:register(XMLValueType.FLOAT, "vehicles.vehicle(?).AutoDrive#fpParkSenseZ", "FarmPilot: where that sense was read (z)")
    schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#fpHarvestDefaults", "FarmPilot: harvester defaults (restrict to field yes, avoid crop no) applied once")
    schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#fpPipeZero", "FarmPilot: pipe offset counted from 0 (the old default of 0.2 m was put back to 0 once)")
    schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#fpFrontAuto", "FarmPilot Autonome: front weight chosen from the tool weight")
    schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#fpFieldCleared", "FarmPilot Autonome: field line cleared once parked (StateModuleFieldClear.lua)")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpTrailer", "FarmPilot: trailer to attach in the modes with a trailer (unique id)")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpSwapFolder", "FarmPilot: folder of the places for the trailer swap")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpDeliverJobs", "FarmPilot: autonomous pickup and deliver tasks")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpHeaderTractor", "FarmPilot Autonome: vehicle moving the header trailer of a combine (unique id)")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpPickupPhase", "FarmPilot: pickup and deliver phase when saved (load / unload)")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpAutoReturn", "FarmPilot Autonome: on the way back to the parking when saved (park), see AutonomousResumeReturn.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpAutoStage", "FarmPilot Autonome: stage in progress when saved (name:data), resumed at load, see AutonomousResumeStage.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpUnloadStage", "FarmPilot: unloader of a combine going to unload or to park when saved, see AutonomousResumeHeader.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpHeaderFrom", "FarmPilot Autonome: header taken from a header trailer (unique id|unique id), see AutonomousResumeHeader.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpUnloaderFollow", "FarmPilot: unloaders following a combine to its next field, see AutonomousResumeHeader.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpSiloCfg", "FarmPilot: silo compactor settings (direction;width;blade;stop;wait;marker), see SiloCompactorTask.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpSiloJob", "FarmPilot: silo being compacted when saved (x;z of the silo), see SiloCompactorTask.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpLoaderCfg", "FarmPilot: loader settings (source;x:z;target;x:z;quantity), see LoaderJob.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpLoaderJob", "FarmPilot: loader job running when saved (liters already unloaded), see LoaderJob.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpUnloaderPick", "FarmPilot: unloaders chosen by hand for a combine (tractor unique id|trailer,trailer;...), see UnloaderPick.lua")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#fpUnloaderTeam", "FarmPilot: unloaders team of a combine (unique id|trailer|park;...), see AutonomousHarvesterUnloaders.lua")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#fpPickedFrom", "FarmPilot: network point where an unloader was picked automatically (back there at the end of the job without park), see AutonomousHarvesterUnloaders.lua")
    schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#fpPickedFromChopper", "FarmPilot: the unloader picked automatically served a forage harvester (true) or a combine (false), see AutonomousHarvesterUnloaders.lua")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#fillType", "fillType")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#selectedFillTypes", "selectedFillTypes")
    schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#loadByFillLevel", "loadByFillLevel")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#loopCounter", "loopCounter")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#loopsDone", "loopsDone")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#speedLimit", "speedLimit")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#fieldSpeedLimit", "fieldSpeedLimit")
    schemaSavegame:register(XMLValueType.STRING, "vehicles.vehicle(?).AutoDrive#driverName", "driverName")
    schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#active", "active")
    schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#startHelper", "startHelper")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#parkDestination", "parkDestination")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#bunkerUnloadType", "bunkerUnloadType")
    schemaSavegame:register(XMLValueType.INT, "vehicles.vehicle(?).AutoDrive#actualFarmId", "actualFarmId")
    if AutoDrive.automaticUnloadTarget then
        schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#automaticUnloadTarget", "automaticUnloadTarget")
    end
    if AutoDrive.automaticPickupTarget then
        schemaSavegame:register(XMLValueType.BOOL, "vehicles.vehicle(?).AutoDrive#automaticPickupTarget", "automaticPickupTarget")
    end
end

function AutoDrive:onPreLoad(savegame)
    if self.spec_autodrive == nil then
        self.spec_autodrive = AutoDrive
        -- AutoDrive.debugMsg(self, "AutoDrive:onPreLoad")
        -- AutoDriveRegister.addModTranslations(g_i18n)
    end
end

function AutoDrive:onLoad(savegame)
    -- This will run before initial MP sync
    if self.ad == nil then
        self.ad = {}
    end
    self.ad.dirtyFlag = self:getNextDirtyFlag()
    self.ad.smootherDriving = {}
    self.ad.smootherDriving.lastMaxSpeed = 0
    self.ad.groups = {}
    self.ad.currentHelper = nil

    self.ad.distances = {}
    self.ad.distances.wayPoints = nil
    self.ad.distances.closest = {}
    self.ad.distances.closest.wayPoint = -1
    self.ad.distances.closest.distance = 0
    self.ad.distances.closestNotReverse = {}
    self.ad.distances.closestNotReverse.wayPoint = -1
    self.ad.distances.closestNotReverse.distance = 0

    self.ad.lastDrawPosition = {x = 0, z = 0}

    self.ad.stateModule = ADStateModule:new(self)
    self.ad.recordingModule = ADRecordingModule:new(self)
    self.ad.trailerModule = ADTrailerModule:new(self)
    self.ad.taskModule = ADTaskModule:new(self)
    self.ad.drivePathModule = ADDrivePathModule:new(self)
    self.ad.specialDrivingModule = ADSpecialDrivingModule:new(self)
    self.ad.collisionDetectionModule = ADCollisionDetectionModule:new(self)
    self.ad.trafficYieldModule = ADTrafficYieldModule:new(self)
    self.ad.obstacleDetourModule = ADObstacleDetourModule:new(self)
    self.ad.approachModule = ADApproachModule:new(self)
    self.ad.cornerModule = ADCornerModule:new(self)
    self.ad.avoidModule = ADAvoidModule:new(self)
    self.ad.pathFinderModule = PathFinderModule:new(self)
    if self.spec_locomotive then
        self.ad.trainModule = ADTrainModule:new(self)
    end

    self.ad.modes = {}
    self.ad.modes[AutoDrive.MODE_DRIVETO] = DriveToMode:new(self)
    self.ad.modes[AutoDrive.MODE_DELIVERTO] = UnloadAtMode:new(self)
    self.ad.modes[AutoDrive.MODE_PICKUPANDDELIVER] = PickupAndDeliverMode:new(self)
    self.ad.modes[AutoDrive.MODE_LOAD] = LoadMode:new(self)
    self.ad.modes[AutoDrive.MODE_BGA] = BGAMode:new(self)
    self.ad.modes[AutoDrive.MODE_UNLOAD] = CombineUnloaderMode:new(self)
    self.ad.modes[AutoDrive.MODE_AUTONOMOUS] = AutonomousMode:new(self)
    if CompactMode ~= nil then self.ad.modes[AutoDrive.MODE_COMPACT] = CompactMode:new(self) end -- (16/11) mode « Tassage », voir SiloCompactorTask.lua
    if LoaderMode ~= nil then self.ad.modes[AutoDrive.MODE_LOADER] = LoaderMode:new(self) end -- (16/11) mode « Chargeur », voir LoaderMode.lua

    self.ad.onRouteToPark = false
    self.ad.onRouteToRefuel = false
    self.ad.onRouteToRepair = false
    self.ad.isStoppingWithError = false
    self.ad.isCpEmpty = false
    self.ad.isCpFull = false
    self.ad.isAIJobFinished = false

    AutoDrive.resetMouseSelections(self)
end

function AutoDrive:onPostLoad(savegame)
    -- This will run before initial MP sync
    --print("Running post load for vehicle: " .. self:getName())
    if self.ad == nil then
        return
    end

    for groupName, _ in pairs(ADGraphManager:getGroups()) do
        self.ad.groups[groupName] = false
    end

    if self.isServer then
        if savegame ~= nil then

-- Logging.info("[AD] AutoDrive:onPostLoad savegame.xmlFile ->%s<-", tostring(savegame.xmlFile))
            local xmlFile = savegame.xmlFile
            -- local xmlFile = loadXMLFile("vehicleXML", savegame.xmlFile)
            local key = savegame.key .. ".AutoDrive"
-- Logging.info("[AD] AutoDrive:onPostLoad key ->%s<-", tostring(key))
            -- print("Trying to load xml keys from: " .. key)

            self.ad.stateModule:readFromXMLFile(xmlFile, key)
            if ADFieldPark ~= nil and ADFieldPark.loadSense ~= nil then FarmPilotCall(ADFieldPark.loadSense, self, xmlFile, key) end -- sens de fourrière gardé, voir FieldParkModuleHarvester.lua
            AutoDrive.readVehicleSettingsFromXML(self, xmlFile, key)
            self.ad.fpHarvestDefaultsDone = xmlFile:getValue(key .. "#fpHarvestDefaults") == true
            FarmPilotCall(AutoDrive.fpPipeZero, self, xmlFile, key)

            if xmlFile:hasProperty(key) then
                local groupString = xmlFile:getValue(key .. "#groups")
                if groupString ~= nil then
                    local groupTable = string.split(groupString, ";")
                    for _, groupCombined in pairs(groupTable) do
                        local groupNameAndBool = string.split(groupCombined, ",")
                        if tonumber(groupNameAndBool[2]) >= 1 then
                            self.ad.groups[groupNameAndBool[1]] = true
                        else
                            self.ad.groups[groupNameAndBool[1]] = false
                        end
                    end
                end
            end
        end

        self.ad.noMovementTimer = AutoDriveTON:new()
        self.ad.driveForwardTimer = AutoDriveTON:new()

        if not (AIJobFieldWork and AIJobFieldWork.getPricePerMs) then
            Logging.error("[AD] AutoDrive:onPostLoad AIJobFieldWork not found!")
        end
    end

    if self.ad.typeIsConveyorBelt == nil then
        if self.type and self.type.name and self.type.name == "conveyorBelt" then
            self.ad.typeIsConveyorBelt = true
        else
            self.ad.typeIsConveyorBelt = false
        end
    end

    -- sugarcane harvester need special consideration
    if self.spec_pipe ~= nil and self.spec_enterable ~= nil and self.spec_combine ~= nil then
        if self.typeName == "combineCutterFruitPreparer" then
            local _, vehicleFillCapacity, _, _ = AutoDrive.getObjectFillLevels(self)
            self.ad.isSugarcaneHarvester = vehicleFillCapacity == math.huge
        end
    end

    -- harvester types
    local isValidHarvester = AutoDrive.setCombineType(self)
    if isValidHarvester then
        ADHarvestManager:registerHarvester(self)
    end

    if self.ad.settings == nil then
        AutoDrive.copySettingsToVehicle(self)
    end
    if isValidHarvester and AutoDrive.fpHarvesterDefaults ~= nil then
        FarmPilotCall(AutoDrive.fpHarvesterDefaults, self)
    end

    self.ad.foldStartTime = 0
    self.ad.ALDelayStartTime = 0

    -- Pure client side state
    self.ad.nToolTipWait = 300
    self.ad.sToolTip = ""
    self.ad.destinationFilterText = ""

    self.ad.showingMouse = false

    self.ad.lastMouseState = false
    -- Creating a new transform on front of the vehicle
    self.ad.frontNode = createTransformGroup(self:getName() .. "_frontNode")
    link(self.components[1].node, self.ad.frontNode)
    setTranslation(self.ad.frontNode, 0, 0, self.size.length / 2 + self.size.lengthOffset + 0.75)

    local x, y, z = getWorldTranslation(self.components[1].node)
    self.ad.lastDrawPosition = {x = x, z = z}

    if self.spec_enterable ~= nil and self.spec_enterable.cameras ~= nil then
        for _, camera in pairs(self.spec_enterable.cameras) do
            camera.storedIsRotatable = camera.isRotatable
        end
    end
end

function AutoDrive:onWriteStream(streamId, connection)
    if self.ad == nil then
        return
    end

    local count = 0
    for _, setting in pairs(AutoDrive.settings) do
        if setting ~= nil and setting.isVehicleSpecific and not setting.isUserSpecific then
            count = count + 1
        end
    end

    streamWriteUInt16(streamId, count)

    for settingName, setting in pairs(AutoDrive.settings) do
        if setting ~= nil and setting.isVehicleSpecific and not setting.isUserSpecific then
            streamWriteString(streamId, settingName)
            streamWriteUInt16(streamId, AutoDrive.getSettingState(settingName, self))
        end
    end

    self.ad.stateModule:writeStream(streamId)
    if self.ad.stateModule:isActive() and self.ad.currentHelper ~= nil then
        streamWriteUInt8(streamId, self.ad.currentHelper.index)
    else
        streamWriteUInt8(streamId, 0)
    end
end

function AutoDrive:onReadStream(streamId, connection)
    if self.ad == nil then
        return
    end

    local count = streamReadUInt16(streamId)
    for i = 1, count do
        local settingName = streamReadString(streamId)
        local value = streamReadUInt16(streamId)
        if self.ad.settings[settingName] == nil then
            Logging.warning("[AutoDrive] AutoDrive:onReadStream() encountered unknown setting " .. tostring(settingName))
        else
            self.ad.settings[settingName].current = value
            self.ad.settings[settingName].new = value
        end
    end

    self.ad.stateModule:readStream(streamId)
    local helperIndex = streamReadUInt8(streamId)
    if helperIndex > 0 then
        -- in case we receive a helper index greater then actual number of helpers, we need to increase the number of helpers
        AutoDrive.checkAddHelper(self, helperIndex) -- use helper with index helperIndex
    end
end

function AutoDrive:onReadUpdateStream(streamId, timestamp, connection)
    if self.ad == nil then
        return
    end
    if connection:getIsServer() then
        if streamReadBool(streamId) then
            self.ad.stateModule:readUpdateStream(streamId)

            local currentHelperIndex = self.ad.stateModule:getCurrentHelperIndex()
            if self.ad.currentHelper == nil or currentHelperIndex <= 0 then
                -- in case we receive a helper index greater then actual number of helpers, we need to increase the number of helpers
                AutoDrive.checkAddHelper(self, currentHelperIndex) -- use helper with index helperIndex
            end

        end
    end
end

function AutoDrive:onWriteUpdateStream(streamId, connection, dirtyMask)
    if self.ad == nil then
        return
    end
    if not connection:getIsServer() then
        if streamWriteBool(streamId, bit32.band(dirtyMask, self.ad.dirtyFlag) ~= 0) then
            self.ad.stateModule:writeUpdateStream(streamId)
        end
    end
end

function AutoDrive:saveToXMLFile(xmlFile, key, usedModNames)
    if self.ad == nil or self.ad.stateModule == nil then
        return
    end
    local adKey = string.gsub(key, "[%w_]+%.AutoDrive$", "AutoDrive")

    --if not xmlFile:hasProperty(key) then
        --xmlFile:setValue(adKey, {})
        --return
    --end

    self.ad.stateModule:saveToXMLFile(xmlFile, adKey)
    if ADFieldPark ~= nil and ADFieldPark.saveSense ~= nil then FarmPilotCall(ADFieldPark.saveSense, self, xmlFile, adKey) end -- sens de fourrière gardé, voir FieldParkModuleHarvester.lua
    AutoDrive.saveVehicleSettingsToXMLFile(self, xmlFile, adKey)
    xmlFile:setValue(adKey .. "#fpPipeZero", true)
    if self.ad.fpHarvestDefaultsDone then
        xmlFile:setValue(adKey .. "#fpHarvestDefaults", true)
    end

    if self.ad.groups ~= nil then
        local combinedString = ""
        for groupName, _ in pairs(ADGraphManager:getGroups()) do
            for myGroupName, value in pairs(self.ad.groups) do
                if groupName == myGroupName then
                    if string.len(combinedString) > 0 then
                        combinedString = combinedString .. ";"
                    end
                    if value == true then
                        combinedString = combinedString .. myGroupName .. ",1"
                    else
                        combinedString = combinedString .. myGroupName .. ",0"
                    end
                end
            end
        end
        xmlFile:setValue(adKey .. "#groups", combinedString)
    end
end
