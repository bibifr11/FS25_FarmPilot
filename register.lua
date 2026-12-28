--[[
FarmPilot, based on AutoDrive 3.0.1.4

LICENSE (MIT)
MIT License

Copyright (c) 2024 Stephan Schlosser

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

CREDITS
FarmPilot:
bibifr - FarmPilot, based on AutoDrive 3.0.1.4

Translations (FarmPilot):
Turkish: huseyinsayar

Original mod: AutoDrive (https://github.com/Stephan-S/FS25_AutoDrive), MIT licence, Copyright (c) 2024 Stephan Schlosser

Main developers:
Stephan-S
Axel32019
TyKonKet

GUI Textures and Design:
OlfDE

Logo Design:
FinalsFarming 

Others:
Anonymous-any
Roby1164
Gonimy-Vetrom
Bandesss
raxtor
raupach
Dzi4d3k
PromGames
jala15
cristiancundari
Iwan1803
rogeriodec
Efratror
pvaiko
Datalund
Bobster82
criss20ster
Gariot
andrefelipeschulle

Tips & Tricks for Lua/FS: 
DeckerMMIV
]]

--
-- Mod: AutoDrive
--
-- Author: Stephan
-- Email: Stephan910@web.de
-- Date: 17.12.2021
-- Version: 2.0.0.2

-- #############################################################################

source(Utils.getFilename("scripts/Utils/FarmPilotLogFilter.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/FarmPilotLogSwitches.lua", g_currentModDirectory)) -- interrupteurs de logs par catégorie (page debug)
source(Utils.getFilename("scripts/Utils/FarmPilotTraces.lua", g_currentModDirectory)) -- traces privées : fichier à part, interrupteur sur le PC
if fileExists(Utils.getFilename("scripts/TestLogs/TestLogs.lua", g_currentModDirectory)) then -- logs de test par section : version de test seulement
    source(Utils.getFilename("scripts/TestLogs/TestLogsFunctions.lua", g_currentModDirectory))
    source(Utils.getFilename("scripts/TestLogs/TestLogs.lua", g_currentModDirectory))
    if fileExists(Utils.getFilename("scripts/TestLogs/Releves.lua", g_currentModDirectory)) then -- relevés réels pour les rejeux hors jeu
        source(Utils.getFilename("scripts/TestLogs/Releves.lua", g_currentModDirectory))
    end
end
source(Utils.getFilename("scripts/AutoDrive.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/AutoDriveVehicleData.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/AutoDrivePlaceableData.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Specialization.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Sync.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/XML.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Settings.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/AutoDriveReglages.lua", g_currentModDirectory)) -- réglages généraux : index enregistré hors liste remis au défaut
source(Utils.getFilename("scripts/Gui.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/ExternalInterface.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/PathCalculation.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/PathCalculationWidth.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/PathCalculationShift.lua", g_currentModDirectory))

source(Utils.getFilename("scripts/Hud/GenericHudElement.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/Hotspot.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/HudButton.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/HudCounterButton.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/HudSettingsButton.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/HudIcon.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/HudEditorReminder.lua", g_currentModDirectory)) -- fenêtre « Rappel éditeur » (bouton « ? » du HUD)
source(Utils.getFilename("scripts/Hud/DriveGoal.lua", g_currentModDirectory)) -- titre de l'ATH « Conduire - <but> »
source(Utils.getFilename("scripts/Hud/HudSpeedmeter.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/PullDownList.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/HudHarvesterInfo.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/HudTextWrap.lua", g_currentModDirectory)) -- message du HUD trop large : 2 lignes
source(Utils.getFilename("scripts/Hud/HudAnchor.lua", g_currentModDirectory)) -- bas du HUD fixe, grandit vers le haut

source(Utils.getFilename("scripts/Events/GroupsEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/UserDataEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/UpdateSettingsEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/RenameDriverEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/UserConnectedEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/ExperimentalFeaturesEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/MessageEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/InputEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/HudInputEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Hud/HudModeGuide.lua", g_currentModDirectory)) -- (18/11) guide des modes : colonne des icônes de mode à droite du HUD
source(Utils.getFilename("scripts/Events/AutonomousToolEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/TrailerSwapEvent.lua", g_currentModDirectory)) -- dossier des places de l'échange de bennes
source(Utils.getFilename("scripts/Events/DeliverJobsEvent.lua", g_currentModDirectory)) -- Charger et livrer autonome : réglages envoyés au serveur
source(Utils.getFilename("scripts/Events/HeaderTractorEvent.lua", g_currentModDirectory)) -- véhicule de la remorque porte-barre
source(Utils.getFilename("scripts/Events/UnloaderPickEvent.lua", g_currentModDirectory)) -- (02/12) bennes choisies à la main
source(Utils.getFilename("scripts/Events/UnloadCallEvent.lua", g_currentModDirectory)) -- (18/12) appel pour vider (vidage Manuel)
source(Utils.getFilename("scripts/Events/SiloCompactEvent.lua", g_currentModDirectory)) -- fenêtre « Tassage du silo » : réglages, Démarrer / Arrêter
source(Utils.getFilename("scripts/Events/LoaderEvent.lua", g_currentModDirectory)) -- (16/11) mode « Chargeur » : réglages du HUD
source(Utils.getFilename("scripts/Events/DebugSettingsEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/StartStopEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/FieldPlanEvent.lua", g_currentModDirectory)) -- (17/11) plan du champ, du serveur aux clients
source(Utils.getFilename("scripts/Events/FieldTeamEvent.lua", g_currentModDirectory)) -- (17/11) équipe et progression d'un plan, du serveur aux clients
source(Utils.getFilename("scripts/Events/FieldPlanWindowEvent.lua", g_currentModDirectory)) -- (17/11) fenêtre « Plan du champ » : réglages au serveur, plan au client

source(Utils.getFilename("scripts/Events/Graph/CreateMapMarkerEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/DeleteMapMarkerEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/RenameMapMarkerEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/ChangeMapMarkerGroupEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/ToggleConnectionEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/DeleteWayPointsEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/CreateWayPointEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/RecordWayPointEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/MoveWayPointEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/RoutesUploadEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/SectionEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/SetConnectionEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/CreateSplineConnectionEvent.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Events/Graph/CreatePlaceableEvent.lua", g_currentModDirectory))

source(Utils.getFilename("scripts/Utils/AutoDriveTON.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/TrailerUtil.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/CombineUtil.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/UtilFuncs.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/UtilFuncsSmoothDrive.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/Queue.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/RingQueue.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/Buffer.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/FlaggedTable.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/CollisionDetectionUtils.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/PathFinderUtils.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/Dubins.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/AutoDriveUtilFuncs.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/AutoDriveFoldGuard.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/MotorStartWait.lua", g_currentModDirectory)) -- lancé moteur éteint : 5 s pour démarrer, « Démarre (5 s) » dans la fenêtre
source(Utils.getFilename("scripts/Utils/AutoDriveFoldGround.lua", g_currentModDirectory)) -- repli : points collés au sol (rampe) recalés même quand personne n'est près
source(Utils.getFilename("scripts/Utils/SortedQueue.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/DevFuncs.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/TrafficSplineUtils.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Utils/FieldPointGenerator.lua", g_currentModDirectory))

source(Utils.getFilename("scripts/Manager/RoutesManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/DrawingManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/ChaseDisplay.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/MessagesManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/GraphManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/GraphManagerStart.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/DirtRoadManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/DirtRoadAccessZone.lua", g_currentModDirectory)) -- tertiaire près de la destination, raccourci une fois par passage, voir DirtRoadAccessZone.lua
source(Utils.getFilename("scripts/Manager/AccessRoadManager.lua", g_currentModDirectory)) -- 4e type « route d'accès », voir AccessRoadManager.lua
source(Utils.getFilename("scripts/Manager/AccessRoadStart.lua", g_currentModDirectory)) -- pas de départ sur une route d'accès, voir AccessRoadStart.lua
source(Utils.getFilename("scripts/Manager/RoadSpeedManager.lua", g_currentModDirectory)) -- vitesse par type de route (calcul et conduite), voir RoadSpeedManager.lua
source(Utils.getFilename("scripts/Manager/GroundSpeedManager.lua", g_currentModDirectory)) -- limitation de vitesse au choix : aucune, sol et roues, routes, voir GroundSpeedManager.lua
source(Utils.getFilename("scripts/Manager/GateRegistry.lua", g_currentModDirectory)) -- portails et portes animés de la carte, voir GateRegistry.lua
source(Utils.getFilename("scripts/Manager/GateManager.lua", g_currentModDirectory)) -- portail fermé sur la route : ouvert puis refermé, voir GateManager.lua
source(Utils.getFilename("scripts/Manager/RoadTypesVehicles.lua", g_currentModDirectory)) -- routes secondaires / tertiaires par type de véhicule, voir RoadTypesVehicles.lua
source(Utils.getFilename("scripts/Manager/TriggerManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/RefuelPlaces.lua", g_currentModDirectory)) -- point de chaque pompe, voir RefuelPlaces.lua
source(Utils.getFilename("scripts/Manager/HarvestManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/HarvestManagerChopperJob.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/HarvestManagerCombineJob.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/HarvestManagerQueue.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/InputManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/UserDataManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/MultipleTargetsManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/Scheduler.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/UnloadManager.lua", g_currentModDirectory))
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
source(Utils.getFilename("registerTasks.lua", g_currentModDirectory)) -- chargement des tâches, capteurs et modules -- [morceau]
source(Utils.getFilename("registerModes.lua", g_currentModDirectory)) -- chargement des modes, gestionnaires et fenêtres -- [morceau]
source(Utils.getFilename("registerPlan.lua", g_currentModDirectory)) -- chargement du plan de champ et des derniers fichiers -- [morceau]
source(Utils.getFilename("registerTypes.lua", g_currentModDirectory)) -- inscription du mod, des véhicules et des événements -- [morceau]
