-- ============================================================================================================
-- FarmPilot : WindrowBaleTask.lua
-- Mode Autonome, presse : pressage des andains du champ par FarmPilot seul, sans Courseplay (15/11).
--
-- Règle (15/11) :
-- - Liste des andains donnée au départ (ADWindrowScan, WindrowScan.lua : ligne médiane ordonnée, un point tous les
--   ~2 m). (17/11) Andain suivant : d'abord celui qui continue tout droit devant (bout à AHEAD_DIST m au plus de
--   l'attelage, devant le pick-up, à AHEAD_LATERAL m au plus de l'axe du tracteur, andain qui part dans le même sens à
--   AHEAD_ANGLE° près) ; sinon le bout le plus proche de l'attelage (tracteur -> presse), un demi-tour (UTURN_ANGLE)
--   compté UTURN_COST m de plus. On y entre par ce bout, dans l'axe de l'andain (sens pris sur ses ENTRY_DIR_LENGTH
--   premiers mètres). Raison du choix au journal.
-- - Ligne d'approche (comme le ramassage des balles, BaleCollectTask.lua) : le tracteur arrive au point A, dans l'axe,
--   assez loin avant le bout pour que la presse traînée soit droite quand le pick-up y arrive. Longueur droite :
--   presse en biais de asin(timon / rayon) au sortir du virage (rayon de braquage de l'ensemble, celui du chercheur
--   de chemin), écart qui se résorbe sur la longueur du timon : timon x ln(angle / STRAIGHT_ANGLE), entre
--   APPROACH_MIN et APPROACH_MAX m. Début de ligne hors du champ : ligne raccourcie (BACK_MIN m au moins), sinon
--   l'autre bout, sinon l'andain est laissé (raison au journal).
-- - Chemin jusqu'à A : déjà dans l'axe = tout droit ; sinon chercheur de chemin de FarmPilot (champ, règles Strict :
--   jamais dans la culture pas récoltée), balles posées données comme zones interdites ; chemin rendu relu (tracteur
--   et presse traînée simulée le long du chemin) : il ne doit passer sur aucune balle. Pas de chemin, ou chemin qui
--   passe sur une balle : courbe de Dubins au rayon de l'ensemble (les 6 formes essayées, la plus courte qui reste sur
--   le champ, hors culture et loin des balles) ; sinon approche directe si l'andain est devant ; sinon bout laissé.
--   (17/11) Courbe et approche directe : tracteur ET presse, avec leurs demi-largeurs, sur le champ à chaque mètre ;
--   l'exception « parti d'en dehors de tout champ » seulement si l'ensemble démarre vraiment hors du champ, et une
--   fois entré il n'en ressort plus ; objets fixes contrôlés (arbres, souches, poteaux : overlapBox comme le chercheur
--   de chemin). Réglage « champ : strict » : jamais hors du champ, ni l'herbe de la parcelle (sol qui n'est pas du
--   champ), ni la marge du bord pour la ligne d'approche. Courbe refusée : la raison et le point au journal.
-- - Sur l'andain : c'est le PICK-UP de la presse qui suit le milieu de l'andain, pas le tracteur. Le point suivi par
--   le tracteur est pris sur la ligne de l'andain décalée vers l'avant de la distance tracteur -> pick-up (dans le sens
--   de l'andain) et de l'écart du pick-up sur le côté : dans une courbe la presse traînée coupe le virage, le tracteur
--   passe donc à l'extérieur (sqrt(r² + d²) - r). L'écart du pick-up qui reste est corrigé en plus (FB_GAIN, et une
--   part lente FB_INTEGRAL). Le milieu de l'andain est relu PROBE_AHEAD m devant le pick-up
--   (ADWindrowScan.crossPieces, sinon centerOffset) tous les PROBE_STEP m et la ligne suivie est corrigée d'autant
--   (balayage imprécis, andain plus long que prévu) ; la correction est gardée sur la ligne prévue devant (PREDICT m).
--   (17/11) Andain large (plus large que le pick-up + WIDE_MARGIN) : milieu de toute sa largeur (relue sur
--   ± WIDE_HALF_SPAN m s'il touche le bord de la lecture, trous de moins de MERGE_GAP m dedans comptés), lissé
--   (WIDE_GAIN) et recentrage limité (WIDE_RATE m par m) : pas de saut d'un bord à l'autre. Fourche, jonction : tas lu
--   plus large que FORK_WIDTH x la largeur habituelle de l'andain : le bord qui continue la ligne suivie est gardé
--   (branche dans l'axe) ; deux tas séparés côte à côte : celui de la ligne suivie, jamais le milieu des deux ; l'autre
--   branche reste un andain à part, fait après.
-- - (17/11) Trou réuni par le balayage (andain.gaps, jusqu'à 10 m entre deux bouts alignés) : rien n'y est relu, la
--   ligne continue tout droit, la fin de l'andain n'y est pas prise.
-- - (18/11) Andain collé au bord : pendant le suivi et sur la ligne droite d'approche (pas les courbes de demi-tour),
--   en champ strict, tracteur et presse (avec leurs demi-largeurs) peuvent sortir du sol du champ jusqu'à EDGE_GRASS m
--   sur l'herbe du bord, jamais sur un autre champ ; objets fixes (arbres, souches, poteaux) jamais, dans tous les
--   réglages. Contrôle devant, sur la trajectoire prévue du tracteur et de la presse (ligne suivie et ligne prévue,
--   EDGE_LOOK m, tous les EDGE_STEP m) : ralenti avant, arrêt EDGE_STOP m avant ; le reste de l'andain devient un
--   morceau à part, essayé plus tard par son autre bout s'il va, sinon laissé ; raison, distance et point au journal.
-- - (19/11) Choix au vrai trajet : la ligne d'approche et l'entrée sont contrôlées AU CHOIX avec la même trajectoire
--   prévue que pendant le suivi (tracteur devant le pick-up, presse traînée, herbe du bord en strict, objets fixes) :
--   un bout qui serait refusé en arrivant est refusé sans rouler. Parmi les CHOICE_TOP bouts les mieux classés, celui
--   du trajet estimé le plus court (courbe de Dubins la plus courte jusqu'au début de la ligne, même non contrôlée,
--   + approche) ; le chercheur de chemin seulement pour lui ; chemin de plus de PATH_FACTOR x la distance du bout :
--   bout reporté à la fin, le suivant pris. Petits bouts (moins de SMALL_ROW m) : quand les andains plus longs sont
--   finis, laissés s'ils demandent plus de SMALL_MAX_TRIP m de trajet. Chemin refusé pour un objet fixe (au calcul ou
--   en roulant) : un essai de ce bout, le bout suivant pris (pas de nouveau calcul en boucle).
-- - Fin de l'andain : plus d'andain lu sur END_GAP m devant et pick-up passé END_MARGIN m après le dernier andain vu.
--   Puis l'andain suivant (demi-tour au rayon dans le champ par le chemin ci-dessus). Au-delà du bout du balayage, la
--   ligne prolongée ne tourne pas (END_SHIFT + END_SPREAD par m) : un andain de fourrière en travers n'est pas suivi.
--   Bout arrêté contre un autre andain de la liste (à moins de JOIN_DIST m, le balayage le finit sur l'axe de
--   l'autre) : fin au bout du balayage, rien n'est relu au-delà.
-- - Tour de fourrière fermé (closed, le dernier point répète le premier, coupé dans un coin) : coupé à nouveau sur une
--   partie droite au plus près de l'attelage, pour entrer dans l'axe.
-- - Balles posées = obstacles : jamais sur la ligne d'approche ni sur un chemin ; balle sur l'andain devant le tracteur :
--   arrêt de cet andain là, le morceau après la balle est gardé pour plus tard.
-- - Presse (ADBalerControl, BalerControl.lua) : vitesse au plus ADBalerControl.speedLimit (km/h), arrêt tant que
--   ADBalerControl.mustStop (balles rondes : éjection), fin « refill » dès que ADBalerControl.twineEmpty.
-- - Liste finie : s'il reste de l'andain au champ (ADWindrowScan.anyLeft), nouveau balayage (au plus RESCAN_MAX fois).
-- - Fin : self.result = « done » (plus d'andain faisable), « refill » (ficelle / filet vide), « blocked » (rien de
--   faisable : aucun andain pressé par la tâche ; ceux laissés sont au journal et dans getProgress().left),
--   « detached » (presse dételée). ctx.fieldNums : ensemble { [n] = true } ou liste { n1, n2 }.
-- - Bandeau : « Presse les andains (faits/total) » ; getProgress() pour la sauvegarde.
-- - Journal [FarmPilot Presse] : andain choisi (id, longueur, distance), entrée (écart du pick-up, presse droite ou
--   non), fin (mètres suivis, écart moyen et maxi du pick-up), demi-tour, blocage avec la raison.
--
-- Branché par : AutonomousWindrow.lua (ADWindrowMode : arrivée au champ, après le balayage). Lit ADWindrowScan
-- (WindrowScan.lua), ADBalerControl (BalerControl.lua), ADBaleLoaderManager.fieldBales (balles posées).
-- ============================================================================================================

ADWindrowBaleTask = ADInheritsFrom(AbstractTask)

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADWindrowBaleTask.WORK_SPEED = 14           -- km/h au plus sur l'andain, en ligne droite
ADWindrowBaleTask.APPROACH_SPEED = 12       -- km/h sur la ligne d'approche, loin de l'entrée
ADWindrowBaleTask.SLOW_BEFORE = 10          -- m : pick-up à moins de ça de l'entrée = vitesse de travail
ADWindrowBaleTask.CURVE_RADIUS = 30         -- m : andain plus serré que ça = plus lent
ADWindrowBaleTask.CURVE_SPEED = 0.6         -- km/h par mètre de rayon dans une courbe
ADWindrowBaleTask.MIN_SPEED = 3             -- km/h au moins (sauf arrêt demandé)
ADWindrowBaleTask.LINE_SLOW_ANGLE = 45      -- degrés : point suivi plus en biais = ralentissement (driveToPoint)
ADWindrowBaleTask.LINE_SLOW_FACTOR = 0.5
ADWindrowBaleTask.LOOK_MIN = 4.5            -- m : point suivi devant le tracteur (au moins)
ADWindrowBaleTask.LOOK_MAX = 9
ADWindrowBaleTask.LOOK_TIME = 1.5           -- s : plus loin quand il roule plus vite
ADWindrowBaleTask.PROBE_AHEAD = 5           -- m devant le pick-up : lecture du milieu de l'andain
ADWindrowBaleTask.PROBE_STEP = 1            -- m entre deux lectures
ADWindrowBaleTask.PROBE_HALF_SPAN = 2.5     -- m de chaque côté de la ligne : andain cherché en travers
ADWindrowBaleTask.PROBE_MAX_SHIFT = 1.5     -- m : correction de la ligne au plus par lecture
ADWindrowBaleTask.PROBE_BLEND = 0.9         -- part de l'écart lu reportée sur la ligne suivie
ADWindrowBaleTask.PROBE_MAX_PER_FRAME = 12  -- lectures au plus par image
ADWindrowBaleTask.END_GAP = 5               -- m sans andain lu devant = fin de l'andain
ADWindrowBaleTask.END_MARGIN = 1            -- m : pick-up passé de ça après le dernier andain vu
ADWindrowBaleTask.JOIN_DIST = 2.5           -- m : bout d'andain si près d'un autre andain = arrêté contre lui
ADWindrowBaleTask.END_ZONE = 3              -- m au bout arrêté contre un autre andain : décalage relu limité
ADWindrowBaleTask.END_SHIFT = 0.3           -- m : décalage relu au plus là, et juste après le bout du balayage...
ADWindrowBaleTask.END_SPREAD = 0.1          -- ... plus ça par m au-delà (la ligne prolongée ne tourne pas)
ADWindrowBaleTask.END_OUTSIDE = 0.5         -- m : andain lu au-delà, plus loin de la ligne prolongée = un autre andain
ADWindrowBaleTask.LOOP_STRAIGHT = 8         -- m de part et d'autre du point de coupe d'un tour fermé...
ADWindrowBaleTask.LOOP_ANGLE = 10           -- ... avec au plus ça (°) entre les deux côtés (partie droite)
ADWindrowBaleTask.FB_GAIN = 0.8             -- part de l'écart du pick-up corrigée (point suivi décalé d'autant)
ADWindrowBaleTask.FB_INTEGRAL = 0.04        -- part lente, par mètre roulé
ADWindrowBaleTask.FB_MAX = 1.5              -- m : décalage maxi du point suivi par la correction
ADWindrowBaleTask.FB_HEADING_MAX = 30       -- degrés : presse plus en biais sur la ligne = pas de correction
ADWindrowBaleTask.COMPENSATE = true         -- point suivi décalé pour le pick-up (false : le tracteur suit l'andain)
ADWindrowBaleTask.STRAIGHT_ANGLE = 2        -- degrés : presse « droite » à l'entrée
ADWindrowBaleTask.APPROACH_MIN = 15         -- m droits au moins avant que le pick-up arrive au bout
ADWindrowBaleTask.APPROACH_MAX = 30
ADWindrowBaleTask.SETTLE = 8                -- m de ligne en plus au début : le tracteur finit son virage (fin du chemin)
ADWindrowBaleTask.BACK_MIN = 4              -- m : début de ligne au moins à ça avant le bout (tracteur)
ADWindrowBaleTask.BACK_STEP = 2             -- m : raccourci de ça à chaque essai (début de ligne hors du champ)
ADWindrowBaleTask.ENTRY_DIR_LENGTH = 6      -- m d'andain pris pour son sens à l'entrée
ADWindrowBaleTask.ENTRY_PROBE_LENGTH = 8    -- m d'andain relus (milieu) au choix du bout, avant de faire la ligne
ADWindrowBaleTask.REF_EXTRA = 6             -- m de ligne en plus derrière le début de la ligne d'approche
ADWindrowBaleTask.PICKUP_TO_AXLE = 2.0      -- m : pick-up -> essieu de la presse quand les roues sont illisibles
ADWindrowBaleTask.SWEEP_TOW_MARGIN = 1.15   -- timon compté plus long pour la presse simulée le long d'un chemin
ADWindrowBaleTask.SWEEP_MARGIN = 1.0        -- m de plus autour du tracteur et de la presse (virages coupés par le suivi)
ADWindrowBaleTask.TURN_RADIUS = 9           -- m : rayon de l'ensemble quand le chercheur de chemin ne le donne pas
ADWindrowBaleTask.ON_LINE_ANGLE = 12        -- degrés : tracteur et presse dans l'axe à moins de ça
ADWindrowBaleTask.ON_LINE_DISTANCE = 0.8    -- m : pick-up à moins de ça de l'axe = déjà dans l'axe
ADWindrowBaleTask.ON_LINE_SLOPE = 0.05      -- m d'écart permis en plus par mètre jusqu'au bout
ADWindrowBaleTask.ON_LINE_MIN = 3           -- m : pick-up au moins à ça avant le bout
ADWindrowBaleTask.DIRECT_ANGLE = 45         -- degrés : approche directe (sans chemin) seulement si l'andain est devant
ADWindrowBaleTask.DIRECT_LATERAL = 10       -- m d'écart au plus à l'axe pour l'approche directe
ADWindrowBaleTask.DIRECT_ROOM = 15          -- m droits au moins devant le pick-up pour l'approche directe
ADWindrowBaleTask.UTURN_ANGLE = 100         -- degrés de virage et plus = demi-tour (journal)
ADWindrowBaleTask.BALE_RADIUS = 1.0         -- m : rayon d'une balle posée (avec marge)
ADWindrowBaleTask.BALE_ZONE = 1.5           -- m : zone interdite autour d'une balle pour le chercheur de chemin
ADWindrowBaleTask.OWN_BALE_BEHIND = 4       -- (18/11) m derrière l'arrière de la presse : balle qu'elle vient de poser (goulotte)
ADWindrowBaleTask.START_TOUCH_IGNORE = 12   -- (18/11) m du départ où les objets déjà au contact de l'ensemble ne comptent pas
ADWindrowBaleTask.BACKOUT_DISTANCES = { 10, 6, 4 } -- (18/11) m de recul tout droit quand elle est coincée (le plus long possible)
ADWindrowBaleTask.BACKOUT_MAX = 2           -- (18/11) reculs au plus avant qu'un trajet reparte
ADWindrowBaleTask.BACKOUT_MAX_ANGLE = 12    -- (18/11) degrés entre tracteur et presse au plus pour reculer (sinon elle part de côté)
ADWindrowBaleTask.BACKOUT_SPEED = 4         -- (18/11) km/h en recul
ADWindrowBaleTask.BACKOUT_TIMEOUT = 25000   -- (18/11) ms au plus pour un recul
ADWindrowBaleTask.ENTER_MAX = 30            -- (18/11) m tout droit au plus pour entrer sur le champ (arrivé à côté, champ strict)
ADWindrowBaleTask.ENTER_EXTRA = 2           -- (18/11) m de plus une fois tout l'ensemble sur le sol du champ
ADWindrowBaleTask.ENTER_TIMEOUT = 30000     -- (18/11) ms au plus pour l'entrée tout droit
ADWindrowBaleTask.BALE_LOOK = 25            -- m devant l'avant du tracteur : balle sur l'andain = ralentir
ADWindrowBaleTask.BALE_STOP = 4             -- m + rayon de braquage entre l'avant du tracteur et la balle : arrêt de
                                            -- l'andain là (place pour tourner sans toucher la balle)
ADWindrowBaleTask.BALE_SLOW_SPEED = 4       -- km/h en arrivant vers une balle posée sur l'andain
ADWindrowBaleTask.BALE_CLEAR = 3            -- m après la balle : début du morceau gardé
ADWindrowBaleTask.MIN_PIECE = 5             -- m : morceau plus court = pas gardé
ADWindrowBaleTask.BALE_CHECK_INTERVAL = 300 -- ms entre deux contrôles des balles devant
ADWindrowBaleTask.BALES_EVERY = 500         -- ms : liste des balles du champ relue au plus souvent que ça
ADWindrowBaleTask.MAX_END_TRIES = 2         -- essais par bout d'andain (chemin, blocage)
ADWindrowBaleTask.BACK_CUT = 4              -- m de ligne d'approche en moins après un chemin introuvable
ADWindrowBaleTask.DRIVE_TIMEOUT = 180000    -- ms sur le chemin jusqu'à la ligne d'approche
ADWindrowBaleTask.STUCK_TIME = 15000        -- ms arrêté sur la ligne (sans arrêt demandé) = bloqué
ADWindrowBaleTask.PATH_CHECK_INTERVAL = 1000 -- ms entre deux contrôles du chemin (balle posée dessus)
ADWindrowBaleTask.RESCAN_MAX = 1            -- nouveau balayage au plus quand la liste est finie (le mode en relance un
                                            -- autre si la tâche finit « done » avec de l'andain au champ)
ADWindrowBaleTask.RESCAN_BUDGET = 300       -- lectures du sol par image pendant un nouveau balayage, si le mode n'en donne
                                            -- pas (sinon celles de sa recherche : ADWindrowMode.SCAN_BUDGET, petits PC)
ADWindrowBaleTask.DUBINS_STEP = 1           -- m entre deux points d'une courbe de Dubins
ADWindrowBaleTask.EDGE_MARGIN = 10          -- m : début de ligne hors de tout champ permis à moins de ça du champ
-- (17/11) andain suivant
ADWindrowBaleTask.AHEAD_DIST = 30           -- m : bout à moins de ça de l'attelage, devant dans l'axe = suite tout droit
ADWindrowBaleTask.AHEAD_LATERAL = 3         -- m : bout à moins de ça de l'axe du tracteur (de côté)
ADWindrowBaleTask.AHEAD_ANGLE = 30          -- degrés : andain qui part dans le sens du tracteur à moins de ça
ADWindrowBaleTask.AHEAD_MIN = 0.5           -- m : bout au moins à ça devant le pick-up
ADWindrowBaleTask.UTURN_COST = 40           -- m comptés en plus pour un bout qui demande un demi-tour (UTURN_ANGLE)
-- (17/11) trous, andain large, fourche
ADWindrowBaleTask.GAP_EDGE = 0.5            -- m : trou réuni par le balayage, pas relu à plus de ça de ses bouts
ADWindrowBaleTask.PREDICT = 12              -- m de ligne devant la dernière lecture décalés comme elle (ligne prévue)
ADWindrowBaleTask.WIDE_HALF_SPAN = 4.5      -- m : tas qui touche le bord de la lecture relu sur ± ça (toute sa largeur)
ADWindrowBaleTask.MERGE_GAP = 1.0           -- m : deux morceaux plus près que ça = le même andain (trou dans un andain)...
ADWindrowBaleTask.MERGE_WIDTH = 1.3         -- ... s'ils ne sont pas plus larges ensemble que ça x la largeur habituelle
ADWindrowBaleTask.WIDTH_EXTRA = 0.5         -- m ajoutés à MERGE_WIDTH et FORK_WIDTH x la largeur habituelle
ADWindrowBaleTask.ANCHOR_EXTRA = 0.6        -- m : tas lu plus large que la largeur habituelle + ça (fourche, jonction, andain
                                            -- qui touche) : milieu pris depuis le bord qui continue la ligne suivie (andain
                                            -- large : seulement au-delà de FORK_WIDTH x sa largeur habituelle + WIDTH_EXTRA)
ADWindrowBaleTask.FORK_WIDTH = 1.5          -- tas lu plus large que ça x la largeur habituelle (+ WIDTH_EXTRA) : fourche ou
                                            -- jonction au journal
ADWindrowBaleTask.FORK_STICKY = 0.5         -- m : bord gardé d'une lecture à l'autre sauf si l'autre va mieux de ça
ADWindrowBaleTask.WIDTH_SAMPLES = 3         -- lectures pour la largeur habituelle au début de l'andain...
ADWindrowBaleTask.WIDTH_SKIP = 2.5          -- ... à partir de ça (m) après le bout d'entrée (bout arrondi, plus étroit)
ADWindrowBaleTask.WIDTH_RATE = 0.1          -- part d'une lecture dans la largeur habituelle ensuite
ADWindrowBaleTask.WIDTH_NARROW = 0.6        -- lecture plus étroite que ça x la largeur habituelle (andain entamé) : pas
                                            -- comptée dans la largeur habituelle
ADWindrowBaleTask.RESIDUE_PART = 0.15       -- morceau de moins de ça x les litres habituels d'une lecture = restes (passage
                                            -- d'une roue, d'un pick-up) : pas lu, la ligne continue tout droit
ADWindrowBaleTask.THIN_NEAR = 0.5           -- m : (17/11) morceau mince qui touche la ligne suivie à ça près, rien d'autre lu :
                                            -- andain plus mince (suite après un trou), suivi (recentrage limité)
ADWindrowBaleTask.LOST_BRIDGE = 10          -- m : (17/11) plus rien relu mais l'andain du balayage continue : sa ligne regardée
                                            -- sur tant devant ; paille dessus = tout droit sur la ligne jusque-là
ADWindrowBaleTask.LOST_HALF_WIDTH = 1.0     -- m : demi-largeur regardée sur la ligne (LOST_BRIDGE)
ADWindrowBaleTask.ANCHOR_RELEARN = 15       -- m de suite plus large que d'habitude sans fourche finie : largeur habituelle
                                            -- relue (mal apprise au début), bord plus suivi
ADWindrowBaleTask.WIDE_MARGIN = 0.3         -- m : andain plus large que le pick-up + ça = andain large
ADWindrowBaleTask.WIDE_GAIN = 0.3           -- andain large : part de l'écart lu reportée sur la ligne (lissé sur ~3 m)
ADWindrowBaleTask.WIDE_RATE = 0.2           -- m par m : andain large, recentrage au plus
ADWindrowBaleTask.SIDE_NEAR = 2.5           -- m : autre tas à moins de ça du tas suivi = deux tas côte à côte (journal)
ADWindrowBaleTask.PICKUP_WIDTH = 2.0        -- m : largeur du pick-up quand la zone de travail est illisible
-- (17/11) courbe et approche directe : objets fixes
ADWindrowBaleTask.OBSTACLE_STEP = 2         -- m entre deux contrôles d'objets fixes le long d'une courbe
ADWindrowBaleTask.OBSTACLE_GROUND = 0.3     -- m au-dessus du sol : début de la boîte contrôlée (pas le sol)
ADWindrowBaleTask.OBSTACLE_HEIGHT = 3       -- m de haut contrôlés au-dessus
ADWindrowBaleTask.OBSTACLE_MARGIN = 0.3     -- m de plus de chaque côté du tracteur et de la presse
ADWindrowBaleTask.EDGE_START = 10           -- m : ensemble arrêté au bord, un côté déjà dehors (milieu sur le champ) : ce
                                            -- côté toléré au plus sur ça au début d'une courbe, s'il rentre
-- (18/11) andain collé au bord : suivi et ligne droite d'approche
ADWindrowBaleTask.EDGE_END_NEAR = 5         -- (19/11) m avant le bout de l'andain : l'avant du tracteur reste sur le sol du champ (strict)
ADWindrowBaleTask.FIELD_BACK_MAX = 25        -- (19/11) m de recul au plus pour revenir sur le champ après un andain fini dehors
ADWindrowBaleTask.EDGE_GRASS = 3            -- m : champ strict, tracteur et presse au plus à ça hors du sol du champ (herbe
                                            -- du bord, hors de tout autre champ, sans objet fixe)
ADWindrowBaleTask.EDGE_SEARCH = 0.5         -- m entre deux lectures en cherchant le sol du champ (distance au bord)
ADWindrowBaleTask.EDGE_LOOK = 12            -- m de ligne contrôlés devant le pick-up (trajectoire prévue du tracteur)...
ADWindrowBaleTask.EDGE_STEP = 2             -- ... tous les EDGE_STEP m
ADWindrowBaleTask.EDGE_STOP = 4             -- m : pick-up à moins de ça du point qui ne va pas = arrêt de l'andain
ADWindrowBaleTask.EDGE_SLOW_SPEED = 4       -- km/h quand un point qui ne va pas est dans le contrôle devant
ADWindrowBaleTask.EDGE_CHECK_INTERVAL = 300 -- ms entre deux contrôles devant
-- (19/11) choix au vrai trajet
ADWindrowBaleTask.CHOICE_TOP = 3            -- bouts les mieux classés comparés au trajet estimé (courbe la plus courte
                                            -- jusqu'à la ligne, même non contrôlée, + approche) : le plus court pris
ADWindrowBaleTask.PATH_FACTOR = 3           -- chemin plus long que ça x la distance du bout (le long de la courbe la plus
                                            -- courte, au moins à vol d'oiseau) : bout reporté à la fin, le suivant pris
ADWindrowBaleTask.SMALL_ROW = 20            -- m : andain plus court = petit bout, fait quand les andains plus longs sont
                                            -- finis...
ADWindrowBaleTask.SMALL_MAX_TRIP = 60       -- ... et laissé s'il demande un trajet (approche comprise) plus long que ça (m)
ADWindrowBaleTask.LINE_CHECK_STEP = 1       -- m entre deux poses prévues contrôlées au choix (ligne d'approche, entrée)

local function log(fmt, ...)
    local ok, s = FarmPilotCall(string.format, fmt, ...)
    print("[FarmPilot Presse] " .. (ok and s or tostring(fmt)))
end

-- appel d'une fonction des autres domaines (ADBalerControl, ADWindrowScan) : ok, résultat ; false si elle manque
local function callOf(module, name, ...)
    local m = module ~= nil and _G[module] or nil
    local f = m ~= nil and m[name] or nil
    if type(f) ~= "function" then
        return false, nil
    end
    return FarmPilotCall(f, ...)
end

-- ------------------------------------------------------------------------------------------------------------
-- Petits calculs
-- ------------------------------------------------------------------------------------------------------------
local function normalize(x, z)
    local l = math.sqrt(x * x + z * z)
    if l < 1e-6 then
        return 0, 1
    end
    return x / l, z / l
end

local function clamp(v, a, b)
    return math.max(a, math.min(b, v))
end

local function dist2(ax, az, bx, bz)
    return math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2)
end

local function angleBetween(ax, az, bx, bz)
    local dot = clamp(ax * bx + az * bz, -1, 1)
    return math.deg(math.acos(dot))
end

-- angle signé (degrés) de a vers b, positif vers l'axe x du monde quand a regarde vers +z
local function signedAngle(ax, az, bx, bz)
    return math.deg(math.atan2(ax * bz - az * bx, ax * bx + az * bz)) * -1
end

-- droite d'une direction (x est, z sud : en regardant vers +z, la droite est vers -x) ; même sens que le « + » de
-- ADWindrowScan.centerOffset
local function rightOf(dx, dz)
    return -dz, dx
end

local function sideOf(hand, dx, dz)
    return hand * dz, -hand * dx
end

-- distance d'un point au segment [a, b]
local function segDist(px, pz, ax, az, bx, bz)
    local ux, uz = bx - ax, bz - az
    local l2 = ux * ux + uz * uz
    local t = 0
    if l2 > 1e-9 then
        t = clamp(((px - ax) * ux + (pz - az) * uz) / l2, 0, 1)
    end
    return dist2(px, pz, ax + ux * t, az + uz * t)
end

-- ------------------------------------------------------------------------------------------------------------
-- Ligne suivie (pick-up) : polyligne, un point par mètre ; s = abscisse, sE = abscisse du bout d'entrée
-- ------------------------------------------------------------------------------------------------------------
local Ref = {}

function Ref.new()
    return { x = {}, z = {}, s = {}, n = 0, sE = 0 }
end

function Ref.add(r, x, z)
    if r.n > 0 then
        local d = dist2(x, z, r.x[r.n], r.z[r.n])
        if d < 0.05 then
            return
        end
        r.n = r.n + 1
        r.s[r.n] = r.s[r.n - 1] + d
    else
        r.n = 1
        r.s[1] = 0
    end
    r.x[r.n], r.z[r.n] = x, z
end

-- points d'une liste {x, z} ajoutés tous les step mètres (le dernier aussi)
function Ref.addResampled(r, pts, step)
    if #pts == 0 then
        return
    end
    Ref.add(r, pts[1].x, pts[1].z)
    local carry = 0
    for i = 2, #pts do
        local ax, az, bx, bz = pts[i - 1].x, pts[i - 1].z, pts[i].x, pts[i].z
        local len = dist2(ax, az, bx, bz)
        local t = step - carry
        while t <= len - 1e-6 do
            Ref.add(r, ax + (bx - ax) * t / len, az + (bz - az) * t / len)
            t = t + step
        end
        carry = len - (t - step)
    end
    Ref.add(r, pts[#pts].x, pts[#pts].z)
end

function Ref.recompute(r, from)
    for i = math.max(2, from or 2), r.n do
        r.s[i] = r.s[i - 1] + dist2(r.x[i], r.z[i], r.x[i - 1], r.z[i - 1])
    end
end

-- indice du segment qui porte l'abscisse s (1 .. n-1)
function Ref.index(r, s)
    if r.n < 2 or s <= r.s[1] then
        return 1
    end
    if s >= r.s[r.n] then
        return math.max(1, r.n - 1)
    end
    local lo, hi = 1, r.n
    while hi - lo > 1 do
        local mid = math.floor((lo + hi) / 2)
        if r.s[mid] <= s then
            lo = mid
        else
            hi = mid
        end
    end
    return lo
end

-- point à l'abscisse s (prolongé tout droit avant le début et après la fin)
function Ref.point(r, s)
    if r.n == 1 then
        return r.x[1], r.z[1]
    end
    local i = Ref.index(r, s)
    local len = r.s[i + 1] - r.s[i]
    local t = len > 1e-6 and (s - r.s[i]) / len or 0
    return r.x[i] + (r.x[i + 1] - r.x[i]) * t, r.z[i] + (r.z[i + 1] - r.z[i]) * t
end

-- sens de la ligne à l'abscisse s (lissé sur ±h m)
function Ref.tangent(r, s, h)
    h = h or 1.5
    if r.n < 2 then
        return 0, 1
    end
    local ax, az = Ref.point(r, s - h)
    local bx, bz = Ref.point(r, s + h)
    if dist2(ax, az, bx, bz) < 1e-3 then
        local i = Ref.index(r, s)
        return normalize(r.x[i + 1] - r.x[i], r.z[i + 1] - r.z[i])
    end
    return normalize(bx - ax, bz - az)
end

-- abscisse et écart (+ = à droite) du point (x, z) ; cherché autour de hint (± win m) si donné ; au-delà des bouts :
-- sur le prolongement
function Ref.project(r, x, z, hint, win)
    if r.n < 2 then
        return 0, 0
    end
    local i0, i1 = 1, r.n - 1
    if hint ~= nil then
        i0 = Ref.index(r, hint - (win or 10))
        i1 = Ref.index(r, hint + (win or 10))
    end
    local bestD, bestS, bestLat = math.huge, 0, 0
    for i = i0, i1 do
        local ax, az, bx, bz = r.x[i], r.z[i], r.x[i + 1], r.z[i + 1]
        local ux, uz = bx - ax, bz - az
        local len = math.sqrt(ux * ux + uz * uz)
        if len > 1e-6 then
            ux, uz = ux / len, uz / len
            local t = (x - ax) * ux + (z - az) * uz
            local tc = t
            if not (i == 1 and t < 0) and not (i == r.n - 1 and t > len) then
                tc = clamp(t, 0, len)
            end
            local qx, qz = ax + ux * tc, az + uz * tc
            local d = dist2(x, z, qx, qz)
            if d < bestD then
                local rx, rz = rightOf(ux, uz)
                bestD = d
                bestS = r.s[i] + tc
                bestLat = (x - qx) * rx + (z - qz) * rz
            end
        end
    end
    return bestS, bestLat
end

-- points à l'abscisse s et juste après décalés de off (m, + = à droite de la ligne) : plein décalage au plus près,
-- moitié à 1 m devant (relu ensuite) ; ceux d'avant, déjà relus, ne bougent pas
function Ref.shift(r, s, off)
    local tx, tz = Ref.tangent(r, s)
    local rx, rz = rightOf(tx, tz)
    local first = nil
    for i = 1, r.n do
        local d = r.s[i] - s
        if d >= -0.5 and d <= 1.5 then
            local w = d <= 0.5 and 1 or (1.5 - d)
            r.x[i] = r.x[i] + rx * off * w
            r.z[i] = r.z[i] + rz * off * w
            first = first or i
        elseif r.s[i] > s + 1.5 then
            break
        end
    end
    if first ~= nil then
        Ref.recompute(r, first)
    end
end

ADWindrowBaleTask.Ref = Ref

-- ------------------------------------------------------------------------------------------------------------
-- Création
-- ------------------------------------------------------------------------------------------------------------
-- ctx = { fieldNums, fillTypes, baler, windrows (liste d'ADWindrowScan), scan (facultatif) } ; facultatif aussi :
-- ctx.progress = { done = n } (andains faits avant une recharge : compté dans le bandeau)
function ADWindrowBaleTask:new(vehicle, ctx)
    local o = ADWindrowBaleTask:create()
    o.taskType = "ADWindrowBaleTask"
    o.vehicle = vehicle
    o.ctx = ctx or {}
    o.baler = o.ctx.baler
    o.fillTypes = o.ctx.fillTypes or {}
    o.fieldSet = ADWindrowBaleTask.fieldSet(o.ctx.fieldNums)
    o.result = nil
    o.doneBefore = o.ctx.progress ~= nil and tonumber(o.ctx.progress.done) or 0
    o.doneCount = 0
    o.rescans = 0
    o.pressedSinceScan = 0
    o.rows = {}
    o:setRows(o.ctx.windrows or {})
    return o
end

function ADWindrowBaleTask:setUp()
    self.timer = 0
    self.state = "choose"
    self.strict = self:isStrict()
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    local okG, geo = FarmPilotCall(self.measureGeometry, self)
    self.geo = okG and geo or nil
    if self.geo ~= nil then
        local g = self.geo
        log("%s : pressage des andains, %d andain(s) au champ, pick-up (%s) à %.1f m derrière le tracteur, %.1f m de côté, %.1f m de large, timon %.1f m (%s), rayon %.1f m%s",
            self:name(), #self.rows, tostring(g.source), g.behind, g.gx, g.pickupWidth or 0, g.tow, tostring(g.towSource or "-"), g.rho,
            self.strict and ", champ strict : jamais hors du champ" or "")
    else
        log("%s : pressage des andains : géométrie de la presse illisible (%s)", self:name(), tostring(geo))
    end
end

function ADWindrowBaleTask:name()
    local sm = self.vehicle.ad ~= nil and self.vehicle.ad.stateModule or nil
    return tostring(sm ~= nil and sm:getName() or "?")
end

function ADWindrowBaleTask:setState(state)
    self.state = state
    self.timer = 0
end

function ADWindrowBaleTask:holdVehicle(dt)
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
end

function ADWindrowBaleTask:speedKmh()
    return math.abs((self.vehicle.lastSpeedReal or 0) * 3600)
end

local function endName(e)
    return e == 1 and "début" or "fin"
end

-- ------------------------------------------------------------------------------------------------------------
-- À chaque image
-- ------------------------------------------------------------------------------------------------------------
-- presse toujours attelée à ce tracteur (ou presse automotrice)
function ADWindrowBaleTask:balerAttached()
    local b = self.baler
    if b == nil or b.isDeleted or b.isDeleting then
        return false
    end
    if b == self.vehicle then
        return true
    end
    if ADBalerManager ~= nil and ADBalerManager.isAttached ~= nil and ADSeederManager ~= nil then
        local ok, att = FarmPilotCall(ADBalerManager.isAttached, b, self.vehicle)
        if ok then
            return att == true
        end
    end
    if b.getRootVehicle ~= nil then
        local ok, root = FarmPilotCall(b.getRootVehicle, b)
        return ok and root == self.vehicle
    end
    return true
end

function ADWindrowBaleTask:update(dt)
    self.timer = self.timer + dt
    if not self:balerAttached() then
        self:holdVehicle(dt)
        log("%s : presse dételée : arrêt", self:name())
        self:finish("detached")
        return
    end
    -- ficelle / filet vide : recharge (le mode fait le trajet)
    local okT, empty = callOf("ADBalerControl", "twineEmpty", self.baler)
    if okT and empty == true then
        self:holdVehicle(dt)
        log("%s : plus de ficelle / filet : arrêt pour la recharge (andain %s)", self:name(), self.current ~= nil and tostring(self.current.id) or "-")
        self:finish("refill")
        return
    end
    -- arrêt demandé par la presse (pleine, éjection, enrubannage) : on attend sur place
    local okS, stop = callOf("ADBalerControl", "mustStop", self.baler)
    if okS and stop == true and self.state ~= "planning" and self.state ~= "rescan" and self.state ~= "backout" then
        self:holdVehicle(dt)
        if self.stopSince == nil then
            self.stopSince = g_time or 0
            log("%s : arrêt demandé par la presse (pleine ou balle en sortie)", self:name())
        end
        self.timer = self.timer - dt
        return
    end
    if self.stopSince ~= nil then
        log("%s : la presse repart après %.1f s d'arrêt", self:name(), ((g_time or 0) - self.stopSince) / 1000)
        self.stopSince = nil
    end

    -- (19/11) pick-up baissé seulement sur la ligne de l'andain (approche droite comprise) ; relevé pendant les
    -- manœuvres et trajets entre deux andains (sinon les andains croisés sont ramassés en travers)
    local pickupDown = self.state == "line"
    if self.pickupDown ~= pickupDown then
        self.pickupDown = pickupDown
        callOf("ADBalerControl", "setPickup", self.baler, pickupDown)
    end

    if self.state == "choose" then
        self:updateChoose(dt)
    elseif self.state == "planning" then
        self:updatePlanning(dt)
    elseif self.state == "drive" then
        self:updateDrive(dt)
    elseif self.state == "line" then
        self:updateLine(dt)
    elseif self.state == "rescan" then
        self:updateRescan(dt)
    elseif self.state == "backout" then
        self:updateBackout(dt)
    elseif self.state == "enter" then
        self:updateEnter(dt)
    else
        self:holdVehicle(dt)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Fin
-- ------------------------------------------------------------------------------------------------------------
function ADWindrowBaleTask:finish(result)
    if self.result ~= nil then
        return
    end
    self.result = result
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self:clearZones()
    local total, done = self:counts()
    log("%s : pressage des andains fini (%s) : %d/%d andain(s) fait(s)%s", self:name(), tostring(result), done + self.doneBefore, total + self.doneBefore,
        self.rescans > 0 and string.format(", %d nouveau(x) balayage(s)", self.rescans) or "")
    self:finished()
end

function ADWindrowBaleTask:abort()
    self:clearZones()
end

function ADWindrowBaleTask:finished()
    self:clearZones()
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

-- { done, total, windrowId, index, left } : andains faits / total (ceux d'avant une recharge compris), andain en
-- cours, andains laissés (rien de faisable)
function ADWindrowBaleTask:getProgress()
    local total, done = self:counts()
    local left = 0
    for _, row in ipairs(self.rows) do
        if row.state == "left" then
            left = left + 1
        end
    end
    local row = self.current or (self.line ~= nil and self.line.row) or nil
    return { done = done + self.doneBefore, total = total + self.doneBefore, windrowId = row ~= nil and row.id or nil, index = row ~= nil and row.index or nil,
        left = left }
end

-- « Presse les andains (faits/total) »
function ADWindrowBaleTask:getI18nInfo()
    if self.state == "planning" then
        return self:getPlanningI18n()
    end
    local p = self:getProgress()
    return "$l10n_AD_task_autonomous_windrow;" .. string.format(" (%d/%d)", p.done, p.total)
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.WindrowBaleTask = fpp -- [morceau]
fpp.log, fpp.callOf, fpp.normalize, fpp.clamp, fpp.dist2, fpp.angleBetween = log, callOf, normalize, clamp, dist2, angleBetween -- [morceau]
fpp.signedAngle, fpp.rightOf, fpp.sideOf, fpp.segDist, fpp.Ref, fpp.endName = signedAngle, rightOf, sideOf, segDist, Ref, endName -- [morceau]
source(Utils.getFilename("scripts/Tasks/WindrowBaleTaskRows.lua", g_currentModDirectory)) -- andains à suivre et raccords -- [morceau]
source(Utils.getFilename("scripts/Tasks/WindrowBaleTaskPose.lua", g_currentModDirectory)) -- position, taille et rayon de l'ensemble -- [morceau]
source(Utils.getFilename("scripts/Tasks/WindrowBaleTaskField.lua", g_currentModDirectory)) -- limites du champ, culture et balles -- [morceau]
source(Utils.getFilename("scripts/Tasks/WindrowBaleTaskSweep.lua", g_currentModDirectory)) -- passage de l'ensemble sans rien toucher -- [morceau]
source(Utils.getFilename("scripts/Tasks/WindrowBaleTaskChoose.lua", g_currentModDirectory)) -- choix de l'andain suivant -- [morceau]
source(Utils.getFilename("scripts/Tasks/WindrowBaleTaskStart.lua", g_currentModDirectory)) -- départ, sortie d'impasse et entrée -- [morceau]
source(Utils.getFilename("scripts/Tasks/WindrowBaleTaskGo.lua", g_currentModDirectory)) -- trajet vers l'andain -- [morceau]
source(Utils.getFilename("scripts/Tasks/WindrowBaleTaskFollow.lua", g_currentModDirectory)) -- suivi de l'andain -- [morceau]
