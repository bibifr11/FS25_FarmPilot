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

local abs, max, min, ceil = math.abs, math.max, math.min, math.ceil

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
            local j = rejoinIndex(task, fr, k, u1 + Tr + FA.TAIL, line)
            if -uB > FA.BACK_MAX then
                why = string.format("recul de %.0f m nécessaire pour le S (au plus %d)", -uB, FA.BACK_MAX)
            elseif j == nil then
                why = "fin de la passe trop proche pour revenir sur la ligne"
            else
                -- bande de coupe décalée (bord extérieur + marge) : sur le champ ou sa bordure, sans obstacle fixe
                local half = W / 2 + FA.EDGE_MARGIN
                local okBand, r1 = PS().area(task, strip(fr, uB + T, u1, const(v1), line), half, { border = true })
                local okBack, r2 = true, nil
                if uB < -0.5 then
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
                    if uB < -0.5 then
                        steps[#steps + 1] = { op = "raise" }
                        steps[#steps + 1] = { op = "drive", reverse = true, label = string.format("recul de %.0f m avant l'écart", -uB),
                            pts = PK().linePoints(fr, 0, uB, v0, v0, 0, 0) }
                    end
                    steps[#steps + 1] = { op = "lower" }
                    local go = PK().linePoints(fr, uB, u1, v0, v1, uB, T)
                    local back = PK().linePoints(fr, u1, u1 + Tr + FA.TAIL, v1, 0, u1, Tr)
                    for i = 2, #back do
                        go[#go + 1] = back[i]
                    end
                    bendPts(line, fr, go)
                    steps[#steps + 1] = { op = "drive", reverse = false, harvest = true, forward = true,
                        label = string.format("écart de %.1f m", dv), pts = go }
                    return { steps = steps, i = 1, dv = dv, s = s, fr = fr0, k = k, j = j, o = o, back = -uB, more = uMore,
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
    local ok, err = pcall(FA.measure, task, c)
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

local function logEvery(task, key, fmt, ...)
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
        log("%s : obstacle %s en (%.1f, %.1f) sur la passe : pas d'écart (%s)", task:name(), tostring(o.what), o.x, o.z, tostring(why))
        return false
    end
    task.stats.obstacles = (task.stats.obstacles or 0) + 1
    task.fieldAvoid = built
    task:setState("manoeuvre")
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
        if not self.aborted and self.fieldAvoid ~= nil and self.geo ~= nil and self.io ~= nil and FA.update(self, dt) then
            return
        end
        -- [FP Bras-vidange-ecart] obstacle vu devant le bras de vidange : écart demandé
        local pa = self.io ~= nil and self.io.pipeAhead or nil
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
