-- ============================================================================================================
-- FarmPilot : FieldPlanDirection.lua
-- Sens des tours de fourrière : Auto (choisi d'après l'arrivée au champ), Horaire ou Anti-horaire.
-- Table globale FPPlanDirection.
-- 18/11/2026
--
-- Règles appliquées :
-- - réglage input.direction = "auto" | "horaire" | "antihoraire" ; sans lui : input.clockwise donné = sens imposé
--   (ancien contrat), sinon Auto ; Auto pour TOUS les outils, goulotte (récolte) et andain (herbe) compris : ils ne
--   bloquent plus le sens, ils ne servent qu'à départager ;
-- - Auto : le générateur assemble le parcours dans les deux sens (même calcul étalé, même budget par image) et garde :
--   1) le départ le plus naturel depuis l'entrée : premier segment de fourrière (sinon premier travail) dans la
--      continuité de la direction d'arrivée, sans manœuvre ni recul au départ, liaison d'entrée la plus courte ;
--   2) à égalité : la fin la plus proche de la sortie (entrée, ou « Finir ici ») ; dernier tour (outils « lignes
--      d'abord ») qui repart vers la sortie dans la direction inverse de l'arrivée ;
--   (moissonneuse à trémie, tant que HARVESTER_PIPE_FIRST : goulotte vers l'extérieur AVANT tout le reste, en Auto
--   seulement ; ensileuse et autres outils : inchangés ; sens imposé par le joueur : respecté, avertissement gardé)
--   3) puis le moins de manœuvres invalides ; 4) puis le sens de l'outil (goulotte vers l'extérieur, andain vers les
--      lignes à faire) ; 5) puis horaire ;
-- - direction d'arrivée : point de la route d'accès avant l'entrée (entry.arrive, lu sur le réseau FarmPilot),
--   sinon « Commencer ici » : de l'entrée vers le point choisi, sinon perpendiculaire au bord, vers l'intérieur
--   (à un coin : la bissectrice) ;
-- - (18/11 soir) route d'accès = celle que le véhicule a VRAIMENT prise : à un embranchement avant l'entrée (chemin
--   à double sens le long du champ, bretelle en Y vers le marqueur), la branche est celle de la route en cours vers
--   le marqueur (fenêtre préparée en route), sinon celle de la route suivie, notée à la fin de chaque route du réseau
--   (noteRoute, ADDrivePathModule:reachedTarget) ; sans l'une ni l'autre : l'ancienne supposition (point le plus
--   loin du contour), dite « supposée » dans les traces. Essai 1.1.4.1 Champ 52 : le chemin longe le bord ouest,
--   l'ARION arrivait du sud (vers le nord), la supposition prenait la branche nord -> anti-horaire au lieu d'horaire ;
--   trace : cap d'arrivée (route), cap réel du tracteur noté à l'arrivée, d'où vient la route et pourquoi ce sens ;
-- - « horaire » = sens horaire vu de dessus sur la carte (intérieur du champ à DROITE du véhicule) = clockwise du
--   générateur (aire signée positive dans le repère x, z) ;
-- - récolte : sens qui met la goulotte côté culture = dit dans le plan (plan.direction.pipeToCrop, avertissement,
--   points de fourrière marqués pipeCrop ; ensileuse : benne derrière sur ces tours, FieldPlanUnloadSide.lua) ;
--   rien ne change dans la conduite des bennes de la moissonneuse ;
-- - andain posé vers l'extérieur (sens retenu contraire à l'andaineur) : dit dans les traces et les avertissements ;
-- - PUR CALCUL pour le choix (aucun appel au jeu) ; seule FPPlanDirection.arrivalOf lit le réseau de routes ;
-- - traces privées « [FP-Plan] ».
--
-- Branché par : FieldPlanGenerator.lua (prepare : sens ; run : deux sens assemblés puis le choix ; empreinte),
-- FieldPlanPreview.lua (findEntry : entry.arrive, une ligne), FieldPlanWindow.lua (ligne « Sens des tours »),
-- DrivePathModule.lua (reachedTarget : noteRoute, une ligne).
-- Chargé par register.lua avec les fichiers FieldPlan.
-- ============================================================================================================

FPPlanDirection = {}
local D = FPPlanDirection

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
D.AUTO = "auto"
D.CW = "horaire"
D.CCW = "antihoraire"
D.ANGLE_WEIGHT = 0.5      -- m de liaison comptés par degré d'écart entre l'arrivée et le premier segment
D.START_LOOK = 15         -- m de parcours lus pour la direction du premier (ou du dernier) segment
D.MANEUVER_LOOK = 30      -- m au début du travail où une manœuvre ou un recul compte
D.MANEUVER_PENALTY = 100  -- m comptés pour une manœuvre ou un recul au départ
D.TIE = 10                -- m : en dessous de cet écart, deux sens sont à égalité
D.NORMAL_SPAN = 5         -- m de contour de part et d'autre de l'entrée pour la perpendiculaire au bord
D.START_MIN = 5           -- m : « Commencer ici » plus près que ça de l'entrée = direction d'arrivée habituelle
D.ARRIVE_BACK = 15        -- m de route d'accès remontés avant l'entrée (jeu)
D.ROUTE_BACK = 80         -- m de route gardés avant l'arrivée (noteRoute) : la branche prise aux embranchements
D.NOTED_RANGE = 40        -- m : la route notée à l'arrivée vaut tant que le véhicule est à moins que ça de là où il est arrivé
D.ROUTE_NEAR = 3          -- m : un point du réseau à moins que ça de la route du véhicule est sur sa route
D.HARVESTER_PIPE_FIRST = false -- moissonneuse : goulotte vers l'extérieur en premier critère ; (18/11) false : la vidange du 1er tour est prise en charge (poche, FieldWorkTaskPocket.lua), le sens suit l'arrivée

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function G()
    return FPPlanGeometry
end

local function log(fmt, ...)
    if FPPlan ~= nil and FPPlan.log ~= nil then
        FPPlan.log(fmt, ...)
    elseif ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end

local function unit(dx, dz)
    local L = math.sqrt(dx * dx + dz * dz)
    if L < 1e-6 then
        return nil
    end
    return dx / L, dz / L
end

-- angle (degrés, 0..180) entre deux directions unitaires
local function angleDeg(ax, az, bx, bz)
    local c = math.max(-1, math.min(1, ax * bx + az * bz))
    return math.deg(math.acos(c))
end

-- cap (degrés, 0 = nord = -z, 90 = est = +x) et son texte « 352° (nord) »
local CAP_NAMES = { "nord", "nord-est", "est", "sud-est", "sud", "sud-ouest", "ouest", "nord-ouest" }
function D.cap(dx, dz)
    return math.deg(math.atan2(dx, -dz)) % 360
end

function D.capText(dx, dz)
    if dx == nil or dz == nil then
        return "?"
    end
    local c = D.cap(dx, dz)
    return string.format("%.0f° (%s)", c, CAP_NAMES[math.floor((c + 22.5) / 45) % 8 + 1])
end

function D.name(clockwise)
    return clockwise and D.CW or D.CCW
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglage
-- ------------------------------------------------------------------------------------------------------------
-- "auto" | "horaire" | "antihoraire"
function D.mode(input)
    local m = input ~= nil and input.direction or nil
    if m == D.AUTO or m == D.CW or m == D.CCW then
        return m
    end
    if input ~= nil and input.clockwise ~= nil then
        return input.clockwise ~= false and D.CW or D.CCW
    end
    return D.AUTO
end

-- texte de l'empreinte : sens imposé (« true » / « false » comme avant) ou « auto » + route d'accès
function D.hashText(input)
    local m = D.mode(input)
    if m ~= D.AUTO then
        return tostring(m == D.CW)
    end
    local a = input ~= nil and type(input.entry) == "table" and input.entry.arrive or nil
    if type(a) == "table" and tonumber(a.x) ~= nil and tonumber(a.z) ~= nil then
        return string.format("auto:%.2f,%.2f", a.x, a.z)
    end
    return "auto"
end

-- sens préféré par l'outil (goulotte vers l'extérieur, andain vers l'intérieur), ou nil
function D.toolPreference(input)
    -- (22/11) le sens de goulotte ne vaut que pour la moissonneuse et les récolteuses : l'ensileuse a
    -- une goulotte orientable des deux côtés, aucun sens préféré (pas de « goulotte côté culture », ni d'avertissement,
    -- ni de benne derrière sur tous les tours ; 1er tour : benne derrière comme avant, FieldPlanUnloadSide.lua)
    if input ~= nil and input.chopper == true then
        return nil, nil
    end
    if FPPlanHarvest ~= nil and FPPlanHarvest.side(input) ~= nil then
        return FPPlanHarvest.clockwise({ pipeSide = FPPlanHarvest.side(input) }), "goulotte"
    end
    local side = FPPlanGrass ~= nil and FPPlanGrass.side(input ~= nil and input.windrowSide or nil) or nil
    if side ~= nil then
        return FPPlanGrass.clockwise(side), "andain"
    end
    return nil, nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Direction d'arrivée
-- ------------------------------------------------------------------------------------------------------------
-- perpendiculaire au bord sous le point p (vers l'intérieur) : corde entre les points du contour à ±NORMAL_SPAN
function D.inwardNormal(boundary, p)
    local geo = G()
    local a = geo.ahead(boundary, p.x, p.z, -D.NORMAL_SPAN)
    local b = geo.ahead(boundary, p.x, p.z, D.NORMAL_SPAN)
    local tx, tz = unit(b.x - a.x, b.z - a.z)
    if tx == nil then
        return nil
    end
    local nx, nz = -tz, tx
    local mx, mz = (a.x + b.x) / 2, (a.z + b.z) / 2
    -- côté intérieur : celui où le milieu de la corde décalé de 1 m (ou le point lui-même) reste dans le champ
    local inA = geo.inside(boundary, p.x + nx, p.z + nz) or geo.inside(boundary, mx + nx, mz + nz)
    local inB = geo.inside(boundary, p.x - nx, p.z - nz) or geo.inside(boundary, mx - nx, mz - nz)
    if inB and not inA then
        nx, nz = -nx, -nz
    end
    return nx, nz
end

-- direction d'arrivée (unitaire) au champ et sa source (texte des traces)
-- entry = entrée ramenée sur le contour ; raw = entrée donnée (avec arrive) ; startPoint = « Commencer ici »
function D.arrival(boundary, entry, raw, startPoint)
    if startPoint ~= nil and G().dist(entry, startPoint) > D.START_MIN then
        local x, z = unit(startPoint.x - entry.x, startPoint.z - entry.z)
        if x ~= nil then
            return x, z, "vers le point de départ"
        end
    end
    local a = type(raw) == "table" and raw.arrive or nil
    if type(a) == "table" and tonumber(a.x) ~= nil and tonumber(a.z) ~= nil then
        local x, z = unit(raw.x - a.x, raw.z - a.z)
        if x ~= nil then
            return x, z, type(a.via) == "string" and ("route d'accès, " .. a.via) or "route d'accès"
        end
    end
    local x, z = D.inwardNormal(boundary, entry)
    if x ~= nil then
        return x, z, "perpendiculaire au bord"
    end
    return 0, -1, "inconnue"
end

-- ------------------------------------------------------------------------------------------------------------
-- Note d'un parcours
-- ------------------------------------------------------------------------------------------------------------
local function isWork(w)
    return w.kind ~= "link" and w.kind ~= "turn"
end

-- direction moyenne du parcours sur START_LOOK m à partir du point i (step = +1 en avant, -1 en arrière)
local function directionFrom(wps, i, step)
    local geo = G()
    local p = wps[i]
    local k, len = i, 0
    local q = p
    while wps[k + step] ~= nil and len < D.START_LOOK do
        len = len + geo.dist(wps[k], wps[k + step])
        k = k + step
        q = wps[k]
    end
    if step > 0 then
        return unit(q.x - p.x, q.z - p.z)
    end
    return unit(p.x - q.x, p.z - q.z)
end

-- départ d'un véhicule : coût en mètres (liaison + écart d'angle + manœuvre au départ) et détails
-- (22/11) chopper = true : ensileuse, le coin au départ n'est pas pénalisé (elle sait le faire ; champ 27 :
-- anti-horaire dans la continuité de la marche, écart 18°, perdait contre l'horaire, écart 80°, à cause de ce coin)
function D.startCost(wps, origin, ax, az, headlandFirst, chopper)
    local geo = G()
    local s = nil
    if headlandFirst then
        for i, w in ipairs(wps) do
            if w.kind == "headland" and w.ring ~= nil then
                s = i
                break
            end
        end
    end
    if s == nil then
        for i, w in ipairs(wps) do
            if isWork(w) then
                s = i
                break
            end
        end
    end
    if s == nil then
        return 0, { link = 0, angle = 0, maneuver = false }
    end
    local link = origin ~= nil and geo.dist(origin, wps[1]) or 0
    for i = 2, s do
        link = link + geo.dist(wps[i - 1], wps[i])
    end
    local fx, fz = directionFrom(wps, s, 1)
    local ang = fx ~= nil and angleDeg(ax, az, fx, fz) or 0
    local maneuver = false
    local len = 0
    local k = s
    while wps[k] ~= nil and len <= D.MANEUVER_LOOK do
        local w = wps[k]
        if k > s and (w.kind == "turn" or w.reverse == true or w.maneuver ~= nil) then
            maneuver = true
            break
        end
        if wps[k + 1] ~= nil then
            len = len + geo.dist(w, wps[k + 1])
        end
        k = k + 1
    end
    local cost = link + D.ANGLE_WEIGHT * ang + ((maneuver and chopper ~= true) and D.MANEUVER_PENALTY or 0)
    return cost, { link = link, angle = ang, maneuver = maneuver }
end

-- fin d'un véhicule : distance à la sortie (ou « Finir ici ») ; dernier tour de fourrière vers l'entrée : écart entre
-- le dernier segment et la sortie (inverse de l'arrivée)
function D.finishCost(wps, target, exitX, exitZ)
    local geo = G()
    local e = nil
    for i = #wps, 1, -1 do
        if isWork(wps[i]) then
            e = i
            break
        end
    end
    if e == nil or target == nil then
        return 0, { dist = 0, angle = 0 }
    end
    local dist = geo.dist(wps[e], target)
    local ang = 0
    local w = wps[e]
    if exitX ~= nil and (w.kind == "headland" or w.kind == "exit") then
        local fx, fz = directionFrom(wps, e, -1)
        if fx ~= nil then
            ang = angleDeg(exitX, exitZ, fx, fz)
        end
    end
    return dist + D.ANGLE_WEIGHT * ang, { dist = dist, angle = ang }
end

-- récolte, 1er tour commencé à l'entrée (FieldPlanOrder.lua, O.entryStart) : mètres de tour entre le départ et le
-- premier coin à manœuvrer ; nil si le tour ne part pas de l'entrée
D.ENTRY_CORNER_NEAR = 50 -- m : coin « voisin de l'entrée » en dessous
function D.firstCornerAfterEntry(wps)
    local i0 = nil
    for i, w in ipairs(wps or {}) do
        if w.entryStart then
            i0 = i
            break
        end
    end
    if i0 == nil then
        return nil
    end
    local d = 0
    for i = i0 + 1, #wps do
        local a, b = wps[i - 1], wps[i]
        if b.maneuver ~= nil or b.reverse == true or b.invalid then
            return d
        end
        d = d + math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        if d > 4 * D.ENTRY_CORNER_NEAR then
            break
        end
    end
    return d
end

-- note d'un sens : ctx = { origin, ax, az, target, exitX, exitZ, headlandFirst, preferred } ; list = { {wps, maneuvers} }
function D.score(ctx, clockwise, list)
    local sc = { clockwise = clockwise, start = 0, finish = 0, invalid = 0, link = 0, angle = 0, maneuver = false }
    for i, v in ipairs(list) do
        local c, det = D.startCost(v.wps, ctx.origin, ctx.ax, ctx.az, ctx.headlandFirst, ctx.chopper)
        sc.start = sc.start + c
        if i == 1 then
            sc.link, sc.angle, sc.maneuver = det.link, det.angle, det.maneuver
        end
        local f, fd = D.finishCost(v.wps, ctx.target, ctx.exitX, ctx.exitZ)
        sc.finish = sc.finish + f
        if i == 1 then
            sc.endDist, sc.endAngle = fd.dist, fd.angle
        end
        sc.invalid = sc.invalid + (v.maneuvers ~= nil and v.maneuvers.invalid or 0)
        if i == 1 then
            sc.firstCorner = D.firstCornerAfterEntry(v.wps)
        end
    end
    sc.preferred = ctx.preferred == nil or ctx.preferred == clockwise
    -- [FP arracheuse-depart-cote-degage] entrée d'arracheuse dont les bandes sont de l'autre côté que le 1er tour
    sc.rootOpposite = false
    for _, v in ipairs(list) do
        for k = 1, math.min(#(v.wps or {}), 20) do
            if v.wps[k].rootOpposite == true then
                sc.rootOpposite = true
                break
            end
        end
    end
    return sc
end

-- true si a est meilleur que b, et le critère qui a tranché ; pipeFirst = moissonneuse, goulotte d'abord
function D.better(a, b, pipeFirst)
    if pipeFirst and a.preferred ~= b.preferred then
        return a.preferred, "goulotte vers l'extérieur (moissonneuse)"
    end
    -- [FP-DEBUT arracheuse-depart-cote-degage] arracheuse : le 1er tour part du côté dégagé par les passes d'entrée
    if a.rootOpposite ~= b.rootOpposite then
        return b.rootOpposite, "arracheuse : 1er tour du côté dégagé par les passes d'entrée"
    end
    -- [FP-FIN arracheuse-depart-cote-degage]
    if a.firstCorner ~= nil and b.firstCorner ~= nil then
        -- 1er tour commencé à l'entrée dans les deux sens : l'arrivée ne compte plus (la machine nettoie d'abord
        -- l'entrée). Le tour s'éloigne du coin voisin de l'entrée (fait à la fin du tour), puis le sens qui a le moins
        -- de manœuvres invalides.
        local na, nb = a.firstCorner < D.ENTRY_CORNER_NEAR, b.firstCorner < D.ENTRY_CORNER_NEAR
        if na ~= nb then
            return nb, "coin voisin de l'entrée laissé pour la fin du tour"
        end
        if a.invalid ~= b.invalid then
            return a.invalid < b.invalid, "manœuvres invalides"
        end
        if na and nb and math.abs(a.firstCorner - b.firstCorner) > 1 then
            return a.firstCorner > b.firstCorner, "coin le plus loin de l'entrée"
        end
    end
    if math.abs(a.start - b.start) > D.TIE then
        return a.start < b.start, "départ"
    end
    if math.abs(a.finish - b.finish) > D.TIE then
        return a.finish < b.finish, "fin"
    end
    if a.invalid ~= b.invalid then
        return a.invalid < b.invalid, "manœuvres invalides"
    end
    if a.preferred ~= b.preferred then
        return a.preferred, "sens de l'outil"
    end
    -- (22/11, champ 27, Big X : « le plan est à l'envers, l'entrée du champ n'est pas dans le bon sens » ; horaire 13
    -- contre antihoraire 7, à égalité sous D.TIE, horaire gardé par défaut) tout le reste à égalité : le meilleur départ
    -- depuis l'entrée gagne quand même
    if a.start ~= b.start then
        return a.start < b.start, "départ (écart serré)"
    end
    return a.clockwise, "horaire par défaut"
end

-- choix entre les deux sens ; renvoie le meilleur, l'autre, le critère
function D.choose(scoreCw, scoreCcw, ctx)
    local cwBetter, why = D.better(scoreCw, scoreCcw, ctx ~= nil and ctx.pipeFirst == true)
    if cwBetter then
        return scoreCw, scoreCcw, why
    end
    return scoreCcw, scoreCw, why
end

function D.scoreText(s)
    return string.format("%s : départ %.0f (liaison %.0f m, écart %.0f°%s), fin %.0f, %d invalide(s)", D.name(s.clockwise), s.start,
        s.link or 0, s.angle or 0, s.maneuver and ", manœuvre au départ" or "", s.finish, s.invalid)
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales : contexte, bilan du sens retenu
-- ------------------------------------------------------------------------------------------------------------
-- contexte de la note ; d = données préparées du générateur ; input = entrée d'origine
function D.context(d, input)
    local ax, az, from = D.arrival(d.boundary, d.entry, input.entry, d.startPoint)
    local a = type(input.entry) == "table" and input.entry.arrive or nil
    local vcap = type(a) == "table" and tonumber(a.capX) ~= nil and tonumber(a.capZ) ~= nil and D.capText(a.capX, a.capZ) or nil
    local target = d.endPoint or d.entry
    local exitX, exitZ = nil, nil
    if d.endPoint == nil then
        exitX, exitZ = -ax, -az
    end
    local pref, prefWhy = D.toolPreference(input)
    -- moissonneuse à trémie (goulotte, pas l'ensileuse) : goulotte vers l'extérieur en premier
    local pipeFirst = D.HARVESTER_PIPE_FIRST == true and prefWhy == "goulotte" and input.chopper ~= true
    return { pipeFirst = pipeFirst, origin = d.startPoint or d.entry, ax = ax, az = az, from = from, target = target, exitX = exitX, exitZ = exitZ,
        headlandFirst = d.headlandFirst, chopper = input.chopper == true, preferred = pref, preferredWhy = prefWhy, vehicleCap = vcap }
end

-- bilan posé sur le plan (plan.direction) et dit dans les traces / avertissements
function D.summary(mode, clockwise, input, warnings, chosen, other, why, ctx)
    local info = { mode = mode, clockwise = clockwise, name = D.name(clockwise) }
    if chosen ~= nil then
        info.reason = why
        info.arrival = ctx ~= nil and ctx.from or nil
        log("sens des tours AUTO : %s retenu (%s ; arrivée %s) ; %s ; %s", info.name, tostring(why),
            ctx ~= nil and tostring(ctx.from) or "?", D.scoreText(chosen), D.scoreText(other))
        if ctx ~= nil then
            info.arrivalCap = D.cap(ctx.ax, ctx.az)
            -- (18/11 soir) cap d'arrivée et pourquoi ce sens, en clair
            log("sens des tours AUTO : cap d'arrivée %s (%s)%s ; %s : premier tour %s (écart %.0f°, %s), %s : écart %.0f°%s",
                D.capText(ctx.ax, ctx.az), tostring(ctx.from), ctx.vehicleCap ~= nil and (", cap du tracteur à l'arrivée " .. ctx.vehicleCap) or "",
                info.name, why == "départ" and "dans la continuité de la marche" or ("départagé par : " .. tostring(why)), chosen.angle or 0,
                clockwise and "intérieur à droite" or "intérieur à gauche", D.name(other.clockwise), other.angle or 0,
                (other.angle or 0) > 90 and " (demi-tour à l'entrée)" or "")
        end
    else
        log("sens des tours imposé : %s", info.name)
    end
    local pref, prefWhy = D.toolPreference(input)
    if pref ~= nil and pref ~= clockwise then
        if prefWhy == "goulotte" then
            info.pipeToCrop = true
            warnings[#warnings + 1] = string.format("sens %s : goulotte côté culture sur les tours de fourrière", info.name)
            log("sens %s : goulotte côté culture sur les tours de fourrière (pas de benne à côté sur ces tours)", info.name)
        else
            info.windrowOut = true
            warnings[#warnings + 1] = string.format("sens %s : andain posé vers l'extérieur sur les tours de fourrière", info.name)
            log("sens %s : andain posé vers l'extérieur sur les tours de fourrière (pas du côté des lignes à faire)", info.name)
        end
    elseif pref ~= nil then
        log("sens %s : %s du bon côté (%s)", info.name, prefWhy, prefWhy == "goulotte" and "vers le déjà récolté" or "vers les lignes à faire")
    end
    return info
end

-- moissonneuse, récolteuses : points de fourrière où la goulotte donne sur la culture (pipeCrop = true) ; aucune
-- autre donnée du point ne change (conduite des bennes inchangée)
function D.markPipeCrop(wps)
    local n = 0
    for _, w in ipairs(wps or {}) do
        if w.kind == "headland" and w.ring ~= nil and w.maneuver == nil then
            w.pipeCrop = true
            n = n + 1
        end
    end
    return n
end

-- ------------------------------------------------------------------------------------------------------------
-- Jeu : route d'accès avant l'entrée (réseau de routes FarmPilot)
-- ------------------------------------------------------------------------------------------------------------
-- cap du véhicule (x, z unitaires) et sa position ; nil hors jeu
local function vehiclePose(vehicle)
    local node = vehicle ~= nil and vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node or nil
    if node == nil or getWorldTranslation == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(node)
    local dx, dz = nil, nil
    if localDirectionToWorld ~= nil then
        local rx, _, rz = localDirectionToWorld(node, 0, 0, 1)
        dx, dz = unit(rx, rz)
    end
    return x, z, dx, dz
end

-- points de la route (x, z, numéro du réseau s'il y en a un), sur ROUTE_BACK m avant l'indice k (compris), dans l'ordre
-- (une route lissée a des points sans numéro dans les courbes : la position compte, pas seulement le numéro)
local function routeTail(wps, k)
    local pts, len = {}, 0
    local i = k
    while i >= 1 and wps[i] ~= nil and len <= D.ROUTE_BACK do
        if wps[i].x ~= nil and wps[i].z ~= nil then
            table.insert(pts, 1, { x = wps[i].x, z = wps[i].z, id = wps[i].id })
        end
        if i > 1 and wps[i - 1] ~= nil and wps[i - 1].x ~= nil and wps[i].x ~= nil then
            len = len + math.sqrt((wps[i].x - wps[i - 1].x) ^ 2 + (wps[i].z - wps[i - 1].z) ^ 2)
        end
        i = i - 1
    end
    return pts
end

-- indice du point wp dans la route (le dernier : par son numéro, sinon dernier point de la route à moins de
-- ROUTE_NEAR m de lui), ou nil
local function indexOf(wps, wp)
    for i = #wps, 1, -1 do
        if wps[i] ~= nil and wps[i].id == wp.id then
            return i
        end
    end
    local last = wps[#wps]
    if last ~= nil and last.x ~= nil and math.sqrt((last.x - wp.x) ^ 2 + (last.z - wp.z) ^ 2) <= D.ROUTE_NEAR then
        return #wps
    end
    return nil
end

-- distance du point p à la ligne des points de la route (numéro identique : 0)
local function routeDist(pts, p)
    local best = math.huge
    for i, a in ipairs(pts) do
        if a.id ~= nil and a.id == p.id then
            return 0
        end
        local b = pts[i + 1]
        if b ~= nil then
            local dx, dz = b.x - a.x, b.z - a.z
            local l2 = dx * dx + dz * dz
            local t = l2 > 1e-9 and math.max(0, math.min(1, ((p.x - a.x) * dx + (p.z - a.z) * dz) / l2)) or 0
            best = math.min(best, math.sqrt((a.x + t * dx - p.x) ^ 2 + (a.z + t * dz - p.z) ^ 2))
        else
            best = math.min(best, math.sqrt((a.x - p.x) ^ 2 + (a.z - p.z) ^ 2))
        end
    end
    return best
end

-- Hook ADDrivePathModule:reachedTarget : la fin de la route du réseau qui vient d'être suivie (points avant
-- l'arrivée, cap réel du véhicule, où il est), pour la direction d'arrivée au champ
function D.noteRoute(vehicle, wps)
    if vehicle == nil or vehicle.ad == nil then
        return
    end
    if type(wps) ~= "table" or #wps < 2 or wps[#wps].id == nil then
        vehicle.ad.fpArrivalRoute = nil -- fin de route hors réseau (recherche de chemin)
        return
    end
    local x, z, dx, dz = vehiclePose(vehicle)
    vehicle.ad.fpArrivalRoute = { pts = routeTail(wps, #wps), x = x, z = z, capX = dx, capZ = dz }
end

-- route du véhicule qui mène au point wp : { pts, from = texte, capX, capZ } ou nil
-- 1) route en cours qui passe par wp (fenêtre ouverte en route) ; 2) route suivie notée à l'arrivée, le véhicule
-- encore près de là où il est arrivé
function D.routeHint(vehicle, wp)
    local ad = vehicle ~= nil and vehicle.ad or nil
    if ad == nil or wp == nil then
        return nil
    end
    local dpm = ad.drivePathModule
    local wps = dpm ~= nil and dpm.wayPoints or nil
    if type(wps) == "table" and #wps >= 2 then
        local k = indexOf(wps, wp)
        if k ~= nil and k > 1 then
            return { pts = routeTail(wps, k), from = "route en cours du véhicule" }
        end
    end
    local r = ad.fpArrivalRoute
    if type(r) == "table" and type(r.pts) == "table" and #r.pts >= 2 then
        local k = indexOf(r.pts, wp)
        local x, z = vehiclePose(vehicle)
        local near = x == nil or r.x == nil or math.sqrt((x - r.x) ^ 2 + (z - r.z) ^ 2) <= D.NOTED_RANGE
        if k ~= nil and k > 1 and near then
            return { pts = routeTail(r.pts, k), from = "route suivie par le véhicule", capX = r.capX, capZ = r.capZ }
        end
    end
    return nil
end

-- point de la route ~ARRIVE_BACK m avant le point d'entrée wpId (en remontant les points qui y mènent, du côté
-- hors du champ), ou nil ; vehicle (facultatif) : aux embranchements, la branche de la route prise par le véhicule
-- (D.routeHint) ; sans elle : hors du champ d'abord, puis le plus loin du contour (supposition)
function D.arrivalOf(wpId, boundary, vehicle, back) -- [FP arracheuse-axe-marqueur] back : m remontés (défaut ARRIVE_BACK)
    if ADGraphManager == nil or ADGraphManager.getWayPointById == nil or wpId == nil then
        return nil
    end
    local wp = ADGraphManager:getWayPointById(wpId)
    if wp == nil then
        return nil
    end
    local geo = G()
    local hint = vehicle ~= nil and D.routeHint(vehicle, wp) or nil
    local cur, prevId, total, guard = wp, nil, 0, 0
    local branches, guessed = 0, false
    while total < (tonumber(back) or D.ARRIVE_BACK) and guard < 30 do
        guard = guard + 1
        local best, bestKey = nil, nil
        local count = 0
        for _, id in ipairs(cur.incoming or {}) do
            local p = id ~= prevId and id ~= cur.id and ADGraphManager:getWayPointById(id) or nil
            if p ~= nil then
                -- route prise par le véhicule d'abord (la plus proche de sa route), puis hors du champ, puis le plus
                -- loin du contour, puis le plus petit numéro (stable)
                count = count + 1
                local rd = hint ~= nil and routeDist(hint.pts, p) or math.huge
                local key = {
                    rd <= D.ROUTE_NEAR and 1 or 0,
                    rd <= D.ROUTE_NEAR and -rd or 0,
                    (boundary == nil or geo == nil or not geo.inside(boundary, p.x, p.z)) and 1 or 0,
                    (boundary ~= nil and geo ~= nil) and geo.distToPoly(boundary, p.x, p.z, true) or 0,
                    -id,
                }
                local better = best == nil
                if not better then
                    for n = 1, #key do
                        if math.abs(key[n] - bestKey[n]) > 1e-6 then
                            better = key[n] > bestKey[n]
                            break
                        end
                    end
                end
                if better then
                    best, bestKey = p, key
                end
            end
        end
        if best == nil then
            break
        end
        if count > 1 then
            branches = branches + 1
            guessed = guessed or bestKey[1] == 0
        end
        total = total + math.sqrt((best.x - cur.x) ^ 2 + (best.z - cur.z) ^ 2)
        prevId = cur.id
        cur = best
    end
    if cur == wp or total < 1 then
        return nil
    end
    local via = hint ~= nil and hint.from or nil
    if guessed then
        via = "branche supposée à un embranchement (route du véhicule inconnue)"
    end
    log("route d'accès au point %s : %s, cap d'arrivée %s, %d embranchement(s)%s", tostring(wpId),
        via or "sans embranchement", D.capText(wp.x - cur.x, wp.z - cur.z), branches,
        hint ~= nil and hint.capX ~= nil and (", cap du tracteur à l'arrivée " .. D.capText(hint.capX, hint.capZ)) or "")
    return { x = cur.x, z = cur.z, via = via, capX = hint ~= nil and hint.capX or nil, capZ = hint ~= nil and hint.capZ or nil }
end

return D
