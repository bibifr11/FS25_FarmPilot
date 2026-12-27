-- [morceau] Path : glissement, hauteur libre, entrée et dégagement. Suite de VehicleSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.VehicleSense -- [morceau]
local V, atan2, safe, debugOn, log, driverName = fpp.V, fpp.atan2, fpp.safe, fpp.debugOn, fpp.log, fpp.driverName -- [morceau]
local store, rootOf, alive, groundY, sheetOf = fpp.store, fpp.rootOf, fpp.alive, fpp.groundY, fpp.sheetOf -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]
V.log = log

local function worldMask()
    local f = CollisionFlag
    return (f.DEFAULT or 0) + (f.STATIC_OBJECT or 0) + (f.TREE or 0) + (f.BUILDING or 0) + (f.VEHICLE or 0) + (f.DYNAMIC_OBJECT or 0)
end

-- ------------------------------------------------------------------------------------------------------------
-- Patinage
-- ------------------------------------------------------------------------------------------------------------
-- roues du véhicule conduit : glissement du jeu (0 à 1, le plus fort), vitesse des roues (km/h, la plus forte),
-- vitesse au sol (km/h)
function V.slipRead(root)
    local spec = root.spec_wheels
    if type(spec) ~= "table" or type(spec.wheels) ~= "table" then
        return nil
    end
    local game, rim
    -- vitesse des roues : seulement là où la physique tourne (roues créées dans le moteur)
    local physics = root.isServer ~= false and root.isAddedToPhysics ~= false
    for _, wl in ipairs(spec.wheels) do
        local ph = wl.physics
        if type(ph) == "table" and ph.hasGroundContact ~= false then
            local ni = ph.netInfo
            if type(ni) == "table" and type(ni.slip) == "number" and (game == nil or ni.slip > game) then
                game = ni.slip
            end
            if physics and not V.noAxleSpeed and getWheelShapeAxleSpeed ~= nil and wl.node ~= nil and type(ph.wheelShape) == "number"
                and ph.wheelShape ~= 0 and ph.wheelShapeCreated ~= false and type(ph.radius) == "number" then
                local ok, w = pcall(getWheelShapeAxleSpeed, wl.node, ph.wheelShape)
                if not ok or type(w) ~= "number" then
                    -- refusée par le jeu : une seule erreur possible, plus jamais appelée
                    V.noAxleSpeed = true
                    print("[FP-Capteur] patinage : vitesse des roues illisible, plus lue (le glissement du jeu suffit)")
                else
                    local kmh = abs(w) * ph.radius * 3.6
                    if rim == nil or kmh > rim then
                        rim = kmh
                    end
                end
            end
        end
    end
    return game, rim, abs((root.lastSpeedReal or 0) * 3600)
end

function V.slipTick(root, s, now, ds)
    local game, rim, ground = V.slipRead(root)
    if game == nil and rim == nil then
        return
    end
    local own
    if rim ~= nil and rim >= V.SLIP_KMH then
        own = max(0, (rim - ground) / rim)
    end
    -- le glissement du jeu fait foi ; sans lui, la comparaison des vitesses
    local slip = game or own or 0
    local p = s.slip
    if p == nil then
        p = { n = 0 }
        s.slip = p
    end
    p.value, p.game, p.own, p.rim, p.ground, p.at = slip, game, own, rim, ground, now
    if debugOn() and ground > 0.5 and now - (p.debugAt or -1e9) >= V.SLIP_DEBUG_MS then
        p.debugAt = now
        print(string.format("[FP-Capteur] %s : glissement lu dans le jeu %s, vitesses comparées %s (roues %s km/h, sol %.1f km/h)", driverName(root),
            game ~= nil and string.format("%.2f", game) or "illisible", own ~= nil and string.format("%.2f", own) or "illisible",
            rim ~= nil and string.format("%.1f", rim) or "?", ground))
    end
    if slip >= V.SLIP_ON then
        p.lowAt = nil
        p.highAt = p.highAt or now
        if p.ep == nil and now - p.highAt >= V.SLIP_MS then
            p.n = p.n + 1
            p.ep = { t0 = p.highAt, max = slip, dist = 0, quiet = p.n > V.SLIP_LOG }
            if not p.ep.quiet then
                local pitch = 0
                local node = rootOf(root)
                if alive(node) and localDirectionToWorld ~= nil then
                    local _, fy = localDirectionToWorld(node, 0, 0, 1)
                    pitch = math.deg(math.asin(max(-1, min(1, fy or 0))))
                end
                log("%s : patine depuis %.1f s : glissement %d %% (%s), roues à %s km/h pour %.1f km/h au sol, pente %+.0f°", driverName(root),
                    (now - p.highAt) / 1000, floor(slip * 100 + 0.5), game ~= nil and "lu dans le jeu" or "vitesses comparées",
                    rim ~= nil and string.format("%.1f", rim) or "?", ground, pitch)
            end
        end
    else
        p.highAt = nil
        if p.ep ~= nil and slip < V.SLIP_OFF then
            p.lowAt = p.lowAt or now
            if now - p.lowAt >= V.SLIP_END_MS then
                if not p.ep.quiet then
                    log("%s : ne patine plus après %.1f s : glissement au plus %d %%, %.1f m avancés pendant ce temps", driverName(root),
                        (p.lowAt - p.ep.t0) / 1000, floor(p.ep.max * 100 + 0.5), p.ep.dist)
                end
                p.last, p.ep, p.lowAt = p.ep, nil, nil
            end
        else
            p.lowAt = nil
        end
    end
    if p.ep ~= nil then
        p.ep.max, p.ep.dist = max(p.ep.max, slip), p.ep.dist + ds
    end
end

-- Lecture. Glissement (0 à 1), vitesse des roues (km/h ou nil), vitesse au sol (km/h), ms depuis le début du
-- patinage (nil : ne patine pas), source (« jeu » ou « vitesses ») ; nil jamais lu
function V.slip(vehicle)
    local st = store(vehicle)
    local p = st ~= nil and st.vs ~= nil and st.vs.slip or nil
    if p == nil or p.at == nil then
        return nil
    end
    return p.value, p.rim, p.ground, p.ep ~= nil and ((g_time or 0) - p.ep.t0) or nil, p.game ~= nil and "jeu" or "vitesses"
end

-- ------------------------------------------------------------------------------------------------------------
-- Hauteur libre sur le trajet
-- ------------------------------------------------------------------------------------------------------------
-- points du trajet devant le véhicule : { x, z, dx, dz (sens du trajet), d (m depuis le véhicule) }
local function pathAhead(root, x, z, hx, hz)
    local pts = {}
    local dpm = type(root.ad) == "table" and root.ad.drivePathModule or nil
    local wps, idx
    if type(dpm) == "table" and dpm.getWayPoints ~= nil then
        local ok, a, b = pcall(dpm.getWayPoints, dpm)
        if ok then
            wps, idx = a, b
        end
    end
    if type(wps) == "table" and type(idx) == "number" and wps[idx] ~= nil then
        local px, pz, d, nextAt = x, z, 0, V.HEAD_STEP
        for i = idx, #wps do
            local w = wps[i]
            if type(w) ~= "table" or w.x == nil or w.z == nil then
                break
            end
            local seg = sqrt((w.x - px) ^ 2 + (w.z - pz) ^ 2)
            if seg > 0.01 then
                local ux, uz = (w.x - px) / seg, (w.z - pz) / seg
                while nextAt <= d + seg and nextAt <= V.HEAD_AHEAD do
                    local f = nextAt - d
                    pts[#pts + 1] = { x = px + ux * f, z = pz + uz * f, dx = ux, dz = uz, d = nextAt }
                    nextAt = nextAt + V.HEAD_STEP
                end
                d = d + seg
                px, pz = w.x, w.z
            end
            if d >= V.HEAD_AHEAD then
                break
            end
        end
    end
    if #pts == 0 then
        -- pas de trajet lisible : tout droit devant
        local d = V.HEAD_STEP
        while d <= V.HEAD_AHEAD do
            pts[#pts + 1] = { x = x + hx * d, z = z + hz * d, dx = hx, dz = hz, d = d }
            d = d + V.HEAD_STEP
        end
    end
    return pts
end

-- hauteur de la chaussée sous les roues du véhicule de tête (nil sans roues lisibles)
local function wheelGround(root)
    local spec = root.spec_wheels
    if type(spec) ~= "table" or type(spec.wheels) ~= "table" then
        return nil
    end
    local sum, n = 0, 0
    for _, wl in ipairs(spec.wheels) do
        local ph = wl.physics
        if wl.node ~= nil and alive(wl.node) and type(ph) == "table" and ph.positionZ ~= nil then
            local _, y = localToWorld(wl.node, ph.positionX or 0, ph.positionY or 0, ph.positionZ)
            sum, n = sum + y - (tonumber(ph.radius) or 0.5), n + 1
        end
    end
    return n > 0 and sum / n or nil
end

-- un objet dans le volume au-dessus de la chaussée, entre a et b m de haut ? vrai, nom ; off = décalage à gauche de
-- l'axe (ensemble plus large d'un côté)
local function headBox(own, p, y, hw, off, a, b)
    local r = V.far
    r.own, r.found, r.name = own, false, nil
    overlapBox(p.x + p.dz * off, y + (a + b) / 2, p.z - p.dx * off, 0, atan2(p.dx, p.dz), 0, hw, (b - a) / 2, V.HEAD_STEP / 2, "onBox", r, worldMask(), true, true, true, true)
    return r.found, r.name
end

function V.headTick(root, s, now, x, y, z, hx, hy, hz, kmh)
    if now - (s.headAt or -1e9) < V.HEAD_MS then
        return
    end
    s.headAt = now
    if kmh < V.HEAD_KMH or CollisionFlag == nil or raycastAll == nil or overlapBox == nil then
        return
    end
    local h = s.head
    if h == nil then
        h = { cells = {}, order = {}, said = {}, saidN = 0 }
        s.head = h
    end
    local own = s.own or root
    local sum = V.shape(root)
    local sheet = sheetOf(root)
    local height = sum ~= nil and sum.height or (FPPlanBorder ~= nil and FPPlanBorder.heightOf ~= nil and safe(FPPlanBorder.heightOf, root)) or V.H_DEFAULT
    local hw = (sum ~= nil and sum.width or sheet.w) / 2
    local off = sum ~= nil and (sum.left - sum.right) / 2 or 0
    -- chaussée attendue devant : celle des roues, prolongée avec la pente du véhicule
    local base = wheelGround(root) or groundY(x, z)
    local flat = sqrt(hx * hx + hz * hz)
    local rise = flat > 1e-3 and hy / flat or 0
    local f = CollisionFlag
    local groundMask = (f.TERRAIN or 0) + (f.ROAD or 0) + (f.DEFAULT or 0) + (f.STATIC_OBJECT or 0) + (f.BUILDING or 0)
    local best, bestName, bestPt
    for _, p in ipairs(pathAhead(root, x, z, hx, hz)) do
        local key = floor(p.x / V.HEAD_CELL) .. ":" .. floor(p.z / V.HEAD_CELL)
        local c = h.cells[key]
        if c == nil or now - c.at > V.HEAD_AGAIN then
            local fresh = c == nil
            c = nil
            -- chaussée sous ce point : rayon vers le bas ; à défaut le terrain s'il est à la hauteur attendue
            local r = V.far
            r.best, r.y = nil, nil
            local expected = base + rise * p.d
            raycastAll(p.x, expected + V.HEAD_START, p.z, 0, -1, 0, 2 * V.HEAD_START + 1.5 + 0.1 * p.d, "onGround", r, groundMask)
            local sy = r.y
            if sy == nil then
                local ty = groundY(p.x, p.z)
                if abs(ty - expected) <= 1.5 then
                    sy = ty
                end
            end
            if sy == nil then
                h.cells[key] = nil
            else
                c = { y = sy, at = now }
                local hit, name = headBox(own, p, c.y, hw, off, V.HEAD_FROM, V.HEAD_UP)
                if hit then
                    if headBox(own, p, c.y, hw, off, V.HEAD_FROM, V.HEAD_FROM + V.HEAD_LOW) then
                        c.side = true -- objet posé au sol dans la largeur : affaire des capteurs d'obstacle
                    else
                        local lo, hi = V.HEAD_FROM + V.HEAD_LOW, V.HEAD_UP
                        while hi - lo > V.HEAD_PRECISION do
                            local mid = (lo + hi) / 2
                            local got, nm = headBox(own, p, c.y, hw, off, V.HEAD_FROM, mid)
                            if got then
                                hi, name = mid, nm or name
                            else
                                lo = mid
                            end
                        end
                        c.free, c.name = lo, name
                    end
                end
                h.cells[key] = c
                if fresh then
                    h.order[#h.order + 1] = key
                    if #h.order > V.HEAD_KEEP then
                        h.cells[table.remove(h.order, 1)] = nil
                    end
                end
            end
        end
        if c ~= nil and c.free ~= nil then
            if best == nil or c.free < best then
                best, bestName, bestPt = c.free, c.name, p
            end
            local nm = tostring(c.name or "?")
            local said = h.said[nm]
            if not c.logged and c.free < height + V.HEAD_NOTE
                and (said == nil or abs(said.free - c.free) >= V.HEAD_SAME or now - said.at > V.HEAD_SAME_MS) then
                if said == nil then
                    if h.saidN >= 50 then
                        h.said, h.saidN = {}, 0
                    end
                    h.saidN = h.saidN + 1
                end
                h.said[nm] = { free = c.free, at = now }
                local margin = c.free - height
                log("%s : hauteur libre %.2f m sous %s, à %.0f m devant sur le trajet ; l'ensemble fait %.2f m de haut : %s", driverName(root), c.free,
                    nm, p.d, height,
                    margin >= V.HEAD_MARGIN and string.format("passe avec %.2f m de marge", margin) or (margin >= 0
                        and string.format("passe à %.0f cm près", margin * 100) or string.format("ne passe pas, il manque %.2f m", -margin)))
            end
            c.logged = true
        end
    end
    h.height, h.at = height, now
    h.free, h.name, h.dist = best, bestName, bestPt ~= nil and bestPt.d or nil
end

-- Lecture. Hauteur libre la plus basse sur le trajet devant (m, nil : rien au-dessus sur HEAD_AHEAD m), nom de
-- l'objet, distance (m), hauteur de l'ensemble (m), âge de la lecture (ms) ; nil jamais lu (dans un champ : pas lu)
function V.headroom(vehicle)
    local st = store(vehicle)
    local h = st ~= nil and st.vs ~= nil and st.vs.head or nil
    if h == nil or h.at == nil then
        return nil
    end
    return h.free, h.name, h.dist, h.height, (g_time or 0) - h.at
end

-- ------------------------------------------------------------------------------------------------------------
-- Passage d'entrée du champ
-- ------------------------------------------------------------------------------------------------------------
-- un objet dans la bande du côté (lx, lz), entre 0 et b m de l'axe, sur le dernier mètre roulé ? vrai, nom
local function sideBox(own, x, y, z, fx, fz, lx, lz, b)
    local r = V.far
    r.own, r.found, r.name = own, false, nil
    local back = V.ENTRY_STEP / 2
    overlapBox(x - fx * back + lx * b / 2, y + (V.ENTRY_LOW + V.ENTRY_HIGH) / 2, z - fz * back + lz * b / 2, 0, atan2(fx, fz), 0, b / 2,
        (V.ENTRY_HIGH - V.ENTRY_LOW) / 2, back + 0.05, "onBox", r, worldMask(), true, true, true, true)
    return r.found, r.name
end

-- place libre d'un côté de l'axe (m) : objet le plus proche sur le dernier mètre roulé, ou marche du terrain (talus,
-- fossé)
local function sideFree(own, x, z, fx, fz, lx, lz)
    local best, name = V.ENTRY_RANGE, nil
    local gy = groundY(x, z)
    local hit, nm = sideBox(own, x, gy, z, fx, fz, lx, lz, V.ENTRY_RANGE)
    if hit then
        local lo, hi = 0, V.ENTRY_RANGE
        name = nm
        while hi - lo > V.ENTRY_PRECISION do
            local mid = (lo + hi) / 2
            local got, n2 = sideBox(own, x, gy, z, fx, fz, lx, lz, mid)
            if got then
                hi, name = mid, n2 or name
            else
                lo = mid
            end
        end
        best = lo
    end
    local prev = gy
    local o = 0.5
    while o < best do
        local y = groundY(x + lx * o, z + lz * o)
        if abs(y - prev) >= V.ENTRY_BANK then
            best, name = o - 0.25, y > prev and "talus" or "fossé"
            break
        end
        prev = y
        o = o + 0.5
    end
    return best, name
end

local function entryLine(root, e, list)
    -- au plus près de l'axe de chaque côté, et passage le plus étroit, sur toutes les mesures
    local res = { at = g_time or 0, samples = #list }
    for _, m in ipairs(list) do
        if res.left == nil or m.l < res.left then
            res.left, res.leftName = m.l, m.ln
        end
        if res.right == nil or m.r < res.right then
            res.right, res.rightName = m.r, m.rn
        end
        if res.width == nil or m.l + m.r < res.width then
            res.width, res.x, res.z = m.l + m.r, m.x, m.z
        end
    end
    if res.width == nil then
        return
    end
    local sum = V.shape(root)
    local half = sheetOf(root).w / 2
    local alone = { left = half, right = half, width = 2 * half }
    local folded, unfolded = sum ~= nil and sum.folded or alone, sum ~= nil and sum.unfolded or alone
    -- m qui manquent de chaque côté pour passer avec la marge (0 = passe)
    local function lack(w)
        return max(0, w.left + V.ENTRY_MARGIN - res.left), max(0, w.right + V.ENTRY_MARGIN - res.right)
    end
    local function fits(w)
        local l, r = lack(w)
        return l <= 0 and r <= 0
    end
    local function size(w)
        if abs(w.left - w.right) < 0.2 then
            return string.format("%.2f m", w.width)
        end
        return string.format("%.2f m : %.2f à gauche et %.2f à droite de l'axe", w.width, w.left, w.right)
    end
    local function missing(w)
        local l, r = lack(w)
        local t = {}
        if l > 0 then
            t[#t + 1] = string.format("%.2f m à gauche", l)
        end
        if r > 0 then
            t[#t + 1] = string.format("%.2f m à droite", r)
        end
        return "il manque " .. table.concat(t, " et ") .. string.format(" avec %.2f m de marge", V.ENTRY_MARGIN)
    end
    local function side(d, n)
        return d >= V.ENTRY_RANGE and string.format("rien à moins de %.0f m", V.ENTRY_RANGE) or string.format("%s à %.2f m", tostring(n or "objet"), d)
    end
    res.vehicleWidth, res.foldedWidth, res.unfoldedWidth = sum ~= nil and sum.width or alone.width, folded.width, unfolded.width
    res.folded, res.unfolded = folded, unfolded
    res.okFolded, res.okUnfolded = fits(folded), fits(unfolded)
    local verdict
    if unfolded.width - folded.width < 0.2 then
        verdict = res.okFolded and string.format("passe (%s)", size(folded))
            or string.format("ne passe pas sur cet axe (%s), %s", size(folded), missing(folded))
    elseif res.okUnfolded then
        verdict = string.format("passe replié (%s) et déplié (%s)", size(folded), size(unfolded))
    elseif res.okFolded then
        verdict = string.format("passe replié (%s), pas déplié (%s)", size(folded), size(unfolded))
    else
        verdict = string.format("ne passe pas sur cet axe, même replié (%s), %s", size(folded), missing(folded))
    end
    e.last = res
    log("%s : entrée du champ : passage le plus étroit %.2f m ; au plus près de l'axe : à gauche %s, à droite %s (%d mesures sur les %d derniers mètres) : %s",
        driverName(root), res.width, side(res.left, res.leftName), side(res.right, res.rightName), #list, V.ENTRY_KEEP + V.ENTRY_AFTER, verdict)
end

function V.entryTick(root, s, now, x, z, hx, hz, ds, kmh, onField)
    local e = s.entry
    if e == nil then
        e = { list = {}, acc = 0, odo = 0, was = onField }
        s.entry = e
    end
    e.odo = e.odo + ds
    -- entrée : hors champ puis dans un champ
    if onField and e.was == false and e.pending == nil and now - (e.lineAt or -1e9) >= V.ENTRY_GAP_MS and #e.list >= 3 then
        e.pending = 0
    end
    e.was = onField
    local measuring = (not onField or e.pending ~= nil) and kmh <= V.ENTRY_KMH
    if measuring and CollisionFlag ~= nil and overlapBox ~= nil then
        e.acc = e.acc + ds
        if e.acc >= V.ENTRY_STEP then
            e.acc = 0
            local lx, lz = hz, -hx
            local own = s.own or root
            local l, ln = sideFree(own, x, z, hx, hz, lx, lz)
            local r, rn = sideFree(own, x, z, hx, hz, -lx, -lz)
            e.list[#e.list + 1] = { x = x, z = z, l = l, r = r, ln = ln, rn = rn, odo = e.odo }
        end
    end
    -- seuls les derniers mètres roulés comptent (pas une mesure prise plus loin sur la route)
    while e.list[1] ~= nil and e.odo - e.list[1].odo > V.ENTRY_KEEP + V.ENTRY_AFTER do
        table.remove(e.list, 1)
    end
    if e.pending ~= nil then
        e.pending = e.pending + ds
        if e.pending >= V.ENTRY_AFTER or not onField then
            e.pending, e.lineAt = nil, now
            entryLine(root, e, e.list)
            e.list = {}
        end
    elseif onField and #e.list > 0 then
        e.list = {}
    end
end

-- Lecture. Dernier passage d'entrée mesuré : { at, x, z (endroit le plus étroit), width (m, le plus étroit), left,
-- right (m libres au plus près de l'axe), leftName, rightName, vehicleWidth, foldedWidth, unfoldedWidth, folded, unfolded
-- ({ left, right, width } de l'ensemble depuis l'axe du tracteur), okFolded, okUnfolded, samples } ; nil sans entrée mesurée
function V.entryPassage(vehicle)
    local st = store(vehicle)
    local e = st ~= nil and st.vs ~= nil and st.vs.entry or nil
    return e ~= nil and e.last or nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Dégagement des machines de champ
-- ------------------------------------------------------------------------------------------------------------
-- lance la mesure : mètres roulables pour cinq braquages, en avant et en recul (un calcul par regard) ; le résultat
-- se lit avec V.lastClearance une seconde plus tard
function V.clearanceStart(root, why)
    local st = store(root)
    if st == nil or FPClearSense == nil or FPClearSense.roll == nil then
        return false
    end
    st.clearJob = { why = tostring(why or "à la demande"), rolls = {}, i = 0, real = true }
    return true
end

local function rollText(r)
    local t = r.free >= V.CLEAR_DIST and string.format("%d m et plus", V.CLEAR_DIST) or string.format("%.2f m (%s)", r.free, tostring(r.name or "?"))
    if r.crop ~= nil and r.crop < r.free then
        t = t .. string.format(", culture à %.2f m", r.crop)
    end
    return t
end

-- braquages : tout droit, puis mi-braquage et à fond de chaque côté ; chacun en avant puis en recul
local CLEAR_STEER = { 0, 0, 0.5, 0.5, -0.5, -0.5, 1, 1, -1, -1 }

function V.clearTick(root, s, now, task)
    local st = store(root)
    -- arrêt d'une tâche de champ sur un obstacle : mesure lancée d'office
    local state = type(task) == "table" and type(task.io) == "table" and task.state or nil
    local stopped = state ~= nil and V.CLEAR_STATES[state] == true
    if state ~= s.clearState then
        s.clearState, s.clearSince, s.clearN, s.clearDone = state, now, 0, false
    end
    if stopped and st.clearJob == nil then
        local due
        if not s.clearDone then
            due = now - s.clearSince >= V.CLEAR_AFTER and now - (s.clearAt or -1e9) >= V.CLEAR_MIN_MS
        else
            due = s.clearN < V.CLEAR_REDOS and now - s.clearAt >= V.CLEAR_REDO
        end
        if due then
            local why = state
            if s.clearDone then
                s.clearN = s.clearN + 1
                why = state .. ", toujours arrêté"
            elseif type(task.blockedReason) == "string" then
                why = state .. " : " .. task.blockedReason
            end
            s.clearAt, s.clearDone = now, true
            V.clearanceStart(root, why)
        end
    end
    local job = st.clearJob
    if job == nil then
        return
    end
    local C = FPClearSense
    local frac = CLEAR_STEER[job.i + 1]
    if frac == nil then
        st.clearJob = nil
        local was = C.realBox
        C.realBox = job.real
        local around = C.around ~= nil and safe(C.around, root) or nil
        C.realBox = was
        local best
        for _, r in ipairs(job.rolls) do
            r.reach = r.crop ~= nil and min(r.crop, r.free) or r.free
            if best == nil or r.reach > best.reach then
                best = r
            end
        end
        st.clear = { at = now, why = job.why, rolls = job.rolls, around = around, best = best, maxDeg = job.maxDeg, real = job.real,
            contact = job.contact }
        local t = {}
        for k = 1, #job.rolls, 2 do
            local a, b = job.rolls[k], job.rolls[k + 1]
            if a ~= nil and b ~= nil then
                local nm = a.deg == 0 and "tout droit" or string.format("%s à %.0f°", a.deg > 0 and "à gauche" or "à droite", abs(a.deg))
                t[#t + 1] = string.format("%s : %s en avant, %s en recul", nm, rollText(a), rollText(b))
            end
        end
        local ar = ""
        if type(around) == "table" then
            ar = string.format(" ; autour : devant %.2f m, derrière %.2f m, à gauche %.2f m, à droite %.2f m", around.front or 0, around.back or 0,
                around.left or 0, around.right or 0)
        end
        local box = job.real and "gabarit réel" or "fiche du jeu"
        if job.contact ~= nil then
            box = string.format("fiche du jeu, car le gabarit réel touche déjà %s sur place", tostring(job.contact))
        end
        log("%s : dégagement (%s ; %s) : %s%s", driverName(root), job.why, box, table.concat(t, " ; "), ar)
        return
    end
    local dir = job.i % 2 == 0 and 1 or -1
    local deg = frac * (job.maxDeg or 30)
    local was = C.realBox
    C.realBox = job.real
    local ok, free, crop, name, kind, maxDeg = pcall(C.roll, root, deg, dir, V.CLEAR_DIST)
    C.realBox = was
    if not ok or free == nil then
        st.clearJob = nil -- illisible (pas d'ensemble, pas de boîtes de test)
        return
    end
    if job.i == 0 and free <= 0 and job.real then
        -- le gabarit réel touche déjà quelque chose sur place : toutes les distances seraient nulles ; mesure refaite
        -- avec la fiche du jeu
        job.real, job.contact = false, name
        return
    end
    job.i = job.i + 1
    job.maxDeg = job.maxDeg or maxDeg
    job.rolls[#job.rolls + 1] = { deg = deg, dir = dir, free = free, crop = crop, name = name, kind = kind }
end

-- Lecture. Dernier dégagement mesuré : { at, why, real (gabarit réel ou fiche), contact, maxDeg, rolls = { { deg
-- (+ gauche), dir (1 avant, -1 recul), free (m), crop (m avant la culture ou nil), reach (m avant contact ou
-- culture), name, kind } }, around (FPClearSense.around), best (le trajet qui va le plus loin) } ; nil jamais mesuré
function V.lastClearance(vehicle)
    local st = store(vehicle)
    return st ~= nil and st.clear or nil
end
