-- ============================================================================================================
-- FarmPilot : FieldPlanWindowAhead.lua
-- Fenêtre « Plan du champ » préparée à l'avance : le champ de la destination, où que soit le tracteur (18/11/2026).
--
-- Règles appliquées :
-- - Dès que la destination (marqueur de la 1re ligne du HUD, « Champ 7 ») est connue, le plan se prépare depuis la
--   ferme : le champ est cherché autour du point du marqueur (même recherche que le mode Autonome,
--   ADAutonomousManager.markerField), pas autour du tracteur.
-- - Même contour (18/11 : sol de champ continu, FPFieldGround.boundaryOf, comme le mode Autonome), même numéro de champ, même entrée (FPPlanPreview.findEntry ne dépend pas
--   de la position du tracteur) : même clé et même signature que le mode Autonome à l'arrivée, donc le plan
--   enregistré ici est repris tel quel une fois sur place.
-- - Pas de destination avec un numéro de champ, ou champ introuvable près du marqueur : comme avant
--   (ADFieldWorkMode.fieldOf : champ sous le tracteur ou le plus proche).
-- - Traces privées « [FP-Plan] » (ADTraces.log).
--
-- Branché par : register.lua (liste des fichiers FieldPlan, après FieldPlanWindow) ;
-- FieldPlanWindow.lua (FPPlanWindow.context : une ligne, champ de la fenêtre).
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function call(f, ...)
    if FarmPilotCall ~= nil then
        return FarmPilotCall(f, ...)
    end
    return pcall(f, ...)
end

local function trace(fmt, ...)
    if FPPlanWindow.trace ~= nil then
        FPPlanWindow.trace("fenêtre du plan : " .. fmt, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Champ de la destination
-- ------------------------------------------------------------------------------------------------------------
-- champ, numéro, contour du champ de la destination (cherché autour du marqueur) ; nil si inconnu
function FPPlanWindow.destinationField(vehicle)
    if vehicle == nil or vehicle.ad == nil or ADGraphManager == nil or ADAutonomousManager == nil
        or ADAutonomousManager.markerField == nil or FieldPointGenerator == nil then
        return nil
    end
    local sm = vehicle.ad.stateModule
    local marker = sm ~= nil and sm.getFirstMarker ~= nil and sm:getFirstMarker() or nil
    if marker == nil or marker.id == nil then
        return nil
    end
    local okW, wp = call(ADGraphManager.getWayPointById, ADGraphManager, marker.id)
    if not okW or wp == nil or wp.x == nil then
        return nil
    end
    local okM, field = call(ADAutonomousManager.markerField, vehicle, wp.x, wp.z)
    if not okM or field == nil then
        return nil
    end
    local num = ADAutonomousManager.fieldNumber(field)
    local boundary = nil
    if FPFieldGround ~= nil and FPFieldGround.boundaryOf ~= nil then
        local okG, b = call(FPFieldGround.boundaryOf, field) -- (18/11) même contour que le mode Autonome (sol continu)
        boundary = okG and b or nil
    else
        local okP, pts = call(FieldPointGenerator.getFieldWorldPoints, FieldPointGenerator, field)
        if okP and type(pts) == "table" then
            boundary = {}
            for i, p in ipairs(pts) do
                boundary[i] = { x = p.x, z = p.z }
            end
        end
    end
    if num == nil or type(boundary) ~= "table" or #boundary < 3 then
        return nil
    end
    return field, num, boundary
end

-- champ de la fenêtre : celui de la destination s'il est connu, sinon celui du mode Autonome autour du tracteur
function FPPlanWindow.fieldFor(vehicle)
    local field, num, boundary = FPPlanWindow.destinationField(vehicle)
    if field ~= nil then
        trace("champ %s de la destination, préparé à l'avance (contour %d points)", tostring(num), #boundary)
        return field, num, boundary
    end
    return ADFieldWorkMode.fieldOf(vehicle)
end
