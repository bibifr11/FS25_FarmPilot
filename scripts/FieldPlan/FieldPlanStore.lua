-- ============================================================================================================
-- FarmPilot : FieldPlanStore.lua
-- Plans de champ mémorisés : un plan par champ + outil(s), gardé dans la partie (17/11/2026).
--
-- Règles :
-- - Un plan unique par champ + outil(s) (clé FPPlanStore.key), sauvegardé dans le fichier FILE_NAME du dossier de
--   la partie, chargé avec la partie et écrit à sa sauvegarde. Repris À L'IDENTIQUE au rechargement : le plan est
--   rangé en mémoire sous la forme exacte qu'il aura une fois relu (coordonnées au centimètre, drapeaux en booléens).
-- - Plan complet : réglages + toutes ses données (angle, empreinte, couverture, avertissements, fourrières) + les
--   points de chaque véhicule sous forme compacte (« x,z,sorte,rang,drapeaux » en centimètres).
-- - Multijoueur : seul le serveur écrit le fichier ; un client garde le plan en mémoire et le signale
--   (synchronisation prévue plus tard).
-- - Totalement séparé de Courseplay : aucun fichier ni réglage de Courseplay n'est lu ou écrit.
--
-- API : FPPlanStore.key(fieldId, toolIds) -> clé ; FPPlanStore.get(key) -> plan, settings (ou nil) ;
--       FPPlanStore.put(key, plan, settings) -> plan rangé ; FPPlanStore.remove(key) ;
--       FPPlanStore.loadFromXml() / FPPlanStore.saveToXml() / FPPlanStore.reset().
--
-- Branché par : register.lua (liste des fichiers FieldPlan) ; AutoDrive:saveSavegame (AutoDrive.lua, une ligne :
-- écriture avec la partie) ; FieldPlanPreview.lua (chargement avec la carte, commande fpPlan save, reprise du plan).
-- ============================================================================================================

FPPlanStore = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPPlanStore.FILE_NAME = "FarmPilot_Plans.xml"
FPPlanStore.ROOT = "farmPilotPlans"
FPPlanStore.FORMAT = 1          -- version du fichier
FPPlanStore.CHUNK = 400         -- points par élément XML (attributs de taille raisonnable)
FPPlanStore.FLAG_LOWER = 1
FPPlanStore.FLAG_RAISE = 2
FPPlanStore.FLAG_REVERSE = 4

FPPlanStore.entries = {}        -- clé -> { key, plan, settings }
FPPlanStore.loaded = false
FPPlanStore.clientWarned = false

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end

-- centimètre : la même opération en mémoire et à la relecture donne le même nombre
local function cm(v)
    return math.floor(v * 100 + 0.5)
end

local function roundCm(v)
    return cm(v) / 100
end

-- nombre exact en texte (relu à l'identique par tonumber)
local function numText(v)
    if v == math.floor(v) and math.abs(v) < 1e15 then
        return string.format("%d", v)
    end
    -- le texte le plus court qui redonne exactement le même nombre
    for digits = 15, 16 do
        local t = string.format("%." .. digits .. "g", v)
        if tonumber(t) == v then
            return t
        end
    end
    return string.format("%.17g", v)
end

local function isFiniteNumber(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- texte sans les séparateurs du format compact
local function escape(s)
    return (string.gsub(s, "[%%,;=]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

local function unescape(s)
    return (string.gsub(s, "%%(%x%x)", function(h)
        return string.char(tonumber(h, 16))
    end))
end

-- découpe en gardant les champs vides (« a,,b » -> 3 champs)
local function split(s, sep)
    local out = {}
    local start = 1
    while true do
        local i = string.find(s, sep, start, true)
        if i == nil then
            out[#out + 1] = string.sub(s, start)
            return out
        end
        out[#out + 1] = string.sub(s, start, i - 1)
        start = i + 1
    end
end

local function sortedKeys(t)
    local keys = {}
    for k, _ in pairs(t) do
        if type(k) == "string" or type(k) == "number" then
            keys[#keys + 1] = k
        end
    end
    table.sort(keys, function(a, b)
        local ta, tb = type(a), type(b)
        if ta ~= tb then
            return ta == "number"
        end
        return a < b
    end)
    return keys
end

local function isServer()
    return g_server ~= nil or g_client == nil
end

local function savegameFile()
    if g_currentMission == nil or g_currentMission.missionInfo == nil then
        return nil
    end
    local path = g_currentMission.missionInfo.savegameDirectory
    if path == nil then
        return nil
    end
    return path .. "/" .. FPPlanStore.FILE_NAME
end

-- ------------------------------------------------------------------------------------------------------------
-- Forme rangée du plan (identique avant et après la sauvegarde)
-- ------------------------------------------------------------------------------------------------------------
local WP_KNOWN = {x = true, z = true, kind = true, row = true, lower = true, raise = true, reverse = true}

-- copie d'une valeur simple ou d'une table (nombres non finis et fonctions écartés)
local function copyValue(v)
    local t = type(v)
    if t == "number" then
        return isFiniteNumber(v) and v or nil
    elseif t == "string" or t == "boolean" then
        return v
    elseif t == "table" then
        local c = {}
        for k, x in pairs(v) do
            if type(k) == "string" or type(k) == "number" then
                c[k] = copyValue(x)
            end
        end
        return c
    end
    return nil
end

local function normPoint(p)
    return {x = roundCm(p.x or 0), z = roundCm(p.z or 0)}
end

local function normWaypoint(w)
    local n = {
        x = roundCm(w.x or 0),
        z = roundCm(w.z or 0),
        kind = type(w.kind) == "string" and w.kind or "row",
        row = isFiniteNumber(w.row) and w.row or nil,
        lower = w.lower == true,
        raise = w.raise == true,
        reverse = w.reverse == true
    }
    for k, v in pairs(w) do
        local t = type(v)
        if type(k) == "string" and not WP_KNOWN[k] and (t == "string" or t == "boolean" or isFiniteNumber(v)) then
            n[k] = v
        end
    end
    -- [FP Vigne-demi-tour-plan-range] demi-tour prévu (aperçu) gardé en mémoire avec le plan rangé : il est roulé tel quel
    -- en vigne (FieldWorkTaskObstacle.lua) ; écrit aussi dans le fichier (encodeWaypoint)
    if type(w.preview) == "table" then
        local pv = {}
        for _, q in ipairs(w.preview) do
            if type(q) == "table" and isFiniteNumber(q.x) and isFiniteNumber(q.z) then
                pv[#pv + 1] = { x = q.x, z = q.z, tx = isFiniteNumber(q.tx) and q.tx or nil, tz = isFiniteNumber(q.tz) and q.tz or nil,
                    reverse = q.reverse == true }
            end
        end
        n.preview = pv
    end
    return n
end

-- plan -> forme rangée : fourrières et points au centimètre, le reste copié tel quel
function FPPlanStore.normalize(plan)
    local out = {}
    for k, v in pairs(plan) do
        if k ~= "perVehicle" and k ~= "headlands" and (type(k) == "string" or type(k) == "number") then
            out[k] = copyValue(v)
        end
    end
    out.headlands = {}
    for i, ring in ipairs(plan.headlands or {}) do
        local r = {}
        for j, p in ipairs(ring) do
            r[j] = normPoint(p)
        end
        out.headlands[i] = r
    end
    out.perVehicle = {}
    for id, pv in pairs(plan.perVehicle or {}) do
        local v = {}
        for k, x in pairs(pv) do
            if k ~= "waypoints" and type(k) == "string" then
                v[k] = copyValue(x)
            end
        end
        v.waypoints = {}
        for j, w in ipairs(pv.waypoints or {}) do
            v.waypoints[j] = normWaypoint(w)
        end
        out.perVehicle[tostring(id)] = v
    end
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- Format compact des points
-- ------------------------------------------------------------------------------------------------------------
local function encodeWaypoint(w)
    local flags = 0
    if w.lower then flags = flags + FPPlanStore.FLAG_LOWER end
    if w.raise then flags = flags + FPPlanStore.FLAG_RAISE end
    if w.reverse then flags = flags + FPPlanStore.FLAG_REVERSE end
    local parts = {
        numText(cm(w.x)), numText(cm(w.z)), escape(w.kind), w.row ~= nil and numText(w.row) or "", tostring(flags)
    }
    for _, k in ipairs(sortedKeys(w)) do
        if type(k) == "string" and not WP_KNOWN[k] then
            local v = w[k]
            local t = type(v)
            if t == "number" then
                parts[#parts + 1] = escape(k) .. "=n" .. numText(v)
            elseif t == "boolean" then
                parts[#parts + 1] = escape(k) .. "=b" .. (v and "1" or "0")
            elseif t == "string" then
                parts[#parts + 1] = escape(k) .. "=s" .. escape(v)
            elseif t == "table" and k == "preview" then
                -- [FP Vigne-demi-tour-plan-fichier] demi-tour prévu écrit aussi dans le fichier (relu après un
                -- chargement de partie) : points « x:z:tx:tz:recul » au cm, séparés par « / »
                local pts = {}
                for _, q in ipairs(v) do
                    if type(q) == "table" and isFiniteNumber(q.x) and isFiniteNumber(q.z) then
                        pts[#pts + 1] = string.format("%s:%s:%s:%s:%d", numText(cm(q.x)), numText(cm(q.z)),
                            isFiniteNumber(q.tx) and numText(cm(q.tx)) or "", isFiniteNumber(q.tz) and numText(cm(q.tz)) or "", q.reverse and 1 or 0)
                    end
                end
                if #pts > 0 then
                    parts[#parts + 1] = "preview=p" .. table.concat(pts, "/")
                end
            end
        end
    end
    return table.concat(parts, ",")
end

local function decodeWaypoint(token)
    local f = split(token, ",")
    local flags = tonumber(f[5]) or 0
    local w = {
        x = (tonumber(f[1]) or 0) / 100,
        z = (tonumber(f[2]) or 0) / 100,
        kind = unescape(f[3] or "row"),
        row = f[4] ~= nil and f[4] ~= "" and tonumber(f[4]) or nil,
        lower = bit32.band(flags, FPPlanStore.FLAG_LOWER) ~= 0,
        raise = bit32.band(flags, FPPlanStore.FLAG_RAISE) ~= 0,
        reverse = bit32.band(flags, FPPlanStore.FLAG_REVERSE) ~= 0
    }
    for i = 6, #f do
        local k, t, v = string.match(f[i], "^(.-)=(%a)(.*)$")
        if k ~= nil then
            k = unescape(k)
            if t == "n" then
                w[k] = tonumber(v)
            elseif t == "b" then
                w[k] = v == "1"
            elseif t == "s" then
                w[k] = unescape(v)
            elseif t == "p" then
                local pv = {}
                for q in string.gmatch(v, "[^/]+") do
                    local x, z, tx, tz, r = string.match(q, "^([^:]*):([^:]*):([^:]*):([^:]*):(%d)$")
                    if tonumber(x) ~= nil and tonumber(z) ~= nil then
                        pv[#pv + 1] = { x = tonumber(x) / 100, z = tonumber(z) / 100, tx = tonumber(tx) ~= nil and tonumber(tx) / 100 or nil,
                            tz = tonumber(tz) ~= nil and tonumber(tz) / 100 or nil, reverse = r == "1" }
                    end
                end
                w[k] = pv
            end
        end
    end
    return w
end

local function encodePoint(p)
    return numText(cm(p.x)) .. "," .. numText(cm(p.z))
end

local function decodePoint(token)
    local f = split(token, ",")
    return {x = (tonumber(f[1]) or 0) / 100, z = (tonumber(f[2]) or 0) / 100}
end

-- liste -> éléments base.d(i)#v de CHUNK jetons séparés par « ; »
local function writeChunks(xml, base, list, encode)
    local n, chunk, buf = 0, 0, {}
    for i, item in ipairs(list) do
        buf[#buf + 1] = encode(item)
        n = n + 1
        if #buf >= FPPlanStore.CHUNK or i == #list then
            setXMLString(xml, string.format("%s.d(%d)#v", base, chunk), table.concat(buf, ";"))
            chunk = chunk + 1
            buf = {}
        end
    end
    setXMLInt(xml, base .. "#n", n)
end

local function readChunks(xml, base, decode)
    local list = {}
    local i = 0
    while true do
        local s = getXMLString(xml, string.format("%s.d(%d)#v", base, i))
        if s == nil then
            break
        end
        if s ~= "" then
            for _, token in ipairs(split(s, ";")) do
                list[#list + 1] = decode(token)
            end
        end
        i = i + 1
    end
    return list
end

-- ------------------------------------------------------------------------------------------------------------
-- Format général (réglages, données du plan) : <v k="nom" t="n|s|b|t" v="..."> imbriqués
-- ------------------------------------------------------------------------------------------------------------
local function writeValue(xml, base, value)
    local i = 0
    for _, k in ipairs(sortedKeys(value)) do
        local v = value[k]
        local t = type(v)
        local key = string.format("%s.v(%d)", base, i)
        local written = true
        if t == "number" and isFiniteNumber(v) then
            setXMLString(xml, key .. "#t", "n")
            setXMLString(xml, key .. "#v", numText(v))
        elseif t == "string" then
            setXMLString(xml, key .. "#t", "s")
            setXMLString(xml, key .. "#v", v)
        elseif t == "boolean" then
            setXMLString(xml, key .. "#t", "b")
            setXMLString(xml, key .. "#v", v and "1" or "0")
        elseif t == "table" then
            setXMLString(xml, key .. "#t", "t")
            writeValue(xml, key, v)
        else
            written = false
        end
        if written then
            if type(k) == "number" then
                setXMLString(xml, key .. "#kn", numText(k))
            else
                setXMLString(xml, key .. "#k", k)
            end
            i = i + 1
        end
    end
end

local function readValue(xml, base)
    local out = {}
    local i = 0
    while true do
        local key = string.format("%s.v(%d)", base, i)
        local t = getXMLString(xml, key .. "#t")
        if t == nil then
            break
        end
        local k = getXMLString(xml, key .. "#k")
        if k == nil then
            k = tonumber(getXMLString(xml, key .. "#kn") or "")
        end
        local raw = getXMLString(xml, key .. "#v")
        local v = nil
        if t == "n" then
            v = tonumber(raw or "")
        elseif t == "s" then
            v = raw or ""
        elseif t == "b" then
            v = raw == "1"
        elseif t == "t" then
            v = readValue(xml, key)
        end
        if k ~= nil and v ~= nil then
            out[k] = v
        end
        i = i + 1
    end
    return out
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales : clé, lecture, rangement
-- ------------------------------------------------------------------------------------------------------------
-- clé « champ|outil1+outil2 » (outils triés : même équipe = même clé, quel que soit l'ordre)
function FPPlanStore.key(fieldId, toolIds)
    local tools = {}
    if type(toolIds) == "table" then
        for _, id in ipairs(toolIds) do
            tools[#tools + 1] = tostring(id)
        end
    elseif toolIds ~= nil then
        tools[1] = tostring(toolIds)
    end
    table.sort(tools)
    return tostring(fieldId) .. "|" .. table.concat(tools, "+")
end

-- plan, settings rangés sous cette clé (nil si aucun)
function FPPlanStore.get(key)
    FPPlanStore.loadFromXml()
    local e = FPPlanStore.entries[key]
    if e == nil then
        return nil
    end
    return e.plan, e.settings
end

-- range le plan (forme rangée) et ses réglages ; écrit avec la prochaine sauvegarde de la partie
function FPPlanStore.put(key, plan, settings)
    if type(key) ~= "string" or type(plan) ~= "table" then
        return nil
    end
    FPPlanStore.loadFromXml()
    local stored = FPPlanStore.normalize(plan)
    local copy = copyValue(settings or {})
    FPPlanStore.entries[key] = {key = key, plan = stored, settings = copy}
    local count = 0
    for _, pv in pairs(stored.perVehicle) do
        count = count + #pv.waypoints
    end
    trace("plan rangé « %s » : %d points, angle %s", key, count, tostring(stored.angle))
    if not isServer() and not FPPlanStore.clientWarned then
        FPPlanStore.clientWarned = true
        trace("client multijoueur : plan gardé en mémoire seulement, le serveur seul écrit %s (synchro à venir)", FPPlanStore.FILE_NAME)
    end
    return stored
end

function FPPlanStore.remove(key)
    FPPlanStore.loadFromXml()
    FPPlanStore.entries[key] = nil
end

-- oublie tout (fermeture de la carte)
function FPPlanStore.reset()
    FPPlanStore.entries = {}
    FPPlanStore.loaded = false
    FPPlanStore.clientWarned = false
end

-- ------------------------------------------------------------------------------------------------------------
-- Fichier de la partie
-- ------------------------------------------------------------------------------------------------------------
-- lit le fichier de la partie une fois ; les plans déjà rangés en mémoire (put avant la lecture) restent prioritaires.
-- Dossier de la partie encore inconnu (nouvelle partie jamais sauvée) : rien n'est lu, on réessaiera.
function FPPlanStore.loadFromXml()
    if FPPlanStore.loaded then
        return
    end
    local file = savegameFile()
    if file == nil then
        return
    end
    FPPlanStore.loaded = true
    if not fileExists(file) then
        return
    end
    local xml = loadXMLFile("fpPlans", file)
    if xml == nil or xml == 0 then
        return
    end
    local root = FPPlanStore.ROOT
    local i = 0
    while true do
        local base = string.format("%s.plan(%d)", root, i)
        local key = getXMLString(xml, base .. "#key")
        if key == nil then
            break
        end
        local plan = readValue(xml, base .. ".data")
        plan.headlands = {}
        local h = 0
        while hasXMLProperty(xml, string.format("%s.headland(%d)", base, h)) do
            plan.headlands[h + 1] = readChunks(xml, string.format("%s.headland(%d)", base, h), decodePoint)
            h = h + 1
        end
        plan.perVehicle = {}
        local v = 0
        while true do
            local vb = string.format("%s.vehicle(%d)", base, v)
            local id = getXMLString(xml, vb .. "#id")
            if id == nil then
                break
            end
            local pv = readValue(xml, vb .. ".data")
            pv.waypoints = readChunks(xml, vb .. ".waypoints", decodeWaypoint)
            plan.perVehicle[id] = pv
            v = v + 1
        end
        if FPPlanStore.entries[key] == nil then
            FPPlanStore.entries[key] = {key = key, plan = plan, settings = readValue(xml, base .. ".settings")}
        end
        i = i + 1
    end
    delete(xml)
    trace("%d plan(s) chargé(s) depuis %s", i, FPPlanStore.FILE_NAME)
end

-- écrit tous les plans (serveur seulement), après avoir lu le fichier existant pour ne rien perdre
function FPPlanStore.saveToXml()
    FPPlanStore.loadFromXml()
    if not FPPlanStore.loaded then
        return
    end
    if not isServer() then
        trace("client multijoueur : %s non écrit (le serveur seul l'écrit)", FPPlanStore.FILE_NAME)
        return
    end
    local file = savegameFile()
    if file == nil then
        return
    end
    local keys = sortedKeys(FPPlanStore.entries)
    if #keys == 0 and not fileExists(file) then
        return -- aucun plan : pas de fichier vide
    end
    local root = FPPlanStore.ROOT
    local xml = createXMLFile("fpPlans", file, root)
    if xml == nil or xml == 0 then
        return
    end
    setXMLInt(xml, root .. "#version", FPPlanStore.FORMAT)
    for i, key in ipairs(keys) do
        local e = FPPlanStore.entries[key]
        local base = string.format("%s.plan(%d)", root, i - 1)
        setXMLString(xml, base .. "#key", key)
        writeValue(xml, base .. ".settings", e.settings or {})
        local data = {}
        for k, v in pairs(e.plan) do
            if k ~= "perVehicle" and k ~= "headlands" then
                data[k] = v
            end
        end
        writeValue(xml, base .. ".data", data)
        for h, ring in ipairs(e.plan.headlands or {}) do
            writeChunks(xml, string.format("%s.headland(%d)", base, h - 1), ring, encodePoint)
        end
        for v, id in ipairs(sortedKeys(e.plan.perVehicle or {})) do
            local pv = e.plan.perVehicle[id]
            local vb = string.format("%s.vehicle(%d)", base, v - 1)
            setXMLString(xml, vb .. "#id", tostring(id))
            local extra = {}
            for k, x in pairs(pv) do
                if k ~= "waypoints" then
                    extra[k] = x
                end
            end
            writeValue(xml, vb .. ".data", extra)
            writeChunks(xml, vb .. ".waypoints", pv.waypoints or {}, encodeWaypoint)
        end
    end
    saveXMLFile(xml)
    delete(xml)
    trace("%d plan(s) écrit(s) dans %s", #keys, FPPlanStore.FILE_NAME)
end
