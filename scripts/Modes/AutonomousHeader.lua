-- ============================================================================================================
-- FarmPilot : AutonomousHeader.lua
-- Mode Autonome : moissonneuse équipée seule (ébauche 11/11). Un tracteur amène la remorque porte-barre au bord du
-- champ, la moissonneuse y prend sa barre de coupe et part récolter ; champ fini, les étapes inverses.
--
-- Règle (11/11) :
-- - Départ en Autonome d'une moissonneuse sans barre : la barre de la ferme qui s'attelle à elle, posée sur une
--   remorque porte-barre, la plus proche. Barre posée par terre (sans remorque) : la moissonneuse va l'atteler
--   directement, comme un outil avant (FetchFrontToolTask.lua).
-- - Le tracteur (au départ comme à la fin) : celui déjà attelé à la remorque, sinon le véhicule choisi par la roue
--   dentée de la ligne « Outil » de la moissonneuse (Gui/HeaderTractorGUI.lua), sinon le tracteur libre le plus
--   proche. Règle complète (masses, véhicule choisi, automoteurs) : AutonomousHeaderTractor.lua.
-- - Il va chercher la remorque si besoin (attelage arrière habituel), la conduit à la 1re destination de la
--   moissonneuse (son champ) et attend là ; arrêt avant le bout ou demi-tour si le côté du cadre de la barre est
--   encombré (AutonomousHeaderSpot.lua).
-- - (12/11) La moissonneuse part derrière la remorque et s'arrête avant le chemin du champ, où elle attend que la
--   remorque soit en place (AutonomousHeaderFollow.lua) ; elle y va alors par le réseau, attelle la barre en marche
--   avant, recule, puis départ normal du mode Autonome (parcours Courseplay de la largeur de la barre). Pas de
--   chemin jusqu'à la barre : le tracteur déplace la remorque (AutonomousHeaderFollow.lua, AutonomousHeaderSpot.lua).
--   (12/11) Bout de la route encombré côté barre : le tracteur dépasse l'entrée du champ et recule la remorque dedans,
--   en biais ; la moissonneuse arrive par le chemin et suit une courbe jusqu'au cadre (AutonomousHeaderBackIn.lua).
--   (12/11) Barre à plus de FETCH_DIRECT m et pas de route de l'attelage avant jusqu'à elle (remorque arrêtée sur
--   sa route, barre posée loin d'une route) : elle va d'abord par le réseau au point le plus proche de la barre et
--   lâche la route à DROP_HANDOVER m d'elle (ou arrêtée derrière la remorque), puis l'attelage habituel.
-- - Barre prise : le tracteur range la remorque vide à sa place, puis se gare (il est libre pendant la récolte).
--   Remorque sans place : il rentre à sa place avec elle.
-- - Champ fini (fin de travail habituelle : AutonomousMode.parkWithToolDrop) : la moissonneuse s'arrête et appelle
--   un tracteur (même choix) ; il va chercher la remorque, entre dans le champ et s'arrête à PLACE_DIST m
--   de la moissonneuse, la barre tournée vers elle (HeaderDropTask.lua : ADHeaderPlaceTask), et attend ; la
--   moissonneuse ne bouge pas tant que la remorque n'est pas à côté d'elle, jamais de route avec la barre pour
--   aller la poser (14/11, AutonomousHeaderCollect.lua). La moissonneuse se place au-dessus de la remorque, la
--   barre à sa position de transport (HeaderDropTask.lua), la dételle, la remorque la bloque (jeu) ; la
--   moissonneuse recule et va à sa place ; le tracteur pose la remorque à sa place puis se gare (fin de travail
--   habituelle).
-- - Place de la barre sur la remorque (lockPose) : AutonomousHeaderMount.lua.
-- - (15/11) Barre décrochée par le jeu pendant le trajet mais toujours posée sur le plateau : elle compte comme sur
--   la remorque et le jeu la bloque de nouveau (restsOn, holds).
-- - Barre sans remorque (coupe à maïs...) : la moissonneuse la repose elle-même, à sa place ou là où elle l'a prise,
--   avant toute remorque (AutonomousHeaderGround.lua). (15/11) Une barre prise sur une remorque y retourne toujours.
-- - (15/11) Champ fini sans remorque porte-barre vide ou sans tracteur libre : la moissonneuse reste où elle est
--   (moteur coupé comme une attente normale), message au joueur, nouvel essai toutes les minutes ; jamais la fin
--   d'origine par la route avec la barre (startFieldEndWait).
-- - (15/11) Rien ne roule dans une culture : l'attelage d'une barre posée sur sa remorque, la remorque amenée près de
--   la moissonneuse et la pose n'utilisent jamais le secours de la recherche de chemin qui traverse la culture
--   (pf.noFallback : startFetchAttach ici, Tasks/HeaderDropTask.lua).
-- - (15/11) « Barre suivante » : changée au champ suivant même quand la moissonneuse garde son travail de la barre
--   prise (phase « harvest »), qui est alors terminé.
-- - (15/11) Fin de champ : la moissonneuse se fait d'abord vider (trémie sous ADHarvestManager.COMBINE_LAST_LOAD_MIN
--   l), sur place, puis seulement la repose de la barre (startTankWait ; côté bennes : waitsForEmptyTank).
-- - (15/11) Départ au champ suivant avec une barre prise sur une remorque qui ne passe pas sur la route (ni entrée
--   directe, ni route assez large : AutonomousHeaderEntry.lua, headerTravelOk) : reposée sur sa remorque et ré-amenée
--   par le tracteur (flux du changement de barre).
-- - (16/11) Champ suivant : la remorque porte-barre change de champ avec la moissonneuse, toujours (barre reposée
--   dessus au champ fini, tracteur rappelé même garé, puis amenée) ; travail de la barre resté d'avant (amenée
--   annulée, tracteur garé) réglé au départ, plus jamais pris pour « barre prise, attend que le tracteur ait dégagé »
--   (AutonomousHeaderNextField.lua).
-- - (17/11) Une moissonneuse ne quitte jamais un champ avec la coupe montée, dans aucun cas : départ d'un champ qui
--   n'est pas sa destination = coupe reposée sur sa remorque sur place, puis amenée ; garde-fou sur les routes et
--   sorties de champ (AutonomousHeaderLeave.lua).
-- - La barre est choisie seule (pas de ligne en plus dans le HUD). Le travail en cours n'est pas sauvegardé : partie
--   rechargée pendant la récolte = remorque retrouvée à la fin du champ (celle du départ si elle est vide, sinon la
--   remorque porte-barre vide la plus proche qui a une place pour cette barre).
--
-- Branché par : enveloppes posées au chargement de ce fichier sur AutonomousMode:start, :handleFinishedTask,
-- :monitorTasks, :reset, :startFetchAttach, AutonomousMode.parkWithToolDrop et ADAutonomousManager.hasWorkTool.
-- Tâches : Tasks/HeaderDropTask.lua (ADHeaderWaitTask, ADHeaderPlaceTask, ADHeaderDropTask, ADHeaderTurnTask).
-- Le reste, un fichier par sujet dans Modes/ : place de la barre sur la remorque AutonomousHeaderMount.lua ;
-- tracteur de la remorque et roue dentée AutonomousHeaderTractor.lua ; arrêt de la remorque au départ
-- AutonomousHeaderSpot.lua ; la moissonneuse suit la remorque AutonomousHeaderFollow.lua ; remorque reculée dans
-- l'entrée du champ AutonomousHeaderBackIn.lua (tâche Tasks/HeaderBackInTask.lua) ; fin de champ, la remorque
-- vient à la moissonneuse AutonomousHeaderCollect.lua ; barre choisie ou selon
-- la culture AutonomousHeaderChoice.lua ; barre sans remorque AutonomousHeaderGround.lua. Choix gardé : Modules/StateModuleHeader.lua. Chargé par register.lua après
-- SprayerManager.lua.
-- ============================================================================================================

ADHeaderFlow = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.WAIT_TIMEOUT = 1800000   -- ms (30 min) d'attente de l'autre machine au plus, puis arrêt
ADHeaderFlow.DROP_HANDOVER = 45       -- m entre la moissonneuse et le cadre de la barre à atteler : la route est lâchée
ADHeaderFlow.DROP_STUCK_TIME = 8000   -- ms arrêtée près de la barre sur la route (le tracteur gêne) : route lâchée
ADHeaderFlow.DROP_STUCK_RANGE = 70    -- m
ADHeaderFlow.BACK_MARGIN = 4          -- m de recul après la pose, en plus de la profondeur de la barre
ADHeaderFlow.FETCH_DIRECT = 60        -- m : barre plus près que ça de la moissonneuse : pas de route avant l'attelage

-- ------------------------------------------------------------------------------------------------------------
-- Petits outils
-- ------------------------------------------------------------------------------------------------------------
local function nameOf(vehicle)
    if vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil then
        return tostring(vehicle.ad.stateModule:getName())
    end
    return "?"
end

local function label(object)
    if object == nil then
        return "?"
    end
    return ADAutonomousManager.toolLabel(object)
end

function ADHeaderFlow.vehicleName(v)
    if v ~= nil and v.ad ~= nil and v.ad.stateModule ~= nil then
        return tostring(v.ad.stateModule:getName())
    end
    return label(v)
end

function ADHeaderFlow.log(fmt, ...)
    ADAutonomousManager.log("[Barre] " .. fmt, ...)
end
local log = ADHeaderFlow.log

local function farmOf(object)
    if object ~= nil and object.getOwnerFarmId ~= nil then
        local ok, id = FarmPilotCall(object.getOwnerFarmId, object)
        if ok then
            return id
        end
    end
    return nil
end

local function vehicles()
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    return system ~= nil and system.vehicles or {}
end

local function isGone(o)
    return o == nil or o.isDeleted or o.isDeleting
end

local function attacherOf(o)
    if o ~= nil and o.getAttacherVehicle ~= nil then
        return o:getAttacherVehicle()
    end
    return nil
end

local function rootOf(o)
    if o ~= nil and o.getRootVehicle ~= nil then
        return o:getRootVehicle() or o
    end
    return o
end

local function distance(a, b)
    local ax, _, az = getWorldTranslation(a.components[1].node)
    local bx, _, bz = getWorldTranslation(b.components[1].node)
    return MathUtil.vector2Length(ax - bx, az - bz)
end

local function stopHere(mode, key, ...)
    if key ~= nil then
        AutonomousMode.message(mode.vehicle, ADMessagesManager.messageTypes.ERROR, 15000, key, ...)
    end
    mode.headerStage = nil
    mode.headerTask = nil
    mode.driveToDestinationTask = nil
    mode.vehicle.ad.taskModule:addTask(StopAndDisableADTask:new(mode.vehicle, ADTaskModule.DONT_PROPAGATE))
end

-- ------------------------------------------------------------------------------------------------------------
-- Moissonneuse, barre, remorque porte-barre, tracteur
-- ------------------------------------------------------------------------------------------------------------
-- (24/11, 1.2.7.6 champ fini : Big X 1180 « aucune remorque porte-barre vide ») une ensileuse (récolteuse sans
-- trémie) n'a pas de remorque porte-barre : pas dans la gestion des barres, sauf si son bec a une place de parking
-- attribuée (il y est alors reposé)
function ADHeaderFlow.isCombine(v)
    if v == nil or v.spec_combine == nil or v.spec_attacherJoints == nil or v.ad == nil then
        return false
    end
    if v.spec_combine.isBufferCombine == true then
        return ADHeaderFlow.headerHasParking(ADHeaderFlow.attachedHeader(v))
    end
    return true
end

-- (24/11) la barre (le bec) a une place de parking attribuée
function ADHeaderFlow.headerHasParking(header)
    local park = header ~= nil and header.advd ~= nil and header.advd.parkDestination or -1
    return type(park) == "number" and park >= 1 and ADGraphManager ~= nil and ADGraphManager:getMapMarkerById(park) ~= nil
end

function ADHeaderFlow.isHeader(o)
    return o ~= nil and o.spec_cutter ~= nil and o.spec_attachable ~= nil
end

-- la barre attelée à la moissonneuse, ou nil
function ADHeaderFlow.attachedHeader(combine)
    if combine == nil or combine.getAttachedImplements == nil then
        return nil
    end
    local ok, implements = FarmPilotCall(combine.getAttachedImplements, combine)
    if not ok or type(implements) ~= "table" then
        return nil
    end
    for _, impl in ipairs(implements) do
        if ADHeaderFlow.isHeader(impl.object) then
            return impl.object
        end
    end
    return nil
end

function ADHeaderFlow.isHeaderTrailer(v)
    local s = v ~= nil and v.spec_dynamicMountAttacher or nil
    if s == nil or v.spec_attachable == nil then
        return false
    end
    if s.lockPositions ~= nil and #s.lockPositions > 0 then
        return true
    end
    if g_storeManager ~= nil and g_storeManager.getItemByXMLFilename ~= nil and v.configFileName ~= nil then
        local ok, item = FarmPilotCall(g_storeManager.getItemByXMLFilename, g_storeManager, v.configFileName)
        if ok and item ~= nil and type(item.categoryName) == "string" then
            return string.upper(item.categoryName) == "CUTTERTRAILERS"
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- (15/11) Barre décrochée de sa remorque, toujours posée dessus
-- ------------------------------------------------------------------------------------------------------------
-- (15/11, champ 58) le verrou du jeu a lâché la barre pendant le trajet (elle n'était plus dans les objets bloqués
-- ni en attente de l'être) mais elle était toujours posée sur la remorque. Elle passait pour une barre « par terre » :
-- côté du cadre deviné (lockPose, cas 4), mauvais côté contrôlé à l'arrivée, moissonneuse envoyée du mauvais côté,
-- repose prévue par terre en fin de champ. Maintenant : une barre posée sur le plateau compte comme sur la remorque
-- (restsOn) et elle est rendue au jeu pour qu'il la bloque de nouveau (même chemin que le déclencheur du plateau :
-- en attente, bloquée dès qu'elle ne bouge plus).
ADHeaderFlow.REST_SIDE = 2.0          -- m de chaque côté de l'axe du plateau (barre posée en travers comprise)
ADHeaderFlow.REST_END = 1.0           -- m au-delà de la demi-longueur de la remorque
ADHeaderFlow.REST_BELOW = 0.5         -- m sous le plateau au plus (barre tombée à côté : plus bas)
ADHeaderFlow.REST_ABOVE = 3.0         -- m au-dessus du plateau au plus
ADHeaderFlow.relocked = setmetatable({}, { __mode = "k" }) -- barre déjà rendue au jeu (journal une fois)

-- la partie de la remorque qui porte la barre (même repère qu'AutonomousHeaderMount.lua : rememberMount)
function ADHeaderFlow.bedNode(trailer)
    local s = trailer ~= nil and trailer.spec_dynamicMountAttacher or nil
    local trigger = s ~= nil and s.dynamicMountAttacherTrigger or nil
    if trigger ~= nil and trigger.rootNode ~= nil then
        return trigger.rootNode
    end
    return trailer ~= nil and trailer.components ~= nil and trailer.components[1] ~= nil and trailer.components[1].node or nil
end

-- la barre est posée sur le plateau de la remorque (pas attelée), bloquée ou non
function ADHeaderFlow.restsOn(trailer, header)
    if trailer == nil or header == nil or trailer == header or isGone(header) or attacherOf(header) ~= nil then
        return false
    end
    if header.components == nil or header.components[1] == nil or header.components[1].node == nil then
        return false
    end
    local bed = ADHeaderFlow.bedNode(trailer)
    if bed == nil then
        return false
    end
    local wx, wy, wz = getWorldTranslation(header.components[1].node)
    local x, y, z = worldToLocal(bed, wx, wy, wz)
    if x == nil then
        return false
    end
    local length = trailer.size ~= nil and trailer.size.length or 10
    return math.abs(x) <= ADHeaderFlow.REST_SIDE and math.abs(z) <= length / 2 + ADHeaderFlow.REST_END
        and y >= -ADHeaderFlow.REST_BELOW and y <= ADHeaderFlow.REST_ABOVE
end

-- barre posée sur le plateau mais plus bloquée : rendue au jeu, qui la bloque dès qu'elle ne bouge plus
-- (DynamicMountAttacher:onUpdateTick, objets en attente)
local function relock(trailer, header)
    local s = trailer.spec_dynamicMountAttacher
    if not trailer.isServer or s.pendingDynamicMountObjects == nil then
        return
    end
    s.pendingDynamicMountObjects[header] = 1
    if trailer.raiseActive ~= nil then
        trailer:raiseActive()
    end
    if ADHeaderFlow.relocked[header] ~= trailer then
        ADHeaderFlow.relocked[header] = trailer
        log("« %s » n'était plus bloquée sur « %s » mais toujours posée dessus : rendue au jeu pour être bloquée de nouveau", label(header), label(trailer))
    end
end

local function holds(trailer, object)
    local s = trailer.spec_dynamicMountAttacher
    if (s.dynamicMountedObjects ~= nil and s.dynamicMountedObjects[object] ~= nil)
        or (s.pendingDynamicMountObjects ~= nil and s.pendingDynamicMountObjects[object] ~= nil) then
        return true
    end
    -- (15/11) décrochée mais toujours posée dessus
    if ADHeaderFlow.isHeader(object) and ADHeaderFlow.restsOn(trailer, object) then
        relock(trailer, object)
        return true
    end
    return false
end
ADHeaderFlow.holds = holds

-- la barre est bloquée sur la remorque (le jeu l'a verrouillée à sa place)
function ADHeaderFlow.isMounted(trailer, header)
    local s = trailer ~= nil and trailer.spec_dynamicMountAttacher or nil
    return s ~= nil and s.dynamicMountedObjects ~= nil and s.dynamicMountedObjects[header] ~= nil
end

-- la remorque porte-barre sur laquelle la barre est posée, ou nil
function ADHeaderFlow.trailerOf(header)
    if header == nil then
        return nil
    end
    for _, v in pairs(vehicles()) do
        if v ~= header and ADHeaderFlow.isHeaderTrailer(v) and holds(v, header) then
            return v
        end
    end
    return nil
end

function ADHeaderFlow.isEmptyTrailer(trailer)
    local s = trailer.spec_dynamicMountAttacher
    if next(s.dynamicMountedObjects or {}) ~= nil or next(s.pendingDynamicMountObjects or {}) ~= nil then
        return false
    end
    -- (15/11) une barre décrochée, toujours posée dessus
    for _, v in pairs(vehicles()) do
        if v ~= trailer and ADHeaderFlow.isHeader(v) and ADHeaderFlow.restsOn(trailer, v) then
            return false
        end
    end
    return true
end

-- barre de la ferme, dételée, qui s'attelle à l'avant de la moissonneuse : { header, trailer (ou nil), distance } ;
-- celle choisie dans la ligne « Barre » du HUD, sinon d'après la culture du champ (AutonomousHeaderChoice.lua :
-- rank). nil, raison (« chosenBusy », « noCrop ») quand aucune ne va. anyJoint : même si l'avant est pris (barre à
-- changer)
function ADHeaderFlow.findHeader(combine, anyJoint)
    local farm = farmOf(combine)
    local chosen, crop = nil, nil
    if ADHeaderFlow.headerChoice ~= nil then
        chosen, crop = ADHeaderFlow.headerChoice(combine)
    end
    local best, bestRank, refused = nil, nil, false
    for _, v in pairs(vehicles()) do
        if ADHeaderFlow.isHeader(v) and not isGone(v) and attacherOf(v) == nil
            and (farm == nil or farmOf(v) == farm)
            and (chosen == nil or v == chosen)
            and ADAutonomousManager.matchFrontJoints(combine, v, not anyJoint) ~= nil then
            local rank = 1
            if ADHeaderFlow.rank ~= nil then
                rank = ADHeaderFlow.rank(v, crop)
            end
            if rank == nil then
                refused = true -- ne coupe pas la culture du champ
            else
                local d = distance(combine, v)
                local trailer = ADHeaderFlow.trailerOf(v)
                -- d'abord celle qui coupe sûrement la culture, puis celles posées sur une remorque, puis la plus proche
                local better = best == nil or rank < bestRank
                    or (rank == bestRank and (((trailer ~= nil) ~= (best.trailer ~= nil) and trailer ~= nil)
                        or ((trailer ~= nil) == (best.trailer ~= nil) and d < best.distance)))
                if better then
                    best, bestRank = { header = v, trailer = trailer, distance = d }, rank
                end
            end
        end
    end
    if best == nil and chosen ~= nil then
        return nil, "chosenBusy"
    end
    if best == nil and refused then
        return nil, "noCrop"
    end
    return best
end

-- remorque porte-barre vide de la ferme pour reposer la barre : celle du travail en cours, sinon une qui a une
-- place pour cette barre (la plus proche), sinon celle d'où elle vient, sinon la plus proche
function ADHeaderFlow.findEmptyTrailer(combine, header, preferred)
    if preferred ~= nil and not isGone(preferred) and ADHeaderFlow.isEmptyTrailer(preferred) then
        return preferred
    end
    local farm = farmOf(combine)
    local best, bestRank, bestD = nil, math.huge, math.huge
    for _, v in pairs(vehicles()) do
        if ADHeaderFlow.isHeaderTrailer(v) and not isGone(v) and (farm == nil or farmOf(v) == farm) and ADHeaderFlow.isEmptyTrailer(v) then
            local pose = ADHeaderFlow.lockPose(v, header)
            if pose ~= nil then
                local d = distance(combine, v)
                local rank = pose.exact and 0 or (pose.remembered and 1 or 2)
                if rank < bestRank or (rank == bestRank and d < bestD) then
                    best, bestRank, bestD = v, rank, d
                end
            end
        end
    end
    return best
end

-- message quand le véhicule choisi n'était pas libre
local function noteChosen(combine, chosenBusy, tractor)
    if chosenBusy ~= nil then
        log("%s : « %s » (choisi) pas libre, appel de « %s »", nameOf(combine), ADHeaderFlow.vehicleName(chosenBusy), ADHeaderFlow.vehicleName(tractor))
        AutonomousMode.message(combine, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_headerChosenBusy",
            ADHeaderFlow.vehicleName(chosenBusy), ADHeaderFlow.vehicleName(tractor))
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Travail en cours (une moissonneuse, un tracteur, une remorque, une barre), gardé sur les deux machines
-- ------------------------------------------------------------------------------------------------------------
-- job.phase : « deliver » (remorque amenée, barre prise), « harvest » (récolte), « collect » (barre reposée)
function ADHeaderFlow.newJob(combine, tractor, trailer, header, fieldId, phase)
    local job = { combine = combine, tractor = tractor, trailer = trailer, header = header, fieldId = fieldId,
        phase = phase, trailerReady = false, headerTaken = false, headerDropped = false, cancelled = false }
    combine.ad.fpHeaderJob = job
    tractor.ad.fpHeaderJob = job
    return job
end

function ADHeaderFlow.endJob(job)
    if job == nil then
        return
    end
    if job.combine ~= nil and job.combine.ad ~= nil and job.combine.ad.fpHeaderJob == job then
        job.combine.ad.fpHeaderJob = nil
    end
    if job.tractor ~= nil and job.tractor.ad ~= nil and job.tractor.ad.fpHeaderJob == job then
        job.tractor.ad.fpHeaderJob = nil
    end
end

-- le tracteur part en Autonome vers le champ de la moissonneuse (son départ : ADHeaderFlow.tractorStart)
function ADHeaderFlow.callTractor(job)
    local t = job.tractor
    local sm = t.ad.stateModule
    if sm:isActive() then
        return false
    end
    sm:setMode(AutoDrive.MODE_AUTONOMOUS)
    if sm:getMode() ~= AutoDrive.MODE_AUTONOMOUS then
        return false
    end
    sm:setFirstMarker(job.fieldId)
    local mode = t.ad.modes[AutoDrive.MODE_AUTONOMOUS]
    mode:start()
    return sm:isActive()
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.AutonomousHeader = fpp -- [morceau]
fpp.nameOf, fpp.label, fpp.log, fpp.isGone, fpp.attacherOf, fpp.rootOf = nameOf, label, log, isGone, attacherOf, rootOf -- [morceau]
fpp.stopHere, fpp.noteChosen = stopHere, noteChosen -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderFetch.lua", g_currentModDirectory)) -- aller chercher la coupe -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderStages.lua", g_currentModDirectory)) -- étapes du tracteur et de la machine -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHeaderFieldEnd.lua", g_currentModDirectory)) -- fin de champ, trémie à vider, coupe à reprendre -- [morceau]
