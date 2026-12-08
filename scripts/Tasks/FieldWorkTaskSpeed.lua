-- ============================================================================================================
-- FarmPilot : FieldWorkTaskSpeed.lua
-- Travail au champ : vitesse de travail, outil baissé.
-- 17/11/2026
--
-- Règles appliquées (demandées le 17/11 : « il bouge trop lentement ») :
-- - comme l'ouvrier du jeu : limite de vitesse de l'attelage (getSpeedLimit(true) du tracteur : outils au travail),
--   sinon la plus petite limite des outils (FieldWorkTaskTool.speedLimit) ; sans limite : F.WORK_SPEED (15 km/h) ;
-- - (18/11) le régulateur du tracteur n'est plus lu : le jeu y écrit la vitesse demandée à chaque image
--   (AIVehicleUtil.driveInDirection), la relire comme réglage du joueur ne faisait que baisser la vitesse le long du
--   rang (Champ 52, broyeur : 16 km/h au début, 6 à la fin) ;
-- - opts.workSpeed (km/h) imposé par l'appelant passe avant tout (essais) ;
-- - les autres vitesses (manœuvre, liaison, approche, recul) sont les réglages de FieldWorkTaskFollow.lua, toujours
--   bornées par le rayon (CURVE_SPEED) et par le freinage avant un arrêt ou un rebroussement (stopSpeed).
--
-- Branché par : FieldWorkTask.lua (legSpeed : une ligne, self:workSpeed()) ; register.lua et les essais (après
-- FieldWorkTaskGame.lua : workSpeedLimit et cruiseSpeed du véhicule du jeu).
-- ============================================================================================================

local F = FieldWorkTaskFollow
local T = FieldWorkTask
local log = FieldWorkTask.log

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
T.SPEED_LIMIT_MAX = 100 -- km/h : une limite plus haute = pas de limite

-- ------------------------------------------------------------------------------------------------------------
-- Vitesse de travail
-- ------------------------------------------------------------------------------------------------------------
local function valid(v)
    return type(v) == "number" and v > 0 and v < T.SPEED_LIMIT_MAX
end

T.workSpeedNotes = T.workSpeedNotes or {}

function T:workSpeed()
    if valid(self.opts.workSpeed) then
        return self.opts.workSpeed
    end
    local io = self.io
    if io == nil then
        return F.WORK_SPEED -- [FP arracheuse-entree-cote] tâche pas encore installée (temps restant demandé avant setUp)
    end
    local lim
    if io.workSpeedLimit ~= nil then
        lim = io:workSpeedLimit()
    end
    if not valid(lim) and io.toolSpeedLimit ~= nil then
        lim = io:toolSpeedLimit()
    end
    local speed = valid(lim) and lim or F.WORK_SPEED
    local why = valid(lim) and "limite de l'outil" or "sans limite de l'outil"
    -- (21/11, 1.1.7.7 : écrit à chaque image, ~30 fois par seconde) dernière valeur gardée aussi par nom de machine
    -- (25/11, 1.3.0.4) la limite du jeu bouge de quelques centièmes d'une image à l'autre : on compare ce qui est
    -- écrit (km/h arrondi + raison), sinon la même ligne remplit le fichier de traces
    local key = self:name()
    local note = string.format("%.0f %s", speed, why)
    if self.workSpeedNote ~= note and T.workSpeedNotes[key] ~= note then
        self.workSpeedNote = note
        T.workSpeedNotes[key] = note
        log("%s : vitesse de travail %.0f km/h (%s)", self:name(), speed, why)
    end
    return speed
end

-- ------------------------------------------------------------------------------------------------------------
-- Véhicule du jeu (FieldWorkTaskGame)
-- ------------------------------------------------------------------------------------------------------------
local GM = FieldWorkTaskGame
if GM ~= nil then
    -- limite de l'attelage au travail, comme l'ouvrier du jeu
    function GM:workSpeedLimit()
        local v = self.vehicle
        local root = v ~= nil and v.rootVehicle or v
        if root ~= nil and root.getSpeedLimit ~= nil then
            local ok, lim = FarmPilotCall(root.getSpeedLimit, root, true)
            if ok and valid(lim) then
                return lim
            end
        end
        return nil
    end

    -- vitesse du régulateur réglée par le joueur
    function GM:cruiseSpeed()
        local v = self.vehicle
        if v ~= nil and v.getCruiseControlSpeed ~= nil then
            local ok, s = FarmPilotCall(v.getCruiseControlSpeed, v)
            if ok and valid(s) then
                return s
            end
        end
        return nil
    end
end

return T
