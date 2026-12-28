-- [morceau] Modes : chargement des modes, gestionnaires et fenêtres. Suite de register.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.

source(Utils.getFilename("scripts/Modes/AbstractMode.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/DriveToMode.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/UnloadAtMode.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/PickupAndDeliverMode.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/SavegameResume.lua", g_currentModDirectory)) -- chargement de la partie : « Collecter et livrer » reprend, réseau caché
source(Utils.getFilename("scripts/Modes/LoadMode.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/BGAMode.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderMode.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderModeJobDone.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderModeBlocked.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderModeQueue.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderModeFillNode.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderModeTracks.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderModeCourseplay.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderModeChopperChase.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderModeCutLine.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/CombineUnloaderModePlaceGuard.lua", g_currentModDirectory)) -- (19/11) place sous la goulotte jamais sur un autre champ
source(Utils.getFilename("scripts/Modules/OneGroundFields.lua", g_currentModDirectory)) -- [FP benne-champs-reunis] champs du jeu réunis sur un même sol : un seul champ pour les bennes (avant CombineUnloaderModeOtherField.lua)
source(Utils.getFilename("scripts/Modes/CombineUnloaderModeOtherField.lua", g_currentModDirectory)) -- (22/11) benne sur un autre champ : d'abord vers le point du champ par le réseau
source(Utils.getFilename("scripts/Modes/AutonomousMode.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/AutonomousFront.lua", g_currentModDirectory)) -- mode Autonome : attelage avant (outils frontaux, masses)
source(Utils.getFilename("scripts/Modes/AutonomousNoseIn.lua", g_currentModDirectory)) -- mode Autonome : entrée le nez en avant dans une place prise en marche arrière
source(Utils.getFilename("scripts/Modes/AutonomousParkButton.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/AutonomousManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/AutonomousManagerFields.lua", g_currentModDirectory)) -- mode Autonome : champs, ouvrier du jeu
source(Utils.getFilename("scripts/Manager/AutonomousManagerTools.lua", g_currentModDirectory)) -- mode Autonome : outil attelé, outil à atteler
source(Utils.getFilename("scripts/Manager/AutonomousManagerFront.lua", g_currentModDirectory)) -- mode Autonome : attelage avant (outils frontaux, masses)
source(Utils.getFilename("scripts/Manager/AutonomousManagerCourses.lua", g_currentModDirectory)) -- mode Autonome : parcours enregistrés de Courseplay
source(Utils.getFilename("scripts/Manager/SeederManager.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Manager/LevelWatch.lua", g_currentModDirectory)) -- Charger et livrer autonome : niveaux de la ferme
source(Utils.getFilename("scripts/Manager/MassZoneManager.lua", g_currentModDirectory)) -- (17/11) zone des masses : carré au sol après une destination
source(Utils.getFilename("scripts/Manager/BalerManager.lua", g_currentModDirectory)) -- presse : presse attelée, andains, ficelle / filet
source(Utils.getFilename("scripts/Modes/AutonomousRefill.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Modes/AutonomousBalerRefill.lua", g_currentModDirectory)) -- (15/11) presse : recharge de la ficelle / du filet par le plein du semoir
source(Utils.getFilename("scripts/Manager/SprayerManager.lua", g_currentModDirectory)) -- épandeurs et pulvés en Autonome, voir SprayerManager.lua
source(Utils.getFilename("scripts/Modes/AutonomousHeader.lua", g_currentModDirectory)) -- mode Autonome : moissonneuse équipée seule (remorque porte-barre)
source(Utils.getFilename("scripts/Modes/AutonomousHeaderMount.lua", g_currentModDirectory)) -- place de la barre de coupe sur sa remorque porte-barre
source(Utils.getFilename("scripts/Modes/AutonomousHeaderTractor.lua", g_currentModDirectory)) -- tracteur de la remorque porte-barre, roue dentée de la moissonneuse
source(Utils.getFilename("scripts/Modes/AutonomousHeaderSpot.lua", g_currentModDirectory)) -- remorque porte-barre : arrêt au départ, côté de la barre dégagé
source(Utils.getFilename("scripts/Modes/AutonomousHeaderCollect.lua", g_currentModDirectory)) -- fin de champ : la remorque porte-barre vient à la moissonneuse, jamais de route avec la barre
source(Utils.getFilename("scripts/Modes/AutonomousHeaderFollow.lua", g_currentModDirectory)) -- la moissonneuse suit la remorque, s'arrête avant le chemin du champ
source(Utils.getFilename("scripts/Modes/AutonomousHeaderBackIn.lua", g_currentModDirectory)) -- remorque porte-barre reculée en biais dans l'entrée du champ
source(Utils.getFilename("scripts/Modes/AutonomousHeaderCross.lua", g_currentModDirectory)) -- (16/11) champ fermé (muret) : remorque porte-barre reculée en travers du chemin, côté herbe
source(Utils.getFilename("scripts/Modes/AutonomousHeaderClear.lua", g_currentModDirectory)) -- barre prise : le tracteur dégage d'abord, la moissonneuse repart ensuite
source(Utils.getFilename("scripts/Modes/AutonomousHeaderParkButton.lua", g_currentModDirectory)) -- bouton parking, moissonneuse avec sa barre : la barre d'abord sur sa remorque
source(Utils.getFilename("scripts/Modes/AutonomousHeaderChoice.lua", g_currentModDirectory)) -- barre choisie ou selon la culture, changement de barre
source(Utils.getFilename("scripts/Modes/AutonomousMassAuto.lua", g_currentModDirectory)) -- (17/11) « Masse auto » : masse avant selon le poids de l'outil
source(Utils.getFilename("scripts/Modes/AutonomousHeaderGround.lua", g_currentModDirectory)) -- barre sans remorque (coupe à maïs) : posée par la moissonneuse
source(Utils.getFilename("scripts/Modes/AutonomousHeaderEntry.lua", g_currentModDirectory)) -- barre prise : entrée directe dans le champ, jamais de route trop étroite pour la barre
source(Utils.getFilename("scripts/Modes/AutonomousHeaderNextField.lua", g_currentModDirectory)) -- (16/11) champ suivant : la remorque porte-barre change de champ avec la moissonneuse
source(Utils.getFilename("scripts/Modes/AutonomousHeaderLeave.lua", g_currentModDirectory)) -- (17/11) une moissonneuse ne quitte jamais un champ avec la coupe montée
source(Utils.getFilename("scripts/Modes/AutonomousHeaderRoadBack.lua", g_currentModDirectory)) -- remorque porte-barre reculée tout droit jusqu'à la route, barre prise au croisement
source(Utils.getFilename("scripts/Modes/AutonomousHeaderFieldAxis.lua", g_currentModDirectory)) -- (27/12) remorque porte-barre dans le champ : sol du même tenant, place en face du chemin
source(Utils.getFilename("scripts/Modes/AutonomousHeaderYard.lua", g_currentModDirectory)) -- remorque porte-barre posée hors de la route près du bout quand rien ne va le long de la route
source(Utils.getFilename("scripts/Modes/AutonomousHeaderPlanStart.lua", g_currentModDirectory)) -- remorque porte-barre : trajet de la moissonneuse jusqu'au départ du plan contrôlé avant la pose
source(Utils.getFilename("scripts/Modes/AutonomousHeaderAccess.lua", g_currentModDirectory)) -- barre prise : trajet calculé avant la pose, roulé jusqu'au départ du plan
source(Utils.getFilename("scripts/Modes/AutonomousHeaderReturn.lua", g_currentModDirectory)) -- fin de champ : moissonneuse et remorque porte-barre gardent leur écart sur la route du retour
source(Utils.getFilename("scripts/Modes/AutonomousHeaderGate.lua", g_currentModDirectory)) -- la moissonneuse attend en face de l'entrée du champ, la barre est arrêtée devant elle
source(Utils.getFilename("scripts/Modes/AutonomousHeaderStuck.lua", g_currentModDirectory)) -- (16/11) tracteur de la remorque porte-barre bloqué par un objet fixe : endroit suivant, jamais d'attente sans fin
source(Utils.getFilename("scripts/Modes/AutonomousHeaderSpotSpread.lua", g_currentModDirectory)) -- (27/12) recherche de la place de la remorque porte-barre étalée sur plusieurs images, le tracteur attend sur place
source(Utils.getFilename("scripts/Modes/AutonomousHeaderFieldLead.lua", g_currentModDirectory)) -- (17/11) barre posée dans le champ, amenée au champ suivant : la plus près de la sortie part la première
source(Utils.getFilename("scripts/Modes/AutonomousHeaderHookup.lua", g_currentModDirectory)) -- gestes du chauffeur : brancher la barre, la verrouiller sur sa remorque
source(Utils.getFilename("scripts/Modes/AutonomousHarvesterUnloaders.lua", g_currentModDirectory)) -- bennes qui suivent le champ de la moissonneuse
-- [FP-DEBUT Recolteuse-coupe-integree 1.4.2.9]
source(Utils.getFilename("scripts/Modes/AutonomousHarvesterBuiltIn.lua", g_currentModDirectory)) -- (29/11) récolteuses à coupe intégrée et arracheuses : mode moissonneuse, départ sans barre, direction articulée
-- [FP-FIN Recolteuse-coupe-integree 1.4.2.9]
source(Utils.getFilename("scripts/Modes/AutonomousUnloaderAutoPick.lua", g_currentModDirectory)) -- (16/11) machine au travail sans benne : tracteurs et remorques choisis et envoyés au champ
source(Utils.getFilename("scripts/Modes/UnloaderPick.lua", g_currentModDirectory)) -- (02/12) bennes choisies à la main (clic droit sur le bouton Appel auto des bennes)
source(Utils.getFilename("scripts/Modes/HarvestUnloadCall.lua", g_currentModDirectory)) -- (18/12) vidage de la moissonneuse Automatique / Manuel
source(Utils.getFilename("scripts/Hud/HudHarvester.lua", g_currentModDirectory)) -- HUD Autonome moissonneuse / ensileuse : Champ, Barre, Champ suivant, Barre suivante
source(Utils.getFilename("scripts/Hud/HudSilo.lua", g_currentModDirectory)) -- (16/11) HUD du mode « Tassage » : lignes Silo et Attente
source(Utils.getFilename("scripts/Hud/HudLoader.lua", g_currentModDirectory)) -- (16/11) HUD du mode « Chargeur » : Prendre, Vider, Outil, Quantité
source(Utils.getFilename("scripts/Modes/SprayerRestReturn.lua", g_currentModDirectory)) -- épandeurs : reste rendu à la zone de plein ou vendu, jamais en big bags
source(Utils.getFilename("scripts/Modes/AutonomousSprayerDump.lua", g_currentModDirectory)) -- épandeurs : vider le reste (fin de champ, bouton parking)
source(Utils.getFilename("scripts/Manager/RefillSources.lua", g_currentModDirectory)) -- zones de plein filtrées selon le produit
source(Utils.getFilename("scripts/Manager/BaleLoaderManager.lua", g_currentModDirectory)) -- remorque à balles en Autonome : réglages, balles du champ
source(Utils.getFilename("scripts/Manager/BaleWrapperManager.lua", g_currentModDirectory)) -- enrubanneuse en Autonome : bras, film, recharge du film
source(Utils.getFilename("scripts/Modes/AutonomousBales.lua", g_currentModDirectory)) -- remorque à balles : dépôt, retour, fin de champ
source(Utils.getFilename("scripts/Manager/WindrowScan.lua", g_currentModDirectory)) -- (15/11) presse : recherche des andains au sol
source(Utils.getFilename("scripts/Manager/BalerControl.lua", g_currentModDirectory)) -- (15/11) presse : mise au travail, vitesse, arrêts (balle, enrubannage), ficelle
source(Utils.getFilename("scripts/Tasks/WindrowBaleTask.lua", g_currentModDirectory)) -- (15/11) presse : tâche qui presse les andains, sans Courseplay
source(Utils.getFilename("scripts/Modes/AutonomousWindrow.lua", g_currentModDirectory)) -- (15/11) presse en Autonome : arrivée, recherche, pressage, recharge, fin de champ
source(Utils.getFilename("scripts/Modes/AutonomousFuel.lua", g_currentModDirectory)) -- plein de carburant : Courseplay à sec, avant le champ suivant
source(Utils.getFilename("scripts/Modes/TrailerHitch.lua", g_currentModDirectory)) -- modes avec benne : remorque à atteler, reposée à sa place
source(Utils.getFilename("scripts/Modes/MassAutoModes.lua", g_currentModDirectory)) -- « Masse auto » dans les modes avec benne (après TrailerHitch.lua)
source(Utils.getFilename("scripts/Hud/HudLoadPoint.lua", g_currentModDirectory)) -- chargement : produits du point de chargement, remorque adaptée
source(Utils.getFilename("scripts/Modes/TrailerSwap.lua", g_currentModDirectory)) -- échange de bennes à la livraison
source(Utils.getFilename("scripts/Manager/DeliverJobs.lua", g_currentModDirectory)) -- Charger et livrer autonome : tâches, choix selon les niveaux, attente
source(Utils.getFilename("scripts/Modes/AutonomousParkUnload.lua", g_currentModDirectory)) -- bouton parking : benne pas vide, vidée d'abord
source(Utils.getFilename("scripts/Modes/AutonomousUnloaderReclaim.lua", g_currentModDirectory)) -- (17/11) benne qui rentre au garage reprise par la machine qui cherche une benne
source(Utils.getFilename("scripts/Modes/AutonomousFieldExit.lua", g_currentModDirectory)) -- mode Autonome : départ depuis un champ, sortie par l'entrée du champ d'abord (enveloppe les tâches de route)

source(Utils.getFilename("scripts/Sensors/VirtualSensors.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Sensors/CollSensor.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Sensors/CollSensorSplit.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Sensors/FruitSensor.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Sensors/FieldSensor.lua", g_currentModDirectory))

source(Utils.getFilename("scripts/Gui/RoutesManagerGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/NotificationsHistoryGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/ColorSettingsGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/EnterDriverNameGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/EnterGroupNameGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/EnterTargetNameGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/ScanConfirmationGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/AutonomousCoursesGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/SeederSettingsGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/SprayerSettingsGUI.lua", g_currentModDirectory)) -- fenêtre de l'épandeur, voir SprayerSettingsGUI.lua
source(Utils.getFilename("scripts/Gui/BaleLoaderSettingsGUI.lua", g_currentModDirectory)) -- fenêtre de la remorque à balles, voir BaleLoaderSettingsGUI.lua
source(Utils.getFilename("scripts/Gui/BalerSettingsGUI.lua", g_currentModDirectory)) -- (15/11) fenêtre de la presse, voir BalerSettingsGUI.lua
source(Utils.getFilename("scripts/Gui/TrailerSwapGUI.lua", g_currentModDirectory)) -- fenêtre « Échange de bennes », voir TrailerSwapGUI.lua
source(Utils.getFilename("scripts/Gui/DeliverJobsGUI.lua", g_currentModDirectory)) -- fenêtre « Charger et livrer » autonome
source(Utils.getFilename("scripts/Gui/DeliverTaskGUI.lua", g_currentModDirectory)) -- fenêtre « Charger et livrer » : une tâche, marqueur d'attente
source(Utils.getFilename("scripts/Gui/DeliverLevelGUI.lua", g_currentModDirectory)) -- fenêtre « Niveau souhaité » d'une tâche Charger et livrer
source(Utils.getFilename("scripts/Gui/HeaderTractorGUI.lua", g_currentModDirectory)) -- fenêtre « Transport de la barre », voir HeaderTractorGUI.lua
source(Utils.getFilename("scripts/Gui/UnloaderPickGUI.lua", g_currentModDirectory)) -- (02/12) fenêtre « Bennes de la machine », voir UnloaderPickGUI.lua
source(Utils.getFilename("scripts/Gui/SiloCompactGUI.lua", g_currentModDirectory)) -- (16/11) fenêtre « Tassage du silo », voir SiloCompactGUI.lua

source(Utils.getFilename("scripts/Gui/EnterDestinationFilterGUI.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/SettingsPage.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/SettingsPageSpeedMode.lua", g_currentModDirectory)) -- réglages affichés selon la limitation de vitesse choisie, voir SettingsPageSpeedMode.lua
source(Utils.getFilename("scripts/Manager/TireChangeManager.lua", g_currentModDirectory)) -- pneus changés automatiquement (usure d'AutoSwitch)
source(Utils.getFilename("scripts/Utils/RootHarvester.lua", g_currentModDirectory)) -- bennes des arracheuses : côté de la goulotte, sortie du champ, file du calcul
source(Utils.getFilename("scripts/Utils/RootHarvesterArm.lua", g_currentModDirectory)) -- arracheuses : bras de vidage à la hauteur de la benne qui arrive (après RootHarvester.lua)
source(Utils.getFilename("scripts/Utils/RootHarvesterArmShape.lua", g_currentModDirectory)) -- [FP place-bras-au-vidage] arracheuses : forme du dessous du bras, pour prévoir sa hauteur à un autre angle ; avant RootHarvesterArmOver.lua
source(Utils.getFilename("scripts/Utils/RootHarvesterArmOver.lua", g_currentModDirectory)) -- [FP bras-au-dela-butee] arracheuses : bras monté plus haut que sa butée du jeu pour une benne haute (après RootHarvesterArm.lua)
source(Utils.getFilename("scripts/Utils/RootHarvesterLane.lua", g_currentModDirectory)) -- arracheuses : place de la benne (bord de caisse sous le bout du bras), arrivée par sa voie (après RootHarvesterArm.lua)
source(Utils.getFilename("scripts/Utils/RootHarvesterLaneArrive.lua", g_currentModDirectory)) -- [FP benne-arrive-sur-sa-ligne] fin du trajet vers une arracheuse arrêtée : suivie sur la ligne de la place, bord de caisse corrigé en roulant
source(Utils.getFilename("scripts/Sensors/CornerSense.lua", g_currentModDirectory)) -- bennes : capteurs d'angles sur la benne (carrosserie mesurée, arrêt avant de toucher dans le champ) ; lus aussi par RootHarvesterLane.lua
source(Utils.getFilename("scripts/Sensors/ArmSense.lua", g_currentModDirectory)) -- bennes : écart entre le bout du bras de la machine et la caisse, machine et bras en mouvement (lecture)
source(Utils.getFilename("scripts/Sensors/ScanSense.lua", g_currentModDirectory)) -- bennes : scan de 20 m autour de l'ensemble avant un recul, à la demande (lecture)
source(Utils.getFilename("scripts/Sensors/CornerSenseView.lua", g_currentModDirectory)) -- bennes : dessin des capteurs du tracteur et de la remorque (case Capteurs FarmPilot)
source(Utils.getFilename("scripts/Modules/PathFinderModuleTrackMap.lua", g_currentModDirectory)) -- [FP benne-carte-passages] carte des passages des machines, trajet des bennes sans grille (apres RootHarvester.lua)
source(Utils.getFilename("scripts/Modules/FieldParkModuleTrackMap.lua", g_currentModDirectory)) -- [FP benne-stationnement-carte] stationnement au champ par la carte des passages (apres PathFinderModuleTrackMap.lua et FieldParkModule*.lua)
source(Utils.getFilename("scripts/Tasks/CatchCombinePipeTaskApproach.lua", g_currentModDirectory)) -- [FP benne-approche-machine] situation, demi-tour sur la carte du champ, trajet sans cascade (apres FieldParkModuleTrackMap.lua et Sensors/ClearSense.lua)
source(Utils.getFilename("scripts/Tasks/WaitForCallTaskMakeRoom.lua", g_currentModDirectory)) -- [FP benne-libere-manoeuvre] après FieldParkModule.lua, WaitForCallTaskPassSignal.lua et CatchCombinePipeTaskApproach.lua
source(Utils.getFilename("scripts/Modules/StrictCropModule.lua", g_currentModDirectory)) -- [FP benne-strict-zero-culture] bennes des arracheuses en Strict : aucun mouvement sur la culture debout (après WaitForCallTaskMakeRoom.lua)
source(Utils.getFilename("scripts/Tasks/WaitForCallTaskNextPass.lua", g_currentModDirectory)) -- [FP benne-cote-recolte] benne garée là où l'arracheuse doit repasser : elle repasse du côté récolté (après StrictCropModule.lua)
source(Utils.getFilename("scripts/Modules/PathFinderModuleTrackDrive.lua", g_currentModDirectory)) -- [FP benne-virage-sur-la-carte] trajet vers la goulotte sur le sol récolté avec la vraie largeur du tracteur et de la remorque (après StrictCropModule.lua)
source(Utils.getFilename("scripts/Modules/PathFinderModuleTrackExit.lua", g_currentModDirectory)) -- [FP benne-sortie-au-plus-proche] sortie du champ : trajet vers la route la plus proche
source(Utils.getFilename("scripts/Utils/TrailerCoverField.lua", g_currentModDirectory)) -- bâche des remorques : ouverte à l'entrée du champ, fermée à la sortie (15/11 : tous les modes)
source(Utils.getFilename("scripts/Modes/AutonomousYardZone.lua", g_currentModDirectory)) -- mode Autonome : un seul tracteur à la fois dans la zone d'une place d'outils
source(Utils.getFilename("scripts/Modes/SiloCompactor.lua", g_currentModDirectory)) -- silo couloir : bennes réparties sur la largeur, tracteur tasseur, silo fermé respecté
source(Utils.getFilename("scripts/Modes/SiloCompactorTask.lua", g_currentModDirectory)) -- (16/11) tasseur : fenêtre « Tassage », lame et rouleau, silo à fond ou traversant
source(Utils.getFilename("scripts/Modes/SiloCompactMode.lua", g_currentModDirectory)) -- (16/11) mode « Tassage » : outils avant/arrière attelés, tassage autonome, retour des outils et garage
source(Utils.getFilename("scripts/Modes/LoaderJob.lua", g_currentModDirectory)) -- (16/11) mode « Chargeur » : sources (silos, tas), points de vidage, réglages
source(Utils.getFilename("scripts/Tasks/LoaderTask.lua", g_currentModDirectory)) -- (16/11) mode « Chargeur » : prendre et vider (fils de UnloadBGATask)
source(Utils.getFilename("scripts/Modes/LoaderMode.lua", g_currentModDirectory)) -- (16/11) mode « Chargeur » : godet à atteler, trajets par la route, fin et garage
source(Utils.getFilename("scripts/Manager/DeliverSilo.lua", g_currentModDirectory)) -- (30/11) Chargement et livraison : vider un silo couloir (point de chargement, file, chargeur)
source(Utils.getFilename("scripts/Manager/GraphManagerGrid.lua", g_currentModDirectory)) -- points du réseau par cases de 100 m : point le plus proche sans parcourir tout le réseau
source(Utils.getFilename("scripts/Utils/FarmPilotPerf.lua", g_currentModDirectory)) -- commande console fpPerf : temps pris par FarmPilot dans log.txt
source(Utils.getFilename("scripts/Modes/AutonomousResumeReturn.lua", g_currentModDirectory)) -- mode Autonome : le retour au garage reprend après le chargement de la partie et après la relance d'AutoDrive
source(Utils.getFilename("scripts/Modes/AutonomousResumeStage.lua", g_currentModDirectory)) -- mode Autonome : au chargement de la partie, chaque véhicule reprend exactement son étape (balles, plein, reste, changement d'outil)
source(Utils.getFilename("scripts/Modes/AutonomousResumeHeader.lua", g_currentModDirectory)) -- mode Autonome : au chargement de la partie, la moissonneuse équipée seule, le tracteur de sa remorque porte-barre et les bennes de moissonneuse reprennent exactement leur étape
source(Utils.getFilename("scripts/Tasks/ExitFieldTaskEntrance.lua", g_currentModDirectory)) -- [FP benne-sortie-par-entree] benne sous son seuil : elle reste au champ ; sortie en ligne droite par l'entrée, sans obstacle (après AutonomousResumeHeader.lua)
source(Utils.getFilename("scripts/Tasks/ExitFieldTaskNearest.lua", g_currentModDirectory)) -- [FP benne-sortie-au-plus-proche] entrée sans trajet : le point de sortie le plus proche
source(Utils.getFilename("scripts/Tasks/ExitFieldTaskBack.lua", g_currentModDirectory)) -- [FP benne-sortie-recul] pas la place de tourner : recul court, puis la sortie
source(Utils.getFilename("scripts/Tasks/ExitFieldTaskAside.lua", g_currentModDirectory)) -- [FP benne-sortie-ecart] obstacle devant en sortant du champ : elle passe à côté sans s'arrêter
source(Utils.getFilename("scripts/Tasks/UnloaderStateTexts.lua", g_currentModDirectory)) -- [FP benne-textes] la fenêtre dit ce que la benne attend
source(Utils.getFilename("scripts/Modes/CombineUnloaderJobDoneGuard.lua", g_currentModDirectory)) -- benne en fin de chantier : la fin de chantier n'est plus oubliée en route (vider puis parking, jamais d'attente d'appel)
source(Utils.getFilename("scripts/Modes/AutonomousResumeButton.lua", g_currentModDirectory)) -- bouton Marche/Arrêt : le départ suivant reprend là où c'était ; clic droit : reprendre au début
source(Utils.getFilename("scripts/Gui/DebugSettingsPage.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/Settings.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Gui/RoadTypesGUI.lua", g_currentModDirectory)) -- fenêtre « types de véhicules » des routes, voir RoadTypesGUI.lua
source(Utils.getFilename("scripts/Gui/FieldPlanGUI.lua", g_currentModDirectory)) -- (17/11) fenêtre « Plan du champ » (roue dentée du mode Autonome), voir FieldPlanGUI.lua
source(Utils.getFilename("scripts/Gui/DialogTint.lua", g_currentModDirectory)) -- (22/11) fonds des fenêtres FarmPilot en uni, teinte du HUD

source(Utils.getFilename("scripts/Tasks/Turns/AbstractTurn.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Tasks/Turns/ReverseOffsetTurn.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Tasks/Turns/OffsetTurn.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Tasks/Turns/ForwardOffsetTurn.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Tasks/Turns/YTurn.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Tasks/Turns/SquareTurn.lua", g_currentModDirectory))

-- fonctions de l'ancien AutoDrive Addon
source(Utils.getFilename("scripts/Addon/AutoDriveAddon.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/LightsOff.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/LightsAuto.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/TurnLights.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/TurnLightsOtherMods.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/TurnLightsBends.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/TurnLightsJunctions.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/EngineStop.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/Weighing.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/SiloEmpty.lua", g_currentModDirectory))
source(Utils.getFilename("scripts/Addon/RearTool.lua", g_currentModDirectory))
