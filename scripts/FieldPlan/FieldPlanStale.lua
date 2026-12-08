-- ============================================================================================================
-- FarmPilot : FieldPlanStale.lua
-- Reprise du travail au champ : plan rangé PÉRIMÉ (fait sur un autre champ ou sur un autre contour que celui
-- d'aujourd'hui) jeté et remplacé par le plan du bon champ. Table globale FPPlanStale.
-- 18/11/2026 (essai en jeu V1.1.4.1, ARION 570 + broyeur 8,7 m, destination « Champ 52 » : le champ est bien
-- reconnu (sol continu 52 + 53 + 54 + 55, 5,0 ha) mais la partie rechargée reprend l'ancien plan rangé « 54|… »
-- (fait sur le seul polygone 54 en 1.1.3.8) au point 5 : chemin de 68 m pour un point à 7 m, il tourne en rond,
-- ne suit pas les lignes dessinées (plan 52) et sort du champ vers les arbres)
--
-- Règles appliquées :
-- - un plan rangé est périmé quand sa clé de champ n'est pas celle du champ d'aujourd'hui (54 au lieu de 52), ou
--   quand sa surface de champ (empreinte du contour rangée avec le plan, sinon couverture du plan) n'est pas celle
--   du contour d'aujourd'hui (sol continu) à AREA_TOL près (et au moins AREA_MIN m²) ;
-- - plan périmé à la reprise (rechargement, bouton Marche/Arrêt, plein, point retenu) : jeté (sauf s'il est conduit
--   par un autre tracteur), nouveau plan du bon champ, jamais l'index de l'ancien plan ;
-- - point de départ sur le nouveau plan : rien de travaillé sur l'ancien (outil jamais baissé avant le point
--   retenu) : son début, près de l'entrée ; sinon les passes déjà faites (morceaux outil baissé de l'ancien plan,
--   à une demi-largeur près, sur COVERED_SHARE de leur longueur) sont sautées, départ au premier morceau pas encore
--   fait, dans l'ordre du nouveau plan ;
-- - trace [FP-Plan] claire (ancien plan, raison, nouveau plan, point de départ) et texte au HUD ;
-- - nouveau plan : empreinte du contour rangée dans ses réglages (boundarySig) pour les reprises suivantes ;
-- - (19/11) un plan rangé du bon champ et du même contour est REJOUÉ tel quel, jamais recalculé, même pas commencé et
--   même si l'entrée calculée aujourd'hui (arrivée, sens des tours AUTO d'après la route suivie, réglages) n'a plus
--   la même empreinte : trace « plan en mémoire rejoué » ; seul un plan d'un autre champ ou d'un autre contour est
--   rejeté (trace « plan rejeté : autre champ/contour »).
-- - (19/11) SEULE autre exception : plan rangé fait par un générateur plus ancien (plan.genVersion absent ou plus petit
--   que FPPlan.GEN_VERSION, à augmenter à chaque changement du générateur) : seulement marqué « plus valable » (rien
--   au chargement, fenêtre : « plan d'une ancienne version : sera refait ») ; au moment où il sert (départ ou reprise
--   du travail sur ce champ + outil) : périmé comme ci-dessus, refait une fois
--   avec les réglages rangés du plan (FPPlanShown.newInput), puis remplacé ; rien de travaillé : départ selon « Point
--   de départ » ; déjà commencé : passes faites sautées (COVERED_SHARE) ; trace « plan refait : générateur version X → Y ».
--
-- Branché par : register.lua (liste FieldPlan, après FieldPlanShown) ; une ligne dans AutonomousFieldWorkResume.lua
-- (resumeStage : plan de l'étape), AutonomousFieldWork.lua (arrive : plan imposé ou point retenu ; startWork :
-- point de départ) et AutonomousFieldWorkTeam.lua (placeInPlan : plan rangé repris, empreinte du nouveau plan).
-- ============================================================================================================

FPPlanStale = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPPlanStale.AREA_TOL = 0.05   -- part de surface d'écart permise entre le contour du plan et celui d'aujourd'hui
FPPlanStale.AREA_MIN = 300    -- m² d'écart permis au moins (lecture du sol au pas de 2 m)
FPPlanStale.AREA_KNOWN = 1000 -- m² : surface rangée plus petite = inconnue (pas de contrôle de surface)
FPPlanStale.CHANGED_AREA = 2  -- (04/12) m² : champ changé en jeu, écart de surface qui refait le plan
FPPlanStale.CHANGED_MOVE = 0.5 -- (04/12) m : champ changé en jeu, déplacement du centre qui refait le plan
FPPlanStale.CENTER_TOL = 25   -- m : centre du contour rangé (boundarySig) qui a bougé de plus = autre contour
FPPlanStale.SAMPLE = 2        -- m entre deux points lus sur un morceau du nouveau plan
FPPlanStale.COVERED_SHARE = 0.8 -- part des points d'un morceau déjà travaillés pour le sauter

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

-- surface et centre d'un contour {{x, z}}
local function shape(boundary)
    if type(boundary) ~= "table" or #boundary < 3 then
        return nil
    end
    local a, cx, cz = 0, 0, 0
    local n = #boundary
    for i = 1, n do
        local p, q = boundary[i], boundary[i % n + 1]
        local c = p.x * q.z - q.x * p.z
        a = a + c
        cx = cx + (p.x + q.x) * c
        cz = cz + (p.z + q.z) * c
    end
    if math.abs(a) < 1e-6 then
        return nil
    end
    return math.abs(a) / 2, cx / (3 * a), cz / (3 * a)
end

local function fieldOfKey(key)
    return key ~= nil and string.match(tostring(key), "^([^|]*)|") or nil
end

local function segDist(px, pz, a, b)
    local dx, dz = b.x - a.x, b.z - a.z
    local l2 = dx * dx + dz * dz
    local t = 0
    if l2 > 1e-9 then
        t = math.max(0, math.min(1, ((px - a.x) * dx + (pz - a.z) * dz) / l2))
    end
    local qx, qz = a.x + dx * t - px, a.z + dz * t - pz
    return math.sqrt(qx * qx + qz * qz)
end

-- outil baissé entre le point i - 1 et le point i (même règle que ADFieldWorkMode.toolDownAt)
local function downAt(wps, i)
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.toolDownAt ~= nil then
        return ADFieldWorkMode.toolDownAt(wps, i)
    end
    for j = math.min(i - 1, #wps), 1, -1 do
        if wps[j].raise then
            return false
        end
        if wps[j].lower then
            return true
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- empreinte du contour (rangée dans les réglages du plan)
function FPPlanStale.signature(boundary)
    local area, cx, cz = shape(boundary)
    if area == nil then
        return nil
    end
    return { area = math.floor(area + 0.5), cx = math.floor(cx * 10 + 0.5) / 10, cz = math.floor(cz * 10 + 0.5) / 10, n = #boundary }
end

-- (19/11) version du générateur du plan rangé ; true, ancienne, actuelle si elle est plus ancienne que FPPlan.GEN_VERSION
FPPlanStale.genTraced = {}
function FPPlanStale.outdated(plan)
    local cur = FPPlan ~= nil and tonumber(FPPlan.GEN_VERSION) or nil
    if plan == nil or cur == nil then
        return false
    end
    local v = tonumber(plan.genVersion) or 1 -- plan rangé sans version : générateur d'avant la version 2
    return v < cur, v, cur
end

-- true, raison si le plan rangé (plan, settings sous la clé key) ne va pas au champ fieldId de contour boundary
function FPPlanStale.check(key, plan, settings, fieldId, boundary)
    if plan == nil then
        return false
    end
    local stale, why = FPPlanStale.checkShape(key, plan, settings, fieldId, boundary)
    if stale then
        return stale, why
    end
    local old, v, cur = FPPlanStale.outdated(plan)
    if old then
        local tag = tostring(key) .. "|" .. tostring(plan.hash)
        if not FPPlanStale.genTraced[tag] then
            FPPlanStale.genTraced[tag] = true
            trace("plan refait : générateur version %s → %s : plan rangé « %s » (empreinte %s) refait avec ses réglages rangés",
                tostring(v), tostring(cur), tostring(key), tostring(plan.hash))
        end
        return true, string.format("générateur version %s → %s", tostring(v), tostring(cur))
    end
    return false
end

function FPPlanStale.checkShape(key, plan, settings, fieldId, boundary)
    local planField = (settings ~= nil and settings.fieldId ~= nil and tostring(settings.fieldId)) or fieldOfKey(key)
    if fieldId ~= nil and planField ~= nil and planField ~= tostring(fieldId) then
        return true, string.format("fait pour le champ %s, le champ d'aujourd'hui est le %s", planField, tostring(fieldId))
    end
    local area, cx, cz = shape(boundary)
    if area == nil then
        return false
    end
    local sig = settings ~= nil and type(settings.boundarySig) == "table" and settings.boundarySig or nil
    local planArea = sig ~= nil and tonumber(sig.area) or nil
    local what = "empreinte du contour"
    if planArea == nil then
        planArea = plan.coverage ~= nil and tonumber(plan.coverage.field) or nil
        what = "surface du plan"
    end
    if planArea ~= nil and planArea >= FPPlanStale.AREA_KNOWN then
        local tol = math.max(FPPlanStale.AREA_MIN, FPPlanStale.AREA_TOL * area)
        if math.abs(planArea - area) > tol then
            return true, string.format("%s %.1f ha, contour du champ d'aujourd'hui %.1f ha", what, planArea / 10000, area / 10000)
        end
    end
    if sig ~= nil and tonumber(sig.cx) ~= nil and tonumber(sig.cz) ~= nil then
        local d = math.sqrt((sig.cx - cx) ^ 2 + (sig.cz - cz) ^ 2)
        if d > FPPlanStale.CENTER_TOL then
            return true, string.format("contour déplacé de %.0f m depuis le plan", d)
        end
        -- (04/12) champ changé en jeu pendant la partie (FPFieldGround.watch) : tout écart d'empreinte refait le plan
        if FPFieldGround ~= nil and FPFieldGround.wasChanged ~= nil and FPFieldGround.wasChanged(fieldId)
            and (tonumber(sig.area) == nil or math.abs(sig.area - area) > FPPlanStale.CHANGED_AREA or d > FPPlanStale.CHANGED_MOVE) then
            return true, string.format("champ changé en jeu (contour %.0f m², plan %.0f m², centre à %.1f m)", area, tonumber(sig.area) or 0, d)
        end
    end
    return false
end

-- morceaux travaillés (outil baissé) de la part vid de l'ancien plan avant le point index ; { segs, width, meters }
function FPPlanStale.worked(plan, settings, vid, index)
    local work = settings ~= nil and settings.fpWork or nil
    local r = work ~= nil and work.range ~= nil and work.range[vid] or nil
    local part = r ~= nil and r.part or vid
    local pv = plan ~= nil and plan.perVehicle ~= nil and plan.perVehicle[part] or nil
    local wps = pv ~= nil and pv.waypoints or nil
    local width = nil
    for _, v in ipairs(settings ~= nil and settings.vehicles or {}) do
        if v.id == part then
            width = tonumber(v.width)
        end
    end
    local out = { segs = {}, width = width or 3, meters = 0 }
    if wps == nil or index == nil then
        return out
    end
    for i = 2, math.min(math.floor(index) - 1, #wps) do
        if downAt(wps, i) then
            local a, b = wps[i - 1], wps[i]
            out.segs[#out.segs + 1] = { a = { x = a.x, z = a.z }, b = { x = b.x, z = b.z } }
            out.meters = out.meters + math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        end
    end
    return out
end

-- plan imposé (reprise) ou point retenu périmé : opts modifié (plan oublié, opts.replaced) ; true si périmé
-- opts = { key, vid, index, why } ; from = « reprise » ou « point retenu »
-- (28/11) réglages de la fenêtre d'un plan périmé jeté : le nouveau plan est calculé avec eux (FPPlanShown.newInput),
-- sinon la fenêtre, rouverte, ne retrouve plus son plan et recalcule
FPPlanStale.keptWindow = FPPlanStale.keptWindow or {}

function FPPlanStale.storedFor(key, stored)
    if stored ~= nil then
        return stored
    end
    local w = key ~= nil and FPPlanStale.keptWindow[key] or nil
    return w ~= nil and { fpWindow = w } or nil
end

function FPPlanStale.checkOpts(vehicle, opts, fieldNum, boundary, key, vid, index)
    if FPPlanStore == nil or key == nil then
        return false
    end
    local plan, settings = FPPlanStore.get(key)
    if plan == nil then
        return false
    end
    local stale, why = FPPlanStale.check(key, plan, settings, fieldNum, boundary)
    if not stale then
        return false
    end
    local worked = FPPlanStale.worked(plan, settings, vid, index)
    local inUse = FPPlanWindow ~= nil and FPPlanWindow.inUse ~= nil and FPPlanWindow.inUse(key)
    if type(settings) == "table" and type(settings.fpWindow) == "table" then
        FPPlanStale.keptWindow[key] = settings.fpWindow -- (28/11) réglages de la fenêtre repris par le plan refait
    end
    if not inUse then
        FPPlanStore.remove(key)
    end
    local name = ADFieldWorkMode ~= nil and ADFieldWorkMode.nameOf ~= nil and ADFieldWorkMode.nameOf(vehicle) or "?"
    trace("%s : plan rangé « %s » PÉRIMÉ (%s) : %s, point %s de l'ancien plan oublié ; nouveau plan du champ %s, départ %s", name,
        tostring(key), tostring(why), inUse and "gardé pour le tracteur qui le conduit, pas repris ici" or "jeté", tostring(index),
        tostring(fieldNum), #worked.segs == 0 and "au début du nouveau plan (rien de travaillé), près de l'entrée"
            or string.format("au premier morceau pas encore fait (%.0f m déjà travaillés sautés)", worked.meters))
    if ADFieldWorkMode ~= nil and ADFieldWorkMode.message ~= nil then
        ADFieldWorkMode.message(vehicle, "INFO", "AD_fpField_stale", fieldOfKey(key) or "?", tostring(fieldNum))
    end
    opts.key, opts.vid, opts.index = nil, nil, nil
    opts.replaced = { key = key, why = why, worked = worked }
    return true
end

-- point de départ sur le nouveau plan (waypoints de la part) après un plan périmé ; nil = son début
function FPPlanStale.startOn(wps, worked)
    if worked == nil or #worked.segs == 0 or type(wps) ~= "table" then
        return nil
    end
    local half = (worked.width or 3) / 2
    local function near(px, pz)
        for _, s in ipairs(worked.segs) do
            if segDist(px, pz, s.a, s.b) <= half then
                return true
            end
        end
        return false
    end
    -- morceau fait : au moins COVERED_SHARE de ses points (tous les SAMPLE m) à une demi-largeur d'un morceau travaillé
    local function covered(i)
        local a, b = wps[i - 1], wps[i]
        local len = math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        local n = math.max(1, math.ceil(len / FPPlanStale.SAMPLE))
        local hit = 0
        for k = 0, n do
            local t = k / n
            if near(a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t) then
                hit = hit + 1
            end
        end
        return hit >= FPPlanStale.COVERED_SHARE * (n + 1)
    end
    for i = 2, #wps do
        if downAt(wps, i) and not covered(i) then
            return i
        end
    end
    return #wps + 1
end

-- (hook ADFieldWorkMode.startWork) départ du nouveau plan après un plan périmé
function FPPlanStale.applyStart(ctx, pv)
    local r = ctx ~= nil and ctx.replaced or nil
    if r == nil or pv == nil then
        return
    end
    ctx.replaced = nil
    local start = FPPlanStale.startOn(pv.waypoints, r.worked)
    if start == nil then
        ctx.startIndex = 1
        trace("plan « %s » (remplace « %s ») : départ au point 1, rien de travaillé", tostring(ctx.key), tostring(r.key))
        return
    end
    ctx.startIndex = start
    trace("plan « %s » (remplace « %s ») : %.0f m déjà travaillés sautés, départ au point %d / %d", tostring(ctx.key), tostring(r.key),
        r.worked.meters, start, #pv.waypoints)
end

-- (hook placeInPlan) plan rangé de même clé repris : false s'il est périmé (le nouveau calcul le remplace)
function FPPlanStale.reusable(key, plan, settings, fieldId, boundary)
    local stale, why = FPPlanStale.check(key, plan, settings, fieldId, boundary)
    if stale then
        trace("plan rejeté : autre champ/contour : plan rangé « %s » PÉRIMÉ (%s) : recalculé sur le contour d'aujourd'hui", tostring(key), tostring(why))
        return false
    end
    return true
end

-- (hook placeInPlan) plan rangé du bon champ et du même contour : toujours rejoué tel quel (19/11), jamais refait
-- parce que l'entrée du calcul d'aujourd'hui (arrivée, sens des tours AUTO, réglages) a changé ; renvoie true, sauf
-- vigne dans le champ avec un plan rangé de champ normal (01/12)
function FPPlanStale.sameInput(key, plan, settings, input)
    local h = nil
    if plan ~= nil and plan.hash ~= nil and input ~= nil and FPPlan ~= nil and FPPlan.hashInput ~= nil then
        local ok, v = call(FPPlan.hashInput, input)
        h = ok and v or nil
    end
    -- (01/12) vigne dans le contour et plan rangé fait comme un champ normal (avec fourrières) : refait en plan de vigne
    if input ~= nil and input.vine ~= nil and plan ~= nil and plan.vine ~= true and type(plan.headlands) == "table" and #plan.headlands > 0 then
        trace("plan en mémoire « %s » jeté : vigne dans le champ et plan rangé avec fourrières, refait en plan de vigne", tostring(key))
        return false
    end
    -- (02/12) vigne : plan rangé pour l'autre sorte de machine (vendangeuse sur les rangs / outil entre les rangs) : refait
    if input ~= nil and input.vine ~= nil and plan ~= nil and plan.vine == true and (plan.vineStraddle == true) ~= (input.vine.straddle == true) then
        trace("plan en mémoire « %s » jeté : plan de vigne fait pour %s, refait", tostring(key),
            plan.vineStraddle == true and "la vendangeuse" or "un outil entre les rangs")
        return false
    end
    -- (01/12) plan de vigne rangé d'une version des plans de vigne plus ancienne (bouts de rangs longs) : refait
    if plan ~= nil and plan.vine == true and FPPlanVines ~= nil and FPPlanVines.PLAN_VERSION ~= nil
        and (tonumber(plan.vineGen) or 1) < FPPlanVines.PLAN_VERSION then
        trace("plan en mémoire « %s » jeté : plan de vigne version %s, version actuelle %s, refait",
            tostring(key), tostring(plan.vineGen or 1), tostring(FPPlanVines.PLAN_VERSION))
        return false
    end
    -- [FP-DEBUT arracheuse-plan-refait]
    -- arracheuse : plan rangé fait sans les réglages arracheuse (entrée en bandes, coins) : refait une fois ; le
    -- nouveau plan garde « arracheuse » dans sa signature
    if input ~= nil and input.rootEntry == true
        and (settings == nil or type(settings.signature) ~= "string" or string.find(settings.signature, "arracheuse", 1, true) == nil) then
        trace("plan en mémoire « %s » jeté : arracheuse, plan rangé fait sans les réglages arracheuse, refait", tostring(key))
        return false
    end
    -- [FP-FIN arracheuse-plan-refait]
    if h ~= nil and tostring(h) ~= tostring(plan.hash) then
        trace("plan en mémoire rejoué : « %s » (empreinte %s) gardé tel quel ; entrée d'aujourd'hui (arrivée, sens des tours, réglages) %s ignorée",
            tostring(key), tostring(plan.hash), tostring(h))
    else
        trace("plan en mémoire rejoué : « %s »", tostring(key))
    end
    return true
end

-- (hook placeInPlan) empreinte du contour rangée avec le nouveau plan
function FPPlanStale.note(settings, boundary)
    if settings ~= nil then
        local ok, sig = call(FPPlanStale.signature, boundary)
        settings.boundarySig = ok and sig or nil
    end
end

-- (1.3.7.8) véhicule loin de sa part du plan rangé (remis au magasin par le jeu, déplacé à la main) : true, distance.
-- La reprise ne prend alors pas le champ le plus proche du véhicule : départ habituel par la route vers sa destination,
-- le point retenu est repris à l'arrivée. Plan ou part introuvable : false (rien de changé).
FPPlanStale.FAR_FROM_PLAN = 60 -- m entre le tracteur et la ligne la plus proche de sa part
function FPPlanStale.farFromPlan(vehicle, key, vid)
    if FPPlanStore == nil or key == nil or vehicle == nil or vehicle.components == nil or vehicle.components[1] == nil then
        return false
    end
    local plan, settings = FPPlanStore.get(key)
    if plan == nil or plan.perVehicle == nil then
        return false
    end
    local work = settings ~= nil and settings.fpWork or nil
    local r = work ~= nil and work.range ~= nil and work.range[vid] or nil
    local part = r ~= nil and r.part or vid
    local pv = plan.perVehicle[part]
    local wps = pv ~= nil and pv.waypoints or nil
    if type(wps) ~= "table" or #wps < 2 then
        return false
    end
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local best = nil
    for i = 2, #wps do
        local d = segDist(x, z, wps[i - 1], wps[i])
        if best == nil or d < best then
            best = d
        end
    end
    return best ~= nil and best > FPPlanStale.FAR_FROM_PLAN, best
end

return FPPlanStale
