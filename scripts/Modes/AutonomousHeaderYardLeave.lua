-- [morceau] Leave : impasse, déblocage et sortie de la cour. Suite de AutonomousHeaderYard.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.AutonomousHeaderYard -- [morceau]
local nameOf, log, unit, toWorld, groundY, refNode = fpp.nameOf, fpp.log, fpp.unit, fpp.toWorld, fpp.groundY, fpp.refNode -- [morceau]
local onField, laneSegments, laneDistance, nearestWayPointId, tallHit, refusedText = fpp.onField, fpp.laneSegments, fpp.laneDistance, fpp.nearestWayPointId, fpp.tallHit, fpp.refusedText -- [morceau]
local spotsText, startYardPlace, startYard, startFieldSpot, fieldMoveOn = fpp.spotsText, fpp.startYardPlace, fpp.startYard, fpp.startFieldSpot, fpp.fieldMoveOn -- [morceau]

-- arrivé au bout de la route coupée : il va à la place hors de la route
local baseOnArrival = ADHeaderFlow.onArrival
function ADHeaderFlow.onArrival(mode, job)
    if job.yardSpots ~= nil and not job.yardTried and job.phase == "deliver" then
        log("%s : va poser la remorque hors de la route", nameOf(mode.vehicle))
        startYard(mode, job, job.yardSpots)
        return true
    end
    -- (26/11) arrivé au bout de la route coupée : il va à la place dans le champ à récolter
    if job.fieldSpots ~= nil and job.phase == "deliver" then
        log("%s : va poser la remorque dans le champ à récolter", nameOf(mode.vehicle))
        job.spotMoves = (job.spotMoves or 0) + 1
        startFieldSpot(mode, job, job.fieldSpots)
        return true
    end
    return baseOnArrival(mode, job)
end

-- arrivé, côté de la barre encombré : place hors de la route d'abord (une fois), puis comme avant
local baseMoveOn = ADHeaderFlow.moveOn
function ADHeaderFlow.moveOn(mode, job, why, plain)
    -- (26/11) tracteur ou remorque déjà dans le champ à récolter : pas de départ en ligne droite vers le réseau
    if ADHeaderFlow.FIELD_SPOT and job.phase == "deliver"
        and (ADHeaderFlow.parkedInField(job, mode.vehicle) or ADHeaderFlow.parkedInField(job, job.trailer)) then
        return fieldMoveOn(mode, job, why, plain)
    end
    job.inField = nil -- (26/11) la place dans le champ à récolter n'a pas été gardée : règles habituelles
    if job.fieldSpots ~= nil then
        -- places calculées de loin jamais atteintes (bloqué avant) : elles seront recalculées d'où il est
        job.fieldSpots = nil
        job.fieldSpotTried = nil
    end
    local hold = mode.vehicle.ad.fpCropFree
    if hold ~= nil then
        -- resté hors du champ à récolter : sa culture compte de nouveau ; dedans : gardé jusqu'à ce qu'il en soit sorti
        local hx, _, hz = getWorldTranslation(refNode(mode.vehicle))
        if hold.fn(hx, hz) then
            hold.entered = true
        elseif not hold.entered then
            mode.vehicle.ad.fpCropFree = nil
        end
    end
    -- (27/11, essai 1.3.3.9 : côté du cadre encombré à la 1re place, le tracteur est parti faire 559 m de demi-tour
    -- par le réseau alors que 2 autres places étaient à quelques mètres) : les places hors de la route suivantes d'abord
    if job.phase == "deliver" and job.yardList ~= nil then
        local list = job.yardList
        job.yardList = nil
        local x, _, z = getWorldTranslation(refNode(mode.vehicle))
        local k, best = nil, math.huge
        for i, s in ipairs(list) do
            local d = MathUtil.vector2Length(s.x - x, s.z - z)
            if d < best then
                k, best = i, d
            end
        end
        local rest = {}
        for i = (k or 0) + 1, #list do
            table.insert(rest, list[i])
        end
        if #rest > 0 then
            log("%s : côté de la barre encombré (%s), place hors de la route suivante : %s", nameOf(mode.vehicle), tostring(why), spotsText(rest))
            startYard(mode, job, rest)
            return true
        end
    end
    if ADHeaderFlow.YARD and job.phase == "deliver" and not job.yardTried
        and (job.spotMoves or 0) < ADHeaderFlow.SPOT_MOVES then
        local t = mode.vehicle
        local x, _, z = getWorldTranslation(refNode(t))
        local cx, cz = x, z
        if job.fieldSpot ~= nil then
            cx, cz = job.fieldSpot.x, job.fieldSpot.z
        end
        local fx, _, fz = localDirectionToWorld(refNode(t), 0, 0, 1)
        local spots, refused = ADHeaderFlow.findYardSpots(t, job, cx, cz, fx, fz)
        job.yardTried = true
        local text = plain and tostring(why) or string.format("côté de la barre encombré (%s)", tostring(why))
        if #spots > 0 then
            ADHeaderFlow.rejectSpot(job, t)
            job.spotMoves = (job.spotMoves or 0) + 1
            log("%s : %s, place hors de la route près du bout : %s", nameOf(t), text, spotsText(spots))
            startYard(mode, job, spots)
            return true
        end
        log("%s : %s, pas de place hors de la route à moins de %.0f m (%s)", nameOf(t), text, ADHeaderFlow.YARD_RADIUS, refusedText(refused))
    end
    return baseMoveOn(mode, job, why, plain)
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11) Départ du tracteur d'un chemin en cul-de-sac
-- ------------------------------------------------------------------------------------------------------------
-- Champ 80 : barre prise, le tracteur est le nez vers le bout d'un chemin sans issue, sa route de retour repart
-- derrière lui. Il fait demi-tour par l'entrée du champ à récolter (le contournement d'AutoDrive le calcule) : la
-- culture de CE champ ne compte pas pour lui pendant DEAD_END_TIME ms au plus, ou jusqu'à ce qu'il en soit ressorti.
-- Jamais par un autre champ (règle Strict d'AutoDrive, inchangée).
ADHeaderFlow.DEAD_END_TURN = true
ADHeaderFlow.DEAD_END_RANGE = 200     -- m : un point du réseau devant lui plus loin que ça = le chemin continue
ADHeaderFlow.DEAD_END_NODES = 400     -- points du réseau suivis au plus
ADHeaderFlow.DEAD_END_NEAR = 6        -- m au plus entre le tracteur et le réseau
ADHeaderFlow.DEAD_END_ALIGN = 0.7     -- cosinus au moins entre son cap et la route (± 45°) : il est SUR la route
ADHeaderFlow.DEAD_END_TIME = 180000   -- ms

-- le tracteur est sur le réseau et aucun point devant lui ne mène à plus de DEAD_END_RANGE m
function ADHeaderFlow.atDeadEnd(t)
    local ref = refNode(t)
    local x, _, z = getWorldTranslation(ref)
    local fx, _, fz = localDirectionToWorld(ref, 0, 0, 1)
    local startId = nearestWayPointId(x, z)
    local start = startId ~= nil and ADGraphManager:getWayPointById(startId) or nil
    if start == nil or MathUtil.vector2Length(start.x - x, start.z - z) > ADHeaderFlow.DEAD_END_NEAR then
        return false
    end
    -- il est sur l'axe d'une liaison de ce point (posé hors de la route à côté d'une route qui continue : non)
    local aligned = false
    local function along(ax, az, bx, bz)
        local dx, dz = unit(bx - ax, bz - az)
        if dx ~= nil and math.abs(dx * fx + dz * fz) >= ADHeaderFlow.DEAD_END_ALIGN then
            aligned = true
        end
    end
    for _, outId in pairs(start.out or {}) do
        local o = ADGraphManager:getWayPointById(outId)
        if o ~= nil then
            along(start.x, start.z, o.x, o.z)
        end
    end
    for _, inId in pairs(start.incoming or {}) do
        local o = ADGraphManager:getWayPointById(inId)
        if o ~= nil then
            along(o.x, o.z, start.x, start.z)
        end
    end
    if not aligned then
        return false
    end
    local seen = { [startId] = true }
    local queue = {}
    for _, outId in pairs(start.out or {}) do
        local o = ADGraphManager:getWayPointById(outId)
        if o ~= nil and (o.x - x) * fx + (o.z - z) * fz > 1 then
            seen[outId] = true
            table.insert(queue, o)
        end
    end
    local head, count = 1, 0
    while queue[head] ~= nil do
        local wp = queue[head]
        head = head + 1
        count = count + 1
        if count > ADHeaderFlow.DEAD_END_NODES or MathUtil.vector2Length(wp.x - x, wp.z - z) > ADHeaderFlow.DEAD_END_RANGE then
            return false
        end
        for _, outId in pairs(wp.out or {}) do
            if not seen[outId] then
                seen[outId] = true
                local o = ADGraphManager:getWayPointById(outId)
                if o ~= nil then
                    table.insert(queue, o)
                end
            end
        end
    end
    return true
end

-- barre prise, le tracteur repart avec la remorque vide
function ADHeaderFlow.deadEndLeave(mode, job)
    local t = mode.vehicle
    local hold = t.ad.fpCropFree
    if hold ~= nil and hold.job == job then
        -- remorque posée dans le champ à récolter : il en ressort, DEAD_END_TIME ms au plus à partir de maintenant
        hold.untilTime = (g_time or 0) + ADHeaderFlow.DEAD_END_TIME
        return
    end
    t.ad.fpCropFree = nil -- (reste d'un travail d'avant)
    if not ADHeaderFlow.DEAD_END_TURN or ADHeaderFlow.hasTargetField == nil
        or not ADHeaderFlow.hasTargetField(job) or not ADHeaderFlow.atDeadEnd(t) then
        return
    end
    t.ad.fpCropFree = { fn = ADHeaderFlow.fieldCropFree(job), job = job, untilTime = (g_time or 0) + ADHeaderFlow.DEAD_END_TIME }
    log("%s : chemin en cul-de-sac, demi-tour par l'entrée du champ à récolter permis (sa culture ne compte pas pendant %.0f s)",
        nameOf(t), ADHeaderFlow.DEAD_END_TIME / 1000)
end

-- travail fini ou annulé : la culture compte de nouveau pour le tracteur et la moissonneuse
if ADHeaderFlow.endJob ~= nil then
    local baseEndJob = ADHeaderFlow.endJob
    function ADHeaderFlow.endJob(job)
        if job ~= nil then
            for _, v in ipairs({ job.tractor, job.combine }) do
                if v ~= nil and v.ad ~= nil and v.ad.fpCropFree ~= nil and v.ad.fpCropFree.job == job then
                    v.ad.fpCropFree = nil
                end
            end
        end
        return baseEndJob(job)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11 soir) Tracteur enfermé : aucun trajet ne part de là
-- ------------------------------------------------------------------------------------------------------------
-- un objet fixe juste devant le tracteur et de la place derrière la remorque : recul droit et court, une fois par
-- amenée, puis les places sont cherchées de nouveau d'où il est. true : il recule
function ADHeaderFlow.unblockStart(mode, job)
    local t = mode.vehicle
    if job.unblockTried or job.phase ~= "deliver" or ADFrontBackOffTask == nil or #ADHeaderFlow.UNBLOCK_BACK == 0 then
        return false
    end
    local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
    if yield == nil or yield.overlapHitStatic == nil or yield.overlapHit == nil then
        return false
    end
    local node = refNode(t)
    local x, _, z = getWorldTranslation(node)
    local fx, _, fz = localDirectionToWorld(node, 0, 0, 1)
    local dx, dz = unit(fx, fz)
    if dx == nil then
        return false
    end
    local ry = MathUtil.getYRotationFromDirection(dx, dz)
    local ahead = ADHeaderFlow.UNBLOCK_AHEAD
    local ax, az = toWorld(x, z, dx, dz, 0, ADHeaderFlow.YARD_FRONT + ahead / 2)
    if not yield:overlapHitStatic(ax, groundY(ax, az) + 1.8, az, ry, ADHeaderFlow.YARD_HALF_WIDTH, 1.5, ahead / 2) then
        return false -- rien devant lui : ce n'est pas ça qui manque
    end
    local what = yield.overlapHitName
    local model = ADHeaderFlow.trainModel(t, job.trailer, job.header)
    local rear = model ~= nil and model.length or 12
    for _, back in ipairs(ADHeaderFlow.UNBLOCK_BACK) do
        local bx, bz = toWorld(x, z, dx, dz, 0, -(rear + 0.5 + back / 2))
        local ignored = yield.overlapIgnoreVehicle
        yield.overlapIgnoreVehicle = job.header
        local hit = yield:overlapHit(bx, groundY(bx, bz) + 1.8, bz, ry, ADHeaderFlow.YARD_HALF_WIDTH, 1.5, back / 2)
        yield.overlapIgnoreVehicle = ignored
        if not hit then
            job.unblockTried = true
            log("%s : enfermé (« %s » à moins de %.0f m devant lui), recule tout droit de %.0f m puis cherche de nouveau une place",
                nameOf(t), tostring(what or "objet fixe"), ADHeaderFlow.YARD_FRONT + ahead, back)
            mode.headerStage = "unblock"
            mode.headerTask = ADFrontBackOffTask:new(t, back, false, nil)
            t.ad.taskModule:addTask(mode.headerTask)
            return true
        end
    end
    log("%s : enfermé (« %s » devant lui), pas la place de reculer derrière la remorque", nameOf(t), tostring(what or "objet fixe"))
    return false
end

-- recul fini : places cherchées de nouveau d'où il est, sinon il attend là
function ADHeaderFlow.unblockDone(mode, job)
    local t = mode.vehicle
    if t.ad.isStoppingWithError then
        job.cancelled = true
        ADHeaderFlow.stopHere(mode, nil)
        return
    end
    job.fieldSpots = nil
    job.fieldSpotTried = nil
    if ADHeaderFlow.moveOn(mode, job, "dégagé par un recul", true) then
        return
    end
    ADHeaderFlow.tractorWait(mode, job)
end

-- (26/11 soir) remorque posée dans le champ à récolter : la moissonneuse se place au plus près devant la barre
if ADFetchToolTask ~= nil and ADFetchToolTask.frontDistance ~= nil then
    local baseFrontDistance = ADFetchToolTask.frontDistance
    function ADFetchToolTask.frontDistance(vehicle, tool, hitch)
        local d, who, blocked, at = baseFrontDistance(vehicle, tool, hitch)
        local job = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpHeaderJob or nil
        if ADHeaderFlow.FIELD_FACING and job ~= nil and job.combine == vehicle and job.header == tool and job.phase == "deliver"
            and (job.inField or job.yardShort or ADHeaderFlow.parkedInField(job, job.trailer)) then
            local short = ADHeaderFlow.fieldFrontDistance(vehicle)
            if short < d then
                if job.frontLogged ~= short then
                    job.frontLogged = short
                    log("%s : %s, elle se place à %.1f m devant la barre (au lieu de %.1f m)", nameOf(vehicle),
                        job.yardShort and not job.inField and "remorque hors de la route" or "remorque dans le champ à récolter", short, d)
                end
                return short, nil, false, nil
            end
        end
        return d, who, blocked, at
    end
end

-- fin de l'étape « yard » (tracteur)
local baseTractorStage = ADHeaderFlow.tractorStage
function ADHeaderFlow.tractorStage(mode, job, stage, result)
    if stage == "wait" and job.phase == "deliver" and result == "ok" and job.headerTaken and not job.cancelled
        and not job.moveRequested then
        FarmPilotCall(ADHeaderFlow.deadEndLeave, mode, job)
    end
    if stage == "unblock" then
        return ADHeaderFlow.unblockDone(mode, job)
    end
    if stage == "yardcheck" then
        local passed = job.accessPassed
        job.accessPassed = nil
        if result == "ok" and passed ~= nil and #passed > 0 then
            startYardPlace(mode, job, passed)
            return
        end
        local t = mode.vehicle
        log("%s : aucune place hors de la route avec un trajet de la moissonneuse jusqu'au départ du plan (%s)", nameOf(t), tostring(result))
        job.yardList = nil
        if ADHeaderFlow.moveOn(mode, job, "aucune place hors de la route avec un trajet jusqu'au départ du plan", true) then
            return
        end
        ADHeaderFlow.tractorWait(mode, job)
        return
    end
    if stage ~= "yard" then
        return baseTractorStage(mode, job, stage, result)
    end
    local t = mode.vehicle
    if result == "ok" or t.ad.isStoppingWithError then
        if result == "ok" then
            log("%s : remorque posée %s", nameOf(t), job.inField and "dans le champ à récolter" or "hors de la route")
        end
        -- comme un demi-tour fini : côté de la barre contrôlé sur place, sinon endroit suivant
        return baseTractorStage(mode, job, "turn", result)
    end
    log("%s : pas de chemin jusqu'aux places %s (%s)", nameOf(t), job.inField and "dans le champ à récolter" or "hors de la route", tostring(result))
    if ADHeaderFlow.unblockStart(mode, job) then
        return
    end
    if ADHeaderFlow.moveOn(mode, job, job.inField and "pas de chemin jusqu'à la place dans le champ à récolter" or "pas de chemin jusqu'à la place hors de la route", true) then
        return
    end
    ADHeaderFlow.tractorWait(mode, job)
end

-- ------------------------------------------------------------------------------------------------------------
-- Diagnostic privé de la place de la remorque (traces allumées seulement) : fichier diag_barre.xml
-- ------------------------------------------------------------------------------------------------------------
-- Une entrée par recherche de place (hors de la route ou dans le champ), les DIAG_KEEP dernières :
-- - carte du sol autour du centre de la recherche, une lettre par case de DIAG_STEP m (ligne = z, colonne = x) :
--   L route du réseau, X obstacle, M culture du champ à récolter, m autre culture, T champ à récolter sans culture,
--   f sol d'un autre champ permis (herbe, chaume), F sol d'un autre champ refusé, W eau, . libre ;
-- - les objets rencontrés (nom, nombre de cases) ;
-- - chaque contrôle du côté du cadre (place du cadre, sens, accepté ou raison, objet) ;
-- - les totaux de refus et les places retenues.
-- Rien n'est calculé ni écrit quand les traces sont éteintes.
ADHeaderFlow.DIAG_FILE = "diag_barre.xml"
ADHeaderFlow.DIAG_STEP = 2
ADHeaderFlow.DIAG_KEEP = 6
ADHeaderFlow.DIAG_SIDES = 400
ADHeaderFlow.diagSearches = {}
do
    local sides = nil -- contrôles du côté du cadre de la recherche en cours

    local function diagOn()
        return ADTraces ~= nil and ADTraces.isOn ~= nil and ADTraces.isOn() and createXMLFile ~= nil
            and AutoDrive ~= nil and AutoDrive.getModSettingsFolder ~= nil
    end

    local function groundMap(t, job, cx, cz, radius)
        local rows, objects = {}, {}
        local step = ADHeaderFlow.DIAG_STEP
        local segs = laneSegments(cx, cz, radius + 20)
        local yield = t.ad ~= nil and t.ad.trafficYieldModule or nil
        local hasTarget = ADHeaderFlow.hasTargetField ~= nil and ADHeaderFlow.hasTargetField(job)
        -- (27/12) une ligne de la carte : une unité gardée du calcul étalé (AutonomousHeaderSpotSpread.lua)
        local function mapRow(z)
            local rowObjects = {}
            local ignored = yield ~= nil and yield.overlapIgnoreVehicle or nil
            if yield ~= nil then
                yield.overlapIgnoreVehicle = job.header
            end
            local cells = {}
            local x = cx - radius
            while x <= cx + radius + 0.001 do
                local c = "."
                local h = groundY(x, z)
                local crop = ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z)
                local target = hasTarget and ADHeaderFlow.isTargetField(job, x, z)
                if laneDistance(segs, x, z) < ADHeaderFlow.YARD_LANE_CLEAR then
                    c = "L"
                elseif yield ~= nil and yield.overlapHit ~= nil and yield:overlapHit(x, h + 0.3 + (ADHeaderFlow.YARD_TALL - 0.3) / 2, z, 0, step / 2, (ADHeaderFlow.YARD_TALL - 0.3) / 2, step / 2) then
                    c = "X"
                    local name = tostring(yield.overlapHitName or "?")
                    rowObjects[name] = (rowObjects[name] or 0) + 1
                elseif crop then
                    c = target and "M" or "m"
                elseif target then
                    c = "T"
                elseif onField(x, z) then
                    c = ADHeaderFlow.isBareFieldOk(x, z) and "f" or "F"
                elseif ADHeaderFlow.isWater(x, z, h) then
                    c = "W"
                end
                cells[#cells + 1] = c
                x = x + step
            end
            if yield ~= nil then
                yield.overlapIgnoreVehicle = ignored
            end
            return table.concat(cells), rowObjects
        end
        local z = cz - radius
        while z <= cz + radius + 0.001 do
            local text, rowObjects
            if ADHeaderFlow.spreadCall ~= nil then
                text, rowObjects = ADHeaderFlow.spreadCall("diagLigne", mapRow, z)
            else
                text, rowObjects = mapRow(z)
            end
            rows[#rows + 1] = { z = z, text = text }
            for name, n in pairs(rowObjects) do
                objects[name] = (objects[name] or 0) + n
            end
            z = z + step
        end
        local names = {}
        for name, n in pairs(objects) do
            names[#names + 1] = string.format("%s x%d", name, n)
        end
        table.sort(names)
        return rows, table.concat(names, ", ")
    end

    local function writeDiag()
        local dir = AutoDrive.getModSettingsFolder()
        if dir == nil then
            return
        end
        if createFolder ~= nil then
            createFolder(dir)
        end
        local file = dir .. ADHeaderFlow.DIAG_FILE
        if ADTestLogs ~= nil and ADTestLogs.folder ~= nil and ADTestLogs.folder() ~= nil then
            file = ADTestLogs.folder() .. "barre_carte.xml" -- version de test : dans logs_test/
        end
        local xml = createXMLFile("FarmPilotDiagBarre", file, "diag")
        if xml == nil or xml == 0 then
            return
        end
        setXMLString(xml, "diag#legende", "carte : ligne = z, colonne = x (x0 + colonne x pas) ; L route, X obstacle, M culture du champ a recolter, m autre culture, T champ a recolter sans culture, f autre champ permis (herbe, chaume), F autre champ refuse, W eau, . libre")
        for i, s in ipairs(ADHeaderFlow.diagSearches) do
            local key = string.format("diag.recherche(%d)", i - 1)
            for name, value in pairs(s.attrs) do
                setXMLString(xml, key .. "#" .. name, tostring(value))
            end
            for j, row in ipairs(s.rows or {}) do
                local rk = string.format("%s.carte.l(%d)", key, j - 1)
                setXMLString(xml, rk .. "#z", string.format("%.0f", row.z))
                setXMLString(xml, rk .. "#c", row.text)
            end
            for j, side in ipairs(s.sides or {}) do
                local sk = string.format("%s.cadre(%d)", key, j - 1)
                setXMLString(xml, sk .. "#x", string.format("%.1f", side.x))
                setXMLString(xml, sk .. "#z", string.format("%.1f", side.z))
                setXMLString(xml, sk .. "#cap", string.format("%.0f", side.cap))
                setXMLString(xml, sk .. "#marge", string.format("%.1f", side.extra))
                setXMLString(xml, sk .. "#resultat", side.why)
                if side.object ~= nil then
                    setXMLString(xml, sk .. "#objet", side.object)
                end
            end
        end
        saveXMLFile(xml)
        delete(xml)
    end

    local baseSide = ADHeaderFlow.isSideFree
    function ADHeaderFlow.isSideFree(tractor, combine, header, pose, extra)
        local ok, why, object = baseSide(tractor, combine, header, pose, extra)
        if sides ~= nil and pose ~= nil and pose.dirX ~= nil then
            local side = { x = pose.x, z = pose.z, cap = math.deg(math.atan2(pose.dirX, pose.dirZ)), extra = extra or 0,
                why = ok and "libre" or tostring(why), object = object ~= nil and tostring(object) or nil }
            local function note()
                if sides ~= nil and #sides < ADHeaderFlow.DIAG_SIDES then
                    sides[#sides + 1] = side
                end
            end
            -- (27/12) calcul étalé : relevé refait quand le morceau est relu (AutonomousHeaderSpotSpread.lua)
            if ADHeaderFlow.spreadNote ~= nil then
                ADHeaderFlow.spreadNote(note)
            else
                note()
            end
        end
        return ok, why, object
    end

    local baseFind = ADHeaderFlow.findYardSpots
    function ADHeaderFlow.findYardSpots(t, job, cx, cz, refDx, refDz, inField)
        if job == nil or not diagOn() then
            return baseFind(t, job, cx, cz, refDx, refDz, inField)
        end
        sides = {}
        local spots, refused = baseFind(t, job, cx, cz, refDx, refDz, inField)
        local found = sides
        sides = nil
        -- (27/12) calcul étalé (AutonomousHeaderSpotSpread.lua) : la carte n'est écrite qu'une fois par recherche
        local diagCall = pcall
        if ADHeaderFlow.spreadCall ~= nil then
            -- (27/12) la carte est faite ligne par ligne (une pause n'est pas une erreur du diagnostic)
            local function protected(fn)
                local ok, err = pcall(fn)
                if not ok and ADHeaderFlow.isSpreadPause ~= nil and ADHeaderFlow.isSpreadPause(err) then
                    error(err, 0)
                end
                return ok, err
            end
            diagCall = function(fn)
                return ADHeaderFlow.spreadCall("diag", protected, fn)
            end
        end
        local ok, err = diagCall(function()
            local radius = inField and (ADHeaderFlow.FIELD_FACING and ADHeaderFlow.FIELD_FACING_RADIUS or ADHeaderFlow.FIELD_RADIUS) or ADHeaderFlow.YARD_RADIUS
            radius = radius + 10
            local model = ADHeaderFlow.trainModel(t, job.trailer, job.header)
            local combine = job.combine
            local span = ADHeaderFlow.DEFAULT_HEADER_WIDTH
            if job.header ~= nil and job.header.size ~= nil then
                local _, s = ADHeaderFlow.headerBox(job.header)
                span = s
            end
            local env = g_currentMission ~= nil and g_currentMission.environment or nil
            local rows, objects = groundMap(t, job, cx, cz, radius)
            local entry = { rows = rows, sides = found, attrs = {
                heure = env ~= nil and env.dayTime ~= nil and string.format("%02d:%02d", math.floor(env.dayTime / 3600000), math.floor(env.dayTime / 60000) % 60) or "?",
                ms = g_time or 0,
                tracteur = nameOf(t),
                genre = inField and "dans le champ a recolter" or "hors de la route",
                centreX = string.format("%.1f", cx), centreZ = string.format("%.1f", cz),
                x0 = string.format("%.1f", cx - radius), z0 = string.format("%.1f", cz - radius), pas = ADHeaderFlow.DIAG_STEP,
                sensRouteX = string.format("%.2f", refDx or 0), sensRouteZ = string.format("%.2f", refDz or 0),
                longueurAttelage = model ~= nil and string.format("%.1f", model.length) or "?",
                longueurMoissonneuse = combine ~= nil and combine.size ~= nil and string.format("%.1f", combine.size.length or 0) or "?",
                envergureBarre = string.format("%.1f", span),
                couloirCourt = tostring(job.yardShort == true or job.inField == true),
                couloirSurCulture = tostring(job.yardCropOk == true),
                champConnu = tostring(ADHeaderFlow.hasTargetField ~= nil and ADHeaderFlow.hasTargetField(job)),
                objets = objects,
                refus = (function()
                    local parts = {}
                    for why, n in pairs(refused or {}) do
                        parts[#parts + 1] = string.format("%s x%d", tostring(why), n)
                    end
                    table.sort(parts)
                    return table.concat(parts, ", ")
                end)(),
                places = #spots > 0 and spotsText(spots) or "aucune",
            } }
            local function keep()
                local list = ADHeaderFlow.diagSearches
                list[#list + 1] = entry
                while #list > ADHeaderFlow.DIAG_KEEP do
                    table.remove(list, 1)
                end
            end
            if ADHeaderFlow.spreadCall ~= nil then
                ADHeaderFlow.spreadCall("diagListe", keep) -- (27/12) gardée une seule fois même si l'écriture attend l'image suivante
            else
                keep()
            end
            if ADHeaderFlow.spreadCall ~= nil then
                ADHeaderFlow.spreadCall("diagFichier", writeDiag) -- (27/12) écrit dans sa propre image
            else
                writeDiag()
            end
        end)
        if not ok and ADTraces.log ~= nil then
            ADTraces.log("[AD-Diag] diag_barre : %s", tostring(err))
        end
        return spots, refused
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11 soir) Moissonneuse vers sa barre posée hors de la route ou dans le champ : point de sortie du réseau
-- ------------------------------------------------------------------------------------------------------------
-- Avant : le point du réseau le plus proche de l'avant de la barre. Elle y arrivait à quelques mètres de sa place,
-- de travers, sans la place de tourner (essai du 26/11 20:54 : 45 s de calcul, aucun chemin). Maintenant : elle
-- quitte le réseau plus tôt, au point d'où une courbe large mène devant la barre : au moins FETCH_WIDE_RADII rayons
-- de braquage avant sa place, le moins de virage possible (sens de la route puis sens d'arrivée face au cadre), sans
-- culture ni champ interdit sur la ligne droite jusqu'à sa place. Aucun point : comme avant.
ADHeaderFlow.FETCH_WIDE = true
ADHeaderFlow.FETCH_WIDE_RADII = 3
ADHeaderFlow.FETCH_WIDE_MIN = 20    -- m au moins avant sa place (rayon court : 3 rayons ne suffisent pas à se présenter droit)
ADHeaderFlow.FETCH_WIDE_RANGE = 80
function ADHeaderFlow.wideFetchPoint(vehicle, tool, job)
    if ADFetchToolTask == nil or ADFetchToolTask.frontDistance == nil then
        return nil
    end
    -- la barre est un outil avant : son point d'attelage avant (frontHitch), comme ADFrontFlow.fetchRoutePoint
    local hitch = ADAutonomousManager.frontHitch ~= nil and ADAutonomousManager.frontHitch(vehicle, tool) or nil
    if hitch == nil and ADAutonomousManager.toolHitch ~= nil then
        hitch = ADAutonomousManager.toolHitch(vehicle, tool)
    end
    if hitch == nil or vehicle.components == nil or vehicle.components[1] == nil then
        return nil
    end
    local d = ADFetchToolTask.frontDistance(vehicle, tool, hitch)
    if d == nil then
        return nil
    end
    local tx, tz = hitch.x + hitch.dirX * d, hitch.z + hitch.dirZ * d
    local hx, hz = -hitch.dirX, -hitch.dirZ
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local radius = (AutoDrive.getDriverRadius ~= nil and AutoDrive.getDriverRadius(vehicle, true)) or 7
    local minD, maxD = math.max(radius * ADHeaderFlow.FETCH_WIDE_RADII, ADHeaderFlow.FETCH_WIDE_MIN), ADHeaderFlow.FETCH_WIDE_RANGE
    local cropOk = job.inField or job.yardCropOk
    local function lineFree(ax, az)
        local len = MathUtil.vector2Length(tx - ax, tz - az)
        local n = math.max(1, math.floor(len / 3))
        for i = 1, n do
            local x, z = ax + (tx - ax) * i / n, az + (tz - az) * i / n
            local crop = ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(x, z)
            if crop and not (cropOk and ADHeaderFlow.isTargetField(job, x, z)) then
                return false
            end
            if ADHeaderFlow.isOtherField(job, x, z) and not ADHeaderFlow.isBareFieldOk(x, z) then
                return false
            end
        end
        return true
    end
    local function angle(ax, az, bx, bz)
        return math.acos(math.max(-1, math.min(1, ax * bx + az * bz)))
    end
    local list = ADGraphManager.fpGetWayPointsNear ~= nil and ADGraphManager:fpGetWayPointsNear(tx, tz, maxD) or ADGraphManager:getWayPoints()
    local best, bestCost, bestDist = nil, math.huge, nil
    for _, wp in pairs(list or {}) do
        local dist = wp.x ~= nil and MathUtil.vector2Length(wp.x - tx, wp.z - tz) or math.huge
        if dist >= minD and dist <= maxD and MathUtil.vector2Length(wp.x - vx, wp.z - vz) > 10 then
            local o = nil
            for _, outId in pairs(wp.out or {}) do
                o = ADGraphManager:getWayPointById(outId)
                if o ~= nil then
                    break
                end
            end
            if o ~= nil then
                local lx, lz = unit(o.x - wp.x, o.z - wp.z)
                -- sens de marche : elle vient de là où elle est
                if lx * (wp.x - vx) + lz * (wp.z - vz) < 0 then
                    lx, lz = -lx, -lz
                end
                local bx, bz = unit(tx - wp.x, tz - wp.z)
                local cost = dist + radius * (angle(lx, lz, bx, bz) + angle(bx, bz, hx, hz))
                if cost < bestCost and lineFree(wp.x, wp.z) then
                    best, bestCost, bestDist = wp, cost, dist
                end
            end
        end
    end
    return best, bestDist
end

if ADFrontFlow ~= nil and ADFrontFlow.fetchRoutePoint ~= nil then
    local baseRoutePoint = ADFrontFlow.fetchRoutePoint
    function ADFrontFlow.fetchRoutePoint(vehicle, tool)
        local wp, kind, a, b, c = baseRoutePoint(vehicle, tool)
        local job = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpHeaderJob or nil
        if ADHeaderFlow.FETCH_WIDE and wp ~= nil and kind == "front" and job ~= nil and job.combine == vehicle and job.header == tool
            and job.phase == "deliver" and (job.yardShort or job.inField) then
            local ok, wide, dist = FarmPilotCall(ADHeaderFlow.wideFetchPoint, vehicle, tool, job)
            if ADTraces ~= nil and ADTraces.log ~= nil then
                ADTraces.log("[AD-Barre] %s : sortie du réseau en courbe large : %s (point habituel %s)", nameOf(vehicle),
                    ok and (wide ~= nil and string.format("point %s à %.0f m", tostring(wide.id), dist or -1) or "aucun point") or ("erreur " .. tostring(wide)), tostring(wp.id))
            end
            if ok and wide ~= nil and wide ~= wp then
                log("%s : quitte le réseau au point %s, à %.0f m de sa place devant la barre (courbe large), pas au point %s tout près",
                    nameOf(vehicle), tostring(wide.id), dist or -1, tostring(wp.id))
                return wide, kind, a, b, c
            end
        end
        return wp, kind, a, b, c
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (27/11, essai 1.3.4.3 champ 80 : place sans ligne droite, tracteur arrivé en virage, plié à 90° de la remorque,
-- puis coincé contre la barre montée sur la moissonneuse à la sortie) : fin de pose alignée. Une fois arrêté à la
-- place, le tracteur avance tout droit jusqu'à ce que la remorque soit dans son axe (Tasks/HeaderDropTask.lua,
-- ADHeaderPlaceTask, STATE_ALIGN), seulement si devant lui est libre : ni culture, ni champ, ni eau, ni obstacle.
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.YARD_ALIGN_ANGLE = 45 -- ° au plus entre le tracteur et la remorque à la fin de la pose (27/11 : 42° suffisent)
ADHeaderFlow.YARD_ALIGN_KEEP = 8   -- m gardés libres devant le tracteur une fois aligné (sortie)
ADHeaderFlow.YARD_ALIGN_MAX = 12   -- m au plus d'avancée tout droit pour aligner (0 : comme avant)
ADHeaderFlow.YARD_ALIGN_FRONT = 4  -- m entre le point de référence du tracteur et son avant

-- devant le tracteur (x, z, cap dx dz), len m libres de la largeur de l'attelage : ok, raison
function ADHeaderFlow.yardAheadFree(t, job, x, z, dx, dz, len)
    local front = ADHeaderFlow.YARD_ALIGN_FRONT
    local along = front
    while along <= front + len + 0.001 do
        for _, across in ipairs({ -ADHeaderFlow.YARD_HALF_WIDTH, 0, ADHeaderFlow.YARD_HALF_WIDTH }) do
            local px, pz = toWorld(x, z, dx, dz, across, along)
            if ADFieldPark ~= nil and ADFieldPark.hasGrowingCrop ~= nil and ADFieldPark.hasGrowingCrop(px, pz) then
                return false, "culture"
            end
            if onField(px, pz) and not ADHeaderFlow.isBareFieldOk(px, pz) then
                return false, "champ"
            end
            if ADHeaderFlow.isWater(px, pz, groundY(px, pz)) then
                return false, "eau"
            end
        end
        along = along + 2
    end
    local cx, cz = toWorld(x, z, dx, dz, 0, front + len / 2)
    local hit, what = tallHit(t, job, cx, cz, MathUtil.getYRotationFromDirection(dx, dz), ADHeaderFlow.YARD_HALF_WIDTH, len / 2)
    if hit then
        return false, "obstacle « " .. tostring(what) .. " »"
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- (27/11, essai 1.3.4.4 champ 80 : barre prise, remorque vide à sa place hors de la route ; la route vers sa place
-- partait du point du réseau devant le tracteur, la serre à 4 m : marche arrière de 4 m puis bloqué) : sortie à vide
-- calculée. Le tracteur retourne d'abord par la recherche de chemin (obstacles, culture et champs évités) au point de
-- la route d'où il était venu (job.yardRoad), puis la route habituelle vers la place de la remorque. Pas de chemin :
-- la route habituelle, comme avant (journal).
-- ------------------------------------------------------------------------------------------------------------
ADHeaderFlow.YARD_EXIT = true      -- false : comme avant
ADHeaderFlow.YARD_EXIT_NEAR = 12   -- m : déjà si près de la route, la route habituelle

ADHeaderYardExitTask = ADInheritsFrom(AbstractTask)

function ADHeaderYardExitTask:new(vehicle, job, target, dirX, dirZ)
    local o = ADHeaderYardExitTask:create()
    o.vehicle, o.job, o.target, o.dirX, o.dirZ = vehicle, job, target, dirX, dirZ
    o.state, o.timer, o.result = 1, 0, nil
    return o
end

function ADHeaderYardExitTask:setUp()
    local pf = self.vehicle.ad.pathFinderModule
    pf:reset()
    pf.noFallback = true
    pf.cropCombine = self.job.combine
    pf:startPathPlanningTo({ x = self.target.x, y = 0, z = self.target.z }, { x = self.dirX, z = self.dirZ })
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

function ADHeaderYardExitTask:update(dt)
    self.timer = self.timer + dt
    local v = self.vehicle
    if self.state == 1 then
        local pf = v.ad.pathFinderModule
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        if not pf:hasFinished() then
            pf:update(dt)
            return
        end
        local path = pf:getPath()
        if path == nil or #path == 0 then
            self:finish("noPath")
            return
        end
        log("%s : sortie à vide calculée jusqu'à la route (%.0f, %.0f), %d points", nameOf(v), self.target.x, self.target.z, #path)
        v.ad.drivePathModule:setWayPoints(path)
        self.state, self.timer = 2, 0
    else
        local dpm = v.ad.drivePathModule
        if dpm:isTargetReached() then
            self:finish("ok")
        elseif self.timer > 120000 then
            self:finish("timeout")
        else
            dpm:update(dt)
        end
    end
end

function ADHeaderYardExitTask:finish(result)
    if self.result ~= nil then
        return
    end
    local pf = self.vehicle.ad.pathFinderModule
    pf.cropCombine = nil
    self.result = result
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

function ADHeaderYardExitTask:abort()
end

function ADHeaderYardExitTask:getI18nInfo()
    return "$l10n_AD_task_autonomous_headerYard;"
end

local baseParkTrailerExit = ADHeaderFlow.parkTrailer
function ADHeaderFlow.parkTrailer(mode, job)
    local road = job ~= nil and job.yardRoad or nil
    if job ~= nil then
        job.yardRoad = nil
    end
    local t = mode.vehicle
    if ADHeaderFlow.YARD_EXIT and road ~= nil and not job.inField and job.phase == "harvest" and not job.headerDropped then
        local x, _, z = getWorldTranslation(t.components[1].node)
        local d = MathUtil.vector2Length(road.x - x, road.z - z)
        if d > ADHeaderFlow.YARD_EXIT_NEAR then
            log("%s : remorque vide, sortie calculée jusqu'à la route (%.0f m) avant la route habituelle", nameOf(t), d)
            mode.headerStage = "yardexit"
            mode.yardExitJob = job
            local task = ADHeaderYardExitTask:new(t, job, road, (road.x - x) / d, (road.z - z) / d)
            mode.headerTask = task
            t.ad.taskModule:addTask(task)
            return
        end
    end
    return baseParkTrailerExit(mode, job)
end

local baseHandleStageExit = ADHeaderFlow.handleStage
function ADHeaderFlow.handleStage(mode)
    if mode.headerStage ~= "yardexit" then
        return baseHandleStageExit(mode)
    end
    local task = mode.headerTask
    local job = mode.yardExitJob
    mode.headerTask, mode.headerStage, mode.yardExitJob = nil, nil, nil
    local result = task ~= nil and task.result or nil
    if result ~= "ok" then
        log("%s : pas de sortie calculée jusqu'à la route (%s), route habituelle", nameOf(mode.vehicle), tostring(result))
    end
    if job ~= nil then
        baseParkTrailerExit(mode, job)
    end
    return true
end
