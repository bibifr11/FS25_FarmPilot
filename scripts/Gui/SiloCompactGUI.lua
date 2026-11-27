-- ============================================================================================================
-- FarmPilot : SiloCompactGUI.lua
-- Fenêtre « Tassage du silo » (16/11) : roue dentée du HUD en mode « Tassage » (Hud/HudSilo.lua), tracteur sans benne
-- (lame ou rouleau acceptés).
--
-- Même forme que la fenêtre de la presse. (21/11) Chaque réglage est une ligne à flèches < valeur > (MultiTextOption,
-- même composant que la fenêtre « Plan du champ ») : flèche gauche = valeur précédente (ou plus bas), flèche droite
-- = suivante (ou plus haut) ; touches gauche / droite du clavier et de la manette sur la ligne choisie ; largeur et
-- hauteur de la lame bornées (pas de retour au début). Plus de bouton « Changer » ni de liste des marqueurs. Lignes :
-- - Silo (tous les silos de la carte, celui choisi dans le HUD d'abord) : numéro, à fond / traversant, taille,
--   distance ;
-- - Tassage : % du silo (affichage) ;
-- - Entrée dans le silo : marche avant / marche arrière ;
-- - Largeur de travail : Auto (largeur de travail des outils ; (1.1.9.4) avec l'outil qui la donne) / 2 à 6 m ;
-- - (21/11) Vitesse de tassage : 4 à 15 km/h (8 par défaut), bornée ;
-- - (1.1.9.4) Outils : outils de silo attelés, « MSS 3700 (lame) · Stego 650WR (tasse) » ;
-- - Travail de la lame : auto / pousser contre le fond / tasser sans pousser (lame attelée ; (1.1.9.4) sans lame la
--   ligne est cachée et les suivantes remontent) ;
-- - Hauteur de la lame : 0 à 0,5 m (lame attelée et pas « tasser sans pousser », sinon « - » grisé ; cachée sans lame) ;
-- - Attente quand une benne arrive : sur le côté de l'entrée / un marqueur proche du silo (le plus proche d'abord) ;
-- - À 100 % de tassage : continuer / s'arrêter (le message « bâchage possible » s'affiche dans les deux cas).
-- Boutons : Démarrer / Arrêter, Retour. Les réglages partent au serveur à la fermeture,
-- à Démarrer et à Arrêter (SiloCompactEvent.lua).
--
-- Branché par une ligne chacune : Gui.lua (ADSiloCompactGui.load, gui/siloCompactGUI.xml) et la roue dentée
-- (SiloCompactorTask.lua : ADSiloJob.onGear).
-- ============================================================================================================

ADSiloCompactGui = {}
ADSiloCompactGui.context = nil -- { vehicle }
ADSiloCompactGui.SILO_RANGE = nil -- tous les silos de la carte (départ de n'importe où)

local ADSiloCompactGui_mt = Class(ADSiloCompactGui, DialogElement)

function ADSiloCompactGui.load()
    AutoDrive.gui.ADSiloCompactGui = ADSiloCompactGui.new()
    local result = g_gui:loadGui(AutoDrive.directory .. "gui/siloCompactGUI.xml", "ADSiloCompactGui", AutoDrive.gui.ADSiloCompactGui)
    if result == nil then
        AutoDrive.debugMsg(nil, "AutoDrive:loadGUI failed siloCompactGUI")
    end
end

function ADSiloCompactGui.open(vehicle)
    local gui = AutoDrive.gui ~= nil and AutoDrive.gui.ADSiloCompactGui or nil
    if gui ~= nil and not gui.isOpen and vehicle ~= nil and vehicle.ad ~= nil then
        ADSiloCompactGui.context = { vehicle = vehicle }
        g_gui:showDialog("ADSiloCompactGui")
    end
end

function ADSiloCompactGui.new(target)
    local self = DialogElement.new(target, ADSiloCompactGui_mt)
    self.options = {}
    return self
end

local function text(key)
    return g_i18n:getText(key)
end

local function meters(value)
    return string.format("%.2f m", value)
end

function ADSiloCompactGui:onOpen()
    ADSiloCompactGui:superClass().onOpen(self)
    self.message = nil
    self.vehicle = ADSiloCompactGui.context ~= nil and ADSiloCompactGui.context.vehicle or nil
    self.cfg = nil
    self.silos = {}
    self.siloIdx = 1
    if self.vehicle ~= nil then
        local base = ADSiloJob.getCfg(self.vehicle)
        self.cfg = ADSiloJob.textToCfg(ADSiloJob.cfgToText(base)) -- brouillon
        self.silos = ADSiloJob.silosNear(self.vehicle, ADSiloCompactGui.SILO_RANGE)
        -- silo en cours de tassage en premier
        local job = self.vehicle.ad.fpSiloJob
        local current = job ~= nil and ADSiloJob.findSilo(job.x, job.z) or nil
        if current == nil then
            current = ADSiloJob.selectedSilo(self.vehicle) -- silo choisi dans le HUD
        end
        if current == nil then
            local task = self.vehicle.ad.taskModule ~= nil and self.vehicle.ad.taskModule:getActiveTask() or nil
            current = task ~= nil and task.fpSiloCompact and task.silo or nil
        end
        for i, s in ipairs(self.silos) do
            if s.silo == current then
                self.siloIdx = i
            end
        end
    end
    self:refreshItems()
end

function ADSiloCompactGui:onClose()
    self:sendCfg(ADSiloCompactEvent.SAVE)
    ADSiloCompactGui:superClass().onClose(self)
end

function ADSiloCompactGui:selectedSilo()
    local s = self.silos[self.siloIdx]
    return s ~= nil and s.silo or nil, s
end

function ADSiloCompactGui:sendCfg(action)
    if self.vehicle == nil or self.cfg == nil then
        return
    end
    ADSiloJob.setCfg(self.vehicle, self.cfg) -- copie locale (le serveur reçoit la même)
    local x, z = 0, 0
    local silo = self:selectedSilo()
    if silo ~= nil then
        x, z = ADSiloJob.center(silo)
        self.cfg.sx, self.cfg.sz = x, z -- même silo dans la 1re ligne du HUD
    end
    ADSiloCompactEvent.send(self.vehicle, action, ADSiloJob.cfgToText(self.cfg), x, z)
    self.cfg = ADSiloJob.textToCfg(ADSiloJob.cfgToText(self.cfg))
end

-- ------------------------------------------------------------------------------------------------------------
-- Lignes à flèches : { texts, values, state, disabled } par ligne
-- ------------------------------------------------------------------------------------------------------------
ADSiloCompactGui.OPTION_IDS = { silo = "optSilo", dir = "optDir", width = "optWidth", speed = "optSpeed", push = "optPush", blade = "optBlade", wait = "optWait", stop = "optStop" }
ADSiloCompactGui.ROWS = { "silo", "dir", "width", "speed", "push", "blade", "wait", "stop" }

local function indexOfValue(list, value)
    for i, x in ipairs(list) do
        if math.abs(x - (value or 0)) < 0.001 then
            return i
        end
    end
    return 1
end

function ADSiloCompactGui:siloText(entry)
    if entry == nil then
        return text("gui_ad_silo_none")
    end
    local kind = ADSiloCompactor.hasBackWall(entry.silo) and text("gui_ad_silo_typeWall") or text("gui_ad_silo_typeThrough")
    if not ADSiloCompactor.isFilling(entry.silo) then
        kind = kind .. " · " .. text("gui_ad_silo_closed")
    end
    return string.format(text("gui_ad_silo_number"), ADSiloJob.siloNumber(entry.silo)) .. " : " .. string.format(text("gui_ad_silo_desc"), kind, entry.g.length, entry.g.width, entry.dist)
end

local function disabledOption()
    return { texts = { "-" }, values = { false }, state = 1, disabled = true }
end

-- places d'attente : sur le côté de l'entrée, puis les marqueurs de 3 à WAIT_MARKER_RANGE m du silo (le plus proche
-- d'abord) ; le marqueur choisi est toujours dans la liste
function ADSiloCompactGui:waitOption()
    local cfg = self.cfg
    local opt = { texts = { text("gui_ad_silo_waitSide") }, values = { { wait = ADSiloJob.WAIT_SIDE } }, state = 1 }
    local _, entry = self:selectedSilo()
    local markers = {}
    local seen = false
    for _, m in pairs(ADGraphManager:getMapMarkers()) do
        local wp = m ~= nil and m.name ~= nil and ADGraphManager:getWayPointById(m.id) or nil
        if wp ~= nil then
            local d = entry ~= nil and ADSiloCompactor.distanceTo(entry.g, wp.x, wp.z) or 0
            local current = cfg.wait == ADSiloJob.WAIT_MARKER and m.name == cfg.marker
            if current or entry == nil or (d > 3 and d < ADSiloJob.WAIT_MARKER_RANGE) then
                markers[#markers + 1] = { name = m.name, d = d }
                seen = seen or current
            end
        end
    end
    table.sort(markers, function(a, b) return a.d < b.d end)
    if cfg.wait == ADSiloJob.WAIT_MARKER and cfg.marker ~= nil and not seen then
        markers[#markers + 1] = { name = cfg.marker, d = nil } -- marqueur effacé de la carte : gardé tel quel
    end
    for _, e in ipairs(markers) do
        opt.texts[#opt.texts + 1] = e.d ~= nil and string.format("%s (%.0f m)", e.name, e.d) or e.name
        opt.values[#opt.values + 1] = { wait = ADSiloJob.WAIT_MARKER, marker = e.name }
        if cfg.wait == ADSiloJob.WAIT_MARKER and e.name == cfg.marker then
            opt.state = #opt.texts
        end
    end
    return opt
end

-- (1.1.9.4) « Auto (6.5 m, Stego 650WR) » : largeur Auto et l'outil qui la donne (tracteur sans outil de silo)
function ADSiloCompactGui:autoWidthText()
    local w, toolName, src = ADSiloTools.workWidth(self.vehicle, nil)
    local from = toolName or text("gui_ad_silo_fromTractor")
    if src == "nom" then
        from = from .. ", " .. text("gui_ad_silo_fromName")
    end
    return text("gui_ad_silo_auto") .. string.format(" (%.1f m, %s)", w or 0, from)
end

-- (1.1.9.4) ligne « Outils » : « MSS 3700 (lame) · Stego 650WR (tasse) », ou « aucun outil de silo »
function ADSiloCompactGui:toolsLine()
    local parts = {}
    for _, d in ipairs(self.tools or {}) do
        local kind = text(d.kind == "blade" and "gui_ad_silo_kindBlade" or "gui_ad_silo_kindRoller")
        parts[#parts + 1] = string.format("%s (%s)", d.name, kind)
    end
    if #parts == 0 then
        return text("gui_ad_silo_noTools")
    end
    return table.concat(parts, " · ")
end

function ADSiloCompactGui:buildOptions()
    local v, cfg = self.vehicle, self.cfg
    local o = {}
    self.tools = ADSiloTools.describe(v)
    self.hasBlade = false
    for _, d in ipairs(self.tools) do
        self.hasBlade = self.hasBlade or d.kind == "blade"
    end
    -- silo
    if #self.silos > 0 then
        o.silo = { texts = {}, values = {}, state = self.siloIdx }
        for i, e in ipairs(self.silos) do
            o.silo.texts[i] = self:siloText(e)
            o.silo.values[i] = i
        end
    else
        o.silo = { texts = { text("gui_ad_silo_none") }, values = { 1 }, state = 1, disabled = true }
    end
    -- entrée dans le silo
    o.dir = { texts = { text("gui_ad_silo_dirFwd"), text("gui_ad_silo_dirRev") }, values = { ADSiloJob.DIR_FORWARD, ADSiloJob.DIR_REVERSE },
        state = cfg.dir == ADSiloJob.DIR_REVERSE and 2 or 1 }
    -- largeur : Auto (largeur calculée), puis 2 à 6 m ; bornée
    o.width = { texts = {}, values = {}, state = indexOfValue(ADSiloJob.WIDTHS, cfg.width) }
    for i, w in ipairs(ADSiloJob.WIDTHS) do
        o.width.texts[i] = w > 0 and meters(w) or self:autoWidthText()
        o.width.values[i] = w
    end
    -- (21/11) vitesse de tassage : 4 à 15 km/h ; bornée
    o.speed = { texts = {}, values = {}, state = indexOfValue(ADSiloJob.SPEEDS, cfg.speed or ADSiloJob.SPEED_DEFAULT) }
    for i, sp in ipairs(ADSiloJob.SPEEDS) do
        o.speed.texts[i] = string.format("%d km/h", sp)
        o.speed.values[i] = sp
    end
    -- lame : travail et hauteur (lame attelée seulement ; hauteur bornée)
    if self.hasBlade then
        o.push = { texts = { text("gui_ad_silo_pushAuto"), text("gui_ad_silo_pushWall"), text("gui_ad_silo_pushNone") },
            values = { ADSiloJob.PUSH_AUTO, ADSiloJob.PUSH_WALL, ADSiloJob.PUSH_NONE }, state = (cfg.push or 0) + 1 }
        if cfg.push ~= ADSiloJob.PUSH_NONE then
            o.blade = { texts = {}, values = {}, state = indexOfValue(ADSiloJob.BLADES, cfg.blade) }
            for i, b in ipairs(ADSiloJob.BLADES) do
                o.blade.texts[i] = meters(b)
                o.blade.values[i] = b
            end
        else
            o.blade = disabledOption()
        end
    else
        o.push = disabledOption()
        o.blade = disabledOption()
    end
    -- attente, 100 %
    o.wait = self:waitOption()
    o.stop = { texts = { text("gui_ad_silo_fullGo"), text("gui_ad_silo_fullStop") }, values = { false, true }, state = cfg.stop and 2 or 1 }
    self.options = o
end

function ADSiloCompactGui:refreshItems()
    local info
    local v = self.vehicle
    local silo = self:selectedSilo()
    if v == nil or self.cfg == nil then
        info = text("gui_ad_silo_noVehicle")
        self.options = {}
    else
        local running = ADSiloJob.isRunning(v)
        info = string.format(text("gui_ad_silo_head"), tostring(v.ad.stateModule:getName()), running and text("gui_ad_silo_running") or text("gui_ad_silo_stopped"))
        if not ADSiloCompactor.isCompactorCandidate(v) then
            info = info .. "\n" .. text("gui_ad_silo_hasTrailer")
        end
        if self.message ~= nil then
            info = info .. "\n" .. self.message
        end
        self:buildOptions()
    end
    for _, row in ipairs(ADSiloCompactGui.ROWS) do
        local el = self[ADSiloCompactGui.OPTION_IDS[row]]
        local opt = self.options[row] or disabledOption()
        if el ~= nil then
            el:setTexts(opt.texts)
            el:setState(math.max(1, math.min(#opt.texts, opt.state or 1)), false)
            if el.setDisabled ~= nil then
                el:setDisabled(opt.disabled == true)
            end
        end
    end
    if self.toolsText ~= nil then
        self.toolsText:setText(v ~= nil and self.cfg ~= nil and self:toolsLine() or "-")
    end
    self:layoutRows(v ~= nil and self.cfg ~= nil and self.hasBlade)
    if self.compactionText ~= nil then
        self.compactionText:setText(silo ~= nil and string.format("%d %%", ADSiloCompactor.getCompactedPercent(silo)) or "-")
    end
    self.infoText:setText(info or "")
    if self.validateButton ~= nil then
        local running = v ~= nil and ADSiloJob.isRunning(v)
        self.validateButton:setText(text(running and "gui_ad_silo_stop" or "gui_ad_silo_start"))
        self.validateButton:setDisabled(v == nil or (not running and silo == nil))
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (1.1.9.4) Lignes affichées selon les outils attelés : sans lame, « Travail de la lame » et « Hauteur de la lame »
-- sont cachées (avant : « - » grisé) et les lignes suivantes remontent ; le cadre des lignes raccourcit d'autant (les
-- boutons remontent). Places des lignes prises une fois dans le XML (une ligne tous les 46 px).
-- ------------------------------------------------------------------------------------------------------------
ADSiloCompactGui.LAYOUT = {
    { "lblSilo", "optSilo" }, { "lblCompaction", "compactionText" }, { "lblTools", "toolsText" }, { "lblDir", "optDir" },
    { "lblWidth", "optWidth" }, { "lblSpeed", "optSpeed" }, { "lblPush", "optPush", blade = true },
    { "lblBlade", "optBlade", blade = true }, { "lblWait", "optWait" }, { "lblStop", "optStop" },
}

function ADSiloCompactGui:layoutRows(showBlade)
    local rows = ADSiloCompactGui.LAYOUT
    if self.rowSlots == nil then
        local slots = {}
        for i, row in ipairs(rows) do
            local slot = {}
            for k, id in ipairs(row) do
                local el = self[id]
                if el == nil or el.position == nil or el.setPosition == nil then
                    return -- fenêtre d'une autre version : on ne touche à rien
                end
                slot[k] = { el.position[1], el.position[2] }
            end
            slots[i] = slot
        end
        self.rowSlots = slots
        if self.siloPanel ~= nil and self.siloPanel.size ~= nil then
            self.panelSize = { self.siloPanel.size[1], self.siloPanel.size[2] }
        end
    end
    local n = 0
    for _, row in ipairs(rows) do
        local visible = showBlade or not row.blade
        if visible then
            n = n + 1
        end
        for k, id in ipairs(row) do
            local el = self[id]
            el:setVisible(visible)
            if visible then
                local p = self.rowSlots[n][k]
                el:setPosition(p[1], p[2])
            end
        end
    end
    -- (22/11 11h) cadre gardé à sa taille : les boutons restent dans la bande du bas de la fenêtre
    if false and self.panelSize ~= nil and self.siloPanel.setSize ~= nil and n ~= self.panelRows then
        self.panelRows = n
        self.siloPanel:setSize(self.panelSize[1], self.panelSize[2] * n / #rows)
        local parent = self.siloPanel.parent
        if parent ~= nil and parent.invalidateLayout ~= nil then
            parent:invalidateLayout()
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Flèches et boutons
-- ------------------------------------------------------------------------------------------------------------
function ADSiloCompactGui:onClickOption(index, element)
    if self.cfg == nil or element == nil then
        return
    end
    local row = element.name
    for r, id in pairs(ADSiloCompactGui.OPTION_IDS) do
        if self[id] == element then
            row = r
        end
    end
    local opt = self.options[row]
    if opt == nil or opt.disabled then
        return
    end
    local value = opt.values[index]
    if value == nil then
        return
    end
    self.message = nil
    local cfg = self.cfg
    if row == "silo" then
        self.siloIdx = value
    elseif row == "dir" then
        cfg.dir = value
    elseif row == "width" then
        cfg.width = value
    elseif row == "speed" then
        cfg.speed = value
    elseif row == "push" then
        cfg.push = value
    elseif row == "blade" then
        cfg.blade = value
    elseif row == "wait" then
        cfg.wait = value.wait
        if value.wait == ADSiloJob.WAIT_MARKER then
            cfg.marker = value.marker
        end
    elseif row == "stop" then
        cfg.stop = value
    else
        return
    end
    self:refreshItems()
end

function ADSiloCompactGui:onClickValidate()
    if self.vehicle == nil then
        return
    end
    if ADSiloJob.isRunning(self.vehicle) then
        self:sendCfg(ADSiloCompactEvent.STOP)
        self:close()
        return
    end
    local silo = self:selectedSilo()
    local why = ADSiloJob.refusal(self.vehicle, silo)
    if why ~= nil then
        self.message = text(why)
        self:refreshItems()
        return
    end
    self:sendCfg(ADSiloCompactEvent.START)
    self:close()
end

function ADSiloCompactGui:onClickBack(forceBack, usedMenuButton)
    return ADSiloCompactGui:superClass().onClickBack(self, forceBack, usedMenuButton)
end
