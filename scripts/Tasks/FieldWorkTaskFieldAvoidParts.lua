-- [morceau] Parts : écart de chaque partie de la machine. Suite de FieldWorkTaskFieldAvoid.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskFieldAvoid -- [morceau]
local FA, log, F, PK, PS, insideSide = fpp.FA, fpp.log, fpp.F, fpp.PK, fpp.PS, fpp.insideSide -- [morceau]
local passLine = fpp.passLine -- [morceau]
local abs, max, min, ceil, sqrt = math.abs, math.max, math.min, math.ceil, math.sqrt -- [morceau]

-- [FP-DEBUT Ecart-par-partie]
-- (24/12, 1.8.0.3 Ventor 4150 champ 56, point 787 : ventre contre un arbre du bord, 10 m derrière la coupe ; obstacle
-- supposé devant la coupe, reprise sur la même ligne, encore dans l'arbre) arracheuse à coupe loin devant : chaque
-- partie mesurée par FPVehicleSense.parts (coupe, ventre, arrière, bras), à sa largeur du moment, est comparée aux
-- objets fixes du radar et de FPVehicleSense.partsNear, le long de la ligne :
-- - une partie va toucher : écart de ce qui manque + PART_CLEAR, fini avant que cette partie arrive à l'objet ;
-- - retour sur la ligne seulement quand la partie la plus en arrière qui gênait a passé le dernier objet ;
-- - contact (machine bloquée) : l'objet est celui que touche la partie, à sa vraie place ; recul sur sa trace, puis écart ;
-- - parties pas mesurées : comme avant.
FA.PART_MS = 250         -- ms entre deux lectures
FA.PART_CLEAR = 0.3      -- m laissés entre une partie et l'objet (même marge que le bras)
FA.PART_TRIG = 0.15      -- m : place restante sous laquelle l'écart est lancé (au-dessus : rien, pas d'écart pour 1 cm)
FA.PART_MAX = 6.0        -- m : objet plus loin que ça de la ligne : ne compte pas
FA.PART_SWEEP_MS = 500   -- ms entre deux lectures de ce que chaque partie toucherait tout droit
FA.PART_RANGE = 28       -- m regardés autour du point de conduite (radar : 20 m autour du centre de la machine)
FA.PART_LOW = 0.9        -- m : demi-pas en hauteur des rayons du radar (objet lu entre deux hauteurs)
FA.PART_AT = 0.05        -- m : partie déjà contre l'objet (texte du journal)
FA.PART_TOUCH = 0.35     -- m : partie à moins que ça d'un objet, machine bloquée = contact
FA.PART_STUCK_MS = 2500  -- ms sans avancer au travail : contact cherché tout de suite (au lieu de 15 s)
FA.PART_ADD = { 0, 0.3, 0.6, 1.0 } -- m ajoutés au décalage si la place ne suffit pas
FA.PART_HELD_MS = 4000   -- ms sans avancer pendant l'écart : machine bloquée
FA.REAR_BACK = 5         -- m : le point de conduite d'une machine à outil derrière revient à sa place sur cette longueur
FA.PART_BOOM_MS = 20000  -- ms : pareil avec une rampe repliable (elle s'arrête pour replier ou ouvrir un bras)
FA.PART_HELD_MAX = 2     -- écarts refaits au plus après un blocage pendant l'écart
FA.TRAIL_STEP = 0.5      -- m entre deux points gardés de la trace du point de conduite
FA.TRAIL_LEN = 30        -- m de trace gardés

FA.FRONT_OBJ = { what = "devant", parts = {} }

-- [FP-DEBUT Ecart-partout]
-- (26/12, 1.8.2.8 OptiTraxx champ 27, point 208 : ventre 2,30 m, coupe 1,74 m ; arbre vu 13,5 m devant, touché 10 s
-- après sans écart : les parties n'étaient lues que pour une coupe à 9,6 m ou plus devant) les parties sont lues pour
-- toutes les machines et tous les outils, tracteur et outils attelés compris. Seule la vigne garde ses propres règles.
FA.TRAIL_LAG = 2         -- outil traîné : décalage fini à ce nombre de longueurs d'attelage avant l'objet (il suit avec retard)
FA.OFFSET_MIN = 0.3      -- m : outil déporté d'au moins ça : le tracteur roule à côté de la ligne, il y reste

function FA.partsOn(task)
    return task.geo ~= nil and task.io ~= nil and (task.opts == nil or task.opts.vineRows == nil)
        and FPVehicleSense ~= nil and FPVehicleSense.parts ~= nil
end

-- place du point de conduite à côté de la ligne en marche normale (m, + gauche) : outil déporté (charrue...)
function FA.rest(task)
    local g = task.geo
    local gx = tonumber(g.gx) or 0
    return not g.cutLeads and task.harvest == nil and abs(gx) >= FA.OFFSET_MIN and -gx or 0
end

-- rampe repliable d'un pulvérisateur ou d'un épandeur : ses bras se replient sur l'obstacle avec leurs propres capteurs
local function isBoom(v)
    return FieldWorkTaskGame ~= nil and FieldWorkTaskGame.endIsBoom ~= nil and FieldWorkTaskGame.endIsBoom(v) == true
end

-- véhicules de l'attelage : la machine, puis ses outils
local function unitsOf(v)
    local list = { v }
    if AutoDrive ~= nil and AutoDrive.getAllImplements ~= nil then
        local ok, tools = pcall(AutoDrive.getAllImplements, v, false)
        for _, o in ipairs(ok and type(tools) == "table" and tools or {}) do
            if o ~= v then
                list[#list + 1] = o
            end
        end
    end
    return list
end
-- [FP-FIN Ecart-partout]

-- parties de la machine dans le repère du point de conduite : { name, z0, z1 (m devant), l, r (m à gauche, à droite),
-- y0, y1 (m au-dessus du sol), unit (véhicule), lag (m de retard d'un outil traîné) } ; nil si la machine n'est pas
-- concernée ou pas mesurée. Rampe repliable d'un pulvérisateur : ses bras ont leurs capteurs, seul le corps compte. Bras sorti (arm) : ses propres capteurs lancent son écart
-- (FieldWorkTaskPipe), il n'est compté que pendant un écart
function FA.parts(task, arm)
    if not FA.partsOn(task) then
        return nil
    end
    local px, pz, hx, hz = task.io:tractorPose()
    local lx, lz = F().left(hx, hz)
    local out = {}
    for _, v in ipairs(unitsOf(task.vehicle)) do
        local ok, list = pcall(FPVehicleSense.parts, v)
        if ok and type(list) == "table" and v.rootNode ~= nil then
            local rx, _, rz = getWorldTranslation(v.rootNode)
            local az, ax = (rx - px) * hx + (rz - pz) * hz, (rx - px) * lx + (rz - pz) * lz
            local tool = v ~= task.vehicle
            local back = false -- nœud racine de l'outil tourné vers l'arrière
            if tool then
                local ux, _, uz = localDirectionToWorld(v.rootNode, 0, 0, 1)
                back = ux * hx + uz * hz < 0
            end
            local boom = isBoom(v)
            local lag = tool and task.geo.trailed and az < 0 and FA.TRAIL_LAG * (tonumber(task.geo.L) or 0) or 0
            for _, p in ipairs(list) do
                if p.zF ~= nil and p.zB ~= nil and p.xL ~= nil and p.xR ~= nil and (arm or p.name ~= "bras") then
                    local q = { name = p.name, z0 = az + p.zB, z1 = az + p.zF, l = ax + p.xL, r = -(ax + p.xR), y0 = p.y0 or 0, y1 = p.y1 or 4,
                        unit = v, lag = lag }
                    if back then
                        q.z0, q.z1, q.l, q.r = az - p.zF, az - p.zB, ax - p.xR, -(ax - p.xL)
                    end
                    if boom then
                        q.l, q.r = min(q.l, FA.BODY_HALF), min(q.r, FA.BODY_HALF)
                    end
                    if q.l + q.r > 0 then
                        out[#out + 1] = q
                    end
                end
            end
        end
    end
    if #out == 0 then
        return nil
    end
    local up = FA.raisedArm(task)
    if up ~= nil then
        out[#out + 1] = up
    end
    return out
end

-- (24/12, 1.8.0.4 : bras relevé dans les branches) bras de vidange relevé : une partie de
-- plus, à sa vraie place et à sa vraie hauteur (repère du point de conduite) ; nil s'il n'est pas relevé
FA.ARM_UP = "bras relevé"
function FA.raisedArm(task)
    local io, P = task.io, FieldWorkTaskPipe
    if P == nil or io.pipeRaised == nil or io.pipeBar == nil or not io:pipeRaised() then
        return nil
    end
    local bar, root = io:pipeBar()
    if bar == nil or root == nil then
        return nil
    end
    local half = P.BAR_HALF or 0.3
    local px, pz, hx, hz = io:tractorPose()
    local lx, lz = F().left(hx, hz)
    local p = { name = FA.ARM_UP, l = -99, r = -99, z0 = 99, z1 = -99, y0 = 99, y1 = 0 }
    for i = 1, 4, 3 do
        local wx, wy, wz = localToWorld(root, bar[i], bar[i + 1], bar[i + 2])
        local z, x = (wx - px) * hx + (wz - pz) * hz, (wx - px) * lx + (wz - pz) * lz
        local t = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
        local y = wy - (t ~= nil and getTerrainHeightAtWorldPos ~= nil and getTerrainHeightAtWorldPos(t, wx, 0, wz) or 0)
        p.l, p.r = max(p.l, x + half), max(p.r, -x + half)
        p.z0, p.z1 = min(p.z0, z - half), max(p.z1, z + half)
        p.y0, p.y1 = min(p.y0, y - half), max(p.y1, y + half)
    end
    return p
end

-- objet vu par le capteur du bras relevé : gardé pour les parties, l'écart est compté pour toute la machine et pas
-- pour le bras seul ; vrai si gardé
FA.ARM_SEEN_MAX = 12
function FA.armSaw(task, pa)
    if pa.edgeX == nil or FA.raisedArm(task) == nil or FA.parts(task) == nil then
        return false
    end
    local px, pz = task.io:tractorPose()
    local keep = {}
    for _, o in ipairs(task.faArmSeen or {}) do
        if (o.x - px) ^ 2 + (o.z - pz) ^ 2 <= FA.PART_RANGE ^ 2 and (o.x - pa.edgeX) ^ 2 + (o.z - pa.edgeZ) ^ 2 > 1 then
            keep[#keep + 1] = o
        end
    end
    if #keep >= FA.ARM_SEEN_MAX then
        table.remove(keep, 1)
    end
    keep[#keep + 1] = { x = pa.edgeX, z = pa.edgeZ, part = FA.ARM_UP, what = "objet vu par le bras relevé" }
    task.faArmSeen = keep
    return true
end

-- objets fixes connus autour de la machine : carte du radar + objets les plus proches de chaque partie + objets que
-- chaque partie toucherait tout droit (vus sur le volume de la partie, même minces ou bas)
function FA.partObjects(task)
    local io = task.io
    local px, pz = io:tractorPose()
    local out = {}
    if io.radarAround ~= nil then
        for _, c in ipairs(io:radarAround(px, pz, FA.PART_RANGE)) do
            if c.kind == "fixe" then
                out[#out + 1] = { x = c.x, z = c.z, lo = (c.lo or 0) - FA.PART_LOW, hi = (c.hi or 0) + FA.PART_LOW, what = c.name }
            end
        end
    end
    if FPVehicleSense ~= nil and FPVehicleSense.partsNear ~= nil then
        local ok, near = pcall(FPVehicleSense.partsNear, task.vehicle, 2.0)
        if ok and type(near) == "table" then
            for _, n in ipairs(near) do
                if n.x ~= nil and n.z ~= nil and n.vehicle ~= nil and isBoom(n.vehicle) then
                    out[#out + 1] = { x = n.x, z = n.z, what = n.what } -- objet connu, mais pas un contact de la machine
                elseif n.x ~= nil and n.z ~= nil then
                    out[#out + 1] = { x = n.x, z = n.z, part = n.part, unit = n.vehicle, what = n.what, dist = n.dist }
                end
            end
        end
    end
    if FPVehicleSense ~= nil and FPVehicleSense.partsSweep ~= nil then
        local now = io:now()
        if now - (task.faSweepAt or -1e9) >= FA.PART_SWEEP_MS then
            task.faSweepAt = now
            local ok, hits = pcall(FPVehicleSense.partsSweep, task.vehicle, FA.PART_RANGE, 0)
            task.faSweep = ok and type(hits) == "table" and hits or nil
        end
        for _, n in ipairs(task.faSweep or {}) do
            if n.x ~= nil and n.z ~= nil then
                out[#out + 1] = { x = n.x, z = n.z, what = n.what, lo = 0, hi = 2 }
            end
        end
    end
    for _, o in ipairs(task.faArmSeen or {}) do
        out[#out + 1] = o
    end
    return out
end

-- (x, z) -> abscisse et côté (+ gauche) sur la ligne de l'écart (la même que alongLine)
local function onLine(line, fr, x, z)
    local bu, bv = PK().toLine(fr, x, z)
    if bu <= 0 or #line < 2 then
        return bu, bv
    end
    local best = nil
    for i = 1, #line do
        local e = line[i]
        local lim = i < #line and line[i + 1].s - e.s or 1e9
        local t = (x - e.x) * e.dx + (z - e.z) * e.dz
        if e.s + lim > 0 then
            local lx, lz = F().left(e.dx, e.dz)
            local s = (x - e.x) * lx + (z - e.z) * lz
            local out = t < 0 and -t or (t > lim and t - lim or 0)
            if best == nil or out + abs(s) * 1e-3 < best - 1e-6 then
                best, bu, bv = out + abs(s) * 1e-3, e.s + max(0, min(t, lim)), s
            end
        end
    end
    return bu, bv
end

-- parties qui passeraient à moins de clear m d'un objet quand le point de conduite roule de uFrom à uTo sur la ligne,
-- décalé de vOf(u) ; lead = m de la coupe devant (elle tient la ligne, la machine est rigide). Liste triée du premier
-- au dernier objet touché : { u, v (objet), side (côté de l'objet), need (m qui manquent), part, o }
local function partConflicts(parts, objs, line, fr, uFrom, uTo, vOf, clear)
    local out = {}
    local reach = FA.PART_MAX -- [FP Ecart-partout] outil plus large que ça : regardé jusqu'à son bord
    for _, p in ipairs(parts) do
        reach = max(reach, max(p.l, p.r) + 1)
    end
    for _, o in ipairs(objs) do
        local u, v = onLine(line, fr, o.x, o.z)
        if abs(v) <= reach then
            local worst, front, back = nil, nil, nil
            for _, p in ipairs(parts) do
                if (o.part == nil or (o.part == p.name and (o.unit == nil or p.unit == nil or o.unit == p.unit))) and (o.lo == nil or (o.lo <= p.y1 and o.hi >= p.y0)) then
                    local a, b = max(uFrom, u - p.z1), min(uTo, u - p.z0)
                    if a <= b then
                        local gap = -1
                        for _, ut in ipairs({ a, (a + b) / 2, b }) do
                            local d = v - vOf(ut, max(p.z0, min(p.z1, u - ut)))
                            local need = d >= 0 and p.l + clear - d or p.r + clear + d
                            gap = max(gap, need)
                            if worst == nil or need > worst.need then
                                worst = { u = u, v = v, side = d >= 0 and 1 or -1, need = need, part = p, o = o }
                            end
                        end
                        if gap > 0 then -- toutes les parties trop près : de la plus en avant à la plus en arrière
                            front, back = max(front or -99, p.z1 + (p.lag or 0)), min(back or p.z0, p.z0)
                        end
                    end
                end
            end
            if worst ~= nil and worst.need > 0 then
                worst.front, worst.back = front, back
                out[#out + 1] = worst
            end
        end
    end
    table.sort(out, function(a, b) return a.u < b.u end)
    return out
end

-- sol permis sous une bande (les obstacles sont comptés à part, partie par partie) ; trace : la machine vient d'y
-- passer (recul), seul le milieu est relu
-- [FP Ecart-partout] sol lu au point même : la case de 2 m gardée par PS.ground refuse jusqu'à 2 m en dedans du bord
local function groundHere(task, x, z)
    local io = task.io
    if io.groundAt == nil then
        return PS().ground(task, x, z)
    end
    return io:groundAt(x, z) or false
end

local function groundFree(task, pts, half, noCrop, trace)
    for _, p in ipairs(pts) do
        local lx, lz = F().left(p.dx, p.dz)
        for _, off in ipairs({ -half, 0, half }) do
            local x, z = p.x + lx * off, p.z + lz * off
            if (off == 0 or not trace) and groundHere(task, x, z) == false then
                return false, "hors du champ (champ voisin, eau, bord)"
            end
            if noCrop and PS().crop(task, x, z) == true then
                return false, "culture debout"
            end
        end
    end
    return true
end

-- repère et ligne pour les parties : morceau du plan où est la coupe, point de conduite projeté dessus ; k du plan
local function partFrame(task, k)
    local wps = task.wps
    k = max(2, min(k or task.idx, #wps))
    local a, b = wps[k - 1], wps[k]
    local dx, dz, l = F().norm(b.x - a.x, b.z - a.z)
    if l == nil or l < 1e-3 then
        return nil
    end
    local px, pz = task.io:tractorPose()
    local fr0 = PK().frameAt(a.x, a.z, dx, dz)
    local u0, v0 = PK().toLine(fr0, px, pz)
    local fx, fz = PK().toWorld(fr0, u0, 0)
    local fr = PK().frameAt(fx, fz, dx, dz)
    return fr, passLine(task, fr, k, 3 * FA.AHEAD), v0, k
end

-- morceau du plan où est la coupe (pendant l'écart, le point en cours du plan n'avance plus)
local function partIndex(task, k0)
    local wps, an = task.wps, task.an
    local ox, oz = task.io:toolPose()
    local k = max(2, k0)
    while k < #wps and an.down[k - 1] and not F().isManeuverPoint(wps[k + 1]) do
        local dx, dz, l = F().norm(wps[k].x - wps[k - 1].x, wps[k].z - wps[k - 1].z)
        if l ~= nil and l > 1e-3 and (ox - wps[k].x) * dx + (oz - wps[k].z) * dz <= 0 then
            break
        end
        k = k + 1
    end
    return k
end

local function lerpOff(v0, lead, rest)
    if lead < 1 then
        -- [FP Ecart-partout] outil derrière : le point de conduite revient à sa place, toute la machine avec lui
        return function(u)
            return rest + (v0 - rest) * math.exp(-max(0, u) / FA.REAR_BACK)
        end
    end
    -- la coupe tient la ligne : l'écart du point de conduite se rattrape en roulant, le reste de la machine suit
    return function(u, z)
        local v = v0 * math.exp(-max(0, u) / max(1, lead))
        return v * (1 - z / max(1, lead))
    end
end

local function partText(c)
    return string.format("%s %s : %s à %.2f m de l'axe, %.2f m de large de ce côté", tostring(c.part.name),
        c.side > 0 and "gauche" or "droite", tostring(c.o.what or "objet"), abs(c.v), c.side > 0 and c.part.l or c.part.r)
end

-- obstacle à éviter pour un ensemble d'objets qui gênent (même côté) : demande d'écart pour FA.build
local function partRequest(parts, list, side)
    local first, last, need, lead, tail, worst = nil, nil, 0, nil, 0, nil
    for _, c in ipairs(list) do
        if c.side == side and (last == nil or c.u - last.u <= FA.AHEAD) then
            first = first or c
            last = c
            lead = max(lead or -99, c.front - (c.u - first.u))
            tail = max(tail, -c.back)
            if c.need > need then
                need, worst = c.need, c
            end
        end
    end
    if first == nil then
        return nil
    end
    return { x = first.o.x, z = first.o.z, r = 0.3, what = "devant", lead = lead, minDv = need, parts = parts, partSide = side,
        tail = tail, lastX = last.o.x, lastZ = last.o.z, src = "capteur " .. tostring(worst.part.name), worst = worst }
end

-- machine au travail sur sa ligne : une partie va-t-elle toucher ? renvoie la demande d'écart, ou nil
function FA.partsLook(task)
    local parts = FA.parts(task) -- état pas encore remesuré : largeurs de l'état d'avant plutôt que rien
    if parts == nil then
        return nil
    end
    local fr, line, v0 = partFrame(task, task.idx)
    if fr == nil then
        return nil
    end
    local lead = -(task.geo.behind or -4)
    local list = partConflicts(parts, FA.partObjects(task), line, fr, 0, FA.PART_RANGE, lerpOff(v0, lead, FA.rest(task)), FA.PART_CLEAR)
    local s = insideSide(task, fr, 5)
    if #list == 0 or s == nil then
        return nil
    end
    local hard = false
    for _, c in ipairs(list) do
        if c.need > FA.PART_CLEAR - FA.PART_TRIG and c.side ~= s then
            hard = true
        end
    end
    local req = hard and partRequest(parts, list, -s) or nil
    if req ~= nil then
        req.touch = req.worst.o.dist ~= nil and req.worst.o.dist <= FA.PART_AT
    end
    return req
end

-- machine bloquée : partie qui touche ; renvoie la demande d'écart et le contact, ou nil
function FA.partsTouch(task)
    local parts = FA.parts(task)
    if parts == nil then
        return nil
    end
    local best = nil
    for _, o in ipairs(FA.partObjects(task)) do
        if o.dist ~= nil and o.dist <= FA.PART_TOUCH and (best == nil or o.dist < best.dist) then
            best = o
        end
    end
    if best == nil then
        return nil
    end
    local fr, line, v0 = partFrame(task, task.idx)
    if fr == nil then
        return nil, best
    end
    local lead = -(task.geo.behind or -4)
    local list = partConflicts(parts, { best }, line, fr, -0.5, FA.PART_RANGE, lerpOff(v0, lead, FA.rest(task)), FA.PART_CLEAR)
    local s = insideSide(task, fr, 5)
    if s == nil or #list == 0 or list[1].side == s then
        return nil, best
    end
    -- les autres objets de la ligne sont passés dans le même écart
    local all = partConflicts(parts, FA.partObjects(task), line, fr, -0.5, FA.PART_RANGE, lerpOff(v0, lead, FA.rest(task)), FA.PART_CLEAR)
    local o = partRequest(parts, all, -s)
    if o ~= nil then
        o.touch = true
    end
    return o, best
end

-- trace du point de conduite : le recul repasse exactement là où la machine vient de passer (une ligne droite ferait
-- balayer la coupe, 10 m devant, sur le côté)
function FA.trail(task)
    local x, z, hx, hz = task.io:tractorPose()
    local t = task.faTrail
    if t == nil then
        t = {}
        task.faTrail = t
    end
    while #t > 0 do
        local l = t[#t]
        local dx, dz = x - l.x, z - l.z
        local d = dx * hx + dz * hz
        if abs(dx * hz - dz * hx) > 3 or d > 3 then
            t = {}
            task.faTrail = t
        elseif d < -0.5 * FA.TRAIL_STEP then
            t[#t] = nil -- la machine a reculé derrière ce point
        elseif d < FA.TRAIL_STEP then
            return
        else
            break
        end
    end
    t[#t + 1] = { x = x, z = z }
    if #t > FA.TRAIL_LEN / FA.TRAIL_STEP then
        table.remove(t, 1)
    end
end

-- points du recul de len m sur la trace, d'ici vers l'arrière ; nil si la trace est trop courte
local function trailBack(task, len)
    local t = task.faTrail
    if t == nil then
        return nil
    end
    local x, z = task.io:tractorPose()
    local pts, s = { { x = x, z = z } }, 0
    for i = #t, 1, -1 do
        local l = sqrt((t[i].x - x) ^ 2 + (t[i].z - z) ^ 2)
        if l >= 0.5 * FA.TRAIL_STEP then
            s = s + l
            x, z = t[i].x, t[i].z
            pts[#pts + 1] = { x = x, z = z }
            if s >= len then
                return pts
            end
        end
    end
    return nil
end

-- machine bloquée pendant l'écart : écart refait d'ici (recul bloqué : sans finir le recul) ; true = pris
function FA.partsHeld(task, c, st, giveUp)
    local now = task.io:now()
    if abs(task.io:speed()) > FieldWorkTask.STOPPED_KMH or st.obsLogged then
        c.partHeld = nil
        return false
    end
    c.partHeld = c.partHeld or now
    if now - c.partHeld < FA.PART_HELD_MS then
        return false
    end
    if now - c.partHeld < FA.PART_BOOM_MS then
        -- [FP Ecart-partout] arrêt pendant le repli ou l'ouverture d'un bras de la rampe : la machine n'est pas bloquée
        for _, v in ipairs(unitsOf(task.vehicle)) do
            if isBoom(v) then
                return false
            end
        end
    end
    c.partHeld = nil
    local req, hit = FA.partsTouch(task)
    local n = (c.held or 0) + 1
    local by = hit ~= nil and string.format("%s contre %s en (%.1f, %.1f)", tostring(hit.part), tostring(hit.what or "un objet"), hit.x, hit.z)
        or "rien vu contre la machine"
    local built, why = nil, "plus d'essai"
    if n <= FA.PART_HELD_MAX and req ~= nil then
        req.moving = st.reverse or nil
        built, why = FA.build(task, req, st.reverse and c.dv or max(req.minDv, c.dv + FA.PART_ADD[2]),
            { k = partIndex(task, c.k), s = c.s, ext = c.ext })
    end
    log("%s : écart : %s : bloquée (%s) : %s", task:name(), tostring(st.label), by,
        built ~= nil and string.format("écart refait à %.1f m (%d/%d)", built.dv, n, FA.PART_HELD_MAX) or tostring(why))
    if built == nil then
        giveUp(task, c, "machine bloquée, " .. by)
        return true
    end
    built.held, built.start = n, c.start
    task.fieldAvoid = built
    return true
end
-- [FP-FIN Ecart-par-partie]
fpp.onLine, fpp.partConflicts, fpp.groundFree, fpp.partIndex, fpp.partText, fpp.partRequest = onLine, partConflicts, groundFree, partIndex, partText, partRequest -- [morceau]
fpp.trailBack = trailBack -- [morceau]
