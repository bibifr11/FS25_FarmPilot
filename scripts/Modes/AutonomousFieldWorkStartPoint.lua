-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkStartPoint.lua
-- Mode Autonome, plan FarmPilot : « Point de départ » choisi dans la fenêtre Plan du champ (roue dentée), appliqué
-- au départ donné par le joueur (bouton Marche du HUD). 19/11/2026.
--
-- Règles appliquées (mêmes choix et même ordre que les options de départ habituelles d'un parcours) :
-- - « Premier point » : le travail repart au premier point de la part (avancement des fourrières oublié) ;
-- - « Point le plus proche » : point travaillé (outil baissé) de la part le plus proche du véhicule, même sur une
--   ligne en récolte : le garde-fou « fourrières d'abord » n'est PAS appliqué à ce départ (choix du joueur) ; les
--   fourrières pas encore faites qu'il saute sont notées (fpWork.headSkip) et faites à la fin de la part
--   (AutonomousFieldWorkHeadFirst.lua) ; réglage NEAREST_HEAD_FIRST (false, réponse du joueur) : true = tant que les
--   fourrières ne sont pas faites, le point de fourrière pas fait le plus proche ;
-- - « Auto » (défaut) : (28/11) départ du joueur (clic gauche) sur un champ commencé = point le plus proche, comme
--   « Point le plus proche », pour tous les outils ; premier point à la première arrivée (champ pas commencé),
--   garde-fou « fourrières d'abord » appliqué ;
-- - le clic droit « Reprendre au début » reste prioritaire ; reprises internes (plein, rechargement de la partie,
--   aide, reste) : toujours « Auto » ; le plan en mémoire est toujours rejoué (ce choix ne recalcule jamais rien) ;
-- - choix gardé sur le véhicule (vehicle.ad.fpStartPoint) et avec le plan rangé (settings.fpStartPoint) ;
-- - trace [FP-Plan] du choix appliqué.
--
-- Branché par : une ligne dans AutonomousFieldWork.lua (startWork : point de départ), une dans
-- AutonomousResumeButton.lua (onStartStop : départ donné par le joueur), FieldPlanWindow.lua (ligne « Point de
-- départ »). Chargé par register.lua après AutonomousFieldWorkHeadFirst.lua.
-- ============================================================================================================

local trace = ADFieldWorkMode.trace or function() end
local nameOf = ADFieldWorkMode.nameOf or function(v) return tostring(v) end

ADFieldWorkMode.START_POINTS = { "first", "nearest", "auto" } -- ordre de la ligne « Point de départ »
ADFieldWorkMode.NEAREST_HEAD_FIRST = false -- (19/11, réponse du joueur) true : « plus proche » reste dans les fourrières pas faites

local VALID = { first = true, nearest = true, auto = true }

function ADFieldWorkMode.startPointOf(v)
    return type(v) == "string" and VALID[v] and v or "auto"
end

local function storedSettings(key)
    if FPPlanStore == nil or key == nil then
        return nil
    end
    local _, settings = FPPlanStore.get(key)
    return settings
end

-- choix affiché pour ce véhicule (et ce plan) : véhicule d'abord, sinon plan rangé, sinon Auto
function ADFieldWorkMode.startPointFor(vehicle, key)
    local v = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpStartPoint or nil
    if v == nil then
        local s = storedSettings(key)
        v = s ~= nil and s.fpStartPoint or nil
    end
    return ADFieldWorkMode.startPointOf(v)
end

-- (fenêtre) nouveau choix : gardé sur le véhicule et avec le plan rangé de cette clé
function ADFieldWorkMode.setStartPoint(vehicle, key, value)
    value = ADFieldWorkMode.startPointOf(value)
    if vehicle ~= nil and vehicle.ad ~= nil then
        vehicle.ad.fpStartPoint = value
    end
    local s = storedSettings(key)
    if s ~= nil then
        s.fpStartPoint = value
    end
    trace("%s : point de départ choisi : %s (plan « %s »)", nameOf(vehicle), value, tostring(key))
    return value
end

-- (AutonomousResumeButton.onStartStop) départ donné par le joueur : le prochain départ au champ suit le choix
function ADFieldWorkMode.notePlayerStart(vehicle)
    if vehicle ~= nil and vehicle.ad ~= nil then
        vehicle.ad.fpPlayerStart = true
    end
end

local function workOf(key)
    local s = storedSettings(key)
    local job = ADFieldWorkMode.jobs ~= nil and ADFieldWorkMode.jobs[key] or nil
    if job ~= nil and job.settings ~= nil then
        return job.settings.fpWork
    end
    return s ~= nil and s.fpWork or nil
end

-- point travaillé (outil baissé) de [from, to] le plus proche de (x, z), cherché entre lo et hi (défaut : from, to)
-- hx, hz (facultatif) : cap du véhicule ; (19/11, Lexion champ 80 : point d'un rang voisin à contresens à 1 m,
-- demi-tour coupe relevée) seuls les points dont le morceau suivant va dans le sens du véhicule (NEAREST_ANGLE)
-- comptent ; aucun : tous les points comptent
ADFieldWorkMode.NEAREST_ANGLE = math.rad(45)
-- (19/11, 1.1.5.9, Lexion champ 80 : point 40 à 2 m mais derrière elle, ligne d'approche de 6 m derrière = demi-tour
-- de 86 m) : point DEVANT le véhicule, au moins NEAREST_AHEAD m dans son sens de marche (place pour rejoindre la
-- ligne en avançant) ; aucun : sens seul ; aucun : tous
ADFieldWorkMode.NEAREST_AHEAD = 8
function ADFieldWorkMode.nearestWorkPoint(wps, from, to, x, z, lo, hi, hx, hz)
    if hx ~= nil and hz ~= nil then
        local k, d = ADFieldWorkMode.nearestWorkPointIn(wps, from, to, x, z, lo, hi, hx, hz, ADFieldWorkMode.NEAREST_AHEAD)
        if k ~= nil then
            return k, d
        end
        k, d = ADFieldWorkMode.nearestWorkPointIn(wps, from, to, x, z, lo, hi, hx, hz)
        if k ~= nil then
            return k, d
        end
    end
    return ADFieldWorkMode.nearestWorkPointIn(wps, from, to, x, z, lo, hi)
end

function ADFieldWorkMode.nearestWorkPointIn(wps, from, to, x, z, lo, hi, cx, cz, ahead)
    local down, best, bestD = false, nil, math.huge
    lo, hi = lo or from, hi or to
    local cosMax = math.cos(ADFieldWorkMode.NEAREST_ANGLE)
    local hl = cx ~= nil and math.sqrt(cx * cx + cz * cz) or 0
    for i = 1, to do
        local w = wps[i]
        if w.lower then down = true end
        if w.raise then down = false end
        local okDir = true
        if hl > 0 then
            local n = wps[i + 1]
            okDir = false
            if n ~= nil then
                local sx, sz = n.x - w.x, n.z - w.z
                local sl = math.sqrt(sx * sx + sz * sz)
                okDir = sl > 0.01 and (sx * cx + sz * cz) / (sl * hl) >= cosMax
            end
            if okDir and ahead ~= nil then
                okDir = ((w.x - x) * cx + (w.z - z) * cz) / hl >= ahead
            end
        end
        if i >= math.max(from, lo) and i <= hi and down and not w.reverse and okDir then
            local d = (w.x - x) ^ 2 + (w.z - z) ^ 2
            if d < bestD then
                best, bestD = i, d
            end
        end
    end
    return best, best ~= nil and math.sqrt(bestD) or nil
end

-- (21/11) point k d'un morceau travaillé : premier point de la même ligne droite (même cap, outil baissé, sans
-- recul) depuis lequel la culture est encore debout ; nil si la culture est illisible
ADFieldWorkMode.ROW_ANGLE = math.rad(10)
function ADFieldWorkMode.uncutRowStart(wps, from, k)
    local crop = PathFinderModule ~= nil and PathFinderModule.getMapCropAt or nil
    local n = wps ~= nil and wps[k + 1] or nil
    if crop == nil or n == nil then
        return nil
    end
    local down, isDown = false, {}
    for i = 1, k do
        local w = wps[i]
        if w.lower then down = true end
        if w.raise then down = false end
        isDown[i] = down
    end
    local rx, rz = n.x - wps[k].x, n.z - wps[k].z
    local rl = math.sqrt(rx * rx + rz * rz)
    if rl < 0.01 then
        return nil
    end
    local cosMax = math.cos(ADFieldWorkMode.ROW_ANGLE)
    local i = k
    while i - 1 >= math.max(1, from) do
        local a, b = wps[i - 1], wps[i]
        local sx, sz = b.x - a.x, b.z - a.z
        local sl = math.sqrt(sx * sx + sz * sz)
        if not isDown[i - 1] or a.reverse or b.reverse or sl < 0.01 or (sx * rx + sz * rz) / (sl * rl) < cosMax then
            break
        end
        local ok, c = pcall(crop, a.x, a.z)
        if not ok or type(c) ~= "number" or c == 0 then
            break
        end
        i = i - 1
    end
    return i
end

-- (22/11, Big X champ 27, plan refait, machine « à l'autre bout du champ » : envoyée à 150 m au point 370, dans le maïs,
-- aucun chemin) machine de récolte : début de partie pas coupée (culture debout sur le morceau, pas sur le précédent)
-- le plus proche de la machine, sur tout [from, to] ; morceau qui part à l'opposé du cap : UNCUT_BACK_PEN m en plus.
-- k, distance ; nil si la culture est illisible ou rien n'est debout
ADFieldWorkMode.UNCUT_BACK_PEN = 15
ADFieldWorkMode.UNCUT_PROBE = 2
ADFieldWorkMode.VINE_HERE_DIST = 1.2 -- [FP Vigne-reprise-couloir] (05/12) m : vigne, tracteur à moins de ça de côté d'une ligne = dans son couloir (demi-écart des rangs ~1,5 m)
ADFieldWorkMode.HERE_DIST = 3 -- (1.2.3.3) m : machine de récolte à moins de ça de côté d'un morceau du plan dans son cap = reprise là
function ADFieldWorkMode.nearestUncutStart(wps, from, to, x, z, hx, hz)
    local crop = PathFinderModule ~= nil and PathFinderModule.getMapCropAt or nil
    if crop == nil or type(wps) ~= "table" then
        return nil
    end
    local hl = hx ~= nil and math.sqrt(hx * hx + hz * hz) or 0
    local down, prevStanding = false, false
    local best, bestScore, bestD = nil, math.huge, nil
    for i = 1, math.min(to, #wps) - 1 do
        local w, n = wps[i], wps[i + 1]
        if w.lower then down = true end
        if w.raise then down = false end
        local standing = false
        if i >= from and down and not w.reverse and not n.reverse then
            local sx, sz = n.x - w.x, n.z - w.z
            local sl = math.sqrt(sx * sx + sz * sz)
            if sl > 0.01 then
                local t = math.min(ADFieldWorkMode.UNCUT_PROBE, sl / 2) / sl
                local ok, c = pcall(crop, w.x + sx * t, w.z + sz * t)
                standing = ok and type(c) == "number" and c ~= 0
                if standing and not prevStanding then
                    local d = math.sqrt((w.x - x) ^ 2 + (w.z - z) ^ 2)
                    local score = d
                    if hl > 0 and (sx * hx + sz * hz) < 0 then
                        score = score + ADFieldWorkMode.UNCUT_BACK_PEN
                    end
                    if score < bestScore then
                        best, bestScore, bestD = i, score, d
                    end
                end
            end
        end
        prevStanding = standing
    end
    return best, bestD
end

-- (1.2.3.3) morceau outil baissé du plan sous la machine : dans son cap (NEAREST_ANGLE), à moins de HERE_DIST m de côté,
-- machine entre son début - 2 m et sa fin + 2 m ; le plus proche de côté. k (début du morceau), écart ; nil sinon
function ADFieldWorkMode.onPlanSegment(wps, from, to, x, z, hx, hz, maxSide)
    if type(wps) ~= "table" or hx == nil or hz == nil then
        return nil
    end
    local hl = math.sqrt(hx * hx + hz * hz)
    if hl < 1e-6 then
        return nil
    end
    local cosMax = math.cos(ADFieldWorkMode.NEAREST_ANGLE)
    local down, best, bestSide = false, nil, math.huge
    for i = 1, math.min(to, #wps) - 1 do
        local w, n = wps[i], wps[i + 1]
        if w.lower then down = true end
        if w.raise then down = false end
        if i >= from and down and not w.reverse and not n.reverse then
            local sx, sz = n.x - w.x, n.z - w.z
            local sl = math.sqrt(sx * sx + sz * sz)
            if sl > 0.01 and (sx * hx + sz * hz) / (sl * hl) >= cosMax then
                local ux, uz = sx / sl, sz / sl
                local along = (x - w.x) * ux + (z - w.z) * uz
                local side = math.abs((x - w.x) * uz - (z - w.z) * ux)
                if along >= -2 and along <= sl + 2 and side <= (maxSide or ADFieldWorkMode.HERE_DIST) and side < bestSide then
                    best, bestSide = i, side
                end
            end
        end
    end
    return best, best ~= nil and bestSide or nil
end

-- [FP-DEBUT ventor-reprise-sur-place]
-- (24/12 21h44, Ventor 4150 champ 56 : morceau cherché sous la cabine, coupe 7 m plus loin) arracheuse à coupe loin
-- devant (FieldWorkTask.LONG_FRONT) : milieu de la coupe ; nil pour les autres machines
function ADFieldWorkMode.longFrontCut(vehicle)
    if FieldWorkTask == nil or FieldWorkTask.LONG_FRONT == nil or ADRootHarvester == nil or ADRootHarvester.isRoot == nil
        or ADRootHarvester.isRoot(vehicle) ~= true or vehicle.getAIMarkers == nil or vehicle.getAIDirectionNode == nil then
        return nil
    end
    local l, r, b = vehicle:getAIMarkers()
    local node = vehicle:getAIDirectionNode()
    if l == nil or r == nil or node == nil then
        return nil
    end
    local lx, _, lz = getWorldTranslation(l)
    local rx, _, rz = getWorldTranslation(r)
    local nx, _, nz = getWorldTranslation(node)
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    local dl = math.sqrt(dx * dx + dz * dz)
    if dl < 1e-6 then
        return nil
    end
    dx, dz = dx / dl, dz / dl
    local x, z = (lx + rx) / 2, (lz + rz) / 2
    if b ~= nil then
        local bx, _, bz = getWorldTranslation(b)
        local back = (bx - x) * dx + (bz - z) * dz
        x, z = x + dx * back / 2, z + dz * back / 2
    end
    if (x - nx) * dx + (z - nz) * dz < FieldWorkTask.LONG_FRONT then
        return nil
    end
    return x, z
end

-- bouts du rang du morceau k -> k + 1 (outil baissé, sans recul ni demi-tour)
function ADFieldWorkMode.rowBounds(wps, k, from, to)
    local lo, hi = k, k + 1
    while lo > from and not wps[lo].lower and not wps[lo].reverse and not wps[lo].liveTurn do
        lo = lo - 1
    end
    while hi < math.min(to, #wps) and not wps[hi].raise and not wps[hi].liveTurn and not wps[hi + 1].reverse do
        hi = hi + 1
    end
    return lo, hi
end

-- coupe sur aucun rang : début de rang pas récolté devant elle, à ROW_START_AHEAD m au plus, dans son cap (NEAREST_ANGLE)
-- et à moins de HERE_DIST m de côté ; k, écart de côté ; nil sinon
ADFieldWorkMode.ROW_START_AHEAD = 10
function ADFieldWorkMode.rowStartAhead(wps, from, to, x, z, hx, hz)
    local hl = hx ~= nil and math.sqrt(hx * hx + hz * hz) or 0
    if hl < 1e-6 then
        return nil
    end
    local crop = PathFinderModule ~= nil and PathFinderModule.getMapCropAt or nil
    local cosMax = math.cos(ADFieldWorkMode.NEAREST_ANGLE)
    local best, bestSide, bestCost = nil, nil, math.huge
    for i = from, math.min(to, #wps) - 1 do
        local w, n = wps[i], wps[i + 1]
        if w.lower and not w.reverse and not n.reverse then
            local sx, sz = n.x - w.x, n.z - w.z
            local sl = math.sqrt(sx * sx + sz * sz)
            if sl > 0.01 and (sx * hx + sz * hz) / (sl * hl) >= cosMax then
                local ux, uz = sx / sl, sz / sl
                local ahead = (w.x - x) * ux + (w.z - z) * uz
                local side = math.abs((x - w.x) * uz - (z - w.z) * ux)
                if ahead >= 0 and ahead <= ADFieldWorkMode.ROW_START_AHEAD and side <= ADFieldWorkMode.HERE_DIST and side + ahead < bestCost then
                    local t = math.min(ADFieldWorkMode.UNCUT_PROBE, sl / 2)
                    local ok, c = false, nil
                    if crop ~= nil then
                        ok, c = pcall(crop, w.x + ux * t, w.z + uz * t)
                    end
                    if not ok or type(c) ~= "number" or c ~= 0 then
                        best, bestSide, bestCost = i, side, side + ahead
                    end
                end
            end
        end
    end
    return best, bestSide
end

-- morceau de reprise : celui sous la coupe quand elle est sur un autre rang que la machine (kn), sinon kn
function ADFieldWorkMode.cutSegment(vehicle, wps, from, to, hx, hz, kn, dn)
    local x, z = ADFieldWorkMode.longFrontCut(vehicle)
    if x == nil then
        return kn, dn
    end
    local kc, dc = ADFieldWorkMode.onPlanSegment(wps, from, to, x, z, hx, hz)
    if kc == nil then
        if kn ~= nil then
            return kn, dn
        end
        return ADFieldWorkMode.rowStartAhead(wps, from, to, x, z, hx, hz)
    end
    if kn ~= nil then
        local lo, hi = ADFieldWorkMode.rowBounds(wps, kn, from, to)
        if kc >= lo and kc < hi then
            return kn, dn
        end
    end
    trace("%s : récolte : coupe sur un autre rang que la machine : morceau %d (%.1f m de côté) au lieu de %s", nameOf(vehicle), kc, dc, tostring(kn))
    return kc, dc
end
-- [FP-FIN ventor-reprise-sur-place]

-- cap du véhicule (x, z) ou nil
function ADFieldWorkMode.vehicleHeading(v)
    local node = v ~= nil and v.components ~= nil and v.components[1] ~= nil and v.components[1].node or (v ~= nil and v.rootNode or nil)
    if node == nil or localDirectionToWorld == nil then
        return nil, nil
    end
    local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
    return dx, dz
end

-- (hook startWork) point de départ selon le choix, au départ donné par le joueur seulement
function ADFieldWorkMode.startPointIndex(mode, ctx, pv, index, from, to)
    local vehicle = mode ~= nil and mode.vehicle or nil
    local player = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.fpPlayerStart == true
    if vehicle ~= nil and vehicle.ad ~= nil then
        vehicle.ad.fpPlayerStart = nil
    end
    -- [FP-DEBUT Reprise-recalcul-sur-place 1.5.2.2]
    -- plan refait pendant le travail (recalcHere, voir AutonomousFieldWorkTeam.lua) : reprise au point le plus proche,
    -- sur tout le plan (pas seulement les fourrières), quel que soit le choix ; clic droit (reprendre au début) gardé
    local forceNear = ctx.recalcHere == true and not ctx.fromStart and pv ~= nil
    ctx.recalcHere = nil
    if not forceNear and (not player or ctx.fromStart or pv == nil) then
        return index
    end
    local choice = forceNear and "nearest" or ADFieldWorkMode.startPointFor(vehicle, ctx.key)
    local name = nameOf(vehicle)
    if forceNear then
        trace("%s : plan recalculé pendant le travail : reprise là où il est (point le plus proche)", name)
    end
    -- [FP-FIN Reprise-recalcul-sur-place 1.5.2.2]
    if choice == "first" then
        local work = workOf(ctx.key)
        if work ~= nil then
            for _, t in ipairs({ "headAt", "headDone", "headSkip", "headPass" }) do
                if work[t] ~= nil then work[t][ctx.vid] = nil end
            end
        end
        trace("%s : point de départ « Premier point » : départ au point %d (au lieu de %d)", name, from, index)
        return from
    end
    -- (21/11, 1.1.8.3) machine de récolte (ensileuse, moissonneuse) : clic gauche = reprise au point le plus proche de
    -- la course (dans son cap, sur sa ligne) ; clic droit = reprise au début (fromStart, plus haut)
    local harvester = vehicle.ad ~= nil and (vehicle.ad.isChopper == true or vehicle.ad.isHarvester == true)
    -- (21/11, 1.2.0.0, Big X champ 27, plan neuf : envoyée au point 655 au milieu du champ, à 151 m dans le maïs
    -- debout, fourrières sautées, aucun chemin) champ pas commencé (aucun avancement noté) : pas de reprise forcée au
    -- plus proche, le choix reste (Auto = point 1 avec nettoyage de départ et fourrières d'abord)
    -- (28/11, 1.3.6.5, 942 + Momentum 18 champ 27 : « Auto » renvoyait au point retenu 392, à 30 m) clic gauche,
    -- tous les outils : « Auto » = point du plan le plus proche ; « Premier point » choisi dans la fenêtre : gardé
    local leftClick = harvester or choice == "auto"
    if choice ~= "nearest" and leftClick then
        local w0 = workOf(ctx.key)
        local prog = ADFieldWorkMode.getProgress ~= nil and ADFieldWorkMode.getProgress(ctx) or nil
        local hAt = w0 ~= nil and w0.headAt ~= nil and tonumber(w0.headAt[ctx.vid]) or nil
        local hDone = w0 ~= nil and w0.headDone ~= nil and w0.headDone[ctx.vid] == true
        if (prog == nil or prog <= from) and (hAt == nil or hAt <= from) and not hDone then
            trace("%s : clic gauche, champ pas commencé (aucun avancement) : pas de reprise au plus proche, « %s » gardé", name, tostring(choice))
            harvester = false
            leftClick = false
        end
    end
    if choice ~= "nearest" and leftClick then
        trace("%s : clic gauche : reprise au point le plus proche%s (au lieu de « %s »)", name, harvester and " de la course" or "", tostring(choice))
        choice = "nearest"
    end
    if choice == "nearest" then
        local pos = ADFieldWorkMode.vehiclePos ~= nil and ADFieldWorkMode.vehiclePos(vehicle) or nil
        if pos == nil then
            trace("%s : point de départ « Point le plus proche » : position inconnue, départ au point %d", name, index)
            return index
        end
        local wps = pv.waypoints
        local R = ADFieldWorkMode.headFirstRow ~= nil and ADFieldWorkMode.headFirstRow(wps, from, to) or nil
        local work = workOf(ctx.key)
        local headAt = work ~= nil and work.headAt ~= nil and tonumber(work.headAt[ctx.vid]) or nil
        local headDone = work ~= nil and work.headDone ~= nil and work.headDone[ctx.vid] == true
        local headOpen = R ~= nil and not headDone
        local lo, hi = from, to
        if headOpen and ADFieldWorkMode.NEAREST_HEAD_FIRST and not forceNear then
            lo, hi = math.max(from, headAt or from), R - 1
        end
        local hx, hz = ADFieldWorkMode.vehicleHeading(vehicle)
        local k, d = nil, nil
        -- (22/11, 1.2.3.3, Lexion champ 56) machine de récolte posée sur
        -- une ligne du plan (point du plan dans son cap à moins de HERE_DIST m) : reprise là, pas sur une autre ligne
        local here = false
        if harvester then
            local kn, dn = ADFieldWorkMode.onPlanSegment(wps, from, to, pos.x, pos.z, hx, hz)
            kn, dn = ADFieldWorkMode.cutSegment(vehicle, wps, from, to, hx, hz, kn, dn) -- [FP ventor-reprise-sur-place]
            if kn ~= nil then
                k, d, here = kn, dn, true
                trace("%s : récolte : machine sur le plan (morceau %d, %.1f m de côté) : reprise là où elle est", name, k, d)
            end
        end
        if harvester and not here then
            k, d = ADFieldWorkMode.nearestUncutStart(wps, from, to, pos.x, pos.z, hx, hz)
            if k ~= nil then
                trace("%s : récolte : début de partie pas coupée le plus proche : point %d à %.0f m", name, k, d)
            end
        end
-- [FP-DEBUT Vigne-reprise-couloir]
        -- (05/12, vigne 249, Fendt 207 V + Mercury, 14:37 : reprise au point 177 à 10 m, 3,4 m de côté = couloir
        -- voisin, chemin refusé par les pieds de vigne) vigne : reprise sur la ligne du couloir où est le tracteur
        -- (morceau outil baissé dans son cap, à moins de VINE_HERE_DIST m de côté), là où il est ; clic droit
        -- (reprendre au début) inchangé ; aucun morceau trouvé : point le plus proche comme avant
        if k == nil and FPPlanStore ~= nil and ctx.key ~= nil then
            local plan = FPPlanStore.get(ctx.key)
            if type(plan) == "table" and plan.vine == true then
                local kv, dv = ADFieldWorkMode.onPlanSegment(wps, math.max(from, lo), math.min(to, hi), pos.x, pos.z, hx, hz, ADFieldWorkMode.VINE_HERE_DIST)
                if kv ~= nil then
                    k, d, here = kv, dv, true
                    trace("%s : vigne : tracteur dans le couloir de la ligne du point %d (%.1f m de côté) : reprise là où il est", name, k, d)
                else
                    trace("%s : vigne : tracteur sur aucune ligne du plan (%.1f m de côté au plus) : point le plus proche", name, ADFieldWorkMode.VINE_HERE_DIST)
                end
            end
        end
-- [FP-FIN Vigne-reprise-couloir]
        local uncutPicked = k ~= nil and not here
        if k == nil then
            k, d = ADFieldWorkMode.nearestWorkPoint(wps, from, to, pos.x, pos.z, lo, hi, hx, hz)
        end
        if k == nil then
            trace("%s : point de départ « Point le plus proche » : aucun point travaillé, départ au point %d", name, index)
            return index
        end
        -- (21/11, 1.1.8.3 champ 13 : Big X au bord de la culture, en bout de ligne, envoyée au point 871 au milieu de
        -- la ligne voisine) machine de récolte : reprise à l'endroit correct, au début de la partie pas coupée de cette ligne
        -- (en remontant la ligne tant que la culture est debout), pas au milieu
        if harvester and not uncutPicked and not here then
            local k0 = ADFieldWorkMode.uncutRowStart(wps, from, k)
            if k0 ~= nil and k0 < k then
                trace("%s : récolte : point %d au milieu de la ligne, reprise au début de la partie pas coupée : point %d", name, k, k0)
                k = k0
            end
        end
        ctx.skipHeadGuard = true
        if headOpen and k > math.max(from, headAt or from) and ADFieldWorkMode.noteHeadSkip ~= nil then
            ADFieldWorkMode.noteHeadSkip(ctx, math.max(from, headAt or from), math.min(k - 1, R - 1))
        end
        trace("%s : point de départ « Point le plus proche » : point %d à %.0f m (au lieu de %d)%s", name, k, d, index,
            headOpen and (ADFieldWorkMode.NEAREST_HEAD_FIRST and ", dans les fourrières pas faites" or ", fourrières pas faites : faites à la fin") or "")
        return math.min(to, k + 1) -- morceau k -> k + 1 (outil baissé) rejoint par la tâche
    end
    trace("%s : point de départ « Auto » : départ au point %d (reprise là où c'était, sinon le premier point)", name, index)
    return index
end

-- ------------------------------------------------------------------------------------------------------------
-- (20/11) Plus jamais de demi-tour au départ pour rejoindre le premier point (24/11 : tous les outils, plus
-- seulement la moissonneuse). Au départ du début de la part, le véhicule part de là où il est : premier morceau travaillé parmi les STRAIGHT_POINTS premiers points dont
-- l'axe est devant elle (écart et angle comme « rejoint en avançant » de FieldWorkTask.startJoin) ; les points
-- sautés sont notés comme fourrières sautées (faites à la fin de la part). Aucun ne va : départ habituel.
-- Le plan n'est pas recalculé, seul le point de départ change.
-- ------------------------------------------------------------------------------------------------------------
ADFieldWorkMode.STRAIGHT_START = true
ADFieldWorkMode.STRAIGHT_POINTS = 10  -- points du plan regardés depuis le début de la part
ADFieldWorkMode.STRAIGHT_MARGIN = 8   -- m en plus devant (coupe devant le centre de la moissonneuse)

-- PUR CALCUL : index k du morceau k -> k + 1 où partir tout droit, ou nil
function ADFieldWorkMode.straightStartPoint(wps, from, to, x, z, hx, hz)
    local hl = hx ~= nil and math.sqrt(hx * hx + hz * hz) or 0
    if hl < 0.01 or type(wps) ~= "table" then
        return nil
    end
    hx, hz = hx / hl, hz / hl
    local T = FieldWorkTask or {}
    local maxLat = T.MERGE_LATERAL or 4
    local cosMax = math.cos(T.MERGE_ANGLE or math.rad(35))
    local K, M = T.MERGE_K or 4, (T.MERGE_MIN or 6) + ADFieldWorkMode.STRAIGHT_MARGIN
    local down = false
    local last = math.min(to - 1, from + ADFieldWorkMode.STRAIGHT_POINTS - 1)
    for k = 1, last do
        local w, n = wps[k], wps[k + 1]
        if w.lower then down = true end
        if w.raise then down = false end
        if k >= from and down and not w.reverse and not n.reverse then
            local sx, sz = n.x - w.x, n.z - w.z
            local sl = math.sqrt(sx * sx + sz * sz)
            if sl > 0.01 then
                sx, sz = sx / sl, sz / sl
                local lat = math.abs((x - w.x) * -sz + (z - w.z) * sx)
                local along = (w.x - x) * sx + (w.z - z) * sz
                if sx * hx + sz * hz >= cosMax and lat <= maxLat and along >= K * lat + M then
                    return k, lat, along
                end
            end
        end
    end
    return nil
end

-- (hook startWork) départ tout droit (tous les outils), au début de la part seulement
function ADFieldWorkMode.straightStartIndex(mode, ctx, pv, index, from, to)
    local vehicle = mode ~= nil and mode.vehicle or nil
    if not ADFieldWorkMode.STRAIGHT_START or index ~= from or pv == nil or vehicle == nil then
        return index
    end
    local pos = ADFieldWorkMode.vehiclePos ~= nil and ADFieldWorkMode.vehiclePos(vehicle) or nil
    local hx, hz = ADFieldWorkMode.vehicleHeading(vehicle)
    if pos == nil or hx == nil then
        return index
    end
    local name = nameOf(vehicle)
    -- [FP-DEBUT arracheuse-entree-premier-point]
    -- (26/12 11h06, 1.8.2.8, OptiTraxx champ 27 : arrêtée à 5 m du repère, coupe 1 m avant le point 1 ; il faut ici 14 m
    -- devant le point de conduite : points 1 à 9 sautés, coupe posée au point 10, 6 m de culture laissés debout à l'entrée)
    -- arracheuse, plan qui commence par le dégagement de l'entrée : aucun point sauté, le 1er couloir part du bord
    local first = pv.waypoints ~= nil and pv.waypoints[from] or nil
    if first ~= nil and first.rootEntry == true then
        trace("%s : départ au point %d, début du dégagement de l'entrée : aucun point sauté", name, index)
        return index
    end
    -- [FP-FIN arracheuse-entree-premier-point]
    local k, lat, along = ADFieldWorkMode.straightStartPoint(pv.waypoints, from, to, pos.x, pos.z, hx, hz)
    -- (04/12 soir, vigne 249 : départ tout droit au point 9, 26 m devant, début de la ligne 1 jamais traité) vigne :
    -- aucun morceau outil baissé sauté au départ, sinon départ habituel au début de la part
    if k ~= nil and k > from and FPPlanStore ~= nil and ctx.key ~= nil then
        local plan = FPPlanStore.get(ctx.key)
        if type(plan) == "table" and plan.vine == true then
            local skipped = false
            for i = from, k - 1 do
                local w = pv.waypoints[i]
                if w ~= nil and w.lower then
                    skipped = true
                    break
                end
            end
            if skipped then
                trace("%s : vigne : départ tout droit au point %d refusé (début de rang sauté), départ habituel au point %d", name, k, index)
                return index
            end
        end
    end
    if k == nil then
        trace("%s : départ tout droit : aucun des %d premiers points devant lui, départ habituel au point %d", name,
            ADFieldWorkMode.STRAIGHT_POINTS, index)
        return index
    end
    if k > from and ADFieldWorkMode.noteHeadSkip ~= nil then
        ADFieldWorkMode.noteHeadSkip(ctx, from, k - 1)
    end
    ctx.skipHeadGuard = true
    trace("%s : départ tout droit au point %d (%.1f m de côté, %.0f m devant), sans demi-tour (au lieu de %d)", name, k, lat, along, index)
    return math.min(to, k + 1)
end
