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
FP.CROWN = 2.0          -- m ajoutés de chaque côté et au bout de la barre : couronne d'un arbre (seul le tronc a une collision)
FP.AHEAD = 15           -- m regardés devant le bras sorti : obstacle fixe vu là = écart de la machine (FieldWorkTaskFieldAvoid)
FP.AHEAD_MS = 250       -- ms entre deux lectures devant le bras
FP.AHEAD_CLEAR = 1.0    -- m laissés entre le bout du bras et le bord touché de l'obstacle après l'écart (17/12 : 2.5 -> 1.0, écart abusif)
FP.AHEAD_STEP = 0.5     -- m : tranches de la boîte devant le bras pour trouver le bord intérieur de l'obstacle
FP.MIN_KMH = 0.5        -- km/h : contact compté seulement en roulant
-- [FP Capteur-distance-cote] capteur de distance du côté du bras (rayons en travers, mémoire des troncs vus)
FP.SIDE_MS = 250        -- ms entre deux lectures
FP.SIDE_STEP = 1.5      -- m entre deux rayons (en long)
FP.SIDE_BACK = 6        -- m regardés derrière le pied du bras (retour sur la ligne après l'obstacle)
FP.SIDE_PROBES = 5      -- sondes au sol au bout du bras (bras au-dessus du bord du champ ?)
FP.SIDE_HOLD_MS = 15000 -- ms gardé allumé après le dernier bord vu (angles du champ)
FP.SIDE_NEAR = 30       -- m : tronc en mémoire plus près = gardé allumé (écart en cours)
FP.SIDE_AHEAD = 27      -- m regardés devant le bras (19/12 : 17 ne couvrait pas les 18 m du retour sur la ligne)
FP.SIDE_EXTRA = 4       -- m regardés au-delà du bout du bras (+ couronne)
FP.SIDE_GRID = 0.5      -- m : une case de mémoire par tronc vu
FP.SIDE_KEEP_MS = 90000 -- ms gardés en mémoire
FP.SIDE_KEEP_DIST = 80  -- m : plus loin de la machine = oublié
FP.SIDE_MAX = 400       -- points en mémoire au plus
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

-- [FP-DEBUT arracheuse-bouge-benne]
-- (19/12) bande du tracteur et de sa benne sous la goulotte sans culture debout (sol récolté : la benne peut y rouler ;
-- petites plaques oubliées comptées libres, comme les bennes : FieldParkModule.lua) ; même bande que FP.room
function FP.cropFree(task, x, z, hx, hz, size)
    local P = ADFieldPark
    local ps = PS()
    if P == nil or P.hasGrowingCrop == nil or ps == nil or ps.pipe == nil then
        return true
    end
    local half = size ~= nil and size.half or FP.ROOM_HALF
    local front = size ~= nil and size.front or FP.ROOM_FRONT
    local back = size ~= nil and size.back or FP.ROOM_BACK
    local pipe = ps.pipe(task)
    local lx, lz = hz, -hx -- gauche du cap
    local off = pipe.side * pipe.lateral
    local nu = max(1, math.ceil((front + back) / FP.ROOM_STEP))
    local nv = max(1, math.ceil(2 * half / FP.ROOM_STEP))
    local cache = {}
    for i = 0, nu do
        local u = (pipe.along or 0) - back + (front + back) * i / nu
        for j = 0, nv do
            local v = off - half + 2 * half * j / nv
            local px, pz = x + hx * u + lx * v, z + hz * u + lz * v
            local crop, fruit = safe(P.hasGrowingCrop, px, pz)
            if crop == true and not (P.isCropIsland ~= nil and safe(P.isCropIsland, fruit, px, pz, cache) == true) then
                return false
            end
        end
    end
    return true
end
-- [FP-FIN arracheuse-bouge-benne]

-- premier endroit libre derrière, sur la trace : points du recul (du plus proche au plus loin) et distance, ou nil + raison
function FP.findBack(task, h, needCropFree)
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
                if dist >= FP.BACK_MIN and FP.room(task, p.x, p.z, dx, dz, h.pipeSize) == true
                    and (not needCropFree or FP.cropFree(task, p.x, p.z, dx, dz, h.pipeSize)) then -- [FP arracheuse-bouge-benne]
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
-- [FP-DEBUT arracheuse-bouge-benne]
    -- (19/12) arracheuse pleine, benne coincée (« bouge », harvester.ad.fpMoveRequest, EmptyHarvesterTaskStuck.lua) :
    -- recul sur sa trace (sol récolté) jusqu'à une place libre ET sans culture debout sous la goulotte, une fois par
    -- demande ; la benne recalcule son chemin ; vidée : retour en avant sur sa trace (comme la place libre plus bas)
    local req = task.vehicle ~= nil and task.vehicle.ad ~= nil and task.vehicle.ad.fpMoveRequest or nil
    if req ~= nil and h.pipeMoveReqFor ~= req.since and ADRootHarvester ~= nil and ADRootHarvester.isRoot ~= nil
        and safe(ADRootHarvester.isRoot, task.vehicle) == true and abs(io:speed()) <= FieldWorkTask.STOPPED_KMH then
        h.pipeMoveReqFor = req.since
        local who = tostring(req.unloader ~= nil and req.unloader.getName ~= nil and safe(req.unloader.getName, req.unloader) or "?")
        if io:isDischarging() then
            log("%s : benne %s coincée (« bouge ») : vidage en cours, la machine ne bouge pas", task:name(), who)
            return false
        end
        if task.geo ~= nil and task.geo.trailed then
            log("%s : benne %s coincée (« bouge ») : récolteuse traînée, pas de recul, attend ici", task:name(), who)
            return false
        end
        FP.roomSize(task, h)
        local pts, dist = FP.findBack(task, h, true)
        if pts == nil then
            log("%s : benne %s coincée (« bouge ») : pas de recul possible (%s), attend ici", task:name(), who, tostring(dist))
            return false
        end
        local fwd = {}
        for i = #pts, 1, -1 do
            fwd[#fwd + 1] = pts[i]
        end
        h.pipeBackFor = h.waitStart
        h.pipeTriedFor = h.waitStart
        h.pipeFwd = fwd
        h.pipeMove = { pts = pts, reverse = true, dist = dist }
        if h.pipe == true then
            h.pipe = false
            io:setPipe(false)
        end
        log("%s : benne %s coincée (« bouge », %d essais sans chemin, benne en %.0f, %.0f) : goulotte rentrée, recul de %.0f m sur sa trace jusqu'à une place libre sans culture sous la goulotte",
            task:name(), who, tonumber(req.failures) or 0, tonumber(req.x) or 0, tonumber(req.z) or 0, dist)
        return true
    end
-- [FP-FIN arracheuse-bouge-benne]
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
    if CollisionFlag ~= nil and CollisionFlag.getHasGroupFlagSet ~= nil and CollisionFlag.VEHICLE ~= nil then
        local okV, isV = pcall(CollisionFlag.getHasGroupFlagSet, id, CollisionFlag.VEHICLE)
        if okV and isV == true then
            return true -- [FP Bras-vidange-arbre] pièce de véhicule (la machine elle-même, masque DEFAULT)
        end
    end
    if GM.isTriggerNode ~= nil and GM.isTriggerNode(id) then
        return true -- [FP Bras-vidange-arbre] zone de détection
    end
    if FPPlanBorder ~= nil and FPPlanBorder.isPlant ~= nil and FPPlanBorder.isPlant(id, o) then
        return true
    end
    if o == nil and ADSensor ~= nil and ADSensor.isElementBlockingVehicle ~= nil and not ADSensor:isElementBlockingVehicle(id) then
        return true -- panneau, déclencheur
    end
    self.pipeHitName = o ~= nil and tostring(o.getName ~= nil and safe(o.getName, o) or "?") or tostring(getName(id))
    local okP, hx, _, hz = pcall(getWorldTranslation, id)
    if okP and hx ~= nil then
        self.pipeHitX, self.pipeHitZ = hx, hz -- [FP Bras-vidange-ecart] position du tronc touché
    end
    return false
end

-- [FP Bras-vidange-ecart] état du bras pour le journal : état actuel / visé, changement vers « rentré » permis par le jeu
function GM:pipeStateText()
    local h = self.harvester ~= nil and self:harvester() or nil
    local sp = h ~= nil and h.spec_pipe or nil
    if sp == nil then
        return "bras illisible"
    end
    local allowed = h.getIsPipeStateChangeAllowed ~= nil and safe(h.getIsPipeStateChangeAllowed, h, 1)
    return string.format("bras état %s (visé %s, %s états), rentrer permis par le jeu : %s, sorti : %s", tostring(sp.currentState), tostring(sp.targetState),
        tostring(sp.numStates or (type(sp.pipeStates) == "table" and #sp.pipeStates) or "?"), tostring(allowed), tostring(self:pipeIsOut()))
end

-- barre (repère de la machine) contre les objets fixes : nom de l'objet touché ou nil
-- [FP-DEBUT Capteur-boite-buse] (20/12, boîte du tapis à plat, gonflée et décalée du tapis réel) boîte posée sur le
-- tapis réel : du pied (1er noeud du bras) à la buse (point de vidange), inclinée comme lui, relue à chaque lecture ;
-- la couronne (CROWN) reste dans la détection, autour du même tapis ; la boîte dessinée est le tapis lui-même
function GM:pipeTapisBox(bar, root)
    local ax, ay, az = localToWorld(root, bar[1], bar[2], bar[3])
    local bx, by, bz = localToWorld(root, bar[4], bar[5], bar[6])
    local dx, dy, dz = bx - ax, by - ay, bz - az
    local len = sqrt(dx * dx + dz * dz)
    local l3 = sqrt(len * len + dy * dy)
    if l3 < 0.5 then -- [FP Capteur-bras-suit] longueur en pente : un bras relevé est presque vertical
        return nil
    end
    return { cx = (ax + bx) / 2, cy = (ay + by) / 2, cz = (az + bz) / 2, rx = -math.atan2(dy, len), ry = math.atan2(dx, dz),
        ux = dx / l3, uy = dy / l3, uz = dz / l3, hl = l3 / 2 }
end

function GM:pipeTapisDraw(t, r, g, b)
    if t ~= nil and debugOn() and DebugUtil ~= nil and DebugUtil.drawOverlapBox ~= nil then
        DebugUtil.drawOverlapBox(t.cx, t.cy, t.cz, t.rx, t.ry, 0, FieldWorkTaskPipe.BAR_HALF, FieldWorkTaskPipe.BAR_HALF, t.hl, r, g, b)
    end
end

function GM:pipeBarHit(bar, root, color)
    local t = self:pipeTapisBox(bar, root)
    if t == nil or overlapBox == nil or CollisionFlag == nil then
        return nil
    end
    -- [FP Bras-vidange-arbre] la couronne n'a pas de collision, seul le tronc en a : CROWN de chaque côté et au bout ;
    -- masque DEFAULT en plus (arbres et objets posés sur la carte)
    local crown = FieldWorkTaskPipe.CROWN or 0
    local h = crown / 2
    local hw = FieldWorkTaskPipe.BAR_HALF + crown
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0) + (CollisionFlag.BUILDING or 0)
    self.pipeHitName = nil
    overlapBox(t.cx + t.ux * h, t.cy + t.uy * h, t.cz + t.uz * h, t.rx, t.ry, 0, hw, FieldWorkTaskPipe.BAR_HALF_Y, t.hl + h, "pipeCb", self, mask, true, true, true, true)
    local hit = self.pipeHitName ~= nil
    if color ~= nil then
        self:pipeTapisDraw(t, hit and 1 or color[1], hit and 0 or color[2], hit and 0 or color[3])
    end
    return self.pipeHitName
end
-- [FP-FIN Capteur-boite-buse]

-- [FP-DEBUT Bras-vidange-ecart] (16/12, Varitron 470 champ 56 : arbre du bord au niveau du tapis, sur le côté ; le
-- capteur du tapis le voyait mais la machine ne se décalait pas, tapis contre le tronc, roues qui patinent) boîte
-- devant le bras sorti, de sa barre à AHEAD m devant ; tronc vu là, du côté du bras et à portée : écart demandé à la
-- tâche (io.pipeAhead, pris par FieldWorkTaskFieldAvoid) de quoi laisser AHEAD_CLEAR m entre le bout du bras et le tronc
function GM:pipeAheadUpdate(bar, root, name)
    local FPp = FieldWorkTaskPipe
    local now = g_time or 0
    if now - (self.pipeAheadAt or -1e9) < FPp.AHEAD_MS or abs(self:speed()) < FPp.MIN_KMH then
        -- (17/12, boîte qui clignotait : dessinée seulement à la lecture, toutes les AHEAD_MS) dernière boîte redessinée
        -- à chaque image, à sa place dans le repère de la machine
        local b = self.pipeAheadBox
        if b ~= nil and debugOn() and DebugUtil ~= nil and DebugUtil.drawOverlapBox ~= nil then
            local bx, by, bz = localToWorld(root, b.lx, b.ly, b.lz)
            local fx, _, fz = localToWorld(root, 0, b.ly, 1)
            local ox, _, oz = localToWorld(root, 0, b.ly, 0)
            local r, g, bl = GM.sensorColor("bras", b.hit) -- [FP Capteurs-familles]
            DebugUtil.drawOverlapBox(bx, by, bz, 0, math.atan2(fx - ox, fz - oz), 0, b.ex, b.ey, b.ez, r, g, bl)
            local tx, ty, tz = localToWorld(root, b.lx, b.ly + b.ey + 0.3, b.lz + b.ez)
            GM.sensorLabel(self.vehicle, "zone bras", tx, ty, tz, "Zone du bras", "bras", b.hit)
        end
        return
    end
    self.pipeAheadAt = now
    local f0 = FPp.BAR_FROM
    local ix, iz = bar[1] + (bar[4] - bar[1]) * f0, bar[3] + (bar[6] - bar[3]) * f0
    local ex, ez = bar[4], bar[6]
    local side = ex >= 0 and 1 or -1
    local xIn, xOut = min(ix * side, ex * side), max(ix * side, ex * side) + FPp.CROWN
    local up = self.pipeRaised ~= nil and self:pipeRaised()
    if up then
        xIn = 0 -- [FP Capteur-bras-suit] bras relevé au-dessus de la machine : regardé depuis l'axe
    end
    local zFront = max(iz, ez) + FPp.BAR_HALF + FPp.CROWN
    local lcx, lcz = side * (xIn + xOut) / 2, zFront + FPp.AHEAD / 2
    local cy = (bar[2] + bar[5]) / 2
    local wx, wy, wz = localToWorld(root, lcx, cy, lcz)
    local fx, _, fz = localToWorld(root, 0, cy, 1)
    local ox, _, oz = localToWorld(root, 0, cy, 0)
    local ry = math.atan2(fx - ox, fz - oz)
    local hy = FPp.BAR_HALF_Y + abs(bar[5] - bar[2]) / 2
    local mask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0) + (CollisionFlag.BUILDING or 0)
    self.pipeHitName, self.pipeHitX, self.pipeHitZ = nil, nil, nil
    overlapBox(wx, wy, wz, 0, ry, 0, (xOut - xIn) / 2, hy, FPp.AHEAD / 2, "pipeCb", self, mask, true, true, true, true)
    self.pipeAheadBox = { lx = lcx, ly = cy, lz = lcz, ex = (xOut - xIn) / 2, ey = hy, ez = FPp.AHEAD / 2, hit = self.pipeHitName ~= nil }
    if debugOn() and DebugUtil ~= nil and DebugUtil.drawOverlapBox ~= nil then
        local hit = self.pipeHitName ~= nil
        local r, g, bl = GM.sensorColor("bras", hit) -- [FP Capteurs-familles]
        DebugUtil.drawOverlapBox(wx, wy, wz, 0, ry, 0, (xOut - xIn) / 2, hy, FPp.AHEAD / 2, r, g, bl)
    end
    if self.pipeHitName == nil then
        return
    end
    -- (17/12, 1.7.1.4 : « LOD0 vu à 1.0 m de l'axe », écart de 6 m, capteur AV « rien » : la position prise était
    -- l'origine de l'objet touché, pas l'endroit touché ; pour une haie ou un groupe d'arbres elle est ailleurs)
    -- bord intérieur de l'obstacle = tranche (en long) la plus proche de l'axe qui touche, puis le plus près devant
    -- dans cette tranche
    local hitName = self.pipeHitName
    local step = FPp.AHEAD_STEP
    local function sliceHit(x0, x1, z0, z1)
        local sx, sy, sz = localToWorld(root, side * (x0 + x1) / 2, cy, (z0 + z1) / 2)
        self.pipeHitName = nil
        overlapBox(sx, sy, sz, 0, ry, 0, (x1 - x0) / 2, hy, (z1 - z0) / 2, "pipeCb", self, mask, true, true, true, true)
        return self.pipeHitName ~= nil
    end
    local xEdge = nil
    local x = xIn
    while x < xOut - 1e-3 do
        if sliceHit(x, min(x + step, xOut), zFront, zFront + FPp.AHEAD) then
            xEdge = x
            break
        end
        x = x + step
    end
    if xEdge == nil then
        return
    end
    local zEdge = zFront + FPp.AHEAD
    local z = zFront
    while z < zFront + FPp.AHEAD - 1e-3 do
        if sliceHit(xEdge, min(xEdge + step, xOut), z, min(z + 2 * step, zFront + FPp.AHEAD)) then
            zEdge = z
            break
        end
        z = z + 2 * step
    end
    self.pipeHitName = hitName
    local lx, lz = xEdge, zEdge
    -- [FP Capteur-distance-cote] (18/12, 1.7.2.2 champ 56 : bord lu 2,2 puis 1,7 / 3,2 / 4,7 m d'une lecture à
    -- l'autre) bord intérieur = le plus proche de l'axe parmi tous les troncs vus dans la boîte (mémoire), pas une
    -- seule tranche
    local mx, mz, nSeen = self:pipeSideNearest(root, side, xIn, xOut, zFront, zFront + FPp.AHEAD)
    if mx ~= nil and mx < lx then
        lx, lz = mx, mz
    end
    local tx, _, tz = localToWorld(root, side * (xEdge + step / 2), cy, zEdge + step)
    local need = abs(ex) + FPp.BAR_HALF + FPp.AHEAD_CLEAR - lx
    -- partie qui doit passer : le bras, compté depuis le point de conduite de la tâche (tractorPose)
    local px, pz, phx, phz = self:tractorPose()
    local bwx, _, bwz = localToWorld(root, ex, cy, max(iz, ez) + FPp.BAR_HALF)
    local lead = (bwx - px) * phx + (bwz - pz) * phz
    if now - (self.pipeAheadLogAt or -1e9) >= 1000 then
        self.pipeAheadLogAt = now
        print(string.format("[FP-Plan] %s : bras de vidange : %s vu à %.1f m devant le bras, bord intérieur à %.1f m de l'axe (bout du bras à %.1f m) : écart de %.1f m demandé%s",
            name, tostring(self.pipeHitName), lz - (max(iz, ez) + FPp.BAR_HALF), lx, abs(ex), max(need, 0),
            up and string.format(" (bras relevé, regardé de %.1f à %.1f m de haut)", cy - hy, cy + hy) or "")) -- [FP Capteur-bras-suit]
    end
    if need > 0 then
        -- [FP Ecart-mesure-ligne] bord intérieur de l'obstacle (monde) et portée du bras : l'écart est recalculé sur la
        -- ligne du plan par FieldWorkTaskFieldAvoid (machine de travers : la boîte, dans l'axe de la machine, se trompe)
        local edx, _, edz = localToWorld(root, side * lx, cy, lz)
        self.pipeAhead = { what = "devant", x = tx, z = tz, r = 1.0, minDv = need, lead = lead, src = "bras de vidange", t = now,
            side = side, seen = nSeen or 0, -- [FP Capteur-distance-cote] côté du bras, troncs vus dans la boîte
            edgeX = edx, edgeZ = edz, reach = abs(ex) + FPp.BAR_HALF, lxAxis = lx }
    end
end
-- [FP-FIN Bras-vidange-ecart]

-- [FP-DEBUT Capteur-distance-cote] (18/12, 1.7.2.2 Varitron 470 champ 56, arbres du bord : écart lancé sur une seule
-- lecture du bord, puis plus rien regardé pendant l'écart ni au retour sur la ligne, la machine finit dans les arbres
-- suivants) capteur de distance du côté du bras : rayons en travers de la machine, tous les SIDE_STEP m, de SIDE_BACK m
-- derrière le pied du bras jusqu'à SIDE_AHEAD m devant le bras, en bas, au milieu et en haut du bras. Chaque tronc
-- touché est gardé en mémoire (position au sol) : la mesure ne dépend plus d'une seule lecture et reste connue quand
-- la machine s'est décalée ou revient sur sa ligne.
function GM:pipeSideCb(id, x, y, z, distance)
    local keepName = self.pipeHitName
    self.pipeHitName = nil
    self:pipeCb(id)
    if self.pipeHitName ~= nil and distance ~= nil and (self.pipeSideDist == nil or distance < self.pipeSideDist) then
        self.pipeSideDist = distance
    end
    self.pipeHitName = keepName
    return true
end

function GM:pipeSideRay(x, y, z, dx, dz, len)
    self.pipeSideDist = nil
    if raycastAll ~= nil then
        raycastAll(x, y, z, dx, 0, dz, len, "pipeSideCb", self, self.pipeSideMask)
    elseif raycastClosest ~= nil then
        raycastClosest(x, y, z, dx, 0, dz, len, "pipeSideCb", self, self.pipeSideMask)
    end
    return self.pipeSideDist
end

function GM:pipeSideScan(bar, root, name)
    local FPp = FieldWorkTaskPipe
    local now = g_time or 0
    local rays = self.pipeSideRays
    if rays ~= nil and debugOn() and drawDebugLine ~= nil then
        for _, r in ipairs(rays) do
            local cr, cg, cb = GM.sensorColor("bras", r[7]) -- [FP Capteurs-familles]
            drawDebugLine(r[1], r[2], r[3], cr, cg, cb, r[4], r[5], r[6], cr, cg, cb)
        end
    end
    if now - (self.pipeSideAt or -1e9) < FPp.SIDE_MS or abs(self:speed()) < FPp.MIN_KMH or CollisionFlag == nil
        or (raycastAll == nil and raycastClosest == nil) then
        return
    end
    self.pipeSideAt = now
    self.pipeSideMask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0) + (CollisionFlag.BUILDING or 0)
    local ex = bar[4]
    local side = ex >= 0 and 1 or -1
    local iz, ez = bar[3], bar[6]
    local reach = abs(ex) + FPp.BAR_HALF
    self.pipeSideSide, self.pipeSideReach = side, reach
    local zFrom = min(iz, ez) - FPp.SIDE_BACK
    -- (19/12, 1.7.2.6 : « retour pas encore mesuré (regardé 15 m sur 18) » à chaque essai, la machine restait décalée
    -- et zigzaguait) regardé SIDE_AHEAD m devant le bras : couvre tout le retour sur la ligne
    local zTo = max(iz, ez) + FPp.BAR_HALF + FPp.SIDE_AHEAD
    local len = reach + FPp.CROWN + FPp.SIDE_EXTRA
    local yBar = (bar[2] + bar[5]) / 2
    -- (19/12 : marge de 30 cm au bord) rayons en bas, au milieu et en haut du bras : bord de l'obstacle à toute la
    -- hauteur que le bras balaie ; plus bas (muret, clôture que le bras survole) ne compte pas
    local hyB = FPp.BAR_HALF_Y + abs(bar[5] - bar[2]) / 2
    local heights = { yBar - hyB, yBar, yBar + hyB }
    if self.pipeRaised ~= nil and self:pipeRaised() then
        heights = { yBar - hyB, yBar - hyB / 2, yBar, yBar + hyB / 2, yBar + hyB } -- [FP Capteur-bras-suit] bras relevé : plus haut, plus de rayons
    end
    local x0 = 0.3
    local dx, _, dz = localDirectionToWorld(root, side, 0, 0)
    local dl = sqrt(dx * dx + dz * dz)
    if dl < 1e-6 then
        return
    end
    dx, dz = dx / dl, dz / dl
    local pts = self.pipeSidePts or {}
    self.pipeSidePts = pts
    -- (19/12) rayons tirés seulement quand le bras passe au-dessus du bord : 1er tour de fourrière, puis tours suivants
    -- si la coupe ne couvre pas la portée du bras. Sondes au sol au bout du bras + couronne, le long du
    -- bras ; une sonde hors du champ de la machine = bras au bord. Lu sur le bord du champ (pas le cap de la machine) et
    -- gardé SIDE_HOLD_MS après (angles), et tant qu'un tronc en mémoire est à moins de SIDE_NEAR m
    local hot = self:pipeSideNearBorder(root, side, reach + FPp.CROWN, max(iz, ez), zTo)
    if hot then
        self.pipeSideHotAt = now
    end
    local mxx, _, mzz = getWorldTranslation(root)
    local near = false
    for _, p in pairs(pts) do
        if (p.x - mxx) ^ 2 + (p.z - mzz) ^ 2 < FPp.SIDE_NEAR ^ 2 then
            near = true
            break
        end
    end
    local active = hot or near or now - (self.pipeSideHotAt or -1e9) < FPp.SIDE_HOLD_MS
    if active ~= self.pipeSideActive then
        self.pipeSideActive = active
        if debugOn() then
            print(string.format("[FP-Capteur] %s : capteur de côté %s", name, active and "allumé (bras au-dessus du bord du champ)"
                or "coupé (bras au-dessus du champ déjà dégagé)"))
        end
    end
    if not active then
        -- rien à voir au-dessus du champ : zone comptée comme regardée (retour sur la ligne permis)
        local fx, _, fz = localToWorld(root, 0, (bar[2] + bar[5]) / 2, zTo)
        self.pipeSideFar = { x = fx, z = fz }
        self.pipeSideRays = nil
        self.pipeSideNearestNow = nil
        return
    end
    local newRays, nearest, nHit = {}, nil, 0
    -- rayons décalés d'un tiers de pas à chaque lecture : un tronc fin entre deux rayons est vu à la lecture suivante
    self.pipeSidePhase = ((self.pipeSidePhase or 0) + 1) % 3
    local z = zFrom + FPp.SIDE_STEP * self.pipeSidePhase / 3
    while z <= zTo + 1e-3 do
        local ox, oy, oz = localToWorld(root, side * x0, yBar, z)
        local best = nil
        for _, hy in ipairs(heights) do
            local rx, ry, rz = localToWorld(root, side * x0, hy, z)
            local d = self:pipeSideRay(rx, ry, rz, dx, dz, len)
            if d ~= nil and (best == nil or d < best) then
                best = d
            end
        end
        local hx, hz = ox + dx * (best or len), oz + dz * (best or len)
        newRays[#newRays + 1] = { ox, oy, oz, hx, oy, hz, best ~= nil }
        if best ~= nil then
            nHit = nHit + 1
            local d = x0 + best
            if nearest == nil or d < nearest then
                nearest = d
            end
            local g = FPp.SIDE_GRID
            local key = floor(hx / g) .. ":" .. floor(hz / g)
            if pts[key] == nil then
                self.pipeSideN = (self.pipeSideN or 0) + 1
            end
            pts[key] = { x = hx, z = hz, t = now }
        end
        z = z + FPp.SIDE_STEP
    end
    self.pipeSideRays = newRays
    local fx, _, fz = localToWorld(root, 0, yBar, zTo)
    self.pipeSideFar = { x = fx, z = fz } -- bout de la zone regardée, sur l'axe
    -- oubli : vieux, loin, ou trop nombreux (les plus vieux d'abord)
    local mx, _, mz = getWorldTranslation(root)
    local n = 0
    for k, p in pairs(pts) do
        if now - p.t > FPp.SIDE_KEEP_MS or (p.x - mx) ^ 2 + (p.z - mz) ^ 2 > FPp.SIDE_KEEP_DIST ^ 2 then
            pts[k] = nil
        else
            n = n + 1
        end
    end
    while n > FPp.SIDE_MAX do
        local oldK, oldT = nil, nil
        for k, p in pairs(pts) do
            if oldT == nil or p.t < oldT then
                oldK, oldT = k, p.t
            end
        end
        pts[oldK] = nil
        n = n - 1
    end
    self.pipeSideCount = n
    self.pipeSideNearestNow = nearest
    if debugOn() and now - (self.pipeSideLogAt or -1e9) >= FPp.LOG_MS then
        self.pipeSideLogAt = now
        print(string.format("[FP-Capteur] %s : capteur de côté (%s) : %d rayons sur %.0f m, %d touchent, plus proche à %s de l'axe (bout du bras à %.1f m), %d troncs en mémoire",
            name, side > 0 and "gauche" or "droite", #newRays, zTo - zFrom, nHit,
            nearest ~= nil and string.format("%.1f m", nearest) or "rien", reach, n))
    end
end

-- bras au-dessus du bord : une sonde au sol à « lat » m de l'axe (côté du bras), de z0 à z1 (repère de la machine),
-- hors du champ où est la machine
function GM:pipeSideNearBorder(root, side, lat, z0, z1)
    if FPPlanBorder == nil or FPPlanBorder.fieldAt == nil then
        return true
    end
    local mx, _, mz = getWorldTranslation(root)
    local here = FPPlanBorder.fieldAt(mx, mz)
    if here == nil then
        return true
    end
    local n = FieldWorkTaskPipe.SIDE_PROBES
    for i = 0, n - 1 do
        local z = z0 + (z1 - z0) * i / max(n - 1, 1)
        local px, _, pz = localToWorld(root, side * lat, 0, z)
        if FPPlanBorder.fieldAt(px, pz) ~= here then
            return true
        end
    end
    return false
end

-- tronc en mémoire le plus proche de l'axe dans la boîte [xIn, xOut] x [z0, z1] (repère de la machine, côté du bras) :
-- x, z dans ce repère et nombre de troncs dans la boîte ; nil si aucun
function GM:pipeSideNearest(root, side, xIn, xOut, z0, z1)
    local pts = self.pipeSidePts
    if pts == nil or worldToLocal == nil then
        return nil
    end
    local _, ry, _ = getWorldTranslation(root)
    local bx, bz, n = nil, nil, 0
    for _, p in pairs(pts) do
        local lx, _, lz = worldToLocal(root, p.x, ry, p.z)
        lx = lx * side
        if lx >= xIn - 1e-3 and lx <= xOut and lz >= z0 and lz <= z1 then
            n = n + 1
            if bx == nil or lx < bx then
                bx, bz = lx, lz
            end
        end
    end
    return bx, bz, n
end

-- pour l'écart (FieldWorkTaskFieldAvoid) : place libre pour le bras quand l'axe de la machine suit le segment A -> B.
-- Renvoie la marge (m) entre le bout du bras et le tronc le plus gênant du côté du bras (négative = le bras touche,
-- nil = rien en mémoire de ce côté), puis x, z de ce tronc, le nombre de troncs regardés, et la distance depuis A
-- (le long de A -> B) jusqu'où le capteur a déjà regardé : au-delà, rien n'est connu, donc pas libre. lead : m dont le bras
-- est devant le point A/B (le tronc compte s'il est à côté du bras pendant le trajet) ; side : côté du bras (+1 gauche,
-- -1 droite), sinon celui lu au dernier passage.
function GM:pipeLineClearance(ax, az, bx, bz, lead, side)
    local pts = self.pipeSidePts
    local reach = self.pipeSideReach
    side = side or self.pipeSideSide
    if pts == nil or reach == nil or side == nil then
        return nil
    end
    local ux, uz = bx - ax, bz - az
    local L = sqrt(ux * ux + uz * uz)
    if L < 1e-3 then
        ux, uz, L = 0, 0, 0
    else
        ux, uz = ux / L, uz / L
    end
    -- côté gauche de la direction (x local +1 = gauche dans le repère du jeu : normale (uz, -ux))
    local nx, nz = uz * side, -ux * side
    lead = lead or 0
    local FPp = FieldWorkTaskPipe
    local best, wx, wz, n = nil, nil, nil, 0
    for _, p in pairs(pts) do
        local u = (p.x - ax) * ux + (p.z - az) * uz - lead
        local s = (p.x - ax) * nx + (p.z - az) * nz
        if u >= -FPp.CROWN and u <= L + FPp.CROWN and s > 0 and s <= reach + FPp.CROWN + FPp.SIDE_EXTRA then
            n = n + 1
            local c = s - reach
            if best == nil or c < best then
                best, wx, wz = c, p.x, p.z
            end
        end
    end
    local seen = nil
    if self.pipeSideFar ~= nil then
        seen = (self.pipeSideFar.x - ax) * ux + (self.pipeSideFar.z - az) * uz - lead
    end
    return best, wx, wz, n, seen
end
-- [FP-FIN Capteur-distance-cote]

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
        if not hold.checked and now - hold.at >= 1000 then
            hold.checked = true -- [FP Bras-vidange-ecart] le jeu a-t-il rentré le bras ?
            print(string.format("[FP-Plan] %s : bras de vidange : 1 s après l'ordre de rentrer : %s", name, self:pipeStateText()))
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
        if debugOn() then -- [FP Capteur-boite-buse] boîte qui suit le tapis pendant qu'il bouge (dessin seul)
            local bm, rm = self:pipeBar()
            if bm ~= nil then
                self:pipeTapisDraw(self:pipeTapisBox(bm, rm), GM.sensorColor("machine")) -- [FP Capteurs-familles]
            end
        end
        return
    end
    local bar, root = self:pipeBar()
    if bar == nil then
        return
    end
    local hit = self:pipeBarHit(bar, root, GM.SENSOR_COLORS.machine) -- [FP Capteurs-familles]
    if debugOn() then
        local lx, ly, lz = localToWorld(root, bar[4], bar[5] + 0.5, bar[6])
        GM.sensorLabel(self.vehicle, "bras", lx, ly, lz, string.format("Bras : %.1f m de haut", bar[5]), "machine", hit ~= nil)
    end
    self:pipeSideScan(bar, root, name) -- [FP Capteur-distance-cote] aussi pendant l'écart et au retour sur la ligne
    if hit == nil then
        self:pipeAheadUpdate(bar, root, name) -- [FP Bras-vidange-ecart]
    end
    if debugOn() and now - (self.pipeLogAt or -1e9) >= FieldWorkTaskPipe.LOG_MS then
        self.pipeLogAt = now
        print(string.format("[FP-Capteur] %s : bras de vidange sorti, barre de %.1f m (+%.1f m couronne) : %s", name,
            sqrt((bar[4] - bar[1]) ^ 2 + (bar[6] - bar[3]) ^ 2), FieldWorkTaskPipe.CROWN or 0, hit ~= nil and ("contact " .. tostring(hit)) or "rien")
            .. string.format(" ; pied à %.1f m de l'axe et %.1f m de haut, bout à %.1f m et %.1f m%s", abs(bar[1]), bar[2], abs(bar[4]), bar[5],
                self.pipeFold ~= nil and (self.pipeFoldArm ~= nil and ", bras relevé" or ", tapis replié (place dépliée lue)") or "")) -- [FP Capteur-bras-suit]
    end
    -- [FP Bras-vidange-ecart] (16/12, 1.7.1.1 : Varitron 470 « bras état 1 (visé 1, 1 états) » : le tapis n'a qu'un
    -- état dans le jeu, il ne se rentre pas) bras à un seul état : pas d'ordre de rentrer, seul l'écart le protège
    local hv = self.harvester ~= nil and self:harvester() or nil
    local spp = hv ~= nil and hv.spec_pipe or nil
    local nStates = spp ~= nil and tonumber(spp.numStates or (type(spp.pipeStates) == "table" and #spp.pipeStates)) or nil
    if hit ~= nil and nStates ~= nil and nStates <= 1 then
        -- [FP arracheuse-repli-tapis] tapis replié par FarmPilot (FieldWorkTaskPipeFold.lua) : rien de plus ici
        if self.pipeFoldAble ~= nil and self:pipeFoldAble() then
            return
        end
        if now - (self.pipeOneLogAt or -1e9) >= 2000 then
            self.pipeOneLogAt = now
            print(string.format("[FP-Plan] %s : bras de vidange : contact avec %s, bras à un seul état dans le jeu (ne se rentre pas) : pas d'ordre de repli", name, tostring(hit)))
        end
        return
    end
    if hit ~= nil and abs(self:speed()) >= FieldWorkTaskPipe.MIN_KMH then
        self.pipeHold = { bar = bar, root = root, at = now }
        self.pipeWanted = true
        self:pipeSetRaw(false)
        print(string.format("[FP-Plan] %s : bras de vidange : contact avec %s : goulotte rentrée en roulant (%.1f km/h) ; %s", name, tostring(hit), abs(self:speed()), self:pipeStateText()))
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
