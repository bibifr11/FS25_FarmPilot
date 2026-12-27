-- [morceau] Reverse : marche arrière jusqu'au cap. Suite de FieldWorkTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTask = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTask -- [morceau]
local F, log = fpp.F, fpp.log -- [morceau]
local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt -- [morceau]

-- [FP Recul-trace-cap] point visé au bout d'un recul et distance qui reste (outil traîné, sinon tracteur)
function FieldWorkTask:reverseLeft(leg)
    local sT = leg.ref.sEnd
    if not leg.virtual and leg.sAt ~= nil and leg.sAt[leg.k1] ~= nil then
        sT = leg.sAt[leg.k1]
    end
    local tx, tz = F.Ref.point(leg.ref, sT)
    local cx, cz
    if leg.mode == "tool" then
        cx, cz = self.io:toolPose()
    else
        cx, cz = self.io:tractorPose()
    end
    return tx, tz, sqrt((cx - tx) ^ 2 + (cz - tz) ^ 2)
end

-- [FP-DEBUT manoeuvre-recul-jusqu-au-cap]
-- Arracheuse, manœuvre calculée sur place : au bout d'un recul (point atteint), si le cap est à plus de
-- REV_HEAD_OK degrés de celui du tracé, le recul continue braqué vers le bon cap (comme à la main : on recule
-- jusqu'à être dans l'axe), REV_HEAD_EXT m au plus, tant que l'arrière reste dans le champ et loin des obstacles.
FieldWorkTask.REV_HEAD_OK = 5      -- degrés : cap bon à la fin du recul
FieldWorkTask.REV_HEAD_EXT = 6     -- m de recul en plus au plus
FieldWorkTask.REV_HEAD_KMH = 2     -- km/h pendant ce recul en plus
FieldWorkTask.REV_HEAD_PROBE = 3   -- m : point contrôlé derrière le véhicule (sens du recul)
FieldWorkTask.REV_HEAD_ON = false -- [FP arracheuse-equerre] coupé : l'arracheuse fait son demi-tour en équerre
function FieldWorkTask:reverseToHeading(leg, dt, px, pz, hx, hz)
    if not FieldWorkTask.REV_HEAD_ON or not leg.reverse or not leg.virtual or leg.catalog ~= true or leg.mode == "tool" or leg.headDone
        or self.opts == nil or self.opts.vineRows ~= nil
        or ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local io, g = self.io, self.geo
    local sT = leg.ref.sEnd
    local dx, dz = F.Ref.tangent(leg.ref, sT, 1.5) -- sens de marche du recul
    local err = F.wrap(F.heading(hx, hz) - F.heading(dx, dz) - math.pi)
    local h = leg.headExt
    local done = math.abs(err) <= math.rad(FieldWorkTask.REV_HEAD_OK)
    local why = nil
    if not done then
        local bx, bz = px + dx * FieldWorkTask.REV_HEAD_PROBE, pz + dz * FieldWorkTask.REV_HEAD_PROBE
        if h ~= nil and math.sqrt((px - h.x) ^ 2 + (pz - h.z) ^ 2) >= FieldWorkTask.REV_HEAD_EXT then
            why = string.format("%.0f m de recul en plus atteints", FieldWorkTask.REV_HEAD_EXT)
        elseif io.pointAllowed ~= nil and not io:pointAllowed(bx, bz) then
            why = "plus de place derrière (bord du champ)"
        elseif self.approachObstacle ~= nil and self:approachObstacle(bx, bz) then
            why = "obstacle derrière"
        end
    end
    if done or why ~= nil then
        leg.headDone = true
        if h ~= nil then
            log("%s : recul prolongé de %.1f m : cap à %.0f° du tracé (%s)", self:name(), math.sqrt((px - h.x) ^ 2 + (pz - h.z) ^ 2),
                math.deg(math.abs(err)), done and "aligné" or why)
        end
        return false
    end
    if h == nil then
        leg.headExt = { x = px, z = pz }
        log("%s : fin de recul à %.0f° du cap du tracé : recul prolongé braqué jusqu'au cap (%.0f m au plus)", self:name(),
            math.deg(math.abs(err)), FieldWorkTask.REV_HEAD_EXT)
    end
    -- point visé dans le sens de marche voulu, depuis la position : braquage qui ramène le cap sur celui du tracé
    local frac = F.steerReverse(px, pz, hx, hz, px + dx * 4, pz + dz * 4, g.wheelBase, g.maxSteer)
    io:drive(dt, frac, math.min(FieldWorkTask.REV_HEAD_KMH, F.REVERSE_SPEED), false)
    return true
end
-- [FP-FIN manoeuvre-recul-jusqu-au-cap]

-- [FP-DEBUT manoeuvre-recul-de-travers]
FieldWorkTask.REV_END_MAX_DEG = 10 -- degrés d'écart de cap toléré à la fin d'un recul de manœuvre
FieldWorkTask.REV_END_TRIES = 2    -- recalculs au plus pour un même bout de rang
function FieldWorkTask:reverseEndRecalc(leg)
    local L = leg.detourL
    if not leg.virtual or leg.catalog ~= true or L == nil or #self.queue == 0 or self.catalogDetour == nil
        or leg.mode == "tool" or self.opts == nil or self.opts.vineRows ~= nil
        or ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local sT = leg.ref.sEnd
    local dx, dz = F.Ref.tangent(leg.ref, sT, 1.5)
    local _, _, hx, hz = self.io:tractorPose()
    local err = math.abs(F.wrap(F.heading(hx, hz) - F.heading(dx, dz) - math.pi))
    if err <= math.rad(FieldWorkTask.REV_END_MAX_DEG) then
        return false
    end
    self.revEndFix = self.revEndFix or {}
    local n = (self.revEndFix[L] or 0) + 1
    if n > FieldWorkTask.REV_END_TRIES then
        log("%s : fin de recul de travers (%.0f°) : déjà %d recalcul(s) pour ce rang, suite de la manœuvre gardée", self:name(), math.deg(err), n - 1)
        return false
    end
    self.revEndFix[L] = n
    if self.rootKHere ~= nil and self:rootKHere(L, "recul fini de travers") then -- [FP arracheuse-demi-tour-depuis-ici]
        return true
    end
    local saved = self.queue
    self.queue = {}
    local ok, done = pcall(self.catalogDetour, self, L)
    if ok and done then
        log("%s : fin de recul de travers (%.0f° du tracé, plus de %d°) : manœuvre recalculée depuis la vraie position vers le début du rang %s (recalcul %d)",
            self:name(), math.deg(err), FieldWorkTask.REV_END_MAX_DEG, tostring(self.wps[L] ~= nil and self.wps[L].row), n)
        return true
    end
    self.queue = saved
    log("%s : fin de recul de travers (%.0f°) : recalcul impossible (%s), suite de la manœuvre gardée", self:name(), math.deg(err),
        ok and "aucune manœuvre" or tostring(done))
    return false
end
-- [FP-FIN manoeuvre-recul-de-travers]

-- fin d'un recul : écart du point suivi (outil traîné, sinon tracteur) au point visé
function FieldWorkTask:logReverseEnd(leg)
    local sT = leg.ref.sEnd
    if not leg.virtual and leg.sAt ~= nil and leg.sAt[leg.k1] ~= nil then
        sT = leg.sAt[leg.k1]
    end
    local tx, tz = F.Ref.point(leg.ref, sT)
    local dx, dz = F.Ref.tangent(leg.ref, sT, 1.5)
    local cx, cz
    if leg.mode == "tool" then
        cx, cz = self.io:toolPose()
    else
        cx, cz = self.io:tractorPose()
    end
    local lx, lz = F.left(dx, dz)
    local along = (cx - tx) * dx + (cz - tz) * dz
    local side = (cx - tx) * lx + (cz - tz) * lz
    local d = sqrt(along * along + side * side)
    local r = self.stats.reverseEnds
    r[#r + 1] = { d = d, along = along, side = side, mode = leg.mode, label = leg.label or leg.maneuver }
    log("%s : fin de recul (%s, %s) : %s à %.2f m du point visé (côté %.2f m, en long %.2f m)", self:name(), tostring(leg.label or leg.maneuver or "plan"),
        leg.mode == "tool" and "outil traîné" or "tracteur", leg.mode == "tool" and "outil" or "tracteur", d, side, along)    -- [FP Recul-trace-cap] cap du point suivi et de l'attelage à la fin du recul (le recul va vers -tangente)
    local _, _, hx, hz = self.io:tractorPose()
    local _, _, ux, uz = self.io:toolPose()
    local fh = leg.mode == "tool" and F.heading(ux, uz) or F.heading(hx, hz)
    log("%s : fin de recul : cap %s %.0f° (tangente du tracé %.0f°, écart %.1f°), attelage %.1f°", self:name(), leg.mode == "tool" and "de l'outil" or "du tracteur",
        math.deg(fh), math.deg(F.heading(dx, dz)), math.deg(F.wrap(fh - F.heading(dx, dz))), math.deg(F.wrap(F.heading(hx, hz) - F.heading(ux, uz))))
end
