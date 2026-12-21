-- ============================================================================================================
-- FarmPilot : HarvestUnloadCall.lua
-- Vidage de la moissonneuse « Automatique » ou « Manuel » (18/12), réglage de la machine unloadCallMode.
--
-- Règle :
-- - Automatique : comme avant, la benne vient vider quand la trémie atteint le seuil « Appel anticipé ».
-- - Manuel : plus d'appel au seuil ; la benne vient vider quand le joueur clique (clic gauche sur le bouton de
--   vidage du HUD, Hud/HudHarvester.lua) ou quand la goulotte est sortie.
-- - Ensileuse : jamais concernée (toujours Automatique).
-- - La demande du clic reste posée jusqu'à ce qu'une benne soit attribuée à la machine.
--
-- Branché par : Manager/HarvestManager.lua (isHarvesterActive : seuil remplacé par ADUnloadCall.manualReached),
-- Events/UnloadCallEvent.lua. Logs : lignes [AD-Suivi] (catégorie bennes).
-- ============================================================================================================

ADUnloadCall = {}

local function vname(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

function ADUnloadCall.applies(vehicle)
    return vehicle ~= nil and vehicle.ad ~= nil and not vehicle.ad.isChopper and AutoDrive.settings.unloadCallMode ~= nil
end

function ADUnloadCall.isManual(vehicle)
    if not ADUnloadCall.applies(vehicle) then
        return false
    end
    local ok, value = pcall(AutoDrive.getSetting, "unloadCallMode", vehicle)
    return ok and value == true
end

-- serveur : demande du joueur (clic gauche)
function ADUnloadCall.request(vehicle)
    if not ADUnloadCall.isManual(vehicle) then
        print(string.format("[AD-Suivi] %s: appel pour vider ignore (vidage Automatique)", vname(vehicle)))
        return
    end
    if ADHarvestManager ~= nil and ADHarvestManager.activeUnloaders ~= nil and ADHarvestManager:alreadyAssignedUnloader(vehicle) then
        print(string.format("[AD-Suivi] %s: appel pour vider : une benne est deja attribuee", vname(vehicle)))
        return
    end
    vehicle.ad.fpUnloadRequest = true
    local fill, cap = 0, 0
    if AutoDrive.getObjectFillLevels ~= nil then
        local ok, l, c = pcall(AutoDrive.getObjectFillLevels, vehicle)
        if ok then fill, cap = l or 0, c or 0 end
    end
    print(string.format("[AD-Suivi] %s: appel pour vider (bouton, vidage Manuel), tremie %.0f %%", vname(vehicle), cap > 0 and fill / cap * 100 or 0))
end

function ADUnloadCall.isRequested(vehicle)
    return vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpUnloadRequest == true
end

-- remplace « seuil atteint » en vidage Manuel : demande du joueur ou goulotte sortie
function ADUnloadCall.manualReached(harvester)
    if ADUnloadCall.isRequested(harvester) then
        return true
    end
    local pipe = AutoDrive.isPipeOut(harvester) == true
    if pipe and not harvester.ad.fpUnloadPipeLogged then
        harvester.ad.fpUnloadPipeLogged = true
        print(string.format("[AD-Suivi] %s: goulotte sortie, vidage Manuel : appel d'une benne pour vider", vname(harvester)))
    elseif not pipe then
        harvester.ad.fpUnloadPipeLogged = nil
    end
    return pipe
end

-- demande effacée dès qu'une benne est attribuée
if ADHarvestManager ~= nil and ADHarvestManager.assignUnloaderToHarvester ~= nil then
    local baseAssign = ADHarvestManager.assignUnloaderToHarvester
    function ADHarvestManager:assignUnloaderToHarvester(harvester)
        baseAssign(self, harvester)
        if ADUnloadCall.isRequested(harvester) and self:alreadyAssignedUnloader(harvester) then
            harvester.ad.fpUnloadRequest = nil
            print(string.format("[AD-Suivi] %s: appel pour vider : benne attribuee, demande effacee", vname(harvester)))
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT benne-appel-sous-seuil] (20/12, Varitron champ 56 : benne appelée à 30 % avec un seuil de 70 %)
-- ------------------------------------------------------------------------------------------------------------
-- Vidage Automatique : « goulotte sortie et machine arrêtée depuis 5 s » (doesHarvesterNeedUnloading) n'appelle
-- une benne que si la trémie a atteint le seuil « Appel anticipé », ou si la machine attend vraiment une benne
-- (trémie pleine, vidage avant le rang suivant, poche). Vidage Manuel, ensileuse : inchangés.
-- Chaque attribution de benne écrit la raison de l'appel (ligne [AD-Suivi], catégorie bennes).

-- remplissage de la trémie (0..1) et seuil d'appel (0..1)
function ADUnloadCall.fillAndLevel(harvester)
    local fill = 0
    if AutoDrive.getObjectFillLevels ~= nil then
        local ok, level, capacity = pcall(AutoDrive.getObjectFillLevels, harvester)
        if ok and capacity ~= nil and capacity > 0 then
            fill = (level or 0) / capacity
        end
    end
    local ok, preCall = pcall(AutoDrive.getSetting, "preCallLevel", harvester)
    preCall = ok and tonumber(preCall) or 1
    -- presque pleine (plus de poursuite au-delà) : compte comme seuil atteint
    local level = math.min(preCall, ADHarvestManager.MAX_PREDRIVE_LEVEL or preCall)
    return fill, level, preCall
end

-- la machine attend une benne à l'arrêt (trémie pleine, vidage avant le rang, poche)
function ADUnloadCall.isWaitingForUnloader(harvester)
    if AutoDrive.getIsCPWaitingForUnload ~= nil then
        local ok, waiting = pcall(AutoDrive.getIsCPWaitingForUnload, AutoDrive, harvester)
        return ok and waiting == true
    end
    return false
end

if ADHarvestManager ~= nil and ADHarvestManager.doesHarvesterNeedUnloading ~= nil then
    local baseNeedThreshold = ADHarvestManager.doesHarvesterNeedUnloading
    function ADHarvestManager.doesHarvesterNeedUnloading(harvester, ignorePipe)
        local need = baseNeedThreshold(harvester, ignorePipe)
        if not need or not ADUnloadCall.applies(harvester) or ADUnloadCall.isManual(harvester) then
            return need
        end
        local fill, level, preCall = ADUnloadCall.fillAndLevel(harvester)
        if fill >= level - 0.0001 or ADUnloadCall.isWaitingForUnloader(harvester) then
            harvester.ad.fpBelowLogged = nil
            return need
        end
        if not harvester.ad.fpBelowLogged then
            harvester.ad.fpBelowLogged = true
            print(string.format("[AD-Suivi] %s: goulotte sortie et arretee, tremie %.0f %% sous le seuil %.0f %% (vidage Automatique) : pas de benne appelee",
                vname(harvester), fill * 100, preCall * 100))
        end
        return false
    end
end

-- raison de l'appel, lue au moment où la benne est attribuée
function ADUnloadCall.callReason(harvester)
    if ADUnloadCall.isRequested(harvester) then
        return "clic sur le bouton de vidage"
    end
    local fill, level, preCall = ADUnloadCall.fillAndLevel(harvester)
    local text
    if harvester.ad ~= nil and harvester.ad.isChopper then
        text = "ensileuse"
    elseif ADUnloadCall.isWaitingForUnloader(harvester) then
        text = "machine arretee qui attend une benne"
    elseif ADUnloadCall.applies(harvester) and ADUnloadCall.isManual(harvester) then
        text = "goulotte sortie (vidage Manuel)"
    elseif fill >= level - 0.0001 then
        text = "seuil atteint"
    else
        text = "autre (ni seuil ni attente)"
    end
    return string.format("%s, tremie %.0f %%, seuil %.0f %%, vidage %s", text, fill * 100, preCall * 100,
        (ADUnloadCall.applies(harvester) and ADUnloadCall.isManual(harvester)) and "Manuel" or "Automatique")
end

if ADHarvestManager ~= nil and ADHarvestManager.assignUnloaderToHarvester ~= nil then
    local baseAssignReason = ADHarvestManager.assignUnloaderToHarvester
    function ADHarvestManager:assignUnloaderToHarvester(harvester)
        local before = self:alreadyAssignedUnloader(harvester)
        local reason = not before and ADUnloadCall.callReason(harvester) or nil
        baseAssignReason(self, harvester)
        if not before and reason ~= nil and self:alreadyAssignedUnloader(harvester) then
            local unloader = self.getAssignedUnloader ~= nil and self:getAssignedUnloader(harvester) or nil
            print(string.format("[AD-Suivi] %s: benne %s appelee : %s", vname(harvester), vname(unloader), reason))
        end
    end
end
-- [FP-FIN benne-appel-sous-seuil]
