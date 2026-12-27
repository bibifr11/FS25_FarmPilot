-- ============================================================================================================
-- FarmPilot : OneGroundFields.lua
-- Champs du jeu réunis sur un même sol (26 + 27 au Mechet) : un seul champ pour les bennes. Table globale ADOneGround.
--
-- Avant : le plan de la machine couvrait tout le sol, mais les bennes comparaient les numéros du jeu. Benne à l'entrée
-- côté 26, machine côté 27 : deux cartes des passages sans lien, sol du 26 refusé en Strict (« autre champ »), machine
-- pas trouvée à l'attente (« aucune machine de recolte au travail pour ce champ »).
--
-- Règles :
-- - les champs réunis sont ceux du plan (FPFieldGround.zones, FieldPlanGround.lua), jamais devinés ici ;
-- - tous leurs numéros valent le plus petit (ADOneGround.of) ; un champ seul garde le sien, rien ne change pour lui ;
-- - réunis une fois = réunis jusqu'à la fin de la partie (une zone relue ne les sépare pas) ;
-- - à la réunion : les cartes des passages déjà faites sont mises ensemble (traces gardées, scan refait).
--
-- Lu par : CombineUnloaderModeOtherField.lua (fieldIdAt), CombineUnloaderModePlaceGuard.lua,
-- PathFinderModuleTrackMap.lua (scan, écriture de la carte). Chargé avant eux (registerModes.lua). Logs [AD-Fin].
-- ============================================================================================================
ADOneGround = {}
local O = ADOneGround
O.CHECK_MS = 1000 -- ms entre deux lectures des zones du plan
O.first = {}      -- [numéro du jeu] = plus petit numéro du même sol (champs réunis seulement)
O.at = -math.huge

function O.numberOf(field)
    if type(field) ~= "table" then
        return nil
    end
    if field.getId ~= nil then
        local ok, id = pcall(field.getId, field)
        if ok and id ~= nil then
            return id
        end
    end
    return field.fieldId or field.id
end

-- ------------------------------------------------------------------------------------------------------------
-- Réunion
-- ------------------------------------------------------------------------------------------------------------
-- carte des passages de from ajoutée à celle de to : traces seulement, les cases du scan sont relues
local function joinMaps(to, from)
    if ADTrackMap == nil or ADTrackMap.fields == nil then
        return
    end
    local out = {points = {}, hash = {}, count = 0}
    for _, id in ipairs({to, from}) do
        local map = ADTrackMap.fields[id]
        local index = {}
        for i, p in ipairs(map ~= nil and map.points or {}) do
            if not p.scan and out.count < ADTrackMap.MAX_POINTS then
                out.count = out.count + 1
                out.points[out.count] = {x = p.x, z = p.z, w = p.w, prev = p.prev, next = p.next}
                index[i] = out.count
            end
        end
        for _, k in pairs(index) do
            local p = out.points[k]
            p.prev, p.next = index[p.prev or 0], index[p.next or 0]
            local key = math.floor(p.x / ADTrackMap.HASH) * 100000 + math.floor(p.z / ADTrackMap.HASH)
            local bucket = out.hash[key] or {}
            out.hash[key] = bucket
            bucket[#bucket + 1] = k
        end
        ADTrackMap.fields[id], ADTrackMap.scans[id] = nil, nil
    end
    if out.count > 0 then
        ADTrackMap.fields[to] = out
    end
    ADTrackMap.last = {}
end

local function join(numbers)
    table.sort(numbers)
    local to, changed = O.first[numbers[1]] or numbers[1], false
    for _, n in ipairs(numbers) do
        to = math.min(to, O.first[n] or n)
    end
    for _, n in ipairs(numbers) do
        local old = O.first[n] or n
        if old ~= to then
            changed = true
            for k, v in pairs(O.first) do
                if v == old then
                    O.first[k] = to
                end
            end
            joinMaps(to, old)
        end
        O.first[n] = to
    end
    if changed then
        print(string.format("[AD-Fin] champs %s sur le meme sol : un seul champ pour les bennes (numero %s), cartes des passages reunies",
            table.concat(numbers, " + "), tostring(to)))
    end
    return changed
end

function O.refresh()
    if FPFieldGround == nil or FPFieldGround.zones == nil then
        return
    end
    local changed, seen = false, {}
    for _, zone in pairs(FPFieldGround.zones) do
        if type(zone) == "table" and not seen[zone] and not zone.failed and type(zone.members) == "table" then
            seen[zone] = true
            local numbers = {}
            for field, _ in pairs(zone.members) do
                local n = O.numberOf(field)
                if type(n) == "number" then
                    numbers[#numbers + 1] = n
                end
            end
            if #numbers > 1 and join(numbers) then
                changed = true
            end
        end
    end
    if changed then
        -- numéros déjà gardés : relus
        if ADUnloaderOtherField ~= nil then
            ADUnloaderOtherField.nearestCache = {}
        end
        local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
        for _, vehicle in pairs(system ~= nil and system.vehicles or {}) do
            if vehicle.ad ~= nil then
                vehicle.ad.fpHudField = nil
            end
        end
    end
end

-- numéro du champ pour les bennes
function O.of(number)
    local now = g_time or 0
    if now - O.at >= O.CHECK_MS or now < O.at then
        O.at = now
        O.refresh()
    end
    return number ~= nil and O.first[number] or number
end

-- deux champs du jeu (objets) sur le même sol
function O.same(a, b)
    local n = a ~= nil and b ~= nil and O.of(O.numberOf(a)) or nil
    return n ~= nil and n == O.of(O.numberOf(b))
end

-- ------------------------------------------------------------------------------------------------------------
-- Carte des passages : scan de tout le sol
-- ------------------------------------------------------------------------------------------------------------
-- cadre du scan étendu aux autres champs du même sol ; scan.parts = tous ces champs (nil : champ seul)
function O.widenScan(scan, field)
    local c = ADTrackMap.SCAN_CELL
    for _, o in ipairs(PathFinderModule.getFieldOutlines()) do
        if o.field ~= scan.outline and O.of(O.numberOf(o.field)) == field then
            scan.parts = scan.parts or {[scan.outline] = true}
            scan.parts[o.field] = true
            scan.minIx, scan.maxIx = math.min(scan.minIx, math.floor(o.minX / c)), math.max(scan.maxIx, math.ceil(o.maxX / c))
            scan.minIz, scan.maxIz = math.min(scan.minIz, math.floor(o.minZ / c)), math.max(scan.maxIz, math.ceil(o.maxZ / c))
        end
    end
end

-- case du scan sur ce sol : dans un de ses champs, ou entre eux (hors de tout contour du jeu, sol de champ, même numéro)
function O.inScan(scan, x, z, field)
    local at = PathFinderModule.getFieldAtPosition(x, z)
    if at == scan.outline then
        return true
    end
    if scan.parts == nil then
        return false
    end
    if at ~= nil then
        return scan.parts[at] == true
    end
    return PathFinderModule.getMapOnFieldAt(x, z) == true and ADUnloaderOtherField.fieldIdAt(x, z) == field
end

-- écriture de la carte (version privée) : M machine de récolte, B benne, P place refusée sous le bras
function O.dumpVehicles(lines, field)
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    for _, vehicle in pairs(system ~= nil and system.vehicles or {}) do
        local sort = vehicle.spec_combine ~= nil and "M" or nil
        local ad = vehicle.ad
        if sort == nil and ad ~= nil and ad.stateModule ~= nil and ad.stateModule:isActive() and ad.stateModule:getMode() == AutoDrive.MODE_UNLOAD then
            sort = "B"
        end
        if sort ~= nil and vehicle.components ~= nil and vehicle.components[1] ~= nil then
            local x, _, z = getWorldTranslation(vehicle.components[1].node)
            lines[#lines + 1] = string.format("%.1f;%.1f;%s", x, z, sort)
            local p = sort == "B" and ad.pathFinderModule ~= nil and ad.pathFinderModule.fpPipeInCrop or nil
            if p ~= nil then
                lines[#lines + 1] = string.format("%.1f;%.1f;P", p.x, p.z)
            end
        end
    end
end
