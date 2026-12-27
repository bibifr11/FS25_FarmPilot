-- ============================================================================================================
-- FarmPilot : FieldWorkTaskFieldAvoid.lua
-- Récolte à trémie (moissonneuse ; jamais l'ensileuse) : ÉCART AU CHAMP. Un obstacle fixe vu devant (branches qui
-- dépassent du bord, poteau...) sur une passe, coupe au travail : la machine se décale vers l'intérieur du champ,
-- passe l'obstacle en récoltant, puis revient sur sa ligne. Table globale FieldWorkTaskFieldAvoid.
-- 21/11/2026, 1.1.9.5 (Lexion champ 56 : arrêt « obstacle » sous les arbres du bord, sur le tour de fourrière,
-- puis « Obstacle au demi-tour » et blocage)
--
-- Règles appliquées (21/11) :
-- - moissonneuse seulement (task.harvest), outil porté devant (pas de récolteuse traînée) ;
-- - seulement sur une passe du plan (tronçon outil, en avant, coupe baissée, état « rang ») ; jamais pour un
--   véhicule vu par le capteur (benne, tracteur : comportement habituel, il attend qu'il parte) ;
-- - décalage de 1 à 2,5 m (DV) vers l'intérieur du champ, du côté de la culture ou du déjà coupé, jamais vers
--   l'extérieur ; le plus petit décalage dont la bande de coupe reste sur le champ (ou sa bordure) sans obstacle
--   fixe connu ; un décalage qui ne suffit pas (capteur toujours en alerte HOLD_MAX ms) : décalage suivant, puis
--   comportement habituel ;
-- - pas la place pour le glissement en S avant l'obstacle : coupe levée, recul sur sa trace (sur le récolté, sans
--   culture) de BACK_MAX m au plus, coupe baissée, puis S ; jamais de recul coupe baissée ;
-- - coupe baissée pendant tout le décalage (la culture balayée est récoltée), retour en S doux sur la ligne après
--   l'obstacle (machine entière passée), puis le plan reprend sur la même passe ; la bande au pied de l'obstacle
--   reste debout (comme l'écart des arbres du plan, FieldPlanTreeShift.lua) ;
-- - pas la place (hors du champ, obstacle fixe, fin de passe trop proche, côté intérieur inconnu) : comportement
--   habituel (FieldWorkTaskObstacle.lua), une ligne au journal ;
-- - pendant l'écart : état « manoeuvre » (les bennes attendent), texte du HUD « Écart d'un obstacle » ;
-- - toutes les machines et tous les outils, sauf la vigne (26/12 ; arracheuse à coupe loin devant : 24/12) : chaque partie de la machine (coupe, ventre, arrière, bras replié) est
--   comparée aux objets fixes à sa vraie largeur dépliée, voir « Ecart-par-partie » ;
-- - traces privées « [FP-Plan] ».
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask:onObstacle, :update et
-- :getInfoText. Chargé par register.lua après FieldWorkTaskStartClear.lua.
-- ============================================================================================================

FieldWorkTaskFieldAvoid = {}
local FA = FieldWorkTaskFieldAvoid

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FA.DV = { 1.0, 1.5, 2.0, 2.5, 3.0, 3.5, 4.0 } -- m de décalage essayés, dans l'ordre
FA.AHEAD = 20            -- m après l'obstacle : un autre obstacle du bord vu là, la machine reste décalée jusqu'après lui (28/11 : 40 -> 20, au-delà retour puis nouvel écart)
FA.PROBE_HIGH = 4.5      -- m : haut de la sonde des obstacles suivants si la hauteur de l'attelage est inconnue
FA.HIGH_MARGIN = 0.3     -- m au-dessus de l'attelage (27/11 : hauteur lue sur la machine et ses outils)
FA.PROBE_HALF = 0.45     -- m : demi-côté de la sonde
FA.INTERIOR = 20         -- m : sonde de l'intérieur du champ pour choisir le côté
FA.PASS_EXTRA = 3        -- m après l'obstacle avant de revenir (28/11 : 12 -> 3, écart juste le temps du passage : coupe passée, le corps est loin du bord)
FA.HEADER_MARGIN = 1.0   -- m : coupe déjà décalée à ça avant l'obstacle
FA.EDGE_MARGIN = 0.5     -- m sondés en plus au bord extérieur de la coupe
FA.BACK_MAX = 25         -- m de recul au plus pour prendre le S
FA.TAIL = 3              -- m droits sur la ligne après le retour
FA.HOLD_MAX = 4000       -- ms bloqué par le capteur pendant l'écart : décalage pas suffisant
FA.BODY_HALF = 1.8       -- m : demi-largeur de la machine (recul sur sa trace)
FA.DV_MAX = 6.0          -- m : décalage au plus pour un obstacle vu par le bras de vidange
-- [FP-DEBUT Ecart-mesure-continue] (18/12, Varitron 470 champ 56 : écart de 4 m sur une seule mesure du bras, puis
-- retour sur la ligne sans regarder la suite, fin dans les arbres suivants)
FA.MEASURE_MS = 250      -- ms entre deux lectures du capteur de distance de côté pendant l'écart
FA.CONFIRM_MS = 1500     -- ms : 2e mesure du bras de vidange attendue dans ce délai avant de lancer l'écart
FA.CONFIRM_DIFF = 1.0    -- m : écart entre les deux mesures au plus (sinon on attend une 3e)
FA.WIDEN_MIN = 0.1       -- m de marge manquante sur la ligne décalée avant d'élargir l'écart
FA.RETURN_LOOK = 8       -- m avant le début du retour : le retour est vérifié à partir d'ici
FA.RETURN_EXTRA = 0      -- m mesurés libres après la fin du retour (retour = S + 3 m droits) (plus loin : le capteur devant le bras relance un écart)
FA.EXTEND_MAX = 12       -- prolongations au plus par écart
FA.CLEAR = 0.3           -- m entre le bout du bras et l'obstacle (19/12 : 30 cm suffisent ; capteur : AHEAD_CLEAR 1,0)
-- [FP-DEBUT Ecart-voie-voisine] (20/12, 1.7.4.7 Varitron 470 champ 56, point 643 : écart de 3,2 m, retour lancé, arbre
-- suivant vu sur la ligne « à -1,0 m du bout du bras », écart refait, contacts du bras, zigzag ; S au rayon de braquage
-- tout juste, coupe 9 m devant les roues)
FA.LANE_SNAP = 0.5       -- écart du bras plus grand que ça x la largeur de travail : la machine passe sur la voie voisine (multiple de la largeur)
FA.S_RADIUS_K = 1.5      -- S de l'écart et du retour : au moins ce rayon x le rayon de braquage
FA.MACHINE_LEN = 10      -- m : longueur de la machine si le jeu ne la donne pas (retour : longueur regardée en plus)
-- [FP-FIN Ecart-voie-voisine]
-- [FP-FIN Ecart-mesure-continue]

local abs, max, min, ceil, sqrt = math.abs, math.max, math.min, math.ceil, math.sqrt

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function F()
    return FieldWorkTaskFollow
end

local function PK()
    return FieldWorkTaskPocket
end

local function PS()
    return FieldWorkTaskPocketSense
end

-- l'écart peut-il commencer ici ?
function FA.eligible(task, o)
    local leg = task.leg
    if task.geo == nil or o == nil then
        return false
    end
    if o.parts ~= nil then
        -- [FP Ecart-partout] machine mesurée partie par partie : toutes les machines, tous les outils
        if not FA.partsOn(task) then
            return false
        end
    elseif task.harvest == nil or task.geo.trailed then
        return false
    end
    if o.what ~= "devant" then
        return false -- véhicule (il attend qu'il parte), derrière, bloqué sans raison connue : comportement habituel
    end
    if leg == nil or leg.virtual or leg.reverse or leg.mode ~= "tool" or task.toolCmd ~= "down" or task.state ~= "rang" then
        return false
    end
    if PK() == nil or PK().driveStep == nil or PS() == nil then
        return false
    end
    return true
end

-- côté intérieur du champ (+1 gauche, -1 droite) au point u du repère, ou nil
local function insideSide(task, fr, u)
    local best = nil
    for _, s in ipairs({ 1, -1 }) do
        local x, z = PK().toWorld(fr, u, s * FA.INTERIOR)
        local g = PS().ground(task, x, z)
        local score = g == "champ" and 2 or (g == "bordure" and 1 or 0)
        if best == nil or score > best.score then
            best = { s = s, score = score, tie = false }
        elseif score == best.score then
            best.tie = true
        end
    end
    if best == nil or best.score < 2 or best.tie then
        return nil
    end
    return best.s
end

-- (28/11, Lexion champ 7 : bord en courbe, écart tracé tout droit dans le sens du point de départ, reprise 7,5 m à
-- côté de la ligne, 11° de travers) ligne de la passe telle que le plan la trace : abscisse u = longueur parcourue
-- sur les points du plan depuis l'origine du repère fr (u <= 0 : droite du repère, comme avant)
local function passLine(task, fr, k0, uMax)
    local wps = task.wps
    local k = max(2, k0)
    local b = wps[k]
    local s = PK().toLine(fr, b.x, b.z)
    local line = { { s = 0, x = fr.x, z = fr.z, dx = fr.dx, dz = fr.dz }, sOf = { [k] = s } }
    local prev = b
    while k < #wps and s < uMax do
        k = k + 1
        local q = wps[k]
        local dx, dz, l = F().norm(q.x - prev.x, q.z - prev.z)
        if l ~= nil and l > 1e-3 then
            line[#line + 1] = { s = s, x = prev.x, z = prev.z, dx = dx, dz = dz }
            s = s + l
            prev = q
        end
        line.sOf[k] = s
    end
    return line
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldWorkTaskFieldAvoid = fpp -- [morceau]
fpp.FA, fpp.log, fpp.F, fpp.PK, fpp.PS, fpp.insideSide = FA, log, F, PK, PS, insideSide -- [morceau]
fpp.passLine = passLine -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskFieldAvoidParts.lua", g_currentModDirectory)) -- écart de chaque partie de la machine -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskFieldAvoidBuild.lua", g_currentModDirectory)) -- tracé de l'écart et retour dans la ligne -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskFieldAvoidAngle.lua", g_currentModDirectory)) -- obstacle à un angle et mesure le long de la ligne -- [morceau]
return FA
