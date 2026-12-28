-- [morceau] Plan : chargement du plan de champ et des derniers fichiers. Suite de register.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.

-- générateur de champ (scripts/FieldPlan, voir l'en-tête de chaque fichier) : calcul du plan, profil d'outil, plans mémorisés, aperçu au sol
-- catalogue de manœuvres (FieldPlanManeuver*) chargé avant le générateur ; chaque fichier n'est chargé que s'il existe
local fieldPlanFiles = {"FieldPlanGeometry", "FieldPlanHeadlands", "FieldPlanTreeShift", "FieldPlanRows", "FieldPlanOrder", "FieldPlanCoverage", "FieldPlanGrass"}
local fieldPlanManeuverFiles = {"FieldPlanManeuverShapes", "FieldPlanManeuverKinematics", "FieldPlanManeuverCheck", "FieldPlanManeuverCatalog"}
for _, name in ipairs(fieldPlanManeuverFiles) do
    fieldPlanFiles[#fieldPlanFiles + 1] = name
end
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanHarvest" -- (17/11) récolte : côté de la goulotte dans le plan
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanChopperCorner" -- (18/11) ensileuse : coins de fourrière à elle
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanAutoCorner" -- (18/11) coins « auto » : coin récolté en avançant, arrondi au plus serré qui passe
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanUnloadSide" -- (18/11) ensileuse : côté de la benne prévu, premier tour
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanDirection" -- (18/11) sens des tours : Auto d'après l'arrivée, horaire, anti-horaire
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanSlit" -- (18/11) contour : petit trou relié au bord (poteau) et fentes de largeur nulle retirés
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanVines" -- (01/12) vigne : lignes du plan = couloirs entre les rangs
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanArms" -- [FP plan-bras] pulvérisateur à rampe : demi-largeur permise des bras le long du plan (obstacles, bord, îlots)
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanNarrow" -- [FP plan-etroit] pulvérisateur à rampe : passes en plus bras repliés dans les zones trop étroites pour la rampe
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanCourse" -- [FP plan-parcours-arracheuse] arracheuse : plan parcours seul, manœuvres calculées sur place
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanGround" -- (18/11) contour du champ = sol de champ continu (champs labourés d'un seul tenant), le même pour plan, bordure et chemin
for _, name in ipairs({"FieldPlanGenerator", "FieldPlanRemainder", "FieldPlanToolProfile", "FieldPlanStore", "FieldPlanPreview", "FieldPlanBorder", "FieldPlanTeamPreview", "FieldPlanWindow", "FieldPlanWindowAhead", "FieldPlanWindowDraw", "FieldPlanShown"}) do -- (17/11) fenêtre « Plan du champ » : FieldPlanWindow, FieldPlanWindowDraw ; (18/11) préparée à l'avance : FieldPlanWindowAhead ; bordure permise : FieldPlanBorder ; plan dessiné = plan conduit : FieldPlanShown
    fieldPlanFiles[#fieldPlanFiles + 1] = name
end
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanStale" -- (18/11) reprise : plan rangé d'un autre champ ou d'un autre contour jeté, nouveau plan du bon champ
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanRouteDraw" -- (17/11) plan du champ dessiné au sol comme les routes (aperçu fpPlan, fenêtre du plan), voir FieldPlanRouteDraw.lua
fieldPlanFiles[#fieldPlanFiles + 1] = "FieldPlanRouteView" -- (18/11) plan au sol : véhicule du joueur seulement, 30 m / 10 m ou plan entier, bouton du HUD, fpSol, voir FieldPlanRouteView.lua
fieldPlanFiles[#fieldPlanFiles + 1] = "DrivePathDraw" -- (24/11) trajet d'itinéraire (routes, chercheur de chemin) au sol, même interrupteur que le plan au sol, voir DrivePathDraw.lua
for _, name in ipairs(fieldPlanFiles) do
    local file = Utils.getFilename("scripts/FieldPlan/" .. name .. ".lua", g_currentModDirectory)
    if fileExists(file) then source(file) end
end
-- (17/11) tâche de conduite du plan au champ (suivi, outil, obstacles, approche, blocages, liens avec le jeu, vitesse, entrée depuis la route d'accès, dépli au départ, raison de chaque arrêt, trajet dessiné : FieldWorkTaskDraw), avant le mode qui la lance
for _, name in ipairs({"FieldWorkTaskFollow", "FieldWorkTask", "FieldWorkTaskObstacle", "FieldWorkTaskAngles", "FieldWorkTaskApproach", "FieldWorkTaskStuck", "FieldWorkTaskFuel", "FieldWorkTaskTool", "FieldWorkTaskGame", "FieldWorkTaskSpeed", "FieldWorkTaskEntry", "FieldWorkTaskManeuver", "FieldWorkTaskArms", "FieldWorkTaskUnfold", "FieldWorkTaskArmsField", "FieldWorkTaskWait", "FieldWorkTaskMakeWay", "FieldWorkTaskDraw"}) do
    local file = Utils.getFilename("scripts/Tasks/" .. name .. ".lua", g_currentModDirectory)
    if fileExists(file) then source(file) end
end
-- (28/11) moissonneuse barre montée : chemin vers le départ du plan avec l'emprise de la barre (après les fichiers FieldWorkTask)
source(Utils.getFilename("scripts/Modes/AutonomousHeaderPlanJoin.lua", g_currentModDirectory))
-- (17/11) mode Autonome, travail du sol avec notre plan (après FieldPlan et AutonomousResumeStage.lua) : arrivée, source du parcours, équipe, reprise
for _, name in ipairs({"AutonomousFieldWork", "AutonomousFieldWorkSource", "AutonomousFieldWorkTeam", "AutonomousFieldWorkShare", "AutonomousFieldWorkTraffic", "AutonomousFieldWorkNet", "AutonomousFieldWorkResume", "AutonomousFieldWorkHeadFirst", "AutonomousFieldWorkStartPoint", "AutonomousFieldWorkStraw", "AutonomousFieldWorkTank", "AutonomousFieldWorkManure", "AutonomousFieldWorkGrass"}) do
    local file = Utils.getFilename("scripts/Modes/" .. name .. ".lua", g_currentModDirectory)
    if fileExists(file) then source(file) end
end
-- (17/11) récolte avec notre plan (moissonneuse, récolteuses ; jamais l'ensileuse) : trémie et goulotte, mode Autonome, signaux lus par les bennes
for _, path in ipairs({"Tasks/FieldWorkTaskHarvest", "Tasks/FieldWorkTaskPocketSense", "Tasks/FieldWorkTaskPocket", "Tasks/FieldWorkTaskPipeClear", "Tasks/FieldWorkTaskFullStop", "Tasks/FieldWorkTaskGoodSide", "Tasks/FieldWorkTaskInnerLast", "Tasks/FieldWorkTaskPocketDraw", "Tasks/FieldWorkTaskPipe", "Tasks/FieldWorkTaskRadar", "Tasks/FieldWorkTaskTurnSense", "Sensors/MachineSense", "Sensors/FieldSense", "Sensors/VehicleSense", "Tasks/FieldWorkTaskStartClear", "Tasks/FieldWorkTaskStartScript", "Tasks/FieldWorkTaskAngleSignal", "Tasks/FieldWorkTaskRootGuard", "Tasks/FieldWorkTaskPipeFold", "Tasks/FieldWorkTaskFieldAvoid", "Modes/AutonomousFieldWorkHarvest", "Tasks/FieldWorkTaskSaveWait", "Modes/CombineUnloaderModeFpPlan", "Modes/CombineUnloaderModeVine"}) do -- (18/11) poche de vidage : FieldWorkTaskPocketSense (capteurs), FieldWorkTaskPocket (poche, recul de côté)
    local file = Utils.getFilename("scripts/" .. path .. ".lua", g_currentModDirectory)
    if fileExists(file) then source(file) end
end
source(Utils.getFilename("scripts/Tasks/EmptyHarvesterTaskManoeuvre.lua", g_currentModDirectory)) -- [FP benne-attend-manoeuvre] après CombineUnloaderModeFpPlan.lua
source(Utils.getFilename("scripts/Tasks/EmptyHarvesterTaskClearing.lua", g_currentModDirectory)) -- [FP benne-attend-degagement] après EmptyHarvesterTaskManoeuvre.lua
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskEmptyEnd.lua", g_currentModDirectory)) -- [FP fin-de-champ-tremie-vide] plan fini : la machine garde la main jusqu'à trémie vide
for _, path in ipairs({"Tasks/FieldWorkTaskChopper", "Modes/AutonomousFieldWorkChopper", "Modes/CombineUnloaderModeChopperFpPlan", "Modes/CombineUnloaderModeChopperRelay", "Modes/AutonomousFieldWorkBaler", "Tasks/FieldWorkTaskRearSensor", "Tasks/FieldWorkTaskWayClear"}) do local file = Utils.getFilename("scripts/" .. path .. ".lua", g_currentModDirectory) if fileExists(file) then source(file) end end -- (17/11) ensileuse avec bec et notre plan : arrêt sans benne, mode Autonome, signaux et parcours lus par les bennes ; (18/11) benne derrière au premier tour, relève : CombineUnloaderModeChopperRelay
source(Utils.getFilename("scripts/Modes/AutonomousForageWagon.lua", g_currentModDirectory)) -- (02/12) autochargeuse : andains comme la presse, vidage au silo, voir AutonomousForageWagon.lua
source(Utils.getFilename("scripts/Utils/RootHarvesterArmText.lua", g_currentModDirectory)) -- [FP benne-texte-bras-bas] benne arrêtée devant un bras trop bas : la fenêtre dit de combien
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskAskMove.lua", g_currentModDirectory)) -- [FP benne-pousse-toi] machine arrêtée derrière une benne qui attend : elle lui demande de se pousser côté récolté
source(Utils.getFilename("scripts/Utils/MachineTexts.lua", g_currentModDirectory)) -- (25/12) textes : type réel de la machine (arracheuse, ensileuse...), après les tâches et les modes
source(Utils.getFilename("scripts/Utils/HarvestMeetTexts.lua", g_currentModDirectory)) -- [FP benne-vide-bon-sens] arracheuse et benne : où elle vide, à quelle distance est l'autre ; après MachineTexts.lua
source(Utils.getFilename("scripts/Utils/MotorDriveGuard.lua", g_currentModDirectory)) -- [FP moteur-eteint] jamais de conduite moteur éteint ; après StrictCropModule.lua (registerModes.lua)
if fileExists(Utils.getFilename("scripts/TestLogs/Reload.lua", g_currentModDirectory)) then -- commande fpReload : version de test seulement
    source(Utils.getFilename("scripts/TestLogs/Reload.lua", g_currentModDirectory))
end
