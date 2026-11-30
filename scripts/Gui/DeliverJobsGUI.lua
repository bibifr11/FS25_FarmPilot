-- ============================================================================================================
-- FarmPilot : DeliverJobsGUI.lua
-- Fenêtre principale « Charger et livrer » autonome (roue dentée de la ligne Remorque, mode Chargement et livraison).
--
-- Comme la maquette validée le 23/11 (/farmpilot-charger-livrer/maquette) :
-- - titre « Charger et livrer — <remorque> » ;
-- - « Tâches (de la plus prioritaire à la moins) » : tableau #, Produit, Charger à, Livrer à, Seuil, Prio., ✓ ; une
--   ligne choisie (clic) ; aide du seuil dessous ;
-- - lignes Attente (double clic = choix du marqueur), Remorque (double clic = places des remorques, fenêtre
--   « Échange de bennes »), Vérifier les niveaux ;
-- - « Niveaux suivis » : seulement les points qui servent aux tâches (rien sans tâche), barre de couleur (rouge =
--   sous le seuil d'une tâche « < », orange = au-dessus d'un seuil « > », vert sinon), pourcentage, « → tâche n » ;
-- - boutons Ajouter, Changer, Supprimer, Valider, Retour dans le cadre. Ajouter / Changer / double clic sur une
--   tâche = fenêtre de la tâche (DeliverTaskGUI.lua : point de départ, point d'arrivée, produit, niveau souhaité,
--   priorité), qui revient ici avec le brouillon. Valider envoie au serveur (DeliverJobsEvent.lua) : autonome dès
--   qu'il y a une tâche.
-- Tout (fond compris) est dessiné par le code dans la case contentArea (image blanche teintée hud/pixel_white.dds +
-- textes), comme la fenêtre du plan du champ ; le cadre prend la hauteur de son contenu, centré dans la case.
--
-- Branché par une ligne chacune dans Gui.lua (ADDeliverJobsGui.load) et DeliverJobs.lua (onGear -> open).
-- ============================================================================================================

ADDeliverJobsGui = {}

local ADDeliverJobsGui_mt = Class(ADDeliverJobsGui, DialogElement)

ADDeliverJobsGui.AREA_HEIGHT = 1000 -- hauteur de la case contentArea (gui/deliverJobsProfiles.xml)
ADDeliverJobsGui.MAX_TASKS = 6
ADDeliverJobsGui.MAX_LEVELS = 6

-- couleurs de la maquette (sur 255), passées à l'écran par lin()
local C = {
    bg = { 18, 22, 30 }, head = { 10, 12, 16 }, row1 = { 30, 40, 54 }, row2 = { 22, 28, 38 }, sel = { 60, 90, 40 },
    btn = { 34, 42, 56 }, btnHover = { 48, 60, 80 },
    white = { 240, 240, 240 }, grey = { 170, 175, 185 }, yellow = { 232, 186, 80 }, green = { 110, 160, 40 },
    orange = { 225, 140, 30 }, red = { 200, 70, 60 }, barBg = { 50, 55, 65 }
}

local function lin(c, a)
    return (c[1] / 255) ^ 2.2, (c[2] / 255) ^ 2.2, (c[3] / 255) ^ 2.2, a or 1
end

local function t(key)
    return g_i18n:getText(key)
end

-- ------------------------------------------------------------------------------------------------------------
-- Chargement, ouverture
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverJobsGui.load()
    g_gui:loadProfiles(AutoDrive.directory .. "gui/deliverJobsProfiles.xml")
    AutoDrive.gui.ADDeliverJobsGui = ADDeliverJobsGui.new()
    local result = g_gui:loadGui(AutoDrive.directory .. "gui/deliverJobsGUI.xml", "ADDeliverJobsGui", AutoDrive.gui.ADDeliverJobsGui)
    if result == nil then
        AutoDrive.debugMsg(nil, "AutoDrive:loadGUI failed deliverJobsGUI")
    end
end

-- draft : brouillon rendu par la fenêtre d'une tâche (nil = réglages enregistrés du tracteur)
function ADDeliverJobsGui.open(vehicle, draft)
    local gui = AutoDrive.gui ~= nil and AutoDrive.gui.ADDeliverJobsGui or nil
    if gui ~= nil and not gui.isOpen then
        ADDeliverJobsGui.vehicle = vehicle
        ADDeliverJobsGui.draft = draft
        g_gui:showDialog("ADDeliverJobsGui")
    end
end

function ADDeliverJobsGui.new(target)
    local self = DialogElement.new(target, ADDeliverJobsGui_mt)
    self.selected = nil
    self.hits = {}
    return self
end

function ADDeliverJobsGui:onOpen()
    ADDeliverJobsGui:superClass().onOpen(self)
    self.vehicle = ADDeliverJobsGui.vehicle
    local saved = ADDeliverJobs.config(self.vehicle)
    self.savedText = ADDeliverJobs.encode(saved)
    if ADDeliverJobsGui.draft == nil then
        self.selected, self.focusRow = nil, nil
    end
    self.draft = ADDeliverJobsGui.draft or saved
    ADDeliverJobsGui.draft = nil
    self.message = nil
    if self.selected ~= nil and self.selected > #self.draft.tasks then
        self.selected = #self.draft.tasks > 0 and #self.draft.tasks or nil
    end
    self.levels = ADLevelWatch ~= nil and ADLevelWatch.scan() or {}
    self.levelTimer = 0
    self.lastClick = nil
end

function ADDeliverJobsGui:update(dt)
    ADDeliverJobsGui:superClass().update(self, dt)
    self.levelTimer = (self.levelTimer or 0) + dt
    if self.levelTimer > 5000 and ADLevelWatch ~= nil then -- niveaux « en direct »
        self.levelTimer = 0
        self.levels = ADLevelWatch.scan()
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

local function placeText(name, auto)
    if name == nil or name == "" then
        return t("gui_fp_deliver_auto") .. " (" .. t(auto) .. ")"
    end
    return name
end

local function prioText(p)
    return t(p == 1 and "gui_fp_deliver_prioHigh" or (p == 3 and "gui_fp_deliver_prioLow" or "gui_fp_deliver_prioNormal"))
end

local function trailerName(vehicle)
    local tr
    if ADTrailerHitch ~= nil and ADTrailerHitch.attachedTrailers ~= nil then
        local ok, list = pcall(ADTrailerHitch.attachedTrailers, vehicle)
        tr = ok and list ~= nil and list[1] or nil
    end
    if tr == nil and vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule.getFpTrailer ~= nil then
        tr = vehicle.ad.stateModule:getFpTrailer()
    end
    if tr ~= nil and ADTrailerHitch ~= nil then
        return ADTrailerHitch.label(tr)
    end
    return nil
end

-- ligne Remorque : Auto (places), une remorque précise à atteler, ou celle attelée
local function trailerChoice(vehicle, sm, folder)
    if folder ~= nil then
        return string.format(t("gui_fp_deliver_trailerSwap"), folder)
    end
    local chosen = sm ~= nil and sm.getFpTrailer ~= nil and sm:getFpTrailer() or nil
    if chosen ~= nil and ADTrailerHitch ~= nil then
        return string.format(t("gui_fp_deliver_trailerFetch"), ADTrailerHitch.label(chosen))
    end
    local tn = trailerName(vehicle)
    if tn == nil then
        return t("gui_fp_deliver_trailerNone") -- rien d'attelé ni choisi
    end
    return t("gui_fp_deliver_trailerKeep") .. " (" .. tn .. ")"
end

-- niveaux affichés : seulement ceux des tâches (avec le n° de la tâche et la couleur)
function ADDeliverJobsGui:shownLevels()
    local out, seen = {}, {}
    for i, tk in ipairs(self.draft.tasks) do
        for _, x in ipairs(ADDeliverJobs.levelsOfTask(tk, self.levels)) do
            local e = x.entry
            -- (25/11) un bâtiment à plusieurs stockages : une seule ligne, niveaux additionnés
            local owner = e.placeable or (e.station ~= nil and e.station.owningPlaceable) or e.station
            local key = tostring(owner) .. ":" .. tostring(e.name) .. ":" .. tostring(e.ft) .. ":" .. tostring(e.kind)
            local row = seen[key]
            if row == nil then
                row = { e = e, task = x.hit and i or nil, color = x.hit and (tk.cmp == "<" and C.red or C.orange) or C.green, stations = { [e.station or e] = true } }
                seen[key] = row
                out[#out + 1] = row
            elseif not row.stations[e.station or e] then
                row.stations[e.station or e] = true
                local m = {}
                for k, v in pairs(row.e) do
                    m[k] = v
                end
                m.level = (m.level or 0) + (e.level or 0)
                m.cap = (m.cap or 0) + (e.cap or 0)
                m.pct = m.cap > 0 and math.floor(100 * m.level / m.cap + 0.5) or 0
                row.e = m
                if x.hit and row.task == nil then
                    row.task, row.color = i, tk.cmp == "<" and C.red or C.orange
                end
            end
        end
    end
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- Dessin
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverJobsGui.pixel()
    if ADFieldPlanGui ~= nil and ADFieldPlanGui.pixelOverlay ~= nil then
        return ADFieldPlanGui.pixelOverlay()
    end
    if FPDialogTint ~= nil then
        return FPDialogTint.pixel()
    end
    return nil
end

function ADDeliverJobsGui:draw(...)
    ADDeliverJobsGui:superClass().draw(self, ...)
    local ok, err = pcall(self.drawContent, self)
    if not ok and not self.drawErrorTraced then
        self.drawErrorTraced = true
        print("[FarmPilot Livraison] fenêtre : dessin impossible (" .. tostring(err) .. ")")
    end
end

-- hauteurs (px de la maquette)
local ROW, ROWGAP, SET, PAD = 40, 2, 40, 18

function ADDeliverJobsGui:layoutHeight(nTasks, nLevels)
    local h = PAD + 56 + 14         -- titre
    h = h + 30 + 38                 -- « Tâches » + en-tête
    h = h + math.max(1, math.min(nTasks, ADDeliverJobsGui.MAX_TASKS)) * (ROW + ROWGAP)
    if nTasks > ADDeliverJobsGui.MAX_TASKS then
        h = h + 22
    end
    h = h + 34                      -- aide du seuil
    h = h + 3 * (SET + 4) + 6       -- Attente, Remorque, Vérifier
    h = h + 34                      -- « Niveaux suivis »
    h = h + math.max(1, math.min(nLevels, ADDeliverJobsGui.MAX_LEVELS)) * 32
    if nLevels > ADDeliverJobsGui.MAX_LEVELS then
        h = h + 22
    end
    if self.message ~= nil then
        h = h + 28
    end
    h = h + 14 + 50 + PAD           -- boutons
    return h
end

function ADDeliverJobsGui:drawContent()
    local area = self.contentArea
    if area == nil or area.absPosition == nil or area.absSize == nil or self.draft == nil then
        return
    end
    -- unités de dessin = px de la maquette (case de AREA_HEIGHT px de haut), quelle que soit l'échelle de l'interface
    local pxH = ADDeliverJobsGui.AREA_HEIGHT / math.max(0.01, area.absSize[2])
    local pxW = pxH * (g_screenWidth or 1920) / math.max(1, g_screenHeight or 1080)
    local W = area.absSize[1] * pxW
    local d = self.draft
    local shown = self:shownLevels()
    local H = self:layoutHeight(#d.tasks, #shown)
    local ox = area.absPosition[1] * pxW
    local oy = (area.absPosition[2] + area.absSize[2]) * pxH - math.max(0, (ADDeliverJobsGui.AREA_HEIGHT - H) / 2) -- cadre centré
    local pixel = ADDeliverJobsGui.pixel()
    self.hits = {}
    self.box = { ox = ox, oy = oy, pxW = pxW, pxH = pxH }

    local function rect(x, y, w, h, c, a)
        local r, g, b, al = lin(c, a)
        local X, Y = (ox + x) / pxW, (oy - y - h) / pxH
        if pixel ~= nil then
            setOverlayColor(pixel, r, g, b, al)
            setOverlayRotation(pixel, 0, 0, 0)
            renderOverlay(pixel, X, Y, w / pxW, h / pxH)
        elseif drawFilledRect ~= nil then
            drawFilledRect(X, Y, w / pxW, h / pxH, r, g, b, al)
        end
    end
    local function fit(s, size, maxW)
        s = tostring(s or "")
        if maxW == nil or getTextWidth(size / pxH, s) * pxW <= maxW then
            return s
        end
        while #s > 1 and getTextWidth(size / pxH, s .. "...") * pxW > maxW do
            s = string.sub(s, 1, -2)
            -- pas de coupure au milieu d'un caractère accentué (UTF-8)
            while #s > 1 and string.byte(s, -1) >= 128 and string.byte(s, -1) < 192 do
                s = string.sub(s, 1, -2)
            end
            if #s > 1 and string.byte(s, -1) >= 192 then
                s = string.sub(s, 1, -2)
            end
        end
        return s .. "..."
    end
    local function text(x, y, s, size, c, bold, maxW, align)
        setTextAlignment(align or RenderText.ALIGN_LEFT)
        setTextBold(bold == true)
        setTextColor(lin(c))
        renderText((ox + x) / pxW, (oy - y - size * 0.8) / pxH, size / pxH, fit(s, size, maxW))
    end
    local function hit(x, y, w, h, kind, index)
        self.hits[#self.hits + 1] = { x = x, y = y, w = w, h = h, kind = kind, index = index }
    end

    -- fond du cadre (coins arrondis : 4 px rognés)
    local R = 6
    rect(R, 0, W - 2 * R, H, C.bg, 0.97)
    rect(0, R, R, H - 2 * R, C.bg, 0.97)
    rect(W - R, R, R, H - 2 * R, C.bg, 0.97)

    local L, IW = PAD, W - 2 * PAD -- marge gauche, largeur intérieure
    local y = PAD
    -- titre
    rect(L - 6, y, IW + 12, 56, C.head, 1)
    local tn = trailerName(self.vehicle)
    text(L + 12, y + 14, t("gui_fp_deliver_title") .. (tn ~= nil and (" — " .. tn) or ""), 26, C.white, true, IW - 24)
    y = y + 56 + 14

    -- tâches
    text(L + 10, y, t("gui_fp_deliver_tasksTitle"), 20, C.yellow, true)
    y = y + 30
    local X = { L + 12, L + 58, L + 248, L + 512, L + 790, L + 908, L + 1036 }
    rect(L, y, IW, 36, C.head, 1)
    local cols = { "#", t("gui_fp_deliver_product"), t("gui_fp_deliver_load"), t("gui_fp_deliver_deliver"), t("gui_fp_deliver_threshold"), t("gui_fp_deliver_prioShort") }
    for i, c in ipairs(cols) do
        text(X[i], y + 9, c, 17, C.grey, true)
    end
    y = y + 38
    if #d.tasks == 0 then
        rect(L, y, IW, ROW, C.row1, 1)
        text(L + 12, y + 11, t("gui_fp_deliver_noTask"), 18, C.grey)
        y = y + ROW + ROWGAP
    end
    for i, tk in ipairs(d.tasks) do
        if i > ADDeliverJobsGui.MAX_TASKS then
            break
        end
        local bg = (self.selected == i) and C.sel or (i % 2 == 1 and C.row1 or C.row2)
        rect(L, y, IW, ROW, bg, 1)
        local okT = ADDeliverJobs.taskMissing(tk) == nil
        text(X[1], y + 11, tostring(i), 18, C.white)
        text(X[2], y + 11, ftTitle(tk.ft), 18, okT and C.white or C.grey, false, X[3] - X[2] - 12)
        text(X[3], y + 11, ADDeliverSilo.isSiloTask(tk) and ADDeliverSilo.label(tk) or placeText(tk.load, "gui_fp_deliver_autoStock"), 18, C.white, false, X[4] - X[3] - 12)
        text(X[4], y + 11, placeText(tk.deliver, tk.cmp == "<" and "gui_fp_deliver_autoNeed" or "gui_fp_deliver_autoPrice"), 18, C.white, false, X[5] - X[4] - 12)
        text(X[5], y + 11, ADDeliverSilo.isSiloTask(tk) and t("gui_fp_deliver_siloEmpty") or tk.cmp == "=" and string.format(t("gui_fp_deliver_levelFill"), tk.pct) or (tk.cmp == ">" and tk.pct <= 0) and t("gui_fp_deliver_allShort") or string.format("%s %d %%", tk.cmp, tk.pct), 18, C.white, false, X[6] - X[5] - 8)
        text(X[6], y + 11, prioText(tk.prio), 18, tk.prio == 1 and C.orange or C.white)
        -- ✓ dessiné (la police n'a peut-être pas le caractère) : tâche complète = coche verte, sinon trait gris
        if okT then
            for k = 0, 3 do
                rect(X[7] + k * 1.5, y + 19 + k * 1.5, 3, 3, C.green, 1)
            end
            for k = 0, 7 do
                rect(X[7] + 5 + k * 1.5, y + 22 - k * 1.5, 3, 3, C.green, 1)
            end
        else
            rect(X[7], y + 19, 18, 3, C.grey, 1)
        end
        hit(L, y, IW, ROW, "task", i)
        y = y + ROW + ROWGAP
    end
    if #d.tasks > ADDeliverJobsGui.MAX_TASKS then
        text(L + 12, y + 2, string.format(t("gui_fp_deliver_moreTasks"), #d.tasks - ADDeliverJobsGui.MAX_TASKS), 15, C.grey)
        y = y + 22
    end
    text(L + 12, y + 8, t("gui_fp_deliver_thresholdHelp"), 14, C.grey, false, IW - 24)
    y = y + 34

    -- réglages
    local sm = self.vehicle ~= nil and self.vehicle.ad ~= nil and self.vehicle.ad.stateModule or nil
    local folder = sm ~= nil and sm.getFpSwapFolder ~= nil and sm:getFpSwapFolder() or nil
    local lines = {
        { "wait", t("gui_fp_deliver_wait"), (d.wait ~= "" and d.wait or t("gui_fp_deliver_park")) .. (folder ~= nil and (" — " .. t("gui_fp_deliver_waitDrop")) or "") },
        { "swap", t("gui_fp_deliver_trailer"), trailerChoice(self.vehicle, sm, folder) },
        { "check", t("gui_fp_deliver_check"), t("gui_fp_deliver_every30") }
    }
    for _, l in ipairs(lines) do
        rect(L, y, IW, SET, self.focusRow == l[1] and C.sel or C.row1, 1)
        text(L + 14, y + 10, l[2], 19, C.white)
        text(L + 420, y + 10, l[3], 19, C.white, true, IW - 440)
        if l[1] ~= "check" then
            hit(L, y, IW, SET, l[1])
        end
        y = y + SET + 4
    end
    y = y + 6

    -- niveaux
    text(L + 10, y, t("gui_fp_deliver_levelsLive"), 20, C.yellow, true)
    y = y + 34
    if #shown == 0 then
        text(L + 14, y + 4, t(#d.tasks == 0 and "gui_fp_deliver_noTask" or "gui_fp_deliver_noLevel"), 17, C.grey)
        y = y + 32
    end
    local bx, bw = L + 430, 470
    for i, s in ipairs(shown) do
        if i > ADDeliverJobsGui.MAX_LEVELS then
            text(L + 14, y + 2, string.format(t("gui_fp_deliver_moreLevels"), #shown - ADDeliverJobsGui.MAX_LEVELS), 15, C.grey)
            y = y + 22
            break
        end
        local e = s.e
        local name
        if e.kind == "in" then
            name = string.format("%s : %s %s", e.name, t("gui_fp_deliver_in"), e.ftName)
        else
            name = string.format("%s : %s (%s)", e.name, e.ftName, t("gui_fp_deliver_stock"))
        end
        text(L + 14, y + 4, name, 17, C.white, false, bx - L - 30)
        rect(bx, y + 4, bw, 22, C.barBg, 1)
        rect(bx, y + 4, math.floor(bw * math.max(0, math.min(100, e.pct)) / 100), 22, s.color, 1)
        text(bx + bw + 14, y + 4, string.format("%d %%", e.pct), 17, C.white, true)
        if s.task ~= nil then
            text(bx + bw + 86, y + 4, string.format("→ %s %d", t("gui_fp_deliver_taskWord"), s.task), 16, C.yellow)
        end
        y = y + 32
    end

    -- message (refus de Valider)
    if self.message ~= nil then
        text(L + 14, y + 4, self.message, 16, C.orange, false, IW - 28)
        y = y + 28
    end

    -- boutons, dans le cadre
    y = y + 14
    local btns = {
        { "add", t("gui_fp_deliver_btnAdd"), true },
        { "change", t("gui_fp_deliver_btnChange"), self.selected ~= nil or (self.focusRow ~= nil and self.focusRow ~= "check") },
        { "delete", t("gui_fp_deliver_btnDelete"), self.selected ~= nil },
        { "validate", t("gui_fp_deliver_btnValidate"), true },
        { "back", t("gui_fp_deliver_btnBack"), true }
    }
    local gap = 14
    local bwid = (IW - gap * (#btns - 1)) / #btns
    for i, b in ipairs(btns) do
        local x = L + (i - 1) * (bwid + gap)
        local hover = self.hover ~= nil and self.hover.kind == "btn" and self.hover.index == b[1]
        local col = b[1] == "validate" and C.green or (hover and C.btnHover or C.btn)
        rect(x, y, bwid, 50, col, 1)
        text(x + bwid / 2, y + 14, b[2], 21, b[3] and C.white or C.grey, true, bwid - 12, RenderText.ALIGN_CENTER)
        if b[3] then
            hit(x, y, bwid, 50, "btn", b[1])
        end
    end

    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextBold(false)
    setTextColor(1, 1, 1, 1)
end

-- ------------------------------------------------------------------------------------------------------------
-- Souris : clic = choisir une ligne ; double clic = l'ouvrir ; boutons dessinés
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverJobsGui:hitAt(posX, posY)
    local b = self.box
    if b == nil then
        return nil
    end
    local x, y = posX * b.pxW - b.ox, b.oy - posY * b.pxH
    for _, h in ipairs(self.hits or {}) do
        if x >= h.x and x <= h.x + h.w and y >= h.y and y <= h.y + h.h then
            return h
        end
    end
    return nil
end

function ADDeliverJobsGui:mouseEvent(posX, posY, isDown, isUp, button, eventUsed)
    if not eventUsed then
        self.hover = self:hitAt(posX, posY)
    end
    if not eventUsed and isDown and button == Input.MOUSE_BUTTON_LEFT then
        local h = self:hitAt(posX, posY)
        if h ~= nil then
            local now = g_time or 0
            local double = self.lastClick ~= nil and self.lastClick.kind == h.kind and self.lastClick.index == h.index and now - self.lastClick.time < 400
            self.lastClick = { kind = h.kind, index = h.index, time = now }
            self.message = nil
            if h.kind == "btn" then
                self.lastClick = nil
                local f = ({ add = self.onClickAdd, change = self.onClickChange, delete = self.onClickDelete, validate = self.onClickValidate, back = self.onClickBack })[h.index]
                if f ~= nil then
                    f(self)
                end
            elseif h.kind == "task" then
                self.selected, self.focusRow = h.index, nil
                if double then
                    self:openTask(h.index)
                end
            else
                self.focusRow, self.selected = h.kind, nil
                if double then
                    self:openRow(h.kind)
                end
            end
            return true
        end
    end
    return ADDeliverJobsGui:superClass().mouseEvent(self, posX, posY, isDown, isUp, button, eventUsed)
end

-- ------------------------------------------------------------------------------------------------------------
-- Boutons
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverJobsGui:openTask(i)
    local v, d = self.vehicle, self.draft
    self:close()
    ADDeliverTaskGui.open(v, d, i)
end

function ADDeliverJobsGui:openRow(kind)
    if kind == "wait" then
        local v, d = self.vehicle, self.draft
        self:close()
        ADDeliverTaskGui.open(v, d, "wait")
    elseif kind == "swap" then
        local v, d = self.vehicle, self.draft
        self:close()
        ADDeliverTaskGui.open(v, d, "trailer") -- Auto / celle attelée / une remorque précise
    end
end

function ADDeliverJobsGui:onClickAdd()
    self.draft.tasks[#self.draft.tasks + 1] = ADDeliverJobs.newTask()
    self.selected = #self.draft.tasks
    self:openTask(self.selected)
end

function ADDeliverJobsGui:onClickChange()
    if self.selected ~= nil then
        self:openTask(self.selected)
    elseif self.focusRow ~= nil then
        self:openRow(self.focusRow)
    end
end

function ADDeliverJobsGui:onClickDelete()
    if self.selected ~= nil and self.draft.tasks[self.selected] ~= nil then
        table.remove(self.draft.tasks, self.selected)
        self.selected = #self.draft.tasks > 0 and math.min(self.selected, #self.draft.tasks) or nil
    end
end

-- Valider : tâches sans produit retirées ; autonome dès qu'il reste une tâche
function ADDeliverJobsGui:onClickValidate()
    if self.vehicle == nil or self.draft == nil then
        return
    end
    local kept = {}
    for _, tk in ipairs(self.draft.tasks) do
        if ADDeliverJobs.taskMissing(tk) == nil then
            kept[#kept + 1] = tk
        end
    end
    if #kept == 0 and #self.draft.tasks > 0 then
        self.message = t("gui_fp_deliver_needTask")
        return
    end
    self.draft.tasks = kept
    self.draft.on = #kept > 0
    ADDeliverJobsEvent.send(self.vehicle, ADDeliverJobs.encode(self.draft))
    self:close()
end

function ADDeliverJobsGui:onClickBack()
    self:close()
    return false
end
