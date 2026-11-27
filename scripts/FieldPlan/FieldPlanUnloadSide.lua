-- ============================================================================================================
-- FarmPilot : FieldPlanUnloadSide.lua
-- Plan de l'ENSILEUSE : côté prévu pour la benne à chaque point (derrière, à gauche, à droite) et « premier tour ».
-- Table globale FPPlanUnloadSide.
-- 18/11/2026
--
-- Règles appliquées :
-- - seulement pour l'ensileuse (input.chopper) : la moissonneuse et les autres outils n'ont aucun champ en plus ;
-- - premier tour de fourrière (ring = 1) : benne DERRIÈRE l'ensileuse (la goulotte donne sur le bord du champ,
--   pas de place à côté) ; tour d'îlot : derrière aussi (la goulotte y donne sur la culture) ;
-- - ensuite (tours suivants, lignes) : côté de la goulotte, qui donne toujours sur le déjà récolté
--   (FieldPlanHarvest.lua) ;
-- - (18/11) sens des tours qui met la goulotte côté culture (Auto ou imposé, FieldPlanDirection.lua) : benne
--   DERRIÈRE sur tous les tours de fourrière (la goulotte y donne sur la culture debout), à côté sur les lignes ;
-- - points de manœuvre, liaisons : rien (les bennes gardent leur logique de virage) ;
-- - champ du point : unloadSide = "derriere" | "gauche" | "droite" (gardé par FPPlanStore avec le plan) ;
--   plan rangé avant ce fichier : relu d'après ring (tour 1 = derrière), même réponse ;
-- - « premier tour » : jusqu'au premier point qui prévoit la benne à côté ; sert à la relève (benne remplie au
--   maximum au premier tour, relève à 90 % ensuite : CombineUnloaderModeChopperRelay.lua).
-- - PUR CALCUL : aucun appel au jeu.
--
-- Branché par : FieldPlanGenerator.lua (une ligne, après l'ordre des points), lu par
-- CombineUnloaderModeChopperRelay.lua. Chargé par register.lua avec les fichiers FieldPlan.
-- ============================================================================================================

FPPlanUnloadSide = {}
local U = FPPlanUnloadSide

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
U.REAR = "derriere"
U.SIDES = { left = "gauche", right = "droite" }
U.BACK_SCAN = 400 -- points regardés en arrière au plus pour trouver le dernier côté prévu (manœuvre, liaison)

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function isManeuver(w)
    return w.kind == "turn" or w.kind == "link" or w.maneuver ~= nil
end

-- côté prévu d'un point, ou nil (manœuvre, liaison, plan sans ensileuse)
function U.side(w)
    if type(w) ~= "table" then
        return nil
    end
    if w.unloadSide == U.REAR or w.unloadSide == "gauche" or w.unloadSide == "droite" then
        return w.unloadSide
    end
    -- plan rangé avant le 18/11 : le tour 1 se relit sur ring
    if w.unloadSide == nil and w.ring == 1 and not isManeuver(w) then
        return U.REAR
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- pose le côté prévu sur les points d'un plan d'ensileuse ; pipeSide = "left" | "right" ; pipeToCrop (18/11) = la
-- goulotte donne sur la culture pendant les tours de fourrière
-- (22/11) ringClockwise facultatif = sens des tours retenu : sur les tours de fourrière (2e tour et plus), benne du
-- côté déjà récolté = l'extérieur (horaire : à gauche, anti-horaire : à droite), goulotte de l'ensileuse orientable
function U.mark(wps, pipeSide, pipeToCrop, ringClockwise)
    local side = U.SIDES[pipeSide] or U.SIDES.right
    local ringSide = side
    if ringClockwise == true then
        ringSide = U.SIDES.left
    elseif ringClockwise == false then
        ringSide = U.SIDES.right
    end
    local rear, beside = 0, 0
    for _, w in ipairs(wps or {}) do
        if not isManeuver(w) and (w.kind == "row" or w.kind == "headland" or w.kind == "entry") then
            if w.ring == 1 or w.island ~= nil or (pipeToCrop == true and w.ring ~= nil) then
                w.unloadSide = U.REAR
                rear = rear + 1
            else
                w.unloadSide = (w.ring ~= nil and w.kind == "headland") and ringSide or side
                beside = beside + 1
            end
        end
    end
    return rear, beside
end

-- côté prévu au point i (le dernier prévu avant lui pendant une manœuvre), ou nil
function U.sideAt(wps, i)
    if wps == nil then
        return nil
    end
    local k = math.min(i or 1, #wps)
    local stop = math.max(1, k - U.BACK_SCAN)
    while k >= stop do
        local s = U.side(wps[k])
        if s ~= nil then
            return s
        end
        k = k - 1
    end
    return nil
end

-- premier tour : la benne est prévue derrière, ou rien n'a encore été prévu à côté
function U.firstTour(wps, i)
    local s = U.sideAt(wps, i)
    return s == nil or s == U.REAR
end

return U
