-- [morceau] Display : réglages d'affichage, éclairage, sons et enregistrement. Suite de Settings.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.


AutoDrive.settings.useBeaconLights = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2, -- (11/11) gyrophares à Oui par défaut (avant : Non)
    current = 2,
    text = "gui_ad_useBeaconLights",
    tooltip = "gui_ad_useBeaconLights_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isUserSpecific = false
}

AutoDrive.settings.activeUnloading = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_activeUnloading",
    tooltip = "gui_ad_activeUnloading_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.restrictToField = {
    -- "strict": same as yes, but the pathfinder never drops it as a fallback
    values = {false, true, "strict"},
    -- [FP-DEBUT reglages-champ-culture 1.6.7.2] OFF / Moyen / Strict, Moyen par défaut
    texts = {"gui_ad_off", "gui_fp_medium", "gui_ad_strict"},
    default = 2,
    current = 2,
    -- [FP-FIN reglages-champ-culture 1.6.7.2]
    text = "gui_ad_restrictToField",
    tooltip = "gui_ad_restrictToField_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.showTooltips = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_showTooltips",
    tooltip = "gui_ad_showTooltips_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.autoRefuel = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_autoRefuel",
    tooltip = "gui_ad_autoRefuel_tooltip",
    translate = true,
    isVehicleSpecific = true
}

AutoDrive.settings.autoRepair = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_autoRepair",
    tooltip = "gui_ad_autoRepair_tooltip",
    translate = true,
    isVehicleSpecific = true
}

AutoDrive.settings.showMarkersOnMap = {
    values = {0x00, 0x01, 0x02, 0x03},
    texts = {"gui_ad_no", "gui_ad_mainMenuMap", "gui_ad_ingameMap", "gui_ad_both"},
    default = 2,
    current = 2,
    text = "gui_ad_showMarkersOnMap",
    tooltip = "gui_ad_showMarkersOnMap_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.switchToMarkersOnMap = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_switchToMarkersOnMap",
    tooltip = "gui_ad_switchToMarkersOnMap_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.cornerSpeed = {
    values = {0.5, 0.55, 0.6, 0.65, 0.7, 0.75, 0.8, 0.85, 0.9, 0.95, 1.0, 1.05, 1.1, 1.15, 1.2, 1.25, 1.3, 1.35, 1.4, 1.45, 1.5, 1.55, 1.6, 1.65, 1.7, 1.75, 1.8, 1.85, 1.9, 2.0},
    texts = {"50%", "55%", "60%", "65%", "70%", "75%", "80%", "85%", "90%", "95%", "100%", "105%", "110%", "115%", "120%", "125%", "130%", "135%", "140%", "145%", "150%", "155%", "160%", "165%", "170%", "175%", "180%", "185%", "190%", "195%", "200%"},
    default = 11,
    current = 11,
    text = "gui_ad_cornerSpeed",
    tooltip = "gui_ad_cornerSpeed_tooltip",
    translate = false,
    isVehicleSpecific = true
}

AutoDrive.settings.callSecondUnloader = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_callSecondUnloader",
    tooltip = "gui_ad_callSecondUnloader_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.followOnlyOnField = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    -- [FP-DEBUT reglages-champ-culture 1.6.7.2] Oui par défaut
    default = 2,
    current = 2,
    -- [FP-FIN reglages-champ-culture 1.6.7.2]
    text = "gui_ad_followOnlyOnField",
    tooltip = "gui_ad_followOnlyOnField_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

-- (19/11) moissonneuse / ensileuse : choix automatique d'un tracteur + benne quand elle récolte sans benne
-- (Modes/AutonomousUnloaderAutoPick.lua). Réglé sur la machine : HUD (bouton à gauche de la ligne « Barre suivante »,
-- Hud/HudHarvester.lua) et paramètres « Décharger moissonneuse » (gui/combineUnloadSettingsPage.xml)
AutoDrive.settings.autoCallUnloaders = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_autoCallUnloaders",
    tooltip = "gui_ad_autoCallUnloaders_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

-- (18/12) moissonneuse : vidage Automatique (benne appelée au seuil « Appel anticipé ») ou Manuel (bouton du HUD ou
-- goulotte sortie), Modes/HarvestUnloadCall.lua ; bouton à droite de l'appel des bennes (Hud/HudHarvester.lua)
AutoDrive.settings.unloadCallMode = {
    values = {false, true},
    texts = {"gui_ad_unloadCallAuto", "gui_ad_unloadCallManual"},
    default = 1,
    current = 1,
    text = "gui_ad_unloadCallMode",
    tooltip = "gui_ad_unloadCallMode_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.addSettingsToHUD = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_addSettingsToHUD",
    tooltip = "gui_ad_addSettingsToHUD_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.iconSetToUse = {
    values = {1, 2, 3},
    texts = {"FarmPilot", "Hirschfeld", "Holger"},
    default = 1,
    current = 1,
    text = "gui_ad_iconSetToUse",
    tooltip = "gui_ad_iconSetToUse_tooltip",
    translate = false,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.wideHUD = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_wideHUD",
    tooltip = "gui_ad_wideHUD_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.showHUD = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "",
    tooltip = "",
    translate = false,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.EditorMode = {
    values = {1, 2, 3, 4},
    texts = {"EDITOR_OFF", "EDITOR_ON", "EDITOR_EXTENDED", "EDITOR_SHOW"},
    default = 1,
    current = 1,
    text = "",
    tooltip = "",
    translate = false,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.enableParkAtJobFinished = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_enableParkAtJobFinished",
    tooltip = "gui_ad_enableParkAtJobFinished_tooltip",
    translate = true,
    isVehicleSpecific = true
}

AutoDrive.settings.autoTipSide = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_autoTipSide",
    tooltip = "gui_ad_autoTipSide_tooltip",
    translate = true,
    isVehicleSpecific = true
}

AutoDrive.settings.autoTrailerCover = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_autoTrailerCover",
    tooltip = "gui_ad_autoTrailerCover_tooltip",
    translate = true,
    isVehicleSpecific = true
}

AutoDrive.settings.ALUnload = {
    values = {0, 1, 2, 3, 4},
    texts = {"gui_ad_AL_off", "gui_ad_AL_center", "gui_ad_AL_left", "gui_ad_AL_behind", "gui_ad_AL_right"},
    default = 1,
    current = 1,
    text = "gui_ad_ALUnload",
    tooltip = "gui_ad_ALUnload_tooltip",
    translate = true,
    isVehicleSpecific = true
}
AutoDrive.settings.ALUnloadWaitTime = {
    values = {0, 1000, 3000, 5000, 10000, 15000, 20000, 25000, 30000, 60000, 120000, 300000, 600000},
    texts = {"0", "1s", "3s", "5s", "10s", "15s", "20s", "25s", "30s", "1min", "2min", "5min", "10min"},
    default = 1,
    current = 1,
    text = "gui_ad_ALUnloadWaitTime",
    tooltip = "gui_ad_ALUnloadWaitTime_tooltip",
    translate = false,
    isVehicleSpecific = true
}

AutoDrive.settings.playSounds = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_playSounds",
    tooltip = "gui_ad_playSounds_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

-- FarmPilot (25/11) : feux de route la nuit sur la route, croisement devant un véhicule, voir Addon/LightsAuto.lua
AutoDrive.settings.useHighBeamAuto = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_useHighBeamAuto",
    tooltip = "gui_ad_useHighBeamAuto_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isUserSpecific = false
}

AutoDrive.settings.useWorkLightsLoading = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_worklightsWhenLoading",
    tooltip = "gui_ad_worklightsWhenLoading_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isUserSpecific = false
}

AutoDrive.settings.useWorkLightsSilo = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_worklightsWhenSilo",
    tooltip = "gui_ad_worklightsWhenSilo_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isUserSpecific = false
}

AutoDrive.settings.useHazardLightReverse = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_hazardLightReverse",
    tooltip = "gui_ad_hazardLightReverse_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isUserSpecific = false
}

AutoDrive.settings.scaleLines = {
    values = {0.5, 1, 2, 3, 4, 5, 6, 10, 20, 30, 50, 100},
    texts = {"50%", "100%", "200%", "300%", "400%", "500%", "600%", "1000%", "2000%", "3000%", "5000%", "10000%"},
    default = 2,
    current = 2,
    text = "gui_ad_scaleLines",
    tooltip = "gui_ad_scaleLines_tooltip",
    translate = false,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.scaleMarkerText = {
    values = {0.5, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10},
    texts = {"50%", "100%", "200%", "300%", "400%", "500%", "600%", "700%", "800%", "900%", "1000%"},
    default = 2,
    current = 2,
    text = "gui_ad_scaleMarkerText",
    tooltip = "gui_ad_scaleMarkerText_tooltip",
    translate = false,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.remainingDriveTimeInterval = {
    values = {0, 1, 3, 5, 10, 20, 30, 60},
    texts = {"gui_ad_off", "1s", "3s", "5s", "10s", "20s", "30s", "60s"},
    default = 5,
    current = 5,
    text = "gui_ad_remainingDriveTimeInterval",
    tooltip = "gui_ad_remainingDriveTimeInterval_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = false
}

AutoDrive.settings.UMRange = {
    values = { 0, 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 120, 140, 160, 180, 200, 250, 300, 400, 500},
    texts = { "gui_ad_off", "10", "20", "30", "40", "50", "60", "70", "80", "90", "100", "120", "140", "160", "180", "200", "250", "300", "400", "500"},
    default = 1,
    current = 1,
    text = "gui_ad_UMRange",
    tooltip = "gui_ad_UMRange_tooltip",
    translate = true,
    isVehicleSpecific = false
}

-- (27/11) réglage « Algorithme de recherche de chemin » supprimé : A-Star + Dubins toujours (les contrôles FarmPilot,
-- Strict, culture, trajet partiel, ne tournent qu'avec lui ; voir PathFinderModule.lua). L'ancienne valeur sauvegardée
-- n'est plus relue : XML.lua et UserDataManager.lua ne lisent que les réglages de cette table.

AutoDrive.settings.enableRoutesManagerOnDediServer = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_enableRoutesManagerOnDediServer",
    tooltip = "gui_ad_enableRoutesManagerOnDediServer_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = false
}

AutoDrive.settings.autostartHelpers = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_autostartHelpers",
    tooltip = "gui_ad_autostartHelpers_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = false
}

AutoDrive.settings.detectSwath = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1, -- (14/11) Non à l'achat (avant : Oui), modifiable ensuite véhicule par véhicule
    current = 1,
    text = "gui_ad_detectSwath",
    tooltip = "gui_ad_detectSwath_tooltip",
    translate = true,
    isUserSpecific = false,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.colorAssignmentMode = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_colorAssignmentMode",
    tooltip = "gui_ad_colorAssignmentMode_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.FoldImplements = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2, -- (14/11) Oui à l'achat (avant : Non), modifiable ensuite véhicule par véhicule
    current = 2,
    text = "gui_ad_FoldImplements",
    tooltip = "gui_ad_FoldImplements_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isUserSpecific = false
}

AutoDrive.settings.RecordWhileNotInVehicle = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_RecordWhileNotInVehicle",
    tooltip = "gui_ad_RecordWhileNotInVehicle_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true,
    shallNotBeSaved = true
}

AutoDrive.settings.RecordDriveDirectionOffset = {
    values = {
        -6.0,
        -5.9,
        -5.8,
        -5.7,
        -5.6,
        -5.5,
        -5.4,
        -5.3,
        -5.2,
        -5.1,
        -5.0,
        -4.9,
        -4.8,
        -4.7,
        -4.6,
        -4.5,
        -4.4,
        -4.3,
        -4.2,
        -4.1,
        -4.0,
        -3.9,
        -3.8,
        -3.7,
        -3.6,
        -3.5,
        -3.4,
        -3.3,
        -3.2,
        -3.1,
        -3.0,
        -2.9,
        -2.8,
        -2.7,
        -2.6,
        -2.5,
        -2.4,
        -2.3,
        -2.2,
        -2.1,
        -2.0,
        -1.9,
        -1.8,
        -1.7,
        -1.6,
        -1.5,
        -1.4,
        -1.3,
        -1.2,
        -1.1,
        -1.0,
        -0.9,
        -0.8,
        -0.7,
        -0.6,
        -0.5,
        -0.4,
        -0.3,
        -0.2,
        -0.1,
        0,
        0.1,
        0.2,
        0.3,
        0.4,
        0.5,
        0.6,
        0.7,
        0.8,
        0.9,
        1.0,
        1.1,
        1.2,
        1.3,
        1.4,
        1.5,
        1.6,
        1.7,
        1.8,
        1.9,
        2.0,
        2.1,
        2.2,
        2.3,
        2.4,
        2.5,
        2.6,
        2.7,
        2.8,
        2.9,
        3.0,
        3.1,
        3.2,
        3.3,
        3.4,
        3.5,
        3.6,
        3.7,
        3.8,
        3.9,
        4.0,
        4.1,
        4.2,
        4.3,
        4.4,
        4.5,
        4.6,
        4.7,
        4.8,
        4.9,
        5.0,
		5.1,
        5.2,
        5.3,
        5.4,
        5.5,
        5.6,
        5.7,
        5.8,
        5.9,
        6.0
    },
    texts = {
		"-6.0 m",
        "-5.9 m",
        "-5.8 m",
        "-5.7 m",
        "-5.6 m",
        "-5.5 m",
        "-5.4 m",
        "-5.3 m",
        "-5.2 m",
        "-5.1 m",
        "-5.0 m",
        "-4.9 m",
        "-4.8 m",
        "-4.7 m",
        "-4.6 m",
        "-4.5 m",
        "-4.4 m",
        "-4.3 m",
        "-4.2 m",
        "-4.1 m",
        "-4.0 m",
        "-3.9 m",
        "-3.8 m",
        "-3.7 m",
        "-3.6 m",
        "-3.5 m",
        "-3.4 m",
        "-3.3 m",
        "-3.2 m",
        "-3.1 m",
        "-3.0 m",
        "-2.9 m",
        "-2.8 m",
        "-2.7 m",
        "-2.6 m",
        "-2.5 m",
        "-2.4 m",
        "-2.3 m",
        "-2.2 m",
        "-2.1 m",
        "-2.0 m",
        "-1.9 m",
        "-1.8 m",
        "-1.7 m",
        "-1.6 m",
        "-1.5 m",
        "-1.4 m",
        "-1.3 m",
        "-1.2 m",
        "-1.1 m",
        "-1.0 m",
        "-0.9 m",
        "-0.8 m",
        "-0.7 m",
        "-0.6 m",
        "-0.5 m",
        "-0.4 m",
        "-0.3 m",
        "-0.2 m",
        "-0.1 m",
        "0 m",
        "0.1 m",
        "0.2 m",
        "0.3 m",
        "0.4 m",
        "0.5 m",
        "0.6 m",
        "0.7 m",
        "0.8 m",
        "0.9 m",
        "1.0 m",
        "1.1 m",
        "1.2 m",
        "1.3 m",
        "1.4 m",
        "1.5 m",
        "1.6 m",
        "1.7 m",
        "1.8 m",
        "1.9 m",
        "2.0 m",
        "2.1 m",
        "2.2 m",
        "2.3 m",
        "2.4 m",
        "2.5 m",
        "2.6 m",
        "2.7 m",
        "2.8 m",
        "2.9 m",
        "3.0 m",
        "3.1 m",
        "3.2 m",
        "3.3 m",
        "3.4 m",
        "3.5 m",
        "3.6 m",
        "3.7 m",
        "3.8 m",
        "3.9 m",
        "4.0 m",
        "4.1 m",
        "4.2 m",
        "4.3 m",
        "4.4 m",
        "4.5 m",
        "4.6 m",
        "4.7 m",
        "4.8 m",
        "4.9 m",
        "5.0 m",
		"5.1 m",
        "5.2 m",
        "5.3 m",
        "5.4 m",
        "5.5 m",
        "5.6 m",
        "5.7 m",
        "5.8 m",
        "5.9 m",
        "6.0 m"
    },
    default = 61,
    current = 61,
    text = "gui_ad_RecordTwoRoads",
    tooltip = "gui_ad_RecordTwoRoads_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.RecordOppositeDriveDirectionOffset = {
    values = {
        -6.0,
        -5.9,
        -5.8,
        -5.7,
        -5.6,
        -5.5,
        -5.4,
        -5.3,
        -5.2,
        -5.1,
        -5.0,
        -4.9,
        -4.8,
        -4.7,
        -4.6,
        -4.5,
        -4.4,
        -4.3,
        -4.2,
        -4.1,
        -4.0,
        -3.9,
        -3.8,
        -3.7,
        -3.6,
        -3.5,
        -3.4,
        -3.3,
        -3.2,
        -3.1,
        -3.0,
        -2.9,
        -2.8,
        -2.7,
        -2.6,
        -2.5,
        -2.4,
        -2.3,
        -2.2,
        -2.1,
        -2.0,
        -1.9,
        -1.8,
        -1.7,
        -1.6,
        -1.5,
        -1.4,
        -1.3,
        -1.2,
        -1.1,
        -1.0,
        -0.9,
        -0.8,
        -0.7,
        -0.6,
        -0.5,
        -0.4,
        -0.3,
        -0.2,
        -0.1,
        0,
        0.1,
        0.2,
        0.3,
        0.4,
        0.5,
        0.6,
        0.7,
        0.8,
        0.9,
        1.0,
        1.1,
        1.2,
        1.3,
        1.4,
        1.5,
        1.6,
        1.7,
        1.8,
        1.9,
        2.0,
        2.1,
        2.2,
        2.3,
        2.4,
        2.5,
        2.6,
        2.7,
        2.8,
        2.9,
        3.0,
        3.1,
        3.2,
        3.3,
        3.4,
        3.5,
        3.6,
        3.7,
        3.8,
        3.9,
        4.0,
        4.1,
        4.2,
        4.3,
        4.4,
        4.5,
        4.6,
        4.7,
        4.8,
        4.9,
        5.0,
		5.1,
        5.2,
        5.3,
        5.4,
        5.5,
        5.6,
        5.7,
        5.8,
        5.9,
        6.0
    },
    texts = {
		"-6.0 m",
        "-5.9 m",
        "-5.8 m",
        "-5.7 m",
        "-5.6 m",
        "-5.5 m",
        "-5.4 m",
        "-5.3 m",
        "-5.2 m",
        "-5.1 m",
        "-5.0 m",
        "-4.9 m",
        "-4.8 m",
        "-4.7 m",
        "-4.6 m",
        "-4.5 m",
        "-4.4 m",
        "-4.3 m",
        "-4.2 m",
        "-4.1 m",
        "-4.0 m",
        "-3.9 m",
        "-3.8 m",
        "-3.7 m",
        "-3.6 m",
        "-3.5 m",
        "-3.4 m",
        "-3.3 m",
        "-3.2 m",
        "-3.1 m",
        "-3.0 m",
        "-2.9 m",
        "-2.8 m",
        "-2.7 m",
        "-2.6 m",
        "-2.5 m",
        "-2.4 m",
        "-2.3 m",
        "-2.2 m",
        "-2.1 m",
        "-2.0 m",
        "-1.9 m",
        "-1.8 m",
        "-1.7 m",
        "-1.6 m",
        "-1.5 m",
        "-1.4 m",
        "-1.3 m",
        "-1.2 m",
        "-1.1 m",
        "-1.0 m",
        "-0.9 m",
        "-0.8 m",
        "-0.7 m",
        "-0.6 m",
        "-0.5 m",
        "-0.4 m",
        "-0.3 m",
        "-0.2 m",
        "-0.1 m",
        "0 m",
        "0.1 m",
        "0.2 m",
        "0.3 m",
        "0.4 m",
        "0.5 m",
        "0.6 m",
        "0.7 m",
        "0.8 m",
        "0.9 m",
        "1.0 m",
        "1.1 m",
        "1.2 m",
        "1.3 m",
        "1.4 m",
        "1.5 m",
        "1.6 m",
        "1.7 m",
        "1.8 m",
        "1.9 m",
        "2.0 m",
        "2.1 m",
        "2.2 m",
        "2.3 m",
        "2.4 m",
        "2.5 m",
        "2.6 m",
        "2.7 m",
        "2.8 m",
        "2.9 m",
        "3.0 m",
        "3.1 m",
        "3.2 m",
        "3.3 m",
        "3.4 m",
        "3.5 m",
        "3.6 m",
        "3.7 m",
        "3.8 m",
        "3.9 m",
        "4.0 m",
        "4.1 m",
        "4.2 m",
        "4.3 m",
        "4.4 m",
        "4.5 m",
        "4.6 m",
        "4.7 m",
        "4.8 m",
        "4.9 m",
        "5.0 m",
		"5.1 m",
        "5.2 m",
        "5.3 m",
        "5.4 m",
        "5.5 m",
        "5.6 m",
        "5.7 m",
        "5.8 m",
        "5.9 m",
        "6.0 m"
    },
    default = 61,
    current = 61,
    text = "gui_ad_RecordTwoRoads",
    tooltip = "gui_ad_RecordTwoRoads_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.fieldPointOffset = {
    values = {
        -6.0,
        -5.8,
        -5.6,
        -5.4,
        -5.2,
        -5.0,
        -4.8,
        -4.6,
        -4.4,
        -4.2,
        -4.0,
        -3.8,
        -3.6,
        -3.4,
        -3.2,
        -3.0,
        -2.8,
        -2.6,
        -2.4,
        -2.2,
        -2.0,
        -1.8,
        -1.6,
        -1.4,
        -1.2,
        -1.0,
        -0.8,
        -0.6,
        -0.4,
        -0.2,
        0,
        0.2,
        0.4,
        0.6,
        0.8,
        1.0,
        1.2,
        1.4,
        1.6,
        1.8,
        2.0,
        2.2,
        2.4,
        2.6,
        2.8,
        3.0,
        3.2,
        3.4,
        3.6,
        3.8,
        4.0,
        4.2,
        4.4,
        4.6,
        4.8,
        5.0,
        5.2,
        5.4,
        5.6,
        5.8,
        6.0
    },
    texts = {
		"-6.0 m",
        "-5.8 m",
        "-5.6 m",
        "-5.4 m",
        "-5.2 m",
        "-5.0 m",
        "-4.8 m",
        "-4.6 m",
        "-4.4 m",
        "-4.2 m",
        "-4.0 m",
        "-3.8 m",
        "-3.6 m",
        "-3.4 m",
        "-3.2 m",
        "-3.0 m",
        "-2.8 m",
        "-2.6 m",
        "-2.4 m",
        "-2.2 m",
        "-2.0 m",
        "-1.8 m",
        "-1.6 m",
        "-1.4 m",
        "-1.2 m",
        "-1.0 m",
        "-0.8 m",
        "-0.6 m",
        "-0.4 m",
        "-0.2 m",
        "0 m",
        "0.2 m",
        "0.4 m",
        "0.6 m",
        "0.8 m",
        "1.0 m",
        "1.2 m",
        "1.4 m",
        "1.6 m",
        "1.8 m",
        "2.0 m",
        "2.2 m",
        "2.4 m",
        "2.6 m",
        "2.8 m",
        "3.0 m",
        "3.2 m",
        "3.4 m",
        "3.6 m",
        "3.8 m",
        "4.0 m",
        "4.2 m",
        "4.4 m",
        "4.6 m",
        "4.8 m",
        "5.0 m",
        "5.2 m",
        "5.4 m",
        "5.6 m",
        "5.8 m",
        "6.0 m"
    },
    default = 31,
    current = 31,
    text = "gui_ad_fieldPointOffset",
    tooltip = "gui_ad_fieldPointOffset_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.maxFieldPointDistance = {
    values = {2, 3, 4, 5, 6, 8, 10, 12, 15, 20, 25},
    texts = {"2 m", "3 m", "4 m", "5 m", "6 m", "8 m", "10 m", "12 m", "15 m", "20 m", "25 m"},
    default = 6,
    current = 6,
    text = "gui_ad_maxFieldPointDistance",
    tooltip = "gui_ad_maxFieldPointDistance_tooltip",
    translate = true,
    isVehicleSpecific = false
}

function AutoDrive.getSetting(settingName, vehicle)
    if AutoDrive.settings[settingName] ~= nil then
        local setting = AutoDrive.settings[settingName]
        if setting.isVehicleSpecific and vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.settings ~= nil then
            --try loading vehicle specific setting first, if available
            if vehicle.ad.settings[settingName] ~= nil then
                setting = vehicle.ad.settings[settingName]
            end
        end
        if setting.values[setting.current] == nil then
            setting.current = setting.default
        end
        if setting.values[setting.current] == nil then
            setting.current = 1
        end
        return setting.values[setting.current]
    end
end

function AutoDrive.getSettingState(settingName, vehicle)
    if AutoDrive.settings[settingName] ~= nil then
        local setting = AutoDrive.settings[settingName]
        if setting.isVehicleSpecific and vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.settings ~= nil then
            --try loading vehicle specific setting first, if available
            if vehicle.ad.settings[settingName] ~= nil then
                setting = vehicle.ad.settings[settingName]
            end
        end
        if setting.values[setting.current] == nil then
            setting.current = setting.default
        end
        if setting.values[setting.current] == nil then
            setting.current = 1
        end
        return setting.current
    end
end

function AutoDrive.setSettingState(settingName, value, vehicle)
    if AutoDrive.settings[settingName] ~= nil then
        local setting = AutoDrive.settings[settingName]
        if setting.isVehicleSpecific and vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.settings ~= nil then --try loading vehicle specific setting first, if available
            if vehicle.ad.settings[settingName] ~= nil then
                setting = vehicle.ad.settings[settingName]
            end
        end
        setting.current = value
        setting.new = value
    end
end

function AutoDrive.copySettingsToVehicle(vehicle)
    if vehicle == nil then
        Logging.error("[AD] AutoDrive.copySettingsToVehicle vehicle == nil")
        return
    end
    if vehicle.ad == nil then
        vehicle.ad = {}
    end
    if vehicle.ad.settings == nil then
        vehicle.ad.settings = {}
    end
    for settingName, setting in pairs(AutoDrive.settings) do
        if setting.isVehicleSpecific then
            local settingVehicle = {}
            settingVehicle.values = setting.values
            settingVehicle.texts = setting.texts
            settingVehicle.default = setting.default
            settingVehicle.userDefault = setting.userDefault
            if setting.userDefault ~= nil then
                settingVehicle.current = setting.userDefault
            else
                settingVehicle.current = setting.default
            end
            settingVehicle.text = setting.text
            settingVehicle.tooltip = setting.tooltip
            settingVehicle.translate = setting.translate
            vehicle.ad.settings[settingName] = settingVehicle
        end
    end
end

function AutoDrive.readVehicleSettingsFromXML(vehicle, xmlFile, key)
    if vehicle == nil then
        Logging.error("[AD] AutoDrive.readVehicleSettingsFromXML vehicle == nil")
        return
    end
    if vehicle.ad == nil then
        vehicle.ad = {}
    end
    if vehicle.ad.settings == nil then
        vehicle.ad.settings = {}
    end

    for settingName, setting in pairs(AutoDrive.settings) do
        if setting.isVehicleSpecific and not setting.shallNotBeSaved then
            local settingVehicle = {}
            settingVehicle.values = setting.values
            settingVehicle.default = setting.default
            settingVehicle.userDefault = setting.userDefault
            settingVehicle.isCopyPaste = setting.isCopyPaste
            if setting.userDefault ~= nil then
                settingVehicle.current = setting.userDefault
            else
                settingVehicle.current = setting.default
            end
            vehicle.ad.settings[settingName] = settingVehicle

            if xmlFile:hasProperty(key) then
                local storedSetting = xmlFile:getValue(key .. "#" .. settingName)
                if storedSetting ~= nil then
                    vehicle.ad.settings[settingName].current = storedSetting
                end
            end
        end
    end
end

-- décalage de la goulotte : 0,20 m était l'ancien défaut, enregistré dans chaque véhicule sans que le joueur l'ait
-- choisi. Il passe une fois à 0 (la place décidée) ; un 0,20 m choisi ensuite par le joueur est gardé (fpPipeZero)
AutoDrive.FP_PIPE_OLD = 41
function AutoDrive.fpPipeZero(vehicle, xmlFile, key)
    local ad = vehicle ~= nil and vehicle.ad or nil
    if ad == nil or ad.settings == nil then
        return
    end
    local done = xmlFile ~= nil and xmlFile:hasProperty(key) and xmlFile:getValue(key .. "#fpPipeZero") == true
    local s = ad.settings.pipeOffset
    if not done and s ~= nil and s.current == AutoDrive.FP_PIPE_OLD and s.userDefault ~= AutoDrive.FP_PIPE_OLD then
        s.current = s.default
    end
end

function AutoDrive.saveVehicleSettingsToXMLFile(vehicle, xmlFile, key)
    if vehicle then
        for settingName, setting in pairs(AutoDrive.settings) do
            if setting.isVehicleSpecific and vehicle.ad.settings ~= nil and vehicle.ad.settings[settingName] ~= nil and not setting.shallNotBeSaved then
                xmlFile:setValue(key .. "#" .. settingName, vehicle.ad.settings[settingName].current)
            end
        end
    end
end

function AutoDrive.getMaxTriggerDistance(vehicle)
    -- the max-trigger-distance can be set globally and per-vehicle.
    -- a per-vehicle setting of 0 means "use global value"
    -- NB: this might not be the best place for this function
    local distance = AutoDrive.getSetting("maxTriggerDistanceVehicle", vehicle)
    if distance == 0 then
        distance = AutoDrive.getSetting("maxTriggerDistance")
    end
    return distance
end

-- ------------------------------------------------------------------------------------------------------------
-- FarmPilot (29/11) : moissonneuses et ensileuses, réglages du véhicule par défaut « Restreindre au champ » = Oui
-- et « Éviter les cultures » = Non (manœuvres plus faciles) ; une seule fois par machine (fpHarvestDefaults),
-- seulement si le réglage est encore à l'ancien défaut : un choix du joueur (Strict, Oui...) est gardé et il peut
-- ensuite le changer.
-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT reglages-champ-culture 1.6.7.2] plus de défaut spécial des machines de récolte : Moyen / Moyen comme les autres
AutoDrive.FP_HARVEST_DEFAULTS = {}
-- [FP-FIN reglages-champ-culture 1.6.7.2]

function AutoDrive.fpHarvesterDefaults(vehicle)
    local ad = vehicle ~= nil and vehicle.ad or nil
    if ad == nil or ad.settings == nil or ad.fpHarvestDefaultsDone then
        return
    end
    ad.fpHarvestDefaultsDone = true
    for name, d in pairs(AutoDrive.FP_HARVEST_DEFAULTS) do
        local s = ad.settings[name]
        if s ~= nil and s.current == d.old then
            s.current = d.new
            s.new = d.new
            print(string.format("[FP-Reglages] %s : %s mis à « %s » (défaut des machines de récolte)", tostring(vehicle.getName ~= nil and vehicle:getName() or "?"),
                name, tostring(s.values ~= nil and s.values[d.new])))
        end
    end
end
