-- [morceau] Hud : affichage et boutons du HUD. Suite de DeliverJobs.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADDeliverJobs = nil end -- [morceau]
local fpp = FarmPilotParts.DeliverJobs -- [morceau]
local safe = fpp.safe -- [morceau]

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
