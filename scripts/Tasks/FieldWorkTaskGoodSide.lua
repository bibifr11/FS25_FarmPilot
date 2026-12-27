-- ============================================================================================================
-- FarmPilot : FieldWorkTaskGoodSide.lua
-- Arracheuse : vidage dans le bon sens, goulotte au-dessus du récolté. Table globale FieldWorkTaskGoodSide.
-- Aller-retour, une benne en route (attribuée à la machine) :
-- 1. rang dans le mauvais sens, la trémie tient jusqu'au prochain rang dans le bon sens : ni place dégagée dans la culture,
--    ni poche (holds, lu par FieldWorkTaskPocket.lua) ; bout de ce rang : pas d'arrêt, elle vide au suivant ;
-- 2. bout d'un rang dans le bon sens, le suivant dans le mauvais : la machine attend la benne là, avant son demi-tour,
--    jusqu'à la fin du vidage. Benne partie ou qui ne bouge plus : elle continue (la suite tient dans la trémie) ;
-- Pas de benne en route, ou tours de fourrière goulotte côté culture : la place se dégage, comme avant.
-- 3. la machine annonce où elle vide (ad.fpUnloadPlan), et connaît le nom et la distance de sa benne : textes dans
--    Utils/HarvestMeetTexts.lua, attente dans Tasks/CatchCombinePipeTaskApproachStand.lua.
-- Vu le 27/12 (1.8.5.1) : 16:01:59 départ à 64 % du bout du bon rang, benne à 25 m ; 16:03:07 (69 %) et 16:20:09 (79 %)
-- place dégagée dans la culture alors que la trémie tenait jusqu'au rang suivant.
-- Arracheuses seulement, hors vigne, épinards et passes d'entrée. Lignes [FP-Plan].
-- ============================================================================================================

FieldWorkTaskGoodSide = {}
local G = FieldWorkTaskGoodSide

G.ROWS = 4            -- rangs regardés devant, au plus
G.STEP = 5            -- m entre deux points lus le long d'un rang
G.GOOD = 0.2          -- part de culture sous la goulotte au plus : bon sens
G.BAD = 0.5           -- part au moins : mauvais sens
G.CUT = 0.3           -- m en plus de la demi-largeur : culture coupée d'ici là
G.MARGIN = 1.1        -- marge sur le remplissage prévu
G.RESERVE = 0.04      -- part de trémie gardée libre
G.RESERVE_KEEP = 0.02 -- la même, déjà décidé
G.CHECK = 500         -- ms entre deux calculs
G.KEEP = 15000        -- ms : côté d'un rang gardé
G.LEAST = 0.15        -- part de trémie au moins pour attendre
G.GONE = 20000        -- ms sans benne attribuée : elle ne vient plus
G.STILL = 90000       -- ms sans bouger : elle ne vient plus
G.STILL_STEP = 3      -- m de plus ou de moins : elle roule
G.WAIT_MAX = 600000   -- ms d'attente au plus sans vidage

local sqrt, floor, ceil, max, min = math.sqrt, math.floor, math.ceil, math.max, math.min

local function FH()
    return FieldWorkTaskHarvest
end

local function PS()
    return FieldWorkTaskPocketSense
end

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function pct(v)
    return floor((v or 0) * 100 + 0.5)
end

local function applies(task, h)
    return h ~= nil and h.fill ~= nil and task.wps ~= nil and task.an ~= nil and task.an.nextLower ~= nil and FH().isRootTask(task)
        and not FH().stopUnloadOnly(task) and not (task.opts ~= nil and task.opts.vineRows ~= nil) and not FH().entryPending(task)
end

-- part de trémie par m : mesure longue (CombineUnloaderModeFpPlan.lua), sinon la courte ; nil : pas encore mesurée
local function rate(h)
    local r = h.fpRowRate or max(h.fhRate or 0, h.rate or 0)
    return r > 1e-6 and r or nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Rangs à venir
-- ------------------------------------------------------------------------------------------------------------
local function pointToSegment(x, z, a, b)
    local dx, dz = b.x - a.x, b.z - a.z
    local l2 = dx * dx + dz * dz
    local t = l2 > 1e-6 and max(0, min(1, ((x - a.x) * dx + (z - a.z) * dz) / l2)) or 0
    return sqrt((x - a.x - t * dx) ^ 2 + (z - a.z - t * dz) ^ 2)
end

-- rang qui commence au point L : longueur, dernier point
local function rowFrom(task, L)
    local wps, len, k = task.wps, 0, L
    while k < #wps and task.an.down[k] do
        len = len + sqrt((wps[k + 1].x - wps[k].x) ^ 2 + (wps[k + 1].z - wps[k].z) ^ 2)
        k = k + 1
    end
    return len, k
end

-- culture sous la goulotte le long de ce rang, quand la machine y sera : à une largeur de travail, comme
-- FieldWorkTaskPocketSense.sides ; ce que le plan coupe avant ce rang compte comme récolté
local function readSide(task, L, e)
    local wps = task.wps
    local ring = wps[min(L + 1, e)]
    if ring ~= nil and ring.kind == "headland" and ring.ring == 1 then
        return "mauvais" -- 1er tour : jamais de benne à côté (FieldWorkTaskPocket.zone)
    end
    local width = task.geo ~= nil and task.geo.width or 6
    local side, reach = PS().pipe(task).side, width / 2 + G.CUT
    local all, crop = 0, 0
    local rest = G.STEP / 2
    for k = L, e - 1 do
        local a, b = wps[k], wps[k + 1]
        local len = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        while len > 1e-3 and rest <= len do
            local dx, dz = (b.x - a.x) / len, (b.z - a.z) / len
            local x, z = a.x + dx * rest + dz * side * width, a.z + dz * rest - dx * side * width
            local full = PS().ground(task, x, z) ~= "champ"
            if not full then
                full = PS().crop(task, x, z)
                if full == nil then
                    return nil
                end
                if full then
                    for i = max(1, task.idx - 1), L - 1 do
                        if task.an.down[i] and pointToSegment(x, z, wps[i], wps[i + 1]) <= reach then
                            full = false
                            break
                        end
                    end
                end
            end
            all, crop = all + 1, crop + (full and 1 or 0)
            rest = rest + G.STEP
        end
        rest = rest - len
    end
    if all == 0 then
        return nil
    end
    local share = crop / all
    return share <= G.GOOD and "bon" or share >= G.BAD and "mauvais" or "mixte", share
end

-- sens du rang qui commence au point L : "bon" (goulotte au-dessus du récolté), "mauvais", "mixte", nil (illisible) ;
-- puis sa longueur et son dernier point
function G.rowSide(task, L)
    local h, now = task.harvest, task.io:now()
    local c = h.goodSides
    if c == nil then
        c = {}
        h.goodSides = c
    end
    local s = c[L]
    if s == nil or now - s.at > G.KEEP then
        local len, e = rowFrom(task, L)
        s = { at = now, len = len, e = e, side = readSide(task, L, e) }
        c[L] = s
    end
    return s.side, s.len, s.e
end

-- sens du rang en cours, décidé une fois pour tout le rang (la lecture à l'instant, h.zone, change quand il reste de la
-- culture par places dans la bande voisine) et gardé pendant la manœuvre qui suit ; tours de fourrière : h.zone
function G.isGood(task, h)
    local w = task.wps[min(task.idx, #task.wps)]
    local i = min(task.idx, #task.wps) - 1
    local s = h.goodSense
    if i >= 1 and task.an.down[i] and w ~= nil and w.kind ~= "headland" then
        local _, e = rowFrom(task, i)
        if s == nil or s.e ~= e then
            local first = i
            while first > 1 and task.an.down[first - 1] do
                first = first - 1
            end
            local _, share = readSide(task, first, e)
            local good = h.zone == nil or h.zone == "roule"
            if share ~= nil then
                good = share < G.BAD
            end
            s = { e = e, good = good }
            h.goodSense = s
            log("%s : rang jusqu'au point %d : goulotte côté %s (%s), décidé pour tout le rang", task:name(), e, good and "récolté" or "culture",
                share ~= nil and string.format("%d %% de culture dessous", pct(share)) or "culture pas lue")
        end
    elseif i >= 1 and task.an.down[i] then
        s = nil
        h.goodSense = nil
    end
    if s ~= nil then
        return s.good
    end
    return h.zone == nil or h.zone == "roule"
end

-- m de rang en cours encore à récolter, son dernier point
local function rowLeft(task)
    local wps = task.wps
    local i = max(2, min(task.idx, #wps))
    if not task.an.down[i - 1] then
        return 0, i - 1
    end
    local x, z = task.io:toolPose()
    local len, e = rowFrom(task, i)
    return len + min(sqrt((wps[i].x - x) ^ 2 + (wps[i].z - z) ^ 2), sqrt((wps[i].x - wps[i - 1].x) ^ 2 + (wps[i].z - wps[i - 1].z) ^ 2)), e
end

-- prochain rang dans le bon sens : m de rang à récolter d'ici là, son premier point, son rang (1 = le suivant) ; nil
function G.nextGood(task)
    local len, e = rowLeft(task)
    for n = 1, G.ROWS do
        local L = task.an.nextLower[e]
        if L == nil then
            return nil
        end
        local side, rowLen, last = G.rowSide(task, L)
        if side == "bon" then
            return len, L, n
        end
        len, e = len + rowLen, last
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Benne
-- ------------------------------------------------------------------------------------------------------------
-- benne attribuée à cette machine : nom, distance ; nil sans benne
function G.unloader(task)
    local io = task.io
    local d = io.unloaderDistance ~= nil and io:unloaderDistance() or nil
    if d == nil then
        return nil
    end
    local c = io.harvester ~= nil and io:harvester() or nil
    local u = c ~= nil and ADHarvestManager ~= nil and ADHarvestManager.getAssignedUnloader ~= nil and ADHarvestManager:getAssignedUnloader(c) or nil
    return u ~= nil and u.getName ~= nil and tostring(u:getName()) or "benne", d
end

-- la trémie est à vider : ça coule déjà, vidage Manuel, ou seuil d'appel atteint
local function wanted(task, h)
    if h.fill < G.LEAST then
        return false
    end
    local c = task.io.harvester ~= nil and task.io:harvester() or nil
    if task.io:isDischarging() or c == nil or ADUnloadCall == nil or ADUnloadCall.isManual(c) then
        return true
    end
    local _, level = ADUnloadCall.fillAndLevel(c)
    return h.fill >= (level or 1) - 0.02
end

-- ------------------------------------------------------------------------------------------------------------
-- 1. Mauvais sens : la trémie tient jusqu'au prochain rang dans le bon sens
-- ------------------------------------------------------------------------------------------------------------
function G.holds(task, h)
    local w = task.wps ~= nil and task.wps[min(task.idx, #task.wps)] or nil
    if not applies(task, h) or w == nil or w.kind == "headland" then
        return false -- tours de fourrière, goulotte côté culture : la place se dégage, comme avant
    end
    local good = G.isGood(task, h)
    if good and (h.zone == nil or h.zone == "roule") then
        return false -- bon sens : rien à retenir
    end
    local now = task.io:now()
    if h.goodAt ~= nil and now - h.goodAt < G.CHECK then
        return h.goodHolds == true
    end
    h.goodAt = now
    local r = rate(h)
    local len, L, n = nil, nil, nil
    local name, d = G.unloader(task)
    if d == nil and h.goodHolds then
        log("%s : trémie %d %%, plus de benne en route : place dégagée ici si besoin", task:name(), pct(h.fill))
    end
    if r ~= nil and d ~= nil then
        if good then
            len = rowLeft(task) -- un peu de culture par places à côté : le rang reste dans le bon sens
        else
            len, L, n = G.nextGood(task)
        end
    end
    local add = len ~= nil and r * len * G.MARGIN or nil
    local fits = add ~= nil and h.fill + add + (h.goodHolds and G.RESERVE_KEEP or G.RESERVE) <= FH().FULL
    if h.fill >= FieldWorkTaskPipeClear.MIN_FILL and (h.goodTold ~= L or h.goodHolds ~= fits) and L ~= nil then
        h.goodTold = L
        log("%s : trémie %d %%, goulotte côté culture, %s en route (%.0f m) ; prochain rang dans le bon sens au point %d (%s), %.0f m à récolter d'ici là (≈ %d %%) : %s", task:name(),
            pct(h.fill), name, d, L, n == 1 and "le suivant" or n .. "e", len, pct(add), fits and "ça tient, elle vide là-bas, pas de place à dégager ici" or
            "ça ne tient pas, place dégagée ici")
    end
    h.goodHolds = fits
    return fits
end

-- ------------------------------------------------------------------------------------------------------------
-- 2. Bout du rang
-- ------------------------------------------------------------------------------------------------------------
-- la machine attendra sa benne au bout du rang en cours (bon sens, le suivant dans le mauvais)
function G.waitsAtEnd(task, h)
    if not applies(task, h) or not wanted(task, h) or not G.isGood(task, h) then
        return false
    end
    local _, d = G.unloader(task)
    if d == nil then
        return false
    end
    local _, e = rowLeft(task)
    local L = task.an.nextLower[e]
    return L ~= nil and G.rowSide(task, L) == "mauvais"
end

-- premier point de la manœuvre, bout du bon rang : la benne est attendue ici
local function stopForUnloader(task, h)
    if not G.waitsAtEnd(task, h) then
        return false
    end
    local name, d = G.unloader(task)
    local now = task.io:now()
    h.need = 1 - h.fill -- compte comme « ne tient pas » : elle reste jusqu'au vidage (watchWait sinon)
    h.rootStopHere = true
    h.forBenne = { name = name, start = now, seen = now, best = d, bestAt = now }
    log("%s : bout de ligne dans le bon sens, trémie %d %%, le rang suivant est dans le mauvais sens et %s est en route (%.0f m) : elle l'attend ici, demi-tour après le vidage",
        task:name(), pct(h.fill), name, d)
    return true
end

local baseRowCheck = FieldWorkTaskHarvest.rootRowCheck
function FieldWorkTaskHarvest.rootRowCheck(task, h)
    local L = applies(task, h) and task.an.nextLower[max(1, task.idx - 1)] or nil
    if L == nil then
        return baseRowCheck(task, h)
    end
    if task.an.down[max(1, task.idx - 1)] then
        -- fin de la manœuvre, le rang suivant est déjà visé : ce n'est plus un bout de rang ; benne en route et rang dans le bon
        -- sens, ou qui tient dans la trémie : pas d'arrêt, la décision revient au bout de celui-ci
        if G.unloader(task) ~= nil and (G.isGood(task, h) or h.fill + (rate(h) or 0) * rowLeft(task) * G.MARGIN <= FH().FULL) then
            return false
        end
        return baseRowCheck(task, h) -- mauvais rang qui ne tient pas : arrêt avant d'y entrer
    end
    local first = h.goodRow ~= L -- une décision par bout de rang, au premier point de la manœuvre
    h.goodRow = L
    if not G.isGood(task, h) then
        if G.rowSide(task, L) ~= "bon" or G.unloader(task) == nil then
            return baseRowCheck(task, h)
        end
        if first then
            log("%s : bout de ligne goulotte sur la culture, trémie %d %% : le rang suivant est dans le bon sens et la benne est en route, elle y va et vide là-bas", task:name(), pct(h.fill))
        end
        return false
    end
    local stop = baseRowCheck(task, h)
    if stop or not first then
        return stop
    end
    return stopForUnloader(task, h) or stop
end

-- remplissage au mètre pas encore mesuré (travail repris tout près du bout du rang) : rootRowCheck n'est pas appelé
local baseTooLong = FieldWorkTaskHarvest.rowTooLong
function FieldWorkTaskHarvest.rowTooLong(task, h)
    local stop = baseTooLong(task, h)
    if stop or (h.fhRate or 0) > 0 or not applies(task, h) or not task:inManeuver() or task.an.down[max(1, task.idx - 1)] then
        return stop
    end
    local L = task.an.nextLower[max(1, task.idx - 1)]
    if L == nil or h.goodRow == L then
        return stop
    end
    h.goodRow = L
    return stopForUnloader(task, h) or stop
end

-- attente au bout du rang : la benne ne vient plus
local function watchWait(task, h)
    local w = h.forBenne
    if not h.waiting then
        h.forBenne = nil
        return
    end
    local now = task.io:now()
    local state = FH().rootUnloader(task)
    if w.gone or h.sawDischarge or h.flowAt ~= nil or state == "vide" or task.io:isDischarging() then
        return
    end
    local name, d = G.unloader(task)
    if d ~= nil then
        w.name, w.seen = name, now
        if math.abs(d - w.best) > G.STILL_STEP then
            w.best, w.bestAt = d, now
        end
    end
    local why = nil
    if now - w.seen >= G.GONE then
        why = "elle ne vient plus"
    elseif now - w.bestAt >= G.STILL then
        why = string.format("elle ne bouge plus depuis %.0f s (%.0f m)", (now - w.bestAt) / 1000, d or 0)
    elseif now - w.start >= G.WAIT_MAX then
        why = "trop long"
    end
    if why ~= nil then
        w.gone = true
        h.need = 0 -- le rang suivant tient (contrôlé avant l'arrêt) : FieldWorkTaskHarvest la fait repartir
        log("%s : attente de %s au bout de la ligne finie après %.0f s : %s", task:name(), w.name, (now - w.start) / 1000, why)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- 3. Ce que la machine annonce
-- ------------------------------------------------------------------------------------------------------------
G.SAID = { flow = "commencé, en bout de ligne", here = "ici, en bout de ligne", rowEnd = "au bout de cette ligne", nextRow = "au prochain rang, dans le bon sens" }

local function planOf(task, h, d)
    if h.pocket ~= nil then
        return nil
    end
    if h.waiting then
        if h.noPlace or not task:inManeuver() then
            return nil
        end
        return h.flowAt ~= nil and "flow" or h.anticipated and "here" or nil
    end
    if G.waitsAtEnd(task, h) then
        return "rowEnd"
    end
    if not G.isGood(task, h) and d ~= nil and wanted(task, h) and G.holds(task, h) then
        return "nextRow"
    end
    return nil
end

function G.announce(task, h)
    local now = task.io:now()
    if h.planAt ~= nil and now - h.planAt < G.CHECK then
        return
    end
    h.planAt = now
    local c = task.io.harvester ~= nil and task.io:harvester() or nil
    if c == nil or c.ad == nil then
        return
    end
    local name, d = nil, nil
    if applies(task, h) then
        name, d = G.unloader(task)
    end
    local what = applies(task, h) and planOf(task, h, d) or nil
    local old = c.ad.fpUnloadPlan
    c.ad.fpUnloadPlan = { what = what, name = name, dist = d, at = now }
    if what ~= nil and (old == nil or old.what ~= what or old.name ~= name) then
        log("%s : annonce : vidage %s, trémie %d %%, %s", task:name(), G.SAID[what], pct(h.fill),
            d ~= nil and string.format("%s est à %.0f m", name, d) or "pas de benne en route")
    end
end

-- annonce de cette machine, tant qu'elle est à jour
function G.planFor(combine)
    local p = combine ~= nil and combine.ad ~= nil and combine.ad.fpUnloadPlan or nil
    if p == nil or math.abs((g_time or 0) - p.at) > 3 * G.CHECK then
        return nil
    end
    return p
end

local baseUpdate = FieldWorkTaskHarvest.update
function FieldWorkTaskHarvest.update(task, h, dt)
    if h.forBenne ~= nil then
        watchWait(task, h)
    end
    local taken = baseUpdate(task, h, dt)
    G.announce(task, h)
    return taken
end

return G
