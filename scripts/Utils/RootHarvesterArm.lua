-- ============================================================================================================
-- FarmPilot : RootHarvesterArm.lua
-- Arracheuses : le bras de vidage se met à la hauteur qui laisse passer la benne (22/12).
--
-- D'où ça vient (22/12, 1.7.8.3, champ 56, Varitron 470, benne à rehausse) : la benne arrive par derrière le long de
-- la machine arrêtée ; le bout du bras est plus bas que le haut de la benne : l'attelage accroche le bras et pousse
-- la machine (relevé de 18h49 : 4,6 m vers l'avant et 7° en 4,5 s ; même scène à 19h13).
-- Sur ces machines le bras n'a qu'une position « sortie », mais sa hauteur se règle : ses éléments sont des outils
-- mobiles du jeu (spec_cylindered.movingTools), que la goulotte suit (Pipe:onMovingToolChanged).
--
-- Règle (arracheuses seulement, machine dépliée et bras sorti) :
-- - la benne appelée arrive à moins de NEAR : la machine mesure l'attelage de la benne par des rayons vers le bas
--   (le plus haut de tout l'attelage ; le plus haut de la bande qui passera sous le bras, du côté de la machine,
--   relevée tous les BIN le long de chaque élément), et le dessous de son bras par des rayons vers le haut ;
-- - benne en approche : le bras monte jusqu'à passer MARGIN au-dessus du plus haut de l'attelage ; il ne monte que de
--   ce qu'il faut, et ne bouge pas s'il est déjà assez haut ;
-- - benne arrêtée le long de la machine, sous le bras : le bras redescend en position de vidage, PLACE_MARGIN au-dessus
--   de ce que l'attelage a de plus haut à PLACE_WINDOW devant et derrière le bout du bras (et de ce que des rayons
--   trouvent sous lui à ce moment), jamais plus bas que là où il était avant. Levé, le bras est aussi plus court en
--   travers : tenu à MARGIN au-dessus de la ridelle, son bout restait 49 cm avant la caisse (23/12) ;
-- - benne en place qui bouge : une partie plus haute de l'attelage qui vient vers le bras le fait remonter avant
--   qu'elle y soit ; benne qui repart (plus vite que LEAVE_SPEED) : le bras remonte au-dessus de tout l'attelage ;
--   dans les deux cas la benne attend sur place tant que le bras monte (ADRootArm.clearFor) ;
-- - benne repartie (plus loin que FAR, ou plus de benne, pendant GONE_MS) : le bras revient où il était ; il attend
--   tant qu'un véhicule est encore dessous ;
-- - tant que le bras n'est pas assez haut, la benne ne s'engage pas dessous (ADRootArm.clearFor, lu par
--   RootHarvesterLane.lua) ; bras en haut de sa course et encore trop bas pour la bande de la benne : la benne reste
--   derrière le bras, le journal dit de combien il manque (le bras levé à la main la libère).
-- Les éléments du bras sont trouvés sur la machine elle-même : outils mobiles en rotation placés entre le châssis et
-- le bout du bras, essayés sur toute leur course (hauteur du bout du bras lue, élément remis en place dans la même
-- image) ; seuls ceux qui lèvent le bout du bras d'au moins MIN_GAIN servent. Machine sans élément de ce genre : rien
-- n'est commandé, les mesures sont écrites au journal et la règle du passage reste.
-- Commande : Cylindered.setAbsoluteToolRotation du jeu ; sinon la même suite que le grappin du chargeur
-- (LoaderTask.lua : rotation, onMovingToolChanged, Cylindered.setDirty, raiseDirtyFlags).
-- Mesure de l'attelage : des lignes de rayons serrés (SCAN_FINE) en travers puis en long de chaque élément, pour
-- qu'une ridelle mince ne passe pas entre deux rayons ; SCAN_RAYS rayons par image, une fois par benne (gardée
-- SCAN_KEEP).
--
-- Enveloppe posée au chargement (aucune ligne dans les fichiers d'origine) : ADHarvestManager:update.
-- Chargé par register.lua après RootHarvester.lua.
-- ============================================================================================================

ADRootArm = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages / constantes
-- ------------------------------------------------------------------------------------------------------------
ADRootArm.NEAR = 60             -- m : benne appelée à moins : le bras est pris en main
ADRootArm.FAR = 75              -- m : benne à plus (ou plus de benne) pendant GONE_MS : le bras revient où il était
ADRootArm.GONE_MS = 4000
ADRootArm.MARGIN = 0.30         -- m voulus entre le dessous du bras et le haut de ce qui passe dessous
ADRootArm.PLACE_MARGIN = 0.08   -- m voulus, benne arrêtée à sa place : juste au-dessus de la ridelle
ADRootArm.GATE_CLEAR = 0.15     -- m : à partir de là la benne peut s'engager (le bras finit de monter)
ADRootArm.MIN_CLEAR = 0.03      -- m : bras en haut de sa course, moins que ça au-dessus de la bande : pas de passage
ADRootArm.DEADBAND = 0.02       -- m
ADRootArm.LOWER_BAND = 0.06     -- m au-dessus de la hauteur voulue avant de redescendre (benne en place)
ADRootArm.MIN_GAIN = 0.15       -- m : un élément qui lève le bout du bras d'au moins ça règle la hauteur
ADRootArm.PROBES = 8            -- positions essayées sur la course d'un élément
ADRootArm.SLOWEST = 8000        -- ms : course entière d'un élément au plus lent
ADRootArm.FASTEST = 1500        -- ms : au plus vite
ADRootArm.UNDER_INTERVAL = 500  -- ms entre deux mesures du dessous du bras et de ce qui est sous lui
ADRootArm.RESTORE_INTERVAL = 200 -- ms : les mêmes mesures pendant que le bras revient où il était
ADRootArm.RAY_TOP = 6.5         -- m au-dessus du sol : départ des rayons vers le bas
ADRootArm.RAY_FLOOR = 0.25      -- m au-dessus du sol : fin des rayons vers le bas, départ des rayons vers le haut
ADRootArm.RAY_UP = 8            -- m : longueur des rayons vers le haut
ADRootArm.SCAN_FINE = 0.03      -- m entre deux rayons le long d'une ligne de mesure
ADRootArm.SCAN_ROWS = 0.4       -- m entre deux lignes en travers de l'attelage
ADRootArm.SCAN_COLS = 0.25      -- m entre deux lignes en long
ADRootArm.SCAN_EXTRA = 0.1      -- m mesurés au-delà de la taille donnée par le jeu
ADRootArm.SCAN_RAYS = 400       -- rayons de mesure de l'attelage par image, au plus
ADRootArm.SCAN_KEEP = 300000    -- ms : mesure d'un attelage gardée (même attelage, même bord de caisse)
ADRootArm.EDGE_WAIT = 2000      -- ms : attente du bord de caisse mesuré par RootHarvesterLane.lua avant de mesurer
ADRootArm.EDGE_CHANGE = 0.05    -- m : bord de caisse changé d'autant : nouvelle mesure
ADRootArm.BELOW_IN = 0.9        -- m vers la machine depuis le bout du bras : partie du bras dont le dessous compte
ADRootArm.BELOW_OUT = 0.4       -- m au-delà du bout du bras
ADRootArm.LIVE_ROWS = { -0.5, 0, 0.5 } -- m le long de la machine, autour du bout du bras : lignes sous le bras
ADRootArm.LIVE_ALONG = 0.7      -- m de part et d'autre du bout du bras : lignes en long sous le bras
ADRootArm.LIVE_BEYOND = 0.4     -- m au-delà du bout du bras
ADRootArm.LIVE_NEAR = 3         -- m : attelage à moins du bout du bras : ce qui est sous le bras est mesuré
ADRootArm.STRIP_WIDE = 0.45     -- m : écart de conduite compté autour de la voie pour la bande sous le bras
ADRootArm.STRIP_SURE = 0.10     -- m : la bande qui passe sous le bras même sans écart de conduite
ADRootArm.INSIDE = 0.10         -- m : bout du bras dans la caisse (ADRootLane.INSIDE quand il est chargé)
ADRootArm.DEFAULT_EDGE = 1.10   -- m : bord de caisse à cette distance de l'axe de la remorque quand il n'est pas mesuré
ADRootArm.DEFAULT_BELOW = 0.45  -- m entre le bout du bras et son dessous quand les rayons ne touchent pas le bras
-- [FP-DEBUT benne-bout-reel-du-bras]
ADRootArm.END_MAX = 1.0         -- m du point de vidage du jeu vers la machine : le bout réel du bras est cherché jusque-là
ADRootArm.END_BEYOND = 0.6      -- m au-delà du point de vidage : bras qui va jusque-là = le point de vidage est son bout
ADRootArm.END_MIN = 0.15        -- m : écart plus petit : le point de vidage est compté comme le bout du bras
ADRootArm.END_ALONG = 0.6       -- m de part et d'autre du point de vidage, le long de la machine
ADRootArm.END_LOW = 0.8         -- m sous le point de vidage : le corps de la machine, plus bas, n'est pas compté
ADRootArm.END_HIGH = 0.6        -- m au-dessus
ADRootArm.END_SLAB = 0.08       -- m : tranche du bout du bras où sa hauteur est lue
ADRootArm.END_WAIT = 500        -- ms entre deux mesures
ADRootArm.END_SAME = 0.03       -- m : deux mesures de suite aussi proches : le bout est gardé pour la partie
ADRootArm.END_TRIES = 20        -- mesures sans rien trouver, au plus
ADRootArm.END_LESS = 0.10       -- m : bras trop bas pour cette benne même en haut de sa course : sa place s'écarte d'autant
-- [FP-FIN benne-bout-reel-du-bras]
ADRootArm.DEFAULT_TOP = 4.0     -- m : haut de l'attelage quand rien ne le donne
ADRootArm.PLACE_STOP_MS = 1500  -- ms à l'arrêt sous le bras : benne en place
ADRootArm.STOP_SPEED = 0.0002   -- m/ms
ADRootArm.PARALLEL = 0.985      -- cosinus : attelage parallèle à la machine (10°)
ADRootArm.BIN = 0.5             -- m : pas du relevé de la bande sous le bras, le long de chaque élément de l'attelage
ADRootArm.PLACE_WINDOW = 1.5    -- m devant et derrière le bout du bras : ce qui règle sa hauteur, benne en place
ADRootArm.WINDOW_REACT = 0.5    -- s : cette fenêtre s'allonge avec la vitesse de la benne (réaction, puis freinage)
ADRootArm.WINDOW_BRAKE = 2.5    -- m/s²
ADRootArm.END_SKIP = 1.0        -- m aux deux bouts d'une remorque (paroi avant, porte) : pas sous le bras au vidage
ADRootArm.LEAVE_SPEED = 0.0007  -- m/ms : benne en place qui roule plus vite : elle repart, le bras remonte d'abord
ADRootArm.LOG_SETTLE = 700      -- ms : un état du bras tenu aussi longtemps est écrit au journal
ADRootArm.LOG_WAIT = 15000      -- ms entre deux lignes « trop bas »

local function log(fmt, ...)
    print(string.format("[FarmPilot Arracheuse] " .. fmt, ...))
end

local function vehicleName(vehicle)
    if vehicle ~= nil and vehicle.getName ~= nil then
        local ok, name = pcall(vehicle.getName, vehicle)
        if ok and name ~= nil then
            return tostring(name)
        end
    end
    return "?"
end

local function now()
    return g_time or 0
end

local function terrainAt(x, z)
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

local function rootNodeOf(vehicle)
    return vehicle.rootNode or (vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node) or nil
end

local function vehicleMask()
    return CollisionFlag ~= nil and CollisionFlag.VEHICLE or 4294967295
end

local function maxOf(a, b)
    if a == nil then
        return b
    elseif b == nil then
        return a
    end
    return math.max(a, b)
end

local function meters(value)
    return value ~= nil and string.format("%.2f", value) or "?"
end

-- ------------------------------------------------------------------------------------------------------------
-- Rayons (aussi pour RootHarvesterLane.lua)
-- ------------------------------------------------------------------------------------------------------------
ADRootArm.ray = { tags = {} }

function ADRootArm.ray:onHit(actorId, x, y, z, distance, nx, ny, nz, subShapeIndex, shapeId)
    if actorId ~= nil and actorId ~= 0 then
        local ok, tag = true, nil
        if self.want ~= nil then
            ok, tag = self.want(actorId, shapeId)
        end
        if ok then
            if self.best == nil or distance < self.best then
                self.best, self.bx, self.by, self.bz = distance, x, y, z
            end
            if tag ~= nil then
                local tags = self.tags
                if tags[tag] == nil or distance < tags[tag] then
                    tags[tag] = distance
                end
            end
        end
    end
    return true
end

-- le plus proche des objets touchés que want(actorId, shapeId) accepte : distance, x, y, z ; nil si aucun.
-- want peut rendre un repère en plus : ADRootArm.ray.tags[repère] = distance du plus proche de ce repère
function ADRootArm.cast(x, y, z, dx, dy, dz, length, mask, want)
    local ray = ADRootArm.ray
    ray.best, ray.want = nil, want
    for tag in pairs(ray.tags) do
        ray.tags[tag] = nil
    end
    if raycastAll == nil then
        return nil
    end
    raycastAll(x, y, z, dx, dy, dz, length, "onHit", ray, mask)
    ray.want = nil
    return ray.best, ray.bx, ray.by, ray.bz
end

-- objet du jeu (véhicule...) auquel appartient ce qu'un rayon a touché
function ADRootArm.ownerOf(id)
    local node = id
    for _ = 1, 4 do
        if node == nil or node == 0 then
            return nil
        end
        local object = g_currentMission:getNodeObject(node)
        if object ~= nil then
            return object
        end
        node = getParent(node)
    end
    return nil
end

local function rootOf(vehicle)
    if vehicle ~= nil and vehicle.getRootVehicle ~= nil then
        local ok, root = pcall(vehicle.getRootVehicle, vehicle)
        if ok and root ~= nil then
            return root
        end
    end
    return vehicle
end

-- ------------------------------------------------------------------------------------------------------------
-- Éléments du bras qui règlent sa hauteur
-- ------------------------------------------------------------------------------------------------------------
-- angle d'un élément sur son axe, et ses trois angles
local function axisValue(node, axis)
    local rx, ry, rz = getRotation(node)
    if axis == 1 then
        return rx, rx, ry, rz
    elseif axis == 2 then
        return ry, rx, ry, rz
    end
    return rz, rx, ry, rz
end

local function setAxis(node, axis, value, rx, ry, rz)
    if axis == 1 then
        setRotation(node, value, ry, rz)
    elseif axis == 2 then
        setRotation(node, rx, value, rz)
    else
        setRotation(node, rx, ry, value)
    end
end

-- rend la liste des éléments (le plus efficace d'abord) et le texte de ce qui a été trouvé
function ADRootArm.findTools(combine)
    local tools, notes = {}, {}
    local tip = AutoDrive.getDischargeNode(combine)
    local base = AutoDrive.getPipeRoot(combine)
    local spec = combine.spec_cylindered
    if tip == nil or base == nil or spec == nil or spec.movingTools == nil then
        return tools, "aucun outil mobile sur la machine"
    end
    local above = {}
    local node, count = tip, 0
    while node ~= nil and node ~= 0 and count < 100 do
        above[node] = count + 1 -- rang depuis le bout du bras
        node = getParent(node)
        count = count + 1
    end
    local outside = 0
    for _, t in pairs(spec.movingTools) do
        if t.node ~= nil and above[t.node] then
            local label = tostring(t.axis or "sans axe")
            if t.rotSpeed ~= nil and t.curRot ~= nil and t.rotMin ~= nil and t.rotMax ~= nil and t.rotMax > t.rotMin then
                local axis = t.rotationAxis or 1
                local cur, rx, ry, rz = axisValue(t.node, axis)
                local function tipAt(rot)
                    setAxis(t.node, axis, rot, rx, ry, rz)
                    local _, y = localToLocal(tip, base, 0, 0, 0)
                    return y
                end
                local hCur = tipAt(cur)
                local up, hUp, hLow = cur, hCur, hCur
                local range = t.rotMax - t.rotMin
                local steepest, last = 0, nil
                for i = 0, ADRootArm.PROBES do
                    local rot = t.rotMin + range * i / ADRootArm.PROBES
                    local h = tipAt(rot)
                    if h > hUp + 0.0001 then
                        up, hUp = rot, h
                    end
                    if h < hLow then
                        hLow = h
                    end
                    if last ~= nil then
                        steepest = math.max(steepest, math.abs(h - last))
                    end
                    last = h
                end
                setRotation(t.node, rx, ry, rz)
                local span = hUp - hLow
                if span >= ADRootArm.MIN_GAIN then
                    local speed = math.min(math.max(math.abs(t.rotSpeed), range / ADRootArm.SLOWEST), range / ADRootArm.FASTEST)
                    -- gain : m de hauteur du bout du bras par radian, au plus fort de la course (avec de la marge)
                    local gain = math.max(0.2, steepest / (range / ADRootArm.PROBES) * 1.3)
                    tools[#tools + 1] = { t = t, axis = axis, orig = cur, up = up, speed = speed, span = span, gain = gain, label = label, depth = above[t.node] }
                    notes[#notes + 1] = string.format("%s lève le bout du bras de %.2f m (à %.0f°, course %.0f° à %.0f°, le plus haut à %.0f°, encore %.2f m possibles)",
                        label, span, math.deg(cur), math.deg(t.rotMin), math.deg(t.rotMax), math.deg(up), hUp - hCur)
                else
                    notes[#notes + 1] = string.format("%s ne règle pas la hauteur (%.2f m)", label, span)
                end
            elseif t.transSpeed ~= nil then
                notes[#notes + 1] = label .. " en translation, pas commandé"
            elseif t.animName ~= nil or t.animSpeed ~= nil then
                notes[#notes + 1] = label .. " en animation, pas commandé"
            else
                notes[#notes + 1] = label .. " sans course lisible, pas commandé"
            end
        else
            outside = outside + 1
        end
    end
    table.sort(tools, function(a, b) return a.span > b.span end)
    if #notes == 0 then
        notes[1] = "aucun élément réglable entre le châssis et le bout du bras"
    end
    return tools, string.format("%s ; %d autre(s) outil(s) mobile(s) ailleurs sur la machine", table.concat(notes, " ; "), outside)
end

-- ------------------------------------------------------------------------------------------------------------
-- Commande d'un élément
-- ------------------------------------------------------------------------------------------------------------
function ADRootArm.setRotation(combine, t, axis, rot, dt)
    if not ADRootArm.plainOnly and Cylindered ~= nil and Cylindered.setAbsoluteToolRotation ~= nil then
        local ok, err = pcall(Cylindered.setAbsoluteToolRotation, combine, t, rot)
        if ok then
            return
        end
        ADRootArm.plainOnly = true
        log("commande du bras par la fonction du jeu impossible (%s) : commande directe, comme le grappin du chargeur", tostring(err))
    end
    local rx, ry, rz = getRotation(t.node)
    t.curRot[1], t.curRot[2], t.curRot[3] = rx, ry, rz
    t.curRot[axis] = math.min(math.max(rot, t.rotMin), t.rotMax)
    setRotation(t.node, t.curRot[1], t.curRot[2], t.curRot[3])
    pcall(SpecializationUtil.raiseEvent, combine, "onMovingToolChanged", t, math.abs(t.rotSpeed or 0), dt)
    if Cylindered ~= nil and Cylindered.setDirty ~= nil then
        pcall(Cylindered.setDirty, combine, t)
    end
    if combine.raiseDirtyFlags ~= nil and combine.spec_cylindered ~= nil then
        if t.dirtyFlag ~= nil then
            combine:raiseDirtyFlags(t.dirtyFlag)
        end
        combine:raiseDirtyFlags(combine.spec_cylindered.cylinderedDirtyFlag)
    end
end

-- un élément vers target, à sa vitesse, de reach radians au plus : true s'il a bougé ; false, true si le jeu le
-- tient bloqué
function ADRootArm.stepTool(combine, tool, target, dt, reach)
    local t = tool.t
    local cur = axisValue(t.node, tool.axis)
    local diff = target - cur
    if math.abs(diff) < 0.0005 then
        return false
    end
    if combine.getIsMovingToolActive ~= nil then
        local ok, active = pcall(combine.getIsMovingToolActive, combine, t)
        if ok and active == false then
            return false, true
        end
    end
    local step = tool.speed * dt
    if reach ~= nil and reach < step then
        step = reach
    end
    local rot = target
    if math.abs(diff) > step then
        rot = cur + (diff > 0 and step or -step)
    end
    ADRootArm.setRotation(combine, t, tool.axis, rot, dt)
    return true
end

-- monte de missing m : le premier élément qui n'est pas au plus haut ; rend bougé, plus rien à monter
function ADRootArm.raise(combine, st, dt, missing)
    local frozen = false
    for _, tool in ipairs(st.tools) do
        local moved, held = ADRootArm.stepTool(combine, tool, tool.up, dt, missing ~= nil and missing / tool.gain or nil)
        if moved then
            return true, false
        end
        frozen = frozen or held == true
    end
    st.frozen = frozen
    return false, true
end

-- redescend de excess m (nil : jusqu'à la position d'avant) : le dernier élément monté d'abord ; rend bougé
function ADRootArm.lower(combine, st, dt, excess)
    for i = #st.tools, 1, -1 do
        local tool = st.tools[i]
        if ADRootArm.stepTool(combine, tool, tool.orig, dt, excess ~= nil and excess / tool.gain or nil) then
            return true
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Mesures autour du bras
-- ------------------------------------------------------------------------------------------------------------
-- hauteur du bout du bras au-dessus du sol
function ADRootArm.tipHeight(combine)
    local x, y, z = getWorldTranslation(AutoDrive.getDischargeNode(combine))
    return y - terrainAt(x, z), x, y, z
end

-- [FP-DEBUT benne-bout-reel-du-bras]
-- Bout réel du bras. D'où ça vient (24/12, 1.8.0.6, Ventor 4150, vidage de 21:53) : le jeu fait tomber la récolte au
-- point de vidage (AutoDrive.getDischargeNode), et la place de la benne se réglait sur lui. Sur la Ventor il est dans
-- le vide, à 5,83 m de l'axe, alors que le bras s'arrête à 5,12 m (mesuré sur ses collisions, VehicleSense.lua) : la
-- caisse, à 5,70 m, restait 58 cm après la buse. Sur la Varitron le bras (5,04 m) va plus loin que le point de vidage
-- (4,78 m) : rien ne change.
-- Le bout est cherché sur les collisions de la machine, du point de vidage vers elle, à la hauteur du bras ; il est
-- gardé dans le repère du point de vidage (les deux bougent avec le dernier élément du bras) : juste dans toutes les
-- positions du bras, essayées ou réelles.
local function ownMask()
    return (CollisionFlag.VEHICLE or 0) + (CollisionFlag.DYNAMIC_OBJECT or 0)
end

ADRootArm.touch = {}
function ADRootArm.touch:onArm(id)
    local node = id
    for _ = 1, 12 do
        if node == nil or node == 0 then
            return true
        end
        local object = g_currentMission:getNodeObject(node)
        if object ~= nil then
            if object ~= self.combine and rootOf(object) ~= self.root then
                return true
            end
            local game = FieldWorkTaskGame
            if game ~= nil and game.isTriggerNode ~= nil and game.isTriggerNode(id) == true then
                return true
            end
            self.found = true
            return false
        end
        node = getParent(node)
    end
    return true
end

-- la machine a-t-elle quelque chose entre a0 et a1 m de son axe (côté side), y0 et y1, z0 et z1 (repère de root) ?
function ADRootArm.armIn(combine, root, side, a0, a1, y0, y1, z0, z1)
    local r = ADRootArm.touch
    r.combine, r.root, r.found = combine, rootOf(combine), false
    local x, y, z = localToWorld(root, side * (a0 + a1) / 2, (y0 + y1) / 2, (z0 + z1) / 2)
    local rx, ry, rz = getWorldRotation(root)
    overlapBox(x, y, z, rx, ry, rz, (a1 - a0) / 2, (y1 - y0) / 2, (z1 - z0) / 2, "onArm", r, ownMask(), true, true, true, true)
    r.combine, r.root = nil, nil
    return r.found
end

-- une mesure : de combien le bras s'arrête avant le point de vidage, et la hauteur de son bout ; nil : rien trouvé
function ADRootArm.readEnd(combine, root, side, a, y, z)
    local y0, y1, z0, z1 = y - ADRootArm.END_LOW, y + ADRootArm.END_HIGH, z - ADRootArm.END_ALONG, z + ADRootArm.END_ALONG
    if ADRootArm.armIn(combine, root, side, a, a + ADRootArm.END_BEYOND, y0, y1, z0, z1) then
        return 0, y
    end
    local free, hit = 0, ADRootArm.END_MAX
    if not ADRootArm.armIn(combine, root, side, a - hit, a, y0, y1, z0, z1) then
        return nil
    end
    for _ = 1, 8 do
        local mid = (free + hit) / 2
        if ADRootArm.armIn(combine, root, side, a - mid, a, y0, y1, z0, z1) then
            hit = mid
        else
            free = mid
        end
    end
    -- hauteur du bout : du bas au haut de ce qui est dans sa première tranche
    local from, to = a - hit - ADRootArm.END_SLAB, a
    local low, some = y0, y1
    for _ = 1, 7 do
        local mid = (low + some) / 2
        if ADRootArm.armIn(combine, root, side, from, to, y0, mid, z0, z1) then
            some = mid
        else
            low = mid
        end
    end
    local high, any = y1, y0
    for _ = 1, 7 do
        local mid = (high + any) / 2
        if ADRootArm.armIn(combine, root, side, from, to, mid, y1, z0, z1) then
            any = mid
        else
            high = mid
        end
    end
    return hit, (some + any) / 2
end

-- machine dépliée, bras sorti, benne appelée : mesuré jusqu'à deux réponses pareilles, puis gardé
function ADRootArm.findEnd(combine, t)
    local ad = combine.ad
    local tip, root = AutoDrive.getDischargeNode(combine), AutoDrive.getPipeRoot(combine)
    if tip == nil or root == nil or overlapBox == nil or CollisionFlag == nil or getWorldRotation == nil then
        return
    end
    local e = ad.fpArmEnd
    if e == nil or e.tip ~= tip then
        e = { tip = tip, tries = 0 }
        ad.fpArmEnd = e
    end
    if e.done or e.tries >= ADRootArm.END_TRIES or (e.t ~= nil and t >= e.t and t - e.t < ADRootArm.END_WAIT) then
        return
    end
    e.t = t
    local wx, wy, wz = getWorldTranslation(tip)
    local x, y, z = worldToLocal(root, wx, wy, wz)
    local side, a = x >= 0 and 1 or -1, math.abs(x)
    if a < ADRootArm.END_MAX + 1 then
        return -- bras dans l'axe : pas encore sorti
    end
    local back, height = ADRootArm.readEnd(combine, root, side, a, y, z)
    if back == nil then
        e.tries, e.ex = e.tries + 1, nil
        if e.tries >= ADRootArm.END_TRIES then
            log("%s : bout réel du bras pas trouvé à moins de %.1f m du point de vidage : la benne se place d'après le point de vidage du jeu",
                vehicleName(combine), ADRootArm.END_MAX)
        end
        return
    end
    local px, py, pz = localToWorld(root, side * (a - back), height, z)
    local ex, ey, ez = worldToLocal(tip, px, py, pz)
    if e.ex ~= nil and math.abs(ex - e.ex) <= ADRootArm.END_SAME and math.abs(ey - e.ey) <= ADRootArm.END_SAME and math.abs(ez - e.ez) <= ADRootArm.END_SAME then
        e.done, e.back = true, back
        log("%s : bras mesuré jusqu'à son bout réel : %s%.2f m de l'axe de la machine, point de vidage du jeu à %.2f m : %s", vehicleName(combine),
            back <= 0 and "au moins " or "", a - back, a,
            back < ADRootArm.END_MIN and "la benne se place d'après le point de vidage" or string.format("la buse s'arrête %.0f cm avant, la benne se place d'après elle", back * 100))
    end
    e.ex, e.ey, e.ez = ex, ey, ez
end

-- m entre le point de vidage du jeu et le bout réel du bras, en travers de la machine, bras tel qu'il est ; 0 : le même
function ADRootArm.endBack(combine)
    local e = combine.ad ~= nil and combine.ad.fpArmEnd or nil
    if e == nil or not e.done or e.back < ADRootArm.END_MIN or e.tip ~= AutoDrive.getDischargeNode(combine) then
        return 0
    end
    local root = AutoDrive.getPipeRoot(combine)
    local tx = localToLocal(e.tip, root, 0, 0, 0)
    local ex = localToLocal(e.tip, root, e.ex, e.ey, e.ez)
    return math.max(0, math.min(ADRootArm.END_MAX, tx >= 0 and tx - ex or ex - tx) - (e.less or 0))
end

-- Près de la machine le bras est plus bas : en haut de sa course et encore trop bas pour cette benne, elle ne pourrait pas
-- s'engager. Sa place s'écarte alors de END_LESS à la fois, au plus jusqu'au point de vidage du jeu (la place d'avant)
function ADRootArm.giveRoom(combine, st)
    if st.phase ~= "arrive" or st.leaving or ADRootArm.endBack(combine) <= 0 then
        return false
    end
    local e = combine.ad.fpArmEnd
    e.less = (e.less or 0) + ADRootArm.END_LESS
    st.tUnder = nil -- dessous du bras relu tout de suite, à la nouvelle place
    return true
end
-- [FP-FIN benne-bout-reel-du-bras]

-- De combien le bras descend, du bout vers la machine, sur ses BELOW_IN premiers mètres : d'après les axes de ses
-- éléments, lus sur les noeuds. Sert entre deux mesures par rayons, et pour une position seulement essayée (que les
-- rayons ne voient pas) : dessous du bras = bout du bras - (st.b0 + drop), st.b0 recalé à chaque mesure.
function ADRootArm.drop(combine, st)
    local base = AutoDrive.getPipeRoot(combine)
    local tx, ty = localToLocal(AutoDrive.getDischargeNode(combine), base, 0, 0, 0)
    local out = tx >= 0 and 1 or -1
    local drop = 0
    local ps, py = 0, ty -- point d'avant : distance vers la machine depuis le bout du bras, hauteur
    local far = ADRootArm.BELOW_IN + ADRootArm.endBack(combine) -- [FP benne-bout-reel-du-bras] depuis le bout réel
    for _, tool in ipairs(st.chain) do
        local x, y = localToLocal(tool.t.node, base, 0, 0, 0)
        local s = (tx - x) * out
        if s > ps then
            if s >= far then
                drop = math.max(drop, ty - (py + (y - py) * (far - ps) / (s - ps)))
                break
            end
            drop = math.max(drop, ty - y)
            ps, py = s, y
        end
    end
    return drop
end

-- dessous du bras, au-dessus du sol
function ADRootArm.underNow(combine, st)
    return ADRootArm.tipHeight(combine) - (st.b0 + ADRootArm.drop(combine, st))
end

-- dessous du bras autour de son bout : st.below = du bout du bras à son point le plus bas
function ADRootArm.measureBelow(combine, st)
    local root = AutoDrive.getPipeRoot(combine)
    local tipH, tx, ty, tz = ADRootArm.tipHeight(combine)
    local lx, ly, lz = worldToLocal(root, tx, ty, tz)
    local out = lx >= 0 and 1 or -1
    local combineRoot = rootOf(combine)
    local function want(actorId)
        local owner = ADRootArm.ownerOf(actorId)
        return owner ~= nil and (owner == combine or rootOf(owner) == combineRoot)
    end
    local mask = vehicleMask()
    local low = nil
    -- de BELOW_IN vers la machine (la ridelle d'une benne décalée de STRIP_WIDE reste dans cette partie) à BELOW_OUT
    -- au-delà du bout
    local first, last = -math.floor((ADRootArm.BELOW_IN + ADRootArm.endBack(combine)) / 0.1 + 0.5), math.floor(ADRootArm.BELOW_OUT / 0.1 + 0.5) -- [FP benne-bout-reel-du-bras]
    for i = first, last do
        for k = -2, 2 do
            local wx, _, wz = localToWorld(root, lx + out * i * 0.1, ly, lz + k * 0.25)
            local d = ADRootArm.cast(wx, terrainAt(wx, wz) + ADRootArm.RAY_FLOOR, wz, 0, 1, 0, ADRootArm.RAY_UP, mask, want)
            if d ~= nil then
                local h = ADRootArm.RAY_FLOOR + d
                if low == nil or h < low then
                    low = h
                end
            end
        end
    end
    local drop = ADRootArm.drop(combine, st)
    if low ~= nil then
        st.below = math.max(0, tipH - low)
        st.underSeen = true
        st.b0 = st.below - drop
    elseif not st.underSeen then
        st.b0 = ADRootArm.DEFAULT_BELOW -- les rayons ne touchent pas le bras : épaisseur comptée sous son axe
        st.below = st.b0 + drop
    end
end

-- ce qu'il y a sous le bras, du flanc de la machine jusqu'au-delà du bout : st.liveTop = le plus haut d'un autre
-- véhicule (nil : rien). Lignes de rayons serrés en travers, et deux en long pour une paroi en travers.
function ADRootArm.measureLive(combine, st)
    local root = AutoDrive.getPipeRoot(combine)
    local _, tx, ty, tz = ADRootArm.tipHeight(combine)
    local lx, ly, lz = worldToLocal(root, tx, ty, tz)
    local out = lx >= 0 and 1 or -1
    local combineRoot = rootOf(combine)
    local function other(actorId)
        local owner = ADRootArm.ownerOf(actorId)
        return owner ~= nil and owner ~= combine and rootOf(owner) ~= combineRoot
    end
    local mask, top, floor = vehicleMask(), ADRootArm.RAY_TOP, ADRootArm.RAY_FLOOR
    local high = nil
    local function down(a, k) -- a : m de l'axe de la machine ; k : m le long de la machine depuis le bout du bras
        local wx, _, wz = localToWorld(root, out * a, ly, lz + k)
        local d = ADRootArm.cast(wx, terrainAt(wx, wz) + top, wz, 0, -1, 0, top - floor, mask, other)
        if d ~= nil and (high == nil or top - d > high) then
            high = top - d
        end
    end
    local reach = math.abs(lx) + ADRootArm.LIVE_BEYOND
    local from = math.min(math.max(((combine.size ~= nil and combine.size.width) or 3) / 2 - 0.3, 0.5), reach)
    for _, k in ipairs(ADRootArm.LIVE_ROWS) do
        local a = from
        while a <= reach + 0.0001 do
            down(a, k)
            a = a + ADRootArm.SCAN_FINE
        end
    end
    for _, a in ipairs({ math.abs(lx) - ADRootArm.endBack(combine) - 0.6, math.abs(lx) + 0.3 }) do -- [FP benne-bout-reel-du-bras]
        local k = -ADRootArm.LIVE_ALONG
        while k <= ADRootArm.LIVE_ALONG + 0.0001 do
            down(a, k)
            k = k + ADRootArm.SCAN_FINE
        end
    end
    st.liveTop = high
end

-- le bout du bras est-il au-dessus d'un élément de l'attelage (à margin près) ; parallel : attelage parallèle à la
-- machine seulement
function ADRootArm.tipOverTrain(combine, st, margin, parallel)
    local _, tx, ty, tz = ADRootArm.tipHeight(combine)
    local base = AutoDrive.getPipeRoot(combine)
    local fx, _, fz = localDirectionToWorld(base, 0, 0, 1)
    for _, unit in ipairs(st.units) do
        local node = rootNodeOf(unit)
        local size = unit.size
        if node ~= nil and size ~= nil and (entityExists == nil or entityExists(node)) then
            local lx, _, lz = worldToLocal(node, tx, ty, tz)
            if math.abs(lx - (size.widthOffset or 0)) <= (size.width or 2.6) / 2 + margin
                and math.abs(lz - (size.lengthOffset or 0)) <= (size.length or 6) / 2 + (margin > 0.5 and margin or 0) then
                if not parallel then
                    return true
                end
                local ux, _, uz = localDirectionToWorld(node, 0, 0, 1)
                if math.abs(ux * fx + uz * fz) >= ADRootArm.PARALLEL then
                    return true
                end
            end
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Mesure de l'attelage de la benne
-- ------------------------------------------------------------------------------------------------------------
-- un élément de l'attelage : lignes en travers (pass 1) puis en long (pass 2)
local function newJob(unit)
    local node, size = rootNodeOf(unit), unit.size
    if node == nil or size == nil or (entityExists ~= nil and not entityExists(node)) then
        return nil
    end
    local job = {
        unit = unit, node = node, pass = 1,
        halfW = (size.width or 2.6) / 2 + ADRootArm.SCAN_EXTRA, halfL = (size.length or 6) / 2 + ADRootArm.SCAN_EXTRA,
        offX = size.widthOffset or 0, offZ = size.lengthOffset or 0,
    }
    job.line, job.at = -job.halfL, -job.halfW
    return job
end

-- budget rayons de plus ; scan.done quand tous les éléments sont mesurés. Chaque hauteur va au corps touché
-- (scan.by[corps]) et se range d'après sa place dans le repère de ce corps : la cabine du tracteur n'est pas comptée
-- à la remorque, attelage droit ou non.
function ADRootArm.scanRun(st, scan, budget)
    local mask, top, floor = vehicleMask(), ADRootArm.RAY_TOP, ADRootArm.RAY_FLOOR
    local set, root, owners = st.set, st.root, scan.owners
    local function want(actorId)
        local owner = owners[actorId]
        if owner == nil then
            owner = ADRootArm.ownerOf(actorId) or false
            if owner ~= false and not (set[owner] == true or rootOf(owner) == root) then
                owner = false
            end
            owners[actorId] = owner
        end
        return owner ~= false, actorId
    end
    local used = 0
    while used < budget do
        local job = scan.jobs[scan.i]
        if job == nil then
            scan.done = true
            break
        end
        local x, z = job.at, job.line
        if job.pass == 2 then
            x, z = job.line, job.at
        end
        local wx, _, wz = localToWorld(job.node, job.offX + x, 0, job.offZ + z)
        local ground = terrainAt(wx, wz)
        local d = ADRootArm.cast(wx, ground + top, wz, 0, -1, 0, top - floor, mask, want)
        used = used + 1
        if d ~= nil then
            for actor, distance in pairs(ADRootArm.ray.tags) do
                local rec = scan.by[actor]
                if rec == nil then
                    rec = { owner = owners[actor], bins = {} }
                    scan.by[actor] = rec
                end
                local h = top - distance
                local lx, _, lz = worldToLocal(actor, wx, ground + h, wz)
                local toMachine = st.m * lx -- > 0 : du côté de la machine
                rec.all = maxOf(rec.all, h)
                if toMachine >= scan.wideFrom then
                    rec.wide = maxOf(rec.wide, h)
                    local bin = math.floor(lz / ADRootArm.BIN)
                    rec.bins[bin] = maxOf(rec.bins[bin], h)
                end
                if toMachine >= scan.sureFrom then
                    rec.sure = maxOf(rec.sure, h)
                end
            end
        end
        local atEnd = job.pass == 1 and job.halfW or job.halfL
        job.at = job.at + ADRootArm.SCAN_FINE
        if job.at > atEnd + 0.0001 then
            job.at = -atEnd
            job.line = job.line + (job.pass == 1 and ADRootArm.SCAN_ROWS or ADRootArm.SCAN_COLS)
            if job.line > (job.pass == 1 and job.halfL or job.halfW) + 0.0001 then
                if job.pass == 1 then
                    job.pass, job.line, job.at = 2, -job.halfW, -job.halfL
                else
                    scan.i = scan.i + 1
                end
            end
        end
    end
    return used
end

-- mesure de l'attelage : attend le bord de caisse, reprend une mesure gardée, sinon mesure sur plusieurs images
function ADRootArm.scanStep(combine, st, t)
    local edge = st.root.ad ~= nil and st.root.ad.fpRootLaneEdge or nil
    if st.scan == nil then
        if st.hAll ~= nil and (edge == nil or math.abs(edge - st.edge) < ADRootArm.EDGE_CHANGE) then
            return
        end
        if edge == nil then
            if t >= st.t0 and t - st.t0 < ADRootArm.EDGE_WAIT then
                return
            end
            edge = ADRootArm.DEFAULT_EDGE
        end
        local names = {}
        for i, unit in ipairs(st.units) do
            names[i] = tostring(unit)
        end
        local key = string.format("%s %.2f %d", table.concat(names, " "), edge, st.m)
        local kept = st.root.fpArmScan
        if kept ~= nil and kept.key == key and t >= kept.t and t - kept.t < ADRootArm.SCAN_KEEP then
            st.edge, st.hAll, st.hWide, st.hSure, st.hPlace, st.solid, st.by = edge, kept.all, kept.wide, kept.sure, kept.place, kept.solid, kept.by
            log("%s : benne %s déjà mesurée il y a %.0f s : haut de l'attelage %.2f m, bande sous le bras %s m, remorque sous le bras au vidage %s m",
                vehicleName(combine), vehicleName(st.root), (t - kept.t) / 1000, st.hAll, meters(st.hWide), meters(st.hPlace))
            return
        end
        local inside = ADRootLane ~= nil and ADRootLane.INSIDE or ADRootArm.INSIDE
        st.scan = { edge = edge, key = key, jobs = {}, i = 1, rays = 0, t = t, by = {}, owners = {},
            wideFrom = edge - inside - ADRootArm.STRIP_WIDE, sureFrom = edge - inside - ADRootArm.STRIP_SURE }
        for _, unit in ipairs(st.units) do
            st.scan.jobs[#st.scan.jobs + 1] = newJob(unit)
        end
    end
    local scan = st.scan
    scan.rays = scan.rays + ADRootArm.scanRun(st, scan, ADRootArm.SCAN_RAYS)
    if not scan.done then
        return
    end
    st.scan = nil
    local all, wide, sure, place = nil, nil, nil, nil
    local byOwner = {}
    for _, rec in pairs(scan.by) do
        all, wide, sure = maxOf(all, rec.all), maxOf(wide, rec.wide), maxOf(sure, rec.sure)
        local sum = byOwner[rec.owner]
        if sum == nil then
            sum = {}
            byOwner[rec.owner] = sum
        end
        sum.all, sum.wide = maxOf(sum.all, rec.all), maxOf(sum.wide, rec.wide)
        if rec.owner ~= st.root then
            -- remorques : la bande sans ses deux bouts (paroi avant, porte), que le bras ne survole pas au vidage
            local first, last = nil, nil
            for bin in pairs(rec.bins) do
                if first == nil or bin < first then
                    first = bin
                end
                if last == nil or bin > last then
                    last = bin
                end
            end
            if first ~= nil then
                local skip = math.floor(ADRootArm.END_SKIP / ADRootArm.BIN + 0.5)
                if last - first < 2 * skip + 1 then
                    skip = 0
                end
                for bin = first + skip, last - skip do
                    place = maxOf(place, rec.bins[bin])
                end
            end
        end
    end
    local text = {}
    for _, unit in ipairs(st.units) do
        local sum = byOwner[unit]
        if sum ~= nil then
            text[#text + 1] = string.format("%s %s m (bande sous le bras %s m)", vehicleName(unit), meters(sum.all), meters(sum.wide))
            byOwner[unit] = nil
        end
    end
    for owner, sum in pairs(byOwner) do
        text[#text + 1] = string.format("%s %s m (bande sous le bras %s m)", vehicleName(owner), meters(sum.all), meters(sum.wide))
    end
    st.edge = scan.edge
    if all ~= nil then
        st.solid = true
        st.hAll, st.hWide, st.hSure, st.hPlace, st.by = all, wide, sure, place, scan.by
    else
        -- aucun rayon ne touche l'attelage : la taille donnée par le jeu, et la règle « trop bas » ne retient pas
        st.solid = false
        local h = FPPlanBorder ~= nil and FPPlanBorder.heightOf ~= nil and FPPlanBorder.heightOf(st.root) or nil
        st.hAll, st.hWide, st.hSure, st.hPlace, st.by = h or ADRootArm.DEFAULT_TOP, nil, nil, nil, {}
    end
    st.root.fpArmScan = { key = scan.key, t = t, all = st.hAll, wide = st.hWide, sure = st.hSure, place = st.hPlace, solid = st.solid, by = st.by }
    log("%s : benne %s mesurée (%d rayons en %.1f s) : haut de l'attelage %.2f m, bande sous le bras %s m, remorque sous le bras au vidage %s m (bord de caisse à %.2f m de l'axe)%s ; %s",
        vehicleName(combine), vehicleName(st.root), scan.rays, (t - scan.t) / 1000, st.hAll, meters(st.hWide), meters(st.hPlace), st.edge,
        st.solid and "" or " ; rayons sans réponse, taille du jeu", table.concat(text, ", "))
end

-- le plus haut de la bande de l'attelage à moins de window m du bout du bras, le long de chaque élément ; nil : rien
function ADRootArm.windowTop(combine, st, window)
    if st.by == nil then
        return nil
    end
    local _, tx, ty, tz = ADRootArm.tipHeight(combine)
    local top = nil
    for actor, rec in pairs(st.by) do
        if entityExists == nil or entityExists(actor) then
            local _, _, lz = worldToLocal(actor, tx, ty, tz)
            for bin = math.floor((lz - window) / ADRootArm.BIN), math.floor((lz + window) / ADRootArm.BIN) do
                top = maxOf(top, rec.bins[bin])
            end
        end
    end
    return top
end

-- haut de ce qui est sous le bras, benne en place : la bande de l'attelage autour du bout du bras (fenêtre plus
-- longue quand la benne roule : ce qui arrive sous le bras est compté avant d'y être), et ce que les rayons trouvent
-- sous le bras à ce moment si c'est plus haut
function ADRootArm.placeTop(combine, st)
    local speed = math.max(0, (st.root.lastSpeedReal or 0) * 1000)
    local window = ADRootArm.PLACE_WINDOW + speed * ADRootArm.WINDOW_REACT + speed * speed / (2 * ADRootArm.WINDOW_BRAKE)
    local top = ADRootArm.windowTop(combine, st, window) or st.hWide or st.hAll
    if st.liveTop ~= nil and st.liveTop > top then
        top = st.liveTop
    end
    return top
end

-- ------------------------------------------------------------------------------------------------------------
-- Prise en main, tenue, retour
-- ------------------------------------------------------------------------------------------------------------
function ADRootArm.newUnloader(combine, st, unloader, t)
    st.unloader = unloader
    st.root = rootOf(unloader)
    st.units = AutoDrive.getAllImplements(st.root, true) or { st.root }
    st.set = {}
    for _, unit in ipairs(st.units) do
        st.set[unit] = true
    end
    local side = ADRootHarvester.readTipSide(combine)
    st.m = (side == 0) and 1 or -side -- côté de l'attelage tourné vers la machine une fois le long d'elle
    st.t0, st.scan, st.edge = t, nil, nil
    st.hAll, st.hWide, st.hSure, st.hPlace, st.by, st.solid, st.liveTop = nil, nil, nil, nil, nil, true, nil
    st.phase, st.stopT, st.goneT, st.clear, st.why, st.lowering = "arrive", nil, nil, nil, nil, nil
    st.leaving, st.rising, st.holdHere, st.latchTop, st.calmT, st.top = nil, nil, nil, nil, nil, nil
    st.status, st.pending = nil, nil
    if combine.ad.fpArmEnd ~= nil then
        combine.ad.fpArmEnd.less = nil -- [FP benne-bout-reel-du-bras] une autre benne : sa place repart du bout réel
    end
end

function ADRootArm.take(combine, unloader, t, dist)
    local tools, notes = ADRootArm.findTools(combine)
    local st = { tools = tools, below = ADRootArm.DEFAULT_BELOW, b0 = ADRootArm.DEFAULT_BELOW, chain = {} }
    for i, tool in ipairs(tools) do
        st.chain[i] = tool
    end
    table.sort(st.chain, function(a, b) return a.depth < b.depth end) -- du bout du bras vers la machine
    ADRootArm.newUnloader(combine, st, unloader, t)
    log("%s : benne %s à %.0f m, bras pris en main. Éléments du bras : %s", vehicleName(combine), vehicleName(st.root), dist or 0, notes)
    return st
end

function ADRootArm.updatePhase(combine, st, t)
    local over = ADRootArm.tipOverTrain(combine, st, 0.5, true)
    local speed = st.root.lastSpeedReal or 0
    if st.phase == "place" then
        if not over then
            st.phase, st.stopT, st.leaving, st.latchTop, st.calmT = "arrive", nil, nil, nil, nil
            log("%s : la benne %s n'est plus sous le bras", vehicleName(combine), vehicleName(st.root))
        elseif speed > ADRootArm.LEAVE_SPEED then
            -- elle repart : le bras remonte au-dessus de tout l'attelage, la benne attend sur place qu'il y soit
            st.phase, st.stopT, st.leaving, st.latchTop, st.calmT = "arrive", nil, true, nil, nil
            log("%s : la benne %s repart, le bras remonte au-dessus de tout l'attelage avant qu'elle bouge", vehicleName(combine), vehicleName(st.root))
        end
        return
    end
    if not over then
        st.leaving = nil
    end
    -- en place : arrêtée sous le bras, et pas retenue par le bras lui-même
    if over and speed <= ADRootArm.STOP_SPEED and st.clear ~= false then
        st.stopT = st.stopT or t
        if t - st.stopT >= ADRootArm.PLACE_STOP_MS then
            st.phase, st.leaving = "place", nil
            log("%s : benne %s arrêtée sous le bras, le bras se met en position de vidage", vehicleName(combine), vehicleName(st.root))
        end
    else
        st.stopT = nil
    end
end

-- journal : un état du bras est écrit quand il a tenu LOG_SETTLE (« trop bas » : tout de suite, puis tous les LOG_WAIT)
local function note(combine, st, t, status, top)
    if status == st.status then
        st.pending = nil
        if status ~= "trop bas" or t - (st.statusT or 0) < ADRootArm.LOG_WAIT then
            return
        end
    elseif status ~= "trop bas" then
        if st.pending ~= status then
            st.pending, st.pendingT, st.pendingUnder = status, t, st.under
            return
        end
        if t - st.pendingT < ADRootArm.LOG_SETTLE then
            return
        end
    end
    st.status, st.statusT, st.pending = status, t, nil
    local name, benne = vehicleName(combine), vehicleName(st.root)
    if status == "monte" then
        log("%s : dessous du bras à %.2f m du sol, il faut %.2f m pour la benne %s : le bras monte", name, st.pendingUnder or st.under, st.need, benne)
    elseif status == "descend" then
        log("%s : benne %s en place, le bras redescend en position de vidage (dessous à %.2f m, voulu %.2f m)", name, benne, st.pendingUnder or st.under, st.need)
    elseif status == "trop bas" then
        log("%s : %s (dessous du bras %.2f m, bande de la benne %.2f m) : la benne %s ne s'engage pas sous le bras", name,
            tostring(st.why), st.under, top, benne)
    elseif status == "en position" then
        local less = combine.ad ~= nil and combine.ad.fpArmEnd ~= nil and combine.ad.fpArmEnd.less or nil
        if less ~= nil and st.lessSaid ~= less then
            st.lessSaid = less
            log("%s : bras trop bas près de la machine pour la benne %s : sa place est écartée de %.0f cm", name, benne, less * 100)
        end
        log("%s : bras en position pour la benne %s%s : dessous à %.2f m du sol (voulu %.2f m ; haut de l'attelage %.2f m, bande sous le bras %s m%s)%s",
            name, benne, st.phase == "place" and " en place" or (st.leaving and " qui repart" or " qui arrive"), st.under, st.need, st.hAll, meters(st.hWide),
            st.phase == "place" and string.format(", autour du bras ici %.2f m", st.top) or "",
            st.under < st.need - ADRootArm.DEADBAND and (st.frozen and " ; un élément du bras est tenu bloqué par le jeu" or " ; bras en haut de sa course") or "")
    end
end

-- mesures autour du bras, toutes les interval ms
local function refresh(combine, st, t, interval, live)
    if st.tUnder == nil or t < st.tUnder or t - st.tUnder >= interval then
        st.tUnder = t
        ADRootArm.measureBelow(combine, st)
        if live then
            ADRootArm.measureLive(combine, st)
        else
            st.liveTop = nil
        end
    end
    st.under = ADRootArm.underNow(combine, st)
end

-- bras tenu pour la benne st.unloader
function ADRootArm.hold(combine, st, dt, t)
    ADRootArm.scanStep(combine, st, t)
    refresh(combine, st, t, ADRootArm.UNDER_INTERVAL, ADRootArm.tipOverTrain(combine, st, ADRootArm.LIVE_NEAR, false))
    if st.hAll == nil then
        st.clear, st.why = false, "mesure de la benne en cours"
        return
    end
    ADRootArm.updatePhase(combine, st, t)
    local top = st.hAll
    if st.phase == "place" then
        top = ADRootArm.placeTop(combine, st)
        -- tant que la benne bouge, ou attend le bras, le plus haut compté reste : le bras ne fait pas de va-et-vient
        if (st.root.lastSpeedReal or 0) <= ADRootArm.STOP_SPEED and st.clear ~= false then
            st.calmT = st.calmT or t
        else
            st.calmT = nil
        end
        if st.calmT ~= nil and t - st.calmT >= ADRootArm.PLACE_STOP_MS then
            st.latchTop = nil
        elseif st.latchTop == nil or top > st.latchTop then
            st.latchTop = top
        end
        if st.latchTop ~= nil and st.latchTop > top then
            top = st.latchTop
        end
    elseif st.liveTop ~= nil and st.liveTop > top then
        top = st.liveTop -- quelque chose de plus haut que prévu passe sous le bras
    end
    st.top, st.need = top, top + (st.phase == "place" and ADRootArm.PLACE_MARGIN or ADRootArm.MARGIN)
    local missing = st.need - st.under
    local moved, atTop, lowering = false, false, false
    if missing > ADRootArm.DEADBAND then
        st.lowering = nil
        moved, atTop = ADRootArm.raise(combine, st, dt, missing)
    else
        if st.phase ~= "place" or -missing <= ADRootArm.DEADBAND then
            st.lowering = nil
        elseif -missing > ADRootArm.LOWER_BAND then
            st.lowering = true
        end
        if st.lowering then
            moved = ADRootArm.lower(combine, st, dt, -missing)
            lowering = moved
            if not moved then
                st.lowering = nil -- revenu où il était avant : pas plus bas
            end
        end
    end
    local sure = st.hSure or st.hWide or st.hAll
    if st.under >= top + ADRootArm.GATE_CLEAR then
        st.clear, st.why = true, nil
    elseif moved and not lowering then
        st.clear, st.why = false, "le bras monte"
    elseif atTop and st.solid and st.under < sure + ADRootArm.MIN_CLEAR then
        st.clear = false
        ADRootArm.giveRoom(combine, st) -- [FP benne-bout-reel-du-bras]
        st.why = string.format(#st.tools == 0 and "bras %.2f m trop bas, et aucun de ses éléments n'est commandé (le lever à la main)"
            or (st.frozen and "bras %.2f m trop bas, un de ses éléments est tenu bloqué par le jeu" or "bras en haut de sa course, %.2f m trop bas"),
            sure + ADRootArm.MIN_CLEAR - st.under)
    else
        st.clear, st.why = true, nil
    end
    -- bande seule dégagée : la benne ne passe dessous que dans l'axe de sa voie (voir RootHarvesterLane.lua)
    st.stripOnly = st.clear and st.under < st.hAll + ADRootArm.MIN_CLEAR
    -- benne déjà sous le bras (en place, ou qui en repart) et bras qui monte pour elle : elle attend sur place
    st.rising = moved and not lowering
    st.holdHere = st.clear == false and st.rising and (st.phase == "place" or st.leaving == true)
    if moved then
        note(combine, st, t, lowering and "descend" or "monte", sure)
    elseif not st.clear then
        note(combine, st, t, "trop bas", sure)
    else
        note(combine, st, t, "en position", sure)
    end
end

local function distanceBetween(a, b)
    local na, nb = rootNodeOf(a), rootNodeOf(b)
    if na == nil or nb == nil or (entityExists ~= nil and not (entityExists(na) and entityExists(nb))) then
        return math.huge
    end
    local ax, _, az = getWorldTranslation(na)
    local bx, _, bz = getWorldTranslation(nb)
    return math.sqrt((ax - bx) * (ax - bx) + (az - bz) * (az - bz))
end

-- une arracheuse, sa benne appelée (nil si aucune) : appelé à chaque image
function ADRootArm.update(combine, unloader, dt)
    local ad = combine.ad
    local st = ad.fpArm
    if st == nil and unloader == nil then
        return
    end
    local working = ADRootHarvester.isRoot(combine) and ADRootHarvester.isWorking(combine)
    local dist = unloader ~= nil and distanceBetween(unloader, combine) or math.huge
    local t = now()
    if working and unloader ~= nil then
        ADRootArm.findEnd(combine, t) -- [FP benne-bout-reel-du-bras]
    end
    if st == nil then
        if not working or dist > ADRootArm.NEAR then
            return
        end
        st = ADRootArm.take(combine, unloader, t, dist)
        ad.fpArm = st
    end
    if st.phase == "restore" then
        if working and unloader ~= nil and dist <= ADRootArm.NEAR then
            ADRootArm.newUnloader(combine, st, unloader, t)
            log("%s : benne %s à %.0f m, le bras est repris en main", vehicleName(combine), vehicleName(st.root), dist)
        else
            -- le bras ne redescend sur rien : un véhicule resté dessous (la benne qui repart...) le fait attendre
            refresh(combine, st, t, ADRootArm.RESTORE_INTERVAL, true)
            local room = nil
            if st.liveTop ~= nil then
                room = st.under - (st.liveTop + ADRootArm.MARGIN)
                if room <= ADRootArm.DEADBAND then
                    if not st.waitLogged then
                        st.waitLogged = true
                        log("%s : un véhicule est encore sous le bras (haut à %.2f m, dessous du bras à %.2f m) : le bras attend avant de revenir où il était",
                            vehicleName(combine), st.liveTop, st.under)
                    end
                    return
                end
            end
            if not ADRootArm.lower(combine, st, dt, room) then
                log("%s : bras revenu où il était", vehicleName(combine))
                ad.fpArm = nil
            end
            return
        end
    end
    local here = working and unloader ~= nil and dist <= ADRootArm.FAR
    if here and rootOf(unloader) ~= st.root then
        if dist <= ADRootArm.NEAR then
            ADRootArm.newUnloader(combine, st, unloader, t)
            log("%s : autre benne (%s) à %.0f m, nouvelles mesures", vehicleName(combine), vehicleName(st.root), dist)
        else
            here = false
        end
    end
    if not here then
        st.goneT = st.goneT or t
        if t < st.goneT or t - st.goneT > ADRootArm.GONE_MS then
            st.phase, st.clear, st.why, st.waitLogged, st.tUnder, st.scan = "restore", nil, nil, nil, nil, nil
            log("%s : plus de benne près de la machine, le bras revient où il était", vehicleName(combine))
        end
        return
    end
    st.goneT = nil
    ADRootArm.hold(combine, st, dt, t)
end

-- Position de vidage prévue (benne en place) : le bras y est mis le temps de lire fn(), puis remis où il est, dans
-- la même image (comme les essais de findTools : rien n'est affiché ni commandé). Sert à la voie de la benne, qui
-- se règle sur le bout du bras tel qu'il sera au vidage et non tel qu'il est, plus haut, pendant l'arrivée.
-- Rend true et ce que rend fn ; nil : bras pas tenu, pas encore de mesure, ou déjà à cette hauteur (lire tel quel).
function ADRootArm.atPlacePose(combine, fn)
    local st = combine ~= nil and combine.ad ~= nil and combine.ad.fpArm or nil
    if st == nil or st.tools == nil or #st.tools == 0 or st.hAll == nil or st.phase == "restore" then
        return nil
    end
    -- machine qui roule (vidage en roulant) : la benne ne s'arrête pas, le bras reste comme il est : lire tel quel
    if (combine.lastSpeedReal or 0) > ADRootArm.STOP_SPEED then
        return nil
    end
    local top = st.hPlace or st.hWide or st.hAll
    if st.phase == "place" and st.top ~= nil then
        top = st.top
    end
    local need = top + ADRootArm.PLACE_MARGIN
    local off = ADRootArm.underNow(combine, st) - need
    if off >= -ADRootArm.DEADBAND and off <= ADRootArm.LOWER_BAND then
        return nil
    end
    local saved = {}
    for i, tool in ipairs(st.tools) do
        local rx, ry, rz = getRotation(tool.t.node)
        saved[i] = { rx, ry, rz }
    end
    local function put(i, rot)
        local tool = st.tools[i]
        setAxis(tool.t.node, tool.axis, rot, saved[i][1], saved[i][2], saved[i][3])
    end
    local function highEnough()
        return ADRootArm.underNow(combine, st) >= need
    end
    -- la même suite que la montée : depuis la position d'avant, un élément après l'autre, de ce qu'il faut
    for i = 1, #st.tools do
        put(i, st.tools[i].orig)
    end
    for i, tool in ipairs(st.tools) do
        if highEnough() then
            break
        end
        put(i, tool.up)
        if highEnough() then
            local low, high = tool.orig, tool.up
            for _ = 1, 12 do
                local mid = (low + high) / 2
                put(i, mid)
                if highEnough() then
                    high = mid
                else
                    low = mid
                end
            end
            put(i, high)
            break
        end
    end
    local ok, a, b = pcall(fn)
    for i, tool in ipairs(st.tools) do
        setRotation(tool.t.node, saved[i][1], saved[i][2], saved[i][3])
    end
    if not ok then
        error(a, 0)
    end
    return true, a, b
end

-- la benne vehicle peut-elle s'engager sous le bras de combine ? rend libre, raison, bande seule dégagée, et
-- « attendre sur place » (benne déjà sous le bras, bras qui monte pour elle)
function ADRootArm.clearFor(combine, vehicle)
    local st = combine ~= nil and combine.ad ~= nil and combine.ad.fpArm or nil
    if st == nil or st.phase == "restore" or st.root == nil then
        return true
    end
    if vehicle ~= nil and rootOf(vehicle) ~= st.root then
        return true
    end
    if st.clear == false then
        return false, st.why, false, st.holdHere == true
    end
    return true, nil, st.stripOnly == true, st.holdHere == true
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement : toutes les arracheuses du chantier, à chaque image
-- ------------------------------------------------------------------------------------------------------------
local function updateList(manager, list, dt)
    for _, harvester in pairs(list) do
        local ad = harvester ~= nil and harvester.ad or nil
        if ad ~= nil and not ad.fpArmOff and (ad.fpArm ~= nil or ADRootHarvester.isRoot(harvester)) then
            local ok = FarmPilotCall(ADRootArm.update, harvester, manager:getAssignedUnloader(harvester), dt)
            if not ok then
                -- une panne ici ne doit jamais retenir la benne : le bras n'est plus commandé pour cette partie
                ad.fpArm = nil
                ad.fpArmOff = true
                log("%s : le bras n'est plus commandé jusqu'à la fin de la partie", vehicleName(harvester))
            end
        end
    end
end

function ADRootArm.updateAll(manager, dt)
    if manager.harvesters ~= nil then
        updateList(manager, manager.harvesters, dt)
    end
    if manager.idleHarvesters ~= nil then
        updateList(manager, manager.idleHarvesters, dt)
    end
end

local baseHarvestManagerUpdate = ADHarvestManager.update
function ADHarvestManager:update(dt)
    baseHarvestManagerUpdate(self, dt)
    FarmPilotCall(ADRootArm.updateAll, self, dt)
end
