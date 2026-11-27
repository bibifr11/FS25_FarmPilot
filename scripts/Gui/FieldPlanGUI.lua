-- ============================================================================================================
-- FarmPilot : FieldPlanGUI.lua
-- Fenêtre « Plan du champ » du mode Autonome : l'affichage (17/11/2026).
--
-- Règles :
-- - Ouverte par la roue dentée de la 1re ligne (Champ) du HUD Autonome (Hud.lua, HudButton.lua :
--   input_fpPlanSettings), comme les autres roues dentées : clic gauche = fenêtre de ce véhicule.
-- - Maquette validée : en-tête « FarmPilot » + « Plan du champ · Champ N · X ha » + croix ; à gauche le champ vu de
--   dessus (FPPlanDraw, case planArea, légende dessous) ; à droite « Réglages » (une ligne à flèches par réglage),
--   « Véhicules » (pastille de couleur, tracteur + outil, largeur), couverture / manque / double ; boutons « Aperçu
--   au sol » et « Enregistrer le plan » ; (19/11) « Recalculer le plan » (FPPlanWindow.rebuild : seul recalcul d'un
--   plan rangé, à la demande du joueur).
-- - La logique est dans FieldPlan/FieldPlanWindow.lua (réglages -> entrée du générateur -> clé, calcul étalé,
--   enregistrement) ; ici : textes des lignes, réponse aux flèches et aux boutons, dessin du champ.
-- - Dessin léger : la scène est refaite seulement quand le plan, la taille de l'écran ou l'état changent ; à chaque
--   image, seulement des rectangles et des traits déjà calculés (une image blanche teintée, hud/pixel_white.dds).
--
-- Branché par une ligne chacune : Gui.lua (ADFieldPlanGui.load, gui/fieldPlanGUI.xml), Hud.lua (roue dentée sur la
-- ligne Champ), HudButton.lua (affichage et clic de la roue dentée), register.lua (chargement de ce fichier).
-- ============================================================================================================

ADFieldPlanGui = {}
ADFieldPlanGui.context = nil -- { vehicle } donné par ADFieldPlanGui.open

local ADFieldPlanGui_mt = Class(ADFieldPlanGui, DialogElement)

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADFieldPlanGui.OPTION_IDS = { tool = "optTool", order = "optOrder", headlands = "optHeadlands", angle = "optAngle", start = "optStart", direction = "optDirection", corners = "optCorners",
    overlap = "optOverlap", outer = "optOuter", straw = "optStraw", startPoint = "optStartPoint" } -- (19/11) + point de départ
ADFieldPlanGui.MAX_VEHICLE_ROWS = 5
ADFieldPlanGui.REF_HEIGHT = 1080 -- pixels de référence de l'interface (épaisseurs, tailles de texte)

-- ------------------------------------------------------------------------------------------------------------
-- Chargement, roue dentée, ouverture
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanGui.load()
    g_gui:loadProfiles(AutoDrive.directory .. "gui/fieldPlanProfiles.xml")
    AutoDrive.gui.ADFieldPlanGui = ADFieldPlanGui.new()
    local result = g_gui:loadGui(AutoDrive.directory .. "gui/fieldPlanGUI.xml", "ADFieldPlanGui", AutoDrive.gui.ADFieldPlanGui)
    if result == nil then
        AutoDrive.debugMsg(nil, "AutoDrive:loadGUI failed fieldPlanGUI")
    end
end

-- roue dentée de la ligne Champ : mode Autonome (lignes Champ / Outil ; moissonneuse : Champ / Barre)
function ADFieldPlanGui.gearShown(vehicle)
    local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    if sm == nil or AutoDrive.MODE_AUTONOMOUS == nil or sm:getMode() ~= AutoDrive.MODE_AUTONOMOUS then
        return false
    end
    local kind = AutoDrive.Hud ~= nil and AutoDrive.Hud.fpRowKind or nil
    return kind == "next" or kind == "harvester"
end

-- (26/11) aucun outil de travail attelé ni choisi sur la ligne Outil : la roue dentée passe en « à régler » et ne
-- s'ouvre pas (le plan dépend de l'outil). Lu à chaque image par le HUD : réponse gardée NEEDS_TOOL_MS par véhicule.
ADFieldPlanGui.NEEDS_TOOL_MS = 1000
-- outil avant pas encore attelé (barre choisie, à aller chercher) : le profil de l'ensemble est plus long à calculer,
-- réponse gardée plus longtemps (un clic sur la roue dentée relit tout de suite)
ADFieldPlanGui.NEEDS_TOOL_FRONT_MS = 5000
function ADFieldPlanGui.needsTool(vehicle)
    if vehicle == nil or vehicle.ad == nil or FPPlanWindow == nil or FPPlanWindow.toolsOf == nil then
        return false
    end
    local now = g_time or 0
    local c = vehicle.ad.fpPlanGearTool
    if c == nil or now - c.at > (c.keep or ADFieldPlanGui.NEEDS_TOOL_MS) or now < c.at then
        local ok, tools = FarmPilotCall(FPPlanWindow.toolsOf, vehicle)
        c = { at = now, none = ok and type(tools) == "table" and #tools == 0 }
        if ok and type(tools) == "table" then
            for _, t in ipairs(tools) do
                if type(t.profile) == "table" and t.profile.frontPending then
                    c.keep = ADFieldPlanGui.NEEDS_TOOL_FRONT_MS
                    break
                end
            end
        end
        vehicle.ad.fpPlanGearTool = c
    end
    return c.none
end

-- clic sur la roue dentée (même forme que celle du semoir, HudButton.lua)
function ADFieldPlanGui.onGear(vehicle, button, isDown, isUp)
    if button == 1 and isUp then
        if vehicle ~= nil and vehicle.ad ~= nil then
            vehicle.ad.fpPlanGearTool = nil -- relu au clic
            vehicle.ad.fpPlanHeader = nil
        end
        if ADFieldPlanGui.needsTool(vehicle) then
            -- pas de fenêtre sans outil : message, l'outil se choisit d'abord sur la ligne Outil
            if AutonomousMode ~= nil and AutonomousMode.message ~= nil and ADMessagesManager ~= nil then
                -- moissonneuse, ensileuse : pas de ligne Outil, la barre se choisit sur la ligne Barre
                local harvester = FPPlanWindow ~= nil and FPPlanWindow.isHarvester ~= nil and FPPlanWindow.isHarvester(vehicle)
                FarmPilotCall(AutonomousMode.message, vehicle, ADMessagesManager.messageTypes.WARN, 8000,
                    harvester and "AD_autonomous_planNeedsHeader" or "AD_autonomous_planNeedsTool")
            end
            return true
        end
        ADFieldPlanGui.open(vehicle)
        return true
    end
    if button > 0 and button < 4 and isDown then
        return true, true
    end
    return false
end

function ADFieldPlanGui.open(vehicle)
    local gui = AutoDrive.gui ~= nil and AutoDrive.gui.ADFieldPlanGui or nil
    if gui ~= nil and not gui.isOpen then
        ADFieldPlanGui.context = { vehicle = vehicle }
        g_gui:showDialog("ADFieldPlanGui")
    end
end

function ADFieldPlanGui.new(target)
    local self = DialogElement.new(target, ADFieldPlanGui_mt)
    self.state = nil
    self.scene = nil
    self.sceneSig = nil
    self.seenVersion = nil
    return self
end

-- fond uni du panneau de droite, peint avant ses enfants (pas de Bitmap : l'atlas du jeu s'afficherait en entier)
-- mêmes couleurs que le fond sombre des fenêtres FarmPilot (gui/guiProfiles.xml, fp_dialogBgTopSmall : bandeau bleu nuit)
ADFieldPlanGui.PANEL_COLOR = { 0.0106, 0.0160, 0.0305, 0.97 } -- (22/11 10h) bleu nuit, un peu plus clair que le corps des fenêtres (DialogTint.lua) : rendu ~29 35 47

function ADFieldPlanGui:hookPanel()
    local panel = self.settingsPanel
    if panel == nil or panel.fpPanelHooked then
        return
    end
    panel.fpPanelHooked = true
    local baseDraw = panel.draw
    panel.draw = function(el, ...)
        local o = ADFieldPlanGui.pixelOverlay()
        if o ~= nil and el.absPosition ~= nil and el.absSize ~= nil then
            local c = ADFieldPlanGui.PANEL_COLOR
            setOverlayColor(o, c[1], c[2], c[3], c[4])
            setOverlayRotation(o, 0, 0, 0)
            renderOverlay(o, el.absPosition[1], el.absPosition[2], el.absSize[1], el.absSize[2])
        end
        return baseDraw(el, ...)
    end
end

function ADFieldPlanGui:onOpen()
    ADFieldPlanGui:superClass().onOpen(self)
    self:hookPanel()
    local c = ADFieldPlanGui.context or {}
    self.scene = nil
    self.seenVersion = nil
    self.state = FPPlanWindow.open(c.vehicle)
    FPPlanWindow.active = self.state
    self:refresh()
end

function ADFieldPlanGui:onClose()
    FPPlanWindow.close(self.state)
    self.state = nil
    self.scene = nil
    ADFieldPlanGui:superClass().onClose(self)
end

-- ------------------------------------------------------------------------------------------------------------
-- Textes de la fenêtre
-- ------------------------------------------------------------------------------------------------------------
local function setText(el, s)
    if el ~= nil and el.setText ~= nil then
        el:setText(s or "")
    end
end

function ADFieldPlanGui:refresh()
    local state = self.state
    if state == nil then
        return
    end
    self.seenVersion = state.version
    self.scene = nil
    setText(self.subtitleText, FPPlanWindow.subtitle(state))
    for _, row in ipairs(FPPlanWindow.ROWS) do
        local el = self[ADFieldPlanGui.OPTION_IDS[row]]
        if el ~= nil then
            local texts = {}
            for i, o in ipairs(FPPlanWindow.options(state, row)) do
                texts[i] = o.text
            end
            if #texts == 0 then
                texts[1] = "-"
            end
            el:setTexts(texts)
            el:setState(FPPlanWindow.indexOf(state, row), false)
            if el.setDisabled ~= nil then
                el:setDisabled(state.ctx == nil)
            end
        end
    end
    local rows = FPPlanWindow.vehicleRows(state)
    self.vehicleColors = {}
    for i = 1, ADFieldPlanGui.MAX_VEHICLE_ROWS do
        local r = rows[i]
        setText(self["vehicleName" .. i], r ~= nil and r.name or "")
        setText(self["vehicleWidth" .. i], r ~= nil and r.width or "")
        self.vehicleColors[i] = r ~= nil and r.color or nil
    end
    setText(self.coverageText, state.phase == "ready" and FPPlanWindow.coverageText(state.plan) or "")
    setText(self.messageText, FPPlanWindow.statusText(state))
    if self.saveButton ~= nil and self.saveButton.setDisabled ~= nil then
        self.saveButton:setDisabled(state.plan == nil)
    end
    if self.previewButton ~= nil and self.previewButton.setDisabled ~= nil then
        self.previewButton:setDisabled(state.plan == nil)
    end
    if self.rebuildButton ~= nil and self.rebuildButton.setDisabled ~= nil then
        self.rebuildButton:setDisabled(state.ctx == nil or state.phase == "calc")
    end
end

function ADFieldPlanGui:update(dt)
    ADFieldPlanGui:superClass().update(self, dt)
    if self.state ~= nil and self.state.version ~= self.seenVersion then
        self:refresh()
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Flèches et boutons
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanGui:onClickOption(index, element)
    if self.state == nil or element == nil then
        return
    end
    local row = element.name
    for r, id in pairs(ADFieldPlanGui.OPTION_IDS) do
        if self[id] == element then
            row = r
        end
    end
    FPPlanWindow.select(self.state, row, index)
    self:refresh()
end

function ADFieldPlanGui:onClickPreview()
    if self.state ~= nil and FPPlanWindow.groundPreview(self.state) then
        self.state.message = "gui_fpPlan_previewOn"
        self:refresh()
    end
end

function ADFieldPlanGui:onClickSave()
    if self.state ~= nil then
        FPPlanWindow.save(self.state)
        self:refresh()
    end
end

-- (19/11) bouton « Recalculer le plan » : générateur actuel + réglages affichés, rangé à la place de l'ancien
function ADFieldPlanGui:onClickRebuild()
    if self.state ~= nil then
        FPPlanWindow.rebuild(self.state)
        self:refresh()
    end
end

function ADFieldPlanGui:onClickBack()
    self:close()
end

-- ------------------------------------------------------------------------------------------------------------
-- Dessin du champ (case planArea) et des pastilles des véhicules
-- ------------------------------------------------------------------------------------------------------------
function ADFieldPlanGui.pixelOverlay()
    if ADFieldPlanGui.pixel == nil then
        local ok, o = FarmPilotCall(createImageOverlay, Utils.getFilename("hud/pixel_white.dds", AutoDrive.directory or g_currentModDirectory))
        ADFieldPlanGui.pixel = (ok and o ~= nil and o ~= 0) and o or false
    end
    local o = ADFieldPlanGui.pixel
    if not o then
        return nil
    end
    if getIsOverlayReady ~= nil then
        local ok, r = FarmPilotCall(getIsOverlayReady, o)
        if ok and not r then
            return nil
        end
    end
    return o
end

function ADFieldPlanGui:buildScene(box)
    local state = self.state
    local texts = {
        entry = FPPlanWindow.text("gui_fpPlan_entry"),
        headlands = FPPlanWindow.text("gui_fpPlan_legendHeadlands"),
        island = FPPlanWindow.text("gui_fpPlan_legendIsland"),
        start = FPPlanWindow.text("gui_fpPlan_legendStart"),
        vehicle = function(n) return FPPlanWindow.text("gui_fpPlan_legendVehicle", tostring(n)) end
    }
    local ids, colors = {}, {}
    for i, v in ipairs(state.settings ~= nil and state.settings.vehicles or {}) do
        ids[i] = v.id
        colors[i] = FPPlanWindow.VEHICLE_COLORS[(i - 1) % #FPPlanWindow.VEHICLE_COLORS + 1]
    end
    local message = nil
    if state.phase ~= "ready" then
        message = FPPlanWindow.statusText(state)
    end
    local ctx = state.ctx
    local ok, scene = FarmPilotCall(FPPlanDraw.build, state.phase == "ready" and state.plan or nil, box, {
        boundary = ctx ~= nil and ctx.boundary or {}, entry = ctx ~= nil and ctx.entry or nil, ids = ids, colors = colors,
        texts = texts, message = message, pick = ADFieldPlanGui.pickOf(state)
    })
    return ok and scene or nil
end

-- repère du point cliqué (ligne Départ « Commencer ici » / « Finir ici »)
function ADFieldPlanGui.pickOf(state)
    local p = state.choices ~= nil and FPPlanWindow.clickedPoint(state.choices) or nil
    if p ~= nil then
        p.kind = state.choices.start == "endHere" and "end" or "start"
    end
    return p
end

-- clic gauche dans la case du dessin : point de départ / de fin (FPPlanWindow.pick)
function ADFieldPlanGui:mouseEvent(posX, posY, isDown, isUp, button, eventUsed)
    if not eventUsed and isDown and button == Input.MOUSE_BUTTON_LEFT and self.state ~= nil and self.state.ctx ~= nil
        and self.sceneBox ~= nil then
        local x, z = FPPlanDraw.toWorld(self.state.ctx.boundary, self.sceneBox, posX, posY)
        if x ~= nil then
            FPPlanWindow.pick(self.state, x, z)
            self:refresh()
            return true
        end
    end
    return ADFieldPlanGui:superClass().mouseEvent(self, posX, posY, isDown, isUp, button, eventUsed)
end

function ADFieldPlanGui:draw(...)
    ADFieldPlanGui:superClass().draw(self, ...)
    local ok, err = FarmPilotCall(self.drawPlan, self)
    if not ok and not self.drawErrorTraced then
        self.drawErrorTraced = true
        FPPlanWindow.trace("fenêtre du plan : dessin impossible (%s)", tostring(err))
    end
end

function ADFieldPlanGui:drawPlan()
    local area = self.planArea
    if self.state == nil or area == nil or area.absPosition == nil or area.absSize == nil then
        return
    end
    local pxH = ADFieldPlanGui.REF_HEIGHT
    local pxW = pxH * (g_screenWidth or 1920) / math.max(1, g_screenHeight or 1080)
    local box = { x = area.absPosition[1], y = area.absPosition[2], w = area.absSize[1], h = area.absSize[2], pxW = pxW, pxH = pxH }
    local sig = string.format("%.4f;%.4f;%.4f;%.4f;%.1f;%s", box.x, box.y, box.w, box.h, pxW, tostring(self.state.version))
    if self.scene == nil or self.sceneSig ~= sig then
        self.scene = self:buildScene(box)
        self.sceneSig = sig
        self.sceneBox = box
    end
    local scene = self.scene
    if scene == nil then
        return
    end
    local pixel = ADFieldPlanGui.pixelOverlay()
    local function rect(x, y, w, h, r, g, b, a)
        if pixel ~= nil then
            setOverlayColor(pixel, r, g, b, a)
            renderOverlay(pixel, x / pxW, y / pxH, w / pxW, h / pxH)
        elseif drawFilledRect ~= nil then
            drawFilledRect(x / pxW, y / pxH, w / pxW, h / pxH, r, g, b, a)
        end
    end
    local bg = scene.bg
    rect(bg[1], bg[2], bg[3], bg[4], bg[5], bg[6], bg[7], bg[8])
    for _, f in ipairs(scene.fills) do
        rect(f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8])
    end
    if pixel ~= nil then
        for _, l in ipairs(scene.lines) do
            local dx, dy = l[3] - l[1], l[4] - l[2]
            local len = math.sqrt(dx * dx + dy * dy)
            if len > 0.1 then
                setOverlayColor(pixel, l[5], l[6], l[7], l[8])
                setOverlayRotation(pixel, math.atan2(dy, dx), 0, 0)
                renderOverlay(pixel, l[1] / pxW, l[2] / pxH, len / pxW, l[9] / pxH)
            end
        end
        setOverlayRotation(pixel, 0, 0, 0)
    end
    for _, t in ipairs(scene.texts) do
        setTextAlignment(t.align == "center" and RenderText.ALIGN_CENTER or RenderText.ALIGN_LEFT)
        setTextBold(t.bold == true)
        setTextColor(t.color[1], t.color[2], t.color[3], t.color[4] or 1)
        renderText(t.x / pxW, t.y / pxH, t.size / pxH, t.text)
    end
    setTextAlignment(RenderText.ALIGN_LEFT)
    setTextBold(false)
    setTextColor(1, 1, 1, 1)
    -- pastilles de couleur devant chaque véhicule
    for i = 1, ADFieldPlanGui.MAX_VEHICLE_ROWS do
        local c = self.vehicleColors ~= nil and self.vehicleColors[i] or nil
        local el = self["vehicleName" .. i]
        if c ~= nil and el ~= nil and el.absPosition ~= nil and el.absSize ~= nil then
            local cx = el.absPosition[1] * pxW - 22
            local cy = (el.absPosition[2] + el.absSize[2] / 2) * pxH
            for k = -8, 8, 2 do
                local half = math.sqrt(math.max(0, 81 - (k + 1) * (k + 1)))
                rect(cx - half, cy + k, 2 * half, 2, c[1], c[2], c[3], 1)
            end
        end
    end
end
