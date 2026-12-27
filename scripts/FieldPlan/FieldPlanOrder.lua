-- ============================================================================================================
-- FarmPilot : FieldPlanOrder.lua
-- Ordre de travail et points de passage d'un véhicule : carré d'entrée, fourrières, îlots, blocs, sortie.
-- 17/11/2026
--
-- Règles appliquées :
-- - fourrières d'abord (récolte, traitement, fumier, herbe, rouleau, broyeur) : tours de l'extérieur vers l'intérieur,
--   puis tours d'îlots, puis les blocs ; sinon (sol, semis) : blocs, tours d'îlots, puis tours de l'intérieur vers
--   l'extérieur, le dernier tour finissant près de l'entrée ;
-- - chaque tour commence au plus près de l'endroit où l'on est ; passage au tour suivant par une diagonale
--   (outil baissé), un peu en avant ;
-- - ordre des blocs et coin d'attaque : calcul exact (programmation dynamique sur les sous-ensembles, jusqu'à
--   10 blocs ; au-delà, le plus proche d'abord) ; départ au plus près, fin au plus près de l'entrée ; aucun tirage ;
-- - liaisons entre blocs : par la fourrière la plus intérieure (outil levé, kind = "link") ;
-- - demi-tours de bout de passe et coins vifs de fourrière : catalogue de manœuvres FPManeuver.best(ctx) quand il
--   est chargé (kind = "turn", reverse = true sur les reculs, maneuver = nom du candidat) ; sinon Dubins au rayon
--   du véhicule ; candidat invalide (ou aucun) : avertissement avec la position, points marqués invalid = true ;
-- - points de manœuvre : x, z = centre de l'outil (tracé du catalogue simulé à nouveau, même pas, mêmes points),
--   tx, tz = tracteur (essieu arrière) rendu par le catalogue ; reverse = le morceau qui mène au point est en recul ;
-- - baisse / levée de l'outil : aux bouts du travail (convention du plan) ; les drapeaux lower / raise des points
--   d'une manœuvre ne sont pas repris ;
-- - coin vif de fourrière (corner = true, réglage cornerStyle « droit » ou coin trop serré) : la passe est coupée
--   au point de levée du candidat (startTool), reprise au point de baisse (endTool) ; coin arrondi du catalogue
--   (working) : l'outil reste baissé sur l'arc ; ctx.cornerBounds = bord extérieur du tour en cours ;
--   sans catalogue : côté qui arrive prolongé d'une demi-largeur / sin(angle), reprise juste après la bande faite ;
-- - bordure praticable (input.outside, fonction facultative) passée au catalogue (ctx.outside) ;
-- - rowConflict (attelage déjà hors zone en bout de passe) : passe raccourcie d'environ outil -> bout du tracteur
--   + marge, manœuvre redemandée ; le manque reste compté (la couverture lit les points) ; lowerEarly : baisse à
--   l'entrée de l'outil dans la passe suivante ;
-- - standingCrop = false (rouleau, broyeur, faneuse, andaineur : aucune culture debout à protéger) : pas de zone
--   libre, les manœuvres peuvent passer partout dans le champ ;
-- - récolte (fourrières d'abord) : zone libre pour les manœuvres = ce qui est déjà récolté selon l'ordre du plan
--   (grille légère : chaque morceau travaillé outil baissé y est tamponné au fil de l'assemblage, et toutes les
--   fourrières au début des rangs) ; ailleurs : pas de restriction de culture (free = nil) ; (17/11) hors récolte, la
--   bande d'une demi-largeur le long du contour (coins arrondis de la fourrière extérieure) compte aussi comme libre ;
-- - décalage latéral de l'outil (offsetX, + = gauche) : les points restent la ligne de travail de l'outil ; chaque
--   point reçoit aussi tx, tz = position du tracteur (outil − offsetX × gauche du véhicule ; en recul le véhicule
--   regarde à l'opposé du déplacement) ; dans les manœuvres, tracteur du catalogue tel quel (le catalogue tient compte de offsetX) ;
-- - outil : lower = true au premier point d'une passe, raise = true au dernier ; la récolte entre outil baissé
--   depuis l'entrée ;
-- - andaineur latéral (job.windrowSide) : coin d'attaque de chaque bloc choisi pour que l'andain tombe du côté des
--   lignes suivantes (FieldPlanGrass.lua) ;
-- - finishAtEntry : le dernier passage continue outil baissé jusqu'à l'entrée (kind = "exit") ;
-- - endPoint (« Finir ici ») : fin des blocs pesée END_WEIGHT fois plus que le trajet, dernier tour (sol) fini à sa
--   hauteur ; l'ordre des fourrières / lignes reste celui de l'outil ;
-- - startPoint (« Commencer ici ») : le plan commence directement au départ, sans trajet depuis l'entrée (l'approche
--   est celle de la tâche, par le chercheur de chemin : jamais de culture debout traversée) ; fourrières d'abord :
--   premier tour commencé à hauteur du point ; sinon départ des blocs pesé END_WEIGHT fois ; fin près de l'entrée ;
-- - entrySquare : carré de 20 × 20 m récolté d'abord à l'entrée (kind = "entry"), par le premier véhicule seulement ;
-- - points tous les 4 m en ligne droite, plus serrés en courbe.
--
-- Branché par : FieldPlanGenerator.lua (table globale FPPlanOrder).
-- ============================================================================================================

FPPlanOrder = {}
local O = FPPlanOrder

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
O.STEP = 4.0              -- m entre deux points en ligne droite (lignes)
O.HEADLAND_STEP = 3.0     -- (17/11) m entre deux points sur les fourrières (plus serrés sur les arcs : 1 m)
O.CURVE_STEP = 1.5        -- m entre deux points dans un demi-tour
O.MERGE = 0.2             -- m : points plus proches fusionnés
O.LIVE_MARK = 0.3         -- m : (23/11) repère du demi-tour sur place après la fin du rang
O.LIVE_MARK_MIN = 0.21    -- m : même repère au ras du bord (au-dessus de MERGE, sinon il serait fusionné)
O.VINE_PLAN_TURNS = false -- (05/12) vigne : aucun demi-tour dans le plan (ni aperçu, ni essai), seulement le repère liveTurn ; calculé sur place au bout de la ligne
-- [FP-DEBUT plan-lignes-seules] toutes les machines : aucun demi-tour de bout de ligne dans le plan (ni aperçu, ni
-- essai, ni raccourci de ligne), seulement le repère liveTurn ; calculé sur place au bout de la ligne
O.PLAN_TURNS = false
-- [FP-FIN plan-lignes-seules]
-- [FP-DEBUT plan-sans-manoeuvre] toutes les machines hors vigne : aucune manœuvre de coin ni de passage de tour dans le
-- plan ; virage de fourrière jusqu'à CORNER_STOP_DEG arrondi au rayon de braquage, outil baissé ; plus fermé : point
-- d'arrêt (planStop) et repère liveTurn, la manœuvre est calculée sur place par la machine
O.PLAN_CORNERS = false
O.CORNER_STOP_DEG = 45
O.CORNER_ARC_STEP = 1.0   -- m entre deux points d'un virage arrondi
-- [FP-FIN plan-sans-manoeuvre]
O.LIVE_TURNS = true       -- (23/11, 1.2.5.0) demi-tours de bout de ligne calculés sur place, pas écrits dans le plan
O.EXACT_MAX_BLOCKS = 10
O.SQUARE_SIZE = 20
O.FREE_MAX_CELLS = 300000 -- cases au plus dans la grille de zone libre (cases de 1 m ou plus)
O.MAX_WARNINGS = 8        -- avertissements de manœuvre détaillés par véhicule (au-delà : un résumé)
O.MANEUVER_COST = 60      -- opérations comptées par appel au catalogue de manœuvres
O.INVALID_SHORTEN_STEP = 3   -- m : (28/11) pas de raccourcissement des deux passes quand aucun demi-tour ne tient
O.INVALID_SHORTEN_TRIES = 6  -- au plus 18 m
O.CONFLICT_MARGIN = 0.5   -- m ajoutés quand une passe est raccourcie pour laisser place à l'attelage
O.FLAT_CORNER_DEG = 25    -- (18/11) coin vif dont le virage net (mesuré sur une largeur d'outil de part et d'autre)
                          -- est sous cet angle : pas de manœuvre, la fourrière continue (arrondi au rayon : manque < 0,5 m²)
O.CORNER_REACH = 2        -- (18/11) une manœuvre de coin ne s'éloigne pas du coin de plus de CORNER_REACH × (largeur
                          -- + rayon) : coin carré normal d'un outil traîné 8,7 m au rayon 6,6 m = 23 m, limite 30,6 m
O.BACKTRACK_TOL = 0.3     -- (18/11) m : point de fourrière en arrière du dernier point posé (contresens) au-delà : retiré

-- (18/11) trace [FP-Plan] (générateur chargé ou non)
local function plog(fmt, ...)
    if FPPlan ~= nil and FPPlan.log ~= nil then
        FPPlan.log(fmt, ...)
    end
end

local function G()
    return FPPlanGeometry
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils : manœuvres (bouts de rang, coins de fourrière)
-- ------------------------------------------------------------------------------------------------------------
local function unit(h)
    return { x = math.cos(h), z = math.sin(h) }
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldPlanOrder = fpp -- [morceau]
fpp.O, fpp.plog, fpp.G, fpp.unit = O, plog, G, unit -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderBuilder.lua", g_currentModDirectory)) -- tracé du parcours, place libre, état sauvé -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderManeuver.lua", g_currentModDirectory)) -- appel du catalogue et manœuvre d'un passage à l'autre -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderCornerFan.lua", g_currentModDirectory)) -- coins en éventail et coins carrés -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderRootPocket.lua", g_currentModDirectory)) -- poche de coin de l'arracheuse -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderLink.lua", g_currentModDirectory)) -- liaison entre deux blocs, ordre des blocs -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderRing.lua", g_currentModDirectory)) -- tours de fourrière -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderRows.lua", g_currentModDirectory)) -- rangs du champ et rangs de vigne -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderEntry.lua", g_currentModDirectory)) -- entrée du champ -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderEntryRoot.lua", g_currentModDirectory)) -- entrée du champ de l'arracheuse -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderRootZone.lua", g_currentModDirectory)) -- zone et couloirs d'entrée de l'arracheuse -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanOrderAssemble.lua", g_currentModDirectory)) -- assemblage final du plan -- [morceau]
return O
