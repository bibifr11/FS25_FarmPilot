-- ============================================================================================================
-- AutonomousFieldWorkManure.lua : épandeur de fumier / lisier sur un champ en culture, confirmation au départ
-- ------------------------------------------------------------------------------------------------------------
-- Règle (17/11) : le fumier, le lisier et le digestat s'épandent même si le champ porte déjà une culture.
-- Au départ donné par le joueur, si le champ du travail a une culture debout et que les dégâts aux cultures sont
-- actifs dans la partie, une fenêtre Oui / Non prévient que l'épandeur laissera des dégâts et des traces dans la
-- culture. Oui : départ ; Non : rien ne part. Dégâts aux cultures désactivés : départ sans rien demander.
-- La réponse vaut pour ce véhicule et ce champ jusqu'au changement de champ ou d'outil.
-- Branché par : AutonomousMode:start (une ligne).
-- ============================================================================================================

ADFieldWorkManure = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkManure.GRID = 12          -- pas de la grille de sondage du champ (m)
ADFieldWorkManure.MAX_SAMPLES = 400  -- points sondés au plus
ADFieldWorkManure.MIN_SHARE = 0.05   -- part des points en culture debout pour parler d'un champ en culture

-- ------------------------------------------------------------------------------------------------------------
-- Aides
-- ------------------------------------------------------------------------------------------------------------
local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end

-- dégâts aux cultures actifs dans la partie (réglage du jeu « Destruction des cultures »)
function ADFieldWorkManure.cropDamageOn()
    local info = g_currentMission ~= nil and g_currentMission.missionInfo or nil
    if info ~= nil and info.fruitDestruction == false then
        return false
    end
    return true
end

-- l'outil de travail est un épandeur de fumier / lisier (attelé, ou à atteler avant le départ)
function ADFieldWorkManure.isManureJob(vehicle, fetchTool)
    if FPToolProfile == nil then
        return false
    end
    if fetchTool ~= nil and FPToolProfile.kindOf ~= nil then
        local ok, kind = FarmPilotCall(FPToolProfile.kindOf, { fetchTool })
        if ok and kind == "fumier" then
            return true
        end
    end
    if FPToolProfile.read ~= nil then
        local ok, profile = FarmPilotCall(FPToolProfile.read, vehicle)
        return ok and type(profile) == "table" and profile.kind == "fumier"
    end
    return false
end

local function inside(poly, x, z)
    local c, j = false, #poly
    for i = 1, #poly do
        local a, b = poly[i], poly[j]
        if ((a.z > z) ~= (b.z > z)) and (x < (b.x - a.x) * (z - a.z) / (b.z - a.z) + a.x) then
            c = not c
        end
        j = i
    end
    return c
end

-- part du champ en culture debout (herbe, prairie, chaume, culture écrasée : pas une culture à abîmer)
function ADFieldWorkManure.cropShare(field)
    if field == nil or FieldPointGenerator == nil or ADFieldPark == nil or ADFieldPark.hasGrowingCrop == nil then
        return 0, 0
    end
    local ok, pts = FarmPilotCall(FieldPointGenerator.getFieldWorldPoints, FieldPointGenerator, field)
    if not ok or type(pts) ~= "table" or #pts < 3 then
        return 0, 0
    end
    local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
    for _, p in ipairs(pts) do
        minX, maxX = math.min(minX, p.x), math.max(maxX, p.x)
        minZ, maxZ = math.min(minZ, p.z), math.max(maxZ, p.z)
    end
    local step = ADFieldWorkManure.GRID
    local cells = ((maxX - minX) / step + 1) * ((maxZ - minZ) / step + 1)
    if cells > ADFieldWorkManure.MAX_SAMPLES then
        step = step * math.sqrt(cells / ADFieldWorkManure.MAX_SAMPLES)
    end
    local n, crop = 0, 0
    local x = minX + step / 2
    while x < maxX do
        local z = minZ + step / 2
        while z < maxZ do
            if inside(pts, x, z) then
                n = n + 1
                local okC, has = FarmPilotCall(ADFieldPark.hasGrowingCrop, x, z)
                if okC and has == true then
                    crop = crop + 1
                end
            end
            z = z + step
        end
        x = x + step
    end
    return n > 0 and crop / n or 0, n
end

-- ------------------------------------------------------------------------------------------------------------
-- Départ (hook AutonomousMode:start) : true si le départ attend la réponse du joueur
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkManure.askStart(mode, user, fetchTool)
    local vehicle = mode.vehicle
    if user ~= AutoDrive.USER_PLAYER or ADAutonomousManager == nil or ADAutonomousManager.nearField == nil then
        return false
    end
    if not ADFieldWorkManure.isManureJob(vehicle, fetchTool) then
        return false
    end
    local name = tostring(vehicle.ad.stateModule:getName())
    if not ADFieldWorkManure.cropDamageOn() then
        trace("%s : épandeur fumier / lisier, dégâts aux cultures désactivés : départ sans confirmation", name)
        return false
    end
    local okF, field = FarmPilotCall(ADAutonomousManager.nearField, vehicle)
    if not okF or field == nil then
        return false
    end
    local num = ADAutonomousManager.fieldNumber ~= nil and ADAutonomousManager.fieldNumber(field) or nil
    local id = tostring(num)
    if vehicle.ad.fpManureOk == id then
        return false -- déjà accepté pour ce champ
    end
    local share, n = ADFieldWorkManure.cropShare(field)
    trace("%s : épandeur fumier / lisier, champ %s : %.0f %% en culture (%d points sondés)", name, id, share * 100, n)
    if share < ADFieldWorkManure.MIN_SHARE then
        return false
    end
    if vehicle.ad.stateModule:isActive() then
        vehicle:stopAutoDrive()
    end
    if g_gui == nil or AutoDrive.showYesNoDialog == nil then
        return false
    end
    AutoDrive.showYesNoDialog(
        g_i18n:getText("AD_fpManure_title"),
        string.format(g_i18n:getText("AD_fpManure_text"), id),
        function(_, yes)
            if yes then
                trace("%s : champ %s en culture, épandage confirmé (Oui)", name, id)
                vehicle.ad.fpManureOk = id
                mode:start(user)
            else
                trace("%s : champ %s en culture, épandage refusé (Non) : pas de départ", name, id)
            end
        end,
        mode
    )
    return true
end
