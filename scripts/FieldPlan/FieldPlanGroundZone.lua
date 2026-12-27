-- [morceau] Zone : zone du champ, îlots, bord, distance. Suite de FieldPlanGround.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanGround -- [morceau]
local FG, trace, call, numberOf, inside, signedArea = fpp.FG, fpp.trace, fpp.call, fpp.numberOf, fpp.inside, fpp.signedArea -- [morceau]
local store = fpp.store -- [morceau]
local floor, abs, huge = math.floor, math.abs, math.huge -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Zones gardées (une par sol continu, retrouvée par chacun de ses champs du jeu)
-- ------------------------------------------------------------------------------------------------------------
FG.zones = setmetatable({}, { __mode = "k" })    -- champ du jeu -> zone
FG.pending = {}                                   -- calculs étalés en cours : { job, field }

-- (01/12) vigne sans champ du jeu (FieldPlanVines.lua, champ de remplacement) : zone = son contour, rien à lire au sol
local function vineZone(field)
    local z = FG.zones[field]
    if z == nil then
        z = { boundary = field.boundary, members = { [field] = true }, nums = { field.fieldId },
            area = math.abs(signedArea(field.boundary)), reads = 0, rawCount = #field.boundary, nodes = 0, byGame = true, vine = true }
        FG.zones[field] = z
        trace("champ %s : vigne sans champ du jeu, contour pris sur les rangs (%d points, %.2f ha)", tostring(field.fieldId), #field.boundary, z.area / 10000)
    end
    return z
end

-- zone du champ du jeu (calculée maintenant si besoin) ; nil si illisible
function FG.zoneOf(field)
    if field ~= nil and field.fpVine ~= nil then
        return vineZone(field)
    end
    if field == nil or not FG.available() then
        return nil
    end
    local z = FG.zones[field]
    if z == nil then
        local job = nil
        for i, p in ipairs(FG.pending) do
            if p.field == field then
                job = p.job
                table.remove(FG.pending, i)
                break
            end
        end
        job = job or FG.newJob(field)
        if job == nil then
            return nil
        end
        job:step(nil)
        z = store(job)
        -- (28/11, 1.4.1.1 champ 58) contour lu au sol faute de temps (fenêtre, reprise au chargement) : le détecteur du
        -- jeu repart en calcul étalé et remplace ce contour quand il a fini (le plan rangé devient périmé et est refait)
        if job.syncSoil then
            local again = FG.newJob(field)
            if again ~= nil then
                FG.pending[#FG.pending + 1] = { field = field, job = again }
                trace("champ %s : détecteur du jeu relancé en calcul étalé, il remplacera le contour lu au sol", tostring(numberOf(field)))
            end
        end
    end
    if z.failed then
        return nil
    end
    return z
end

-- calcul étalé lancé d'avance (destination connue)
function FG.request(field)
    if field == nil or field.fpVine ~= nil or not FG.available() or FG.zones[field] ~= nil then
        return
    end
    for _, p in ipairs(FG.pending) do
        if p.field == field then
            return
        end
    end
    local job = FG.newJob(field)
    if job ~= nil then
        FG.pending[#FG.pending + 1] = { field = field, job = job }
    end
end

-- (28/11) attente au départ d'un travail : jamais avant START_WAIT_MS de partie (jeu et mods démarrés), puis tant que
-- le détecteur du jeu n'a pas fini le contour du champ (calcul étalé, jeu pas figé), au plus CONTOUR_WAIT_MS ;
-- sans attente le contour était lu au sol (bord en escalier, tours de bord en zigzag, champ 7)
FG.START_WAIT_MS = 0 -- plus d'attente fixe : départ dès que le contour du détecteur du jeu est prêt (au plus CONTOUR_WAIT_MS)
FG.CONTOUR_WAIT_MS = 15000
-- true tant qu'il faut attendre pour ce champ ; waited = ms déjà attendues
function FG.mustWait(field, waited)
    if field == nil or field.fpVine ~= nil or not FG.available() then
        return false
    end
    if (waited or 0) >= FG.CONTOUR_WAIT_MS then
        if FG.zones[field] == nil then
            trace("champ %s : contour du détecteur du jeu pas prêt après %.0f s d'attente, départ quand même", tostring(numberOf(field)), (waited or 0) / 1000)
        end
        return false
    end
    -- (28/11, 1.4.1.0 champ 7) contour lu au sol faute de temps (plan rangé repris au chargement) : oublié, refait par
    -- le détecteur du jeu en calcul étalé
    local z = FG.zones[field]
    if z ~= nil and z.syncSoil then
        for f, zz in pairs(FG.zones) do
            if zz == z then
                FG.zones[f] = nil
            end
        end
        trace("champ %s : contour lu au sol faute de temps oublié, refait par le détecteur du jeu", tostring(numberOf(field)))
    end
    if (FG.clock or 0) < FG.START_WAIT_MS then
        FG.request(field)
        return true
    end
    if FG.zones[field] ~= nil then
        return false
    end
    FG.request(field)
    return true
end

-- oublie les zones (sol changé : champ labouré, acheté)
function FG.reset()
    FG.zones = setmetatable({}, { __mode = "k" })
    FG.pending = {}
    FG.prepared, FG.sinceStart = nil, 0
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- contour du travail pour le champ du jeu `field` : sol continu, sinon contour du jeu ; {{x,z}} (copie), zone ou nil
-- [FP-DEBUT plan-ilots] îlots du champ (copie) : { { {x, z}, ... }, ... } ; liste vide si aucun ou pas lus
function FG.islandsOf(field)
    local out = {}
    local z = FG.zoneOf(field)
    if z ~= nil and type(z.islands) == "table" then
        for k, isl in ipairs(z.islands) do
            local c = {}
            for i, p in ipairs(isl) do
                c[i] = { x = p.x, z = p.z }
            end
            out[k] = c
        end
    end
    return out
end
-- [FP-FIN plan-ilots]

function FG.boundaryOf(field)
    if field ~= nil and FG.zones[field] ~= nil then
        call(FG.recheck, field)
    end
    local z = FG.zoneOf(field)
    if z ~= nil and z.boundary ~= nil and #z.boundary >= 3 then
        local out = {}
        for i, p in ipairs(z.boundary) do
            out[i] = { x = p.x, z = p.z }
        end
        return out, z
    end
    local poly = FG.gamePolygon(field)
    if poly == nil then
        return nil
    end
    return FG.shape(poly), nil
end

-- deux champs du jeu sur le même sol continu (la bordure permise ne prend pas l'un pour le voisin de l'autre)
function FG.sameGround(a, b)
    if a == nil or b == nil then
        return false
    end
    if a == b then
        return true
    end
    local z = FG.zones[a]
    return z ~= nil and not z.failed and z.members ~= nil and z.members[b] == true
end

-- distance de (x, z) à la zone du champ (0 dedans) ; nil si zone illisible
function FG.distanceTo(field, x, z)
    local zone = FG.zoneOf(field)
    if zone == nil then
        return nil
    end
    local b = zone.boundary
    if inside(b, x, z) then
        return 0, x, z
    end
    local best, bx, bz = huge, nil, nil
    for i = 1, #b do
        local p, q = b[i], b[i % #b + 1]
        local dx, dz = q.x - p.x, q.z - p.z
        local l2 = dx * dx + dz * dz
        local t = l2 > 0 and math.max(0, math.min(1, ((x - p.x) * dx + (z - p.z) * dz) / l2)) or 0
        local px, pz = p.x + dx * t, p.z + dz * t
        local d = math.sqrt((px - x) ^ 2 + (pz - z) ^ 2)
        if d < best then
            best, bx, bz = d, px, pz
        end
    end
    return best, bx, bz
end

function FG.lookAhead()
    local mission = g_currentMission
    local vehicle = nil
    if g_localPlayer ~= nil and g_localPlayer.getCurrentVehicle ~= nil then
        local ok, v = call(g_localPlayer.getCurrentVehicle, g_localPlayer)
        vehicle = ok and v or nil
    end
    if vehicle == nil and mission ~= nil then
        vehicle = mission.controlledVehicle
    end
    if vehicle == nil or vehicle.ad == nil or ADAutonomousManager == nil or ADAutonomousManager.markerFieldNumbers == nil then
        return
    end
    local ok, wanted = call(ADAutonomousManager.markerFieldNumbers, vehicle)
    if not ok or type(wanted) ~= "table" then
        return
    end
    for _, n in ipairs(wanted) do
        local f = FG.fieldById(n)
        if f ~= nil then
            FG.request(f)
        end
    end
end
function FG.prepareOwned()
    local mission = g_currentMission
    local farmId = mission ~= nil and mission.getFarmId ~= nil and select(2, call(mission.getFarmId, mission)) or nil
    local fm = g_farmlandManager
    if farmId == nil or fm == nil or fm.getFarmlandOwner == nil then
        return 0
    end
    local n = 0
    for _, f in ipairs(FG.fields()) do
        local land = f.farmland
        local id = type(land) == "table" and land.id or nil
        if id ~= nil then
            local ok, owner = call(fm.getFarmlandOwner, fm, id)
            if ok and owner == farmId and FG.zones[f] == nil then
                FG.request(f)
                n = n + 1
            end
        end
    end
    return n
end
