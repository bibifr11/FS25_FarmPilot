-- ============================================================================================================
-- FarmPilot : FieldPlanHeadlands.lua
-- Fourrières du champ et des îlots : contour décalé tour par tour, coins arrondis, limite du centre.
-- 17/11/2026
--
-- Règles appliquées :
-- - fourrière k = contour décalé vers l'intérieur jusqu'à la ligne médiane de l'outil du tour k
--   (premier tour à une demi-largeur du bord, puis une largeur de chaque véhicule) ;
-- - plusieurs véhicules : les tours sont distribués à tour de rôle (véhicule 1, 2, ..., 1, 2...), chacun à sa largeur ;
-- - coins : chaque tour est arrondi au rayon de braquage quand ça tient (moins de culture laissée dans les coins
--   du champ qu'avec des arrondis concentriques, qui grossissent vers l'extérieur ; ceux-ci restent en réglage) ;
--   un arrondi qui rapprocherait l'outil du bord (coin rentrant du champ, coin d'îlot) est limité à la distance au bord ;
--   (17/11) coin rentrant du champ : rayon de braquage tant que l'outil ne déborde pas de plus de CONCAVE_IN au sommet
--   (tour extérieur) ou d'une demi-largeur sur la fourrière déjà faite (tours suivants) ;
--   trop petit pour le véhicule : coin laissé vif et marqué corner = true (manœuvre prévue plus tard) ;
-- - style des coins (réglage cornerStyle) : « arrondi » = comme ci-dessus ; « droit » = coin saillant laissé VIF
--   (corner = true) : l'outil va jusqu'au bord puis manœuvre de coin (voir FieldPlanOrder.lua) ; « auto » (défaut) =
--   arrondi si le coin est ouvert (angle intérieur > AUTO_OPEN_DEG) ou si l'arrondi laisse moins de AUTO_MISS m²
--   de manque (R² × (tan(φ/2) − φ/2), R = rayon + demi-largeur), sinon droit ; les coins rentrants restent arrondis ;
-- - (17/11) tour = contour décalé (onglets) puis « ouvert » au rayon : décalé encore du rayon vers l'intérieur puis
--   ressorti du rayon ; les morceaux trop étroits pour tourner disparaissent, une suite de petits sommets (bord courbe,
--   contour relevé bruité) devient un seul arc : courbure jamais plus forte que 1 / rayon, tour jamais plus près du
--   bord que son décalage ; les coins saillants sont ensuite arrondis exactement au rayon ;
-- - (17/11) « auto » hors récolte : coins saillants arrondis au rayon (comme le bord suivi par l'outil), sauf coin
--   très aigu (angle intérieur < AUTO_ACUTE_DEG) où la règle du manque s'applique ; récolte : règle d'origine
--   (coin vif dès que l'arrondi laisse trop de culture) ;
-- - chevauchement (overlap) : écart entre deux tours = largeur − chevauchement ; le premier tour reste à une
--   demi-largeur du bord ;
-- - tour qui n'a plus la place (contour disparu, trop petit pour tourner) : abandonné avec les suivants, avertissement ;
-- - îlot : un seul tour autour de lui, à la largeur du véhicule qui le travaille ;
-- - (19/11) débord du 1er tour : bord extérieur de l'outil OUTER_OVERLAP m au-delà du contour (culture coupée net,
--   pas de liseré debout) ; tours suivants inchangés ; îlot : bord intérieur de l'outil d'autant sur l'îlot ;
--   le générateur ne le demande (widths[1].outer) qu'avec une bordure praticable hors du champ ;
-- - sens de conduite des tours : horaire vu de dessus, nord en haut (z vers le sud), donc aire signée x, z positive.
--
-- - (25/11) tour complet (H.fullRing) : hors récolte, un tour après le premier est fait en entier, pointe étroite et
--   coin aigu compris ; il mord sur le tour précédent pour pouvoir tourner, jamais de ligne ajoutée.
--
-- Branché par : FieldPlanGenerator.lua (table globale FPPlanHeadlands).
-- ============================================================================================================

FPPlanHeadlands = {}
local H = FPPlanHeadlands

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
H.MIN_RADIUS_FACTOR = 0.5   -- rayon possible < 0,5 × rayon du véhicule : coin laissé vif
H.SIMPLIFY_TOL = 0.05       -- m : nettoyage d'un tour avant arrondi
H.CONCENTRIC = false         -- coins concentriques au tour le plus intérieur (sinon : chaque tour au rayon du véhicule)
H.AUTO_OPEN_DEG = 120        -- auto : coin plus ouvert que ça (angle intérieur) = arrondi
H.AUTO_MISS = 2.0            -- auto : manque laissé par l'arrondi au-delà duquel le coin reste droit (m²)
H.SHARP_RADIUS = 0.06        -- rayon symbolique d'un coin laissé vif volontairement
H.AUTO_ACUTE_DEG = 60        -- auto hors récolte : coin plus fermé que ça (angle intérieur) = règle du manque
H.AUTO_GAP_WIDTHS = 2.0      -- (28/11) auto hors récolte : arrondi pas viable (coin droit) s'il passe à plus de
                             -- 2 largeurs d'outil du sommet du coin ; contour ouvert au plus à ce rayon
H.OPEN_SIMPLIFY = 0.05       -- m : nettoyage du tour ouvert
H.CONCAVE_IN = 0.3           -- m : coin rentrant du tour extérieur, l'outil peut déborder d'autant au sommet du champ
H.FLAT_DEG = 25              -- (18/11) marche du contour : deux sommets de sens contraires sur une arête trop courte
                             -- pour leurs deux arrondis, virage net sous FLAT_DEG = un seul sommet (pas de coin vif)
H.OUTER_OVERLAP = 0.2        -- (19/11) m : 1er tour (et tour d'îlot), l'outil déborde d'autant au-delà de la culture

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function G()
    return FPPlanGeometry
end

-- (18/11) « marche » du tour (contour décalé : -35° puis +39° à 0,7 m d'intervalle, Champ 52) : les deux sommets
-- n'ont pas la place de leurs arrondis, roundCorners les laissait vifs (rayon réduit sous MIN_RADIUS_FACTOR) et
-- chacun recevait une manœuvre de coin pour un virage net de 5°. Ici : deux sommets voisins de sens contraires,
-- arête plus courte que leurs deux arrondis au rayon, virage net sous FLAT_DEG -> un seul sommet (croisement des
-- deux côtés, au plus à une arête + un rayon du milieu, sinon le milieu). Renvoie le polygone et le nombre fusionné.
function H.flatten(poly, radius)
    local geo = G()
    local flat = math.rad(H.FLAT_DEG)
    local pts = {}
    for i, p in ipairs(poly) do
        pts[i] = p
    end
    local merged = 0
    local changed = true
    while changed and #pts > 4 do
        changed = false
        local n = #pts
        for i = 1, n do
            local j = i % n + 1
            local a, b, c, d = pts[(i - 2) % n + 1], pts[i], pts[j], pts[j % n + 1]
            local hab, hbc, hcd = geo.heading(a, b), geo.heading(b, c), geo.heading(c, d)
            local pb, pc = geo.wrap(hbc - hab), geo.wrap(hcd - hbc)
            local len = geo.dist(b, c)
            local fit = radius * (math.tan(math.min(math.abs(pb), 3) / 2) + math.tan(math.min(math.abs(pc), 3) / 2))
            if pb * pc < 0 and len < fit and math.abs(geo.wrap(pb + pc)) < flat then
                local mx, mz = (b.x + c.x) / 2, (b.z + c.z) / 2
                local q = { x = mx, z = mz }
                local ux, uz = math.cos(hab), math.sin(hab)
                local vx, vz = math.cos(hcd), math.sin(hcd)
                local den = ux * vz - uz * vx
                if math.abs(den) > 1e-6 then
                    local t = ((c.x - b.x) * vz - (c.z - b.z) * vx) / den
                    local ix, iz = b.x + t * ux, b.z + t * uz
                    if (ix - mx) ^ 2 + (iz - mz) ^ 2 <= (len + radius) ^ 2 then
                        q = { x = ix, z = iz }
                    end
                end
                if b.corner or c.corner then
                    q.corner = true
                end
                pts[i] = q
                table.remove(pts, j)
                merged = merged + 1
                changed = true
                break
            end
        end
    end
    return pts, merged
end

-- oriente une polyligne fermée dans le sens de conduite ; keepCorners (18/11) : la marque des coins vifs
-- (corner = true) suit les sommets retournés (G.reverse ne la garde pas : sans elle le coin n'a pas de manœuvre)
function H.orient(pts, clockwise, keepCorners)
    local positive = G().signedArea(pts) >= 0
    if positive ~= clockwise then
        local out = G().reverse(pts)
        if keepCorners then
            local n = #pts
            for i = 1, n do
                out[i].corner = pts[n + 1 - i].corner
            end
        end
        return out
    end
    return pts
end

-- ouverture d'un tour au rayon r : décalé de r vers l'intérieur, puis de r vers l'extérieur (onglets) ; le plus
-- grand morceau ; nil si plus rien ne tient (le tour d'origine sert alors tel quel)
function H.open(loop, r, tick)
    local geo = G()
    if r <= 0.05 then
        return nil
    end
    local inner = geo.offsetInside(loop, r, tick)
    local best = inner[1]
    if best == nil or #best < 3 then
        return nil
    end
    local out = geo.offsetOutside(best, r, tick)
    if out == nil or #out < 3 then
        return nil
    end
    if (geo.signedArea(out) >= 0) ~= (geo.signedArea(loop) >= 0) then
        out = geo.reverse(out)
    end
    return geo.simplify(geo.clean(out), H.OPEN_SIMPLIFY), #inner
end

-- ------------------------------------------------------------------------------------------------------------
-- Tour complet (25/11)
-- ------------------------------------------------------------------------------------------------------------
-- Un tour après le premier, arrondi au rayon, peut laisser du terrain à personne : une pointe trop étroite pour y
-- tourner (le tour la coupait) ou un coin aigu (deux tours arrondis au même rayon s'écartent de bien plus qu'une
-- largeur). Règle : le tour est fait en entier ; là où il ne peut pas tourner sur son tracé, il s'écarte d'abord
-- vers le tour précédent (il mord sur le terrain déjà fait), tourne au rayon en passant par le sommet du tracé,
-- puis revient. Jamais de ligne ajoutée ; les lignes du centre vont jusqu'au bord réellement fait par le
-- dernier tour (le générateur prend ce tracé). Hors récolte seulement ; sans manque de plus de FULL_GAP_SHARE x
-- largeur, le tour ne change pas.
H.FULL_GAP_SHARE = 0.5   -- part de la largeur : manque entre deux tours au-delà duquel le tour est complété
H.FULL_NEAR = 1.0        -- m : sommet du tracé plus près du tour arrondi = rien à compléter là
H.FULL_SIMPLIFY = 0.5    -- m : nettoyage du tracé à coins vifs
H.FULL_LEAD = 2.5        -- x rayon : départ et retour sur le tour arrondi, avant et après le morceau complété
H.FULL_PAIR = 2.0        -- x rayon : deux coins saillants plus proches = un seul demi-tour
H.FULL_LONG = 3.0        -- x rayon : arête plus longue = suivie (un repère à chaque bout)
H.TIGHT_MIN_SHARE = 0.6  -- (28/11) rayon de l'attelage seul (2e essai d'un tour complet) jamais sous 0,6 x le rayon du plan
H.FULL_EDGE = 0.5        -- m : l'outil reste dans le champ à cette marge près

-- (28/11) rayon de l'attelage seul : le rayon du plan sans la marge de FPToolProfile (rayon x MARGIN + EXTRA).
-- Sert seulement au 2e essai d'un tour complet dont une pointe n'a pas la place au rayon avec marge (champ 56,
-- déchaumeur 8 m : 10,5 m -> 8 m ; sinon le lobe de la pointe, 600 m², restait à personne).
function H.tightRadius(radius)
    local P = FPToolProfile
    local m = P ~= nil and tonumber(P.RADIUS_MARGIN) or 1.25
    local e = P ~= nil and tonumber(P.RADIUS_EXTRA) or 0.5
    if m == nil or m <= 0 then
        return radius
    end
    return math.max(radius * H.TIGHT_MIN_SHARE, (radius - (e or 0)) / m)
end

function H.fullRing(path, raw, prevPath, step, radius, boundary, width, index)
    local geo = G()
    local sh = geo.simplify(geo.clean(raw), H.FULL_SIMPLIFY)
    sh = H.flatten(sh, radius)
    local n = #sh
    if n < 3 or #path < 3 or prevPath == nil or #prevPath < 3 then
        return path, 0, 0
    end
    local ccw = geo.signedArea(sh) >= 0
    local gapMax = H.FULL_GAP_SHARE * width
    local len, hd, inRun = {}, {}, {}
    for i = 1, n do
        local a, b = sh[i], sh[i % n + 1]
        len[i] = geo.dist(a, b)
        hd[i] = geo.heading(a, b)
    end
    local function outward(h)
        if ccw then
            return math.sin(h), -math.cos(h)
        end
        return -math.sin(h), math.cos(h)
    end
    local function turnAt(j)
        local phi = geo.wrap(hd[j] - hd[(j - 2) % n + 1])
        return phi, ((phi > 0) == ccw) and math.abs(phi) > math.rad(20)
    end
    -- vers l'extérieur du sommet j (bissectrice)
    local function outAt(j)
        local ax, az = outward(hd[(j - 2) % n + 1])
        local bx, bz = outward(hd[j])
        local ox, oz = ax + bx, az + bz
        local l = math.sqrt(ox * ox + oz * oz)
        if l < 1e-6 then
            return ax, az
        end
        return ox / l, oz / l
    end
    -- distance au tour précédent depuis (x, z) dans la direction (ux, uz) ; nil s'il n'est pas en face
    local function ahead(x, z, ux, uz)
        local best
        local far = { x = x + ux * 4 * step, z = z + uz * 4 * step }
        local from = { x = x, z = z }
        local np = #prevPath
        for i = 1, np do
            local t = geo.segIntersect(from, far, prevPath[i], prevPath[i % np + 1])
            if t ~= nil then
                local d = t * 4 * step
                if best == nil or d < best then
                    best = d
                end
            end
        end
        return best
    end
    -- de combien le passage par (x, z) doit s'écarter vers le tour précédent pour le rejoindre (jamais plus d'un demi-écart)
    local function excess(x, z, ux, uz)
        local d = ahead(x, z, ux, uz)
        if d == nil then
            return 0
        end
        return math.max(0, math.min(d - step, step / 2))
    end
    local any, all = false, true
    for i = 1, n do
        local a, b = sh[i], sh[i % n + 1]
        local d = geo.distToPoly(path, a.x, a.z)
        if d > width then
            inRun[i] = true -- le tour arrondi ne passe plus par là (pointe abandonnée)
        elseif d > H.FULL_NEAR and select(2, turnAt(i)) then
            -- coin saillant : manque entre le sommet de l'arrondi et le tour précédent, sur la bissectrice
            local ux, uz = outAt(i)
            local far = ahead(a.x, a.z, ux, uz)
            if far ~= nil and d + far - step > gapMax then
                inRun[i] = true
            end
        end
        if geo.distToPoly(path, (a.x + b.x) / 2, (a.z + b.z) / 2) > width then
            inRun[i] = true
            inRun[i % n + 1] = true
        end
    end
    for i = 1, n do
        any = any or inRun[i] == true
        all = all and inRun[i] == true
    end
    if not any or all then
        return path, 0, 0
    end
    local start = 1
    while inRun[start] do
        start = start + 1
    end
    local done, failed = 0, 0
    local k = 0
    while k < n do
        local i = (start + k - 1) % n + 1
        if not inRun[i] then
            k = k + 1
        else
            -- morceau i1 .. i2
            local run = {}
            while k < n and inRun[(start + k - 1) % n + 1] do
                run[#run + 1] = (start + k - 1) % n + 1
                k = k + 1
            end
            local i1, i2 = run[1], run[#run]
            -- départ et retour sur le tour arrondi : sur les arêtes d'avant et d'après le morceau, là où le tour
            -- arrondi suit encore le tracé
            local e0 = (i1 - 2) % n + 1
            local la = math.min(0.6 * len[e0], H.FULL_LEAD * radius)
            local pin = { x = sh[i1].x - la * math.cos(hd[e0]), z = sh[i1].z - la * math.sin(hd[e0]) }
            if geo.distToPoly(path, pin.x, pin.z) > H.FULL_NEAR then
                local e = (e0 - 2) % n + 1
                local l = math.min(0.3 * len[e], 1.5 * radius)
                pin = { x = sh[e0].x - l * math.cos(hd[e]), z = sh[e0].z - l * math.sin(hd[e]) }
            end
            local lb = math.min(0.6 * len[i2], H.FULL_LEAD * radius)
            local pout = { x = sh[i2].x + lb * math.cos(hd[i2]), z = sh[i2].z + lb * math.sin(hd[i2]) }
            if geo.distToPoly(path, pout.x, pout.z) > H.FULL_NEAR then
                local e = i2 % n + 1
                local l = math.min(0.3 * len[e], 1.5 * radius)
                pout = { x = sh[e].x + l * math.cos(hd[e]), z = sh[e].z + l * math.sin(hd[e]) }
            end
            local m = #path
            local sa, _, A = geo.project(path, pin.x, pin.z)
            local sb, _, B = geo.project(path, pout.x, pout.z)
            local poses = { { p = A, h = geo.heading(path[sa], path[sa % m + 1]) } }
            local r = 1
            while r <= #run do
                local j = run[r]
                local phi, convex = turnAt(j)
                if convex then
                    -- coins saillants qui se suivent de près : un seul virage, par le milieu de leur suite
                    local r2, chain = r, 0
                    while run[r2 + 1] ~= nil and len[run[r2]] < H.FULL_PAIR * radius and select(2, turnAt(run[r2 + 1])) do
                        chain = chain + len[run[r2]]
                        r2 = r2 + 1
                    end
                    if r2 > r then
                        local half, q = chain / 2, r
                        while half > len[run[q]] do
                            half = half - len[run[q]]
                            q = q + 1
                        end
                        local e = run[q]
                        local ox, oz = outward(hd[e])
                        local mx, mz = sh[e].x + half * math.cos(hd[e]), sh[e].z + half * math.sin(hd[e])
                        local ex = excess(mx, mz, ox, oz)
                        poses[#poses + 1] = { p = { x = mx + ex * ox, z = mz + ex * oz }, h = hd[e] }
                        r = r2
                    else
                        local hp = hd[(j - 2) % n + 1]
                        local ox, oz = outAt(j)
                        local e = excess(sh[j].x, sh[j].z, ox, oz)
                        poses[#poses + 1] = { p = { x = sh[j].x + e * ox, z = sh[j].z + e * oz }, h = hp + phi / 2 }
                    end
                end
                local last = run[r]
                if r < #run and len[last] > H.FULL_LONG * radius then
                    local d = 1.2 * radius
                    local c, s = math.cos(hd[last]), math.sin(hd[last])
                    poses[#poses + 1] = { p = { x = sh[last].x + d * c, z = sh[last].z + d * s }, h = hd[last] }
                    poses[#poses + 1] = { p = { x = sh[last].x + (len[last] - d) * c, z = sh[last].z + (len[last] - d) * s }, h = hd[last] }
                end
                r = r + 1
            end
            poses[#poses + 1] = { p = B, h = geo.heading(path[sb], path[sb % m + 1]) }
            local pts, ok = {}, #poses > 2
            for q = 1, #poses - 1 do
                local a, b = poses[q], poses[q + 1]
                local seg, l = geo.dubins(a.p, a.h, b.p, b.h, radius, 1.5)
                if l > 1.6 * geo.dist(a.p, b.p) + math.pi * radius then
                    ok = false
                    break
                end
                for _, p in ipairs(seg) do
                    pts[#pts + 1] = p
                end
            end
            if ok then
                for _, p in ipairs(pts) do
                    if not geo.inside(boundary, p.x, p.z) or geo.distToPoly(boundary, p.x, p.z) < width / 2 - H.FULL_EDGE then
                        ok = false
                        break
                    end
                end
            end
            -- morceau du tour arrondi remplacé : de A à B dans le sens du tour, jamais plus de la moitié du tour
            local keep = {}
            if ok then
                local q = sb % m + 1
                local guard = 0
                while guard <= m do
                    keep[#keep + 1] = path[q]
                    if q == sa then
                        break
                    end
                    q = q % m + 1
                    guard = guard + 1
                end
                local total, kept = geo.length(path, true), 0
                for q2 = 1, #keep - 1 do
                    kept = kept + geo.dist(keep[q2], keep[q2 + 1])
                end
                ok = keep[#keep] == path[sa] and kept > 0.5 * total
            end
            if ok then
                local out = { { x = A.x, z = A.z } }
                for _, p in ipairs(pts) do
                    out[#out + 1] = p
                end
                for _, p in ipairs(keep) do
                    out[#out + 1] = p
                end
                path = geo.clean(out, 0.05)
                done = done + 1
                if FPPlan ~= nil and FPPlan.log ~= nil then
                    FPPlan.log("fourrière %d : tour complété vers (%.0f, %.0f) (pointe étroite ou coin aigu : il mord sur le tour précédent, %d repère(s))",
                        index, sh[i1].x, sh[i1].z, #poses - 2)
                end
            else
                failed = failed + 1
                if FPPlan ~= nil and FPPlan.log ~= nil then
                    FPPlan.log("fourrière %d : tour non complété vers (%.0f, %.0f) au rayon %.1f m (pas la place de tourner dans le champ)", index, sh[i1].x, sh[i1].z, radius)
                end
            end
        end
    end
    return path, done, failed
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------

-- boundary : contour nettoyé (sens trigonométrique), widths = { {width=, vehicle=} ... } dans l'ordre des tours
-- widths[k].overlap = chevauchement avec le tour suivant ; cornerStyle = "auto" | "arrondi" | "droit"
-- harvest = récolte (auto : règle d'origine des coins)
-- renvoie rings = { {index, offset, width, vehicle, sharp, path, sharpCorners} }, bord intérieur de la bande (m)
-- keepCorners (18/11, ensileuse) : coins vifs gardés quand le tour est retourné (voir H.orient)
-- fanCorners (21/11, 1.2.0.1) : moissonneuse, coins du 1er tour gardés vifs pour le coin en éventail (FieldPlanOrder.cornerFan)
function H.buildField(boundary, widths, radius, clockwise, tick, warnings, cornerStyle, harvest, keepCorners, fanCorners)
    local geo = G()
    local rings = {}
    local offset = 0
    for k, wv in ipairs(widths) do
        local o = offset + wv.width / 2
        if k == 1 then
            o = math.max(0.05, o - (wv.outer or H.OUTER_OVERLAP)) -- (19/11) débord au-delà du contour
        end
        local loops = geo.offsetInside(boundary, o, tick)
        local loop = loops[1]
        local ok = loop ~= nil and geo.area(loop) >= math.max(wv.width * wv.width, 2 * radius * radius)
        if not ok then
            warnings[#warnings + 1] = string.format("fourrière %d abandonnée : plus de place (décalage %.1f m)", k, o)
            break
        end
        if #loops > 1 then
            warnings[#warnings + 1] = string.format("fourrière %d : le champ se sépare en %d morceaux, seul le plus grand est gardé", k, #loops)
        end
        local sharp = geo.simplify(loop, H.SIMPLIFY_TOL)
        local openR = radius
        if not harvest and (cornerStyle == nil or cornerStyle == "auto") then
            -- (28/11) outil étroit et grand rayon (semoir à pommes de terre 3 m, 22 m) : ouvert au rayon, le tour
            -- arrondissait tous les coins loin du bord ; ouvert au plus à 2 largeurs, chaque coin est jugé ensuite
            openR = math.min(radius, H.AUTO_GAP_WIDTHS * wv.width)
        end
        local opened, parts = H.open(sharp, openR, tick)
        if opened ~= nil then
            if parts > 1 then
                warnings[#warnings + 1] = string.format("fourrière %d : passages trop étroits pour tourner laissés de côté", k)
            end
            sharp = opened
        end
        local nFlat
        sharp, nFlat = H.flatten(sharp, radius)
        if nFlat > 0 and FPPlan ~= nil and FPPlan.log ~= nil then
            FPPlan.log("fourrière %d : %d marche(s) du contour sous %d° fusionnée(s) (pas de coin à manœuvrer)", k, nFlat, H.FLAT_DEG)
        end
        rings[#rings + 1] = {
            index = k,
            offset = o,
            width = wv.width,
            vehicle = wv.vehicle,
            sharp = sharp,
            raw = loop,
        }
        offset = offset + wv.width - (wv.overlap or 0)
    end
    local inner = #rings > 0 and rings[#rings].offset or 0
    cornerStyle = cornerStyle or "auto"
    -- arrondi des coins
    for _, ring in ipairs(rings) do
        local extra = H.CONCENTRIC and (inner - ring.offset) or 0
        local o = ring.offset
        local sh = ring.sharp
        local m = #sh
        local half = ring.width / 2
        local path, sharp = geo.roundCorners(sh, function(i, convex)
            if convex then
                local r = radius + extra
                if fanCorners and ring.index == 1 and FPPlanOrder ~= nil and FPPlanOrder.CORNER_FAN_MIN_DEG ~= nil then
                    -- (21/11, 1.2.0.0) récolte, 1er tour : coin gardé vif quel que soit le réglage « Coins », il est
                    -- fait en éventail (FieldPlanOrder.cornerFan) ; s'il ne passe pas, coin habituel
                    local a, b, c = sh[(i - 2) % m + 1], sh[i], sh[i % m + 1]
                    local phi = math.abs(geo.wrap(geo.heading(b, c) - geo.heading(a, b)))
                    if phi >= math.rad(FPPlanOrder.CORNER_FAN_MIN_DEG) and phi <= math.rad(FPPlanOrder.CORNER_FAN_MAX_DEG) then
                        return H.SHARP_RADIUS
                    end
                end
                if cornerStyle == "droit" or cornerStyle == "auto" then
                    local a, b, c = sh[(i - 2) % m + 1], sh[i], sh[i % m + 1]
                    local phi = math.abs(geo.wrap(geo.heading(b, c) - geo.heading(a, b)))
                    local keep = cornerStyle == "droit" and phi > math.rad(20)
                    local open = harvest and H.AUTO_OPEN_DEG or H.AUTO_ACUTE_DEG
                    if cornerStyle == "auto" and phi > math.rad(180 - open) then
                        local R = r + half
                        keep = R * R * (math.tan(math.min(phi, 3) / 2) - phi / 2) > H.AUTO_MISS
                    end
                    if cornerStyle == "auto" and not harvest and not keep then
                        -- (28/11) arrondi pas viable : il passe à plus de 2 largeurs du sommet, coin droit
                        local R = r + half
                        keep = R / math.cos(math.min(phi, 3) / 2) - R > H.AUTO_GAP_WIDTHS * ring.width
                    end
                    if keep then
                        return H.SHARP_RADIUS
                    end
                end
                return r
            end
            -- coin rentrant : arc au rayon de braquage tant qu'il ne rapproche pas l'outil du sommet du champ de
            -- plus de CONCAVE_IN (tour extérieur) ou d'une demi-largeur (tours suivants, sur la fourrière faite)
            local a, b, c = sh[(i - 2) % m + 1], sh[i], sh[i % m + 1]
            local phi = math.abs(geo.wrap(geo.heading(b, c) - geo.heading(a, b)))
            local cs = math.cos(phi / 2)
            local allow = ring.index == 1 and H.CONCAVE_IN or half
            if cs >= 0.9999 then
                return radius
            end
            return math.min(radius, math.max(math.min(radius, o), o + allow * cs / (1 - cs)))
        end, radius * H.MIN_RADIUS_FACTOR)
        -- (25/11) tour complet : pointe étroite ou coin aigu que l'arrondi laissait à personne (H.fullRing)
        ring.loopPath = path
        local before = rings[ring.index - 1]
        if not harvest and before ~= nil and before.loopPath ~= nil and ring.raw ~= nil then
            local n, failed
            path, n, failed = H.fullRing(path, ring.raw, before.loopPath, o - before.offset, radius, boundary, ring.width, ring.index)
            -- (28/11) pointe pas faite au rayon avec marge : 2e essai au rayon de l'attelage seul (tour plus serré
            -- là seulement), plutôt que de la laisser à personne
            local tight = H.tightRadius(radius)
            if failed > 0 and tight < radius - 0.05 then
                local n2
                path, n2 = H.fullRing(path, ring.raw, before.loopPath, o - before.offset, tight, boundary, ring.width, ring.index)
                n = n + n2
                if n2 > 0 and FPPlan ~= nil and FPPlan.log ~= nil then
                    FPPlan.log("fourrière %d : %d pointe(s) finie(s) au rayon de l'attelage %.1f m (%.1f m avec la marge ne passe pas)", ring.index, n2, tight, radius)
                end
            end
            ring.loopPath = path
            if n > 0 then
                -- un coin vif du tour arrondi peut avoir été remplacé
                sharp = 0
                for _, p in ipairs(path) do
                    if p.corner then
                        sharp = sharp + 1
                    end
                end
            end
        end
        ring.path = H.orient(path, clockwise, keepCorners)
        ring.sharpCorners = sharp
        if tick then
            tick(#path)
        end
    end
    local last = rings[#rings]
    return rings, last ~= nil and (last.offset + last.width / 2) or 0
end

-- tour d'un îlot à la largeur width ; renvoie la ligne de conduite et la limite extérieure de la bande travaillée
function H.buildIsland(island, width, radius, clockwise, tick, outer)
    local geo = G()
    local o = math.max(0.05, width / 2 - (outer or H.OUTER_OVERLAP)) -- (19/11) débord sur l'îlot
    local sharp = geo.offsetOutside(island, o, tick)
    if sharp == nil then
        return nil
    end
    sharp = geo.simplify(sharp, H.SIMPLIFY_TOL)
    if geo.signedArea(sharp) < 0 then
        sharp = geo.reverse(sharp)
    end
    local path, nSharp = geo.roundCorners(sharp, function(_, convex)
        if convex then
            return math.min(radius, o)
        end
        return radius
    end, radius * H.MIN_RADIUS_FACTOR)
    local outer = geo.offsetOutside(island, o + width / 2, tick)
    return {
        offset = o,
        width = width,
        sharp = sharp,
        path = H.orient(path, clockwise),
        sharpCorners = nSharp,
        outer = outer,
    }
end

return H
