-- ============================================================================================================
-- FarmPilot : DeliverLevelGUI.lua
-- Fenêtre « Niveau souhaité » d'une tâche Charger et livrer (ligne Niveau souhaité de DeliverTaskGUI.lua) :
-- - à gauche, 3 onglets : Livrer (« < x % » : livrer quand l'arrivée descend sous x %), Vider (« > x % » : vider
--   quand le départ dépasse x %), Vider tout le stock (« > 0 % » : partir dès qu'il reste du stock au départ) ;
-- - à droite, menu déroulant du seuil (caché pour « Vider tout le stock ») ;
-- - en bas, le résumé du choix, puis OK (garde le choix) et Retour (rien ne change).
-- Les deux reviennent à la fenêtre de la tâche avec le brouillon (c'est Valider de la fenêtre principale qui
-- enregistre). Dessinée par le code dans la case contentArea, comme DeliverJobsGUI.lua.
--
-- Branché par une ligne chacune dans Gui.lua (load), register.lua (source) et DeliverTaskGUI.lua (open).
-- ============================================================================================================

ADDeliverLevelGui = {}

local ADDeliverLevelGui_mt = Class(ADDeliverLevelGui, DialogElement)

ADDeliverLevelGui.AREA_HEIGHT = 640 -- hauteur de la case contentArea (gui/deliverJobsProfiles.xml)
ADDeliverLevelGui.PCTS = { 5, 10, 20, 30, 40, 50, 60, 70, 80, 90, 95 }
ADDeliverLevelGui.FILL_PCTS = { 10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 100 } -- (30/11) onglet « Attendre d'être à »

local C = {
    bg = { 18, 22, 30 }, head = { 10, 12, 16 }, row1 = { 30, 40, 54 }, row2 = { 22, 28, 38 }, sel = { 60, 90, 40 },
    btn = { 34, 42, 56 }, btnHover = { 48, 60, 80 }, white = { 240, 240, 240 }, grey = { 170, 175, 185 },
    yellow = { 232, 186, 80 }, green = { 110, 160, 40 }
}

local function lin(c, a)
    return (c[1] / 255) ^ 2.2, (c[2] / 255) ^ 2.2, (c[3] / 255) ^ 2.2, a or 1
end

local function t(key)
    return g_i18n:getText(key)
end

function ADDeliverLevelGui.load()
    AutoDrive.gui.ADDeliverLevelGui = ADDeliverLevelGui.new()
    local result = g_gui:loadGui(AutoDrive.directory .. "gui/deliverLevelGUI.xml", "ADDeliverLevelGui", AutoDrive.gui.ADDeliverLevelGui)
    if result == nil then
        AutoDrive.debugMsg(nil, "AutoDrive:loadGUI failed deliverLevelGUI")
    end
end

-- draft = brouillon de la fenêtre principale ; index = n° de la tâche
function ADDeliverLevelGui.open(vehicle, draft, index)
    local gui = AutoDrive.gui ~= nil and AutoDrive.gui.ADDeliverLevelGui or nil
    if gui ~= nil and not gui.isOpen then
        ADDeliverLevelGui.vehicle, ADDeliverLevelGui.draft, ADDeliverLevelGui.index = vehicle, draft, index
        g_gui:showDialog("ADDeliverLevelGui")
    end
end

function ADDeliverLevelGui.new(target)
    local self = DialogElement.new(target, ADDeliverLevelGui_mt)
    self.hits = {}
    return self
end

-- onglet d'une tâche : "deliver" (<), "empty" (> x), "all" (> 0)
function ADDeliverLevelGui.tabOf(cmp, pct)
    if cmp == "=" then
        return "fill" -- (30/11) attendre au point de chargement d'être à x %
    end
    if cmp ~= ">" then
        return "deliver"
    end
    return (pct or 0) <= 0 and "all" or "empty"
end

function ADDeliverLevelGui:onOpen()
    ADDeliverLevelGui:superClass().onOpen(self)
    self.vehicle, self.draft, self.index = ADDeliverLevelGui.vehicle, ADDeliverLevelGui.draft, ADDeliverLevelGui.index
    local tk = self.draft ~= nil and self.draft.tasks[self.index] or nil
    self.tab = ADDeliverLevelGui.tabOf(tk ~= nil and tk.cmp or "<", tk ~= nil and tk.pct or 30)
    self.pct = (tk ~= nil and tk.pct ~= nil and tk.pct > 0) and tk.pct or ADDeliverJobs.DEFAULT_PCT
    self.listOpen = false
    self.hover = nil
end

-- résumé du choix
function ADDeliverLevelGui.summary(tab, pct)
    if tab == "all" then
        return t("gui_fp_deliver_sumAll")
    end
    if tab == "fill" then
        return string.format(t("gui_fp_deliver_sumFill"), pct)
    end
    return string.format(t(tab == "empty" and "gui_fp_deliver_sumEmpty" or "gui_fp_deliver_sumDeliver"), pct)
end

function ADDeliverLevelGui:draw(...)
    ADDeliverLevelGui:superClass().draw(self, ...)
    local ok, err = pcall(self.drawContent, self)
    if not ok and not self.drawErrorTraced then
        self.drawErrorTraced = true
        print("[FarmPilot Livraison] fenêtre niveau : dessin impossible (" .. tostring(err) .. ")")
    end
end

function ADDeliverLevelGui:drawContent()
    local area = self.contentArea
    if area == nil or area.absPosition == nil or area.absSize == nil then
        return
    end
    local pxH = ADDeliverLevelGui.AREA_HEIGHT / math.max(0.01, area.absSize[2])
    local pxW = pxH * (g_screenWidth or 1920) / math.max(1, g_screenHeight or 1080)
    local W = area.absSize[1] * pxW
    local H = 540
    local ox = area.absPosition[1] * pxW
    local oy = (area.absPosition[2] + area.absSize[2]) * pxH - (ADDeliverLevelGui.AREA_HEIGHT - H) / 2
    local pixel = ADDeliverJobsGui ~= nil and ADDeliverJobsGui.pixel() or nil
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
    local function text(x, y, s, size, c, bold, align)
        setTextAlignment(align or RenderText.ALIGN_LEFT)
        setTextBold(bold == true)
        setTextColor(lin(c))
        renderText((ox + x) / pxW, (oy - y - size * 0.8) / pxH, size / pxH, tostring(s))
    end
    local function hit(x, y, w, h, kind, value)
        table.insert(self.hits, 1, { x = x, y = y, w = w, h = h, kind = kind, value = value }) -- dernier dessiné = premier touché
    end
    local function hov(kind, value)
        return self.hover ~= nil and self.hover.kind == kind and self.hover.value == value
    end

    local R = 6
    rect(R, 0, W - 2 * R, H, C.bg, 0.97)
    rect(0, R, R, H - 2 * R, C.bg, 0.97)
    rect(W - R, R, R, H - 2 * R, C.bg, 0.97)
    rect(12, 12, W - 24, 48, C.head, 1)
    text(28, 24, string.format(t("gui_fp_deliver_levelTitle"), self.index or 1), 22, C.white, true)
    text(28, 78, t("gui_fp_deliver_whenGo"), 18, C.yellow, true)

    -- onglets
    local tabs = { { "deliver", t("gui_fp_deliver_tabDeliver") }, { "empty", t("gui_fp_deliver_tabEmpty") }, { "all", t("gui_fp_deliver_tabAll") }, { "fill", t("gui_fp_deliver_tabFill") } }
    for i, tb in ipairs(tabs) do
        local y = 112 + (i - 1) * 62
        local on = self.tab == tb[1]
        rect(24, y, 240, 50, on and C.green or (hov("tab", tb[1]) and C.btnHover or C.btn), 1)
        text(24 + 120, y + 14, tb[2], 20, C.white, true, RenderText.ALIGN_CENTER)
        hit(24, y, 240, 50, "tab", tb[1])
    end

    -- menu déroulant du seuil
    if self.tab ~= "all" then
        local dx, dy = 300, 112
        text(dx, dy - 2, t("gui_fp_deliver_threshold"), 17, C.grey)
        rect(dx, dy + 24, 210, 46, hov("drop", 0) and C.btnHover or C.row1, 1)
        text(dx + 16, dy + 36, string.format("%d %%", self.pct), 21, C.white, true)
        text(dx + 190, dy + 36, "v", 21, C.white, true, RenderText.ALIGN_RIGHT)
        hit(dx, dy + 24, 210, 46, "drop", 0)
    end

    -- résumé
    if not self.listOpen then
        text(24, H - 130, t("gui_fp_deliver_summary"), 17, C.grey)
        text(24, H - 104, ADDeliverLevelGui.summary(self.tab, self.pct), 19, C.white, true)
    end

    -- boutons
    local bw = (W - 36) / 2
    for i, b in ipairs({ { "ok", t("gui_fp_deliver_btnOk") }, { "back", t("gui_fp_deliver_btnBack") } }) do
        local x = 12 + (i - 1) * (bw + 12)
        rect(x, H - 66, bw, 50, b[1] == "ok" and C.green or (hov("btn", b[1]) and C.btnHover or C.btn), 1)
        text(x + bw / 2, H - 52, b[2], 21, C.white, true, RenderText.ALIGN_CENTER)
        hit(x, H - 66, bw, 50, "btn", b[1])
    end

    -- liste du menu déroulant, par-dessus le reste
    if self.tab ~= "all" and self.listOpen then
        local dx, ly = 300, 186
        for _, p in ipairs(self.tab == "fill" and ADDeliverLevelGui.FILL_PCTS or ADDeliverLevelGui.PCTS) do
            rect(dx, ly, 210, 26, p == self.pct and C.sel or (hov("pct", p) and C.btnHover or C.row2), 1)
            text(dx + 16, ly + 5, string.format("%d %%", p), 17, C.white)
            hit(dx, ly, 210, 26, "pct", p)
            ly = ly + 26
        end
    end

    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextBold(false)
    setTextColor(1, 1, 1, 1)
end

function ADDeliverLevelGui:hitAt(posX, posY)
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

function ADDeliverLevelGui:mouseEvent(posX, posY, isDown, isUp, button, eventUsed)
    if not eventUsed then
        self.hover = self:hitAt(posX, posY)
    end
    if not eventUsed and isDown and button == Input.MOUSE_BUTTON_LEFT then
        local h = self:hitAt(posX, posY)
        if h ~= nil then
            if h.kind == "tab" then
                self.tab, self.listOpen = h.value, false
            elseif h.kind == "drop" then
                self.listOpen = not self.listOpen
            elseif h.kind == "pct" then
                self.pct, self.listOpen = h.value, false
            elseif h.kind == "btn" and h.value == "ok" then
                self:onClickOk()
            elseif h.kind == "btn" then
                self:onClickBack()
            end
            return true
        elseif self.listOpen then
            self.listOpen = false
            return true
        end
    end
    return ADDeliverLevelGui:superClass().mouseEvent(self, posX, posY, isDown, isUp, button, eventUsed)
end

-- retour à la fenêtre de la tâche (ligne Niveau souhaité choisie)
function ADDeliverLevelGui:backToTask()
    local v, d, i = self.vehicle, self.draft, self.index
    self:close()
    if ADDeliverTaskGui ~= nil then
        ADDeliverTaskGui.open(v, d, i)
    end
end

function ADDeliverLevelGui:onClickOk()
    local tk = self.draft ~= nil and self.draft.tasks[self.index] or nil
    if tk ~= nil then
        if self.tab == "all" then
            tk.cmp, tk.pct = ">", 0
        elseif self.tab == "fill" then
            tk.cmp, tk.pct = "=", self.pct -- (30/11) la benne attend au point de chargement d'être à x % (DeliverSilo.lua)
        else
            tk.cmp, tk.pct = self.tab == "empty" and ">" or "<", self.pct
        end
    end
    self:backToTask()
end

function ADDeliverLevelGui:onClickBack()
    self:backToTask()
    return false
end
