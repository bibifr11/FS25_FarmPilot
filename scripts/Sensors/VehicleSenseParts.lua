-- [morceau] Parts : mesure de chaque partie de la machine. Suite de VehicleSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.VehicleSense -- [morceau]
local V, safe, log, alive, groundY, unitsOf = fpp.V, fpp.safe, fpp.log, fpp.alive, fpp.groundY, fpp.unitsOf -- [morceau]
local ownIn, straight = fpp.ownIn, fpp.straight -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Parties de la machine : coupe, avant, ventre, arrière, bras
-- ------------------------------------------------------------------------------------------------------------
-- Une seule boîte pour toute la machine ne dit pas où elle est large. Ici la machine est coupée en tranches de
-- PART_STEP m ; pour chaque tranche, bord gauche et bord droit de ses propres collisions, en bas (sous PART_SPLIT m) et
-- en haut. Les tranches sont rangées en parties, chacune avec sa largeur dans l'état du moment (déplié, replié, bras
-- sorti ou levé). Une mesure est gardée par état : l'état retrouvé, elle est lue tout de suite.
--   cellule = { z0, z1, e (bord, m signés, + gauche), y0, y1 } ; face = { z, i (bord du morceau étroit voisin), e, c (axe
--   de la machine à cet endroit), y0, y1 }

-- bout et pied du bras de vidange dans le repère de la machine : x, y, z du bout, z du pied ; nil sans bras lisible
local function armOf(v, node)
    if type(v.spec_pipe) ~= "table" or AutoDrive == nil or AutoDrive.getDischargeNode == nil or worldToLocal == nil then
        return nil
    end
    local tip = safe(AutoDrive.getDischargeNode, v)
    if not alive(tip) then
        return nil
    end
    local x, y, z = worldToLocal(node, getWorldTranslation(tip))
    local foot
    local first = type(v.spec_pipe.nodes) == "table" and v.spec_pipe.nodes[1] or nil
    if type(first) == "table" and alive(first.node) then
        foot = first.node
    else
        -- bras sans nœuds déclarés : dernier parent nommé unloadingArm + chiffres
        local n = tip
        for _ = 1, 30 do
            if n == nil or n == 0 then
                break
            end
            local name = getName ~= nil and safe(getName, n) or nil
            if type(name) == "string" and string.find(name, "^unloadingArm%d+$") ~= nil then
                foot = n
            end
            n = getParent ~= nil and safe(getParent, n) or nil
        end
    end
    local fz = z
    if foot ~= nil then
        local _, _, lz = worldToLocal(node, getWorldTranslation(foot))
        fz = lz
    end
    return x, y, z, fz
end

-- position du bras, au demi-mètre, pour l'état de la machine (un bras levé par FarmPilot ne change aucun état du jeu)
local function armSig(rec)
    local x, y = armOf(rec.v, rec.node)
    if x == nil then
        return ""
    end
    if rec.armX == nil or abs(x - rec.armX) > V.PART_ARM_MOVE or abs(y - rec.armY) > V.PART_ARM_MOVE then
        rec.armX, rec.armY = x, y
    end
    return string.format("a%d,%d", floor(rec.armX * 2 + 0.5), floor(rec.armY * 2 + 0.5))
end
V.armSig = armSig

-- mesure complète, une partie des boîtes à chaque regard.
-- (24/12, 1.8.0.4 : aucune ligne « parties de » au journal) le jeu n'a pas de coroutine : le calcul s'arrête (erreur
-- PART_PAUSE) quand ses boîtes du moment sont prises ; au regard suivant il est refait depuis le début, les réponses déjà
-- lues sont gardées (j.memo, j.ids) et ne coûtent rien
V.PART_PAUSE = { pause = true }
local function partScan(rec, j)
    local res = j.res
    j.k = 0
    local function own(x0, x1, y0, y1, z0, z1)
        j.k = j.k + 1
        local found = j.memo[j.k]
        if found == nil then
            if j.budget <= 0 then
                error(V.PART_PAUSE, 0)
            end
            j.budget = j.budget - 1
            found = ownIn(rec, j, x0, x1, y0, y1, z0, z1)
            j.memo[j.k] = found
            if found then
                j.ids[j.k] = V.own.id
            end
        elseif found then
            V.own.id = j.ids[j.k]
        end
        return found
    end
    local X0, X1 = res.xR - 0.05, res.xL + 0.05
    local zB, zF = res.zB - 0.02, res.zF + 0.02
    local n = max(1, math.ceil((zF - zB) / V.PART_STEP - 0.05))
    local step = (zF - zB) / n
    local top = max(res.top + 0.1, V.PART_SPLIT + 0.1)
    local layers = { { j.g + V.PART_LOW, j.g + V.PART_SPLIT }, { j.g + V.PART_SPLIT, j.g + top } }
    -- bord d'une tranche : bord de la tranche voisine essayé d'abord, puis recherche par moitiés. Rendu par excès
    local function edge(side, l, z0, z1, hint)
        local y0, y1 = layers[l][1], layers[l][2]
        local function beyond(e)
            if side > 0 then
                return own(e, X1, y0, y1, z0, z1)
            end
            return own(X0, e, y0, y1, z0, z1)
        end
        local lo, hi = X0 + 0.02, X1 -- du côté gauche : dernier bord touché, premier bord libre
        if side < 0 then
            lo, hi = X1 - 0.02, X0
        end
        if hint ~= nil then
            local inner, outer = hint - side * V.PART_PRECISION * 2, hint + side * V.PART_PRECISION * 0.5
            if (outer - hi) * side >= 0 or not beyond(outer) then
                hi = (outer - hi) * side < 0 and outer or hi
                if (inner - lo) * side > 0 and beyond(inner) then
                    return hint
                elseif (inner - lo) * side > 0 then
                    hi = inner
                end
            else
                lo = outer
            end
        end
        while abs(hi - lo) > V.PART_PRECISION do
            local mid = (lo + hi) / 2
            if beyond(mid) then
                lo = mid
            else
                hi = mid
            end
        end
        return hi
    end
    -- bords par tranche, de l'arrière vers l'avant : E[couche][côté][i]
    local E = { { [1] = {}, [-1] = {} }, { [1] = {}, [-1] = {} } }
    local Z0, Z1 = {}, {}
    for i = 1, n do
        Z0[i], Z1[i] = zB + (i - 1) * step, zB + i * step
        for l = 1, 2 do
            if own(X0, X1, layers[l][1], layers[l][2], Z0[i], Z1[i]) then
                for side = -1, 1, 2 do
                    E[l][side][i] = edge(side, l, Z0[i], Z1[i], E[l][side][i - 1])
                end
            end
        end
    end
    -- bras de vidange : tranches autour de lui dont le haut dépasse, de son côté, le reste de la machine à cet endroit
    -- (son bas, ou le haut de l'autre côté)
    if j.arm == nil then
        local tx, ty, tz, tf = armOf(rec.v, rec.node)
        j.arm = { x = tx, y = ty, z = tz, f = tf } -- lu une fois : le même du début à la fin de la mesure
    end
    local ax, ay, az, fz = j.arm.x, j.arm.y, j.arm.z, j.arm.f
    local arm
    if ax ~= nil then
        local side = ax >= 0 and 1 or -1
        local a, b = min(az, fz) - V.PART_ARM_HALF, max(az, fz) + V.PART_ARM_HALF
        for i = 1, n do
            local zc = (Z0[i] + Z1[i]) / 2
            local e = E[2][side][i]
            if zc >= a and zc <= b and e ~= nil then
                local body = max(0, side * (E[1][side][i] or 0), -side * (E[2][-side][i] or 0))
                if side * e > body + V.PART_OVER then
                    arm = arm or { side = side, i0 = i, i1 = i, e = e, body = body, cells = {} }
                    arm.i1 = i
                    arm.e = side > 0 and max(arm.e, e) or min(arm.e, e)
                    arm.body = max(arm.body, body)
                    arm.cells[i] = e
                    E[2][side][i] = side * body
                end
            end
        end
    end
    -- bord de la machine par tranche et par côté, toutes hauteurs
    local function body(i, side)
        local a, b = E[1][side][i], E[2][side][i]
        if a == nil or b == nil then
            return a or b
        end
        return side > 0 and max(a, b) or min(a, b)
    end
    -- coupe : autour des repères de travail ; tout ce qui est devant leur arrière quand ils sont à l'avant
    local part = {}
    local m = res.mark
    if m ~= nil and m.f ~= nil then
        local front = (m.f + m.b) / 2 > (zF + zB) / 2
        for i = 1, n do
            local zc = (Z0[i] + Z1[i]) / 2
            if (front and zc >= m.b - V.PART_STEP / 2) or (not front and zc >= m.b - V.PART_STEP and zc <= m.f + V.PART_STEP) then
                part[i] = "coupe"
            end
        end
    end
    -- ventre : de chaque côté, les tranches qui se touchent autour du bord le plus large (hors coupe)
    local bi0, bi1
    local belly = {}
    for side = -1, 1, 2 do
        local best, bestE
        for i = 1, n do
            local e = part[i] == nil and body(i, side) or nil
            if e ~= nil and (bestE == nil or side * e > side * bestE + 0.01) then
                best, bestE = i, e
            end
        end
        if best ~= nil then
            local a, b = best, best
            local function wide(i)
                local e = i >= 1 and i <= n and part[i] == nil and body(i, side) or nil
                return e ~= nil and side * e >= side * bestE - V.PART_BELLY
            end
            while wide(a - 1) or wide(a - 2) do a = a - 1 end
            while wide(b + 1) or wide(b + 2) do b = b + 1 end
            belly[side] = { e = bestE, zB = Z0[a], zF = Z1[b] }
            bi0, bi1 = min(bi0 or a, a), max(bi1 or b, b)
        end
    end
    for i = 1, n do
        if part[i] == nil and bi0 ~= nil then
            part[i] = i < bi0 and "arriere" or (i > bi1 and "avant" or "ventre")
        end
    end
    -- faces : là où la machine s'élargit d'une tranche à l'autre ; le bord avant ou arrière exact du morceau large y est
    -- cherché, et la cellule raccourcie d'autant
    local C0, C1 = {}, {} -- C0[couche][côté][i], C1 : bouts exacts des cellules
    local faces = {}
    for l = 1, 2 do
        C0[l], C1[l] = { [1] = {}, [-1] = {} }, { [1] = {}, [-1] = {} }
        for side = -1, 1, 2 do
            for i = 1, n do
                local e = E[l][side][i]
                C0[l][side][i], C1[l][side][i] = Z0[i], Z1[i]
                if e ~= nil then
                    local axis = (E[l][1][i] + E[l][-1][i]) / 2
                    for dir = -1, 1, 2 do
                        local other = E[l][side][i + dir]
                        local inner = other ~= nil and other or axis
                        if other == nil or side * e > side * other + V.PART_FACE then
                            local a, b = inner + side * 0.05, e
                            local x0, x1 = min(a, b), max(a, b)
                            -- dir > 0 : bout avant ; lo = encore de la machine au-delà, hi = plus rien au-delà
                            local lo, hi = dir > 0 and Z0[i] or Z1[i], dir > 0 and Z1[i] or Z0[i]
                            if x1 - x0 > 0.02 then
                                while abs(hi - lo) > V.PART_PRECISION do
                                    local mid = (lo + hi) / 2
                                    if own(x0, x1, layers[l][1], layers[l][2], min(mid, dir > 0 and Z1[i] or Z0[i]), max(mid, dir > 0 and Z1[i] or Z0[i])) then
                                        lo = mid
                                    else
                                        hi = mid
                                    end
                                end
                            else
                                hi = dir > 0 and Z1[i] or Z0[i]
                            end
                            if dir > 0 then
                                C1[l][side][i] = hi
                            else
                                C0[l][side][i] = hi
                            end
                            faces[#faces + 1] = { l = l, part = part[i], side = side, dir = dir, z = hi, i = inner, e = e, c = axis }
                        end
                    end
                end
            end
        end
    end
    -- dessous et dessus d'un morceau
    local function heights(x0, x1, z0, z1)
        local yb, yt = j.g - V.SHAPE_DOWN, j.g + top
        local lo, hi = yb, yt -- dessus : lo touché au-dessus, hi libre au-dessus
        while hi - lo > V.PART_PRECISION * 2 do
            local mid = (lo + hi) / 2
            if own(x0, x1, mid, yt, z0, z1) then lo = mid else hi = mid end
        end
        local up = hi
        lo, hi = yb, yt -- dessous : lo libre en dessous, hi touché en dessous
        while hi - lo > V.PART_PRECISION * 2 do
            local mid = (lo + hi) / 2
            if own(x0, x1, yb, mid, z0, z1) then hi = mid else lo = mid end
        end
        return lo - j.g, up - j.g
    end
    -- parties
    local prof = { at = g_time or 0, sig = j.sig, bent = j.bent, step = step, n = n, parts = {}, faces = {}, g = j.g, mark = m,
        arm = ax ~= nil and { x = ax, y = ay, z = az } or nil }
    local byName = {}
    for _, name in ipairs({ "coupe", "avant", "ventre", "arriere" }) do
        local p
        for i = 1, n do
            local eL, eR = body(i, 1), body(i, -1)
            if part[i] == name and eL ~= nil and eR ~= nil then
                p = p or { name = name, zB = Z0[i], zF = Z1[i], xL = eL, xR = eR, cells = { [1] = {}, [-1] = {} } }
                p.zF, p.xL, p.xR = Z1[i], max(p.xL, eL), min(p.xR, eR)
                -- bords au ras du sol à part : un objet bas passe sous ce qui est large en haut
                if E[1][1][i] ~= nil then
                    p.lowL, p.lowR = max(p.lowL or -1e9, E[1][1][i]), min(p.lowR or 1e9, E[1][-1][i])
                end
                for side = -1, 1, 2 do
                    for l = 1, 2 do
                        local e = E[l][side][i]
                        if e ~= nil and C1[l][side][i] - C0[l][side][i] > 0.01 then
                            local c = p.cells[side]
                            c[#c + 1] = { z0 = C0[l][side][i], z1 = C1[l][side][i], e = e, l = l }
                        end
                    end
                end
            end
        end
        if p ~= nil then
            p.y0, p.y1 = heights(p.xR, p.xL, p.zB, p.zF)
            if name == "ventre" then
                -- bouts exacts du morceau large, de chaque côté
                local zF, zB
                for side = -1, 1, 2 do
                    local b = belly[side]
                    if b ~= nil then
                        local f, r
                        for _, c in ipairs(p.cells[side]) do
                            if side * c.e >= side * b.e - V.PART_BELLY then
                                f, r = max(f or c.z1, c.z1), min(r or c.z0, c.z0)
                            end
                        end
                        b.zF, b.zB = f or b.zF, r or b.zB
                        zF, zB = max(zF or b.zF, b.zF), min(zB or b.zB, b.zB)
                    end
                end
                p.left, p.right = belly[1], belly[-1]
                p.zF, p.zB = zF or p.zF, zB or p.zB
            end
            prof.parts[#prof.parts + 1] = p
            byName[name] = p
        end
    end
    local function yRange(l, p)
        if l == 1 then
            return V.PART_FOOT, V.PART_SPLIT
        end
        return V.PART_SPLIT, max(V.PART_SPLIT + 0.2, min(top, p ~= nil and p.y1 or top))
    end
    for _, p in ipairs(prof.parts) do
        for side = -1, 1, 2 do
            for _, c in ipairs(p.cells[side]) do
                c.y0, c.y1 = yRange(c.l, p)
            end
        end
    end
    for _, f in ipairs(faces) do
        if byName[f.part] ~= nil then
            f.y0, f.y1 = yRange(f.l, byName[f.part])
            prof.faces[#prof.faces + 1] = f
        end
    end
    if arm ~= nil then
        local side = arm.side
        local inner = side * arm.body
        local p = { name = "bras", zB = Z0[arm.i0], zF = Z1[arm.i1], xL = side > 0 and arm.e or inner, xR = side > 0 and inner or arm.e,
            cells = { [1] = {}, [-1] = {} }, armSide = side }
        p.y0, p.y1 = heights(min(inner + side * 0.05, arm.e), max(inner + side * 0.05, arm.e), p.zB, p.zF)
        for i, e in pairs(arm.cells) do
            local c = p.cells[side]
            c[#c + 1] = { z0 = Z0[i], z1 = Z1[i], e = e, y0 = p.y0, y1 = p.y1, l = 2 }
        end
        prof.faces[#prof.faces + 1] = { l = 2, part = "bras", side = side, dir = 1, z = p.zF, i = inner, e = arm.e, c = 0, y0 = p.y0, y1 = p.y1 }
        prof.faces[#prof.faces + 1] = { l = 2, part = "bras", side = side, dir = -1, z = p.zB, i = inner, e = arm.e, c = 0, y0 = p.y0, y1 = p.y1 }
        prof.parts[#prof.parts + 1] = p
    end
    -- nom des formes qui font la largeur du ventre (à lire si la largeur étonne)
    local pb = byName.ventre
    if pb ~= nil then
        prof.shapes = {}
        for side = -1, 1, 2 do
            local e = side > 0 and pb.xL or pb.xR
            if own(min(e, e - side * 0.12), max(e, e - side * 0.12), j.g + V.PART_LOW, j.g + top, pb.zB, pb.zF) then
                prof.shapes[side] = tostring(getName ~= nil and V.own.id ~= nil and safe(getName, V.own.id) or "?")
            end
        end
    end
    prof.tests = j.tests
    return prof
end

local function sideText(e, side)
    return string.format("%.2f", side * e)
end

local PART_LABEL = { coupe = "coupe", avant = "avant", ventre = "ventre", arriere = "arrière", bras = "bras de vidange" }

-- nom d'une partie et de son côté, pour le journal
local function partLabel(name, side)
    if name == "ventre" or name == "avant" then
        return PART_LABEL[name] .. (side > 0 and " gauche" or " droit")
    end
    return PART_LABEL[name] .. (side > 0 and " à gauche" or " à droite")
end

local function profChanged(a, b)
    if a == nil or #a.parts ~= #b.parts then
        return true
    end
    for i, p in ipairs(b.parts) do
        local q = a.parts[i]
        if q.name ~= p.name or abs(q.xL - p.xL) >= V.SHAPE_LOG or abs(q.xR - p.xR) >= V.SHAPE_LOG or abs(q.zF - p.zF) > V.PART_STEP + 0.05
            or abs(q.zB - p.zB) > V.PART_STEP + 0.05 or abs(q.y0 - p.y0) >= 0.3 then
            return true
        end
    end
    return false
end

local function profLog(rec, prof)
    local t = {}
    for _, p in ipairs(prof.parts) do
        if p.name == "bras" then
            t[#t + 1] = string.format("bras de vidange %s m %s (de %.1f à %.1f m, entre %.2f et %.2f m de haut)", sideText(p.armSide > 0 and p.xL or p.xR, p.armSide),
                p.armSide > 0 and "à gauche" or "à droite", p.zB, p.zF, p.y0, p.y1)
        else
            local low = p.lowL ~= nil and (p.lowL < p.xL - 0.1 or p.lowR > p.xR + 0.1) and string.format(", %.2f et %.2f sous %.1f m de haut", p.lowL, -p.lowR, V.PART_SPLIT) or ""
            t[#t + 1] = string.format("%s %.2f m à gauche et %.2f m à droite (de %.1f à %.1f m%s ; %.2f à %.2f m de haut)", PART_LABEL[p.name], p.xL, -p.xR, p.zB, p.zF, low, p.y0, p.y1)
        end
    end
    log("parties de %s : %s ; mètres en long depuis le nœud racine, + vers l'avant ; %d tranches de %.2f m, %d boîtes%s%s", rec.name, table.concat(t, " ; "), prof.n, prof.step,
        prof.tests, prof.bent and ", éléments pas alignés" or "",
        prof.shapes ~= nil and string.format(" ; formes au bord du ventre : %s à gauche, %s à droite", tostring(prof.shapes[1] or "?"), tostring(prof.shapes[-1] or "?")) or "")
end

-- mesure des parties, machines de champ seulement : après la mesure du gabarit du même état, une machine à la fois
function V.partTick(root, s, now)
    if CollisionFlag == nil or overlapBox == nil or localToWorld == nil then
        return
    end
    local units = unitsOf(root, now)
    if units == nil then
        return
    end
    for _, u in ipairs(units) do
        local rec = u.v.fpShape
        if rec ~= nil and rec.res ~= nil and rec.res.source == "collisions" and alive(rec.node) then
            local j = rec.partJob
            if j ~= nil and j.sig ~= rec.sig then
                rec.partJob, j = nil, nil -- l'état a changé pendant la mesure
            end
            if j ~= nil then
                local ok = straight(u.v, u.node)
                if not ok and not j.bent then
                    j.bentAt = j.bentAt or now
                    if now - j.bentAt >= (j.first and V.PART_BENT or V.SHAPE_BENT_MS) then
                        j.bent = true
                    end
                end
                if ok or j.bent then
                    j.rx, j.ry, j.rz = getWorldRotation(rec.node)
                    j.budget = j.first and V.PART_FIRST or V.PART_FRAME
                    local fine, prof = pcall(partScan, rec, j)
                    if not fine and prof ~= V.PART_PAUSE then
                        rec.partJob = nil
                        error(prof, 0)
                    end
                    if fine then
                        rec.partJob = nil
                        prof.early, prof.bent = j.early, j.bent
                        rec.profs = rec.profs or {}
                        rec.profOrder = rec.profOrder or {}
                        if rec.profs[j.sig] == nil then
                            rec.profOrder[#rec.profOrder + 1] = j.sig
                            if #rec.profOrder > V.PART_KEEP then
                                rec.profs[table.remove(rec.profOrder, 1)] = nil
                            end
                        end
                        rec.profs[j.sig], rec.prof = prof, prof
                        if profChanged(rec.profSaid, prof) then
                            rec.profSaid = prof
                            profLog(rec, prof)
                        end
                    end
                end
                return
            end
            local known = rec.profs ~= nil and rec.profs[rec.sig] or nil
            if known ~= nil then
                rec.prof = known
            end
            -- [FP-DEBUT Capteur-parties-rapide]
            -- (24/12, 1.8.0.5 : bras relevé à 18:57:24, parties mesurées à 18:57:49 ; attente de la 2e mesure du gabarit, 16
            -- boîtes par regard, puis pause pendant le recul d'entrée) état jamais mesuré : mesure dès le premier gabarit,
            -- plus vite ; refaite au calme une fois le mouvement fini, ou une fois la machine droite
            local settled = (rec.stage or 1) >= V.PART_STAGE
            local want
            if known == nil then
                want = (rec.stage or 1) >= 2
            else
                want = settled and (known.early or now - known.at >= V.PART_REDO
                    or (known.bent and now - known.at >= V.PART_BENT and straight(u.v, u.node)))
            end
            -- [FP-FIN Capteur-parties-rapide]
            if rec.job == nil and rec.res.sig == rec.sig and want then
                local x, y, z = getWorldTranslation(rec.node)
                rec.partJob = { first = known == nil, early = not settled, sig = rec.sig, res = rec.res, g = groundY(x, z) - y, tests = 0, budget = 0, memo = {}, ids = {} }
                return
            end
        end
    end
end

-- mesure de l'état du moment ; vrai en second si c'est celle d'un autre état (celui du moment n'est pas encore mesuré)
local function profOf(v)
    local rec = type(v) == "table" and v.fpShape or nil
    if rec == nil then
        return nil
    end
    local now = rec.profs ~= nil and rec.sig ~= nil and rec.profs[rec.sig] or nil
    if now ~= nil then
        return now, false, rec
    end
    return rec.prof, true, rec
end

-- Lecture. Parties d'une machine dans l'état du moment, repère de son nœud racine : liste de { name (« coupe »,
-- « avant », « ventre », « arriere », « bras »), zF, zB (m en long, + avant), xL, xR (m en travers, + gauche ; pour le
-- bras, seulement ce qui dépasse), y0, y1 (m au-dessus du sol), lowL, lowR (bords sous PART_SPLIT m de haut), left,
-- right (ventre : { e, zB, zF } de chaque côté), stale (vrai : mesure d'un autre état) } ; nil si jamais mesuré.
-- Une partie absente n'est pas dans la liste
function V.parts(vehicle)
    local prof, stale = profOf(vehicle)
    if prof == nil then
        return nil
    end
    local list = { at = prof.at, stale = stale }
    for _, p in ipairs(prof.parts) do
        list[#list + 1] = { name = p.name, zF = p.zF, zB = p.zB, xL = p.xL, xR = p.xR, y0 = p.y0, y1 = p.y1, lowL = p.lowL, lowR = p.lowR,
            left = p.left, right = p.right, stale = stale }
    end
    return list
end
fpp.partLabel, fpp.profOf = partLabel, profOf -- [morceau]
