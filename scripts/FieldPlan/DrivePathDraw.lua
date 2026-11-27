-- ============================================================================================================
-- FarmPilot : DrivePathDraw.lua
-- Trajet d'itinéraire dessiné au sol (24/11/2026) : le chemin CALCULÉ par le chercheur d'itinéraire (surtout au
-- champ : benne vers la machine, sortie de champ, place d'attente...), en dehors du travail au plan. Les routes du
-- réseau déjà tracées ne sont jamais dessinées.
--
-- Règles appliquées :
-- - même interrupteur que le plan au sol (bouton du HUD, fpSol, FieldPlanRouteView.lua) : caché = aucun dessin ;
--   30 m devant / 10 m derrière, ou « plan entier » = tout le reste du trajet (au plus FULL_MAX m) ;
-- - seulement le véhicule où est assis le joueur, FarmPilot actif, avec un trajet en cours (points de conduite du
--   véhicule, ADDrivePathModule:getWayPoints) ; un véhicule qui conduit un plan au champ est dessiné par
--   FieldWorkTaskDraw.lua (plan + trajets calculés), pas ici ;
-- - même rendu que le plan (FPRouteDraw.drawPoint : ligne au sol, tige, sphère, flèches) ; chemin du chercheur =
--   couleur des manœuvres, recul = couleur des marches arrière ; chaque morceau s'efface une fois roulé ;
-- - petits PC : morceaux recalculés seulement quand le trajet change, que le point visé avance ou que le véhicule a
--   roulé REFRESH_MOVE m ; hauteurs lues à ce moment-là ;
-- - traces privées « [FP-Plan] » ; rien dans log.txt.
--
-- Branché par : register.lua (liste des fichiers FieldPlan, après FieldPlanRouteView) ; addModEventListener (draw).
-- Testé hors jeu : tools/tests/fieldplan/test_drive_path_draw.lua.
-- ============================================================================================================

FPDrivePathDraw = {}
local P = FPDrivePathDraw

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
P.FULL_MAX = 1000       -- m de trajet au plus en vue « plan entier »
P.STEP = 8              -- m : morceau plus long coupé (une sphère par morceau)
P.MIN_STEP = 3          -- m : points plus serrés regroupés
P.REFRESH_MOVE = 2      -- m roulés avant de recalculer
P.REFRESH_MS = 250      -- ms au moins entre deux lectures

P.cache = nil           -- { vehicle, wps, idx, x, z, full, version, segs, checked }

local sqrt, max, min = math.sqrt, math.max, math.min

local function dist(ax, az, bx, bz)
    return sqrt((bx - ax) ^ 2 + (bz - az) ^ 2)
end

local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        local ok, s = pcall(string.format, fmt, ...)
        ADTraces.add("[FP-Plan] " .. (ok and s or tostring(fmt)))
    end
end

local function groundY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return 0
    end
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

-- style du morceau a -> b : "lifted" (chemin du chercheur d'itinéraire), "reverse" (son recul), "row" (réseau de
-- routes déjà tracé : JAMAIS dessiné, seul le trajet calculé l'est)
function P.styleOf(a, b)
    local computed = b.isPathFinderPoint == true or b.id == nil
    if not computed then
        return "row"
    end
    if b.isReverse == true then
        return "reverse"
    end
    return "lifted"
end

-- ------------------------------------------------------------------------------------------------------------
-- Morceaux (PUR CALCUL, testable hors jeu)
-- ------------------------------------------------------------------------------------------------------------
-- wps = points du trajet, idx = point visé, px, pz = véhicule ; ahead / behind en m (ahead nil = tout, au plus FULL_MAX)
-- -> liste de morceaux { ax, az, bx, bz, style, point }
function P.segments(wps, idx, px, pz, ahead, behind)
    local segs = {}
    local n = wps ~= nil and #wps or 0
    if n < 2 or idx == nil or idx < 1 or idx > n then
        return segs
    end
    local i = max(2, idx)
    -- curseur : le véhicule projeté sur le morceau visé
    local a, b = wps[i - 1], wps[i]
    local t = 0
    if px ~= nil then
        local dx, dz = b.x - a.x, b.z - a.z
        local l2 = dx * dx + dz * dz
        if l2 > 1e-9 then
            t = max(0, min(1, ((px - a.x) * dx + (pz - a.z) * dz) / l2))
        end
    end
    local pts = {}
    -- derrière (behind m, le long du trajet)
    local cx, cz = a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t
    local back, left, lx, lz, j = {}, behind or 0, cx, cz, i - 1
    while j >= 1 and left > 0 do
        local w = wps[j]
        local d = dist(lx, lz, w.x, w.z)
        if d >= left then
            local f = left / d
            back[#back + 1] = { x = lx + (w.x - lx) * f, z = lz + (w.z - lz) * f, a = w, b = wps[j + 1] }
            left = 0
        else
            back[#back + 1] = { x = w.x, z = w.z, a = wps[j - 1] or w, b = w, plan = true }
            left = left - d
            lx, lz = w.x, w.z
            j = j - 1
        end
    end
    for k = #back, 1, -1 do
        pts[#pts + 1] = back[k]
    end
    pts[#pts + 1] = { x = cx, z = cz, a = a, b = b, cursor = true }
    -- devant
    local limit = ahead or P.FULL_MAX
    local d = 0
    lx, lz = cx, cz
    j = i
    while j <= n do
        local w = wps[j]
        local seg = dist(lx, lz, w.x, w.z)
        if d + seg >= limit then
            local f = seg > 1e-9 and (limit - d) / seg or 0
            pts[#pts + 1] = { x = lx + (w.x - lx) * f, z = lz + (w.z - lz) * f, a = wps[j - 1], b = w }
            break
        end
        pts[#pts + 1] = { x = w.x, z = w.z, a = wps[j - 1], b = w, plan = true }
        d = d + seg
        lx, lz = w.x, w.z
        j = j + 1
    end
    -- regroupés (MIN_STEP, changement de style gardé), coupés (STEP)
    local function style(p)
        return P.styleOf(p.a or p.b, p.b)
    end
    local kept = { pts[1] }
    for k = 2, #pts do
        local p, q = pts[k], kept[#kept]
        local nx = pts[k + 1]
        if k == #pts or p.cursor or (nx ~= nil and style(nx) ~= style(p)) or dist(q.x, q.z, p.x, p.z) >= P.MIN_STEP then
            kept[#kept + 1] = p
        end
    end
    for k = 2, #kept do
        local p, q = kept[k - 1], kept[k]
        local len = dist(p.x, p.z, q.x, q.z)
        if len > 1e-6 then
            local st = style(q)
            local parts = max(1, math.ceil(len / P.STEP - 1e-9))
            if st == "row" then
                parts = 0 -- (24/11) route du réseau déjà tracée : pas dessinée
            end
            for s = 1, parts do
                local f0, f1 = (s - 1) / parts, s / parts
                segs[#segs + 1] = {
                    ax = p.x + (q.x - p.x) * f0, az = p.z + (q.z - p.z) * f0,
                    bx = p.x + (q.x - p.x) * f1, bz = p.z + (q.z - p.z) * f1,
                    style = st, point = s == parts and q.plan == true,
                }
            end
        end
    end
    return segs
end

-- ------------------------------------------------------------------------------------------------------------
-- Qui, quoi
-- ------------------------------------------------------------------------------------------------------------
-- véhicule du joueur, FarmPilot actif, trajet en cours, pas au travail sur un plan : wps, idx ; sinon nil
function P.pathOf(vehicle)
    if vehicle == nil or vehicle.ad == nil or vehicle.ad.stateModule == nil or vehicle.ad.drivePathModule == nil then
        return nil
    end
    local okA, active = pcall(vehicle.ad.stateModule.isActive, vehicle.ad.stateModule)
    if not okA or not active then
        return nil
    end
    if FieldWorkTaskDraw ~= nil and FieldWorkTaskDraw.isWorking ~= nil and FieldWorkTaskDraw.isWorking(vehicle) then
        return nil
    end
    local ok, wps, idx = pcall(vehicle.ad.drivePathModule.getWayPoints, vehicle.ad.drivePathModule)
    if not ok or type(wps) ~= "table" or #wps < 2 or idx == nil or idx > #wps then
        return nil
    end
    return wps, idx
end

local function now()
    return g_time or 0
end

function P.refresh(vehicle, wps, idx)
    local R = FPRouteDraw
    local full = R ~= nil and R.isFullView ~= nil and R.isFullView() or false
    local version = R ~= nil and R.version or 0
    local c = P.cache
    local t = now()
    local same = c ~= nil and c.vehicle == vehicle and c.wps == wps and c.idx == idx and c.full == full and c.version == version
    if same and t - (c.checked or 0) < P.REFRESH_MS then
        return c.segs
    end
    local x, z = nil, nil
    if R ~= nil and R.vehicleXZ ~= nil then
        x, z = R.vehicleXZ(vehicle)
    end
    if same then
        c.checked = t
        if x == nil or (c.x ~= nil and dist(x, z, c.x, c.z) < P.REFRESH_MOVE) then
            return c.segs
        end
    end
    local ahead = nil -- plan entier : tout le reste (au plus FULL_MAX m)
    if not full then
        ahead = R ~= nil and R.VIEW_AHEAD or 30
    end
    local behind = R ~= nil and R.VIEW_BEHIND or 10
    local segs = P.segments(wps, idx, x, z, ahead, behind)
    for _, s in ipairs(segs) do
        s.ay = groundY(s.ax, s.az)
        s.by = groundY(s.bx, s.bz)
    end
    if c == nil or c.wps ~= wps then
        trace("trajet d'itinéraire au sol : %d points, %d morceaux dessinés", #wps, #segs)
    end
    P.cache = { vehicle = vehicle, wps = wps, idx = idx, x = x, z = z, full = full, version = version, segs = segs, checked = t }
    return segs
end

-- ------------------------------------------------------------------------------------------------------------
-- Dessin
-- ------------------------------------------------------------------------------------------------------------
function P.drawSegs(segs)
    local DM = ADDrawingManager
    local R = FPRouteDraw
    local arrowPos = DM.arrows.position.start
    local off = R ~= nil and R.stemOffset ~= nil and R.stemOffset() or nil
    for _, s in ipairs(segs) do
        local r, g, b
        if R ~= nil and R.color ~= nil then
            r, g, b = R.color(s.style)
        else
            r, g, b = 0, 1, 0
        end
        if off ~= nil and R.drawPoint ~= nil then
            R.drawPoint(DM, s.ax, s.ay, s.az, s.bx, s.by, s.bz, r, g, b, arrowPos, off)
        else
            DM:addLineTask(s.ax, s.ay, s.az, s.bx, s.by, s.bz, 1, r, g, b)
            DM:addArrowTask(s.ax, s.ay, s.az, s.bx, s.by, s.bz, 1, arrowPos, r, g, b)
        end
    end
end

function P.drawAll()
    local R = FPRouteDraw
    if ADDrawingManager == nil or R == nil or R.isEnabled == nil or not R.isEnabled() or R.controlled == nil then
        P.cache = nil
        return
    end
    local v = R.controlled()
    local wps, idx = P.pathOf(v)
    if wps == nil then
        P.cache = nil
        return
    end
    P.drawSegs(P.refresh(v, wps, idx))
end

function P:draw()
    if FarmPilotCall ~= nil then
        local ok, err = FarmPilotCall(P.drawAll)
        if not ok and not P.errorLogged then
            P.errorLogged = true
            trace("erreur d'affichage du trajet d'itinéraire : %s", tostring(err))
        end
    else
        P.drawAll()
    end
end

function P:loadMap()
    P.cache = nil
end

function P:deleteMap()
    P.cache = nil
end

if addModEventListener ~= nil then
    addModEventListener(P)
end
