-- [morceau] CornerClean : nettoyage des angles. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log = fpp.F, fpp.T, fpp.log -- [morceau]

-- [FP-DEBUT arracheuse-nettoyage-angle]
-- Arracheuse, point d'arrêt du plan à un angle droit (planStop, tour de fourrière) : nettoyage de l'angle en 3 passes,
-- la coupe dirige (repères avant sur les lignes) :
-- 1) passe 1 : tout droit sur la ligne du tour jusqu'au bord (coupe au bord), puis la ramasseuse au bout si c'est
--    possible ; recul dans les traces jusqu'au départ des passes (ANGLE_BACK m avant l'angle) ;
-- 2) passe 2 : décalage d'une largeur vers l'intérieur (courbe douce, jamais plus serrée que le rayon), tout droit
--    jusqu'au bord, ramasseuse au bout si possible ; recul dans les traces jusqu'au départ des passes ;
-- 3) reprise : tout droit puis virage au rayon de braquage vers le côté suivant, et suite du plan sur ce côté.
-- Outil baissé en avant, levé avant chaque recul (bout de tronçon). Bord : io:onField (champ + bordure permise hors
-- Strict, contour seul en Strict), obstacles connus.
T.ANGLE_EDGE_MAX = 20   -- m : passe jusqu'au bord, au plus
T.ANGLE_OVERLAP = 0.1   -- m : recouvrement entre passe 1 et passe 2
T.ANGLE_STEP = 0.25     -- m : pas des points calculés
T.ANGLE_LEN_K = 1       -- [FP arracheuse-angle-longueur] départ des passes : au moins ça x la longueur de la machine avant l'angle
T.ANGLE_LEN_S = 2       -- la même chose quand la reprise passe deux angles d'un seul virage en S (elle part de là)
T.ANGLE_SHORT_LANE = 2  -- m : [FP arracheuse-angle-recul-place] recul raccourci : passe 2 sur sa ligne au moins à ça de l'angle
T.ANGLE_SHORT_SIDE = 0.3 -- m : [FP arracheuse-angle-recul-place] coupe comptée sur la ligne du tour à moins de ça de côté
T.ANGLE_SHORT_AGAIN = 2 -- m : [FP arracheuse-angle-recul-place] suite pas trouvée d'ici : nouvel essai après ça de recul
T.ANGLE_REAR = 5        -- m au moins : [FP arracheuse-angle-recul-place] arrière de la machine derrière le point de conduite

-- distance jusqu'au bord pour la coupe (coins avant de la coupe sur le champ, hors obstacles) depuis c, cap u
function T:angleEdge(cx, cz, ux, uz, half)
    local lx, lz = F.left(ux, uz)
    local io = self.io
-- [FP-DEBUT arracheuse-angle-longueur]
    local o = io ~= nil and io.opts or self.opts or {}
    local contour = o.field or (o.plan ~= nil and o.plan.boundary) or (io ~= nil and io.boundary) or nil
    if FPPlanGeometry == nil or FPPlanGeometry.inside == nil or type(contour) ~= "table" or #contour < 3 then
        contour = nil
    end
-- [FP-FIN arracheuse-angle-longueur]
    local len = 0
    local k = T.ANGLE_STEP
    while k <= T.ANGLE_EDGE_MAX + 0.01 do
        for _, q in ipairs({ -half, 0, half }) do
            local x, z = cx + ux * k + lx * q, cz + uz * k + lz * q
-- [FP-DEBUT arracheuse-angle-longueur]
            -- (19/12, Varitron champ 56 : nettoyage de l'angle fini hors du champ) bord = contour du champ seul, jamais
            -- la bordure permise : la coupe et la ramasseuse s'arrêtent au contour
            if contour ~= nil then
                if not FPPlanGeometry.inside(contour, x, z) then
                    return len
                end
            elseif io.onField ~= nil and not io:onField(x, z) then
                return len
            end
-- [FP-FIN arracheuse-angle-longueur]
            for _, zn in ipairs(self.obstacleZones or {}) do
                if zn.x ~= nil and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
                    return len
                end
            end
        end
        len = k
        k = k + T.ANGLE_STEP
    end
    return len
end

-- points du tracteur quand la coupe suit pts (machine rigide, tracteur fm derrière la coupe), départ cap u
local function tractorTrack(pts, fm, ux, uz)
    local out = {}
    local tx, tz = pts[1].x - ux * fm, pts[1].z - uz * fm
    for _, c in ipairs(pts) do
        local hx, hz = F.norm(c.x - tx, c.z - tz)
        tx, tz = c.x - hx * fm, c.z - hz * fm
        out[#out + 1] = { x = tx, z = tz }
    end
    return out
end

local function reversed(pts)
    local out = {}
    for i = #pts, 1, -1 do
        out[#out + 1] = pts[i]
    end
    return out
end

function T:cornerClean(b0, b1)
    local b = self.wps[b0 - 1]
    local a = self.wps[b0 - 2]
    if b == nil or a == nil or not b.planStop or self.geo == nil or self.geo.trailed or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        return false
    end
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local tool = self.io.mainTool
    if tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return false
    end
    local okM, ml, mr, mb = pcall(tool.getAIMarkers, tool)
    if not okM or ml == nil or mr == nil or mb == nil then
        return false
    end
    -- côté suivant : premier point du plan à plus de 1 m de l'angle
    local nxt, ni = nil, nil
    for k = b1 + 1, math.min(#self.wps, b1 + 40) do
        local w = self.wps[k]
        if w ~= nil and not w.reverse and (w.x - b.x) ^ 2 + (w.z - b.z) ^ 2 > 1 then
            nxt, ni = w, k
            break
        end
    end
    if nxt == nil then
        return false
    end
    local ux, uz = F.norm(b.x - a.x, b.z - a.z)
    local vx, vz = F.norm(nxt.x - b.x, nxt.z - b.z)
    local lx, lz = F.left(ux, uz)
    local side = (vx * lx + vz * lz) >= 0 and 1 or -1 -- côté de l'intérieur (vers le côté suivant)
    local ix, iz = lx * side, lz * side
    -- angle saillant seulement (droit devant après l'angle = hors du tour) ; angle rentrant : rien ici
    local width0 = tonumber(self.geo.width) or 3
    local loop = {}
    for k = 1, #self.wps do
        local w = self.wps[k]
        if w.ring ~= nil and w.ring == b.ring and not F.isManeuverPoint(w) and not w.reverse then
            loop[#loop + 1] = w
        end
    end
    if #loop >= 3 then
        local qx, qz = b.x + ux * width0, b.z + uz * width0
        local inside = false
        local j = #loop
        for k = 1, #loop do
            local pk, pj = loop[k], loop[j]
            if ((pk.z > qz) ~= (pj.z > qz)) and (qx < (pj.x - pk.x) * (qz - pk.z) / (pj.z - pk.z) + pk.x) then
                inside = not inside
            end
            j = k
        end
        if inside then
            log("%s : point d'arrêt %d : angle rentrant, pas de nettoyage d'angle", self:name(), b0 - 1)
            return false
        end
    end
    local px, pz = self.io:tractorPose()
    local lxm, _, lzm = getWorldTranslation(ml)
    local rxm, _, rzm = getWorldTranslation(mr)
    local bxm, _, bzm = getWorldTranslation(mb)
    local fx, fz = (lxm + rxm) / 2, (lzm + rzm) / 2 -- coupe
    local fm = math.max(1, (fx - px) * ux + (fz - pz) * uz)
    local back = math.max(0, (fx - bxm) * ux + (fz - bzm) * uz) -- coupe -> ramasseuse
    local width = tonumber(self.geo.width) or 3
    local half = width / 2
    local R = (self.geo.profile ~= nil and tonumber(self.geo.profile.turnRadius)) or 6.2
    local d = math.max(0.5, width - T.ANGLE_OVERLAP)
    local Ls = math.pi * math.sqrt(d * R / 2) -- courbe de décalage au rayon R au plus
    local Lb = math.max(Ls + 1, R + 1)        -- départ des passes : Lb m avant l'angle (coupe)
-- [FP-DEBUT arracheuse-angle-longueur]
    -- (19/12, Varitron champ 56 : passes parties 10,4 m avant l'angle) au moins ANGLE_LEN_K fois la longueur de la machine
    local vLen = self.vehicle ~= nil and self.vehicle.size ~= nil and tonumber(self.vehicle.size.length) or nil
    local LbS = Lb
    if vLen ~= nil and vLen > 0 then
        LbS = math.max(Lb, T.ANGLE_LEN_S * vLen)
        Lb = math.max(Lb, Ls + T.ANGLE_SHORT_LANE, T.ANGLE_LEN_K * vLen)
    end
-- [FP-FIN arracheuse-angle-longueur]
    local turnA = math.acos(F.clamp(ux * vx + uz * vz, -1, 1))
    local tanA = R * math.tan(math.min(turnA, math.rad(170)) / 2) -- lignes droites : début du virage de la reprise
-- [FP-DEBUT arracheuse-angle-trace]
    -- (20/12, Varitron champ 56, point 700 : recul de la passe 1 en ligne droite sur 40 m, tracteur sorti du champ
    -- sur le bord courbe, puis « Obstacle au demi-tour ») avant l'angle, les passes et les reculs suivent la ligne
    -- du plan (ses points, en arrière depuis l'angle) au lieu d'une droite ; après l'angle : droite comme avant
    local ref = { { x = b.x, z = b.z, d = 0 } }
    do
        local need = math.max(Lb, LbS, tanA * 1.5) + fm + 2
        local acc = 0
        local k = b0 - 2
        while acc < need and k >= 1 do
            local w = self.wps[k]
            if w == nil or w.reverse or F.isManeuverPoint(w) or (b.ring ~= nil and w.ring ~= b.ring) then
                break
            end
            local q = ref[#ref]
            local dd = math.sqrt((w.x - q.x) ^ 2 + (w.z - q.z) ^ 2)
            if dd > 0.05 then
                acc = acc + dd
                ref[#ref + 1] = { x = w.x, z = w.z, d = acc }
            end
            k = k - 1
        end
        if acc < need then
            local q = ref[#ref]
            local hx, hz = ux, uz
            if #ref >= 2 then
                hx, hz = F.norm(ref[#ref - 1].x - q.x, ref[#ref - 1].z - q.z)
            end
            ref[#ref + 1] = { x = q.x - hx * (need - acc), z = q.z - hz * (need - acc), d = need }
        end
    end
    local function refAt(s)
        local back = -s
        for k = 2, #ref do
            if ref[k].d >= back then
                local p0, p1 = ref[k - 1], ref[k]
                local t = (back - p0.d) / math.max(1e-6, p1.d - p0.d)
                local hx, hz = F.norm(p0.x - p1.x, p0.z - p1.z) -- sens de marche
                return p0.x + (p1.x - p0.x) * t, p0.z + (p1.z - p0.z) * t, hx, hz
            end
        end
        local q, r = ref[#ref], ref[#ref - 1] or ref[#ref]
        local hx, hz = F.norm(r.x - q.x, r.z - q.z)
        if hx == 0 and hz == 0 then
            hx, hz = ux, uz
        end
        local over = back - q.d
        return q.x - hx * over, q.z - hz * over, hx, hz
    end
    local function P(s, l)
        if s >= 0 or #ref < 2 then
            return { x = b.x + ux * s + ix * l, z = b.z + uz * s + iz * l }
        end
        local x, z, hx, hz = refAt(s)
        local nx, nz = F.left(hx, hz)
        return { x = x + nx * side * l, z = z + nz * side * l }
    end
-- [FP-FIN arracheuse-angle-trace]
-- [FP-DEBUT arracheuse-angle-aigu]
    -- (28/12, Terra Dos champ 27, point 221, angle de 127°, ligne courbe avant l'angle : machine en rond roues en butée)
    -- virage de la reprise au rayon R tangent à la ligne du tour là où il commence (sa vraie direction, pas celle de
    -- l'angle) et au côté suivant là où il finit : avant, le côté suivant commençait à plusieurs mètres de la fin du
    -- virage. Et départ des passes toujours avant ce virage : avant, 13,3 m pour un virage commencé 19,9 m avant l'angle
    local arc = { s = tanA, e = tanA, hx = ux, hz = uz }
    do
        local nvx, nvz = F.left(vx, vz)
        nvx, nvz = nvx * side, nvz * side
        local last = nil
        local t = 0
        while t <= ref[#ref].d do
            local q0, q1 = P(-t - 1, 0), P(math.min(0, -t + 1), 0)
            local hx, hz = F.norm(q1.x - q0.x, q1.z - q0.z)
            local nx, nz = F.left(hx, hz)
            local q = P(-t, 0)
            local cx, cz = q.x + nx * side * R, q.z + nz * side * R
            local f = (cx - b.x) * nvx + (cz - b.z) * nvz - R -- centre à R du côté suivant : virage tangent aux deux
            if f >= 0 and last ~= nil then
                arc = { s = t, e = (cx - b.x) * vx + (cz - b.z) * vz, hx = hx, hz = hz, cx = cx, cz = cz }
                break
            end
            last = f
            t = t + 0.1
        end
    end
    local tanMin = arc.s + 1 -- le virage de la reprise commence devant la coupe
    Lb = math.max(Lb, tanMin)
    LbS = math.max(LbS, Lb)
-- [FP-FIN arracheuse-angle-aigu]
    -- passe 1 : de la coupe actuelle au bord, sur la ligne du tour
    local s0 = (fx - b.x) * ux + (fz - b.z) * uz
    -- bord : celui du champ, au plus le bord de la bande du tour (coupe à une demi-largeur après l'angle)
    local edge1 = s0 + self:angleEdge(fx, fz, ux, uz, half)
    local e1 = math.max(s0, math.min(edge1, half))
    local p1 = {}
    local s = s0
    while s < e1 do
        p1[#p1 + 1] = P(s, 0)
        s = s + T.ANGLE_STEP
    end
    p1[#p1 + 1] = P(e1, 0)
    -- ramasseuse au bout (si possible)
    -- la coupe ne dépasse jamais le bord mesuré (contour en Strict)
    local fin1 = math.min(self:rootFinishFree(P(e1, 0).x - ux * fm, P(e1, 0).z - uz * fm, ux, uz, back + T.ROOT_FINISH_OVER), math.max(0, edge1 - e1))
    if fin1 >= T.ROOT_FINISH_MIN then
        p1[#p1 + 1] = P(e1 + fin1, 0)
    end
-- [FP-DEBUT arracheuse-angle-recul-place]
    -- recul le plus court : passe 2 sur sa ligne ANGLE_SHORT_LANE m avant l'angle, reprise en entier avant l'angle
    local LbMin = math.min(Lb, math.max(Ls + T.ANGLE_SHORT_LANE, R + 1, tanMin))
    -- passe 2 et reprise depuis un départ à Lb m avant l'angle ; lat : écart de la coupe à la ligne du tour au départ de
    -- la reprise (recul de la passe 2 raccourci)
    local function rest(Lb, lat)
        local side0 = lat or 0
        local back0 = side0 > 0 and math.pi * math.sqrt(side0 * R / 2) or 0 -- retour sur la ligne du tour, au rayon R au plus
        local function latAt(s)
            local t = back0 > 0 and (s + Lb) / back0 or 1
            return t < 1 and side0 * (1 + math.cos(math.pi * t)) / 2 or 0
        end
        -- passe 2 : courbe de décalage depuis le départ des passes, puis droite au bord
        local p2 = {}
        s = -Lb
        while s < -Lb + Ls do
            local t = (s + Lb) / Ls
            p2[#p2 + 1] = P(s, d * (1 - math.cos(math.pi * t)) / 2)
            s = s + T.ANGLE_STEP
        end
        local c2 = P(-Lb + Ls, d)
-- [FP-DEBUT arracheuse-angle-passe2-bout]
        -- (20/12, Varitron champ 56, points 680 et 700 : « passe 2 bord -2.0 m ») le bord était mesuré au plus 20 m
        -- (ANGLE_EDGE_MAX) depuis la fin de la courbe de décalage, à 22 m avant l'angle depuis le départ à 2 x la longueur :
        -- la passe 2 s'arrêtait avant l'angle. Mesure depuis au plus 5 m avant l'angle, sur la passe 2 (même sondage)
        local sM = math.max(-Lb + Ls, -5)
        local cM = P(sM, d)
        local edge2 = sM + self:angleEdge(cM.x, cM.z, ux, uz, half)
        log("%s : nettoyage de l'angle : passe 2 bord mesuré depuis %.1f m avant l'angle : %.1f m", self:name(), -sM, edge2)
-- [FP-FIN arracheuse-angle-passe2-bout]
        local e2 = math.min(edge2, half)
        while s < e2 do
            p2[#p2 + 1] = P(s, d)
            s = s + T.ANGLE_STEP
        end
        p2[#p2 + 1] = P(e2, d)
        local fin2 = math.min(self:rootFinishFree(P(e2, d).x - ux * fm, P(e2, d).z - uz * fm, ux, uz, back + T.ROOT_FINISH_OVER), math.max(0, edge2 - e2))
        if fin2 >= T.ROOT_FINISH_MIN then
            p2[#p2 + 1] = P(e2 + fin2, d)
        end
        -- reprise : droite jusqu'à R avant l'angle, virage au rayon R vers le côté suivant, droite, puis le plan
        local turn = math.acos(F.clamp(arc.hx * vx + arc.hz * vz, -1, 1)) -- angle du virage (rad)
        local n = math.max(4, math.ceil(R * turn / T.ANGLE_STEP))
        -- arc tangent aux deux côtés : centre à R de chaque côté [FP arracheuse-angle-aigu]
        local tanL, tanE = arc.s, arc.e
        local q = P(-tanL, 0)
        local sx, sz = q.x, q.z
        local cx, cz = arc.cx or (sx + ix * R), arc.cz or (sz + iz * R)
        local p3 = {}
        s = -Lb
        while s < -tanL do
            p3[#p3 + 1] = P(s, latAt(s))
            s = s + T.ANGLE_STEP
        end
        local ex, ez = b.x + vx * tanE, b.z + vz * tanE
        local a0 = math.atan2(sz - cz, sx - cx)
        local da = math.atan2(ez - cz, ex - cx) - a0
        da = (da + math.pi) % (2 * math.pi) - math.pi -- plus court, du début à la fin du virage
        for k = 0, n do
            local ang = a0 + da * k / n
            p3[#p3 + 1] = { x = cx + R * math.cos(ang), z = cz + R * math.sin(ang) }
        end
        -- point du plan où reprendre : premier point du côté suivant au-delà de la fin du virage + ANGLE_AFTER
        local join = nil
        for k = ni, math.min(#self.wps, ni + 60) do
            local w = self.wps[k]
            if w.reverse or F.isManeuverPoint(w) then
                break
            end
            if (w.x - b.x) * vx + (w.z - b.z) * vz >= tanE + T.ANGLE_AFTER then
                join = k
                break
            end
        end
        if join == nil then
            log("%s : nettoyage de l'angle : côté suivant trop court (moins de %.1f m), arrêt du plan comme avant", self:name(), tanE + T.ANGLE_AFTER)
            return nil
        end
        local jw = self.wps[join]
        local s3 = 0.5
        while s3 < (jw.x - ex) * vx + (jw.z - ez) * vz do
            p3[#p3 + 1] = { x = ex + vx * s3, z = ez + vz * s3 }
            s3 = s3 + T.ANGLE_STEP
        end
-- [FP-DEBUT arracheuse-angle-rentrant-direct]
        -- côté suivant court qui finit à un angle rentrant : la reprise passe les deux angles d'un seul virage en S
        local innerS = nil
        if side0 == 0 and self:innerLong() then
            local sp, sj = self:innerReprise(ni, join, Lb, P, refAt)
            if sp ~= nil then
                p3, join = sp, sj
                innerS = true
            end
        end
-- [FP-FIN arracheuse-angle-rentrant-direct]
        -- [FP-DEBUT ventor-angle-courbe]
        -- (24/12, Ventor 4150 champ 56, point 835 : bord courbe avant l'angle, coupe 10 m devant ; le recul de la passe 2
        -- finissait dans le prolongement du cap de l'angle, plusieurs mètres hors de la ligne : tracteur sorti du champ,
        -- manœuvre abandonnée) départ de la passe 2 : tracteur sur la ligne du plan, derrière la coupe, comme au bout du
        -- recul de la passe 1
        local u2x, u2z = ux, uz
        -- [FP arracheuse-angle-rentrant-direct] pareil pour toute arracheuse quand la reprise est en S (elle part de là)
        if innerS or self.longFront ~= nil and self:longFront() then
            local q = P(-(Lb + fm), 0)
            local hx, hz = F.norm(p2[1].x - q.x, p2[1].z - q.z)
            if hx ~= 0 or hz ~= 0 then
                u2x, u2z = hx, hz
            end
            log("%s : nettoyage de l'angle : départ de la passe 2 à %.0f° du cap de l'angle (ligne courbe)", self:name(),
                math.deg(math.abs(F.angle(ux, uz, u2x, u2z))))
        end
        local t2 = tractorTrack(p2, fm, u2x, u2z)
        -- [FP-FIN ventor-angle-courbe]
        return { p2 = p2, p3 = p3, t2 = t2, join = join, innerS = innerS, e2 = e2, fin2 = fin2, back0 = back0, tanL = tanL }
    end
    local q0 = self:innerLong() and LbS > Lb and rest(LbS) or nil
    if q0 ~= nil and q0.innerS then
        Lb = LbS -- reprise en S : il lui faut le recul long
    else
        q0 = rest(Lb)
    end
    if q0 == nil then
        return false
    end
-- [FP-FIN arracheuse-angle-recul-place]
    -- tronçons (la coupe suit les lignes en avant ; recul du tracteur dans ses traces)
    local t1 = tractorTrack(p1, fm, ux, uz)
-- [FP-DEBUT arracheuse-angle-trace]
    -- recul passe 1 : dans les traces, le long de la ligne du plan jusqu'au départ des passes (tracteur)
    local r1 = reversed(t1)
    do
        local sT = math.min(s0, 0) - fm - T.ANGLE_STEP
        while sT > -(Lb + fm) do
            r1[#r1 + 1] = P(sT, 0)
            sT = sT - T.ANGLE_STEP
        end
        r1[#r1 + 1] = P(-(Lb + fm), 0)
    end
-- [FP-FIN arracheuse-angle-trace]
    local legs = {}
    local function fwd(pts, label)
        local l = self:virtualLeg(pts, false, "tool", label, F.TURN_SPEED, true)
        l.workDown = true
        legs[#legs + 1] = l
    end
    local function rev(pts, label)
        local l = self:virtualLeg(pts, true, "tractor", label, F.REVERSE_SPEED, true)
        l.angleDown = true -- outil rebaissé au bout du recul
        legs[#legs + 1] = l
        return l
    end
    local function resume(q)
        fwd(q.p3, "angle : reprise")
-- [FP-DEBUT arracheuse-angle-sans-coupure]
        -- (20/12, Varitron champ 56 : arrêt entre la manœuvre d'angle et la reprise du plan) tronçon de reprise sans arrêt
        -- au bout (cusp) : la machine enchaîne sur le plan en roulant ; la vitesse du plan reprend au tronçon suivant
        legs[#legs].cusp = false
        legs[#legs].innerTurn = true -- [FP arracheuse-angle-aigu] garde-fou de FieldWorkTaskDrive.lua, pour toute reprise d'angle
-- [FP-FIN arracheuse-angle-sans-coupure]
    end
    -- passe 2, son recul et la reprise, départ Lp m avant l'angle
    local function second(q, Lp)
        fwd(q.p2, "angle : passe 2")
        local l = rev(reversed(q.t2), "angle : recul passe 2")
-- [FP-DEBUT arracheuse-angle-recul-place]
        -- recul arrêté Lc m avant l'angle : reprise d'ici, si la coupe a la place de revenir sur la ligne du tour
        l.angleBack = { full = Lp, min = math.min(Lp, tanMin), name = "reprise", from = function(Lc, any)
            local t = F.clamp((Lp - Lc) / Ls, 0, 1)
            local lat = d * (1 - math.cos(math.pi * t)) / 2
            if lat < T.ANGLE_SHORT_SIDE then
                lat = 0
            end
            local r = rest(Lc, lat)
            if r == nil or Lc - r.back0 < r.tanL or (q.innerS and not r.innerS and not any) then
                return nil
            end
            legs = {}
            resume(r)
            return legs, r.join
        end }
-- [FP-FIN arracheuse-angle-recul-place]
        resume(q)
    end
    fwd(p1, "angle : passe 1")
    local l1 = rev(r1, "angle : recul passe 1")
-- [FP-DEBUT arracheuse-angle-recul-place]
    -- recul arrêté Lc m avant l'angle (objet derrière, bord du champ) : passe 2 et reprise calculées d'ici
    l1.angleBack = { full = Lb, min = LbMin, name = "passe 2", from = function(Lc, any)
        local r = rest(Lc)
        -- reprise en S prévue : pas de recul raccourci qui ne laisse plus la place du S (any : objet qui ne part pas)
        if r == nil or (q0.innerS and not r.innerS and not any) then
            return nil
        end
        legs = {}
        second(r, Lc)
        return legs, r.join
    end, direct = function(Lc) -- objet qui reste là, trop près pour la passe 2 : reprise seule, d'ici
        local r = Lc >= tanMin and rest(Lc) or nil
        if r == nil then
            return nil
        end
        legs = {}
        resume(r)
        return legs, r.join
    end }
-- [FP-FIN arracheuse-angle-recul-place]
    second(q0, Lb)
    if self.toolCmd ~= "down" then
        self:toolDown("nettoyage de l'angle", b0 - 1)
    end
    self.leg = nil
    self.queue = legs
    self.joinIdx = q0.join
    self.obs = nil
    self:setState("manoeuvre")
    log("%s : nettoyage de l'angle (point %d, %.0f°) : passe 1 %.1f m (bord %.1f m, ramasseuse +%.1f m), passe 2 décalée de %.1f m %.1f m (ramasseuse +%.1f m), départ des passes %.1f m avant l'angle, reprise au rayon %.1f m, suite du plan au point %d",
        self:name(), b0 - 1, math.deg(turnA), e1 - s0 + fin1, e1, fin1, d, q0.e2 + Lb + q0.fin2, q0.fin2, Lb, R, q0.join)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTour] %s : nettoyage de l'angle point %d : passe 1 bord %.1f m +%.1f, passe 2 bord %.1f m +%.1f, reprise R %.1f, suite %d",
            self:name(), b0 - 1, e1, fin1, q0.e2, q0.fin2, R, q0.join))
    end
    return true
end

-- [FP-DEBUT arracheuse-angle-recul-place]
-- (25/12, Ventor 4150 champ 56, points 1822 et 1977 : benne ou objet derrière pendant le recul de la passe 1, 22 m puis
-- 18 m déjà reculés sur 30 : 10 s d'attente, nettoyage abandonné, rang repris 27 m plus loin) longueur du recul selon la
-- place derrière la machine : arrêté par un objet ou par le bord du champ, il s'arrête là et la suite (passe 2 ou reprise)
-- est recalculée d'ici, dès qu'il reste assez de longueur pour que les passes soient sur leurs lignes avant l'angle
-- (LbMin). Moins que ça : attente, comme avant. Renvoie true si la suite part d'ici.
function T:angleShortBack(why)
    local leg = self.leg
    local ab = leg ~= nil and leg.reverse and leg.angleBack or nil
    if ab == nil or leg.ref == nil then
        return false
    end
    if ab.stop and not leg.shortBack then -- [FP arracheuse-coupe-au-travail] recul au début du rang : fini ici
        leg.shortBack = true
        leg.stopped = true
        log("%s : %s : %s, recul arrêté %.1f m plus tôt que prévu", self:name(), tostring(leg.label), why,
            math.max(0, leg.ref.sEnd - (leg.lastS or 0)))
    end
    if not leg.shortBack then
        local left = math.max(0, leg.ref.sEnd - (leg.lastS or 0))
        local Lc = ab.full - left
        if Lc < ab.min then
            if not leg.shortLog then
                leg.shortLog = true
                log("%s : %s : %s, %.1f m avant l'angle : trop court pour la suite (%.1f m au moins), attente", self:name(), tostring(leg.label),
                    why, Lc, ab.min)
            end
            return false
        end
        if ab.failAt ~= nil and Lc < ab.failAt + T.ANGLE_SHORT_AGAIN then
            return false
        end
        local legs, join = ab.from(Lc)
        if legs == nil or #legs == 0 then
            ab.failAt = Lc
            return false
        end
        leg.shortBack = true
        leg.stopped = true
        self.queue = legs
        self.joinIdx = join
        log("%s : %s : %s, recul arrêté %.1f m avant l'angle (%.1f m prévus) : %s d'ici", self:name(), tostring(leg.label), why, Lc,
            ab.full, ab.name)
    end
    return true
end

-- arrière de la machine (tracteur en px, pz, cap hx, hz) hors du champ, bordure permise comprise (Strict : contour)
function T:angleRearOut(px, pz, hx, hz)
    if self.io.onField == nil then
        return false
    end
    local v = self.vehicle
    local size = v ~= nil and v.size or nil
    local rear = T.ANGLE_REAR
    if size ~= nil and tonumber(size.length) ~= nil then
        local ox, oz = self.io:toolPose()
        local front = (ox - px) * hx + (oz - pz) * hz + self:rootCutAhead(ox, oz, hx, hz)
        if v.rootNode ~= nil and getWorldTranslation ~= nil and tonumber(size.lengthOffset) ~= nil then
            local rx, _, rz = getWorldTranslation(v.rootNode)
            front = math.max(front, size.length / 2 + size.lengthOffset + (rx - px) * hx + (rz - pz) * hz)
        end
        rear = math.max(rear, size.length - front)
        -- [FP arracheuse-arriere-vrai] coupe attelée devant : pas comptée dans la longueur de la fiche
        if FieldWorkTaskManeuver ~= nil and FieldWorkTaskManeuver.rootRear ~= nil then
            rear = math.max(rear, FieldWorkTaskManeuver.rootRear(self) or 0)
        end
    end
    return not self.io:onField(px - hx * rear, pz - hz * rear)
end

-- objet qui ne part pas derrière un recul de la passe 1 trop court pour la passe 2 : reprise vers le côté suivant d'ici,
-- coupe baissée, sans passe 2 (avant : manœuvre du catalogue conduite par le tracteur, côté suivant commencé 10 m trop loin)
function T:angleDirect()
    local leg = self.leg
    local ab = leg ~= nil and leg.reverse and leg.angleBack or nil
    if ab == nil or ab.stop or leg.ref == nil then
        return false
    end
    local Lc = ab.full - math.max(0, leg.ref.sEnd - (leg.lastS or 0))
    local legs, join = nil, nil
    local what = ab.name
    if Lc >= ab.min then
        legs, join = ab.from(Lc, true)
    end
    if legs == nil then
        what = "reprise sans passe 2"
        if ab.direct ~= nil then
            legs, join = ab.direct(Lc)
        end
    end
    if legs == nil or #legs == 0 then
        return false
    end
    log("%s : %s : objet toujours derrière, %.1f m avant l'angle : %s d'ici", self:name(), tostring(leg.label), Lc, what)
    self.leg = nil
    self.obs = nil
    self.queue = legs
    self.joinIdx = join
    self:toolDown("nettoyage de l'angle", join)
    self:setState("manoeuvre")
    return true
end
-- [FP-FIN arracheuse-angle-recul-place]
-- [FP-FIN arracheuse-nettoyage-angle]
fpp.tractorTrack = tractorTrack -- [morceau]
