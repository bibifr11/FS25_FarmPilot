-- ============================================================================================================
-- FarmPilot : FieldWorkTaskRootGuard.lua
-- Arracheuse (plan parcours seul, FieldPlanCourse.lua) : deux garde-fous de conduite.
-- 20/12/2026 (Varitron champ 56, 11:40 : manœuvre d'angle vide au point 1594, coin 1595 laissé derrière la coupe,
-- 264 m tout droit outil levé, sortie du champ, arrêt contre un arbre dans le champ voisin)
--
-- Règles :
-- 1) COIN DERRIÈRE LA COUPE : juste après un repère de manœuvre (liveTurn), le point visé est derrière la coupe
--    (plus de BEHIND m, dans le sens de la machine) : le point n'est jamais atteint ; le plan reprend au point
--    suivant par un raccord calculé sur place (startJoin), jamais tout droit ; une fois par repère ;
-- 2) HORS DU CHAMP : sur une ligne, une manœuvre ou un recul, le tracteur ET la coupe hors du champ et de sa
--    bordure permise (GM:onField) pendant OUT_MS, hors tracé d'entrée du plan (points rootEntry / entryBack) et
--    hors raccord (entrée depuis la route, reprise) :
--    ARRÊT NET, outil levé, sur place ; message au joueur (opts.onBlocked) ; plus rien ne bouge jusqu'au
--    redémarrage par le joueur ;
-- - jamais pour une autre machine que l'arracheuse ; journal privé [FP-Plan].
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask:update et :getInfoText.
-- Chargé par register.lua après FieldWorkTaskAngleSignal.lua.
-- ============================================================================================================

FieldWorkTaskRootGuard = {}
local RG = FieldWorkTaskRootGuard

RG.ON = true
RG.BEHIND = 2.0      -- m : point visé derrière la coupe
RG.OUT_MS = 1000     -- ms hors du champ avant l'arrêt
RG.CHECK_MS = 200    -- ms entre deux lectures
RG.STATES = { rang = true, manoeuvre = true, recul = true }
RG.HUD = "Hors du champ : arrêt"

local sqrt, max = math.sqrt, math.max

local function log(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    print("[FP-Plan] " .. (ok and text or tostring(fmt)))
end

function RG.applies(task)
    if not RG.ON or task.plan == nil or task.plan.courseOnly ~= true or task.wps == nil or task.io == nil then
        return false
    end
    if task.fpGuardRoot == nil then
        task.fpGuardRoot = ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
            and ADFieldWorkMode.isRootHarvester(task.vehicle, false) == true or false
    end
    return task.fpGuardRoot
end

-- coupe : devant le tracteur, dans son axe
local function cutPose(task)
    local x, z, hx, hz = task.io:tractorPose()
    local ahead = task.geo ~= nil and max(0, -(task.geo.behind or 0)) or 0
    return x + (hx or 0) * ahead, z + (hz or 0) * ahead, hx or 0, hz or 0, x, z
end

-- 1) point visé derrière la coupe juste après un repère de manœuvre ; true si le raccord est lancé
function RG.cornerBehind(task)
    local i = task.idx or 1
    local w, prev = task.wps[i], task.wps[i - 1]
    if w == nil or prev == nil or not prev.liveTurn or task.state ~= "rang" or task.joinIdx ~= nil or task.fpGuardCorner == i then
        return false
    end
    local cx, cz, hx, hz = cutPose(task)
    local along = (w.x - cx) * hx + (w.z - cz) * hz
    if along > -RG.BEHIND then
        return false
    end
    task.fpGuardCorner = i
    local j = task:joinIndexFrom(i + 1)
    log("%s : point %d derrière la coupe (%.1f m) après la manœuvre du repère %d : jamais atteint, plan repris au point %s par un raccord calculé sur place",
        task:name(), i, -along, i - 1, tostring(j))
    task:resetDriving()
    task:startJoin(j, nil, "coin derrière la coupe")
    return true
end

-- 2) hors du champ et de sa bordure ; true = arrêt
function RG.outside(task, dt, now)
    -- raccord en cours (entrée dans le champ depuis la route, reprise) : chemin voulu
    if not RG.STATES[task.state] or task.joinIdx ~= nil or (task.leg ~= nil and (task.leg.entryBack or task.leg.virtual)) then
        task.fpGuardOutAt = nil
        return false
    end
    local i = math.min(task.idx or 1, #task.wps)
    for _, k in ipairs({ i, i - 1 }) do
        local w = task.wps[k]
        if w ~= nil and (w.rootEntry or w.entryBack) then
            task.fpGuardOutAt = nil
            return false
        end
    end
    local cx, cz, _, _, x, z = cutPose(task)
    if task.io:onField(x, z) or task.io:onField(cx, cz) then
        task.fpGuardOutAt = nil
        return false
    end
    task.fpGuardOutAt = task.fpGuardOutAt or now
    if now - task.fpGuardOutAt < RG.OUT_MS then
        return false
    end
    task.fpGuardStop = { x = x, z = z, idx = i, state = task.state }
    log("%s : HORS DU CHAMP et de sa bordure (tracteur (%.1f, %.1f), coupe (%.1f, %.1f)) en %s au point %d : ARRÊT NET, outil levé ; redémarrer à la main",
        task:name(), x, z, cx, cz, tostring(task.state), i)
    if task.toolCmd == "down" and task.toolUp ~= nil then
        task:toolUp("hors du champ", i)
    end
    task.leg = nil
    task.queue = {}
    task.blockedReal = true -- [FP alerte-vraiment-bloque] arrêt définitif : message tout de suite
    task:setState("bloque")
    task.io:hold(dt)
    if task.opts ~= nil and task.opts.onBlocked ~= nil then
        pcall(task.opts.onBlocked, task.vehicle, "hors du champ : arrêt")
    end
    return true
end

function RG.update(task, dt)
    if task.fpGuardStop ~= nil then
        task.io:hold(dt)
        return true
    end
    if not RG.applies(task) then
        return false
    end
    local now = task.io:now()
    if now - (task.fpGuardAt or -1e9) < RG.CHECK_MS then
        return false
    end
    task.fpGuardAt = now
    if RG.outside(task, dt, now) then
        return true
    end
    RG.cornerBehind(task)
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes de FieldWorkTask (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil and not RG.wrapped then
    RG.wrapped = true
    local baseUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt)
        if not self.aborted and self.io ~= nil then
            local ok, stop = pcall(RG.update, self, dt)
            if not ok then
                if not self.fpGuardErr then
                    self.fpGuardErr = true
                    log("garde-fou arracheuse : erreur (%s)", tostring(stop))
                end
            elseif stop then
                return
            end
        end
        return baseUpdate(self, dt)
    end

    local baseInfo = FieldWorkTask.getInfoText
    function FieldWorkTask:getInfoText()
        if self.fpGuardStop ~= nil then
            return RG.HUD
        end
        return baseInfo(self)
    end
end

return RG
