-- [morceau] Start : départ, sortie d'impasse et entrée. Suite de WindrowBaleTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowBaleTask = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowBaleTask -- [morceau]
local log, normalize, dist2, angleBetween, signedAngle, rightOf = fpp.log, fpp.normalize, fpp.dist2, fpp.angleBetween, fpp.signedAngle, fpp.rightOf -- [morceau]
local endName = fpp.endName -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Ligne choisie : tout droit (déjà dans l'axe), chemin, ou approche directe
-- ------------------------------------------------------------------------------------------------------------
-- ensemble déjà dans l'axe : tracteur et presse dans le sens de la ligne, pick-up avant le bout et à peu près sur l'axe
function ADWindrowBaleTask:isOnLine(line, minAlong)
    local _, _, _, hx, hz = self:tractorPose()
    if angleBetween(hx, hz, line.dx, line.dz) > ADWindrowBaleTask.ON_LINE_ANGLE then
        return false
    end
    if not self.geo.rigid then
        local bx, bz = self:balerDir()
        if angleBetween(bx, bz, line.dx, line.dz) > ADWindrowBaleTask.ON_LINE_ANGLE then
            return false
        end
    end
    local px, _, pz = self:pickupPosition()
    local rx, rz = px - line.ex, pz - line.ez
    local along = rx * line.dx + rz * line.dz
    local sx, sz = rightOf(line.dx, line.dz)
    local lateral = math.abs(rx * sx + rz * sz)
    return along <= -(minAlong or ADWindrowBaleTask.ON_LINE_MIN) and lateral <= ADWindrowBaleTask.ON_LINE_DISTANCE + ADWindrowBaleTask.ON_LINE_SLOPE * -along
end

-- tout droit du tracteur au bout : pas de balle, sur le champ ; (17/11) côtés du tracteur sur le champ aussi, pas
-- d'objet fixe
function ADWindrowBaleTask:straightClear(line)
    local tx, _, tz = self:tractorPose()
    local bale = self:baleInCorridor(tx, tz, line.ex + line.dx * 3, line.ez + line.dz * 3, math.max(self.geo.halfWidth, self.geo.balerHalfWidth))
    if bale ~= nil then
        return false, string.format("balle posée devant (%.0f, %.0f)", bale.x, bale.z)
    end
    local len = dist2(tx, tz, line.ex, line.ez)
    local ux, uz = normalize(line.ex - tx, line.ez - tz)
    local sx, sz = rightOf(ux, uz)
    local w = self.geo.halfWidth
    local k = 0
    while k <= len do
        local qx, qz = tx + (line.ex - tx) * k / math.max(len, 0.1), tz + (line.ez - tz) * k / math.max(len, 0.1)
        if self.strict then
            -- (18/11) champ strict : herbe du bord jusqu'à EDGE_GRASS m (ligne droite d'approche)
            local why = self:edgeWhy("le tracteur", qx, qz, ux, uz, w, line.ex, line.ez)
            if why ~= nil then
                return false, why
            end
        else
            for _, side in ipairs({ 0, 1, -1 }) do
                local px, pz = qx + sx * w * side, qz + sz * w * side
                if not self:pointAllowed(px, pz, line.margin) then
                    return false, string.format("hors du champ ou dans la culture en (%.0f, %.0f)", px, pz)
                end
            end
        end
        k = k + 2
    end
    local name = self:obstacleOn(tx, tz, line.ex, line.ez, w + ADWindrowBaleTask.OBSTACLE_MARGIN)
    if name ~= nil then
        return false, string.format("objet fixe « %s » sur la ligne droite", name)
    end
    return true
end

function ADWindrowBaleTask:startLine(line, dist)
    local row = line.row
    self.line = line
    self.current = row
    self.path = nil
    self.replanned = false
    local _, _, _, hx, hz = self:tractorPose()
    local turn = signedAngle(hx, hz, line.dx, line.dz)
    local total, done = self:counts()
    log("%s : andain %s choisi (%.0f m, bout %s à %.0f m de l'attelage, sens %+.0f°%s), %d/%d fait(s)", self:name(), tostring(row.id), row.length,
        endName(line.e), dist or 0, turn, line.short and string.format(", ligne d'approche raccourcie à %.0f m", line.back) or "", done + self.doneBefore, total + self.doneBefore)
    if line.why ~= nil then
        log("%s : andain %s : %s", self:name(), tostring(row.id), line.why)
    end
    -- (17/11) suite tout droit devant : déjà dans l'axe même tout près du bout (presse droite), sinon approche directe ;
    -- (19/11) seulement si la trajectoire prévue depuis le pick-up a été contrôlée au choix
    if self:directChecked(line) and self:isOnLine(line, line.ahead and ADWindrowBaleTask.AHEAD_MIN or nil) then
        local ok, why = self:straightClear(line)
        if ok then
            log("%s : déjà dans l'axe de l'andain %s : tout droit", self:name(), tostring(row.id))
            self:startFollow(line, "dans l'axe")
            return
        end
        log("%s : dans l'axe de l'andain %s mais %s : chemin", self:name(), tostring(row.id), tostring(why))
    elseif line.ahead and self:canGoDirect(line) then
        log("%s : andain %s tout droit devant : approche directe", self:name(), tostring(row.id))
        self:startFollow(line, "approche directe")
        return
    end
    self.uTurn = math.abs(turn) >= ADWindrowBaleTask.UTURN_ANGLE
    self:startPlanning()
end

-- chercheur de chemin vers le début de la ligne d'approche, balles posées en zones interdites
function ADWindrowBaleTask:startPlanning()
    local line = self.line
    local pf = self.vehicle.ad.pathFinderModule
    local _, ty = self:tractorPose()
    pf:reset()
    local zones = {}
    for _, c in ipairs(self:bales()) do
        zones[#zones + 1] = { x = c.x, z = c.z, radius = ADWindrowBaleTask.BALE_ZONE }
    end
    pf.blockedZones = zones
    self.zonesSet = true
    pf:startPathPlanningTo({ x = line.ax, y = ty, z = line.az }, { x = line.dx, z = line.dz })
    self:setState("planning")
end

function ADWindrowBaleTask:clearZones()
    if self.zonesSet then
        local pf = self.vehicle.ad.pathFinderModule
        if pf ~= nil then
            pf.blockedZones = nil
        end
        self.zonesSet = false
    end
end

function ADWindrowBaleTask:updatePlanning(dt)
    local pf = self.vehicle.ad.pathFinderModule
    if not pf:hasFinished() then
        pf:update(dt)
        self:holdVehicle(dt)
        return
    end
    self:holdVehicle(dt)
    self:clearZones()
    local line = self.line
    local path = pf:getPath()
    local problem, kind = nil, nil
    if path == nil or #path < 2 then
        problem = "pas de chemin du chercheur"
    else
        -- (17/11) en Strict, chemin du chercheur revérifié avec le contrôle fin de l'ensemble (sa carte en cases de
        -- plusieurs mètres laissait passer le gravier du bord : champ 52, demi-tour hors du champ)
        problem, kind = self:sweepProblem(path, self:isStrict())
    end
    if problem == nil then
        if not self:tripRefused(path, "chercheur de chemin") then
            self:startDrive(path, "chercheur de chemin")
        end
        return
    end
    -- courbe de Dubins au rayon de l'ensemble, vérifiée (champ, culture, balles)
    local dub, why = self:dubinsPath(line)
    if dub ~= nil then
        log("%s : %s : courbe de Dubins à la place (%s)", self:name(), problem, why)
        if not self:tripRefused(dub, "courbe de Dubins") then
            self:startDrive(dub, "courbe de Dubins")
        end
        return
    end
    -- approche directe : andain devant, assez de place
    if self:canGoDirect(line) then
        log("%s : %s, pas de courbe (%s) : approche directe de l'andain %s", self:name(), problem, tostring(why), tostring(line.row.id))
        self:startFollow(line, "approche directe")
        return
    end
    -- (19/11) chemin refusé pour un objet fixe : un essai de ce bout, reporté, le bout suivant pris (pas de nouveau
    -- calcul pour lui)
    if kind == "objet" then
        log("%s : andain %s, bout %s : chemin du chercheur refusé (%s), pas de courbe (%s) : un essai de ce bout, bout suivant", self:name(),
            tostring(line.row.id), endName(line.e), problem, tostring(why))
        self:failEnd(line.row, line.e, string.format("%s ; courbe : %s", problem, tostring(why)))
        self:deferEnd(line.row, line.e)
    -- ligne d'approche plus courte d'abord (moins de place prise au bout de l'andain), puis un essai de moins
    elseif line.back > ADWindrowBaleTask.BACK_MIN + 0.01 then
        line.row.backCap = line.row.backCap or {}
        line.row.backCap[line.e] = math.max(ADWindrowBaleTask.BACK_MIN, line.back - ADWindrowBaleTask.BACK_CUT)
        log("%s : andain %s, bout %s : %s ; courbe : %s : ligne d'approche raccourcie à %.0f m", self:name(), tostring(line.row.id), endName(line.e),
            problem, tostring(why), line.row.backCap[line.e])
    else
        self:failEnd(line.row, line.e, string.format("%s ; courbe : %s", problem, tostring(why)))
    end
    self:setState("choose")
end

-- (18/11) ni chemin du chercheur, ni courbe, ni approche directe, plus rien de faisable faute de trajet : la presse recule
-- tout droit sur sa trace (BACKOUT_DISTANCES m, le plus long qui est libre derrière elle : balles, objets fixes, champ en
-- Strict), puis nouveau choix. Champ 52 : arrêtée le nez au bord dans un coin, arbre contre le tracteur, aucun trajet
-- accepté, elle recommençait sans fin. Presse pas dans l'axe du tracteur : pas de recul (elle partirait de côté).
function ADWindrowBaleTask:retryAfterBackout()
    local rows, why = {}, nil
    for _, row in ipairs(self.rows) do
        if row.state ~= "done" and not row.smallSkip then
            for e = 1, 2 do
                local w = row.why ~= nil and row.why[e] or nil
                if w ~= nil and (string.find(w, "chercheur", 1, true) or string.find(w, "courbe", 1, true)) then
                    rows[#rows + 1] = row
                    why = why or w
                    break
                end
            end
        end
    end
    if #rows == 0 or not self:tryBackout(string.format("%d andain(s) sans trajet", #rows), why) then
        return false
    end
    for _, row in ipairs(rows) do
        row.state, row.why, row.tries, row.later = "todo", {}, { 0, 0 }, nil
    end
    return true
end

-- (19/11) champ 5 : andain fini hors du sol du champ (sur le chemin, nez dehors) : toutes les courbes et le chercheur
-- refusés depuis là, la presse restait sur place. Avant de calculer, une fois par andain fini : ensemble pas sur le
-- champ = recul tout droit sur sa trace jusqu'à ce que tracteur et presse soient de nouveau sur le sol du champ
-- (+ 2 m, FIELD_BACK_MAX m au plus), puis le calcul.
function ADWindrowBaleTask:backIntoField()
    if not self.strict or next(self.fieldSet) == nil or self.geo == nil then
        return false
    end
    local key = self.doneCount or 0
    if self.fieldBackFor == key then
        return false
    end
    self.fieldBackFor = key
    local tx, _, tz, hx, hz = self:tractorPose()
    if self:trainOnField(tx, tz, hx, hz) then
        return false
    end
    local need = nil
    for d = 1, ADWindrowBaleTask.FIELD_BACK_MAX do
        if self:trainOnField(tx - hx * d, tz - hz * d, hx, hz) then
            need = d
            break
        end
    end
    if need == nil then
        log("%s : hors du champ en (%.0f, %.0f) : pas de sol du champ à moins de %.0f m derrière, calcul depuis là", self:name(), tx, tz,
            ADWindrowBaleTask.FIELD_BACK_MAX)
        return false
    end
    local dist = math.min(need + 2, ADWindrowBaleTask.FIELD_BACK_MAX)
    local saved = self.backoutCount
    self.backoutCount = 0
    local ok = self:tryBackout("hors du champ après l'andain", string.format("sol du champ à %.0f m derrière", need), { dist, need })
    if ok then
        self.backoutCount = saved -- ce recul ne compte pas dans les reculs « sans trajet »
    else
        self.backoutCount = saved
    end
    return ok
end

function ADWindrowBaleTask:tryBackout(problem, why, distances)
    local geo = self.geo
    if geo == nil then
        return false
    end
    local tx, _, tz, hx, hz = self:tractorPose()
    if (self.backoutCount or 0) >= ADWindrowBaleTask.BACKOUT_MAX then
        if not self.backoutMaxLogged then
            self.backoutMaxLogged = true
            log("%s : coincée en (%.0f, %.0f), déjà %d recul(s) sans trajet : plus de recul", self:name(), tx, tz, self.backoutCount)
        end
        return false
    end
    local ux, uz = hx, hz
    local hitchX, hitchZ = tx - hx * (geo.hitchBack or 0), tz - hz * (geo.hitchBack or 0)
    local rearX, rearZ
    if geo.rigid then
        rearX, rearZ = tx - hx * (geo.behind or 0), tz - hz * (geo.behind or 0)
    else
        ux, uz = self:balerDir()
        rearX, rearZ = hitchX - ux * (geo.length or 0), hitchZ - uz * (geo.length or 0)
    end
    local angle = angleBetween(hx, hz, ux, uz)
    local reason = nil
    if angle > ADWindrowBaleTask.BACKOUT_MAX_ANGLE then
        reason = string.format("presse pas dans l'axe du tracteur (%.0f°)", angle)
    else
        local w = math.max(geo.halfWidth, geo.balerHalfWidth)
        local sx, sz = rightOf(ux, uz)
        for _, dist in ipairs(distances or ADWindrowBaleTask.BACKOUT_DISTANCES) do
            local ex, ez = rearX - ux * dist, rearZ - uz * dist
            local bale = self:baleInCorridor(rearX, rearZ, ex, ez, w)
            local name = bale == nil and self:obstacleOn(rearX, rearZ, ex, ez, w + ADWindrowBaleTask.OBSTACLE_MARGIN) or nil
            local fieldOk = true
            if bale == nil and name == nil and self.strict then
                for _, k in ipairs({ 0.5, 1 }) do
                    local px, pz = rearX - ux * dist * k, rearZ - uz * dist * k
                    for _, side in ipairs({ 0, 1, -1 }) do
                        if fieldOk and not self:pointAllowed(px + sx * w * side, pz + sz * w * side, false) then
                            fieldOk = false
                        end
                    end
                end
            end
            if bale == nil and name == nil and fieldOk then
                self.backoutCount = (self.backoutCount or 0) + 1
                local target = { x = tx - hx * (dist + 100), z = tz - hz * (dist + 100) }
                local okY, ty = FarmPilotCall(getTerrainHeightAtWorldPos, g_currentMission.terrainRootNode, target.x, 1, target.z)
                target.y = (okY and tonumber(ty)) or 0
                self.backout = { x = tx, z = tz, hx = hx, hz = hz, dist = dist, target = target, t = 0 }
                log("%s : coincée en (%.0f, %.0f) (%s : %s) : recul tout droit de %.0f m sur sa trace (presse à %.0f° du tracteur), recul %d/%d",
                    self:name(), tx, tz, tostring(problem), tostring(why), dist, angle, self.backoutCount, ADWindrowBaleTask.BACKOUT_MAX)
                self.vehicle.ad.specialDrivingModule:reset()
                self:setState("backout")
                return true
            end
            reason = bale ~= nil and string.format("balle derrière la presse en (%.0f, %.0f)", bale.x, bale.z)
                or name ~= nil and string.format("objet fixe « %s » derrière la presse", name)
                or "derrière la presse, hors du champ"
        end
    end
    log("%s : coincée en (%.0f, %.0f) : pas de recul possible (%s)", self:name(), tx, tz, tostring(reason))
    return false
end

-- (18/11) recul tout droit en cours : jusqu'à la distance voulue, l'arrière bloqué ou BACKOUT_TIMEOUT ms, puis choix
function ADWindrowBaleTask:updateBackout(dt)
    local b = self.backout
    if b == nil then
        self:setState("choose")
        return
    end
    local tx, _, tz = self:tractorPose()
    local back = (b.x - tx) * b.hx + (b.z - tz) * b.hz
    b.t = b.t + dt
    local cdm = self.vehicle.ad.collisionDetectionModule
    local rearBlocked = cdm ~= nil and cdm.checkReverseCollision ~= nil and cdm:checkReverseCollision() == true
    -- presse traînée qui se met en portefeuille : arrêt tout de suite
    local bent = 0
    if self.geo ~= nil and not self.geo.rigid then
        local _, _, _, hx, hz = self:tractorPose()
        local ux, uz = self:balerDir()
        bent = angleBetween(hx, hz, ux, uz)
    end
    local folding = bent > ADWindrowBaleTask.BACKOUT_MAX_ANGLE + 8
    if back >= b.dist - 0.3 or rearBlocked or folding or b.t > ADWindrowBaleTask.BACKOUT_TIMEOUT then
        log("%s : recul fini : %.1f m sur %.0f (arrière bloqué %s, presse à %.0f°, temps dépassé %s), nouveau choix", self:name(), back, b.dist,
            tostring(rearBlocked), bent, tostring(b.t > ADWindrowBaleTask.BACKOUT_TIMEOUT))
        self.backout = nil
        self:holdVehicle(dt)
        self:setState("choose")
        return
    end
    local sdm = self.vehicle.ad.specialDrivingModule
    sdm:releaseVehicle()
    -- recul guidé (presse tenue dans l'axe) ; sans nœud de recul utilisable : volant droit
    local ok = FarmPilotCall(sdm.reverseToTargetLocation, sdm, dt, b.target, ADWindrowBaleTask.BACKOUT_SPEED)
    if not ok then
        sdm:driveReverse(dt, ADWindrowBaleTask.BACKOUT_SPEED, 0.5, false)
    end
end

-- (18/11) ensemble droit, tracteur en (x, z) sens (hx, hz) : tracteur (milieu et côtés) et essieu de la presse (milieu
-- et côtés) sur le sol du champ, sans culture
function ADWindrowBaleTask:trainOnField(x, z, hx, hz)
    local geo = self.geo
    local sx, sz = rightOf(hx, hz)
    for _, k in ipairs({ 0, 1, -1 }) do
        if not self:pointAllowed(x + sx * geo.halfWidth * k, z + sz * geo.halfWidth * k, false) then
            return false
        end
    end
    if not geo.rigid then
        local back = (geo.hitchBack or 0) + (geo.tow or 0)
        local ax, az = x - hx * back, z - hz * back
        for _, k in ipairs({ 0, 1, -1 }) do
            if not self:pointAllowed(ax + sx * geo.balerHalfWidth * k, az + sz * geo.balerHalfWidth * k, false) then
                return false
            end
        end
    end
    return true
end

-- (18/11) champ 7 : ensemble arrivé sur le chemin à côté du champ (hors du sol du champ, champ strict) : toutes les
-- courbes refusées dès le premier mètre (le chemin est dans la parcelle, pas sur le sol du champ) et le chercheur de
-- chemin sans trajet, la presse restait là. Au premier choix, s'il n'est pas sur le champ : il entre d'abord tout droit
-- (ENTER_MAX m au plus) jusqu'à ce que tracteur et presse soient sur le sol du champ, puis il calcule son trajet. Tout
-- droit refusé : autre champ, culture, balle, objet fixe, ou ressortir du champ une fois entré ; alors comme avant.
function ADWindrowBaleTask:tryEnterStraight()
    if self.enterChecked then
        return false
    end
    self.enterChecked = true
    local geo = self.geo
    if geo == nil or not self.strict or next(self.fieldSet) == nil then
        return false
    end
    local tx, _, tz, hx, hz = self:tractorPose()
    if self:trainOnField(tx, tz, hx, hz) then
        return false
    end
    local sx, sz = rightOf(hx, hz)
    local w = geo.halfWidth
    local front = geo.front or 0
    local entered, dist, reason = false, nil, nil
    for d = 1, ADWindrowBaleTask.ENTER_MAX do
        local px, pz = tx + hx * d, tz + hz * d
        for _, k in ipairs({ 0, 1, -1 }) do
            local qx, qz = px + sx * w * k, pz + sz * w * k
            local n, anyField = self:fieldNumberAt(qx, qz)
            local mine = n ~= nil and self.fieldSet[tonumber(n) or n] == true
            if reason == nil and anyField and not mine then
                reason = string.format("autre champ en (%.0f, %.0f)", qx, qz)
            elseif reason == nil and mine and self:hasCrop(qx, qz) then
                reason = string.format("culture en (%.0f, %.0f)", qx, qz)
            end
        end
        if reason ~= nil then
            break
        end
        local inNow = self:pointAllowed(px, pz, false)
        if entered and not inNow then
            reason = string.format("ressortirait du champ en (%.0f, %.0f)", px, pz)
            break
        end
        entered = entered or inNow
        if dist == nil and self:trainOnField(px, pz, hx, hz) then
            dist = d
        end
        if dist ~= nil and d >= dist + ADWindrowBaleTask.ENTER_EXTRA then
            break
        end
    end
    if reason == nil and dist == nil then
        reason = string.format("pas sur le champ à %.0f m", ADWindrowBaleTask.ENTER_MAX)
    end
    if reason == nil then
        dist = dist + ADWindrowBaleTask.ENTER_EXTRA
        local fx, fz = tx + hx * front, tz + hz * front
        local ex, ez = tx + hx * (dist + front), tz + hz * (dist + front)
        local bale = self:baleInCorridor(fx, fz, ex, ez, w)
        local name = bale == nil and self:obstacleOn(fx, fz, ex, ez, w + ADWindrowBaleTask.OBSTACLE_MARGIN) or nil
        if bale ~= nil then
            reason = string.format("balle devant en (%.0f, %.0f)", bale.x, bale.z)
        elseif name ~= nil then
            reason = string.format("objet fixe « %s » devant", name)
        end
    end
    if reason ~= nil then
        log("%s : arrivé hors du sol du champ en (%.0f, %.0f), pas d'entrée tout droit (%s) : trajet calculé d'ici", self:name(), tx, tz, reason)
        return false
    end
    local _, ty = self:tractorPose()
    local pts = {}
    for d = 1, dist do
        pts[#pts + 1] = { x = tx + hx * d, y = ty, z = tz + hz * d, isPathFinderPoint = true }
    end
    self.enter = { x = tx, z = tz, hx = hx, hz = hz, dist = dist, t = 0 }
    log("%s : arrivé hors du sol du champ en (%.0f, %.0f) : il entre d'abord tout droit sur le champ (%.0f m), puis il calcule son trajet", self:name(), tx, tz, dist)
    self.vehicle.ad.drivePathModule:setWayPoints(pts)
    self:setState("enter")
    return true
end

-- (18/11) entrée tout droit en cours : jusqu'au bout, ENTER_TIMEOUT ms au plus, puis choix
function ADWindrowBaleTask:updateEnter(dt)
    local e = self.enter
    if e == nil then
        self:setState("choose")
        return
    end
    e.t = e.t + dt
    local tx, _, tz = self:tractorPose()
    local done = (tx - e.x) * e.hx + (tz - e.z) * e.hz
    local dpm = self.vehicle.ad.drivePathModule
    if dpm:isTargetReached() or done >= e.dist - 0.3 or e.t > ADWindrowBaleTask.ENTER_TIMEOUT then
        log("%s : entrée tout droit finie : %.1f m sur %.0f (temps dépassé %s), calcul du trajet", self:name(), done, e.dist, tostring(e.t > ADWindrowBaleTask.ENTER_TIMEOUT))
        self.enter = nil
        self:holdVehicle(dt)
        self:setState("choose")
        return
    end
    dpm:update(dt)
end
