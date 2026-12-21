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

-- (02/12) vendangeuse (enjambeur) : le véhicule ou un outil attelé a la coupe de vigne du jeu (spec_vineCutter) ;
-- la machine passe au-dessus du rang (plan de vigne « enjambé », FieldPlanVines.straddle)
function ADFieldWorkMode.isStraddle(vehicle)
    if vehicle == nil then
        return false
    end
    if vehicle.spec_vineCutter ~= nil then
        return true
    end
    if AutoDrive ~= nil and AutoDrive.getAllImplements ~= nil then
        local ok, all = FarmPilotCall(AutoDrive.getAllImplements, vehicle, true)
        for _, o in pairs(ok and all or {}) do
            if type(o) == "table" and o.spec_vineCutter ~= nil then
                return true
            end
        end
    end
    return false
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
        if profile ~= nil and profile.kind == "taille" and profile.vineSide == nil then
            -- (02/12) prétailleuse : côté de l'outil (décalage du profil, repère du tracteur : x > 0 à gauche) ;
            -- droite si l'outil est au milieu
            local ox = tonumber(profile.offsetX) or 0
            profile.vineSide = ox > 0.2 and "left" or "right"
        end
        if profile ~= nil and profile.straddle == nil then
            local ok, st = FarmPilotCall(ADFieldWorkMode.isStraddle, vehicle)
            profile.straddle = ok and st == true or nil
        end
        return profile, why
    end
end

-- [FP-DEBUT arracheuse-plan] arracheuse (automotrice ou attelée) : récolte de racines ; withTank : trémie > 0
local function rootOne(o, withTank)
    if o == nil or o.spec_combine == nil or ADHarvesterBuiltIn == nil or ADHarvesterBuiltIn.isRootHarvester == nil then
        return false
    end
    local okR, root = pcall(ADHarvesterBuiltIn.isRootHarvester, o)
    if not okR or not root then
        return false
    end
    if not withTank then
        return true
    end
    if o.getFillUnitCapacity == nil then
        return false
    end
    return (tonumber(o:getFillUnitCapacity(o.spec_combine.fillUnitIndex or 1)) or 0) > 0
end

function ADFieldWorkMode.isRootHarvester(v, withTank)
    if v == nil then
        return false
    end
    if rootOne(v, withTank) then
        return true
    end
    if v.getAttachedImplements ~= nil then
        for _, imp in ipairs(v:getAttachedImplements() or {}) do
            if imp.object ~= nil and rootOne(imp.object, withTank) then
                return true
            end
        end
    end
    return false
end
-- [FP-FIN arracheuse-plan]

-- réglages du plan : côté de la goulotte (et dans la signature)
local baseSettings = ADFieldWorkMode.makeSettings
function ADFieldWorkMode.makeSettings(fieldNum, slots, entry)
    local s = baseSettings(fieldNum, slots, entry)
    local first = slots ~= nil and slots[1] ~= nil and slots[1].profile or nil
    if first ~= nil and first.straddle == true then
        s.vineStraddle = true
        s.signature = s.signature .. ";enjambeur"
        trace("champ %s : vendangeuse : plan de vigne sur les rangs (roues dans les couloirs)", tostring(fieldNum))
    end
    if first ~= nil and first.vineSide ~= nil then
        s.vineSide = first.vineSide
        s.signature = s.signature .. ";taille=" .. first.vineSide
        trace("champ %s : prétailleuse à %s (décalage %.1f m) : un passage par rang, rang du côté de l'outil", tostring(fieldNum),
            first.vineSide == "right" and "droite" or "gauche", tonumber(first.offsetX) or 0)
    end
    if ADFieldWorkMode.isHarvestProfile(first) then
        local side = first.pipeSide
        if side == nil and slots[1].vehicle ~= nil then
            side = ADFieldWorkMode.pipeSideOf(slots[1].vehicle)
        end
        if side ~= nil then
            s.pipeSide = side
            s.signature = s.signature .. ";goulotte=" .. side
        end
        -- [FP Moissonneuse-2-passes-entree] moissonneuse à coupe attelée : 2 passes d'entrée (arracheuse : inchangée)
        if slots[1].vehicle ~= nil and slots[1].vehicle.spec_combine ~= nil and ADHeaderFlow ~= nil and ADHeaderFlow.attachedHeader ~= nil
            and ADHeaderFlow.attachedHeader(slots[1].vehicle) ~= nil then
            s.headerHarvest = true
        end
        -- [FP-DEBUT arracheuse-plan] arracheuse : entrée en bandes, aperçus cachés ; à trémie : coins en coin droit
        if ADFieldWorkMode.isRootHarvester(slots[1].vehicle, false) then
            s.rootEntry = true
            s.signature = s.signature .. ";arracheuse"
            -- [FP plan-parcours-arracheuse] réglage de départ : ROOT_HEADLANDS tours ; le joueur peut en mettre moins
            if FPPlanPreview ~= nil and tonumber(FPPlanPreview.ROOT_HEADLANDS) ~= nil then
                s.headlandCount = tonumber(FPPlanPreview.ROOT_HEADLANDS)
            end
            s.minHeadlands = nil
            if s.cornerStyle == "auto" and ADFieldWorkMode.isRootHarvester(slots[1].vehicle, true) then
                s.cornerStyle = "droit"
                s.signature = s.signature .. ";coin=droit"
            end
            trace("champ %s : arracheuse : entrée en bandes depuis le bord, coins %s", tostring(fieldNum), tostring(s.cornerStyle))
        end
        -- [FP-FIN arracheuse-plan]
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
    if settings ~= nil and settings.headerHarvest == true then
        input.headerHarvest = true -- [FP Moissonneuse-2-passes-entree]
    end
    if settings ~= nil and settings.rootEntry == true then
        input.rootEntry = true -- [FP arracheuse-plan]
    end
    if settings ~= nil and settings.vineStraddle == true then
        input.vineStraddle = true
    end
    -- (02/12) vigne, traitement (pulvé, outil large au-dessus des rangs) : largeur de travail sans contrôle au couloir,
    -- un passage par couloir ou tous les deux couloirs (FieldPlanVines)
    if settings ~= nil and settings.kind == "traitement" then
        input.vineWide = true
    end
    -- (04/12) vigne : genre de travail pour les réglages propres à la vigne (FPPlan : vineKind ; pulvé à la largeur
    -- de la cuve, 3 temps du travail du sol), sans toucher input.kind (règles de récolte hors vigne)
    if settings ~= nil and type(settings.kind) == "string" then
        input.vineKind = settings.kind
    end
    if settings ~= nil and settings.vineSide ~= nil then
        input.vineSide = settings.vineSide
    end
    return input
end

-- (02/12) vendangeuse : restes de rangs (pleine dans le rang, FieldWorkTaskHarvest.vineDrain) notés dans fpWork,
-- faits un par un à la fin de la part, entrés par le bout déjà récolté (même passage que les fourrières sautées,
-- AutonomousFieldWorkHeadFirst.lua : headSkip + headPass)
local function workOf(key)
    local job = ADFieldWorkMode.jobs ~= nil and ADFieldWorkMode.jobs[key] or nil
    if job ~= nil and job.settings ~= nil then
        return job.settings.fpWork
    end
    if FPPlanStore == nil then
        return nil
    end
    local _, settings = FPPlanStore.get(key)
    return settings ~= nil and settings.fpWork or nil
end

function ADFieldWorkMode.noteVineLeft(ctx, a, b)
    local work = ctx ~= nil and workOf(ctx.key) or nil
    if work == nil or a == nil or b == nil or a > b then
        return
    end
    work.vineLeft = work.vineLeft or {}
    local list = work.vineLeft[ctx.vid] or {}
    work.vineLeft[ctx.vid] = list
    list[#list + 1] = { from = a, to = b }
    trace("plan « %s », part %s : reste de rang points %d à %d noté (%d à faire à la fin)", tostring(ctx.key), tostring(ctx.vid), a, b, #list)
end

local baseOnFinished = ADFieldWorkMode.onFinished
if baseOnFinished ~= nil then
    function ADFieldWorkMode.onFinished(mode, ctx)
        if ctx ~= nil and not ctx.ended and mode.fieldWorkCtx == ctx then
            local work = workOf(ctx.key)
            local list = work ~= nil and work.vineLeft ~= nil and work.vineLeft[ctx.vid] or nil
            local pending = work ~= nil and work.headSkip ~= nil and work.headSkip[ctx.vid] or nil
            if list ~= nil and #list > 0 and (pending == nil or ctx.passTo ~= nil) then
                local pc = table.remove(list, 1)
                work.headSkip = work.headSkip or {}
                work.headPass = work.headPass or {}
                work.headSkip[ctx.vid] = { from = pc.from, to = pc.to }
                work.headPass[ctx.vid] = true
                ADFieldWorkMode.endTask(mode, ctx)
                trace("plan « %s », part %s : vendangeuse : reste de rang (points %d à %d) fait maintenant, %d autre(s) ensuite",
                    tostring(ctx.key), tostring(ctx.vid), pc.from, pc.to, #list)
                local nctx = { fieldId = ctx.fieldId, fieldNum = ctx.fieldNum, field = ctx.field, profile = ctx.profile, uid = ctx.uid, key = ctx.key,
                    vid = ctx.vid, ready = true, slot = ctx.slot, teamSize = ctx.teamSize, why = "reste de rang", startIndex = pc.from }
                mode.fieldWorkCtx = nctx
                ADFieldWorkMode.startWork(mode)
                return
            end
        end
        return baseOnFinished(mode, ctx)
    end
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
