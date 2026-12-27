-- [morceau] Inner : angle rentrant. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log, tractorTrack = fpp.F, fpp.T, fpp.log, fpp.tractorTrack -- [morceau]
T.ANGLE_AFTER = 2       -- m : droite après le virage avant de rejoindre le plan

-- [FP-DEBUT arracheuse-angle-rentrant]
-- Arracheuse, point d'arrêt du plan à un angle rentrant (le champ continue tout droit après l'angle, le côté suivant
-- part vers l'intérieur de l'angle) : pas de recul. Au départ (au moins ANGLE_LEN_K fois la longueur de la machine
-- avant l'angle, sur la passe du tour), la coupe s'écarte en biais du côté opposé au virage d'une largeur (ligne 2),
-- sinon de deux largeurs (ligne 3) si le virage ne tient pas dans le champ ; puis grand virage au rayon de braquage
-- tangent à cette ligne et au côté suivant, et suite du plan sur ce côté. Sens du virage quelconque (gauche ou droite).
-- Bord : contour du champ seul, obstacles connus. Sinon : comme avant (passe jusqu'à l'angle).
-- Outil devant (innerLong) : départ, lancement et repli dans le bloc arracheuse-angle-rentrant-direct
T.INNER_SEARCH = 400   -- points du plan regardés en arrière, au plus, pour le départ
T.INNER_LANES = { 1, 2 } -- écart essayé, en largeurs, dans l'ordre

-- géométrie de l'angle rentrant au point d'arrêt b0 - 1 (nil si ce n'est pas un angle rentrant d'arracheuse)
function T:innerCornerGeom(b0, b1)
    local b = self.wps[b0 - 1]
    local a = self.wps[b0 - 2]
    if b == nil or a == nil or not b.planStop or self.geo == nil or self.geo.trailed or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        return nil
    end
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return nil
    end
    local nxt, ni = nil, nil
    for k = b1 + 1, math.min(#self.wps, b1 + 40) do
        local w = self.wps[k]
        if w ~= nil and not w.reverse and (w.x - b.x) ^ 2 + (w.z - b.z) ^ 2 > 1 then
            nxt, ni = w, k
            break
        end
    end
    if nxt == nil then
        return nil
    end
    local ux, uz = F.norm(b.x - a.x, b.z - a.z)
    local vx, vz = F.norm(nxt.x - b.x, nxt.z - b.z)
    local lx, lz = F.left(ux, uz)
    local side = (vx * lx + vz * lz) >= 0 and 1 or -1
    local ix, iz = lx * side, lz * side
    local sinT = vx * ix + vz * iz
    local cosT = vx * ux + vz * uz
    if sinT < 0.2 then
        return nil
    end
    -- angle rentrant : même test que le nettoyage d'angle (droit devant après l'angle = dans le tour)
    local width = tonumber(self.geo.width) or 3
    local loop = {}
    for k = 1, #self.wps do
        local w = self.wps[k]
        if w.ring ~= nil and w.ring == b.ring and not F.isManeuverPoint(w) and not w.reverse then
            loop[#loop + 1] = w
        end
    end
    if #loop < 3 then
        return nil
    end
    local qx, qz = b.x + ux * width, b.z + uz * width
    local inside = false
    local j = #loop
    for k = 1, #loop do
        local pk, pj = loop[k], loop[j]
        if ((pk.z > qz) ~= (pj.z > qz)) and (qx < (pj.x - pk.x) * (qz - pk.z) / (pj.z - pk.z) + pk.x) then
            inside = not inside
        end
        j = k
    end
    if not inside then
        return nil
    end
    local R = (self.geo.profile ~= nil and tonumber(self.geo.profile.turnRadius)) or 6.2
    local d = math.max(0.5, width - T.ANGLE_OVERLAP)
-- [FP-DEBUT arracheuse-angle-rentrant-depart]
    -- (20/12) départ de l'angle rentrant : juste la distance qu'il faut au rayon pour l'écart d'une largeur et le
    -- virage (plus de « 2 x la longueur », qui est pour l'angle saillant seulement) ; écart de 2 largeurs essayé
    -- seulement s'il reste la place
    local vLen = self.vehicle ~= nil and self.vehicle.size ~= nil and tonumber(self.vehicle.size.length) or nil
    local Ls1 = math.pi * math.sqrt(d * R / 2)
    local sc1 = ((R - d) * cosT - R) / sinT
    local Lb = Ls1 - sc1 + 0.5
-- [FP-FIN arracheuse-angle-rentrant-depart]
    return { b = b, ux = ux, uz = uz, vx = vx, vz = vz, ix = ix, iz = iz, sinT = sinT, cosT = cosT, R = R, width = width,
        d = d, Lb = Lb, ni = ni, len = vLen }
end

-- point du plan où lancer l'angle rentrant (au moins Lb m avant l'angle, sur la même droite du tour), sinon nil
-- [FP-DEBUT arracheuse-angle-rentrant-biais]
-- (20/12) trajet de l'angle rentrant : depuis le point de départ, biais en ligne droite vers l'extérieur, jusqu'au
-- grand virage au rayon R (bas du virage sur la ligne décalée d'1 largeur, sinon 2), en avant sans recul, puis montée
-- sur le côté suivant. Le départ peut être sur le côté d'avant (côté court) : premier point du plan, en remontant,
-- d'où ce trajet tient dans le champ sans biais trop fort au départ.
T.INNER_MAX_BACK = 60      -- m : distance du plan remontée, au plus, pour chercher le départ
T.INNER_MAX_KINK = 35      -- ° : biais au départ, au plus, par rapport au cap
T.INNER_MAX_ARC = 200      -- ° : virage, au plus (au-delà : boucle, refusée)

-- trajet de la coupe depuis (Fx, Fz), cap (hx, hz), écart lane largeurs ; renvoie pts, join, infos ou nil, raison
function T:innerCornerPath(g, Fx, Fz, hx, hz, lane, maxKink)
    local b, R = g.b, g.R
    local off = lane * g.d
    local sc = ((R - off) * g.cosT - R) / g.sinT
    local cx, cz = b.x + g.ux * sc + g.ix * (R - off), b.z + g.uz * sc + g.iz * (R - off)
    local nx, nz = -g.sinT * g.ux + g.cosT * g.ix, -g.sinT * g.uz + g.cosT * g.iz
    local t2x, t2z = cx - nx * R, cz - nz * R
    local dx, dz = Fx - cx, Fz - cz
    local D = math.sqrt(dx * dx + dz * dz)
    if D <= R + 0.5 then
        return nil, string.format("départ trop près du virage (%.1f m du centre, rayon %.1f m)", D, R)
    end
    local sig = (g.ux * g.iz - g.uz * g.ix) >= 0 and 1 or -1
    local phi, beta = math.atan2(dz, dx), math.acos(R / D)
    local thT, Tx, Tz = nil, nil, nil
    for _, th in ipairs({ phi + beta, phi - beta }) do
        local x, z = cx + R * math.cos(th), cz + R * math.sin(th)
        if (x - Fx) * (-sig * math.sin(th)) + (z - Fz) * (sig * math.cos(th)) > 0 then
            thT, Tx, Tz = th, x, z
        end
    end
    if thT == nil then
        return nil, "pas de tangente"
    end
    local Lx, Lz = F.norm(Tx - Fx, Tz - Fz)
    local kink = math.deg(math.acos(F.clamp(Lx * hx + Lz * hz, -1, 1)))
    if kink > (maxKink or T.INNER_MAX_KINK) then
        return nil, string.format("biais trop fort au départ (%.0f°)", kink)
    end
    local th2 = math.atan2(t2z - cz, t2x - cx)
    local da = ((th2 - thT) * sig) % (2 * math.pi)
    if math.deg(da) > T.INNER_MAX_ARC then
        return nil, string.format("virage de %.0f° (boucle)", math.deg(da))
    end
    local pts = {}
    local Ld = math.sqrt((Tx - Fx) ^ 2 + (Tz - Fz) ^ 2)
    local s = 0
    while s < Ld do
        pts[#pts + 1] = { x = Fx + Lx * s, z = Fz + Lz * s }
        s = s + T.ANGLE_STEP
    end
    local n = math.max(4, math.ceil(R * da / T.ANGLE_STEP))
    for k = 0, n do
        local ang = thT + sig * da * k / n
        pts[#pts + 1] = { x = cx + R * math.cos(ang), z = cz + R * math.sin(ang) }
    end
    local vx, vz = g.vx, g.vz
    local e2 = (t2x - b.x) * vx + (t2z - b.z) * vz
    local join = nil
    for k = g.ni, math.min(#self.wps, g.ni + 60) do
        local w = self.wps[k]
        if w.reverse or F.isManeuverPoint(w) then
            break
        end
        if (w.x - b.x) * vx + (w.z - b.z) * vz >= math.max(0, e2) + T.ANGLE_AFTER then
            join = k
            break
        end
    end
    if join == nil then
        return nil, "côté suivant trop court"
    end
    local jw = self.wps[join]
    local toJ = (jw.x - t2x) * vx + (jw.z - t2z) * vz
    local s3 = T.ANGLE_STEP
    while s3 < toJ do
        pts[#pts + 1] = { x = t2x + vx * s3, z = t2z + vz * s3 }
        s3 = s3 + T.ANGLE_STEP
    end
    return pts, join, { off = off, diag = Ld, kink = kink, arc = math.deg(da) }
end

function T:innerCornerStart(b0, b1)
    if self.innerCornerOff ~= nil and self.innerCornerOff[b0] then
        return nil
    end
    if self.liveAngleAt ~= nil and self:liveAngleAt(b0) then -- [FP angles-toutes-machines] FieldWorkTaskAngles.lua
        return self:liveAngleStart(b0, b1)
    end
    if self:innerLong() then -- [FP arracheuse-angle-rentrant-direct]
        local k = self:innerStart(b0, b1)
        if k ~= nil and self:innerFirst(b0, b1) ~= nil then
            return nil -- ligne finie d'abord
        end
        return k
    end
    local g = self:innerCornerGeom(b0, b1)
    if g == nil then
        return nil
    end
    local back = 0
    for k = b0 - 2, math.max(2, b0 - T.INNER_SEARCH), -1 do
        local w, wp = self.wps[k], self.wps[k - 1]
        if w == nil or wp == nil or w.reverse or F.isManeuverPoint(w) or w.ring ~= g.b.ring then
            return nil
        end
        local nx2 = self.wps[k + 1]
        back = back + math.sqrt((nx2.x - w.x) ^ 2 + (nx2.z - w.z) ^ 2)
        if back > T.INNER_MAX_BACK then
            return nil
        end
        local hx, hz = F.norm(w.x - wp.x, w.z - wp.z)
        for _, lane in ipairs(T.INNER_LANES) do
            local pts = self:innerCornerPath(g, w.x, w.z, hx, hz, lane)
            if pts ~= nil and self:innerPathFree(pts, {}, g.width / 2) then
                return k, g
            end
        end
    end
    return nil
end
-- [FP-FIN arracheuse-angle-rentrant-biais]

-- point libre pour la machine : dans le contour du champ seul, hors obstacles connus
function T:innerFree(x, z)
    local io = self.io
    local o = io ~= nil and io.opts or self.opts or {}
    local contour = o.field or (o.plan ~= nil and o.plan.boundary) or (io ~= nil and io.boundary) or nil
    if FPPlanGeometry ~= nil and FPPlanGeometry.inside ~= nil and type(contour) == "table" and #contour >= 3 then
        if not FPPlanGeometry.inside(contour, x, z) then
            return false
        end
    elseif io ~= nil and io.onField ~= nil and not io:onField(x, z) then
        return false
    end
    for _, zn in ipairs(self.obstacleZones or {}) do
        if zn.x ~= nil and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
            return false
        end
    end
    return true
end

-- chemin libre : coupe et tracteur (bords à une demi-largeur), point par point ; renvoie true ou le point bloquant
function T:innerPathFree(pts, track, half)
    for _, list in ipairs({ pts, track }) do
        for k = 1, #list do
            local p, q = list[k], list[math.min(#list, k + 1)]
            if k == #list then
                p, q = list[math.max(1, k - 1)], list[k]
            end
            local hx, hz = F.norm(q.x - p.x, q.z - p.z)
            local lx, lz = F.left(hx, hz)
            local c = list[k]
            for _, s in ipairs({ -half, 0, half }) do
                if not self:innerFree(c.x + lx * s, c.z + lz * s) then
                    return false, c
                end
            end
        end
    end
    return true
end

-- [FP-DEBUT arracheuse-angle-rentrant-direct]
-- (24/12, Ventor 4150 champ 56, points 842, 872, 1068 et 1099 : biais refusé au lancement, « départ trop près du virage
-- (8.0 m du centre, rayon 8.1 m) », puis boucle de 270° dans la culture) le départ était cherché avec le point de l'outil
-- au point du plan et lancé depuis les repères avant, plus loin : ici même point (outil) pour la recherche et le
-- lancement, avec INNER_MARGIN m de marge, et le passage du tracteur contrôlé dès la recherche.
-- Ordre : biais d'1 largeur, puis de 2 (innerCornerPath) ; pas la place : virage direct vers le côté suivant, en avant
-- (arc, droite, arc au rayon de braquage), jamais de boucle.
-- Arracheuses et récolteuses de légumes, outil devant (innerLong).
T.INNER_MARGIN = 1          -- m : la machine peut partir d'autant plus loin que le point de départ cherché
T.INNER_LAUNCH_KINK = 45    -- ° : biais au départ, au plus, au lancement (recherche : INNER_MAX_KINK)
T.INNER_TOL = 0.3           -- m : bord du champ, tolérance (hors Strict) sur la demi-largeur de l'outil
T.INNER_EDGE = { 0.5, 1, 1.6, 2.4 } -- m : hors Strict, biais refusé par le bord du champ : place rendue au bord, dans l'ordre
T.INNER_EDGE_TOOL = 0.7     -- m : la même chose pour l'outil, au plus (il reste dans le champ ; le tracteur coupe l'angle derrière lui)
T.INNER_NEAR = 60           -- m autour de l'angle : bords du champ regardés
T.INNER_START_LESS = 0.3    -- m : machine déjà trop près d'un bord au départ (ligne courbe) : pas plus près que ceci en moins
T.INNER_DIRECT_BACK = 40    -- m avant l'angle : départ du virage direct, au plus tôt
T.INNER_DIRECT_EARLY = 16   -- m avant l'angle : fin du virage direct dans l'axe du côté suivant, au plus tôt
T.INNER_DIRECT_END = 34     -- m après l'angle : fin du virage direct sur le côté suivant, au plus loin
T.INNER_DIRECT_STEP = 1     -- m entre deux points contrôlés d'un virage direct (le double au premier contrôle)
T.INNER_DIRECT_GRID = 2     -- m entre deux fins essayées sur le côté suivant
T.INNER_DIRECT_TRIES = 500  -- virages directs contrôlés, au plus, du meilleur au moins bon
T.INNER_DIRECT_ARC = 170    -- ° : chaque arc, au plus (au-delà : boucle)
T.INNER_DIRECT_SUM = 270    -- ° : total des deux arcs, au plus
T.INNER_WIDER = { 1, 1.25, 1.5, 2 } -- rayons essayés pour le virage direct (x le rayon de braquage)
T.INNER_CRAB = { 3, 8 }     -- ° : outil porté devant, angle entre son chemin et le tracteur au plus : celui du virage au rayon de
                            -- braquage tenu longtemps + ceci, essayés dans l'ordre (au-delà du 1er, il s'écarte un peu du chemin)
T.INNER_LEAST = 1           -- m : rien de libre, virage gardé si le tracteur reste à la demi-largeur de travail moins ceci du bord
T.INNER_S_SIDE = 30         -- m : côté entre les deux angles, au plus, pour les passer d'un seul virage en S (au-delà : bord suivi)
T.INNER_S_AFTER = 3         -- m après le recul de la passe 2 : début du virage en S, au plus tôt
T.INNER_FIRST_FRONT = 8      -- m : en Strict, outil plus loin devant que ceci (Ventor) : pas de coin fait d'abord, les reculs écrasent trop de culture
T.INNER_LAST_ARCS = 60      -- ° : total de ses deux arcs, au plus
T.INNER_CELL = 0.3          -- m : demi-taille d'un point du radar
T.INNER_BACK = 45           -- m : distance du plan remontée, au plus, pour chercher le départ
T.INNER_FRONT = 1           -- m : outil au moins aussi loin devant le point de conduite

-- toutes les arracheuses et récolteuses de légumes (ADFieldWorkMode.isRootHarvester : geo.cutLeads) dont l'outil est devant
-- le point de conduite ; traînée ou outil derrière : virages d'angle d'avant
function T:innerLong()
    local g = self.geo
    return g ~= nil and g.cutLeads == true and not g.trailed and -(tonumber(g.behind) or 0) >= T.INNER_FRONT
end

-- contrôles essayés dans l'ordre : { corps entier dans le champ ou non (le corps dépasse alors du bord autant qu'au
-- premier tour du plan, pas plus), tolérance (m) } ; Strict : corps dans le champ d'abord
local function innerModes(self)
    local c1, c2 = math.rad(T.INNER_CRAB[1]), math.rad(T.INNER_CRAB[2])
    if T.rootFieldSetting ~= nil and T.rootFieldSetting(self.vehicle) == "strict" then
        return { { body = true, tol = 0.05, crab = c1 }, { body = false, tol = 0.05, crab = c1 }, { body = false, tol = 0.05, crab = c2 } }, true
    end
    return { { body = false, tol = T.INNER_TOL, crab = c1 }, { body = false, tol = T.INNER_TOL, crab = c2 } }, false
end

-- contrôles du biais : ceux du virage, puis (hors Strict) le tracteur coupe un peu l'angle par le bord du
-- champ, le moins possible, jamais près d'un objet ; sinon virage direct, à travers la culture
local function innerLaneModes(self)
    local modes, strict = innerModes(self)
    if not strict then
        for _, e in ipairs(T.INNER_EDGE) do
            modes[#modes + 1] = { body = false, tol = T.INNER_TOL, crab = math.rad(T.INNER_CRAB[2]), edge = e }
        end
    end
    return modes
end

-- bords du champ et objets autour de l'angle ; radar : objets fixes vus maintenant par le radar en plus
function T:innerView(g, radar)
    local io = self.io
    local o = io ~= nil and io.opts or self.opts or {}
    local contour = o.field or (o.plan ~= nil and o.plan.boundary) or (io ~= nil and io.boundary) or nil
    g.contour = type(contour) == "table" and #contour >= 3 and contour or nil
    g.segs, g.dots = {}, {}
    if g.contour ~= nil then
        local n = #contour
        for i = 1, n do
            local p, q = contour[i], contour[i % n + 1]
            if FPPlanGeometry.distToSegment(g.b.x, g.b.z, p, q) < T.INNER_NEAR then
                g.segs[#g.segs + 1] = { p, q }
            end
        end
    end
    for _, zn in ipairs(self.obstacleZones or {}) do
        if zn.x ~= nil then
            g.dots[#g.dots + 1] = { x = zn.x, z = zn.z, r = zn.radius or 1 }
        end
    end
    if radar and io ~= nil and io.radarAround ~= nil then
        local px, pz = io:tractorPose()
        local ok, cells = pcall(io.radarAround, io, px, pz, T.RT_RANGE)
        local top = io.radarHeight ~= nil and io:radarHeight() or nil
        for _, c in ipairs(ok and type(cells) == "table" and cells or {}) do
            if c.kind == "fixe" and (c.hi or 0) >= T.RT_LOW and (top == nil or (c.lo or 0) <= top) then
                g.dots[#g.dots + 1] = { x = c.x, z = c.z, r = T.INNER_CELL }
            end
        end
    end
end

-- distance (m) au bord du champ ou à l'objet le plus proche, et ce bord
-- pad : place de plus à garder autour des objets
-- edge : m rendus au bord du champ (jamais aux objets), distance négative dehors
local function innerClear(g, x, z, pad, edge)
    local best, at = math.huge, nil
    for _, s in ipairs(g.segs) do
        local d = FPPlanGeometry.distToSegment(x, z, s[1], s[2])
        if d < best then
            best, at = d, s
        end
    end
    if edge ~= nil then
        best = edge + ((g.contour == nil or FPPlanGeometry.inside(g.contour, x, z)) and best or -best)
    end
    for _, o in ipairs(g.dots) do
        best = math.min(best, math.sqrt((x - o.x) ^ 2 + (z - o.z) ^ 2) - o.r - (pad or 0))
    end
    return best, at
end

-- demi-largeur du corps de la machine, mesurée si possible (Ventor : 3 m de chaque côté pour 3,3 m de travail)
function T:innerBodyHalf(width)
    local v = self.vehicle
    local half = math.max(width / 2, v ~= nil and v.size ~= nil and (tonumber(v.size.width) or 0) / 2 or 0)
    if FPVehicleSense ~= nil and FPVehicleSense.rearEdges ~= nil then
        local ok, l, r = pcall(FPVehicleSense.rearEdges, v)
        if ok and l ~= nil and r ~= nil then
            half = math.max(half, l, r)
        end
    end
    return half
end

-- passage du tracteur, outil sur pts puis sur le côté suivant (le tracteur finit de tourner fm derrière l'outil), et plus
-- grand angle (rad) entre le chemin de l'outil et le cap du tracteur
local function innerTrack(g, pts, hx, hz, step)
    local line = {}
    for k, p in ipairs(pts) do
        line[k] = p
    end
    local e = pts[#pts]
    local s = (e.x - g.b.x) * g.vx + (e.z - g.b.z) * g.vz
    step = step or T.ANGLE_STEP
    local d = step
    while d <= 2 * g.fm and s + d <= g.sideLen do
        line[#line + 1] = { x = e.x + g.vx * d, z = e.z + g.vz * d }
        d = d + step
    end
    local track = tractorTrack(line, g.fm, hx, hz)
    local low = 1
    for k = 2, #line do
        local ax, az = F.norm(line[k].x - line[k - 1].x, line[k].z - line[k - 1].z)
        local bx, bz = F.norm(line[k].x - track[k].x, line[k].z - track[k].z)
        low = math.min(low, ax * bx + az * bz)
    end
    return track, math.acos(math.max(-1, low))
end

-- point par point (au début, pas plus près qu'au départ) : outil à une demi-largeur de travail des bords et des objets ; tracteur :
-- son corps à côté des objets, et du bord du champ aussi si mode.body ; sinon pas plus près du bord qu'au premier tour
-- (à une demi-largeur de travail : le corps y passe déjà le long du champ) ;
-- renvoie true, ou false et le point bloquant ; all : va au bout et renvoie la plus petite distance (négative : dehors)
function T:innerWayFree(g, pts, track, mode, all)
    local low = math.huge
    for n, list in ipairs({ pts, track }) do
        local half = n == 2 and mode.body and g.body or g.width / 2
        local pad = n == 2 and g.body - half or 0
        local need = half - (n == 1 and mode.tol or 0) -- tolérance : l'outil seul
        local edge = mode.edge ~= nil and (n == 1 and math.min(mode.edge, T.INNER_EDGE_TOOL) or mode.edge) or nil
        local hot = not all and edge == nil and g.hot or nil -- bord qui a bloqué l'essai d'avant : regardé d'abord, seul
        for pass = hot ~= nil and 1 or 2, 2 do
            local floor = nil -- place exigée : celle du départ tant que la machine n'a pas eu toute la place une fois
            for k, c in ipairs(list) do
                local d, at
                if pass == 1 and k > 1 then
                    d, at = FPPlanGeometry.distToSegment(c.x, c.z, hot[1], hot[2]), hot
                else
                    d, at = innerClear(g, c.x, c.z, pad, edge)
                end
                if (all or k == 1) and edge == nil and g.contour ~= nil and not FPPlanGeometry.inside(g.contour, c.x, c.z) then
                    d = -d
                end
                if d >= need then
                    floor = need
                elseif floor == nil then
                    floor = math.min(need, d - T.INNER_START_LESS)
                end
                if not all and d < floor then
                    g.hot = at
                    return false, c
                end
                low = math.min(low, d)
            end
        end
    end
    return true, nil, low
end

-- arc (sens a), droite, arc (sens c) au rayon R, en avant, de la pose 0 à la pose 1 ; sens 1 = vers la gauche ;
-- renvoie { arc1, droite, arc2, h0, cap de la droite, sens... } ou nil
local function forwardPath(x0, z0, h0x, h0z, x1, z1, h1x, h1z, R, a, c)
    local l0x, l0z = F.left(h0x, h0z)
    local l1x, l1z = F.left(h1x, h1z)
    local sg = (h0x * l0z - h0z * l0x) >= 0 and 1 or -1
    local ax, az = x0 + l0x * a * R, z0 + l0z * a * R
    local bx, bz = x1 + l1x * c * R, z1 + l1z * c * R
    local dx, dz = bx - ax, bz - az
    local D = math.sqrt(dx * dx + dz * dz)
    if D < 0.01 or (a ~= c and D < 2 * R) then
        return nil
    end
    local ph, len = math.atan2(dz, dx), D
    if a ~= c then
        ph = ph + a * sg * math.asin(2 * R / D)
        len = math.sqrt(D * D - 4 * R * R)
    end
    local t0, t1 = math.atan2(h0z, h0x), math.atan2(h1z, h1x)
    local function turn(from, to, s)
        local t = ((to - from) * s) % (2 * math.pi)
        return t > 2 * math.pi - 0.002 and 0 or t
    end
    local q = { a = a * sg, c = c * sg, t0 = t0, ph = ph, len = len, R = R, x0 = x0, z0 = z0 }
    q.a1, q.a2 = turn(t0, ph, q.a), turn(ph, t1, q.c)
    return q
end

local function forwardPoints(q, step)
    local pts = {}
    local x, z = q.x0, q.z0
    local function arc(t, s, total)
        local cx, cz = x - s * q.R * math.sin(t), z + s * q.R * math.cos(t)
        local n = math.max(1, math.ceil(q.R * total / step))
        for k = 1, n do
            local h = t + s * total * k / n
            x, z = cx + s * q.R * math.sin(h), cz - s * q.R * math.cos(h)
            pts[#pts + 1] = { x = x, z = z }
        end
    end
    pts[1] = { x = x, z = z }
    if q.a1 > 0.001 then
        arc(q.t0, q.a, q.a1)
    end
    if q.len > 0.05 then
        local n = math.max(1, math.ceil(q.len / step))
        local sx, sz = x, z
        for k = 1, n do
            x, z = sx + math.cos(q.ph) * q.len * k / n, sz + math.sin(q.ph) * q.len * k / n
            pts[#pts + 1] = { x = x, z = z }
        end
    end
    if q.a2 > 0.001 then
        arc(q.ph, q.c, q.a2)
    end
    return pts
end

-- virages directs possibles du point s de l'outil (sens de marche hx, hz ; cap du tracteur thx, thz) au côté suivant,
-- ajoutés à list ; lost : m de ligne pas suivis avant l'angle ; k : repère de l'appelant
function T:innerDirects(g, list, s, lost, k)
    local maxA, maxS = math.rad(T.INNER_DIRECT_ARC), math.rad(T.INNER_DIRECT_SUM)
    for e = -T.INNER_DIRECT_EARLY, math.min(g.latest or T.INNER_DIRECT_END, g.sideLen - T.ANGLE_AFTER), T.INNER_DIRECT_GRID do -- latest : fin voulue avant l'angle
        for m = 0, 4 * #T.INNER_WIDER - 1 do
            local a, c = m % 2 == 0 and 1 or -1, m % 4 < 2 and 1 or -1
            local R = g.R * T.INNER_WIDER[math.floor(m / 4) + 1]
            local q = forwardPath(s.x, s.z, s.hx, s.hz, g.b.x + g.vx * e, g.b.z + g.vz * e, g.vx, g.vz, R, a, c)
            if q ~= nil and q.a1 <= maxA and q.a2 <= maxA and q.a1 + q.a2 <= maxS then
                q.e, q.k, q.thx, q.thz = e, k, s.thx, s.thz
                q.cost = lost + math.max(0, e) + 0.5 * (R * (q.a1 + q.a2) + q.len)
                list[#list + 1] = q
            end
        end
    end
end

-- premier virage direct libre, du meilleur au moins bon, sinon nil ; least : celui qui reste le plus loin des bords
function T:innerBestDirect(g, list, mode, least)
    table.sort(list, function(p, q)
        return p.cost < q.cost
    end)
    local best = nil
    for i = 1, math.min(#list, T.INNER_DIRECT_TRIES) do
        local q = list[i]
        local free, low = false, -math.huge
        for fine = 2, 1, -1 do
            free, low = false, -math.huge
            if fine == 1 or q.crab == nil or q.crab <= g.maxCrab + mode.crab then
                local pts = forwardPoints(q, T.INNER_DIRECT_STEP * fine)
                local track, crab = innerTrack(g, pts, q.thx, q.thz, T.INNER_DIRECT_STEP * fine)
                q.crab = crab
                if crab <= g.maxCrab + mode.crab then
                    free, _, low = self:innerWayFree(g, pts, track, mode, least)
                end
            end
            if not free or least then
                break
            end
        end
        if least then
            -- pas de place : celui qui reste le plus loin du bord et des objets
            if low > (best ~= nil and best.low + 0.2 or -math.huge) then
                q.low, best = low, q
            end
        elseif free then
            return q
        end
    end
    return best
end

-- cap du tracteur (fm derrière l'outil) en chaque point d'une ligne suivie par l'outil, dans le sens de marche
local function tractorHeadings(line, fm, hx, hz)
    local track = tractorTrack(line, fm, hx, hz)
    for k, p in ipairs(line) do
        p.thx, p.thz = F.norm(p.x - track[k].x, p.z - track[k].z)
    end
end

-- géométrie de l'angle, longueur du côté suivant et distance outil -> tracteur
function T:innerAt(b0, b1, radar)
    local g = self:innerCornerGeom(b0, b1)
    if g == nil or FPPlanGeometry == nil or FPPlanGeometry.distToSegment == nil then
        return nil
    end
    local px, pz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    if ox == nil then
        return nil
    end
    g.fm = math.max(1, math.sqrt((ox - px) ^ 2 + (oz - pz) ^ 2))
    g.maxCrab = math.atan(g.fm / g.R)
    g.sideLen = 0
    for k = g.ni, math.min(#self.wps, g.ni + 60) do
        local w = self.wps[k]
        if w.reverse or F.isManeuverPoint(w) then
            break
        end
        -- côté suivant : tant qu'il reste sur la droite de l'angle (1 m d'écart au plus)
        if math.abs((w.x - g.b.x) * -g.vz + (w.z - g.b.z) * g.vx) > 1 then
            break
        end
        g.sideLen = (w.x - g.b.x) * g.vx + (w.z - g.b.z) * g.vz
        if g.sideLen > T.INNER_DIRECT_END + 2 * g.fm then
            break
        end
    end
    g.body = self:innerBodyHalf(g.width)
    self:innerView(g, radar)
    return g
end

-- point du plan après e m du côté suivant (suite du plan) et points jusqu'à lui ajoutés à pts
function T:innerJoin(g, e, pts)
    for k = g.ni, math.min(#self.wps, g.ni + 60) do
        local w = self.wps[k]
        if w.reverse or F.isManeuverPoint(w) then
            break
        end
        local s = (w.x - g.b.x) * g.vx + (w.z - g.b.z) * g.vz
        if s >= math.max(0, e) + T.ANGLE_AFTER then
            local d = e + T.ANGLE_STEP
            while d < s do
                pts[#pts + 1] = { x = g.b.x + g.vx * d, z = g.b.z + g.vz * d }
                d = d + T.ANGLE_STEP
            end
            return k
        end
    end
    return nil
end

-- point du plan où quitter la ligne : biais d'1 largeur, puis de 2, puis virage direct ; from : pas avant ce point
function T:innerStart(b0, b1, from, lanesOnly)
    self.innerPick = self.innerPick or {}
    local pick = self.innerPick[b0]
    if pick ~= nil and from == nil then
        return pick.k or nil
    end
    local g = self:innerAt(b0, b1, false)
    if g == nil then
        return nil
    end
    local spots = {}
    local back = 0
    for k = b0 - 1, math.max(2, (from or 0) + 1, b0 - T.INNER_SEARCH), -1 do
        local w, wp, nx = self.wps[k], self.wps[k - 1], self.wps[k + 1]
        if w == nil or wp == nil or w.reverse or F.isManeuverPoint(w) or w.ring ~= g.b.ring then
            break
        end
        if k < b0 - 1 then
            back = back + math.sqrt((nx.x - w.x) ^ 2 + (nx.z - w.z) ^ 2)
        end
        if back > T.INNER_BACK then
            break
        end
        local hx, hz = F.norm(w.x - wp.x, w.z - wp.z)
        if hx ~= 0 or hz ~= 0 then
            spots[#spots + 1] = { k = k, back = back, x = w.x, z = w.z, hx = hx, hz = hz }
        end
    end
    local line = {}
    for k = #spots, 1, -1 do
        line[#line + 1] = spots[k]
    end
    if #line > 0 then
        tractorHeadings(line, g.fm, line[1].hx, line[1].hz)
    end
    local found = nil
    local modes, lanes = innerModes(self), innerLaneModes(self)
    for i = 1, #lanes * #T.INNER_LANES do
        local lane = T.INNER_LANES[(i - 1) % #T.INNER_LANES + 1]
        local mode = lanes[math.ceil(i / #T.INNER_LANES)]
        for _, s in ipairs(spots) do
            local pts = self:innerCornerPath(g, s.x, s.z, s.hx, s.hz, lane)
            if pts ~= nil and self:innerCornerPath(g, s.x + s.hx * T.INNER_MARGIN, s.z + s.hz * T.INNER_MARGIN, s.hx, s.hz, lane) ~= nil
                and self:innerWayFree(g, pts, (innerTrack(g, pts, s.thx, s.thz)), mode) then
                found = { k = s.k, lane = lane, spot = s }
                break
            end
        end
        if found ~= nil then
            break
        end
    end
    if found == nil and not lanesOnly then
        local list = {}
        for _, s in ipairs(spots) do
            if s.back <= T.INNER_DIRECT_BACK then
                self:innerDirects(g, list, s, s.back, s)
            end
        end
        for _, mode in ipairs(modes) do
            local q = self:innerBestDirect(g, list, mode)
            if q ~= nil then
                found = { k = q.k.k, direct = true, spot = q.k }
                break
            end
        end
    end
    if from == nil then
        self.innerPick[b0] = found or { k = false }
        self.innerPick[b0].spots = spots
        log("%s : angle rentrant (point %d) : %s", self:name(), b0 - 1, found == nil and "pas de départ libre avant l'angle, virage direct cherché à l'angle"
            or string.format("départ au point %d, %s", found.k, found.lane ~= nil and string.format("biais de %d largeur(s)", found.lane) or "pas la place pour le biais, virage direct"))
    end
    return found ~= nil and found.k or nil
end

-- virage depuis la pose de l'outil p (sens de marche hx, hz ; cap du tracteur thx, thz) : biais d'1 largeur, puis de 2 (si
-- lanes), puis virage direct ; least : au plus loin des bords et des objets quand rien n'est libre ;
-- renvoie points, suite du plan, texte, sinon nil
function T:innerChoose(g, p, name, lanes, least)
    local modes, ways = innerModes(self), innerLaneModes(self)
    for i = 1, lanes and not least and #ways * #T.INNER_LANES or 0 do
        local lane = T.INNER_LANES[(i - 1) % #T.INNER_LANES + 1]
        local pts, join, info = self:innerCornerPath(g, p.x, p.z, p.thx, p.thz, lane, T.INNER_LAUNCH_KINK)
        local why = tostring(join)
        if pts ~= nil then
            local track, crab = innerTrack(g, pts, p.thx, p.thz)
            local free, at = self:innerWayFree(g, pts, track, ways[math.ceil(i / #T.INNER_LANES)])
            if free then
                return pts, join, string.format("biais de %d largeur(s) (%.1f m, %.0f° au départ), virage de %.0f° au rayon %.1f m, tracteur à %.0f° du chemin au plus",
                    lane, info.diag, info.kink, info.arc, g.R, math.deg(crab))
            end
            why = string.format("hors du champ ou obstacle vers (%.1f, %.1f)", at.x, at.z)
        end
        log("%s : biais de %d largeur(s) impossible : %s", name, lane, why)
    end
    local list = {}
    self:innerDirects(g, list, p, 0, nil)
    local q, note = nil, ""
    if least then
        q = self:innerBestDirect(g, list, modes[#modes], true)
        if q ~= nil and q.low < g.width / 2 - T.INNER_LEAST then
            q = nil
        end
        note = q ~= nil and string.format(", au plus près %.1f m du bord ou d'un objet", q.low) or ""
    else
        for _, mode in ipairs(modes) do
            q = q or self:innerBestDirect(g, list, mode)
        end
    end
    if q == nil then
        return nil
    end
    local pts = forwardPoints(q, T.ANGLE_STEP)
    local join = self:innerJoin(g, q.e, pts)
    if join == nil then
        return nil
    end
    return pts, join, string.format("virage direct (%.0f° puis %.0f° au rayon %.1f m, droite %.1f m, côté suivant repris à %.1f m, tracteur à %.0f° du chemin au plus)%s",
        math.deg(q.a1), math.deg(q.a2), q.R, q.len, q.e, math.deg(q.crab), note)
end

-- machine relancée trop près de l'angle, rien de libre en avant d'ici : recul dans la ligne du plan (déjà passée) jusqu'au
-- départ trouvé par innerStart ; renvoie les points du tracteur, sinon nil
function T:innerBackUp(b0, g, spot, px, pz, s0)
    local from, to = g.fm - s0, spot.back + g.fm
    if to - from < 1 then
        return nil
    end
    local pts = { { x = px, z = pz } }
    local d, next = 0, from + 1
    for k = b0 - 2, 2, -1 do
        local w, nx = self.wps[k], self.wps[k + 1]
        if w.reverse or F.isManeuverPoint(w) or w.ring ~= g.b.ring then
            return nil
        end
        local dd = math.sqrt((nx.x - w.x) ^ 2 + (nx.z - w.z) ^ 2)
        while dd > 0.01 and next <= d + dd do
            local t = (next - d) / dd
            local x, z = nx.x + (w.x - nx.x) * t, nx.z + (w.z - nx.z) * t
            if not self:innerFree(x, z) then
                return nil
            end
            pts[#pts + 1] = { x = x, z = z }
            if next >= to then
                return pts
            end
            next = math.min(to, next + 1)
        end
        d = d + dd
    end
    return nil
end

-- coin d'abord : ligne finie une demi-largeur après l'angle, puis recul droit, outil levé, au départ du virage ; renvoie
-- points de l'outil, points du recul (tracteur), sinon nil : départ avant l'angle, le coin reste
function T:innerFirst(b0, b1, g)
    local spot = (self.innerPick ~= nil and self.innerPick[b0] or {}).spot
    if spot == nil then
        return nil
    end
    g = g or self:innerAt(b0, b1, false)
    if g == nil then
        return nil
    end
    local _, strict = innerModes(self)
    if strict and g.fm > T.INNER_FIRST_FRONT then
        return nil
    end
    local pts, s1 = {}, g.width / 2
    for k = 0, math.ceil(s1 / T.ANGLE_STEP) do
        local s = math.min(s1, k * T.ANGLE_STEP)
        local x, z = g.b.x + g.ux * s, g.b.z + g.uz * s
        if not self:innerFree(x, z) then
            return nil
        end
        pts[k + 1] = { x = x, z = z }
    end
    local back = self:innerBackUp(b0, g, spot, g.b.x + g.ux * (s1 - g.fm), g.b.z + g.uz * (s1 - g.fm), s1)
    if back == nil then
        return nil
    end
    return pts, back, spot
end

-- après le virage : avance dans l'axe du côté suivant (ajoutée à pts), recul à l'angle, ligne depuis son début ; renvoie
-- points du recul (tracteur), de la reprise (outil), suite du plan, m de coupe hors du champ, sinon nil (pas la place)
function T:innerLast(g, pts, thx, thz)
    if FieldWorkTaskInnerLast == nil then
        return nil
    end
    local _, strict = innerModes(self)
    return FieldWorkTaskInnerLast.plan(self, g, pts, thx, thz, strict, { path = forwardPath, points = forwardPoints, track = tractorTrack })
end

-- manœuvre lancée depuis la pose de l'outil ; atCorner : au repère de l'angle (rien de lancé avant)
function T:innerLaunch(b0, b1, atCorner)
    local g = self:innerAt(b0, b1, true)
    if g == nil then
        return false
    end
    local px, pz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    local hx, hz = F.norm(ox - px, oz - pz)
    local s0 = (ox - g.b.x) * g.ux + (oz - g.b.z) * g.uz
    if atCorner and (self.innerPick == nil or self.innerPick[b0] == nil) then
        self:innerStart(b0, b1)
    end
    local pick = self.innerPick ~= nil and self.innerPick[b0] or {}
    -- sens de marche de l'outil : la ligne du plan ; cap du tracteur : le vrai
    local p = { x = ox, z = oz, hx = g.ux, hz = g.uz, thx = hx, thz = hz }
    if not atCorner and pick.spot ~= nil then
        p.hx, p.hz = pick.spot.hx, pick.spot.hz
    end
    local name = string.format("%s : angle rentrant (point %d)", self:name(), b0 - 1)
    local pts, join, txt, back, first = nil, nil, nil, nil, nil
    if atCorner and math.abs(s0) < g.width then
        first, back = self:innerFirst(b0, b1, g)
        if first ~= nil then
            pts, join, txt = self:innerChoose(g, pick.spot, name, not pick.direct, false)
        end
        if pts == nil then
            first, back = nil, nil
        end
    end
    if pts == nil then
        pts, join, txt = self:innerChoose(g, p, name, not atCorner and not pick.direct, false)
    end
    if pts == nil and pick.spot ~= nil then
        back = self:innerBackUp(b0, g, pick.spot, px, pz, s0)
        if back ~= nil then
            pts, join, txt = self:innerChoose(g, pick.spot, name, not pick.direct, false)
        end
    end
    if pts == nil then
        back = nil
        local _, strict = innerModes(self)
        if atCorner and not strict then
            pts, join, txt = self:innerChoose(g, p, name, false, true)
        end
    end
    if pts == nil then
        log("%s : aucun virage en avant possible d'ici (%.1f m avant l'angle)", name, -s0)
        return false
    end
    local last, resume, joinLast, out = nil, nil, nil, nil
    if first ~= nil then
        last, resume, joinLast, out = self:innerLast(g, pts, pick.spot.thx, pick.spot.thz)
        local other = last == nil and FieldWorkTaskInnerLast ~= nil and FieldWorkTaskInnerLast.later(self, b0, b1, g, pick, innerModes(self), forwardPoints) or nil
        if other ~= nil then -- virage fini plus tôt, parti de plus loin : machine déjà droite le long du côté suivant
            pts, first, back, pick = other.pts, other.first, other.back, other
            last, resume, joinLast, out = other.last, other.resume, other.join, other.out
            txt = other.txt
        end
    end
    local legs = {}
    if first ~= nil then
        local l = self:virtualLeg(first, false, "tool", "angle rentrant : coin", F.TURN_SPEED, true)
        l.workDown = true
        legs[1] = l
    end
    if back ~= nil then
        local l = self:virtualLeg(back, true, "tractor", "angle rentrant : recul", F.REVERSE_SPEED, true)
        l.angleDown = true -- outil rebaissé au bout du recul
        legs[#legs + 1] = l
        txt = string.format("%srecul de %.1f m dans la ligne, puis ", first ~= nil and "coin fait, " or "",
            pick.spot.back + (first ~= nil and g.width / 2 or s0)) .. txt
    end
    local l = self:virtualLeg(pts, false, "tool", "angle rentrant", F.TURN_SPEED, last ~= nil)
    local _, strict = innerModes(self)
    local cut = last == nil or strict -- en Strict la machine récolte en tournant : moins de culture écrasée
    l.workDown = cut
    l.innerTurn = true -- garde-fou de FieldWorkTask.lua
    legs[#legs + 1] = l
    if last ~= nil then
        l = self:virtualLeg(last, true, "tractor", "angle rentrant : recul au coin", F.REVERSE_SPEED, true)
        l.angleDown = true -- outil rebaissé au bout du recul
        legs[#legs + 1] = l
        legs[2].angleDown = cut or nil -- sinon outil levé du 1er recul jusqu'au coin
        l = self:virtualLeg(resume, false, "tool", "angle rentrant : reprise", F.TURN_SPEED, false)
        l.workDown = true
        legs[#legs + 1] = l
        join = joinLast
        txt = string.format("%s, recul jusqu'au coin et ligne suivante depuis son début (coupe à %.1f m hors du champ au plus)", txt, math.max(0, out))
    elseif first ~= nil then
        txt = txt .. ", pas la place de reculer jusqu'au coin sans sortir la coupe du champ"
    end
    if (back == nil or first ~= nil) and self.toolCmd ~= "down" then
        self:toolDown("angle rentrant", b0 - 1)
    end
    self.stats.maneuvers = self.stats.maneuvers + 1
    self.leg = nil
    self.queue = legs
    self.joinIdx = join
    self.obs = nil
    self:setState("manoeuvre")
    log("%s, %.0f° : %s, départ %.1f m avant l'angle, suite du plan au point %d", name, math.deg(math.acos(F.clamp(g.cosT, -1, 1))), txt,
        back ~= nil and pick.spot.back or -s0, join)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTour] %s : %s, depart %.1f m, suite %d", name, txt, -s0, join))
    end
    return true
end

-- reprise du nettoyage d'un angle saillant suivi d'un côté court et d'un angle rentrant : si le biais ne peut pas partir
-- après la reprise (point join), un seul virage en S de la ligne d'avant au côté d'après ; P, refAt : ligne d'avant
-- (s m avant l'angle) ; Lb : départ des passes ; renvoie points de la reprise et suite du plan, sinon nil
function T:innerReprise(ni, join, Lb, P, refAt)
    local b0 = nil
    for k = ni, math.min(#self.wps, join + 40) do
        if F.isManeuverPoint(self.wps[k]) then
            b0 = k
            break
        end
    end
    if b0 == nil or not self.wps[b0].liveTurn then
        return nil
    end
    -- côté long : le S couperait à travers la culture et sauterait tout le bord ; bord suivi, l'angle rentrant se fait au bout
    local a, len = P(0, 0), 0
    for k = ni, b0 - 1 do
        local w = self.wps[k]
        len = len + math.sqrt((w.x - a.x) ^ 2 + (w.z - a.z) ^ 2)
        a = w
    end
    if len > T.INNER_S_SIDE then
        log("%s : nettoyage de l'angle : angle rentrant (point %d) à %.0f m, côté suivi jusqu'à lui, suite du plan au point %d", self:name(), b0 - 1, len, join)
        return nil
    end
    local b1 = b0
    while b1 < #self.wps and F.isManeuverPoint(self.wps[b1 + 1]) do
        b1 = b1 + 1
    end
    local g = self:innerAt(b0, b1, true)
    if g == nil or self:innerStart(b0, b1, join, true) ~= nil then
        return nil
    end
    local line = {}
    local s = -Lb
    while s < 0.01 do
        local p = P(s, 0)
        p.s = s
        local _, _, hx, hz = refAt(s)
        p.hx, p.hz = hx, hz
        line[#line + 1] = p
        s = s + 1
    end
    -- le tracteur est sur la ligne du plan, derrière l'outil, au bout du recul de la passe 2
    local t0 = P(-(Lb + g.fm), 0)
    local t0x, t0z = F.norm(line[1].x - t0.x, line[1].z - t0.z)
    tractorHeadings(line, g.fm, t0x, t0z)
    local list = {}
    for _, p in ipairs(line) do
        if p.s >= T.INNER_S_AFTER - Lb then -- la machine se remet d'abord dans l'axe après le recul
            self:innerDirects(g, list, p, 0, -p.s) -- ligne d'avant déjà faite par la passe 1 : rien de perdu à partir tôt
        end
    end
    local q = nil
    for _, mode in ipairs(innerModes(self)) do
        q = q or self:innerBestDirect(g, list, mode)
    end
    if q == nil then
        log("%s : nettoyage de l'angle : côté suivant court puis angle rentrant (point %d) : pas de virage en S libre", self:name(), b0 - 1)
        return nil
    end
    local pts = {}
    s = -Lb
    while s < -q.k do
        pts[#pts + 1] = P(s, 0)
        s = s + T.ANGLE_STEP
    end
    for _, p in ipairs(forwardPoints(q, T.ANGLE_STEP)) do
        pts[#pts + 1] = p
    end
    local j = self:innerJoin(g, q.e, pts)
    if j == nil then
        return nil
    end
    log("%s : nettoyage de l'angle : côté suivant court puis angle rentrant (point %d) : reprise en S, départ %.1f m avant l'angle, %.0f° puis %.0f° au rayon %.1f m, droite %.1f m, côté d'après repris à %.1f m, tracteur à %.0f° du chemin au plus",
        self:name(), b0 - 1, q.k, math.deg(q.a1), math.deg(q.a2), q.R, q.len, q.e, math.deg(q.crab))
    return pts, j
end
-- [FP-FIN arracheuse-angle-rentrant-direct]

-- lancé au départ (coupe vers Lb avant l'angle) : écart en biais, grand virage, suite du plan ; true si lancé
function T:innerCornerSwing(b0, b1)
    if self.liveAngleAt ~= nil and self:liveAngleAt(b0) then -- [FP angles-toutes-machines] FieldWorkTaskAngles.lua
        return self:liveAngleGo(b0, b1)
    end
    if self:innerLong() then -- [FP arracheuse-angle-rentrant-direct]
        return self:innerLaunch(b0, b1)
    end
    local g = self:innerCornerGeom(b0, b1)
    if g == nil then
        return false
    end
    local tool = self.io.mainTool
    if tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return false
    end
    local okM, ml, mr = pcall(tool.getAIMarkers, tool)
    if not okM or ml == nil or mr == nil then
        return false
    end
    local b, ux, uz, ix, iz, vx, vz, R = g.b, g.ux, g.uz, g.ix, g.iz, g.vx, g.vz, g.R
    local px, pz = self.io:tractorPose()
    local lxm, _, lzm = getWorldTranslation(ml)
    local rxm, _, rzm = getWorldTranslation(mr)
    local fx, fz = (lxm + rxm) / 2, (lzm + rzm) / 2
    local fm = math.max(1, (fx - px) * ux + (fz - pz) * uz)
    local half = g.width / 2
    local s0 = (fx - b.x) * ux + (fz - b.z) * uz
    local l0 = (fx - b.x) * ix + (fz - b.z) * iz
    local function P(s, l)
        return { x = b.x + ux * s + ix * l, z = b.z + uz * s + iz * l }
    end
-- [FP-DEBUT arracheuse-angle-rentrant-biais]
    local hx, hz = F.norm(fx - px, fz - pz)
    local why = "pas essayé"
    for _, lane in ipairs(T.INNER_LANES) do
        local pts, join, info = self:innerCornerPath(g, fx, fz, hx, hz, lane)
        if pts == nil then
            why = string.format("écart de %d largeur(s) : %s", lane, tostring(join))
            log("%s : angle rentrant (point %d) : %s, essai suivant", self:name(), b0 - 1, why)
        else
            local track = tractorTrack(pts, fm, hx, hz)
            local free, at = self:innerPathFree(pts, track, half)
            if not free then
                why = string.format("écart de %d largeur(s) : virage hors du champ ou dans un obstacle vers (%.1f, %.1f)", lane, at.x, at.z)
                log("%s : angle rentrant (point %d) : %s, essai suivant", self:name(), b0 - 1, why)
            else
-- [FP-DEBUT arracheuse-angle-sans-coupure]
                local l = self:virtualLeg(pts, false, "tool", "angle rentrant", F.TURN_SPEED, false)
-- [FP-FIN arracheuse-angle-sans-coupure]
                l.workDown = true
                if self.toolCmd ~= "down" then
                    self:toolDown("angle rentrant", b0 - 1)
                end
                self.stats.maneuvers = self.stats.maneuvers + 1
                self.leg = nil
                self.queue = { l }
                self.joinIdx = join
                self.obs = nil
                self:setState("manoeuvre")
                log("%s : angle rentrant (point %d, %.0f°) : départ %.1f m avant l'angle (coupe à %.1f m de la ligne, longueur machine %s m), biais %.1f m (%.0f° au départ), bas du virage à %d largeur(s) (%.1f m), virage %.0f° au rayon %.1f m, suite du plan au point %d, sans recul",
                    self:name(), b0 - 1, math.deg(math.acos(F.clamp(g.cosT, -1, 1))), -s0, l0, tostring(g.len), info.diag, info.kink, lane, info.off, info.arc, R, join)
                if ADTraces ~= nil and ADTraces.add ~= nil then
                    ADTraces.add(string.format("[AD-DemiTour] %s : angle rentrant point %d : depart %.1f m, biais %.1f m, ecart %d (%.1f m), virage %.0f, R %.1f, suite %d",
                        self:name(), b0 - 1, -s0, info.diag, lane, info.off, info.arc, R, join))
                end
                return true
            end
        end
    end
-- [FP-FIN arracheuse-angle-rentrant-biais]
    log("%s : angle rentrant (point %d) : %s, passe jusqu'à l'angle comme avant", self:name(), b0 - 1, why)
    return false
end
-- [FP-FIN arracheuse-angle-rentrant]
