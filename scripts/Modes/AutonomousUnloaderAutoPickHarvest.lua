-- [morceau] Harvest : récolte en cours et champ de la machine. Suite de AutonomousUnloaderAutoPick.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADUnloaderAutoPick = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousUnloaderAutoPick -- [morceau]
local trace, safe, nameOf, vehicles, isGone, posOf = fpp.trace, fpp.safe, fpp.nameOf, fpp.vehicles, fpp.isGone, fpp.posOf -- [morceau]
local markerPos, dist, unloadModeOf, driverOf, fillTypeLabel = fpp.markerPos, fpp.dist, fpp.unloadModeOf, fpp.driverOf, fpp.fillTypeLabel -- [morceau]

local function isUnknownFillType(ft)
    return ft == nil or ft == 0 or (FillType ~= nil and ft == FillType.UNKNOWN)
end

-- ------------------------------------------------------------------------------------------------------------
-- La machine : récolte en cours, produit
-- ------------------------------------------------------------------------------------------------------------
-- true si elle récolte maintenant (sinon false et la raison, pour les traces)
function ADUnloaderAutoPick.isHarvesting(h)
    local spec = h.spec_combine
    if spec == nil then
        return false, "pas une machine de récolte"
    end
    local drv = driverOf(h)
    if drv.getIsMotorStarted ~= nil and not safe(drv.getIsMotorStarted, drv) then
        return false, "moteur coupé"
    end
    -- (20/11) ensileuse de notre plan arrêtée au départ de la première fourrière, éjection ouverte : elle attend sa
    -- benne, rien encore coupé : comptée comme une machine qui récolte (sinon aucune benne n'est jamais appelée)
    if ADFpChopperSignals ~= nil and ADFpChopperSignals.isWaiting ~= nil and safe(ADFpChopperSignals.isWaiting, h) == true then
        return true
    end
    if h.getIsTurnedOn ~= nil and not safe(h.getIsTurnedOn, h) then
        return false, "battage coupé"
    end
    -- dernière surface récoltée par la coupe ou le pick-up (Combine:addCutterArea, côté serveur)
    local now = g_currentMission ~= nil and g_currentMission.time or g_time
    local last = spec.lastCuttersAreaTime
    if type(last) ~= "number" or now - last > ADUnloaderAutoPick.HARVEST_RECENT then
        return false, "ne ramasse rien"
    end
    local x, z, y = posOf(h)
    if x == nil then
        return false, "position inconnue"
    end
    local onField = nil
    if AutoDrive.checkIsOnField ~= nil then
        onField = safe(AutoDrive.checkIsOnField, x, y or 0, z)
    end
    if onField == nil and ADAutonomousManager ~= nil and ADAutonomousManager.fieldAt ~= nil then
        onField = ADAutonomousManager.fieldAt(x, z) ~= nil
    end
    if not onField then
        return false, "pas sur un champ"
    end
    return true
end

-- produit récolté : celui de la trémie (ou du tampon de l'ensileuse), sinon le dernier ramassé
function ADUnloaderAutoPick.harvestFillType(h)
    local spec = h.spec_combine
    local ft = nil
    if spec ~= nil and spec.fillUnitIndex ~= nil and h.getFillUnitFillType ~= nil then
        ft = safe(h.getFillUnitFillType, h, spec.fillUnitIndex)
    end
    if isUnknownFillType(ft) and spec ~= nil then
        ft = spec.lastCuttersOutputFillType
    end
    if isUnknownFillType(ft) then
        -- (20/11, 1.1.7.6 champ 13) ensileuse de notre plan qui attend sa benne au départ, rien encore récolté : le
        -- produit vient de la culture devant elle (points suivants du plan), par le convertisseur de sa coupe
        ft = ADUnloaderAutoPick.waitingChopperFillType(h)
    end
    if isUnknownFillType(ft) then
        return nil
    end
    return ft
end

function ADUnloaderAutoPick.waitingChopperFillType(h)
    if ADFpChopperSignals == nil or ADFpChopperSignals.taskOf == nil or FSDensityMapUtil == nil
        or FSDensityMapUtil.getFruitTypeIndexAtWorldPos == nil then
        return nil
    end
    local task = safe(ADFpChopperSignals.taskOf, h)
    if task == nil or type(task.wps) ~= "table" or not (ADFpChopperSignals.isWaiting ~= nil and safe(ADFpChopperSignals.isWaiting, h) == true) then
        return nil
    end
    local fruit = nil
    local i0 = math.max(1, task.idx or 1)
    for i = i0, math.min(#task.wps, i0 + 40) do
        local w = task.wps[i]
        if w ~= nil and w.x ~= nil then
            local index, growth = FSDensityMapUtil.getFruitTypeIndexAtWorldPos(w.x, w.z)
            if index ~= nil and index ~= 0 and growth ~= nil and growth ~= 0
                and not (FruitType ~= nil and (index == FruitType.MEADOW or index == FruitType.GRASS)) then
                fruit = index
                break
            end
        end
    end
    if fruit == nil then
        return nil
    end
    local ft = nil
    local units = AutoDrive.getAllImplements ~= nil and AutoDrive.getAllImplements(h) or {}
    for _, o in pairs(units) do
        local c = o ~= nil and o.spec_cutter or nil
        if c ~= nil and c.fruitTypeConverter ~= nil and c.fruitTypeConverter[fruit] ~= nil then
            ft = c.fruitTypeConverter[fruit].fillTypeIndex
            break
        end
    end
    if ft == nil and g_fruitTypeManager ~= nil and g_fruitTypeManager.getFillTypeIndexByFruitTypeIndex ~= nil then
        ft = safe(g_fruitTypeManager.getFillTypeIndexByFruitTypeIndex, g_fruitTypeManager, fruit)
    end
    if not isUnknownFillType(ft) then
        trace("%s: rien encore recolte, produit pris dans la culture devant elle (%s) : %s", nameOf(h), tostring(fruit), fillTypeLabel(ft))
    end
    return ft
end

-- ------------------------------------------------------------------------------------------------------------
-- Le champ (1re destination des bennes)
-- ------------------------------------------------------------------------------------------------------------
local function markerHasNumber(marker, num)
    if marker == nil or type(marker.name) ~= "string" or num == nil then
        return false
    end
    for n in marker.name:gmatch("%d+") do
        if tonumber(n) == num then
            return true
        end
    end
    return false
end

-- marqueur du champ où elle récolte, et comment il a été trouvé ; nil, raison et nom du champ sinon
function ADUnloaderAutoPick.fieldMarker(h)
    local sm = h.ad.stateModule
    local current = sm:getFirstMarker()
    if sm:getMode() == AutoDrive.MODE_AUTONOMOUS then
        if current ~= nil then
            return current, "1re destination du mode Autonome"
        end
        return nil, "mode Autonome sans 1re destination", "?"
    end
    local hx, hz = posOf(h)
    local field = (ADAutonomousManager ~= nil and ADAutonomousManager.fieldAt ~= nil) and ADAutonomousManager.fieldAt(hx, hz) or nil
    local num = field ~= nil and tonumber(ADAutonomousManager.fieldNumber(field)) or nil
    if num == nil then
        -- champ sans numéro : sa 1re destination si elle est tout près
        local mx, mz = markerPos(current)
        if current ~= nil and dist(hx, hz, mx, mz) <= ADUnloaderAutoPick.FIELD_MARKER_RANGE then
            return current, string.format("sa 1re destination, à %d m", math.floor(dist(hx, hz, mx, mz)))
        end
        return nil, "champ sans numéro sous la machine, 1re destination loin", "?"
    end
    if markerHasNumber(current, num) then
        return current, string.format("sa 1re destination, champ %d", num)
    end
    local best, bestD = nil, math.huge
    for _, m in pairs(ADGraphManager:getMapMarkers() or {}) do
        if markerHasNumber(m, num) then
            local mx, mz = markerPos(m)
            local d = dist(hx, hz, mx, mz)
            if d < bestD then
                best, bestD = m, d
            end
        end
    end
    if best ~= nil then
        return best, string.format("marqueur du champ %d", num)
    end
    -- un marqueur posé dans ce champ
    for _, m in pairs(ADGraphManager:getMapMarkers() or {}) do
        local mx, mz = markerPos(m)
        if mx ~= nil then
            local f = ADAutonomousManager.fieldAt(mx, mz)
            if f ~= nil and ADAutonomousManager.sameField(f, field) then
                local d = dist(hx, hz, mx, mz)
                if d < bestD then
                    best, bestD = m, d
                end
            end
        end
    end
    if best ~= nil then
        return best, string.format("marqueur dans le champ %d", num)
    end
    return nil, string.format("aucun marqueur pour le champ %d", num), tostring(num)
end

-- une benne la sert déjà : tracteur actif en « Décharger moissonneuse » pour elle, vers son champ (marker) ou vers
-- sa 1re destination ; (17/11) ou tracteur qui rentrait au garage, repris pour elle (AutonomousUnloaderReclaim.lua).
-- except : ce tracteur ne compte pas
function ADUnloaderAutoPick.hasUnloader(h, marker, except)
    local own = h.ad.stateModule:getFirstMarker()
    local drv = driverOf(h)
    for _, v in pairs(vehicles()) do
        local sm = v.ad ~= nil and v.ad.stateModule or nil
        if v ~= except and v ~= h and v ~= drv and v.ad ~= nil and not isGone(v)
            and ((v.ad.fpReclaim ~= nil and v.ad.fpReclaim.h == h) or (v.ad.fpReclaimPending ~= nil and v.ad.fpReclaimPending.h == h)) then
            return true, v
        end
        if v ~= except and v ~= h and v ~= drv and sm ~= nil and sm:getMode() == AutoDrive.MODE_UNLOAD and sm:isActive() then
            local mode = unloadModeOf(v)
            local first = sm:getFirstMarker()
            if (mode ~= nil and mode.combine == h) or (first ~= nil and (first == marker or first == own)) then
                return true, v
            end
        end
        -- (28/11) benne choisie ici, partie d'abord changer de masse (mode autonome le temps de l'échange, puis
        -- départ du mode benne) : elle est en route, elle compte
        if v ~= except and v ~= h and v ~= drv and sm ~= nil and ADUnloaderAutoPick.picked[v] == h and sm:isActive()
            and v.ad.fpMassModesRestart ~= nil and v.ad.fpMassModesRestart.mode == AutoDrive.MODE_UNLOAD then
            local first = sm:getFirstMarker()
            if first ~= nil and (first == marker or first == own) then
                return true, v
            end
        end
        -- (19/11) benne choisie ici pour cette moissonneuse, arrêtée : elle compte encore
        if v ~= except and v ~= h and v ~= drv and sm ~= nil and ADUnloaderAutoPick.picked[v] == h and not sm:isActive() then
            local first = sm:getFirstMarker()
            -- sa remorque attelée (arrêté sans l'avoir attelée = départ raté, il ne compte pas : failedLaunch)
            local t = sm.getFpTrailer ~= nil and sm:getFpTrailer() or nil
            local hitched = t == nil or (t.getAttacherVehicle ~= nil and t:getAttacherVehicle() == v)
            if hitched and sm:getMode() == AutoDrive.MODE_UNLOAD and first ~= nil and (first == marker or first == own) then
                return true, v
            end
        end
    end
    return false
end

-- le rappel de son équipe est en cours (AutonomousHarvesterUnloaders.lua ; (16/11) bennes encore en route vers le
-- garage, rappelées à leur arrivée : lateHome)
local function recallRunning(h)
    if ADHarvesterUnloaders == nil then
        return false
    end
    local drv = driverOf(h)
    for _, key in ipairs({ h, drv }) do
        if (ADHarvesterUnloaders.pending ~= nil and ADHarvesterUnloaders.pending[key] ~= nil)
            or (ADHarvesterUnloaders.recallWatch ~= nil and ADHarvesterUnloaders.recallWatch[key] ~= nil)
            or (ADHarvesterUnloaders.lateHome ~= nil and ADHarvesterUnloaders.lateHome[key] ~= nil) then
            return true
        end
    end
    return false
end
fpp.recallRunning = recallRunning -- [morceau]
