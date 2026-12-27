-- [morceau] Bounds : bord du champ, pente et roues sur la culture. Suite de FieldSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldSense -- [morceau]
local S, GM, safe, log, store, alive = fpp.S, fpp.GM, fpp.safe, fpp.log, fpp.store, fpp.alive -- [morceau]
local groundY, fieldOf, isHarvest, cropAt = fpp.groundY, fpp.fieldOf, fpp.isHarvest, fpp.cropAt -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]

local function nameOf(v)
    return tostring(type(v) == "table" and v.getName ~= nil and safe(v.getName, v) or "?")
end

local function rootOf(o)
    return o ~= nil and (o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node)) or nil
end

-- véhicules de l'ensemble (tracteur, outils, remorques) : nœud, boîte (fiche du véhicule), roues ; liste gardée
-- UNITS_MS sur le véhicule
local function unitsOf(vehicle, now)
    local st = store(vehicle)
    if st == nil then
        return nil
    end
    if st.units ~= nil and now - (st.unitsAt or -1e9) < S.UNITS_MS then
        return st.units
    end
    local root = vehicle.getRootVehicle ~= nil and safe(vehicle.getRootVehicle, vehicle) or vehicle
    if type(root) ~= "table" then
        root = vehicle
    end
    local list = { root }
    if root.getChildVehicles ~= nil then
        local kids = safe(root.getChildVehicles, root)
        if type(kids) == "table" then
            for _, k in ipairs(kids) do
                if k ~= root then
                    list[#list + 1] = k
                end
            end
        end
    end
    local units = {}
    for _, v in ipairs(list) do
        local node = rootOf(v)
        if node ~= nil then
            local sz = type(v.size) == "table" and v.size or {}
            local wd, ln = tonumber(sz.width) or 3, tonumber(sz.length) or 5
            local u = { v = v, node = node, name = nameOf(v), wheels = {},
                box = { cx = tonumber(sz.widthOffset) or 0, cz = tonumber(sz.lengthOffset) or 0, hw = wd / 2, hl = ln / 2 } }
            local spec = v.spec_wheels
            if type(spec) == "table" and type(spec.wheels) == "table" then
                for _, wl in ipairs(spec.wheels) do
                    local ph = wl.physics
                    if wl.node ~= nil and type(ph) == "table" and ph.positionZ ~= nil then
                        u.wheels[#u.wheels + 1] = { node = wl.node, x = ph.positionX or 0, y = ph.positionY or 0, z = ph.positionZ }
                    end
                end
            end
            units[#units + 1] = u
        end
    end
    st.units, st.unitsAt = units, now
    return units
end
S.unitsOf = unitsOf

-- ------------------------------------------------------------------------------------------------------------
-- Emprise de l'ensemble contre le bord du champ
-- ------------------------------------------------------------------------------------------------------------
local function nearSegs(field, x, z, r)
    local G = FPPlanGeometry
    local list = {}
    local n = #field
    for i = 1, n do
        local a, b = field[i], field[i % n + 1]
        if G.distToSegment(x, z, a, b) <= r then
            list[#list + 1] = { a, b }
        end
    end
    return list
end

local function distNear(segs, x, z)
    local G = FPPlanGeometry
    local best
    for _, s in ipairs(segs) do
        local d = G.distToSegment(x, z, s[1], s[2])
        if best == nil or d < best then
            best = d
        end
    end
    return best
end

function S.boundTick(io, f, now, man)
    if now - (f.boundAt or -1e9) < S.BOUND_MS then
        return
    end
    f.boundAt = now
    local field = fieldOf(io)
    local G = FPPlanGeometry
    if field == nil or G == nil or G.inside == nil or G.distToSegment == nil or G.distToPoly == nil or localToWorld == nil then
        return
    end
    local units = unitsOf(io.vehicle, now)
    if units == nil then
        return
    end
    local e = io.fsBound
    if e == nil then
        e = { n = 0, maxOut = 0 }
        io.fsBound = e
    end
    if e.near == nil or e.field ~= field or (f.x - e.nx) ^ 2 + (f.z - e.nz) ^ 2 > S.BOUND_MOVE ^ 2 then
        e.near, e.nx, e.nz, e.field = nearSegs(field, f.x, f.z, S.BOUND_NEAR), f.x, f.z, field
    end
    local outside = type(io.opts) == "table" and io.opts.outside or nil
    local out, outPart, outCorner, forbidden = 0, nil, nil, false
    local inMin, inPart, inCorner
    local function test(px, pz, part, corner)
        if px == nil then
            return
        end
        if G.inside(field, px, pz) then
            local d = distNear(e.near, px, pz)
            if d ~= nil and (inMin == nil or d < inMin) then
                inMin, inPart, inCorner = d, part, corner
            end
        else
            local d = distNear(e.near, px, pz) or G.distToPoly(field, px, pz)
            if d > S.BOUND_MIN and not (outside ~= nil and safe(outside, px, pz) == true) then
                forbidden = true
            end
            if d > out then
                out, outPart, outCorner = d, part, corner
            end
        end
    end
    local function at(node, lx, lz)
        local x, _, z = localToWorld(node, lx, 0, lz)
        return x, z
    end
    local real = S.BOUND_REAL and FPVehicleSense ~= nil and FPVehicleSense.boxOf or nil
    for _, u in ipairs(units) do
        if alive(u.node) then
            local b = real ~= nil and safe(real, u.v) or nil
            if type(b) ~= "table" or b.hw == nil or b.hl == nil then
                b = u.box
            end
            local x, z = at(u.node, b.cx + b.hw, b.cz + b.hl)
            test(x, z, u.name, "coin avant gauche")
            x, z = at(u.node, b.cx - b.hw, b.cz + b.hl)
            test(x, z, u.name, "coin avant droit")
            x, z = at(u.node, b.cx + b.hw, b.cz - b.hl)
            test(x, z, u.name, "coin arrière gauche")
            x, z = at(u.node, b.cx - b.hw, b.cz - b.hl)
            test(x, z, u.name, "coin arrière droit")
            if S.BOUND_WHEELS then
                for i, wl in ipairs(u.wheels) do
                    if alive(wl.node) then
                        local wx, _, wz = localToWorld(wl.node, wl.x, wl.y, wl.z)
                        test(wx, wz, u.name, "roue " .. i)
                    end
                end
            end
        end
    end
    for _, t in ipairs(type(io.tools) == "table" and io.tools or {}) do
        if type(t) == "table" and t.getAIMarkers ~= nil then
            local ok, l, r = pcall(t.getAIMarkers, t)
            if ok then
                if l ~= nil and alive(l) then
                    local x, _, z = getWorldTranslation(l)
                    test(x, z, nameOf(t), "bord gauche de l'outil")
                end
                if r ~= nil and alive(r) then
                    local x, _, z = getWorldTranslation(r)
                    test(x, z, nameOf(t), "bord droit de l'outil")
                end
            end
        end
    end
    if out > 0 then
        e.margin, e.part, e.corner, e.allowed = -out, outPart, outCorner, not forbidden
    else
        e.margin, e.part, e.corner, e.allowed = inMin, inPart, inCorner, nil
    end
    e.at = now
    -- une sortie se compte seulement une fois la machine entrée tout entière dans le champ (pas pendant l'arrivée)
    if out <= 0 then
        e.wasIn = true
    elseif not e.wasIn then
        return
    end
    local ep = e.ep
    if out > S.BOUND_MIN then
        if ep == nil then
            ep = { t0 = now, max = out, part = outPart, corner = outCorner, forbidden = forbidden }
            e.ep = ep
            e.n = e.n + 1
            ep.quiet = e.n > S.BOUND_LOG
            if not ep.quiet then
                log("%s : sort du champ : %s, %s, %.2f m dehors (%s)%s", io:name(), tostring(outPart), tostring(outCorner), out,
                    forbidden and "hors bordure permise" or "bordure permise", man and ", en manœuvre" or "")
            end
        elseif out > ep.max then
            ep.max, ep.part, ep.corner = out, outPart, outCorner
        end
        ep.forbidden = ep.forbidden or forbidden
        ep.back = 0
        e.maxOut = max(e.maxOut, out)
        e.forbidden = e.forbidden or forbidden
    elseif ep ~= nil and out <= S.BOUND_IN then
        ep.back = (ep.back or 0) + 1
        if ep.back >= S.BOUND_BACK then
            if not ep.quiet then
                log("%s : revenu dans le champ après %.1f s : au plus %.2f m dehors (%s, %s, %s)", io:name(), (now - ep.t0) / 1000, ep.max,
                    tostring(ep.part), tostring(ep.corner), ep.forbidden and "hors bordure permise" or "bordure permise")
            end
            e.last, e.ep = ep, nil
        end
    end
end

-- Lecture. Marge de l'ensemble contre le bord du champ (m ; négative = dépassement ; nil = à plus de BOUND_NEAR du
-- bord ou jamais lue), véhicule, point (coin ou bord d'outil), permis (true / false dehors, nil dedans), âge (ms)
function GM:fieldMargin()
    local e = self.fsBound
    if e == nil or e.at == nil then
        return nil
    end
    return e.margin, e.part, e.corner, e.allowed, (g_time or 0) - e.at
end

-- ------------------------------------------------------------------------------------------------------------
-- Pente et dévers
-- ------------------------------------------------------------------------------------------------------------
local function clampAsin(v)
    return math.deg(math.asin(max(-1, min(1, v))))
end

function S.slopeTick(io, f, now, ds)
    f.slopeDs = (f.slopeDs or 0) + ds
    if now - (f.slopeAt or -1e9) < S.SLOPE_MS then
        return
    end
    f.slopeAt = now
    local node = io.node
    if not alive(node) or localDirectionToWorld == nil then
        return
    end
    local _, ly = localDirectionToWorld(node, 1, 0, 0)
    local fx, fy, fz = localDirectionToWorld(node, 0, 0, 1)
    -- dévers : + = penché à gauche (comme le capteur de dévers de la vigne) ; pente : + = nez en haut
    local roll, pitch = clampAsin(-(ly or 0)), clampAsin(fy or 0)
    local s = io.fsSlope
    if s == nil then
        s = { level = 0, rollMax = 0, pitchMax = 0 }
        io.fsSlope = s
    end
    s.roll = s.roll == nil and roll or s.roll + (roll - s.roll) * S.SLOPE_MIX
    s.pitch = s.pitch == nil and pitch or s.pitch + (pitch - s.pitch) * S.SLOPE_MIX
    s.rollMax, s.pitchMax = max(s.rollMax, abs(s.roll)), max(s.pitchMax, abs(s.pitch))
    local n = sqrt(fx * fx + fz * fz)
    if n > 1e-3 then
        local x, _, z = getWorldTranslation(node)
        local a = S.SLOPE_AHEAD
        s.ahead = (groundY(x + fx / n * a, z + fz / n * a) - groundY(x, z)) / a * 100
    end
    s.at = now
    local worst = max(abs(s.roll), abs(s.pitch))
    local lvl = min(S.SLOPE_LEVELS, floor(worst / S.SLOPE_STEP))
    if lvl > s.level then
        if s.level == 0 then
            s.ep = { t0 = now, roll = 0, pitch = 0, dist = 0 }
        end
        s.level = lvl
        log("%s : dévers %.0f° %s, pente %.0f° %s (seuil de %d°), terrain devant %+.0f %%", io:name(), abs(s.roll),
            s.roll >= 0 and "à gauche" or "à droite", abs(s.pitch), s.pitch >= 0 and "nez en haut" or "nez en bas", lvl * S.SLOPE_STEP,
            s.ahead or 0)
    elseif lvl < s.level and worst < s.level * S.SLOPE_STEP - S.SLOPE_HYST then
        s.level = lvl
    end
    local ep = s.ep
    if ep ~= nil then
        ep.roll, ep.pitch, ep.dist = max(ep.roll, abs(s.roll)), max(ep.pitch, abs(s.pitch)), ep.dist + f.slopeDs
        if s.level == 0 then
            log("%s : dévers et pente revenus sous %d° après %.0f s et %.0f m : au plus dévers %.0f°, pente %.0f°", io:name(), S.SLOPE_STEP,
                (now - ep.t0) / 1000, ep.dist, ep.roll, ep.pitch)
            s.ep = nil
        end
    end
    f.slopeDs = 0
end

-- Lecture. Dévers (degrés, + = penché à gauche), pente (degrés, + = nez en haut), pente du terrain devant (%),
-- plus grand dévers et plus grande pente depuis le début de la tâche (degrés) ; nil avant la première lecture
function GM:slope()
    local s = self.fsSlope
    if s == nil or s.roll == nil then
        return nil
    end
    return s.roll, s.pitch, s.ahead, s.rollMax, s.pitchMax
end

-- ------------------------------------------------------------------------------------------------------------
-- Culture debout sous les roues
-- ------------------------------------------------------------------------------------------------------------
-- roues de tout l'ensemble d'un véhicule (avec ou sans tâche de champ) : sur de la culture debout (true / false),
-- noms des véhicules concernés, nombre de roues ; nil si illisible
function S.wheelCropRead(vehicle)
    local B = FPPlanBorder
    if B == nil or B.hasCrop == nil or localToWorld == nil then
        return nil
    end
    local units = unitsOf(vehicle, g_time or 0)
    if units == nil then
        return nil
    end
    local on, names, n = false, {}, 0
    for _, u in ipairs(units) do
        local hit = false
        for _, wl in ipairs(u.wheels) do
            if alive(wl.node) then
                local x, _, z = localToWorld(wl.node, wl.x, wl.y, wl.z)
                if cropAt(x, z) == true then
                    hit = true
                    n = n + 1
                end
            end
        end
        if hit then
            on = true
            names[#names + 1] = u.name
        end
    end
    return on, names, n
end

S.WHEEL_CTX = { row = "au travail sur le rang", turn = "en manœuvre", link = "en liaison, outil levé", free = "sans tâche de champ" }

-- compte les mètres roulés sur la culture pour ce véhicule : d = m roulés depuis la dernière lecture, ctx = « row »,
-- « turn », « link » ou « free » (véhicule sans tâche de champ, compté par FPVehicleSense), watch = passages écrits au
-- journal. Renvoie sur la culture (true / false), noms
function S.wheelCount(vehicle, d, ctx, watch, label)
    local on, names = S.wheelCropRead(vehicle)
    if on == nil then
        return nil
    end
    local st = store(vehicle)
    local c = st.crop
    if c == nil then
        c = { row = 0, turn = 0, link = 0 }
        st.crop = c
    end
    c.on, c.names, c.at = on, names, g_time or 0
    if on then
        c[ctx] = (c[ctx] or 0) + d
    end
    local ep = c.ep
    local function finish()
        if ep.m >= S.WHEEL_MIN then
            local t = {}
            for n in pairs(ep.names) do
                t[#t + 1] = n
            end
            table.sort(t)
            log("%s : culture debout sous les roues sur %.1f m (%s ; roues de : %s)", tostring(label or nameOf(vehicle)), ep.m,
                S.WHEEL_CTX[ep.ctx] or tostring(ep.ctx), table.concat(t, ", "))
        end
        c.ep, ep = nil, nil
    end
    -- le passage s'arrête quand la machine change de phase (rang, manœuvre, liaison)
    if ep ~= nil and (ep.ctx ~= ctx or not watch) then
        finish()
    end
    if on and watch then
        if ep == nil then
            ep = { m = 0, gap = 0, ctx = ctx, names = {} }
            c.ep = ep
        end
        ep.m, ep.gap = ep.m + d, 0
        for _, n in ipairs(names) do
            ep.names[n] = true
        end
    elseif ep ~= nil then
        ep.gap = ep.gap + d
        if ep.gap >= S.WHEEL_GAP then
            finish()
        end
    end
    return on, names
end

function S.wheelTick(io, f, ds, man, low)
    f.wheelDs = (f.wheelDs or 0) + ds
    if f.wheelDs < S.WHEEL_STEP then
        return
    end
    local d = f.wheelDs
    f.wheelDs = 0
    local ctx = (man and "turn") or (low and "row") or "link"
    -- au travail sur le rang, rouler dans la culture est le travail lui-même (semis, traitement) : pas de ligne,
    -- sauf pour une machine de récolte
    S.wheelCount(io.vehicle, d, ctx, ctx ~= "row" or isHarvest(io), io:name())
end

-- Lecture. Roues sur de la culture debout à la dernière lecture (true / false), noms des véhicules concernés,
-- mètres roulés dessus depuis que le véhicule est suivi : au travail, en manœuvre, en liaison ; nil jamais lu
function GM:wheelsOnCrop()
    local st = store(self.vehicle)
    local c = st ~= nil and st.crop or nil
    if c == nil then
        return nil
    end
    return c.on, c.names, c.row, c.turn, c.link
end
