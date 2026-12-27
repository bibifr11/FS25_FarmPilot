-- [morceau] Choose : choix de l'andain suivant. Suite de WindrowBaleTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowBaleTask = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowBaleTask -- [morceau]
local log, callOf, clamp, dist2, signedAngle, rightOf = fpp.log, fpp.callOf, fpp.clamp, fpp.dist2, fpp.signedAngle, fpp.rightOf -- [morceau]
local sideOf, Ref, endName, oriented, entryDir = fpp.sideOf, fpp.Ref, fpp.endName, fpp.oriented, fpp.entryDir -- [morceau]

-- ligne suivie par le pick-up : pre m droits avant le bout (ligne d'approche), puis l'andain (1 point par mètre) ;
-- (19/11) la même au choix (contrôle de la trajectoire prévue) et au début du suivi
local function lineRef(line, pre)
    local ref = Ref.new()
    local k = math.ceil(pre)
    while k >= 1 do
        Ref.add(ref, line.ex - line.dx * k, line.ez - line.dz * k)
        k = k - 1
    end
    Ref.add(ref, line.ex, line.ez)
    ref.sE = ref.s[ref.n]
    Ref.addResampled(ref, line.pts, 1)
    -- (17/11) dernier point à moins de 0,5 m de l'avant-dernier : celui-ci enlevé (les points sont décalés chacun sur
    -- sa normale : un segment si court donnerait un faux sens au prolongement après le bout)
    if ref.n >= 3 and ref.s[ref.n] - ref.s[ref.n - 1] < 0.5 and ref.s[ref.n - 1] > ref.sE + 0.5 then
        ref.x[ref.n - 1], ref.z[ref.n - 1] = ref.x[ref.n], ref.z[ref.n]
        ref.x[ref.n], ref.z[ref.n], ref.s[ref.n] = nil, nil, nil
        ref.n = ref.n - 1
        Ref.recompute(ref, ref.n)
    end
    return ref
end

-- longueur droite voulue avant que le pick-up arrive au bout : presse en biais de asin(timon / rayon) au sortir du
-- virage, écart résorbé sur la longueur du timon
function ADWindrowBaleTask:straightNeed()
    local geo = self.geo
    if geo.rigid or geo.tow <= 0 then
        return ADWindrowBaleTask.APPROACH_MIN
    end
    local a0 = math.deg(math.asin(clamp(geo.tow / math.max(geo.rho, 0.1), 0, 1)))
    local need = geo.tow * math.log(math.max(1, a0 / ADWindrowBaleTask.STRAIGHT_ANGLE))
    return clamp(need, ADWindrowBaleTask.APPROACH_MIN, ADWindrowBaleTask.APPROACH_MAX)
end

-- premiers mètres de l'andain relus (ADWindrowScan.centerOffset) : bout et sens d'entrée pris sur le vrai milieu de
-- l'andain, pas seulement sur le balayage ; renvoie les points (1 par mètre) corrigés
function ADWindrowBaleTask:correctedEntry(pts)
    local ref = Ref.new()
    Ref.addResampled(ref, pts, 1)
    if ref.n < 2 then
        return pts, 0
    end
    local fixed = 0
    local s = 0
    while s <= math.min(ADWindrowBaleTask.ENTRY_PROBE_LENGTH, ref.s[ref.n]) do
        local ox, oz = Ref.point(ref, s)
        local ux, uz = Ref.tangent(ref, s)
        local ok, off = callOf("ADWindrowScan", "centerOffset", ox, oz, ux, uz, self.fillTypes, ADWindrowBaleTask.PROBE_HALF_SPAN)
        if ok and type(off) == "number" then
            Ref.shift(ref, s, clamp(off, -ADWindrowBaleTask.PROBE_MAX_SHIFT, ADWindrowBaleTask.PROBE_MAX_SHIFT))
            fixed = math.max(fixed, math.abs(off))
        end
        s = s + 1
    end
    local out = {}
    for i = 1, ref.n do
        out[i] = { x = ref.x[i], z = ref.z[i] }
    end
    return out, fixed
end

-- ligne d'approche du bout e de l'andain : { row, e, pts, ex, ez (bout), dx, dz, p0x, p0z (tracteur au droit du
-- bout), back, ax, az (début), dist } ; nil et la raison si ce bout ne va pas
function ADWindrowBaleTask:makeLine(row, e)
    local geo = self.geo
    local pts, fixed = self:correctedEntry(oriented(row, e))
    local ex, ez = pts[1].x, pts[1].z
    local dx, dz = entryDir(pts)
    local sx, sz = sideOf(geo.hand, dx, dz)
    local line = { row = row, e = e, pts = pts, ex = ex, ez = ez, dx = dx, dz = dz, fixed = fixed }
    line.p0x, line.p0z = ex - sx * geo.gx, ez - sz * geo.gx
    local want = math.max(ADWindrowBaleTask.BACK_MIN, self:straightNeed() - geo.behind + ADWindrowBaleTask.SETTLE)
    if row.backCap ~= nil and row.backCap[e] ~= nil then
        want = math.min(want, row.backCap[e])
    end
    -- (19/11) trajectoire prévue (la même que pendant le suivi) : ligne d'approche la plus longue permise ; l'entrée
    -- elle-même ne va pas : bout refusé sans y aller
    local maxBack, lineWhy, qBad = self:lineProblem(line, want)
    line.clearFrom = qBad
    if maxBack < ADWindrowBaleTask.BACK_MIN - 0.01 then
        return nil, string.format("en arrivant, %s (trajectoire prévue, pick-up %s)", tostring(lineWhy),
            qBad >= 0 and string.format("à %.0f m dans l'andain", qBad) or string.format("à %.0f m avant le bout", -qBad))
    end
    local why = nil
    -- (18/11) champ strict : une passe (herbe du bord jusqu'à EDGE_GRASS m, tracteur et presse avec leurs demi-largeurs)
    for pass = 1, self.strict and 1 or 2 do
        local margin = pass == 2
        local back = want
        while back >= ADWindrowBaleTask.BACK_MIN - 0.01 do
            local ax, az = line.p0x - dx * back, line.p0z - dz * back
            local ok = true
            if back > maxBack + 1e-6 then
                -- (19/11) herbe du bord (strict) ou objet fixe sur la trajectoire prévue avant le début de cette ligne
                ok = false
                why = string.format("ligne d'approche : %s (trajectoire prévue, pick-up à %.0f m avant le bout)", tostring(lineWhy), -qBad)
            elseif not self.strict then
                -- début de ligne et ligne (tous les 2 m) sur le champ, pick-up compris
                local k = 0
                while k <= back do
                    if not self:pointAllowed(line.p0x - dx * (back - k), line.p0z - dz * (back - k), margin) then
                        ok = false
                        why = margin and "début de la ligne d'approche hors du champ (même au bord)" or "début de la ligne d'approche hors du champ"
                        break
                    end
                    k = k + 2
                end
            end
            if ok then
                -- pas de balle sur la ligne, du début (presse comprise) jusqu'à 3 m dans l'andain
                local bx0, bz0 = ax - dx * (geo.behind + geo.length), az - dz * (geo.behind + geo.length)
                local bale = self:baleInCorridor(bx0, bz0, ex + dx * 3, ez + dz * 3, math.max(geo.halfWidth, geo.balerHalfWidth))
                if bale ~= nil then
                    why = string.format("balle posée sur la ligne d'approche (%.0f, %.0f)", bale.x, bale.z)
                    -- balle derrière le début : ligne plus courte, peut-être
                else
                    line.back = back
                    line.ax, line.az = ax, az
                    line.margin = margin
                    line.short = back < want - 0.01
                    return line
                end
            end
            back = back - ADWindrowBaleTask.BACK_STEP
        end
    end
    return nil, why
end

-- (19/11) au choix, la trajectoire prévue (predictedPose / poseProblem, comme edgeAheadProblem pendant le suivi :
-- tracteur devant le pick-up, presse traînée, herbe du bord en strict, objets fixes) du pick-up au début de la ligne
-- d'approche la plus longue (want m) jusqu'à EDGE_LOOK m dans l'andain (au plus son bout + END_MARGIN) ; plus loin
-- derrière si le pick-up est déjà dans l'axe, derrière (tout droit, approche directe). Parcourue depuis l'andain vers
-- l'arrière, arrêt au premier point qui ne va pas. Renvoie la ligne d'approche la plus longue permise (math.huge si
-- tout va ; moins de BACK_MIN : l'entrée ne va pas), la raison et l'abscisse du pick-up là (depuis le bout) ;
-- line.checkFrom : abscisse du début du contrôle
function ADWindrowBaleTask:lineProblem(line, want)
    local geo = self.geo
    local step = ADWindrowBaleTask.LINE_CHECK_STEP
    local from = -(want + geo.behind)
    local px, _, pz = self:pickupPosition()
    local alongP = (px - line.ex) * line.dx + (pz - line.ez) * line.dz
    local sx, sz = rightOf(line.dx, line.dz)
    local lateral = math.abs((px - line.ex) * sx + (pz - line.ez) * sz)
    if alongP < from and lateral <= ADWindrowBaleTask.DIRECT_LATERAL then
        from = math.max(alongP, from - ADWindrowBaleTask.AHEAD_DIST)
    end
    line.checkFrom = from
    local ref = lineRef(line, -from + ADWindrowBaleTask.REF_EXTRA)
    local q = math.min(ADWindrowBaleTask.EDGE_LOOK, ref.s[ref.n] - ref.sE + ADWindrowBaleTask.END_MARGIN)
    while q >= from - 1e-6 do
        local why = self:poseProblem(self:predictedPose(ref.sE + q, ref))
        if why ~= nil then
            -- poses jusqu'à q jamais prises si le pick-up part après q (tracteur au début de la ligne : behind m devant)
            return -q - geo.behind - step, why, q
        end
        q = q - step
    end
    return math.huge, nil, nil
end

-- andains à faire : (17/11) d'abord celui qui continue tout droit devant (bout à moins de AHEAD_DIST m de
-- l'attelage, devant le pick-up, à moins de AHEAD_LATERAL m de l'axe du tracteur, andain qui part dans le même sens à
-- AHEAD_ANGLE° près), puis les autres du plus proche de l'attelage au plus loin, un demi-tour (UTURN_ANGLE) compté
-- UTURN_COST m de plus. Deuxième valeur : le bout le plus proche (journal). (19/11) Bouts reportés (chemin trop long,
-- chemin refusé) à la fin ; petits andains (moins de SMALL_ROW m) seulement quand il ne reste plus d'andain plus long
-- (troisième valeur : nombre de petits andains gardés pour la fin)
function ADWindrowBaleTask:candidates()
    local hx, hz = self:hitchPoint()
    local tx, _, tz, dx, dz = self:tractorPose()
    local px, _, pz = self:pickupPosition()
    local sx, sz = rightOf(dx, dz)
    local list = {}
    local nearest = nil
    local longLeft, smallKept = false, 0
    for _, row in ipairs(self.rows) do
        if row.state == "todo" and row.length >= ADWindrowBaleTask.SMALL_ROW then
            longLeft = true
        end
    end
    for _, row in ipairs(self.rows) do
        if row.state == "todo" and row.closed and row.tries[1] == 0 and row.tries[2] == 0 and row.why[1] == nil and row.why[2] == nil then
            self:cutLoop(row, hx, hz)
        end
        if row.state == "todo" and longLeft and row.length < ADWindrowBaleTask.SMALL_ROW then
            smallKept = smallKept + 1
        elseif row.state == "todo" then
            for e = 1, 2 do
                if row.tries[e] < ADWindrowBaleTask.MAX_END_TRIES and row.why[e] == nil then
                    local p = e == 1 and row.points[1] or row.points[#row.points]
                    local c = { row = row, e = e, dist = dist2(p.x, p.z, hx, hz), later = row.later ~= nil and row.later[e] == true }
                    local ux, uz = entryDir(oriented(row, e))
                    c.turn = signedAngle(dx, dz, ux, uz)
                    c.uTurn = math.abs(c.turn) >= ADWindrowBaleTask.UTURN_ANGLE
                    c.along = (p.x - px) * dx + (p.z - pz) * dz
                    c.lateral = math.abs((p.x - tx) * sx + (p.z - tz) * sz)
                    c.ahead = c.dist <= ADWindrowBaleTask.AHEAD_DIST and c.along >= ADWindrowBaleTask.AHEAD_MIN
                        and c.lateral <= ADWindrowBaleTask.AHEAD_LATERAL and math.abs(c.turn) <= ADWindrowBaleTask.AHEAD_ANGLE
                    c.cost = c.dist + ((c.uTurn and not c.ahead) and ADWindrowBaleTask.UTURN_COST or 0)
                    list[#list + 1] = c
                    if nearest == nil or c.dist < nearest.dist - 0.01 then
                        nearest = c
                    end
                end
            end
        end
    end
    table.sort(list, function(a, b)
        if a.later ~= b.later then
            return not a.later
        end
        if a.ahead ~= b.ahead then
            return a.ahead
        end
        if math.abs(a.cost - b.cost) > 0.01 then
            return a.cost < b.cost
        end
        if math.abs(a.dist - b.dist) > 0.01 then
            return a.dist < b.dist
        end
        return a.row.index < b.row.index
    end)
    return list, nearest, smallKept
end

-- (19/11) longueur de la plus courte des 6 courbes de Dubins du tracteur au début de la ligne, au rayon de l'ensemble,
-- sans contrôle (estimation du trajet) ; nil sans module Dubins
function ADWindrowBaleTask:dubinsLength(line)
    if ADDubins == nil or ADDubins.dubins_path == nil then
        return nil
    end
    local tx, _, tz, hx, hz = self:tractorPose()
    local rho = self.geo.rho
    local q0 = { tx, -tz, math.atan2(-hz, hx) }
    local q1 = { line.ax, -line.az, math.atan2(-line.dz, line.dx) }
    local best = nil
    for word = 1, 6 do
        local d = ADDubins:new()
        local path = { qi = {}, param = {} }
        local ok, res = FarmPilotCall(d.dubins_path, d, path, q0, q1, rho, word)
        if ok and res == ADDubins.EDUBOK and path.param[3] ~= nil then
            local len = (path.param[1] + path.param[2] + path.param[3]) * rho
            if best == nil or len < best then
                best = len
            end
        end
    end
    return best
end

-- (19/11) trajet estimé jusqu'au bout, sans le chercheur de chemin : tout droit si l'ensemble est déjà dans l'axe ou
-- si l'andain continue devant (approche directe) ; sinon courbe la plus courte jusqu'au début de la ligne + ligne
-- d'approche (du début de la ligne au pick-up au bout). c.ref : distance du bout pour PATH_FACTOR (le long de cette
-- courbe, au moins à vol d'oiseau)
function ADWindrowBaleTask:estimate(c)
    local line, geo = c.line, self.geo
    local px, _, pz = self:pickupPosition()
    local alongP = (px - line.ex) * line.dx + (pz - line.ez) * line.dz
    if self:directChecked(line) and (self:isOnLine(line, c.ahead and ADWindrowBaleTask.AHEAD_MIN or nil) or (c.ahead and self:directShape(line))) then
        c.straight, c.curve, c.approach = true, 0, math.max(0, -alongP)
    else
        local len = self:dubinsLength(line)
        if len == nil then
            local tx, _, tz = self:tractorPose()
            len = dist2(tx, tz, line.ax, line.az) + (c.uTurn and ADWindrowBaleTask.UTURN_COST or 0)
        end
        c.straight, c.curve, c.approach = false, len, line.back + geo.behind
    end
    c.est = c.curve + c.approach
    c.ref = math.max(c.dist, c.curve)
end

-- (19/11) bout reporté à la fin du classement jusqu'au prochain andain fini (chemin trop long ou refusé)
function ADWindrowBaleTask:deferEnd(row, e)
    row.later = row.later or {}
    row.later[e] = true
end

-- (17/11) pourquoi ce bout (journal) ; (19/11) classement avant l'estimation du trajet
local function choiceWhy(c, nearest)
    local why
    if c.ahead then
        why = string.format("suite tout droit devant (bout à %.0f m devant le pick-up, %.1f m de l'axe du tracteur, sens %+.0f°)", c.along, c.lateral, c.turn or 0)
    elseif c.uTurn then
        why = string.format("classé avec le demi-tour compté %.0f m de plus (%.0f m)", ADWindrowBaleTask.UTURN_COST, c.cost)
    else
        why = string.format("classé à %.0f m", c.cost)
    end
    if nearest ~= nil and nearest ~= c then
        why = why .. string.format(" ; préféré à l'andain %s, bout %s à %.0f m%s", tostring(nearest.row.id), nearest.e == 1 and "début" or "fin", nearest.dist,
            nearest.uTurn and string.format(" mais demi-tour (%+.0f°)", nearest.turn or 0) or "")
    end
    return why
end

-- un bout ne va pas : raison gardée ; les deux bouts : andain laissé
function ADWindrowBaleTask:dropEnd(row, e, why)
    row.why[e] = why
    log("%s : andain %s, bout %s laissé : %s", self:name(), tostring(row.id), endName(e), tostring(why))
    local other = 3 - e
    if row.why[other] ~= nil or row.tries[other] >= ADWindrowBaleTask.MAX_END_TRIES then
        row.state = "left"
        log("%s : andain %s (%.0f m) laissé : aucun bout faisable (%s / %s)", self:name(), tostring(row.id), row.length,
            tostring(row.why[1] or "essais épuisés"), tostring(row.why[2] or "essais épuisés"))
    end
end

-- un essai de plus sur ce bout (chemin introuvable, bloqué) ; au bout de MAX_END_TRIES : bout laissé
function ADWindrowBaleTask:failEnd(row, e, why)
    row.tries[e] = row.tries[e] + 1
    if row.tries[e] >= ADWindrowBaleTask.MAX_END_TRIES then
        self:dropEnd(row, e, why)
    else
        log("%s : andain %s, bout %s : %s, nouvel essai", self:name(), tostring(row.id), endName(e), tostring(why))
    end
end

function ADWindrowBaleTask:counts()
    local total, done, pending = 0, 0, 0
    for _, row in ipairs(self.rows) do
        total = total + 1
        if row.state == "done" then
            done = done + 1
        elseif row.state == "todo" then
            pending = pending + 1
        end
    end
    return total, done, pending
end

-- andain suivant : (19/11) parmi les CHOICE_TOP bouts les mieux classés qui ont une ligne d'approche, le trajet estimé
-- le plus court
function ADWindrowBaleTask:updateChoose(dt)
    self:holdVehicle(dt)
    if self.geo == nil then
        local okG, geo = FarmPilotCall(self.measureGeometry, self)
        self.geo = okG and geo or nil
        if self.geo == nil then
            log("%s : géométrie de la presse illisible : arrêt", self:name())
            self:finish("blocked")
            return
        end
    end
    self.geo.rho = self:turnRadius()
    self.strict = self:isStrict()
    -- (18/11) arrivé à côté du champ (chemin, herbe de la parcelle) : il entre d'abord tout droit, puis il calcule
    if self:tryEnterStraight() then
        return
    end
    if self:backIntoField() then
        return
    end
    local list, nearest, smallKept = self:candidates()
    local picked = {}
    for _, c in ipairs(list) do
        local line, why = self:makeLine(c.row, c.e)
        if line == nil then
            self:dropEnd(c.row, c.e, why)
        else
            line.ahead = c.ahead
            c.line = line
            c.rank = #picked + 1
            self:estimate(c)
            picked[#picked + 1] = c
            if #picked >= ADWindrowBaleTask.CHOICE_TOP then
                break
            end
        end
    end
    if #picked > 0 then
        self:pick(picked, nearest, smallKept)
        return
    end
    -- (19/11) andains plus longs tous laissés : les petits au prochain choix
    if smallKept > 0 then
        log("%s : plus d'andain de %.0f m ou plus faisable : les %d petit(s) andain(s) maintenant", self:name(), ADWindrowBaleTask.SMALL_ROW, smallKept)
        return
    end
    -- (18/11) andains laissés faute de trajet (chercheur, courbe) : recul tout droit sur sa trace si la place est libre,
    -- puis ils sont repris depuis là
    if self:retryAfterBackout() then
        return
    end
    -- aucun bout retenu : ce qui reste à faire est laissé
    for _, row in ipairs(self.rows) do
        if row.state == "todo" then
            row.state = "left"
        end
    end
    local total, done = self:counts()
    local left = total - done
    if left == 0 and self:wantRescan() then
        return
    end
    if left > 0 then
        local names = {}
        for _, row in ipairs(self.rows) do
            if row.state == "left" then
                names[#names + 1] = string.format("%s (%s / %s)", tostring(row.id), tostring(row.why[1] or "essais épuisés"), tostring(row.why[2] or "essais épuisés"))
            end
        end
        -- rien pressé par cette tâche : bloqué ; sinon le champ est fini autant qu'il peut l'être (reste au journal) ;
        -- (19/11) petits andains laissés exprès (trajet de plus de SMALL_MAX_TRIP m) : pas un blocage
        local blocking = 0
        for _, row in ipairs(self.rows) do
            if row.state == "left" and not row.smallSkip then
                blocking = blocking + 1
            end
        end
        if self.doneCount == 0 and blocking > 0 then
            log("%s : plus rien de faisable, %d andain(s) laissé(s) : %s ; bloqué", self:name(), left, table.concat(names, " ; "))
            self:finish("blocked")
        else
            log("%s : plus rien de faisable, %d andain(s) laissé(s) : %s ; %d fait(s), fin du champ", self:name(), left, table.concat(names, " ; "), self.doneCount)
            self:finish("done")
        end
        return
    end
    self:finish("done")
end

-- (19/11) choix parmi les bouts retenus (au plus CHOICE_TOP, dans l'ordre du classement) : bouts reportés à la fin,
-- puis le trajet estimé le plus court ; petits andains : ceux à plus de SMALL_MAX_TRIP m de trajet estimé attendent
-- (un autre plus près d'abord), laissés si tous le sont ; journal : les candidats, leur estimation, la raison
function ADWindrowBaleTask:pick(picked, nearest, smallKept)
    table.sort(picked, function(a, b)
        if a.later ~= b.later then
            return not a.later
        end
        if math.abs(a.est - b.est) > 0.01 then
            return a.est < b.est
        end
        return a.rank < b.rank
    end)
    local function describe(c)
        local how = c.straight and string.format("tout droit %.0f m", c.est)
            or string.format("courbe %.0f m + approche %.0f m = %.0f m", c.curve, c.approach, c.est)
        return string.format("andain %s (%.0f m) bout %s à %.0f m : %s%s", tostring(c.row.id), c.row.length, endName(c.e), c.dist, how,
            c.later and ", reporté" or "")
    end
    local parts = {}
    for i, c in ipairs(picked) do
        parts[#parts + 1] = string.format("%d) %s", i, describe(c))
    end
    local small = picked[1].row.length < ADWindrowBaleTask.SMALL_ROW
    log("%s : choix parmi %d bout(s)%s : %s", self:name(), #picked, small and " (petits andains : les plus longs sont finis)" or "", table.concat(parts, " ; "))
    if small then
        local near = {}
        for _, c in ipairs(picked) do
            if c.est <= ADWindrowBaleTask.SMALL_MAX_TRIP then
                near[#near + 1] = c
            end
        end
        if #near == 0 then
            local c = picked[1]
            log("%s : petit andain %s, bout %s : trajet estimé %.0f m, plus de %.0f m (le plus court des %d) : bout laissé", self:name(), tostring(c.row.id),
                endName(c.e), c.est, ADWindrowBaleTask.SMALL_MAX_TRIP, #picked)
            c.row.smallSkip = true
            self:dropEnd(c.row, c.e, string.format("petit andain, trajet estimé %.0f m, plus de %.0f m", c.est, ADWindrowBaleTask.SMALL_MAX_TRIP))
            return
        end
        picked = near
    end
    local c = picked[1]
    local others = 0
    for i = 2, #picked do
        if not picked[i].later then
            others = others + 1
        end
    end
    local reason
    if #picked == 1 then
        reason = "seul bout retenu"
    elseif c.later then
        reason = "tous reportés : le trajet estimé le plus court"
    else
        reason = "trajet estimé le plus court"
    end
    if #picked < #parts then
        reason = reason .. string.format(", %d petit(s) bout(s) à plus de %.0f m attendent", #parts - #picked, ADWindrowBaleTask.SMALL_MAX_TRIP)
    end
    if smallKept > 0 then
        reason = reason .. string.format(" ; %d petit(s) andain(s) de moins de %.0f m gardé(s) pour la fin", smallKept, ADWindrowBaleTask.SMALL_ROW)
    end
    log("%s : -> andain %s, bout %s : %s (%.0f m)", self:name(), tostring(c.row.id), endName(c.e), reason, c.est)
    c.line.why = string.format("%s, %.0f m estimés ; %s", reason, c.est, choiceWhy(c, nearest))
    self.choice = { ref = c.ref, est = c.est, later = c.later, others = others }
    self:startLine(c.line, c.dist)
end

-- liste finie : nouveau balayage s'il reste de l'andain au champ (au plus RESCAN_MAX fois, et seulement si quelque
-- chose a été pressé depuis le dernier) ; true = balayage lancé
function ADWindrowBaleTask:wantRescan()
    if ADWindrowScan == nil or ADWindrowScan.anyLeft == nil or ADWindrowScan.newScan == nil then
        return false
    end
    if self.rescans >= ADWindrowBaleTask.RESCAN_MAX or self.pressedSinceScan == 0 then
        return false
    end
    local ok, any = callOf("ADWindrowScan", "anyLeft", self.ctx.fieldNums, self.fillTypes)
    if not ok or any ~= true then
        return false
    end
    -- (15/11) mêmes options que la recherche du mode (le scan ne les garde pas)
    local opts = nil
    if ADWindrowMode ~= nil and ADWindrowMode.scanOpts ~= nil then
        local okO, o = FarmPilotCall(ADWindrowMode.scanOpts)
        opts = okO and o or nil
    end
    local okS, scan = callOf("ADWindrowScan", "newScan", self.ctx.fieldNums, self.fillTypes, opts)
    if not okS or scan == nil then
        log("%s : nouveau balayage impossible (%s)", self:name(), tostring(scan))
        return false
    end
    self.rescans = self.rescans + 1
    self.pressedSinceScan = 0
    self.scan = scan
    log("%s : liste finie mais il reste de l'andain au champ : nouveau balayage (%d)", self:name(), self.rescans)
    self:setState("rescan")
    return true
end

-- lectures du sol par image pour un nouveau balayage : comme la recherche du mode (15/11)
function ADWindrowBaleTask.rescanBudget()
    local b = ADWindrowMode ~= nil and tonumber(ADWindrowMode.SCAN_BUDGET) or nil
    if b ~= nil and b > 0 then
        return b
    end
    return ADWindrowBaleTask.RESCAN_BUDGET
end

function ADWindrowBaleTask:updateRescan(dt)
    self:holdVehicle(dt)
    local ok, done = FarmPilotCall(self.scan.update, self.scan, ADWindrowBaleTask.rescanBudget())
    if not ok then
        log("%s : nouveau balayage en erreur (%s)", self:name(), tostring(done))
        self.scan = nil
        self:setState("choose")
        return
    end
    if done ~= true then
        return
    end
    -- les andains faits ou laissés restent dans la liste (compte du bandeau) ; ceux du nouveau balayage s'ajoutent
    local before = #self.rows
    self:setRows(self.scan.windrows or {})
    log("%s : nouveau balayage fini : %d andain(s) de plus", self:name(), #self.rows - before)
    self.scan = nil
    self:setState("choose")
end
fpp.lineRef = lineRef -- [morceau]
