-- ============================================================================================================
-- FarmPilot : FieldPlanManeuverCheck.lua
-- Manœuvres de bout de rang, partie 3 : le CONTRÔLE. Tout l'attelage simulé (tracteur + outil) doit rester dans
-- le champ, hors des îlots et sur la zone libre ; mesure de la place devant le bout de rang ; surface manquée
-- dans un coin de fourrière.
-- 17/11/2026
--
-- Règles appliquées :
-- - pur calcul, déterministe ;
-- - jamais hors du champ, jamais dans un îlot, jamais sur la culture debout ni sur le champ voisin : la fonction
--   free(x, z) du contexte dit où l'on peut rouler (en récolte : zone déjà récoltée + fourrière faite) ;
-- - exceptions sur la culture : l'OUTIL sur la passe qu'il vient de finir et au début de la passe suivante (il y
--   entre baissé et récolte), ou tout le tracé quand il travaille dans un coin arrondi ; le TRACTEUR seulement
--   sur la bande de la passe qu'il vient de récolter (derrière l'avant de l'outil), ou quand son outil est derrière lui et qu'il roule sur la bande que cet outil récolte ensuite : bande de la
--   passe suivante, ou arc d'un coin au travail ; jamais ailleurs (moissonneuse : coupe devant, jamais exempté) ;
-- - positions imposées par les passes (pose de départ, outil sur les bandes des deux passes, tracteur dans l'axe
--   de la passe suivante) : jamais comptées comme fautes de la manœuvre, mais signalées (rowConflict) ;
-- - bordure (herbe, chemin) : permise seulement si ctx.outside(x, z) le dit ET à moins de ctx.outsideBand (6 m) du
--   contour (au-delà : route, cour...), jamais le champ voisin ni un obstacle ;
-- - l'outil peut déborder d'au plus EDGE_TOL sur le bord du champ (bord herbeux : un outil large qui entre en
--   virage balaie un peu vers l'extérieur) ; le tracteur, lui, reste dedans ;
-- - test « dans le polygone » accéléré par bandes horizontales, mises en cache par polygone (petits PC).
--
-- Branché par : FieldPlanManeuverCatalog.lua (table globale FPManeuverCheck).
-- ============================================================================================================

FPManeuverCheck = {}
local C = FPManeuverCheck

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
C.BAND = 2.0           -- m, hauteur des bandes de l'index de polygone
C.SAMPLE_STEP = 0.5    -- m, pas de la simulation le long du tracé
C.CHECK_EVERY = 2      -- contrôle de l'enveloppe une pose sur CHECK_EVERY (+ la dernière et les rebroussements)
C.CHECK_COARSE = 12    -- essai dont seule la validité compte : une pose sur CHECK_COARSE d'abord (multiple de CHECK_EVERY)
C.EDGE_TOL = 0.5       -- m, débord toléré de l'outil (retrait de son rectangle pour le contrôle)
C.CORRIDOR_TOL = 0.3   -- m, marge des couloirs de passe
C.RAY_MAX = 60         -- m, portée de la mesure de place
C.FREE_STEP = 0.5      -- m, pas de la mesure de place sur la zone libre
C.OUTSIDE_BAND = 6.0   -- m, largeur de bordure permise hors du champ (ctx.outsideBand)
C.MISS_CELL = 0.5      -- m, maille de la mesure de surface manquée
C.AXIS_COS = math.cos(math.rad(10)) -- tracteur « dans l'axe » de la passe suivante
C.OBST_NEAR = 15.0     -- (21/11, 1.1.9.7) m du contour : obstacles fixes cherchés (poteau, arbre, haie) sur le tracé (coins compris)
C.OBST_CELL = 0.5      -- m : case des sondes rangées (point du tracé ramené au centre de sa case)
C.OBST_HALF_VINE = 0.5 -- (03/12) m : vigne, demi-côté de la sonde : demi-case + 0,25 m de marge (vigne 249 : muret vu 3 m
                       -- avant l'endroit où le tracteur passe à la main sans le toucher)
C.OBST_HALF = 1.1      -- m : demi-côté de la boîte de sonde : EDGE_TOL (outil réduit) + demi-case + 0,25 m de marge
C.AHEAD_POSES = 40     -- poses regardées en avant pour la bande que l'outil va récolter

local floor, max, min, abs, sqrt = math.floor, math.max, math.min, math.abs, math.sqrt

-- ------------------------------------------------------------------------------------------------------------
-- Index de polygone par bandes
-- ------------------------------------------------------------------------------------------------------------
local cache = setmetatable({}, { __mode = "k" })

function C.index(poly)
    local idx = cache[poly]
    if idx ~= nil and idx.n == #poly then
        return idx
    end
    local n = #poly
    local x1, z1, x2, z2 = math.huge, math.huge, -math.huge, -math.huge
    for i = 1, n do
        local p = poly[i]
        x1, z1, x2, z2 = min(x1, p.x), min(z1, p.z), max(x2, p.x), max(z2, p.z)
    end
    local nb = max(1, math.ceil((z2 - z1) / C.BAND))
    local bands = {}
    for b = 1, nb do
        bands[b] = {}
    end
    for i = 1, n do
        local a, c = poly[i], poly[i % n + 1]
        -- (18/11) bornées aux bandes existantes : le bord au z le plus grand (z2 tombe juste après la dernière bande)
        -- doit y être, sinon la bordure le long de ce bord était refusée (distIdx ne le voyait pas)
        local b1 = min(nb, floor((min(a.z, c.z) - z1) / C.BAND) + 1)
        local b2 = min(nb, floor((max(a.z, c.z) - z1) / C.BAND) + 1)
        for b = max(1, b1), b2 do
            local t = bands[b]
            t[#t + 1] = { ax = a.x, az = a.z, cx = c.x, cz = c.z }
        end
    end
    idx = { n = n, x1 = x1, z1 = z1, x2 = x2, z2 = z2, nb = nb, bands = bands, poly = poly }
    cache[poly] = idx
    return idx
end

local function insideIdx(idx, x, z)
    if x < idx.x1 or x > idx.x2 or z < idx.z1 or z > idx.z2 then
        return false
    end
    local b = floor((z - idx.z1) / C.BAND) + 1
    if b > idx.nb then
        b = idx.nb
    end
    local inside = false
    for _, e in ipairs(idx.bands[b]) do
        if (e.az > z) ~= (e.cz > z) then
            local xi = e.ax + (z - e.az) * (e.cx - e.ax) / (e.cz - e.az)
            if x < xi then
                inside = not inside
            end
        end
    end
    return inside
end

function C.inside(poly, x, z)
    return insideIdx(C.index(poly), x, z)
end

-- dans le champ et hors des îlots
function C.ground(ctx, x, z)
    if not C.inside(ctx.field, x, z) then
        return false, "hors du champ"
    end
    local isl = ctx.islands
    if isl ~= nil then
        for i = 1, #isl do
            if C.inside(isl[i], x, z) then
                return false, "dans un ilot"
            end
        end
    end
    return true, nil
end

-- distance de (x, z) au contour indexé, si elle est inférieure à maxd (sinon math.huge) : bandes voisines seulement
function C.distIdx(idx, x, z, maxd)
    local b1 = floor((z - maxd - idx.z1) / C.BAND) + 1
    local b2 = floor((z + maxd - idx.z1) / C.BAND) + 1
    if b2 < 1 or b1 > idx.nb or x < idx.x1 - maxd or x > idx.x2 + maxd then
        return math.huge
    end
    local best = maxd * maxd
    local found = false
    for b = max(1, b1), min(idx.nb, b2) do
        for _, e in ipairs(idx.bands[b]) do
            local ex, ez = e.cx - e.ax, e.cz - e.az
            local l2 = ex * ex + ez * ez
            local t = 0
            if l2 > 1e-12 then
                t = max(0, min(1, ((x - e.ax) * ex + (z - e.az) * ez) / l2))
            end
            local dx, dz = e.ax + t * ex - x, e.az + t * ez - z
            local d2 = dx * dx + dz * dz
            if d2 <= best then
                best = d2
                found = true
            end
        end
    end
    return found and sqrt(best) or math.huge
end

-- hors du polygone du champ : permis seulement si ctx.outside le dit ET à moins de ctx.outsideBand du contour
function C.outsideOk(ctx, x, z, fieldIdx)
    if ctx.outside == nil then
        return false
    end
    local fi = fieldIdx or C.index(ctx.field)
    -- [FP arracheuse-coin-debord] coin d'arracheuse : débord du 1er tour (ctx.edgeTol), déjà roulé par le tour lui-même
    if ctx.edgeTol ~= nil and C.distIdx(fi, x, z, ctx.edgeTol) <= ctx.edgeTol then
        return true
    end
    local band = ctx.outsideBand or C.OUTSIDE_BAND
    if C.distIdx(fi, x, z, band) > band then
        return false
    end
    return ctx.outside(x, z) == true
end

-- on peut rouler en (x, z) : champ hors îlots, ou bordure permise (ctx.outside), et zone libre si donnée
function C.passable(ctx, x, z)
    local inField = C.inside(ctx.field, x, z)
    if not inField and not C.outsideOk(ctx, x, z) then
        return false
    end
    if ctx.islands ~= nil then
        for i = 1, #ctx.islands do
            if C.inside(ctx.islands[i], x, z) then
                return false
            end
        end
    end
    if inField and ctx.free ~= nil and not ctx.free(x, z) then
        return false
    end
    return true
end

-- distance du point (x, z) au premier bord (champ ou îlot) dans la direction (dx, dz) unitaire
function C.ray(ctx, x, z, dx, dz, maxd)
    local best = maxd or C.RAY_MAX
    if ctx.outside ~= nil then
        -- bordure permise : on avance pas à pas tant que l'on peut rouler
        local s = C.FREE_STEP
        while s < best do
            if not C.passable(ctx, x + s * dx, z + s * dz) then
                return max(0, s - C.FREE_STEP)
            end
            s = s + C.FREE_STEP
        end
        return best
    end
    local function scan(poly)
        local n = #poly
        for i = 1, n do
            local a, b = poly[i], poly[i % n + 1]
            local ex, ez = b.x - a.x, b.z - a.z
            local den = dx * ez - dz * ex
            if abs(den) > 1e-12 then
                local qx, qz = a.x - x, a.z - z
                local t = (qx * ez - qz * ex) / den
                local u = (qx * dz - qz * dx) / den
                if t >= 0 and t < best and u >= 0 and u <= 1 then
                    best = t
                end
            end
        end
    end
    scan(ctx.field)
    if ctx.islands ~= nil then
        for _, isl in ipairs(ctx.islands) do
            scan(isl)
        end
    end
    if ctx.free ~= nil then
        local s = C.FREE_STEP
        while s < best do
            if not ctx.free(x + s * dx, z + s * dz) then
                best = max(0, s - C.FREE_STEP)
                break
            end
            s = s + C.FREE_STEP
        end
    end
    return best
end

-- point (x, z) sur la bande de demi-largeur hw balayée par l'outil au travail autour de la pose i (avant ou après :
-- coupe devant ou outil derrière)
function C.onToolPath(poses, i, x, z, hw)
    local h2 = hw * hw
    for k = math.max(1, i - C.AHEAD_POSES), math.min(#poses, i + C.AHEAD_POSES) do
        local p = poses[k]
        local dx, dz = x - p.tx, z - p.tz
        if dx * dx + dz * dz <= h2 then
            return true
        end
    end
    return false
end

-- (18/11) ensileuse (zone.workFwd) : point (x, z) déjà récolté par le bec, baissé en marche avant, aux poses
-- précédant i de cette manœuvre (voir FieldPlanChopperCorner.lua)
function C.onForwardPathBefore(poses, i, x, z, hw)
    local h2 = hw * hw
    for k = i - 1, 2, -1 do
        local p = poses[k]
        if not p.reverse then
            local dx, dz = x - p.tx, z - p.tz
            if dx * dx + dz * dz <= h2 then
                return true
            end
        end
    end
    return false
end

-- (18/11) ensileuse : centres du bec sur les morceaux en marche avant (surface récoltée dans le coin)
function C.forwardToolPath(poses)
    local out = {}
    for i = 2, #poses do
        if not poses[i].reverse then
            if #out == 0 then
                out[1] = { x = poses[i - 1].tx, z = poses[i - 1].tz }
            end
            out[#out + 1] = { x = poses[i].tx, z = poses[i].tz }
        end
    end
    return #out >= 2 and out or nil
end

-- (18/11) ensileuse : points rendus d'une manœuvre « bec baissé en marche avant » : baisse à chaque
-- rebroussement vers l'avant, levée à chaque rebroussement vers l'arrière (le bec est levé au premier point) ;
-- reverse d'un point = sens du morceau qui y mène. Renvoie le nombre de baisses posées.
function C.markForwardLower(wps)
    local n = 0
    for j = 2, #wps - 1 do
        local into, out = wps[j].reverse == true, wps[j + 1].reverse == true
        if into and not out then
            wps[j].lower = true
            n = n + 1
        elseif not into and out and j > 1 and n > 0 then
            wps[j].raise = true
        end
    end
    return n
end

-- point (x, z) récolté par la coupe (devant) entrée dans la passe suivante aux poses précédant i
function C.onEntrySwath(poses, i, tz, x, z, hw, reach)
    local h2 = hw * hw
    for k = i - 1, math.max(1, i - C.AHEAD_POSES), -1 do
        local p = poses[k]
        local rx, rz = p.tx - tz.x, p.tz - tz.z
        if abs(-rx * tz.dz + rz * tz.dx) <= hw and rx * tz.dx + rz * tz.dz >= -reach then
            local dx, dz = x - p.tx, z - p.tz
            if dx * dx + dz * dz <= h2 then
                return true
            end
        end
    end
    return false
end

-- point sur la bande de la passe finie, pas plus loin que l'avant de l'outil en fin de passe
function C.inFromPass(fz, x, z, hw, reach)
    local rx, rz = x - fz.x, z - fz.z
    return abs(-rx * fz.dz + rz * fz.dx) <= hw and rx * fz.dx + rz * fz.dz <= reach
end

-- point imposé par les passes : pose de départ (fin de passe, le tracteur y est déjà), outil sur la bande de la
-- passe finie ou de la passe suivante, tracteur dans l'axe de la passe suivante sur sa bande (il y roulera de
-- toute façon en la travaillant ; pas plus loin qu'au début de celle-ci) ou dans l'axe de la passe finie, pas plus
-- loin qu'en fin de passe
function C.imposedByPass(zone, pose, i, x, z, tool, hw, reach)
    if i == 1 then
        return true
    end
    local tz = zone.to
    local rx, rz = x - tz.x, z - tz.z
    -- au plus aussi loin dans la passe suivante que le tracteur au début de celle-ci : au-delà, la passe ne l'impose
    -- pas (passe courte, alignement trop long qui ressort par l'autre bout)
    local along = rx * tz.dx + rz * tz.dz
    local inTo = abs(-rx * tz.dz + rz * tz.dx) <= hw and along >= -reach and along <= zone.tractorReach
    if tool then
        if inTo then
            return true
        end
        local fz = zone.from
        rx, rz = x - fz.x, z - fz.z
        return abs(-rx * fz.dz + rz * fz.dx) <= hw and rx * fz.dx + rz * fz.dz <= reach
    end
    local c, sn = math.cos(pose.h), math.sin(pose.h)
    if inTo and c * tz.dx + sn * tz.dz > C.AXIS_COS then
        return true
    end
    -- tracteur qui ressort de la passe finie en reculant dans son axe : il y était en la travaillant
    local fz = zone.from
    rx, rz = x - fz.x, z - fz.z
    return c * fz.dx + sn * fz.dz > C.AXIS_COS and abs(-rx * fz.dz + rz * fz.dx) <= hw
        and rx * fz.dx + rz * fz.dz <= zone.tractorReach
end

-- (03/12, vigne 249 : trois demi-tours faits à la main) prétailleuse portée à l'avant, passe suivante commencée
-- essieu au premier pied (ctx.sideEntry, O.sideEntryAdvance) : avant le début de la passe, sur ctx.sideEntry m,
-- - l'outil porté (bras au-dessus du rang, brosses contrôlées à part) entre en finissant le virage : permis à moins
--   de |sideX| + sideW / 2 de la ligne (le couloir) ;
-- - le tracteur, une fois dans l'axe du rang à 10° près (droit dès que les roues arrière entrent), dans le couloir :
--   sa largeur comptée en vigne (place du couloir, 2,4 m pour 3 m) est plus large qu'un tracteur vigneron.
-- Pas de rowConflict : rien à raccourcir.
function C.sideEntryLane(ctx, zone, m, pose, x, z, tool, reach)
    local adv = ctx.sideEntry
    if adv == nil or m.sideX == nil then
        return false
    end
    local tz = zone.to
    local rx, rz = x - tz.x, z - tz.z
    local along = rx * tz.dx + rz * tz.dz
    if along < -(reach + adv) or along > zone.tractorReach then
        return false
    end
    local lat = abs(-rx * tz.dz + rz * tz.dx)
    if lat > abs(m.sideX) + m.sideW / 2 then
        return false
    end
    if tool then
        return true
    end
    local c, sn = math.cos(pose.h), math.sin(pose.h)
    return c * tz.dx + sn * tz.dz > C.AXIS_COS
end

-- (02/12 soir) outil de côté (prétailleuse, m.sideX) : point sur le chemin de l'outil de la passe suivante (entrée)
-- ou de la passe finie (sortie), à m.sideX de la ligne
function C.sideOnPass(zone, m, i, x, z, reach, toExtra)
    if i == 1 then
        return true
    end
    local tol = m.sideW / 2 + C.CORRIDOR_TOL
    local tz = zone.to
    local rx, rz = x - tz.x, z - tz.z
    -- (03/12) toExtra : passe suivante commencée plus loin dans le rang (prétailleuse, O.sideEntryAdvance) : les brosses
    -- y sont déjà sur leur rang avant le début de la passe
    if abs(-rx * tz.dz + rz * tz.dx - m.sideX) <= tol and rx * tz.dx + rz * tz.dz >= -(reach + (toExtra or 0)) then
        return true
    end
    local fz = zone.from
    rx, rz = x - fz.x, z - fz.z
    return abs(-rx * fz.dz + rz * fz.dx - m.sideX) <= tol and rx * fz.dx + rz * fz.dz <= reach
end

-- ------------------------------------------------------------------------------------------------------------
-- Contrôle du balayage d'un tracé
-- ------------------------------------------------------------------------------------------------------------
-- frame = { sx, sz, ux, uz } : repère de mesure de l'avancée (point de départ et direction du rang)
-- zone = { from = { x, z, dx, dz, u }, to = { x, z, dx, dz, u }, halfW, toolLen, working }
-- renvoie bad (nombre de poses fautives : on passe à la pose suivante dès le premier point fautif), raison du
-- premier, avancée max (m, le long de frame)
-- every : une pose sur every, arrêt à la première faute (essai dont seule la validité compte) ; nil : tout le tracé
C.LANE_BACK_SIN = math.sin(math.rad(3)) -- recul droit dans l'axe du couloir (outil traîné en vigne) : écart de cap toléré

-- [FP-DEBUT arracheuse-demi-tours] arracheuse (arracheur devant) qui entre en avant dans le rang en finissant son
-- virage, arracheur baissé : débord toléré de ses roues sur le rang voisin (m), comme conduit à la main
C.ROOT_ENTRY_SPILL = 1.0
-- [FP-FIN arracheuse-demi-tours]
function C.sweep(ctx, m, poses, zone, frame, every)
    local bad, reason, maxU, rowConflict = 0, nil, -math.huge, nil
    local xs, zs, isTool = {}, {}, {}
    local hw = zone.halfW + C.CORRIDOR_TOL
    local fz, tz = zone.from, zone.to
    local reachFrom = zone.toolLen / 2 + C.CORRIDOR_TOL
    local free = ctx.free
    local outside = ctx.outside
    local fieldIdx = C.index(ctx.field)
    local isl = {}
    for i, poly in ipairs(ctx.islands or {}) do
        isl[i] = C.index(poly)
    end
    local nIsl = #isl
    local np = #poses
    -- (04/12, vigne 249, Rex + WinAir traîné face au muret) outil traîné : le recul droit dans l'axe du couloir qu'il
    -- vient de faire, avant tout le reste de la manœuvre, est permis (il recule dans la vigne pour prendre de l'angle)
    local backLane = m.trailed and ctx.vineRows ~= nil and frame ~= nil
    -- (05/12, vérification 1.6.4.6 : rayon de vigne au braquage du tracteur, l'outil traîné coupe le bout du rang
    -- voisin et seul le demi-tour en étoile testait les rangs) vigne : toute pose après la première dont le centre du
    -- tracteur ou de l'outil est sur un rang est refusée (centres seulement : bras aériens au-dessus des rangs permis) ;
    -- outil traîné seulement (prétailleuse, vendangeuse : sur le rang ou le long du rang, c'est leur travail)
    local rowsT = m.trailed and type(ctx.vineRows) == "function" and ctx.vineRows or nil
    local fwdSeen = false
    local step = every or C.CHECK_EVERY
    for i = 1, np do
        if every ~= nil and bad > 0 then
            break
        end
        local pose = poses[i]
        if not pose.reverse then
            fwdSeen = true
        end
        local laneBack = backLane and pose.reverse and not fwdSeen and pose.h ~= nil
            and math.abs(math.sin(pose.h) * frame.ux - math.cos(pose.h) * frame.uz) < C.LANE_BACK_SIN
            and math.cos(pose.h) * frame.ux + math.sin(pose.h) * frame.uz > 0
        if (i - 1) % step == 0 or i == np or (i < np and poses[i + 1].reverse ~= pose.reverse) then
            local n = C.K.samples(m, pose, C.EDGE_TOL, xs, zs, isTool)
            local poseBad = false
            if rowsT ~= nil and i > 1 and (rowsT(pose.x, pose.z) or (pose.tx ~= nil and rowsT(pose.tx, pose.tz))) then
                poseBad = true
                bad = bad + 1
                if reason == nil then
                    reason = "sur un rang de vigne"
                end
            end
            for j = 1, n do
                local x, z = xs[j], zs[j]
                if frame ~= nil then
                    local u = (x - frame.sx) * frame.ux + (z - frame.sz) * frame.uz
                    if u > maxU then
                        maxU = u
                    end
                end
                if not poseBad then
                    local why = nil
                    local inField = insideIdx(fieldIdx, x, z)
                    if not inField then
                        -- hors du polygone : bordure permise si ctx.outside le dit (herbe, chemin), sinon refus
                        if outside == nil then
                            why = "hors du champ"
                        elseif not C.outsideOk(ctx, x, z, fieldIdx) then
                            why = "hors de la bordure permise"
                        end
                        -- [FP outil-place-capteur] outil levé (ou coupe) : pas de limite fixe, la place est lue sur le
                        -- terrain (6 m au plus) ; un objet fixe le refuse juste après. Le tracteur reste dans le champ
                        if why ~= nil and isTool[j] == true and ctx.toolRoom ~= nil and ctx.obstacleAt ~= nil and (not zone.working or ctx.harvest)
                            and C.distIdx(fieldIdx, x, z, C.OUTSIDE_BAND) <= C.OUTSIDE_BAND and ctx.toolRoom(x, z) then
                            why = nil
                        end
                    end
                    if why == nil then
                        for k = 1, nIsl do
                            if insideIdx(isl[k], x, z) then
                                why = "dans un ilot"
                                break
                            end
                        end
                    end
                    if why ~= nil and isTool[j] == "side" and C.sideOnPass(zone, m, i, x, z, reachFrom, ctx.sideEntry) then
                        -- outil de côté sur son rang, à la fin de la passe ou à l'entrée de la suivante : c'est son
                        -- travail, pas une raison de raccourcir la passe (vigne 249 : passes arrêtées avant le bout du rang)
                        why = nil
                        inField = false
                    elseif why ~= nil and isTool[j] ~= "side" and C.sideEntryLane(ctx, zone, m, pose, x, z, isTool[j], reachFrom) then
                        -- (03/12) prétailleuse : entrée dans le rang en finissant le virage (comme à la main, vigne 249)
                        why = nil
                        inField = false
                    elseif why ~= nil and isTool[j] ~= "side" and C.imposedByPass(zone, pose, i, x, z, isTool[j], hw, reachFrom) then
                        -- position imposée par les passes elles-mêmes (fin de la passe, entrée dans la suivante) :
                        -- pas une faute de la manœuvre, signalée à part pour raccourcir la passe
                        rowConflict = rowConflict or why
                        why = nil
                        inField = false
                    end
                    if why == nil and pose.reverse and not laneBack and ctx.vineRows ~= nil and FPPlanVines ~= nil and FPPlanVines.inCouloir ~= nil
                        and FPPlanVines.inCouloir(ctx.vineRows, x, z) then
                        why = "recul dans un couloir de vigne" -- jamais de marche arrière entre les rangs (tracteur ou outil)
                    end
                    -- (05/12, vigne 249 : demi-tours refusés sur le muret dès la pose de départ, tracteur à l'arrêt au bout de la
                    -- passe, là où il était déjà en finissant le rang) vigne : la pose de départ est imposée par la passe
                    if why == nil and ctx.obstacleAt ~= nil and not (i == 1 and ctx.vineRows ~= nil) then
                        local what = C.obstacle(ctx, fieldIdx, x, z)
                        if what ~= nil then
                            why = "obstacle (" .. what .. ")"
                        end
                    end
                    if why == nil and inField and free ~= nil and not free(x, z) then
                        local exempt = false
                        local rx, rz = x - tz.x, z - tz.z
                        local inTo = abs(-rx * tz.dz + rz * tz.dx) <= hw and rx * tz.dx + rz * tz.dz >= -reachFrom
                        -- [FP arracheuse-coin-recul] arracheuse : roues plus larges que la coupe, comptées à leur largeur
                        local hwRoot = (ctx.rootCorner and m.a < 0) and max(zone.halfW, (m.tw or 0) / 2 + C.CORRIDOR_TOL) or zone.halfW
                        if zone.workFwd and C.onForwardPathBefore(poses, i, x, z, hwRoot) then
                            -- (18/11) ensileuse : déjà récolté par son bec dans cette manœuvre
                            exempt = true
                        elseif isTool[j] == "side" then
                            exempt = C.sideOnPass(zone, m, i, x, z, reachFrom, ctx.sideEntry)
                        elseif isTool[j] then
                            if ctx.rootCorner and m.a < 0 then
                                -- [FP arracheuse-coin-outil-leve] coin d'arracheuse : l'arracheur devant passe levé au-dessus
                                -- de la culture (aucun effet en jeu), ou baissé il la récolte ; seules les roues comptent
                                exempt = true
                            elseif zone.working or (zone.workFwd and not pose.reverse) then
                                -- (18/11) ensileuse : bec baissé en marche avant, il récolte ce qu'il balaie
                                exempt = true
                            elseif inTo then
                                -- outil baissé qui entre dans la passe suivante : il récolte
                                exempt = true
                            else
                                rx, rz = x - fz.x, z - fz.z
                                if abs(-rx * fz.dz + rz * fz.dx) <= hw and rx * fz.dx + rz * fz.dz <= reachFrom then
                                    exempt = true
                                end
                            end
                        -- [FP-DEBUT arracheuse-demi-tours] arracheuse : roues plus larges que le rang fini
                        elseif C.inFromPass(fz, x, z, ((ctx.rootTurn or ctx.rootCorner) and m.a < 0) and max(hw, (m.tw or 0) / 2 + C.CORRIDOR_TOL) or hw, reachFrom) then
                        -- [FP-FIN arracheuse-demi-tours]
                            -- bande de la passe qui vient d'être récoltée, derrière la coupe
                            exempt = true
                        -- [FP-DEBUT arracheuse-demi-tours] arracheuse : la machine entre en avant dans le rang derrière
                        -- son arracheur baissé, roues plus larges que le rang
                        -- [FP arracheuse-coin-recul] coin d'arracheuse : aussi en recul (roues sur le début de la passe suivante)
                        elseif (ctx.rootTurn and not pose.reverse or ctx.rootCorner) and m.a < 0 and not isTool[j]
                            and abs(-rx * tz.dz + rz * tz.dx) <= max(hw, (m.tw or 0) / 2 + C.CORRIDOR_TOL) + C.ROOT_ENTRY_SPILL
                            and rx * tz.dx + rz * tz.dz >= -reachFrom then
                            exempt = true
                        -- [FP-FIN arracheuse-demi-tours]
                        elseif inTo and m.a > 0 then
                            -- tracteur devant un outil arrière, sur la bande de la passe que l'outil va récolter
                            -- (inévitable pour entrer dans la passe : faucheuse, andaineur...)
                            exempt = true
                        elseif m.a < 0 and C.onEntrySwath(poses, i, tz, x, z, zone.halfW, reachFrom) then
                            -- coupe devant déjà entrée (baissée) dans la passe suivante : la machine suit sa coupe
                            exempt = true
                        elseif zone.working and C.onToolPath(poses, i, x, z, hwRoot) then
                            -- coin au travail : le tracteur roule sur la bande que l'outil récolte (ou vient de récolter)
                            exempt = true
                        end
                        -- [FP-DEBUT arracheuse-demi-tour-main] arracheuse, demi-tour au bout de la ligne : permis sur la
                        -- culture des rangs suivants, comme à la main
                        -- [FP arracheuse-coin-debord] coin de fourrière d'arracheuse sans aucun chemin propre : roues
                        -- permises sur la culture des tours suivants, en dernier recours seulement (ctx.cropLast)
                        if not exempt and (ctx.rootTurn and ctx.liveTurn or ctx.rootCorner and ctx.cropLast) and m.a < 0 then
                            exempt = true
                        end
                        -- [FP-FIN arracheuse-demi-tour-main]
                        if not exempt then
                            why = "sur la culture debout"
                        end
                    end
                    if why ~= nil then
                        poseBad = true
                        bad = bad + 1
                        if reason == nil then
                            reason = why
                        end
                    end
                end
            end
        end
    end
    return bad, reason, maxU, rowConflict
end

-- ------------------------------------------------------------------------------------------------------------
-- (21/11, 1.1.9.7) Obstacle fixe près du bord (Lexion champ 56 : coupe bloquée contre un poteau au bord, dans un
-- coin-trois-points ; le 1er tour s'écarte déjà des obstacles, FieldPlanTreeShift.lua, mais pas les manœuvres).
-- Seulement à moins de OBST_NEAR m du contour ; sondes rangées par case de OBST_CELL m (ctx.obstacleCache, une par plan).
-- Rend le nom de l'obstacle ou nil.
-- ------------------------------------------------------------------------------------------------------------
function C.obstacle(ctx, fieldIdx, x, z)
    local probe = ctx.obstacleAt
    if probe == nil then
        return nil
    end
    if C.distIdx(fieldIdx, x, z, C.OBST_NEAR) > C.OBST_NEAR then
        return nil
    end
    local cell = C.OBST_CELL
    local gx, gz = floor(x / cell), floor(z / cell)
    local key = gx * 1000000 + gz
    local cache = ctx.obstacleCache
    if cache ~= nil then
        local v = cache[key]
        if v ~= nil then
            return v ~= false and v or nil
        end
    end
    local ok, name = pcall(probe, (gx + 0.5) * cell, (gz + 0.5) * cell, ctx.obstHalf or C.OBST_HALF)
    local found = ok and name ~= nil and tostring(name) or nil
    if cache ~= nil then
        cache[key] = found or false
    end
    return found
end

-- ------------------------------------------------------------------------------------------------------------
-- Surface manquée dans un coin
-- ------------------------------------------------------------------------------------------------------------
-- c = { X (coin des lignes), d0, d1, w, toolLen, raise (centre de l'outil quand il lève sur la passe 1),
--       lower (centre quand il baisse sur la passe 2), arcTool = points du centre de l'outil au travail ou nil }
-- Zone mesurée : les deux bandes de passe (largeur w) autour du coin, dans le champ. Couvert : la bande 1 jusqu'à
-- l'avant de l'outil levé, la bande 2 depuis l'arrière de l'outil baissé, et le balayage de l'outil au travail.
function C.missedCorner(ctx, c)
    local hw = c.w / 2
    local H = c.w + c.toolLen + 4
    local cell = C.MISS_CELL
    local d0, d1, X = c.d0, c.d1, c.X
    local r0 = (c.raise.x - X.x) * d0.x + (c.raise.z - X.z) * d0.z + c.toolLen / 2
    local r1 = (c.lower.x - X.x) * d1.x + (c.lower.z - X.z) * d1.z - c.toolLen / 2
    local arc = c.arcTool
    local last = 1
    local arcStep = 0.1
    if arc ~= nil then
        for k = 1, #arc - 1 do
            local ex, ez = arc[k + 1].x - arc[k].x, arc[k + 1].z - arc[k].z
            arcStep = max(arcStep, sqrt(ex * ex + ez * ez))
        end
    end
    local function segCovers(k, x, z)
        local a, b = arc[k], arc[k + 1]
        local ex, ez = b.x - a.x, b.z - a.z
        local l2 = ex * ex + ez * ez
        local t = 0
        if l2 > 1e-9 then
            t = max(0, min(1, ((x - a.x) * ex + (z - a.z) * ez) / l2))
        end
        local qx, qz = a.x + t * ex - x, a.z + t * ez - z
        return qx * qx + qz * qz <= hw * hw
    end
    -- les mailles sont parcourues dans l'ordre : on cherche d'abord près du dernier morceau qui couvrait
    local function arcCovers(x, z)
        if arc == nil or #arc < 2 then
            return false
        end
        local na = #arc - 1
        for k = max(1, last - 4), min(na, last + 4) do
            if segCovers(k, x, z) then
                last = k
                return true
            end
        end
        -- parcours complet avec sauts : la distance au tracé ne peut baisser que d'un pas par point
        local k = 1
        while k <= na do
            if segCovers(k, x, z) then
                last = k
                return true
            end
            local qx, qz = arc[k].x - x, arc[k].z - z
            local d = sqrt(qx * qx + qz * qz)
            k = k + max(1, floor((d - hw) / arcStep) - 1)
        end
        return false
    end
    local nv = math.max(1, math.floor(c.w / cell + 0.5))
    local missed = 0
    -- bande 1 au-delà de la levée de l'outil (en deçà, couvert par la passe 1)
    local u = max(r0, -H) + cell / 2
    while u < H do
        for k = 0, nv - 1 do
            local v = -hw + (k + 0.5) * c.w / nv
            local x, z = X.x + u * d0.x - v * d0.z, X.z + u * d0.z + v * d0.x
            if C.ground(ctx, x, z) then
                local rx, rz = x - X.x, z - X.z
                local u1, v1 = rx * d1.x + rz * d1.z, -rx * d1.z + rz * d1.x
                if not (abs(v1) <= hw and u1 >= r1) and not arcCovers(x, z) then
                    missed = missed + 1
                end
            end
        end
        u = u + cell
    end
    -- bande 2 avant la baisse de l'outil, hors bande 1 (déjà comptée ou couverte)
    u = -H + cell / 2
    while u < min(r1, H) do
        for k = 0, nv - 1 do
            local v = -hw + (k + 0.5) * c.w / nv
            local x, z = X.x + u * d1.x - v * d1.z, X.z + u * d1.z + v * d1.x
            local rx, rz = x - X.x, z - X.z
            local v0 = -rx * d0.z + rz * d0.x
            if abs(v0) > hw and C.ground(ctx, x, z) and not arcCovers(x, z) then
                missed = missed + 1
            end
        end
        u = u + cell
    end
    return missed * cell * (c.w / nv)
end

C.K = FPManeuverKinematics

return C
