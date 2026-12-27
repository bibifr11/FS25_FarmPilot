-- [morceau] RootTurn : demi-tour de l'arracheuse. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log, yPsi = fpp.F, fpp.T, fpp.log, fpp.yPsi -- [morceau]

-- [FP-DEBUT arracheuse-demi-tour-equerre]
-- Arracheuse (machine longue, arracheur loin devant) : demi-tour de bout de ligne dans la fourrière, comme à la main :
-- 1) sortie du rang, avance braquée à fond jusqu'à être alignée le long du bord (cap ~90° du rang) ;
-- 2) avance ou recul droit le long du bord jusqu'au point d'où le recul braqué finit dans l'axe du rang suivant ;
-- 3) recul braqué (rayon recalculé à chaque image) jusqu'à être droite dans l'axe du rang suivant ;
-- 4) si l'arracheur a passé le début du rang : recul droit dans l'axe ;
-- 5) outil baissé machine droite, entrée tout droit ; le suivi du rang reprend la main une fois dans le rang.
-- La fourrière de l'arracheuse a 6 tours (FPPlanPreview.ROOT_HEADLANDS) : la machine sans l'arracheur tient droite
-- dedans. Tout est choisi sur place (machine à l'arrêt au bout du rang) en simulant la machine : machine entière sur le
-- champ et jamais sur la culture pas encore arrachée (sauf le rang où elle entre). Si les essais habituels ne tiennent
-- pas : essais larges (droite avant ou arrière d'abord, virage d'un côté ou de l'autre, caps et rayons variés), puis
-- demi-tour en deux temps (arrêt avant l'obstacle connu ou le bord, suite recalculée là). Obstacle fixe vu par le
-- capteur avant ou arrière pendant le demi-tour (obstacleRecalc) : zone posée au point touché, suite recalculée depuis
-- où elle est (E_REPLAN_MAX fois au plus). Sans solution : demi-tour du catalogue depuis où elle est. Tant qu'elle
-- n'est pas droite et avancée dans son rang : aucune benne (fpRootTurn).
T.KT_ON = true
T.E_T1 = { 90, 100, 80, 110 } -- degrés essayés pour le 1er virage, côté du rang suivant (90 = le long du bord)
T.E_MARGIN = 0.5             -- m : marge du calcul autour de la machine (bord du champ, obstacles)
T.E_MARGIN_LATE = 0.25       -- m : marge du recalcul après le virage (pose et rayon réels connus)
T.E_REPLAN_MAX = 5           -- recalculs du demi-tour après un obstacle fixe, au plus
T.E_HIT_PUSH = 0.5           -- m : centre de la zone du point touché, poussé derrière ce point
T.E_HIT_R = 1.0              -- m : rayon de cette zone (de 0,5 m devant le point touché à 1,5 m derrière)
T.E_REPLAN_PSI_MIN = 3       -- ° : machine presque dans l'axe : pas de recalcul ici (catalogue)
T.E_REPLAN_CAP = { 120, 105, 90, 75, 60, 45, 35, 25 } -- ° de l'axe visés au bout du virage avant recalculé
T.E_REPLAN_RHO = { 1.05, 1.3, 1.75 } -- rayon du recul braqué recalculé / rayon mini
T.E_BROAD_FWDK = { 1 }       -- rayon du virage avant des essais larges / rayon mini
T.E_BROAD_ADD = { 0, 2, 4.5 } -- m ajoutés à l'avance calculée, essais larges
T.Y_REAR = 7                 -- m au moins : arrière de la machine derrière le point de conduite
T.Y_AXLE_BACK = 1.5          -- m : essieu arrière à 1,5 m en avant de l'arrière de la machine
T.Y_ROW_MARGIN = 0.6         -- m : rang où il entre = largeur de travail / 2 + ça (culture permise dedans)
T.KT_LAT_MAX = 15            -- m : rang suivant plus loin que ça sur le côté : pas de demi-tour dans la fourrière

-- [FP-DEBUT arracheuse-coupe-reelle]
-- m entre le point suivi de l'outil (ox, oz : milieu des repères) et la coupe (repères avant), dans l'axe ; 0 si illisible
function T:rootCutAhead(ox, oz, hx, hz)
    local tool = self.io.mainTool
    if tool == nil or tool.getAIMarkers == nil or getWorldTranslation == nil then
        return 0
    end
    local ok, l, r = pcall(tool.getAIMarkers, tool)
    if not ok or l == nil or r == nil then
        return 0
    end
    local lx, _, lz = getWorldTranslation(l)
    local rx, _, rz = getWorldTranslation(r)
    return F.clamp(((lx + rx) / 2 - ox) * hx + ((lz + rz) / 2 - oz) * hz, 0, 8)
end
-- [FP-FIN arracheuse-coupe-reelle]

-- demi-tour dans la fourrière vers le rang qui commence au point L, machine en (px, pz), cap (hx, hz) : mesures de la
-- machine, début et axe du rang, obstacles, réglages, bord de la culture
function T:rootKMake(L, w, dx, dz, px, pz, hx, hz, ox, oz, fm, side)
    local v = self.vehicle
    local size = v ~= nil and v.size or nil
    local rear, half = T.Y_REAR, T.Y_HALF
    -- [FP-DEBUT arracheuse-coupe-reelle] le point suivi de l'outil est le milieu des repères (coupe et ramasseuse) : la
    -- coupe est plus en avant (2,75 m, Varitron). Elle compte pour le début du rang (recul, baisse) et l'avant de la machine
    local fk = fm + self:rootCutAhead(ox, oz, hx, hz)
    local front = fk
    if size ~= nil then
        local len = tonumber(size.length) or 0
        if v.rootNode ~= nil and getWorldTranslation ~= nil and tonumber(size.lengthOffset) ~= nil then
            -- gabarit de la fiche, centré sur le nœud racine (1,5 m devant le point de conduite, Varitron)
            local rx, _, rz = getWorldTranslation(v.rootNode)
            front = math.max(front, len / 2 + size.lengthOffset + (rx - px) * hx + (rz - pz) * hz)
        end
        rear = math.max(rear, len - front)
        half = math.max(half, (tonumber(size.width) or 0) / 2)
    end
    -- [FP-FIN arracheuse-coupe-reelle]
    -- milieu de la zone de travail : entre les repères avant (arracheur) et le repère arrière
    local back = 0
    local tool = self.io.mainTool
    if tool ~= nil and tool.getAIMarkers ~= nil and getWorldTranslation ~= nil then
        local okM, _, _, mb = pcall(tool.getAIMarkers, tool)
        if okM and mb ~= nil then
            local bx, _, bz = getWorldTranslation(mb)
            back = math.max(0, math.min(fm, (ox - bx) * hx + (oz - bz) * hz))
        end
    end
    local fc = math.max(1, fm - back / 2)
    local width = tonumber(self.geo.width) or 3
    local R = self.ktR or (v ~= nil and v.fpKtR) or tonumber(self.geo.profile ~= nil and self.geo.profile.turnRadius) or 6.2
    if self.toolCmd == "down" then
        self:toolUp("demi-tour dans la fourrière", self.idx)
    end
    local Y = { L = L, side = side, fm = fm, fk = fk, front = front, fc = fc, rear = rear, half = half, R = R, rearAxle = math.max(1, rear - T.Y_AXLE_BACK),
        zones = self.obstacleZones, sx = w.x, sy = -w.z, ux = dx, uy = -dz,
        row = w.row, ci = 0, rowHalf = width / 2 + T.Y_ROW_MARGIN }
    Y.cx, Y.cy, Y.cux, Y.cuy = px, -pz, hx, -hz -- couloir du rang qu'elle vient de finir
    self:radarTurnZones(Y, true) -- [FP arracheuse-demi-tour-radar]
    self:rootTurnModes(Y) -- [FP arracheuse-demi-tour-fourriere]
    self:rootCropStart(Y, width) -- [FP arracheuse-demi-tour-bord-biais]
    -- début du rang suivant plus loin que le bout de celui-ci (bord en biais) : de combien, et à quelle distance de côté
    Y.dEnd = math.max(0, (Y.sx - Y.cx) * Y.cux + (Y.sy - Y.cy) * Y.cuy - fm)
    Y.latN = -(Y.sx - Y.cx) * Y.cuy + (Y.sy - Y.cy) * Y.cux
    -- [FP arracheuse-coupe-reelle] coupe déjà au-dessus du bord au départ : le bord du champ compte pour le milieu des
    -- repères, comme avant ; obstacles : toujours la machine entière
    local io = self.io
    if io.onField ~= nil then
        local lx, lz = F.left(hx, hz)
        local d = Y.front + T.E_MARGIN
        for _, q in ipairs({ -Y.half - T.E_MARGIN, Y.half + T.E_MARGIN }) do
            if not io:onField(px + hx * d + lx * q, pz + hz * d + lz * q) then
                Y.fieldFront = Y.fm
            end
        end
    end
    return Y
end

function T:rootKTurn(L)
    if not T.KT_ON or self.opts == nil or self.opts.vineRows ~= nil or self.geo == nil or self.geo.trailed then
        return false
    end
    if ADFieldWorkMode == nil or ADFieldWorkMode.isRootHarvester == nil or not ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        return false
    end
    local w = self.wps[L]
    if w == nil then
        return false
    end
    local dx, dz = F.moveDir(self.wps, L)
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    if hx * dx + hz * dz > -0.8 then
        log("%s : demi-tour dans la fourrière : rang %s pas en sens inverse (%.0f°), demi-tour du catalogue", self:name(), tostring(w.row),
            math.deg(math.acos(F.clamp(hx * dx + hz * dz, -1, 1))))
        return false
    end
    local lx, lz = F.left(hx, hz)
    local lat = (w.x - px) * lx + (w.z - pz) * lz
    if math.abs(lat) < 0.5 or math.abs(lat) > T.KT_LAT_MAX then
        log("%s : demi-tour dans la fourrière : rang %s à %.1f m de côté, demi-tour du catalogue", self:name(), tostring(w.row), lat)
        return false
    end
    local side = lat > 0 and 1 or -1
    local fm = (ox - px) * hx + (oz - pz) * hz -- arracheur devant le point de conduite (m)
    if fm < 1 then
        log("%s : demi-tour dans la fourrière : arracheur pas devant (%.1f m), demi-tour du catalogue", self:name(), fm)
        return false
    end
    local Y = self:rootKMake(L, w, dx, dz, px, pz, hx, hz, ox, oz, fm, side)
    Y.cands = {}
    for _, k in ipairs(T.E_FWD_K) do
        for _, add in ipairs(T.E_PRE_ADD) do
            for _, t1 in ipairs(T.E_T1) do
                Y.cands[#Y.cands + 1] = { t1 = t1, add = add, side = side, fwdK = k }
            end
        end
    end
    self.leg = nil
    self.queue = {}
    Y.cands0 = Y.cands -- [FP arracheuse-demi-tour-fourriere] essais habituels, repris en Moyen basculé Off
    local steps = { { "eplan", false }, { "efwd", false }, { "estr", false }, { "erev", true }, { "eback", true }, { "ein", false } }
    for _, st in ipairs(steps) do
        local leg = self:virtualLeg({ { x = px, z = pz }, { x = px + hx, z = pz + hz } }, st[2], "tractor", "demi-tour",
            st[2] and F.REVERSE_SPEED or F.TURN_SPEED, true)
        leg.hand = { kind = st[1], y = Y, L = L, side = side, dx = dx, dz = dz }
        leg.detourL = L
        self:queueLeg(leg)
    end
    self.joinIdx = math.min(L + 1, #self.wps)
    self.idx = self.joinIdx
    self.forceLower = nil -- baisse faite par le demi-tour, machine droite au début du rang
    self.fpRootTurn = true -- aucune benne tant qu'elle n'est pas droite et avancée dans son rang
    self:rootTurnTrace(nil) -- [FP arracheuse-demi-tour-radar] trace du demi-tour (début)
    log("%s : demi-tour dans la fourrière vers le rang %s (%s, %.1f m de côté, coupe %.1f m devant, milieu des repères %.1f m devant, point conduit sur l'axe %.1f m devant, avant de la machine %.1f m, arrière %.1f m, demi-largeur %.1f m, rayon %.1f m)",
        self:name(), tostring(w.row), side > 0 and "à gauche" or "à droite", math.abs(lat), Y.fk, fm, Y.fc, Y.front, Y.rear, Y.half, Y.R)
    self:setState("manoeuvre")
    return true
end

-- demi-tour abandonné : demi-tour du catalogue depuis où il est (baisse au début du rang par le plan)
function T:kTurnAbort(h, why)
    -- [FP arracheuse-fin-rang-ramasseuse] pas la place après l'avance de fin de rang : recul et nouvel essai
    local fb = h ~= nil and h.kind == "eplan" and h.y ~= nil and h.y.finishBack or nil
    if fb ~= nil then
        h.y.finishBack = nil
        self:rootFinishBack(fb.len, fb.obs, why)
        return
    end
    log("%s : demi-tour dans la fourrière arrêté (%s) : demi-tour recalculé depuis où il est", self:name(), why)
    if h.y ~= nil and h.y.here and self.kHere ~= nil then -- [FP arracheuse-demi-tour-depuis-ici] pas refait d'ici
        self.kHere.fx, self.kHere.fz = self.io:tractorPose()
        self.kHere.ft = self.io:now()
    end
    self:rootTurnTrace("bloqué", h) -- [FP arracheuse-demi-tour-radar]
    self.leg = nil
    self.queue = {}
    self.fpRootTurn = nil
    local L = h.L
    self.forceLower = (self.an.down[L] and not self.an.lowerAt[L]) and L or nil
    if not self:catalogDetour(L) then
        self:startJoin(math.min(L + 1, #self.wps), self.obstacleZones, "après le demi-tour dans la fourrière")
    end
end

-- essais larges depuis la pose où elle est (cap psi par rapport à l'axe du rang suivant) : droite avant ou arrière,
-- virage avant éventuel d'un côté ou de l'autre jusqu'à un cap le long du bord, droite, recul braqué jusqu'à l'axe ;
-- plusieurs rayons au virage et au recul. Sert après un obstacle et quand les essais habituels ne tiennent pas
local function yBroadCands(Y, psi, list)
    local cands = {}
    -- depuis la pose où elle est : droite avant ou arrière, virage avant éventuel jusqu'à un cap le long du bord,
    -- droite, recul braqué jusqu'à l'axe ; plusieurs rayons au virage et au recul
    local pres = list or { 0, -2, -4, -6, 2, 4 }
    local adds = { 0 }
    if psi > math.rad(135) then
        table.insert(pres, 1, false) -- avance calculée (arracheur juste avant le rang), plus un peu
        adds = T.E_BROAD_ADD
    end
    for _, pre in ipairs(pres) do
      for _, add in ipairs(pre == false and adds or { 0 }) do
        -- virage avant du côté du rang suivant (cap ramené vers l'axe) ou de l'autre côté (cap écarté de l'axe, pour
        -- reprendre le recul braqué ailleurs)
        local t1s = { { 0, Y.side } }
        for _, tgt in ipairs(T.E_REPLAN_CAP) do
            local t1 = math.floor(math.deg(psi) - tgt + 0.5)
            if t1 >= 5 then
                t1s[#t1s + 1] = { t1, Y.side }
            elseif psi <= math.rad(135) and -t1 >= 5 then
                t1s[#t1s + 1] = { -t1, -Y.side }
            end
        end
        for _, ts in ipairs(t1s) do
            local t1 = ts[1]
            for _, k in ipairs(t1 > 0 and T.E_BROAD_FWDK or { 1 }) do
                for _, rk in ipairs(T.E_REPLAN_RHO) do
                    if not (pre == false and t1 == 0) then
                        cands[#cands + 1] = { t1 = t1, add = add, side = ts[2], fwdK = k, pre = pre or nil, rhoK = rk, mg = T.E_MARGIN_LATE }
                    end
                end
            end
        end
        -- machine encore face au bout du rang : virage de l'autre côté aussi (côté déjà arraché)
        if psi > math.rad(135) then
            for _, t1 in ipairs(T.E_T1) do
                for _, k in ipairs(T.E_BROAD_FWDK) do
                    for _, rk in ipairs(T.E_REPLAN_RHO) do
                        cands[#cands + 1] = { t1 = t1, add = add, side = -Y.side, fwdK = k, pre = pre or nil, rhoK = rk, mg = T.E_MARGIN_LATE }
                    end
                end
            end
        end
      end
    end
    return cands
end

-- [FP-DEBUT arracheuse-attend-engin]
-- Demi-tour de l'arracheuse impossible seulement à cause d'un engin (sa benne qui finit de se remplir à côté d'elle) :
-- elle attend au bout du rang qu'il s'éloigne et refait le calcul, au lieu d'un demi-tour de secours à l'étroit
T.EW_TRY = 1000      -- ms entre deux calculs pendant l'attente
T.EW_ASK = 10000     -- ms engin immobile (vidage fini) : on lui demande de libérer le passage
T.EW_STILL = 30000   -- ms engin immobile (vidage fini) : attente finie, suite habituelle
T.EW_MAX = 120000    -- ms d'attente en tout, au plus
T.EW_MOVED = 0.5     -- m : engin qui a bougé

local function firstEngin(Y)
    for _, z in ipairs(Y.rz or {}) do -- triés du plus proche
        if z.kind == "engin" then
            return z
        end
    end
    return nil
end

-- fin d'une série d'essais : true si elle est reprise autrement (à blanc sans les engins, ou après l'attente)
function T:rootEnginWait(Y)
    local w, now = Y.ew, self.io:now()
    if w == nil then
        if Y.plan ~= nil then
            return false
        end
        local z, seen = firstEngin(Y), false
        for k in pairs(Y.why or {}) do
            seen = seen or string.find(k, "obstacle", 1, true) ~= nil
        end
        if z == nil or not seen then
            return false
        end
        Y.ew = { step = "sans", why = Y.why, name = tostring(z.name or "?"), t0 = now }
        Y.noEngin, Y.ci, Y.why = true, 0, {}
        return true
    end
    if w.step == "sans" then
        Y.noEngin = nil
        if Y.plan == nil then
            w.step = "non" -- pas la place même sans l'engin : suite habituelle
            Y.why = w.why
            return false
        end
        w.step, w.hold, w.still, w.nextAt = "attente", true, now, now + T.EW_TRY
        Y.plan, Y.firstOk, Y.ci, Y.why = nil, nil, 0, {}
        log("%s : demi-tour dans la fourrière : %s sur le passage, le demi-tour tient sans lui : attend qu'il s'éloigne", self:name(), w.name)
        return true
    end
    if w.step == "attente" then
        if Y.plan ~= nil then
            log("%s : demi-tour dans la fourrière : passage libre après %.0f s d'attente", self:name(), (now - w.t0) / 1000)
            w.step = "fini"
            return false
        end
        w.hold, w.nextAt = true, now + T.EW_TRY
        return true
    end
    return false
end

-- attente : true tant que le calcul n'est pas à refaire
function T:rootEnginHold(Y)
    local w, io = Y.ew, self.io
    local now = io:now()
    self:radarTurnZones(Y, false)
    self:noteWait("attend que " .. w.name .. " s'éloigne pour faire son demi-tour")
    local z = firstEngin(Y)
    if z ~= nil then
        w.name = tostring(z.name or w.name)
        if w.x == nil or math.sqrt((z.x - w.x) ^ 2 + (z.z - w.z) ^ 2) > T.EW_MOVED then
            w.x, w.z, w.still = z.x, z.z, now
        end
    end
    if io.isDischarging ~= nil then
        local okD, d = pcall(io.isDischarging, io)
        if okD and d == true then
            w.still = now -- elle se vide encore dedans
        end
    end
    if not w.asked and now - w.still >= T.EW_ASK then
        w.asked = true
        log("%s : demi-tour dans la fourrière : %s immobile depuis %.0f s : on lui demande de libérer le passage", self:name(), w.name, (now - w.still) / 1000)
        if FieldWorkTaskMakeWay ~= nil and FieldWorkTaskMakeWay.clearWay ~= nil then
            pcall(FieldWorkTaskMakeWay.clearWay, self)
        end
    end
    if now - w.still >= T.EW_STILL or now - w.t0 >= T.EW_MAX then
        log("%s : demi-tour dans la fourrière : %s toujours là après %.0f s : demi-tour cherché autour de lui", self:name(), w.name, (now - w.t0) / 1000)
        w.step, w.hold = "non", nil
        Y.ci, Y.plan, Y.firstOk, Y.why = 0, nil, nil, {}
        return false
    end
    if z ~= nil and now < w.nextAt then
        return true
    end
    w.hold = nil
    Y.ci, Y.plan, Y.firstOk, Y.why = 0, nil, nil, {}
    return false
end
-- [FP-FIN arracheuse-attend-engin]

-- [FP-DEBUT arracheuse-demi-tour-depuis-ici]
-- Arracheuse mal placée après un demi-tour raté (garde-fou, recul fini de travers, chemin arrêté au bord du champ) :
-- demi-tour avec recul calculé depuis où elle est, quel que soit son cap. Avant : chemin en marche avant seulement,
-- qui faisait le tour par le bord du champ, arrêté au même endroit et recalculé pareil sans fin
T.KH_ON = true
T.KH_ALONG = 40       -- m : début du rang plus loin que ça dans l'axe : chemin habituel
T.KH_PRE = { 0, -3, -6, -9, -12, 3, 6, 9 } -- m : avances (+) et reculs (-) droits essayés d'abord
T.KH_BOTH = math.rad(60) -- cap à moins de ça de l'axe : virage essayé des deux côtés
T.KH_STRAIGHT = math.rad(10) -- déjà devant le rang à ça de l'axe...
T.KH_STRAIGHT_LAT = 0.5 -- m : ... et à ça de côté : pas de manœuvre
T.KH_SAME = 2         -- m : pas refait depuis la même place après un échec...
T.KH_AGAIN = 20000    -- ms : ... avant ce temps
T.KH_MAX = 6          -- reprises au plus pour un même rang
T.KH_WHY = { ["garde-fou"] = true, ["nouvel essai"] = true, ["après le demi-tour dans la fourrière"] = true,
    ["après la manœuvre invalide"] = true, ["contournement de l'obstacle"] = true }

function T:isRootTurner()
    return T.KT_ON and self.opts ~= nil and self.opts.vineRows == nil and self.geo ~= nil and not self.geo.trailed
        and ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil and ADFieldWorkMode.isRootHarvester(self.vehicle, false)
end

function T:rootKHere(L, why)
    if not T.KH_ON or L == nil or not self:isRootTurner() then
        return false
    end
    local w = self.wps[L]
    if w == nil or w.kind ~= "row" or not self.an.down[L] or (L > 1 and self.an.down[L - 1]) then
        return false -- pas un début de rang
    end
    local now = self.io:now()
    local px, pz, hx, hz = self.io:tractorPose()
    local kh = self.kHere
    if kh == nil or kh.L ~= L then
        kh = { L = L, n = 0 }
        self.kHere = kh
    end
    if kh.fx ~= nil and now - kh.ft < T.KH_AGAIN and math.sqrt((px - kh.fx) ^ 2 + (pz - kh.fz) ^ 2) < T.KH_SAME then
        return false
    end
    if kh.n >= T.KH_MAX then
        if not kh.logged then
            kh.logged = true
            log("%s : demi-tour depuis ici vers le rang %s : déjà %d reprises, chemin habituel", self:name(), tostring(w.row), kh.n)
        end
        return false
    end
    local dx, dz = F.moveDir(self.wps, L)
    local ox, oz = self.io:toolPose()
    local fm = (ox - px) * hx + (oz - pz) * hz
    local lx, lz = F.left(dx, dz)
    local lat, along = (px - w.x) * lx + (pz - w.z) * lz, (px - w.x) * dx + (pz - w.z) * dz
    if fm < 1 or math.abs(lat) > T.KT_LAT_MAX or math.abs(along) > T.KH_ALONG then
        log("%s : demi-tour depuis ici (%s) : rang %s à %.1f m de côté et %.1f m dans l'axe : chemin habituel", self:name(), why, tostring(w.row), lat, -along)
        return false
    end
    -- virage qui ramène le cap sur l'axe : à droite si elle regarde à gauche de l'axe
    local turn = F.wrap(F.heading(hx, hz) - F.heading(dx, dz))
    if math.abs(turn) < T.KH_STRAIGHT and math.abs(lat) < T.KH_STRAIGHT_LAT and along + fm < 0 then
        return false -- déjà devant son rang, droite : elle avance dedans par le chemin habituel
    end
    kh.n = kh.n + 1
    if self.toolCmd == "down" then
        self:toolUp("demi-tour depuis ici", self.idx)
    end
    local side = turn > 0 and -1 or 1
    local Y = self:rootKMake(L, w, dx, dz, px, pz, hx, hz, ox, oz, fm, side)
    Y.here, Y.replans = true, 0
    local psi = math.abs(turn)
    Y.cands = yBroadCands(Y, psi, T.KH_PRE)
    if psi < T.KH_BOTH then
        Y.side = -side
        for _, c in ipairs(yBroadCands(Y, psi, T.KH_PRE)) do
            if c.t1 > 0 then
                Y.cands[#Y.cands + 1] = c
            end
        end
        Y.side = side
    end
    self.obs = nil
    self:resetDriving()
    self.joinIdx = math.min(L + 1, #self.wps)
    self.idx = self.joinIdx
    self.forceLower = nil
    self.fpRootTurn = true -- aucune benne tant qu'elle n'est pas droite et avancée dans son rang
    self:rootTurnTrace(nil)
    log("%s : demi-tour avec recul depuis ici vers le rang %s (%s) : machine à %.0f° de l'axe, %.1f m de côté, %.1f m avant le début du rang, coupe %.1f m devant (%d essais, reprise %d)",
        self:name(), tostring(w.row), why, math.deg(psi), lat, -along, Y.fk, #Y.cands, kh.n)
    self:rootKRequeue({ L = L, side = side, dx = dx, dz = dz }, Y)
    return true
end

-- chemin en marche avant vers le début d'un rang (startJoin, point visé j) : demi-tour avec recul depuis ici d'abord
function T:rootKHereJoin(j, why)
    if j == nil or not T.KH_WHY[why or ""] then
        return false
    end
    return self:rootKHere(j - 1, why)
end

-- chemin qui sort du champ et de sa bordure : « limité au champ » sur Off, l'arracheuse continue ; sur Moyen, arrêtée
-- une fois, elle continue ensuite (obstacles toujours regardés) ; Strict : toujours arrêtée
function T:rootPathFree(why)
    if not self:isRootTurner() then
        return false
    end
    local m = T.rootFieldSetting(self.vehicle)
    if m == "strict" then
        return false
    end
    local key = self.joinIdx or self.idx
    if m == true and self.pathLeft ~= key then
        self.pathLeft = key
        return false
    end
    log("%s : %s pendant le chemin : limité au champ %s, elle continue", self:name(), why, m == false and "Off" or "Moyen (déjà arrêtée une fois)")
    return true
end
-- [FP-FIN arracheuse-demi-tour-depuis-ici]

-- obstacle fixe pendant ce demi-tour (FieldWorkTaskObstacle.lua, obstacleRecalc) : l'obstacle devient une zone
-- interdite et le demi-tour est recalculé depuis où la machine est (au plus E_REPLAN_MAX fois par demi-tour)
function T:rootKReplan(ob)
    local leg = self.leg
    local h = leg ~= nil and leg.hand or nil
    if h == nil or h.y == nil or ob == nil or ob.o == nil then
        return false
    end
    local Y = h.y
    Y.replans = (Y.replans or 0) + 1
    if Y.replans > T.E_REPLAN_MAX then
        log("%s : demi-tour dans la fourrière : obstacle encore, %d recalculs déjà faits : demi-tour du catalogue", self:name(), T.E_REPLAN_MAX)
        self.fpRootTurn = nil
        return false
    end
    local zf = self:addObstacleZone(ob.o)
    Y.zones = self.obstacleZones
    self:radarTurnZones(Y, true) -- [FP arracheuse-demi-tour-radar]
    local px, pz, hx, hz = self.io:tractorPose()
    local s = { x = px, y = -pz, th = F.heading(hx, hz) }
    -- zone du demi-tour : au point touché, poussée à l'opposé du bout de la machine qui l'a vu (l'objet est derrière
    -- ce point) ; la zone du champ (rayon + marge, centrée sur le point touché) reste pour les autres calculs
    Y.hz, Y.skip = Y.hz or {}, Y.skip or {}
    if zf ~= nil then
        Y.skip[zf] = true
    end
    local endD = leg.reverse and -Y.rear or (Y.front or Y.fm)
    local ex, ez = px + hx * endD, pz + hz * endD
    local dx, dz = ob.o.x - ex, ob.o.z - ez
    local dl = math.sqrt(dx * dx + dz * dz)
    if dl < 0.05 then
        dx, dz, dl = (leg.reverse and -hx or hx), (leg.reverse and -hz or hz), 1
    end
    if (ob.o.r or 0) > T.E_HIT_R then
        -- capteur sans position (point supposé à quelques mètres) : zone du bout de la machine à ce point
        Y.hz[#Y.hz + 1] = { x = ob.o.x, z = ob.o.z, radius = math.max(T.E_HIT_R, dl) }
    else
        Y.hz[#Y.hz + 1] = { x = ob.o.x + dx / dl * T.E_HIT_PUSH, z = ob.o.z + dz / dl * T.E_HIT_PUSH, radius = T.E_HIT_R }
    end
    local psi = math.abs(yPsi(Y, s))
    Y.cands = {}
    if psi <= math.rad(T.E_REPLAN_PSI_MIN) then
        log("%s : demi-tour dans la fourrière : obstacle avec la machine presque dans l'axe : demi-tour du catalogue", self:name())
        self.fpRootTurn = nil
        return false
    end
    Y.cands = yBroadCands(Y, psi)
    log("%s : obstacle fixe en (%.1f, %.1f) pendant le demi-tour dans la fourrière (%s, machine à %.0f° de l'axe) : demi-tour recalculé depuis ici, l'obstacle évité (%d essais)",
        self:name(), ob.o.x, ob.o.z, tostring(h.kind), math.deg(psi), #Y.cands)
    self.obs = nil
    self:rootKRequeue(h, Y)
    return true
end

-- demi-tour recalculé depuis la pose où elle est (Y.cands déjà posés) : tous les tronçons remis en file
function T:rootKRequeue(h, Y)
    local px, pz, hx, hz = self.io:tractorPose()
    Y.ci, Y.plan, Y.start, Y.tight, Y.firstOk = 0, nil, nil, nil, nil
    Y.ew, Y.noEngin = nil, nil -- [FP arracheuse-attend-engin]
    Y.candsR = Y.cands -- [FP arracheuse-demi-tour-fourriere] essais du recalcul, repris en Moyen basculé Off
    self.leg = nil
    self.queue = {}
    local steps = { { "eplan", false }, { "efwd", false }, { "estr", false }, { "erev", true }, { "eback", true }, { "ein", false } }
    for _, st in ipairs(steps) do
        local l = self:virtualLeg({ { x = px, z = pz }, { x = px + hx, z = pz + hz } }, st[2], "tractor", "demi-tour",
            st[2] and F.REVERSE_SPEED or F.TURN_SPEED, true)
        l.hand = { kind = st[1], y = Y, L = h.L, side = h.side, dx = h.dx, dz = h.dz }
        l.detourL = h.L
        self:queueLeg(l)
    end
    self:setState("manoeuvre")
end

-- en route, la suite ne tient plus (bord, culture, obstacle connu, rayon réel) : suite recalculée depuis où elle est
-- (essais larges, E_REPLAN_MAX fois au plus avec les obstacles), sinon demi-tour du catalogue
function T:kTurnRetry(h, why)
    local Y = h.y
    local px, pz, hx, hz = self.io:tractorPose()
    local psi = math.abs(yPsi(Y, { x = px, y = -pz, th = F.heading(hx, hz) }))
    if (Y.replans or 0) < T.E_REPLAN_MAX and psi > math.rad(T.E_REPLAN_PSI_MIN) then
        Y.replans = (Y.replans or 0) + 1
        Y.cands = yBroadCands(Y, psi)
        log("%s : demi-tour dans la fourrière, %s : suite recalculée depuis ici (machine à %.0f° de l'axe, %d essais)", self:name(), why,
            math.deg(psi), #Y.cands)
        self:rootKRequeue(h, Y)
        return
    end
    self:kTurnAbort(h, why)
end
fpp.yBroadCands = yBroadCands -- [morceau]
