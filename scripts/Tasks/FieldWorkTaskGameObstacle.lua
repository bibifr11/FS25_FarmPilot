-- [morceau] Obstacle : obstacle retenu et contournement. Suite de FieldWorkTaskGame.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskGame -- [morceau]
local GM, safe, vehiclePos, footprint = fpp.GM, fpp.safe, fpp.vehiclePos, fpp.footprint -- [morceau]
GM.PROG_RADIUS = 0.5         -- m : rayon de l'obstacle posé au point touché

-- [FP-DEBUT Capteur-avant-couple] (5/12 09:30:36, vigne 249, demi-tour rang 5 -> 6 : capteur AV « objet à 0.03 m,
-- arrêt » alors que l'avant était à environ 0,7 m du muret, le tracteur tournant à l'opposé) distance d'un rayon de
-- coin (gauche / droit) du capteur avant, niveaux 1 et 2, recoupée avec les capteurs de proximité du même côté
-- (3/4 avant et avant du flanc) : s'ils mesurent plus loin (FRONT_COUPLE_GAP de plus), leur distance est retenue.
-- Rayon du milieu, ou flanc qui ne voit rien : distance du capteur avant gardée (prudence)
GM.FRONT_COUPLE_GAP = 0.3 -- m
GM.VINE_STOP = 0.05 -- m : vigne, capteurs AV / AR : arrêt sous cette distance (Capteur-vigne-5cm)
function GM:frontCoupled(d)
    local side = self.rayHitSide
    -- (5/12, vérif 1.6.3.9) vigne seulement : hors vigne, capteurs validés inchangés
    if d == nil or side == nil or side == 0 or d >= GM.PROG.AV.bounds[2] or self.opts == nil or self.opts.vineRows == nil then
        return d
    end
    local c = self.sideCache ~= nil and self.sideCache[side > 0 and "G" or "D"] or nil
    local list = c ~= nil and c.list or nil
    if list == nil or list[1] == nil or list[2] == nil then
        return d
    end
    local near = math.min(list[1], list[2])
    if near < d + GM.FRONT_COUPLE_GAP then
        return d
    end
    local now = g_time or 0
    if GM.sensorDebug() and now - (self.coupleLogAt or -1e9) >= 1000 then
        self.coupleLogAt = now
        print(string.format("[FP-Plan] %s : capteur AV %.2f m (rayon %s) contredit par les capteurs de proximité %s (3/4 avant %.2f m, avant %.2f m) : %.2f m retenus",
            tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), d, side > 0 and "gauche" or "droit",
            side > 0 and "gauche" or "droite", list[1], list[2], near))
    end
    return near
end
-- [FP-FIN Capteur-avant-couple]

function GM:obstacle(reverse)
    local ad = self.vehicle.ad
    if ad == nil then
        return nil
    end
    -- [FP Capteurs-cotes] capteurs gauche et droite d'abord (arrêt sous 0,05 m, sinon plafond par niveau jusqu'à 0,75 m)
    local okS, so = pcall(self.sideObstacle, self, reverse)
    if okS and so ~= nil then
        return so
    end
    local hit = false
    if not reverse then
        local okB, b = pcall(self.frontBoxObstacle, self)
        if okB and b ~= nil then
            return b
        end
    end
    if reverse then
        local cdm = ad.collisionDetectionModule
        hit = cdm ~= nil and safe(cdm.checkReverseCollision, cdm) == true
        -- [FP-DEBUT Capteur-progressif 1.5.9.0] capteur progressif à l'arrière aussi (mêmes niveaux)
        -- [FP Capteur-sans-AD] nos rayons tournent toujours (cache PROG_RAY_MS) : objet dans les niveaux = pris
        -- même si le capteur d'AutoDrive ne l'a pas vu
        local okR, d, px, pz = pcall(self.rearRay, self)
        if not okR then
            d = nil
        end
        if d ~= nil and (hit or d < GM.PROG.AR.bounds[GM.PROG_LEVELS]) and not self:vinePlantsOnly(px, pz, "arrière") then
            return (self:progressLevel(d, px, pz, "AR"))
        end
        -- [FP-FIN Capteur-progressif 1.5.9.0]
        if hit then
            local ox, oz, ux, uz = self:toolPose()
            local back = (self.geo ~= nil and self.geo.toolLen or 2) / 2 + GM.OBSTACLE_AHEAD
            local qx, qz = ox - ux * back, oz - uz * back
            -- [FP arracheuse-demi-tour-equerre] outil devant le véhicule (arracheuse, barre de coupe) : obstacle supposé
            -- derrière l'arrière du véhicule (comme rearRay), pas derrière l'outil
            local tx, tz, thx, thz = self:tractorPose()
            if (ox - tx) * thx + (oz - tz) * thz > 0 then
                local bx, bz = self:bodyEnd(-1)
                if bx ~= nil then
                    qx, qz = bx - thx * GM.OBSTACLE_AHEAD, bz - thz * GM.OBSTACLE_AHEAD
                end
            end
            if self:vinePlantsOnly(qx, qz, "arrière") then
                return nil
            end
            return { x = qx, z = qz, r = GM.OBSTACLE_RADIUS, what = "derrière" }
        end
        return nil
    end
    -- [FP-DEBUT Vigne-contact-piquet] (5/12 10:28, 1.6.4.0, vigne 249 ligne 2 : avant contre un piquet, « pieds de
    -- vigne vus, trajet libre de tout rang : il continue », poussait sans avancer) en vigne, objet à moins de VINE_STOP
    -- devant (contact) : obstacle réel, même pied de vigne ou piquet, jamais ignoré ; la suite (contournement, recul de
    -- dégagement) est celle des obstacles
    if self.opts ~= nil and self.opts.vineRows ~= nil then
        local okC, dc, cx, cz = pcall(self.frontRay, self, (self.geo ~= nil and self.geo.front or GM.FRONT))
        -- pieds de vigne et piquets comptés aussi (ignorés par le capteur progressif, 10:31 ligne 4 : AV « rien »)
        local pl = okC and self.rayPlant or nil
        if pl ~= nil and (dc == nil or pl.d < dc) then
            dc, cx, cz = pl.d, pl.x, pl.z
        end
        if okC and dc ~= nil and dc < GM.VINE_STOP and cx ~= nil then
            local nowC = g_time or 0
            if GM.sensorDebug() and nowC - (self.contactLogAt or -1e9) >= 1000 then
            self.contactLogAt = nowC
            print(string.format("[FP-Plan] %s : vigne : contact devant à %.2f m en (%.1f, %.1f) : obstacle, même pied de vigne",
                tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), dc, cx, cz))
            end
            return { x = cx, z = cz, r = GM.PROG_RADIUS, contact = true, what = string.format("contact devant (%.2f m, capteur)", dc) }
        end
    end
    -- [FP-FIN Vigne-contact-piquet]
    local s = ad.sensors
    if s ~= nil then
        if s.frontSensorDynamicShort ~= nil and AutoDrive.getSetting("enableTrafficDetection") >= 1 then
            hit = safe(s.frontSensorDynamicShort.pollInfo, s.frontSensorDynamicShort) == true
        end
        if not hit and s.frontSensor ~= nil then
            hit = safe(s.frontSensor.pollInfo, s.frontSensor) == true
        end
    end
    if not hit then
        -- [FP-DEBUT Capteur-sans-AD]
        -- (3/12 20h44, 1.6.0.2, vigne 249 bout sud-ouest : chemin de secours à travers le muret, le 207 l'a touché
        -- sans aucun arrêt ni « capteur progressif » au journal : le capteur d'AutoDrive ne l'a pas vu, nos rayons ne
        -- tournaient qu'après lui) nos rayons tournent toujours (cache PROG_RAY_MS) : objet dans les niveaux (moins
        -- de 5 m) = vitesse plafonnée ou arrêt, même sans le capteur d'AutoDrive
        local okR, d, px, pz = pcall(self.frontRay, self, (self.geo ~= nil and self.geo.front or GM.FRONT))
        if okR and d ~= nil and d < GM.PROG.AV.bounds[GM.PROG_LEVELS] and not self:vinePlantsOnly(px, pz, "avant") then
            return (self:progressLevel(d, px, pz, "AV"))
        end
        -- [FP-FIN Capteur-sans-AD]
        return nil
    end
    local cdm = ad.collisionDetectionModule
    local other = cdm ~= nil and safe(cdm.getDetectedVehicle, cdm) or nil
    local x, z, hx, hz = self:tractorPose()
    local front = (self.geo ~= nil and self.geo.front or GM.FRONT) + GM.OBSTACLE_AHEAD
    local own = self:isOwnUnloaderAhead(other, other == nil and x + hx * front or nil, z + hz * front)
    if own ~= nil then
        local now = g_time or 0
        if self.ownLogAt == nil or now - self.ownLogAt > 10000 then
            self.ownLogAt = now
            print(string.format("[FP-Plan] %s : %s devant ou a cote est sa propre benne (Décharger moissonneuse) : pas un obstacle",
                tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), tostring(own.getName ~= nil and safe(own.getName, own) or "?")))
        end
        return nil
    end
    if other ~= nil then
        local ox, oz, r = vehiclePos(other)
        if ox ~= nil then
            return { x = ox, z = oz, r = r, what = "véhicule" }
        end
    end
    -- [FP-DEBUT Capteur-progressif 1.5.9.0]
    -- (3/12, vigne 249 bout ouest, 1.5.8.8 : muret vu « obstacle fixe vers (848, 353) », le joueur est passé 1,5 m
    -- devant sans toucher) le capteur d'AutoDrive ne donne pas de position : obstacle supposé à OBSTACLE_AHEAD (4 m)
    -- devant l'avant, rayon 2 m, soit environ 3 m plus loin que l'objet. Capteur progressif par niveaux : rayons vers
    -- l'avant (GM:frontRay) donnent la distance de l'objet ; PROG_LEVELS niveaux (GM.PROG.AV / AR) : niveau 1 (0 à
    -- 0,25 m) = arrêt, obstacle posé au point touché (rayon PROG_RADIUS) ; niveaux 2 à 7 = vitesse plafonnée
    -- GM.PROG[label].kmh[niveau] ; au-delà : plafond du dernier niveau. Rien trouvé par les rayons : comme avant.
    if other == nil then
        local d, px, pz = self:frontRay(front - GM.OBSTACLE_AHEAD)
        d = self:frontCoupled(d)
        if d ~= nil and not self:vinePlantsOnly(px, pz, "avant") then
            return (self:progressLevel(d, px, pz, "AV"))
        end
    end
    -- [FP-FIN Capteur-progressif 1.5.9.0]
    if other == nil then
        local plants, crosswise = self:vinePlantsOnly(x + hx * front, z + hz * front, "avant")
        if plants then
            return nil
        end
        if crosswise then
            return { x = x + hx * front, z = z + hz * front, r = GM.OBSTACLE_RADIUS, what = "pieds de vigne", vinePlants = true }
        end
    end
    return { x = x + hx * front, z = z + hz * front, r = GM.OBSTACLE_RADIUS, what = "devant" }
end

-- (01/12, parcelle 249, 1.5.1.8 : demi-tour-recul vers le rang 3, « obstacle devant » toutes les 2 s en entrant dans
-- le couloir) vigne : le capteur du jeu voit les pieds de vigne au bout du rang ; true si, au point supposé de
-- l'obstacle, la sonde des obstacles fixes sans les pieds de vigne (FPPlanBorder.obstacleAt) ne trouve rien. Les rangs
-- sont tenus par le tracé (au centimètre) ; muret, poteau, arbre et véhicules restent des obstacles.
GM.VINE_PROBE_HALF = 1.5
GM.VINE_VEHICLE_MARGIN = 2.5 -- m de plus autour du point pour un autre véhicule

-- true si un point de l'emprise d'un autre véhicule (pas de son propre attelage) est à moins de r de (px, pz)
function GM:otherVehicleNear(px, pz, r)
    if g_currentMission == nil or g_currentMission.vehicleSystem == nil then
        return false
    end
    local v = self.vehicle
    local myRoot = v.getRootVehicle ~= nil and safe(v.getRootVehicle, v) or v
    for _, o in pairs(g_currentMission.vehicleSystem.vehicles or {}) do
        local root = o.getRootVehicle ~= nil and safe(o.getRootVehicle, o) or o
        if o ~= v and root ~= myRoot and o.isDeleted ~= true then
            for _, p in ipairs(footprint(o) or {}) do
                if (p.x - px) ^ 2 + (p.z - pz) ^ 2 <= r * r then
                    return true
                end
            end
        end
    end
    return false
end
function GM:vinePlantsOnly(px, pz, side)
    if self.opts == nil or self.opts.vineRows == nil or FPPlanBorder == nil or FPPlanBorder.obstacleAt == nil then
        return false
    end
    -- (01/12, vigne 249 : reprise en travers des bouts de rang, « rien d'autre que des pieds de vigne : pas un
    -- obstacle », tracteur planté dans le rang) pieds de vigne ignorés SEULEMENT tracteur dans l'axe d'un couloir ;
    -- en travers ou hors couloir, un pied de vigne reste un obstacle
    if FPPlanVines == nil or FPPlanVines.inLane == nil then
        return false
    end
    local ok, what = pcall(FPPlanBorder.obstacleAt, px, pz, GM.VINE_PROBE_HALF, nil, true)
    if not ok or what ~= nil then
        return false
    end
    -- la sonde ne voit pas les véhicules : un engin (hors son propre attelage) près du point reste un obstacle
    if self:otherVehicleNear(px, pz, GM.VINE_PROBE_HALF + GM.VINE_VEHICLE_MARGIN) then
        return false
    end
    -- seulement des pieds de vigne, tracteur pas dans l'axe : 2e retour true = il doit se repositionner
    local tx, tz, thx, thz = self:tractorPose()
    if not self.vineGateArmed and not FPPlanVines.inLane(self.opts.vineRows, tx, tz, thx, thz) then
        return false, true
    end
    local now = g_time or 0
    if self.vineLogAt == nil or now - self.vineLogAt > 10000 then
        self.vineLogAt = now
        print(string.format("[FP-Plan] %s : capteur %s : rien d'autre que des pieds de vigne en (%.1f, %.1f) : pas un obstacle",
            tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), tostring(side), px, pz))
    end
    return true
end

-- arrêté sans raison connue : obstacle supposé devant (ou derrière)
function GM:stuckObstacle(reverse)
    if reverse then
        local ox, oz, ux, uz = self:toolPose()
        -- [FP Capteur-recul-articulee] machine articulée : derrière sa partie arrière
        local body = self:rearBody()
        if body ~= nil then
            local tx, tz, thx, thz = self:tractorPose()
            if (ox - tx) * thx + (oz - tz) * thz > 0 then
                return { x = body.ex - body.hx, z = body.ez - body.hz, r = GM.OBSTACLE_RADIUS, what = "bloqué en recul" }
            end
        end
        -- [FP Capteur-recul-vraie-largeur] machine à roues folles (Ventor, outil loin devant) : l'objet est derrière la
        -- machine, pas derrière la coupe (24/12 19:06:29 : supposé 4 m devant elle)
        if self:steerTwist() ~= nil then
            local tx, tz, thx, thz = self:tractorPose()
            local bx, bz = self:bodyEnd(-1)
            if bx ~= nil and (ox - tx) * thx + (oz - tz) * thz > 0 then
                return { x = bx - thx, z = bz - thz, r = GM.OBSTACLE_RADIUS, what = "bloqué en recul" }
            end
        end
        return { x = ox - ux * 3, z = oz - uz * 3, r = GM.OBSTACLE_RADIUS, what = "bloqué en recul" }
    end
    local x, z, hx, hz = self:tractorPose()
    local front = (self.geo ~= nil and self.geo.front or GM.FRONT) + 2
    return { x = x + hx * front, z = z + hz * front, r = GM.OBSTACLE_RADIUS, what = "bloqué" }
end
