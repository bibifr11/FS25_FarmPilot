-- [morceau] Field : places dans le champ. Suite de AutonomousHeaderYard.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderYard -- [morceau]
local nameOf, log, unit, refNode, nearestWayPointId, refusedText = fpp.nameOf, fpp.log, fpp.unit, fpp.refNode, fpp.nearestWayPointId, fpp.refusedText -- [morceau]
local spotsText = fpp.spotsText -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- (26/11) Dernier recours : place dans le champ à récolter
-- ------------------------------------------------------------------------------------------------------------
-- (x, z) est permis pour un trajet de la remorque porte-barre ou de la moissonneuse vers sa barre : partout sauf sur
-- la terre d'un autre champ de la carte que celui à récolter ; les premiers mètres autour du départ restent permis
function ADHeaderFlow.fieldArea(job, v)
    local sx, sz = nil, nil
    if v ~= nil and v.components ~= nil and v.components[1] ~= nil then
        local wx, _, wz = getWorldTranslation(v.components[1].node)
        sx, sz = wx, wz
    end
    return function(x, z)
        if not ADHeaderFlow.isOtherField(job, x, z) or ADHeaderFlow.isBareFieldOk(x, z) then
            return true
        end
        return sx ~= nil and MathUtil.vector2Length(x - sx, z - sz) < ADHeaderFlow.FIELD_NEAR_START
    end
end

-- la culture du champ à récolter ne compte pas en (x, z)
function ADHeaderFlow.fieldCropFree(job)
    return function(x, z)
        return ADHeaderFlow.isTargetField(job, x, z)
    end
end

-- règles du trajet de la moissonneuse vers sa barre posée sur la remorque (Modes/AutonomousHeader.lua,
-- startFetchAttach ; lues par Tasks/FetchToolTask.lua) : jamais sur un autre champ ; remorque dans le champ à
-- récolter : sa culture ne compte pas
function ADHeaderFlow.fetchRules(task, job)
    if not ADHeaderFlow.FIELD_SPOT or task == nil or job == nil or job.phase ~= "deliver"
        or ADHeaderFlow.hasTargetField == nil or not ADHeaderFlow.hasTargetField(job) then
        return
    end
    task.area = ADHeaderFlow.fieldArea(job, job.combine)
    -- (lu sur place aussi : la remorque est dans le champ même si job.inField a été perdu)
    if job.inField or job.yardCropOk or ADHeaderFlow.parkedInField(job, job.trailer) then
        task.cropFree = ADHeaderFlow.fieldCropFree(job)
    elseif job.combine ~= nil and job.combine.ad ~= nil then
        job.combine.ad.fpCropFree = nil -- remorque ressortie du champ : la culture compte de nouveau
    end
end

-- v est dans le champ à récolter (champ connu seulement)
function ADHeaderFlow.inTargetField(job, v)
    if job == nil or v == nil or v.components == nil or v.components[1] == nil or v.components[1].node == nil
        or ADHeaderFlow.hasTargetField == nil or not ADHeaderFlow.hasTargetField(job) then
        return false
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    return ADHeaderFlow.isTargetField(job, x, z)
end

-- v est posé dans le champ à récolter, hors du réseau (un chemin du réseau qui traverse la terre du champ ne compte
-- pas : de là il repart par le réseau comme d'habitude)
function ADHeaderFlow.parkedInField(job, v)
    if not ADHeaderFlow.inTargetField(job, v) then
        return false
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    local id = nearestWayPointId(x, z)
    local wp = id ~= nil and ADGraphManager:getWayPointById(id) or nil
    return wp == nil or MathUtil.vector2Length(wp.x - x, wp.z - z) > ADHeaderFlow.FIELD_OFF_ROAD
end

-- barre attelée dans le champ à récolter : la moissonneuse rejoint le début de son plan d'où elle est, la culture de
-- son champ ne compte pas pendant FIELD_START_TIME ms au plus
if ADFrontFlow ~= nil and ADFrontFlow.afterFetch ~= nil then
    local baseAfterFetch = ADFrontFlow.afterFetch
    function ADFrontFlow.afterFetch(mode, tool)
        local v = mode.vehicle
        local job = v.ad ~= nil and v.ad.fpHeaderJob or nil
        if ADHeaderFlow.FIELD_SPOT and job ~= nil and job.combine == v and job.header == tool and tool ~= nil then
            local ok, inside = FarmPilotCall(ADHeaderFlow.inTargetField, job, v)
            if ok and inside and (job.inField or ADHeaderFlow.parkedInField(job, job.trailer)) then
                v.ad.fpCropFree = { fn = ADHeaderFlow.fieldCropFree(job), job = job, untilTime = (g_time or 0) + ADHeaderFlow.FIELD_START_TIME }
            end
        end
        return baseAfterFetch(mode, tool)
    end
end

-- places dans le champ à récolter autour de (cx, cz), sens d'arrivée (fx, fz) : liste (vide : aucune), refus
local function findFieldSpots(t, job, cx, cz, fx, fz)
    -- le côté du cadre est jugé comme il le sera une fois la remorque dans le champ
    local before = job.inField
    job.inField = true
    local call = ADHeaderFlow.spreadRun ~= nil and pcall or FarmPilotCall -- (pause du calcul étalé : pas une erreur)
    local ok, spots, refused = call(ADHeaderFlow.findYardSpots, t, job, cx, cz, fx, fz, true)
    job.inField = before
    if not ok and ADHeaderFlow.isSpreadPause ~= nil and ADHeaderFlow.isSpreadPause(spots) then
        error(spots, 0) -- (27/12) calcul étalé : la suite à l'image suivante (AutonomousHeaderSpotSpread.lua)
    end
    if not ok then
        log("%s : ERREUR places dans le champ à récolter : %s", nameOf(t), tostring(spots))
        return {}, {}
    end
    return spots, refused
end

-- le tracteur va aux places dans le champ à récolter, une par une
local function startFieldSpot(mode, job, spots)
    local t = mode.vehicle
    job.fieldSpots = nil
    job.inField = true
    job.backIn = nil
    t.ad.fpCropFree = { fn = ADHeaderFlow.fieldCropFree(job), job = job, untilTime = (g_time or 0) + ADHeaderFlow.FIELD_HOLD_TIME }
    AutonomousMode.message(t, ADMessagesManager.messageTypes.INFO, 8000, "AD_autonomous_headerInField")
    mode.headerStage = "yard"
    -- (28/11, essai 1.4.0.0 champ 7 : place (-394, -49) cap -23° à 9 m du bout de la route, le tracteur y est entré
    -- tout droit cap opposé : remorque à l'envers, cadre côté culture, la Lexion a attelé dos au champ) : fin de pose
    -- en ligne droite dans le champ, dans le sens de la place ; arrivée à l'envers refusée (ADHeaderPlaceTask)
    for _, sp in ipairs(spots) do
        if sp.straight == nil and sp.dirX ~= nil then
            for _, len in ipairs(ADHeaderFlow.FIELD_STRAIGHT) do
                local ok = true
                local along = 0
                while ok and along <= len + 0.001 do
                    if not ADHeaderFlow.isTargetField(job, sp.x - sp.dirX * along, sp.z - sp.dirZ * along) then
                        ok = false
                    end
                    along = along + 2
                end
                if ok then
                    sp.straight = len
                    break
                end
            end
        end
    end
    local task = ADHeaderPlaceTask:new(t, job.combine, job.header, job.trailer, spots)
    task.checkHeading = true
    task.label = "va poser la remorque dans le champ à récolter"
    task.i18n = "$l10n_AD_task_autonomous_headerInField;"
    task.area = ADHeaderFlow.fieldArea(job, t)
    mode.headerTask = task
    t.ad.taskModule:addTask(task)
end

local function fieldSpotAllowed(job)
    return ADHeaderFlow.FIELD_SPOT and job.phase == "deliver" and not job.fieldSpotTried
        and ADHeaderFlow.hasTargetField ~= nil and ADHeaderFlow.hasTargetField(job)
end
ADHeaderFlow.fieldSpotAllowed = fieldSpotAllowed

-- la remorque est déjà dans le champ à récolter et l'endroit ne va pas (côté du cadre encombré, ou la moissonneuse
-- n'arrive pas jusqu'à la barre) : elle n'en ressort pas en ligne droite à travers la culture. Autre place dans le
-- champ, FIELD_MOVES fois au plus (trajet calculé) ; sinon elle reste là et la moissonneuse vient la prendre.
local function fieldMoveOn(mode, job, why, plain)
    local t = mode.vehicle
    local text = plain and tostring(why) or string.format("côté de la barre encombré (%s)", tostring(why))
    job.inField = true
    job.backIn = nil
    job.fieldSpots = nil
    ADHeaderFlow.rejectSpot(job, t)
    if (job.fieldMoves or 0) < ADHeaderFlow.FIELD_MOVES then
        job.fieldMoves = (job.fieldMoves or 0) + 1
        local x, _, z = getWorldTranslation(refNode(t))
        local fx, _, fz = localDirectionToWorld(refNode(t), 0, 0, 1)
        local spots, refused = findFieldSpots(t, job, x, z, fx, fz)
        if #spots > 0 then
            log("%s : %s, autre place dans le champ à récolter : %s", nameOf(t), text, spotsText(spots))
            startFieldSpot(mode, job, spots)
            return true
        end
        log("%s : %s, pas d'autre place dans le champ à récolter à moins de %.0f m (%s)", nameOf(t), text, ADHeaderFlow.FIELD_RADIUS, refusedText(refused))
    end
    log("%s : %s, la remorque reste dans le champ à récolter", nameOf(t), text)
    AutonomousMode.message(t, ADMessagesManager.messageTypes.WARN, 10000, "AD_autonomous_headerSideBlocked")
    return false
end

-- arrivé, côté de la barre encombré (AutonomousHeaderSpot.lua, moveOn) ; true : le tracteur va poser la remorque
-- dans le champ à récolter
function ADHeaderFlow.fieldSpotTry(mode, job, why)
    if not fieldSpotAllowed(job) then
        return false
    end
    job.fieldSpotTried = true
    local t = mode.vehicle
    local x, _, z = getWorldTranslation(refNode(t))
    local cx, cz = x, z
    if job.fieldSpot ~= nil then
        cx, cz = job.fieldSpot.x, job.fieldSpot.z
    end
    local fx, _, fz = localDirectionToWorld(refNode(t), 0, 0, 1)
    local spots, refused = findFieldSpots(t, job, cx, cz, fx, fz)
    if #spots == 0 then
        log("%s : %s, pas de place dans le champ à récolter à moins de %.0f m (%s)", nameOf(t), tostring(why), ADHeaderFlow.FIELD_RADIUS, refusedText(refused))
        return false
    end
    job.spotMoves = (job.spotMoves or 0) + 1
    log("%s : %s, remorque posée dans le champ à récolter : %s", nameOf(t), tostring(why), spotsText(spots))
    startFieldSpot(mode, job, spots)
    return true
end

-- route coupée YARD_LEAD m avant le point le plus proche de la place (x, z) ; rend les m coupés
local function cutRouteBefore(wayPoints, current, x, z)
    local n = #wayPoints
    local minIndex = math.max(2, (current or 1) + ADHeaderFlow.MIN_AHEAD)
    local k, bestD = n, math.huge
    for i = minIndex, n do
        local d = MathUtil.vector2Length(wayPoints[i].x - x, wayPoints[i].z - z)
        if d < bestD then
            k, bestD = i, d
        end
    end
    local cut = k
    local back = 0
    while cut > minIndex and back < ADHeaderFlow.YARD_LEAD do
        back = back + MathUtil.vector2Length(wayPoints[cut].x - wayPoints[cut - 1].x, wayPoints[cut].z - wayPoints[cut - 1].z)
        cut = cut - 1
    end
    local fromEnd = 0
    for i = n, cut + 1, -1 do
        fromEnd = fromEnd + MathUtil.vector2Length(wayPoints[i].x - wayPoints[i - 1].x, wayPoints[i].z - wayPoints[i - 1].z)
        wayPoints[i] = nil
    end
    return fromEnd
end

-- au départ, rien le long de la route ni hors de la route (AutonomousHeaderSpot.lua, checkRouteStop), avant toute
-- marche arrière de la remorque ; true : place trouvée dans le champ à récolter, la route est coupée avant elle
function ADHeaderFlow.fieldOnRoute(mode, job, wayPoints, current)
    if not fieldSpotAllowed(job) then
        return false
    end
    job.fieldSpotTried = true
    local t = mode.vehicle
    local n = #wayPoints
    local e = wayPoints[n]
    local rdx, rdz = unit(e.x - wayPoints[n - 1].x, e.z - wayPoints[n - 1].z)
    job.fieldAxis = { x = e.x, z = e.z, dx = rdx, dz = rdz } -- (27/12) d'abord en face du chemin (AutonomousHeaderFieldAxis.lua)
    local spots, refused = findFieldSpots(t, job, e.x, e.z, rdx, rdz)
    if #spots == 0 then
        log("%s : pas de place dans le champ à récolter à moins de %.0f m du bout (%s)", nameOf(t), ADHeaderFlow.FIELD_RADIUS, refusedText(refused))
        return false
    end
    job.fieldSpot = job.fieldSpot or { x = e.x, z = e.z }
    local fromEnd = nil
    if spots[1].axis and ADHeaderFlow.fieldAxisCut ~= nil then
        fromEnd = ADHeaderFlow.fieldAxisCut(t, wayPoints, current, spots[1])
    end
    fromEnd = fromEnd or cutRouteBefore(wayPoints, current, spots[1].x, spots[1].z)
    job.fieldSpots = spots
    mode.headerStopBefore = fromEnd
    log("%s : rien de dégagé au bord du champ, remorque posée dans le champ à récolter : %s ; arrêt %.0f m avant le bout, puis y va",
        nameOf(t), spotsText(spots), fromEnd)
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Au départ : rien le long de la route (AutonomousHeaderSpot.lua, checkRouteStop)
-- ------------------------------------------------------------------------------------------------------------
-- true : place trouvée, la route est coupée avant elle (le tracteur y va en arrivant)
-- (26/11 soir) Place hors de la route : couloir court pour la moissonneuse devant le cadre (YARD_SHORT, comme dans le
-- champ) ; aucune place sans toucher de culture : nouvelle recherche où ce couloir peut mordre le bord du champ à
-- récolter (YARD_TARGET_CROP), la remorque elle-même reste hors de toute culture. false = comme avant.
ADHeaderFlow.YARD_SHORT = true
ADHeaderFlow.YARD_TARGET_CROP = true
local baseFindYardSpots = ADHeaderFlow.findYardSpots
function ADHeaderFlow.findYardSpots(t, job, cx, cz, refDx, refDz, inField)
    if inField or job == nil then
        return baseFindYardSpots(t, job, cx, cz, refDx, refDz, inField)
    end
    -- (27/12) hors du champ : champ reconnu à ses numéros seulement (onTargetGround), la moissonneuse ne se met pas
    -- dans la culture dos au champ pour une barre posée sur l'herbe
    job.yardNumbersOnly = true
    job.yardShort = ADHeaderFlow.YARD_SHORT or nil
    job.yardCropOk = nil
    local spots, refused = baseFindYardSpots(t, job, cx, cz, refDx, refDz, inField)
    if #spots == 0 and ADHeaderFlow.YARD_TARGET_CROP and job.phase == "deliver"
        and ADHeaderFlow.hasTargetField ~= nil and ADHeaderFlow.hasTargetField(job) then
        job.yardCropOk = true
        local more, moreRefused = baseFindYardSpots(t, job, cx, cz, refDx, refDz, inField)
        if #more > 0 then
            log("%s : aucune place hors de la route sans toucher la culture (%s) : la moissonneuse mordra le bord du champ à récolter pour prendre sa barre",
                nameOf(t), refusedText(refused))
            job.yardNumbersOnly = nil
            return more, moreRefused
        end
        job.yardCropOk = nil
    end
    job.yardNumbersOnly = nil
    if #spots == 0 then
        job.yardShort = nil
    end
    return spots, refused
end

function ADHeaderFlow.yardOnRoute(mode, job, wayPoints, current)
    if not ADHeaderFlow.YARD or job.phase ~= "deliver" or job.yardTried then
        return false
    end
    local t = mode.vehicle
    local n = #wayPoints
    local e = wayPoints[n]
    local rdx, rdz = unit(e.x - wayPoints[n - 1].x, e.z - wayPoints[n - 1].z)
    local spots, refused = ADHeaderFlow.findYardSpots(t, job, e.x, e.z, rdx, rdz)
    if #spots == 0 then
        job.yardTried = true -- (pas la peine de chercher de nouveau en arrivant)
        log("%s : pas de place hors de la route à moins de %.0f m du bout (%s)", nameOf(t), ADHeaderFlow.YARD_RADIUS, refusedText(refused))
        return false
    end
    job.fieldSpot = job.fieldSpot or { x = e.x, z = e.z }
    -- point de route le plus proche de la 1re place, puis YARD_LEAD m avant
    local first = spots[1]
    local minIndex = math.max(2, (current or 1) + ADHeaderFlow.MIN_AHEAD)
    local k, bestD = n, math.huge
    for i = minIndex, n do
        local d = MathUtil.vector2Length(wayPoints[i].x - first.x, wayPoints[i].z - first.z)
        if d < bestD then
            k, bestD = i, d
        end
    end
    local cut = k
    local back = 0
    while cut > minIndex and back < ADHeaderFlow.YARD_LEAD do
        back = back + MathUtil.vector2Length(wayPoints[cut].x - wayPoints[cut - 1].x, wayPoints[cut].z - wayPoints[cut - 1].z)
        cut = cut - 1
    end
    local fromEnd = 0
    for i = n, cut + 1, -1 do
        fromEnd = fromEnd + MathUtil.vector2Length(wayPoints[i].x - wayPoints[i - 1].x, wayPoints[i].z - wayPoints[i - 1].z)
        wayPoints[i] = nil
    end
    job.yardSpots = spots
    mode.headerStopBefore = fromEnd
    log("%s : rien de dégagé le long de la route, place hors de la route près du bout : %s ; arrêt %.0f m avant le bout, puis y va",
        nameOf(t), spotsText(spots), fromEnd)
    return true
end
fpp.startFieldSpot, fpp.fieldMoveOn = startFieldSpot, fieldMoveOn -- [morceau]
