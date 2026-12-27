-- [morceau] Sweep : passage de l'ensemble sans rien toucher. Suite de WindrowBaleTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowBaleTask = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowBaleTask -- [morceau]
local log, normalize, dist2, rightOf, segDist, endName = fpp.log, fpp.normalize, fpp.dist2, fpp.rightOf, fpp.segDist, fpp.endName -- [morceau]

-- le chemin (points {x, z}) fait par l'ensemble : tracteur sur le chemin, presse traînée simulée derrière (timon
-- estimé) ; nil si rien ne touche, sinon la raison. withField : chaque point (et les côtés) sur le champ, sans culture
-- (17/11) withField : tracteur et presse avec leurs demi-largeurs ; « parti d'en dehors » seulement si l'ensemble
-- démarre vraiment hors du champ (une fois entré, il n'en ressort plus) ; objets fixes tous les OBSTACLE_STEP m
-- (18/11 : avec ou sans withField) ; (19/11) deuxième valeur : nature du problème (« balle », « champ », « objet »)
function ADWindrowBaleTask:sweepProblem(path, withField)
    local geo = self.geo
    if path == nil or #path < 2 then
        return "chemin vide"
    end
    local bales = self:bales()
    local tx, _, tz, hx, hz = self:tractorPose()
    local hitchX, hitchZ = tx - hx * geo.hitchBack, tz - hz * geo.hitchBack
    local ax, az = hitchX, hitchZ
    local tow = geo.tow * ADWindrowBaleTask.SWEEP_TOW_MARGIN
    if not geo.rigid then
        local ux, uz = self:balerDir()
        ax, az = hitchX - ux * tow, hitchZ - uz * tow
    end
    -- balles déjà au contact de l'ensemble au départ (balle qu'il vient de poser derrière) : pas comptées ; (18/11)
    -- aussi celle posée juste derrière la presse, sur sa goulotte (ownBales)
    local tHalf = geo.halfWidth + ADWindrowBaleTask.BALE_RADIUS + ADWindrowBaleTask.SWEEP_MARGIN
    local bHalf = geo.balerHalfWidth + ADWindrowBaleTask.BALE_RADIUS + ADWindrowBaleTask.SWEEP_MARGIN
    local ignore = self:ownBales(bales)
    local ownSweep = (geo.behind or 0) + (geo.length or 0) + ADWindrowBaleTask.OWN_BALE_BEHIND + 2
    -- points tous les mètres
    local pts = {}
    for i = 1, #path do
        local p = path[i]
        if i > 1 then
            local q = path[i - 1]
            local len = dist2(p.x, p.z, q.x, q.z)
            local steps = math.floor(len)
            for k = 1, steps - 1 do
                pts[#pts + 1] = { x = q.x + (p.x - q.x) * k / len, z = q.z + (p.z - q.z) * k / len }
            end
        end
        pts[#pts + 1] = { x = p.x, z = p.z }
    end
    local lastX, lastZ = tx, tz
    local tIn, bIn = false, false
    local tSideOut, bSideOut = false, false
    if withField then
        -- (17/11) ensemble déjà sur le champ au départ : l'exception « parti d'en dehors » ne joue pas (une courbe qui
        -- part du bord du champ vers l'herbe était acceptée : champ 52, coincé dans les arbres)
        tIn = self:pointAllowed(tx, tz, false)
        bIn = geo.rigid or self:pointAllowed(ax, az, false)
        -- milieu sur le champ mais un côté déjà dehors (arrêté au bord) : ce côté toléré au début, tant qu'il n'est pas
        -- rentré (EDGE_START m au plus), le milieu jamais dehors
        local sx, sz = rightOf(hx, hz)
        local w = geo.halfWidth
        tSideOut = tIn and not (self:pointAllowed(tx + sx * w, tz + sz * w, false) and self:pointAllowed(tx - sx * w, tz - sz * w, false))
        if not geo.rigid and bIn then
            local bux, buz = normalize(hitchX - ax, hitchZ - az)
            local bsx, bsz = rightOf(bux, buz)
            local bw = geo.balerHalfWidth
            bSideOut = not (self:pointAllowed(ax + bsx * bw, az + bsz * bw, false) and self:pointAllowed(ax - bsx * bw, az - bsz * bw, false))
        end
    end
    local travelled = 0
    local obstX, obstZ, obstAcc = tx, tz, 0
    -- (18/11) objets fixes déjà au contact de l'ensemble là où il est (branches au-dessus du tracteur, haie contre la
    -- presse) : pas comptés sur les START_TOUCH_IGNORE premiers mètres (champ 52, presse coincée dans un coin)
    local startIds = {}
    self:obstacleOn(tx - hx * (geo.hitchBack or 0), tz - hz * (geo.hitchBack or 0), tx + hx * geo.front, tz + hz * geo.front,
        geo.halfWidth + ADWindrowBaleTask.OBSTACLE_MARGIN, nil, startIds)
    if not geo.rigid then
        local ux, uz = self:balerDir()
        self:obstacleOn(hitchX, hitchZ, hitchX - ux * geo.length, hitchZ - uz * geo.length, geo.balerHalfWidth + ADWindrowBaleTask.OBSTACLE_MARGIN, nil, startIds)
    end
    for i, p in ipairs(pts) do
        local d = dist2(p.x, p.z, lastX, lastZ)
        if d >= 0.3 then
            travelled = travelled + d
            local dx, dz = normalize(p.x - lastX, p.z - lastZ)
            local fx, fz = p.x + dx * geo.front, p.z + dz * geo.front
            local hX, hZ = p.x - dx * geo.hitchBack, p.z - dz * geo.hitchBack
            local rearX, rearZ = hX, hZ
            if not geo.rigid then
                local ux, uz = normalize(hX - ax, hZ - az)
                ax, az = hX - ux * tow, hZ - uz * tow
                rearX, rearZ = hX - ux * geo.length, hZ - uz * geo.length
            end
            -- (18/11) balles de la presse (au contact, sur la goulotte) ignorées seulement au début : une courbe qui
            -- revient plus loin sur elles est refusée
            local ownOff = travelled > ownSweep
            for k, c in ipairs(bales) do
                if ownOff or not ignore[k] then
                    if segDist(c.x, c.z, fx, fz, hX, hZ) < tHalf then
                        return string.format("le tracteur passerait sur une balle (%.0f, %.0f)", c.x, c.z), "balle"
                    end
                    if not geo.rigid and segDist(c.x, c.z, hX, hZ, rearX, rearZ) < bHalf then
                        return string.format("la presse passerait sur une balle (%.0f, %.0f)", c.x, c.z), "balle"
                    end
                end
            end
            if withField then
                local sx, sz = rightOf(dx, dz)
                local w = geo.halfWidth
                local okT, whereX, whereZ, sideOnlyT = true, p.x, p.z, false
                for _, k in ipairs({ 0, 1, -1 }) do
                    if okT and not self:pointAllowed(p.x + sx * w * k, p.z + sz * w * k, false) then
                        okT, whereX, whereZ, sideOnlyT = false, p.x + sx * w * k, p.z + sz * w * k, k ~= 0
                    end
                end
                local okB, bWhereX, bWhereZ, sideOnlyB = true, ax, az, false
                if not geo.rigid then
                    -- presse : essieu et ses deux côtés (demi-largeur de la presse)
                    local bux, buz = normalize(hX - ax, hZ - az)
                    local bsx, bsz = rightOf(bux, buz)
                    local bw = geo.balerHalfWidth
                    for _, k in ipairs({ 0, 1, -1 }) do
                        if okB and not self:pointAllowed(ax + bsx * bw * k, az + bsz * bw * k, false) then
                            okB, bWhereX, bWhereZ, sideOnlyB = false, ax + bsx * bw * k, az + bsz * bw * k, k ~= 0
                        end
                    end
                end
                -- côté dehors depuis le départ : toléré tant qu'il n'est pas rentré, au plus EDGE_START m
                tSideOut = tSideOut and not okT and sideOnlyT and travelled <= ADWindrowBaleTask.EDGE_START
                bSideOut = bSideOut and not okB and sideOnlyB and travelled <= ADWindrowBaleTask.EDGE_START
                if tSideOut then
                    okT = true
                end
                if bSideOut then
                    okB = true
                end
                -- ensemble parti d'en dehors de tout champ (cour, chemin, presse encore sur le bord) : permis tant
                -- qu'il n'est pas entré sur le champ (15/11) ; (17/11) seulement s'il est parti d'en dehors
                tIn = tIn or okT
                bIn = bIn or okB
                if not okT and (tIn or not self:offFields(whereX, whereZ)) then
                    return string.format("le tracteur sortirait du champ ou irait dans la culture en (%.0f, %.0f)", whereX, whereZ), "champ"
                end
                if not okB and (bIn or not self:offFields(bWhereX, bWhereZ)) then
                    return string.format("la presse sortirait du champ ou irait dans la culture en (%.0f, %.0f)", bWhereX, bWhereZ), "champ"
                end
            end
            -- (17/11) objets fixes : tracteur (de son avant au dernier contrôle) et presse, tous les OBSTACLE_STEP m ;
            -- (18/11) aussi sur le chemin du chercheur de chemin (presse traînée comprise) : les arbres jamais
            obstAcc = obstAcc + d
            if obstAcc >= ADWindrowBaleTask.OBSTACLE_STEP or i == #pts then
                obstAcc = 0
                local skipIds = travelled <= ADWindrowBaleTask.START_TOUCH_IGNORE and startIds or nil
                local name = self:obstacleOn(obstX, obstZ, fx, fz, geo.halfWidth + ADWindrowBaleTask.OBSTACLE_MARGIN, skipIds)
                if name ~= nil then
                    return string.format("le tracteur toucherait un objet fixe « %s » en (%.0f, %.0f)", name, p.x, p.z), "objet"
                end
                obstX, obstZ = p.x, p.z
                if not geo.rigid then
                    local bname = self:obstacleOn(hX, hZ, rearX, rearZ, geo.balerHalfWidth + ADWindrowBaleTask.OBSTACLE_MARGIN, skipIds)
                    if bname ~= nil then
                        return string.format("la presse toucherait un objet fixe « %s » en (%.0f, %.0f)", bname, (hX + rearX) / 2, (hZ + rearZ) / 2), "objet"
                    end
                end
            end
            lastX, lastZ = p.x, p.z
        end
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Choix de l'andain et de la ligne d'approche
-- ------------------------------------------------------------------------------------------------------------
-- points d'un andain pris depuis le bout e (1 : premier point, 2 : dernier)
local function oriented(row, e)
    if e == 1 then
        return row.points
    end
    local out = {}
    for i = #row.points, 1, -1 do
        out[#out + 1] = row.points[i]
    end
    return out
end

-- sens de l'andain à son bout d'entrée : du bout vers le point à ENTRY_DIR_LENGTH m
local function entryDir(pts)
    local e = pts[1]
    local acc = 0
    local target = pts[#pts]
    for i = 2, #pts do
        acc = acc + dist2(pts[i].x, pts[i].z, pts[i - 1].x, pts[i - 1].z)
        if acc >= ADWindrowBaleTask.ENTRY_DIR_LENGTH then
            target = pts[i]
            break
        end
    end
    return normalize(target.x - e.x, target.z - e.z)
end

-- (18/11) contrôle devant le pick-up (abscisse sP) sur EDGE_LOOK m, tous les EDGE_STEP m, jusqu'au bout de l'andain
-- (pick-up END_MARGIN m après le dernier andain vu) : abscisse depuis le bout d'entrée du premier point qui ne va pas,
-- raison, point, distance hors du champ ; nil si tout va
function ADWindrowBaleTask:edgeAheadProblem(sP)
    local ref = self.ref
    local sEndAbs = ref.s[self.endIdx] or self.endS or ref.s[ref.n]
    local last = math.max(sEndAbs, ref.sE + (self.lastSeen or 0))
    for _, g in ipairs(self.gaps or {}) do
        if ref.sE + g.to > last and ref.sE + g.from <= last + ADWindrowBaleTask.END_GAP then
            last = ref.sE + g.to
        end
    end
    local sMax = math.min(sP + ADWindrowBaleTask.EDGE_LOOK, last + ADWindrowBaleTask.END_MARGIN)
    local s = sP + ADWindrowBaleTask.EDGE_STEP
    while s <= sMax + 1e-6 do
        local why, wx, wz, off = self:poseProblem(self:predictedPose(s))
        if why ~= nil then
            return s - ref.sE, why, wx, wz, off
        end
        self.edgeMax = math.max(self.edgeMax, off or 0)
        s = s + ADWindrowBaleTask.EDGE_STEP
    end
    return nil
end

-- (19/11) une pose prévue (predictedPose) : herbe du bord (champ strict) pour le tracteur et la presse, objets fixes
-- (toujours) ; raison, point, distance hors du champ si elle ne va pas ; sinon nil et la plus grande distance hors du
-- sol du champ (4e valeur)
function ADWindrowBaleTask:poseProblem(p)
    local geo = self.geo
    local tw = geo.halfWidth
    local bw = geo.balerHalfWidth
    local om = ADWindrowBaleTask.OBSTACLE_MARGIN
    local offMax = 0
    if self.strict then
        local why, wx, wz, off = self:edgeWhy("le tracteur", p.tx, p.tz, p.hx, p.hz, geo.rigid and math.max(tw, bw) or tw, p.px, p.pz)
        if why ~= nil then
            return why, wx, wz, off
        end
        offMax = math.max(offMax, off or 0)
        if not geo.rigid then
            why, wx, wz, off = self:edgeWhy("la presse", p.ax, p.az, p.bux, p.buz, bw, p.px, p.pz)
            if why ~= nil then
                return why, wx, wz, off
            end
            offMax = math.max(offMax, off or 0)
        end
    end
    -- objets fixes : tracteur de l'attelage à l'avant, presse de l'attelage à l'arrière
    local name = self:obstacleOn(p.tx - p.hx * geo.hitchBack, p.tz - p.hz * geo.hitchBack, p.tx + p.hx * geo.front, p.tz + p.hz * geo.front,
        (geo.rigid and math.max(tw, bw) or tw) + om)
    if name ~= nil then
        return string.format("le tracteur toucherait un objet fixe « %s » en (%.0f, %.0f)", name, p.tx, p.tz), p.tx, p.tz, nil
    end
    if not geo.rigid then
        local bname = self:obstacleOn(p.hX, p.hZ, p.hX - p.bux * geo.length, p.hZ - p.buz * geo.length, bw + om)
        if bname ~= nil then
            return string.format("la presse toucherait un objet fixe « %s » en (%.0f, %.0f)", bname, p.ax, p.az), p.ax, p.az, nil
        end
    end
    return nil, nil, nil, offMax
end

-- (18/11) arrêt avant le point qui ne va pas (abscisse qBad) : sur la ligne d'approche, ce bout est laissé ; sur
-- l'andain, le reste devient un morceau à part (essayé par son autre bout s'il va, sinon laissé)
function ADWindrowBaleTask:edgeStop(sig, qBad, why, wx, wz, off)
    local row = self.line.row
    local offText = ""
    if off ~= nil then
        offText = off < math.huge and string.format(", %.1f m hors du sol du champ", off)
            or string.format(", plus de %.1f m hors du sol du champ", ADWindrowBaleTask.EDGE_GRASS + ADWindrowBaleTask.EDGE_SEARCH)
    end
    if not self.entered then
        log("%s : andain %s : arrêt sur la ligne d'approche, %s%s, à %.0f m devant le pick-up : bout %s laissé", self:name(), tostring(row.id), tostring(why),
            offText, qBad - sig, endName(self.line.e))
        self:dropEnd(row, self.line.e, why)
        self:setState("choose")
        return
    end
    log("%s : andain %s : arrêt à %.0f m du bout d'entrée, %s%s (pick-up à %.0f m de là) : reste de l'andain à part",
        self:name(), tostring(row.id), sig, tostring(why), offText, qBad - sig)
    self:splitRow(sig, "reste avant le bord", why, row.why[3 - self.line.e])
    self:endRow("bord")
end
fpp.oriented, fpp.entryDir = oriented, entryDir -- [morceau]
