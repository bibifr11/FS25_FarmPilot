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
    local s = base ~= nil and base.s or insideSide(task, fr, max(uo, 0))
    if s == nil then
        return nil, "côté intérieur du champ inconnu"
    end
    local R = PK().turnRadius(task)
    local u1 = uo + r + FA.PASS_EXTRA                 -- tracteur : retour sur la ligne à partir d'ici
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
    for _, dv in ipairs(FA.DV) do
        if dv >= (minDv or 0) - 1e-6 then
            local v1 = s * dv
            local T = PK().shiftLength(abs(v1 - v0), R)
            local Tr = PK().shiftLength(dv, R)
            local uEnd = uo - r - FA.HEADER_MARGIN - fh      -- tracteur : S fini ici
            local uB = min(0, uEnd - T)                       -- départ du S (recul si < 0)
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
    runStep(task, c, dt)
    return true
end

-- obstacle vu : écart si possible ; true = pris en charge
function FA.onObstacle(task, o)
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
