-- [morceau] Follow : suivi de l'andain. Suite de WindrowBaleTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowBaleTask = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowBaleTask -- [morceau]
local log, callOf, clamp, dist2, angleBetween, signedAngle = fpp.log, fpp.callOf, fpp.clamp, fpp.dist2, fpp.angleBetween, fpp.signedAngle -- [morceau]
local rightOf, sideOf, Ref, lineRef = fpp.rightOf, fpp.sideOf, fpp.Ref, fpp.lineRef -- [morceau]
ADWindrowBaleTask.log = log

-- ------------------------------------------------------------------------------------------------------------
-- Sur la ligne : approche puis andain, le pick-up au milieu
-- ------------------------------------------------------------------------------------------------------------
function ADWindrowBaleTask:startFollow(line, how)
    local geo = self.geo
    self.backoutCount = 0
    local pre = line.back + geo.behind + ADWindrowBaleTask.REF_EXTRA
    -- départ loin derrière (approche directe : derrière le pick-up)
    local px, _, pz = self:pickupPosition()
    local alongP = (px - line.ex) * line.dx + (pz - line.ez) * line.dz
    pre = math.max(pre, -alongP + ADWindrowBaleTask.REF_EXTRA)
    local ref = lineRef(line, pre)
    self.ref = ref
    -- bout du balayage : sens de l'andain là (pris avant toute relecture), bouts arrêtés contre un autre andain
    self.endS, self.endIdx = ref.s[ref.n], ref.n
    self.endUx, self.endUz = Ref.tangent(ref, self.endS - 3, 3)
    local joins = line.row.joins or {}
    self.entryJoin, self.exitJoin = joins[line.e], joins[3 - line.e]
    if self.exitJoin ~= nil then
        log("%s : andain %s : s'arrête contre l'andain %s, fin au bout du balayage", self:name(), tostring(line.row.id), tostring(self.exitJoin))
    end
    -- (17/11) ligne d'origine et ses normales : la ligne relue = origine + écart posé sur chaque point ; devant la
    -- dernière lecture, la ligne prévue garde l'écart (carry) sur PREDICT m
    local base = { n = ref.n, x = {}, z = {}, nx = {}, nz = {} }
    for i = 1, ref.n do
        base.x[i], base.z[i] = ref.x[i], ref.z[i]
        local ux, uz = Ref.tangent(ref, ref.s[i], 1)
        base.nx[i], base.nz[i] = rightOf(ux, uz)
    end
    self.base = base
    self.carry = 0
    -- trous réunis par le balayage, en abscisse depuis le bout d'entrée
    self.gaps = {}
    for _, g in ipairs(line.row.gaps or {}) do
        local a, b = g.from, g.to
        if line.e == 2 then
            a, b = line.row.length - g.to, line.row.length - g.from
        end
        self.gaps[#self.gaps + 1] = { from = a, to = b, len = g.len or (b - a) }
    end
    table.sort(self.gaps, function(p, q) return p.from < q.from end)
    -- largeur habituelle de l'andain (lue au début), andain large, fourche
    self.rowWidth, self.widthN, self.widthSum, self.widthMax = nil, 0, 0, 0
    self.wideLogged, self.limitLogged, self.limitCount = false, false, 0
    self.anchor, self.forkOn, self.forkCount, self.sideCount = nil, false, 0, 0
    self.rowLiters, self.anchorFrom, self.anchorN, self.anchorSum, self.residueCount = nil, nil, 0, 0, 0
    self.thinCount, self.thinRead, self.missEmpty, self.missResidue, self.bridged, self.bridgeFrom = 0, false, 0, 0, 0, nil
    self.sHint = nil
    self.entered = false
    self.nextProbe = 0
    self.lastSeen = 0
    self.seenCount = 0
    self.trustScan = false
    self.fbInt = 0
    self.lastSP = nil
    self.stuckTimer = 0
    self.baleCheck = 0
    self.baleAhead = nil
    self.edgeCheck = ADWindrowBaleTask.EDGE_CHECK_INTERVAL
    self.edgeAhead = nil
    self.edgeMax = 0
    self.stats = { n = 0, sum = 0, max = 0, dist = 0, speedSum = 0, t = 0 }
    self.followHow = how
    -- (journal) l'ensemble au début de la ligne : écart du tracteur à l'axe, biais du tracteur et de la presse
    local tx, _, tz, hx, hz = self:tractorPose()
    local sx, sz = rightOf(line.dx, line.dz)
    local bAngle = 0
    if not geo.rigid then
        local bx, bz = self:balerDir()
        bAngle = signedAngle(line.dx, line.dz, bx, bz)
    end
    log("%s : ligne de l'andain %s (%s) : tracteur à %.1f m de l'axe et %+.0f°, presse à %+.0f°, pick-up %.0f m avant le bout", self:name(), tostring(line.row.id),
        tostring(how), (tx - line.p0x) * sx + (tz - line.p0z) * sz, signedAngle(line.dx, line.dz, hx, hz), bAngle, -alongP)
    self:setState("line")
end

-- (17/11) point de la ligne d'origine le plus près de l'abscisse s (nil au-delà de la ligne d'origine)
function ADWindrowBaleTask:baseIndex(s)
    local ref, base = self.ref, self.base
    if base == nil or base.n < 2 then
        return nil
    end
    local i = Ref.index(ref, s)
    if i + 1 <= base.n and math.abs(ref.s[i + 1] - s) < math.abs(ref.s[i] - s) then
        i = i + 1
    end
    if i > base.n then
        return nil
    end
    return i
end

-- (17/11) écart off (m, + = à droite) posé sur le point i ; ligne prévue devant (PREDICT m) décalée de carry
function ADWindrowBaleTask:setOffset(i, off)
    local ref, base = self.ref, self.base
    ref.x[i], ref.z[i] = base.x[i] + base.nx[i] * off, base.z[i] + base.nz[i] * off
    local s0 = ref.s[i]
    local j = i + 1
    while j <= base.n and ref.s[j] - s0 <= ADWindrowBaleTask.PREDICT do
        ref.x[j], ref.z[j] = base.x[j] + base.nx[j] * self.carry, base.z[j] + base.nz[j] * self.carry
        j = j + 1
    end
    Ref.recompute(ref, i)
end

-- (17/11) trou réuni par le balayage à l'abscisse q (à plus de GAP_EDGE m de ses bouts) ?
function ADWindrowBaleTask:inGap(q)
    for _, g in ipairs(self.gaps or {}) do
        if q > g.from + ADWindrowBaleTask.GAP_EDGE and q < g.to - ADWindrowBaleTask.GAP_EDGE then
            return g
        end
    end
    return nil
end

-- (17/11) morceaux lus en travers sans les restes (moins de RESIDUE_PART x les litres habituels d'une lecture : passage
-- d'une roue, d'un pick-up en travers), une fois les litres habituels appris
function ADWindrowBaleTask:dropResidue(pieces, q, expect)
    local L = self.rowLiters
    if L == nil or L <= 0 or type(pieces) ~= "table" then
        return pieces or {}
    end
    local kept = {}
    local thin = nil
    for _, p in ipairs(pieces) do
        if (p.l or 0) >= L * ADWindrowBaleTask.RESIDUE_PART then
            kept[#kept + 1] = p
        elseif expect ~= nil and p.lo - ADWindrowBaleTask.THIN_NEAR <= expect and p.hi + ADWindrowBaleTask.THIN_NEAR >= expect then
            if thin == nil or math.abs(p.c - expect) < math.abs(thin.c - expect) then
                thin = p
            end
        end
    end
    if #kept < #pieces then
        self.residueCount = self.residueCount + 1
        if self.residueCount == 1 then
            log("%s : andain %s : restes lus à %.0f m du bout d'entrée (moins de %.0f %% d'une lecture habituelle) : pas suivis",
                self:name(), tostring(self.line.row.id), q or 0, ADWindrowBaleTask.RESIDUE_PART * 100)
        end
    end
    -- (17/11) rien d'autre lu, un morceau mince sur la ligne suivie : l'andain continue plus mince (suite après un trou,
    -- moins de paille), pas des restes à côté : suivi, recentrage limité (champ 52 : arrêté à 84 m sur 130)
    if #kept == 0 and thin ~= nil then
        self.thinCount = self.thinCount + 1
        if self.thinCount == 1 then
            log("%s : andain %s : plus mince sur sa ligne à %.0f m du bout d'entrée (%.0f %% d'une lecture habituelle) : suivi tout droit",
                self:name(), tostring(self.line.row.id), q or 0, (thin.l or 0) / L * 100)
        end
        self.thinRead = true
        return { thin }
    end
    return kept
end

-- (17/11) morceaux lus en travers : ceux séparés de moins de MERGE_GAP m réunis (trou dans un andain large) tant
-- qu'ils ne sont pas plus larges ensemble que MERGE_WIDTH x la largeur habituelle ; puis le morceau de la ligne
-- suivie (qui contient le milieu attendu expect, sinon le plus près). Renvoie ce morceau et la liste des autres
function ADWindrowBaleTask:pickPiece(pieces, expect)
    expect = expect or 0
    local W = self.rowWidth
    local maxW = W ~= nil and (W * ADWindrowBaleTask.MERGE_WIDTH + ADWindrowBaleTask.WIDTH_EXTRA) or math.huge
    local merged = {}
    for _, p in ipairs(pieces) do
        local last = merged[#merged]
        if last ~= nil and p.lo - last.hi <= ADWindrowBaleTask.MERGE_GAP + 1e-6 and p.hi - last.lo <= maxW then
            local l = last.l + p.l
            last.c = l > 0 and (last.c * last.l + p.c * p.l) / l or (last.c + p.c) / 2
            last.l, last.hi, last.cutHi = l, p.hi, p.cutHi
        else
            merged[#merged + 1] = { c = p.c, l = p.l, lo = p.lo, hi = p.hi, cutLo = p.cutLo, cutHi = p.cutHi }
        end
    end
    local best, bestD, bestC = nil, math.huge, math.huge
    for _, p in ipairs(merged) do
        local d = 0
        if p.lo > expect then
            d = p.lo - expect
        elseif p.hi < expect then
            d = expect - p.hi
        end
        if d < bestD - 1e-6 or (math.abs(d - bestD) <= 1e-6 and math.abs(p.c - expect) < bestC) then
            best, bestD, bestC = p, d, math.abs(p.c - expect)
        end
    end
    local others = {}
    for _, p in ipairs(merged) do
        if p ~= best then
            others[#others + 1] = p
        end
    end
    return best, others
end

-- (17/11) milieu de l'andain lu en travers au point (px, pz), sens (ux, uz) : écart (m, + = à droite) par rapport à
-- ce point, nil si rien. Andain large : milieu de toute sa largeur ; tas plus large que d'habitude (fourche,
-- jonction) : le bord qui continue la ligne suivie ; deux tas côte à côte : celui de la ligne suivie. expect : milieu
-- attendu (ligne déjà relue prolongée tout droit), par rapport au point lu : le balayage, lui, coude vers le milieu
-- d'une fourche
function ADWindrowBaleTask:readCenter(px, pz, ux, uz, q, expect)
    expect = expect or 0
    if ADWindrowScan == nil or ADWindrowScan.crossPieces == nil then
        local ok, off = callOf("ADWindrowScan", "centerOffset", px, pz, ux, uz, self.fillTypes, ADWindrowBaleTask.PROBE_HALF_SPAN)
        if ok and type(off) == "number" then
            return off
        end
        return nil
    end
    self.thinRead = false
    local okP, pieces = callOf("ADWindrowScan", "crossPieces", px, pz, ux, uz, self.fillTypes, ADWindrowBaleTask.PROBE_HALF_SPAN)
    if not okP or type(pieces) ~= "table" or #pieces == 0 then
        self.missEmpty = self.missEmpty + 1
        return nil
    end
    pieces = self:dropResidue(pieces, q, expect)
    if #pieces == 0 then
        self.missResidue = self.missResidue + 1
        return nil
    end
    local piece, others = self:pickPiece(pieces, expect)
    if piece == nil then
        return nil
    end
    if piece.cutLo or piece.cutHi then
        -- touche le bord de la lecture : relu plus large, pour toute sa largeur
        local okW, wide = callOf("ADWindrowScan", "crossPieces", px, pz, ux, uz, self.fillTypes, ADWindrowBaleTask.WIDE_HALF_SPAN)
        if okW and type(wide) == "table" and #wide > 0 then
            local thinBefore = self.thinRead
            local p2, o2 = self:pickPiece(self:dropResidue(wide, q, expect), expect)
            self.thinRead = self.thinRead and thinBefore
            if p2 ~= nil then
                piece, others = p2, o2
            end
        end
    end
    if piece.cutLo and piece.cutHi then
        -- tas sur toute la lecture (andain en travers) : milieu inconnu, la ligne prévue est gardée
        return 0
    end
    local width = piece.hi - piece.lo
    local W = self.rowWidth
    local name = self:name()
    local id = tostring(self.line.row.id)
    local pw = self.geo.pickupWidth or ADWindrowBaleTask.PICKUP_WIDTH
    -- andain large et irrégulier : sa largeur bouge beaucoup, bord suivi seulement pour une vraie fourche
    local anchorAbove = W ~= nil and W + ADWindrowBaleTask.ANCHOR_EXTRA or math.huge
    if W ~= nil and W > pw + ADWindrowBaleTask.WIDE_MARGIN then
        anchorAbove = W * ADWindrowBaleTask.FORK_WIDTH + ADWindrowBaleTask.WIDTH_EXTRA
    end
    if W ~= nil and (width > anchorAbove or piece.cutLo or piece.cutHi) then
        -- plus large que d'habitude (fourche, jonction, andain qui touche) : le milieu pris depuis le bord qui continue
        -- la ligne suivie (ligne prévue : bords attendus à ± W/2) ; bord gardé d'une lecture à l'autre
        local half = W / 2
        local errL = piece.cutLo and math.huge or math.abs(piece.lo - (expect - half))
        local errR = piece.cutHi and math.huge or math.abs(piece.hi - (expect + half))
        local side = errL <= errR and "gauche" or "droit"
        if self.anchor ~= nil and self.anchor ~= side then
            local keep = self.anchor == "gauche" and errL or errR
            local other = self.anchor == "gauche" and errR or errL
            if keep < math.huge and keep - other < ADWindrowBaleTask.FORK_STICKY then
                side = self.anchor
            end
        end
        self.anchor = side
        -- plus large depuis longtemps sans fourche finie : la largeur habituelle était mal apprise, relue
        self.anchorFrom = self.anchorFrom or q
        if not (piece.cutLo or piece.cutHi) then
            self.anchorN, self.anchorSum = self.anchorN + 1, self.anchorSum + width
        end
        if q - self.anchorFrom >= ADWindrowBaleTask.ANCHOR_RELEARN and self.anchorN > 0 then
            self.rowWidth = self.anchorSum / self.anchorN
            log("%s : andain %s : plus large que d'habitude sur %.0f m (%.1f m au lieu de %.1f) : largeur habituelle relue, milieu de toute la largeur",
                name, id, q - self.anchorFrom, self.rowWidth, W)
            self.anchor, self.anchorFrom, self.anchorN, self.anchorSum = nil, nil, 0, 0
            self.forkOn = false
            return piece.c
        end
        if not self.forkOn and (width > W * ADWindrowBaleTask.FORK_WIDTH + ADWindrowBaleTask.WIDTH_EXTRA or piece.cutLo or piece.cutHi) then
            self.forkOn = true
            self.forkCount = self.forkCount + 1
            log("%s : andain %s : tas plus large devant (%.1f m au lieu de %.1f) à %.0f m du bout d'entrée (%.0f, %.0f) : fourche ou jonction, bord %s suivi (branche dans l'axe), l'autre branche reste pour après",
                name, id, width, W, q, px, pz, side)
        end
        return side == "gauche" and piece.lo + half or piece.hi - half
    end
    if self.forkOn then
        self.forkOn = false
        log("%s : andain %s : largeur habituelle retrouvée à %.0f m du bout d'entrée (%.1f m)", name, id, q, width)
    end
    self.anchor, self.anchorFrom, self.anchorN, self.anchorSum = nil, nil, 0, 0
    -- largeur habituelle : moyenne des premières lectures (après le bout arrondi), puis suivie lentement (pas les
    -- lectures d'un andain entamé) ; litres habituels d'une lecture de même
    if not (piece.cutLo or piece.cutHi) then
        self.widthMax = math.max(self.widthMax or 0, width)
        if W == nil then
            if q >= ADWindrowBaleTask.WIDTH_SKIP then
                self.widthN, self.widthSum = self.widthN + 1, self.widthSum + width
                if self.widthN >= ADWindrowBaleTask.WIDTH_SAMPLES then
                    self.rowWidth = self.widthSum / self.widthN
                end
            end
        elseif width >= W * ADWindrowBaleTask.WIDTH_NARROW then
            self.rowWidth = W + (width - W) * ADWindrowBaleTask.WIDTH_RATE
        end
        if q >= ADWindrowBaleTask.WIDTH_SKIP and (self.rowLiters == nil or piece.l >= self.rowLiters * ADWindrowBaleTask.WIDTH_NARROW) then
            self.rowLiters = self.rowLiters == nil and piece.l or self.rowLiters + (piece.l - self.rowLiters) * ADWindrowBaleTask.WIDTH_RATE
        end
        if self.rowWidth ~= nil and not self.wideLogged and self.rowWidth > pw + ADWindrowBaleTask.WIDE_MARGIN then
            self.wideLogged = true
            log("%s : andain %s large (%.1f m, pick-up %.1f m) : milieu de toute la largeur, lissé, recentrage limité à %.2f m par m",
                name, id, self.rowWidth, pw, ADWindrowBaleTask.WIDE_RATE)
        end
    end
    -- deux tas séparés côte à côte : celui de la ligne suivie, jamais le milieu des deux
    for _, o in ipairs(others) do
        local gap = math.max(o.lo - piece.hi, piece.lo - o.hi)
        if gap <= ADWindrowBaleTask.SIDE_NEAR then
            self.sideCount = self.sideCount + 1
            if self.sideCount == 1 then
                log("%s : andain %s : deux tas côte à côte à %.0f m du bout d'entrée (%.0f, %.0f) : celui de la ligne suivie gardé (milieu à %+.1f m), l'autre (à %+.1f m) reste pour après",
                    name, id, q, px, pz, piece.c, o.c)
            end
            break
        end
    end
    return piece.c
end

-- lecture du milieu de l'andain à l'abscisse q (après le bout d'entrée) ; ligne corrigée, ou prolongée au-delà du bout
function ADWindrowBaleTask:probeAt(q)
    local ref = self.ref
    local s = ref.sE + q
    -- bout du balayage à son abscisse d'aujourd'hui (les relectures allongent un peu la ligne)
    local sEnd = ref.s[self.endIdx] or self.endS
    if s > sEnd then
        if self.exitJoin ~= nil then
            -- au-delà, c'est l'autre andain
            return false
        end
        -- au-delà du bout du balayage : sur le prolongement tout droit (sens de l'andain au bout), qui ne tourne pas
        local ux, uz = self.endUx, self.endUz
        local ox, oz = ref.x[self.endIdx] + ux * (s - sEnd), ref.z[self.endIdx] + uz * (s - sEnd)
        local limit = ADWindrowBaleTask.END_SHIFT + ADWindrowBaleTask.END_SPREAD * (s - sEnd)
        local ok, off = callOf("ADWindrowScan", "centerOffset", ox, oz, ux, uz, self.fillTypes, ADWindrowBaleTask.PROBE_HALF_SPAN)
        if not ok or type(off) ~= "number" then
            return false
        end
        if math.abs(off) > limit + ADWindrowBaleTask.END_OUTSIDE then
            -- andain lu loin du prolongement (andain de fourrière en travers, en biais) : pas celui-ci
            return false
        end
        self.lastSeen = math.max(self.lastSeen, q)
        self.seenCount = self.seenCount + 1
        local shift = clamp(off, -limit, limit)
        local rx, rz = rightOf(ux, uz)
        -- (17/11) point ajouté seulement à 0,5 m au moins du dernier (pas de faux sens au prolongement)
        if dist2(ox, oz, ref.x[ref.n], ref.z[ref.n]) >= 0.5 then
            Ref.add(ref, ox + rx * shift, oz + rz * shift)
        end
        return true
    end
    local i = self:baseIndex(s)
    if i == nil then
        return false
    end
    -- (17/11) trou réuni par le balayage : rien n'y est relu, la ligne continue tout droit
    if self:inGap(q) then
        self:setOffset(i, self.carry)
        return false
    end
    local base = self.base
    local nx, nz = base.nx[i], base.nz[i]
    local px, pz = base.x[i] + nx * self.carry, base.z[i] + nz * self.carry
    local ux, uz = nz, -nx
    -- milieu attendu : la ligne déjà relue (2 derniers mètres) prolongée tout droit jusqu'ici
    local expect = 0
    if i >= 4 then
        local ax, az, bx, bz = ref.x[i - 3], ref.z[i - 3], ref.x[i - 1], ref.z[i - 1]
        local dl = dist2(ax, az, bx, bz)
        if dl > 0.5 then
            local ahead = ref.s[i] - ref.s[i - 1]
            local ex, ez = bx + (bx - ax) / dl * ahead, bz + (bz - az) / dl * ahead
            expect = clamp((ex - px) * nx + (ez - pz) * nz, -ADWindrowBaleTask.PROBE_HALF_SPAN, ADWindrowBaleTask.PROBE_HALF_SPAN)
        end
    end
    local m = self:readCenter(px, pz, ux, uz, q, expect)
    if m == nil then
        self:setOffset(i, self.carry)
        return false
    end
    self.lastSeen = math.max(self.lastSeen, q)
    self.seenCount = self.seenCount + 1
    -- (17/11) andain plus mince sur sa ligne (lecture moins sûre) : recentrage limité
    if self.thinRead then
        self.thinRead = false
        self.carry = self.carry + clamp(m, -ADWindrowBaleTask.END_SHIFT, ADWindrowBaleTask.END_SHIFT) * ADWindrowBaleTask.PROBE_BLEND
        self:setOffset(i, self.carry)
        return true
    end
    -- près d'un bout arrêté contre un autre andain : celui-ci est lu en travers, décalage limité (pas gardé)
    if (self.exitJoin ~= nil and s > sEnd - ADWindrowBaleTask.END_ZONE) or (self.entryJoin ~= nil and q < ADWindrowBaleTask.END_ZONE) then
        local shift = clamp(m, -ADWindrowBaleTask.END_SHIFT, ADWindrowBaleTask.END_SHIFT) * ADWindrowBaleTask.PROBE_BLEND
        self:setOffset(i, self.carry + shift)
        return true
    end
    local pw = self.geo.pickupWidth or ADWindrowBaleTask.PICKUP_WIDTH
    if self.rowWidth ~= nil and self.rowWidth > pw + ADWindrowBaleTask.WIDE_MARGIN then
        -- andain large : lissé, recentrage limité
        local step = ADWindrowBaleTask.WIDE_RATE * ADWindrowBaleTask.PROBE_STEP
        local d = m * ADWindrowBaleTask.WIDE_GAIN
        if math.abs(d) > step then
            self.limitCount = self.limitCount + 1
            if not self.limitLogged then
                self.limitLogged = true
                log("%s : andain %s : milieu lu à %.1f m de la ligne à %.0f m du bout d'entrée : recentrage limité à %.2f m par m",
                    self:name(), tostring(self.line.row.id), m, q, ADWindrowBaleTask.WIDE_RATE)
            end
        end
        self.carry = self.carry + clamp(d, -step, step)
    else
        self.carry = self.carry + clamp(m, -ADWindrowBaleTask.PROBE_MAX_SHIFT, ADWindrowBaleTask.PROBE_MAX_SHIFT) * ADWindrowBaleTask.PROBE_BLEND
    end
    self:setOffset(i, self.carry)
    return true
end

-- milieu de l'andain relu devant le pick-up, tous les PROBE_STEP m (au plus PROBE_MAX_PER_FRAME par image)
function ADWindrowBaleTask:probeAhead(sig, look)
    if ADWindrowScan == nil or ADWindrowScan.centerOffset == nil then
        self.trustScan = true
        return
    end
    local ahead = math.max(ADWindrowBaleTask.PROBE_AHEAD, look)
    local count = 0
    while self.nextProbe <= sig + ahead and count < ADWindrowBaleTask.PROBE_MAX_PER_FRAME do
        if self.nextProbe >= 0 then
            self:probeAt(self.nextProbe)
        end
        self.nextProbe = self.nextProbe + ADWindrowBaleTask.PROBE_STEP
        count = count + 1
    end
end

-- vitesse sur la ligne (km/h)
function ADWindrowBaleTask:lineSpeed(sP, sig)
    local speed = ADWindrowBaleTask.WORK_SPEED
    if sig < -ADWindrowBaleTask.SLOW_BEFORE then
        speed = ADWindrowBaleTask.APPROACH_SPEED
    end
    -- courbe de l'andain devant : plus lent
    local ref = self.ref
    local ax, az = Ref.tangent(ref, sP, 2)
    local reach = math.max(8, self.geo.behind + 6)
    local bx, bz = Ref.tangent(ref, sP + reach, 2)
    local turn = math.rad(angleBetween(ax, az, bx, bz))
    if turn > 0.01 then
        local radius = reach / turn
        if radius < ADWindrowBaleTask.CURVE_RADIUS then
            speed = math.min(speed, math.max(ADWindrowBaleTask.MIN_SPEED, radius * ADWindrowBaleTask.CURVE_SPEED))
        end
    end
    -- presse : limite du jeu (presque pleine, plateau qui pose)
    local okL, limit = callOf("ADBalerControl", "speedLimit", self.baler)
    if okL and type(limit) == "number" and limit > 0 then
        speed = math.min(speed, limit)
    end
    local b = self.baler
    if b ~= nil and type(b.speedLimit) == "number" and b.speedLimit > 0 then
        speed = math.min(speed, b.speedLimit)
    end
    return math.max(speed, 0.5)
end

-- (17/11) plus rien relu devant, mais l'andain du balayage continue au-delà : sa ligne (ligne suivie, puis celle du
-- balayage) regardée sur LOST_BRIDGE m devant le pick-up ; paille dessus : tout droit sur la ligne jusqu'au bout de cette
-- paille (andain mal relu : plus mince, décalé), sinon fin. Vrai si l'andain continue
function ADWindrowBaleTask:bridgeAhead(sig, lastSeen)
    local ref, base = self.ref, self.base
    if base == nil or self.trustScan then
        return false
    end
    local sEnd = ref.s[self.endIdx] or self.endS
    local rowEnd = (sEnd or ref.s[ref.n]) - ref.sE
    if rowEnd - lastSeen <= ADWindrowBaleTask.END_GAP then
        return false
    end
    local step = ADWindrowBaleTask.PROBE_STEP
    local from = math.max(lastSeen, sig) + step
    local qMax = math.min(rowEnd, math.max(lastSeen, sig) + ADWindrowBaleTask.LOST_BRIDGE)
    local first, last, onScan = nil, nil, false
    local q = from
    while q <= qMax do
        local i = self:baseIndex(ref.sE + q)
        local hit = false
        if i ~= nil then
            local nx, nz = base.nx[i], base.nz[i]
            local ux, uz = nz, -nx
            for k, off in ipairs({ self.carry, 0 }) do
                local ok, amount = callOf("ADWindrowScan", "amountAt", base.x[i] + nx * off, base.z[i] + nz * off, ux, uz, self.fillTypes, 0.5,
                    ADWindrowBaleTask.LOST_HALF_WIDTH)
                if ok and type(amount) == "number" and amount > 0 then
                    hit = true
                    onScan = onScan or (k == 2)
                    break
                end
                if math.abs(self.carry) < 0.3 then
                    break
                end
            end
        end
        if hit then
            first = first or q
            last = q
        elseif first ~= nil then
            break
        end
        q = q + step
    end
    if last == nil then
        return false
    end
    if self.bridgeFrom == nil then
        self.bridgeFrom = lastSeen
        log("%s : andain %s : plus rien relu après %.0f m du bout d'entrée (%d lecture(s) vide(s), %d que des restes) mais le balayage voit l'andain devant (paille sur sa ligne de %.0f à %.0f m, andain de %.0f m) : tout droit sur sa ligne",
            self:name(), tostring(self.line.row.id), lastSeen, self.missEmpty, self.missResidue, first, last, rowEnd)
    end
    if onScan then
        -- paille sur la ligne du balayage seulement : la ligne suivie y revient
        self.carry = self.carry * 0.5
    end
    self.bridged = self.bridged + math.max(0, last - math.max(lastSeen, self.lastSeen))
    self.lastSeen = math.max(self.lastSeen, last)
    return true
end

function ADWindrowBaleTask:updateLine(dt)
    local ref, geo = self.ref, self.geo
    local row = self.line.row
    local px, _, pz = self:pickupPosition()
    local sP, eP = Ref.project(ref, px, pz, self.sHint, 12)
    self.sHint = sP
    local sig = sP - ref.sE
    local kmh = self:speedKmh()
    local look = clamp(kmh / 3.6 * ADWindrowBaleTask.LOOK_TIME, ADWindrowBaleTask.LOOK_MIN, ADWindrowBaleTask.LOOK_MAX)
    self:probeAhead(sig, look)
    -- l'écart est relu après la correction de la ligne
    sP, eP = Ref.project(ref, px, pz, sP, 6)
    sig = sP - ref.sE
    local tx, ty, tz, hx, hz = self:tractorPose()

    -- entrée dans l'andain
    if not self.entered and sig >= 0 then
        self.entered = true
        local ux, uz = Ref.tangent(ref, ref.sE + 2)
        local bAngle = 0
        if not geo.rigid then
            local bx, bz = self:balerDir()
            bAngle = angleBetween(bx, bz, ux, uz)
        end
        self.entry = { lateral = eP, angle = bAngle, speed = kmh }
        log("%s : entrée dans l'andain %s (%s) : pick-up à %.2f m du milieu, presse à %.1f° de l'axe, %.1f km/h", self:name(), tostring(row.id),
            tostring(self.followHow), math.abs(eP), bAngle, kmh)
    end

    -- fin de l'andain : plus rien lu devant sur END_GAP m et pick-up passé après le dernier andain vu
    if self.entered then
        if self.seenCount == 0 and not self.trustScan and sig >= ADWindrowBaleTask.END_MARGIN then
            -- rien lu du tout : andain parti, ou lecture impossible (alors la ligne du balayage est suivie)
            local okA, amount = callOf("ADWindrowScan", "amountAt", self.line.ex, self.line.ez, self.line.dx, self.line.dz, self.fillTypes, 2, 2)
            if okA and type(amount) == "number" and amount > 0 then
                self.trustScan = true
                self.lastSeen = row.length
                log("%s : andain %s : milieu de l'andain illisible devant le pick-up, ligne du balayage suivie", self:name(), tostring(row.id))
            end
        end
        local lastSeen = self.lastSeen
        if self.trustScan then
            lastSeen = math.max(lastSeen, ref.s[ref.n] - ref.sE)
        end
        -- (17/11) trou réuni par le balayage juste devant : la ligne continue tout droit jusqu'à son autre bout
        for _, g in ipairs(self.gaps or {}) do
            if g.to > lastSeen and g.from <= lastSeen + ADWindrowBaleTask.END_GAP + ADWindrowBaleTask.GAP_EDGE then
                lastSeen = g.to
                if not g.logged then
                    g.logged = true
                    log("%s : andain %s : trou de %.0f m réuni par le balayage (de %.0f à %.0f m du bout d'entrée) : tout droit sur la ligne",
                        self:name(), tostring(row.id), g.to - g.from, g.from, g.to)
                end
            end
        end
        if sig >= lastSeen + ADWindrowBaleTask.END_MARGIN and (sig + math.max(ADWindrowBaleTask.PROBE_AHEAD, look)) - lastSeen >= ADWindrowBaleTask.END_GAP
            and not self:bridgeAhead(sig, lastSeen) then
            self:endRow("fin")
            return
        end
        -- (19/11) bout de l'andain au bord du champ (champ 5 : andain suivi 9 m au-delà de son bout, ensemble arrêté sur
        -- le chemin, puis plus aucun trajet permis) : champ strict, près du bout, l'avant du tracteur ne quitte pas le
        -- sol du champ ; l'andain finit là
        if self.strict and sig >= (ref.s[ref.n] - ref.sE) - ADWindrowBaleTask.EDGE_END_NEAR then
            local fx, fz = tx + hx * (geo.front or 0), tz + hz * (geo.front or 0)
            if not self:pointAllowed(fx, fz, false) then
                log("%s : andain %s : avant du tracteur au bord du champ en (%.0f, %.0f), %.0f m faits sur %.0f : fin de l'andain ici",
                    self:name(), tostring(row.id), fx, fz, sig, ref.s[ref.n] - ref.sE)
                self:endRow("fin au bord du champ")
                return
            end
        end
        -- écart du pick-up (pour le journal), sur l'andain
        if sig >= 3 and sig <= lastSeen - 1 then
            local st = self.stats
            local a = math.abs(eP)
            st.n, st.sum, st.max = st.n + 1, st.sum + a, math.max(st.max, a)
        end
    end

    -- balle posée devant le tracteur sur la ligne : arrêt de cet andain ici
    self.baleCheck = self.baleCheck + dt
    if self.baleCheck >= ADWindrowBaleTask.BALE_CHECK_INTERVAL then
        self.baleCheck = 0
        local fx, fz = tx + hx * geo.front, tz + hz * geo.front
        local sNose = Ref.project(ref, fx, fz, sP + geo.behind + geo.front, 15)
        local sFar = sNose + ADWindrowBaleTask.BALE_LOOK
        local w = math.max(geo.halfWidth, geo.balerHalfWidth)
        -- (19/11) jusqu'au bout du balayage sur la ligne, au-delà tout droit dans le sens du tracteur (bout d'andain
        -- recourbé : la ligne prolongée partait de côté, une balle posée juste après le bout n'était vue qu'à 5 m)
        local sCut = math.min(sFar, math.max(sNose, self.endS or ref.s[ref.n]))
        local bale, along = nil, nil
        local nx, nz = fx, fz
        -- (18/11) balles de la presse et balles derrière l'avant du tracteur : jamais « devant sur la ligne »
        local skip = self:ownBales(self:bales(), true)
        if sCut > sNose + 0.5 then
            local mx, mz = Ref.point(ref, sCut)
            local ox, oz = Ref.point(ref, sNose)
            bale, along = self:baleInCorridor(ox, oz, mx, mz, w, skip)
            nx, nz = mx, mz
        else
            sCut = sNose
        end
        if bale == nil and sFar > sCut + 0.5 then
            local b2, a2 = self:baleInCorridor(nx, nz, nx + hx * (sFar - sCut), nz + hz * (sFar - sCut), w, skip)
            if b2 ~= nil then
                bale, along = b2, (sCut - sNose) + a2
            end
        end
        self.baleAhead = nil
        if bale ~= nil then
            if along <= geo.rho + ADWindrowBaleTask.BALE_STOP + ADWindrowBaleTask.BALE_RADIUS then
                self:holdVehicle(dt)
                self:baleOnRow(bale, sNose + along - ref.sE)
                return
            end
            self.baleAhead = along
        end
    end

    -- (18/11) devant, sur la trajectoire prévue : herbe du bord (champ strict), objets fixes (toujours)
    self.edgeCheck = self.edgeCheck + dt
    if self.edgeCheck >= ADWindrowBaleTask.EDGE_CHECK_INTERVAL then
        self.edgeCheck = 0
        local qBad, why, wx, wz, off = self:edgeAheadProblem(sP)
        self.edgeAhead = nil
        if qBad ~= nil then
            if qBad - sig <= ADWindrowBaleTask.EDGE_STOP then
                self:holdVehicle(dt)
                self:edgeStop(sig, qBad, why, wx, wz, off)
                return
            end
            self.edgeAhead = qBad
        end
    end

    -- bloqué sur la ligne (sans arrêt demandé par la presse)
    if kmh < 0.3 then
        self.stuckTimer = self.stuckTimer + dt
        if self.stuckTimer >= ADWindrowBaleTask.STUCK_TIME then
            self:holdVehicle(dt)
            if self.entered then
                log("%s : bloqué sur l'andain %s (%.0f s sans avancer, %.0f m faits) : andain arrêté là", self:name(), tostring(row.id), self.stuckTimer / 1000, sig)
                self:splitRow(sig + ADWindrowBaleTask.BALE_CLEAR, "reste après le blocage")
                self:endRow("bloqué")
            else
                self:failEnd(row, self.line.e, "bloqué sur la ligne d'approche")
                self:setState("choose")
            end
            return
        end
    else
        self.stuckTimer = 0
    end

    -- point suivi par le tracteur : la ligne du pick-up décalée de la distance tracteur -> pick-up (vers l'avant, dans
    -- le sens de l'andain) et de l'écart du pick-up sur le côté ; plus la correction de l'écart qui reste
    local sT = sP + look
    local cx, cz = Ref.point(ref, sT)
    local ux, uz = Ref.tangent(ref, sT)
    local rx, rz = rightOf(ux, uz)
    local fb = 0
    if ADWindrowBaleTask.COMPENSATE then
        local sx, sz = sideOf(geo.hand, ux, uz)
        cx, cz = cx + ux * geo.behind - sx * geo.gx, cz + uz * geo.behind - sz * geo.gx
        local tpx, tpz = Ref.tangent(ref, sP)
        local heading = 0
        if not geo.rigid then
            local bx, bz = self:balerDir()
            heading = angleBetween(bx, bz, tpx, tpz)
        end
        if heading <= ADWindrowBaleTask.FB_HEADING_MAX then
            local ds = math.abs(sP - (self.lastSP or sP))
            self.fbInt = clamp(self.fbInt - ADWindrowBaleTask.FB_INTEGRAL * eP * ds, -ADWindrowBaleTask.FB_MAX, ADWindrowBaleTask.FB_MAX)
            fb = clamp(-ADWindrowBaleTask.FB_GAIN * eP + self.fbInt, -ADWindrowBaleTask.FB_MAX, ADWindrowBaleTask.FB_MAX)
        end
    else
        -- sans compensation (essai) : le tracteur suit la ligne de l'andain
        local sTr = Ref.project(ref, tx, tz, sP + geo.behind, 15)
        cx, cz = Ref.point(ref, sTr + look)
    end
    self.lastSP = sP
    cx, cz = cx + rx * fb, cz + rz * fb
    local speed = self:lineSpeed(sP, sig)
    if self.baleAhead ~= nil then
        speed = math.min(speed, ADWindrowBaleTask.BALE_SLOW_SPEED)
    end
    if self.edgeAhead ~= nil then
        speed = math.min(speed, ADWindrowBaleTask.EDGE_SLOW_SPEED)
    end
    local st = self.stats
    st.speedSum, st.t = st.speedSum + kmh * dt, st.t + dt
    self.lastLateral = eP
    self.vehicle.ad.specialDrivingModule:driveToPoint(dt, { x = cx, y = ty, z = cz }, speed, true, 0.5, speed, true,
        ADWindrowBaleTask.LINE_SLOW_ANGLE, ADWindrowBaleTask.LINE_SLOW_FACTOR)
end

function ADWindrowBaleTask:endRow(how)
    local row = self.line.row
    local st = self.stats
    local ref = self.ref
    local px, _, pz = self:pickupPosition()
    local sP = Ref.project(ref, px, pz, self.sHint, 12)
    local followed = math.max(0, sP - ref.sE)
    row.state = "done"
    self.doneCount = self.doneCount + 1
    -- (19/11) un andain fini : l'ensemble est ailleurs, bouts reportés remis dans le classement
    for _, r in ipairs(self.rows) do
        r.later = nil
    end
    self.pressedSinceScan = self.pressedSinceScan + 1
    local total, done = self:counts()
    log("%s : fin de l'andain %s (%s) : %.0f m suivis sur %.0f, pick-up à %.2f m du milieu en moyenne (%.2f au plus), %.1f km/h en moyenne ; %d/%d fait(s)",
        self:name(), tostring(row.id), tostring(how), followed, row.length, st.n > 0 and st.sum / st.n or 0, st.max,
        st.t > 0 and st.speedSum / st.t or 0, done + self.doneBefore, total + self.doneBefore)
    if self.rowWidth ~= nil and (self.wideLogged or self.forkCount > 0 or self.sideCount > 0 or (self.residueCount or 0) > 0) then
        log("%s : andain %s : largeur habituelle %.1f m (%.1f au plus), pick-up %.1f m ; %d fourche(s) ou jonction(s), %d fois deux tas côte à côte, %d recentrage(s) limité(s), %d lecture(s) avec des restes",
            self:name(), tostring(row.id), self.rowWidth, self.widthMax or 0, self.geo.pickupWidth or 0, self.forkCount, self.sideCount, self.limitCount,
            self.residueCount or 0)
    end
    if how == "fin" and followed < row.length - ADWindrowBaleTask.END_GAP then
        log("%s : andain %s : arrêté %.0f m avant le bout du balayage : %d lecture(s) vide(s), %d que des restes, %d plus mince(s) suivie(s), %.0f m tout droit sur la ligne du balayage ; rien sur sa ligne sur %.0f m devant",
            self:name(), tostring(row.id), row.length - followed, self.missEmpty or 0, self.missResidue or 0, self.thinCount or 0, self.bridged or 0,
            ADWindrowBaleTask.LOST_BRIDGE)
    end
    if self.strict and (self.edgeMax or 0) > 0 then
        log("%s : andain %s : sur l'herbe du bord au plus à %.1f m du sol du champ (prévu, %.0f m permis)", self:name(), tostring(row.id), self.edgeMax,
            ADWindrowBaleTask.EDGE_GRASS)
    end
    self.lastRow = { id = row.id, followed = followed, mean = st.n > 0 and st.sum / st.n or 0, max = st.max, entry = self.entry,
        width = self.rowWidth, forks = self.forkCount, edgeMax = self.edgeMax }
    self.history = self.history or {}
    self.history[#self.history + 1] = self.lastRow
    self.entry = nil
    self.current = nil
    self:setState("choose")
end
