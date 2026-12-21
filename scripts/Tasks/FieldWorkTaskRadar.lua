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
--   sol), type « fixe » (arbre, bâtiment, muret, poteau...) gardé KEEP_FIXED ms ou « engin » gardé KEEP_VEH ms ;
-- - la machine elle-même, ses outils, le sol, les plantes cultivées et les zones de détection ne comptent pas ;
-- - derrière le premier objet touché : inconnu (portée de chaque direction gardée) ;
-- - au champ seulement (FieldWorkTaskGame:drive) ; la route a son propre capteur ; arracheuses seulement (ROOT_ONLY) ;
-- - lecture par les autres parties : GM:radarCorridor, GM:radarBox, GM:radarAround (voir plus bas) ;
-- - trace privée « [FP-Capteur] » une fois par seconde (case Capteurs FarmPilot), carte dessinée en débogage.
--
-- Branché par : enveloppe posée au chargement sur FieldWorkTaskGame:drive. Chargé par register.lua après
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
R.ROOT_ONLY = true      -- (19/12) arracheuses seulement tant que rien d'autre ne lit le radar (petits PC)
R.RANGE = 20            -- m regardés autour du centre de la machine
R.STEP_DEG = 3          -- degrés entre deux directions
R.MS = 250              -- ms entre deux lectures
R.TURN_MS = 2000        -- ms pour un tour complet
R.N_Y = 5               -- hauteurs de rayons
R.Y_LOW = 0.3           -- m au-dessus du sol : rayon le plus bas
R.Y_TOP = 0.5           -- m au-dessus du haut de l'ensemble : rayon le plus haut
R.H_DEFAULT = 3.5       -- m : hauteur de l'ensemble si le jeu ne la donne pas
R.CELL = 0.5            -- m : case de la carte
R.KEEP_FIXED = 120000   -- ms : objet fixe gardé
R.KEEP_VEH = 2000       -- ms : engin gardé (il bouge)
R.KEEP_DIST = 40        -- m : plus loin du centre = oublié
R.MAX_CELLS = 3000      -- cases au plus (les plus vieilles oubliées)
R.LOG_MS = 1000         -- ms entre deux lignes du journal
R.DRAW_MAX = 400        -- cases dessinées au plus en débogage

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
    self.radarHitD, self.radarHitKind = distance, kind
    self.radarHitName = o ~= nil and o.getName ~= nil and tostring(safe(o.getName, o) or "?") or tostring(safe(getName, id) or "?")
    return true
end

function GM:radarRay(x, y, z, dx, dz, len)
    self.radarHitD, self.radarHitKind, self.radarHitName = nil, nil, nil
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
    if now - (self.radarAt or -1e9) < R.MS then
        return
    end
    self.radarAt = now
    self.radarOwn = v.getRootVehicle ~= nil and safe(v.getRootVehicle, v) or v
    self.radarMask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0)
        + (CollisionFlag.BUILDING or 0) + (CollisionFlag.VEHICLE or 0) + (CollisionFlag.DYNAMIC_OBJECT or 0)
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
                if c == nil or c.kind ~= kind and kind == "engin" then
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
            end
        end
        reach[k] = { d = best or R.RANGE, x = cx, z = cz, t = now }
    end
    self.radarNext = (k0 + per) % NDIR
    -- oubli
    local n = 0
    for key, c in pairs(cells) do
        local keep = c.kind == "engin" and R.KEEP_VEH or R.KEEP_FIXED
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
        local nf, ne, bd, bc = 0, 0, nil, nil
        for _, c in pairs(cells) do
            if c.kind == "engin" then ne = ne + 1 else nf = nf + 1 end
            local d = sqrt((c.x - cx) ^ 2 + (c.z - cz) ^ 2)
            if bd == nil or d < bd then
                bd, bc = d, c
            end
        end
        local name = tostring(v.getName ~= nil and safe(v.getName, v) or "?")
        local hx, _, hz = localDirectionToWorld(root, 0, 0, 1)
        print(string.format("[FP-Capteur] %s : radar %d m (%d hauteurs %.1f-%.1f m, %d rayons/lecture) : %d cases fixes, %d engins%s",
            name, R.RANGE, #ys, ys[1], ys[#ys], per * #ys, nf, ne,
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
        local r, g = 1, c.kind == "engin" and 0.5 or 0
        drawDebugLine(c.x, gy + c.lo, c.z, r, g, 0, c.x, gy + c.hi + 0.1, c.z, r, g, 0)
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
    if r == nil or now - r.t > R.TURN_MS + 1000 then
        return false
    end
    local d = sqrt((x - r.x) ^ 2 + (z - r.z) ^ 2)
    return d <= r.d + R.CELL
end

-- objets de la carte dans la boîte de centre (cx, cz), cap (hx, hz) unitaire, demi-longueur hl, demi-largeur hw, entre
-- yLo et yHi m au-dessus du sol (nil = toute hauteur). Renvoie libre (true / false), la case qui gêne la plus proche
-- du centre, et « regardé » (true si les coins et le centre de la boîte sont dans ce que le radar a vu)
function GM:radarBox(cx, cz, hx, hz, hl, hw, yLo, yHi, kinds)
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

-- tous les objets à moins de radius m de (x, z) : liste { x, z, lo, hi, kind, name, d } triée du plus proche
function GM:radarAround(x, z, radius)
    local out = {}
    for _, c in pairs(self.radarCells or {}) do
        local d = sqrt((c.x - x) ^ 2 + (c.z - z) ^ 2)
        if d <= radius then
            out[#out + 1] = { x = c.x, z = c.z, lo = c.lo, hi = c.hi, kind = c.kind, name = c.name, d = d }
        end
    end
    table.sort(out, function(a, b) return a.d < b.d end)
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement : à chaque image de conduite au champ
-- ------------------------------------------------------------------------------------------------------------
local baseDrive = GM.drive
if baseDrive ~= nil then
    function GM:drive(dt, ...)
        local ok, err = pcall(self.radarUpdate, self)
        if not ok and not self.radarErrLogged then
            self.radarErrLogged = true
            print(string.format("[FP-Capteur] radar : erreur (%s)", tostring(err)))
        end
        return baseDrive(self, dt, ...)
    end
end

return R
