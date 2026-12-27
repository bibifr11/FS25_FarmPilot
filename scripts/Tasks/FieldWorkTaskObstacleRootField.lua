-- [morceau] RootField : culture, fourrière et bord pour l'arracheuse. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log = fpp.F, fpp.T, fpp.log -- [morceau]

-- [FP-DEBUT arracheuse-demi-tour-radar]
-- Demi-tour de l'arracheuse en bout de rang : ce que voit le radar (FieldWorkTaskRadar, 20 m autour : arbres, poteaux,
-- murets, engins) devient des zones d'obstacle du demi-tour, comme les obstacles déjà connus. Le choix (chaque essai
-- simulé, machine entière arracheur compris) et la conduite (machine regardée 0,5 m devant à chaque image, recalcul
-- sinon) les évitent. Cases voisines regroupées en cercles ; rafraîchies toutes les RT_MS ms pendant le demi-tour.
-- Case jamais vue = rien (le radar regarde tout autour en 2 s).
T.RT_ON = true
T.RT_MS = 250          -- ms entre deux lectures du radar pendant le demi-tour
T.RT_RANGE = 20        -- m autour du tracteur
T.RT_MERGE = 0.6       -- m : case à moins de ça d'un groupe = même groupe
T.RT_SPAN = 1.0        -- m : un groupe ne dépasse pas ça de côté (un muret = une file de petits cercles, pas un grand)
T.RT_MAX = 120         -- groupes au plus (les plus proches)
T.RT_LOW = 0.2         -- m : objet plus bas que ça au-dessus du sol ignoré
T.RT_CELL = 0.25       -- m : demi-case du radar ajoutée au rayon du groupe
T.RT_KINDS = { fixe = true, engin = true }

function T:radarTurnZones(Y, force, s)
    local io = self.io
    if not T.RT_ON or Y == nil or io == nil or io.radarAround == nil then
        return
    end
    local now = io.now ~= nil and io:now() or 0
    if not force and Y.rzAt ~= nil and now - Y.rzAt < T.RT_MS then
        return
    end
    Y.rzAt = now
    local px, pz = io:tractorPose()
    local okA, cells = pcall(io.radarAround, io, px, pz, T.RT_RANGE)
    if not okA or type(cells) ~= "table" then
        return
    end
    local top = io.radarHeight ~= nil and io:radarHeight() or nil
    local groups = {}
    for _, c in ipairs(cells) do -- triées du plus proche
        if T.RT_KINDS[c.kind] and (c.hi or 0) >= T.RT_LOW and (top == nil or (c.lo or 0) <= top) then
            local g
            for _, q in ipairs(groups) do
                if c.x >= q.x1 - T.RT_MERGE and c.x <= q.x2 + T.RT_MERGE and c.z >= q.z1 - T.RT_MERGE and c.z <= q.z2 + T.RT_MERGE
                    and math.max(q.x2, c.x) - math.min(q.x1, c.x) <= T.RT_SPAN and math.max(q.z2, c.z) - math.min(q.z1, c.z) <= T.RT_SPAN then
                    g = q
                    break
                end
            end
            if g == nil then
                if #groups >= T.RT_MAX then
                    break
                end
                g = { x1 = c.x, x2 = c.x, z1 = c.z, z2 = c.z, n = 0, kind = c.kind, name = c.name }
                groups[#groups + 1] = g
            end
            g.x1, g.x2 = math.min(g.x1, c.x), math.max(g.x2, c.x)
            g.z1, g.z2 = math.min(g.z1, c.z), math.max(g.z2, c.z)
            g.n = g.n + 1
        end
    end
    local zs = {}
    Y.pen0 = Y.pen0 or {}
    if s == nil then
        local hx, hz
        px, pz, hx, hz = io:tractorPose()
        s = { x = px, y = -pz, th = F.heading(hx, hz) }
    end
    for _, g in ipairs(groups) do
        local z = { x = (g.x1 + g.x2) / 2, z = (g.z1 + g.z2) / 2, radius = math.sqrt((g.x2 - g.x1) ^ 2 + (g.z2 - g.z1) ^ 2) / 2 + T.RT_CELL,
            radar = true, kind = g.kind, name = g.name }
        zs[#zs + 1] = z
        if s and Y.pen0 ~= nil then
            -- machine déjà dedans (objet vu tard) : seulement refusé si elle s'y enfonce
            Y.pen0[z] = math.max(-99, T.yZonePen(Y, s, z, 0))
        end
    end
    Y.rz = zs
    if force or (Y.rzLogN ~= #zs and now - (Y.rzLogAt or -1e9) >= 2000) then
        Y.rzLogN, Y.rzLogAt = #zs, now
        local near = zs[1]
        log("%s : demi-tour : radar, %d objet(s) à moins de %.0f m%s", self:name(), #zs, T.RT_RANGE,
            near ~= nil and string.format(" (le plus proche : %s %s en (%.1f, %.1f), rayon %.1f m)", tostring(near.kind), tostring(near.name or "?"), near.x, near.z, near.radius) or "")
    end
end

-- Entrée du rang suivant : bord de la culture mesuré devant la coupe (GM:cropEdge) quand l'arracheur arrive à
-- RT_EDGE_AT m du début du rang, machine dans l'axe ; décalage de RT_EDGE_MIN à RT_EDGE_MAX m : axe du rang suivi
-- décalé d'autant (une fois), la coupe arrive sur le bord du rang avant la baisse
T.RT_EDGE_AT = 4       -- m : arracheur à ça du début du rang : mesure
T.RT_EDGE_MIN = 0.15   -- m : moins = rien (recouvrement du plan)
T.RT_EDGE_MAX = 0.6    -- m : plus = mesure pas crue (trou dans la culture, autre rang)
T.RT_EDGE_COVER = 0.3  -- part de la coupe au moins déjà sur la culture
T.RT_EDGE_HEAD = math.rad(5)

function T:rootEdgeAlign(h, Y, aFront, herr)
    local io = self.io
    if h.edgeDone or io == nil or io.cropEdge == nil or aFront < -T.RT_EDGE_AT or aFront >= -T.Y_LOWER_LEAD or herr > T.RT_EDGE_HEAD then
        return
    end
    h.edgeDone = true
    local ox, oz = io:toolPose()
    local _, _, hx, hz = io:tractorPose()
    local half = (tonumber(self.geo ~= nil and self.geo.width) or 3) / 2
    local ahead = math.max(2, -aFront + 1) + math.max(0, (Y.fk or Y.fm) - Y.fm) -- depuis le milieu des repères
    local okE, r = pcall(io.cropEdge, io, ox, oz, hx, hz, half, ahead)
    if not okE or type(r) ~= "table" then
        log("%s : demi-tour : bord du rang %s pas lisible avant la baisse", self:name(), tostring(Y.row))
        return
    end
    local sh = tonumber(r.shift)
    if not r.ok or sh == nil then
        log("%s : demi-tour : aucun bord de culture devant la coupe (rang %s, %.0f %% de la coupe sur la culture) : axe du plan gardé", self:name(), tostring(Y.row), (r.cover or 0) * 100)
        return
    end
    if math.abs(sh) < T.RT_EDGE_MIN or math.abs(sh) > T.RT_EDGE_MAX or (r.cover or 0) < T.RT_EDGE_COVER then
        log("%s : demi-tour : bord du rang %s mesuré à %.2f m (%.0f %% de la coupe sur la culture) : axe du plan gardé", self:name(), tostring(Y.row), sh, (r.cover or 0) * 100)
        return
    end
    -- + = gauche de la coupe (cap hx, hz) ; repère du calcul : y = -z
    Y.sx, Y.sy = Y.sx + sh * hz, Y.sy + sh * hx
    log("%s : demi-tour : bord du rang %s mesuré à %.2f m %s : axe décalé d'autant avant la baisse (%.0f %% de la coupe sur la culture)",
        self:name(), tostring(Y.row), math.abs(sh), sh > 0 and "à gauche" or "à droite", (r.cover or 0) * 100)
end

-- trace privée d'un demi-tour (GM:turnTraceStart / turnTraceEnd) : result nil = début
function T:rootTurnTrace(result, h)
    local io = self.io
    if io == nil then
        return
    end
    if result == nil then
        if io.turnTraceStart ~= nil then
            pcall(io.turnTraceStart, io, "demi-tour équerre")
        end
        return
    end
    if io.turnTraceEnd == nil then
        return
    end
    local Y = h ~= nil and h.y or nil
    local ox, oz = io:toolPose()
    if Y ~= nil and Y.sx ~= nil then
        pcall(io.turnTraceEnd, io, result, Y.sx, -Y.sy, Y.ux, -Y.uy, ox, oz)
    else
        pcall(io.turnTraceEnd, io, result, nil, nil, nil, nil, ox, oz)
    end
end
-- [FP-FIN arracheuse-demi-tour-radar]

-- [FP-DEBUT arracheuse-demi-tour-bord-biais]
-- culture du rang suivant qui commence avant le début du rang (bord de la culture en biais) : capteur de culture
-- sur toute la largeur de la coupe, en arrière du début du rang ; début du demi-tour recalé sur la culture la plus en
-- arrière (recul plus long, coupe baissée avant la culture)
T.RT_BACK_MAX = 12     -- m : recalage en arrière au plus
T.RT_BACK_STEP = 0.25  -- m : pas du capteur le long du rang
T.RT_BACK_LAT = 0.25   -- m : pas du capteur en travers de la coupe
T.RT_BACK_SIDE = 0.3   -- m : regardé aussi de chaque côté de la coupe (axe recalé ensuite, machine pas parfaitement droite)
T.RT_BACK_OUT = 0.5    -- m : ce que la culture vue seulement à côté de la coupe ajoute au plus
T.RT_BACK_GAP = 1.0    -- m sans culture après la dernière trouvée : fin de la recherche (restes isolés pas suivis)
T.RT_BACK_PAD = 0.3    -- m : marge derrière la culture la plus en arrière (coupe au sol avant elle)
T.RT_BACK_MIN = 0.2    -- m : en dessous, rien n'est changé
function T:rootCropStart(Y, width)
    local B = FPPlanBorder
    if B == nil or B.hasCrop == nil then
        return
    end
    local hw = math.max(0.5, (tonumber(width) or 3) / 2)
    local dx, dz = Y.ux, -Y.uy
    local lx, lz = dz, -dx
    local x0, z0 = Y.sx, -Y.sy
    -- culture la plus en arrière du début du rang, sur w m de part et d'autre de l'axe (nil : aucune)
    local function edge(w)
        local last, d, n = nil, 0, math.max(1, math.ceil(2 * w / T.RT_BACK_LAT))
        while d <= T.RT_BACK_MAX + 1e-6 and d - (last or 0) <= T.RT_BACK_GAP do
            for k = 0, n do
                local sl = -w + 2 * w * k / n
                local okC, c = pcall(B.hasCrop, x0 - dx * d + lx * sl, z0 - dz * d + lz * sl)
                if okC and c == true then
                    last = d
                    break
                end
            end
            d = d + T.RT_BACK_STEP
        end
        return last
    end
    local inCut, wide = edge(hw), edge(hw + T.RT_BACK_SIDE)
    if inCut == nil and wide == nil then
        return -- aucune culture au début du rang ni derrière
    end
    local last = math.max(inCut or 0, math.min(wide or 0, (inCut or 0) + T.RT_BACK_OUT)) + T.RT_BACK_PAD
    if last < T.RT_BACK_MIN then
        return
    end
    Y.sx, Y.sy = Y.sx - Y.ux * last, Y.sy - Y.uy * last
    Y.cropBack = last
    log("%s : demi-tour : culture du rang %s dès %.2f m avant le début du rang (capteur sur %.1f m de coupe), %.2f m avec %.1f m de chaque côté : début du demi-tour recalé de %.2f m en arrière",
        self:name(), tostring(Y.row), inCut or 0, hw * 2, wide or 0, T.RT_BACK_SIDE, last)
end
-- [FP-FIN arracheuse-demi-tour-bord-biais]

-- [FP-DEBUT arracheuse-demi-tour-fourriere]
-- Demi-tour de l'arracheuse : la fourrière est déjà arrachée (tours faits avant les rangs). Les petits restes de culture
-- qu'elle a laissés (pieds isolés, bords) ne bloquent plus le demi-tour : les roues ne comptent la culture que dans la
-- partie des rangs, à l'intérieur du dernier tour du plan. Tours pas encore faits (rangs d'abord) : rien de changé.
-- Réglages du véhicule « éviter la culture » (avoidFruit) et « limité au champ » (restrictToField) respectés :
-- Off = pas contrôlé ; Moyen = contrôlé (restes de culture de la fourrière arrachée pas comptés), et si aucun
-- demi-tour ne tient, bascule Off pour ce demi-tour ; Strict = toujours contrôlé, toute culture comptée.
-- Obstacles (connus et radar) toujours contrôlés.
local function settingOf(v, name)
    if AutoDrive == nil or AutoDrive.getSetting == nil then
        return true
    end
    local ok, val = pcall(AutoDrive.getSetting, name, v)
    if not ok or val == nil then
        return true
    end
    return val
end

function T.rootFieldSetting(v)
    return settingOf(v, "restrictToField")
end

function T:rootTurnModes(Y)
    Y.cropMode = settingOf(self.vehicle, "avoidFruit")
    Y.fieldMode = settingOf(self.vehicle, "restrictToField")
    local function txt(m)
        return m == false and "Off" or (m == "strict" and "Strict" or "Moyen")
    end
    log("%s : demi-tour : réglages éviter la culture %s, limité au champ %s", self:name(), txt(Y.cropMode), txt(Y.fieldMode))
end

function T:rootFieldFree(Y)
    local m = Y ~= nil and Y.fieldMode
    return m == false or (m == true and Y.offFallback == true)
end

function T:rootCropFree(Y, x, z)
    local m = Y ~= nil and Y.cropMode
    if m == nil then
        m = true
    end
    if m == false or (m == true and Y.offFallback) then
        return true
    end
    if m == "strict" then
        return false
    end
    return self:rootInHeadland(x, z)
end

function T:rootInHeadland(x, z)
    local hz = self.rootHeadZone
    if hz == nil then
        hz = { ok = false }
        self.rootHeadZone = hz
        local wps, maxRing, firstRow, lastHead = self.wps or {}, 0, nil, nil
        for k, w in ipairs(wps) do
            if w.kind == "headland" and tonumber(w.ring) ~= nil then
                maxRing = math.max(maxRing, tonumber(w.ring))
                lastHead = k
            elseif w.kind == "row" and firstRow == nil then
                firstRow = k
            end
        end
        if maxRing > 0 and firstRow ~= nil and lastHead ~= nil and lastHead < firstRow then
            local ring = {}
            for _, w in ipairs(wps) do
                if w.kind == "headland" and tonumber(w.ring) == maxRing and not w.reverse then
                    ring[#ring + 1] = { x = w.x, z = w.z }
                end
            end
            if #ring >= 3 then
                hz.ok, hz.ring, hz.lastHead = true, ring, lastHead
                log("%s : demi-tour : fourrière de %d tour(s) déjà arrachée, restes de culture dedans pas comptés", self:name(), maxRing)
            end
        end
    end
    if not hz.ok or (self.idx or 0) <= hz.lastHead then
        return false
    end
    local inside, ring = false, hz.ring
    local j = #ring
    for k = 1, #ring do
        local a, b = ring[k], ring[j]
        if (a.z > z) ~= (b.z > z) and x < (b.x - a.x) * (z - a.z) / (b.z - a.z) + a.x then
            inside = not inside
        end
        j = k
    end
    return not inside
end
-- [FP-FIN arracheuse-demi-tour-fourriere]
