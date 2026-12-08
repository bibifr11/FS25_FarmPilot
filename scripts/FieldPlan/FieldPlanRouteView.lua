-- ============================================================================================================
-- FarmPilot : FieldPlanRouteView.lua
-- Plan du champ dessiné au sol : QUI le voit, QUELLE PARTIE, et son interrupteur (18/11/2026).
--
-- Règles appliquées :
-- - le plan au sol (pendant le travail ET l'aperçu) n'est dessiné que pour le véhicule où est assis le joueur
--   (véhicule contrôlé) ; à pied ou dans un autre véhicule : rien. Aperçu de la fenêtre du plan : seulement pour le
--   véhicule de la fenêtre, et seulement si le joueur est dedans ;
-- - un véhicule qui CONDUIT un plan (tâche de travail au champ active) : seul le plan conduit est dessiné (ses
--   points, FieldWorkTaskDraw.lua) ; un aperçu de ce véhicule (fenêtre du plan, fpPlan, fpPlan equipe) n'est PAS
--   dessiné pendant le travail, même s'il est différent ou « pas le plan conduit » ; il revient quand le travail
--   s'arrête. Client multijoueur (la tâche tourne sur le serveur) : véhicule en mode Autonome en marche = au travail ;
-- - par défaut, seulement VIEW_AHEAD m devant et VIEW_BEHIND m derrière, mesurés LE LONG DU PLAN depuis le point
--   courant (pas un cercle) ; aperçu sans travail : autour du point du plan le plus proche du tracteur s'il est à
--   moins de ANCHOR_NEAR m du plan, sinon depuis le point de départ prévu (début du parcours de chaque véhicule) ;
-- - « plan entier » : tout le plan, avec les limites habituelles du dessin des routes (distance d'affichage, au plus
--   FPRouteDraw.MAX_CONNECTIONS points par image, FieldPlanRouteDraw.lua) ;
-- - interrupteur général On/Off et plan entier sauvegardés : réglages FarmPilot propres au joueur (comme « hauteur
--   des lignes » : AutoDrive.settings, isUserSpecific, fichier des joueurs de la partie), défaut = affiché, 30 m / 10 m ;
--   aucune page de réglages : bouton du HUD (clic gauche = affiché / caché, clic droit = plan entier / 30-10 m) et
--   commande console cachée « fpSol [on|off|full] » ;
-- - éteint : aucun appel de dessin (tests faits avant toute lecture du plan) ;
-- - petits PC : fenêtre recalculée seulement quand le tracteur a roulé VIEW_REFRESH_MOVE m ou que le réglage change
--   (sinon mêmes objets) ; découpage du plan (longueurs cumulées) calculé une fois par plan affiché ;
-- - traces privées « [FP-Plan] » (ADTraces) au changement de réglage ; rien dans log.txt.
--
-- Branché par : register.lua (liste des fichiers FieldPlan, après FieldPlanRouteDraw) ; FieldPlanPreview.lua
-- (prepare : véhicule de l'aperçu ; draw : FPRouteDraw.previewShown ; drawState : FPRouteDraw.drawPreview) ;
-- FieldPlanWindow.lua (groundPreview : véhicule de la fenêtre) ; FieldWorkTaskDraw.lua (FPRouteDraw.shownFor,
-- isEnabled, isFullView) ; Hud.lua (FPRouteDraw.addHudButton) ; Hud/HudButton.lua (FPRouteDraw.hudState,
-- FPRouteDraw.onHudClick) ; textures/ad_gui.xml (images input_fpGroundPlan_1..3) ; addModEventListener (fpSol).
-- Testé hors jeu : tools/tests/fieldplan/test_route_view.lua.
-- ============================================================================================================

FPRouteDraw = FPRouteDraw or {}
local R = FPRouteDraw

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
R.VIEW_AHEAD = 30          -- m de plan dessinés devant le point courant (le long du plan)
R.VIEW_BEHIND = 10         -- m derrière
R.ANCHOR_NEAR = 25         -- m : aperçu, tracteur plus près que ça du plan -> fenêtre autour de son point le plus proche
R.VIEW_REFRESH_MOVE = 2    -- m roulés par le tracteur avant de recalculer la fenêtre de l'aperçu
R.SETTING_ON = "fpGroundPlan"         -- réglage joueur : 1 = caché, 2 = affiché
R.SETTING_FULL = "fpGroundPlanFull"   -- réglage joueur : 1 = 30 m / 10 m, 2 = plan entier
R.HUD_ACTION = "input_fpGroundPlan"   -- bouton du HUD (images input_fpGroundPlan_1..3 dans textures/ad_gui.xml)
R.HUD_TOOLTIP = "gui_fpGroundPlan_tooltip"
-- teinte de l'image du bouton : 1 = caché (gris), 2 = 30 m / 10 m (vert), 3 = plan entier (jaune, comme en marche)
R.HUD_TINT = { {0.45, 0.45, 0.45, 1}, {0.48, 0.78, 0.12, 1}, {1, 0.8, 0.1, 1} }
R.HUD_INFO = { "gui_fpGroundPlan_off", "gui_fpGroundPlan_window", "gui_fpGroundPlan_full" }

-- réglages joueur (sauvés avec les autres réglages propres au joueur, comme « hauteur des lignes »)
if AutoDrive ~= nil and AutoDrive.settings ~= nil then
    AutoDrive.settings[R.SETTING_ON] = {
        values = {0, 1}, texts = {"gui_ad_no", "gui_ad_yes"}, default = 2, current = 2,
        text = "gui_fpGroundPlan_tooltip", tooltip = "gui_fpGroundPlan_tooltip", translate = true,
        isVehicleSpecific = true, isUserSpecific = false -- propre à chaque véhicule
    }
    AutoDrive.settings[R.SETTING_FULL] = {
        values = {0, 1}, texts = {"gui_ad_no", "gui_ad_yes"}, default = 1, current = 1,
        text = "gui_fpGroundPlan_tooltip", tooltip = "gui_fpGroundPlan_tooltip", translate = true,
        isVehicleSpecific = true, isUserSpecific = false -- propre à chaque véhicule
    }
end
R.fallback = { [R.SETTING_ON] = 2, [R.SETTING_FULL] = 1 } -- sans réglages FarmPilot (hors jeu)
R.version = 0              -- change à chaque réglage : caches de fenêtre à refaire

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local sqrt, max, min = math.sqrt, math.max, math.min

local function dist(ax, az, bx, bz)
    return sqrt((bx - ax) ^ 2 + (bz - az) ^ 2)
end

local function trace(fmt, ...)
    if ADTraces == nil then
        return
    end
    local ok, s = pcall(string.format, fmt, ...)
    s = "[FP-Plan] " .. (ok and s or tostring(fmt))
    if ADTraces.log ~= nil then
        ADTraces.log("%s", s)
    elseif ADTraces.add ~= nil then
        ADTraces.add(s)
    end
end

local function hasSetting(name)
    return AutoDrive ~= nil and AutoDrive.settings ~= nil and AutoDrive.settings[name] ~= nil
        and AutoDrive.getSettingState ~= nil and AutoDrive.setSettingState ~= nil
end

local function getState(name)
    if hasSetting(name) then
        return AutoDrive.getSettingState(name, R.controlled())
    end
    return R.fallback[name]
end

local function setState(name, st)
    if hasSetting(name) then
        AutoDrive.setSettingState(name, st, R.controlled())
    else
        R.fallback[name] = st
    end
end

-- réglages du joueur envoyés au serveur (client multijoueur) ; partie solo / hôte : écrits à la sauvegarde
local function saveUser()
    if ADUserDataManager ~= nil and ADUserDataManager.sendToServer ~= nil and ADUserDataManager.userSettingNames ~= nil then
        local call = FarmPilotCall or pcall
        call(ADUserDataManager.sendToServer, ADUserDataManager)
    end
end

function R.controlled()
    if AutoDrive ~= nil and AutoDrive.getControlledVehicle ~= nil then
        return AutoDrive.getControlledVehicle()
    end
    return nil
end

function R.vehicleXZ(vehicle)
    local node = vehicle ~= nil and (vehicle.rootNode or (vehicle.components ~= nil and vehicle.components[1] ~= nil and vehicle.components[1].node)) or nil
    if node == nil or getWorldTranslation == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(node)
    return x, z
end

-- ------------------------------------------------------------------------------------------------------------
-- Interrupteur (On/Off général, plan entier)
-- ------------------------------------------------------------------------------------------------------------
function R.isEnabled()
    return getState(R.SETTING_ON) ~= 1
end

function R.isFullView()
    return getState(R.SETTING_FULL) == 2
end

-- 1 = caché, 2 = 30 m / 10 m, 3 = plan entier
function R.viewState()
    if not R.isEnabled() then
        return 1
    end
    return R.isFullView() and 3 or 2
end

function R.stateText()
    local st = R.viewState()
    return st == 1 and "caché" or (st == 3 and "plan entier" or string.format("%d m devant / %d m derrière", R.VIEW_AHEAD, R.VIEW_BEHIND))
end

function R.setEnabled(on)
    on = on == true
    if R.isEnabled() ~= on then
        setState(R.SETTING_ON, on and 2 or 1)
        R.version = R.version + 1
        saveUser()
        local v = R.controlled()
        trace("plan au sol %s (%s)", R.stateText(), v ~= nil and v.getName ~= nil and tostring(v:getName()) or "sans véhicule")
    end
    return R.isEnabled()
end

function R.toggle()
    return R.setEnabled(not R.isEnabled())
end

-- plan entier (true) ou 30 m / 10 m (false) ; plan entier demandé alors que caché : affiché aussi
function R.setFullView(full)
    full = full == true
    local changed = false
    if R.isFullView() ~= full then
        setState(R.SETTING_FULL, full and 2 or 1)
        changed = true
    end
    if full and not R.isEnabled() then
        setState(R.SETTING_ON, 2)
        changed = true
    end
    if changed then
        R.version = R.version + 1
        saveUser()
        trace("plan au sol %s", R.stateText())
    end
    return R.isFullView()
end

function R.toggleFullView()
    return R.setFullView(not R.isFullView())
end

-- plan au sol dessiné pour ce véhicule ? (allumé ET véhicule où est assis le joueur)
function R.shownFor(vehicle)
    return vehicle ~= nil and R.isEnabled() and R.controlled() == vehicle
end

-- ce véhicule conduit-il un plan ? (tâche de travail au champ active ; client : mode Autonome en marche)
function R.isWorking(vehicle)
    if vehicle == nil then
        return false
    end
    if FieldWorkTaskDraw ~= nil and FieldWorkTaskDraw.isWorking ~= nil and FieldWorkTaskDraw.isWorking(vehicle) then
        return true
    end
    if g_server == nil and g_client ~= nil and AutoDrive ~= nil and AutoDrive.MODE_AUTONOMOUS ~= nil then
        local sm = vehicle.ad ~= nil and vehicle.ad.stateModule or nil
        return sm ~= nil and sm.isActive ~= nil and sm:isActive() and sm:getMode() == AutoDrive.MODE_AUTONOMOUS
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Aperçu : à qui il est, s'il est dessiné
-- ------------------------------------------------------------------------------------------------------------
-- véhicule d'un aperçu qui n'en dit pas : celui de l'aperçu affiché pour la même clé, sinon le véhicule conduit
function R.previewVehicle(state)
    if state.vehicle ~= nil then
        return state.vehicle
    end
    local cur = FPPlanPreview ~= nil and FPPlanPreview.state or nil
    if cur ~= nil and cur ~= state and cur.key == state.key and cur.vehicle ~= nil then
        return cur.vehicle
    end
    return R.controlled()
end

-- aperçu dessiné ? allumé, joueur dans le véhicule de l'aperçu, et ce véhicule ne conduit pas de plan
function R.previewShown(state)
    if state == nil or not R.isEnabled() then
        return false
    end
    local v = state.vehicle
    if v == nil or R.controlled() ~= v then
        return false
    end
    if R.isWorking(v) then
        if not state.fpHiddenTraced then
            state.fpHiddenTraced = true
            trace("aperçu au sol de « %s » non dessiné : le véhicule conduit son plan (seul le plan conduit est dessiné)", tostring(state.key))
        end
        return false
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Fenêtre le long du plan (PUR CALCUL, testable hors jeu)
-- ------------------------------------------------------------------------------------------------------------
-- longueurs cumulées par parcours continu (une fois par plan affiché) : cum[i] = longueur jusqu'au bout de la
-- liaison i depuis le début de son parcours, head[i] / tail[head] = première / dernière liaison du parcours
function R.pathInfo(route)
    if route.path ~= nil then
        return route.path
    end
    local conns = route.conns
    local cum, len, head, tail = {}, {}, {}, {}
    local s, acc = 1, 0
    for i, c in ipairs(conns) do
        if i == 1 or conns[i - 1].b ~= c.a then
            s, acc = i, 0
        end
        local l = dist(c.a.x, c.a.z, c.b.x, c.b.z)
        acc = acc + l
        cum[i], len[i], head[i] = acc, l, s
        tail[s] = i
    end
    route.path = { cum = cum, len = len, head = head, tail = tail }
    return route.path
end

-- point du plan le plus proche de (x, z) à moins de near m -> index de liaison, part (0..1), distance ; sinon nil
function R.nearest(route, x, z, near)
    local conns = route.conns
    local best, bestT, bestD = nil, 0, near
    for _, ch in ipairs(route.chunks or {}) do
        if dist(ch.cx, ch.cz, x, z) - ch.r < bestD then
            for i = ch.from, ch.to do
                local c = conns[i]
                local ax, az = c.a.x, c.a.z
                local dx, dz = c.b.x - ax, c.b.z - az
                local l2 = dx * dx + dz * dz
                local t = 0
                if l2 > 1e-9 then
                    t = max(0, min(1, ((x - ax) * dx + (z - az) * dz) / l2))
                end
                local d = dist(ax + dx * t, az + dz * t, x, z)
                if d < bestD then
                    best, bestT, bestD = i, t, d
                end
            end
        end
    end
    if best == nil then
        return nil
    end
    return best, bestT, bestD
end

-- morceau [f0, f1] (0..1) de la liaison c : nouvelle liaison (mêmes style et couleur), nœuds interpolés
local function piece(c, f0, f1)
    if f0 <= 1e-9 and f1 >= 1 - 1e-9 then
        return c
    end
    local a, b = c.a, c.b
    local function at(f)
        return { x = a.x + (b.x - a.x) * f, y = (a.y or 0) + ((b.y or 0) - (a.y or 0)) * f, z = a.z + (b.z - a.z) * f }
    end
    return { a = at(f0), b = at(f1), style = c.style, rgb = c.rgb, arrow = c.arrow }
end

-- liaisons du parcours de la liaison k comprises entre s0 - behind et s0 + ahead (s0 = position le long du
-- parcours), bouts coupés à la distance exacte ; ajoutées à out
function R.span(route, k, s0, ahead, behind, out)
    local P = R.pathInfo(route)
    local conns, cum, len = route.conns, P.cum, P.len
    local h = P.head[k]
    local lo, hi = s0 - behind, s0 + ahead
    local i = k
    while i > h and cum[i] - len[i] > lo do
        i = i - 1
    end
    local last = P.tail[h]
    while i <= last do
        local e = cum[i]
        local s = e - len[i]
        if s >= hi then
            break
        end
        if e > lo and len[i] > 1e-9 then
            out[#out + 1] = piece(conns[i], max(0, (lo - s) / len[i]), min(1, (hi - s) / len[i]))
        end
        i = i + 1
    end
    return out
end

-- fenêtre de l'aperçu : autour du point le plus proche de (x, z) s'il est à moins de ANCHOR_NEAR m, sinon depuis le
-- début du parcours de chaque véhicule -> liaisons, mode ("tracteur" | "départ")
function R.window(route, x, z, ahead, behind)
    ahead, behind = ahead or R.VIEW_AHEAD, behind or R.VIEW_BEHIND
    local out = {}
    if route == nil or #route.conns == 0 then
        return out, "vide"
    end
    local P = R.pathInfo(route)
    if x ~= nil then
        local k, t = R.nearest(route, x, z, R.ANCHOR_NEAR)
        if k ~= nil then
            local s0 = P.cum[k] - P.len[k] * (1 - t)
            return R.span(route, k, s0, ahead, behind, out), "tracteur"
        end
    end
    local starts = route.starts
    if starts == nil or #starts == 0 then
        starts = { 1 }
    end
    for _, k in ipairs(starts) do
        if route.conns[k] ~= nil then
            R.span(route, k, 0, ahead, 0, out)
        end
    end
    return out, "départ"
end

-- numéros de ligne à montrer avec la fenêtre : ceux posés sur un bout de liaison de la fenêtre, et les textes
-- d'avertissement de l'aperçu (post, FieldPlanShown.lua)
function R.windowLabels(route, items)
    local list = {}
    for _, l in ipairs(route.labels or {}) do
        local keep = l.post == true
        if not keep then
            for _, c in ipairs(items) do
                if dist(c.a.x, c.a.z, l.x, l.z) < 0.5 or dist(c.b.x, c.b.z, l.x, l.z) < 0.5 then
                    keep = true
                    break
                end
            end
        end
        if keep then
            list[#list + 1] = l
        end
    end
    return list
end

-- ------------------------------------------------------------------------------------------------------------
-- Dessin de l'aperçu (appelé par FieldPlanPreview.drawState, après FPRouteDraw.previewShown)
-- ------------------------------------------------------------------------------------------------------------
function R.drawPreview(state, cx, cz)
    local route = state.route
    if route == nil then
        return 0
    end
    local view = state.view or {}
    state.view = view
    if R.isFullView() then
        return R.draw(route, view, cx, cz)
    end
    local vx, vz = R.vehicleXZ(state.vehicle)
    local win = view.win
    if win == nil or win.version ~= R.version or (vx ~= nil and (win.x == nil or dist(win.x, win.z, vx, vz) >= R.VIEW_REFRESH_MOVE)) then
        local items, mode = R.window(route, vx, vz)
        win = { items = items, labels = R.windowLabels(route, items), x = vx, z = vz, version = R.version, mode = mode }
        if view.win == nil or view.win.mode ~= mode then
            trace("aperçu au sol de « %s » : %d m devant / %d m derrière (%s), %d point(s)", tostring(state.key), R.VIEW_AHEAD,
                R.VIEW_BEHIND, mode == "tracteur" and "autour du tracteur" or "depuis le départ prévu", #items)
        end
        view.win = win
    end
    return R.drawList(route, win.items, cx, cz, win.labels)
end

-- ------------------------------------------------------------------------------------------------------------
-- Bouton du HUD (même icône : clic gauche = affiché / caché, clic droit = plan entier / 30 m - 10 m)
-- ------------------------------------------------------------------------------------------------------------
-- place : 2e ligne de la barre de boutons, côté roue dentée des réglages ; case 4 (la 5e est Courseplay /
-- Parcours Autonome), ou case 5 (case vide) quand les réglages sont dans le HUD
function R.addHudButton(hud)
    if ADHudButton == nil or hud == nil or hud.hudElements == nil then
        return nil
    end
    local settingsInHud = AutoDrive.getSetting ~= nil and AutoDrive.getSetting("addSettingsToHUD") or false
    local col = (settingsInHud and 5 or 4) + (hud.buttonCollOffset or 0)
    local posX = hud.posX + col * hud.borderX + (col - 1) * hud.buttonWidth
    local posY = hud.posY + 2 * hud.borderY + 1 * hud.buttonHeight
    local b = ADHudButton:new(posX, posY, hud.buttonWidth, hud.buttonHeight, R.HUD_ACTION, nil, nil, nil, nil, nil, nil, nil, R.HUD_TOOLTIP, R.viewState(), true)
    table.insert(hud.hudElements, b)
    return b
end

-- état du bouton (image teintée selon l'état) ; caché en mode éditeur quand les boutons de l'éditeur prennent la case
function R.hudState(button, vehicle)
    local st = R.viewState()
    local editorOverlap = AutoDrive.isEditorModeEnabled ~= nil and AutoDrive.isEditorModeEnabled()
        and not (AutoDrive.getSetting("wideHUD") and AutoDrive.getSetting("addSettingsToHUD"))
    button.isVisible = not editorOverlap
    if button.fpTint ~= st and button.ov ~= nil and button.ov.setColor ~= nil then
        local c = R.HUD_TINT[st]
        button.ov:setColor(c[1], c[2], c[3], c[4])
        button.fpTint = st
    end
    return st
end

local function hudInfo(vehicle)
    if vehicle ~= nil and vehicle.ad ~= nil and g_i18n ~= nil then
        vehicle.ad.sToolTipInfo = g_i18n:getText(R.HUD_INFO[R.viewState()])
    end
end

-- clic sur le bouton (même principe que le clic droit de On/Off) : true si pris
function R.onHudClick(vehicle, button, isDown, isUp)
    if button == 1 and isUp then
        R.toggle()
        hudInfo(vehicle)
        return true
    end
    if (button == 2 or button == 3) and isUp then
        R.toggleFullView()
        hudInfo(vehicle)
        return true
    end
    if button > 0 and button < 4 and isDown then
        return true, true
    end
    hudInfo(vehicle)
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Commande console (cachée) : fpSol [on | off | full]
-- ------------------------------------------------------------------------------------------------------------
R.USAGE = "fpSol [on | off | full]"
-- écouteur à part : FPRouteDraw.draw est la fonction de dessin d'un plan, pas l'événement « draw » du jeu
R.listener = {}
function R.listener:consoleCommand(arg1, arg2)
    local a = arg1 ~= nil and string.lower(tostring(arg1)) or ""
    if a == "on" then
        R.setEnabled(true)
    elseif a == "off" then
        R.setEnabled(false)
    elseif a == "full" or a == "entier" then
        local b = arg2 ~= nil and string.lower(tostring(arg2)) or ""
        if b == "on" then
            R.setFullView(true)
        elseif b == "off" then
            R.setFullView(false)
        else
            R.toggleFullView()
        end
    elseif a == "" then
        R.toggle()
    else
        return R.USAGE
    end
    return "fpSol : plan au sol " .. R.stateText()
end

function R.listener:loadMap()
    if addConsoleCommand ~= nil then
        addConsoleCommand("fpSol", "FarmPilot : plan au sol (fpSol [on|off|full])", "consoleCommand", R.listener)
    end
end

function R.listener:deleteMap()
    if removeConsoleCommand ~= nil then
        removeConsoleCommand("fpSol")
    end
end

if addModEventListener ~= nil then
    addModEventListener(R.listener)
end
