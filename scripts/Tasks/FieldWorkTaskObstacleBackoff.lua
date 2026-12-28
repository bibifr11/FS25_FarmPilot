-- [morceau] Backoff : recul devant un obstacle et blocage. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log = fpp.F, fpp.T, fpp.log -- [morceau]
local sqrt, abs, max = math.sqrt, math.abs, math.max -- [morceau]
T.BACKOFF = 8               -- m de recul au plus pour se dégager
T.BACKOFF_MIN = 2           -- m : moins = pas de recul possible
T.BACKOFF_STEP = 1          -- m entre deux contrôles du recul
-- [FP-DEBUT Degagement-braque 1.6.5.5]
T.BACKOFF_CLEAR = 1.0       -- m gardés avant l'objet vu par le capteur arrière
T.BACKOFF_ZONE_CLEAR = 0.3  -- m de plus que le rayon d'un obstacle mémorisé (rayon déjà élargi de ZONE_MARGIN)
T.BACKOFF_ARC_ANGLE = math.rad(30) -- attelage visé au plus pendant un dégagement braqué (outil traîné)
-- [FP-FIN Degagement-braque 1.6.5.5]
T.BLOCK_TRIES = 3           -- [FP alerte-vraiment-bloque] essais de suite sans bouger avant le message d'obstacle
T.BLOCK_MOVE = 1            -- [FP alerte-vraiment-bloque] m : en dessous, la machine n'a pas bougé

-- recul en ligne droite derrière l'attelage (sur le champ, hors culture), puis nouvel essai
function T:backoff()
    local g = self.geo
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz, ux, uz = self.io:toolPose()
    ux, uz = self:cutHeading(ux, uz) -- [FP coupe-attelee-cap] coupe attelée devant : cap remis dans le sens de la marche
    local rear = (g.toolLen or 2) / 2
    local len = 0
    while len + T.BACKOFF_STEP <= T.BACKOFF do
        local d = len + T.BACKOFF_STEP
        local rx, rz = ox - ux * (d + rear), oz - uz * (d + rear)
        if not self.io:pointAllowed(rx, rz) then
            break
        end
        len = d
    end
    -- (01/12, vigne 249 : 8 m de recul à chaque nouvel essai, tracteur parti à reculons dans les bois) reculs de
    -- dégagement : BACKOFF m au plus en tout depuis le dernier travail ou le dernier obstacle vu (tout champ)
    local left = T.BACKOFF - (self.backoffTotal or 0)
    if len > left then
        len = math.floor(left)
    end
    if len < T.BACKOFF_MIN then
        log("%s : pas de place pour reculer%s", self:name(), left < T.BACKOFF_MIN and string.format(" (déjà %.0f m reculés depuis le dernier travail)", self.backoffTotal or 0) or "")
        return false
    end
    -- [FP-DEBUT Vigne-pas-de-recul-dans-le-rang 1.5.8.7]
    -- (2/12 22h22, 1.5.8.6, vigne 249 fin du rang 13 : demi-tour impossible, recul de 8 m sur son tracé = dans le rang
    -- qu'il vient de faire, sans rien gagner, puis « Obstacle au demi-tour ») vigne : pas de recul qui finit dans un
    -- couloir entre deux rangs
    local vr = self.opts ~= nil and self.opts.vineRows or nil
    if vr ~= nil and FPPlanVines ~= nil and FPPlanVines.inLane ~= nil then
        local ok, inside = pcall(FPPlanVines.inLane, vr, px - hx * len, pz - hz * len, hx, hz)
        if ok and inside then
            log("%s : vigne : pas de recul de dégagement : il finirait dans le rang", self:name())
            return false
        end
    end
    -- [FP-FIN Vigne-pas-de-recul-dans-le-rang 1.5.8.7]
    self.backoffTotal = (self.backoffTotal or 0) + len
    local leg
    if g.trailed then
        leg = self:virtualLeg({ { x = ox, z = oz }, { x = ox - ux * len, z = oz - uz * len } }, true, "tool", "dégagement", F.REVERSE_SPEED_TRAILED, true)
    else
        leg = self:virtualLeg({ { x = px, z = pz }, { x = px - hx * len, z = pz - hz * len } }, true, "tractor", "dégagement", F.REVERSE_SPEED, true)
    end
    leg.after = "retry"
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = nil
    log("%s : recul de %.0f m sur son tracé pour se dégager", self:name(), len)
    self:setState("recul")
    return true
end

-- [FP-DEBUT Degagement-braque 1.6.5.5]
-- (5/12 13h11-13h12, 1.6.5.2, vigne 249 ligne 8, point 236 : recul de dégagement droit dans l'axe de l'outil, droit
-- dans le muret (798.8, 305.4), deux fois, puis « Obstacle au demi-tour ». Le dégagement doit se réorienter
-- vers où il n'y a aucun obstacle, pas reculer droit puis s'arrêter devant.) Outil traîné : reculs droit, braqués à
-- gauche et à droite (attelage <= 30°, à fond et à moitié) essayés ; chacun suivi par le bout de l'outil, mètre par
-- mètre : sol permis, loin des obstacles mémorisés, et capteur arrière lancé sur la même courbe (5 m). Le plus long
-- libre est pris (à longueur égale le moins braqué) ; moins de BACKOFF_MIN partout = « pas de place pour reculer ».

-- longueur libre d'un recul de l'outil sur un arc de courbure c (c > 0 : vers la gauche du sens de marche arrière)
function T:backoffArcFree(c, maxLen)
    local g = self.geo
    local ox, oz, ux, uz = self.io:toolPose()
    local rear = (g.toolLen or 2) / 2
    local px, pz, dx, dz = ox, oz, -ux, -uz
    local pts = { { x = px, z = pz } }
    local len, why = 0, nil
    while len + T.BACKOFF_STEP <= maxLen do
        local a = c * T.BACKOFF_STEP
        local ca, sa = math.cos(a), math.sin(a)
        local nx, nz = px + dx * T.BACKOFF_STEP, pz + dz * T.BACKOFF_STEP
        local ndx, ndz = dx * ca + dz * sa, dz * ca - dx * sa
        local rx, rz = nx + ndx * rear, nz + ndz * rear
        if not self.io:pointAllowed(rx, rz) then
            why = "hors du sol permis"
            break
        end
        local hit = nil
        for _, zo in ipairs(self.obstacleZones or {}) do
            if sqrt((zo.x - rx) ^ 2 + (zo.z - rz) ^ 2) < (zo.radius or 1) + T.BACKOFF_ZONE_CLEAR then
                hit = zo
                break
            end
        end
        if hit ~= nil then
            why = string.format("obstacle mémorisé en (%.1f, %.1f)", hit.x, hit.z)
            break
        end
        px, pz, dx, dz = nx, nz, ndx, ndz
        pts[#pts + 1] = { x = px, z = pz }
        len = len + T.BACKOFF_STEP
    end
    -- capteur arrière sur la même courbe, depuis le bout de l'outil
    local io = self.io
    if io.levelRay ~= nil then
        if io.rayCache ~= nil then io.rayCache.AR = nil end
        local okR, dR = pcall(io.levelRay, io, ox - ux * rear, oz - uz * rear, -ux, -uz, io:tractorHalf(), "AR", c)
        if io.rayCache ~= nil then io.rayCache.AR = nil end
        if okR and dR ~= nil then
            local cap = math.max(0, math.floor((dR - T.BACKOFF_CLEAR) / T.BACKOFF_STEP) * T.BACKOFF_STEP)
            if len > cap then
                len = cap
                why = string.format("objet vu à %.1f m (capteur)", dR)
                while #pts > len / T.BACKOFF_STEP + 1 do
                    pts[#pts] = nil
                end
            end
        end
    end
    return len, pts, why
end

local baseBackoffArc = T.backoff
function T:backoff()
    local g = self.geo
    if not g.trailed then
        return baseBackoffArc(self)
    end
    local left = T.BACKOFF - (self.backoffTotal or 0)
    local maxLen = math.min(T.BACKOFF, math.floor(left))
    if maxLen < T.BACKOFF_MIN then
        log("%s : pas de place pour reculer (déjà %.0f m reculés depuis le dernier travail)", self:name(), self.backoffTotal or 0)
        return false
    end
    local k = math.tan(T.BACKOFF_ARC_ANGLE) / math.max(g.L or 3, 1)
    local best, bestC, bestPts = -1, 0, nil
    local parts = {}
    for _, c in ipairs({ 0, k, -k, k / 2, -k / 2 }) do
        local len, pts, why = self:backoffArcFree(c, maxLen)
        parts[#parts + 1] = string.format("%s %.0f m%s", c == 0 and "droit" or string.format("%s %.0f°", c > 0 and "gauche" or "droite",
            math.deg(math.atan(math.abs(c) * math.max(g.L or 3, 1)))), len, why ~= nil and (" (" .. why .. ")") or "")
        if len > best then
            best, bestC, bestPts = len, c, pts
        end
    end
    log("%s : dégagement : %s", self:name(), table.concat(parts, ", "))
    if best < T.BACKOFF_MIN then
        log("%s : pas de place pour reculer (aucun sens libre sur %.0f m)", self:name(), T.BACKOFF_MIN)
        return false
    end
    -- vigne : pas de recul qui finit dans un couloir entre deux rangs (règle Vigne-pas-de-recul-dans-le-rang 1.5.8.7)
    local vr = self.opts ~= nil and self.opts.vineRows or nil
    local last = bestPts[#bestPts]
    local prev = bestPts[#bestPts - 1] or bestPts[1]
    if vr ~= nil and FPPlanVines ~= nil and FPPlanVines.inLane ~= nil and last ~= nil then
        local ex, ez = prev.x - last.x, prev.z - last.z
        local n = sqrt(ex * ex + ez * ez)
        if n > 1e-6 then
            local ok, inside = pcall(FPPlanVines.inLane, vr, last.x, last.z, ex / n, ez / n)
            if ok and inside then
                log("%s : vigne : pas de recul de dégagement : il finirait dans le rang", self:name())
                return false
            end
        end
    end
    self.backoffTotal = (self.backoffTotal or 0) + best
    local leg = self:virtualLeg(bestPts, true, "tool", "dégagement", F.REVERSE_SPEED_TRAILED, true)
    leg.after = "retry"
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = nil
    log("%s : recul de %.0f m %s pour se dégager", self:name(), best, bestC == 0 and "droit" or (bestC > 0 and "braqué à gauche" or "braqué à droite"))
    self:setState("recul")
    return true
end
-- [FP-FIN Degagement-braque 1.6.5.5]

-- (21/11, Lexion champ 56) récolteuse (moissonneuse-batteuse ou ensileuse, jamais un autre outil) dont le calcul de
-- chemin vers le début d'une ligne vient d'échouer : le nouvel essai peut traverser la culture en dernier recours
-- (la barre la coupe, rien n'est écrasé par une benne) ; le premier essai reste strict
function T:joinMayCrossCrop()
    local profile = self.opts ~= nil and self.opts.profile or nil
    return type(profile) == "table" and profile.kind == "recolte" and profile.pickup ~= true and (self.joinFails or 0) >= 1
end

function T:blocked(reason)
    self.joinFails = (self.joinFails or 0) + 1
    local ob = self.obs
    ob.blockedSince = self.io:now()
    -- [FP-DEBUT alerte-vraiment-bloque] (24/12) message au joueur seulement quand la machine est vraiment bloquée :
    -- BLOCK_TRIES essais de suite sans avoir bougé de BLOCK_MOVE m ; avant : « Calcul en cours pour dégagement »
    local bx, bz = self.io:tractorPose()
    local at = self.blockedAtPos
    if at ~= nil and bx ~= nil and (bx - at.x) ^ 2 + (bz - at.z) ^ 2 < T.BLOCK_MOVE ^ 2 then
        self.blockStill = (self.blockStill or 1) + 1
    else
        self.blockStill = 1
        self.blockedAtPos = bx ~= nil and { x = bx, z = bz } or nil
    end
    self.blockedReal = self.blockStill >= T.BLOCK_TRIES
    -- [FP-FIN alerte-vraiment-bloque]
    self:setState(ob.inTurn and "obstacle_demi_tour" or "bloque")
    log("%s : %s : reste sur place, nouvel essai dans %.0f s (essai %d sans bouger%s)", self:name(), reason, T.RETRY / 1000,
        self.blockStill, self.blockedReal and ", alerte" or ", pas d'alerte")
    -- rappel en dernier : le mode peut arrêter la tâche depuis ce rappel
    if self.opts.onBlocked ~= nil and self.blockedReal then
        self.opts.onBlocked(self.vehicle, reason)
    end
end
