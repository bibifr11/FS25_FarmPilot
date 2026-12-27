-- [morceau] Finish : fin de rang et fin d'angle de l'arracheuse. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log = fpp.F, fpp.T, fpp.log -- [morceau]

-- [FP-DEBUT arracheuse-fin-rang-ramasseuse]
-- arracheuse (coupe devant, ramasseuse derrière) : le plan finit la ligne à la coupe et pose le repère de fin de
-- ligne. Au repère : si c'est possible (machine sur le champ, Strict compris, pas
-- d'obstacle connu ; roues dans leurs traces du rang), avance tout droit, outil baissé, jusqu'à ce que la ramasseuse (repères arrière) ait passé le bout
-- de la ligne de ROOT_FINISH_OVER ; puis demi-tour dans la fourrière depuis là. Si ce demi-tour n'y a pas la place :
-- recul droit de la même longueur (pose de la fin de ligne) et demi-tour recalculé depuis là (rootturn, endLeg)
T.ROOT_FINISH_MIN = 0.3  -- m : en dessous, rien à finir
T.ROOT_FINISH_MAX = 8    -- m : avance au plus
T.ROOT_FINISH_OVER = 0.3 -- m : ramasseuse au-delà du bout de la ligne
T.ROOT_FINISH_MARGIN = 0.5 -- m : marge devant la machine
function T:rootFinishRow(b0)
    if self.opts == nil or self.opts.vineRows ~= nil or self.geo == nil or self.geo.trailed then
        return false
    end
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local a, b = self.wps[b0 - 2], self.wps[b0 - 1]
    local tool = self.io.mainTool
    if a == nil or b == nil or tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return false
    end
    local okM, _, _, mb = pcall(tool.getAIMarkers, tool)
    if not okM or mb == nil then
        return false
    end
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    local bx, _, bz = getWorldTranslation(mb)
    local need = (b.x - bx) * dx + (b.z - bz) * dz + T.ROOT_FINISH_OVER
    if need < T.ROOT_FINISH_MIN then
        return false
    end
    need = math.min(need, T.ROOT_FINISH_MAX)
    local fm = ox ~= nil and math.max(0, (ox - px) * hx + (oz - pz) * hz) or 0
    local half = T.Y_HALF or 1.6
    local v = self.vehicle
    if v ~= nil and v.size ~= nil then
        half = math.max(half, (tonumber(v.size.width) or 0) / 2)
    end
    local lx, lz = F.left(hx, hz)
    local io = self.io
    local function ok(k)
        local fx, fz = px + hx * (k + fm + T.ROOT_FINISH_MARGIN), pz + hz * (k + fm + T.ROOT_FINISH_MARGIN)
        for _, q in ipairs({ -half, 0, half }) do
            local x, z = fx + lx * q, fz + lz * q
            if io.onField ~= nil and not io:onField(x, z) then
                return false, "hors du champ"
            end
            for _, zn in ipairs(self.obstacleZones or {}) do
                if zn.x ~= nil and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
                    return false, "obstacle"
                end
            end
        end
        -- roues : dans les traces qu'elles ont faites dans le rang (tout droit dans l'axe), pas de contrôle de culture
        return true
    end
    local len, why = 0, nil
    local k = 0.5
    while k <= need + 0.01 do
        local good, w = ok(math.min(k, need))
        if not good then
            why = w
            break
        end
        len = math.min(k, need)
        k = k + 0.5
    end
    if len < T.ROOT_FINISH_MIN then
        log("%s : arracheuse : fin du rang %s pour la ramasseuse (%.1f m) impossible (%s), demi-tour depuis ici", self:name(), tostring(b.row), need,
            tostring(why))
        return false
    end
    -- coupe levée au point de levée : rebaissée pour que la ramasseuse travaille jusqu'au bout (rien à couper devant)
    if self.toolCmd ~= "down" then
        self:toolDown("fin du rang pour la ramasseuse", self.idx)
    end
    local leg = self:virtualLeg({ { x = px, z = pz }, { x = px + dx * len, z = pz + dz * len } }, false, "tractor", "fin du rang", F.TURN_SPEED, true)
    leg.after = "rootfinish"
    leg.finishLen = len
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = nil
    self:setState("manoeuvre")
    log("%s : arracheuse : rang %s fini pour la ramasseuse : avance droite de %.1f m outil baissé (besoin %.1f m%s), puis demi-tour", self:name(),
        tostring(b.row), len, need, why ~= nil and (", arrêt : " .. why) or "")
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTour] %s : arracheuse : fin de rang %s pour la ramasseuse, avance %.1f m / %.1f m", self:name(), tostring(b.row), len, need))
    end
    return true
end

-- coins du 1er tour (passe du bord et bandes) : le plan pose wp.rootFinish sur le point de levée, coupe au bout du
-- champ, suivi du recul de la bande. Au point de levée : outil gardé baissé, à la fin du tronçon avance droite jusqu'à
-- ce que la ramasseuse dépasse l'endroit où était la coupe de ROOT_FINISH_OVER (si possible : io:onField = champ et
-- bordure permise hors Strict, contour seul en Strict ; hors obstacles connus ; sinon avance raccourcie ou rien), puis
-- levée, recul droit de la même longueur jusqu'au repère, puis la suite du plan (recul de la bande)
function T:rootFinishFree(px, pz, hx, hz, need)
    local ox, oz = self.io:toolPose()
    local fm = ox ~= nil and math.max(0, (ox - px) * hx + (oz - pz) * hz) or 0
    local half = T.Y_HALF or 1.6
    local v = self.vehicle
    if v ~= nil and v.size ~= nil then
        half = math.max(half, (tonumber(v.size.width) or 0) / 2)
    end
    local lx, lz = F.left(hx, hz)
    local io = self.io
    local function ok(k)
        local fx, fz = px + hx * (k + fm + T.ROOT_FINISH_MARGIN), pz + hz * (k + fm + T.ROOT_FINISH_MARGIN)
        for _, q in ipairs({ -half, 0, half }) do
            local x, z = fx + lx * q, fz + lz * q
            if io.onField ~= nil and not io:onField(x, z) then
                return false, "hors du champ"
            end
            for _, zn in ipairs(self.obstacleZones or {}) do
                if zn.x ~= nil and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
                    return false, "obstacle"
                end
            end
        end
        return true
    end
    local len, why = 0, nil
    local k = 0.5
    while k <= need + 0.01 do
        local good, w = ok(math.min(k, need))
        if not good then
            why = w
            break
        end
        len = math.min(k, need)
        k = k + 0.5
    end
    return len, why
end

function T:cornerFinishStart(i)
    local w = self.wps[i]
    if w == nil or not w.rootFinish or self.geo == nil or self.geo.trailed or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        return false
    end
    local tool = self.io.mainTool
    if tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return false
    end
    local okM, ml, mr, mb = pcall(tool.getAIMarkers, tool)
    if not okM or ml == nil or mr == nil or mb == nil then
        return false
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local lx, _, lz = getWorldTranslation(ml)
    local rx, _, rz = getWorldTranslation(mr)
    local bx, _, bz = getWorldTranslation(mb)
    local need = ((lx + rx) / 2 - bx) * hx + ((lz + rz) / 2 - bz) * hz + T.ROOT_FINISH_OVER
    if need < T.ROOT_FINISH_MIN then
        return false
    end
    need = math.min(need, T.ROOT_FINISH_MAX)
    self.cornerFin = { i = i, need = need }
    log("%s : arracheuse : coin, point de levée %s : outil gardé baissé, fin pour la ramasseuse (%.1f m) au bout du tronçon", self:name(), tostring(i), need)
    return true
end

-- fin du tronçon du plan qui finit au point de levée : avance droite, levée, recul jusqu'au repère, suite du plan
function T:cornerFinishLegs(k1)
    local cf = self.cornerFin
    if cf == nil or k1 < cf.i then
        return false
    end
    self.cornerFin = nil
    if k1 > cf.i then -- tronçon qui ne finit pas au point de levée : pas d'avance, levée comme avant
        self:toolUp("fin du rang", cf.i)
        return false
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local len, why = self:rootFinishFree(px, pz, hx, hz, cf.need)
    if len < T.ROOT_FINISH_MIN then
        log("%s : arracheuse : coin, fin pour la ramasseuse impossible (%s), outil levé, suite du plan", self:name(), tostring(why))
        self:toolUp("coin, fin impossible", cf.i)
        return false
    end
    local fwd = self:virtualLeg({ { x = px, z = pz }, { x = px + hx * len, z = pz + hz * len } }, false, "tractor", "fin du coin", F.TURN_SPEED, true)
    fwd.after = "cornerup"
    local back = self:virtualLeg({ { x = px + hx * len, z = pz + hz * len }, { x = px, z = pz } }, true, "tractor", "recul au repère", F.REVERSE_SPEED, true)
    self.queue = { fwd, back }
    self.joinIdx = math.min(cf.i + 1, #self.wps)
    self:setState("manoeuvre")
    log("%s : arracheuse : coin fini pour la ramasseuse : avance droite de %.1f m outil baissé (besoin %.1f m%s), levée, recul de %.1f m, suite du plan au point %d",
        self:name(), len, cf.need, why ~= nil and (", arrêt : " .. why) or "", len, self.joinIdx)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTour] %s : arracheuse : coin, fin pour la ramasseuse %.1f m / %.1f m", self:name(), len, cf.need))
    end
    return true
end

-- fin de l'avance : demi-tour dans la fourrière depuis là ; garde de quoi reculer si ce demi-tour n'a pas la place
function T:rootFinishDone(leg)
    local obs = self.obs
    local b1 = obs ~= nil and obs.invalid ~= nil and obs.invalid.b1 or nil
    if self.toolCmd == "down" then
        self:toolUp("fin du rang d'arracheuse", self.idx)
    end
    if b1 ~= nil and self.rootKTurn ~= nil and self:rootKTurn(b1 + 1) then
        local q = self.queue[1]
        if q ~= nil and q.hand ~= nil and q.hand.y ~= nil then
            q.hand.y.finishBack = { len = leg.finishLen or 0, obs = obs }
        end
        self.obs = nil
        return
    end
    self:rootFinishBack(leg.finishLen or 0, obs, "demi-tour du catalogue")
end

-- recul droit de len m (retour au bout de la ligne de la coupe), puis demi-tour recalculé (rootturn, endLeg)
function T:rootFinishBack(len, obs, why)
    self.leg = nil
    self.queue = {}
    self.fpRootTurn = nil
    self.obs = obs
    if len < T.ROOT_FINISH_MIN or obs == nil then
        self:invalidRecalc()
        return
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local leg = self:virtualLeg({ { x = px, z = pz }, { x = px - hx * len, z = pz - hz * len } }, true, "tractor", "recul avant demi-tour", F.REVERSE_SPEED, true)
    leg.after = "rootturn"
    self.queue = { leg }
    self.joinIdx = nil
    self:setState("recul")
    log("%s : arracheuse : pas de demi-tour depuis la fin du rang (%s) : recul droit de %.1f m puis demi-tour recalculé", self:name(), why, len)
end
-- [FP-FIN arracheuse-fin-rang-ramasseuse]
T.Y_HALF = 1.6               -- m au moins : demi-largeur de la machine
