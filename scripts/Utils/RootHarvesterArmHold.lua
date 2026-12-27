-- [morceau] Hold : position du bras pendant le vidage. Suite de RootHarvesterArm.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADRootArm = nil end -- [morceau]
local fpp = FarmPilotParts.RootHarvesterArm -- [morceau]
local log, vehicleName, rootNodeOf, meters, rootOf, setAxis = fpp.log, fpp.vehicleName, fpp.rootNodeOf, fpp.meters, fpp.rootOf, fpp.setAxis -- [morceau]

local function now()
    return g_time or 0
end

-- ------------------------------------------------------------------------------------------------------------
-- Prise en main, tenue, retour
-- ------------------------------------------------------------------------------------------------------------
function ADRootArm.newUnloader(combine, st, unloader, t)
    st.unloader = unloader
    st.root = rootOf(unloader)
    st.units = AutoDrive.getAllImplements(st.root, true) or { st.root }
    st.set = {}
    for _, unit in ipairs(st.units) do
        st.set[unit] = true
    end
    local side = ADRootHarvester.readTipSide(combine)
    st.m = (side == 0) and 1 or -side -- côté de l'attelage tourné vers la machine une fois le long d'elle
    st.t0, st.scan, st.edge = t, nil, nil
    st.hAll, st.hWide, st.hSure, st.hPlace, st.by, st.solid, st.liveTop = nil, nil, nil, nil, nil, true, nil
    st.phase, st.stopT, st.goneT, st.clear, st.why, st.lowering = "arrive", nil, nil, nil, nil, nil
    st.leaving, st.rising, st.holdHere, st.latchTop, st.calmT, st.top = nil, nil, nil, nil, nil, nil
    st.status, st.pending = nil, nil
    if combine.ad.fpArmEnd ~= nil then
        combine.ad.fpArmEnd.less = nil -- [FP benne-bout-reel-du-bras] une autre benne : sa place repart du bout réel
    end
end

function ADRootArm.take(combine, unloader, t, dist)
    local tools, notes = ADRootArm.findTools(combine)
    local st = { tools = tools, below = ADRootArm.DEFAULT_BELOW, b0 = ADRootArm.DEFAULT_BELOW, chain = {} }
    for i, tool in ipairs(tools) do
        st.chain[i] = tool
    end
    table.sort(st.chain, function(a, b) return a.depth < b.depth end) -- du bout du bras vers la machine
    ADRootArm.newUnloader(combine, st, unloader, t)
    log("%s : benne %s à %.0f m, bras pris en main. Éléments du bras : %s", vehicleName(combine), vehicleName(st.root), dist or 0, notes)
    return st
end

function ADRootArm.updatePhase(combine, st, t)
    local over = ADRootArm.tipOverTrain(combine, st, 0.5, true)
    local speed = st.root.lastSpeedReal or 0
    if st.phase == "place" then
        if not over then
            st.phase, st.stopT, st.leaving, st.latchTop, st.calmT = "arrive", nil, nil, nil, nil
            log("%s : la benne %s n'est plus sous le bras", vehicleName(combine), vehicleName(st.root))
        elseif speed > ADRootArm.LEAVE_SPEED then
            -- elle repart : le bras remonte au-dessus de tout l'attelage, la benne attend sur place qu'il y soit
            st.phase, st.stopT, st.leaving, st.latchTop, st.calmT = "arrive", nil, true, nil, nil
            log("%s : la benne %s repart, le bras remonte au-dessus de tout l'attelage avant qu'elle bouge", vehicleName(combine), vehicleName(st.root))
        end
        return
    end
    if not over then
        st.leaving = nil
    end
    -- en place : arrêtée sous le bras, et pas retenue par le bras lui-même
    if over and speed <= ADRootArm.STOP_SPEED and st.clear ~= false then
        st.stopT = st.stopT or t
        if t - st.stopT >= ADRootArm.PLACE_STOP_MS then
            st.phase, st.leaving = "place", nil
            log("%s : benne %s arrêtée sous le bras, le bras se met en position de vidage", vehicleName(combine), vehicleName(st.root))
        end
    else
        st.stopT = nil
    end
end

-- journal : un état du bras est écrit quand il a tenu LOG_SETTLE (« trop bas » : tout de suite, puis tous les LOG_WAIT)
local function note(combine, st, t, status, top)
    if status == st.status then
        st.pending = nil
        if status ~= "trop bas" or t - (st.statusT or 0) < ADRootArm.LOG_WAIT then
            return
        end
    elseif status ~= "trop bas" then
        if st.pending ~= status then
            st.pending, st.pendingT, st.pendingUnder = status, t, st.under
            return
        end
        if t - st.pendingT < ADRootArm.LOG_SETTLE then
            return
        end
    end
    st.status, st.statusT, st.pending = status, t, nil
    local name, benne = vehicleName(combine), vehicleName(st.root)
    if status == "monte" then
        log("%s : dessous du bras à %.2f m du sol, il faut %.2f m pour la benne %s : le bras monte", name, st.pendingUnder or st.under, st.need, benne)
    elseif status == "descend" then
        log("%s : benne %s en place, le bras redescend en position de vidage (dessous à %.2f m, voulu %.2f m)", name, benne, st.pendingUnder or st.under, st.need)
    elseif status == "trop bas" then
        log("%s : %s (dessous du bras %.2f m, bande de la benne %.2f m) : la benne %s ne s'engage pas sous le bras", name,
            tostring(st.why), st.under, top, benne)
    elseif status == "en position" then
        local less = combine.ad ~= nil and combine.ad.fpArmEnd ~= nil and combine.ad.fpArmEnd.less or nil
        if less ~= nil and st.lessSaid ~= less then
            st.lessSaid = less
            log("%s : bras trop bas près de la machine pour la benne %s : sa place est écartée de %.0f cm", name, benne, less * 100)
        end
        log("%s : bras en position pour la benne %s%s : dessous à %.2f m du sol (voulu %.2f m ; haut de l'attelage %.2f m, bande sous le bras %s m%s)%s",
            name, benne, st.phase == "place" and " en place" or (st.leaving and " qui repart" or " qui arrive"), st.under, st.need, st.hAll, meters(st.hWide),
            st.phase == "place" and string.format(", autour du bras ici %.2f m", st.top) or "",
            st.under < st.need - ADRootArm.DEADBAND and (st.frozen and " ; un élément du bras est tenu bloqué par le jeu" or " ; bras en haut de sa course") or "")
    end
end

-- mesures autour du bras, toutes les interval ms
local function refresh(combine, st, t, interval, live)
    if st.tUnder == nil or t < st.tUnder or t - st.tUnder >= interval then
        st.tUnder = t
        ADRootArm.measureBelow(combine, st)
        if live then
            ADRootArm.measureLive(combine, st)
        else
            st.liveTop = nil
        end
    end
    st.under = ADRootArm.underNow(combine, st)
end

-- bras tenu pour la benne st.unloader
function ADRootArm.hold(combine, st, dt, t)
    ADRootArm.scanStep(combine, st, t)
    refresh(combine, st, t, ADRootArm.UNDER_INTERVAL, ADRootArm.tipOverTrain(combine, st, ADRootArm.LIVE_NEAR, false))
    if st.hAll == nil then
        st.clear, st.why = false, "mesure de la benne en cours"
        return
    end
    ADRootArm.updatePhase(combine, st, t)
    local top = st.hAll
    if st.phase == "place" then
        top = ADRootArm.placeTop(combine, st)
        -- tant que la benne bouge, ou attend le bras, le plus haut compté reste : le bras ne fait pas de va-et-vient
        if (st.root.lastSpeedReal or 0) <= ADRootArm.STOP_SPEED and st.clear ~= false then
            st.calmT = st.calmT or t
        else
            st.calmT = nil
        end
        if st.calmT ~= nil and t - st.calmT >= ADRootArm.PLACE_STOP_MS then
            st.latchTop = nil
        elseif st.latchTop == nil or top > st.latchTop then
            st.latchTop = top
        end
        if st.latchTop ~= nil and st.latchTop > top then
            top = st.latchTop
        end
    elseif st.liveTop ~= nil and st.liveTop > top then
        top = st.liveTop -- quelque chose de plus haut que prévu passe sous le bras
    end
    st.top, st.need = top, top + (st.phase == "place" and ADRootArm.PLACE_MARGIN or ADRootArm.MARGIN)
    local missing = st.need - st.under
    local moved, atTop, lowering = false, false, false
    if missing > ADRootArm.DEADBAND then
        st.lowering = nil
        moved, atTop = ADRootArm.raise(combine, st, dt, missing)
    else
        if st.phase ~= "place" or -missing <= ADRootArm.DEADBAND then
            st.lowering = nil
        elseif -missing > ADRootArm.LOWER_BAND then
            st.lowering = true
        end
        if st.lowering then
            moved = ADRootArm.lower(combine, st, dt, -missing)
            lowering = moved
            if not moved then
                st.lowering = nil -- revenu où il était avant : pas plus bas
            end
        end
    end
    local sure = st.hSure or st.hWide or st.hAll
    if st.under >= top + ADRootArm.GATE_CLEAR then
        st.clear, st.why = true, nil
    elseif moved and not lowering then
        st.clear, st.why = false, "le bras monte"
    elseif atTop and st.solid and st.under < sure + ADRootArm.MIN_CLEAR then
        st.clear = false
        ADRootArm.giveRoom(combine, st) -- [FP benne-bout-reel-du-bras]
        st.why = string.format(#st.tools == 0 and "bras %.2f m trop bas, et aucun de ses éléments n'est commandé (le lever à la main)"
            or (st.frozen and "bras %.2f m trop bas, un de ses éléments est tenu bloqué par le jeu" or "bras en haut de sa course, %.2f m trop bas"),
            sure + ADRootArm.MIN_CLEAR - st.under)
    else
        st.clear, st.why = true, nil
    end
    -- bande seule dégagée : la benne ne passe dessous que dans l'axe de sa voie (voir RootHarvesterLane.lua)
    st.stripOnly = st.clear and st.under < st.hAll + ADRootArm.MIN_CLEAR
    -- benne déjà sous le bras (en place, ou qui en repart) et bras qui monte pour elle : elle attend sur place
    st.rising = moved and not lowering
    st.holdHere = st.clear == false and st.rising and (st.phase == "place" or st.leaving == true)
    if moved then
        note(combine, st, t, lowering and "descend" or "monte", sure)
    elseif not st.clear then
        note(combine, st, t, "trop bas", sure)
    else
        note(combine, st, t, "en position", sure)
    end
end

local function distanceBetween(a, b)
    local na, nb = rootNodeOf(a), rootNodeOf(b)
    if na == nil or nb == nil or (entityExists ~= nil and not (entityExists(na) and entityExists(nb))) then
        return math.huge
    end
    local ax, _, az = getWorldTranslation(na)
    local bx, _, bz = getWorldTranslation(nb)
    return math.sqrt((ax - bx) * (ax - bx) + (az - bz) * (az - bz))
end

-- une arracheuse, sa benne appelée (nil si aucune) : appelé à chaque image
function ADRootArm.update(combine, unloader, dt)
    local ad = combine.ad
    local st = ad.fpArm
    if st == nil and unloader == nil then
        return
    end
    if ad.fpArmFold ~= nil then
        return -- [FP bras-un-seul-etat] bras relevé (FieldWorkTaskPipeFold.lua) : pris en main une fois redéplié
    end
    local working = ADRootHarvester.isRoot(combine) and ADRootHarvester.isWorking(combine)
    local dist = unloader ~= nil and distanceBetween(unloader, combine) or math.huge
    local t = now()
    if working and unloader ~= nil then
        ADRootArm.findEnd(combine, t) -- [FP benne-bout-reel-du-bras]
    end
    if st == nil then
        if not working or dist > ADRootArm.NEAR then
            return
        end
        st = ADRootArm.take(combine, unloader, t, dist)
        ad.fpArm = st
    end
    if st.phase == "restore" then
        if working and unloader ~= nil and dist <= ADRootArm.NEAR then
            ADRootArm.newUnloader(combine, st, unloader, t)
            log("%s : benne %s à %.0f m, le bras est repris en main", vehicleName(combine), vehicleName(st.root), dist)
        else
            -- le bras ne redescend sur rien : un véhicule resté dessous (la benne qui repart...) le fait attendre
            refresh(combine, st, t, ADRootArm.RESTORE_INTERVAL, true)
            local room = nil
            if st.liveTop ~= nil then
                room = st.under - (st.liveTop + ADRootArm.MARGIN)
                if room <= ADRootArm.DEADBAND then
                    if not st.waitLogged then
                        st.waitLogged = true
                        log("%s : un véhicule est encore sous le bras (haut à %.2f m, dessous du bras à %.2f m) : le bras attend avant de revenir où il était",
                            vehicleName(combine), st.liveTop, st.under)
                    end
                    return
                end
            end
            if not ADRootArm.lower(combine, st, dt, room) then
                log("%s : bras revenu où il était", vehicleName(combine))
                ad.fpArm = nil
            end
            return
        end
    end
    local here = working and unloader ~= nil and dist <= ADRootArm.FAR
    if here and rootOf(unloader) ~= st.root then
        if dist <= ADRootArm.NEAR then
            ADRootArm.newUnloader(combine, st, unloader, t)
            log("%s : autre benne (%s) à %.0f m, nouvelles mesures", vehicleName(combine), vehicleName(st.root), dist)
        else
            here = false
        end
    end
    if not here then
        st.goneT = st.goneT or t
        if t < st.goneT or t - st.goneT > ADRootArm.GONE_MS then
            st.phase, st.clear, st.why, st.waitLogged, st.tUnder, st.scan = "restore", nil, nil, nil, nil, nil
            log("%s : plus de benne près de la machine, le bras revient où il était", vehicleName(combine))
        end
        return
    end
    st.goneT = nil
    ADRootArm.hold(combine, st, dt, t)
end

-- Position de vidage prévue (benne en place) : le bras y est mis le temps de lire fn(), puis remis où il est, dans
-- la même image (comme les essais de findTools : rien n'est affiché ni commandé). Sert à la voie de la benne, qui
-- se règle sur le bout du bras tel qu'il sera au vidage et non tel qu'il est, plus haut, pendant l'arrivée.
-- Rend true et ce que rend fn ; nil : bras pas tenu, pas encore de mesure, ou déjà à cette hauteur (lire tel quel).
function ADRootArm.atPlacePose(combine, fn)
    local st = combine ~= nil and combine.ad ~= nil and combine.ad.fpArm or nil
    if st == nil or st.tools == nil or #st.tools == 0 or st.hAll == nil or st.phase == "restore" then
        return nil
    end
    -- machine qui roule (vidage en roulant) : la benne ne s'arrête pas, le bras reste comme il est : lire tel quel
    if (combine.lastSpeedReal or 0) > ADRootArm.STOP_SPEED then
        return nil
    end
    local top = st.hPlace or st.hWide or st.hAll
    if st.phase == "place" and st.top ~= nil then
        top = st.top
    end
    local need = top + ADRootArm.PLACE_MARGIN
    local off = ADRootArm.underNow(combine, st) - need
    if off >= -ADRootArm.DEADBAND and off <= ADRootArm.LOWER_BAND then
        return nil
    end
    local saved = {}
    for i, tool in ipairs(st.tools) do
        local rx, ry, rz = getRotation(tool.t.node)
        saved[i] = { rx, ry, rz }
    end
    local function put(i, rot)
        local tool = st.tools[i]
        setAxis(tool.t.node, tool.axis, rot, saved[i][1], saved[i][2], saved[i][3])
    end
    local function highEnough()
        return ADRootArm.underNow(combine, st) >= need
    end
    -- la même suite que la montée : depuis la position d'avant, un élément après l'autre, de ce qu'il faut
    for i = 1, #st.tools do
        put(i, st.tools[i].orig)
    end
    for i, tool in ipairs(st.tools) do
        if highEnough() then
            break
        end
        put(i, tool.up)
        if highEnough() then
            local low, high = tool.orig, tool.up
            for _ = 1, 12 do
                local mid = (low + high) / 2
                put(i, mid)
                if highEnough() then
                    high = mid
                else
                    low = mid
                end
            end
            put(i, high)
            break
        end
    end
    if not highEnough() then
        ADRootArm.putOver(combine, st, need) -- [FP bras-au-dela-butee] RootHarvesterArmOver.lua
    end
    local ok, a, b = pcall(fn)
    for i, tool in ipairs(st.tools) do
        setRotation(tool.t.node, saved[i][1], saved[i][2], saved[i][3])
    end
    if not ok then
        error(a, 0)
    end
    return true, a, b
end

-- la benne vehicle peut-elle s'engager sous le bras de combine ? rend libre, raison, bande seule dégagée, et
-- « attendre sur place » (benne déjà sous le bras, bras qui monte pour elle)
function ADRootArm.clearFor(combine, vehicle)
    local st = combine ~= nil and combine.ad ~= nil and combine.ad.fpArm or nil
    if st == nil or st.phase == "restore" or st.root == nil then
        return true
    end
    if vehicle ~= nil and rootOf(vehicle) ~= st.root then
        return true
    end
    if st.clear == false then
        return false, st.why, false, st.holdHere == true
    end
    return true, nil, st.stripOnly == true, st.holdHere == true
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement : toutes les arracheuses du chantier, à chaque image
-- ------------------------------------------------------------------------------------------------------------
local function updateList(manager, list, dt)
    for _, harvester in pairs(list) do
        local ad = harvester ~= nil and harvester.ad or nil
        if ad ~= nil and not ad.fpArmOff and (ad.fpArm ~= nil or ADRootHarvester.isRoot(harvester)) then
            local ok = FarmPilotCall(ADRootArm.update, harvester, manager:getAssignedUnloader(harvester), dt)
            if not ok then
                -- une panne ici ne doit jamais retenir la benne : le bras n'est plus commandé pour cette partie
                ad.fpArm = nil
                ad.fpArmOff = true
                log("%s : le bras n'est plus commandé jusqu'à la fin de la partie", vehicleName(harvester))
            end
        end
    end
end

function ADRootArm.updateAll(manager, dt)
    if manager.harvesters ~= nil then
        updateList(manager, manager.harvesters, dt)
    end
    if manager.idleHarvesters ~= nil then
        updateList(manager, manager.idleHarvesters, dt)
    end
end

local baseHarvestManagerUpdate = ADHarvestManager.update
function ADHarvestManager:update(dt)
    baseHarvestManagerUpdate(self, dt)
    FarmPilotCall(ADRootArm.updateAll, self, dt)
end
