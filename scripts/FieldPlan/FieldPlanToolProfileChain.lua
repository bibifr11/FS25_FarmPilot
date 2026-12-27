-- [morceau] Chain : chaîne d'attelage, rayon et articulation. Suite de FieldPlanToolProfile.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FPToolProfile = nil end -- [morceau]
local fpp = FarmPilotParts.FieldPlanToolProfile -- [morceau]
local call, round, localXZ, rootNode, directionNode, attachedOf = fpp.call, fpp.round, fpp.localXZ, fpp.rootNode, fpp.directionNode, fpp.attachedOf -- [morceau]
local fullName, KIND_DEFAULTS = fpp.fullName, fpp.KIND_DEFAULTS -- [morceau]
local atan = math.atan -- [morceau]

-- position (x, z) d'un nœud dans le repère d'un autre (x + = gauche, z + = avant)
local attachSwing -- (28/11) défini plus bas, avant pivotAngle

-- ------------------------------------------------------------------------------------------------------------
-- Rayon de l'attelage
-- ------------------------------------------------------------------------------------------------------------
-- Calcul pur (testable hors jeu). Virage établi : le tracteur tourne autour d'un centre, son essieu arrière sur un
-- cercle de rayon r. Chaque outil traîné : attelage à h m derrière l'essieu de l'unité qui le tire, essieu de
-- l'outil à L m derrière l'attelage. L'attelage est sur un cercle de rayon sqrt(r² + h²), l'essieu de l'outil sur
-- un cercle de rayon sqrt(r² + h² - L²) et l'angle d'attelage vaut atan(h / r) + atan(L / rOutil).
-- chain = { { h =, L =, maxAngle = }, ... } (de l'avant vers l'arrière). Rend le plus petit rayon du tracteur
-- (>= r0) pour lequel aucun angle d'attelage ne dépasse son maximum, ou nil si aucun sous MAX_RADIUS.
function FPToolProfile.chainRadius(r0, chain)
    local function fits(R)
        local r = R
        for _, u in ipairs(chain) do
            local rh2 = r * r + u.h * u.h
            if rh2 <= u.L * u.L then
                return false
            end
            local rt = math.sqrt(rh2 - u.L * u.L)
            local gamma = atan(u.h / r) + atan(u.L / rt)
            if gamma > u.maxAngle then
                return false
            end
            r = rt
        end
        return true
    end
    if #chain == 0 or fits(r0) then
        return r0
    end
    local lo, hi = r0, r0
    while not fits(hi) do
        lo = hi
        hi = hi * 1.5
        if hi > FPToolProfile.MAX_RADIUS then
            return nil
        end
    end
    for _ = 1, 30 do
        local mid = (lo + hi) / 2
        if fits(mid) then
            hi = mid
        else
            lo = mid
        end
    end
    return hi
end

local jointTypeNames = nil
local function jointTypeName(jointType)
    if jointTypeNames == nil then
        jointTypeNames = {}
        if AttacherJoints ~= nil and type(AttacherJoints.jointTypeNameToInt) == "table" then
            for name, id in pairs(AttacherJoints.jointTypeNameToInt) do
                jointTypeNames[id] = string.lower(tostring(name))
            end
        end
    end
    return jointTypeNames[jointType]
end

local function inputJoint(o)
    if o.getActiveInputAttacherJoint == nil then
        return nil
    end
    local ok, j = call(o.getActiveInputAttacherJoint, o)
    return ok and j or nil
end

-- centre de l'essieu (moyenne des roues) dans le repère du corps de l'outil, ou nil sans roues
local function axleZ(o)
    local spec = o.spec_wheels
    local root = rootNode(o)
    if spec == nil or type(spec.wheels) ~= "table" or #spec.wheels == 0 or root == nil then
        return nil
    end
    local sum, n = 0, 0
    for _, wheel in ipairs(spec.wheels) do
        local node = wheel.repr or wheel.node
        local _, z = localXZ(node, root)
        if z ~= nil then
            sum, n = sum + z, n + 1
        end
    end
    if n == 0 then
        return nil
    end
    return sum / n
end

-- (28/11) fourrières d'abord : réglage du type de travail ; travail du sol (cultivateur, déchaumeur, herse...)
-- aussi, sauf la charrue (labour : lignes d'abord)
function FPToolProfile.headlandFirstFor(kind, isPlough)
    if kind == "sol" then
        return isPlough ~= true
    end
    local d = KIND_DEFAULTS[kind]
    return d ~= nil and d.headlandFirst == true
end

-- (28/11) rotation Y permise à l'attelage de l'outil (rad, la plus grande des limites baissé / levé), ou nil
attachSwing = function(o)
    if o == nil or o.getAttacherVehicle == nil then
        return nil
    end
    local ok, parent = call(o.getAttacherVehicle, o)
    local spec = ok and parent ~= nil and parent.spec_attacherJoints or nil
    if spec == nil or type(spec.attachedImplements) ~= "table" then
        return nil
    end
    for _, impl in ipairs(spec.attachedImplements) do
        if impl.object == o then
            local lo = type(impl.lowerRotLimit) == "table" and tonumber(impl.lowerRotLimit[2]) or nil
            local up = type(impl.upperRotLimit) == "table" and tonumber(impl.upperRotLimit[2]) or nil
            local a = math.max(math.abs(lo or 0), math.abs(up or 0))
            return a > 0 and a or nil
        end
    end
    return nil
end

-- angle d'attelage permis si l'outil pivote derrière ce qui le tire (traîné ou semi-porté), sinon nil (porté)
local function pivotAngle(o, joint)
    local name = joint ~= nil and jointTypeName(joint.jointType) or nil
    if name ~= nil and string.find(name, "trailer", 1, true) ~= nil then
        return FPToolProfile.TRAILER_MAX_ANGLE, "traine"
    end
    if o.getAITurnRadiusLimitation ~= nil then
        local ok, _, rotationNode = call(o.getAITurnRadiusLimitation, o)
        if ok and rotationNode ~= nil then
            return FPToolProfile.SEMIMOUNTED_MAX_ANGLE, "semiporte"
        end
    end
    -- (28/11) accroché en 3 points mais libre de pivoter sur les bras (limite de rotation Y de l'attelage, outil
    -- baissé) : semi-porté, pivot au point d'attelage
    local swing = attachSwing(o)
    if swing ~= nil and swing >= FPToolProfile.INTERNAL_PIVOT_MIN then
        return math.min(swing, FPToolProfile.SEMIMOUNTED_MAX_ANGLE), "semiporte"
    end
    return nil, nil
end

-- (27/11) outil accroché en 3 points dont le corps pivote sur son propre timon (articulation entre deux parties de
-- l'outil, ex. planteuse semi-portée) : nœud de l'articulation et angle permis, sinon nil
local function internalPivot(o)
    local joints = o ~= nil and o.componentJoints or nil
    if type(joints) ~= "table" then
        return nil, nil
    end
    -- (28/11) n'importe quelle articulation de l'outil (Prios 440 : timon <-> attelage, parties 2 et 3) ; la plus libre
    local best, bestAngle = nil, nil
    for _, j in ipairs(joints) do
        local rl = j.rotLimit
        if type(rl) == "table" and type(rl[2]) == "number" and rl[2] >= FPToolProfile.INTERNAL_PIVOT_MIN and j.jointNode ~= nil
            and (bestAngle == nil or rl[2] > bestAngle) then
            best, bestAngle = j.jointNode, rl[2]
        end
    end
    if best == nil then
        return nil, nil
    end
    return best, math.min(bestAngle, FPToolProfile.SEMIMOUNTED_MAX_ANGLE)
end

-- rayon donné dans le fichier de l'outil (aiTurnRadiusLimitation#radius), ou 0
local function xmlRadius(o)
    if o.getAITurnRadiusLimitation == nil then
        return 0
    end
    local ok, r = call(o.getAITurnRadiusLimitation, o)
    if ok and type(r) == "number" and r > 0 then
        return r
    end
    return 0
end

-- les chaînes d'outils pivotants depuis le tracteur (une par branche), chacune { {h, L, maxAngle, name}, ... }
local function buildChains(vehicle, dirNode, notes)
    local chains = {}
    -- parentRef : nœud de l'unité qui tire (essieu = z parentAxle dans ce repère)
    local function walk(object, parentRef, parentAxle, chain, depth)
        local children = attachedOf(object)
        local any = false
        for _, impl in ipairs(children) do
            local o = impl.object
            if o ~= nil and depth < FPToolProfile.MAX_DEPTH then
                local joint = inputJoint(o)
                local maxAngle, how = pivotAngle(o, joint)
                local az = axleZ(o)
                local root = rootNode(o)
                local _, hz = localXZ(joint ~= nil and joint.node or nil, parentRef)
                local _, jz = localXZ(joint ~= nil and joint.node or nil, root)
                -- outil traîné devant le tracteur (poussé) : ignoré, traité comme porté
                if maxAngle ~= nil and hz ~= nil and hz > parentAxle and depth == 0 then
                    maxAngle = nil
                end
                -- (27/11) accroché en 3 points mais le corps pivote sur l'outil (articulation) : semi-porté, pivot à
                -- l'articulation
                if maxAngle == nil and az ~= nil and root ~= nil then
                    local pnode, pAngle = internalPivot(o)
                    local _, pz = localXZ(pnode, parentRef)
                    local _, pzr = localXZ(pnode, root)
                    if pnode ~= nil and pz ~= nil and pzr ~= nil and pz <= parentAxle then
                        maxAngle, how, hz, jz = pAngle, "semiporte", pz, pzr
                    end
                end
                if maxAngle ~= nil and az ~= nil and hz ~= nil and jz ~= nil then
                    local unit = { h = parentAxle - hz, L = jz - az, maxAngle = maxAngle, name = fullName(o), how = how, object = o }
                    if unit.L > 0.3 then
                        local nextChain = {}
                        for i, u in ipairs(chain) do
                            nextChain[i] = u
                        end
                        nextChain[#nextChain + 1] = unit
                        any = true
                        walk(o, root, az, nextChain, depth + 1)
                    else
                        walk(o, parentRef, parentAxle, chain, depth + 1)
                        any = true
                    end
                else
                    if maxAngle ~= nil then
                        notes[#notes + 1] = "geometrie d'attelage illisible : " .. fullName(o)
                    end
                    walk(o, parentRef, parentAxle, chain, depth + 1)
                    any = true
                end
            end
        end
        if not any and #chain > 0 then
            chains[#chains + 1] = chain
        end
    end
    walk(vehicle, dirNode, 0, {}, 0)
    return chains
end

-- [FP-DEBUT Virage-articule 1.4.3.5]
-- récolteuse articulée (spec_combine + articulation) : rayon de braquage (m) au milieu de la machine, ou nil.
-- Longueur = écart entre les parties la plus en avant et la plus en arrière ; angle = butée de l'articulation
-- (35° si illisible). Deux moitiés égales : R = (L/2) (1 + cos g) / sin g
function FPToolProfile.articulatedRadius(vehicle)
    local aa = vehicle ~= nil and vehicle.spec_articulatedAxis or nil
    if vehicle == nil or vehicle.spec_combine == nil or aa == nil or aa.componentJoint == nil or type(vehicle.components) ~= "table" or #vehicle.components < 2 then
        return nil
    end
    local n0 = vehicle.components[1].node
    if n0 == nil or not entityExists(n0) then
        return nil
    end
    local hx, _, hz = localDirectionToWorld(n0, 0, 0, 1)
    local x0, _, z0 = getWorldTranslation(n0)
    local lo, hi = 0, 0
    for _, c in ipairs(vehicle.components) do
        if c.node ~= nil and entityExists(c.node) then
            local x, _, z = getWorldTranslation(c.node)
            local d = (x - x0) * hx + (z - z0) * hz
            lo, hi = math.min(lo, d), math.max(hi, d)
        end
    end
    local L = hi - lo
    if L < 1.5 or L > 15 then
        return nil
    end
    local g = (type(aa.rotMax) == "number" and aa.rotMax > 0.05 and aa.rotMax < 1.5) and aa.rotMax or math.rad(35)
    return (L / 2) * (1 + math.cos(g)) / math.sin(g)
end
-- [FP-FIN Virage-articule 1.4.3.5]

-- rayon (m) de l'attelage complet avec marge, le détail pour le journal et les chaînes d'outils pivotants
function FPToolProfile.readRadius(vehicle, objects, notes)
    local r0 = vehicle.maxTurningRadius
    if type(r0) ~= "number" or r0 <= 0 then
        r0 = FPToolProfile.DEFAULT_TRACTOR_RADIUS
        notes[#notes + 1] = "rayon du tracteur inconnu : " .. r0 .. " m"
    end
-- [FP-DEBUT Rayon-retour 1.4.3.9]
    -- (29/11 : « remets les rayons de virage comme ils étaient ») rayon articulé retiré du plan : rayon du jeu
-- [FP-FIN Rayon-retour 1.4.3.9]
    local radius, detail = r0, string.format("tracteur %.1f", r0)
    local chains = buildChains(vehicle, directionNode(vehicle), notes)
    for _, chain in ipairs(chains) do
        local r = FPToolProfile.chainRadius(r0, chain)
        local parts = {}
        for _, u in ipairs(chain) do
            parts[#parts + 1] = string.format("%s %s h=%.1f L=%.1f", u.name, u.how, u.h, u.L)
        end
        if r == nil then
            r = FPToolProfile.MAX_RADIUS
            notes[#notes + 1] = "attelage trop long pour l'angle permis, rayon plafonne"
        end
        detail = detail .. string.format(" ; %s -> %.1f", table.concat(parts, " / "), r)
        radius = math.max(radius, r)
    end
    -- rayon des coins arrondis des fourrières : rayon de chaque chaîne d'outils, semi-porté compris
    local corner = r0
    for _, chain in ipairs(chains) do
        -- (30/11) semi-porté compté aussi : la conduite garde l'outil sur la ligne (suivi traîné), un coin plus serré
        -- que son rayon envoie le tracteur dehors (champ 13, semoir semi-porté L=5.8 : coins à 9,3 m pour 13,4 m, tracteur à 7 m de la ligne)
        local r = FPToolProfile.chainRadius(r0, chain)
        corner = math.max(corner, r or FPToolProfile.MAX_RADIUS)
    end
    for _, o in ipairs(objects) do
        local x = xmlRadius(o)
        if x > radius then
            radius = x
            detail = detail .. string.format(" ; fichier %s %.1f", fullName(o), x)
        end
        corner = math.max(corner, x)
    end
    local cornerRadius = round(math.min(corner, radius) * FPToolProfile.RADIUS_MARGIN + FPToolProfile.RADIUS_EXTRA, 0.1)
    return round(radius * FPToolProfile.RADIUS_MARGIN + FPToolProfile.RADIUS_EXTRA, 0.1), detail, chains, cornerRadius, r0
end

-- attelage de l'outil principal : { kind = "porte" | "traine" | "semiporte", h, L }
-- h : essieu de ce qui tire -> point d'attelage (m, + = derrière) ; L : point d'attelage -> essieu de l'outil
-- (0 pour un outil porté). Outil porté sur un outil traîné : l'attelage de l'outil traîné.
function FPToolProfile.hitchOf(vehicle, tool, chains)
    local o, depth = tool, 0
    while o ~= nil and o ~= vehicle and depth < FPToolProfile.MAX_DEPTH do
        for _, chain in ipairs(chains) do
            for _, u in ipairs(chain) do
                if u.object == o then
                    return { kind = u.how, h = round(u.h, 0.1), L = round(u.L, 0.1) }
                end
            end
        end
        local parent = nil
        if o.getAttacherVehicle ~= nil then
            local ok, p = call(o.getAttacherVehicle, o)
            parent = ok and p or nil
        end
        o, depth = parent, depth + 1
    end
    -- porté (ou machine automotrice) : h = distance essieu du tracteur -> attelage de l'outil
    local h = 0
    local joint = tool ~= vehicle and inputJoint(tool) or nil
    if joint ~= nil then
        local _, z = localXZ(joint.node, directionNode(vehicle))
        if z ~= nil then
            h = -z
        end
    end
    return { kind = "porte", h = round(h, 0.1), L = 0 }
end
fpp.inputJoint, fpp.pivotAngle = inputJoint, pivotAngle -- [morceau]
