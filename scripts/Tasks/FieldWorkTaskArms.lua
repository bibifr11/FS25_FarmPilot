-- ============================================================================================================
-- FarmPilot : FieldWorkTaskArms.lua
-- Travail au champ, vigne : capteurs de contact des bras d'un pulvé à bras (ex. Berthoud WinAir 1000).
-- 04/12/2026 (1.6.1.6, REX 4-070 GT + WinAir 1000 9,5 m, vigne 249 : demi-tours bras dépliés).
--
-- Règles :
-- - Bras = les pièces qui bougent au repli de l'outil (animations de repli du jeu : spec_foldable.foldingParts ->
--   spec_animatedVehicle, chaque pièce animée). Une boîte par bras, collée à lui (elle bouge, se replie et s'ouvre
--   avec lui), à sa hauteur (jamais au sol), MARGIN m de plus en largeur et en longueur autour de ses points (pas en hauteur).
-- - Pas de contact : rien ne change (demi-tour bras dépliés).
-- - Contact (obstacle physique : bâtiment, muret, poteau, arbre, véhicule ; pas le sol, pas son propre attelage,
--   jamais la vigne elle-même) : arrêt, bras repliés, puis il repart bras repliés.
-- - Bras repliés par un contact : boîtes « fantômes » des bras ouverts (relevées une fois l'outil vu déplié, dans le
--   repère de l'outil) : plus de contact pendant FREE_MS -> bras rouverts (arrêt pendant l'ouverture). Contact
--   pendant l'ouverture : repli à nouveau. Plus de MAX_FOLDS replis en FOLDS_WINDOW ms : bras laissés repliés
--   jusqu'à la fin du rang suivant.
-- - Seulement en vigne (plan avec rangs de vigne), seulement un pulvé (spec_sprayer) qui se replie.
-- - Boîtes dessinées et journal « [FP-Capteur] bras » avec la case « Capteurs FarmPilot » ; contact, repli,
--   ouverture : journal [FP-Plan] toujours.
-- - Réglage ON = false : comme avant.
--
-- Branché par : enveloppe sur FieldWorkTaskGame:drive (chargé après FieldWorkTaskGame.lua).
-- ============================================================================================================

local GM = FieldWorkTaskGame
if GM == nil then
    return
end

GM.ARMS = {
    ON = true,
    MARGIN = 0.10,      -- m de plus en largeur et en longueur autour du bras (pas en hauteur)
    CHECK_MS = 100,     -- ms entre deux lectures
    FREE_MS = 1000,     -- ms sans contact (bras ouverts) avant de rouvrir
    MIN_SIZE = 0.3,     -- m : pièce plus petite (vérin, tige) : pas un bras
    MAX_NODES = 400,    -- noeuds lus par bras au plus
    MAX_FOLDS = 3,      -- replis au plus en FOLDS_WINDOW ms
    FOLDS_WINDOW = 30000,
    FOLD_TIMEOUT = 30000, -- ms d'attente d'un repli / d'une ouverture au plus
    NOFOLD_HOLD_MS = 3000, -- ms d'arrêt au plus sur contact, outil sans repli
    SIDE = true,        -- repli du seul côté qui touche (pièces du côté bougées par FarmPilot)
    SIDE_MS = 3000,     -- ms d'un repli ou d'une ouverture d'un côté
}

local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a, b, c, d = pcall(f, ...)
    if ok then
        return a, b, c, d
    end
    return nil
end

local function log(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    print("[FP-Plan] " .. (ok and text or tostring(fmt)))
end

local function nameOf(o)
    return tostring(o ~= nil and o.getName ~= nil and safe(o.getName, o) or "?")
end

local function rootOf(o)
    return o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node) or nil
end

-- pulvé qui se replie (bras)
local function armsTool(o)
    local f = o.spec_foldable
    return o.spec_sprayer ~= nil and f ~= nil and f.foldingParts ~= nil and #f.foldingParts > 0 and o.spec_animatedVehicle ~= nil
        and o.setFoldState ~= nil
end

-- noeuds animés par le repli
local function armNodes(o)
    local list, seen = {}, {}
    local anims = o.spec_animatedVehicle.animations or {}
    for _, fp in ipairs(o.spec_foldable.foldingParts) do
        local anim = fp.animationName ~= nil and anims[fp.animationName] or nil
        -- [FP Bras-pieces-animees] (4/12 19h38, 1.6.2.5, WinAir 1000 : « 0 pièce animée ») noeud de la pièce : part.node, ou
        -- dans ses valeurs animées (part.animationValues[].node, jeu FS25)
        local function addNode(n)
            if type(n) == "number" and n ~= 0 and not seen[n] then
                seen[n] = true
                list[#list + 1] = n
            end
        end
        for _, part in ipairs(anim ~= nil and anim.parts or {}) do
            addNode(part.node)
            for _, av in ipairs(type(part.animationValues) == "table" and part.animationValues or {}) do
                addNode(type(av) == "table" and av.node or nil)
            end
        end
    end
    return list
end

-- points du bras (origines des noeuds et centres des formes sous lui) dans le repère de ref
local function armPoints(node, ref)
    local pts, count = {}, 0
    local function add(n, depth)
        if count >= GM.ARMS.MAX_NODES then
            return
        end
        count = count + 1
        -- [FP Bras-formes-visibles] (4/12 19h38, 1.6.2.5 : boîtes à côté des bras) seulement les formes visibles, pas
        -- les effets (jet, brouillard) ni les repères posés loin des bras
        local name = string.lower(tostring(getName(n) or ""))
        -- le bras lui-même (départ) n'est jamais écarté, quel que soit son nom
        if depth > 0 and GM.armsEffectName(name) then
            return
        end
        if depth > 0 and getVisibility ~= nil and safe(getVisibility, n) == false then
            return
        end
        -- [FP Bras-formes-type] (4/12 20h07, 1.6.2.9 : « Entity ... has invalid type » à chaque image, 3 images/s)
        -- boule englobante demandée seulement aux formes (ClassIds.SHAPE)
        local isShape = getHasClassId ~= nil and ClassIds ~= nil and ClassIds.SHAPE ~= nil and safe(getHasClassId, n, ClassIds.SHAPE) == true
        if isShape and getShapeBoundingSphere ~= nil then
            local cx, cy, cz, r = safe(getShapeBoundingSphere, n)
            if cx ~= nil and r ~= nil and r > 0 then
                pts[#pts + 1] = { localToLocal(n, ref, cx, cy, cz) }
                pts[#pts + 1] = { localToLocal(n, ref, 0, 0, 0) }
            end
        elseif getHasClassId == nil then
            pts[#pts + 1] = { localToLocal(n, ref, 0, 0, 0) } -- hors jeu (banc)
        end
        if depth < 8 then
            for i = 0, (getNumOfChildren(n) or 0) - 1 do
                add(getChildAt(n, i), depth + 1)
            end
        end
    end
    add(node, 0)
    return pts
end

GM.ARMS_EFFECT_WORDS = { "effect", "particle", "emitter", "fog", "mist", "smoke", "light", "marker", "trigger" } -- (pas « spray » ni « col » : sprayBoomLeft, ...Col)
function GM.armsEffectName(name)
    for _, w in ipairs(GM.ARMS_EFFECT_WORDS) do
        if string.find(name, w, 1, true) then
            return true
        end
    end
    return false
end

local function aabb(pts)
    local mn, mx = { math.huge, math.huge, math.huge }, { -math.huge, -math.huge, -math.huge }
    for _, p in ipairs(pts) do
        for k = 1, 3 do
            mn[k] = math.min(mn[k], p[k])
            mx[k] = math.max(mx[k], p[k])
        end
    end
    local m = GM.ARMS.MARGIN
    return { c = { (mn[1] + mx[1]) / 2, (mn[2] + mx[2]) / 2, (mn[3] + mx[3]) / 2 },
        e = { (mx[1] - mn[1]) / 2 + m, (mx[2] - mn[2]) / 2, (mx[3] - mn[3]) / 2 + m }, -- marge en largeur et en longueur, pas en hauteur
        size = math.max(mx[1] - mn[1], mx[2] - mn[2], mx[3] - mn[3]) }
end

-- bras de l'attelage (une fois) ; fantômes relevés la première fois que l'outil est vu déplié et immobile
-- [FP Bras-boites-repli-haut] (4/12 18h56, 1.6.1.7, REX + WinAir 1000 : aucune boîte, rien au journal) pas de bras
-- trouvé par les animations de repli : une boîte de chaque côté de la cuve, sur les pièces hautes de l'outil (plus de
-- HIGH m au-dessus du sol, à plus de la demi-cuve du centre), dans le repère de l'outil
GM.ARMS.HIGH = 1.5           -- m au-dessus du sol
GM.ARMS.BAR = 0.10           -- m : section de la barre de contact d'un bras (10 x 10 cm)
GM.ARMS.SIDE_REACH = 1.5     -- m au plus au-delà de la demi-cuve (bras au-dessus des rangs voisins)
local function sideBoxes(o, list)
    local root = rootOf(o)
    if root == nil then
        return
    end
    local half = (o.size ~= nil and tonumber(o.size.width) or 2.0) / 2
    local tank = FPPlanVines ~= nil and FPPlanVines.TANK_DEFAULT or 2.0
    half = math.min(half, tank / 2 + 0.2)
    local pts = { {}, {} }
    for _, p in ipairs(armPoints(root, root)) do
        local wx, wy, wz = localToWorld(root, p[1], p[2], p[3])
        local ground = wy
        if getTerrainHeightAtWorldPos ~= nil and g_currentMission ~= nil and g_currentMission.terrainRootNode ~= nil then
            ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, wx, 0, wz) or wy
        end
        if wy - ground > GM.ARMS.HIGH and math.abs(p[1]) > half and math.abs(p[1]) <= half + GM.ARMS.SIDE_REACH then
            table.insert(pts[p[1] > 0 and 1 or 2], p)
        end
    end
    for k = 1, 2 do
        if #pts[k] >= 2 then
            local b = aabb(pts[k])
            if b.size >= GM.ARMS.MIN_SIZE then
                list[#list + 1] = { node = root, tool = o, box = b, side = k == 1 and "gauche" or "droite" }
            end
        end
    end
end

function GM:armsSetUp()
    if self.arms ~= nil then
        return self.arms
    end
    -- une seule lecture par tâche, même si elle échoue (jamais relue à chaque image)
    local arms = { list = {}, tools = {} }
    self.arms = arms
    local diag = {}
    for _, o in ipairs(self.tools or {}) do
        local f = o.spec_foldable
        local nParts, nNodes = f ~= nil and f.foldingParts ~= nil and #f.foldingParts or 0, 0
        local before = #arms.list
        if armsTool(o) then
            arms.tools[#arms.tools + 1] = o
            local nodes = armNodes(o)
            nNodes = #nodes
            -- [FP Bras-repli-trace] animations de repli du jeu : nom, pièces et côté (pour un repli d'un seul côté)
            -- traces privées seulement (débogage des capteurs ou traces de test)
            local traceOn = GM.sensorDebug() or (ADTraces ~= nil and ADTraces.isOn ~= nil and safe(ADTraces.isOn) == true)
            safe(traceOn and function()
                local anims = o.spec_animatedVehicle.animations or {}
                local root = rootOf(o)
                for i, fp in ipairs(f.foldingParts) do
                    local anim = fp.animationName ~= nil and anims[fp.animationName] or nil
                    local names, g, d = {}, 0, 0
                    for _, part in ipairs(anim ~= nil and anim.parts or {}) do
                        local ns = { part.node }
                        for _, av in ipairs(type(part.animationValues) == "table" and part.animationValues or {}) do
                            ns[#ns + 1] = type(av) == "table" and av.node or nil
                        end
                        for _, n in ipairs(ns) do
                            if type(n) == "number" and n ~= 0 and #names < 12 then
                                local x = root ~= nil and localToLocal(n, root, 0, 0, 0) or 0
                                if x > 0.3 then g = g + 1 elseif x < -0.3 then d = d + 1 end
                                names[#names + 1] = string.format("%s%s", tostring(getName(n)), x > 0.3 and "(G)" or (x < -0.3 and "(D)" or "(M)"))
                            end
                        end
                    end
                    log("repli %s : animation %d/%d « %s », %d pièce(s) à gauche, %d à droite : %s", nameOf(o), i, #f.foldingParts,
                        tostring(fp.animationName), g, d, table.concat(names, ", "))
                end
            end)
            for _, n in ipairs(nodes) do
                local b = aabb(armPoints(n, n))
                if b.size >= GM.ARMS.MIN_SIZE then
                    arms.list[#arms.list + 1] = { node = n, tool = o, box = b }
                end
            end
        end
        -- [FP-DEBUT Bras-barre-10cm] (4/12 20h09 : un carré de 10 x 10 cm, un cadre par bras, sur la
        -- barre du haut, de la cuve au bout) par côté : la plus grande pièce animée = le bras ; boîte = barre de
        -- BAR x BAR m de section sur toute la longueur de la pièce (son axe le plus long), passant par son point
        -- d'attache ; elle suit le repli
        if #arms.list > before then
            local root = rootOf(o)
            local best = {}
            for k = before + 1, #arms.list do
                local a = arms.list[k]
                local cx = root ~= nil and localToLocal(a.node, root, a.box.c[1], a.box.c[2], a.box.c[3]) or a.box.c[1]
                local side = cx >= 0 and 1 or 2
                if best[side] == nil or a.box.size > best[side].box.size then
                    best[side] = a
                end
            end
            for k = #arms.list, before + 1, -1 do
                table.remove(arms.list, k)
            end
            for side = 1, 2 do
                local a = best[side]
                if a ~= nil then
                    local e, ax = a.box.e, 1
                    for k = 2, 3 do
                        if e[k] > e[ax] then
                            ax = k
                        end
                    end
                    local h = GM.ARMS.BAR / 2
                    local c, ee = { 0, 0, 0 }, { h, h, h }
                    c[ax], ee[ax] = a.box.c[ax], e[ax] - (ax == 2 and 0 or GM.ARMS.MARGIN) + h
                    -- [FP Bras-barre-haut] (4/12 20h40, 1.6.3.0 : barres au sol, passées par le point d'attache de la
                    -- pièce) barre en HAUT de la pièce (barre horizontale du bras) : axe de la pièce le plus vertical
                    -- (repère de l'outil), barre collée au point le plus haut ; troisième axe : milieu de la pièce
                    local pts = armPoints(a.node, a.node)
                    local up, upY = nil, 0
                    for k = 1, 3 do
                        if k ~= ax then
                            local d = { 0, 0, 0 }
                            d[k] = 1
                            local _, wy = localDirectionToWorld(a.node, d[1], d[2], d[3])
                            if up == nil or math.abs(wy) > math.abs(upY) then
                                up, upY = k, wy
                            end
                        end
                    end
                    local other = 6 - ax - up
                    if #pts > 0 then
                        local mn, mx = { math.huge, math.huge, math.huge }, { -math.huge, -math.huge, -math.huge }
                        for _, p in ipairs(pts) do
                            for k = 1, 3 do
                                mn[k], mx[k] = math.min(mn[k], p[k]), math.max(mx[k], p[k])
                            end
                        end
                        c[up] = upY >= 0 and (mx[up] - h) or (mn[up] + h)
                        c[other] = (mn[other] + mx[other]) / 2
                    end
                    arms.list[#arms.list + 1] = { node = a.node, tool = o, box = { c = c, e = ee, size = 2 * ee[ax] }, axis = ax,
                        side = side == 1 and "gauche" or "droite", part = tostring(getName(a.node)) }
                end
            end
        end
        -- [FP-FIN Bras-barre-10cm]
        if #arms.list == before and o.spec_sprayer ~= nil then
            sideBoxes(o, arms.list)
            if #arms.list > before and not armsTool(o) then
                arms.tools[#arms.tools + 1] = o
            end
        end
        diag[#diag + 1] = string.format("%s : pulvé %s, repli %d partie(s), %d pièce(s) animée(s), %d boîte(s)%s", nameOf(o),
            o.spec_sprayer ~= nil and "oui" or "non", nParts, nNodes, #arms.list - before,
            (#arms.list > before and arms.list[#arms.list].part == nil) and " (pièces hautes)" or "")
    end
    log("%s : capteurs de contact des bras : %s", nameOf(self.vehicle), table.concat(diag, " ; "))
    if #arms.list > 0 then
        local t = {}
        for _, a in ipairs(arms.list) do
            local hy = ""
            if a.part ~= nil and getTerrainHeightAtWorldPos ~= nil and g_currentMission ~= nil and g_currentMission.terrainRootNode ~= nil then
                local wx, wy, wz = localToWorld(a.node, a.box.c[1], a.box.c[2], a.box.c[3])
                hy = string.format(", à %.2f m du sol", wy - (getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, wx, 0, wz) or wy))
            end
            t[#t + 1] = string.format("%s%s %.2fx%.2fx%.2f m%s", a.side or "", a.part ~= nil and (" " .. a.part) or "", 2 * a.box.e[1], 2 * a.box.e[2], 2 * a.box.e[3], hy)
        end
        log("%s : capteurs de contact des bras : %d boîte(s) (%s)", nameOf(self.vehicle), #arms.list, table.concat(t, ", "))
    end
    self.arms = arms
    return arms
end

local function unfolded(o)
    return safe(o.getIsUnfolded, o) ~= false -- outil sans repli : toujours ouvert
end

local function canFold(o)
    local f = o.spec_foldable
    return f ~= nil and f.foldingParts ~= nil and #f.foldingParts > 0 and o.setFoldState ~= nil
end

local function folding(o)
    local f = o.spec_foldable
    return f ~= nil and (f.foldMoveDirection or 0) ~= 0 and f.foldAnimTime ~= nil and f.foldAnimTime > 0.001 and f.foldAnimTime < 0.999
end

-- un objet touché compte-t-il ?
function GM:armsCb(id)
    if id == nil or id == 0 or (g_currentMission ~= nil and id == g_currentMission.terrainRootNode) then
        return true
    end
    local mission = g_currentMission
    local o = mission ~= nil and mission.getNodeObject ~= nil and mission:getNodeObject(id) or nil
    if o == nil then
        local p = getParent(id)
        if p ~= nil and p ~= 0 and mission ~= nil and mission.getNodeObject ~= nil then
            o = mission:getNodeObject(p)
        end
    end
    if o ~= nil and o.getRootVehicle ~= nil then
        local v = self.vehicle
        local myRoot = v.getRootVehicle ~= nil and safe(v.getRootVehicle, v) or v
        if o == v or safe(o.getRootVehicle, o) == myRoot then
            return true -- son propre attelage
        end
    end
    -- [FP Bras-vigne-jamais] (4/12 20h08, 1.6.2.9 : « contact du bras armRightTrans avec grape singleton » à chaque rang,
    -- bras repliés sans fin) la vigne (objet posé « grape singleton », spec_vine) ne compte jamais : les bras passent
    -- au-dessus et le long des rangs
    if FPPlanBorder ~= nil and FPPlanBorder.isPlant ~= nil and FPPlanBorder.isPlant(id, o) then
        return true
    end
    if o == nil then
        if ADSensor ~= nil and ADSensor.isElementBlockingVehicle ~= nil and not ADSensor:isElementBlockingVehicle(id) then
            return true -- panneau, déclencheur
        end
    end
    self.armsHitName = o ~= nil and nameOf(o) or tostring(getName(id))
    return false
end

local function mask()
    if CollisionFlag == nil then
        return nil
    end
    return CollisionFlag.STATIC_OBJECT + CollisionFlag.DYNAMIC_OBJECT + CollisionFlag.VEHICLE + CollisionFlag.TREE + CollisionFlag.BUILDING
        + (CollisionFlag.TRAFFIC_VEHICLE or 0)
end

-- une boîte : contact ?
function GM:armsBox(x, y, z, rx, ry, rz, e, color)
    self.armsHitName = nil
    overlapBox(x, y, z, rx, ry, rz, e[1], e[2], e[3], "armsCb", self, mask(), true, true, true, true)
    if GM.sensorDebug() and DebugUtil ~= nil and DebugUtil.drawOverlapBox ~= nil then
        local hit = self.armsHitName ~= nil
        DebugUtil.drawOverlapBox(x, y, z, rx, ry, rz, e[1], e[2], e[3], hit and 1 or color[1], hit and 0 or color[2], hit and 0 or color[3])
    end
    return self.armsHitName
end

-- bras réels : nom de l'objet touché ou nil
function GM:armsContact()
    for _, a in ipairs(self.arms.list) do
        local b = a.box
        local x, y, z = localToWorld(a.node, b.c[1], b.c[2], b.c[3])
        local rx, ry, rz = getWorldRotation(a.node)
        local hit = self:armsBox(x, y, z, rx, ry, rz, b.e, GM.SENSOR_COLORS.machine)
        if hit ~= nil then
            return hit, getName(a.node), a.side
        end
    end
    return nil
end

-- bras ouverts (fantômes, repère de l'outil) : nom de l'objet touché ou nil
function GM:armsGhostContact(side)
    for _, a in ipairs(self.arms.list) do
        local gb = a.ghost
        if gb ~= nil and (side == nil or a.side == side) then
            local root = rootOf(a.tool)
            local x, y, z = localToWorld(root, gb.c[1], gb.c[2], gb.c[3])
            local rx, ry, rz = getWorldRotation(root)
            local hit = self:armsBox(x, y, z, rx, ry, rz, gb.e, { 0, 0.6, 1 })
            if hit ~= nil then
                return hit
            end
        end
    end
    return nil
end

local function setFold(o, open)
    if not canFold(o) then
        return
    end
    local f = o.spec_foldable
    local dir = f.turnOnFoldDirection or 1
    if not open then
        dir = -dir
        if safe(o.getIsTurnedOn, o) == true and o.setIsTurnedOn ~= nil then
            safe(o.setIsTurnedOn, o, false) -- le jeu refuse de replier un outil en marche
        end
    end
    safe(o.setFoldState, o, dir, false)
end

-- à chaque image de conduite : true = arrêt (repli ou ouverture en cours)
function GM:armsUpdate()
    if not GM.ARMS.ON or self.opts == nil or self.opts.vineRows == nil or overlapBox == nil then
        return false
    end
    -- [FP Bras-releve-deplie] boîtes relevées seulement outil déplié et immobile (sinon fausses pour toute la tâche)
    if self.arms == nil then
        for _, o in ipairs(self.tools or {}) do
            if o.spec_sprayer ~= nil and (not unfolded(o) or folding(o)) then
                return false
            end
        end
    end
    local arms = self:armsSetUp()
    if #arms.list == 0 then
        return false
    end
    local now = g_time or 0
    local st = arms.state or "ouverts"
    -- fantômes des bras ouverts : relevés une fois, outil déplié et immobile
    if arms.ghosts == nil then
        local ready = true
        for _, o in ipairs(arms.tools) do
            if not unfolded(o) or folding(o) then
                ready = false
            end
        end
        if ready then
            arms.ghosts = true -- une seule fois, même en cas d'échec
            for _, a in ipairs(arms.list) do
                local ok, gb = pcall(function()
                    if a.part == nil then
                        return a.box -- pièces hautes : déjà dans le repère de l'outil
                    end
                    -- barre ouverte dans le repère de l'outil : ses deux bouts
                    local root, b = rootOf(a.tool), a.box
                    local p1, p2 = { b.c[1], b.c[2], b.c[3] }, { b.c[1], b.c[2], b.c[3] }
                    p1[a.axis], p2[a.axis] = b.c[a.axis] - b.e[a.axis], b.c[a.axis] + b.e[a.axis]
                    local q1 = { localToLocal(a.node, root, p1[1], p1[2], p1[3]) }
                    local q2 = { localToLocal(a.node, root, p2[1], p2[2], p2[3]) }
                    local h = GM.ARMS.BAR / 2
                    return { c = { (q1[1] + q2[1]) / 2, (q1[2] + q2[2]) / 2, (q1[3] + q2[3]) / 2 },
                        e = { math.abs(q2[1] - q1[1]) / 2 + h, math.abs(q2[2] - q1[2]) / 2 + h, math.abs(q2[3] - q1[3]) / 2 + h },
                        size = 2 * b.e[a.axis] }
                end)
                a.ghost = ok and gb ~= nil and gb.size >= GM.ARMS.MIN_SIZE and gb or nil
            end
            -- [FP Bras-repli-cote] pièces de chaque côté (animation de repli du jeu), relevées une fois, outil ouvert
            if GM.ARMS.SIDE then
                local okS, sides = pcall(GM.armsSides, arms.tools[1])
                arms.sides = okS and sides or nil
                log("%s : repli d'un seul côté : %s", nameOf(self.vehicle), arms.sides ~= nil
                    and string.format("oui (%d valeur(s) à gauche, %d à droite)", #arms.sides.gauche.vals, #arms.sides.droite.vals)
                    or ("non, les deux bras ensemble (" .. tostring(okS and "pièces non lues" or sides) .. ")"))
            end
        end
    end
    if arms.at ~= nil and now - arms.at < GM.ARMS.CHECK_MS then
        if arms.sides ~= nil and arms.hold then
            return self:armsSideUpdate(now, nil) -- côté qui bouge : pose à chaque image
        end
        return arms.hold == true
    end
    arms.at = now
    -- couloir de vigne : les pieds de vigne ne comptent pas
    local tx, tz, thx, thz = self:tractorPose()
    local okL, inside = pcall(FPPlanVines.inLane, self.opts.vineRows, tx, tz, thx, thz)
    self.armsInLane = okL and inside == true
    local hit, armName, hitSide = self:armsContact()
    if GM.sensorDebug() and (arms.logAt == nil or now - arms.logAt >= 1000) then
        arms.logAt = now
        print(string.format("[FP-Capteur] %s : bras %s : %s", nameOf(self.vehicle), st, hit ~= nil and ("contact " .. tostring(hit)) or "pas de contact"))
    end
    local function anyMoving()
        for _, o in ipairs(arms.tools) do
            if folding(o) then
                return true
            end
        end
        return false
    end
    -- outil sans repli : arrêt tant que le contact dure
    local foldable = false
    for _, o in ipairs(arms.tools) do
        if canFold(o) then
            foldable = true
        end
    end
    if not foldable then
        -- jamais d'arrêt et attente : au-delà de NOFOLD_HOLD_MS, la main au traitement d'obstacle habituel
        if hit == nil then
            arms.holdSince, arms.hold, arms.holdGiven = nil, false, nil
            return false
        end
        if arms.holdSince == nil then
            arms.holdSince = now
            log("%s : contact des bras avec %s : arrêt (outil sans repli)", nameOf(self.vehicle), tostring(hit))
        end
        arms.hold = now - arms.holdSince < GM.ARMS.NOFOLD_HOLD_MS
        if not arms.hold and not arms.holdGiven then
            arms.holdGiven = true
            log("%s : contact des bras depuis %.0f s : la main aux capteurs d'obstacle", nameOf(self.vehicle), GM.ARMS.NOFOLD_HOLD_MS / 1000)
        end
        return arms.hold
    end
    if arms.sides ~= nil then
        return self:armsSideUpdate(now, hit, armName, hitSide)
    end
    if (st == "ouverts" or st == "ouverture") and hit ~= nil then
        arms.folds = arms.folds or {}
        while #arms.folds > 0 and now - arms.folds[1] > GM.ARMS.FOLDS_WINDOW do
            table.remove(arms.folds, 1)
        end
        arms.folds[#arms.folds + 1] = now
        log("%s : contact du bras %s avec %s : arrêt, bras repliés", nameOf(self.vehicle), tostring(armName), tostring(hit))
        for _, o in ipairs(arms.tools) do
            setFold(o, false)
        end
        arms.state, arms.since = "repli", now
        arms.stay = #arms.folds > GM.ARMS.MAX_FOLDS or nil
        if arms.stay then
            log("%s : %d replis des bras en %.0f s : bras laissés repliés jusqu'au rang suivant", nameOf(self.vehicle), #arms.folds,
                GM.ARMS.FOLDS_WINDOW / 1000)
        end
        arms.hold = true
        return true
    end
    if st == "repli" or st == "ouverture" then
        if not anyMoving() and now - arms.since > 500 or now - arms.since > GM.ARMS.FOLD_TIMEOUT then
            if st == "repli" then
                log("%s : bras repliés, il repart", nameOf(self.vehicle))
                arms.state, arms.freeSince = "replies", nil
            else
                log("%s : bras rouverts", nameOf(self.vehicle))
                arms.state = "ouverts"
            end
            arms.hold = false
            return false
        end
        arms.hold = true
        return true
    end
    if st == "replies" then
        if arms.stay or arms.ghosts == nil then
            arms.hold = false
            return false
        end
        if self:armsGhostContact() ~= nil then
            arms.freeSince = nil
        else
            arms.freeSince = arms.freeSince or now
            if now - arms.freeSince >= GM.ARMS.FREE_MS then
                log("%s : plus de contact pour les bras ouverts : arrêt, bras rouverts", nameOf(self.vehicle))
                for _, o in ipairs(arms.tools) do
                    setFold(o, true)
                end
                arms.state, arms.since = "ouverture", now
                arms.hold = true
                return true
            end
        end
    end
    arms.hold = false
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT Bras-repli-cote] (4/12, WinAir 1000 : une seule animation de repli pour les deux bras) repli du seul côté
-- qui touche : FarmPilot bouge lui-même les pièces de ce côté (mêmes valeurs que l'animation du jeu, de la pose
-- ouverte à la pose repliée), l'autre côté reste ouvert. Pulvé coupé tant qu'un côté est replié (pas de sections),
-- remis en route à la réouverture. Côté rouvert quand son bras ouvert (fantôme) est libre FREE_MS.
-- ------------------------------------------------------------------------------------------------------------
local function vec3(v)
    if type(v) == "table" and type(v[1]) == "number" and type(v[2]) == "number" and type(v[3]) == "number" then
        return { v[1], v[2], v[3] }
    end
    return nil
end

local function near(a, b)
    return a ~= nil and b ~= nil and math.abs(a[1] - b[1]) + math.abs(a[2] - b[2]) + math.abs(a[3] - b[3]) < 0.002
end

-- valeurs animées de chaque côté : { gauche = { vals = { { node, kind, open, fold } } }, droite = ... } ou nil
function GM.armsSides(o)
    if o == nil or o.spec_foldable == nil or o.spec_animatedVehicle == nil then
        return nil
    end
    local anims = o.spec_animatedVehicle.animations or {}
    local root = rootOf(o)
    -- toutes les valeurs animées (noeud, début, fin, instants)
    local raw = {}
    for _, fp in ipairs(o.spec_foldable.foldingParts) do
        local anim = fp.animationName ~= nil and anims[fp.animationName] or nil
        for _, part in ipairs(anim ~= nil and anim.parts or {}) do
            local t0 = tonumber(part.startTime) or 0
            local t1 = tonumber(part.endTime) or (t0 + (tonumber(part.duration) or 0))
            local function add(n, sv, ev, kind)
                sv, ev = vec3(sv), vec3(ev)
                if type(n) == "number" and n ~= 0 and sv ~= nil and ev ~= nil then
                    raw[#raw + 1] = { node = n, s = sv, e = ev, t0 = t0, t1 = t1, kind = kind,
                        tr = { getTranslation(n) }, rt = { getRotation(n) } }
                end
            end
            for _, av in ipairs(type(part.animationValues) == "table" and part.animationValues or {}) do
                if type(av) == "table" then
                    add(av.node or part.node, av.startValue, av.endValue, nil)
                end
            end
            add(part.node, part.startTrans, part.endTrans, "t")
            add(part.node, part.startRot, part.endRot, "r")
        end
    end
    -- outil ouvert au début ou à la fin de l'animation ? (valeurs qui ne collent qu'à un seul bout, d'une seule sorte)
    local votesStart, votesEnd = 0, 0
    for _, v in ipairs(raw) do
        local ts, te = (v.kind ~= "r" and near(v.tr, v.s)), (v.kind ~= "r" and near(v.tr, v.e))
        local rs, re = (v.kind ~= "t" and near(v.rt, v.s)), (v.kind ~= "t" and near(v.rt, v.e))
        local n = (ts and 1 or 0) + (te and 1 or 0) + (rs and 1 or 0) + (re and 1 or 0)
        if n == 1 then
            if ts or rs then
                votesStart = votesStart + 1
            else
                votesEnd = votesEnd + 1
            end
        end
    end
    if #raw == 0 or votesStart == votesEnd then
        return nil
    end
    local openAtStart = votesStart > votesEnd
    -- sorte de chaque valeur : celle dont la pose actuelle (ouverte) colle au bout « ouvert »
    local items, order = {}, {}
    for _, v in ipairs(raw) do
        local ov = openAtStart and v.s or v.e
        local kind = v.kind
        if kind == nil then
            local isT, isR = near(v.tr, ov), near(v.rt, ov)
            if isT and isR then
                return nil -- pas sûr : les deux bras ensemble
            end
            kind = isT and "t" or (isR and "r" or nil)
        end
        if kind ~= nil then
            local key = v.node .. "|" .. kind
            local it = items[key]
            if it == nil then
                it = { node = v.node, kind = kind, open = kind == "t" and v.tr or v.rt }
                items[key] = it
                order[#order + 1] = it
            end
            if it.first == nil or v.t0 < it.first.t then
                it.first = { t = v.t0, v = v.s }
            end
            if it.last == nil or v.t1 > it.last.t then
                it.last = { t = v.t1, v = v.e }
            end
        end
    end
    if #order == 0 then
        return nil
    end
    -- replié = valeur au bout opposé de l'animation
    local sides = { gauche = { vals = {}, t = 0 }, droite = { vals = {}, t = 0 } }
    for _, it in ipairs(order) do
        it.fold = openAtStart and it.last.v or it.first.v
        local x = root ~= nil and localToLocal(it.node, root, 0, 0, 0) or 0
        local sd = x > 0.3 and sides.gauche or (x < -0.3 and sides.droite or nil)
        if sd ~= nil and not near(it.open, it.fold) then
            sd.vals[#sd.vals + 1] = it
        end
    end
    if #sides.gauche.vals == 0 or #sides.droite.vals == 0 then
        return nil
    end
    return sides
end

-- pose du côté : t = 0 ouvert, 1 replié
local function sidePose(sd, t)
    for _, it in ipairs(sd.vals) do
        local a, b = it.open, it.fold
        local x, y, z = a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t
        if it.kind == "t" then
            setTranslation(it.node, x, y, z)
        else
            setRotation(it.node, x, y, z)
        end
    end
    sd.t = t
end

local function sprayOn(arms, on)
    for _, o in ipairs(arms.tools) do
        if o.setIsTurnedOn ~= nil then
            if not on then
                if safe(o.getIsTurnedOn, o) == true then
                    arms.sprayWasOn = true
                    safe(o.setIsTurnedOn, o, false)
                end
            elseif arms.sprayWasOn and safe(o.getIsTurnedOn, o) ~= true then
                safe(o.setIsTurnedOn, o, true)
            end
        end
    end
    if on then
        arms.sprayWasOn = nil
    end
end

-- à chaque contrôle : true = arrêt (un côté bouge)
function GM:armsSideUpdate(now, hit, armName, hitSide)
    local arms = self.arms
    local dtS = arms.sideAt ~= nil and (now - arms.sideAt) or 0
    arms.sideAt = now
    local moving = false
    -- contact d'un côté ouvert (ou qui s'ouvre) : ce côté se replie
    local sd = hitSide ~= nil and arms.sides[hitSide] or nil
    if sd ~= nil and (sd.state == nil or sd.state == "ouverture") then
        arms.folds = arms.folds or {}
        while #arms.folds > 0 and now - arms.folds[1] > GM.ARMS.FOLDS_WINDOW do
            table.remove(arms.folds, 1)
        end
        arms.folds[#arms.folds + 1] = now
        log("%s : contact du bras %s (%s) avec %s : arrêt, bras %s replié seul", nameOf(self.vehicle), tostring(armName), hitSide, tostring(hit), hitSide)
        sd.state = "repli"
        sprayOn(arms, false)
        arms.stay = #arms.folds > GM.ARMS.MAX_FOLDS or nil
        if arms.stay then
            log("%s : %d replis des bras en %.0f s : bras laissé replié jusqu'au rang suivant", nameOf(self.vehicle), #arms.folds, GM.ARMS.FOLDS_WINDOW / 1000)
        end
    end
    local anyFolded = false
    for name, s in pairs(arms.sides) do
        if s.state == "repli" or s.state == "ouverture" then
            local step = math.min(1, dtS / GM.ARMS.SIDE_MS)
            local t = s.state == "repli" and math.min(1, s.t + step) or math.max(0, s.t - step)
            local okP = pcall(sidePose, s, t)
            if not okP or (s.state == "repli" and t >= 1) then
                s.state = "replie"
                s.freeSince = nil
                log("%s : bras %s replié, il repart", nameOf(self.vehicle), name)
            elseif s.state == "ouverture" and t <= 0 then
                s.state = nil
                log("%s : bras %s rouvert", nameOf(self.vehicle), name)
            else
                moving = true
            end
        end
        if s.state == "replie" and not arms.stay and arms.ghosts ~= nil then
            if self:armsGhostContact(name) ~= nil then
                s.freeSince = nil
            else
                s.freeSince = s.freeSince or now
                if now - s.freeSince >= GM.ARMS.FREE_MS then
                    log("%s : plus de contact pour le bras %s ouvert : arrêt, bras %s rouvert", nameOf(self.vehicle), name, name)
                    s.state = "ouverture"
                    moving = true
                end
            end
        end
        if s.state ~= nil and s.state ~= "ouverture" then
            anyFolded = true
        end
    end
    if not anyFolded and arms.sprayWasOn then
        sprayOn(arms, true)
    end
    arms.state = anyFolded and "replies" or "ouverts"
    arms.hold = moving
    return moving
end
-- [FP-FIN Bras-repli-cote]

-- nouveau rang : bras laissés repliés -> nouvel essai d'ouverture permis
function GM:armsNewRow()
    if self.arms ~= nil then
        self.arms.stay = nil
        self.arms.folds = nil
    end
end

local baseDrive = GM.drive
function GM:drive(dt, ...)
    local ok, hold = pcall(self.armsUpdate, self)
    if ok and hold then
        self:hold(dt)
        return
    end
    return baseDrive(self, dt, ...)
end

if FieldWorkTask ~= nil and FieldWorkTask.toolDown ~= nil then
    local baseToolDown = FieldWorkTask.toolDown
    function FieldWorkTask:toolDown(why, i)
        if self.toolCmd ~= "down" and self.io ~= nil and self.io.armsNewRow ~= nil then
            self.io:armsNewRow()
        end
        return baseToolDown(self, why, i)
    end
end
