-- [FP-DEBUT Recolteuse-coupe-integree 1.4.2.9]
-- ============================================================================================================
-- FarmPilot : AutonomousHarvesterBuiltIn.lua
-- (29/11) Récolteuses et arracheuses (betterave, pomme de terre, légumes, épinard, haricot, petit pois...) en mode
-- Autonome type moissonneuse.
--
-- Règle :
-- - Arracheuse / récolteuse = machine qui récolte (spec_combine) d'une catégorie de légumes / racines de la
--   boutique, ou dont l'organe de coupe (le sien ou attelé) récolte une de ces cultures.
-- - Automotrice : HUD et mode moissonneuse (ADHeaderFlow.isCombine), même sans porte-outil d'attelage ou avec
--   trémie tampon (arracheuse à goulotte). Les ensileuses (maïs, herbe) ne changent pas.
-- - Coupe intégrée (pas de barre attelée) : c'est son outil de travail ; pas de recherche de barre au départ.
-- - Arracheuse traînée : compte comme outil de travail attelé.
-- - Direction à plusieurs modes avec articulation (Ropa Tiger...) : au départ, mode où l'articulation travaille.
--
-- Les moissonneuses avec barre attelée et les ensileuses gardent exactement le comportement d'avant.
-- Branché par : register.lua (après AutonomousHarvesterUnloaders.lua).
-- ============================================================================================================

ADHarvesterBuiltIn = {}

-- mots des catégories de la boutique (en majuscules) pour les arracheuses et récolteuses de légumes
ADHarvesterBuiltIn.CATEGORY_WORDS = { "BEET", "POTATO", "VEGETABLE", "SPINACH", "BEAN", "PEA", "CARROT", "PARSNIP", "ONION", "ROOT" }
-- cultures (noms du jeu, majuscules) récoltées par une arracheuse / récolteuse de légumes
ADHarvesterBuiltIn.ROOT_FRUITS = {
    SUGARBEET = true, POTATO = true, CARROT = true, PARSNIP = true, REDBEET = true, BEETROOT = true, SPINACH = true,
    GREENBEAN = true, PEA = true, ONION = true, GARLIC = true, SUGARBEET_CUT = true
}

local function log(fmt, ...)
    if ADAutonomousManager ~= nil and ADAutonomousManager.log ~= nil then
        ADAutonomousManager.log("[récolteuse] " .. fmt, ...)
    end
end

local function categoryOf(o)
    if o == nil or o.configFileName == nil or g_storeManager == nil or g_storeManager.getItemByXMLFilename == nil then
        return nil
    end
    local ok, item = FarmPilotCall(g_storeManager.getItemByXMLFilename, g_storeManager, o.configFileName)
    if ok and item ~= nil and type(item.categoryName) == "string" then
        return string.upper(item.categoryName)
    end
    return nil
end

local function categoryIsRoot(o)
    local c = categoryOf(o)
    if c == nil then
        return false
    end
    for _, w in ipairs(ADHarvesterBuiltIn.CATEGORY_WORDS) do
        if string.find(c, w, 1, true) ~= nil then
            return true
        end
    end
    return false
end

-- l'organe de coupe de o récolte une culture de légumes / racines
local function cutterIsRoot(o)
    local spec = o ~= nil and o.spec_cutter or nil
    if spec == nil or type(spec.fruitTypes) ~= "table" or g_fruitTypeManager == nil then
        return false
    end
    for k, v in pairs(spec.fruitTypes) do
        for _, idx in ipairs({ v, k }) do
            if type(idx) == "number" then
                local okF, ft = FarmPilotCall(g_fruitTypeManager.getFruitTypeByIndex, g_fruitTypeManager, idx)
                if okF and ft ~= nil and type(ft.name) == "string" and ADHarvesterBuiltIn.ROOT_FRUITS[string.upper(ft.name)] then
                    return true
                end
            end
        end
    end
    return false
end

local function implementsOf(v)
    if v == nil or v.getAttachedImplements == nil then
        return {}
    end
    local ok, implements = FarmPilotCall(v.getAttachedImplements, v)
    if not ok or type(implements) ~= "table" then
        return {}
    end
    local out = {}
    for _, impl in ipairs(implements) do
        if impl.object ~= nil then
            out[#out + 1] = impl.object
        end
    end
    return out
end

-- o (machine qui récolte) est une arracheuse / récolteuse de légumes
function ADHarvesterBuiltIn.isRootHarvester(o)
    if o == nil or o.spec_combine == nil then
        return false
    end
    if categoryIsRoot(o) or cutterIsRoot(o) then
        return true
    end
    for _, i in ipairs(implementsOf(o)) do
        if i.spec_combine == nil and cutterIsRoot(i) then
            return true
        end
    end
    return false
end

-- automotrice qui récolte elle-même, sans barre attelée (coupe intégrée)
function ADHarvesterBuiltIn.hasBuiltInCutter(v)
    if v == nil or v.spec_combine == nil or v.ad == nil then
        return false
    end
    if ADHeaderFlow ~= nil and ADHeaderFlow.attachedHeader ~= nil and ADHeaderFlow.attachedHeader(v) ~= nil then
        return false
    end
    return v.spec_cutter ~= nil or ADHarvesterBuiltIn.isRootHarvester(v)
end

-- arracheuse traînée attelée (récolteuse attelée à un tracteur)
function ADHarvesterBuiltIn.hasTrailedHarvester(v, depth)
    depth = depth or 0
    if depth > 4 then
        return false
    end
    for _, i in ipairs(implementsOf(v)) do
        if i.spec_combine ~= nil and (i.spec_cutter ~= nil or ADHarvesterBuiltIn.isRootHarvester(i)) then
            return true
        end
        if ADHarvesterBuiltIn.hasTrailedHarvester(i, depth + 1) then
            return true
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes
-- ------------------------------------------------------------------------------------------------------------
-- mode moissonneuse (HUD Champ / Barre..., bennes) : aussi les arracheuses automotrices
if ADHeaderFlow ~= nil and ADHeaderFlow.isCombine ~= nil then
    local baseIsCombine = ADHeaderFlow.isCombine
    function ADHeaderFlow.isCombine(v)
        if baseIsCombine(v) then
            return true
        end
        if v == nil or v.spec_combine == nil or v.ad == nil then
            return false
        end
        local ok, root = FarmPilotCall(ADHarvesterBuiltIn.isRootHarvester, v)
        return ok and root == true
    end
end

-- outil de travail : coupe intégrée, arracheuse traînée
if ADAutonomousManager ~= nil and ADAutonomousManager.hasWorkTool ~= nil then
    local baseHasWorkTool = ADAutonomousManager.hasWorkTool
    function ADAutonomousManager.hasWorkTool(vehicle)
        if baseHasWorkTool(vehicle) then
            return true
        end
        local ok, builtIn = FarmPilotCall(ADHarvesterBuiltIn.hasBuiltInCutter, vehicle)
        if ok and builtIn and ADHeaderFlow ~= nil and ADHeaderFlow.isCombine(vehicle) then
            return true
        end
        local okT, trailed = FarmPilotCall(ADHarvesterBuiltIn.hasTrailedHarvester, vehicle)
        return okT and trailed == true
    end
end

-- coupe intégrée : pas de barre à chercher au départ (départ normal au champ)
if ADHeaderFlow ~= nil and ADHeaderFlow.onStart ~= nil then
    local baseOnStart = ADHeaderFlow.onStart
    function ADHeaderFlow.onStart(mode)
        local v = mode ~= nil and mode.vehicle or nil
        local job = v ~= nil and v.ad ~= nil and v.ad.fpHeaderJob or nil
        if not (job ~= nil and job.tractor == v) then
            local ok, builtIn = FarmPilotCall(ADHarvesterBuiltIn.hasBuiltInCutter, v)
            if ok and builtIn then
                log("%s : coupe intégrée, départ sans barre", tostring(v.ad.stateModule ~= nil and v.ad.stateModule:getName() or "?"))
                return false
            end
        end
        return baseOnStart(mode)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Direction : mode avec l'articulation libre (Ropa Tiger...)
-- ------------------------------------------------------------------------------------------------------------
function ADHarvesterBuiltIn.articulatedSteering(v)
    local cs = v ~= nil and v.spec_crabSteering or nil
    if cs == nil or not cs.hasSteeringModes or type(cs.steeringModes) ~= "table" or v.setCrabSteering == nil then
        return
    end
    if v.spec_articulatedAxis == nil then
        return
    end
    local current = cs.steeringModes[cs.state]
    if current ~= nil and current.articulatedAxis ~= nil and not current.articulatedAxis.locked then
        return -- déjà articulée
    end
    for i, m in ipairs(cs.steeringModes) do
        if m.articulatedAxis ~= nil and not m.articulatedAxis.locked then
            local ok, err = FarmPilotCall(v.setCrabSteering, v, i)
            if ok then
                log("%s : direction mise en mode %d (%s, articulée)", tostring(v.ad.stateModule:getName()), i, tostring(m.name))
            else
                log("ERREUR mode de direction : %s", tostring(err))
            end
            return
        end
    end
end

if AutonomousMode ~= nil and AutonomousMode.start ~= nil then
    local baseStart = AutonomousMode.start
    function AutonomousMode:start(user)
        local v = self.vehicle
        if v ~= nil and v.spec_combine ~= nil then
            local okR, root = FarmPilotCall(ADHarvesterBuiltIn.isRootHarvester, v)
            if okR and root then
                FarmPilotCall(ADHarvesterBuiltIn.articulatedSteering, v)
            end
        end
        return baseStart(self, user)
    end
end
-- [FP-FIN Recolteuse-coupe-integree 1.4.2.9]
