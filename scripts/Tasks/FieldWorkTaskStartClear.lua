-- ============================================================================================================
-- FarmPilot : FieldWorkTaskStartClear.lua
-- Récolte à trémie (moissonneuse ; jamais l'ensileuse) : NETTOYAGE DE LA ZONE DE DÉPART. Avant les fourrières, la
-- machine dégage au moins LENGTH x WIDTH m depuis le point de départ, pour que les bennes y entrent sans gêne.
-- 21/11/2026 (Lexion champ 56 : manœuvres du plan en « spaghetti » au départ, bennes gênées)
--
-- Règles appliquées :
-- - seulement au premier départ de la part (pas de progression notée : opts.startClear), jamais à une reprise, après
--   un plein ou une poche ; une seule fois par tâche ;
-- - nombre de passes = WIDTH / largeur de coupe arrondi au-dessus (au moins 2) : 9 m -> 2, 7,5 m -> 2, 6 m -> 3,
--   4,5 m -> 4 ; passes côte à côte, la première sur la ligne du plan, les autres du côté de la culture ;
-- - chaque passe : coupe baissée, AVANCE de LENGTH m en récoltant, coupe levée, RECUL sur sa trace jusqu'au point de
--   départ ; la passe suivante commence par un glissement en S d'une largeur, coupe baissée (comme la poche,
--   FieldWorkTaskPocket.lua) : en reculant un peu plus loin que le départ si la place est libre (sans culture), sinon
--   depuis le départ ;
-- - dernier recul : en S jusqu'à la ligne du plan si la longueur dégagée suffit, sinon tout droit ; puis l'ordre
--   habituel : fourrières, puis lignes de travail (le plan reprend à son point de départ, startJoin) ;
-- - pas la place (bandes hors du champ et de sa bordure, obstacle fixe, des deux côtés) ou largeur inconnue : pas de
--   nettoyage, départ habituel, une ligne au journal ; jamais de boucle ;
-- - pendant le nettoyage : état « manoeuvre » (les bennes attendent, pas de vidage en roulant), texte du HUD
--   « Nettoyage de la zone de départ » ;
-- - traces privées « [FP-Plan] ».
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask:update et :getInfoText ; une ligne
-- dans AutonomousFieldWork.lua (opts.startClear). Chargé par register.lua après FieldWorkTaskPocket.lua.
-- ============================================================================================================

FieldWorkTaskStartClear = {}
local SC = FieldWorkTaskStartClear

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
SC.LENGTH = 15        -- m dégagés le long de la ligne, depuis le point de départ (coupe)
SC.WIDTH = 15         -- m dégagés en largeur au moins
SC.MIN_PASSES = 2
SC.INTERIOR = 20      -- m : sonde du côté de la culture (intérieur du champ) pour choisir le côté

local abs, max, min, ceil = math.abs, math.max, math.min, math.ceil

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function F()
    return FieldWorkTaskFollow
end

local function PK()
    return FieldWorkTaskPocket
end

local function PS()
    return FieldWorkTaskPocketSense
end

-- bande droite (u0 -> u1) à la position v : points du monde avec le sens du repère
local function band(fr, u0, u1, v)
    local pts = {}
    local n = max(1, ceil(abs(u1 - u0) / 1.5))
    for i = 0, n do
        local x, z = PK().toWorld(fr, u0 + (u1 - u0) * i / n, v)
        pts[#pts + 1] = { x = x, z = z, dx = fr.dx, dz = fr.dz }
    end
    return pts
end

-- bandes coupées du côté s (passes 2 à n) : sur le champ ou sa bordure, sans obstacle fixe
local function sideOk(task, fr, s, n, W, fh)
    for i = 1, n - 1 do
        local ok, why = PS().area(task, band(fr, 0, fh + SC.LENGTH, s * i * W), W / 2, { border = true })
        if not ok then
            return false, why
        end
    end
    return true
end

-- côté de la culture : bandes permises, culture debout à une largeur ou champ à INTERIOR m
local function pickSide(task, fr, n, W, fh)
    local best, why = nil, nil
    for _, s in ipairs({ 1, -1 }) do
        local ok, reason = sideOk(task, fr, s, n, W, fh)
        if ok then
            local x, z = PK().toWorld(fr, fh + SC.LENGTH / 2, s * W)
            local ix, iz = PK().toWorld(fr, fh + SC.LENGTH / 2, s * SC.INTERIOR)
            local score = (PS().crop(task, x, z) == true and 2 or 0) + (PS().ground(task, ix, iz) == "champ" and 1 or 0)
            if best == nil or score > best.score then
                best = { s = s, score = score }
            end
        else
            why = reason
        end
    end
    return best ~= nil and best.s or nil, why
end

-- place libre (sans culture) derrière le départ pour un S de longueur T entre les bandes va et vb
local function roomBehind(task, fr, va, vb, T, W)
    for _, v in ipairs({ va, (va + vb) / 2, vb }) do
        if not PS().area(task, band(fr, -T, 0, v), W / 2, { border = true, noCrop = true }) then
            return false
        end
    end
    return true
end

-- étapes du nettoyage ; nil + raison si impossible
function SC.build(task)
    local g = task.geo
    if g == nil or g.trailed then
        return nil, "récolteuse traînée"
    end
    local W = g.width or 0
    if W < 1 then
        return nil, "largeur de coupe inconnue"
    end
    local wps = task.wps
    local k = max(2, min(task.idx, #wps))
    local a, b = wps[k - 1], wps[k]
    local dx, dz, l = F().norm(b.x - a.x, b.z - a.z)
    if l == nil or l < 1e-3 then
        return nil, "ligne de départ sans direction"
    end
    local x, z = task.io:tractorPose()
    local fr = PK().frameAt(x, z, dx, dz)
    local fh = -(g.behind or -4)
    local n = max(SC.MIN_PASSES, ceil(SC.WIDTH / W - 1e-6))
    local s, why = pickSide(task, fr, n, W, fh)
    if s == nil then
        return nil, "pas la place à côté de la ligne (" .. tostring(why) .. ")"
    end
    local R = PK().turnRadius(task)
    local T = PK().shiftLength(W, R)
    local L = SC.LENGTH
    -- départ de chaque passe (après la première) : derrière le départ si la place est libre, sinon au départ
    local uS = {}
    for i = 1, n - 1 do
        uS[i] = roomBehind(task, fr, s * (i - 1) * W, s * i * W, T, W) and -T or 0
    end
    local steps = { { op = "stop" }, { op = "lower" } }
    for i = 0, n - 1 do
        local v1 = s * i * W
        local v0 = i == 0 and 0 or s * (i - 1) * W
        local u0 = i == 0 and 0 or uS[i]
        steps[#steps + 1] = { op = "drive", reverse = false, harvest = true, label = string.format("passe %d/%d", i + 1, n),
            pts = PK().linePoints(fr, u0, L, v0, v1, u0, i == 0 and 0 or T) }
        steps[#steps + 1] = { op = "raise" }
        if i < n - 1 then
            steps[#steps + 1] = { op = "drive", reverse = true, label = string.format("recul de la passe %d", i + 1),
                pts = PK().linePoints(fr, L, uS[i + 1], v1, v1, 0, 0) }
            steps[#steps + 1] = { op = "lower" }
        else
            -- dernier recul : en S jusqu'à la ligne du plan si la longueur dégagée suffit (sans culture), sinon tout droit
            local Tb = PK().shiftLength(abs(v1), R)
            local back
            if Tb <= L and PS().area(task, band(fr, L - Tb, L, v1 / 2), abs(v1) / 2 + W / 2, { border = true, noCrop = true }) then
                back = PK().linePoints(fr, L, 0, v1, 0, L, -Tb)
            else
                back = PK().linePoints(fr, L, 0, v1, v1, 0, 0)
            end
            steps[#steps + 1] = { op = "drive", reverse = true, label = "dernier recul", pts = back }
        end
    end
    return { steps = steps, i = 1, n = n, side = s, width = W, T = T, startIdx = task.idx, start = task.io:now(), uS = uS }
end

-- rend la main au plan : point de départ, ordre habituel (fourrières, puis lignes)
local function handback(task, c)
    task.startClear = nil
    task.startClearDone = true
    log("%s : zone de départ nettoyée (%d passes, %.0f s) : départ du plan au point %d", task:name(), c.n,
        (task.io:now() - c.start) / 1000, c.startIdx - 1)
    task:resetDriving()
    task:startJoin(task:joinIndexFrom(c.startIdx), nil, "après le nettoyage de la zone de départ")
end

local function runStep(task, c, dt)
    local st = c.steps[c.i]
    if st == nil or st.op == "handback" then
        handback(task, c)
        return
    end
    local io = task.io
    local done = false
    if st.op == "stop" then
        io:hold(dt)
        done = abs(io:speed()) <= FieldWorkTask.STOPPED_KMH
    elseif st.op == "lower" then
        io:hold(dt)
        task:toolDown("nettoyage de la zone de départ", task.idx)
        done = task:toolReady()
    elseif st.op == "raise" then
        io:hold(dt)
        task:toolUp("nettoyage de la zone de départ", task.idx)
        done = task:toolRaised()
    elseif st.op == "drive" then
        done = PK().driveStep(task, task.harvest or {}, st, dt)
        if done then
            log("%s : nettoyage : %s fini", task:name(), tostring(st.label))
        end
    end
    if done then
        c.i = c.i + 1
    end
end

-- à chaque image ; true = l'image est prise
function SC.update(task, dt)
    local c = task.startClear
    if c ~= nil then
        if task.state ~= "manoeuvre" then
            task:setState("manoeuvre")
        end
        runStep(task, c, dt)
        return true
    end
    if task.startClearDone or task.opts == nil or task.opts.startClear ~= true or task.harvest == nil or task.state ~= "rang" then
        return false
    end
    -- premier rang du premier départ : décision une seule fois
    task.startClearDone = true
    -- (21/11, 1.1.9.5) le plan a déjà son carré d'entrée (en éventail pour la récolte, FieldPlanOrder.entryFan) :
    -- rien en plus
    local w = task.wps[math.max(2, math.min(task.idx, #task.wps))]
    if w ~= nil and w.kind == "entry" then
        log("%s : carré d'entrée du plan au départ : pas de nettoyage en plus", task:name())
        return false
    end
    local built, why = SC.build(task)
    if built == nil then
        log("%s : nettoyage de la zone de départ impossible (%s) : départ habituel", task:name(), tostring(why))
        return false
    end
    task.startClear = built
    task:setState("manoeuvre")
    log("%s : NETTOYAGE DE LA ZONE DE DÉPART au point %d : %d passes de %.1f m sur %.0f m (%s), S de %.0f m, départ des passes %s",
        task:name(), built.startIdx - 1, built.n, built.width, SC.LENGTH, built.side > 0 and "à gauche" or "à droite", built.T,
        (built.uS[1] or 0) < 0 and "derrière le point de départ" or "au point de départ")
    runStep(task, built, dt)
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes de FieldWorkTask (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil then
    local baseUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt)
        if not self.aborted and self.geo ~= nil and self.io ~= nil and SC.update(self, dt) then
            return
        end
        baseUpdate(self, dt)
    end

    local baseInfo = FieldWorkTask.getInfoText
    function FieldWorkTask:getInfoText()
        if self.startClear ~= nil then
            return "Nettoyage de la zone de départ"
        end
        return baseInfo(self)
    end
end

return SC
