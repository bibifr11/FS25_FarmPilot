-- [morceau] Predict : prévision de trajectoire et rayon. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf, articulated = fpp.log, fpp.nameOf, fpp.articulated -- [morceau]

-- [FP-DEBUT Chargeur-benne-face 1.4.7.4]
-- (30/11 17h45, capture 1.4.7.3) vide dans la benne mais arrive en biais (environ 45 deg). Tâche d'origine : point à
-- 10 m sur le côté de la benne, atteint avec n'importe quel cap, puis tout droit vers le centre de la benne.
-- Maintenant : ligne perpendiculaire au côté de la benne passant par son centre (côté où est la chargeuse, choisi une
-- fois) ; point de départ à TRAILER_LINE_START m du côté ; vers la benne, même cap voulu que l'approche du silo
-- (cap = -atan(LINE_CAP_K x écart d'un point LINE_CAP_AHEAD m devant), borné LINE_CAP_MAX) : la chargeuse arrive face
-- à la benne, fourche au milieu.
ADLoaderJob.TRAILER_LINE_START = 14
ADLoaderJob.TRAILER_SIDE_MOVE = 0.5   -- m : benne déplacée -> côté relu [Chargeur-benne-cote-relu 1.4.9.9]
ADLoaderJob.TRAILER_SIDE_KEEP = 1.5   -- m de l'axe de la benne : en dessous, flanc gardé [Chargeur-benne-cote-stable 1.5.0.0]
ADLoaderJob.TRAILER_SIDE_COS = 0.985  -- benne tournée de plus de 10 deg -> côté relu

-- origine (bord de la benne au milieu), direction vers la benne ; nil si illisible
function LoaderTask:fpTrailerLine()
    local t = self.targetTrailer
    if t == nil then
        return nil
    end
    local node = t.rootNode or (t.components ~= nil and t.components[1] ~= nil and t.components[1].node) or nil
    if node == nil then
        return nil
    end
    local w = (t.size ~= nil and t.size.width) or 2.5
    local off = (t.size ~= nil and t.size.lengthOffset) or 0
    local cx, _, cz = localToWorld(node, 0, 0, off)
    local sx, _, sz = localDirectionToWorld(node, 1, 0, 0)
    -- [FP-DEBUT Chargeur-benne-cote-relu 1.4.9.9]
    -- (30/11 22h36, log 1.4.9.6) « chargeur -10.6 m du bord » puis « -17.4 m » : ligne posée sur le flanc opposé de la
    -- benne (côté choisi une seule fois par benne, à la 1re vue). La machine a roulé dos à la benne, dans le silo.
    -- Maintenant : côté relu à chaque départ vers la benne, et dès que la benne a bougé ou tourné depuis le choix.
    local at = self.fpTrailerSideAt
    if self.fpTrailerSideFor ~= t or at == nil or MathUtil.vector2Length(cx - at.x, cz - at.z) > ADLoaderJob.TRAILER_SIDE_MOVE
        or sx * at.sx + sz * at.sz < ADLoaderJob.TRAILER_SIDE_COS then
        local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
        local d = (x - cx) * sx + (z - cz) * sz
        local side = d >= 0 and 1 or -1
        -- [Chargeur-benne-cote-stable 1.5.0.0] chargeur presque dans l'axe de la benne : flanc gardé (pas de bascule)
        if self.fpTrailerSideFor == t and self.fpTrailerSide ~= nil and math.abs(d) < ADLoaderJob.TRAILER_SIDE_KEEP then
            side = self.fpTrailerSide
        end
        if self.fpTrailerSideFor ~= t or side ~= self.fpTrailerSide then
            log("%s : ligne benne : flanc de la benne choisi (chargeur a %.1f m de l'axe de la benne)", nameOf(self.vehicle), math.abs(d))
        end
        self.fpTrailerSide = side
        self.fpTrailerSideFor = t
        self.fpTrailerSideAt = { x = cx, z = cz, sx = sx, sz = sz }
    end
    -- [FP-FIN Chargeur-benne-cote-relu 1.4.9.9]
    local side = self.fpTrailerSide
    local e = { x = cx + sx * side * w / 2, z = cz + sz * side * w / 2 }
    return e, -sx * side, -sz * side
end

function LoaderTask:getDriveStrategyToTrailerInit(dt)
    self.fpTrailerSideAt = nil -- [Chargeur-benne-cote-relu 1.4.9.9] côté relu à chaque départ vers la benne
    local e, dx, dz = self:fpTrailerLine()
    if e == nil then
        return UnloadBGATask.getDriveStrategyToTrailerInit(self, dt)
    end
    self.targetPoint = { x = e.x - dx * ADLoaderJob.TRAILER_LINE_START, z = e.z - dz * ADLoaderJob.TRAILER_LINE_START }
    return self:getDriveStrategyByAngle(self:getAngleToTarget(), true, dt)
end

-- [FP-DEBUT Chargeur-benne-manoeuvre 1.4.8.5]
-- (30/11 18h53, log 1.4.8.2) vers la benne : 3 fois « pas en face, recule » pour une fourche à 0,35 / 0,34 / 0,02 m
-- de la ligne (cap 33 / 26 / 18 deg) : départ trop près et trop décalé (4,5 m de côté à 14 m), recul de correction
-- toujours arrêté à 14 m. Manoeuvre refaite et réglée sur un banc hors jeu (le code de ce fichier, des centaines de
-- départs, machine rigide ou articulée, rayon / vitesse de braquage faux) :
-- 1. dos à la benne (cap > TRAILER_TURN_HEAD) : RECUL EN TOURNANT braqué à fond, l'avant du côté qui prend le moins
--    de profondeur ; fourche en position route ; rayon réel mesuré pendant l'arc et gardé pour la machine.
-- 2. marche avant sur une courbe qui arrive tangente à la ligne (voir fpForwardAim).
-- 3. fourche à TRAILER_CHECK_DIST m du bord sans être en face : UN recul vers la ligne (TRAILER_RECUL_MAX au plus).
-- Fin des reculs 1 et 3 : PRÉVISION. La marche avant qui suivrait est calculée d'ici (même loi de conduite, rayon,
-- articulation, vitesse de braquage, arrêt pour braquer). Recul 1 : un essai par image (« tourner encore de x deg
-- puis marche avant », PRED_TURNS), arrêt au cap du meilleur essai. Recul 3 : arrêt dès que la prévision arrive en
-- face au point de contrôle.
-- Chargeuse articulée : le cap de la partie avant saute quand le braquage change (log 18:53:11 -> 12 : cap -34 ->
-- -53 deg en 0,5 m). L'articulation est lue (cap avant - cap arrière) ; conduite et décisions sur le cap de la
-- machine entière ; à l'arrêt, part du saut prise par l'avant et vitesse de braquage mesurées et gardées.
-- À chaque changement de sens : arrêt TURN_HOLD ms, le temps de braquer.
ADLoaderJob.TURN_R_DEFAULT = 6       -- m : rayon de braquage si la machine n'en donne pas
ADLoaderJob.TURN_PHI_MAX = 135       -- deg : pas de marche avant tant que le cap dépasse cette valeur
ADLoaderJob.TURN_G_DEFAULT = 0.6     -- rad : articulation maxi si la machine n'en donne pas
ADLoaderJob.TURN_STEER_TIME = 1.5    -- s : du droit au braquage à fond, avant mesure
ADLoaderJob.AIM_MAX = 80             -- deg : angle d'approche de la ligne au plus
ADLoaderJob.AIM_R = 1.1              -- courbe de redressement : rayon de braquage x 1,1
ADLoaderJob.AIM_STRAIGHT = 1         -- m de ligne droite ajoutés à la courbe (plus le temps de braquage)
ADLoaderJob.PRED_STEP = 0.1          -- s : pas de la prévision
ADLoaderJob.PRED_STEPS = 350
ADLoaderJob.PRED_TURN_MAX = 140      -- deg : pas de marche avant prévue si elle doit tourner de plus que ça
ADLoaderJob.fpTurnR = ADLoaderJob.fpTurnR or setmetatable({}, { __mode = "k" })
ADLoaderJob.fpTurnRate = ADLoaderJob.fpTurnRate or setmetatable({}, { __mode = "k" })

local function fpWrap(a)
    while a > math.pi do
        a = a - 2 * math.pi
    end
    while a < -math.pi do
        a = a + 2 * math.pi
    end
    return a
end

-- recul en tournant, l'avant du côté side (+1 / -1) : cap de fin (rad) pour que l'arc avant finisse sur la ligne, et
-- profondeur (m) que prennent les deux arcs vers la benne (sert à choisir le côté)
local function fpTurnPlan(side, t, lat, Rr, Rf)
    local yNeed = -side * lat
    local phi1 = math.acos(math.max(-1, math.min(1, (Rf + Rr * math.cos(t) - yNeed) / (Rf + Rr))))
    phi1 = math.max(math.rad(ADLoaderJob.TURN_PHI_MIN), math.min(math.rad(ADLoaderJob.TURN_PHI_MAX), phi1))
    local sinTau = math.sin(math.abs(t))
    if t * side < 0 then
        sinTau = -sinTau -- l'avant est de l'autre côté : il faut passer par « dos à la benne »
    end
    -- écart qui resterait à rattraper en marche avant (cap de fin borné) : compté 3 fois dans la profondeur
    local rest = math.abs(yNeed - (Rf + Rr * math.cos(t) - (Rf + Rr) * math.cos(phi1)))
    return phi1, Rr * (math.sin(phi1) - sinTau) + Rf * math.sin(phi1) + 3 * rest
end

-- MARCHE AVANT vers la benne : écart de cap (rad) à donner au braquage. Cap voulu = angle d'approche de la ligne
-- d'après la distance à la ligne : AIM_MAX deg au loin, puis une courbe de redressement (rayon RA = rayon x
-- AIM_R, plus LS m de ligne droite pour le temps de braquage) qui arrive tangente à la ligne, sans la dépasser.
-- Même loi pour la conduite et pour la prévision.
-- PRÉVISION de la marche avant vers la benne depuis la pose (s, y, t) de la partie avant dans le repère de la ligne
-- (s < 0 avant le bord, y = cote, t = cap en rad), braquage g (articulation en rad, ou braquage -1..1 pour une
-- machine rigide), après hold s d'arrêt. Renvoie la cote de la fourche et le cap au point de contrôle, nil si elle
-- n'y arrive pas.
local function fpForwardAim(P, s, y, t, g)
    -- cap de la machine entière : articulée, celui qu'elle aurait une fois redressée sur place (le cap de la partie
    -- avant saute avec le braquage, pas celui-là)
    local tb = t - P.share * g
    local ay = math.abs(y)
    local sg = y > 0 and 1 or -1
    -- angle d'approche permis à cette distance de la ligne : RA (1 - cos a) + LS sin a = distance
    local a = math.max(0, P.phi + math.asin(math.max(-1, math.min(1, (ay - P.Ra) / P.hyp))))
    local ff = 0
    if a < P.aMax then
        -- sur la courbe de redressement : braquage d'avance (courbure de la courbe)
        ff = sg * P.lim * math.min(1, P.R * math.sin(a) / (P.Ra * math.sin(a) + P.Ls * math.cos(a)))
    else
        a = P.aMax
    end
    return fpWrap(-sg * a - tb) + ff
end

local function fpPredict(P, s, y, t, g, hold)
    local dtS = ADLoaderJob.PRED_STEP
    for i = 1, ADLoaderJob.PRED_STEPS do
        local e = (P.aim or fpForwardAim)(P, s, y, t, g)
        if i == 1 and math.abs(e) > math.rad(ADLoaderJob.PRED_TURN_MAX) then
            return nil -- demi-tour presque complet en marche avant : sens du braquage pas sûr, pas de départ d'ici
        end
        local gc = math.max(-1, math.min(1, e / P.lim)) * P.gmax
        local dg = math.max(-P.rate * dtS, math.min(P.rate * dtS, gc - g))
        g = g + dg
        local v = hold > 0 and 0 or P.v
        if P.vNear ~= nil and s + P.fork * math.cos(t) > -P.nearDist then
            v = P.vNear -- (entrée du silo : plus lent près de l'entrée)
        end
        hold = hold - dtS
        local td
        if P.art then
            td = (v * math.sin(g) + P.lr * dg / dtS) / (P.lf * math.cos(g) + P.lr)
        else
            td = v * g / P.R
        end
        s = s + v * math.cos(t) * dtS
        y = y + v * math.sin(t) * dtS
        t = fpWrap(t + td * dtS)
        if s + P.fork * math.cos(t) >= -P.check then
            return y + P.fork * math.sin(t), t
        end
    end
    return nil
end

-- PRÉVISION de la suite du recul en tournant (braqué à fond, l'avant du côté side) jusqu'à da rad de plus ; renvoie
-- la pose et le braquage à la fin
local function fpPredictBack(P, s, y, t, g, side, da)
    local dtS = ADLoaderJob.PRED_STEP
    local v = -P.vBack
    local turned = 0
    for _ = 1, ADLoaderJob.PRED_STEPS do
        if turned >= da then
            break
        end
        local dg = math.max(-P.rate * dtS, math.min(P.rate * dtS, side * P.gmax - g))
        g = g + dg
        local td
        if P.art then
            td = (v * math.sin(g) + P.lr * dg / dtS) / (P.lf * math.cos(g) + P.lr)
        else
            td = v * g / P.R
        end
        s = s + v * math.cos(t) * dtS
        y = y + v * math.sin(t) * dtS
        t = fpWrap(t + td * dtS)
        turned = turned + math.abs(td * dtS)
    end
    return s, y, t, g
end
ADLoaderJob.WIDE_MARGIN = 1.0                         -- m entre la fin du cercle et la ligne droite d'arrivée
ADLoaderJob.WIDE_R = 1.15                             -- cercle de la marche avant large : rayon de braquage x 1,15
ADLoaderJob.WIDE_LEAD = 0.6                           -- braquage d'avance : part du temps de braquage
ADLoaderJob.WIDE_IN = 2                               -- m : retour vers le cercle quand elle est dedans
local function fpWideAim(P, s, y, t, g)
    local Rw = P.R * ADLoaderJob.WIDE_R
    local sC = -(P.check + P.fork + ADLoaderJob.WIDE_MARGIN)
    local sg = y > 0 and 1 or -1
    local ds, dy = sC - s, -Rw + sg * y -- (repère miroir : machine du côté des cotes négatives)
    if s >= sC and dy < 0 then
        return fpForwardAim(P, s, y, t, g) -- cercle fini : loi habituelle
    end
    local D = math.sqrt(ds * ds + dy * dy)
    local tb = -sg * (t - P.share * g)
    local beta, ff = math.pi / 2, 1
    if D >= Rw then
        beta = math.asin(Rw / D)
        -- braquage d'avance : dès que la tangente est à moins de la distance parcourue pendant le braquage
        local x = math.sqrt(D * D - Rw * Rw)
        if x > ADLoaderJob.WIDE_LEAD * P.v * P.gmax / P.rate then
            ff = 0
        end
    else
        beta = beta + math.atan((Rw - D) / ADLoaderJob.WIDE_IN) -- dans le cercle : ressortir
    end
    local want = math.atan2(dy, ds) + beta
    return -sg * (fpWrap(want - tb) - ff * P.lim * P.R / Rw)
end

-- PRÉVISION d'un recul tout droit de b m (braquage ramené à 0) ; renvoie la pose et le braquage à la fin
local function fpPredictBackStraight(P, s, y, t, g, b)
    local dtS = ADLoaderJob.PRED_STEP
    local v = -P.vBack
    local done = 0
    while done < b do
        local dg = math.max(-P.rate * dtS, math.min(P.rate * dtS, -g))
        g = g + dg
        local td
        if P.art then
            td = (v * math.sin(g) + P.lr * dg / dtS) / (P.lf * math.cos(g) + P.lr)
        else
            td = v * g / P.R
        end
        s = s + v * math.cos(t) * dtS
        y = y + v * math.sin(t) * dtS
        t = fpWrap(t + td * dtS)
        done = done - v * dtS
    end
    return s, y, t, g
end
-- [FP-FIN Chargeur-benne-large 1.4.9.0]

local function fpPredScore(py, pt)
    if py == nil then
        return 99
    end
    return math.abs(py) / ADLoaderJob.PRED_TOL + math.abs(math.deg(pt)) / ADLoaderJob.PRED_HEAD
end

-- partie arrière : le composant le plus en arrière vu de la partie avant
function LoaderTask:fpRearNode()
    local v = self.vehicle
    local front = self:fpDirNode() or v.components[1].node
    if self.fpRearFor == front and self.fpRearMem ~= nil then
        return self.fpRearMem
    end
    local rear, rearZ = v.components[1].node, math.huge
    for _, c in ipairs(v.components) do
        if c.node ~= nil then
            local cx, cy, cz = getWorldTranslation(c.node)
            local _, _, lz = worldToLocal(front, cx, cy, cz)
            if lz < rearZ then
                rear, rearZ = c.node, lz
            end
        end
    end
    self.fpRearFor, self.fpRearMem = front, rear
    return rear
end

-- articulation (rad) : cap de la partie avant - cap de la partie arrière, + = l'avant vers les « cote » positives de
-- la ligne (dx, dz) ; 0 si la machine n'est pas articulée
function LoaderTask:fpArtAngle(node, dx, dz)
    if not articulated(self.vehicle) then
        return 0
    end
    local rear = self:fpRearNode()
    if rear == nil or rear == node then
        return 0
    end
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    local bx, _, bz = localDirectionToWorld(rear, 0, 0, 1)
    return fpWrap(math.atan2(bx * dz - bz * dx, bx * dx + bz * dz) - math.atan2(hx * dz - hz * dx, hx * dx + hz * dz))
end

-- rayon de braquage (m) : mesuré pendant un recul en tournant, sinon celui de la machine, sinon TURN_R_DEFAULT
function LoaderTask:fpTurnRadius()
    local v = self.vehicle
    local r = ADLoaderJob.fpTurnR[v]
    if r == nil then
        r = math.max(4, math.min(9, v.maxTurningRadius or ADLoaderJob.TURN_R_DEFAULT))
        if not self.fpTurnRLogged then
            self.fpTurnRLogged = true
            log("%s : rayon de braquage compte %.1f m (machine %s)", nameOf(v), r, tostring(v.maxTurningRadius))
        end
    end
    return r
end

-- modèle de la machine pour la prévision
function LoaderTask:fpTurnModel(forkAhead, into)
    local v = self.vehicle
    local P = into or self.fpTrModel or {} -- (une seule table, remplie à chaque appel)
    if into == nil then
        self.fpTrModel = P
    end
    P.R, P.fork, P.check, P.lim = self:fpTurnRadius(), forkAhead, ADLoaderJob.TRAILER_CHECK_DIST, math.rad(30)
    P.v, P.vBack, P.aMax = ADLoaderJob.TRAILER_LINE_SPEED / 3.6, ADLoaderJob.LINE_BACK_SPEED / 3.6, math.rad(ADLoaderJob.AIM_MAX)
    -- vitesse du braquage du jeu (par seconde)
    local steerSpeed = 1
    if v.getAISteeringSpeed ~= nil then
        local okS, x = pcall(v.getAISteeringSpeed, v)
        if okS and type(x) == "number" and x > 0 then
            steerSpeed = x * 1000
        end
    end
    P.art = articulated(v)
    if P.art then
        local spec = v.spec_articulatedAxis
        local guess = math.max(0.3, math.min(0.9, math.abs(spec.rotMax or ADLoaderJob.TURN_G_DEFAULT)))
        P.gmax = math.max(ADLoaderJob.fpTurnG[v] or 0, guess)
        local share = ADLoaderJob.fpTurnShare[v] or 0.5
        local total = P.R * math.sin(P.gmax)
        P.share = share
        P.lr = share * total
        P.lf = (total - P.lr) / math.cos(P.gmax)
        P.rate = ADLoaderJob.fpTurnRate[v]
        if P.rate == nil then
            P.rate = P.gmax / ADLoaderJob.TURN_STEER_TIME
            if type(spec.rotSpeed) == "number" and spec.rotSpeed ~= 0 then
                P.rate = math.max(0.15, math.min(3, math.abs(spec.rotSpeed) * steerSpeed))
            end
        end
    else
        P.share = 0
        P.gmax = 1
        P.rate = 1 / ADLoaderJob.TURN_STEER_TIME
        if type(v.maxRotTime) == "number" and v.maxRotTime > 0.05 then
            P.rate = math.max(0.2, math.min(5, steerSpeed / v.maxRotTime))
        end
    end
    -- courbe de redressement de la marche avant
    P.Ra = P.R * ADLoaderJob.AIM_R
    P.Ls = ADLoaderJob.AIM_STRAIGHT + P.v * (P.gmax / P.rate) / ADLoaderJob.AIM_R
    P.hyp = math.sqrt(P.Ra * P.Ra + P.Ls * P.Ls)
    P.phi = math.atan2(P.Ra, P.Ls)
    if not self.fpTurnModelLogged then
        self.fpTurnModelLogged = true
        log("%s : prevision : %s, rayon %.1f m, braquage maxi %.0f deg, %.0f deg/s", nameOf(v), P.art and "articulee" or "rigide", P.R,
            P.art and math.deg(P.gmax) or 0, P.art and math.deg(P.rate) or 0)
    end
    return P
end
ADLoaderJob.TRAILER_CHECK_DIST = 3
fpp.fpWrap, fpp.fpTurnPlan, fpp.fpForwardAim, fpp.fpPredict, fpp.fpPredictBack, fpp.fpWideAim = fpWrap, fpTurnPlan, fpForwardAim, fpPredict, fpPredictBack, fpWideAim -- [morceau]
fpp.fpPredictBackStraight, fpp.fpPredScore = fpPredictBackStraight, fpPredScore -- [morceau]
