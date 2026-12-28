-- ============================================================================================================
-- FarmPilot : AutonomousUnloaderAutoPick.lua
-- Moissonneuse ou ensileuse au travail sans aucune benne : FarmPilot choisit lui-même des tracteurs avec leur
-- remorque et les envoie au champ en « Décharger moissonneuse ».
--
-- Règle (16/11) :
-- - Vaut quel que soit le conducteur de la machine : le joueur, Courseplay, l'ouvrier du jeu ou le mode Autonome.
-- - Machine qui récolte vraiment depuis WORK_TIME (en tout, coupures courtes comprises : countWork) : moteur en marche, sur un champ, battage / hachage en marche et
--   coupe (ou pick-up) qui ramasse (dernière surface récoltée il y a moins de HARVEST_RECENT, demi-tours compris).
-- - Aucune benne pour elle : aucun tracteur actif en « Décharger moissonneuse » qui la sert ou qui a son champ en
--   1re destination. Le rappel de son équipe (AutonomousHarvesterUnloaders.lua : pending, recallWatch) passe en
--   premier : rien ici tant qu'il est en cours.
-- - Champ (1re destination) : en mode Autonome, sa 1re destination ; sinon le marqueur qui porte le numéro du champ
--   sous la machine (« Champ 56 », comme AutonomousManagerFields.lua), sa 1re destination d'abord, sinon le plus
--   proche ; sinon un marqueur posé dans ce champ. Ce marqueur devient aussi sa 1re destination (les bennes sont
--   appelées par la machine qui a la même 1re destination). Pas de marqueur : message une fois, rien de plus.
-- - Destination de déchargement (2e destination), (16/11) la ferme avant l'extérieur : celle déjà réglée sur le
--   tracteur si c'est un stockage de la ferme qui prend le produit ; sinon le stockage de la ferme (silo, silo
--   couloir) qui le prend, le plus près du champ ; sinon celle du tracteur (vente, production...) si elle le prend ;
--   sinon le point de vente qui le paie le mieux. Toujours un marqueur du réseau à moins de PLACE_RADIUS m. Rien :
--   ce tracteur n'est pas pris.
-- - Remorque : de la ferme, dételée (ou attelée au tracteur candidat), benne qui bascule (pas un épandeur, une
--   remorque à balles, un transbordeur ni une remorque porte-barre), qui prend le produit, vide ou du même produit,
--   pas choisie par un autre tracteur (ligne « Remorque »).
-- - Tracteur : de la ferme, à l'arrêt, pas conduit par le joueur, pas actif (FarmPilot, Courseplay, ouvrier), rien
--   d'autre d'attelé que la remorque ou une masse, pas une moissonneuse, pas de l'équipe d'une autre machine, pas
--   le tracteur d'une remorque porte-barre, attelage arrière libre du type de la remorque.
-- - (17/11) Exception : tracteur à qui il ne reste que « vider puis garage » ou « garage » (bouton parking, fin de
--   chantier) : libre, sa benne compte comme vide ; il finit de vider puis vient au lieu du garage
--   (AutonomousUnloaderReclaim.lua).
-- - Puissance : POWER_PER_TONNE ch par tonne de la remorque pleine (masse à vide + capacité × masse au litre du
--   produit), jamais moins (un 100 ch ne part pas avec une remorque de 50 t). Pour chaque remorque, le plus petit
--   tracteur qui suffit (les gros restent pour les grosses remorques). D'abord les tracteurs déjà attelés à une
--   remorque qui convient, puis les couples les plus près du champ.
-- - COMBINE_COUNT bennes pour une moissonneuse, CHOPPER_COUNT pour une ensileuse ; moins s'il n'y a pas assez de
--   couples qui conviennent. Départ comme le rappel d'équipe : remorque choisie (allée chercher au départ,
--   TrailerHitch.lua), parking du tracteur gardé. Une fois partis, ils entrent dans son équipe (scanTeams).
-- - (16/11) Au départ, le point du réseau le plus proche du tracteur est noté (vehicle.ad.fpPickedFrom, gardé dans la
--   sauvegarde) : sans parking, la benne de moissonneuse y retourne à la fin du chantier.
-- - (16/11) Le joueur est dans une benne sur le champ (tracteur conduit par lui, remorque qui prend le produit, à
--   moins de PLAYER_RANGE m) : elle compte comme une benne qui la sert, pas d'appel d'une autre.
-- - Rien trouvé : message une fois par champ, nouvel essai au plus toutes les RETRY_TIME.
-- - Tracteur parti d'ici qui s'est arrêté sans avoir attelé sa remorque : pas repris avant LAUNCH_GUARD.
-- - Serveur seulement, relevé toutes les SCAN_TIME. Traces [AD-Chantier] : chaque couple, chaque refus.
--
-- Branché par : enveloppe posée au chargement sur ADHarvestManager:update (relevé). Chargé par register.lua juste
-- après AutonomousHarvesterUnloaders.lua.
-- ============================================================================================================

ADUnloaderAutoPick = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADUnloaderAutoPick.POWER_PER_TONNE = 5          -- ch par tonne de la remorque pleine, au moins
ADUnloaderAutoPick.COMBINE_COUNT = 1            -- bennes choisies pour une moissonneuse
ADUnloaderAutoPick.CHOPPER_COUNT = 3            -- bennes choisies pour une ensileuse
ADUnloaderAutoPick.SCAN_TIME = 5000             -- ms entre deux relevés
ADUnloaderAutoPick.WORK_TIME = 20000            -- ms de récolte avant le choix, coupures courtes comprises (PAUSE_MAX)
ADUnloaderAutoPick.PAUSE_MAX = 120000           -- ms sans récolte (angle, demi-tour, recul) : au-delà, le compte repart de zéro
ADUnloaderAutoPick.PAUSE_LOG = 60000            -- ms entre deux lignes « récolte interrompue » de la même machine
ADUnloaderAutoPick.HARVEST_RECENT = 30000       -- ms : dernière surface récoltée il y a moins de ça = récolte en cours
ADUnloaderAutoPick.RETRY_TIME = 60000           -- ms entre deux choix pour la même machine
ADUnloaderAutoPick.refusedStart = setmetatable({}, { __mode = "k" }) -- (28/11) tracteur dont le départ a été refusé : g_time
ADUnloaderAutoPick.RETRY_SAME_ROUND = 3        -- (28/11) départ refusé : autres tracteurs essayés tout de suite, au plus ça de fois
ADUnloaderAutoPick.LAUNCH_GUARD = 300000        -- ms : tracteur arrêté sans sa remorque, pas repris avant ça
ADUnloaderAutoPick.PLACE_RADIUS = 50            -- m entre un déchargement et son marqueur
ADUnloaderAutoPick.FIELD_MARKER_RANGE = 300     -- m : champ sans numéro, sa 1re destination si elle est à moins de ça
ADUnloaderAutoPick.KW_TO_HP = 1.36              -- ch par kW
ADUnloaderAutoPick.MIN_LITERS = 1               -- l : moins = vide
ADUnloaderAutoPick.DEFAULT_MASS_PER_LITER = 0.001 -- t/l si le produit n'a pas de masse connue
ADUnloaderAutoPick.PLAYER_RANGE = 300          -- m : benne conduite par le joueur sur le champ, à moins de ça de la machine

-- [machine] = { worked = ms de récolte vues, seen = dernier relevé, last = dernière récolte vue, nextTry, field = champ du dernier message, told = { [clé] = true } }
ADUnloaderAutoPick.watch = {}
-- [tracteur] = true : parti d'ici (LAUNCH_GUARD)
ADUnloaderAutoPick.launched = {}
-- (19/11) bennes choisies ici : tracteur -> moissonneuse. Une benne choisie compte pour sa moissonneuse même arrêtée
-- (garée pleine dans le champ, arrêtée d'elle-même), tant qu'elle reste en « Décharger moissonneuse » vers ce champ :
-- plus d'appel d'un nouveau tracteur + remorque toutes les RETRY_TIME
ADUnloaderAutoPick.picked = {}
-- (19/11) réglage « Appel auto des bennes » (Oui/Non, par moissonneuse) : HUD (Hud/HudHarvester.lua) et paramètres
-- (gui/combineUnloadSettingsPage.xml), Settings.lua : autoCallUnloaders
function ADUnloaderAutoPick.isEnabled(h)
    local ok, value = pcall(AutoDrive.getSetting, "autoCallUnloaders", h)
    return not ok or value ~= false
end

-- ------------------------------------------------------------------------------------------------------------
-- Petits outils
-- ------------------------------------------------------------------------------------------------------------
local function trace(fmt, ...)
    local ok, text = FarmPilotCall(string.format, fmt, ...)
    print("[AD-Chantier] " .. (ok and text or tostring(fmt)))
end

local function safe(f, ...)
    if f == nil then
        return nil
    end
    local ok, a, b, c = FarmPilotCall(f, ...)
    if ok then
        return a, b, c
    end
    return nil
end

local function nameOf(v)
    if v == nil then
        return "?"
    end
    if v.ad ~= nil and v.ad.stateModule ~= nil and v.ad.stateModule.getName ~= nil then
        return tostring(v.ad.stateModule:getName())
    end
    if v.getName ~= nil then
        return tostring(safe(v.getName, v) or "?")
    end
    return "?"
end

local function vehicles()
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    return system ~= nil and system.vehicles or {}
end

local function isGone(v)
    return v == nil or v.isDeleted or v.isDeleting
end

local function farmOf(v)
    if v ~= nil and v.getOwnerFarmId ~= nil then
        return safe(v.getOwnerFarmId, v)
    end
    return nil
end

local function posOf(v)
    local node = v.rootNode or (v.components ~= nil and v.components[1] ~= nil and v.components[1].node) or nil
    if node == nil then
        return nil
    end
    local x, y, z = getWorldTranslation(node)
    return x, z, y
end

local function markerPos(marker)
    local wp = marker ~= nil and ADGraphManager:getWayPointById(marker.id) or nil
    if wp == nil then
        return nil
    end
    return wp.x, wp.z
end

local function dist(ax, az, bx, bz)
    if ax == nil or bx == nil then
        return math.huge
    end
    return math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2)
end

local function unloadModeOf(v)
    return v.ad ~= nil and v.ad.modes ~= nil and v.ad.modes[AutoDrive.MODE_UNLOAD] or nil
end

-- le véhicule conduit (le tracteur d'une machine traînée)
local function driverOf(h)
    if h.isTrailedHarvester and h.trailingVehicle ~= nil then
        return h.trailingVehicle
    end
    return h
end

local function fillTypeDesc(ft)
    if g_fillTypeManager == nil or g_fillTypeManager.getFillTypeByIndex == nil then
        return nil
    end
    return safe(g_fillTypeManager.getFillTypeByIndex, g_fillTypeManager, ft)
end

local function fillTypeLabel(ft)
    local d = fillTypeDesc(ft)
    return tostring(d ~= nil and (d.title or d.name) or ft)
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.AutonomousUnloaderAutoPick = fpp -- [morceau]
fpp.trace, fpp.safe, fpp.nameOf, fpp.vehicles, fpp.isGone, fpp.farmOf = trace, safe, nameOf, vehicles, isGone, farmOf -- [morceau]
fpp.posOf, fpp.markerPos, fpp.dist, fpp.unloadModeOf, fpp.driverOf, fpp.fillTypeDesc = posOf, markerPos, dist, unloadModeOf, driverOf, fillTypeDesc -- [morceau]
fpp.fillTypeLabel = fillTypeLabel -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousUnloaderAutoPickPlaces.lua", g_currentModDirectory)) -- lieux de vidage et destinations -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousUnloaderAutoPickHarvest.lua", g_currentModDirectory)) -- récolte en cours et champ de la machine -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousUnloaderAutoPickChoose.lua", g_currentModDirectory)) -- choix du tracteur et de la remorque -- [morceau]
