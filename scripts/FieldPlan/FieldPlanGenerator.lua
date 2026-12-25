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
FPPlan.GEN_VERSION = 87          -- (23/12 : toutes les machines hors vigne, aucune manœuvre dans le plan : coins de fourrière arrondis au rayon de braquage jusqu'à 45°, sinon point d'arrêt et repère ; passage de tour trop fermé : repère) (20/12 : arracheuse, dégagement de l'entrée dans le plan, avant le parcours) (19/12 : arracheuse, plan neuf : parcours seul dans la largeur d'après les réglages, repère à chaque virage, manœuvres calculées sur place) (19/12 : arracheuse, coins du 1er tour : après les bandes, virage braqué dans le champ toujours pris, plus de retour au coin habituel) (19/12 : arracheuse, coins du 1er tour : repère de fin de ligne au bout de la passe du bord et de chaque bande, pour finir la ligne pour la ramasseuse) (19/12 : arracheuse, coins du 1er tour : passe du bord et bandes finies quand la COUPE arrive au bout, plus calées sur la ramasseuse ; virage dans le champ aussi sur un 1er tour écarté des arbres) (19/12 : arracheuse, coins du 1er tour : après les bandes de dégagement, virage braqué dans le champ coupe baissée vers la ligne suivante, plus de retour dans le coin) (19/12 : arracheuse, ligne finie quand la coupe arrive au bout, plus de prolongement du bout de rang dans le plan) (18/12 nuit : arracheuse, bout de rang prolongé dans la fourrière récoltée jusqu'à ce que la ramasseuse y soit) (18/12 nuit : arracheuse, coins du 1er tour : bandes parties de biais coupe baissée depuis la trace du bord, plus de S ; coupe et ramasseuse comptées, ramasseuse jusqu'au bord, coupe hors du champ permise sans obstacle hors Strict) (18/12 soir : arracheuse, coins du 1er tour dégagés d'abord par 3 bandes en S, puis le coin habituel ; aux coins sans manœuvre droite, recherche pas à pas avant l'arrondi au travail) (18/12 : arracheuse, pointes et goulets suivis par chaque tour avec coins à manœuvre, fond des coins rentrants fini roues sur la culture du tour suivant, tours intérieurs concentriques aux coins rentrants ; tour 2 collé au 1er tour, plus de liseré ; Strict, 1er tour sans débord ; bordure : champ voisin sans culture debout roulable) (17/12 nuit : arracheuse, coins du 1er tour avec le même débord que le tour, reprise un peu plus loin si la machine n'y tient pas, roues sur la culture en dernier recours) (17/12 nuit : contour en dents de scie redressé, bonnes dimensions du champ) (17/12 soir : arracheuse, coins de fourrière en K, passe suivante reprise au début de la culture, recherche pas à pas en dernier recours) (17/12 : arracheuse, pointe couverte et coins de fourrière revus) (16/12 : arracheuse, 1er tour du côté dégagé par les passes d'entrée ; reculs des bandes finis arracheur au bord des couloirs, tracteur derrière) (13/12 nuit : arracheuse, 6 tours de fourrière au moins) (13/12 soir : arracheuse, bandes toujours en travers des couloirs, jamais le long ; 1er tour depuis le bout du dernier recul des deux côtés) (13/12 : arracheuse, 4 bandes le long du bord du 1er tour, chacune reculée jusqu'aux couloirs puis faite en entier, liaisons d'entrée au rayon réel) (08/12 soir : pulvérisateur à rampe, le bord du champ ne replie plus le bras, seul l'obstacle sondé) (08/12 : pulvérisateur à rampe, bras replié pour l'obstacle sondé seulement, plus pour le bord d'un îlot) (07/12 : arracheuse, bandes de l'autre côté si celui du 1er tour n'a pas la place pour toutes) (07/12 : arracheuse, couloirs dans l'axe du dernier tronçon de route du marqueur d'entrée, bandes du côté du 1er tour seulement) (07/12 : pulvérisateur à rampe, limite des bras gardée 3 m après le passage étroit sur un morceau travaillé en marche avant) (07/12 : arracheuse, S par le passage en repli) (07/12 : arracheuse, couloirs d'entrée dans l'axe de la route d'accès, conduits tels quels) (07/12 : arracheuse, entrée des deux côtés) (07/12 : pulvérisateur à rampe, passes en plus bras repliés dans les zones trop étroites pour la rampe) (07/12 : pulvérisateur à rampe, demi-largeur permise des bras posée sur les points : obstacles, bord, îlots) (07/12 : arracheuse, entrée droite) (06/12 : aucun demi-tour de bout de ligne dans le plan, repère seul, calculé sur place) (05/12 : moissonneuse de 5 m de coupe ou plus, 2 passes d'entrée sans l'autre côté) (01/12 : passage au tour de fourrière suivant sans angle droit) (30/11 soir : coins de fourrière au rayon complet d'un outil semi-porté, le tracteur ne sort plus du champ) (30/11 : autres essais du plan à plus de 5 % non fait faits en jeu aussi) (29/11 : récolte de moins de 5 m, coins de fourrière arrondis coupe baissée) (29/11 : récolte de moins de 5 m, nouvel essai jamais sous 4 tours) (29/11 : carré d'entrée en éventail, 2 passes aussi de l'autre côté de l'entrée ; récolte de moins de 5 m, 4 fourrières au moins) (28/11 soir : bout de ligne sans demi-tour valide, passes raccourcies jusqu'à ce qu'il tienne) (28/11 soir : outil replié, décalage lu replié ignoré) (28/11 soir : outil traîné, coin carré avec recul seulement si arrondi et boucle ne passent pas) (28/11 : 1er tour écarté des arbres sans jamais sortir du champ ni du tour d'origine, pointe le long d'une haie) (28/11 : coin en éventail en poche aussi quand le côté suivant est court, passe du bord de 2 m au moins) (28/11 1.3.9.2 : coin en éventail en poche, passe du bord jusqu'au bord, recul, passe décalée d'une largeur jusqu'au bord, recul sur la 1re trace, puis enchaîne le tour) (28/11 : coin en éventail, passe intérieure d'abord, passe du bord en dernier qui enchaîne sur le tour) (28/11 nuit : tolérance 7,5 % non fait, au-delà essai coins droits + un tour de moins) (28/11 soir : coins de fourrière arrondis au rayon du tracteur pour un outil semi-porté, coin droit si l'arrondi passe à plus de 2 largeurs, calcul étalé pour de vrai) (28/11 : pointe d'un tour finie au rayon de l'attelage seul si le rayon avec marge ne passe pas) (28/11 : travail du sol fourrières d'abord, sauf charrue) (28/11 : articulation entre deux parties quelconques de l'outil) (28/11 : outil 3 points libre sur les bras lu semi-porté) (27/11 soir : outil 3 points articulé lu semi-porté) (27/11 : arbres du bord sondés à la hauteur de l'attelage) (26/11 21h50 : arbres du bord sondés jusqu'à 4,5 m de haut) (26/11 21h35 : passes d'entrée suivantes encore 1 m plus courtes) (26/11 21h20 : 1er tour écarté aussi des arbres en dedans du contour lu) (26/11 21h10 : passes d'entrée suivantes 3 m plus courtes) (26/11 21h : récolte, coins droit = deux passes jusqu'au bord puis sortie sur le côté suivant) (26/11 20h30 : carré d'entrée, passe 1 plus longue de 4 m, passes suivantes plus courtes de 4 m) (26/11 19h50 : récolte, tour commencé à l'entrée en s'éloignant du coin voisin, recul hors du champ par l'entrée) (26/11 soir : récolte, 1er tour commencé à l'entrée après le carré d'entrée) (26/11 : coin en éventail de la récolte dessiné aussi aux coins de biais) (25/11 : tours complets dans les pointes étroites et les coins aigus, lignes de bord sans bande oubliée) (24/11 soir : départ dans l'axe sur 12 m) (24/11 : départ du 1er tour dans l'axe de l'arrivée) (23/11 : demi-tours calculés sur place) (19/11) version du générateur rangée avec chaque plan : À AUGMENTER à chaque changement du générateur
FPPlan.DEFAULT_BUDGET = 3000     -- opérations par appel de step sans budget
FPPlan.MAX_OPS_STEP = 4000       -- (28/11) opérations au plus par image même avec horloge : en jeu l'horloge ne bouge
                                 -- pas pendant une image, tout le plan se calculait d'un bloc (jeu figé, « prêt en 1 images »)
FPPlan.ECHO = false              -- hors jeu : copie du journal sur la sortie (tests)
FPPlan.MIN_ISLAND_AREA = 5       -- m² : îlot plus petit ignoré
FPPlan.BOUNDARY_TOL = 0.5        -- m : simplification du contour (17/11 : 0,5 m, le contour relevé du jeu est bruité)
-- [FP-DEBUT contour-dents-de-scie]
FPPlan.ZIGZAG_EDGE = 8.0         -- (17/12) m : dents de scie du contour, arêtes au plus de cette longueur (FPPlanGeometry.dezigzag)
FPPlan.ZIGZAG_TOL = 2.5          -- (17/12) m : ... dents à moins de cet écart de l'enveloppe côté champ retirées
-- [FP-FIN contour-dents-de-scie]
-- [FP arracheuse-coin-debord] réglage Strict (limité au champ) : input.strict, ou bordure du Strict (FPPlanBorder.strictOutside)
function FPPlan.isStrict(input)
    if input == nil then
        return false
    end
    if input.strict == true then
        return true
    end
    return input.outside ~= nil and FPPlanBorder ~= nil and input.outside == FPPlanBorder.strictOutside
end
FPPlan.DEFAULT_OVERLAP = 0.1     -- m : chevauchement par défaut (passes et fourrières)

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
function FPPlan.log(fmt, ...)
    -- calcul étalé sans coroutine : lignes gardées par unité, écrites une seule fois à la fin (voir FPPlan.memoCall)
    local rp = FPPlan.rp
    if rp ~= nil and rp.buf ~= nil then
        local ok, line = pcall(string.format, fmt, ...)
        rp.buf[#rp.buf + 1] = ok and line or tostring(fmt)
        return
    end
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
-- (01/12) sonde d'obstacles fixes du plan ; vigne : les pieds de vigne ne comptent pas (rangs = îlots du plan, au
-- centimètre), sinon la sonde de 1,1 m les touchait au bout de chaque rang (parcelle 249 : tous les demi-tours refusés,
-- « obstacle (grape singleton) »)
function FPPlan.obstacleProbe(input, d)
    local f = type(input.obstacleAt) == "function" and input.obstacleAt or nil
    if f ~= nil and d ~= nil and d.vine ~= nil then
        return function(x, z, half, high)
            return f(x, z, half, high, true)
        end
    end
    return f
end

-- (04/12) vigne : relevé des obstacles autour de la vigne (muret, haie, arbres), traces actives seulement, une fois
-- par champ et par partie, cases de 1 m sur le cadre du contour + 10 m (pieds de vigne exclus) ; étalé sur les
-- images du calcul (VINE_OBST_CELLS sondes par image, FPPlan.vineObstStep) ; une ligne par z : morceaux de x refusés
FPPlan.vineObstTraced = {}
FPPlan.vineObstJob = nil
FPPlan.VINE_OBST_CELLS = 120
function FPPlan.traceVineObstacles(input, d)
    if ADTraces == nil or ADTraces.isOn == nil or not ADTraces.isOn() or FPPlan.vineObstJob ~= nil then
        return
    end
    local probe = FPPlan.obstacleProbe(input, d)
    local b = d.boundary
    if probe == nil or type(b) ~= "table" or #b < 3 then
        return
    end
    local x0, z0, x1, z1 = math.huge, math.huge, -math.huge, -math.huge
    local t = {}
    for _, p in ipairs(b) do
        x0, z0, x1, z1 = math.min(x0, p.x), math.min(z0, p.z), math.max(x1, p.x), math.max(z1, p.z)
        t[#t + 1] = string.format("(%.1f, %.1f)", p.x, p.z)
    end
    local key = string.format("%.0f|%.0f|%.0f|%.0f", x0, z0, x1, z1)
    if FPPlan.vineObstTraced[key] then
        return
    end
    FPPlan.vineObstTraced[key] = true
    local M = 10
    x0, z0, x1, z1 = math.floor(x0 - M), math.floor(z0 - M), math.ceil(x1 + M), math.ceil(z1 + M)
    FPPlan.vineObstJob = { probe = probe, x0 = x0, x1 = x1, z1 = z1, z = z0, x = x0, runs = {} }
    FPPlan.log("vigne : relevé des obstacles x %d..%d, z %d..%d (cases de 1 m, contour %s)", x0, x1, z0, z1, table.concat(t, " "))
end

-- une part du relevé (appelé à chaque image du calcul)
function FPPlan.vineObstStep()
    local j = FPPlan.vineObstJob
    if j == nil then
        return
    end
    local n = 0
    while n < FPPlan.VINE_OBST_CELLS do
        if j.x > j.x1 then
            if j.cur ~= nil then
                j.runs[#j.runs + 1] = string.format("%d-%d %s", j.cur[1], j.cur[2], tostring(j.curWhat))
            end
            if #j.runs > 0 then
                FPPlan.log("vigne obstacles z=%d : %s", j.z, table.concat(j.runs, " ; "))
            end
            j.runs, j.cur, j.curWhat = {}, nil, nil
            j.z, j.x = j.z + 1, j.x0
            if j.z > j.z1 then
                FPPlan.log("vigne : relevé des obstacles fini")
                FPPlan.vineObstJob = nil
                return
            end
        end
        local ok, what = pcall(j.probe, j.x + 0.5, j.z + 0.5, 0.5)
        what = ok and what or nil
        if what ~= nil and j.cur ~= nil and what == j.curWhat then
            j.cur[2] = j.x
        else
            if j.cur ~= nil then
                j.runs[#j.runs + 1] = string.format("%d-%d %s", j.cur[1], j.cur[2], tostring(j.curWhat))
            end
            j.cur, j.curWhat = nil, nil
            if what ~= nil then
                j.cur, j.curWhat = { j.x, j.x }, what
            end
        end
        j.x = j.x + 1
        n = n + 1
    end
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
FPPlan.REPLAY_BUDGET_MS = 10 -- ms de calcul par image au moins (rejouer la suite coûte : un budget plus court n'avance pas)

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

-- écrit les lignes gardées pendant un pas fini du calcul étalé
function FPPlan.flushLogs(buf)
    for _, l in ipairs(buf or {}) do
        FPPlan.log("%s", l)
    end
end

local function run(job, tick)
    local input = job.input
    local d, why = prepare(input)
    if d == nil then
        error({ reason = why })
    end
    -- [FP-DEBUT plan-parcours-arracheuse] arracheuse : plan neuf, parcours seul (FieldPlanCourse.lua), aucune manœuvre
    -- calculée ni vérifiée dans le plan
    if d.rootEntry and d.vine == nil and FPPlanCourse ~= nil then
        job.plan = FPPlanCourse.build(job, d, input, tick)
        job.progress = 1
        return
    end
    -- [FP-FIN plan-parcours-arracheuse]
    local geo = FPPlanGeometry
    local rowsM = FPPlanRows
    local warnings = d.warnings
    local nV = #d.vehicles
    local vineLanes = nil
    if d.vine ~= nil then
        -- (01/12) vigne : aucune fourrière, lignes dans le sens des rangs, demi-tours au bout des rangs
        d.headlandCount, d.headlandFirst, d.angle = 0, false, d.vine.angle
        d.entrySquare = false -- (02/12) vendangeuse : jamais de carré d'entrée dans une vigne
        -- (05/12, vigne 249 : plan calculé deux fois, une par sens des tours, pour le même résultat) vigne : aucun tour,
        -- un seul calcul
        if FPPlanDirection ~= nil and d.dirMode == FPPlanDirection.AUTO then
            d.dirMode = nil
        end
        FPPlan.log("vigne dans le champ : %d rangs, plan de vigne (aucune fourrière, lignes entre les rangs)", #d.vine.rows)
        FPPlan.traceVineObstacles(input, d)
        -- (01/12, vigne 249 : demi-tours tous « dans un ilot » au bord du couloir) les manœuvres comptaient un tracteur
        -- de 2,8 m (largeur par défaut) dans un couloir de 3 m : tracteur compté à la place libre du couloir
        local v1 = d.vehicles[1]
        -- (02/12) outil traîné : pas de manœuvre en Y, demi-tour en avant vers un couloir plus loin (FPPlanVines.SKIP_MAX_TRAILED)
        d.vine.trailed = type(v1.hitch) == "table" and v1.hitch.kind ~= "porte" or nil
        -- (04/12, vigne 249, Berthoud WinAir 9,5 m : demi-tours refusés « dans un ilot » / muret, pulvé compté comme
        -- un bloc de 9,5 m) pulvé de vigne : bras aériens au-dessus des rangs, manœuvres à la largeur de la cuve
        -- (largeur de la machine lue dans le jeu, sinon FPPlanVines.TANK_DEFAULT)
        local wv = tonumber(v1.width) or 0
        if d.vine.wide and d.vine.trailed and d.vineKind == "traitement" then
            local bw = tonumber(v1.hitch.tankWidth) or FPPlanVines.TANK_DEFAULT
            if bw < wv and (type(v1.hitch.bodyWidth) ~= "number" or v1.hitch.bodyWidth > bw) then
                local hc = {}
                for k, v in pairs(v1.hitch) do
                    hc[k] = v
                end
                hc.bodyWidth = bw
                v1.hitch = hc
                FPPlan.log("vigne : pulvé à bras aériens (%.1f m de travail) : manœuvres à la largeur de la cuve, %.1f m", wv, bw)
            end
        end
        -- (03/12) outil porté derrière qui peut reculer : couloir voisin, demi-tour en 3 temps (FPPlanVines, rearY)
        local bm0 = tonumber(v1.backMarker)
        d.vine.rearY = d.vineKind == "sol" and not d.vine.trailed and d.vine.side == nil and not d.vine.straddle and v1.canReverse ~= false
            and bm0 ~= nil and bm0 < 0 or nil
        if d.vine.rearY then
            FPPlan.log("vigne : outil derrière, marche arrière permise : couloir voisin, demi-tour en 3 temps")
        end
-- [FP-DEBUT Vigne-tracteur-axe]
        -- (05/12, vigne 249, Fendt 207 V + Mercury « decalage 0.6 » : fin des demi-tours et passes à côté de l'axe du
        -- couloir) vigne : le tracteur roule au milieu du couloir, tous les outils (plus seulement la prétailleuse) :
        -- décalage latéral de l'outil ignoré
        if (tonumber(v1.offsetX) or 0) ~= 0 and d.vine.side == nil then
            FPPlan.log("vigne : tracteur au milieu du couloir (décalage de l'outil %.1f m ignoré)", tonumber(v1.offsetX) or 0)
            v1.offsetX = 0
        end
-- [FP-FIN Vigne-tracteur-axe]
        if d.vine.side ~= nil then
            -- (02/12) prétailleuse : le tracteur roule au milieu du couloir, l'outil d'un côté atteint le rang
            FPPlan.log("vigne : prétailleuse : tracteur au milieu du couloir (décalage de l'outil %.1f m ignoré)", tonumber(v1.offsetX) or 0)
            v1.offsetX = 0
            -- (02/12 soir) brosses sur le rang, à FPPlanVines.SIDE_REACH du tracteur : comptées dans les demi-tours
            v1.sideToolX = d.vine.side == "left" and FPPlanVines.SIDE_REACH or -FPPlanVines.SIDE_REACH
        end
        -- (02/12) vigne, outil porté : demi-tours braqués à fond (rayon du tracteur + TURN_MARGIN), pas la marge des
        -- attelages lourds (x 1,25 + 0,5 : 4,6 m pour 3,3 m, demi-tours refusés au bout côté muret, vigne 249)
        -- (03/12, vigne 249 : Rex + WinAir semi-porté, demi-tours faits à la main braqués à fond, tracteur 7,9 m au plus
        -- au-delà des pieds, rayon 5,7 m du plan refusé partout côté muret) outil traîné aussi
        local r0 = tonumber(v1.tractorRadius)
        if r0 ~= nil and r0 > 0 and r0 + FPPlanVines.TURN_MARGIN < d.radius then
            FPPlan.log("vigne : demi-tours braqués à fond : rayon %.2f m (tracteur %.1f + %.2f) au lieu de %.1f m", r0 + FPPlanVines.TURN_MARGIN, r0, FPPlanVines.TURN_MARGIN, d.radius)
            d.radius = r0 + FPPlanVines.TURN_MARGIN
            d.cornerRadius = math.min(d.cornerRadius, d.radius)
        end
        if v1.tractor == nil then
            v1.tractor = { width = d.vine.spacing - 2 * FPPlanVines.ROW_HALF - 0.3 }
            -- (03/12, vigne 249 : demi-tours à la main avec l'arrière du tracteur encore dans le rang) tracteur vigneron
            -- plus étroit que la place du couloir : sa largeur du jeu
            local tw = tonumber(v1.tractorWidth)
            if tw ~= nil and tw > 0.8 and tw < v1.tractor.width then
                v1.tractor.width = tw
            end
            FPPlan.log("vigne : tracteur compté %.1f m de large pour les demi-tours (place du couloir)", v1.tractor.width)
        end
    end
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
    if FPPlan.isStrict(input) then
        outerOverlap = 0 -- [FP plan-tour2-colle] (18/12) Strict : pas de bordure praticable, l'outil s'arrête au contour
    end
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
    job.progress = 0.03 -- (01/12) avancement affiché au HUD : le gros du calcul est l'ordre et les demi-tours (O.region)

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
        if d.vine == nil then
            warnings[#warnings + 1] = "aucune fourrière : les demi-tours sortiront du champ"
        end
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
    job.progress = 0.06

    -- 4. bandes par véhicule, îlots, passes, blocs
    local frame = rowsM.frame(angle)
    frame.pipeSide = d.vine == nil and FPPlanHarvest ~= nil and FPPlanHarvest.side(input) or nil -- (récolte) lignes en circuit, goulotte vers le récolté, voir FieldPlanHarvest.lua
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
        if d.vine ~= nil then
            if i == 1 then
                local why
                blocks, why, vineLanes = FPPlanVines.blocks(d.vine, v.width, d.radius, d.boundary, v.backMarker,
                    FPPlan.obstacleProbe(input, d)) -- (01/12) bouts de rangs : muret, poteaux
                if blocks == nil then
                    error({ reason = why })
                end
            end
        elseif b ~= nil and b.n > 0 and b.hi > b.lo then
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
        perV[i] = { id = v.id, width = v.width, offsetX = v.offsetX, sideToolX = v.sideToolX, hitch = v.hitch, tractor = v.tractor, frontMarker = v.frontMarker,
            backMarker = v.backMarker, canReverse = v.canReverse, rings = myRings, islands = myIslands, blocks = blocks, square = (i == 1 and d.entrySquare) }
        FPPlan.log("véhicule %s (%.1f m) : %d tour(s), %d bloc(s), %d îlot(s)", v.id, v.width, #myRings, #blocks, #myIslands)
    end
    job.progress = 0.08
    -- (01/12) morceaux attendus pour l'avancement (O.region) : par sens essayé et par véhicule, entrée + tours + îlots +
    -- lignes (deux ordres essayés) ; estimation, l'avancement ne dépasse jamais 97 % avant la fin
    do
        local units = 0
        for _, pv in ipairs(perV) do
            local rows = 0
            for _, b in ipairs(pv.blocks or {}) do
                rows = rows + (b.rows ~= nil and #b.rows or 0)
            end
            units = units + 1 + #(pv.rings or {}) + #(pv.islands or {}) + rows * 2
        end
        local dirs = (FPPlanDirection ~= nil and d.dirMode == FPPlanDirection.AUTO) and 2 or 1
        job.progressUnits = math.max(1, units * dirs)
    end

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
    if d.vine ~= nil then
        for _, poly in ipairs(FPPlanVines.rowPolys(d.vine)) do
            islandPolys[#islandPolys + 1] = poly -- rangs : interdits aux manœuvres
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
        outerOverlap = outerOverlap, -- [FP arracheuse-coin-debord] débord du 1er tour (le tour lui-même roule là)
        strict = FPPlan.isStrict(input) or nil, -- [FP arracheuse-coin-debord] Strict : sortie du champ interdite
        obstacleAt = FPPlan.obstacleProbe(input, d), -- (21/11, 1.1.9.7) manœuvres : poteaux, arbres (FieldPlanManeuverCheck.sweep) ; (01/12) vigne : sans les pieds de vigne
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
        vine = d.vine, -- (01/12) vigne : demi-tours finis dans l'axe du rang (FieldPlanOrder.callCatalog)
        -- [FP-DEBUT arracheuse-demi-tours] arracheuse : entrée en bandes et demi-tours (FieldPlanOrder lit job.rootEntry)
        rootEntry = d.rootEntry,
        -- [FP-FIN arracheuse-demi-tours]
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
            -- (30/11 soir) une unité de calcul par véhicule et par sens : ses avertissements à part, rendus avec elle
            -- (calcul étalé sans coroutine : une unité finie n'est pas refaite, voir FPPlan.memoCall)
            local function unitFn()
                sh.warnings = {}
                local wps, st = FPPlanOrder.assemble(sh, p, tick)
                return wps, st, sh.warnings
            end
            local asmSig = string.format("asm|%s|%d", tostring(cw), i)
            if FPPlan.rp ~= nil then
                FPPlan.rp.asmKey = asmSig
            end
            local okU, wps, st, added = FPPlan.memoCall(asmSig, false, unitFn)
            if FPPlan.rp ~= nil and FPPlan.rp.frees ~= nil then
                FPPlan.rp.frees[asmSig], FPPlan.rp.frees[asmSig .. "|B"] = nil, nil
            end
            sh.warnings = warn
            if not okU then
                error(wps, 0)
            end
            for _, w in ipairs(added or {}) do
                warn[#warn + 1] = w
            end
            out[i] = { pv = pv, wps = wps, maneuvers = st }
        end
        out.rings, out.islands = ringsCw, islandsCw
        return out
    end
    -- (30/11 soir) suite du calcul (ordre, demi-tours, couverture) : rejouée à chaque image par le calcul étalé sans
    -- coroutine ; le début (fourrières, angle, lignes) n'est fait qu'une fois
    local warnBase = #warnings -- [FP plan-bras] avertissements d'avant la suite (la suite est rejouée)
    local function finish()
    -- [FP-DEBUT plan-bras] suite rejouée plusieurs fois : ses avertissements ne sont comptés qu'une fois
    for k = #warnings, warnBase + 1, -1 do
        warnings[k] = nil
    end
    -- [FP-FIN plan-bras]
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
    -- [FP-DEBUT plan-bras] pulvérisateur à rampe : demi-largeur permise de chaque bras le long du plan (obstacles
    -- fixes, bord du champ, îlots), voir FieldPlanArms.lua. Calcul par paquets gardés (calcul étalé) ; rien n'est
    -- écrit sur les points ici (la suite peut être rejouée) ; une erreur laisse les bras ouverts, le plan est gardé
    -- [FP-DEBUT plan-etroit] pulvérisateur à rampe : passes en plus dans les zones du champ trop étroites pour la rampe
    -- ouverte (FieldPlanNarrow.lua). Calcul étalé : une unité gardée pour le tout, faite d'unités courtes (mesure de
    -- couverture du plan d'origine, puis celles de FieldPlanNarrow : zones, place autour, chemins, essais de passe,
    -- pose) ; entre deux unités le calcul peut s'arrêter jusqu'à l'image suivante. Rien n'est changé dans les points
    -- d'origine ; une erreur laisse le plan tel quel
    local narrow = nil
    if d.arms and FPPlanNarrow ~= nil and FPPlanNarrow.ON and FPPlanNarrow.compute ~= nil and FPPlanArms ~= nil and FPPlanCoverage ~= nil then
        local function narrowCall(sig, fn, ...)
            local okU, r = FPPlan.memoCall(sig, false, fn, ...)
            if not okU then
                error(r, 0)
            end
            return r
        end
        local function narrowUnit()
            -- la grille et les totaux rendus par cette unité sont les mêmes tables d'une image à l'autre : les passes
            -- posées (unité « pose » de FieldPlanNarrow) y restent comptées
            local m0 = narrowCall("etroit|mesure", function()
                local covIn = {}
                for i, a in ipairs(assembled) do
                    covIn[i] = { width = a.pv.width, waypoints = a.wps }
                end
                local c, g, n = FPPlanCoverage.measure(d.boundary, islandPolys, covIn, tick)
                return { cov = c, grid = g, cnt = n }
            end)
            local cov0, grid0, cnt0 = m0.cov, m0.grid, m0.cnt
            local out = { cov = cov0, grid = grid0, cnt = cnt0, wps = {}, logs = {}, passes = 0 }
            for i, a in ipairs(assembled) do
                local hitchN = a.pv.hitch
                if a.pv.canReverse == false then
                    out.logs[#out.logs + 1] = string.format("passes étroites : véhicule %s sans marche arrière, aucune passe en plus", tostring(a.pv.id))
                elseif not (type(hitchN) == "table" and type(hitchN.bodyWidth) == "number") then
                    -- en marche arrière : outil traîné, c'est lui qui suit la trace (son arrière dépasse d'une demi-
                    -- longueur d'outil) ; sinon le tracteur la suit et l'outil dépasse derrière lui (repères de l'outil)
                    local trailedN = type(hitchN) == "table" and (hitchN.kind == "traine" or hitchN.kind == "semiporte" or hitchN.kind == "semi-porte")
                        and (tonumber(hitchN.L) or 0) >= 0.5
                    local fmN, bmN = tonumber(a.pv.frontMarker), tonumber(a.pv.backMarker)
                    local rearN = trailedN and 1 or 3
                    if fmN ~= nil and bmN ~= nil and fmN > bmN + 0.1 then
                        rearN = trailedN and (fmN - bmN) / 2 or math.max(0, -bmN)
                    end
                    local resN = FPPlanNarrow.compute({ half = a.pv.width / 2, radius = d.radius, wps = a.wps, boundary = d.boundary, islands = islandPolys,
                        obstacleAt = FPPlan.obstacleProbe(input, d), obstacleHigh = tonumber(input.obstacleHigh), dubins = geo.dubins, rear = rearN,
                        id = i, call = narrowCall, tick = tick }, grid0, cnt0, cov0)
                    for _, line in ipairs(resN.logs) do
                        out.logs[#out.logs + 1] = line
                    end
                    if #resN.passes > 0 then
                        out.wps[i] = FPPlanNarrow.splice(a.wps, resN.passes)
                        out.passes = out.passes + #resN.passes
                    end
                end
            end
            return out
        end
        local okN, resN = FPPlan.memoCall("etroit", false, narrowUnit)
        if okN then
            narrow = resN
        else
            FPPlan.log("passes étroites : calcul impossible (%s), plan gardé sans elles", tostring(resN))
        end
    end
    -- [FP-FIN plan-etroit]
    local armsRes = nil
    if d.arms and FPPlanArms ~= nil and FPPlanArms.compute ~= nil then
        armsRes = {}
        local function armsCall(sig, fn, ...)
            local okU, r = FPPlan.memoCall(sig, false, fn, ...)
            if not okU then
                error(r, 0)
            end
            return r
        end
        for i, a in ipairs(assembled) do
            local hitchA = a.pv.hitch
            if type(hitchA) == "table" and type(hitchA.bodyWidth) == "number" then
                FPPlan.log("bras %s : machine étroite (%.1f m), pas de rampe à replier", tostring(a.pv.id), hitchA.bodyWidth)
            else
                local okA, res = pcall(FPPlanArms.compute, { id = i, half = a.pv.width / 2, boundary = d.boundary, islands = islandPolys,
                    probe = type(input.armsProbe) == "function" and input.armsProbe or nil, call = armsCall },
                    (narrow ~= nil and narrow.wps[i] ~= nil) and narrow.wps[i] or a.wps) -- [FP plan-etroit] points avec les passes en plus
                if okA then
                    armsRes[i] = res
                elseif res == FPPlan.PAUSE then
                    error(FPPlan.PAUSE, 0)
                else
                    FPPlan.log("bras %s : calcul impossible (%s), bras laissés ouverts", tostring(a.pv.id), tostring(res))
                end
            end
        end
    end
    -- [FP-FIN plan-bras]
    local perVehicle = {}
    local covInput = {}
    local man = { count = 0, reverse = 0, invalid = 0, shortened = 0 }
    for i, a in ipairs(assembled) do
        local pv, wps, st = a.pv, a.wps, a.maneuvers
        -- [FP-DEBUT plan-etroit] points du véhicule avec les passes en plus
        if narrow ~= nil and narrow.wps[i] ~= nil then
            wps = narrow.wps[i]
        end
        -- [FP-FIN plan-etroit]
        if d.chopper and FPPlanUnloadSide ~= nil then
            FPPlanUnloadSide.mark(wps, FPPlanHarvest ~= nil and FPPlanHarvest.side(input) or nil, dirInfo ~= nil and dirInfo.pipeToCrop == true, clockwise) -- (18/11) ensileuse ; (22/11) côté sur les tours selon le sens : côté de la benne prévu, voir FieldPlanUnloadSide.lua
        elseif dirInfo ~= nil and dirInfo.pipeToCrop then
            FPPlanDirection.markPipeCrop(wps) -- (18/11) moissonneuse : goulotte côté culture sur les fourrières
        end
        -- [FP-DEBUT plan-bras] demi-largeurs permises écrites sur les points (armL, armR)
        if armsRes ~= nil and armsRes[i] ~= nil then
            local nArm = FPPlanArms.apply(wps, armsRes[i])
            for _, line in ipairs(FPPlanArms.describe(armsRes[i], tostring(pv.id))) do
                FPPlan.log("%s", line)
            end
            FPPlan.log("bras %s : %d point(s) du plan sur %d avec une demi-largeur réduite", tostring(pv.id), nArm, #wps)
        end
        -- [FP-FIN plan-bras]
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
    job.progress = 0.97

    -- 6. couverture
    -- (03/12) prétailleuse entrée essieu au premier pied (FPPlanOrder.sideEntryAdvance) : début de rang travaillé en
    -- finissant le virage, compté comme une passe
    if d.vine ~= nil then
        local n0 = #covInput
        for i = 1, n0 do
            local a = assembled[i]
            local sc = a ~= nil and a.maneuvers ~= nil and a.maneuvers.sideCover or nil
            if type(sc) == "table" and #sc > 0 then
                local strips = {}
                for k, s4 in ipairs(sc) do
                    strips[#strips + 1] = { x = s4[1], z = s4[2], lower = true, row = "entree" .. k }
                    strips[#strips + 1] = { x = s4[3], z = s4[4], raise = true, row = "entree" .. k }
                end
                covInput[#covInput + 1] = { width = covInput[i].width, waypoints = strips }
            end
        end
    end
    local cov
    if d.vine ~= nil and vineLanes ~= nil and #vineLanes > 0 then
        local outer, holes = FPPlanVines.coverArea(d.vine, vineLanes, d.vehicles[1].width)
        cov = FPPlanCoverage.measure(outer, holes, covInput, tick, 0.5) -- couloirs seulement, cases fines
    else
        -- [FP-DEBUT plan-bras] grille gardée le temps du relevé des zones non faites (pulvérisateur à rampe)
        local covGrid, covCnt
        -- [FP-DEBUT plan-etroit] couverture déjà mesurée avec les passes en plus (pas mesurée deux fois)
        if narrow ~= nil then
            cov, covGrid, covCnt = narrow.cov, narrow.grid, narrow.cnt
            for _, line in ipairs(narrow.logs) do
                FPPlan.log("%s", line)
            end
        else
            cov, covGrid, covCnt = FPPlanCoverage.measure(d.boundary, islandPolys, covInput, tick)
        end
        -- [FP-FIN plan-etroit]
        if d.arms and FPPlanArms ~= nil and FPPlanArms.missedZones ~= nil then
            local okZ, zones = pcall(FPPlanArms.missedZones, covGrid, covCnt)
            if okZ then
                FPPlan.log("zones non faites d'au moins %d m² : %d", FPPlanArms.ZONE_MIN, #zones)
                for k, z in ipairs(zones) do
                    if k > FPPlanArms.ZONE_MAX then
                        break
                    end
                    FPPlan.log("zone non faite %d : %.0f m², environ %.0f m x %.0f m, centre (%.1f, %.1f)", k, z.area, z.length, z.width, z.x, z.z)
                end
            else
                FPPlan.log("zones non faites : relevé impossible (%s)", tostring(zones))
            end
        end
        -- [FP-FIN plan-bras]
    end
    FPPlan.log("couverture : champ %.0f m², travaillé %.0f, manqué %.0f, double %.0f, hors champ %.0f",
        cov.field, cov.worked, cov.missed, cov.overlap, cov.outside)
    -- (01/12) vigne : outil baissé LOWER_BEFORE m avant le premier piquet (FPPlanVines.lateLower)
    if d.vine ~= nil and vineLanes ~= nil then
        local nLate = 0
        for _, pv in pairs(perVehicle) do
            nLate = nLate + FPPlanVines.lateLower(pv.waypoints, d.vine, vineLanes)
        end
        FPPlan.log("vigne : %d baisse(s) d'outil avancée(s) à %.1f m avant le premier piquet", nLate, FPPlanVines.LOWER_BEFORE)
        -- (02/12 soir) prétailleuse : passes droites rapprochées du rang de l'outil (demi-tours et ordre inchangés)
        if d.vine.side ~= nil and not d.vine.straddle then
            local nSide = 0
            for _, pv in pairs(perVehicle) do
                nSide = nSide + FPPlanVines.sideShift(pv.waypoints, d.vine)
            end
            FPPlan.log("vigne : prétailleuse à %s : %d passe(s) décalée(s) de %.2f m vers le rang (tracteur à %.2f m du rang)",
                d.vine.side == "right" and "droite" or "gauche", nSide, FPPlanVines.sideShiftOf(d.vine), d.vine.spacing / 2 - FPPlanVines.sideShiftOf(d.vine))
        end
    end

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
        -- [FP-DEBUT plan-ilots] contours des îlots gardés avec le plan : la tâche les évite (opts.islands)
        islands = (function()
            local t = {}
            for k, isl in ipairs(d.islands) do
                local c = {}
                for i, p in ipairs(isl.poly) do
                    c[i] = { x = p.x, z = p.z }
                end
                t[k] = c
            end
            return t
        end)(),
        -- [FP-FIN plan-ilots]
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
        vine = d.vine ~= nil or nil, -- (01/12) plan de vigne (FieldPlanVines.lua)
        rootHarvest = d.rootEntry == true or nil, -- [FP arracheuse-plan] plan d'arracheuse : aperçus des demi-tours cachés
        vineStraddle = d.vine ~= nil and d.vine.straddle == true or nil, -- (02/12) vendangeuse : lignes sur les rangs
        vineGen = d.vine ~= nil and FPPlanVines.PLAN_VERSION or nil, -- (01/12) version du plan de vigne (FieldPlanStale.sameInput)
        direction = dirInfo, -- (18/11) { mode, clockwise, name, reason, pipeToCrop, windrowOut } (FieldPlanDirection.lua)
    }
    job.progress = 1
    end
    if job.replay ~= nil then
        job.cont = finish
        return
    end
    finish()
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
-- (30/11 soir) écrite à chaque calcul : la ligne unique pouvait partir avant l'ouverture du journal
function FPPlan.logPauseSupport()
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
    job.runFn = function()
        run(job, tick)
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

-- autres essais possibles pour ce calcul (voir FPPlan.retryIfMissed)
function FPPlan.retryList(input)
    -- autres essais, dans l'ordre : coins droits (réglage « auto » seulement), un tour de fourrière de moins (petit
    -- champ où les tours ajoutés pour le demi-tour mangent le centre)
    local tries = {}
    if input.vine ~= nil then
        return tries -- (01/12) vigne : ni coin ni fourrière à changer
    end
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
    if input.rootEntry == true and FPPlanPreview ~= nil then
        hMin = math.max(hMin, tonumber(FPPlanPreview.ROOT_HEADLANDS) or 0) -- [FP arracheuse-fourriere-6-tours] jamais sous 6 tours
    end
    if hc > math.max(2, hMin) then -- [FP Fourriere-4-tours 1.4.4.1] jamais sous le minimum
        tries[#tries + 1] = { what = string.format("%d tours de fourrière au lieu de %d", hc - 1, hc), set = function(t) t.headlandCount = hc - 1 end }
        if #tries == 2 then
            tries[#tries + 1] = { what = string.format("coins droits et %d tours de fourrière", hc - 1), last = true,
                set = function(t) t.cornerStyle = "droit"; t.headlandCount = hc - 1 end }
        end
    end
    return tries
end

function FPPlan.retryIfMissed(job, tick)
    local best = job.plan
    local share = missedShare(best)
    if best == nil or share <= FPPlan.MISSED_MAX_SHARE then
        return
    end
    local input = job.input
    local tries = FPPlan.retryList(input)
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
    if coroutine == nil and not self.oneShot then
        return self:stepReplay(clock) -- (30/11 soir) calcul étalé sans coroutine
    elseif coroutine == nil then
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

-- (30/11 soir) calcul étalé sans coroutine : un pas par image (voir FPPlan.memoCall)
-- étapes : « debut » (fourrières, angle, lignes : une image), « suite » (ordre et demi-tours, rejouée), puis les
-- autres essais d'un plan à plus de 5 % non fait (FPPlan.retryList), chacun avec son début et sa suite
function Job:stepReplay(clock)
    if FPPlan.vineObstJob ~= nil then
        pcall(FPPlan.vineObstStep)
    end
    local t0 = clock ~= nil and clock() or nil
    local done = self:stepReplay0(clock)
    local st = self.replay
    if t0 ~= nil and st ~= nil then
        local ms = (clock() - t0) * 1000
        st.sumMs = (st.sumMs or 0) + ms
        if ms > (st.maxMs or 0) then
            st.maxMs = ms
        end
        if done then
            FPPlan.log("calcul étalé : %.1f s de calcul en tout, image la plus longue %.0f ms", st.sumMs / 1000, st.maxMs or 0)
        end
    end
    return done
end

function Job:stepReplay0(clock)
    local st = self.replay
    if st == nil then
        st = { phase = "debut", frames = 0, input0 = self.input }
        self.replay = st
        FPPlan.log("calcul étalé : pas de coroutine dans le jeu, calcul par unités rejouées")
    end
    st.frames = st.frames + 1
    local function fail(err)
        FPPlan.rp = nil
        self.done = true
        self.plan = nil
        if type(err) == "table" and err.reason ~= nil then
            self.reason = err.reason
        else
            self.reason = "erreur de calcul : " .. tostring(err)
            FPPlan.log("erreur de calcul : %s", tostring(err))
        end
        return true
    end
    local function finishAll(best, share)
        self.input = st.input0
        self.plan = best
        if st.tries ~= nil then
            if share > FPPlan.MISSED_TOLERANCE then
                FPPlan.log("ATTENTION plan : %.1f %% du champ non fait malgré les autres essais (au-delà de la tolérance de %.1f %%)", share * 100,
                    FPPlan.MISSED_TOLERANCE * 100)
            elseif share > FPPlan.MISSED_MAX_SHARE then
                FPPlan.log("plan : %.1f %% du champ non fait, dans la tolérance de %.1f %%", share * 100, FPPlan.MISSED_TOLERANCE * 100)
            end
        end
        FPPlan.log("calcul étalé : fini en %d image(s), %d unité(s)%s", st.frames, st.units or 0,
            (st.diverged or 0) > 0 and string.format(", %d reprise(s) de déroulement", st.diverged) or "")
        self.done = true
        return true
    end
    -- essai suivant de la liste (ou fin) ; best/share : meilleur plan jusqu'ici
    local function nextTry()
        while true do
            st.tryIndex = (st.tryIndex or 0) + 1
            local try = st.tries[st.tryIndex]
            if try == nil or st.share <= FPPlan.MISSED_MAX_SHARE or (try.last and st.share <= FPPlan.MISSED_TOLERANCE) then
                return finishAll(st.best, st.share)
            end
            FPPlan.log("plan : %.1f %% du champ non fait (plus de %d %%) : nouvel essai, %s", st.share * 100, FPPlan.MISSED_MAX_SHARE * 100, try.what)
            local again = {}
            for k, v in pairs(st.input0) do
                again[k] = v
            end
            try.set(again)
            self.input = again
            self.plan = nil
            st.try = try
            st.phase = "debut"
            return false
        end
    end
    -- un run (début + suite) vient de finir (plan ou échec d'un autre essai)
    local function runDone(ok)
        if st.tries == nil then
            -- premier calcul
            local best = self.plan
            local share = missedShare(best)
            if best == nil or share <= FPPlan.MISSED_MAX_SHARE then
                return finishAll(best, share)
            end
            local tries = FPPlan.retryList(st.input0)
            if #tries == 0 then
                FPPlan.log("ATTENTION plan : %.1f %% du champ non fait (plus de %d %%) : pas d'autre essai possible",
                    share * 100, FPPlan.MISSED_MAX_SHARE * 100)
                return finishAll(best, share)
            end
            st.tries, st.best, st.share = tries, best, share
            return nextTry()
        end
        local other = ok and self.plan or nil
        local share2 = missedShare(other)
        if other ~= nil and share2 < st.share then
            FPPlan.log("plan : %s gardé : %.1f %% non fait (au lieu de %.1f %%)", st.try.what, share2 * 100, st.share * 100)
            st.best, st.share = other, share2
        else
            FPPlan.log("plan : %s pas mieux (%s)", st.try.what, other ~= nil and string.format("%.1f %%", share2 * 100) or "échec")
        end
        return nextTry()
    end

    if st.phase == "debut" then
        self.cont = nil
        st.rp = { level = { seq = 0, memo = {} }, fresh = 0, job = self } -- (01/12) job : avancement (O.region)
        local ok, err = pcall(self.runFn)
        if not ok then
            if st.tries == nil then
                return fail(err)
            end
            return runDone(false)
        end
        if self.cont == nil then
            return runDone(true) -- fini sans suite
        end
        st.phase = "suite"
        return false
    end
    -- suite : rejouée, les unités finies gardées
    local rp = st.rp
    rp.level.seq = 0
    rp.fresh = 0
    rp.clock = clock
    rp.t0 = clock ~= nil and clock() or 0
    rp.budget = math.max(self.budget or 0, FPPlan.REPLAY_BUDGET_MS)
    rp.buf = {}
    FPPlan.rp = rp
    local ok, err = pcall(self.cont)
    FPPlan.rp = nil
    if not (not ok and err == FPPlan.PAUSE) then
        FPPlan.flushLogs(rp.buf)
    end
    rp.buf = nil
    st.units = (st.units or 0) + (rp.units or 0)
    rp.units = 0
    st.diverged = (st.diverged or 0) + (rp.diverged or 0)
    rp.diverged = 0
    if not ok and err == FPPlan.PAUSE then
        return false
    end
    self.cont = nil
    st.rp = nil
    if not ok then
        if st.tries == nil then
            return fail(err)
        end
        return runDone(false)
    end
    return runDone(true)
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
    job.oneShot = true
    local guard = 0
    while not job:step(100000) and guard < 100000 do
        guard = guard + 1
    end
    return job:result()
end
