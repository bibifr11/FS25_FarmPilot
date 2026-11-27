-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkSource.lua
-- Mode Autonome, travail au champ : qui fournit le parcours du champ, Courseplay ou FarmPilot (17/11/2026).
--
-- Règles :
-- - Réglage « Source du parcours » (Settings.lua, fieldPlanSource) : 1 = Courseplay, 2 = FarmPilot, 3 = Auto (défaut).
-- - Courseplay : comme avant (parcours Courseplay de la largeur exacte, sinon attente ou ouvrier du jeu selon
--   « Autonome sans Courseplay »).
-- - FarmPilot : toujours notre plan ; les parcours Courseplay ne sont même pas lus pendant le trajet.
-- - Auto : notre plan si Courseplay n'est pas installé (ou absent de ce véhicule), ou s'il n'a AUCUN parcours de la
--   largeur exacte pour ce champ + cet outil (choix « none » d'ADAutonomousManager.choose) ; sinon Courseplay comme
--   avant (un parcours, plusieurs parcours, stockage illisible : inchangé).
-- - Seulement pour les outils de FPToolProfile kind « sol », « semis », « traitement » (pulvé, engrais), « fumier »,
--   « herbe », « rouleau » et « broyeur » (ADFieldWorkMode.KINDS, AutonomousFieldWorkGrass.lua) : la récolte ne passe
--   pas ici.
--
-- Branché par : AutonomousFieldWork.lua (arrivée au champ), AutonomousMode.lua (departToField, une ligne :
-- skipCpRead). Chargé par register.lua après AutonomousFieldWork.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.SOURCE_CP = 1
ADFieldWorkMode.SOURCE_FP = 2
ADFieldWorkMode.SOURCE_AUTO = 3

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.sourceSetting()
    local ok, v = FarmPilotCall(AutoDrive.getSetting, "fieldPlanSource")
    v = ok and tonumber(v) or nil
    if v == ADFieldWorkMode.SOURCE_CP or v == ADFieldWorkMode.SOURCE_FP or v == ADFieldWorkMode.SOURCE_AUTO then
        return v
    end
    return ADFieldWorkMode.SOURCE_AUTO
end

function ADFieldWorkMode.cpInstalled()
    return ADAutonomousManager ~= nil and ADAutonomousManager.cpGlobal ~= nil and ADAutonomousManager.cpGlobal("g_Courseplay") ~= nil
end

local function cpOnVehicle(vehicle)
    return ADAutonomousManager ~= nil and ADAutonomousManager.hasCp ~= nil and ADAutonomousManager.hasCp(vehicle)
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- « fp » ou « cp », et la raison (journal) ; véhicule au champ, outil de travail du sol
function ADFieldWorkMode.sourceFor(vehicle, profile)
    local setting = ADFieldWorkMode.sourceSetting()
    if setting == ADFieldWorkMode.SOURCE_CP then
        return "cp", "réglage Courseplay"
    end
    if setting == ADFieldWorkMode.SOURCE_FP then
        return "fp", "réglage FarmPilot"
    end
    if not ADFieldWorkMode.cpInstalled() then
        return "fp", "Auto, Courseplay absent"
    end
    if not cpOnVehicle(vehicle) then
        return "fp", "Auto, Courseplay absent de ce véhicule"
    end
    local ok, e, err, width, fieldNum, _, _, why = FarmPilotCall(ADAutonomousManager.choose, ADAutonomousManager, vehicle)
    -- les parcours viennent d'être lus : le choix suivant (AutonomousMode:handleFinishedTask) reprend ce qui est lu
    ADAutonomousManager.prefetched = true
    if not ok then
        return "cp", "Auto, erreur du choix Courseplay : " .. tostring(e)
    end
    local w = width ~= nil and string.format("%.1f m", width) or "?"
    if e == nil and err == "none" and why ~= "unreadable" then
        return "fp", string.format("Auto, aucun parcours Courseplay de %s sur le champ %s", w, tostring(fieldNum or "?"))
    end
    return "cp", string.format("Auto, Courseplay : %s", e ~= nil and "parcours de " .. w or tostring(err))
end

-- (hook AutonomousMode:departToField) true = pas de lecture des parcours Courseplay pendant le trajet
function ADFieldWorkMode.skipCpRead(vehicle)
    if ADFieldWorkMode.sourceSetting() ~= ADFieldWorkMode.SOURCE_FP or not ADFieldWorkMode.available() then
        return false
    end
    local ok, profile = FarmPilotCall(ADFieldWorkMode.soilProfile, vehicle)
    return ok and profile ~= nil
end
