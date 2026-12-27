-- [morceau] Watch : suivi des changements de terrain. Suite de FieldPlanGround.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanGround -- [morceau]
local FG, trace, call, numberOf, store = fpp.FG, fpp.trace, fpp.call, fpp.numberOf, fpp.store -- [morceau]
local floor, abs, huge = math.floor, math.abs, math.huge -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Calcul étalé : destination du véhicule conduit regardée de temps en temps, un peu de calcul par image
-- ------------------------------------------------------------------------------------------------------------
FG.sinceLook = 0

-- (28/11, 1.3.9.1) champs du joueur : contour du détecteur du jeu préparé d'avance, un champ après l'autre, au
-- calme (le détecteur avance image par image ; demandé tout de suite il n'a pas fini et la lecture du sol le remplace)
FG.PREPARE_AFTER_MS = 2000 -- ms après le début de la partie (1.3.9.2 : 2 s, détecteurs en parallèle)
FG.PARALLEL_STARTS = 1     -- départs de calcul (lecture du champ du jeu) par image

function FG:update(dt)
    if not FG.available() then
        return
    end
    FG.clock = (FG.clock or 0) + (dt or 0)
    if not FG.prepared then
        FG.sinceStart = (FG.sinceStart or 0) + (dt or 0)
        if FG.sinceStart >= FG.PREPARE_AFTER_MS then
            FG.prepared = true
            local ok, n = call(FG.prepareOwned)
            trace("contour des champs du joueur préparé d'avance : %s champ(s) en file", tostring(ok and n or "?"))
        end
    end
    if not FG.farmlandSub and g_messageCenter ~= nil and MessageType ~= nil and MessageType.FARMLAND_OWNER_CHANGED ~= nil then
        FG.farmlandSub = true
        call(g_messageCenter.subscribe, g_messageCenter, MessageType.FARMLAND_OWNER_CHANGED, function(_, farmlandId) FG.onFarmlandChanged(farmlandId) end, FG)
    end
    FG.sinceLook = FG.sinceLook + (dt or 0)
    if FG.sinceLook >= FG.PREFETCH_MS then
        FG.sinceLook = 0
        call(FG.lookAhead)
    end
    -- (28/11, 1.3.9.2) détecteurs du jeu en parallèle (une mise à jour chacun par image, presque rien) : tous les
    -- champs prêts en une ou deux secondes ; un seul calcul lourd (départ, lecture du sol) à la fois
    local heavy, started, i = false, 0, 1
    while i <= #FG.pending do
        local p = FG.pending[i]
        local ph = p.job.phase
        local run = false
        if ph == "game" then
            run = true
        elseif not heavy and (ph ~= "seed" or started < FG.PARALLEL_STARTS) then
            run, heavy = true, true
            if ph == "seed" then
                started = started + 1
            end
        end
        local remove = false
        if run then
            p.job.dt = dt
            local ok, done = call(p.job.step, p.job, FG.STEP_BUDGET)
            if not ok or done then
                remove = true
                if ok then
                    store(p.job)
                end
            end
        end
        if remove then
            table.remove(FG.pending, i)
        else
            i = i + 1
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (04/12) Champ changé en jeu (champs réunis, agrandis, rétrécis, parcelle achetée ou vendue) : contour gardé oublié
-- et refait, sans redémarrer ; le plan rangé devient alors périmé au moindre écart d'empreinte (FPPlanStale,
-- FG.wasChanged) et il est refait. Rien en tâche de fond : le contour gardé est relu quand on en a besoin
-- (FG.boundaryOf : plan demandé ou recalculé, départ, reprise, fenêtre), au plus une fois tous les WATCH_MS par
-- zone : points à WATCH_OFF m de part et d'autre du contour, tous les WATCH_STEP m ; changé si au moins WATCH_MIN
-- points et WATCH_SHARE des points ne disent plus la même chose qu'à la première lecture (dehors : sol de champ du
-- même propriétaire, pas d'herbe ; dedans : plus du champ).
-- ------------------------------------------------------------------------------------------------------------
FG.WATCH_MS = 10000
FG.WATCH_STEP = 6.0
FG.WATCH_OFF = 3.0
FG.WATCH_MIN = 3
FG.WATCH_SHARE = 0.03
FG.changed = {}        -- numéro de champ -> true : contour changé en jeu pendant la partie (FPPlanStale : tout écart compte)
FG.allChanged = false  -- parcelle achetée ou vendue pendant la partie

-- true si le contour du champ (numéro) a changé en jeu pendant la partie
function FG.wasChanged(fieldId)
    return FG.allChanged or (fieldId ~= nil and FG.changed[tostring(fieldId)] == true)
end

-- nombre de points changés et de points lus autour du contour de la zone z
function FG.changedPoints(z)
    local b = z.boundary
    if b == nil or #b < 3 then
        return 0, 0
    end
    local n = #b
    local area2 = 0
    for i = 1, n do
        local p, q = b[i], b[i % n + 1]
        area2 = area2 + p.x * q.z - q.x * p.z
    end
    local sgn = area2 >= 0 and 1 or -1
    local owner = nil
    local changed, total = 0, 0
    for i = 1, n do
        local p, q = b[i], b[i % n + 1]
        local dx, dz = q.x - p.x, q.z - p.z
        local len = math.sqrt(dx * dx + dz * dz)
        if len > 1e-6 then
            local ux, uz = dx / len, dz / len
            -- normale vers l'extérieur (contour dans le sens de sgn)
            local ox, oz = uz * sgn, -ux * sgn
            local k = math.max(1, floor(len / FG.WATCH_STEP))
            for j = 0, k - 1 do
                local t = (j + 0.5) * len / k
                local mx, mz = p.x + ux * t, p.z + uz * t
                local ix, iz = mx - ox * FG.WATCH_OFF, mz - oz * FG.WATCH_OFF
                local ex, ez = mx + ox * FG.WATCH_OFF, mz + oz * FG.WATCH_OFF
                if owner == nil then
                    owner = FG.ownerAt(ix, iz)
                end
                total = total + 2
                if not FG.isFieldGround(ix, iz) then
                    changed = changed + 1
                end
                if FG.isFieldGround(ex, ez) and FG.isGrass(ex, ez) ~= true and owner ~= nil and FG.ownerAt(ex, ez) == owner then
                    changed = changed + 1
                end
            end
        end
    end
    return changed, total
end

-- oublie la zone z (tous les champs du jeu qui la partagent) et relance son calcul étalé
function FG.forget(z, why)
    local fields = {}
    for f, zz in pairs(FG.zones) do
        if zz == z then
            fields[#fields + 1] = f
        end
    end
    for _, f in ipairs(fields) do
        FG.zones[f] = nil
        FG.changed[tostring(numberOf(f))] = true
    end
    for _, f in ipairs(fields) do
        FG.request(f)
    end
    trace("champ %s : %s : contour oublié, refait (le plan rangé sera refait s'il ne va plus)", tostring(fields[1] ~= nil and numberOf(fields[1]) or "?"), why)
end

-- relit la zone gardée du champ si elle n'a pas été relue depuis WATCH_MS ; true si elle a été oubliée
function FG.recheck(field)
    local z = FG.zones[field]
    if z == nil or z.failed or z.boundary == nil or field.fpVine ~= nil then
        return false
    end
    local now = FG.clock or 0
    if z.checkedAt ~= nil and now - z.checkedAt < FG.WATCH_MS then
        return false
    end
    z.checkedAt = now
    local changed, total = FG.changedPoints(z)
    -- première lecture : écart de base (contour simplifié, bandes étroites), seuls les écarts en plus comptent
    if z.watchBase == nil then
        z.watchBase = changed
        return false
    end
    local more = changed - z.watchBase
    if total > 0 and more >= FG.WATCH_MIN and more >= FG.WATCH_SHARE * total then
        FG.forget(z, string.format("sol changé autour du contour (%d point(s) de plus sur %d)", more, total))
        return true
    end
    return false
end

-- parcelle achetée ou vendue : contours des champs de cette parcelle oubliés (les voisins sont relus à la demande,
-- FG.recheck) ; parcelle inconnue : tous
function FG.onFarmlandChanged(farmlandId)
    if farmlandId == nil then
        FG.reset()
        FG.allChanged = true
        trace("parcelle achetée ou vendue : contours des champs oubliés, refaits à la demande")
        return
    end
    local n = 0
    for _, f in ipairs(FG.fields()) do
        local land = f.farmland
        if type(land) == "table" and land.id == farmlandId then
            FG.changed[tostring(numberOf(f))] = true
            local z = FG.zones[f]
            if z ~= nil then
                for g, zz in pairs(FG.zones) do
                    if zz == z then
                        FG.zones[g] = nil
                        FG.changed[tostring(numberOf(g))] = true
                    end
                end
            end
            n = n + 1
        end
    end
    trace("parcelle %s achetée ou vendue : %d champ(s) oublié(s), refaits à la demande", tostring(farmlandId), n)
end

function FG:deleteMap()
    FG.reset()
end

if addModEventListener ~= nil then
    addModEventListener(FG)
end

