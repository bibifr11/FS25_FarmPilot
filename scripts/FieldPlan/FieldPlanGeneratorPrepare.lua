-- [morceau] Prepare : préparation des données et plans déjà calculés. Suite de FieldPlanGenerator.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FPPlan = nil end -- [morceau]
local fpp = FarmPilotParts.FieldPlanGenerator -- [morceau]

local function num(x)
    return string.format("%.2f", x or 0)
end

local function hitchText(h)
    if type(h) ~= "table" then
        return "-"
    end
    local t = tostring(h.kind) .. ":" .. num(h.h) .. ":" .. num(h.L)
    if type(h.bodyWidth) == "number" then
        t = t .. ":b" .. num(h.bodyWidth) -- (17/11) encombrement d'une machine étroite (épandeur à disques)
    end
    return t
end

-- [FP plan-dans-le-champ] entrée q posée sur le contour redressé : avancée vers l'intérieur jusqu'à être dans le
-- contour lu aussi (dents de scie redressées : jusqu'à 40 cm d'écart)
FPPlan.ENTRY_IN_MAX = 1.5 -- m au plus
function FPPlan.entryInside(boundary, raw, q)
    local geo = FPPlanGeometry
    if geo.inside(raw, q.x, q.z) or geo.distToPoly(raw, q.x, q.z, true) <= geo.INSIDE_TOL then
        return q
    end
    for r = 0.1, FPPlan.ENTRY_IN_MAX, 0.1 do
        for k = 0, 15 do
            local a = k * math.pi / 8
            local p = { x = q.x + r * math.cos(a), z = q.z + r * math.sin(a) }
            if geo.inside(raw, p.x, p.z) and geo.inside(boundary, p.x, p.z) then
                return p
            end
        end
    end
    return q
end

function FPPlan.hashInput(input)
    local parts = { "v" .. FPPlan.VERSION }
    local function add(s)
        parts[#parts + 1] = s
    end
    -- (01/12) vigne dans le contour : plan de vigne (FieldPlanVines.lua) ; rien d'ajouté sans elle
    if FPPlanVines ~= nil then
        FPPlanVines.attach(input)
        if input.vine ~= nil then
            add("vigne2" .. FPPlanVines.hashText(input.vine)) -- (01/12) 2 : bouts de rangs courts, tracteur à sa largeur
            -- (02/12) outil traîné : demi-tours en avant, autre ordre des couloirs (FieldPlanVines.orderCore loose)
            local v1 = type(input.vehicles) == "table" and input.vehicles[1] or nil
            local h1 = type(v1) == "table" and v1.hitch or input.hitch
            if type(h1) == "table" and h1.kind ~= "porte" then
                add("T")
            end
        end
    end
    add("b")
    for _, p in ipairs(input.boundary or {}) do
        add(num(p.x) .. "," .. num(p.z))
    end
    for k, isl in ipairs(input.islands or {}) do
        add("i" .. k)
        for _, p in ipairs(isl) do
            add(num(p.x) .. "," .. num(p.z))
        end
    end
    add("e" .. (input.entry and (num(input.entry.x) .. "," .. num(input.entry.z)) or "-"))
    add("h" .. tostring(input.headlandCount or 0))
    add("f" .. tostring(input.headlandFirst == true))
    add("x" .. tostring(input.finishAtEntry == true))
    if type(input.finish) == "table" and tonumber(input.finish.x) ~= nil then
        add("F" .. num(input.finish.x) .. "," .. num(input.finish.z)) -- (17/11) fin choisie (rien d'ajouté sans elle)
    end
    if type(input.start) == "table" and tonumber(input.start.x) ~= nil then
        add("S" .. num(input.start.x) .. "," .. num(input.start.z)) -- (17/11) départ choisi (rien d'ajouté sans lui)
    end
    add("s" .. tostring(input.entrySquare == true))
    if input.chopper == true then
        add("E") -- (18/11) ensileuse : coins à elle (FieldPlanChopperCorner.lua) ; rien d'ajouté sans elle
    end
    if input.harvest == true then
        add("H") -- (17/11) récolte déclarée
    end
    add("a" .. (input.angle ~= nil and num(input.angle) or "auto"))
    add("r" .. num(input.turnRadius))
    if input.cornerRadius ~= nil then add("k" .. num(input.cornerRadius)) end -- (28/11) rayon des coins de fourrière
    add("c" .. (FPPlanDirection ~= nil and FPPlanDirection.hashText(input) or tostring(input.clockwise ~= false))) -- (18/11) sens des tours, voir FieldPlanDirection.lua
    if FPPlanHarvest ~= nil and FPPlanHarvest.side(input) ~= nil then add("p" .. FPPlanHarvest.side(input)) end -- (récolte) côté de la goulotte, voir FieldPlanHarvest.lua
    if FPPlanGrass ~= nil and FPPlanGrass.side(input.windrowSide) ~= nil then
        add("w" .. FPPlanGrass.side(input.windrowSide))
    end
    if input.standingCrop == false then
        add("n")
    end
    add("k" .. tostring(input.cornerStyle or "auto"))
    -- [FP-DEBUT plan-bras] pulvérisateur à rampe : demi-largeur des bras dans le plan
    if input.arms == true then
        add("A" .. tostring(FPPlanArms ~= nil and type(input.armsProbe) == "function"))
    end
    -- [FP-FIN plan-bras]
    -- [FP-DEBUT plan-etroit] pulvérisateur à rampe : passes en plus dans les zones étroites
    if input.arms == true and FPPlanNarrow ~= nil and FPPlanNarrow.ON then
        add("N1")
    end
    -- [FP-FIN plan-etroit]
    -- bordure praticable : fonction du jeu, seul le drapeau compte dans l'empreinte
    add("b" .. tostring(type(input.outside) == "function"))
    add("o" .. num(input.overlap or FPPlan.DEFAULT_OVERLAP) .. ":" .. (input.headlandOverlap ~= nil and num(input.headlandOverlap) or "="))
    if input.outerOverlap ~= nil then
        add("d" .. num(input.outerOverlap)) -- (19/11) débord du 1er tour réglé
    end
    add("g" .. hitchText(input.hitch) .. ":" .. num(input.frontMarker) .. ":" .. num(input.backMarker) .. ":" .. tostring(input.canReverse))
    for _, v in ipairs(input.vehicles or {}) do
        add("V" .. tostring(v.id) .. ":" .. num(v.width) .. ":" .. num(v.offsetX) .. ":" .. hitchText(v.hitch) .. ":"
            .. num(v.frontMarker) .. ":" .. num(v.backMarker) .. ":" .. tostring(v.canReverse)
            .. (v.tractorRadius ~= nil and (":t" .. num(v.tractorRadius)) or "") .. (v.tractorWidth ~= nil and (":w" .. num(v.tractorWidth)) or "")
            .. (v.bodyRear ~= nil and (":r" .. num(v.bodyRear)) or "")) -- [FP ventor-recul-entree]
    end
    local s = table.concat(parts, ";")
    local h1, h2 = 2166136261, 2166136261
    for i = 1, #s do
        local c = string.byte(s, i)
        h1 = bit32.bxor(h1, c)
        h1 = (h1 * 16777619) % 4294967296
        h2 = bit32.bxor(h2, (c + i) % 256)
        h2 = (h2 * 16777619 + 1) % 4294967296
    end
    return string.format("%08x%08x", h1, h2)
end

-- contrôle et mise en forme de l'entrée ; renvoie data ou nil, raison
local function prepare(input)
    local geo = FPPlanGeometry
    if type(input) ~= "table" or type(input.boundary) ~= "table" or #input.boundary < 3 then
        return nil, "contour du champ absent"
    end
    if type(input.vehicles) ~= "table" or #input.vehicles == 0 then
        return nil, "aucun véhicule"
    end
    for _, v in ipairs(input.vehicles) do
        if type(v.width) ~= "number" or v.width <= 0.1 then
            return nil, "largeur de travail absente pour " .. tostring(v.id)
        end
    end
    local boundary = geo.clean(FPPlanSlit ~= nil and FPPlanSlit.remove(input.boundary) or input.boundary) -- (18/11) fentes retirées (FieldPlanSlit.lua)
    boundary = geo.simplify(boundary, FPPlan.BOUNDARY_TOL)
    -- [FP-DEBUT contour-dents-de-scie] bord en dents de scie redressé (bonnes dimensions du champ)
    local nZig
    boundary, nZig = geo.dezigzag(boundary, FPPlan.ZIGZAG_EDGE, FPPlan.ZIGZAG_TOL)
    if nZig > 0 then
        FPPlan.log("contour : %d sommet(s) en dents de scie redressé(s) (écart < %.1f m, arêtes < %.0f m)", nZig,
            FPPlan.ZIGZAG_TOL, FPPlan.ZIGZAG_EDGE)
    end
    -- [FP-FIN contour-dents-de-scie]
    boundary = geo.clean(boundary)
    if #boundary < 3 or geo.area(boundary) < 10 then
        return nil, "contour du champ trop petit"
    end
    if geo.signedArea(boundary) < 0 then
        boundary = geo.reverse(boundary)
    end
    local warnings = {}
    local islands = {}
    for k, isl in ipairs(input.islands or {}) do
        local p = geo.clean(isl)
        if #p >= 3 and geo.area(p) >= FPPlan.MIN_ISLAND_AREA then
            local c = geo.centroid(p)
            if geo.inside(boundary, c.x, c.z) then
                if geo.signedArea(p) < 0 then
                    p = geo.reverse(p)
                end
                islands[#islands + 1] = { poly = geo.simplify(p, FPPlan.BOUNDARY_TOL), index = k }
            else
                warnings[#warnings + 1] = string.format("îlot %d hors du champ : ignoré", k)
            end
        end
    end
    local entry = input.entry
    if entry == nil then
        -- pas d'entrée connue : le sommet le plus au nord-ouest (le plus petit z, puis x), stable
        local best = boundary[1]
        for _, p in ipairs(boundary) do
            if p.z < best.z - 1e-9 or (math.abs(p.z - best.z) <= 1e-9 and p.x < best.x) then
                best = p
            end
        end
        entry = { x = best.x, z = best.z }
        warnings[#warnings + 1] = "entrée du champ inconnue : coin nord-ouest pris par défaut"
    else
        -- entrée ramenée sur le contour
        local _, _, q = geo.project(boundary, entry.x, entry.z)
        q = FPPlan.entryInside(boundary, input.boundary, q) -- [FP plan-dans-le-champ]
        entry = { x = q.x, z = q.z, arrive = type(entry.arrive) == "table" and entry.arrive or nil,
            axis = type(entry.axis) == "table" and tonumber(entry.axis.x) ~= nil and tonumber(entry.axis.z) ~= nil -- [FP arracheuse-axe-marqueur]
                and { x = entry.axis.x, z = entry.axis.z, dx = entry.x - entry.axis.x, dz = entry.z - entry.axis.z } or nil } -- [FP arracheuse-recul-entree] cap de la route d'accès gardé ; axe pris avant de ramener l'entrée sur le contour
    end
    -- (17/11) andaineur latéral : tours dans le sens qui pose l'andain vers l'intérieur (FieldPlanGrass.lua)
    local windrowSide = FPPlanGrass ~= nil and FPPlanGrass.side(input.windrowSide) or nil
    local clockwise = input.clockwise ~= false
    local dirMode = nil
    if FPPlanDirection ~= nil then
        -- (18/11) sens des tours : Auto (les deux sens assemblés, voir run) ou imposé, pour tous les outils
        dirMode = FPPlanDirection.mode(input)
        clockwise = dirMode ~= FPPlanDirection.CCW
    elseif FPPlanHarvest ~= nil and FPPlanHarvest.side(input) ~= nil then
        clockwise = FPPlanHarvest.clockwise(input) -- (récolte) goulotte vers l'extérieur, voir FieldPlanHarvest.lua
    elseif input.clockwise == nil and windrowSide ~= nil then
        clockwise = FPPlanGrass.clockwise(windrowSide)
    end
    local cornerStyle = input.cornerStyle
    if cornerStyle ~= "arrondi" and cornerStyle ~= "droit" then
        cornerStyle = "auto"
    end
    local vehicles = {}
    local sumW = 0
    for i, v in ipairs(input.vehicles) do
        local function pick(k, default)
            if v[k] ~= nil then
                return v[k]
            end
            if input[k] ~= nil then
                return input[k]
            end
            return default
        end
        local ov = FPPlan.clampOverlap(input.overlap, v.width)
        local hov = FPPlan.clampOverlap(input.headlandOverlap ~= nil and input.headlandOverlap or input.overlap, v.width)
        vehicles[i] = {
            id = tostring(v.id or i), width = v.width, offsetX = v.offsetX or 0, index = i,
            overlap = ov, headlandOverlap = hov, step = v.width - ov,
            hitch = pick("hitch", nil), tractor = pick("tractor", nil), frontMarker = pick("frontMarker", 0), backMarker = pick("backMarker", 0),
            canReverse = pick("canReverse", true) ~= false,
            tractorRadius = tonumber(v.tractorRadius), -- (02/12 soir) braquage à fond du tracteur (vigne)
            tractorWidth = tonumber(v.tractorWidth), -- (03/12) largeur du tracteur (vigne)
            bodyRear = tonumber(v.bodyRear), -- [FP ventor-recul-entree] arrière de la machine derrière son point de conduite
        }
        sumW = sumW + v.width - ov
    end
    local radius = input.turnRadius or 6
    if radius < 1 then
        radius = 1
    end
    -- (29/11) récolte étroite (moins de 5 m de coupe, hors ensileuse) : coins de fourrière arrondis coupe baissée,
    -- jamais de coin en éventail ni de coin droit avec recul (la coupe ne se lève pas dans les virages de fourrière)
    local narrowHarvest = false
    if input.chopper ~= true and (input.harvest == true or input.entrySquare == true or input.pipeSide ~= nil)
    then
        local wMax = 0
        for _, v in ipairs(vehicles) do
            wMax = math.max(wMax, tonumber(v.width) or 0)
        end
        narrowHarvest = wMax > 0.5 and wMax < (FPPlanPreview ~= nil and tonumber(FPPlanPreview.HARVEST_NARROW_WIDTH) or 5)
        if narrowHarvest then
            if cornerStyle == "auto" then
                cornerStyle = "arrondi"
            end
            FPPlan.log("récolte de %.1f m : coins de fourrière arrondis, coupe baissée (pas de coin en éventail)", wMax)
        end
    end
    return {
        boundary = boundary,
        islands = islands,
        entry = entry,
        vehicles = vehicles,
        meanWidth = sumW / #vehicles,
        radius = radius,
        -- (28/11) arrondi des coins de fourrière : rayon du tracteur et des outils traînés (semi-porté en butée suit)
        cornerRadius = math.max(1, math.min(radius, tonumber(input.cornerRadius) or radius)),
        headlandCount = math.max(0, math.floor(input.headlandCount or 0),
            input.rootEntry == true and FPPlanPreview ~= nil and tonumber(FPPlanPreview.ROOT_HEADLANDS) or 0), -- [FP arracheuse-fourriere-6-tours]
        headlandFirst = input.headlandFirst == true,
        finishAtEntry = input.finishAtEntry == true,
        endPoint = type(input.finish) == "table" and tonumber(input.finish.x) ~= nil and tonumber(input.finish.z) ~= nil
            and { x = tonumber(input.finish.x), z = tonumber(input.finish.z) } or nil, -- (17/11) « Finir ici »
        startPoint = type(input.start) == "table" and tonumber(input.start.x) ~= nil and tonumber(input.start.z) ~= nil
            and { x = tonumber(input.start.x), z = tonumber(input.start.z) } or nil, -- (17/11) « Commencer ici »
        entrySquare = input.entrySquare == true,
        clockwise = clockwise,
        dirMode = dirMode, -- (18/11) nil sans FieldPlanDirection.lua (sens d'avant)
        windrowSide = windrowSide,
        standingCrop = input.standingCrop ~= false,
        angle = input.angle,
        cornerStyle = cornerStyle,
        warnings = warnings,
        -- (17/11) récolte (goulotte, ou carré d'entrée : moissonneuse, récolteuses) : coins « auto » d'origine
        harvest = input.harvest == true or input.entrySquare == true or (FPPlanHarvest ~= nil and FPPlanHarvest.side(input) ~= nil),
        chopper = input.chopper == true, -- (18/11) ensileuse : coins à elle, voir FieldPlanChopperCorner.lua
        noCornerFan = narrowHarvest, -- (29/11) récolte de moins de 5 m : coins sans éventail (carré d'entrée en éventail gardé)
        vine = FPPlanVines ~= nil and input.vine or nil, -- (01/12) vigne : lignes = couloirs entre les rangs (FieldPlanVines.lua)
        vineKind = input.vineKind or input.kind, -- (03/12) vigne : demi-tour en 3 temps au rang voisin pour le travail du sol seulement
        headerHarvest = input.headerHarvest == true, -- [FP Moissonneuse-2-passes-entree] moissonneuse à coupe attelée : 2 passes d'entrée
        rootEntry = input.rootEntry == true, -- [FP arracheuse-plan] arracheuse : entrée en bandes depuis le bord
        arms = input.arms == true and input.vine == nil, -- [FP plan-bras] pulvérisateur à rampe : demi-largeur permise des bras sur les points (FieldPlanArms.lua)
        noFan = input.noFan == true, -- (28/11) presse traînée sur le plan de moissonneuse : pas de coin ni d'entrée en éventail (reculs longs)
    }
end

-- ------------------------------------------------------------------------------------------------------------
-- Calcul (exécuté par étapes dans une coroutine)
-- ------------------------------------------------------------------------------------------------------------
-- ------------------------------------------------------------------------------------------------------------
-- (30/11 soir) Calcul étalé SANS coroutine (le jeu n'en a pas : « pas de coroutine dans le jeu », plan calculé d'un
-- coup, jeu figé 17 à 21 s). Principe : le calcul est fait d'unités (un essai de tracé du catalogue, une manœuvre,
-- le parcours d'un véhicule). Une unité finie est gardée avec son résultat. Quand le temps de l'image est passé, le
-- calcul s'arrête (erreur FPPlan.PAUSE) ; à l'image suivante il est rejoué depuis le début de sa suite et les unités
-- déjà faites rendent leur résultat gardé sans être refaites. Une signature par unité : si le déroulement a changé
-- (obstacle mobile sondé entre deux images), la suite gardée est jetée et refaite.
-- Hors calcul étalé (FPPlan.rp nil) : appel protégé simple, rien de gardé.
-- ------------------------------------------------------------------------------------------------------------
FPPlan.PAUSE = { pause = true }
FPPlan.rp = nil
FPPlan.REPLAY_UNITS = 2 -- unités nouvelles au plus par image quand l'horloge ne bouge pas pendant l'image

local unpackR = unpack or table.unpack
local function packR(...)
    return select("#", ...), { ... }
end

local function deepCopy(v, seen)
    if type(v) ~= "table" then
        return v
    end
    local c = seen[v]
    if c ~= nil then
        return c
    end
    c = {}
    seen[v] = c
    for k, x in pairs(v) do
        c[k] = deepCopy(x, seen)
    end
    return c
end

-- temps de l'image dépassé ? (horloge ; ou nombre d'unités nouvelles si l'horloge ne bouge pas ou manque)
local function replayOver(rp)
    if rp.clock ~= nil then
        local dt = (rp.clock() - rp.t0) * 1000
        if dt > 0 then
            return dt >= rp.budget
        end
    end
    return rp.fresh >= FPPlan.REPLAY_UNITS
end

-- sig : signature de l'unité ; copy : true = résultat rendu en copie (l'appelant peut le modifier)
-- renvoie ok, résultats... comme pcall
function FPPlan.memoCall(sig, copy, fn, ...)
    local rp = FPPlan.rp
    if rp == nil then
        return pcall(fn, ...)
    end
    local lvl = rp.level
    lvl.seq = lvl.seq + 1
    local seq = lvl.seq
    local e = lvl.memo[seq]
    if e ~= nil and e.sig ~= sig then
        for i = #lvl.memo, seq, -1 do
            lvl.memo[i] = nil
        end
        e = nil
        rp.diverged = (rp.diverged or 0) + 1
    end
    if e ~= nil and e.done then
        local buf = rp.buf
        if buf ~= nil and e.logs ~= nil then
            for _, l in ipairs(e.logs) do
                buf[#buf + 1] = l
            end
        end
        rp.lastHit, rp.lastEntry = true, e
        if copy then
            return unpackR(deepCopy(e.res, {}), 1, e.n)
        end
        return unpackR(e.res, 1, e.n)
    end
    if e == nil then
        if rp.fresh > 0 and replayOver(rp) then
            lvl.seq = seq - 1
            error(FPPlan.PAUSE, 0)
        end
        e = { sig = sig, done = false, child = { seq = 0, memo = {} } }
        lvl.memo[seq] = e
    end
    e.child.seq = 0
    rp.level = e.child
    local outer = rp.buf
    if outer ~= nil then
        rp.buf = {}
    end
    local n, r = packR(pcall(fn, ...))
    rp.level = lvl
    local logs = rp.buf
    rp.buf = outer
    if not r[1] and r[2] == FPPlan.PAUSE then
        error(FPPlan.PAUSE, 0)
    end
    if outer ~= nil and logs ~= nil and #logs > 0 then
        e.logs = logs
        for _, l in ipairs(logs) do
            outer[#outer + 1] = l
        end
    end
    e.done, e.child = true, nil
    e.n = n
    e.res = copy and deepCopy(r, {}) or r
    rp.fresh = rp.fresh + 1
    rp.units = (rp.units or 0) + 1
    rp.lastHit, rp.lastEntry = false, e
    return unpackR(r, 1, n)
end
fpp.prepare = prepare -- [morceau]
