-- [morceau] EntryRoot : entrée du champ de l'arracheuse. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, G = fpp.O, fpp.G -- [morceau]

-- [FP-DEBUT arracheuse-plan] (06/12, Varitron champ 56) ENTRÉE DES ARRACHEUSES : dégager vite une zone le long du bord
-- pour que les bennes entrent et stationnent, en avançant et en reculant seulement (aucun demi-tour dans le champ).
-- [FP-DEBUT arracheuse-entree-droite] (07/12) recul toujours en ligne droite, jamais dans un virage :
--   1. deux couloirs droits côte à côte depuis l'entrée, perpendiculaires au bord, sur ROOT_DEPTH m, chacun en avant
--      puis recul droit jusqu'au passage (glissement en S d'une largeur dans le passage entre les deux) ;
--   2. bandes parallèles au bord, du côté où part le 1er tour, à partir du rang 2 (le rang 1 reste à la fourrière) :
--      la 1re part du passage sur la ligne du 2e couloir et tourne EN AVANT au rayon, les suivantes glissent en S
--      d'une largeur vers l'intérieur ; chacune va tout droit jusqu'à ROOT_LEN m au moins puis recule tout droit
--      jusqu'au bout de son virage ;
--   3. le 1er tour part du bout du dernier recul (O.entryStart), sur du récolté, sans revenir au passage.
-- [FP-FIN arracheuse-entree-droite]
-- Un virage ou un glissement qui passerait hors du champ, ou sur un obstacle connu du passage : bande retirée.
-- Aucune bande possible : false (entrée habituelle).
O.ROOT_DEPTH = 15     -- m dégagés en profondeur depuis le bord (carré de 15 x 15 m à l'entrée)
O.ROOT_BANDS = 4      -- bandes le long du bord (rangs 2 à 5) après les 2 couloirs : tout le carré de 15 m [FP arracheuse-bandes-pleines]
O.ROOT_LEN = 20       -- m dégagés le long du bord
O.ROOT_STEP = 1.0     -- m entre deux points
O.ROOT_STRAIGHT_MIN = 6 -- [FP arracheuse-entree-droite] m droits au moins après le virage ou le S d'une bande
O.ROOT_BANDS_MIN = 3  -- [FP arracheuse-bandes-pleines] bandes du côté du 1er tour en dessous desquelles l'autre côté est essayé
O.ROOT_ACROSS_MIN = 30 -- [FP arracheuse-bandes-pleines] degrés au moins entre les bandes et l'axe des couloirs [FP arracheuse-entree-zone] 45 -> 30
O.ROOT_BAND_TOL = 1.0 -- [FP arracheuse-bandes-bord] m d'écart permis entre une bande droite et son rang (bord qui tourne)
O.ROOT_BODY_OUT = 2.0  -- [FP ventor-recul-entree] m hors du contour au-delà desquels le corps de la machine est contrôlé au recul
O.ROOT_BODY_MIN_BACK = 3  -- [FP ventor-recul-entree] m de recul hors du champ au moins pour partir de là vers le 2e couloir
O.ROOT_BODY_STEP = 1.0 -- [FP ventor-recul-entree] m entre deux points contrôlés sur le corps
                      -- plafonnée à 0,092-0,098/m en vrai, soit ~10-11 m, pour 6,2 m au plan : 1re bande à 5,7 m de la ligne)
-- [FP-DEBUT arracheuse-entree-zone]
-- (25/12) zone de l'entrée dégagée dans tous les champs, quelle que soit la machine : ROOT_ZONE_W m de large sur
-- ROOT_DEPTH m, dans l'axe d'arrivée au marqueur. Trois cas, d'après la place et l'angle entre l'arrivée et le bord que
-- suit le 1er tour (dans son sens) :
--   1. arrivée le long du bord (moins de ROOT_ACROSS_MIN) : couloirs seuls, le dernier du côté où part le 1er tour, sans
--      recul : il continue coupe baissée dans le 1er tour ;
--   2. arrivée de travers, avec la place (ROOT_BANDS_MIN bandes au moins et la zone faite à ROOT_ZONE_MIN) : 2 couloirs
--      puis les bandes, comme avant ;
--   3. sinon : couloirs seuls, départ en courbe coupe baissée depuis le bout du dernier, sinon après un recul partiel.
O.ROOT_ZONE_W = 9        -- m de large
O.ROOT_ZONE_MIN = 0.9    -- part de la zone faite par les couloirs et les bandes pour les garder

-- [FP arracheuse-entree-zone] zone = { start = le 1er tour part de l'entrée, ring = son numéro } : couloirs seuls permis (cas
-- 1 et 3) ; écrits au retour : zone.mode, zone.join (point du 1er tour rejoint, nil = pas de départ d'ici), zone.clear (pas
-- d'angle juste après) et zone.angle
function O.entryRoot(bld, boundary, entry, width, radius, ringPath, sideOnly, zone) -- [FP script-debut-arracheuse] sideOnly : bandes du côté du départ seulement
    local geo = G()
    if boundary == nil or entry == nil or (width or 0) < 1 then
        -- [FP-DEBUT arracheuse-plan-refait]
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse impossible : contour %s, entree %s, largeur %s", tostring(boundary ~= nil), tostring(entry ~= nil), tostring(width))
        end
        -- [FP-FIN arracheuse-plan-refait]
        return false
    end
    local R = math.max(radius or 5, 3)
    local i = geo.project(boundary, entry.x, entry.z)
    -- [FP-DEBUT arracheuse-entree-droite] entrée près d'un coin ou bord en biais : parmi le côté le plus proche et ses
    -- deux voisins, dans les deux sens, garder la direction d'entrée qui donne le plus long couloir dans le champ
    local nB = #boundary
    local best = nil
    for _, k in ipairs({ i, (i - 2) % nB + 1, i % nB + 1 }) do
        local a, b = boundary[k], boundary[k % nB + 1]
        local hk = geo.heading(a, b)
        local ctx, ctz = math.cos(hk), math.sin(hk)
        for _, sgn in ipairs({ 1, -1 }) do
            local cnx, cnz = -ctz * sgn, ctx * sgn
            local cd0 = 0
            while cd0 < 10 and not geo.inside(boundary, entry.x + cnx * cd0, entry.z + cnz * cd0) do
                cd0 = cd0 + 0.5
            end
            local nIn = 0
            for u = 0, O.ROOT_DEPTH, O.ROOT_STEP do
                if not geo.inside(boundary, entry.x + cnx * (cd0 + 0.5 + u), entry.z + cnz * (cd0 + 0.5 + u)) then
                    break
                end
                nIn = nIn + 1
            end
            -- à couloir égal : le côté le plus proche d'abord, puis le moins d'avance hors du champ
            local score = nIn * 100 - cd0 - (k == i and 0 or 1)
            if nIn > 0 and (best == nil or score > best.score) then
                best = { score = score, tx = ctx, tz = ctz, nx = cnx, nz = cnz, d0 = cd0 }
            end
        end
    end
    if best == nil then
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse impossible : aucune direction d'entree dans le champ depuis (%.1f, %.1f)", entry.x, entry.z)
        end
        return false
    end
    local tx, tz, nx, nz, d0 = best.tx, best.tz, best.nx, best.nz, best.d0
    -- [FP-FIN arracheuse-entree-droite]
    -- [FP-DEBUT arracheuse-recul-entree] (07/12, 1.6.8.5 champ 56 : couloirs perpendiculaires au bord, reculs de 11 m
    -- en travers du chemin d'accès jusque dans l'herbe d'en face) couloirs dans l'axe de la route d'accès quand elle
    -- est connue (entry.arrive), à 50° au plus de la normale au bord et aussi long dans le champ : la machine recule
    -- dans le chemin par où elle est arrivée
    -- [FP-DEBUT arracheuse-axe-marqueur] (07/12, 1.6.9.0 champ 56 : route d'accès qui tourne avant le marqueur, axe
    -- pris sur 15 m refusé) axes essayés dans l'ordre : dernier tronçon de route qui arrive au marqueur d'entrée
    -- (≈ 4 m, entry.axis), puis la route d'accès sur 15 m (entry.arrive) ; le premier accepté est gardé
    local axes = {}
    local ax = entry.axis
    if type(ax) == "table" and tonumber(ax.x) ~= nil and tonumber(ax.z) ~= nil then
        local dx, dz = entry.x - ax.x, entry.z - ax.z
        if tonumber(ax.dx) ~= nil and tonumber(ax.dz) ~= nil then
            dx, dz = ax.dx, ax.dz -- cap marqueur - tronçon, pris avant de ramener l'entrée sur le contour
        end
        axes[#axes + 1] = { ux = dx, uz = dz, name = string.format("du marqueur d'entree depuis (%.1f, %.1f)", ax.x, ax.z) }
    end
    local arr = type(entry.arrive) == "table" and tonumber(entry.arrive.x) ~= nil and tonumber(entry.arrive.z) ~= nil and entry.arrive or nil
    if arr ~= nil then
        axes[#axes + 1] = { ux = entry.x - arr.x, uz = entry.z - arr.z, name = "de la route d'acces" }
    end
    for _, cand in ipairs(axes) do
        local ux, uz = cand.ux, cand.uz
        local ul = math.sqrt(ux * ux + uz * uz)
        if ul > 1 then
            ux, uz = ux / ul, uz / ul
            local cosA = ux * nx + uz * nz
            local ad0 = 0
            while ad0 < 10 and not geo.inside(boundary, entry.x + ux * ad0, entry.z + uz * ad0) do
                ad0 = ad0 + 0.5
            end
            local aIn = 0
            for u = 0, O.ROOT_DEPTH, O.ROOT_STEP do
                if not geo.inside(boundary, entry.x + ux * (ad0 + 0.5 + u), entry.z + uz * (ad0 + 0.5 + u)) then
                    break
                end
                aIn = aIn + 1
            end
            local bestIn = math.floor(best.score / 100 + 1e-6)
            if ad0 <= 3 and aIn >= bestIn then
                nx, nz, d0 = ux, uz, ad0
                -- côté des bandes : perpendiculaire à l'axe, du même sens que le bord
                local ptx, ptz = uz, -ux
                if ptx * tx + ptz * tz < 0 then
                    ptx, ptz = -ptx, -ptz
                end
                tx, tz = ptx, ptz
                if FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : couloirs dans l'axe %s (%.0f deg de la normale au bord)", cand.name, math.deg(math.acos(math.min(1, cosA))))
                end
                break
            elseif FPManeuver ~= nil and FPManeuver.log ~= nil then
                FPManeuver.log("entree arracheuse : axe %s refuse (%.0f deg de la normale, %d m dans le champ pour %d, entree a %.1f m)",
                    cand.name, math.deg(math.acos(math.max(-1, math.min(1, cosA)))), aIn, bestIn, ad0)
            end
        end
    end
    -- [FP-FIN arracheuse-axe-marqueur]
    -- [FP-FIN arracheuse-recul-entree]
    local P0 = { x = entry.x + nx * (d0 + 0.5), z = entry.z + nz * (d0 + 0.5) }
    -- côté des bandes : celui où part le 1er tour, sinon celui où le champ continue
    local function room(sg)
        local k = 0
        for u = 2, O.ROOT_LEN, 2 do
            if geo.inside(boundary, P0.x + tx * sg * u + nx * width, P0.z + tz * sg * u + nz * width) then
                k = k + 1
            end
        end
        return k
    end
    local sg = room(1) >= room(-1) and 1 or -1
    if ringPath ~= nil and #ringPath >= 3 then
        local q0 = select(3, geo.project(ringPath, P0.x, P0.z))
        local q1 = geo.ahead(ringPath, P0.x, P0.z, 2)
        local pref = ((q1.x - q0.x) * tx + (q1.z - q0.z) * tz) >= 0 and 1 or -1
        sg = pref -- [FP arracheuse-axe-marqueur] toujours le sens du 1er tour
    end
    local job = bld.job
    local function blocked(x, z)
        if job ~= nil and job.obstacleAt ~= nil then
            local okCall, what = pcall(job.obstacleAt, x, z, 2)
            return okCall and what ~= nil
        end
        return false
    end
    -- [FP-DEBUT ventor-recul-entree] (24/12, Ventor 4150 champ 56 : coupe 10,2 m devant, arrière 7,5 m derrière,
    -- passage d'entrée de 16 m : le recul qui ramène la coupe au bord mettait l'arrière dans la culture de l'autre champ,
    -- et le recul des bandes butait sur un arbre) corps de la machine, du point de conduite p jusqu'à l'arrière q (dans
    -- le sens du recul) : refusé dès qu'un morceau à plus de ROOT_BODY_OUT m hors du contour est sur un obstacle connu
    -- ou sur un autre champ (champ du jeu ou culture debout)
    local bodyRear = tonumber((bld.vehicle or {}).rear)
    local function otherField(x, z)
        if FPPlanBorder == nil then
            return false
        end
        if FPPlanBorder.fieldAt ~= nil then
            local okF, f = pcall(FPPlanBorder.fieldAt, x, z)
            if okF and f ~= nil then
                return true
            end
        end
        if FPPlanBorder.hasCrop ~= nil then
            local okC, c = pcall(FPPlanBorder.hasCrop, x, z)
            if okC and c == true then
                return true
            end
        end
        return false
    end
    local function bodyBad(p, q)
        if bodyRear == nil or bodyRear <= 0 then
            return false
        end
        local L = math.sqrt((q.x - p.x) ^ 2 + (q.z - p.z) ^ 2)
        local n = math.max(1, math.ceil(L / O.ROOT_BODY_STEP))
        for k = 0, n do
            local x, z = p.x + (q.x - p.x) * k / n, p.z + (q.z - p.z) * k / n
            if not geo.inside(boundary, x, z) and geo.distToPoly(boundary, x, z, true) > O.ROOT_BODY_OUT
                and (blocked(x, z) or otherField(x, z)) then
                return true, x, z
            end
        end
        return false
    end
    local bodyStops = 0
    -- [FP-FIN ventor-recul-entree]
    -- point à la profondeur d (le long de la normale) et au décalage s (le long du bord, côté sg)
    local function at(d, s)
        return { x = P0.x + nx * d + tx * sg * s, z = P0.z + nz * d + tz * sg * s, d = d, s = s } -- [FP arracheuse-entree-droite] s gardé
    end
    -- recul hors du champ par l'entrée : la machine entière revient au passage, et assez loin pour le virage de la
    -- bande la plus près du bord
    local bv = bld.vehicle or {}
    local backOut = 0
    if type(bv.frontMarker) == "number" and type(bv.backMarker) == "number" and (bv.frontMarker + bv.backMarker) / 2 > 0.5 then
        backOut = math.ceil((bv.frontMarker + bv.backMarker) / 2 + d0 + 0.5)
    end
    backOut = math.min(O.FAN_BACK_MAX, math.max(backOut, math.ceil(R - width / 2 + 1)))
    -- [FP-DEBUT arracheuse-entree-droite]
    -- passes : { fwd = points en marche avant, rev = points en marche arrière } ; points { x, z, d }
    local passes = {}
    -- longueur d'un glissement en S d'une largeur sans dépasser le rayon (courbe en cosinus : courbure max h·π²/2L²)
    local sLen = math.max(8, math.ceil(math.pi * math.sqrt(width * R / 2)) + 1)
    local function sCurve(d0, s0, dd, ds, along, n)
        -- along = true : avance le long du bord (s) en glissant de dd en profondeur ; sinon avance en profondeur
        local pts = {}
        for j = 1, n do
            local u = j / n
            local k = (1 - math.cos(math.pi * u)) / 2
            if along then
                pts[#pts + 1] = at(d0 + dd * k, s0 + sLen * u)
            else
                pts[#pts + 1] = at(d0 + sLen * u, s0 + ds * k)
            end
        end
        return pts
    end
    local nS = math.max(4, math.ceil(sLen / O.ROOT_STEP))
    -- 1. deux couloirs droits (s = 0 puis s = une largeur)
    local back2 = math.max(backOut, sLen)
    local function corridor(s, startPts, back)
        local fwd = {}
        for _, p in ipairs(startPts or {}) do
            fwd[#fwd + 1] = p
        end
        if #fwd > 0 then
            -- du bout du S (dans le passage) jusqu'au bord, tout droit
            for u = math.floor(fwd[#fwd].d) + 1, -1 do
                fwd[#fwd + 1] = at(u, s)
            end
        end
        -- [FP-DEBUT arracheuse-entree-cote] partie droite après un S fait dans le champ ; recul droit sur la ligne
        local u0 = #fwd > 0 and math.max(0, math.floor(fwd[#fwd].d) + 1) or 0
        local uEnd = math.max(O.ROOT_DEPTH, u0 + O.ROOT_STRAIGHT_MIN)
        local nIn, lastU = 0, nil
        for u = u0, uEnd, O.ROOT_STEP do
            local p = at(u, s)
            if not geo.inside(boundary, p.x, p.z) then
                break
            end
            fwd[#fwd + 1] = p
            nIn = nIn + 1
            lastU = u
        end
        if nIn < 3 then
            return nil
        end
        local rev = {}
        for u = lastU - O.ROOT_STEP, 0, -O.ROOT_STEP do
            rev[#rev + 1] = at(u, s)
        end
        -- [FP-FIN arracheuse-entree-cote]
        local full = true
        local outU, bodyStop = 0, false -- [FP ventor-recul-entree] m reculés hors du champ, arrêt à cause du corps
        for u = 1, back do
            local p = at(-u, s)
            if blocked(p.x, p.z) then
                full = false
                break
            end
            -- [FP ventor-recul-entree] arrière de la machine sur un autre champ ou un obstacle : recul arrêté ici
            local bad, bx, bz = bodyBad(p, at(-u - (bodyRear or 0), s))
            if bad then
                full = false
                bodyStop = true
                bodyStops = bodyStops + 1
                if FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : recul du couloir arrete a %d m hors du champ : arriere de la machine (%.1f m) sur un autre champ ou un obstacle en (%.1f, %.1f)", u - 1, bodyRear, bx, bz)
                end
                break
            end
            rev[#rev + 1] = p
            outU = u
        end
        return { fwd = fwd, rev = rev, s = s, full = full, outU = outU, bodyStop = bodyStop }
    end
    -- [FP-DEBUT arracheuse-bandes-bord] repère des bandes : le bord que suit le 1er tour (son tracé, dans son sens), ou
    -- le même tracé à rebours pour le côté opposé ; sans tracé du tour : repère des couloirs (comme avant)
    local prefSide = sg
    local ringRev = (ringPath ~= nil and #ringPath >= 3) and geo.reverse(ringPath) or nil
    local function bandFrame(side, off)
        off = off or 4
        if ringRev == nil then
            return { ox = P0.x, oz = P0.z, tx = tx * side, tz = tz * side, nx = nx, nz = nz, off = 0 }
        end
        local path = side == prefSide and ringPath or ringRev
        local a = geo.ahead(path, P0.x, P0.z, off)
        local b = geo.ahead(path, P0.x, P0.z, off + O.ROOT_LEN)
        local h = geo.heading(a, b)
        local btx, btz = math.cos(h), math.sin(h)
        local bnx, bnz = -btz, btx
        if not geo.inside(boundary, a.x + bnx * width, a.z + bnz * width) then
            bnx, bnz = -bnx, -bnz
        end
        return { ox = a.x, oz = a.z, tx = btx, tz = btz, nx = bnx, nz = bnz, off = off }
    end
    -- point à dd m vers l'intérieur du tracé du 1er tour et à s m le long du bord ; d = 1 dans le champ, -1 dehors
    local function bat(Fr, dd, ss)
        local x, z = Fr.ox + Fr.nx * dd + Fr.tx * ss, Fr.oz + Fr.nz * dd + Fr.tz * ss
        return { x = x, z = z, d = geo.inside(boundary, x, z) and 1 or -1, s = ss, dd = dd }
    end
    -- liaison permise : dans le champ, ou dehors (passage) sans obstacle si allowOut ; pose d sur chaque point
    local function pathOk(pts, allowOut)
        for _, p in ipairs(pts) do
            if geo.inside(boundary, p.x, p.z) then
                p.d = 1
            elseif allowOut and not blocked(p.x, p.z) then
                p.d = -1
            else
                return false
            end
        end
        return true
    end
    -- [FP-FIN arracheuse-bandes-bord]
    -- [FP-DEBUT arracheuse-entree-cote] bandes du côté où elles tiennent : les deux côtés essayés, le plus de passes gardé
    -- [FP arracheuse-bandes-bord] couloirs (repère de l'entrée) : 2e couloir du côté sg, sinon de l'autre côté
    local function corridors()
    local c1 = corridor(0, nil, backOut)
    if c1 == nil then
        -- [FP-DEBUT arracheuse-plan-refait]
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse impossible : couloir de moins de 3 points dans le champ depuis (%.1f, %.1f)", P0.x, P0.z)
        end
        -- [FP-FIN arracheuse-plan-refait]
        return nil
    end
    -- le 2e couloir : recul du 1er prolongé dans le passage pour y glisser d'une largeur en S, sans toucher la culture
    local c2 = nil
    do
        -- [FP-DEBUT arracheuse-entree-cote] [FP arracheuse-recul-entree] d'abord : le S d'une largeur se fait en avant,
        -- depuis le bout du recul du 1er couloir, et se finit dans le champ arracheur baissé (jamais de recul en courbe)
        -- [FP ventor-recul-entree] recul du 1er couloir raccourci pour le corps de la machine : le S part de là où il
        -- s'arrête (2e couloir gardé), au lieu d'abandonner le 2e couloir
        local short = c1.bodyStop == true and c1.outU >= O.ROOT_BODY_MIN_BACK
        if c2 == nil and (c1.full == true or short) then
            local f = sCurve(short and -c1.outU or -backOut, 0, 0, width, false, nS)
            for _, p in ipairs(f) do
                if (p.d < 0 and blocked(p.x, p.z)) or (p.d >= 0 and not geo.inside(boundary, p.x, p.z)) then
                    f = nil
                    break
                end
            end
            if f ~= nil then
                c2 = corridor(width, f, backOut)
                if c2 ~= nil and FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : 2e couloir avec son S en avant dans le champ (%d m), recul court dans le passage", sLen)
                end
            end
        end
        -- [FP-FIN arracheuse-entree-cote]
        -- [FP arracheuse-recul-entree] S dans le passage seulement si le S dans le champ ne tient pas
        local okBack = c2 == nil and c1.full == true
        for u = backOut + 1, back2 do
            local p = at(-u, 0)
            if blocked(p.x, p.z) then
                okBack = false
                break
            end
        end
        local sPts = okBack and sCurve(-back2, 0, 0, width, false, nS) or nil
        if sPts ~= nil then
            for _, p in ipairs(sPts) do
                if blocked(p.x, p.z) then
                    sPts = nil
                    break
                end
            end
        end
        if sPts ~= nil then
            for u = backOut + 1, back2 do
                c1.rev[#c1.rev + 1] = at(-u, 0)
            end
            c2 = corridor(width, sPts, backOut)
        end
    end
    return c1, c2
    end
    local function build()
    local passes = {}
    local side = sg -- [FP arracheuse-bandes-bord] côté des bandes (bord du 1er tour ou bord opposé)
    local c1, c2 = corridors()
    if c1 == nil then
        return nil
    end
    if c2 == nil then
        sg = -side
        local e1, e2 = corridors()
        if e1 ~= nil and e2 ~= nil then
            c1, c2 = e1, e2
        else
            sg = side
        end
    end
    passes[#passes + 1] = c1
    if c2 ~= nil then
        passes[#passes + 1] = c2
    elseif FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log("entree arracheuse : 2e couloir impossible ici (passage trop court ou obstacle), un seul couloir")
    end
    local sLine = c2 ~= nil and width or 0 -- ligne du couloir d'où part la 1re bande
    -- [FP-DEBUT arracheuse-bandes-bord] (07/12, 1.6.9.3 champ 56 : bandes perpendiculaires aux couloirs, en biais sur
    -- le bord) 2. bandes PARALLÈLES AU BORD que suit le 1er tour (dans son sens ; l'autre bord si côté opposé), à partir
    -- du rang 2 (le rang 1 = 1er tour) ; liaisons en avant au rayon R (Dubins), recul tout droit sur la bande seulement
    local F = bandFrame(side)
    local nb = O.ROOT_BANDS + 1
    -- [FP-DEBUT arracheuse-bandes-pleines] bandes toujours en travers des couloirs, jamais le long : bord de ce côté
    -- à moins de 45° de l'axe des couloirs (axe du marqueur couché) = pas de bande de ce côté (l'autre côté est essayé)
    if math.abs(F.tx * nx + F.tz * nz) > math.cos(math.rad(O.ROOT_ACROSS_MIN)) then
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse : bord de ce cote a %.0f deg de l'axe des couloirs : bandes le long des couloirs refusees",
                math.deg(math.acos(math.min(1, math.abs(F.tx * nx + F.tz * nz)))))
        end
        nb = 1
    end
    -- [FP-FIN arracheuse-bandes-pleines]
    local bands = 0
    local lastRevEnd = nil -- { dd, s } du bout du dernier recul de bande (repère du bord)
    local bandEnd = nil -- s commun du bout des bandes
    local hT = math.atan2(F.tz, F.tx)
    -- [FP-DEBUT arracheuse-bandes-pleines] bord des couloirs sur la ligne d'une bande : s du bord extérieur des couloirs
    -- (côté des bandes) ; la bande est reculée jusque-là puis refaite en entier, rien de laissé entre couloirs et bande
    local function corridorEdge(Fr, dd, sMax)
        local sC = nil
        for i = 1, #passes do
            for _, p in ipairs(passes[i].band ~= true and passes[i].fwd or {}) do
                local ddx, ddz = p.x - Fr.ox, p.z - Fr.oz
                local pn, ps = ddx * Fr.nx + ddz * Fr.nz, ddx * Fr.tx + ddz * Fr.tz
                if p.d >= 0 and math.abs(pn - dd) <= width / 2 and ps + width / 2 < sMax and (sC == nil or ps + width / 2 > sC) then
                    sC = ps + width / 2
                end
            end
        end
        return sC
    end
    -- [FP-FIN arracheuse-bandes-pleines]
    -- [FP-DEBUT arracheuse-recul-tracteur] (16/12, 1.7.0.6 champ 56 : « fin de recul (plan, tracteur) » puis « outil
    -- suivi à -9,0 m » : en avant le point suivi est l'arracheur, au recul c'est le tracteur, 9 m derrière ; recul fini
    -- tracteur au bord des couloirs = arracheur 9 m plus loin, baissé à 9 m du début, passes de 2 m) points de recul
    -- = tracteur : recul jusqu'à ce que l'ARRACHEUR soit au point voulu (tracteur toolAhead m plus loin en arrière),
    -- dehors permis sans obstacle ; renvoie les points et le s où l'arracheur finit
    local toolAhead = (type(bv.frontMarker) == "number" and bv.frontMarker > 0.5) and bv.frontMarker or 0
    local function revTractor(Fr, dd, sFrom, sTool)
        local rev, sEnd = {}, nil
        local ss = sFrom - O.ROOT_STEP
        while ss > sTool - toolAhead - 0.01 do
            local p = bat(Fr, dd, ss)
            if p.d < 0 and blocked(p.x, p.z) then
                break
            end
            -- [FP ventor-recul-entree] arrière de la machine sur un autre champ ou un obstacle : recul arrêté ici, la
            -- passe suivante repart de là
            local bad, bx, bz = bodyBad(p, bat(Fr, dd, ss - (bodyRear or 0)))
            if bad then
                bodyStops = bodyStops + 1
                if FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : recul de bande arrete : arriere de la machine (%.1f m) sur un autre champ ou un obstacle en (%.1f, %.1f)", bodyRear, bx, bz)
                end
                break
            end
            rev[#rev + 1] = p
            sEnd = ss
            ss = ss - O.ROOT_STEP
        end
        local pEnd = bat(Fr, dd, sTool - toolAhead)
        if sEnd ~= nil and sEnd - (sTool - toolAhead) < O.ROOT_STEP and not (pEnd.d < 0 and blocked(pEnd.x, pEnd.z))
            and not bodyBad(pEnd, bat(Fr, dd, sTool - toolAhead - (bodyRear or 0))) then -- [FP ventor-recul-entree]
            rev[#rev + 1] = pEnd
            sEnd = sTool - toolAhead
        end
        if #rev == 0 then
            rev[1] = bat(Fr, dd, sTool)
            return rev, sTool
        end
        return rev, sEnd + toolAhead
    end
    -- [FP-FIN arracheuse-recul-tracteur]
    for k = 1, nb - 1 do
        local dd = k * width
        local from, hFrom, sFrom, allowOut
        if lastRevEnd == nil then
            -- 1re bande : depuis le passage sur la ligne du 2e couloir, virage en avant jusqu'à la bande
            from = at(-backOut + 1, sLine)
            hFrom = math.atan2(nz, nx)
            sFrom = (from.x - F.ox) * F.tx + (from.z - F.oz) * F.tz
            allowOut = true
        else
            -- repère recalé sur le bord au départ de la bande précédente (bord qui tourne : chaque bande reste droite)
            from = bat(lastRevEnd.F, lastRevEnd.dd, lastRevEnd.s)
            hFrom = math.atan2(lastRevEnd.F.tz, lastRevEnd.F.tx)
            F = bandFrame(side, lastRevEnd.off + (lastRevEnd.sLink or lastRevEnd.s)) -- [FP arracheuse-bandes-pleines] recalé au bout de la liaison, pas au bord des couloirs
            hT = math.atan2(F.tz, F.tx)
            sFrom = (from.x - F.ox) * F.tx + (from.z - F.oz) * F.tz
            allowOut = false
        end
        local link, sA = nil, nil
        for ss = math.max(0, math.floor(sFrom) + 2), math.floor(sFrom) + math.ceil(4 * R), O.ROOT_STEP do
            local q = bat(F, dd, ss)
            if geo.inside(boundary, q.x, q.z) then
                local pts, len = geo.dubins(from, hFrom, q, hT, R, O.ROOT_STEP)
                if pts ~= nil and #pts >= 2 and len <= O.ENTRY_START_K * geo.dist(from, q) + 2 and pathOk(pts, allowOut) then
                    link, sA = pts, ss
                    break
                end
            end
        end
        local fwd = {}
        local n0 = 0 -- [FP arracheuse-bandes-pleines]
        if link ~= nil then
            if lastRevEnd == nil then
                -- du bout du recul du 2e couloir jusqu'au départ du virage : tout droit dans le passage
                fwd[#fwd + 1] = from
            end
            for _, p in ipairs(link) do
                fwd[#fwd + 1] = p
            end
            n0 = #fwd
            -- bandes côte à côte jusqu'au même bout : celui de la dernière bande (S de liaison estimé), ROOT_LEN au moins
            bandEnd = bandEnd or (F.off + math.max(O.ROOT_LEN, sA + 2 * math.sqrt(math.max(0, R * width - width * width / 4)) + 2 + O.ROOT_STRAIGHT_MIN)) -- [FP arracheuse-bandes-pleines] chaque S repart du bord des couloirs
            local sEnd = math.max(bandEnd - F.off, sA + O.ROOT_STRAIGHT_MIN)
            for ss = sA + O.ROOT_STEP, sEnd, O.ROOT_STEP do
                local p = bat(F, dd, ss)
                if not geo.inside(boundary, p.x, p.z) then
                    break
                end
                -- bord qui tourne : la bande droite s'arrête quand elle s'écarte de plus de ROOT_BAND_TOL m de son rang
                if ringRev ~= nil and math.abs(geo.distToPoly(ringPath, p.x, p.z) - dd) > O.ROOT_BAND_TOL then
                    break
                end
                fwd[#fwd + 1] = p
            end
            if #fwd - n0 < 2 then
                link = nil
            end
        end
        if link ~= nil then
            -- [FP-DEBUT arracheuse-bandes-pleines] liaison, recul droit jusqu'au bord des couloirs, bande entière en avant
            -- depuis ce bord, recul droit jusqu'au même bord (départ de la bande suivante)
            local sC = corridorEdge(F, dd, sA - 1)
            if sC ~= nil then
                for ss = sC, sA, O.ROOT_STEP do
                    if not geo.inside(boundary, bat(F, dd, ss).x, bat(F, dd, ss).z) then
                        sC = nil
                        break
                    end
                end
            end
            local sB = sA
            if sC ~= nil then
                -- [FP arracheuse-recul-tracteur] la liaison continue tout droit jusqu'à ce que le tracteur soit aussi
                -- sur la ligne de la bande (arracheur toolAhead + 2 m plus loin), recul du tracteur jusqu'à l'arracheur au
                -- bord des couloirs
                local fwd1 = {}
                for i = 1, n0 do
                    fwd1[i] = fwd[i]
                end
                for i = n0 + 1, #fwd do
                    if fwd[i].s > sA + toolAhead + 2 + 0.01 then
                        break
                    end
                    fwd1[#fwd1 + 1] = fwd[i]
                end
                local rev1, sTool1 = revTractor(F, dd, fwd1[#fwd1].s or sA, sC)
                sC = math.min(sTool1, sA)
                local straight = { bat(F, dd, sC) }
                for ss = sC + O.ROOT_STEP, sA - 0.01, O.ROOT_STEP do
                    straight[#straight + 1] = bat(F, dd, ss)
                end
                for i = n0 + 1, #fwd do
                    straight[#straight + 1] = fwd[i]
                end
                passes[#passes + 1] = { fwd = fwd1, rev = rev1, band = true }
                fwd = straight
                sB = sC
                if FPManeuver ~= nil and FPManeuver.log ~= nil then
                    FPManeuver.log("entree arracheuse : bande %d reculee jusqu'au bord des couloirs (%.1f m) puis faite en entier", k + 1, sA - sC)
                end
            end
            -- [FP-FIN arracheuse-bandes-pleines]
            -- recul tout droit sur la partie droite seulement, jusqu'au bout de la liaison (ou au bord des couloirs)
            local sLast = fwd[#fwd].s
            local rev, sToolB = revTractor(F, dd, sLast, sB) -- [FP arracheuse-recul-tracteur] arracheur fini en sB
            sB = sToolB
            passes[#passes + 1] = { fwd = fwd, rev = rev, band = true }
            lastRevEnd = { dd = dd, s = sB, sLink = sA, F = F, off = F.off }
            bands = bands + 1
        else
            if FPManeuver ~= nil and FPManeuver.log ~= nil then
                FPManeuver.log("entree arracheuse : bande %d (%.1f m du bord) impossible ici, laissee a la fourriere", k + 1, dd + width / 2)
            end
            break -- les bandes suivantes partent du bout de celle-ci : pas de bande sans la précédente
        end
    end
    -- [FP-FIN arracheuse-bandes-bord]
    return { passes = passes, c2 = c2, bands = bands, lastRevEnd = lastRevEnd, score = bands * 2 + (c2 ~= nil and 1 or 0) }
    end
    local pref = sg
    local best = nil
    -- [FP arracheuse-bandes-autre-cote] bandes du côté du 1er tour ; l'autre côté seulement si celui du 1er tour n'a
    -- pas la place pour toutes les bandes (et seulement s'il en tient plus)
    for _, side in ipairs(sideOnly == true and { pref } or { pref, -pref }) do -- [FP script-debut-arracheuse] départ à droite : dessin à droite, à gauche : à gauche
        if side ~= pref and best ~= nil and best.bands >= O.ROOT_BANDS_MIN then -- [FP arracheuse-bandes-pleines] 3 bandes au moins du côté du 1er tour
            break
        end
        sg = side
        local r = build()
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree arracheuse : cote %s (%s) : %s", side == pref and "du 1er tour" or "oppose", side > 0 and "+" or "-",
                r ~= nil and string.format("%d couloir(s), %d bande(s)", r.c2 ~= nil and 2 or 1, r.bands) or "impossible")
        end
        if r ~= nil and (best == nil or r.score > best.score) then
            r.sg = side
            best = r
        end
    end
    if best == nil then
        return false
    end
    -- [FP-DEBUT arracheuse-entree-zone]
    local lanes = nil
    if zone ~= nil and ringPath ~= nil and #ringPath >= 3 then
        zone.mode, zone.join = 2, nil
        local n = math.max(2, math.ceil(O.ROOT_ZONE_W / width - 0.05))
        local F0 = bandFrame(pref)
        zone.angle = math.deg(math.acos(math.max(-1, math.min(1, F0.tx * nx + F0.tz * nz)))) -- arrivée / bord du 1er tour, dans son sens
        sg = 1 -- s signé : + du côté de (tx, tz)
        local spots = O.rootZone(boundary, at, width, n)
        local done = O.rootZoneDone(spots, best.passes, width)
        if best.bands < O.ROOT_BANDS_MIN or done < O.ROOT_ZONE_MIN then
            lanes = O.rootLanes({ boundary = boundary, ringPath = ringPath, at = at, blocked = blocked, bodyBad = bodyBad, width = width, n = n, R = R,
                back = backOut, rear = bodyRear or 0, ahead = (type(bv.frontMarker) == "number" and bv.frontMarker > 0.5) and bv.frontMarker or 0,
                heading = math.atan2(nz, nx), spots = spots, start = zone.start == true })
            local laneDone = lanes ~= nil and O.rootZoneDone(spots, lanes.passes, width) or 0
            if lanes ~= nil and laneDone <= done and (lanes.pts == nil or best.bands >= O.ROOT_BANDS_MIN or laneDone < done - 0.05) then
                lanes = nil -- rien de plus dégagé : comme avant
            end
            if lanes ~= nil then
                zone.mode = (zone.angle < O.ROOT_ACROSS_MIN and lanes.last == true) and 1 or 3
                zone.join, zone.clear = lanes.join, lanes.clear
            end
            if FPManeuver ~= nil and FPManeuver.log ~= nil then
                FPManeuver.log("entree arracheuse : zone de %.1f x %d m : %.0f %% faite avec %d bande(s), bord du 1er tour a %.0f deg de l'arrivee : %s", n * width, O.ROOT_DEPTH,
                    done * 100, best.bands, zone.angle, lanes == nil and "couloirs et bandes gardes" or string.format("%d couloirs (%s), zone %.0f %%, %s", #lanes.passes,
                        table.concat(lanes.order, " "), laneDone * 100, lanes.pts == nil and "pas de depart d'ici vers le 1er tour" or
                        string.format("depart vers le 1er tour a %.0f m du bord, courbe de %.0f m", lanes.from, lanes.len)))
            end
        end
    end
    sg = best.sg
    if lanes ~= nil then
        best = { passes = lanes.passes, c2 = true, bands = 0, sg = pref }
    end
    -- [FP-FIN arracheuse-entree-zone]
    local passes, c2, bands, lastRevEnd = best.passes, best.c2, best.bands, best.lastRevEnd
    -- [FP-FIN arracheuse-entree-cote]
    if bands < 1 and lanes == nil and FPManeuver ~= nil and FPManeuver.log ~= nil then -- [FP arracheuse-entree-zone] couloirs seuls : dit plus haut
        FPManeuver.log("entree arracheuse : aucune bande le long du bord ici (cote trop court), couloirs droits seuls")
    end
    -- 3. points du plan : avance (outil baissé dans le champ, levé au bout), recul droit
    local firstWp = #bld.wps + 1 -- [FP arracheuse-depart-cote-degage]
    for _, ps in ipairs(passes) do
        bld.pass = bld.pass + 1
        bld.pendingReverse = false
        local lowered = false
        for _, p in ipairs(ps.fwd) do
            local inField = p.d >= 0
            local prev = bld:last()
            local wp = bld:point(p.x, p.z, inField and "entry" or "turn", nil)
            -- [FP arracheuse-bande-rebroussement] 1er point fusionné avec le dernier point du recul : il reste en recul
            -- (rebroussement), sinon le morceau qui y mène est conduit en avant vers un point derrière la machine
            if wp ~= prev or wp.reverse ~= true then
                wp.reverse = false
            end
            wp.rootEntry = true -- [FP arracheuse-recul-entree] passe d'entrée d'arracheuse : conduite telle quelle
            if inField and not lowered then
                wp.lower = true
                lowered = true
            end
        end
        if ps.go ~= true then -- [FP arracheuse-entree-zone] dernier couloir qui continue dans le 1er tour : coupe gardée baissée
            bld:last().raise = true
        end
        for _, p in ipairs(ps.rev) do
            local wp = bld:point(p.x, p.z, "turn", { reverse = true })
            wp.reverse = true
            wp.rootEntry = true -- [FP arracheuse-recul-entree]
            if p.d < 0 then
                wp.entryBack = true
            end
        end
    end
    bld.pendingReverse = false
    -- [FP-DEBUT arracheuse-entree-zone] départ du 1er tour : courbe coupe baissée depuis le dernier couloir
    if lanes ~= nil then
        if lanes.pts ~= nil then
            bld.pass = bld.pass + 1
            for k, p in ipairs(lanes.pts) do
                local wp = bld:point(p.x, p.z, "headland", { ring = zone.ring or 1 })
                wp.reverse = false
                wp.rootEntry = true
                if k == 1 then
                    wp.entryStart = true
                    wp.lower = lanes.last ~= true
                end
            end
        end
        return true
    end
    -- [FP-FIN arracheuse-entree-zone]
    if FPManeuver ~= nil and FPManeuver.log ~= nil then
        FPManeuver.log("entree arracheuse : %d couloir(s) droit(s) de %.0f m puis %d bande(s) de %.1f m le long du bord a partir du rang 2, depuis (%.1f, %.1f), recul droit seulement (passage %d m, S %d m), %d recul(s) arretes avant l'arriere de la machine (%s m)",
            c2 ~= nil and 2 or 1, O.ROOT_DEPTH, bands, width, P0.x, P0.z, back2, sLen, bodyStops, tostring(bodyRear)) -- [FP ventor-recul-entree]
    end
    -- [FP-DEBUT arracheuse-depart-cote-degage] (16/12, 1.7.0.6 champ 56 : bandes posées de l'autre côté, le 1er tour
    -- part sur la culture au lieu du côté dégagé) bandes du côté opposé au 1er tour : noté sur le 1er point, le choix
    -- du sens des tours (FieldPlanDirection.better) garde le sens qui part du côté dégagé
    if bands > 0 and sg ~= pref and bld.wps[firstWp] ~= nil then
        bld.wps[firstWp].rootOpposite = true
    end
    -- [FP-FIN arracheuse-depart-cote-degage]
    if ringPath ~= nil then
        if lastRevEnd ~= nil then -- [FP arracheuse-bandes-pleines] des deux côtés : départ du bout du dernier recul (plus de saut jusqu'à l'entrée)
            -- le 1er tour part du bout du dernier recul, cap le long du bord
            return true, bat(lastRevEnd.F, lastRevEnd.dd, lastRevEnd.s), math.atan2(lastRevEnd.F.tz, lastRevEnd.F.tx), -- [FP arracheuse-bandes-bord]
                sg ~= pref and P0 or nil, math.atan2(nz, nx) -- [FP arracheuse-bandes-pleines] côté opposé : repli depuis l'entrée
        end
        return true, P0, math.atan2(nz, nx)
    end
    return true
end
-- [FP-FIN arracheuse-entree-droite]
-- [FP-FIN arracheuse-plan]
