-- ============================================================================================================
-- FarmPilot : FieldWorkTaskFollow.lua
-- Travail au champ, partie calcul : lecture du plan (outil baissé ou levé sur chaque morceau, baisses, reculs),
-- découpe en tronçons de conduite, polylignes suivies, et les trois façons de piloter (outil en avant, tracteur en
-- avant ou en arrière, outil traîné en arrière guidé par l'angle d'attelage). PUR CALCUL : aucun appel au jeu.
-- 17/11/2026
--
-- Règles appliquées :
-- - points du plan : x, z = ligne de travail de l'outil ; tx, tz = tracteur (essieu arrière, point de conduite) dans
--   les manœuvres (kind = "turn" ou maneuver donné) ; ailleurs tx, tz = ligne de l'outil décalée sur le côté, le
--   tracteur est alors pris « behind » m plus loin dans le sens de marche ;
-- - reverse = true : le morceau qui MÈNE au point se fait en marche arrière ; lower / raise : outil baissé / relevé
--   au point (le morceau suivant est travaillé jusqu'au relevage) ;
-- - tronçon = suite de morceaux de même sens et même point suivi :
--     en avant, outil au travail ou ligne de travail (rang, fourrière) : c'est l'OUTIL qui suit la ligne (le tracteur
--     vise la ligne décalée de la distance tracteur -> outil, plus une correction de l'écart, part lente comprise) ;
--     outil traîné (17/11, champ 7 : zigzag) : essieu de l'outil en poursuite pure, angle d'attelage voulu, braquage
--     qui le tient (steerForwardTrailed), sans oscillation ;
--     en avant, manœuvre ou liaison : le TRACTEUR suit ses points (poursuite pure) ;
--     en arrière, outil porté : le tracteur suit ses points en reculant ;
--     en arrière, outil traîné : l'OUTIL suit sa ligne ou sa courbe, guidé par l'angle d'attelage : angle voulu =
--     angle qui tient la courbure de la ligne (cercle de l'essieu, attelage h et L) + correction de l'écart de l'outil
--     (cap vers un point devant lui, moins la corde de la courbe), borné à HITCH_MAX ; braquage du tracteur =
--     braquage qui tient l'angle actuel + rappel vers l'angle voulu : il braque d'abord à l'opposé pour casser
--     l'attelage, puis contre-braque pour le tenir ;
-- - rebroussement (changement de sens) : arrêt précis sur le point, puis tronçon suivant ;
-- - vitesse : travail (limite de l'outil), manœuvre, recul, liaison ; plus lent en courbe (rayon) et avant un
--   rebroussement ;
-- - angles « gauche positive » : gauche du véhicule = (dz, -dx) (x vers l'est, z vers le sud, comme le jeu) ;
--   braquage demandé en part du braquage maxi (+ = roues à gauche), en avant comme en arrière.
--
-- Branché par : FieldWorkTask.lua (table globale FieldWorkTaskFollow). Testé hors jeu :
-- tools/tests/fieldplan/test_fieldwork_task.lua.
-- ============================================================================================================

FieldWorkTaskFollow = {}
local F = FieldWorkTaskFollow

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
F.LOOK_MIN = 3.5            -- m : point visé devant le point suivi (au moins)
F.LOOK_MAX = 8.0
F.LOOK_TIME = 1.2           -- s : plus loin quand il roule plus vite
F.LOOK_TURN = 3.0           -- m : point visé dans une manœuvre (tracteur)
F.LOOK_REVERSE = 3.5        -- m : point visé en recul (outil porté)
F.LOOK_REVERSE_TOOL = 6.0   -- m : point visé par l'outil traîné en recul (au moins ; 1,2 x longueur de l'outil)
F.FB_GAIN = 0.8             -- part de l'écart de l'outil corrigée (point visé décalé d'autant)
F.FB_INTEGRAL = 0.05        -- part lente, par mètre roulé
F.FB_MAX = 1.5              -- m : décalage maxi du point visé par la correction
F.FB_HEADING_MAX = 30       -- degrés : outil plus en biais sur la ligne = pas de correction (entrée de ligne)
F.HITCH_MAX = math.rad(35)  -- angle d'attelage voulu au plus en recul (anti-portefeuille)
F.HITCH_STOP = math.rad(55) -- angle d'attelage au-delà duquel le recul s'arrête
F.K_HEADING = 3.5           -- recul traîné : correction du cap de l'outil sur K / point visé (par m)
F.K_HITCH = 1.5             -- recul traîné : angle d'attelage tenu sur L / K m
F.LOOK_TRAILED = 2.0        -- (17/11) avant traîné : point visé par l'essieu de l'outil, en x (h + L) (au moins LOOK_MIN)
F.K_HITCH_FWD = 0.6         -- (17/11) avant traîné : angle d'attelage rejoint sur 1 / K m
F.HITCH_FWD_MAX = math.rad(45) -- (17/11) avant traîné : angle d'attelage voulu au plus
F.HITCH_FWD_MAX_VINE = math.rad(60) -- [FP Vigne-attelage-60] vigne : demi-tours prévus jusqu'à 60° d'attelage (plan, 4/12)
F.FB_INTEGRAL_TRAILED = 0.02 -- (17/11) avant traîné : part lente, par mètre roulé
F.WORK_SPEED = 15           -- km/h : travail sans limite de l'outil (17/11 : 12 avant ; sinon limite de l'outil ou régulateur)
F.TURN_SPEED = 12           -- km/h : manœuvre en avant, bornée par le rayon (CURVE_SPEED) (17/11 : 8 avant)
F.TRANSIT_SPEED = 15        -- km/h : liaison, chemin (17/11 : 10 avant)
F.APPROACH_SPEED = 10       -- km/h : ligne d'approche (outil qui va baisser) (17/11 : 7 avant)
F.REVERSE_SPEED = 6         -- km/h : recul, outil porté (17/11 : 4 avant)
F.REVERSE_SPEED_TRAILED = 5 -- km/h : recul, outil traîné (17/11 : 3 avant)
F.ALIGN_SPEED = 4           -- km/h : recherche d'alignement (avance droite avant un recul traîné)
F.CURVE_RADIUS = 25         -- m : plus serré = plus lent
F.CURVE_SPEED = 1.0         -- km/h par m de rayon (18/11 : 0,55 avant, épandeur au rayon 6,5 m à 3,6 km/h, trop lent)
F.MIN_SPEED = 2             -- km/h au moins en roulant (sauf arrêt)
F.CUSP_TOL = 0.25           -- m : point de rebroussement atteint à moins de ça
F.CUSP_SLOW = 1.6           -- km/h par m restant avant un rebroussement ou un arrêt
F.CUSP_MIN = 0.8            -- km/h au plus bas en arrivant (le jeu cale en dessous)
F.EXTEND = 30               -- m de ligne droite ajoutés au bout d'un tronçon (point visé au-delà)
F.MERGE = 0.05              -- m : deux points plus proches = un seul
F.WINDOW = 12               -- m : recherche de la projection autour de la précédente

local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min
local atan2, atan, sin, cos = math.atan2, math.atan, math.sin, math.cos

-- ------------------------------------------------------------------------------------------------------------
-- Outils : vecteurs (gauche positive)
-- ------------------------------------------------------------------------------------------------------------
function F.norm(x, z)
    local l = sqrt(x * x + z * z)
    if l < 1e-9 then
        return 0, 1, 0
    end
    return x / l, z / l, l
end

function F.clamp(v, a, b)
    return max(a, min(b, v))
end

-- gauche d'une direction (x vers l'est, z vers le sud : comme le jeu, x local + = gauche)
function F.left(dx, dz)
    return dz, -dx
end

-- angle signé de a vers b, positif si b est à gauche de a
function F.angle(ax, az, bx, bz)
    local s = bx * az - bz * ax
    local c = ax * bx + az * bz
    return atan2(s, c)
end

function F.wrap(a)
    local r = (a + math.pi) % (2 * math.pi)
    if r < 0 then
        r = r + 2 * math.pi
    end
    return r - math.pi
end

-- cap « gauche positive » d'une direction du monde
function F.heading(dx, dz)
    return atan2(-dz, dx)
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils : polyligne suivie (s = abscisse ; prolongée de EXTEND m en ligne droite après son vrai bout)
-- ------------------------------------------------------------------------------------------------------------
local Ref = {}
F.Ref = Ref

function Ref.new(pts)
    local r = { x = {}, z = {}, s = {}, n = 0, sEnd = 0 }
    if #pts == 0 then
        return r
    end
    for _, p in ipairs(pts) do
        Ref.add(r, p.x, p.z)
    end
    return Ref.finish(r)
end

-- fin de la polyligne : vrai bout retenu, prolongement ajouté
function Ref.finish(r)
    r.sEnd = r.n > 0 and r.s[r.n] or 0
    -- prolongement : point visé au-delà du bout (rebroussement, fin de plan) dans l'axe du dernier morceau
    if r.n >= 2 then
        local dx, dz = F.norm(r.x[r.n] - r.x[r.n - 1], r.z[r.n] - r.z[r.n - 1])
        local ex, ez = r.x[r.n], r.z[r.n]
        Ref.add(r, ex + dx * F.EXTEND, ez + dz * F.EXTEND)
    end
    return r
end

function Ref.add(r, x, z)
    if r.n > 0 and abs(r.x[r.n] - x) + abs(r.z[r.n] - z) < F.MERGE then
        return
    end
    r.n = r.n + 1
    r.x[r.n], r.z[r.n] = x, z
    r.s[r.n] = r.n == 1 and 0 or r.s[r.n - 1] + sqrt((x - r.x[r.n - 1]) ^ 2 + (z - r.z[r.n - 1]) ^ 2)
end

-- morceau qui contient l'abscisse s
function Ref.seg(r, s)
    local lo, hi = 1, r.n - 1
    if hi < 1 then
        return 1
    end
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        if r.s[mid] <= s then
            lo = mid
        else
            hi = mid - 1
        end
    end
    return lo
end

function Ref.point(r, s)
    if r.n == 1 then
        return r.x[1], r.z[1]
    end
    s = F.clamp(s, 0, r.s[r.n])
    local i = Ref.seg(r, s)
    local l = r.s[i + 1] - r.s[i]
    local t = l > 1e-9 and (s - r.s[i]) / l or 0
    return r.x[i] + (r.x[i + 1] - r.x[i]) * t, r.z[i] + (r.z[i + 1] - r.z[i]) * t
end

-- direction à l'abscisse s (moyenne sur s - h .. s + h)
function Ref.tangent(r, s, h)
    if r.n < 2 then
        return 0, 1
    end
    h = h or 1
    local ax, az = Ref.point(r, max(0, s - h))
    local bx, bz = Ref.point(r, min(r.s[r.n], s + h))
    if abs(bx - ax) + abs(bz - az) < 1e-6 then
        local i = Ref.seg(r, s)
        return F.norm(r.x[i + 1] - r.x[i], r.z[i + 1] - r.z[i])
    end
    local dx, dz = F.norm(bx - ax, bz - az)
    return dx, dz
end

-- projection de (x, z) : abscisse, écart (gauche positive), distance ; recherche autour de hint (± win m)
function Ref.project(r, x, z, hint, win)
    if r.n < 2 then
        return 0, 0, r.n == 1 and sqrt((x - r.x[1]) ^ 2 + (z - r.z[1]) ^ 2) or 0
    end
    local i0, i1 = 1, r.n - 1
    if hint ~= nil then
        i0 = Ref.seg(r, max(0, hint - (win or F.WINDOW)))
        i1 = Ref.seg(r, hint + (win or F.WINDOW))
    end
    local best, bs, be = math.huge, 0, 0
    for i = i0, i1 do
        local ax, az = r.x[i], r.z[i]
        local ux, uz = r.x[i + 1] - ax, r.z[i + 1] - az
        local l2 = ux * ux + uz * uz
        local t = 0
        if l2 > 1e-12 then
            t = ((x - ax) * ux + (z - az) * uz) / l2
        end
        -- avant le premier point : projection sur la droite du premier morceau (abscisse négative)
        if i > 1 or t > 0 then
            t = F.clamp(t, 0, 1)
        end
        if i < r.n - 1 then
            t = min(t, 1)
        end
        local px, pz = ax + ux * t, az + uz * t
        local d = sqrt((x - px) ^ 2 + (z - pz) ^ 2)
        if d < best - 1e-9 then
            local l = sqrt(l2)
            local dx, dz = ux / max(l, 1e-9), uz / max(l, 1e-9)
            local lx, lz = F.left(dx, dz)
            best, bs, be = d, r.s[i] + t * l, (x - px) * lx + (z - pz) * lz
        end
    end
    return bs, be, best
end

-- ------------------------------------------------------------------------------------------------------------
-- Lecture du plan
-- ------------------------------------------------------------------------------------------------------------
-- point de manœuvre : tx, tz = tracteur (essieu arrière)
function F.isManeuverPoint(w)
    return w ~= nil and (w.kind == "turn" or w.maneuver ~= nil)
end

-- (18/11) baisse jamais suivie d'un recul : un point de baisse placé DANS une manœuvre avant son recul (demi-tour-
-- recul : la manœuvre dépasse le début du rang, recule, puis repart sur le rang) baissait l'outil, le relevait
-- « avant un recul », et plus rien ne le rebaissait : les rangs suivants étaient faits outil levé. Ici :
-- - recul dans une plage outil baissé, sans travail avant lui (que des points de manœuvre depuis la baisse) : la
--   baisse est reportée au bout du recul (point où la marche avant repart, début du rang, outil aligné) ;
-- - recul après du travail (rang, fourrière) : le travail fait reste baissé, levée au rebroussement (déjà faite par
--   la tâche), et une nouvelle baisse au bout du recul ;
-- - morceaux en recul jamais baissés. Le plan lui-même n'est pas changé (lower / raise gardés tels quels).
function F.lowerAfterReverse(wps, an)
    local n = an.n
    an.lowerAt = {}
    for i = 1, n do
        an.lowerAt[i] = wps[i].lower == true and an.down[i] == true or nil
    end
    local i = 1
    while i <= n do
        if an.lowerAt[i] then
            local low, worked = i, false
            local k = i + 1
            while k <= n and an.down[k - 1] do
                if wps[k].reverse then
                    local c = k
                    while c < n and wps[c + 1].reverse do
                        c = c + 1
                    end
                    if not worked then
                        an.lowerAt[low] = nil
                        for m = low, k - 2 do
                            an.down[m] = false
                        end
                    end
                    for m = k - 1, c - 1 do
                        an.down[m] = false
                    end
                    an.reportedLowers = (an.reportedLowers or 0) + 1
                    if c < n and an.down[c] then
                        an.lowerAt[c] = true
                    end
                    low, worked, k = c, false, c + 1
                else
                    if not F.isManeuverPoint(wps[k]) then
                        worked = true
                    end
                    k = k + 1
                end
            end
            i = math.max(i + 1, k)
        else
            i = i + 1
        end
    end
end

-- { n, down[i] (outil baissé sur le morceau i -> i + 1), nextLower[i], lowerAt[i] (baisse au point i, reculs
-- déjà sautés : F.lowerAfterReverse), rows (nombre de passes) }
-- [FP-DEBUT arracheuse-bande-rebroussement] passes d'entrée d'arracheuse (bandes en travers) : le 1er point d'une
-- bande tombe sur le dernier point du recul qui la précède ; fusionnés au calcul du plan, ce point était noté en
-- marche avant (16/12, 1.7.0.5, champ 56, point 119 : morceau 118 -> 119 conduit en avant vers un point 1 m DERRIÈRE
-- la machine, braquage à fond, 11 m hors du plan). Point de rebroussement remis en recul (en mémoire, plan gardé tel
-- quel) : recul jusqu'à lui, puis la bande en avant
function F.fixEntryCusps(wps)
    local fixed = 0
    for i = 3, #wps - 1 do
        local a, b, c, d = wps[i - 2], wps[i - 1], wps[i], wps[i + 1]
        if c.rootEntry == true and b.reverse == true and c.reverse ~= true and d.reverse ~= true then
            local vx, vz, lv = F.norm(b.x - a.x, b.z - a.z)
            local ux, uz, lu = F.norm(c.x - b.x, c.z - b.z)
            local wx, wz, lw = F.norm(d.x - c.x, d.z - c.z)
            if lv > 1e-3 and lu > 1e-3 and lw > 1e-3 and vx * ux + vz * uz > 0.5 and ux * wx + uz * wz < -0.5 then
                c.reverse = true
                fixed = fixed + 1
            end
        end
    end
    return fixed
end
-- [FP-FIN arracheuse-bande-rebroussement]

function F.analyse(wps)
    local cusps = F.fixEntryCusps(wps) -- [FP arracheuse-bande-rebroussement]
    local an = { n = #wps, down = {}, nextLower = {}, cuspFixed = cusps }
    local state = false
    for i = 1, an.n do
        local w = wps[i]
        if w.lower then
            state = true
        end
        if w.raise then
            state = false
        end
        an.down[i] = state
    end
    an.down[0] = false
    F.lowerAfterReverse(wps, an)
    local nl = nil
    for i = an.n, 1, -1 do
        if an.lowerAt[i] then
            nl = i
        end
        an.nextLower[i] = nl
    end
    return an
end

-- sens de marche du point suivi au point i (du point i vers i + 1, sinon de i - 1 vers i)
function F.moveDir(wps, i)
    local a, b = wps[i], wps[i + 1]
    if b == nil or abs(b.x - a.x) + abs(b.z - a.z) < 1e-6 then
        a, b = wps[i - 1], wps[i]
        if a == nil then
            return 1, 0
        end
    end
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    return dx, dz
end

-- sens du véhicule au point i (sens du morceau qui y mène, retourné en recul)
function F.faceDir(wps, i)
    local a, b = wps[i - 1], wps[i]
    local rev = b.reverse == true
    if a == nil or abs(b.x - a.x) + abs(b.z - a.z) < 1e-6 then
        a, b = wps[i], wps[i + 1]
        if b == nil then
            return 1, 0
        end
        rev = b.reverse == true
    end
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    if rev then
        dx, dz = -dx, -dz
    end
    return dx, dz
end

-- position du tracteur (point de conduite) au point i ; behind = tracteur -> outil, attelage droit ; gx = outil
-- décalé sur le côté (+ = gauche). Points de manœuvre : tx, tz du catalogue, qui tient déjà compte du décalage ;
-- ailleurs : ligne de l'outil (tx, tz si donnés), tracteur behind m plus loin et décalé de -gx quand le plan ne
-- donne pas tx, tz
function F.tractorPoint(wps, i, behind, gx)
    local w = wps[i]
    if F.isManeuverPoint(w) and w.tx ~= nil then
        return w.tx, w.tz
    end
    local fx, fz = F.faceDir(wps, i)
    if w.tx == nil and gx ~= nil and gx ~= 0 then
        local lx, lz = F.left(fx, fz)
        return w.x + fx * behind - lx * gx, w.z + fz * behind - lz * gx
    end
    return (w.tx or w.x) + fx * behind, (w.tz or w.z) + fz * behind
end

-- mode du morceau k (de k - 1 à k) : reverse, mode ("tool" | "tractor"), travail
function F.segmentMode(wps, an, k, trailed)
    local w = wps[k]
    local rev = w.reverse == true
    local work = an.down[k - 1] == true
    local mode
    if rev then
        mode = trailed and "tool" or "tractor"
    elseif work then
        mode = "tool"
    elseif F.isManeuverPoint(w) or w.kind == "link" then
        mode = "tractor"
    else
        mode = "tool"
    end
    return rev, mode, work
end

-- [FP-DEBUT arracheuse-coupe-dirige] manœuvre du plan (coins, boucles) en avant : la coupe suit ses points x, z
-- (ligne de l'outil). Demi-tours calculés sur place (« live ») et liaisons : inchangés (autre fonction)
function F.cutLeadsAt(w)
    return w ~= nil and w.maneuver ~= nil and w.maneuver ~= "live" and w.kind ~= "link"
end
-- [FP-FIN arracheuse-coupe-dirige]

-- tronçon qui commence au morceau k : { k0, k1, reverse, mode, cusp, ref, maneuver, work }
-- (21/11, 1.1.9.3) kMax facultatif : tronçon arrêté au plus à ce point (partie droite d'une passe avant un coin
-- arrondi invalide, voir FieldWorkTask:checkManeuver)
function F.buildLeg(wps, an, k, geo, kMax)
    local n = an.n
    if k < 2 or k > n then
        return nil
    end
    local rev, mode = F.segmentMode(wps, an, k, geo.trailed)
    -- [FP arracheuse-coupe-dirige] arracheuse : en avant, la coupe suit TOUT le plan (rangs, fourrières, manœuvres)
    if geo.cutLeads and not rev and F.cutLeadsAt(wps[k]) then
        mode = "tool"
    end
    local k1 = k
    local anyWork = an.down[k - 1] == true
    while k1 < n and (kMax == nil or k1 < kMax) do
        local r2, m2 = F.segmentMode(wps, an, k1 + 1, geo.trailed)
        if geo.cutLeads and not r2 and F.cutLeadsAt(wps[k1 + 1]) then
            m2 = "tool" -- [FP arracheuse-coupe-dirige]
        end
        if r2 ~= rev or m2 ~= mode then
            break
        end
        k1 = k1 + 1
        anyWork = anyWork or an.down[k1 - 1] == true
    end
    local cusp = k1 >= n or (wps[k1 + 1].reverse == true) ~= rev
    -- (23/11, 1.2.5.0) demi-tour calculé sur place qui commence par un recul : arrêt au bout du rang
    if not cusp and not rev and wps[k1 + 1].liveTurn and wps[k1 + 1].startsReverse then
        cusp = true
    end
    local pts = {}
    for i = k - 1, k1 do
        local x, z
        if mode == "tool" then
            x, z = wps[i].x, wps[i].z
        else
            x, z = F.tractorPoint(wps, i, geo.behind, geo.gx)
        end
        pts[#pts + 1] = { x = x, z = z, i = i }
    end
    -- début à rebours (le point suivi a dépassé le premier point, par ex. recul arrêté au-delà du début du rang) :
    -- premier morceau retiré
    while #pts >= 3 do
        local ax, az = F.norm(pts[2].x - pts[1].x, pts[2].z - pts[1].z)
        local bx, bz = F.norm(pts[3].x - pts[2].x, pts[3].z - pts[2].z)
        if ax * bx + az * bz > -0.5 then
            break
        end
        table.remove(pts, 1)
    end
    local ref = Ref.new({})
    local sAt = {}
    for _, p in ipairs(pts) do
        Ref.add(ref, p.x, p.z)
        sAt[p.i] = ref.s[ref.n]
    end
    for i = k - 1, k1 do
        sAt[i] = sAt[i] or 0
    end
    Ref.finish(ref)
    local name = nil
    for i = k, k1 do
        if wps[i].maneuver ~= nil then
            name = wps[i].maneuver
            break
        end
    end
    -- (22/11, 1.2.1.3, Lexion champ 56 coincée sur la façade de la maison) outil PORTÉ baissé dans une manœuvre (coin
    -- en trois temps, coin arrondi...) : le tracteur suit SES points du catalogue (tx, tz, rayon de braquage respecté).
    -- Le point visé « ligne de l'outil + behind x tangente » suppose le cap du véhicule = tangente de la ligne de
    -- l'outil, faux dans un virage serré (coupe 4,8 m devant : jusqu'à 45° d'écart) : la machine braquait d'abord du
    -- mauvais côté, coupe vers l'extérieur
    local tref = nil
    if mode == "tool" and not rev and not geo.trailed and not geo.cutLeads then -- [FP arracheuse-coupe-dirige] jamais sur les points tracteur
        for i = k, k1 do
            -- (1.2.1.4) vrai point tracteur seulement : tx/tz loin de x/z (coin en éventail, carré d'entrée : tx = x,
            -- c'est la ligne de l'outil, pilotage habituel)
            local w = wps[i]
            if F.isManeuverPoint(w) and w.tx ~= nil and (w.tx - w.x) ^ 2 + (w.tz - w.z) ^ 2 > 0.25 then
                tref = Ref.new({})
                for j = k - 1, k1 do
                    local x, z = F.tractorPoint(wps, j, geo.behind, geo.gx)
                    Ref.add(tref, x, z)
                end
                Ref.finish(tref)
                break
            end
        end
    end
    return { k0 = k, k1 = k1, reverse = rev, mode = mode, cusp = cusp, ref = ref, sAt = sAt, maneuver = name, work = anyWork,
        kind = wps[k].kind, tref = tref }
end

-- abscisse (sur le tronçon) du point du plan i
function F.legS(leg, i)
    if leg.sAt ~= nil and leg.sAt[i] ~= nil then
        return leg.sAt[i]
    end
    return i < (leg.k0 or 0) and 0 or leg.ref.sEnd
end

-- ------------------------------------------------------------------------------------------------------------
-- Pilotage : braquage demandé (part du maxi, + = roues à gauche)
-- ------------------------------------------------------------------------------------------------------------
-- poursuite pure en avant : point de conduite (px, pz) cap (hx, hz) vers (tx, tz)
function F.steerForward(px, pz, hx, hz, tx, tz, wheelBase, maxSteer)
    local vx, vz, ld = F.norm(tx - px, tz - pz)
    if ld < 0.05 then
        return 0
    end
    local a = F.angle(hx, hz, vx, vz)
    local delta = atan(wheelBase * 2 * sin(a) / max(ld, 1))
    if abs(a) > math.pi / 2 then
        delta = a > 0 and maxSteer or -maxSteer
    end
    return F.clamp(delta / maxSteer, -1, 1)
end

-- poursuite pure en arrière (outil porté) : le point de conduite recule vers (tx, tz) ; roues à gauche = l'arrière
-- part à gauche
function F.steerReverse(px, pz, hx, hz, tx, tz, wheelBase, maxSteer)
    local vx, vz, ld = F.norm(tx - px, tz - pz)
    if ld < 0.05 then
        return 0
    end
    local lx, lz = F.left(hx, hz)
    local lat = vx * lx + vz * lz
    local lon = -(vx * hx + vz * hz)
    local a = atan2(lat, lon)
    local delta = atan(wheelBase * 2 * sin(a) / max(ld, 1))
    if abs(a) > math.pi / 2 then
        delta = a > 0 and maxSteer or -maxSteer
    end
    return F.clamp(delta / maxSteer, -1, 1)
end

-- angle d'attelage qui tient l'outil (essieu) sur un cercle de courbure kappa (+ = à gauche dans le sens de marche
-- de l'outil, en recul) : rayon de l'essieu R, de l'attelage sqrt(R² + L²), du tracteur sqrt(R² + L² - h²)
function F.hitchForCurvature(kappa, L, h)
    if abs(kappa) < 1e-4 then
        return 0
    end
    local R = 1 / abs(kappa)
    local r1 = sqrt(max(R * R + L * L - h * h, 0.01))
    local g = atan(L / R) + atan(h / r1)
    -- en recul, outil vers la gauche = attelage cassé vers la droite (angle négatif)
    return kappa > 0 and -g or g
end

-- recul d'un outil traîné : braquage / contre-braquage par l'angle d'attelage gamma (cap tracteur - cap outil).
-- consigne gammaD = angle qui tient la courbe visée (courbure kappa) + correction de l'écart de l'outil (cap vers le
-- point visé (gx, gz), à look m), bornée à HITCH_MAX ; braquage = celui qui tient gamma constant, plus un terme qui
-- ramène gamma vers la consigne (d'abord braquer à l'opposé pour casser l'attelage, puis contre-braquer pour le
-- tenir). Renvoie frac, gamma, gammaD
function F.steerReverseTrailed(ox, oz, ux, uz, hx, hz, gx, gz, L, look, wheelBase, maxSteer, kappa, h)
    local theta = F.heading(hx, hz)
    local phi = F.heading(ux, uz)
    local gamma = F.wrap(theta - phi)
    local psi = F.wrap(phi + math.pi) -- sens de marche de l'outil
    local psiD = F.heading(gx - ox, gz - oz)
    local kpsi = F.K_HEADING / max(look, 1)
    local ff = F.hitchForCurvature(kappa or 0, L, h or 0)
    -- sur une courbe, le point visé est déjà à l'intérieur (corde : kappa x look / 2) : seul l'écart en plus est corrigé
    local chord = math.asin(F.clamp((kappa or 0) * look / 2, -1, 1))
    local fb = math.asin(F.clamp(-kpsi * L * F.wrap(psiD - psi - chord), -1, 1))
    local gammaD = F.clamp(ff + fb, -F.HITCH_MAX, F.HITCH_MAX)
    local kgam = F.K_HITCH / max(L, 0.5)
    -- tenue de l'angle : courbure du tracteur qui garde gamma constant, sin(gamma) / (L + h cos(gamma))
    local hold = sin(gamma) / max(L + (h or 0) * cos(gamma), 0.5)
    local tanD = wheelBase * hold + kgam * wheelBase * (gamma - gammaD)
    local delta = atan(tanD)
    return F.clamp(delta / maxSteer, -1, 1), gamma, gammaD
end

-- (17/11, champ 7) outil traîné en AVANT sur sa ligne (rang, fourrière), sans oscillation : deux boucles.
-- 1) essieu de l'outil A (calculé depuis le point de travail et la fiche : A = travail + cap x (behind - h - L),
--    décalage gx retiré) en poursuite pure vers la ligne, look m devant lui : courbure voulue de l'outil ; la ligne
--    de A est décalée vers l'intérieur des courbes (le point de travail, derrière l'essieu, sort des courbes de
--    c² x courbure / 2) et de la part lente (bias, m, + = gauche) ;
-- 2) angle d'attelage voulu = angle qui tient cette courbure (cercle de l'essieu, attelage h et L), borné à
--    HITCH_FWD_MAX ; braquage = celui qui fait tendre l'angle d'attelage vers lui sur 1 / K_HITCH_FWD m
--    (cinématique du traîné : phi' = (v sin(gamma) - h theta' cos(gamma)) / L).
-- Renvoie frac, gamma, gammaD, sA (abscisse de l'essieu sur la ligne)
function F.steerForwardTrailed(ref, sHint, ox, oz, ux, uz, hx, hz, geo, look, bias)
    local h, L = geo.h or 0, max(geo.L or 0, 0.5)
    local c = (geo.behind or (h + L)) - h - L -- point de travail derrière l'essieu (m)
    local lx0, lz0 = F.left(ux, uz)
    local gx = geo.gx or 0
    local ax, az = ox + ux * c - lx0 * gx, oz + uz * c - lz0 * gx
    local sA = Ref.project(ref, ax, az, sHint, F.WINDOW + abs(c))
    local kappa = F.curvature(ref, sA, max(look, 2))
    local shift = F.clamp(kappa * c * c / 2, -F.FB_MAX, F.FB_MAX) + (bias or 0)
    local sT = sA + look
    local px, pz = Ref.point(ref, sT)
    local tdx, tdz = Ref.tangent(ref, sT, 1.5)
    local tlx, tlz = F.left(tdx, tdz)
    px, pz = px + tlx * (shift - gx), pz + tlz * (shift - gx)
    local vx, vz, ld = F.norm(px - ax, pz - az)
    local alpha = F.angle(ux, uz, vx, vz)
    local kd = 2 * sin(alpha) / max(ld, 1)
    local hmax = geo.hitchFwdMax or F.HITCH_FWD_MAX
    local gammaD = F.clamp(-F.hitchForCurvature(kd, L, h), -hmax, hmax)
    local theta, phi = F.heading(hx, hz), F.heading(ux, uz)
    local gamma = F.wrap(theta - phi)
    local W = geo.wheelBase or 2.8
    local rate = sin(gamma) / L + F.K_HITCH_FWD * (gammaD - gamma)
    local tanD = W * rate / max(1 + h * cos(gamma) / L, 0.2)
    return F.clamp(atan(tanD) / (geo.maxSteer or math.rad(40)), -1, 1), gamma, gammaD, sA
end

-- courbure signée de la ligne (+ = à gauche dans le sens de la ligne) entre s et s + d
function F.curvature(ref, s, d)
    local ax, az = Ref.tangent(ref, s, 1)
    local bx, bz = Ref.tangent(ref, s + d, 1)
    return F.angle(ax, az, bx, bz) / max(d, 0.5)
end

-- ------------------------------------------------------------------------------------------------------------
-- Géométrie de l'attelage d'après la fiche de l'outil (FPToolProfile)
-- ------------------------------------------------------------------------------------------------------------
-- { behind (tracteur -> centre de l'outil, attelage droit), gx (outil sur le côté, + = gauche), trailed, h, L,
--   toolLen, width, lowerTime, isPlough, wheelBase, maxSteer, label, profile }
function F.geometry(profile, wheelBase, maxSteer)
    local p = profile or {}
    local hitch = p.hitch or {}
    local kind = hitch.kind or "porte"
    local h = max(0, tonumber(hitch.h) or 0)
    local L = max(0, tonumber(hitch.L) or 0)
    local trailed = (kind == "traine" or kind == "semiporte" or kind == "semi-porte") and L >= 0.5
    local fm, bm = tonumber(p.frontMarker), tonumber(p.backMarker)
    local behind, toolLen
    if fm ~= nil and bm ~= nil and fm > bm + 0.1 then
        behind, toolLen = -(fm + bm) / 2, fm - bm
    else
        behind, toolLen = trailed and (h + L) or 2, 2
    end
    return { behind = behind, gx = tonumber(p.offsetX) or 0, trailed = trailed, h = h, L = L, toolLen = toolLen, width = p.width,
        lowerTime = tonumber(p.lowerTime) or 1, isPlough = p.isPlough == true, wheelBase = wheelBase or 2.8,
        maxSteer = maxSteer or math.rad(40), label = p.label or p.toolId, profile = profile }
end

-- ------------------------------------------------------------------------------------------------------------
-- Vitesse
-- ------------------------------------------------------------------------------------------------------------
-- vitesse en courbe : rayon lu sur reach m devant l'abscisse s
function F.curveSpeed(ref, s, reach, speed)
    local ax, az = Ref.tangent(ref, s, 1.5)
    local bx, bz = Ref.tangent(ref, s + reach, 1.5)
    local turn = abs(F.angle(ax, az, bx, bz))
    if turn > 0.02 then
        local radius = reach / turn
        if radius < F.CURVE_RADIUS then
            speed = min(speed, max(F.MIN_SPEED, radius * F.CURVE_SPEED))
        end
    end
    return speed
end

-- [FP-DEBUT vitesse-virage-anticipe]
-- Virage devant, vu assez tôt pour freiner : la courbure est lue sur une petite fenêtre (CORNER_WIN m) à chaque pas
-- de CORNER_STEP m jusqu'à CORNER_LOOK m devant ; vitesse permise au virage = rayon local x CURVE_SPEED (au moins
-- CORNER_MIN) ; vitesse permise ici = celle qui laisse freiner à CORNER_DECEL m/s² jusqu'au virage.
-- (curveSpeed lit l'angle sur toute la distance de visée : un coin net de 30° à 25 km/h y passe pour un rayon de
-- 26 m, donc sans ralentir.) Seulement au-dessus de TURN_SPEED : manœuvres et demi-tours non touchés.
F.CORNER_LOOK = 40          -- m lus devant au plus
F.CORNER_STEP = 2           -- m entre deux lectures
F.CORNER_WIN = 6            -- m : fenêtre de lecture de la courbure
F.CORNER_TURN_MIN = 0.06    -- rad : moins = ligne droite
F.CORNER_MIN = 6            -- km/h au plus bas dans un virage net
F.CORNER_DECEL = 1.0        -- m/s² : freinage doux jusqu'au virage
F.CORNER_ON = true          -- false = comme avant

-- renvoie vitesse, distance du virage qui borne (nil si aucun), angle (rad), rayon local (m)
function F.cornerSpeed(ref, s, speed)
    if not F.CORNER_ON or ref == nil or ref.n == nil or ref.n < 2 or speed <= F.TURN_SPEED then
        return speed
    end
    local half = F.CORNER_WIN / 2
    local sMax = ref.s[ref.n]
    local best, bestD, bestTurn, bestR = speed, nil, 0, nil
    local d = 0
    while d <= F.CORNER_LOOK do
        local c = s + d
        if c - half >= sMax then
            break
        end
        local ax, az = Ref.tangent(ref, max(0, c - half), 0.5)
        local bx, bz = Ref.tangent(ref, c + half, 0.5)
        local turn = abs(F.angle(ax, az, bx, bz))
        if turn > F.CORNER_TURN_MIN then
            local radius = F.CORNER_WIN / turn
            local vc = max(F.CORNER_MIN, radius * F.CURVE_SPEED) / 3.6
            local v = sqrt(vc * vc + 2 * F.CORNER_DECEL * d) * 3.6
            if v < best then
                best, bestD, bestTurn, bestR = v, d, turn, radius
            end
        end
        d = d + F.CORNER_STEP
    end
    return best, bestD, bestTurn, bestR
end
-- [FP-FIN vitesse-virage-anticipe]

-- vitesse en approchant d'un arrêt à dist m
function F.stopSpeed(dist, speed)
    return min(speed, max(F.CUSP_MIN, dist * F.CUSP_SLOW))
end

return F
