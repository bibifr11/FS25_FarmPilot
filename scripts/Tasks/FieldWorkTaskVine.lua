-- [morceau] Vine : conduite dans la vigne. Suite de FieldWorkTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTask = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTask -- [morceau]
local F, log = fpp.F, fpp.log -- [morceau]
local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt -- [morceau]

-- (01/12) vigne, outil porté : le tracteur suit la ligne de l'outil décalée de son côté (-gx), visée devant le
-- tracteur ; renvoie la part de braquage
FieldWorkTask.VINE_FOLLOW_LOG_MS = 1000
FieldWorkTask.VINE_SLOPE_MAX = 0.3     -- m : vigne, décalage du tracteur au plus pour le dévers (capteur GM:vineSlopeShift)
FieldWorkTask.VINE_SLOPE_SMOOTH = 0.05 -- part de la nouvelle mesure à chaque image (lissage)
FieldWorkTask.VINE_SENSOR_MS = 200     -- ms : capteurs de rang relus
FieldWorkTask.VINE_SENSOR_JUMP = 0.5    -- m : mesure outil -> rang plus loin que ça de la référence = autre rang, écartée
FieldWorkTask.VINE_FLAT_ROLL = 1.0     -- degrés : dévers sous lequel la distance outil -> rang sert de référence
function FieldWorkTask:steerVineTractor(leg, kmh, px, pz, hx, hz, ox, oz, ux, uz, e)
    local g = self.geo
    local st = F.Ref.project(leg.ref, px, pz, leg.vsHint, F.WINDOW)
    leg.vsHint = st
    local look = F.clamp(abs(kmh) / 3.6 * F.LOOK_TIME, F.LOOK_MIN, F.LOOK_MAX)
    local sT = st + look
    local lx0, lz0 = F.Ref.point(leg.ref, sT)
    local tdx, tdz = F.Ref.tangent(leg.ref, sT, 1.5)
    local lx, lz = F.left(tdx, tdz)
    local gx = g.gx or 0
    -- [FP-DEBUT Vigne-devers 1.5.8.5]
    -- (2/12 22h02, 1.5.8.1, prétailleuse en dévers bas à gauche : outil légèrement décalé du rang ; bas à droite : bon)
    -- capteurs du tracteur, tous les outils de vigne portés, outil baissé :
    -- - dévers (GM:vineSlopeShift) : l'outil penche avec le tracteur et part de côté de hauteur x inclinaison ;
    -- - rangs (GM:vineSensors) : distance aux pieds de vigne à gauche et à droite du tracteur, et depuis l'outil de
    --   son côté, à sa hauteur de travail. La distance outil -> rang vue à plat (dévers < VINE_FLAT_ROLL) sert de
    --   référence ; ensuite l'écart à cette référence dit de combien l'outil s'est écarté (capteur prioritaire),
    --   sans référence ni pied vu : calcul du dévers seul.
    -- Le tracteur se décale d'autant de l'autre côté (VINE_SLOPE_MAX au plus, lissé) pour garder l'outil sur sa ligne.
    local corr = 0
    if self.toolCmd == "down" and self.io.vineSlopeShift ~= nil then
        local shift, roll, h = self.io:vineSlopeShift()
        if shift ~= nil and self.io.vineSensors ~= nil then
            local side = gx < 0 and -1 or 1 -- outil à droite de la ligne du tracteur si gx < 0
            local now = self.io.now ~= nil and self.io:now() or 0
            local fresh = now - (leg.sensAt or -1e9) >= FieldWorkTask.VINE_SENSOR_MS -- rayons toutes les VINE_SENSOR_MS (petits PC)
            if fresh then
                leg.sensAt = now
                leg.sensL, leg.sensR, leg.sensT = self.io:vineSensors(side)
            end
            -- distance mesurée = référence + side x décalage déjà donné au tracteur - side x écart de l'outil : on retire
            -- le décalage déjà donné (sinon la correction s'annule d'elle-même)
            local dT = leg.sensT
            local done = leg.slopeCorr or 0
            -- pied manquant : les rayons de l'outil touchent le rang suivant (un écartement plus loin) : mesure écartée,
            -- calcul du dévers à la place
            local ref0 = leg.sensRef or self.vineSensRef
            if dT ~= nil and ref0 ~= nil and abs(dT - side * done - ref0) > FieldWorkTask.VINE_SENSOR_JUMP then
                dT = nil
            end
            if fresh and dT ~= nil and abs(roll or 0) < FieldWorkTask.VINE_FLAT_ROLL then
                local sample = dT - side * done
                leg.sensRef = leg.sensRef == nil and sample or leg.sensRef + (sample - leg.sensRef) * FieldWorkTask.VINE_SLOPE_SMOOTH
                self.vineSensRef = leg.sensRef -- gardée d'un rang à l'autre
            end
            local ref = leg.sensRef or self.vineSensRef
            if dT ~= nil and ref ~= nil then
                shift = (ref - dT) * side + done -- outil plus loin de son rang que la référence : il est parti de l'autre côté
                leg.sensUsed = true
            else
                leg.sensUsed = false
            end
        end
        if shift ~= nil then
            shift = F.clamp(shift, -FieldWorkTask.VINE_SLOPE_MAX, FieldWorkTask.VINE_SLOPE_MAX)
            leg.slopeCorr = (leg.slopeCorr or 0) + (shift - (leg.slopeCorr or 0)) * FieldWorkTask.VINE_SLOPE_SMOOTH
            leg.slopeRoll, leg.slopeH = roll, h
            corr = leg.slopeCorr
        end
    end
    local tx, tz = lx0 - lx * (gx + corr), lz0 - lz * (gx + corr)
    -- [FP-FIN Vigne-devers 1.5.8.5]
    local frac = F.steerForward(px, pz, hx, hz, tx, tz, g.wheelBase, g.maxSteer)
    if not leg.vineLogged then
        leg.vineLogged = true
        log("%s : vigne : le tracteur suit la ligne (outil porté derrière dans son axe)", self:name())
    end
    local io = self.io
    local now = io.now ~= nil and io:now() or 0
    if self.toolCmd == "down" and now - (leg.followLogAt or -1e9) >= FieldWorkTask.VINE_FOLLOW_LOG_MS then
        leg.followLogAt = now
        local sx, sz = F.Ref.point(leg.ref, st)
        local cx, cz = F.Ref.tangent(leg.ref, st, 1.5)
        local clx, clz = F.left(cx, cz)
        log("%s : suivi tracteur (vigne) point %d : écart tracteur %.2f m, écart outil %.2f m, %.1f km/h, cap tracteur %.0f°, visée %.1f m, dévers %.1f° (outil à %.1f m), capteurs rang gauche %s droite %s outil %s (réf %s, %s) : tracteur décalé de %.2f m",
            self:name(), self.idx or 0, (px - sx) * clx + (pz - sz) * clz + gx, e or 0, kmh, math.deg(F.angle(cx, cz, hx, hz)), look,
            leg.slopeRoll or 0, leg.slopeH or 0, FieldWorkTask.fmtM(leg.sensL), FieldWorkTask.fmtM(leg.sensR), FieldWorkTask.fmtM(leg.sensT),
            FieldWorkTask.fmtM(leg.sensRef or self.vineSensRef), leg.sensUsed and "capteur" or "calcul du dévers", -corr)
    end
    return frac
end

-- ------------------------------------------------------------------------------------------------------------
-- (01/12, vigne 249 : le tracteur arrivait de travers à l'entrée des rangs, arrêts « obstacle » sur les pieds) vigne,
-- outil porté : quand l'avant du tracteur arrive à VINE_GATE m du premier piquet du rang,
-- tracteur contrôlé dans l'axe du couloir (écart VINE_LAT_OK, cap VINE_ANG_OK). Sinon arrêt et redressement :
-- recul visé sur l'axe (arrière de l'outil jamais sur un obstacle ni hors du sol permis), puis avance visée court
-- sur l'axe jusqu'à la porte, autant de fois qu'il faut (au plus VINE_ALIGN_MAX). Banc tvalign.lua : muret à 8 m du
-- dernier piquet, arrivée 30° et 0,8 m de côté : aligné en 5 redressements.
-- ------------------------------------------------------------------------------------------------------------
-- (02/12) prétailleuse : le plan met le tracteur au milieu du couloir et le bras d'un côté atteint le rang ;
-- le décalage de l'outil (bras déplié à 0,9 m) ne doit pas déplacer le tracteur, sinon l'outil suit la ligne et
-- le bras n'atteint plus le rang
function FieldWorkTask:vineCenterTractor(when)
    local g = self.geo
    local p = self.opts ~= nil and self.opts.profile or nil
    if g == nil or self.opts.vineRows == nil then
        return
    end
-- [FP-DEBUT Vigne-tracteur-axe]
    -- (05/12, vigne 249, Mercury « décalage de l'outil -0.9 m » : passes à côté de l'axe du couloir) vigne : tracteur
    -- au milieu du couloir pour tous les outils, plus seulement la prétailleuse (même règle que le plan)
    local taille = p ~= nil and p.kind == "taille" or g.profile ~= nil and g.profile.kind == "taille"
    if (g.gx or 0) ~= 0 then
        log("%s : vigne : %s(%s) : tracteur au milieu du couloir, décalage de l'outil %.1f m ignoré", self:name(), taille and "prétailleuse " or "", when, g.gx)
        g.gx = 0
    end
-- [FP-FIN Vigne-tracteur-axe]
end

FieldWorkTask.VINE_GATE = 1.0          -- m : avant du tracteur à cette distance du premier piquet : contrôle
FieldWorkTask.VINE_LAT_OK = 0.25       -- m : écart du tracteur à l'axe du couloir accepté (0,10 refusait des entrées qui passaient)
FieldWorkTask.VINE_LAT_OK_TAILLE = 0.08 -- m : prétailleuse (brosses à 0,3 m l'une de l'autre autour du rang)

-- [FP-DEBUT Vigne-outil-pret-avant-rang 1.5.8.2]
-- vigne : départ / reprise : outil mis en route avant de rouler (s'il le peut levé), au lieu d'attendre la baisse
function FieldWorkTask:vineStartToolOn()
    if self.opts == nil or self.opts.vineRows == nil or self.io.keepToolOn == nil then
        return
    end
    self.vineSprayWait = true
    local started, refused = self.io:keepToolOn(true) -- pulvé : jamais à l'arrêt, mis en route à la baisse (en roulant)
    if started ~= nil then
        log("%s : vigne : outil mis en route avant de partir (%s)", self:name(), started)
    elseif refused ~= nil then
        log("%s : vigne : outil pas mis en route avant de partir, le jeu refuse outil levé (%s) : mise en route à la baisse", self:name(), refused)
    end
end
-- [FP-FIN Vigne-outil-pret-avant-rang 1.5.8.2]

function FieldWorkTask:vineTaille()
    local p = self.opts ~= nil and self.opts.profile or nil
    local g = self.geo
    return (p ~= nil and p.kind == "taille") or (g ~= nil and g.profile ~= nil and g.profile.kind == "taille")
end

function FieldWorkTask:vineLatOk()
    return self:vineTaille() and FieldWorkTask.VINE_LAT_OK_TAILLE or FieldWorkTask.VINE_LAT_OK
end

FieldWorkTask.VINE_ANG_OK = math.rad(4) -- cap accepté (02/12 : 2° avant)
FieldWorkTask.VINE_LOOK_FWD = 1.5      -- m : point visé sur l'axe en avançant (redressement)
FieldWorkTask.VINE_LOOK_REV = 1.0      -- m : point visé sur l'axe en reculant
FieldWorkTask.VINE_REV_MAX = 6         -- m de recul au plus par redressement
FieldWorkTask.VINE_REAR_CLEAR = 0.3    -- m : arrière de l'outil jamais plus près d'un obstacle
FieldWorkTask.VINE_ALIGN_MAX = 8       -- redressements au plus, ensuite arrêt (jamais d'entrée de travers)
FieldWorkTask.VINE_STALL = 2.5         -- (02/12) s : recul commandé sans bouger (outil contre les pieds de vigne) = recul fini
FieldWorkTask.VINE_STALL_KMH = 0.3
FieldWorkTask.VINE_GATE_ANG = math.rad(60) -- au-delà (cap) ou VINE_GATE_LAT m (écart) : encore dans le demi-tour
FieldWorkTask.VINE_GATE_LAT = 2.0
FieldWorkTask.VINE_GATE_NEAR_LAT = 3.0 -- (2/12, 1.5.7.9) plus utilisé depuis 1.5.8.0 (baisse retenue jusqu'à la porte, Vigne-baisse-apres-porte)
FieldWorkTask.VINE_GATE_NEAR_ANG = math.rad(100) -- (2/12, 1.5.7.9) plus utilisé depuis 1.5.8.0
FieldWorkTask.VINE_GATE_LOWER = 2.5    -- m : porte au moins à (distance de baisse + ça) du premier piquet, avant la baisse
FieldWorkTask.VINE_ARM_DIST = 12      -- m : avant du tracteur à moins de ça du premier pied, tourné vers le rang : pieds de vigne laissés à la porte
FieldWorkTask.VINE_FWD_KMH = 4
FieldWorkTask.VINE_REV_KMH = 3

-- axe du couloir à l'entrée (ligne du tracteur) : i, point de baisse, direction, premier piquet ; nil hors vigne
function FieldWorkTask:vineEntry()
    if self.opts == nil or self.opts.vineRows == nil or self.geo == nil or self.geo.trailed then
        return nil
    end
    local i, w, dx, dz = self:nextLowerPoint()
    if i == nil or w == nil or self.loweredAt == i then
        return nil
    end
    local lx, lz = F.left(dx, dz)
    local gx = self.geo.gx or 0
    local ax, az = w.x - lx * gx, w.z - lz * gx
    local before = FPPlanVines ~= nil and FPPlanVines.LOWER_BEFORE or 1.0
    -- point de baisse avancé dans le rang (prétailleuse, FPPlanOrder.sideEntryAdvance) : porte au vrai premier pied
    if FPPlanVines ~= nil and FPPlanVines.laneStakeDist ~= nil then
        local d = FPPlanVines.laneStakeDist(self.opts.vineRows, ax, az, dx, dz)
        if d ~= nil and d < before then
            before = d
        end
    end
    return i, ax, az, dx, dz, ax + dx * before, az + dz * before
end

-- écart (m, + = gauche) et cap (rad) du tracteur à l'axe ; distance de l'avant du tracteur au premier piquet
function FieldWorkTask:vinePose(ax, az, dx, dz, qx, qz)
    local px, pz, hx, hz = self.io:tractorPose()
    local lx, lz = F.left(dx, dz)
    local lat = (px - ax) * lx + (pz - az) * lz
    local ang = F.angle(dx, dz, hx, hz)
    local front = self.geo.front or 2
    local dF = (qx - px) * dx + (qz - pz) * dz - front
    return lat, ang, dF, px, pz, hx, hz
end

function FieldWorkTask:vineGate()
    -- capteur (GM:vinePlantsOnly) : tracteur tourné vers l'entrée du rang, la porte l'arrêtera avant le premier pied
    self.io.vineGateArmed = false
    local leg = self.leg
    -- prétailleuse : contrôle aussi à la reprise d'un rang coupé (outil resté commandé en bas dans la coupure) : brosses
    -- à 0,3 m l'une de l'autre, 0,1 m de côté suffit pour taper le premier piquet du morceau suivant
    local taille = self:vineTaille()
    if leg == nil or leg.reverse or self.toolCmd == "down" and not taille then
        return false
    end
    local i, ax, az, dx, dz, qx, qz = self:vineEntry()
    if i == nil or self.vineGateOk == i then
        return false
    end
    local lat, ang, dF = self:vinePose(ax, az, dx, dz, qx, qz)
    -- contrôle avant la baisse de l'outil : à vitesse de travail la baisse part plusieurs mètres avant le rang
    -- (temps de baisse x vitesse) ; une fois l'outil commandé en bas la porte ne contrôlait plus rien et le tracteur
    -- entrait de travers (0,65 m de côté à l'entrée après un demi-tour)
    local kmh = self.io.speed ~= nil and abs(self.io:speed() or 0) or 0
    local gate = max(FieldWorkTask.VINE_GATE, (self.geo.lowerTime or 1) * kmh / 3.6 + FieldWorkTask.VINE_GATE_LOWER)
    -- encore dans le demi-tour (pas tourné vers le rang, ou loin de son axe) : rien à contrôler
    if abs(ang) > FieldWorkTask.VINE_GATE_ANG or abs(lat) > FieldWorkTask.VINE_GATE_LAT then
        return false
    end
    if dF > gate then
        self.io.vineGateArmed = dF <= max(FieldWorkTask.VINE_ARM_DIST, gate + 2) -- (vite : porte au-delà de 12 m)
        return false
    end
    if dF < -2 then
        self.vineGateOk = i -- déjà dans le rang (reprise en plein rang)
        return false
    end
    if abs(lat) <= self:vineLatOk() and abs(ang) <= FieldWorkTask.VINE_ANG_OK then
        self.vineGateOk = i
        self.vineRepos = nil
        log("%s : vigne : tracteur aligné à l'entrée du rang (point %d) : écart %.2f m, cap %.1f°", self:name(), i, lat, math.deg(ang))
        return false
    end
    self.vineAlign = { i = i, ax = ax, az = az, dx = dx, dz = dz, qx = qx, qz = qz, phase = "stop", next = "recul", n = 0, rev = 0 }
    log("%s : vigne : tracteur pas aligné à %.1f m du premier piquet (point %d) : écart %.2f m, cap %.1f° : redressement", self:name(), max(0, dF), i, lat, math.deg(ang))
    self:setState("alignement")
    return true
end

-- (01/12) vigne : true si le trajet des VINE_PATH_AHEAD prochains mètres (tracteur compris) passe sur un rang
FieldWorkTask.VINE_PATH_AHEAD = 8
function FieldWorkTask:vinePathHitsRow()
    local leg, test = self.leg, self.opts ~= nil and self.opts.vineRows or nil
    if leg == nil or leg.ref == nil or test == nil then
        return true
    end
    local x, z
    if leg.mode == "tool" then
        x, z = self.io:toolPose()
    else
        x, z = self.io:tractorPose()
    end
    local st = F.Ref.project(leg.ref, x, z, leg.vsHint or leg.sHint, F.WINDOW)
    local ahead = FieldWorkTask.VINE_PATH_AHEAD + (leg.mode == "tool" and (self.geo.behind or 0) + (self.geo.front or 0) or (self.geo.front or 0))
    local sEnd = leg.ref.sEnd or st
    local s = st
    while s <= math.min(st + ahead, sEnd + (self.geo.front or 0)) do
        local px, pz = F.Ref.point(leg.ref, s)
        local ok, hit = pcall(test, px, pz)
        if ok and hit == true then
            return true
        end
        s = s + 0.5
    end
    return false
end

-- arrière de l'attelage (outil porté) libre : sol permis et aucun obstacle fixe
function FieldWorkTask:vineRearFree(px, pz, hx, hz)
    local g = self.geo
    local back = (g.behind or 0) + (g.toolLen or 2) / 2 + FieldWorkTask.VINE_REAR_CLEAR
    local rx, rz = px - hx * back, pz - hz * back
    if not self.io:pointAllowed(rx, rz) then
        return false
    end
    -- sonde à la largeur du tracteur (muret, poteaux), pieds de vigne ignorés (les rangs sont dans pointAllowed)
    if FPPlanBorder ~= nil and FPPlanBorder.obstacleAt ~= nil then
        local half = FPPlanVines ~= nil and FPPlanVines.END_PROBE_HALF or 1.0
        local ok, what = pcall(FPPlanBorder.obstacleAt, rx, rz, half, nil, true)
        if ok and what ~= nil then
            return false
        end
    end
    return true
end

function FieldWorkTask:vineAlignTick(dt)
    local va, io = self.vineAlign, self.io
    io.vineGateArmed = true
    local lat, ang, dF, px, pz, hx, hz = self:vinePose(va.ax, va.az, va.dx, va.dz, va.qx, va.qz)
    local kmh = io:speed()
    local W, maxSteer = self.geo.wheelBase, self.geo.maxSteer
    -- projection du tracteur sur l'axe
    local s = (px - va.ax) * va.dx + (pz - va.az) * va.dz
    if va.phase == "stop" then
        io:hold(dt)
        if abs(kmh) <= FieldWorkTask.STOPPED_KMH then
            va.phase = va.next
            if va.phase == "recul" then
                va.n = va.n + 1
                va.rev = 0
                va.stall = 0
                va.lastS = s
                if va.n > FieldWorkTask.VINE_ALIGN_MAX then
                    self:vineReposition(va.i, string.format("pas aligné après %d redressements (écart %.2f m, cap %.1f°)", FieldWorkTask.VINE_ALIGN_MAX, lat, math.deg(ang)))
                end
            end
        end
        return
    end
    local rev = va.phase == "recul"
    -- en avant, la porte arrête l'avant du tracteur à VINE_GATE m du premier pied : capteur de recul seulement
    local o = rev and io:obstacle(true) or nil
    if o ~= nil then
        io:hold(dt) -- obstacle (véhicule, personne) : attente sur place
        return
    end
    if rev then
        va.rev = va.rev + abs((va.lastS or s) - s)
        va.lastS = s
        local good = abs(lat) <= self:vineLatOk() / 2 and abs(ang) <= FieldWorkTask.VINE_ANG_OK / 2
        -- (02/12, Mach 4R + Disc-O-Vigne, vigne 249 : recul commandé 60 s sans bouger, outil contre des pieds de vigne
        -- que le capteur laisse passer) recul sans mouvement pendant VINE_STALL s : recul fini, comme sans place
        if abs(kmh) < FieldWorkTask.VINE_STALL_KMH then
            va.stall = (va.stall or 0) + dt / 1000
        else
            va.stall = 0
        end
        local stalled = va.stall >= FieldWorkTask.VINE_STALL
        if stalled then
            log("%s : vigne : recul bloqué (immobile %.1f s après %.1f m)", self:name(), va.stall, va.rev)
            if va.rev < 0.2 then
                -- rien gagné en reculant : redresser ici ne donnera rien, manœuvre recalculée depuis où il est
                self:vineReposition(va.i, string.format("recul impossible (écart %.2f m, cap %.1f°)", lat, math.deg(ang)))
                return
            end
        end
        if good or stalled or va.rev >= FieldWorkTask.VINE_REV_MAX or not self:vineRearFree(px, pz, hx, hz) then
            if va.rev < 0.2 and not good and not stalled then
                log("%s : vigne : pas de place pour reculer (arrière de l'outil contre un obstacle ou hors du sol permis)", self:name())
            end
            va.phase, va.next = "stop", "avance"
            io:hold(dt)
            return
        end
        -- (02/12, Mach 4R articulé) machine articulée : pilotée depuis sa partie arrière, visée plus loin, braquage borné
        -- et recul lent (comme le recul des manœuvres, FieldWorkTaskGame : reversePose)
        local rx, rz, rhx, rhz, rW = nil, nil, nil, nil, nil
        if io.reversePose ~= nil then
            rx, rz, rhx, rhz, rW = io:reversePose()
        end
        if rx ~= nil then
            local rs = (rx - va.ax) * va.dx + (rz - va.az) * va.dz
            local look = math.max(FieldWorkTask.VINE_LOOK_REV, FieldWorkTask.RECUL_ARTIC_LOOK * (rW or W))
            local tx, tz = va.ax + va.dx * (rs - look), va.az + va.dz * (rs - look)
            local frac = F.clamp(F.steerReverse(rx, rz, rhx, rhz, tx, tz, rW or W, maxSteer), -FieldWorkTask.RECUL_ARTIC_STEER,
                FieldWorkTask.RECUL_ARTIC_STEER)
            io:drive(dt, frac, math.min(FieldWorkTask.VINE_REV_KMH, FieldWorkTask.RECUL_ARTIC_KMH), false)
            return
        end
        local tx, tz = va.ax + va.dx * (s - FieldWorkTask.VINE_LOOK_REV), va.az + va.dz * (s - FieldWorkTask.VINE_LOOK_REV)
        io:drive(dt, F.steerReverse(px, pz, hx, hz, tx, tz, W, maxSteer), FieldWorkTask.VINE_REV_KMH, false)
        return
    end
    -- avance jusqu'à la porte
    if dF <= FieldWorkTask.VINE_GATE then
        if abs(lat) <= self:vineLatOk() and abs(ang) <= FieldWorkTask.VINE_ANG_OK then
            log("%s : vigne : tracteur aligné après %d redressement(s) (point %d) : écart %.2f m, cap %.1f°", self:name(), va.n, va.i, lat, math.deg(ang))
            self.vineGateOk = va.i
            self.vineAlign = nil
            io.vineGateArmed = false
            self.vineRepos = nil
            if self.leg ~= nil then
                self:startLegState(self.leg)
            end
            return
        end
        log("%s : vigne : redressement %d (point %d) : toujours pas aligné à la porte : écart %.2f m, cap %.1f° (accepté %.2f m, %.1f°)",
            self:name(), va.n, va.i, lat, math.deg(ang), self:vineLatOk(), math.deg(FieldWorkTask.VINE_ANG_OK))
        va.phase, va.next = "stop", "recul"
        io:hold(dt)
        return
    end
    local tx, tz = va.ax + va.dx * (s + FieldWorkTask.VINE_LOOK_FWD), va.az + va.dz * (s + FieldWorkTask.VINE_LOOK_FWD)
    io:drive(dt, F.steerForward(px, pz, hx, hz, tx, tz, W, maxSteer), FieldWorkTask.VINE_FWD_KMH, true)
end

