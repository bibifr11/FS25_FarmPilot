-- [morceau] TrailerTurn : demi-tour vers la remorque. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf, lineCoords, fpWrap, fpTurnPlan, fpForwardAim = fpp.log, fpp.nameOf, fpp.lineCoords, fpp.fpWrap, fpp.fpTurnPlan, fpp.fpForwardAim -- [morceau]
local fpPredict, fpPredictBack, fpWideAim, fpPredictBackStraight, fpPredScore = fpp.fpPredict, fpp.fpPredictBack, fpp.fpWideAim, fpp.fpPredictBackStraight, fpp.fpPredScore -- [morceau]
ADLoaderJob.TRAILER_STOP_DIST = 6 -- m : fourche pas encore levée -> arrêt
ADLoaderJob.TURN_R_FWD = 1.25        -- choix du côté : rayon compté en marche avant = rayon x 1,25
ADLoaderJob.TURN_PHI_MIN = 60        -- deg : le recul en tournant ne descend pas sous ce cap
ADLoaderJob.TURN_GUARD = 6           -- m du bord de la benne : fin du recul en tournant
ADLoaderJob.TURN_HOLD = 1200         -- ms d'arrêt à chaque changement de sens
ADLoaderJob.TURN_SIDE_STOP = 1.5     -- m libres en diagonale arrière, côté où l'arrière part : en dessous, fin du recul en tournant
ADLoaderJob.TURN_SIDE_FREE = 1.0     -- m : en dessous, côté du recul choisi d'après la place libre
ADLoaderJob.TRAILER_BACK_CAP = 30    -- deg : cap voulu borné pendant le recul de correction
ADLoaderJob.TRAILER_BACK_K = 0.25    -- (1.4.8.8) recul de correction : gain sur l'écart (avant LINE_BACK_K, 0,25)
ADLoaderJob.TRAILER_BACK_MIN = 2     -- m reculés au moins
ADLoaderJob.TRAILER_BACK_MAX = 35    -- m du bord au plus
ADLoaderJob.TRAILER_RECUL_MAX = 3
ADLoaderJob.TURN_HOLD_MAX = 4000     -- ms au plus à attendre l'arrêt
ADLoaderJob.TURN_START_MAX = 10000   -- ms : pas reculé de 1 m après ce délai -> fin du recul en tournant
ADLoaderJob.PRED_TURNS = { 0, 3, 6, 10, 15, 20, 30, 40, 55, 70 } -- deg de plus essayés pendant le recul en tournant
ADLoaderJob.PRED_TOL = 0.6           -- m : prévision « en face » (1.4.8.8 : 0,4 -> 0,6, recul de rattrapage plus court ; TRAILER_TOL 0,8)
ADLoaderJob.PRED_HEAD = 9           -- deg (1.4.8.8 : 6 -> 9 ; TRAILER_HEAD 12)
ADLoaderJob.fpTurnG = ADLoaderJob.fpTurnG or setmetatable({}, { __mode = "k" })
ADLoaderJob.fpTurnShare = ADLoaderJob.fpTurnShare or setmetatable({}, { __mode = "k" })

-- [FP-DEBUT Chargeur-benne-large 1.4.9.0]
-- (30/11 20h20, log 1.4.8.6) cour courte : entrée du silo à 18 m en face de la benne, sortie du silo à 11,5 m de la
-- benne dos à elle. Recul en tournant de 5 m puis marche avant : arrivée à 3 m avec 31 deg de travers, recul de
-- correction de 16,6 m jusque dans le silo (68 s en tout). Reculer en tournant rapproche de la benne : il manque
-- 6 m de profondeur pour finir le demi-tour en une marche avant. Rejoué sur le banc hors jeu, puis :
-- si aucune fin du recul en tournant n'arrive en face, RECUL DE CÔTÉ : après l'arc, recul tout droit (la machine
-- est alors en travers : elle s'écarte de la ligne sans se rapprocher de la benne), jusqu'à ce que la prévision de
-- la marche avant LARGE arrive en face. Marche avant large : droit vers la tangente du cercle de redressement
-- (rayon x WIDE_R, fin à WIDE_MARGIN m avant le point de contrôle) — elle s'éloigne d'abord de la benne s'il le
-- faut — puis le cercle, puis la loi habituelle. Fourche gardée en position route jusqu'à la fin du cercle (plus
-- d'arrêt de levage en plein virage : log 20h20:41-46, 5 s d'arrêt, articulation revenue à 0, cap -44 -> -51 deg).
-- Seulement : machine articulée, et prévision habituelle très de travers (plus de WIDE_STD_HEAD deg ou WIDE_STD_Y m,
-- sinon le recul de correction est court). Pas de place derrière (capteurs) ou prévision jamais en face : suite
-- comme avant (marche avant, recul de correction). Banc (288 départs de cette cour, 11 à 14 m de la benne) :
-- recul de correction dans 22 cas au lieu de 288, 35 s au lieu de 45 ; il faut environ 20 m libres à côté de la
-- ligne ; avec un obstacle à 17 m, même durée qu'avant.
ADLoaderJob.WIDE_BACKS = { 2, 4, 6, 8, 10, 12 }       -- m de recul de côté essayés
ADLoaderJob.WIDE_TURNS = { 0, 5, 10, 15, 20, 30, 40, 50, 60 } -- deg de plus essayés avant le recul de côté
ADLoaderJob.WIDE_NEAR = 4.5                           -- m du bord de la benne : fin du recul de côté (machine en travers)
ADLoaderJob.WIDE_GUARD = 0.5                          -- m de marge sur WIDE_NEAR dans les essais
ADLoaderJob.WIDE_HEAD_MAX = 115                       -- deg : recul de côté seulement sous ce cap
ADLoaderJob.WIDE_SCORE = 1.3                          -- essai retenu : note au plus (2 = limite « en face »)
ADLoaderJob.WIDE_STOP_SCORE = 1.0                     -- fin du recul de côté : note de la prévision au plus
ADLoaderJob.WIDE_STD_Y = 2                            -- m, deg : recul de côté seulement si la prévision habituelle arrive plus
ADLoaderJob.WIDE_STD_HEAD = 20                        -- de travers que ça (sinon le recul de correction est court)
ADLoaderJob.WIDE_CREEP_COST = 3                       -- choix : + 3 x m dont le recul de côté rapproche de la benne
ADLoaderJob.WIDE_BACK_STOP = 1.5                      -- m libres derrière : fin du recul de côté (4 km/h)
ADLoaderJob.WIDE_TURN_COST = 0.3                      -- choix : m de recul de côté + 0,3 x m d'arc
ADLoaderJob.WIDE_BACK_MAX = 14                        -- m de recul de côté au plus
ADLoaderJob.LIFT_MOVE_HEAD = 30                       -- (1.4.9.2) deg : godet levé en roulant seulement sous ce cap
ADLoaderJob.WIDE_LIFT_HEAD = 15                       -- deg : fourche levée seulement sous ce cap

function LoaderTask:fpTrSetPhase(phase)
    self.fpTrPhase = phase
    self.fpTrHoldUntil = (g_time or 0) + ADLoaderJob.TURN_HOLD
    self.fpTrHoldMax = (g_time or 0) + ADLoaderJob.TURN_HOLD_MAX
    self.fpTrHoldCal = nil
    self.fpTrPred = nil
    self.fpTrPlan = nil
    self.fpBackStart = nil
    self.fpBackSince = nil
    self.fpBackWaitUntil = nil
    self.fpBackSensorSince = nil
    self.fpBackSensorLogged = nil
end

-- cap (deg) par rapport à la ligne benne, nil si pas de ligne
function LoaderTask:fpTrailerHead()
    local e, dx, dz = self:fpTrailerLine()
    local node = self:fpDirNode() or self.vehicle.components[1].node
    if e == nil or node == nil then
        return nil
    end
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    return math.deg(math.atan2(hx * dz - hz * dx, hx * dx + hz * dz))
end

-- vrai tant que la machine doit reculer en tournant (dos à la benne)
function LoaderTask:fpTrailerTurning()
    if self.fpTrPhase == "retourne" then
        return true
    end
    if self.fpTrPhase ~= nil or self.fpTrTurned then
        return false
    end
    local head = self:fpTrailerHead()
    return head ~= nil and math.abs(head) > ADLoaderJob.TRAILER_TURN_HEAD
end

-- place libre (m) du côté où l'arrière se déporte quand l'avant tourne du côté side ; nil sans capteurs
function LoaderTask:fpTurnClear(side, dx, dz, sp)
    if sp == nil or sp.lx == nil then
        return nil
    end
    -- l'arrière se déporte du côté opposé à l'avant
    local rx, rz = -side * (-dz), -side * dx
    if rx * sp.lx + rz * sp.lz > 0 then
        return math.min(sp.G, sp.ARG), true
    end
    return math.min(sp.D, sp.ARD), false
end

-- prévision depuis la pose courante, au plus toutes les PRED_TIME ms ; renvoie en face (bool), note (0 = parfait)
function LoaderTask:fpTrPredict(P, s, lat, t, g)
    local now = g_time or 0
    local m = self.fpTrPred
    if m ~= nil and now - m.at < ADLoaderJob.PRED_TIME then
        return m.ok, m.score, m.y, m.t
    end
    local py, pt = fpPredict(P, s, lat, t, g, ADLoaderJob.TURN_HOLD / 1000)
    m = { at = now, ok = false, score = 99, y = py, t = pt }
    if py ~= nil then
        m.score = math.abs(py) / ADLoaderJob.PRED_TOL + math.abs(math.deg(pt)) / ADLoaderJob.PRED_HEAD
        m.ok = math.abs(py) <= ADLoaderJob.PRED_TOL and math.abs(math.deg(pt)) <= ADLoaderJob.PRED_HEAD
    end
    self.fpTrPred = m
    return m.ok, m.score, m.y, m.t
end

-- pendant le recul en tournant : un essai par appel (« tourner encore de PRED_TURNS deg puis marche avant »), le
-- dernier = « marche avant d'ici ». Renvoie la raison d'arrêter, nil pour continuer.
function LoaderTask:fpTrTurnPlan(P, s, lat, t, g, side)
    local list = ADLoaderJob.PRED_TURNS
    local m = self.fpTrPlan
    if m == nil then
        m = { i = #list }
        self.fpTrPlan = m
    end
    local da = math.rad(list[m.i])
    local hold = ADLoaderJob.TURN_HOLD / 1000
    local tb = math.abs(t - P.share * g) -- cap de la machine entière
    local py, pt
    if da == 0 then
        py, pt = fpPredict(P, s, lat, t, g, hold)
    elseif tb - da >= math.rad(ADLoaderJob.TURN_PHI_MIN) then
        local bs, by, bt, bg = fpPredictBack(P, s, lat, t, g, side, da)
        if -bs >= ADLoaderJob.TURN_GUARD then
            py, pt = fpPredict(P, bs, by, bt, bg, hold)
        end
    end
    local sc = fpPredScore(py, pt)
    if m.best == nil or sc <= m.best then
        -- (à égalité, le moins tourné)
        m.best, m.bestCap, m.bestY, m.bestT = sc, tb - da, py, pt
    end
    if m.i > 1 then
        m.i = m.i - 1
    else
        -- tour d'essais fini : cap d'arrêt = celui du meilleur essai
        if m.best < 99 then
            m.stopCap, m.stopScore = m.bestCap, m.best
            m.stopY, m.stopT = m.bestY, m.bestT -- (1.4.9.0)
            self.fpTrPred = { at = g_time or 0, y = m.bestY, t = m.bestT, score = m.best }
        end
        m.i, m.best = #list, nil
    end
    if m.stopCap ~= nil and tb <= m.stopCap + math.rad(0.5) then
        return m.stopScore <= 2 and "prevision en face" or "prevision au mieux"
    end
    return nil
end

-- [FP-DEBUT Chargeur-benne-large 1.4.9.0]
-- pendant le recul en tournant : un essai par appel « tourner encore de WIDE_TURNS deg, reculer droit de WIDE_BACKS m,
-- puis marche avant large ». Tour d'essais fini : m.done, m.stopCap (cap d'arrêt de l'arc) si un essai arrive en face.
function LoaderTask:fpTrWidePlan(P, s, lat, t, g, side)
    local turns, backs = ADLoaderJob.WIDE_TURNS, ADLoaderJob.WIDE_BACKS
    local m = self.fpTrWideP
    if m == nil then
        m = { i = 1, j = 1 }
        self.fpTrWideP = m
    end
    local tb = math.abs(t - P.share * g)
    for _ = 1, 2 do
    local da, b = math.rad(turns[m.i]), backs[m.j]
    if tb - da >= math.rad(ADLoaderJob.TURN_PHI_MIN) then
        local bs, by, bt, bg = s, lat, t, g
        if da > 0 then
            bs, by, bt, bg = fpPredictBack(P, s, lat, t, g, side, da)
        end
        local sArc = bs
        bs, by, bt, bg = fpPredictBackStraight(P, bs, by, bt, bg, b)
        if -bs >= ADLoaderJob.WIDE_NEAR + ADLoaderJob.WIDE_GUARD then
            P.aim = fpWideAim
            local py, pt = fpPredict(P, bs, by, bt, bg, ADLoaderJob.TURN_HOLD / 1000)
            P.aim = nil
            -- (choix : le moins de recul de côté, sans se rapprocher de la benne)
            local cost = ADLoaderJob.WIDE_TURN_COST * da * P.R + b + ADLoaderJob.WIDE_CREEP_COST * math.max(0, bs - sArc)
            if fpPredScore(py, pt) <= ADLoaderJob.WIDE_SCORE and (m.best == nil or cost < m.best) then
                m.best, m.bestCap, m.bestB = cost, tb - da, b
            end
        end
    end
    m.j = m.j + 1
    if m.j > #backs then
        m.j = 1
        m.i = m.i + 1
        if m.i > #turns then
            m.i = 1
            m.done = true
            m.stopCap, m.stopB = m.bestCap, m.bestB
            m.best, m.bestCap, m.bestB = nil, nil, nil
            break
        end
    end
    end
    return m
end

-- vrai si, d'ici, un recul tout droit puis la marche avant large arrive en face
function LoaderTask:fpTrWideNow(P, s, lat, t, g)
    for _, b in ipairs(ADLoaderJob.WIDE_BACKS) do
        local bs, by, bt, bg = fpPredictBackStraight(P, s, lat, t, g, b)
        if -bs < ADLoaderJob.WIDE_NEAR + ADLoaderJob.WIDE_GUARD then
            return false
        end
        P.aim = fpWideAim
        local py, pt = fpPredict(P, bs, by, bt, bg, ADLoaderJob.TURN_HOLD / 1000)
        P.aim = nil
        if fpPredScore(py, pt) <= ADLoaderJob.WIDE_SCORE then
            return true
        end
    end
    return false
end
-- [FP-FIN Chargeur-benne-large 1.4.9.0]

function LoaderTask:getDriveStrategyToTrailer(dt)
    local e, dx, dz = self:fpTrailerLine()
    local node = self:fpDirNode() or self.vehicle.components[1].node
    if e == nil or node == nil then
        return UnloadBGATask.getDriveStrategyToTrailer(self, dt)
    end
    local v = self.vehicle
    local px, py, pz = getWorldTranslation(node)
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    local s, lat = lineCoords(e, dx, dz, px, pz)
    local headRad = math.atan2(hx * dz - hz * dx, hx * dx + hz * dz)
    local head = math.deg(headRad)
    local t = -headRad -- cap dans le repère de la ligne : + = l'avant vers les « cote » positives
    local sTip, latTip, forkAhead = s, lat, 0
    if self.shovel ~= nil and self.shovel.spec_shovel ~= nil and self.shovel.spec_shovel.shovelDischargeInfo ~= nil then
        local tx, _, tz = getWorldTranslation(self.shovel.spec_shovel.shovelDischargeInfo.node)
        sTip, latTip = lineCoords(e, dx, dz, tx, tz)
        forkAhead = MathUtil.vector2Length(tx - px, tz - pz)
    end
    local now = g_time or 0
    -- articulation lue : cap de la partie avant - cap de la partie arrière
    local g = 0
    local P = self:fpTurnModel(forkAhead)
    if P.art then
        g = self:fpArtAngle(node, dx, dz)
        if math.abs(g) > (ADLoaderJob.fpTurnG[v] or 0) and math.abs(g) > 0.2 and math.abs(g) < 1.0 then
            ADLoaderJob.fpTurnG[v] = math.abs(g)
        end
        -- à l'arrêt pour braquer : part du cap prise par la partie avant, vitesse de braquage (mesurées une fois par arrêt)
        local c = self.fpTrHoldCal
        local still = math.abs((v.lastSpeedReal or 0) * 3600) < 0.3
        if c == nil then
            if self.fpTrHoldUntil ~= nil and still then
                self.fpTrHoldCal = { at = now, g = g, t = t }
            end
        elseif not c.done and (now - c.at >= 600 or not still) then
            c.done = true
            local dgc, dtc = math.abs(fpWrap(g - c.g)), math.abs(fpWrap(t - c.t))
            if still and dgc > 0.1 and now - c.at <= 1000 then
                ADLoaderJob.fpTurnShare[v] = math.max(0.2, math.min(0.8, dtc / dgc))
                ADLoaderJob.fpTurnRate[v] = math.max(0.15, math.min(3, dgc / ((now - c.at) / 1000)))
                log("%s : braquage a l'arret mesure : articulation %.0f deg en %.1f s, la partie avant en prend %.0f %%", nameOf(v),
                    math.deg(dgc), (now - c.at) / 1000, 100 * ADLoaderJob.fpTurnShare[v])
                P = self:fpTurnModel(forkAhead)
            end
        end
    else
        -- braquage du jeu : + = à gauche ; ici + = l'avant vers les « cote » positives (à droite de la ligne)
        local rt = v.rotatedTime or 0
        local full = rt >= 0 and math.abs(v.maxRotTime or 1) or math.abs(v.minRotTime or 1)
        g = -math.max(-1, math.min(1, rt / math.max(0.01, full)))
    end
    local Rr = P.R
    local Rf = Rr * ADLoaderJob.TURN_R_FWD
    local sp = self:fpSpace()
    if self.fpTrLog == nil or now - self.fpTrLog >= ADLoaderJob.TRACE_TIME then
        self.fpTrLog = now
        self:fpSpaceLog(sp)
        log("%s : ligne benne : chargeur %.1f m du bord (cote %.2f m), fourche %.1f m (cote %.2f m), cap %.0f deg, articulation %.0f deg, phase %s",
            nameOf(v), -s, lat, -sTip, latTip, head, P.art and math.deg(g) or 0, self.fpTrPhase or "approche")
    end

    -- 1. dos à la benne : recul en tournant
    if self.fpTrPhase == nil and not self.fpTrTurned and math.abs(head) > ADLoaderJob.TRAILER_TURN_HEAD then
        -- côté où tourner l'avant : celui qui prend le moins de profondeur vers la benne ; pas la place pour
        -- l'arrière de ce côté -> l'autre ; égalité : la place libre, sinon l'avant vers la ligne
        local side = lat > 0 and -1 or 1
        local _, dP = fpTurnPlan(1, t, lat, Rr, Rf)
        local _, dM = fpTurnPlan(-1, t, lat, Rr, Rf)
        local cP, cM = self:fpTurnClear(1, dx, dz, sp), self:fpTurnClear(-1, dx, dz, sp)
        if cP ~= nil and cP < ADLoaderJob.SPACE_SWING_MIN then
            dP = dP + 100
        end
        if cM ~= nil and cM < ADLoaderJob.SPACE_SWING_MIN then
            dM = dM + 100
        end
        if dP < dM - 1 then
            side = 1
        elseif dM < dP - 1 then
            side = -1
        elseif math.abs(lat) < ADLoaderJob.TURN_SIDE_FREE and cP ~= nil and cM ~= nil and cP ~= cM then
            side = cP > cM and 1 or -1
        end
        self:fpTrSetPhase("retourne")
        self.fpTrSide = side
        local _, innerLeft = self:fpTurnClear(side, dx, dz, sp)
        self.fpTrInnerLeft = innerLeft -- côté (de la machine) vers lequel l'arrière part pendant l'arc
        self.fpTrArc = { t0 = now, len = 0 }
        self.fpTrStart = { x = px, z = pz }
        log("%s : ligne benne : dos a la benne (cap %.0f deg, cote %.2f m, %.1f m du bord), recule en tournant l'avant vers les cotes %s, rayon %.1f m (place cote arriere : %s m)",
            nameOf(v), head, lat, -s, side > 0 and "+" or "-", Rr, tostring(side > 0 and cP or cM))
    end
    if self.fpTrPhase == "retourne" then
        local side = self.fpTrSide
        -- rayon réel : longueur parcourue / angle tourné, une fois le braquage en place
        local arc = self.fpTrArc
        if arc.lx ~= nil then
            arc.len = arc.len + MathUtil.vector2Length(px - arc.lx, pz - arc.lz)
        end
        arc.lx, arc.lz = px, pz
        if arc.tA == nil and now - arc.t0 > ADLoaderJob.TURN_HOLD + 1500 then
            arc.tA = t
            arc.len = 0
        end
        local moved = MathUtil.vector2Length(px - self.fpTrStart.x, pz - self.fpTrStart.z)
        local tb = t - P.share * g -- cap de la machine entière (articulée : sans le saut de la partie avant)
        local onSide = tb * side > 0
        -- rayon réel, dès 25 deg tournés braquage en place : sert tout de suite à la prévision
        if arc.tA ~= nil then
            local turned = math.abs(fpWrap(t - arc.tA))
            if turned >= math.rad(25) and arc.len > 1 then
                arc.r = math.max(3, math.min(12, arc.len / turned))
                arc.turned = turned
                ADLoaderJob.fpTurnR[v] = arc.r
                if arc.planR == nil or math.abs(arc.r - arc.planR) > 0.3 then
                    arc.planR = arc.r
                    self.fpTrPlan = nil -- rayon changé : les essais repartent avec le bon
                end
            end
        end
        local why = nil
        if onSide and math.abs(tb) <= math.rad(ADLoaderJob.TURN_PHI_MIN) then
            why = "assez tournee"
        elseif -s < ADLoaderJob.TURN_GUARD then
            why = "trop pres de la benne"
        elseif moved >= 1 and sp ~= nil and sp.AR < ADLoaderJob.SPACE_BACK_STOP then
            why = string.format("plus que %.1f m libres derriere", sp.AR)
        elseif moved >= 1 and self:fpBackBlocked(dt) then
            why = "bloquee derriere"
        elseif moved < 1 and now - arc.t0 > ADLoaderJob.TURN_START_MAX then
            why = "ne recule pas"
        elseif moved >= 1 and sp ~= nil and self.fpTrInnerLeft ~= nil and (self.fpTrInnerLeft and sp.ARG or sp.ARD) < ADLoaderJob.TURN_SIDE_STOP then
            why = string.format("plus que %.1f m libres a l'arriere %s", self.fpTrInnerLeft and sp.ARG or sp.ARD, self.fpTrInnerLeft and "gauche" or "droit")
        elseif onSide and math.abs(tb) <= math.rad(ADLoaderJob.TURN_PHI_MAX) then
            -- prévision : la marche avant d'ici arrive en face, ou tourner plus ne ferait pas mieux -> on y va
            why = self:fpTrTurnPlan(P, s, lat, t, g, side)
            -- [FP-DEBUT Chargeur-benne-large 1.4.9.0] « au mieux » (pas en face) : d'abord chercher un recul de côté
            if why ~= "prevision en face" and P.art then -- (machines articulées seulement : réglé sur le banc pour elles)
                local pl = self.fpTrPlan
                if pl ~= nil and pl.stopScore ~= nil and (pl.stopScore <= 2 or (pl.stopY ~= nil
                    and math.abs(pl.stopY) <= ADLoaderJob.WIDE_STD_Y
                    and math.abs(math.deg(pl.stopT)) <= ADLoaderJob.WIDE_STD_HEAD)) then
                    -- (un arrêt « en face » est prévu plus loin sur l'arc, ou « au mieux » arrive presque en face : le
                    -- recul de correction sera court, rien à chercher)
                else
                    local w = self:fpTrWidePlan(P, s, lat, t, g, side)
                    if not w.done then
                        why = nil
                    elseif w.stopCap ~= nil then
                        why = nil
                        if math.abs(tb) <= w.stopCap + math.rad(0.5) then
                            why = "recul de cote"
                        end
                    end
                end
            end
            -- [FP-FIN Chargeur-benne-large 1.4.9.0]
        end
        -- [Chargeur-benne-large 1.4.9.0] arc fini près de la benne, machine en travers : recul de côté si un essai arrive en face
        if why == "trop pres de la benne" and P.art and onSide and math.abs(tb) <= math.rad(ADLoaderJob.WIDE_HEAD_MAX) and self:fpTrWideNow(P, s, lat, t, g) then
            why = "recul de cote"
        end
        if why ~= nil then
            if arc.r ~= nil then
                log("%s : rayon de braquage mesure %.1f m (%.1f m pour %.0f deg)", nameOf(v), arc.r, arc.len, math.deg(arc.turned))
            end
            local m = self.fpTrPred
            log("%s : ligne benne : recul en tournant fini (%s) : cap %.0f deg, cote %.2f m, %.1f m du bord, recule de %.1f m, prevision fourche cote %s m cap %s deg",
                nameOf(v), why, head, lat, -s, moved, m ~= nil and m.y ~= nil and string.format("%.2f", m.y) or "?",
                m ~= nil and m.t ~= nil and string.format("%.0f", -math.deg(m.t)) or "?")
            if why == "recul de cote" then
                -- [Chargeur-benne-large 1.4.9.0] même sens de marche : pas d'arrêt
                self.fpTrPhase = "cote"
                self.fpTrPred, self.fpTrPlan, self.fpTrWideP = nil, nil, nil
                self.fpBackStart, self.fpBackSince, self.fpBackWaitUntil, self.fpBackSensorSince, self.fpBackSensorLogged = nil, nil, nil, nil, nil
                self.fpTrCote = { x = px, z = pz, tb = tb }
            else
                self:fpTrSetPhase(nil)
                self.fpTrWideP = nil
            end
            self.fpTrTurned = true
        else
            -- braqué à fond, l'avant vers le côté choisi (le cap tourne toujours dans le même sens)
            local cmd = t - side * math.rad(60)
            local wx, wz = dx * math.cos(cmd) - dz * math.sin(cmd), dz * math.cos(cmd) + dx * math.sin(cmd)
            self.targetPoint = { x = px - wx * 10, z = pz - wz * 10 }
            return self.DRIVESTRATEGY_REVERSE
        end
    end

    -- [FP-DEBUT Chargeur-benne-large 1.4.9.0] recul de côté : tout droit, jusqu'à ce que la marche avant large arrive en face
    if self.fpTrPhase == "cote" then
        local c = self.fpTrCote
        local moved = MathUtil.vector2Length(px - c.x, pz - c.z)
        local why = nil
        if -s < ADLoaderJob.WIDE_NEAR then
            why = "trop pres de la benne"
        elseif moved >= ADLoaderJob.WIDE_BACK_MAX then
            why = "recul maxi"
        elseif sp ~= nil and sp.AR < ADLoaderJob.WIDE_BACK_STOP then
            why = string.format("plus que %.1f m libres derriere", sp.AR)
        elseif moved >= 1 and self:fpBackBlocked(dt) then
            why = "bloquee derriere"
        elseif moved >= 0.5 then
            P.aim = fpWideAim
            local _, sc = self:fpTrPredict(P, s, lat, t, g)
            P.aim = nil
            if sc <= ADLoaderJob.WIDE_STOP_SCORE then
                why = "prevision en face"
            elseif moved >= 2 and c.best ~= nil and c.best <= 1.6 and sc > c.best + 0.3 then
                why = "prevision en face, ne s'ameliore plus"
            end
            c.best = math.min(c.best or sc, sc)
        end
        if why ~= nil then
            local m = self.fpTrPred
            log("%s : ligne benne : recul de cote fini (%s) : cap %.0f deg, cote %.2f m, %.1f m du bord, recule de %.1f m, prevision fourche cote %s m cap %s deg",
                nameOf(v), why, head, lat, -s, moved, m ~= nil and m.y ~= nil and string.format("%.2f", m.y) or "?",
                m ~= nil and m.t ~= nil and string.format("%.0f", -math.deg(m.t)) or "?")
            self:fpTrSetPhase(nil)
            self.fpTrWide = true
        else
            self.targetPoint = { x = px - hx * 10, z = pz - hz * 10 } -- braquage ramené droit (comme la prévision)
            return self.DRIVESTRATEGY_REVERSE
        end
    end
    -- [FP-FIN Chargeur-benne-large 1.4.9.0]

    -- 3. recul de correction : jusqu'à ce que la prévision de la marche avant arrive en face
    if self.fpTrPhase == "recul" then
        local moved = (self.fpTrRecS or s) - s
        local why = nil
        if -s >= ADLoaderJob.TRAILER_BACK_MAX then
            why = "recul maxi"
        elseif moved >= 2 and sp ~= nil and sp.AR < ADLoaderJob.SPACE_BACK_STOP then
            why = string.format("plus que %.1f m libres derriere", sp.AR)
        elseif moved >= 2 and self:fpBackBlocked(dt) then
            why = "bloquee derriere"
        elseif moved >= ADLoaderJob.TRAILER_BACK_MIN then
            local ok = self:fpTrPredict(P, s, lat, t, g)
            if ok then
                why = "prevision en face"
            end
        end
        if why ~= nil then
            log("%s : ligne benne : recul fini a %.1f m (%s ; cote %.2f m, cap %.0f deg, recule de %.1f m), nouvelle approche",
                nameOf(v), -s, why, lat, head, moved)
            self:fpTrSetPhase(nil)
        else
            local rx, rz = px - hx * ADLoaderJob.LINE_BACK_AHEAD, pz - hz * ADLoaderJob.LINE_BACK_AHEAD
            local _, latR = lineCoords(e, dx, dz, rx, rz)
            local capMaxR = math.rad(ADLoaderJob.TRAILER_BACK_CAP)
            local wantR = math.max(-capMaxR, math.min(capMaxR, math.atan(ADLoaderJob.TRAILER_BACK_K * latR)))
            local wxR, wzR = dx * math.cos(wantR) - dz * math.sin(wantR), dz * math.cos(wantR) + dx * math.sin(wantR)
            self.targetPoint = { x = px - wxR * 10, z = pz - wzR * 10 }
            return self.DRIVESTRATEGY_REVERSE
        end
    elseif -sTip <= ADLoaderJob.TRAILER_CHECK_DIST and -sTip > 0
        and (math.abs(latTip) > ADLoaderJob.TRAILER_TOL or math.abs(head) > ADLoaderJob.TRAILER_HEAD) then
        if (self.fpTrRecN or 0) < ADLoaderJob.TRAILER_RECUL_MAX then
            self.fpTrRecN = (self.fpTrRecN or 0) + 1
            log("%s : ligne benne : pas en face (fourche cote %.2f m, cap %.0f deg), recul n°%d", nameOf(v), latTip, head, self.fpTrRecN)
            self:fpTrSetPhase("recul")
            self.fpTrWide = nil
            self.fpTrRecS = s
            self.targetPoint = { x = px - hx * 10, z = pz - hz * 10 }
            return self.DRIVESTRATEGY_REVERSE
        elseif not self.fpTrGiveUpLogged then
            self.fpTrGiveUpLogged = true
            log("%s : ligne benne : toujours pas en face apres %d reculs (fourche cote %.2f m, cap %.0f deg), vide comme ca",
                nameOf(v), self.fpTrRecN or 0, latTip, head)
        end
    end

    -- 2. marche avant : point de la ligne visé devant (même loi que la prévision)
    local aim = t + (self.fpTrWide and fpWideAim or fpForwardAim)(P, s, lat, t, g)
    local ax, az = dx * math.cos(aim) - dz * math.sin(aim), dz * math.cos(aim) + dx * math.sin(aim)
    self.targetPoint = { x = px + ax * 10, z = pz + az * 10 }
    return self.DRIVESTRATEGY_FORWARDS
end

-- [Chargeur-benne-large 1.4.9.0] vrai pendant le virage de la marche avant large (fourche encore loin de la benne)
function LoaderTask:fpWideTurning()
    if not self.fpTrWide or self.fpTrPhase ~= nil then
        return false
    end
    local head = self:fpTrailerHead()
    local d = self:fpForkTrailerDist()
    return head ~= nil and math.abs(head) > ADLoaderJob.WIDE_LIFT_HEAD and (d == nil or d > ADLoaderJob.TRAILER_STOP_DIST + 1)
end

-- fourche en position route pendant le recul en tournant (levée ensuite, comme avant)
function LoaderTask:driveToBGAUnload(dt)
    self.fpLiftMoving = nil -- (1.4.9.2)
    if not self.unloadToTrigger and self.targetTrailer ~= nil and (self:fpTrailerTurning() or self.fpTrPhase == "recul" or self.fpTrPhase == "cote" or self:fpWideTurning()) then
        -- (1.4.8.8) aussi pendant le recul de correction : log 1.4.8.6 20h18:10-28, godet monté puis redescendu
        -- (arrêts de 5 s) pendant le recul, à moins de 10 m de la benne
        self.shovelTarget = self.SHOVELSTATE_TRANSPORT
        if self.shovelState ~= self.shovelTarget then
            self.vehicle.ad.specialDrivingModule:stopVehicle()
            self.vehicle.ad.specialDrivingModule:update(dt)
            return
        end
        self.driveStrategy = self:getDriveStrategyToTrailer(dt)
        self:handleDriveStrategy(dt)
        return
    end
    -- [FP-DEBUT Chargeur-benne-leve-en-roulant 1.4.9.2]
    -- (30/11, log 1.4.8.6 20h20:41-46 et 20h21:23-29) godet levé à l'arrêt : 5 s d'arrêt à chaque approche de la
    -- benne. Maintenant levé EN ROULANT : dès que la fourche est à RAISE_DIST m de la benne et la machine presque
    -- en face (LIFT_MOVE_HEAD deg), à LIFT_MOVE_SPEED km/h au plus ; arrêt seulement si elle arrive à
    -- TRAILER_STOP_DIST m sans être en haut. Avant ce point : position route.
    if not self.unloadToTrigger and self.targetTrailer ~= nil and self.shovelState ~= self.SHOVELSTATE_BEFORE_UNLOAD then
        local d, head = self:fpForkTrailerDist(), self:fpTrailerHead()
        if d ~= nil and head ~= nil then
            if d <= ADLoaderJob.RAISE_DIST and (math.abs(head) <= ADLoaderJob.LIFT_MOVE_HEAD or d <= ADLoaderJob.TRAILER_STOP_DIST + 1) then
                self.shovelTarget = self.SHOVELSTATE_BEFORE_UNLOAD
            elseif self.shovelTarget ~= self.SHOVELSTATE_BEFORE_UNLOAD then
                self.shovelTarget = self.SHOVELSTATE_TRANSPORT
            end
            local lifting = self.shovelTarget == self.SHOVELSTATE_BEFORE_UNLOAD
            if (lifting and d < ADLoaderJob.TRAILER_STOP_DIST) or (not lifting and self.shovelState ~= self.shovelTarget) then
                -- pas encore en haut tout près de la benne, ou pas encore en position route : arrêt (comme avant)
                self.vehicle.ad.specialDrivingModule:stopVehicle()
                self.vehicle.ad.specialDrivingModule:update(dt)
                return
            end
            self.fpLiftMoving = lifting
            self.driveStrategy = self:getDriveStrategyToTrailer(dt)
            self:handleDriveStrategy(dt)
            -- (suite d'origine de UnloadBGATask.driveToBGAUnload)
            if self.inShovelRangeTimer:timer(self:getShovelInTrailerRange(), 350, dt) then
                self.action = self.ACTION_UNLOAD
            end
            if self.targetTrailer == nil or (self.trailerLeftCapacity or 1) <= 0.1 then
                self.action = self.ACTION_REVERSEFROMUNLOAD
                self.shovelTarget = self.SHOVELSTATE_BEFORE_UNLOAD
                self.shovel:setDischargeState(Dischargeable.DISCHARGE_STATE_OFF, true)
            end
            return
        end
    end
    -- [FP-FIN Chargeur-benne-leve-en-roulant 1.4.9.2]
    return UnloadBGATask.driveToBGAUnload(self, dt)
end
-- [FP-FIN Chargeur-benne-manoeuvre 1.4.8.5]
ADLoaderJob.TRAILER_TOL = 0.8
ADLoaderJob.TRAILER_HEAD = 12
ADLoaderJob.TRAILER_TURN_HEAD = 100 -- (1.4.8.5 : 60 -> 100) au-delà : recul en tournant pour se mettre face à la benne
-- [FP-FIN Chargeur-benne-recul 1.4.7.7]
-- [FP-FIN Chargeur-benne-face 1.4.7.4]
ADLoaderJob.SPACE_BACK_STOP = 3     -- m libres derrière : fin du recul de sortie
ADLoaderJob.SPACE_SWING_MIN = 5     -- m libres en diagonale arrière pour braquer en reculant
