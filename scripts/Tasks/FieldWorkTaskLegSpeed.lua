-- [morceau] LegSpeed : vitesse et place devant. Suite de FieldWorkTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTask = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTask -- [morceau]
local F, log = fpp.F, fpp.log -- [morceau]
local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Conduite d'un tronçon
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:legSpeed(leg, s)
    local g = self.geo
    local speed
    if leg.virtual then
        speed = leg.speed or F.TRANSIT_SPEED
        -- [FP Reprise-pose-sur-place] tronçon d'approche roulé outil baissé (reprise sur place) : vitesse de travail
        if leg.workDown and self.toolCmd == "down" then
            speed = min(speed, self:workSpeed())
        end
    elseif leg.reverse then
        speed = g.trailed and F.REVERSE_SPEED_TRAILED or F.REVERSE_SPEED
    elseif leg.mode == "tool" then
        if self.toolCmd == "down" then
            speed = self:workSpeed() -- (17/11) limite de l'outil, régulateur s'il est plus bas, sinon WORK_SPEED : FieldWorkTaskSpeed.lua
        else
            speed = F.APPROACH_SPEED
        end
    elseif leg.kind == "link" then
        speed = F.TRANSIT_SPEED
    else
        speed = F.TURN_SPEED
    end
    if leg.virtual and leg.reverse then
        speed = g.trailed and F.REVERSE_SPEED_TRAILED or F.REVERSE_SPEED
    end
    -- [FP-DEBUT Vigne-vitesse-manoeuvre 1.5.7.7]
    -- (2/12 21h00, log 1.5.7.6, 207 V Vario + prétailleuse, vigne 249) demi-tour remplacé par un chemin : 9,9 km/h
    -- au départ, 4,6 puis 8,3 km/h dans le virage (chemin à TRANSIT_SPEED 15, borné seulement par le rayon).
    -- En vigne, tout tronçon en avant hors travail (demi-tour, chemin, approche) au plus VINE_MOVE_SPEED km/h.
    if self.opts ~= nil and self.opts.vineRows ~= nil and not leg.reverse
        and not (leg.mode == "tool" and self.toolCmd == "down") then
        speed = math.min(speed, FieldWorkTask.VINE_MOVE_SPEED)
        -- roues braquées presque à fond : VINE_LOCK_SPEED km/h (capture 2/12 : accélère braqué à fond et ripe)
        local v = self.vehicle
        if v ~= nil and type(v.rotatedTime) == "number" and type(v.maxRotTime) == "number" and v.maxRotTime > 0.05 then
            local minRot = type(v.minRotTime) == "number" and math.abs(v.minRotTime) > 0.05 and math.abs(v.minRotTime) or v.maxRotTime
            local lim = v.rotatedTime >= 0 and v.maxRotTime or minRot
            if math.abs(v.rotatedTime) >= FieldWorkTask.VINE_LOCK_SHARE * lim then
                speed = math.min(speed, FieldWorkTask.VINE_LOCK_SPEED)
                if not leg.vineLockLogged then
                    leg.vineLockLogged = true
                    log("%s : vigne : roues braquées à %.0f %%, vitesse bornée à %.0f km/h", self:name(), math.abs(v.rotatedTime) / lim * 100, FieldWorkTask.VINE_LOCK_SPEED)
                end
            end
        end
    end
    -- [FP-FIN Vigne-vitesse-manoeuvre 1.5.7.7]
    if not leg.reverse then
        speed = F.curveSpeed(leg.ref, s, max(6, speed / 3.6 * 2), speed)
        local exitBase = speed -- [FP vitesse-sortie-virage]
        -- [FP-DEBUT vitesse-virage-anticipe] virage net devant (pulvé à 25 km/h qui zigzaguait à chaque coin)
        if F.cornerSpeed ~= nil and speed > F.TURN_SPEED then
            local v, d, turn, radius = F.cornerSpeed(leg.ref, s, speed)
            if d ~= nil and v < speed then
                local key = math.floor((s + d) / 10)
                if leg.cornerLogKey ~= key then
                    leg.cornerLogKey = key
                    log("%s : virage à %.0f m (%.0f°, rayon %.1f m) : %.1f -> %.1f km/h", self:name(), d, math.deg(turn), radius, speed, v)
                end
                speed = v
            end
        end
        -- [FP-FIN vitesse-virage-anticipe]
        -- [FP-DEBUT vitesse-sortie-virage]
        if exitBase > F.TURN_SPEED and FieldWorkTask.EXIT_ON then
            speed = self:cornerExitSpeed(leg, s, speed)
        else
            -- courbe lente : point de départ de la remontée progressive tenu à jour
            leg.exitV, leg.exitT = speed, self.io:now()
        end
        -- [FP-FIN vitesse-sortie-virage]
    end
    return speed
end

-- [FP-DEBUT vitesse-sortie-virage]
-- Sortie de virage : pas de remise en vitesse tant que les roues sont braquées (rayon réel des roues x CURVE_SPEED)
-- ou que le tracteur n'est pas dans l'axe de la ligne (EXIT_HEAD_MIN..EXIT_HEAD_MAX degrés) ; ensuite, remise en
-- vitesse progressive (EXIT_ACCEL km/h par s). Seulement au-dessus de TURN_SPEED (manœuvres non touchées).
FieldWorkTask.EXIT_ON = true
FieldWorkTask.EXIT_HEAD_MIN = 5     -- degrés d'écart de cap sans effet
FieldWorkTask.EXIT_HEAD_MAX = 25    -- degrés d'écart de cap = vitesse mini de virage
FieldWorkTask.EXIT_ACCEL = 2        -- km/h par seconde au plus en reprenant de la vitesse
FieldWorkTask.EXIT_STEER_MIN = 0.25 -- part du braquage maxi sans effet (corrections en ligne droite)

function FieldWorkTask:steerShare()
    local v = self.vehicle
    if v ~= nil and type(v.rotatedTime) == "number" and type(v.maxRotTime) == "number" and v.maxRotTime > 0.05 then
        local minRot = type(v.minRotTime) == "number" and math.abs(v.minRotTime) > 0.05 and math.abs(v.minRotTime) or v.maxRotTime
        local lim = v.rotatedTime >= 0 and v.maxRotTime or minRot
        return math.min(1, math.abs(v.rotatedTime) / lim)
    end
    return nil
end

function FieldWorkTask:cornerExitSpeed(leg, s, speed)
    local g, io = self.geo, self.io
    local limit, why = speed, nil
    -- roues braquées : rayon réel
    local share = self:steerShare()
    if share ~= nil and share > FieldWorkTask.EXIT_STEER_MIN then
        local a = share * (g.maxSteer or math.rad(40))
        local radius = (g.wheelBase or 2.8) / math.max(math.tan(a), 1e-3)
        local v = max(F.CORNER_MIN, radius * F.CURVE_SPEED)
        if v < limit then
            limit, why = v, string.format("roues braquées %.0f %% (rayon %.1f m)", share * 100, radius)
        end
    end
    -- tracteur pas dans l'axe de la ligne
    if io.tractorPose ~= nil then
        local _, _, hx, hz = io:tractorPose()
        if hx ~= nil then
            local tx, tz = F.Ref.tangent(leg.ref, s, 1.5)
            local err = math.deg(abs(F.angle(hx, hz, tx, tz)))
            local lo, hi = FieldWorkTask.EXIT_HEAD_MIN, FieldWorkTask.EXIT_HEAD_MAX
            if err > lo then
                local t = math.min(1, (err - lo) / (hi - lo))
                local v = speed - (speed - F.CORNER_MIN) * t
                if v < limit then
                    limit, why = v, string.format("cap à %.0f° de la ligne", err)
                end
            end
        end
    end
    local now = io:now()
    local out = limit
    -- remise en vitesse progressive après un ralentissement (virage devant ou sortie)
    if leg.exitV ~= nil and leg.exitT ~= nil and out > leg.exitV then
        out = min(out, leg.exitV + FieldWorkTask.EXIT_ACCEL * max(0, now - leg.exitT) / 1000)
        if why == nil and out < limit then
            why = "remise en vitesse progressive"
        end
    end
    leg.exitV, leg.exitT = out, now
    if why ~= nil and out < speed then
        local key = why:sub(1, 6) .. math.floor(s / 10)
        if leg.exitLogKey ~= key then
            leg.exitLogKey = key
            log("%s : sortie de virage : %s : %.1f -> %.1f km/h", self:name(), why, speed, out)
        end
    end
    return out
end
-- [FP-FIN vitesse-sortie-virage]
FieldWorkTask.VINE_MOVE_SPEED = 6 -- km/h : vigne, en avant hors travail
FieldWorkTask.VINE_LOCK_SPEED = 3 -- km/h : vigne, roues braquées presque à fond
FieldWorkTask.VINE_LOCK_SHARE = 0.8

-- S devant ou juste derrière : la ligne tourne à gauche et à droite entre s - CURVE_S_BACK et s + CURVE_S_AHEAD
function FieldWorkTask:curveIsS(ref, s)
    local step, eps = FieldWorkTask.CURVE_LOOK_STEP, FieldWorkTask.CURVE_S_EPS
    local left, right = false, false
    local d = -FieldWorkTask.CURVE_S_BACK
    while d <= FieldWorkTask.CURVE_S_AHEAD do
        local k = F.curvature(ref, math.max(0, s + d), step)
        if k > eps then left = true elseif k < -eps then right = true end
        if left and right then return true end
        d = d + step
    end
    return false
end
-- (1.3.7.1) visée raccourcie seulement dans un vrai coin : pas dans un S (courbes à gauche et à droite entre
-- CURVE_S_BACK m derrière et CURVE_S_AHEAD m devant), où elle fait zigzaguer l'outil traîné
FieldWorkTask.CURVE_S_AHEAD = 30
FieldWorkTask.CURVE_S_BACK = 20
FieldWorkTask.CURVE_S_EPS = 0.03 -- 1/m : courbure en dessous = droit

-- outil traîné en portefeuille pendant un recul : arrêt, avance pour se réaligner, puis le recul reprend
function FieldWorkTask:straighten()
    local leg = self.leg
    self.leg = nil
    if not leg.virtual then
        -- le tronçon du plan est rejoué depuis la file : il garde ses indices
        leg.virtualReplay = true
    end
    if not self:alignBefore(leg, "mise en portefeuille") then
        -- pas de place devant : le recul reprend tel quel (angle borné par la consigne)
        self:startLeg(leg)
    end
end

-- recherche d'alignement : avance droite (tracteur dans son axe) jusqu'à ce que l'outil traîné soit dans l'axe du
-- tracteur (ALIGN_HITCH), au plus ALIGN_K x (h + L) m, sans sortir du champ ; puis le tronçon leg (le recul).
-- Renvoie false si l'attelage est déjà droit ou s'il n'y a pas la place
-- (17/11) outil surveillé contre la bordure permise : derrière le tracteur (traîné ou porté à l'arrière) ; un outil
-- devant (coupe, behind < 0) dépasse au-dessus du sol comme le générateur l'accepte au bout des passes : seul le
-- tracteur compte (le chercheur de chemin ne contrôle aussi que le véhicule et les côtés du train)
function FieldWorkTask:toolWatched()
    return (self.geo.behind or 0) > 0
end

-- point libre devant pour s'aligner (FieldWorkTaskStuck.lua y ajoute les obstacles mémorisés)
function FieldWorkTask:aheadFree(x, z)
    return self.io:pointAllowed(x, z)
end

function FieldWorkTask:alignBefore(leg, why)
    local g = self.geo
    local x, z, hx, hz = self.io:tractorPose()
    local _, _, ux, uz = self.io:toolPose()
    local gamma = abs(F.wrap(F.heading(hx, hz) - F.heading(ux, uz)))
    if gamma <= FieldWorkTask.ALIGN_HITCH then
        return false
    end
    local maxLen = max(FieldWorkTask.ALIGN_MIN * 2, FieldWorkTask.ALIGN_K * ((g.h or 0) + (g.L or 0)))
    local len = 0
    while len + 1 <= maxLen do
        local d = len + 1 + FieldWorkTask.ALIGN_FRONT
        if not self:aheadFree(x + hx * d, z + hz * d) then -- (17/11) loin des obstacles mémorisés aussi : FieldWorkTaskStuck.lua
            break
        end
        len = len + 1
    end
    if len < FieldWorkTask.ALIGN_MIN then
        log("%s : attelage à %.0f° %s : pas de place devant pour s'aligner, recul tel quel", self:name(), math.deg(gamma), why)
        return false
    end
    local fwd = self:virtualLeg({ { x = x, z = z }, { x = x + hx * len, z = z + hz * len } }, false, "tractor", "alignement", F.ALIGN_SPEED, true)
    fwd.untilAligned = true
    table.insert(self.queue, 1, leg)
    table.insert(self.queue, 1, fwd)
    self.stats.aligns = self.stats.aligns + 1
    log("%s : recherche d'alignement %s : attelage à %.0f°, avance droite (%.0f m au plus)", self:name(), why, math.deg(gamma), len)
    self:startLeg(table.remove(self.queue, 1))
    return true
end
