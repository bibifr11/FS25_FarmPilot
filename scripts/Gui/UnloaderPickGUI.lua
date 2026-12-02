-- ============================================================================================================
-- FarmPilot : UnloaderPickGUI.lua
-- Fenêtre « Bennes de la machine » : clic droit sur le bouton « Appel auto des bennes » (ligne « Barre suivante »
-- du HUD Autonome d'une moissonneuse ou d'une ensileuse).
--
-- (02/12) même forme que la fenêtre « Transport de la barre ».
-- - 1re page : « Auto (FarmPilot choisit) », puis les tracteurs de la ferme qui ont le mode « Décharger
--   moissonneuse ». Double clic (ou « Choisir ») sur un tracteur : il est choisi et la page de ses remorques s'ouvre.
--   « Auto » : plus aucun tracteur choisi.
-- - Page d'un tracteur : « Retour », « Retirer ce tracteur », « Remorque attelée » (aucune remorque précise), puis
--   les bennes de la ferme ; double clic sur une benne : choisie / plus choisie (plusieurs possibles).
-- - Chaque changement part tout de suite au serveur (UnloaderPickEvent.lua). Le travail est fait par
--   Modes/UnloaderPick.lua et AutonomousUnloaderAutoPick.lua.
--
-- Branché par une ligne chacune : Gui.lua (ADUnloaderPickGui.load, gui/unloaderPickGUI.xml), register.lua et
-- Hud/HudHarvester.lua (clic droit : ADUnloaderPickGui.open).
-- ============================================================================================================

ADUnloaderPickGui = {}
ADUnloaderPickGui.context = nil -- { vehicle }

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
    self.rows = {}
    self.list = {}
    self.stage = nil
    return self
end

function ADUnloaderPickGui:vehicle()
    local c = ADUnloaderPickGui.context
    return c ~= nil and c.vehicle or nil
end

function ADUnloaderPickGui:onOpen()
    ADUnloaderPickGui:superClass().onOpen(self)
    -- copie de travail de la liste de la machine
    self.list = {}
    for _, p in ipairs(ADUnloaderPick.get(self:vehicle()) or {}) do
        local trailers = {}
        for i, u in ipairs(p.trailers or {}) do
            trailers[i] = u
        end
        self.list[#self.list + 1] = { tractor = p.tractor, trailers = trailers }
    end
    self.stage = nil
    self.settingsList:setDataSource(self)
    self:refreshItems()
end

-- ------------------------------------------------------------------------------------------------------------
-- Lignes de la fenêtre
-- ------------------------------------------------------------------------------------------------------------
function ADUnloaderPickGui:getNumberOfItemsInSection(list, section)
    if list == self.settingsList then
        return #self.rows
    end
    return 0
end

function ADUnloaderPickGui:populateCellForItemInSection(list, section, index, cell)
    if list == self.settingsList then
        local row = self.rows[index]
        cell.attributes.listItemText:setText(row.text or "")
        cell.attributes.listItemValue:setText(row.value or "")
        cell.target = self
    end
end

function ADUnloaderPickGui:entryOf(uid)
    for i, p in ipairs(self.list) do
        if p.tractor == uid then
            return p, i
        end
    end
    return nil
end

local function trailerNames(p)
    local names = {}
    for _, u in ipairs(p.trailers or {}) do
        names[#names + 1] = ADUnloaderPick.nameOf(ADUnloaderPick.byUid(u))
    end
    return #names > 0 and table.concat(names, " / ") or t("gui_ad_unloaderPick_attached")
end

function ADUnloaderPickGui:refreshItems(keepIndex)
    self.rows = {}
    local h = self:vehicle()
    local current = t("gui_ad_trailerSwap_current")
    if self.stage == nil then
        self.rows[1] = { kind = "auto", text = t("gui_ad_unloaderPick_auto"), value = #self.list == 0 and current or "" }
        local reserved = ADUnloaderPick.reservedBy(h, {})
        for _, e in ipairs(ADUnloaderPick.tractors(h)) do
            local p = self:entryOf(e.uid)
            local value
            if p ~= nil then
                value = t("gui_ad_unloaderPick_chosen") .. " : " .. trailerNames(p)
            elseif reserved[e.uid] ~= nil then
                value = "→ " .. ADUnloaderPick.nameOf(reserved[e.uid])
            else
                value = e.trailer ~= nil and ADUnloaderPick.nameOf(e.trailer) or ""
            end
            self.rows[#self.rows + 1] = { kind = "tractor", uid = e.uid, text = e.name, value = value }
        end
        self.infoText:setText(string.format(t("gui_ad_unloaderPick_info"), ADUnloaderPick.nameOf(h)))
    else
        local p = self:entryOf(self.stage)
        local chosen = {}
        for _, u in ipairs(p ~= nil and p.trailers or {}) do
            chosen[u] = true
        end
        self.rows[1] = { kind = "back", text = t("gui_ad_unloaderPick_back") }
        self.rows[2] = { kind = "remove", text = t("gui_ad_unloaderPick_remove") }
        self.rows[3] = { kind = "any", text = t("gui_ad_unloaderPick_attached"), value = (p == nil or #p.trailers == 0) and current or "" }
        for _, e in ipairs(ADUnloaderPick.trailers(h)) do
            local value = chosen[e.uid] and t("gui_ad_unloaderPick_chosen") or (e.by ~= nil and ("→ " .. ADUnloaderPick.nameOf(e.by)) or "")
            self.rows[#self.rows + 1] = { kind = "trailer", uid = e.uid, text = e.name, value = value }
        end
        self.infoText:setText(string.format(t("gui_ad_unloaderPick_infoTractor"), ADUnloaderPick.nameOf(ADUnloaderPick.byUid(self.stage))))
    end
    self.settingsList:reloadData()
    if keepIndex ~= nil and keepIndex <= #self.rows then
        FarmPilotCall(self.settingsList.setSelectedIndex, self.settingsList, keepIndex)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Boutons
-- ------------------------------------------------------------------------------------------------------------
function ADUnloaderPickGui:send()
    local h = self:vehicle()
    if h ~= nil and ADUnloaderPickEvent ~= nil then
        ADUnloaderPickEvent.send(h, ADUnloaderPick.toString(self.list))
    end
end

function ADUnloaderPickGui:act(row, index)
    if row == nil or self:vehicle() == nil then
        return
    end
    if row.kind == "auto" then
        self.list = {}
        self:send()
        self:refreshItems(1)
    elseif row.kind == "tractor" then
        if self:entryOf(row.uid) == nil then
            self.list[#self.list + 1] = { tractor = row.uid, trailers = {} }
            self:send()
        end
        self.stage = row.uid
        self:refreshItems(1)
    elseif row.kind == "back" then
        self.stage = nil
        self:refreshItems(1)
    elseif row.kind == "remove" then
        local _, i = self:entryOf(self.stage)
        if i ~= nil then
            table.remove(self.list, i)
            self:send()
        end
        self.stage = nil
        self:refreshItems(1)
    elseif row.kind == "any" then
        local p = self:entryOf(self.stage)
        if p ~= nil then
            p.trailers = {}
            self:send()
        end
        self:refreshItems(index)
    elseif row.kind == "trailer" then
        local p = self:entryOf(self.stage)
        if p ~= nil then
            local found = nil
            for i, u in ipairs(p.trailers) do
                if u == row.uid then
                    found = i
                end
            end
            if found ~= nil then
                table.remove(p.trailers, found)
            else
                -- une remorque n'est qu'à un tracteur de la liste
                for _, other in ipairs(self.list) do
                    for i = #other.trailers, 1, -1 do
                        if other.trailers[i] == row.uid then
                            table.remove(other.trailers, i)
                        end
                    end
                end
                p.trailers[#p.trailers + 1] = row.uid
            end
            self:send()
        end
        self:refreshItems(index)
    end
end

function ADUnloaderPickGui:onDoubleClick(list, section, index, cell)
    self:act(self.rows[index], index)
end

function ADUnloaderPickGui:onClickChoose()
    if #self.rows == 0 then
        return
    end
    local index = self.settingsList:getSelectedIndexInSection()
    self:act(self.rows[index], index)
end
