-- [morceau] Cut : coupe de l'arracheuse au début du rang. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log = fpp.F, fpp.T, fpp.log -- [morceau]

-- [FP-DEBUT arracheuse-coupe-au-travail]
-- Arracheuses et récolteuses de légumes, coupe devant (innerLong) : la coupe entre dans la culture baissée et en marche.
-- (25/12, Ventor 4150 champ 56, 1.8.0.9 : après un chemin sans ligne d'approche, coupe baissée au début même de la ligne,
-- 11,6 km/h, point 1831 ; après un virage du catalogue conduit par le tracteur, coupe baissée 10 m après le début du
-- côté suivant, point 1979 : 4 m de culture laissés)
-- 1) chemin suivi d'une ligne d'approche trop courte : baisse déjà sur la fin du chemin, comptée à la vraie coupe ;
-- 2) coupe pas encore baissée et déjà CUT_LATE m après le début, culture debout derrière elle : recul au début ;
-- 3) au travail : coupe pas baissée ou pas en marche plus de CUT_OFF_MS : arrêt, baisse et mise en marche relancées,
--    CUT_TRIES fois au plus ; la culture passée entre-temps est reprise en reculant.
T.CUT_QUEUE = 1      -- m : ligne d'approche plus courte que ça = pas de place pour baisser dessus
T.CUT_NEAR = 8       -- m : fin du chemin ou du virage : la coupe ne se baisse et ne recule que là
T.CUT_LATE = 1.5     -- m : coupe plus loin que ça après le début sans travailler = recul
T.CUT_LATE_MAX = 25  -- m : recul au début du rang, au plus
T.CUT_ANGLE = math.rad(35) -- biais de la machine au plus pour ce recul
T.CUT_ALIGNED = math.rad(12) -- virage pas fini : recul tout de suite seulement sous ce biais, sinon à la fin du virage
T.CUT_SIDE = 4       -- m : écart de côté du tracteur au plus pour ce recul
T.CUT_OFF_MS = 1500  -- ms : coupe commandée en bas et pas au travail plus longtemps que ça = arrêt
T.CUT_AGAIN_MS = 1500 -- ms entre deux relances
T.CUT_TRIES = 4

-- moins de CUT_NEAR m avant le bout du tronçon hors plan en cours (au départ, l'outil peut être sur le rang par hasard)
function T:cutLegNear()
    local leg = self.leg
    return leg ~= nil and leg.ref ~= nil and leg.ref.sEnd - (leg.lastS or 0) <= T.CUT_NEAR
end

-- file finie par une ligne d'approche trop courte pour y baisser la coupe (chemin puis 0 m)
function T:cutShortQueue()
    if not self:innerLong() or self.opts ~= nil and self.opts.vineRows ~= nil or not self:cutLegNear() then
        return false
    end
    local len = 0
    for _, l in ipairs(self.queue) do
        if not l.virtual or l.reverse or l.label ~= "approche" or l.ref == nil then
            return false
        end
        len = len + l.ref.sEnd
    end
    return len <= T.CUT_QUEUE
end

-- distance de la vraie coupe devant le point suivi de l'outil (milieu des repères)
function T:cutFront()
    local ox, oz = self.io:toolPose()
    local _, _, hx, hz = self.io:tractorPose()
    return self:rootCutAhead(ox, oz, hx, hz)
end

-- culture debout sur les len premiers m du rang depuis (x, z), sens dx, dz ; pas de lecture possible : oui
function T:cutCropLeft(x, z, dx, dz, len)
    local B = FPPlanBorder
    if B == nil or B.hasCrop == nil then
        return true
    end
    local lx, lz = F.left(dx, dz)
    local q = (tonumber(self.geo.width) or 3) / 4
    local n = 0
    for d = 0.5, len, 0.5 do
        for i = -1, 1 do
            local ok, c = pcall(B.hasCrop, x + dx * d + lx * q * i, z + dz * d + lz * q * i)
            if ok and c == true then
                n = n + 1
            end
        end
    end
    return n >= 3
end

-- recul pour remettre la coupe devant le point (x, z) du rang (sens dx, dz), dont elle est over m trop loin ; ensuite
-- baisse au point i du plan et suite au point i + 1. true si le recul part
function T:cutBack(i, over, x, z, dx, dz, why)
    local w = self.wps[i + 1]
    if w == nil or over > T.CUT_LATE_MAX or self.cutBackAt == i or w.reverse or F.isManeuverPoint(w) then
        return false
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    local lx, lz = F.left(dx, dz)
    local lat = (px - x) * lx + (pz - z) * lz
    local virtual = self.leg ~= nil and self.leg.virtual
    if virtual and not self:cutLegNear() or math.abs(F.angle(dx, dz, hx, hz)) > (virtual and T.CUT_ALIGNED or T.CUT_ANGLE) or math.abs(lat) > (virtual and 1 or T.CUT_SIDE)
        or not self:cutCropLeft(x, z, dx, dz, over) then
        return false
    end
    -- le tracteur recule sur la ligne du rang prolongée, coupe devant le début de sa course de baisse
    local fm = (ox - px) * dx + (oz - pz) * dz
    local goal = -fm - self:cutFront() - FieldWorkTask.LOWER_MIN - FieldWorkTask.LOWER_EXTRA
    local from = (px - x) * dx + (pz - z) * dz
    local blend = math.max(3, 6 * math.abs(lat))
    local pts, t = { { x = px, z = pz } }, 0.5
    while from - t > goal do
        local k = F.clamp(1 - t / blend, 0, 1)
        local s, l = from - t, lat * k * k * (3 - 2 * k)
        local qx, qz = x + dx * s + lx * l, z + dz * s + lz * l
        local free = self.io.onField == nil or self.io:onField(qx, qz)
        for _, zn in ipairs(self.obstacleZones or {}) do
            free = free and (zn.x == nil or (qx - zn.x) ^ 2 + (qz - zn.z) ^ 2 > (zn.radius or 1) ^ 2)
        end
        if not free then
            break
        end
        pts[#pts + 1] = { x = qx, z = qz }
        t = t + 0.5
    end
    if t < T.CUT_LATE then
        log("%s : coupe %.1f m après le début du rang au point %d (%s) : pas de place derrière pour reculer, départ d'ici", self:name(), over, i, why)
        self.cutBackAt = i
        return false
    end
    if self.toolCmd == "down" then
        self:toolUp("recul au début du rang", i)
    end
    local leg = self:virtualLeg(pts, true, "tractor", "début du rang", F.REVERSE_SPEED, true)
    leg.angleBack = { stop = true }
    self.cutBackAt = i
    self.obs = nil
    self.cutAfterTurn = nil
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = i + 1
    self.loweredAt = nil
    self.missedLower, self.lowerTarget = nil, nil
    self.forceLower = i
    self:setState("manoeuvre")
    log("%s : coupe %.1f m après le début du rang au point %d sans travailler (%s) : recul de %.1f m, puis départ coupe baissée", self:name(), over, i,
        why, t)
    return true
end

-- coupe pas encore baissée au point de baisse i, along m avant lui (négatif : après) : true si un recul part ou s'il
-- faut d'abord finir le virage
function T:cutLate(i, along, dx, dz)
    local leg = self.leg
    if leg == nil or self.toolCmd == "down" or not self:innerLong() or (self.opts ~= nil and self.opts.vineRows ~= nil)
        or -along < T.CUT_LATE or self.hereLower == i or not (leg.virtual or self.cutAfterTurn) or self.cutBackAt == i then
        return false -- reprise sur place : la coupe se baisse là où elle est
    end
    local w = self.wps[i]
    if w.rootEntry == true then
        return false -- dégagement d'entrée : ses propres règles (ventor-baisse-entree)
    end
    if self:cutBack(i, -along, w.x, w.z, dx, dz, "baisse pas faite avant") then
        return true
    end
    -- virage pas fini, machine encore trop en biais pour reculer sur le rang : pas de baisse au milieu du rang, recul après
    if leg.virtual and self.cutBackAt ~= i and leg.ref ~= nil and (leg.lastS or 0) < leg.ref.sEnd - T.CUT_LATE and -along < T.CUT_LATE_MAX then
        return self:cutCropLeft(w.x, w.z, dx, dz, -along)
    end
    return false
end

-- relances en cours : toolReady attend leur fin avant de passer outre
function T:cutPending()
    return self.cutOff ~= nil and self:innerLong()
end

-- pendant le travail : true tant que la machine doit attendre sa coupe (ou qu'un recul part)
function T:cutWatch(leg)
    if self.toolCmd ~= "down" or leg.reverse or leg.mode ~= "tool" or self.lowerUnseen or self.toolCmdTime == nil
        or not self:innerLong() or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        self.cutOff = nil
        return false
    end
    local now = self.io:now()
    local c = self.cutOff
    if self.io:toolIsLowered() then
        self.cutOff = nil
        if c ~= nil and c.tries > 0 then
            local ox, oz = self.io:toolPose()
            local over = math.sqrt((ox - c.x) ^ 2 + (oz - c.z) ^ 2)
            log("%s : coupe de nouveau au travail après %.1f s et %d relance(s), %.1f m passés sans récolter", self:name(), (now - c.t) / 1000,
                c.tries, over)
            local i = self.idx - 1
            if over >= T.CUT_LATE and not leg.virtual and self.an.down[i] and self.wps[i + 1] ~= nil then
                local dx, dz = F.norm(self.wps[i + 1].x - self.wps[i].x, self.wps[i + 1].z - self.wps[i].z)
                self.cutBackAt = nil
                return self:cutBack(i, over, c.x, c.z, dx, dz, "coupe arrêtée")
            end
        end
        return false
    end
    if now - self.toolCmdTime < 1000 * (self.geo.lowerTime or 1) or self.cutGaveUp == self.toolCmdTime then
        return false -- baisse en cours, ou coupe jamais dite au travail : on continue comme avant
    end
    if c == nil then
        local ox, oz = self.io:toolPose()
        self.cutOff = { t = now, x = ox, z = oz, tries = 0, last = now }
        return false
    end
    if now - c.t < T.CUT_OFF_MS then
        return false
    end
    if now - c.last >= T.CUT_AGAIN_MS then
        if c.tries >= T.CUT_TRIES then
            log("%s : ATTENTION coupe toujours pas au travail après %d relances (%s) : on continue", self:name(), c.tries,
                tostring(FieldWorkTaskTool ~= nil and FieldWorkTaskTool.notLoweredWhy or "?"))
            self.cutGaveUp = self.toolCmdTime
            self.cutOff = nil
            return false
        end
        c.tries, c.last = c.tries + 1, now
        log("%s : coupe commandée en bas mais pas au travail (%s) : arrêt, relance %d", self:name(),
            tostring(FieldWorkTaskTool ~= nil and FieldWorkTaskTool.notLoweredWhy or "?"), c.tries)
        self.io:lowerTool()
        if self.io.keepToolOn ~= nil then
            self.io:keepToolOn()
        end
    end
    return c.tries > 0
end
-- [FP-FIN arracheuse-coupe-au-travail]

