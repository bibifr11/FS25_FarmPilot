-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkResume.lua
-- Mode Autonome, travail du sol avec notre plan : reprise EXACTE (17/11/2026).
--
-- Règles :
-- - Rechargement de la partie (règle impérative) : étape « fieldwork » (ADResumeStage, clé #fpAutoStage) avec la clé
--   du plan, la part du véhicule, l'index du point et l'état de la tâche ; au départ suivant le travail reprend
--   EXACTEMENT au même index du même plan (plan rangé dans FarmPilot_Plans.xml avec la partie ; sinon recalculé à
--   l'identique, même entrée = même plan) ; (18/11) plan rangé d'un autre champ ou d'un autre contour : périmé,
--   jeté, nouveau plan du bon champ (FieldPlanStale.lua).
-- - Bouton Marche/Arrêt : l'arrêt note l'étape (AutonomousResumeButton.lua : noteStop) en gardant l'index, la tâche
--   est arrêtée sur place ; la marche reprend au même index. Clic droit (« Reprendre au début ») : étape et points
--   retenus oubliés, le travail repart au point 1 de la part.
-- - Plein de carburant au champ : au retour (fin de l'étape « back » d'AutonomousFuel.lua), reprise au point retenu
--   au lieu de relancer Courseplay.
-- - Pas sur le champ au rechargement : départ habituel ; à l'arrivée, le point retenu dans le plan est repris.
--
-- Branché par : ADResumeStage.register (au chargement de ce fichier) ; une ligne dans AutonomousFuel.lua
-- (handleStage, retour du plein : afterRefill) et dans AutonomousResumeButton.lua (restartFromStart : forgetProgress).
-- Chargé par register.lua après AutonomousFieldWorkTeam.lua (et après AutonomousResumeStage.lua).
-- ============================================================================================================

local trace = ADFieldWorkMode.trace
local nameOf = ADFieldWorkMode.nameOf

-- ------------------------------------------------------------------------------------------------------------
-- Outils : données de l'étape « index;état;part;clé[;empreinte] » (champs échappés : % et ;)
-- ------------------------------------------------------------------------------------------------------------
local function esc(s)
    return (string.gsub(tostring(s), "[%%;]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

local function unesc(s)
    return (string.gsub(s, "%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

function ADFieldWorkMode.encodeStage(index, state, vid, key, hash)
    local parts = { esc(index), esc(state), esc(vid), esc(key) }
    if hash ~= nil and hash ~= "" then
        parts[5] = esc(hash) -- (17/11) 5e champ : empreinte du plan (FieldPlanShown.lua : plan remplacé = index oublié)
    end
    return table.concat(parts, ";")
end

function ADFieldWorkMode.decodeStage(data)
    local parts = {}
    for p in string.gmatch(tostring(data or "") .. ";", "([^;]*);") do
        parts[#parts + 1] = unesc(p)
    end
    if #parts < 4 then
        return nil
    end
    local index = tonumber(parts[1])
    if index == nil or parts[3] == "" or parts[4] == "" then
        return nil
    end
    return { index = math.max(1, math.floor(index)), state = parts[2], vid = parts[3], key = parts[4], hash = parts[5] ~= "" and parts[5] or nil }
end

-- ------------------------------------------------------------------------------------------------------------
-- Étape « fieldwork »
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.stageData(vehicle, mode)
    local ctx = mode.fieldWorkCtx
    if mode.fieldWorkStage == nil or ctx == nil or ctx.key == nil or ctx.vid == nil then
        return nil
    end
    local index, state = ctx.startIndex or 1, "plan"
    if mode.fieldWorkStage == "work" and ctx.task ~= nil then
        ADFieldWorkMode.noteProgress(ctx, ctx.task)
        index = ctx.index or index
        local ok, s = FarmPilotCall(ctx.task.getState or function() return "work" end, ctx.task)
        state = ok and tostring(s) or "work"
    end
    return ADFieldWorkMode.encodeStage(index, state, ctx.vid, ctx.key, FPPlanShown ~= nil and FPPlanShown.stageHash(ctx.key) or nil)
end

-- [FP-DEBUT Reprise-hors-champ-route 1.5.2.4]
-- (1/12 20h11, 1.5.2.0, REX 4-070 GT + broyeur, vigne 249) remis en marche sur la route, de l'autre côté du muret :
-- reprise au point le plus proche (33 m), « tracteur hors du champ et de sa bordure », aucun chemin (muret), bloqué
-- sur place à chaque relance. Hors du contour du champ à plus de RESUME_OFF_FIELD m : pas de reprise sur place,
-- départ habituel par la route vers le champ, le point reste retenu et repris à l'arrivée.
ADFieldWorkMode.RESUME_OFF_FIELD = 6

-- distance (m) du véhicule au contour s'il est dehors, 0 dedans, nil si illisible
function ADFieldWorkMode.offFieldDist(vehicle, boundary)
    if boundary == nil or #boundary < 3 or vehicle == nil or vehicle.components == nil or vehicle.components[1] == nil
        or FPPlanGeometry == nil or FPPlanGeometry.inside == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    if FPPlanGeometry.inside(boundary, x, z) then
        return 0
    end
    local best = math.huge
    for i = 1, #boundary do
        local a, b = boundary[i], boundary[i % #boundary + 1]
        local dx, dz = b.x - a.x, b.z - a.z
        local l2 = dx * dx + dz * dz
        local t = l2 > 1e-9 and math.max(0, math.min(1, ((x - a.x) * dx + (z - a.z) * dz) / l2)) or 0
        local qx, qz = a.x + dx * t - x, a.z + dz * t - z
        best = math.min(best, math.sqrt(qx * qx + qz * qz))
    end
    return best
end
-- [FP-FIN Reprise-hors-champ-route 1.5.2.4]

-- (ADResumeStage) true si le travail a repris
function ADFieldWorkMode.resumeStage(mode, data)
    if not ADFieldWorkMode.available() or ADFieldWorkMode.sourceSetting() == ADFieldWorkMode.SOURCE_CP then
        return false
    end
    local vehicle = mode.vehicle
    local d = ADFieldWorkMode.decodeStage(data)
    if d == nil then
        trace("%s : étape « fieldwork:%s » illisible : départ habituel", nameOf(vehicle), tostring(data))
        return false
    end
    if ADFieldWorkMode.soilProfile(vehicle) == nil then
        trace("%s : reprise du plan « %s » : plus d'outil de travail du sol attelé : départ habituel", nameOf(vehicle), d.key)
        return false
    end
    local field, fieldNum, boundary = ADFieldWorkMode.fieldOf(vehicle)
    if field == nil then
        trace("%s : reprise du plan « %s » : pas sur le champ : départ habituel, le point %d reste retenu", nameOf(vehicle), d.key, d.index)
        return false
    end
    -- (1.3.7.8) remis au magasin par le jeu (ou déplacé) : loin de son plan, le champ le plus proche n'est pas le sien
    if FPPlanStale ~= nil and FPPlanStale.farFromPlan ~= nil then
        local okFar, far, dist = FarmPilotCall(FPPlanStale.farFromPlan, vehicle, d.key, d.vid)
        if okFar and far then
            trace("%s : reprise du plan « %s » : tracteur à %.0f m de son plan (remis au magasin ou déplacé) : pas sur son champ, départ habituel par la route, le point %d reste retenu",
                nameOf(vehicle), d.key, dist or 0, d.index)
            return false
        end
    end
    -- [Reprise-hors-champ-route 1.5.2.4] hors du champ (sur la route…) : départ par la route, point retenu
    local okOff, off = FarmPilotCall(ADFieldWorkMode.offFieldDist, vehicle, boundary)
    if okOff and off ~= nil and off > ADFieldWorkMode.RESUME_OFF_FIELD then
        trace("%s : reprise du plan « %s » : tracteur hors du champ, à %.0f m du contour : départ par la route vers le champ, le point %d reste retenu",
            nameOf(vehicle), d.key, off, d.index)
        return false
    end
    if not ADResumeStage.activate(mode) then
        return false
    end
    local why = (ADResumeButton ~= nil and ADResumeButton.why) or "partie rechargée"
    if FPPlanShown ~= nil then FPPlanShown.checkStage(d, nameOf(vehicle)) end -- (17/11) plan remplacé depuis l'arrêt : index oublié
    local opts = { key = d.key, vid = d.vid, index = d.index, why = why }
    if FPPlanStale ~= nil and FPPlanStale.checkOpts(vehicle, opts, fieldNum, boundary, d.key, d.vid, d.index) then -- (18/11) plan d'un autre champ ou contour : jeté, voir FieldPlanStale.lua
        trace("%s : %s pendant le plan « %s » (part %s, %s) : plan périmé, reprise sur le nouveau plan du champ %s", nameOf(vehicle), why, d.key, d.vid,
            d.state, tostring(fieldNum))
    else
        trace("%s : %s pendant le plan « %s » (part %s, %s) : reprise %s", nameOf(vehicle), why, d.key, d.vid, d.state,
            d.index ~= nil and ("exacte au point " .. tostring(d.index)) or "sur le nouveau plan")
    end
    local taken = ADFieldWorkMode.onArrival(mode, opts)
    if not taken then
        -- AutoDrive est en marche, mode remis à zéro : arrêt et attente plutôt qu'un départ ailleurs
        ADFieldWorkMode.stopAndWait(mode)
    end
    return true
end

if ADResumeStage ~= nil and ADResumeStage.register ~= nil then
    ADResumeStage.register("fieldwork", {
        stage = function(vehicle, mode)
            return ADFieldWorkMode.stageData(vehicle, mode)
        end,
        resume = function(mode, data)
            return ADFieldWorkMode.resumeStage(mode, data)
        end,
    })
end

-- ------------------------------------------------------------------------------------------------------------
-- Retour du plein de carburant (hook ADFuelRun.handleStage, étape « back ») : true si notre plan reprend
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.afterRefill(mode)
    return ADFieldWorkMode.onArrival(mode, { why = "retour du plein" })
end

-- ------------------------------------------------------------------------------------------------------------
-- Clic droit « Reprendre au début » (hook ADResumeButton.restartFromStart)
-- ------------------------------------------------------------------------------------------------------------
function ADFieldWorkMode.restartFromStart(vehicle)
    if FPPlanStore == nil then
        return
    end
    local ok, err = FarmPilotCall(ADFieldWorkMode.forgetProgress, vehicle)
    if not ok then
        trace("ERREUR reprendre au début : %s", tostring(err))
    end
end
