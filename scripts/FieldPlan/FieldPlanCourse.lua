-- ============================================================================================================
-- FarmPilot : FieldPlanCourse.lua
-- Plan de champ des arracheuses (input.rootEntry) : le PARCOURS seul.
-- 19/12/2026
--
-- Règles :
-- - le plan fait le parcours de la machine dans sa largeur, d'après les réglages de la fenêtre « Plan du champ »
--   (prédéfinis ou changés par le joueur) : nombre de tours, fourrières d'abord ou lignes d'abord, angle des lignes,
--   sens des tours, chevauchement, débord du 1er tour, point de départ (le Strict n'est pas un réglage du plan) ;
-- - [FP arracheuse-degagement-plan] avant le parcours : le dégagement de l'entrée (tracé de FPPlanOrder.entryRoot,
--   points rootEntry), sauf si une benne a déjà sa place libre à l'entrée ; voir C.entryPoints ;
-- - le plan ne calcule AUCUNE manœuvre et n'en vérifie aucune ; il pose seulement des repères :
--   point de début (planStart) sur le 1er point, point de fin (planEnd) sur le dernier,
--   point d'arrêt (planStop) à chaque angle droit (coin de tour de fourrière),
--   point de manœuvre (planTurn) à chaque demi-tour (bout de ligne) et à chaque passage (tour suivant, vers les
--   lignes, bloc suivant) ; chaque arrêt et chaque manœuvre est suivi du repère liveTurn : la manœuvre est
--   calculée sur place par un autre script, depuis la vraie pose de la machine ;
-- - les points sont la ligne de travail de la coupe (repères avant) ; tx / tz = position du véhicule (offsetX) ;
-- - contour : celui du champ lu dans le jeu, préparé par le générateur (prepare) ;
-- - journal [FP-Plan] (FPPlan.log), privé.
--
-- Contrat : FPPlanCourse.build(job, d, input, tick) -> plan (même forme que FPPlan.generate)
-- ============================================================================================================

FPPlanCourse = {}
local C = FPPlanCourse

C.STEP = 4.0         -- m entre deux points sur une ligne droite
C.MERGE = 0.2        -- m : points plus proches fusionnés
C.CORNER_DEG = 45    -- ° : virage plus fort sur un tour = angle droit, point d'arrêt
C.LIVE_MARK = 0.3    -- m : repère posé après la fin de la ligne
C.MIN_SEG = 2.0      -- m : morceau de ligne plus court ignoré
C.BEND_MIN_DEG = 3   -- ° : virage plus faible suivi tel quel (pas d'arrondi)

local function G()
    return FPPlanGeometry
end

local function log(fmt, ...)
    FPPlan.log("parcours arracheuse : " .. fmt, ...)
end

-- ------------------------------------------------------------------------------------------------------------
-- Liste de points
-- ------------------------------------------------------------------------------------------------------------
local function newList()
    return { wps = {} }
end

local function add(L, x, z, kind, opts)
    local last = L.wps[#L.wps]
    if last ~= nil and math.abs(last.x - x) + math.abs(last.z - z) < C.MERGE and not (opts ~= nil and opts.liveTurn) then
        if opts ~= nil then
            for k, v in pairs(opts) do
                if v == true then
                    last[k] = true
                end
            end
        end
        return last
    end
    local wp = { x = x, z = z, kind = kind, lower = false, raise = false, reverse = false }
    if opts ~= nil then
        for k, v in pairs(opts) do
            wp[k] = v
        end
    end
    L.wps[#L.wps + 1] = wp
    return wp
end

-- ligne droite de a à b, outil baissé de a à b ; extra = champs ajoutés à chaque point
local function addRun(L, a, b, kind, extra)
    local d = G().dist(a, b)
    local n = math.max(1, math.ceil(d / C.STEP))
    for k = 0, n do
        local t = k / n
        local o = {}
        for key, v in pairs(extra) do
            o[key] = v
        end
        if k == 0 then
            o.lower = true
        end
        if k == n then
            o.raise = true
        end
        add(L, a.x + t * (b.x - a.x), a.z + t * (b.z - a.z), kind, o)
    end
end

-- repère de manœuvre après le dernier point : la manœuvre est calculée sur place par un autre script
local function addMark(L, why)
    local n = #L.wps
    local b = L.wps[n]
    if b == nil then
        return
    end
    if why == "coin" then
        b.planStop = true -- point d'arrêt : angle droit
        L.stops = (L.stops or 0) + 1
    else
        b.planTurn = true -- point de manœuvre : demi-tour ou passage
        L.turns = (L.turns or 0) + 1
    end
    local a = L.wps[n - 1] or b
    local h = G().heading(a, b)
    add(L, b.x + C.LIVE_MARK * math.cos(h), b.z + C.LIVE_MARK * math.sin(h), "turn",
        { liveTurn = true, maneuver = "live", preview = {}, courseMark = why })
    L.marks = (L.marks or 0) + 1
end

-- ------------------------------------------------------------------------------------------------------------
-- Tours de fourrière
-- ------------------------------------------------------------------------------------------------------------
-- boucle tournée pour commencer au plus près de p
local function startAt(loop, p)
    local bi, bt, q = G().project(loop, p.x, p.z)
    local out = { { x = q.x, z = q.z } }
    local n = #loop
    for k = 1, n do
        local v = loop[(bi + k - 1) % n + 1]
        out[#out + 1] = { x = v.x, z = v.z }
    end
    out[#out + 1] = { x = q.x, z = q.z }
    return out
end

-- angle entre deux directions (°, 0..180)
local function turnDeg(a, b, c)
    local h1, h2 = G().heading(a, b), G().heading(b, c)
    return math.abs(math.deg(G().wrap(h2 - h1)))
end

-- virages sans arrêt (moins de CORNER_DEG) : arrondis au rayon de braquage r (arc tangent aux deux côtés,
-- jamais plus serré : s'il ne tient pas, point d'arrêt) ; les angles droits restent vifs (point d'arrêt)
local function roundBends(path, r)
    local out = { path[1] }
    local n = #path
    for i = 2, n - 1 do
        local a, b, c = path[i - 1], path[i], path[i + 1]
        local deg = (G().dist(a, b) > 0.05 and G().dist(b, c) > 0.05) and turnDeg(a, b, c) or 0
        if deg > C.BEND_MIN_DEG and deg <= C.CORNER_DEG and r > 0 then
            local th = math.rad(deg)
            local t = r * math.tan(th / 2)
            local tmax = math.min(G().dist(a, b), G().dist(b, c)) / 2
            local rr = r
            if t > tmax then
                -- l'arc au rayon de braquage ne tient pas entre les côtés : jamais plus serré que le braquage,
                -- point d'arrêt à la place (manœuvre calculée par l'autre script)
                t = nil
            end
            if t == nil then
                out[#out + 1] = { x = b.x, z = b.z, forceStop = true }
            else
            local h1, h2 = G().heading(a, b), G().heading(b, c)
            local p1 = { x = b.x - t * math.cos(h1), z = b.z - t * math.sin(h1) }
            local turn = G().wrap(h2 - h1)
            local side = turn > 0 and 1 or -1
            -- centre à gauche (virage à gauche) ou à droite du côté entrant
            local cx, cz = p1.x - side * rr * math.sin(h1), p1.z + side * rr * math.cos(h1)
            local a0 = math.atan2(p1.z - cz, p1.x - cx)
            local m = math.max(2, math.ceil(rr * math.abs(turn) / 1.0))
            out[#out + 1] = p1
            for k = 1, m do
                local ang = a0 + turn * k / m
                out[#out + 1] = { x = cx + rr * math.cos(ang), z = cz + rr * math.sin(ang), bend = true }
            end
            end
        else
            out[#out + 1] = b
        end
    end
    out[#out + 1] = path[n]
    return out
end

-- un tour : morceaux entre les coins (petits virages suivis outil baissé) ; repère à chaque coin
local function addRing(L, path, ring)
    local n = #path
    local startRun = true
    for i = 1, n do
        local b = path[i]
        local o = { ring = ring }
        if startRun then
            o.lower = true
            startRun = false
        end
        if i > 1 then
            local a = path[i - 1]
            local dd = G().dist(a, b)
            local m = math.max(1, math.ceil(dd / C.STEP))
            for k = 1, m - 1 do
                local t = k / m
                add(L, a.x + t * (b.x - a.x), a.z + t * (b.z - a.z), "headland", { ring = ring })
            end
        end
        local p = add(L, b.x, b.z, "headland", o)
        local c = path[i + 1]
        if c == nil then
            p.raise = true
        elseif i > 1 and (b.forceStop or (G().dist(b, c) > 0.05 and turnDeg(path[i - 1], b, c) > C.CORNER_DEG)) then
            p.raise = true
            p.corner = true
            addMark(L, "coin")
            -- le côté suivant repart du coin, outil baissé
            add(L, b.x, b.z, "headland", { ring = ring, lower = true })
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Lignes
-- ------------------------------------------------------------------------------------------------------------
-- angle auto : le long du plus long côté du contour
local function autoAngle(poly)
    local best, ang = -1, 0
    local n = #poly
    for i = 1, n do
        local a, b = poly[i], poly[i % n + 1]
        local d = G().dist(a, b)
        if d > best then
            best = d
            ang = math.deg(math.atan2(b.z - a.z, b.x - a.x))
        end
    end
    return ang % 180
end

-- morceaux de la ligne v (repère u le long des lignes) dans les boucles (règle pair-impair : trous compris)
local function cutLine(loops, ca, sa, v)
    local us = {}
    for _, loop in ipairs(loops) do
        local n = #loop
        for i = 1, n do
            local p, q = loop[i], loop[i % n + 1]
            local pv = -p.x * sa + p.z * ca
            local qv = -q.x * sa + q.z * ca
            if (pv <= v and qv > v) or (qv <= v and pv > v) then
                local t = (v - pv) / (qv - pv)
                local pu = p.x * ca + p.z * sa
                local qu = q.x * ca + q.z * sa
                us[#us + 1] = pu + t * (qu - pu)
            end
        end
    end
    table.sort(us)
    local segs = {}
    for k = 1, #us - 1, 2 do
        if us[k + 1] - us[k] >= C.MIN_SEG then
            segs[#segs + 1] = { u0 = us[k], u1 = us[k + 1], v = v }
        end
    end
    return segs
end

-- blocs : morceaux de lignes voisines qui se recouvrent, un morceau par ligne et par bloc
local function makeBlocks(lines)
    local blocks, open = {}, {}
    for li, segs in ipairs(lines) do
        local nextOpen = {}
        for _, s in ipairs(segs) do
            s.line = li
            local found = nil
            for bi, blk in ipairs(open) do
                local last = blk[#blk]
                if last.line == li - 1 and s.u0 < last.u1 and s.u1 > last.u0 and not blk.taken then
                    found = bi
                    break
                end
            end
            if found ~= nil then
                local blk = open[found]
                blk.taken = true
                blk[#blk + 1] = s
                nextOpen[#nextOpen + 1] = blk
            else
                local blk = { s }
                blk.taken = true
                blocks[#blocks + 1] = blk
                nextOpen[#nextOpen + 1] = blk
            end
        end
        for _, blk in ipairs(nextOpen) do
            blk.taken = false
        end
        -- un bloc qui se divise : les morceaux suivants ouvrent d'autres blocs
        open = nextOpen
    end
    return blocks
end

local function toXZ(ca, sa, u, v)
    return { x = u * ca - v * sa, z = u * sa + v * ca }
end

-- lignes d'un bloc en aller-retour depuis le bout le plus proche de p ; renvoie la dernière position
local function addBlock(L, blk, ca, sa, p, bNum)
    local first, last = blk[1], blk[#blk]
    local cands = {
        { rev = false, fromU0 = true, s = first }, { rev = false, fromU0 = false, s = first },
        { rev = true, fromU0 = true, s = last }, { rev = true, fromU0 = false, s = last },
    }
    local best, bd = nil, math.huge
    for _, c in ipairs(cands) do
        local q = toXZ(ca, sa, c.fromU0 and c.s.u0 or c.s.u1, c.s.v)
        local d = G().dist(p, q)
        if d < bd then
            best, bd = c, d
        end
    end
    local i0, i1, di = 1, #blk, 1
    if best.rev then
        i0, i1, di = #blk, 1, -1
    end
    local fromU0 = best.fromU0
    for i = i0, i1, di do
        local s = blk[i]
        local a = toXZ(ca, sa, fromU0 and s.u0 or s.u1, s.v)
        local b = toXZ(ca, sa, fromU0 and s.u1 or s.u0, s.v)
        L.row = (L.row or 0) + 1
        addRun(L, a, b, "row", { row = L.row, block = bNum })
        addMark(L, "bout de ligne")
        fromU0 = not fromU0
    end
    local e = L.wps[#L.wps]
    return { x = e.x, z = e.z }
end

-- ------------------------------------------------------------------------------------------------------------
-- Plan
-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT arracheuse-degagement-plan]
-- dégagement de l'entrée posé au début du plan : tracé de FPPlanOrder.entryRoot (2 couloirs dans l'axe du marqueur
-- d'entrée, puis les bandes le long du bord du côté du 1er tour), points tels quels (avance = arracheur, recul =
-- tracteur), conduits par la conduite du plan et dessinés au sol comme le plan. Pas de dégagement si une benne a
-- déjà une place libre à l'entrée (FieldWorkTaskStartScript.parkFree) ou si le dessin n'a pas la place.
-- Fin du tracé : le parcours reprend au premier point avec la culture debout (FieldWorkTaskStartScript.planEntry).
-- [FP arracheuse-entree-zone] start = le 1er tour part de l'entrée : couloirs seuls permis (O.entryRoot), le parcours
-- commence alors au point du tour rejoint (zone.join)
-- -> points, rayon, zone ; ou nil, raison, zone
function C.entryPoints(d, input, v, w, radius, ringPath, start)
    local O = FPPlanOrder
    if O == nil or O.entryRoot == nil or O.newBuilder == nil then
        return nil, "calcul du dégagement absent"
    end
    if type(d.entry) ~= "table" or tonumber(d.entry.x) == nil then
        return nil, "pas de marqueur d'entrée"
    end
    if type(ringPath) ~= "table" or #ringPath < 3 then
        return nil, "pas de 1er tour (sens de départ inconnu)"
    end
    local bld = O.newBuilder()
    bld.job = { obstacleAt = FPPlan.obstacleProbe ~= nil and FPPlan.obstacleProbe(input, d) or nil }
    bld.vehicle = { frontMarker = tonumber(v.frontMarker), backMarker = tonumber(v.backMarker), width = w,
        rear = tonumber(v.bodyRear) } -- [FP ventor-recul-entree] arrière de la machine derrière son point de conduite
    bld.width = w
    local R = (tonumber(radius) or 0) * (O.ROOT_R_K or 1)
    local zone = { start = start == true, ring = 1 } -- [FP arracheuse-entree-zone]
    local okCall, ok = pcall(O.entryRoot, bld, d.boundary, d.entry, w, R, ringPath, true, zone)
    if not okCall then
        return nil, "erreur du calcul : " .. tostring(ok)
    end
    if not ok or #bld.wps < 2 then
        return nil, "pas la place pour les couloirs et les bandes ici"
    end
    local SS = FieldWorkTaskStartScript
    if SS ~= nil and SS.parkFree ~= nil and SS.runsOf ~= nil then
        local okP, free, at = pcall(SS.parkFree, { runs = SS.runsOf(bld.wps) })
        if okP and free == true and type(at) == "table" then
            return nil, string.format("place libre pour une benne (%.1f m x %.1f m) en (%.1f, %.1f)",
                2 * SS.PARK_HALF_W, 2 * SS.PARK_HALF_L, at.x, at.z), zone
        end
        log("dégagement de l'entrée : pas de place libre pour une benne à l'entrée (%s)", tostring(okP and at or free))
    end
    return bld.wps, R, zone
end
-- [FP-FIN arracheuse-degagement-plan]

function C.build(job, d, input, tick)
    local geo = G()
    local v = d.vehicles[1]
    local w = v.width
    local hov = v.headlandOverlap or 0
    local ov = v.overlap or 0
    local outer = tonumber(input.outerOverlap) or (FPPlanHeadlands ~= nil and FPPlanHeadlands.OUTER_OVERLAP) or 0 -- pas réglé : 0,2 m, comme les autres machines
    local nRings = math.max(0, math.floor(tonumber(input.headlandCount) or 0)) -- réglage du joueur, sans minimum
    local clockwise = d.clockwise
    if FPPlanDirection ~= nil and d.dirMode == FPPlanDirection.AUTO and FPPlanHarvest ~= nil and FPPlanHarvest.side(input) ~= nil then
        clockwise = FPPlanHarvest.clockwise(input)
    end
    local startP = d.startPoint or d.entry
    -- rayon de braquage de la machine (réglage du véhicule) : virages sans arrêt arrondis à ce rayon
    local radius = tonumber(d.radius) or 0
    log("largeur %.2f m, rayon de braquage %.2f m, %d tour(s), chevauchement %.2f m (tours %.2f m), débord 1er tour %.2f m, sens %s, %s d'abord, départ (%.1f, %.1f)",
        w, radius, nRings, ov, hov, outer, clockwise and "horaire" or "anti-horaire",
        d.headlandFirst and "fourrières" or "lignes", startP.x, startP.z)

    -- 1. tours : décalés depuis le contour
    local rings = {}
    for k = 1, nRings do
        local off = w / 2 - outer + (k - 1) * (w - hov)
        local loops = off > 0 and geo.offsetInside(d.boundary, off, tick) or { geo.copyPoly(d.boundary) }
        for _, loop in ipairs(loops) do
            if #loop >= 3 and geo.area(loop) > w * w then
                local path = geo.clean(loop)
                if geo.signedArea(path) >= 0 ~= clockwise then
                    path = geo.reverse(path)
                end
                rings[#rings + 1] = { ring = k, path = path }
            end
        end
        if tick then
            tick(20)
        end
    end

    -- 2. zone des lignes : bord intérieur du dernier tour, moins le chevauchement
    local inner = nRings > 0 and (w / 2 - outer + (nRings - 1) * (w - hov) + w / 2 - hov) or 0
    local rowLoops = inner > 0 and geo.offsetInside(d.boundary, inner, tick) or { geo.copyPoly(d.boundary) }
    local angle = d.angle ~= nil and tonumber(d.angle) or autoAngle(d.boundary)
    local ca, sa = math.cos(math.rad(angle)), math.sin(math.rad(angle))
    local vMin, vMax = math.huge, -math.huge
    for _, loop in ipairs(rowLoops) do
        for _, p in ipairs(loop) do
            local pv = -p.x * sa + p.z * ca
            vMin, vMax = math.min(vMin, pv), math.max(vMax, pv)
        end
    end
    local lines = {}
    if vMax > vMin then
        local step = w - ov
        local width = vMax - vMin
        -- nRows lignes : la 1re et la dernière à une demi-largeur du bord, écart au plus « step »
        local nRows = math.max(1, math.ceil((width - w) / step) + 1)
        local gap = nRows > 1 and (width - w) / (nRows - 1) or 0
        for k = 0, nRows - 1 do
            local vv = nRows > 1 and (vMin + w / 2 + k * gap) or (vMin + vMax) / 2
            lines[#lines + 1] = cutLine(rowLoops, ca, sa, vv)
        end
    end
    local blocks = makeBlocks(lines)
    log("lignes : angle %.0f°%s, %d ligne(s), %d bloc(s)", angle, d.angle == nil and " (auto, plus long côté)" or "", #lines, #blocks)

    -- [FP-DEBUT arracheuse-entree-zone] dégagement de l'entrée calculé avant l'ordre : le 1er tour commence au point où
    -- le dernier couloir le rejoint. Sens des tours en Auto : l'autre sens quand le 1er tour ne se rejoint pas d'ici, ou
    -- seulement juste avant un angle
    local starts = d.headlandFirst == true and #rings > 0 and d.startPoint == nil
    local ring1 = rings[1] ~= nil and rings[1].path or nil
    local ewps, ewhy, zone = C.entryPoints(d, input, v, w, radius, ring1, starts)
    local function rank(z) -- 0 : 1er tour pas rejoint d'ici, 1 : juste avant un angle, 2 : bien, ou couloirs et bandes
        if z == nil or z.mode == nil then
            return nil
        end
        return z.mode == 2 and 2 or z.join == nil and 0 or z.clear == true and 2 or 1
    end
    if starts and (rank(zone) or 2) < 2 and FPPlanDirection ~= nil and d.dirMode == FPPlanDirection.AUTO then
        local ewps2, ewhy2, zone2 = C.entryPoints(d, input, v, w, radius, geo.reverse(ring1), true)
        if (rank(zone2) or 0) > rank(zone) then
            clockwise = not clockwise
            for _, r in ipairs(rings) do
                r.path = geo.reverse(r.path)
            end
            ewps, ewhy, zone = ewps2, ewhy2, zone2
            log("sens des tours (Auto) : %s : le 1er tour se rejoint mal ou pas depuis l'entrée dans l'autre sens", clockwise and "horaire" or "anti-horaire")
        end
    end
    local join = ewps ~= nil and zone ~= nil and zone.join or nil
    -- [FP-FIN arracheuse-entree-zone]

    -- 3. ordre : depuis le départ ; fourrières puis lignes, ou lignes puis fourrières (du centre vers le bord)
    local L = newList()
    local pos = join ~= nil and { x = join.x, z = join.z } or { x = startP.x, z = startP.z } -- [FP arracheuse-entree-zone]
    local function doRings(list)
        for _, r in ipairs(list) do
            if #L.wps > 0 then
                addMark(L, "tour suivant")
            end
            local path = roundBends(startAt(r.path, pos), radius)
            addRing(L, path, r.ring)
            local e = L.wps[#L.wps]
            pos = { x = e.x, z = e.z }
        end
    end
    local function doRows()
        local left = {}
        for i, b in ipairs(blocks) do
            left[i] = b
        end
        local bNum = 0
        while #left > 0 do
            -- bloc dont un bout est le plus proche
            local bi, bd = 1, math.huge
            for i, blk in ipairs(left) do
                for _, s in ipairs({ blk[1], blk[#blk] }) do
                    for _, u in ipairs({ s.u0, s.u1 }) do
                        local dd = geo.dist(pos, toXZ(ca, sa, u, s.v))
                        if dd < bd then
                            bi, bd = i, dd
                        end
                    end
                end
            end
            local blk = table.remove(left, bi)
            bNum = bNum + 1
            if #L.wps > 0 and L.wps[#L.wps].liveTurn ~= true then
                addMark(L, "vers les lignes")
            end
            pos = addBlock(L, blk, ca, sa, pos, bNum)
            if tick then
                tick(10)
            end
        end
    end
    if d.headlandFirst or #blocks == 0 then
        doRings(rings)
        doRows()
    else
        doRows()
        local rev = {}
        for i = #rings, 1, -1 do
            rev[#rev + 1] = rings[i]
        end
        doRings(rev)
    end
    -- le dernier repère n'a pas de suite : retiré
    while #L.wps > 0 and L.wps[#L.wps].liveTurn do
        L.wps[#L.wps] = nil
        L.marks = L.marks - 1
        local e = L.wps[#L.wps]
        if e ~= nil and e.planStop then
            e.planStop, L.stops = nil, L.stops - 1
        elseif e ~= nil and e.planTurn then
            e.planTurn, L.turns = nil, L.turns - 1
        end
    end
-- [FP-DEBUT arracheuse-degagement-plan]
    -- positions du tracteur calculées sur le parcours seul, avant d'y poser le dégagement (points tels que dessinés)
    if FPPlanOrder ~= nil and FPPlanOrder.tractorPositions ~= nil then
        FPPlanOrder.tractorPositions(L.wps, v.offsetX or 0)
    else
        for _, p in ipairs(L.wps) do
            p.tx, p.tz = p.x, p.z
        end
    end
    local entryN = 0
    if #L.wps > 0 then
        if ewps ~= nil then -- [FP arracheuse-entree-zone] calculé plus haut, avant l'ordre
            -- [FP arracheuse-entree-zone] fin de la courbe de départ = 1er point du parcours : un seul des deux
            if join ~= nil and #ewps > 2 and geo.dist(ewps[#ewps], L.wps[1]) < C.MERGE then
                ewps[#ewps] = nil
            end
            local all = {}
            for _, p in ipairs(ewps) do
                p.rootEntry = true
                all[#all + 1] = p
            end
            entryN = #all
            for _, p in ipairs(L.wps) do
                all[#all + 1] = p
            end
            L.wps = all
            log("dégagement de l'entrée dans le plan : points 1 à %d (tracé de l'entrée tel que dessiné, rayon %.1f m), parcours à partir du point %d",
                entryN, ewhy, entryN + 1)
        else
            log("dégagement de l'entrée pas dans le plan : %s", tostring(ewhy))
        end
    end
-- [FP-FIN arracheuse-degagement-plan]
    if #L.wps > 0 then
        L.wps[1].planStart = true -- point de début
        L.wps[#L.wps].planEnd = true -- point de fin
        log("point de début (%.1f, %.1f), point de fin (%.1f, %.1f)", L.wps[1].x, L.wps[1].z, L.wps[#L.wps].x, L.wps[#L.wps].z)
    end
    log("%d point(s), %d point(s) d'arrêt (angles droits), %d point(s) de manœuvre (demi-tours et passages), %d tour(s), %d ligne(s)",
        #L.wps, L.stops or 0, L.turns or 0, #rings, L.row or 0)

    local headlands = {}
    for k, r in ipairs(rings) do
        headlands[k] = r.path
    end
    local perVehicle = {}
    perVehicle[v.id] = { waypoints = L.wps, width = w, index = 1, maneuvers = { count = L.marks or 0, reverse = 0, invalid = 0 } }
    return {
        version = FPPlan.VERSION,
        genVersion = FPPlan.GEN_VERSION,
        hash = job.hash,
        angle = angle,
        headlands = headlands,
        islandHeadlands = {},
        islands = {},
        coverage = { worked = 0, field = geo.area(d.boundary), missed = 0, overlap = 0, outside = 0 },
        perVehicle = perVehicle,
        warnings = d.warnings,
        maneuvers = { count = L.marks or 0, reverse = 0, invalid = 0 },
        cornerStyle = "droit",
        overlap = ov,
        entry = { x = d.entry.x, z = d.entry.z, axis = d.entry.axis, arrive = d.entry.arrive }, -- [FP script-debut-arracheuse] axe du marqueur pour le dégagement de l'entrée
        blocks = #blocks,
        boundary = d.boundary,
        clockwise = clockwise,
        rootHarvest = true,
        courseOnly = true, -- plan parcours seul (FieldPlanCourse.lua)
        entryInPlan = true, -- [FP arracheuse-degagement-plan] dégagement de l'entrée posé dans le plan (points rootEntry du début)
        entryPoints = entryN, -- [FP arracheuse-degagement-plan]
    }
end
