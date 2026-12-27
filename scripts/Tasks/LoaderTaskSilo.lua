-- [morceau] Silo : approche du silo en ligne. Suite de LoaderTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then LoaderTask = nil end -- [morceau]
local fpp = FarmPilotParts.LoaderTask -- [morceau]
local log, nameOf, articulated = fpp.log, fpp.nameOf, fpp.articulated -- [morceau]

function LoaderTask:driveToSiloCommonPoint(dt)
    if self:quantityReached() and (self.shovelFillLevel or 0) <= 0.01 then
        log("%s : quantite videe (%s), fin du travail", nameOf(self.vehicle), ADLoaderJob.litersText(self.fpJob.done))
        self:finishJob("gui_ad_loader_doneQty")
        return
    end
    if self.fpAtPoint then
        return self:leaveByRoad(dt, "toSource")
    end
-- [FP-DEBUT Chargeur-conduite 1.4.2.4]
-- [FP-DEBUT Chargeur-direction 1.4.2.6]
    -- (29/11) « marche avant seulement » enlevée : dans le box il doit pouvoir reculer (capture 09h54)
-- [FP-FIN Chargeur-direction 1.4.2.6]
-- [FP-FIN Chargeur-conduite 1.4.2.4]
-- [FP-DEBUT Chargeur-fourche-sol 1.4.2.8]
    -- fourche d'abord en bas, puis il avance (avant : il avançait pendant qu'elle redescendait de 6 m)
    self.shovelTarget = self.SHOVELSTATE_LOW
    if self.shovelState ~= self.shovelTarget then
        self.vehicle.ad.specialDrivingModule:stopVehicle()
        self.vehicle.ad.specialDrivingModule:update(dt)
        return
    end
-- [FP-FIN Chargeur-fourche-sol 1.4.2.8]
    return UnloadBGATask.driveToSiloCommonPoint(self, dt)
end
ADLoaderJob.LINE_FLAT_DIST = 5 -- (1.4.7.7) fourche à plat au sol à moins de 5 m de l'entrée (approche)
ADLoaderJob.LINE_APPROACH = 20
ADLoaderJob.LINE_LOOK = 5
-- [FP-DEBUT Chargeur-visee-longue 1.4.5.7]
-- (log 1.4.5.4 21h49:40-51 : cap 28 -> 8 -> -7 -> -29 -> -40 deg, écart -5,3 -> +1,0 m en 8 m : il dépasse la ligne et
-- arrive de travers à l'entrée) Point visé 10 m devant au lieu de 5 m : la chargeuse articulée rejoint la ligne
-- sans la dépasser.
ADLoaderJob.LINE_LOOK = 10
ADLoaderJob.LINE_APPROACH_ZONE = 5 -- (1.4.5.8) zone du point d'approche, indépendante de la visée
-- [FP-FIN Chargeur-visee-longue 1.4.5.7]
ADLoaderJob.LINE_END = 2
ADLoaderJob.LINE_TOL = 0.5
ADLoaderJob.LINE_HEAD = 8
-- [FP-DEBUT Chargeur-cap-ligne 1.4.6.9]
-- (30/11 16h29, log 1.4.6.8, L180H) Fourche contre le mur à l'entrée alors qu'alignée à 0,48 m / -5 deg (tolérance
-- 0,5 m / 8 deg) : tolérance resserrée. Entrées suivantes à -1,6 m puis -2,2 m / -21 deg : la visée 10 m devant le
-- chargeur ne ramène pas la fourche (5,5 m devant) dans l'axe à temps, et le point d'approche visé derrière lui
-- (écart > 2 m) le fait tourner à 62 deg. Remplacé par un cap voulu : point à LINE_CAP_AHEAD m devant le chargeur,
-- cap = -atan(LINE_CAP_K x écart de ce point), borné à LINE_CAP_MAX deg (simulation : fourche à 0,1 m / 2 deg de
-- l'axe à l'entrée depuis 20 m avec 3 à 6 m d'écart).
ADLoaderJob.LINE_TOL = 0.25
ADLoaderJob.LINE_HEAD = 6
ADLoaderJob.LINE_CAP_AHEAD = 3
ADLoaderJob.LINE_CAP_K = 0.4
ADLoaderJob.LINE_CAP_MAX = 35
-- Recul vers le point d'approche : arrêté si un engin est détecté derrière (capteur arrière d'AutoDrive) ou si la
-- machine ne recule plus (moins de 0,5 km/h pendant LINE_BACK_STUCK ms) : log 1.4.6.8, poussait le tracteur de la
-- benne pendant plus de 20 s.
ADLoaderJob.LINE_BACK_STUCK = 1500
ADLoaderJob.LINE_BACK_WAIT = 10000 -- (1.4.7.1) ms d'attente maxi derrière un engin vu par le capteur
ADLoaderJob.LINE_BACK_MIN = 12 -- (1.4.7.2) recul assez long pour réaligner : bloqué au-delà -> nouvelle approche
ADLoaderJob.LINE_BACK_AHEAD = 3 -- (1.4.7.2) point derrière le chargeur pris pour braquer le recul vers l'axe
ADLoaderJob.LINE_BACK_STEER = 70 -- (1.4.7.5) recul braqué : braquage à fond à 70 deg d'écart (avant 30 : zigzag)
ADLoaderJob.LINE_BACK_K = 0.25 -- (1.4.7.5) recul braqué : gain sur l'écart (avant 0,4)
ADLoaderJob.LINE_BACK_CAP_MAX = 15 -- (1.4.7.5) recul braqué : cap voulu borné à 15 deg (avant 35)
ADLoaderJob.LINE_SPEED = 8

-- sol sous les roues (y monde), nil si illisible
function LoaderTask:fpWheelGroundY()
    local spec = self.vehicle.spec_wheels
    if spec == nil or spec.wheels == nil then
        return nil
    end
    local sum, n = 0, 0
    for _, w in pairs(spec.wheels) do
        local node = w.driveNode or w.repr or w.node
        local r = w.physics ~= nil and tonumber(w.physics.radius) or tonumber(w.radius)
        if node ~= nil and node ~= 0 and r ~= nil and r > 0 then
            local _, y, _ = getWorldTranslation(node)
            sum, n = sum + (y - r), n + 1
        end
    end
    if n == 0 then
        return nil
    end
    return sum / n
end

-- géométrie de la rangée : entrée E et direction d vers le fond
function LoaderTask:fpLine()
    local e = self:getTargetForShovelOffset(0)
    local i = self:getTargetForShovelOffset(-10)
    local dx, dz = i.x - e.x, i.z - e.z
    local l = math.sqrt(dx * dx + dz * dz)
    if l < 0.1 then
        return nil
    end
    return e, dx / l, dz / l
end

local function lineCoords(e, dx, dz, x, z)
    local rx, rz = x - e.x, z - e.z
    return rx * dx + rz * dz, rx * (-dz) + rz * dx
end

local fpCommonBeforeLigne = LoaderTask.driveToSiloCommonPoint
function LoaderTask:driveToSiloCommonPoint(dt)
    local node = self:fpDirNode()
    -- [FP-DEBUT Chargeur-silo-rigide 1.5.0.8]
    -- (1/12 18h03, log 1.5.0.6, télescopique) machine rigide : approche d'origine, chargement pris à 36 deg de travers
    -- (« action 5 … cible 40.1 m a -36 deg »), encore 14 deg dans le silo : le châssis touche le mur, « bloque 10 s
    -- dans le silo a 0 % ». Maintenant : même approche sur la ligne du couloir que les articulées (alignée avant
    -- d'entrer, sinon recul), cap et écart lus sur le châssis.
    if node == nil and self.shovel ~= nil and self.shovel.spec_shovel ~= nil
        and self.shovel.spec_shovel.shovelDischargeInfo ~= nil and self.vehicle.components ~= nil and self.vehicle.components[1] ~= nil then
        node = self.vehicle.components[1].node
    end
    -- [FP-FIN Chargeur-silo-rigide 1.5.0.8]
    if node == nil then
        return fpCommonBeforeLigne(self, dt)
    end
    -- mêmes contrôles qu'avant (quantité, trajet par la route, fourche d'abord en bas)
    if self:quantityReached() and (self.shovelFillLevel or 0) <= 0.01 then
        log("%s : quantite videe (%s), fin du travail", nameOf(self.vehicle), ADLoaderJob.litersText(self.fpJob.done))
        self:finishJob("gui_ad_loader_doneQty")
        return
    end
    if self.fpAtPoint then
        return self:leaveByRoad(dt, "toSource")
    end
    return self:fpLineApproach(dt, node)
end

-- [FP-DEBUT Chargeur-cap-ligne 1.4.6.9]
-- recul vers le point d'approche : true = arrêter (engin derrière ou machine qui ne recule plus)
function LoaderTask:fpBackBlocked(dt)
-- [FP-DEBUT Chargeur-recul-attente 1.4.7.1]
    -- (30/11 16h43, log 1.4.6.9) le capteur arrière voyait un engin dès le début du recul : recul arrêté, approche
    -- relancée, entrée de travers, recul... des dizaines de fois par seconde (avance / recule). Maintenant : engin
    -- derrière -> arrêt et attente (le recul reprend quand il est parti) ; au-delà de LINE_BACK_WAIT ms, recul repris
    -- (le contrôle « ne recule plus » l'arrête s'il pousse). Machine qui ne recule plus -> attente 3 s puis nouvel essai.
    local v = self.vehicle
    local now = g_time or 0
    if self.fpBackWaitUntil ~= nil then
        if now < self.fpBackWaitUntil then
            return true
        end
        self.fpBackWaitUntil = nil
        self.fpBackStart = now
        self.fpBackSince = nil
    end
    local rs = v.ad ~= nil and v.ad.sensors ~= nil and v.ad.sensors.rearSensor or nil
    if rs ~= nil then
        local ok, hit = pcall(rs.pollInfo, rs)
        if ok and hit then
            self.fpBackSensorSince = self.fpBackSensorSince or now
            if now - self.fpBackSensorSince < ADLoaderJob.LINE_BACK_WAIT then
                if not self.fpBackSensorLogged then
                    log("%s : ligne silo : engin ou obstacle derriere, attend avant de reculer", nameOf(v))
                    self.fpBackSensorLogged = true
                end
                self.fpBackStart = nil
                self.fpBackSince = nil
                return true
            end
            if self.fpBackSensorLogged ~= "repris" then
                log("%s : ligne silo : obstacle toujours vu derriere apres %d s, recul repris doucement", nameOf(v), ADLoaderJob.LINE_BACK_WAIT / 1000)
                self.fpBackSensorLogged = "repris"
            end
        else
            if self.fpBackSensorLogged then
                log("%s : ligne silo : plus rien derriere, recule", nameOf(v))
            end
            self.fpBackSensorSince = nil
            self.fpBackSensorLogged = nil
        end
    end
    local kmh = math.abs((v.lastSpeedReal or 0) * 3600)
    if self.fpBackStart == nil then
        self.fpBackStart = now
    end
    if kmh >= 0.5 or now - self.fpBackStart < 1000 then
        self.fpBackSince = nil
        return false
    end
    self.fpBackSince = self.fpBackSince or now
    if now - self.fpBackSince >= ADLoaderJob.LINE_BACK_STUCK then
        log("%s : ligne silo : ne recule plus (bloque derriere), attend 3 s", nameOf(v))
        self.fpBackSince = nil
        self.fpBackWaitUntil = now + 3000
        return true
    end
    return false
-- [FP-FIN Chargeur-recul-attente 1.4.7.1]
end
-- [FP-FIN Chargeur-cap-ligne 1.4.6.9]

-- [FP-DEBUT Chargeur-silo-rigide 1.5.0.8]
-- machine rigide : écart du châssis accepté en plus de la tolérance du couloir = moitié de ce que le godet dépasse du
-- châssis + LINE_BODY_TOL, borné LINE_BODY_MAX (largeurs illisibles : LINE_BODY_TOL)
function LoaderTask:fpBodyTol()
    local v = self.vehicle
    local wv = v.size ~= nil and tonumber(v.size.width) or nil
    local okW, wf = pcall(self.fpForkRealWidth, self)
    wf = okW and tonumber(wf) or tonumber(self.shovelWidthTool)
    local extra = 0
    if wv ~= nil and wf ~= nil and wf > wv then
        extra = (wf - wv) / 2
    end
    return math.min(ADLoaderJob.LINE_BODY_MAX, ADLoaderJob.LINE_BODY_TOL + extra)
end
-- [FP-FIN Chargeur-silo-rigide 1.5.0.8]

function LoaderTask:fpLineApproach(dt, node)
    local v = self.vehicle
    if self.fpLinePhase ~= "pose" and self:fpLaneProbe() then -- [Chargeur-couloir-sonde 1.5.1.8]
        self.fpLinePre = nil
        self.fpLinePred = nil
    end
    local e, dx, dz = self:fpLine()
    if e == nil then
        return fpCommonBeforeLigne(self, dt)
    end
    local px, py, pz = getWorldTranslation(node)
    local s, lat = lineCoords(e, dx, dz, px, pz)
    local tx, _, tz = getWorldTranslation(self.shovel.spec_shovel.shovelDischargeInfo.node)
    local sTip, latTip = lineCoords(e, dx, dz, tx, tz)
    local hx, _, hz = localDirectionToWorld(node, 0, 0, 1)
    local head = math.deg(math.atan2(hx * dz - hz * dx, hx * dx + hz * dz))
    -- [FP-DEBUT Chargeur-fourche-route 1.4.7.7]
    self.fpNearSilo = self.fpLinePhase ~= "recul" and sTip >= -ADLoaderJob.LINE_FLAT_DIST
    -- [FP-FIN Chargeur-fourche-route 1.4.7.7]
    local now = g_time or 0
    if self.fpLineLog == nil or now - self.fpLineLog >= ADLoaderJob.TRACE_TIME then
        self.fpLineLog = now
        log("%s : ligne silo : chargeur %.1f m de l'entree (cote %.2f m), fourche %.1f m (cote %.2f m), cap %.0f deg, phase %s",
            nameOf(v), s, lat, sTip, latTip, head, self.fpLinePhase or "approche")
    end

    -- 1. recul tout droit (entrée atteinte de travers, ou départ dans le silo) jusqu'au point d'approche
    if self.fpLinePhase == "recul" then
        -- [FP-DEBUT Chargeur-recul-braque 1.4.7.2]
        -- (30/11 17h30, log 1.4.7.1) recul tout droit jusqu'à 20 m : le tracteur garé derrière à 18 m l'arrêtait,
        -- attente puis nouvel essai sans fin. Maintenant : recul braqué vers l'axe du silo (même écart repris que
        -- l'approche, sur un point LINE_BACK_AHEAD m derrière) ; bloqué (engin vu ou ne recule plus) alors qu'il a
        -- déjà reculé à LINE_BACK_MIN m de l'entrée : recul fini, nouvelle approche depuis là. Simulation : recul
        -- braqué arrêté à 12 m -> fourche à l'entrée à 0,04 m / 3 deg (droit : 0,29 m / 10 deg).
        local backBlocked = false
        if s > -ADLoaderJob.LINE_APPROACH and s <= -ADLoaderJob.LINE_BACK_MIN then
            backBlocked = self:fpBackBlocked(dt)
            if backBlocked then
                log("%s : ligne silo : bloque derriere a %.1f m de l'entree, assez de place : nouvelle approche", nameOf(v), -s)
                self.fpBackWaitUntil = nil
                self.fpBackSensorSince = nil
                self.fpBackSensorLogged = nil
            end
        end
        -- [FP-DEBUT Chargeur-silo-prevision 1.4.8.6]
        -- recul fini dès que la marche avant prévue d'ici arrive alignée à l'entrée (voir fpLinePredictOk)
        local artG = self:fpArtAngle(node, dx, dz)
        local predOk = false
        self.fpLineRecS = self.fpLineRecS or s
        if not backBlocked and s > -ADLoaderJob.LINE_APPROACH and self.fpLineRecS - s >= ADLoaderJob.LINE_PRED_MIN then
            local py, pt
            predOk, py, pt = self:fpLinePredictOk(s, lat, -math.rad(head), artG, MathUtil.vector2Length(tx - px, tz - pz))
            if predOk then
                log("%s : ligne silo : recul fini a %.1f m de l'entree (recule de %.1f m ; prevision a l'entree : fourche cote %.2f m, cap %.0f deg), nouvelle approche",
                    nameOf(v), -s, self.fpLineRecS - s, py, -math.deg(pt))
            end
        end
        if predOk then
            self.fpLinePhase = nil
            self.fpLineRecS = nil
        elseif s <= -ADLoaderJob.LINE_APPROACH or backBlocked then
        -- [FP-FIN Chargeur-silo-prevision 1.4.8.6]
            if not backBlocked then
                log("%s : ligne silo : recul fini, nouvelle approche", nameOf(v))
            end
            self.fpLinePhase = nil
            self.fpLineRecS = nil
        -- [FP-FIN Chargeur-recul-braque 1.4.7.2]
        elseif self:fpBackBlocked(dt) then
            -- arrêt sur place, le recul reprend quand la voie est libre (Chargeur-recul-attente)
            v.ad.specialDrivingModule:stopVehicle()
            v.ad.specialDrivingModule:update(dt)
            return
        else
            self.shovelTarget = self.SHOVELSTATE_LOW
            -- [FP-DEBUT Chargeur-recul-braque 1.4.7.2]
            local rx, rz = px - hx * ADLoaderJob.LINE_BACK_AHEAD, pz - hz * ADLoaderJob.LINE_BACK_AHEAD
            local _, latR = lineCoords(e, dx, dz, rx, rz)
            -- (1.4.7.5) cap voulu plus doux en arrière (LINE_BACK_K, borné LINE_BACK_CAP_MAX) : zigzag en 1.4.7.3
            local capMaxR = math.rad(ADLoaderJob.LINE_BACK_CAP_MAX)
            local backK, backSteer = ADLoaderJob.LINE_BACK_K, ADLoaderJob.LINE_BACK_STEER
            if not articulated(v) then -- [Chargeur-silo-rigide 1.5.0.8] rigide : recul plus franc vers l'axe (réglé au banc)
                capMaxR, backK, backSteer = math.rad(ADLoaderJob.LINE_BACK_CAP_MAX_RIG), ADLoaderJob.LINE_BACK_K_RIG, ADLoaderJob.LINE_BACK_STEER_RIG
            end
            local wantR = math.max(-capMaxR, math.min(capMaxR, math.atan(backK * latR)))
            -- (1.4.8.6) cap de la machine entière : le saut de la partie avant ne compte plus dans l'écart
            wantR = wantR + ADLoaderJob.LINE_BODY * self:fpArtShare() * artG
            local wxR, wzR = dx * math.cos(wantR) - dz * math.sin(wantR), dz * math.cos(wantR) + dx * math.sin(wantR)
            local bx, bz = px - wxR * 10, pz - wzR * 10
            -- [FP-FIN Chargeur-recul-braque 1.4.7.2]
            local lx, lz = AutoDrive.getDriveDirection(v, bx, py, bz, node)
            -- [FP-DEBUT Chargeur-recul-doux 1.4.7.5]
            -- (30/11 17h44, log 1.4.7.3) recul braqué en zigzag (cap -27 / +46 / -15 / +37 deg) : braquage à fond dès 30 deg
            -- d'écart, trop vif en arrière sur l'articulée. Braquage à fond seulement à LINE_BACK_STEER deg, plus lent.
            self:driveInDirection(dt, backSteer, 0.6, 0.2, 20, true, false, -lx, -lz, ADLoaderJob.LINE_BACK_SPEED, 1)
            -- [FP-FIN Chargeur-recul-doux 1.4.7.5]
            return
        end
    end

    -- [FP-DEBUT Chargeur-murs-fourche 1.4.7.8] couloir le long d'un mur : alignement plus serré (LINE_TOL_WALL)
    local tol = ADLoaderJob.LINE_TOL
    if self.shovelOffsetCounter == 0 or (self.highestShovelOffsetCounter ~= nil and self.shovelOffsetCounter > self.highestShovelOffsetCounter) then
        tol = math.min(tol, ADLoaderJob.LINE_TOL_WALL)
    end
    local aligned = math.abs(latTip) <= tol and math.abs(head) <= ADLoaderJob.LINE_HEAD
    -- [FP-DEBUT Chargeur-silo-redresse 1.4.8.7]
    -- (30/11 20h10, log 1.4.8.6) « aligne (cote 0.05 m, cap -1 deg) », puis à l'arrêt pour poser la fourche la
    -- direction se redresse et la partie avant pivote : fourche à 0,15 m / -3 deg, elle bute sur le bout du mur
    -- (« bloque a l'entree … couloir decale »). Alignement jugé sur la fourche telle qu'elle sera une fois la
    -- machine redressée (cap de la machine entière) ; contrôle refait à l'arrêt, fourche posée.
    local faL = MathUtil.vector2Length(tx - px, tz - pz)
    local tbL = -math.rad(head) - self:fpArtShare() * self:fpArtAngle(node, dx, dz)
    local latTipS, headS = lat + faL * math.sin(tbL), -math.deg(tbL)
    if articulated(v) then
        aligned = math.abs(latTipS) <= tol and math.abs(headS) <= ADLoaderJob.LINE_HEAD
    else
        -- [Chargeur-silo-rigide 1.5.0.8] rigide : le châssis aussi sur la ligne (sinon il frotte le mur, godet aligné)
        aligned = aligned and math.abs(lat) <= tol + self:fpBodyTol()
    end
    -- [FP-FIN Chargeur-silo-redresse 1.4.8.7]
    -- [FP-FIN Chargeur-murs-fourche 1.4.7.8]
    -- 2. au bout de la ligne : alignée -> fourche en chargement puis chargement ; sinon recul
    if sTip >= -ADLoaderJob.LINE_END or self.fpLinePhase == "pose" then
        if aligned or self.fpLinePhase == "pose" then
            if self.fpLinePhase ~= "pose" then
                log("%s : ligne silo : aligne (cote %.2f m, cap %.0f deg ; redressee : cote %.2f m, cap %.0f deg), pose la fourche", nameOf(v), latTip, head, latTipS, headS)
                self.fpLinePhase = "pose"
            end
            self.shovelTarget = self.SHOVELSTATE_LOADING
            if self.shovelState ~= self.shovelTarget then
                v.ad.specialDrivingModule:stopVehicle()
                v.ad.specialDrivingModule:update(dt)
                return
            end
            -- [FP-DEBUT Chargeur-silo-redresse 1.4.8.7]
            -- fourche posée, à l'arrêt : encore alignée ? sinon recul (la nouvelle approche repart d'où elle est)
            -- (articulée : valeurs redressées, comme « aligne » ; redressée ou non à l'arrêt, même mesure)
            local chkLat, chkHead = latTip, head
            if articulated(v) then
                chkLat, chkHead = latTipS, headS
            end
            if math.abs(chkLat) > tol * ADLoaderJob.POSE_TOL or math.abs(chkHead) > ADLoaderJob.LINE_HEAD
                or (not articulated(v) and math.abs(lat) > (tol + self:fpBodyTol()) * ADLoaderJob.POSE_TOL) then -- [Chargeur-silo-rigide 1.5.0.8]
                log("%s : ligne silo : fourche partie de travers a l'arret (cote %.2f m, cap %.0f deg ; redressee : cote %.2f m, cap %.0f deg), recule", nameOf(v), latTip, head, latTipS, headS)
                self.fpLinePhase = "recul"
                self.fpLineRecS = s
                self.fpLinePred = nil
                self.fpBackStart = nil
                self.fpBackSince = nil
                self.fpBackWaitUntil = nil
                self.fpBackSensorSince = nil
                self.fpBackSensorLogged = nil
                v.ad.specialDrivingModule:stopVehicle()
                v.ad.specialDrivingModule:update(dt)
                return
            end
            -- [FP-FIN Chargeur-silo-redresse 1.4.8.7]
            log("%s : ligne silo : fourche posee (h %.2f m), chargement", nameOf(v), self:getShovelHeight())
            self.fpLinePhase = nil
            self.fpLinePre = nil -- (1.4.8.6)
            self.fpStuckSince = nil
            self.action = self.ACTION_LOAD
            return
        end
        log("%s : ligne silo : entree de travers (cote %.2f m, cap %.0f deg), recule", nameOf(v), latTip, head)
        self.fpLinePhase = "recul"
        self.fpLineRecS = s
        self.fpLinePred = nil
        self.fpBackStart = nil
        self.fpBackSince = nil
        self.fpBackWaitUntil = nil
        self.fpBackSensorSince = nil
        self.fpBackSensorLogged = nil
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        return
    end

    -- 3. fourche d'abord en bas (à plat), puis approche
    self.shovelTarget = self.SHOVELSTATE_LOW
    if self.shovelState ~= self.shovelTarget then
        v.ad.specialDrivingModule:stopVehicle()
        v.ad.specialDrivingModule:update(dt)
        return
    end

    -- [FP-DEBUT Chargeur-silo-prevision 1.4.8.6]
    -- une fois par approche : si la prévision arrive déjà de travers à l'entrée, recul tout de suite (pas d'aller
    -- jusqu'à l'entrée pour rien) ; pas au-delà du point d'approche
    if not self.fpLinePre and self.fpLinePhase == nil then
        self.fpLinePre = true
        -- (1.4.8.8) seulement tournée vers le silo (log 1.4.8.6 20h15:52 : dos au silo, cap 152 deg, prévision « ? »,
        -- recul quand même) ; départ près de l'entrée compris (log 20h09 : fourche à 2,8 m, contrôle sauté)
        if s > -ADLoaderJob.LINE_APPROACH + ADLoaderJob.LINE_PRED_MIN and sTip < -ADLoaderJob.LINE_END - 0.3
            and math.abs(head) <= ADLoaderJob.LINE_PRE_HEAD then
            self.fpLinePred = nil
            local _, pyP, ptP = self:fpLinePredictOk(s, lat, -math.rad(head), self:fpArtAngle(node, dx, dz), MathUtil.vector2Length(tx - px, tz - pz))
            local bodyP = pyP ~= nil and not articulated(v) and math.abs(pyP - faL * math.sin(ptP)) > tol + self:fpBodyTol() -- [Chargeur-silo-rigide 1.5.0.8]
            if pyP ~= nil and (math.abs(pyP) > tol or math.abs(math.deg(ptP)) > ADLoaderJob.LINE_HEAD or bodyP) then
                log("%s : ligne silo : d'ici l'entree serait de travers (prevision : fourche cote %s m, cap %s deg), recule d'abord", nameOf(v),
                    pyP ~= nil and string.format("%.2f", pyP) or "?", ptP ~= nil and string.format("%.0f", -math.deg(ptP)) or "?")
                self.fpLinePhase = "recul"
                self.fpLineRecS = s
                self.fpLinePred = nil
                self.fpBackStart = nil
                self.fpBackSince = nil
                self.fpBackWaitUntil = nil
                self.fpBackSensorSince = nil
                self.fpBackSensorLogged = nil
                v.ad.specialDrivingModule:stopVehicle()
                v.ad.specialDrivingModule:update(dt)
                return
            end
        end
    end
    -- [FP-FIN Chargeur-silo-prevision 1.4.8.6]
    -- 4. cap voulu vers la ligne (voir Chargeur-cap-ligne)
-- [FP-DEBUT Chargeur-cap-ligne 1.4.6.9]
    local ax, az = px + hx * ADLoaderJob.LINE_CAP_AHEAD, pz + hz * ADLoaderJob.LINE_CAP_AHEAD
    local _, latA = lineCoords(e, dx, dz, ax, az)
    if articulated(v) and ADLoaderJob.LINE_AHEAD_BODY then
        latA = lat + ADLoaderJob.LINE_CAP_AHEAD * math.sin(tbL) -- (1.4.8.7) point devant pris sur le cap redressé
    end
    local want = -math.atan((articulated(v) and ADLoaderJob.LINE_CAP_K_ART or ADLoaderJob.LINE_CAP_K) * latA)
    local capMax = math.rad(ADLoaderJob.LINE_CAP_MAX)
    want = math.max(-capMax, math.min(capMax, want))
    -- (1.4.8.6) cap de la machine entière, comme la prévision (fpSiloAim)
    want = want + ADLoaderJob.LINE_BODY * self:fpArtShare() * self:fpArtAngle(node, dx, dz)
    -- direction voulue = axe de la ligne tourné de want vers le côté « cote positive » (-dz, dx)
    local wx, wz = dx * math.cos(want) - dz * math.sin(want), dz * math.cos(want) + dx * math.sin(want)
    self.targetPoint = { x = px + wx * 10, z = pz + wz * 10 }
-- [FP-FIN Chargeur-cap-ligne 1.4.6.9]
    self.driveStrategy = self.DRIVESTRATEGY_FORWARDS
    local speed = ADLoaderJob.LINE_SPEED
    if sTip > -10 then
        speed = 4
    end
    local lx, lz = AutoDrive.getDriveDirection(v, self.targetPoint.x, py, self.targetPoint.z, node)
    self:driveInDirection(dt, 30, 0.6, 0.2, 20, true, true, lx, lz, speed, 1)
end
ADLoaderJob.fpLaneShiftMem = ADLoaderJob.fpLaneShiftMem or {}
function LoaderTask:fpLaneShiftTable()
    local key = self.targetBunker or self.fpSource or self
    local t = ADLoaderJob.fpLaneShiftMem[key]
    if t == nil then
        t = {}
        ADLoaderJob.fpLaneShiftMem[key] = t
    end
    return t
end
-- [FP-FIN Chargeur-couloir-mur2 1.4.7.4]
ADLoaderJob.LINE_BACK_CAP_MAX_RIG = 45 -- [Chargeur-silo-rigide 1.5.0.8] rigide, recul vers l'axe : cap voulu borné (articulée : 15)
ADLoaderJob.LINE_BACK_K_RIG = 0.5        -- gain sur l'écart (articulée : 0,25)
ADLoaderJob.LINE_BACK_STEER_RIG = 30     -- braquage à fond à 30 deg d'écart (articulée : 70)
ADLoaderJob.LINE_BODY_MAX = 0.25 -- [Chargeur-silo-rigide 1.5.0.8] rigide : plafond de cet écart
ADLoaderJob.LINE_BODY_TOL = 0.10 -- [Chargeur-silo-rigide 1.5.0.8] rigide : écart du châssis accepté en plus de la tolérance du couloir

-- [FP-DEBUT Chargeur-silo-prevision 1.4.8.6]
-- (30/11 18h50-51, log 1.4.8.2) entrée du silo : « entree de travers (cote 0.13 m, cap -2 deg), recule » puis 12 m
-- de recul jusqu'à LINE_APPROACH pour 3 cm hors tolérance. Rejoué sur le banc hors jeu (mêmes chiffres : -1,51 m /
-- -16 deg puis 0,15 m / -4 deg). Maintenant : pendant le recul, la marche avant vers l'entrée est prévue d'ici
-- (même prévision que pour la benne, avec la loi de l'approche du silo) ; le recul s'arrête dès qu'elle arrive
-- alignée avec de la marge (LINE_PRED_TOL x la tolérance). Recul et approche conduits sur le cap de la machine
-- entière (cap avant - part x articulation).
ADLoaderJob.LINE_PRE_HEAD = 45    -- (1.4.8.8) deg : contrôle « serait de travers » seulement tournée vers le silo
ADLoaderJob.LINE_PRED_MIN = 2     -- m reculés au moins avant d'écouter la prévision
ADLoaderJob.POSE_TOL = 1.5       -- (1.4.8.7) fourche posée : écart accepté = tolérance x 1,5 (sinon recul)
ADLoaderJob.LINE_BODY = 1         -- 1 = cap de la machine entière, 0 = cap de la partie avant (comme avant)
fpp.lineCoords = lineCoords -- [morceau]
