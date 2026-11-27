-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkChopper.lua
-- Mode Autonome, ENSILEUSE avec notre plan : culture debout avec un bec (maïs, plante entière…). Logique à part
-- de la moissonneuse (AutonomousFieldWorkHarvest.lua). 17/11/2026
--
-- Règles :
-- - Outils concernés : FPToolProfile kind « recolte » SANS carré d'entrée (FPToolProfile.kindOf : ensileuse), avec
--   un bec. Ensileuse avec pick-up sur des andains (herbe, luzerne…) : pas un plan de champ, elle reste comme avant
--   (Courseplay, attente ou ouvrier du jeu). Pick-up = une pièce avec la spécialisation « pickup », ou une coupe
--   qui ne prend que des herbes (PICKUP_FRUITS).
-- - Même déroulé que les autres outils (AutonomousFieldWork.lua) : source du parcours (Courseplay = tout comme
--   avant), plan rangé ou calculé, FieldWorkTask, reprise EXACTE au rechargement (étape « fieldwork »), bouton
--   Marche/Arrêt, plein de carburant.
-- - Plan : fourrières d'abord puis les lignes, entrée par l'extérieur bec baissé, PAS de carré d'entrée (décidé :
--   pas pour l'ensileuse) ; côté de la goulotte = côté où roule la benne : réglage « Côté de poursuite » de
--   l'ensileuse s'il est à gauche ou à droite, sinon à droite (place de la benne à droite de l'ensileuse, côté coupé,
--   comme le demi-tour de bout de rang des bennes) ; donné au plan (input.pipeSide : FieldPlanHarvest.lua, mêmes
--   fourrières goulotte vers l'extérieur et lignes « en circuit » goulotte vers le récolté) et à la signature des
--   réglages (plan rangé repris seulement pour le même côté).
-- - Pendant le travail : pas de trémie, arrêt sans benne, ralenti au changement de benne (Tasks/FieldWorkTaskChopper.lua) ;
--   ce que les bennes lisent de l'ensileuse (Modes/CombineUnloaderModeChopperFpPlan.lua).
-- - Fin de champ : celle de tous les outils (ADFieldWorkMode.finishField : FarmPilot arrêté puis
--   AutoDrive.onCpFinished : champ suivant, sinon place) ; les bennes d'ensileuse suivent leurs règles d'avant
--   (fin de chantier HarvestManagerChopperJob.lua, suivi au champ suivant, jamais renvoyées au point de prise :
--   AutonomousHarvesterUnloaders.lua).
-- - Pas de surveillance de cuve « vide » (enveloppe de la récolte, kind « recolte »).
-- - Traces privées « [FP-Plan] ».
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FPToolProfile.read (marque ensileuse, pick-up,
-- côté de la goulotte), ADFieldWorkMode.soilProfile, makeSettings et makeInput (18/11 : input.chopper). Chargé par register.lua après
-- AutonomousFieldWorkHarvest.lua.
-- ============================================================================================================

local trace = ADFieldWorkMode.trace

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.CHOPPER_DEFAULT_SIDE = "right" -- côté de la benne sans réglage « Côté de poursuite »
ADFieldWorkMode.PICKUP_FRUITS = { GRASS = true, MEADOW = true, ALFALFA = true, CLOVER = true, DRYGRASS = true }

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.isChopperProfile(profile)
    return type(profile) == "table" and profile.kind == "recolte" and profile.entrySquare ~= true and profile.chopper == true
        and profile.pickup ~= true
end

-- le véhicule et ses outils attelés
local function objectsOf(vehicle)
    local list = { vehicle }
    if AutoDrive ~= nil and AutoDrive.getAllImplements ~= nil then
        local ok, all = FarmPilotCall(AutoDrive.getAllImplements, vehicle, true)
        for _, o in pairs(ok and all or {}) do
            if type(o) == "table" and o ~= vehicle then
                list[#list + 1] = o
            end
        end
    end
    return list
end

local function fruitName(index)
    if g_fruitTypeManager == nil or g_fruitTypeManager.getFruitTypeByIndex == nil then
        return nil
    end
    local ok, fruit = FarmPilotCall(g_fruitTypeManager.getFruitTypeByIndex, g_fruitTypeManager, index)
    return ok and type(fruit) == "table" and fruit.name ~= nil and string.upper(tostring(fruit.name)) or nil
end

-- coupe qui ne prend que des herbes (ramassage d'andains)
local function grassOnlyCutter(o)
    local spec = o.spec_cutter
    local list = spec ~= nil and spec.fruitTypes or nil
    if type(list) ~= "table" then
        return false
    end
    local n = 0
    for _, idx in pairs(list) do
        local name = fruitName(idx)
        if name == nil or not ADFieldWorkMode.PICKUP_FRUITS[name] then
            return false
        end
        n = n + 1
    end
    return n > 0
end

-- « pickup » (andains), « bec » (culture debout) ou nil (pas d'ensileuse lisible)
function ADFieldWorkMode.chopperHeader(vehicle)
    local objects = objectsOf(vehicle)
    local hasCutter = false
    for _, o in ipairs(objects) do
        if o.spec_pickup ~= nil then
            return "pickup"
        end
        if o.spec_cutter ~= nil then
            hasCutter = true
            if grassOnlyCutter(o) then
                return "pickup"
            end
        end
    end
    return hasCutter and "bec" or nil
end

-- l'ensileuse (le véhicule ou la machine attelée)
local function chopperOf(vehicle)
    for _, o in ipairs(objectsOf(vehicle)) do
        if o.spec_combine ~= nil then
            return o
        end
    end
    return nil
end

-- côté de la goulotte (où roule la benne) : "left" / "right"
function ADFieldWorkMode.chopperSide(vehicle)
    local h = chopperOf(vehicle) or vehicle
    if AutoDrive ~= nil and AutoDrive.getSetting ~= nil and AutoDrive.CHASEPOS_LEFT ~= nil then
        local ok, s = FarmPilotCall(AutoDrive.getSetting, "chaseSide", h)
        if ok and s == AutoDrive.CHASEPOS_LEFT then
            return "left", "réglage « Côté de poursuite »"
        elseif ok and s == AutoDrive.CHASEPOS_RIGHT then
            return "right", "réglage « Côté de poursuite »"
        end
    end
    return ADFieldWorkMode.CHOPPER_DEFAULT_SIDE, "par défaut"
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
-- profil d'outil : ensileuse marquée (chopper), pick-up, côté de la goulotte (aperçu fpPlan et mode Autonome)
if FPToolProfile ~= nil and FPToolProfile.read ~= nil then
    local baseRead = FPToolProfile.read
    function FPToolProfile.read(vehicle)
        local profile, why = baseRead(vehicle)
        if type(profile) == "table" and profile.kind == "recolte" and profile.entrySquare ~= true and profile.chopper == nil then
            profile.chopper = true
            local ok, header = FarmPilotCall(ADFieldWorkMode.chopperHeader, vehicle)
            profile.pickup = ok and header == "pickup" or false
            if not profile.pickup and profile.pipeSide == nil then
                local okS, side, from = FarmPilotCall(ADFieldWorkMode.chopperSide, vehicle)
                profile.pipeSide = okS and side or ADFieldWorkMode.CHOPPER_DEFAULT_SIDE
                profile.pipeSideFrom = okS and from or "par défaut"
            end
            trace("outil %s : ensileuse %s%s", tostring(profile.toolId), profile.pickup and "avec pick-up (andains : pas de plan, comme avant)"
                or "avec bec (plan FarmPilot possible)", profile.pipeSide ~= nil and (", goulotte à " .. (profile.pipeSide == "left" and "gauche" or "droite")
                .. " (" .. tostring(profile.pipeSideFrom) .. ")") or "")
        end
        return profile, why
    end
end

-- profil concerné : en plus des autres, l'ensileuse avec bec (la moissonneuse est filtrée à part)
local baseSoil = ADFieldWorkMode.soilProfile
function ADFieldWorkMode.soilProfile(vehicle)
    local profile = baseSoil(vehicle)
    if profile ~= nil then
        return profile
    end
    local ok, p = FarmPilotCall(FPToolProfile.read, vehicle)
    if ok and ADFieldWorkMode.isChopperProfile(p) then
        return p
    end
    return nil
end

-- réglages du plan : côté de la goulotte (et dans la signature), pas de carré d'entrée
local baseSettings = ADFieldWorkMode.makeSettings
function ADFieldWorkMode.makeSettings(fieldNum, slots, entry, ...)
    local s = baseSettings(fieldNum, slots, entry, ...)
    local first = slots ~= nil and slots[1] ~= nil and slots[1].profile or nil
    if s ~= nil and ADFieldWorkMode.isChopperProfile(first) then
        local side = first.pipeSide or ADFieldWorkMode.CHOPPER_DEFAULT_SIDE
        s.pipeSide = side
        s.entrySquare = false
        s.chopper = true -- (18/11) coins de fourrière de l'ensileuse (FieldPlanChopperCorner.lua)
        s.signature = tostring(s.signature) .. ";ensileuse;goulotte=" .. side
        trace("champ %s : ensileuse avec bec, goulotte à %s : fourrières puis lignes, benne côté récolté, pas de carré d'entrée",
            tostring(fieldNum), side == "left" and "gauche" or "droite")
    end
    return s
end

-- (18/11) entrée du générateur : ensileuse marquée (coins à elle : bec au ras du bord, trois temps, reprise une
-- largeur plus loin, FieldPlanChopperCorner.lua)
local baseInput = ADFieldWorkMode.makeInput
if baseInput ~= nil then
    function ADFieldWorkMode.makeInput(boundary, settings, ...)
        local input = baseInput(boundary, settings, ...)
        if type(input) == "table" and settings ~= nil and settings.chopper == true then
            input.chopper = true
        end
        return input
    end
end

return ADFieldWorkMode
