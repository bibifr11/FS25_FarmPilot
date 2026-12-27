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
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldPlanWindow = fpp -- [morceau]
fpp.trace, fpp.call, fpp.text, fpp.copy = trace, call, text, copy -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanWindowRemote.lua", g_currentModDirectory)) -- textes, liste des véhicules et multijoueur -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanWindowOptions.lua", g_currentModDirectory)) -- choix proposés et leur application -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanWindowJob.lua", g_currentModDirectory)) -- calcul, sauvegarde et reprise du plan de la fenêtre -- [morceau]
