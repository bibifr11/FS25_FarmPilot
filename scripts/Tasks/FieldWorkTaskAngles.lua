-- ============================================================================================================
-- FarmPilot : FieldWorkTaskAngles.lua
-- Angles droits de fourrière calculés par la machine, toutes les machines hors vigne et hors arracheuse
-- (l'arracheuse a son nettoyage d'angle et son angle rentrant : FieldWorkTaskObstacle.lua).
-- 23/12/2026
--
-- Règles :
-- - le plan s'arrête au sommet de l'angle (planStop) et pose le repère liveTurn ; tout le reste est fait ici ;
-- - l'angle est calculé quand la machine entre sur le côté qui y mène : formes de coin déjà conduites jusqu'ici (coin
--   en éventail et coin droit de la moissonneuse, coin en trois temps de l'ensileuse, coin carré, boucle, coin
--   arrondi : FPPlanOrder.corner et le catalogue), avec la vraie culture, les vrais obstacles et les réglages du
--   véhicule ; le carré extérieur du coin (demi-largeur d'outil) est travaillé ;
-- - la main est prise un peu avant le sommet, outil au travail, sans arrêt ni levée au sommet ;
-- - la fin de l'angle rejoint le côté suivant outil baissé ; les points du plan ne changent pas (mêmes numéros) ;
-- - réglages « limité au champ » et « éviter la culture » : Off = pas contrôlé ; Moyen = contrôlé, et pas contrôlé pour
--   cet angle si rien ne tient ; Strict = toujours contrôlé ; obstacles connus toujours contrôlés ;
-- - rien ne tient : passe jusqu'au sommet et manœuvre du catalogue depuis la vraie pose, comme avant ;
-- - journal [FP-Plan], privé.
--
-- - demi-tours du catalogue (T:turnBest) : mêmes réglages, objets du radar comptés ;
-- - coins du plan sans repère (T:bareTurn) : traités pareil.
--
-- Branché par : FieldWorkTaskObstacle.lua (innerCornerStart, innerCornerSwing, onLiveTurn, catalogDetour,
-- queueDetourPoints), FieldWorkTask.lua (driveLeg, endLeg : leg.toolEv, leg.fieldOff, leg.angle ; handleLower : bareHold ;
-- update : turnCalc ; checkManeuver enveloppé ici). Chargé par register.lua après FieldWorkTaskObstacle.
-- ============================================================================================================

local T = FieldWorkTask
local F = FieldWorkTaskFollow

T.ANGLE_LIVE = true
T.ANGLE_SIDE_MAX = 120    -- m du côté qui arrive (et du côté suivant) donnés au calcul, au plus
T.ANGLE_STRAIGHT = math.rad(4) -- côté compté droit à moins de ça
T.ANGLE_BEND = math.rad(25) -- côté suivant qui tourne un peu : place comptée jusque-là si rien ne tient sur la partie droite
T.ANGLE_TAKE = 2.0        -- m : main prise au moins ça avant le début de l'angle (ou avant le sommet)
T.ANGLE_JOIN = 2.0        -- m : côté suivant rejoint au moins ça après la fin de l'angle
T.ANGLE_LATE = 1.0        -- m : début de l'angle dépassé de plus que ça : forme refaite depuis le sommet
T.ANGLE_READY = 0.3       -- m : outil pas prêt à moins de ça du début du travail = arrêt

local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min

local function log(fmt, ...)
    if T.log ~= nil then
        T.log(fmt, ...)
    end
end

local function setting(v, name)
    if AutoDrive == nil or AutoDrive.getSetting == nil then
        return true
    end
    local ok, val = pcall(AutoDrive.getSetting, name, v)
    if not ok or val == nil then
        return true
    end
    return val
end

-- réglages du véhicule pour une manœuvre : renvoie champ, culture (false = Off, true = Moyen, "strict" = Strict)
function T:turnSettings()
    return setting(self.vehicle, "restrictToField"), setting(self.vehicle, "avoidFruit")
end

local function isRoot(self)
    return ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil and ADFieldWorkMode.isRootHarvester(self.vehicle, false) == true
end

-- angle à faire ici : repère de coin du plan, machine hors vigne et hors arracheuse
function T:liveAngleAt(b0)
    local b = self.wps[b0 - 1]
    return T.ANGLE_LIVE and b ~= nil and b.planStop == true and self.geo ~= nil and self.geo.profile ~= nil and self.plan ~= nil
        and self.plan.boundary ~= nil and FPPlanOrder ~= nil and FPPlanOrder.corner ~= nil
        and (self.opts == nil or self.opts.vineRows == nil) and not isRoot(self)
end

-- côté droit depuis le point k dans le sens step (-1 : côté qui arrive, vu en arrière ; 1 : côté suivant) :
-- dernier indice, longueur ; bend = courbure admise (ANGLE_STRAIGHT)
function T:angleSide(k, step, bend)
    local wps = self.wps
    local b = wps[k]
    local hx, hz, len, last = nil, nil, 0, k
    local i = k + step
    while i >= 1 and i <= #wps do
        local w = wps[i]
        if w.reverse or F.isManeuverPoint(w) or w.ring ~= b.ring and bend == nil then
            break
        end
        local p = wps[last]
        local dx, dz = w.x - p.x, w.z - p.z
        local d = sqrt(dx * dx + dz * dz)
        if d > 0.05 then
            if hx == nil then
                hx, hz = dx / d, dz / d
            elseif abs(F.angle(hx, hz, dx / d, dz / d)) > (bend or T.ANGLE_STRAIGHT) then
                break
            end
            len = len + d
            last = i
            if len >= T.ANGLE_SIDE_MAX then
                break
            end
        end
        i = i + step
    end
    return last, len
end

-- géométrie de l'angle au repère b0..b1 : côtés, caps, tour, rentrant ; nil si les côtés manquent
function T:angleGeom(b0, b1)
    local wps = self.wps
    local b = wps[b0 - 1]
    local kv = b1 + 1 -- sommet repris après le repère, outil baissé
    if wps[kv] == nil then
        return nil
    end
    local ka, back = self:angleSide(b0 - 1, -1)
    local kn, ahead = self:angleSide(kv, 1)
    if back < 0.5 or ahead < 0.5 then
        return nil
    end
    local a, n = wps[ka], wps[kn]
    local g = { b = b, a = a, n = n, ka = ka, kn = kn, kv = kv, back = back, ahead = ahead }
    local _, far = self:angleSide(kv, 1, T.ANGLE_BEND)
    g.far = far
    g.h0 = math.atan2(b.z - a.z, b.x - a.x)
    g.h1 = math.atan2(n.z - b.z, n.x - b.x)
    g.ux, g.uz = math.cos(g.h0), math.sin(g.h0)
    g.vx, g.vz = math.cos(g.h1), math.sin(g.h1)
    -- sens du tour (aire signée de ses points) : l'angle est rentrant s'il tourne à l'envers
    local area, prev, first, rings = 0, nil, nil, 0
    for _, w in ipairs(wps) do
        if tonumber(w.ring) ~= nil and w.island == nil then
            rings = max(rings, tonumber(w.ring))
        end
        if w.ring == b.ring and w.island == b.island and w.kind == "headland" and not w.reverse then
            if prev ~= nil then
                area = area + prev.x * w.z - w.x * prev.z
            else
                first = w
            end
            prev = w
        end
    end
    if first ~= nil and prev ~= nil then
        area = area + prev.x * first.z - first.x * prev.z
    end
    g.concave = (math.sin(g.h1 - g.h0) * area < 0) or nil
    g.rings = rings
    return g
end

T.RADAR_MARGIN = 0.5 -- m autour d'un objet du radar

-- zones du radar (objets autour de la machine) en carrés, comme les îlots ; kinds = types gardés
function T:turnIslands(kinds)
    local list = self:islandsWithObstacles()
    local Y = {}
    if self.radarTurnZones ~= nil and self.io ~= nil and self.io.radarAround ~= nil then
        self:radarTurnZones(Y, true, false)
    end
    local n = { fixe = 0, engin = 0 } -- engin : tout ce qui peut bouger (véhicule, joueur, animal)
    for _, z in ipairs(Y.rz or {}) do
        local k = z.kind == "fixe" and "fixe" or "engin"
        n[k] = n[k] + 1
        if kinds == nil or kinds[z.kind] then
            -- carré assez grand pour les points de contrôle de la machine (1,5 m entre deux points à l'avant)
            local r = max(z.radius + T.RADAR_MARGIN, FPManeuverCheck ~= nil and FPManeuverCheck.OBST_HALF or 1.1)
            list[#list + 1] = { { x = z.x - r, z = z.z - r }, { x = z.x + r, z = z.z - r }, { x = z.x + r, z = z.z + r }, { x = z.x - r, z = z.z + r } }
        end
    end
    return list, n
end

-- calcul de l'angle : points du coin, du côté qui arrive au côté suivant ; o = { fieldOff, cropOff, noArc }
-- renvoie points, début (m avant (-) ou après (+) le sommet, sur le côté qui arrive), forme, valide, raison
T.SOFT_WARNING = "attelage hors zone même raccourci" -- FPPlanOrder.corner
function T:angleBuild(g, o)
    local O, p, plan = FPPlanOrder, self.geo.profile, self.plan
    local width = tonumber(p.width) or tonumber(self.geo.width) or 3
    local harvest = p.kind == "recolte"
    local b = g.b
    local bld = O.newBuilder()
    bld.width, bld.radius, bld.pass = width, tonumber(p.turnRadius) or 6, 1
    local rings = {}
    for k = 1, g.rings do
        rings[k] = k
    end
    bld.vehicle = { id = self.vehicleId, width = width, frontMarker = p.frontMarker, backMarker = p.backMarker, hitch = p.hitch, offsetX = p.offsetX or 0,
        canReverse = p.canReverse ~= false, rings = rings }
    bld.stats = { count = 0, reverse = 0, invalid = 0, warned = 0, shortened = 0 }
    bld.warnings = {}
    local style = o.style or plan.cornerStyle
    if o.noArc then
        style = "droit"
    end
    local strict = o.strict == true
    bld.job = { boundary = plan.boundary, islandPolys = o.islands, cornerStyle = style or "auto", harvest = harvest or nil,
        chopper = self.chopper ~= nil or nil, strict = strict, outside = o.fieldOff and function() return true end or self.opts.outside,
        obstacleAt = FPPlanBorder ~= nil and FPPlanBorder.obstacleAt or nil, obstacleCache = self.obstacleCache, radius = bld.radius,
        noFan = self.geo.trailed or nil, noCornerFan = (harvest and width < 5) or nil }
    -- [FP outil-place-capteur] Strict : place de l'outil hors du champ lue sur le terrain (arracheuse : ses schémas)
    if self:turnSettings() == "strict" and FPPlanBorder ~= nil and FPPlanBorder.toolRoomCached ~= nil and not isRoot(self) then
        g.toolRoom = g.toolRoom or FPPlanBorder.toolRoomCached()
        bld.job.toolRoom = g.toolRoom
    end
    if self.chopper ~= nil then -- formes de l'ensileuse gardées d'un essai à l'autre de cet angle
        local k = (o.fieldOff and "h" or "") .. (o.cropOff and "c" or "")
        g.chop = g.chop or {}
        g.chop[k] = g.chop[k] or {}
        bld.job.chopperCache = g.chop[k]
    end
    -- culture : la vraie, sauf la bande du côté qui arrive (travaillée avant la manœuvre)
    local free = not o.cropOff and self.liveFree ~= nil and self:liveFree() or nil
    if free ~= nil then
        local half = width / 2 + 0.3
        bld.free = { stamp = function() end, fn = function(x, z)
            local dx, dz = x - b.x, z - b.z
            local s = dx * g.ux + dz * g.uz
            if s > -g.back - 5 and s < 2 * width and abs(-dx * g.uz + dz * g.ux) <= half then
                return true
            end
            return free(x, z)
        end }
    end
    -- bord extérieur du tour (l'outil va au ras de ce bord)
    local ring = tonumber(b.ring)
    if ring ~= nil and ring > 1 and b.island == nil and FPPlanGeometry ~= nil then
        local off = (ring - 1) * (width - (tonumber(plan.overlap) or 0.1))
        local okB, loops = pcall(FPPlanGeometry.offsetInside, plan.boundary, off)
        if okB and type(loops) == "table" then
            for _, loop in ipairs(loops) do
                if FPPlanGeometry.inside(loop, b.x, b.z) then
                    bld.ringBounds = loop
                    break
                end
            end
        end
    end
    local ahead = o.far and g.far or g.ahead
    bld.cornerRoom = { back = g.back, ahead = ahead }
    bld.cornerConcave = g.concave
    bld.outerCorner = not harvest and g.concave or nil
    bld:point(g.a.x, g.a.z, "headland", { ring = b.ring, island = b.island, lower = true })
    local plain = O.PLAN_CORNERS
    O.PLAN_CORNERS = true
    local ok, err = pcall(O.corner, bld, { x = b.x, z = b.z, corner = true }, g.h0, g.h1, { x = g.n.x, z = g.n.z },
        { ring = b.ring, island = b.island, fanAhead = ahead })
    O.PLAN_CORNERS = plain
    if not ok then
        return nil, nil, nil, false, (FPPlan ~= nil and err == FPPlan.PAUSE) and err or tostring(err)
    end
    local wps = bld.wps
    -- début de l'angle : fin de la partie droite outil baissé
    local start, kind = nil, nil
    for i = 2, #wps do
        local w = wps[i]
        if w.maneuver ~= nil then
            kind = kind or w.maneuver
        end
        if start == nil and (w.raise or w.maneuver ~= nil or w.reverse) then
            local q = w.raise and w or wps[i - 1]
            start = (q.x - b.x) * g.ux + (q.z - b.z) * g.uz
        end
    end
    -- seul reproche : attelage déjà au-delà du bord au bout de la passe (la passe y va de toute façon) ; la manœuvre tient
    local soft = bld.stats.invalid > 0 and #bld.warnings >= bld.stats.invalid
    for _, t in ipairs(bld.warnings) do
        soft = soft and string.find(tostring(t), T.SOFT_WARNING, 1, true) ~= nil
    end
    return wps, start or 0, kind or "?", bld.stats.invalid == 0, bld.warnings[1], soft
end

-- calcul étalé sur plusieurs images (FPPlan.memoCall : chaque essai de tracé est gardé d'une image à l'autre) ; keep
-- garde l'état ; renvoie les résultats de fn, ou FPPlan.PAUSE en premier quand le temps de l'image est passé
T.CALC_FIRST_MS = 40 -- ms : première image (la plupart des calculs y tiennent : la machine ne s'arrête pas)
T.CALC_NEXT_MS = 10  -- ms : images suivantes, machine arrêtée
T.CALC_HELD_MS = 15  -- ms : demi-tour, machine arrêtée et pose de départ gardée
T.CALC_AHEAD_MS = 6  -- ms : angle préparé en roulant
T.CALC_FRESH_MS = 12 -- ms : angle refait en approchant (objet vu au dernier moment)

local function sliced(keep, ms, fn, ...)
    if FPPlan == nil or FPPlan.PAUSE == nil or T.vineClock == nil then
        return fn(...)
    end
    keep.rp = keep.rp or { level = { seq = 0, memo = {} }, fresh = 0 }
    local rp = keep.rp
    rp.level.seq, rp.fresh = 0, 0
    rp.clock, rp.t0, rp.budget = T.vineClock, T.vineClock(), ms
    local before = FPPlan.rp
    FPPlan.rp = rp
    local ok, a, b, c, d, e, f = pcall(fn, ...)
    FPPlan.rp = before
    if not ok then
        error(a, 0)
    end
    return a, b, c, d, e, f
end

-- angle du repère b0..b1, calculé une fois (noArc : refait depuis le sommet, sans forme qui commence avant) ; ahead :
-- préparation en roulant, un morceau du calcul par image (renvoie nil tant que ce n'est pas fini) ; nombre = ms par image
function T:liveAngle(b0, b1, noArc, ahead)
    self.angleMemo = self.angleMemo or {}
    local key = b0 * 2 + (noArc and 1 or 0)
    local m = self.angleMemo[key]
    if m == nil then
        m = {}
        self.angleMemo[key] = m
        local g = self:angleGeom(b0, b1)
        if g == nil then
            log("%s : angle (point %d) : côté trop court avant ou après, manœuvre depuis le sommet", self:name(), b0 - 1)
            return nil
        end
        local field, crop = self:turnSettings()
        local tries = { { fieldOff = field == false, cropOff = crop == false, txt = "" } }
        if field == true and crop ~= "strict" or crop == true and field ~= "strict" then
            tries[2] = { fieldOff = field ~= "strict", cropOff = crop ~= "strict", txt = ", réglage Moyen passé Off pour cet angle" }
        end
        -- style de coin du plan d'abord ; il ne tient pas : toutes les formes, avant de lâcher un réglage
        if not noArc and self.plan.cornerStyle ~= nil and self.plan.cornerStyle ~= "auto" then
            local list = {}
            for _, o in ipairs(tries) do
                list[#list + 1] = o
                list[#list + 1] = { fieldOff = o.fieldOff, cropOff = o.cropOff, style = "auto", txt = o.txt .. ", style de coin libre" }
            end
            tries = list
        end
        if g.far > g.ahead + 1 then
            local list = {}
            for _, o in ipairs(tries) do
                list[#list + 1] = o
                local c = {}
                for k, v in pairs(o) do
                    c[k] = v
                end
                c.far = true
                list[#list + 1] = c
            end
            tries = list
        end
        local islands, seen = self:turnIslands({ fixe = true })
        for _, o in ipairs(tries) do
            o.islands, o.strict, o.noArc = islands, field == "strict", noArc
        end
        m.calc = { g = g, tries = tries, i = 1, seen = seen.fixe }
    end
    local calc = m.calc
    if calc == nil then
        return m.pts ~= nil and m or nil
    end
    local g = calc.g
    local function take(pts, start, kind, o, txt)
        m.calc = nil
        m.pts, m.start, m.kind, m.g, m.fieldOff, m.seen = pts, start, kind, g, o.fieldOff, calc.seen
        m.fresh = self.freshAt == b0 or nil
        log("%s : angle (point %d, tour %s, %.0f°%s) calculé par la machine : %s, début à %.1f m du sommet, %d objet(s) fixe(s) au radar%s", self:name(),
            b0 - 1, tostring(g.b.ring), math.deg(abs(F.wrap(g.h1 - g.h0))), g.concave and ", rentrant" or "", tostring(kind), start, calc.seen, txt)
        return m
    end
    while calc.i <= #calc.tries do
        local o = calc.tries[calc.i]
        local pts, start, kind, valid, reason, soft
        if ahead then
            pts, start, kind, valid, reason, soft = sliced(calc, ahead ~= true and ahead or self.freshAt == b0 and T.CALC_FRESH_MS or T.CALC_AHEAD_MS, self.angleBuild, self, g, o)
            if reason ~= nil and reason == FPPlan.PAUSE then
                return nil
            end
        else
            pts, start, kind, valid, reason, soft = self:angleBuild(g, o)
        end
        if pts ~= nil and valid then
            return take(pts, start, kind, o, o.txt)
        elseif pts ~= nil and soft and calc.soft == nil then
            calc.soft = { pts, start, kind, o }
        end
        calc.why = reason or calc.why
        calc.i = calc.i + 1
        calc.rp = nil
        if ahead and calc.i <= #calc.tries then
            return nil
        end
    end
    if calc.soft ~= nil then
        local q = calc.soft
        return take(q[1], q[2], q[3], q[4], q[4].txt .. ", attelage au bord dès la passe")
    end
    m.calc = nil
    log("%s : angle (point %d, tour %s, %.0f°) : aucune forme ne tient (%s)", self:name(), b0 - 1, tostring(g.b.ring),
        math.deg(abs(F.wrap(g.h1 - g.h0))), tostring(calc.why))
    return nil
end

-- angle calculé de loin, machine presque au début : le radar voit maintenant des objets fixes de plus = forme refaite avec
-- eux (en roulant, un morceau par image)
T.FRESH_AHEAD = 10 -- m avant le début de l'angle
function T:angleFreshen(b0, m)
    if m.pts == nil or m.fresh then
        return false
    end
    local ox, oz = self.io:toolPose()
    local b, g = m.g.b, m.g
    if (ox - b.x) * g.ux + (oz - b.z) * g.uz < min(m.start, 0) - T.FRESH_AHEAD or (ox - b.x) ^ 2 + (oz - b.z) ^ 2 > (T.FRESH_AHEAD - min(m.start, 0) + 5) ^ 2 then
        return false
    end
    m.fresh = true
    local _, seen = self:turnIslands({ fixe = true })
    if seen.fixe <= (m.seen or 0) then
        return false
    end
    log("%s : angle (point %d) : %d objet(s) fixe(s) vu(s) en approchant, forme refaite", self:name(), b0 - 1, seen.fixe)
    self.angleMemo[b0 * 2], self.angleMemo[b0 * 2 + 1] = nil, nil
    self.freshAt = b0
    return true
end

-- en roulant : prochain angle du plan pas encore calculé, un morceau du calcul par image (FieldWorkTask:update)
T.AHEAD_POINTS = 150
function T:angleAhead()
    local from = self.joinIdx or self.idx
    if self.leg ~= nil and not self.leg.reverse and self.angleMemo ~= nil then
        for i = max(2, from), min(from + 12, #self.wps) do
            local m = self.wps[i].liveTurn and self.angleMemo[i * 2] or nil
            if m ~= nil then
                if self:angleFreshen(i, m) then
                    self.aheadFrom = nil
                end
                break
            end
        end
    end
    if self.aheadFrom ~= from then
        self.aheadFrom, self.aheadAt = from, nil
        for i = max(2, from), min(from + T.AHEAD_POINTS, #self.wps) do
            local m = self.angleMemo ~= nil and self.angleMemo[i * 2] or nil
            local q = self.angleMemo ~= nil and self.angleMemo[i * 2 + 1] or nil
            if self.wps[i].liveTurn and self.wps[i - 1].planStop and (m == nil or m.calc ~= nil or m.pts == nil and (q == nil or q.calc ~= nil)) then
                if self:liveAngleAt(i) then
                    self.aheadAt = i
                end
                break
            end
        end
    end
    local b0 = self.aheadAt
    if b0 == nil then
        return
    end
    local b1 = b0
    while b1 < #self.wps and F.isManeuverPoint(self.wps[b1 + 1]) do
        b1 = b1 + 1
    end
    local m = self.angleMemo ~= nil and self.angleMemo[b0 * 2] or nil
    if m ~= nil and m.calc == nil then
        -- rien ne tient : formes depuis le sommet préparées aussi en roulant
        local q = self.angleMemo[b0 * 2 + 1]
        if m.pts == nil and (q == nil or q.calc ~= nil) then
            self:liveAngle(b0, b1, true, true)
            return
        end
        self.aheadAt, self.aheadFrom = nil, nil
        return
    end
    self:liveAngle(b0, b1, nil, true)
end

-- point du plan où la machine prend la main sur le côté qui arrive (nil : pas d'angle calculé) ; branché sur innerCornerStart
function T:liveAngleStart(b0, b1)
    local m = self:liveAngle(b0, b1)
    if m == nil then
        return nil
    end
    local at = min(m.start, 0) - T.ANGLE_TAKE
    local b, g = m.g.b, m.g
    for k = b0 - 2, g.ka, -1 do
        local w = self.wps[k]
        if (w.x - b.x) * g.ux + (w.z - b.z) * g.uz <= at then
            return k
        end
    end
    return self:angleBeforeBend(g, at) or g.ka
end

-- bout droit avant l'angle plus court que la manœuvre : départ pris avant le pli, tant que la passe tourne peu
-- (sinon la machine arrivait trop tard pour la manœuvre et roulait jusqu'au sommet, tracteur hors du champ)
T.ANGLE_BEND_SIDE = 1.0 -- m : passe écartée de l'axe du côté au plus d'autant au départ
function T:angleBeforeBend(g, at)
    local wps, b = self.wps, g.b
    for k = g.ka - 1, 2, -1 do
        local w, q = wps[k], wps[k + 1]
        if w.reverse or F.isManeuverPoint(w) or w.ring ~= b.ring then
            return nil
        end
        local dx, dz = q.x - w.x, q.z - w.z
        local d = sqrt(dx * dx + dz * dz)
        local s = (w.x - b.x) * g.ux + (w.z - b.z) * g.uz
        if d > 0.05 and abs(F.angle(dx / d, dz / d, g.ux, g.uz)) > T.ANGLE_BEND then
            return nil
        end
        if s <= at then
            local e = abs(-(w.x - b.x) * g.uz + (w.z - b.z) * g.ux)
            return e <= T.ANGLE_BEND_SIDE + T.ANGLE_TAKE * math.sin(T.ANGLE_BEND) and k or nil
        end
    end
    return nil
end

-- en Strict, passe vers un angle dont la manœuvre ne part pas avant le sommet : la passe s'arrête là où le tracteur
-- (attelé devant l'outil) arriverait au bord, et la manœuvre part de la vraie pose ; renvoie true (lancée), ou false
-- et le tronçon raccourci, ou nil (rien à changer)
function T:angleStopShort(leg, b0, b1)
    if not self:liveAngleAt(b0) or self:turnSettings() ~= "strict" or self.io.onField == nil or (self.geo.behind or 0) <= 0 then
        return nil
    end
    local wps, ahead = self.wps, self.geo.behind + T.ANGLE_NOSE
    local last = nil
    for k = b0 - 1, max(leg.k0, 2), -1 do
        local w, v = wps[k], wps[k - 1]
        local dx, dz = w.x - v.x, w.z - v.z
        local d = sqrt(dx * dx + dz * dz)
        if d > 0.05 and self.io:onField(w.x + dx / d * ahead, w.z + dz / d * ahead) then
            last = k
            break
        end
    end
    if last == b0 - 1 then
        return nil
    end
    if last ~= nil and last > leg.k0 then
        local short = F.buildLeg(wps, self.an, leg.k0, self.geo, last)
        if short ~= nil and short.k1 <= last then
            log("%s : angle (point %d) : passe arrêtée au point %d, le tracteur sortirait du champ plus loin", self:name(), b0 - 1, last)
            return false, short
        end
    end
    local ox, oz = self.io:toolPose()
    log("%s : angle (point %d) : manœuvre lancée %.1f m avant le sommet, le tracteur sortirait du champ plus loin", self:name(), b0 - 1,
        sqrt((ox - wps[b0 - 1].x) ^ 2 + (oz - wps[b0 - 1].z) ^ 2))
    self.maneuverChecked[b0] = true
    self:onLiveTurn(b0, b1, wps[b0].maneuver)
    return true
end

-- outil large (pas la récolte) et grand virage arrondi commencé loin du sommet : l'extérieur de l'angle resterait à
-- faire ; si la machine peut reculer : 1re passe jusqu'au bord, recul, virage outil levé, recul droit sur le côté suivant
-- jusqu'au bord, puis le côté suivant en entier
T.ANGLE_WIDE = 9       -- m de large au moins
T.ANGLE_BACK_MORE = 3  -- m de recul en plus, pour repartir droit
function T:angleTwoPasses(m)
    local p = self.geo.profile
    local w = tonumber(self.geo.width) or 0
    return p.kind ~= "recolte" and p.canReverse ~= false and w >= T.ANGLE_WIDE and string.sub(tostring(m.kind), 1, 12) == "coin-arrondi"
        and -m.start >= w / 2 and m.g.back >= -m.start + T.ANGLE_BACK_MORE
end

T.ANGLE_OUT_MAX = 1.5  -- largeurs d'outil au-delà du sommet, au plus
T.ANGLE_OUT_STEP = 1   -- m
T.ANGLE_OUT_EDGE = 0.6 -- m de bout d'outil qui peut mordre le bord
T.ANGLE_NOSE = 4.0     -- m devant le point de conduite du tracteur
T.ANGLE_SETTLE = 6.0   -- m tout droit après le virage, avant de reculer
-- place au-delà du sommet x, z dans la direction dx, dz : m que l'outil peut faire en restant, lui et le tracteur (nose =
-- avant du tracteur devant l'outil, nil en recul), dans le champ ou sa bordure permise, sans obstacle connu
function T:angleReach(x, z, dx, dz, nose, islands)
    local w = tonumber(self.geo.width) or 0
    local C = FPManeuverCheck
    local half = max(w / 2 - T.ANGLE_OUT_EDGE, 0.5)
    local n = max(2, math.ceil(half / 1.5))
    local probe = FPPlanBorder ~= nil and FPPlanBorder.obstacleAt or nil
    local octx = { obstacleAt = probe, obstacleCache = self.obstacleCache }
    local idx = C ~= nil and probe ~= nil and C.index(self.plan.boundary) or nil
    local function free(px, pz)
        if not self.io:onField(px, pz) then
            return false
        end
        for _, isl in ipairs(islands or {}) do
            if FPPlanGeometry.inside(isl, px, pz) then
                return false
            end
        end
        return idx == nil or C.obstacle(octx, idx, px, pz) == nil
    end
    local best = 0
    for e = T.ANGLE_OUT_STEP, T.ANGLE_OUT_MAX * w, T.ANGLE_OUT_STEP do
        local cx, cz = x + dx * e, z + dz * e
        for i = -n, n do
            local o = half * i / n
            if not free(cx - dz * o, cz + dx * o) then
                return best
            end
        end
        if nose ~= nil then
            local tx, tz = cx + dx * nose, cz + dz * nose
            for i = -1, 1 do
                if not free(tx - dz * 1.3 * i, tz + dx * 1.3 * i) then
                    return best
                end
            end
        end
        best = e
    end
    return best
end

-- lance l'angle depuis la position de l'outil sur le côté qui arrive ; true si lancé
function T:liveAngleGo(b0, b1)
    local m = self:liveAngle(b0, b1)
    if m == nil then
        m = self:liveAngle(b0, b1, true)
        if m == nil then
            return false
        end
    end
    local ox, oz = self.io:toolPose()
    local g = m.g
    local b = g.b
    local s = (ox - b.x) * g.ux + (oz - b.z) * g.uz
    if s > m.start + T.ANGLE_LATE then
        local kind = m.kind
        m = self:liveAngle(b0, b1, true)
        if m == nil or s > m.start + T.ANGLE_LATE then
            log("%s : angle (point %d) : début de %s dépassé (outil à %.1f m du sommet), manœuvre depuis la vraie pose", self:name(), b0 - 1,
                tostring(kind), s)
            return false
        end
        g = m.g
    end
    local wps = self.wps
    -- petite course de l'angle : de l'outil au côté suivant
    local s0 = min(s, m.start - 0.05)
    local cw = {}
    local function pass(x, z)
        cw[#cw + 1] = { x = x, z = z, kind = "headland", lower = true, raise = false, reverse = false, ring = b.ring }
    end
    if s < -g.back - 0.5 then
        -- départ avant le pli : la passe elle-même jusqu'au bout droit
        pass(ox, oz)
        for k = g.ka - 1, 2, -1 do
            local w = wps[k]
            if (w.x - b.x) * g.ux + (w.z - b.z) * g.uz <= s + 0.3 then
                for i = k + 1, g.ka do
                    if (wps[i].x - b.x) * g.ux + (wps[i].z - b.z) * g.uz < m.start - 0.35 then
                        pass(wps[i].x, wps[i].z)
                    end
                end
                break
            end
        end
        s0 = m.start - 0.05
    end
    pass(b.x + g.ux * s0, b.z + g.uz * s0)
    local two, islands, beyond, before = self:angleTwoPasses(m), nil, 0, 0
    if two then
        -- 1re passe tout droit jusqu'au bord, recul droit dans ses traces, puis le virage outil levé
        islands = self:turnIslands({ fixe = true })
        local p = self.geo.profile
        beyond = self:angleReach(b.x, b.z, g.ux, g.uz, T.ANGLE_NOSE - ((tonumber(p.frontMarker) or 0) + (tonumber(p.backMarker) or 0)) / 2, islands)
        cw[#cw + 1] = { x = b.x + g.ux * beyond, z = b.z + g.uz * beyond, kind = "headland", lower = false, raise = true, reverse = false, ring = b.ring }
        local sb = m.start - T.ANGLE_BACK_MORE
        cw[#cw + 1] = { x = b.x + g.ux * sb, z = b.z + g.uz * sb, kind = "turn", maneuver = m.kind, lower = false, raise = false, reverse = true, ring = b.ring }
        cw[#cw + 1] = { x = b.x + g.ux * (m.start - 0.3), z = b.z + g.uz * (m.start - 0.3), kind = "turn", maneuver = m.kind, lower = false, raise = false, reverse = false, ring = b.ring }
        s0 = m.start - 0.3
    end
    local on = false
    for i = 2, #m.pts do
        local w = m.pts[i]
        if not on then
            on = w.raise == true or w.maneuver ~= nil or w.reverse == true or (w.x - b.x) * g.ux + (w.z - b.z) * g.uz > s0 + 0.5
        end
        if on then
            local c = {}
            for k, v in pairs(w) do
                c[k] = v
            end
            if two then
                c.kind, c.lower, c.raise = "turn", false, false
            end
            cw[#cw + 1] = c
        end
    end
    -- côté suivant rejoint après la fin de l'angle
    local e = cw[#cw]
    local sE = (e.x - b.x) * g.vx + (e.z - b.z) * g.vz
    if two then
        -- dans l'axe du côté suivant : recul droit jusqu'au bord, puis le côté en entier
        before = self:angleReach(b.x, b.z, -g.vx, -g.vz, nil, islands)
        local function at(d, extra)
            local c = { x = b.x + g.vx * d, z = b.z + g.vz * d, kind = "turn", maneuver = m.kind, lower = false, raise = false, reverse = false, ring = b.ring }
            for k, v in pairs(extra or {}) do
                c[k] = v
            end
            cw[#cw + 1] = c
        end
        at(sE + T.ANGLE_SETTLE)
        at(-before, { reverse = true })
        at(-before + 0.3, { kind = "headland", lower = true })
        at(max(sE, 1), { kind = "headland" })
        log("%s : angle (point %d) : 1re passe %.0f m après le sommet, côté suivant repris %.0f m avant", self:name(), b0 - 1, beyond, before)
    end
    local join = nil
    for k = g.kv, #wps do
        local w = wps[k]
        if w.reverse or F.isManeuverPoint(w) or w.ring ~= wps[g.kv].ring then
            break
        end
        if (w.x - b.x) * g.vx + (w.z - b.z) * g.vz > max(sE + T.ANGLE_JOIN, 0.5) then
            join = k
            break
        end
    end
    if join == nil then
        -- côté court : dernier point avant le repère suivant
        for k = g.kn, g.kv + 1, -1 do
            if (wps[k].x - b.x) * g.vx + (wps[k].z - b.z) * g.vz > sE + 0.2 then
                join = k
                break
            end
        end
    end
    if join == nil then
        log("%s : angle (point %d) : côté suivant trop court pour le rejoindre (%.1f m), manœuvre depuis la vraie pose", self:name(), b0 - 1, g.ahead)
        return false
    end
    local j = wps[join]
    cw[#cw + 1] = { x = j.x, z = j.z, kind = "headland", lower = false, raise = false, reverse = false, ring = b.ring }
    FPPlanOrder.tractorPositions(cw, self.geo.profile.offsetX or 0)
    local legs = self:angleLegs(cw, m.kind)
    if #legs == 0 then
        return false
    end
    local rev = 0
    for _, l in ipairs(legs) do
        l.fieldOff = m.fieldOff or nil
        if l.reverse then
            rev = rev + l.ref.sEnd
        end
    end
    self.stats.maneuvers = self.stats.maneuvers + 1
    self.stats.reverseM = self.stats.reverseM + rev
    self.leg = nil
    self.queue = legs
    self.joinIdx = math.min(join + 1, #wps)
    self.idx = self.joinIdx
    self.obs = nil
    self.forceLower, self.missedLower = nil, nil
    self:setState("manoeuvre")
    log("%s : angle (point %d) : %s, %d tronçon(s), %.0f m en recul, outil à %.1f m du sommet au départ, suite du plan au point %d", self:name(),
        b0 - 1, tostring(m.kind), #legs, rev, s, join)
    return true
end

-- fin d'un tronçon d'angle : ce qui reste à faire (tronçon plus court que l'outil n'est loin du tracteur), et outil
-- toujours baissé quand le côté suivant se travaille
function T:angleToolEnd(leg)
    for _, e in ipairs(leg.toolEv) do
        if e.down and not leg.reverse and self.toolCmd ~= "down" then
            self:toolDown("angle", self.joinIdx)
        elseif not e.down and self.toolCmd == "down" then
            self:toolUp("angle", self.joinIdx)
        end
    end
    leg.toolEv = {}
    if #self.queue == 0 and self.joinIdx ~= nil and self.an.down[self.joinIdx - 1] and self.toolCmd ~= "down" then
        self:toolDown("fin de l'angle", self.joinIdx)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Demi-tours et coins du catalogue depuis la vraie pose : réglages, objets vus par le radar
-- ------------------------------------------------------------------------------------------------------------
T.TURN_BEHIND = 1.5 -- m : manœuvre qui commence plus loin que ça derrière l'outil : jamais prise

T.TURN_SKEW_MIN = math.rad(2)
T.TURN_SKEW = math.rad(10) -- au-delà : coin (FPManeuver.CORNER_MIN)

-- pose de départ gardée dès que la machine est arrêtée : à l'arrêt elle pivote encore un peu (0,1° par seconde), et
-- chaque essai déjà fait était jeté au moindre centimètre, le calcul étalé repartait de zéro
T.HOLD_KMH = 0.1            -- km/h : machine arrêtée
T.HOLD_SLOW_KMH = 0.5       -- km/h : presque arrêtée depuis HOLD_SLOW_MS : gardée aussi
T.HOLD_SLOW_MS = 3000
T.HOLD_DIST = 0.3           -- m : elle a bougé plus que ça depuis : nouvelle pose, calcul repris au début
T.HOLD_ANGLE = math.rad(3)

local function everywhere()
    return true
end

-- contexte du calcul (pose, attelage, culture) : celui de l'image tant que la machine roule, gardé ensuite
local function heldContext(self, calc, ctx)
    local k = calc.held
    if k ~= nil then
        local a, b = k.from, ctx.from
        if sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) <= T.HOLD_DIST and abs(F.angle(a.dir.x, a.dir.z, b.dir.x, b.dir.z)) <= T.HOLD_ANGLE then
            k.free = ctx.free -- culture : lue de nouveau à chaque image, comme avant
            return k
        end
        calc.moved, calc.i = (calc.moved or 0) + 1, 1
    else
        local v = self.io.speed ~= nil and abs(self.io:speed() or 0) or math.huge
        if v > T.HOLD_KMH and (v > T.HOLD_SLOW_KMH or self.io:now() - calc.t0 < T.HOLD_SLOW_MS) then
            return ctx
        end
    end
    calc.held, calc.rp = ctx, nil
    return ctx
end

-- première manœuvre valide du catalogue qui ne commence pas derrière l'outil ; renvoie ok, manœuvre, raison
local function bestAhead(ctx)
    local M, O = FPManeuver, FPPlanOrder
    local ok, cand, why = pcall(M.best, ctx) -- calcul étalé pas fini : ok = false, cand = FPPlan.PAUSE
    if not ok or cand == nil or cand.valid == false then
        return ok, cand, why
    end
    local f = ctx.from
    local function behind(c)
        local okP, pts = pcall(O.candidatePoints, {}, ctx, c)
        local q = okP and type(pts) == "table" and pts[1] or nil
        return q ~= nil and (q.x - f.x) * f.dir.x + (q.z - f.z) * f.dir.z < -T.TURN_BEHIND
    end
    if not behind(cand) then
        return ok, cand, why
    end
    local okL, list = pcall(M.candidates, ctx)
    if not okL and FPPlan ~= nil and list == FPPlan.PAUSE then
        return false, list
    end
    if okL then
        for _, c in ipairs(list) do
            if c.valid and not behind(c) then
                return true, c, nil
            end
        end
    end
    return true, nil, "commence derrière l'outil"
end

-- manœuvre du catalogue pour ce contexte (T:catalogDetour), machines hors vigne et hors arracheuse. Essais, du plus sûr
-- au dernier recours : objets fixes et engins du radar ; objets fixes seulement (l'engin partira) ; réglages Moyen
-- passés Off. Un objet fixe est toujours compté : rien ne tient = chemin de secours. Calcul pas fini au bout de CALC_FIRST_MS : machine arrêtée, suite aux images
-- suivantes (self.turnCalc), ok = "suite" en attendant. Renvoie ok, manœuvre, raison, contexte retenu, bord du champ pas contrôlé
function T:turnBest(ctx, L)
    local field, crop = self:turnSettings()
    local calc = self.turnCalc
    if calc == nil or calc.L ~= L then
        calc = { L = L, i = 1, n = 0, t0 = self.io:now() }
        calc.all, calc.seen = self:turnIslands(nil)
        calc.fixed = calc.seen.engin > 0 and self:turnIslands({ fixe = true }) or calc.all
    end
    self.turnCalc = nil
    calc.n = calc.n + 1
    local all, fixed, seen = calc.all, calc.fixed, calc.seen
    ctx = heldContext(self, calc, ctx)
    local fOff, cOff = field == false, crop == false
    local tries = { { islands = all, fieldOff = fOff, cropOff = cOff, txt = "" } }
    if seen.engin > 0 then
        tries[2] = { islands = fixed, fieldOff = fOff, cropOff = cOff, txt = ", sans compter l'engin à côté" }
    end
    if field == true or crop == true then
        fOff, cOff = field ~= "strict", crop ~= "strict"
        tries[#tries + 1] = { islands = fixed, fieldOff = fOff, cropOff = cOff, txt = ", réglage Moyen passé Off pour ce demi-tour" }
    end
    -- demi-tour vers une ligne pas tout à fait parallèle (moins de TURN_SKEW) : tracé fait pour des lignes parallèles, le
    -- suivi rattrape ces quelques degrés dans les premiers mètres (sinon tout est refusé « outil pas aligné à l'entrée »)
    local from = ctx.from
    local skew = math.pi - abs(F.angle(from.dir.x, from.dir.z, ctx.to.dir.x, ctx.to.dir.z))
    if skew > T.TURN_SKEW_MIN and skew <= T.TURN_SKEW then
        from = { x = from.x, z = from.z, dir = { x = -ctx.to.dir.x, z = -ctx.to.dir.z } }
    end
    local ok, cand, why, c = false, nil, nil, ctx
    while calc.i <= #tries do
        local o = tries[calc.i]
        c = {}
        for k, v in pairs(ctx) do
            c[k] = v
        end
        c.from, c.islands = from, o.islands
        c.sideShift = self.chopper == nil or nil -- ensileuse : jamais de recul qui coincerait la benne
        if o.fieldOff then
            c.outside = everywhere
        end
        if o.cropOff then
            c.free = nil
        end
        ok, cand, why = sliced(calc, calc.n == 1 and T.CALC_FIRST_MS or calc.held ~= nil and T.CALC_HELD_MS or T.CALC_NEXT_MS, bestAhead, c)
        if not ok and FPPlan ~= nil and cand == FPPlan.PAUSE then
            self.turnCalc = calc
            return "suite"
        end
        if ok and cand ~= nil and cand.valid ~= false then
            log("%s : manœuvre du catalogue : %s, %d objet(s) fixe(s) et %d engin(s) au radar%s, calcul en %d image(s), %.1f s, pose gardée %s, reprise %d fois", self:name(),
                tostring(cand.kind), seen.fixe, seen.engin, o.txt, calc.n, (self.io:now() - calc.t0) / 1000, calc.held ~= nil and "oui" or "non", calc.moved or 0)
            return ok, cand, why, c, o.fieldOff
        end
        calc.i = calc.i + 1
        calc.rp = nil
        if calc.i <= #tries then
            self.turnCalc = calc
            return "suite"
        end
    end
    log("%s : aucune manœuvre du catalogue ne tient : %d essai(s) de réglage, calcul en %d image(s), %.1f s, pose gardée %s, reprise %d fois",
        self:name(), #tries, calc.n, (self.io:now() - calc.t0) / 1000, calc.held ~= nil and "oui" or "non", calc.moved or 0)
    return ok, cand, why, c, false
end

-- image suivante d'une manœuvre en cours de calcul (FieldWorkTask:update) ; rien ne tient : liaison du plan suivie comme
-- avant, sinon chemin au plus près sur le champ
function T:turnCalcStep()
    local calc = self.turnCalc
    if self:catalogDetour(calc.L) then
        return
    end
    self.turnCalc = nil
    if calc.link then
        return
    end
    self:startJoin(min(calc.L + 1, #self.wps), self.obstacleZones, "après la manœuvre impossible")
end

-- ------------------------------------------------------------------------------------------------------------
-- Coins sans repère du plan : fin de liaison perpendiculaire au rang, demi-tour sur soi au bout d'un tour, passage d'un
-- tour à l'autre à angle droit. Avant, la machine suivait la ligne brisée : « 10 m d'écart au plan », arrêt, chemin
-- ------------------------------------------------------------------------------------------------------------
T.BARE_ANGLE = math.rad(50) -- coin à traiter à partir de cet angle
T.BARE_BACK = math.rad(100) -- outil levé : jamais arrondi en roulant au-delà
T.BARE_SEG = 0.3            -- m : morceau plus court ignoré
T.BARE_NEAR = 6             -- m : outil au plus à ça du coin au lancement

-- directions avant et après le point k (morceaux de moins de BARE_SEG sautés) et leur angle ; nil au bout du plan ou
-- près d'un repère
function T:bareDirs(k)
    local wps = self.wps
    local b = wps[k]
    if b == nil or b.reverse or F.isManeuverPoint(b) then
        return nil
    end
    local function dir(step)
        local i = k + step
        while wps[i] ~= nil do
            local w = wps[i]
            if w.reverse or F.isManeuverPoint(w) then
                return nil
            end
            local dx, dz = (w.x - b.x) * step, (w.z - b.z) * step
            local d = sqrt(dx * dx + dz * dz)
            if d >= T.BARE_SEG then
                return dx / d, dz / d
            end
            i = i + step
        end
        return nil
    end
    local ax, az = dir(-1)
    local bx, bz = dir(1)
    if ax == nil or bx == nil then
        return nil
    end
    return ax, az, bx, bz, abs(F.angle(ax, az, bx, bz))
end

-- coin sans repère au point k : travail des deux côtés, point visé (nil : la machine peut l'arrondir en roulant)
function T:bareAt(k)
    local _, _, _, _, a = self:bareDirs(k)
    if a == nil or a < T.BARE_ANGLE then
        return nil
    end
    local wps, an = self.wps, self.an
    local R = tonumber(self.geo.profile.turnRadius) or 6
    local need = R * math.tan(min(a, math.rad(150)) / 2)
    -- outil large (rampe) : virage arrondi en roulant, l'écart reste sous l'outil et le coin est couvert
    if a <= T.BARE_BACK and need <= (tonumber(self.geo.width) or 0) / 2 then
        return nil
    end
    if an.down[k] then
        return an.down[k - 1] == true, k
    end
    -- outil levé après : place jusqu'à la baisse
    local d, j = 0, k
    while wps[j + 1] ~= nil and d < need + R do
        j = j + 1
        d = d + sqrt((wps[j].x - wps[j - 1].x) ^ 2 + (wps[j].z - wps[j - 1].z) ^ 2)
        if wps[j].reverse or F.isManeuverPoint(wps[j]) then
            break
        end
        if an.down[j] then
            return false, j
        end
    end
    if a > T.BARE_BACK then
        return false, k + 1
    end
    return nil
end

-- tronçon du plan qui passe par un coin sans repère : renvoie true (manœuvre lancée), ou false et le tronçon arrêté au
-- coin (ou au début de l'angle), ou false seul (rien à faire)
function T:bareTurn(leg)
    if not T.ANGLE_LIVE or leg.reverse or self.geo == nil or self.geo.profile == nil or self.plan == nil or self.plan.boundary == nil
        or (self.opts ~= nil and self.opts.vineRows ~= nil) or isRoot(self) then
        return false
    end
    self.bareDone = self.bareDone or {}
    local k, both, L = nil, nil, nil
    for i = max(2, leg.k0 - 1), leg.k1 do
        if not self.bareDone[i] then
            both, L = self:bareAt(i)
            if L ~= nil then
                k = i
                break
            end
        end
    end
    if k == nil then
        return false
    end
    -- travail des deux côtés : angle calculé avant d'y arriver
    if both and self:angleWait(k + 1, k) then
        return "suite"
    end
    local kS = k
    if both then
        kS = min(self:liveAngleStart(k + 1, k) or k, k)
    end
    if kS >= leg.k1 then
        return false
    end
    if kS >= leg.k0 then
        self.bareHold = not both and L or nil -- pas de baisse avant la manœuvre, dans le mauvais sens (handleLower)
        return false, F.buildLeg(self.wps, self.an, leg.k0, self.geo, kS)
    end
    self.bareDone[k] = true
    self.bareHold = nil
    local ax, az, bx, bz, a = self:bareDirs(k)
    local _, _, hx, hz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    local w = self.wps[k]
    local back = (w.x - ox) * ax + (w.z - oz) * az
    local side = abs((ox - w.x) * -az + (oz - w.z) * ax)
    if abs(F.angle(hx, hz, bx, bz)) < T.BARE_ANGLE or side > T.BARE_NEAR or (not both and abs(back) > T.BARE_NEAR) then
        return false -- déjà tournée vers la suite, ou arrivée d'ailleurs
    end
    if self.loweredAt == L then
        self.loweredAt = nil -- outil rebaissé au début du rang, après la manœuvre
    end
    log("%s : coin sans repère (point %d, %.0f°, %s) : manœuvre calculée par la machine vers le point %d", self:name(), k, math.deg(a),
        both and "travail des deux côtés" or "outil levé", L)
    if both and self:liveAngleGo(k + 1, k) then
        return true
    end
    if not both and L > k and not self.an.down[L] then
        -- suite outil levé : rien ne tient = plan suivi comme avant
        if self.toolCmd == "down" then
            self:toolUp("coin", self.idx)
        end
        local done = self:catalogDetour(L)
        if self.turnCalc ~= nil then
            self.turnCalc.link = true
        end
        return done
    end
    self:onLiveTurn(k + 1, L - 1, "coin")
    return true
end

local planCheck = T.checkManeuver
function T:checkManeuver(leg)
    local done, short = self:bareTurn(leg)
    if done then
        return done
    end
    local replaced, s = planCheck(self, short or leg)
    if replaced then
        return replaced
    end
    return false, s or short
end

-- tronçons d'une petite course (mêmes règles que ceux du plan : F.buildLeg), baisses et levées dites par abscisse
function T:angleLegs(cw, kind)
    local an = F.analyse(cw)
    local legs = {}
    local k = 2
    while k <= #cw do
        local l = F.buildLeg(cw, an, k, self.geo)
        if l == nil then
            break
        end
        local ev = {}
        for i = l.k0 - 1, l.k1 do
            if cw[i].raise and i > 1 then
                ev[#ev + 1] = { s = l.sAt[i], down = false }
            end
            if an.lowerAt[i] and (i < l.k1 or not l.cusp) then
                ev[#ev + 1] = { s = l.sAt[i], down = true }
            end
        end
        local last = l.k1 >= #cw
        legs[#legs + 1] = { virtual = true, angle = true, reverse = l.reverse, mode = l.mode, label = l.reverse and "recul d'angle" or "angle", maneuver = kind,
            speed = l.work and F.TRANSIT_SPEED or F.TURN_SPEED, cusp = l.cusp and not last, ref = l.ref, tref = l.tref, kind = l.kind,
            workDown = (l.work and not l.reverse) or nil, catalog = true, toolEv = ev }
        k = l.k1 + 1
    end
    return legs
end

-- baisses et levées d'un tronçon d'angle ; renvoie true s'il faut attendre l'outil à l'arrêt
function T:angleTool(leg, s, kmh)
    local ev = leg.toolEv
    while ev[1] ~= nil do
        local e = ev[1]
        if e.down then
            if self.toolCmd ~= "down" then
                local lead = max(T.LOWER_MIN, (self.geo.lowerTime or 1) * abs(kmh) / 3.6 + T.LOWER_EXTRA)
                if s < e.s - lead or leg.reverse then
                    return false
                end
                self.toolTimeoutLogged = false
                if self.geo.isPlough and self.ploughSide ~= nil then
                    self:ploughSide(self.joinIdx)
                end
                self:toolDown("angle", self.joinIdx)
            end
            if not self:toolReady() then
                return s >= e.s - T.ANGLE_READY
            end
        else
            if s < e.s - F.CUSP_TOL then
                return false
            end
            if self.toolCmd == "down" then
                self:toolUp("angle", self.joinIdx)
            end
        end
        table.remove(ev, 1)
    end
    return false
end

return T
