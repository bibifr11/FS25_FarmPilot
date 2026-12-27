-- ============================================================================================================
-- FarmPilot : AutonomousHarvesterUnloaders.lua
-- Mode Autonome, moissonneuse ou ensileuse (ébauche 11/11) : ses bennes gardent son champ.
--
-- Règle (11/11) :
-- - Le champ (numéro) de la moissonneuse est aussi celui de ses bennes : les bennes en mode « Décharger
--   moissonneuse » qui ont ce champ en 1re destination la servent (règle d'AutoDrive : même 1re destination).
-- - Une autre moissonneuse ou ensileuse travaille encore l'ancien champ : les bennes y restent (message).
-- - Le champ qu'elle vient de finir est gardé le temps du départ (fpHeaderPrevField) : un changement de barre s'y fait
--   (Modes/AutonomousHeader.lua : startCollect).
--
-- Règle (14/11) : les bennes changent de champ quand la moissonneuse est PRÊTE à recommencer, pas à son départ.
-- (16/11) pour la moissonneuse, seulement les bennes sans parking ni point de départ connu (voir plus bas).
-- - Champ fini et champ suivant prévu : ses bennes ne rentrent pas au parking. Vide, la benne attend à l'ancien
--   champ ; chargée, elle part vider puis revient attendre.
-- - La moissonneuse part (barre reposée, route, barre reprise) : les bennes ne bougent pas, elles ne gênent ni la
--   route ni l'entrée du champ suivant.
-- - Elle a repris le travail au champ suivant : chaque benne passe au nouveau champ (1re destination) et y roule
--   pour attendre l'appel. Celle qui vide finit, puis revient au nouveau champ. Une benne à l'arrêt change
--   seulement de 1re destination.
-- - Elle n'a pas repris au bout de FOLLOW_MAX_TIME, ou son champ a été changé à la main : les bennes ne l'attendent
--   plus.
--
-- Règle (15/11) : aucune benne au changement de champ (toutes au garage) : son équipe de la session d'avant revient.
-- - Équipe de la moissonneuse, et de l'ensileuse depuis le 16/11 (voir plus bas) : les tracteurs en mode
--   « Décharger moissonneuse » qui l'ont servie (même 1re destination, ou servant cette machine), notés pendant
--   qu'elle travaille et à son départ, avec leur remorque choisie (ligne « Remorque ») et leur parking. Un tracteur
--   n'est que dans une équipe. Gardée dans la sauvegarde de la machine (#fpUnloaderTeam, identifiants uniques des
--   véhicules).
-- - Elle a repris le travail au champ suivant (même moment que plus haut) et aucune benne n'est pour ce champ (aucun
--   tracteur actif en « Décharger moissonneuse » vers ce champ ou vers elle, aucune de ses bennes en route) : chaque
--   tracteur de son équipe à l'arrêt, et chaque benne notée à l'arrêt, repasse en « Décharger moissonneuse », 1re
--   destination = le nouveau champ, même remorque (allée chercher au départ, TrailerHitch.lua) et même parking,
--   puis AutoDrive démarre. Pas avant : ils gêneraient la moissonneuse qui reprend sa coupe.
-- - Jamais repris : tracteur conduit par le joueur, actif (AutoDrive, Courseplay, ouvrier), avec un autre outil
--   attelé (sa benne ou une masse seulement), sans benne à atteler, sans destination de déchargement.
-- - Équipe vide (première fois) : comme avant.
--
-- Règle (16/11) : l'ensileuse a la même équipe et le même rappel que la moissonneuse.
-- - Ses bennes (attelée à côté d'elle, suiveuse, en attente, même 1re destination) sont notées comme celles de la
--   moissonneuse ; entre deux champs elles rentrent au garage, elles sont rappelées au champ suivant quand elle a
--   repris le travail (Courseplay ou l'ouvrier du jeu, jamais pendant la route ni à l'arrivée avant le travail).
-- - Remorque posée à sa place à la fin de son chantier (TrailerHitch.lua) : rappelée avec la même remorque, allée
--   chercher au départ, comme pour la moissonneuse.
-- - Champ suivant prévu : quand elle part, ADHarvestManager arrête sur place sa benne attelée et la suiveuse (1re
--   destination plus la même : fireUnloader). Notées ; quand elle a repris le travail elles repartent (vider si
--   pleines) puis la rejoignent comme ses autres bennes. Conduite par le joueur : laissée à l'arrêt.
-- - La conduite des bennes d'ensileuse (CombineUnloaderModeChopperChase.lua, etc.) ne change pas.
--
-- Règle (16/11, « le champ est fini, la benne aurait dû aller au garage ») : bennes de MOISSONNEUSE, la règle du 14/11
-- ne vaut plus pour elles (l'ensileuse la garde).
-- - Champ fini : chaque benne vide ce qu'elle a si elle est chargée, puis va au garage (sa place de parking, le « P »
--   d'AutoDrive). Elle reste dans l'équipe de la moissonneuse (notée au départ, rememberTeam).
-- - Sans parking : elle retourne là où elle a été prise (point du réseau noté au choix automatique,
--   AutonomousUnloaderAutoPick.lua, vehicle.ad.fpPickedFrom, gardé dans la sauvegarde #fpPickedFrom).
-- - Ni parking ni point de départ connu : elle reste au champ comme avant (message au joueur « pas de place de
--   parking ») et elle la suit au champ suivant quand elle a repris le travail (pending, moveUnloader).
-- - Elle a repris le travail au champ suivant : son équipe est rappelée du garage (recallTeam). Une benne encore en
--   route vers le garage (ou en train de vider) est rappelée à son arrivée (lateHome).
-- - Le suivi « pending » ne prend plus pour elle que les bennes à l'arrêt (au garage : seule leur 1re destination
--   change, ou elles repartent avec l'équipe) et celles qui restent au champ faute de parking.
--
-- Branché par : enveloppes posées au chargement sur AutonomousMode.goToNextField (plan),
-- CombineUnloaderMode:getParkAfterJobMarker (pas de parking tant qu'elle suit ; (16/11) sinon le point où elle a été
-- prise), CombineUnloaderMode:getParkAfterJobTask (16/11, retour à ce point), CombineUnloaderMode:onHarvesterJobDone
-- (journal, message « pas de place de parking »), ADHarvestManager:update (suivi), ADHarvestManager:fireUnloader (16/11, bennes d'ensileuse arrêtées au
-- départ) et ADSavegameResume.save / .load (équipe dans la sauvegarde ; clé #fpUnloaderTeam déclarée dans
-- Specialization.lua). Chargé par register.lua après AutonomousHeaderChoice.lua.
-- ============================================================================================================

ADHarvesterUnloaders = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADHarvesterUnloaders.FOLLOW_MAX_TIME = 60 * 60 * 1000 -- ms : pas repris le travail au bout de ça, les bennes ne l'attendent plus
ADHarvesterUnloaders.READY_GUARD = 5000               -- ms après la fin du champ avant de regarder si elle a repris le travail (comme COMBINE_RESTART_GUARD)
ADHarvesterUnloaders.RETRY_TIME = 1000                -- ms entre deux essais pour une benne occupée
ADHarvesterUnloaders.TEAM_SCAN_TIME = 5000            -- ms entre deux relevés de l'équipe des moissonneuses au travail (15/11)

-- [moissonneuse] = { old = marqueur fini, new = marqueur suivant, crew = { [benne] = true }, since, ready, nextTry,
-- fired = { [benne] = true } (16/11, arrêtées au départ par ADHarvestManager) }
ADHarvesterUnloaders.pending = {}
-- (15/11) [moissonneuse] = { new = marqueur suivant, since } : partie sans benne qui la suit, son équipe est rappelée
-- quand elle a repris le travail
ADHarvesterUnloaders.recallWatch = {}
-- (16/11) [moissonneuse] = { new = marqueur suivant, since, list = { [benne] = réglages } } : bennes de son équipe
-- encore en route vers le garage quand elle a repris le travail, rappelées à leur arrivée
ADHarvesterUnloaders.lateHome = {}
ADHarvesterUnloaders.nextTeamScan = 0

local function log(fmt, ...)
    ADHeaderFlow.log(fmt, ...)
end

local function nameOf(vehicle)
    return ADHeaderFlow.vehicleName(vehicle)
end

local function vehicles()
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    return system ~= nil and system.vehicles or {}
end

local function isGone(vehicle)
    return vehicle == nil or vehicle.isDeleted or vehicle.isDeleting or vehicle.ad == nil or vehicle.ad.stateModule == nil
end

-- ------------------------------------------------------------------------------------------------------------
-- (15/11) Son équipe de bennes, gardée dans la sauvegarde
-- ------------------------------------------------------------------------------------------------------------
-- ensileuse (sans trémie)
local function isChopper(v)
    return v.ad ~= nil and v.ad.isChopper == true or (v.spec_combine ~= nil and v.spec_combine.isBufferCombine == true)
end

-- (16/11) moissonneuse ou ensileuse : même équipe, même rappel
local function isTeamHarvester(v)
    return not isGone(v) and ADHeaderFlow.isCombine(v)
end

-- identifiant stable du véhicule (le même d'une partie à l'autre), ou nil
local function uidOf(v)
    if v == nil or v.getUniqueId == nil then
        return nil
    end
    local ok, id = FarmPilotCall(v.getUniqueId, v)
    if ok and id ~= nil and id ~= "" then
        return tostring(id)
    end
    return nil
end

local function unloadModeOf(v)
    return v.ad.modes ~= nil and v.ad.modes[AutoDrive.MODE_UNLOAD] or nil
end

-- réglages du tracteur à garder : remorque choisie (nil = celle attelée) et parking
local function settingsOf(v)
    local sm = v.ad.stateModule
    local trailer = sm.getFpTrailer ~= nil and sm:getFpTrailer() or nil
    local park = sm.getParkDestinationAtJobFinished ~= nil and sm:getParkDestinationAtJobFinished() or nil
    return {
        trailer = uidOf(trailer) or sm.fpTrailerUniqueId,
        park = (park ~= nil and park >= 1) and park or nil
    }
end

-- [uid] = { trailer = uid ou nil, park = n° de marqueur ou nil }
function ADHarvesterUnloaders.getTeam(harvester)
    return harvester ~= nil and harvester.ad ~= nil and harvester.ad.fpUnloaderTeam or nil
end

-- note les tracteurs actifs en « Décharger moissonneuse » qui la servent (marker : son champ) ; un tracteur n'est
-- que dans une équipe
function ADHarvesterUnloaders.rememberTeam(harvester, marker)
    if not isTeamHarvester(harvester) then
        return 0
    end
    local count = 0
    for _, v in pairs(vehicles()) do
        local sm = v.ad ~= nil and v.ad.stateModule or nil
        local mode = sm ~= nil and unloadModeOf(v) or nil
        if v ~= harvester and mode ~= nil and not ADHeaderFlow.isCombine(v) and sm:getMode() == AutoDrive.MODE_UNLOAD and sm:isActive()
            and (mode.combine == harvester or (mode.combine == nil and marker ~= nil and sm:getFirstMarker() == marker)) then
            local uid = uidOf(v)
            if uid ~= nil then
                for _, other in pairs(vehicles()) do
                    local team = other ~= harvester and ADHarvesterUnloaders.getTeam(other) or nil
                    if team ~= nil then
                        team[uid] = nil
                    end
                end
                harvester.ad.fpUnloaderTeam = harvester.ad.fpUnloaderTeam or {}
                if harvester.ad.fpUnloaderTeam[uid] == nil then
                    log("%s : « %s » noté dans son équipe de bennes", nameOf(harvester), nameOf(v))
                end
                harvester.ad.fpUnloaderTeam[uid] = settingsOf(v)
                count = count + 1
            end
        end
    end
    return count
end

-- sauvegarde : « uid|remorque|parking;… »
function ADHarvesterUnloaders.teamToString(team)
    if team == nil then
        return nil
    end
    local uids = {}
    for uid in pairs(team) do
        uids[#uids + 1] = uid
    end
    table.sort(uids)
    local parts = {}
    for _, uid in ipairs(uids) do
        local memo = team[uid]
        parts[#parts + 1] = string.format("%s|%s|%s", uid, memo.trailer or "", memo.park ~= nil and tostring(memo.park) or "")
    end
    return #parts > 0 and table.concat(parts, ";") or nil
end

function ADHarvesterUnloaders.teamFromString(text)
    if type(text) ~= "string" or text == "" then
        return nil
    end
    local team, count = {}, 0
    for part in string.gmatch(text, "[^;]+") do
        local uid, trailer, park = string.match(part, "^([^|]*)|([^|]*)|([^|]*)$")
        if uid ~= nil and uid ~= "" then
            team[uid] = { trailer = trailer ~= "" and trailer or nil, park = tonumber(park) }
            count = count + 1
        end
    end
    return count > 0 and team or nil
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.AutonomousHarvesterUnloaders = fpp -- [morceau]
fpp.log, fpp.nameOf, fpp.vehicles, fpp.isGone, fpp.isChopper, fpp.isTeamHarvester = log, nameOf, vehicles, isGone, isChopper, isTeamHarvester -- [morceau]
fpp.uidOf, fpp.unloadModeOf, fpp.settingsOf = uidOf, unloadModeOf, settingsOf -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHarvesterUnloadersRecall.lua", g_currentModDirectory)) -- rappel et retour des bennes -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousHarvesterUnloadersPlan.lua", g_currentModDirectory)) -- répartition des bennes entre machines -- [morceau]
