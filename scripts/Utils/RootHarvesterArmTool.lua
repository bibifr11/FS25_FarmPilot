-- [morceau] Tool : bras, hauteur et bout. Suite de RootHarvesterArm.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADRootArm = nil end -- [morceau]
local fpp = FarmPilotParts.RootHarvesterArm -- [morceau]
local log, vehicleName, terrainAt, rootOf, setAxis = fpp.log, fpp.vehicleName, fpp.terrainAt, fpp.rootOf, fpp.setAxis -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Éléments du bras qui règlent sa hauteur
-- ------------------------------------------------------------------------------------------------------------
-- angle d'un élément sur son axe, et ses trois angles
local function axisValue(node, axis)
    local rx, ry, rz = getRotation(node)
    if axis == 1 then
        return rx, rx, ry, rz
    elseif axis == 2 then
        return ry, rx, ry, rz
    end
    return rz, rx, ry, rz
end

-- rend la liste des éléments (le plus efficace d'abord) et le texte de ce qui a été trouvé
function ADRootArm.findTools(combine)
    local tools, notes = {}, {}
    local tip = AutoDrive.getDischargeNode(combine)
    local base = AutoDrive.getPipeRoot(combine)
    local spec = combine.spec_cylindered
    if tip == nil or base == nil or spec == nil or spec.movingTools == nil then
        return tools, "aucun outil mobile sur la machine"
    end
    local above = {}
    local node, count = tip, 0
    while node ~= nil and node ~= 0 and count < 100 do
        above[node] = count + 1 -- rang depuis le bout du bras
        node = getParent(node)
        count = count + 1
    end
    local outside = 0
    for _, t in pairs(spec.movingTools) do
        if t.node ~= nil and above[t.node] then
            local label = tostring(t.axis or "sans axe")
            if t.rotSpeed ~= nil and t.curRot ~= nil and t.rotMin ~= nil and t.rotMax ~= nil and t.rotMax > t.rotMin then
                local axis = t.rotationAxis or 1
                local cur, rx, ry, rz = axisValue(t.node, axis)
                local function tipAt(rot)
                    setAxis(t.node, axis, rot, rx, ry, rz)
                    local _, y = localToLocal(tip, base, 0, 0, 0)
                    return y
                end
                local hCur = tipAt(cur)
                local up, hUp, hLow = cur, hCur, hCur
                local range = t.rotMax - t.rotMin
                local steepest, last = 0, nil
                for i = 0, ADRootArm.PROBES do
                    local rot = t.rotMin + range * i / ADRootArm.PROBES
                    local h = tipAt(rot)
                    if h > hUp + 0.0001 then
                        up, hUp = rot, h
                    end
                    if h < hLow then
                        hLow = h
                    end
                    if last ~= nil then
                        steepest = math.max(steepest, math.abs(h - last))
                    end
                    last = h
                end
                setRotation(t.node, rx, ry, rz)
                local span = hUp - hLow
                if span >= ADRootArm.MIN_GAIN then
                    local speed = math.min(math.max(math.abs(t.rotSpeed), range / ADRootArm.SLOWEST), range / ADRootArm.FASTEST)
                    -- gain : m de hauteur du bout du bras par radian, au plus fort de la course (avec de la marge)
                    local gain = math.max(0.2, steepest / (range / ADRootArm.PROBES) * 1.3)
                    tools[#tools + 1] = { t = t, axis = axis, orig = cur, up = up, speed = speed, span = span, gain = gain, label = label, depth = above[t.node] }
                    notes[#notes + 1] = string.format("%s lève le bout du bras de %.2f m (à %.0f°, course %.0f° à %.0f°, le plus haut à %.0f°, encore %.2f m possibles)",
                        label, span, math.deg(cur), math.deg(t.rotMin), math.deg(t.rotMax), math.deg(up), hUp - hCur)
                else
                    notes[#notes + 1] = string.format("%s ne règle pas la hauteur (%.2f m)", label, span)
                end
            elseif t.transSpeed ~= nil then
                notes[#notes + 1] = label .. " en translation, pas commandé"
            elseif t.animName ~= nil or t.animSpeed ~= nil then
                notes[#notes + 1] = label .. " en animation, pas commandé"
            else
                notes[#notes + 1] = label .. " sans course lisible, pas commandé"
            end
        else
            outside = outside + 1
        end
    end
    table.sort(tools, function(a, b) return a.span > b.span end)
    if #notes == 0 then
        notes[1] = "aucun élément réglable entre le châssis et le bout du bras"
    end
    return tools, string.format("%s ; %d autre(s) outil(s) mobile(s) ailleurs sur la machine", table.concat(notes, " ; "), outside)
end

-- ------------------------------------------------------------------------------------------------------------
-- Commande d'un élément
-- ------------------------------------------------------------------------------------------------------------
function ADRootArm.setRotation(combine, t, axis, rot, dt)
    if not ADRootArm.plainOnly and Cylindered ~= nil and Cylindered.setAbsoluteToolRotation ~= nil then
        local ok, err = pcall(Cylindered.setAbsoluteToolRotation, combine, t, rot)
        if ok then
            return
        end
        ADRootArm.plainOnly = true
        log("commande du bras par la fonction du jeu impossible (%s) : commande directe, comme le grappin du chargeur", tostring(err))
    end
    local rx, ry, rz = getRotation(t.node)
    t.curRot[1], t.curRot[2], t.curRot[3] = rx, ry, rz
    t.curRot[axis] = math.min(math.max(rot, t.rotMin), t.rotMax)
    setRotation(t.node, t.curRot[1], t.curRot[2], t.curRot[3])
    pcall(SpecializationUtil.raiseEvent, combine, "onMovingToolChanged", t, math.abs(t.rotSpeed or 0), dt)
    if Cylindered ~= nil and Cylindered.setDirty ~= nil then
        pcall(Cylindered.setDirty, combine, t)
    end
    if combine.raiseDirtyFlags ~= nil and combine.spec_cylindered ~= nil then
        if t.dirtyFlag ~= nil then
            combine:raiseDirtyFlags(t.dirtyFlag)
        end
        combine:raiseDirtyFlags(combine.spec_cylindered.cylinderedDirtyFlag)
    end
end

-- un élément vers target, à sa vitesse, de reach radians au plus : true s'il a bougé ; false, true si le jeu le
-- tient bloqué
function ADRootArm.stepTool(combine, tool, target, dt, reach)
    local t = tool.t
    local cur = axisValue(t.node, tool.axis)
    local diff = target - cur
    if math.abs(diff) < 0.0005 then
        return false
    end
    if combine.getIsMovingToolActive ~= nil then
        local ok, active = pcall(combine.getIsMovingToolActive, combine, t)
        if ok and active == false then
            return false, true
        end
    end
    local step = tool.speed * dt
    if reach ~= nil and reach < step then
        step = reach
    end
    local rot = target
    if math.abs(diff) > step then
        rot = cur + (diff > 0 and step or -step)
    end
    ADRootArm.setRotation(combine, t, tool.axis, rot, dt)
    return true
end

-- monte de missing m : le premier élément qui n'est pas au plus haut ; rend bougé, plus rien à monter
function ADRootArm.raise(combine, st, dt, missing)
    local frozen = false
    for _, tool in ipairs(st.tools) do
        local moved, held = ADRootArm.stepTool(combine, tool, tool.up, dt, missing ~= nil and missing / tool.gain or nil)
        if moved then
            return true, false
        end
        frozen = frozen or held == true
    end
    st.frozen = frozen
    return false, true
end

-- redescend de excess m (nil : jusqu'à la position d'avant) : le dernier élément monté d'abord ; rend bougé
function ADRootArm.lower(combine, st, dt, excess)
    for i = #st.tools, 1, -1 do
        local tool = st.tools[i]
        if ADRootArm.stepTool(combine, tool, tool.orig, dt, excess ~= nil and excess / tool.gain or nil) then
            return true
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Mesures autour du bras
-- ------------------------------------------------------------------------------------------------------------
-- hauteur du bout du bras au-dessus du sol
function ADRootArm.tipHeight(combine)
    local x, y, z = getWorldTranslation(AutoDrive.getDischargeNode(combine))
    return y - terrainAt(x, z), x, y, z
end

-- [FP-DEBUT benne-bout-reel-du-bras]
-- Bout réel du bras. D'où ça vient (24/12, 1.8.0.6, Ventor 4150, vidage de 21:53) : le jeu fait tomber la récolte au
-- point de vidage (AutoDrive.getDischargeNode), et la place de la benne se réglait sur lui. Sur la Ventor il est dans
-- le vide, à 5,83 m de l'axe, alors que le bras s'arrête à 5,12 m (mesuré sur ses collisions, VehicleSense.lua) : la
-- caisse, à 5,70 m, restait 58 cm après la buse. Sur la Varitron le bras (5,04 m) va plus loin que le point de vidage
-- (4,78 m) : rien ne change.
-- Le bout est cherché sur les collisions de la machine, du point de vidage vers elle, à la hauteur du bras ; il est
-- gardé dans le repère du point de vidage (les deux bougent avec le dernier élément du bras) : juste dans toutes les
-- positions du bras, essayées ou réelles.
local function ownMask()
    return (CollisionFlag.VEHICLE or 0) + (CollisionFlag.DYNAMIC_OBJECT or 0)
end

ADRootArm.touch = {}
function ADRootArm.touch:onArm(id)
    local node = id
    for _ = 1, 12 do
        if node == nil or node == 0 then
            return true
        end
        local object = g_currentMission:getNodeObject(node)
        if object ~= nil then
            if object ~= self.combine and rootOf(object) ~= self.root then
                return true
            end
            local game = FieldWorkTaskGame
            if game ~= nil and game.isTriggerNode ~= nil and game.isTriggerNode(id) == true then
                return true
            end
            self.found = true
            return false
        end
        node = getParent(node)
    end
    return true
end

-- la machine a-t-elle quelque chose entre a0 et a1 m de son axe (côté side), y0 et y1, z0 et z1 (repère de root) ?
function ADRootArm.armIn(combine, root, side, a0, a1, y0, y1, z0, z1)
    local r = ADRootArm.touch
    r.combine, r.root, r.found = combine, rootOf(combine), false
    local x, y, z = localToWorld(root, side * (a0 + a1) / 2, (y0 + y1) / 2, (z0 + z1) / 2)
    local rx, ry, rz = getWorldRotation(root)
    overlapBox(x, y, z, rx, ry, rz, (a1 - a0) / 2, (y1 - y0) / 2, (z1 - z0) / 2, "onArm", r, ownMask(), true, true, true, true)
    r.combine, r.root = nil, nil
    return r.found
end

-- une mesure : de combien le bras s'arrête avant le point de vidage, et la hauteur de son bout ; nil : rien trouvé
function ADRootArm.readEnd(combine, root, side, a, y, z)
    local y0, y1, z0, z1 = y - ADRootArm.END_LOW, y + ADRootArm.END_HIGH, z - ADRootArm.END_ALONG, z + ADRootArm.END_ALONG
    if ADRootArm.armIn(combine, root, side, a, a + ADRootArm.END_BEYOND, y0, y1, z0, z1) then
        return 0, y
    end
    local free, hit = 0, ADRootArm.END_MAX
    if not ADRootArm.armIn(combine, root, side, a - hit, a, y0, y1, z0, z1) then
        return nil
    end
    for _ = 1, 8 do
        local mid = (free + hit) / 2
        if ADRootArm.armIn(combine, root, side, a - mid, a, y0, y1, z0, z1) then
            hit = mid
        else
            free = mid
        end
    end
    -- hauteur du bout : du bas au haut de ce qui est dans sa première tranche
    local from, to = a - hit - ADRootArm.END_SLAB, a
    local low, some = y0, y1
    for _ = 1, 7 do
        local mid = (low + some) / 2
        if ADRootArm.armIn(combine, root, side, from, to, y0, mid, z0, z1) then
            some = mid
        else
            low = mid
        end
    end
    local high, any = y1, y0
    for _ = 1, 7 do
        local mid = (high + any) / 2
        if ADRootArm.armIn(combine, root, side, from, to, mid, y1, z0, z1) then
            any = mid
        else
            high = mid
        end
    end
    return hit, (some + any) / 2
end

-- machine dépliée, bras sorti, benne appelée : mesuré jusqu'à deux réponses pareilles, puis gardé
function ADRootArm.findEnd(combine, t)
    local ad = combine.ad
    local tip, root = AutoDrive.getDischargeNode(combine), AutoDrive.getPipeRoot(combine)
    if tip == nil or root == nil or overlapBox == nil or CollisionFlag == nil or getWorldRotation == nil then
        return
    end
    local e = ad.fpArmEnd
    if e == nil or e.tip ~= tip then
        e = { tip = tip, tries = 0 }
        ad.fpArmEnd = e
    end
    if e.done or e.tries >= ADRootArm.END_TRIES or (e.t ~= nil and t >= e.t and t - e.t < ADRootArm.END_WAIT) then
        return
    end
    e.t = t
    local wx, wy, wz = getWorldTranslation(tip)
    local x, y, z = worldToLocal(root, wx, wy, wz)
    local side, a = x >= 0 and 1 or -1, math.abs(x)
    if a < ADRootArm.END_MAX + 1 then
        return -- bras dans l'axe : pas encore sorti
    end
    local back, height = ADRootArm.readEnd(combine, root, side, a, y, z)
    if back == nil then
        e.tries, e.ex = e.tries + 1, nil
        if e.tries >= ADRootArm.END_TRIES then
            log("%s : bout réel du bras pas trouvé à moins de %.1f m du point de vidage : la benne se place d'après le point de vidage du jeu",
                vehicleName(combine), ADRootArm.END_MAX)
        end
        return
    end
    local px, py, pz = localToWorld(root, side * (a - back), height, z)
    local ex, ey, ez = worldToLocal(tip, px, py, pz)
    if e.ex ~= nil and math.abs(ex - e.ex) <= ADRootArm.END_SAME and math.abs(ey - e.ey) <= ADRootArm.END_SAME and math.abs(ez - e.ez) <= ADRootArm.END_SAME then
        e.done, e.back = true, back
        log("%s : bras mesuré jusqu'à son bout réel : %s%.2f m de l'axe de la machine, point de vidage du jeu à %.2f m : %s", vehicleName(combine),
            back <= 0 and "au moins " or "", a - back, a,
            back < ADRootArm.END_MIN and "la benne se place d'après le point de vidage" or string.format("la buse s'arrête %.0f cm avant, la benne se place d'après elle", back * 100))
    end
    e.ex, e.ey, e.ez = ex, ey, ez
end

-- m entre le point de vidage du jeu et le bout réel du bras, en travers de la machine, bras tel qu'il est ; 0 : le même
function ADRootArm.endBack(combine)
    local e = combine.ad ~= nil and combine.ad.fpArmEnd or nil
    if e == nil or not e.done or e.back < ADRootArm.END_MIN or e.tip ~= AutoDrive.getDischargeNode(combine) then
        return 0
    end
    local root = AutoDrive.getPipeRoot(combine)
    local tx = localToLocal(e.tip, root, 0, 0, 0)
    local ex = localToLocal(e.tip, root, e.ex, e.ey, e.ez)
    return math.max(0, math.min(ADRootArm.END_MAX, tx >= 0 and tx - ex or ex - tx) - (e.less or 0))
end

-- Près de la machine le bras est plus bas : en haut de sa course et encore trop bas pour cette benne, elle ne pourrait pas
-- s'engager. Sa place s'écarte alors de END_LESS à la fois, au plus jusqu'au point de vidage du jeu (la place d'avant)
function ADRootArm.giveRoom(combine, st)
    if st.phase ~= "arrive" or st.leaving or ADRootArm.endBack(combine) <= 0 then
        return false
    end
    local e = combine.ad.fpArmEnd
    e.less = (e.less or 0) + ADRootArm.END_LESS
    st.tUnder = nil -- dessous du bras relu tout de suite, à la nouvelle place
    return true
end
-- [FP-FIN benne-bout-reel-du-bras]
