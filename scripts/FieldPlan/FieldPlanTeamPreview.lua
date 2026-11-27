-- ============================================================================================================
-- FarmPilot : FieldPlanTeamPreview.lua
-- Aperçu du plan d'une équipe (plusieurs véhicules) par commande console (17/11/2026). Aucun effet sur la conduite.
--
-- Règles :
-- - « fpPlan largeurs <m> <m> ... » : aperçu avec un véhicule par largeur donnée (outils de largeurs différentes,
--   même champ) ; « fpPlan largeurs » sans nombre : retour à la largeur de l'outil attelé.
-- - « fpPlan equipe » : plan de l'équipe au travail sur le champ sous le véhicule conduit (celui du véhicule s'il
--   travaille, sinon le plan de ce champ où une équipe a encore du travail) ; chez un client multijoueur, le plan et
--   l'équipe reçus du serveur. Dessin : une couleur par morceau de part (tracteur), le déjà fait en couleur sombre ;
--   console : nombre de véhicules, puis pour chacun son nom, sa part, sa largeur, sa ligne et ce qui est fait.
-- - « fpPlan info » rappelle aussi le nombre de véhicules et la largeur de chacun (vehiclesText).
-- - Traces privées « [FP-Plan] ».
--
-- Branché par : enveloppe posée au chargement de ce fichier sur FPPlanPreview.consoleCommand (avant loadMap, qui
-- enregistre la commande). Chargé par register.lua après FieldPlanPreview.lua.
-- ============================================================================================================

FPPlanTeamPreview = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPPlanTeamPreview.DONE_SHADE = 0.35 -- couleur du déjà fait : couleur du véhicule x ça
FPPlanTeamPreview.MAX_WIDTH = 60    -- m : largeur au plus acceptée par « fpPlan largeurs »

local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- « 2 véhicule(s) : 6.0 m, 4.0 m »
function FPPlanPreview.vehiclesText(settings)
    local list = {}
    for _, v in ipairs(settings ~= nil and settings.vehicles or {}) do
        list[#list + 1] = string.format("%.1f m", tonumber(v.width) or 0)
    end
    return string.format("%d véhicule(s) : %s", #list, table.concat(list, ", "))
end

local function rowsOf(wps, from, to, at)
    local seen, n, cur = {}, 0, 0
    for i = from, to do
        local w = wps[i]
        if w ~= nil and w.kind == "row" and w.row ~= nil and not seen[w.row] then
            seen[w.row] = true
            n = n + 1
        end
        if i <= at then
            cur = math.max(n, 1)
        end
    end
    return math.max(cur, n > 0 and 1 or 0), n
end

local function slice(wps, a, b)
    local out = {}
    for i = a, b do
        out[#out + 1] = wps[i]
    end
    return out
end

local function shade(c, k)
    return {c[1] * k, c[2] * k, c[3] * k}
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale (pur calcul) : texte et plan à dessiner d'une équipe
-- ------------------------------------------------------------------------------------------------------------
-- nameOf(uid) -> nom du tracteur ; renvoie texte, plan à dessiner (une part par morceau, déjà fait à part)
function FPPlanTeamPreview.build(key, plan, settings, nameOf)
    local work = settings ~= nil and settings.fpWork or nil
    local shares = ADFieldWorkMode ~= nil and ADFieldWorkMode.shares ~= nil and ADFieldWorkMode.shares(work, plan) or {}
    local display = {headlands = plan.headlands, perVehicle = {}, entry = plan.entry, warnings = {}}
    local colors = FPPlanPreview.VEHICLE_COLORS
    local lines, doneCount = {}, 0
    for k, s in ipairs(shares) do
        local pv = plan.perVehicle[s.part]
        local wps = pv.waypoints
        local slot = ADFieldWorkMode.slotOf ~= nil and ADFieldWorkMode.slotOf(settings, s.part) or nil
        local width = slot ~= nil and settings.vehicles[slot] ~= nil and tonumber(settings.vehicles[slot].width) or tonumber(pv.width) or 0
        local c = colors[(k - 1) % #colors + 1]
        local at = s.done and s.to + 1 or s.at
        local total = s.to - s.from + 1
        local doneN = math.max(0, math.min(total, at - s.from))
        local tag = tostring(k)
        if doneN > 1 then
            display.perVehicle[string.format("%02d-a", k)] = {waypoints = slice(wps, s.from, math.min(s.to, at)), color = shade(c, FPPlanTeamPreview.DONE_SHADE), tag = tag .. "f"}
        end
        if at <= s.to then
            display.perVehicle[string.format("%02d-b", k)] = {waypoints = slice(wps, math.max(s.from, at - 1), s.to), color = c, tag = tag}
        end
        local row, rows = rowsOf(wps, s.from, s.to, math.min(at, s.to))
        local who = s.owner ~= nil and tostring(nameOf(s.owner) or s.owner) or "personne"
        local state
        if s.done then
            state = "finie"
            doneCount = doneCount + 1
        else
            state = string.format("ligne %d/%d, %d %%", row, rows, math.floor(100 * doneN / math.max(1, total) + 0.5))
        end
        lines[#lines + 1] = string.format("%d) %s : part %s (%.1f m, points %d-%d) : %s", k, who, s.sid, width, s.from, s.to, state)
    end
    local text = string.format("plan « %s », %s ; %d morceau(x) de part, %d fini(s) : %s", tostring(key), FPPlanPreview.vehiclesText(settings),
        #shares, doneCount, table.concat(lines, " ; "))
    return text, display
end

-- ------------------------------------------------------------------------------------------------------------
-- Commandes
-- ------------------------------------------------------------------------------------------------------------
local function ownerName(uid)
    local v = ADFieldWorkMode ~= nil and ADFieldWorkMode.vehicleByUid ~= nil and ADFieldWorkMode.vehicleByUid(uid) or nil
    if v ~= nil then
        return ADFieldWorkMode.nameOf(v)
    end
    return ADFieldWorkMode ~= nil and ADFieldWorkMode.netNames ~= nil and ADFieldWorkMode.netNames[uid] or uid
end

-- plan d'équipe du champ fieldId (celui du véhicule s'il travaille)
function FPPlanTeamPreview.findPlan(vehicle, fieldId)
    local info = ADFieldWorkMode ~= nil and ADFieldWorkMode.planOf ~= nil and ADFieldWorkMode.planOf(vehicle) or nil
    if info ~= nil and info.plan ~= nil then
        return info.key, info.plan, info.settings
    end
    FPPlanStore.loadFromXml()
    local best, bestOpen = nil, false
    for key, e in pairs(FPPlanStore.entries or {}) do
        local s = e.settings
        local work = s ~= nil and s.fieldId == fieldId and s.fpWork or nil
        if work ~= nil and e.plan ~= nil and next(work.assign or {}) ~= nil then
            local open = ADFieldWorkMode.allDone == nil or not ADFieldWorkMode.allDone(work, e.plan)
            if best == nil or (open and not bestOpen) or (open == bestOpen and key < best) then
                best, bestOpen = key, open
            end
        end
    end
    if best == nil then
        return nil
    end
    local e = FPPlanStore.entries[best]
    return best, e.plan, e.settings
end

function FPPlanTeamPreview.team()
    local vehicle = AutoDrive ~= nil and AutoDrive.getControlledVehicle ~= nil and AutoDrive.getControlledVehicle() or nil
    if vehicle == nil then
        return "fpPlan equipe : montez dans un véhicule sur le champ"
    end
    local field, fieldNum = FPPlanPreview.fieldUnder(vehicle)
    if field == nil then
        return "fpPlan equipe : " .. tostring(fieldNum)
    end
    local key, plan, settings = FPPlanTeamPreview.findPlan(vehicle, tostring(fieldNum))
    if key == nil then
        return string.format("fpPlan equipe : champ %s : aucune équipe FarmPilot", tostring(fieldNum))
    end
    local text, display = FPPlanTeamPreview.build(key, plan, settings, ownerName)
    local state = {key = key, settings = {entry = plan.entry or settings.entry}, plan = display, phase = "gen", frames = 0, team = true}
    FPPlanPreview.prepare(state)
    FPPlanPreview.state = state
    trace("fpPlan equipe : champ %s : %s", tostring(fieldNum), text)
    return string.format("fpPlan equipe : champ %s, %s", tostring(fieldNum), text)
end

function FPPlanTeamPreview.widths(...)
    local list = {}
    for _, a in ipairs({...}) do
        local w = tonumber(a)
        if w ~= nil and w > 0 and w <= FPPlanTeamPreview.MAX_WIDTH then
            list[#list + 1] = math.floor(w * 10 + 0.5) / 10
        end
    end
    if #list > (FPPlanPreview.MAX_VEHICLES or 5) then
        return string.format("fpPlan largeurs : %d véhicules au plus", FPPlanPreview.MAX_VEHICLES or 5)
    end
    FPPlanPreview.options.widths = #list > 0 and list or nil
    if #list == 0 then
        FPPlanPreview.options.vehicles = 1
    end
    local r = FPPlanPreview.start(false)
    local state = FPPlanPreview.state
    if state ~= nil and state.settings ~= nil then
        r = r .. ", " .. FPPlanPreview.vehiclesText(state.settings)
    end
    return r
end

-- ------------------------------------------------------------------------------------------------------------
-- Accroche : sous-commandes « equipe » et « largeurs » de fpPlan
-- ------------------------------------------------------------------------------------------------------------
FPPlanPreview.USAGE = "fpPlan [off | save | neuf | info | equipe | largeurs <m> <m>... | angle <deg|auto> | tours <n|auto> | vehicules <n> | coins <auto|arrondi|droit> | chevauchement <m>]"
local baseCommand = FPPlanPreview.consoleCommand
function FPPlanPreview:consoleCommand(arg1, ...)
    local a = arg1 ~= nil and string.lower(tostring(arg1)) or ""
    if a == "equipe" or a == "équipe" then
        return FPPlanTeamPreview.team()
    elseif a == "largeurs" then
        return FPPlanTeamPreview.widths(...)
    end
    return baseCommand(self, arg1, ...)
end
