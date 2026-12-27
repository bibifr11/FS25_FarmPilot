-- [morceau] Below : hauteur de la caisse sous le bras. Suite de RootHarvesterArm.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADRootArm = nil end -- [morceau]
local fpp = FarmPilotParts.RootHarvesterArm -- [morceau]
local log, vehicleName, terrainAt, rootNodeOf, meters, rootOf = fpp.log, fpp.vehicleName, fpp.terrainAt, fpp.rootNodeOf, fpp.meters, fpp.rootOf -- [morceau]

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

-- De combien le bras descend, du bout vers la machine, sur ses BELOW_IN premiers mètres : d'après les axes de ses
-- éléments, lus sur les noeuds. Sert entre deux mesures par rayons, et pour une position seulement essayée (que les
-- rayons ne voient pas) : dessous du bras = bout du bras - (st.b0 + drop), st.b0 recalé à chaque mesure.
function ADRootArm.drop(combine, st)
    local base = AutoDrive.getPipeRoot(combine)
    local tx, ty = localToLocal(AutoDrive.getDischargeNode(combine), base, 0, 0, 0)
    local out = tx >= 0 and 1 or -1
    local drop = 0
    local ps, py = 0, ty -- point d'avant : distance vers la machine depuis le bout du bras, hauteur
    local far = (st.belowIn or ADRootArm.BELOW_IN) + ADRootArm.endBack(combine) -- [FP benne-bout-reel-du-bras] depuis le bout réel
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
    local first, last = -math.floor(((st.belowIn or ADRootArm.BELOW_IN) + ADRootArm.endBack(combine)) / 0.1 + 0.5), math.floor(ADRootArm.BELOW_OUT / 0.1 + 0.5) -- [FP benne-bout-reel-du-bras]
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
