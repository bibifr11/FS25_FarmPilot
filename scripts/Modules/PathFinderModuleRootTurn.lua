-- ============================================================================================================
-- FarmPilot : PathFinderModuleRootTurn.lua
-- [FP-DEBUT benne-virage-racines]
-- Benne d'une arracheuse, contrôle du trajet trouvé (findBlockedStretch, PathFinderModuleVerify.lua).
-- Règle : dans un virage, sur pommes de terre ou betteraves, la benne peut écraser la culture :
--   - au plus 40 % de sa largeur (part de la bande du train sur la culture, par tranche de 4 m) ;
--   - au plus 40 % de la longueur du virage (tranches en culture additionnées sur tout le virage).
-- Hors virage, et pour toute autre culture : règle d'avant (CELL_MAX_RATIO).
-- Virage : le cap du trajet change d'au moins ROOT_TURN_MIN_DEG entre ROOT_TURN_WINDOW m avant et après le tronçon.
-- Logs : lignes [AD-Fin] (section bennes).
-- ============================================================================================================

PathFinderModule.ROOT_TURN_CROPS = {"POTATO", "SUGARBEET"}
PathFinderModule.ROOT_TURN_MAX_WIDTH = 0.40  -- part de la largeur
PathFinderModule.ROOT_TURN_MAX_LENGTH = 0.40 -- part de la longueur du virage
PathFinderModule.ROOT_TURN_WINDOW = 5        -- m avant et après le tronçon
PathFinderModule.ROOT_TURN_MIN_DEG = 20      -- deg de changement de cap sur la fenêtre

local function isRootCrop(fruitType)
    if fruitType == nil or fruitType.name == nil then
        return false
    end
    for _, name in ipairs(PathFinderModule.ROOT_TURN_CROPS) do
        if fruitType.name == name then
            return true
        end
    end
    return false
end

function PathFinderModule:rootTurnApplies()
    return ADRootHarvester ~= nil and ADRootHarvester.isRootUnloader ~= nil and self.vehicle ~= nil
        and ADRootHarvester.isRootUnloader(self.vehicle) == true
end

-- tronçons du trajet qui sont dans un virage : segTurn[i] = numéro du virage, turns[id] = {len, cropLen, x, z, maxRatio}
function PathFinderModule:rootTurnSegments()
    self.rootTurnInfo = nil
    local wps = self.wayPoints
    if wps == nil or #wps < 3 or not self:rootTurnApplies() then
        return nil
    end
    local n = #wps - 1
    local heading, startAt, lengths = {}, {}, {}
    local total = 0
    for i = 1, n do
        local dx, dz = wps[i + 1].x - wps[i].x, wps[i + 1].z - wps[i].z
        lengths[i] = math.sqrt(dx * dx + dz * dz)
        heading[i] = math.atan2(dz, dx)
        startAt[i] = total
        total = total + lengths[i]
    end
    local function segAt(d)
        if d <= 0 then return 1 end
        for i = 1, n do
            if startAt[i] + lengths[i] >= d then return i end
        end
        return n
    end
    local window, minRad = PathFinderModule.ROOT_TURN_WINDOW, math.rad(PathFinderModule.ROOT_TURN_MIN_DEG)
    local result = {segTurn = {}, turns = {}}
    local current = nil
    for i = 1, n do
        local mid = startAt[i] + lengths[i] / 2
        local diff = heading[segAt(mid + window)] - heading[segAt(mid - window)]
        diff = math.abs(math.atan2(math.sin(diff), math.cos(diff)))
        if diff >= minRad and lengths[i] > 0.01 then
            if current == nil then
                current = {len = 0, cropLen = 0, maxRatio = 0, x = wps[i].x, z = wps[i].z}
                result.turns[#result.turns + 1] = current
            end
            current.len = current.len + lengths[i]
            result.segTurn[i] = #result.turns
        else
            current = nil
        end
    end
    if #result.turns == 0 then
        return nil
    end
    self.rootTurnInfo = result
    return result
end

-- une tranche en culture (ratio > CELL_MAX_RATIO) : tolérée dans un virage, sur pommes de terre ou betteraves
function PathFinderModule:rootTurnTolerates(fruitType, ratio, sliceLength)
    local id = self.rootTurnCurrent
    local info = self.rootTurnInfo
    if id == nil or info == nil or info.turns[id] == nil or not isRootCrop(fruitType) then
        return false, nil
    end
    local turn = info.turns[id]
    if ratio > PathFinderModule.ROOT_TURN_MAX_WIDTH then
        return false, string.format(" (virage : %.0f %% de la largeur, plus de %.0f %%)", ratio * 100, PathFinderModule.ROOT_TURN_MAX_WIDTH * 100)
    end
    local cropLen = turn.cropLen + (sliceLength or 0)
    if cropLen > turn.len * PathFinderModule.ROOT_TURN_MAX_LENGTH then
        return false, string.format(" (virage : %.0f m en culture sur %.0f m, plus de %.0f %%)", cropLen, turn.len, PathFinderModule.ROOT_TURN_MAX_LENGTH * 100)
    end
    turn.cropLen = cropLen
    turn.maxRatio = math.max(turn.maxRatio, ratio)
    turn.crop = fruitType.name
    return true, nil
end

-- trajet gardé : virages où la culture a été tolérée
function PathFinderModule:rootTurnReport(info)
    if info == nil then
        return
    end
    for _, turn in ipairs(info.turns) do
        if turn.cropLen > 0 then
            print(string.format("[AD-Fin] %s: virage vers %.0f,%.0f : culture %s toleree (%.0f %% de la largeur au pire, %.0f m sur %.0f m du virage, limites %.0f %% / %.0f %%)",
                self:getLogName(), turn.x, turn.z, tostring(turn.crop), turn.maxRatio * 100, turn.cropLen, turn.len,
                PathFinderModule.ROOT_TURN_MAX_WIDTH * 100, PathFinderModule.ROOT_TURN_MAX_LENGTH * 100))
        end
    end
end
-- [FP-FIN benne-virage-racines]
