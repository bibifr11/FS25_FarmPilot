-- ============================================================================================================
-- FarmPilot : FieldPlanManeuverShapes.lua
-- Manœuvres de bout de rang, partie 1 : les FORMES. Un tracé est une suite de morceaux (ligne droite ou arc au
-- rayon de braquage, en avant ou en arrière) ; ce fichier construit les morceaux de chaque manœuvre du catalogue
-- et les déroule en points.
-- 17/11/2026
--
-- Règles appliquées :
-- - pur calcul : aucun appel au jeu, testable hors jeu, déterministe ;
-- - repère : x et z du monde, cap mathématique compté depuis +x vers +z (atan2(dz, dx)), gauche = cap + 90° ;
-- - les tracés sont ceux du POINT DE CONDUITE du tracteur (essieu arrière) ;
-- - demi-tours construits pour un rang suivant à GAUCHE, puis retournés en miroir s'il est à droite ;
-- - un arc en marche arrière tourne le véhicule comme l'arc avant du côté opposé (rotation rigide autour du centre) ;
-- - outil traîné : aucun arc en marche arrière, et une ligne droite d'alignement avant chaque recul.
--
-- Branché par : FieldPlanManeuverCatalog.lua (table globale FPManeuverShapes).
-- ============================================================================================================

FPManeuverShapes = {}
local S = FPManeuverShapes

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
S.STEP = 1.0             -- m, pas des points rendus
S.ARC_MAX_ANGLE = math.rad(8)
S.EPS = 1e-6
S.VINE_EQ_RADII = { 1.15, 1.3 } -- (04/12) vigne, outil traîné : rayons des équerres en plus, en multiples du rayon de braquage
S.WIDE_BULB = { 1.4, 1.8 } -- rayons des ampoules larges (outil traîné), en multiples du rayon de braquage

local sqrt, abs, max = math.sqrt, math.abs, math.max
local cos, sin, atan2 = math.cos, math.sin, math.atan2
local PI = math.pi

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- ligne droite de longueur signée (négative = marche arrière)
function S.line(len)
    if len < 0 then
        return { t = "S", len = -len, rev = true }
    end
    return { t = "S", len = len, rev = false }
end

-- arc : side = +1 à gauche, -1 à droite (côté du centre par rapport au cap), ang > 0, rev = marche arrière
-- rr : rayon propre à cet arc (facultatif ; sinon le rayon de braquage de la manœuvre)
function S.arc(side, ang, rev, rr)
    return { t = "C", side = side, ang = ang, rev = rev == true, r = rr }
end

function S.mirror(segs)
    local out = {}
    for i, s in ipairs(segs) do
        if s.t == "C" then
            out[i] = { t = "C", side = -s.side, ang = s.ang, rev = s.rev, r = s.r, revCurve = s.revCurve } -- [FP Vigne-Y 1.6.5.8]
        else
            out[i] = { t = "S", len = s.len, rev = s.rev }
        end
    end
    return out
end

-- ajoute les morceaux de b à la fin de a (les droites nulles sont ignorées)
function S.append(a, b)
    for _, s in ipairs(b) do
        if not (s.t == "S" and s.len < 1e-4) and not (s.t == "C" and s.ang < 1e-6) then
            a[#a + 1] = s
        end
    end
    return a
end

-- applique un morceau à une pose ; renvoie la pose finale
local function applySeg(x, z, h, s, r)
    if s.t == "S" then
        local l = s.rev and -s.len or s.len
        return x + l * cos(h), z + l * sin(h), h
    end
    r = s.r or r
    local cx, cz = x - s.side * r * sin(h), z + s.side * r * cos(h)
    local sweep = (s.rev and -s.side or s.side) * s.ang
    local c, sn = cos(sweep), sin(sweep)
    local dx, dz = x - cx, z - cz
    return cx + dx * c - dz * sn, cz + dx * sn + dz * c, h + sweep
end

function S.endPose(x, z, h, segs, r)
    for _, s in ipairs(segs) do
        x, z, h = applySeg(x, z, h, s, r)
    end
    return x, z, h
end

-- déroule les morceaux en points { x, z, h, reverse, seg } (premier point = départ).
-- reverse d'un point = sens du morceau qui y mène (le départ prend le sens du premier morceau).
function S.integrate(x, z, h, segs, r, step)
    step = step or S.STEP
    local pts = { { x = x, z = z, h = h, reverse = segs[1] ~= nil and segs[1].rev or false, seg = 0 } }
    for i, s in ipairs(segs) do
        local len = s.t == "S" and s.len or s.ang * (s.r or r)
        local n = math.max(1, math.ceil(len / step))
        if s.t == "C" then
            n = math.max(n, math.ceil(s.ang / S.ARC_MAX_ANGLE))
        end
        for k = 1, n do
            local part
            if s.t == "S" then
                part = { t = "S", len = s.len * k / n, rev = s.rev }
            else
                part = { t = "C", side = s.side, ang = s.ang * k / n, rev = s.rev, r = s.r }
            end
            local px, pz, ph = applySeg(x, z, h, part, r)
            pts[#pts + 1] = { x = px, z = pz, h = ph, reverse = s.rev, seg = i, revCurve = s.revCurve } -- [FP Vigne-Y 1.6.5.8] recul braqué voulu
        end
        x, z, h = applySeg(x, z, h, s, r)
    end
    return pts, x, z, h
end

-- longueurs avant / arrière et nombre de rebroussements d'une suite de morceaux
function S.measure(segs, r)
    local fwd, rev, cusps = 0, 0, 0
    local last = nil
    for _, s in ipairs(segs) do
        local len = s.t == "S" and s.len or s.ang * (s.r or r)
        if len > 1e-4 then
            if s.rev then
                rev = rev + len
            else
                fwd = fwd + len
            end
            if last ~= nil and last ~= s.rev then
                cusps = cusps + 1
            end
            last = s.rev
        end
    end
    return fwd, rev, cusps
end

-- ------------------------------------------------------------------------------------------------------------
-- Demi-tours (rang suivant à gauche, à l'écart latéral D > 0). Chaque cœur part de (0, 0) cap 0 et finit en
-- (0, D) cap pi : il est donc symétrique en longueur, ce qui permet de le décaler en avant ou en arrière.
-- ------------------------------------------------------------------------------------------------------------
-- opts : r, align (longueur d'alignement de l'outil traîné, 0 pour un outil porté), trailed, canReverse
-- renvoie une liste { name, segs } (tous les cœurs possibles pour cet écart)
function S.uturnCores(D, opts)
    local r = opts.r
    local cores = {}
    local twoR = 2 * r
    if D >= twoR - S.EPS then
        -- demi-tour simple : deux quarts de cercle et une droite
        cores[#cores + 1] = { name = "demi-tour", segs = S.append({}, {
            S.arc(1, PI / 2), S.line(D - twoR), S.arc(1, PI / 2) }) }
    else
        -- ampoule (oméga) : petit arc vers l'extérieur, grand arc, petit arc ; avant seulement
        local t = sqrt(max(0, 4 * r * r - ((D + twoR) / 2) ^ 2))
        local alpha = PI / 2 - atan2(D / 2 + r, t)
        cores[#cores + 1] = { name = "ampoule", segs = S.append({}, {
            S.arc(-1, alpha), S.arc(1, PI + 2 * alpha), S.arc(-1, alpha) }) }
        if opts.trailed then
            -- outil traîné : ampoules plus larges (angle d'attelage moindre) ; ailleurs que les équerres, elles
            -- tiennent dans une fourrière bornée des deux côtés
            for _, k in ipairs(S.WIDE_BULB) do
                local R = k * r
                if D < 2 * R - S.EPS then
                    local tR = sqrt(max(0, 4 * R * R - ((D + 2 * R) / 2) ^ 2))
                    local aR = PI / 2 - atan2(D / 2 + R, tR)
                    cores[#cores + 1] = { name = "ampoule-large", segs = S.append({}, {
                        S.arc(-1, aR, false, R), S.arc(1, PI + 2 * aR, false, R), S.arc(-1, aR, false, R) }) }
                end
            end
        end
        if opts.canReverse then
            -- équerre : quart de cercle, recul droit (après alignement pour un traîné), quart de cercle
            local al = opts.trailed and opts.align or 0
            cores[#cores + 1] = { name = "equerre", segs = S.append({}, {
                S.arc(1, PI / 2), S.line(al), S.line(-(al + twoR - D)), S.arc(1, PI / 2) }) }
            -- équerre opposée : premier quart de cercle du côté opposé au rang suivant (alignement sur la fourrière
            -- déjà libre), long recul droit qui repasse devant la passe de départ, quart de cercle vers le rang
            cores[#cores + 1] = { name = "equerre-opposee", segs = S.append({}, {
                S.arc(-1, PI / 2), S.line(al), S.line(-(al + twoR + D)), S.arc(-1, PI / 2) }) }
            -- (04/12) vigne, outil traîné : équerres à des rayons plus larges (angle d'attelage plus petit, outil aligné
            -- plus vite : avance d'alignement courte)
            for _, k in ipairs(opts.vineRadii or {}) do
                local R = k * r
                cores[#cores + 1] = { name = "equerre", segs = S.append({}, {
                    S.arc(1, PI / 2, false, R), S.line(al), S.line(-(al + 2 * R - D)), S.arc(1, PI / 2, false, R) }) }
            end
            if not opts.trailed then
                -- demi-tour en Y : avant à gauche, recul braqué à droite, avant à gauche (outil porté seulement)
                local phi = atan2(r - D / 2, sqrt(max(0, 4 * r * r - ((twoR - D) / 2) ^ 2)))
                cores[#cores + 1] = { name = "demi-tour-y", segs = S.append({}, {
                    S.arc(1, PI / 2 - phi), S.arc(-1, 2 * phi, true), S.arc(1, PI / 2 - phi) }) }
            end
        end
    end
    return cores
end

-- habille un cœur de demi-tour : décalage a le long du rang (négatif = recul d'abord), puis arrivée au point eu
-- (rang suivant, compté depuis le départ) avec une entrée droite d'au moins entry ; si le cœur finit trop loin,
-- avance d'alignement (traîné) puis recul jusqu'au début du rang.
function S.wrapU(coreSegs, a, eu, entry, align, endMargin)
    local segs = {}
    S.append(segs, { S.line(a) })
    S.append(segs, coreSegs)
    local b = a - eu
    if b >= entry - 1e-6 then
        S.append(segs, { S.line(b) })
    else
        S.append(segs, S.finalReverse(b, align, endMargin))
    end
    return segs
end

-- fin par recul jusqu'au début de passe, situé à b m (b < entrée) devant la fin de la manœuvre : avance
-- d'alignement puis recul ; endMargin > 0 (outil traîné) : le recul va endMargin plus loin (outil un peu AVANT le
-- point de baisse, jamais après) puis le véhicule revient en avant jusqu'au point de baisse.
function S.finalReverse(b, align, endMargin)
    local k = align
    if k < b + 0.5 then
        k = max(0, b)
    end
    local mg = endMargin or 0
    if k - b < 1e-3 then
        mg = 0
    end
    return { S.line(k), S.line(-(k - b + mg)), S.line(mg) }
end

-- ------------------------------------------------------------------------------------------------------------
-- Coins (passes non parallèles) : construits directement dans le monde à partir des deux lignes de passe.
-- ------------------------------------------------------------------------------------------------------------
-- intersection des droites (p0, d0) et (p1, d1) : point, ou nil si parallèles
function S.lineCross(p0, d0, p1, d1)
    local den = d0.x * d1.z - d0.z * d1.x
    if abs(den) < 1e-9 then
        return nil
    end
    local qx, qz = p1.x - p0.x, p1.z - p0.z
    local t = (qx * d1.z - qz * d1.x) / den
    return { x = p0.x + t * d0.x, z = p0.z + t * d0.z }
end

local function dot(ax, az, bx, bz)
    return ax * bx + az * bz
end

-- coin à l'arc : de P1 (cap d0) à P2 (cap d1), arc de rayon r tangent aux deux lignes.
-- renvoie segs, départ réel, arrivée réelle (P1 / P2 ou les points de tangence si P1 / P2 sont dans l'arc),
-- points de tangence T1, T2
function S.cornerArc(P1, d0, P2, d1, X, r)
    local psi = atan2(d0.x * d1.z - d0.z * d1.x, dot(d0.x, d0.z, d1.x, d1.z))
    local side = psi >= 0 and 1 or -1
    local th = abs(psi)
    local tl = r * math.tan(th / 2)
    local T1 = { x = X.x - tl * d0.x, z = X.z - tl * d0.z }
    local T2 = { x = X.x + tl * d1.x, z = X.z + tl * d1.z }
    local k1 = dot(T1.x - P1.x, T1.z - P1.z, d0.x, d0.z)
    local q = dot(P2.x - T2.x, P2.z - T2.z, d1.x, d1.z)
    local start = k1 >= 0 and P1 or T1
    local stop = q >= 0 and P2 or T2
    local segs = S.append({}, { S.line(max(0, k1)), S.arc(side, th), S.line(max(0, q)) })
    return segs, start, stop, T1, T2
end

-- coin carré : recul (ou avance) jusqu'au début de l'arc, arc, puis arrivée à P2 en avant ou, si P2 est en
-- deçà de la fin de l'arc, avance d'alignement puis recul jusqu'à P2.
function S.cornerSquare(P1, d0, P2, d1, X, r, entry, align, endMargin)
    local psi = atan2(d0.x * d1.z - d0.z * d1.x, dot(d0.x, d0.z, d1.x, d1.z))
    local side = psi >= 0 and 1 or -1
    local th = abs(psi)
    local tl = r * math.tan(th / 2)
    local T1 = { x = X.x - tl * d0.x, z = X.z - tl * d0.z }
    local T2 = { x = X.x + tl * d1.x, z = X.z + tl * d1.z }
    local k1 = dot(T1.x - P1.x, T1.z - P1.z, d0.x, d0.z)
    local q = dot(P2.x - T2.x, P2.z - T2.z, d1.x, d1.z)
    local segs = S.append({}, { S.line(k1), S.arc(side, th) })
    if q >= entry - 1e-6 then
        S.append(segs, { S.line(q) })
    else
        S.append(segs, S.finalReverse(q, align, endMargin))
    end
    return segs
end

-- [FP-DEBUT arracheuse-coin-recul] coin d'une machine à coupe devant (arracheuse) : la coupe finit le coin en
-- avançant jusqu'à P1 (au-delà si la fin du recul l'exige), puis recul braqué du côté opposé au virage (l'arrière part
-- vers l'extérieur, déjà récolté ou bordure), arrivée dans l'axe de la passe suivante, puis avance droite jusqu'à P2.
-- Si l'avance droite manque (< entry), le recul continue dans l'axe d'autant. rr : rayon propre du recul (facultatif).
-- Renvoie segs ou nil + raison.
function S.cornerBack(P1, d0, P2, d1, r, entry, rr)
    local psi = atan2(d0.x * d1.z - d0.z * d1.x, dot(d0.x, d0.z, d1.x, d1.z))
    local side = psi >= 0 and 1 or -1
    local th = abs(psi)
    local h0 = atan2(d0.z, d0.x)
    local arc = S.arc(-side, th, true, rr)
    local ex, ez = S.endPose(P1.x, P1.z, h0, { arc }, r)
    local nx, nz = -d1.z, d1.x
    local den = dot(d0.x, d0.z, nx, nz)
    if abs(den) < 0.2 then
        return nil, "coin trop ouvert"
    end
    local s1 = -dot(ex - P2.x, ez - P2.z, nx, nz) / den
    ex, ez = ex + s1 * d0.x, ez + s1 * d0.z
    local b = dot(P2.x - ex, P2.z - ez, d1.x, d1.z)
    local extra = 0
    if b < entry then
        extra = entry - b
    end
    return S.append({}, { S.line(s1), arc, S.line(-extra), S.line(b + extra) })
end
-- [FP-FIN arracheuse-coin-recul]

-- [FP-DEBUT arracheuse-coin-formes] coin d'une machine à coupe devant (arracheuse), formes à plusieurs
-- rebroussements : mid = morceaux du milieu, construits pour un virage à GAUCHE (retournés en miroir sinon), qui
-- tournent exactement de l'angle du coin. Les deux droites qui les encadrent sont calculées pour fermer sur P2 :
-- s le long de la passe finie (négative : recul d'abord dans la bande récoltée), b dans l'axe de la passe suivante
-- (négative : arrivée en recul sur P2 ; droite courte permise comme au coin carré d'un outil porté, le cap est
-- exact en fin de morceau). Renvoie segs, s, b ou nil + raison.
function S.cornerClose(P1, d0, P2, d1, mid, r)
    local den = d0.x * d1.z - d0.z * d1.x
    if abs(den) < 0.2 then
        return nil, "coin trop ouvert"
    end
    local psi = atan2(den, dot(d0.x, d0.z, d1.x, d1.z))
    if psi < 0 then
        mid = S.mirror(mid)
    end
    local h0 = atan2(d0.z, d0.x)
    local ex, ez, eh = S.endPose(0, 0, h0, mid, r)
    local dh = eh - h0 - psi
    if abs(atan2(sin(dh), cos(dh))) > 1e-3 then
        return nil, "cap final"
    end
    local wx, wz = P2.x - P1.x - ex, P2.z - P1.z - ez
    local s = (wx * d1.z - wz * d1.x) / den
    local b = (d0.x * wz - d0.z * wx) / den
    local segs = S.append({}, { S.line(s) })
    S.append(segs, mid)
    S.append(segs, { S.line(b) })
    return segs, s, b
end
-- [FP-FIN arracheuse-coin-formes]

-- [FP-DEBUT angle-par-dehors] angle rentrant (bord au creux du virage) sans grande boucle dans le champ : recul droit
-- dans ses traces, virage en avant par l'extérieur (écart du bord, grand arc, retour en ligne), recul droit
-- jusqu'à l'angle. out : le virage passe à cette distance (m) du sommet, côté champ ; lean (rad) : + = écart plus petit
-- sur le côté fini (recul plus court) et plus grand sur l'autre, - = l'inverse ; rr : rayon de l'écart et du retour
-- (grand = départ doux, l'arrière de l'outil ne part pas vers le bord) ; align : droite en avant avant de reculer.
-- Renvoie segs ou nil + raison
function S.cornerOuter(P1, d0, P2, d1, r, out, lean, rr, align)
    local th = abs(atan2(d0.x * d1.z - d0.z * d1.x, dot(d0.x, d0.z, d1.x, d1.z)))
    local e1 = max(0, r - (r - out) * sin((PI - th) / 2 + lean)) -- écart à la ligne finie, au plus loin
    local e2 = max(0, r - (r - out) * sin((PI - th) / 2 - lean)) -- écart à la ligne suivante
    if max(e1, e2) > r + rr then
        return nil, "virage trop serré"
    end
    local a1, a2 = math.acos(1 - e1 / (r + rr)), math.acos(1 - e2 / (r + rr))
    local mid = S.append({}, { S.arc(-1, a1, false, rr), S.arc(1, th + a1 + a2), S.arc(-1, a2, false, rr), S.line(align) })
    local segs, s, b = S.cornerClose(P1, d0, P2, d1, mid, r)
    if segs == nil then
        return nil, s
    end
    if s > 0 or b > 0 then
        return nil, "pas de recul"
    end
    return segs
end
-- [FP-FIN angle-par-dehors]

-- boucle 270° : avance s1, tour complet du côté opposé au virage (2 pi - angle), arrivée sur la ligne de la passe
-- suivante puis avance jusqu'à P2, ou plus loin si l'entrée droite manque (l'outil baisse alors plus tard).
-- Si la boucle devait commencer avant P1 (outil traîné long), elle commence plus tôt : l'outil lève avant le coin.
-- renvoie segs, départ (P1 ou avant), arrivée (P2 ou après), ou nil + raison
function S.cornerLoop(P1, d0, P2, d1, r, entry)
    local psi = atan2(d0.x * d1.z - d0.z * d1.x, dot(d0.x, d0.z, d1.x, d1.z))
    local side = psi >= 0 and -1 or 1
    local th = 2 * PI - abs(psi)
    local h0 = atan2(d0.z, d0.x)
    local ex, ez = S.endPose(P1.x, P1.z, h0, { S.arc(side, th) }, r)
    local nx, nz = -d1.z, d1.x
    local den = dot(d0.x, d0.z, nx, nz)
    if abs(den) < 0.2 then
        return nil, nil, "boucle : coin trop ouvert"
    end
    local s1 = -dot(ex - P2.x, ez - P2.z, nx, nz) / den
    local start = { x = P1.x, z = P1.z }
    if s1 < 0 then
        start = { x = P1.x + s1 * d0.x, z = P1.z + s1 * d0.z }
        ex, ez = ex + s1 * d0.x, ez + s1 * d0.z
        s1 = 0
    end
    local jx, jz = ex + s1 * d0.x, ez + s1 * d0.z
    local b = dot(P2.x - jx, P2.z - jz, d1.x, d1.z)
    local stop = { x = P2.x, z = P2.z }
    if b < entry then
        -- l'outil ne peut baisser qu'après l'entrée droite : il commence plus loin que prévu
        stop = { x = jx + entry * d1.x, z = jz + entry * d1.z }
        b = entry
    end
    return S.append({}, { S.line(s1), S.arc(side, th), S.line(b) }), start, stop
end

return S
