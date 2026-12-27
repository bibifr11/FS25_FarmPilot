-- [morceau] Shape : forme mesurée de l'ensemble. Suite de VehicleSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.VehicleSense -- [morceau]
local V, safe, log, nameOf, driverName, store = fpp.V, fpp.safe, fpp.log, fpp.nameOf, fpp.driverName, fpp.store -- [morceau]
local alive, groundY, headOf, unitsOf, counts = fpp.alive, fpp.groundY, fpp.headOf, fpp.unitsOf, fpp.counts -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]

local function isTrigger(id)
    local GM = FieldWorkTaskGame
    return GM ~= nil and GM.isTriggerNode ~= nil and GM.isTriggerNode(id) == true
end
function V.far:onBox(id)
    if id ~= nil and id ~= 0 then
        local yes, name = counts(self.own, id)
        if yes then
            self.found, self.name = true, name
            return false
        end
    end
    return true
end

-- chaussée sous un point : le sol, une route, un pont (tout sauf l'ensemble, les engins et les zones)
function V.far:onGround(id, x, y, z, distance)
    if id ~= nil and id ~= 0 and distance ~= nil and y ~= nil and (self.best == nil or distance < self.best) then
        local mission = g_currentMission
        if (mission ~= nil and id == mission.terrainRootNode) or not isTrigger(id) then
            self.best, self.y = distance, y
        end
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Gabarit réel
-- ------------------------------------------------------------------------------------------------------------
local function sheetOf(v)
    local sz = type(v.size) == "table" and v.size or {}
    local h = tonumber(sz.height)
    if h == nil or h < 0.5 or h > 15 then
        h = nil
    end
    return { w = tonumber(sz.width) or 3, l = tonumber(sz.length) or 5, h = h, cx = tonumber(sz.widthOffset) or 0, cz = tonumber(sz.lengthOffset) or 0 }
end

-- état du véhicule qui change sa forme : replié, baissé, bras de vidange, bascule, nombre d'éléments
local function stateSig(v)
    local t = {}
    local f = v.spec_foldable
    if type(f) == "table" and type(f.foldAnimTime) == "number" then
        t[#t + 1] = "r" .. floor(f.foldAnimTime * 20 + 0.5)
    end
    if v.getIsLowered ~= nil then
        t[#t + 1] = "b" .. tostring(safe(v.getIsLowered, v, false))
    end
    local p = v.spec_pipe
    if type(p) == "table" and p.currentState ~= nil then
        t[#t + 1] = "p" .. tostring(p.currentState)
    end
    if v.getTipState ~= nil then
        t[#t + 1] = "t" .. tostring(safe(v.getTipState, v))
    end
    t[#t + 1] = "c" .. tostring(type(v.components) == "table" and #v.components or 0)
    return table.concat(t, "")
end

-- repères de travail de l'outil dans le repère de son nœud racine : { l, r (en travers, + gauche), f, b (en long) }
local function markersOf(v, node)
    if v.getAIMarkers == nil or worldToLocal == nil then
        return nil
    end
    local ok, l, r, b = pcall(v.getAIMarkers, v)
    if not ok or l == nil or r == nil or not alive(l) or not alive(r) then
        return nil
    end
    local m = {}
    local function take(n)
        if n ~= nil and alive(n) then
            local wx, wy, wz = getWorldTranslation(n)
            local x, _, z = worldToLocal(node, wx, wy, wz)
            m.l, m.r = max(m.l or x, x), min(m.r or x, x)
            m.f, m.b = max(m.f or z, z), min(m.b or z, z)
        end
    end
    take(l)
    take(r)
    take(b)
    return m
end

local function recOf(v, node)
    local rec = v.fpShape
    if rec == nil or rec.node ~= node then
        rec = { v = v, node = node, name = nameOf(v), comp = {}, known = {}, knownN = 0 }
        for _, c in ipairs(type(v.components) == "table" and v.components or {}) do
            if c.node ~= nil then
                rec.comp[c.node] = true
            end
        end
        rec.comp[node] = true
        v.fpShape = rec
    end
    return rec
end

-- ce nœud touché appartient-il au véhicule mesuré ? (son objet dans le jeu, sinon remonte jusqu'à un de ses éléments)
local function ownNode(rec, id)
    local known = rec.known[id]
    if known ~= nil then
        return known
    end
    local found = false
    local mission = g_currentMission
    if mission ~= nil and mission.getNodeObject ~= nil then
        found = mission:getNodeObject(id) == rec.v
    end
    if not found then
        local node = id
        for _ = 1, 6 do
            if node == nil or node == 0 then
                break
            end
            if rec.comp[node] then
                found = true
                break
            end
            node = getParent ~= nil and safe(getParent, node) or nil
        end
    end
    if found and isTrigger(id) then
        found = false
    end
    if rec.knownN > 500 then
        rec.known, rec.knownN = {}, 0
    end
    rec.known[id], rec.knownN = found, rec.knownN + 1
    return found
end
function V.own:onBox(id)
    if id ~= nil and id ~= 0 and ownNode(self.rec, id) then
        self.found, self.id = true, id
        return false
    end
    return true
end

local function ownMask()
    local f = CollisionFlag
    return (f.VEHICLE or 0) + (f.DYNAMIC_OBJECT or 0)
end

-- une collision du véhicule dans cette boîte de son repère ?
local function ownIn(rec, j, x0, x1, y0, y1, z0, z1)
    local wx, wy, wz = localToWorld(rec.node, (x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2)
    local r = V.own
    r.rec, r.found = rec, false
    overlapBox(wx, wy, wz, j.rx, j.ry, j.rz, (x1 - x0) / 2, (y1 - y0) / 2, (z1 - z0) / 2, "onBox", r, ownMask(), true, true, true, true)
    j.tests = j.tests + 1
    return r.found
end

-- éléments du véhicule alignés ? (un véhicule articulé plié fausserait la largeur)
local function straight(v, node)
    local comps = type(v.components) == "table" and v.components or {}
    if #comps < 2 then
        return true
    end
    local ax, _, az = localDirectionToWorld(node, 0, 0, 1)
    local limit = math.cos(math.rad(V.SHAPE_STRAIGHT))
    for _, c in ipairs(comps) do
        if c.node ~= nil and c.node ~= node and alive(c.node) then
            local bx, _, bz = localDirectionToWorld(c.node, 0, 0, 1)
            local na, nb = sqrt(ax * ax + az * az), sqrt(bx * bx + bz * bz)
            if na > 1e-3 and nb > 1e-3 and (ax * bx + az * bz) / (na * nb) < limit then
                return false
            end
        end
    end
    return true
end

-- côtés cherchés : axe, sens (vrai = vers le +), nom du résultat
local SIDES = {
    { axis = "x", up = true, key = "xL" }, { axis = "x", up = false, key = "xR" },
    { axis = "z", up = true, key = "zF" }, { axis = "z", up = false, key = "zB" },
    { axis = "y", up = true, key = "yT" },
}

local function scanStart(rec, bent)
    local v, node = rec.v, rec.node
    local sh = sheetOf(v)
    local ox, oy, oz = getWorldTranslation(node)
    local g = groundY(ox, oz) - oy
    rec.job = { sig = rec.sig, sheet = sh, mark = markersOf(v, node), bent = bent, g = g, tests = 0, stage = "any", side = 1,
        lim = { x = { sh.cx - sh.w / 2 - V.SHAPE_SIDE, sh.cx + sh.w / 2 + V.SHAPE_SIDE },
            y = { g - V.SHAPE_DOWN, g + (sh.h or V.H_DEFAULT) + V.SHAPE_UP },
            z = { sh.cz - sh.l / 2 - V.SHAPE_END, sh.cz + sh.l / 2 + V.SHAPE_END } },
        grow = {}, out = {}, open = {} }
end

-- boîte de test : toute la zone, coupée sur un axe entre a et b
local function cut(j, axis, a, b)
    local L = j.lim
    local x0, x1, y0, y1, z0, z1 = L.x[1], L.x[2], L.y[1], L.y[2], L.z[1], L.z[2]
    if axis == "x" then
        x0, x1 = a, b
    elseif axis == "y" then
        y0, y1 = a, b
    else
        z0, z1 = a, b
    end
    return x0, x1, y0, y1, z0, z1
end

-- bords d'un véhicule dans son repère : la mesure ; la fiche en plus si la mesure est nettement plus petite qu'elle (un
-- outil déporté garde donc son côté, même si sa fiche est centrée)
local function extentOf(res)
    local sh = res.sheet
    local e = { xL = res.xL, xR = res.xR, zF = res.zF, zB = res.zB }
    if res.width < sh.w - V.SHAPE_TRUST then
        e.xL, e.xR = max(e.xL, sh.cx + sh.w / 2), min(e.xR, sh.cx - sh.w / 2)
    end
    if res.length < sh.l - V.SHAPE_TRUST then
        e.zF, e.zB = max(e.zF, sh.cz + sh.l / 2), min(e.zB, sh.cz - sh.l / 2)
    end
    return e
end

local function scanEnd(rec)
    local j = rec.job
    local sh = j.sheet
    rec.job = nil
    local res = { at = g_time or 0, sig = j.sig, sheet = sh, mark = j.mark, tests = j.tests, bent = j.bent or nil }
    if j.none then
        res.source = "fiche"
        res.xL, res.xR, res.zF, res.zB = sh.cx + sh.w / 2, sh.cx - sh.w / 2, sh.cz + sh.l / 2, sh.cz - sh.l / 2
        res.top = sh.h or V.H_DEFAULT
    else
        res.source = "collisions"
        res.xL, res.xR, res.zF, res.zB = j.out.xL, j.out.xR, j.out.zF, j.out.zB
        res.top = j.out.yT - j.g
        res.open = next(j.open) ~= nil or nil -- un bord dépasse encore la zone cherchée
    end
    res.width, res.length = res.xL - res.xR, res.zF - res.zB
    local old = rec.res
    rec.res = res
    -- bords au plus étroit et au plus large mesurés jusqu'ici (replié, déplié)
    local ext = extentOf(res)
    if rec.folded == nil or ext.xL - ext.xR < rec.folded.xL - rec.folded.xR then
        rec.folded = ext
    end
    if rec.unfolded == nil or ext.xL - ext.xR > rec.unfolded.xL - rec.unfolded.xR then
        rec.unfolded = ext
    end
    local changed = old == nil or old.source ~= res.source or abs(old.width - res.width) >= V.SHAPE_LOG or abs(old.length - res.length) >= V.SHAPE_LOG
        or abs(old.top - res.top) >= V.SHAPE_LOG
    if changed then
        local work = ""
        if res.mark ~= nil then
            work = string.format(" ; repères de travail : %.2f m à gauche, %.2f m à droite de l'axe", res.mark.l, -res.mark.r)
        end
        if res.source == "collisions" then
            log("gabarit de %s : %.2f m de large (%.2f à gauche, %.2f à droite de l'axe ; fiche %.2f), %.2f m de long (fiche %.2f), %.2f m de haut (fiche %s), %d boîtes%s%s%s",
                rec.name, res.width, res.xL, -res.xR, sh.w, res.length, sh.l, res.top, sh.h ~= nil and string.format("%.2f", sh.h) or "sans hauteur",
                res.tests, res.bent and ", éléments pas alignés" or "", res.open and ", un bord dépasse la zone cherchée" or "", work)
        else
            log("gabarit de %s : aucune collision à lui trouvée, fiche du jeu gardée (%.2f m de large, %.2f m de long)%s", rec.name, sh.w, sh.l, work)
        end
    end
end

-- avance la mesure de budget boîtes ; vrai quand elle est finie
local function scanStep(rec, budget)
    local j, node = rec.job, rec.node
    if not alive(node) or overlapBox == nil or getWorldRotation == nil then
        rec.job = nil
        return true
    end
    j.rx, j.ry, j.rz = getWorldRotation(node)
    while budget > 0 do
        budget = budget - 1
        if j.stage == "any" then
            if not ownIn(rec, j, cut(j, "x", j.lim.x[1], j.lim.x[2])) then
                j.none = true
                scanEnd(rec)
                return true
            end
            j.stage = "edge"
        elseif j.stage == "edge" then
            -- bande au bord de la zone : touchée = le véhicule dépasse, la zone grandit de ce côté
            local s = SIDES[j.side]
            local L = j.lim[s.axis]
            local hit
            if s.up then
                hit = ownIn(rec, j, cut(j, s.axis, L[2] - V.SHAPE_EDGE, L[2]))
            else
                hit = ownIn(rec, j, cut(j, s.axis, L[1], L[1] + V.SHAPE_EDGE))
            end
            if hit and (j.grow[s.key] or 0) < V.SHAPE_GROWS then
                j.grow[s.key] = (j.grow[s.key] or 0) + 1
                if s.up then
                    L[2] = L[2] + V.SHAPE_GROW
                else
                    L[1] = L[1] - V.SHAPE_GROW
                end
            else
                if hit then
                    j.open[s.key] = true
                end
                j.side = j.side + 1
                if j.side > #SIDES then
                    j.stage, j.side = "cut", 1
                end
            end
        else
            -- bord cherché par moitiés : la plus grande coupe qui contient encore une collision du véhicule
            local s = SIDES[j.side]
            local L = j.lim[s.axis]
            if j.open[s.key] then
                j.out[s.key] = s.up and L[2] or L[1]
                j.lo = nil
            else
                if j.lo == nil then
                    if s.up then
                        j.lo, j.hi = L[1], L[2] - V.SHAPE_EDGE
                    else
                        j.lo, j.hi = L[1] + V.SHAPE_EDGE, L[2]
                    end
                end
                local mid = (j.lo + j.hi) / 2
                if s.up then
                    if ownIn(rec, j, cut(j, s.axis, mid, L[2])) then j.lo = mid else j.hi = mid end
                else
                    if ownIn(rec, j, cut(j, s.axis, L[1], mid)) then j.hi = mid else j.lo = mid end
                end
                if j.hi - j.lo <= V.SHAPE_PRECISION then
                    j.out[s.key] = s.up and j.hi or j.lo
                    j.lo = nil
                end
            end
            if j.lo == nil then
                j.side = j.side + 1
                if j.side > #SIDES then
                    scanEnd(rec)
                    return true
                end
            end
        end
    end
    return false
end

-- place de chaque véhicule dans le repère du tracteur, ensemble remis en ligne droite (attelages lus par
-- FPClearSense.read) : table véhicule -> { x (+ gauche), z (+ avant) } ; vide si illisible
local function placesOf(root)
    local at = {}
    local C = FPClearSense
    local E = C ~= nil and C.read ~= nil and safe(C.read, root) or nil
    if type(E) ~= "table" or type(E.parts) ~= "table" then
        return at
    end
    local pos = { { x = 0, z = 0 } }
    for i, p in ipairs(E.parts) do
        if i > 1 then
            local par = pos[p.parent or 1] or pos[1]
            if p.hitchP ~= nil and p.hitchL ~= nil then
                pos[i] = { x = par.x + p.hitchP[1] - p.hitchL[1], z = par.z + p.hitchP[2] - p.hitchL[2] }
            elseif p.rel ~= nil then
                pos[i] = { x = par.x + p.rel[1], z = par.z + p.rel[2] }
            else
                pos[i] = { x = par.x, z = par.z }
            end
        end
        at[p.v] = pos[i]
    end
    return at
end

-- gabarit de tout l'ensemble, refait quand un véhicule a été remesuré
local function summarize(root, units)
    local sum = { at = g_time or 0, units = {}, height = 0, ready = true }
    local places = placesOf(headOf(root))
    local cur, folded, unfolded = {}, {}, {}
    local function add(t, e, o)
        t.left, t.right = max(t.left or 0, o.x + e.xL), max(t.right or 0, -(o.x + e.xR))
        t.front, t.back = max(t.front or -1e9, o.z + e.zF), min(t.back or 1e9, o.z + e.zB)
    end
    for _, u in ipairs(units) do
        local rec = u.v.fpShape
        local res = rec ~= nil and rec.res or nil
        local sh = res ~= nil and res.sheet or sheetOf(u.v)
        local o = places[u.v]
        if o == nil then
            o = { x = 0, z = 0 }
            sum.ready = false -- place dans l'ensemble illisible
        end
        if res == nil then
            sum.ready = false
            local e = { xL = sh.cx + sh.w / 2, xR = sh.cx - sh.w / 2, zF = sh.cz + sh.l / 2, zB = sh.cz - sh.l / 2 }
            add(cur, e, o)
            add(folded, e, o)
            add(unfolded, e, o)
            sum.height = max(sum.height, sh.h or 0)
        else
            sum.units[#sum.units + 1] = { name = u.name, v = u.v, source = res.source, width = res.width, length = res.length, height = res.top,
                xL = res.xL, xR = res.xR, zF = res.zF, zB = res.zB, mark = res.mark, bent = res.bent, open = res.open, x = o.x, z = o.z }
            add(cur, extentOf(res), o)
            add(folded, rec.folded, o)
            add(unfolded, rec.unfolded, o)
            sum.height = max(sum.height, res.top, sh.h or 0)
            if res.mark ~= nil then
                sum.workWidth = max(sum.workWidth or 0, res.mark.l - res.mark.r)
            end
        end
    end
    if sum.height <= 0 then
        sum.height = V.H_DEFAULT
    end
    for _, t in ipairs({ cur, folded, unfolded }) do
        t.width = (t.left or 0) + (t.right or 0)
    end
    sum.left, sum.right, sum.front, sum.back = cur.left or 0, cur.right or 0, cur.front or 0, cur.back or 0
    sum.width, sum.widthMin, sum.widthMax = cur.width, folded.width, unfolded.width
    sum.length = sum.front - sum.back
    sum.folded, sum.unfolded = folded, unfolded
    local st = store(headOf(root))
    if st ~= nil then
        st.shape = sum
        local said = st.shapeSaid
        if sum.ready and #units > 1 and (said == nil or said.n ~= #units or abs(said.length - sum.length) >= V.SHAPE_LOG
            or abs(said.left - sum.left) >= V.SHAPE_LOG or abs(said.right - sum.right) >= V.SHAPE_LOG or abs(said.height - sum.height) >= V.SHAPE_LOG) then
            st.shapeSaid = { n = #units, length = sum.length, left = sum.left, right = sum.right, height = sum.height }
            log("ensemble complet de %s : %d véhicules, %.2f m de long en ligne droite, %.2f m de large (%.2f à gauche, %.2f à droite de l'axe du tracteur), %.2f m de haut",
                driverName(root), #units, sum.length, sum.width, sum.left, sum.right, sum.height)
        end
    end
    return sum
end

function V.shapeTick(root, s, now)
    if CollisionFlag == nil or overlapBox == nil or localToWorld == nil then
        return
    end
    local units = unitsOf(root, now)
    if units == nil then
        return
    end
    local check = now - (s.shapeAt or -1e9) >= V.SHAPE_MS
    if check then
        s.shapeAt = now
    end
    local busy = false
    for _, u in ipairs(units) do
        if alive(u.node) then
            local rec = recOf(u.v, u.node)
            if check then
                local sig = stateSig(u.v) .. V.armSig(rec)
                if sig ~= rec.sig then
                    -- l'état change : mesure en cours abandonnée, nouvelles mesures à SHAPE_AFTER
                    rec.sig, rec.sigAt, rec.job, rec.stage = sig, now, nil, 1
                    rec.nextAt = now + V.SHAPE_AFTER[1]
                end
            end
            if rec.job ~= nil then
                if not busy then
                    busy = true
                    if scanStep(rec, V.SHAPE_FRAME) then
                        rec.stage = (rec.stage or 1) + 1
                        local after = V.SHAPE_AFTER[rec.stage]
                        rec.nextAt = after ~= nil and max(now + 500, (rec.sigAt or now) + after) or (now + V.SHAPE_REDO)
                        summarize(root, units)
                    end
                end
            elseif rec.nextAt ~= nil and now >= rec.nextAt and not busy then
                local ok = straight(u.v, u.node)
                -- [FP Capteur-parties-rapide] machine de champ dans un état jamais mesuré : pas d'attente longue
                local first = s.fieldTask and (rec.res == nil or rec.res.sig ~= rec.sig)
                if ok or now - rec.nextAt >= (first and V.PART_BENT or V.SHAPE_BENT_MS) then
                    busy = true
                    scanStart(rec, not ok)
                end
            end
        end
    end
end

-- Lecture. Gabarit de l'ensemble complet de ce véhicule, attelages en ligne droite : { at, ready (tous mesurés), length
-- (m, du plus avancé au plus reculé), front, back (m depuis le nœud racine du tracteur, + avant), width (m), left, right
-- (m de chaque côté de l'axe du tracteur : un outil déporté compte de son côté), height, folded, unfolded ({ left,
-- right, width } au plus étroit et au plus large mesurés depuis le début : replié, déplié), widthMin, widthMax (leurs
-- largeurs), workWidth (écart des repères de travail, nil sans outil à repères), units = { { name, v, source
-- (« collisions » ou « fiche »), width, length, height, xL, xR, zF, zB (repère du nœud racine du véhicule, + gauche,
-- + avant), x, z (sa place dans l'ensemble), mark, bent, open } } } ; nil avant la première mesure
function V.shape(vehicle)
    local st = store(headOf(vehicle))
    return st ~= nil and st.shape or nil
end

-- Lecture. Boîte réelle d'un véhicule dans le repère de son nœud racine, au format de FPClearSense ({ cx, cz, hw,
-- hl, h }) : ses collisions dans son état du moment, jamais plus petite que la fiche du jeu. nil si pas mesuré
function V.boxOf(v)
    local rec = type(v) == "table" and v.fpShape or nil
    local res = rec ~= nil and rec.res or nil
    if res == nil or res.source ~= "collisions" then
        return nil
    end
    local sh = res.sheet
    local xL, xR = max(res.xL, sh.cx + sh.w / 2), min(res.xR, sh.cx - sh.w / 2)
    local zF, zB = max(res.zF, sh.cz + sh.l / 2), min(res.zB, sh.cz - sh.l / 2)
    return { cx = (xL + xR) / 2, cz = (zF + zB) / 2, hw = (xL - xR) / 2, hl = (zF - zB) / 2, h = max(res.top, sh.h or 0) }
end
fpp.sheetOf, fpp.ownIn, fpp.straight = sheetOf, ownIn, straight -- [morceau]
