-- ============================================================================================================
-- FarmPilot : FieldPlanShown.lua
-- Plan dessiné au sol = plan conduit : aperçu fpPlan, aperçu de la fenêtre, reprise après un plan remplacé.
-- 17/11/2026
--
-- Règles appliquées (2e essai champ 7 du 17/11 : « fpPlan n'a aucun rapport avec fpTrajet ») :
-- - fpPlan (console) : s'il y a un plan rangé pour ce champ + ces outils, c'est lui qui est dessiné (c'est celui que
--   le mode Autonome conduit), même si ses réglages ne sont pas ceux de fpPlan (fenêtre, équipe, autre décalage de
--   l'outil) ; « fpPlan neuf » ou un réglage changé à la console (angle, tours...) calcule un autre plan, à part ;
-- - aperçu au sol de la fenêtre : s'il n'est pas le plan rangé (pas enregistré, ou autre empreinte), un texte le dit
--   au début du plan dessiné et dans les traces ;
-- - départ du travail (mode Autonome) : un aperçu au sol de la même clé qui n'est pas le plan conduit disparaît,
--   le plan conduit est dessiné à sa place ; les traces donnent l'empreinte du plan conduit et disent si la fenêtre
--   ouverte montre un autre plan ;
-- - reprise (rechargement, bouton Marche/Arrêt) : l'étape garde l'empreinte du plan ; plan remplacé depuis (fenêtre,
--   enregistrer) : l'index noté n'a plus de sens, il est oublié (point retenu du nouveau plan, sinon son début) ;
-- - plan rangé avant la bordure limitée (signature sans « bordure=bande6 ») : recalculé à l'arrivée (manœuvres
--   faites avec l'ancienne bordure sans limite), avec les réglages de la fenêtre s'il venait d'elle.
--
-- Branché par : register.lua (liste FieldPlan, après FieldPlanWindowDraw) ; une ligne dans FieldPlanPreview.lua
-- (start : plan rangé repris ; prepare : textes en plus), FieldPlanWindow.lua (groundPreview), AutonomousFieldWork.lua
-- (startWork), AutonomousFieldWorkResume.lua (étape : empreinte), AutonomousFieldWorkTeam.lua (plan rangé périmé,
-- réglages de la fenêtre gardés).
-- ============================================================================================================

FPPlanShown = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPPlanShown.BORDER_MARK = "bordure=bande6" -- signature des plans faits avec la bordure limitée (FieldPlanBorder.lua)
FPPlanShown.TEXT_NOT_DRIVEN = "Aperçu de la fenêtre : PAS le plan conduit (non enregistré)"
FPPlanShown.TEXT_OTHER = "Aperçu de la fenêtre : PAS le plan conduit (autre que le plan enregistré)"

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

local function hashOf(plan)
    return plan ~= nil and plan.hash ~= nil and tostring(plan.hash) or nil
end

-- premier point du plan (texte posé là)
local function firstPoint(plan)
    for _, pv in pairs(plan ~= nil and plan.perVehicle or {}) do
        local w = pv.waypoints ~= nil and pv.waypoints[1] or nil
        if w ~= nil then
            return w.x, w.z
        end
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- fpPlan : plan rangé repris (hook FPPlanPreview.start)
-- ------------------------------------------------------------------------------------------------------------
-- réglages de fpPlan laissés tels quels (aucun « fpPlan angle / tours / vehicules / coins / chevauchement / largeurs »)
function FPPlanShown.defaultOptions()
    local o = FPPlanPreview ~= nil and FPPlanPreview.options or nil
    if o == nil then
        return true
    end
    return o.angle == nil and o.headlands == nil and (o.vehicles or 1) == 1 and (o.corners or "auto") == "auto"
        and math.abs((tonumber(o.overlap) or 0.1) - 0.1) < 1e-6 and o.widths == nil
end

-- true : le plan rangé est dessiné à la place d'un calcul de fpPlan
function FPPlanShown.preferStored(key, storedPlan, storedSettings, settings)
    if storedPlan == nil or storedSettings == nil or not FPPlanShown.defaultOptions() then
        return false
    end
    trace("fpPlan : plan rangé « %s » dessiné tel quel (empreinte %s, celui que conduit le mode Autonome)%s", tostring(key),
        tostring(hashOf(storedPlan)), storedSettings.signature ~= (settings and settings.signature) and " ; ses réglages ne sont pas ceux de fpPlan (fenêtre, équipe ou outil)" or "")
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Aperçu de la fenêtre (hook FPPlanWindow.groundPreview, avant FPPlanPreview.prepare)
-- ------------------------------------------------------------------------------------------------------------
function FPPlanShown.windowPreview(s, state)
    local stored = FPPlanStore ~= nil and FPPlanStore.get(s.key) or nil
    local same = stored ~= nil and hashOf(stored) ~= nil and hashOf(stored) == hashOf(s.plan)
    s.window = true
    s.extraLabels = nil
    if same then
        trace("fenêtre du plan : aperçu au sol = plan enregistré (empreinte %s), celui que conduit le mode Autonome", tostring(hashOf(stored)))
        return
    end
    local text = stored == nil and FPPlanShown.TEXT_NOT_DRIVEN or FPPlanShown.TEXT_OTHER
    local x, z = firstPoint(s.plan)
    if x ~= nil then
        s.extraLabels = { { x = x, z = z, text = text, post = true } }
    end
    s.notDriven = true
    trace("fenêtre du plan : aperçu au sol de « %s » (empreinte %s) : PAS le plan conduit (%s) ; il disparaît au départ du travail", tostring(s.key),
        tostring(hashOf(s.plan)), stored == nil and "rien d'enregistré" or ("plan enregistré : empreinte " .. tostring(hashOf(stored))))
end

-- textes en plus dans l'aperçu, en tête de liste (le dessin en montre un nombre limité) (hook FPPlanPreview.prepare)
function FPPlanShown.addLabels(state, labels)
    local extra = state.extraLabels or {}
    for i = #extra, 1, -1 do
        local l = extra[i]
        table.insert(labels, 1, { x = l.x, z = l.z, y = 0, text = l.text, post = l.post })
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Départ du travail (hook ADFieldWorkMode.startWork)
-- ------------------------------------------------------------------------------------------------------------
function FPPlanShown.onWorkStart(ctx, plan, settings)
    if ctx == nil or plan == nil then
        return
    end
    local h = hashOf(plan)
    local win = FPPlanWindow ~= nil and FPPlanWindow.active or nil
    trace("plan conduit « %s » : empreinte %s, %s", tostring(ctx.key), tostring(h),
        settings ~= nil and settings.fpWindow ~= nil and "réglages de la fenêtre" or "réglages du mode Autonome")
    if win ~= nil and win.key == ctx.key and win.plan ~= nil and hashOf(win.plan) ~= h then
        trace("ATTENTION fenêtre du plan ouverte sur un autre plan (empreinte %s, non enregistré) : le tracteur conduit le plan enregistré (empreinte %s)",
            tostring(hashOf(win.plan)), tostring(h))
    end
    local shown = FPPlanPreview ~= nil and FPPlanPreview.state or nil
    if shown == nil or shown.key ~= ctx.key or (shown.plan ~= nil and hashOf(shown.plan) == h and not shown.notDriven) then
        return
    end
    -- aperçu au sol d'un autre plan de cette clé : remplacé par le plan conduit
    local s = { key = ctx.key, settings = settings or shown.settings, boundary = shown.boundary, plan = plan, phase = "gen", frames = 0, stored = true }
    local ok, err = call(FPPlanPreview.prepare, s)
    if not ok then
        FPPlanPreview.state = nil
        trace("aperçu au sol de « %s » effacé au départ du travail (%s)", tostring(ctx.key), tostring(err))
        return
    end
    FPPlanPreview.state = s
    trace("aperçu au sol de « %s » (empreinte %s) remplacé au départ du travail par le plan conduit (empreinte %s)", tostring(ctx.key),
        tostring(hashOf(shown.plan)), tostring(h))
end

-- ------------------------------------------------------------------------------------------------------------
-- Reprise : plan remplacé depuis l'arrêt (hook ADFieldWorkMode.resumeStage)
-- ------------------------------------------------------------------------------------------------------------
function FPPlanShown.stageHash(key)
    local plan = FPPlanStore ~= nil and FPPlanStore.get(key) or nil
    return hashOf(plan) or ""
end

-- d = étape lue ; index oublié si le plan rangé n'a plus la même empreinte
function FPPlanShown.checkStage(d, name)
    if d == nil or d.hash == nil or d.hash == "" then
        return d
    end
    local now = FPPlanShown.stageHash(d.key)
    if now ~= "" and now ~= d.hash then
        trace("%s : plan « %s » remplacé depuis l'arrêt (empreinte %s, maintenant %s) : point %d oublié, reprise au point retenu du nouveau plan, sinon à son début",
            tostring(name), tostring(d.key), tostring(d.hash), now, d.index or 0)
        d.index = nil
    end
    return d
end

-- ------------------------------------------------------------------------------------------------------------
-- Plan rangé avant la bordure limitée (hook ADFieldWorkMode.placeInPlan, AutonomousFieldWorkTeam.lua)
-- ------------------------------------------------------------------------------------------------------------
function FPPlanShown.staleBorder(key, stored)
    if stored == nil or type(stored.signature) ~= "string" then
        return false
    end
    -- (19/11) règle du joueur : un plan en mémoire est rejoué tel quel, jamais recalculé (ni ancienne bordure, ni
    -- coins « auto » invalides d'avant) ; seuls un autre champ ou un autre contour le font rejeter (FieldPlanStale.lua)
    if string.find(stored.signature, FPPlanShown.BORDER_MARK, 1, true) == nil and string.find(stored.signature, "bordure=strict", 1, true) == nil then
        trace("plan en mémoire rejoué : « %s » fait avec l'ancienne bordure (sans limite), gardé tel quel", tostring(key))
    end
    return false
end

-- réglages et entrée du générateur pour un nouveau calcul ; ceux de la fenêtre gardés si l'ancien plan venait d'elle
function FPPlanShown.newInput(fieldNum, slots, entry, boundary, field, stored)
    local c = stored ~= nil and stored.fpWindow or nil
    local win = c ~= nil and FPPlanWindow ~= nil and FPPlanWindow.applyChoices ~= nil
    local startPoint = win and FPPlanWindow.startPoint(c) or nil
    local settings = ADFieldWorkMode.makeSettings(fieldNum, slots, startPoint or entry)
    if win then
        FPPlanWindow.applyChoices(settings, c)
    end
    local outside = FPPlanPreview ~= nil and FPPlanPreview.makeOutside ~= nil and FPPlanPreview.makeOutside(field, nil, settings.borderFree == "strict") or nil
    local input = ADFieldWorkMode.makeInput(boundary, settings, outside)
    input.islands = FPFieldGround ~= nil and FPFieldGround.islandsOf ~= nil and FPFieldGround.islandsOf(field) or {} -- [FP plan-ilots]
    if win then
        input.finish = FPPlanWindow.finishPoint(c)
        input.direction = settings.direction -- (18/11) sens des tours de la fenêtre
        input.startAtEntry = startPoint ~= nil or nil
        settings.finish = input.finish
    end
    return settings, input
end

return FPPlanShown
