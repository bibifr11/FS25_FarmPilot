-- ============================================================================================================
-- FarmPilot : FarmPilotLogSwitches.lua
-- Interrupteurs de logs par catégorie, dans la page debug d'AutoDrive (comme les canaux debug d'AutoDrive).
--
-- Règle :
-- - une ligne de suivi ([AD-...], [FarmPilot ...], [AutoDriveSync], [carte], [intersection]) appartient à une
--   catégorie, trouvée par son étiquette (TAGS) ; elle n'est gardée que si sa catégorie est allumée ;
-- - catégorie allumée : la ligne va dans log.txt, ou dans les traces privées quand leur interrupteur est posé
--   (FarmPilotTraces.lua) ;
-- - les lignes d'erreur passent toujours (filtre du log, FarmPilotLogFilter.lua) ;
-- - tout coupé par défaut ; version de test (scripts/TestLogs présent, traces privées posées) : à chaque nouvelle
--   version, seules les catégories en chantier (ADTestLogs.WORK_LOGS, TestLogs.lua) sont allumées ;
-- - le choix est gardé dans FILE (dossier modSettings du mod), pour toutes les parties.
--
-- Branché par : FarmPilotLogFilter.lua (print du mod), FarmPilotTraces.lua (ADTraces.add),
-- TestLogs.lua (sections), DebugSettingsPage.lua + gui/debugSettingsPage.xml (boutons), register.lua.
-- ============================================================================================================

ADLogSwitches = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADLogSwitches.FILE = "FarmPilot_logs.xml"

-- catégorie -> bit ; l10n du bouton : gui_fp_log_<nom> (01/12 : une catégorie par sujet, puis une par machine)
ADLogSwitches.CATS = {
    plan = 1,
    entree = 2,
    demitours = 4,
    strict = 8,
    reprise = 16,
    moissonneuse = 32,
    barre = 64,
    bennes = 128,
    routes = 256,
    croisements = 512,
    obstacles = 1024,
    feux = 2048,
    vitesse = 4096,
    livraison = 8192,
    autonome = 16384,
    silo = 32768,
    chargeur = 65536,
    masses = 131072,
    outils = 262144,
    interface = 524288,
    divers = 1048576,
    ensileuse = 2097152, -- machine
    arracheuse = 4194304, -- machine
    capteurs = 8388608, -- capteurs FarmPilot (avant/arrière, vigne) : affichage en jeu + lignes [FP-Capteur] ; coupé par défaut
}
ADLogSwitches.ALL = 16777215

-- étiquette de la ligne -> catégorie ; étiquette inconnue : « divers »
ADLogSwitches.TAGS = {
    { "^FP%-Plan", "plan" },
    { "^AD%-Carte", "plan" },
    { "^AD%-Entree", "entree" },
    { "^AD%-Culture", "entree" },
    { "^AD%-DemiTour", "demitours" },
    { "^AD%-Tour", "demitours" },
    { "^AD%-Virage", "demitours" },
    { "^AD%-Ecart", "demitours" },
    { "^AD%-Strict", "strict" },
    { "^FarmPilot Reprise", "reprise" },
    { "^AD%-Coupe", "moissonneuse" },
    { "^AD%-Barre", "barre" },
    { "^AD%-Place", "barre" },
    { "^AD%-Diag", "barre" },
    { "^Barre", "barre" },
    { "^AD%-Poursuite", "bennes" },
    { "^AD%-Suivi", "bennes" },
    { "^AD%-File", "bennes" },
    { "^AD%-Fin", "bennes" },
    { "^AD%-Chantier", "bennes" },
    { "^AD%-Bande", "bennes" },
    { "^AD%-Vider", "bennes" },
    { "^AD%-Pousse", "bennes" },
    { "^AD%-Degage", "bennes" },
    { "^AD%-Coince", "bennes" },
    { "^AD%-Repli", "bennes" },
    { "^AD%-Exit", "bennes" },
    { "^AD%-Width", "bennes" },
    { "^FarmPilot Déchargement", "bennes" },
    { "^AD%-Route", "routes" },
    { "^FarmPilot Routes", "routes" },
    { "^AD%-Start", "routes" },
    { "^AD%-AutreChamp", "routes" },
    { "^AD%-Detour", "routes" },
    { "^carte", "routes" },
    { "^intersection", "routes" },
    { "^AD%-Croise", "croisements" },
    { "^AD%-Passage", "croisements" },
    { "^AD%-Yield", "croisements" },
    { "^AD%-Arret", "croisements" },
    { "^FP%-Capteur", "capteurs" },
    { "^AD%-Obst", "obstacles" },
    { "^AD%-Poteau", "obstacles" },
    { "^AD%-Decor", "obstacles" },
    { "^FarmPilot Portails", "obstacles" },
    { "^AD%-Clignotant", "feux" },
    { "^FP%-Feux", "feux" },
    { "^FP%-Sol", "vitesse" },
    { "^AD%-Vitesse", "vitesse" },
    { "^FarmPilot Pneus", "vitesse" },
    { "^FP%-Boite", "vitesse" },
    { "^FarmPilot Livraison", "livraison" },
    { "^FarmPilot Niveaux", "livraison" },
    { "^FarmPilot Plein", "livraison" },
    { "^FarmPilot Remorque", "livraison" },
    { "^FarmPilot Autonome", "autonome" },
    { "^FarmPilot Échange", "autonome" },
    { "^FP%-Silo", "silo" },
    { "^FarmPilot Tass", "silo" },
    { "^FP%-Chargeur", "chargeur" },
    { "^FarmPilot Chargeur", "chargeur" },
    { "^FarmPilot Masse", "masses" },
    { "^FarmPilot Presse", "outils" },
    { "^FarmPilot Balles", "outils" },
    { "^FarmPilot Bâche", "outils" },
    { "^FarmPilot Semoir", "outils" },
    { "^FarmPilot Arracheuse", "outils" },
    { "^FarmPilot Paille", "outils" },
    { "^FarmPilot Epand", "outils" },
    { "^FarmPilot Épand", "outils" },
    { "^FP%-Outils", "outils" },
    { "^FP%-Culture", "outils" },
    { "^FP%-Hud", "interface" },
    { "^FP%-Gui", "interface" },
    { "^FarmPilot Reglages", "interface" },
    { "^AD%-Affichage", "interface" },
    { "^FarmPilot Perf", "divers" },
    { "^AutoDriveSync", "divers" },
}

-- section des logs de test -> catégories (gardée si l'une est allumée ; outils_<sorte> : « outils »)
ADLogSwitches.SECTIONS = {}
for name, cats in pairs({
    plan = { "plan" },
    travail_champ = { "entree", "demitours", "strict", "reprise", "moissonneuse" },
    barre = { "moissonneuse", "barre" },
    bennes = { "bennes" },
    routes = { "routes", "obstacles" },
    croisements = { "croisements" },
    feux = { "feux" },
    vitesse_sol = { "vitesse" },
    autonome = { "livraison", "autonome", "masses" },
    silo = { "silo", "chargeur" },
    masse = { "masses" },
    outils = { "outils" },
    interface = { "interface" },
    perf = { "divers" },
    divers = { "divers" },
}) do
    ADLogSwitches.SECTIONS[name] = cats
end

-- machines : bouton coupé = toutes les lignes qui nomment une de ces machines (ou le mot) sont jetées, quel que
-- soit le sujet ; noms des véhicules relus toutes les MACHINE_REFRESH ms
ADLogSwitches.MACHINE_REFRESH = 5000
ADLogSwitches.MACHINES = {
    { name = "ensileuse", words = { "ensileuse" }, sections = { outils_ensileuse = true },
        is = function(v) return v.ad ~= nil and v.ad.isChopper == true end },
    { name = "arracheuse", words = { "arracheuse" }, sections = { outils_arracheuse = true },
        is = function(v) return ADRootHarvester ~= nil and ADRootHarvester.isRoot ~= nil and ADRootHarvester.isRoot(v) == true end },
}

-- ------------------------------------------------------------------------------------------------------------
-- Etat
-- ------------------------------------------------------------------------------------------------------------
ADLogSwitches.mask = 0
ADLogSwitches.version = nil -- version du mod, prise au chargement du fichier
if g_modManager ~= nil and g_currentModName ~= nil then
    local mod = g_modManager:getModByName(g_currentModName)
    ADLogSwitches.version = mod ~= nil and mod.version or nil
end
ADLogSwitches.loaded = false
ADLogSwitches.adBlock = false -- (01/12) bloc « Logs AutoDrive » de la page debug
ADLogSwitches.tagCat = {} -- étiquette déjà vue -> bit (cache)

-- ------------------------------------------------------------------------------------------------------------
-- Fichier
-- ------------------------------------------------------------------------------------------------------------
local function folder()
    if AutoDrive == nil or AutoDrive.getModSettingsFolder == nil then
        return nil
    end
    return AutoDrive.getModSettingsFolder()
end

-- lu une fois, au premier besoin (le dossier n'est connu qu'une fois AutoDrive chargé)
function ADLogSwitches.load()
    if ADLogSwitches.loaded then
        return
    end
    local dir = folder()
    if dir == nil or fileExists == nil then
        return
    end
    ADLogSwitches.loaded = true
    local path = dir .. ADLogSwitches.FILE
    local savedVersion = nil
    if fileExists(path) then
        local xml = loadXMLFile("FarmPilotLogs", path)
        if xml ~= nil and xml ~= 0 then
            ADLogSwitches.mask = getXMLInt(xml, "logs#mask") or 0
            ADLogSwitches.adBlock = getXMLBool(xml, "logs#autodrive") == true
            savedVersion = getXMLString(xml, "logs#version")
            delete(xml)
        end
    end
    -- (01/12) version de test avec traces privées : à chaque nouvelle version, seules les catégories en chantier
    -- (ADTestLogs.WORK_LOGS) sont allumées ; les clics restent gardés jusqu'à la version suivante
    if ADTestLogs ~= nil and ADTestLogs.WORK_LOGS ~= nil and ADLogSwitches.version ~= nil and savedVersion ~= ADLogSwitches.version and fileExists(dir .. "FarmPilot_traces.txt") then
        local mask = 0
        for _, name in ipairs(ADTestLogs.WORK_LOGS) do
            local bit = ADLogSwitches.CATS[name]
            if bit ~= nil and mask % (bit * 2) < bit then
                mask = mask + bit
            end
        end
        ADLogSwitches.mask = mask
        FarmPilotCall(ADLogSwitches.save)
    end
end

function ADLogSwitches.save()
    local dir = folder()
    if dir == nil or createXMLFile == nil then
        return
    end
    createFolder(dir)
    local xml = createXMLFile("FarmPilotLogs", dir .. ADLogSwitches.FILE, "logs")
    if xml == nil or xml == 0 then
        return
    end
    setXMLInt(xml, "logs#mask", ADLogSwitches.mask)
    setXMLBool(xml, "logs#autodrive", ADLogSwitches.adBlock == true)
    setXMLString(xml, "logs#version", ADLogSwitches.version or "")
    saveXMLFile(xml)
    delete(xml)
end

-- ------------------------------------------------------------------------------------------------------------
-- Boutons
-- ------------------------------------------------------------------------------------------------------------
function ADLogSwitches.isSet(bit)
    ADLogSwitches.load()
    if bit == ADLogSwitches.ALL then
        return ADLogSwitches.mask == ADLogSwitches.ALL
    end
    return bit > 0 and ADLogSwitches.mask % (bit * 2) >= bit
end

-- bloc « Logs AutoDrive » : allumé aussi si un canal AutoDrive (autre que Poursuite) est déjà coché
function ADLogSwitches.getAdBlock()
    ADLogSwitches.load()
    if not ADLogSwitches.adBlock and AutoDrive ~= nil and AutoDrive.DC_CHASEDISPLAY ~= nil then
        local mask = AutoDrive.currentDebugChannelMask or 0
        local chase = AutoDrive.DC_CHASEDISPLAY
        if mask - (mask % (chase * 2) >= chase and chase or 0) > 0 then
            ADLogSwitches.adBlock = true
        end
    end
    return ADLogSwitches.adBlock
end

-- coupé : tous les canaux AutoDrive sont coupés, sauf Poursuite (affichage, pas des logs)
function ADLogSwitches.setAdBlock(on)
    ADLogSwitches.load()
    ADLogSwitches.adBlock = on == true
    if not ADLogSwitches.adBlock and AutoDrive ~= nil and AutoDrive.DC_CHASEDISPLAY ~= nil then
        local mask = AutoDrive.currentDebugChannelMask or 0
        local chase = AutoDrive.DC_CHASEDISPLAY
        AutoDrive.currentDebugChannelMask = mask % (chase * 2) >= chase and chase or 0
    end
    FarmPilotCall(ADLogSwitches.save)
end

-- un clic : la catégorie (ou tout) change d'état
function ADLogSwitches.toggle(bit)
    ADLogSwitches.load()
    if bit == ADLogSwitches.ALL then
        ADLogSwitches.mask = ADLogSwitches.isSet(bit) and 0 or ADLogSwitches.ALL
    elseif ADLogSwitches.isSet(bit) then
        ADLogSwitches.mask = ADLogSwitches.mask - bit
    else
        ADLogSwitches.mask = ADLogSwitches.mask + bit
    end
    FarmPilotCall(ADLogSwitches.save)
end

-- ------------------------------------------------------------------------------------------------------------
-- Tri des lignes
-- ------------------------------------------------------------------------------------------------------------
local function catOfTag(tag)
    local bit = ADLogSwitches.tagCat[tag]
    if bit == nil then
        bit = ADLogSwitches.CATS.divers
        for _, r in ipairs(ADLogSwitches.TAGS) do
            if string.find(tag, r[1]) then
                bit = ADLogSwitches.CATS[r[2]]
                break
            end
        end
        ADLogSwitches.tagCat[tag] = bit
    end
    return bit
end

-- (01/12) noms des véhicules de chaque machine (relus toutes les MACHINE_REFRESH ms)
local machineNames = {}
local machineRead = nil

local function refreshMachines()
    local now = g_time or 0
    if machineRead ~= nil and now >= machineRead and now - machineRead < ADLogSwitches.MACHINE_REFRESH then
        return
    end
    machineRead = now
    machineNames = {}
    local vs = g_currentMission ~= nil and g_currentMission.vehicleSystem ~= nil and g_currentMission.vehicleSystem.vehicles or nil
    if vs == nil then
        return
    end
    for _, m in ipairs(ADLogSwitches.MACHINES) do
        local list = {}
        for _, v in pairs(vs) do
            local ok, yes = pcall(m.is, v)
            if ok and yes then
                if v.getName ~= nil then
                    list[#list + 1] = tostring(v:getName())
                end
                if v.getFullName ~= nil then
                    list[#list + 1] = tostring(v:getFullName())
                end
            end
        end
        machineNames[m.name] = list
    end
end

-- true si la ligne parle d'une machine dont le bouton est coupé
local function machineCut(text)
    local lower = nil
    for _, m in ipairs(ADLogSwitches.MACHINES) do
        if not ADLogSwitches.isSet(ADLogSwitches.CATS[m.name]) then
            lower = lower or string.lower(text)
            for _, w in ipairs(m.words) do
                if string.find(lower, w, 1, true) then
                    return true
                end
            end
            refreshMachines()
            for _, n in ipairs(machineNames[m.name] or {}) do
                if n ~= "" and string.find(text, n, 1, true) then
                    return true
                end
            end
        end
    end
    return false
end

-- true si la ligne de suivi est à garder (sa catégorie est allumée)
function ADLogSwitches.allows(text)
    ADLogSwitches.load()
    local mask = ADLogSwitches.mask
    if mask == 0 then
        return false
    end
    if mask == ADLogSwitches.ALL then
        return true
    end
    -- « [AD-Route] … », « [FarmPilot Autonome] [Masses] … », « AutoDrive : [carte] … »
    local tag = string.match(text, "^%[([^%]]+)%]") or string.match(text, "^AutoDrive : %[([^%]]+)%]") or ""
    local keep
    if string.find(text, "^%[[^%]]+%] %[[Mm]asse") then
        keep = ADLogSwitches.isSet(ADLogSwitches.CATS.masses) -- « [FarmPilot Autonome] [Masses] … »
    else
        keep = ADLogSwitches.isSet(catOfTag(tag))
    end
    return keep and not machineCut(text)
end

-- true si la section des logs de test est à garder (« erreurs » : toujours)
function ADLogSwitches.allowsSection(section)
    if section == "erreurs" then
        return true
    end
    for _, m in ipairs(ADLogSwitches.MACHINES) do
        if m.sections[section] and not ADLogSwitches.isSet(ADLogSwitches.CATS[m.name]) then
            return false
        end
    end
    ADLogSwitches.load()
    local mask = ADLogSwitches.mask
    if mask == ADLogSwitches.ALL then
        return true
    end
    if mask == 0 then
        return false
    end
    local cats = ADLogSwitches.SECTIONS[section]
    if cats == nil then
        cats = string.find(section, "^outils") and ADLogSwitches.SECTIONS.outils or ADLogSwitches.SECTIONS.divers
    end
    for _, cat in ipairs(cats) do
        if ADLogSwitches.isSet(ADLogSwitches.CATS[cat]) then
            return true
        end
    end
    return false
end
