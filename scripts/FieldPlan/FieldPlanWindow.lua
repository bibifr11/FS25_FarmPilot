-- ============================================================================================================
-- FarmPilot : FieldPlanWindow.lua
-- Fenêtre « Plan du champ » (roue dentée du mode Autonome) : la logique, sans l'affichage (17/11/2026).
--
-- Règles appliquées :
-- - Champ = celui du mode Autonome (ADFieldWorkMode.fieldOf : marqueur de la 1re ligne du HUD, sinon le champ sous
--   le véhicule ou le plus proche) ; outil = celui attelé, ou celui choisi sur la ligne « Outil » du HUD (s'il n'est
--   pas attelé). Sans champ ou sans outil de travail : un message dans la fenêtre, aucun calcul.
-- - Réglages (lignes de la fenêtre) : Outil, Ordre (Lignes → fourrières / Fourrières → lignes), Fourrières (n tours),
--   Sens des passes (Auto ou un angle), Départ (près de l'entrée connue de FarmPilot, sinon le coin nord-ouest du
--   générateur : une seule valeur, le générateur part toujours de l'entrée), Chevauchement (m, défaut 0,1). Coins (auto / arrondis / à angle droit).
--   (18/11) Sens des tours (entre Départ et Coins) : Auto (sens retenu par le plan affiché entre parenthèses) /
--   Horaire / Anti-horaire, voir FieldPlanDirection.lua ; mode Autonome sans la fenêtre = Auto.
--   (19/11) Point de départ (en bas) : Premier point / Point le plus proche / Auto ; choix de conduite, pas du
--   calcul : ni dans l'empreinte ni dans la signature, aucun recalcul ; gardé sur le véhicule et avec le plan
--   rangé ; appliqué au bouton Marche (Modes/AutonomousFieldWorkStartPoint.lua).
--   Demi-tour : pas de réglage, le plan le choisit seul selon la place (recul permis). Rien d'autre : seulement ce
--   que le générateur sait déjà faire.
-- - Entrée du générateur = EXACTEMENT celle du mode Autonome (ADFieldWorkMode.makeSettings / makeInput, équipe
--   ADFieldWorkMode.team, clé FPPlanStore.key), puis les réglages de la fenêtre par-dessus ; même clé que le mode
--   Autonome : un plan enregistré ici est repris tel quel à l'arrivée au champ (même champ, mêmes outils, mêmes
--   largeurs). Réglages de la fenêtre gardés avec le plan (settings.fpWindow) : rouverte, elle remontre ce plan.
-- - Calcul ÉTALÉ (FPPlan.newJob, job:step quelques ms par image, ici dans update) ; un plan rangé avec la même
--   signature est repris sans calcul.
-- - (21/11, 1.2.0.1) changer un réglage ou cliquer
--   un point NE CALCULE PLUS : le réglage est noté (state.pending), message « réglages modifiés : Recalculer le plan » ;
--   le plan est calculé et rangé seulement au bouton « Recalculer le plan » (ou « Enregistrer », qui fait alors pareil).
-- - Enregistrer : FPPlanStore.put(clé, plan, réglages) ; refusé si un tracteur travaille ce plan ou s'il est en
--   calcul pour le mode Autonome ; même plan (même empreinte) : le point retenu des tracteurs est gardé, sinon oublié.
-- - (19/11) Plan rangé d'une ancienne version du générateur : montré tel quel avec « plan d'une ancienne version : sera
--   refait » ; rien n'est calculé tant qu'il ne sert pas (refait au départ / à la reprise, ou par Recalculer).
-- - (19/11) Recalculer le plan (bouton) : seul moyen de refaire un plan rangé (jamais de recalcul automatique) ;
--   calcul avec le générateur actuel et les réglages affichés (plan rangé ignoré), puis rangé à la place de l'ancien
--   (même clé), avancement oublié (départ selon « Point de départ ») ; refusé si un tracteur travaille ce plan.
-- - Aperçu au sol : le plan affiché est donné à l'aperçu fpPlan (FPPlanPreview.state, dessin au sol, « fpPlan off »).
-- - Multijoueur : un client ne calcule rien ; il envoie les réglages au serveur (ADFieldPlanWindowEvent), le
--   serveur calcule (même fonction, son propre contexte du véhicule) et renvoie le plan à ce client ; enregistrer =
--   demandé au serveur, qui range le plan et l'envoie à tous les clients (ADFieldPlanEvent).
-- - Rien de calculé à chaque image hors du calcul étalé ; traces privées « [FP-Plan] » (ADTraces.log).
--
-- Branché par : register.lua (liste des fichiers FieldPlan, après FieldPlanTeamPreview) ; Gui/FieldPlanGUI.lua
-- (fenêtre) ; Events/FieldPlanWindowEvent.lua (réseau) ; addModEventListener (update : calcul étalé).
-- ============================================================================================================

FPPlanWindow = { active = nil, remote = {}, nextRequest = 0 }

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPPlanWindow.STEP_MS = 3          -- ms de calcul par image (avec horloge)
FPPlanWindow.STEP_OPS = 3000      -- opérations par image sans horloge
FPPlanWindow.ANGLE_STEP = 5       -- degrés entre deux angles proposés
FPPlanWindow.MAX_HEADLANDS = 6    -- tours de fourrière au plus
FPPlanWindow.OVERLAP_MAX = 1.0    -- m de chevauchement au plus (le générateur borne aussi à 25 % de la largeur)
FPPlanWindow.OUTER_MAX = 0.5      -- (19/11) m de débord du 1er tour au plus (ligne « Débord 1re fourrière »)
FPPlanWindow.OUTER_DEFAULT = 0.2  -- (19/11) m de débord par défaut : la coupe déborde de 20 cm au-delà du bord du champ
-- demi-tour : pas de réglage, le plan le choisit seul selon la place (recul permis) ; coins : réglage gardé
FPPlanWindow.ROWS = { "tool", "order", "headlands", "angle", "start", "direction", "corners", "overlap", "outer", "straw", "startPoint" } -- (18/11) + sens des tours ; (19/11) + point de départ (en bas)
FPPlanWindow.DIRECTIONS = { auto = true, horaire = true, antihoraire = true } -- valeurs de la ligne « Sens des tours »
-- couleur de chaque véhicule (fenêtre, légende, liste) ; dans l'ordre du plan
FPPlanWindow.VEHICLE_COLORS = {
    { 0.29, 0.65, 1.00 }, { 1.00, 0.47, 0.51 }, { 0.47, 0.85, 0.35 }, { 0.80, 0.55, 1.00 }, { 1.00, 0.84, 0.30 }
}

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end
FPPlanWindow.trace = trace

local function call(f, ...)
    if FarmPilotCall ~= nil then
        return FarmPilotCall(f, ...)
    end
    return pcall(f, ...)
end

-- texte traduit (clé seule si la traduction manque, hors jeu)
function FPPlanWindow.text(key, ...)
    local s = key
    if g_i18n ~= nil and g_i18n.getText ~= nil then
        local ok, t = pcall(g_i18n.getText, g_i18n, key)
        if ok and type(t) == "string" and t ~= "" then
            s = t
        end
    end
    if select("#", ...) > 0 then
        local ok, f = pcall(string.format, s, ...)
        if ok then
            s = f
        end
    end
    return s
end
local text = FPPlanWindow.text

-- nombre avec une décimale, séparateur de la langue (« 0,1 » en français)
function FPPlanWindow.decimal(v, digits)
    local s = string.format("%." .. tostring(digits or 1) .. "f", tonumber(v) or 0)
    local sep = g_i18n ~= nil and g_i18n.decimalSeparator or nil
    if type(sep) ~= "string" or sep == "" then
        sep = text("gui_fpPlan_decimal")
        if sep == "gui_fpPlan_decimal" then
            sep = "."
        end
    end
    return (string.gsub(s, "%.", sep))
end
local decimal = FPPlanWindow.decimal

local function clockSec()
    if getTimeSec ~= nil then
        local ok, t = pcall(getTimeSec)
        if ok and type(t) == "number" and t > 0 then
            return t
        end
    end
    if os ~= nil and os.clock ~= nil then
        return os.clock()
    end
    return nil
end

local function hasClock()
    return clockSec() ~= nil
end

local function isClient()
    return g_server == nil and g_client ~= nil
end
FPPlanWindow.isClient = isClient

local function copy(t)
    local c = {}
    for k, v in pairs(t or {}) do
        c[k] = v
    end
    return c
end

-- ------------------------------------------------------------------------------------------------------------
-- Contexte : véhicule, champ, outils
-- ------------------------------------------------------------------------------------------------------------
-- l'outil est-il attelé à ce véhicule (même ensemble) ?
local function attachedTo(tool, vehicle)
    if tool == nil or vehicle == nil then
        return false
    end
    if tool == vehicle then
        return true
    end
    if tool.getRootVehicle ~= nil then
        local ok, root = call(tool.getRootVehicle, tool)
        if ok and root == vehicle then
            return true
        end
    end
    return false
end

-- (26/11) outil avant de la ligne du HUD, pas encore attelé. Moissonneuse ou ensileuse : la barre de sa ligne
-- « Barre », celle choisie, sinon (« auto ») celle que FarmPilot ira chercher pour la culture du champ. Tracteur :
-- l'outil choisi sur la ligne « Outil avant ». nil : aucun. La recherche « auto » parcourt les véhicules de la
-- ferme : gardée HEADER_CACHE_MS ms par machine.
FPPlanWindow.HEADER_CACHE_MS = 3000

function FPPlanWindow.isHarvester(vehicle)
    return vehicle ~= nil and vehicle.spec_combine ~= nil and vehicle.spec_attacherJoints ~= nil
end

function FPPlanWindow.lineFront(vehicle)
    if vehicle == nil or vehicle.ad == nil then
        return nil
    end
    local sm = vehicle.ad.stateModule
    local chosen = sm ~= nil and sm.getFpFrontTool ~= nil and sm:getFpFrontTool() or nil
    if chosen ~= nil and (chosen.isDeleted or chosen.isDeleting) then
        chosen = nil
    end
    if not FPPlanWindow.isHarvester(vehicle) then
        return chosen
    end
    if ADHeaderFlow == nil or ADHeaderFlow.isHeader == nil then
        return nil
    end
    if chosen ~= nil and ADHeaderFlow.isHeader(chosen) then
        return chosen
    end
    if ADHeaderFlow.findHeader == nil then
        return nil
    end
    local now = g_time or 0
    local c = vehicle.ad.fpPlanHeader
    if c == nil or now - c.at > FPPlanWindow.HEADER_CACHE_MS or now < c.at
        or (c.header ~= nil and (c.header.isDeleted or c.header.isDeleting)) then
        local ok, found = call(ADHeaderFlow.findHeader, vehicle)
        c = { at = now, header = ok and type(found) == "table" and found.header or nil }
        vehicle.ad.fpPlanHeader = c
    end
    return c.header
end

-- outils proposés : celui attelé (profil de l'ensemble), puis celui choisi dans le HUD s'il n'est pas attelé
function FPPlanWindow.toolsOf(vehicle)
    local tools = {}
    if FPToolProfile == nil or FPToolProfile.read == nil then
        return tools
    end
    local ok, p = call(FPToolProfile.read, vehicle)
    if ok and type(p) == "table" then
        tools[#tools + 1] = { profile = p, object = vehicle, attached = true }
    end
    local sm = vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    local chosen = sm ~= nil and sm.getFpTool ~= nil and sm:getFpTool() or nil
    if chosen ~= nil and not attachedTo(chosen, vehicle) then
        local okC, pc = call(FPToolProfile.read, chosen)
        if okC and type(pc) == "table" and (#tools == 0 or pc.toolId ~= tools[1].profile.toolId) then
            tools[#tools + 1] = { profile = pc, object = chosen, attached = false }
        end
    end
    -- (26/11) outil avant de la ligne du HUD pas encore attelé (barre d'une moissonneuse ou d'une ensileuse, outil
    -- avant d'un tracteur) : seul s'il n'y a rien d'autre, sinon ajouté à chaque outil déjà retenu
    if FPToolProfile.readWithFront ~= nil then
        local okF, front = call(FPPlanWindow.lineFront, vehicle)
        if okF and front ~= nil and not attachedTo(front, vehicle) then
            if #tools == 0 or FPPlanWindow.isHarvester(vehicle) then
                -- (moissonneuse avec une autre barre attelée : la barre choisie sur la ligne est proposée en plus)
                local sm = vehicle.ad ~= nil and vehicle.ad.stateModule or nil
                local explicit = sm ~= nil and sm.getFpFrontTool ~= nil and sm:getFpFrontTool() == front
                local okP, pf = false, nil
                if #tools == 0 or explicit then
                    okP, pf = call(FPToolProfile.readWithFront, vehicle, front, nil)
                end
                if okP and type(pf) == "table" and (#tools == 0 or pf.toolId ~= tools[1].profile.toolId) then
                    tools[#tools + 1] = { profile = pf, object = front, attached = false }
                end
            else
                for _, t in ipairs(tools) do
                    if t.object ~= front then
                        local okP, pf = call(FPToolProfile.readWithFront, vehicle, front, t)
                        if okP and type(pf) == "table" then
                            t.profile = pf
                        end
                    end
                end
            end
        end
    end
    return tools
end

-- contexte de la fenêtre : nil, clé du message si rien n'est possible
function FPPlanWindow.context(vehicle)
    if vehicle == nil or vehicle.ad == nil then
        return nil, "gui_fpPlan_noVehicle"
    end
    if ADFieldWorkMode == nil or ADFieldWorkMode.fieldOf == nil or ADFieldWorkMode.makeSettings == nil or FPPlanPreview == nil then
        return nil, "gui_fpPlan_noField"
    end
    local okF, field, fieldNum, boundary = call(FPPlanWindow.fieldFor or ADFieldWorkMode.fieldOf, vehicle) -- (18/11) champ de la destination, voir FieldPlanWindowAhead.lua
    if not okF or field == nil or type(boundary) ~= "table" or #boundary < 3 then
        return nil, "gui_fpPlan_noField"
    end
    local tools = FPPlanWindow.toolsOf(vehicle)
    if #tools == 0 then
        return nil, "gui_fpPlan_noTool"
    end
    local entry, entryName = nil, nil
    if FPPlanPreview.findEntry ~= nil then
        local okE, e, n = call(FPPlanPreview.findEntry, vehicle, fieldNum, boundary)
        if okE then
            entry, entryName = e, n
        end
    end
    local area = 0
    if FPPlanGeometry ~= nil and FPPlanGeometry.area ~= nil then
        local okA, a = call(FPPlanGeometry.area, boundary)
        area = okA and tonumber(a) or 0
    end
    return {
        vehicle = vehicle, field = field, fieldNum = fieldNum, fieldId = tostring(fieldNum), boundary = boundary,
        entry = entry, entryName = entryName, tools = tools, area = area
    }
end

-- véhicules du plan pour l'outil n° toolIndex : l'équipe du mode Autonome (outil attelé), sinon ce véhicule seul
function FPPlanWindow.slots(ctx, toolIndex)
    local t = ctx.tools[toolIndex] or ctx.tools[1]
    local p = t.profile
    if t.attached and ADFieldWorkMode.team ~= nil then
        local ok, slots = call(ADFieldWorkMode.team, ctx.vehicle, p, ctx.fieldNum)
        if ok and type(slots) == "table" and #slots > 0 then
            return slots
        end
    end
    local tool = tostring(p.toolId or "outil")
    local uid = ADFieldWorkMode.uidOf ~= nil and ADFieldWorkMode.uidOf(ctx.vehicle) or "?"
    return { { vehicle = ctx.vehicle, profile = p, uid = uid, tool = tool, id = tool } }
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages de la fenêtre -> réglages et entrée du générateur
-- ------------------------------------------------------------------------------------------------------------
-- réglages de base (mode Autonome) pour cet outil : clé, settings, slots
function FPPlanWindow.baseSettings(ctx, toolIndex)
    local slots = FPPlanWindow.slots(ctx, toolIndex)
    local rawTools = {}
    for i, s in ipairs(slots) do
        rawTools[i] = s.tool or tostring(s.profile.toolId or "outil")
    end
    local key = FPPlanStore.key(ctx.fieldId, rawTools)
    local settings = ADFieldWorkMode.makeSettings(ctx.fieldNum, slots, ctx.entry)
    return key, settings, slots
end

-- réglages par défaut de la fenêtre = ceux du mode Autonome
function FPPlanWindow.defaultChoices(ctx, toolIndex)
    local _, s = FPPlanWindow.baseSettings(ctx, toolIndex)
    local reverse = true
    return {
        tool = toolIndex, orderV = 2, headlandFirst = s.headlandFirst == true, headlandCount = math.floor(tonumber(s.headlandCount) or 2),
        angle = s.angle, start = ctx.entry ~= nil and "entry" or "corner", reverse = reverse,
        corners = s.cornerStyle or "auto", overlap = tonumber(s.overlap) or 0.1, direction = "auto",
        outer = FPPlanWindow.OUTER_DEFAULT, -- (19/11) débord du 1er tour
        startPoint = ADFieldWorkMode.startPointFor ~= nil and ADFieldWorkMode.startPointFor(ctx.vehicle, nil) or "auto",
        straw = ADFieldWorkMode.strawFor ~= nil and ADFieldWorkMode.strawFor(ctx.vehicle, nil) or "andain" -- (26/11) paille : andain ou broyeur
    }
end

function FPPlanWindow.choicesText(c)
    return string.format("outil=%s;ordre=%s;tours=%s;angle=%s;depart=%s;recul=%s;coins=%s;chevauchement=%s;sens=%s;debord=%s", tostring(c.tool),
        c.headlandFirst and "fourrieres" or "lignes", tostring(c.headlandCount), c.angle ~= nil and string.format("%.0f", c.angle) or "auto",
        FPPlanWindow.startText(c), tostring(c.reverse), tostring(c.corners), string.format("%.1f", tonumber(c.overlap) or 0),
        FPPlanWindow.directionOf(c), string.format("%.1f", FPPlanWindow.outerOf(c)))
end

-- (19/11) ligne « Débord 1re fourrière » : m (0 .. OUTER_MAX, pas de 0,1), 0,2 si absent
function FPPlanWindow.outerOf(c)
    local v = c ~= nil and tonumber(c.outer) or nil
    if v == nil then
        return FPPlanWindow.OUTER_DEFAULT
    end
    return math.max(0, math.min(FPPlanWindow.OUTER_MAX, math.floor(v * 10 + 0.5) / 10))
end

-- (18/11) ligne « Sens des tours » : "auto" | "horaire" | "antihoraire" (Auto si absent ou inconnu)
function FPPlanWindow.directionOf(c)
    local d = c ~= nil and c.direction or nil
    if type(d) == "string" and FPPlanWindow.DIRECTIONS[d] then
        return d
    end
    return "auto"
end

-- ligne Départ : « entry » / « corner » (près de l'entrée), « startHere » (commencer au point cliqué), « endHere »
-- (finir au point cliqué) ; texte de l'empreinte : « debut:x,z » / « fin:x,z » au décimètre
function FPPlanWindow.startText(c)
    local p = FPPlanWindow.clickedPoint(c)
    if p ~= nil then
        return string.format("%s:%.1f,%.1f", c.start == "endHere" and "fin" or "debut", p.x, p.z)
    end
    return tostring(c.start)
end

-- point cliqué sur le dessin quand la ligne Départ s'en sert, sinon nil
function FPPlanWindow.clickedPoint(c)
    if c ~= nil and (c.start == "startHere" or c.start == "endHere") and type(c.point) == "table" and tonumber(c.point.x) ~= nil
        and tonumber(c.point.z) ~= nil then
        return { x = tonumber(c.point.x), z = tonumber(c.point.z) }
    end
    return nil
end

-- « Commencer ici » : point de départ donné au générateur (input.start ; l'entrée reste la vraie entrée)
function FPPlanWindow.startPoint(c)
    return c ~= nil and c.start == "startHere" and FPPlanWindow.clickedPoint(c) or nil
end

-- « Finir ici » : point de fin donné au générateur (input.finish)
function FPPlanWindow.finishPoint(c)
    return c ~= nil and c.start == "endHere" and FPPlanWindow.clickedPoint(c) or nil
end

-- réglages de la fenêtre posés sur les réglages du mode Autonome (même table modifiée et renvoyée)
function FPPlanWindow.applyChoices(settings, c)
    local headDefault = settings.headlandFirst == true
    settings.headlandFirst = c.headlandFirst == true
    if c.orderV ~= 2 and headDefault then
        settings.headlandFirst = true -- (28/11) réglage rangé avant la règle : défaut de l'outil (fourrières d'abord)
    end
    settings.headlandCount = math.max(0, math.floor(tonumber(c.headlandCount) or 0))
    if FPPlanPreview ~= nil and FPPlanPreview.minHeadlands ~= nil and settings.rootEntry ~= true then -- [FP plan-parcours-arracheuse] arracheuse : nombre de tours du joueur gardé
        local wMax = 0
        for _, v in ipairs(settings.vehicles or {}) do
            wMax = math.max(wMax, tonumber(v.width) or 0)
        end
        local nMin = FPPlanPreview.minHeadlands(settings.kind, wMax)
        if settings.rootEntry == true then
            nMin = math.max(nMin, tonumber(FPPlanPreview.ROOT_HEADLANDS) or 0) -- [FP arracheuse-fourriere-6-tours]
        end
        if settings.headlandCount < nMin then
            trace("récolte de %.1f m : %d tour(s) rangé(s), %d au minimum", wMax, settings.headlandCount, nMin)
            settings.headlandCount = nMin
        end
    end
    settings.angle = c.angle
    settings.angleAuto = c.angle == nil
    c.reverse = true
    settings.cornerStyle = c.corners or "auto"
    settings.overlap = tonumber(c.overlap) or 0.1
    settings.outerOverlap = FPPlanWindow.outerOf(c) -- (19/11) débord du 1er tour
    settings.direction = FPPlanWindow.directionOf(c) -- (18/11) sens des tours
    settings.fpStartPoint = c.startPoint -- (19/11) point de départ (conduite, hors signature)
    settings.fpStraw = c.straw -- (26/11) paille (conduite, hors signature)
    for _, v in ipairs(settings.vehicles or {}) do
        v.canReverse = c.reverse ~= false
    end
    settings.fpWindow = { tool = c.tool, orderV = 2, headlandFirst = settings.headlandFirst, headlandCount = settings.headlandCount, angle = c.angle,
        start = c.start, point = FPPlanWindow.clickedPoint(c), reverse = c.reverse ~= false, corners = settings.cornerStyle,
        overlap = settings.overlap, direction = settings.direction, outer = settings.outerOverlap }
    settings.signature = tostring(settings.signature or "") .. ";fenetre=" .. FPPlanWindow.choicesText(c)
    return settings
end

-- clé, réglages, entrée du générateur pour ces choix
function FPPlanWindow.request(ctx, c)
    local key, settings, slots = FPPlanWindow.baseSettings(ctx, c.tool)
    FPPlanWindow.applyChoices(settings, c)
    local outside = FPPlanPreview.makeOutside ~= nil and FPPlanPreview.makeOutside(ctx.field, nil, settings.borderFree == "strict") or nil
    local input = ADFieldWorkMode.makeInput(ctx.boundary, settings, outside)
    input.islands = FPFieldGround ~= nil and FPFieldGround.islandsOf ~= nil and FPFieldGround.islandsOf(ctx.field) or {} -- [FP plan-ilots]
    input.finish = FPPlanWindow.finishPoint(c)
    input.start = FPPlanWindow.startPoint(c)
    input.direction = settings.direction -- (18/11) sens des tours
    settings.finish = input.finish
    return key, settings, input, slots
end

-- ------------------------------------------------------------------------------------------------------------
-- Valeurs proposées sur chaque ligne : { {value, text} ... } et la place de la valeur choisie
-- ------------------------------------------------------------------------------------------------------------
local function sameValue(a, b)
    if type(a) == "number" and type(b) == "number" then
        return math.abs(a - b) < 1e-6
    end
    return a == b
end

function FPPlanWindow.options(state, row)
    local ctx, list = state.ctx, {}
    if ctx == nil then
        return list
    end
    if row == "tool" then
        for i, t in ipairs(ctx.tools) do
            list[#list + 1] = { value = i, text = tostring(t.profile.label or t.profile.toolId or "?") }
        end
    elseif row == "order" then
        list[1] = { value = false, text = text("gui_fpPlan_order_rows") }
        list[2] = { value = true, text = text("gui_fpPlan_order_headlands") }
    elseif row == "headlands" then
        for n = 0, FPPlanWindow.MAX_HEADLANDS do
            local t = n == 0 and text("gui_fpPlan_turns_0") or (n == 1 and text("gui_fpPlan_turns_1") or text("gui_fpPlan_turns_n", tostring(n)))
            list[#list + 1] = { value = n, text = t }
        end
    elseif row == "angle" then
        local planAngle = state.plan ~= nil and state.choices.angle == nil and tonumber(state.plan.angle) or nil
        list[1] = { value = "auto", text = planAngle ~= nil and text("gui_fpPlan_angle_autoValue", string.format("%.0f", planAngle % 180)) or text("gui_fpPlan_angle_auto") }
        for a = 0, 180 - FPPlanWindow.ANGLE_STEP, FPPlanWindow.ANGLE_STEP do
            list[#list + 1] = { value = a, text = text("gui_fpPlan_angle_value", tostring(a)) }
        end
    elseif row == "start" then
        list[1] = ctx.entry ~= nil and { value = "entry", text = text("gui_fpPlan_start_entry") } or { value = "corner", text = text("gui_fpPlan_start_corner") }
        local has = type(state.choices) == "table" and type(state.choices.point) == "table"
        list[2] = { value = "startHere", text = text(has and "gui_fpPlan_start_here" or "gui_fpPlan_start_hereClick") }
        list[3] = { value = "endHere", text = text(has and "gui_fpPlan_end_here" or "gui_fpPlan_end_hereClick") }
    elseif row == "direction" then
        -- (18/11) Auto : le sens retenu par le plan affiché entre parenthèses
        local cw = state.plan ~= nil and FPPlanWindow.directionOf(state.choices) == "auto" and state.plan.clockwise or nil
        list[1] = { value = "auto", text = cw ~= nil and text("gui_fpPlan_dir_autoValue", text(cw and "gui_fpPlan_dir_cwLow" or "gui_fpPlan_dir_ccwLow"))
            or text("gui_fpPlan_dir_auto") }
        list[2] = { value = "horaire", text = text("gui_fpPlan_dir_cw") }
        list[3] = { value = "antihoraire", text = text("gui_fpPlan_dir_ccw") }
    elseif row == "startPoint" then
        -- (19/11) point de départ au bouton Marche : premier point, point le plus proche, Auto
        list[1] = { value = "first", text = text("gui_fpPlan_sp_first") }
        list[2] = { value = "nearest", text = text("gui_fpPlan_sp_nearest") }
        list[3] = { value = "auto", text = text("gui_fpPlan_sp_auto") }
    elseif row == "turn" then
        list[1] = { value = true, text = text("gui_fpPlan_turn_auto") }
        list[2] = { value = false, text = text("gui_fpPlan_turn_noReverse") }
    elseif row == "straw" then
        -- (26/11) paille de la moissonneuse : andain (défaut) ou broyeur ; autre machine : ligne vide
        if FPPlanWindow.isHarvester(ctx.vehicle) then
            list[1] = { value = "andain", text = text("gui_fpPlan_straw_swath") }
            list[2] = { value = "broyeur", text = text("gui_fpPlan_straw_chopper") }
        end
    elseif row == "corners" then
        list[1] = { value = "auto", text = text("gui_fpPlan_corners_auto") }
        list[2] = { value = "arrondi", text = text("gui_fpPlan_corners_round") }
        list[3] = { value = "droit", text = text("gui_fpPlan_corners_square") }
    elseif row == "overlap" then
        local n = math.floor(FPPlanWindow.OVERLAP_MAX * 10 + 0.5)
        for i = 0, n do
            local v = i / 10
            list[#list + 1] = { value = v, text = text("gui_fpPlan_meters", decimal(v, 1)) }
        end
    elseif row == "outer" then
        local n = math.floor(FPPlanWindow.OUTER_MAX * 10 + 0.5)
        for i = 0, n do
            local v = i / 10
            list[#list + 1] = { value = v, text = text("gui_fpPlan_meters", decimal(v, 1)) }
        end
    end
    return list
end

local function choiceValue(c, row)
    if row == "tool" then return c.tool end
    if row == "order" then return c.headlandFirst == true end
    if row == "headlands" then return c.headlandCount end
    if row == "angle" then return c.angle == nil and "auto" or c.angle end
    if row == "start" then return c.start end
    if row == "direction" then return FPPlanWindow.directionOf(c) end
    if row == "startPoint" then return c.startPoint or "auto" end
    if row == "straw" then return c.straw or "andain" end
    if row == "turn" then return c.reverse ~= false end
    if row == "corners" then return c.corners end
    if row == "overlap" then return math.floor((tonumber(c.overlap) or 0) * 10 + 0.5) / 10 end
    if row == "outer" then return FPPlanWindow.outerOf(c) end
    return nil
end

-- place (1..n) de la valeur choisie dans la liste de la ligne
function FPPlanWindow.indexOf(state, row)
    local v = choiceValue(state.choices or {}, row)
    for i, o in ipairs(FPPlanWindow.options(state, row)) do
        if sameValue(o.value, v) then
            return i
        end
    end
    return 1
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales : ouverture, choix, calcul, enregistrement, aperçu
-- ------------------------------------------------------------------------------------------------------------
-- état de la fenêtre pour ce véhicule (state.error = clé du message si rien n'est possible)
function FPPlanWindow.open(vehicle, opts)
    opts = opts or {}
    local state = { vehicle = vehicle, version = 1, phase = "none", frames = 0 }
    local ctx, why = FPPlanWindow.context(vehicle)
    if ctx == nil then
        state.error = why
        state.phase = "error"
        trace("fenêtre du plan : %s", tostring(why))
        return state
    end
    state.ctx = ctx
    state.choices = FPPlanWindow.defaultChoices(ctx, 1)
    -- plan déjà enregistré par la fenêtre pour ce champ + ces outils : ses réglages
    local key = FPPlanWindow.baseSettings(ctx, 1)
    if ADFieldWorkMode.startPointFor ~= nil then state.choices.startPoint = ADFieldWorkMode.startPointFor(vehicle, key) end -- (19/11) point de départ affiché
    if ADFieldWorkMode.strawFor ~= nil then state.choices.straw = ADFieldWorkMode.strawFor(vehicle, key) end -- (26/11) paille affichée
    local _, stored = FPPlanStore.get(key)
    if type(stored) == "table" and type(stored.fpWindow) == "table" then
        local w = stored.fpWindow
        local c = state.choices
        -- (28/11) ordre rangé avant la règle « travail du sol : fourrières d'abord » (orderV absent) : le défaut de
        -- l'outil l'emporte s'il est « fourrières d'abord »
        if w.orderV == 2 or not c.headlandFirst then
            c.headlandFirst = w.headlandFirst == true
        end
        c.headlandCount = tonumber(w.headlandCount) or c.headlandCount
        c.angle = tonumber(w.angle)
        c.reverse = true
        c.corners = type(w.corners) == "string" and w.corners or c.corners
        c.overlap = tonumber(w.overlap) or c.overlap
        c.outer = tonumber(w.outer) or c.outer -- (19/11) débord du 1er tour (plan rangé avant : 0,2)
        c.direction = FPPlanWindow.directionOf(w) -- (18/11) sens des tours gardé (plan rangé avant : Auto)
        if (w.start == "startHere" or w.start == "endHere") and type(w.point) == "table" and tonumber(w.point.x) ~= nil then
            c.start, c.point = w.start, { x = tonumber(w.point.x), z = tonumber(w.point.z) }
        end
    end
    trace("fenêtre du plan : champ %s (%.1f ha), %d outil(s), entrée %s", ctx.fieldId, (ctx.area or 0) / 10000, #ctx.tools,
        ctx.entry ~= nil and string.format("%s (%.0f, %.0f)", tostring(ctx.entryName), ctx.entry.x, ctx.entry.z) or "inconnue")
    if opts.noCalc ~= true then
        FPPlanWindow.recalc(state, false, true)
    end
    return state
end

-- nouveau choix sur une ligne (index dans FPPlanWindow.options) ; relance le calcul
function FPPlanWindow.select(state, row, index)
    if state == nil or state.ctx == nil then
        return false
    end
    local list = FPPlanWindow.options(state, row)
    local o = list[math.max(1, math.min(#list, math.floor(tonumber(index) or 1)))]
    if o == nil then
        return false
    end
    local c = state.choices
    if row == "startPoint" then
        -- (19/11) choix de conduite : gardé, jamais de recalcul (le plan en mémoire est rejoué)
        local key = FPPlanWindow.baseSettings(state.ctx, c.tool)
        c.startPoint = ADFieldWorkMode.setStartPoint ~= nil and ADFieldWorkMode.setStartPoint(state.vehicle, key, o.value) or o.value
        state.version = state.version + 1
        return true
    end
    if row == "straw" then
        -- (26/11) choix de conduite : gardé et appliqué tout de suite, jamais de recalcul
        local key = FPPlanWindow.baseSettings(state.ctx, c.tool)
        c.straw = ADFieldWorkMode.setStraw ~= nil and ADFieldWorkMode.setStraw(state.vehicle, key, o.value) or o.value
        state.version = state.version + 1
        return true
    end
    local before = FPPlanWindow.choicesText(c)
    if row == "tool" then
        if o.value ~= c.tool then
            state.choices = FPPlanWindow.defaultChoices(state.ctx, o.value)
        end
    elseif row == "order" then c.headlandFirst = o.value == true
    elseif row == "headlands" then c.headlandCount = o.value
    elseif row == "angle" then c.angle = o.value ~= "auto" and o.value or nil
    elseif row == "start" then
        c.start = o.value
        if (o.value == "startHere" or o.value == "endHere") and FPPlanWindow.clickedPoint(c) == nil then
            -- pas encore de point : on attend le clic sur le dessin (plan inchangé)
            state.message = "gui_fpPlan_pickHint"
            state.version = state.version + 1
            return false
        end
    elseif row == "direction" then c.direction = o.value
    elseif row == "turn" then c.reverse = o.value ~= false
    elseif row == "corners" then c.corners = o.value
    elseif row == "overlap" then c.overlap = o.value
    elseif row == "outer" then c.outer = o.value
    end
    if FPPlanWindow.choicesText(state.choices) == before then
        return false
    end
    trace("fenêtre du plan : réglage %s -> %s (%s)", row, tostring(o.text), FPPlanWindow.choicesText(state.choices))
    FPPlanWindow.markPending(state)
    return true
end

-- clic sur le dessin du champ (coordonnées monde) : point de départ (« Commencer ici », par défaut) ou de fin
-- (« Finir ici ») ; hors du champ = point le plus proche sur le bord. Commencer : input.start (la fin reste près de
-- l'entrée) ; finir : input.finish (ordre choisi d'après la fin).
function FPPlanWindow.pick(state, x, z)
    if state == nil or state.ctx == nil or tonumber(x) == nil or tonumber(z) == nil then
        return false
    end
    local boundary = state.ctx.boundary
    local G = FPPlanGeometry
    if G ~= nil and G.inside ~= nil and G.project ~= nil and not G.inside(boundary, x, z) then
        local _, _, q = G.project(boundary, x, z)
        if q ~= nil then
            x, z = q.x, q.z
        end
    end
    local c = state.choices
    local before = FPPlanWindow.choicesText(c)
    if c.start ~= "startHere" and c.start ~= "endHere" then
        c.start = "startHere"
    end
    c.point = { x = math.floor(x * 10 + 0.5) / 10, z = math.floor(z * 10 + 0.5) / 10 }
    if FPPlanWindow.choicesText(c) == before then
        return false
    end
    trace("fenêtre du plan : %s en (%.1f, %.1f)", c.start == "endHere" and "fin choisie" or "départ choisi", c.point.x, c.point.z)
    FPPlanWindow.markPending(state)
    return true
end

-- (21/11, 1.2.0.1) réglage changé : pas de calcul tout de suite (ça ramait à chaque clic), calcul au bouton
-- « Recalculer le plan » ; le calcul en cours éventuel est abandonné, le plan affiché reste l'ancien
function FPPlanWindow.markPending(state)
    state.pending = true
    state.job = nil
    if state.phase == "calc" then
        state.phase = state.plan ~= nil and "ready" or "none"
    end
    state.message = "gui_fpPlan_pending"
    state.version = state.version + 1
end

-- calcul du plan pour les choix en cours : plan rangé repris (même signature), sinon calcul étalé ou demande au serveur
-- force (19/11, bouton Recalculer) : plan rangé ignoré, calcul complet avec le générateur actuel
-- opening (28/11) : ouverture de la fenêtre, rien n'a été demandé : un plan rangé pour ce champ et ces outils est
-- montré tel quel, même fait par le travail (sans les réglages de la fenêtre dans sa signature) ; aucun calcul
function FPPlanWindow.recalc(state, force, opening)
    if state.ctx == nil then
        return
    end
    state.rebuild = force == true or nil -- un autre réglage pendant le recalcul : le recalcul demandé est abandonné
    state.pending = nil
    state.job = nil
    state.plan = nil
    state.reason = nil
    state.stored = false
    state.saved = nil
    state.message = nil
    state.frames = 0
    state.version = state.version + 1
    local okR, key, settings, input = call(FPPlanWindow.request, state.ctx, state.choices)
    if not okR or key == nil then
        state.phase = "error"
        state.reason = tostring(key)
        trace("fenêtre du plan : réglages illisibles (%s)", tostring(key))
        return
    end
    state.key, state.settings, state.input = key, settings, input
    local plan, stored = FPPlanStore.get(key)
    local same = plan ~= nil and type(stored) == "table" and stored.signature == settings.signature
    local asIs = not same and opening == true and plan ~= nil and type(stored) == "table"
    if not force and (same or asIs) then
        state.plan = plan
        state.stored = true
        state.phase = "ready"
        if FPPlanStale ~= nil and FPPlanStale.outdated ~= nil and FPPlanStale.outdated(plan) then
            -- (19/11) générateur plus ancien : montré tel quel, marqué « plus valable » ; refait seulement à l'usage
            -- (départ ou reprise du travail, FieldPlanStale.lua) ou au clic sur « Recalculer le plan »
            state.message = "gui_fpPlan_outdated"
            trace("fenêtre du plan : plan rangé « %s » d'une ancienne version du générateur : sera refait à l'usage", key)
            return
        end
        if asIs then
            trace("fenêtre du plan : plan rangé « %s » montré tel quel à l'ouverture (%s), calcul seulement sur demande", key,
                type(stored.fpWindow) == "table" and "autres réglages" or "fait par le travail")
            return
        end
        trace("fenêtre du plan : plan enregistré « %s » repris", key)
        return
    end
    if isClient() and not state.server then
        state.phase = "calc"
        FPPlanWindow.nextRequest = FPPlanWindow.nextRequest + 1
        state.request = FPPlanWindow.nextRequest
        if ADFieldPlanWindowEvent ~= nil then
            ADFieldPlanWindowEvent.sendToServer(state.vehicle, state.request, ADFieldPlanWindowEvent.CALC, state.choices)
        end
        trace("fenêtre du plan : calcul demandé au serveur (demande %d, « %s »)", state.request, key)
        return
    end
    local okJ, job = call(FPPlan.newJob, input)
    if not okJ or job == nil then
        state.phase = "error"
        state.reason = tostring(job)
        trace("fenêtre du plan : calcul impossible (%s)", tostring(job))
        return
    end
    state.job = job
    state.phase = "calc"
    trace("fenêtre du plan : calcul de « %s » (%s)", key, FPPlanWindow.choicesText(state.choices))
end

-- un pas du calcul (une fois par image) ; true quand l'état a changé
function FPPlanWindow.step(state)
    if state == nil or state.phase ~= "calc" or state.job == nil then
        return false
    end
    state.frames = state.frames + 1
    local ok, done
    if hasClock() then
        ok, done = call(state.job.step, state.job, FPPlanWindow.STEP_MS, clockSec)
    else
        ok, done = call(state.job.step, state.job, FPPlanWindow.STEP_OPS)
    end
    if not ok then
        state.job = nil
        state.phase = "error"
        state.reason = tostring(done)
        state.version = state.version + 1
        trace("fenêtre du plan : calcul interrompu (%s)", tostring(done))
        return true
    end
    if not done then
        return false
    end
    local okR, plan, why = call(state.job.result, state.job)
    state.job = nil
    state.version = state.version + 1
    if not okR or plan == nil then
        state.phase = "error"
        state.reason = tostring(okR and why or plan)
        if state.rebuild then
            state.rebuild = nil
            state.rebuildReply = "error"
        end
        trace("fenêtre du plan : pas de plan (%s)", state.reason)
        return true
    end
    state.plan = plan
    state.phase = "ready"
    local cov = plan.coverage or {}
    trace("fenêtre du plan : « %s » prêt en %d images, angle %s, sens %s, couverture %.0f / %.0f m² (manque %.0f, double %.0f)", state.key,
        state.frames, tostring(plan.angle), plan.clockwise == nil and "?" or (plan.clockwise and "horaire" or "antihoraire"), cov.worked or 0,
        cov.field or 0, cov.missed or 0, cov.overlap or 0)
    if state.rebuild then
        FPPlanWindow.finishRebuild(state)
    end
    return true
end

-- un tracteur travaille ce plan (ou le mode Autonome le calcule) : enregistrement refusé
function FPPlanWindow.inUse(key)
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.jobs ~= nil and ADFieldWorkMode.jobs[key] ~= nil then
        return true
    end
    local list = g_currentMission ~= nil and g_currentMission.vehicleSystem ~= nil and g_currentMission.vehicleSystem.vehicles or {}
    for _, v in pairs(list) do
        local m = v.ad ~= nil and v.ad.modes ~= nil and AutoDrive ~= nil and AutoDrive.MODE_AUTONOMOUS ~= nil and v.ad.modes[AutoDrive.MODE_AUTONOMOUS] or nil
        local c = m ~= nil and m.fieldWorkCtx or nil
        if c ~= nil and c.key == key and not c.ended then
            return true
        end
    end
    return false
end

-- range le plan affiché ; renvoie true/false et la clé du message
function FPPlanWindow.save(state)
    if state ~= nil and state.pending then
        -- (21/11, 1.2.0.1) réglages changés pas encore calculés : Enregistrer = Recalculer (calcul puis rangement)
        return FPPlanWindow.rebuild(state)
    end
    local ok, msg = FPPlanWindow.saveNow(state)
    if state ~= nil then
        state.message = msg
        state.version = state.version + 1
    end
    return ok, msg
end

-- reset (19/11, bouton Recalculer) : avancement des tracteurs toujours oublié, même si l'empreinte ne change pas
function FPPlanWindow.saveNow(state, reset)
    if state == nil or state.plan == nil or state.key == nil then
        return false, "gui_fpPlan_calc"
    end
    if isClient() and not state.server then
        if ADFieldPlanWindowEvent ~= nil then
            ADFieldPlanWindowEvent.sendToServer(state.vehicle, state.request or 0, ADFieldPlanWindowEvent.SAVE, state.choices)
        end
        trace("fenêtre du plan : enregistrement de « %s » demandé au serveur", state.key)
        return true, "gui_fpPlan_saving"
    end
    if FPPlanWindow.inUse(state.key) then
        trace("fenêtre du plan : « %s » en cours d'utilisation, enregistrement refusé", state.key)
        return false, "gui_fpPlan_busy"
    end
    local oldPlan, oldSettings = FPPlanStore.get(state.key)
    local settings = copy(state.settings)
    if not reset and oldPlan ~= nil and oldSettings ~= nil and oldPlan.hash == state.plan.hash and oldSettings.fpWork ~= nil then
        settings.fpWork = oldSettings.fpWork -- même plan : les points retenus restent valables
    else
        settings.fpWork = nil
        if oldSettings ~= nil and oldSettings.fpWork ~= nil then
            trace("fenêtre du plan : « %s » remplacé, points retenus des tracteurs oubliés", state.key)
        end
    end
    local stored = FPPlanStore.put(state.key, state.plan, settings)
    if stored == nil then
        return false, "gui_fpPlan_failed"
    end
    state.plan = stored
    state.stored = true
    state.saved = true
    trace("fenêtre du plan : plan « %s » enregistré (empreinte %s, %s), repris par le mode Autonome pour ce champ + ces outils",
        state.key, tostring(stored.hash), FPPlanWindow.choicesText(state.choices))
    if g_server ~= nil and ADFieldPlanEvent ~= nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.netHasClients ~= nil and ADFieldWorkMode.netHasClients() then
        ADFieldPlanEvent.send(state.key, stored, settings) -- les clients gardent le plan en mémoire (fpPlan equipe, fenêtre)
    end
    return true, "gui_fpPlan_saved"
end

-- (19/11) bouton « Recalculer le plan » : le plan du champ + outils de la fenêtre est recalculé avec le générateur
-- actuel et les réglages affichés, puis rangé à la place de l'ancien (même clé) quand le calcul étalé est fini
-- (FPPlanWindow.finishRebuild) ; avancement remis à zéro (départ selon « Point de départ »). Seul chemin de recalcul
-- d'un plan rangé : jamais automatique. Client : demandé au serveur (REBUILD), qui range et envoie à tous
-- (ADFieldPlanEvent, comme Enregistrer). Renvoie true/false et la clé du message.
function FPPlanWindow.rebuild(state)
    local ok, msg = FPPlanWindow.rebuildNow(state)
    if state ~= nil then
        state.message = msg
        state.version = state.version + 1
    end
    return ok, msg
end

function FPPlanWindow.rebuildNow(state)
    if state == nil or state.ctx == nil then
        return false, state ~= nil and state.error or "gui_fpPlan_noField"
    end
    if isClient() and not state.server then
        state.job = nil
        state.phase = "calc"
        FPPlanWindow.nextRequest = FPPlanWindow.nextRequest + 1
        state.request = FPPlanWindow.nextRequest
        if ADFieldPlanWindowEvent ~= nil then
            ADFieldPlanWindowEvent.sendToServer(state.vehicle, state.request, ADFieldPlanWindowEvent.REBUILD, state.choices)
        end
        trace("fenêtre du plan : recalcul du plan demandé au serveur (demande %d)", state.request)
        return true, "gui_fpPlan_rebuilding"
    end
    local okR, key = call(FPPlanWindow.request, state.ctx, state.choices)
    if okR and key ~= nil and FPPlanWindow.inUse(key) then
        trace("fenêtre du plan : « %s » en cours d'utilisation, recalcul refusé", key)
        return false, "gui_fpPlan_rebuildBusy"
    end
    FPPlanWindow.recalc(state, true)
    if state.phase == "error" then
        state.rebuild = nil
        return false, "gui_fpPlan_rebuildFailed"
    end
    trace("fenêtre du plan : recalcul de « %s » demandé par le joueur", tostring(state.key))
    return true, "gui_fpPlan_rebuilding"
end

-- calcul du bouton Recalculer fini : rangé à la place de l'ancien (refusé si un tracteur s'est mis au travail entre-temps)
function FPPlanWindow.finishRebuild(state)
    state.rebuild = nil
    local msg
    if FPPlanWindow.inUse(state.key) then
        trace("fenêtre du plan : « %s » en cours d'utilisation, recalcul refusé", state.key)
        msg = "gui_fpPlan_rebuildBusy"
    else
        local oldPlan = FPPlanStore.get(state.key)
        local ok, m = FPPlanWindow.saveNow(state, true)
        msg = ok and "gui_fpPlan_rebuilt" or m
        if ok then
            trace("fenêtre du plan : plan recalculé à la demande du joueur, « %s » (empreinte %s -> %s), avancement remis à zéro",
                state.key, tostring(oldPlan ~= nil and oldPlan.hash or "aucune"), tostring(state.plan.hash))
        end
    end
    state.message = msg
    state.rebuildReply = msg == "gui_fpPlan_rebuilt" and "rebuilt" or msg
    state.version = state.version + 1
    return msg == "gui_fpPlan_rebuilt"
end

-- dessin au sol du plan affiché (comme fpPlan)
function FPPlanWindow.groundPreview(state)
    if state == nil or state.plan == nil or FPPlanPreview == nil or FPPlanPreview.prepare == nil then
        return false
    end
    local s = { key = state.key, settings = state.settings, boundary = state.ctx.boundary, plan = state.plan, phase = "gen", frames = 0, stored = state.stored, vehicle = state.vehicle } -- (18/11) vehicle : aperçu dessiné seulement pour le véhicule de la fenêtre, voir FieldPlanRouteView.lua
    if FPPlanShown ~= nil then call(FPPlanShown.windowPreview, s, state) end -- (17/11) dit s'il n'est pas le plan conduit : FieldPlanShown.lua
    local ok, err = call(FPPlanPreview.prepare, s)
    if not ok then
        trace("fenêtre du plan : aperçu au sol impossible (%s)", tostring(err))
        return false
    end
    FPPlanPreview.state = s
    trace("fenêtre du plan : aperçu au sol de « %s »", tostring(state.key))
    return true
end

function FPPlanWindow.close(state)
    if state ~= nil then
        state.job = nil
        state.closed = true
    end
    if FPPlanWindow.active == state then
        FPPlanWindow.active = nil
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Textes de la fenêtre (en-tête, véhicules, couverture, état)
-- ------------------------------------------------------------------------------------------------------------
function FPPlanWindow.subtitle(state)
    local ctx = state.ctx
    if ctx == nil then
        return text("gui_fpPlan_title")
    end
    return text("gui_fpPlan_subtitle", ctx.fieldId, decimal((ctx.area or 0) / 10000, 1))
end

local function vehicleName(v)
    if v == nil then
        return "?"
    end
    if v.getName ~= nil then
        local ok, n = call(v.getName, v)
        if ok and type(n) == "string" and n ~= "" then
            return n
        end
    end
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.nameOf ~= nil then
        return ADFieldWorkMode.nameOf(v)
    end
    return "?"
end

-- { {name, width, color} ... } dans l'ordre du plan
function FPPlanWindow.vehicleRows(state)
    local rows = {}
    local s = state.settings
    if s == nil or state.ctx == nil then
        return rows
    end
    local slots = FPPlanWindow.slots(state.ctx, state.choices.tool)
    for i, v in ipairs(s.vehicles or {}) do
        local slot = slots[i]
        local label = slot ~= nil and slot.profile ~= nil and slot.profile.label or nil
        local name = vehicleName(slot ~= nil and slot.vehicle or nil)
        rows[i] = { id = v.id, name = label ~= nil and (name .. " + " .. tostring(label)) or name, width = text("gui_fpPlan_meters", decimal(v.width, 1)),
            color = FPPlanWindow.VEHICLE_COLORS[(i - 1) % #FPPlanWindow.VEHICLE_COLORS + 1] }
    end
    return rows
end

-- « Couverture 99,6 % · manque 0,4 % · double 1,1 % »
function FPPlanWindow.coverageText(plan)
    local cov = plan ~= nil and plan.coverage or nil
    local field = cov ~= nil and tonumber(cov.field) or 0
    if field <= 0 then
        return ""
    end
    local function pct(v)
        return decimal(100 * (tonumber(v) or 0) / field, 1) .. " %"
    end
    local worked = math.max(0, field - (tonumber(cov.missed) or 0))
    return text("gui_fpPlan_coverage", pct(worked), pct(cov.missed), pct(cov.overlap))
end

-- message de la fenêtre (calcul, erreur, enregistré) ; "" si rien à dire
function FPPlanWindow.statusText(state)
    if state.error ~= nil then
        return text(state.error)
    end
    if state.message ~= nil then
        return text(state.message)
    end
    if state.phase == "calc" then
        return text("gui_fpPlan_calc")
    end
    if state.phase == "error" then
        return text("gui_fpPlan_failed", tostring(state.reason or "?"))
    end
    return ""
end

-- ------------------------------------------------------------------------------------------------------------
-- Serveur (multijoueur) : demandes des clients
-- ------------------------------------------------------------------------------------------------------------
-- demande d'un client : calcul (action CALC) ou enregistrement (SAVE) avec ses réglages
function FPPlanWindow.serverRequest(connection, vehicle, request, action, choices)
    local state = FPPlanWindow.remote[connection]
    if state == nil or state.vehicle ~= vehicle or state.closed then
        state = FPPlanWindow.open(vehicle, { noCalc = true })
        state.server = true
        state.connection = connection
        FPPlanWindow.remote[connection] = state
    end
    state.request = request
    if state.ctx == nil then
        FPPlanWindow.reply(state, state.error or "gui_fpPlan_noField")
        return
    end
    local c = copy(choices)
    if state.ctx.tools[c.tool or 1] == nil then
        c.tool = 1
    end
    local before = state.choices ~= nil and FPPlanWindow.choicesText(state.choices) or ""
    state.choices = c
    if action == ADFieldPlanWindowEvent.REBUILD then -- (19/11) bouton Recalculer du client
        state.saveWhenReady = nil
        state.rebuildReply = nil
        local ok, msg = FPPlanWindow.rebuild(state)
        if not ok then
            FPPlanWindow.reply(state, msg)
        elseif state.phase ~= "calc" then
            FPPlanWindow.finishRemote(state)
        end
        return
    end
    local same = before == FPPlanWindow.choicesText(c) and state.plan ~= nil
    if action == ADFieldPlanWindowEvent.SAVE then
        if same then
            local ok, msg = FPPlanWindow.save(state)
            FPPlanWindow.reply(state, ok and "saved" or msg)
            return
        end
        state.saveWhenReady = true
    end
    if not same then
        FPPlanWindow.recalc(state)
    end
    if state.phase ~= "calc" then
        FPPlanWindow.finishRemote(state)
    end
end

-- calcul fini sur le serveur : réponse au client (et enregistrement s'il était demandé)
function FPPlanWindow.finishRemote(state)
    if state.rebuildReply ~= nil then -- (19/11) bouton Recalculer : « rebuilt », refus ou erreur
        local r = state.rebuildReply
        state.rebuildReply = nil
        FPPlanWindow.reply(state, r)
        return
    end
    if state.phase == "error" then
        state.saveWhenReady = nil
        FPPlanWindow.reply(state, "error")
        return
    end
    if state.saveWhenReady then
        state.saveWhenReady = nil
        local ok, msg = FPPlanWindow.save(state)
        FPPlanWindow.reply(state, ok and "saved" or msg)
        return
    end
    FPPlanWindow.reply(state, "ok")
end

function FPPlanWindow.reply(state, status)
    if ADFieldPlanWindowEvent ~= nil and state.connection ~= nil then
        ADFieldPlanWindowEvent.sendToClient(state.connection, state.request or 0, status, state.key, state.plan, state.reason)
    end
end

-- réponse du serveur, chez le client
function FPPlanWindow.clientResult(request, status, key, plan, reason)
    local state = FPPlanWindow.active
    if state == nil or state.request ~= request then
        return
    end
    state.version = state.version + 1
    if status == "ok" or status == "saved" or status == "rebuilt" then
        if plan ~= nil then
            state.plan = plan
            state.phase = "ready"
        end
        if status == "saved" or status == "rebuilt" then
            state.saved = true
            state.message = status == "rebuilt" and "gui_fpPlan_rebuilt" or "gui_fpPlan_saved"
            if plan ~= nil and key ~= nil then
                FPPlanStore.put(key, plan, state.settings) -- en mémoire seulement (le client n'écrit jamais le fichier)
            end
        end
    elseif status == "error" then
        state.phase = "error"
        state.reason = reason
    else
        state.message = status -- clé d'un message (refusé, pas de champ...)
        if state.phase == "calc" then
            state.phase = state.plan ~= nil and "ready" or "error"
        end
    end
    trace("fenêtre du plan : réponse du serveur à la demande %d : %s", request, tostring(status))
end

-- ------------------------------------------------------------------------------------------------------------
-- Événements de la carte : calcul étalé de la fenêtre ouverte et des demandes des clients
-- ------------------------------------------------------------------------------------------------------------
function FPPlanWindow:update(dt)
    local s = FPPlanWindow.active
    if s ~= nil and not s.closed and s.phase == "calc" and s.job ~= nil then
        FPPlanWindow.step(s)
    end
    for conn, r in pairs(FPPlanWindow.remote) do
        if r.closed then
            FPPlanWindow.remote[conn] = nil
        elseif r.phase == "calc" and r.job ~= nil then
            if FPPlanWindow.step(r) then
                FPPlanWindow.finishRemote(r)
            end
        end
    end
end

function FPPlanWindow:deleteMap()
    FPPlanWindow.active = nil
    FPPlanWindow.remote = {}
end

if addModEventListener ~= nil then
    addModEventListener(FPPlanWindow)
end
