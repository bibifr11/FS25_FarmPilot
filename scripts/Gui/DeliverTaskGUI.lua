-- ============================================================================================================
-- FarmPilot : DeliverTaskGUI.lua
-- Fenêtre « Charger et livrer » : réglage d'UNE tâche (point de départ, point d'arrivée, produit, niveau souhaité,
-- priorité) ou choix du marqueur d'attente. Ouverte par la fenêtre principale (DeliverJobsGUI.lua : Changer,
-- Ajouter, double clic sur une tâche ou sur Attente) ; Retour / choix fait = retour à la fenêtre principale avec le
-- brouillon (rien n'est envoyé ici, c'est Valider de la fenêtre principale qui enregistre).
-- Listes : Changer ou double clic, comme pour le semoir.
-- ============================================================================================================

ADDeliverTaskGui = {}
ADDeliverTaskGui.vehicle = nil

local ADDeliverTaskGui_mt = Class(ADDeliverTaskGui, DialogElement)

local PCTS = { 5, 10, 20, 30, 40, 50, 60, 70, 80, 90, 95 }
local BAR = 20

local function t(key)
    return g_i18n:getText(key)
end

function ADDeliverTaskGui.load()
    AutoDrive.gui.ADDeliverTaskGui = ADDeliverTaskGui.new()
    local result = g_gui:loadGui(AutoDrive.directory .. "gui/deliverTaskGUI.xml", "ADDeliverTaskGui", AutoDrive.gui.ADDeliverTaskGui)
    if result == nil then
        AutoDrive.debugMsg(nil, "AutoDrive:loadGUI failed deliverTaskGUI")
    end
end

-- what = numéro de tâche, "wait" (marqueur d'attente) ou "trailer" (remorque : Auto, celle attelée, une précise) ; draft = brouillon de la fenêtre principale
function ADDeliverTaskGui.open(vehicle, draft, what)
    local gui = AutoDrive.gui ~= nil and AutoDrive.gui.ADDeliverTaskGui or nil
    if gui ~= nil and not gui.isOpen then
        ADDeliverTaskGui.vehicle = vehicle
        ADDeliverTaskGui.draft = draft
        ADDeliverTaskGui.what = what
        g_gui:showDialog("ADDeliverTaskGui")
    end
end

function ADDeliverTaskGui.new(target)
    local self = DialogElement.new(target, ADDeliverTaskGui_mt)
    self.rows = {}
    self.mode = "settings"
    return self
end

function ADDeliverTaskGui:onOpen()
    ADDeliverTaskGui:superClass().onOpen(self)
    self.settingsList:setDataSource(self)
    self.message = nil
    self.vehicle = ADDeliverTaskGui.vehicle
    self.draft = ADDeliverTaskGui.draft
    self.levels = ADLevelWatch ~= nil and ADLevelWatch.scan() or {}
    if ADDeliverTaskGui.what == "trailer" then
        self.mode, self.taskIndex = "trailers", nil -- ligne Remorque de la fenêtre principale
    elseif ADDeliverTaskGui.what == "wait" then
        self.mode, self.markerFor, self.taskIndex = "markers", "wait", nil
    else
        self.mode, self.taskIndex = "task", ADDeliverTaskGui.what
    end
    self:refreshItems()
end

-- retour à la fenêtre principale (brouillon gardé)
function ADDeliverTaskGui:back()
    local v, d = self.vehicle, self.draft
    self:close()
    if ADDeliverJobsGui ~= nil then
        ADDeliverJobsGui.open(v, d)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Textes
-- ------------------------------------------------------------------------------------------------------------
local function ftTitle(name)
    if name == nil or name == "" then
        return t("gui_fp_deliver_noProduct")
    end
    local i = g_fillTypeManager:getFillTypeIndexByName(name)
    local d = i ~= nil and g_fillTypeManager:getFillTypeByIndex(i) or nil
    return d ~= nil and (d.title or name) or name
end

local function placeText(name, autoKey)
    return (name == nil or name == "") and t(autoKey or "gui_fp_deliver_auto") or name
end

-- « < 30 % » = livrer quand l'arrivée est sous 30 % ; « > 80 % » = vider quand le départ dépasse 80 %
local function levelText(cmp, pct)
    if cmp == "=" then
        return string.format(t("gui_fp_deliver_levelFill"), pct) -- (30/11) attendre au point de chargement d'être à x %
    end
    if cmp == ">" and (pct or 0) <= 0 then
        return t("gui_fp_deliver_tabAll") -- « Vider tout le stock »
    end
    return string.format("%s %d %% : %s", cmp, pct, string.format(t(cmp == ">" and "gui_fp_deliver_levelAbove" or "gui_fp_deliver_levelBelow"), pct))
end

local function prioText(p)
    return t(p == 1 and "gui_fp_deliver_prioHigh" or (p == 3 and "gui_fp_deliver_prioLow" or "gui_fp_deliver_prioNormal"))
end

local function bar(pct)
    local n = math.max(0, math.min(BAR, math.floor(pct * BAR / 100 + 0.5)))
    return string.rep("|", n) .. string.rep("·", BAR - n)
end

-- ------------------------------------------------------------------------------------------------------------
-- Liste
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverTaskGui:getNumberOfItemsInSection(list, section)
    if list == self.settingsList then
        return #self.rows
    end
    return 0
end

function ADDeliverTaskGui:populateCellForItemInSection(list, section, index, cell)
    if list == self.settingsList then
        local row = self.rows[index]
        cell.attributes.listItemText:setText(row.text or "")
        cell.attributes.listItemValue:setText(row.value or "")
        cell.target = self
    end
end

local function add(rows, r)
    rows[#rows + 1] = r
end

-- produits proposés : ceux des niveaux suivis et ceux que prend la remorque attelée
function ADDeliverTaskGui:productChoices()
    local set, out = {}, {}
    local function put(i)
        local d = i ~= nil and g_fillTypeManager:getFillTypeByIndex(i) or nil
        if d ~= nil and d.name ~= nil and not set[d.name] then
            set[d.name] = true
            out[#out + 1] = { name = d.name, title = d.title or d.name }
        end
    end
    for _, e in ipairs(self.levels or {}) do
        if type(e.ft) == "number" then
            put(e.ft)
        elseif e.placeable ~= nil and e.placeable.spec_husbandryFood ~= nil then
            for ft in pairs(e.placeable.spec_husbandryFood.supportedFillTypes or {}) do
                put(ft)
            end
        end
    end
    local trailers = self.vehicle ~= nil and AutoDrive.getAllUnits(self.vehicle) or {}
    for _, tr in pairs(trailers or {}) do
        local spec = tr.spec_fillUnit
        for _, u in ipairs(spec ~= nil and spec.fillUnits or {}) do
            for ft, on in pairs(u.supportedFillTypes or {}) do
                if on then
                    put(ft)
                end
            end
        end
    end
    table.sort(out, function(a, b) return string.lower(a.title) < string.lower(b.title) end)
    return out
end

local function sortedMarkers()
    local markers = {}
    for _, m in pairs(ADGraphManager:getMapMarkers() or {}) do
        if m ~= nil and m.name ~= nil then
            markers[#markers + 1] = m
        end
    end
    table.sort(markers, function(a, b) return string.lower(tostring(a.name)) < string.lower(tostring(b.name)) end)
    return markers
end

function ADDeliverTaskGui:refreshItems()
    self.rows = {}
    local d = self.draft
    local info
    if self.vehicle == nil or d == nil then
        info = "?"
    elseif self.mode == "products" then
        info = t("gui_fp_deliver_pickProduct")
        local tk = d.tasks[self.taskIndex]
        local cur = tk.ft
        -- à droite : stock du produit (au point de départ s'il est choisi, sinon toute la ferme)
        for _, p in ipairs(self:productChoices()) do
            local value = ADDeliverJobs.litres(ADDeliverJobs.stockOf(p.name, tk.load, self.levels))
            if tk.load ~= nil and tk.load ~= "" then
                value = value .. " (" .. tk.load .. ")"
            end
            if p.name == cur then
                value = t("gui_ad_seeder_current") .. " · " .. value
            end
            add(self.rows, { kind = "productPick", name = p.name, text = p.title, value = value })
        end
    elseif self.mode == "trailers" then
        -- Auto (places des remorques, la remorque adaptée à chaque tâche), celle attelée, ou une remorque précise
        info = t("gui_fp_deliver_pickTrailer")
        local sm = self.vehicle.ad.stateModule
        local folder = sm.getFpSwapFolder ~= nil and sm:getFpSwapFolder() or nil
        local chosen = sm.getFpTrailer ~= nil and sm:getFpTrailer() or nil
        local cur = t("gui_ad_seeder_current")
        add(self.rows, { kind = "trailerAuto", text = t("gui_fp_deliver_trailerAuto"), value = folder ~= nil and (cur .. " · " .. folder) or t("gui_fp_deliver_trailerAutoPlaces") })
        local okA, attached = FarmPilotCall(ADTrailerHitch.attachedTrailers, self.vehicle)
        if okA and attached ~= nil and attached[1] ~= nil then -- rien d'attelé : pas de choix « Celle attelée »
            add(self.rows, { kind = "trailerKeep", text = t("gui_fp_deliver_trailerKeep") .. " (" .. ADTrailerHitch.label(attached[1]) .. ")", value = (folder == nil and chosen == nil) and cur or "" })
        end
        local ok, list = FarmPilotCall(ADTrailerHitch.fetchableTrailers, self.vehicle)
        for _, e in ipairs(ok and list or {}) do
            add(self.rows, { kind = "trailerPick", tool = e.tool, text = e.name, value = (folder == nil and chosen == e.tool) and cur or "" })
        end
    elseif self.mode == "levels" then
        info = t("gui_fp_deliver_pickLevel")
        local tk = d.tasks[self.taskIndex]
        for _, cmp in ipairs({ "<", ">" }) do
            for _, p in ipairs(PCTS) do
                add(self.rows, { kind = "levelPick", cmp = cmp, pct = p, text = levelText(cmp, p), value = (tk.cmp == cmp and tk.pct == p) and t("gui_ad_seeder_current") or "" })
            end
        end
    elseif self.mode == "markers" and self.markerFor == "point" then
        -- (30/11) point de chargement d'un silo couloir : Auto (point du réseau le plus proche du silo) ou un marqueur
        -- à ADDeliverSilo.SILO_RANGE m au plus ; distance au silo à droite
        local tk = d.tasks[self.taskIndex]
        local src = ADDeliverSilo.source(tk)
        info = self.warn or string.format(t("gui_fp_deliver_pickPoint"), ADDeliverSilo.SILO_RANGE)
        add(self.rows, { kind = "pointPick", name = "", text = t("gui_fp_deliver_pointAuto"), value = tk.point == "" and t("gui_ad_seeder_current") or "" })
        local near = {}
        for _, m in ipairs(sortedMarkers()) do
            local dm = ADDeliverSilo.markerDistance(m.name, src)
            near[#near + 1] = { m = m, d = dm or math.huge }
        end
        table.sort(near, function(a, b) return a.d < b.d end)
        for _, e in ipairs(near) do
            local value = e.d < math.huge and string.format("%.0f m", e.d) or ""
            if e.d > ADDeliverSilo.SILO_RANGE then
                value = value .. " · " .. t("gui_fp_deliver_pointFar")
            end
            if e.m.name == tk.point then
                value = t("gui_ad_seeder_current") .. " · " .. value
            end
            add(self.rows, { kind = "pointPick", name = e.m.name, dist = e.d, text = e.m.name, value = value })
        end
    elseif self.mode == "markers" then
        info = t(self.markerFor == "wait" and "gui_fp_deliver_pickWait" or (self.markerFor == "queue" and "gui_fp_deliver_pickQueue") or (self.markerFor == "load" and "gui_fp_deliver_pickFrom" or "gui_fp_deliver_pickTo"))
        local cur = self.markerFor == "wait" and d.wait or d.tasks[self.taskIndex][self.markerFor]
        local siloTk = self.markerFor == "load" and ADDeliverSilo.isSiloTask(d.tasks[self.taskIndex])
        add(self.rows, { kind = "markerPick", name = "", text = self.markerFor == "wait" and t("gui_fp_deliver_park") or (self.markerFor == "queue" and t("gui_fp_deliver_queueAuto")) or t("gui_fp_deliver_auto"), value = (cur == "" and not siloTk) and t("gui_ad_seeder_current") or "" })
        -- (30/11) départ : les silos couloirs aussi (vider un silo, DeliverSilo.lua)
        if self.markerFor == "load" and ADTriggerManager ~= nil then
            local tk = d.tasks[self.taskIndex]
            for _, silo in pairs(ADTriggerManager.getBunkerSilos()) do
                local ok, src = FarmPilotCall(ADLoaderJob.siloSource, silo)
                if ok and src ~= nil then
                    local key = ADDeliverSilo.keyOf(src)
                    add(self.rows, { kind = "siloPick", key = key, src = src, text = ADLoaderJob.sourceLabel(src, false), value = (tk.silo == key and t("gui_ad_seeder_current") .. " · " or "") .. t("gui_fp_deliver_siloEmpty") })
                end
            end
        end
        -- départ / arrivée : seulement les marqueurs qui desservent un point (de ce produit si choisi) ; attente : tous
        local served, prices = nil, {}
        if self.markerFor ~= "wait" and self.markerFor ~= "queue" then -- (02/12) attente si occupé : tous les marqueurs
            served = ADDeliverJobs.servedMarkers(self.markerFor, d.tasks[self.taskIndex].ft, self.levels)
            if self.markerFor == "load" and d.tasks[self.taskIndex].cmp == "=" then
                served = nil -- (30/11) « Attendre d'être à x % » : n'importe quel marqueur (attente camions au bord du champ...)
            end
        end
        if self.markerFor == "deliver" then
            prices = ADDeliverJobs.sellPricesPerTon(d.tasks[self.taskIndex].ft) -- prix à la tonne des points de vente
        end
        local n = 0
        for _, m in ipairs(sortedMarkers()) do
            if served == nil or served[m.name] ~= nil or m.name == cur then
                local value = served ~= nil and (served[m.name] or "") or ((m.group ~= nil and m.group ~= "All") and m.group or "")
                if prices[m.name] ~= nil then
                    value = ADDeliverJobs.perTonText(prices[m.name]) .. "  ·  " .. value
                end
                if m.name == cur then
                    value = t("gui_ad_seeder_current") .. (value ~= "" and (" · " .. value) or "")
                end
                add(self.rows, { kind = "markerPick", name = m.name, text = m.name, value = value })
                n = n + 1
            end
        end
        if served ~= nil and n == 0 then
            info = t("gui_fp_deliver_noServed")
        end
    elseif self.mode == "task" then
        local tk = d.tasks[self.taskIndex]
        info = string.format(t("gui_fp_deliver_taskHead"), self.taskIndex)
        if ADDeliverSilo.isSiloTask(tk) then
            -- (30/11) silo couloir : silo, point de chargement, arrivée, produit du silo ; pas de niveau (jusqu'à vide)
            add(self.rows, { kind = "load", text = t("gui_fp_deliver_from"), value = ADDeliverSilo.label(tk) .. "  >" })
            add(self.rows, { kind = "point", text = t("gui_fp_deliver_point"), value = placeText(tk.point, "gui_fp_deliver_pointAuto") .. "  >" })
            add(self.rows, { kind = "queue", text = t("gui_fp_deliver_queue"), value = placeText(tk.queue, "gui_fp_deliver_queueAuto") .. "  >" }) -- (02/12) attente si occupé
            add(self.rows, { kind = "deliver", text = t("gui_fp_deliver_to"), value = placeText(tk.deliver, "gui_fp_deliver_autoTo") .. "  >" })
            add(self.rows, { kind = "info", text = t("gui_fp_deliver_product"), value = ftTitle(tk.ft) })
            add(self.rows, { kind = "info", text = t("gui_fp_deliver_level"), value = t("gui_fp_deliver_siloEmpty") })
        else
        add(self.rows, { kind = "load", text = t("gui_fp_deliver_from"), value = placeText(tk.load, "gui_fp_deliver_autoFrom") .. "  >" })
        add(self.rows, { kind = "deliver", text = t("gui_fp_deliver_to"), value = placeText(tk.deliver, "gui_fp_deliver_autoTo") .. "  >" })
        add(self.rows, { kind = "product", text = t("gui_fp_deliver_product"), value = ftTitle(tk.ft) .. "  >" })
        add(self.rows, { kind = "level", text = t("gui_fp_deliver_level"), value = levelText(tk.cmp, tk.pct) .. "  >" })
        if tk.cmp == "=" then
            add(self.rows, { kind = "queue", text = t("gui_fp_deliver_queue"), value = placeText(tk.queue, "gui_fp_deliver_queueAuto") .. "  >" }) -- (02/12) attente si occupé
        end
        end
        add(self.rows, { kind = "prio", text = t("gui_fp_deliver_prio"), value = prioText(tk.prio) })
    end
    -- (01/12) recherche : seules les lignes dont le nom contient le texte (la ligne Auto reste) ; effacée en changeant de liste
    local listKey = self.mode .. ":" .. tostring(self.markerFor)
    if self.searchFor ~= listKey then
        self.search, self.searchFor = nil, listKey
    end
    local isList = self.mode == "products" or self.mode == "trailers" or self.mode == "markers"
    if isList and self.search ~= nil and self.search ~= "" then
        local kept = {}
        for _, r in ipairs(self.rows) do
            local auto = r.kind == "trailerAuto" or r.kind == "trailerKeep" or ((r.kind == "markerPick" or r.kind == "pointPick") and r.name == "")
            if auto or string.find(string.lower(tostring(r.text or "")), self.search, 1, true) then
                kept[#kept + 1] = r
            end
        end
        self.rows = kept
        info = string.format(t("gui_fp_deliver_searchInfo"), self.searchRaw or self.search, #kept)
    end
    if self.searchButton ~= nil then
        self.searchButton:setVisible(isList)
    end
    self.infoText:setText(info or "")
    if self.changeButton ~= nil then
        self.changeButton:setText(t((self.mode == "products" or self.mode == "levels" or self.mode == "markers") and "gui_ad_seeder_choose" or "gui_ad_autonomous_change"))
    end
    if self.validateButton ~= nil then
        self.validateButton:setDisabled(false)
    end
    self.settingsList:reloadData()
end

-- ------------------------------------------------------------------------------------------------------------
-- Actions
-- ------------------------------------------------------------------------------------------------------------
local function nextIn(list, v)
    for i, x in ipairs(list) do
        if x == v then
            return list[i % #list + 1]
        end
    end
    return list[1]
end

function ADDeliverTaskGui:select(i)
    FarmPilotCall(self.settingsList.setSelectedIndex, self.settingsList, math.max(1, math.min(i, #self.rows)))
end

function ADDeliverTaskGui:act(row)
    if row == nil or self.draft == nil then
        return
    end
    self.message = nil
    self.warn = nil
    local d = self.draft
    local tk = self.taskIndex ~= nil and d.tasks[self.taskIndex] or nil
    local keep = self.settingsList:getSelectedIndexInSection()
    if row.kind == "on" then
        d.on = not d.on
    elseif row.kind == "wait" then
        self.mode, self.markerFor = "markers", "wait"
        keep = 1
    elseif row.kind == "swap" then
        if ADTrailerSwapGui ~= nil then
            local v = self.vehicle
            self:close()
            ADTrailerSwapGui.open(v)
        end
        return
    elseif row.kind == "task" then
        self.mode, self.taskIndex = "task", row.index
        keep = 1
    elseif row.kind == "addTask" then
        d.tasks[#d.tasks + 1] = ADDeliverJobs.newTask()
        self.mode, self.taskIndex = "task", #d.tasks
        keep = 1
    elseif row.kind == "product" then
        self.mode = "products"
        keep = 1
    elseif row.kind == "point" then
        self.mode, self.markerFor = "markers", "point"
        keep = 1
    elseif row.kind == "queue" then
        self.mode, self.markerFor = "markers", "queue"
        keep = 1
    elseif row.kind == "siloPick" and tk ~= nil then
        tk.silo, tk.load, tk.point = row.key, "", ""
        local ftd = row.src.fillType ~= nil and g_fillTypeManager:getFillTypeByIndex(row.src.fillType) or nil
        tk.ft = ftd ~= nil and ftd.name or tk.ft
        self.mode = "task"
        keep = 2
    elseif row.kind == "pointPick" and tk ~= nil then
        if row.name ~= "" and (row.dist or math.huge) > ADDeliverSilo.SILO_RANGE then
            self.warn = string.format(t("gui_fp_deliver_pointTooFar"), row.name, ADDeliverSilo.SILO_RANGE)
        else
            tk.point = row.name
            self.mode = "task"
            keep = 2
        end
    elseif row.kind == "load" or row.kind == "deliver" then
        self.mode, self.markerFor = "markers", row.kind
        keep = 1
    elseif row.kind == "level" and ADDeliverLevelGui ~= nil then
        -- fenêtre « Niveau souhaité » : onglets Livrer / Vider / Vider tout le stock et seuil, voir DeliverLevelGUI.lua
        local v, d, i = self.vehicle, self.draft, self.taskIndex
        self:close()
        ADDeliverLevelGui.open(v, d, i)
        return
    elseif row.kind == "level" then
        self.mode = "levels"
        keep = 1
        for i, x in ipairs({ "<", ">" }) do
            for j, p in ipairs(PCTS) do
                if tk ~= nil and tk.cmp == x and tk.pct == p then
                    keep = (i - 1) * #PCTS + j
                end
            end
        end
    elseif row.kind == "trailerAuto" or row.kind == "trailerKeep" or row.kind == "trailerPick" then
        -- enregistré tout de suite (réglages du tracteur, comme la ligne Remorque du HUD et les places)
        local v = self.vehicle
        local sm = v.ad.stateModule
        ADAutonomousToolEvent.send(v, row.kind == "trailerPick" and row.tool or nil, false, true, false)
        if row.kind == "trailerAuto" then
            if sm.getFpSwapFolder ~= nil and sm:getFpSwapFolder() ~= nil then
                self:back()
            elseif ADTrailerSwapGui ~= nil then
                self:close()
                ADTrailerSwapGui.open(v) -- places à régler
            end
            return
        end
        ADTrailerSwapEvent.send(v, "")
        self:back()
        return
    elseif row.kind == "levelPick" and tk ~= nil then
        tk.cmp, tk.pct = row.cmp, row.pct
        self.mode = "task"
        keep = 4
    elseif row.kind == "cmp" and tk ~= nil then
        tk.cmp = tk.cmp == "<" and ">" or "<"
    elseif row.kind == "pct" and tk ~= nil then
        tk.pct = nextIn(PCTS, tk.pct)
    elseif row.kind == "prio" and tk ~= nil then
        tk.prio = tk.prio % 3 + 1
    elseif row.kind == "delete" and tk ~= nil then
        table.remove(d.tasks, self.taskIndex)
        self:back()
        return
    elseif row.kind == "productPick" and tk ~= nil then
        tk.ft = row.name
        self.mode = "task"
        keep = 3
    elseif row.kind == "markerPick" then
        if self.markerFor == "wait" then
            d.wait = row.name
            self:back()
            return
        elseif tk ~= nil then
            tk[self.markerFor] = row.name
            if self.markerFor == "load" then
                tk.silo, tk.point = "", "" -- (30/11) un marqueur à la place du silo
            end
            self.mode = "task"
            keep = self.markerFor == "load" and 1 or (self.markerFor == "queue" and (ADDeliverSilo.isSiloTask(tk) and 3 or 5)) or (ADDeliverSilo.isSiloTask(tk) and 4 or 2)
        end
    else
        return
    end
    self:refreshItems()
    self:select(keep)
end

-- (01/12) Rechercher : fenêtre de saisie d'AutoDrive (filtre des destinations), sans la modifier. Le texte en cours
-- est mis dans le filtre du véhicule pour l'ouverture ; à la fermeture (OK, Entrée ou Retour), le texte saisi filtre
-- la liste et l'ancien filtre du véhicule est remis. Fermeture vue par l'update du mod (SEARCH_WAIT ms au plus pour
-- l'ouverture).
local SEARCH_WAIT = 2000

function ADDeliverTaskGui:applySearch(text)
    text = tostring(text or "")
    self.searchRaw = text ~= "" and text or nil
    self.search = text ~= "" and string.lower(text) or nil
    self:refreshItems()
    self:select(1)
end

local function searchPoll()
    local s = ADDeliverTaskGui.fpSearch
    if s == nil then
        return
    end
    local G = AutoDrive.gui ~= nil and AutoDrive.gui.ADEnterDestinationFilterGui or nil
    if G ~= nil and G.isOpen then
        s.seen = true
        return
    end
    if not s.seen and (g_time or 0) - s.at < SEARCH_WAIT then
        return
    end
    ADDeliverTaskGui.fpSearch = nil
    local ad = s.vehicle.ad
    local text = ad ~= nil and ad.destinationFilterText or ""
    if ad ~= nil then
        ad.destinationFilterText = s.old
    end
    if s.seen and s.gui.isOpen then
        s.gui:applySearch(text)
    end
end

if addModEventListener ~= nil then
    addModEventListener({ update = function() if ADDeliverTaskGui.fpSearch ~= nil then FarmPilotCall(searchPoll) end end })
end

function ADDeliverTaskGui:onClickSearch()
    local G = AutoDrive.gui ~= nil and AutoDrive.gui.ADEnterDestinationFilterGui or nil
    local v = AutoDrive.getControlledVehicle ~= nil and AutoDrive.getControlledVehicle() or nil
    if G == nil or G.isOpen or ADDeliverTaskGui.fpSearch ~= nil or v == nil or v.ad == nil then
        return
    end
    ADDeliverTaskGui.fpSearch = { gui = self, vehicle = v, old = v.ad.destinationFilterText, at = g_time or 0 }
    v.ad.destinationFilterText = self.searchRaw or ""
    g_gui:showDialog("ADEnterDestinationFilterGui")
end

function ADDeliverTaskGui:onDoubleClick(list, section, index, cell)
    self:act(self.rows[index])
end

function ADDeliverTaskGui:onClickChange()
    if #self.rows == 0 then
        return
    end
    self:act(self.rows[self.settingsList:getSelectedIndexInSection()])
end

-- OK : retour à la fenêtre principale (c'est elle qui enregistre)
function ADDeliverTaskGui:onClickValidate()
    if self.mode == "products" or self.mode == "levels" or (self.mode == "markers" and self.markerFor ~= "wait") then
        self.mode = "task"
        self:refreshItems()
        return
    end
    self:back()
end

function ADDeliverTaskGui:onClickBack(forceBack, usedMenuButton)
    if self.mode == "products" or self.mode == "levels" or (self.mode == "markers" and self.markerFor ~= "wait") then
        self.mode = "task"
        self:refreshItems()
        return false
    end
    self:back()
    return false
end
