-- [morceau] Angle : obstacle à un angle et mesure le long de la ligne. Suite de FieldWorkTaskFieldAvoid.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskFieldAvoid -- [morceau]
local FA, log, F, onLine, partConflicts, partIndex = fpp.FA, fpp.log, fpp.F, fpp.onLine, fpp.partConflicts, fpp.partIndex -- [morceau]
local partText, partRequest = fpp.partText, fpp.partRequest -- [morceau]
local abs, max, min, ceil, sqrt = math.abs, math.max, math.min, math.ceil, math.sqrt -- [morceau]
local logEvery -- [FP Ecart-par-partie]
FA.PART_TAIL = 1.0       -- m roulés après que la dernière partie a passé l'objet

-- pendant l'écart : ligne décalée, puis retour, comparés aux objets vus depuis ; écart refait si une partie ne passe pas
function FA.partsMeasure(task, c)
    local st = c.steps[c.i]
    if st == nil or st.op ~= "drive" or not st.forward or c.ext >= FA.EXTEND_MAX then
        return
    end
    local now = task.io:now()
    if now - (c.partAt or -1e9) < FA.PART_MS then
        return
    end
    c.partAt = now
    local parts = FA.parts(task, true)
    if parts == nil then
        return
    end
    local px, pz = task.io:tractorPose()
    local u = onLine(c.line, c.fr1, px, pz)
    local side = -c.s
    local objs = FA.partObjects(task)
    local rest = c.rest or 0 -- [FP Ecart-partout]
    local v1 = rest + c.s * c.dv
    local why, req
    if u < c.u1 - 0.5 then
        -- 1) ligne décalée, d'où le S est fini jusqu'au retour
        local list = partConflicts(parts, objs, c.line, c.fr1, max(u, c.uS), c.u1, function() return v1 end, FA.PART_CLEAR)
        req = partRequest(parts, list, side)
        if req ~= nil and req.minDv > FA.WIDEN_MIN then
            req.minDv = c.dv + req.minDv
            why = partText(req.worst) .. ", ne passe pas sur la ligne décalée"
        end
    end
    if why == nil and u >= c.u1 - 3 * FA.RETURN_LOOK and u < c.u1 then
        -- 2) retour : la ligne du plan, du début du retour à sa fin
        local list = partConflicts(parts, objs, c.line, c.fr1, c.u1, c.u1 + c.retLen, function() return rest end, FA.PART_CLEAR)
        req = partRequest(parts, list, side)
        if req ~= nil and req.minDv > FA.PART_CLEAR - FA.PART_TRIG then
            req.minDv = max(c.dv, req.minDv)
            why = partText(req.worst) .. ", sur la ligne au retour"
        elseif not c.partOk and u >= c.u1 - 1 then
            c.partOk = true
            log("%s : écart : retour sur la ligne : %d parties passées, rien sur %.0f m", task:name(), #parts, c.retLen)
        end
    end
    if why == nil then
        return
    end
    req.touch = true -- pas de recul : la machine est déjà décalée
    req.moving = true
    local built, no = FA.build(task, req, req.minDv, { k = partIndex(task, c.k), s = c.s, ext = c.ext })
    if built == nil then
        logEvery(task, "partNo", "%s : écart : %s : pas de place pour plus (%s), écart en cours gardé", task:name(), why, tostring(no))
        return
    end
    built.steps = { built.steps[#built.steps] }
    built.ext = c.ext + 1
    built.start = c.start
    task.fieldAvoid = built
    log("%s : écart : %s : écart refait à %.1f m, retour sur la ligne au point %d (%d/%d)", task:name(), why, built.dv, built.j - 1,
        built.ext, FA.EXTEND_MAX)
end

-- obstacle vu : écart si possible ; true = pris en charge
-- [FP-DEBUT Ecart-angle-arracheuse]
-- (19/12, 1.7.4.0 Varitron 470 champ 56 : poteau au bord, vu par la boîte du bras « à 1,7 m de l'axe, écart de 4,4 m
-- demandé » pendant tout le nettoyage de l'angle, aucun écart : FA.eligible refuse tout ce qui n'est pas l'état
-- « rang », sans rien dire ; machine contre le poteau)
-- - passes en avant du nettoyage de l'angle (tronçons « angle : ... », outil baissé) : objet fixe sur la bande de la
--   machine (demi-largeur de la machine ou de la coupe + ANGLE_SIDE + ANGLE_OBJ_R) :
--   . passe 1 / passe 2 : la passe s'arrête ANGLE_CLEAR m avant l'objet (il devient le bord de l'angle), le recul qui
--     suit est raccourci d'autant ;
--   . reprise : décalage loin de l'objet (courbes douces au rayon de braquage), puis retour sur la ligne de la reprise
--     une fois la machine passée ; pas la place (bord du champ, obstacle connu, fin trop proche) : comportement
--     habituel, une ligne au journal ;
-- - tout objet fixe vu par le bras (écart demandé) est gardé dans les zones d'obstacles du champ (obstacleZones) :
--   le calcul de l'angle et les chemins de reprise le voient ;
-- - écart demandé mais refusé : la raison est écrite au journal (au plus une ligne toutes les LOG_MS ms).
FA.ANGLE_CLEAR = 1.0     -- m entre l'avant de la machine et l'objet quand une passe d'angle s'arrête devant lui
FA.ANGLE_SIDE = 0.3      -- m laissés sur le côté entre la machine et l'objet
FA.ANGLE_OBJ_R = 0.3     -- m : rayon compté pour l'objet (poteau, tronc)
FA.ANGLE_STEP = 0.25     -- m : pas des points recalculés
FA.ANGLE_LEN = 10        -- m : longueur de la machine si le jeu ne la donne pas
FA.ZONE_R = 0.5          -- m : rayon donné à l'objet gardé en mémoire (marge des zones ajoutée par FieldWorkTaskObstacle)
FA.LOG_MS = 3000         -- ms entre deux lignes de refus
FA.ARM_FRONT = 2.0       -- [FP Ecart-angle-bras] m : décalage fini à ça avant l'objet vu par le bras

local function isAngleLeg(task)
    local leg = task.leg
    return leg ~= nil and leg.virtual and not leg.reverse and leg.mode == "tool" and leg.ref ~= nil
        and type(leg.label) == "string" and string.sub(leg.label, 1, 7) == "angle :"
end

function logEvery(task, key, fmt, ...)
    local now = task.io ~= nil and task.io:now() or 0
    task.faLogAt = task.faLogAt or {}
    if now - (task.faLogAt[key] or -1e9) >= FA.LOG_MS then
        task.faLogAt[key] = now
        log(fmt, ...)
    end
end

-- objet fixe gardé dans les zones d'obstacles du champ (une seule zone par objet)
function FA.remember(task, o)
    if o == nil or o.x == nil or o.z == nil or task.addObstacleZone == nil or task.obstacleZones == nil then
        return
    end
    for _, zn in ipairs(task.obstacleZones) do
        if zn.x ~= nil and (zn.x - o.x) ^ 2 + (zn.z - o.z) ^ 2 < (zn.radius or 1) ^ 2 then
            return
        end
    end
    local ok, z = pcall(task.addObstacleZone, task, { x = o.x, z = o.z, r = FA.ZONE_R })
    if ok and z ~= nil then
        log("%s : objet fixe (%s) gardé en mémoire en (%.1f, %.1f), rayon %.1f m (%d zones)", task:name(), tostring(o.src or o.what),
            o.x, o.z, z.radius or 0, #task.obstacleZones)
    end
end

-- raison d'un refus d'écart (journal)
function FA.whyNot(task, o)
    local leg = task.leg
    if task.fieldAvoid ~= nil then
        return "écart déjà en cours"
    elseif task.fieldAvoidOff == task.idx then
        return "écart déjà refusé sur cette passe"
    elseif task.harvest == nil or task.geo == nil then
        return "pas une récolte"
    elseif task.geo.trailed then
        return "outil traîné"
    elseif o == nil or o.what ~= "devant" then
        return "obstacle pas devant"
    elseif leg == nil then
        return "pas de tronçon"
    elseif leg.virtual then
        return "tronçon hors plan (" .. tostring(leg.label) .. ")"
    elseif leg.reverse then
        return "en recul"
    elseif leg.mode ~= "tool" then
        return "pas un tronçon de travail"
    elseif task.toolCmd ~= "down" then
        return "outil levé"
    elseif task.state ~= "rang" then
        return "état " .. tostring(task.state)
    end
    return "pas d'écart possible"
end

local function onFieldAt(task, x, z)
    local io = task.io
    local op = io ~= nil and io.opts or task.opts or {}
    local contour = op.field or (op.plan ~= nil and op.plan.boundary) or (io ~= nil and io.boundary) or nil
    if FPPlanGeometry ~= nil and FPPlanGeometry.inside ~= nil and type(contour) == "table" and #contour >= 3 then
        return FPPlanGeometry.inside(contour, x, z)
    end
    if io ~= nil and io.onField ~= nil then
        return io:onField(x, z)
    end
    return true
end

local function copyLeg(task, leg, pts, label)
    local nl = task:virtualLeg(pts, leg.reverse, leg.mode, label, leg.speed, true)
    nl.workDown, nl.angleDown, nl.after = leg.workDown, leg.angleDown, leg.after
    return nl
end

-- points réels d'une polyligne (sans le prolongement ajouté au bout)
local function realN(r)
    return r.n >= 2 and r.n - 1 or r.n
end

-- objet fixe vu pendant une passe en avant du nettoyage de l'angle ; true = pris en charge
function FA.angleObstacle(task, o)
    local Fw = F()
    local leg = task.leg
    if Fw == nil or Fw.Ref == nil or o == nil or o.x == nil or o.z == nil then
        return false
    end
    local Ref = Fw.Ref
    local r = leg.ref
    if string.find(leg.label, "(", 1, true) ~= nil then
        logEvery(task, "angleDone", "%s : %s : objet (%s) en (%.1f, %.1f) déjà pris en compte sur ce tronçon", task:name(), tostring(leg.label),
            tostring(o.src or o.what), o.x, o.z)
        return false
    end
    if r.n < 2 then
        return false
    end
    local nR = realN(r)
    local sEnd = r.s[nR]
    local sNow = leg.lastS or 0
    local so, lo = Ref.project(r, o.x, o.z)
    if so == nil or lo == nil then
        return false
    end
    local half = (tonumber(task.geo.width) or 3) / 2
    local W = max(half, FA.BODY_HALF) + FA.ANGLE_SIDE + FA.ANGLE_OBJ_R
    -- [FP-DEBUT Ecart-angle-bras] (20/12, 1.7.5.3 Varitron 470 champ 56 : sortie du coin, arbre à côté du bras sur la
    -- reprise, pas vu par l'écart (hors de la bande de la machine), bras dans l'arbre, machine bloquée) reprise : objet
    -- du côté du bras, à portée du bras + CLEAR : décalage loin de lui de ce qui manque
    local arm = nil
    if (abs(lo) >= W or so > sEnd + W) and leg.label == "angle : reprise" and o.reach ~= nil and o.side ~= nil
        and so >= sNow - 1 and so <= sEnd then
        local d = lo * o.side
        local needA = o.reach + FA.CLEAR - d
        if d > 0 and needA > 0 then
            arm = { d = d, need = needA }
        end
    end
    -- [FP-FIN Ecart-angle-bras]
    if arm == nil and (abs(lo) >= W or so < sNow - 1 or so > sEnd + W) then
        logEvery(task, "angleOff", "%s : %s : objet (%s) en (%.1f, %.1f) hors de la bande de la machine (%.1f m de côté, %.1f m devant la coupe) : rien à faire",
            task:name(), tostring(leg.label), tostring(o.src or o.what), o.x, o.z, lo, so - sNow)
        return false
    end
    local reach = arm ~= nil and FA.ARM_FRONT or math.sqrt(max(0, W * W - lo * lo)) -- l'avant de la machine touche l'objet à so - reach
    if leg.label ~= "angle : reprise" then
        -- passe 1 / passe 2 : arrêt avant l'objet
        local cut = max(sNow, so - reach - FA.ANGLE_CLEAR)
        if cut >= sEnd - 0.05 then
            return false
        end
        local pts = {}
        for i = 1, nR do
            if r.s[i] < cut - Fw.MERGE then
                pts[#pts + 1] = { x = r.x[i], z = r.z[i] }
            end
        end
        local cx, cz = Ref.point(r, cut)
        if #pts == 0 then
            local bx, bz = Ref.point(r, max(0, cut - 0.5))
            pts[1] = { x = bx, z = bz }
        end
        pts[#pts + 1] = { x = cx, z = cz }
        local cutLen = sEnd - cut
        local q = task.queue ~= nil and task.queue[1] or nil
        local recut = false
        if q ~= nil and q.virtual and q.reverse and q.ref ~= nil and q.ref.n >= 2 then
            local rr = q.ref
            local nQ = realN(rr)
            local s0 = min(cutLen, max(0, rr.s[nQ] - 0.5))
            local qx, qz = Ref.point(rr, s0)
            local qp = { { x = qx, z = qz } }
            for i = 1, nQ do
                if rr.s[i] > s0 + Fw.MERGE then
                    qp[#qp + 1] = { x = rr.x[i], z = rr.z[i] }
                end
            end
            if #qp >= 2 then
                task.queue[1] = copyLeg(task, q, qp, q.label)
                recut = true
            end
        end
        local nl = copyLeg(task, leg, pts, leg.label .. " (arrêt avant un objet)")
        task:startLeg(nl)
        log("%s : ÉCART (nettoyage de l'angle) : objet (%s) en (%.1f, %.1f), %.1f m de côté, %.1f m devant la coupe : %s arrêtée %.1f m avant lui (%.1f m en moins)%s",
            task:name(), tostring(o.src or o.what), o.x, o.z, lo, so - sNow, tostring(leg.label), FA.ANGLE_CLEAR, cutLen,
            recut and ", recul suivant raccourci d'autant" or "")
        return true
    end
    -- reprise : décalage loin de l'objet, puis retour sur la ligne
    local side = arm ~= nil and -o.side or (lo >= 0 and -1 or 1)
    local dv = arm ~= nil and (arm.need + 0.05) or (W - abs(lo) + 0.1)
    local Wc = arm ~= nil and (o.reach + FA.CLEAR - 0.05) or (W - 0.05) -- [FP Ecart-angle-bras] distance gardée à l'objet
    local R = (task.geo.profile ~= nil and tonumber(task.geo.profile.turnRadius)) or 6.2
    local L = (task.vehicle ~= nil and task.vehicle.size ~= nil and tonumber(task.vehicle.size.length)) or FA.ANGLE_LEN
    local Lr = max(4, math.pi * math.sqrt(dv * R / 2))
    local a1 = so - reach - FA.ANGLE_CLEAR
    local a0 = a1 - Lr
    local b0 = so + L + FA.ANGLE_CLEAR + FA.ANGLE_OBJ_R
    local b1 = b0 + Lr
    local why = nil
    if dv > FA.DV_MAX then
        why = string.format("décalage de %.1f m trop grand", dv)
    elseif a1 - sNow < 2 then
        why = "objet trop près pour se décaler"
    elseif b1 > sEnd then
        why = "fin de la reprise trop proche"
    end
    local pts = {}
    if why == nil then
        a0 = max(a0, sNow)
        local function w(s)
            if s <= a0 or s >= b1 then
                return 0
            elseif s < a1 then
                return dv * (1 - math.cos(math.pi * (s - a0) / (a1 - a0))) / 2
            elseif s <= b0 then
                return dv
            end
            return dv * (1 + math.cos(math.pi * (s - b0) / (b1 - b0))) / 2
        end
        local s = max(0, sNow - 1)
        while true do
            local px, pz = Ref.point(r, s)
            local tx, tz = Ref.tangent(r, s, 1)
            local lx, lz = Fw.left(tx, tz)
            local off = side * w(s)
            local x, z = px + lx * off, pz + lz * off
            if off ~= 0 then
                if not onFieldAt(task, x, z) then
                    why = string.format("hors du champ en (%.1f, %.1f)", x, z)
                    break
                end
                for _, zn in ipairs(task.obstacleZones or {}) do
                    if zn.x ~= nil and (zn.x - o.x) ^ 2 + (zn.z - o.z) ^ 2 > (zn.radius or 1) ^ 2
                        and (x - zn.x) ^ 2 + (z - zn.z) ^ 2 < (zn.radius or 1) ^ 2 then
                        why = string.format("autre obstacle connu en (%.1f, %.1f)", zn.x, zn.z)
                        break
                    end
                end
                if why ~= nil then
                    break
                end
            end
            if s >= so - reach and s <= so + L and (x - o.x) ^ 2 + (z - o.z) ^ 2 < Wc ^ 2 then
                why = "décalage insuffisant dans la courbe"
                break
            end
            pts[#pts + 1] = { x = x, z = z }
            if s >= sEnd then
                break
            end
            s = min(sEnd, s + FA.ANGLE_STEP)
        end
    end
    if why ~= nil or #pts < 2 then
        logEvery(task, "angleNo", "%s : écart (nettoyage de l'angle, reprise) : objet (%s) en (%.1f, %.1f), %.1f m de côté : pas d'écart (%s), comportement habituel",
            task:name(), tostring(o.src or o.what), o.x, o.z, lo, tostring(why or "trop peu de points"))
        return false
    end
    task:startLeg(copyLeg(task, leg, pts, leg.label .. " (écart)"))
    log("%s : ÉCART (nettoyage de l'angle, reprise) : objet (%s) en (%.1f, %.1f), %.1f m de côté, %.1f m devant la coupe : décalage de %.1f m %s sur %.1f m, retour sur la ligne %.1f m après lui",
        task:name(), tostring(o.src or o.what), o.x, o.z, lo, so - sNow, dv, side > 0 and "à gauche" or "à droite", b1 - a0, b1 - so)
    return true
end
-- [FP-FIN Ecart-angle-arracheuse]

-- [FP-DEBUT Ecart-mesure-ligne]
-- (20/12, 1.7.4.7 Varitron 470 champ 56, point 576 : reprise sur place avec la machine à 10° de la ligne ; la boîte du
-- bras, dans l'axe de la machine, a lu l'arbre à 1,7 m de l'axe à 16 m devant au lieu de ~4,5 m de la ligne : écart de
-- 3,7 m au lieu de ~0,6 m) bord intérieur de l'obstacle mesuré de côté par rapport à la ligne du plan à sa hauteur :
-- écart = portée du bras + AHEAD_CLEAR - distance à la ligne (FA.CLEAR remplace ensuite AHEAD_CLEAR, comme avant)
FA.LINE_BACK = 3         -- points du plan regardés avant le point en cours
FA.LINE_AHEAD = 60       -- points du plan regardés après
FA.LINE_MAX = 3.0        -- m : obstacle plus loin que ça de la ligne en long (hors des morceaux regardés) : mesure gardée

-- distance de côté (du côté du bras, positive) de (x, z) à la ligne du plan près du point en cours ; nil si illisible
local function sideToLine(task, x, z, side)
    local wps = task.wps
    if wps == nil or task.idx == nil then
        return nil
    end
    local best, bv = nil, nil
    for k = max(2, task.idx - FA.LINE_BACK), min(#wps, task.idx + FA.LINE_AHEAD) do
        local a, b = wps[k - 1], wps[k]
        if a ~= nil and b ~= nil and not a.reverse and not b.reverse then
            local dx, dz, l = F().norm(b.x - a.x, b.z - a.z)
            if l ~= nil and l > 1e-3 then
                local t = (x - a.x) * dx + (z - a.z) * dz
                local out = t < 0 and -t or (t > l and t - l or 0)
                if out <= FA.LINE_MAX then
                    local lx, lz = F().left(dx, dz)
                    local v = (x - a.x) * lx + (z - a.z) * lz
                    local d = out + abs(v)
                    if best == nil or d < best then
                        best, bv = d, v
                    end
                end
            end
        end
    end
    if bv == nil then
        return nil
    end
    return bv * side
end

-- écart demandé par le bras recalculé sur la ligne du plan
function FA.lineMeasure(task, pa)
    local leg = task.leg
    if pa == nil or pa.edgeX == nil or pa.reach == nil or pa.side == nil or leg == nil or leg.virtual or FieldWorkTaskPipe == nil then
        return
    end
    local d = sideToLine(task, pa.edgeX, pa.edgeZ, pa.side)
    if d == nil or d <= 0 then
        return
    end
    local need = pa.reach + (FieldWorkTaskPipe.AHEAD_CLEAR or 0) - d
    if abs(need - (pa.minDv or 0)) >= 0.2 then
        logEvery(task, "ligne", "%s : bras de vidange : bord de l'obstacle à %.1f m de la ligne du plan (%.1f m de l'axe de la machine) : écart de %.1f m au lieu de %.1f m",
            task:name(), d, pa.lxAxis or -1, max(need, 0), pa.minDv or 0)
    end
    pa.minDv = need
end
-- [FP-FIN Ecart-mesure-ligne]

function FA.onObstacle(task, o)
    -- [FP Ecart-angle-arracheuse] passes en avant du nettoyage de l'angle
    if task.fieldAvoid == nil and task.geo ~= nil and isAngleLeg(task) then
        if o ~= nil and o.what == "devant" and o.x ~= nil then
            return FA.angleObstacle(task, o)
        end
        return false
    end
    -- [FP Ecart-partout] refus par partie gardé à part : l'écart devant un obstacle vu par le capteur avant reste possible
    local off = o ~= nil and o.parts ~= nil and not (task.longFront ~= nil and task:longFront()) and "fieldAvoidPartsOff" or "fieldAvoidOff"
    if task.fieldAvoid ~= nil or task[off] == task.idx or not FA.eligible(task, o) then
        return false
    end
    local built, why = FA.build(task, o, nil, nil)
    if built == nil then
        task[off] = task.idx
        log("%s : obstacle %s en (%.1f, %.1f) sur la passe : pas d'écart (%s)", task:name(), tostring(o.src or o.what), o.x, o.z, tostring(why))
        return false
    end
    task.stats.obstacles = (task.stats.obstacles or 0) + 1
    task.fieldAvoid = built
    task:setState("manoeuvre")
    if o.parts ~= nil then -- [FP Ecart-par-partie]
        log("%s : ÉCART AU CHAMP (%s) : %s, en (%.1f, %.1f) : décalage de %.2f m %s, %s, retour sur la ligne %.1f m après lui au point %d",
            task:name(), o.touch and "contact" or "vu avant de toucher", partText(o.worst), o.worst.o.x, o.worst.o.z, built.dv,
            built.s > 0 and "à gauche" or "à droite", built.back > 0.5 and string.format("recul de %.0f m d'abord", built.back) or "sans recul",
            (o.tail or 0) + FA.PART_TAIL, built.j - 1)
        return true
    end
    log("%s : ÉCART AU CHAMP : obstacle %s en (%.1f, %.1f) au point %d : décalage de %.1f m %s, %s, retour sur la ligne au point %d (bord sondé jusqu'à %.1f m de haut%s)",
        task:name(), tostring(o.what), o.x, o.z, task.idx, built.dv, built.s > 0 and "à gauche" or "à droite",
        built.back > 0.5 and string.format("recul de %.0f m d'abord", built.back) or "sans recul", built.j - 1, built.high or 0,
        built.more ~= nil and ", autre obstacle plus loin : reste décalée jusqu'après lui" or "")
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes de FieldWorkTask (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil then
    FA.baseOnObstacle = FieldWorkTask.onObstacle
    function FieldWorkTask:onObstacle(o)
        -- [FP-DEBUT Ecart-par-partie] machine bloquée : obstacle à la place de l'objet touché, pas devant la coupe
        if o ~= nil and o.what == "bloqué" and self.fieldAvoid == nil and self.geo ~= nil then
            local okT, req, hit = pcall(FA.partsTouch, self)
            if not okT then
                log("%s : écart par partie : erreur %s", self:name(), tostring(req))
            elseif hit ~= nil then
                log("%s : bloquée : le capteur %s touche %s en (%.1f, %.1f) : obstacle placé là, pas devant la coupe", self:name(),
                    tostring(hit.part), tostring(hit.what or "un objet"), hit.x, hit.z)
                o = req or { x = hit.x, z = hit.z, r = 0.5, what = "bloqué" }
                self.fieldAvoidOff, self.fieldAvoidPartsOff = nil, nil
            end
        end
        -- [FP-FIN Ecart-par-partie]
        local ok, taken = pcall(FA.onObstacle, self, o)
        if ok and taken then
            return
        end
        if not ok then
            log("%s : écart au champ : erreur %s", tostring(self.name ~= nil and self:name() or "?"), tostring(taken))
            self.fieldAvoid = nil
        end
        FA.baseOnObstacle(self, o)
    end

    local baseUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt)
        if FA.partsOn(self) then
            pcall(FA.trail, self) -- [FP Ecart-par-partie]
        end
        if not self.aborted and self.fieldAvoid ~= nil and self.geo ~= nil and self.io ~= nil and FA.update(self, dt) then
            return
        end
        -- [FP-DEBUT Ecart-par-partie] une partie de la machine va toucher un objet : écart avant (2 lectures de suite)
        if not self.aborted and self.fieldAvoid == nil and self.geo ~= nil and self.io ~= nil and self.fieldAvoidOff ~= self.idx
            and self.fieldAvoidPartsOff ~= self.idx and FA.eligible(self, FA.FRONT_OBJ) then
            local now = self.io:now()
            if (self.stuck or 0) >= FA.PART_STUCK_MS and now - (self.faStuckAt or -1e9) >= FA.PART_STUCK_MS then
                self.faStuckAt = now
                local ok, req = pcall(FA.partsTouch, self)
                if ok and req ~= nil then
                    self.stuck = 0
                    self:onObstacle({ x = req.x, z = req.z, r = req.r, what = "bloqué" })
                    return
                end
            end
            if now - (self.faPartAt or -1e9) >= FA.PART_MS then
                self.faPartAt = now
                local ok, req = pcall(FA.partsLook, self)
                if not ok then
                    logEvery(self, "partErr", "%s : écart par partie : erreur %s", self:name(), tostring(req))
                    req = nil
                end
                local prev = self.faPartReq
                self.faPartReq = req
                if req ~= nil and prev ~= nil and abs(prev.minDv - req.minDv) <= FA.CONFIRM_DIFF then
                    self.faPartReq = nil
                    local ok2, taken = pcall(FA.onObstacle, self, req)
                    if not ok2 then
                        logEvery(self, "partErr", "%s : écart par partie : erreur %s", self:name(), tostring(taken))
                        self.fieldAvoid = nil
                    elseif taken then
                        return
                    end
                end
            end
        end
        -- [FP-FIN Ecart-par-partie]
        -- [FP Bras-vidange-ecart] obstacle vu devant le bras de vidange : écart demandé
        local pa = self.io ~= nil and self.io.pipeAhead or nil
        if pa ~= nil and self.geo ~= nil and FA.armSaw(self, pa) then -- [FP Ecart-par-partie] bras relevé
            self.io.pipeAhead, pa = nil, nil
        end
        if pa ~= nil then
            self.io.pipeAhead = nil
            pcall(FA.lineMeasure, self, pa) -- [FP Ecart-mesure-ligne]
            -- (19/12) marge FA.CLEAR au lieu de celle du capteur ; plus besoin d'écart : rien
            if pa.minDv ~= nil and FieldWorkTaskPipe ~= nil and FieldWorkTaskPipe.AHEAD_CLEAR ~= nil then
                pa.minDv = pa.minDv - (FieldWorkTaskPipe.AHEAD_CLEAR - FA.CLEAR)
            end
            if pa.minDv ~= nil and pa.minDv <= 0 then
                pa = nil
            end
        end
        if pa ~= nil then
            -- [FP Ecart-mesure-continue] écart lancé sur 2 mesures proches, jamais sur une seule
            local confirmed = false
            local prev = self.fieldAvoidPa
            if prev ~= nil and pa.t - prev.t <= FA.CONFIRM_MS and abs((pa.minDv or 0) - (prev.minDv or 0)) <= FA.CONFIRM_DIFF then
                confirmed = true
                pa.minDv = max(pa.minDv or 0, prev.minDv or 0)
            end
            self.fieldAvoidPa = pa
            if confirmed and not self.aborted and self.fieldAvoid == nil and self.geo ~= nil and self.io:now() - (pa.t or 0) < 1000 then
                self.fieldAvoidPa = nil
                pcall(FA.remember, self, pa) -- [FP Ecart-angle-arracheuse]
                local angle = isAngleLeg(self)
                local ok, taken = pcall(FA.onObstacle, self, pa)
                if not ok then
                    log("%s : écart au champ (bras de vidange) : erreur %s", tostring(self.name ~= nil and self:name() or "?"), tostring(taken))
                    self.fieldAvoid = nil
                elseif taken then
                    return
                elseif not angle then
                    -- [FP Ecart-angle-arracheuse] refus écrit au journal
                    logEvery(self, "refus", "%s : écart demandé par le %s (%.1f m) refusé : %s", self:name(), tostring(pa.src), pa.minDv or 0,
                        FA.whyNot(self, pa))
                end
            end
        end
        baseUpdate(self, dt)
    end

    local baseInfo = FieldWorkTask.getInfoText
    function FieldWorkTask:getInfoText()
        if self.fieldAvoid ~= nil then
            return "Écart d'un obstacle"
        end
        return baseInfo(self)
    end
end

