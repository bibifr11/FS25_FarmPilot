-- [morceau] Types : inscription du mod, des véhicules et des événements. Suite de register.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.

AutoDriveRegister = {}
AutoDriveRegister.version = g_modManager:getModByName(g_currentModName).version

if AutoDrive.ADSpecName == nil then
    AutoDrive.ADSpecName = g_currentModName .. ".AutoDrive"
end

if g_specializationManager:getSpecializationByName("AutoDrive") == nil then
    g_specializationManager:addSpecialization("AutoDrive", "AutoDrive", Utils.getFilename("scripts/AutoDrive.lua", g_currentModDirectory), nil)
end

function AutoDriveRegister.registerAutoDrive()

    if AutoDrive == nil then
        Logging.error("[AD] Unable to add specialization 'AutoDrive'")
        return
    end

    for vehicleType, typeDef in pairs(g_vehicleTypeManager.types) do
        if typeDef ~= nil and vehicleType ~= "horse" and (not typeDef.hasADSpec == true) then
            if AutoDrive.prerequisitesPresent(typeDef.specializations) then
                --Logging.info('[AD] Attached to vehicleType "%s"', vehicleType)
                if typeDef.specializationsByName[AutoDrive.ADSpecName] == nil then
                    g_vehicleTypeManager:addSpecialization(vehicleType, AutoDrive.ADSpecName)
                    typeDef.hasADSpec = true
                end
            end
        end
    end
end

if AutoDrive.ADVDSpecName == nil then
    AutoDrive.ADVDSpecName = g_currentModName .. ".AutoDriveVehicleData"
end

if g_specializationManager:getSpecializationByName("AutoDriveVehicleData") == nil then
	g_specializationManager:addSpecialization("AutoDriveVehicleData", "AutoDriveVehicleData", Utils.getFilename("scripts/Utils/AutoDriveVehicleData.lua", g_currentModDirectory), nil)
end

function AutoDriveRegister.registerVehicleData()

	if AutoDriveVehicleData == nil then
		Logging.error("[AutoDriveVehicleData] Unable to add specialization 'AutoDriveVehicleData'")
		return
	end

	for vehicleType, typeDef in pairs(g_vehicleTypeManager.types) do
		if typeDef ~= nil and vehicleType ~= "horse" and (not typeDef.hasADVDSpec == true) then
			if AutoDriveVehicleData.prerequisitesPresent(typeDef.specializations) then
				if typeDef.specializationsByName[AutoDrive.ADVDSpecName] == nil then
					g_vehicleTypeManager:addSpecialization(vehicleType, AutoDrive.ADVDSpecName)
					typeDef.hasADVDSpec = true
				end
			end
		end
	end
end

if AutoDrive.ADPDSpecName == nil then
    AutoDrive.ADPDSpecName = g_currentModName .. ".AutoDrivePlaceableData"
end

if g_placeableSpecializationManager:getSpecializationByName("AutoDrivePlaceableData") == nil then
	g_placeableSpecializationManager:addSpecialization("AutoDrivePlaceableData", "AutoDrivePlaceableData", Utils.getFilename("scripts/Utils/AutoDrivePlaceableData.lua", g_currentModDirectory), nil)
end

function AutoDriveRegister.registerPlaceableData()

	if AutoDriveVehicleData == nil then
		Logging.error("[AutoDriveVehicleData] Unable to add specialization 'AutoDriveVehicleData'")
		return
	end

    local validPlaceableTypes =
    {
        "baseHusbandry",
        "beehive",
        "beehivePalletSpawner",
        "bunkerSilo",
        "buyingStation",
        "buyingStationManure",
        "chargingStation",
        "chickenHusbandry",
        "constructible",
        "constructibleFarmhouse",
        "cowHusbandry",
        "cowHusbandryBarn",
        "cowHusbandryBarnMilk",
        "cowHusbandryBarnMilkFeedingRobot",
        "cowHusbandryPasture",
        "cowHusbandryPastureStraw",
        "decoObject",
        "destructible",
        "factory",
        "farmhouse",
        "garageSolarPanels",
        "garageWorkshop",
        "garageWorkshopSolarPanels",
        "greenhouse",
        "heapSpawner",
        "horseHusbandry",
        "horseHusbandryPasture",
        "manureHeap",
        "objectStorage",
        "pigHusbandry",
        "pigHusbandryPasture",
        "productionPoint",
        "sellingStation",
        "sheepHusbandry",
        "silo",
        "siloExtension",
        "simplePlaceable",
        "toolShed",
        "warehouse",
        "weighingStation",
        "workshop"
    }

    local count = 0
	for placeableType, typeDef in pairs(g_placeableTypeManager.types) do
        for _, validPlaceableType in pairs(validPlaceableTypes) do
            if placeableType == validPlaceableType and (not typeDef.hasADPDpec == true) then
                if AutoDrivePlaceableData.prerequisitesPresent(typeDef.specializations) then
                    if typeDef.specializationsByName[AutoDrive.ADPDSpecName] == nil then
                        g_placeableTypeManager:addSpecialization(placeableType, AutoDrive.ADPDSpecName)
                        typeDef.hasADPDpec = true
                        count = count + 1
                        break
                    end
                end
            end
        end
    end
    Logging.info("AutoDrive registered %d placeable Types.", count)
end

-- We need this for network debug functions
EventIds.eventIdToName = {}

for eName, eId in pairs(EventIds) do
	if string.sub(eName, 1, 6) == "EVENT_" then
		EventIds.eventIdToName[eId] = eName
	end
end

function AutoDriveRegister:loadMap(name)
	Logging.info("[AutoDrive] Loaded mod version %s (by Stephan). Full version number: %s", self.version, AutoDrive.version)
end

function AutoDriveRegister:deleteMap()
end

function AutoDriveRegister:keyEvent(unicode, sym, modifier, isDown)
end

function AutoDriveRegister:mouseEvent(posX, posY, isDown, isUp, button)
end

function AutoDriveRegister:update(dt)
    -- FarmPilot : prévient le joueur une fois que la partie tourne
    if AutoDriveRegister.originalDisabled and not AutoDriveRegister.originalDisabledShown and g_currentMission ~= nil and g_currentMission.isRunning then
        AutoDriveRegister.originalDisabledShown = true
        FarmPilotCall(function()
            g_currentMission:showBlinkingWarning("FarmPilot : AutoDrive désactivé, retirez FS25_AutoDrive de vos mods / AutoDrive disabled, remove FS25_AutoDrive from your mods", 10000)
        end)
    end
end

function AutoDriveRegister:draw()
end

--Knowledge to register translations in l10n space and to use the helpLineManager taken from the Seasons mod (Thank you!)
function AutoDriveRegister.onMissionWillLoad(i18n)
	AutoDriveRegister.addModTranslations(i18n)
end

function AutoDriveValidateVehicleTypes(TypeManager)
	AutoDriveRegister.onMissionWillLoad(g_i18n)
end

---Copy our translations to global space.
function AutoDriveRegister.addModTranslations(i18n)
	-- We can copy all our translations to the global table because we prefix everything with ad_ or have unique names with 'AD' in it.
	-- The mod-based l10n lookup only really works for vehicles, not UI and script mods.
	local global = getfenv(0).g_i18n.texts

	for key, text in pairs(i18n.texts) do
		global[key] = text
	end
end

function AutoDriveLoadedMission(mission, superFunc, node)
	superFunc(mission, node)

	if mission.cancelLoading then
		return
	end
end

-- FarmPilot : débranche le mod AutoDrive d'origine (voir check)
local function removeTypeSpec(manager, specName, flagName)
    if manager == nil or manager.types == nil then
        return 0
    end
    local count = 0
    for _, typeDef in pairs(manager.types) do
        if typeDef.specializationsByName ~= nil and typeDef.specializationsByName[specName] ~= nil then
            local spec = typeDef.specializationsByName[specName]
            typeDef.specializationsByName[specName] = nil
            for i = #typeDef.specializationNames, 1, -1 do
                if typeDef.specializationNames[i] == specName then
                    table.remove(typeDef.specializationNames, i)
                end
            end
            for i = #typeDef.specializations, 1, -1 do
                if typeDef.specializations[i] == spec then
                    table.remove(typeDef.specializations, i)
                end
            end
            typeDef[flagName] = nil
            count = count + 1
        end
    end
    return count
end

function AutoDriveRegister.disableOriginalAutoDrive()
    local vehicleTypes = removeTypeSpec(g_vehicleTypeManager, "FS25_AutoDrive.AutoDrive", "hasADSpec")
    removeTypeSpec(g_vehicleTypeManager, "FS25_AutoDrive.AutoDriveVehicleData", "hasADVDSpec")
    removeTypeSpec(g_placeableTypeManager, "FS25_AutoDrive.AutoDrivePlaceableData", "hasADPDpec")

    -- écouteurs AutoDrive et AutoDriveRegister du mod d'origine (reconnus par leur nom de spécialisation)
    local removed = 0
    local listeners = g_modEventListeners
    if type(listeners) == "table" then
        for i = #listeners, 1, -1 do
            local l = listeners[i]
            if type(l) == "table" and l ~= AutoDrive and l ~= AutoDriveRegister
                and (l.ADSpecName == "FS25_AutoDrive.AutoDrive"
                    or (type(l.registerAutoDrive) == "function" and type(l.registerVehicleData) == "function")) then
                table.remove(listeners, i)
                removed = removed + 1
            end
        end
    end

    -- les autres mods qui cherchent FS25_AutoDrive trouvent FarmPilot
    FarmPilotCall(function()
        if _G[g_currentModName] ~= nil then
            _G["FS25_AutoDrive"] = _G[g_currentModName]
        end
    end)

    -- textes : ceux d'AutoDrive sont recopiés après les nôtres, on remet les nôtres en dernier
    TypeManager.validateTypes = Utils.appendedFunction(TypeManager.validateTypes, function()
        AutoDriveRegister.addModTranslations(g_i18n)
    end)

    AutoDriveRegister.originalDisabled = true
end

local function check()
    if AutoDrive == nil then
        Logging.error("[AD] AutoDriveRegister.check Unable to add specialization 'AutoDrive'")
        return
    end

    -- FarmPilot : AutoDrive d'origine aussi activé -> FarmPilot le débranche et marche seul.
    -- Le jeu charge FS25_AutoDrive avant FS25_FarmPilot : on retire ce qu'il a déjà posé
    -- (ses spécialisations sur les types de véhicules et de bâtiments, ses écouteurs du jeu).
    -- Ses crochets du jeu sont posés dans son loadMap, qui ne sera donc jamais appelé.
    if g_modIsLoaded ~= nil and g_modIsLoaded["FS25_AutoDrive"] == true then
        AutoDriveRegister.disableOriginalAutoDrive()
    end

    if g_currentModName then
        if g_currentModName == "FS25_FarmPilot" then
            if AutoDrive.currentModName == nil then
                AutoDrive.currentModName = g_currentModName

                -- Mission00.loadMission00Finished = Utils.overwrittenFunction(Mission00.loadMission00Finished, AutoDriveLoadedMission)
                TypeManager.validateTypes = Utils.prependedFunction(TypeManager.validateTypes, AutoDriveValidateVehicleTypes)
                addModEventListener(AutoDriveRegister)
                addModEventListener(AutoDrive)
                -- FarmPilot : les autres mods (Courseplay, addons...) cherchent AutoDrive sous FS25_AutoDrive
                FarmPilotCall(function()
                    if _G["FS25_AutoDrive"] == nil and _G[g_currentModName] ~= nil then
                        _G["FS25_AutoDrive"] = _G[g_currentModName]
                    end
                end)
                -- first iteration to register AD to vehicle types
                AutoDriveRegister.registerAutoDrive()
                AutoDriveRegister.registerVehicleData()
                AutoDriveRegister.registerPlaceableData()
            end
        else
            Logging.error("[AD] ERROR: AutoDriveRegister.check g_currentModName %s", tostring(g_currentModName))
            local args = {text = "FarmPilot: Wrong mod file name / Mauvais nom de fichier " .. g_currentModName .. " <--> FS25_FarmPilot"}
            local dialog = g_gui:showDialog("InfoDialog")
            if dialog then
                dialog.target:setDialogType(Utils.getNoNil(args.dialogType, DialogElement.TYPE_WARNING))
                dialog.target:setText(args.text)
                dialog.target:setCallback(args.callback, args.target, args.args)
                dialog.target:setButtonTexts(args.okText)
                dialog.target:setButtonAction(args.buttonAction)
            end
            return
        end
    end
end

check()
