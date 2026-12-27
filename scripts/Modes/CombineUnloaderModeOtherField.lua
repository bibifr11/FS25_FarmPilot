-- ============================================================================================================
-- FarmPilot : CombineUnloaderModeOtherField.lua
-- (22/11, 1.2.0.3) Benne lancée (ou remise en attente) sur un autre champ que celui de la moissonneuse.
--
-- Avant : au départ et à chaque mise en attente, la benne regardait seulement si elle était « sur un champ »,
-- n'importe lequel (getNextTask STATE_INIT, setToWaitForCall). Sur le champ voisin, elle attendait sur place, puis
-- à l'appel calculait un trajet direct vers la machine, à travers champs (champ 27, 21/11).
--
-- Règle : une benne vide sur un autre champ que celui de sa machine va d'abord au point du champ (1re destination)
-- par le réseau : DriveToDestinationTask, qui sort du champ où elle est par sa destination la plus proche
-- (PathFinderModule:getFieldExitWayPoint). Arrivée, elle se gare et attend l'appel comme d'habitude.
-- Une benne encore sur un autre champ n'est pas appelée par la machine (ADHarvestManager:getClosestIdleUnloader),
-- sauf si le détour a déjà été tenté sans succès (elle reste alors appelable, comme avant).
--
-- Champ de référence (1.2.0.8 : numéro de champ du jeu, g_fieldManager) : machine attitrée, sinon numéro dans le nom
-- du point de champ (« Champ 27 », si le jeu a ce champ), sinon machine du même point de champ, sinon point de champ
-- s'il est sur un champ, sinon champ le plus proche du point de champ (60 m au plus). Sans numéro d'un côté ou de
-- l'autre, rien ne change.
--
-- Branché par register.lua (après CombineUnloaderModePlaceGuard.lua) : enveloppe CombineUnloaderMode:setToWaitForCall
-- et ADHarvestManager:getClosestIdleUnloader. Log : [AD-AutreChamp].
-- ============================================================================================================

ADUnloaderOtherField = ADUnloaderOtherField or {}
ADUnloaderOtherField.MIN_DISTANCE = 40 -- m du point de champ : plus près, la benne attend sur place comme avant

-- (1.2.1.2) numéro de champ du jeu. FS25 : le champ n'a ni fieldId ni id, son numéro vient de field:getId()
-- (FieldPointGenerator:getFieldId). Essai 1.2.0.9 (22/11 9h54) : PathFinderModule.getFieldIdAt rendait nil partout
-- (« champ ? », « champ visé inconnu »). Lu ici dans l'ordre : contour du champ (getFieldAtPosition), puis
-- g_fieldManager:getFieldAtWorldPosition, puis la parcelle (g_farmlandManager, farmland:getField()).
local function idOf(field)
    if type(field) ~= "table" then
        return nil
    end
    if FieldPointGenerator ~= nil and FieldPointGenerator.getFieldId ~= nil then
        local ok, id = pcall(FieldPointGenerator.getFieldId, FieldPointGenerator, field)
        if ok and id ~= nil then
            return id
        end
    end
    if field.getId ~= nil then
        local ok, id = pcall(field.getId, field)
        if ok and id ~= nil then
            return id
        end
    end
    return field.fieldId or field.id
end

local function fieldIdAt(x, z)
    if PathFinderModule.getFieldAtPosition ~= nil then
        local ok, field = pcall(PathFinderModule.getFieldAtPosition, x, z)
        local id = ok and idOf(field) or nil
        if id ~= nil then
            return id
        end
    end
    if g_fieldManager ~= nil and g_fieldManager.getFieldAtWorldPosition ~= nil then
        local ok, field = pcall(g_fieldManager.getFieldAtWorldPosition, g_fieldManager, x, z)
        local id = ok and idOf(field) or nil
        if id ~= nil then
            return id
        end
    end
    if g_farmlandManager ~= nil and g_farmlandManager.getFarmlandAtWorldPosition ~= nil then
        local ok, farmland = pcall(g_farmlandManager.getFarmlandAtWorldPosition, g_farmlandManager, x, z)
        if ok and type(farmland) == "table" then
            local field = farmland.field
            if field == nil and farmland.getField ~= nil then
                local ok2, f = pcall(farmland.getField, farmland)
                field = ok2 and f or nil
            end
            local id = idOf(field)
            if id ~= nil then
                return id
            end
        end
    end
    return nil
end
-- [FP benne-champs-reunis] champs réunis sur un même sol : un seul numéro
local gameFieldIdAt = fieldIdAt
fieldIdAt = function(x, z)
    return ADOneGround.of(gameFieldIdAt(x, z))
end
ADUnloaderOtherField.fieldIdAt = fieldIdAt

local function fieldAtNode(object)
    if object == nil or object.components == nil or object.components[1] == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(object.components[1].node)
    if not AutoDrive.checkIsOnField(x, 0, z) then
        return nil
    end
    return fieldIdAt(x, z)
end

local function firstMarkerOf(vehicle)
    local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    local marker = sm ~= nil and sm:getFirstMarker() or nil
    if marker == nil or marker == 0 or marker.id == nil then
        return nil
    end
    return marker
end

-- numéro du champ dans le nom du point de champ (« Champ 27 » → 27), seulement si le jeu a ce champ
local function fieldIdFromMarkerName(marker)
    local n = marker ~= nil and type(marker.name) == "string" and tonumber(string.match(marker.name, "(%d+)")) or nil
    if n == nil or g_fieldManager == nil or g_fieldManager.fields == nil then
        return nil
    end
    for _, field in pairs(g_fieldManager.fields) do
        if idOf(field) == n then
            return ADOneGround.of(n) -- [FP benne-champs-reunis]
        end
    end
    return nil
end

-- champ de référence (numéro du jeu) : machine attitrée, nom du point de champ, machine du même point de champ,
-- point de champ, champ le plus proche du point de champ
function ADUnloaderOtherField.referenceField(vehicle, harvester)
    if harvester ~= nil then
        local f = fieldAtNode(harvester)
        if f ~= nil then
            return f, "machine"
        end
    end
    local marker = firstMarkerOf(vehicle)
    if marker == nil then
        return nil
    end
    local byName = fieldIdFromMarkerName(marker)
    if byName ~= nil then
        return byName, "nom du point"
    end
    if ADHarvestManager ~= nil then
        for _, list in ipairs({ADHarvestManager.harvesters or {}, ADHarvestManager.idleHarvesters or {}}) do
            for _, h in pairs(list) do
                if h ~= nil and h.ad ~= nil and h.ad.stateModule ~= nil and h.ad.stateModule:getFirstMarker() == marker then
                    local f = fieldAtNode(h)
                    if f ~= nil then
                        return f, "machine du point"
                    end
                end
            end
        end
    end
    local point = ADGraphManager:getWayPointById(marker.id)
    if point == nil then
        return nil
    end
    if AutoDrive.checkIsOnField(point.x, 0, point.z) then
        return fieldIdAt(point.x, point.z), "point de champ"
    end
    -- point de champ sur le chemin, devant l'entrée : le champ le plus proche de lui
    return ADUnloaderOtherField.nearestFieldTo(point.x, point.z), "champ proche du point"
end

-- champ le plus proche d'un point hors champ : anneaux de 4 m jusqu'à NEAREST_FIELD_RANGE, 16 directions
ADUnloaderOtherField.NEAREST_FIELD_RANGE = 60 -- m
ADUnloaderOtherField.nearestCache = {}
function ADUnloaderOtherField.nearestFieldTo(px, pz)
    local key = string.format("%d_%d", math.floor(px), math.floor(pz))
    local cached = ADUnloaderOtherField.nearestCache[key]
    if cached ~= nil then
        return cached ~= false and cached or nil
    end
    local found = nil
    for r = 4, ADUnloaderOtherField.NEAREST_FIELD_RANGE, 4 do
        for i = 0, 15 do
            local a = i * math.pi / 8
            local x, z = px + math.cos(a) * r, pz + math.sin(a) * r
            if AutoDrive.checkIsOnField(x, 0, z) then
                found = fieldIdAt(x, z)
                if found ~= nil then
                    break
                end
            end
        end
        if found ~= nil then
            break
        end
    end
    ADUnloaderOtherField.nearestCache[key] = found or false
    return found
end

-- vrai si la benne est sur un champ dont le numéro n'est pas celui du champ de référence
function ADUnloaderOtherField.isOnOtherField(vehicle, harvester)
    if PathFinderModule == nil then
        return false
    end
    local ok, result = pcall(function()
        local own = fieldAtNode(vehicle)
        if own == nil then
            return false
        end
        local ref = ADUnloaderOtherField.referenceField(vehicle, harvester)
        return ref ~= nil and own ~= ref
    end)
    return ok and result == true
end

local function fieldLabel(x, z)
    return tostring(fieldIdAt(x, z) or "?")
end

function ADUnloaderOtherField.log(vehicle, text)
    local name = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil and vehicle.ad.stateModule:getName() or "?"
    print(string.format("[AD-AutreChamp] %s : %s", tostring(name), text))
end

-- (1.2.0.8) une ligne par mise en attente sur un champ : champ de la benne, champ de référence (ou inconnu)
function ADUnloaderOtherField.logCheck(mode)
    local ok, text = pcall(function()
        local x, _, z = getWorldTranslation(mode.vehicle.components[1].node)
        if not AutoDrive.checkIsOnField(x, 0, z) then
            return nil
        end
        local ref, source = ADUnloaderOtherField.referenceField(mode.vehicle, mode.combine)
        if ref == nil then
            return string.format("attente sur le champ %s, champ visé inconnu (pas de détour)", fieldLabel(x, z))
        end
        return string.format("attente sur le champ %s, champ visé %s (%s)", fieldLabel(x, z), tostring(ref), tostring(source))
    end)
    if ok and text ~= nil then
        ADUnloaderOtherField.log(mode.vehicle, text)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Mise en attente : sur un autre champ, d'abord vers le point du champ
-- ------------------------------------------------------------------------------------------------------------
function CombineUnloaderMode:redirectFromOtherField(keepCombine)
    if keepCombine == true then
        return false
    end
    -- arrivée d'un détour déjà fait : on attend sur place (pas de boucle)
    if self.fpOtherFieldRedirect then
        self.fpOtherFieldRedirect = nil
        if ADUnloaderOtherField.isOnOtherField(self.vehicle, self.combine) then
            self.vehicle.ad.fpOtherFieldGaveUp = true
            ADUnloaderOtherField.log(self.vehicle, "toujours sur un autre champ après le détour, attente sur place")
        end
        return false
    end
    local _, _, filledToUnload, _ = AutoDrive.getAllFillLevels(self.trailers)
    if filledToUnload then
        return false -- pleine : setToWaitForCall la fait partir vider comme avant
    end
    if not ADUnloaderOtherField.isOnOtherField(self.vehicle, self.combine) then
        self.vehicle.ad.fpOtherFieldGaveUp = nil
        ADUnloaderOtherField.logCheck(self) -- (1.2.0.8) diagnostic : champ de la benne et champ de référence
        return false
    end
    local marker = firstMarkerOf(self.vehicle)
    local point = marker ~= nil and ADGraphManager:getWayPointById(marker.id) or nil
    if point == nil then
        return false
    end
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    if MathUtil.vector2Length(x - point.x, z - point.z) < ADUnloaderOtherField.MIN_DISTANCE then
        return false
    end
    ADUnloaderOtherField.log(self.vehicle, string.format("sur le champ %s, pas celui de la machine : sortie et trajet par le réseau vers %s",
        fieldLabel(x, z), tostring(marker.name)))
    self.combine = nil
    self.fpOtherFieldRedirect = true
    local task = DriveToDestinationTask:new(self.vehicle, marker.id)
    if ADDriveGoal ~= nil then ADDriveGoal.set(task, "AD_fpGoal_back", marker.name) end -- but affiché dans l'ATH, voir DriveGoal.lua
    self.state = self.STATE_DRIVE_TO_START
    self.vehicle.ad.taskModule:addTask(task)
    return true
end

local setToWaitForCall = CombineUnloaderMode.setToWaitForCall
CombineUnloaderMode.setToWaitForCall = function(self, keepCombine)
    if self:redirectFromOtherField(keepCombine) then
        return
    end
    return setToWaitForCall(self, keepCombine)
end

local reset = CombineUnloaderMode.reset
CombineUnloaderMode.reset = function(self, ...)
    self.fpOtherFieldRedirect = nil
    if self.vehicle ~= nil and self.vehicle.ad ~= nil then
        self.vehicle.ad.fpOtherFieldGaveUp = nil
    end
    return reset(self, ...)
end

-- ------------------------------------------------------------------------------------------------------------
-- Appel de la machine : une benne encore sur un autre champ n'est pas choisie
-- ------------------------------------------------------------------------------------------------------------
local getClosestIdleUnloader = ADHarvestManager.getClosestIdleUnloader
ADHarvestManager.getClosestIdleUnloader = function(self, harvester)
    local skipped = nil
    if self.idleUnloaders ~= nil then
        for i = #self.idleUnloaders, 1, -1 do
            local u = self.idleUnloaders[i]
            if u ~= nil and u.ad ~= nil and not u.ad.fpOtherFieldGaveUp and ADUnloaderOtherField.isOnOtherField(u, harvester) then
                skipped = skipped or {}
                table.insert(skipped, 1, {index = i, unloader = u})
                table.remove(self.idleUnloaders, i)
            end
        end
    end
    local ok, result = pcall(getClosestIdleUnloader, self, harvester)
    if skipped ~= nil then
        for _, s in ipairs(skipped) do
            table.insert(self.idleUnloaders, math.min(s.index, #self.idleUnloaders + 1), s.unloader)
        end
    end
    if not ok then
        error(result)
    end
    return result
end
