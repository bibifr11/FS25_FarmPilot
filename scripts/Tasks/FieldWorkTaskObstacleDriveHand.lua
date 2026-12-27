-- [morceau] DriveHand : conduite pas à pas de la manœuvre. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log, yCopy, yMove, yRow = fpp.F, fpp.T, fpp.log, fpp.yCopy, fpp.yMove, fpp.yRow -- [morceau]
local yPsi, yFrac, eRevEnd, yZonePen, yZoneList, yBroadCands = fpp.yPsi, fpp.yFrac, fpp.eRevEnd, fpp.yZonePen, fpp.yZoneList, fpp.yBroadCands -- [morceau]
T.E_PRE_ADD = { 0, 0.5, 1, 2, 3, 4.5 } -- m ajoutés à l'avance qui finit l'arracheur juste avant le rang
T.E_RHO_TRY = { 1.05, 1.15, 1.3, 1.5, 1.75 } -- après le virage (rayon réel mesuré) : rayons de recul essayés
T.E_FREEZE = math.rad(10)    -- recul braqué : braquage gardé sous 10° de l'axe
T.E_BROAD_AFTER = 40         -- essais larges encore faits après le 1er qui tient, puis le meilleur est pris
T.E_REPLAN_PER_FRAME = 2     -- essais par image au recalcul (machine arrêtée, petits PC)
T.E_PLAN_BUDGET_MS = 6       -- ms de calcul par image au plus, machine arrêtée (essais enchaînés dans ce temps)
T.E_PLAN_MAX_PER_FRAME = 40  -- essais par image au plus
T.E_LAT_OK = 0.05            -- m : avance le long du bord finie quand le recul est prévu à 5 cm de l'axe
T.Y_IN_MAX = 25              -- m : main rendue au plus tard
T.Y_IN_FAST = 3              -- m : main rendue dès 3 m si outil au travail et machine bien dans l'axe
T.Y_IN_ROW = 0.3             -- m : milieu des repères à ça après le début du rang du plan : main rendue aussi (mêmes conditions)
T.Y_ALIGN_FAST = math.rad(2) -- ° : machine à 2° de l'axe au plus pour la main rendue tôt
T.Y_LAT_FAST = 0.10          -- m : milieu de la zone de travail à 10 cm de l'axe au plus pour la main rendue tôt
T.Y_ALIGN = math.rad(5)      -- machine dans l'axe à 5° près pour rendre la main
T.Y_SLOW = math.rad(15)      -- dernier bout du virage au pas
T.Y_FWD_KMH = 5
T.Y_SLOW_KMH = 2
T.Y_REV_KMH = 3
T.Y_IN_KMH = 3
T.Y_LOWER_LEAD = 0.5         -- m : baisse commandée quand l'avant de la zone de travail est à 0,5 m du début du rang
T.Y_LOST = 1.5               -- m : zone de travail à plus de 1,5 m de l'axe pendant l'entrée : abandon

-- arrêt puis tronçon suivant
local function eStop(self, io, dt)
    io:hold(dt)
    if math.abs(io:speed()) < 0.3 then
        self:endLeg()
    end
end

function T:driveHand(leg, dt)
    local h = leg.hand
    local Y = h.y
    local io = self.io
    local px, pz, hx, hz = io:tractorPose()
    local s = { x = px, y = -pz, th = F.heading(hx, hz) }
    if h.kind ~= "eplan" then
        self:radarTurnZones(Y, false, s) -- [FP arracheuse-demi-tour-radar]
    end
    io.pathAhead = nil
    if leg.ref ~= nil and leg.ref.n >= 2 and F.Ref.project ~= nil then -- partie déjà roulée effacée du dessin
        local okP, sP = pcall(F.Ref.project, leg.ref, px, pz, leg.sHint or 0, F.WINDOW)
        if okP and type(sP) == "number" then
            leg.sHint, leg.lastS = sP, sP
        end
    end
    if h.kind == "eplan" then
        io:hold(dt)
        if math.abs(io:speed()) >= 0.3 then
            return
        end
        if Y.start == nil then
            Y.start = yCopy(s)
            Y.why = {}
            Y.pen0 = {}
            for _, z in ipairs(yZoneList(Y)) do
                Y.pen0[z] = yZonePen(Y, s, z, 0)
            end
        end
        if Y.ew ~= nil and Y.ew.hold and self:rootEnginHold(Y) then -- [FP arracheuse-attend-engin]
            return
        end
        -- quelques essais par image (petits PC)
        local c
        local t0, nMin, n = T.vineClock(), ((Y.replans ~= nil or Y.broad) and T.E_REPLAN_PER_FRAME or 1), 0
        while n < T.E_PLAN_MAX_PER_FRAME and (n < nMin or (T.vineClock() - t0) * 1000 < T.E_PLAN_BUDGET_MS) do
            n = n + 1
            Y.ci = Y.ci + 1
            c = Y.cands[Y.ci]
            if c == nil then
                break
            end
            local r, why = self:eSim(Y, c)
            if r ~= nil and r.prefix then
                Y.prefixes[#Y.prefixes + 1] = r
            elseif r ~= nil and (Y.plan == nil or r.score < Y.plan.score) then
                Y.plan = r
                Y.firstOk = Y.firstOk or Y.ci
            elseif r == nil then
                Y.why[why or "?"] = (Y.why[why or "?"] or 0) + 1
            end
            if (Y.replans ~= nil or Y.broad) and Y.firstOk ~= nil and Y.ci - Y.firstOk >= T.E_BROAD_AFTER then
                c = nil -- assez d'essais larges après le 1er qui tient
                break
            end
        end
        if c ~= nil then
            return
        end
        if self:rootEnginWait(Y) then -- [FP arracheuse-attend-engin]
            return
        end
        local P = Y.plan
        -- [FP arracheuse-fin-rang-ramasseuse] après l'avance de fin de rang : seulement un demi-tour avec la marge
        -- habituelle ; sinon recul de l'avance et demi-tour calculé depuis la fin de la ligne (tous les essais)
        if P == nil and Y.replans == nil and not Y.offFallback and Y.cands0 ~= nil and (Y.finishBack ~= nil or Y.tight)
            and (Y.cropMode == true or Y.fieldMode == true) then
            -- [FP arracheuse-demi-tour-rapide] réglage sur Moyen : les essais habituels échouent : bascule Off tout de
            -- suite (essais habituels refaits sans contrôle), avant le recul de fin de rang et les essais larges
            Y.offFallback = true
            local t = {}
            for k, nb in pairs(Y.why) do
                t[#t + 1] = string.format("%s %d", k, nb)
            end
            Y.ci, Y.cands, Y.why = 0, Y.cands0, {}
            log("%s : demi-tour dans la fourrière : aucune solution (%s), réglage Moyen : bascule Off (%s%s), nouvel essai", self:name(), table.concat(t, ", "),
                Y.cropMode == true and "culture pas contrôlée" or "", Y.fieldMode == true and ((Y.cropMode == true and ", " or "") .. "bord du champ pas contrôlé") or "")
            return
        end
        if P == nil and Y.finishBack ~= nil and Y.replans == nil then
            self:kTurnAbort(h, "pas de demi-tour avec la marge habituelle après la fin du rang")
            return
        end
        if P == nil and not Y.tight and Y.replans == nil then
            -- rien avec la marge de braquage au recul : nouvel essai au plus juste (le recul braqué suit le rayon réel)
            Y.tight = true
            Y.ci = 0
            for _, cc in ipairs(Y.cands) do
                cc.rhoK = cc.rhoK or 1
            end
            log("%s : demi-tour dans la fourrière : aucune solution avec %.0f %% de marge de braquage au recul, nouvel essai au plus juste", self:name(), (T.E_RHO - 1) * 100)
            return
        end
        if P == nil and not Y.broad and Y.replans == nil then
            -- toujours rien : essais larges (droite avant ou arrière, virage d'un côté ou de l'autre, cap et rayons
            -- variés), comme après un obstacle
            Y.broad = true
            Y.ci = 0
            Y.cands = yBroadCands(Y, math.abs(yPsi(Y, Y.start)))
            log("%s : demi-tour dans la fourrière : aucune solution avec les essais habituels, %d essais larges", self:name(), #Y.cands)
            return
        end
        if P == nil and Y.replans == nil and not Y.prefixA then
            -- obstacle connu ou bord du champ sur le passage : demi-tour en deux temps. Avance et virage habituels
            -- jusqu'à E_PREFIX_BACK m de l'obstacle ou du bord, puis suite calculée depuis là (manœuvre de plus)
            Y.prefixA, Y.ci, Y.prefixes = true, 0, {}
            Y.cands = {}
            for _, k in ipairs(T.E_FWD_K) do
                for _, add in ipairs(T.E_PRE_ADD) do
                    for _, t1 in ipairs(T.E_T1) do
                        Y.cands[#Y.cands + 1] = { t1 = t1, add = add, side = Y.side, fwdK = k, stopAtZone = true }
                    end
                end
            end
            return
        end
        if P == nil and Y.prefixA and not Y.prefixB then
            Y.prefixB = true
            Y.prefixList = {}
            -- les arrêts les plus avancés dans le virage d'abord, 3 au plus
            table.sort(Y.prefixes, function(a, b) return a.t1 > b.t1 end)
            for i = 1, math.min(3, #Y.prefixes) do
                Y.prefixList[i] = Y.prefixes[i]
            end
        end
        if P == nil and Y.prefixB and #(Y.prefixList or {}) > 0 and not Y.prefixFound then
            -- suite depuis l'arrêt suivant de la liste (essais larges, quelques-uns par image)
            local pf = Y.prefixList[1]
            if Y.pcands == nil then
                Y.pcands, Y.pci = yBroadCands(Y, math.abs(yPsi(Y, pf.pose))), 0
                Y.pen0save = Y.pen0
                Y.pen0 = {}
                for _, z in ipairs(yZoneList(Y)) do
                    Y.pen0[z] = yZonePen(Y, pf.pose, z, 0)
                end
            end
            local t0, n = T.vineClock(), 0
            while n < T.E_PLAN_MAX_PER_FRAME and (n < T.E_REPLAN_PER_FRAME or (T.vineClock() - t0) * 1000 < T.E_PLAN_BUDGET_MS) do
                n = n + 1
                Y.pci = Y.pci + 1
                local cc = Y.pcands[Y.pci]
                if cc == nil then
                    break
                end
                cc.from = pf.pose
                local r = self:eSim(Y, cc)
                if r ~= nil and (Y.pbest == nil or r.score < Y.pbest.score) then
                    Y.pbest = r
                    Y.pfirst = Y.pfirst or Y.pci
                end
                if Y.pfirst ~= nil and Y.pci - Y.pfirst >= T.E_BROAD_AFTER then
                    Y.pci = #Y.pcands
                    break
                end
            end
            if Y.pci < #Y.pcands then
                return
            end
            Y.pen0 = Y.pen0save
            if Y.pbest ~= nil then
                Y.prefixFound = true
                pf.next = Y.pbest
                Y.plan = pf
                P = pf
            else
                table.remove(Y.prefixList, 1)
                Y.pcands, Y.pbest, Y.pfirst = nil, nil, nil
                return
            end
        end
        if P == nil and not Y.offFallback and (Y.replans ~= nil and Y.candsR or Y.cands0) ~= nil and (Y.cropMode == true or Y.fieldMode == true) then
            -- [FP arracheuse-demi-tour-fourriere] réglage sur Moyen : on a essayé, ça échoue : on bascule Off (culture et / ou
            -- bord du champ plus contrôlés pour ce demi-tour), essais habituels refaits. Strict : jamais
            Y.offFallback = true
            local t = {}
            for k, n in pairs(Y.why) do
                t[#t + 1] = string.format("%s %d", k, n)
            end
            Y.ci, Y.cands, Y.why = 0, (Y.replans ~= nil and Y.candsR or Y.cands0), {} -- recalcul après obstacle compris
            log("%s : demi-tour dans la fourrière : aucune solution (%s), réglage Moyen : bascule Off (%s%s), nouvel essai", self:name(), table.concat(t, ", "),
                Y.cropMode == true and "culture pas contrôlée" or "", Y.fieldMode == true and ((Y.cropMode == true and ", " or "") .. "bord du champ pas contrôlé") or "")
            return
        end
        if P == nil then
            local t = {}
            for k, n in pairs(Y.why) do
                t[#t + 1] = string.format("%s %d", k, n)
            end
            self:kTurnAbort(h, "pas la place dans la fourrière sans sortir du champ ni rouler la culture (" .. table.concat(t, ", ") .. ")")
            return
        end
        if P.prefix then
            -- deux temps : avance et virage jusqu'avant l'obstacle connu, puis suite recalculée sur place
            local first = self.queue[1]
            local rl = self:virtualLeg({ { x = px, z = pz }, { x = px + hx, z = pz + hz } }, false, "tractor", "demi-tour", F.TURN_SPEED, true)
            rl.hand = { kind = "erestart", y = Y, L = h.L, side = h.side, dx = h.dx, dz = h.dz }
            rl.detourL = h.L
            self.queue = { first, rl }
            self:yDrawRefs(Y)
            self:endLeg()
            local nx = P.next
            log("%s : demi-tour dans la fourrière calculé en deux temps (obstacle connu ou bord sur le passage) : %.1f m %s, virage %s de %d° au rayon %.1f m, arrêt %.1f m avant, puis suite recalculée sur place (prévue : %.1f m %s, virage de %d°, recul braqué %.1f m)",
                self:name(), math.abs(P.pre), P.pre >= 0 and "en avant" or "en arrière", P.side == h.side and "côté rang suivant" or "côté opposé",
                math.floor(P.t1 + 0.5), Y.R * P.fwdK, T.E_PREFIX_BACK, math.abs(nx.pre), nx.pre >= 0 and "en avant" or "en arrière", nx.t1, nx.rv)
            return
        end
        self:yDrawRefs(Y)
        self:endLeg()
        log("%s : demi-tour dans la fourrière calculé : %.1f m %s, virage %s de %d° au rayon %.1f m, %.1f m %s le long du bord, recul braqué %.1f m (rayon %.1f m), recul droit %.1f m, machine prévue droite à %.2f m de l'axe (%d essai(s))",
            self:name(), math.abs(P.pre), P.pre >= 0 and "en avant" or "en arrière", P.side == h.side and "côté rang suivant" or "côté opposé", P.t1,
            Y.R * P.fwdK, math.abs(P.L), P.L >= 0 and "en avant" or "en arrière", P.rv, P.rho, P.back, P.e, #Y.cands)
        return
    end
    if h.kind == "erestart" then
        io:hold(dt)
        if math.abs(io:speed()) >= 0.3 then
            return
        end
        Y.replans = Y.replans or 0
        Y.cands = yBroadCands(Y, math.abs(yPsi(Y, s)))
        log("%s : demi-tour dans la fourrière : arrêt avant l'obstacle ou le bord (machine à %.0f° de l'axe), suite recalculée (%d essais)",
            self:name(), math.deg(math.abs(yPsi(Y, s))), #Y.cands)
        self:rootKRequeue(h, Y)
        return
    end
    local P = Y.plan
    if h.kind == "efwd" then
        if h.prev == nil then
            h.prev, h.turned, h.dist, h.px, h.pz, h.pre = s.th, 0, 0, px, pz, 0
        end
        local step = math.sqrt((px - h.px) ^ 2 + (pz - h.pz) ^ 2)
        h.px, h.pz = px, pz
        if h.pre < math.abs(P.pre) - 0.1 then
            local dir = P.pre >= 0 and 1 or -1
            h.pre = h.pre + step
            h.prev = s.th
            leg.reverse = dir < 0 -- capteur arrière en recul
            local s2 = yCopy(s)
            yMove(s2, math.max(0, math.min(0.5, math.abs(P.pre) - h.pre)) * dir, 0) -- jamais au-delà de l'avance prévue
            local ok, why = self:yOk(Y, s2)
            if not ok then
                io:hold(dt)
                self:kTurnRetry(h, (dir > 0 and "avance" or "recul") .. " droit : " .. why)
                return
            end
            io:drive(dt, F.clamp(-F.wrap(s.th - Y.start.th) * 3 * dir, -1, 1), dir > 0 and T.Y_FWD_KMH or T.Y_REV_KMH, dir > 0)
            return
        end
        leg.reverse = false
        h.turned = h.turned + F.wrap(s.th - h.prev) * P.side
        h.prev = s.th
        h.dist = h.dist + step
        h.fracDist = (h.fracDist or 0) + step * math.abs(h.frac or (1 / (P.fwdK or 1)))
        local rem = math.rad(P.t1) - h.turned
        if h.ending or rem <= T.E_DONE then
            if not h.ending then
                h.ending = true
                if h.turned > 0.3 then
                    local Rm = h.dist / h.turned
                    Y.R = Rm * h.fracDist / math.max(h.dist, 0.1) -- braquage maxi estimé (braquage moyen utilisé)
                    if (P.fwdK or 1) == 1 then
                        self.ktR = Y.R
                        if self.vehicle ~= nil then
                            self.vehicle.fpKtR = Y.R -- rayon réel gardé pour les demi-tours suivants (même après relance)
                        end
                    end
                    log("%s : demi-tour dans la fourrière, virage fini : %.0f° tournés sur %.1f m (rayon réel %.1f m, braquage maxi estimé %.1f m)",
                        self:name(), math.deg(h.turned), h.dist, Rm, Y.R)
                end
            end
            eStop(self, io, dt)
            return
        end
        local ok, why = self:yOk(Y, s)
        if not ok then
            io:hold(dt)
            self:kTurnRetry(h, "virage : " .. why)
            return
        end
        -- rayon tenu : braquage corrigé par le rayon mesuré depuis le début du virage (machine qui tourne plus large
        -- ou plus court que prévu)
        local frac = 1 / (P.fwdK or 1)
        if h.turned > math.rad(15) and h.dist > 1 then
            local Rm = h.dist / h.turned
            frac = (h.fracDist / h.dist) * Rm / (Y.R * (P.fwdK or 1))
        end
        h.frac = F.clamp(frac, 0.3, 1)
        io:drive(dt, P.side * h.frac, rem < T.Y_SLOW and T.Y_SLOW_KMH or T.Y_FWD_KMH, true)
        return
    end
    if h.kind == "estr" then
        -- suite recalculée au rayon réel mesuré, depuis la pose réelle : un rayon de recul essayé par image
        if h.rhoK == nil then
            io:hold(dt)
            if math.abs(io:speed()) >= 0.3 then
                return
            end
            h.k = (h.k or 0) + 1
            local k = T.E_RHO_TRY[h.k]
            if k ~= nil then
                local r = self:eSim(Y, { t1 = 0, pre = 0, side = P.side, from = s, rhoK = k, mg = T.E_MARGIN_LATE })
                if r ~= nil and (h.best == nil or r.score < h.best.score) then
                    h.best, h.bestK = r, k
                end
                return
            end
            if h.best == nil then
                self:kTurnRetry(h, string.format("pas la place pour le recul au rayon réel %.1f m", Y.R))
                return
            end
            h.rhoK = h.bestK
            h.best.t1, h.best.pre, h.best.side, h.best.fwdK = P.t1, P.pre, P.side, P.fwdK
            Y.plan = h.best
            P = h.best
            self:yDrawRefs(Y)
            log("%s : demi-tour dans la fourrière, suite au rayon réel %.1f m : %.1f m %s le long du bord, recul braqué %.1f m (rayon %.1f m), recul droit %.1f m",
                self:name(), Y.R, math.abs(P.L), P.L >= 0 and "en avant" or "en arrière", P.rv, P.rho, P.back)
        end
        -- le long du bord : arrêt quand le recul braqué (rayon prévu) finit sur l'axe
        local rho = Y.R * h.rhoK
        local eEnd, psi = eRevEnd(Y, s, rho)
        local sp = math.sin(psi)
        local Lr = math.abs(sp) > 0.2 and -eEnd / sp or 0
        if h.dir == nil then
            h.dir = Lr >= 0 and 1 or -1
            h.th0 = s.th
            h.dist, h.px, h.pz = 0, px, pz
        end
        h.dist = h.dist + math.sqrt((px - h.px) ^ 2 + (pz - h.pz) ^ 2)
        h.px, h.pz = px, pz
        if h.ending or Lr * h.dir <= T.E_LAT_OK or h.dist > math.abs(P.L) + 5 then
            if not h.ending then
                h.ending = true
                log("%s : demi-tour dans la fourrière, %.1f m %s le long du bord (prévu %.1f m), recul prévu à %.2f m de l'axe",
                    self:name(), h.dist, h.dir > 0 and "en avant" or "en arrière", math.abs(P.L), eEnd)
            end
            eStop(self, io, dt)
            return
        end
        local s2 = yCopy(s)
        yMove(s2, math.max(0, math.min(0.5, Lr * h.dir)) * h.dir, 0) -- jamais au-delà de la droite prévue
        local ok, why = self:yOk(Y, s2)
        if not ok then
            h.ending = true
            log("%s : demi-tour dans la fourrière, le long du bord arrêté (%s) à %.1f m, recul prévu à %.2f m de l'axe", self:name(), why, h.dist, eEnd)
            eStop(self, io, dt)
            return
        end
        local hold = F.clamp(-F.wrap(s.th - h.th0) * 3 * h.dir, -1, 1) -- en recul, braquage inversé pour tenir le cap
        leg.reverse = h.dir < 0 -- capteur arrière en recul
        io:drive(dt, hold, math.abs(Lr) < 1.5 and T.Y_SLOW_KMH or T.Y_REV_KMH, h.dir > 0)
        return
    end
    if h.kind == "erev" then
        if h.dist == nil then
            h.dist, h.px, h.pz = 0, px, pz
        end
        h.dist = h.dist + math.sqrt((px - h.px) ^ 2 + (pz - h.pz) ^ 2)
        h.px, h.pz = px, pz
        local psi = yPsi(Y, s)
        if not h.ending and (math.abs(psi) <= T.E_DONE or (h.sg ~= nil and psi * h.sg < 0) or h.dist > T.E_REV_MAX) then
            h.ending = true
            local _, e = yRow(Y, s, 0)
            log("%s : demi-tour dans la fourrière, recul braqué fini : %.1f m (prévu %.1f m), machine à %.1f° de l'axe, %.2f m de l'axe",
                self:name(), h.dist, P.rv, math.deg(psi), e)
        end
        if h.ending then
            eStop(self, io, dt)
            return
        end
        -- rayon qui finit sur l'axe, recalculé à chaque image ; sous E_FREEZE, braquage gardé
        local sg = psi >= 0 and 1 or -1
        h.sg = h.sg or sg
        if math.abs(psi) > T.E_FREEZE or h.frac == nil then
            local _, e = yRow(Y, s, 0)
            local den = sg * (1 - math.cos(psi))
            local rho = den ~= 0 and e / den or -1
            local frac
            if rho <= 0 then
                frac = sg
            else
                frac = sg * F.clamp(Y.R / rho, 0, 1)
            end
            h.frac = frac
        end
        local frac = h.frac
        if math.abs(psi) <= T.E_FREEZE and math.abs(frac) < 0.15 then
            frac = sg * 0.15
        end
        local s2 = yCopy(s)
        yMove(s2, -0.5, frac / Y.R)
        local ok, why = self:yOk(Y, s2, true)
        if not ok then
            io:hold(dt)
            self:kTurnRetry(h, "recul braqué : " .. why)
            return
        end
        leg.reverse = true
        io:drive(dt, frac, math.abs(psi) < T.Y_SLOW and T.Y_SLOW_KMH or T.Y_REV_KMH, false)
        return
    end
    if h.kind == "eback" then
        local aF = yRow(Y, s, Y.fk or Y.fm)
        if h.dist == nil then
            h.dist, h.px, h.pz = 0, px, pz
        end
        h.dist = h.dist + math.sqrt((px - h.px) ^ 2 + (pz - h.pz) ^ 2)
        h.px, h.pz = px, pz
        if h.ending or aF <= -T.E_GAP or h.dist > T.E_BACK_MAX then
            if not h.ending then
                h.ending = true
                if h.dist > 0.2 then
                    log("%s : demi-tour dans la fourrière, recul droit dans l'axe : %.1f m, arracheur à %.1f m du début du rang", self:name(), h.dist, -aF)
                end
            end
            eStop(self, io, dt)
            return
        end
        local s2 = yCopy(s)
        yMove(s2, -0.5, 0)
        local ok, why = self:yOk(Y, s2)
        if not ok then
            h.ending = true
            log("%s : demi-tour dans la fourrière, recul droit arrêté (%s) : arracheur %.1f m dans le rang", self:name(), why, aF)
            eStop(self, io, dt)
            return
        end
        -- recul droit : cap tenu sur l'axe (en recul, roues à gauche = cap vers la droite)
        leg.reverse = true
        io:drive(dt, F.clamp(yPsi(Y, s) * 3, -1, 1), T.Y_SLOW_KMH, false)
        return
    end
    -- ein : avance droite, milieu de la zone de travail conduit sur l'axe du rang suivant
    local a, e = yRow(Y, s)
    local aFront = yRow(Y, s, Y.fk or Y.fm) -- [FP arracheuse-coupe-reelle] la coupe (repères avant), pas le milieu des repères
    local herr = math.abs(yPsi(Y, s))
    if h.chk == nil or h.chk >= 10 then
        h.chk = 0
        local ok, why = self:yOk(Y, s, true)
        if not ok and a < 0 then
            io:hold(dt)
            self:kTurnRetry(h, "entrée : " .. why)
            return
        end
    end
    h.chk = h.chk + 1
    if a >= 0 and math.abs(e) > T.Y_LOST then
        io:hold(dt)
        self:kTurnAbort(h, string.format("zone de travail à %.1f m de l'axe du rang", e))
        return
    end
    local L = h.L
    self:rootEdgeAlign(h, Y, aFront, herr) -- [FP arracheuse-demi-tour-radar] coupe calée sur le bord du rang avant la baisse
    if aFront >= -T.Y_LOWER_LEAD and self.toolCmd ~= "down" and self.an.down[L] then
        self.loweredAt = L
        self.toolTimeoutLogged = false
        self:toolDown(string.format("demi-tour dans la fourrière, coupe à %.1f m du début du demi-tour (%.1f m avant le début du rang du plan), milieu à %.2f m de l'axe, machine à %.1f° de l'axe", math.max(0, -aFront), (Y.cropBack or 0) - aFront, e, math.deg(herr)), L)
        self:startRowStats(L)
        self.forceLower = nil
    end
    if h.logged == nil and a >= 0 then
        h.logged = true
        log("%s : demi-tour dans la fourrière : milieu de la zone de travail au début du rang %s à %.2f m de l'axe, machine à %.1f° de l'axe", self:name(), tostring(Y.row), e, math.deg(herr))
    end
    -- [FP arracheuse-coupe-reelle] main rendue dès que le milieu des repères a passé le début du rang du plan (la coupe est
    -- alors 3 m dedans)
    local aRow = yRow(Y, s, Y.fm) - (Y.cropBack or 0)
    local fast = (a >= T.Y_IN_FAST or (Y.fk > Y.fm and aRow >= T.Y_IN_ROW)) and herr <= T.Y_ALIGN_FAST and math.abs(e) <= T.Y_LAT_FAST and self.toolCmd == "down"
        and self:toolReady() -- [FP arracheuse-demi-tour-rapide] outil au travail, dans l'axe : vitesse de travail tout de suite
    if (a >= T.Y_IN and herr <= T.Y_ALIGN) or a >= T.Y_IN_MAX or fast then
        local w = self.wps[L]
        local k = math.min(L + 1, #self.wps)
        while k < #self.wps and ((self.wps[k].x - w.x) * h.dx + (self.wps[k].z - w.z) * h.dz) <= a - (Y.cropBack or 0) + 1 do
            k = k + 1
        end
        self.joinIdx = k
        self.fpRootTurn = nil
        log("%s : demi-tour dans la fourrière fini : coupe %.1f m dans le rang, %.2f m de l'axe, machine à %.1f° de l'axe : suivi du rang au point %d, bennes permises",
            self:name(), aFront - (Y.cropBack or 0), e, math.deg(herr), k)
        self:rootTurnTrace("fini", h) -- [FP arracheuse-demi-tour-radar]
        self:endLeg()
        return
    end
    if self.toolCmd == "down" and aFront >= 0 and not self:toolReady() then
        io:hold(dt)
        return
    end
    leg.reverse = false
    io:drive(dt, yFrac(Y, s), T.Y_IN_KMH, true)
end
-- [FP-FIN arracheuse-demi-tour-equerre]
