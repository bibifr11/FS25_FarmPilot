-- [morceau] Steer : direction, outil traîné et virage intérieur. Suite de FieldWorkTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTask = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTask -- [morceau]
local F, log = fpp.F, fpp.log -- [morceau]
local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt -- [morceau]
FieldWorkTask.FOLLOW_LOG_MS = 5000 -- trace de suivi de l'outil traîné : une toutes les 5 s (01/12 : 1 s = 60 % des lignes de logs_test)
FieldWorkTask.CURVE_LOOK_K = 0.7 -- (28/11, 1.3.6.9) outil traîné : visée au plus 0,7 x le rayon le plus serré devant (coins)
FieldWorkTask.CURVE_LOOK_STEP = 2 -- m entre deux lectures de la courbure devant
FieldWorkTask.NEAR_HITCH_LOOK = 5 -- m : point visé devant le tracteur (au moins), zone de travail près de l'attelage
function FieldWorkTask:steerTrailedForward(leg, s, e, ds, kmh, ox, oz, ux, uz, hx, hz)
    local g = self.geo
    leg.sTool = s
-- [FP-DEBUT Vigne-demi-tour-axe]
    -- (05/12, vigne 249, 207 V Vario + Mercury, log 10:53 : demi-tour du plan juste, mais tracteur arrivé 1,0 m à côté
    -- de la ligne et 38° de travers à l'entrée du couloir, puis bloqué aux piquets : le tracteur visait la ligne de
    -- l'outil 6,8 m devant) vigne, outil traîné relevé : sur la droite finale du demi-tour, le TRACTEUR se met sur
    -- l'axe du couloir, visée courte ; l'outil, derrière lui, arrive dans l'axe
-- [FP-DEBUT Vigne-tracteur-axe]
    -- (05/12, en vigne c'est le tracteur qui suit l'axe, à chaque fois) outil traîné baissé aussi : le
    -- TRACTEUR suit l'axe du couloir sur les lignes droites, l'outil suit derrière (avant : l'essieu de l'outil)
    if self.opts ~= nil and self.opts.vineRows ~= nil and leg.kind ~= "link" then
-- [FP-FIN Vigne-tracteur-axe]
        local sP = s + max(g.behind or 0, 0)
        local step, straight = 0.5, true
        for i = 0, math.floor(FieldWorkTask.VINE_AXIS_LOOK / step) do
            if abs(F.curvature(leg.ref, sP + i * step, step)) > FieldWorkTask.VINE_AXIS_CURV then
                straight = false
                break
            end
        end
        if straight then
            local px, pz = self.io:tractorPose()
            if not leg.vineAxisLogged then
                leg.vineAxisLogged = true
                if ADTraces ~= nil and ADTraces.add ~= nil then
                    ADTraces.add(string.format("[AD-DemiTourVigne] %s : %s : tracteur sur l'axe du couloir (écart outil %.2f m)", self:name(), self.toolCmd == "down" and "passe" or "droite finale du demi-tour", e or 0))
                end
            end
            return self:followOwnLine(leg, px, pz, hx, hz, FieldWorkTask.VINE_AXIS_LOOK, g.wheelBase or 2.8, g.maxSteer or math.rad(40))
        end
    end
-- [FP-FIN Vigne-demi-tour-axe]
    -- zone de travail plus près de l'attelage que de l'essieu de l'outil (broyeur traîné : rouleaux juste derrière
    -- le tracteur, roues loin derrière) : elle suit le tracteur, pas l'essieu. Piloter l'essieu sur la ligne la
    -- faisait onduler (en jeu ±1 m, une vague toutes les 16 s) : le tracteur suit la ligne lui-même.
    if (g.behind or 0) - (g.h or 0) < (g.L or 0) / 2 then
        local look = F.clamp(abs(kmh) / 3.6 * F.LOOK_TIME, FieldWorkTask.NEAR_HITCH_LOOK, F.LOOK_MAX)
        local px, pz = self.io:tractorPose()
        local frac = self:followOwnLine(leg, px, pz, hx, hz, look, g.wheelBase or 2.8, g.maxSteer or math.rad(40))
        local now = self.io.now ~= nil and self.io:now() or 0
        if self.toolCmd == "down" and now - (leg.followLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
            leg.followLogAt = now
            log("%s : suivi traîné (zone de travail près de l'attelage) point %d : écart %.2f m, %.1f km/h, braquage %.2f, visée %.1f m",
                self:name(), self.idx or 0, e, kmh, frac, look)
        end
        return frac
    end
    local look = max(F.LOOK_MIN, F.LOOK_TRAILED * ((g.h or 0) + (g.L or 0)), abs(kmh) / 3.6 * F.LOOK_TIME)
    -- (28/11, 1.3.6.9, champ 27 942 + Momentum 18, champ 56 728 + FraKomb : « sort trop dans les angles », écart
    -- jusqu'à 4,8 m dans les coins de fourrière, visée 15 m pour un coin de 10-13 m de rayon) visée raccourcie là où
    -- la ligne tourne : au plus CURVE_LOOK_K x rayon le plus serré devant, jamais sous LOOK_MIN ; en ligne droite rien
    -- ne change (pas de vague, leçon du 25/11)
    if FieldWorkTask.CURVE_LOOK_K ~= nil and FieldWorkTask.CURVE_LOOK_K > 0 and not self:curveIsS(leg.ref, s) then
        local kMax = 0
        local step = FieldWorkTask.CURVE_LOOK_STEP
        local n = math.floor(look / step)
        for i = 0, n do
            local k = abs(F.curvature(leg.ref, s + i * step, step))
            if k > kMax then kMax = k end
        end
        if kMax > 1e-4 then
            local capped = max(F.LOOK_MIN, FieldWorkTask.CURVE_LOOK_K / kMax)
            if capped < look then
                look = capped
            end
        end
    end
    local tpx, tpz = F.Ref.tangent(leg.ref, s, 1.5)
    if abs(F.angle(tpx, tpz, ux, uz)) <= math.rad(F.FB_HEADING_MAX) and abs(e) < 2 * F.FB_MAX then
        leg.fbInt = F.clamp(leg.fbInt - F.FB_INTEGRAL_TRAILED * e * ds, -F.FB_MAX, F.FB_MAX)
    end
    local frac, gamma, gammaD, sA = F.steerForwardTrailed(leg.ref, leg.sHintA or s, ox, oz, ux, uz, hx, hz, g, look, leg.fbInt)
    leg.sHintA = sA
    -- (1.3.7.2) le tracteur suit la ligne de l'attelage : voir hitchPathSteer
    if FieldWorkTask.HITCH_PATH then
        local hf, hl = self:hitchPathSteer(leg, sA, e, kmh, ox, oz, ux, uz, hx, hz)
        if hf ~= nil then
            frac, look = hf, hl
        end
    end
    -- trace de suivi (versions privées) : une ligne par seconde, outil baissé
    local now = self.io.now ~= nil and self.io:now() or 0
    if self.toolCmd == "down" and now - (leg.followLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
        leg.followLogAt = now
        log("%s : suivi traîné point %d : écart %.2f m, %.1f km/h, braquage %.2f, attelage %.1f° (voulu %.1f°), part lente %.2f m, visée %.1f m",
            self:name(), self.idx or 0, e, kmh, frac, math.deg(gamma or 0), math.deg(gammaD or 0), leg.fbInt or 0, look)
    end
    return self:keepTractorInside(leg, frac, hx, hz, look)
end

-- (1.3.7.2, champ 56 728 + FraKomb : écart 1,6-2 m à chaque sortie de courbe d'une fourrière ondulée, visée 12 m)
-- outil traîné en avant : quand l'outil est sur la ligne, l'attelage passe sur la ligne avancée de L le long de sa
-- tangente, et l'essieu du tracteur h plus loin. Le tracteur suit cette ligne-là (poursuite depuis son essieu, recalé
-- par la géométrie de l'attelage) avec une visée courte ; l'écart restant de l'outil et la part lente décalent la
-- visée sur le côté. Hors jeu : coins et S de 8 à 15 m de rayon 0,4-0,5 m au lieu de 1,5-3,6 m, ligne droite pareille.
-- Pas utilisé quand l'outil est de travers sur la ligne (au-delà de HITCH_PATH_MAX_ANGLE) : l'ancien suivi reprend.
-- (1.3.7.9) coupé : en jeu champ 27 Arion + rouleau, jusqu'à 5 m d'écart dans la fourrière (hors jeu 0,5 m) ; suivi de
-- la 1.3.7.1 (visée sur la ligne de l'outil, raccourcie dans les vrais coins). Ne pas remettre sans essai en jeu validé.
FieldWorkTask.HITCH_PATH = false
FieldWorkTask.VINE_PLAN_TURN = false -- vigne : demi-tour rangé dans le plan jamais suivi tel quel (calcul sur place au bout de la ligne)
FieldWorkTask.VINE_AXIS_LOOK = 3.5   -- m : vigne, visée du tracteur sur la droite finale d'un demi-tour (outil traîné)
FieldWorkTask.VINE_AXIS_CURV = 0.02  -- 1/m : au-dessous, la ligne est droite (rayon > 50 m)
FieldWorkTask.HITCH_PATH_K = 0.3            -- m de décalage de la visée par m d'écart de l'outil
FieldWorkTask.HITCH_PATH_LOOK_MIN = 4.5     -- m
FieldWorkTask.HITCH_PATH_LOOK_ADD = 3.0     -- m ajoutés à la distance parcourue en LOOK_TIME
FieldWorkTask.HITCH_PATH_MAX_ANGLE = math.rad(45)

-- point de la ligne de l'essieu du tracteur à l'abscisse s de la ligne de l'outil
function FieldWorkTask:hitchPathPoint(ref, s, L, h)
    local px, pz = F.Ref.point(ref, s)
    local tx, tz = F.Ref.tangent(ref, s, 1.5)
    local qx, qz = px + tx * L, pz + tz * L
    local p2x, p2z = F.Ref.point(ref, s + 0.5)
    local t2x, t2z = F.Ref.tangent(ref, s + 0.5, 1.5)
    local dx, dz = F.norm(p2x + t2x * L - qx, p2z + t2z * L - qz)
    return qx + dx * h, qz + dz * h, dx, dz
end

function FieldWorkTask:hitchPathSteer(leg, sA, e, kmh, ox, oz, ux, uz, hx, hz)
    local g = self.geo
    local h, L = g.h or 0, max(g.L or 0, 0.5)
    local tpx, tpz = F.Ref.tangent(leg.ref, sA, 1.5)
    if abs(F.angle(tpx, tpz, ux, uz)) > FieldWorkTask.HITCH_PATH_MAX_ANGLE then
        return nil
    end
    -- essieu du tracteur d'après l'attelage : essieu de l'outil + L le long de l'outil + h le long du tracteur
    local c = (g.behind or (h + L)) - h - L
    local gx = g.gx or 0
    local ulx, ulz = F.left(ux, uz)
    local rx, rz = ox + ux * (c + L) - ulx * gx + hx * h, oz + uz * (c + L) - ulz * gx + hz * h
    local look = max(FieldWorkTask.HITCH_PATH_LOOK_MIN, abs(kmh) / 3.6 * F.LOOK_TIME + FieldWorkTask.HITCH_PATH_LOOK_ADD)
    local tx, tz, dx, dz = self:hitchPathPoint(leg.ref, sA + look, L, h)
    local lx, lz = F.left(dx, dz)
    local side = (leg.fbInt or 0) - FieldWorkTask.HITCH_PATH_K * e - gx
    tx, tz = tx + lx * side, tz + lz * side
    return F.steerForward(rx, rz, hx, hz, tx, tz, g.wheelBase or 2.8, g.maxSteer or math.rad(40)), look
end

-- (24/11, champ 27 : broyeur traîné pas aligné au départ, 3 m à côté de sa ligne ; pour le ramener, le tracteur est
-- parti vers l'extérieur, dans les arbres) le tracteur ne quitte jamais le champ et sa bordure permise, ni ne va
-- dans un obstacle fixe (arbre, haie, poteau) pour ramener l'outil traîné sur sa ligne : si le point devant lui
-- (avec ce braquage) n'est pas permis, il suit SA ligne (le tracteur sur le tracé) et l'outil se réaligne petit à
-- petit, quitte à mordre un peu à l'intérieur. Contrôle tous les INSIDE_CHECK_MS ms (petits PC).
FieldWorkTask.INSIDE_AHEAD = 4        -- m devant le tracteur contrôlés
FieldWorkTask.INSIDE_OBST_HALF = 1.5  -- m autour du point contrôlé (obstacles fixes)
FieldWorkTask.INSIDE_CHECK_MS = 250
function FieldWorkTask:keepTractorInside(leg, frac, hx, hz, look)
    local g, io = self.geo, self.io
    if io == nil or io.tractorPose == nil or io.onField == nil then
        return frac
    end
    local now = io.now ~= nil and io:now() or 0
    local c = leg.inside
    local px, pz = io:tractorPose()
    local maxSteer = g.maxSteer or math.rad(40)
    local W = g.wheelBase or 2.8
    if c ~= nil and now - c.t < FieldWorkTask.INSIDE_CHECK_MS then
        if c.hold then
            -- braquage réduit gardé jusqu'au contrôle suivant ; sinon braquage vers la ligne recalculé à chaque image
            -- (une valeur figée entre deux contrôles fait onduler)
            if c.partial then
                return c.f
            end
            return self:followOwnLine(leg, px, pz, hx, hz, look, W, maxSteer)
        end
        return frac
    end
    local d = FieldWorkTask.INSIDE_AHEAD
    local inside = io:onField(px, pz) == true
    -- point devant le tracteur sur l'arc du braquage f : permis ?
    local function allowed(f)
        local delta = f * maxSteer
        local turn = d * math.tan(delta) / W
        local ch, sh = math.cos(turn / 2), math.sin(turn / 2)
        local dx, dz = hx * ch - hz * sh, hz * ch + hx * sh
        local qx, qz = px + dx * d, pz + dz * d
        if io:onField(qx, qz) ~= true then
            return false
        end
        if inside and FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil then
            local ok, what = pcall(FPPlanBorder.obstacleAt, qx, qz, FieldWorkTask.INSIDE_OBST_HALF)
            if ok and what ~= nil then
                return false
            end
        end
        return true
    end
    local bad = not allowed(frac)
    local out = frac
    if bad then
        -- (28/11, champ 58, 728 + Momentum 18, fourrière au bord en Strict : le tracteur suivait sa ligne dès que le
        -- braquage voulu menait au bord, plus aucune correction, outil à 7 m de sa ligne) braquage le plus proche de
        -- celui voulu qui reste permis (entre lui et celui qui suit la ligne), sinon la ligne elle-même
        local own = self:followOwnLine(leg, px, pz, hx, hz, look, W, maxSteer)
        out = own
        for _, t in ipairs(FieldWorkTask.INSIDE_STEPS) do
            local f = frac + (own - frac) * t
            if allowed(f) then
                out = f
                break
            end
        end
        if not (c ~= nil and c.hold) then
            log("%s : outil traîné : le tracteur sortirait du champ ou irait dans un obstacle pour ramener l'outil : braquage réduit à %.2f (voulu %.2f), l'outil se réaligne peu à peu", self:name(), out, frac)
        end
        leg.inside = { t = now, hold = true, f = out, partial = out ~= own }
        return out
    end
    leg.inside = { t = now, hold = false }
    return out
end
FieldWorkTask.INSIDE_STEPS = { 0.25, 0.5, 0.75 } -- part du chemin vers « suit sa ligne » essayée, dans l'ordre

-- braquage du tracteur vers un point devant lui sur la ligne elle-même
-- Abscisse du tracteur = celle de l'outil (leg.sTool, tenue par le suivi du tronçon) + la distance tracteur -> outil.
-- Pas de recherche du tracteur sur la ligne : sans repère elle peut tomber sur un autre passage de la même ligne
-- (tour de fourrière voisin, fin du tour près de son début) et le tracteur suivrait ce passage-là.
function FieldWorkTask:followOwnLine(leg, px, pz, hx, hz, look, W, maxSteer)
    local sP = (leg.sTool or leg.sHint or 0) + max(self.geo.behind or 0, 0)
    local tx, tz = F.Ref.point(leg.ref, sP + max(look, F.LOOK_MIN))
    return F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer)
end

-- [FP-DEBUT angle-attente]
-- angle du repère b0..b1 pas encore calculé au départ du tronçon qui y mène : machine arrêtée, un morceau du calcul par
-- image (avant : tout d'un coup, jeu figé). true tant que ce n'est pas fini. Près de l'angle, ou début déjà dépassé :
-- les formes depuis le sommet aussi (FieldWorkTask:liveAngleGo les demande)
FieldWorkTask.ANGLE_NEAR = 15 -- m de l'outil au sommet
function FieldWorkTask:angleWait(b0, b1)
    if FieldWorkTask.vineClock == nil or self.wps[b0 - 1] == nil then
        return false
    end
    local first = self.angleWaitAt ~= b0
    self.angleWaitAt = b0
    local ms = first and FieldWorkTask.CALC_FIRST_MS or FieldWorkTask.CALC_HELD_MS
    local function busy(noArc)
        local t = FieldWorkTask.vineClock()
        repeat
            self:liveAngle(b0, b1, noArc, ms)
            local m = self.angleMemo[b0 * 2 + (noArc and 1 or 0)]
            if m.calc == nil then
                return false, m
            end
        until (FieldWorkTask.vineClock() - t) * 1000 >= ms
        return true
    end
    local wait, m = busy(nil)
    if not wait then
        local b = self.wps[b0 - 1]
        local ox, oz = self.io:toolPose()
        local near = (ox - b.x) ^ 2 + (oz - b.z) ^ 2 < FieldWorkTask.ANGLE_NEAR ^ 2
        local late = m.pts ~= nil and (ox - b.x) * m.g.ux + (oz - b.z) * m.g.uz > m.start + FieldWorkTask.ANGLE_LATE
        wait = (late or near and m.pts == nil) and busy(true)
    end
    if first and wait then
        self.angleWaitT = self.io:now()
        log("%s : angle (point %d) : calcul pas fini, machine arrêtée le temps de le finir", self:name(), b0 - 1)
    elseif not wait then
        self.angleWaitAt = nil
        if not first then
            log("%s : angle (point %d) : calcul fini en %.1f s d'arrêt", self:name(), b0 - 1, (self.io:now() - (self.angleWaitT or 0)) / 1000)
        end
    end
    return wait
end
-- [FP-FIN angle-attente]

-- manœuvre du plan (points de manœuvre du tronçon et toute la suite de la manœuvre) : marquée invalide, ou un
-- point (outil ou tracteur) hors du champ et de sa bordure permise ; true si elle est remplacée
-- [FP-DEBUT arracheuse-angle-rentrant-avant]
-- tronçon qui finit au point d'arrêt d'un angle rentrant d'arracheuse (repère juste après) : tronçon arrêté au départ
-- de la manœuvre (au moins 2 x la longueur avant l'angle) ; tronçon qui part de ce départ : manœuvre lancée ; sinon nil
function FieldWorkTask:innerCornerBefore(leg)
    local wps = self.wps
    local b0 = leg.k1 + 1
    local w = wps[b0]
    if w == nil or not w.liveTurn or leg.reverse or self.innerCornerStart == nil or self.maneuverChecked[b0] then
        return nil
    end
    local b1 = b0
    while b1 < #wps and F.isManeuverPoint(wps[b1 + 1]) do
        b1 = b1 + 1
    end
    if self.liveAngleAt ~= nil and self:liveAngleAt(b0) and self:angleWait(b0, b1) then
        return "suite" -- calcul pas fini : même tronçon à l'image suivante
    end
    local kS = self:innerCornerStart(b0, b1)
    if kS == nil then
        return self:angleStopShort(leg, b0, b1)
    end
    if kS > leg.k0 and kS < leg.k1 then
        local short = F.buildLeg(wps, self.an, leg.k0, self.geo, kS)
        if short ~= nil and short.k1 <= kS then
            log("%s : angle rentrant (point %d) : tronçon arrêté au départ de la manœuvre (point %d)", self:name(), b0 - 1, kS)
            return false, short
        end
        return nil
    end
    if kS <= leg.k0 then
        self.maneuverChecked[b0] = true
        if self:innerCornerSwing(b0, b1) then
            return true
        end
        self.maneuverChecked[b0] = nil
        self.innerCornerOff = self.innerCornerOff or {}
        self.innerCornerOff[b0] = true
    end
    return self:angleStopShort(leg, b0, b1)
end
-- [FP-FIN arracheuse-angle-rentrant-avant]

function FieldWorkTask:checkManeuver(leg)
    local wps = self.wps
    local first = nil
    for i = leg.k0, leg.k1 do
        if F.isManeuverPoint(wps[i]) then
            first = i
            break
        end
    end
-- [FP-DEBUT arracheuse-angle-rentrant-avant]
    -- (20/12, Varitron champ 56, point 1593 : « angle rentrant : trop près de l'angle (coupe à -0.1 m) ») le tour finit
    -- à l'angle et le repère de l'angle est le premier point du tronçon suivant : ce tronçon-ci ne le contient pas, le
    -- départ de l'angle rentrant n'était jamais vu avant l'angle. Ici : repère juste après ce tronçon
    if first == nil then
        local rIn, rShort = self:innerCornerBefore(leg)
        if rIn ~= nil then
            return rIn, rShort
        end
    end
-- [FP-FIN arracheuse-angle-rentrant-avant]
    if first == nil then
        return false
    end
    local b0 = first
    while b0 > 2 and F.isManeuverPoint(wps[b0 - 1]) do
        b0 = b0 - 1
    end
    if self.maneuverChecked[b0] then
        return false
    end
    local b1 = first
    while b1 < #wps and F.isManeuverPoint(wps[b1 + 1]) do
        b1 = b1 + 1
    end
    if wps[first].liveTurn and self.liveAngleAt ~= nil and self:liveAngleAt(b0) and self:angleWait(b0, b1) then
        return "suite" -- calcul pas fini : même tronçon à l'image suivante
    end
    self.maneuverChecked[b0] = true
    -- (23/11, 1.2.5.0) demi-tour du plan à calculer sur place (FieldPlanOrder.lua, O.LIVE_TURNS) : on finit d'abord
    -- la partie du tronçon avant le repère, puis la manœuvre est calculée depuis la vraie pose du tracteur et de l'outil
    if wps[first].liveTurn then
-- [FP-DEBUT arracheuse-angle-rentrant]
        -- angle rentrant d'arracheuse : la manœuvre part avant l'angle (écart en biais puis grand virage, sans recul) ;
        -- on finit le tronçon jusqu'au point de départ, puis on la lance ; sinon comme avant (jusqu'à l'angle)
        local kS = self.innerCornerStart ~= nil and self:innerCornerStart(b0, b1) or nil
        if kS ~= nil and kS > leg.k0 then
            local short = F.buildLeg(wps, self.an, leg.k0, self.geo, kS)
            if short ~= nil and short.k1 <= kS then
                self.maneuverChecked[b0] = nil
                return false, short
            end
            kS = nil
        end
        if kS ~= nil then
            if self:innerCornerSwing(b0, b1) then
                return true
            end
            self.innerCornerOff = self.innerCornerOff or {}
            self.innerCornerOff[b0] = true
        end
-- [FP-FIN arracheuse-angle-rentrant]
        if b0 > leg.k0 then
            local short = F.buildLeg(wps, self.an, leg.k0, self.geo, b0 - 1)
            if short ~= nil and short.k1 < b0 then
                self.maneuverChecked[b0] = nil
                return false, short
            end
        end
        self:onLiveTurn(b0, b1, wps[first].maneuver)
        return true
    end
    local why = nil
    local onField = self.io.onField
    for i = b0, b1 do
        local w = wps[i]
        if w.invalid then
            why = string.format("marquée invalide au point %d", i)
            break
        end
        -- [FP-DEBUT arracheuse-recul-entree] (07/12, 1.6.8.5, Varitron champ 56 : « manœuvre turn du plan (points 14 à 46)
        -- tracteur hors du champ au point 26 » → recul droit remplacé par un demi-tour plus loin) passes d'entrée de
        -- l'arracheuse : la machine sort et entre par le passage, voulu par le plan (recul droit seulement)
        if onField ~= nil and not w.rootEntry then
        -- [FP-FIN arracheuse-recul-entree]
            if (w.tx == nil or self:toolWatched()) and not onField(self.io, w.x, w.z) then
                why = string.format("outil hors du champ au point %d (%.1f, %.1f)", i, w.x, w.z)
                break
            end
            if w.tx ~= nil and not onField(self.io, w.tx, w.tz) then
                why = string.format("tracteur hors du champ au point %d (%.1f, %.1f)", i, w.tx, w.tz)
                break
            end
        end
    end
    if why == nil then
        return false
    end
    -- (21/11, 1.1.9.3, Lexion champ 56) récolte, coupe au travail : le coin invalide est au bout de la passe en
    -- cours. Avant, toute la passe était abandonnée (coupe levée au point de reprise, virage recalculé tout de
    -- suite : la machine « tournait dès qu'elle touchait la culture »). Maintenant la partie droite de la passe est
    -- récoltée jusqu'au coin, puis seul le coin est recalculé (contrôlé de nouveau en arrivant au point b0)
    -- (1.4.0.x, champ 58 728 + Momentum 18 en Strict : coin invalide au bout du tour de fourrière, tout le tour 31
    -- sauté, 980 morceaux outil baissé laissés) même règle pour tous les outils : travail jusqu'au coin, puis le coin
    if leg.mode == "tool" and not leg.reverse and b0 > leg.k0 then
        local short = F.buildLeg(wps, self.an, leg.k0, self.geo, b0 - 1)
        if short ~= nil and short.k1 < b0 then
            self.maneuverChecked[b0] = nil
            log("%s : manœuvre %s du plan (points %d à %d) %s : passe travaillée jusqu'au point %d, le coin sera recalculé là",
                self:name(), tostring(wps[first].maneuver or wps[first].kind), b0, b1, why, b0 - 1)
            return false, short
        end
    end
    self:onInvalidManeuver(b0, b1, wps[first].maneuver or wps[first].kind, why)
    return true
end

-- [FP-DEBUT manoeuvre-braquage-reel]
-- Arracheuse, manœuvre calculée sur place (tronçons du catalogue, tracteur) :
-- 1) trace chaque seconde : braquage demandé, courbe réelle des roues, vitesse ;
-- 2) rayon réel mesuré quand le braquage demandé est au maximum (cap tourné / distance roulée) : gardé sur le
--    véhicule, les manœuvres suivantes sont calculées avec ce rayon s'il est plus grand que celui de la fiche ;
-- 3) au changement de sens (avant <-> recul) : roule au pas (STEER_WAIT_KMH) tant que les roues braquent encore,
--    STEER_WAIT_MS au plus, pour que le virage commence au bon braquage.
FieldWorkTask.STEER_WAIT_KMH = 0.5
FieldWorkTask.STEER_WAIT_MS = 4000
FieldWorkTask.STEER_STILL_RAD = math.rad(0.5) -- roues immobiles : moins de 0,5° de mouvement entre deux images
FieldWorkTask.REAL_R_FULL = 0.95              -- braquage demandé compté « au maximum »
FieldWorkTask.REAL_R_DIST = 3                 -- m roulés au maximum pour une mesure
FieldWorkTask.REAL_R_CAP = 2.5                -- rayon mesuré pris jusqu'à 2,5 fois celui de la fiche
-- [FP-DEBUT arracheuse-coupe-dirige]
-- (19/12, champ 56, Varitron 470, 1er tour : tronçon 632-686 qui finit par un coin-poche) arracheuse : la COUPE suit
-- la ligne du plan. Un tronçon outil baissé qui contient plus loin une manœuvre à vrais points tracteur (tx, tz) était
-- piloté en entier sur ces points tracteur (tref) : sur la partie ligne, tx = ligne de l'outil, le tracteur restait
-- sur la ligne et la coupe, 9 m devant, sortait de 5 m au pli du point 636. Sur la partie ligne (avant le premier vrai
-- point tracteur), la coupe dirige ; la manœuvre elle-même garde ses points tracteur. Depuis geo.cutLeads (coupe qui
-- dirige sur tout le plan), l'arracheuse n'a plus de tref : gardé pour une arracheuse sans cutLeads (vigne exclue).
function FieldWorkTask:rootCutLeads(leg, s)
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    if leg.trefFrom == nil then
        leg.trefFrom = leg.k1 + 1
        for i = leg.k0, leg.k1 do
            local w = self.wps[i]
            if w ~= nil and F.isManeuverPoint(w) and w.tx ~= nil and (w.tx - w.x) ^ 2 + (w.tz - w.z) ^ 2 > 0.25 then
                leg.trefFrom = i
                break
            end
        end
        log("%s : arracheuse : la coupe dirige du point %d au point %d, points tracteur de la manœuvre ensuite", self:name(),
            leg.k0, leg.trefFrom - 1)
    end
    local lead = leg.trefFrom > leg.k0 and s < F.legS(leg, leg.trefFrom - 1)
    if lead ~= leg.cutLeadLast then
        leg.cutLeadLast = lead
        if not lead then
            log("%s : arracheuse : manœuvre au point %d : le tracteur suit ses points", self:name(), leg.trefFrom)
        end
    end
    return lead
end
-- [FP-FIN arracheuse-coupe-dirige]

function FieldWorkTask:rootSteerWatch(leg, frac, speed, kmh, px, pz, hx, hz, dt)
    if not leg.virtual or leg.catalog ~= true or leg.mode == "tool" or frac == nil or self.opts == nil or self.opts.vineRows ~= nil
        or ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return speed
    end
    local io = self.io
    local now = io.now ~= nil and io:now() or 0
    local real = nil
    if io.wheelSteer ~= nil then
        local ok, a, left = pcall(io.wheelSteer, io)
        if ok and a ~= nil then
            real = a * (left and 1 or -1)
        end
    end
    -- 3) attente des roues au changement de sens
    if leg.steerWait == nil then
        leg.steerWait = (self.fpPrevRev ~= nil and self.fpPrevRev ~= (leg.reverse == true)) and now or false
        leg.steerWaitLog = false
    end
    if leg.steerWait and real ~= nil then
        local moving = leg.lastReal == nil or math.abs(real - leg.lastReal) > FieldWorkTask.STEER_STILL_RAD
        if moving and now - leg.steerWait < FieldWorkTask.STEER_WAIT_MS then
            speed = math.min(speed, FieldWorkTask.STEER_WAIT_KMH)
        else
            log("%s : manœuvre : changement de sens, roues braquées en %.1f s (%.0f°), le virage commence", self:name(), (now - leg.steerWait) / 1000,
                math.deg(real))
            leg.steerWait = false
        end
    end
    -- roues immobiles (braquage établi) : seules ces images comptent pour la mesure du rayon
    local still = real ~= nil and leg.lastReal ~= nil and math.abs(real - leg.lastReal) <= FieldWorkTask.STEER_STILL_RAD
    leg.lastReal = real
    -- 2) rayon réel au braquage maximum
    local h = math.atan2(hz, hx)
    if still and not leg.steerWait and math.abs(frac) >= FieldWorkTask.REAL_R_FULL and math.abs(kmh or 0) > 0.3 and leg.rrX ~= nil then
        leg.rrD = (leg.rrD or 0) + math.sqrt((px - leg.rrX) ^ 2 + (pz - leg.rrZ) ^ 2)
        leg.rrH = (leg.rrH or 0) + math.abs(F.wrap(h - leg.rrHd))
        if leg.rrD >= FieldWorkTask.REAL_R_DIST and leg.rrH > 0.01 then
            local r = leg.rrD / leg.rrH
            local v = self.vehicle
            local key = leg.reverse and "rev" or "fwd"
            v.fpRealTurnR = v.fpRealTurnR or {}
            v.fpRealTurnR[key] = r
            log("%s : manœuvre : rayon réel mesuré au braquage maximum en %s : %.1f m (fiche %.1f m), %.1f m roulés", self:name(),
                leg.reverse and "recul" or "avant", r, tonumber(self.geo ~= nil and self.geo.profile ~= nil and self.geo.profile.turnRadius) or -1, leg.rrD)
            leg.rrD, leg.rrH = 0, 0
        end
    else
        leg.rrD, leg.rrH = 0, 0
    end
    leg.rrX, leg.rrZ, leg.rrHd = px, pz, h
    -- 1) trace
    if now - (leg.steerLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
        leg.steerLogAt = now
        local k = io.steerCurvature ~= nil and select(2, pcall(io.steerCurvature, io)) or nil
        log("%s : manœuvre %s : braquage demandé %.2f, roues %s, courbe réelle %s, %.1f km/h (plafond %.1f)", self:name(), leg.reverse and "recul" or "avant",
            frac, real ~= nil and string.format("%.0f°", math.deg(real)) or "?", type(k) == "number" and string.format("%.3f/m", k) or "?", kmh or 0, speed or 0)
    end
    return speed
end

-- rayon de demi-tour pour le catalogue : celui de la fiche, ou le rayon réel mesuré s'il est plus grand (arracheuse)
function FieldWorkTask:realTurnRadius(r)
    local m = self.vehicle ~= nil and self.vehicle.fpRealTurnR or nil
    if m == nil or r == nil then
        return r
    end
    local best = math.min(math.max(m.fwd or 0, m.rev or 0), r * FieldWorkTask.REAL_R_CAP)
    if best > r + 0.3 then
        if self.realRLogged ~= best then
            self.realRLogged = best
            log("%s : manœuvre calculée au rayon réel mesuré %.1f m (fiche %.1f m)", self:name(), best, r)
        end
        return best
    end
    return r
end
-- [FP-FIN manoeuvre-braquage-reel]
