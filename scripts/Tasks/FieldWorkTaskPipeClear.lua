-- ============================================================================================================
-- FarmPilot : FieldWorkTaskPipeClear.lua
-- Récolte à trémie (moissonneuse, arracheuses, récolteuses ; jamais l'ensileuse) : DÉGAGEMENT de la place de la benne.
-- 1er tour, culture d'un côté et bord du champ de l'autre, ni la poche ni le recul de côté ne passent : la machine
-- récolte elle-même la place, dans le champ. Table globale FieldWorkTaskPipeClear.
--
-- Règles appliquées :
-- - la poche et le recul de côté (FieldWorkTaskPocket.lua) gardent la priorité et ne changent pas : seulement quand
--   celui des deux qui est prévu est impossible ici ;
-- - bandes toujours du côté de la culture. Culture SOUS LA GOULOTTE : la machine revient sur sa ligne, la benne se met
--   dans les bandes. Culture DE L'AUTRE CÔTÉ (goulotte vers le bord) : la machine reste dans la dernière bande, la
--   benne se met sur la trace ;
-- - décidé AVANT d'être pleine : la trémie doit encore prendre ce que les bandes vont donner (remplissage mesuré par
--   mètre x longueur des bandes), avec MARGIN de réserve ; plus tôt si un coin arrive avant (pas de ligne droite) ;
-- - manœuvre : arrêt, coupe levée, recul sur sa trace, puis une à MAX_PASSES bandes côté culture (coupe baissée,
--   S depuis la trace, chacune une largeur plus loin, droit jusqu'au repère, coupe levée, recul par le même chemin) ;
--   le S de la dernière est le chemin de la benne, qui arrive par l'arrière ; dernier recul en S jusqu'à la ligne, avance jusqu'à la place d'attente ;
--   goulotte au-dessus du récolté, attente, vidage, coupe baissée, le plan reprend sans manque ;
-- - tout reste dans le contour du champ, sans obstacle fixe : aucune bordure, dans tous les modes ;
-- - la trace suivie peut tourner un peu (BEND_DEG) : bandes parallèles à la trace, pas à une droite ;
-- - pas la place ici : on continue et on réessaie RETRY_STEP m plus loin (FieldWorkTaskPocket.lua) ;
-- - journal [FP-Plan].
--
-- Branché par : FieldWorkTaskPocket.lua (P.update, P.build, runStep). Chargé par registerPlan.lua après lui.
-- ============================================================================================================

FieldWorkTaskPipeClear = {}
local C = FieldWorkTaskPipeClear

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
C.ON = true
C.MIN_FILL = 0.50      -- part de la trémie : jamais avant ça
C.MARGIN = 0.06        -- part de la trémie gardée en réserve à la fin des bandes
C.CUT_K = 1.1          -- marge sur le remplissage prévu des bandes
C.MAX_PASSES = 4       -- bandes au plus (coupe trop étroite au-delà)
C.OVERLAP = 0.1        -- m de recouvrement entre deux bandes
C.SIDE_EXTRA = 1       -- m : axe de la benne au plus à ça au-delà du bout de la goulotte
C.SIDE_ROOM = 0.6      -- m gardés en plus au large : machine arrêtée un peu de travers, cases de la carte de culture
C.TIGHT_ROOM = 0.3     -- m : la même marge quand les bandes ne tiennent plus dans la trémie
C.TIGHT_HALF = 1.6     -- m : demi-largeur de la benne dans ce cas (la sienne si elle est plus large)
C.ROOM_FRONT = 15      -- m libres devant la goulotte : tracteur entier derrière la coupe debout, caisse sous la goulotte
C.ROOM_BACK = 11       -- m libres derrière la goulotte (remorque), taille de la benne inconnue
C.BENNE_RADIUS = 9     -- m : rayon de virage de la benne qui se décale vers la goulotte
C.STRAIGHT = 4         -- m droits au bout du dernier recul (machine dans l'axe)
C.FRONT_LAG = 1        -- m : coupe plus loin que ça devant le point de conduite = bandes commencées plus tôt d'autant
C.SWING_FRONT = 6      -- m : coupe plus loin que ça devant = retour sur la ligne plus long
C.SWING_K = 8          -- m : longueur du retour x (1 + dépassement / ça)
C.TURN = 35            -- m récoltés dans un coin (virage, nettoyage de l'angle) avant la ligne droite suivante
C.BEND_DEG = 20        -- ° : la trace derrière tourne de plus = coin
C.CHORD = 2            -- m : cap de la trace lu sur ± ça
C.SEED_MAX = 120       -- m de plan déjà récolté repris comme trace à une reprise du travail
C.SEED_SIDE = 1.0      -- m : machine plus loin que ça de sa ligne = pas de trace reprise

local sqrt, abs, max, min, ceil = math.sqrt, math.abs, math.max, math.min, math.ceil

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

local function pct(v)
    return math.floor((v or 0) * 100 + 0.5)
end

-- ------------------------------------------------------------------------------------------------------------
-- Trace de la machine : repère courbe (u le long, 0 = machine, négatif derrière ; v à gauche)
-- ------------------------------------------------------------------------------------------------------------
-- repère sur dist m derrière la machine, ou nil + raison
function C.traceFrame(task, trail, dist)
    local x, z, hx, hz = task.io:tractorPose()
    local pts, acc = { { x = x, z = z, u = 0 } }, 0
    local cosMax = math.cos(math.rad(C.BEND_DEG))
    for i = #trail, 1, -1 do
        local q, t = pts[#pts], trail[i]
        local dx, dz = q.x - t.x, q.z - t.z
        local d = sqrt(dx * dx + dz * dz)
        if d >= 0.5 then
            if (dx * hx + dz * hz) / d < cosMax then
                return nil, string.format("la trace tourne à %.0f m derrière, il faut %.0f m", acc, dist)
            end
            acc = acc + d
            pts[#pts + 1] = { x = t.x, z = t.z, u = -acc }
            if acc >= dist then
                return { pts = pts, hx = hx, hz = hz }
            end
        end
    end
    return nil, string.format("trace de %.0f m seulement, il faut %.0f m", acc, dist)
end

-- culture debout sur la ligne en (x, z) : au moins 2 sondes sur 3 en travers (un pied oublié ne compte pas)
local function standing(task, x, z, dx, dz)
    local n = 0
    for _, s in ipairs({ -0.7, 0, 0.7 }) do
        if PS().crop(task, x - dz * s, z + dx * s) then
            n = n + 1
        end
    end
    return n >= 2
end

-- reprise du travail : la ligne du plan derrière la machine, tant qu'elle est récoltée, sert de trace. Sans elle, la
-- machine relancée n'a pas la place de reculer avant d'avoir refait toute la longueur
function C.seedTrail(task, trail, stepLen)
    local io, wps, an = task.io, task.wps, task.an
    if io.cropAt == nil or wps == nil or an == nil or task.geo.trailed or #trail ~= 1 then
        return 0
    end
    local x, z, hx, hz = io:tractorPose()
    local back, acc, qx, qz = {}, 0, x, z
    local k = min(task.idx, #wps)
    while k > 1 and acc < C.SEED_MAX and an.down[k - 1] do
        local a, b = wps[k], wps[k - 1]
        local dx, dz = b.x - a.x, b.z - a.z
        local d = sqrt(dx * dx + dz * dz)
        if a.reverse or b.reverse or F().isManeuverPoint(a) then
            break
        end
        for i = 0, max(0, ceil(d / stepLen) - 1) do
            local px, pz = a.x + dx * i * stepLen / d, a.z + dz * i * stepLen / d
            local along = (x - px) * hx + (z - pz) * hz
            local step = sqrt((qx - px) ^ 2 + (qz - pz) ^ 2)
            if #back > 0 or along >= stepLen then
                if (#back == 0 and abs((px - x) * hz - (pz - z) * hx) > C.SEED_SIDE) or standing(task, px, pz, dx / d, dz / d) then
                    k = 0
                    break
                end
                back[#back + 1] = { x = px, z = pz }
                acc, qx, qz = acc + step, px, pz
            end
        end
        k = k - 1
    end
    local last = trail[1]
    trail[1] = nil
    for i = #back, 1, -1 do
        trail[#trail + 1] = back[i]
    end
    trail[#trail + 1] = last
    if #back > 0 then
        log("%s : reprise : %.0f m de ligne déjà récoltée derrière la machine repris comme trace", task:name(), acc)
    end
    return acc
end

-- point de la trace à u (tout droit devant la machine)
local function onTrace(fr, u)
    local p = fr.pts
    if u >= 0 then
        return p[1].x + fr.hx * u, p[1].z + fr.hz * u
    end
    for i = 2, #p do
        if u >= p[i].u or i == #p then
            local a, b = p[i - 1], p[i]
            local t = (u - a.u) / (b.u - a.u)
            return a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t
        end
    end
end

function C.toWorld(fr, u, v)
    local x, z = onTrace(fr, u)
    local ax, az = onTrace(fr, u - C.CHORD)
    local bx, bz = onTrace(fr, u + C.CHORD)
    local dx, dz = F().norm(bx - ax, bz - az)
    local lx, lz = F().left(dx, dz)
    return x + lx * v, z + lz * v, dx, dz
end

-- (u, v) de la machine dans le repère de la trace
function C.toTrace(fr, x, z)
    local best, bu, bv = math.huge, 0, 0
    local u = fr.pts[#fr.pts].u
    while u <= 10 do
        local cx, cz, dx, dz = C.toWorld(fr, u, 0)
        local along = (x - cx) * dx + (z - cz) * dz
        if abs(along) < best then
            local lx, lz = F().left(dx, dz)
            best, bu, bv = abs(along), u + along, (x - cx) * lx + (z - cz) * lz
        end
        u = u + 1
    end
    return bu, bv
end

-- décalage : v0 jusqu'à ua, S jusqu'à ub, v1 ensuite (dans le sens de marche)
local function shiftAt(u, v0, v1, ua, ub)
    if ua == ub then
        return v1
    end
    local t = max(0, min(1, (u - ua) / (ub - ua)))
    return v0 + (v1 - v0) * t * t * (3 - 2 * t)
end

-- chemin de u0 à u1, un point par mètre
local function path(fr, u0, u1, v0, v1, ua, ub)
    local pts = {}
    local n = max(1, ceil(abs(u1 - u0)))
    for i = 0, n do
        local u = u0 + (u1 - u0) * i / n
        local x, z = C.toWorld(fr, u, shiftAt(u, v0, v1, ua, ub))
        pts[#pts + 1] = { x = x, z = z }
    end
    return pts
end

-- ------------------------------------------------------------------------------------------------------------
-- Mesures de la manœuvre
-- ------------------------------------------------------------------------------------------------------------
-- tight = place juste assez large (trémie déjà bien remplie)
-- { n = bandes, step = écart, T = longueur du S de chaque bande, uS = fond
-- du recul, départ de toutes les bandes, uW = attente, cut = m récoltés, side = côté des
-- bandes, away = goulotte vers le bord... } ou nil + raison
function C.measure(task, h, tight)
    local g = task.geo
    local L = g.width or 0
    if L < 1 then
        return nil, "largeur de coupe inconnue"
    end
    local P = PK()
    local pipe = PS().pipe(task)
    local size = h.pipeSize or {}
    local half = max(size.half or 0, tight and C.TIGHT_HALF or P.BENNE_HALF)
    local front, rear = max(size.front or 0, C.ROOM_FRONT), max(size.back or 0, C.ROOM_BACK)
    -- largeur à ouvrir au-delà de la coupe sur la ligne, en bandes égales : jamais plus large que ce qu'il faut
    local open = max(1, pipe.lateral + C.SIDE_EXTRA + (tight and C.TIGHT_ROOM or C.SIDE_ROOM) + half - L / 2)
    local n = ceil(open / (L - C.OVERLAP))
    local step = open / n
    if n > C.MAX_PASSES then
        return nil, string.format("%d bandes de %.1f m, %d au plus", n, L, C.MAX_PASSES)
    end
    local fh = -(g.behind or -4)
    local R = P.turnRadius(task)
    local Tback = P.shiftLength(n * step, R)
    -- place d'attente : tracteur de la benne derrière le bout des bandes, coupe avant le repère
    local uW = min(-P.MERGE_BEFORE_X, fh - pipe.along - front)
    local away = h.zone == "poche"
    local uFull, Tn -- toutes les bandes à leur place à partir de uFull ; S de la dernière
    if away then
        -- benne droite sur la trace ; retour en S de la dernière bande à la ligne, fini avant le repère ; coupe loin
        -- devant : S plus long, sinon elle passe le bord du champ en revenant
        Tback = Tback * (1 + max(0, fh - C.SWING_FRONT) / C.SWING_K)
        uFull, Tn = min(uW - C.STRAIGHT, -P.MERGE_BEFORE_X - 1 - Tback), P.shiftLength(n * step, R)
    else
        uFull, Tn = min(uW + pipe.along - rear, -1 - 0.7 * Tback), max(Tback, P.shiftLength(pipe.lateral, C.BENNE_RADIUS))
    end
    uFull = uFull - max(0, fh - C.FRONT_LAG) -- coupe loin devant : elle arrive plus tard à la largeur de la bande
    local T = {}
    for i = 1, n do
        T[i] = max(P.shiftLength(i * step, R), Tn * sqrt(i / n))
    end
    local uS = uFull - T[n]
    local cut = open / L * (-uFull + T[n] / 2) -- m de culture sur une largeur
    return { n = n, step = step, L = L, fh = fh, T = T, Tback = Tback, uS = uS, uW = uW, cut = cut, side = away and -pipe.side or pipe.side, away = away, pipe = pipe, tight = tight }
end

-- remplissage par mètre récolté
local function rate(h)
    local r = max(h.rate or 0, h.fhRate or 0)
    return r > 1e-6 and r or nil
end

-- moment de le faire ? renvoie true + part prévue pour les bandes ; "tard" = les bandes ne tiennent plus
function C.due(task, h, m)
    local r = rate(h)
    if r == nil then
        return false
    end
    local full = FieldWorkTaskHarvest.FULL
    local need = r * m.cut * C.CUT_K
    if h.fill + need > full then
        return "tard", need
    end
    if h.fill + need + C.MARGIN >= full then
        return true, need
    end
    -- coin devant : la prochaine ligne droite assez longue viendrait trop tard
    local ahead = PK().cornerAhead(task)
    if ahead ~= nil and h.fill + r * (ahead + C.TURN - m.uS) + need > full then
        return true, need
    end
    return false, need
end

-- ------------------------------------------------------------------------------------------------------------
-- Projet
-- ------------------------------------------------------------------------------------------------------------
-- étapes de la manœuvre, ou nil + raison ; m = mesures déjà faites (C.measure)
function C.build(task, h, m)
    if task.geo.trailed then
        return nil, "récolteuse traînée"
    end
    local fr, why
    if m == nil then
        local pk = h.pocket -- manœuvre recalculée après l'arrêt : même largeur
        m, why = C.measure(task, h, pk ~= nil and pk.project ~= nil and pk.project.size ~= nil and pk.project.size.tight)
        if m == nil then
            return nil, why
        end
    end
    fr, why = C.traceFrame(task, h.trail or {}, -m.uS + C.CHORD + 1)
    if fr == nil then
        return nil, why
    end
    -- bandes (coupe) : dans le champ, sans obstacle fixe
    for i = 1, m.n do
        local v1 = m.side * i * m.step
        local pts, u = {}, m.uS + m.fh
        while u <= m.fh + 0.01 do
            local x, z, dx, dz = C.toWorld(fr, u, shiftAt(u - m.fh, 0, v1, m.uS, m.uS + m.T[i]))
            pts[#pts + 1] = { x = x, z = z, dx = dx, dz = dz }
            u = u + 1.5
        end
        local ok, reason = PS().area(task, pts, m.L / 2, {})
        if not ok then
            return nil, string.format("bande %d : %s", i, reason)
        end
    end
    local x, z, hx, hz = task.io:tractorPose()
    local steps = { { op = "stop" }, { op = "raise" },
        { op = "drive", reverse = true, label = "recul sur la trace", pts = path(fr, 0, m.uS, 0, 0, 0, 0) } }
    for i = 1, m.n do
        local v1 = m.side * i * m.step
        steps[#steps + 1] = { op = "lower" }
        steps[#steps + 1] = { op = "drive", reverse = false, harvest = true, label = string.format("bande %d/%d", i, m.n),
            pts = path(fr, m.uS, 0, 0, v1, m.uS, m.uS + m.T[i]) }
        steps[#steps + 1] = { op = "raise" }
        if i < m.n then
            steps[#steps + 1] = { op = "drive", reverse = true, label = "recul dans la bande", from = v1, pts = path(fr, 0, m.uS, v1, 0, m.uS + m.T[i], m.uS) }
        end
    end
    local v = m.side * m.n * m.step
    if m.away then
        -- la machine attend dans la dernière bande ; benne partie : S jusqu'à la ligne, coupe avant le repère
        steps[#steps + 1] = { op = "drive", reverse = true, label = "recul vers la place d'attente", from = v, to = "wait" }
        steps[#steps + 1] = { op = "wait" }
        steps[#steps + 1] = { op = "clear" }
        steps[#steps + 1] = { op = "drive", reverse = true, label = "recul dans la bande", from = v, to = "merge" }
        steps[#steps + 1] = { op = "drive", reverse = false, label = "retour sur la ligne", from = v, to = "line" }
    else
        -- recul en S dans le récolté jusqu'à la ligne, puis avance jusqu'à la place d'attente
        steps[#steps + 1] = { op = "drive", reverse = true, label = "recul sur la ligne", from = v, to = "home" }
        steps[#steps + 1] = { op = "drive", reverse = false, label = "place d'attente", from = 0, to = "wait" }
        steps[#steps + 1] = { op = "wait" }
        steps[#steps + 1] = { op = "clear" }
    end
    steps[#steps + 1] = { op = "lower" }
    steps[#steps + 1] = { op = "handback" }
    return { kind = "degage", frame = PK().frameAt(x, z, hx, hz), uX = m.fh, fh = m.fh, R = PK().turnRadius(task), steps = steps, trace = fr, size = m,
        back = -m.uS, pipe = m.pipe }
end

-- chemin d'une étape d'après les bandes (st.to), depuis (u, v) dans le repère de la trace, puis (u, v) à son bout ;
-- nil : rien à rouler (déjà à la place, ou plus loin derrière)
function C.endPath(fr, m, st, u, v)
    if st.to == "home" then
        local uB = u - 1 - m.Tback
        return path(fr, u, uB - C.STRAIGHT, v, 0, u - 1, uB), uB - C.STRAIGHT, 0
    elseif st.to == "wait" then
        if (m.uW - u) * (st.reverse and -1 or 1) < 0.3 then
            return nil
        end
        local v1 = m.away and v or 0
        return path(fr, u, m.uW, v, v1, u, u), m.uW, v1
    elseif st.to == "merge" then
        local uM = -PK().MERGE_BEFORE_X - 1 - m.Tback -- départ du S de retour
        if u <= uM + 0.3 then
            return nil
        end
        return path(fr, u, uM, v, v, 0, 0), uM, v
    end
    return path(fr, u, u + m.Tback + 1, v, 0, u, u + m.Tback), u + m.Tback + 1, 0
end

-- étape de conduite qui commence : chemin tracé depuis l'endroit réel de la machine. Trémie pleine avant la fin d'une
-- bande : les bandes suivantes sont laissées ; true = étape sautée
function C.prepareStep(task, h, st)
    if st.prepared then
        return false
    end
    st.prepared = true
    local pk = h.pocket
    if st.harvest then
        return pk.cutShort == true
    end
    if st.from == nil then
        return false
    end
    local fr, m = pk.project.trace, pk.project.size
    local x, z = task.io:tractorPose()
    local u, v = C.toTrace(fr, x, z)
    if not pk.bandsDone and u < -2 then
        pk.cutShort = true
        log("%s : trémie pleine à %.0f m du bout de la bande : bandes suivantes laissées", task:name(), -u)
    end
    if st.to == nil then
        return pk.cutShort == true -- recul entre deux bandes
    end
    pk.bandsDone = true
    st.pts = C.endPath(fr, m, st, u, v)
    return st.pts == nil
end

-- la manœuvre commence ? (FieldWorkTaskPocket.update, machine dans sa ligne)
function C.start(task, h)
    if not C.ON or h.fill == nil or h.fill < C.MIN_FILL or task.geo.trailed or (task.opts ~= nil and task.opts.vineRows ~= nil) then
        return false
    end
    if h.clearNext ~= nil and (h.odo or 0) < h.clearNext then
        return false
    end
    h.clearNext = (h.odo or 0) + 1
    local sides = PS().sides(task)
    if (h.zone == "poche" and sides.other or sides.pipe) ~= "culture" or FieldWorkTaskHarvest.entryPending(task) then
        return false
    end
    local m, why = C.measure(task, h)
    local due, need = false, nil
    if m ~= nil then
        due, need = C.due(task, h, m)
    end
    if due == "tard" then
        m, why = C.measure(task, h, true)
        due, need = C.due(task, h, m)
    end
    if m == nil or due == "tard" then
        if not h.clearLateLogged then
            h.clearLateLogged = true
            log("%s : trémie %d %% : pas de dégagement de la place (%s)", task:name(), pct(h.fill),
                why or string.format("les bandes donneraient encore %d %%", pct(need)))
        end
        return false
    end
    if not due then
        return false
    end
    h.clearNext = (h.odo or 0) + PK().RETRY_STEP
    if PK().build(task, h, h.zone) ~= nil then
        return false -- la poche ou le recul de côté passe ici : manœuvre habituelle
    end
    local pr, reason = C.build(task, h, m)
    if pr == nil then
        log("%s : trémie %d %% : dégagement de la place impossible ici (%s) : on continue, nouvel essai %.0f m plus loin", task:name(),
            pct(h.fill), tostring(reason), PK().RETRY_STEP)
        return false
    end
    h.clearLateLogged = nil
    h.pocket = { kind = "degage", project = pr, steps = pr.steps, i = 1, stopIdx = min(task.idx, #task.wps), start = task.io:now() }
    task:setState("poche")
    log("%s : trémie %d %% : DÉGAGEMENT DE LA PLACE au point %d : %s, pas de place de l'autre côté ; recul %.0f m sur la trace, %d bande(s) tous les %.1f m à %s, ≈ %d %% de trémie",
        task:name(), pct(h.fill), task.idx, m.away and "goulotte vers le bord" or "culture sous la goulotte", pr.back, m.n, m.step, m.side > 0 and "gauche" or "droite", pct(need))
    return true
end

return C
