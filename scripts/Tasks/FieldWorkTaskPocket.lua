-- ============================================================================================================
-- FarmPilot : FieldWorkTaskPocket.lua
-- Récolte à trémie (moissonneuse, récolteuses automotrices ; jamais l'ensileuse) : vider quand la goulotte ne donne
-- pas sur du récolté. La machine se fait elle-même la place de la benne : POCHE (elle se décale en récoltant) ou
-- RECUL DE CÔTÉ (sans récolter). Table globale FieldWorkTaskPocket.
-- 18/11/2026
--
-- Règles appliquées :
-- - où en est la machine : capteurs de FieldWorkTaskPocketSense.lua (culture à une largeur à gauche et à droite),
--   à défaut le plan (1er tour de fourrière, points « goulotte côté culture ») :
--     côté goulotte récolté              -> vidage en roulant (inchangé : FieldWorkTaskHarvest.lua), jamais au
--                                           1er tour de fourrière ;
--     côté goulotte en culture ou dehors,
--       autre côté en culture            -> POCHE ; impossible -> DÉGAGEMENT aussi ;
--       autre côté récolté ou dehors     -> RECUL DE CÔTÉ (bordure permise acceptée pour la machine) ; impossible
--                                           et culture sous la goulotte -> DÉGAGEMENT, avant d'être
--                                           pleine (FieldWorkTaskPipeClear.lua) ;
-- - là où la goulotte ne donne pas sur du récolté : jamais de vidage en roulant (benne pas appelée, goulotte rentrée) ;
--   trémie à FILL (90 %) : on se crée l'espace ;
-- - POCHE (forme à nous, géométrie calculée) :
--   1) arrêt, coupe levée une fois arrêtée (aucun manque) ; repère X = coupe à l'arrêt ;
--   2) recul droit sur sa propre trace (déjà récoltée), longueur calculée (≈ 2 à 3 longueurs de machine) ;
--   3) coupe baissée à l'arrêt, puis avance avec un glissement en S (courbure tenue par le rayon de braquage) vers la
--      culture, du côté opposé à la goulotte, d'un décalage s = min(L, G - L/2 + 2,2 m) : la goulotte arrive au-dessus
--      de l'ancienne trace, la benne y tient sans toucher la coupe ; arrêt quand la goulotte est PIPE_BEFORE_X m
--      derrière X (le tracteur de la benne reste derrière X) ;
--   4) attente de la benne (goulotte sortie) : elle entre PAR L'ARRIÈRE dans l'ancienne trace, vide, puis recule ;
--   5) benne partie : recul droit dans la poche si besoin, coupe baissée à l'arrêt, retour en S sur la ligne, fini
--      MERGE_BEFORE_X m avant X : la coupe est sur sa ligne avant le repère, aucun manque ; le plan reprend là ;
-- - RECUL DE CÔTÉ : arrêt, coupe levée, recul en S vers le côté récolté (opposé à la goulotte) d'un décalage D (même
--   formule), attente de la benne derrière dans la trace, puis retour en S en avant, coupe baissée, fini avant X ;
-- - capteurs exigés avant de bouger : pas de coin à moins de la distance de recul (trace droite, aucun point de
--   manœuvre du plan) ; bande de la poche dans le MÊME champ, sans obstacle fixe ; recul sans culture, champ ou
--   bordure permise ; couloir de la benne (derrière la goulotte, sur 30 m) sans culture, sans obstacle ;
-- - pas la place : on continue à récolter et on réessaie RETRY_STEP m plus loin ; trémie pleine sans place : arrêt,
--   message « Trémie pleine : pas de place pour la benne », goulotte rentrée, nouvel essai du recul toutes les
--   NOPLACE_RETRY ms ; dès ANTICIPATE (70 %) : si, au remplissage mesuré, la trémie serait pleine avant d'avoir assez
--   de ligne droite après le prochain coin, la poche se fait tout de suite (portion droite actuelle) ;
-- - récolteuse traînée : pas de poche (arrêt trémie pleine comme avant) ;
-- - léger : sondes lues au moment de décider (et à 2 m près pour l'état des côtés), cache du sol par case ;
-- - traces privées « [FP-Plan] ».
--
-- Branché par : FieldWorkTaskHarvest.lua (FH.update appelle FieldWorkTaskPocket.update ; goulotte, attente, textes) ;
-- CombineUnloaderModeFpPlan.lua (benne : « poche », « attend une benne », pas d'appel en roulant). Chargé par
-- register.lua après FieldWorkTaskPocketSense.lua.
-- ============================================================================================================

FieldWorkTaskPocket = {}
local P = FieldWorkTaskPocket

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
P.FILL = 0.90              -- part de la trémie : on se crée l'espace (là où la goulotte ne donne pas sur du récolté)
P.ANTICIPATE = 0.70        -- part : dès ça, poche plus tôt si la trémie serait pleine avant la portion droite suivante
P.CORNER_DEG = 15          -- ° : cap du plan qui tourne de plus = coin devant
P.AFTER_CORNER = 70        -- m après le début d'un coin : virage (≈ 20 m) + ligne droite du recul (≈ 40 m) + marge
P.RATE_STEP = 5            -- m roulés entre deux mesures du remplissage (part de trémie par mètre)
P.AHEAD_MAX = 400          -- m de plan lus devant au plus (prochain coin)
P.RETRY_STEP = 5           -- m roulés avant de réessayer quand la place manque
P.ZONE_CHECK = 500         -- ms entre deux lectures de l'état des côtés
P.PIPE_BEFORE_X = 15       -- m : goulotte derrière le repère X à l'arrêt dans la poche
P.MERGE_BEFORE_X = 2       -- m : coupe revenue sur sa ligne au moins à ça avant X
P.POCKET_MIN = 10          -- m de poche droite au moins
P.LEAD = 2                 -- m droits avant le glissement
P.T_MIN = 8                -- m : glissement en S au moins
P.T_K = 1.15               -- marge sur la longueur du S tenue par le rayon de braquage
P.SHIFT_MARGIN = 2.2       -- m : décalage = G - L/2 + ça (benne entre la coupe et le bord de l'ancienne trace)
P.PIPE_CLEAR = 2.1         -- m : goulotte au moins à L/2 + ça de l'axe (sinon pas de place pour la benne)
P.BENNE_HALF = 1.8         -- m : demi-largeur du couloir de la benne
P.NARROW_MARGIN = 0.4      -- [FP Recul-cote-etroit] m entre le couloir de la benne et la culture (coupe étroite)
P.BENNE_BACK = 30          -- m de couloir lus derrière la goulotte
P.BENNE_FRONT = 6          -- m de couloir lus devant la goulotte (tracteur de la benne)
P.BODY_HALF = 1.8          -- m : demi-largeur de la machine (recul sur sa trace)
P.RECUL_EXTRA = 5          -- m droits au bout du recul de côté (machine dans l'axe : la benne arrive droit derrière)
P.SPEED_REVERSE = 5        -- km/h
P.SPEED_FORWARD = 6        -- km/h
P.LOOK = 3.0               -- m : point visé
P.EMPTY = 0.05             -- part de la trémie : vidée
P.RESUME_BELOW = 0.75      -- part : sous ça et grain arrêté depuis DONE_IDLE, la benne a fini
P.DONE_IDLE = 4000         -- ms sans grain qui coule
P.CLEAR_MIN = 5000         -- ms au moins après la vidange avant de bouger
P.CLEAR_DIST = 12          -- m : benne au moins à ça = partie
P.CLEAR_MAX = 60000        -- ms d'attente au plus du départ de la benne
P.NOPLACE_RETRY = 10000    -- ms entre deux essais du recul, trémie pleine sans place
P.TRAIL_STEP = 1.0         -- m entre deux points de la trace gardée
P.TRAIL_MAX = 160          -- points gardés
P.MAX_DEVIATION = 3.0      -- m d'écart au tracé : arrêt de la manœuvre

local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

local function F()
    return FieldWorkTaskFollow
end

local function PS()
    return FieldWorkTaskPocketSense
end

-- nom de la manœuvre au journal
local function kindName(kind)
    return kind == "poche" and "poche" or (kind == "degage" and "dégagement de la place" or "recul de côté")
end

-- ------------------------------------------------------------------------------------------------------------
-- Outils : repère de la ligne (origine = tracteur à l'arrêt, u le long, v à gauche)
-- ------------------------------------------------------------------------------------------------------------
local function frameAt(x, z, hx, hz)
    local lx, lz = F().left(hx, hz)
    return { x = x, z = z, dx = hx, dz = hz, lx = lx, lz = lz }
end

local function toWorld(fr, u, v)
    return fr.x + fr.dx * u + fr.lx * v, fr.z + fr.dz * u + fr.lz * v
end

local function toLine(fr, x, z)
    return (x - fr.x) * fr.dx + (z - fr.z) * fr.dz, (x - fr.x) * fr.lx + (z - fr.z) * fr.lz
end

-- rayon de braquage de la machine
local function turnRadius(task)
    local g = task.geo
    local r = 0
    if g ~= nil and g.wheelBase ~= nil and g.maxSteer ~= nil and g.maxSteer > 0.05 then
        r = g.wheelBase / math.tan(g.maxSteer)
    end
    local p = task.opts ~= nil and task.opts.profile or nil
    return max(r, p ~= nil and tonumber(p.turnRadius) or 0, 4)
end

-- longueur d'un S de décalage dv (courbure au plus 1 / rayon)
function P.shiftLength(dv, radius)
    return max(P.T_MIN, P.T_K * sqrt(6 * abs(dv) * radius))
end

-- points (u, v) d'une ligne : droite de u0 à u1 en glissant de v0 à v1 entre ua et ua + T (S doux)
local function linePoints(fr, u0, u1, v0, v1, ua, T)
    local pts = {}
    local n = max(1, math.ceil(abs(u1 - u0)))
    for i = 0, n do
        local u = u0 + (u1 - u0) * i / n
        local t = T ~= 0 and math.max(0, math.min(1, (u - ua) / T)) or (u >= ua and 1 or 0)
        local v = v0 + (v1 - v0) * t * t * (3 - 2 * t)
        local x, z = toWorld(fr, u, v)
        pts[#pts + 1] = { x = x, z = z, u = u, v = v }
    end
    return pts
end

-- bande à sonder le long d'une ligne (u, v) : points du monde avec leur sens (avance de u croissant)
local function strip(fr, u0, u1, vOf)
    local pts = {}
    local n = max(1, math.ceil(abs(u1 - u0) / 1.5))
    for i = 0, n do
        local u = u0 + (u1 - u0) * i / n
        local v = vOf(u)
        local v2 = vOf(u + 0.5)
        local x, z = toWorld(fr, u, v)
        local x2, z2 = toWorld(fr, u + 0.5, v2)
        local dx, dz = F().norm(x2 - x, z2 - z)
        pts[#pts + 1] = { x = x, z = z, dx = dx, dz = dz }
    end
    return pts
end

local function smooth(v0, v1, ua, T)
    return function(u)
        local t = T ~= 0 and math.max(0, math.min(1, (u - ua) / T)) or 1
        return v0 + (v1 - v0) * t * t * (3 - 2 * t)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Trace et état des côtés
-- ------------------------------------------------------------------------------------------------------------
function P.track(task, h)
    local x, z = task.io:tractorPose()
    local tr = h.trail
    if tr == nil then
        tr = {}
        h.trail = tr
        h.odo = 0
    end
    local last = tr[#tr]
    if last == nil then
        tr[1] = { x = x, z = z }
        FieldWorkTaskPipeClear.seedTrail(task, tr, P.TRAIL_STEP)
        return
    end
    local d = sqrt((x - last.x) ^ 2 + (z - last.z) ^ 2)
    if d >= P.TRAIL_STEP then
        tr[#tr + 1] = { x = x, z = z }
        h.odo = (h.odo or 0) + d
        if #tr > P.TRAIL_MAX then
            table.remove(tr, 1)
        end
    end
end

-- zone de vidage au point de la machine : "roule" | "poche" | "recul" (+ raison)
function P.zone(task)
    local s = PS().sides(task)
    local pipe, other = s.pipe, s.other
    local w = task.wps[math.min(task.idx, #task.wps)]
    local ring1 = w ~= nil and w.kind == "headland" and w.ring == 1
    if pipe == "recolte" and not ring1 then
        return "roule", "goulotte côté récolté"
    end
    if pipe == "recolte" then
        -- 1er tour : jamais de vidage en roulant (la benne roulerait hors du champ ou dans la culture)
        return other == "culture" and "poche" or "recul", "1er tour de fourrière"
    end
    if pipe ~= "inconnu" and other ~= "inconnu" then
        if other == "culture" then
            return "poche", string.format("goulotte côté %s, culture de l'autre côté", pipe == "dehors" and "hors du champ" or "culture")
        end
        return "recul", string.format("goulotte côté %s, autre côté %s", pipe == "dehors" and "hors du champ" or "culture",
            other == "dehors" and "hors du champ" or "récolté")
    end
    -- sondes illisibles : le plan
    if w ~= nil and w.pipeCrop then
        return "recul", "plan : goulotte côté culture"
    end
    if w ~= nil and w.kind == "headland" and w.ring == 1 then
        return "poche", "plan : 1er tour de fourrière"
    end
    return "roule", "plan : goulotte côté récolté"
end

local function onWorkLine(task)
    local leg = task.leg
    if not (task.state == "rang" and leg ~= nil and not leg.virtual and leg.mode == "tool" and not leg.reverse and task.toolCmd == "down") then
        return false
    end
    -- un tronçon du plan peut contenir des coins (tour de fourrière) : le point visé et le précédent hors manœuvre
    local w, p = task.wps[task.idx], task.wps[task.idx - 1]
    if w == nil or p == nil or F().isManeuverPoint(w) or F().isManeuverPoint(p) or w.kind == "turn" then
        return false
    end
    -- machine dans l'axe de son morceau (pas en train d'entrer dans la ligne)
    local _, _, ux, uz = task.io:toolPose()
    ux, uz = task:cutHeading(ux, uz) -- [FP coupe-attelee-cap] coupe attelée devant : cap remis dans le sens de la marche
    local dx, dz = F().norm(w.x - p.x, w.z - p.z)
    return abs(F().angle(dx, dz, ux, uz)) <= math.rad(8)
end

function P.refreshZone(task, h, now)
    if not onWorkLine(task) then
        return
    end
    if h.zoneAt ~= nil and now - h.zoneAt < P.ZONE_CHECK then
        return
    end
    h.zoneAt = now
    local z, why = P.zone(task)
    -- vidage en roulant permis seulement après deux lectures de suite (pas de va-et-vient au passage d'un bord)
    if z == "roule" and h.zone ~= nil and h.zone ~= "roule" and h.zoneSeen ~= "roule" then
        h.zoneSeen = z
        return
    end
    h.zoneSeen = z
    if z ~= h.zone then
        log("%s : vidage %s (%s) au point %d", task:name(), z == "roule" and "en roulant permis" or
            (z == "poche" and "en roulant interdit : poche prévue" or "en roulant interdit : recul de côté prévu"), tostring(why), task.idx)
        h.zone = z
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Géométrie et contrôles
-- ------------------------------------------------------------------------------------------------------------
-- renvoie le projet (étapes) ou nil + raison
function P.build(task, h, kind)
    if kind == "degage" then
        return FieldWorkTaskPipeClear.build(task, h)
    end
    local io = task.io
    local g = task.geo
    if g.trailed then
        return nil, "récolteuse traînée"
    end
    local L = g.width or 6
    local pipe = PS().pipe(task)
    local G, pz, ps = pipe.lateral, pipe.along or 0, pipe.side
    if G < L / 2 + P.PIPE_CLEAR then
        return nil, string.format("goulotte trop courte (%.1f m pour %.1f m de coupe)", G, L)
    end
    local fh = -(g.behind or -4)
    local R = turnRadius(task)
    local shift = min(L, G - L / 2 + P.SHIFT_MARGIN)
-- [FP-DEBUT Recul-cote-etroit 1.4.4.2]
    -- (29/11, Oxbo MKB-4TR 3,5 m : « elle vide côté culture, elle devrait se décaler comme la moissonneuse ») coupe
    -- étroite : un décalage d'une largeur laissait le couloir de la benne sur la culture (« couloir de la benne : culture
    -- debout » à chaque essai, puis pleine sans benne). Recul de côté : décalage assez grand pour que tout le couloir soit
    -- sur le récolté. Les coupes larges (moissonneuses) gardent exactement leur décalage
    if kind ~= "poche" then
        shift = math.max(shift, G + P.BENNE_HALF - L / 2 + P.NARROW_MARGIN)
    end
-- [FP-FIN Recul-cote-etroit 1.4.4.2]
    local T = P.shiftLength(shift, R)
    -- distance de recul (avant de lire la trace : la ligne suivie = sa corde)
    local need
    if kind == "poche" then
        local uE0 = fh - P.PIPE_BEFORE_X - pz
        need = -(min(fh - P.MERGE_BEFORE_X - fh - T, uE0 - P.POCKET_MIN) - T - P.LEAD)
    else
        need = 1 + T + P.RECUL_EXTRA
    end
    local corner, cdx, cdz = PS().cornerBehind(task, h.trail or {}, need + 2)
    if corner then
        return nil, "coin proche : " .. tostring(cdx)
    end
    local x, z = io:tractorPose()
    local fr = frameAt(x, z, cdx, cdz)
    local vS = -ps * shift
    local vB = ps * (G - shift)
    local uX = fh
    local pr = { kind = kind, frame = fr, uX = uX, fh = fh, shift = shift, T = T, vS = vS, vB = vB, pipe = pipe, R = R }
    local steps = {}
    if kind == "poche" then
        local uE = uX - P.PIPE_BEFORE_X - pz
        local uRs = uX - P.MERGE_BEFORE_X - fh - T
        local uR = min(uRs, uE - P.POCKET_MIN) - T - P.LEAD
        pr.uE, pr.uRs, pr.uR = uE, uRs, uR
        pr.back = -uR
        -- recul sur sa trace : sans culture
        local ok, why2 = PS().area(task, strip(fr, uR, 0, function() return 0 end), P.BODY_HALF, { noCrop = true })
        if not ok then
            return nil, "recul sur la trace : " .. why2
        end
        -- bande de la poche (coupe) : même champ, sans obstacle (culture permise : elle est récoltée)
        ok, why2 = PS().area(task, strip(fr, uR + P.LEAD + fh, uE + fh, smooth(0, vS, uR + P.LEAD + fh, T)), L / 2, {})
        if not ok then
            return nil, "bande de la poche : " .. why2
        end
        -- machine dans la poche (corps) : même champ, sans obstacle
        ok, why2 = PS().area(task, strip(fr, uR + P.LEAD, uE, smooth(0, vS, uR + P.LEAD, T)), P.BODY_HALF, {})
        if not ok then
            return nil, "machine dans la poche : " .. why2
        end
        -- couloir de la benne, par l'arrière dans l'ancienne trace
        local up = uE + pz
        ok, why2 = PS().area(task, strip(fr, up - P.BENNE_BACK, up + P.BENNE_FRONT, function() return vB end), P.BENNE_HALF,
            { noCrop = true, border = true })
        if not ok then
            return nil, "couloir de la benne : " .. why2
        end
        steps[#steps + 1] = { op = "stop" }
        steps[#steps + 1] = { op = "raise" }
        steps[#steps + 1] = { op = "drive", reverse = true, pts = linePoints(fr, 0, uR, 0, 0, 0, 0), label = "recul sur la trace" }
        steps[#steps + 1] = { op = "lower" }
        steps[#steps + 1] = { op = "drive", reverse = false, pts = linePoints(fr, uR, uE, 0, vS, uR + P.LEAD, T), label = "poche" , harvest = true }
        steps[#steps + 1] = { op = "wait" }
        steps[#steps + 1] = { op = "clear" }
        steps[#steps + 1] = { op = "return" }
    else
        local uB = -(1 + T + P.RECUL_EXTRA)
        pr.uB = uB
        pr.back = -uB
        -- machine, coupe levée comprise, sur tout le recul : sans culture, champ ou bordure permise
        local vOf = smooth(0, vS, -1, -T)
        local ok, why2 = PS().area(task, strip(fr, uB + fh, fh, function(u) return vOf(u - fh) end), L / 2, { noCrop = true, border = true })
        if not ok then
            return nil, "place du recul : " .. why2
        end
        ok, why2 = PS().area(task, strip(fr, uB, 0, vOf), P.BODY_HALF, { noCrop = true, border = true })
        if not ok then
            return nil, "place du recul : " .. why2
        end
        local up = uB + pz
        ok, why2 = PS().area(task, strip(fr, up - P.BENNE_BACK, up + P.BENNE_FRONT, function() return vB end), P.BENNE_HALF,
            { noCrop = true, border = true })
        if not ok then
            return nil, "couloir de la benne : " .. why2
        end
        steps[#steps + 1] = { op = "stop" }
        steps[#steps + 1] = { op = "raise" }
        steps[#steps + 1] = { op = "drive", reverse = true, pts = linePoints(fr, 0, uB, 0, vS, -1, -T), label = "recul de côté" }
        steps[#steps + 1] = { op = "wait" }
        steps[#steps + 1] = { op = "clear" }
        steps[#steps + 1] = { op = "return" }
    end
    pr.steps = steps
    return pr
end

-- ------------------------------------------------------------------------------------------------------------
-- Conduite d'une étape
-- ------------------------------------------------------------------------------------------------------------
local function driveStep(task, h, st, dt)
    local io = task.io
    local g = task.geo
    if st.ref == nil then
        st.ref = F().Ref.new(st.pts)
        st.hint = 0
        st.start = io:now()
    end
    local px, pz, hx, hz = io:tractorPose()
    local s, e = F().Ref.project(st.ref, px, pz, st.hint, 12)
    st.hint = s
    local sEnd = st.ref.sEnd
    local kmh = io:speed()
    if s >= sEnd - F().CUSP_TOL or st.arrived then
        st.arrived = true
        io:hold(dt)
        return abs(kmh) <= FieldWorkTask.STOPPED_KMH
    end
    if abs(e) > P.MAX_DEVIATION and s > 1 then
        io:hold(dt)
        if not st.devLogged then
            st.devLogged = true
            log("%s : %s : %.1f m d'écart au tracé, arrêt de la manœuvre", task:name(), st.label or "?", abs(e))
        end
        st.arrived = true
        return false
    end
    if io.obstacle ~= nil then
        local o = io:obstacle(st.reverse)
        if o ~= nil then
            io:hold(dt)
            if not st.obsLogged then
                st.obsLogged = true
                log("%s : %s : obstacle (%s), attente", task:name(), st.label or "?", tostring(o.what))
            end
            return false
        end
    end
    -- trémie pleine pendant la poche : arrêt là (la machine n'avance jamais dans la culture sans récolter)
    if st.harvest and h.fill ~= nil and h.fill >= FieldWorkTaskHarvest.FULL then
        if not st.fullLogged then
            st.fullLogged = true
            log("%s : trémie pleine dans la poche : arrêt ici (%.0f m avant la fin prévue)", task:name(), sEnd - s)
        end
        st.arrived = true
        io:hold(dt)
        return false
    end
    local speed = F().stopSpeed(sEnd - s, st.reverse and P.SPEED_REVERSE or P.SPEED_FORWARD)
    local frac
    if st.reverse then
-- [FP-DEBUT Recul-articule 1.4.3.1]
        -- machine articulée : pilotée depuis sa partie arrière, qui mène en recul (FieldWorkTaskGame : reversePose)
        local rx, rz, rhx, rhz, rW, rOff = nil, nil, nil, nil, nil, nil
        if io.reversePose ~= nil then
            rx, rz, rhx, rhz, rW, rOff = io:reversePose()
        end
        if rx ~= nil then
-- [FP-DEBUT Recul-articule2 1.4.3.2]
            local tx, tz = F().Ref.point(st.ref, s + rOff + math.max(F().LOOK_REVERSE, (FieldWorkTask.RECUL_ARTIC_LOOK or 1.5) * rW))
-- [FP-FIN Recul-articule2 1.4.3.2]
            frac = F().steerReverse(rx, rz, rhx, rhz, tx, tz, rW, g.maxSteer)
-- [FP-DEBUT Recul-articule3 1.4.3.3]
            local lim = FieldWorkTask.RECUL_ARTIC_STEER or 0.6
            frac = math.max(-lim, math.min(lim, frac))
            speed = math.min(speed, FieldWorkTask.RECUL_ARTIC_KMH or 3)
-- [FP-FIN Recul-articule3 1.4.3.3]
        else
-- [FP-FIN Recul-articule 1.4.3.1]
        local tx, tz = F().Ref.point(st.ref, s + F().LOOK_REVERSE)
        frac = F().steerReverse(px, pz, hx, hz, tx, tz, g.wheelBase, g.maxSteer)
-- [FP-DEBUT Recul-articule 1.4.3.1]
        end
-- [FP-FIN Recul-articule 1.4.3.1]
    else
        local tx, tz = F().Ref.point(st.ref, s + P.LOOK)
        frac = F().steerForward(px, pz, hx, hz, tx, tz, g.wheelBase, g.maxSteer)
    end
    io:drive(dt, frac, speed, not st.reverse)
    return false
end

-- trémie vidée et benne partie ?
local function waitStep(task, h, st, dt)
    local io = task.io
    local now = io:now()
    io:hold(dt)
    local pk = h.pocket
    if st.start == nil then
        st.start = now
        pk.waiting = true
        h.pipeSince = now
        log("%s : %s en place, trémie %d %% : goulotte sortie, attend une benne (elle arrive par l'arrière dans la trace)",
            task:name(), kindName(pk.kind), math.floor((h.fill or 0) * 100 + 0.5))
    end
    if io:isDischarging() then
        st.flowAt = now
        st.hadFlow = true
    end
    local fill = h.fill or 1
    local done = fill <= P.EMPTY or (st.hadFlow and fill < P.RESUME_BELOW and now - (st.flowAt or now) >= P.DONE_IDLE)
    if done then
        pk.waiting = false
        pk.emptiedAt = now
        h.stats.pocketWaitMs = (h.stats.pocketWaitMs or 0) + (now - st.start)
        log("%s : vidée, %s (trémie %d %%, %.0f s d'attente)", task:name(), pk.kind == "recul" and "place du recul" or kindName(pk.kind),
            math.floor(fill * 100 + 0.5), (now - st.start) / 1000)
        return true
    end
    return false
end

local function clearStep(task, h, st, dt)
    local io = task.io
    local now = io:now()
    io:hold(dt)
    if st.start == nil then
        st.start = now
    end
    if now - st.start < P.CLEAR_MIN then
        return false
    end
    local _, _, d = PS().unloader(task)
    if d == nil or d >= P.CLEAR_DIST then
        log("%s : benne partie (%s) : retour sur la ligne", task:name(), d == nil and "plus de benne" or string.format("à %.0f m", d))
        return true
    end
    if now - st.start >= P.CLEAR_MAX then
        log("%s : benne encore à %.0f m après %.0f s : retour sur la ligne quand même (capteurs de la machine actifs)", task:name(), d,
            P.CLEAR_MAX / 1000)
        return true
    end
    return false
end

-- après la vidange : recul dans la poche si besoin, coupe baissée, S de retour fini avant X
local function returnSteps(task, h)
    local pk = h.pocket
    local pr = pk.project
    local fr = pr.frame
    local x, z = task.io:tractorPose()
    local u, v = toLine(fr, x, z)
    local T = P.shiftLength(v, pr.R)
    local uStart = pr.uX - P.MERGE_BEFORE_X - pr.fh - T
    local steps = {}
    if u > uStart + 0.3 then
        steps[#steps + 1] = { op = "raise" }
        steps[#steps + 1] = { op = "drive", reverse = true, pts = linePoints(fr, u, uStart, v, v, 0, 0), label = "recul dans la poche" }
    else
        uStart = u
    end
    local uEnd = uStart + T + 1.0
    local back = { op = "drive", reverse = false, pts = linePoints(fr, uStart, uEnd, v, 0, uStart, T), label = "retour sur la ligne" }
    if pk.kind == "poche" then
        -- la coupe baissée récolte ce que le S balaie encore de la culture (aucune roue sur de la culture debout)
        steps[#steps + 1] = { op = "lower" }
        steps[#steps + 1] = back
    else
        -- recul de côté : retour coupe levée sur du récolté, coupe baissée sur la ligne, avant X
        steps[#steps + 1] = { op = "raise" }
        steps[#steps + 1] = back
        steps[#steps + 1] = { op = "lower" }
    end
    steps[#steps + 1] = { op = "handback" }
    return steps
end

-- rend la main au plan : morceau où se trouve la coupe, reprise sur place
local function handback(task, h)
    local pk = h.pocket
    local io = task.io
    local ox, oz = io:toolPose()
    local wps = task.wps
    local best, bestD = pk.stopIdx, math.huge
    for k = pk.stopIdx, math.max(2, pk.stopIdx - 80), -1 do
        local a, b = wps[k - 1], wps[k]
        local dx, dz, l = F().norm(b.x - a.x, b.z - a.z)
        local t = (ox - a.x) * dx + (oz - a.z) * dz
        local lx, lz = F().left(dx, dz)
        local side = abs((ox - a.x) * lx + (oz - a.z) * lz)
        if t >= -0.5 and t <= l + 0.5 and side < bestD then
            best, bestD = k, side
        end
    end
    local fr = pk.project.frame
    local u, v = toLine(fr, ox, oz)
    log("%s : %s finie : coupe sur la ligne à %.1f m avant le repère, %.2f m de côté ; reprise au point %d", task:name(),
        kindName(pk.kind), pk.project.uX - u, abs(v), best)
    local stat = pk.kind == "poche" and "pockets" or (pk.kind == "degage" and "clears" or "reculs")
    h.stats[stat] = (h.stats[stat] or 0) + 1
    h.clearNext = nil
    h.pocket = nil
    h.anticipLogged = nil
    h.trail = nil
    h.zone = nil
    h.zoneAt = nil
    task.pocketSides = nil
    task:resetDriving()
    task:setState("rang")
    task:startJoin(task:joinIndexFrom(best), nil, "reprise après la poche")
end

local function runStep(task, h, dt)
    local pk = h.pocket
    local st = pk.steps[pk.i]
    if st == nil then
        handback(task, h)
        return
    end
    local io = task.io
    local done = false
    if st.op == "stop" then
        io:hold(dt)
        done = abs(io:speed()) <= FieldWorkTask.STOPPED_KMH
        if done then
            local ox, oz = io:toolPose()
            pk.X = { x = ox, z = oz }
            -- géométrie recalée sur la machine arrêtée (distance de freinage), mêmes contrôles
            P.track(task, h)
            local pr2, why = P.build(task, h, pk.kind)
            if pr2 ~= nil then
                pk.project, pk.steps = pr2, pr2.steps
            else
                log("%s : recalage à l'arrêt impossible (%s) : géométrie du départ gardée", task:name(), tostring(why))
            end
            log("%s : arrêté, repère X = coupe en (%.1f, %.1f)", task:name(), ox, oz)
        end
    elseif st.op == "raise" then
        io:hold(dt)
        task:toolUp(kindName(pk.kind), task.idx)
        done = task:toolRaised()
    elseif st.op == "lower" then
        io:hold(dt)
        task:toolDown(pk.kind == "recul" and "retour sur la ligne" or kindName(pk.kind), task.idx)
        done = task:toolReady()
    elseif st.op == "drive" and pk.kind == "degage" and FieldWorkTaskPipeClear.prepareStep(task, h, st) then
        done = true
    elseif st.op == "drive" then
        done = driveStep(task, h, st, dt)
        if done and st.label ~= nil then
            local x, z = io:tractorPose()
            local u, v = toLine(pk.project.frame, x, z)
            log("%s : %s fini (tracteur à u %.1f, v %.1f)", task:name(), st.label, u, v)
        end
    elseif st.op == "wait" then
        done = waitStep(task, h, st, dt)
    elseif st.op == "clear" then
        done = clearStep(task, h, st, dt)
    elseif st.op == "return" then
        io:hold(dt)
        local more = returnSteps(task, h)
        -- étapes de retour insérées à la place de celle-ci
        table.remove(pk.steps, pk.i)
        for k = #more, 1, -1 do
            table.insert(pk.steps, pk.i, more[k])
        end
        return
    elseif st.op == "handback" then
        handback(task, h)
        return
    end
    if done then
        pk.i = pk.i + 1
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
function P.isActive(task)
    local h = task ~= nil and task.harvest or nil
    return h ~= nil and h.pocket ~= nil
end

-- la benne vient vider la machine arrêtée dans sa poche (ou à la place du recul) : attente ou départ de la benne
-- filling : seulement tant que la trémie n'est pas vidée (goulotte sortie) ; vidée, la goulotte rentre sans attendre le
-- départ de la benne
function P.inPocket(task, filling)
    local h = task ~= nil and task.harvest or nil
    local pk = h ~= nil and h.pocket or nil
    if pk == nil then
        return false
    end
    local st = pk.steps[pk.i]
    return st ~= nil and (st.op == "wait" or (st.op == "clear" and not filling))
end

function P.isWaiting(task)
    local h = task ~= nil and task.harvest or nil
    return h ~= nil and h.pocket ~= nil and h.pocket.waiting == true
end

-- vidage en roulant permis ici (benne appelée, goulotte sortie à son approche)
function P.rollingAllowed(task)
    local h = task ~= nil and task.harvest or nil
    if h == nil then
        return true
    end
    if h.pocket ~= nil then
        return false
    end
    return h.zone == nil or h.zone == "roule"
end

-- remplissage mesuré : part de trémie par mètre roulé coupe baissée (moyenne glissante)
function P.measureRate(task, h)
    if h.fill == nil or task.toolCmd ~= "down" then
        h.rateOdo = nil
        return
    end
    local odo = h.odo or 0
    if h.rateOdo == nil or h.fill < (h.rateFill or 0) then
        h.rateOdo, h.rateFill = odo, h.fill
        return
    end
    local d = odo - h.rateOdo
    if d >= P.RATE_STEP then
        local r = (h.fill - h.rateFill) / d
        h.rate = h.rate == nil and r or (0.5 * h.rate + 0.5 * r)
        h.rateOdo, h.rateFill = odo, h.fill
    end
end

-- la trémie passerait FILL seulement après le prochain coin, et serait pleine avant d'avoir derrière elle la ligne
-- droite que demande la poche ? Alors la poche se fait tout de suite, sur la portion droite actuelle.
-- Coin : point de manœuvre, recul, outil relevé, changement de sorte de point, ou cap qui tourne de plus de CORNER_DEG.
function P.cornerTooSoon(task, h)
    if h.rate == nil or h.rate <= 1e-6 then
        return false
    end
    local ahead = P.cornerAhead(task)
    if ahead == nil then
        return false
    end
    local to90 = (P.FILL - h.fill) / h.rate
    local toFull = (FieldWorkTaskHarvest.FULL - h.fill) / h.rate
    if to90 > ahead and toFull < ahead + P.AFTER_CORNER then
        if not h.anticipLogged then
            h.anticipLogged = true
            log("%s : trémie %d %% : pleine dans ≈ %.0f m, prochain coin à %.0f m : poche avant le coin", task:name(),
                math.floor(h.fill * 100 + 0.5), toFull, ahead)
        end
        return true
    end
    return false
end

-- m de plan jusqu'au prochain coin ; nil : aucun avant AHEAD_MAX, ou illisible
function P.cornerAhead(task)
    local wps = task.wps
    local k = math.max(2, task.idx)
    if wps[k] == nil then
        return nil
    end
    local hx, hz = wps[k].x - wps[k - 1].x, wps[k].z - wps[k - 1].z
    local hl = sqrt(hx * hx + hz * hz)
    if hl < 1e-3 then
        return nil
    end
    hx, hz = hx / hl, hz / hl
    local cosMax = math.cos(math.rad(P.CORNER_DEG))
    local ahead = 0
    while k <= #wps and ahead < P.AHEAD_MAX do
        local w, p = wps[k], wps[k - 1]
        if F().isManeuverPoint(w) or w.reverse or w.raise or w.kind ~= p.kind then
            break
        end
        local dx, dz = w.x - p.x, w.z - p.z
        local d = sqrt(dx * dx + dz * dz)
        if d > 1e-3 and (dx * hx + dz * hz) / d < cosMax then
            break
        end
        ahead = ahead + d
        k = k + 1
    end
    return ahead < P.AHEAD_MAX and ahead or nil
end

-- essai : renvoie true si la manœuvre commence
function P.try(task, h, kind, why)
    local pr, reason = P.build(task, h, kind)
    if pr == nil then
        h.stats.noPlace = (h.stats.noPlace or 0) + 1
        log("%s : trémie %d %% : %s impossible ici (%s) : on continue, nouvel essai %.0f m plus loin", task:name(),
            math.floor((h.fill or 0) * 100 + 0.5), kind == "poche" and "poche" or "recul de côté", tostring(reason), P.RETRY_STEP)
        return false
    end
    h.pocket = { kind = kind, project = pr, steps = pr.steps, i = 1, stopIdx = math.min(task.idx, #task.wps), start = task.io:now() }
    task:setState("poche")
    if kind == "poche" then
        log("%s : trémie %d %% (%s) : POCHE au point %d : recul %.0f m sur la trace, glissement %.1f m vers la culture (S de %.0f m), goulotte %.1f m de côté, %.0f m derrière le repère",
            task:name(), math.floor((h.fill or 0) * 100 + 0.5), tostring(why), task.idx, pr.back, pr.shift, pr.T, pr.pipe.lateral, P.PIPE_BEFORE_X)
    else
        log("%s : trémie %d %% (%s) : RECUL DE CÔTÉ au point %d : %.1f m vers le récolté, %.0f m en arrière",
            task:name(), math.floor((h.fill or 0) * 100 + 0.5), tostring(why), task.idx, pr.shift, pr.back)
    end
    return true
end

-- à chaque image (FieldWorkTaskHarvest.update) ; true = l'image est prise
function P.update(task, h, dt)
    local io = task.io
    local now = io:now()
    if h.pocket ~= nil then
        if task.state ~= "poche" then
            task:setState("poche")
        end
        runStep(task, h, dt)
        return true
    end
    P.track(task, h)
    P.refreshZone(task, h, now)
    -- trémie pleine sans place : nouvel essai du recul de temps en temps (pas de poche : la trémie ne prend plus rien)
    if h.waiting and h.noPlace then
        if now - (h.noPlaceTry or 0) >= P.NOPLACE_RETRY then
            h.noPlaceTry = now
            if h.zone == "recul" and P.try(task, h, "recul", "trémie pleine") then
                h.waiting = false
                h.noPlace = false
                task.emptyPending = h.savedEmptyPending
                return true
            end
        end
        return false
    end
    P.measureRate(task, h)
    -- la trémie tient jusqu'au prochain rang dans le bon sens : elle vide là-bas (FieldWorkTaskGoodSide.lua)
    if FieldWorkTaskGoodSide ~= nil and onWorkLine(task) and FieldWorkTaskGoodSide.holds(task, h) then
        return false
    end
    -- ni poche ni recul de côté possible : la place de la benne se récolte, avant d'être pleine
    if (h.zone == "recul" or h.zone == "poche") and FieldWorkTaskPipeClear ~= nil and onWorkLine(task) and FieldWorkTaskPipeClear.start(task, h) then
        runStep(task, h, dt)
        return true
    end
    if h.zone == nil or h.zone == "roule" or h.fill == nil or h.fill < P.ANTICIPATE or not onWorkLine(task) then
        return false
    end
    if h.fill < P.FILL and not P.cornerTooSoon(task, h) then
        return false
    end
    if task.geo.trailed then
        if not h.trailedLogged then
            h.trailedLogged = true
            log("%s : récolteuse traînée : pas de poche, arrêt trémie pleine comme avant", task:name())
        end
        return false
    end
    if h.nextTry ~= nil and (h.odo or 0) < h.nextTry then
        return false
    end
    if P.try(task, h, h.zone, "goulotte pas au-dessus du récolté") then
        runStep(task, h, dt)
        return true
    end
    h.nextTry = (h.odo or 0) + P.RETRY_STEP
    return false
end

-- (21/11) outils de conduite partagés avec le nettoyage de la zone de départ (FieldWorkTaskStartClear.lua)
P.frameAt = frameAt
P.toLine = toLine
P.toWorld = toWorld
P.linePoints = linePoints
P.turnRadius = turnRadius
P.driveStep = driveStep

return P
