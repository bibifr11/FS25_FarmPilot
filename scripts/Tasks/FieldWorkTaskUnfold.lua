-- ============================================================================================================
-- FarmPilot : FieldWorkTaskUnfold.lua
-- Travail au champ : outil replié au départ de la tâche (ou à la reprise après un rechargement) : la tâche le
-- déplie, attend la fin du dépli, puis relit sa géométrie (repères de travail dépliés) avant de rejoindre le plan.
-- 18/11/2026 (essai en jeu V1.1.3.8, champ 7, épandeur traîné MR BREDAL K105 : géométrie lue replié, décalage 5 m
-- et 7,3 m derrière au lieu de 0 et 10,8 m ; ligne d'approche à 5 m de côté, aucune baisse sur tout le 2e tour)
--
-- Règles appliquées :
-- - outil vu replié par la fiche (FPToolProfile : note « outil replie ») ou dépli en cours après prepareTool :
--   état « depli », véhicule arrêté, raison au HUD et dans la trace (FieldWorkTaskWait.lua) ;
-- - fin du dépli : au moins UNFOLD_MIN ms, plus aucun repli en mouvement et plus aucun outil replié (milieu du
--   repli accepté) ; au plus UNFOLD_TIMEOUT ms (dépli refusé par le jeu) : ATTENTION au journal, départ quand même ;
-- - géométrie relue (FPToolProfile.read, même outil) : décalage, repères avant / arrière ; journal avant / après ;
-- - puis départ ou reprise comme avant (startJoin depuis le point de départ).
--
-- Branché par : FieldWorkTask.lua (setUp : startUnfold ; update : état « depli » -> updateUnfold). Chargé après
-- FieldWorkTask.lua et FieldWorkTaskGame.lua (register.lua, liste des tâches).
-- ============================================================================================================

local T = FieldWorkTask
local log = FieldWorkTask.log

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
T.UNFOLD_MIN = 1000       -- ms d'attente au moins (le dépli commence à l'image suivante)
T.UNFOLD_TIMEOUT = 30000  -- ms au plus

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function profileFolded(p)
    for _, n in ipairs(p ~= nil and p.notes or {}) do
        if type(n) == "string" and string.find(n, "outil replie", 1, true) then
            return true
        end
    end
    return false
end

local function folding(io)
    return io.toolFolding ~= nil and io:toolFolding() == true
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- true si la tâche attend le dépli (prepareTool vient d'être appelé)
function T:startUnfold()
    local p = self.geo ~= nil and self.geo.profile or nil
    local readFolded = profileFolded(p)
    if not readFolded and not folding(self.io) then
        return false
    end
    self.unfold = { start = self.io:now(), readFolded = readFolded }
    log("%s : outil replié au départ%s : dépli avant de partir, géométrie relue une fois déplié (lue repliée : décalage %.1f m, outil à %.1f m derrière)",
        self:name(), readFolded and " (fiche de l'outil lue repliée)" or "", self.geo.gx or 0, self.geo.behind or 0)
    self:setState("depli")
    return true
end

function T:updateUnfold(dt)
    self.io:hold(dt)
    self:noteWait("dépli de l'outil")
    local u = self.unfold
    local elapsed = self.io:now() - u.start
    if elapsed < T.UNFOLD_MIN then
        return
    end
    local busy = folding(self.io)
    if busy and elapsed < T.UNFOLD_TIMEOUT then
        return
    end
    if busy then
        log("%s : ATTENTION outil toujours replié après %.0f s (dépli refusé par le jeu ?) : départ quand même", self:name(), elapsed / 1000)
    end
    self.unfold = nil
    local old = self.geo
    local p = self.io.readProfile ~= nil and self.io:readProfile() or nil
    local same = p ~= nil and type(p) == "table" and (old.profile == nil or old.profile.toolId == nil or p.toolId == old.profile.toolId)
    if same then
        self.geo = self.io:geometry(p)
        local g = self.geo
        log("%s : outil déplié en %.1f s : géométrie relue%s : décalage %.1f -> %.1f m, outil à %.1f -> %.1f m derrière, largeur %.1f m", self:name(),
            elapsed / 1000, profileFolded(p) and " (encore vue repliée)" or "", old.gx or 0, g.gx or 0, old.behind or 0, g.behind or 0, g.width or 0)
    else
        log("%s : outil déplié en %.1f s : géométrie de départ gardée (fiche de l'outil illisible)", self:name(), elapsed / 1000)
    end
    self:setState("start")
    self:startJoin(self:joinIndexFrom(self.idx), nil, self.startIndex > 1 and "reprise" or "départ")
end

-- ------------------------------------------------------------------------------------------------------------
-- Véhicule du jeu (FieldWorkTaskGame)
-- ------------------------------------------------------------------------------------------------------------
local GM = FieldWorkTaskGame
if GM ~= nil then
    local function call(f, ...)
        if type(f) ~= "function" then
            return nil
        end
        local ok, a = FarmPilotCall(f, ...)
        if ok then
            return a
        end
        return nil
    end

    -- dépli en cours, ou outil encore replié (milieu du repli accepté)
    function GM:toolFolding()
        for _, o in ipairs(self.tools or {}) do
            local f = o.spec_foldable
            if f ~= nil and f.foldingParts ~= nil and #f.foldingParts > 0 then
                local t = f.foldAnimTime
                local atMiddle = f.foldMiddleAnimTime ~= nil and t ~= nil and math.abs(t - f.foldMiddleAnimTime) < 0.01
                if not atMiddle then
                    if (f.foldMoveDirection or 0) ~= 0 and t ~= nil and t > 0.001 and t < 0.999 then
                        return true
                    end
                    if o.getIsUnfolded ~= nil and call(o.getIsUnfolded, o) == false then
                        return true
                    end
                end
            end
        end
        return false
    end

    -- fiche de l'outil relue (repères du moment)
    function GM:readProfile()
        if FPToolProfile == nil or FPToolProfile.read == nil then
            return nil
        end
        return call(FPToolProfile.read, self.vehicle)
    end
end

return T
