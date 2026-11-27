-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkStraw.lua
-- Mode Autonome, plan FarmPilot : ligne « Paille » de la fenêtre Plan du champ (roue dentée), moissonneuse.
-- 26/11/2026.
--
-- Règles appliquées :
-- - deux choix : « Andain » (défaut) ou « Broyeur » ;
-- - appliqué au départ du travail au champ et dès que le choix change dans la fenêtre ; seulement si la machine a
--   les deux (broyeur et andain) ; sinon elle reste comme elle est ; culture sans paille : le jeu décide ;
-- - choix de conduite : gardé sur le véhicule (vehicle.ad.fpStraw) et avec le plan rangé (settings.fpStraw) ; il ne
--   recalcule jamais le plan ;
-- - trace [FP-Plan] du choix appliqué.
--
-- Branché par : une ligne dans AutonomousFieldWork.lua (startWork), FieldPlanWindow.lua (ligne « Paille »).
-- Chargé par register.lua après AutonomousFieldWorkStartPoint.lua.
-- ============================================================================================================

local trace = ADFieldWorkMode.trace or function() end
local nameOf = ADFieldWorkMode.nameOf or function(v) return tostring(v) end

ADFieldWorkMode.STRAWS = { "andain", "broyeur" } -- ordre de la ligne « Paille »

local VALID = { broyeur = true, andain = true }

function ADFieldWorkMode.strawOf(v)
    return type(v) == "string" and VALID[v] and v or "andain"
end

local function storedSettings(key)
    if FPPlanStore == nil or key == nil then
        return nil
    end
    local _, settings = FPPlanStore.get(key)
    return settings
end

-- la machine a-t-elle le choix (broyeur ET andain) ?
function ADFieldWorkMode.strawChoice(vehicle)
    local spec = vehicle ~= nil and vehicle.spec_combine or nil
    if spec == nil or vehicle.setIsSwathActive == nil then
        return false
    end
    return type(spec.swath) == "table" and spec.swath.isAvailable == true and type(spec.chopper) == "table" and spec.chopper.isAvailable == true
end

-- choix affiché pour ce véhicule (et ce plan) : véhicule d'abord, sinon plan rangé, sinon Andain
function ADFieldWorkMode.strawFor(vehicle, key)
    local v = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpStraw or nil
    if v == nil then
        local s = storedSettings(key)
        v = s ~= nil and s.fpStraw or nil
    end
    return ADFieldWorkMode.strawOf(v)
end

-- met la machine sur le choix ; true si elle y est (ou y était déjà)
function ADFieldWorkMode.applyStraw(vehicle, key)
    if not ADFieldWorkMode.strawChoice(vehicle) then
        return false
    end
    local want = ADFieldWorkMode.strawFor(vehicle, key) == "andain"
    local spec = vehicle.spec_combine
    if (spec.isSwathActive == true) == want then
        return true
    end
    local ok = pcall(vehicle.setIsSwathActive, vehicle, want)
    trace("%s : paille : %s%s", nameOf(vehicle), want and "andain" or "broyeur", ok and "" or " (refusé par la machine)")
    return ok
end

-- (fenêtre) nouveau choix : gardé sur le véhicule et avec le plan rangé de cette clé, appliqué tout de suite
function ADFieldWorkMode.setStraw(vehicle, key, value)
    value = ADFieldWorkMode.strawOf(value)
    if vehicle ~= nil and vehicle.ad ~= nil then
        vehicle.ad.fpStraw = value
    end
    local s = storedSettings(key)
    if s ~= nil then
        s.fpStraw = value
    end
    trace("%s : paille choisie : %s (plan « %s »)", nameOf(vehicle), value, tostring(key))
    ADFieldWorkMode.applyStraw(vehicle, key)
    return value
end
