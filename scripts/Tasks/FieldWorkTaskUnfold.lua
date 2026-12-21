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
local F = FieldWorkTaskFollow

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
        g.cutLeads = old.cutLeads -- [FP arracheuse-coupe-dirige] arracheuse : la coupe dirige, gardé après le dépli
        log("%s : outil déplié en %.1f s : géométrie relue%s : décalage %.1f -> %.1f m, outil à %.1f -> %.1f m derrière, largeur %.1f m", self:name(),
            elapsed / 1000, profileFolded(p) and " (encore vue repliée)" or "", old.gx or 0, g.gx or 0, old.behind or 0, g.behind or 0, g.width or 0)
        if self.vineCenterTractor ~= nil then self:vineCenterTractor("après dépli") end
    else
        log("%s : outil déplié en %.1f s : géométrie de départ gardée (fiche de l'outil illisible)", self:name(), elapsed / 1000)
    end
    self:setState("start")
    if self.vineStartToolOn ~= nil then self:vineStartToolOn() end -- [FP Vigne-outil-pret-avant-rang 1.5.8.2] outil en route avant de rouler
    self:startJoin(self:joinIndexFrom(self.idx), nil, self.startIndex > 1 and "reprise" or "départ")
end

-- ------------------------------------------------------------------------------------------------------------
-- (28/11, champ 27, Patriot 4450 36 m : bras dépliés au départ au point 8, au bord du champ, dans les arbres, machine
-- bloquée) épandeur ou pulvérisateur à bras (traîné ou automoteur) : jamais de dépli au bord du champ. Au départ, si
-- les bras dépliés sortiraient du champ ou toucheraient un obstacle (arbre, haie, poteau), il part bras repliés ;
-- contrôle tous les BOOM_CHECK_MS ms : dès que toute la largeur des bras a la place (sur le champ, sans obstacle, à
-- l'endroit de l'outil et BOOM_AHEAD m devant), arrêt et dépli, puis la jonction reprend. Toujours replié au début du
-- travail (outil sur un morceau à baisser) : arrêt et attente sur place, jamais de dépli dans les arbres.
-- ------------------------------------------------------------------------------------------------------------
T.BOOM_MIN_WIDTH = 12   -- m : bras à partir de cette largeur de travail
T.BOOM_STEP = 2         -- m entre deux points contrôlés sur la largeur
T.BOOM_MARGIN = 0       -- m de plus de chaque côté (obstacles ; la passe de bord met le bout des bras sur le contour)
T.BOOM_AHEAD = 4        -- m : 2e ligne contrôlée devant l'outil
T.BOOM_CHECK_MS = 500
T.BOOM_OBST_HALF = 0.5  -- m autour de chaque point contrôlé (obstacles fixes)
T.BOOM_FIELD_TOL = 0.5  -- m : bout des bras contrôlé sur le champ à ça près (passe de bord : bout des bras sur le contour)

local function isBoom(o)
    local f = o.spec_foldable
    return (o.spec_sprayer ~= nil or o.spec_fertilizingSprayer ~= nil) and f ~= nil and f.foldingParts ~= nil and #f.foldingParts > 0
end

-- largeur des bras, ou nil si aucun outil à bras replié
function T:boomWidth()
    local io = self.io
    local any = false
    for _, o in ipairs(io ~= nil and io.tools or {}) do
        if isBoom(o) and o.getIsUnfolded ~= nil then
            local ok, unfolded = FarmPilotCall(o.getIsUnfolded, o)
            if ok and unfolded == false then
                any = true
            end
        end
    end
    local w = self.geo ~= nil and tonumber(self.geo.width) or nil
    local pw = self.plan ~= nil and tonumber(self.plan.width) or nil
    if pw ~= nil and (w == nil or pw > w) then w = pw end
    if not any or w == nil or w < T.BOOM_MIN_WIDTH then
        return nil
    end
    return w
end

-- true si toute la largeur des bras dépliés est sur le champ et libre, là où est l'outil
function T:boomClear(w)
    local io = self.io
    if io == nil or io.onField == nil or io.tractorPose == nil then
        return true
    end
    local x, z, hx, hz = io:tractorPose()
    local lx, lz = F.left(hx, hz)
    local behind = self.geo ~= nil and self.geo.behind or 0
    -- champ : largeur de travail à BOOM_FIELD_TOL près (sur la passe de bord, le bout des bras est sur le contour) ;
    -- obstacles : largeur + BOOM_MARGIN
    local half = w / 2 + T.BOOM_MARGIN
    local fieldHalf = math.max(w / 2 - T.BOOM_FIELD_TOL, 0)
    for _, along in ipairs({ -behind, -behind + T.BOOM_AHEAD }) do
        local cx, cz = x + hx * along, z + hz * along
        local d = -half
        while d <= half + 0.01 do
            local px, pz = cx + lx * d, cz + lz * d
            if math.abs(d) <= fieldHalf + 0.01 and io:onField(px, pz) ~= true then
                return false, d
            end
            if FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil then
                local ok, what = pcall(FPPlanBorder.obstacleAt, px, pz, T.BOOM_OBST_HALF)
                if ok and what ~= nil then
                    return false, d
                end
            end
            d = d + T.BOOM_STEP
        end
    end
    return true
end

-- au départ : true si le dépli est remis à plus tard (bras repliés, ils n'ont pas la place ici)
function T:boomUnfoldLater()
    local w = self:boomWidth()
    if w == nil then
        return false
    end
    local ok, d = self:boomClear(w)
    if ok then
        return false
    end
    self.unfoldLater = { w = w, t = self.io:now() }
    log("%s : bras de %.0f m : pas la place de les déplier ici (bord du champ ou obstacle à %.0f m de côté) : il part bras repliés, dépli dès qu'ils ont la place",
        self:name(), w, d or 0)
    return true
end

-- pendant la jonction : true si la tâche s'arrête pour déplier (ou attend la place)
function T:checkBoomUnfold(dt)
    local u = self.unfoldLater
    local now = self.io:now()
    local st = self.state
    if st ~= "approche" and st ~= "chemin" and st ~= "manoeuvre" and st ~= "rang" and st ~= "start" then
        return false
    end
    local working = st == "rang"
    if not working and now - (u.t or 0) < T.BOOM_CHECK_MS then
        return false
    end
    u.t = now
    if self:boomClear(u.w) then
        self.unfoldLater = nil
        log("%s : bras de %.0f m : la place est libre ici : arrêt et dépli", self:name(), u.w)
        self:resetDriving()
        self.io:prepareTool()
        if self:startUnfold() then
            return true
        end
        self:startJoin(self:joinIndexFrom(self.idx), nil, "dépli des bras")
        return true
    end
    if working then
        -- jamais de dépli dans les arbres : attente sur place, nouvel essai
        self.io:hold(dt)
        self:noteWait("pas la place de déplier les bras")
        if not u.waitLogged then
            u.waitLogged = true
            log("%s : ATTENTION travail à commencer bras repliés, pas la place de les déplier : arrêt sur place", self:name())
        end
        return true
    end
    return false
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
