-- [morceau] Detour : demi-tour du catalogue et nouveau calcul. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log = fpp.F, fpp.T, fpp.log -- [morceau]
local sqrt, abs, max = math.sqrt, math.abs, math.max -- [morceau]
T.JUMP_MARGIN = 3           -- m après l'obstacle avant de reprendre le rang
T.MAX_TRIES = 2             -- essais (calcul, puis après recul) avant de rester sur place
T.ALIGN_MAX = math.rad(10)  -- outil traîné plus en biais que ça : pas de manœuvre recalculée (chemin)

-- [FP-DEBUT arracheuse-coin-cap-cible]
-- (17/12, champ 56, coin 636-655 du 1er tour) le point qui suit une manœuvre invalide peut être un petit raccord
-- (1,6 m vers l'est) qui ne suit pas la passe (vers le sud-sud-est) : le coin recalculé visait ce cap et faisait
-- une boucle. Point visé = premier point dont le morceau suivant suit le sens de la passe sur les mètres d'après.
T.TARGET_STRAY_LEN = 2.5            -- m : morceau plus court = raccord possible
T.TARGET_AHEAD = 6.0                -- m : longueur de passe qui donne son sens
T.TARGET_STRAY_ANG = math.rad(35)   -- écart de cap au-delà duquel le raccord est sauté
T.TARGET_SKIP_MAX = 3

function T:steadyTarget(L)
    local wps = self.wps
    local L0 = L
    for _ = 1, T.TARGET_SKIP_MAX do
        local a, b = wps[L], wps[L + 1]
        if a == nil or b == nil or b.invalid or b.maneuver ~= nil and b.maneuver ~= a.maneuver then
            break
        end
        local sl = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        if sl >= T.TARGET_STRAY_LEN or sl < 1e-6 then
            break
        end
        local k = L + 1
        while wps[k + 1] ~= nil and sqrt((wps[k].x - b.x) ^ 2 + (wps[k].z - b.z) ^ 2) < T.TARGET_AHEAD do
            k = k + 1
        end
        local c = wps[k]
        local dl = sqrt((c.x - b.x) ^ 2 + (c.z - b.z) ^ 2)
        if dl < T.TARGET_AHEAD * 0.5 then
            break
        end
        local ang = abs(F.angle((b.x - a.x) / sl, (b.z - a.z) / sl, (c.x - b.x) / dl, (c.z - b.z) / dl))
        if ang <= T.TARGET_STRAY_ANG then
            break
        end
        L = L + 1
    end
    if L ~= L0 then
        log("%s : après la manœuvre invalide, point %d sauté (raccord de %.1f m hors du sens de la passe) : coin recalculé vers le point %d",
            self:name(), L0, sqrt((wps[L0 + 1].x - wps[L0].x) ^ 2 + (wps[L0 + 1].z - wps[L0].z) ^ 2), L)
    end
    return L
end
-- [FP-FIN arracheuse-coin-cap-cible]

-- manœuvre recalculée (catalogue, contexte réel) jusqu'au premier point après la manœuvre ; sinon chemin au plus près
-- sur le champ ; sinon reste sur place (« Obstacle au demi-tour ») et réessaie
function T:invalidRecalc()
    local ob = self.obs
    ob.tries = ob.tries + 1
    if self.toolCmd == "down" then
        self:toolUp("manœuvre invalide", self.idx)
    end
    self.leg = nil
    self.queue = {}
    local L = self:steadyTarget(ob.invalid.b1 + 1)
    if L > #self.wps then
        log("%s : manœuvre invalide en fin de plan : fin du plan", self:name())
        self.obs = nil
        self.idx = #self.wps + 1
        self:setState("fin")
        return
    end
    if self:catalogDetour(L) then
        return
    end
    self:startJoin(math.min(L + 1, #self.wps), self.obstacleZones, "après la manœuvre invalide")
end

function T:obstacleRecalc()
    local ob = self.obs
    if ob.invalid ~= nil then
        self:invalidRecalc()
        return
    end
    if self:angleDirect() then -- [FP arracheuse-angle-recul-place]
        return
    end
    ob.tries = ob.tries + 1
    if self.toolCmd == "down" then
        self:toolUp("obstacle fixe", self.idx)
    end
    -- [FP arracheuse-demi-tour-equerre] obstacle fixe pendant le demi-tour de l'arracheuse : suite recalculée sur place
    if self.leg ~= nil and self.leg.hand ~= nil and self.rootKReplan ~= nil and self:rootKReplan(ob) then
        return
    end
    self.leg = nil
    self.queue = {}
    if ob.o == nil then
        self:startJoin(self:joinIndexFrom(ob.idx or self.idx), self.obstacleZones, "nouvel essai")
        return
    end
    self:addObstacleZone(ob.o)
    -- (24/11, 1.2.8.8, broyeur champ 27 : arbre revu pendant le trajet vers le début du 2e tour de fourrière, tout
    -- le tour 2 se fait outil baissé : « prochain point de baisse » = début des lignes, tour 2 entier sauté) point
    -- visé dans un morceau travaillé : reprise juste après l'obstacle sur le même tour / rang, comme sur un rang
    local target = ob.idx or self.idx
    -- (01/12, vigne 249 rang 10 : chemin vers le début du couloir, en bas du petit bloc, arrêté au coin du muret ;
    -- « reprise après l'obstacle » sautait les 56 m du petit bloc) vigne : le couloir se fait en entier, le chemin
    -- est recalculé autour de l'obstacle jusqu'à son début
    local vineLane = self.opts ~= nil and self.opts.vineRows ~= nil
    if vineLane and ob.inTurn then
        log("%s : vigne : obstacle sur le trajet vers le début du couloir (point %d) : chemin recalculé autour, couloir fait en entier", self:name(), math.max(1, target - 1))
    end
    if not vineLane and ob.inTurn and target ~= nil and target > 1 and self.an.down[target - 1] then
        log("%s : obstacle pendant le trajet vers le point %d (morceau travaillé) : reprise après l'obstacle sur le même tour ou rang", self:name(), target - 1)
        ob.inTurn = false
        ob.idx = target
    end
    if ob.inTurn then
        local L = self.an.nextLower[math.max(1, (ob.idx or self.idx) - 1)]
        if L == nil then
            log("%s : obstacle : plus de rang après, fin du plan", self:name())
            self.obs = nil
            self.idx = #self.wps + 1
            self:setState("fin")
            return
        end
        if self:catalogDetour(L) then
            return
        end
        self:startJoin(math.min(L + 1, #self.wps), self.obstacleZones, "contournement de l'obstacle")
        return
    end
    -- sur un rang : reprise après l'obstacle
    local o = ob.o
    local j, k = self:rowJoinAfter(o, math.max(2, ob.idx or self.idx), 0)
    if j == nil then
        local L = self.an.nextLower[math.max(1, k - 1)]
        j = L ~= nil and math.min(L + 1, #self.wps) or nil
        log("%s : obstacle près du bout du rang : on passe au rang suivant", self:name())
    else
        local a = self.wps[ob.idx - 1] or self.wps[ob.idx]
        log("%s : obstacle sur le rang : reprise au point %d, environ %.0f m de rang laissés autour de l'obstacle", self:name(), j - 1,
            sqrt((self.wps[j - 1].x - a.x) ^ 2 + (self.wps[j - 1].z - a.z) ^ 2))
    end
    self:startJoin(j, self.obstacleZones, "contournement de l'obstacle")
end

-- premier morceau du rang (à partir du morceau k) dont le début est à r + JUMP_MARGIN + extra m après l'obstacle o ;
-- renvoie l'index à rejoindre (ou nil) et le morceau où la recherche s'est arrêtée
function T:rowJoinAfter(o, k, extra)
    while k <= #self.wps and self.an.down[k - 1] do
        local w = self.wps[k]
        local dx, dz = F.moveDir(self.wps, k)
        local along = (w.x - o.x) * dx + (w.z - o.z) * dz
        if along >= (o.r or 1) + T.JUMP_MARGIN + extra and self.an.down[k] then
            return k + 1, k
        end
        k = k + 1
    end
    return nil, k
end

-- (23/11, 1.2.5.0) récolte : culture debout lue sur la carte au moment du demi-tour (au calcul du plan, c'était la
-- zone déjà récoltée prévue) ; une lecture par case de 1 m, gardée le temps d'un calcul. Autres outils : rien (nil)
function T:liveFree()
    local kind = self.opts.profile ~= nil and self.opts.profile.kind or (self.geo.profile ~= nil and self.geo.profile.kind) or nil
    if kind ~= "recolte" or PathFinderModule == nil or PathFinderModule.getMapCropAt == nil then
        return nil
    end
    local memo = {}
    return function(x, z)
        local key = math.floor(x) * 100003 + math.floor(z)
        local v = memo[key]
        if v == nil then
            local ok, crop = pcall(PathFinderModule.getMapCropAt, x, z)
            v = not (ok and type(crop) == "number" and crop ~= 0)
            memo[key] = v
        end
        return v
    end
end

-- [FP Vigne-entree-place] place libre (m) derrière le début de rang w, sens du rang (dx, dz) : premier obstacle ou point
-- hors du sol permis, par pas de ENTRY_ROOM_STEP, ENTRY_ROOM_MAX au plus
T.ENTRY_ROOM_MARGIN = 1.0 -- m gardés avant l'obstacle

function T:catalogDetour(L)
    local M, O = FPManeuver, FPPlanOrder
    local g = self.geo
    local field = self.plan ~= nil and self.plan.boundary or nil
    if M == nil or M.best == nil or O == nil or O.candidatePoints == nil or field == nil or g.profile == nil then
        return false
    end
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz, ux, uz = self.io:toolPose()
    if g.trailed and abs(F.angle(hx, hz, ux, uz)) > T.ALIGN_MAX then
        log("%s : outil en biais (%.0f°) : pas de manœuvre recalculée", self:name(), math.deg(F.angle(hx, hz, ux, uz)))
        return false
    end
    local p = g.profile
    local w = self.wps[L]
    local vine = self.opts ~= nil and self.opts.vineRows ~= nil
    local sideX, sideEntry = nil, nil
    if vine and p.vineSide ~= nil and FPPlanVines ~= nil and FPPlanVines.SIDE_REACH ~= nil then
        sideX = p.vineSide == "left" and FPPlanVines.SIDE_REACH or -FPPlanVines.SIDE_REACH
        local fm, bm = tonumber(p.frontMarker), tonumber(p.backMarker)
        if fm ~= nil and bm ~= nil and bm > 0 and fm > bm then
            sideEntry = (fm + bm) / 2 + FPPlanVines.ROW_END_CLEAR + FPPlanVines.LOWER_BEFORE + fm - bm
        end
    end
    -- [FP Vigne-demi-tour-plan] vigne, demi-tour sur place : le demi-tour rangé dans le plan (valide à son calcul) est
    -- suivi tel quel, sans recalcul (le capteur avant veille toujours) ; recalcul seulement s'il était invalide
    if vine then
        local mk = nil
        local inv = self.obs ~= nil and self.obs.live and self.obs.invalid or nil
        for i = inv ~= nil and inv.b0 or 1, inv ~= nil and inv.b1 or 0 do
            if self.wps[i] ~= nil and self.wps[i].liveTurn then
                mk = self.wps[i]
                break
            end
        end
        if mk ~= nil and FieldWorkTask.VINE_PLAN_TURN and not (mk.previewValid and type(mk.preview) == "table" and #mk.preview >= 2) then
            log("%s : vigne : demi-tour du plan pas suivi (valide au calcul %s, %d point(s) d'aperçu) : recalcul", self:name(),
                tostring(mk.previewValid == true), type(mk.preview) == "table" and #mk.preview or 0)
        end
        -- (05/12 11h15, vigne 249 : demi-tours rangés partis loin au bout, à travers le chemin) en vigne comme en champ, le
        -- demi-tour est toujours calculé sur place au bout de la ligne, d'après la vraie pose : jamais repris du plan
        if mk ~= nil and FieldWorkTask.VINE_PLAN_TURN and mk.previewValid and type(mk.preview) == "table" and #mk.preview >= 2 then
            log("%s : vigne : demi-tour du plan suivi sans recalcul (%d points, valide au calcul du plan)", self:name(), #mk.preview)
            -- [FP Vigne-demi-tour-trace] écart entre la vraie pose et le départ du demi-tour du plan
            local q1 = mk.preview[1]
            log("%s : vigne : outil en (%.1f, %.1f) cap %.0f°, départ du demi-tour du plan (%.1f, %.1f), écart %.2f m, fin (%.1f, %.1f), début du rang (%.1f, %.1f)",
                self:name(), ox, oz, math.deg(math.atan2(hz, hx)), q1.x, q1.z, sqrt((ox - q1.x) ^ 2 + (oz - q1.z) ^ 2),
                mk.preview[#mk.preview].x, mk.preview[#mk.preview].z, self.wps[L].x, self.wps[L].z)
            if self:queueDetourPoints(L, mk.preview, mk.maneuver or "demi-tour du plan", sideX) then
                return true
            end
        end
    end
    local dx, dz = F.moveDir(self.wps, L)
    -- [FP-DEBUT Vigne-demi-tour-large]
    -- (05/12 12h08, dessin : le demi-tour serré tout contre le bout des rangs (rouge) ne va pas ; sortir droit
    -- du rang (vert), tourner large en U (bleu), rentrer droit (vert)) vigne, outil traîné : rayon = la moitié de
    -- l'écart entre le couloir fini et le suivant (U complet), jamais sous le rayon de braquage
    local vRad = self:vineTurnRadius(p)
    if vine and g.trailed and vRad ~= nil then
        local lat = math.abs((w.x - ox) * -dz + (w.z - oz) * dx)
        if lat / 2 > vRad and self.vineSmallTurn ~= L then
            vRad = lat / 2
        end
        if self.vineCalc == nil or self.vineCalc.L ~= L then
            log("%s : vigne : demi-tour en U, écart des couloirs %.1f m, rayon %.1f m", self:name(), lat, vRad)
        end
    end
    -- [FP-FIN Vigne-demi-tour-large]
    local ctx = {
        from = { x = ox, z = oz, dir = { x = hx, z = hz } },
        to = { x = w.x, z = w.z, dir = { x = dx, z = dz } },
        turnRadius = vRad, width = p.width, frontMarker = p.frontMarker, backMarker = p.backMarker, hitch = p.hitch,
        canReverse = p.canReverse ~= false, field = field, islands = self:islandsWithObstacles(), outside = self.opts.outside,
        offsetX = p.offsetX,
        -- (23/11, 1.2.5.0) poteaux et arbres près du bord, comme au calcul du plan
        obstacleAt = FPPlanBorder ~= nil and ((self.opts.vineRows ~= nil and FPPlanBorder.vineProbe(FPPlanBorder.obstacleAt)) or FPPlanBorder.obstacleAt) or nil, -- (01/12) vigne : sans les pieds de vigne
        obstacleCache = self.obstacleCache,
        -- (03/12) vigne : sonde des obstacles à 0,25 m de marge ; prétailleuse : brosses comptées et entrée dans le rang
        -- en finissant le virage, comme au calcul du plan (FPPlanOrder.sideEntryAdvance)
        obstHalf = vine and FPManeuverCheck ~= nil and FPManeuverCheck.OBST_HALF_VINE or nil,
        sideToolX = sideX,
        sideEntry = sideEntry,
        vineRows = self.opts.vineRows, -- (03/12) jamais de recul dans un couloir de vigne
        free = self:liveFree(),
        -- [FP-DEBUT arracheuse-demi-tours] arracheuse : entrée en avant dans le rang (FPManeuver, FPManeuverCheck)
        rootTurn = (self.opts.vineRows == nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
            and ADFieldWorkMode.isRootHarvester(self.vehicle, false)) or nil,
        -- [FP-FIN arracheuse-demi-tours]
        liveTurn = true, -- [FP arracheuse-demi-tour-loin] demi-tour calculé au bout de la ligne (pas au plan)
    }
    -- (01/12) vigne : arrivée alignée dans le rang (ligne droite avant le premier piquet)
    local entryMins = self.opts.vineRows ~= nil and FPPlanVines ~= nil and M.bestAligned ~= nil and FPPlanVines.ENTRY_ALIGN or nil
    -- [FP Vigne-entree-place] (4/12 22h08 : « si ya 8 m jusqu'au muret profite de 7 m de place, pas de 4 m ») ligne
    -- droite avant le rang : toute la place libre derrière le début du rang (jusqu'au premier obstacle ou au bord permis)
    -- moins ENTRY_ROOM_MARGIN, essayée d'abord ; sinon les longueurs habituelles
    if entryMins ~= nil then
        local room = self:vineEntryRoom(w, dx, dz, ctx.obstacleAt)
        local want = room ~= nil and math.floor(room - T.ENTRY_ROOM_MARGIN) or nil
        if want ~= nil and want > (entryMins[1] or 0) then
            local list = { want }
            for _, e in ipairs(entryMins) do
                list[#list + 1] = e
            end
            entryMins = list
        end
        if self.vineCalc == nil or self.vineCalc.L ~= L then
            log("%s : vigne : place libre avant le rang %.1f m : ligne droite essayée %s m", self:name(), room or -1, table.concat(entryMins, ", "))
        end
    end
    local ok, cand, why
    -- [FP-DEBUT Vigne-demi-tour-etale]
    -- (05/12, vérification 1.6.4.4) vigne : demi-tour calculé sur place étalé sur plusieurs images (pas de coroutine en
    -- jeu) : calcul rejoué à chaque image (FPPlan.rp, budget FPPlan.REPLAY_BUDGET_MS), recherche en étoile reprise où
    -- elle s'était arrêtée, gardée par la tâche (starCache) ; tracteur arrêté au bout du rang pendant le calcul
    local vc = nil
    if vine and FPPlan ~= nil and FPPlan.PAUSE ~= nil then
        vc = self.vineCalc
        if vc == nil or vc.L ~= L then
            vc = { L = L, rp = { level = { seq = 0, memo = {} }, fresh = 0 }, starCache = {}, frames = 0 }
            self.vineCalc = vc
        end
        ctx.starCache = vc.starCache
        local rp = vc.rp
        rp.level.seq, rp.fresh = 0, 0
        rp.clock = T.vineClock
        rp.t0 = T.vineClock()
        rp.budget = FPPlan.REPLAY_BUDGET_MS or 10
        FPPlan.rp = rp
    end
    -- [FP-FIN Vigne-demi-tour-etale]
    if entryMins ~= nil then
        ok, cand, why = pcall(M.bestAligned, ctx, entryMins)
        if ok and cand ~= nil and cand.valid ~= false then
            log("%s : vigne : manœuvre %s, %.1f m droits dans l'axe du rang avant son début", self:name(), tostring(cand.kind), cand.entryMin or 0)
        end
    elseif not vine and not ctx.rootTurn and self.turnBest ~= nil then -- [FP angles-toutes-machines] réglages et radar
        local used, free
        ok, cand, why, used, free = self:turnBest(ctx, L)
        if ok == "suite" then
            return true -- essai suivant à l'image suivante (FieldWorkTask:update -> T:turnCalcStep)
        end
        ctx, self.turnFieldOff = used, free or nil
    else
        ok, cand, why = pcall(M.best, ctx)
    end
    -- [FP-DEBUT Vigne-demi-tour-etale]
    if vc ~= nil then
        FPPlan.rp = nil
        vc.frames = vc.frames + 1
        if not ok and cand == FPPlan.PAUSE then
            return true -- calcul repris à l'image suivante (FieldWorkTask:update -> T:vineCalcStep)
        end
        self.vineCalc = nil
        if ADTraces ~= nil and ADTraces.add ~= nil then
            ADTraces.add(string.format("[AD-DemiTourVigne] %s : demi-tour calculé sur place en %d image(s)", self:name(), vc.frames))
        end
    end
    -- [FP-FIN Vigne-demi-tour-etale]
    -- [FP Vigne-demi-tour-large] U large impossible (muret proche, couloirs écartés) : nouvel essai au rayon serré
    if (not ok or cand == nil or cand.valid == false) and vine and g.trailed and self.vineSmallTurn ~= L
        and (tonumber(ctx.turnRadius) or 0) > (self:vineTurnRadius(p) or 0) + 0.01 then
        self.vineSmallTurn = L
        log("%s : vigne : demi-tour en U de %.1f m impossible : nouvel essai au rayon de braquage %.1f m", self:name(), ctx.turnRadius, self:vineTurnRadius(p) or -1)
        return self:catalogDetour(L)
    end
    if not ok or cand == nil or cand.valid == false then
        log("%s : manœuvre recalculée impossible (%s)", self:name(), tostring(ok and (why or (cand and cand.reason)) or cand))
        -- [FP Vigne-demi-tour-trace] données du recalcul refusé
        log("%s : recalcul refusé : outil (%.1f, %.1f) cap %.0f°, tracteur (%.1f, %.1f), vers (%.1f, %.1f) cap %.0f°, rayon %.1f m, %d îlot(s) dont %d obstacle(s) vu(s), vigne %s",
            self:name(), ox, oz, math.deg(math.atan2(hz, hx)), px, pz, w.x, w.z, math.deg(math.atan2(dz, dx)), tonumber(ctx.turnRadius) or -1,
            #ctx.islands, #self.obstacleZones, tostring(vine))
        for _, z in ipairs(self.obstacleZones) do
            log("%s : recalcul refusé : obstacle vu en (%.1f, %.1f), îlot de %.1f m", self:name(), z.x, z.z, 2 * (z.radius or 0))
        end
        return false
    end
    local okP, pts = pcall(O.candidatePoints, {}, ctx, cand)
    if not okP or type(pts) ~= "table" or #pts < 2 then
        return false
    end
    if vine then
        pts = self:vineEntryOnAxis(pts, w, dx, dz, cand.entryMin)
    end
    -- [FP-DEBUT arracheuse-demi-tours] entrée en avant : manœuvre coupée quand l'arracheur arrive au début du rang ;
    -- la suite du rang est conduite outil baissé (baisse au point L), l'alignement se finit en roulant
    if ctx.rootTurn and cand.entryAdvance ~= nil then
        local cut = nil
        for i = #pts, 2, -1 do
            if pts[i].reverse == true then
                break
            end
            if (pts[i].x - w.x) * dx + (pts[i].z - w.z) * dz >= -0.5 then
                cut = i
            end
        end
        if cut ~= nil and cut < #pts then
            local kept = {}
            for i = 1, cut do
                kept[i] = pts[i]
            end
            log("%s : arracheuse : %s, entrée en avant, arracheur baissé au début du rang (%d points gardés sur %d, passe avancée de %.1f m au calcul)",
                self:name(), tostring(cand.kind), cut, #pts, cand.entryAdvance)
            pts = kept
        end
    end
    -- [FP-FIN arracheuse-demi-tours]
    return self:queueDetourPoints(L, pts, cand.kind, sideX)
end

-- tronçons d'une manœuvre (points outil x, z ; tracteur tx, tz ; reverse) jusqu'au début du rang L ; true si retenue
function T:queueDetourPoints(L, pts, kind, sideX)
    local g = self.geo
    local w = self.wps[L]
    local cand = { kind = kind }
    local fieldOff = self.turnFieldOff -- [FP angles-toutes-machines] limité au champ : pas contrôlé pour cette manœuvre
    self.turnFieldOff = nil
    -- jamais hors du champ (et de sa bordure permise)
    if self.io.onField ~= nil and not fieldOff then
        -- outil de côté (prétailleuse) : ses brosses longent le rang, le rang ne compte que pour le tracteur
        local io = self.io
        local sideRows = sideX ~= nil and io.opts ~= nil and io.opts.vineRows or nil
        local function toolOnField(x, z)
            if sideRows == nil then
                return io:onField(x, z)
            end
            io.opts.vineRows = nil
            local okF, r = pcall(io.onField, io, x, z)
            io.opts.vineRows = sideRows
            return okF and r
        end
        for i, q in ipairs(pts) do
            if not toolOnField(q.x, q.z) or (q.tx ~= nil and not io:onField(q.tx, q.tz)) then
                log("%s : manœuvre recalculée %s refusée : point %d hors du champ ou sur un rang (%.1f, %.1f)", self:name(),
                    tostring(cand.kind), i, q.tx or q.x, q.tz or q.z)
                return false
            end
        end
    end
    -- tronçons : un par sens de marche
    local legs, cur, curRev = {}, nil, nil
    local function flush()
        if cur ~= nil and #cur >= 2 then
            local mode = (curRev and g.trailed) and "tool" or "tractor"
            local list = {}
            for _, q in ipairs(cur) do
                if mode == "tool" then
                    list[#list + 1] = { x = q.x, z = q.z }
                else
                    list[#list + 1] = { x = q.tx or q.x, z = q.tz or q.z }
                end
            end
            legs[#legs + 1] = self:virtualLeg(list, curRev, mode, "détour", curRev and F.REVERSE_SPEED or F.TURN_SPEED, true)
            legs[#legs].fieldOff = fieldOff
            legs[#legs].catalog = true -- (23/11, 1.2.5.0) suivi comme une manœuvre du plan (FieldWorkTask:driveLeg)
        end
    end
    for i, q in ipairs(pts) do
        -- sens du morceau qui mène au point (le premier point prend celui du deuxième) ; (17/11, champ 7) l'ancien
        -- « i > 1 and ... or ... » mettait toute la manœuvre en recul dès que le 1er morceau reculait
        local rev
        if i == 1 then
            rev = pts[2] ~= nil and pts[2].reverse == true
        else
            rev = q.reverse == true
        end
        if cur == nil or rev ~= curRev then
            local last = cur ~= nil and cur[#cur] or nil
            flush()
            cur, curRev = {}, rev
            if last ~= nil then
                cur[1] = last
            end
        end
        cur[#cur + 1] = q
    end
    flush()
    if #legs == 0 then
        return false
    end
    if not legs[#legs].reverse then
        legs[#legs].cusp = false
    end
    for _, leg in ipairs(legs) do
        leg.detourL = L -- [FP manoeuvre-recul-de-travers] début du rang visé, pour un recalcul en cours de manœuvre
        self:queueLeg(leg)
    end
    self.joinIdx = math.min(L + 1, #self.wps)
    self.idx = self.joinIdx
    -- (18/11) rang déjà baissé au point L (baisse du plan dans la manœuvre remplacée) : baisse forcée au point L,
    -- sinon le rang serait fait outil levé
    self.forceLower = (self.an.down[L] and not self.an.lowerAt[L]) and L or nil
    if self.obs ~= nil and self.obs.live then
        log("%s : demi-tour sur place : %s, %d tronçon(s), vers le rang %s", self:name(), tostring(cand.kind), #legs, tostring(w.row))
    else
        log("%s : manœuvre recalculée avec l'obstacle en îlot : %s, %d tronçon(s), vers le rang %s", self:name(), tostring(cand.kind), #legs, tostring(w.row))
    end
    self.obs = nil
    self:setState("manoeuvre")
    return true
end

-- aucun chemin : recul de dégagement, puis nouvel essai ; sinon reste sur place
function T:onNoPath(p)
    local ob = self.obs
    local short = self:shortApproach() -- (17/11) outil traîné : jamais 4 m (zigzag), voir FieldWorkTaskApproach.lua
    if p ~= nil and p.back ~= nil and p.back > short + 0.5 and p.j ~= nil then
        -- pas la place de s'aligner sur la ligne d'approche entière (bord du champ) : ligne courte, l'outil finit
        -- de s'aligner au début du rang
        log("%s : nouvel essai avec une ligne d'approche de %.0f m", self:name(), short)
        self:startJoin(p.j, p.zones, p.why, short)
        return
    end
    if ob == nil then
        -- départ ou reprise sans obstacle connu : on attend et on réessaie
        self.obs = { o = nil, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = false, tries = T.MAX_TRIES, backedOff = true, idx = self.idx,
            blockedSince = self.io:now() }
        self:blocked("aucun chemin vers le point de départ")
        return
    end
    -- obstacle au départ du rang visé (sur sa ligne d'approche) : rang repris plus loin, après l'obstacle
    if ob.o ~= nil and not ob.skipped and p ~= nil and p.j ~= nil and self.an.down[p.j - 1] then
        ob.skipped = true
        local j = self:rowJoinAfter(ob.o, p.j, FieldWorkTask.APPROACH_SHORT + self.geo.behind)
        if j ~= nil and j > p.j then
            log("%s : rang repris au point %d, après l'obstacle (environ %.0f m laissés)", self:name(), j - 1,
                sqrt((self.wps[j - 1].x - self.wps[p.j - 1].x) ^ 2 + (self.wps[j - 1].z - self.wps[p.j - 1].z) ^ 2))
            self:startJoin(j, p.zones, "contournement de l'obstacle")
            return
        end
    end
    if not ob.backedOff and ob.tries < T.MAX_TRIES then
        ob.backedOff = true
        if self:backoff() then
            return
        end
    end
    if ob.o == nil and ob.invalid == nil and not ob.guard then
        self:blocked("aucun chemin vers le point de départ")
    else
        self:blocked(ob.inTurn and "Obstacle au demi-tour" or "Obstacle sur le rang")
    end
end
