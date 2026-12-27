-- [morceau] Hold : repli, largeur et reprise des bras au champ. Suite de FieldWorkTaskArmsField.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskArmsField -- [morceau]
local GM, safe, nameOf, isBoom, boomTools, rootOf = fpp.GM, fpp.safe, fpp.nameOf, fpp.isBoom, fpp.boomTools, fpp.rootOf -- [morceau]
local foldedAt, poseVal, moving = fpp.foldedAt, fpp.poseVal, fpp.moving -- [morceau]
GM.ARMS_FIELD.JOINT_TOL = 0.5    -- m : pièce qui touche rattachée à l'articulation à ce près
GM.ARMS_FIELD.START_MARGIN = 0.5   -- m gardés entre le bout déplié et l'obstacle, au dépli partiel
GM.ARMS_FIELD.RETRY_MS = 500       -- ms entre deux essais de relevé (outil en mouvement)
GM.ARMS_FIELD.LEAD_MARGIN = 2      -- m de plus que la longueur du bout quand il se replie vers l'avant

local function plog(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    print("[FP-Plan] " .. (ok and text or tostring(fmt)))
end

local function dlog(fmt, ...)
    if GM.sensorDebug ~= nil and GM.sensorDebug() then
        local ok, text = pcall(string.format, fmt, ...)
        print("[FP-Capteur] " .. (ok and text or tostring(fmt)))
    end
end

-- largeur traitée : noeuds des zones de travail ramenés à l'articulation du niveau en cours (ou remis en place)
local function applyNarrow(arms, p)
    for _, a in ipairs(p.areas) do
        local sd = a.x > 0.3 and arms.sides.gauche or (a.x < -0.3 and arms.sides.droite or nil)
        if sd ~= nil then
            local L = sd.level or 0
            local limit = L > 0 and sd.levels[math.min(L, #sd.levels)] or nil
            if limit ~= nil and math.abs(a.x) > limit then
                local wx, wy, wz = localToWorld(p.root, (a.x > 0 and 1 or -1) * limit, a.y, a.z)
                local lx, ly, lz = worldToLocal(getParent(a.node), wx, wy, wz)
                setTranslation(a.node, lx, ly, lz)
                a.moved = true
            elseif a.moved and (sd.moving ~= true) then
                setTranslation(a.node, a.tr[1], a.tr[2], a.tr[3])
                a.moved = nil
            end
        end
    end
end

-- on = false : pulvé coupé (retenu) ; on = true : remis en marche seulement si la tâche a l'outil au travail (want),
-- sinon simplement rendu à la tâche (recul, liaison, outil levé : il reste coupé)
local function spray(arms, on, want)
    for _, o in ipairs(arms.tools) do
        if o.setIsTurnedOn ~= nil then
            if not on then
                if safe(o.getIsTurnedOn, o) == true then
                    arms.sprayWasOn = true
                    safe(o.setIsTurnedOn, o, false)
                end
            elseif arms.sprayWasOn and want ~= false and safe(o.getIsTurnedOn, o) ~= true then
                safe(o.setIsTurnedOn, o, true)
            end
        end
    end
    if on then
        arms.sprayWasOn = nil
    end
end

-- pièce réelle du côté qui touche : nom de l'objet, distance au centre du bout intérieur de la pièce la plus proche
local function sideContact(self, arms, p, side)
    local hitName, xc, part
    for _, a in ipairs(arms.list) do
        if a.side == side then
            local b = a.box
            local x, y, z = localToWorld(a.node, b.c[1], b.c[2], b.c[3])
            local rx, ry, rz = getWorldRotation(a.node)
            local hit = self:armsBox(x, y, z, rx, ry, rz, b.e, GM.SENSOR_COLORS.machine)
            if hit ~= nil then
                local inner = a.x0
                if inner == nil then
                    local lx = worldToLocal(p.root, x, y, z)
                    inner = math.max(0, math.abs(lx or 0) - (b.size or 0) / 2)
                end
                if xc == nil or inner < xc then
                    hitName, xc, part = hit, inner, a.part or tostring(getName(a.node))
                end
            end
        end
    end
    return hitName, xc, part
end

-- tronçon ouvert (fantôme) entre deux distances au centre : nom de l'objet touché ou nil
local function ghostContact(self, arms, p, side, from, to)
    for _, a in ipairs(arms.list) do
        local gb = a.ghost
        if gb ~= nil and a.side == side then
            local lo, hi = math.abs(gb.c[1]) - gb.e[1], math.abs(gb.c[1]) + gb.e[1]
            if hi > from + 0.2 and lo < to - 0.2 then
                local root = rootOf(a.tool)
                local x, y, z = localToWorld(root, gb.c[1], gb.c[2], gb.c[3])
                local rx, ry, rz = getWorldRotation(root)
                local hit = self:armsBox(x, y, z, rx, ry, rz, gb.e, { 0, 0.6, 1 })
                if hit ~= nil then
                    return hit
                end
            end
        end
    end
    return nil
end

local function levelName(sd, L)
    if L <= 0 then
        return "ouvert"
    end
    if L > #sd.levels then
        return "replié en entier"
    end
    return string.format("replié à partir de %.1f m (tronçon %d/%d)", sd.levels[L], L, #sd.levels)
end

-- niveau de repli pour une demi-largeur permise : articulation la plus au bout qui tient dedans
function GM.armsFieldForced(levels, half)
    for k, x in ipairs(levels) do
        if x <= half + 0.05 then
            return k
        end
    end
    return #levels + 1
end

-- side = "gauche" / "droite" ; half = demi-largeur permise (m du centre de l'outil), nil = bras ouvert en entier
function GM:armsFieldLimit(side, half)
    self.armsFieldLimits = self.armsFieldLimits or {}
    self.armsFieldLimits[side] = type(half) == "number" and math.max(0, half) or nil
end

-- avance (m) à prendre avant un point qui demande cette demi-largeur : bout qui se replie vers l'avant = sa longueur
-- (il balaie devant la rampe) + LEAD_MARGIN ; sinon 0 (l'avance du plan suffit)
function GM:armsFieldLead(side, half)
    local m = self.armsFieldPre
    local sd = type(m) == "table" and m.sides[side] or nil
    if sd == nil or sd.fwd == nil or type(half) ~= "number" then
        return 0
    end
    local L = GM.armsFieldForced(sd.levels, half)
    if L <= 0 or not sd.fwd[math.min(L, #sd.levels)] then
        return 0
    end
    local x = L > #sd.levels and 0 or sd.levels[L]
    return math.max(0, sd.full - x) + GM.ARMS_FIELD.LEAD_MARGIN
end

-- demi-largeur du moment de ce côté (m du centre de l'outil) ; nil tant que les bras ne sont pas relevés
function GM:armsFieldHalf(side)
    local sd = self.arms ~= nil and self.arms.sides ~= nil and self.arms.sides[side] or nil
    if sd == nil or sd.levels == nil then
        return nil
    end
    local L = sd.level or 0
    if L <= 0 then
        return sd.full
    end
    return sd.levels[math.min(L, #sd.levels)]
end

-- à chaque contrôle (et à chaque image pendant un mouvement) : true = arrêt (un bout de bras bouge, sauf repli du
-- plan pendant un recul : fait en roulant)
function GM:armsFieldSideUpdate(now)
    local arms = self.arms
    local p = arms.partial
    if p == nil then
        return false -- relevé pas encore repris (image suivante)
    end
    if p == false then
        self.armsSideUpdate = nil -- la main au repli du côté entier
        return false
    end
    local dtS = arms.sideAt ~= nil and (now - arms.sideAt) or 0
    arms.sideAt = now
    local scan = arms.fieldScanAt == nil or now - arms.fieldScanAt >= GM.ARMS.CHECK_MS
    if scan then
        arms.fieldScanAt = now
    end
    local moving, anyFolded, anyFull, stop = false, false, false, false
    for name, sd in pairs(arms.sides) do
        -- largeur demandée par le plan : niveau de repli au moins
        local lim = self.armsFieldLimits ~= nil and self.armsFieldLimits[name] or nil
        local forced = lim ~= nil and GM.armsFieldForced(sd.levels, lim) or 0
        if forced ~= (sd.forced or 0) then
            plog("%s : bras %s : largeur demandée par le plan %s : %s", nameOf(self.vehicle), name,
                lim ~= nil and string.format("%.1f m", lim) or "entière", levelName(sd, forced))
            sd.forced = forced
        end
        if sd.level < forced then
            sd.level, sd.freeSince = forced, nil
            -- repli connu du plan pendant un recul : fait en roulant, sans arrêt
            sd.roll = self.armsFieldRoll == true or nil
            if sd.roll then
                plog("%s : bras %s : repli demandé par le plan pendant le recul : fait en roulant, sans arrêt", nameOf(self.vehicle), name)
            end
        end
        -- contact : un tronçon de plus se replie (pas pendant un repli en cours)
        if scan and sd.moveDir ~= 1 then
            local hit, xc, part = sideContact(self, arms, p, name)
            if hit ~= nil and sd.level <= #sd.levels then
                local L = GM.armsFieldPick(sd.levels, xc, sd.level, GM.ARMS_FIELD.JOINT_TOL)
                arms.folds = arms.folds or {}
                while #arms.folds > 0 and now - arms.folds[1] > GM.ARMS.FOLDS_WINDOW do
                    table.remove(arms.folds, 1)
                end
                arms.folds[#arms.folds + 1] = now
                arms.stay = #arms.folds > GM.ARMS.MAX_FOLDS or nil
                plog("%s : contact du bras %s (pièce %s, à %.1f m du centre) avec %s : arrêt, bras %s %s%s", nameOf(self.vehicle), name,
                    tostring(part), xc, tostring(hit), name, levelName(sd, L),
                    arms.stay and string.format(" ; %d replis en %.0f s : laissé replié jusqu'à la passe suivante", #arms.folds, GM.ARMS.FOLDS_WINDOW / 1000) or "")
                sd.level, sd.freeSince, sd.freeTarget = L, nil, nil
                sd.roll = nil -- contact : toujours à l'arrêt
                sd.byContact = true -- réouverture après FREE_MS libre
            elseif hit == nil and sd.level > forced and not sd.moving and not arms.stay and arms.ghosts ~= nil then
                -- tout ce qui est replié au-delà de la largeur demandée est libre : rouvert d'un coup ; sinon le
                -- tronçon suivant seul s'il est libre
                local L, n = sd.level, #sd.levels
                local from = L > n and 0 or sd.levels[L]
                local toAll = forced > 0 and sd.levels[math.min(forced, n)] or math.huge
                local toOne = (L > n and sd.levels[n]) or (L > 1 and sd.levels[L - 1]) or math.huge
                local target
                if L - 1 > forced and ghostContact(self, arms, p, name, from, toAll) == nil then
                    target = forced
                elseif ghostContact(self, arms, p, name, from, toOne) == nil then
                    target = L - 1
                end
                if target == nil then
                    sd.freeSince, sd.freeTarget = nil, nil
                else
                    if sd.freeTarget ~= target then
                        sd.freeSince, sd.freeTarget = now, target
                    end
                    -- repli venu du plan seul : rouvert dès que le plan le permet et que les capteurs sont libres
                    if now - sd.freeSince >= (sd.byContact and GM.ARMS.FREE_MS or 0) then
                        sd.level, sd.freeSince, sd.freeTarget = target, nil, nil
                        if target <= forced then
                            sd.byContact = nil
                        end
                        sd.roll = self.armsFieldRoll == true or nil
                        plog("%s : plus de contact pour le bras %s : %s, bras %s %s", nameOf(self.vehicle), name,
                            sd.roll and "rouvert en roulant (recul)" or "arrêt", name, levelName(sd, sd.level))
                    end
                end
            end
        end
        -- pose : chaque valeur va vers sa cible
        local sideMoving, dir = false, 0
        for _, it in ipairs(sd.vals) do
            local target = foldedAt(sd, it, sd.level) and 1 or 0
            if it.ft ~= target then
                local step = math.min(1, dtS / (it.dur or GM.ARMS.SIDE_MS)) -- vitesse d'origine de la pièce
                dir = target > it.ft and 1 or -1
                it.ft = dir > 0 and math.min(1, it.ft + step) or math.max(0, it.ft - step)
                if not pcall(poseVal, it, it.ft) then
                    it.ft = target
                end
                sideMoving = sideMoving or it.ft ~= target
            end
        end
        if sd.moving and not sideMoving then
            plog("%s : bras %s %s, %s", nameOf(self.vehicle), name, levelName(sd, sd.level),
                sd.roll and "sans arrêt (recul)" or "il repart")
            sd.roll = nil
        end
        sd.moving, sd.moveDir = sideMoving, sideMoving and dir or 0
        sd.state = sd.level > 0 and "replie" or nil
        moving = moving or sideMoving
        stop = stop or (sideMoving and not sd.roll)
        anyFolded = anyFolded or sd.level > 0
        anyFull = anyFull or sd.level > #sd.levels
    end
    if p.narrow then
        pcall(applyNarrow, arms, p)
    end
    -- pulvé : coupé pendant un mouvement et tant qu'un côté est replié en entier (ou si la largeur ne se réduit pas)
    if moving or anyFull or (anyFolded and not p.narrow) then
        spray(arms, false)
    elseif arms.sprayWasOn then
        spray(arms, true, self.armsFieldDown)
    end
    arms.state = anyFolded and "replies" or "ouverts"
    arms.hold = stop
    return stop
end

-- outil au travail ou levé d'après la tâche (pour ne jamais remettre le pulvé en marche pendant un recul ou une liaison)
for name, down in pairs({ lowerTool = true, raiseTool = false }) do
    local base = GM[name]
    if base ~= nil then
        GM[name] = function(self, ...)
            self.armsFieldDown = down
            return base(self, ...)
        end
    end
end
-- [FP-FIN Bras-repli-partiel]

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT Bras-releve-troncons] (7/12 soir, Patriot 4450 36 m champ 27 : « repli d'un seul côté : non, pièces non
-- lues », une seule barre de 16 m par bras, mal placée et dessinée par à-coups ; arrêt « pas la place de déplier les
-- bras » pendant 101 s)
-- - Relevé de la rampe fait dès le départ, repliée ou dépliée (armsFieldMeasure) : articulations, une barre de
--   contact par tronçon d'articulation à articulation (elle suit le bras), zones de travail.
-- - Barres dessinées à chaque image (case « Capteurs FarmPilot »), aussi pendant le dépli.
-- - Pas la place de tout déplier au début du travail : seuls les tronçons qui tiennent s'ouvrent (les autres sont
--   tenus repliés pendant le dépli du jeu, largeur traitée réduite), puis chacun se rouvre quand il est libre.
-- ------------------------------------------------------------------------------------------------------------
local function boomOf(self)
    local list = self.armsFieldTools
    if list == nil then
        local okT, l = pcall(boomTools, self)
        list = okT and l or nil
    end
    for _, o in ipairs(type(list) == "table" and list or {}) do
        if isBoom(o) then
            return o
        end
    end
    return nil
end

-- relevé d'une rampe et détail des zones de travail au journal privé
local function partialSetUp(o, half)
    local m, info = GM.armsFieldMeasure(o, half)
    for _, a in ipairs(m ~= nil and m.areas or {}) do
        dlog("%s : bras champ : zone de travail %d noeud %s à %.2f m du centre", nameOf(o), a.area, a.key, a.x)
    end
    return m, info
end

-- relevé (une fois ; nouvel essai tant que la rampe bouge)
function GM:armsFieldPrepare()
    if self.armsFieldPre ~= nil then
        return self.armsFieldPre
    end
    local now = g_time or 0
    if self.armsFieldPreAt ~= nil and now - self.armsFieldPreAt < GM.ARMS_FIELD.RETRY_MS then
        return nil
    end
    self.armsFieldPreAt = now
    local o = boomOf(self)
    if o == nil then
        self.armsFieldPre = false
        return false
    end
    if moving(o) then
        return nil
    end
    local ok, m, info = pcall(partialSetUp, o, self.geo ~= nil and tonumber(self.geo.width) ~= nil and self.geo.width / 2 or nil)
    if not ok or m == nil then
        self.armsFieldPre = false
        plog("%s : relevé de la rampe impossible : %s : repli du côté entier, barres d'un seul tenant", nameOf(self.vehicle), tostring(ok and info or m))
        return false
    end
    self.armsFieldPre = m
    plog("%s : relevé de la rampe : %s ; demi-largeur %.1f m ; largeur traitée réduite avec un bout replié : %s", nameOf(self.vehicle), tostring(info),
        m.full or 0, m.narrow and string.format("oui (%d noeud(s))", #m.areas) or "non, pulvé coupé pendant un repli")
    for name, sd in pairs(m.sides) do
        local t, b = {}, {}
        for k, x in ipairs(sd.levels) do
            t[#t + 1] = string.format("%.1f m (%s)", x, tostring(getName(sd.reps[k].node)))
        end
        for _, a in ipairs(m.list) do
            if a.side == name then
                b[#b + 1] = string.format("%d : %.1f à %.1f m sur %s (%.2fx%.2fx%.2f)", a.seg, a.x0, a.x1, a.part, 2 * a.box.e[1], 2 * a.box.e[2], 2 * a.box.e[3])
            end
        end
        local w = {}
        for k = 1, #sd.levels do
            w[#w + 1] = string.format("%s (%+.1f m)", sd.fwd ~= nil and sd.fwd[k] and "vers l'avant" or "pas vers l'avant", sd.sweep ~= nil and sd.sweep[k] or 0)
        end
        plog("%s : bras %s : %d articulation(s) à %s du centre ; barres par tronçon %s ; repli %s", nameOf(self.vehicle), name, #sd.levels,
            table.concat(t, " / "), table.concat(b, " ; "), table.concat(w, " / "))
    end
    return m
end

-- tronçons tenus repliés : pose remise à chaque image (le dépli du jeu les rouvrirait)
function GM:armsFieldHold()
    local m = self.armsFieldPre
    if type(m) ~= "table" then
        return
    end
    for _, sd in pairs(m.sides) do
        if (sd.level or 0) > 0 then
            for _, it in ipairs(sd.vals) do
                if it.ft == 1 and foldedAt(sd, it, sd.level) then
                    poseVal(it, 1)
                end
            end
        end
    end
end

-- barres dessinées à chaque image (blanc : libre ; orange : tronçon replié)
function GM:armsFieldDraw()
    if GM.sensorDebug == nil or not GM.sensorDebug() or DebugUtil == nil or DebugUtil.drawOverlapBox == nil then
        return
    end
    local m = self.armsFieldPre
    local list = (self.arms ~= nil and self.arms.list) or (type(m) == "table" and m.list) or nil
    for _, a in ipairs(list or {}) do
        local b = a.box
        local x, y, z = localToWorld(a.node, b.c[1], b.c[2], b.c[3])
        local rx, ry, rz = getWorldRotation(a.node)
        local sd = type(m) == "table" and a.side ~= nil and m.sides[a.side] or nil
        local folded = sd ~= nil and a.seg ~= nil and (sd.level or 0) > 0 and a.seg <= sd.level
        DebugUtil.drawOverlapBox(x, y, z, rx, ry, rz, b.e[1], b.e[2], b.e[3], 1, folded and 0.5 or 1, folded and 0 or 1)
    end
end

-- début du travail sans la place de tout déplier : freeL / freeR = place libre de chaque côté (m du centre de
-- l'outil). true si au moins un tronçon d'un côté tient : les autres sont tenus repliés, le dépli peut être lancé.
function GM:armsFieldPartialStart(freeL, freeR)
    local m = self:armsFieldPrepare()
    if type(m) ~= "table" then
        return false
    end
    if safe(m.tool.getIsUnfolded, m.tool) ~= false or moving(m.tool) then
        return false
    end
    local plan, any = {}, false
    for name, free in pairs({ gauche = freeL, droite = freeR }) do
        local sd = m.sides[name]
        -- place libre jusqu'au bout du bras (rien trouvé de ce côté) : bras ouvert en entier
        local lim = (tonumber(free) or 0) - GM.ARMS_FIELD.START_MARGIN
        local L = (tonumber(free) or 0) >= sd.full - 0.01 and 0 or GM.armsFieldForced(sd.levels, lim)
        plan[name] = L
        any = any or L < #sd.levels -- au moins un tronçon ouvert de ce côté
    end
    if not any then
        plog("%s : dépli partiel impossible : pas la place du premier tronçon (libre %.1f m à gauche, %.1f m à droite)", nameOf(self.vehicle),
            tonumber(freeL) or 0, tonumber(freeR) or 0)
        return false
    end
    for name, L in pairs(plan) do
        local sd = m.sides[name]
        sd.level, sd.freeSince = L, nil
        sd.byContact = L > 0 or nil -- place mesurée au départ : réouverture après FREE_MS libre
        for _, it in ipairs(sd.vals) do
            it.ft = foldedAt(sd, it, L) and 1 or 0
        end
        plog("%s : dépli partiel : bras %s %s (libre %.1f m)", nameOf(self.vehicle), name, levelName(sd, L),
            tonumber(name == "gauche" and freeL or freeR) or 0)
    end
    return true
end

if FieldWorkTask ~= nil then
    local T = FieldWorkTask
    local F = FieldWorkTaskFollow

    -- place libre de chaque côté de l'outil (m du centre), mêmes contrôles que T:boomClear, du centre vers le bout
    function T:armsFieldFree(w)
        local io = self.io
        local x, z, hx, hz = io:tractorPose()
        local lx, lz = F.left(hx, hz)
        local behind = self.geo ~= nil and self.geo.behind or 0
        local half = w / 2 + (T.BOOM_MARGIN or 0)
        local fieldHalf = math.max(w / 2 - (T.BOOM_FIELD_TOL or 0.5), 0)
        local free = { half, half }
        for i, sgn in ipairs({ 1, -1 }) do
            for _, along in ipairs({ -behind, -behind + (T.BOOM_AHEAD or 4) }) do
                local cx, cz = x + hx * along, z + hz * along
                local d = 0
                while d <= free[i] do
                    local px, pz = cx + lx * sgn * d, cz + lz * sgn * d
                    local blocked = d <= fieldHalf + 0.01 and io:onField(px, pz) ~= true
                    if not blocked and FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil then
                        local ok, what = pcall(FPPlanBorder.obstacleAt, px, pz, T.BOOM_OBST_HALF or 0.5)
                        blocked = ok and what ~= nil
                    end
                    if blocked then
                        free[i] = d
                        break
                    end
                    d = d + 1
                end
            end
        end
        return free[1], free[2]
    end

    if T.checkBoomUnfold ~= nil then
        local baseCheck = T.checkBoomUnfold
        function T:checkBoomUnfold(dt)
            local u, io = self.unfoldLater, self.io
            if u ~= nil and self.state == "rang" and io ~= nil and io.armsFieldPartialStart ~= nil and GM.ARMS_FIELD.ON and GM.ARMS_FIELD.PARTIAL
                and (self.opts == nil or self.opts.vineRows == nil) and not u.partialTried and not self:boomClear(u.w) then
                u.partialTried = true -- un seul essai par arrêt ; sinon l'attente habituelle
                local okF, l, r = pcall(self.armsFieldFree, self, u.w)
                local okS, done = false, false
                if okF then
                    okS, done = pcall(io.armsFieldPartialStart, io, l, r)
                end
                if okF and okS and done then
                    self.unfoldLater = nil
                    FieldWorkTask.log("%s : bras de %.0f m : pas la place de tout déplier (libre %.1f m à gauche, %.1f m à droite) : dépli des seuls tronçons qui tiennent",
                        self:name(), u.w, l, r)
                    self:resetDriving()
                    io:prepareTool()
                    if self:startUnfold() then
                        return true
                    end
                    self:startJoin(self:joinIndexFrom(self.idx), nil, "dépli partiel des bras")
                    return true
                end
                FieldWorkTask.log("%s : dépli partiel des bras pas fait (%s) : attente sur place", self:name(),
                    not okF and tostring(l) or (not okS and tostring(done) or "aucun tronçon ne tient"))
            end
            return baseCheck(self, dt)
        end
    end

    if T.updateUnfold ~= nil then
        local baseUnfold = T.updateUnfold
        function T:updateUnfold(dt, ...)
            local io = self.io
            if io ~= nil and io.armsFieldHold ~= nil and (self.opts == nil or self.opts.vineRows == nil) then
                pcall(io.armsFieldHold, io)
                pcall(io.armsFieldDraw, io)
            end
            return baseUnfold(self, dt, ...)
        end
    end
end
-- [FP-FIN Bras-releve-troncons]

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT Bras-largeur-plan] le plan peut poser sur un point de travail armL / armR = demi-largeur permise (m du
-- centre de l'outil, gauche / droite dans le sens de marche) ; absent = bras ouvert en entier. Lu quand la tâche
-- change de point, hors vigne seulement.
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil and FieldWorkTask.update ~= nil then
    local baseTaskUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt, ...)
        local io = self.io
        if io ~= nil and io.armsFieldLimit ~= nil and self.idx ~= self.armsFieldIdx and type(self.wps) == "table"
            and (self.opts == nil or self.opts.vineRows == nil) then
            self.armsFieldIdx = self.idx
            local w = self.wps[self.idx]
            local l, r = type(w) == "table" and w.armL or nil, type(w) == "table" and w.armR or nil
            -- point en recul : les replis du plan se font en roulant, pris plus tôt (le temps de replier)
            local rev = type(w) == "table" and w.reverse == true
            io.armsFieldRoll = rev or nil
            -- bras qui se replie vers l'avant : la largeur d'un point plus loin est prise en avance
            if io.armsFieldLead ~= nil and type(w) == "table" and type(w.x) == "number" and type(w.z) == "number" then
                local dist, px, pz = 0, w.x, w.z
                -- le point visé est devant la machine : l'avance se compte depuis la machine, pas depuis ce point
                local okV, vx, _, vz = pcall(getWorldTranslation, io.vehicle ~= nil and io.vehicle.rootNode or nil)
                if okV and type(vx) == "number" and type(vz) == "number" then
                    dist = math.min(GM.ARMS_FIELD.LEAD_MAX, math.sqrt((w.x - vx) ^ 2 + (w.z - vz) ^ 2))
                end
                local ahead = dist
                for j = self.idx + 1, #self.wps do
                    local q = self.wps[j]
                    if type(q) ~= "table" or type(q.x) ~= "number" or type(q.z) ~= "number" then
                        break
                    end
                    dist = dist + math.sqrt((q.x - px) ^ 2 + (q.z - pz) ^ 2)
                    px, pz = q.x, q.z
                    if dist - ahead > GM.ARMS_FIELD.LEAD_MAX then
                        break
                    end
                    if q.armL ~= nil and (l == nil or q.armL < l) and dist <= math.max(rev and q.reverse and GM.ARMS_FIELD.LEAD_REV or 0, io:armsFieldLead("gauche", q.armL)) then
                        l = q.armL
                    end
                    if q.armR ~= nil and (r == nil or q.armR < r) and dist <= math.max(rev and q.reverse and GM.ARMS_FIELD.LEAD_REV or 0, io:armsFieldLead("droite", q.armR)) then
                        r = q.armR
                    end
                end
            end
            if l ~= nil or r ~= nil or self.armsFieldSet then
                self.armsFieldSet = (l ~= nil or r ~= nil) or nil
                io:armsFieldLimit("gauche", l)
                io:armsFieldLimit("droite", r)
            end
        end
        return baseTaskUpdate(self, dt, ...)
    end
end
-- [FP-FIN Bras-largeur-plan]

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT Bras-vitesse-replie] tant qu'un bout de bras est replié (plan ou contact), la vitesse demandée est
-- réduite (FOLDED_SPEED). Hors vigne seulement. Au journal à chaque changement.
-- ------------------------------------------------------------------------------------------------------------
function GM:armsFieldSlow()
    local arms = self.arms
    local p = arms ~= nil and arms.partial or nil
    if type(p) ~= "table" or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        return false
    end
    for _, sd in pairs(p.sides) do
        if (sd.level or 0) > 0 then
            return true
        end
    end
    return false
end

if GM.drive ~= nil then
    local baseDriveSlow = GM.drive
    function GM:drive(dt, frac, kmh, ...)
        local ok, slow = pcall(self.armsFieldSlow, self)
        slow = ok and slow == true and type(kmh) == "number"
        if slow ~= (self.armsFieldSlowOn == true) then
            self.armsFieldSlowOn = slow or nil
            if slow then
                plog("%s : bras en partie repliés : vitesse réduite (%.1f km/h au lieu de %.1f)", nameOf(self.vehicle),
                    kmh * GM.ARMS_FIELD.FOLDED_SPEED, kmh)
            else
                plog("%s : bras rouverts : vitesse normale", nameOf(self.vehicle))
            end
        end
        if slow then
            kmh = kmh * GM.ARMS_FIELD.FOLDED_SPEED
        end
        return baseDriveSlow(self, dt, frac, kmh, ...)
    end
end
-- [FP-FIN Bras-vitesse-replie]

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT Bras-remise-en-place] fin, arrêt ou pause de la tâche : bras rouverts et zones de travail remises à leur
-- place tout de suite (sinon le pulvé traiterait moins large jusqu'au rechargement). Toujours au journal.
-- ------------------------------------------------------------------------------------------------------------
function GM:armsFieldRestore(why)
    self.armsFieldLimits = nil
    local arms = self.arms
    local p = (arms ~= nil and type(arms.partial) == "table" and arms.partial) or (type(self.armsFieldPre) == "table" and self.armsFieldPre) or nil
    if p == nil then
        return 0, 0
    end
    -- outil déplié : tout remis ouvert ; outil replié (ou en mouvement) : la pose est celle du jeu, rien à poser
    local unfolded = safe(p.tool.getIsUnfolded, p.tool) ~= false and not moving(p.tool)
    local nVals, nAreas = 0, 0
    for _, sd in pairs(p.sides) do
        for _, it in ipairs(sd.vals) do
            if (it.ft or 0) ~= 0 then
                it.ft = 0
                if unfolded then
                    pcall(poseVal, it, 0)
                end
                nVals = nVals + 1
            end
        end
        sd.level, sd.forced, sd.moving, sd.moveDir, sd.state, sd.freeSince = 0, nil, false, 0, nil, nil
    end
    for _, a in ipairs(p.areas) do
        if a.moved then
            pcall(setTranslation, a.node, a.tr[1], a.tr[2], a.tr[3])
            a.moved = nil
            nAreas = nAreas + 1
        end
    end
    if arms ~= nil then
        arms.sprayWasOn, arms.state, arms.hold, arms.stay, arms.folds = nil, "ouverts", false, nil, nil
    end
    if nVals > 0 or nAreas > 0 then
        plog("%s : %s : bras remis %s (%d valeur(s)) et largeur traitée remise entière (%d noeud(s))", nameOf(self.vehicle),
            tostring(why), unfolded and "ouverts" or "au jeu (outil replié)", nVals, nAreas)
    end
    return nVals, nAreas
end

for _, name in ipairs({ "abort", "finishTool" }) do
    local base = GM[name]
    if base ~= nil then
        GM[name] = function(self, ...)
            pcall(self.armsFieldRestore, self, name == "abort" and "arrêt de la tâche" or "fin du travail")
            return base(self, ...)
        end
    end
end

if FieldWorkTask ~= nil and FieldWorkTask.pause ~= nil then
    local basePause = FieldWorkTask.pause
    function FieldWorkTask:pause(...)
        if self.io ~= nil and self.io.armsFieldRestore ~= nil then
            pcall(self.io.armsFieldRestore, self.io, "pause")
            self.armsFieldIdx = nil -- largeur du plan relue à la reprise
        end
        return basePause(self, ...)
    end
end
-- [FP-FIN Bras-remise-en-place]
