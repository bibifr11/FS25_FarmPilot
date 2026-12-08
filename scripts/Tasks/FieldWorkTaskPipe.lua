-- ============================================================================================================
-- FarmPilot : FieldWorkTaskPipe.lua
-- Récolte à trémie (moissonneuse, récolteuses ; jamais l'ensileuse) : capteurs du bras de vidange (goulotte).
-- Table globale FieldWorkTaskPipe.
-- 07/12/2026 (arbre au bord du champ au bout de la vis de vidange : le tracteur ne peut pas se mettre dessous)
--
-- Règles appliquées :
-- - CONTACT (en roulant) : une barre le long du bras sorti, du pied du bras à sa sortie de grain. Elle touche un
--   objet fixe (arbre, poteau, bâtiment, muret ; pas le sol, pas un véhicule, pas son propre attelage) : le bras est
--   rentré tout de suite, la machine continue de rouler. Bras rentré par un contact : la place du bras sorti
--   (relevée au moment du contact, dans le repère de la machine) est relue ; libre FREE_MS : le bras ressort si la
--   récolte le veut toujours sorti (benne dessous, trémie pleine).
-- - PLACE (à l'arrêt, trémie pleine, attente d'une benne) : la bande où se met le tracteur et sa benne, sous la
--   sortie du bras, est lue. Sa taille est celle de l'ensemble qui vient vider : la benne appelée par la machine,
--   sinon le plus grand des ensembles en attente (largeur aux pneus / à la taille + SIDE_MARGIN de chaque côté ;
--   devant la sortie du bras : le tracteur + END_MARGIN ; derrière : les remorques + END_MARGIN) ; aucun ensemble
--   connu : ROOM_HALF de chaque côté, de ROOM_BACK m derrière à ROOM_FRONT m devant. Objet fixe
--   dans la bande : la machine rentre le bras, recule sur sa propre trace (droite, CAP_DEG au plus) jusqu'au premier
--   endroit où la bande est libre (BACK_MAX m au plus), ressort le bras et attend la benne là. Vidée : elle revient
--   en avant sur sa trace jusqu'au point d'arrêt, puis le plan reprend au même point.
-- - Pas de place libre derrière, benne déjà là ou grain qui coule : rien ne bouge (comme avant), le journal le dit.
-- - Vigne et poche / recul de côté (FieldWorkTaskPocket.lua) : inchangés.
-- - Journal [FP-Plan] : contact, bras rentré / ressorti, place libre ou non, recul, retour. Dessin de la barre et
--   état chaque seconde avec la case « Capteurs FarmPilot ».
-- - Réglage ON = false : comme avant.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTaskHarvest.update et .isWaitingFull,
-- FieldWorkTaskGame:drive et :setPipe. Chargé par register.lua après FieldWorkTaskPocket.lua.
-- ============================================================================================================

FieldWorkTaskPipe = {}
local FP = FieldWorkTaskPipe
local FH = FieldWorkTaskHarvest
local GM = FieldWorkTaskGame
if FH == nil or GM == nil then
    return FP
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FP.ON = true
FP.CHECK_MS = 100       -- ms entre deux lectures de la barre de contact
FP.BAR_HALF = 0.25      -- m : demi-épaisseur de la barre (largeur)
FP.BAR_HALF_Y = 0.4     -- m : demi-hauteur de la barre (bras en pente)
FP.BAR_FROM = 0.35      -- part de la longueur du bras où la barre commence (le pied est au-dessus de la machine)
FP.FREE_MS = 1000       -- ms sans contact à la place du bras sorti avant de le ressortir
FP.MIN_KMH = 0.5        -- km/h : contact compté seulement en roulant
FP.ROOM_MS = 500        -- ms entre deux lectures de la place du tracteur
FP.ROOM_HALF = 1.8      -- m : demi-largeur de la bande du tracteur et de sa benne (ensemble inconnu)
FP.ROOM_FRONT = 6       -- m de bande devant la sortie du bras (tracteur de la benne ; ensemble inconnu)
FP.ROOM_BACK = 12       -- m de bande derrière la sortie du bras (benne, arrivée ; ensemble inconnu)
FP.SIDE_MARGIN = 0.4    -- m de chaque côté de l'ensemble qui vient vider
FP.END_MARGIN = 1.5     -- m devant le tracteur et derrière la dernière remorque
FP.SIZE_MS = 5000       -- ms : taille de l'ensemble relue
FP.HALF_MAX = 3.0       -- m : garde-fous (fiche d'un outil déplié, train très long)
FP.FRONT_MAX = 12
FP.BACK_MAX_ROOM = 30
FP.ROOM_STEP = 1.5      -- m entre deux sondes
FP.BACK_MIN = 2         -- m de recul au moins
FP.BACK_MAX = 40        -- m de recul au plus
FP.CAP_DEG = 20         -- ° : trace derrière tournée de plus = plus « sa ligne », le recul s'arrête avant
FP.NEAR_BENNE = 15      -- m : benne plus près = la machine ne bouge plus
FP.SPEED_REVERSE = 5    -- km/h
FP.SPEED_FORWARD = 6    -- km/h
FP.LOOK = 3.0           -- m : point visé en avant
FP.MAX_DEVIATION = 3.0  -- m d'écart au tracé : arrêt du déplacement
FP.LOG_MS = 1000        -- ms entre deux lignes d'état (case « Capteurs FarmPilot »)

local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min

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

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function F()
    return FieldWorkTaskFollow
end

local function PS()
    return FieldWorkTaskPocketSense
end

local function PK()
    return FieldWorkTaskPocket
end

local function debugOn()
    return GM.sensorDebug ~= nil and GM.sensorDebug() == true
end

-- ------------------------------------------------------------------------------------------------------------
-- PLACE du tracteur sous le bras
-- ------------------------------------------------------------------------------------------------------------
-- taille d'un ensemble tracteur + remorques : demi-largeur, longueur du tracteur, longueur des remorques ; nil si illisible
function FP.trainSize(u)
    if type(u) ~= "table" or AutoDrive == nil or AutoDrive.getAllUnits == nil then
        return nil
    end
    local units = safe(AutoDrive.getAllUnits, u)
    if type(units) ~= "table" then
        return nil
    end
    local width, lead, rest = 0, nil, 0
    if ADPathCalculator ~= nil and ADPathCalculator.getPassageWidth ~= nil then
        width = tonumber(safe(ADPathCalculator.getPassageWidth, u)) or 0
    end
    for _, unit in pairs(units) do
        local sz = type(unit) == "table" and unit.size or nil
        if sz ~= nil then
            if width <= 0 and tonumber(sz.width) ~= nil then
                width = max(width, sz.width)
            end
            local len = tonumber(sz.length) or 0
            if lead == nil then
                lead = len -- le premier est le véhicule de tête
            else
                rest = rest + len
            end
        end
    end
    if width <= 0 or lead == nil or lead <= 0 then
        return nil
    end
    return width / 2, lead, rest
end

-- bande à vérifier : { half, front, back, who } d'après l'ensemble qui vient vider ; relue toutes les SIZE_MS
function FP.roomSize(task, h)
    local now = task.io:now()
    local c = h.pipeSize
    if c ~= nil and now - c.t < FP.SIZE_MS then
        return c
    end
    local half, front, back, who
    local hv = task.io.harvester ~= nil and task.io:harvester() or nil
    local mgr = ADHarvestManager
    local function take(u, label)
        local w, lead, rest = FP.trainSize(u)
        if w == nil then
            return
        end
        local hf, fr, bk = w + FP.SIDE_MARGIN, lead + FP.END_MARGIN, rest + FP.END_MARGIN
        if half == nil or hf > half then half = hf end
        if front == nil or fr > front then front = fr end
        if back == nil or bk > back then back = bk end
        who = (who ~= nil and (who .. ", ") or "") .. label .. " " .. tostring(u.getName ~= nil and safe(u.getName, u) or "?")
    end
    if hv ~= nil and mgr ~= nil then
        local u = mgr.getAssignedUnloader ~= nil and safe(mgr.getAssignedUnloader, mgr, hv) or nil
        if u ~= nil then
            take(u, "benne appelée")
        elseif type(mgr.idleUnloaders) == "table" then
            for _, v in pairs(mgr.idleUnloaders) do
                take(v, "en attente")
            end
        end
    end
    if half == nil then
        local old = c
        if old ~= nil and old.known then
            old.t = now -- plus d'ensemble visible : dernière taille connue gardée
            return old
        end
        c = { t = now, half = FP.ROOM_HALF, front = FP.ROOM_FRONT, back = FP.ROOM_BACK, who = "aucun ensemble connu, taille par défaut" }
    else
        c = { t = now, half = min(half, FP.HALF_MAX), front = min(front, FP.FRONT_MAX), back = min(back, FP.BACK_MAX_ROOM), who = who, known = true }
    end
    local old = h.pipeSize
    if old == nil or abs(old.half - c.half) > 0.05 or abs(old.front - c.front) > 0.25 or abs(old.back - c.back) > 0.25 then
        log("%s : bras de vidange : place vérifiée pour le tracteur : %.1f m de large, %.1f m devant et %.1f m derrière la sortie du bras (%s)",
            task:name(), c.half * 2, c.front, c.back, tostring(c.who))
    end
    h.pipeSize = c
    return c
end

-- bande du tracteur et de sa benne pour la machine posée en (x, z), cap (hx, hz) : true, ou false + objet + point ;
-- size = { half, front, back } (FP.roomSize), taille par défaut sans lui
function FP.room(task, x, z, hx, hz, size)
    local half = size ~= nil and size.half or FP.ROOM_HALF
    local front = size ~= nil and size.front or FP.ROOM_FRONT
    local back = size ~= nil and size.back or FP.ROOM_BACK
    local ps = PS()
    if ps == nil or ps.pipe == nil or ps.static == nil then
        return nil
    end
    local pipe = ps.pipe(task)
    local lx, lz = hz, -hx -- gauche du cap
    local off = pipe.side * pipe.lateral
    local nu = max(1, math.ceil((front + back) / FP.ROOM_STEP))
    local nv = max(1, math.ceil(2 * half / FP.ROOM_STEP))
    for i = 0, nu do
        local u = (pipe.along or 0) - back + (front + back) * i / nu
        for j = 0, nv do
            local v = off - half + 2 * half * j / nv
            local px, pz = x + hx * u + lx * v, z + hz * u + lz * v
            local s = ps.static(task, px, pz)
            if s ~= nil then
                return false, tostring(s), px, pz
            end
        end
    end
    return true
end

-- premier endroit libre derrière, sur la trace : points du recul (du plus proche au plus loin) et distance, ou nil + raison
function FP.findBack(task, h)
    local io = task.io
    local x, z, hx, hz = io:tractorPose()
    local tr = h.trail
    if tr == nil or #tr < 3 then
        return nil, "pas de trace derrière"
    end
    local cosMax = math.cos(math.rad(FP.CAP_DEG))
    local pts = { { x = x, z = z } }
    local dist = 0
    local lastX, lastZ = x, z
    for i = #tr - 1, 1, -1 do
        local p, q = tr[i], tr[i + 1]
        local dx, dz = q.x - p.x, q.z - p.z
        local len = sqrt(dx * dx + dz * dz)
        if len > 0.2 then
            dx, dz = dx / len, dz / len
            if dx * hx + dz * hz < cosMax then
                return nil, string.format("la trace tourne à %.0f m derrière (plus sa ligne)", dist)
            end
            local step = sqrt((p.x - lastX) ^ 2 + (p.z - lastZ) ^ 2)
            if (p.x - lastX) * hx + (p.z - lastZ) * hz < 0 and step > 0.3 then
                dist = dist + step
                lastX, lastZ = p.x, p.z
                pts[#pts + 1] = { x = p.x, z = p.z }
                if dist > FP.BACK_MAX then
                    return nil, string.format("aucune place libre sur %d m derrière", FP.BACK_MAX)
                end
                if dist >= FP.BACK_MIN and FP.room(task, p.x, p.z, dx, dz, h.pipeSize) == true then
                    return pts, dist
                end
            end
        end
    end
    return nil, string.format("aucune place libre sur les %.0f m de trace derrière", dist)
end

-- un pas du déplacement (recul vers la place libre, ou retour en avant) ; true = arrivé et arrêté (recul) / arrivé (avant)
local function moveStep(task, st, dt)
    local io = task.io
    local g = task.geo or {}
    local f = F()
    if st.ref == nil then
        st.ref = f.Ref.new(st.pts)
        st.hint = 0
    end
    local px, pz, hx, hz = io:tractorPose()
    local s, e = f.Ref.project(st.ref, px, pz, st.hint, 12)
    st.hint = s
    local sEnd = st.ref.sEnd
    local kmh = io:speed()
    if s >= sEnd - f.CUSP_TOL or st.arrived then
        st.arrived = true
        if not st.reverse then
            return true
        end
        io:hold(dt)
        return abs(kmh) <= FieldWorkTask.STOPPED_KMH
    end
    if abs(e) > FP.MAX_DEVIATION and s > 1 then
        io:hold(dt)
        log("%s : bras de vidange : %.1f m d'écart au tracé, déplacement arrêté ici", task:name(), abs(e))
        st.arrived = true
        return false
    end
    if io.obstacle ~= nil then
        local o = io:obstacle(st.reverse)
        if o ~= nil then
            io:hold(dt)
            if not st.obsLogged then
                st.obsLogged = true
                log("%s : bras de vidange : obstacle pendant le %s (%s), attente", task:name(), st.reverse and "recul" or "retour",
                    tostring(o.what))
            end
            return false
        end
        st.obsLogged = nil
    end
    local speed = f.stopSpeed(sEnd - s, st.reverse and FP.SPEED_REVERSE or FP.SPEED_FORWARD)
    local frac
    if st.reverse then
        -- machine articulée : pilotée depuis sa partie arrière (comme FieldWorkTaskPocket.lua)
        local rx, rz, rhx, rhz, rW, rOff
        if io.reversePose ~= nil then
            rx, rz, rhx, rhz, rW, rOff = io:reversePose()
        end
        if rx ~= nil then
            local tx, tz = f.Ref.point(st.ref, s + rOff + max(f.LOOK_REVERSE, (FieldWorkTask.RECUL_ARTIC_LOOK or 1.5) * rW))
            frac = f.steerReverse(rx, rz, rhx, rhz, tx, tz, rW, g.maxSteer)
            local lim = FieldWorkTask.RECUL_ARTIC_STEER or 0.6
            frac = max(-lim, min(lim, frac))
            speed = min(speed, FieldWorkTask.RECUL_ARTIC_KMH or 3)
        else
            local tx, tz = f.Ref.point(st.ref, s + f.LOOK_REVERSE)
            frac = f.steerReverse(px, pz, hx, hz, tx, tz, g.wheelBase, g.maxSteer)
        end
    else
        local tx, tz = f.Ref.point(st.ref, s + FP.LOOK)
        frac = f.steerForward(px, pz, hx, hz, tx, tz, g.wheelBase, g.maxSteer)
    end
    io:drive(dt, frac, speed, not st.reverse)
    return false
end

-- place lue à l'arrêt trémie pleine ; lance le recul s'il le faut. true = l'image est prise
function FP.step(task, h, dt)
    local io = task.io
    local now = io:now()
    local mv = h.pipeMove
    if mv ~= nil then
        if moveStep(task, mv, dt) then
            h.pipeMove = nil
            if mv.reverse then
                h.pipeSince = now
                log("%s : bras de vidange : reculée de %.0f m, place libre pour le tracteur : goulotte sortie, attend une benne ici",
                    task:name(), mv.dist or 0)
            else
                log("%s : bras de vidange : revenue au point d'arrêt, le plan reprend au point %d", task:name(), task.idx or 0)
            end
            return mv.reverse
        end
        return true
    end
    if not h.waiting or h.noPlace or h.vineDump ~= nil or (task.opts ~= nil and task.opts.vineRows ~= nil) then
        return false
    end
    if PK() ~= nil and PK().isActive ~= nil and PK().isActive(task) then
        return false
    end
    if now - (h.pipeRoomAt or -1e9) < FP.ROOM_MS then
        return false
    end
    h.pipeRoomAt = now
    local x, z, hx, hz = io:tractorPose()
    local size = FP.roomSize(task, h)
    local ok, what, ox, oz = FP.room(task, x, z, hx, hz, size)
    if ok == nil then
        return false
    end
    if h.pipeRoomOk ~= ok then
        h.pipeRoomOk = ok
        if ok then
            log("%s : bras de vidange : place libre pour le tracteur sous la goulotte", task:name())
        else
            log("%s : bras de vidange : PAS DE PLACE pour le tracteur sous la goulotte : %s en (%.1f, %.1f)", task:name(), tostring(what), ox, oz)
        end
    end
    if debugOn() and now - (h.pipeRoomLog or -1e9) >= FP.LOG_MS then
        h.pipeRoomLog = now
        print(string.format("[FP-Capteur] %s : bras de vidange : place du tracteur %s", task:name(), ok and "libre" or ("occupée (" .. tostring(what) .. ")")))
    end
    if ok or h.pipeTriedFor == h.waitStart then
        return false
    end
    if abs(io:speed()) > FieldWorkTask.STOPPED_KMH then
        return false
    end
    local d = io:unloaderDistance()
    if io:isDischarging() or (d ~= nil and d <= FP.NEAR_BENNE) then
        h.pipeTriedFor = h.waitStart
        log("%s : bras de vidange : benne déjà là (%s), la machine ne bouge pas", task:name(), d ~= nil and string.format("%.0f m", d) or "grain qui coule")
        return false
    end
    h.pipeTriedFor = h.waitStart
    if task.geo ~= nil and task.geo.trailed then
        log("%s : bras de vidange : récolteuse traînée, pas de recul, attend ici", task:name())
        return false
    end
    local pts, dist = FP.findBack(task, h)
    if pts == nil then
        log("%s : bras de vidange : pas de recul possible (%s), attend ici", task:name(), tostring(dist))
        return false
    end
    -- retour : mêmes points à l'envers
    local fwd = {}
    for i = #pts, 1, -1 do
        fwd[#fwd + 1] = pts[i]
    end
    h.pipeBackFor = h.waitStart
    h.pipeFwd = fwd
    h.pipeMove = { pts = pts, reverse = true, dist = dist }
    if h.pipe == true then
        h.pipe = false
        io:setPipe(false)
    end
    log("%s : bras de vidange : goulotte rentrée, recul de %.0f m sur sa trace jusqu'à une place libre pour le tracteur", task:name(), dist)
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes : récolte
-- ------------------------------------------------------------------------------------------------------------
local baseUpdate = FH.update
function FH.update(task, h, dt)
    if not FP.ON or h == nil then
        return baseUpdate(task, h, dt)
    end
    local ok, taken = pcall(FP.step, task, h, dt)
    if not ok then
        if not h.pipeErr then
            h.pipeErr = true
            log("%s : bras de vidange : erreur (%s), capteur de place coupé pour cette tâche", task:name(), tostring(taken))
        end
        h.pipeMove = nil
    elseif taken and not h.pipeErr then
        return true
    end
    local moved = h.waiting == true and h.pipeBackFor ~= nil and h.pipeBackFor == h.waitStart
    local r = baseUpdate(task, h, dt)
    if moved and not h.waiting and h.pipeFwd ~= nil and not h.pipeErr then
        -- vidée à la place libre : retour en avant sur sa trace jusqu'au point d'arrêt, puis le plan reprend
        h.pipeMove = { pts = h.pipeFwd, reverse = false }
        h.pipeFwd, h.pipeBackFor = nil, nil
        log("%s : bras de vidange : vidée, retour en avant sur sa trace jusqu'au point d'arrêt", task:name())
        return true
    end
    return r
end

-- pendant le recul vers la place libre, la benne n'est pas appelée
local baseWaiting = FH.isWaitingFull
function FH.isWaitingFull(task)
    local h = task ~= nil and task.harvest or nil
    if h ~= nil and h.pipeMove ~= nil then
        return false
    end
    return baseWaiting(task)
end

-- ------------------------------------------------------------------------------------------------------------
-- CONTACT du bras (lien avec le jeu)
-- ------------------------------------------------------------------------------------------------------------
local function rootOf(o)
    return o ~= nil and (o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node)) or nil
end

-- pied et sortie du bras dans le repère de la machine : { bx, by, bz, ex, ey, ez } ou nil
function GM:pipeBar()
    local h = self.harvester ~= nil and self:harvester() or nil
    local root = rootOf(h)
    if root == nil or AutoDrive == nil or AutoDrive.getDischargeNode == nil then
        return nil
    end
    local dn = safe(AutoDrive.getDischargeNode, h)
    if dn == nil or dn == 0 then
        return nil
    end
    local wx, wy, wz = getWorldTranslation(dn)
    local ex, ey, ez = worldToLocal(root, wx, wy, wz)
    -- pied : premier noeud du bras, sinon l'axe de la machine à la hauteur et au niveau de la sortie
    local bx, by, bz = 0, ey, ez
    local sp = h.spec_pipe
    local n1 = sp ~= nil and type(sp.nodes) == "table" and sp.nodes[1] ~= nil and sp.nodes[1].node or nil
    if n1 ~= nil and n1 ~= 0 and entityExists(n1) then
        local px, py, pz = getWorldTranslation(n1)
        bx, by, bz = worldToLocal(root, px, py, pz)
    end
    return { bx, by, bz, ex, ey, ez }, root
end

function GM:pipeCb(id)
    if id == nil or id == 0 or (g_currentMission ~= nil and id == g_currentMission.terrainRootNode) then
        return true
    end
    local mission = g_currentMission
    local o = mission ~= nil and mission.getNodeObject ~= nil and mission:getNodeObject(id) or nil
    if o == nil then
        local p = getParent(id)
        if p ~= nil and p ~= 0 and mission ~= nil and mission.getNodeObject ~= nil then
            o = mission:getNodeObject(p)
        end
    end
    if o ~= nil and o.getRootVehicle ~= nil then
        return true -- véhicules : la benne passe sous le bras
    end
    if FPPlanBorder ~= nil and FPPlanBorder.isPlant ~= nil and FPPlanBorder.isPlant(id, o) then
        return true
    end
    if o == nil and ADSensor ~= nil and ADSensor.isElementBlockingVehicle ~= nil and not ADSensor:isElementBlockingVehicle(id) then
        return true -- panneau, déclencheur
    end
    self.pipeHitName = o ~= nil and tostring(o.getName ~= nil and safe(o.getName, o) or "?") or tostring(getName(id))
    return false
end

-- barre (repère de la machine) contre les objets fixes : nom de l'objet touché ou nil
function GM:pipeBarHit(bar, root, color)
    local f0 = FieldWorkTaskPipe.BAR_FROM
    local ax, ay, az = localToWorld(root, bar[1] + (bar[4] - bar[1]) * f0, bar[2] + (bar[5] - bar[2]) * f0, bar[3] + (bar[6] - bar[3]) * f0)
    local bx, by, bz = localToWorld(root, bar[4], bar[5], bar[6])
    local dx, dz = bx - ax, bz - az
    local len = sqrt(dx * dx + dz * dz)
    if len < 0.5 or overlapBox == nil or CollisionFlag == nil then
        return nil
    end
    local ry = math.atan2(dx, dz)
    local cx, cy, cz = (ax + bx) / 2, (ay + by) / 2, (az + bz) / 2
    local hy = FieldWorkTaskPipe.BAR_HALF_Y + abs(by - ay) / 2
    local mask = (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0) + (CollisionFlag.BUILDING or 0)
    self.pipeHitName = nil
    overlapBox(cx, cy, cz, 0, ry, 0, FieldWorkTaskPipe.BAR_HALF, hy, len / 2, "pipeCb", self, mask, true, true, true, true)
    if debugOn() and DebugUtil ~= nil and DebugUtil.drawOverlapBox ~= nil then
        local hit = self.pipeHitName ~= nil
        DebugUtil.drawOverlapBox(cx, cy, cz, 0, ry, 0, FieldWorkTaskPipe.BAR_HALF, hy, len / 2, hit and 1 or color[1], hit and 0 or color[2], hit and 0 or color[3])
    end
    return self.pipeHitName
end

-- à chaque image de conduite : contact du bras sorti -> rentré ; place du bras libre -> ressorti
function GM:pipeContactUpdate()
    if not FieldWorkTaskPipe.ON or self.pipeIsOut == nil or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        return
    end
    local now = g_time or 0
    if now - (self.pipeCheckAt or -1e9) < FieldWorkTaskPipe.CHECK_MS and not debugOn() then
        return
    end
    self.pipeCheckAt = now
    local name = tostring(self.vehicle ~= nil and self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?")
    local hold = self.pipeHold
    if hold ~= nil then
        -- bras rentré par un contact : gardé rentré, place du bras sorti relue
        if self:pipeIsOut() then
            self:pipeSetRaw(false)
        end
        local hit = self:pipeBarHit(hold.bar, hold.root, { 0, 0.6, 1 })
        if hit ~= nil then
            hold.freeAt = nil
        else
            hold.freeAt = hold.freeAt or now
            if now - hold.freeAt >= FieldWorkTaskPipe.FREE_MS then
                self.pipeHold = nil
                print(string.format("[FP-Plan] %s : bras de vidange : place libre depuis %.1f s, %s", name, (now - hold.freeAt) / 1000,
                    self.pipeWanted and "goulotte ressortie" or "goulotte laissée rentrée (plus demandée)"))
                if self.pipeWanted then
                    self:pipeSetRaw(true)
                end
            end
        end
        return
    end
    if not self:pipeIsOut() then
        return
    end
    local bar, root = self:pipeBar()
    if bar == nil then
        return
    end
    local hit = self:pipeBarHit(bar, root, { 0, 1, 0 })
    if debugOn() and now - (self.pipeLogAt or -1e9) >= FieldWorkTaskPipe.LOG_MS then
        self.pipeLogAt = now
        print(string.format("[FP-Capteur] %s : bras de vidange sorti, barre de %.1f m : %s", name,
            sqrt((bar[4] - bar[1]) ^ 2 + (bar[6] - bar[3]) ^ 2), hit ~= nil and ("contact " .. tostring(hit)) or "rien"))
    end
    if hit ~= nil and abs(self:speed()) >= FieldWorkTaskPipe.MIN_KMH then
        self.pipeHold = { bar = bar, root = root, at = now }
        self.pipeWanted = true
        self:pipeSetRaw(false)
        print(string.format("[FP-Plan] %s : bras de vidange : contact avec %s : goulotte rentrée en roulant (%.1f km/h)", name, tostring(hit), abs(self:speed())))
    end
end

local baseSetPipe = GM.setPipe
if baseSetPipe ~= nil then
    -- commande directe (sans la retenue du contact)
    function GM:pipeSetRaw(open)
        return baseSetPipe(self, open)
    end

    -- la récolte demande le bras : retenu rentré tant que sa place touche
    function GM:setPipe(open)
        self.pipeWanted = open == true
        if open == true and self.pipeHold ~= nil and FieldWorkTaskPipe.ON then
            return
        end
        return baseSetPipe(self, open)
    end

    local baseDrive = GM.drive
    function GM:drive(dt, ...)
        local ok, err = pcall(self.pipeContactUpdate, self)
        if not ok and not self.pipeErrLogged then
            self.pipeErrLogged = true
            print(string.format("[FP-Plan] bras de vidange : erreur du capteur de contact (%s)", tostring(err)))
        end
        return baseDrive(self, dt, ...)
    end
end

return FP
