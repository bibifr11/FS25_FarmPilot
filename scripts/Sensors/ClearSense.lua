-- ============================================================================================================
-- FarmPilot : ClearSense.lua
-- Capteur de dégagement : quand un ensemble (tracteur + remorques) est coincé, mesure au centimètre la place autour
-- de lui et la distance qu'il peut rouler, en avant ou en recul, avec un braquage donné, avant de toucher un objet
-- ou de passer sur la culture. Table globale FPClearSense. 21/12/2026
--
-- - l'ensemble est lu dans le jeu au moment de l'appel : boîte de chaque véhicule (taille du jeu), roues du
--   tracteur (empattement, braquage maximal), point d'attelage et essieu de chaque remorque ; les outils portés
--   suivent leur porteur ;
-- - roll : trajet simulé (tracteur sur l'arc du braquage, remorques qui suivent leur attelage) par pas de STEP m, boîtes
--   testées contre les objets du jeu (overlapBox) ; au premier contact, le pas est coupé en deux jusqu'à 1 cm ;
--   culture sondée au bord des boîtes (FPPlanBorder.hasCrop) ;
-- - around : rayons depuis les bords de l'ensemble, devant, derrière, à gauche et à droite, sur 3 hauteurs ;
-- - la machine elle-même, le sol, les plantes cultivées et les zones de détection ne comptent pas ; un joueur à pied
--   ou un animal compte (type « vivant ») ;
-- - appelé seulement pendant un blocage (pas à chaque image) ; trace privée « [FP-Capteur] » à chaque appel ;
-- - C.realBox = true le temps d'un appel (23/12) : boîtes prises sur le gabarit réel mesuré (FPVehicleSense.boxOf :
--   collisions du véhicule dans son état du moment, jamais plus petit que la taille du jeu) ; sans cela, rien ne change.
--
-- Lu par : CatchCombinePipeTaskClear.lua (benne sans trajet), VehicleSense.lua (machines de champ arrêtées sur un
-- obstacle). Chargé par register.lua juste avant CatchCombinePipeTaskClear.lua.
-- ============================================================================================================

FPClearSense = {}
local C = FPClearSense

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
C.STEP = 0.25           -- m entre deux poses du trajet simulé
C.PRECISION = 0.01      -- m : contact cherché à cette précision
C.CROP_PRECISION = 0.05 -- m : bord de culture cherché à cette précision
C.MARGIN = 0.05         -- m ajoutés autour de chaque boîte
C.Y_LOW = 0.25          -- m au-dessus du sol : bas des boîtes
C.H_DEFAULT = 3.5       -- m : hauteur d'un véhicule si le jeu ne la donne pas
C.WHEELBASE = 2.8       -- m si les roues sont illisibles
C.MAX_DEG = 35          -- degrés de braquage si illisible
C.CROP_EDGE_STEP = 1.0  -- m entre deux sondes de culture le long d'un bord
C.AROUND_MAX = 10       -- m regardés par around
C.AROUND_STEP = 0.25    -- m entre deux rayons le long d'un bord (around)
C.MAX_DIST = 40         -- m simulés au plus
C.realBox = false       -- true le temps d'un appel : boîtes du gabarit réel (voir en tête) ; false : taille du jeu

local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min
local atan2 = math.atan2 or math.atan

local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a, b, c, d = pcall(f, ...)
    if ok then
        return a, b, c, d
    end
    return nil
end

local function debugOn()
    return FieldWorkTaskGame ~= nil and FieldWorkTaskGame.sensorDebug ~= nil and FieldWorkTaskGame.sensorDebug() == true
end

local function rootOf(o)
    return o ~= nil and (o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node)) or nil
end

local function groundY(x, z, fallback)
    local t = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    if t ~= nil and getTerrainHeightAtWorldPos ~= nil then
        local ok, y = pcall(getTerrainHeightAtWorldPos, t, x, 0, z)
        if ok and y ~= nil then
            return y
        end
    end
    return fallback or 0
end

local function nameOf(v)
    return tostring(v ~= nil and v.getName ~= nil and safe(v.getName, v) or "?")
end

-- position (x, z) et cap (rad, 0 = +z monde, + vers +x) d'un nœud
local function poseOf(node)
    local x, _, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    return x, z, atan2(dx, dz)
end

-- point (lx, lz) d'un repère (x, z, cap) vers le monde ; x local = gauche
local function toWorld(px, pz, h, lx, lz)
    local s, c = math.sin(h), math.cos(h)
    return px + lx * c + lz * s, pz - lx * s + lz * c
end

local function toLocal(px, pz, h, wx, wz)
    local s, c = math.sin(h), math.cos(h)
    local dx, dz = wx - px, wz - pz
    return dx * c - dz * s, dx * s + dz * c
end

-- roues d'un véhicule dans son repère : z moyen des roues qui braquent, des roues fixes, braquage maximal (rad)
local function wheelsOf(v, node)
    local spec = v.spec_wheels
    if spec == nil or type(spec.wheels) ~= "table" then
        return nil
    end
    local sf, nf, sr, nr, rmax = 0, 0, 0, 0, 0
    for _, w in ipairs(spec.wheels) do
        local ph = w.physics
        if w.node ~= nil and ph ~= nil and ph.positionZ ~= nil then
            local x, y, z = localToWorld(w.node, ph.positionX or 0, ph.positionY or 0, ph.positionZ)
            local _, _, lz = worldToLocal(node, x, y, z)
            if abs(ph.rotMax or 0) > 0.01 then
                sf, nf = sf + lz, nf + 1
                rmax = max(rmax, abs(ph.rotMax))
            else
                sr, nr = sr + lz, nr + 1
            end
        end
    end
    return nf > 0 and sf / nf or nil, nr > 0 and sr / nr or nil, rmax > 0 and rmax or nil
end

-- boîte d'un véhicule dans son repère : centre (cx, cz), demi-largeur, demi-longueur, hauteur
local function boxOf(v)
    if C.realBox == true and FPVehicleSense ~= nil and FPVehicleSense.boxOf ~= nil then
        local ok, b = pcall(FPVehicleSense.boxOf, v)
        if ok and type(b) == "table" and b.hw ~= nil and b.hl ~= nil and b.h ~= nil then
            return b
        end
    end
    local sz = type(v.size) == "table" and v.size or {}
    local w, l = tonumber(sz.width) or 3, tonumber(sz.length) or 5
    local h = tonumber(sz.height)
    if h == nil or h < 0.5 or h > 15 then
        h = C.H_DEFAULT
    end
    return { cx = tonumber(sz.widthOffset) or 0, cz = tonumber(sz.lengthOffset) or 0, hw = w / 2, hl = l / 2, h = h }
end

-- ------------------------------------------------------------------------------------------------------------
-- Lecture de l'ensemble
-- ------------------------------------------------------------------------------------------------------------
-- parts[1] = tracteur ; parts[i].parent = indice du porteur ; .kind = « tracteur », « remorque » (suit son attelage)
-- ou « porté » (fixe sur son porteur) ; poses dans le monde (x, z, h) ; hitch = point d'attelage dans le repère du
-- porteur ; axle = essieu dans le repère de la remorque
function C.read(vehicle)
    local root = vehicle ~= nil and vehicle.getRootVehicle ~= nil and safe(vehicle.getRootVehicle, vehicle) or vehicle
    local node = rootOf(root)
    if node == nil then
        return nil
    end
    local list = { root }
    if root.getChildVehicles ~= nil then
        local kids = safe(root.getChildVehicles, root)
        if type(kids) == "table" and #kids > 0 then
            list = { root }
            for _, k in ipairs(kids) do
                if k ~= root then
                    list[#list + 1] = k
                end
            end
        end
    end
    local E = { root = root, parts = {}, byVehicle = {} }
    for i, v in ipairs(list) do
        local n = rootOf(v)
        if n ~= nil then
            local x, z, h = poseOf(n)
            local p = { v = v, node = n, x = x, z = z, h = h, box = boxOf(v), name = nameOf(v) }
            E.parts[#E.parts + 1] = p
            E.byVehicle[v] = #E.parts
        end
    end
    local t = E.parts[1]
    local zf, zr, rmax = wheelsOf(root, t.node)
    t.kind = "tracteur"
    t.rear = zr or (zf ~= nil and zf - C.WHEELBASE) or -C.WHEELBASE / 2
    t.wb = (zf ~= nil and zr ~= nil and zf - zr > 1 and zf - zr < 8) and (zf - zr) or C.WHEELBASE
    E.maxSteer = rmax or math.rad(C.MAX_DEG)
    for i = 2, #E.parts do
        local p = E.parts[i]
        local att = p.v.getAttacherVehicle ~= nil and safe(p.v.getAttacherVehicle, p.v) or nil
        local pi = att ~= nil and E.byVehicle[att] or 1
        p.parent = pi
        local par = E.parts[pi]
        -- point d'attelage : nœud d'attelage de la remorque s'il est lisible, sinon avant de sa boîte
        local hx, hz
        local sa = p.v.spec_attachable
        local ij = sa ~= nil and type(sa.inputAttacherJoints) == "table" and sa.inputAttacherJoints[sa.inputAttacherJointDescIndex or 1] or nil
        if ij ~= nil and ij.node ~= nil then
            hx, _, hz = getWorldTranslation(ij.node)
        else
            hx, hz = toWorld(p.x, p.z, p.h, p.box.cx, p.box.cz + p.box.hl)
        end
        local zf2, zr2 = wheelsOf(p.v, p.node)
        local axle = zr2 or zf2
        local hlx, hlz = toLocal(p.x, p.z, p.h, hx, hz)
        if axle ~= nil and hlz - axle > 0.5 then
            p.kind = "remorque"
            p.hitchP = { toLocal(par.x, par.z, par.h, hx, hz) } -- dans le repère du porteur
            p.hitchL = { hlx, hlz }                             -- dans le repère de la remorque
            p.axle = axle
        else
            p.kind = "porté"
            local rx, rz = toLocal(par.x, par.z, par.h, p.x, p.z)
            p.rel = { rx, rz, p.h - par.h }
        end
    end
    return E
end

-- état simulable : poses de chaque partie
local function copyPoses(E)
    local s = {}
    for i, p in ipairs(E.parts) do
        s[i] = { p.x, p.z, p.h }
    end
    return s
end

-- avance l'état de ds m (signé) avec la courbure k (1/m, + gauche) : tracteur sur l'arc (point d'essieu arrière),
-- remorques qui suivent leur attelage, outils portés fixes
local function advance(E, S, ds, k)
    local t = E.parts[1]
    local x, z, h = S[1][1], S[1][2], S[1][3]
    local ax, az = toWorld(x, z, h, 0, t.rear)
    local dh = ds * k
    local hm = h + dh / 2
    ax, az = ax + math.sin(hm) * ds, az + math.cos(hm) * ds
    h = h + dh
    local nx, nz = toWorld(ax, az, h, 0, -t.rear)
    local N = { { nx, nz, h } }
    for i = 2, #E.parts do
        local p = E.parts[i]
        local par = N[p.parent] or N[1]
        local old = S[i]
        if p.kind == "remorque" then
            local hx, hz = toWorld(par[1], par[2], par[3], p.hitchP[1], p.hitchP[2])
            -- essieu de la remorque, ancienne position
            local ex, ez = toWorld(old[1], old[2], old[3], p.hitchL[1], p.axle)
            local L = p.hitchL[2] - p.axle
            local ux, uz = hx - ex, hz - ez
            local n = sqrt(ux * ux + uz * uz)
            if n < 1e-6 then
                ux, uz = math.sin(old[3]), math.cos(old[3])
            else
                ux, uz = ux / n, uz / n
            end
            -- l'essieu glisse seulement dans son axe : nouvelle position = attelage - L le long du nouveau cap
            local th = atan2(ux, uz)
            local ex2, ez2 = hx - ux * L, hz - uz * L
            local rx, rz = -p.hitchL[1], -p.axle
            local qx, qz = toWorld(ex2, ez2, th, rx, rz)
            N[i] = { qx, qz, th }
        else
            local wx, wz = toWorld(par[1], par[2], par[3], p.rel[1], p.rel[2])
            N[i] = { wx, wz, par[3] + p.rel[3] }
        end
    end
    return N
end

-- ------------------------------------------------------------------------------------------------------------
-- Tests
-- ------------------------------------------------------------------------------------------------------------
-- joueur à pied ou animal ? « joueur », « animal » ou nil (groupes de collision du jeu PLAYER et ANIMAL)
local function aliveKind(id)
    if CollisionFlag == nil or CollisionFlag.getHasGroupFlagSet == nil then
        return nil
    end
    if CollisionFlag.PLAYER ~= nil and safe(CollisionFlag.getHasGroupFlagSet, id, CollisionFlag.PLAYER) == true then
        return "joueur"
    end
    if CollisionFlag.ANIMAL ~= nil and safe(CollisionFlag.getHasGroupFlagSet, id, CollisionFlag.ANIMAL) == true then
        return "animal"
    end
    return nil
end

-- objet qui gêne ? (false = oui : nom et type dans C.hitName, C.hitKind)
function C.test(id)
    if id == nil or id == 0 then
        return true
    end
    local mission = g_currentMission
    if mission ~= nil and id == mission.terrainRootNode then
        return true
    end
    if FieldWorkTaskGame ~= nil and FieldWorkTaskGame.isTriggerNode ~= nil and FieldWorkTaskGame.isTriggerNode(id) then
        return true
    end
    local alive = aliveKind(id)
    if alive ~= nil then
        C.hitName, C.hitKind = alive, "vivant"
        return false
    end
    local o = mission ~= nil and mission.getNodeObject ~= nil and mission:getNodeObject(id) or nil
    if o == nil and getParent ~= nil then
        local p = safe(getParent, id)
        if p ~= nil and p ~= 0 and mission ~= nil and mission.getNodeObject ~= nil then
            o = mission:getNodeObject(p)
        end
    end
    local kind = "fixe"
    if o ~= nil and o.getRootVehicle ~= nil then
        if safe(o.getRootVehicle, o) == C.own then
            return true
        end
        kind = "engin"
    end
    if FPPlanBorder ~= nil and FPPlanBorder.isPlant ~= nil and FPPlanBorder.isPlant(id, o) then
        return true
    end
    if o == nil and ADSensor ~= nil and ADSensor.isElementBlockingVehicle ~= nil and not ADSensor:isElementBlockingVehicle(id) then
        return true
    end
    C.hitName = o ~= nil and nameOf(o) or tostring(safe(getName, id) or "?")
    C.hitKind = kind
    return false
end

function C:cb(id)
    return C.test(id)
end

local function mask()
    return (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0)
        + (CollisionFlag.BUILDING or 0) + (CollisionFlag.VEHICLE or 0) + (CollisionFlag.DYNAMIC_OBJECT or 0)
        + (CollisionFlag.PLAYER or 0) + (CollisionFlag.ANIMAL or 0)
end

-- une boîte touche-t-elle ? nom, type
local function boxHit(p, pose)
    local b = p.box
    local cx, cz = toWorld(pose[1], pose[2], pose[3], b.cx, b.cz)
    local gy = groundY(cx, cz, 0)
    local hy = (b.h - C.Y_LOW) / 2
    C.hitName, C.hitKind = nil, nil
    overlapBox(cx, gy + C.Y_LOW + hy, cz, 0, pose[3], 0, b.hw + C.MARGIN, hy, b.hl + C.MARGIN, "cb", C, mask(), true, true, true, true)
    return C.hitName, C.hitKind
end

local function stateHit(E, S)
    for i, p in ipairs(E.parts) do
        local nm, kd = boxHit(p, S[i])
        if nm ~= nil then
            return nm, kd, p.name
        end
    end
    return nil
end

-- une sonde de culture au bord d'une boîte ?
local function stateCrop(E, S)
    local B = FPPlanBorder
    if B == nil or B.hasCrop == nil then
        return false
    end
    for i, p in ipairs(E.parts) do
        local b, s = p.box, S[i]
        local nx = max(1, floor(2 * b.hw / C.CROP_EDGE_STEP))
        local nz = max(1, floor(2 * b.hl / C.CROP_EDGE_STEP))
        for a = 0, nx do
            local lx = b.cx - b.hw + 2 * b.hw * a / nx
            for _, lz in ipairs({ b.cz - b.hl, b.cz + b.hl }) do
                local wx, wz = toWorld(s[1], s[2], s[3], lx, lz)
                if B.hasCrop(wx, wz) == true then
                    return true
                end
            end
        end
        for a = 1, nz - 1 do
            local lz = b.cz - b.hl + 2 * b.hl * a / nz
            for _, lx in ipairs({ b.cx - b.hw, b.cx + b.hw }) do
                local wx, wz = toWorld(s[1], s[2], s[3], lx, lz)
                if B.hasCrop(wx, wz) == true then
                    return true
                end
            end
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Pour la tâche
-- ------------------------------------------------------------------------------------------------------------
-- distance roulable (m) avec les roues à steerDeg degrés (+ gauche), dir 1 avant / -1 recul, maxDist m au plus.
-- Renvoie libre (m, 1 cm près ; = maxDist si rien ne touche), culture (m avant qu'un bord passe sur la culture, nil si
-- pas de culture), nom et type de l'objet touché (nil si libre), braquage maximal (degrés)
function C.roll(vehicle, steerDeg, dir, maxDist)
    if overlapBox == nil or CollisionFlag == nil then
        return nil
    end
    local E = C.read(vehicle)
    if E == nil then
        return nil
    end
    C.own = E.root
    maxDist = min(maxDist or 10, C.MAX_DIST)
    dir = (dir or 1) >= 0 and 1 or -1
    local maxDeg = math.deg(E.maxSteer)
    local a = math.rad(max(-maxDeg, min(maxDeg, steerDeg or 0)))
    local k = math.tan(a) / E.parts[1].wb
    local S = copyPoses(E)
    -- déjà coincé sur place : 0
    local nm0, kd0 = stateHit(E, S)
    if nm0 ~= nil then
        C.trace(E, steerDeg, dir, 0, nil, nm0, kd0)
        return 0, nil, nm0, kd0, maxDeg
    end
    local cropAt = stateCrop(E, S) and 0 or nil
    local s = 0
    local free, hitN, hitK = maxDist, nil, nil
    while s < maxDist - 1e-6 do
        local ds = min(C.STEP, maxDist - s)
        local N = advance(E, S, ds * dir, k)
        local nm, kd = stateHit(E, N)
        if cropAt == nil and stateCrop(E, N) then
            -- bord de culture : coupé en deux jusqu'à CROP_PRECISION
            local lo, hi = 0, ds
            while hi - lo > C.CROP_PRECISION do
                local mid = (lo + hi) / 2
                if stateCrop(E, advance(E, S, mid * dir, k)) then hi = mid else lo = mid end
            end
            cropAt = s + lo
        end
        if nm ~= nil then
            local lo, hi = 0, ds
            while hi - lo > C.PRECISION do
                local mid = (lo + hi) / 2
                local m1 = stateHit(E, advance(E, S, mid * dir, k))
                if m1 ~= nil then hi = mid else lo = mid end
            end
            free, hitN, hitK = s + lo, nm, kd
            break
        end
        S = N
        s = s + ds
    end
    C.trace(E, steerDeg, dir, free, cropAt, hitN, hitK)
    return free, cropAt, hitN, hitK, maxDeg
end

-- point du véhicule (son nœud racine) après dist m sur l'arc des roues à steerDeg (+ gauche), dir 1 avant / -1 recul :
-- x, z, cap (rad, 0 = +z monde)
function C.arcPoint(vehicle, steerDeg, dir, dist)
    local E = C.read(vehicle)
    if E == nil then
        return nil
    end
    local maxDeg = math.deg(E.maxSteer)
    local k = math.tan(math.rad(max(-maxDeg, min(maxDeg, steerDeg or 0)))) / E.parts[1].wb
    local S = copyPoses(E)
    local s, d = 0, abs(dist or 0)
    dir = (dir or 1) >= 0 and 1 or -1
    while s < d - 1e-6 do
        local ds = min(C.STEP, d - s)
        S = advance(E, S, ds * dir, k)
        s = s + ds
    end
    return S[1][1], S[1][2], S[1][3]
end

-- poses de chaque unité (tracteur puis remorques et outils, à leur angle simulé) après dist m sur l'arc : liste de
-- { x, z, heading (rad, 0 = +z monde), front (m du nœud à l'avant de la boîte), back (m du nœud à l'arrière, positif),
-- halfW (demi-largeur), offX (décalage de la boîte vers la gauche), name }
function C.arcPoses(vehicle, steerDeg, dir, dist)
    local E = C.read(vehicle)
    if E == nil then
        return nil
    end
    local maxDeg = math.deg(E.maxSteer)
    local k = math.tan(math.rad(max(-maxDeg, min(maxDeg, steerDeg or 0)))) / E.parts[1].wb
    local S = copyPoses(E)
    local s, d = 0, abs(dist or 0)
    dir = (dir or 1) >= 0 and 1 or -1
    while s < d - 1e-6 do
        local ds = min(C.STEP, d - s)
        S = advance(E, S, ds * dir, k)
        s = s + ds
    end
    local out = {}
    for i, p in ipairs(E.parts) do
        local b = p.box
        out[i] = { x = S[i][1], z = S[i][2], heading = S[i][3], front = b.cz + b.hl, back = b.hl - b.cz, halfW = b.hw, offX = b.cx, name = p.name }
    end
    return out
end

-- géométrie seule (aucun test d'objet ni de culture), pour comparer beaucoup de candidats : trajets enchaînés
-- legs = { { steerDeg (+ gauche), dir (1 avant / -1 recul), dist (m) }, ... } ; step : m entre deux poses rendues
-- (0,5 par défaut) ; start (facultatif) = { x, z, heading } : pose de départ du tracteur à la place de la réelle,
-- remorques posées droites derrière lui. Renvoie la liste { s (m cumulés), leg (indice), poses (comme arcPoses) },
-- le braquage maximal (degrés) et l'empattement (m)
function C.simulate(vehicle, legs, step, start)
    local E = C.read(vehicle)
    if E == nil or type(legs) ~= "table" then
        return nil
    end
    step = (step ~= nil and step > 0.01) and step or 0.5
    local S = copyPoses(E)
    if start ~= nil and start.x ~= nil then
        S[1] = { start.x, start.z, start.heading or 0 }
        for i = 2, #E.parts do
            local p = E.parts[i]
            local par = S[p.parent] or S[1]
            if p.kind == "remorque" then
                local hx, hz = toWorld(par[1], par[2], par[3], p.hitchP[1], p.hitchP[2])
                local x, z = toWorld(hx, hz, par[3], -p.hitchL[1], -p.hitchL[2])
                S[i] = { x, z, par[3] }
            else
                local wx, wz = toWorld(par[1], par[2], par[3], p.rel[1], p.rel[2])
                S[i] = { wx, wz, par[3] + p.rel[3] }
            end
        end
    end
    local function posesOf(St)
        local out = {}
        for i, p in ipairs(E.parts) do
            local b = p.box
            out[i] = { x = St[i][1], z = St[i][2], heading = St[i][3], front = b.cz + b.hl, back = b.hl - b.cz, halfW = b.hw, offX = b.cx, name = p.name }
        end
        return out
    end
    local maxDeg = math.deg(E.maxSteer)
    local res = { { s = 0, leg = 1, poses = posesOf(S) } }
    local total = 0
    for li, leg in ipairs(legs) do
        local k = math.tan(math.rad(max(-maxDeg, min(maxDeg, leg[1] or leg.steerDeg or 0)))) / E.parts[1].wb
        local dir = (leg[2] or leg.dir or 1) >= 0 and 1 or -1
        local d = abs(leg[3] or leg.dist or 0)
        local s, sinceOut = 0, 0
        while s < d - 1e-6 do
            local ds = min(C.STEP, d - s, step - sinceOut)
            S = advance(E, S, ds * dir, k)
            s, sinceOut = s + ds, sinceOut + ds
            if sinceOut >= step - 1e-6 or s >= d - 1e-6 then
                res[#res + 1] = { s = total + s, leg = li, poses = posesOf(S) }
                sinceOut = 0
            end
        end
        total = total + d
    end
    return res, maxDeg, E.parts[1].wb
end

-- place autour : { front, back, left, right (m depuis le bord de l'ensemble, AROUND_MAX au plus), frontName, ... }
function C.around(vehicle)
    if CollisionFlag == nil or (raycastAll == nil and raycastClosest == nil) then
        return nil
    end
    local E = C.read(vehicle)
    if E == nil then
        return nil
    end
    C.own = E.root
    local out = { front = C.AROUND_MAX, back = C.AROUND_MAX, left = C.AROUND_MAX, right = C.AROUND_MAX }
    local function ray(x, y, z, dx, dz, key)
        C.rayD, C.rayN = nil, nil
        local f = raycastAll or raycastClosest
        f(x, y, z, dx, 0, dz, C.AROUND_MAX, "rayCb", C, mask())
        if C.rayD ~= nil and C.rayD < out[key] then
            out[key], out[key .. "Name"] = C.rayD, C.rayN
        end
    end
    local t = E.parts[1]
    for i, p in ipairs(E.parts) do
        local b = p.box
        local hs = { C.Y_LOW + 0.05, b.h / 2, b.h - 0.1 }
        local s, c = math.sin(p.h), math.cos(p.h)
        local fx, fz = s, c        -- avant
        local lx, lz = c, -s       -- gauche
        local function side(key, ox, oz, dx, dz, along, alongX, alongZ, n)
            for a = 0, n do
                local f = -along + 2 * along * a / max(n, 1)
                local wx, wz = toWorld(p.x, p.z, p.h, ox + alongX * f, oz + alongZ * f)
                local gy = groundY(wx, wz, 0)
                for _, h in ipairs(hs) do
                    ray(wx, gy + h, wz, dx, dz, key)
                end
            end
        end
        -- avant du tracteur (et des parties sans remorque devant) et arrière de la dernière partie : toutes les parties
        local nw, nl = math.ceil(2 * b.hw / C.AROUND_STEP), math.ceil(2 * b.hl / C.AROUND_STEP)
        side("front", b.cx, b.cz + b.hl, fx, fz, b.hw, 1, 0, nw)
        side("back", b.cx, b.cz - b.hl, -fx, -fz, b.hw, 1, 0, nw)
        side("left", b.cx + b.hw, b.cz, lx, lz, b.hl, 0, 1, nl)
        side("right", b.cx - b.hw, b.cz, -lx, -lz, b.hl, 0, 1, nl)
    end
    if debugOn() then
        print(string.format("[FP-Capteur] %s : dégagement, place autour : devant %.2f m (%s), derrière %.2f m (%s), gauche %.2f m (%s), droite %.2f m (%s)",
            nameOf(E.root), out.front, tostring(out.frontName or "-"), out.back, tostring(out.backName or "-"), out.left, tostring(out.leftName or "-"),
            out.right, tostring(out.rightName or "-")))
    end
    return out
end

function C:rayCb(id, x, y, z, distance)
    if distance == nil then
        return true
    end
    if C.test(id) == false then
        if C.rayD == nil or distance < C.rayD then
            C.rayD, C.rayN = distance, C.hitName
        end
    end
    return true
end

function C.trace(E, steerDeg, dir, free, cropAt, hitN, hitK)
    if not debugOn() then
        return
    end
    print(string.format("[FP-Capteur] %s : dégagement %s, roues à %.0f° : %.2f m roulables%s%s",
        nameOf(E.root), dir > 0 and "en avant" or "en recul", steerDeg or 0, free or -1,
        hitN ~= nil and string.format(" (%s %s)", tostring(hitK), tostring(hitN)) or " (rien ne touche)",
        cropAt ~= nil and string.format(", culture à %.2f m", cropAt) or ""))
end

return C
