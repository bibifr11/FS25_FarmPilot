-- ============================================================================================================
-- FarmPilot : FieldPlanHarvest.lua
-- Plan du champ pour la récolte (moissonneuse, récolteuses de pommes de terre, betteraves… ; jamais l'ensileuse) :
-- côté de la goulotte vers la partie déjà récoltée. Table globale FPPlanHarvest.
-- 17/11/2026
--
-- Règles appliquées :
-- - PUR CALCUL, déterministe (aucun appel au jeu) ; sans côté de goulotte dans l'entrée (input.pipeSide), rien ne
--   change : mêmes plans, même empreinte qu'avant ;
-- - input.pipeSide = "left" | "right" (côté de la goulotte, repère du véhicule) ;
-- - fourrières (récoltées d'abord) : chaque tour est conduit dans le sens qui met la goulotte vers l'extérieur
--   (bord du champ ou tour précédent, déjà récoltés) : goulotte à gauche = sens « clockwise » du générateur
--   (aire signée positive dans le repère x, z), à droite = l'inverse ;
-- - lignes : (19/11) dans l'ordre 1, 2, 3… depuis un bord du bloc, jamais de ligne sautée ni de grande boucle qui
--   enjambe des lignes : chaque demi-tour va vers la ligne voisine (ampoule, ampoule avec recul… choisis par le
--   catalogue de manœuvres) ; la 1re ligne met la goulotte vers le bord du bloc (côté fourrière, déjà récolté),
--   puis le sens alterne d'une ligne à l'autre ;
-- - le coin d'attaque reste choisi par le calcul exact de l'ordre des blocs (FieldPlanOrder) : sur les 4 coins,
--   2 seulement sont possibles pour un côté de goulotte (les deux autres donnent le même parcours).
--
-- Branché par : FieldPlanGenerator.lua (empreinte, sens des tours, repère des lignes : une ligne chacun) et
-- FieldPlanOrder.lua (O.traverse : une ligne) ; chargé par register.lua avec les fichiers FieldPlan.
-- ============================================================================================================

FPPlanHarvest = {}
local PH = FPPlanHarvest

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
PH.SIDES = { left = 1, right = -1 } -- côté de la goulotte -> signe (gauche du véhicule = +1)
PH.CIRCUIT = false -- (19/11) true = ancien ordre « en circuit » (1, n, 2, n-1… : lignes sautées) ; false = 1, 2, 3…

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- côté de la goulotte de l'entrée du générateur, ou nil (pas de récolte à goulotte)
function PH.side(input)
    local s = input ~= nil and input.pipeSide or nil
    if s == "left" or s == "right" then
        return s
    end
    return nil
end

-- sens des tours de fourrière (argument clockwise de FPPlanHeadlands) : goulotte vers l'extérieur
function PH.clockwise(input)
    local s = PH.side(input)
    if s == "left" then
        return true
    elseif s == "right" then
        return false
    end
    return input == nil or input.clockwise ~= false
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale : ordre des lignes d'un bloc (même contrat que FPPlanOrder.traverse)
-- ------------------------------------------------------------------------------------------------------------
-- frame.pipeSide posé par le générateur ; entry 1..4 : > 2 = commencer par la dernière ligne du bloc
function PH.traverse(frame, block, entry)
    local R = FPPlanRows
    local rows = block.rows
    local n = #rows
    local ps = PH.SIDES[frame.pipeSide] or 1
    -- sens en v du bord « bas » (ligne 1) vu depuis le bord « haut » (ligne n)
    local sgnLow = 1
    if n > 1 and rows[1].v > rows[n].v then
        sgnLow = 1
    elseif n > 1 then
        sgnLow = -1
    end
    -- (19/11) lignes dans l'ordre 1, 2, 3… (jamais de ligne sautée) : demi-tour vers la ligne VOISINE, choisi par le
    -- catalogue (ampoule, ampoule avec recul…) ; la 1re ligne met la goulotte vers le bord du bloc (déjà récolté),
    -- puis le sens alterne d'une ligne à l'autre
    local order = {}
    local fromLow = not (entry > 2)
    if PH.CIRCUIT then
        -- ordre « en circuit » (lignes sautées, grandes boucles) : coupé par défaut, gardé pour un futur labour en planche
        local lo, hi = 1, n
        while lo <= hi do
            if fromLow then
                order[#order + 1] = { k = lo, hv = sgnLow }
                lo = lo + 1
            else
                order[#order + 1] = { k = hi, hv = -sgnLow }
                hi = hi - 1
            end
            fromLow = not fromLow
        end
    else
        local hv = fromLow and sgnLow or -sgnLow
        for i = 1, n do
            order[i] = { k = fromLow and i or (n + 1 - i), hv = hv }
            hv = -hv
        end
    end
    local list = {}
    for i, o in ipairs(order) do
        local r = rows[o.k]
        -- en roulant dans le sens +u, la gauche du véhicule regarde vers -v : goulotte (ps) vers hv => su = -hv * ps
        local su = -o.hv * ps
        local ua, ub = r.u1, r.u2
        if (ub - ua >= 0 and su < 0) or (ub - ua < 0 and su > 0) then
            ua, ub = ub, ua
        end
        local ax, az = R.toXZ(frame, ua, r.v)
        local bx, bz = R.toXZ(frame, ub, r.v)
        list[i] = { a = { x = ax, z = az }, b = { x = bx, z = bz } }
    end
    return list
end

return PH
