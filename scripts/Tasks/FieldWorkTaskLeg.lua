-- [morceau] Leg : début et fin de chaque morceau de parcours. Suite de FieldWorkTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTask = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTask -- [morceau]
local F, log = fpp.F, fpp.log -- [morceau]
local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Tronçons
-- ------------------------------------------------------------------------------------------------------------
-- tronçon hors plan (chemin, approche, détour, recul de dégagement) ; cusp = arrêt précis au bout
function FieldWorkTask:virtualLeg(pts, reverse, mode, label, speed, cusp)
    local ref = F.Ref.new(pts)
    return { virtual = true, reverse = reverse, mode = mode, label = label, speed = speed, cusp = cusp ~= false and cusp or false, ref = ref }
end

function FieldWorkTask:queueLeg(leg)
    self.queue[#self.queue + 1] = leg
end

function FieldWorkTask:startLeg(leg)
    -- [FP-DEBUT Vigne-Y 1.6.5.8] recul braqué prévu par le plan (Y de vigne) : l'attelage est déjà ouvert au départ
    -- du recul, voulu ; pas d'avance d'alignement (elle déferait la manœuvre)
    if leg.reverse and leg.mode == "tool" and self.geo.trailed and not leg.aligned and not leg.virtual and leg.ref ~= nil
        and F.curvature ~= nil and self.opts ~= nil and self.opts.vineRows ~= nil then
        local okK, kap = pcall(F.curvature, leg.ref, 0, 3)
        if okK and kap ~= nil and abs(kap) > FieldWorkTask.Y_CURVE_MIN then
            leg.aligned = true
            log("%s : recul braqué prévu (courbure %.2f /m) : pas d'alignement avant", self:name(), kap)
        end
    end
    -- [FP-FIN Vigne-Y 1.6.5.8]
    if leg.reverse and leg.mode == "tool" and self.geo.trailed and not leg.aligned then
        leg.aligned = true
        if self:alignBefore(leg, "avant le recul") then
            return
        end
    end
    self.leg = leg
    -- projection cherchée près du début du tronçon (un tour de fourrière peut repasser près de son départ),
    -- sauf pour un tronçon rejoué après un redressement
    leg.sHint = leg.virtualReplay and leg.sHint or 0
    leg.startTime = self.io:now()
    leg.fbInt = 0
    leg.lastS = nil
    leg.stopped = false
    leg.inT, leg.inO = nil, nil
    if not leg.virtual then
        self:noteManeuver(leg)
        if leg.reverse then
            self:setState("recul")
        elseif leg.mode == "tool" then
            self:setState("rang")
        elseif leg.kind == "link" then
            self:setState("liaison")
        else
            self:setState("manoeuvre")
        end
    else
        if leg.reverse then
            self:setState("recul")
        else
            self:setState(leg.label == "chemin" and "chemin" or (leg.label == "approche" and "approche" or "manoeuvre"))
        end
    end
end

-- début d'une manœuvre du plan : nom, points, reculs (journal, statistiques). (18/11, champ 5 : « points 13 à 12,
-- 0 points ») tronçon de travail qui ne commence pas par la manœuvre (reprise en plein rang, coin arrondi travaillé
-- plus loin sur le tour) : manœuvre comptée depuis son premier point et dite quand on y arrive (FieldWorkTask:driveLeg)
function FieldWorkTask:noteManeuver(leg)
    if leg.maneuver == nil then
        return
    end
    local m0 = leg.k0
    while m0 <= leg.k1 and not F.isManeuverPoint(self.wps[m0]) do
        m0 = m0 + 1
    end
    if m0 > leg.k1 then
        return
    end
    if m0 > leg.k0 and m0 > self.idx then
        leg.maneuverAt = m0
        return
    end
    leg.maneuverAt = nil
    local w = self.wps[m0]
    if self.lastManeuverRow ~= w.row or self.lastManeuverStart == nil or m0 > self.lastManeuverEnd + 1 then
        local rev, n, k = 0, 0, m0
        while k <= #self.wps and F.isManeuverPoint(self.wps[k]) do
            if self.wps[k].reverse then
                rev = rev + sqrt((self.wps[k].x - self.wps[k - 1].x) ^ 2 + (self.wps[k].z - self.wps[k - 1].z) ^ 2)
            end
            n = n + 1
            k = k + 1
        end
        self.lastManeuverRow, self.lastManeuverStart, self.lastManeuverEnd = w.row, m0, k - 1
        self.maneuverInfo = { name = leg.maneuver, start = self.io:now(), k0 = m0, k1 = k - 1, rev = rev }
        self.stats.maneuvers = self.stats.maneuvers + 1
        self.stats.reverseM = self.stats.reverseM + rev
        log("%s : manœuvre %s après le rang %s (points %d à %d, %d points, %.0f m en recul)", self:name(), tostring(leg.maneuver), tostring(w.row),
            m0, k - 1, n, rev)
    end
end

-- tronçon fini : le suivant (file, sinon plan)
function FieldWorkTask:endLeg()
    local leg = self.leg
    self.leg = nil
    self.fpPrevRev = leg.reverse == true -- [FP manoeuvre-braquage-reel] sens du tronçon fini
    if leg.reverse then
        self:logReverseEnd(leg)
        -- [FP-DEBUT manoeuvre-recul-de-travers] arracheuse : recul de manœuvre fini trop de travers (cap > REV_END_MAX_DEG
        -- du tracé) : la suite de la manœuvre est recalculée depuis la vraie position vers le début du rang (sinon elle
        -- sort du tracé de 3 m, arrêt du garde-fou et chemin de repli)
        if self:reverseEndRecalc(leg) then
            return
        end
        -- [FP-FIN manoeuvre-recul-de-travers]
    end
    if leg.virtual then
        self.cutAfterTurn = true -- [FP arracheuse-coupe-au-travail] trajet hors plan fini, coupe pas encore baissée
        if leg.after == "vineturn" and self.obs ~= nil and self.invalidRecalc ~= nil then -- [FP Vigne-recul-au-piquet]
            self:invalidRecalc()
            return
        end
        if leg.toolEv ~= nil then -- [FP angles-toutes-machines] baisse ou levée pas encore faite au bout du tronçon
            self:angleToolEnd(leg)
        end
        if leg.angleDown and self.toolCmd ~= "down" then -- [FP arracheuse-nettoyage-angle] recul fini : outil rebaissé
            self:toolDown("nettoyage de l'angle", self.joinIdx)
        end
        if leg.after == "cornerup" then -- [FP arracheuse-fin-rang-ramasseuse] coin : levée avant le recul au repère
            self:toolUp("coin fini pour la ramasseuse", self.joinIdx)
        end
        if leg.after == "rootfinish" and self.obs ~= nil and self.rootFinishDone ~= nil then -- [FP arracheuse-fin-rang-ramasseuse]
            self:rootFinishDone(leg)
            return
        end
        if leg.after == "rootturn" and self.obs ~= nil and self.invalidRecalc ~= nil then -- [FP arracheuse-fin-rang-ramasseuse]
            local b1 = self.obs.invalid ~= nil and self.obs.invalid.b1 or nil
            if b1 ~= nil and self.rootKTurn ~= nil and self:rootKTurn(b1 + 1) then
                self.obs = nil
            else
                self:invalidRecalc()
            end
            return
        end
        if leg.after == "retry" and self.obs ~= nil then
            self:obstacleRecalc()
            return
        end
        if leg.rejoin ~= nil then
            self:startJoin(self.joinIdx or self.idx, leg.rejoin.zones, "suite du chemin au plus près")
            return
        end
        if #self.queue == 0 and self.joinIdx ~= nil and self.entryBackFrom ~= nil and self.entryBackAfterJoin ~= nil then
            self:entryBackAfterJoin() -- passe d'entrée rejointe plus loin : recul jusqu'au bord, voir FieldWorkTaskApproach.lua
        end
        if #self.queue == 0 and self.joinIdx ~= nil then
            self.idx = self.joinIdx
            self.joinIdx = nil
        end
    else
        self.idx = leg.k1 + 1
        if self.cornerFin ~= nil and self.cornerFinishLegs ~= nil and self:cornerFinishLegs(leg.k1) then -- [FP arracheuse-fin-rang-ramasseuse]
            return
        end
        if self.maneuverInfo ~= nil and leg.k1 >= self.maneuverInfo.k1 then
            local m = self.maneuverInfo
            log("%s : manœuvre %s finie en %.1f s", self:name(), tostring(m.name), (self.io:now() - m.start) / 1000)
            self.maneuverInfo = nil
        end
        -- (18/11) dernier tronçon du plan fini : état « fin » tout de suite (jamais « rang » avec un point au-delà du plan)
        if self.idx > #self.wps and #self.queue == 0 then
            self:finishPlan()
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Journal des rangs
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:startRowStats(i)
    self.rowStats = { row = (self.wps[i + 1] or self.wps[i]).row, i = i, n = 0, sum = 0, max = 0, maxSettled = 0, dist = 0, start = self.io:now(), kmh = 0,
        kind = self.wps[i].kind }
end

function FieldWorkTask:recordLateral(e, ds, kmh)
    local st = self.rowStats
    if st == nil or self.toolCmd ~= "down" then
        return
    end
    st.dist = st.dist + ds
    st.kmh = st.kmh + kmh * ds
    local a = abs(e)
    st.n, st.sum, st.max = st.n + 1, st.sum + a, max(st.max, a)
    if st.dist >= FieldWorkTask.SETTLE then
        st.maxSettled = max(st.maxSettled, a)
    end
end

function FieldWorkTask:endRowStats(i)
    local st = self.rowStats
    if st == nil then
        return
    end
    self.rowStats = nil
    self.stats.rows = self.stats.rows + 1
    self.stats.workM = self.stats.workM + st.dist
    self.stats.maxLateral = max(self.stats.maxLateral or 0, st.maxSettled)
    self.lastRow = st
    log("%s : %s %s fini au point %s : %.0f m en %.0f s, écart de l'outil max %.2f m (établi %.2f m), moyen %.2f m, %.1f km/h", self:name(),
        st.kind == "headland" and "tour de fourrière" or "rang", tostring(st.row), tostring(i), st.dist, (self.io:now() - st.start) / 1000, st.max,
        st.maxSettled, st.n > 0 and st.sum / st.n or 0, st.dist > 0 and st.kmh / st.dist or 0)
end

-- état affiché d'après le tronçon
function FieldWorkTask:startLegState(leg)
    if leg.reverse then
        self:setState("recul")
    elseif leg.virtual then
        self:setState(leg.label == "chemin" and "chemin" or (leg.label == "approche" and "approche" or "manoeuvre"))
    elseif leg.mode == "tool" then
        self:setState("rang")
    elseif leg.kind == "link" then
        self:setState("liaison")
    else
        self:setState("manoeuvre")
    end
end

-- le tronçon qui suit celui-ci est-il en recul
function FieldWorkTask:nextLegReverse(leg)
    if leg.virtual then
        local nxt = self.queue[1]
        if nxt ~= nil then
            return nxt.reverse == true
        end
        local k = self.joinIdx or self.idx
        return self.wps[k] ~= nil and self.wps[k].reverse == true
    end
    local w = self.wps[leg.k1 + 1]
    return w ~= nil and w.reverse == true
end
