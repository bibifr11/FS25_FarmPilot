-- ============================================================================================================
-- FarmPilot : PathFinderModuleArea.lua
-- Complément de PathFinderModule (recherche de trajet) : zone imposée par l'appelant pour un seul trajet.
-- 17/11/2026
--
-- Règles appliquées (décidées : jamais sur le champ voisin ni sur une culture, bordure d'herbe permise) :
-- - l'appelant pose pf.fpArea = fonction (x, z) -> bool après pf:reset() (travail au champ FarmPilot :
--   champ + sa bordure permise, voir FieldPlanBorder.lua et FieldWorkTaskGame.lua) ; le trajet reste dans cette
--   zone, côtés du train compris, en mode Strict (restrictToField + strictField : aucun mode de secours d'AutoDrive
--   ne lève la règle) ; seuls les premiers mètres autour du véhicule (OFF_FIELD_NEAR_ENDS) restent permis, il peut
--   être arrêté juste au bord ;
-- - rien trouvé : le chercheur rend « au plus près » (allowPartialPath) ou rien, la tâche s'arrête alors
--   (« Obstacle au demi-tour ») et réessaie ;
-- - sans fpArea : rien ne change (les autres trajets d'AutoDrive gardent leurs règles).
--
-- Branché par : register.lua (après PathFinderModuleField.lua) : enveloppe setupStrictChecks,
-- isFieldPositionAllowed, isTrainSideAllowed ; zone effacée par reset() et à la fin du trajet par l'appelant.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
PathFinderModule.AREA_NEAR_START = 3 -- m autour du départ toujours permis (véhicule arrêté au bord de la zone)

-- ------------------------------------------------------------------------------------------------------------
-- Accroches
-- ------------------------------------------------------------------------------------------------------------
local function inArea(pf, x, z)
    if pf.startX ~= nil and MathUtil.vector2Length(x - pf.startX, z - pf.startZ) < PathFinderModule.AREA_NEAR_START then
        return true
    end
    local ok, inside = pcall(pf.fpArea, x, z)
    return ok and inside == true
end

local baseReset = PathFinderModule.reset
function PathFinderModule:reset(...)
    self.fpArea = nil
    self.fpNoLoop = nil
    self.fpSkipPlants = nil -- (01/12) vigne : pieds de vigne ignorés (collisionTestCallback)
    self.fpStartStep = nil -- (03/12) vigne : premier essai en cases fines (FieldWorkTaskGame GM:planPath)
    return baseReset(self, ...)
end

local baseSetup = PathFinderModule.setupStrictChecks
function PathFinderModule:setupStrictChecks(...)
    baseSetup(self, ...)
    if self.fpArea ~= nil then
        -- zone imposée : limité au champ, Strict (aucun repli ne lève la règle)
        self.restrictToField = true
        self.strictField = true
    end
end

local basePosition = PathFinderModule.isFieldPositionAllowed
function PathFinderModule:isFieldPositionAllowed(x, z, isOnField)
    if self.fpArea ~= nil then
        return inArea(self, x, z)
    end
    return basePosition(self, x, z, isOnField)
end

local baseSide = PathFinderModule.isTrainSideAllowed
function PathFinderModule:isTrainSideAllowed(x, z)
    if self.fpArea ~= nil then
        local ok = inArea(self, x, z)
        return ok, not ok
    end
    return baseSide(self, x, z)
end
