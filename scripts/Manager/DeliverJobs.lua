-- ============================================================================================================
-- FarmPilot : DeliverJobs.lua
-- Mode « Charger et livrer » autonome : tâches, choix de la tâche selon les niveaux, attente.
--
-- Roue dentée de la ligne « Remorque » (mode Chargement et livraison) -> fenêtre Gui/DeliverJobsGUI.lua.
-- Réglages du tracteur (enregistrés dans son état, StateModuleTrailer.lua : fpDeliverJobs, texte codé) :
-- - Autonome Oui / Non. Non = le mode marche comme avant (allers-retours entre les deux marqueurs du HUD).
-- - Attente : marqueur où il attend quand il n'y a rien à faire ("" = la destination de garage du HUD).
-- - Tâches : produit ; Charger à (marqueur, "" = Auto : point avec du stock le plus proche) ; Livrer à
--   (marqueur, "" = Auto) ; seuil « < x % » = livrer quand la destination est sous x %, « > x % » = vider la
--   source quand elle dépasse x % ; priorité 1 (haute) à 3 (basse).
--   Livrer à Auto : « < » = le point suivi le plus bas sous le seuil ; « > » = la vente qui paie le plus.
--
-- Tourne (serveur) : PickupAndDeliverMode demande la tâche suivante à ADDeliverJobs.nextTask :
-- 1. remorque chargée : livre ce qu'elle porte (tâche de ce produit) ;
-- 2. sinon la tâche la plus urgente que la remorque attelée prend : charge, puis livre ;
-- 3. rien à faire : pose la remorque vide sur une place libre (Places des remorques = dossier de l'échange de
--    bennes, TrailerSwap.lua), va au marqueur d'attente, attend (DeliverWaitTask : nouvelle lecture toutes les 30 s).
-- Remorque attelée qui ne prend pas le produit d'une tâche (ou pas de remorque) : sur les places, il pose la sienne
-- et attelle une remorque vide qui le prend (machinerie de l'échange de bennes et de TrailerHitch.lua).
-- Partie rechargée : la phase sauvée (SavegameResume.lua) est reprise : chargement commencé = même produit.
-- Un besoin (un point et un produit) est réservé par un tracteur : deux tracteurs n'y vont pas ensemble.
-- Chaque décision : une ligne [FarmPilot Livraison] dans le log.
--
-- Branché par une ligne chacune : PickupAndDeliverMode.lua (getNextTask, stop), HudButton.lua (roue dentée de la
-- ligne Remorque), StateModuleTrailer.lua (état), Specialization.lua (sauvegarde). Chargé par register.lua.
-- ============================================================================================================

ADDeliverJobs = {}

ADDeliverJobs.NEAR = 80          -- m : un point suivi appartient à un marqueur s'il est à moins de NEAR m
ADDeliverJobs.LIST_NEAR = 20     -- m : fenêtre d'une tâche, listes départ / arrivée : marqueurs à moins de LIST_NEAR m d'un point
ADDeliverJobs.AT_WAIT = 30       -- m : déjà au marqueur d'attente
ADDeliverJobs.WAIT_MS = 30000    -- attente entre deux lectures
ADDeliverJobs.LOADED_SHARE = 0.02 -- remorque « chargée » au-dessus de 2 %
ADDeliverJobs.DEFAULT_PCT = 30

ADDeliverJobs.claims = {}        -- [tracteur] = clé du besoin réservé
ADDeliverJobs.HANDLED = {}       -- nextTask : la suite est déjà lancée (attelage, échange), pas de tâche à ajouter

local function safe(f, ...)
    if f == nil then
        return nil
    end
    local ok, a, b, c, d = pcall(f, ...)
    if ok then
        return a, b, c, d
    end
    return nil
end

function ADDeliverJobs.log(fmt, ...)
    local ok, txt = pcall(string.format, fmt, ...)
    print("[FarmPilot Livraison] " .. (ok and txt or tostring(fmt)))
end

-- même ligne pas répétée à chaque lecture (attente) : écrite seulement si elle change
ADDeliverJobs.seen = {}
function ADDeliverJobs.logOnce(vehicle, key, fmt, ...)
    local ok, txt = pcall(string.format, fmt, ...)
    txt = ok and txt or tostring(fmt)
    local seen = ADDeliverJobs.seen[vehicle] or {}
    ADDeliverJobs.seen[vehicle] = seen
    if seen[key] ~= txt then
        seen[key] = txt
        ADDeliverJobs.log("%s", txt)
    end
end

local function nameOf(vehicle)
    local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    return tostring(sm ~= nil and sm:getName() or "?")
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages : codage en texte (état du véhicule, sauvegarde, réseau)
-- ------------------------------------------------------------------------------------------------------------
local function esc(s)
    return (tostring(s or ""):gsub("[%%|;=]", function(c) return string.format("%%%02X", string.byte(c)) end))
end

local function unesc(s)
    return (tostring(s or ""):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

function ADDeliverJobs.newConfig()
    return { on = false, wait = "", tasks = {} }
end

function ADDeliverJobs.newTask()
    return { ft = "", load = "", deliver = "", cmp = "<", pct = ADDeliverJobs.DEFAULT_PCT, prio = 2, silo = "", point = "", queue = "" } -- (30/11) silo/point : vider un silo couloir (DeliverSilo.lua) ; (02/12) queue : marqueur d'attente si le point est occupé ("" = 30 m avant)
end

function ADDeliverJobs.encode(cfg)
    if cfg == nil then
        return ""
    end
    local parts = { "A=" .. (cfg.on and "1" or "0"), "W=" .. esc(cfg.wait) }
    for _, t in ipairs(cfg.tasks or {}) do
        parts[#parts + 1] = "T=" .. table.concat({ esc(t.ft), esc(t.load), esc(t.deliver), (t.cmp == ">" or t.cmp == "=") and t.cmp or "<", tostring(math.floor(t.pct or 0)), tostring(t.prio or 2), esc(t.silo or ""), esc(t.point or ""), esc(t.queue or "") }, "|")
    end
    return table.concat(parts, ";")
end

function ADDeliverJobs.decode(s)
    local cfg = ADDeliverJobs.newConfig()
    if s == nil or s == "" then
        return cfg
    end
    for part in string.gmatch(s, "[^;]+") do
        local k, v = string.match(part, "^(%a)=(.*)$")
        if k == "A" then
            cfg.on = v == "1"
        elseif k == "W" then
            cfg.wait = unesc(v)
        elseif k == "T" then
            local f = {}
            for x in string.gmatch(v .. "|", "([^|]*)|") do
                f[#f + 1] = x
            end
            local t = ADDeliverJobs.newTask()
            t.ft, t.load, t.deliver = unesc(f[1]), unesc(f[2]), unesc(f[3])
            t.cmp = (f[4] == ">" or f[4] == "=") and f[4] or "<" -- (30/11) « = » : attendre d'être à x % au point de chargement
            t.pct = math.max(0, math.min(100, tonumber(f[5] or "") or ADDeliverJobs.DEFAULT_PCT))
            t.prio = math.max(1, math.min(3, tonumber(f[6] or "") or 2))
            t.silo, t.point = unesc(f[7] or ""), unesc(f[8] or "")
            t.queue = unesc(f[9] or "") -- (02/12) attente si occupé
            cfg.tasks[#cfg.tasks + 1] = t
        end
    end
    cfg.on = #cfg.tasks > 0 -- plus de ligne Autonome : autonome dès qu'il y a une tâche (le HUD du mode est celui des tâches)
    return cfg
end

function ADDeliverJobs.config(vehicle)
    local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    return ADDeliverJobs.decode(sm ~= nil and sm.fpDeliverJobs or "")
end

function ADDeliverJobs.isOn(vehicle)
    return ADDeliverJobs.config(vehicle).on == true
end

-- tâche complète (produit connu) ; texte de ce qui manque sinon
function ADDeliverJobs.taskMissing(t)
    if ADDeliverSilo ~= nil and ADDeliverSilo.isSiloTask(t) then
        return nil -- (30/11) produit du silo lu au départ
    end
    if t.cmp == "=" and (t.load == nil or t.load == "") then
        return "load" -- (30/11) « Attendre d'être à x % » : il faut un point de chargement choisi
    end
    if t.ft == nil or t.ft == "" or g_fillTypeManager == nil or g_fillTypeManager:getFillTypeIndexByName(t.ft) == nil then
        return "product"
    end
    return nil
end

-- "ok" (Autonome Oui et au moins une tâche complète), "off" (Autonome Non), "todo" (Oui mais rien de complet)
function ADDeliverJobs.status(cfg)
    if not cfg.on then
        return "off"
    end
    for _, t in ipairs(cfg.tasks) do
        if ADDeliverJobs.taskMissing(t) == nil then
            return "ok"
        end
    end
    return "todo"
end

-- ------------------------------------------------------------------------------------------------------------
-- Carte : marqueurs et points suivis
-- ------------------------------------------------------------------------------------------------------------
local function markerWp(name)
    if name == nil or name == "" then
        return nil
    end
    local m = ADGraphManager:getMapMarkerByName(name)
    if m == nil then
        return nil
    end
    return ADGraphManager:getWayPointById(m.id)
end

function ADDeliverJobs.stationPos(station)
    if station == nil then
        return nil
    end
    if station.fpPos ~= nil then
        return station.fpPos[1], station.fpPos[2]
    end
    local x, z
    if station.getAITargetPositionAndDirection ~= nil then
        x, z = safe(station.getAITargetPositionAndDirection, station, FillType ~= nil and FillType.UNKNOWN or 0)
    end
    if x == nil and station.unloadTriggers ~= nil and station.unloadTriggers[1] ~= nil then
        local tr = station.unloadTriggers[1]
        local node = tr.exactFillRootNode or (tr.baleTrigger ~= nil and tr.baleTrigger.triggerNode) or tr.triggerNode
        if node ~= nil then
            local y
            x, y, z = safe(getWorldTranslation, node)
        end
    end
    if x == nil and station.loadTriggers ~= nil and station.loadTriggers[1] ~= nil and station.loadTriggers[1].triggerNode ~= nil then
        local y
        x, y, z = safe(getWorldTranslation, station.loadTriggers[1].triggerNode)
    end
    local p = station.owningPlaceable
    if x == nil and p ~= nil and p.rootNode ~= nil then
        local y
        x, y, z = safe(getWorldTranslation, p.rootNode)
    end
    if x == nil then
        return nil
    end
    station.fpPos = { x, z }
    return x, z
end

local function dist(x1, z1, x2, z2)
    return math.sqrt((x1 - x2) ^ 2 + (z1 - z2) ^ 2)
end

-- le point suivi est près du marqueur (nom) ?
local function nearMarker(entry, name)
    local wp = markerWp(name)
    local x, z = ADDeliverJobs.stationPos(entry.station)
    return wp ~= nil and x ~= nil and dist(wp.x, wp.z, x, z) <= ADDeliverJobs.NEAR
end

-- marqueur du réseau le plus près d'une station (nil si aucun à NEAR m) : id du point de route
function ADDeliverJobs.markerFor(station)
    local x, z = ADDeliverJobs.stationPos(station)
    if x == nil then
        return nil
    end
    local best, bestD = nil, ADDeliverJobs.NEAR
    for _, m in pairs(ADGraphManager:getMapMarkers() or {}) do
        local wp = m ~= nil and ADGraphManager:getWayPointById(m.id) or nil
        if wp ~= nil then
            local d = dist(wp.x, wp.z, x, z)
            if d < bestD then
                best, bestD = m, d
            end
        end
    end
    return best ~= nil and best.id or nil, best ~= nil and best.name or nil
end

-- l'entrée suivie correspond au produit (nourriture des étables : un aliment de cette étable)
local function entryMatches(e, ft)
    if e.ft == ft then
        return true
    end
    if e.ft == ADLevelWatch.FOOD then
        local food = e.placeable ~= nil and e.placeable.spec_husbandryFood or nil
        return food ~= nil and food.supportedFillTypes ~= nil and food.supportedFillTypes[ft] ~= nil
    end
    return false
end

-- points de vente de la carte (pas lus par LevelWatch : pas de niveau) : { station, name, fts = { [ft] = true } }
function ADDeliverJobs.sellPoints()
    local out = {}
    local m = g_currentMission
    local ss = m ~= nil and m.storageSystem or nil
    local list = ss ~= nil and ss.getUnloadingStations ~= nil and safe(ss.getUnloadingStations, ss) or {}
    for _, st in pairs(list or {}) do
        local selling = type(st) == "table" and (st.isSellingPoint == true or (SellingStation ~= nil and st.isa ~= nil and safe(st.isa, st, SellingStation) == true and st.targetStorages == nil))
        if selling then
            local p = st.owningPlaceable
            local name = p ~= nil and p.getName ~= nil and safe(p.getName, p) or (st.getName ~= nil and safe(st.getName, st)) or "?"
            out[#out + 1] = { station = st, name = name, fts = st.supportedFillTypes or {} }
        end
    end
    return out
end

-- [FP-DEBUT livrer-silo-ferme]
-- Fosses de la ferme (silos, stockages, entrées) qui prennent le produit : lues directement dans storageSystem,
-- sans passer par les niveaux. Un silo dont la capacité n'est pas lisible ou très grande (999 999 999 L) n'a pas
-- d'entrée de niveau : il manquait dans la liste « Livrer à ». ft = nil : toutes les fosses.
function ADDeliverJobs.farmUnloadPoints(ft)
    local out = {}
    local m = g_currentMission
    local ss = m ~= nil and m.storageSystem or nil
    local list = ss ~= nil and ss.getUnloadingStations ~= nil and safe(ss.getUnloadingStations, ss) or {}
    local farm = m ~= nil and m.getFarmId ~= nil and safe(m.getFarmId, m) or nil
    if farm == nil or farm == 0 then
        farm = 1
    end
    for _, st in pairs(list or {}) do
        local selling = type(st) == "table" and (st.isSellingPoint == true or (SellingStation ~= nil and st.isa ~= nil and safe(st.isa, st, SellingStation) == true and st.targetStorages == nil))
        if type(st) == "table" and not selling then
            local access = m == nil or m.accessHandler == nil or safe(m.accessHandler.canFarmAccess, m.accessHandler, farm, st) ~= false
            local fts = st.supportedFillTypes or {}
            if access and (ft == nil or fts[ft]) then
                local p = st.owningPlaceable
                local name = p ~= nil and p.getName ~= nil and safe(p.getName, p) or (st.getName ~= nil and safe(st.getName, st)) or "?"
                out[#out + 1] = { station = st, name = name }
                if ADTraces ~= nil and ADTraces.log ~= nil then
                    local x, z = ADDeliverJobs.stationPos(st)
                    ADTraces.log("[FarmPilot Livraison] fosse ferme pour la liste : %s, produit %s, position %s", tostring(name), tostring(ft), x ~= nil and string.format("%.1f %.1f", x, z) or "inconnue")
                end
            end
        end
    end
    return out
end
-- [FP-FIN livrer-silo-ferme]

-- Fenêtre d'une tâche, liste des points d'arrivée : meilleur prix à la tonne du produit dans les points de vente
-- desservis par chaque marqueur (à moins de LIST_NEAR m). Renvoie { [nom du marqueur] = prix €/t }.
function ADDeliverJobs.sellPricesPerTon(ftName)
    local out = {}
    local ft = (ftName ~= nil and ftName ~= "" and g_fillTypeManager ~= nil) and g_fillTypeManager:getFillTypeIndexByName(ftName) or nil
    local d = ft ~= nil and g_fillTypeManager:getFillTypeByIndex(ft) or nil
    if d == nil then
        return out
    end
    local mass = (d.massPerLiter ~= nil and d.massPerLiter > 0) and d.massPerLiter or 0.001 -- t/L
    local markers = ADGraphManager:getMapMarkers() or {}
    for _, sp in ipairs(ADDeliverJobs.sellPoints()) do
        local price = sp.fts[ft] and sp.station.getEffectiveFillTypePrice ~= nil and safe(sp.station.getEffectiveFillTypePrice, sp.station, ft) or nil
        local x, z = ADDeliverJobs.stationPos(sp.station)
        if price ~= nil and price > 0 and x ~= nil then
            local perTon = price / mass
            for _, m in pairs(markers) do
                local wp = m ~= nil and m.name ~= nil and ADGraphManager:getWayPointById(m.id) or nil
                if wp ~= nil and dist(wp.x, wp.z, x, z) <= ADDeliverJobs.LIST_NEAR and (out[m.name] == nil or perTon > out[m.name]) then
                    out[m.name] = perTon
                end
            end
        end
    end
    return out
end

-- 245 €/t (monnaie du jeu)
function ADDeliverJobs.perTonText(v)
    local money = g_i18n ~= nil and g_i18n.formatMoney ~= nil and safe(g_i18n.formatMoney, g_i18n, v, 0, true, true) or nil
    return (money or tostring(math.floor(v + 0.5))) .. "/t"
end

-- Fenêtre d'une tâche, liste des produits : stock d'un produit (L) dans les points où l'on charge ;
-- loadName = point de départ choisi ("" = toute la ferme)
function ADDeliverJobs.stockOf(ftName, loadName, entries)
    local ft = (ftName ~= nil and ftName ~= "" and g_fillTypeManager ~= nil) and g_fillTypeManager:getFillTypeIndexByName(ftName) or nil
    local total = 0
    if ft == nil then
        return total
    end
    for _, e in ipairs(entries or {}) do
        if e.kind == "stock" and e.ft == ft and (loadName == nil or loadName == "" or nearMarker(e, loadName)) then
            total = total + (e.level or 0)
        end
    end
    return total
end

-- 12 400 L
function ADDeliverJobs.litres(n)
    local s = tostring(math.floor((n or 0) + 0.5))
    local out = s:reverse():gsub("(%d%d%d)", "%1 "):reverse()
    return (out:gsub("^ ", "")) .. " L"
end

-- point de départ : seulement les points de chargement que le joueur possède (pas ceux de la carte ou d'une autre ferme)
function ADDeliverJobs.ownedByPlayer(e)
    local p = e.placeable or (e.station ~= nil and e.station.owningPlaceable) or nil
    local owner = p ~= nil and p.getOwnerFarmId ~= nil and safe(p.getOwnerFarmId, p) or nil
    if owner == nil then
        return false
    end
    local m = g_currentMission
    local farm = m ~= nil and m.getFarmId ~= nil and safe(m.getFarmId, m) or nil
    if farm == nil or farm == 0 then
        farm = 1
    end
    return owner == farm
end

-- Fenêtre d'une tâche : marqueurs qui desservent un point (à moins de LIST_NEAR m).
-- kind = "load" (points où l'on charge : stocks) ou "deliver" (points où l'on livre : entrées + ventes) ;
-- ftName = produit de la tâche ("" = tous). Renvoie { [nom du marqueur] = "point, point" }.
function ADDeliverJobs.servedMarkers(kind, ftName, entries)
    local ft = (ftName ~= nil and ftName ~= "" and g_fillTypeManager ~= nil) and g_fillTypeManager:getFillTypeIndexByName(ftName) or nil
    local points = {}
    for _, e in ipairs(entries or {}) do
        local want = (kind == "load" and e.kind == "stock" and ADDeliverJobs.ownedByPlayer(e)) or (kind == "deliver" and e.kind == "in")
        if want and (ft == nil or entryMatches(e, ft)) then
            points[#points + 1] = { station = e.station, name = e.name }
        end
    end
    if kind == "deliver" then
        -- [FP-DEBUT livrer-silo-ferme] fosses de la ferme lues directement (sans niveau ni capacité)
        for _, fp in ipairs(ADDeliverJobs.farmUnloadPoints(ft)) do
            points[#points + 1] = fp
        end
        -- [FP-FIN livrer-silo-ferme]
        for _, sp in ipairs(ADDeliverJobs.sellPoints()) do
            if ft == nil or sp.fts[ft] then
                points[#points + 1] = sp
            end
        end
    end
    local out, seen = {}, {}
    local markers = ADGraphManager:getMapMarkers() or {}
    for _, pt in ipairs(points) do
        local x, z = ADDeliverJobs.stationPos(pt.station)
        if x ~= nil then
            for _, m in pairs(markers) do
                local wp = m ~= nil and m.name ~= nil and ADGraphManager:getWayPointById(m.id) or nil
                if wp ~= nil and dist(wp.x, wp.z, x, z) <= ADDeliverJobs.LIST_NEAR then
                    local k = m.name .. "|" .. tostring(pt.name)
                    if not seen[k] then
                        seen[k] = true
                        out[m.name] = out[m.name] ~= nil and (out[m.name] .. ", " .. tostring(pt.name)) or tostring(pt.name)
                    end
                end
            end
        end
    end
    return out
end

-- seuil atteint ? « > 0 % » = vider tout le stock : dès qu'il en reste (même moins de 1 %)
local function overThreshold(t, e)
    if t.cmp == "<" then
        return e.pct < t.pct
    end
    if (t.pct or 0) <= 0 then
        return (e.level or 0) > 0
    end
    return e.pct > t.pct
end
ADDeliverJobs.overThreshold = overThreshold

local function claimedByOther(vehicle, key)
    for v, k in pairs(ADDeliverJobs.claims) do
        local active = type(v) == "table" and v.ad ~= nil and v.ad.stateModule ~= nil and v.ad.stateModule:isActive()
        if not active then
            ADDeliverJobs.claims[v] = nil
        elseif v ~= vehicle and k == key then
            return true
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Remorques
-- ------------------------------------------------------------------------------------------------------------
-- produits pris par une remorque attelée
local function trailersAccept(trailers, ft)
    for _, tr in pairs(trailers or {}) do
        local spec = tr.spec_fillUnit
        if spec ~= nil and spec.fillUnits ~= nil and tr.getFillUnitSupportsFillType ~= nil then
            for i = 1, #spec.fillUnits do
                if safe(tr.getFillUnitSupportsFillType, tr, i, ft) == true then
                    return true
                end
            end
        end
    end
    return false
end

-- réservoirs du moteur (gazole, AdBlue, air...) : { [n° du fillUnit] = true }
local function motorUnits(tr)
    local out = {}
    local spec = tr.spec_motorized
    if spec ~= nil and spec.consumersByFillTypeName ~= nil then
        for _, c in pairs(spec.consumersByFillTypeName) do
            if c.fillUnitIndex ~= nil then
                out[c.fillUnitIndex] = true
            end
        end
    end
    return out
end

-- produit chargé (le plus présent) et part de remplissage
function ADDeliverJobs.loaded(trailers)
    local best, bestLevel, level, cap = nil, 0, 0, 0
    for _, tr in pairs(trailers or {}) do
        local spec = tr.spec_fillUnit
        local own = motorUnits(tr)
        if spec ~= nil and spec.fillUnits ~= nil then
            for iu, u in ipairs(spec.fillUnits) do
                if own[iu] then
                    u = {} -- gazole, AdBlue, air du tracteur : pas un chargement
                end
                level = level + (u.fillLevel or 0)
                cap = cap + (u.capacity or 0)
                if (u.fillLevel or 0) > bestLevel and u.fillType ~= nil then
                    best, bestLevel = u.fillType, u.fillLevel
                end
            end
        end
    end
    return best, cap > 0 and level / cap or 0
end

-- ------------------------------------------------------------------------------------------------------------
-- Choix de la tâche
-- ------------------------------------------------------------------------------------------------------------
local function ftIndexOf(t)
    return g_fillTypeManager ~= nil and t.ft ~= "" and g_fillTypeManager:getFillTypeIndexByName(t.ft) or nil
end

-- point de chargement : marqueur choisi, ou le point avec du stock le plus près du tracteur
local function sourceFor(vehicle, t, ft, entries)
    if t.load ~= "" then
        local wp = markerWp(t.load)
        if wp == nil then
            return nil, "marqueur « " .. t.load .. " » introuvable"
        end
        for _, e in ipairs(entries) do
            if e.kind == "stock" and entryMatches(e, ft) and nearMarker(e, t.load) and e.level <= 0 then
                return nil, t.load .. " vide"
            end
        end
        return wp.id, t.load
    end
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    local best, bestD, bestE = nil, math.huge, nil
    for _, e in ipairs(entries) do
        if e.kind == "stock" and entryMatches(e, ft) and e.level > 0 and ADDeliverJobs.ownedByPlayer(e) then -- (25/11) Auto : ses silos seulement
            local id = ADDeliverJobs.markerFor(e.station)
            local x, z = ADDeliverJobs.stationPos(e.station)
            if id ~= nil and x ~= nil and dist(vx, vz, x, z) < bestD then
                best, bestD, bestE = id, dist(vx, vz, x, z), e
            end
        end
    end
    if best == nil then
        return nil, "aucun stock avec un marqueur"
    end
    return best, bestE.name
end

-- point de livraison pour un produit chargé : marqueur choisi, sinon le point le plus bas, sinon le meilleur prix
local function destinationFor(vehicle, t, ft, entries, needEntry)
    if t.deliver ~= "" then
        local wp = markerWp(t.deliver)
        if wp == nil then
            return nil, "marqueur « " .. t.deliver .. " » introuvable"
        end
        return wp.id, t.deliver
    end
    if needEntry ~= nil then
        local id = ADDeliverJobs.markerFor(needEntry.station)
        if id ~= nil then
            return id, needEntry.name
        end
    end
    local station = ADTriggerManager ~= nil and safe(ADTriggerManager.getHighestPayingSellStation, ADTriggerManager, ft) or nil
    if station ~= nil then
        local id, name = ADDeliverJobs.markerFor(station)
        if id ~= nil then
            return id, name
        end
    end
    return nil, "pas de point de livraison avec un marqueur"
end

-- besoin d'une tâche : { key, entry, why } ou nil, raison
local function needOf(vehicle, t, ft, entries)
    if ADDeliverSilo ~= nil and ADDeliverSilo.isSiloTask(t) then
        return ADDeliverSilo.need(vehicle, t)
    end
    if ADDeliverSilo ~= nil and ADDeliverSilo.isFillTask(t) then
        return { key = nil, entry = nil, why = "attente au point " .. t.load } -- toujours : la benne attend d'être remplie
    end
    local best
    for _, e in ipairs(entries) do
        local want = t.cmp == "<" and e.kind == "in" or t.cmp == ">" and e.kind == "stock"
        local place = t.cmp == "<" and t.deliver or t.load
        if want and entryMatches(e, ft) and ((place == "" and ((t.cmp == ">" and ADDeliverJobs.ownedByPlayer(e)) or (t.cmp == "<" and e.consumer))) or (place ~= "" and nearMarker(e, place))) then
            local hit = overThreshold(t, e)
            if hit and not claimedByOther(vehicle, e.key) then
                if best == nil or (t.cmp == "<" and e.pct < best.pct) or (t.cmp == ">" and e.pct > best.pct) then
                    best = e
                end
            end
        end
    end
    if best == nil then
        return nil, "pas de besoin"
    end
    return { key = best.key, entry = best, why = string.format("%s %s %d %% %s %d %%", best.name, best.ftName, best.pct, t.cmp, t.pct) }
end

-- fenêtre : niveaux qui servent à une tâche : { { entry, hit } } (destination pour « < », source pour « > », et la
-- source choisie d'une tâche « < »)
function ADDeliverJobs.levelsOfTask(t, entries)
    local out = {}
    local ft = ftIndexOf(t)
    if ft == nil then
        return out
    end
    for _, e in ipairs(entries or {}) do
        if entryMatches(e, ft) then
            local want = t.cmp == "<" and e.kind == "in" or t.cmp == ">" and e.kind == "stock"
            local place = t.cmp == "<" and t.deliver or t.load
            if want and ((place == "" and ((t.cmp == ">" and ADDeliverJobs.ownedByPlayer(e)) or (t.cmp == "<" and e.consumer))) or (place ~= "" and nearMarker(e, place))) then
                out[#out + 1] = { entry = e, hit = overThreshold(t, e) }
            elseif t.cmp == "<" and t.load ~= "" and e.kind == "stock" and nearMarker(e, t.load) then
                out[#out + 1] = { entry = e, hit = false }
            end
        end
    end
    return out
end

-- job = { task, ft, loadId, loadName, deliverId, deliverName, key, why } ou nil
-- remorques sur les places : { folder, place (libre, si besoin de poser), full (attelée), empty, emptyPlace, fillTypes }
function ADDeliverJobs.swapFor(vehicle, ft, amount)
    if ADTrailerSwap == nil or ADTrailerHitch == nil then
        return nil, "pas d'échange"
    end
    local folder = ADTrailerSwap.folder(vehicle)
    local attached = ADTrailerHitch.attachedTrailers(vehicle)
    if #attached > 1 then
        return nil, "plusieurs remorques attelées"
    end
    local full = attached[1]
    if full ~= nil and not ADTrailerSwap.isEmpty(full) then
        return nil, "remorque attelée pas vide"
    end
    if folder == nil then
        return ADDeliverJobs.fetchAnywhere(vehicle, ft, full, amount)
    end
    local places = ADTrailerSwap.places(folder)
    local free
    for _, p in ipairs(places) do
        p.occupants = ADTrailerSwap.occupants(p, vehicle)
        if full ~= nil and free == nil and #p.occupants == 0 then
            free = p
        end
    end
    if full ~= nil and free == nil then
        return nil, "pas de place libre pour poser la remorque"
    end
    local types = { [ft] = true }
    local empty, emptyPlace = ADTrailerSwap.findEmpty(vehicle, places, types, free)
    if empty == nil then
        return nil, "pas de remorque vide qui prend ce produit sur les places"
    end
    return { folder = folder, place = free, full = full, empty = empty, emptyPlace = emptyPlace, fillTypes = types }
end

-- quantité à transporter pour un besoin (L) : « > » ce qui dépasse le seuil au départ, « < » ce qui manque à l'arrivée
function ADDeliverJobs.amountOf(t, e)
    if e == nil or e.level == nil then
        return nil
    end
    local cap = e.cap or 0
    if t.cmp == ">" then
        return math.max(0, e.level - cap * (t.pct or 0) / 100)
    end
    return math.max(0, cap - e.level)
end

-- remorque adaptée (sans places des remorques) : vide, prend le produit, le tracteur la tire (POWER_PER_TONNE ch par
-- tonne pleine, règle des bennes), et sa taille colle à la quantité : la plus petite qui prend tout, sinon la plus
-- grande. { trailer, capacity, needHp } triés du meilleur au moins bon
function ADDeliverJobs.adaptedTrailers(vehicle, ft, amount)
    local list = safe(ADTrailerHitch.fetchableTrailers, vehicle)
    local hp = ADUnloaderAutoPick ~= nil and safe(ADUnloaderAutoPick.tractorHp, vehicle) or nil
    local perTon = ADUnloaderAutoPick ~= nil and ADUnloaderAutoPick.POWER_PER_TONNE or 5
    local d = g_fillTypeManager ~= nil and g_fillTypeManager:getFillTypeByIndex(ft) or nil
    local mpl = (d ~= nil and d.massPerLiter ~= nil and d.massPerLiter > 0) and d.massPerLiter or 0.001
    local out = {}
    for _, e in ipairs(type(list) == "table" and list or {}) do
        local tr = e.tool
        if tr ~= nil and ADTrailerHitch.isTrailerObject(tr) and ADTrailerSwap.isEmpty(tr) and ADTrailerSwap.accepts(tr, { [ft] = true })
            and not ADTrailerSwap.claimedByOther(vehicle, nil, tr) then
            local cap = 0
            local spec = tr.spec_fillUnit
            for iu, u in ipairs(spec ~= nil and spec.fillUnits or {}) do
                if safe(tr.getFillUnitSupportsFillType, tr, iu, ft) == true then
                    cap = cap + (u.capacity or 0)
                end
            end
            local empty = tr.getDefaultMass ~= nil and safe(tr.getDefaultMass, tr) or 0
            local needHp = ((type(empty) == "number" and empty or 0) + cap * mpl) * perTon
            if cap > 0 and (hp == nil or needHp <= hp) then
                out[#out + 1] = { trailer = tr, capacity = cap, needHp = needHp, distance = e.distance or 0 }
            end
        end
    end
    local want = amount or 0
    table.sort(out, function(a, b)
        local fa, fb = a.capacity >= want, b.capacity >= want
        if fa ~= fb then
            return fa
        end
        if a.capacity ~= b.capacity then
            if fa then
                return a.capacity < b.capacity -- prend tout : la plus petite
            end
            return a.capacity > b.capacity -- aucune ne prend tout : la plus grande
        end
        return a.distance < b.distance
    end)
    return out
end

-- sans places des remorques : la remorque adaptée ; celle attelée (vide) est d'abord posée à sa place de parking
function ADDeliverJobs.fetchAnywhere(vehicle, ft, attached, amount)
    local best = ADDeliverJobs.adaptedTrailers(vehicle, ft, amount)[1]
    if best == nil then
        return nil, "pas de remorque vide adaptée (produit, puissance du tracteur)"
    end
    local drop, dropMarker
    if attached ~= nil then
        drop, dropMarker = ADTrailerHitch.toolToDropFirst(vehicle)
        if drop == nil then
            return nil, "celle attelée n'a pas de place de parking où la poser"
        end
    end
    return { full = nil, drop = drop, dropMarker = dropMarker, empty = best.trailer, fillTypes = { [ft] = true }, anywhere = true }
end

function ADDeliverJobs.pick(vehicle, trailers, cfg, entries, onlyFt)
    local order = {}
    for i, t in ipairs(cfg.tasks) do
        order[#order + 1] = { i = i, t = t }
    end
    table.sort(order, function(a, b)
        if a.t.prio ~= b.t.prio then
            return a.t.prio < b.t.prio
        end
        return a.i < b.i
    end)
    for _, o in ipairs(order) do
        local t = o.t
        local ft = ftIndexOf(t)
        if ADDeliverSilo ~= nil and ADDeliverSilo.isSiloTask(t) then
            -- (30/11) silo couloir : produit du silo, point de chargement près du silo, pas d'échange de remorque
            local need, why = ADDeliverSilo.need(vehicle, t)
            ft = need ~= nil and need.source.fillType or ft
            if need == nil then
                ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (silo) : %s", nameOf(vehicle), o.i, tostring(why))
            elseif onlyFt == nil or onlyFt == ft then
                local loadId, loadName = ADDeliverSilo.pointId(t, need.source)
                local deliverId, deliverName = destinationFor(vehicle, t, ft, entries, nil)
                if not trailersAccept(trailers, ft) then
                    ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (silo) : besoin %s mais la remorque attelée ne prend pas ce produit", nameOf(vehicle), o.i, need.why)
                elseif loadId ~= nil and deliverId ~= nil then
                    return { index = o.i, task = t, ft = ft, loadId = loadId, loadName = loadName, deliverId = deliverId, deliverName = deliverName, key = nil, why = need.why, silo = true }
                else
                    ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (silo) : besoin %s mais %s", nameOf(vehicle), o.i, need.why, tostring(loadId == nil and loadName or deliverName))
                end
            end
        elseif ft ~= nil and (onlyFt == nil or onlyFt == ft) and ADDeliverSilo ~= nil and ADDeliverSilo.isFillTask(t) then
            -- (30/11) « Attendre d'être à x % » : la benne va au marqueur et y attend d'être remplie
            local wp = markerWp(t.load)
            local deliverId, deliverName = destinationFor(vehicle, t, ft, entries, nil)
            if not trailersAccept(trailers, ft) then
                ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (%s, attente au point) : la remorque attelée ne prend pas ce produit", nameOf(vehicle), o.i, t.ft)
            elseif wp ~= nil and deliverId ~= nil then
                return { index = o.i, task = t, ft = ft, loadId = wp.id, loadName = t.load, deliverId = deliverId, deliverName = deliverName, key = nil, why = "attente au point", silo = true }
            else
                ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (%s, attente au point) : %s", nameOf(vehicle), o.i, t.ft, wp == nil and ("marqueur « " .. t.load .. " » introuvable") or tostring(deliverName))
            end
        elseif ft ~= nil and (onlyFt == nil or onlyFt == ft) then
            local accepts = trailersAccept(trailers, ft)
            local need, why = needOf(vehicle, t, ft, entries)
            local swap, swapWhy
            if need ~= nil and not accepts then
                swap, swapWhy = ADDeliverJobs.swapFor(vehicle, ft, ADDeliverJobs.amountOf(t, need.entry))
            end
            if need ~= nil and not accepts and swap == nil then
                ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (%s) : besoin %s mais la remorque attelée ne prend pas ce produit (%s)", nameOf(vehicle), o.i, t.ft, need.why, tostring(swapWhy))
            else
                if need ~= nil then
                    local loadId, loadName = sourceFor(vehicle, t, ft, entries)
                    local deliverId, deliverName = destinationFor(vehicle, t, ft, entries, t.cmp == "<" and need.entry or nil)
                    if loadId ~= nil and deliverId ~= nil then
                        return { index = o.i, task = t, ft = ft, loadId = loadId, loadName = loadName, deliverId = deliverId, deliverName = deliverName, key = need.key, why = need.why, swap = swap }
                    end
                    ADDeliverJobs.logOnce(vehicle, "t" .. o.i, "%s : tâche %d (%s) : besoin %s mais %s", nameOf(vehicle), o.i, t.ft, need.why, tostring(loadId == nil and loadName or deliverName))
                end
            end
        end
    end
    return nil
end

-- tâche qui livre le produit déjà chargé
function ADDeliverJobs.pickLoaded(vehicle, ft, cfg, entries)
    local fallback
    for i, t in ipairs(cfg.tasks) do
        if ftIndexOf(t) == ft then
            local need = needOf(vehicle, t, ft, entries)
            local id, name = destinationFor(vehicle, t, ft, entries, need ~= nil and t.cmp == "<" and need.entry or nil)
            if id ~= nil then
                local job = { index = i, task = t, ft = ft, deliverId = id, deliverName = name, key = need ~= nil and need.key or nil, why = need ~= nil and need.why or "déjà chargée" }
                if need ~= nil then
                    return job
                end
                fallback = fallback or job
            end
        end
    end
    return fallback
end

-- ------------------------------------------------------------------------------------------------------------
-- Déroulé (appelé par PickupAndDeliverMode:getNextTask quand Autonome est Oui)
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverJobs.release(vehicle)
    ADDeliverJobs.claims[vehicle] = nil
end

local function waitWp(vehicle, cfg)
    local wp = markerWp(cfg.wait)
    if wp ~= nil then
        return wp.id
    end
    local sm = vehicle.ad.stateModule
    local park = sm.getParkDestinationAtJobFinished ~= nil and sm:getParkDestinationAtJobFinished() or nil
    local m = park ~= nil and park >= 1 and ADGraphManager:getMapMarkerById(park) or nil
    return m ~= nil and m.id or nil
end

local function setProduct(vehicle, ft)
    local sm = vehicle.ad.stateModule
    safe(sm.setFillType, sm, ft)
    if sm.fillType == ft then
        sm.selectedFillTypes = { ft }
    end
end

-- tâche suivante du mode ; nil = le mode garde son déroulé d'origine (Autonome Non)
function ADDeliverJobs.nextTask(mode)
    local vehicle = mode.vehicle
    local cfg = ADDeliverJobs.config(vehicle)
    if not cfg.on then
        return nil
    end
    local sm = vehicle.ad.stateModule
    local phase = mode.fpPhase
    -- (30/11) silo couloir : au point de chargement, attend d'être pleine, puis livre
    if phase == "siloDrive" and mode.fpJob ~= nil and ADDeliverSilo ~= nil then
        return ADDeliverSilo.arrived(mode)
    end
    if phase == "siloFill" and mode.fpJob ~= nil and ADDeliverSilo ~= nil then
        local _, share = ADDeliverJobs.loaded(AutoDrive.getAllUnits(vehicle))
        if ADDeliverSilo.filled(mode, share) then
            phase = "load"
        elseif vehicle.ad.fpLoaderEnd then
            phase = "deliver" -- (01/12) chargeur fini, benne vide : fin de mission tout de suite
        else
            phase = nil
        end
    end
    if phase == "load" and mode.fpJob ~= nil then
        -- chargé : on livre
        mode.fpPhase = "deliver"
        mode.state = PickupAndDeliverMode.STATE_DELIVER_TO_NEXT_TARGET
        sm:setSecondMarkerByWayPointId(mode.fpJob.deliverId)
        ADDeliverJobs.log("%s : chargé, livre %s à %s", nameOf(vehicle), mode.fpJob.task.ft, tostring(mode.fpJob.deliverName))
        vehicle.ad.isCpFull = false
        return UnloadAtDestinationTask:new(vehicle, mode.fpJob.deliverId)
    end
    if phase == "endDrive" then
        mode.fpPhase = "end"
        return StopAndDisableADTask:new(vehicle)
    end
    if phase == "deliver" then
        if mode.fpJob ~= nil then
            ADDeliverJobs.log("%s : livraison faite (%s)", nameOf(vehicle), mode.fpJob.task.ft)
        end
        ADDeliverJobs.release(vehicle)
        mode.fpJob = nil
        -- (01/12) chargeur fini (DeliverSilo.lua) : fin de mission, au point d'attente (ou de stationnement) s'il y en a un
        if vehicle.ad.fpLoaderEnd then
            vehicle.ad.fpLoaderEnd = nil
            mode.fpPhase = "endDrive"
            local wp = waitWp(vehicle, cfg)
            ADDeliverJobs.log("%s : chargeur fini : fin de mission%s", nameOf(vehicle), wp ~= nil and " (va au point d'attente)" or "")
            if wp ~= nil then
                return DriveToDestinationTask:new(vehicle, wp)
            end
            mode.fpPhase = "end"
            return StopAndDisableADTask:new(vehicle)
        end
    end
    if phase == "dropDrive" and mode.fpDrop ~= nil then
        mode.fpPhase = "drop"
        mode.fpDrop.task = ADDetachToolTask:new(vehicle, mode.fpDrop.trailer)
        return mode.fpDrop.task
    end
    if phase == "drop" and mode.fpDrop ~= nil then
        local d = mode.fpDrop
        mode.fpDrop = nil
        if ADTrailerSwap ~= nil then
            ADTrailerSwap.release(vehicle)
        end
        local result = d.task ~= nil and d.task.result or "?"
        if result == "ok" then
            ADDeliverJobs.log("%s : remorque « %s » posée sur « %s »", nameOf(vehicle), ADTrailerHitch.label(d.trailer), tostring(d.place.marker.name))
            if sm.getFpTrailer ~= nil and sm:getFpTrailer() == d.trailer then
                sm:setFpTrailer(nil)
            end
        else
            ADDeliverJobs.log("%s : remorque pas posée (%s), attend avec", nameOf(vehicle), tostring(result))
            mode.fpNoDrop = true
        end
    end
    if phase == "waitDrive" then
        mode.fpPhase = "wait"
        mode.state = PickupAndDeliverMode.STATE_INIT
        return DeliverWaitTask:new(vehicle, mode.fpWaitWhy)
    end

    -- choisir
    mode.fpJob = nil
    -- remorque prise en Auto : attelée, la ligne Remorque revient en Auto (pas « à atteler au départ »)
    local autoTr = vehicle.ad.fpDeliverAutoTrailer
    if autoTr ~= nil and sm.getFpTrailer ~= nil and sm:getFpTrailer() == autoTr and autoTr.getAttacherVehicle ~= nil and autoTr:getAttacherVehicle() ~= nil then
        sm:setFpTrailer(nil)
        vehicle.ad.fpDeliverAutoTrailer = nil
        vehicle.ad.fpMassTriedFor = nil
    end
    local resumeLoad = sm.fpPickupPhase == "load" -- partie rechargée pendant un chargement (SavegameResume.lua)
    sm.fpPickupPhase = nil
    local entries = ADLevelWatch ~= nil and ADLevelWatch.scan() or {}
    if ADLevelWatch ~= nil then
        ADLevelWatch.entries = entries
    end
    local trailers = AutoDrive.getAllUnits(vehicle)
    local ft, share = ADDeliverJobs.loaded(trailers)
    if ft ~= nil and share > ADDeliverJobs.LOADED_SHARE and resumeLoad and share < 0.95 then
        local again = ADDeliverJobs.pick(vehicle, trailers, cfg, entries, ft)
        if again ~= nil and again.swap == nil then
            ADDeliverJobs.log("%s : partie rechargée pendant le chargement (%d %%), reprend le chargement", nameOf(vehicle), math.floor(share * 100))
            return ADDeliverJobs.startJob(mode, again)
        end
    end
    -- (30/11) un chargeur la remplit (godet vidé dedans depuis moins de 2 min, Tasks/LoaderTask.lua) : attend d'être pleine
    if ft ~= nil and share > ADDeliverJobs.LOADED_SHARE and share < 0.97 and ADLoaderJob ~= nil and ADLoaderJob.isServed ~= nil and ADLoaderJob.isServed(vehicle) then
        ADDeliverJobs.logOnce(vehicle, "served", "%s : un chargeur la remplit (%d %%), attend d'être pleine", nameOf(vehicle), math.floor(share * 100))
        mode.state = PickupAndDeliverMode.STATE_INIT
        mode.fpWaitWhy = "chargeur"
        mode.fpPhase = "wait"
        return DeliverWaitTask:new(vehicle, mode.fpWaitWhy)
    end
    if ft ~= nil and share > ADDeliverJobs.LOADED_SHARE then
        local job = ADDeliverJobs.pickLoaded(vehicle, ft, cfg, entries)
        -- (30/11) silo couloir pas vide et benne pas pleine : retourne se faire remplir (ne part pas à moitié pleine)
        if job ~= nil and ADDeliverSilo ~= nil and ADDeliverSilo.isWaitFillTask(job.task) and share < ADDeliverSilo.goShare(job.task) then
            local again = ADDeliverJobs.pick(vehicle, trailers, cfg, entries, ft)
            if again ~= nil and again.silo and again.task == job.task then
                ADDeliverJobs.log("%s : benne à %d %%, retourne au silo", nameOf(vehicle), math.floor(share * 100))
                return ADDeliverJobs.startJob(mode, again)
            end
        end
        if job ~= nil then
            mode.fpJob = job
            if job.key ~= nil then
                ADDeliverJobs.claims[vehicle] = job.key
            end
            mode.fpPhase = "load" -- déjà chargée : passe directement à la livraison
            return ADDeliverJobs.nextTask(mode)
        end
        ADDeliverJobs.logOnce(vehicle, "loaded", "%s : remorque chargée (%s) sans tâche pour ce produit", nameOf(vehicle), tostring(ft))
    end
    local job = ADDeliverJobs.pick(vehicle, trailers, cfg, entries)
    if job ~= nil then
        ADDeliverJobs.seen[vehicle] = nil
        if job.swap ~= nil then
            return ADDeliverJobs.startSwap(mode, job)
        end
        return ADDeliverJobs.startJob(mode, job)
    end

    -- rien à faire : remorque vide posée sur une place libre, puis attente
    mode.state = PickupAndDeliverMode.STATE_INIT
    mode.fpWaitWhy = "rien à faire"
    local drop = not mode.fpNoDrop and ADDeliverJobs.dropPlan(vehicle) or nil
    if drop ~= nil then
        mode.fpDrop = drop
        mode.fpPhase = "dropDrive"
        ADTrailerSwap.claim(vehicle, drop.place.marker.id, nil)
        ADDeliverJobs.log("%s : rien à faire, pose la remorque « %s » sur « %s »", nameOf(vehicle), ADTrailerHitch.label(drop.trailer), tostring(drop.place.marker.name))
        return DriveToDestinationTask:new(vehicle, drop.place.marker.id)
    end
    local wid = waitWp(vehicle, cfg)
    local wp = wid ~= nil and ADGraphManager:getWayPointById(wid) or nil
    local vx, _, vz = getWorldTranslation(vehicle.components[1].node)
    if wp ~= nil and dist(vx, vz, wp.x, wp.z) > ADDeliverJobs.AT_WAIT then
        mode.fpPhase = "waitDrive"
        ADDeliverJobs.log("%s : rien à faire, va attendre à %s", nameOf(vehicle), tostring(cfg.wait ~= "" and cfg.wait or "la destination de garage"))
        return DriveToDestinationTask:new(vehicle, wid)
    end
    if mode.fpPhase ~= "wait" then
        ADDeliverJobs.log("%s : rien à faire, attend sur place", nameOf(vehicle))
    end
    mode.fpPhase = "wait"
    return DeliverWaitTask:new(vehicle, mode.fpWaitWhy)
end

-- départ d'une tâche : charger (la remorque attelée prend le produit)
function ADDeliverJobs.startJob(mode, job)
    local vehicle, sm = mode.vehicle, mode.vehicle.ad.stateModule
    mode.fpJob = job
    mode.fpNoDrop = nil
    ADDeliverJobs.claims[vehicle] = job.key
    mode.fpPhase = "load"
    mode.state = PickupAndDeliverMode.STATE_PICKUP_FROM_NEXT_TARGET
    setProduct(vehicle, job.ft)
    sm:setFirstMarkerByWayPointId(job.loadId)
    sm:setSecondMarkerByWayPointId(job.deliverId)
    ADDeliverJobs.log("%s : tâche %d %s : %s → %s (%s)", nameOf(vehicle), job.index, job.task.ft, tostring(job.loadName), tostring(job.deliverName), job.why)
    if job.silo and ADDeliverSilo ~= nil then
        return ADDeliverSilo.startJob(mode, job)
    end
    return LoadAtDestinationTask:new(vehicle, job.loadId)
end

-- la remorque attelée ne prend pas le produit : poser la sienne (si attelée) et atteler la vide qui le prend
function ADDeliverJobs.startSwap(mode, job)
    local vehicle, s = mode.vehicle, job.swap
    -- (25/11) la masse avant calculée avec cette remorque, prise d'abord (MassAutoModes.lua)
    if ADMassAutoModes ~= nil and ADMassAutoModes.beforeTrailer ~= nil then
        if safe(ADMassAutoModes.beforeTrailer, mode, s.empty) == true then
            mode.fpPhase = nil
            mode.state = PickupAndDeliverMode.STATE_INIT
            return ADDeliverJobs.HANDLED
        end
    end
    ADDeliverJobs.claims[vehicle] = job.key
    mode.fpPhase = "swap"
    mode.fpJob = nil
    mode.fpNoDrop = nil
    mode.state = PickupAndDeliverMode.STATE_INIT
    ADDeliverJobs.log("%s : tâche %d %s (%s) : change de remorque, %s puis attelle « %s »", nameOf(vehicle), job.index, job.task.ft, job.why,
        s.full ~= nil and ("pose « " .. ADTrailerHitch.label(s.full) .. " » sur « " .. tostring(s.place.marker.name) .. " »")
        or s.drop ~= nil and ("pose « " .. ADTrailerHitch.label(s.drop) .. " » à sa place « " .. tostring(s.dropMarker ~= nil and s.dropMarker.name) .. " »")
        or "rien à poser", ADTrailerHitch.label(s.empty))
    if s.drop ~= nil then
        -- sans places : celle attelée à sa place de parking, puis la remorque adaptée ; le mode repart ensuite
        ADTrailerSwap.claim(vehicle, nil, s.empty)
        vehicle.ad.stateModule:setFpTrailer(s.empty)
        vehicle.ad.fpDeliverAutoTrailer = s.empty
        ADTrailerHitch.startDropFirst(mode, s.drop, s.empty, nil)
        return ADDeliverJobs.HANDLED
    end
    if s.full == nil then
        if s.anywhere then
            vehicle.ad.fpDeliverAutoTrailer = s.empty
        end
        ADTrailerSwap.claim(vehicle, nil, s.empty)
        vehicle.ad.stateModule:setFpTrailer(s.empty)
        ADTrailerHitch.startFetch(mode, s.empty, nil, "swap")
        return ADDeliverJobs.HANDLED
    end
    s.stage = "pending"
    mode.fpSwap = s
    ADTrailerSwap.claim(vehicle, s.place.marker.id, s.empty)
    ADTrailerSwap.handleFinishedTask(mode) -- route vers la place, dételage, attelage de la vide, puis le mode reprend
    return ADDeliverJobs.HANDLED
end

-- rien à faire : remorque attelée vide et une place libre -> { trailer, place } ; sinon nil
function ADDeliverJobs.dropPlan(vehicle)
    if ADTrailerSwap == nil or ADTrailerHitch == nil or ADDetachToolTask == nil then
        return nil
    end
    local folder = ADTrailerSwap.folder(vehicle)
    if folder == nil then
        return nil
    end
    local attached = ADTrailerHitch.attachedTrailers(vehicle)
    local trailer = attached[1]
    if #attached ~= 1 or not ADTrailerHitch.isTrailerObject(trailer) or not ADTrailerSwap.isEmpty(trailer) then
        return nil
    end
    for _, p in ipairs(ADTrailerSwap.places(folder)) do
        if #ADTrailerSwap.occupants(p, vehicle) == 0 then
            return { trailer = trailer, place = p }
        end
    end
    return nil
end

function ADDeliverJobs.onStop(mode)
    if mode ~= nil and mode.vehicle ~= nil then
        ADDeliverJobs.release(mode.vehicle)
        ADDeliverJobs.seen[mode.vehicle] = nil
        mode.fpPhase = nil
        mode.fpJob = nil
        mode.fpDrop = nil
        mode.fpNoDrop = nil
        if ADDeliverSilo ~= nil then
            ADDeliverSilo.onStop(mode.vehicle)
        end
    end
end

-- départ refusé : Autonome Oui sans tâche complète
function ADDeliverJobs.startBlocked(vehicle)
    local cfg = ADDeliverJobs.config(vehicle)
    if ADDeliverJobs.status(cfg) ~= "ok" then -- sans tâche : rien à faire (le HUD du mode n'a plus de marqueurs à choisir)
        return true
    end
    return false
end

-- hook PickupAndDeliverMode:start : true = départ refusé (message)
function ADDeliverJobs.checkStart(vehicle)
    if not ADDeliverJobs.startBlocked(vehicle) then
        return false
    end
    ADDeliverJobs.log("%s : départ refusé, aucune tâche complète", nameOf(vehicle))
    AutoDriveMessageEvent.sendMessageOrNotification(vehicle, ADMessagesManager.messageTypes.ERROR, "$l10n_fp_deliver_todoStart;", 12000)
    if vehicle.ad.stateModule:isActive() then
        vehicle:stopAutoDrive()
    end
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- HUD : roue dentée de la ligne « Remorque » en mode Chargement et livraison
-- ------------------------------------------------------------------------------------------------------------
function ADDeliverJobs.gearShown(vehicle)
    local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    return sm ~= nil and sm:getMode() == AutoDrive.MODE_PICKUPANDDELIVER
end

function ADDeliverJobs.hudGear(vehicle)
    local st = ADDeliverJobs.status(ADDeliverJobs.config(vehicle))
    return st == "ok" and "ok" or "todo", "gui_fp_deliver_tooltip"
end

function ADDeliverJobs.onGear(vehicle, button, isDown, isUp)
    local st = ADDeliverJobs.status(ADDeliverJobs.config(vehicle))
    vehicle.ad.sToolTipInfo = g_i18n:getText(st == "ok" and "gui_fp_deliver_on" or (st == "off" and "gui_fp_deliver_off" or "gui_fp_deliver_todo"))
    if button == 1 and isUp then
        if ADDeliverJobsGui ~= nil then
            ADDeliverJobsGui.open(vehicle)
        end
        return true
    end
    if button > 0 and button < 4 and isDown then
        return true, true
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- HUD du mode Chargement et livraison (comme la maquette) : lignes « Charger : … », « Livrer : … »,
-- « Attente : … » avec l'icône du marqueur, clic = fenêtre « Charger et livrer » ; en haut, l'état de la tâche en
-- cours. Branché par une ligne chacune dans PullDownList.lua (textes, clic), HudButton.lua (icônes, clic) et
-- HudIcon.lua (lignes du haut).
-- ------------------------------------------------------------------------------------------------------------
ADDeliverJobs.hudCache = setmetatable({}, { __mode = "k" }) -- véhicule -> { raw, cfg }

local function hudConfig(vehicle)
    local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
    local raw = sm ~= nil and sm.fpDeliverJobs or ""
    local c = ADDeliverJobs.hudCache[vehicle]
    if c == nil or c.raw ~= raw then
        c = { raw = raw, cfg = ADDeliverJobs.decode(raw) }
        ADDeliverJobs.hudCache[vehicle] = c
    end
    return c.cfg
end

function ADDeliverJobs.hudOn(vehicle)
    return ADDeliverJobs.gearShown(vehicle)
end

-- tâche en cours (serveur ; nil chez un client en multijoueur)
local function hudMode(vehicle)
    local m = vehicle.ad ~= nil and vehicle.ad.modes ~= nil and vehicle.ad.modes[AutoDrive.MODE_PICKUPANDDELIVER] or nil
    if m ~= nil and vehicle.ad.stateModule:isActive() then
        return m
    end
    return nil
end

local function hudText(key, ...)
    return string.format(g_i18n:getText(key), ...)
end

-- kind = "load", "deliver" ou "wait" ; nil hors de ce mode
function ADDeliverJobs.hudRowText(vehicle, kind)
    if not ADDeliverJobs.hudOn(vehicle) then
        return nil
    end
    local cfg = hudConfig(vehicle)
    if kind == "wait" then
        local sm = vehicle.ad.stateModule
        local place = cfg.wait ~= "" and cfg.wait or g_i18n:getText("gui_fp_deliver_park")
        local folder = sm.getFpSwapFolder ~= nil and sm:getFpSwapFolder() or nil
        if folder ~= nil then
            place = hudText("fp_deliver_hudDrop", place)
        end
        return hudText("fp_deliver_hudWait", place)
    end
    local key = kind == "load" and "fp_deliver_hudLoad" or "fp_deliver_hudDeliver"
    if #cfg.tasks == 0 then
        return hudText(key, g_i18n:getText("fp_deliver_hudNoTask"))
    end
    local m = hudMode(vehicle)
    local job = m ~= nil and m.fpJob or nil
    local name
    if job ~= nil then
        name = kind == "load" and job.loadName or job.deliverName
    elseif #cfg.tasks == 1 then
        name = kind == "load" and cfg.tasks[1].load or cfg.tasks[1].deliver
    end
    if name == nil or name == "" then
        name = g_i18n:getText(kind == "load" and "gui_fp_deliver_autoFrom" or "gui_fp_deliver_autoTo")
    end
    return hudText(key, name)
end

local function thousands(n)
    local s = tostring(math.floor(n + 0.5))
    local out = s:reverse():gsub("(%d%d%d)", "%1 "):reverse()
    return (out:gsub("^ ", ""))
end

-- lignes ajoutées en haut du HUD (de bas en haut), nil = rien
function ADDeliverJobs.hudHeader(vehicle)
    if not ADDeliverJobs.hudOn(vehicle) then
        return nil
    end
    local m = hudMode(vehicle)
    if m == nil then
        return nil
    end
    local job = m.fpJob
    if job == nil then
        return { g_i18n:getText("fp_deliver_hudIdle") }
    end
    local cfg = hudConfig(vehicle)
    local d = g_fillTypeManager:getFillTypeByIndex(job.ft)
    local head = hudText("fp_deliver_hudHead", d ~= nil and (d.title or d.name) or "?", tostring(job.loadName or "?"), tostring(job.deliverName or "?"))
    for _, e in ipairs(ADLevelWatch ~= nil and ADLevelWatch.entries or {}) do
        if job.key ~= nil and e.key == job.key then
            head = head .. string.format(" (%d %%)", e.pct)
            break
        end
    end
    local level, cap = 0, 0
    for _, u in pairs(AutoDrive.getAllUnits(vehicle) or {}) do
        local spec = u.spec_fillUnit
        for i, fu in ipairs(spec ~= nil and spec.fillUnits or {}) do
            if fu.fillType == job.ft or (fu.supportedFillTypes ~= nil and fu.supportedFillTypes[job.ft]) or (u.getFillUnitSupportsFillType ~= nil and safe(u.getFillUnitSupportsFillType, u, i, job.ft) == true) then
                level = level + (fu.fillLevel or 0)
                cap = cap + (fu.capacity or 0)
            end
        end
    end
    local line2 = hudText("fp_deliver_hudTask", job.index or 1, #cfg.tasks)
    if cap > 0 then
        line2 = line2 .. " · " .. hudText("fp_deliver_hudFill", thousands(level), thousands(cap))
    end
    return { line2, head }
end

-- HudButton.lua : icônes des 3 lignes = marqueur ; bouton du produit caché ; bouton « Attente » ajouté
function ADDeliverJobs.hudIconState(btn, vehicle, state)
    local on = ADDeliverJobs.hudOn(vehicle)
    -- (30/11) une seule roue dentée « Charger et livrer » sur la ligne Charger, à la place des 3 marqueurs
    if btn.fpDeliverGear then
        btn.isVisible = on
        if not on then
            return state
        end
        local st, tip = ADDeliverJobs.hudGear(vehicle)
        btn.toolTip = tip
        return st == "ok" and 2 or 1
    end
    if btn.fpDeliverWait then
        btn.isVisible = false
        return 1
    end
    if not on then
        return state
    end
    local a = btn.primaryAction
    if a == "input_toggleAutomaticPickupTarget" or a == "input_toggleAutomaticUnloadTarget" then
        btn.isVisible = false
        return 1
    end
    if a == "input_fpSeederSettings" and btn.fpTrailer then
        btn.isVisible = false -- la roue de la ligne du bas passe sur la ligne Charger
    end
    if a == "input_toggleLoadByFillLevel" then
        btn.isVisible = false
    end
    return state
end

-- ------------------------------------------------------------------------------------------------------------
-- Attente sur place : arrêté, nouvelle lecture toutes les WAIT_MS ; tous les feux éteints (Addon/LightsOff.lua)
-- ------------------------------------------------------------------------------------------------------------
DeliverWaitTask = ADInheritsFrom(AbstractTask)

function DeliverWaitTask:new(vehicle, why)
    local o = DeliverWaitTask:create()
    o.vehicle = vehicle
    o.why = why
    o.timer = ADDeliverJobs.WAIT_MS
    return o
end

function DeliverWaitTask:setUp()
    self.vehicle.ad.specialDrivingModule:stopVehicle()
end

function DeliverWaitTask:update(dt)
    self.vehicle.ad.fpDeliverWaitUntil = (g_time or 0) + 1000 -- feux éteints pendant l'attente, voir Addon/LightsOff.lua
    self.vehicle.ad.specialDrivingModule:stopVehicle()
    self.vehicle.ad.specialDrivingModule:update(dt)
    self.timer = self.timer - dt
    if self.timer <= 0 then
        self:finished()
    end
end

function DeliverWaitTask:abort()
end

function DeliverWaitTask:finished()
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

function DeliverWaitTask:getI18nInfo()
    return "$l10n_fp_deliver_waiting;" .. string.format(" (%d s)", math.max(0, math.ceil(self.timer / 1000)))
end

-- ------------------------------------------------------------------------------------------------------------
-- (02/12) Copier / coller les réglages (Ctrl+C / Ctrl+V d'AutoDrive) : les tâches Charger et livrer suivent
-- ------------------------------------------------------------------------------------------------------------
-- Le presse-papiers d'AutoDrive (UserDataManager.lua) garde le mode, les destinations et les réglages du véhicule ;
-- on y ajoute le texte des tâches (état #fpDeliverJobs). Coller : les tâches du camion copié remplacent celles du
-- camion collé (rien de copié par une ancienne version : on n'y touche pas).
if ADUserDataManager ~= nil and ADUserDataManager.getSettingsClipboard ~= nil then
    local function clipboardOf(self, userId)
        local uniqueId = self.isSinglePlayerOrHost and ADUserDataManager.SinglePlayer or userId
        local user = uniqueId ~= nil and self.users ~= nil and self.users[uniqueId] or nil
        return user ~= nil and user.settingsClipboard or nil
    end

    local baseCopy = ADUserDataManager.getSettingsClipboard
    function ADUserDataManager:getSettingsClipboard(vehicle, userId)
        baseCopy(self, vehicle, userId)
        local clip = clipboardOf(self, userId)
        local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
        if clip ~= nil and sm ~= nil then
            clip.fpDeliverJobs = sm.fpDeliverJobs or ""
        end
    end

    local basePaste = ADUserDataManager.applySettingsClipboard
    function ADUserDataManager:applySettingsClipboard(vehicle, userId)
        basePaste(self, vehicle, userId)
        local clip = clipboardOf(self, userId)
        local sm = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule or nil
        if clip ~= nil and clip.fpDeliverJobs ~= nil and sm ~= nil and sm.setFpDeliverJobs ~= nil then
            sm:setFpDeliverJobs(clip.fpDeliverJobs)
            ADDeliverJobs.log("%s : tâches Charger et livrer collées (%d tâche(s))", nameOf(vehicle), #ADDeliverJobs.decode(clip.fpDeliverJobs).tasks)
        end
    end
end
