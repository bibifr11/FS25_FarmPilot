-- [morceau] Run : exécution de la marche arrière. Suite de AutonomousHeaderBackIn.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderBackIn -- [morceau]
local nameOf, log, unit = fpp.nameOf, fpp.log, fpp.unit -- [morceau]

-- en route vers le champ, rien de dégagé près du bout : la route du tracteur continue sur le chemin jusqu'au point
-- d'où il reculera ; true = route changée
function ADHeaderFlow.backInTry(mode, job, wayPoints, current)
    if not ADHeaderFlow.BACKIN or ADHeaderBackInTask == nil then
        return false
    end
    local t = mode.vehicle
    local ok, plan, why, code = FarmPilotCall(ADHeaderFlow.backInPlan, t, job, wayPoints, current)
    if not ok then
        log("ERREUR marche arrière dans l'entrée du champ : %s", tostring(plan))
        return false
    end
    -- (17/11, Champ 7 : poteau au bord du chemin là où passe le nez du tracteur) refusée juste après l'entrée : la
    -- même marche arrière est essayée plus loin le long du champ, tous les BACKIN_SLIDE_STEP m
    if plan == nil and code == nil and ADHeaderFlow.BACKIN_SLIDE_MAX > 0 then
        log("%s : pas de marche arrière juste après l'entrée du champ (%s), essai plus loin le long du champ", nameOf(t), tostring(why))
        local slide = ADHeaderFlow.BACKIN_SLIDE_STEP
        while slide <= ADHeaderFlow.BACKIN_SLIDE_MAX do
            local okS, planS, whyS = FarmPilotCall(ADHeaderFlow.backInPlan, t, job, wayPoints, current, slide)
            if okS and planS ~= nil then
                log("%s : marche arrière possible %.0f m plus loin le long du champ", nameOf(t), slide)
                plan = planS
                break
            end
            log("%s : %.0f m plus loin : non (%s)", nameOf(t), slide, tostring(okS and whyS or planS))
            if okS and type(whyS) == "string" and whyS:find("chemin trop court", 1, true) then
                break
            end
            slide = slide + ADHeaderFlow.BACKIN_SLIDE_STEP
        end
    end
    if plan == nil then
        log("%s : pas de marche arrière dans l'entrée du champ (%s)", nameOf(t), tostring(why))
        -- (16/11) champ fermé par un objet fixe, ou cadre de la barre du côté du champ : la barre en travers du chemin
        -- (AutonomousHeaderCross.lua)
        if (code == "closed" or code == "frameSide") and ADHeaderFlow.crossTry ~= nil then
            return ADHeaderFlow.crossTry(mode, job, wayPoints, current)
        end
        return false
    end
    for k = #wayPoints, plan.j + 1, -1 do
        wayPoints[k] = nil
    end
    for _, p in ipairs(ADHeaderFlow.backInRoute(plan)) do
        wayPoints[#wayPoints + 1] = p
    end
    mode.headerBackIn = plan
    job.fieldSpot = { x = plan.entrance.x, z = plan.entrance.z } -- les autres endroits sont cherchés autour de l'entrée
    log("%s : bout de la route encombré côté barre, la remorque sera reculée dans le champ %.0f m après l'entrée (cadre à %.1f m du chemin, virage de %.0f° pour la moissonneuse) ; arrêt %.0f m après l'entrée, décalé de %.1f m vers le champ",
        nameOf(t), plan.past, plan.depth, plan.turn, plan.stop, plan.bias)
    return true
end

-- au bout de sa route : true = la marche arrière est lancée
function ADHeaderFlow.startBackIn(mode, job)
    local plan = mode.headerBackIn
    mode.headerBackIn = nil
    if plan == nil or job.phase ~= "deliver" or ADHeaderBackInTask == nil then
        return false
    end
    local t = mode.vehicle
    job.backInPlan = plan
    mode.headerStage = "backIn"
    mode.headerTask = ADHeaderBackInTask:new(t, job.trailer, plan)
    t.ad.taskModule:addTask(mode.headerTask)
    -- (16/11) même marche arrière pour la barre en travers du chemin (AutonomousHeaderCross.lua), autre message
    AutonomousMode.message(t, ADMessagesManager.messageTypes.INFO, 8000, plan.cross and "AD_autonomous_headerCross" or "AD_autonomous_headerBackIn")
    return true
end

local REASONS = { noTrailer = "pas de remorque à pousser", jackknife = "tracteur et remorque trop de travers",
    blocked = "quelque chose derrière la remorque", timeout = "pas finie à temps", badStart = "tracteur pas en place sur le chemin",
    stuck = "bloquée sans avancer (objet fixe)" }

-- marche arrière finie (result : voir Tasks/HeaderBackInTask.lua)
function ADHeaderFlow.backInDone(mode, job, result)
    local t = mode.vehicle
    local plan = job.backInPlan
    job.backInPlan = nil
    if t.ad.isStoppingWithError or plan == nil then
        job.cancelled = true
        ADHeaderFlow.stopHere(mode, nil)
        return
    end
    local why = nil
    if result ~= "ok" then
        why = REASONS[result] or tostring(result)
    else
        local lane, laneWhy = ADHeaderFlow.backInLane(plan, ADAutonomousManager.frontHitch(job.combine, job.header, true))
        if lane == nil then
            why = laneWhy
        else
            job.backIn = lane
            job.sideBlocked = nil
            log("%s : remorque reculée %s, cadre de la barre à %.0f° du chemin ; la moissonneuse lâchera la route %.0f m %s l'entrée",
                nameOf(t), plan.cross and "en travers du chemin" or "dans l'entrée du champ", lane.turn, math.abs(lane.handover), lane.handover < 0 and "avant" or "après")
        end
    end
    if why ~= nil then
        local what = plan.cross and "barre en travers du chemin" or "marche arrière dans l'entrée du champ"
        log("%s : %s pas réussie (%s)", nameOf(t), what, why)
        if result == "badStart" then
            -- rien n'a bougé : l'endroit est jugé comme d'habitude
            if ADHeaderFlow.onArrival(mode, job) then
                return
            end
        else
            -- (16/11) l'endroit est encombré : la place prévue de la remorque aussi (bloquée par un objet fixe)
            if result == "stuck" and ADHeaderFlow.rejectPlace ~= nil then
                ADHeaderFlow.rejectPlace(job, plan.frame.x, plan.frame.z)
            end
            if ADHeaderFlow.moveOn(mode, job, what .. " pas réussie", true) then
                return
            end
        end
    end
    ADHeaderFlow.tractorWait(mode, job)
end

-- ------------------------------------------------------------------------------------------------------------
-- Moissonneuse : par le réseau jusqu'au chemin, puis la courbe jusqu'au cadre
-- ------------------------------------------------------------------------------------------------------------
-- la moissonneuse est encore avant l'endroit où elle lâche la route : elle y va par le réseau (point renvoyé)
function ADHeaderFlow.backInBefore(v, job)
    local lane = job ~= nil and job.backIn or nil
    if lane == nil or lane.targetId == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    if (x - lane.jx) * lane.ux + (z - lane.jz) * lane.uz >= lane.handover - 2 then
        return nil
    end
    return ADGraphManager:getWayPointById(lane.targetId)
end

-- en route vers la barre : true = sur le chemin, la route est lâchée. Dès l'endroit prévu si la courbe jusqu'au cadre
-- existe d'où elle est ; sinon (pas encore dans l'axe du chemin) elle continue sa route et la courbe est recalculée,
-- au plus tard jusqu'au début du virage
function ADHeaderFlow.backInHandover(mode, job, task)
    local lane = job.backIn
    local v = mode.vehicle
    local node = v.components[1].node
    local x, _, z = getWorldTranslation(node)
    local ox, oz = x - lane.jx, z - lane.jz
    local along = ox * lane.ux + oz * lane.uz
    if along < lane.handover or math.abs(ox * lane.uz - oz * lane.ux) > ADHeaderFlow.BACKIN_HANDOVER_SIDE then
        return false
    end
    local late = along >= (lane.latest or lane.handover)
    if not late and lane.nextTry ~= nil and (g_time or 0) < lane.nextTry then
        return false
    end
    lane.nextTry = (g_time or 0) + ADHeaderFlow.BACKIN_RETRY
    local fx, _, fz = localDirectionToWorld(node, 0, 0, 1)
    fx, fz = unit(fx, fz)
    local path = nil
    if fx ~= nil then
        path = ADHeaderFlow.backInPath(lane, x, z, fx, fz, ADAutonomousManager.frontHitch(job.combine, job.header, true))
    end
    if path == nil and not late then
        return false
    end
    lane.path = path
    log("%s : sur le chemin avant la barre (%.0f m %s l'entrée), on lâche la route pour la courbe jusqu'au cadre%s", nameOf(v),
        math.abs(along), along < 0 and "avant" or "après", path == nil and " (pas de courbe d'ici)" or "")
    task:finished()
    return true
end

-- chemin tout prêt de la tâche d'attelage (FetchToolTask.lua : presetPath) : la courbe d'où est la moissonneuse
-- jusque devant le cadre ; nil : recherche de chemin
function ADHeaderFlow.backInCurve(vehicle, job, hitch)
    local lane = job ~= nil and job.backIn or nil
    if lane == nil or hitch == nil then
        return nil
    end
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local fx, _, fz = localDirectionToWorld(vehicle.components[1].node, 0, 0, 1)
    fx, fz = unit(fx, fz)
    if fx == nil then
        return nil
    end
    local path, c, slant, final = ADHeaderFlow.backInPath(lane, x, z, fx, fz, hitch)
    if path == nil then
        -- celle calculée en lâchant la route, quelques mètres plus tôt
        path = lane.path
        lane.path = nil
        if path == nil then
            log("%s : pas de courbe d'ici jusqu'au cadre de la barre, recherche de chemin", nameOf(vehicle))
            return nil
        end
        log("%s : courbe jusque devant le cadre de la barre, celle calculée en lâchant la route", nameOf(vehicle))
        return path
    end
    lane.path = nil
    log("%s : courbe jusque devant le cadre de la barre (%.0f° puis %.0f°, %.1f m ; arrivée à %.1f m du cadre, %d° de biais)", nameOf(vehicle),
        math.deg(c.arc1), math.deg(c.arc2), c.length, final, slant)
    return path
end
