-- ============================================================================================================
-- FarmPilot : ExitFieldTaskEntrance.lua
-- Benne de récolte : elle ne quitte le champ qu'à son seuil de déchargement, et par l'entrée du champ d'abord.
--
-- D'où ça vient (27/12, 1.8.4.3, OptiTraxx, champs 26-27) :
-- - 10:53:05 benne à 41 %, seuil 60 % : elle gênait la machine et ne pouvait plus reculer, elle est partie vider ;
-- - 10:53:52 remise en marche au bouton : elle reprend ce départ ;
-- - 10:55:29 pas de trajet vers l'entrée en 90 s : ligne droite vers un autre point du réseau, elle finit contre un arbre.
--
-- Règles :
-- - sous le seuil, une benne qui gêne reste au champ et se pousse du côté récolté (ADNextPass.ask) ; au seuil, comme avant ;
-- - remise en marche sous le seuil, au champ avec une machine de récolte : elle attend l'appel, sauf si le bouton Continuer
--   l'avait envoyée vider ;
-- - sortie en ligne droite d'une benne d'arracheuse : le point d'entrée d'abord, un autre s'il n'a rien donné (réglage « Sortie de champ » pas sur « Le
--   plus proche »), devant elle, sans obstacle, et GRASS m d'herbe au plus au-delà du bord, sauf les END derniers mètres.
--
-- Branché par : FieldWorkTaskMakeWay.lua, RootHarvester.lua (straightExit), ADResumeHeader.resumeUnload,
-- CombineUnloaderMode:continue, :setToWaitForCall. Après AutonomousResumeHeader.lua. Lignes [AD-Vider] et [AD-Exit].
-- ============================================================================================================
ADLeaveRule = {}
local L = ADLeaveRule
L.STEP = 2    -- m entre deux contrôles de la ligne droite
L.GRASS = 4   -- m au-delà du bord du champ, au plus
L.END = 20    -- m avant l'entrée : hors du champ permis
L.CLEAR = 0.3 -- m de chaque côté sans obstacle
L.TURN = 30   -- degrés entre le tracteur et la ligne, au plus : au-delà, son virage de départ n'est contrôlé par rien

local function nameOf(v)
    return v ~= nil and v.getName ~= nil and tostring(v:getName()) or "?"
end

-- chargée mais sous son seuil : remplissage en %, sinon nil
function L.below(vehicle)
    local trailers = AutoDrive.getAllUnits(vehicle)
    if trailers == nil or #trailers == 0 then
        return nil
    end
    local level, capacity, filled = AutoDrive.getAllFillLevels(trailers)
    if filled or level == nil or level <= 0 then
        return nil
    end
    return capacity ~= nil and capacity > 0 and level / capacity * 100 or 0
end

local function threshold(vehicle)
    return (AutoDrive.getSetting("unloadFillLevel", vehicle) or 0) * 100
end
L.threshold = threshold -- texte de la fenêtre (UnloaderStateTexts.lua)

-- benne qui gêne la machine (sa tâche de travail fieldTask) et n'a pas la place de reculer ; vrai : elle reste au champ
function L.stayAndMove(vehicle, task, fieldTask)
    local percent = L.below(vehicle)
    if percent == nil then
        return false
    end
    local machine = fieldTask ~= nil and fieldTask.vehicle or nil
    local asked = machine ~= nil and ADNextPass ~= nil and ADNextPass.ask(vehicle, machine, fieldTask)
    print(string.format("[AD-Vider] %s: gene %s et ne peut pas reculer, remplie a %.0f %% (seuil %.0f %%) : elle reste au champ%s", nameOf(vehicle), nameOf(machine),
        percent, threshold(vehicle), asked and " et se pousse du cote recolte" or ""))
    return true
end

-- point à plus de GRASS m du champ, regardé dans huit directions
local function tooFarOut(x, z)
    local onField = PathFinderModule.getMapOnFieldAt
    if onField(x, z) then
        return false
    end
    for r = 1, L.GRASS do
        for a = 0, 7 do
            if onField(x + math.cos(a * math.pi / 4) * r, z + math.sin(a * math.pi / 4) * r) then
                return false
            end
        end
    end
    return true
end

-- ligne droite de la benne à tx, tz, vers le point du réseau candidate : permise ou pas
function L.straightOk(vehicle, candidate, tx, tz)
    if ExitFieldTask.entranceOnly(vehicle) and not candidate.entrance and not vehicle.ad.fpNearestExit then
        return false
    end
    local traffic = vehicle.ad.trafficYieldModule
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local dx, dz = tx - x, tz - z
    local length = MathUtil.vector2Length(dx, dz)
    if length < 1 or traffic == nil then
        return length < 1
    end
    dx, dz = dx / length, dz / length
    local fx, fz = ADTrafficYieldModule.getDirection(vehicle)
    if fx * dx + fz * dz < math.cos(math.rad(L.TURN)) then
        print(string.format("[AD-Exit] %s: ligne droite vers le point %s refusee : pas devant moi", nameOf(vehicle), tostring(candidate.wp.id)))
        return false
    end
    local front = ADTrafficYieldModule.getTrainExtents(vehicle)
    local half = ADTrafficYieldModule.getWidth(vehicle) / 2
    local h = math.atan2(dx, dz)
    for d = front + L.STEP, length, L.STEP do
        local px, pz = x + dx * d, z + dz * d
        local why = nil
        if length - d > L.END and (tooFarOut(px - dz * half, pz + dx * half) or tooFarOut(px + dz * half, pz - dx * half)) then
            why = "hors du champ"
        else
            local py = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, px, 1, pz)
            if traffic:overlapHit(px, py + 2.3, pz, h, half + L.CLEAR, 1.7, L.STEP / 2 + 0.25) then
                why = "obstacle"
            end
        end
        if why ~= nil then
            print(string.format("[AD-Exit] %s: ligne droite vers le point %s refusee : %s en %.0f,%.0f", nameOf(vehicle), tostring(candidate.wp.id), why, px, pz))
            return false
        end
    end
    return true
end

-- bouton Continuer : ce départ-là est voulu, même sous le seuil
local baseContinue = CombineUnloaderMode.continue
function CombineUnloaderMode:continue(...)
    if self.vehicle.ad.continueByPlayer then
        self.vehicle.ad.fpLeaveClicked = true
    end
    return baseContinue(self, ...)
end

local baseToWait = CombineUnloaderMode.setToWaitForCall
function CombineUnloaderMode:setToWaitForCall(...)
    self.vehicle.ad.fpLeaveClicked = nil
    return baseToWait(self, ...)
end

-- remise en marche ou partie rechargée pendant un départ pour vider
local baseResume = ADResumeHeader.resumeUnload
function ADResumeHeader.resumeUnload(mode, value)
    local v = mode.vehicle
    if value == "unload" and not v.ad.fpLeaveClicked then
        local percent = L.below(v)
        local x, y, z = getWorldTranslation(v.components[1].node)
        if percent ~= nil and AutoDrive.checkIsOnField(x, y, z) and ADFieldPark.findHarvester(v, x, z) ~= nil then
            print(string.format("[AD-Vider] %s: remise en marche au champ, remplie a %.0f %% (seuil %.0f %%) : elle attend l'appel, pas de depart pour vider", nameOf(v),
                percent, threshold(v)))
            return false
        end
    end
    return baseResume(mode, value)
end
