-- [morceau] Line : ligne d'approche d'une balle. Suite de BaleCollectTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADBaleCollectTask = nil end -- [morceau]
local fpp = FarmPilotParts.BaleCollectTask -- [morceau]
local rootOf, normalize, angleBetween = fpp.rootOf, fpp.normalize, fpp.angleBetween -- [morceau]

-- sens de l'axe x (local) d'un nœud par rapport à son axe z : même convention que le moteur, lue sur le nœud lui-même
local function handOf(node)
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    local sx, _, sz = localDirectionToWorld(node, 1, 0, 0)
    local c = hz * sx - hx * sz
    return c >= 0 and 1 or -1
end

-- axe x (local) d'un nœud tourné vers d
local function sideOf(node, dx, dz)
    local c = handOf(node)
    return c * dz, -c * dx
end

--[==[ Mis de côté (15/11) : la plus proche ne compte pas le virage de l'ensemble (un rang pris dans le désordre,
-- avec des boucles) ; remplacé par chooseBale (coût pour l'ensemble, virage et demi-tour compris)
ADBaleCollectTask.BEHIND_PENALTY = 20       -- m ajoutés à la distance d'une balle derrière le tracteur (demi-tour)

-- la plus proche (une balle derrière compte BEHIND_PENALTY m de plus)
function ADBaleCollectTask:nearest(list)
    local tx, _, tz, hx, hz = self:tractorPose()
    local best, bestCost = nil, math.huge
    for _, c in ipairs(list) do
        local dx, dz = c.x - tx, c.z - tz
        local cost = math.sqrt(dx * dx + dz * dz)
        if dx * hx + dz * hz < 0 then
            cost = cost + ADBaleCollectTask.BEHIND_PENALTY
        end
        if cost < bestCost then
            best, bestCost = c, cost
        end
    end
    return best
end
]==]

-- sens d'approche d'une balle, ronde ou carrée : du tracteur vers la balle, ligne qui passe par le tracteur avec le
-- bras (décalé de gx sur le côté) sur la balle ; balle trop près (à côté du tracteur) : du tracteur vers la balle
function ADBaleCollectTask:approachDir(c, gx)
    local tx, _, tz = self:tractorPose()
    local dx, dz = normalize(c.x - tx, c.z - tz)
    local root = rootOf(self.loader)
    if gx == nil or root == nil or MathUtil.vector2Length(c.x - tx, c.z - tz) <= math.abs(gx) + 1 then
        return dx, dz
    end
    for _ = 1, 3 do
        local sx, sz = sideOf(root, dx, dz)
        dx, dz = normalize(c.x - sx * gx - tx, c.z - sz * gx - tz)
    end
    return dx, dz
end

--[==[ Mis de côté (09/11) : balle carrée prise dans sa longueur ; le chemin pour s'y mettre demandait des virages
-- trop serrés pour la remorque, alors que le bras la prend dans n'importe quel sens
function ADBaleCollectTask:approachDir(c)
    local tx, _, tz = self:tractorPose()
    local dx, dz = normalize(c.x - tx, c.z - tz)
    if not c.round and c.bale.nodeId ~= nil then
        local bx, _, bz = localDirectionToWorld(c.bale.nodeId, 0, 0, 1)
        bx, bz = normalize(bx, bz)
        if bx * dx + bz * dz < 0 then
            bx, bz = -bx, -bz
        end
        return bx, bz
    end
    return dx, dz
end
]==]

-- (15/11) ligne d'approche de la balle c dans le sens d : P0 (point de la ligne au droit de la balle), côté s,
-- départ A (behind + APPROACH_RUN m avant P0 : ensemble droit quand le bras arrive) ; geo = { gx, behind, root, hand, aim }
-- (15/11) aim : décalage de visée (m), la ligne passe d'autant plus loin de la balle ; T = point visé par le bras
function ADBaleCollectTask:lineFor(c, dx, dz, geo)
    local hand = geo.hand or handOf(geo.root)
    local sx, sz = hand * dz, -hand * dx
    local off = (geo.aim or 0) * (geo.gx >= 0 and 1 or -1)
    local line = { bx = c.x, bz = c.z, dx = dx, dz = dz, sx = sx, sz = sz, gx = geo.gx, behind = geo.behind, aim = geo.aim or 0 }
    line.p0x, line.p0z = c.x - sx * (geo.gx + off), c.z - sz * (geo.gx + off)
    line.tx, line.tz = c.x - sx * off, c.z - sz * off
    line.back = math.max(ADBaleCollectTask.APPROACH_RUN * 0.5, geo.behind + ADBaleCollectTask.APPROACH_RUN)
    line.ax, line.az = line.p0x - dx * line.back, line.p0z - dz * line.back
    return line
end

-- (15/11) décalage de visée en m : réglage de la remorque relu à chaque balle (changé pendant le ramassage : pris
-- à la balle suivante)
function ADBaleCollectTask:aimOffset()
    local s = self.ctx ~= nil and self.ctx.settings or nil
    if self.ctx ~= nil and self.ctx.field ~= nil and self.ctx.toolKey ~= nil then
        local ok, live = FarmPilotCall(ADBaleLoaderManager.get, ADBaleLoaderManager, self.ctx.field, self.ctx.toolKey)
        if ok and live ~= nil then
            s = live
        end
    end
    return ADBaleLoaderManager.validAim(s ~= nil and s.aim or nil) / 100
end

-- géométrie de l'ensemble pour le choix : { gx, behind, root, hand, rho, aim } ; nil si la remorque n'a pas de bras
function ADBaleCollectTask:trainGeometry()
    local gx, behind = self:grabGeometry()
    local root = rootOf(self.loader)
    if gx == nil or root == nil then
        return nil
    end
    return { gx = gx, behind = behind, root = root, hand = handOf(root), rho = self:turnRadius(), aim = self:aimOffset() }
end

-- (15/11) écart du bras à la ligne du tracteur, décalage de visée compris (pour le sens d'approche)
local function aimedGx(geo)
    return geo.gx + (geo.aim or 0) * (geo.gx >= 0 and 1 or -1)
end

-- ligne d'approche de la cible, du tracteur vers la balle (déjà dans l'axe, ou approche directe)
function ADBaleCollectTask:makeLine(c)
    local geo = self:trainGeometry()
    if geo == nil then
        return nil
    end
    local dx, dz = self:approachDir(c, aimedGx(geo))
    return self:lineFor(c, dx, dz, geo)
end

--[==[ Mis de côté (15/11) : remplacé par lineFor (même ligne, sens d'approche au choix) et makeLine ci-dessus
-- ligne d'approche de la cible : P0 (point de la ligne au droit de la balle), sens d, côté xd, départ A
function ADBaleCollectTask:makeLine(c)
    local gx, behind = self:grabGeometry()
    if gx == nil then
        return nil
    end
    local dx, dz = self:approachDir(c, gx)
    local sx, sz = sideOf(rootOf(self.loader), dx, dz)
    local line = { bx = c.x, bz = c.z, dx = dx, dz = dz, sx = sx, sz = sz, gx = gx, behind = behind }
    line.p0x, line.p0z = c.x - sx * gx, c.z - sz * gx
    local back = math.max(ADBaleCollectTask.APPROACH_RUN * 0.5, behind + ADBaleCollectTask.APPROACH_RUN)
    line.ax, line.az = line.p0x - dx * back, line.p0z - dz * back
    return line
end
]==]

-- (15/11) ensemble déjà dans l'axe : tracteur et remorque dans le sens de la ligne, bras assez loin avant la balle
-- et à peu près sur sa trace (écart permis plus grand quand la balle est plus loin : le suivi a la place de le corriger)
function ADBaleCollectTask:isOnLine(line)
    local _, _, _, hx, hz = self:tractorPose()
    local lx, lz = self:loaderDir()
    if angleBetween(hx, hz, line.dx, line.dz) > ADBaleCollectTask.ON_LINE_ANGLE or angleBetween(lx, lz, line.dx, line.dz) > ADBaleCollectTask.ON_LINE_ANGLE then
        return false
    end
    local ax, _, az = self:grabPosition()
    local rx, rz = ax - (line.tx or line.bx), az - (line.tz or line.bz)
    local along = rx * line.dx + rz * line.dz
    local lateral = math.abs(rx * line.sx + rz * line.sz)
    return along <= -ADBaleCollectTask.ON_LINE_ARM_MIN and lateral <= ADBaleCollectTask.ON_LINE_DISTANCE + ADBaleCollectTask.ON_LINE_SLOPE * -along
end

--[==[ Mis de côté (15/11) : écart lu au tracteur seulement, et bras à 11 m au moins de la balle : après le
-- chargement en roulant la balle suivante du rang n'était plus « dans l'axe » (boucle pour la reprendre)
function ADBaleCollectTask:isOnLine(line)
    local tx, _, tz, hx, hz = self:tractorPose()
    local rx, rz = tx - line.p0x, tz - line.p0z
    local lateral = math.abs(rx * line.sx + rz * line.sz)
    local along = rx * line.dx + rz * line.dz
    local lx, lz = self:loaderDir()
    return lateral <= ADBaleCollectTask.ON_LINE_DISTANCE and angleBetween(hx, hz, line.dx, line.dz) <= ADBaleCollectTask.ON_LINE_ANGLE
        and angleBetween(lx, lz, line.dx, line.dz) <= ADBaleCollectTask.ON_LINE_ANGLE and along <= -(line.behind + 4)
end
]==]

-- (15/11) point sur le champ de la tâche (sans marge) ; pas de numéro de champ connu : compté sur le champ
function ADBaleCollectTask:isFieldPoint(x, z)
    local nums = self.ctx.fieldNums
    if nums == nil or next(nums) == nil then
        return true
    end
    local f = ADAutonomousManager.fieldAt(x, z)
    local n = f ~= nil and ADAutonomousManager.fieldNumber(f) or nil
    return n ~= nil and nums[tonumber(n) or n] == true
end

-- (15/11) une autre balle sous le tracteur ou la remorque sur la ligne, entre le départ (fromAlong, compté depuis
-- P0) et le moment où le bras passe sur la balle (le tracteur est alors behind m après P0)
function ADBaleCollectTask:lineHitsBale(line, target, list, fromAlong)
    local to = line.behind + 3
    for _, o in ipairs(list) do
        if o.bale ~= target.bale then
            local rx, rz = o.x - line.p0x, o.z - line.p0z
            local along = rx * line.dx + rz * line.dz
            if along >= fromAlong and along <= to and math.abs(rx * line.sx + rz * line.sz) < ADBaleCollectTask.BODY_HALF_WIDTH then
                return true
            end
        end
    end
    return false
end
fpp.aimedGx = aimedGx -- [morceau]
