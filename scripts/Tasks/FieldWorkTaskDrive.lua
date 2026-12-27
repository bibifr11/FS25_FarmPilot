-- [morceau] Drive : conduite d'un morceau de parcours. Suite de FieldWorkTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTask = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTask -- [morceau]
local F, log = fpp.F, fpp.log -- [morceau]
local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt -- [morceau]
FieldWorkTask.KEEP_ON_MS = 1000 -- ms : contrôle outil en route au travail

function FieldWorkTask:driveLeg(dt)
    if self.leg ~= nil and self.leg.hand ~= nil and self.driveHand ~= nil then -- [FP arracheuse-equerre]
        return self:driveHand(self.leg, dt)
    end
    local leg, g, io = self.leg, self.geo, self.io
    local px, pz, hx, hz = io:tractorPose()
    local ox, oz, ux, uz = io:toolPose()
    local kmh = io:speed()
    local cx, cz = px, pz
    if leg.mode == "tool" then
        cx, cz = ox, oz
    end
    -- [FP ventor-bras-1er-tour] lu par FieldWorkTaskPipeFold.lua
    io.longFront = self:longFront()
    local wr = self.wps[self.idx]
    if wr ~= nil and (wr.kind ~= "turn" or wr.rootEntry == true) then -- manœuvre d'angle : comme le morceau d'avant
        io.firstRing = wr.ring == 1 or wr.rootEntry == true
    end
    local s, e = F.Ref.project(leg.ref, cx, cz, leg.sHint, F.WINDOW)
    leg.sHint = s
    local ds = leg.lastS ~= nil and abs(s - leg.lastS) or 0
    leg.lastS = s
    local sEnd = leg.ref.sEnd

    -- garde-fou des manœuvres et reculs (pas des rangs en avant, ni du chemin du chercheur qui a ses propres règles) :
    -- jamais hors du champ (et de sa bordure permise), jamais loin du tracé en recul ou en détour
    local guarded = leg.reverse or leg.maneuver ~= nil or leg.label == "détour" or leg.label == "dégagement"
    if guarded and leg.label ~= "chemin" and leg.label ~= "approche" then
        local onField = io.onField
        local why = nil
        -- seulement au passage du bord (un tronçon commencé dehors, par ex. au bout d'un rang du plan, peut y revenir)
        local inT = onField == nil or onField(io, px, pz)
        local inO = onField == nil or not self:toolWatched() or onField(io, ox, oz) -- (17/11) coupe devant : voir toolWatched
        local wasT, wasO = leg.inT, leg.inO
        leg.inT, leg.inO = inT, inO
        -- recul du carré d'entrée prolongé hors du champ par l'entrée (plan, points entryBack) : sortie voulue
        local entryBack = leg.entryBack == true or (leg.reverse and not leg.virtual and leg.k1 ~= nil and self.wps[leg.k1] ~= nil and self.wps[leg.k1].entryBack == true)
        -- [FP arracheuse-recul-entree] passes d'entrée de l'arracheuse (avance et recul par le passage) : sortie voulue
        if not entryBack and not leg.virtual and leg.k1 ~= nil and self.wps[leg.k1] ~= nil and self.wps[leg.k1].rootEntry == true then
            entryBack = true
        end
        if leg.fieldOff then
            entryBack = true -- [FP angles-toutes-machines] « limité au champ » pas contrôlé pour cette manœuvre
        end
        if entryBack then
            -- rien : le tracteur sort par l'entrée, la coupe reste au bord
        elseif wasT == true and not inT and self.angleShortBack ~= nil and self:angleShortBack("bord du champ") then
            -- [FP arracheuse-angle-recul-place] recul de l'angle arrêté au bord : la suite est recalculée d'ici
        elseif wasT == true and not inT and leg.reverse and self:longFront() and s >= sEnd * FieldWorkTask.ANGLE_BACK_ENOUGH
            and self.queue ~= nil and self.queue[1] ~= nil and not self.queue[1].reverse
            and string.find(tostring(leg.label), "angle : recul", 1, true) == 1 then
            -- [FP ventor-angle-courbe] recul du nettoyage de l'angle presque fini et tracteur au bord : la passe suivante
            -- part d'ici, en avant (avant : manœuvre abandonnée, puis chemin cherché vers un point entouré d'obstacles)
            leg.stopped = true
            log("%s : %s : bord du champ atteint par le tracteur en (%.1f, %.1f) après %.1f m sur %.1f m : passe suivante d'ici",
                self:name(), tostring(leg.label), px, pz, s, sEnd)
        elseif wasT == true and not inT then
            why = string.format("tracteur hors du champ en (%.1f, %.1f)", px, pz)
        elseif wasO == true and not inO then
            why = string.format("outil hors du champ en (%.1f, %.1f)", ox, oz)
        elseif (leg.reverse or leg.virtual) and s > 0 and s < sEnd
            and abs(e) > ((leg.angle and not leg.reverse) and FieldWorkTask.OFF_PLAN or FieldWorkTask.MAX_DEVIATION) then -- angle en avant : comme un coin du plan
            why = string.format("%.1f m d'écart au tracé", abs(e))
        end
        if why ~= nil then
            io:hold(dt)
            self:onLeaveGuard(why)
            return
        end
    end

    -- [FP arracheuse-angle-recul-place] recul du nettoyage de l'angle : pas plus loin que le bord du champ pour l'arrière de
    -- la machine, dès qu'il est assez long pour la suite
    if leg.reverse and leg.angleBack ~= nil and not leg.stopped and self:angleRearOut(px, pz, hx, hz) then
        self:angleShortBack("arrière de la machine au bord du champ")
    end

    -- (18/11, champ 52 : bout de fourrière du plan à l'envers après une boucle, outil parti à 105 m de la ligne) :
    -- tronçon du plan en avant perdu, jamais de conduite à l'aveugle
    if not leg.virtual and not leg.reverse and abs(e) > FieldWorkTask.OFF_PLAN and s < sEnd then
        io:hold(dt)
        self:onLeaveGuard(string.format("%.1f m d'écart au plan", abs(e)))
        return
    end
-- [FP-DEBUT arracheuse-angle-rentrant-direct]
    -- virage d'un angle rentrant (en avant, sur l'outil) : loin de son chemin, arrêt et suite du plan, jamais de tours sur place
    if leg.innerTurn and s < sEnd and abs(e) > FieldWorkTask.INNER_LOST then
        io:hold(dt)
        self:onLeaveGuard(string.format("%.1f m d'écart au virage de l'angle rentrant", abs(e)))
        return
    end
-- [FP-FIN arracheuse-angle-rentrant-direct]

    if self:pathGuard(leg, px, pz, ox, oz) then io:hold(dt) return end -- (17/11) chemin / approche : jamais hors du champ + bordure, voir FieldWorkTaskApproach.lua

    -- point visé du plan (sauvegarde)
    if not leg.virtual then
        local k = leg.k1
        for i = leg.k0, leg.k1 do
            if F.legS(leg, i) > s + 0.01 then
                k = i
                break
            end
        end
        self.idx = k
        if leg.maneuverAt ~= nil and k >= leg.maneuverAt then
            self:noteManeuver(leg)
        end
        -- levée au point de levée (outil sur la ligne)
        if leg.mode == "tool" and self.toolCmd == "down" then
            for i = math.max(1, leg.k0 - 1), leg.k1 do
                if self.wps[i].raise and self.raisedAt ~= i and F.legS(leg, i) <= s + F.CUSP_TOL then
                    self.raisedAt = i
                    if not (self.wps[i].rootFinish and self.cornerFinishStart ~= nil and self:cornerFinishStart(i)) then -- [FP arracheuse-fin-rang-ramasseuse]
                        self:toolUp("fin du rang", i)
                    end
                    break
                end
            end
        end
        if leg.mode == "tool" and not leg.reverse and self.toolCmd == "down" then
            self:recordLateral(e, ds, kmh)
        end
    end

    -- recherche d'alignement : finie dès que tracteur et outil sont dans le même axe
    if leg.untilAligned and not leg.stopped then
        local gamma = abs(F.wrap(F.heading(hx, hz) - F.heading(ux, uz)))
        if gamma <= FieldWorkTask.ALIGN_HITCH then
            log("%s : aligné (attelage %.1f°) après %.1f m", self:name(), math.deg(gamma), max(0, s))
            leg.stopped = true
        end
    end

    -- bout du tronçon
    -- [FP manoeuvre-recul-jusqu-au-cap] arracheuse : recul de manœuvre au bout mais pas au cap : prolongé braqué
    if leg.cusp and not leg.stopped and s >= sEnd - F.CUSP_TOL and self:reverseToHeading(leg, dt, px, pz, hx, hz) then
        return
    end
    if leg.cusp then
        if s >= sEnd - F.CUSP_TOL or leg.stopped then
            leg.stopped = true
            io:hold(dt)
            -- [FP-DEBUT Fin-troncon-immobile] position immobile depuis STILL_MS = arrêté, même si la vitesse lue reste figée
            local still = false
            local now = io:now()
            local st = leg.still
            if st == nil or (px - st.x) * (px - st.x) + (pz - st.z) * (pz - st.z) > FieldWorkTask.STILL_DIST * FieldWorkTask.STILL_DIST then
                leg.still = { x = px, z = pz, t = now }
            elseif now - st.t >= FieldWorkTask.STILL_MS then
                still = true
            end
            if still and abs(kmh) > FieldWorkTask.STOPPED_KMH and not leg.stillLogged then
                leg.stillLogged = true
                log("%s : bout du tronçon : immobile depuis %.1f s (vitesse lue %.1f km/h, figée) : compté arrêté", self:name(),
                    (now - st.t) / 1000, kmh)
            end
            if abs(kmh) <= FieldWorkTask.STOPPED_KMH or still then
            -- [FP-FIN Fin-troncon-immobile]
                -- jamais de recul outil baissé
                local nextRev = self:nextLegReverse(leg)
                -- [FP arracheuse-fin-rang-ramasseuse] coin : outil gardé baissé pour l'avance de la ramasseuse (pas de
                -- recul outil baissé : levée avant le recul au repère, endLeg « cornerup »)
                if nextRev and self.cornerFin ~= nil and leg.k1 == self.cornerFin.i then
                    nextRev = false
                end
                if nextRev and self.toolCmd == "down" then
                    self:toolUp("avant un recul", self.idx)
                end
                if nextRev and not self:toolRaised() then
                    self:setState("outil")
                    self:noteWait("outil pas relevé avant le recul")
                    return
                end
                self:endLeg()
            end
            return
        end
    elseif s >= sEnd then
        self:endLeg()
        return
    end

    if leg.toolEv ~= nil and self:angleTool(leg, s, kmh) then -- [FP angles-toutes-machines] outil attendu avant de travailler
        io:hold(dt)
        self:setState("outil")
        self:noteWait("outil pas encore baissé au début du rang")
        return
    end
    local speed = self:legSpeed(leg, s)
    if leg.cusp then
        speed = F.stopSpeed(sEnd - s, speed)
    end
    local cap = self:handleLower(kmh)
    if self.leg ~= leg then -- [FP arracheuse-coupe-au-travail] recul au début du rang lancé
        io:hold(dt)
        return
    end
    -- [FP-DEBUT arracheuse-coupe-au-travail]
    if self.cutWatch ~= nil and self:cutWatch(leg) then
        io:hold(dt)
        if self.leg == leg then
            self:noteWait("coupe pas encore au travail")
        end
        return
    end
    -- [FP-FIN arracheuse-coupe-au-travail]
    -- vigne : pulvé laissé arrêté au départ / à la reprise, mis en route dès que le tracteur roule
    if self.vineSprayWait and self.io.keepToolOn ~= nil and self.io:speed() > 0.5 then
        self.vineSprayWait = nil
        local started = self.io:keepToolOn()
        log("%s : vigne : tracteur en mouvement, outil mis en route (%s)", self:name(), tostring(started))
    end
    -- [FP-DEBUT Outil-allume-au-travail 1.5.7.8] outil baissé au travail : remis en route s'il est arrêté (toutes les KEEP_ON_MS)
    if self.toolCmd == "down" and leg.mode == "tool" and self.io.keepToolOn ~= nil then
        local now = self.io:now()
        if now - (self.keepOnAt or -1e9) >= FieldWorkTask.KEEP_ON_MS then
            self.keepOnAt = now
            local started, refused = self.io:keepToolOn()
            if started ~= nil then
                log("%s : outil baissé mais arrêté : remis en route (%s)", self:name(), started)
            end
            if refused ~= nil and refused ~= self.keepOnRefused then
                log("%s : outil baissé mais arrêté, le jeu refuse la mise en route (%s)", self:name(), refused)
            end
            self.keepOnRefused = refused
        end
    end
    -- [FP-FIN Outil-allume-au-travail 1.5.7.8]
    if cap ~= nil then
        speed = min(speed, cap)
        if cap <= 0 then
            io:hold(dt)
            self:setState("outil")
            self:noteWait("outil pas encore baissé au début du rang")
            return
        end
    end
    if self.state == "outil" then
        self:startLegState(leg)
    end

    local frac
    local W, maxSteer = g.wheelBase, g.maxSteer
    if leg.reverse and leg.mode == "tool" then
        -- outil traîné en recul : angle d'attelage
        local look = max(F.LOOK_REVERSE_TOOL, 1.2 * ((g.L or 0) + 1))
        local gx, gz = F.Ref.point(leg.ref, s + look)
        local gamma
        local kappa = F.curvature(leg.ref, s, look)
        -- (28/11, champ 7, 728 + BiG Pack 1290 : h 0.7 L 4.0, zone de travail (pick-up) à 2.9 m derrière le tracteur,
        -- 1,8 m DEVANT l'essieu de la presse ; recul piloté sur le pick-up comme si c'était l'essieu : fin de recul à
        -- 2,7 m de côté, puis mise en portefeuille et 3 m d'écart) recul piloté sur l'essieu de l'outil, comme en avant
        -- (F.steerForwardTrailed) : point de travail ramené sur l'essieu, écart gx retiré
        local c = (g.behind or ((g.h or 0) + (g.L or 0))) - (g.h or 0) - (g.L or 0)
        local alx, alz = F.left(ux, uz)
        local ax, az = ox + ux * c - alx * (g.gx or 0), oz + uz * c - alz * (g.gx or 0)
        if FieldWorkTask.REVERSE_ON_AXLE then
            gx, gz = F.Ref.point(leg.ref, s + look - c)
        else
            ax, az = ox, oz
        end
        frac, gamma = F.steerReverseTrailed(ax, az, ux, uz, hx, hz, gx, gz, max(g.L or 0, 0.5), look, W, maxSteer, kappa, g.h or 0)
        local nowR = io.now ~= nil and io:now() or 0
        if nowR - (leg.revLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
            leg.revLogAt = nowR
            log("%s : recul traîné point %d : écart %.2f m, %.1f km/h, braquage %.2f, attelage %.1f°", self:name(), self.idx or 0, e or 0, kmh or 0,
                frac or 0, math.deg(gamma or 0))
        end
        if abs(gamma) > F.HITCH_STOP then
            log("%s : ATTENTION angle d'attelage %.0f° en recul (mise en portefeuille) : arrêt, avance pour se réaligner", self:name(),
                math.deg(gamma))
            io:hold(dt)
            self:straighten()
            return
        end
        if abs(gamma) > math.rad(20) then
            speed = min(speed, 1.5)
        end
    elseif leg.reverse then
-- [FP-DEBUT Recul-articule 1.4.3.1]
        -- machine articulée : pilotée depuis sa partie arrière, qui mène en recul (FieldWorkTaskGame : reversePose)
        local rx, rz, rhx, rhz, rW, rOff = nil, nil, nil, nil, nil, nil
        if io.reversePose ~= nil then
            rx, rz, rhx, rhz, rW, rOff = io:reversePose()
        end
        if rx ~= nil then
-- [FP-DEBUT Recul-articule2 1.4.3.2]
            -- visée à au moins RECUL_ARTIC_LOOK empattements : une longue articulée qui vise 3,5 m zigzague
            local tx, tz = F.Ref.point(leg.ref, s + rOff + max(F.LOOK_REVERSE, FieldWorkTask.RECUL_ARTIC_LOOK * rW))
            frac = F.steerReverse(rx, rz, rhx, rhz, tx, tz, rW, maxSteer)
-- [FP-DEBUT Recul-articule3 1.4.3.3]
            -- l'articulation suit en retard : braquage borné et recul lent, sinon elle se casse
            frac = F.clamp(frac, -FieldWorkTask.RECUL_ARTIC_STEER, FieldWorkTask.RECUL_ARTIC_STEER)
            speed = min(speed, FieldWorkTask.RECUL_ARTIC_KMH)
            local nowJ = io.now ~= nil and io:now() or 0
            if ADAutonomousManager ~= nil and ADAutonomousManager.log ~= nil and nowJ - (leg.articJournalAt or -1e9) >= 2000 then
                leg.articJournalAt = nowJ
                ADAutonomousManager.log("%s : recul articulé point %d : écart %.2f m, %.1f km/h, braquage %.2f, arrière à %.1f m, empattement %.1f m",
                    self:name(), self.idx or 0, e or 0, kmh or 0, frac or 0, rOff or 0, rW or 0)
            end
-- [FP-FIN Recul-articule3 1.4.3.3]
            local nowA = io.now ~= nil and io:now() or 0
            if nowA - (leg.articLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
                leg.articLogAt = nowA
                log("%s : recul articulé point %d : écart %.2f m, %.1f km/h, braquage %.2f, arrière à %.1f m, empattement %.1f m", self:name(),
                    self.idx or 0, e or 0, kmh or 0, frac or 0, rOff or 0, rW or 0)
            end
-- [FP-FIN Recul-articule2 1.4.3.2]
        else
-- [FP-FIN Recul-articule 1.4.3.1]
        local tx, tz = F.Ref.point(leg.ref, s + F.LOOK_REVERSE)
        frac = F.steerReverse(px, pz, hx, hz, tx, tz, W, maxSteer)
-- [FP-DEBUT Recul-articule 1.4.3.1]
        end
-- [FP-FIN Recul-articule 1.4.3.1]
    elseif leg.mode == "tool" and g.trailed then
        frac = self:steerTrailedForward(leg, s, e, ds, kmh, ox, oz, ux, uz, hx, hz) -- (17/11) sans oscillation, voir FieldWorkTaskFollow.lua
    elseif leg.mode == "tool" and leg.tref ~= nil and not self:rootCutLeads(leg, s) then -- [FP arracheuse-coupe-dirige]
        -- (1.2.1.3) outil porté baissé dans une manœuvre : le tracteur suit ses points (FieldWorkTaskFollow.buildLeg)
        local st = F.Ref.project(leg.tref, px, pz, leg.tsHint, F.WINDOW)
        leg.tsHint = st
        local tx, tz = F.Ref.point(leg.tref, st + F.LOOK_TURN)
        frac = F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer)
    elseif leg.mode == "tool" and self.opts ~= nil and self.opts.vineRows ~= nil and not g.trailed then
        -- (01/12, vigne 249 : arrive de travers à l'entrée des rangs) vigne, outil porté : le TRACTEUR suit la ligne
        -- (l'outil, dans son axe, suit derrière), jamais l'outil : le tracteur entre aligné dans le rang
        frac = self:steerVineTractor(leg, kmh, px, pz, hx, hz, ox, oz, ux, uz, e)
    elseif leg.mode == "tool" then
        -- l'outil suit la ligne : point visé décalé de la distance tracteur -> outil et de l'écart de l'outil
        -- (28/11, champ 13 : semoir derrière + cultivateur devant, zigzag, outil 2,65 m à côté en moyenne) distance
        -- tracteur -> outil SUIVI mesurée sur place : la fiche donne le milieu de l'ensemble (6,5 m devant à 3 m
        -- derrière : -1,8 m), le semoir suivi est 2,7 m derrière : le point visé tombait derrière le tracteur
        local behind = g.behind or 0
        local live = (px - ox) * hx + (pz - oz) * hz
        if abs(live - behind) > FieldWorkTask.BEHIND_LIVE_GAP then
            if not leg.behindLogged then
                leg.behindLogged = true
                log("%s : outil suivi à %.1f m derrière le tracteur (fiche de l'ensemble : %.1f m) : point visé calé sur l'outil suivi", self:name(), live, behind)
            end
            behind = live
        end
        local look = F.clamp(abs(kmh) / 3.6 * F.LOOK_TIME, F.LOOK_MIN, F.LOOK_MAX)
        -- (28/11, 1.3.6.8, champ 13, 7R + cultivateur avant + semoir arrière : rang 10 après le demi-tour, écart
        -- ±0,7 m et cap ±12° sans jamais s'amortir, visée 3,5 m) outil suivi mesuré sur place (ensemble AV+AR) :
        -- visée d'au moins LIVE_LOOK_WB empattements, plus loin en roulant vite ; les autres outils portés : inchangé
        if behind ~= (g.behind or 0) then
            look = max(look, FieldWorkTask.LIVE_LOOK_WB * (W or 2.8), abs(kmh) / 3.6 * F.LOOK_TIME + (W or 2.8))
        end
        local sT = s + look
        local lx0, lz0 = F.Ref.point(leg.ref, sT)
        local tdx, tdz = F.Ref.tangent(leg.ref, sT, 1.5)
        local lx, lz = F.left(tdx, tdz)
        local tpx, tpz = F.Ref.tangent(leg.ref, s, 1.5)
        local fb = 0
        -- (28/11, 1.3.6.9, champ 13 : outil avant suivi « cap outil 180° », correction toujours à 0) outil dont le repère
        -- regarde vers l'arrière (outil avant) : cap pris à 180° près
        local uA = abs(F.angle(tpx, tpz, ux, uz))
        if behind < 0 and uA > math.pi / 2 then
            uA = math.pi - uA
        end
-- [FP-DEBUT Outil-loin-devant]
        -- (16/12, champ 56, Varitron 470 : arracheur 9 m devant le point de conduite, « serpent » au 1er tour : écart
        -- -2,85 -> +4,85 m dans deux courbes de 9,2 m de rayon, point visé 6 m devant le point de conduite seulement,
        -- décalage intérieur plafonné à 3 m) outil suivi loin devant : point visé à « visée » devant l'OUTIL, décalage
        -- intérieur exact (le point de conduite roule sur le rayon √(R² - d²)), correction de l'écart gelée dans les
        -- courbes serrées (elle relance l'oscillation à la sortie)
        local farD = (behind <= -FieldWorkTask.FRONT_FAR) and -behind or nil
        local farKap = farD ~= nil and F.curvature(leg.ref, s - farD, farD + look) or 0
        local farBend = farD ~= nil and abs(farKap) > FieldWorkTask.FRONT_FAR_FB_CURV
        if uA <= math.rad(F.FB_HEADING_MAX) and not farBend then
-- [FP-FIN Outil-loin-devant]
            leg.fbInt = F.clamp(leg.fbInt - F.FB_INTEGRAL * e * ds, -F.FB_MAX, F.FB_MAX)
            fb = F.clamp(-F.FB_GAIN * e + leg.fbInt, -F.FB_MAX, F.FB_MAX)
        end
        local tx = lx0 + tdx * behind - lx * g.gx + lx * fb
        local tz = lz0 + tdz * behind - lz * g.gx + lz * fb
        -- (28/11, 1.3.6.9, champ 13 et 27 : « sort trop dans les angles », outil avant 5,4 m devant, écart -3,4 m dans les
        -- courbes de 13 m) outil suivi DEVANT le tracteur : le point visé recule sur la courbe (pas sur la tangente, qui
        -- sort à l'extérieur) et passe à l'intérieur de κ·d²/2 (le tracteur roule à l'intérieur de l'outil avant).
        -- Outil derrière : inchangé (le décalage extérieur de la tangente est juste)
-- [FP-DEBUT Outil-loin-devant]
        local farShift, farDirect, farBias = nil, nil, nil
        if farD ~= nil and FieldWorkTask.FRONT_ON_CURVE then
            local ax, az = F.Ref.point(leg.ref, sT)
            local adx, adz = F.Ref.tangent(leg.ref, sT, 1.5)
            local alx, alz = F.left(adx, adz)
            local shift = 0
            if abs(farKap) > 1e-4 then
                local R = 1 / abs(farKap)
                local Rr = (W or 2.8) / math.tan(max(maxSteer or math.rad(40), math.rad(10)))
                if R * R - farD * farD > Rr * Rr then
                    shift = R - math.sqrt(R * R - farD * farD)
                else
                    shift = R - Rr -- courbe plus serrée que ce que l'outil peut suivre : point de conduite au braquage maxi
                end
                shift = F.clamp(shift, 0, FieldWorkTask.FRONT_FAR_SHIFT_MAX) * (farKap > 0 and 1 or -1)
            end
            farShift = shift
            tx = ax + alx * (shift - g.gx + fb)
            tz = az + alz * (shift - g.gx + fb)
            -- (16/12, courbes de 9,2 m du champ 56 : un point de conduite qui vise un point ne laisse pas l'arracheur dans la
            -- courbe) outil loin devant sans décalage de côté : on pilote directement la direction de l'OUTIL. Un point
            -- d devant l'essieu arrière part de biais de b = atan(d·tan(braquage) / empattement) par rapport à la machine :
            -- braquage = celui qui donne à l'outil le cap de la ligne (pris un peu devant, retard des roues) + le retour sur
            -- la ligne sur FRONT_FAR_RETURN m. Le biais (jusqu'à ~65°) laisse l'outil tenir une courbe plus serrée que son
            -- rayon mini en continu.
            if abs(g.gx or 0) < 0.05 then
                local ldx, ldz = F.Ref.tangent(leg.ref, s + abs(kmh) / 3.6 * FieldWorkTask.FRONT_FAR_LEAD, 1.5)
                local llx, llz = F.left(ldx, ldz)
-- [FP-DEBUT arracheuse-suivi-coupe]
                -- (19/12, champ 56, Varitron 470 : coupe 0,7 à 1,6 m à droite de la ligne dans les courbes et à leur
                -- sortie, à 9-10 km/h ; la correction lente de l'écart calculée mais jamais appliquée ici) arracheuse
                -- seule : écart lent rattrapé (intégrale au mètre roulé, aussi dans les courbes), ajouté au retour
                local rootI = 0
                if g.cutLeads then
                    leg.rootInt = F.clamp((leg.rootInt or 0) - FieldWorkTask.ROOT_FOLLOW_INT * e * ds,
                        -FieldWorkTask.ROOT_FOLLOW_INT_MAX, FieldWorkTask.ROOT_FOLLOW_INT_MAX)
                    rootI = leg.rootInt
                end
                local phi = math.atan((-e + rootI) / FieldWorkTask.FRONT_FAR_RETURN)
-- [FP-FIN arracheuse-suivi-coupe]
                local cdx, cdz = ldx * math.cos(phi) + llx * math.sin(phi), ldz * math.cos(phi) + llz * math.sin(phi)
                local ms = max(maxSteer or math.rad(40), math.rad(10))
                local wb = max(W or 2.8, 0.5)
                local bMax = math.atan(farD * math.tan(ms) / wb)
                local b = F.clamp(F.angle(hx, hz, cdx, cdz), -bMax, bMax)
                farDirect = F.clamp(math.atan(wb * math.tan(b) / farD) / ms, -1, 1)
                farBias = b
            end
            if not leg.farLogged then
                leg.farLogged = true
                log("%s : outil suivi loin devant (%.1f m) : point visé devant l'outil, décalage intérieur exact dans les courbes", self:name(), farD)
            end
        elseif behind < 0 and FieldWorkTask.FRONT_ON_CURVE then
-- [FP-FIN Outil-loin-devant]
            local sA = sT + behind
            local ax, az = F.Ref.point(leg.ref, sA)
            local adx, adz = F.Ref.tangent(leg.ref, sA, 1.5)
            local alx, alz = F.left(adx, adz)
            local kap = F.curvature(leg.ref, sA, -behind)
            local shift = F.clamp(kap * behind * behind / 2, -FieldWorkTask.FRONT_SHIFT_MAX, FieldWorkTask.FRONT_SHIFT_MAX)
            tx = ax + alx * (shift - g.gx + fb)
            tz = az + alz * (shift - g.gx + fb)
        end
        frac = farDirect or F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer) -- [FP Outil-loin-devant]
        -- (28/11, champ 13) trace de suivi de l'outil porté (versions privées) : une ligne par seconde, outil baissé
        local now = io.now ~= nil and io:now() or 0
        if self.toolCmd == "down" and now - (leg.followLogAt or -1e9) >= FieldWorkTask.FOLLOW_LOG_MS then
            leg.followLogAt = now
            log("%s : suivi porté point %d : écart %.2f m, %.1f km/h, braquage %.2f, cap tracteur %.0f°, cap outil %.0f° (ligne), correction %.2f m, visée %.1f m, outil à %.1f m devant le tracteur",
                self:name(), self.idx or 0, e, kmh, frac or 0, math.deg(F.angle(tpx, tpz, hx, hz)), math.deg(F.angle(tpx, tpz, ux, uz)), fb, look,
                (ox - px) * hx + (oz - pz) * hz)
-- [FP-DEBUT Outil-loin-devant]
            if farD ~= nil then
                log("%s : outil loin devant point %d : rayon de la ligne %.1f m, %s", self:name(), self.idx or 0,
                    abs(farKap) > 1e-4 and 1 / abs(farKap) or 999, farDirect ~= nil and
                    string.format("direction de l'outil pilotée, biais outil/machine %.0f°%s", math.deg(farBias or 0),
                        g.cutLeads and string.format(", correction lente arracheuse %.2f m", leg.rootInt or 0) or "") or -- [FP arracheuse-suivi-coupe]
                    string.format("décalage intérieur %.2f m, correction %s", farShift or 0, farBend and "gelée (courbe)" or "active"))
            end
-- [FP-FIN Outil-loin-devant]
        end
    else
        local look = F.LOOK_TURN
        -- (23/11, 1.2.5.0) manœuvre du catalogue recalculée (demi-tour sur place, détour d'obstacle) : suivie comme une
        -- manœuvre du plan (visée courte), sinon elle coupe les courbes et dépasse au bout (essai : 1,6 m de trop)
        if (leg.virtual and not leg.catalog) or leg.kind == "link" then
            look = F.clamp(abs(kmh) / 3.6 * F.LOOK_TIME, F.LOOK_MIN, F.LOOK_MAX)
        end
        local tx, tz = F.Ref.point(leg.ref, s + look)
        frac = F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer)
    end
    speed = self:rootSteerWatch(leg, frac, speed, kmh, px, pz, hx, hz, dt) -- [FP manoeuvre-braquage-reel]
    io.pathAhead = (not leg.reverse and leg.mode ~= "tool") and { ref = leg.ref, s = s, t = io:now() } or nil -- (4/12) capteur avant le long du trajet prévu (FieldWorkTaskGame:frontRay)
    io:drive(dt, frac, speed, not leg.reverse)

    -- bloqué (sans arrêt demandé) : traité comme un obstacle
    if abs(kmh) < FieldWorkTask.STOPPED_KMH and speed > 1 then
        self.stuck = (self.stuck or 0) + dt
        if self.stuck >= FieldWorkTask.STUCK_TIME then
            self.stuck = 0
            log("%s : bloqué %.0f s sans avancer", self:name(), FieldWorkTask.STUCK_TIME / 1000)
            self:onObstacle(io:stuckObstacle(leg.reverse))
        end
    else
        self.stuck = 0
    end
end

-- outil traîné en avant sur sa ligne (F.steerForwardTrailed) : point visé selon la vitesse, part lente seulement
-- outil dans l'axe de la ligne
FieldWorkTask.FRONT_ON_CURVE = true -- (28/11, 1.3.6.9) outil suivi devant : point visé sur la courbe, décalé à l'intérieur
FieldWorkTask.FRONT_SHIFT_MAX = 3.0 -- m : décalage intérieur au plus
-- [FP-DEBUT Outil-loin-devant]
FieldWorkTask.FRONT_FAR = 7.0 -- m : outil suivi au moins aussi loin devant le point de conduite (arracheuse automotrice)
FieldWorkTask.FRONT_FAR_SHIFT_MAX = 6.0 -- m : décalage intérieur au plus, outil loin devant
FieldWorkTask.FRONT_FAR_FB_CURV = 1 / 30 -- 1/m : courbe plus serrée = correction de l'écart gelée, outil loin devant
FieldWorkTask.FRONT_FAR_RETURN = 3.0 -- m : outil loin devant, retour sur la ligne (écart rattrapé sur cette distance)
FieldWorkTask.FRONT_FAR_LEAD = 0.15 -- s : outil loin devant, cap de la ligne pris un peu devant (retard des roues)
-- [FP-DEBUT arracheuse-suivi-coupe]
FieldWorkTask.ROOT_FOLLOW_INT = 0.10 -- 1/m : arracheuse, part de l'écart de la coupe rattrapée lentement, par mètre roulé
FieldWorkTask.ROOT_FOLLOW_INT_MAX = 2.0 -- m : arracheuse, correction lente au plus
-- [FP-FIN arracheuse-suivi-coupe]
-- [FP-FIN Outil-loin-devant]
FieldWorkTask.LIVE_LOOK_WB = 2.0 -- (28/11, 1.3.6.8) ensemble AV+AR (outil suivi mesuré sur place) : visée au moins 2 empattements
FieldWorkTask.BEHIND_LIVE_GAP = 1.0 -- (28/11) m : outil porté suivi plus loin que ça de la fiche = distance mesurée sur place
FieldWorkTask.REVERSE_ON_AXLE = true -- (28/11) recul d'un outil traîné piloté sur l'essieu de l'outil, pas sur sa zone de travail
-- [FP-DEBUT Recul-articule2 1.4.3.2]
FieldWorkTask.RECUL_ARTIC_LOOK = 1.5 -- empattements : visée mini en recul d'une machine articulée
-- [FP-DEBUT Recul-articule3 1.4.3.3]
FieldWorkTask.RECUL_ARTIC_LOOK = 2.0 -- (14h06 « ça casse moins mais ça casse encore ») visée plus loin
FieldWorkTask.RECUL_ARTIC_STEER = 0.6 -- part du braquage maxi au plus, recul articulé
FieldWorkTask.RECUL_ARTIC_KMH = 3 -- km/h au plus, recul articulé
-- [FP-FIN Recul-articule3 1.4.3.3]
-- [FP-FIN Recul-articule2 1.4.3.2]
