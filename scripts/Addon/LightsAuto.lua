-- ============================================================================================================
-- FarmPilot : LightsAuto.lua
-- Feux du véhicule pendant que FarmPilot conduit : feux de travail selon le travail réellement en cours, feux de
-- route / feux de croisement selon les véhicules devant.
-- 25/11/2026
--
-- Avant : les feux de travail s'allumaient la nuit dès que le jeu disait « dans le champ » (getIsOnField, sol sous
-- les roues) ou à portée d'un point de chargement : une route qui longe un champ, ou l'approche d'un silo, suffisait.
--
-- Règles :
--  1. Jour : FarmPilot n'allume aucun feu (les feux de jour du véhicule restent gérés par le jeu, moteur allumé).
--  2. Nuit, feux de travail seulement quand on travaille :
--     - plan du champ (mode Autonome, tâche du plan) : pendant le travail (rang, manœuvre, recul, outil, obstacle,
--       attente au champ…), jamais pendant l'approche, le chemin jusqu'au champ ni après la fin ;
--     - Courseplay au volant : rien ici (Courseplay gère ses feux) ; FarmPilot qui conduit jusqu'au champ : jamais ;
--     - bennes (Décharger moissonneuse) : seulement dans le champ de la machine qu'elles servent ;
--     - Charger et livrer, Charger, Livrer : seulement à l'arrêt au point de chargement / déchargement ;
--     - tassage, chargeur, méthaniseur : comme avant (silo couloir, point de chargement).
--  3. Nuit, hors travail (la route) : feux de croisement ; avec le réglage « Feux de route automatiques », feux de
--     route, et retour en croisement dès qu'un véhicule moteur allumé (tracteur, camion, avec ce qu'il tire) ou une
--     voiture de la circulation est dans le cône devant sur CONE_LENGTH m ; feux de route remis HOLD_MS après que la voie est libre. Pas en marche arrière.
--  4. Journal [FP-Feux] (traces privées) à chaque changement.
--  5. Marche arrière : warning sur la route et à la ferme, jamais au champ (FPLightsAuto.inField, lu par
--     Specialization.lua avant d'allumer les feux de détresse).
--
-- Types de feux du jeu (lightTypes des véhicules) : 0 croisement, 1 travail arrière, 2 travail avant, 3 feux de route.
--
-- Branché par : Specialization.lua (AutoDrive:updateAutoDriveLights, une ligne à la place de updateAutomaticLights).
-- ============================================================================================================

FPLightsAuto = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPLightsAuto.HIGH_BEAM_BIT = 2 ^ (Lights ~= nil and Lights.LIGHT_TYPE_HIGHBEAM or 3) -- type de feu 3 (feux de route)
FPLightsAuto.CONE = {                   -- boîtes du cône devant : début, fin (m devant), demi-largeur (m)
    { 0, 50, 6 },
    { 50, 100, 10 },
    { 100, 150, 14 }
}
FPLightsAuto.CONE_LENGTH = 150          -- m
FPLightsAuto.SCAN_MS = 500              -- ms entre deux regards devant
FPLightsAuto.HOLD_MS = 2000             -- ms de voie libre avant de remettre les feux de route
FPLightsAuto.STOP_KMH = 2               -- km/h : « à l'arrêt » au point de chargement
FPLightsAuto.FIELD_MS = 250             -- ms entre deux lectures « au champ » pendant une marche arrière
-- états de la tâche du plan où l'on travaille (FieldWorkTask:getState)
FPLightsAuto.PLAN_WORK = {
    rang = true, manoeuvre = true, recul = true, liaison = true, outil = true, obstacle = true,
    obstacle_demi_tour = true, bloque = true, pause = true, carburant = true, vide = true, fin = true
}
FPLightsAuto.MASK = CollisionFlag ~= nil and (CollisionFlag.VEHICLE + CollisionFlag.TRAFFIC_VEHICLE) or nil

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function trace(vehicle, fmt, ...)
    if ADTraces ~= nil then -- traces privées, voir FarmPilotTraces.lua
        local name = vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil and vehicle.ad.stateModule:getName() or "?"
        ADTraces.log("[FP-Feux] %s : " .. fmt, tostring(name), ...)
    end
end

local function speedKmh(vehicle)
    return math.abs((vehicle.lastSpeedReal or 0) * 3600)
end

local function hasBit(mask, bit)
    return math.floor(mask / bit) % 2 == 1
end

local function fieldIdOf(object)
    if object == nil or object.components == nil or object.components[1] == nil then
        return nil
    end
    if ADUnloaderOtherField == nil or ADUnloaderOtherField.fieldIdAt == nil then
        return nil
    end
    local x, y, z = getWorldTranslation(object.components[1].node)
    if not AutoDrive.checkIsOnField(x, y, z) then
        return nil
    end
    return ADUnloaderOtherField.fieldIdAt(x, z)
end

-- ------------------------------------------------------------------------------------------------------------
-- Travail en cours ? (true / false ; nil = garder l'ancien calcul)
-- ------------------------------------------------------------------------------------------------------------
-- legacy = ancien calcul d'AutoDrive (champ, point de chargement, silo couloir)
function FPLightsAuto.isWorking(vehicle, legacy, inRange)
    local stateModule = vehicle.ad.stateModule
    local mode = stateModule.getCurrentMode ~= nil and stateModule:getCurrentMode() or nil
    local modeId = stateModule.getMode ~= nil and stateModule:getMode() or nil

    -- plan du champ
    if mode ~= nil and mode.fieldWorkStage == "work" and mode.fieldWorkTask ~= nil then
        local task = mode.fieldWorkTask
        local state = task.getState ~= nil and task:getState() or task.state
        -- (25/11 soir) après la première baisse de l'outil, tout le plan est du travail : la liaison entre deux
        -- rangs passe aussi par « chemin » / « approche » (rang 7 → point 307, champ 13)
        if task.stats ~= nil and (task.stats.lowers or 0) > 0 then
            return state ~= "fini", "plan " .. tostring(state)
        end
        return FPLightsAuto.PLAN_WORK[state] == true, "plan " .. tostring(state)
    end

    if modeId == AutoDrive.MODE_AUTONOMOUS or modeId == AutoDrive.MODE_DRIVETO then
        return false, "route"
    end

    -- bennes : dans le champ de la machine servie
    if modeId == AutoDrive.MODE_UNLOAD then
        local combine = mode ~= nil and mode.combine or nil
        if combine == nil then
            return false, "benne sans machine"
        end
        local myField = fieldIdOf(vehicle)
        local inField = myField ~= nil and myField == fieldIdOf(combine)
        return inField, inField and "benne champ de la machine" or "benne hors du champ de la machine"
    end

    -- Charger et livrer, Charger, Livrer : à l'arrêt au point
    if modeId == AutoDrive.MODE_PICKUPANDDELIVER or modeId == AutoDrive.MODE_LOAD or modeId == AutoDrive.MODE_DELIVERTO then
        local atPoint = inRange == true and speedKmh(vehicle) < FPLightsAuto.STOP_KMH
        return atPoint, atPoint and "arrêt au point" or "route"
    end

    return legacy, "comme avant"
end

-- ------------------------------------------------------------------------------------------------------------
-- Au champ ? (pas de warning en marche arrière)
-- ------------------------------------------------------------------------------------------------------------
-- vrai si le plan du champ est en plein travail (une manœuvre peut sortir un peu du champ), ou si le véhicule ou un
-- élément attelé a le sol d'un champ sous lui. Rend aussi la raison, pour le journal.
local function readInField(vehicle)
    local stateModule = vehicle.ad.stateModule
    local mode = stateModule ~= nil and stateModule.getCurrentMode ~= nil and stateModule:getCurrentMode() or nil
    if mode ~= nil and mode.fieldWorkStage == "work" and mode.fieldWorkTask ~= nil then
        local task = mode.fieldWorkTask
        local state = task.getState ~= nil and task:getState() or task.state
        local lowered = task.stats ~= nil and (task.stats.lowers or 0) > 0
        if state ~= "fini" and state ~= "carburant" and (lowered or FPLightsAuto.PLAN_WORK[state] == true) then
            return true, "plan " .. tostring(state)
        end
    end
    if vehicle.getIsOnField ~= nil and vehicle:getIsOnField() then
        return true, "sol du champ"
    end
    local root = vehicle.rootVehicle or vehicle
    for _, child in pairs(root.childVehicles or {}) do
        if child ~= vehicle and child.getIsOnField ~= nil and child:getIsOnField() then
            return true, "attelage au champ"
        end
    end
    return false, "hors du champ"
end

function FPLightsAuto.inField(vehicle)
    local ad = vehicle.ad
    local now = g_time or 0
    if ad.fpInFieldAt == nil or now >= ad.fpInFieldAt or now < ad.fpInFieldAt - FPLightsAuto.FIELD_MS then
        ad.fpInField, ad.fpInFieldWhy = readInField(vehicle)
        ad.fpInFieldAt = now + FPLightsAuto.FIELD_MS
    end
    return ad.fpInField, ad.fpInFieldWhy
end

-- ------------------------------------------------------------------------------------------------------------
-- Véhicule dans le cône devant ? (regard toutes les SCAN_MS, réponse de la physique à l'image suivante)
-- ------------------------------------------------------------------------------------------------------------
function FPLightsAuto:overlapCallback(node)
    local object = g_currentMission.nodeToObject[node]
    if object == nil then
        local parent = getParent(node)
        object = parent ~= nil and g_currentMission.nodeToObject[parent] or nil
    end
    if object == nil then
        self.fpLightsSeen = "circulation" -- voiture de la circulation du jeu
        return false
    end
    -- (25/11 soir) seulement un véhicule moteur allumé, ou ce qu'il tire : barrière, remorque garée, tracteur
    -- arrêté moteur coupé ignorés
    if object.getRootVehicle == nil then
        return true
    end
    local root = object:getRootVehicle()
    if root == nil or root == self.fpLightsOwn or root.spec_motorized == nil then
        return true
    end
    if root.getIsMotorStarted ~= nil and not root:getIsMotorStarted() then
        return true
    end
    self.fpLightsSeen = object.getName ~= nil and object:getName() or tostring(object.id)
    return false
end

local function scanAhead(vehicle, data)
    local node = vehicle.components[1].node
    local x, y, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    if AutoDrive.isReverseDriving ~= nil and AutoDrive.isReverseDriving(vehicle) then
        dx, dz = -dx, -dz
    end
    local ry = math.atan2(dx, dz)
    data.fpLightsOwn = vehicle:getRootVehicle()
    for _, box in ipairs(FPLightsAuto.CONE) do
        local mid = (box[1] + box[2]) / 2
        local bx, bz = x + dx * mid, z + dz * mid
        local by = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, bx, 0, bz) + 2
        overlapBox(bx, by, bz, 0, ry, 0, box[3], 2.5, (box[2] - box[1]) / 2, "overlapCallback", data, FPLightsAuto.MASK, true, true, true, true)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Feux de route ou de croisement (sur la route, de nuit)
-- ------------------------------------------------------------------------------------------------------------
local function wantHighBeam(vehicle, now)
    local ad = vehicle.ad
    local data = ad.fpLights
    if data == nil then
        data = setmetatable({ nextScan = 0, freeSince = nil, high = false }, { __index = FPLightsAuto })
        ad.fpLights = data
    end
    if FPLightsAuto.MASK == nil or not AutoDrive.getSetting("useHighBeamAuto", vehicle) then
        return false
    end
    local reverse = ((vehicle.lastSpeedReal or 0) * (vehicle.movingDirection or 0)) < 0
    if reverse ~= (AutoDrive.isReverseDriving ~= nil and AutoDrive.isReverseDriving(vehicle) or false) then
        return false -- marche arrière
    end

    if now >= data.nextScan then
        -- réponse du regard précédent
        if data.scanned then
            if data.fpLightsSeen ~= nil then
                if data.high or data.freeSince ~= nil then
                    trace(vehicle, "croisement, véhicule devant (%s)", tostring(data.fpLightsSeen))
                end
                data.freeSince = nil
                data.high = false
            elseif data.freeSince == nil then
                data.freeSince = now
            end
        end
        data.fpLightsSeen = nil
        data.scanned = true
        data.nextScan = now + FPLightsAuto.SCAN_MS
        scanAhead(vehicle, data)
    end
    if not data.high and data.freeSince ~= nil and now - data.freeSince >= FPLightsAuto.HOLD_MS then
        data.high = true
        trace(vehicle, "feux de route, voie libre sur %d m", FPLightsAuto.CONE_LENGTH)
    end
    return data.high
end

-- ------------------------------------------------------------------------------------------------------------
-- Appel principal (à la place de vehicle:updateAutomaticLights)
-- ------------------------------------------------------------------------------------------------------------
-- legacy = ancien « travail » d'AutoDrive ; inRange = à portée d'un point de chargement / déchargement
function FPLightsAuto.update(vehicle, legacy, inRange)
    local spec = vehicle.spec_lights
    local night = not g_currentMission.environment.isSunOn
    local ad = vehicle.ad
    local now = g_time or 0
    -- travail relu toutes les SCAN_MS (petits PC : recherche du champ des bennes)
    local working, why = ad.fpLightsWorking, ad.fpLightsWhy
    if ad.fpLightsWorkAt == nil or now >= ad.fpLightsWorkAt or now < ad.fpLightsWorkAt - FPLightsAuto.SCAN_MS then
        local ok
        ok, working, why = pcall(FPLightsAuto.isWorking, vehicle, legacy, inRange)
        if not ok then
            working, why = legacy, "erreur " .. tostring(working)
        end
        ad.fpLightsWorking, ad.fpLightsWhy, ad.fpLightsWorkAt = working, why, now + FPLightsAuto.SCAN_MS
    end
    if not night then
        working, why = false, "jour"
    end

    local key = tostring(night) .. tostring(working)
    if ad.fpLightsKey ~= key then
        ad.fpLightsKey = key
        if night then
            trace(vehicle, "nuit, feux de travail %s (%s)", working and "allumés" or "éteints", tostring(why))
        else
            trace(vehicle, "jour : aucun feu allumé par FarmPilot")
        end
    end

    local high = false
    if night and not working then
        high = wantHighBeam(vehicle, g_time or 0)
    elseif ad.fpLights ~= nil then
        ad.fpLights.high = false
        ad.fpLights.freeSince = nil
        ad.fpLights.scanned = false
    end

    -- masque des feux automatiques du véhicule (Lights:updateAutomaticLights du jeu, lights.states.automaticState)
    if not high or spec == nil or spec.automaticLightsTypesMask == nil then
        if high and not ad.fpLightsNoMask then
            ad.fpLightsNoMask = true
            trace(vehicle, "pas de masque automaticLightsTypesMask : feux de route automatiques impossibles")
        end
        vehicle:updateAutomaticLights(night, working)
        return
    end
    local mask = spec.automaticLightsTypesMask
    if not hasBit(mask, FPLightsAuto.HIGH_BEAM_BIT) then
        mask = mask + FPLightsAuto.HIGH_BEAM_BIT
    end
    if mask ~= spec.lightsTypesMask then
        vehicle:setLightsTypesMask(mask)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- FarmPilot s'arrête : feux de route remis en croisement (le joueur reprend la main)
-- ------------------------------------------------------------------------------------------------------------
function FPLightsAuto.stop(vehicle)
    local ad = vehicle.ad
    local spec = vehicle.spec_lights
    if ad == nil or ad.fpLights == nil then
        return
    end
    if ad.fpLights.high and spec ~= nil and vehicle.setLightsTypesMask ~= nil and hasBit(spec.lightsTypesMask or 0, FPLightsAuto.HIGH_BEAM_BIT) then
        vehicle:setLightsTypesMask(spec.lightsTypesMask - FPLightsAuto.HIGH_BEAM_BIT)
        trace(vehicle, "arrêt de FarmPilot : feux de route éteints")
    end
    ad.fpLights = nil
    ad.fpLightsKey = nil
    ad.fpLightsWorkAt = nil
end
