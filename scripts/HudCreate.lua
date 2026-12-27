-- [morceau] Create : construction du HUD et de ses boutons. Suite de Hud.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then AutoDriveHud = nil end -- [morceau]

function AutoDriveHud:loadHud()
	if AutoDrive.HudX == nil or AutoDrive.HudY == nil then
		local uiScale = g_gameSettings:getValue("uiScale")
		if AutoDrive.getSetting("guiScale") ~= 0 then
			uiScale = AutoDrive.getSetting("guiScale")
		end

		local numButtons = 7
		local numButtonRows = 2
		local buttonSize = 32
		local iconSize = 32
		local gapSize = 3

		self.width, self.height = getNormalizedScreenValues((numButtons * (gapSize + buttonSize) + gapSize) * uiScale, ((numButtonRows * (gapSize + buttonSize)) + (3 * (gapSize + iconSize)) + 30) * uiScale)
		self.gapWidth, self.gapHeight = getNormalizedScreenValues(uiScale * gapSize, uiScale * gapSize)
		self.posX = 1 - self.width - self.gapWidth
		self.posY = 0.31
		AutoDrive.HudX = self.posX
		AutoDrive.HudY = self.posY
	else
		self.posX = AutoDrive.HudX
		self.posY = AutoDrive.HudY
	end
	self.isMoving = false
	self.isShowingTips = false
	self.stateHud = 0
	self.statesHud = 0
end

function AutoDriveHud:createHudAt(hudX, hudY)
    local vehicle = AutoDrive.getADFocusVehicle()
	local uiScale = g_gameSettings:getValue("uiScale")
	if AutoDrive.getSetting("guiScale") ~= 0 then
		uiScale = AutoDrive.getSetting("guiScale")
	end
	local numButtons = 7
	local numButtonRows = 2
	local buttonSize = 32
	local iconSize = 32
	local gapSize = 3
	local listItemSize = 20
	
	self.headerHeight = AutoDriveHud.defaultHeaderHeight * uiScale
	self.headerExtensionHeight = (AutoDriveHud.extendedHeaderHeight - AutoDriveHud.defaultHeaderHeight) * uiScale

	if self.isShowingTips then
		self.headerHeight = AutoDriveHud.extendedHeaderHeight * uiScale
	end

	self.Background = {}
	self.Buttons = {}
	self.buttonCounter = 0
	self.rows = 1
	self.rowCurrent = 1
	self.cols = 7
	self.colCurrent = 1
	self.buttonCollOffset = 0
	self.pullDownRowOffset = 2

	if AutoDrive.getSetting("wideHUD") then
		self.buttonCollOffset = 7
		self.pullDownRowOffset = 0
		numButtonRows = 0
	end

	-- FarmPilot mode Autonome (07/11) : 4e ligne « Outil suivant » (08/11 : ordre Champ / Outil / Champ suivant / Outil suivant),
	-- le HUD grandit d'une ligne dans ce mode seulement (refait au changement de mode, voir drawHud)
	-- (décidé par drawHud avec le véhicule affiché ; sinon le véhicule suivi)
	-- (09/11) modes avec benne : la même ligne de plus devient « Remorque » (fpRowKind « trailer », voir TrailerHitch.lua)
	-- (10/11) variable locale : self.fpRowKind vide renvoyait la fonction AutoDriveHud.fpRowKind (même nom),
	-- le HUD se croyait en mode Autonome et créait les lignes « Outil avant » sans position (blocage au chargement)
	local fpKind = self.fpForceRowKind
	if fpKind == nil then
		fpKind = AutoDriveHud.fpRowKind(vehicle) or false
	end
	self.fpRowKind = fpKind
	self.fpNextToolRow = self.fpRowKind ~= false and self.fpRowKind ~= "drive" and self.fpRowKind ~= "silo" and self.fpRowKind ~= "loader" -- (15/11) Conduire : ligne « Atteler » à la place d'une ligne vide, HUD de même taille
	local pullDownRows = self.fpNextToolRow and 4 or 3
	-- (10/11) mode Autonome : lignes « Outil avant » et « Outil avant suivant » en plus (6 lignes)
	self.fpFrontRows = self.fpRowKind == "next"
	if self.fpFrontRows then
		pullDownRows = 6
	end
	-- modes avec benne : ligne « Outil avant » (« Masse auto ») en plus, tout en bas, voir Modes/MassAutoModes.lua
	-- (décidé par drawHud avec le véhicule affiché, comme fpForceRowKind)
	if self.fpForceTrailerFront ~= nil then
		self.fpTrailerFront = self.fpForceTrailerFront and self.fpRowKind == "trailer"
	else
		self.fpTrailerFront = AutoDriveHud.fpTrailerFrontWanted(vehicle, self.fpRowKind)
	end
	if self.fpTrailerFront then
		pullDownRows = 5
	end
	if self.fpForceDeliverFront ~= nil then
		self.fpDeliverFront = self.fpForceDeliverFront and self.fpRowKind == "trailer"
	else
		self.fpDeliverFront = AutoDriveHud.fpDeliverFrontWanted(vehicle, self.fpRowKind)
	end
	if self.fpRowKind == "silo" then
		pullDownRows = 4 -- (16/11) mode « Tassage » : Silo / Attente / Outil avant / Outil arrière, voir Hud/HudSilo.lua
	end
	if self.fpRowKind == "loader" then
		pullDownRows = 4 -- (16/11) mode « Chargeur » : Prendre / Vider / Outil / Quantité, voir Hud/HudLoader.lua
	end

	self.borderX, self.borderY = getNormalizedScreenValues(uiScale * gapSize, uiScale * gapSize)
	self.buttonWidth, self.buttonHeight = getNormalizedScreenValues(uiScale * buttonSize, uiScale * buttonSize)
	self.width, self.height = getNormalizedScreenValues(((numButtons + self.buttonCollOffset) * (gapSize + buttonSize) + gapSize) * uiScale, ((numButtonRows * (gapSize + buttonSize)) + (pullDownRows * (gapSize + iconSize)) + gapSize) * uiScale + self.headerHeight)
	self.gapWidth, self.gapHeight = getNormalizedScreenValues(uiScale * gapSize, uiScale * gapSize)
	self.iconWidth, self.iconHeight = getNormalizedScreenValues(uiScale * iconSize, uiScale * iconSize)
	self.listItemWidth, self.listItemHeight = getNormalizedScreenValues(uiScale * listItemSize, uiScale * listItemSize)

	self.posX = math.clamp(hudX, 0, 1 - self.width)
	self.posY = ADHudAnchor.place(self, hudY, pullDownRows) -- bas fixe, grandit vers le haut, voir HudAnchor.lua

	AutoDrive.HudX = self.posX
	AutoDrive.HudY = self.fpAnchorY -- bas voulu, pas le bas affiché (HudAnchor.lua)
	AutoDrive.HudChanged = true

	self.hudElements = {}
	self.fpAutonomousInSlot = false -- FarmPilot : bouton « Parcours Autonome » placé à la place du bouton Courseplay

	self.Speed = "50"
	self.Target = "Not Ready"
    -- AutoDrive.setSettingState("showHUD", 2)
	self.stateHud = 0
	self.statesHud = 0

	-- TODO: deactivated until PR #1862 solved with issue #1886
	self.statesHud = 0

	if ADGraphManager:getMapMarkerById(1) ~= nil then
		self.Target = ADGraphManager:getMapMarkerById(1).name
	end

	local extraRow = self.fpNextToolRow and 1 or 0
	self.row2 = self.posY + (self.pullDownRowOffset + 1) * self.borderY + (self.pullDownRowOffset + 0) * self.buttonHeight
	self.rowFpNextTool = self.posY + (self.pullDownRowOffset + 2) * self.borderY + (self.pullDownRowOffset + 1) * self.buttonHeight
	self.row3 = self.posY + (self.pullDownRowOffset + 2 + extraRow) * self.borderY + (self.pullDownRowOffset + 1 + extraRow) * self.buttonHeight
	self.row4 = self.posY + (self.pullDownRowOffset + 3 + extraRow) * self.borderY + (self.pullDownRowOffset + 2 + extraRow) * self.buttonHeight
	self.rowHeader = self.posY + (self.pullDownRowOffset + 4 + extraRow) * self.borderY + (self.pullDownRowOffset + 3 + extraRow) * self.buttonHeight
	if self.fpFrontRows then
		-- (10/11) de bas en haut : Outil suivant / Outil avant suivant / Champ suivant / Outil / Outil avant / Champ
		local function rowAt(i)
			return self.posY + (self.pullDownRowOffset + i) * self.borderY + (self.pullDownRowOffset + i - 1) * self.buttonHeight
		end
		self.rowFpNextFront = rowAt(2)
		self.rowFpNextTool = rowAt(3)
		self.row3 = rowAt(4)
		self.rowFpFront = rowAt(5)
		self.row4 = rowAt(6)
		self.rowHeader = rowAt(7)
	end

	if self.fpTrailerFront then
		-- de bas en haut : Outil avant / Remorque / produit / 2e destination / 1re destination
		local function rowAt(i)
			return self.posY + (self.pullDownRowOffset + i) * self.borderY + (self.pullDownRowOffset + i - 1) * self.buttonHeight
		end
		self.rowFpFront = rowAt(1)
		self.row2 = rowAt(2)
		self.rowFpNextTool = rowAt(3)
		self.row3 = rowAt(4)
		self.row4 = rowAt(5)
		self.rowHeader = rowAt(6)
	end

	if self.fpRowKind == "silo" then
		-- (16/11) mode « Tassage », 4 lignes de haut en bas : Silo (bouton marqueur) / Attente (roue dentée) /
		-- Outil avant / Outil arrière ; avant le bandeau du titre et la croix, sinon le titre n'est pas collé aux lignes
		local function rowAt(i)
			return self.posY + (self.pullDownRowOffset + i) * self.borderY + (self.pullDownRowOffset + i - 1) * self.buttonHeight
		end
		self.rowSiloRear = rowAt(1)
		self.rowSiloFront = rowAt(2)
		self.row2 = rowAt(3)
		self.row3 = rowAt(3)
		self.row4 = rowAt(4)
		self.rowHeader = rowAt(5)
	end
	if self.fpRowKind == "loader" then
		-- (16/11) mode « Chargeur », 4 lignes de haut en bas : Prendre / Vider / Outil / Quantité
		local function rowAt(i)
			return self.posY + (self.pullDownRowOffset + i) * self.borderY + (self.pullDownRowOffset + i - 1) * self.buttonHeight
		end
		self.rowLoaderQty = rowAt(1)
		self.rowLoaderTool = rowAt(2)
		self.row2 = rowAt(3)
		self.row3 = rowAt(3)
		self.row4 = rowAt(4)
		self.rowHeader = rowAt(5)
	end

	if ADModeGuide ~= nil and ADModeGuide.fitHud ~= nil then ADModeGuide.fitHud(self, uiScale) end -- (18/11) HUD jamais moins haut que la colonne des modes, voir Hud/HudModeGuide.lua
	table.insert(self.hudElements, ADHudIcon:new(self.posX, self.posY - 0 * self.gapHeight, self.width, self.height + 5 * self.gapHeight, "ad_gui.Background", 0, "background"))
	table.insert(self.hudElements, ADHudIcon:new(self.posX, self.rowHeader, self.width, self.headerHeight, "ad_gui.Header", 1, "header"))

	local closeHeight = AutoDriveHud.defaultHeaderHeight * uiScale --0.0177 * uiScale;
	local closeWidth = closeHeight * (g_screenHeight / g_screenWidth)
	self.headerIconWidth = closeWidth
	local posX = self.posX + self.width - (closeWidth * 1.1)
	local posY = self.rowHeader
	-- close crossing
	table.insert(self.hudElements, ADHudButton:new(posX, posY, closeWidth, closeHeight, "input_toggleHud", nil, nil, nil, nil, nil, nil, nil, "", 1, true))

	posX = posX - closeWidth - self.gapWidth
	table.insert(self.hudElements, ADHudButton:new(posX, posY, closeWidth, closeHeight, "input_toggleHudExtension", nil, nil, nil, nil, nil, nil, nil, "", 1, true))

	
	-- (08/11, chaque champ avec son outil, sinon ils sont décalés) mode Autonome, de haut en bas :
	-- Champ / Outil / Champ suivant / Outil suivant. Rang (order) = place depuis le haut, pour les listes ouvertes
	local rowUnload, rowFill, rowNextTool = self.row3, self.row2, self.rowFpNextTool
	local orderUnload, orderFill = nil, nil
	if self.fpRowKind == "next" or self.fpRowKind == "harvester" then
		rowFill, rowUnload, rowNextTool = self.row3, self.rowFpNextTool, self.row2
		orderFill, orderUnload = 3, 4 -- (10/11) Outil avant au rang 2, Outil avant suivant au rang 5
		if self.fpRowKind == "harvester" then orderUnload = 3 end -- moissonneuse : Champ / Barre / Champ suivant / Barre suivante, voir HudHarvester.lua
	elseif self.fpRowKind == "trailer" then
		-- modes avec benne : 1re destination / 2e destination / produit / Remorque (dernière ligne, rang 4)
		rowFill, rowNextTool = self.rowFpNextTool, self.row2
	end

	table.insert(self.hudElements, ADHudButton:new(self.posX + self.gapWidth, self.row4, self.iconWidth, self.iconHeight, "input_toggleAutomaticPickupTarget", nil, nil, nil, nil, nil, nil, nil, "input_ADToggleAutomaticPickupTarget", 1, true))
	local deliverGear = ADHudButton:new(self.posX + self.gapWidth, self.row4, self.iconWidth, self.iconHeight, "input_fpSeederSettings", nil, nil, nil, nil, nil, nil, nil, "gui_fp_deliver_tooltip", 1, false) -- (30/11) Chargement et livraison : roue dentée unique sur la ligne Charger, voir DeliverJobs.lua (hudIconState)
	deliverGear.fpDeliverGear = true
	table.insert(self.hudElements, deliverGear)
	table.insert(self.hudElements, ADHudButton:new(self.posX + self.gapWidth, self.row4, self.iconWidth, self.iconHeight, "input_fpPlanSettings", nil, nil, nil, nil, nil, nil, nil, "gui_fpPlan_tooltip", 1, false)) -- (17/11) mode Autonome : roue dentée « Plan du champ » sur la ligne Champ (à la place du bouton ci-dessus), voir Gui/FieldPlanGUI.lua

	-- 1st destination
	self.targetPullDownList = ADPullDownList:new(self.posX + 2 * self.gapWidth + self.buttonWidth, self.row4, self.iconWidth * 6 + self.gapWidth * 5, self.listItemHeight, ADPullDownList.TYPE_TARGET, 1)
	table.insert(self.hudElements, self.targetPullDownList)

	table.insert(self.hudElements, ADHudButton:new(self.posX + self.gapWidth, rowUnload, self.iconWidth, self.iconHeight, "input_toggleAutomaticUnloadTarget", nil, nil, nil, nil, nil, nil, nil, "input_ADToggleAutomaticUnloadTarget", 1, true))

	local unloadList = ADPullDownList:new(self.posX + 2 * self.gapWidth + self.buttonWidth, rowUnload, self.iconWidth * 6 + self.gapWidth * 5, self.listItemHeight, ADPullDownList.TYPE_UNLOAD, 1)
	unloadList.order = orderUnload
	table.insert(self.hudElements, unloadList)
	-- FarmPilot : mode Autonome, fenêtre « Parcours Autonome ». Normalement à la place du bouton Courseplay (voir AddButton) ;
	-- ici seulement en secours, si ce bouton n'existe pas (même case que le bouton ci-dessus, caché dans ce mode)
	local fpFallback = ADHudButton:new(self.posX + self.gapWidth, rowUnload, self.iconWidth, self.iconHeight, "input_autonomousCourses", nil, nil, nil, nil, nil, nil, nil, "input_ADAutonomousCourses", 1, false)
	fpFallback.fpFallback = true
	table.insert(self.hudElements, fpFallback)
	
	table.insert(self.hudElements, ADHudButton:new(self.posX + self.gapWidth, rowFill, self.iconWidth, self.iconHeight, "input_toggleLoadByFillLevel", nil, nil, nil, nil, nil, nil, nil, "input_ADToggleLoadByFillLevel", 1, true))
	-- (08/11) mode Autonome : roue dentée « Réglages du semoir » à gauche de la ligne « Outil » quand c'est
	-- un semoir (même case que le bouton ci-dessus, caché dans ce mode) ; orange = à régler (départ refusé), verte = validé
	table.insert(self.hudElements, ADHudButton:new(self.posX + self.gapWidth, rowFill, self.iconWidth, self.iconHeight, "input_fpSeederSettings", nil, nil, nil, nil, nil, nil, nil, "gui_ad_seeder_tooltip", 1, false))

	local fillList = ADPullDownList:new(
		self.posX + 2 * self.gapWidth + self.buttonWidth, --+ self.iconWidth * 5 + self.gapWidth*5
		rowFill,
		self.iconWidth * 6 + self.gapWidth * 5,
		self.listItemHeight,
		ADPullDownList.TYPE_FILLTYPE,
		1
	)
	fillList.order = orderFill
	local deliverWait = ADHudButton:new(self.posX + self.gapWidth, rowFill, self.iconWidth, self.iconHeight, "input_toggleAutomaticPickupTarget", nil, nil, nil, nil, nil, nil, nil, "gui_fp_deliver_tooltip", 1, false) -- Chargement et livraison : marqueur de la ligne « Attente », voir DeliverJobs.lua
	deliverWait.fpDeliverWait = true
	table.insert(self.hudElements, deliverWait)
	if self.fpRowKind ~= "harvester" then table.insert(self.hudElements, fillList) end -- moissonneuse : pas de ligne « Outil », voir HudHarvester.lua
	table.insert(self.hudElements, HudHarvesterInfo:new(self.posX + 2 * self.gapWidth + self.buttonWidth, rowFill, self.iconWidth * 6 + self.gapWidth * 5, self.listItemHeight))
	if self.fpRowKind == "trailer" then
		-- remorque à aller atteler au départ (liste des remorques dételées), voir TrailerHitch.lua
		local trailerList = ADPullDownList:new(self.posX + 2 * self.gapWidth + self.buttonWidth, rowNextTool, self.iconWidth * 6 + self.gapWidth * 5, self.listItemHeight, ADPullDownList.TYPE_FILLTYPE, 1)
		if self.fpDeliverFront then
			trailerList.fpFront = true -- Chargement et livraison : « Outil AV : Masse auto » à la place de « Remorque »
		else
			trailerList.fpTrailer = true
		end
		trailerList.order = 4
		table.insert(self.hudElements, trailerList)
		-- roue dentée « Échange de bennes » (dossier des places), voir TrailerSwap.lua
		local swapGear = ADHudButton:new(self.posX + self.gapWidth, rowNextTool, self.iconWidth, self.iconHeight, "input_fpSeederSettings", nil, nil, nil, nil, nil, nil, nil, "gui_ad_trailerSwap_tooltip", 1, false)
		swapGear.fpTrailer = true
		table.insert(self.hudElements, swapGear)
		if self.fpTrailerFront then
			-- « Outil avant : aucun / Masse auto », comme en mode Autonome, voir Modes/MassAutoModes.lua
			local frontList = ADPullDownList:new(self.posX + 2 * self.gapWidth + self.buttonWidth, self.rowFpFront, self.iconWidth * 6 + self.gapWidth * 5, self.listItemHeight, ADPullDownList.TYPE_FILLTYPE, 1)
			frontList.fpFront = true
			frontList.order = 5
			table.insert(self.hudElements, frontList)
		end
	elseif self.fpRowKind == "drive" then
		-- (15/11) Conduire : « Atteler : ... » (remorque ou outil, facultatif) sur la ligne du bas, vide dans ce mode
		local driveList = ADPullDownList:new(self.posX + 2 * self.gapWidth + self.buttonWidth, self.row2, self.iconWidth * 6 + self.gapWidth * 5, self.listItemHeight, ADPullDownList.TYPE_FILLTYPE, 1)
		driveList.fpTrailer = true
		driveList.order = 3
		table.insert(self.hudElements, driveList)
	elseif self.fpRowKind == "loader" then
		if ADLoaderHud ~= nil then ADLoaderHud.addRows(self) end -- (16/11) mode « Chargeur » : 4 lignes, voir Hud/HudLoader.lua
	elseif self.fpRowKind == "silo" then
		if ADSiloHud ~= nil then ADSiloHud.addRows(self) end -- (16/11) mode « Tassage » : lignes Silo et Attente, voir Hud/HudSilo.lua
	elseif self.fpRowKind == "harvester" and ADHarvesterHud ~= nil then
		ADHarvesterHud.addRows(self, rowFill, rowNextTool) -- moissonneuse / ensileuse : lignes « Barre », voir HudHarvester.lua
	elseif self.fpNextToolRow then
		-- liste d'outils comme la ligne « Outil » (même type), pour le champ suivant ; dernière ligne, rang 4
		local nextTool = ADPullDownList:new(self.posX + 2 * self.gapWidth + self.buttonWidth, rowNextTool, self.iconWidth * 6 + self.gapWidth * 5, self.listItemHeight, ADPullDownList.TYPE_FILLTYPE, 1)
		nextTool.fpNext = true
		nextTool.order = 6
		table.insert(self.hudElements, nextTool)
		-- (10/11) « Outil avant » sous le champ, « Outil avant suivant » sous le champ suivant (outils frontaux et masses)
		local frontList = ADPullDownList:new(self.posX + 2 * self.gapWidth + self.buttonWidth, self.rowFpFront, self.iconWidth * 6 + self.gapWidth * 5, self.listItemHeight, ADPullDownList.TYPE_FILLTYPE, 1)
		frontList.fpFront = true
		frontList.order = 2
		table.insert(self.hudElements, frontList)
		local nextFrontList = ADPullDownList:new(self.posX + 2 * self.gapWidth + self.buttonWidth, self.rowFpNextFront, self.iconWidth * 6 + self.gapWidth * 5, self.listItemHeight, ADPullDownList.TYPE_FILLTYPE, 1)
		nextFrontList.fpFront = true
		nextFrontList.fpNext = true
		nextFrontList.order = 5
		table.insert(self.hudElements, nextFrontList)
		-- (1.3.8.3) roue dentée des lignes « Outil avant » et « Outil avant suivant » : outil avant à remplir
		local frontGear = ADHudButton:new(self.posX + self.gapWidth, self.rowFpFront, self.iconWidth, self.iconHeight, "input_fpSeederSettings", nil, nil, nil, nil, nil, nil, nil, "gui_ad_seeder_tooltip", 1, false)
		frontGear.fpFront = true
		table.insert(self.hudElements, frontGear)
		local nextFrontGear = ADHudButton:new(self.posX + self.gapWidth, self.rowFpNextFront, self.iconWidth, self.iconHeight, "input_fpSeederSettings", nil, nil, nil, nil, nil, nil, nil, "gui_ad_seeder_tooltipNext", 1, false)
		nextFrontGear.fpFront = true
		nextFrontGear.fpNext = true
		table.insert(self.hudElements, nextFrontGear)
		-- roue dentée du semoir pour le champ suivant
		local nextGear = ADHudButton:new(self.posX + self.gapWidth, rowNextTool, self.iconWidth, self.iconHeight, "input_fpSeederSettings", nil, nil, nil, nil, nil, nil, nil, "gui_ad_seeder_tooltipNext", 1, false)
		nextGear.fpNext = true
		table.insert(self.hudElements, nextGear)
	end


	-------- BASE ROW BUTTONS --------------
	self:AddButton("input_start_stop", "input_restartFromStart", nil, nil, nil, nil, nil, nil, "hud_fpEnDisable", 1, true) -- (15/11) clic droit : reprendre au début, voir AutonomousResumeButton.lua
	self:AddButton("input_silomode", "input_previousMode", nil, nil, nil, nil, nil, nil, "input_ADSilomode", 1, true)
	self:AddButton("input_continue", nil, nil, nil, nil, nil, nil, nil, "input_AD_continue", 1, true)
	self:AddButton("input_parkVehicle", "input_setParkDestination", nil, nil, nil, "input_setParkDestination", nil, nil, "input_ADParkVehicle", 1, true)
	if vehicle == nil or vehicle.ad.stateModule:getHudMode() ~= AutoDrive.MODE_BGA then
		local loopX = self.posX + (self.cols - 2 + self.buttonCollOffset) * self.borderX + (self.cols - 3 + self.buttonCollOffset) * self.buttonWidth
		local loopY = self.posY + (1) * self.borderY + (0) * self.buttonHeight
		table.insert(self.hudElements, ADHudCounterButton:new(loopX, loopY, self.buttonWidth, self.buttonHeight, "loop_counter"))
		self.buttonCounter = self.buttonCounter + 1
	else
		self:AddButton("input_bunkerUnloadType", nil, nil, nil, nil, nil, nil, nil, "input_ADbunkerUnloadType", 1, true)
	end

	local speedX = self.posX + (self.cols - 1 + self.buttonCollOffset) * self.borderX + (self.cols - 2 + self.buttonCollOffset) * self.buttonWidth
	local speedY = self.posY + (1) * self.borderY + (0) * self.buttonHeight
	table.insert(self.hudElements, ADHudSpeedmeter:new(speedX, speedY, self.buttonWidth, self.buttonHeight, false))
	self.buttonCounter = self.buttonCounter + 1

	self:AddButton("input_debug", "input_displayMapPoints", nil, nil, nil, nil, nil, nil, "input_ADActivateDebug", 1, true)
	--------------------------------------------------

	---------- SECOND ROW BUTTONS ---------------------
	if AutoDrive.getSetting("wideHUD") then
		if AutoDrive.getSetting("addSettingsToHUD") then
			self:AddSettingsButton("enableTrafficDetection", "gui_ad_enableTrafficDetection", 1, true)
			self:AddSettingsButton("rotateTargets", "gui_ad_rotateTargets", 1, true)
			self:AddSettingsButton("restrictToField", "gui_ad_restrictToField", 1, true)
			self:AddSettingsButton("avoidFruit", "gui_ad_avoidFruit", 1, true)
			self.buttonCounter = self.buttonCounter + 1 -- case vide : icône « Sortie du champ » retirée (09/11), le compteur garde la place du compteur de vitesse
		else
			self:AddEditModeButtons()
			if vehicle then
				local usedHelper = vehicle.ad.stateModule:getUsedHelper()
				local state = (usedHelper * 2) - 1
				self.buttonCounter = self.buttonCounter - 1
				self.buttonCounter = self.buttonCounter + 1 -- case vide : bouton « Démarrer l'ouvrier » retiré du HUD (18/11)
			end
		end

		speedX = self.posX + (self.cols - 1 + self.buttonCollOffset) * self.borderX + (self.cols - 2 + self.buttonCollOffset) * self.buttonWidth
		speedY = self.posY + (2) * self.borderY + (1) * self.buttonHeight
		table.insert(self.hudElements, ADHudSpeedmeter:new(speedX, speedY, self.buttonWidth, self.buttonHeight, true))
		self.buttonCounter = self.buttonCounter + 1

		self:AddButton("input_openGUI", nil, nil, nil, nil, nil, nil, nil, "input_ADOpenGUI", 1, true)
	else
		self:AddEditModeButtons()
		if AutoDrive.getSetting("addSettingsToHUD") then
			self.buttonCounter = self.buttonCounter - 5
			if vehicle then
				local usedHelper = vehicle.ad.stateModule:getUsedHelper()
				local state = (usedHelper * 2) - 1
				self.buttonCounter = self.buttonCounter + 1 -- case vide : bouton « Démarrer l'ouvrier » retiré du HUD (18/11)
			end

			self:AddSettingsButton("rotateTargets", "gui_ad_rotateTargets", 1, true)
			self:AddSettingsButton("restrictToField", "gui_ad_restrictToField", 1, true)
			self:AddSettingsButton("avoidFruit", "gui_ad_avoidFruit", 1, true)
			self.buttonCounter = self.buttonCounter + 1 -- case vide : icône « Sortie du champ » retirée (09/11), le compteur garde la place du compteur de vitesse
		else
			if vehicle then
				local usedHelper = vehicle.ad.stateModule:getUsedHelper()
				local state = (usedHelper * 2) - 1
				self.buttonCounter = self.buttonCounter - 1
				self.buttonCounter = self.buttonCounter + 1 -- case vide : bouton « Démarrer l'ouvrier » retiré du HUD (18/11)
			end
		end

		speedX = self.posX + (self.cols - 1 + self.buttonCollOffset) * self.borderX + (self.cols - 2 + self.buttonCollOffset) * self.buttonWidth
		speedY = self.posY + (2) * self.borderY + (1) * self.buttonHeight
		table.insert(self.hudElements, ADHudSpeedmeter:new(speedX, speedY, self.buttonWidth, self.buttonHeight, true))
		self.buttonCounter = self.buttonCounter + 1

		self:AddButton("input_openGUI", nil, nil, nil, nil, nil, nil, nil, "input_ADOpenGUI", 1, true)
	end
	if FPRouteDraw ~= nil and FPRouteDraw.addHudButton ~= nil then FPRouteDraw.addHudButton(self) end -- (18/11) bouton « Plan au sol » (clic gauche affiché/caché, clic droit plan entier), voir FieldPlan/FieldPlanRouteView.lua
	--------------------------------------------------

	---------- THIRD ROW BUTTONS ---------------------
	if AutoDrive.getSetting("wideHUD") and AutoDrive.getSetting("addSettingsToHUD") then
		self:AddEditModeButtons()
		if vehicle then
			local usedHelper = vehicle.ad.stateModule:getUsedHelper()
			local state = (usedHelper * 2) - 1
			self.buttonCounter = self.buttonCounter + 1 -- case vide : bouton « Démarrer l'ouvrier » retiré du HUD (18/11)
		end
	end

	if ADEditorReminder ~= nil then ADEditorReminder.addTo(self, uiScale) end -- fenêtre « Rappel éditeur » (bouton « ? »), voir HudEditorReminder.lua
	if ADModeGuide ~= nil then ADModeGuide.addTo(self, uiScale) end -- (18/11) guide des modes : colonne des icônes de mode à droite du HUD, voir Hud/HudModeGuide.lua
	-- Refreshing layer sequence must be called, after all elements have been added
	self:refreshHudElementsLayerSequence()
end

function AutoDriveHud:AddEditModeButtons()
	self:AddButton("input_record", "input_record_dual", "input_record_subPrio", "input_record_subPrioDual", "input_record_twoWay", "input_record_dualTwoWay", "input_record_subPrioTwoWay", "input_record_subPrioDualTwoWay", "input_ADRecord", 1, false)
	self:AddButton("input_routesManager", nil, nil, nil, nil, nil, nil, nil, "input_AD_routes_manager", 1, false)
	self:AddButton("input_createMapMarker", nil, nil, nil, nil, nil, nil, nil, "input_ADDebugCreateMapMarker", 1, false)
	self:AddButton("input_removeWaypoint", "input_removeMapMarker", nil, nil, nil, nil, nil, nil, "input_ADDebugDeleteWayPoint", 1, false)
	self:AddButton("input_editMapMarker", nil, nil, nil, nil, nil, nil, nil, "input_ADRenameMapMarker", 1, false)
	if AutoDrive.getSetting("wideHUD") and AutoDrive.getSetting("addSettingsToHUD") then
		self:AddButton("input_removeMapMarker", nil, nil, nil, nil, nil, nil, nil, "input_ADDebugDeleteDestination", 1, false)
	end
end

function AutoDriveHud:AddButton(primaryAction, secondaryAction, tertiaryAction, quatenaryAction, fithAction, sixthAction, seventhAction, eightthAction, toolTip, state, visible)
	self.buttonCounter = self.buttonCounter + 1
	self.colCurrent = self.buttonCounter % self.cols
	if self.colCurrent == 0 then
		self.colCurrent = self.cols
	end
	self.rowCurrent = math.ceil(self.buttonCounter / self.cols)
	self.colCurrent = self.colCurrent + self.buttonCollOffset

	local posX = self.posX + self.colCurrent * self.borderX + (self.colCurrent - 1) * self.buttonWidth
	local posY = self.posY + (self.rowCurrent) * self.borderY + (self.rowCurrent - 1) * self.buttonHeight
	--toolTip = string.sub(g_i18n:getText(toolTip), 4, string.len(g_i18n:getText(toolTip)))
	table.insert(self.hudElements, ADHudButton:new(posX, posY, self.buttonWidth, self.buttonHeight, primaryAction, secondaryAction, tertiaryAction, quatenaryAction, fithAction, sixthAction, seventhAction, eightthAction, toolTip, state, visible))
	if primaryAction == "input_startHelper" then
		-- FarmPilot : en mode Autonome, le bouton Courseplay est caché et remplacé ici par « Parcours Autonome »
		table.insert(self.hudElements, ADHudButton:new(posX, posY, self.buttonWidth, self.buttonHeight, "input_autonomousCourses", nil, nil, nil, nil, nil, nil, nil, "input_ADAutonomousCourses", 1, false))
		self.fpAutonomousInSlot = true
	end
end

function AutoDriveHud:AddSettingsButton(setting, toolTip, state, visible)
	self.buttonCounter = self.buttonCounter + 1
	self.colCurrent = self.buttonCounter % self.cols
	if self.colCurrent == 0 then
		self.colCurrent = self.cols
	end
	self.rowCurrent = math.ceil(self.buttonCounter / self.cols)
	self.colCurrent = self.colCurrent + self.buttonCollOffset

	local posX = self.posX + self.colCurrent * self.borderX + (self.colCurrent - 1) * self.buttonWidth
	local posY = self.posY + (self.rowCurrent) * self.borderY + (self.rowCurrent - 1) * self.buttonHeight
	--toolTip = string.sub(g_i18n:getText(toolTip), 4, string.len(g_i18n:getText(toolTip)))
	table.insert(self.hudElements, ADHudSettingsButton:new(posX, posY, self.buttonWidth, self.buttonHeight, setting, toolTip, state, visible))
end

function AutoDriveHud:refreshHudElementsLayerSequence()
	-- Sort the elements by their layer index, for optimizing drawHud and mouseEvent methods
	if self.hudElements ~= nil then
		table.sort(
			self.hudElements,
			function(a, b)
				return a.layer < b.layer
			end
		)
	end
end

-- FarmPilot : la 4e ligne « Outil suivant » n'existe qu'en mode Autonome
function AutoDriveHud.wantsFpNextToolRow(vehicle)
	return vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil and vehicle.ad.stateModule.getFpNextTool ~= nil
		and vehicle.ad.stateModule:getHudMode() == AutoDrive.MODE_AUTONOMOUS
end

-- (09/11) quelle ligne de plus : « next » (Outil suivant, Autonome), « trailer » (Remorque, modes avec benne) ou nil
-- modes avec benne : la ligne « Outil avant » (« Masse auto ») en plus, voir Modes/MassAutoModes.lua
function AutoDriveHud.fpTrailerFrontWanted(vehicle, kind)
	return kind == "trailer" and ADMassAutoModes ~= nil and ADMassAutoModes.rowOn(vehicle) == true and not AutoDriveHud.fpDeliverFrontWanted(vehicle, kind)
end

-- Chargement et livraison : la ligne « Outil avant » (« Masse auto ») prend la place de la ligne « Remorque »
-- (la roue dentée à gauche ouvre toujours la fenêtre « Charger et livrer »), voir Manager/DeliverJobs.lua
function AutoDriveHud.fpDeliverFrontWanted(vehicle, kind)
	return kind == "trailer" and ADDeliverJobs ~= nil and ADDeliverJobs.hudOn ~= nil and ADDeliverJobs.hudOn(vehicle) and ADMassAutoModes ~= nil and ADMassAutoModes.rowOn(vehicle) == true
end

function AutoDriveHud.fpRowKind(vehicle)
	if AutoDriveHud.wantsFpNextToolRow(vehicle) then
		return "next"
	end
	if ADTrailerHitch ~= nil and ADTrailerHitch.isDriveMode ~= nil and ADTrailerHitch.isDriveMode(vehicle) then
		return "drive" -- (15/11) Conduire : ligne « Atteler », voir TrailerHitch.lua
	end
	if ADTrailerHitch ~= nil and ADTrailerHitch.isTrailerMode(vehicle) then
		return "trailer"
	end
	return nil
end
