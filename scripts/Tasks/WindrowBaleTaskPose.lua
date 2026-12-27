-- [morceau] Pose : position, taille et rayon de l'ensemble. Suite de WindrowBaleTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowBaleTask = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowBaleTask -- [morceau]
local normalize, dist2, sideOf, Ref = fpp.normalize, fpp.dist2, fpp.sideOf, fpp.Ref -- [morceau]

-- axe x (local) d'un nœud tourné vers d (côté gauche pour le moteur du jeu)
local function handOf(node)
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    local sx, _, sz = localDirectionToWorld(node, 1, 0, 0)
    local c = hz * sx - hx * sz
    return c >= 0 and 1 or -1
end

local function rootOf(object)
    return object.rootNode or (object.components ~= nil and object.components[1] ~= nil and object.components[1].node) or nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Géométrie : tracteur, attelage, pick-up
-- ------------------------------------------------------------------------------------------------------------
function ADWindrowBaleTask:tractorPose()
    local node = self.vehicle.components[1].node
    local x, y, z = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    dx, dz = normalize(dx, dz)
    return x, y, z, dx, dz
end

function ADWindrowBaleTask:balerDir()
    local root = rootOf(self.baler)
    local dx, _, dz = localDirectionToWorld(root, 0, 0, 1)
    return normalize(dx, dz)
end

-- zones de travail « presse » (le pick-up) de la presse
function ADWindrowBaleTask:pickupAreas()
    if self.areas ~= nil then
        return self.areas
    end
    local b = self.baler
    local list = {}
    if WorkAreaType ~= nil and WorkAreaType.BALER ~= nil and b.getTypedWorkAreas ~= nil then
        local ok, typed = FarmPilotCall(b.getTypedWorkAreas, b, WorkAreaType.BALER)
        if ok and type(typed) == "table" then
            for _, a in pairs(typed) do
                if type(a) == "table" and a.width ~= nil and a.height ~= nil then
                    list[#list + 1] = a
                end
            end
        end
    end
    if #list == 0 and b.spec_workArea ~= nil and type(b.spec_workArea.workAreas) == "table" then
        for _, a in ipairs(b.spec_workArea.workAreas) do
            if a.width ~= nil and a.height ~= nil and (WorkAreaType == nil or WorkAreaType.BALER == nil or a.type == WorkAreaType.BALER) then
                list[#list + 1] = a
            end
        end
    end
    self.areas = list
    return list
end

-- milieu du pick-up : centre des zones de travail « presse » (parallélogramme start / width / height : milieu de
-- width et height) ; sinon milieu des repères IA ; sinon la presse elle-même
function ADWindrowBaleTask:pickupPosition()
    local areas = self:pickupAreas()
    if #areas > 0 then
        local sx, sy, sz = 0, 0, 0
        for _, a in ipairs(areas) do
            local wx, wy, wz = getWorldTranslation(a.width)
            local hx, hy, hz = getWorldTranslation(a.height)
            sx, sy, sz = sx + (wx + hx) / 2, sy + (wy + hy) / 2, sz + (wz + hz) / 2
        end
        return sx / #areas, sy / #areas, sz / #areas, "zone de travail"
    end
    if self.baler.getAIMarkers ~= nil then
        local ok, l, r = FarmPilotCall(self.baler.getAIMarkers, self.baler)
        if ok and l ~= nil and r ~= nil then
            local lx, ly, lz = getWorldTranslation(l)
            local rx, ry, rz = getWorldTranslation(r)
            return (lx + rx) / 2, (ly + ry) / 2, (lz + rz) / 2, "repères IA"
        end
    end
    local x, y, z = getWorldTranslation(rootOf(self.baler))
    return x, y, z, "centre de la presse"
end

-- (17/11) largeur du pick-up : start -> width de la zone de travail « presse » (la plus large) ; PICKUP_WIDTH sinon
function ADWindrowBaleTask:pickupWidth()
    local w = 0
    for _, a in ipairs(self:pickupAreas()) do
        if a.start ~= nil and a.width ~= nil then
            local ok, sx, _, sz = FarmPilotCall(getWorldTranslation, a.start)
            local ok2, wx, _, wz = FarmPilotCall(getWorldTranslation, a.width)
            if ok and ok2 and tonumber(sx) ~= nil and tonumber(wx) ~= nil then
                w = math.max(w, dist2(sx, sz, wx, wz))
            end
        end
    end
    return w > 0.3 and w or ADWindrowBaleTask.PICKUP_WIDTH
end

-- point d'attelage de la presse (nœud de son attelage d'entrée), nil si inconnu ou presse automotrice
function ADWindrowBaleTask:hitchPosition()
    local b = self.baler
    if b == self.vehicle or b.getActiveInputAttacherJoint == nil then
        return nil
    end
    local ok, j = FarmPilotCall(b.getActiveInputAttacherJoint, b)
    if ok and type(j) == "table" and j.node ~= nil then
        return getWorldTranslation(j.node)
    end
    return nil
end

-- rayon de braquage de l'ensemble : celui du chercheur de chemin (presse comprise), sinon TURN_RADIUS
function ADWindrowBaleTask:turnRadius()
    local pf = self.vehicle.ad.pathFinderModule
    local r = pf ~= nil and (pf.realTurnRadius or pf.minTurnRadius) or nil
    if (type(r) ~= "number" or r <= 0) and AutoDrive ~= nil and AutoDrive.getDriverRadius ~= nil then
        local ok, rr = FarmPilotCall(AutoDrive.getDriverRadius, self.vehicle)
        r = ok and rr or nil
    end
    if type(r) ~= "number" or r <= 0 then
        r = ADWindrowBaleTask.TURN_RADIUS
    end
    return r
end

-- { behind (tracteur -> pick-up, ensemble droit), gx (pick-up sur le côté, axe x de la presse), hand, hitchBack
--   (tracteur -> attelage), tow (attelage -> essieu estimé), rho, front, halfWidth, balerHalfWidth, length, rigid }
function ADWindrowBaleTask:measureGeometry()
    local v, b = self.vehicle, self.baler
    local tnode = v.components[1].node
    local px, py, pz, src = self:pickupPosition()
    local geo = { source = src, rho = self:turnRadius() }
    geo.front = (v.size ~= nil and v.size.length ~= nil and v.size.length / 2 + (v.size.lengthOffset or 0)) or 2.5
    geo.halfWidth = (v.size ~= nil and v.size.width ~= nil and v.size.width / 2) or 1.4
    geo.balerHalfWidth = (b.size ~= nil and b.size.width ~= nil and b.size.width / 2) or 1.5
    geo.pickupWidth = self:pickupWidth()
    if b == v then
        local lx, _, lz = worldToLocal(tnode, px, py, pz)
        geo.rigid = true
        geo.hand = handOf(tnode)
        geo.gx = lx
        geo.behind = -lz
        geo.hitchBack = 0
        geo.tow = 0
        geo.length = 0
        return geo
    end
    local root = rootOf(b)
    geo.hand = handOf(root)
    local bx, _, bz = worldToLocal(root, px, py, pz)
    local hx, hy, hz = self:hitchPosition()
    if hx ~= nil then
        local _, _, tz = worldToLocal(tnode, hx, hy, hz)
        local hbx, _, hbz = worldToLocal(root, hx, hy, hz)
        geo.hitchBack = -tz
        geo.hitchToPickup = math.max(0.3, hbz - bz)
        geo.gx = bx - hbx
    else
        local _, _, tz = worldToLocal(tnode, px, py, pz)
        geo.hitchBack = geo.front
        geo.hitchToPickup = math.max(0.5, -tz - geo.hitchBack)
        geo.gx = bx
    end
    geo.behind = geo.hitchBack + geo.hitchToPickup
    local axleZ = self:axleZ(root)
    if axleZ ~= nil and hx ~= nil then
        local _, _, hbz = worldToLocal(root, hx, hy, hz)
        geo.tow = math.max(geo.hitchToPickup, hbz - axleZ)
        geo.towSource = "roues"
    else
        geo.tow = geo.hitchToPickup + ADWindrowBaleTask.PICKUP_TO_AXLE
        geo.towSource = "estimé"
    end
    geo.length = (b.size ~= nil and b.size.length ~= nil and b.size.length) or (geo.tow + 1.5)
    return geo
end

-- essieu de la presse (z dans son repère) : roues du jeu (spec_wheels), les plus grandes seulement (pas les roues de
-- jauge du pick-up) ; nil si illisible
function ADWindrowBaleTask:axleZ(root)
    local spec = self.baler.spec_wheels
    if spec == nil or type(spec.wheels) ~= "table" then
        return nil
    end
    local list, maxR = {}, 0
    for _, w in ipairs(spec.wheels) do
        local x, y, z = nil, nil, nil
        local node = w.repr or w.driveNode
        if node ~= nil then
            local ok, a, b, c = FarmPilotCall(getWorldTranslation, node)
            if ok then
                x, y, z = a, b, c
            end
        elseif w.node ~= nil and w.physics ~= nil and w.physics.positionZ ~= nil then
            local ok, a, b, c = FarmPilotCall(localToWorld, w.node, w.physics.positionX or 0, w.physics.positionY or 0, w.physics.positionZ)
            if ok then
                x, y, z = a, b, c
            end
        end
        if x ~= nil then
            local _, _, lz = worldToLocal(root, x, y, z)
            local r = w.physics ~= nil and tonumber(w.physics.radius) or (tonumber(w.radius) or 0)
            list[#list + 1] = { z = lz, r = r }
            maxR = math.max(maxR, r)
        end
    end
    local sum, n = 0, 0
    for _, e in ipairs(list) do
        if e.r >= maxR * 0.8 then
            sum, n = sum + e.z, n + 1
        end
    end
    return n > 0 and sum / n or nil
end

-- point d'attelage (ou à défaut, derrière le tracteur) : distance aux bouts des andains
function ADWindrowBaleTask:hitchPoint()
    local hx, _, hz = self:hitchPosition()
    if hx ~= nil then
        return hx, hz
    end
    local tx, _, tz, dx, dz = self:tractorPose()
    local back = self.geo ~= nil and self.geo.hitchBack or 2
    return tx - dx * back, tz - dz * back
end

-- (18/11) trajectoire prévue quand le pick-up est à l'abscisse s : tracteur (point suivi : ligne décalée de la distance
-- tracteur -> pick-up dans le sens de la ligne) et son sens, attelage, essieu et sens de la presse (traînée : du pick-up
-- vers l'attelage). (19/11) ref : ligne d'un bout au choix (sinon la ligne suivie)
function ADWindrowBaleTask:predictedPose(s, ref)
    ref = ref or self.ref
    local geo = self.geo
    local function tractorAt(t)
        local px, pz = Ref.point(ref, t)
        local ux, uz = Ref.tangent(ref, t, 1)
        local sx, sz = sideOf(geo.hand, ux, uz)
        return px + ux * geo.behind - sx * geo.gx, pz + uz * geo.behind - sz * geo.gx, px, pz, ux, uz
    end
    local tx, tz, px, pz, ux, uz = tractorAt(s)
    local ax2, az2 = tractorAt(s - 1)
    local bx2, bz2 = tractorAt(s + 1)
    local hx, hz = normalize(bx2 - ax2, bz2 - az2)
    if hx == 0 and hz == 0 then
        hx, hz = ux, uz
    end
    local pose = { tx = tx, tz = tz, hx = hx, hz = hz, px = px, pz = pz }
    if not geo.rigid then
        local hX, hZ = tx - hx * geo.hitchBack, tz - hz * geo.hitchBack
        local bux, buz = normalize(hX - px, hZ - pz)
        if bux == 0 and buz == 0 then
            bux, buz = hx, hz
        end
        pose.hX, pose.hZ = hX, hZ
        pose.bux, pose.buz = bux, buz
        pose.ax, pose.az = hX - bux * geo.tow, hZ - buz * geo.tow
    end
    return pose
end
