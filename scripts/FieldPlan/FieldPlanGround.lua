-- ============================================================================================================
-- FarmPilot : FieldPlanGround.lua
-- Contour du champ réellement cultivé (sol de champ continu) autour d'un champ du jeu (18/11/2026).
--
-- Règles appliquées :
-- - le contour du travail n'est pas celui d'un numéro de champ du jeu mais celui du sol de champ continu qui
--   l'entoure, comme le jeu le connaît (FSDensityMapUtil.getFieldDataAtWorldPosition) : des champs achetés et
--   labourés d'un seul tenant (Le Mechet : 52, 53, 54 et 55 réunis par le joueur) ne font qu'un contour ;
-- - on s'arrête où le sol n'est plus du champ (chemin, haie, herbe, bande entre deux champs), à la parcelle d'un
--   autre propriétaire (jamais le champ du voisin, même si son sol touche le nôtre) et, pour un champ cultivé, à la
--   prairie qui le touche (sol de champ pour le jeu) ; les points du champ du jeu lui-même sont toujours pris ;
-- - le numéro (« Champ 52 ») sert seulement à trouver le départ : les points du champ du jeu sur du sol de champ ;
-- - même contour pour tout le monde : plan (générateur), bordure permise, chercheur de chemin pendant le travail,
--   fenêtre et aperçu (FPFieldGround.boundaryOf). Il est déjà simplifié comme le fait le générateur (même
--   fonction, même tolérance) : même nombre de points partout ;
-- - champs du jeu « du même sol » (FPFieldGround.sameGround) : la bordure permise ne les prend pas pour un champ
--   voisin ;
-- - léger : sol lu sur une grille de STEP m (remplissage), bord affiné par dichotomie (REFINE lectures), calcul une
--   fois puis gardé pour chaque champ du jeu de la zone ; calcul étalé sur plusieurs images (STEP_BUDGET lectures
--   par image) quand la destination est connue à l'avance, fini d'un coup seulement si quelqu'un en a besoin tout
--   de suite ;
-- - (19/11) contour du jeu gardé seulement si le sol ne le dépasse nulle part de plus de SAME_OUT : une culture qui
--   déborde de 2-3 m du polygone du jeu (Champ 80, luzerne) laissait sinon une bande debout au 1er tour (sur un
--   grand champ, ou d'un seul côté, l'écart d'aire reste sous SAME_AREA) ;
-- - rien de lisible (pas de carte du sol, champ sans sol de champ, zone trop grande) : contour du champ du jeu,
--   simplifié de la même façon (comme avant) ;
-- - (28/11) d'abord le détecteur de champ du jeu (celui de l'ouvrier : FieldCourseField.generateAtPosition,
--   étalé sur plusieurs images), comme le mod de référence ; il suit le vrai bord du sol, une bande d'herbe entre
--   deux champs le coupe. Refusé (trace) s'il prend un champ d'un autre propriétaire, une prairie touchant un champ
--   cultivé, ou moins de MEMBER_SHARE de notre champ du jeu ; échec ou refus : lecture du sol ci-dessous (secours) ;
-- - traces privées « [FP-Plan] » (ADTraces).
--
-- Branché par : register.lua (liste FieldPlan, après FieldPlanGeometry) ; AutonomousManagerFields.lua (markerField :
-- champ du numéro atteint par son sol) ; AutonomousFieldWork.lua (fieldOf), FieldPlanWindowAhead.lua
-- (destinationField), FieldPlanPreview.lua (fieldUnder), FieldPlanBorder.lua (fieldBoundary, champ voisin).
-- Testé hors jeu : tools/tests/fieldplan/test_champ_destination.lua.
-- ============================================================================================================

FPFieldGround = {}
local FG = FPFieldGround

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FG.STEP = 4.0            -- m : grille de lecture du sol (remplissage)
FG.REFINE = 5            -- (19/11) lectures par point du bord (dichotomie : 4 m -> 0,125 m ; à 0,5 m, le
                         -- débord de 0,2 m du 1er tour pouvait tomber à rien d'un côté)
FG.LINK_STEP = 0.5       -- (28/11) m : lecture du sol entre deux points de grille voisins (bande d'herbe étroite)
FG.GAME_DETECT = true    -- (28/11) détecteur de champ du jeu d'abord, lecture du sol en secours
FG.GAME_BUDGET = 0.00025 -- part de temps donnée au détecteur du jeu à chaque mise à jour (valeur du mod de référence)
FG.GAME_MAX_UPDATES = 600 -- mises à jour du détecteur au plus (étalé : une par image, 10 s environ) ; au-delà : lecture du sol
FG.GAME_SYNC_UPDATES = 400 -- mises à jour d'un coup quand le contour est demandé tout de suite
FG.MAX_NODES = 40000     -- points de grille au plus (64 ha à 4 m) ; au-delà : contour du champ du jeu
FG.MEMBER_SHARE = 0.5    -- part d'un champ du jeu dans la zone pour qu'il en fasse partie
FG.STEP_BUDGET = 300     -- lectures du sol par image pour un calcul étalé
FG.CORNER_BEVEL = 1.6   -- biseau de coin : au plus 1,6 pas de grille
FG.CORNER_SIDE = 2.5    -- côtés autour du biseau : au moins 2,5 pas de grille
FG.SAME_AREA = 0.05     -- un seul champ du jeu, sol à 5 % de sa surface : son contour du jeu (exact)
FG.SAME_OUT = 0.5       -- (19/11) ... et sol jamais plus de 0,5 m au-delà de ce contour (sinon contour du sol)
FG.TOL = 0.5             -- m : simplification (même valeur que FPPlan.BOUNDARY_TOL, lue si présente)
FG.PREFETCH_MS = 1000    -- ms entre deux regards sur la destination du véhicule conduit

local floor, abs, huge = math.floor, math.abs, math.huge

local function trace(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    local text = "[FP-Plan] " .. (ok and s or tostring(fmt))
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(text)
    end
    if FG.ECHO then
        print(text)
    end
end

local function call(f, ...)
    if FarmPilotCall ~= nil then
        return FarmPilotCall(f, ...)
    end
    return pcall(f, ...)
end

-- ------------------------------------------------------------------------------------------------------------
-- Lectures du jeu (remplaçables par les essais hors jeu)
-- ------------------------------------------------------------------------------------------------------------
-- sol de champ en (x, z)
function FG.isFieldGround(x, z)
    if FSDensityMapUtil == nil or FSDensityMapUtil.getFieldDataAtWorldPosition == nil then
        return false
    end
    local ok, onField = call(FSDensityMapUtil.getFieldDataAtWorldPosition, x, 0, z)
    return ok and onField == true
end

-- propriétaire de la parcelle en (x, z) (nil : inconnu)
function FG.ownerAt(x, z)
    local fm = g_farmlandManager
    if fm == nil or fm.getFarmlandIdAtWorldPosition == nil or fm.getFarmlandOwner == nil then
        return nil
    end
    local ok, id = call(fm.getFarmlandIdAtWorldPosition, fm, x, z)
    if not ok or id == nil then
        return nil
    end
    local okO, owner = call(fm.getFarmlandOwner, fm, id)
    return okO and owner or nil
end

-- sol d'herbe (prairie, luzerne, herbe semée) en (x, z) ; nil si illisible
function FG.isGrass(x, z)
    if PathFinderModule == nil or PathFinderModule.readCropSample == nil then
        return nil
    end
    local ok, _, grass = call(PathFinderModule.readCropSample, x, z)
    if not ok then
        return nil
    end
    -- (28/11, champ 27 : radis fourrager sur le champ 26 cultivé avec le 27, contour coupé à la culture) couvert
    -- végétal = roulable comme l'herbe pour les trajets, mais c'est du champ cultivé, pas une prairie
    if grass == true and AutoDrive ~= nil and AutoDrive.isCoverCrop ~= nil and FSDensityMapUtil ~= nil
        and FSDensityMapUtil.getFruitTypeIndexAtWorldPos ~= nil then
        local okF, fruit = call(FSDensityMapUtil.getFruitTypeIndexAtWorldPos, x, z)
        if okF and fruit ~= nil and fruit ~= 0 then
            local okC, cover = call(AutoDrive.isCoverCrop, fruit)
            if okC and cover == true then
                return false
            end
        end
    end
    return grass == true
end

-- lecture du sol possible
function FG.available()
    return FSDensityMapUtil ~= nil and FSDensityMapUtil.getFieldDataAtWorldPosition ~= nil
end

-- champs du jeu (liste)
function FG.fields()
    local list = {}
    local fm = g_fieldManager
    local src = fm ~= nil and (fm.fields or (fm.getFields ~= nil and fm:getFields())) or nil
    if type(src) == "table" then
        for _, f in pairs(src) do
            list[#list + 1] = f
        end
    end
    return list
end

-- numéro d'un champ du jeu
local function numberOf(field)
    if ADAutonomousManager ~= nil and ADAutonomousManager.fieldNumber ~= nil then
        local ok, n = call(ADAutonomousManager.fieldNumber, field)
        if ok then
            return n
        end
    end
    return field ~= nil and (field.fieldId or field.id) or nil
end

-- champ du jeu portant ce numéro (nil s'il n'existe pas)
function FG.fieldById(num)
    num = tonumber(num)
    if num == nil then
        return nil
    end
    for _, f in ipairs(FG.fields()) do
        if tonumber(numberOf(f)) == num then
            return f
        end
    end
    return nil
end

-- contour du champ du jeu (points du jeu) {{x,z}} ou nil
function FG.gamePolygon(field)
    if field == nil or FieldPointGenerator == nil or FieldPointGenerator.getFieldWorldPoints == nil then
        return nil
    end
    local ok, pts = call(FieldPointGenerator.getFieldWorldPoints, FieldPointGenerator, field)
    if not ok or type(pts) ~= "table" or #pts < 3 then
        return nil
    end
    local out = {}
    for i, p in ipairs(pts) do
        out[i] = { x = p.x, z = p.z }
    end
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils de géométrie
-- ------------------------------------------------------------------------------------------------------------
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

local function bbox(poly)
    local b = { minX = huge, maxX = -huge, minZ = huge, maxZ = -huge }
    for _, p in ipairs(poly) do
        b.minX, b.maxX = math.min(b.minX, p.x), math.max(b.maxX, p.x)
        b.minZ, b.maxZ = math.min(b.minZ, p.z), math.max(b.maxZ, p.z)
    end
    return b
end

local function signedArea(poly)
    local s = 0
    for i = 1, #poly do
        local a, b = poly[i], poly[i % #poly + 1]
        s = s + a.x * b.z - b.x * a.z
    end
    return s / 2
end

-- mise en forme commune (même chaîne que le générateur : nettoyage, simplification, nettoyage, sens direct)
function FG.shape(poly)
    if poly == nil or #poly < 3 then
        return poly
    end
    local G = FPPlanGeometry
    local out = poly
    if FPPlanSlit ~= nil then
        out = FPPlanSlit.remove(out) -- (18/11) petit trou relié au bord, fente de largeur nulle : retirés (FieldPlanSlit.lua)
    end
    if G ~= nil and G.clean ~= nil and G.simplify ~= nil then
        local tol = (FPPlan ~= nil and FPPlan.BOUNDARY_TOL) or FG.TOL
        out = G.clean(out)
        out = G.simplify(out, tol)
        if G.dezigzag ~= nil then -- [FP contour-dents-de-scie] (17/12) même redressement que le générateur
            out = G.dezigzag(out, (FPPlan ~= nil and FPPlan.ZIGZAG_EDGE) or 8.0, (FPPlan ~= nil and FPPlan.ZIGZAG_TOL) or 2.5)
        end
        out = G.clean(out)
    end
    if #out >= 3 and signedArea(out) < 0 then
        local r = {}
        for i = #out, 1, -1 do
            r[#r + 1] = { x = out[i].x, z = out[i].z }
        end
        out = r
    end
    local clean = {}
    for i, p in ipairs(out) do
        clean[i] = { x = p.x, z = p.z }
    end
    return clean
end

-- ------------------------------------------------------------------------------------------------------------
-- Calcul de la zone (étalé) : remplissage du sol depuis le champ du jeu, puis bord (carrés marchants) affiné
-- ------------------------------------------------------------------------------------------------------------
local function key(ix, iz)
    return (ix + 100000) * 200000 + (iz + 100000)
end

local Job = {}
Job.__index = Job

-- job pour le champ du jeu `field` (nil si son contour est illisible)
function FG.newJob(field)
    local poly = FG.gamePolygon(field)
    if poly == nil then
        return nil
    end
    local self = setmetatable({ field = field, poly = poly, phase = "seed", reads = 0, cells = {}, count = 0,
        queue = {}, head = 1, visited = {}, cache = {} }, Job)
    return self
end

-- sol permis en (x, z) : sol de champ, même propriétaire que le départ
function Job:ok(x, z)
    self.reads = self.reads + 1
    if not FG.isFieldGround(x, z) then
        return false
    end
    if self.stopGrass and FG.isGrass(x, z) == true then
        if not self.grassLogged then -- (28/11) raison de l'arrêt écrite une fois
            self.grassLogged = true
            trace("champ %s : sol de champ arrêté à la prairie en (%.0f, %.0f)", tostring(numberOf(self.field)), x, z)
        end
        return false -- champ cultivé : on s'arrête à la prairie qui le touche
    end
    if self.owner ~= nil then
        local o = FG.ownerAt(x, z)
        if o ~= nil and o ~= self.owner then
            if not self.ownerLogged then -- (28/11) raison de l'arrêt écrite une fois
                self.ownerLogged = true
                trace("champ %s : sol de champ arrêté à une parcelle d'un autre propriétaire en (%.0f, %.0f)", tostring(numberOf(self.field)), x, z)
            end
            return false
        end
    end
    return true
end

function Job:node(ix, iz)
    local k = key(ix, iz)
    local v = self.cache[k]
    if v == nil then
        v = self:ok(ix * FG.STEP, iz * FG.STEP)
        self.cache[k] = v
    end
    return v
end

-- (28/11, champs 76/77 : bande d'herbe de 2 m entre les deux, sautée par la grille de 4 m)
-- passage entre deux points de grille voisins : sol permis tous les FG.LINK_STEP mètres entre eux.
-- Une bande d'herbe ou de chemin, même étroite, coupe le passage. Pas relu dans le champ du jeu.
function Job:link(ix, iz, nx, nz)
    local s = FG.STEP
    if inside(self.poly, ix * s, iz * s) and inside(self.poly, nx * s, nz * s) then
        return true
    end
    local n = math.max(2, math.ceil(s / FG.LINK_STEP))
    for i = 1, n - 1 do
        local t = i / n
        if not self:ok((ix + (nx - ix) * t) * s, (iz + (nz - iz) * t) * s) then
            if not self.cutLogged then
                self.cutLogged = true
                trace("champ %s : sol de champ coupé par une bande étroite en (%.0f, %.0f)", tostring(numberOf(self.field)), (ix + (nx - ix) * t) * s, (iz + (nz - iz) * t) * s)
            end
            return false
        end
    end
    return true
end

-- départ : points de grille dans le champ du jeu, sur du sol de champ ; propriétaire = celui du plus grand nombre
function Job:seed()
    local s = FG.STEP
    local b = bbox(self.poly)
    local owners, seeds, grass = {}, {}, 0
    for ix = math.ceil(b.minX / s), floor(b.maxX / s) do
        for iz = math.ceil(b.minZ / s), floor(b.maxZ / s) do
            if inside(self.poly, ix * s, iz * s) then
                self.reads = self.reads + 1
                if FG.isFieldGround(ix * s, iz * s) then
                    seeds[#seeds + 1] = { ix, iz }
                    if FG.isGrass(ix * s, iz * s) == true then
                        grass = grass + 1
                    end
                    local o = FG.ownerAt(ix * s, iz * s)
                    if o ~= nil then
                        owners[o] = (owners[o] or 0) + 1
                    end
                end
            end
        end
    end
    local best, bestN = nil, 0
    for o, n in pairs(owners) do
        if n > bestN or (n == bestN and tostring(o) < tostring(best)) then
            best, bestN = o, n
        end
    end
    self.owner = best
    self.stopGrass = #seeds > 0 and grass * 2 < #seeds -- champ cultivé (pas une prairie) : la prairie voisine n'en est pas
    self.seedCount = #seeds
    for _, sd in ipairs(seeds) do
        local k = key(sd[1], sd[2])
        if not self.visited[k] then
            self.visited[k] = true
            self.cache[k] = true -- dans le champ du jeu : toujours à nous
            self.queue[#self.queue + 1] = sd[1]
            self.queue[#self.queue + 1] = sd[2]
        end
    end
    self.phase = #seeds > 0 and "fill" or "fail"
    if #seeds > 0 and FG.GAME_DETECT and self:startGame(seeds) then
        self.phase = "game"
    end
    if #seeds == 0 then
        self.why = "pas de sol de champ dans le champ du jeu"
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (28/11) Détecteur de champ du jeu (celui de l'ouvrier), comme le mod de référence
-- ------------------------------------------------------------------------------------------------------------
-- véhicules à essayer pour les réglages du détecteur (celui conduit d'abord)
local function detectVehicles()
    local list = {}
    if g_localPlayer ~= nil and g_localPlayer.getCurrentVehicle ~= nil then
        local ok, v = call(g_localPlayer.getCurrentVehicle, g_localPlayer)
        if ok and v ~= nil then
            list[#list + 1] = v
        end
    end
    local mission = g_currentMission
    local all = mission ~= nil and mission.vehicleSystem ~= nil and mission.vehicleSystem.vehicles or nil
    if type(all) == "table" then
        for _, v in pairs(all) do
            if #list >= 6 then
                break
            end
            if v ~= list[1] and type(v) == "table" and v.getAIMarkers ~= nil then
                list[#list + 1] = v
            end
        end
    end
    return list
end

function Job:startGame(seeds)
    if FieldCourseField == nil or FieldCourseField.generateAtPosition == nil or FieldCourseSettings == nil
        or FieldCourseSettings.generate == nil then
        return false
    end
    -- départ : point de grille du champ du jeu le plus près du milieu de ses points
    local s = FG.STEP
    local mx, mz = 0, 0
    for _, sd in ipairs(seeds) do
        mx, mz = mx + sd[1] * s, mz + sd[2] * s
    end
    mx, mz = mx / #seeds, mz / #seeds
    local sx, sz, best = nil, nil, huge
    for _, sd in ipairs(seeds) do
        local d = (sd[1] * s - mx) ^ 2 + (sd[2] * s - mz) ^ 2
        if d < best then
            sx, sz, best = sd[1] * s, sd[2] * s, d
        end
    end
    local settings = nil
    for _, v in ipairs(detectVehicles()) do
        local ok, st = call(FieldCourseSettings.generate, v)
        if ok and st ~= nil then
            settings = st
            break
        end
    end
    if settings == nil then
        trace("champ %s : détecteur de champ du jeu : réglages impossibles (aucun véhicule), lecture du sol", tostring(numberOf(self.field)))
        return false
    end
    local job = self
    local ok, cf = call(FieldCourseField.generateAtPosition, sx, sz, settings, function(courseField, success)
        job.gameDone = true
        job.gameOk = success == true
        job.gameField = courseField
    end)
    if not ok or cf == nil then
        trace("champ %s : détecteur de champ du jeu pas lancé (%s), lecture du sol", tostring(numberOf(self.field)), tostring(cf))
        return false
    end
    self.course = cf
    self.gameUpdates = 0
    self.gameStart = { x = sx, z = sz }
    return true
end

-- polygone {x,z} d'une ligne de bord du jeu ({{x, z}, ...}, premier point répété à la fin)
local function lineToPoly(line)
    local out = {}
    if type(line) ~= "table" then
        return out
    end
    local n = #line
    for i = 1, n do
        local p = line[i]
        if type(p) == "table" then
            local x, z = p[1] or p.x, p[2] or p.z
            if x ~= nil and z ~= nil then
                out[#out + 1] = { x = x, z = z }
            end
        end
    end
    if #out > 1 and math.abs(out[1].x - out[#out].x) < 0.01 and math.abs(out[1].z - out[#out].z) < 0.01 then
        out[#out] = nil
    end
    return out
end

-- une mise à jour (ou `count`) du détecteur ; true quand il a fini (réussi, raté ou abandonné)
function Job:gameStep(dt, count)
    for _ = 1, count or 1 do
        if self.gameDone then
            break
        end
        self.gameUpdates = self.gameUpdates + 1
        local ok, running = call(self.course.update, self.course, dt or 16, FG.GAME_BUDGET)
        if not ok then
            trace("champ %s : détecteur de champ du jeu en erreur (%s), lecture du sol", tostring(numberOf(self.field)), tostring(running))
            self.gameDone, self.gameOk = true, false
        elseif running == false and not self.gameDone then
            self.gameDone, self.gameOk = true, false -- arrêté sans réponse
        elseif self.gameUpdates >= FG.GAME_MAX_UPDATES then
            trace("champ %s : détecteur de champ du jeu sans réponse après %d mises à jour, lecture du sol", tostring(numberOf(self.field)), self.gameUpdates)
            self.gameDone, self.gameOk = true, false
        end
    end
    if not self.gameDone then
        return false
    end
    self.course = nil
    local poly, islands = nil, {}
    if self.gameOk and self.gameField ~= nil then
        local root = self.gameField.fieldRootBoundary
        poly = lineToPoly(root ~= nil and root.boundaryLine or nil)
        for _, isl in ipairs(self.gameField.islands or {}) do
            local ip = lineToPoly(isl.rootBoundary ~= nil and isl.rootBoundary.boundaryLine or nil)
            if #ip >= 3 then
                islands[#islands + 1] = ip
            end
        end
    end
    self.gameField = nil
    local why = nil
    if not self.gameOk then
        why = "champ pas trouvé par le jeu"
    elseif poly == nil or #poly < 3 then
        why = "pas de contour"
    elseif not inside(poly, self.gameStart.x, self.gameStart.z) then
        why = "contour sans le point de départ"
    end
    if why == nil then
        why = self:gameMembers(poly)
    end
    if why ~= nil then
        trace("champ %s : détecteur de champ du jeu refusé (%s) après %d mises à jour, lecture du sol", tostring(numberOf(self.field)), why, self.gameUpdates)
        self.phase = "fill"
        return true
    end
    self.raw = poly
    self.rawCount = #poly
    self.gameIslands = islands
    self.area = abs(signedArea(poly))
    self.boundary = FG.shape(poly)
    self.byGame = true
    self.phase = "done"
    trace("champ %s : contour du détecteur de champ du jeu (%d points, %d îlot(s), %.1f ha) après %d mises à jour",
        tostring(numberOf(self.field)), #poly, #islands, self.area / 10000, self.gameUpdates)
    return true
end

-- champs du jeu dans le contour du détecteur (comme members) ; refus (texte) : autre propriétaire, prairie touchant
-- un champ cultivé, notre champ pas dedans
function Job:gameMembers(poly)
    local s = FG.STEP
    local zone = bbox(poly)
    local members, list = {}, {}
    for _, f in ipairs(FG.fields()) do
        local fp = f == self.field and self.poly or FG.gamePolygon(f)
        if fp ~= nil then
            local b = bbox(fp)
            if b.maxX >= zone.minX and b.minX <= zone.maxX and b.maxZ >= zone.minZ and b.minZ <= zone.maxZ then
                local n, hit, samples = 0, 0, {}
                for ix = math.ceil(b.minX / s), floor(b.maxX / s) do
                    for iz = math.ceil(b.minZ / s), floor(b.maxZ / s) do
                        if inside(fp, ix * s, iz * s) then
                            n = n + 1
                            if inside(poly, ix * s, iz * s) then
                                hit = hit + 1
                                if #samples < 9 and hit % 7 == 1 then
                                    samples[#samples + 1] = { ix * s, iz * s }
                                end
                            end
                        end
                    end
                end
                local share = n > 0 and hit / n or 0
                if f == self.field then
                    if share < FG.MEMBER_SHARE then
                        return string.format("notre champ dedans à %.0f %%", share * 100)
                    end
                    members[f] = true
                    list[#list + 1] = numberOf(f)
                elseif share >= FG.MEMBER_SHARE then
                    local grass = 0
                    for _, p in ipairs(samples) do
                        self.reads = self.reads + 1
                        if self.owner ~= nil then
                            local o = FG.ownerAt(p[1], p[2])
                            if o ~= nil and o ~= self.owner then
                                return string.format("champ %s d'un autre propriétaire", tostring(numberOf(f)))
                            end
                        end
                        if FG.isGrass(p[1], p[2]) == true then
                            grass = grass + 1
                        end
                    end
                    if self.stopGrass and #samples > 0 and grass * 2 >= #samples then
                        return string.format("prairie du champ %s", tostring(numberOf(f)))
                    end
                    members[f] = true
                    list[#list + 1] = numberOf(f)
                end
            end
        end
    end
    table.sort(list, function(a, b) return (tonumber(a) or 0) < (tonumber(b) or 0) end)
    self.members = members
    self.memberNums = list
    return nil
end

local DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

-- remplissage (4 voisins) jusqu'à épuisement ou budget
function Job:fill(budget)
    local q = self.queue
    while self.head < #q do
        if self.reads >= budget then
            return false
        end
        local ix, iz = q[self.head], q[self.head + 1]
        self.head = self.head + 2
        self.cells[key(ix, iz)] = true
        self.count = self.count + 1
        if self.minIx == nil then
            self.minIx, self.maxIx, self.minIz, self.maxIz = ix, ix, iz, iz
        else
            self.minIx, self.maxIx = math.min(self.minIx, ix), math.max(self.maxIx, ix)
            self.minIz, self.maxIz = math.min(self.minIz, iz), math.max(self.maxIz, iz)
        end
        if self.count >= FG.MAX_NODES then
            self.phase = "fail"
            self.why = string.format("zone de sol trop grande (%d points de grille)", self.count)
            return true
        end
        for _, d in ipairs(DIRS) do
            local nx, nz = ix + d[1], iz + d[2]
            local k = key(nx, nz)
            if not self.visited[k] then
                if not self:node(nx, nz) then
                    self.visited[k] = true
                elseif self:link(ix, iz, nx, nz) then
                    self.visited[k] = true
                    q[#q + 1] = nx
                    q[#q + 1] = nz
                end -- passage coupé : le point reste joignable par un autre voisin
            end
        end
    end
    self.phase = "edge"
    return true
end

-- point du bord sur l'arête de grille entre un point dedans (ax, az) et un point dehors (bx, bz), affiné
function Job:edgePoint(ax, az, bx, bz)
    local s = FG.STEP
    local ix0, iz0, ix1, iz1 = ax * s, az * s, bx * s, bz * s
    if self.cache[key(bx, bz)] == true then
        -- (28/11) point dehors sur du sol permis : passage coupé par une bande étroite, chercher la bande
        local n = math.max(2, math.ceil(s / FG.LINK_STEP))
        for i = 1, n - 1 do
            local mx, mz = ix0 + (bx * s - ax * s) / n, iz0 + (bz * s - az * s) / n
            if not self:ok(mx, mz) then
                ix1, iz1 = mx, mz
                break
            end
            ix0, iz0 = mx, mz
        end
    end
    for _ = 1, FG.REFINE do
        local mx, mz = (ix0 + ix1) / 2, (iz0 + iz1) / 2
        if self:ok(mx, mz) then
            ix0, iz0 = mx, mz
        else
            ix1, iz1 = mx, mz
        end
    end
    return { x = (ix0 + ix1) / 2, z = (iz0 + iz1) / 2 }
end

-- arêtes : « h » (ix,iz)-(ix+1,iz) ; « v » (ix,iz)-(ix,iz+1)
local function edgeKey(kind, ix, iz)
    return kind .. ":" .. ix .. ":" .. iz
end

-- segments des carrés marchants (coins a=(0,0) b=(1,0) c=(1,1) d=(0,1)) ; e0 bas, e1 droite, e2 haut, e3 gauche ;
-- cas en selle : coins dedans séparés (remplissage à 4 voisins)
local CASES = {
    [1] = { { 3, 0 } }, [2] = { { 0, 1 } }, [3] = { { 3, 1 } }, [4] = { { 1, 2 } }, [5] = { { 3, 0 }, { 1, 2 } },
    [6] = { { 0, 2 } }, [7] = { { 3, 2 } }, [8] = { { 2, 3 } }, [9] = { { 0, 2 } }, [10] = { { 0, 1 }, { 2, 3 } },
    [11] = { { 1, 2 } }, [12] = { { 1, 3 } }, [13] = { { 0, 1 } }, [14] = { { 3, 0 } },
}

-- bord : boucles des carrés marchants, la plus grande (extérieure) gardée
function Job:edges()
    local cells = self.cells
    local function inS(ix, iz)
        return cells[key(ix, iz)] == true
    end
    local adj, pts, order = {}, {}, {}
    local function edgeOf(e, ix, iz)
        if e == 0 then
            return edgeKey("h", ix, iz), ix, iz, ix + 1, iz
        elseif e == 1 then
            return edgeKey("v", ix + 1, iz), ix + 1, iz, ix + 1, iz + 1
        elseif e == 2 then
            return edgeKey("h", ix, iz + 1), ix, iz + 1, ix + 1, iz + 1
        end
        return edgeKey("v", ix, iz), ix, iz, ix, iz + 1
    end
    local function addEdge(e, ix, iz)
        local k, x0, z0, x1, z1 = edgeOf(e, ix, iz)
        if pts[k] == nil then
            local p
            if inS(x0, z0) then
                p = self:edgePoint(x0, z0, x1, z1)
            else
                p = self:edgePoint(x1, z1, x0, z0)
            end
            pts[k] = p
            adj[k] = {}
            order[#order + 1] = k
        end
        return k
    end
    for ix = self.minIx - 1, self.maxIx do
        for iz = self.minIz - 1, self.maxIz do
            local c = (inS(ix, iz) and 1 or 0) + (inS(ix + 1, iz) and 2 or 0) + (inS(ix + 1, iz + 1) and 4 or 0) + (inS(ix, iz + 1) and 8 or 0)
            local segs = CASES[c]
            if segs ~= nil then
                for _, sg in ipairs(segs) do
                    local k1 = addEdge(sg[1], ix, iz)
                    local k2 = addEdge(sg[2], ix, iz)
                    local a1, a2 = adj[k1], adj[k2]
                    a1[#a1 + 1] = k2
                    a2[#a2 + 1] = k1
                end
            end
        end
    end
    -- boucles
    local used, best, bestArea, loops = {}, nil, -1, 0
    for _, start in ipairs(order) do
        if not used[start] then
            local loop, prev, cur = {}, nil, start
            while cur ~= nil and not used[cur] do
                used[cur] = true
                loop[#loop + 1] = pts[cur]
                local nxt = nil
                for _, n in ipairs(adj[cur]) do
                    if n ~= prev and not used[n] then
                        nxt = n
                        break
                    end
                end
                prev, cur = cur, nxt
            end
            loops = loops + 1
            if #loop >= 3 then
                local a = abs(signedArea(loop))
                if a > bestArea then
                    best, bestArea = loop, a
                end
            end
        end
    end
    self.loops = loops
    if best == nil then
        self.phase = "fail"
        self.why = "bord du sol introuvable"
        return
    end
    self.rawCount = #best
    self.raw = best
    self.boundary = FG.shape(self:corners(FG.shape(best)))
    self.area = bestArea
    self.phase = "members"
end

-- coins : la grille coupe les coins vifs (biseau de 2 à 3 m) ; un biseau court entre deux longs côtés est remplacé
-- par le croisement de ces côtés prolongés, si le sol le confirme (une lecture au centre du triangle gagné ou perdu)
function Job:corners(poly)
    local n = #poly
    if n < 5 then
        return poly
    end
    local s = FG.STEP
    local function len(a, b)
        return math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
    end
    local function cross(p1, p2, p3, p4)
        local d1x, d1z = p2.x - p1.x, p2.z - p1.z
        local d2x, d2z = p4.x - p3.x, p4.z - p3.z
        local den = d1x * d2z - d1z * d2x
        if abs(den) < 1e-6 then
            return nil
        end
        local t = ((p3.x - p1.x) * d2z - (p3.z - p1.z) * d2x) / den
        return { x = p1.x + d1x * t, z = p1.z + d1z * t }
    end
    local out, skip, changed = {}, {}, 0
    local replace = {}
    for i = 1, n do
        local a, b = poly[(i - 2) % n + 1], poly[i]
        local c, d = poly[i % n + 1], poly[(i + 1) % n + 1]
        local bevel = len(b, c)
        if not skip[i] and bevel <= FG.CORNER_BEVEL * s and len(a, b) >= FG.CORNER_SIDE * s and len(c, d) >= FG.CORNER_SIDE * s then
            local x = cross(a, b, c, d)
            if x ~= nil and len(x, b) <= FG.CORNER_BEVEL * s and len(x, c) <= FG.CORNER_BEVEL * s then
                local tx, tz = (b.x + c.x + x.x) / 3, (b.z + c.z + x.z) / 3
                local outsideTrace = not inside(poly, x.x, x.z)
                if self:ok(tx, tz) == outsideTrace then
                    replace[i] = x
                    skip[i % n + 1] = true
                    changed = changed + 1
                end
            end
        end
    end
    if changed == 0 then
        return poly
    end
    for i = 1, n do
        if replace[i] ~= nil then
            out[#out + 1] = replace[i]
        elseif not skip[i] then
            out[#out + 1] = poly[i]
        elseif replace[(i - 2) % n + 1] == nil then
            out[#out + 1] = poly[i]
        end
    end
    self.cornersFixed = changed
    return out
end

-- (19/11) plus grand débord du sol (points relevés du bord) au-delà du polygone du jeu, en m
function Job:beyond(poly)
    local worst = 0
    local n = #poly
    for _, p in ipairs(self.raw or {}) do
        if not inside(poly, p.x, p.z) then
            local best = huge
            for i = 1, n do
                local a, b = poly[i], poly[i % n + 1]
                local dx, dz = b.x - a.x, b.z - a.z
                local l2 = dx * dx + dz * dz
                local t = l2 > 0 and math.max(0, math.min(1, ((p.x - a.x) * dx + (p.z - a.z) * dz) / l2)) or 0
                local ex, ez = a.x + t * dx - p.x, a.z + t * dz - p.z
                best = math.min(best, ex * ex + ez * ez)
            end
            worst = math.max(worst, math.sqrt(best))
        end
    end
    return worst
end

-- champs du jeu de la zone : au moins MEMBER_SHARE de leurs points de grille dans la zone
function Job:members()
    local s = FG.STEP
    local zone = { minX = self.minIx * s, maxX = self.maxIx * s, minZ = self.minIz * s, maxZ = self.maxIz * s }
    local members, list = {}, {}
    for _, f in ipairs(FG.fields()) do
        local poly = f == self.field and self.poly or FG.gamePolygon(f)
        if poly ~= nil then
            local b = bbox(poly)
            if b.maxX >= zone.minX and b.minX <= zone.maxX and b.maxZ >= zone.minZ and b.minZ <= zone.maxZ then
                local n, hit = 0, 0
                for ix = math.ceil(b.minX / s), floor(b.maxX / s) do
                    for iz = math.ceil(b.minZ / s), floor(b.maxZ / s) do
                        if inside(poly, ix * s, iz * s) then
                            n = n + 1
                            if self.cells[key(ix, iz)] then
                                hit = hit + 1
                            end
                        end
                    end
                end
                if f == self.field or (n > 0 and hit / n >= FG.MEMBER_SHARE) then
                    members[f] = true
                    list[#list + 1] = numberOf(f)
                end
            end
        end
    end
    table.sort(list, function(a, b) return (tonumber(a) or 0) < (tonumber(b) or 0) end)
    self.members = members
    self.memberNums = list
    -- un seul champ du jeu dont le sol suit son contour (à SAME_AREA près) : contour du jeu, exact, comme avant ;
    -- (19/11) pas si le sol le dépasse (culture au-delà du polygone) : le 1er tour doit aller au ras de la culture
    local pa = abs(signedArea(self.poly))
    if #list == 1 and pa > 0 and abs(self.area - pa) / pa <= FG.SAME_AREA then
        local out = self:beyond(self.poly)
        if out <= FG.SAME_OUT then
            self.boundary = FG.shape(self.poly)
            self.fromGame = true
        else
            trace("champ %s : sol jusqu'à %.1f m au-delà du contour du jeu, contour du sol gardé", tostring(numberOf(self.field)), out)
        end
    end
    self.phase = "done"
end

-- un pas du calcul ; budget = lectures du sol (nil : jusqu'à la fin) ; renvoie true quand c'est fini
function Job:step(budget)
    local limit = budget ~= nil and (self.reads + budget) or huge
    if self.phase == "seed" then
        self:seed()
    end
    if self.phase == "game" then
        -- (28/11) détecteur du jeu : une mise à jour par image (étalé), plusieurs d'un coup si demandé tout de suite
        if not self:gameStep(self.dt, budget == nil and FG.GAME_SYNC_UPDATES or 1) then
            if budget ~= nil then
                return false
            end
            -- (28/11, 1.3.9.1, champ 58 « sol continu illisible (nil) ») demandé tout de suite : le détecteur du jeu
            -- avance image par image et n'a pas fini ; pas d'attente, lecture du sol tout de suite
            trace("champ %s : détecteur de champ du jeu pas fini en %d mises à jour d'un coup, lecture du sol", tostring(numberOf(self.field)), self.gameUpdates)
            self.course, self.gameDone = nil, true
            self.syncSoil = true -- (28/11) contour du sol faute de temps : refait quand le détecteur aura le temps (FG.mustWait)
            self.phase = "fill"
        end
        if self.phase == "game" then
            self.phase = "fill"
        end
        limit = budget ~= nil and (self.reads + budget) or huge
    end
    if self.phase == "fill" and not self:fill(limit) then
        return false
    end
    if self.phase == "edge" then
        self:edges()
    end
    if self.phase == "members" then
        self:members()
    end
    return self.phase == "done" or self.phase == "fail"
end

-- ------------------------------------------------------------------------------------------------------------
-- Zones gardées (une par sol continu, retrouvée par chacun de ses champs du jeu)
-- ------------------------------------------------------------------------------------------------------------
FG.zones = setmetatable({}, { __mode = "k" })    -- champ du jeu -> zone
FG.pending = {}                                   -- calculs étalés en cours : { job, field }

local function store(job)
    if job.phase ~= "done" then
        local z = { failed = true, why = job.why }
        FG.zones[job.field] = z
        trace("champ %s : sol continu illisible (%s), contour du champ du jeu", tostring(numberOf(job.field)), tostring(job.why))
        return z
    end
    local z = { boundary = job.boundary, members = job.members, nums = job.memberNums, area = job.area,
        reads = job.reads, rawCount = job.rawCount, nodes = job.count, syncSoil = job.syncSoil, byGame = job.byGame }
    -- [FP-DEBUT plan-ilots] îlots du champ lus par le détecteur du jeu : gardés avec le contour (FG.islandsOf)
    if job.byGame and type(job.gameIslands) == "table" and #job.gameIslands > 0 then
        z.islands = job.gameIslands
        for k, isl in ipairs(z.islands) do
            local cx, cz = 0, 0
            for _, p in ipairs(isl) do
                cx, cz = cx + p.x, cz + p.z
            end
            trace("champ %s : îlot %d du détecteur du jeu : %d points, %.0f m², centre (%.1f, %.1f)", tostring(numberOf(job.field)),
                k, #isl, abs(signedArea(isl)), cx / #isl, cz / #isl)
        end
    else
        trace("champ %s : aucun îlot (%s)", tostring(numberOf(job.field)), job.byGame and "détecteur du jeu" or "contour lu au sol, îlots pas lus")
    end
    -- [FP-FIN plan-ilots]
    if not job.byGame then
        -- (28/11) contour lu au sol : jamais à la place du contour du détecteur du jeu d'un champ du même sol continu
        for f, _ in pairs(job.members) do
            local o = FG.zones[f]
            if o ~= nil and o.byGame and o.members ~= nil and o.members[job.field] then
                -- seulement les champs que ce contour du jeu couvre lui-même ; les autres gardent leur lecture
                for g, _ in pairs(job.members) do
                    local og = FG.zones[g]
                    if og == nil or not og.byGame then
                        FG.zones[g] = o.members[g] and o or z
                    end
                end
                FG.zones[job.field] = o
                trace("champ %s : contour lu au sol écarté, contour du détecteur du jeu du champ %s gardé (même sol continu)",
                    tostring(numberOf(job.field)), tostring(numberOf(f)))
                return o
            end
        end
    end
    for f, _ in pairs(job.members) do
        local of = FG.zones[f]
        if job.byGame or of == nil or not of.byGame then
            FG.zones[f] = z
        end
    end
    FG.zones[job.field] = z
    trace("champ %s : sol continu = champs du jeu %s, %.1f ha, contour %s %d points (%d relevés), %d lectures du sol",
        tostring(numberOf(job.field)), table.concat((function()
            local t = {}
            for i, n in ipairs(job.memberNums) do t[i] = tostring(n) end
            return t
        end)(), " + "), job.area / 10000, job.byGame and "du détecteur du jeu" or (job.fromGame and "du jeu" or "du sol"), #job.boundary, job.rawCount or 0, job.reads)
    return z
end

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

-- ------------------------------------------------------------------------------------------------------------
-- Calcul étalé : destination du véhicule conduit regardée de temps en temps, un peu de calcul par image
-- ------------------------------------------------------------------------------------------------------------
FG.sinceLook = 0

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

-- (28/11, 1.3.9.1) champs du joueur : contour du détecteur du jeu préparé d'avance, un champ après l'autre, au
-- calme (le détecteur avance image par image ; demandé tout de suite il n'a pas fini et la lecture du sol le remplace)
FG.PREPARE_AFTER_MS = 2000 -- ms après le début de la partie (1.3.9.2 : 2 s, détecteurs en parallèle)
FG.PARALLEL_STARTS = 1     -- départs de calcul (lecture du champ du jeu) par image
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

function FG:update(dt)
    if not FG.available() then
        return
    end
    FG.clock = (FG.clock or 0) + (dt or 0)
    if not FG.prepared then
        FG.sinceStart = (FG.sinceStart or 0) + (dt or 0)
        if FG.sinceStart >= FG.PREPARE_AFTER_MS then
            FG.prepared = true
            local ok, n = call(FG.prepareOwned)
            trace("contour des champs du joueur préparé d'avance : %s champ(s) en file", tostring(ok and n or "?"))
        end
    end
    if not FG.farmlandSub and g_messageCenter ~= nil and MessageType ~= nil and MessageType.FARMLAND_OWNER_CHANGED ~= nil then
        FG.farmlandSub = true
        call(g_messageCenter.subscribe, g_messageCenter, MessageType.FARMLAND_OWNER_CHANGED, function(_, farmlandId) FG.onFarmlandChanged(farmlandId) end, FG)
    end
    FG.sinceLook = FG.sinceLook + (dt or 0)
    if FG.sinceLook >= FG.PREFETCH_MS then
        FG.sinceLook = 0
        call(FG.lookAhead)
    end
    -- (28/11, 1.3.9.2) détecteurs du jeu en parallèle (une mise à jour chacun par image, presque rien) : tous les
    -- champs prêts en une ou deux secondes ; un seul calcul lourd (départ, lecture du sol) à la fois
    local heavy, started, i = false, 0, 1
    while i <= #FG.pending do
        local p = FG.pending[i]
        local ph = p.job.phase
        local run = false
        if ph == "game" then
            run = true
        elseif not heavy and (ph ~= "seed" or started < FG.PARALLEL_STARTS) then
            run, heavy = true, true
            if ph == "seed" then
                started = started + 1
            end
        end
        local remove = false
        if run then
            p.job.dt = dt
            local ok, done = call(p.job.step, p.job, FG.STEP_BUDGET)
            if not ok or done then
                remove = true
                if ok then
                    store(p.job)
                end
            end
        end
        if remove then
            table.remove(FG.pending, i)
        else
            i = i + 1
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (04/12) Champ changé en jeu (champs réunis, agrandis, rétrécis, parcelle achetée ou vendue) : contour gardé oublié
-- et refait, sans redémarrer ; le plan rangé devient alors périmé au moindre écart d'empreinte (FPPlanStale,
-- FG.wasChanged) et il est refait. Rien en tâche de fond : le contour gardé est relu quand on en a besoin
-- (FG.boundaryOf : plan demandé ou recalculé, départ, reprise, fenêtre), au plus une fois tous les WATCH_MS par
-- zone : points à WATCH_OFF m de part et d'autre du contour, tous les WATCH_STEP m ; changé si au moins WATCH_MIN
-- points et WATCH_SHARE des points ne disent plus la même chose qu'à la première lecture (dehors : sol de champ du
-- même propriétaire, pas d'herbe ; dedans : plus du champ).
-- ------------------------------------------------------------------------------------------------------------
FG.WATCH_MS = 10000
FG.WATCH_STEP = 6.0
FG.WATCH_OFF = 3.0
FG.WATCH_MIN = 3
FG.WATCH_SHARE = 0.03
FG.changed = {}        -- numéro de champ -> true : contour changé en jeu pendant la partie (FPPlanStale : tout écart compte)
FG.allChanged = false  -- parcelle achetée ou vendue pendant la partie

-- true si le contour du champ (numéro) a changé en jeu pendant la partie
function FG.wasChanged(fieldId)
    return FG.allChanged or (fieldId ~= nil and FG.changed[tostring(fieldId)] == true)
end

-- nombre de points changés et de points lus autour du contour de la zone z
function FG.changedPoints(z)
    local b = z.boundary
    if b == nil or #b < 3 then
        return 0, 0
    end
    local n = #b
    local area2 = 0
    for i = 1, n do
        local p, q = b[i], b[i % n + 1]
        area2 = area2 + p.x * q.z - q.x * p.z
    end
    local sgn = area2 >= 0 and 1 or -1
    local owner = nil
    local changed, total = 0, 0
    for i = 1, n do
        local p, q = b[i], b[i % n + 1]
        local dx, dz = q.x - p.x, q.z - p.z
        local len = math.sqrt(dx * dx + dz * dz)
        if len > 1e-6 then
            local ux, uz = dx / len, dz / len
            -- normale vers l'extérieur (contour dans le sens de sgn)
            local ox, oz = uz * sgn, -ux * sgn
            local k = math.max(1, floor(len / FG.WATCH_STEP))
            for j = 0, k - 1 do
                local t = (j + 0.5) * len / k
                local mx, mz = p.x + ux * t, p.z + uz * t
                local ix, iz = mx - ox * FG.WATCH_OFF, mz - oz * FG.WATCH_OFF
                local ex, ez = mx + ox * FG.WATCH_OFF, mz + oz * FG.WATCH_OFF
                if owner == nil then
                    owner = FG.ownerAt(ix, iz)
                end
                total = total + 2
                if not FG.isFieldGround(ix, iz) then
                    changed = changed + 1
                end
                if FG.isFieldGround(ex, ez) and FG.isGrass(ex, ez) ~= true and owner ~= nil and FG.ownerAt(ex, ez) == owner then
                    changed = changed + 1
                end
            end
        end
    end
    return changed, total
end

-- oublie la zone z (tous les champs du jeu qui la partagent) et relance son calcul étalé
function FG.forget(z, why)
    local fields = {}
    for f, zz in pairs(FG.zones) do
        if zz == z then
            fields[#fields + 1] = f
        end
    end
    for _, f in ipairs(fields) do
        FG.zones[f] = nil
        FG.changed[tostring(numberOf(f))] = true
    end
    for _, f in ipairs(fields) do
        FG.request(f)
    end
    trace("champ %s : %s : contour oublié, refait (le plan rangé sera refait s'il ne va plus)", tostring(fields[1] ~= nil and numberOf(fields[1]) or "?"), why)
end

-- relit la zone gardée du champ si elle n'a pas été relue depuis WATCH_MS ; true si elle a été oubliée
function FG.recheck(field)
    local z = FG.zones[field]
    if z == nil or z.failed or z.boundary == nil or field.fpVine ~= nil then
        return false
    end
    local now = FG.clock or 0
    if z.checkedAt ~= nil and now - z.checkedAt < FG.WATCH_MS then
        return false
    end
    z.checkedAt = now
    local changed, total = FG.changedPoints(z)
    -- première lecture : écart de base (contour simplifié, bandes étroites), seuls les écarts en plus comptent
    if z.watchBase == nil then
        z.watchBase = changed
        return false
    end
    local more = changed - z.watchBase
    if total > 0 and more >= FG.WATCH_MIN and more >= FG.WATCH_SHARE * total then
        FG.forget(z, string.format("sol changé autour du contour (%d point(s) de plus sur %d)", more, total))
        return true
    end
    return false
end

-- parcelle achetée ou vendue : contours des champs de cette parcelle oubliés (les voisins sont relus à la demande,
-- FG.recheck) ; parcelle inconnue : tous
function FG.onFarmlandChanged(farmlandId)
    if farmlandId == nil then
        FG.reset()
        FG.allChanged = true
        trace("parcelle achetée ou vendue : contours des champs oubliés, refaits à la demande")
        return
    end
    local n = 0
    for _, f in ipairs(FG.fields()) do
        local land = f.farmland
        if type(land) == "table" and land.id == farmlandId then
            FG.changed[tostring(numberOf(f))] = true
            local z = FG.zones[f]
            if z ~= nil then
                for g, zz in pairs(FG.zones) do
                    if zz == z then
                        FG.zones[g] = nil
                        FG.changed[tostring(numberOf(g))] = true
                    end
                end
            end
            n = n + 1
        end
    end
    trace("parcelle %s achetée ou vendue : %d champ(s) oublié(s), refaits à la demande", tostring(farmlandId), n)
end

function FG:deleteMap()
    FG.reset()
end

if addModEventListener ~= nil then
    addModEventListener(FG)
end

return FG
