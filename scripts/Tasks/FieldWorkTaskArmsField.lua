-- ============================================================================================================
-- FarmPilot : FieldWorkTaskArmsField.lua
-- Travail au champ, hors vigne : capteurs de contact des bras de tous les pulvérisateurs à rampe repliable
-- (traînés, portés, automoteurs ; aussi les rampes d'épandage repliables).
--
-- Règles :
-- - Rien de changé en vigne : un plan avec rangs de vigne reste traité par FieldWorkTaskArms.lua, tel quel.
-- - Hors vigne, mêmes capteurs et même conduite que FieldWorkTaskArms.lua (une barre de contact par bras, collée
--   à lui ; contact avec un obstacle physique : seul le côté qui touche se replie, pulvérisation coupée, côté
--   rouvert quand son bras ouvert est libre depuis ARMS.FREE_MS). Le code n'est pas recopié : la même fonction est
--   appelée avec une liste de rangs vide.
-- - Seulement un outil qui pulvérise / épand (spec_sprayer) ET qui se replie (rampe). Un épandeur sans repli :
--   rien (pas de bras).
-- - Automoteur : la machine elle-même compte comme l'outil.
-- - Journal « [FP-Capteur] bras champ » avec la case « Capteurs FarmPilot » ; contact, repli, ouverture : journal
--   [FP-Plan] de FieldWorkTaskArms.lua.
-- - Réglage ON = false : comme avant (aucun capteur de bras hors vigne).
--
-- Branché par : enveloppes sur FieldWorkTaskGame:armsUpdate, abort, finishTool, lowerTool, raiseTool et sur
-- FieldWorkTask:update, pause, checkBoomUnfold, updateUnfold (chargé après FieldWorkTaskArms.lua ET après
-- FieldWorkTaskUnfold.lua).
-- ============================================================================================================

local GM = FieldWorkTaskGame
if GM == nil or GM.armsUpdate == nil or GM.ARMS == nil then
    return
end

GM.ARMS_FIELD = {
    ON = true,
    LOG_MS = 5000,      -- ms entre deux lignes d'état au journal privé
}

local NO_ROWS = {}      -- hors vigne : aucun rang

local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a, b = pcall(f, ...)
    if ok then
        return a, b
    end
    return nil
end

local function nameOf(o)
    return tostring(o ~= nil and o.getName ~= nil and safe(o.getName, o) or "?")
end

-- rampe : outil qui pulvérise / épand et qui se replie
local function isBoom(o)
    local f = type(o) == "table" and o.spec_foldable or nil
    return f ~= nil and o.spec_sprayer ~= nil and type(f.foldingParts) == "table" and #f.foldingParts > 0
        and o.spec_animatedVehicle ~= nil and o.setFoldState ~= nil
end

-- outils lus par les capteurs de bras : ceux de la tâche, plus l'automoteur lui-même s'il porte la rampe
local function boomTools(self)
    local list, has, seen = {}, false, {}
    for _, o in ipairs(self.tools or {}) do
        list[#list + 1] = o
        seen[o] = true
        has = has or isBoom(o)
    end
    local v = self.vehicle
    if v ~= nil and not seen[v] and isBoom(v) then
        list[#list + 1] = v
        has = true
    end
    return has and list or nil
end

local baseUpdate = GM.armsUpdate
function GM:armsUpdate()
    local opts = self.opts
    if opts == nil or opts.vineRows ~= nil or not GM.ARMS_FIELD.ON then
        return baseUpdate(self) -- vigne (ou réglage coupé) : inchangé
    end
    if self.armsFieldTools == nil then
        -- une seule lecture par tâche
        local okT, list = pcall(boomTools, self)
        self.armsFieldTools = okT and list or false
        if self.armsFieldTools then
            local t = {}
            for _, o in ipairs(self.armsFieldTools) do
                if isBoom(o) then
                    t[#t + 1] = nameOf(o) .. (o == self.vehicle and " (automoteur)" or "")
                end
            end
            print(string.format("[FP-Plan] %s : capteurs de contact des bras au champ : %s", nameOf(self.vehicle), table.concat(t, ", ")))
        elseif GM.sensorDebug ~= nil and GM.sensorDebug() then
            print(string.format("[FP-Capteur] %s : bras champ : aucune rampe repliable%s", nameOf(self.vehicle),
                okT and "" or (" (" .. tostring(list) .. ")")))
        end
    end
    if not self.armsFieldTools then
        return false
    end
    -- repli partiel : pour cette tâche seulement, à la place du repli du côté entier
    if GM.ARMS_FIELD.PARTIAL and self.armsFieldSide == nil and GM.armsFieldSideUpdate ~= nil then
        self.armsFieldSide = true
        self.armsSideUpdate = GM.armsFieldSideUpdate
    end
    pcall(self.armsFieldPrepare, self)
    pcall(self.armsFieldHold, self)
    -- même fonction que la vigne, sans rang : rien n'est écrit dans les réglages du plan
    local tools = self.tools
    self.opts = setmetatable({ vineRows = NO_ROWS }, { __index = opts })
    self.tools = self.armsFieldTools
    local ok, hold = pcall(baseUpdate, self)
    self.opts, self.tools = opts, tools
    if not ok then
        if not self.armsFieldErr then
            self.armsFieldErr = true
            print(string.format("[FP-Plan] %s : capteurs de contact des bras au champ : erreur %s", nameOf(self.vehicle), tostring(hold)))
        end
        return false
    end
    local arms = self.arms
    if arms ~= nil and arms.ghosts ~= nil and not arms.fieldBuilt then
        -- barres par tronçon et articulations du relevé, à la place des barres d'un seul tenant
        arms.fieldBuilt = true
        local m = self.armsFieldPre
        if type(m) == "table" then
            arms.list, arms.sides, arms.partial = m.list, m.sides, m
            arms.tools = { m.tool }
        else
            arms.partial = false
        end
    end
    pcall(self.armsFieldDraw, self)
    if arms ~= nil and GM.sensorDebug ~= nil and GM.sensorDebug() then
        local now = g_time or 0
        if arms.fieldLogAt == nil or now - arms.fieldLogAt >= GM.ARMS_FIELD.LOG_MS then
            arms.fieldLogAt = now
            local s = {}
            for name, sd in pairs(arms.sides or {}) do
                s[#s + 1] = name .. " " .. tostring(sd.state or "ouvert")
            end
            table.sort(s)
            print(string.format("[FP-Capteur] %s : bras champ : %d boîte(s), état %s%s, replis récents %d%s", nameOf(self.vehicle),
                #(arms.list or {}), tostring(arms.state or "ouverts"), #s > 0 and (" (" .. table.concat(s, ", ") .. ")") or "",
                #(arms.folds or {}), arms.stay and ", laissés repliés" or ""))
        end
    end
    return hold == true
end

-- ------------------------------------------------------------------------------------------------------------
-- [FP-DEBUT Bras-repli-partiel] (7/12) hors vigne, repli PARTIEL d'un bras : au contact, seul le bout du bras se
-- replie (à partir de l'articulation juste avant la pièce qui touche : dernier tronçon, puis le suivant si ça
-- touche encore, puis tout le côté). La largeur traitée est réduite de ce bout (zones de travail du jeu ramenées à
-- l'articulation), le reste du pulvé continue. Réouverture tronçon par tronçon, quand le tronçon ouvert (fantôme)
-- est libre depuis ARMS.FREE_MS. Remplace, pour cette tâche seulement, le repli du côté entier de
-- FieldWorkTaskArms.lua (la vigne garde le sien).
-- ------------------------------------------------------------------------------------------------------------
GM.ARMS_FIELD.PARTIAL = true     -- false : repli du côté entier, comme en vigne
GM.ARMS_FIELD.LEAD_MAX = 30       -- m : points du plan regardés devant au plus
GM.ARMS_FIELD.LEAD_REV = 15       -- m : en recul, repli du plan pris à cette distance (fait en roulant)
GM.ARMS_FIELD.FOLDED_SPEED = 0.5  -- part de la vitesse gardée tant qu'un bout de bras est replié

local function rootOf(o)
    return o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node) or nil
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldWorkTaskArmsField = fpp -- [morceau]
fpp.GM, fpp.safe, fpp.nameOf, fpp.isBoom, fpp.boomTools, fpp.rootOf = GM, safe, nameOf, isBoom, boomTools, rootOf -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskArmsFieldMeasure.lua", g_currentModDirectory)) -- mesure des bras par niveau de repli -- [morceau]
source(Utils.getFilename("scripts/Tasks/FieldWorkTaskArmsFieldHold.lua", g_currentModDirectory)) -- repli, largeur et reprise des bras au champ -- [morceau]
