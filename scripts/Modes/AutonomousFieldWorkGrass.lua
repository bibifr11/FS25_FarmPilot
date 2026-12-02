-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkGrass.lua
-- Mode Autonome, travail au champ avec notre plan : herbe (faucheuse, faneuse, andaineur), rouleau, broyeur
-- (17/11/2026).
--
-- Règles :
-- - Ces outils passent par le plan FarmPilot selon le réglage « Source du parcours » (Courseplay / FarmPilot / Auto),
--   comme le travail du sol : ADFieldWorkMode.KINDS reçoit « herbe », « rouleau » et « broyeur ». La récolte
--   (moissonneuse, récolteuses, ensileuse) n'est PAS concernée ici.
-- - Ordre (fiche de l'outil, FPToolProfile) : fourrières d'abord, puis les lignes. Rouleau : la dernière portion du
--   plan mène à l'entrée du champ rouleau baissé (aucune trace laissée), l'outil n'est levé qu'à la sortie du champ.
-- - Andaineur latéral : côté de l'andain transmis au plan (réglages du plan rangé, entrée du générateur), voir
--   FieldPlanGrass.lua.
-- - Culture debout (fiche de l'outil, standingCrop) : rouleau, broyeur, faneuse, andaineur n'en ont pas, les
--   manœuvres du plan passent partout dans le champ ; la faucheuse garde la zone libre (herbe déjà fauchée).
-- - Pas de cuve sur ces outils : aucun regard « cuve vide » (ADFieldWorkMode.NO_TANK).
-- - Carburant : même chemin que les autres outils du plan (FieldWorkTaskFuel.lua -> ADFieldWorkMode.onFuelLow :
--   arrêt hors manœuvre, outil levé, point retenu, plein seulement sous 5 %, reprise exacte au point).
-- - Mise en route avec la baisse, arrêt avec la levée, dépli au départ : FieldWorkTaskTool.lua.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur ADFieldWorkMode.makeSettings et .makeInput
-- (AutonomousFieldWorkTeam.lua) ; une ligne dans AutonomousFieldWorkTank.lua (watchTank : NO_TANK). Chargé par
-- register.lua après AutonomousFieldWorkManure.lua.
-- ============================================================================================================

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.KINDS.herbe = true
ADFieldWorkMode.KINDS.rouleau = true
ADFieldWorkMode.KINDS.broyeur = true
ADFieldWorkMode.KINDS.taille = true -- (02/12) prétailleuse de vigne
ADFieldWorkMode.NO_TANK = { sol = true, herbe = true, rouleau = true, broyeur = true, taille = true } -- outils sans cuve surveillée

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales : côté de l'andain dans les réglages et l'entrée du plan
-- ------------------------------------------------------------------------------------------------------------
if ADFieldWorkMode.makeSettings ~= nil then
    local baseSettings = ADFieldWorkMode.makeSettings
    function ADFieldWorkMode.makeSettings(fieldNum, slots, entry, ...)
        local s = baseSettings(fieldNum, slots, entry, ...)
        local first = slots ~= nil and slots[1] ~= nil and slots[1].profile or nil
        local side = first ~= nil and FPPlanGrass ~= nil and FPPlanGrass.side(first.windrowSide) or nil
        if s ~= nil and side ~= nil then
            s.windrowSide = side
            s.signature = tostring(s.signature) .. ";andain=" .. side
            ADFieldWorkMode.trace("champ %s : andaineur latéral, andain à %s : tours et lignes orientés", tostring(fieldNum), side)
        end
        if s ~= nil and first ~= nil and first.standingCrop == false then
            s.standingCrop = false
            s.signature = tostring(s.signature) .. ";sansCulture"
        end
        return s
    end
end

if ADFieldWorkMode.makeInput ~= nil then
    local baseInput = ADFieldWorkMode.makeInput
    function ADFieldWorkMode.makeInput(boundary, settings, outside, ...)
        local input = baseInput(boundary, settings, outside, ...)
        if input ~= nil and settings ~= nil and settings.windrowSide ~= nil then
            input.windrowSide = settings.windrowSide
        end
        if input ~= nil and settings ~= nil and settings.standingCrop == false then
            input.standingCrop = false
        end
        return input
    end
end
