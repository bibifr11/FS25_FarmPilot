-- ============================================================================================================
-- FarmPilot : FieldWorkTaskChopper.lua
-- Travail au champ, ENSILEUSE (culture debout avec bec : maïs, plante entière…) conduite par notre plan
-- (FieldWorkTask). Logique à part de la moissonneuse (FieldWorkTaskHarvest.lua) : l'ensileuse n'a pas de trémie,
-- elle ne coupe que si une benne roule sous sa goulotte. 17/11/2026
--
-- Règles appliquées :
-- - profil d'outil kind « recolte » sans carré d'entrée (FPToolProfile.kindOf : ensileuse), marqué chopper par
--   AutonomousFieldWorkChopper.lua ; pick-up sur andains (herbe) : jamais ici (pas un plan de champ) ;
-- - bec baissé avant la culture, levé après : points du plan (FieldWorkTask, inchangé) ;
-- - goulotte sortie dès la première baisse et gardée sortie jusqu'à la fin (le côté et la visée restent ceux du jeu
--   et des bennes, comme sous Courseplay) ;
-- - pas de trémie : en coupant (bec baissé, hors manœuvre), sans benne sous la goulotte pendant SLOW_AFTER ms la
--   machine ralentit à SLOW_KMH (la benne se replace, change de côté, ou c'est le changement de benne), puis au bout
--   de STOP_AFTER ms elle s'arrête au point même et attend ; petit réservoir plein (BUFFER_FULL) = arrêt tout de suite ;
-- - hors culture (manœuvre, liaison) : elle continue, mais pas de baisse au début de la ligne suivante sans benne :
--   arrêt avant d'entrer dans la culture ;
-- - reprise EXACTE au même point quand une benne est là depuis RESUME_STEADY ms, bec rebaissé d'abord s'il travaillait ;
-- - (18/11) relève annoncée par les bennes (CombineUnloaderModeChopperRelay.lua, FC.startRelay) : pas de ralenti ni
--   d'arrêt tant que la benne promue arrive (RELAY_GRACE ms au plus, à moins de RELAY_NEAR m) ;
-- - arrêt demandé par une benne (holdCPCombine, adaptateur CombineUnloaderModeChopperFpPlan.lua) : machine arrêtée
--   HOLD_MAX ms au plus par demande ;
-- - « en virage » pour les bennes : manœuvre, recul ou liaison du plan (pas pendant l'attente d'une benne) ;
-- - (20/11) première fourrière (rang du premier point du plan), rien encore coupé : sans benne en place, l'ensileuse
--   ne part pas (ni chemin, ni repli, ni entrée dans la culture) : dépli fait d'abord, puis arrêt sur place, machine mise en route et goulotte
--   sortie (éjection ouverte : la benne est appelée et vient dessous ; AutonomousUnloaderAutoPick.lua la compte
--   comme une machine qui récolte), « attend une benne » au HUD ; départ quand la benne est là depuis
--   RESUME_STEADY ms. Ensuite, règles ordinaires ;
-- - (22/11) benne en place aussi : toute benne non pleine (conduite par le joueur ou AD) à moins de SPOUT_NEAR m du bout
--   de la goulotte, ou vue sous la goulotte il y a moins de SPOUT_MEMORY ms (GM:fcTrailerNearSpout) ;
-- - journal [FP-Plan] : goulotte, ralenti, attente, reprise, bilan.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask:setUp, :update, :legSpeed,
-- :getInfoText ; liens avec le jeu ajoutés à FieldWorkTaskGame (chopperReady, chopperBuffer). Chargé par register.lua
-- après FieldWorkTaskHarvest.lua (dont il reprend GM:harvester, setPipe, isDischarging, unloaderDistance).
-- Lu par CombineUnloaderModeChopperFpPlan.lua (signaux des bennes).
-- ============================================================================================================

FieldWorkTaskChopper = {}
local FC = FieldWorkTaskChopper

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FC.CHECK = 200             -- ms entre deux lectures de la benne et du réservoir
FC.SLOW_AFTER = 1500       -- ms sans benne en coupant avant de ralentir
FC.STOP_AFTER = 0          -- ms sans benne en coupant avant l'arrêt au point (21/11 : sans benne sous la goulotte elle s'arrête, point)
FC.SLOW_KMH = 3            -- km/h en attendant la benne
FC.BUFFER_FULL = 0.95      -- part du petit réservoir de l'ensileuse : plein = arrêt tout de suite
FC.RESUME_STEADY = 1000    -- ms de benne en place avant de repartir
FC.ENROLL_NEAR = math.huge -- m : (21/11) benne en « Décharger moissonneuse » vers le même champ, où qu'elle soit : appelée
FC.SWITCH_GAIN = 30        -- m : (21/11) benne libre plus près que la benne attitrée en route d'au moins ça : appelée à sa place
FC.SWITCH_FAR = 50         -- m : benne attitrée plus près que ça : gardée (elle arrive)
FC.READY_NEAR = 12         -- m : benne de cette machine plus près, bec levé = benne en place
FC.SPOUT_NEAR = 9          -- m : (22/11) toute benne non pleine (joueur ou AD) à moins de ça du bout de la goulotte = benne en place
FC.SPOUT_MEMORY = 3000     -- ms : (22/11) benne vue sous la goulotte il y a moins de ça = toujours en place (visée qui saute)
FC.HOLD_MAX = 1000         -- ms d'arrêt au plus par demande d'une benne
FC.RELOWER_TIMEOUT = 8000  -- ms au plus pour rebaisser le bec à la reprise
FC.WAIT_LOG_GAP = 60000    -- ms entre deux lignes « attend une benne »
FC.RELAY_NEAR = 40         -- m : (18/11) relève, benne promue à moins de ça : l'ensileuse continue
FC.RELAY_GRACE = 0         -- ms : (18/11) relève, l'ensileuse continue sans benne sous la goulotte au plus ce temps (21/11 : plus de relève sans arrêt)
FC.START_WITH_ROUTE = false -- (21/11) benne seulement en route : pas de départ, l'ensileuse attend la benne sous la goulotte

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- profil d'outil d'une ensileuse avec bec (culture debout) : jamais la moissonneuse, jamais un pick-up
function FC.isChopperProfile(profile)
    return type(profile) == "table" and profile.kind == "recolte" and profile.entrySquare ~= true and profile.chopper == true
        and profile.pickup ~= true
end

function FC.new(task)
    return { started = false, startWait = false, ready = true, why = nil, buffer = nil, timer = FC.CHECK, missingMs = 0, slow = false, waiting = false, pending = false,
        pipe = false, holdUntil = nil, relowering = false, readySince = nil,
        stats = { waits = 0, waitMs = 0, slows = 0, holds = 0, pendings = 0 } }
end

-- l'arrêt d'une benne (adaptateur des bennes)
function FC.hold(task, ms)
    local c = task ~= nil and task.chopper or nil
    if c == nil or task.io == nil then
        return
    end
    local now = task.io:now()
    local untilT = now + math.min(tonumber(ms) or 200, FC.HOLD_MAX)
    if c.holdUntil == nil or now >= c.holdUntil then
        c.stats.holds = c.stats.holds + 1
    end
    if c.holdUntil == nil or untilT > c.holdUntil then
        c.holdUntil = untilT
    end
end

-- en virage pour les bennes : manœuvre, recul ou liaison du plan
function FC.isTurning(task)
    local c = task ~= nil and task.chopper or nil
    if c == nil or c.waiting then
        return false
    end
    local st = task.state
    if st == "manoeuvre" or st == "recul" or st == "liaison" then
        return true
    end
    if st == "outil" and task.leg ~= nil and task:inManeuver() then
        return true
    end
    return false
end

-- arrêtée, elle attend une benne
function FC.isWaiting(task)
    local c = task ~= nil and task.chopper or nil
    return c ~= nil and (c.waiting == true or c.startWait == true)
end

-- au travail (pour les bennes : « conducteur au travail », Courseplay actif) : plan en cours, pas fini
function FC.isWorking(task)
    local c = task ~= nil and task.chopper or nil
    if c == nil or task.aborted then
        return false
    end
    local st = task.state
    return st ~= "fin" and st ~= "fini" and st ~= "carburant" and st ~= "vide"
end

-- bec levé, en route vers une baisse : ligne d'approche du départ, ou tronçon « outil » qui contient un point de baisse
function FC.towardCrop(task)
    local leg = task.leg
    if leg == nil then
        return false
    end
    if leg.virtual then
        return leg.label == "approche"
    end
    if leg.mode ~= "tool" or leg.reverse then
        return false
    end
    local nl = task.an ~= nil and task.an.nextLower ~= nil and task.an.nextLower[math.max(1, task.idx - 1)] or nil
    return nl ~= nil and nl <= (leg.k1 or 0) + 1
end

local function pct(v)
    return math.floor((v or 0) * 100 + 0.5)
end

-- ------------------------------------------------------------------------------------------------------------
-- (18/11) Relève : la benne en place part (90 % après le premier tour), la suivante était déjà là
-- (CombineUnloaderModeChopperRelay.lua) ; l'ensileuse ne ralentit ni ne s'arrête tant que la benne promue arrive
-- (RELAY_GRACE ms au plus, à moins de RELAY_NEAR m) ; réservoir plein : arrêt comme d'habitude
-- ------------------------------------------------------------------------------------------------------------
function FC.startRelay(task, now, who)
    local c = task ~= nil and task.chopper or nil
    if c == nil then
        return
    end
    if FC.RELAY_GRACE <= 0 then
        return -- (21/11) pas de relève sans arrêt : la règle ordinaire s'applique (arrêt sans benne sous la goulotte)
    end
    c.relayUntil = (now or 0) + FC.RELAY_GRACE
    c.relayStart = now or 0
    c.relayDist = nil
    c.relayWho = who
    c.ready = false     -- la benne lue avant est celle qui part : relire tout de suite
    c.timer = FC.CHECK
    c.stats.relays = (c.stats.relays or 0) + 1
    log("%s : relève annoncée (%s arrive) : l'ensileuse continue au point %d", task:name(), tostring(who), task.idx)
end

-- true : benne absente mais relève en cours, on continue sans ralentir
function FC.relayCovers(task, c, now, missing, full)
    if c.relayUntil == nil then
        return false
    end
    if not missing then
        -- benne promue en place : relève finie
        log("%s : relève faite en %.1f s, sans arrêt (%s)", task:name(), (now - (c.relayStart or now)) / 1000, tostring(c.why))
        c.relayUntil, c.relayDist = nil, nil
        return false
    end
    if full or now >= c.relayUntil or c.waiting then
        log("%s : relève : benne suivante pas en place après %.1f s (%s), règle ordinaire", task:name(),
            (now - (c.relayStart or now)) / 1000, tostring(c.why))
        c.relayUntil, c.relayDist = nil, nil
        return false
    end
    -- distance pas encore lue (nil) : on fait confiance à l'annonce jusqu'à la lecture suivante ; aucune benne (false) : non
    return c.relayDist == nil or (c.relayDist ~= false and c.relayDist <= FC.RELAY_NEAR)
end

-- ------------------------------------------------------------------------------------------------------------
-- Attente d'une benne
-- ------------------------------------------------------------------------------------------------------------
local function startWait(task, c, now, why)
    if not c.pending then
        c.savedEmptyPending = task.emptyPending
    end
    c.pending = false
    c.waiting = true
    c.slow = false
    c.waitStart = now
    c.waitLogged = now
    c.readySince = nil
    c.savedState = task.state
    c.stats.waits = c.stats.waits + 1
    task:setState("attente_benne")
    log("%s : ensileuse sans benne (%s) : arrêt au point %d (%s, bec %s), attend une benne", task:name(), tostring(why), task.idx,
        tostring(c.savedState), task.toolCmd == "down" and "baissé" or "levé")
end

local function endWait(task, c, now)
    c.waiting = false
    c.missingMs = 0
    task.emptyPending = c.savedEmptyPending
    task:setState(c.savedState or "rang")
    log("%s : benne en place (%s) après %.0f s : reprise exacte au point %d", task:name(), tostring(c.why), (now - c.waitStart) / 1000, task.idx)
    if task.toolCmd == "down" and not task.io:toolIsLowered() then
        task.io:lowerTool()
        task.toolCmdTime = now
        c.relowering = true
        c.relowerStart = now
    end
end

-- (21/11, 1.1.7.7 champ 13 : le 942 en « Décharger moissonneuse » fait la file derrière elle sur la route d'accès,
-- jamais appelé : « aucune benne ») comme sous Courseplay : ensileuse qui attend une benne = une benne en « Décharger
-- moissonneuse » pour son champ (même 1re destination), en route ou en attente au champ, où qu'elle soit, est appelée
-- tout de suite (attribution du gestionnaire des bennes) : elle quitte son trajet et vient sous la goulotte ;
-- l'ensileuse part quand elle y est
-- (22/11, champ 27) la 942 qui revenait du silo à 1120 m par la route a été appelée et a quitté son trajet du réseau
-- pour un calcul direct vers l'ensileuse (« Pas de trajet »). Une benne en route (STATE_DRIVE_TO_START) n'est appelée
-- que si elle est déjà sur le champ de l'ensileuse ; sinon elle finit son trajet par le réseau comme avant.
function FC.onHarvesterField(v, root)
    if ADUnloaderOtherField == nil or ADUnloaderOtherField.fieldIdAt == nil or v.components == nil or root.components == nil then
        return false
    end
    local x, _, z = getWorldTranslation(v.components[1].node)
    if not AutoDrive.checkIsOnField(x, 0, z) then
        return false
    end
    local hx, _, hz = getWorldTranslation(root.components[1].node)
    local id = ADUnloaderOtherField.fieldIdAt(x, z)
    return id ~= nil and id == ADUnloaderOtherField.fieldIdAt(hx, hz)
end

function FC.callUnloader(task, c, now)
    local io = task.io
    if c.ready or io.enrollUnloader == nil or (c.enrollCheck ~= nil and now - c.enrollCheck < FC.CHECK) then
        return
    end
    c.enrollCheck = now
    local who, d, prev, prevD = io:enrollUnloader(FC.ENROLL_NEAR)
    if who ~= nil and prev ~= nil then
        log("%s : benne %s libre à %.0f m, plus près que la benne attitrée %s en route (%.0f m) : appelée à sa place, %s reste disponible",
            task:name(), tostring(who), d or 0, tostring(prev), prevD or 0, tostring(prev))
    elseif who ~= nil then
        log("%s : benne %s (Décharger moissonneuse, même champ) à %.0f m, pas encore appelée : appelée par l'ensileuse, elle vient sous la goulotte",
            task:name(), tostring(who), d or 0)
    end
end

-- (20/11) première fourrière : true si le point courant est sur le rang du premier point du plan
function FC.onFirstRow(task)
    local wps = task.wps
    if type(wps) ~= "table" or wps[1] == nil then
        return false
    end
    local w = wps[math.max(1, math.min(#wps, task.idx or 1))]
    return w ~= nil and (w.row == nil or w.row == wps[1].row)
end

-- (20/11) départ de la première fourrière sans benne : arrêt sur place, goulotte sortie ; true = l'image est prise
function FC.startGate(task, c, now, dt)
    if c.started then
        return false
    end
    if task.toolCmd == "down" or not FC.onFirstRow(task) then
        c.started = true
        return false
    end
    local io = task.io
    if c.timer >= FC.CHECK or c.startWait == false and c.gateRead == nil then
        c.gateRead = true
        c.ready, c.why = io:chopperReady()
    end
    -- (20/11, 1.1.7.4 : « machine en route (non) », outil encore replié) : réessayé jusqu'à ce que le jeu accepte
    if not c.ejectOn and (c.ejectTry == nil or now - c.ejectTry >= FC.CHECK) then
        c.ejectTry = now
        c.pipe = true
        local on = io.chopperTurnOn ~= nil and io:chopperTurnOn() or nil
        io:setPipe(true)
        if on ~= "non" then
            c.ejectOn = true
        end
        if on ~= "non" or not c.ejectLogged then
            c.ejectLogged = true
            log("%s : ensileuse : machine en route (%s) et goulotte sortie au départ de la première fourrière (point %d) : éjection ouverte, appel de la benne",
                task:name(), tostring(on), task.idx or 0)
        end
    end
    FC.callUnloader(task, c, now)
    -- (21/11, « c'est une ensileuse, tu dois couper depuis l'entrée ») benne attribuée, en route ou qui la suit : la
    -- coupe démarre tout de suite (relève : pas d'arrêt tant que la benne arrive), comme sous Courseplay
    local assignedRoute = false
    if FC.START_WITH_ROUTE and not c.ready and io.unloaderDistance ~= nil then
        local d = io:unloaderDistance()
        if d ~= nil then
            c.ready, c.why = true, string.format("benne attribuée en route à %.0f m", d)
            assignedRoute = true
        end
    end
    if c.ready then
        c.readySince = c.readySince or now
        if not c.startWait or assignedRoute or now - c.readySince >= FC.RESUME_STEADY then
            if c.startWait then
                log("%s : benne en place (%s) après %.0f s : départ de la première fourrière", task:name(), tostring(c.why), (now - c.waitStart) / 1000)
            end
            c.startWait = false
            c.started = true
            c.readySince = nil
            if assignedRoute then
                FC.startRelay(task, now, c.why)
            end
            return false
        end
    else
        c.readySince = nil
    end
    if not c.startWait then
        c.startWait = true
        c.waitStart = now
        c.waitLogged = now
        c.stats.waits = c.stats.waits + 1
        log("%s : ensileuse sans benne (%s) au départ de la première fourrière : reste sur place (point %d, état %s), attend une benne",
            task:name(), tostring(c.why), task.idx or 0, tostring(task.state))
    elseif now - (c.waitLogged or 0) >= FC.WAIT_LOG_GAP then
        c.waitLogged = now
        log("%s : toujours sans benne au départ (%s)", task:name(), tostring(c.why))
    end
    c.stats.waitMs = c.stats.waitMs + (dt or 0)
    if task.noteWait ~= nil then
        task:noteWait("attend une benne (départ)")
    end
    io:hold(dt)
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale : à chaque image, avant la conduite ; true = l'image est prise (machine arrêtée)
-- ------------------------------------------------------------------------------------------------------------
function FC.update(task, c, dt)
    local st = task.state
    -- (21/11, 1.1.7.8 champ 13 : « démarré sans déplier la buse », goulotte sortie seulement à la première baisse)
    -- jamais d'avance sans goulotte complètement sortie : commandée dès le dépli, machine retenue tant qu'elle sort
    -- (au départ et à chaque reprise ; le dépli et le calcul du chemin continuent)
    if st ~= "fin" and st ~= "fini" and st ~= "pause" and st ~= "carburant" and st ~= "vide" and task.io ~= nil
        and task.io.pipeFullyOut ~= nil then
        local io = task.io
        local now = io:now()
        if not io:pipeFullyOut() then
            if c.pipeTry == nil or now - c.pipeTry >= FC.CHECK then
                c.pipeTry = now
                c.pipe = true
                io:setPipe(true)
            end
            if st ~= "depli" and st ~= "calcul" then
                if not c.pipeHold then
                    c.pipeHold = true
                    c.pipeHoldStart = now
                    log("%s : ensileuse : goulotte pas encore complètement sortie : arrêt au point %d (%s) jusqu'à ce qu'elle soit sortie",
                        task:name(), task.idx or 0, tostring(st))
                end
                if task.noteWait ~= nil then
                    task:noteWait("goulotte qui sort")
                end
                io:hold(dt)
                return true
            end
        elseif c.pipeHold then
            c.pipeHold = false
            log("%s : ensileuse : goulotte sortie (%.1f s) : départ", task:name(), (now - (c.pipeHoldStart or now)) / 1000)
        end
    end
    -- (20/11, 1.1.7.4 : bloquée « dépli de l'outil ») le dépli se fait d'abord, l'attente de la benne ensuite
    -- (20/11, 1.1.7.6 : chercheur figé, « retiré de la file du calcul », « calcul du trajet (44 s) ») le calcul du
    -- chemin aussi se finit ; elle attend ensuite, avant de rouler
    if not c.started and st ~= "depli" and st ~= "calcul" and st ~= "fin" and st ~= "fini" and st ~= "pause" and st ~= "carburant" and st ~= "vide" and task.io ~= nil then
        c.timer = c.timer + (dt or 0)
        local gated = FC.startGate(task, c, task.io:now(), dt)
        if c.timer >= FC.CHECK then
            c.timer = 0
        end
        if gated then
            return true
        end
    end
    if st == "fin" or st == "fini" or st == "pause" or st == "carburant" or st == "vide" or st == "calcul" then
        c.slow = false
        return false
    end
    local io = task.io
    local now = io:now()
    c.timer = c.timer + (dt or 0)
    if c.timer >= FC.CHECK then
        c.timer = 0
        c.ready, c.why = io:chopperReady()
        c.buffer = io:chopperBuffer()
        if c.relayUntil ~= nil then
            c.relayDist = io.unloaderDistance ~= nil and io:unloaderDistance() or false -- (18/11) relève en cours, false : aucune benne
        end
    end
    -- goulotte sortie dès la première baisse, gardée jusqu'à la fin
    if not c.pipe and task.toolCmd == "down" then
        c.pipe = true
        io:setPipe(true)
        log("%s : ensileuse : goulotte sortie (bec baissé au point %d)", task:name(), task.idx)
    end
    local full = c.buffer ~= nil and c.buffer >= FC.BUFFER_FULL
    local missing = not c.ready or full
    if FC.relayCovers(task, c, now, missing, full) then
        missing = false -- (18/11) relève : la benne suivante arrive, on continue (voir plus bas)
    end

    -- arrêtée sans benne : reprise au même point quand une benne est là depuis RESUME_STEADY
    if c.waiting then
        if missing then
            FC.callUnloader(task, c, now)
            c.readySince = nil
        else
            c.readySince = c.readySince or now
        end
        if c.readySince == nil or now - c.readySince < FC.RESUME_STEADY then
            c.stats.waitMs = c.stats.waitMs + (dt or 0)
            if now - (c.waitLogged or 0) >= FC.WAIT_LOG_GAP then
                c.waitLogged = now
                log("%s : toujours sans benne au point %d (%s, réservoir %d %%)", task:name(), task.idx, tostring(c.why), pct(c.buffer))
            end
            io:hold(dt)
            return true
        end
        endWait(task, c, now)
    end
    if c.relowering then
        if io:toolIsLowered() or now - c.relowerStart >= FC.RELOWER_TIMEOUT then
            c.relowering = false
            log("%s : bec rebaissé%s, l'ensilage reprend", task:name(), io:toolIsLowered() and "" or " (délai dépassé)")
        else
            io:hold(dt)
            return true
        end
    end

    -- arrêt demandé par une benne
    if c.holdUntil ~= nil then
        if now < c.holdUntil then
            io:hold(dt)
            return true
        end
        c.holdUntil = nil
    end

    local maneuver = task:inManeuver()
    local cutting = task.toolCmd == "down" and not maneuver
    if not missing then
        if c.slow then
            log("%s : benne en place (%s) : vitesse de travail", task:name(), tostring(c.why))
        end
        c.slow = false
        c.missingMs = 0
        if c.pending then
            c.pending = false
            task.emptyPending = c.savedEmptyPending
        end
        return false
    end

    if cutting then
        c.missingMs = c.missingMs + (dt or 0)
        if full or c.missingMs >= FC.STOP_AFTER then
            startWait(task, c, now, full and string.format("réservoir plein %d %%", pct(c.buffer)) or c.why)
            io:hold(dt)
            return true
        end
        if c.missingMs >= FC.SLOW_AFTER and not c.slow then
            c.slow = true
            c.stats.slows = c.stats.slows + 1
            log("%s : plus de benne sous la goulotte (%s) : ralentit à %d km/h", task:name(), tostring(c.why), FC.SLOW_KMH)
        end
        return false
    end

    -- hors culture : la manœuvre, la liaison ou le chemin continuent, pas de baisse sans benne
    c.slow = false
    c.missingMs = 0
    if c.why == "aucune benne" then
        -- (24/11, champ 27, partie rechargée en bout de ligne : elle faisait son demi-tour seule, les bennes pas encore
        -- revenues) aucune benne attribuée du tout : elle n'avance pas, même en manœuvre, elle attend sur place ;
        -- une benne attribuée mais loin (demi-tour pendant le travail) : la manœuvre continue comme avant
        startWait(task, c, now, c.why)
        io:hold(dt)
        return true
    end
    if maneuver or not FC.towardCrop(task) then
        if not c.pending then
            c.pending = true
            c.savedEmptyPending = task.emptyPending
            task.emptyPending = true
            c.stats.pendings = c.stats.pendings + 1
            log("%s : pas de benne (%s) pendant une manœuvre : arrêt avant d'entrer dans la culture", task:name(), tostring(c.why))
        end
        return false
    end
    -- devant la culture, bec levé : on attend la benne ici
    startWait(task, c, now, c.why)
    io:hold(dt)
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes de FieldWorkTask (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil then
    local baseSetUp = FieldWorkTask.setUp
    function FieldWorkTask:setUp()
        baseSetUp(self)
        if self.chopper == nil and FC.isChopperProfile(self.opts ~= nil and self.opts.profile or nil) and self.io ~= nil
            and self.io.chopperReady ~= nil then
            self.chopper = FC.new(self)
            log("%s : ensileuse : pas de trémie, coupe seulement avec une benne sous la goulotte, signaux pour les bennes", self:name())
        end
    end

    -- (21/11, 1.1.8.3 champ 13 : « aucun chemin vers le point de départ ») ensileuse : le point visé est devant elle,
    -- dans son cap, à côté de sa ligne : elle y va tout droit (bec baissé au début du rang, comme le plan), jamais par le
    -- chercheur de chemin qui refuse la culture
    FC.JOIN_AHEAD = 30   -- m devant elle au plus
    FC.JOIN_BEHIND = 2   -- m derrière elle au plus (point déjà passé de peu : on repart d'ici)
    FC.ON_POINT = 8      -- m : machine sur le point visé (bout de ligne), elle repart d'ici
    -- (22/11, 1.2.2.9 champ 27 : Big X à côté du début de la ligne 12, collée au maïs, « aucun chemin vers le point de
    -- départ ») point visé à moins de BACK_JOIN_NEAR m : recul en courbe sur la ligne, BACK_JOIN_LINE m avant le point,
    -- dans son axe, puis tout droit jusqu'au point (sans le chercheur de chemin) ; recul refusé s'il passe dans la culture
    FC.BACK_JOIN_NEAR = 25
    FC.BACK_JOIN_LINE = 12
    function FC.backJoin(task, pose, why)
        local F = FieldWorkTaskFollow
        local x, z, hx, hz = task.io:tractorPose()
        local d = math.sqrt((pose.tx - x) ^ 2 + (pose.tz - z) ^ 2)
        if d > FC.BACK_JOIN_NEAR or hx == nil then
            return false
        end
        local hl = math.sqrt(hx * hx + hz * hz)
        if hl < 0.01 then
            return false
        end
        hx, hz = hx / hl, hz / hl
        local px, pz = pose.tx - pose.dx * FC.BACK_JOIN_LINE, pose.tz - pose.dz * FC.BACK_JOIN_LINE
        local k = math.max(4, math.sqrt((px - x) ^ 2 + (pz - z) ^ 2) / 2)
        local x1, z1 = x - hx * k, z - hz * k
        local x2, z2 = px + pose.dx * k, pz + pose.dz * k
        local crop = PathFinderModule ~= nil and PathFinderModule.getMapCropAt or nil
        local pts = {}
        for i = 0, 12 do
            local t = i / 12
            local u = 1 - t
            local qx = u * u * u * x + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t * px
            local qz = u * u * u * z + 3 * u * u * t * z1 + 3 * u * t * t * z2 + t * t * t * pz
            if crop ~= nil and i >= 2 then
                local ok, c = pcall(crop, qx, qz)
                if ok and type(c) == "number" and c ~= 0 then
                    log("%s : ensileuse : %s : recul vers la ligne refusé (culture en %.0f, %.0f)", task:name(), tostring(why), qx, qz)
                    return false
                end
            end
            pts[#pts + 1] = { x = qx, z = qz }
        end
        log("%s : ensileuse : %s : point %d à %.0f m : recul sur la ligne (%.0f m avant le point, dans son axe), puis tout droit",
            task:name(), tostring(why), task.idx - 1, d, FC.BACK_JOIN_LINE)
        task:queueLeg(task:virtualLeg(pts, true, "tractor", "recul reprise", F.REVERSE_SPEED, true))
        task:queueLeg(task:virtualLeg({ { x = px, z = pz }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
        task:setState("recul")
        return true
    end

    local baseDirectJoin = FieldWorkTask.directJoin
    function FieldWorkTask:directJoin(ax, az, pose, zones, why, back)
        local F = FieldWorkTaskFollow
        if pose ~= nil and F ~= nil and FC.isChopperProfile(self.opts ~= nil and self.opts.profile or nil) then
            local x, z, hx, hz = self.io:tractorPose()
            local lx, lz = F.left(pose.dx, pose.dz)
            local lateral = math.abs((x - pose.tx) * lx + (z - pose.tz) * lz)
            local along = (pose.tx - x) * pose.dx + (pose.tz - z) * pose.dz
            local angle = math.abs(F.angle(pose.dx, pose.dz, hx, hz))
            -- (21/11, 1.1.8.6 bout de ligne : déjà SUR le point visé, la ligne d'approche partait hors du champ) à moins de
            -- FC.ON_POINT m du point : elle repart de là, sans ligne d'approche ni calcul de chemin
            local onPoint = math.sqrt((pose.tx - x) ^ 2 + (pose.tz - z) ^ 2) <= FC.ON_POINT and angle <= math.rad(90)
            if onPoint or (angle <= FieldWorkTask.MERGE_ANGLE and lateral <= FieldWorkTask.MERGE_LATERAL and along >= -FC.JOIN_BEHIND and along <= FC.JOIN_AHEAD) then
                if onPoint then
                    along = 0
                end
                local j = self.idx
                log("%s : ensileuse : %s : point %d devant elle (%.1f m de côté, %.0f m devant, %.0f°) : tout droit, sans calcul de chemin",
                    self:name(), tostring(why), j - 1, lateral, along, math.deg(angle))
                if along > 0.5 then
                    self:queueLeg(self:virtualLeg({ { x = x, z = z }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
                    self:setState("approche")
                else
                    self.joinIdx = nil
                    if self.an.down[j - 1] and self.toolCmd ~= "down" then
                        self.forceLower = j - 1
                    end
                    self:setState("rang")
                end
                return true
            end
        end
        if pose ~= nil and F ~= nil and FC.isChopperProfile(self.opts ~= nil and self.opts.profile or nil) and FC.backJoin(self, pose, why) then
            return true
        end
        return baseDirectJoin(self, ax, az, pose, zones, why, back)
    end

    -- (24/11 18:42, champ 27 : plan fini, la 728 continuait la poursuite puis reculait vers sa place à côté de l'ensileuse
    -- arrêtée) le signal de fin de chantier des bennes attendait 20 s d'ensileuse sans conducteur
    -- (HarvestManagerChopperJob.lua) ; elle ne les avait jamais : repli, barre à reposer, nouvel essai chaque minute.
    -- Plan fini = chantier fini : les bennes le savent tout de suite (vider puis parking, CombineUnloaderModeJobDone.lua)
    function FC.tellUnloadersJobDone(task)
        local manager = ADHarvestManager
        local vehicle = task.vehicle
        if manager == nil or manager.onChopperJobDone == nil or manager.harvesters == nil or vehicle == nil then
            return
        end
        for _, harvester in pairs(manager.harvesters) do
            local driven = harvester
            if harvester.isTrailedHarvester then
                driven = harvester.trailingVehicle
            end
            local root = driven ~= nil and driven.getRootVehicle ~= nil and driven:getRootVehicle() or driven
            if (driven == vehicle or root == vehicle) and harvester.ad ~= nil and harvester.ad.isChopper and not harvester.ad.jobDone then
                log("%s : plan fini, chantier terminé : ses bennes sont prévenues tout de suite (vider puis parking)", task:name())
                manager:onChopperJobDone(harvester, driven)
                return
            end
        end
        log("%s : plan fini, mais l'ensileuse n'est pas connue du gestionnaire des bennes (ou chantier déjà terminé) : aucun signal envoyé", task:name())
    end

    local baseUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt)
        local c = self.chopper
        if c ~= nil and not self.aborted and self.geo ~= nil then
            if FC.update(self, c, dt) then
                return
            end
        end
        local before = self.state
        baseUpdate(self, dt)
        if c ~= nil and before ~= "fini" and self.state == "fini" then
            log("%s : ensileuse : fin du plan, %d arrêt(s) sans benne (%.0f s), %d ralenti(s), %d arrêt(s) demandé(s) par les bennes",
                self:name(), c.stats.waits, c.stats.waitMs / 1000, c.stats.slows, c.stats.holds)
            local ok, err = pcall(FC.tellUnloadersJobDone, self)
            if not ok then
                log("%s : signal de fin de chantier aux bennes en erreur : %s", self:name(), tostring(err))
            end
        end
    end

    local baseSpeed = FieldWorkTask.legSpeed
    function FieldWorkTask:legSpeed(leg, s)
        local speed = baseSpeed ~= nil and baseSpeed(self, leg, s) or nil
        local c = self.chopper
        if c ~= nil and c.slow and speed ~= nil then
            return math.min(speed, FC.SLOW_KMH)
        end
        return speed
    end

    local baseInfo = FieldWorkTask.getInfoText
    function FieldWorkTask:getInfoText()
        if self.chopper ~= nil and (self.chopper.waiting or self.chopper.startWait) then
            return "Ensileuse : attend une benne"
        end
        if baseInfo == nil then
            return nil
        end
        return baseInfo(self)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Liens avec le jeu (FieldWorkTaskGame) : benne en place, petit réservoir de l'ensileuse
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTaskGame ~= nil then
    local GM = FieldWorkTaskGame

    local function safe(f, ...)
        if type(f) ~= "function" then
            return nil
        end
        local ok, a, b = FarmPilotCall(f, ...)
        if ok then
            return a, b
        end
        return nil
    end

    -- (22/11) benne non pleine (hors attelage de l'ensileuse) dont le centre est à moins de SPOUT_NEAR m, à plat, du
    -- bout de la goulotte : nom, ou nil
    function GM:fcTrailerNearSpout(h, node)
        local tip = type(node) == "table" and node.node or nil
        if tip == nil or getWorldTranslation == nil then
            return nil
        end
        local okT, tx, _, tz = pcall(getWorldTranslation, tip)
        if not okT or tx == nil then
            return nil
        end
        local root = h.getRootVehicle ~= nil and safe(h.getRootVehicle, h) or h
        local best, bestD = nil, FC.SPOUT_NEAR
        for _, o in pairs(AutoDrive ~= nil and AutoDrive.getAllVehicles ~= nil and AutoDrive.getAllVehicles() or {}) do
            if type(o) == "table" and o ~= h and o.rootNode ~= nil and o.spec_trailer ~= nil and o.getFillUnits ~= nil
                and o.getFillUnitFreeCapacity ~= nil then
                local oRoot = o.getRootVehicle ~= nil and safe(o.getRootVehicle, o) or o
                if oRoot ~= root then
                    local okP, x, _, z = pcall(getWorldTranslation, o.rootNode)
                    if okP and x ~= nil then
                        local d = math.sqrt((x - tx) ^ 2 + (z - tz) ^ 2)
                        if d < bestD then
                            local free = 0
                            for i, _ in pairs(safe(o.getFillUnits, o) or {}) do
                                free = free + (safe(o.getFillUnitFreeCapacity, o, i) or 0)
                            end
                            if free > 0 then
                                best, bestD = o, d
                            end
                        end
                    end
                end
            end
        end
        if best == nil then
            return nil
        end
        local name = best.getName ~= nil and safe(best.getName, best) or "benne"
        return string.format("%s à %.0f m", tostring(name), bestD)
    end

    -- benne en place : true / false, raison (pour le journal)
    function GM:chopperReady()
        local h = self.harvester ~= nil and self:harvester() or nil
        if h == nil then
            return true, "machine illisible"
        end
        local now = self.now ~= nil and self:now() or 0
        local node = safe(h.getCurrentDischargeNode, h)
        if type(node) == "table" and node.dischargeObject ~= nil then
            self.fcSpoutSeen = now
            return true, "benne sous la goulotte"
        end
        if self.isDischarging ~= nil and self:isDischarging() then
            self.fcSpoutSeen = now
            return true, "ensilage qui coule"
        end
        -- (22/11, « elle doit faire comme si j'étais la benne qui vient et me remplir vu que je la suis ») benne
        -- conduite par le joueur ou par AD : n'importe quelle benne non pleine près du bout de la goulotte compte
        local who = self.fcTrailerNearSpout ~= nil and self:fcTrailerNearSpout(h, node) or nil
        if who ~= nil then
            self.fcSpoutSeen = now
            return true, "benne près de la goulotte (" .. who .. ")"
        end
        if self.fcSpoutSeen ~= nil and now - self.fcSpoutSeen < FC.SPOUT_MEMORY then
            return true, "benne vue sous la goulotte à l'instant"
        end
        local d = self.unloaderDistance ~= nil and self:unloaderDistance() or nil
        if d ~= nil and d <= FC.READY_NEAR then
            return true, string.format("benne à %.0f m", d)
        end
        if d ~= nil then
            return false, string.format("benne à %.0f m", d)
        end
        return false, "aucune benne"
    end

    -- (20/11) mise en route de l'ensileuse (éjection ouverte) : « déjà », « oui », « non » (le jeu refuse) ou nil
    function GM:chopperTurnOn()
        local h = self.harvester ~= nil and self:harvester() or nil
        if h == nil or h.setIsTurnedOn == nil or h.getIsTurnedOn == nil then
            return nil
        end
        if safe(h.getIsTurnedOn, h) == true then
            return "déjà"
        end
        if h.getCanBeTurnedOn ~= nil and safe(h.getCanBeTurnedOn, h) == false then
            return "non"
        end
        safe(h.setIsTurnedOn, h, true)
        return "oui"
    end

    -- (21/11) benne en « Décharger moissonneuse » vers le champ de l'ensileuse (même 1re destination), pas encore
    -- attribuée, à moins de 'near' m : attribuée à l'ensileuse (comme l'appel du gestionnaire) ; nom, distance ou nil
    function GM:enrollUnloader(near)
        local h = self.harvester ~= nil and self:harvester() or nil
        local hm = ADHarvestManager
        if h == nil or hm == nil or AutoDrive.getAllVehicles == nil or AutoDrive.getDistanceBetween == nil or AutoDrive.MODE_UNLOAD == nil
            or CombineUnloaderMode == nil then
            return nil
        end
        -- (21/11, 1.1.8.2 champ 13 : la 942 garée au bord du champ, l'ensileuse attendait la 728 à 484 m) comme sous
        -- Courseplay : la benne libre la plus proche ; une benne attitrée encore en route plus loin est remplacée par
        -- une benne libre plus proche, elle reste disponible
        local assigned = hm.getAssignedUnloader ~= nil and safe(hm.getAssignedUnloader, hm, h) or nil
        local root = h.getRootVehicle ~= nil and safe(h.getRootVehicle, h) or h
        local assignedD = nil
        if assigned ~= nil then
            local am = assigned.ad ~= nil and assigned.ad.modes ~= nil and assigned.ad.modes[AutoDrive.MODE_UNLOAD] or nil
            assignedD = safe(AutoDrive.getDistanceBetween, assigned, root)
            if am == nil or am.state ~= CombineUnloaderMode.STATE_DRIVE_TO_COMBINE or type(assignedD) ~= "number" or assignedD <= FC.SWITCH_FAR then
                return nil
            end
            near = math.min(near, assignedD - FC.SWITCH_GAIN)
        end
        local hsm = root.ad ~= nil and root.ad.stateModule or nil
        local field = hsm ~= nil and safe(hsm.getFirstMarker, hsm) or nil
        if field == nil then
            return nil
        end
        local best, bestD = nil, nil
        for _, v in pairs(AutoDrive.getAllVehicles() or {}) do
            local sm = v ~= nil and v ~= root and v.ad ~= nil and v.ad.stateModule or nil
            local mode = sm ~= nil and v.ad.modes ~= nil and v.ad.modes[AutoDrive.MODE_UNLOAD] or nil
            if mode ~= nil and safe(sm.isActive, sm) == true and safe(sm.getMode, sm) == AutoDrive.MODE_UNLOAD
                and safe(sm.getFirstMarker, sm) == field and mode.combine == nil
                and (mode.state == CombineUnloaderMode.STATE_WAIT_TO_BE_CALLED
                    or (mode.state == CombineUnloaderMode.STATE_DRIVE_TO_START and FC.onHarvesterField(v, root))) then
                local d = safe(AutoDrive.getDistanceBetween, v, root)
                if type(d) == "number" and d <= near and (bestD == nil or d < bestD) then
                    best, bestD = v, d
                end
            end
        end
        if best == nil then
            return nil
        end
        local prevName = nil
        if assigned ~= nil then
            -- la benne attitrée en route quitte l'ensileuse et redevient disponible (attente d'appel, dans la file)
            local am = assigned.ad.modes[AutoDrive.MODE_UNLOAD]
            if type(hm.activeUnloaders) == "table" then
                table.removeValue(hm.activeUnloaders, assigned)
            end
            if assigned.ad.taskModule ~= nil then
                safe(assigned.ad.taskModule.abortAllTasks, assigned.ad.taskModule)
            end
            am.combine = nil
            safe(am.setToWaitForCall, am)
            if hm.registerAsUnloader ~= nil and am.state == CombineUnloaderMode.STATE_WAIT_TO_BE_CALLED then
                safe(hm.registerAsUnloader, hm, assigned)
            end
            prevName = assigned.getName ~= nil and safe(assigned.getName, assigned) or "?"
        end
        local mode = best.ad.modes[AutoDrive.MODE_UNLOAD]
        if mode.state ~= CombineUnloaderMode.STATE_WAIT_TO_BE_CALLED then
            if best.ad.taskModule ~= nil then
                safe(best.ad.taskModule.abortAllTasks, best.ad.taskModule)
            end
            safe(mode.setToWaitForCall, mode)
        end
        if mode.state ~= CombineUnloaderMode.STATE_WAIT_TO_BE_CALLED then
            return nil -- remorque pleine : elle part vider
        end
        -- (21/11, 1.1.7.8 champ 13 : la 942 appelée s'est garée par la culture au lieu de venir sous la goulotte)
        -- setToWaitForCall met une attente au champ (« Va se garer ») dans la file des tâches, assignToHarvester
        -- n'arrête que la tâche en cours : la file est vidée, la benne va directement sous la goulotte
        if best.ad.taskModule ~= nil then
            safe(best.ad.taskModule.abortAllTasks, best.ad.taskModule)
        end
        if hm.setStickyUnloader ~= nil then
            safe(hm.setStickyUnloader, hm, h, best)
        end
        safe(mode.assignToHarvester, mode, h)
        if mode.combine ~= h then
            return nil
        end
        if type(hm.activeUnloaders) == "table" and not table.contains(hm.activeUnloaders, best) then
            table.insert(hm.activeUnloaders, best)
        end
        if type(hm.idleUnloaders) == "table" then
            table.removeValue(hm.idleUnloaders, best)
        end
        return best.getName ~= nil and safe(best.getName, best) or "?", bestD, prevName, assignedD
    end

    -- (21/11) goulotte complètement sortie (état visé atteint, pas repliée) ; sans goulotte mobile : true
    function GM:pipeFullyOut()
        local h = self.harvester ~= nil and self:harvester() or nil
        local p = h ~= nil and h.spec_pipe or nil
        if p == nil or p.currentState == nil then
            return true
        end
        return p.currentState >= 2 and (p.targetState == nil or p.targetState == p.currentState)
    end

    -- part du petit réservoir de l'ensileuse (0..1), nil si illisible
    function GM:chopperBuffer()
        if self.harvestFill ~= nil then
            return self:harvestFill()
        end
        return nil
    end
end

return FC
