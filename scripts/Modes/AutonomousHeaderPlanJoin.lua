-- ============================================================================================================
-- FarmPilot : AutonomousHeaderPlanJoin.lua
-- Plan du champ, moissonneuse BARRE MONTÉE : le chemin vers le point de départ (ou de reprise) du plan est calculé
-- avec l'emprise de la barre, en marche avant et arrière, au lieu du chercheur de chemin habituel qui ne voit que la
-- machine.
--
-- Cause (28/11, 1.3.8.3, Lexion 6900 + Convio Flex 1080, champ 77) : remorque porte-barre posée dans le champ à
-- récolter (rien de dégagé au bord), barre attelée en (87, -727), « barre déjà au bord du champ, le travail est lancé
-- d'ici ». Le chemin vers le départ du plan (point 24, (81, -727), coin du champ contre le grillage de la zone gasoil)
-- est calculé par le chercheur habituel : machine seule, marche avant seule. 1er essai : aucun chemin ; 2e essai :
-- chemin trouvé (101, -709) puis courbe directe ; la barre de 10,8 m est allée contre le grillage en (109, -725),
-- « Obstacle sur le rang », puis « aucun chemin vers le point de départ » sans fin (essai 127) : toutes les cases
-- autour du départ refusées (obstacle).
--
-- Règle : moissonneuse avec sa barre = le chemin vers le plan tient compte de la barre (10,8 m) et des obstacles en
-- hauteur (grillages, arbres, bâtiments), marche avant et arrière permises (comme le trajet barre montée calculé
-- avant la pose, AutonomousHeaderAccess.lua) ; la machine reste dans le champ et sa bordure ; jamais hors du champ.
-- - Recherche : ADFrontShunt (Tasks/FetchFrontToolShunt.lua) par ADHeaderAccess.checkFrom, règles d'ici :
--   machine : obstacles, eau, hors du champ et de sa bordure (zone du plan) refusés ; culture debout refusée sauf
--   sous la machine au départ (START_FREE m autour d'elle, elle y est déjà), près du but (ADHeaderAccess.CROP_NEAR m :
--   la coupe commence là) ou si le plan permet la culture en dernier recours ; barre relevée : obstacles en hauteur.
-- - Trouvé : les morceaux avant / arrière sont mis en file (« chemin barre », « recul barre »), puis la ligne
--   d'approche habituelle.
-- - Pas trouvé : « aucun chemin » comme avant (le plan réessaie, puis prend le début de la ligne plus loin) ; le
--   chercheur habituel n'est repris que si la zone est trop grande (plus de ADHeaderAccess.BOX_MAX m).
-- - Ensileuse (moissonneuse « tampon ») jamais concernée. Réglage ON = false : comme avant.
-- - Journal : barre.xml (« [Barre] ») et plan.xml.
-- Branché par : Tasks/FieldWorkTaskGame.lua (planPath, enveloppé) et Tasks/FieldWorkTask.lua (updatePlanning,
-- enveloppé). Chargé par register.lua après les fichiers FieldWorkTask.
-- ============================================================================================================

ADHeaderPlanJoin = {}

ADHeaderPlanJoin.ON = true
ADHeaderPlanJoin.SPAN_EXTRA = 1.0      -- m : barre plus large que la machine d'au moins ça (sinon chercheur habituel)
ADHeaderPlanJoin.START_FREE = 14       -- m autour de la machine au départ : la culture y est permise (elle y est déjà)
ADHeaderPlanJoin.NODES_PER_FRAME = 80  -- positions étudiées par image (petits PC)
ADHeaderPlanJoin.TIMEOUT = 60000       -- ms de calcul au plus
-- (06/12, 1.6.7.0, Lexion champ 5, Strict sans bordure : arrière de la machine hors du contour au départ, « 1 positions »,
-- même culture permise) : hors du champ permis à START_OUT m du départ de la machine, pour en sortir et rentrer au champ
ADHeaderPlanJoin.START_OUT = 14        -- m autour du départ de la machine : hors du champ permis (obstacles et eau refusés)

local function log(fmt, ...)
    if ADHeaderFlow ~= nil and ADHeaderFlow.log ~= nil then
        ADHeaderFlow.log(fmt, ...)
    end
end

local function nameOf(v)
    if ADHeaderFlow ~= nil and ADHeaderFlow.vehicleName ~= nil then
        return ADHeaderFlow.vehicleName(v)
    end
    return tostring(v)
end

local function groundY(x, z)
    if getTerrainHeightAtWorldPos == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return 0
    end
    return getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, 0, z)
end

-- barre attelée à une moissonneuse (pas une ensileuse), plus large que la machine : rend la barre
function ADHeaderPlanJoin.headerOf(v)
    if not ADHeaderPlanJoin.ON or v == nil or v.ad == nil or ADHeaderFlow == nil or ADHeaderAccess == nil
        or ADFrontShunt == nil or ADHeaderFlow.isCombine == nil or not ADHeaderFlow.isCombine(v) then
        return nil
    end
    if v.spec_combine ~= nil and v.spec_combine.isBufferCombine == true then
        return nil
    end
    local header = ADHeaderFlow.attachedHeader(v)
    if header == nil then
        return nil
    end
    local _, span = ADHeaderFlow.headerBox(header)
    local width = (v.size ~= nil and v.size.width) or 4
    if span == nil or span < width + ADHeaderPlanJoin.SPAN_EXTRA then
        return nil
    end
    return header
end

local function overlap(yield, x, z, y, halfY)
    if yield == nil or yield.overlapHit == nil then
        return false
    end
    return yield:overlapHit(x, groundY(x, z) + y, z, 0, 0.5, halfY, 0.5)
end

-- règles des cases : machine (body) et barre relevée (high)
function ADHeaderPlanJoin.rules(io, v, from, goal, mayCrossCrop)
    local yield = v.ad.trafficYieldModule
    local free2 = ADHeaderPlanJoin.START_FREE * ADHeaderPlanJoin.START_FREE
    local out2 = ADHeaderPlanJoin.START_OUT * ADHeaderPlanJoin.START_OUT
    local near2 = ADHeaderAccess.CROP_NEAR * ADHeaderAccess.CROP_NEAR
    local body = function(x, z)
        if overlap(yield, x, z, ADFrontShunt.OVERLAP_HEIGHT, ADFrontShunt.OVERLAP_HALF_Y) then
            return true
        end
        if ADHeaderFlow.isWater ~= nil and ADHeaderFlow.isWater(x, z, groundY(x, z)) then
            return true
        end
        if io.onField ~= nil and io:onField(x, z) ~= true then
            local ox, oz = x - from.x, z - from.z
            if ox * ox + oz * oz > out2 then
                return true
            end
        end
        if not mayCrossCrop and PathFinderModule ~= nil and PathFinderModule.getMapCropAt ~= nil then
            local ok, crop = pcall(PathFinderModule.getMapCropAt, x, z)
            if ok and type(crop) == "number" and crop ~= 0 then
                local sx, sz = x - from.x, z - from.z
                local gx, gz = x - goal.x, z - goal.z
                if sx * sx + sz * sz > free2 and gx * gx + gz * gz > near2 then
                    return true
                end
            end
        end
        return false
    end
    local high = function(x, z)
        return overlap(yield, x, z, ADHeaderAccess.HIGH_Y, ADHeaderAccess.HIGH_HALF_Y)
    end
    return body, high
end

-- calcul : objet de ADHeaderAccess.checkFrom, ou nil + raison
function ADHeaderPlanJoin.newCheck(io, v, header, ax, az, dx, dz, mayCrossCrop)
    local node = v.components[1].node
    local x, _, z = getWorldTranslation(node)
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    local from = { x = x, z = z, h = math.atan2(hz, hx) }
    local l = math.sqrt(dx * dx + dz * dz)
    if l < 0.001 then
        return nil, "cap du départ inconnu"
    end
    local goal = { x = ax, z = az, h = math.atan2(dz / l, dx / l) }
    local body, high = ADHeaderPlanJoin.rules(io, v, from, goal, mayCrossCrop)
    local radius = 6
    if AutoDrive ~= nil and AutoDrive.getDriverRadius ~= nil then
        local ok, r = pcall(AutoDrive.getDriverRadius, v, true)
        if ok and type(r) == "number" and r > 0 then
            radius = r
        end
    end
    local dim = ADHeaderAccess.dimensions(v, header)
    local job = { combine = v, header = header }
    local check = ADHeaderAccess.checkFrom(job, from, goal, dim, { body = body, high = high, radius = radius, dim = dim })
    log("%s : chemin barre montée vers le plan à calculer : de (%.0f, %.0f) à (%.0f, %.0f), barre %.1f m%s", nameOf(v),
        from.x, from.z, goal.x, goal.z, dim.span, mayCrossCrop and ", culture permise (dernier recours du plan)" or "")
    return check
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement 1 : le chercheur de chemin du plan (FieldWorkTaskGame:planPath)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTaskGame ~= nil and FieldWorkTaskGame.planPath ~= nil then
    local basePlanPath = FieldWorkTaskGame.planPath
    function FieldWorkTaskGame:planPath(ax, az, dx, dz, zones, mayCrossCrop)
        local v = self.vehicle
        local okH, header = pcall(ADHeaderPlanJoin.headerOf, v)
        if not okH or header == nil then
            return basePlanPath(self, ax, az, dx, dz, zones, mayCrossCrop)
        end
        local ok, check, why = pcall(ADHeaderPlanJoin.newCheck, self, v, header, ax, az, dx, dz, mayCrossCrop)
        if not ok or check == nil then
            log("%s : chemin barre montée pas calculable (%s), chercheur habituel", nameOf(v), tostring(ok and why or check))
            return basePlanPath(self, ax, az, dx, dz, zones, mayCrossCrop)
        end
        local io = self
        local h = { fpHeaderJoin = true, check = check, started = io:now() }
        function h.update(_, dt)
            if h.base ~= nil then
                return h.base:update(dt)
            end
            local okS, done, good, res = pcall(check.step, check, ADHeaderPlanJoin.NODES_PER_FRAME)
            if not okS then
                log("ERREUR chemin barre montée vers le plan : %s", tostring(done))
                return "none"
            end
            if not done then
                if io:now() - h.started > ADHeaderPlanJoin.TIMEOUT then
                    log("%s : chemin barre montée vers le plan : trop long à calculer", nameOf(v))
                    return "none"
                end
                return "running"
            end
            if good then
                h.result = res
                return "header", res
            end
            local s = check.search
            if s ~= nil and s.why == "trop loin" then
                log("%s : départ du plan trop loin pour le calcul barre montée, chercheur habituel", nameOf(v))
                h.base = basePlanPath(io, ax, az, dx, dz, zones, mayCrossCrop)
                return "running"
            end
            return "none"
        end
        return h
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement 2 : trajet trouvé, morceaux avant / arrière mis en file (FieldWorkTask:updatePlanning)
-- ------------------------------------------------------------------------------------------------------------
if FieldWorkTask ~= nil and FieldWorkTask.updatePlanning ~= nil and FieldWorkTaskFollow ~= nil then
    local F = FieldWorkTaskFollow
    local baseUpdatePlanning = FieldWorkTask.updatePlanning
    function FieldWorkTask:updatePlanning(dt)
        local p = self.planning
        if p == nil or p.handle == nil or not p.handle.fpHeaderJoin or p.handle.base ~= nil then
            return baseUpdatePlanning(self, dt)
        end
        self.io:hold(dt)
        local status, res = p.handle:update(dt)
        if status == "running" then
            return
        end
        if status ~= "header" then
            -- « none » : suite habituelle (nouvel essai, début de ligne plus loin...) ; le chercheur habituel repris
            -- (zone trop grande) : la suite par la fonction habituelle
            if p.handle.base ~= nil then
                p.start = self.io:now()
                return
            end
            self.planning = nil
            log("%s : aucun chemin barre montée vers le point %d", nameOf(self.vehicle), self.idx - 1)
            self:onNoPath(p)
            return
        end
        self.planning = nil
        self.obs = nil
        self.joinFails = nil
        local node = self.vehicle.components[1].node
        local x, _, z = getWorldTranslation(node)
        local prev = { x = x, z = z }
        local legs, cur, curDir = 0, nil, nil
        local function flush()
            if cur ~= nil and #cur >= 2 then
                local back = curDir < 0
                self:queueLeg(self:virtualLeg(cur, back, "tractor", back and "recul barre" or "chemin",
                    back and F.REVERSE_SPEED or F.TRANSIT_SPEED, true))
                legs = legs + 1
            end
        end
        for _, wp in ipairs(res.points) do
            local dir = wp.isReverse and -1 or 1
            if dir ~= curDir then
                flush()
                cur, curDir = { { x = prev.x, z = prev.z } }, dir
            end
            cur[#cur + 1] = { x = wp.x, z = wp.z }
            prev = wp
        end
        flush()
        local pose = self.joinTarget
        self:queueLeg(self:virtualLeg({ { x = p.ax, z = p.az }, { x = pose.tx, z = pose.tz } }, false, "tractor", "approche", F.APPROACH_SPEED, false))
        log("%s : chemin barre montée vers le point %d : %.0f m dont %.0f m en marche arrière, %d morceau(x), puis ligne d'approche",
            nameOf(self.vehicle), self.idx - 1, res.length or 0, res.back or 0, legs)
        self:setState(legs > 0 and "chemin" or "approche")
    end
end

-- ============================================================================================================
-- Manœuvres du plan barre montée : machine DANS le champ, jamais dans la bordure.
--
-- Cause (28/11, 1.3.8.3, Lexion + Convio 10,8 m, champ 77) : les manœuvres du plan (coin éventail après les rangs
-- 5 à 7, recul de 79 m ; coin arrondi après le rang 7, points 573 à 582) sont contrôlées sur « le champ et sa
-- bordure permise » (bande de 6 m autour du contour) : la Lexion a tourné barre levée dans l'herbe sous les arbres
-- et sur le chaume du champ 76 (contour du 77 fusionné avec le 76 : « sol continu = champs du jeu 76 + 77 », voir le
-- fil des plans), grande boucle hors du 77.
-- Règle : barre montée = trajet gardé dans le champ (règle du 17/11, comme la pose de la barre).
-- - Moissonneuse avec sa barre (ADHeaderPlanJoin.headerOf) : au contrôle d'une manœuvre du plan
--   (FieldWorkTask:checkManeuver), « sur le champ » = dans le contour seul (GM:onField / GM:pointAllowed sans la
--   bordure). Un point de la machine dehors : manœuvre remplacée comme une manœuvre invalide (manœuvre recalculée sur
--   place sans bordure, sinon chemin barre montée avant / arrière dans le champ, Branchements 1 et 2).
-- - Le contrôle strict reste actif pendant le remplacement (calcul, chemin, recul, approche) et s'arrête au retour
--   sur le rang (état « rang ») ou à la fin du plan.
-- - Trace par seconde de la machine pendant toute manœuvre du plan, barre baissée comprise (avant : barre levée
--   seulement ; le coin arrondi du 77 n'avait laissé aucune position).
-- - Réglage ADHeaderPlanJoin.TURN_IN_FIELD = false : comme avant.
-- ============================================================================================================
ADHeaderPlanJoin.TURN_IN_FIELD = true
ADHeaderPlanJoin.STRICT_START_FREE = 14 -- m autour de la machine au début du contrôle strict : bordure permise pour rentrer

local function fieldOf(io)
    local o = io.opts
    return (o ~= nil and (o.field or (o.plan ~= nil and o.plan.boundary))) or io.boundary
end

-- dans le contour du champ seul (sans la bordure permise)
function ADHeaderPlanJoin.strictInside(io, x, z)
    local field = fieldOf(io)
    if field == nil or FPPlanGeometry == nil or FPPlanGeometry.inside == nil then
        return true
    end
    return FPPlanGeometry.inside(field, x, z) == true
end

if FieldWorkTaskGame ~= nil and FieldWorkTaskGame.onField ~= nil and FieldWorkTaskGame.pointAllowed ~= nil then
    local baseOnField = FieldWorkTaskGame.onField
    -- (28/11, 1.3.9.3, Lexion champ 77, point 709 : machine au bout du rang déjà hors du contour, en (81, -710), quand le
    -- contrôle strict a commencé : toutes les cases autour d'elle refusées, « 1 positions », bloquée sans fin) près de
    -- l'endroit où le contrôle strict a commencé (STRICT_START_FREE m), la bordure reste permise pour rentrer au champ
    local function strictOk(io, x, z)
        if ADHeaderPlanJoin.strictInside(io, x, z) then
            return true
        end
        local p = io.fpHeaderStrictFrom
        if p ~= nil then
            local dx, dz = x - p.x, z - p.z
            local r = ADHeaderPlanJoin.STRICT_START_FREE
            return dx * dx + dz * dz <= r * r
        end
        return false
    end
    function FieldWorkTaskGame:onField(x, z)
        if self.fpHeaderStrict then
            return strictOk(self, x, z) and baseOnField(self, x, z)
        end
        return baseOnField(self, x, z)
    end
    local basePointAllowed = FieldWorkTaskGame.pointAllowed
    function FieldWorkTaskGame:pointAllowed(x, z)
        if self.fpHeaderStrict and not strictOk(self, x, z) then
            return false
        end
        return basePointAllowed(self, x, z)
    end
end

if FieldWorkTask ~= nil and FieldWorkTask.checkManeuver ~= nil and FieldWorkTask.setState ~= nil then
    local function strictWanted(task)
        if not ADHeaderPlanJoin.TURN_IN_FIELD or task.io == nil then
            return false
        end
        local ok, header = pcall(ADHeaderPlanJoin.headerOf, task.vehicle)
        return ok and header ~= nil
    end

    -- manœuvre d'entrée (recul jusqu'à l'entrée, passes d'entrée) : sort par l'entrée exprès, jamais concernée
    local function entryManeuver(task, leg)
        local wps = task.wps
        if wps == nil or FieldWorkTaskFollow == nil or FieldWorkTaskFollow.isManeuverPoint == nil then
            return true
        end
        local isM = FieldWorkTaskFollow.isManeuverPoint
        local first = nil
        for i = leg.k0, leg.k1 do
            if isM(wps[i]) then
                first = i
                break
            end
        end
        if first == nil then
            return true
        end
        local b0, b1 = first, first
        while b0 > 2 and isM(wps[b0 - 1]) do
            b0 = b0 - 1
        end
        while b1 < #wps and isM(wps[b1 + 1]) do
            b1 = b1 + 1
        end
        for i = math.max(1, b0 - 1), math.min(#wps, b1 + 1) do
            local w = wps[i]
            if w.entryBack or w.kind == "entry" then
                return true
            end
        end
        return false
    end

    local baseCheck = FieldWorkTask.checkManeuver
    function FieldWorkTask:checkManeuver(leg)
        if not strictWanted(self) or leg == nil or leg.k0 == nil or leg.k1 == nil or entryManeuver(self, leg) then
            return baseCheck(self, leg)
        end
        local was = self.io.fpHeaderStrict
        self.io.fpHeaderStrict = true
        local replaced, short = baseCheck(self, leg)
        if replaced == true then
            if not was then
                log("%s : barre montée : manœuvre du plan remplacée, la machine reste dans le champ (sans la bordure) jusqu'au rang suivant",
                    nameOf(self.vehicle))
            end
        else
            self.io.fpHeaderStrict = was
            if not was then
                self.io.fpHeaderStrictFrom = nil
            end
        end
        return replaced, short
    end

    -- manœuvre jugée à remplacer (contrôle fait sans zone libre) : la zone libre autour de la machine commence ici
    if FieldWorkTask.onInvalidManeuver ~= nil then
        local baseInvalid = FieldWorkTask.onInvalidManeuver
        function FieldWorkTask:onInvalidManeuver(...)
            if self.io ~= nil and self.io.fpHeaderStrict and self.io.fpHeaderStrictFrom == nil and self.io.tractorPose ~= nil then
                local okP, px, pz = pcall(self.io.tractorPose, self.io)
                if okP and type(px) == "number" then
                    self.io.fpHeaderStrictFrom = { x = px, z = pz }
                    if not ADHeaderPlanJoin.strictInside(self.io, px, pz) then
                        log("%s : barre montée : machine déjà hors du contour en (%.0f, %.0f) : bordure permise à %d m d'elle pour rentrer au champ",
                            nameOf(self.vehicle), px, pz, ADHeaderPlanJoin.STRICT_START_FREE)
                    end
                end
            end
            return baseInvalid(self, ...)
        end
    end

    local baseSetState = FieldWorkTask.setState
    function FieldWorkTask:setState(state)
        if (state == "rang" or state == "fin" or state == "fini") and self.io ~= nil and self.io.fpHeaderStrict then
            self.io.fpHeaderStrict = nil
            self.io.fpHeaderStrictFrom = nil
        end
        return baseSetState(self, state)
    end

    -- manœuvre recalculée sur place : sans la bordure tant que le contrôle strict est actif
    if FieldWorkTask.catalogDetour ~= nil then
        local baseCatalog = FieldWorkTask.catalogDetour
        function FieldWorkTask:catalogDetour(L)
            if self.io == nil or not self.io.fpHeaderStrict or self.opts == nil then
                return baseCatalog(self, L)
            end
            local outside = self.opts.outside
            self.opts.outside = nil
            local ok, r = pcall(baseCatalog, self, L)
            self.opts.outside = outside
            if not ok then
                log("ERREUR manœuvre recalculée dans le champ : %s", tostring(r))
                return false
            end
            return r
        end
    end
end

-- trace par seconde pendant une manœuvre du plan, barre baissée comprise (barre levée : déjà tracée)
if FieldWorkTask ~= nil and FieldWorkTask.update ~= nil then
    local baseUpdate = FieldWorkTask.update
    function FieldWorkTask:update(dt)
        local r = baseUpdate(self, dt)
        if self.maneuverInfo ~= nil and self.toolCmd == "down" and self.io ~= nil and self.io.trainTrace ~= nil
            and self.vehicle ~= nil and ADHeaderFlow ~= nil and ADHeaderFlow.isCombine ~= nil and ADHeaderFlow.isCombine(self.vehicle) then
            local now = self.io.now ~= nil and self.io:now() or 0
            if now - (self.trainLogAt or -1e9) >= (FieldWorkTask.FOLLOW_LOG_MS or 1000) then
                self.trainLogAt = now
                local ok, txt = pcall(self.io.trainTrace, self.io)
                if ok and txt ~= nil and txt ~= "" and ADTraces ~= nil and ADTraces.add ~= nil then
                    ADTraces.add(string.format("[FP-Plan] %s : manoeuvre %s point %d : %s", nameOf(self.vehicle),
                        tostring(self.maneuverInfo.name), self.idx or 0, tostring(txt)))
                end
            end
        end
        return r
    end
end

-- ============================================================================================================
-- Début de rang sans place pour la ligne d'approche, barre montée : rang rejoint plus loin, puis recul sur le rang
--
-- Cause (28/11, 1.3.9.6, Lexion + Convio 10,8 m, champ 77, rang 17) : « ligne d'approche raccourcie à 0 m » (bord du
-- champ derrière le début du rang) ; la machine arrive au point 1197 en biais (14°, 2,9 m de côté), la coupe est
-- baissée là et le rang commence à 3,4 m de sa ligne : bande debout sur ~8 m.
-- Règle : moissonneuse avec sa barre, récolte, ligne d'approche de moins de APPROACH_MIN m au début d'un rang : le
-- rang est rejoint ROW_IN m plus loin (ligne d'approche sur le rang lui-même), puis recul sur le rang jusqu'à son
-- début et coupe en avant (FieldWorkTaskApproach.lua : entryBackAfterJoin, recul arrêté au dernier point sur le champ).
-- ============================================================================================================
ADHeaderPlanJoin.ROW_BACK_IN = true
ADHeaderPlanJoin.APPROACH_MIN = 2  -- m : ligne d'approche plus courte = rang rejoint plus loin
ADHeaderPlanJoin.ROW_IN = 8        -- m dans le rang au moins

if FieldWorkTask ~= nil and FieldWorkTask.fitApproach ~= nil and FieldWorkTask.entryBackAfterJoin ~= nil then
    local baseFit = FieldWorkTask.fitApproach
    function FieldWorkTask:fitApproach(j, imposed)
        local j2, pose, room = baseFit(self, j, imposed)
        if not ADHeaderPlanJoin.ROW_BACK_IN or self.harvest == nil or self.geo == nil or self.geo.trailed or self.entryBackFrom ~= nil
            or room == nil or room >= ADHeaderPlanJoin.APPROACH_MIN or j2 ~= j or self.wps == nil or self.wps[j - 1] == nil
            or self.wps[j - 1].kind ~= "row" or self.an == nil or not self.an.down[j - 1] then
            return j2, pose, room
        end
        local okH, header = pcall(ADHeaderPlanJoin.headerOf, self.vehicle)
        if not okH or header == nil then
            return j2, pose, room
        end
        -- morceaux suivants du même rang (outil baissé, même sens), jusqu'à ROW_IN m
        local k, shift = j, 0
        while k < #self.wps and self.an.down[k] and not self.wps[k + 1].reverse and self.wps[k].kind == "row" and not self.wps[k].raise do
            k = k + 1
            local a, b = self.wps[k - 2], self.wps[k - 1]
            shift = shift + math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
            if shift >= ADHeaderPlanJoin.ROW_IN then
                break
            end
        end
        if k == j or shift < ADHeaderPlanJoin.ROW_IN or self.wps[k - 1].kind ~= "row" then
            return j2, pose, room
        end
        local k2, pose2, room2 = baseFit(self, k, imposed)
        if k2 ~= k or room2 == nil or room2 < ADHeaderPlanJoin.APPROACH_MIN then
            return j2, pose, room
        end
        log("%s : barre montée : début du rang au point %d sans ligne d'approche (%.0f m) : rang rejoint au point %d (%.0f m plus loin), puis recul jusqu'à son début",
            nameOf(self.vehicle), j - 1, room, k - 1, shift)
        self.entryBackFrom = j
        return k2, pose2, room2
    end
end
