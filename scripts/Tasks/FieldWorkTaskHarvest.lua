-- ============================================================================================================
-- FarmPilot : FieldWorkTaskHarvest.lua
-- Travail au champ, RÉCOLTE : la moissonneuse et les récolteuses (pommes de terre, betteraves…) conduites par notre
-- plan (FieldWorkTask). Trémie, goulotte, arrêts demandés par les bennes, état « en virage » lu par les bennes.
-- Jamais l'ensileuse (logique à part) : profil d'outil kind « recolte » avec entrySquare (FPToolProfile.kindOf).
-- 17/11/2026
--
-- Règles appliquées :
-- - coupe baissée avant la culture, levée après : points du plan (FieldWorkTask, inchangé) ; la batteuse reste en
--   route pendant les demi-tours (seule la coupe se lève), arrêtée à la fin du plan ;
-- - goulotte : sortie quand une benne de cette machine arrive à moins de PIPE_NEAR m (appelée par ADHarvestManager)
--   ou quand la trémie est pleine et que la machine attend ; rentrée PIPE_CLOSE_DELAY ms après, jamais pendant
--   que le grain coule : la benne sous la goulotte est remplie en roulant ;
-- - trémie pleine (FULL) sans grain qui coule : JAMAIS en pleine manœuvre (la manœuvre finit, pas de baisse, arrêt
--   avant d'entrer dans la ligne suivante) ; sur une ligne ou une liaison : arrêt au point même ; attente (goulotte
--   sortie, les bennes sont appelées comme avec Courseplay) ; trémie redescendue sous RESUME : reprise EXACTE au même
--   point, la coupe rebaissée d'abord si elle travaillait (le jeu la relève quand la trémie est pleine) ;
-- - arrêt demandé par une benne (holdCPCombine des bennes, adaptateur CombineUnloaderModeFpPlan.lua) : machine
--   arrêtée HOLD_MAX ms au plus par demande, rien d'autre ne change ;
-- - « en virage » pour les bennes : manœuvre, recul ou liaison du plan (pas pendant l'attente trémie pleine) ;
-- - journal [FP-Plan] : trémie pleine, attente, reprise, goulotte sortie / rentrée.
-- - (18/11) goulotte qui ne donne pas sur du récolté (1er tour, goulotte côté culture) : jamais de vidage en roulant
--   (goulotte gardée rentrée à l'approche d'une benne) ; à 90 % la machine se fait la place (poche ou recul de côté,
--   FieldWorkTaskPocket.lua) ; pleine sans place : arrêt, goulotte rentrée, « Trémie pleine : pas de place pour la
--   benne », nouvel essai du recul de temps en temps.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask:setUp, :update, :getInfoText ;
-- liens avec le jeu ajoutés à FieldWorkTaskGame (harvestFill, setPipe, pipeIsOut, isDischarging, unloaderDistance).
-- Chargé par register.lua après FieldWorkTaskGame.lua. Lu par CombineUnloaderModeFpPlan.lua (signaux des bennes).
-- ============================================================================================================

FieldWorkTaskHarvest = {}
local FH = FieldWorkTaskHarvest

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FH.FULL = 0.99              -- part de la trémie : pleine
FH.RESUME = 0.95            -- part de la trémie : en dessous, la machine repart
FH.PIPE_NEAR = 30           -- m : benne de cette machine plus près = goulotte sortie
FH.PIPE_CLOSE_DELAY = 3000  -- ms sans raison de la garder sortie avant de la rentrer
FH.HOLD_MAX = 1000          -- ms d'arrêt au plus par demande d'une benne
FH.FILL_CHECK = 250         -- ms entre deux lectures de la trémie
FH.RELOWER_TIMEOUT = 8000   -- ms au plus pour rebaisser la coupe à la reprise
FH.FULL_LOG_GAP = 60000     -- ms entre deux lignes « attend une benne »
-- (22/11, 1.2.1.9) en bout de champ, place manquante pour remonter la file : elle attend que le tracteur la vide ;
-- si même après vidage elle n'y arrive pas, elle repart quand même
FH.RATE_MIN_M = 5           -- m récoltés au moins entre deux mesures du remplissage (part de trémie par mètre)
FH.RATE_KEEP = 0.7          -- poids de l'ancienne mesure (moyenne glissante)
FH.ROW_MARGIN = 1.05        -- remplissage prévu du rang suivant x ça (marge)
-- (02/12) rang plus long que toute la trémie : arrêt avant lui seulement si la trémie a déjà au moins ça (sinon
-- attente sans fin d'une benne qui n'a rien à prendre) ; vendangeuse : vidée en bout de rang (FH.vineDrain)
FH.LONG_ROW_FILL = 0.15
-- (02/12) vendangeuse arrêtée pour vider (entrée du rang, dans l'axe) : la benne se met en travers au bout de la vigne,
-- derrière elle (CombineUnloaderModeVine.lua, ADVineUnload.readyPlace) ; la vendangeuse recule tout droit jusqu'à ce
-- que son arrière passe VINE_DUMP_OVER m au-dessus du bord de la benne (écart mesuré à chaque image), au plus
-- VINE_DUMP_MAX m, vide, puis rejoint l'entrée du rang en avant
FH.VINE_DUMP_OVER = 0.5
FH.VINE_DUMP_MAX = 6

local function PK()
    return FieldWorkTaskPocket
end

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- profil d'outil d'une récolte à trémie (moissonneuse, récolteuse) : jamais l'ensileuse
function FH.isHarvestProfile(profile)
    return type(profile) == "table" and profile.kind == "recolte" and profile.entrySquare == true
end

function FH.new(task)
    return { fill = nil, fillTimer = FH.FILL_CHECK, pipe = nil, pipeSince = 0, holdUntil = nil, waiting = false, pending = false,
        relowering = false, stats = { fulls = 0, waitMs = 0, holds = 0 } }
end

-- [FP-DEBUT Vidage-arret 1.4.3.6]
-- (29/11 : récolteuse à épinards (Oxbo MKB-4TR) « vidée uniquement à l'arrêt, donc à 100 %, ou moins si elle
-- est dans le bon sens et qu'elle sera pleine en bout de ligne » ; « la récolteuse à épinards c'est spécifique »)
-- récolteuse à épinards seulement (catégorie de la boutique ou coupe qui récolte SPINACH) : jamais de vidage en
-- roulant ; pas de reprise tant que ça coule ; arrêt anticipé en bout de rang seulement dans le bon sens (goulotte
-- au-dessus du récolté). Moissonneuses et autres récolteuses : inchangées.
function FH.isSpinach(m)
    if m == nil then
        return false
    end
    if g_storeManager ~= nil and g_storeManager.getItemByXMLFilename ~= nil and m.configFileName ~= nil then
        local ok, item = FarmPilotCall(g_storeManager.getItemByXMLFilename, g_storeManager, m.configFileName)
        if ok and item ~= nil and type(item.categoryName) == "string" and string.find(string.upper(item.categoryName), "SPINACH", 1, true) then
            return true
        end
    end
    local spec = m.spec_cutter
    if spec ~= nil and type(spec.fruitTypes) == "table" and g_fruitTypeManager ~= nil then
        for k, v in pairs(spec.fruitTypes) do
            for _, idx in ipairs({ v, k }) do
                if type(idx) == "number" then
                    local okF, ft = FarmPilotCall(g_fruitTypeManager.getFruitTypeByIndex, g_fruitTypeManager, idx)
                    if okF and ft ~= nil and type(ft.name) == "string" and string.upper(ft.name) == "SPINACH" then
                        return true
                    end
                end
            end
        end
    end
    return false
end

function FH.stopUnloadOnly(task)
    local h = task ~= nil and task.harvest or nil
    if h == nil then
        return false
    end
    if h.stopOnly == nil then
        local m = task.io ~= nil and task.io.harvester ~= nil and task.io:harvester() or nil
        local ok, r = FarmPilotCall(FH.isSpinach, m)
        h.stopOnly = ok and r == true
        if h.stopOnly then
            log("%s : récolteuse à épinards : vidage seulement à l'arrêt", task:name())
        end
    end
    return h.stopOnly
end
-- [FP-FIN Vidage-arret 1.4.3.6]

-- l'arrêt d'une benne (adaptateur des bennes)
function FH.hold(task, ms)
    local h = task ~= nil and task.harvest or nil
    if h == nil or task.io == nil then
        return
    end
    local now = task.io:now()
    local untilT = now + math.min(tonumber(ms) or 200, FH.HOLD_MAX)
    if h.holdUntil == nil or now >= h.holdUntil then
        h.stats.holds = h.stats.holds + 1
    end
    if h.holdUntil == nil or untilT > h.holdUntil then
        h.holdUntil = untilT
    end
end

-- [FP-DEBUT benne-attend-arracheuse-alignee] arracheuse en demi-tour de bout de ligne (FieldWorkTaskObstacle.lua,
-- rootKTurn) : pas encore droite et avancée dans son rang ; aucune benne ne vient la vider
function FH.rootTurnPending(task)
    return task ~= nil and task.fpRootTurn == true and task.leg ~= nil and task.leg.hand ~= nil and not task.aborted
end
-- [FP-FIN benne-attend-arracheuse-alignee]

-- en virage pour les bennes : manœuvre, recul ou liaison du plan
function FH.isTurning(task)
    local h = task ~= nil and task.harvest or nil
    if h == nil then
        return false
    end
    if FH.rootTurnPending(task) then
        return true -- [FP benne-attend-arracheuse-alignee]
    end
    if h.waiting then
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

-- [FP-DEBUT Moteur-vidage 1.4.4.3]
function FH.keepMotor(task, h, st)
    local v = task.io ~= nil and task.io.vehicle or nil
    local sdm = v ~= nil and v.ad ~= nil and v.ad.specialDrivingModule or nil
    if sdm == nil then
        return
    end
    local keep = st ~= "fin" and st ~= "fini" and (h.waiting == true or FH.isInPocket(task)
        or FH.rootUnloader(task) == "vide") -- [FP arracheuse-videe-jusqu-au-bout] retenue par sa benne au milieu d'un rang aussi
    if keep then
        if not h.fpKeepMotor then
            h.fpKeepMotor = true
            h.fpKeepMotorPrev = sdm.motorShouldNotBeStopped
            log("%s : attente de la benne : moteur gardé en marche", task:name())
        end
        sdm.motorShouldNotBeStopped = true
        if v.getIsMotorStarted ~= nil and not v:getIsMotorStarted() and v.getCanMotorRun ~= nil and v:getCanMotorRun() and v.startMotor ~= nil then
            v:startMotor()
            log("%s : moteur remis en marche pour vider", task:name())
        end
    elseif h.fpKeepMotor then
        h.fpKeepMotor = nil
        sdm.motorShouldNotBeStopped = h.fpKeepMotorPrev == true
        h.fpKeepMotorPrev = nil
    end
end
-- [FP-FIN Moteur-vidage 1.4.4.3]

-- trémie pleine, la machine attend une benne
function FH.isWaitingFull(task)
    local h = task ~= nil and task.harvest or nil
    if h ~= nil and PK() ~= nil and PK().isWaiting(task) then
        return true
    end
    return h ~= nil and h.waiting == true and h.noPlace ~= true
end

-- (18/11) poche ou place du recul : la benne vient, vide, puis recule (FieldWorkTaskPocket.lua)
function FH.isInPocket(task)
    return PK() ~= nil and PK().inPocket(task)
end

-- (18/11) vidage en roulant permis ici : la goulotte donne sur du récolté
function FH.rollingAllowed(task)
    return PK() == nil or PK().rollingAllowed(task)
end

-- [FP-DEBUT bennes-apres-entree] (06/12) passes d'entrée pas encore finies : le plan commence par l'entrée (points
-- « entry » et leurs reculs / liaisons « turn ») et la machine n'en est pas sortie. Les bennes ne sont pas appelées
-- avant (CombineUnloaderModeFpPlan.lua, AutonomousUnloaderAutoPick.lua, AutonomousHarvesterUnloaders.lua), sauf
-- trémie pleine à l'arrêt (sinon attente sans fin). Jamais l'ensileuse (tâche à part).
function FH.entryPending(task)
    local wps = task ~= nil and task.wps or nil
    if task == nil or task.harvest == nil or task.aborted or wps == nil or wps[1] == nil or wps[1].kind ~= "entry" then
        return false
    end
    if task.fpEntryEnd == nil then
        local k = 1
        while wps[k] ~= nil and (wps[k].kind == "entry" or wps[k].kind == "turn") do
            k = k + 1
        end
        task.fpEntryEnd = k
    end
    if (task.idx or 1) < task.fpEntryEnd then
        return not FH.isWaitingFull(task)
    end
    return false
end
-- [FP-FIN bennes-apres-entree]

-- au travail (pour les bennes : « conducteur au travail ») : plan en cours, pas fini
function FH.isWorking(task)
    local h = task ~= nil and task.harvest or nil
    if h == nil or task.aborted then
        return false
    end
    local st = task.state
    return st ~= "fin" and st ~= "fini" and st ~= "carburant" and st ~= "vide"
end

-- [FP-DEBUT arracheuse-videe-jusqu-au-bout]
-- arracheuse ou moissonneuse arrêtée et sa benne : "vide" (benne arrêtée sous le bras, vidage à l'arrêt en cours),
-- "arrive" (elle roule encore vers le bras), nil (pas de benne, ou une autre machine) ; puis le nom de la benne et la
-- place en toutes lettres
function FH.rootUnloader(task)
    local io = task ~= nil and task.io or nil
    if io == nil or io.rootUnloaderState == nil then
        return nil
    end
    local ok, state, name, place, follows, root = FarmPilotCall(io.rootUnloaderState, io)
    if not ok then
        return nil
    end
    if follows then
        -- benne venue en suivant la machine (FollowCombineTask) : seulement la machine déjà arrêtée. Moissonneuse : seulement
        -- l'arrêt avant le demi-tour (rang suivant trop long) ; pleine en plein rang elle repart et vide en roulant
        local h = task.harvest
        if h == nil or not h.waiting or not (root or h.anticipated) then
            return nil
        end
    end
    return state, name, place
end

-- tant que la benne est sous le bras, la machine reste arrêtée et « en attente » : bras sorti, moteur en marche.
-- Repartir plus tôt (le rang suivant tient) coupait son moteur, donc le vidage. La benne finit elle-même le vidage :
-- machine vide ou benne pleine (EmptyHarvesterTask) ; true : la machine reste
function FH.keepForUnloader(task, h, state, name, place)
    if state ~= "vide" then
        if h.fpKeptFor ~= nil then
            log("%s : vidage par la benne %s terminé ou abandonné (trémie %d %%)", task:name(), h.fpKeptFor, math.floor((h.fill or 0) * 100 + 0.5))
            h.fpKeptFor = nil
        end
        return false
    end
    if h.fpKeptFor == nil then
        h.fpKeptFor = tostring(name)
        log("%s : benne %s %s : reste arrêtée, moteur en marche, jusqu'à la fin du vidage (trémie %d %%)", task:name(), h.fpKeptFor,
            place or "à sa place", math.floor((h.fill or 0) * 100 + 0.5))
    end
    return true
end
-- [FP-FIN arracheuse-videe-jusqu-au-bout]

-- ------------------------------------------------------------------------------------------------------------
-- Goulotte
-- ------------------------------------------------------------------------------------------------------------
function FH.updatePipe(task, h)
    local io = task.io
    local now = io:now()
    local d = io:unloaderDistance()
    local reason = nil
    if PK() ~= nil and PK().inPocket(task, true) then
        reason = "poche"
    elseif h.waiting and not h.noPlace then
        reason = "trémie pleine"
    elseif FH.rootUnloader(task) == "vide" then -- [FP arracheuse-videe-jusqu-au-bout]
        reason = "benne à sa place"
-- [FP-DEBUT Vidage-arret 1.4.3.6]
    elseif d ~= nil and d <= FH.PIPE_NEAR and FH.rollingAllowed(task) and not FH.stopUnloadOnly(task)
        and not FH.rootTurnPending(task) then -- [FP benne-attend-arracheuse-alignee]
-- [FP-FIN Vidage-arret 1.4.3.6]
        reason = string.format("benne à %.0f m", d)
    elseif io:isDischarging() then
        reason = "grain qui coule"
    end
    if reason ~= nil then
        h.pipeSince = now
        if h.pipe ~= true then
            h.pipe = true
            io:setPipe(true)
            log("%s : goulotte sortie (%s), trémie %d %%", task:name(), reason, math.floor((h.fill or 0) * 100 + 0.5))
        end
    elseif h.pipe == true and now - h.pipeSince >= FH.PIPE_CLOSE_DELAY then
        h.pipe = false
        io:setPipe(false)
        log("%s : goulotte rentrée, trémie %d %%", task:name(), math.floor((h.fill or 0) * 100 + 0.5))
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale : à chaque image, avant la conduite ; true = l'image est prise (machine arrêtée)
-- ------------------------------------------------------------------------------------------------------------
function FH.update(task, h, dt)
    local st = task.state
-- [FP-DEBUT Moteur-vidage 1.4.4.3]
    -- (29/11, Oxbo MKB-4TR : « le moteur était éteint alors rien ne se lançait ») machine arrêtée qui attend une
    -- benne (pleine ou à la place du recul / dans la poche) : moteur jamais coupé par l'arrêt prolongé (le bac basculant
    -- ne vide pas moteur éteint), remis en marche s'il l'a été ; rendu comme avant dès qu'elle repart
    FarmPilotCall(FH.keepMotor, task, h, st)
-- [FP-FIN Moteur-vidage 1.4.4.3]
    -- (18/11) fin du champ juste après le départ de la benne : goulotte rentrée tout de suite (plus d'image pour le
    -- délai de PIPE_CLOSE_DELAY après la fin) ; gardée sortie tant qu'une benne est dessous ou que le grain coule
    if st == "fin" and h.pipe == true then
        local d = task.io:unloaderDistance()
        if (d == nil or d > FH.PIPE_NEAR) and not task.io:isDischarging() then
            h.pipe = false
            task.io:setPipe(false)
            log("%s : goulotte rentrée (fin du champ, plus de benne), trémie %d %%", task:name(), math.floor((h.fill or 0) * 100 + 0.5))
        end
    end
    if st == "fin" or st == "fini" or st == "pause" or st == "carburant" or st == "vide" or st == "calcul" then
        return false
    end
    local io = task.io
    local now = io:now()
    h.fillTimer = h.fillTimer + (dt or 0)
    if h.fillTimer >= FH.FILL_CHECK then
        h.fillTimer = 0
        h.fill = io:harvestFill()
        FH.learnRate(task, h)
    end
    -- (18/11) poche / recul de côté : la manœuvre prend l'image (FieldWorkTaskPocket.lua)
    local taken = PK() ~= nil and PK().update(task, h, dt)
    io.waitsFull = h.waiting == true -- [FP goulotte-pleine-sans-place] lu par FieldWorkTaskPipeFold.lua
    FH.updatePipe(task, h)
    if taken then
        return true
    end

    -- trémie pleine : attente au point, reprise quand une benne l'a vidée
    if h.waiting and FH.vineDumpStep(task, h, dt) then
        h.stats.waitMs = h.stats.waitMs + (dt or 0)
        return true
    end
    if h.waiting then
        local benne, benneName, bennePlace = FH.rootUnloader(task) -- [FP arracheuse-videe-jusqu-au-bout]
        local stay = h.fill ~= nil and h.fill >= FH.RESUME
        if h.anticipated then
            -- attente avant un rang trop long pour la trémie : repart dès que le rang tient, ou après un vidage
            -- (benne partie, grain arrêté), même si le rang ne tient toujours pas
            if io:isDischarging() and benne ~= "arrive" then -- [FP arracheuse-videe-jusqu-au-bout] benne qui roule encore : pas un vidage
                h.sawDischarge = true
            end
            local fits = h.fill ~= nil and h.fill + (h.need or 0) <= FH.FULL
            local emptied = h.sawDischarge and not io:isDischarging()
            stay = not fits and not emptied
-- [FP-DEBUT Vidage-arret 1.4.3.6]
            if FH.stopUnloadOnly(task) and io:isDischarging() then
                stay = true -- jamais de reprise pendant le vidage
            end
-- [FP-FIN Vidage-arret 1.4.3.6]
            stay = stay or benne == "vide" -- [FP arracheuse-videe-jusqu-au-bout]
            if not stay then
                log("%s : %s (trémie %d %%, rang suivant ≈ %d %%) : repart", task:name(), fits and "le rang suivant tient dans la trémie"
                    or "vidée, le rang suivant ne tient toujours pas", math.floor((h.fill or 0) * 100 + 0.5), math.floor((h.need or 0) * 100 + 0.5))
                h.anticipated, h.sawDischarge, h.need = nil, nil, nil
            end
        end
-- [FP-DEBUT Vidage-arret 1.4.3.6]
        if not stay and FH.stopUnloadOnly(task) and io:isDischarging() then
            stay = true -- jamais de reprise pendant le vidage
        end
-- [FP-FIN Vidage-arret 1.4.3.6]
        if FH.keepForUnloader(task, h, benne, benneName, bennePlace) then
            stay = true -- [FP arracheuse-videe-jusqu-au-bout]
        end
        stay = FieldWorkTaskFullStop.keepUntilEmpty(task, h) or stay
        if stay then
            h.stats.waitMs = h.stats.waitMs + (dt or 0)
            if now - (h.waitLogged or 0) >= FH.FULL_LOG_GAP then
                h.waitLogged = now
                log("%s : %s (%d %%) au point %d : %s", task:name(), h.anticipated and "vidage avant le rang suivant, trémie" or "trémie pleine",
                    math.floor(h.fill * 100 + 0.5), task.idx, h.noPlace and "pas de place pour la benne, attend" or "attend une benne")
            end
            io:hold(dt)
            return true
        end
        h.waiting = false
        h.noPlace = false
        task.emptyPending = h.savedEmptyPending
        task:setState(h.savedState or "rang")
        log("%s : trémie à %d %% après %.0f s d'attente : reprise exacte au point %d", task:name(), math.floor((h.fill or 0) * 100 + 0.5),
            (now - h.waitStart) / 1000, task.idx)
        if h.vineDump ~= nil then
            -- vendangeuse reculée vers la benne : retour en avant dans l'axe jusqu'à l'entrée du rang
            h.vineDump = nil
            task.leg = nil
            task:startJoin(task.idx, nil, "vendangeuse vidée : retour à l'entrée du rang")
            return true
        end
        if task.toolCmd == "down" then
            -- le jeu relève la coupe quand la trémie est pleine : rebaissée avant de repartir
            io:lowerTool()
            task.toolCmdTime = now
            h.relowering = true
            h.relowerStart = now
        end
    end
    if h.relowering then
        if io:toolIsLowered() or now - h.relowerStart >= FH.RELOWER_TIMEOUT then
            h.relowering = false
            log("%s : coupe rebaissée%s, la récolte reprend", task:name(), io:toolIsLowered() and "" or " (délai dépassé)")
        else
            io:hold(dt)
            return true
        end
    end

    -- arrêt demandé par une benne
    if h.holdUntil ~= nil then
        if now < h.holdUntil then
            io:hold(dt)
            return true
        end
        h.holdUntil = nil
    end

    -- trémie pleine sans grain qui coule : arrêt hors manœuvre
    local full = h.fill ~= nil and h.fill >= FH.FULL and not io:isDischarging()
    -- (02/12) vendangeuse : pleine dans le rang = coupe levée, fin du rang, vidage en sortie, reste du rang refait plus tard
    if FH.vineDrain(task, h, full, dt) then
        return true
    end
    FH.vineRestStep(task, h)
    if h.draining then
        return false
    end
    if full then
        if task:inManeuver() and not FieldWorkTaskFullStop.stopNow(task) then
            if not h.pending then
                h.pending = true
                h.savedEmptyPending = task.emptyPending
                task.emptyPending = true -- pas de baisse : arrêt avant la ligne suivante
                log("%s : trémie pleine pendant une manœuvre : arrêt après la manœuvre, avant de baisser la coupe", task:name())
            end
            return false
        end
        if not h.pending then
            h.savedEmptyPending = task.emptyPending
        end
        h.pending = false
        h.waiting = true
        h.waitStart = now
        h.waitLogged = now
        h.savedState = task.state
        h.stats.fulls = h.stats.fulls + 1
        task:setState("plein")
        h.pipeSince = now
        -- (18/11) goulotte qui ne donne pas sur du récolté et pas de place trouvée : goulotte rentrée, message
        h.noPlace = not FH.rollingAllowed(task)
        h.noPlaceTry = now
        if h.noPlace then
            h.stats.noPlaceStops = (h.stats.noPlaceStops or 0) + 1
            log("%s : trémie pleine (%d %%) au point %d (%s) : PAS DE PLACE pour la benne (goulotte pas au-dessus du récolté) : arrêt, goulotte rentrée, attend",
                task:name(), math.floor(h.fill * 100 + 0.5), task.idx, tostring(h.savedState))
        else
            log("%s : trémie pleine (%d %%) : arrêt au point %d (%s), goulotte sortie, attend une benne", task:name(),
                math.floor(h.fill * 100 + 0.5), task.idx, tostring(h.savedState))
        end
        FH.updatePipe(task, h)
        io:hold(dt)
        return true
    elseif h.pending and h.anticipated then
        if not task:inManeuver() then
            -- manœuvre finie, rang suivant trop long pour la trémie : arrêt avant de baisser, attend une benne
            h.pending = false
            h.waiting = true
            h.waitStart = now
            h.waitLogged = now
            h.savedState = task.state
            h.stats.anticipated = (h.stats.anticipated or 0) + 1
            task:setState("plein")
            h.pipeSince = now
            h.noPlace = not FH.rollingAllowed(task)
            log("%s : arrêt au point %d avant le rang suivant (trémie %d %%, rang ≈ %d %%) : attend d'être vidée%s", task:name(), task.idx,
                math.floor((h.fill or 0) * 100 + 0.5), math.floor((h.need or 0) * 100 + 0.5), h.noPlace and " (goulotte pas au-dessus du récolté)" or "")
            FH.updatePipe(task, h)
            io:hold(dt)
            return true
        end
    elseif h.pending then
        -- vidée pendant la manœuvre : la baisse redevient permise
        h.pending = false
        task.emptyPending = h.savedEmptyPending
-- [FP-DEBUT Vidage-arret 1.4.3.6]
    elseif FH.rowTooLong(task, h) and (not FH.stopUnloadOnly(task) or FH.rollingAllowed(task)) then
-- [FP-FIN Vidage-arret 1.4.3.6]
        if FH.stopUnloadOnly(task) or h.rootStopHere then
            -- [FP benne-arret-bout-de-ligne] arracheuse : arrêt au bout de la ligne finie (goulotte au-dessus du récolté)
            h.rootStopHere = nil
            -- (29/11) épinards : fin d'une passe dans le bon sens (goulotte au-dessus du récolté), la passe du retour ne
            -- tient pas dans la trémie : arrêt tout de suite en bout de ligne, vidage ici, avant la manœuvre (au bout du
            -- retour la goulotte serait du mauvais côté)
            h.anticipated = true
            h.waiting = true
            h.waitStart = now
            h.waitLogged = now
            h.savedState = task.state
            h.savedEmptyPending = task.emptyPending
            h.stats.anticipated = (h.stats.anticipated or 0) + 1
            task:setState("plein")
            h.pipeSince = now
            h.noPlace = false
            log("%s : %s, bout de ligne %s au point %d (trémie %d %%, suite ≈ %d %%) : la suite ne tient pas, arrêt et vidage ici",
                task:name(), FH.stopUnloadOnly(task) and "épinards" or "arracheuse",
                FH.rollingAllowed(task) and "dans le bon sens" or "goulotte côté culture", task.idx, math.floor((h.fill or 0) * 100 + 0.5), math.floor((h.need or 0) * 100 + 0.5))
            FH.updatePipe(task, h)
            io:hold(dt)
            return true
        end
        h.pending = true
        h.anticipated = true
        h.savedEmptyPending = task.emptyPending
        task.emptyPending = true -- pas de baisse : arrêt avant la ligne suivante
    end
    return false
end

-- (1.2.2.8) champs fh* : h.rate / h.rateFill sont aussi ceux de FieldWorkTaskPocket.measureRate (erreur ligne 665)
-- part de trémie remplie par mètre récolté (coupe baissée, grain qui ne coule pas), moyenne glissante
function FH.learnRate(task, h)
    local io = task.io
    if h.fill == nil or task.toolCmd ~= "down" or io:isDischarging() or task:inManeuver() then
        h.fhRateX, h.fhRateZ, h.fhRateFill = nil, nil, nil
        return
    end
    local x, z = io:tractorPose()
    if h.fhRateX == nil then
        h.fhRateX, h.fhRateZ, h.fhRateFill, h.fhRateDist = x, z, h.fill, 0
        return
    end
    h.fhRateDist = h.fhRateDist + math.sqrt((x - h.fhRateX) ^ 2 + (z - h.fhRateZ) ^ 2)
    h.fhRateX, h.fhRateZ = x, z
    if h.fhRateDist >= FH.RATE_MIN_M then
        local d = h.fill - h.fhRateFill
        if d >= 0 then
            local r = d / h.fhRateDist
            h.fhRate = h.fhRate ~= nil and (FH.RATE_KEEP * h.fhRate + (1 - FH.RATE_KEEP) * r) or r
        end
        h.fhRateFill, h.fhRateDist = h.fill, 0
    end
end

-- (02/12) vendangeuse (enjambeur) : trémie pleine au milieu d'un rang : on ne s'arrête pas dans le rang (la benne ne
-- peut pas y venir) ; coupe levée, le rang est fini coupe levée, demi-tour, arrêt et vidage à l'entrée du rang suivant
-- (dans l'axe, avant de baisser), puis le plan reprend ; reste du rang au tour suivant (FH.vineRestStep) : elle fait le rang suivant du plan, revient
-- finir celui-ci (entrée par son début déjà récolté, coupe baissée au point laissé), repasse coupe levée dans le rang
-- qu'elle vient de faire, puis reprend le plan ; sans rang suivant (ou reste déjà en cours) : noté pour la fin de la
-- part (opts.onVineLeft) ; true si l'image est prise (arrêt)
function FH.vineDrain(task, h, full, dt)
    if task.opts == nil or task.opts.vineStraddle ~= true then
        return false
    end
    local io = task.io
    if h.draining then
        if not task:inManeuver() then
            return false -- encore dans le rang, coupe levée
        end
        -- sortie du rang : le demi-tour se fait coupe levée, arrêt à l'entrée du rang suivant, dans l'axe, avant de
        -- baisser (la benne se met au bout de la vigne derrière elle) : arrêt « trémie pleine pendant une manœuvre »
        h.draining = false
        h.pending = true
        log("%s : vendangeuse : sortie du rang au point %d, trémie %d %% : demi-tour, arrêt à l'entrée du rang suivant pour vider", task:name(),
            task.idx, math.floor((h.fill or 0) * 100 + 0.5))
        return false
    end
    if not full or task:inManeuver() or task.toolCmd ~= "down" or task.an == nil or task.an.down == nil then
        return false
    end
    local from = math.max(1, task.idx - 1)
    local k = from
    while task.an.down[k + 1] do
        k = k + 1
    end
    h.draining = true
    h.savedEmptyPending = task.emptyPending
    task.emptyPending = true -- pas de baisse jusqu'à la fin de l'attente
    task:toolUp("vendangeuse pleine dans le rang", task.idx)
    -- pleine aussi dans le rang suivant (le « 6 ») : son reste se fait au passage du retour, coupe baissée là où il a
    -- été laissé
    local R = h.vineRest
    if R ~= nil and R.phase == "suivant" and from >= R.r6s and from < R.r6e and R.r6from == nil then
        R.r6from = from
        log("%s : vendangeuse pleine (%d %%) dans le rang suivant au point %d : coupe levée, vidage à l'entrée du rang suivant ; ce reste (points %d à %d) fait au retour",
            task:name(), math.floor((h.fill or 0) * 100 + 0.5), task.idx, from, R.r6e)
        return false
    end
    -- rang suivant du plan (le « 6 ») : sa baisse, son dernier point travaillé, la baisse d'après
    local L2 = h.vineRest == nil and task.an.nextLower ~= nil and task.an.nextLower[k + 1] or nil
    local e = L2
    while e ~= nil and task.an.down[e + 1] do
        e = e + 1
    end
    if L2 ~= nil and task.an.down[L2] then
        h.vineRest = { from = from, to = k + 1, r6s = L2, r6e = e + 1, phase = "suivant" }
        log("%s : vendangeuse pleine (%d %%) dans le rang au point %d : coupe levée, fin du rang sans récolter, vidage à l'entrée du rang suivant ; reste du rang (points %d à %d) fait après le rang suivant (points %d à %d)",
            task:name(), math.floor((h.fill or 0) * 100 + 0.5), task.idx, from, k + 1, L2, e + 1)
        return false
    end
    log("%s : vendangeuse pleine (%d %%) dans le rang au point %d : coupe levée, fin du rang sans récolter, vidage à l'entrée du rang suivant ; reste du rang (points %d à %d) noté pour la fin",
        task:name(), math.floor((h.fill or 0) * 100 + 0.5), task.idx, from, k + 1)
    if task.opts.onVineLeft ~= nil then
        pcall(task.opts.onVineLeft, task.vehicle, from, k + 1)
    end
    return false
end

-- vendangeuse arrêtée pour vider : recul tout droit vers la benne arrêtée derrière elle (FH.VINE_DUMP_OVER) ; true si
-- l'image est prise (recul en cours) ; à l'arrêt (reculée), l'attente « trémie pleine » habituelle continue
function FH.vineDumpStep(task, h, dt)
    if task.opts == nil or task.opts.vineStraddle ~= true or ADVineUnload == nil or ADVineUnload.readyPlace == nil then
        return false
    end
    local io = task.io
    local machine = io.harvester ~= nil and io:harvester() or task.vehicle
    local okP, place = pcall(ADVineUnload.readyPlace, machine)
    place = okP and type(place) == "table" and type(place.gap) == "number" and place or nil
    local D = h.vineDump
    local x, z, hx, hz = io:tractorPose()
    if D == nil then
        if place == nil then
            return false
        end
        D = { x0 = x, z0 = z, hx = hx, hz = hz, phase = "recul" }
        h.vineDump = D
        log("%s : vendangeuse : benne arrêtée derrière à %.1f m : recul de %.1f m pour vider", task:name(), place.gap, place.gap + FH.VINE_DUMP_OVER)
    end
    if D.phase ~= "recul" then
        return false
    end
    local back = (D.x0 - x) * D.hx + (D.z0 - z) * D.hz
    if place ~= nil then
        D.target = math.min(FH.VINE_DUMP_MAX, back + place.gap + FH.VINE_DUMP_OVER)
    end
    if D.target ~= nil and back < D.target - 0.05 then
        if task.leg == nil or task.leg.label ~= "recul vers la benne" then
            local L = FH.VINE_DUMP_MAX + 2
            task.leg = task:virtualLeg({ { x = D.x0, z = D.z0 }, { x = D.x0 - D.hx * L, z = D.z0 - D.hz * L } }, true, "tractor", "recul vers la benne",
                FieldWorkTaskFollow.REVERSE_SPEED, true)
        end
        task:driveLeg(dt)
        return true
    end
    D.phase = "vide"
    task.leg = nil
    io:hold(dt)
    log("%s : vendangeuse : reculée de %.1f m au-dessus de la benne : vidage", task:name(), back)
    return false
end

-- reste d'un rang au tour suivant (voir FH.vineDrain) : étapes « suivant » (le rang suivant se fait), « reste » (retour
-- au point laissé, récolte jusqu'au bout), « retour » (rang suivant repassé coupe levée, ou coupe baissée à partir du
-- point où il a été laissé s'il n'est pas fini), puis reprise du plan
function FH.vineRestStep(task, h)
    local R = h.vineRest
    if R == nil or h.waiting or h.draining or h.pending then
        return
    end
    local at = task.idx - 1
    if R.phase == "suivant" and at >= R.r6e then
        R.phase = "reste"
        log("%s : vendangeuse : rang suivant fait, retour au rang laissé : entrée par son début déjà récolté, coupe baissée au point %d", task:name(), R.from)
        task:startJoin(R.from + 1, nil, "vendangeuse : reste du rang")
    elseif R.phase == "reste" and at >= R.to and at < R.r6s then
        R.phase = "retour"
        R.savedEmptyPending = task.emptyPending
        if R.r6from ~= nil then
            -- rang suivant pas fini : coupe baissée là où il a été laissé
            log("%s : vendangeuse : reste du rang fait (points %d à %d), retour par le rang %d à %d, coupe baissée au point %d (pas fini)",
                task:name(), R.from, R.to, R.r6s, R.r6e, R.r6from)
            task:startJoin(R.r6from + 1, nil, "vendangeuse : retour par le rang pas fini")
        else
            task.emptyPending = true -- coupe levée dans le rang déjà fait
            log("%s : vendangeuse : reste du rang fait (points %d à %d), retour par le rang %d à %d coupe levée", task:name(), R.from, R.to, R.r6s, R.r6e)
            task:startJoin(R.r6s + 1, nil, "vendangeuse : retour par le rang fait")
        end
    elseif R.phase == "retour" and at >= R.r6e then
        h.vineRest = nil
        task.emptyPending = R.savedEmptyPending
        task.forceLower = nil
        local L3 = task.an.nextLower ~= nil and task.an.nextLower[R.r6e] or nil
        log("%s : vendangeuse : de retour au bout du rang %d, le plan reprend%s", task:name(), R.r6e, L3 ~= nil and (" au point " .. L3) or " (plus rien après)")
        task:startJoin(L3 ~= nil and (L3 + 1) or nil, nil, "vendangeuse : reprise du plan")
    end
end

-- [FP-DEBUT benne-arret-bout-de-ligne]
-- Arracheuse : l'arrêt pour la benne est calculé avant que la trémie soit pleine et se fait au BOUT de la ligne
-- finie, dans le sens où la goulotte tombe sur le récolté, jamais au début du rang suivant goulotte sur la culture.
-- Bout de ligne dans le bon sens : arrêt ici si les DEUX rangs suivants (le retour goulotte sur la culture, puis le
-- rang d'après) ne tiennent pas. Bout de ligne dans le mauvais sens : pas d'arrêt (le contrôle d'avant l'a garanti) ;
-- si le rang suivant ne tient quand même pas, arrêt habituel avant de baisser.
local function rowLength(task, L)
    local len, k = 0, L
    while k < #task.wps and task.an.down[k] do
        local a, b = task.wps[k], task.wps[k + 1]
        len = len + math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        k = k + 1
    end
    return len, k
end

function FH.isRootTask(task)
    if task.fhIsRoot == nil then
        local ok, r = pcall(function()
            return ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil and ADFieldWorkMode.isRootHarvester(task.vehicle, false) == true
        end)
        task.fhIsRoot = ok and r == true
    end
    return task.fhIsRoot
end

-- vrai/faux : décision prise pour l'arracheuse ; nil : règle habituelle
function FH.rootRowCheck(task, h)
    if not FH.isRootTask(task) or FH.stopUnloadOnly(task) then
        return nil
    end
    local i0 = task.idx - 1
    local L1 = task.an.nextLower[math.max(1, i0)]
    if L1 == nil then
        return nil
    end
    local len1, e1 = rowLength(task, L1)
    local need1 = h.fhRate * len1 * FH.ROW_MARGIN
    local good = FH.rollingAllowed(task)
    if not good then
        if h.fill + need1 <= FH.FULL then
            log("%s : bout de ligne goulotte sur la culture, trémie %d %% : le rang suivant (≈ %d %%) tient, pas d'arrêt ici",
                task:name(), math.floor(h.fill * 100 + 0.5), math.floor(need1 * 100 + 0.5))
            return false
        end
        -- [FP benne-arret-fin-de-rang] ne tient pas : arrêt ici, au bout du rang fini, avant le demi-tour (jamais au
        -- début du rang suivant : la benne en route arrive dans le sens du rang fini)
        h.need = need1
        h.rootStopHere = true
        log("%s : bout de ligne goulotte sur la culture, trémie %d %% : le rang suivant (%.0f m, ≈ %d %%) ne tient pas : arrêt au bout de cette ligne, avant le demi-tour",
            task:name(), math.floor(h.fill * 100 + 0.5), len1, math.floor(need1 * 100 + 0.5))
        return true
    end
    local L2 = task.an.nextLower[e1]
    local len2 = L2 ~= nil and rowLength(task, L2) or 0
    local need = need1 + h.fhRate * len2 * FH.ROW_MARGIN
    if h.fill + need <= FH.FULL then
        return false
    end
    if need > FH.FULL and h.fill < FH.LONG_ROW_FILL then
        return nil
    end
    h.need = need
    h.rootStopHere = true
    log("%s : bout de ligne dans le bon sens, trémie %d %% : les deux rangs suivants (%.0f m + %.0f m, ≈ %d %%) ne tiennent pas : arrêt au bout de cette ligne",
        task:name(), math.floor(h.fill * 100 + 0.5), len1, len2, math.floor(need * 100 + 0.5))
    return true
end
-- [FP-FIN benne-arret-bout-de-ligne]

-- dans une manœuvre de bout de rang : le rang suivant (coupe baissée jusqu'à sa levée) remplirait la trémie
function FH.rowTooLong(task, h)
    if task.an ~= nil and FieldWorkTaskFullStop.beforeCorner(task, h) then
        return true
    end
    if h.fhRate == nil or h.fhRate <= 0 or h.fill == nil or not task:inManeuver() or task.wps == nil or task.an == nil then
        return false
    end
    local i0 = task.idx - 1
    if h.checkedFrom == i0 then
        return false
    end
    h.checkedFrom = i0
    local rootDecision = FH.rootRowCheck(task, h) -- [FP benne-arret-bout-de-ligne]
    if rootDecision ~= nil then
        return rootDecision
    end
    local L = task.an.nextLower[math.max(1, i0)]
    if L == nil then
        return false
    end
    local len = 0
    local k = L
    while k < #task.wps and task.an.down[k] do
        local a, b = task.wps[k], task.wps[k + 1]
        len = len + math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        k = k + 1
    end
    local need = h.fhRate * len * FH.ROW_MARGIN
    if h.fill + need <= FH.FULL then
        return false
    end
    if need > FH.FULL and h.fill < FH.LONG_ROW_FILL then
        log("%s : bout de rang, trémie %d %% : le rang suivant (%.0f m, ≈ %d %%) est plus long que la trémie : il y va, vidage quand elle sera pleine",
            task:name(), math.floor(h.fill * 100 + 0.5), len, math.floor(need * 100 + 0.5))
        return false
    end
    h.need = need
    log("%s : bout de rang, trémie %d %% : le rang suivant (%.0f m, ≈ %d %%) ne tient pas : arrêt avant de baisser, attend d'être vidée",
        task:name(), math.floor(h.fill * 100 + 0.5), len, math.floor(need * 100 + 0.5))
    return true
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes de FieldWorkTask (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil then
    local baseSetUp = FieldWorkTask.setUp
    function FieldWorkTask:setUp()
        baseSetUp(self)
        if self.harvest == nil and FH.isHarvestProfile(self.opts ~= nil and self.opts.profile or nil) and self.io ~= nil
            and self.io.harvestFill ~= nil then
            self.harvest = FH.new(self)
            log("%s : récolte : trémie surveillée, goulotte pilotée, signaux pour les bennes", self:name())
        end
    end

    local baseUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt)
        local h = self.harvest
        if h ~= nil and not self.aborted and self.geo ~= nil then
            if FH.update(self, h, dt) then
                return
            end
        end
        baseUpdate(self, dt)
    end

    local baseInfo = FieldWorkTask.getInfoText
    function FieldWorkTask:getInfoText()
        if self.harvest ~= nil and self.harvest.waiting then
            -- arrêt anticipé (trémie pas pleine, la suite ne tient pas) : le vrai motif, pas « trémie pleine »
            if self.harvest.anticipated then
                return string.format("Vidage avant le rang suivant (trémie %d %%, rang ≈ %d %%) : %s",
                    math.floor((self.harvest.fill or 0) * 100 + 0.5), math.floor((self.harvest.need or 0) * 100 + 0.5),
                    self.harvest.noPlace and "pas de place pour la benne" or "attend une benne")
            end
            if self.harvest.noPlace then
                return "Trémie pleine : pas de place pour la benne"
            end
            return "Trémie pleine : attend une benne"
        end
        if self.harvest ~= nil and PK() ~= nil and PK().isActive(self) then
            if self.harvest.pocket ~= nil and self.harvest.pocket.kind == "degage" then
                return PK().isWaiting(self) and "Place dégagée : attend une benne" or "Dégage la place pour la benne"
            end
            return PK().isWaiting(self) and "Poche : attend une benne" or "Poche de vidage"
        end
        return baseInfo(self)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Liens avec le jeu (FieldWorkTaskGame) : la machine qui récolte, sa trémie, sa goulotte, sa benne
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTaskGame ~= nil then
    local GM = FieldWorkTaskGame

    local function safe(f, ...)
        if type(f) ~= "function" then
            return nil
        end
        local ok, a, b, c, d = FarmPilotCall(f, ...)
        if ok then
            return a, b, c, d
        end
        return nil
    end

    -- le véhicule lui-même s'il récolte, sinon la récolteuse attelée
    function GM:harvester()
        if self.harvesterObj ~= nil then
            return self.harvesterObj
        end
        local v = self.vehicle
        if v.spec_combine ~= nil then
            self.harvesterObj = v
            return v
        end
        local all = AutoDrive ~= nil and AutoDrive.getAllImplements ~= nil and safe(AutoDrive.getAllImplements, v, true) or nil
        for _, o in pairs(all or {}) do
            if type(o) == "table" and o.spec_combine ~= nil then
                self.harvesterObj = o
                return o
            end
        end
        return nil
    end

    -- part de la trémie (0..1), nil si illisible
    function GM:harvestFill()
        local h = self:harvester()
        if h == nil or AutoDrive.getObjectFillLevels == nil then
            return nil
        end
        local level, capacity = safe(AutoDrive.getObjectFillLevels, h)
        if type(level) ~= "number" or type(capacity) ~= "number" or capacity <= 0 then
            return nil
        end
        return math.max(0, math.min(1, level / capacity))
    end

    function GM:setPipe(open)
        local h = self:harvester()
        if h ~= nil and AutoDrive.setAugerPipeOpen ~= nil then
            safe(AutoDrive.setAugerPipeOpen, { h }, open == true)
        end
    end

    function GM:pipeIsOut()
        local h = self:harvester()
        return h ~= nil and AutoDrive.isPipeOut ~= nil and safe(AutoDrive.isPipeOut, h) == true
    end

    function GM:isDischarging()
        local h = self:harvester()
        if h == nil or h.getDischargeState == nil or Dischargeable == nil then
            return false
        end
        local s = safe(h.getDischargeState, h)
        return s ~= nil and s ~= Dischargeable.DISCHARGE_STATE_OFF
    end

    -- [FP-DEBUT arracheuse-videe-jusqu-au-bout] benne appelée par cette arracheuse ou moissonneuse, vidage à l'arrêt :
    -- voir FH.rootUnloader. Rend : "vide" ou "arrive", nom de la benne, place, true si elle suit la machine, true si arracheuse
    function GM:rootUnloaderState()
        local h = self:harvester()
        if h == nil or ADRootHarvester == nil or EmptyHarvesterTask == nil or ADHarvestManager == nil or not ADRootHarvester.isEmptiedAtStop(h) then
            return nil
        end
        local root = ADRootHarvester.isRoot(h)
        local place = root and "sous le bras" or "sous la goulotte"
        local comes = nil
        for _, u in pairs(ADHarvestManager.activeUnloaders or {}) do
            local mode = u.ad ~= nil and u.ad.modes ~= nil and u.ad.modes[AutoDrive.MODE_UNLOAD] or nil
            local tm = u.ad ~= nil and u.ad.taskModule or nil
            local t = mode ~= nil and mode.combine == h and tm ~= nil and tm.getActiveTask ~= nil and tm:getActiveTask() or nil
            if t ~= nil and t.combine == h then
                local name = u.getName ~= nil and u:getName() or "?"
                if t.state == EmptyHarvesterTask.STATE_UNLOADING then
                    return "vide", name, place, false, root
                elseif t.state == EmptyHarvesterTask.STATE_DRIVING then
                    comes = name
                elseif t.holdUnderCombinePipe ~= nil and self:followerEmpties(t) then
                    return "vide", name, place, true, root
                end
            end
        end
        if comes ~= nil then
            return "arrive", comes, place, false, root
        end
        return nil
    end

    -- benne qui suit la machine (FollowCombineTask) et la vide : le grain tombe dans sa remorque (pipeHold, voir
    -- FollowCombinePipeHold.lua), ou il tombait il y a moins de FOLLOW_REPLACE et elle se replace
    GM.FOLLOW_REPLACE = 20000 -- ms
    function GM:followerEmpties(t)
        if t.filled then
            return false
        end
        local now = self:now()
        if t.pipeHold ~= nil then
            t.fpHeldAt = now
        elseif t.fpHeldAt == nil or now - t.fpHeldAt > GM.FOLLOW_REPLACE then
            return false
        end
        local fill = self:harvestFill()
        if fill == nil then
            return self:isDischarging()
        end
        return fill > 0.005 -- trémie vide : rien à attendre, même si le jeu garde encore la goulotte en vidage
    end
    -- [FP-FIN arracheuse-videe-jusqu-au-bout]

    -- distance (m) de la benne appelée par cette machine (ADHarvestManager), nil sans benne
    function GM:unloaderDistance()
        local h = self:harvester()
        if h == nil or ADHarvestManager == nil or ADHarvestManager.getAssignedUnloader == nil then
            return nil
        end
        local u = safe(ADHarvestManager.getAssignedUnloader, ADHarvestManager, h)
        if u == nil or AutoDrive.getDistanceBetween == nil then
            return nil
        end
        local d = safe(AutoDrive.getDistanceBetween, u, h)
        return type(d) == "number" and d or nil
    end
end

return FH
