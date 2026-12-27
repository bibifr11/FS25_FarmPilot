-- [morceau] Options : choix proposés et leur application. Suite de FieldPlanWindow.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FPPlanWindow = nil end -- [morceau]
local fpp = FarmPilotParts.FieldPlanWindow -- [morceau]
local trace, text, decimal = fpp.trace, fpp.text, fpp.decimal -- [morceau]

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
