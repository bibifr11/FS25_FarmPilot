-- ============================================================================================================
-- FarmPilot : FieldWorkTaskFieldAvoid.lua
-- Récolte à trémie (moissonneuse ; jamais l'ensileuse) : ÉCART AU CHAMP. Un obstacle fixe vu devant (branches qui
-- dépassent du bord, poteau...) sur une passe, coupe au travail : la machine se décale vers l'intérieur du champ,
-- passe l'obstacle en récoltant, puis revient sur sa ligne. Table globale FieldWorkTaskFieldAvoid.
-- 21/11/2026, 1.1.9.5 (Lexion champ 56 : arrêt « obstacle » sous les arbres du bord, sur le tour de fourrière,
-- puis « Obstacle au demi-tour » et blocage)
--
-- Règles appliquées (21/11) :
-- - moissonneuse seulement (task.harvest), outil porté devant (pas de récolteuse traînée) ;
-- - seulement sur une passe du plan (tronçon outil, en avant, coupe baissée, état « rang ») ; jamais pour un
--   véhicule vu par le capteur (benne, tracteur : comportement habituel, il attend qu'il parte) ;
-- - décalage de 1 à 2,5 m (DV) vers l'intérieur du champ, du côté de la culture ou du déjà coupé, jamais vers
--   l'extérieur ; le plus petit décalage dont la bande de coupe reste sur le champ (ou sa bordure) sans obstacle
--   fixe connu ; un décalage qui ne suffit pas (capteur toujours en alerte HOLD_MAX ms) : décalage suivant, puis
--   comportement habituel ;
-- - pas la place pour le glissement en S avant l'obstacle : coupe levée, recul sur sa trace (sur le récolté, sans
--   culture) de BACK_MAX m au plus, coupe baissée, puis S ; jamais de recul coupe baissée ;
-- - coupe baissée pendant tout le décalage (la culture balayée est récoltée), retour en S doux sur la ligne après
--   l'obstacle (machine entière passée), puis le plan reprend sur la même passe ; la bande au pied de l'obstacle
--   reste debout (comme l'écart des arbres du plan, FieldPlanTreeShift.lua) ;
-- - pas la place (hors du champ, obstacle fixe, fin de passe trop proche, côté intérieur inconnu) : comportement
--   habituel (FieldWorkTaskObstacle.lua), une ligne au journal ;
-- - pendant l'écart : état « manoeuvre » (les bennes attendent), texte du HUD « Écart d'un obstacle » ;
-- - arracheuse à coupe loin devant (24/12) : chaque partie de la machine (coupe, ventre, arrière, bras replié) est
--   comparée aux objets fixes à sa vraie largeur dépliée, voir « Ecart-par-partie » ;
-- - traces privées « [FP-Plan] ».
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask:onObstacle, :update et
-- :getInfoText. Chargé par register.lua après FieldWorkTaskStartClear.lua.
-- ============================================================================================================

FieldWorkTaskFieldAvoid = {}
local FA = FieldWorkTaskFieldAvoid

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FA.DV = { 1.0, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0 } -- m de décalage essayés, dans l'ordre
FA.AHEAD = 20            -- m après l'obstacle : un autre obstacle du bord vu là, la machine reste décalée jusqu'après lui (28/11 : 40 -> 20, au-delà retour puis nouvel écart)
FA.PROBE_HIGH = 4.5      -- m : haut de la sonde des obstacles suivants si la hauteur de l'attelage est inconnue
FA.HIGH_MARGIN = 0.3     -- m au-dessus de l'attelage (27/11 : hauteur lue sur la machine et ses outils)
FA.PROBE_HALF = 0.45     -- m : demi-côté de la sonde
FA.INTERIOR = 20         -- m : sonde de l'intérieur du champ pour choisir le côté
FA.PASS_EXTRA = 3        -- m après l'obstacle avant de revenir (28/11 : 12 -> 3, écart juste le temps du passage : coupe passée, le corps est loin du bord)
FA.HEADER_MARGIN = 1.0   -- m : coupe déjà décalée à ça avant l'obstacle
FA.EDGE_MARGIN = 0.5     -- m sondés en plus au bord extérieur de la coupe
FA.BACK_MAX = 25         -- m de recul au plus pour prendre le S
FA.TAIL = 3              -- m droits sur la ligne après le retour
FA.HOLD_MAX = 4000       -- ms bloqué par le capteur pendant l'écart : décalage pas suffisant
FA.BODY_HALF = 1.8       -- m : demi-largeur de la machine (recul sur sa trace)
FA.DV_MAX = 6.0          -- m : décalage au plus pour un obstacle vu par le bras de vidange
-- [FP-DEBUT Ecart-mesure-continue] (18/12, Varitron 470 champ 56 : écart de 4 m sur une seule mesure du bras, puis
-- retour sur la ligne sans regarder la suite, fin dans les arbres suivants)
FA.MEASURE_MS = 250      -- ms entre deux lectures du capteur de distance de côté pendant l'écart
FA.CONFIRM_MS = 1500     -- ms : 2e mesure du bras de vidange attendue dans ce délai avant de lancer l'écart
FA.CONFIRM_DIFF = 1.0    -- m : écart entre les deux mesures au plus (sinon on attend une 3e)
FA.WIDEN_MIN = 0.1       -- m de marge manquante sur la ligne décalée avant d'élargir l'écart
FA.RETURN_LOOK = 8       -- m avant le début du retour : le retour est vérifié à partir d'ici
FA.RETURN_EXTRA = 0      -- m mesurés libres après la fin du retour (retour = S + 3 m droits) (plus loin : le capteur devant le bras relance un écart)
FA.EXTEND_MAX = 12       -- prolongations au plus par écart
FA.CLEAR = 0.3           -- m entre le bout du bras et l'obstacle (19/12 : 30 cm suffisent ; capteur : AHEAD_CLEAR 1,0)
-- [FP-DEBUT Ecart-voie-voisine] (20/12, 1.7.4.7 Varitron 470 champ 56, point 643 : écart de 3,2 m, retour lancé, arbre
-- suivant vu sur la ligne « à -1,0 m du bout du bras », écart refait, contacts du bras, zigzag ; S au rayon de braquage
-- tout juste, coupe 9 m devant les roues)
FA.LANE_SNAP = 0.5       -- écart du bras plus grand que ça x la largeur de travail : la machine passe sur la voie voisine (multiple de la largeur)
FA.S_RADIUS_K = 1.5      -- S de l'écart et du retour : au moins ce rayon x le rayon de braquage
FA.MACHINE_LEN = 10      -- m : longueur de la machine si le jeu ne la donne pas (retour : longueur regardée en plus)
-- [FP-FIN Ecart-voie-voisine]
-- [FP-FIN Ecart-mesure-continue]

local abs, max, min, ceil, sqrt = math.abs, math.max, math.min, math.ceil, math.sqrt

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function F()
    return FieldWorkTaskFollow
end

local function PK()
    return FieldWorkTaskPocket
end

local function PS()
    return FieldWorkTaskPocketSense
end

-- [FP Ecart-voie-voisine] arracheuse seulement (modèle à part) ; les autres machines : comme avant
local function isRoot(task)
    if task.faIsRoot == nil then
        local ok, r = pcall(function()
            return ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil and ADFieldWorkMode.isRootHarvester(task.vehicle, false) == true
        end)
        task.faIsRoot = ok and r == true
    end
    return task.faIsRoot
end

-- [FP Ecart-voie-voisine] rayon des S de l'écart
local function sRadius(task)
    return PK().turnRadius(task) * (isRoot(task) and FA.S_RADIUS_K or 1)
end

-- [FP Ecart-voie-voisine] longueur de la machine
local function machineLen(task)
    local v = task.vehicle
    local l = v ~= nil and v.size ~= nil and tonumber(v.size.length) or nil
    return (l ~= nil and l > 0) and l or FA.MACHINE_LEN
end

-- bande (u0 -> u1) suivant v(u) : points du monde avec leur sens
local alongLine
local logEvery -- [FP Ecart-par-partie]
local function strip(fr, u0, u1, vOf, line)
    local pts = {}
    local n = max(1, ceil(abs(u1 - u0) / 1.5))
    for i = 0, n do
        local u = u0 + (u1 - u0) * i / n
        local x, z, dx, dz = alongLine(line, fr, u, vOf(u))
        pts[#pts + 1] = { x = x, z = z, dx = dx, dz = dz }
    end
    return pts
end

local function const(v)
    return function()
        return v
    end
end

-- l'écart peut-il commencer ici ?
function FA.eligible(task, o)
    local leg = task.leg
    if task.harvest == nil or task.geo == nil or task.geo.trailed or o == nil then
        return false
    end
    if o.what ~= "devant" then
        return false -- véhicule (il attend qu'il parte), derrière, bloqué sans raison connue : comportement habituel
    end
    if leg == nil or leg.virtual or leg.reverse or leg.mode ~= "tool" or task.toolCmd ~= "down" or task.state ~= "rang" then
        return false
    end
    if PK() == nil or PK().driveStep == nil or PS() == nil then
        return false
    end
    return true
end

-- côté intérieur du champ (+1 gauche, -1 droite) au point u du repère, ou nil
local function insideSide(task, fr, u)
    local best = nil
    for _, s in ipairs({ 1, -1 }) do
        local x, z = PK().toWorld(fr, u, s * FA.INTERIOR)
        local g = PS().ground(task, x, z)
        local score = g == "champ" and 2 or (g == "bordure" and 1 or 0)
        if best == nil or score > best.score then
            best = { s = s, score = score, tie = false }
        elseif score == best.score then
            best.tie = true
        end
    end
    if best == nil or best.score < 2 or best.tie then
        return nil
    end
    return best.s
end

-- (28/11, Lexion champ 7 : bord en courbe, écart tracé tout droit dans le sens du point de départ, reprise 7,5 m à
-- côté de la ligne, 11° de travers) ligne de la passe telle que le plan la trace : abscisse u = longueur parcourue
-- sur les points du plan depuis l'origine du repère fr (u <= 0 : droite du repère, comme avant)
local function passLine(task, fr, k0, uMax)
    local wps = task.wps
    local k = max(2, k0)
    local b = wps[k]
    local s = PK().toLine(fr, b.x, b.z)
    local line = { { s = 0, x = fr.x, z = fr.z, dx = fr.dx, dz = fr.dz }, sOf = { [k] = s } }
    local prev = b
    while k < #wps and s < uMax do
        k = k + 1
        local q = wps[k]
        local dx, dz, l = F().norm(q.x - prev.x, q.z - prev.z)
        if l ~= nil and l > 1e-3 then
            line[#line + 1] = { s = s, x = prev.x, z = prev.z, dx = dx, dz = dz }
            s = s + l
            prev = q
        end
        line.sOf[k] = s
    end
    return line
end

-- (u, v) du repère -> monde, le long de la ligne du plan (sens de la ligne au point)
function alongLine(line, fr, u, v)
    if line == nil or u <= 0 then
        local x, z = PK().toWorld(fr, u, v)
        return x, z, fr.dx, fr.dz
    end
    local e = line[1]
    for i = 2, #line do
        if line[i].s <= u then
            e = line[i]
        else
            break
        end
    end
    local lx, lz = F().left(e.dx, e.dz)
    local d = u - e.s
    return e.x + e.dx * d + lx * v, e.z + e.dz * d + lz * v, e.dx, e.dz
end

local function bendPts(line, fr, pts)
    for _, p in ipairs(pts) do
        if p.u ~= nil then
            p.x, p.z = alongLine(line, fr, p.u, p.v)
        end
    end
    return pts
end

-- premier point de la passe en cours dont l'abscisse (repère fr) dépasse u ; nil si la passe finit avant
local function rejoinIndex(task, fr, k0, u, line)
    local wps = task.wps
    local an = task.an
    local k = max(2, k0)
    while k <= #wps do
        if not an.down[k - 1] or F().isManeuverPoint(wps[k]) then
            return nil
        end
        local uk = line ~= nil and line.sOf[k] or PK().toLine(fr, wps[k].x, wps[k].z)
        if uk >= u then
            return k
        end
        k = k + 1
    end
    return nil
end

-- (26/11, Lexion champ 80 : écart fait pour un arbre, retour sur la ligne, blocage sur l'arbre suivant 24 m plus
-- loin) abscisse du dernier obstacle fixe du bord touché par la moitié extérieure de la coupe (ligne de la passe)
-- entre uFrom et uFrom + AHEAD, chaque obstacle trouvé prolongeant la recherche ; nil si aucun (ou hors jeu)
local function lastObstacleAhead(fr, s, W, uFrom, high, line)
    local B = FPPlanBorder
    if B == nil or B.obstacleAt == nil then
        return nil
    end
    high = high or FA.PROBE_HIGH
    local last = nil
    local u, uTo = uFrom, uFrom + FA.AHEAD
    while u <= uTo do
        local v = W / 2 + 0.35
        while v >= 1.5 do
            local x, z = alongLine(line, fr, u, -s * v)
            local ok, name = pcall(B.obstacleAt, x, z, FA.PROBE_HALF, high)
            if ok and name ~= nil then
                last = u
                uTo = u + FA.AHEAD
                break
            end
            v = v - 2 * FA.PROBE_HALF
        end
        u = u + 2 * FA.PROBE_HALF
    end
    return last
end

-- [FP-DEBUT Ecart-par-partie]
-- (24/12, 1.8.0.3 Ventor 4150 champ 56, point 787 : ventre contre un arbre du bord, 10 m derrière la coupe ; obstacle
-- supposé devant la coupe, reprise sur la même ligne, encore dans l'arbre) arracheuse à coupe loin devant : chaque
-- partie mesurée par FPVehicleSense.parts (coupe, ventre, arrière, bras), à sa largeur du moment, est comparée aux
-- objets fixes du radar et de FPVehicleSense.partsNear, le long de la ligne :
-- - une partie va toucher : écart de ce qui manque + PART_CLEAR, fini avant que cette partie arrive à l'objet ;
-- - retour sur la ligne seulement quand la partie la plus en arrière qui gênait a passé le dernier objet ;
-- - contact (machine bloquée) : l'objet est celui que touche la partie, à sa vraie place ; recul sur sa trace, puis écart ;
-- - parties pas mesurées : comme avant.
FA.PART_MS = 250         -- ms entre deux lectures
FA.PART_CLEAR = 0.3      -- m laissés entre une partie et l'objet (même marge que le bras)
FA.PART_TRIG = 0.15      -- m : place restante sous laquelle l'écart est lancé (au-dessus : rien, pas d'écart pour 1 cm)
FA.PART_MAX = 6.0        -- m : objet plus loin que ça de la ligne : ne compte pas
FA.PART_SWEEP_MS = 500   -- ms entre deux lectures de ce que chaque partie toucherait tout droit
FA.PART_RANGE = 28       -- m regardés autour du point de conduite (radar : 20 m autour du centre de la machine)
FA.PART_LOW = 0.9        -- m : demi-pas en hauteur des rayons du radar (objet lu entre deux hauteurs)
FA.PART_TAIL = 1.0       -- m roulés après que la dernière partie a passé l'objet
FA.PART_AT = 0.05        -- m : partie déjà contre l'objet (texte du journal)
FA.PART_TOUCH = 0.35     -- m : partie à moins que ça d'un objet, machine bloquée = contact
FA.PART_STUCK_MS = 2500  -- ms sans avancer au travail : contact cherché tout de suite (au lieu de 15 s)
FA.PART_ADD = { 0, 0.3, 0.6, 1.0 } -- m ajoutés au décalage si la place ne suffit pas
FA.PART_S_K = 1.1        -- S sans recul : au moins ce rayon x le rayon de braquage
FA.PART_HELD_MS = 4000   -- ms sans avancer pendant l'écart : machine bloquée
FA.PART_HELD_MAX = 2     -- écarts refaits au plus après un blocage pendant l'écart
FA.TRAIL_STEP = 0.5      -- m entre deux points gardés de la trace du point de conduite
FA.TRAIL_LEN = 30        -- m de trace gardés

FA.FRONT_OBJ = { what = "devant" }

-- parties de la machine dans le repère du point de conduite : { name, z0, z1 (m devant), l, r (m à gauche, à droite),
-- y0, y1 (m au-dessus du sol) } ; nil si la machine n'est pas concernée ou pas mesurée. Bras sorti (arm) : ses propres capteurs lancent son écart
-- (FieldWorkTaskPipe), il n'est compté que pendant un écart
function FA.parts(task, arm)
    if task.longFront == nil or not task:longFront() or FPVehicleSense == nil or FPVehicleSense.parts == nil then
        return nil
    end
    local v = task.vehicle
    local ok, list = pcall(FPVehicleSense.parts, v)
    if not ok or type(list) ~= "table" or #list == 0 or v.rootNode == nil then
        return nil
    end
    local px, pz, hx, hz = task.io:tractorPose()
    local rx, _, rz = getWorldTranslation(v.rootNode)
    local lx, lz = F().left(hx, hz)
    local az, ax = (rx - px) * hx + (rz - pz) * hz, (rx - px) * lx + (rz - pz) * lz
    local out = {}
    for _, p in ipairs(list) do
        if p.zF ~= nil and p.zB ~= nil and p.xL ~= nil and p.xR ~= nil and (arm or p.name ~= "bras") then
            out[#out + 1] = { name = p.name, z0 = az + p.zB, z1 = az + p.zF, l = ax + p.xL, r = -(ax + p.xR), y0 = p.y0 or 0, y1 = p.y1 or 4 }
        end
    end
    if #out == 0 then
        return nil
    end
    local up = FA.raisedArm(task)
    if up ~= nil then
        out[#out + 1] = up
    end
    return out
end

-- (24/12, 1.8.0.4 : bras relevé dans les branches) bras de vidange relevé : une partie de
-- plus, à sa vraie place et à sa vraie hauteur (repère du point de conduite) ; nil s'il n'est pas relevé
FA.ARM_UP = "bras relevé"
function FA.raisedArm(task)
    local io, P = task.io, FieldWorkTaskPipe
    if P == nil or io.pipeRaised == nil or io.pipeBar == nil or not io:pipeRaised() then
        return nil
    end
    local bar, root = io:pipeBar()
    if bar == nil or root == nil then
        return nil
    end
    local half = P.BAR_HALF or 0.3
    local px, pz, hx, hz = io:tractorPose()
    local lx, lz = F().left(hx, hz)
    local p = { name = FA.ARM_UP, l = -99, r = -99, z0 = 99, z1 = -99, y0 = 99, y1 = 0 }
    for i = 1, 4, 3 do
        local wx, wy, wz = localToWorld(root, bar[i], bar[i + 1], bar[i + 2])
        local z, x = (wx - px) * hx + (wz - pz) * hz, (wx - px) * lx + (wz - pz) * lz
        local t = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
        local y = wy - (t ~= nil and getTerrainHeightAtWorldPos ~= nil and getTerrainHeightAtWorldPos(t, wx, 0, wz) or 0)
        p.l, p.r = max(p.l, x + half), max(p.r, -x + half)
        p.z0, p.z1 = min(p.z0, z - half), max(p.z1, z + half)
        p.y0, p.y1 = min(p.y0, y - half), max(p.y1, y + half)
    end
    return p
end

-- objet vu par le capteur du bras relevé : gardé pour les parties, l'écart est compté pour toute la machine et pas
-- pour le bras seul ; vrai si gardé
FA.ARM_SEEN_MAX = 12
function FA.armSaw(task, pa)
    if pa.edgeX == nil or task.longFront == nil or not task:longFront() or FA.raisedArm(task) == nil or FA.parts(task) == nil then
        return false
    end
    local px, pz = task.io:tractorPose()
    local keep = {}
    for _, o in ipairs(task.faArmSeen or {}) do
        if (o.x - px) ^ 2 + (o.z - pz) ^ 2 <= FA.PART_RANGE ^ 2 and (o.x - pa.edgeX) ^ 2 + (o.z - pa.edgeZ) ^ 2 > 1 then
            keep[#keep + 1] = o
        end
    end
    if #keep >= FA.ARM_SEEN_MAX then
        table.remove(keep, 1)
    end
    keep[#keep + 1] = { x = pa.edgeX, z = pa.edgeZ, part = FA.ARM_UP, what = "objet vu par le bras relevé" }
    task.faArmSeen = keep
    return true
end

-- objets fixes connus autour de la machine : carte du radar + objets les plus proches de chaque partie + objets que
-- chaque partie toucherait tout droit (vus sur le volume de la partie, même minces ou bas)
function FA.partObjects(task)
    local io = task.io
    local px, pz = io:tractorPose()
    local out = {}
    if io.radarAround ~= nil then
        for _, c in ipairs(io:radarAround(px, pz, FA.PART_RANGE)) do
            if c.kind == "fixe" then
                out[#out + 1] = { x = c.x, z = c.z, lo = (c.lo or 0) - FA.PART_LOW, hi = (c.hi or 0) + FA.PART_LOW, what = c.name }
            end
        end
    end
    if FPVehicleSense ~= nil and FPVehicleSense.partsNear ~= nil then
        local ok, near = pcall(FPVehicleSense.partsNear, task.vehicle, 2.0)
        if ok and type(near) == "table" then
            for _, n in ipairs(near) do
                if n.x ~= nil and n.z ~= nil then
                    out[#out + 1] = { x = n.x, z = n.z, part = n.part, what = n.what, dist = n.dist }
                end
            end
        end
    end
    if FPVehicleSense ~= nil and FPVehicleSense.partsSweep ~= nil then
        local now = io:now()
        if now - (task.faSweepAt or -1e9) >= FA.PART_SWEEP_MS then
            task.faSweepAt = now
            local ok, hits = pcall(FPVehicleSense.partsSweep, task.vehicle, FA.PART_RANGE, 0)
            task.faSweep = ok and type(hits) == "table" and hits or nil
        end
        for _, n in ipairs(task.faSweep or {}) do
            if n.x ~= nil and n.z ~= nil then
                out[#out + 1] = { x = n.x, z = n.z, what = n.what, lo = 0, hi = 2 }
            end
        end
    end
    for _, o in ipairs(task.faArmSeen or {}) do
        out[#out + 1] = o
    end
    return out
end

-- (x, z) -> abscisse et côté (+ gauche) sur la ligne de l'écart (la même que alongLine)
local function onLine(line, fr, x, z)
    local bu, bv = PK().toLine(fr, x, z)
    if bu <= 0 or #line < 2 then
        return bu, bv
    end
    local best = nil
    for i = 1, #line do
        local e = line[i]
        local lim = i < #line and line[i + 1].s - e.s or 1e9
        local t = (x - e.x) * e.dx + (z - e.z) * e.dz
        if e.s + lim > 0 then
            local lx, lz = F().left(e.dx, e.dz)
            local s = (x - e.x) * lx + (z - e.z) * lz
            local out = t < 0 and -t or (t > lim and t - lim or 0)
            if best == nil or out + abs(s) * 1e-3 < best - 1e-6 then
                best, bu, bv = out + abs(s) * 1e-3, e.s + max(0, min(t, lim)), s
            end
        end
    end
    return bu, bv
end

-- parties qui passeraient à moins de clear m d'un objet quand le point de conduite roule de uFrom à uTo sur la ligne,
-- décalé de vOf(u) ; lead = m de la coupe devant (elle tient la ligne, la machine est rigide). Liste triée du premier
-- au dernier objet touché : { u, v (objet), side (côté de l'objet), need (m qui manquent), part, o }
local function partConflicts(parts, objs, line, fr, uFrom, uTo, vOf, clear)
    local out = {}
    for _, o in ipairs(objs) do
        local u, v = onLine(line, fr, o.x, o.z)
        if abs(v) <= FA.PART_MAX then
            local worst, front, back = nil, nil, nil
            for _, p in ipairs(parts) do
                if (o.part == nil or o.part == p.name) and (o.lo == nil or (o.lo <= p.y1 and o.hi >= p.y0)) then
                    local a, b = max(uFrom, u - p.z1), min(uTo, u - p.z0)
                    if a <= b then
                        local gap = -1
                        for _, ut in ipairs({ a, (a + b) / 2, b }) do
                            local d = v - vOf(ut, max(p.z0, min(p.z1, u - ut)))
                            local need = d >= 0 and p.l + clear - d or p.r + clear + d
                            gap = max(gap, need)
                            if worst == nil or need > worst.need then
                                worst = { u = u, v = v, side = d >= 0 and 1 or -1, need = need, part = p, o = o }
                            end
                        end
                        if gap > 0 then -- toutes les parties trop près : de la plus en avant à la plus en arrière
                            front, back = max(front or p.z1, p.z1), min(back or p.z0, p.z0)
                        end
                    end
                end
            end
            if worst ~= nil and worst.need > 0 then
                worst.front, worst.back = front, back
                out[#out + 1] = worst
            end
        end
    end
    table.sort(out, function(a, b) return a.u < b.u end)
    return out
end

-- sol permis sous une bande (les obstacles sont comptés à part, partie par partie) ; trace : la machine vient d'y
-- passer (recul), seul le milieu est relu
local function groundFree(task, pts, half, noCrop, trace)
    for _, p in ipairs(pts) do
        local lx, lz = F().left(p.dx, p.dz)
        for _, off in ipairs({ -half, 0, half }) do
            local x, z = p.x + lx * off, p.z + lz * off
            if (off == 0 or not trace) and PS().ground(task, x, z) == false then
                return false, "hors du champ (champ voisin, eau, bord)"
            end
            if noCrop and PS().crop(task, x, z) == true then
                return false, "culture debout"
            end
        end
    end
    return true
end

-- repère et ligne pour les parties : morceau du plan où est la coupe, point de conduite projeté dessus ; k du plan
local function partFrame(task, k)
    local wps = task.wps
    k = max(2, min(k or task.idx, #wps))
    local a, b = wps[k - 1], wps[k]
    local dx, dz, l = F().norm(b.x - a.x, b.z - a.z)
    if l == nil or l < 1e-3 then
        return nil
    end
    local px, pz = task.io:tractorPose()
    local fr0 = PK().frameAt(a.x, a.z, dx, dz)
    local u0, v0 = PK().toLine(fr0, px, pz)
    local fx, fz = PK().toWorld(fr0, u0, 0)
    local fr = PK().frameAt(fx, fz, dx, dz)
    return fr, passLine(task, fr, k, 3 * FA.AHEAD), v0, k
end

-- morceau du plan où est la coupe (pendant l'écart, le point en cours du plan n'avance plus)
local function partIndex(task, k0)
    local wps, an = task.wps, task.an
    local ox, oz = task.io:toolPose()
    local k = max(2, k0)
    while k < #wps and an.down[k - 1] and not F().isManeuverPoint(wps[k + 1]) do
        local dx, dz, l = F().norm(wps[k].x - wps[k - 1].x, wps[k].z - wps[k - 1].z)
        if l ~= nil and l > 1e-3 and (ox - wps[k].x) * dx + (oz - wps[k].z) * dz <= 0 then
            break
        end
        k = k + 1
    end
    return k
end

local function lerpOff(v0, lead)
    -- la coupe tient la ligne : l'écart du point de conduite se rattrape en roulant, le reste de la machine suit
    return function(u, z)
        local v = v0 * math.exp(-max(0, u) / max(1, lead))
        return v * (1 - z / max(1, lead))
    end
end

local function partText(c)
    return string.format("%s %s : %s à %.2f m de l'axe, %.2f m de large de ce côté", tostring(c.part.name),
        c.side > 0 and "gauche" or "droite", tostring(c.o.what or "objet"), abs(c.v), c.side > 0 and c.part.l or c.part.r)
end

-- obstacle à éviter pour un ensemble d'objets qui gênent (même côté) : demande d'écart pour FA.build
local function partRequest(parts, list, side)
    local first, last, need, lead, tail, worst = nil, nil, 0, nil, 0, nil
    for _, c in ipairs(list) do
        if c.side == side and (last == nil or c.u - last.u <= FA.AHEAD) then
            first = first or c
            last = c
            lead = max(lead or -99, c.front - (c.u - first.u))
            tail = max(tail, -c.back)
            if c.need > need then
                need, worst = c.need, c
            end
        end
    end
    if first == nil then
        return nil
    end
    return { x = first.o.x, z = first.o.z, r = 0.3, what = "devant", lead = lead, minDv = need, parts = parts, partSide = side,
        tail = tail, lastX = last.o.x, lastZ = last.o.z, src = "capteur " .. tostring(worst.part.name), worst = worst }
end

-- machine au travail sur sa ligne : une partie va-t-elle toucher ? renvoie la demande d'écart, ou nil
function FA.partsLook(task)
    local parts = FA.parts(task) -- état pas encore remesuré : largeurs de l'état d'avant plutôt que rien
    if parts == nil then
        return nil
    end
    local fr, line, v0 = partFrame(task, task.idx)
    if fr == nil then
        return nil
    end
    local lead = -(task.geo.behind or -4)
    local list = partConflicts(parts, FA.partObjects(task), line, fr, 0, FA.PART_RANGE, lerpOff(v0, lead), FA.PART_CLEAR)
    local s = insideSide(task, fr, 5)
    if #list == 0 or s == nil then
        return nil
    end
    local hard = false
    for _, c in ipairs(list) do
        if c.need > FA.PART_CLEAR - FA.PART_TRIG and c.side ~= s then
            hard = true
        end
    end
    local req = hard and partRequest(parts, list, -s) or nil
    if req ~= nil then
        req.touch = req.worst.o.dist ~= nil and req.worst.o.dist <= FA.PART_AT
    end
    return req
end

-- machine bloquée : partie qui touche ; renvoie la demande d'écart et le contact, ou nil
function FA.partsTouch(task)
    local parts = FA.parts(task)
    if parts == nil then
        return nil
    end
    local best = nil
    for _, o in ipairs(FA.partObjects(task)) do
        if o.dist ~= nil and o.dist <= FA.PART_TOUCH and (best == nil or o.dist < best.dist) then
            best = o
        end
    end
    if best == nil then
        return nil
    end
    local fr, line, v0 = partFrame(task, task.idx)
    if fr == nil then
        return nil, best
    end
    local lead = -(task.geo.behind or -4)
    local list = partConflicts(parts, { best }, line, fr, -0.5, FA.PART_RANGE, lerpOff(v0, lead), FA.PART_CLEAR)
    local s = insideSide(task, fr, 5)
    if s == nil or #list == 0 or list[1].side == s then
        return nil, best
    end
    -- les autres objets de la ligne sont passés dans le même écart
    local all = partConflicts(parts, FA.partObjects(task), line, fr, -0.5, FA.PART_RANGE, lerpOff(v0, lead), FA.PART_CLEAR)
    local o = partRequest(parts, all, -s)
    if o ~= nil then
        o.touch = true
    end
    return o, best
end

-- trace du point de conduite : le recul repasse exactement là où la machine vient de passer (une ligne droite ferait
-- balayer la coupe, 10 m devant, sur le côté)
function FA.trail(task)
    local x, z, hx, hz = task.io:tractorPose()
    local t = task.faTrail
    if t == nil then
        t = {}
        task.faTrail = t
    end
    while #t > 0 do
        local l = t[#t]
        local dx, dz = x - l.x, z - l.z
        local d = dx * hx + dz * hz
        if abs(dx * hz - dz * hx) > 3 or d > 3 then
            t = {}
            task.faTrail = t
        elseif d < -0.5 * FA.TRAIL_STEP then
            t[#t] = nil -- la machine a reculé derrière ce point
        elseif d < FA.TRAIL_STEP then
            return
        else
            break
        end
    end
    t[#t + 1] = { x = x, z = z }
    if #t > FA.TRAIL_LEN / FA.TRAIL_STEP then
        table.remove(t, 1)
    end
end

-- points du recul de len m sur la trace, d'ici vers l'arrière ; nil si la trace est trop courte
local function trailBack(task, len)
    local t = task.faTrail
    if t == nil then
        return nil
    end
    local x, z = task.io:tractorPose()
    local pts, s = { { x = x, z = z } }, 0
    for i = #t, 1, -1 do
        local l = sqrt((t[i].x - x) ^ 2 + (t[i].z - z) ^ 2)
        if l >= 0.5 * FA.TRAIL_STEP then
            s = s + l
            x, z = t[i].x, t[i].z
            pts[#pts + 1] = { x = x, z = z }
            if s >= len then
                return pts
            end
        end
    end
    return nil
end

-- pendant l'écart : ligne décalée, puis retour, comparés aux objets vus depuis ; écart refait si une partie ne passe pas
function FA.partsMeasure(task, c)
    local st = c.steps[c.i]
    if st == nil or st.op ~= "drive" or not st.forward or c.ext >= FA.EXTEND_MAX then
        return
    end
    local now = task.io:now()
    if now - (c.partAt or -1e9) < FA.PART_MS then
        return
    end
    c.partAt = now
    local parts = FA.parts(task, true)
    if parts == nil then
        return
    end
    local px, pz = task.io:tractorPose()
    local u = onLine(c.line, c.fr1, px, pz)
    local side = -c.s
    local objs = FA.partObjects(task)
    local v1 = c.s * c.dv
    local why, req
    if u < c.u1 - 0.5 then
        -- 1) ligne décalée, d'où le S est fini jusqu'au retour
        local list = partConflicts(parts, objs, c.line, c.fr1, max(u, c.uS), c.u1, function() return v1 end, FA.PART_CLEAR)
        req = partRequest(parts, list, side)
        if req ~= nil and req.minDv > FA.WIDEN_MIN then
            req.minDv = c.dv + req.minDv
            why = partText(req.worst) .. ", ne passe pas sur la ligne décalée"
        end
    end
    if why == nil and u >= c.u1 - 3 * FA.RETURN_LOOK and u < c.u1 then
        -- 2) retour : la ligne du plan, du début du retour à sa fin
        local list = partConflicts(parts, objs, c.line, c.fr1, c.u1, c.u1 + c.retLen, function() return 0 end, FA.PART_CLEAR)
        req = partRequest(parts, list, side)
        if req ~= nil and req.minDv > FA.PART_CLEAR - FA.PART_TRIG then
            req.minDv = max(c.dv, req.minDv)
            why = partText(req.worst) .. ", sur la ligne au retour"
        elseif not c.partOk and u >= c.u1 - 1 then
            c.partOk = true
            log("%s : écart : retour sur la ligne : %d parties passées, rien sur %.0f m", task:name(), #parts, c.retLen)
        end
    end
    if why == nil then
        return
    end
    req.touch = true -- pas de recul : la machine est déjà décalée
    req.moving = true
    local built, no = FA.build(task, req, req.minDv, { k = partIndex(task, c.k), s = c.s, ext = c.ext })
    if built == nil then
        logEvery(task, "partNo", "%s : écart : %s : pas de place pour plus (%s), écart en cours gardé", task:name(), why, tostring(no))
        return
    end
    built.steps = { built.steps[#built.steps] }
    built.ext = c.ext + 1
    built.start = c.start
    task.fieldAvoid = built
    log("%s : écart : %s : écart refait à %.1f m, retour sur la ligne au point %d (%d/%d)", task:name(), why, built.dv, built.j - 1,
        built.ext, FA.EXTEND_MAX)
end

-- machine bloquée pendant l'écart : écart refait d'ici (recul bloqué : sans finir le recul) ; true = pris
function FA.partsHeld(task, c, st, giveUp)
    local now = task.io:now()
    if abs(task.io:speed()) > FieldWorkTask.STOPPED_KMH or st.obsLogged then
        c.partHeld = nil
        return false
    end
    c.partHeld = c.partHeld or now
    if now - c.partHeld < FA.PART_HELD_MS then
        return false
    end
    c.partHeld = nil
    local req, hit = FA.partsTouch(task)
    local n = (c.held or 0) + 1
    local by = hit ~= nil and string.format("%s contre %s en (%.1f, %.1f)", tostring(hit.part), tostring(hit.what or "un objet"), hit.x, hit.z)
        or "rien vu contre la machine"
    local built, why = nil, "plus d'essai"
    if n <= FA.PART_HELD_MAX and req ~= nil then
        req.moving = st.reverse or nil
        built, why = FA.build(task, req, st.reverse and c.dv or max(req.minDv, c.dv + FA.PART_ADD[2]),
            { k = partIndex(task, c.k), s = c.s, ext = c.ext })
    end
    log("%s : écart : %s : bloquée (%s) : %s", task:name(), tostring(st.label), by,
        built ~= nil and string.format("écart refait à %.1f m (%d/%d)", built.dv, n, FA.PART_HELD_MAX) or tostring(why))
    if built == nil then
        giveUp(task, c, "machine bloquée, " .. by)
        return true
    end
    built.held, built.start = n, c.start
    task.fieldAvoid = built
    return true
end
-- [FP-FIN Ecart-par-partie]

-- étapes de l'écart ; nil + raison si impossible. minDv : décalage au moins (après un décalage qui n'a pas suffi)
function FA.build(task, o, minDv, base)
    local g = task.geo
    local W = g.width or 0
    if W < 1 then
        return nil, "largeur de coupe inconnue"
    end
    local wps = task.wps
    local k = max(2, min(base ~= nil and base.k or task.idx, #wps))
    local a, b = wps[k - 1], wps[k]
    local dx, dz, l = F().norm(b.x - a.x, b.z - a.z)
    if l == nil or l < 1e-3 then
        return nil, "passe sans direction"
    end
    -- repère sur la ligne de la passe, origine = projection du tracteur
    local px, pz = task.io:tractorPose()
    local fr0 = base ~= nil and base.fr or PK().frameAt(a.x, a.z, dx, dz)
    local u0, v0 = PK().toLine(fr0, px, pz)
    local fx, fz = PK().toWorld(fr0, u0, 0)
    local fr = PK().frameAt(fx, fz, fr0.dx, fr0.dz)
    local uo = PK().toLine(fr, o.x, o.z)
    local r = o.r or 2
    local fh = -(g.behind or -4) -- m de la coupe devant le tracteur
    -- [FP Bras-vidange-ecart] obstacle vu par le bras de vidange : c'est le bras (o.lead m devant le tracteur) qui doit
    -- être décalé avant l'obstacle, d'au moins o.minDv
    local lead = tonumber(o.lead) or fh
    local s = base ~= nil and base.s or insideSide(task, fr, max(uo, 0))
    if s == nil then
        return nil, "côté intérieur du champ inconnu"
    end
    local R = sRadius(task) -- [FP Ecart-voie-voisine]
    local u1 = uo + r + FA.PASS_EXTRA                 -- tracteur : retour sur la ligne à partir d'ici
    if o.lead ~= nil then
        u1 = max(u1, uo - lead + r + FA.PASS_EXTRA)    -- [FP Bras-vidange-ecart] le bras a passé l'obstacle
    end
    local vh = FPPlanBorder ~= nil and FPPlanBorder.heightOf ~= nil and FPPlanBorder.heightOf(task.vehicle) or nil
    local line = passLine(task, fr, k, uo + r + 4 * FA.AHEAD)
    local uMore = lastObstacleAhead(fr, s, W, uo + r, vh ~= nil and (vh + FA.HIGH_MARGIN) or nil, line)
    if uMore ~= nil then
        u1 = max(u1, uMore + r + FA.PASS_EXTRA)       -- autre obstacle du bord juste après : décalée jusqu'après lui
    end
    if o.parts ~= nil then
        -- [FP Ecart-par-partie] la partie la plus en arrière qui gênait a passé le dernier objet
        line = passLine(task, fr, k, uo + r + 4 * FA.AHEAD)
        uo = onLine(line, fr, o.x, o.z)
        u1 = onLine(line, fr, o.lastX, o.lastZ) + r + (o.tail or 0) + FA.PART_TAIL
        uMore = nil
    end
    if u1 + FA.AHEAD > uo + r + 4 * FA.AHEAD then
        line = passLine(task, fr, k, u1 + FA.AHEAD)
    end
    local why = "aucun décalage ne passe"
    local dvs = FA.DV
    if o.minDv ~= nil then
        -- [FP Bras-vidange-ecart] décalage du bras : au moins minDv (arrondi au 0,5 m), FA.DV_MAX au plus
        -- (19/12, 1.7.2.6 : 4,5 m d'écart, trop) décalage exact mesuré au 0,1 m près, pas l'arrondi au 0,5 m
        minDv = max(minDv or 0, ceil(o.minDv * 10) / 10)
        dvs = {}
        -- [FP Ecart-voie-voisine] plus d'une demi-largeur : voie voisine (multiple de la largeur), droit ; voie pas
        -- libre : décalage exact comme avant
        local lane = ceil(minDv / W - 1e-6) * W
        if isRoot(task) and minDv > FA.LANE_SNAP * W and lane <= FA.DV_MAX and lane > minDv + 0.05 then
            dvs[#dvs + 1] = lane
        end
        if minDv <= FA.DV_MAX then dvs[#dvs + 1] = minDv end
        if #dvs == 0 then
            return nil, string.format("décalage de %.1f m nécessaire pour le bras (au plus %.1f)", minDv, FA.DV_MAX)
        end
        if o.parts ~= nil then -- [FP Ecart-par-partie]
            dvs = {}
            for _, add in ipairs(FA.PART_ADD) do
                if minDv + add <= FA.DV_MAX then dvs[#dvs + 1] = minDv + add end
            end
        end
    end
    for _, dv in ipairs(dvs) do
        if dv >= (minDv or 0) - 1e-6 then
            local v1 = s * dv
            local T = PK().shiftLength(abs(v1 - v0), R)
            local Tr = PK().shiftLength(dv, R)
            local uEnd = uo - r - FA.HEADER_MARGIN - lead    -- tracteur : S fini ici
            local uB = min(0, uEnd - T)                       -- départ du S (recul si < 0)
            if o.lead ~= nil and uEnd > T then
                -- (19/12, 1.7.2.6 : S pris court, « trop fort trop vite ») obstacle vu par le bras : S doux étalé
                -- d'ici jusqu'à l'obstacle
                T = uEnd
            end
            if o.moving then -- [FP Ecart-par-partie] déjà en écart, en roulant : le S part d'ici
                uB, T = 0, max(T, uEnd)
            elseif o.parts ~= nil and uB < 0 and uEnd >= T * sqrt(FA.PART_S_K / FA.S_RADIUS_K) then
                uB, T = 0, uEnd -- S un peu plus serré plutôt qu'un arrêt et un recul de quelques mètres
            end
            local j = rejoinIndex(task, fr, k, u1 + Tr + FA.TAIL, line)
            if -uB > FA.BACK_MAX then
                why = string.format("recul de %.0f m nécessaire pour le S (au plus %d)", -uB, FA.BACK_MAX)
            elseif j == nil then
                why = "fin de la passe trop proche pour revenir sur la ligne"
            else
                -- bande de coupe décalée (bord extérieur + marge) : sur le champ ou sa bordure, sans obstacle fixe
                local half = W / 2 + FA.EDGE_MARGIN
                local okBand, r1, okBack, r2
                if o.parts ~= nil then
                    -- [FP Ecart-par-partie] objets : chaque partie à sa largeur, sur la ligne décalée ; sol : champ ou bordure
                    okBand, r1 = groundFree(task, strip(fr, uB + T, u1, const(v1), line), W / 2, false)
                    okBack, r2 = true, nil
                    if okBand then
                        local list = partConflicts(o.parts, FA.partObjects(task), line, fr, max(uB + T, uEnd), u1, const(v1), FA.PART_CLEAR - 0.05)
                        if #list > 0 then
                            okBand, r1 = false, partText(list[1])
                        end
                    end
                    if uB < -0.5 then
                        okBack, r2 = groundFree(task, strip(fr, uB, 0, const(v0), line), FA.BODY_HALF, true, true)
                    end
                else
                okBand, r1 = PS().area(task, strip(fr, uB + T, u1, const(v1), line), half, { border = true })
                okBack, r2 = true, nil
                end
                if o.parts == nil and uB < -0.5 then
                    okBack, r2 = PS().area(task, strip(fr, uB, 0, const(v0), line), FA.BODY_HALF, { border = true, noCrop = true })
                    -- [FP-DEBUT Ecart-sans-recul] (16/12, Varitron 470 champ 56 : arbre du bord vu, écart refusé
                    -- « recul : hors du champ », arrêt puis machine bloquée contre l'arbre) recul impossible : le S
                    -- part tout de suite, sans recul, vers l'intérieur du champ (jamais hors du champ). Contrôle de
                    -- tout le passage de l'outil, S compris (profil du S de linePoints, outil fh devant le tracteur) :
                    -- obstacle ou bord dans le S = écart refusé comme avant
                    if not okBack then
                        local function vS(w)
                            local t = max(0, min(1, (w - fh) / T))
                            return v0 + (v1 - v0) * t * t * (3 - 2 * t)
                        end
                        local okNb, rNb = PS().area(task, strip(fr, fh, u1 + fh, vS, line), half, { border = true })
                        if okNb then
                            -- corps de la machine dans le S (tracteur en u : décalage vS(u + fh))
                            okNb, rNb = PS().area(task, strip(fr, 0, u1, function(u) return vS(u + fh) end, line), FA.BODY_HALF, { border = true })
                        end
                        if not okNb then
                            log("%s : écart de %.1f m sans recul refusé : %s dans le S", task:name(), dv, tostring(rNb))
                        end
                        if okNb then
                            log("%s : écart de %.1f m : recul impossible (%s), S pris tout de suite sans recul", task:name(), dv, tostring(r2))
                            uB, okBand, okBack = 0, true, true
                        end
                    end
                    -- [FP-FIN Ecart-sans-recul]
                end
                if not okBand then
                    why = string.format("décalage de %.1f m : %s", dv, tostring(r1))
                elseif not okBack then
                    why = string.format("recul : %s", tostring(r2))
                else
                    local steps = { { op = "stop" } }
                    local vB = v0
                    if uB < -0.5 then
                        local pts = PK().linePoints(fr, 0, uB, v0, v0, 0, 0)
                        local trace = o.parts ~= nil and trailBack(task, -uB) or nil -- [FP Ecart-par-partie]
                        if trace ~= nil then
                            pts = trace
                            local uT
                            uT, vB = PK().toLine(fr, trace[#trace].x, trace[#trace].z)
                            uB, T = uT, T + uB - uT
                        end
                        steps[#steps + 1] = { op = "raise" }
                        steps[#steps + 1] = { op = "drive", reverse = true, label = string.format("recul de %.0f m avant l'écart", -uB),
                            pts = pts }
                    end
                    steps[#steps + 1] = { op = "lower" }
                    local go = PK().linePoints(fr, uB, u1, vB, v1, uB, T)
                    local back = PK().linePoints(fr, u1, u1 + Tr + FA.TAIL, v1, 0, u1, Tr)
                    for i = 2, #back do
                        go[#go + 1] = back[i]
                    end
                    bendPts(line, fr, go)
                    steps[#steps + 1] = { op = "drive", reverse = false, harvest = true, forward = true,
                        label = string.format("écart de %.1f m", dv), pts = go }
                    return { steps = steps, i = 1, dv = dv, s = s, fr = fr0, k = k, j = j, o = o, back = -uB, more = uMore,
                        line = line, uS = uB + T, parts = o.parts ~= nil or nil, -- [FP Ecart-par-partie]
                        fr1 = fr, u1 = u1, lead = lead, retLen = Tr + FA.TAIL, ext = base ~= nil and base.ext or 0, -- [FP Ecart-mesure-continue]
                        high = vh ~= nil and (vh + FA.HIGH_MARGIN) or FA.PROBE_HIGH,
                        start = task.io:now() }
                end
            end
        end
    end
    return nil, why
end

-- fin de l'écart : le plan reprend sur la même passe, au point j
local function handback(task, c)
    task.fieldAvoid = nil
    log("%s : écart de %.1f m fini en %.0f s : reprise de la passe au point %d", task:name(), c.dv,
        (task.io:now() - c.start) / 1000, c.j - 1)
    task:resetDriving()
    task.idx = c.j
    task:setState("rang")
end

-- abandon : comportement habituel (obstacle devant, attente puis contournement)
local function giveUp(task, c, why)
    task.fieldAvoid = nil
    task.fieldAvoidOff = task.idx
    log("%s : écart abandonné (%s) : comportement habituel", task:name(), why)
    task:resetDriving()
    task.idx = max(task.idx, c.k)
    local px, pz, hx, hz = task.io:tractorPose()
    local front = (task.geo.front or 3) + 4
    FA.baseOnObstacle(task, { x = px + hx * front, z = pz + hz * front, r = 2.0, what = "devant" })
end

local function runStep(task, c, dt)
    local st = c.steps[c.i]
    if st == nil then
        handback(task, c)
        return
    end
    local io = task.io
    local done = false
    if st.op == "stop" then
        io:hold(dt)
        done = abs(io:speed()) <= FieldWorkTask.STOPPED_KMH
    elseif st.op == "lower" then
        io:hold(dt)
        task:toolDown("écart d'un obstacle", task.idx)
        done = task:toolReady()
    elseif st.op == "raise" then
        io:hold(dt)
        task:toolUp("écart d'un obstacle", task.idx)
        done = task:toolRaised()
    elseif st.op == "drive" then
        done = PK().driveStep(task, task.harvest or {}, st, dt)
        if c.parts and not done and FA.partsHeld(task, c, st, giveUp) then -- [FP Ecart-par-partie]
            return
        end
        if st.devLogged then
            giveUp(task, c, "trop loin du tracé")
            return
        end
        -- capteur toujours en alerte : arrêté sans avancer
        if not done and abs(io:speed()) <= FieldWorkTask.STOPPED_KMH and st.obsLogged then
            c.heldSince = c.heldSince or io:now()
            if io:now() - c.heldSince > FA.HOLD_MAX then
                local nextDv = nil
                for _, dv in ipairs(FA.DV) do
                    if dv > c.dv + 1e-6 then
                        nextDv = dv
                        break
                    end
                end
                if st.forward and nextDv ~= nil then
                    -- obstacle là où le capteur le voit maintenant (ce peut être un autre que celui du départ de
                    -- l'écart : arbre suivant du bord), jamais la position de départ
                    local qx, qz, hx, hz = io:tractorPose()
                    local front = (task.geo.front or 3) + 4
                    local o2 = { x = qx + hx * front, z = qz + hz * front, r = (c.o ~= nil and c.o.r) or 2.0, what = "devant" }
                    local built, why = FA.build(task, o2, nextDv, c)
                    if built ~= nil then
                        log("%s : écart de %.1f m pas suffisant (capteur) : essai à %.1f m", task:name(), c.dv, built.dv)
                        task.fieldAvoid = built
                        return
                    end
                    giveUp(task, c, tostring(why))
                    return
                end
                giveUp(task, c, string.format("écart de %.1f m pas suffisant", c.dv))
                return
            end
        else
            c.heldSince = nil
            st.obsLogged = nil
        end
        if done then
            log("%s : %s fini", task:name(), tostring(st.label))
        end
    end
    if done then
        c.i = c.i + 1
    end
end

-- à chaque image ; true = l'image est prise
function FA.update(task, dt)
    local c = task.fieldAvoid
    if c == nil then
        return false
    end
    if task.state ~= "manoeuvre" then
        task:setState("manoeuvre")
    end
    -- [FP Ecart-mesure-continue] capteur de distance de côté lu pendant l'écart
    local ok, err = pcall(c.parts and FA.partsMeasure or FA.measure, task, c) -- [FP Ecart-par-partie]
    if not ok then
        log("%s : écart : mesure en roulant : erreur %s", task:name(), tostring(err))
        c.noMeasure = true
    end
    if task.fieldAvoid ~= c then
        return true -- écart refait sur la mesure
    end
    runStep(task, c, dt)
    return true
end

-- [FP-DEBUT Ecart-mesure-continue]
-- écart refait en roulant sur un tronc mesuré (même côté, même repère) ; sans recul, le machine ne s'arrête pas
local function rebuild(task, c, tx, tz, minDv, why)
    if c.ext >= FA.EXTEND_MAX then
        return false
    end
    if minDv <= c.dv + 1e-6 then
        -- même décalage (retour repoussé) : le S part d'ici, jamais de recul ; obstacle placé assez loin devant pour
        -- que le S tienne avant lui (le retour n'en est que plus tard)
        local px, pz = task.io:tractorPose()
        local uNow, vNow = PK().toLine(c.fr1, px, pz)
        local uT = PK().toLine(c.fr1, tx, tz)
        local T = PK().shiftLength(abs(c.s * c.dv - vNow), sRadius(task)) -- [FP Ecart-voie-voisine]
        local uMin = uNow + c.lead + 1.0 + FA.HEADER_MARGIN + T + 0.5
        if uT < uMin then
            tx, tz = PK().toWorld(c.fr1, uMin, 0)
        end
    end
    local o2 = { x = tx, z = tz, r = 1.0, what = "devant", lead = c.lead, minDv = minDv, side = c.o ~= nil and c.o.side or nil,
        src = "mesure en roulant" }
    local built, whyNot = FA.build(task, o2, minDv, c)
    if built == nil then
        log("%s : écart : %s, pas de nouvel écart possible (%s) : écart en cours gardé", task:name(), why, tostring(whyNot))
        c.ext = FA.EXTEND_MAX
        return false
    end
    if built.back <= 0.5 then
        -- outil déjà baissé, pas de recul : seulement le trajet, sans arrêt
        built.steps = { built.steps[#built.steps] }
    end
    built.ext = c.ext + 1
    built.start = c.start
    built.o = c.o
    task.fieldAvoid = built
    log("%s : écart : %s : écart refait à %.1f m, retour sur la ligne au point %d (%d/%d)", task:name(), why, built.dv,
        built.j - 1, built.ext, FA.EXTEND_MAX)
    return true
end

-- à chaque lecture (MEASURE_MS) pendant le trajet de l'écart : 1) ligne décalée : le bras passe-t-il ? sinon plus
-- d'écart ; 2) avant le retour : la ligne d'origine est-elle mesurée et libre sur tout le retour ? sinon retour repoussé
function FA.measure(task, c)
    local io = task.io
    if c.o == nil or c.o.side == nil then
        return -- écart sans lecture du capteur de côté (bras rentré, obstacle vu devant) : comme avant
    end
    if c.noMeasure or io == nil or io.pipeLineClearance == nil or c.u1 == nil or c.fr1 == nil then
        return
    end
    local st = c.steps[c.i]
    if st == nil or st.op ~= "drive" or not st.forward then
        return
    end
    local now = io:now()
    if now - (c.measAt or -1e9) < FA.MEASURE_MS then
        return
    end
    c.measAt = now
    local clear = FA.CLEAR
    local side = c.o ~= nil and c.o.side or nil
    local px, pz = io:tractorPose()
    local u = PK().toLine(c.fr1, px, pz)
    local v1 = c.s * c.dv
    -- 1) ligne décalée, d'ici au début du retour
    if u < c.u1 - 0.5 then
        local ax, az = PK().toWorld(c.fr1, u, v1)
        local bx, bz = PK().toWorld(c.fr1, c.u1, v1)
        local m, tx, tz = io:pipeLineClearance(ax, az, bx, bz, c.lead, side)
        if m ~= nil and m < clear - FA.WIDEN_MIN then
            if rebuild(task, c, tx, tz, c.dv + (clear - m),
                string.format("tronc à %.1f m du bout du bras sur la ligne décalée (marge voulue %.1f)", m, clear)) then
                return
            end
        end
    end
    -- 2) retour sur la ligne : vérifié à partir de RETURN_LOOK m avant
    -- [FP Ecart-voie-voisine] la coupe (c.lead m devant le tracteur) mène le retour : regardé dès qu'elle arrive à
    -- RETURN_LOOK m du retour ; libre sur tout le retour + la longueur de la machine, sinon reste sur sa voie
    local root = isRoot(task)
    if u >= c.u1 - FA.RETURN_LOOK - (root and max(0, c.lead or 0) or 0) and u < c.u1 + 0.5 and not c.returnOk then
        local L = c.retLen + (root and machineLen(task) or 0) + FA.RETURN_EXTRA
        local ax, az = PK().toWorld(c.fr1, c.u1, 0)
        local bx, bz = PK().toWorld(c.fr1, c.u1 + L, 0)
        local m, tx, tz, n, seen = io:pipeLineClearance(ax, az, bx, bz, c.lead, side)
        if m ~= nil and m < clear then
            -- tronc sur la ligne d'origine après le retour : décalée jusqu'après lui
            rebuild(task, c, tx, tz, c.dv,
                string.format("tronc à %.1f m du bout du bras sur la ligne après le retour (%d troncs)", m, n or 0))
            return
        end
        if seen ~= nil and seen >= L then
            c.returnOk = true
            log("%s : écart : retour sur la ligne mesuré libre sur %.0f m (%d troncs regardés)", task:name(), L, n or 0)
            return
        end
        if u >= c.u1 - 0.5 then
            -- (19/12, 1.7.2.6 : retour repoussé 4 fois faute de mesure, zigzag, passe finie décalée) rien de mesuré sur
            -- la ligne : retour ; le capteur devant le bras relance un écart si un tronc arrive
            c.returnOk = true
            log("%s : écart : retour sur la ligne (rien de mesuré dessus, regardé %.0f m sur %.0f)", task:name(), seen or 0, L)
        end
    end
end
-- [FP-FIN Ecart-mesure-continue]

-- obstacle vu : écart si possible ; true = pris en charge
-- [FP-DEBUT Ecart-angle-arracheuse]
-- (19/12, 1.7.4.0 Varitron 470 champ 56 : poteau au bord, vu par la boîte du bras « à 1,7 m de l'axe, écart de 4,4 m
-- demandé » pendant tout le nettoyage de l'angle, aucun écart : FA.eligible refuse tout ce qui n'est pas l'état
-- « rang », sans rien dire ; machine contre le poteau)
-- - passes en avant du nettoyage de l'angle (tronçons « angle : ... », outil baissé) : objet fixe sur la bande de la
--   machine (demi-largeur de la machine ou de la coupe + ANGLE_SIDE + ANGLE_OBJ_R) :
--   . passe 1 / passe 2 : la passe s'arrête ANGLE_CLEAR m avant l'objet (il devient le bord de l'angle), le recul qui
--     suit est raccourci d'autant ;
--   . reprise : décalage loin de l'objet (courbes douces au rayon de braquage), puis retour sur la ligne de la reprise
--     une fois la machine passée ; pas la place (bord du champ, obstacle connu, fin trop proche) : comportement
--     habituel, une ligne au journal ;
-- - tout objet fixe vu par le bras (écart demandé) est gardé dans les zones d'obstacles du champ (obstacleZones) :
--   le calcul de l'angle et les chemins de reprise le voient ;
-- - écart demandé mais refusé : la raison est écrite au journal (au plus une ligne toutes les LOG_MS ms).
FA.ANGLE_CLEAR = 1.0     -- m entre l'avant de la machine et l'objet quand une passe d'angle s'arrête devant lui
FA.ANGLE_SIDE = 0.3      -- m laissés sur le côté entre la machine et l'objet
FA.ANGLE_OBJ_R = 0.3     -- m : rayon compté pour l'objet (poteau, tronc)
FA.ANGLE_STEP = 0.25     -- m : pas des points recalculés
FA.ANGLE_LEN = 10        -- m : longueur de la machine si le jeu ne la donne pas
FA.ZONE_R = 0.5          -- m : rayon donné à l'objet gardé en mémoire (marge des zones ajoutée par FieldWorkTaskObstacle)
FA.LOG_MS = 3000         -- ms entre deux lignes de refus
FA.ARM_FRONT = 2.0       -- [FP Ecart-angle-bras] m : décalage fini à ça avant l'objet vu par le bras

local function isAngleLeg(task)
    local leg = task.leg
    return leg ~= nil and leg.virtual and not leg.reverse and leg.mode == "tool" and leg.ref ~= nil
        and type(leg.label) == "string" and string.sub(leg.label, 1, 7) == "angle :"
end

function logEvery(task, key, fmt, ...)
    local now = task.io ~= nil and task.io:now() or 0
    task.faLogAt = task.faLogAt or {}
    if now - (task.faLogAt[key] or -1e9) >= FA.LOG_MS then
        task.faLogAt[key] = now
        log(fmt, ...)
    end
end

-- objet fixe gardé dans les zones d'obstacles du champ (une seule zone par objet)
function FA.remember(task, o)
    if o == nil or o.x == nil or o.z == nil or task.addObstacleZone == nil or task.obstacleZones == nil then
        return
    end
    for _, zn in ipairs(task.obstacleZones) do
        if zn.x ~= nil and (zn.x - o.x) ^ 2 + (zn.z - o.z) ^ 2 < (zn.radius or 1) ^ 2 then
            return
        end
    end
    local ok, z = pcall(task.addObstacleZone, task, { x = o.x, z = o.z, r = FA.ZONE_R })
    if ok and z ~= nil then
        log("%s : objet fixe (%s) gardé en mémoire en (%.1f, %.1f), rayon %.1f m (%d zones)", task:name(), tostring(o.src or o.what),
            o.x, o.z, z.radius or 0, #task.obstacleZones)
    end
end

-- raison d'un refus d'écart (journal)
function FA.whyNot(task, o)
    local leg = task.leg
    if task.fieldAvoid ~= nil then
        return "écart déjà en cours"
    elseif task.fieldAvoidOff == task.idx then
        return "écart déjà refusé sur cette passe"
    elseif task.harvest == nil or task.geo == nil then
        return "pas une récolte"
    elseif task.geo.trailed then
        return "outil traîné"
    elseif o == nil or o.what ~= "devant" then
        return "obstacle pas devant"
    elseif leg == nil then
        return "pas de tronçon"
    elseif leg.virtual then
        return "tronçon hors plan (" .. tostring(leg.label) .. ")"
    elseif leg.reverse then
        return "en recul"
    elseif leg.mode ~= "tool" then
        return "pas un tronçon de travail"
    elseif task.toolCmd ~= "down" then
        return "outil levé"
    elseif task.state ~= "rang" then
        return "état " .. tostring(task.state)
    end
    return "pas d'écart possible"
end

local function onFieldAt(task, x, z)
    local io = task.io
    local op = io ~= nil and io.opts or task.opts or {}
    local contour = op.field or (op.plan ~= nil and op.plan.boundary) or (io ~= nil and io.boundary) or nil
    if FPPlanGeometry ~= nil and FPPlanGeometry.inside ~= nil and type(contour) == "table" and #contour >= 3 then
        return FPPlanGeometry.inside(contour, x, z)
    end
    if io ~= nil and io.onField ~= nil then
        return io:onField(x, z)
    end
    return true
end

local function copyLeg(task, leg, pts, label)
    local nl = task:virtualLeg(pts, leg.reverse, leg.mode, label, leg.speed, true)
    nl.workDown, nl.angleDown, nl.after = leg.workDown, leg.angleDown, leg.after
    return nl
end

-- points réels d'une polyligne (sans le prolongement ajouté au bout)
local function realN(r)
    return r.n >= 2 and r.n - 1 or r.n
end

-- objet fixe vu pendant une passe en avant du nettoyage de l'angle ; true = pris en charge
function FA.angleObstacle(task, o)
    local Fw = F()
    local leg = task.leg
    if Fw == nil or Fw.Ref == nil or o == nil or o.x == nil or o.z == nil then
        return false
    end
    local Ref = Fw.Ref
    local r = leg.ref
    if string.find(leg.label, "(", 1, true) ~= nil then
        logEvery(task, "angleDone", "%s : %s : objet (%s) en (%.1f, %.1f) déjà pris en compte sur ce tronçon", task:name(), tostring(leg.label),
            tostring(o.src or o.what), o.x, o.z)
        return false
    end
    if r.n < 2 then
        return false
    end
    local nR = realN(r)
    local sEnd = r.s[nR]
    local sNow = leg.lastS or 0
    local so, lo = Ref.project(r, o.x, o.z)
    if so == nil or lo == nil then
        return false
    end
    local half = (tonumber(task.geo.width) or 3) / 2
    local W = max(half, FA.BODY_HALF) + FA.ANGLE_SIDE + FA.ANGLE_OBJ_R
    -- [FP-DEBUT Ecart-angle-bras] (20/12, 1.7.5.3 Varitron 470 champ 56 : sortie du coin, arbre à côté du bras sur la
    -- reprise, pas vu par l'écart (hors de la bande de la machine), bras dans l'arbre, machine bloquée) reprise : objet
    -- du côté du bras, à portée du bras + CLEAR : décalage loin de lui de ce qui manque
    local arm = nil
    if (abs(lo) >= W or so > sEnd + W) and leg.label == "angle : reprise" and o.reach ~= nil and o.side ~= nil
        and so >= sNow - 1 and so <= sEnd then
        local d = lo * o.side
        local needA = o.reach + FA.CLEAR - d
        if d > 0 and needA > 0 then
            arm = { d = d, need = needA }
        end
    end
    -- [FP-FIN Ecart-angle-bras]
    if arm == nil and (abs(lo) >= W or so < sNow - 1 or so > sEnd + W) then
        logEvery(task, "angleOff", "%s : %s : objet (%s) en (%.1f, %.1f) hors de la bande de la machine (%.1f m de côté, %.1f m devant la coupe) : rien à faire",
            task:name(), tostring(leg.label), tostring(o.src or o.what), o.x, o.z, lo, so - sNow)
        return false
    end
    local reach = arm ~= nil and FA.ARM_FRONT or math.sqrt(max(0, W * W - lo * lo)) -- l'avant de la machine touche l'objet à so - reach
    if leg.label ~= "angle : reprise" then
        -- passe 1 / passe 2 : arrêt avant l'objet
        local cut = max(sNow, so - reach - FA.ANGLE_CLEAR)
        if cut >= sEnd - 0.05 then
            return false
        end
        local pts = {}
        for i = 1, nR do
            if r.s[i] < cut - Fw.MERGE then
                pts[#pts + 1] = { x = r.x[i], z = r.z[i] }
            end
        end
        local cx, cz = Ref.point(r, cut)
        if #pts == 0 then
            local bx, bz = Ref.point(r, max(0, cut - 0.5))
            pts[1] = { x = bx, z = bz }
        end
        pts[#pts + 1] = { x = cx, z = cz }
        local cutLen = sEnd - cut
        local q = task.queue ~= nil and task.queue[1] or nil
        local recut = false
        if q ~= nil and q.virtual and q.reverse and q.ref ~= nil and q.ref.n >= 2 then
            local rr = q.ref
            local nQ = realN(rr)
            local s0 = min(cutLen, max(0, rr.s[nQ] - 0.5))
            local qx, qz = Ref.point(rr, s0)
            local qp = { { x = qx, z = qz } }
            for i = 1, nQ do
                if rr.s[i] > s0 + Fw.MERGE then
                    qp[#qp + 1] = { x = rr.x[i], z = rr.z[i] }
                end
            end
            if #qp >= 2 then
                task.queue[1] = copyLeg(task, q, qp, q.label)
                recut = true
            end
        end
        local nl = copyLeg(task, leg, pts, leg.label .. " (arrêt avant un objet)")
        task:startLeg(nl)
        log("%s : ÉCART (nettoyage de l'angle) : objet (%s) en (%.1f, %.1f), %.1f m de côté, %.1f m devant la coupe : %s arrêtée %.1f m avant lui (%.1f m en moins)%s",
            task:name(), tostring(o.src or o.what), o.x, o.z, lo, so - sNow, tostring(leg.label), FA.ANGLE_CLEAR, cutLen,
            recut and ", recul suivant raccourci d'autant" or "")
        return true
    end
    -- reprise : décalage loin de l'objet, puis retour sur la ligne
    local side = arm ~= nil and -o.side or (lo >= 0 and -1 or 1)
    local dv = arm ~= nil and (arm.need + 0.05) or (W - abs(lo) + 0.1)
    local Wc = arm ~= nil and (o.reach + FA.CLEAR - 0.05) or (W - 0.05) -- [FP Ecart-angle-bras] distance gardée à l'objet
    local R = (task.geo.profile ~= nil and tonumber(task.geo.profile.turnRadius)) or 6.2
    local L = (task.vehicle ~= nil and task.vehicle.size ~= nil and tonumber(task.vehicle.size.length)) or FA.ANGLE_LEN
    local Lr = max(4, math.pi * math.sqrt(dv * R / 2))
    local a1 = so - reach - FA.ANGLE_CLEAR
    local a0 = a1 - Lr
    local b0 = so + L + FA.ANGLE_CLEAR + FA.ANGLE_OBJ_R
    local b1 = b0 + Lr
    local why = nil
    if dv > FA.DV_MAX then
        why = string.format("décalage de %.1f m trop grand", dv)
    elseif a1 - sNow < 2 then
        why = "objet trop près pour se décaler"
    elseif b1 > sEnd then
        why = "fin de la reprise trop proche"
    end
    local pts = {}
    if why == nil then
        a0 = max(a0, sNow)
        local function w(s)
            if s <= a0 or s >= b1 then
                return 0
            elseif s < a1 then
                return dv * (1 - math.cos(math.pi * (s - a0) / (a1 - a0))) / 2
            elseif s <= b0 then
                return dv
            end
            return dv * (1 + math.cos(math.pi * (s - b0) / (b1 - b0))) / 2
        end
        local s = max(0, sNow - 1)
        while true do
            local px, pz = Ref.point(r, s)
            local tx, tz = Ref.tangent(r, s, 1)
            local lx, lz = Fw.left(tx, tz)
            local off = side * w(s)
            local x, z = px + lx * off, pz + lz * off
            if off ~= 0 then
                if not onFieldAt(task, x, z) then
                    why = string.format("hors du champ en (%.1f, %.1f)", x, z)
                    break
                end
                for _, zn in ipairs(task.obstacleZones or {}) do
                    if zn.x ~= nil and (zn.x - o.x) ^ 2 + (zn.z - o.z) ^ 2 > (zn.radius or 1) ^ 2
                        and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
                        why = string.format("autre obstacle connu en (%.1f, %.1f)", zn.x, zn.z)
                        break
                    end
                end
                if why ~= nil then
                    break
                end
            end
            if s >= so - reach and s <= so + L and (x - o.x) ^ 2 + (z - o.z) ^ 2 < Wc ^ 2 then
                why = "décalage insuffisant dans la courbe"
                break
            end
            pts[#pts + 1] = { x = x, z = z }
            if s >= sEnd then
                break
            end
            s = min(sEnd, s + FA.ANGLE_STEP)
        end
    end
    if why ~= nil or #pts < 2 then
        logEvery(task, "angleNo", "%s : écart (nettoyage de l'angle, reprise) : objet (%s) en (%.1f, %.1f), %.1f m de côté : pas d'écart (%s), comportement habituel",
            task:name(), tostring(o.src or o.what), o.x, o.z, lo, tostring(why or "trop peu de points"))
        return false
    end
    task:startLeg(copyLeg(task, leg, pts, leg.label .. " (écart)"))
    log("%s : ÉCART (nettoyage de l'angle, reprise) : objet (%s) en (%.1f, %.1f), %.1f m de côté, %.1f m devant la coupe : décalage de %.1f m %s sur %.1f m, retour sur la ligne %.1f m après lui",
        task:name(), tostring(o.src or o.what), o.x, o.z, lo, so - sNow, dv, side > 0 and "à gauche" or "à droite", b1 - a0, b1 - so)
    return true
end
-- [FP-FIN Ecart-angle-arracheuse]

-- [FP-DEBUT Ecart-mesure-ligne]
-- (20/12, 1.7.4.7 Varitron 470 champ 56, point 576 : reprise sur place avec la machine à 10° de la ligne ; la boîte du
-- bras, dans l'axe de la machine, a lu l'arbre à 1,7 m de l'axe à 16 m devant au lieu de ~4,5 m de la ligne : écart de
-- 3,7 m au lieu de ~0,6 m) bord intérieur de l'obstacle mesuré de côté par rapport à la ligne du plan à sa hauteur :
-- écart = portée du bras + AHEAD_CLEAR - distance à la ligne (FA.CLEAR remplace ensuite AHEAD_CLEAR, comme avant)
FA.LINE_BACK = 3         -- points du plan regardés avant le point en cours
FA.LINE_AHEAD = 60       -- points du plan regardés après
FA.LINE_MAX = 3.0        -- m : obstacle plus loin que ça de la ligne en long (hors des morceaux regardés) : mesure gardée

-- distance de côté (du côté du bras, positive) de (x, z) à la ligne du plan près du point en cours ; nil si illisible
local function sideToLine(task, x, z, side)
    local wps = task.wps
    if wps == nil or task.idx == nil then
        return nil
    end
    local best, bv = nil, nil
    for k = max(2, task.idx - FA.LINE_BACK), min(#wps, task.idx + FA.LINE_AHEAD) do
        local a, b = wps[k - 1], wps[k]
        if a ~= nil and b ~= nil and not a.reverse and not b.reverse then
            local dx, dz, l = F().norm(b.x - a.x, b.z - a.z)
            if l ~= nil and l > 1e-3 then
                local t = (x - a.x) * dx + (z - a.z) * dz
                local out = t < 0 and -t or (t > l and t - l or 0)
                if out <= FA.LINE_MAX then
                    local lx, lz = F().left(dx, dz)
                    local v = (x - a.x) * lx + (z - a.z) * lz
                    local d = out + abs(v)
                    if best == nil or d < best then
                        best, bv = d, v
                    end
                end
            end
        end
    end
    if bv == nil then
        return nil
    end
    return bv * side
end

-- écart demandé par le bras recalculé sur la ligne du plan
function FA.lineMeasure(task, pa)
    local leg = task.leg
    if pa == nil or pa.edgeX == nil or pa.reach == nil or pa.side == nil or leg == nil or leg.virtual or FieldWorkTaskPipe == nil then
        return
    end
    local d = sideToLine(task, pa.edgeX, pa.edgeZ, pa.side)
    if d == nil or d <= 0 then
        return
    end
    local need = pa.reach + (FieldWorkTaskPipe.AHEAD_CLEAR or 0) - d
    if abs(need - (pa.minDv or 0)) >= 0.2 then
        logEvery(task, "ligne", "%s : bras de vidange : bord de l'obstacle à %.1f m de la ligne du plan (%.1f m de l'axe de la machine) : écart de %.1f m au lieu de %.1f m",
            task:name(), d, pa.lxAxis or -1, max(need, 0), pa.minDv or 0)
    end
    pa.minDv = need
end
-- [FP-FIN Ecart-mesure-ligne]

function FA.onObstacle(task, o)
    -- [FP Ecart-angle-arracheuse] passes en avant du nettoyage de l'angle
    if task.fieldAvoid == nil and task.geo ~= nil and isAngleLeg(task) then
        if o ~= nil and o.what == "devant" and o.x ~= nil then
            return FA.angleObstacle(task, o)
        end
        return false
    end
    if task.fieldAvoid ~= nil or task.fieldAvoidOff == task.idx or not FA.eligible(task, o) then
        return false
    end
    local built, why = FA.build(task, o, nil, nil)
    if built == nil then
        task.fieldAvoidOff = task.idx
        log("%s : obstacle %s en (%.1f, %.1f) sur la passe : pas d'écart (%s)", task:name(), tostring(o.src or o.what), o.x, o.z, tostring(why))
        return false
    end
    task.stats.obstacles = (task.stats.obstacles or 0) + 1
    task.fieldAvoid = built
    task:setState("manoeuvre")
    if o.parts ~= nil then -- [FP Ecart-par-partie]
        log("%s : ÉCART AU CHAMP (%s) : %s, en (%.1f, %.1f) : décalage de %.2f m %s, %s, retour sur la ligne %.1f m après lui au point %d",
            task:name(), o.touch and "contact" or "vu avant de toucher", partText(o.worst), o.worst.o.x, o.worst.o.z, built.dv,
            built.s > 0 and "à gauche" or "à droite", built.back > 0.5 and string.format("recul de %.0f m d'abord", built.back) or "sans recul",
            (o.tail or 0) + FA.PART_TAIL, built.j - 1)
        return true
    end
    log("%s : ÉCART AU CHAMP : obstacle %s en (%.1f, %.1f) au point %d : décalage de %.1f m %s, %s, retour sur la ligne au point %d (bord sondé jusqu'à %.1f m de haut%s)",
        task:name(), tostring(o.what), o.x, o.z, task.idx, built.dv, built.s > 0 and "à gauche" or "à droite",
        built.back > 0.5 and string.format("recul de %.0f m d'abord", built.back) or "sans recul", built.j - 1, built.high or 0,
        built.more ~= nil and ", autre obstacle plus loin : reste décalée jusqu'après lui" or "")
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes de FieldWorkTask (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil then
    FA.baseOnObstacle = FieldWorkTask.onObstacle
    function FieldWorkTask:onObstacle(o)
        -- [FP-DEBUT Ecart-par-partie] machine bloquée : obstacle à la place de l'objet touché, pas devant la coupe
        if o ~= nil and o.what == "bloqué" and self.fieldAvoid == nil and self.geo ~= nil then
            local okT, req, hit = pcall(FA.partsTouch, self)
            if not okT then
                log("%s : écart par partie : erreur %s", self:name(), tostring(req))
            elseif hit ~= nil then
                log("%s : bloquée : le capteur %s touche %s en (%.1f, %.1f) : obstacle placé là, pas devant la coupe", self:name(),
                    tostring(hit.part), tostring(hit.what or "un objet"), hit.x, hit.z)
                o = req or { x = hit.x, z = hit.z, r = 0.5, what = "bloqué" }
                self.fieldAvoidOff = nil
            end
        end
        -- [FP-FIN Ecart-par-partie]
        local ok, taken = pcall(FA.onObstacle, self, o)
        if ok and taken then
            return
        end
        if not ok then
            log("%s : écart au champ : erreur %s", tostring(self.name ~= nil and self:name() or "?"), tostring(taken))
            self.fieldAvoid = nil
        end
        FA.baseOnObstacle(self, o)
    end

    local baseUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt)
        if self.geo ~= nil and self.io ~= nil and self.longFront ~= nil and self:longFront() then
            pcall(FA.trail, self) -- [FP Ecart-par-partie]
        end
        if not self.aborted and self.fieldAvoid ~= nil and self.geo ~= nil and self.io ~= nil and FA.update(self, dt) then
            return
        end
        -- [FP-DEBUT Ecart-par-partie] une partie de la machine va toucher un objet : écart avant (2 lectures de suite)
        if not self.aborted and self.fieldAvoid == nil and self.geo ~= nil and self.io ~= nil and self.fieldAvoidOff ~= self.idx
            and self.longFront ~= nil and self:longFront() and FA.eligible(self, FA.FRONT_OBJ) then
            local now = self.io:now()
            if (self.stuck or 0) >= FA.PART_STUCK_MS and now - (self.faStuckAt or -1e9) >= FA.PART_STUCK_MS then
                self.faStuckAt = now
                local ok, req = pcall(FA.partsTouch, self)
                if ok and req ~= nil then
                    self.stuck = 0
                    self:onObstacle({ x = req.x, z = req.z, r = req.r, what = "bloqué" })
                    return
                end
            end
            if now - (self.faPartAt or -1e9) >= FA.PART_MS then
                self.faPartAt = now
                local ok, req = pcall(FA.partsLook, self)
                if not ok then
                    logEvery(self, "partErr", "%s : écart par partie : erreur %s", self:name(), tostring(req))
                    req = nil
                end
                local prev = self.faPartReq
                self.faPartReq = req
                if req ~= nil and prev ~= nil and abs(prev.minDv - req.minDv) <= FA.CONFIRM_DIFF then
                    self.faPartReq = nil
                    local ok2, taken = pcall(FA.onObstacle, self, req)
                    if not ok2 then
                        logEvery(self, "partErr", "%s : écart par partie : erreur %s", self:name(), tostring(taken))
                        self.fieldAvoid = nil
                    elseif taken then
                        return
                    end
                end
            end
        end
        -- [FP-FIN Ecart-par-partie]
        -- [FP Bras-vidange-ecart] obstacle vu devant le bras de vidange : écart demandé
        local pa = self.io ~= nil and self.io.pipeAhead or nil
        if pa ~= nil and self.geo ~= nil and FA.armSaw(self, pa) then -- [FP Ecart-par-partie] bras relevé
            self.io.pipeAhead, pa = nil, nil
        end
        if pa ~= nil then
            self.io.pipeAhead = nil
            pcall(FA.lineMeasure, self, pa) -- [FP Ecart-mesure-ligne]
            -- (19/12) marge FA.CLEAR au lieu de celle du capteur ; plus besoin d'écart : rien
            if pa.minDv ~= nil and FieldWorkTaskPipe ~= nil and FieldWorkTaskPipe.AHEAD_CLEAR ~= nil then
                pa.minDv = pa.minDv - (FieldWorkTaskPipe.AHEAD_CLEAR - FA.CLEAR)
            end
            if pa.minDv ~= nil and pa.minDv <= 0 then
                pa = nil
            end
        end
        if pa ~= nil then
            -- [FP Ecart-mesure-continue] écart lancé sur 2 mesures proches, jamais sur une seule
            local confirmed = false
            local prev = self.fieldAvoidPa
            if prev ~= nil and pa.t - prev.t <= FA.CONFIRM_MS and abs((pa.minDv or 0) - (prev.minDv or 0)) <= FA.CONFIRM_DIFF then
                confirmed = true
                pa.minDv = max(pa.minDv or 0, prev.minDv or 0)
            end
            self.fieldAvoidPa = pa
            if confirmed and not self.aborted and self.fieldAvoid == nil and self.geo ~= nil and self.io:now() - (pa.t or 0) < 1000 then
                self.fieldAvoidPa = nil
                pcall(FA.remember, self, pa) -- [FP Ecart-angle-arracheuse]
                local angle = isAngleLeg(self)
                local ok, taken = pcall(FA.onObstacle, self, pa)
                if not ok then
                    log("%s : écart au champ (bras de vidange) : erreur %s", tostring(self.name ~= nil and self:name() or "?"), tostring(taken))
                    self.fieldAvoid = nil
                elseif taken then
                    return
                elseif not angle then
                    -- [FP Ecart-angle-arracheuse] refus écrit au journal
                    logEvery(self, "refus", "%s : écart demandé par le %s (%.1f m) refusé : %s", self:name(), tostring(pa.src), pa.minDv or 0,
                        FA.whyNot(self, pa))
                end
            end
        end
        baseUpdate(self, dt)
    end

    local baseInfo = FieldWorkTask.getInfoText
    function FieldWorkTask:getInfoText()
        if self.fieldAvoid ~= nil then
            return "Écart d'un obstacle"
        end
        return baseInfo(self)
    end
end

return FA
