-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkHarvest.lua
-- Mode Autonome, RÉCOLTE avec notre plan : moissonneuse et récolteuses (pommes de terre, betteraves…), jamais
-- l'ensileuse (logique à part). 17/11/2026
--
-- Règles :
-- - Outils concernés : FPToolProfile kind « recolte » AVEC entrySquare (moissonneuse / récolteuse ; l'ensileuse a
--   entrySquare = false et reste comme avant : Courseplay, attente ou ouvrier du jeu). Les kinds du profil d'outil
--   ne sont pas changés ici : ADFieldWorkMode.KINDS reçoit « recolte », puis le filtre entrySquare écarte le reste.
-- - Même déroulé que les autres outils (AutonomousFieldWork.lua) : source du parcours (Courseplay = tout comme
--   avant), plan rangé ou calculé, FieldWorkTask, reprise EXACTE au rechargement (étape « fieldwork »), bouton
--   Marche/Arrêt, plein de carburant.
-- - Plan : fourrières d'abord puis les lignes, entrée par l'extérieur coupe baissée, carré de 20 × 20 m récolté à
--   l'entrée (profil : headlandFirst, entrySquare ; FieldPlanOrder.lua) ; côté de la goulotte lu sur la machine
--   (AutoDrive.getPipeSide) et donné au plan (input.pipeSide : FieldPlanHarvest.lua), aussi dans la signature
--   des réglages (plan rangé repris seulement pour le même côté).
-- - Pendant le travail : trémie, goulotte, arrêts des bennes (Tasks/FieldWorkTaskHarvest.lua) ; ce que les bennes
--   lisent de la machine (Modes/CombineUnloaderModeFpPlan.lua).
-- - Fin de champ : celle de tous les outils (ADFieldWorkMode.finishField : FarmPilot arrêté puis
--   AutoDrive.onCpFinished) : ADHarvestManager.onFieldFinished (vidée d'abord par ses bennes si la trémie n'est pas
--   vide, puis départ des bennes), champ suivant, sinon repose de la coupe (ADHeaderFlow : attend la trémie vide)
--   puis place. Rien de neuf ici : la chaîne est celle de Courseplay.
-- - Pas de surveillance de cuve « vide » (semoir, pulvé) pour la récolte.
-- - Traces privées « [FP-Plan] ».
--
-- Branché par : enveloppes posées au chargement de ce fichier sur ADFieldWorkMode.soilProfile, makeSettings,
-- makeInput, watchTank et FPToolProfile.read (côté de la goulotte). Chargé par register.lua après
-- AutonomousFieldWorkManure.lua.
-- ============================================================================================================

local trace = ADFieldWorkMode.trace

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.KINDS.recolte = true -- filtré : moissonneuse / récolteuse seulement (entrySquare)

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.isHarvestProfile(profile)
    return type(profile) == "table" and profile.kind == "recolte" and profile.entrySquare == true
end

-- côté de la goulotte de la machine qui récolte (le véhicule ou la récolteuse attelée) : "left" / "right" / nil
function ADFieldWorkMode.pipeSideOf(vehicle)
    if vehicle == nil or AutoDrive == nil or AutoDrive.getPipeSide == nil then
        return nil
    end
    local h = nil
    if vehicle.spec_combine ~= nil then
        h = vehicle
    elseif AutoDrive.getAllImplements ~= nil then
        local ok, all = FarmPilotCall(AutoDrive.getAllImplements, vehicle, true)
        for _, o in pairs(ok and all or {}) do
            if type(o) == "table" and o.spec_combine ~= nil then
                h = o
                break
            end
        end
    end
    if h == nil then
        return nil
    end
    local ok, side = FarmPilotCall(AutoDrive.getPipeSide, h)
    if not ok or side == nil then
        return nil
    end
    return side == AutoDrive.CHASEPOS_RIGHT and "right" or "left"
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
-- profil d'outil : « recolte » seulement pour une machine à trémie (jamais l'ensileuse)
local baseSoil = ADFieldWorkMode.soilProfile
function ADFieldWorkMode.soilProfile(vehicle)
    local profile = baseSoil(vehicle)
    if profile ~= nil and profile.kind == "recolte" and profile.entrySquare ~= true then
        return nil
    end
    return profile
end

-- côté de la goulotte ajouté au profil d'outil (aperçu fpPlan et mode Autonome)
if FPToolProfile ~= nil and FPToolProfile.read ~= nil then
    local baseRead = FPToolProfile.read
    function FPToolProfile.read(vehicle)
        local profile, why = baseRead(vehicle)
        if ADFieldWorkMode.isHarvestProfile(profile) and profile.pipeSide == nil then
            local ok, side = FarmPilotCall(ADFieldWorkMode.pipeSideOf, vehicle)
            profile.pipeSide = ok and side or nil
        end
        return profile, why
    end
end

-- réglages du plan : côté de la goulotte (et dans la signature)
local baseSettings = ADFieldWorkMode.makeSettings
function ADFieldWorkMode.makeSettings(fieldNum, slots, entry)
    local s = baseSettings(fieldNum, slots, entry)
    local first = slots ~= nil and slots[1] ~= nil and slots[1].profile or nil
    if ADFieldWorkMode.isHarvestProfile(first) then
        local side = first.pipeSide
        if side == nil and slots[1].vehicle ~= nil then
            side = ADFieldWorkMode.pipeSideOf(slots[1].vehicle)
        end
        if side ~= nil then
            s.pipeSide = side
            s.signature = s.signature .. ";goulotte=" .. side
        end
        trace("champ %s : récolte, goulotte à %s : fourrières et lignes conduites goulotte vers le récolté, carré d'entrée %s",
            tostring(fieldNum), side == "right" and "droite" or (side == "left" and "gauche" or "? (gauche supposée)"),
            s.entrySquare and "oui" or "non")
    end
    return s
end

local baseInput = ADFieldWorkMode.makeInput
function ADFieldWorkMode.makeInput(boundary, settings, outside)
    local input = baseInput(boundary, settings, outside)
    if settings ~= nil and settings.pipeSide ~= nil then
        input.pipeSide = settings.pipeSide
    end
    return input
end

-- pas de cuve « vide » à surveiller pour la récolte
local baseWatch = ADFieldWorkMode.watchTank
if baseWatch ~= nil then
    function ADFieldWorkMode.watchTank(ctx, task, dt)
        if ctx ~= nil and ctx.profile ~= nil and ctx.profile.kind == "recolte" then
            return
        end
        return baseWatch(ctx, task, dt)
    end
end
