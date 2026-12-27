--[[
values - values which are used as return by getSetting with index current
current - current index of values which is in use
default - index used by first use of AD or invoked by settings screen default button
texts - showed in the settings screen selections, translated to current language
translate - enable translation of the texts, if not set true no translation will be applied
tooltip - help text shown in the settings screen
isVehicleSpecific - this setting is specific for the current vehicle only
isUserSpecific - this setting is specific for the current user only
if isVehicleSpecific is false or nil and isUserSpecific is false or nil the setting is global
shallNotBeSaved - this setting is only valid during runtime and will not be saved
isCopyPaste - this setting could be copy and paste from one vehicle to another
]]

AutoDrive.settings = {}

-- FarmPilot (14/11) : « Clignotant automatique » devient un simple Oui/Non (Oui = 70°, la valeur validée en jeu).
-- L'angle reste utilisé par TurnLights.lua / TurnLightsBends.lua. Ancien index enregistré (3 à 17) : remis à
-- Oui par AutoDrive.getSetting (index hors liste = défaut), voir aussi scripts/Utils/AutoDriveReglages.lua.
-- [FP-DEBUT reglages-champ-culture 1.6.7.2] clignotant toujours actif, réglage retiré du menu (ligne cachée, AutoDriveAddon.lua)
AutoDrive.settings.blinkValue = {
    values = {70, 70},
-- [FP-FIN reglages-champ-culture 1.6.7.2]
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_blinkValue",
    tooltip = "gui_ad_blinkValue_tooltip",
    translate = true,
    isVehicleSpecific = false
}
--[==[ Mis de côté (14/11) : angle réglable de 0 à 160° (0 = clignotants désactivés)
AutoDrive.settings.blinkValue = {
    values = {
        0,
        10,
        20,
        30,
        40,
        50,
        60,
        70,
        80,
        90,
        100,
        110,
        120,
        130,
        140,
        150,
        160
    },
    texts = {
        "0",
        "10",
        "20",
        "30",
        "40",
        "50",
        "60",
        "70",
        "80",
        "90",
        "100",
        "110",
        "120",
        "130",
        "140",
        "150",
        "160"
    },
    default = 1,
    current = 1,
    text = "gui_ad_blinkValue",
    tooltip = "gui_ad_blinkValue_tooltip",
    translate = false,
    isVehicleSpecific = false
}
]==]

AutoDrive.settings.collisionHeigth = {
    values = {
        0.25,
        0.5,
        0.75,
        1.0,
        1.25,
        1.5,
        1.75,
        2.0,
        2.25,
        2.5,
        2.75,
        3.0,
        3.25,
        3.5,
        3.75,
        4.0
    },
    texts = {
        "0.25 m",
        "0.5 m",
        "0.75 m",
        "1.0 m",
        "1.25 m",
        "1.5 m",
        "1.75 m",
        "2.0 m",
        "2.25 m",
        "2.5 m",
        "2.75 m",
        "3.0 m",
        "3.25 m",
        "3.5 m",
        "3.75 m",
        "4.0 m"
    },
    default = 2,
    current = 2,
    text = "gui_ad_collisionHeigth",
    tooltip = "gui_ad_collisionHeigth_tooltip",
    translate = false,
    isVehicleSpecific = false
}


AutoDrive.settings.pipeOffset = {
    values = {
        -5.0,
        -4.75,
        -4.5,
        -4.25,
        -4.0,
        -3.75,
        -3.5,
        -3.25,
        -3.0,
        -2.75,
        -2.5,
        -2.25,
        -2.0,
        -1.75,
        -1.5,
        -1.25,
        -1.0,
        -0.95,
        -0.9,
        -0.85,
        -0.8,
        -0.75,
        -0.7,
        -0.65,
        -0.6,
        -0.55,
        -0.5,
        -0.45,
        -0.4,
        -0.35,
        -0.3,
        -0.25,
        -0.2,
        -0.15,
        -0.1,
        -0.05,
        0,
        0.05,
        0.1,
        0.15,
        0.2,
        0.25,
        0.3,
        0.35,
        0.4,
        0.45,
        0.5,
        0.55,
        0.6,
        0.65,
        0.7,
        0.75,
        0.8,
        0.85,
        0.9,
        0.95,
        1.0,
        1.05,
        1.10,
        1.15,
        1.20,
        1.25,
        1.30,
        1.35,
        1.40,
        1.45,
        1.5,
        1.55,
        1.60,
        1.65,
        1.70,
        1.75,
        2.0,
        2.25,
        2.5,
        2.75,
        3.0,
        3.25,
        3.5,
        3.75,
        4.0,
        4.25,
        4.5,
        4.75,
        5.0
    },
    texts = {
        "-5.0m",
        "-4.75m",
        "-4.5m",
        "-4.25m",
        "-4.0m",
        "-3.75m",
        "-3.5m",
        "-3.25m",
        "-3.0m",
        "-2.75m",
        "-2.5m",
        "-2.25m",
        "-2.0m",
        "-1.75m",
        "-1.5m",
        "-1.25m",
        "-1.0m",
        "-0.95m",
        "-0.9m",
        "-0.85m",
        "-0.8m",
        "-0.75m",
        "-0.7m",
        "-0.65m",
        "-0.6m",
        "-0.55m",
        "-0.5m",
        "-0.45m",
        "-0.4m",
        "-0.35m",
        "-0.3m",
        "-0.25m",
        "-0.2m",
        "-0.15m",
        "-0.1m",
        "-0.05m",
        "0 m",
        "0.05 m",
        "0.1 m",
        "0.15 m",
        "0.2 m",
        "0.25 m",
        "0.3 m",
        "0.35 m",
        "0.4 m",
        "0.45 m",
        "0.5 m",
        "0.55 m",
        "0.6 m",
        "0.65 m",
        "0.7 m",
        "0.75 m",
        "0.8 m",
        "0.85 m",
        "0.9 m",
        "0.95 m",
        "1.0 m",
        "1.05 m",
        "1.10 m",
        "1.15 m",
        "1.20 m",
        "1.25 m",
        "1.30 m",
        "1.35 m",
        "1.40 m",
        "1.45 m",
        "1.5 m",
        "1.55 m",
        "1.60 m",
        "1.65 m",
        "1.70 m",
        "1.75 m",
        "2.0 m",
        "2.25 m",
        "2.5 m",
        "2.75 m",
        "3.0 m",
        "3.25 m",
        "3.5 m",
        "3.75 m",
        "4.0 m",
        "4.25 m",
        "4.5 m",
        "4.75 m",
        "5.0 m"
    },
    default = 37, -- 0 m : la place décidée (moissonneuse : milieu de la benne ; arracheuse : bord de la benne)
    current = 37,
    text = "gui_ad_pipe_offset",
    tooltip = "gui_ad_pipe_offset_tooltip",
    translate = false,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.followDistance = {
    values = {
        0,
        0.25,
        0.5,
        0.75,
        1.0,
        1.25,
        1.5,
        1.75,
        2.0,
        2.25,
        2.5,
        2.75,
        3.0,
        3.25,
        3.5,
        3.75,
        4.0,
        4.25,
        4.5,
        4.75,
        5.0,
        5.25,
        5.5,
        5.75,
        6.0,
        6.25,
        6.5,
        6.75,
        7.0,
        7.25,
        7.5,
        7.75,
        8.0
    },
    texts = {
        "0 m",
        "0.25 m",
        "0.5 m",
        "0.75 m",
        "1.0 m",
        "1.25 m",
        "1.5 m",
        "1.75 m",
        "2.0 m",
        "2.25 m",
        "2.5 m",
        "2.75 m",
        "3.0 m",
        "3.25 m",
        "3.5 m",
        "3.75 m",
        "4.0 m",
        "4.25 m",
        "4.5 m",
        "4.75 m",
        "5.0 m",
        "5.25 m",
        "5.5 m",
        "5.75 m",
        "6.0 m",
        "6.25 m",
        "6.5 m",
        "6.75 m",
        "7.0 m",
        "7.25 m",
        "7.5 m",
        "7.75 m",
        "8.0 m"
    },
    default = 8,
    current = 8,
    text = "gui_ad_followDistance",
    tooltip = "gui_ad_followDistance_tooltip",
    translate = false,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.lookAheadTurning = {
    values = {4, 5, 6, 7, 8, 10, 12},
    texts = {"4 m", "5 m", "6 m", "7 m", "8 m", "10 m", "12 m"},
    default = 5,
    current = 5,
    text = "gui_ad_lookahead_turning",
    tooltip = "gui_ad_lookahead_turning_tooltip",
    translate = false,
    isVehicleSpecific = false
}

AutoDrive.settings.mapMarkerDetour = {
    values = {0, 10, 50, 100, 200, 300, 500, 1000, 10000},
    texts = {"0m", "10m", "50m", "100m", "200m", "500m", "1000m", "10000m"},
    default = 1,
    current = 1,
    text = "gui_ad_mapMarkerDetour",
    tooltip = "gui_ad_mapMarkerDetour_tooltip",
    translate = false,
    isVehicleSpecific = false
}

AutoDrive.settings.autoConnectStart = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_autoConnect_start",
    tooltip = "gui_ad_autoConnect_start_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.autoConnectEnd = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_autoConnect_end",
    tooltip = "gui_ad_autoConnect_end_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.parkInField = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_parkInField",
    tooltip = "gui_ad_parkInField_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.unloadFillLevel = {
    values = {0.0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.85, 0.90, 0.95, 0.99, 1},
    texts = {"0%", "10%", "20%", "30%", "40%", "50%", "60%", "70%", "80%", "85%", "90%", "95%", "99%", "100%"},
    default = 10,
    current = 10,
    text = "gui_ad_unloadFillLevel",
    tooltip = "gui_ad_unloadFillLevel_tooltip",
    translate = false,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.findDriver = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_findDriver",
    tooltip = "gui_ad_findDriver_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.guiScale = {
    values = {0, 0.4,0.45,0.5,0.55,0.6,0.65,0.7,0.75,0.8,0.85,0.9,0.95,1,1.05,1.1,1.15,1.2,1.25,1.3,1.35,1.4,1.45,1.5,1.55,1.6,1.65,1.7,1.75,1.8,1.85,1.9,1.95,2},
    texts = {
        "gui_ad_default", -- traduit (« Par défaut »), voir SettingsPage.lua
        "40%",
        "45%",
        "50%",
        "55%",
        "60%",
        "65%",
        "70%",
        "75%",
        "80%",
        "85%",
        "90%",
        "95%",
        "100%",
        "105%",
        "110%",
        "115%",
        "120%",
        "125%",
        "130%",
        "135%",
        "140%",
        "145%",
        "150%",
        "155%",
        "160%",
        "165%",
        "170%",
        "175%",
        "180%",
        "185%",
        "190%",
        "195%",
        "200%"
    },
    default = 1,
    current = 1,
    text = "gui_ad_gui_scale",
    tooltip = "gui_ad_gui_scale_tooltip",
    translate = false,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.notifications = {
    values = {0, 0.5, 1, 2, 5, math.huge},
    texts = {"gui_ad_notifications_text_1", "gui_ad_notifications_text_2", "gui_ad_notifications_text_3", "gui_ad_notifications_text_4", "gui_ad_notifications_text_5", "gui_ad_notifications_text_6"},
    default = 3,
    current = 3,
    text = "gui_ad_notifications",
    tooltip = "gui_ad_notifications_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

--[==[ Mis de côté (09/11) : « Sortie du champ » inutilisé, la sortie de champ est gérée par ExitFieldTaskExitPoints.lua
AutoDrive.settings.exitField = {
    values = {0, 1, 2},
    texts = {"gui_ad_default", "gui_ad_after_start", "gui_ad_closest"},
    default = 1,
    current = 1,
    text = "gui_ad_exitField",
    tooltip = "gui_ad_exitField_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}
]==]

-- (14/11) « Sortie de champ » remis, à la manière de FarmPilot : « Par défaut » = l'entrée du champ d'abord, puis les
-- points de route les plus proches (ExitFieldTaskExitPoints.lua) ; « Le plus proche » = le point de route le plus
-- proche d'abord, l'entrée sans priorité, comme AutoDrive (routes tracées juste hors du champ). Nouveau nom
-- (fpExitField) : les valeurs d'exitField gardées par AutoDrive dans les parties (3 choix) ne sont pas reprises.
AutoDrive.settings.fpExitField = {
    values = {1, 2},
    texts = {"gui_ad_default", "gui_ad_closest"},
    default = 1,
    current = 1,
    text = "gui_ad_exitField",
    tooltip = "gui_ad_exitField_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

-- (17/11) « Plein pendant le travail sous » : réglage du tracteur, part du réservoir le plus bas (gazole, AdBlue...)
-- en dessous de laquelle le travail s'arrête pour le plein (presse sans Courseplay, plan FarmPilot), puis reprend ;
-- « Jamais » = pas de plein pendant le travail (seulement à la fin du champ). Lu par ADFuelRun.workThreshold.
AutoDrive.settings.fpFuelDuringWork = {
    values = {0, 0.05, 0.10, 0.15, 0.20},
    texts = {"gui_ad_fpFuelWork_off", "gui_ad_fpFuelWork_5", "gui_ad_fpFuelWork_10", "gui_ad_fpFuelWork_15", "gui_ad_fpFuelWork_20"},
    default = 2,
    current = 2,
    text = "gui_ad_fpFuelWork",
    tooltip = "gui_ad_fpFuelWork_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.showHelp = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_showHelp",
    tooltip = "gui_ad_showHelp_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.driverWages = {
    values = {0, 0.5, 1, 2.5, 5.0, 10.0},
    texts = {"0%", "50%", "100%", "250%", "500%", "1000%"},
    default = 3,
    current = 3,
    text = "gui_ad_driverWages",
    tooltip = "gui_ad_driverWages_tooltip",
    translate = false,
    isVehicleSpecific = false
}

AutoDrive.settings.showNextPath = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_showNextPath",
    tooltip = "gui_ad_showNextPath_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.avoidFruit = {
    -- "strict": same as yes, but the pathfinder never drops it as a fallback
    values = {false, true, "strict"},
    -- [FP-DEBUT reglages-champ-culture 1.6.7.2] OFF / Moyen / Strict, Moyen par défaut
    texts = {"gui_ad_off", "gui_fp_medium", "gui_ad_strict"},
    -- [FP-FIN reglages-champ-culture 1.6.7.2]
    default = 2,
    current = 2,
    text = "gui_ad_avoidFruit",
    tooltip = "gui_ad_avoidFruit_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.pathFinderTime = {
    values = {0.25, 0.5, 1.0, 1.5, 2, 3},
    texts = {"x0.25", "x0.5", "x1.0", "x1.5", "x2", "x3"},
    default = 2,
    current = 2,
    text = "gui_ad_pathFinderTime",
    tooltip = "gui_ad_pathFinderTime_tooltip",
    translate = false,
    isVehicleSpecific = false
}

AutoDrive.settings.lineHeight = {
    values = {0, 4},
    texts = {"gui_ad_ground", "gui_ad_aboveDriver"},
    default = 1,
    current = 1,
    text = "gui_ad_lineHeight",
    tooltip = "gui_ad_lineHeight_tooltip",
    translate = true,
    isVehicleSpecific = false,
    isUserSpecific = true
}

AutoDrive.settings.enableTrafficDetection = {
    values = {0, 1},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_enableTrafficDetection",
    tooltip = "gui_ad_enableTrafficDetection_tooltip",
    translate = true,
    isVehicleSpecific = false
}

-- croisement : marche/arrêt, délai, recul maximum et marge ne sont plus des réglages du joueur (24/11) : valeurs fixes
-- dans TrafficYieldModule.lua (YIELD_DELAY_S, MAX_REVERSE, LATERAL_MARGIN). Seul le côté de circulation reste au menu.
-- contournement d'obstacle : marche/arrêt, délai et recul ne sont plus des réglages du joueur (24/11) : valeurs fixes dans
-- ObstacleDetourModule.lua (DETOUR_DELAY_S, DETOUR_REVERSE).
AutoDrive.settings.trafficYieldDriveSide = {
    values = {1, 2},
    texts = {"gui_ad_trafficYieldDriveSide_right", "gui_ad_trafficYieldDriveSide_left"},
    default = 1,
    current = 1,
    text = "gui_ad_trafficYieldDriveSide",
    tooltip = "gui_ad_trafficYieldDriveSide_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.cornerSwingEnabled = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_cornerSwingEnabled",
    tooltip = "gui_ad_cornerSwingEnabled_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.avoidEnabled = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_avoidEnabled",
    tooltip = "gui_ad_avoidEnabled_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.fieldParkWhileWaiting = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 2,
    current = 2,
    text = "gui_ad_fieldParkWhileWaiting",
    tooltip = "gui_ad_fieldParkWhileWaiting_tooltip",
    translate = true,
    isVehicleSpecific = false
}

-- mode Autonome quand Courseplay n'est pas installé : 1 = attendre, 2 = ouvrier du jeu (mode « Classique »)
AutoDrive.settings.autonomousNoCp = {
    values = {1, 2},
    texts = {"gui_ad_autonomousNoCp_wait", "gui_ad_autonomousNoCp_ai"},
    default = 1,
    current = 1,
    text = "gui_ad_autonomousNoCp",
    tooltip = "gui_ad_autonomousNoCp_tooltip",
    translate = true,
    isVehicleSpecific = false
}

-- (17/11) travail au champ en mode Autonome (sol, semis, pulvé, engrais, fumier / lisier) : 1 = parcours Courseplay, 2 = plan FarmPilot, 3 = Auto (plan FarmPilot si
-- Courseplay est absent ou n'a aucun parcours de la largeur de l'outil sur le champ), voir AutonomousFieldWorkSource.lua
AutoDrive.settings.fieldPlanSource = {
    values = {1, 2, 3},
    texts = {"gui_ad_fieldPlanSource_cp", "gui_ad_fieldPlanSource_fp", "gui_ad_fieldPlanSource_auto"},
    default = 3,
    current = 3,
    text = "gui_ad_fieldPlanSource",
    tooltip = "gui_ad_fieldPlanSource_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.shovelWidth = {
    values = {0, 0.2, 0.4, 0.6, 0.8, 1, 1.2, 1.4, 1.6, 1.8, 2.0, 2.2, 2.4, 2.6, 2.8, 3.0, 3.2, 3.4, 3.6, 3.8, 4.0},
    texts = {"0m", "0.2m", "0.4m", "0.6m", "0.8m", "1.0m", "1.2m", "1.4m", "1.6m", "1.8m", "2.0m", "2.2m", "2.4m", "2.6m", "2.8m", "3.0m", "3.2m", "3.4m", "3.6m", "3.8m", "4.0m"},
    default = 1,
    current = 1,
    text = "gui_ad_shovelWidth",
    tooltip = "gui_ad_shovelWidth_tooltip",
    translate = false,
    isVehicleSpecific = true
}


AutoDrive.settings.shovelHeight = {
    values = {
        -0.5,
        -0.48,
        -0.46,
        -0.44,
        -0.42,
        -0.40,
        -0.38,
        -0.36,
        -0.34,
        -0.32,
        -0.3,
        -0.28,
        -0.26,
        -0.24,
        -0.22,
        -0.20,
        -0.18,
        -0.16,
        -0.14,
        -0.12,
        -0.10,
        -0.08,
        -0.06,
        -0.04,
        -0.02,
        0,
        0.02,
        0.04,
        0.06,
        0.08,
        0.1,
        0.12,
        0.14,
        0.16,
        0.18,
        0.20,
        0.22,
        0.24,
        0.26,
        0.28,
        0.3,
        0.32,
        0.34,
        0.36,
        0.38,
        0.40,
        0.42,
        0.44,
        0.46,
        0.48,
        0.5
    },
    texts = {
        "-50cm",
        "-48cm",
        "-46cm",
        "-44cm",
        "-42cm",
        "-40cm",
        "-38cm",
        "-36cm",
        "-34cm",
        "-32cm",
        "-30cm",
        "-28cm",
        "-26cm",
        "-24cm",
        "-22cm",
        "-20cm",
        "-18cm",
        "-16cm",
        "-14cm",
        "-12cm",
        "-10cm",
        "-8cm",
        "-6cm",
        "-4cm",
        "-2cm",
        "0cm",
        "2cm",
        "4cm",
        "6cm",
        "8cm",
        "10cm",
        "12cm",
        "14cm",
        "16cm",
        "18cm",
        "20cm",
        "22cm",
        "24cm",
        "26cm",
        "28cm",
        "30cm",
        "32cm",
        "34cm",
        "36cm",
        "38cm",
        "40cm",
        "42cm",
        "44cm",
        "46cm",
        "48cm",
        "50cm"
    },
    default = 26,
    current = 26,
    text = "gui_ad_shovelHeight",
    tooltip = "gui_ad_shovelHeight_tooltip",
    translate = false,
    isVehicleSpecific = true
}

AutoDrive.settings.useFolders = {
    values = {false, true},
    texts = {"gui_ad_no", "gui_ad_yes"},
    default = 1,
    current = 1,
    text = "gui_ad_useFolders",
    tooltip = "gui_ad_useFolders_tooltip",
    translate = true,
    isVehicleSpecific = false
}

AutoDrive.settings.preCallLevel = {
    values = {0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.85, 0.90, 1},
    texts = {"0%", "10%", "20%", "30%", "40%", "50%", "60%", "70%", "80%", "85%", "90%", "100%"},
    default = 7,
    current = 7,
    text = "gui_ad_preCallLevel",
    tooltip = "gui_ad_preCallLevel_tooltip",
    translate = false,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.chaseSide = {
    values = {AutoDrive.CHASEPOS_AUTO, AutoDrive.CHASEPOS_LEFT, AutoDrive.CHASEPOS_REAR, AutoDrive.CHASEPOS_RIGHT},
    texts = {"Auto", "AD_task_chase_side_left", "AD_task_chase_side_rear", "AD_task_chase_side_right"},
    default = 1,
    current = 1,
    text = "gui_ad_chaseSide",
    tooltip = "gui_ad_chaseSide_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.rotateTargets = {
    values = {AutoDrive.RT_NONE, AutoDrive.RT_ONLYPICKUP, AutoDrive.RT_ONLYDELIVER, AutoDrive.RT_PICKUPANDDELIVER},
    texts = {"gui_ad_none", "gui_ad_onlyPickup", "gui_ad_onlyDeliver", "gui_ad_PickupandDeliver"},
    default = 1,
    current = 1,
    text = "gui_ad_rotateTargets",
    tooltip = "gui_ad_rotateTargets_tooltip",
    translate = true,
    isVehicleSpecific = true,
    isCopyPaste = true
}

AutoDrive.settings.maxTriggerDistance = {
    values = {10, 25, 50, 100, 200},
    texts = {"10 m", "25 m", "50 m", "100 m", "200 m"},
    default = 2,
    current = 2,
    text = "gui_ad_maxTriggerDistance",
    tooltip = "gui_ad_maxTriggerDistance_tooltip",
    translate = false,
    isVehicleSpecific = false
}

AutoDrive.settings.maxTriggerDistanceVehicle = {
    values = {0, 10, 25, 50, 100, 200},
    texts = {"gui_ad_useGlobalSetting", "10 m", "25 m", "50 m", "100 m", "200 m"},
    default = 0,
    current = 0,
    text = "gui_ad_maxTriggerDistance",
    tooltip = "gui_ad_maxTriggerDistance_tooltip",
    translate = true,
    isVehicleSpecific = true,
}
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
source(Utils.getFilename("scripts/SettingsDisplay.lua", g_currentModDirectory)) -- réglages d'affichage, éclairage, sons et enregistrement -- [morceau]
