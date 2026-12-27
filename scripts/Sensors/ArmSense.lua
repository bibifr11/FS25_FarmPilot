-- ============================================================================================================
-- FarmPilot : ArmSense.lua
-- Capteur bras / caisse (27/12) : où est le bout réel du bras (goulotte) d'une machine par rapport au bord haut de la
-- caisse à remplir, et la machine et son bras bougent-ils. Table globale FPArmSense. Lecture seule : rien n'est conduit.
--
-- FPArmSense.read(vehicle, combine) (vehicle : tracteur de la benne ; combine : facultatif, sinon la machine de sa
-- tâche) rend nil si la caisse ou le bras est illisible, sinon une table refaite à chaque lecture :
-- - across : m, en travers : bout du bras au-delà du bord de caisse tourné vers la machine (+ : dans la caisse,
--   - : il manque autant) ;
-- - up : m, en hauteur : dessous du bras au-dessus du haut de la caisse (- : bras trop bas d'autant) ;
-- - upMeasured : true si le dessous du bras est mesuré par rayons (RootHarvesterArm.lua) ; false : compté
--   DEFAULT_BELOW sous le bout du bras ;
-- - along : m, en long : ce que la caisse doit encore avancer pour que le bras soit au-dessus d'elle (0 : il y est,
--   - : elle l'a dépassé) ;
-- - boxMeasured : caisse mesurée (sinon sa largeur vient de la fiche du jeu) ;
-- - machineMoving, machineSeconds : la machine roule ou non, depuis combien de secondes ;
-- - armMoving, armSeconds : le bras bouge ou non par rapport à la machine, depuis combien de secondes.
-- Le mouvement est relevé toutes les MS ms tant qu'une benne a une tâche avec cette machine.
-- Journal privé « [FP-Capteur] bras et caisse » toutes les LOG_MS ms à moins de LOG_NEAR m (case Capteurs FarmPilot).
-- ============================================================================================================

FPArmSense = {}
local A = FPArmSense

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
A.MS = 100              -- ms entre deux relevés du mouvement
A.STILL_MS = 500        -- ms sans bouger : à l'arrêt
A.SPEED = 0.05          -- m/s : en dessous, la machine est à l'arrêt
A.ARM_MOVE = 0.005      -- m entre deux relevés : en dessous, le bras ne bouge pas
A.DEFAULT_BELOW = 0.45  -- m entre le bout du bras et son dessous quand il n'est pas mesuré
A.LOG_MS = 2000         -- ms entre deux lignes du journal
A.LOG_NEAR = 15         -- m en long : plus loin, rien n'est écrit

local abs, max, min = math.abs, math.max, math.min

local function now()
    return g_time or 0
end

local function modeOf(vehicle)
    local ad = vehicle ~= nil and vehicle.ad or nil
    local mode = ad ~= nil and ad.modes ~= nil and AutoDrive.MODE_UNLOAD ~= nil and ad.modes[AutoDrive.MODE_UNLOAD] or nil
    return type(mode) == "table" and mode or nil
end

-- machine de la tâche en cours, sinon machine attribuée à la benne
function A.machineOf(vehicle)
    local ad = vehicle ~= nil and vehicle.ad or nil
    local task = ad ~= nil and ad.taskModule ~= nil and ad.taskModule.activeTask or nil
    if type(task) == "table" and type(task.combine) == "table" then
        return task.combine
    end
    local mode = modeOf(vehicle)
    return mode ~= nil and type(mode.combine) == "table" and mode.combine or nil
end

local function armOf(combine)
    if AutoDrive.getDischargeNode == nil or AutoDrive.getPipeRoot == nil then
        return nil
    end
    local tip, root = AutoDrive.getDischargeNode(combine), AutoDrive.getPipeRoot(combine)
    if tip == nil or root == nil or tip == 0 or root == 0 then
        return nil
    end
    return tip, root
end

-- un état « bouge / ne bouge pas » et l'heure où il a commencé ; l'arrêt compte à partir du dernier mouvement
local function follow(s, moves, t)
    if moves then
        s.last = t
        if s.moving ~= true then
            s.moving, s.since = true, t
        end
    elseif s.moving == nil then
        s.moving, s.since = false, t
    elseif s.moving and t - s.last >= A.STILL_MS then
        s.moving, s.since = false, s.last
    end
end

-- relevé du mouvement de la machine et de son bras
function A.tick(combine)
    local t = now()
    local m = combine.fpArmMove
    if m ~= nil and t >= m.t and t - m.t < A.MS then
        return m
    end
    if m == nil or t < m.t or t - m.t > 10 * A.MS then
        m = { machine = {}, arm = {} } -- relevé interrompu : les durées repartent de zéro
        combine.fpArmMove = m
    end
    m.t = t
    follow(m.machine, abs(combine.lastSpeedReal or 0) * 1000 > A.SPEED, t)
    local tip, root = armOf(combine)
    if tip ~= nil then
        local x, y, z = localToLocal(tip, root, 0, 0, 0)
        follow(m.arm, m.x ~= nil and max(abs(x - m.x), abs(y - m.y), abs(z - m.z)) > A.ARM_MOVE, t)
        m.x, m.y, m.z = x, y, z
    end
    return m
end

function A.read(vehicle, combine)
    combine = combine or A.machineOf(vehicle)
    local mode = modeOf(vehicle)
    local fillNode = mode ~= nil and mode.targetFillNode or nil
    if combine == nil or fillNode == nil or ADRootLane == nil or ADRootLane.box == nil or g_currentMission == nil then
        return nil
    end
    local trailer = g_currentMission.nodeToObject[fillNode]
    local tip, root = armOf(combine)
    if tip == nil or trailer == nil or trailer.components == nil or trailer.components[1] == nil then
        return nil
    end
    local box = ADRootLane.box(trailer, fillNode)
    if box == nil or box.body == nil then
        return nil
    end
    -- bout réel du bras (RootHarvesterArm.lua), sinon point de vidage du jeu
    local x, y, z = getWorldTranslation(tip)
    local cad = combine.ad or {}
    local e = cad.fpArmEnd
    if e ~= nil and e.done and e.tip == tip and ADRootArm ~= nil and e.back >= (ADRootArm.END_MIN or 0) then
        x, y, z = localToWorld(tip, e.ex, e.ey, e.ez)
    end
    local st = cad.fpArm
    local measured = st ~= nil and st.under ~= nil and cad.fpArmFold == nil
    local below = measured and getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z) + st.under or y - A.DEFAULT_BELOW
    -- bord tourné vers la machine, dans le repère de la caisse
    local mx, _, mz = getWorldTranslation(root)
    local side = worldToLocal(box.body, mx, y, mz)
    local lx, _, lz = worldToLocal(box.body, x, y, z)
    local edge = side >= 0 and box.left or box.right
    local along = 0
    if lz > box.front then
        along = lz - box.front
    elseif lz < box.back then
        along = lz - box.back
    end
    local ex, ey, ez = localToWorld(box.body, edge, box.top, max(box.back, min(box.front, lz)))
    local m, t = A.tick(combine), now()
    return {
        across = side >= 0 and edge - lx or lx - edge, up = below - ey, upMeasured = measured, along = along, boxMeasured = box.ok == true,
        machineMoving = m.machine.moving == true, machineSeconds = (t - (m.machine.since or t)) / 1000,
        armMoving = m.arm.moving == true, armSeconds = (t - (m.arm.since or t)) / 1000,
        x = x, y = below, z = z, edgeX = ex, edgeY = ey, edgeZ = ez, combine = combine, trailer = trailer,
    }
end

-- texte court d'une lecture (dessin et journal)
function A.text(r)
    return string.format("bras %.0f cm %s, %.0f cm %s%s", abs(r.across) * 100, r.across >= 0 and "dans la caisse" or "avant la caisse",
        abs(r.up) * 100, r.up >= 0 and "au-dessus" or "trop bas", r.upMeasured and "" or " (hauteur estimée)")
end

local function stateText(moving, seconds)
    return string.format("%s depuis %.0f s", moving and "bouge" or "à l'arrêt", seconds)
end

function A.log(vehicle, r)
    local ad, t = vehicle.ad, now()
    if abs(r.along) > A.LOG_NEAR or (ad.fpArmSenseLogT ~= nil and t >= ad.fpArmSenseLogT and t - ad.fpArmSenseLogT < A.LOG_MS) then
        return
    end
    ad.fpArmSenseLogT = t
    print(string.format("[FP-Capteur] bras et caisse, %s : %s ; %.1f m en long ; machine : %s ; bras : %s", vehicle.getName ~= nil and tostring(vehicle:getName()) or "?",
        A.text(r), r.along, stateText(r.machineMoving, r.machineSeconds), stateText(r.armMoving, r.armSeconds)))
end

return A
