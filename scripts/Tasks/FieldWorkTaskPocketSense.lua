-- ============================================================================================================
-- FarmPilot : FieldWorkTaskPocketSense.lua
-- Récolte à trémie (moissonneuse, récolteuses ; jamais l'ensileuse) : les CAPTEURS qui disent où en est la machine
-- et ce qu'elle peut faire pour vider (poche, recul de côté, vidage en roulant). Table globale FieldWorkTaskPocketSense.
-- 18/11/2026
--
-- Règles appliquées :
-- - sondes peu nombreuses, lues au moment de décider (jamais à chaque image pour rien) et gardées en cache : léger
--   pour les petits PC ;
-- - culture de chaque côté : 3 sondes à une largeur de travail à gauche et à droite, juste derrière la coupe ; état
--   « culture » (champ, culture debout), « récolté » (champ, sans culture), « dehors » (hors du contour du champ) ;
-- - place libre (poche, recul, couloir de la benne) : sol du MÊME champ (dans son contour), ou bordure permise
--   (FieldPlanBorder : 6 m, sans champ voisin, culture, eau ni obstacle) seulement quand elle est acceptée ; un champ
--   voisin, un arbre, une haie, un bâtiment, l'eau, le bord hors bordure = pas libre ; « sans culture » demandé pour
--   tout ce qui roule coupe levée (recul, benne) ;
-- - coin proche : trace de la machine pas droite sur la distance de recul, ou point de manœuvre / coin du plan dans
--   cette distance = pas de poche ici ;
-- - benne : position et distance de la benne appelée par cette machine (ADHarvestManager) ;
-- - goulotte : côté, portée de côté et position en long, lues sur la machine (sinon côté du plan, portée supposée) ;
-- - traces privées « [FP-Plan] » par la tâche (FieldWorkTaskPocket.lua).
--
-- Branché par : FieldWorkTaskPocket.lua (seul lecteur) ; liens avec le jeu ajoutés à FieldWorkTaskGame au
-- chargement (cropAt, groundAt, staticAt, pipeGeometry, unloaderPose). Chargé par register.lua après
-- FieldWorkTaskHarvest.lua. Les essais hors jeu donnent leurs propres fonctions au faux véhicule.
-- ============================================================================================================

FieldWorkTaskPocketSense = {}
local PS = FieldWorkTaskPocketSense

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
PS.SIDE_BACK = { 1.0, 2.5, 4.0 } -- m derrière la coupe : sondes de côté (3 par côté)
PS.SIDE_MOVE = 2.0               -- m roulés avant de relire les sondes de côté
PS.AREA_STEP = 1.5               -- m entre deux sondes en travers d'une bande
PS.CELL = 2.0                    -- m : case du cache du sol et des obstacles
PS.CACHE_MAX = 4000              -- cases gardées au plus (cache vidé au-delà)
PS.STRAIGHT_TOL = 0.6            -- m : écart de la trace à la droite au plus pour « droit »
PS.PIPE_EXTRA = 2.5              -- m : portée de goulotte supposée au-delà de la demi-largeur (illisible)

local sqrt, abs, floor, max = math.sqrt, math.abs, math.floor, math.max

local function F()
    return FieldWorkTaskFollow
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function cache(task)
    local c = task.pocketSense
    if c == nil or c.n > PS.CACHE_MAX then
        c = { ground = {}, static = {}, n = 0 }
        task.pocketSense = c
    end
    return c
end

local function cellKey(x, z)
    return floor(x / PS.CELL) * 100003 + floor(z / PS.CELL)
end

-- sol en (x, z) : "champ" (même champ), "bordure" (bordure permise), false (interdit) ; gardé par case
function PS.ground(task, x, z)
    local io = task.io
    local c = cache(task)
    local k = cellKey(x, z)
    local g = c.ground[k]
    if g == nil then
        if io.groundAt ~= nil then
            g = io:groundAt(x, z) or false
        elseif io.onField ~= nil then
            local plan = task.plan
            local inside = plan ~= nil and plan.boundary ~= nil and FPPlanGeometry ~= nil and FPPlanGeometry.inside(plan.boundary, x, z)
            g = inside and "champ" or (io:onField(x, z) and "bordure" or false)
        else
            g = "champ"
        end
        c.ground[k] = g
        c.n = c.n + 1
    end
    return g
end

-- obstacle fixe (arbre, haie, bâtiment) près de (x, z) : nom ou nil ; gardé par case
function PS.static(task, x, z)
    local io = task.io
    if io.staticAt == nil then
        return nil
    end
    local c = cache(task)
    local k = cellKey(x, z)
    local s = c.static[k]
    if s == nil then
        s = io:staticAt((floor(x / PS.CELL) + 0.5) * PS.CELL, (floor(z / PS.CELL) + 0.5) * PS.CELL, PS.CELL / 2) or false
        c.static[k] = s
        c.n = c.n + 1
    end
    return s ~= false and s or nil
end

-- culture debout en (x, z) : true / false, nil si illisible (jamais gardée : elle change en récoltant)
function PS.crop(task, x, z)
    local io = task.io
    if io.cropAt == nil then
        return nil
    end
    return io:cropAt(x, z)
end

-- ------------------------------------------------------------------------------------------------------------
-- Goulotte, benne, machine
-- ------------------------------------------------------------------------------------------------------------
-- { side = 1 (gauche) | -1 (droite), lateral = m, along = m devant le point de conduite (négatif derrière) }
function PS.pipe(task)
    local io = task.io
    local p = io.pipeGeometry ~= nil and io:pipeGeometry() or nil
    local width = task.geo ~= nil and task.geo.width or 6
    if p == nil or p.side == nil then
        local ps = task.opts ~= nil and task.opts.profile ~= nil and task.opts.profile.pipeSide or nil
        if ps == nil and task.plan ~= nil and task.plan.input ~= nil then
            ps = task.plan.input.pipeSide
        end
        p = { side = ps == "right" and -1 or 1, lateral = nil, along = nil }
    end
    if p.lateral == nil or p.lateral <= 0 then
        p.lateral = width / 2 + PS.PIPE_EXTRA
    end
    p.along = p.along or 0
    return p
end

-- benne appelée par cette machine : x, z, distance ; nil sans benne
function PS.unloader(task)
    local io = task.io
    if io.unloaderPose ~= nil then
        return io:unloaderPose()
    end
    local d = io.unloaderDistance ~= nil and io:unloaderDistance() or nil
    if d ~= nil then
        return nil, nil, d
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- état d'une bande de côté : "culture", "recolte", "dehors" ou "inconnu" (3 sondes, la majorité)
local function sideState(task, ox, oz, dx, dz, lx, lz, off)
    local counts = { culture = 0, recolte = 0, dehors = 0, inconnu = 0 }
    for _, b in ipairs(PS.SIDE_BACK) do
        local x, z = ox - dx * b + lx * off, oz - dz * b + lz * off
        local g = PS.ground(task, x, z)
        local st
        if g ~= "champ" then
            st = "dehors"
        else
            local c = PS.crop(task, x, z)
            st = c == nil and "inconnu" or (c and "culture" or "recolte")
        end
        counts[st] = counts[st] + 1
    end
    local best, bn = "inconnu", -1
    for _, k in ipairs({ "culture", "dehors", "recolte", "inconnu" }) do
        if counts[k] > bn then
            best, bn = k, counts[k]
        end
    end
    return best
end

-- côtés de la machine, à une largeur de travail : { pipe = état, other = état } (relu après SIDE_MOVE m)
function PS.sides(task, force)
    local io = task.io
    local ox, oz, ux, uz = io:toolPose()
    ux, uz = task:cutHeading(ux, uz) -- [FP coupe-attelee-cap] coupe attelée devant : cap remis dans le sens de la marche (sinon gauche et droite échangées)
    local c = task.pocketSides
    if not force and c ~= nil and (ox - c.x) ^ 2 + (oz - c.z) ^ 2 < PS.SIDE_MOVE ^ 2 then
        return c
    end
    local lx, lz = F().left(ux, uz)
    local p = PS.pipe(task)
    local w = task.geo ~= nil and task.geo.width or 6
    local left = sideState(task, ox, oz, ux, uz, lx, lz, w)
    local right = sideState(task, ox, oz, ux, uz, lx, lz, -w)
    c = { x = ox, z = oz, pipe = p.side > 0 and left or right, other = p.side > 0 and right or left }
    task.pocketSides = c
    return c
end

-- bande libre ? pts = { {x, z, dx, dz}, ... } (centre et sens), half = demi-largeur ; o.noCrop = sans culture,
-- o.border = bordure permise acceptée ; renvoie true, ou false + raison + point
function PS.area(task, pts, half, o)
    o = o or {}
    for _, p in ipairs(pts) do
        local lx, lz = F().left(p.dx, p.dz)
        local n = max(1, math.ceil(2 * half / PS.AREA_STEP))
        for i = 0, n do
            local off = -half + 2 * half * i / n
            local x, z = p.x + lx * off, p.z + lz * off
            local g = PS.ground(task, x, z)
            if g == false or (g == "bordure" and not o.border) then
                return false, g == "bordure" and "bordure hors du champ" or "hors du champ (champ voisin, eau, bord)", x, z
            end
            local s = PS.static(task, x, z)
            if s ~= nil then
                return false, "obstacle fixe (" .. tostring(s) .. ")", x, z
            end
            if o.noCrop and g == "champ" and PS.crop(task, x, z) == true then
                return false, "culture debout", x, z
            end
        end
    end
    return true
end

-- coin proche : la trace (points du tracteur, du plus récent au plus ancien) n'est pas droite sur dist m (écart à la
-- corde au plus STRAIGHT_TOL, cap de la machine dans l'axe), ou le plan a un point de manœuvre (coin, demi-tour,
-- liaison, recul) dans ces dist m derrière le point visé ; renvoie true + raison quand il y a un coin, sinon false +
-- sens de la corde (dx, dz)
function PS.cornerBehind(task, trail, dist)
    local io = task.io
    local x, z, hx, hz = io:tractorPose()
    local acc, px, pz = 0, x, z
    local far = nil
    for i = #trail, 1, -1 do
        local t = trail[i]
        acc = acc + sqrt((t.x - px) ^ 2 + (t.z - pz) ^ 2)
        px, pz = t.x, t.z
        if sqrt((x - t.x) ^ 2 + (z - t.z) ^ 2) >= dist then
            far = i
            break
        end
    end
    if far == nil then
        return true, string.format("trace droite sur %.0f m seulement", acc)
    end
    local f = trail[far]
    local dx, dz = F().norm(x - f.x, z - f.z)
    if abs(F().angle(dx, dz, hx, hz)) > math.rad(6) then
        return true, string.format("machine en biais de %.0f° sur sa trace", math.deg(abs(F().angle(dx, dz, hx, hz))))
    end
    local lx, lz = F().left(dx, dz)
    for i = far, #trail do
        local t = trail[i]
        local side = (t.x - x) * lx + (t.z - z) * lz
        if abs(side) > PS.STRAIGHT_TOL then
            local back = (x - t.x) * dx + (z - t.z) * dz
            return true, string.format("trace pas droite à %.0f m derrière (%.1f m de côté)", back, side)
        end
    end
    local wps = task.wps
    local k = math.min(task.idx, #wps)
    acc = 0
    while k > 1 and acc < dist do
        local a, b = wps[k - 1], wps[k]
        if F().isManeuverPoint(a) or a.reverse or a.kind == "link" or a.kind == "turn" or a.kind == "entry" then
            return true, string.format("coin ou manœuvre du plan au point %d (%.0f m derrière)", k - 1, acc)
        end
        acc = acc + sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        k = k - 1
    end
    return false, dx, dz
end

-- ------------------------------------------------------------------------------------------------------------
-- Liens avec le jeu (FieldWorkTaskGame)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTaskGame ~= nil then
    local GM = FieldWorkTaskGame

    local function safe(f, ...)
        if type(f) ~= "function" then
            return nil
        end
        local ok, a, b, c = FarmPilotCall(f, ...)
        if ok then
            return a, b, c
        end
        return nil
    end

    function GM:cropAt(x, z)
        if ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil then
            return safe(ADFieldPark.hasGrowingCrop, x, z) == true
        end
        if PathFinderModule ~= nil and PathFinderModule.getMapCropAt ~= nil then
            local c = safe(PathFinderModule.getMapCropAt, x, z)
            if type(c) == "number" then
                return c ~= 0
            end
        end
        return nil
    end

    -- même champ (dans le contour du plan), bordure permise, sinon false
    function GM:groundAt(x, z)
        local field = self.opts.field or (self.opts.plan ~= nil and self.opts.plan.boundary) or self.boundary
        if field == nil or FPPlanGeometry == nil or FPPlanGeometry.inside(field, x, z) then
            if FPPlanBorder ~= nil and FPPlanBorder.isWater ~= nil and safe(FPPlanBorder.isWater, x, z) == true then
                return false
            end
            return "champ"
        end
        if self.opts.outside ~= nil and safe(self.opts.outside, x, z) == true then
            return "bordure"
        end
        return false
    end

    function GM:staticAt(x, z, half)
        if FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil then
            return safe(FPPlanBorder.obstacleAt, x, z, half)
        end
        return nil
    end

    -- goulotte : côté, portée de côté, position en long (repère du point de conduite)
    function GM:pipeGeometry()
        local h = self.harvester ~= nil and self:harvester() or nil
        if h == nil or AutoDrive == nil or AutoDrive.getDischargeNode == nil or worldToLocal == nil then
            return nil
        end
        local node = safe(AutoDrive.getDischargeNode, h)
        if node == nil or self.node == nil then
            return nil
        end
        local wx, wy, wz = getWorldTranslation(node)
        local lx, _, lz = worldToLocal(self.node, wx, wy, wz)
        local side = AutoDrive.getPipeSide ~= nil and safe(AutoDrive.getPipeSide, h) or nil
        if side == nil or side == 0 then
            side = lx >= 0 and 1 or -1
        end
        local lateral = AutoDrive.getPipeLength ~= nil and safe(AutoDrive.getPipeLength, h) or nil
        if type(lateral) ~= "number" or lateral < abs(lx) then
            lateral = abs(lx)
        end
        return { side = side > 0 and 1 or -1, lateral = lateral, along = lz }
    end

    -- benne appelée par cette machine : x, z, distance
    function GM:unloaderPose()
        local h = self.harvester ~= nil and self:harvester() or nil
        if h == nil or ADHarvestManager == nil or ADHarvestManager.getAssignedUnloader == nil then
            return nil
        end
        local u = safe(ADHarvestManager.getAssignedUnloader, ADHarvestManager, h)
        local node = u ~= nil and u.components ~= nil and u.components[1] ~= nil and u.components[1].node or nil
        if node == nil then
            return nil
        end
        local ux, _, uz = getWorldTranslation(node)
        local x, z = self:tractorPose()
        return ux, uz, sqrt((ux - x) ^ 2 + (uz - z) ^ 2)
    end
end

return PS
