-- ============================================================================================================
-- FarmPilot : FieldWorkTaskRadar.lua
-- Radar de la machine au champ : tout ce qui peut gêner dans un rayon de RANGE m autour de l'ensemble (machine et
-- outils), devant, derrière, à gauche et à droite, de bas en haut. Table globale FieldWorkTaskRadar.
-- 19/12/2026
--
-- - rayons à plat depuis le centre de la machine, tous les STEP_DEG degrés, qui tournent : un tour complet toutes les
--   TURN_MS ms (une part du tour à chaque lecture, toutes les MS ms) ; N_Y hauteurs, de Y_LOW m au-dessus du sol jusqu'au
--   haut de l'ensemble + Y_TOP m ;
-- - chaque objet touché va sur une carte en cases de CELL m : position, hauteur basse et haute touchées (au-dessus du
--   sol), type « fixe » (arbre, bâtiment, muret, poteau...) gardé KEEP_FIXED ms, « engin » ou « vivant » (joueur à
--   pied, animal) gardés KEEP_VEH ms ;
-- - la machine elle-même, ses outils, le sol, les plantes cultivées et les zones de détection ne comptent pas ;
-- - derrière le premier objet touché : inconnu (portée de chaque direction gardée) ;
-- - au champ seulement (FieldWorkTaskGame:drive et :hold) ; la route a son propre capteur ; toutes les machines (23/12) :
--   une machine dont personne n'a lu le radar depuis IDLE_AFTER ms lit toutes les MS_IDLE ms (petits PC), l'arracheuse
--   garde toujours MS ; R.forVehicle(vehicle) donne le même radar à un véhicule sans tâche de champ (benne) ;
-- - lecture par les autres parties : GM:radarCorridor, GM:radarBox, GM:radarAround (voir plus bas) ;
-- - arbres (23/12) : chaque arbre touché est mesuré une fois (R.treeOf) : feuillage autour du tronc et hauteur, donnés
--   avec les cases (GM:radarAround : crown, top) et par GM:radarTrees ;
-- - trace privée « [FP-Capteur] » une fois par seconde (case Capteurs FarmPilot), carte dessinée en débogage.
--
-- Branché par : enveloppes posées au chargement sur FieldWorkTaskGame:drive et :hold. Chargé par register.lua après
-- FieldWorkTaskPipe.lua.
-- ============================================================================================================

FieldWorkTaskRadar = {}
local R = FieldWorkTaskRadar
local GM = FieldWorkTaskGame
if GM == nil then
    return R
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
R.ON = true
R.ROOT_ONLY = false     -- (23/12) toutes les machines au champ ; true = arracheuses seulement
R.RANGE = 20            -- m regardés autour du centre de la machine
R.STEP_DEG = 3          -- degrés entre deux directions
R.MS = 250              -- ms entre deux lectures
R.MS_IDLE = 500         -- ms entre deux lectures quand personne ne lit le radar de cette machine (hors arracheuse)
R.IDLE_AFTER = 10000    -- ms sans lecture par une autre partie : rythme MS_IDLE
R.TURN_MS = 2000        -- ms pour un tour complet
R.N_Y = 5               -- hauteurs de rayons
R.Y_LOW = 0.3           -- m au-dessus du sol : rayon le plus bas
R.Y_TOP = 0.5           -- m au-dessus du haut de l'ensemble : rayon le plus haut
R.H_DEFAULT = 3.5       -- m : hauteur de l'ensemble si le jeu ne la donne pas
R.CELL = 0.5            -- m : case de la carte
R.KEEP_FIXED = 120000   -- ms : objet fixe gardé
R.KEEP_VEH = 2000       -- ms : engin ou vivant gardé (il bouge) ; au moins un tour et demi de radar
R.KEEP_DIST = 40        -- m : plus loin du centre = oublié
R.MAX_CELLS = 3000      -- cases au plus (les plus vieilles oubliées)
R.LOG_MS = 1000         -- ms entre deux lignes du journal
R.DRAW_MAX = 400        -- cases dessinées au plus en débogage
R.TREE_NODES = 40       -- nœuds regardés au plus sous un arbre
R.TREE_KIDS = 6         -- enfants au plus du parent pour regarder aussi les formes voisines du tronc
R.TREE_SAME = 0.3       -- m : une forme voisine appartient au même arbre si elle a la même origine que le tronc
R.TREE_KEEP = 400       -- nœuds mesurés gardés (au-delà, tout est remesuré)
R.TREE_LOG = 100        -- arbres écrits au journal au plus

local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min
local atan2 = math.atan2 or math.atan
local NDIR = floor(360 / R.STEP_DEG + 0.5)

local function debugOn()
    return GM.sensorDebug ~= nil and GM.sensorDebug() == true
end

local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a = pcall(f, ...)
    if ok then
        return a
    end
    return nil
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

-- ------------------------------------------------------------------------------------------------------------
-- Lecture
-- ------------------------------------------------------------------------------------------------------------
-- joueur à pied ou animal ? « joueur », « animal » ou nil (groupes de collision du jeu PLAYER et ANIMAL)
function R.aliveKind(id)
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

-- ------------------------------------------------------------------------------------------------------------
-- Arbres : taille du feuillage
-- ------------------------------------------------------------------------------------------------------------
R.trees = {}
R.treeN = 0
R.treeLogged = 0

local function isShape(n)
    return getHasClassId ~= nil and ClassIds ~= nil and ClassIds.SHAPE ~= nil and safe(getHasClassId, n, ClassIds.SHAPE) == true
end

-- boule englobante d'une forme dans le monde : x, y, z, rayon ; nil si le jeu ne la donne pas
local function sphereOf(n)
    if getShapeWorldBoundingSphere == nil or R.noSphere then
        return nil
    end
    local ok, x, y, z, r = pcall(getShapeWorldBoundingSphere, n)
    if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" and type(r) == "number" then
        return x, y, z, r
    end
    R.noSphere = true -- refusée par le jeu : une seule erreur possible, plus jamais appelée
    return nil
end

-- forme de tronc (bois que le jeu sait couper) ? n = une forme
local function isTrunk(n)
    if getSplitType == nil or R.noSplit then
        return false
    end
    if ClassIds.MESH_SPLIT_SHAPE ~= nil and safe(getHasClassId, n, ClassIds.MESH_SPLIT_SHAPE) ~= true then
        return false
    end
    local st = safe(getSplitType, n)
    if st == nil then
        R.noSplit = true -- refusée par le jeu : une seule erreur possible, plus jamais appelée
        return false
    end
    return st ~= 0
end

-- Arbre auquel appartient ce nœud touché par un rayon : { x, z (axe du tronc), crown (m : le feuillage ne dépasse pas
-- cette distance autour de l'axe ; nil si aucun feuillage trouvé : souche, tronc coupé), top (m au-dessus du sol : l'arbre
-- ne dépasse pas cette hauteur), shapes (formes de feuillage lues) } ; nil si ce n'est pas un arbre.
-- Mesuré une fois par arbre sur les boules englobantes de ses formes (le feuillage n'a pas de collision, aucun rayon ne
-- le touche) : ce sont des majorants, justes pour un arbre aussi large que haut, trop larges pour un arbre haut et étroit.
function R.treeOf(id)
    if id == nil or id == 0 then
        return nil
    end
    local known = R.trees[id]
    if known ~= nil then
        return known or nil
    end
    if R.treeN >= R.TREE_KEEP then
        R.trees, R.treeN = {}, 0
    end
    R.treeN = R.treeN + 1
    R.trees[id] = false
    local shape = isShape(id)
    local tree = CollisionFlag ~= nil and CollisionFlag.TREE ~= nil and CollisionFlag.getHasGroupFlagSet ~= nil
        and safe(CollisionFlag.getHasGroupFlagSet, id, CollisionFlag.TREE) == true
    if not tree and shape then
        tree = isTrunk(id)
    end
    if not tree or getWorldTranslation == nil then
        return nil
    end
    -- axe du tronc : centre de la boule du tronc (son origine si ce n'est pas une forme)
    local ox, _, oz = getWorldTranslation(id)
    local tx, tz, top = ox, oz, nil
    local gy
    if shape then
        local x, y, z, r = sphereOf(id)
        if x ~= nil then
            tx, tz = x, z
            gy = groundY(tx, tz, y - r)
            top = y + r - gy
        end
    end
    gy = gy or groundY(tx, tz, 0)
    -- feuillage : formes sans bois sous le tronc ; à défaut, formes voisines qui ont la même origine que le tronc
    local crown, shapes, seen = nil, 0, 0
    local function look(first)
        local queue = first
        local qi = 1
        while qi <= #queue and seen < R.TREE_NODES do
            local n = queue[qi]
            qi = qi + 1
            seen = seen + 1
            if isShape(n) and not isTrunk(n) then
                local x, y, z, r = sphereOf(n)
                if x ~= nil then
                    shapes = shapes + 1
                    local reach = sqrt((x - tx) ^ 2 + (z - tz) ^ 2) + r
                    crown = max(crown or reach, reach)
                    top = max(top or (y + r - gy), y + r - gy)
                end
            end
            local nk = getNumOfChildren ~= nil and safe(getNumOfChildren, n) or 0
            for i = 0, (nk or 0) - 1 do
                local k = safe(getChildAt, n, i)
                if k ~= nil and k ~= 0 then
                    queue[#queue + 1] = k
                end
            end
        end
    end
    local kids = {}
    local nk = getNumOfChildren ~= nil and getChildAt ~= nil and safe(getNumOfChildren, id) or 0
    for i = 0, (nk or 0) - 1 do
        local k = safe(getChildAt, id, i)
        if k ~= nil and k ~= 0 then
            kids[#kids + 1] = k
        end
    end
    look(kids)
    if shapes == 0 and getParent ~= nil and getChildAt ~= nil then
        local p = safe(getParent, id)
        local np = p ~= nil and p ~= 0 and getNumOfChildren ~= nil and safe(getNumOfChildren, p) or 0
        if (np or 0) >= 2 and np <= R.TREE_KIDS then
            local near = {}
            for i = 0, np - 1 do
                local k = safe(getChildAt, p, i)
                if k ~= nil and k ~= 0 and k ~= id then
                    local kx, _, kz = getWorldTranslation(k)
                    if (kx - ox) ^ 2 + (kz - oz) ^ 2 <= R.TREE_SAME ^ 2 then
                        near[#near + 1] = k
                    end
                end
            end
            look(near)
        end
    end
    local rec = { x = tx, z = tz, crown = crown, top = top, shapes = shapes }
    R.trees[id] = rec
    return rec
end

-- objet touché par un rayon : retenu le plus proche qui n'est ni la machine, ni le sol, ni une plante, ni une zone
function GM:radarCb(id, x, y, z, distance)
    if id == nil or id == 0 or distance == nil then
        return true
    end
    local mission = g_currentMission
    if mission ~= nil and id == mission.terrainRootNode then
        return true
    end
    if self.radarHitD ~= nil and distance >= self.radarHitD then
        return true
    end
    if GM.isTriggerNode ~= nil and GM.isTriggerNode(id) then
        return true
    end
    local alive = R.aliveKind(id)
    if alive ~= nil then
        self.radarHitD, self.radarHitKind, self.radarHitName, self.radarHitNode = distance, "vivant", alive, nil
        return true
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
        local rv = safe(o.getRootVehicle, o)
        if rv ~= nil and rv == self.radarOwn then
            return true -- la machine et ses outils
        end
        kind = "engin"
    end
    if FPPlanBorder ~= nil and FPPlanBorder.isPlant ~= nil and FPPlanBorder.isPlant(id, o) then
        return true
    end
    if o == nil and ADSensor ~= nil and ADSensor.isElementBlockingVehicle ~= nil and not ADSensor:isElementBlockingVehicle(id) then
        return true -- panneau, déclencheur
    end
    self.radarHitD, self.radarHitKind, self.radarHitNode = distance, kind, id
    self.radarHitName = o ~= nil and o.getName ~= nil and tostring(safe(o.getName, o) or "?") or tostring(safe(getName, id) or "?")
    return true
end

function GM:radarRay(x, y, z, dx, dz, len)
    self.radarHitD, self.radarHitKind, self.radarHitName, self.radarHitNode = nil, nil, nil, nil
    if raycastAll ~= nil then
        raycastAll(x, y, z, dx, 0, dz, len, "radarCb", self, self.radarMask)
    elseif raycastClosest ~= nil then
        raycastClosest(x, y, z, dx, 0, dz, len, "radarCb", self, self.radarMask)
    end
    return self.radarHitD, self.radarHitKind, self.radarHitName
end

-- hauteur de l'ensemble (machine + outils), relue toutes les 5 s
function GM:radarHeight()
    local now = g_time or 0
    if self.radarH == nil or now - (self.radarHAt or -1e9) > 5000 then
        self.radarHAt = now
        local h = FPPlanBorder ~= nil and FPPlanBorder.heightOf ~= nil and FPPlanBorder.heightOf(self.radarOwn or self.vehicle) or nil
        self.radarH = h or R.H_DEFAULT
    end
    return self.radarH
end

function GM:radarUpdate()
    if not R.ON or CollisionFlag == nil or (raycastAll == nil and raycastClosest == nil) then
        return
    end
    local v = self.vehicle
    local root = rootOf(v)
    if root == nil then
        return
    end
    if R.ROOT_ONLY then
        if self.radarIsRoot == nil then
            self.radarIsRoot = ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
                and safe(ADFieldWorkMode.isRootHarvester, v, false) == true
        end
        if not self.radarIsRoot then
            return
        end
    end
    local now = g_time or 0
    if debugOn() then
        self:radarDraw(root)
    end
    -- rythme : MS pour l'arracheuse et pour toute machine dont le radar vient d'être lu, sinon MS_IDLE
    if self.radarIsRoot == nil then
        self.radarIsRoot = ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
            and safe(ADFieldWorkMode.isRootHarvester, v, false) == true
    end
    local every = (self.radarIsRoot or now - (self.radarReadAt or -1e9) <= R.IDLE_AFTER) and R.MS or R.MS_IDLE
    if now - (self.radarAt or -1e9) < every then
        return
    end
    self.radarAt = now
    if every > R.MS then
        self.radarSlowAt = now -- tour plus long : « regardé » compté sur ce tour-là (GM:radarSeen)
    end
    self.radarOwn = v.getRootVehicle ~= nil and safe(v.getRootVehicle, v) or v
    self.radarMask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0)
        + (CollisionFlag.BUILDING or 0) + (CollisionFlag.VEHICLE or 0) + (CollisionFlag.DYNAMIC_OBJECT or 0)
        + (CollisionFlag.PLAYER or 0) + (CollisionFlag.ANIMAL or 0)
    local cx, cy, cz = getWorldTranslation(root)
    self.radarCx, self.radarCz = cx, cz
    local gy = groundY(cx, cz, cy - 1)
    local top = self:radarHeight() + R.Y_TOP
    local ys = {}
    for i = 0, R.N_Y - 1 do
        ys[#ys + 1] = R.Y_LOW + (top - R.Y_LOW) * i / max(R.N_Y - 1, 1)
    end
    local cells = self.radarCells or {}
    self.radarCells = cells
    local reach = self.radarReach or {}
    self.radarReach = reach
    -- part du tour pour cette lecture
    local per = max(1, math.ceil(NDIR * R.MS / R.TURN_MS))
    local k0 = self.radarNext or 0
    local g = R.CELL
    for j = 0, per - 1 do
        local k = (k0 + j) % NDIR
        local a = math.rad(k * R.STEP_DEG)
        local dx, dz = math.sin(a), math.cos(a) -- directions du monde (indépendantes du cap : rien ne se perd en tournant)
        local best = nil
        for _, h in ipairs(ys) do
            local d, kind, nm = self:radarRay(cx, gy + h, cz, dx, dz, R.RANGE)
            if d ~= nil then
                if best == nil or d < best then
                    best = d
                end
                local hx, hz = cx + dx * d, cz + dz * d
                local key = floor(hx / g) .. ":" .. floor(hz / g)
                local c = cells[key]
                if c == nil or c.kind ~= kind and kind ~= "fixe" then
                    c = { x = hx, z = hz, lo = h, hi = h, kind = kind, name = nm, t = now }
                    cells[key] = c
                else
                    if c.t ~= now then
                        c.lo, c.hi = h, h -- relu : hauteurs de cette lecture
                    else
                        c.lo, c.hi = min(c.lo, h), max(c.hi, h)
                    end
                    c.x, c.z, c.t, c.name = hx, hz, now, nm
                end
                -- arbre : taille du feuillage, mesurée une fois par arbre
                local tree = nil
                if kind == "fixe" then
                    tree = R.treeOf(self.radarHitNode)
                    if tree ~= nil and not tree.logged then
                        tree.logged = true
                        R.treeLogged = R.treeLogged + 1
                        if R.treeLogged <= R.TREE_LOG and FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
                            FieldWorkTask.log("[Capteur] %s : arbre %s à %.1f m : %s, %s", tostring(v.getName ~= nil and safe(v.getName, v) or "?"),
                                tostring(nm), sqrt((tree.x - cx) ^ 2 + (tree.z - cz) ^ 2),
                                tree.crown ~= nil and string.format("feuillage au plus à %.1f m autour du tronc", tree.crown)
                                    or "pas de feuillage trouvé",
                                tree.top ~= nil and string.format("%.1f m de haut au plus", tree.top) or "hauteur inconnue")
                        end
                    end
                end
                c.tree = tree
            end
        end
        reach[k] = { d = best or R.RANGE, x = cx, z = cz, t = now }
    end
    self.radarNext = (k0 + per) % NDIR
    -- oubli
    local n = 0
    -- engin ou vivant : gardé au moins un tour et demi (sinon il disparaît de la carte entre deux passages du rayon)
    local keepMove = max(R.KEEP_VEH, 1.5 * NDIR / per * every)
    for key, c in pairs(cells) do
        local keep = c.kind == "fixe" and R.KEEP_FIXED or keepMove
        if now - c.t > keep or (c.x - cx) ^ 2 + (c.z - cz) ^ 2 > R.KEEP_DIST ^ 2 then
            cells[key] = nil
        else
            n = n + 1
        end
    end
    if n > R.MAX_CELLS then
        -- trop de cases : un seul tri, les plus vieilles retirées d'un coup jusqu'à 80 % du plafond
        local list = {}
        for key, c in pairs(cells) do
            list[#list + 1] = { key, c.t }
        end
        table.sort(list, function(a, b) return a[2] < b[2] end)
        for i = 1, n - floor(R.MAX_CELLS * 0.8) do
            cells[list[i][1]] = nil
        end
    end
    if debugOn() and now - (self.radarLogAt or -1e9) >= R.LOG_MS then
        self.radarLogAt = now
        local nf, ne, nv, bd, bc = 0, 0, 0, nil, nil
        for _, c in pairs(cells) do
            if c.kind == "engin" then ne = ne + 1 elseif c.kind == "vivant" then nv = nv + 1 else nf = nf + 1 end
            local d = sqrt((c.x - cx) ^ 2 + (c.z - cz) ^ 2)
            if bd == nil or d < bd then
                bd, bc = d, c
            end
        end
        local name = tostring(v.getName ~= nil and safe(v.getName, v) or "?")
        local hx, _, hz = localDirectionToWorld(root, 0, 0, 1)
        print(string.format("[FP-Capteur] %s : radar %d m (%d hauteurs %.1f-%.1f m, %d rayons/lecture, toutes les %d ms) : %d cases fixes, %d engins, %d vivants%s",
            name, R.RANGE, #ys, ys[1], ys[#ys], per * #ys, every, nf, ne, nv,
            bc ~= nil and string.format(", plus proche %s %s à %.1f m, %.0f° du cap, de %.1f à %.1f m de haut", bc.kind, tostring(bc.name), bd,
                math.deg(atan2((bc.x - cx) * hz - (bc.z - cz) * hx, (bc.x - cx) * hx + (bc.z - cz) * hz)), bc.lo, bc.hi) or ""))
    end
end

function GM:radarDraw(root)
    if drawDebugLine == nil or self.radarCells == nil then
        return
    end
    local _, cy, _ = getWorldTranslation(root)
    local n = 0
    for _, c in pairs(self.radarCells) do
        n = n + 1
        if n > R.DRAW_MAX then
            break
        end
        local gy = groundY(c.x, c.z, cy - 1)
        local r, g, b = 1, c.kind == "engin" and 0.5 or 0, c.kind == "vivant" and 1 or 0
        drawDebugLine(c.x, gy + c.lo, c.z, r, g, b, c.x, gy + c.hi + 0.1, c.z, r, g, b)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Pour les autres parties
-- ------------------------------------------------------------------------------------------------------------
-- la case (x, z) a-t-elle été regardée par le radar (dans la portée de sa direction, lue il y a moins d'un tour + 1 s) ?
function GM:radarSeen(x, z)
    local reach = self.radarReach
    if reach == nil then
        return false
    end
    local now = g_time or 0
    if self.radarCx == nil then
        return false
    end
    local a = math.deg(atan2(x - self.radarCx, z - self.radarCz)) % 360
    local k = floor(a / R.STEP_DEG + 0.5) % NDIR
    local r = reach[k]
    -- direction relue il y a moins d'un tour + 1 s (tour plus long au rythme MS_IDLE)
    local turn = R.TURN_MS
    if self.radarSlowAt ~= nil and now - self.radarSlowAt <= 2 * R.TURN_MS then
        turn = R.TURN_MS * R.MS_IDLE / R.MS
    end
    if r == nil or now - r.t > turn + 1000 then
        return false
    end
    local d = sqrt((x - r.x) ^ 2 + (z - r.z) ^ 2)
    return d <= r.d + R.CELL
end

-- objets de la carte dans la boîte de centre (cx, cz), cap (hx, hz) unitaire, demi-longueur hl, demi-largeur hw, entre
-- yLo et yHi m au-dessus du sol (nil = toute hauteur). Renvoie libre (true / false), la case qui gêne la plus proche
-- du centre, et « regardé » (true si les coins et le centre de la boîte sont dans ce que le radar a vu)
function GM:radarBox(cx, cz, hx, hz, hl, hw, yLo, yHi, kinds)
    self.radarReadAt = g_time or 0
    local cells = self.radarCells
    local seen = self:radarSeen(cx, cz) and self:radarSeen(cx + hx * hl + hz * hw, cz + hz * hl - hx * hw)
        and self:radarSeen(cx + hx * hl - hz * hw, cz + hz * hl + hx * hw) and self:radarSeen(cx - hx * hl + hz * hw, cz - hz * hl - hx * hw)
        and self:radarSeen(cx - hx * hl - hz * hw, cz - hz * hl + hx * hw)
    if cells == nil then
        return true, nil, seen
    end
    local bc, bd = nil, nil
    for _, c in pairs(cells) do
        if (kinds == nil or kinds[c.kind]) and (yHi == nil or c.lo <= yHi) and (yLo == nil or c.hi >= yLo) then
            local px, pz = c.x - cx, c.z - cz
            local u = px * hx + pz * hz
            local s = px * hz - pz * hx
            if abs(u) <= hl and abs(s) <= hw then
                local d = px * px + pz * pz
                if bd == nil or d < bd then
                    bc, bd = c, d
                end
            end
        end
    end
    return bc == nil, bc, seen
end

-- couloir depuis (x, z), direction (dx, dz) unitaire, demi-largeur hw, longueur len (au plus RANGE) : distance au
-- premier objet dans le couloir (nil = libre), la case, et la longueur du couloir déjà regardée
function GM:radarCorridor(x, z, dx, dz, hw, len, yLo, yHi, kinds)
    self.radarReadAt = g_time or 0
    local cells = self.radarCells
    len = min(len or R.RANGE, R.RANGE * 2)
    local bu, bc = nil, nil
    if cells ~= nil then
        for _, c in pairs(cells) do
            if (kinds == nil or kinds[c.kind]) and (yHi == nil or c.lo <= yHi) and (yLo == nil or c.hi >= yLo) then
                local px, pz = c.x - x, c.z - z
                local u = px * dx + pz * dz
                if u >= 0 and u <= len and abs(px * dz - pz * dx) <= hw and (bu == nil or u < bu) then
                    bu, bc = u, c
                end
            end
        end
    end
    local seenLen = 0
    local step = 1.0
    local u = 0
    while u <= len do
        if not (self:radarSeen(x + dx * u + dz * hw, z + dz * u - dx * hw) and self:radarSeen(x + dx * u - dz * hw, z + dz * u + dx * hw)) then
            break
        end
        seenLen = u
        u = u + step
    end
    return bu, bc, seenLen
end

-- tous les objets à moins de radius m de (x, z) : liste { x, z, lo, hi, kind, name, d } triée du plus proche ; pour une
-- case d'arbre, en plus : tree = true, treeX, treeZ (axe du tronc), crown (m de feuillage au plus autour de l'axe, nil
-- sans feuillage), top (m de haut au plus)
function GM:radarAround(x, z, radius)
    self.radarReadAt = g_time or 0
    local out = {}
    for _, c in pairs(self.radarCells or {}) do
        local d = sqrt((c.x - x) ^ 2 + (c.z - z) ^ 2)
        if d <= radius then
            local e = { x = c.x, z = c.z, lo = c.lo, hi = c.hi, kind = c.kind, name = c.name, d = d }
            local t = c.tree
            if t ~= nil then
                e.tree, e.treeX, e.treeZ, e.crown, e.top = true, t.x, t.z, t.crown, t.top
            end
            out[#out + 1] = e
        end
    end
    table.sort(out, function(a, b) return a.d < b.d end)
    return out
end

-- arbres de la carte de cette machine : liste { x, z (axe du tronc), crown, top, name, d (m du centre de la machine) }
-- triée du plus proche ; un arbre n'y est qu'une fois
function GM:radarTrees()
    self.radarReadAt = g_time or 0
    local out, seen = {}, {}
    local cx, cz = self.radarCx, self.radarCz
    for _, c in pairs(self.radarCells or {}) do
        local t = c.tree
        if t ~= nil and not seen[t] then
            seen[t] = true
            out[#out + 1] = { x = t.x, z = t.z, crown = t.crown, top = t.top, name = c.name,
                d = cx ~= nil and sqrt((t.x - cx) ^ 2 + (t.z - cz) ^ 2) or 0 }
        end
    end
    table.sort(out, function(a, b) return a.d < b.d end)
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- Véhicule sans tâche de champ (benne...) : le même radar, porté par un objet léger gardé sur le véhicule
-- ------------------------------------------------------------------------------------------------------------
-- objet qui a les mêmes fonctions (radarAround, radarCorridor, radarBox, radarSeen) ; nil sans véhicule
function R.forVehicle(vehicle)
    if type(vehicle) ~= "table" then
        return nil
    end
    local o = vehicle.fpRadar
    if o == nil then
        o = setmetatable({ vehicle = vehicle }, { __index = GM })
        vehicle.fpRadar = o
    end
    return o
end

-- une lecture (à appeler à chaque image de conduite du véhicule) ; renvoie l'objet radar
function R.tick(vehicle)
    local o = R.forVehicle(vehicle)
    if o ~= nil then
        local ok, err = pcall(o.radarUpdate, o)
        if not ok and not o.radarErrLogged then
            o.radarErrLogged = true
            print(string.format("[FP-Capteur] radar : erreur (%s)", tostring(err)))
        end
    end
    return o
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement : à chaque image de conduite au champ, machine à l'arrêt comprise (elle attend souvent qu'un engin
-- s'éloigne : sans lecture, la carte reste celle d'avant l'arrêt et l'engin parti y est encore)
-- ------------------------------------------------------------------------------------------------------------
local function readRadar(self)
    local ok, err = pcall(self.radarUpdate, self)
    if not ok and not self.radarErrLogged then
        self.radarErrLogged = true
        print(string.format("[FP-Capteur] radar : erreur (%s)", tostring(err)))
    end
end

local baseDrive = GM.drive
if baseDrive ~= nil then
    function GM:drive(dt, ...)
        readRadar(self)
        return baseDrive(self, dt, ...)
    end
end

-- [FP-DEBUT radar-lu-a-l-arret]
local baseHold = GM.hold
if baseHold ~= nil then
    function GM:hold(dt, ...)
        readRadar(self)
        return baseHold(self, dt, ...)
    end
end
-- [FP-FIN radar-lu-a-l-arret]

return R
