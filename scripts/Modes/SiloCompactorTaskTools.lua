-- [morceau] Tools : outils de tassage, lame et repliage. Suite de SiloCompactorTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.SiloCompactorTask -- [morceau]
local log, nameOf = fpp.log, fpp.nameOf -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Lame et rouleau
-- ------------------------------------------------------------------------------------------------------------
ADSiloTools = {}
ADSiloTools.BLADE_BAND = 0.05           -- m, la lame ne bouge pas à moins de 5 cm de sa hauteur
ADSiloTools.BLADE_STEP = 0.03           -- pas de réglage des vérins par contrôle

function ADSiloTools.list(vehicle)
    local tools = {}
    for _, imp in pairs(AutoDrive.getAllImplements(vehicle, false) or {}) do
        if imp ~= vehicle and (imp.spec_leveler ~= nil or imp.spec_bunkerSiloCompacter ~= nil) then
            table.insert(tools, imp)
        end
    end
    return tools
end

function ADSiloTools.hasBlade(vehicle)
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        if t.spec_leveler ~= nil then
            return true
        end
    end
    return false
end

-- longueur de l'attelage devant (front) ou derrière la racine du tracteur
function ADSiloTools.overhang(vehicle, front)
    local half = (vehicle.size ~= nil and vehicle.size.length or 6) / 2
    local extra = 0
    for _, imp in pairs(AutoDrive.getAllImplements(vehicle, false) or {}) do
        if imp ~= vehicle and imp.components ~= nil and imp.size ~= nil then
            local ix, iy, iz = getWorldTranslation(imp.components[1].node)
            local _, _, lz = AutoDrive.worldToLocal(vehicle, ix, iy, iz)
            if (front and lz > 0) or (not front and lz < 0) then
                extra = math.max(extra, math.abs(lz) - half + (imp.size.length or 0) / 2)
            end
        end
    end
    return half + math.max(0, extra)
end

-- largeur de travail : réglage, sinon (21/11) la plus large des largeurs de travail des outils (zones de travail,
-- ADAutonomousManager.toolWorkWidth) ; largeurs de transport (size.width) seulement en dernier recours
-- largeur couverte par les zones de travail de l'outil (déplié), mesurée dans le repère de l'outil ; nil si aucune
function ADSiloTools.areaWidth(tool)
    local spec = tool ~= nil and tool.spec_workArea or nil
    local root = tool ~= nil and tool.rootNode or nil
    if spec == nil or root == nil or type(spec.workAreas) ~= "table" or localToLocal == nil then
        return nil
    end
    local minX, maxX = math.huge, -math.huge
    for _, wa in ipairs(spec.workAreas) do
        for _, node in ipairs({ wa.start, wa.width, wa.height }) do
            if node ~= nil and node ~= 0 then
                local ok, x = pcall(localToLocal, node, root, 0, 0, 0)
                if ok and type(x) == "number" then
                    minX, maxX = math.min(minX, x), math.max(maxX, x)
                end
            end
        end
    end
    local areaW = maxX - minX > 0.5 and maxX - minX or nil
    -- répartiteur d'ensilage (Holaras Stego...) : largeur donnée par ses nœuds de nivellement
    -- (22/11) mesurée aussi quand les zones de travail donnent une largeur : la plus grande des deux gagne
    local lev = tool.spec_leveler
    if lev ~= nil then
        local w = 0
        for _, list in ipairs({ lev.nodes, lev.levelerNodes }) do
            if type(list) == "table" then
                for _, n in ipairs(list) do
                    if type(n.width) == "number" then
                        w = math.max(w, n.width)
                    elseif type(n.halfWidth) == "number" then
                        w = math.max(w, 2 * n.halfWidth)
                    end
                end
            end
        end
        if w > 0.5 and (areaW == nil or w > areaW) then
            areaW = w
        end
    end
    if areaW ~= nil then
        return areaW
    end
    if not tool.fpSiloWidthLogged then
        tool.fpSiloWidthLogged = true
        local keys = {}
        for k, _ in pairs(tool) do
            if type(k) == "string" and k:sub(1, 5) == "spec_" then
                table.insert(keys, k:sub(6))
            end
        end
        table.sort(keys)
        local levKeys = {}
        if lev ~= nil then
            for k, v in pairs(lev) do
                table.insert(levKeys, tostring(k) .. "=" .. type(v))
            end
        end
        log("largeur Auto introuvable pour %s : specs %s ; leveler %s", nameOf(tool), table.concat(keys, ","), table.concat(levKeys, ","))
    end
    return nil
end

-- largeur de travail annoncée par le magasin pour cet outil ; nil si absente
function ADSiloTools.storeWidth(tool)
    if tool == nil or tool.configFileName == nil or g_storeManager == nil or g_storeManager.getItemByXMLFilename == nil then
        return nil
    end
    local ok, item = FarmPilotCall(g_storeManager.getItemByXMLFilename, g_storeManager, tool.configFileName)
    local w = ok and item ~= nil and item.specs ~= nil and item.specs.workingWidth or nil
    if type(w) == "number" and w > 0.5 then
        return w
    end
    return nil
end

-- (21/11 soir, 1.1.9.4) outil replié ou pas dépliable
local function isFolded(t)
    if t == nil or t.spec_foldable == nil or t.getIsUnfolded == nil then
        return false
    end
    local ok, unfolded = pcall(t.getIsUnfolded, t)
    return ok and unfolded == false
end

-- (1.1.9.4) largeur lue dans le nom de l'outil : « Stego 650WR » -> 6,5 m (3 chiffres = cm), « MSS 3700 » -> 3,7 m
-- (4 chiffres = mm) ; nil sinon. Dernier recours avant la largeur de transport.
function ADSiloTools.nameWidth(tool)
    local name = nameOf(tool)
    for digits in string.gmatch(name, "%d+") do
        local n = tonumber(digits)
        if #digits == 3 and n >= 200 and n <= 999 then
            return n / 100
        elseif #digits == 4 and n >= 2000 and n <= 9999 then
            return n / 1000
        end
    end
    return nil
end

-- (1.1.9.4) largeurs dépliées déjà mesurées, par fichier d'outil : l'outil replié garde sa vraie largeur
ADSiloTools.measured = {}

-- (1.1.9.4) largeur de travail d'un outil et son origine : « mesuree » (déplié : zones de travail, nœuds du
-- répartiteur, ADAutonomousManager.toolWorkWidth), « magasin », « nom », « outil » (largeur de transport) ;
-- replié : la mesure dépliée gardée, sinon magasin, sinon nom, sinon la mesure repliée, sinon transport
function ADSiloTools.toolWidth(tool)
    local key = tool.configFileName or nameOf(tool)
    local measured = nil
    if ADAutonomousManager ~= nil and ADAutonomousManager.toolWorkWidth ~= nil then
        local ok, tw = FarmPilotCall(ADAutonomousManager.toolWorkWidth, tool)
        if ok and type(tw) == "number" and tw > 0.1 then
            measured = tw
        end
    end
    local aw = ADSiloTools.areaWidth(tool)
    if aw ~= nil and (measured == nil or aw > measured) then
        measured = aw
    end
    local store = ADSiloTools.storeWidth(tool)
    if not isFolded(tool) then
        if measured ~= nil then
            ADSiloTools.measured[key] = measured
        end
        local w, src = measured, "mesuree"
        if store ~= nil and (w == nil or store > w) then
            w, src = store, "magasin"
        end
        if w ~= nil then
            return w, src
        end
    else
        local kept = ADSiloTools.measured[key]
        if kept ~= nil and (store == nil or kept >= store) then
            return kept, "mesuree"
        elseif store ~= nil then
            return store, "magasin"
        end
    end
    local byName = ADSiloTools.nameWidth(tool)
    if byName ~= nil and (measured == nil or byName > measured) then
        return byName, "nom"
    end
    if measured ~= nil then
        return measured, "mesuree"
    end
    if tool.size ~= nil and tool.size.width ~= nil then
        return tool.size.width, "outil"
    end
    return nil, nil
end

-- (1.1.9.4) outils de silo attelés pour le menu : { { tool, kind = "blade" | "roller", name, width, source }, ... }
function ADSiloTools.describe(vehicle)
    local out = {}
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        local w, src = ADSiloTools.toolWidth(t)
        table.insert(out, { tool = t, kind = t.spec_leveler ~= nil and "blade" or "roller", name = nameOf(t), width = w, source = src })
    end
    return out
end

-- largeur de travail : réglage, sinon la plus large des outils (ADSiloTools.toolWidth) ; sans outil, largeur du
-- tracteur. (1.1.9.4) Avant : un outil sans mesure prenait max(tracteur, outil), et un outil replié (Stego) était
-- mesuré replié : seule la lame comptait. Retour : largeur, nom de l'outil retenu (nil : réglage ou tracteur), origine
function ADSiloTools.workWidth(vehicle, cfg)
    if cfg ~= nil and cfg.width ~= nil and cfg.width > 0 then
        return cfg.width, nil, "reglage"
    end
    local best, bestName, bestSrc = nil, nil, nil
    for _, d in ipairs(ADSiloTools.describe(vehicle)) do
        if d.width ~= nil and (best == nil or d.width > best) then
            best, bestName, bestSrc = d.width, d.name, d.source
        end
    end
    if best ~= nil then
        return best, bestName, bestSrc
    end
    return vehicle.size ~= nil and vehicle.size.width or 3, nil, "tracteur"
end

-- (21/11) régime moteur au plus haut pendant le tassage : la plage de régime demandée au moteur (celle d'une prise de
-- force) commence à FULL_RPM du régime maxi ; remise comme avant à la fin
ADSiloTools.FULL_RPM = 0.95

function ADSiloTools.setFullPower(vehicle, on)
    local motor = vehicle.getMotor ~= nil and vehicle:getMotor() or nil
    if motor == nil or motor.getRequiredMotorRpmRange == nil then
        return
    end
    if on and motor.fpSiloRpm == nil then
        local own = rawget(motor, "getRequiredMotorRpmRange")
        local base = motor.getRequiredMotorRpmRange
        motor.fpSiloRpm = { own = own }
        motor.getRequiredMotorRpmRange = function(m, ...)
            local lo, hi = base(m, ...)
            local top = m.maxRpm or hi
            if top ~= nil and hi ~= nil then
                return math.max(lo or 0, math.min(hi, top * ADSiloTools.FULL_RPM)), hi
            end
            return lo, hi
        end
        log("%s : regime moteur au plus haut pour le tassage (%.0f tr/min et plus)", nameOf(vehicle), (motor.maxRpm or 0) * ADSiloTools.FULL_RPM)
    elseif not on and motor.fpSiloRpm ~= nil then
        motor.getRequiredMotorRpmRange = motor.fpSiloRpm.own -- nil : fonction du jeu
        motor.fpSiloRpm = nil
        log("%s : regime moteur normal", nameOf(vehicle))
    end
end

local function setDown(tool, down)
    local done = false
    if down and tool.aiImplementStartLine ~= nil then
        done = FarmPilotCall(tool.aiImplementStartLine, tool) -- baissé (et en route) comme par l'ouvrier du jeu
    elseif not down and tool.aiImplementEndLine ~= nil then
        done = FarmPilotCall(tool.aiImplementEndLine, tool)
    end
    local attacher = tool.getAttacherVehicle ~= nil and tool:getAttacherVehicle() or nil
    if attacher ~= nil and attacher.getAttacherJointIndexFromObject ~= nil and attacher.setJointMoveDown ~= nil then
        local okI, index = FarmPilotCall(attacher.getAttacherJointIndexFromObject, attacher, tool)
        if okI and index ~= nil then
            FarmPilotCall(attacher.setJointMoveDown, attacher, index, down)
            done = true
        end
    end
    return done
end

-- bladeUp : la lame reste levée (tasser sans pousser), seul le rouleau descend
function ADSiloTools.lower(vehicle, down, bladeUp)
    local tools = {}
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        if not (down and bladeUp and t.spec_leveler ~= nil) then
            table.insert(tools, t)
        end
    end
    for _, t in ipairs(tools) do
        setDown(t, down)
        t.fpSiloDown = down
        local spec = t.spec_attacherJointControl
        if not down and spec ~= nil then
            spec.heightTargetAlpha = -1 -- plus de réglage de hauteur : le relevage reprend la main
        end
    end
    if #tools > 0 then
        log("%s : %s %s", nameOf(vehicle), down and "baisse" or "leve", #tools == 1 and nameOf(tools[1]) or (#tools .. " outils"))
    end
end

-- (16/11) une sorte d'outil seulement : « blade » (lame) ou « roller » (rouleau de silo) ; journal au changement
function ADSiloTools.setKind(vehicle, kind, down)
    local changed = {}
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        local isBlade = t.spec_leveler ~= nil
        if (kind == "blade") == isBlade then
            if t.fpSiloDown ~= down then
                t.fpSiloDown = down
                table.insert(changed, t)
            end
            setDown(t, down)
            local spec = t.spec_attacherJointControl
            if not down and spec ~= nil then
                spec.heightTargetAlpha = -1
            end
        end
    end
    if #changed > 0 then
        log("%s : %s %s", nameOf(vehicle), down and "baisse" or "leve", #changed == 1 and nameOf(changed[1]) or (#changed .. " outils"))
    end
end

-- (16/11) lame devant (true) ou derrière (false) le tracteur ; nil sans lame. Les outils peuvent être inversés :
-- lame derrière et rouleau devant
function ADSiloTools.bladeAtFront(vehicle)
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        if t.spec_leveler ~= nil and t.rootNode ~= nil then
            local x, y, z = getWorldTranslation(t.rootNode)
            local _, _, lz = worldToLocal(vehicle.components[1].node, x, y, z)
            return lz > 0
        end
    end
    return nil
end

function ADSiloTools.hasRoller(vehicle)
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        if t.spec_bunkerSiloCompacter ~= nil and t.spec_leveler == nil then
            return true
        end
    end
    return false
end

-- lame à vérins réglables (attacherJointControl) : tenue à cfg.blade m au-dessus du sol sous elle
function ADSiloTools.holdBlade(vehicle, height)
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        local spec = t.spec_attacherJointControl
        local lev = t.spec_leveler
        local node = lev ~= nil and lev.nodes ~= nil and lev.nodes[1] ~= nil and lev.nodes[1].node or nil
        if spec ~= nil and spec.heightController ~= nil and node ~= nil then
            local x, y, z = getWorldTranslation(node)
            local ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, y, z)
            local err = y - (ground + (height or 0)) -- > 0 : trop haute
            local alpha = spec.heightController.moveAlpha or 0
            if err > ADSiloTools.BLADE_BAND then
                spec.heightTargetAlpha = math.min(1, alpha + ADSiloTools.BLADE_STEP)
            elseif err < -ADSiloTools.BLADE_BAND then
                spec.heightTargetAlpha = math.max(0, alpha - ADSiloTools.BLADE_STEP)
            else
                spec.heightTargetAlpha = -1
            end
        end
    end
end
ADSiloTools.FOLD_RETRY = 1000           -- ms entre deux ordres au même outil (un ordre = un message réseau)

local function foldSpec(t)
    local f = t ~= nil and t.spec_foldable or nil
    if f ~= nil and f.foldingParts ~= nil and #f.foldingParts > 0 and t.setFoldState ~= nil then
        return f
    end
    return nil
end

local function isUnfolded(t, f)
    if f.foldMiddleAnimTime ~= nil and f.foldAnimTime ~= nil and math.abs(f.foldAnimTime - f.foldMiddleAnimTime) < 0.01 then
        return true -- position du milieu acceptée
    end
    if t.getIsUnfolded ~= nil then
        local ok, unfolded = FarmPilotCall(t.getIsUnfolded, t)
        if ok and unfolded ~= nil then
            return unfolded == true
        end
    end
    return true
end

local function isFolded(f)
    local t = f.foldAnimTime or 0
    if (f.turnOnFoldDirection or 1) < 0 then
        return t >= 0.99
    end
    return t <= 0.01
end

local function isLowered(t)
    if t.getIsLowered == nil then
        return false
    end
    local ok, lowered = FarmPilotCall(t.getIsLowered, t, false)
    return ok and lowered == true
end

-- ordre de dépli (dir = sens de travail) ou de repli (dir = -sens de travail), une fois par FOLD_RETRY ; rend
-- true si l'outil est encore à attendre
local function foldTo(t, f, dir, now)
    if (f.foldMoveDirection or 0) == dir then
        return true -- déjà en route
    end
    if isLowered(t) then
        return true -- relevé d'abord (ADSiloTools.lower), le jeu refuse de plier un outil baissé
    end
    if t.fpSiloFoldTry ~= nil and now - t.fpSiloFoldTry < ADSiloTools.FOLD_RETRY then
        return true
    end
    t.fpSiloFoldTry = now
    if t.getIsFoldAllowed ~= nil then
        local ok, allowed, warning = FarmPilotCall(t.getIsFoldAllowed, t, dir, false)
        if ok and allowed == false then
            t.fpSiloFoldWhy = warning ~= nil and tostring(warning) or "refusé par le jeu"
            return true
        end
    end
    t.fpSiloFoldWhy = nil
    -- jusqu'au bout : la tâche ne passe jamais par la position du milieu pour baisser l'outil
    FarmPilotCall(t.setFoldState, t, dir, false)
    return true
end

-- outils de silo à déplier (true) ou à replier (false), et ordres donnés ; rend la liste des outils encore à attendre
function ADSiloTools.foldStep(vehicle, unfold, now)
    local waiting = {}
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        local f = foldSpec(t)
        if f ~= nil then
            local dir = f.turnOnFoldDirection or 1
            local moving = (f.foldMoveDirection or 0) ~= 0 and f.foldAnimTime ~= nil and f.foldAnimTime > 0.001 and f.foldAnimTime < 0.999
            local done
            if unfold then
                done = isUnfolded(t, f) and not (moving and f.foldMoveDirection == dir)
            else
                done = isFolded(f) and not moving
            end
            if not done then
                if unfold then
                    foldTo(t, f, dir, now)
                else
                    foldTo(t, f, -dir, now)
                end
                table.insert(waiting, t)
            end
        end
    end
    return waiting
end

local function names(list)
    local out = {}
    for _, t in ipairs(list) do
        local s = nameOf(t)
        if t.fpSiloFoldWhy ~= nil then
            s = s .. " (" .. t.fpSiloFoldWhy .. ")"
        end
        table.insert(out, s)
    end
    return table.concat(out, ", ")
end
fpp.names = names -- [morceau]
