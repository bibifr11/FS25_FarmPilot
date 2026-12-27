-- [morceau] Go : trajet vers l'andain. Suite de WindrowBaleTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowBaleTask = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowBaleTask -- [morceau]
local log, dist2, angleBetween, rightOf, endName = fpp.log, fpp.dist2, fpp.angleBetween, fpp.rightOf, fpp.endName -- [morceau]

-- courbe la plus courte (6 formes de Dubins) du tracteur au début de la ligne, sur le champ, hors culture, loin des
-- balles ; nil et la raison sinon
function ADWindrowBaleTask:dubinsPath(line)
    if ADDubins == nil or ADDubins.dubins_path == nil then
        return nil, "pas de module Dubins"
    end
    local tx, _, tz, hx, hz = self:tractorPose()
    local rho = self.geo.rho
    local q0 = { tx, -tz, math.atan2(-hz, hx) }
    local q1 = { line.ax, -line.az, math.atan2(-line.dz, line.dx) }
    local found = {}
    for word = 1, 6 do
        local d = ADDubins:new()
        d.outPath = {}
        local path = { qi = {}, param = {} }
        local ok, res = FarmPilotCall(d.dubins_path, d, path, q0, q1, rho, word)
        if ok and res == ADDubins.EDUBOK and path.param[3] ~= nil then
            found[#found + 1] = { d = d, path = path, len = (path.param[1] + path.param[2] + path.param[3]) * rho }
        end
    end
    table.sort(found, function(a, b) return a.len < b.len end)
    local lastWhy = "aucune forme possible"
    local refused = {}
    for _, f in ipairs(found) do
        local okS = FarmPilotCall(f.d.dubins_path_sample_many, f.d, f.path, ADWindrowBaleTask.DUBINS_STEP, ADDubins.createWayPoints)
        if okS and #f.d.outPath >= 2 then
            local pts = {}
            for _, p in ipairs(f.d.outPath) do
                pts[#pts + 1] = { x = p.x, y = p.y, z = p.z, isPathFinderPoint = true }
            end
            local _, ty = self:tractorPose()
            pts[#pts + 1] = { x = line.ax, y = ty, z = line.az, isPathFinderPoint = true }
            local problem = self:sweepProblem(pts, true)
            if problem == nil then
                return pts, string.format("%.0f m", f.len)
            end
            -- (17/11) chaque forme refusée au journal : longueur, raison et point
            log("%s : courbe de Dubins de %.0f m vers l'andain %s refusée : %s", self:name(), f.len, tostring(line.row.id), problem)
            refused[#refused + 1] = problem
            lastWhy = problem
        end
    end
    if #refused > 0 then
        lastWhy = string.format("%d forme(s) refusée(s), la plus courte : %s", #refused, refused[1])
    end
    return nil, lastWhy
end

-- approche directe (sans chemin) : l'andain est devant, pas trop de côté, assez de place pour se mettre droit
function ADWindrowBaleTask:canGoDirect(line)
    return self:directShape(line) and self:directChecked(line) and (self:straightClear(line))
end

-- (19/11) trajectoire prévue contrôlée au choix (makeLine) depuis là où est le pick-up, sans point qui ne va pas
-- devant lui : tout droit ou approche directe permis
function ADWindrowBaleTask:directChecked(line)
    local px, _, pz = self:pickupPosition()
    local alongP = (px - line.ex) * line.dx + (pz - line.ez) * line.dz
    return alongP >= (line.checkFrom or -math.huge) - ADWindrowBaleTask.LINE_CHECK_STEP and (line.clearFrom == nil or alongP > line.clearFrom)
end

-- approche directe : la forme seulement (sens, place devant, écart à l'axe)
function ADWindrowBaleTask:directShape(line)
    local tx, _, tz, hx, hz = self:tractorPose()
    if angleBetween(hx, hz, line.dx, line.dz) > ADWindrowBaleTask.DIRECT_ANGLE then
        return false
    end
    local px, _, pz = self:pickupPosition()
    local along = (px - line.ex) * line.dx + (pz - line.ez) * line.dz
    local sx, sz = rightOf(line.dx, line.dz)
    local lateral = math.abs((tx - line.p0x) * sx + (tz - line.p0z) * sz)
    return along <= -ADWindrowBaleTask.DIRECT_ROOM and lateral <= ADWindrowBaleTask.DIRECT_LATERAL
end

local function pathLength(path)
    local len = 0
    for i = 2, #path do
        len = len + dist2(path[i].x, path[i].z, path[i - 1].x, path[i - 1].z)
    end
    return len
end

-- (19/11) chemin trouvé vers le début de la ligne : petit andain qui demande plus de SMALL_MAX_TRIP m de trajet
-- (approche comprise) : bout laissé ; chemin de plus de PATH_FACTOR x la distance du bout : bout reporté à la fin, le
-- suivant pris (sauf déjà reporté, ou pas d'autre bout) ; true = refusé, retour au choix
function ADWindrowBaleTask:tripRefused(path, how)
    local line, c = self.line, self.choice or {}
    local row = line.row
    local len = pathLength(path)
    local trip = len + line.back + self.geo.behind
    if row.length < ADWindrowBaleTask.SMALL_ROW and trip > ADWindrowBaleTask.SMALL_MAX_TRIP then
        log("%s : petit andain %s (%.0f m), bout %s : %s de %.0f m, trajet %.0f m approche comprise, plus de %.0f m : bout laissé", self:name(),
            tostring(row.id), row.length, endName(line.e), how, len, trip, ADWindrowBaleTask.SMALL_MAX_TRIP)
        row.smallSkip = true
        self:dropEnd(row, line.e, string.format("petit andain, trajet de %.0f m, plus de %.0f m", trip, ADWindrowBaleTask.SMALL_MAX_TRIP))
        self:setState("choose")
        return true
    end
    if c.ref ~= nil and len > ADWindrowBaleTask.PATH_FACTOR * c.ref then
        if c.later or (c.others or 0) == 0 then
            log("%s : andain %s, bout %s : %s de %.0f m, plus de %d fois la distance du bout (%.0f m) : pris quand même (%s)", self:name(), tostring(row.id),
                endName(line.e), how, len, ADWindrowBaleTask.PATH_FACTOR, c.ref, c.later and "déjà reporté" or "pas d'autre bout")
        else
            log("%s : andain %s, bout %s : %s de %.0f m, plus de %d fois la distance du bout (%.0f m) : bout reporté à la fin, le suivant pris", self:name(),
                tostring(row.id), endName(line.e), how, len, ADWindrowBaleTask.PATH_FACTOR, c.ref)
            self:deferEnd(row, line.e)
            self:setState("choose")
            return true
        end
    end
    return false
end

function ADWindrowBaleTask:startDrive(path, how)
    local line = self.line
    self.backoutCount = 0
    local len = pathLength(path)
    local est = self.choice ~= nil and self.choice.est ~= nil and string.format(", trajet %.0f m pour %.0f estimés", len + line.back + self.geo.behind, self.choice.est) or ""
    if self.uTurn then
        log("%s : demi-tour vers l'andain %s (%s, %.0f m, rayon %.1f m, ligne droite de %.0f m avant le bout%s)", self:name(), tostring(line.row.id), how, len, self.geo.rho,
            line.back + self.geo.behind, est)
    else
        log("%s : chemin vers l'andain %s (%s, %.0f m, ligne droite de %.0f m avant le bout%s)", self:name(), tostring(line.row.id), how, len, line.back + self.geo.behind, est)
    end
    self.path = path
    self.pathCheck = 0
    self.vehicle.ad.drivePathModule:setWayPoints(path)
    self:setState("drive")
end

function ADWindrowBaleTask:updateDrive(dt)
    local dpm = self.vehicle.ad.drivePathModule
    if dpm:isTargetReached() then
        self:startFollow(self.line, "fin du chemin")
        return
    end
    if self.timer >= ADWindrowBaleTask.DRIVE_TIMEOUT then
        self:holdVehicle(dt)
        self:failEnd(self.line.row, self.line.e, "chemin trop long")
        self:setState("choose")
        return
    end
    -- balle posée depuis le calcul sur ce qui reste du chemin : nouveau calcul (une fois) ; (19/11) objet fixe (ou
    -- deuxième refus) : un essai de ce bout, reporté, le bout suivant pris (pas de nouveau calcul en boucle)
    self.pathCheck = self.pathCheck + dt
    if self.pathCheck >= ADWindrowBaleTask.PATH_CHECK_INTERVAL then
        self.pathCheck = 0
        local rest = {}
        local _, idx = dpm:getWayPoints()
        local tx, _, tz = self:tractorPose()
        rest[1] = { x = tx, z = tz }
        for i = math.max(1, idx or 1), #(self.path or {}) do
            rest[#rest + 1] = self.path[i]
        end
        if #rest >= 2 then
            local okP, problem, kind = FarmPilotCall(self.sweepProblem, self, rest, false)
            if okP and problem ~= nil then
                self:holdVehicle(dt)
                local line = self.line
                if kind == "objet" or self.replanned then
                    log("%s : chemin vers l'andain %s : %s : un essai de ce bout, bout suivant (pas de nouveau calcul)", self:name(), tostring(line.row.id), problem)
                    self:failEnd(line.row, line.e, problem)
                    self:deferEnd(line.row, line.e)
                    self:setState("choose")
                    return
                end
                self.replanned = true
                log("%s : chemin vers l'andain %s : %s : nouveau calcul", self:name(), tostring(line.row.id), problem)
                self:startPlanning()
                return
            end
        end
    end
    dpm:update(dt)
end
