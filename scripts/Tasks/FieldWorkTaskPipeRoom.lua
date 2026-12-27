-- [morceau] Room : place pour vider et recul de secours. Suite de FieldWorkTaskPipe.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskPipe -- [morceau]
local FP, FH, safe, debugOn = fpp.FP, fpp.FH, fpp.safe, fpp.debugOn -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]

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
