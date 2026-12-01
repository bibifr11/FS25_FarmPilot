-- ============================================================================================================
-- FarmPilot : AutonomousFieldWorkHeadFirst.lua
-- Mode Autonome, plan « fourrières d'abord » (récolte, et tout plan dont les fourrières passent avant les lignes) :
-- jamais un point de ligne au départ ni à la reprise tant que les fourrières de la part ne sont pas faites.
-- 19/11/2026 (essai en jeu V1.1.5.0, LEXION 6900 + CONVIO FLEX 1080, champ 80, luzerne, premier lancement : plan
-- de 1310 points, fourrières aux points 1 à 624, la machine est partie au point 625 (« ligne 1/6 »), fourrières
-- jamais faites, puis « Obstacle au demi-tour » dans la fourrière non récoltée)
--
-- Règles appliquées :
-- - part « fourrières d'abord » : dans sa plage [from, to], au moins un point de fourrière (ou du carré d'entrée)
--   AVANT le premier point de ligne R ;
-- - avancement réel des fourrières, rangé avec le plan (fpWork.headAt[part] : plus loin point noté dans les
--   fourrières ; fpWork.headDone[part] : point de ligne atteint en conduisant, fourrières derrière) ; noté à chaque
--   point retenu (ADFieldWorkMode.noteProgress) ;
-- - départ ou reprise à un point >= R (point retenu, reprise d'étape, plan périmé, point imposé...) alors que les
--   fourrières ne sont pas faites : départ à la première fourrière pas faite (headAt, sinon le début de la part) ;
-- - vieille sauvegarde (rien de noté sur les fourrières, point retenu déjà sur les lignes) : point retenu gardé ;
-- - trace [FP-Plan] du point de départ choisi et de la raison.
--
-- Branché par : une ligne dans AutonomousFieldWork.lua (startWork : point de départ) ; enveloppe posée au chargement
-- de ce fichier sur ADFieldWorkMode.noteProgress. Chargé par register.lua après AutonomousFieldWorkResume.lua.
-- ============================================================================================================

local trace = ADFieldWorkMode.trace or function() end
local nameOf = ADFieldWorkMode.nameOf or function(v) return tostring(v) end

local function workOf(key)
    local job = ADFieldWorkMode.jobs ~= nil and ADFieldWorkMode.jobs[key] or nil
    if job ~= nil and job.settings ~= nil then
        return job.settings.fpWork
    end
    if FPPlanStore == nil then
        return nil
    end
    local _, settings = FPPlanStore.get(key)
    return settings ~= nil and settings.fpWork or nil
end

-- premier point de ligne R de la plage [from, to] si la part fait ses fourrières d'abord, sinon nil
function ADFieldWorkMode.headFirstRow(wps, from, to)
    if type(wps) ~= "table" then
        return nil
    end
    from, to = math.max(1, from or 1), math.min(#wps, to or #wps)
    local R = nil
    for i = from, to do
        if wps[i].kind == "row" then
            R = i
            break
        end
    end
    if R == nil then
        return nil
    end
    for i = from, R - 1 do
        if wps[i].kind == "headland" or wps[i].kind == "entry" then
            return R
        end
    end
    return nil
end

-- (hook startWork) point de départ : jamais sur les lignes avant la fin des fourrières
function ADFieldWorkMode.headFirstIndex(ctx, pv, index, from, to)
    local R = ADFieldWorkMode.headFirstRow(pv ~= nil and pv.waypoints or nil, from, to)
    ctx.headRow = R
    local work = workOf(ctx.key)
    local name = nameOf(ctx.mode ~= nil and ctx.mode.vehicle or nil)
    -- (19/11) passe des fourrières sautées (départ « Point le plus proche ») : seulement ces points, puis fin de la part
    local skip = work ~= nil and work.headSkip ~= nil and work.headSkip[ctx.vid] or nil
    if skip ~= nil and work.headPass ~= nil and work.headPass[ctx.vid] then
        if index >= skip.from and index <= skip.to then
            ctx.passTo = skip.to
            ctx.total = math.min(ctx.total or to, skip.to)
            trace("%s : plan « %s », part %s : fourrières sautées au départ, faites maintenant : points %d à %d (départ au point %d)", name,
                tostring(ctx.key), tostring(ctx.vid), skip.from, skip.to, index)
            return index
        end
        work.headSkip[ctx.vid], work.headPass[ctx.vid] = nil, nil
    end
    if ctx.skipHeadGuard then
        trace("%s : plan « %s », part %s : départ au point %d (« Point le plus proche » : fourrières d'abord pas appliqué à ce départ)", name,
            tostring(ctx.key), tostring(ctx.vid), index)
        return index
    end
    if R == nil or index < R then
        return index
    end
    local headAt = work ~= nil and work.headAt ~= nil and tonumber(work.headAt[ctx.vid]) or nil
    local headDone = work ~= nil and work.headDone ~= nil and work.headDone[ctx.vid] == true
    if headDone then
        trace("%s : plan « %s », part %s : départ au point %d (ligne), fourrières déjà faites (points %d à %d)", name, tostring(ctx.key),
            tostring(ctx.vid), index, from, R - 1)
        return index
    end
    local prev = ADFieldWorkMode.getProgress ~= nil and ADFieldWorkMode.getProgress(ctx) or nil
    if headAt == nil and prev ~= nil and prev >= R and index <= prev then
        trace("%s : plan « %s », part %s : départ au point %d (ligne), point retenu d'une ancienne sauvegarde (avancement des fourrières pas noté) : gardé",
            name, tostring(ctx.key), tostring(ctx.vid), index)
        return index
    end
    local start = math.max(from, math.min(headAt or from, R - 1))
    trace("%s : plan « %s », part %s : FOURRIÈRES D'ABORD : point %d demandé (ligne, premier point de ligne %d) mais fourrières pas faites (avancement réel %s) : départ au point %d, première fourrière pas faite",
        name, tostring(ctx.key), tostring(ctx.vid), index, R, headAt ~= nil and ("point " .. tostring(headAt)) or "aucun", start)
    return start
end

-- avancement réel des fourrières, noté avec chaque point retenu
function ADFieldWorkMode.noteHeadFirst(ctx)
    local R, index = ctx.headRow, ctx.index
    if R == nil or index == nil then
        return
    end
    local work = workOf(ctx.key)
    if work == nil then
        return
    end
    if index < R then
        work.headAt = work.headAt or {}
        work.headAt[ctx.vid] = math.max(tonumber(work.headAt[ctx.vid]) or 0, index)
    elseif not (work.headDone ~= nil and work.headDone[ctx.vid]) then
        work.headDone = work.headDone or {}
        work.headDone[ctx.vid] = true
        trace("%s : plan « %s », part %s : fourrières faites, lignes au point %d", nameOf(ctx.mode ~= nil and ctx.mode.vehicle or nil),
            tostring(ctx.key), tostring(ctx.vid), index)
    end
end

local baseNoteProgress = ADFieldWorkMode.noteProgress
if baseNoteProgress ~= nil then
    function ADFieldWorkMode.noteProgress(ctx, task)
        baseNoteProgress(ctx, task)
        if ctx ~= nil and not ctx.ended then
            ADFieldWorkMode.noteHeadFirst(ctx)
        end
    end
end

-- (19/11) fourrières sautées (départ « Point le plus proche ») : notées, faites à la fin de la part
function ADFieldWorkMode.noteHeadSkip(ctx, a, b)
    local work = workOf(ctx.key)
    if work == nil or a == nil or b == nil or a > b then
        return
    end
    work.headSkip = work.headSkip or {}
    local old = work.headSkip[ctx.vid]
    if old ~= nil then
        a, b = math.min(a, old.from), math.max(b, old.to)
    end
    work.headSkip[ctx.vid] = { from = a, to = b }
    trace("%s : plan « %s », part %s : fourrières des points %d à %d sautées par ce départ : notées, faites à la fin de la part",
        nameOf(ctx.mode ~= nil and ctx.mode.vehicle or nil), tostring(ctx.key), tostring(ctx.vid), a, b)
end

-- (24/11, champ 27) début de ligne décalé par la tâche (outil traîné sans place pour s'aligner : arbres, coin) : le
-- bout laissé est noté comme les fourrières sautées et repris à la fin de la part ; pendant ce passage de fin, rien
-- n'est noté de nouveau (pas de boucle si le coin n'est toujours pas faisable, le journal le dit)
function ADFieldWorkMode.noteShiftSkip(ctx, a, b)
    local work = ctx ~= nil and workOf(ctx.key) or nil
    if work == nil then
        return
    end
    if work.headPass ~= nil and work.headPass[ctx.vid] then
        trace("%s : plan « %s », part %s : points %d à %d encore laissés pendant le passage de fin (pas la place) : pas faits",
            nameOf(ctx.mode ~= nil and ctx.mode.vehicle or nil), tostring(ctx.key), tostring(ctx.vid), a, b)
        return
    end
    -- (1.2.8.8) bouts éloignés jamais fusionnés (« 1 à 8 » + « 310 à 313 » donnait « 1 à 313 » : tout le tour 1 refait)
    local old = work.headSkip ~= nil and work.headSkip[ctx.vid] or nil
    if old ~= nil and (a > old.to + 1 or b < old.from - 1) then
        trace("%s : plan « %s », part %s : points %d à %d laissés (un autre bout, %d à %d, est déjà noté pour la fin) : pas faits",
            nameOf(ctx.mode ~= nil and ctx.mode.vehicle or nil), tostring(ctx.key), tostring(ctx.vid), a, b, old.from, old.to)
        return
    end
    ADFieldWorkMode.noteHeadSkip(ctx, a, b)
end

-- (22/11, 1.2.3.7, Lexion champ 56 : lignes finies, repartie sur les fourrières « sautées » (points 2 à 1009) déjà
-- récoltées, « aucun chemin », jamais arrêtée, benne pas appelée) machine de
-- récolte : à la fin du parcours elle s'arrête, les fourrières sautées ne sont pas refaites
function ADFieldWorkMode.skipAlreadyHarvested(mode, ctx, skip)
    local v = mode ~= nil and mode.vehicle or nil
    local harvester = v ~= nil and v.ad ~= nil and (v.ad.isChopper == true or v.ad.isHarvester == true)
    if not harvester then
        -- (01/12) règle : arrivé à la fin du chemin du plan, le champ est fini, pour toute machine : les fourrières
        -- sautées au départ (départ au point le plus proche, début de ligne décalé) ne sont pas refaites
        trace("%s : plan « %s », part %s : fin du chemin du plan : champ fini, fourrières sautées au départ (points %d à %d) pas refaites",
            nameOf(v), tostring(ctx.key), tostring(ctx.vid), skip.from, skip.to)
        return true
    end
    trace("%s : plan « %s », part %s : fin du parcours, machine de récolte : arrêt, fourrières sautées (points %d à %d) pas refaites",
        nameOf(v), tostring(ctx.key), tostring(ctx.vid), skip.from, skip.to)
    return true
end

-- (19/11) fin de la part : fourrières sautées encore à faire -> passe sur elles avant la fin
local baseOnFinished = ADFieldWorkMode.onFinished
if baseOnFinished ~= nil then
    function ADFieldWorkMode.onFinished(mode, ctx)
        if ctx ~= nil and not ctx.ended and mode.fieldWorkCtx == ctx then
            local work = workOf(ctx.key)
            local skip = work ~= nil and work.headSkip ~= nil and work.headSkip[ctx.vid] or nil
            if skip ~= nil and ctx.passTo == nil and ADFieldWorkMode.skipAlreadyHarvested(mode, ctx, skip) then
                work.headSkip[ctx.vid] = nil
                if work.headPass ~= nil then work.headPass[ctx.vid] = nil end
                skip = nil
            end
            if skip ~= nil and ctx.passTo == nil then
                work.headPass = work.headPass or {}
                work.headPass[ctx.vid] = true
                ADFieldWorkMode.endTask(mode, ctx)
                trace("%s : plan « %s », part %s : lignes finies, fourrières sautées encore à faire (points %d à %d) : on y va",
                    nameOf(mode.vehicle), tostring(ctx.key), tostring(ctx.vid), skip.from, skip.to)
                local nctx = { fieldId = ctx.fieldId, fieldNum = ctx.fieldNum, field = ctx.field, profile = ctx.profile, uid = ctx.uid, key = ctx.key,
                    vid = ctx.vid, ready = true, slot = ctx.slot, teamSize = ctx.teamSize, why = "fourrières sautées", startIndex = skip.from }
                mode.fieldWorkCtx = nctx
                ADFieldWorkMode.startWork(mode)
                return
            end
            if skip ~= nil then
                work.headSkip[ctx.vid] = nil
                if work.headPass ~= nil then work.headPass[ctx.vid] = nil end
                trace("%s : plan « %s », part %s : fourrières sautées faites", nameOf(mode.vehicle), tostring(ctx.key), tostring(ctx.vid))
            end
        end
        return baseOnFinished(mode, ctx)
    end
end
