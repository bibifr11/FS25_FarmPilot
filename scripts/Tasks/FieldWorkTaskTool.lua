-- ============================================================================================================
-- FarmPilot : FieldWorkTaskTool.lua
-- Travail au champ : mise en travail des outils (travail du sol, semoir, pulvé, épandeurs, herbe, rouleau, broyeur) :
-- dépli, mise en route, baisse, levée, retournement de la charrue, état « prêt ».
-- 17/11/2026
--
-- Règles appliquées :
-- - outils = tous les outils de travail attelés (spécialisations de FPToolProfile.WORK_SPECS), avant et arrière ;
-- - préparation (au départ) : outil déplié jusqu'à sa position de travail relevée (milieu du repli quand l'outil
--   en a un, sinon déplié) ; jamais de repli ici (le repli de fin passe par la route, AutoDriveFoldGuard) ;
-- - baisse : comme l'ouvrier du jeu (aiImplementStartLine : actions du jeu liées à la baisse), plus le bras
--   d'attelage (setJointMoveDown) et le milieu du repli (setFoldMiddleState) ; mise en route si l'outil en a une ;
-- - levée : l'inverse (aiImplementEndLine, bras levé, milieu du repli) ; l'outil reste en route jusqu'à la fin ;
-- - prêt baissé : chaque outil baissé (getIsLowered), bras arrêté, repli arrêté, charrue pas en train de tourner,
--   en route si besoin ; prêt levé : aucun outil baissé, bras arrêtés ;
-- - charrue : setRotationMax(côté travaillé à gauche) quand le retournement est permis, outil levé ;
-- - semoir, pulvé, épandeur, faucheuse, faneuse, andaineur, broyeur : mis en route avec la baisse, arrêtés avec la
--   levée (TT.STOP_WITH_RAISE) ; rouleau : rien à mettre en route ; outil replié : déplié au départ (prepare) ;
-- - engrais du semoir : choix du joueur dans le réglage du semoir de FarmPilot (SeederManager : engrais parmi les
--   produits choisis) ; le jeu épand l'engrais dès que la cuve d'engrais en contient (et que le semoir tourne quand
--   il le demande) : engrais choisi = semoir mis en route avec la baisse, cuve d'engrais surveillée ;
-- - cuve vide (part sous EMPTY_SHARE) : semence du semoir, engrais du semoir s'il est choisi, produit du pulvé ou de
--   l'épandeur ;
-- - vitesse : la plus petite limite des outils (speedLimit du jeu) ;
-- - chaque appel au jeu protégé (FarmPilotCall) : un outil de mod mal fait ne casse rien.
--
-- Branché par : FieldWorkTaskGame.lua (table globale FieldWorkTaskTool).
-- ============================================================================================================

FieldWorkTaskTool = {}
local TT = FieldWorkTaskTool

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
TT.EMPTY_SHARE = 0.002 -- part de la cuve : en dessous, vide
TT.WORK_SPECS = { "spec_plow", "spec_plowPacker", "spec_cultivator", "spec_roller", "spec_weeder", "spec_mulcher", "spec_stonePicker",
    "spec_ridgeFormer", "spec_sowingMachine", "spec_treePlanter", "spec_sprayer", "spec_mower", "spec_tedder", "spec_windrower",
    "spec_vinePrepruner" } -- (02/12) prétailleuse de vigne

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a, b, c = FarmPilotCall(f, ...)
    if ok then
        return a, b, c
    end
    return nil
end

local function isWork(o)
    local specs = FPToolProfile ~= nil and FPToolProfile.WORK_SPECS or TT.WORK_SPECS
    for _, name in ipairs(specs) do
        if o[name] ~= nil then
            return true
        end
    end
    return false
end

-- masse (catégorie poids) : jamais un outil, même déclarée bineuse pour le GPS (masse Tenwinkel GPS)
local function isMass(o)
    return ADAutonomousManager ~= nil and ADAutonomousManager.isMass ~= nil and safe(ADAutonomousManager.isMass, o) == true
end

-- outils de travail attelés au véhicule (lui compris s'il travaille lui-même), masses exclues
function TT.list(vehicle)
    local out = {}
    local all = AutoDrive ~= nil and AutoDrive.getAllImplements ~= nil and safe(AutoDrive.getAllImplements, vehicle, true) or nil
    for _, o in pairs(all or {}) do
        if type(o) == "table" and isWork(o) then
            if isMass(o) then
                print(string.format("[FP-Outils] masse %s ignorée (jamais baissée)", tostring(o.getName ~= nil and safe(o.getName, o) or o.configFileName)))
            else
                out[#out + 1] = o
            end
        end
    end
    table.sort(out, function(a, b)
        return tostring(a.rootNode or a.id or "") < tostring(b.rootNode or b.id or "")
    end)
    return out
end

local function jointOf(o)
    local attacher = o.getAttacherVehicle ~= nil and safe(o.getAttacherVehicle, o) or nil
    if attacher == nil or attacher.getAttacherJointIndexFromObject == nil then
        return nil, nil, nil
    end
    local index = safe(attacher.getAttacherJointIndexFromObject, attacher, o)
    local desc = attacher.getAttacherJointDescFromObject ~= nil and safe(attacher.getAttacherJointDescFromObject, attacher, o) or nil
    return attacher, index, desc
end

local function foldMoving(o)
    local f = o.spec_foldable
    return f ~= nil and (f.foldMoveDirection or 0) ~= 0 and f.foldAnimTime ~= nil and f.foldAnimTime > 0.001 and f.foldAnimTime < 0.999
        and not (f.foldMiddleAnimTime ~= nil and math.abs(f.foldAnimTime - f.foldMiddleAnimTime) < 0.01)
end

local function ploughTurning(o)
    local p = o.spec_plow
    if p == nil or p.rotationPart == nil or p.rotationPart.turnAnimation == nil or o.getIsAnimationPlaying == nil then
        return false
    end
    return safe(o.getIsAnimationPlaying, o, p.rotationPart.turnAnimation) == true
end

-- outil qui travaille relevé (attelage needsLowering="false", ex. prétailleuse) : jamais baissé, seulement mis en route
local function noLowering(o)
    local j = o.getActiveInputAttacherJoint ~= nil and safe(o.getActiveInputAttacherJoint, o) or nil
    return type(j) == "table" and j.needsLowering == false
end
TT.noLowering = noLowering

local function needsTurnOn(o)
    return o.getIsTurnedOn ~= nil and o.setIsTurnedOn ~= nil and o.getCanBeTurnedOn ~= nil and o.spec_turnOnVehicle ~= nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- dépli jusqu'à la position de travail relevée
function TT.prepare(tools)
    for _, o in ipairs(tools) do
        local f = o.spec_foldable
        if f ~= nil and o.setFoldState ~= nil and f.foldingParts ~= nil and #f.foldingParts > 0 then
            local unfolded = safe(o.getIsUnfolded, o)
            if unfolded == false then
                local dir = f.turnOnFoldDirection or 1
                local toMiddle = f.foldMiddleAnimTime ~= nil and o.getIsFoldMiddleAllowed ~= nil and safe(o.getIsFoldMiddleAllowed, o) == true
                if o.getIsFoldAllowed == nil or safe(o.getIsFoldAllowed, o, dir, false) ~= false then
                    safe(o.setFoldState, o, dir, toMiddle)
                end
            end
        end
    end
end

function TT.lower(tools)
    for _, o in ipairs(tools) do
        if needsTurnOn(o) and safe(o.getIsTurnedOn, o) ~= true and safe(o.getCanBeTurnedOn, o) == true then
            safe(o.setIsTurnedOn, o, true)
        end
        if o.aiImplementStartLine ~= nil then
            safe(o.aiImplementStartLine, o)
        end
        if o.setFoldMiddleState ~= nil and o.spec_foldable ~= nil and o.spec_foldable.foldMiddleAnimTime ~= nil then
            safe(o.setFoldMiddleState, o, true)
        end
        local attacher, index = jointOf(o)
        if attacher ~= nil and index ~= nil and attacher.setJointMoveDown ~= nil and not noLowering(o) then
            safe(attacher.setJointMoveDown, attacher, index, true)
        end
    end
end

-- [FP-DEBUT Outil-allume-au-travail 1.5.7.8]
-- (2/12 21h10, 1.5.7.7, prétailleuse MP 122 dépliée au départ puis baissée) outil baissé mais pas mis en route :
-- la mise en route n'était tentée qu'une fois, à la baisse. Pendant le travail (outil baissé), outil à mettre en
-- route qui est arrêté : remis en route ; renvoie le nom des outils remis en route, et de ceux qui refusent.
-- skipSprayer : pulvé laissé arrêté (départ / reprise en vigne : mis en route au premier mouvement, à la baisse)
function TT.keepOn(tools, skipSprayer)
    local started, refused = nil, nil
    for _, o in ipairs(tools) do
        if skipSprayer and o.spec_sprayer ~= nil then
            -- rien : pulvé pas mis en route à l'arrêt
        elseif needsTurnOn(o) and safe(o.getIsTurnedOn, o) ~= true then
            local name = safe(o.getName, o) or "outil"
            if safe(o.getCanBeTurnedOn, o) == true then
                safe(o.setIsTurnedOn, o, true)
                started = (started and started .. ", " or "") .. tostring(name)
            else
                refused = (refused and refused .. ", " or "") .. tostring(name)
            end
        end
    end
    return started, refused
end
-- [FP-FIN Outil-allume-au-travail 1.5.7.8]

-- (03/12) prétailleuse retirée : elle reste en route pendant le demi-tour (relancée au bout du rang, l'entrée du rang
-- suivant restait non taillée sur 0,5 m environ, le temps qu'elle tourne)
TT.STOP_WITH_RAISE = { "spec_sowingMachine", "spec_sprayer", "spec_mower", "spec_tedder", "spec_windrower", "spec_mulcher" }

local function stopsWithRaise(o)
    for _, name in ipairs(TT.STOP_WITH_RAISE) do
        if o[name] ~= nil then
            return true
        end
    end
    return false
end

function TT.raise(tools)
    for _, o in ipairs(tools) do
        if stopsWithRaise(o) and needsTurnOn(o) and safe(o.getIsTurnedOn, o) == true then
            safe(o.setIsTurnedOn, o, false)
        end
        local keepOn = o.spec_vinePrepruner ~= nil and needsTurnOn(o) and safe(o.getIsTurnedOn, o) == true
        if o.aiImplementEndLine ~= nil then
            safe(o.aiImplementEndLine, o)
        end
        if keepOn and safe(o.getIsTurnedOn, o) ~= true then
            -- (03/12) prétailleuse arrêtée par la levée du jeu : remise en route aussitôt (en route pendant le demi-tour)
            safe(o.setIsTurnedOn, o, true)
        end
        if o.setFoldMiddleState ~= nil and o.spec_foldable ~= nil and o.spec_foldable.foldMiddleAnimTime ~= nil then
            safe(o.setFoldMiddleState, o, false)
        end
        local attacher, index = jointOf(o)
        if attacher ~= nil and index ~= nil and attacher.setJointMoveDown ~= nil then
            safe(attacher.setJointMoveDown, attacher, index, false)
        end
    end
end

-- fin du travail : outils arrêtés (relevés avant)
function TT.finish(tools)
    for _, o in ipairs(tools) do
        if needsTurnOn(o) and safe(o.getIsTurnedOn, o) == true then
            safe(o.setIsTurnedOn, o, false)
        end
    end
end

function TT.isLowered(tools)
    TT.notLoweredWhy = nil
    if #tools == 0 then
        return true
    end
    for _, o in ipairs(tools) do
        local name = tostring(o.getName ~= nil and safe(o.getName, o) or "?")
        if o.getIsLowered ~= nil and not noLowering(o) and safe(o.getIsLowered, o, true) ~= true then
            TT.notLoweredWhy = name .. " : attelage pas en bas"
            return false
        end
        local _, _, desc = jointOf(o)
        if desc ~= nil and desc.isMoving == true and not noLowering(o) then -- outil jamais baissé : attelage pas suivi (vu « en mouvement » sans fin)
            TT.notLoweredWhy = name .. " : attelage en mouvement"
            return false
        end
        if foldMoving(o) or ploughTurning(o) then
            TT.notLoweredWhy = name .. " : repli / retournement en cours"
            return false
        end
        if o.getCanAIImplementContinueWork ~= nil and safe(o.getCanAIImplementContinueWork, o, false) == false then
            TT.notLoweredWhy = name .. " : le jeu dit travail impossible (getCanAIImplementContinueWork)"
            return false
        end
        if needsTurnOn(o) and safe(o.getCanBeTurnedOn, o) == true and safe(o.getIsTurnedOn, o) ~= true then
            TT.notLoweredWhy = name .. " : pas en route"
            return false
        end
    end
    return true
end

function TT.isRaised(tools)
    for _, o in ipairs(tools) do
        if o.getIsLowered ~= nil and safe(o.getIsLowered, o, false) == true then
            return false
        end
        local _, _, desc = jointOf(o)
        if desc ~= nil and desc.isMoving == true then
            return false
        end
        if foldMoving(o) then
            return false
        end
    end
    return true
end

-- engrais du semoir choisi par le joueur (réglage du semoir de FarmPilot) : true / false, nil = pas de réglage
function TT.fertilizerWanted(vehicle)
    local SM = ADSeederManager
    if SM == nil or SM.context == nil or SM.get == nil then
        return nil
    end
    local ctx = safe(SM.context, vehicle, false)
    if ctx == nil then
        return nil
    end
    local s = safe(SM.get, SM, ctx.field, ctx.toolKey)
    if s == nil or s.fillTypes == nil then
        return nil
    end
    for _, name in ipairs(s.fillTypes) do
        if name == "FERTILIZER" or name == "LIQUIDFERTILIZER" then
            return true
        end
    end
    return false
end

local function unitEmpty(o, idx)
    if idx == nil or o.getFillUnitCapacity == nil or o.getFillUnitFillLevel == nil then
        return false
    end
    local cap = safe(o.getFillUnitCapacity, o, idx)
    local level = safe(o.getFillUnitFillLevel, o, idx)
    return type(cap) == "number" and cap > 0 and type(level) == "number" and level <= cap * TT.EMPTY_SHARE
end

-- cuve vide : true, ce qui manque (« semence », « engrais », « produit »)
function TT.tankEmpty(tools, wantFertilizer)
    for _, o in ipairs(tools) do
        local sow, spray = o.spec_sowingMachine, o.spec_sprayer
        if sow ~= nil and unitEmpty(o, sow.fillUnitIndex) then
            return true, "semence"
        end
        if spray ~= nil then
            if sow ~= nil then
                if wantFertilizer == true and unitEmpty(o, spray.fillUnitIndex) then
                    return true, "engrais"
                end
            elseif unitEmpty(o, spray.fillUnitIndex) then
                return true, "produit"
            end
        end
    end
    return false, nil
end

-- outil à cuve (semoir, pulvé, épandeur)
function TT.hasTank(tools)
    for _, o in ipairs(tools) do
        if o.spec_sowingMachine ~= nil or o.spec_sprayer ~= nil then
            return true
        end
    end
    return false
end

function TT.speedLimit(tools)
    local lim = nil
    for _, o in ipairs(tools) do
        if type(o.speedLimit) == "number" and o.speedLimit > 0 and o.speedLimit < 100 then
            lim = math.min(lim or math.huge, o.speedLimit)
        end
    end
    return lim
end

-- charrue : côté travaillé à gauche (true) ou à droite ; le retournement se fait outil levé
function TT.setPloughSide(tools, leftWorked)
    for _, o in ipairs(tools) do
        local p = o.spec_plow
        if p ~= nil and o.setRotationMax ~= nil and p.rotationPart ~= nil and p.rotationPart.turnAnimation ~= nil then
            if p.rotationMax ~= leftWorked then
                if o.getIsPlowRotationAllowed == nil or safe(o.getIsPlowRotationAllowed, o) ~= false then
                    safe(o.setRotationMax, o, leftWorked)
                elseif p.ai ~= nil then
                    p.ai.rotationMaxToSet = leftWorked
                end
            end
        end
    end
end

function TT.isPlough(tools)
    for _, o in ipairs(tools) do
        if o.spec_plow ~= nil then
            return true
        end
    end
    return false
end

return TT
