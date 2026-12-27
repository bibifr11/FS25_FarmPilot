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
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.DeliverJobs = fpp -- [morceau]
fpp.safe, fpp.nameOf = safe, nameOf -- [morceau]
source(Utils.getFilename("scripts/Manager/DeliverJobsStock.lua", g_currentModDirectory)) -- stocks, points de vente et prix -- [morceau]
source(Utils.getFilename("scripts/Manager/DeliverJobsPick.lua", g_currentModDirectory)) -- choix de la livraison et de la remorque -- [morceau]
source(Utils.getFilename("scripts/Manager/DeliverJobsHud.lua", g_currentModDirectory)) -- affichage et boutons du HUD -- [morceau]
source(Utils.getFilename("scripts/Manager/DeliverJobsTask.lua", g_currentModDirectory)) -- départ, échange, attente et arrêt -- [morceau]
