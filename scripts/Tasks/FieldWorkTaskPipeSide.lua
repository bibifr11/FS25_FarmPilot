-- [morceau] Side : bras de vidange, obstacle sur le côté et contact. Suite de FieldWorkTaskPipe.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTaskPipe = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTaskPipe -- [morceau]
local GM, safe, debugOn = fpp.GM, fpp.safe, fpp.debugOn -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]

-- [FP-DEBUT Capteur-distance-cote] (18/12, 1.7.2.2 Varitron 470 champ 56, arbres du bord : écart lancé sur une seule
-- lecture du bord, puis plus rien regardé pendant l'écart ni au retour sur la ligne, la machine finit dans les arbres
-- suivants) capteur de distance du côté du bras : rayons en travers de la machine, tous les SIDE_STEP m, de SIDE_BACK m
-- derrière le pied du bras jusqu'à SIDE_AHEAD m devant le bras, en bas, au milieu et en haut du bras. Chaque tronc
-- touché est gardé en mémoire (position au sol) : la mesure ne dépend plus d'une seule lecture et reste connue quand
-- la machine s'est décalée ou revient sur sa ligne.
function GM:pipeSideCb(id, x, y, z, distance)
    local keepName = self.pipeHitName
    self.pipeHitName = nil
    self:pipeCb(id)
    if self.pipeHitName ~= nil and distance ~= nil and (self.pipeSideDist == nil or distance < self.pipeSideDist) then
        self.pipeSideDist = distance
    end
    self.pipeHitName = keepName
    return true
end

function GM:pipeSideRay(x, y, z, dx, dz, len)
    self.pipeSideDist = nil
    if raycastAll ~= nil then
        raycastAll(x, y, z, dx, 0, dz, len, "pipeSideCb", self, self.pipeSideMask)
    elseif raycastClosest ~= nil then
        raycastClosest(x, y, z, dx, 0, dz, len, "pipeSideCb", self, self.pipeSideMask)
    end
    return self.pipeSideDist
end

function GM:pipeSideScan(bar, root, name)
    local FPp = FieldWorkTaskPipe
    local now = g_time or 0
    local rays = self.pipeSideRays
    if rays ~= nil and debugOn() and drawDebugLine ~= nil then
        for _, r in ipairs(rays) do
            local cr, cg, cb = GM.sensorColor("bras", r[7]) -- [FP Capteurs-familles]
            drawDebugLine(r[1], r[2], r[3], cr, cg, cb, r[4], r[5], r[6], cr, cg, cb)
        end
    end
    if now - (self.pipeSideAt or -1e9) < FPp.SIDE_MS or abs(self:speed()) < FPp.MIN_KMH or CollisionFlag == nil
        or (raycastAll == nil and raycastClosest == nil) then
        return
    end
    self.pipeSideAt = now
    self.pipeSideMask = (CollisionFlag.DEFAULT or 0) + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.TREE or 0) + (CollisionFlag.BUILDING or 0)
    local ex = bar[4]
    local side = ex >= 0 and 1 or -1
    local iz, ez = bar[3], bar[6]
    local reach = abs(ex) + FPp.BAR_HALF
    self.pipeSideSide, self.pipeSideReach = side, reach
    local zFrom = min(iz, ez) - FPp.SIDE_BACK
    -- (19/12, 1.7.2.6 : « retour pas encore mesuré (regardé 15 m sur 18) » à chaque essai, la machine restait décalée
    -- et zigzaguait) regardé SIDE_AHEAD m devant le bras : couvre tout le retour sur la ligne
    local zTo = max(iz, ez) + FPp.BAR_HALF + FPp.SIDE_AHEAD
    local len = reach + FPp.CROWN + FPp.SIDE_EXTRA
    local yBar = (bar[2] + bar[5]) / 2
    -- (19/12 : marge de 30 cm au bord) rayons en bas, au milieu et en haut du bras : bord de l'obstacle à toute la
    -- hauteur que le bras balaie ; plus bas (muret, clôture que le bras survole) ne compte pas
    local hyB = FPp.BAR_HALF_Y + abs(bar[5] - bar[2]) / 2
    local heights = { yBar - hyB, yBar, yBar + hyB }
    if self.pipeRaised ~= nil and self:pipeRaised() then
        heights = { yBar - hyB, yBar - hyB / 2, yBar, yBar + hyB / 2, yBar + hyB } -- [FP Capteur-bras-suit] bras relevé : plus haut, plus de rayons
    end
    local x0 = 0.3
    local dx, _, dz = localDirectionToWorld(root, side, 0, 0)
    local dl = sqrt(dx * dx + dz * dz)
    if dl < 1e-6 then
        return
    end
    dx, dz = dx / dl, dz / dl
    local pts = self.pipeSidePts or {}
    self.pipeSidePts = pts
    -- (19/12) rayons tirés seulement quand le bras passe au-dessus du bord : 1er tour de fourrière, puis tours suivants
    -- si la coupe ne couvre pas la portée du bras. Sondes au sol au bout du bras + couronne, le long du
    -- bras ; une sonde hors du champ de la machine = bras au bord. Lu sur le bord du champ (pas le cap de la machine) et
    -- gardé SIDE_HOLD_MS après (angles), et tant qu'un tronc en mémoire est à moins de SIDE_NEAR m
    local hot = self:pipeSideNearBorder(root, side, reach + FPp.CROWN, max(iz, ez), zTo)
    if hot then
        self.pipeSideHotAt = now
    end
    local mxx, _, mzz = getWorldTranslation(root)
    local near = false
    for _, p in pairs(pts) do
        if (p.x - mxx) ^ 2 + (p.z - mzz) ^ 2 < FPp.SIDE_NEAR ^ 2 then
            near = true
            break
        end
    end
    local active = hot or near or now - (self.pipeSideHotAt or -1e9) < FPp.SIDE_HOLD_MS
    if active ~= self.pipeSideActive then
        self.pipeSideActive = active
        if debugOn() then
            print(string.format("[FP-Capteur] %s : capteur de côté %s", name, active and "allumé (bras au-dessus du bord du champ)"
                or "coupé (bras au-dessus du champ déjà dégagé)"))
        end
    end
    if not active then
        -- rien à voir au-dessus du champ : zone comptée comme regardée (retour sur la ligne permis)
        local fx, _, fz = localToWorld(root, 0, (bar[2] + bar[5]) / 2, zTo)
        self.pipeSideFar = { x = fx, z = fz }
        self.pipeSideRays = nil
        self.pipeSideNearestNow = nil
        return
    end
    local newRays, nearest, nHit = {}, nil, 0
    -- rayons décalés d'un tiers de pas à chaque lecture : un tronc fin entre deux rayons est vu à la lecture suivante
    self.pipeSidePhase = ((self.pipeSidePhase or 0) + 1) % 3
    local z = zFrom + FPp.SIDE_STEP * self.pipeSidePhase / 3
    while z <= zTo + 1e-3 do
        local ox, oy, oz = localToWorld(root, side * x0, yBar, z)
        local best = nil
        for _, hy in ipairs(heights) do
            local rx, ry, rz = localToWorld(root, side * x0, hy, z)
            local d = self:pipeSideRay(rx, ry, rz, dx, dz, len)
            if d ~= nil and (best == nil or d < best) then
                best = d
            end
        end
        local hx, hz = ox + dx * (best or len), oz + dz * (best or len)
        newRays[#newRays + 1] = { ox, oy, oz, hx, oy, hz, best ~= nil }
        if best ~= nil then
            nHit = nHit + 1
            local d = x0 + best
            if nearest == nil or d < nearest then
                nearest = d
            end
            local g = FPp.SIDE_GRID
            local key = floor(hx / g) .. ":" .. floor(hz / g)
            if pts[key] == nil then
                self.pipeSideN = (self.pipeSideN or 0) + 1
            end
            pts[key] = { x = hx, z = hz, t = now }
        end
        z = z + FPp.SIDE_STEP
    end
    self.pipeSideRays = newRays
    local fx, _, fz = localToWorld(root, 0, yBar, zTo)
    self.pipeSideFar = { x = fx, z = fz } -- bout de la zone regardée, sur l'axe
    -- oubli : vieux, loin, ou trop nombreux (les plus vieux d'abord)
    local mx, _, mz = getWorldTranslation(root)
    local n = 0
    for k, p in pairs(pts) do
        if now - p.t > FPp.SIDE_KEEP_MS or (p.x - mx) ^ 2 + (p.z - mz) ^ 2 > FPp.SIDE_KEEP_DIST ^ 2 then
            pts[k] = nil
        else
            n = n + 1
        end
    end
    while n > FPp.SIDE_MAX do
        local oldK, oldT = nil, nil
        for k, p in pairs(pts) do
            if oldT == nil or p.t < oldT then
                oldK, oldT = k, p.t
            end
        end
        pts[oldK] = nil
        n = n - 1
    end
    self.pipeSideCount = n
    self.pipeSideNearestNow = nearest
    if debugOn() and now - (self.pipeSideLogAt or -1e9) >= FPp.LOG_MS then
        self.pipeSideLogAt = now
        print(string.format("[FP-Capteur] %s : capteur de côté (%s) : %d rayons sur %.0f m, %d touchent, plus proche à %s de l'axe (bout du bras à %.1f m), %d troncs en mémoire",
            name, side > 0 and "gauche" or "droite", #newRays, zTo - zFrom, nHit,
            nearest ~= nil and string.format("%.1f m", nearest) or "rien", reach, n))
    end
end

-- bras au-dessus du bord : une sonde au sol à « lat » m de l'axe (côté du bras), de z0 à z1 (repère de la machine),
-- hors du champ où est la machine
function GM:pipeSideNearBorder(root, side, lat, z0, z1)
    if FPPlanBorder == nil or FPPlanBorder.fieldAt == nil then
        return true
    end
    local mx, _, mz = getWorldTranslation(root)
    local here = FPPlanBorder.fieldAt(mx, mz)
    if here == nil then
        return true
    end
    local n = FieldWorkTaskPipe.SIDE_PROBES
    for i = 0, n - 1 do
        local z = z0 + (z1 - z0) * i / max(n - 1, 1)
        local px, _, pz = localToWorld(root, side * lat, 0, z)
        if FPPlanBorder.fieldAt(px, pz) ~= here then
            return true
        end
    end
    return false
end

-- tronc en mémoire le plus proche de l'axe dans la boîte [xIn, xOut] x [z0, z1] (repère de la machine, côté du bras) :
-- x, z dans ce repère et nombre de troncs dans la boîte ; nil si aucun
function GM:pipeSideNearest(root, side, xIn, xOut, z0, z1)
    local pts = self.pipeSidePts
    if pts == nil or worldToLocal == nil then
        return nil
    end
    local _, ry, _ = getWorldTranslation(root)
    local bx, bz, n = nil, nil, 0
    for _, p in pairs(pts) do
        local lx, _, lz = worldToLocal(root, p.x, ry, p.z)
        lx = lx * side
        if lx >= xIn - 1e-3 and lx <= xOut and lz >= z0 and lz <= z1 then
            n = n + 1
            if bx == nil or lx < bx then
                bx, bz = lx, lz
            end
        end
    end
    return bx, bz, n
end

-- pour l'écart (FieldWorkTaskFieldAvoid) : place libre pour le bras quand l'axe de la machine suit le segment A -> B.
-- Renvoie la marge (m) entre le bout du bras et le tronc le plus gênant du côté du bras (négative = le bras touche,
-- nil = rien en mémoire de ce côté), puis x, z de ce tronc, le nombre de troncs regardés, et la distance depuis A
-- (le long de A -> B) jusqu'où le capteur a déjà regardé : au-delà, rien n'est connu, donc pas libre. lead : m dont le bras
-- est devant le point A/B (le tronc compte s'il est à côté du bras pendant le trajet) ; side : côté du bras (+1 gauche,
-- -1 droite), sinon celui lu au dernier passage.
function GM:pipeLineClearance(ax, az, bx, bz, lead, side)
    local pts = self.pipeSidePts
    local reach = self.pipeSideReach
    side = side or self.pipeSideSide
    if pts == nil or reach == nil or side == nil then
        return nil
    end
    local ux, uz = bx - ax, bz - az
    local L = sqrt(ux * ux + uz * uz)
    if L < 1e-3 then
        ux, uz, L = 0, 0, 0
    else
        ux, uz = ux / L, uz / L
    end
    -- côté gauche de la direction (x local +1 = gauche dans le repère du jeu : normale (uz, -ux))
    local nx, nz = uz * side, -ux * side
    lead = lead or 0
    local FPp = FieldWorkTaskPipe
    local best, wx, wz, n = nil, nil, nil, 0
    for _, p in pairs(pts) do
        local u = (p.x - ax) * ux + (p.z - az) * uz - lead
        local s = (p.x - ax) * nx + (p.z - az) * nz
        if u >= -FPp.CROWN and u <= L + FPp.CROWN and s > 0 and s <= reach + FPp.CROWN + FPp.SIDE_EXTRA then
            n = n + 1
            local c = s - reach
            if best == nil or c < best then
                best, wx, wz = c, p.x, p.z
            end
        end
    end
    local seen = nil
    if self.pipeSideFar ~= nil then
        seen = (self.pipeSideFar.x - ax) * ux + (self.pipeSideFar.z - az) * uz - lead
    end
    return best, wx, wz, n, seen
end
-- [FP-FIN Capteur-distance-cote]

-- à chaque image de conduite : contact du bras sorti -> rentré ; place du bras libre -> ressorti
function GM:pipeContactUpdate()
    if not FieldWorkTaskPipe.ON or self.pipeIsOut == nil or (self.opts ~= nil and self.opts.vineRows ~= nil) then
        return
    end
    local now = g_time or 0
    if now - (self.pipeCheckAt or -1e9) < FieldWorkTaskPipe.CHECK_MS and not debugOn() then
        return
    end
    self.pipeCheckAt = now
    local name = tostring(self.vehicle ~= nil and self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?")
    local hold = self.pipeHold
    if hold ~= nil then
        -- bras rentré par un contact : gardé rentré, place du bras sorti relue
        if self:pipeIsOut() then
            self:pipeSetRaw(false)
        end
        if not hold.checked and now - hold.at >= 1000 then
            hold.checked = true -- [FP Bras-vidange-ecart] le jeu a-t-il rentré le bras ?
            print(string.format("[FP-Plan] %s : bras de vidange : 1 s après l'ordre de rentrer : %s", name, self:pipeStateText()))
        end
        local hit = self:pipeBarHit(hold.bar, hold.root, { 0, 0.6, 1 })
        if hit ~= nil then
            hold.freeAt = nil
        else
            hold.freeAt = hold.freeAt or now
            if now - hold.freeAt >= FieldWorkTaskPipe.FREE_MS then
                self.pipeHold = nil
                print(string.format("[FP-Plan] %s : bras de vidange : place libre depuis %.1f s, %s", name, (now - hold.freeAt) / 1000,
                    self.pipeWanted and "goulotte ressortie" or "goulotte laissée rentrée (plus demandée)"))
                if self.pipeWanted then
                    self:pipeSetRaw(true)
                end
            end
        end
        return
    end
    if not self:pipeIsOut() then
        if debugOn() then -- [FP Capteur-boite-buse] boîte qui suit le tapis pendant qu'il bouge (dessin seul)
            local bm, rm = self:pipeBar()
            if bm ~= nil then
                self:pipeTapisDraw(self:pipeTapisBox(bm, rm), GM.sensorColor("machine")) -- [FP Capteurs-familles]
            end
        end
        return
    end
    local bar, root = self:pipeBar()
    if bar == nil then
        return
    end
    local hit = self:pipeBarHit(bar, root, GM.SENSOR_COLORS.machine) -- [FP Capteurs-familles]
    if debugOn() then
        local lx, ly, lz = localToWorld(root, bar[4], bar[5] + 0.5, bar[6])
        GM.sensorLabel(self.vehicle, "bras", lx, ly, lz, string.format("Bras : %.1f m de haut", bar[5]), "machine", hit ~= nil)
    end
    self:pipeSideScan(bar, root, name) -- [FP Capteur-distance-cote] aussi pendant l'écart et au retour sur la ligne
    if hit == nil then
        self:pipeAheadUpdate(bar, root, name) -- [FP Bras-vidange-ecart]
    end
    if debugOn() and now - (self.pipeLogAt or -1e9) >= FieldWorkTaskPipe.LOG_MS then
        self.pipeLogAt = now
        print(string.format("[FP-Capteur] %s : bras de vidange sorti, barre de %.1f m (+%.1f m couronne) : %s", name,
            sqrt((bar[4] - bar[1]) ^ 2 + (bar[6] - bar[3]) ^ 2), FieldWorkTaskPipe.CROWN or 0, hit ~= nil and ("contact " .. tostring(hit)) or "rien")
            .. string.format(" ; pied à %.1f m de l'axe et %.1f m de haut, bout à %.1f m et %.1f m%s", abs(bar[1]), bar[2], abs(bar[4]), bar[5],
                self.pipeFold ~= nil and (self.pipeFoldArm ~= nil and ", bras relevé" or ", tapis replié (place dépliée lue)") or "")) -- [FP Capteur-bras-suit]
    end
    -- [FP Bras-vidange-ecart] (16/12, 1.7.1.1 : Varitron 470 « bras état 1 (visé 1, 1 états) » : le tapis n'a qu'un
    -- état dans le jeu, il ne se rentre pas) bras à un seul état : pas d'ordre de rentrer, seul l'écart le protège
    local hv = self.harvester ~= nil and self:harvester() or nil
    local spp = hv ~= nil and hv.spec_pipe or nil
    local nStates = spp ~= nil and tonumber(spp.numStates or (type(spp.pipeStates) == "table" and #spp.pipeStates)) or nil
    if hit ~= nil and nStates ~= nil and nStates <= 1 then
        -- [FP arracheuse-repli-tapis] tapis replié par FarmPilot (FieldWorkTaskPipeFold.lua) : rien de plus ici
        if self.pipeFoldAble ~= nil and self:pipeFoldAble() then
            return
        end
        if now - (self.pipeOneLogAt or -1e9) >= 2000 then
            self.pipeOneLogAt = now
            print(string.format("[FP-Plan] %s : bras de vidange : contact avec %s, bras à un seul état dans le jeu (ne se rentre pas) : pas d'ordre de repli", name, tostring(hit)))
        end
        return
    end
    if hit ~= nil and abs(self:speed()) >= FieldWorkTaskPipe.MIN_KMH then
        self.pipeHold = { bar = bar, root = root, at = now }
        self.pipeWanted = true
        self:pipeSetRaw(false)
        print(string.format("[FP-Plan] %s : bras de vidange : contact avec %s : goulotte rentrée en roulant (%.1f km/h) ; %s", name, tostring(hit), abs(self:speed()), self:pipeStateText()))
    end
end

local baseSetPipe = GM.setPipe
if baseSetPipe ~= nil then
    -- commande directe (sans la retenue du contact)
    function GM:pipeSetRaw(open)
        return baseSetPipe(self, open)
    end

    -- la récolte demande le bras : retenu rentré tant que sa place touche
    function GM:setPipe(open)
        self.pipeWanted = open == true
        if open == true and self.pipeHold ~= nil and FieldWorkTaskPipe.ON then
            return
        end
        return baseSetPipe(self, open)
    end

    local baseDrive = GM.drive
    function GM:drive(dt, ...)
        local ok, err = pcall(self.pipeContactUpdate, self)
        if not ok and not self.pipeErrLogged then
            self.pipeErrLogged = true
            print(string.format("[FP-Plan] bras de vidange : erreur du capteur de contact (%s)", tostring(err)))
        end
        return baseDrive(self, dt, ...)
    end
end

