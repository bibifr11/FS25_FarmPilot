-- [morceau] Check : place libre, bande et train en recul. Suite de AutonomousHeaderBackIn.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderBackIn -- [morceau]
local unit, groundY, hasCrop, straightBefore = fpp.unit, fpp.groundY, fpp.hasCrop, fpp.straightBefore -- [morceau]

-- (16/11) aussi pour AutonomousHeaderCross.lua (route du tracteur droite avant l'entrée)
ADHeaderFlow.backInStraightBefore = straightBefore

-- premier mètre de culture en s'écartant de (x, z) dans le sens (nx, nz), entre from et to m ; nil : aucune
-- boîte (centre, sens, demi-largeur, demi-longueur), de 0,3 m à 3,3 m au-dessus du sol : un obstacle dedans ?
-- (l'attelage du tracteur lui-même ne compte pas : ADTrafficYieldModule:overlapHit)
local function boxHit(t, cx, cz, dx, dz, halfWidth, halfLength)
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield == nil or yield.overlapHit == nil then
        return false
    end
    return yield:overlapHit(cx, groundY(cx, cz) + 1.8, cz, MathUtil.getYRotationFromDirection(dx, dz), halfWidth, 1.5, halfLength) == true
end

-- (16/11) aussi pour AutonomousHeaderCross.lua
ADHeaderFlow.backInBoxHit = boxHit

-- (16/11) même boîte : un OBJET FIXE dedans (muret, clôture, poteau, arbre, bâtiment) ? Les véhicules ne comptent
-- pas ; l'attelage du tracteur et la barre non plus. Le masque est celui des objets du capteur avant
-- (ADCollSensorSplit.maskObjects) : le muret du champ 52 (« col02 », « col03 ») était vu par lui. 2e valeur : son nom
function ADHeaderFlow.fixedHit(t, job, cx, cz, dx, dz, halfWidth, halfLength)
    local yield = t ~= nil and t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield == nil then
        return false
    end
    local y, ry = groundY(cx, cz) + 1.8, MathUtil.getYRotationFromDirection(dx, dz)
    local ignored = yield.overlapIgnoreVehicle
    if job ~= nil and job.header ~= nil then
        yield.overlapIgnoreVehicle = job.header
    end
    local hit, name = false, nil
    if overlapBox ~= nil and CollisionFlag ~= nil and yield.overlapCallback ~= nil then
        local mask = (ADCollSensorSplit ~= nil and ADCollSensorSplit.maskObjects)
            or (CollisionFlag.DEFAULT + CollisionFlag.STATIC_OBJECT + CollisionFlag.TREE + CollisionFlag.BUILDING)
        yield.overlapHitCount, yield.overlapHitName, yield.overlapHitVehicle = 0, nil, nil
        overlapBox(cx, y, cz, 0, ry, 0, halfWidth, 1.5, halfLength, "overlapCallback", yield, mask, true, true, true, true)
        hit = (yield.overlapHitCount or 0) > 0 and not yield.overlapHitVehicle
        name = yield.overlapHitName
    elseif yield.overlapHitStatic ~= nil then
        hit = yield:overlapHitStatic(cx, y, cz, ry, halfWidth, 1.5, halfLength) == true
        name = yield.overlapHitName
    elseif yield.overlapHit ~= nil then
        hit = yield:overlapHit(cx, y, cz, ry, halfWidth, 1.5, halfLength) == true
        name = yield.overlapHitName
    end
    yield.overlapIgnoreVehicle = ignored
    return hit, name
end

-- (16/11) bande du chemin entre from et to m (repère du chemin : jx, jz, ux, uz, nx, nz), décalée de offset m vers
-- n, demi-largeur half : un objet fixe dessus ? (hit, nom)
function ADHeaderFlow.backInBandHit(t, job, lane, offset, from, to, half)
    if to - from < 0.5 then
        return false
    end
    local mid = (from + to) / 2
    local cx, cz = lane.jx + lane.ux * mid + lane.nx * offset, lane.jz + lane.uz * mid + lane.nz * offset
    return ADHeaderFlow.fixedHit(t, job, cx, cz, lane.ux, lane.uz, half, (to - from) / 2)
end

-- (16/11) l'attelage après l'entrée (s : backInStop), sur une demi-largeur half : la bande du milieu du chemin (de
-- from m jusqu'au décalage), celle du décalage, celle où il roule décalé jusqu'au nez du tracteur à l'arrêt, puis la
-- place où le nez du tracteur part d'abord au début de la marche arrière (vers la place de la remorque,
-- swing m au-delà de sa largeur, BACKIN_COUNTER_SWING par défaut) : un objet fixe ? (hit, nom, true si c'est cette
-- dernière place)
function ADHeaderFlow.backInTrainHit(t, job, lane, s, from, half, swing)
    local front = ADHeaderFlow.BACKIN_TRACTOR_FRONT
    local hit, name
    if s.bias > 0 then
        hit, name = ADHeaderFlow.backInBandHit(t, job, lane, 0, from, s.shiftFrom, half)
        if not hit then
            hit, name = ADHeaderFlow.backInBandHit(t, job, lane, s.bias / 2, s.shiftFrom, s.shiftTo, half + s.bias / 2)
        end
        if not hit then
            hit, name = ADHeaderFlow.backInBandHit(t, job, lane, s.bias, s.shiftTo, s.stop + front, half)
        end
    else
        hit, name = ADHeaderFlow.backInBandHit(t, job, lane, 0, from, s.stop + front, half)
    end
    if hit then
        return true, name, false
    end
    swing = swing or ADHeaderFlow.BACKIN_COUNTER_SWING
    hit, name = ADHeaderFlow.backInBandHit(t, job, lane, s.bias + swing / 2, s.stop - 4, s.stop + front, half + swing / 2)
    return hit, name, hit
end

-- (16/11) la caisse de la remorque pendant la marche arrière : l'essieu sur l'axe (q + a x reach x f), la caisse
-- tournée peu à peu du sens du chemin (f = 0) à celui de la remorque à la fin (theta vers n, f = 1). Un objet fixe
-- dans une de ces caisses, ou sur l'axe entre le chemin et l'essieu : (true, nom)
function ADHeaderFlow.backInSweepHit(t, job, s)
    local rig = s.rig
    local trailerWidth = (job.trailer.size ~= nil and job.trailer.size.width) or 3
    local trailerLength = (job.trailer.size ~= nil and job.trailer.size.length) or 12
    local half = trailerWidth / 2 + ADHeaderFlow.BACKIN_SWEEP_MARGIN
    for _, f in ipairs(ADHeaderFlow.BACKIN_SWEEP) do
        local phi = s.theta * f
        local tfx, tfz = math.cos(phi) * s.ux - math.sin(phi) * s.nx, math.cos(phi) * s.uz - math.sin(phi) * s.nz
        local tlx, tlz = tfz, -tfx
        local axX, axZ = s.qx + s.ax * s.reach * f, s.qz + s.az * s.reach * f
        local rootX, rootZ = axX - rig.rx * tlx - rig.rz * tfx, axZ - rig.rx * tlz - rig.rz * tfz
        local hit, name = ADHeaderFlow.fixedHit(t, job, rootX, rootZ, tfx, tfz, half, trailerLength / 2)
        if hit then
            return true, name
        end
    end
    local hit, name = ADHeaderFlow.fixedHit(t, job, s.qx + s.ax * s.reach / 2, s.qz + s.az * s.reach / 2, s.ax, s.az, half, s.reach / 2 + 1)
    return hit, name
end

local function cropEdge(x, z, nx, nz, from, to)
    local d = from
    while d <= to do
        if hasCrop(x + nx * d, z + nz * d) then
            return d
        end
        d = d + 0.5
    end
    return nil
end

-- sol praticable de (x, z) sur width m dans le sens (nx, nz) : ni culture, ni eau
local function isClear(x, z, nx, nz, width)
    local d = 1
    while d <= width do
        local px, pz = x + nx * d, z + nz * d
        if hasCrop(px, pz) or ADHeaderFlow.isWater(px, pz, groundY(px, pz)) then
            return false
        end
        d = d + 0.5
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- La courbe de la moissonneuse, du chemin jusque devant le cadre de la barre
-- ------------------------------------------------------------------------------------------------------------
-- le sol sous la courbe (la largeur de la moissonneuse) : pas d'eau, pas de marche, et pas de culture de l'autre
-- côté du chemin (côté champ, c'est celle du champ à récolter)
local function groundOk(lane, points)
    local half = lane.cw / 2 + 0.3
    local previous, previousY = nil, nil
    for _, p in ipairs(points) do
        local y = groundY(p.x, p.z)
        if previousY ~= nil and math.abs(y - previousY) > ADHeaderFlow.MAX_STEP_RISE then
            return false
        end
        local dx, dz = lane.ux, lane.uz
        if previous ~= nil then
            local ex, ez = unit(p.x - previous.x, p.z - previous.z)
            if ex ~= nil then
                dx, dz = ex, ez
            end
        end
        for _, side in ipairs({ 0, -half, half }) do
            -- GIANTS : la gauche du cap (dx, dz) = (dz, -dx)
            local sx, sz = p.x + dz * side, p.z - dx * side
            if ADHeaderFlow.isWater(sx, sz, groundY(sx, sz)) then
                return false
            end
            local across = (sx - lane.jx) * lane.nx + (sz - lane.jz) * lane.nz
            -- (16/11) barre en travers du chemin (lane.anyCrop) : la culture ne compte d'aucun côté, et pas de champ
            -- (même sans culture) du côté de la barre
            if (across < 0 or lane.anyCrop) and hasCrop(sx, sz) then
                return false
            end
            if lane.anyCrop and across > 0.5 and AutoDrive ~= nil and AutoDrive.checkIsOnField ~= nil and AutoDrive.checkIsOnField(sx, groundY(sx, sz), sz) == true then
                return false
            end
        end
        previous, previousY = p, y
    end
    return true
end
fpp.boxHit, fpp.cropEdge, fpp.isClear, fpp.groundOk = boxHit, cropEdge, isClear, groundOk -- [morceau]
