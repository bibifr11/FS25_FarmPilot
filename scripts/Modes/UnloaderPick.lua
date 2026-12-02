-- ============================================================================================================
-- FarmPilot : UnloaderPick.lua
-- Bennes choisies à la main pour une moissonneuse ou une ensileuse (clic droit sur le bouton « Appel auto des
-- bennes », ligne « Barre suivante » du HUD Autonome).
--
-- Règle (02/12) :
-- - Clic gauche sur le bouton : appel auto Oui / Non (inchangé). Non : aucune benne appelée automatiquement.
-- - Clic droit : fenêtre (Gui/UnloaderPickGUI.lua). Une ligne par tracteur choisi, avec une ou plusieurs remorques
--   (aucune = celle qu'il a attelée) ; il prend l'une d'elles (attelée d'abord, sinon la plus proche qui convient).
-- - Rien de choisi : tracteurs et remorques choisis automatiquement comme avant (AutonomousUnloaderAutoPick.lua).
-- - Des tracteurs choisis : l'appel automatique ne prend QUE ces tracteurs (avec leurs remorques), autant de bennes
--   que de tracteurs ; les refus habituels restent (tracteur actif, conduit, trop faible pour la remorque pleine,
--   remorque qui ne prend pas le produit…) et vont au journal [AD-Chantier].
-- - Un tracteur choisi n'est que pour une machine : retiré des choix et de l'équipe des autres machines ; les autres
--   machines ne le prennent plus en automatique.
-- - Gardé sur la machine (vehicle.ad.fpUnloaderPick) et dans la sauvegarde (#fpUnloaderPick :
--   « tracteur|remorque,remorque;… », identifiants uniques des véhicules).
--
-- Branché par : Gui/UnloaderPickGUI.lua (fenêtre), Events/UnloaderPickEvent.lua (réseau),
-- AutonomousUnloaderAutoPick.lua (choose, reservations), Hud/HudHarvester.lua (clic droit), Specialization.lua
-- (clé de sauvegarde). Chargé par register.lua après AutonomousUnloaderAutoPick.lua.
-- ============================================================================================================

ADUnloaderPick = {}

local function safe(f, ...)
    local ok, a, b = FarmPilotCall(f, ...)
    if ok then
        return a, b
    end
    return nil
end

local function vehicles()
    return g_currentMission ~= nil and g_currentMission.vehicleSystem ~= nil and g_currentMission.vehicleSystem.vehicles or {}
end

function ADUnloaderPick.uidOf(v)
    if v == nil or v.getUniqueId == nil then
        return nil
    end
    local id = safe(v.getUniqueId, v)
    if id ~= nil and id ~= "" then
        return tostring(id)
    end
    return nil
end

function ADUnloaderPick.byUid(uid)
    if uid == nil or uid == "" then
        return nil
    end
    local system = g_currentMission ~= nil and g_currentMission.vehicleSystem or nil
    if system ~= nil and system.getVehicleByUniqueId ~= nil then
        local v = safe(system.getVehicleByUniqueId, system, uid)
        if v ~= nil then
            return v
        end
    end
    for _, v in pairs(vehicles()) do
        if ADUnloaderPick.uidOf(v) == uid then
            return v
        end
    end
    return nil
end

function ADUnloaderPick.nameOf(v)
    if v == nil then
        return "?"
    end
    if v.ad ~= nil and v.ad.stateModule ~= nil and v.ad.stateModule.getName ~= nil then
        return tostring(v.ad.stateModule:getName())
    end
    return tostring(v.getName ~= nil and safe(v.getName, v) or "?")
end

-- ------------------------------------------------------------------------------------------------------------
-- Liste et texte
-- ------------------------------------------------------------------------------------------------------------
-- { { tractor = uid, trailers = { uid, ... } }, ... } ou nil
function ADUnloaderPick.get(h)
    local list = h ~= nil and h.ad ~= nil and h.ad.fpUnloaderPick or nil
    return (list ~= nil and #list > 0) and list or nil
end

function ADUnloaderPick.toString(list)
    if list == nil or #list == 0 then
        return ""
    end
    local parts = {}
    for _, p in ipairs(list) do
        parts[#parts + 1] = string.format("%s|%s", p.tractor, table.concat(p.trailers or {}, ","))
    end
    return table.concat(parts, ";")
end

function ADUnloaderPick.fromString(text)
    if type(text) ~= "string" then
        return nil
    end
    local list, seen = {}, {}
    for part in string.gmatch(text, "[^;]+") do
        local t, tr = string.match(part, "^([^|]+)|([^|]*)$")
        if t ~= nil and not seen[t] then
            seen[t] = true
            local trailers = {}
            for u in string.gmatch(tr, "[^,]+") do
                trailers[#trailers + 1] = u
            end
            list[#list + 1] = { tractor = t, trailers = trailers }
        end
    end
    return #list > 0 and list or nil
end

-- pose la liste (serveur et clients) ; un tracteur choisi quitte les autres machines
function ADUnloaderPick.set(h, text)
    if h == nil or h.ad == nil then
        return
    end
    local list = ADUnloaderPick.fromString(text)
    h.ad.fpUnloaderPick = list
    for _, p in ipairs(list or {}) do
        for _, v in pairs(vehicles()) do
            if v ~= h and v.ad ~= nil then
                local other = v.ad.fpUnloaderPick
                for i = #(other or {}), 1, -1 do
                    if other[i].tractor == p.tractor then
                        table.remove(other, i)
                    end
                end
                if v.ad.fpUnloaderTeam ~= nil then
                    v.ad.fpUnloaderTeam[p.tractor] = nil
                end
            end
        end
    end
    if ADAutonomousManager ~= nil and ADAutonomousManager.log ~= nil then
        local names = {}
        for _, p in ipairs(list or {}) do
            local trs = {}
            for _, u in ipairs(p.trailers or {}) do
                trs[#trs + 1] = ADUnloaderPick.nameOf(ADUnloaderPick.byUid(u))
            end
            names[#names + 1] = ADUnloaderPick.nameOf(ADUnloaderPick.byUid(p.tractor)) .. " + " .. (#trs > 0 and table.concat(trs, " / ") or "remorque attelée")
        end
        ADAutonomousManager.log("[AD-Chantier] %s : bennes choisies = %s", ADUnloaderPick.nameOf(h), #names > 0 and table.concat(names, ", ") or "auto")
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Pour le choix automatique (AutonomousUnloaderAutoPick.lua : choose)
-- ------------------------------------------------------------------------------------------------------------
-- nil (rien de choisi) ou { count, tractors[v], trailerOf[remorque] = tracteur, anyTrailer[tracteur] = true (aucune
-- remorque précise : celle attelée) }
function ADUnloaderPick.filterFor(h)
    local list = ADUnloaderPick.get(h)
    if list == nil then
        return nil
    end
    local only = { count = 0, tractors = {}, trailerOf = {}, anyTrailer = {} }
    for _, p in ipairs(list) do
        local t = ADUnloaderPick.byUid(p.tractor)
        if t ~= nil then
            only.count = only.count + 1
            only.tractors[t] = true
            local n = 0
            for _, u in ipairs(p.trailers or {}) do
                local tr = ADUnloaderPick.byUid(u)
                if tr ~= nil then
                    only.trailerOf[tr] = t
                    n = n + 1
                end
            end
            only.anyTrailer[t] = n == 0
        end
    end
    return only
end

-- remorque acceptée : choisie avec un tracteur, ou attelée à un tracteur choisi sans remorque précise
function ADUnloaderPick.trailerAllowed(only, o, attacher)
    if only == nil or only.trailerOf[o] ~= nil then
        return true
    end
    return attacher ~= nil and only.anyTrailer[attacher] == true
end

-- tracteur choisi avec des remorques précises : la remorque attelée doit en être une
function ADUnloaderPick.ownAllowed(only, tractor, own)
    if only == nil or only.anyTrailer[tractor] == true then
        return true
    end
    return only.trailerOf[own] == tractor
end

-- tracteurs choisis à la main pour une autre machine que h : into[uid] = machine
function ADUnloaderPick.reservedBy(h, into)
    for _, v in pairs(vehicles()) do
        local list = v ~= h and v.ad ~= nil and v.ad.fpUnloaderPick or nil
        for _, p in ipairs(list or {}) do
            into[p.tractor] = v
        end
    end
    return into
end

-- ------------------------------------------------------------------------------------------------------------
-- Pour la fenêtre : tracteurs et remorques de la ferme
-- ------------------------------------------------------------------------------------------------------------
local function farmOf(v)
    return v ~= nil and v.getOwnerFarmId ~= nil and safe(v.getOwnerFarmId, v) or nil
end

local function isHarvester(v)
    return v.spec_combine ~= nil or (ADHeaderFlow ~= nil and ADHeaderFlow.isCombine ~= nil and safe(ADHeaderFlow.isCombine, v) == true)
end

function ADUnloaderPick.attachedTrailer(v)
    local implements = v.getAttachedImplements ~= nil and safe(v.getAttachedImplements, v) or nil
    for _, impl in ipairs(type(implements) == "table" and implements or {}) do
        local o = impl.object
        if o ~= nil and ADTrailerHitch ~= nil and ADTrailerHitch.isTrailerObject(o) then
            return o
        end
    end
    return nil
end

-- tracteurs qui peuvent décharger une moissonneuse, triés par nom : { vehicle, uid, name, trailer (attelée) }
function ADUnloaderPick.tractors(h)
    local list, farm = {}, farmOf(h)
    for _, v in pairs(vehicles()) do
        if v ~= h and v.ad ~= nil and v.ad.stateModule ~= nil and v.ad.modes ~= nil and v.ad.modes[AutoDrive.MODE_UNLOAD] ~= nil
            and v.spec_motorized ~= nil and not isHarvester(v) and (farm == nil or farmOf(v) == farm)
            and (ADHeaderFlow == nil or ADHeaderFlow.isTractor == nil or safe(ADHeaderFlow.isTractor, v) == true) then
            local uid = ADUnloaderPick.uidOf(v)
            if uid ~= nil then
                list[#list + 1] = { vehicle = v, uid = uid, name = ADUnloaderPick.nameOf(v), trailer = ADUnloaderPick.attachedTrailer(v) }
            end
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

-- bennes de la ferme (remorques qui basculent), triées par nom : { vehicle, uid, name, by (tracteur attelé) }
function ADUnloaderPick.trailers(h)
    local list, farm = {}, farmOf(h)
    for _, o in pairs(vehicles()) do
        if ADTrailerHitch ~= nil and ADTrailerHitch.isTrailerObject(o) and o.spec_dischargeable ~= nil and (farm == nil or farmOf(o) == farm) then
            local uid = ADUnloaderPick.uidOf(o)
            if uid ~= nil then
                local by = o.getAttacherVehicle ~= nil and safe(o.getAttacherVehicle, o) or nil
                list[#list + 1] = { vehicle = o, uid = uid, name = ADUnloaderPick.nameOf(o), by = by }
            end
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

-- ------------------------------------------------------------------------------------------------------------
-- Sauvegarde (#fpUnloaderPick)
-- ------------------------------------------------------------------------------------------------------------
if ADSavegameResume ~= nil then
    local baseSave = ADSavegameResume.save
    function ADSavegameResume.save(stateModule, xmlFile, key, ...)
        if baseSave ~= nil then
            baseSave(stateModule, xmlFile, key, ...)
        end
        local v = stateModule.vehicle
        local text = v ~= nil and ADUnloaderPick.toString(ADUnloaderPick.get(v)) or ""
        if text ~= "" then
            FarmPilotCall(xmlFile.setValue, xmlFile, key .. "#fpUnloaderPick", text)
        end
    end

    local baseLoad = ADSavegameResume.load
    function ADSavegameResume.load(stateModule, xmlFile, key, ...)
        if baseLoad ~= nil then
            baseLoad(stateModule, xmlFile, key, ...)
        end
        local v = stateModule.vehicle
        if v ~= nil and v.ad ~= nil then
            local ok, text = FarmPilotCall(xmlFile.getValue, xmlFile, key .. "#fpUnloaderPick")
            v.ad.fpUnloaderPick = ok and ADUnloaderPick.fromString(text) or nil
        end
    end
end
