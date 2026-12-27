-- [morceau] Field : limites du champ, culture et balles. Suite de WindrowBaleTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADWindrowBaleTask = nil end -- [morceau]
local fpp = FarmPilotParts.WindrowBaleTask -- [morceau]
local normalize, dist2, rightOf, segDist = fpp.normalize, fpp.dist2, fpp.rightOf, fpp.segDist -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Champ, culture, balles
-- ------------------------------------------------------------------------------------------------------------
function ADWindrowBaleTask:fieldNumberAt(x, z)
    local f = ADAutonomousManager.fieldAt(x, z)
    local n = f ~= nil and ADAutonomousManager.fieldNumber(f) or nil
    return n, f ~= nil
end

-- (17/11) réglage « champ : strict » d'AutoDrive (comme le chercheur de chemin) : la presse ne quitte jamais le champ
function ADWindrowBaleTask:isStrict()
    if AutoDrive == nil or AutoDrive.getSetting == nil then
        return false
    end
    local ok, v = FarmPilotCall(AutoDrive.getSetting, "restrictToField", self.vehicle)
    return ok and v == "strict"
end

-- (17/11) sol de champ sous ce point (lecture du jeu, AutoDrive.checkIsOnField, celle de la carte du chercheur de
-- chemin) : l'herbe d'une parcelle est rendue comme le champ par le numéro de parcelle, pas par le sol ; illisible = oui
function ADWindrowBaleTask:fieldGround(x, z)
    if AutoDrive == nil or AutoDrive.checkIsOnField == nil then
        return true
    end
    local ok, on = FarmPilotCall(AutoDrive.checkIsOnField, x, 0, z)
    return not ok or on == true
end

-- point permis : sur le champ de la tâche (sans culture debout), ou (marge permise) hors de tout champ à moins de
-- EDGE_MARGIN m du champ ; jamais sur un autre champ. (17/11) Champ strict : pas de marge, et sol de champ seulement
-- (pas l'herbe de la parcelle)
function ADWindrowBaleTask:pointAllowed(x, z, margin)
    if next(self.fieldSet) == nil then
        return true
    end
    if self.strict then
        margin = false
    end
    local n, anyField = self:fieldNumberAt(x, z)
    if n ~= nil and self.fieldSet[tonumber(n) or n] == true then
        if self.strict and not self:fieldGround(x, z) then
            return false
        end
        return not self:hasCrop(x, z)
    end
    if anyField or not margin then
        return false
    end
    if ADBaleLoaderManager ~= nil and ADBaleLoaderManager.edgeOfField ~= nil then
        local ok, edge = FarmPilotCall(ADBaleLoaderManager.edgeOfField, x, z, self.fieldSet, nil)
        return ok and edge == true
    end
    return false
end

-- point hors de tout champ
function ADWindrowBaleTask:offFields(x, z)
    local _, anyField = self:fieldNumberAt(x, z)
    return not anyField
end

-- (18/11) point du bord : 0 sur le sol du champ de la tâche ; sinon distance (m) jusqu'au sol du champ, cherchée vers
-- (inX, inZ) (un point sur le champ : l'andain) tous les EDGE_SEARCH m jusqu'à EDGE_GRASS m (math.huge au-delà) ;
-- nil et la raison sur un autre champ
function ADWindrowBaleTask:edgeOff(x, z, inX, inZ)
    if next(self.fieldSet) == nil then
        return 0
    end
    local n, anyField = self:fieldNumberAt(x, z)
    local mine = n ~= nil and self.fieldSet[tonumber(n) or n] == true
    if mine and self:fieldGround(x, z) then
        return 0
    end
    if not mine and anyField then
        return nil, "un autre champ"
    end
    local len = dist2(x, z, inX, inZ)
    if len < 0.01 then
        return math.huge
    end
    local ux, uz = (inX - x) / len, (inZ - z) / len
    local step = ADWindrowBaleTask.EDGE_SEARCH
    local d = step
    while d <= math.min(len, ADWindrowBaleTask.EDGE_GRASS + step) + 1e-6 do
        local qx, qz = x + ux * d, z + uz * d
        local n2 = self:fieldNumberAt(qx, qz)
        if n2 ~= nil and self.fieldSet[tonumber(n2) or n2] == true and self:fieldGround(qx, qz) then
            return d
        end
        d = d + step
    end
    return math.huge
end

-- (18/11) ensemble en (x, z), sens (hx, hz), demi-largeur w (milieu et deux côtés) : le plus loin hors du sol du champ
-- (m) et ce point ; nil, la raison et le point sur un autre champ
function ADWindrowBaleTask:poseOff(x, z, hx, hz, w, inX, inZ)
    local sx, sz = rightOf(hx, hz)
    local worst, wx, wz = 0, x, z
    for _, k in ipairs({ 0, 1, -1 }) do
        local qx, qz = x + sx * w * k, z + sz * w * k
        local off, why = self:edgeOff(qx, qz, inX, inZ)
        if off == nil then
            return nil, why, qx, qz
        end
        if off > worst then
            worst, wx, wz = off, qx, qz
        end
    end
    return worst, nil, wx, wz
end

-- (18/11) raison si l'ensemble (x, z, sens hx, hz, demi-largeur w) ne va pas sur l'herbe du bord (champ strict) ; nil
-- s'il va. who : « le tracteur », « la presse »
function ADWindrowBaleTask:edgeWhy(who, x, z, hx, hz, w, inX, inZ)
    local off, why, px, pz = self:poseOff(x, z, hx, hz, w, inX, inZ)
    if off == nil then
        return string.format("%s irait sur %s en (%.0f, %.0f)", who, tostring(why), px, pz), px, pz, nil
    end
    if off > ADWindrowBaleTask.EDGE_GRASS then
        return string.format("%s sortirait du champ de plus de %.0f m en (%.0f, %.0f)", who, ADWindrowBaleTask.EDGE_GRASS, px, pz), px, pz, off
    end
    return nil, px, pz, off
end

-- culture debout sous ce point (carte des cultures du chercheur de chemin) ; inconnue = pas de culture
function ADWindrowBaleTask:hasCrop(x, z)
    if PathFinderModule == nil or PathFinderModule.getMapCropAt == nil then
        return false
    end
    local ok, crop = FarmPilotCall(PathFinderModule.getMapCropAt, x, z)
    return ok and type(crop) == "number" and crop ~= 0
end

-- balles posées au champ (relues au plus tous les BALES_EVERY ms)
function ADWindrowBaleTask:bales()
    local now = g_time or 0
    if self.baleList ~= nil and now >= (self.baleTime or 0) and now - self.baleTime < ADWindrowBaleTask.BALES_EVERY then
        return self.baleList
    end
    local list = {}
    if ADBaleLoaderManager ~= nil and ADBaleLoaderManager.fieldBales ~= nil then
        local ok, l = FarmPilotCall(ADBaleLoaderManager.fieldBales, self.fieldSet)
        if ok and type(l) == "table" then
            list = l
        end
    end
    self.baleList, self.baleTime = list, now
    return list
end

-- (18/11) balles de la presse elle-même : au contact du tracteur ou de la presse, ou posées juste derrière elle (sur
-- la goulotte, OWN_BALE_BEHIND m au plus). Champ 52 : la presse coincée dans un coin refusait ses courbes de départ
-- et ses andains à cause de sa propre balle. behindNose : aussi toutes les balles derrière l'avant du tracteur (pour
-- le contrôle « balle devant sur la ligne », une balle derrière lui n'est jamais devant). Renvoie { [indice] = true }
function ADWindrowBaleTask:ownBales(bales, behindNose)
    local own = {}
    local geo = self.geo
    if geo == nil or bales == nil then
        return own
    end
    local tx, _, tz, hx, hz = self:tractorPose()
    local hitchBack = geo.hitchBack or 0
    local hitchX, hitchZ = tx - hx * hitchBack, tz - hz * hitchBack
    local fx, fz = tx + hx * geo.front, tz + hz * geo.front
    local rearX, rearZ
    if geo.rigid then
        rearX, rearZ = tx - hx * ((geo.behind or 0) + ADWindrowBaleTask.OWN_BALE_BEHIND), tz - hz * ((geo.behind or 0) + ADWindrowBaleTask.OWN_BALE_BEHIND)
    else
        local ux, uz = self:balerDir()
        local back = (geo.length or 0) + ADWindrowBaleTask.OWN_BALE_BEHIND
        rearX, rearZ = hitchX - ux * back, hitchZ - uz * back
    end
    local tHalf = geo.halfWidth + ADWindrowBaleTask.BALE_RADIUS + ADWindrowBaleTask.SWEEP_MARGIN
    local bHalf = geo.balerHalfWidth + ADWindrowBaleTask.BALE_RADIUS + ADWindrowBaleTask.SWEEP_MARGIN
    for i, c in ipairs(bales) do
        if segDist(c.x, c.z, fx, fz, hitchX, hitchZ) < tHalf or segDist(c.x, c.z, hitchX, hitchZ, rearX, rearZ) < bHalf then
            own[i] = true
        elseif behindNose and (c.x - fx) * hx + (c.z - fz) * hz < -ADWindrowBaleTask.BALE_RADIUS then
            own[i] = true
        end
    end
    return own
end

-- une balle dans le couloir (largeur halfWidth + rayon de balle) de a à b ; renvoie la balle et son abscisse
-- (18/11) skip : balles à ne pas compter (indices dans self:bales())
function ADWindrowBaleTask:baleInCorridor(ax, az, bx, bz, halfWidth, skip)
    local ux, uz = normalize(bx - ax, bz - az)
    local len = dist2(ax, az, bx, bz)
    local best, bestAlong = nil, math.huge
    for i, c in ipairs(self:bales()) do
        local rx, rz = c.x - ax, c.z - az
        local along = rx * ux + rz * uz
        if (skip == nil or not skip[i]) and along >= -ADWindrowBaleTask.BALE_RADIUS and along <= len + ADWindrowBaleTask.BALE_RADIUS
            and math.abs(rx * uz - rz * ux) < halfWidth + ADWindrowBaleTask.BALE_RADIUS and along < bestAlong then
            best, bestAlong = c, along
        end
    end
    return best, bestAlong
end

-- (17/11) objet fixe (arbre, souche, poteau, bâtiment) dans la boîte de a à b, demi-largeur halfWidth, de
-- OBSTACLE_GROUND à OBSTACLE_HEIGHT m au-dessus du sol (overlapBox, comme le chercheur de chemin) ; les véhicules (le
-- nôtre compris) et les balles (contrôlées à part) ne comptent pas. Renvoie le nom du premier objet, nil si rien
-- (18/11) ignore : objets (ids) à ne pas compter ; collect : table remplie avec les ids touchés
function ADWindrowBaleTask:obstacleOn(ax, az, bx, bz, halfWidth, ignore, collect)
    if overlapBox == nil or g_currentMission == nil or g_currentMission.terrainRootNode == nil then
        return nil
    end
    local dx, dz = bx - ax, bz - az
    local len = math.sqrt(dx * dx + dz * dz)
    if len < 0.1 then
        return nil
    end
    local terrain = g_currentMission.terrainRootNode
    local mx, mz = (ax + bx) / 2, (az + bz) / 2
    local okY, y = FarmPilotCall(getTerrainHeightAtWorldPos, terrain, mx, 1, mz)
    y = (okY and tonumber(y)) or 0
    local probe = { hits = 0 }
    probe.callback = function(pr, id)
        if id ~= 0 and id ~= terrain and not (ignore ~= nil and ignore[id]) then
            local object = nil
            if g_currentMission.getNodeObject ~= nil then
                local okO, o = FarmPilotCall(g_currentMission.getNodeObject, g_currentMission, id)
                object = okO and o or nil
            end
            local isBale = object ~= nil and Bale ~= nil and object.isa ~= nil and object:isa(Bale)
            if not isBale and (object == nil or object.rootVehicle == nil) then
                pr.hits = pr.hits + 1
                if collect ~= nil then
                    collect[id] = true
                end
                if pr.name == nil then
                    local okN, n = FarmPilotCall(function()
                        if object ~= nil and object.getName ~= nil then
                            return object:getName()
                        end
                        return getName ~= nil and getName(id) or nil
                    end)
                    pr.name = (okN and n ~= nil) and tostring(n) or tostring(id)
                end
            end
        end
        return true
    end
    local h = ADWindrowBaleTask.OBSTACLE_HEIGHT
    local mask = AutoDrive ~= nil and AutoDrive.collisionMaskTerrain or nil
    FarmPilotCall(overlapBox, mx, y + ADWindrowBaleTask.OBSTACLE_GROUND + h / 2, mz, 0, math.atan2(-dz / len, dx / len), 0, len / 2, h / 2, halfWidth,
        "callback", probe, mask, true, true, true, true)
    if probe.hits > 0 then
        return probe.name or "objet"
    end
    return nil
end
