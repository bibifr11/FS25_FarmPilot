-- [morceau] Pick : choix et échange de la masse. Suite de AutonomousMassAuto.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADMassAuto = nil end -- [morceau]
local fpp = FarmPilotParts.AutonomousMassAuto -- [morceau]
local log, nameOf, kgText, label = fpp.log, fpp.nameOf, fpp.kgText, fpp.label -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Choix de la masse
-- ------------------------------------------------------------------------------------------------------------
-- masse visée par un autre tracteur (en route pour l'atteler, ou choisie à la main)
local function reservedByOther(vehicle, mass)
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    for _, v in pairs(system ~= nil and system.vehicles or {}) do
        if v ~= vehicle and v.ad ~= nil and v.ad.stateModule ~= nil then
            local mode = v.ad.modes ~= nil and v.ad.modes[AutoDrive.MODE_AUTONOMOUS] or nil
            if mode ~= nil and mode.fetchTool == mass and v.ad.stateModule:isActive() then
                return true
            end
            if v.ad.stateModule.getFpFrontTool ~= nil and v.ad.stateModule:getFpFrontTool() == mass then
                return true
            end
        end
    end
    return false
end

ADMassAuto.stuckSaid = {}
ADMassAuto.justDropped = {}            -- (28/11) tracteur → { tool, t } : masse qu'il vient de poser
ADMassAuto.JUST_DROPPED_TIME = 180000  -- ms : pas reprise pendant ça
ADMassAuto.UNREACHABLE_TIME = 600000   -- ms : pas choisie de nouveau pendant ça

-- masses des zones que ce tracteur peut prendre : { { tool, kg, zone } }
function ADMassAuto.zoneMasses(vehicle, zones)
    local out = {}
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    for _, v in pairs(system ~= nil and system.vehicles or {}) do
        if ADAutonomousManager.isMass(v) then
            local okF, fetchable = FarmPilotCall(ADAutonomousManager.isFetchableFront, vehicle, v)
            if okF and fetchable then
                local zone = ADMassZone.zoneOf(v, zones)
                -- (28/11, 1.3.7.5) jamais celle qu'il vient de poser (il la reprenait, la reposait, sans fin)
                local just = ADMassAuto.justDropped[vehicle]
                local dropped = just ~= nil and just.tool == v and g_time ~= nil and g_time - just.t < ADMassAuto.JUST_DROPPED_TIME
                local unr = ADMassAuto.unreachable[vehicle] ~= nil and ADMassAuto.unreachable[vehicle][v] or nil
                local blocked = unr ~= nil and g_time ~= nil and g_time - unr < ADMassAuto.UNREACHABLE_TIME
                if zone ~= nil and not dropped and not blocked and not reservedByOther(vehicle, v) then
                    -- (28/11) reprise là où elle est vraiment (son point d'attelage, son axe) ; coincée entre les autres
                    -- (il faudrait les pousser) : pas prise, on le dit
                    local hitch = ADAutonomousManager.frontHitch(vehicle, v)
                    if hitch ~= nil and not ADMassZone.approachClear(vehicle, hitch.x, hitch.z, hitch.dirX, hitch.dirZ, { v }) then
                        if not ADMassAuto.stuckSaid[v] then
                            ADMassAuto.stuckSaid[v] = true
                            log("%s : « %s » coincée dans « %s » (une autre masse ou un véhicule devant elle) : pas prise, à remettre dans une place à la main",
                                nameOf(vehicle), label(v), tostring(zone.name))
                        end
                    else
                        ADMassAuto.stuckSaid[v] = nil
                        out[#out + 1] = { tool = v, kg = ADAutonomousManager.massKg(v) or 0, zone = zone }
                    end
                end
            end
        end
    end
    return out
end

-- la meilleure parmi les candidates (palier par palier), ou nil, palier
function ADMassAuto.pick(candidates, advised)
    for _, tol in ipairs(ADMassAuto.TOLERANCES) do
        local best, bestD = nil, nil
        for _, c in ipairs(candidates) do
            local d = math.abs(c.kg - advised)
            if d <= tol then
                local better = best == nil or d < bestD - 0.5
                if not better and best ~= nil and math.abs(d - bestD) <= 0.5 then
                    -- égalité : celle attelée, puis la plus lourde
                    if c.current and not best.current then
                        better = true
                    elseif c.current == best.current and c.kg > best.kg then
                        better = true
                    end
                end
                if better then
                    best, bestD = c, d
                end
            end
        end
        if best ~= nil then
            return best, tol
        end
    end
    return nil, nil
end

-- outil de la ligne « Outil » (sinon celui attelé)
local function rearTool(vehicle)
    if ADMassAutoModes ~= nil then
        local t = ADMassAutoModes.rearTool(vehicle) -- modes avec benne : la benne attelée, voir MassAutoModes.lua
        if t ~= nil then
            return t
        end
    end
    if ADSeederManager ~= nil and ADSeederManager.rowTool ~= nil then
        return ADSeederManager.rowTool(vehicle, false)
    end
    return vehicle.ad.stateModule:getFpTool()
end

-- nil = « Masse auto » pas choisie ; sinon { action = keep / fetch / swap / drop, why, fetch, drop, slot, zone, advised }
function ADMassAuto.decide(vehicle)
    local sm = vehicle.ad.stateModule
    if sm.getFpFrontAuto == nil or not sm:getFpFrontAuto() then
        return nil
    end
    if ADHeaderFlow ~= nil and ADHeaderFlow.isCombine ~= nil and ADHeaderFlow.isCombine(vehicle) then
        return nil
    end
    local current = ADAutonomousManager.frontObject(vehicle)
    if current ~= nil and not ADAutonomousManager.isMass(current) then
        return { action = "keep", why = string.format("outil avant attelé (%s)", label(current)) }
    end
    local tool = rearTool(vehicle)
    if tool == nil then
        return { action = "keep", why = "pas d'outil sur la ligne « Outil »" }
    end
    local okA, advised, info = FarmPilotCall(ADMassAuto.advisedKg, vehicle, tool)
    if not okA then
        log("ERREUR calcul : %s", tostring(advised))
        advised = nil
    end
    if advised == nil then
        return { action = "keep", why = "masse conseillée inconnue (" .. tostring(info) .. ")" }
    end
    local curKg = current ~= nil and (ADAutonomousManager.massKg(current) or 0) or 0
    -- (25/11) modes avec remorque : toujours au moins une masse devant (remorque à palettes : pas de charge connue)
    local minOne = ADMassAutoModes ~= nil and ADMassAutoModes.rowOn ~= nil and ADMassAutoModes.rowOn(vehicle)
    if minOne and #ADMassZone.list() > 0 then
        -- (06/12) masse tampon : celle déjà attelée compte aussi (sinon pose de la 750 pour la 1 500, puis reprise de la 750)
        local lightest = (current ~= nil and curKg > 0) and curKg or nil
        for _, c in ipairs(ADMassAuto.zoneMasses(vehicle, ADMassZone.list())) do
            if (c.kg or 0) > 0 and (lightest == nil or c.kg < lightest) then
                lightest = c.kg
            end
        end
        if lightest ~= nil and advised < lightest then
            log("%s : masse conseillée %s kg relevée à %s kg (au moins une masse avec une remorque)", vehicle:getName(), kgText(advised), kgText(lightest))
            advised = lightest
        end
    end
    -- (03/12) sans masse attelée : moins de MIN_NEEDED kg conseillés = pas de masse ; à partir de MIN_NEEDED, une masse
    -- (la plus proche du conseil, « pas de masse » n'est plus un choix)
    local needMass = false
    if current == nil and not minOne then
        if advised < ADMassAuto.MIN_NEEDED then
            return { action = "keep", advised = advised, info = info, currentKg = 0,
                toolLabel = ADAutonomousManager.toolLabel(tool),
                why = string.format("pas de masse : %s kg conseillés, moins de %s kg", kgText(advised), kgText(ADMassAuto.MIN_NEEDED)) }
        end
        needMass = true
    end
    local d = { advised = advised, info = info, toolLabel = ADAutonomousManager.toolLabel(tool), currentKg = curKg }
    vehicle.ad.fpMassLastAdvised = advised -- (28/11) pour choisir une autre masse si celle-ci ne peut pas être attelée
    vehicle.ad.fpMassOtherTries = 0
    if not (minOne and current == nil) and not needMass and math.abs(curKg - advised) <= ADMassAuto.TOLERANCES[1] then
        d.action, d.why = "keep", string.format("%s attelée, à %s kg près", label(current), kgText(math.abs(curKg - advised)))
        return d
    end
    local zones = ADMassZone.list()
    if #zones == 0 then
        d.action, d.why = "keep", "pas de zone des masses (bouton « Zone des masses » de la destination)"
        return d
    end
    local candidates = {}
    if current ~= nil or not (minOne or needMass) then
        candidates[1] = { tool = current, kg = curKg, current = true }
    end
    if current ~= nil and not minOne and advised < ADMassAuto.MIN_NEEDED then
        -- (03/12) pas de masse : poser la sienne, seulement sous MIN_NEEDED kg conseillés (sinon pose puis reprise)
        candidates[#candidates + 1] = { tool = nil, kg = 0 } -- pas de masse : poser la sienne
    end
    for _, c in ipairs(ADMassAuto.zoneMasses(vehicle, zones)) do
        candidates[#candidates + 1] = c
    end
    local seen = {}
    for _, c in ipairs(candidates) do
        seen[#seen + 1] = string.format("%s%s", c.current and "attelée " or (c.tool == nil and "sans " or ""), kgText(c.kg))
    end
    log("%s : masses possibles (conseillée %s kg) : %s", vehicle:getName(), kgText(advised), table.concat(seen, ", "))
    local best, tol = ADMassAuto.pick(candidates, advised)
    if best == nil then
        -- (19/11) rien à 1 t près : la plus proche quand même (une masse trop légère vaut mieux que rien)
        local bestD = nil
        for _, c in ipairs(candidates) do
            local dd = math.abs(c.kg - advised)
            if bestD == nil or dd < bestD - 0.5 or (math.abs(dd - bestD) <= 0.5 and c.current) then
                best, bestD = c, dd
            end
        end
        if best == nil or best.current then
            d.action, d.why = "keep", "aucune masse de la zone plus proche que celle attelée"
            return d
        end
        tol = bestD
        log("%s : aucune masse à 1 t près : la plus proche quand même (%s kg, écart %s kg)", vehicle:getName(), kgText(best.kg), kgText(bestD))
    end
    d.tolerance = tol
    if best.current then
        d.action, d.why = "keep", string.format("%s attelée reste la plus proche (palier %s kg)", label(current), kgText(tol))
        return d
    end
    if current ~= nil then
        -- la masse attelée va dans une place libre de la zone la plus proche (celle de la nouvelle masse d'abord)
        local order = {}
        if best.zone ~= nil then
            order[1] = best.zone
        end
        local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
        table.sort(zones, function(a, b)
            return MathUtil.vector2Length(a.wp.x - vx, a.wp.z - vz) < MathUtil.vector2Length(b.wp.x - vx, b.wp.z - vz)
        end)
        for _, g in ipairs(zones) do
            if g ~= best.zone then
                order[#order + 1] = g
            end
        end
        for _, g in ipairs(order) do
            local p = ADMassZone.freePlace(g, { vehicle, current })
            if p ~= nil then
                d.slot, d.zone = p, g
                break
            end
        end
        if d.slot == nil then
            d.action, d.why = "keep", "pas de place libre dans la zone des masses pour poser " .. label(current)
            return d
        end
    end
    d.fetch, d.drop = best.tool, current
    if current ~= nil then
        ADMassAuto.justDropped[vehicle] = { tool = current, t = g_time or 0 }
    end
    d.action = best.tool == nil and "drop" or (current ~= nil and "swap" or "fetch")
    d.why = string.format("%s à %s kg près (palier %s kg)", label(best.tool), kgText(math.abs(best.kg - advised)), kgText(tol))
    return d
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes
-- ------------------------------------------------------------------------------------------------------------
-- place de la zone pour la dépose : même forme que ADFrontFlow.parkSlot (attelage avant du tracteur à l'arrivée,
-- direction de la place vers la sortie) ; entry : m devant la place où le chemin arrive ; massZone : la zone
function ADMassAuto.dropSlot(vehicle, d)
    local p = d.slot
    -- (28/11) tout droit de ENTRY m si la place devant est libre, sinon ENTRY_MIN m
    local entry = ADMassZone.ENTRY
    if ADMassZone.ENTRY_MIN ~= nil and not ADMassZone.approachClear(vehicle, p.x, p.z, p.dirX, p.dirZ, { vehicle, d.drop }, ADMassZone.ENTRY) then
        entry = ADMassZone.ENTRY_MIN
    end
    local slot = { x = p.x, y = p.y, z = p.z, dirX = p.dirX, dirZ = p.dirZ, entry = entry, massZone = d.zone }
    local len = (vehicle.size ~= nil and vehicle.size.length) or 6
    local ml = (d.drop ~= nil and d.drop.size ~= nil and d.drop.size.length) or 1
    return slot, len + ml + ADMassZone.EXIT_MARGIN
end

-- (20/11) fin de travail : place libre pour ranger la masse attelée ; { slot, back, zone } ou nil, pourquoi
-- near : { x, z } d'où chercher la zone la plus proche (place du tracteur, sinon le tracteur)
function ADMassAuto.endDrop(vehicle, near, always)
    local sm = vehicle.ad.stateModule
    if not always and (sm.getFpFrontAuto == nil or not sm:getFpFrontAuto()) then
        return nil, "« Masse auto » pas choisie"
    end
    if ADHeaderFlow ~= nil and ADHeaderFlow.isCombine ~= nil and ADHeaderFlow.isCombine(vehicle) then
        return nil, "moissonneuse"
    end
    local current = ADAutonomousManager.frontObject(vehicle)
    if current == nil or not ADAutonomousManager.isMass(current) then
        return nil, "pas de masse attelée"
    end
    local zones = ADMassZone.list()
    if #zones == 0 then
        return nil, "pas de zone des masses"
    end
    table.sort(zones, function(a, b)
        return MathUtil.vector2Length(a.wp.x - near.x, a.wp.z - near.z) < MathUtil.vector2Length(b.wp.x - near.x, b.wp.z - near.z)
    end)
    for _, g in ipairs(zones) do
        local p = ADMassZone.freePlace(g, { vehicle, current })
        if p ~= nil then
            local slot, back = ADMassAuto.dropSlot(vehicle, { slot = p, zone = g, drop = current })
            return { slot = slot, back = back, zone = g, mass = current }
        end
    end
    return nil, "toutes les places des zones des masses sont prises"
end

ADMassAuto.install()
