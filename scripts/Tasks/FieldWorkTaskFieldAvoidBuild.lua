-- [morceau] Build : tracé de l'écart et retour dans la ligne. Suite de FieldWorkTaskFieldAvoid.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskFieldAvoid -- [morceau]
local FA, log, F, PK, PS, insideSide = fpp.FA, fpp.log, fpp.F, fpp.PK, fpp.PS, fpp.insideSide -- [morceau]
local passLine, onLine, partConflicts, groundFree, partText, trailBack = fpp.passLine, fpp.onLine, fpp.partConflicts, fpp.groundFree, fpp.partText, fpp.trailBack -- [morceau]
local abs, max, min, ceil, sqrt = math.abs, math.max, math.min, math.ceil, math.sqrt -- [morceau]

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
FA.PART_S_K = 1.1        -- S sans recul : au moins ce rayon x le rayon de braquage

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
    local rest = o.parts ~= nil and FA.rest(task) or 0 -- [FP Ecart-partout] outil déporté : la ligne du tracteur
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
            local v1 = rest + s * dv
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
            if o.parts ~= nil and uB < -0.5 and task.geo.trailed then
                why = "objet trop près pour se décaler sans reculer (outil traîné)" -- [FP Ecart-partout]
            elseif -uB > FA.BACK_MAX then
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
                    local back = PK().linePoints(fr, u1, u1 + Tr + FA.TAIL, v1, rest, u1, Tr)
                    for i = 2, #back do
                        go[#go + 1] = back[i]
                    end
                    bendPts(line, fr, go)
                    steps[#steps + 1] = { op = "drive", reverse = false, harvest = true, forward = true,
                        label = string.format("écart de %.1f m", dv), pts = go }
                    return { steps = steps, i = 1, dv = dv, s = s, rest = rest, fr = fr0, k = k, j = j, o = o, back = -uB, more = uMore,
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
