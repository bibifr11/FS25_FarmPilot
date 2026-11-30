-- ============================================================================================================
-- FarmPilot : FieldPlanGenerator.lua
-- Générateur du plan de champ (FPPlan) : fourrières, passes, îlots, ordre, plusieurs véhicules, couverture.
-- 17/11/2026
--
-- IMPORTANT (19/11) : augmenter FPPlan.GEN_VERSION à CHAQUE changement de la façon de générer les plans (ici ou
-- dans Headlands, Rows, Order, Coverage, Ground, manœuvres...) : les plans rangés d'une version plus ancienne (ou
-- sans version) sont alors refaits automatiquement une fois (FieldPlanStale.lua), seule exception au « plan en
-- mémoire rejoué tel quel ».
--
-- Règles appliquées :
-- - PUR CALCUL : aucun appel au jeu ; entrée et sortie selon le contrat commun (voir ci-dessous) ;
-- - DÉTERMINISTE : aucun tirage, aucun ordre tiré d'une table de hachage ; même entrée => même empreinte, même plan ;
-- - étalé : FPPlan.newJob(input) puis job:step(budget) à chaque image, jusqu'à done = true ;
--   budget = nombre d'opérations élémentaires (1 op ≈ une arête, une case de grille) ; avec une horloge
--   job:step(ms, clock) (clock() en secondes), le budget est en millisecondes ;
-- - journal de suivi [FP-Plan] dans les traces privées (ADTraces.log), jamais dans log.txt ;
-- - ordre des fourrières, carré d'entrée, sortie à l'entrée, véhicules : voir FieldPlanOrder.lua ;
-- - angles : degrés, 0 = passes le long de +x, 90 = le long de +z (modulo 180) ;
-- - chevauchement (overlap, m, défaut 0,1, pas de 0,1, borné à 0 .. 25 % de la largeur de chaque véhicule) : écart entre rangs
--   = largeur − chevauchement ; headlandOverlap (défaut = overlap) entre tours de fourrière et entre fourrière et
--   rangs ; plusieurs véhicules : chacun garde sa largeur, le chevauchement s'applique à chaque jointure ;
-- - coins de fourrière (cornerStyle = "auto" | "arrondi" | "droit") : voir FieldPlanHeadlands.lua ; récolte (input.harvest,
--   goulotte ou carré d'entrée) : coins vifs dès que l'arrondi laisse trop de culture, sinon arrondis au rayon ;
-- - (17/11) angle automatique : parallèle au plus long bord droit, voir FieldPlanRows.lua ; contour simplifié à 0,5 m ;
--   limite des lignes = bord intérieur réellement balayé par la dernière fourrière ;
-- - manœuvres (bouts de rang, coins vifs) : FPManeuver quand il est chargé, voir FieldPlanOrder.lua ; géométrie de
--   l'attelage par véhicule (hitch, frontMarker, backMarker, canReverse ; à défaut, les mêmes champs de l'input) ;
--   bilan dans plan.maneuvers = { count, reverse, invalid } ;
-- - offsetX : les points restent la ligne de travail de l'outil, tx / tz = position du tracteur.
--
-- Contrat :
--   FPPlan.newJob(input) -> job ; job:step(budget) -> done ; job:result() -> plan | nil, raison
--   FPPlan.generate(input) -> plan | nil, raison
--   input = { boundary, islands, entry, headlandCount, headlandFirst, finishAtEntry, entrySquare, angle, turnRadius,
--             vehicles = { {id, width, offsetX, hitch, frontMarker, backMarker, canReverse} ... },
--             cornerStyle, overlap, headlandOverlap, hitch, frontMarker, backMarker, canReverse,
--             outside = fonction(x, z) -> bool facultative : bordure praticable hors du champ (herbe, chemin) }
--             (+ finish = { x, z } facultatif : le travail se termine au plus près de ce point, fenêtre « Plan du champ » ;
--             l'ordre est choisi d'après la fin, finishAtEntry ignoré)
--             (+ start = { x, z } facultatif : « Commencer ici », le travail commence au plus près de ce point ; entry
--             reste la vraie entrée : arrivée par elle, fin près d'elle comme d'habitude)
--             (+ clockwise facultatif, true par défaut ; pipeSide facultatif "left" | "right" : récolte, voir FieldPlanHarvest.lua)
--             (+ direction = "auto" | "horaire" | "antihoraire" facultatif, 18/11 : sens des tours ; Auto par défaut (sans
--             clockwise) : les deux sens assemblés, le départ le plus naturel depuis l'entrée gardé, goulotte et andain
--             compris ; entry.arrive = point de la route d'accès avant l'entrée ; voir FieldPlanDirection.lua ;
--             plan.clockwise et plan.direction = sens retenu)
--             (+ windrowSide = "gauche" | "droite" facultatif : andaineur latéral, voir FieldPlanGrass.lua ; sans
--             clockwise donné, il choisit aussi le sens des tours)
--             (+ harvest = true facultatif : machine de récolte, coins « auto » de récolte ; déjà vrai avec une goulotte
--             ou le carré d'entrée)
--             (+ chopper = true facultatif, 18/11 : ensileuse, coins de fourrière à elle, voir FieldPlanChopperCorner.lua ;
--             côté de la benne prévu sur chaque point, unloadSide, voir FieldPlanUnloadSide.lua)
--             (+ standingCrop = false facultatif : aucune culture debout, fourrières d'abord sans zone libre pour
--             les manœuvres : rouleau, broyeur, faneuse, andaineur)
--   plan = { version = 1, hash, angle, headlands, coverage, perVehicle = { [id] = { waypoints } }, warnings }
--   points : { x, z, tx, tz, kind = row|headland|turn|link|entry|exit, row, lower, raise, reverse }
--   (+ maneuver = nom du candidat, invalid = manœuvre à vérifier)
--   (+ ring = n° de fourrière, block = n° de bloc, corner = coin vif à manœuvrer, island = n° d'îlot)
--
-- Branché par : FPPlanPreview (aperçu console fpPlan) ; fichiers chargés dans l'ordre Geometry, Headlands, Rows,
-- Order, Coverage, Generator.
-- ============================================================================================================

FPPlan = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPPlan.VERSION = 1
FPPlan.GEN_VERSION = 51          -- (30/11 soir : coins de fourrière au rayon complet d'un outil semi-porté, le tracteur ne sort plus du champ) (30/11 : autres essais du plan à plus de 5 % non fait faits en jeu aussi) (29/11 : récolte de moins de 5 m, coins de fourrière arrondis coupe baissée) (29/11 : récolte de moins de 5 m, nouvel essai jamais sous 4 tours) (29/11 : carré d'entrée en éventail, 2 passes aussi de l'autre côté de l'entrée ; récolte de moins de 5 m, 4 fourrières au moins) (28/11 soir : bout de ligne sans demi-tour valide, passes raccourcies jusqu'à ce qu'il tienne) (28/11 soir : outil replié, décalage lu replié ignoré) (28/11 soir : outil traîné, coin carré avec recul seulement si arrondi et boucle ne passent pas) (28/11 : 1er tour écarté des arbres sans jamais sortir du champ ni du tour d'origine, pointe le long d'une haie) (28/11 : coin en éventail en poche aussi quand le côté suivant est court, passe du bord de 2 m au moins) (28/11 1.3.9.2 : coin en éventail en poche, passe du bord jusqu'au bord, recul, passe décalée d'une largeur jusqu'au bord, recul sur la 1re trace, puis enchaîne le tour) (28/11 : coin en éventail, passe intérieure d'abord, passe du bord en dernier qui enchaîne sur le tour) (28/11 nuit : tolérance 7,5 % non fait, au-delà essai coins droits + un tour de moins) (28/11 soir : coins de fourrière arrondis au rayon du tracteur pour un outil semi-porté, coin droit si l'arrondi passe à plus de 2 largeurs, calcul étalé pour de vrai) (28/11 : pointe d'un tour finie au rayon de l'attelage seul si le rayon avec marge ne passe pas) (28/11 : travail du sol fourrières d'abord, sauf charrue) (28/11 : articulation entre deux parties quelconques de l'outil) (28/11 : outil 3 points libre sur les bras lu semi-porté) (27/11 soir : outil 3 points articulé lu semi-porté) (27/11 : arbres du bord sondés à la hauteur de l'attelage) (26/11 21h50 : arbres du bord sondés jusqu'à 4,5 m de haut) (26/11 21h35 : passes d'entrée suivantes encore 1 m plus courtes) (26/11 21h20 : 1er tour écarté aussi des arbres en dedans du contour lu) (26/11 21h10 : passes d'entrée suivantes 3 m plus courtes) (26/11 21h : récolte, coins droit = deux passes jusqu'au bord puis sortie sur le côté suivant) (26/11 20h30 : carré d'entrée, passe 1 plus longue de 4 m, passes suivantes plus courtes de 4 m) (26/11 19h50 : récolte, tour commencé à l'entrée en s'éloignant du coin voisin, recul hors du champ par l'entrée) (26/11 soir : récolte, 1er tour commencé à l'entrée après le carré d'entrée) (26/11 : coin en éventail de la récolte dessiné aussi aux coins de biais) (25/11 : tours complets dans les pointes étroites et les coins aigus, lignes de bord sans bande oubliée) (24/11 soir : départ dans l'axe sur 12 m) (24/11 : départ du 1er tour dans l'axe de l'arrivée) (23/11 : demi-tours calculés sur place) (19/11) version du générateur rangée avec chaque plan : À AUGMENTER à chaque changement du générateur
FPPlan.DEFAULT_BUDGET = 3000     -- opérations par appel de step sans budget
FPPlan.MAX_OPS_STEP = 4000       -- (28/11) opérations au plus par image même avec horloge : en jeu l'horloge ne bouge
                                 -- pas pendant une image, tout le plan se calculait d'un bloc (jeu figé, « prêt en 1 images »)
FPPlan.ECHO = false              -- hors jeu : copie du journal sur la sortie (tests)
FPPlan.MIN_ISLAND_AREA = 5       -- m² : îlot plus petit ignoré
FPPlan.BOUNDARY_TOL = 0.5        -- m : simplification du contour (17/11 : 0,5 m, le contour relevé du jeu est bruité)
FPPlan.DEFAULT_OVERLAP = 0.1     -- m : chevauchement par défaut (passes et fourrières)

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
function FPPlan.log(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
    if FPPlan.ECHO then
        print(string.format("[FP-Plan] " .. fmt, ...))
    end
end

local function num(x)
    return string.format("%.2f", x or 0)
end

-- (23/11, 1.2.5.0) points à dessiner : chaque repère de demi-tour calculé sur place (liveTurn, FieldPlanOrder.lua)
-- remplacé par les points de son aperçu (preview, gardé en mémoire seulement, jamais rangé ni conduit) ; sans aperçu
-- (plan relu d'une sauvegarde), le repère reste seul. Renvoie la même liste s'il n'y a aucun repère
function FPPlan.expandLive(wps)
    local has = false
    for _, w in ipairs(wps or {}) do
        if w.liveTurn then
            has = true
            break
        end
    end
    if not has then
        return wps or {}
    end
    local out = {}
    for _, w in ipairs(wps) do
        if w.liveTurn and type(w.preview) == "table" and #w.preview > 0 then
            for _, q in ipairs(w.preview) do
                out[#out + 1] = { x = q.x, z = q.z, kind = "turn", row = w.row, reverse = q.reverse == true, maneuver = w.maneuver }
            end
        else
            out[#out + 1] = w
        end
    end
    return out
end

-- chevauchement borné : 0 .. 25 % de la largeur, pas de 0,1 m
function FPPlan.clampOverlap(ov, width)
    ov = tonumber(ov) or FPPlan.DEFAULT_OVERLAP
    ov = math.max(0, math.min(ov, 0.25 * width))
    return math.floor(ov * 10 + 1e-6) / 10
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

-- empreinte de l'entrée (deux FNV-1a 32 bits)
function FPPlan.hashInput(input)
    local parts = { "v" .. FPPlan.VERSION }
    local function add(s)
        parts[#parts + 1] = s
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
    -- bordure praticable : fonction du jeu, seul le drapeau compte dans l'empreinte
    add("b" .. tostring(type(input.outside) == "function"))
    add("o" .. num(input.overlap or FPPlan.DEFAULT_OVERLAP) .. ":" .. (input.headlandOverlap ~= nil and num(input.headlandOverlap) or "="))
    if input.outerOverlap ~= nil then
        add("d" .. num(input.outerOverlap)) -- (19/11) débord du 1er tour réglé
    end
    add("g" .. hitchText(input.hitch) .. ":" .. num(input.frontMarker) .. ":" .. num(input.backMarker) .. ":" .. tostring(input.canReverse))
    for _, v in ipairs(input.vehicles or {}) do
        add("V" .. tostring(v.id) .. ":" .. num(v.width) .. ":" .. num(v.offsetX) .. ":" .. hitchText(v.hitch) .. ":"
            .. num(v.frontMarker) .. ":" .. num(v.backMarker) .. ":" .. tostring(v.canReverse))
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
        entry = { x = q.x, z = q.z }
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
        headlandCount = math.max(0, math.floor(input.headlandCount or 0)),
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
        noFan = input.noFan == true, -- (28/11) presse traînée sur le plan de moissonneuse : pas de coin ni d'entrée en éventail (reculs longs)
    }
end

-- ------------------------------------------------------------------------------------------------------------
-- Calcul (exécuté par étapes dans une coroutine)
-- ------------------------------------------------------------------------------------------------------------
local function run(job, tick)
    local input = job.input
    local d, why = prepare(input)
    if d == nil then
        error({ reason = why })
    end
    local geo = FPPlanGeometry
    local rowsM = FPPlanRows
    local warnings = d.warnings
    local nV = #d.vehicles
    FPPlan.log("début : %d points de contour, %d îlot(s), %d véhicule(s), %d fourrière(s), rayon %.1f m, coins %s, chevauchement %.1f m",
        #d.boundary, #d.islands, nV, d.headlandCount, d.radius, d.cornerStyle, d.vehicles[1].overlap)
    tick(#d.boundary)
    if d.cornerRadius < d.radius - 0.05 then
        FPPlan.log("coins de fourrière arrondis au rayon %.1f m (outil semi-porté : en butée il suit le tracteur), demi-tours au rayon %.1f m", d.cornerRadius, d.radius)
    end

    -- 1. fourrières (à tour de rôle entre véhicules)
    local widths = {}
    -- (19/11) débord du 1er tour au-delà du contour seulement avec une bordure praticable (sinon : voisin, haie)
    -- (19/11, v3) valeur du réglage « Débord 1re fourrière » (input.outerOverlap), sinon OUTER_OVERLAP (0,2 m)
    local outerOverlap = type(input.outside) == "function" and (tonumber(input.outerOverlap) or FPPlanHeadlands.OUTER_OVERLAP or 0) or 0
    for k = 1, d.headlandCount do
        local v = d.vehicles[(k - 1) % nV + 1]
        widths[k] = { width = v.width, vehicle = v.index, overlap = v.headlandOverlap, outer = outerOverlap }
    end
    local rings, inner = FPPlanHeadlands.buildField(d.boundary, widths, d.cornerRadius, d.clockwise, tick, warnings, d.cornerStyle,
        d.harvest, d.chopper or d.dirMode ~= nil, -- (18/11) coins vifs gardés dans les deux sens
        d.harvest == true and not d.chopper and not d.noFan and not d.noCornerFan) -- (21/11, 1.2.0.1) moissonneuse : coins du 1er tour vifs, faits en éventail
    -- limite du centre : les rangs (modèle à largeur utile largeur − chevauchement) recouvrent la fourrière de
    -- headlandOverlap ; sans chevauchement : bord intérieur de la dernière fourrière
    local H = inner
    if #rings > 0 then
        local lastV = d.vehicles[rings[#rings].vehicle]
        H = math.max(0.1, inner - lastV.headlandOverlap + d.vehicles[1].overlap / 2)
    end
    for _, r in ipairs(rings) do
        if r.sharpCorners > 0 then
            FPPlan.log("fourrière %d : %d coin(s) vif(s) à manœuvrer", r.index, r.sharpCorners)
        end
    end
    FPPlan.log("fourrières : %d tour(s), bande de %.1f m", #rings, H)
    -- (19/11, v4) 1er tour écarté des arbres, poteaux, bâtiments du bord (FieldPlanTreeShift.lua)
    if rings[1] ~= nil and rings[1].path ~= nil and type(input.obstacleAt) == "function" and FPPlanTreeShift ~= nil then
        local r1 = rings[1]
        local path, places, maxShift, what, high = FPPlanTreeShift.apply(r1.path, r1.width, input.obstacleAt, tonumber(input.obstacleHigh), d.boundary)
        if places > 0 then
            r1.path = path
            FPPlan.log("1er tour écarté de %d obstacle(s) du bord (%s), écart maxi %.1f m vers l'intérieur, sondé jusqu'à %.1f m de haut", places, tostring(what), maxShift, high or 0)
        else
            FPPlan.log("1er tour : aucun obstacle du bord, sondé jusqu'à %.1f m de haut", high or 0)
            warnings[#warnings + 1] = string.format("1er tour écarté de %d obstacle(s) du bord (%s), culture au pied laissée", places, tostring(what))
        end
    end
    job.progress = 0.2

    -- 2. limite du centre
    local centerLoops
    if #rings > 0 then
        -- (17/11) bord intérieur réellement balayé par la dernière fourrière (coins arrondis, passages étroits laissés) :
        -- son tracé décalé d'une demi-largeur (moins le chevauchement), plutôt que le contour décalé
        local last = rings[#rings]
        local inset = H - (last.offset or 0)
        if last.path ~= nil and inset > 0.05 then
            centerLoops = geo.offsetInside(last.path, inset, tick)
        else
            centerLoops = geo.offsetInside(d.boundary, H, tick)
        end
        if #centerLoops == 0 then
            warnings[#warnings + 1] = "aucune place pour les lignes : le champ est couvert par les fourrières"
        end
    else
        centerLoops = { d.boundary }
        warnings[#warnings + 1] = "aucune fourrière : les demi-tours sortiront du champ"
    end
    local function holesFor(widthOf)
        local holes = {}
        for _, isl in ipairs(d.islands) do
            local w = widthOf(isl)
            local outer = geo.offsetOutside(isl.poly, math.max(0.5, w), tick)
            if outer ~= nil then
                holes[#holes + 1] = { poly = outer, band = w }
            end
        end
        return holes
    end

    -- 3. angle
    local angle = d.angle
    if #centerLoops > 0 then
        if angle == nil then
            local holes = holesFor(function()
                return d.meanWidth
            end)
            local score, side
            angle, score, side = rowsM.bestAngle(centerLoops, H, holes, d.meanWidth, d.radius, tick, d.boundary)
            if side ~= nil then
                FPPlan.log("angle automatique : %.1f° (parallèle au bord droit de %.0f m, note %.0f)", angle, side, score)
            else
                FPPlan.log("angle automatique : %d° (aucun grand bord droit, note %.0f)", angle, score)
            end
        else
            angle = angle % 180
            FPPlan.log("angle imposé : %.1f°", angle)
        end
    else
        angle = angle or 0
    end
    job.progress = 0.5

    -- 4. bandes par véhicule, îlots, passes, blocs
    local frame = rowsM.frame(angle)
    frame.pipeSide = FPPlanHarvest ~= nil and FPPlanHarvest.side(input) or nil -- (récolte) lignes en circuit, goulotte vers le récolté, voir FieldPlanHarvest.lua
    local _, vmin, vmax = rowsM.edges(frame, centerLoops, H, nil)
    -- bandes calculées à la largeur utile (largeur − chevauchement) : chevauchement à chaque jointure
    local stepVehicles = {}
    for i, v in ipairs(d.vehicles) do
        stepVehicles[i] = { width = v.step }
    end
    local bands = (#centerLoops > 0) and rowsM.bands(vmin, vmax, stepVehicles) or {}
    -- chaque îlot est travaillé par le véhicule dont la bande contient son centre
    for _, isl in ipairs(d.islands) do
        local c = geo.centroid(isl.poly)
        local _, cv = rowsM.toUV(frame, c.x, c.z)
        isl.vehicle = 1
        for i, b in ipairs(bands) do
            if cv >= b.lo and cv <= b.hi then
                isl.vehicle = i
            end
        end
    end
    local holes = holesFor(function(isl)
        local v = d.vehicles[isl.vehicle]
        return v.width - v.headlandOverlap - outerOverlap -- (19/11) tour d'îlot débordant
    end)
    local islandRings = {}
    for k, isl in ipairs(d.islands) do
        local v = d.vehicles[isl.vehicle]
        local ir = FPPlanHeadlands.buildIsland(isl.poly, v.width, d.radius, d.clockwise, tick, outerOverlap)
        if ir == nil then
            warnings[#warnings + 1] = string.format("îlot %d : tour impossible", isl.index)
        else
            ir.index = k
            ir.vehicle = isl.vehicle
            islandRings[#islandRings + 1] = ir
        end
    end
    local edges = #centerLoops > 0 and rowsM.edges(frame, centerLoops, H, holes) or {}
    local perV = {}
    local nBlocks = 0
    -- (25/11) hors récolte : pas de bande à personne entre une ligne de bord et la fourrière (FPPlanRows.rows)
    local sideFactor = (not d.harvest) and rowsM.SIDE_FULL or nil
    for i, v in ipairs(d.vehicles) do
        local blocks = {}
        local b = bands[i]
        if b ~= nil and b.n > 0 and b.hi > b.lo then
            local rows
            if nV == 1 then
                local flipped
                rows, flipped = rowsM.alignedRows(edges, b.lo, b.hi, v.step, b.n, v.width, tick, H, sideFactor)
                if flipped then
                    FPPlan.log("lignes calées sur l'autre bord (moins de double passage)")
                end
            else
                rows = rowsM.rows(edges, rowsM.positions(b.lo, b.hi, v.step, b.n), v.width, tick, H, sideFactor)
            end
            blocks = rowsM.blocks(rows)
        end
        nBlocks = nBlocks + #blocks
        local myRings, myIslands = {}, {}
        for _, r in ipairs(rings) do
            if r.vehicle == i then
                myRings[#myRings + 1] = r
            end
        end
        for _, ir in ipairs(islandRings) do
            if ir.vehicle == i then
                myIslands[#myIslands + 1] = ir
            end
        end
        perV[i] = { id = v.id, width = v.width, offsetX = v.offsetX, hitch = v.hitch, tractor = v.tractor, frontMarker = v.frontMarker,
            backMarker = v.backMarker, canReverse = v.canReverse, rings = myRings, islands = myIslands, blocks = blocks, square = (i == 1 and d.entrySquare) }
        FPPlan.log("véhicule %s (%.1f m) : %d tour(s), %d bloc(s), %d îlot(s)", v.id, v.width, #myRings, #blocks, #myIslands)
    end
    job.progress = 0.6

    -- 5. ordre et points de passage
    local islandPolys = {}
    for _, isl in ipairs(d.islands) do
        islandPolys[#islandPolys + 1] = isl.poly
    end
    -- bord extérieur de chaque tour (coins : l'outil va au ras de ce bord), seulement avec le catalogue
    if FPManeuver ~= nil then
        for _, r in ipairs(rings) do
            local o = r.offset - r.width / 2
            if o > 0.05 then
                r.bounds = geo.offsetInside(d.boundary, o, tick)[1] or d.boundary
            else
                r.bounds = d.boundary
            end
        end
    end
    local allRings = {}
    for _, r in ipairs(rings) do
        allRings[#allRings + 1] = { path = r.path, width = r.width }
    end
    for _, ir in ipairs(islandRings) do
        allRings[#allRings + 1] = { path = ir.path, width = ir.width }
    end
    local shared = {
        islandPolys = islandPolys,
        allRings = allRings,
        cornerStyle = d.cornerStyle,
        outside = type(input.outside) == "function" and input.outside or nil,
        obstacleAt = type(input.obstacleAt) == "function" and input.obstacleAt or nil, -- (21/11, 1.1.9.7) manœuvres : poteaux, arbres (FieldPlanManeuverCheck.sweep)
        obstacleCache = {},
        warnings = warnings,
        entry = d.entry,
        boundary = d.boundary,
        innerRingPath = #rings > 0 and rings[#rings].path or nil,
        radius = d.radius,
        frame = frame,
        headlandFirst = d.headlandFirst,
        finishAtEntry = d.finishAtEntry and d.endPoint == nil,
        endPoint = d.endPoint,
        startPoint = d.startPoint,
        windrowSide = d.windrowSide,
        standingCrop = d.standingCrop,
        harvest = d.harvest,
        chopper = d.chopper,
        noFan = d.noFan,
        noCornerFan = d.noCornerFan,
    }
    -- (24/11) direction d'arrivée au champ : départ du 1er tour aligné (FieldPlanOrder.startAligned)
    if FPPlanDirection ~= nil and FPPlanDirection.arrival ~= nil and d.entry ~= nil then
        local ax, az = FPPlanDirection.arrival(d.boundary, d.entry, input.entry, d.startPoint)
        if ax ~= nil then
            shared.arrival = { x = ax, z = az }
        end
    end
    -- parcours de chaque véhicule dans le sens cw (tours retournés au besoin, coins vifs gardés)
    local function assembleAll(cw, warn)
        local ringsCw, islandsCw = rings, islandRings
        if cw ~= d.clockwise then
            ringsCw, islandsCw = {}, {}
            for k, r in ipairs(rings) do
                local c = {}
                for key, val in pairs(r) do
                    c[key] = val
                end
                c.path = FPPlanHeadlands.orient(r.path, cw, true)
                ringsCw[k] = c
            end
            for k, ir in ipairs(islandRings) do
                local c = {}
                for key, val in pairs(ir) do
                    c[key] = val
                end
                c.path = FPPlanHeadlands.orient(ir.path, cw, true)
                islandsCw[k] = c
            end
        end
        local sh = {}
        for key, val in pairs(shared) do
            sh[key] = val
        end
        sh.warnings = warn
        sh.innerRingPath = #ringsCw > 0 and ringsCw[#ringsCw].path or nil
        local out = {}
        for i, pv in ipairs(perV) do
            local p = {}
            for key, val in pairs(pv) do
                p[key] = val
            end
            p.rings, p.islands = {}, {}
            for _, r in ipairs(ringsCw) do
                if r.vehicle == i then
                    p.rings[#p.rings + 1] = r
                end
            end
            for _, ir in ipairs(islandsCw) do
                if ir.vehicle == i then
                    p.islands[#p.islands + 1] = ir
                end
            end
            local wps, st = FPPlanOrder.assemble(sh, p, tick)
            out[i] = { pv = pv, wps = wps, maneuvers = st }
        end
        out.rings, out.islands = ringsCw, islandsCw
        return out
    end
    -- (18/11) sens des tours : Auto = les deux sens assemblés, le départ le plus naturel gardé (FieldPlanDirection.lua)
    local clockwise = d.clockwise
    local assembled
    local dirInfo = nil
    if FPPlanDirection ~= nil and d.dirMode == FPPlanDirection.AUTO then
        local warnCw, warnCcw = {}, {}
        local listCw = assembleAll(true, warnCw)
        local listCcw = assembleAll(false, warnCcw)
        local ctx = FPPlanDirection.context(d, input)
        local function scored(cw, list)
            local l = {}
            for i, a in ipairs(list) do
                l[i] = { wps = a.wps, maneuvers = a.maneuvers }
            end
            return FPPlanDirection.score(ctx, cw, l)
        end
        local best, other, choice = FPPlanDirection.choose(scored(true, listCw), scored(false, listCcw), ctx)
        clockwise = best.clockwise
        assembled = clockwise and listCw or listCcw
        for _, w in ipairs(clockwise and warnCw or warnCcw) do
            warnings[#warnings + 1] = w
        end
        dirInfo = FPPlanDirection.summary(d.dirMode, clockwise, input, warnings, best, other, choice, ctx)
    else
        assembled = assembleAll(clockwise, warnings)
        if FPPlanDirection ~= nil and d.dirMode ~= nil then
            dirInfo = FPPlanDirection.summary(d.dirMode, clockwise, input, warnings)
        end
    end
    local perVehicle = {}
    local covInput = {}
    local man = { count = 0, reverse = 0, invalid = 0, shortened = 0 }
    for i, a in ipairs(assembled) do
        local pv, wps, st = a.pv, a.wps, a.maneuvers
        if d.chopper and FPPlanUnloadSide ~= nil then
            FPPlanUnloadSide.mark(wps, FPPlanHarvest ~= nil and FPPlanHarvest.side(input) or nil, dirInfo ~= nil and dirInfo.pipeToCrop == true, clockwise) -- (18/11) ensileuse ; (22/11) côté sur les tours selon le sens : côté de la benne prévu, voir FieldPlanUnloadSide.lua
        elseif dirInfo ~= nil and dirInfo.pipeToCrop then
            FPPlanDirection.markPipeCrop(wps) -- (18/11) moissonneuse : goulotte côté culture sur les fourrières
        end
        perVehicle[pv.id] = { waypoints = wps, width = pv.width, index = i, maneuvers = st }
        covInput[i] = { width = pv.width, waypoints = wps }
        man.count = man.count + st.count
        man.reverse = man.reverse + st.reverse
        man.invalid = man.invalid + st.invalid
        man.shortened = man.shortened + st.shortened
    end
    FPPlan.log("manœuvres : %d, dont %d avec recul, %d invalide(s), %d ligne(s) ou fourrière(s) raccourcie(s)%s", man.count, man.reverse,
        man.invalid, man.shortened,
        FPManeuver == nil and " (catalogue absent : demi-tours simples)" or "")
    job.progress = 0.8

    -- 6. couverture
    local cov = FPPlanCoverage.measure(d.boundary, islandPolys, covInput, tick)
    FPPlan.log("couverture : champ %.0f m², travaillé %.0f, manqué %.0f, double %.0f, hors champ %.0f",
        cov.field, cov.worked, cov.missed, cov.overlap, cov.outside)

    local headlands = {}
    for k, r in ipairs(assembled.rings) do
        headlands[k] = r.path
    end
    local islandHeadlands = {}
    for k, ir in ipairs(assembled.islands) do
        islandHeadlands[k] = ir.path
    end
    for _, w in ipairs(warnings) do
        FPPlan.log("avertissement : %s", w)
    end
    job.plan = {
        version = FPPlan.VERSION,
        genVersion = FPPlan.GEN_VERSION, -- (19/11) plan rangé d'une version plus ancienne : refait (FieldPlanStale.lua)
        hash = job.hash,
        angle = angle,
        headlands = headlands,
        islandHeadlands = islandHeadlands,
        coverage = { worked = cov.worked, field = cov.field, missed = cov.missed, overlap = cov.overlap, outside = cov.outside },
        perVehicle = perVehicle,
        warnings = warnings,
        maneuvers = man,
        cornerStyle = d.cornerStyle,
        overlap = d.vehicles[1].overlap,
        entry = { x = d.entry.x, z = d.entry.z },
        blocks = nBlocks,
        boundary = d.boundary,
        clockwise = clockwise, -- (18/11) sens des tours retenu
        direction = dirInfo, -- (18/11) { mode, clockwise, name, reason, pipeToCrop, windrowOut } (FieldPlanDirection.lua)
    }
    job.progress = 1
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales : job étalé
-- ------------------------------------------------------------------------------------------------------------
local Job = {}
Job.__index = Job

-- (30/11, 1.4.6.8 champ 13 : jeu figé 38 s, « prêt en 1 images » pour TOUS les plans en jeu) en jeu, la pause du calcul
-- étalé n'était jamais faite : elle dépendait de coroutine.isyieldable(), qui ne dit pas oui en jeu. Pause permise
-- aussi dans une coroutine du calcul (FPPlan.ownThreads) quand une pause simple a été vérifiée possible (yieldWorks).
FPPlan.ownThreads = setmetatable({}, { __mode = "k" })
function FPPlan.yieldWorks()
    if FPPlan.yieldOk == nil then
        local ok = false
        if coroutine ~= nil and coroutine.create ~= nil and coroutine.yield ~= nil then
            local okC, co = pcall(coroutine.create, function()
                coroutine.yield()
            end)
            if okC and co ~= nil then
                local okR = pcall(coroutine.resume, co)
                ok = okR and coroutine.status(co) == "suspended"
            end
        end
        FPPlan.yieldOk = ok
    end
    return FPPlan.yieldOk
end

function FPPlan.canPause()
    if coroutine == nil or coroutine.running == nil then
        return false
    end
    if coroutine.isyieldable ~= nil then
        local ok, y = pcall(coroutine.isyieldable)
        if ok and y then
            return true
        end
    end
    local co = coroutine.running()
    return co ~= nil and FPPlan.ownThreads[co] == true and FPPlan.yieldWorks()
end

-- journal (une fois) : ce que le jeu permet pour le calcul étalé
function FPPlan.logPauseSupport()
    if FPPlan.pauseLogged then
        return
    end
    FPPlan.pauseLogged = true
    local isy = "absent"
    if coroutine ~= nil and coroutine.isyieldable ~= nil then
        local ok, y = pcall(coroutine.isyieldable)
        isy = ok and tostring(y) or ("erreur " .. tostring(y))
    end
    FPPlan.log("calcul étalé : coroutine %s, isyieldable %s, pause simple %s, pause dans un pcall %s, pause permise ici %s",
        coroutine ~= nil and "oui" or "non", isy, tostring(FPPlan.yieldWorks()), tostring(FPPlan.yieldInPcall()), tostring(FPPlan.canPause()))
end

function FPPlan.newJob(input)
    local job = setmetatable({ input = input, done = false, plan = nil, reason = nil, progress = 0 }, Job)
    job.hash = FPPlan.hashInput(input or {})
    job.used = 0
    job.budget = FPPlan.DEFAULT_BUDGET
    job.clock = nil
    job.t0 = 0
    local function tick(n)
        job.used = job.used + (n or 1)
        job.ops = (job.ops or 0) + (n or 1)
        if job.co ~= nil and FPPlan.canPause() then
            if job.clock ~= nil then
                if job.used >= 200 then
                    job.used = 0
                    if (job.clock() - job.t0) * 1000 >= job.budget or job.ops >= FPPlan.MAX_OPS_STEP then
                        coroutine.yield()
                    end
                end
            elseif job.used >= job.budget then
                coroutine.yield()
            end
        end
    end
    job.fn = function()
        run(job, tick)
        FPPlan.retryIfMissed(job, tick)
    end
    return job
end

-- (28/11) règle : un plan qui laisse plus de 5 % du champ non fait n'est pas accepté tel quel ; autre essai avec
-- les coins de fourrière droits (l'outil va jusqu'au coin) ; le meilleur des deux est gardé
FPPlan.MISSED_MAX_SHARE = 0.05
-- (28/11) tolérance : après les autres essais, un plan jusqu'à 7,5 % non fait est accepté ; au-delà, jamais tel quel :
-- dernier essai coins droits ET un tour de moins ensemble, puis ATTENTION au journal
FPPlan.MISSED_TOLERANCE = 0.075

local function missedShare(plan)
    local cov = plan ~= nil and plan.coverage or nil
    local field = cov ~= nil and tonumber(cov.field) or 0
    if field <= 0 then
        return 0
    end
    return (tonumber(cov.missed) or 0) / field
end

function FPPlan.retryIfMissed(job, tick)
    local best = job.plan
    local share = missedShare(best)
    if best == nil or share <= FPPlan.MISSED_MAX_SHARE then
        return
    end
    local input = job.input
    -- autres essais, dans l'ordre : coins droits (réglage « auto » seulement), un tour de fourrière de moins (petit
    -- champ où les tours ajoutés pour le demi-tour mangent le centre)
    local tries = {}
    if input.cornerStyle == nil or input.cornerStyle == "auto" then
        tries[#tries + 1] = { what = "coins de fourrière droits", set = function(t) t.cornerStyle = "droit" end }
    end
    local hc = math.floor(tonumber(input.headlandCount) or 0)
    local hMin = math.floor(tonumber(input.minHeadlands) or 0)
    if FPPlanPreview ~= nil and FPPlanPreview.minHeadlands ~= nil and (input.harvest == true or input.entrySquare == true or input.chopper == true or input.pipeSide ~= nil
        or input.kind == "recolte") then
        local wMax = 0
        for _, v in ipairs(input.vehicles or {}) do
            wMax = math.max(wMax, tonumber(v.width) or 0)
        end
        hMin = math.max(hMin, FPPlanPreview.minHeadlands("recolte", wMax)) -- (29/11) récolte de moins de 5 m : jamais sous 4 tours
    end
    if hc > math.max(2, hMin) then -- [FP Fourriere-4-tours 1.4.4.1] jamais sous le minimum
        tries[#tries + 1] = { what = string.format("%d tours de fourrière au lieu de %d", hc - 1, hc), set = function(t) t.headlandCount = hc - 1 end }
        if #tries == 2 then
            tries[#tries + 1] = { what = string.format("coins droits et %d tours de fourrière", hc - 1), last = true,
                set = function(t) t.cornerStyle = "droit"; t.headlandCount = hc - 1 end }
        end
    end
    if #tries == 0 or not FPPlan.canYieldProtected() then -- (30/11) en jeu aussi (FPPlan.pcallYield)
        FPPlan.log("ATTENTION plan : %.1f %% du champ non fait (plus de %d %%) : pas d'autre essai possible",
            share * 100, FPPlan.MISSED_MAX_SHARE * 100)
        return
    end
    for _, try in ipairs(tries) do
        if try.last and share <= FPPlan.MISSED_TOLERANCE then
            break -- dans la tolérance : pas de dernier essai
        end
        FPPlan.log("plan : %.1f %% du champ non fait (plus de %d %%) : nouvel essai, %s", share * 100, FPPlan.MISSED_MAX_SHARE * 100, try.what)
        local again = {}
        for k, v in pairs(input) do
            again[k] = v
        end
        try.set(again)
        job.input = again
        job.plan = nil
        local ok = FPPlan.pcallYield(run, job, tick) -- calcul étalé : pauses possibles dans l'essai protégé (30/11 : en jeu aussi)
        job.input = input
        local other = ok and job.plan or nil
        local share2 = missedShare(other)
        if other ~= nil and share2 < share then
            FPPlan.log("plan : %s gardé : %.1f %% non fait (au lieu de %.1f %%)", try.what, share2 * 100, share * 100)
            best, share = other, share2
        else
            FPPlan.log("plan : %s pas mieux (%s)", try.what, other ~= nil and string.format("%.1f %%", share2 * 100) or "échec")
        end
        if share <= FPPlan.MISSED_MAX_SHARE then
            break
        end
    end
    job.plan = best
    if share > FPPlan.MISSED_TOLERANCE then
        FPPlan.log("ATTENTION plan : %.1f %% du champ non fait malgré les autres essais (au-delà de la tolérance de %.1f %%)", share * 100,
            FPPlan.MISSED_TOLERANCE * 100)
    elseif share > FPPlan.MISSED_MAX_SHARE then
        FPPlan.log("plan : %.1f %% du champ non fait, dans la tolérance de %.1f %%", share * 100, FPPlan.MISSED_TOLERANCE * 100)
    end
end

-- (30/11) appel protégé AVEC pauses, même quand le jeu interdit la pause dans un pcall : fn tourne dans une
-- coroutine à elle (coroutine.resume est protégé) ; chaque pause de fn est transmise au calcul étalé. Une erreur de fn
-- reste limitée à cet appel (false, erreur), comme pcall. Hors calcul étalé, ou pause permise dans un pcall : pcall.
local unpackArgs = unpack or table.unpack
function FPPlan.pcallYield(fn, ...)
    if FPPlan.yieldInPcall() or not FPPlan.canPause() then
        return pcall(fn, ...)
    end
    local n, args = select("#", ...), { ... }
    local co = coroutine.create(function()
        return fn(unpackArgs(args, 1, n))
    end)
    FPPlan.ownThreads[co] = true
    local function pack(...)
        return select("#", ...), { ... }
    end
    while true do
        local nr, res = pack(coroutine.resume(co))
        if not res[1] then
            return false, res[2]
        end
        if coroutine.status(co) == "dead" then
            return unpackArgs(res, 1, nr)
        end
        coroutine.yield() -- pause de fn : pause du calcul étalé
    end
end

-- true : le calcul étalé peut faire des pauses dans un appel protégé (pcall en banc, FPPlan.pcallYield en jeu)
function FPPlan.canYieldProtected()
    return FPPlan.yieldInPcall() or FPPlan.canPause()
end

-- avance d'un pas ; renvoie true quand le calcul est fini (réussi ou non)
function Job:step(budget, clock)
    if self.done then
        return true
    end
    self.budget = budget or FPPlan.DEFAULT_BUDGET
    self.clock = clock
    self.used = 0
    self.ops = 0
    if clock ~= nil then
        self.t0 = clock()
    end
    local ok, err
    if coroutine == nil then
        ok, err = pcall(self.fn)
        self.done = true
    else
        if self.co == nil then
            self.co = coroutine.create(function()
                FPPlan.logPauseSupport()
                self.fn()
            end)
            FPPlan.ownThreads[self.co] = true
        end
        ok, err = coroutine.resume(self.co)
        if coroutine.status(self.co) == "dead" then
            self.done = true
        end
    end
    if not ok then
        self.done = true
        self.plan = nil
        if type(err) == "table" and err.reason ~= nil then
            self.reason = err.reason
        else
            self.reason = "erreur de calcul : " .. tostring(err)
            FPPlan.log("erreur de calcul : %s", tostring(err))
        end
    end
    return self.done
end

function Job:result()
    if not self.done then
        return nil, "calcul en cours"
    end
    if self.plan == nil then
        return nil, self.reason or "aucun plan"
    end
    return self.plan
end

-- (28/11) pause possible dans un pcall (catalogue des manœuvres, appelé protégé) : vérifié une fois ; sinon le
-- catalogue ne fait jamais de pause (une pause refusée y casserait la manœuvre)
function FPPlan.yieldInPcall()
    if FPPlan.yieldPcallOk == nil then
        local ok = false
        if coroutine ~= nil and coroutine.create ~= nil then
            local co = coroutine.create(function()
                pcall(coroutine.yield)
            end)
            local okR = pcall(coroutine.resume, co)
            ok = okR and coroutine.status(co) == "suspended"
        end
        FPPlan.yieldPcallOk = ok
    end
    return FPPlan.yieldPcallOk
end

-- raccourci : tout le calcul d'un coup (tests, petits champs)
function FPPlan.generate(input)
    local job = FPPlan.newJob(input)
    local guard = 0
    while not job:step(100000) and guard < 100000 do
        guard = guard + 1
    end
    return job:result()
end
