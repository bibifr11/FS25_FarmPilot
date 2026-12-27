-- ============================================================================================================
-- FarmPilot : RootHarvesterArmShape.lua
-- Arracheuses, bras monté au-delà de sa butée (RootHarvesterArmOver.lua) : forme du dessous du bras, pour savoir à quelle
-- hauteur il sera à un angle où il n'est pas encore.
--
-- D'où ça vient (27/12, 1.8.4.3, OptiTraxx, champ 27, 10:36:37 à 10:37:12) : la place de la benne se calcule pendant
-- l'arrivée, sur le bras tel qu'il sera au vidage. Son dessous y était compté « bout du bras moins une épaisseur », cette
-- épaisseur étant relevée sur le bras levé au plus haut. Très penché, le bras est plus épais à la verticale : l'angle prévu
-- pour le vidage était trop grand, le bout prévu à 3,73 m de l'axe de la machine alors qu'il y est à 4,30 m. Benne arrivée
-- à la place demandée, buse 66 cm dans la caisse au lieu de 10. Et le bras montait jusqu'à 30° au-delà de sa butée, où son
-- dessous est plus bas (3,95 m) qu'un peu avant (4,31 m).
--
-- - le dessous du bras est relevé par rayons sur SHAPE_IN m depuis le point de vidage, et gardé dans le repère de l'élément
--   qui tourne : à un autre angle, les mêmes points tournent avec lui ;
-- - seekOver : premier angle au-delà de la butée qui donne la hauteur voulue ; si aucun ne la donne, l'angle où le dessous
--   du bras est le plus haut.
--
-- Seulement quand le bras a dépassé ou va dépasser sa butée (st.belowIn) : sinon rien ne change. Enveloppes posées au
-- chargement : ADRootArm.newUnloader, measureBelow, underNow. Chargé par registerModes.lua après RootHarvesterArm.lua, avant
-- RootHarvesterArmOver.lua.
-- ============================================================================================================

ADRootArm.SHAPE_IN = 1.7     -- m vers la machine depuis le point de vidage : assez pour les 30° au-delà de la butée
ADRootArm.SHAPE_JUMP = 0.5   -- m de moins d'un rayon au suivant (0,1 m) : ce n'est plus le bras, c'est la machine
ADRootArm.SHAPE_HOLES = 3    -- rayons de suite sans rien toucher (0,1 m) : fin du bras
ADRootArm.SEEK_STEPS = 15    -- angles essayés au-delà de la butée (2° chacun)

local function terrainAt(x, z)
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

-- hauteur du dessous du bras au-dessus du sol à l'angle où il est mis ; nil : forme pas relevée, ou pas assez loin vers
-- la machine pour cet angle (compté comme avant)
local function shapeUnder(combine, st)
    local shape, base, tip = st.shape, AutoDrive.getPipeRoot(combine), AutoDrive.getDischargeNode(combine)
    if shape == nil or shape.tip ~= tip then
        return nil
    end
    local tx = localToLocal(tip, base, 0, 0, 0)
    local far = st.belowIn + ADRootArm.endBack(combine)
    local low, ps, ph = nil, nil, nil
    for _, p in ipairs(shape) do
        local x = localToLocal(shape.node, base, p[1], p[2], p[3])
        local wx, wy, wz = localToWorld(shape.node, p[1], p[2], p[3])
        local s, h = (tx - x) * shape.out, wy - terrainAt(wx, wz) -- s : m vers la machine depuis le point de vidage
        if ps ~= nil and s > far and ps < far then
            h = ph + (h - ph) * (far - ps) / (s - ps)
            s = far
        end
        if s <= far and s >= -ADRootArm.BELOW_OUT and (low == nil or h < low) then
            low = h
        end
        ps, ph = s, h
    end
    return ps ~= nil and ps > far - 0.1 and low or nil
end

local function measureShape(combine, st)
    local node = nil
    for _, tool in ipairs(st.tools) do
        if tool.more ~= nil then
            node = tool.t.node
            break
        end
    end
    if node == nil then
        return
    end
    local root, tip = AutoDrive.getPipeRoot(combine), AutoDrive.getDischargeNode(combine)
    local _, tx, ty, tz = ADRootArm.tipHeight(combine)
    local lx, ly, lz = worldToLocal(root, tx, ty, tz)
    local shape = { tip = tip, node = node, out = lx >= 0 and 1 or -1 }
    local combineRoot = combine.getRootVehicle ~= nil and combine:getRootVehicle() or combine
    local function want(actorId)
        local owner = ADRootArm.ownerOf(actorId)
        return owner ~= nil and (owner == combine or (owner.getRootVehicle ~= nil and owner:getRootVehicle() == combineRoot))
    end
    local mask, floor, last = CollisionFlag ~= nil and CollisionFlag.VEHICLE or 4294967295, ADRootArm.RAY_FLOOR, nil
    local holes = 0
    for i = -math.floor(ADRootArm.BELOW_OUT / 0.1 + 0.5), math.floor(ADRootArm.SHAPE_IN / 0.1 + 0.5) do
        local low, x, z = nil, 0, 0
        for k = -2, 2 do
            local wx, _, wz = localToWorld(root, lx - shape.out * i * 0.1, ly, lz + k * 0.25)
            local d = ADRootArm.cast(wx, terrainAt(wx, wz) + floor, wz, 0, 1, 0, ADRootArm.RAY_UP, mask, want)
            if d ~= nil and (low == nil or floor + d < low) then
                low, x, z = floor + d, wx, wz
            end
        end
        if low == nil then
            holes = last ~= nil and holes + 1 or 0
            if holes >= ADRootArm.SHAPE_HOLES then
                break
            end
        elseif last ~= nil and low < last - ADRootArm.SHAPE_JUMP * (holes + 1) then
            break
        else
            last, holes = low, 0
            shape[#shape + 1] = { worldToLocal(node, x, terrainAt(x, z) + low, z) }
        end
    end
    st.shape = #shape > 1 and shape or nil
end

local baseNewUnloader = ADRootArm.newUnloader
function ADRootArm.newUnloader(combine, st, ...)
    st.shape, st.aim = nil, nil
    return baseNewUnloader(combine, st, ...)
end

local baseMeasureBelow = ADRootArm.measureBelow
function ADRootArm.measureBelow(combine, st)
    baseMeasureBelow(combine, st)
    if st.belowIn ~= nil then
        measureShape(combine, st)
    end
end

local baseUnderNow = ADRootArm.underNow
function ADRootArm.underNow(combine, st)
    return st.belowIn ~= nil and shapeUnder(combine, st) or baseUnderNow(combine, st)
end

-- met l'élément tool (put : sa pose, angle en rad) au premier angle, depuis sa butée, où le dessous du bras est à need ;
-- aucun : là où il est le plus haut. Rend cet angle ; l'appelant remet l'élément où il était
function ADRootArm.seekOver(combine, st, tool, need, put)
    local function underAt(rot)
        put(tool, rot)
        return ADRootArm.underNow(combine, st)
    end
    local best, high, prev = tool.up, underAt(tool.up), tool.up
    if high < need then
        for i = 1, ADRootArm.SEEK_STEPS do
            local rot = tool.up + (tool.more - tool.up) * i / ADRootArm.SEEK_STEPS
            local h = underAt(rot)
            if h >= need then
                best = rot
                for _ = 1, 8 do
                    local mid = (prev + best) / 2
                    if underAt(mid) >= need then
                        best = mid
                    else
                        prev = mid
                    end
                end
                break
            elseif h > high then
                best, high = rot, h
            end
            prev = rot
        end
    end
    put(tool, best)
    return best
end
