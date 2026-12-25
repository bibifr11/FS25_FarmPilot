-- ============================================================================================================
-- FarmPilot : FieldWorkTaskEmptyEnd.lua
-- [FP-DEBUT fin-de-champ-tremie-vide]
-- Fin du champ avec notre plan, il reste de la récolte dans la trémie : la machine garde la main. Elle reste arrêtée au
-- dernier point, moteur en marche, bras (goulotte) sorti, et appelle ses bennes même sous le seuil d'appel, jusqu'à ce que
-- la trémie soit vide. La fin du champ (arrêt du conducteur, départ des bennes) vient ensuite.
-- Vu le 25/12 à 20:12:51 (1.8.1.8) : plan fini trémie à 96 %, conducteur arrêté, donc moteur coupé ; la benne est venue
-- 17 fois sous le bras et rien n'a coulé (le jeu ne vide pas une machine sans moteur, Pipe.handleDischargeRaycast).
-- L'attente est celle de la trémie pleine (FieldWorkTaskHarvest.lua, état « plein ») : même arrêt, même appel, mêmes
-- signaux pour les bennes. Seule la reprise change : trémie vide au lieu de 95 %.
-- Benne pleine avant la fin, ou aucune benne : la machine attend et l'affiche.
-- Arracheuses et moissonneuses. Jamais l'ensileuse (pas de trémie) ni la vigne (vidage en sortie de rang, à part).
-- Branché par : enveloppes de FieldWorkTask:updateEnd et :getInfoText, de FieldWorkTaskHarvest.keepForUnloader. Chargé par
-- register.lua après CombineUnloaderModeFpPlan.lua. Lignes [FP-Plan].
-- ============================================================================================================
local FH = FieldWorkTaskHarvest
if FieldWorkTask == nil or FH == nil or FH.keepForUnloader == nil or ADHarvestManager == nil or ADHarvestManager.tankLevel == nil then
    return
end

FH.END_LOG_GAP = 60000 -- ms entre deux lignes « attend d'être vidée »
FH.END_SETTLE = 5000   -- ms trémie vue vide avant la fin du champ

local log = FieldWorkTask.log

-- litres dans la trémie ; nil : pas de trémie lisible
local function litres(task)
    local m = task.io ~= nil and task.io.harvester ~= nil and task.io:harvester() or nil
    if m == nil or (m.ad ~= nil and m.ad.isChopper) then
        return nil
    end
    local ok, level = FarmPilotCall(ADHarvestManager.tankLevel, m)
    return ok and level or nil
end

-- plan fini, outil levé, récolte dans la trémie : début de l'attente ; true : la fin du plan attend
function FH.holdEndForEmpty(task)
    local h = task.harvest
    if h == nil or h.fpEndDone or task.aborted or (task.opts ~= nil and (task.opts.vineStraddle == true or task.opts.vineRows ~= nil)) then
        return false
    end
    local level = litres(task)
    if level == nil or level < ADHarvestManager.COMBINE_LAST_LOAD_MIN then
        return false
    end
    local now = task.io:now()
    h.fill = task.io:harvestFill() or h.fill or 0
    h.fpEndWait, h.fpEndEmptyAt, h.fpEndLogged = true, nil, now
    h.waiting, h.waitStart, h.waitLogged = true, now, now
    h.anticipated, h.pending, h.noPlace, h.sawDischarge, h.need = nil, false, false, nil, nil
    h.savedState, h.savedEmptyPending = "fin", task.emptyPending
    h.pipeSince = now
    task.idx = #task.wps
    task:setState("plein")
    log("%s : champ fini, trémie à %d %% (%.0f l) : elle garde la main, moteur en marche, goulotte sortie, jusqu'à trémie vide",
        task:name(), math.floor(h.fill * 100 + 0.5), level)
    return true
end

local baseEnd = FieldWorkTask.updateEnd
function FieldWorkTask:updateEnd(dt)
    if self:toolRaised() and self.toolCmd ~= "down" then
        local ok, waits = FarmPilotCall(FH.holdEndForEmpty, self)
        if ok and waits then
            self.io:hold(dt)
            return
        end
    end
    return baseEnd(self, dt)
end

-- appelée à chaque image de l'attente ; true : la machine reste
local baseKeep = FH.keepForUnloader
function FH.keepForUnloader(task, h, state, name, place)
    local keep = baseKeep(task, h, state, name, place)
    if not h.fpEndWait then
        return keep
    end
    local now = task.io:now()
    h.waitLogged = now -- la ligne « trémie pleine » ne vaut pas ici
    h.fpEndBin, h.fpEndBinName = state, name
    local level = litres(task) or 0
    if level >= ADHarvestManager.COMBINE_LAST_LOAD_MIN then
        h.fpEndEmptyAt = nil
        if now - h.fpEndLogged >= FH.END_LOG_GAP then
            h.fpEndLogged = now
            log("%s : champ fini, attend d'être vidée depuis %.0f s : trémie %d %% (%.0f l), %s", task:name(), (now - h.waitStart) / 1000,
                math.floor((h.fill or 0) * 100 + 0.5), level, state == "vide" and ("benne " .. tostring(name) .. " à sa place")
                or state == "arrive" and ("benne " .. tostring(name) .. " en route") or "pas encore de benne")
        end
        return true
    end
    h.fpEndEmptyAt = h.fpEndEmptyAt or now
    if keep or now - h.fpEndEmptyAt < FH.END_SETTLE then
        return true
    end
    h.fpEndWait, h.fpEndDone = nil, true
    log("%s : champ fini, trémie vide (%.0f l) après %.0f s : elle rend la main", task:name(), level, (now - h.waitStart) / 1000)
    return false
end

local baseInfo = FieldWorkTask.getInfoText
function FieldWorkTask:getInfoText()
    local h = self.harvest
    if h ~= nil and h.fpEndWait and h.waiting then
        return string.format("Champ fini, trémie %d %% : %s", math.floor((h.fill or 0) * 100 + 0.5),
            h.fpEndBin == "vide" and "vidage en cours" or h.fpEndBin == "arrive" and "benne en route" or "attend une benne")
    end
    return baseInfo(self)
end
-- [FP-FIN fin-de-champ-tremie-vide]
