-- ============================================================================================================
-- FarmPilot : FieldWorkTaskAngleSignal.lua
-- Arracheuse (plan parcours seul, FieldPlanCourse.lua) : SIGNAL ANGLE envoyé aux bennes.
-- 20/12/2026 (Varitron champ 56 : en bout de ligne et aux angles de fourrière, la benne qui attend reste sur le
-- passage de la machine)
--
-- Règles :
-- - repères du plan : point d'arrêt (planStop, angle droit de fourrière : « angle ») et point de manœuvre (planTurn,
--   bout de ligne, tour suivant, vers les lignes : « bout ») ; le repère liveTurn qui suit donne la raison ;
-- - la machine arrive à RANGE m (le long du plan, depuis le tracteur, plus l'avance de la coupe) d'un repère : le
--   signal est posé sur la machine, harvester.ad.fpAngleSignal = { kind, idx, x, z, since, pts, half, why } :
--   pts = passage que la machine va prendre : le repère, OVER m tout droit au-delà (la manœuvre dépasse le repère),
--   puis la suite du plan jusqu'à RANGE m après le repère ; half = demi-largeur du passage (largeur / 2 + MARGIN) ;
-- - le signal reste tant que la machine n'a pas dépassé le dernier point du passage, puis il est retiré (nil) ;
--   un nouveau repère = un nouveau since ; tâche arrêtée : retiré ;
-- - la réaction de la benne (s'arrêter, se garer hors du passage) est côté bennes, qui lit ce signal ;
-- - jamais pour une autre machine que l'arracheuse ; journal privé [FP-Plan].
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask:update et :abort.
-- Chargé par register.lua après FieldWorkTaskStartScript.lua.
-- ============================================================================================================

FieldWorkTaskAngleSignal = {}
local AS = FieldWorkTaskAngleSignal

AS.RANGE = 30       -- m : signal posé à cette distance du repère ; passage suivi jusqu'à cette distance après
AS.OVER_MIN = 10    -- m au moins tout droit au-delà du repère (la manœuvre dépasse le repère)
AS.OVER_K = 2       -- × longueur de la machine au-delà du repère (comme le nettoyage d'angle)
AS.MARGIN = 3       -- m ajoutés de chaque côté de la machine
AS.CHECK_MS = 250   -- ms entre deux lectures

local sqrt, max, min = math.sqrt, math.max, math.min

local function log(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    print("[FP-Plan] " .. (ok and text or tostring(fmt)))
end

local function dist(a, b)
    return sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
end

-- arracheuse avec un plan parcours seul
function AS.applies(task)
    if task.plan == nil or task.plan.courseOnly ~= true or task.wps == nil or task.vehicle == nil or task.vehicle.ad == nil then
        return false
    end
    if task.fpAngleRoot == nil then
        task.fpAngleRoot = ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
            and ADFieldWorkMode.isRootHarvester(task.vehicle, false) == true or false
    end
    return task.fpAngleRoot
end

-- prochain repère (point d'arrêt ou de manœuvre) depuis le point k ; -> numéro, raison (repère liveTurn qui suit)
function AS.nextMark(wps, k)
    for i = max(1, k), #wps do
        local w = wps[i]
        if w.planStop or w.planTurn then
            local n = wps[i + 1]
            return i, n ~= nil and n.courseMark or (w.planStop and "coin" or "bout de ligne")
        end
    end
    return nil
end

-- passage que la machine va prendre après le repère k ; -> points, dernier point du plan compté
function AS.passage(task, k)
    local wps = task.wps
    local b = wps[k]
    local a = wps[k - 1] or b
    local l = dist(a, b)
    local pts = { { x = b.x, z = b.z } }
    local len = task.vehicle.size ~= nil and tonumber(task.vehicle.size.length) or 0
    local over = max(AS.OVER_MIN, AS.OVER_K * len)
    if l > 0.01 then
        pts[#pts + 1] = { x = b.x + (b.x - a.x) / l * over, z = b.z + (b.z - a.z) / l * over }
    end
    local run, last = 0, k
    for i = k + 1, #wps do
        local w = wps[i]
        if not w.liveTurn then
            run = run + dist(wps[i - 1], w)
            pts[#pts + 1] = { x = w.x, z = w.z }
            last = i
            if run >= AS.RANGE then
                break
            end
        end
    end
    return pts, last
end

-- distance le long du plan du tracteur au repère k
local function alongTo(task, k)
    local wps = task.wps
    local i = max(1, min(task.idx or 1, #wps))
    local x, z = task.io:tractorPose()
    local d = sqrt((wps[i].x - x) ^ 2 + (wps[i].z - z) ^ 2)
    for j = i + 1, k do
        d = d + dist(wps[j - 1], wps[j])
        if d > 4 * AS.RANGE then
            break
        end
    end
    return d
end

local function clear(task, why)
    local ad = task.vehicle ~= nil and task.vehicle.ad or nil
    if ad ~= nil and ad.fpAngleSignal ~= nil and ad.fpAngleSignal.task == task then
        log("%s : signal angle retiré (repère %d, %s)", task:name(), ad.fpAngleSignal.idx, tostring(why))
        ad.fpAngleSignal = nil
    end
    task.fpAngle = nil
end

function AS.update(task)
    if not AS.applies(task) or task.io == nil then
        return
    end
    local now = task.io:now()
    if now - (task.fpAngleAt or -1e9) < AS.CHECK_MS then
        return
    end
    task.fpAngleAt = now
    local ad = task.vehicle.ad
    local s = task.fpAngle
    if task.state == "fin" or task.state == "fini" then
        if s ~= nil then
            clear(task, "plan fini")
        end
        return
    end
    local idx = task.idx or 1
    if s ~= nil then
        if idx <= s.lastIdx and ad.fpAngleSignal == s then
            return
        end
        clear(task, idx > s.lastIdx and "passage repris" or "remplacé")
    end
    local k, why = AS.nextMark(task.wps, max(1, idx - 1))
    if k == nil or k <= (task.fpAngleDone or 0) then
        return
    end
    local ahead = task.geo ~= nil and max(0, -(task.geo.behind or 0)) or 0
    if alongTo(task, k) > AS.RANGE + ahead then
        return
    end
    local pts, last = AS.passage(task, k)
    local w = task.geo ~= nil and tonumber(task.geo.width) or 3
    s = { kind = why == "coin" and "angle" or "bout", why = why, idx = k, x = task.wps[k].x, z = task.wps[k].z, since = now,
        pts = pts, half = w / 2 + AS.MARGIN, lastIdx = last, task = task }
    task.fpAngle = s
    task.fpAngleDone = k
    ad.fpAngleSignal = s
    log("%s : signal angle envoyé aux bennes : %s (%s) au point %d (%.1f, %.1f), passage de %d points sur %.0f m après, demi-largeur %.1f m",
        task:name(), s.kind, tostring(why), k, s.x, s.z, #pts, AS.RANGE, s.half)
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes de FieldWorkTask (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil and not AS.wrapped then
    AS.wrapped = true
    local baseUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt)
        if not self.aborted then
            local ok, err = pcall(AS.update, self)
            if not ok and not self.fpAngleErr then
                self.fpAngleErr = true
                log("signal angle : erreur (%s)", tostring(err))
            end
        end
        return baseUpdate(self, dt)
    end

    local baseAbort = FieldWorkTask.abort
    function FieldWorkTask:abort()
        pcall(clear, self, "tâche arrêtée")
        return baseAbort(self)
    end
end

return AS
