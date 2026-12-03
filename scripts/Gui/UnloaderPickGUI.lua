-- ============================================================================================================
-- FarmPilot : UnloaderPickGUI.lua
-- Fenêtre « Bennes de la machine » : clic droit sur le bouton « Appel auto des bennes » (ligne « Barre suivante »
-- du HUD Autonome d'une moissonneuse ou d'une ensileuse).
--
-- (02/12, 2e forme demandée) tableau de 6 lignes au plus, une par benne :
-- - colonne 1 : tracteur (« — » = aucun, puis les tracteurs de la ferme qui ont le mode « Décharger moissonneuse ») ;
-- - colonne 2 : remorque (« Remorque attelée », puis les bennes de la ferme) ;
-- - lignes à flèches < valeur > (MultiTextOption) ; une ligne de plus apparaît quand la précédente a un tracteur ;
-- - même tracteur sur deux lignes : il a ces deux remorques (il prend l'une d'elles) ;
-- - bouton « Auto » : plus rien de choisi (FarmPilot choisit) ;
-- - chaque changement part tout de suite au serveur (UnloaderPickEvent.lua). Le travail est fait par
--   Modes/UnloaderPick.lua et AutonomousUnloaderAutoPick.lua.
--
-- Branché par une ligne chacune : Gui.lua (ADUnloaderPickGui.load, gui/unloaderPickGUI.xml), register.lua et
-- Hud/HudHarvester.lua (clic droit : ADUnloaderPickGui.open).
-- ============================================================================================================

ADUnloaderPickGui = {}
ADUnloaderPickGui.context = nil -- { vehicle }
ADUnloaderPickGui.ROWS = 6
ADUnloaderPickGui.ROW_STEP = 52 -- px entre deux lignes (gui/unloaderPickGUI.xml)

local ADUnloaderPickGui_mt = Class(ADUnloaderPickGui, DialogElement)

local function t(key)
    return g_i18n:getText(key)
end

-- ------------------------------------------------------------------------------------------------------------
-- Chargement et ouverture
-- ------------------------------------------------------------------------------------------------------------
function ADUnloaderPickGui.load()
    AutoDrive.gui.ADUnloaderPickGui = ADUnloaderPickGui.new()
    local result = g_gui:loadGui(AutoDrive.directory .. "gui/unloaderPickGUI.xml", "ADUnloaderPickGui", AutoDrive.gui.ADUnloaderPickGui)
    if result == nil then
        AutoDrive.debugMsg(nil, "AutoDrive:loadGUI failed unloaderPickGUI")
    end
end

function ADUnloaderPickGui.open(vehicle)
    local gui = AutoDrive.gui ~= nil and AutoDrive.gui.ADUnloaderPickGui or nil
    if gui ~= nil and not gui.isOpen and vehicle ~= nil then
        ADUnloaderPickGui.context = { vehicle = vehicle }
        g_gui:showDialog("ADUnloaderPickGui")
    end
end

function ADUnloaderPickGui.new(target)
    local self = DialogElement.new(target, ADUnloaderPickGui_mt)
    self.pairs = {}
    return self
end

function ADUnloaderPickGui:vehicle()
    local c = ADUnloaderPickGui.context
    return c ~= nil and c.vehicle or nil
end

function ADUnloaderPickGui:onOpen()
    ADUnloaderPickGui:superClass().onOpen(self)
    local h = self:vehicle()
    -- choix possibles (lus à l'ouverture)
    self.tractorList = ADUnloaderPick.tractors(h)
    self.trailerList = ADUnloaderPick.trailers(h)
    -- lignes : un couple tracteur / remorque par ligne (remorque nil = attelée)
    self.pairs = {}
    for _, p in ipairs(ADUnloaderPick.get(h) or {}) do
        if #(p.trailers or {}) == 0 then
            self.pairs[#self.pairs + 1] = { tractor = p.tractor }
        else
            for _, u in ipairs(p.trailers) do
                self.pairs[#self.pairs + 1] = { tractor = p.tractor, trailer = u }
            end
        end
    end
    while #self.pairs > ADUnloaderPickGui.ROWS do
        table.remove(self.pairs)
    end
    self.infoText:setText(string.format(t("gui_ad_unloaderPick_info"), ADUnloaderPick.nameOf(h)))
    self:refreshRows()
end

-- ------------------------------------------------------------------------------------------------------------
-- Lignes
-- ------------------------------------------------------------------------------------------------------------
function ADUnloaderPickGui:tractorTexts()
    local h = self:vehicle()
    local reserved = ADUnloaderPick.reservedBy(h, {})
    local texts = { "—" }
    for _, e in ipairs(self.tractorList or {}) do
        local text = e.name
        if reserved[e.uid] ~= nil then
            text = text .. " (→ " .. ADUnloaderPick.nameOf(reserved[e.uid]) .. ")"
        elseif e.trailer ~= nil then
            text = text .. " + " .. ADUnloaderPick.nameOf(e.trailer)
        end
        texts[#texts + 1] = text
    end
    return texts
end

function ADUnloaderPickGui:trailerTexts()
    local texts = { t("gui_ad_unloaderPick_attached") }
    for _, e in ipairs(self.trailerList or {}) do
        texts[#texts + 1] = e.by ~= nil and (e.name .. " (" .. ADUnloaderPick.nameOf(e.by) .. ")") or e.name
    end
    return texts
end

local function indexOf(list, uid)
    for i, e in ipairs(list or {}) do
        if e.uid == uid then
            return i
        end
    end
    return nil
end

function ADUnloaderPickGui:refreshRows()
    local tTexts, rTexts = self:tractorTexts(), self:trailerTexts()
    local shown = math.min(ADUnloaderPickGui.ROWS, #self.pairs + 1)
    for i = 1, ADUnloaderPickGui.ROWS do
        local optT, optR, lbl = self["optTractor" .. i], self["optTrailer" .. i], self["lblRow" .. i]
        local visible = i <= shown
        local p = self.pairs[i]
        if optT ~= nil then
            optT:setVisible(visible)
            optT:setTexts(tTexts)
            optT:setState(p ~= nil and ((indexOf(self.tractorList, p.tractor) or 0) + 1) or 1, false)
        end
        if optR ~= nil then
            optR:setVisible(visible and p ~= nil) -- remorque : une fois le tracteur choisi
            optR:setTexts(rTexts)
            optR:setState(p ~= nil and p.trailer ~= nil and ((indexOf(self.trailerList, p.trailer) or 0) + 1) or 1, false)
        end
        if lbl ~= nil then
            lbl:setVisible(visible)
        end
    end
end

-- liste de la machine (tracteur -> remorques) depuis les lignes ; envoyée au serveur
function ADUnloaderPickGui:send()
    local h = self:vehicle()
    if h == nil then
        return
    end
    local list, byTractor = {}, {}
    for _, p in ipairs(self.pairs) do
        local e = byTractor[p.tractor]
        if e == nil then
            e = { tractor = p.tractor, trailers = {}, any = false }
            byTractor[p.tractor] = e
            list[#list + 1] = e
        end
        if p.trailer == nil then
            e.any = true
        else
            e.trailers[#e.trailers + 1] = p.trailer
        end
    end
    for _, e in ipairs(list) do
        if e.any then
            e.trailers = {} -- une ligne « Remorque attelée » : celle qu'il a, pas de remorque précise
        end
    end
    if ADUnloaderPickEvent ~= nil then
        ADUnloaderPickEvent.send(h, ADUnloaderPick.toString(list))
    end
end

local function rowOf(self, element, prefix)
    for i = 1, ADUnloaderPickGui.ROWS do
        if self[prefix .. i] == element then
            return i
        end
    end
    return nil
end

function ADUnloaderPickGui:onClickTractor(state, element)
    local i = rowOf(self, element, "optTractor")
    if i == nil then
        return
    end
    local e = (self.tractorList or {})[state - 1]
    if e == nil then
        -- « — » : ligne retirée, les suivantes remontent
        if self.pairs[i] ~= nil then
            table.remove(self.pairs, i)
        end
    elseif self.pairs[i] ~= nil then
        self.pairs[i].tractor = e.uid
    else
        self.pairs[i] = { tractor = e.uid }
    end
    self:send()
    self:refreshRows()
end

function ADUnloaderPickGui:onClickTrailer(state, element)
    local i = rowOf(self, element, "optTrailer")
    local p = i ~= nil and self.pairs[i] or nil
    if p == nil then
        return
    end
    local e = (self.trailerList or {})[state - 1]
    p.trailer = e ~= nil and e.uid or nil
    self:send()
end

function ADUnloaderPickGui:onClickAuto()
    self.pairs = {}
    self:send()
    self:refreshRows()
end

function ADUnloaderPickGui:onClickBack(forceBack, usedMenuButton)
    return ADUnloaderPickGui:superClass().onClickBack(self, forceBack, usedMenuButton)
end
