-- [morceau] Job : lecture étalée du contour d'un champ. Suite de FieldPlanGround.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanGround -- [morceau]
local FG, trace, call, numberOf, inside, signedArea = fpp.FG, fpp.trace, fpp.call, fpp.numberOf, fpp.inside, fpp.signedArea -- [morceau]
local floor, abs, huge = math.floor, math.abs, math.huge -- [morceau]

local function bbox(poly)
    local b = { minX = huge, maxX = -huge, minZ = huge, maxZ = -huge }
    for _, p in ipairs(poly) do
        b.minX, b.maxX = math.min(b.minX, p.x), math.max(b.maxX, p.x)
        b.minZ, b.maxZ = math.min(b.minZ, p.z), math.max(b.maxZ, p.z)
    end
    return b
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
    self.phase = "soil" -- [FP contour-bord-du-sol] reste à recaler sur le vrai bord du sol (Job:onSoil)
    trace("champ %s : contour du détecteur de champ du jeu (%d points, %d îlot(s), %.1f ha) après %d mises à jour",
        tostring(numberOf(self.field)), #poly, #islands, self.area / 10000, self.gameUpdates)
    return true
end

-- [FP-DEBUT contour-bord-du-sol]
-- (26/12) le contour du détecteur du jeu change d'une partie à l'autre pour le même champ (19 points et 0,7 m de trop
-- sur tout le tour, pointe de 2 m comprise, puis 25 points et le bon bord) : le 1er tour, posé à une demi-largeur de ce
-- contour, roulait au ras du champ et dehors à la pointe. Chaque côté du contour est recalé sur le bord du sol lu dans
-- le jeu : un relevé tous les EDGE_STEP m, à EDGE_REACH m au plus du contour ; une bosse vers l'extérieur plus étroite
-- que 3 relevés est ignorée ; les côtés sont simplifiés puis rentrés : aucun ne dépasse le sol de plus de EDGE_SLACK m.
-- Côté illisible (sol continu au-delà) : laissé où il est.
-- écart (m, + vers l'intérieur) entre (x, z) et le bord du sol le long de la normale (nx, nz) ; nil : pas de bord
function Job:soilGap(x, z, nx, nz)
    local h = FG.EDGE_SCAN
    local n = math.ceil(FG.EDGE_REACH / h)
    local here = self:ok(x, z)
    local dir = here and -1 or 1
    local near, far = 0, nil
    for i = 1, n do
        local t = dir * i * h
        if self:ok(x + nx * t, z + nz * t) ~= here then
            far = t
            break
        end
        near = t
    end
    if far == nil then
        return nil
    end
    for _ = 1, 3 do
        local m = (near + far) / 2
        if self:ok(x + nx * m, z + nz * m) == here then
            near = m
        else
            far = m
        end
    end
    return here and near or far -- toujours le côté champ
end

-- relevés d'un côté a-b -> droites { p, q } posées sur le bord du sol
local function soilSides(a, b, nx, nz, gaps)
    local G = FPPlanGeometry
    local n = #gaps
    local last = nil
    for i = 1, n do -- côté lu en partie : le relevé voisin
        last = gaps[i] or last
        gaps[i] = last or false
    end
    for i = n, 1, -1 do
        last = gaps[i] or last
        gaps[i] = last
    end
    -- bosse étroite vers l'extérieur retirée (max puis min sur 3 relevés), jamais un creux
    local up, pts = {}, {}
    for i = 1, n do
        up[i] = math.max(gaps[i], gaps[math.max(1, i - 1)], gaps[math.min(n, i + 1)])
    end
    for i = 1, n do
        local t = math.max(gaps[i], math.min(up[i], up[math.max(1, i - 1)], up[math.min(n, i + 1)]))
        local k = n > 1 and (i - 1) / (n - 1) or 0.5
        pts[i] = { x = a.x + (b.x - a.x) * k + nx * t, z = a.z + (b.z - a.z) * k + nz * t }
    end
    local keep = { 1 }
    local function split(i1, i2)
        local worst, wi = FG.EDGE_TOL, nil
        for i = i1 + 1, i2 - 1 do
            local d = G.distToSegment(pts[i].x, pts[i].z, pts[i1], pts[i2])
            if d > worst then
                worst, wi = d, i
            end
        end
        if wi ~= nil then
            split(i1, wi)
            split(wi, i2)
        else
            keep[#keep + 1] = i2
        end
    end
    split(1, n)
    local out = {}
    for k = 2, #keep do
        local p, q = pts[keep[k - 1]], pts[keep[k]]
        local L = G.dist(p, q)
        if L > 0.1 then
            local mx, mz = -(q.z - p.z) / L, (q.x - p.x) / L
            if mx * nx + mz * nz < 0 then
                mx, mz = -mx, -mz
            end
            local push = 0
            for i = keep[k - 1], keep[k] do
                push = math.max(push, (pts[i].x - p.x) * mx + (pts[i].z - p.z) * mz)
            end
            push = math.max(0, push - FG.EDGE_SLACK)
            out[#out + 1] = { p = { x = p.x + mx * push, z = p.z + mz * push }, q = { x = q.x + mx * push, z = q.z + mz * push } }
        end
    end
    return out
end

-- le contour se croise lui-même (deux bords très proches recalés l'un sur l'autre)
local function crosses(poly)
    local n = #poly
    local function side(a, b, c)
        return (b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x)
    end
    for i = 1, n - 2 do
        local a, b = poly[i], poly[i + 1]
        for j = i + 2, i == 1 and n - 1 or n do
            local c, d = poly[j], poly[j % n + 1]
            if side(a, b, c) * side(a, b, d) < 0 and side(c, d, a) * side(c, d, b) < 0 then
                return true
            end
        end
    end
    return false
end

-- recalage du contour, étalé sur les images (limit = lectures du sol) ; true quand c'est fini
function Job:onSoil(limit)
    local G = FPPlanGeometry
    local poly = self.boundary
    local n = poly ~= nil and #poly or 0
    if G == nil or n < 3 then
        self.phase = "done"
        return true
    end
    local st = self.soil
    if st == nil then
        st = { side = 1, k = 0, gaps = {}, sides = {}, read = 0, miss = 0, most = 0 }
        self.soil = st
    end
    local sig = signedArea(poly) >= 0 and 1 or -1
    while st.side <= n do
        local a, b = poly[st.side], poly[st.side % n + 1]
        local L = G.dist(a, b)
        local ux, uz = (b.x - a.x) / math.max(L, 1e-6), (b.z - a.z) / math.max(L, 1e-6)
        local nx, nz = -uz * sig, ux * sig
        -- relevés à 1 m des sommets au moins : la normale y croiserait l'autre côté
        local cut = math.min(1, L / 4)
        local a1 = { x = a.x + ux * cut, z = a.z + uz * cut }
        local b1 = { x = b.x - ux * cut, z = b.z - uz * cut }
        local m = math.max(2, math.ceil((L - 2 * cut) / FG.EDGE_STEP) + 1)
        while st.k < m do
            if self.reads >= limit then
                return false
            end
            local t = st.k / (m - 1)
            local g = self:soilGap(a1.x + (b1.x - a1.x) * t, a1.z + (b1.z - a1.z) * t, nx, nz)
            st.k = st.k + 1
            st.gaps[st.k] = g or false
            st.read = st.read + 1
            if g == nil then
                st.miss = st.miss + 1
            elseif abs(g) > abs(st.most) then
                st.most = g
            end
        end
        local seen = false
        for i = 1, m do
            seen = seen or st.gaps[i] ~= false
        end
        local sides = seen and soilSides(a1, b1, nx, nz, st.gaps) or { { p = a, q = b } }
        for _, s in ipairs(sides) do
            st.sides[#st.sides + 1] = s
        end
        st.side, st.k, st.gaps = st.side + 1, 0, {}
    end
    -- sommets : croisement de deux droites qui se suivent, ou leurs deux bouts si elles sont presque parallèles
    local out, S = {}, st.sides
    for i = 1, #S do
        local s, r = S[i], S[i % #S + 1]
        local dx, dz = s.q.x - s.p.x, s.q.z - s.p.z
        local ex, ez = r.q.x - r.p.x, r.q.z - r.p.z
        local den = dx * ez - dz * ex
        local hit = nil
        if abs(den) > 0.05 * G.dist(s.p, s.q) * G.dist(r.p, r.q) then
            local t = ((r.p.x - s.p.x) * ez - (r.p.z - s.p.z) * ex) / den
            hit = { x = s.p.x + dx * t, z = s.p.z + dz * t }
            if G.dist(hit, s.q) > FG.EDGE_CORNER or G.dist(hit, r.p) > FG.EDGE_CORNER then
                hit = nil
            end
        end
        if hit ~= nil then
            out[#out + 1] = hit
        else
            out[#out + 1] = s.q
            out[#out + 1] = r.p
        end
    end
    out = FG.shape(out)
    local area = out ~= nil and #out >= 3 and abs(signedArea(out)) or 0
    local name = tostring(numberOf(self.field))
    if area < self.area * 0.8 or crosses(out) or not inside(out, self.gameStart.x, self.gameStart.z) then
        trace("champ %s : contour pas recalé sur le bord du sol (résultat refusé), contour du jeu gardé", name)
    else
        trace("champ %s : contour recalé sur le bord du sol : %d relevés (%d sans bord), écart jusqu'à %.2f m (+ = contour du jeu trop grand), %d -> %d points, surface %.0f -> %.0f m²",
            name, st.read, st.miss, st.most, n, #out, self.area, area)
        self.boundary, self.area = out, area
    end
    self.soil = nil
    self.phase = "done"
    return true
end
-- [FP-FIN contour-bord-du-sol]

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
    if self.phase == "soil" and not self:onSoil(limit) then -- [FP contour-bord-du-sol]
        return false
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
fpp.store = store -- [morceau]
