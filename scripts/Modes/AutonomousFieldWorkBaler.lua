-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkBaler.lua
-- Mode Autonome, presse sur le plan de la moissonneuse (19/11/2026).
--
-- Règles :
-- - Champ qui a un plan FarmPilot de moissonneuse (plan rangé « recolte », trémie) : la presse suit les MÊMES lignes
--   (même angle, même largeur, mêmes fourrières, même débord, même sens) avec le suivi de plan des autres outils
--   (FieldWorkTask) ; seuls les virages sont ceux de la presse (rayon de l'attelage). Le plan de la presse est
--   rangé à part et rejoué tel quel ensuite (pas de recalcul).
-- - Pas de plan de moissonneuse sur le champ : recherche des andains comme avant (AutonomousWindrow.lua).
-- - Presse toujours sur le plan FarmPilot (jamais Courseplay), quel que soit le réglage « Source du parcours ».
-- - Outil : la presse est conduite par ADBalerControl (BalerControl.lua) : mise au travail, pick-up baissé sur les
--   rangs et les fourrières, relevé dans les virages, vitesse de la presse, arrêt sur place tant que la presse le
--   demande (balle en sortie, enrubannage).
-- - Plus de ficelle / filet : la « cuve vide » du plan (AutonomousFieldWorkTank.lua) -> recharge de la presse
--   (AutonomousMode.onCpEmpty -> ADBalerManager), retour et reprise au point retenu.
-- - Champ fini : fin de champ de la presse (ADWindrowMode.finishField : balle posée, repli, champ suivant).
--
-- Branché par : enveloppes posées au chargement de ce fichier (FPToolProfile.kindOf, ADFieldWorkMode.soilProfile,
-- .sourceSetting, .arrive, .makeSettings, .makeInput, .tankEmpty, .wrapTask, .endTask, .finishField,
-- ADWindrowMode.onArrival, .backToWork, FieldWorkTaskGame : outil). Chargé par register.lua après
-- AutonomousFieldWorkChopper.lua.
-- ============================================================================================================

local function trace(fmt, ...)
    ADFieldWorkMode.trace(fmt, ...)
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.KINDS.presse = true
if FPToolProfile ~= nil and FPToolProfile.KIND_DEFAULTS ~= nil and FPToolProfile.WORK_SPECS ~= nil then
    FPToolProfile.KIND_DEFAULTS.presse = { headlandFirst = true }
    local present = false
    for _, s in ipairs(FPToolProfile.WORK_SPECS) do
        present = present or s == "spec_baler"
    end
    if not present then
        table.insert(FPToolProfile.WORK_SPECS, "spec_baler")
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Plan de moissonneuse du champ
-- ------------------------------------------------------------------------------------------------------------
-- numéro du champ où se trouve le véhicule (sans lire le contour)
function ADFieldWorkMode.balerFieldNum(vehicle)
    if ADAutonomousManager ~= nil and ADAutonomousManager.nearField ~= nil and FieldPointGenerator ~= nil then
        local ok, f = FarmPilotCall(ADAutonomousManager.nearField, vehicle)
        if ok and f ~= nil then
            return ADAutonomousManager.fieldNumber(f)
        end
    end
    if FPPlanPreview ~= nil and FPPlanPreview.fieldUnder ~= nil then
        local ok, _, num = FarmPilotCall(FPPlanPreview.fieldUnder, vehicle)
        return ok and num or nil
    end
    return nil
end

-- entrée rangée du plan de moissonneuse (trémie) de ce champ, ou nil
function ADFieldWorkMode.combinePlanFor(fieldId)
    if fieldId == nil or FPPlanStore == nil then
        return nil
    end
    local best = nil
    for key, e in pairs(FPPlanStore.entries) do
        local s = e.settings
        if e.plan ~= nil and s ~= nil and tostring(s.fieldId) == tostring(fieldId) and s.kind == "recolte" and s.entrySquare == true
            and type(s.vehicles) == "table" and s.vehicles[1] ~= nil and (best == nil or key < best.key) then
            best = e
        end
    end
    return best
end

-- presse attelée (celle de la recherche d'andains)
local function balerOf(vehicle)
    if ADWindrowMode == nil or ADWindrowMode.balerOf == nil or vehicle == nil then
        return nil
    end
    return ADWindrowMode.balerOf(vehicle)
end

-- ------------------------------------------------------------------------------------------------------------
-- Profil : « presse », largeur de la moissonneuse quand son plan existe, sinon rien (recherche d'andains)
-- ------------------------------------------------------------------------------------------------------------
if FPToolProfile ~= nil and FPToolProfile.kindOf ~= nil then
    local baseKind = FPToolProfile.kindOf
    function FPToolProfile.kindOf(objects, ...)
        for _, o in ipairs(objects or {}) do
            if o.spec_baler ~= nil then
                return "presse", false, false, "presse a balles"
            end
        end
        return baseKind(objects, ...)
    end
end

local baseSoil = ADFieldWorkMode.soilProfile
function ADFieldWorkMode.soilProfile(vehicle)
    local profile = baseSoil(vehicle)
    if profile == nil or profile.kind ~= "presse" then
        return profile
    end
    local e = ADFieldWorkMode.combinePlanFor(ADFieldWorkMode.balerFieldNum(vehicle))
    if e == nil then
        return nil
    end
    local cv = e.settings.vehicles[1]
    profile.pickupWidth = profile.pickupWidth or profile.width
    profile.width = tonumber(cv.width) or profile.width
    profile.offsetX = 0
    profile.presseFrom = e.key
    return profile
end

-- presse avec plan de moissonneuse : jamais par la recherche d'andains
function ADFieldWorkMode.balerOnPlan(vehicle)
    local ok, p = FarmPilotCall(ADFieldWorkMode.soilProfile, vehicle)
    return ok and p ~= nil and p.kind == "presse"
end

if ADWindrowMode ~= nil then
    local baseOn = ADWindrowMode.onArrival
    function ADWindrowMode.onArrival(mode, ...)
        if ADFieldWorkMode.balerOnPlan(mode.vehicle) then
            trace("%s : presse, plan de moissonneuse sur ce champ : suivi du plan FarmPilot", ADFieldWorkMode.nameOf(mode.vehicle))
            return false
        end
        return baseOn(mode, ...)
    end
    local baseBack = ADWindrowMode.backToWork
    function ADWindrowMode.backToWork(mode, ...)
        if ADFieldWorkMode.balerOnPlan(mode.vehicle) then
            return false -- reprise au point retenu du plan (ADFieldWorkMode.afterRefill)
        end
        return baseBack(mode, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Source : toujours le plan FarmPilot pour la presse
-- ------------------------------------------------------------------------------------------------------------
local baseSetting = ADFieldWorkMode.sourceSetting
function ADFieldWorkMode.sourceSetting(...)
    if ADFieldWorkMode.balerForceFp then
        return ADFieldWorkMode.SOURCE_FP
    end
    return baseSetting(...)
end

local baseArrive = ADFieldWorkMode.arrive
function ADFieldWorkMode.arrive(mode, opts)
    if not ADFieldWorkMode.balerOnPlan(mode.vehicle) then
        return baseArrive(mode, opts)
    end
    ADFieldWorkMode.balerForceFp = true
    local ok, r = pcall(baseArrive, mode, opts)
    ADFieldWorkMode.balerForceFp = nil
    if not ok then
        error(r)
    end
    return r
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages du plan : ceux du plan de la moissonneuse (lignes identiques), virages de la presse
-- ------------------------------------------------------------------------------------------------------------
local baseSettings = ADFieldWorkMode.makeSettings
function ADFieldWorkMode.makeSettings(fieldNum, slots, entry, ...)
    local s = baseSettings(fieldNum, slots, entry, ...)
    local first = slots ~= nil and slots[1] ~= nil and slots[1].profile or nil
    local e = first ~= nil and first.kind == "presse" and first.presseFrom ~= nil and FPPlanStore.entries[first.presseFrom] or nil
    if e == nil then
        return s
    end
    local cs = e.settings
    s.angle = tonumber(e.plan.angle) or cs.angle
    s.angleAuto = false
    s.headlandCount = cs.headlandCount or s.headlandCount
    s.headlandFirst = cs.headlandFirst
    s.overlap = cs.overlap or s.overlap
    s.outerOverlap = cs.outerOverlap
    s.direction = cs.direction
    s.pipeSide = cs.pipeSide
    s.borderFree = cs.borderFree or s.borderFree
    s.presseFrom = e.key
    s.signature = s.signature .. ";presse=" .. tostring(e.key) .. ";angle=" .. tostring(s.angle) .. ";sansEventail"
    trace("champ %s : presse sur le plan de moissonneuse « %s » : angle %s, %s fourrière(s), largeur %.1f m, virages de la presse (rayon %.1f m)",
        tostring(fieldNum), tostring(e.key), tostring(s.angle), tostring(s.headlandCount), tonumber(first.width) or 0, tonumber(s.turnRadius) or 0)
    return s
end

local baseInput = ADFieldWorkMode.makeInput
function ADFieldWorkMode.makeInput(boundary, settings, outside, ...)
    local input = baseInput(boundary, settings, outside, ...)
    if settings ~= nil and settings.presseFrom ~= nil then
        input.direction = settings.direction
        input.pipeSide = settings.pipeSide
        input.noFan = true -- outil traîné : coins et entrée sans les reculs en éventail de la moissonneuse
    end
    return input
end

-- ------------------------------------------------------------------------------------------------------------
-- Ficelle / filet : la « cuve vide » du plan
-- ------------------------------------------------------------------------------------------------------------
local baseEmpty = ADFieldWorkMode.tankEmpty
function ADFieldWorkMode.tankEmpty(vehicle, kind, ...)
    if kind ~= "presse" then
        return baseEmpty(vehicle, kind, ...)
    end
    local baler = balerOf(vehicle)
    if baler ~= nil and ADBalerControl.twineEmpty(baler) then
        return true, "ficelle / filet"
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Tâche : arrêt sur place tant que la presse le demande
-- ------------------------------------------------------------------------------------------------------------
local baseWrap = ADFieldWorkMode.wrapTask
function ADFieldWorkMode.wrapTask(task, ctx, ...)
    baseWrap(task, ctx, ...)
    if ctx == nil or ctx.profile == nil or ctx.profile.kind ~= "presse" then
        return
    end
    local update = task.update
    task.update = function(t, dt)
        local baler = t.io ~= nil and balerOf(t.vehicle) or nil
        if baler ~= nil then
            local ok, stop, why = FarmPilotCall(ADBalerControl.mustStop, baler)
            if ok and stop == true then
                t.io:hold(dt)
                if t.noteWait ~= nil then
                    t:noteWait("presse : " .. tostring(why))
                end
                return
            end
        end
        update(t, dt)
    end
end

-- fin de la tâche (plein, recharge, blocage) : presse arrêtée, pick-up relevé
local baseEnd = ADFieldWorkMode.endTask
function ADFieldWorkMode.endTask(mode, ctx, ...)
    if ctx ~= nil and ctx.profile ~= nil and ctx.profile.kind == "presse" then
        local baler = balerOf(mode.vehicle)
        if baler ~= nil then
            FarmPilotCall(ADBalerControl.release, baler, false)
        end
    end
    return baseEnd(mode, ctx, ...)
end

-- champ fini : fin de champ de la presse (balle finie posée, repli, champ suivant sinon garage)
local baseFinish = ADFieldWorkMode.finishField
function ADFieldWorkMode.finishField(mode, ...)
    local baler = balerOf(mode.vehicle)
    if baler == nil or ADWindrowMode == nil or ADWindrowMode.finishField == nil then
        return baseFinish(mode, ...)
    end
    ADFieldWorkMode.reset(mode)
    mode.windrowCtx = { baler = baler, fieldText = tostring(ADFieldWorkMode.balerFieldNum(mode.vehicle) or "?"), prepared = true }
    return ADWindrowMode.finishField(mode)
end

-- ------------------------------------------------------------------------------------------------------------
-- Outil du suivi de plan : la presse par ADBalerControl
-- ------------------------------------------------------------------------------------------------------------
local GM = FieldWorkTaskGame
if GM ~= nil then
    local function ioBaler(io)
        if io.fpBaler == nil then
            io.fpBaler = false
            for _, o in ipairs(io.tools or {}) do
                if o.spec_baler ~= nil then
                    io.fpBaler = o
                    break
                end
            end
        end
        return io.fpBaler or nil
    end
    local function wrap(name, f)
        local base = GM[name]
        GM[name] = function(io, ...)
            local baler = ioBaler(io)
            if baler == nil or base == nil then
                if base ~= nil then
                    return base(io, ...)
                end
                return nil
            end
            return f(io, baler, ...)
        end
    end
    wrap("prepareTool", function(io, baler)
        ADBalerControl.setPickup(baler, false) -- relevé jusqu'au premier rang
        ADBalerControl.prepare(baler)
    end)
    wrap("lowerTool", function(io, baler)
        ADBalerControl.setPickup(baler, true)
        ADBalerControl.prepare(baler)
    end)
    wrap("raiseTool", function(io, baler)
        ADBalerControl.setPickup(baler, false)
        ADBalerControl.prepare(baler)
    end)
    wrap("toolIsLowered", function(io, baler)
        ADBalerControl.prepare(baler)
        return ADBalerControl.isReady(baler)
    end)
    wrap("toolIsRaised", function(io, baler)
        return not ADBalerControl.isLowered(baler)
    end)
    wrap("toolSpeedLimit", function(io, baler)
        return ADBalerControl.speedLimit(baler)
    end)
    wrap("finishTool", function(io, baler)
        ADBalerControl.setPickup(baler, false)
    end)
    wrap("tankEmpty", function(io, baler)
        return nil -- ficelle : regardée par le mode (ADFieldWorkMode.tankEmpty)
    end)
end
