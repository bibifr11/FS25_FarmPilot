-- [morceau] Entry : entrée du champ. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, G = fpp.O, fpp.G -- [morceau]

-- carré d'entrée : passes perpendiculaires au bord, la plus proche de l'entrée d'abord
function O.entrySquare(bld, boundary, entry, width, radius)
    local geo = G()
    local i = geo.project(boundary, entry.x, entry.z)
    local a, b = boundary[i], boundary[i % #boundary + 1]
    local h = geo.heading(a, b)
    local tx, tz = math.cos(h), math.sin(h)
    local nx, nz = -tz, tx
    -- normale vers l'intérieur
    if not geo.inside(boundary, entry.x + nx * 2, entry.z + nz * 2) then
        nx, nz = -nx, -nz
    end
    local half = O.SQUARE_SIZE / 2
    local offs = FPPlanRows.positions(-half, half, width)
    table.sort(offs, function(p, q)
        if math.abs(p) ~= math.abs(q) then
            return math.abs(p) < math.abs(q)
        end
        return p < q
    end)
    local prev = nil
    local inward = true
    for _, c in ipairs(offs) do
        local px, pz = entry.x + c * tx, entry.z + c * tz
        -- la passe va du bord jusqu'à 20 m, coupée au contour du champ
        local d0, d1 = 0, O.SQUARE_SIZE
        while d0 < d1 and not geo.inside(boundary, px + nx * d0, pz + nz * d0) do
            d0 = d0 + 0.5
        end
        -- [FP plan-dans-le-champ] champ moins profond que 20 m : la passe s'arrête au bord d'en face
        if bld.job.vine == nil then
            local d = d0 + 0.5
            while d + 0.5 <= d1 and geo.inside(boundary, px + nx * (d + 0.5), pz + nz * (d + 0.5)) do
                d = d + 0.5
            end
            d1 = math.min(d1, d)
        end
        if d1 - d0 >= width then
            local s = { x = px + nx * (d0 + 0.5), z = pz + nz * (d0 + 0.5) }
            local e = { x = px + nx * d1, z = pz + nz * d1 }
            if not inward then
                s, e = e, s
            end
            -- [FP-DEBUT plan-dans-le-champ] passe gardée seulement si elle et sa liaison restent dans le champ
            local pts, ok = nil, true
            if prev ~= nil then
                pts = geo.dubins(prev.b, geo.heading(prev.a, prev.b), s, geo.heading(s, e), radius, O.CURVE_STEP)
            end
            if bld.job.vine == nil then
                ok = geo.segInside(boundary, s, e)
                local q = prev == nil and { x = px + nx * d0, z = pz + nz * d0 } or prev.b
                for _, p in ipairs(pts or { s }) do
                    ok = ok and geo.segInside(boundary, q, p)
                    q = p
                end
                if ok and prev == nil then
                    local q0 = { x = entry.x + nx * (d0 + 0.5), z = entry.z + nz * (d0 + 0.5) }
                    ok = geo.segInside(boundary, q0, s)
                end
            end
            if not ok then
                break
            end
            -- [FP-FIN plan-dans-le-champ]
            if prev ~= nil then
                for k = 1, #pts - 1 do
                    bld:point(pts[k].x, pts[k].z, "turn", nil)
                end
            end
            bld.pass = bld.pass + 1
            if prev == nil then
                -- on entre outil baissé depuis l'entrée
                bld:point(entry.x, entry.z, "entry", { lower = true })
                bld:lineTo(s.x, s.z, "entry", nil)
            else
                bld:point(s.x, s.z, "entry", { lower = true })
            end
            bld:lineTo(e.x, e.z, "entry", nil)
            bld:last().raise = true
            prev = { a = s, b = e }
            inward = not inward
        end
    end
end

-- (21/11, 1.1.9.5, Lexion champ 56) carré d'entrée de la RÉCOLTE en éventail, au lieu des
-- passes aller-retour reliées par des demi-tours dans la culture (« spaghetti ») :
-- - toutes les passes partent du point d'entrée (au bord, dans le champ) ; passe i : coupe baissée, glissement en S
--   doux jusqu'à son décalage le long du bord (une largeur de coupe de plus à chaque passe, la plus proche de l'entrée
--   d'abord), puis tout droit vers l'intérieur jusqu'à FAN_LENGTH m au moins ; coupe levée ; RECUL sur sa trace jusqu'au
--   point d'entrée ; passe suivante ; la dernière passe n'a pas de recul (le plan continue depuis son bout) ;
-- - au moins FAN_WIDTH m dégagés en largeur (passes = largeur / largeur de coupe, arrondi au-dessus, au moins 2) ;
-- - une passe qui sortirait du champ est retirée ; moins de 2 passes possibles : ancien carré d'entrée (false).
O.FAN_LENGTH = 20      -- m de passe droite vers l'intérieur, au moins
O.FAN_WIDTH = 15       -- m dégagés en largeur, au moins
O.FAN_STEP = 1.0       -- m entre deux points d'une passe
O.FAN_FIRST_MORE = 4   -- m en plus pour la passe 1
O.FAN_NEXT_LESS = 8    -- m en moins pour les passes suivantes
O.FAN_BACK_MAX = 10    -- m de recul hors du champ par l'entrée, au plus
O.FAN_OTHER = 2        -- (29/11) passes de l'autre côté de l'entrée (une largeur de coupe chacune)

function O.entryFan(bld, boundary, entry, width, radius, ringPath, twoPasses)
    local geo = G()
    if boundary == nil or entry == nil or (width or 0) < 1 then
        return false
    end
    local i = geo.project(boundary, entry.x, entry.z)
    local a, b = boundary[i], boundary[i % #boundary + 1]
    local h = geo.heading(a, b)
    local tx, tz = math.cos(h), math.sin(h)
    local nx, nz = -tz, tx
    if not geo.inside(boundary, entry.x + nx * 2, entry.z + nz * 2) then
        nx, nz = -nx, -nz
    end
    -- point de départ : premier point dans le champ en entrant
    local d0 = 0
    while d0 < 10 and not geo.inside(boundary, entry.x + nx * d0, entry.z + nz * d0) do
        d0 = d0 + 0.5
    end
    local P0 = { x = entry.x + nx * (d0 + 0.5), z = entry.z + nz * (d0 + 0.5) }
    local n = math.max(2, math.ceil(O.FAN_WIDTH / width - 1e-6))
    -- [FP-DEBUT Moissonneuse-2-passes-entree] (5/12, champ 80, LEXION 6900 + Convio Flex 1080 : 4 passes d'entrée,
    -- 2 en éventail + FAN_OTHER de l'autre côté) moissonneuse (coupe attelée, hors ensileuse) : 2 passes
    -- d'entrée, rien de l'autre côté ; arracheuse et récolteuses sans coupe attelée inchangées
    if twoPasses then
        n = 2
    end
    -- [FP-FIN Moissonneuse-2-passes-entree]
    -- décalages le long du bord : 0, puis une largeur de plus à chaque passe, du côté où le champ continue
    local function sideRoom(sg)
        local k = 0
        for j = 1, n - 1 do
            local c = sg * j * width
            if geo.inside(boundary, P0.x + tx * c + nx * O.FAN_LENGTH, P0.z + tz * c + nz * O.FAN_LENGTH) then
                k = k + 1
            end
        end
        return k
    end
    local sg = sideRoom(1) >= sideRoom(-1) and 1 or -1
    -- départ du 1er tour depuis l'entrée (O.entryStart) : passes du côté où part le tour, à place égale
    local q0, q1 = nil, nil
    if ringPath ~= nil and #ringPath >= 3 then
        q0 = select(3, geo.project(ringPath, P0.x, P0.z))
        q1 = geo.ahead(ringPath, P0.x, P0.z, 2)
        local along = (q1.x - q0.x) * tx + (q1.z - q0.z) * tz
        local pref = along >= 0 and 1 or -1
        if sideRoom(pref) >= sideRoom(-pref) then
            sg = pref
        end
    end
    local passes = {}
    local function makePass(j, c)
        local T = c == 0 and 0 or math.max(O.FAN_T_MIN, O.FAN_T_K * math.sqrt(6 * math.abs(c) * math.max(radius or 5, 4)))
        -- passe 1 (tout droit) un peu plus longue, passes suivantes un peu plus courtes (essai en jeu du 26/11)
        local L = math.max(O.FAN_LENGTH, T + width) + (j == 0 and O.FAN_FIRST_MORE or -O.FAN_NEXT_LESS)
        L = math.max(L, T + 2)
        local pts = {}
        local ok = true
        local m = math.ceil(L / O.FAN_STEP)
        for k = 0, m do
            local u = L * k / m
            local t = T > 0 and math.max(0, math.min(1, u / T)) or 1
            local v = c * t * t * (3 - 2 * t)
            local x, z = P0.x + nx * u + tx * v, P0.z + nz * u + tz * v
            if not geo.inside(boundary, x, z) then
                ok = false
                break
            end
            pts[#pts + 1] = { x = x, z = z }
        end
        return ok and pts or nil
    end
    local straight = false
    for j = 0, n - 1 do
        local pts = makePass(j, sg * j * width)
        if pts ~= nil then
            passes[#passes + 1] = pts
            straight = straight or j == 0
        end
    end
    -- (29/11) l'autre côté de l'entrée aussi : FAN_OTHER passes (au moins 2 largeurs), faites juste après la passe tout
    -- droit, la plus proche d'abord : la place des tracteurs et des remorques qui entrent est dégagée des deux côtés
    local other = {}
    if #passes >= 2 and not twoPasses then -- [FP Moissonneuse-2-passes-entree]
        for j = 1, O.FAN_OTHER do
            local pts = makePass(j, -sg * j * width)
            if pts == nil then
                break
            end
            other[#other + 1] = pts
        end
        local first = straight and 2 or 1 -- après la passe tout droit
        for k = #other, 1, -1 do
            table.insert(passes, first, other[k])
        end
    end
    if #passes < 2 then
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("carre d'entree en eventail impossible (%d passe(s) dans le champ) : carre d'entree habituel", #passes)
        end
        return false
    end
    -- distance de la coupe devant la machine (repères de l'outil) + retrait du point d'entrée dans le champ
    local backOut = 0
    local bv = bld.vehicle or {}
    if type(bv.frontMarker) == "number" and type(bv.backMarker) == "number" and (bv.frontMarker + bv.backMarker) / 2 > 0.5 then
        backOut = math.min(O.FAN_BACK_MAX, math.ceil((bv.frontMarker + bv.backMarker) / 2 + d0 + 0.5))
    end
    for j, pts in ipairs(passes) do
        bld.pass = bld.pass + 1
        bld.pendingReverse = false
        -- passe 1 : baisse au point d'entrée ; suivantes : le recul finit au point d'entrée (rebroussement, gardé en
        -- recul), la baisse est posée au point suivant, en marche avant (jamais de baisse pendant un recul)
        local k0 = j == 1 and 1 or 2
        for k = k0, #pts do
            local wp = bld:point(pts[k].x, pts[k].z, "entry", nil)
            wp.reverse = false
            if k == k0 then
                wp.lower = true
            end
        end
        bld:last().raise = true
        if j < #passes or q0 ~= nil then
            -- recul sur sa trace jusqu'au point d'entrée, coupe levée
            for k = #pts - 1, 1, -1 do
                local wp = bld:point(pts[k].x, pts[k].z, "turn", { reverse = true })
                wp.reverse = true
            end
            -- le recul continue hors du champ par l'entrée, jusqu'à ce que la coupe (portée devant) soit revenue au
            -- bord : la passe suivante coupe depuis le bord. Arrêt avant un obstacle connu.
            for u = 1, backOut do
                local x, z = P0.x - nx * u, P0.z - nz * u
                local job = bld.job
                if job ~= nil and job.obstacleAt ~= nil then
                    local okCall, what = pcall(job.obstacleAt, x, z, 2)
                    if okCall and what ~= nil then
                        break
                    end
                end
                local wp = bld:point(x, z, "turn", { reverse = true, entryBack = true })
                wp.reverse = true
                wp.entryBack = true
            end
        end
    end
    bld.pendingReverse = false
    if FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log("carre d'entree en eventail : %d passes de %.1f m depuis (%.1f, %.1f) dont %d de l'autre cote, avance puis recul", #passes, width, P0.x, P0.z, #other)
    end
    if q0 ~= nil then
        return true, P0, math.atan2(nz, nx)
    end
    return true
end
O.ROOT_START_MAX = 50 -- [FP arracheuse-bandes-pleines] m d'avance au plus : 4 bandes = 12 m à rattraper au rayon réel
O.ROOT_JOIN_CLEAR = 15   -- m sans angle après le point où le 1er tour est rejoint, si possible
-- [FP-FIN arracheuse-entree-zone]

-- (26/11, Lexion champ 80 : éventail d'entrée, liaison, coin voisin en éventail, tout dans les mêmes 40 m) récolte
-- hors ensileuse : après le carré d'entrée en éventail (dernière passe reculée aussi jusqu'à l'entrée), le 1er tour
-- part de l'entrée : courbe coupe baissée du point d'entrée jusqu'au tour, dans le sens du tour ; le tour commence
-- au bout de la courbe, le bout sauté (et le coin voisin de l'entrée) est fait à la fin du tour.
-- Renvoie le point de départ du tour, ou nil (courbe hors du champ : rien n'est posé).
O.ENTRY_START_MIN = 6   -- m d'avance sur le tour au moins
O.ENTRY_START_MAX = 30  -- m d'avance au plus
O.ENTRY_START_K = 1.6   -- longueur de courbe au plus = K x distance droite + 2 m (pas de boucle)

-- [FP-DEBUT arracheuse-entree-zone]
-- courbe de (P0, cap h0) jusqu'au tour, dans son sens, sans sortir du champ, de adv à maxAdv m plus loin sur le tour
-- -> points, point du tour rejoint, longueur ; nil si aucune. free(q) : point du tour préféré (4e valeur : true si trouvé),
-- sinon le premier qui se rejoint
function O.startCurve(boundary, ringPath, P0, h0, radius, adv, maxAdv, maxLen, free)
    local geo = G()
    local other = nil
    while adv <= maxAdv do
        local q = geo.ahead(ringPath, P0.x, P0.z, adv)
        local q2 = geo.ahead(ringPath, P0.x, P0.z, adv + 1)
        local pts = geo.dubins(P0, h0, q, geo.heading(q, q2), radius, O.FAN_STEP)
        if pts ~= nil and #pts >= 2 then
            local len, prev = 0, P0
            for _, p in ipairs(pts) do
                len = len + geo.dist(prev, p)
                prev = p
            end
            local ok = len <= O.ENTRY_START_K * geo.dist(P0, q) + 2 and len <= (maxLen or len)
            local good = ok and (free == nil or free(q))
            if ok and (good or other == nil) then
                for _, p in ipairs(pts) do
                    if not geo.inside(boundary, p.x, p.z) then
                        ok = false
                        break
                    end
                end
                if ok and good then
                    return pts, q, len, true
                elseif ok then
                    other = { pts = pts, q = q, len = len }
                end
            end
        end
        adv = adv + 2
    end
    if other ~= nil then
        return other.pts, other.q, other.len, false
    end
    return nil
end

-- le 1er tour peut commencer en q : pas d'angle (plus de FPPlanCourse.CORNER_DEG) dans les O.ROOT_JOIN_CLEAR m qui
-- suivent, et la place d'arrondir les petits virages voisins au rayon radius (sinon point d'arrêt juste après la courbe)
function O.joinFree(ringPath, q, radius)
    local geo = G()
    local n = #ringPath
    local i = geo.project(ringPath, q.x, q.z)
    local corner = FPPlanCourse ~= nil and FPPlanCourse.CORNER_DEG or 45
    for _, way in ipairs({ 1, -1 }) do
        local d, prev = 0, q
        for k = 1, n do
            local j = way > 0 and (i + k - 1) % n + 1 or (i - k) % n + 1
            local b, c = ringPath[j], ringPath[way > 0 and j % n + 1 or (j - 2) % n + 1]
            d = d + geo.dist(prev, b)
            if d > O.ROOT_JOIN_CLEAR then
                break
            end
            if geo.dist(prev, b) > 0.05 and geo.dist(b, c) > 0.05 then
                local deg = math.abs(math.deg(geo.wrap(geo.heading(b, c) - geo.heading(prev, b))))
                if (deg > corner and way > 0) or (deg > 3 and deg <= corner and k == 1 and d < 2 * radius * math.tan(math.rad(deg) / 2) + 0.1) then
                    return false
                end
            end
            prev = b
        end
    end
    return true
end

function O.entryStart(bld, boundary, ringPath, P0, h0, radius, ringIndex, minAdv)
    local adv = minAdv or O.ENTRY_START_MIN -- [FP arracheuse-plan] arracheuse : reprise au bout des bandes déjà faites
    local maxAdv = math.max(minAdv ~= nil and O.ROOT_START_MAX or O.ENTRY_START_MAX, adv) -- [FP arracheuse-plan] borne fixe (sans minAdv : 30 m comme avant) [FP arracheuse-bandes-pleines] arracheuse : 50 m
    local pts, q, len = O.startCurve(boundary, ringPath, P0, h0, radius, adv, maxAdv) -- [FP arracheuse-entree-zone] même calcul, partagé
    if pts ~= nil then
        bld.pass = bld.pass + 1
        bld.pendingReverse = false
        for k, p in ipairs(pts) do
            local wp = bld:point(p.x, p.z, "headland", { ring = ringIndex })
            wp.reverse = false
            if k == 1 then
                wp.lower = true
                wp.entryStart = true
            end
        end
        bld.pass = bld.pass - 1
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("depart du 1er tour depuis l'entree : courbe de %.0f m coupe baissee jusqu'au tour en (%.1f, %.1f)", len, q.x, q.z)
        end
        return q
    end
    if FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log("depart du 1er tour depuis l'entree impossible (courbe hors du champ) : liaison habituelle")
    end
    return nil
end
