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
FPPlan.GEN_VERSION = 92          -- (26/12 : contour recalé sur le bord du sol ; débord du 1er tour des arracheuses) (26/12 : débord du 1er tour toujours appliqué, le plan ne dépend plus du réglage Strict) (26/12 : liaisons outil levé à une demi-largeur du bord, tracé vérifié sur le bord du jeu, repère posé avant le bord) (26/12 : coins fusionnés, tours complétés, repères et entrée gardés dans le champ) (26/12 : fourrières, tour entier le long du bord là où l'arrondi au rayon coupait une poche, une pointe ou sortait du champ : coins droits) (23/12 : toutes les machines hors vigne, aucune manœuvre dans le plan : coins de fourrière arrondis au rayon de braquage jusqu'à 45°, sinon point d'arrêt et repère ; passage de tour trop fermé : repère) (20/12 : arracheuse, dégagement de l'entrée dans le plan, avant le parcours) (19/12 : arracheuse, plan neuf : parcours seul dans la largeur d'après les réglages, repère à chaque virage, manœuvres calculées sur place) (19/12 : arracheuse, coins du 1er tour : après les bandes, virage braqué dans le champ toujours pris, plus de retour au coin habituel) (19/12 : arracheuse, coins du 1er tour : repère de fin de ligne au bout de la passe du bord et de chaque bande, pour finir la ligne pour la ramasseuse) (19/12 : arracheuse, coins du 1er tour : passe du bord et bandes finies quand la COUPE arrive au bout, plus calées sur la ramasseuse ; virage dans le champ aussi sur un 1er tour écarté des arbres) (19/12 : arracheuse, coins du 1er tour : après les bandes de dégagement, virage braqué dans le champ coupe baissée vers la ligne suivante, plus de retour dans le coin) (19/12 : arracheuse, ligne finie quand la coupe arrive au bout, plus de prolongement du bout de rang dans le plan) (18/12 nuit : arracheuse, bout de rang prolongé dans la fourrière récoltée jusqu'à ce que la ramasseuse y soit) (18/12 nuit : arracheuse, coins du 1er tour : bandes parties de biais coupe baissée depuis la trace du bord, plus de S ; coupe et ramasseuse comptées, ramasseuse jusqu'au bord, coupe hors du champ permise sans obstacle hors Strict) (18/12 soir : arracheuse, coins du 1er tour dégagés d'abord par 3 bandes en S, puis le coin habituel ; aux coins sans manœuvre droite, recherche pas à pas avant l'arrondi au travail) (18/12 : arracheuse, pointes et goulets suivis par chaque tour avec coins à manœuvre, fond des coins rentrants fini roues sur la culture du tour suivant, tours intérieurs concentriques aux coins rentrants ; tour 2 collé au 1er tour, plus de liseré ; Strict, 1er tour sans débord ; bordure : champ voisin sans culture debout roulable) (17/12 nuit : arracheuse, coins du 1er tour avec le même débord que le tour, reprise un peu plus loin si la machine n'y tient pas, roues sur la culture en dernier recours) (17/12 nuit : contour en dents de scie redressé, bonnes dimensions du champ) (17/12 soir : arracheuse, coins de fourrière en K, passe suivante reprise au début de la culture, recherche pas à pas en dernier recours) (17/12 : arracheuse, pointe couverte et coins de fourrière revus) (16/12 : arracheuse, 1er tour du côté dégagé par les passes d'entrée ; reculs des bandes finis arracheur au bord des couloirs, tracteur derrière) (13/12 nuit : arracheuse, 6 tours de fourrière au moins) (13/12 soir : arracheuse, bandes toujours en travers des couloirs, jamais le long ; 1er tour depuis le bout du dernier recul des deux côtés) (13/12 : arracheuse, 4 bandes le long du bord du 1er tour, chacune reculée jusqu'aux couloirs puis faite en entier, liaisons d'entrée au rayon réel) (08/12 soir : pulvérisateur à rampe, le bord du champ ne replie plus le bras, seul l'obstacle sondé) (08/12 : pulvérisateur à rampe, bras replié pour l'obstacle sondé seulement, plus pour le bord d'un îlot) (07/12 : arracheuse, bandes de l'autre côté si celui du 1er tour n'a pas la place pour toutes) (07/12 : arracheuse, couloirs dans l'axe du dernier tronçon de route du marqueur d'entrée, bandes du côté du 1er tour seulement) (07/12 : pulvérisateur à rampe, limite des bras gardée 3 m après le passage étroit sur un morceau travaillé en marche avant) (07/12 : arracheuse, S par le passage en repli) (07/12 : arracheuse, couloirs d'entrée dans l'axe de la route d'accès, conduits tels quels) (07/12 : arracheuse, entrée des deux côtés) (07/12 : pulvérisateur à rampe, passes en plus bras repliés dans les zones trop étroites pour la rampe) (07/12 : pulvérisateur à rampe, demi-largeur permise des bras posée sur les points : obstacles, bord, îlots) (07/12 : arracheuse, entrée droite) (06/12 : aucun demi-tour de bout de ligne dans le plan, repère seul, calculé sur place) (05/12 : moissonneuse de 5 m de coupe ou plus, 2 passes d'entrée sans l'autre côté) (01/12 : passage au tour de fourrière suivant sans angle droit) (30/11 soir : coins de fourrière au rayon complet d'un outil semi-porté, le tracteur ne sort plus du champ) (30/11 : autres essais du plan à plus de 5 % non fait faits en jeu aussi) (29/11 : récolte de moins de 5 m, coins de fourrière arrondis coupe baissée) (29/11 : récolte de moins de 5 m, nouvel essai jamais sous 4 tours) (29/11 : carré d'entrée en éventail, 2 passes aussi de l'autre côté de l'entrée ; récolte de moins de 5 m, 4 fourrières au moins) (28/11 soir : bout de ligne sans demi-tour valide, passes raccourcies jusqu'à ce qu'il tienne) (28/11 soir : outil replié, décalage lu replié ignoré) (28/11 soir : outil traîné, coin carré avec recul seulement si arrondi et boucle ne passent pas) (28/11 : 1er tour écarté des arbres sans jamais sortir du champ ni du tour d'origine, pointe le long d'une haie) (28/11 : coin en éventail en poche aussi quand le côté suivant est court, passe du bord de 2 m au moins) (28/11 1.3.9.2 : coin en éventail en poche, passe du bord jusqu'au bord, recul, passe décalée d'une largeur jusqu'au bord, recul sur la 1re trace, puis enchaîne le tour) (28/11 : coin en éventail, passe intérieure d'abord, passe du bord en dernier qui enchaîne sur le tour) (28/11 nuit : tolérance 7,5 % non fait, au-delà essai coins droits + un tour de moins) (28/11 soir : coins de fourrière arrondis au rayon du tracteur pour un outil semi-porté, coin droit si l'arrondi passe à plus de 2 largeurs, calcul étalé pour de vrai) (28/11 : pointe d'un tour finie au rayon de l'attelage seul si le rayon avec marge ne passe pas) (28/11 : travail du sol fourrières d'abord, sauf charrue) (28/11 : articulation entre deux parties quelconques de l'outil) (28/11 : outil 3 points libre sur les bras lu semi-porté) (27/11 soir : outil 3 points articulé lu semi-porté) (27/11 : arbres du bord sondés à la hauteur de l'attelage) (26/11 21h50 : arbres du bord sondés jusqu'à 4,5 m de haut) (26/11 21h35 : passes d'entrée suivantes encore 1 m plus courtes) (26/11 21h20 : 1er tour écarté aussi des arbres en dedans du contour lu) (26/11 21h10 : passes d'entrée suivantes 3 m plus courtes) (26/11 21h : récolte, coins droit = deux passes jusqu'au bord puis sortie sur le côté suivant) (26/11 20h30 : carré d'entrée, passe 1 plus longue de 4 m, passes suivantes plus courtes de 4 m) (26/11 19h50 : récolte, tour commencé à l'entrée en s'éloignant du coin voisin, recul hors du champ par l'entrée) (26/11 soir : récolte, 1er tour commencé à l'entrée après le carré d'entrée) (26/11 : coin en éventail de la récolte dessiné aussi aux coins de biais) (25/11 : tours complets dans les pointes étroites et les coins aigus, lignes de bord sans bande oubliée) (24/11 soir : départ dans l'axe sur 12 m) (24/11 : départ du 1er tour dans l'axe de l'arrivée) (23/11 : demi-tours calculés sur place) (19/11) version du générateur rangée avec chaque plan : À AUGMENTER à chaque changement du générateur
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

-- écrit les lignes gardées pendant un pas fini du calcul étalé
function FPPlan.flushLogs(buf)
    for _, l in ipairs(buf or {}) do
        FPPlan.log("%s", l)
    end
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldPlanGenerator = fpp -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanGeneratorPrepare.lua", g_currentModDirectory)) -- préparation des données et plans déjà calculés -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanGeneratorRun.lua", g_currentModDirectory)) -- enchaînement complet du calcul d'un plan -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanGeneratorJob.lua", g_currentModDirectory)) -- calcul étalé sur plusieurs images, reprise et nouvel essai -- [morceau]
