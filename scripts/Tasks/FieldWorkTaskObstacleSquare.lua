-- [morceau] Square : demi-tour simulé et zones interdites. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T = fpp.F, fpp.T -- [morceau]
T.Y_DS = 0.4                 -- m : pas de la simulation
T.Y_LA = 1.5                 -- m : visée de l'arracheur sur l'axe du rang (entrée)
T.E_FWD_K = { 1.3, 1.15, 1 }  -- virage avant pris plus large que le braquage maxi quand la place le permet (le plus large d'abord)
T.E_PRE_MAX = 14             -- m : avance droite au plus avant le 1er virage
T.E_RHO = 1.15               -- recul braqué prévu à 1,15 x le rayon mini (marge si la machine braque moins que prévu)
T.E_GAP = 0.5                -- m : arracheur arrêté à 0,5 m avant le début du rang
T.E_REV_MAX = 30             -- m : recul braqué au plus
T.E_BACK_MAX = 15            -- m : recul droit au plus
T.E_DONE = math.rad(1)       -- virage / recul fini à 1° du cap visé
T.E_PREFIX_BACK = 1.0        -- m : arrêt avant un obstacle connu, pour un demi-tour en deux temps
T.E_ZONE_R = 0.5             -- m : zone d'un obstacle du champ, au-delà de son rayon (voir yZoneList)
T.Y_WHEEL_IN = 0.3           -- m : milieu des roues à 0,3 m en dedans du bord de la machine
T.Y_IN = 10                  -- m d'arracheur dans le rang avant de rendre la main au suivi du rang

-- simulation : repère plan (x, y = -z du jeu), cap « gauche positive » (F.heading)
local function yCopy(s)
    return { x = s.x, y = s.y, th = s.th }
end

local function yMove(s, d, k)
    s.th = s.th + d * k
    s.x = s.x + d * math.cos(s.th)
    s.y = s.y + d * math.sin(s.th)
end

-- point à d m devant le point de conduite, sur l'axe du rang suivant : a (0 = début du rang, + = dans le rang), écart
local function yRow(Y, s, d)
    d = d or Y.fc
    local dx = s.x + d * math.cos(s.th)
    local dy = s.y + d * math.sin(s.th)
    local rx, ry = dx - Y.sx, dy - Y.sy
    return rx * Y.ux + ry * Y.uy, -rx * Y.uy + ry * Y.ux, dx, dy
end

-- cap de la machine par rapport à l'axe du rang suivant (gauche positive)
local function yPsi(Y, s)
    return F.wrap(s.th - math.atan2(Y.uy, Y.ux))
end

-- braquage (-1..1, + = roues à gauche) qui mène le milieu de la zone de travail sur l'axe du rang
local function yFrac(Y, s)
    local a, _, dx, dy = yRow(Y, s)
    local tx, ty = Y.sx + Y.ux * (a + T.Y_LA), Y.sy + Y.uy * (a + T.Y_LA)
    local ang = F.clamp(F.wrap(math.atan2(ty - dy, tx - dx) - s.th), -1.4, 1.4)
    return F.clamp(math.tan(ang) / Y.fc * Y.R, -1, 1)
end

-- écart du point de conduite à l'axe à la fin d'un recul braqué au rayon rho jusqu'à être droite dans l'axe
local function eRevEnd(Y, s, rho)
    local _, e = yRow(Y, s, 0)
    local psi = yPsi(Y, s)
    local sg = psi >= 0 and 1 or -1
    return e - sg * rho * (1 - math.cos(psi)), psi, sg, e
end

-- enfoncement (m) de la machine (rectangle avant fm, arrière rear, demi-largeur half, marge mg) dans la zone z ;
-- <= 0 : dehors
local function yZonePen(Y, s, z, mg)
    local c, sn = math.cos(s.th), math.sin(s.th)
    local dx, dy = z.x - s.x, -z.z - s.y
    local a = dx * c + dy * sn
    local b = -dx * sn + dy * c
    local ea = math.max(0, a - ((Y.front or Y.fm) + mg), -(Y.rear + mg) - a)
    local eb = math.max(0, math.abs(b) - (Y.half + mg))
    return (z.radius or 1) - math.sqrt(ea * ea + eb * eb)
end
T.yZonePen = yZonePen

-- zones vues par ce demi-tour : celles du champ (sauf celles posées par un recalcul de ce demi-tour, remplacées par
-- la zone au point touché par le capteur, Y.hz)
-- Les zones du champ sont centrées sur le point touché avec la marge des autres calculs (ZONE_MARGIN) : ici rayon
-- ramené à E_ZONE_R au-delà de l'objet (la marge du calcul s'ajoute), sinon un arbre vu au demi-tour d'avant bouche
-- les suivants
local function yZoneList(Y)
    local t = {}
    Y.zd = Y.zd or {}
    for _, z in ipairs(Y.zones or {}) do
        if Y.skip == nil or not Y.skip[z] then
            local d = Y.zd[z]
            if d == nil then
                local r = (z.radius or 1) - (T.ZONE_MARGIN or 1.5) + T.E_ZONE_R
                d = { x = z.x, z = z.z, radius = math.max(T.E_ZONE_R, math.min(z.radius or 1, r)) }
                Y.zd[z] = d
            end
            t[#t + 1] = d
        end
    end
    for _, z in ipairs(Y.hz or {}) do
        t[#t + 1] = z
    end
    for _, z in ipairs(Y.rz or {}) do -- [FP arracheuse-demi-tour-radar] objets vus par le radar
        if not (Y.noEngin and z.kind == "engin") then -- [FP arracheuse-attend-engin] essai à blanc sans les engins
            t[#t + 1] = z
        end
    end
    return t
end

-- machine permise : coins de la machine (arracheur compris) sur le champ (contour, bordure permise, Strict compris,
-- marge mg du calcul), hors des obstacles vus (zones) ; roues jamais sur la culture pas encore arrachée (l'arracheur
-- levé passe au-dessus) ; permis : le couloir du rang qu'elle vient de finir (machine plus large que le rang) et, à
-- l'entrée (entering), le rang où elle entre ; sinon seulement son tout début
function T:yOk(Y, s, entering, mg)
    local io = self.io
    local c, sn = math.cos(s.th), math.sin(s.th)
    mg = mg or 0
    for _, off in ipairs({ Y.fieldFront or Y.front or Y.fm, 0, -Y.rear }) do
        for _, q in ipairs({ -Y.half, Y.half }) do
            local qm = q + (q > 0 and mg or -mg)
            local om = off < 0 and off - mg or off
            local xm, ym = s.x + om * c - qm * sn, s.y + om * sn + qm * c
            if io.onField ~= nil and not self:rootFieldFree(Y) and not io:onField(xm, -ym) then -- [FP arracheuse-demi-tour-fourriere]
                return false, "hors du champ"
            end
        end
    end
    -- obstacles connus : distance exacte du rectangle de la machine au cercle de la zone ; au départ d'un recalcul la
    -- machine peut déjà être dans la zone (arrêtée au capteur) : seulement refusé si elle s'y enfonce
    for _, z in ipairs(yZoneList(Y)) do
        local p0 = Y.pen0 ~= nil and Y.pen0[z] or -99
        local pen = yZonePen(Y, s, z, 0)
        if (p0 + mg > 0 and pen > p0 + 0.01) or (p0 + mg <= 0 and pen + mg > 0) then
            return false, "obstacle"
        end
    end
    -- roues : avant (point de conduite) et arrière, voie = largeur - T.Y_WHEEL_IN
    for _, off in ipairs({ 0, -Y.rearAxle }) do
        for _, q in ipairs({ -Y.half + T.Y_WHEEL_IN, Y.half - T.Y_WHEEL_IN }) do
            local x = s.x + off * c - q * sn
            local y = s.y + off * sn + q * c
            if io.pointAllowed ~= nil and not io:pointAllowed(x, -y) and not self:rootCropFree(Y, x, -y) then -- [FP arracheuse-demi-tour-fourriere]
                local rx, ry = x - Y.sx, y - Y.sy
                local a = rx * Y.ux + ry * Y.uy
                local lat = -rx * Y.uy + ry * Y.ux
                local inRow = a >= -0.5 and math.abs(lat) <= Y.rowHalf and (entering or a <= 0.3)
                local cx, cy = x - Y.cx, y - Y.cy
                local latc = -cx * Y.cuy + cy * Y.cux
                -- bord en biais : la culture d'à côté (que les roues chevauchent déjà le long du rang) finit plus loin
                local lim = Y.fm + 0.3 + (Y.dEnd or 0) * math.min(1, math.abs(latc) / math.max(1, math.abs(Y.latN or 3)))
                local inLane = cx * Y.cux + cy * Y.cuy <= lim and math.abs(latc) <= Y.half + 0.3
                if not inRow and not inLane then
                    return false, "culture"
                end
            end
        end
    end
    return true
end

-- un essai : avance droite pre, virage t1 vers side, droite le long du bord, recul braqué, recul droit, entrée.
-- Renvoie le plan (avec les tracés) ou nil, raison
-- c : { t1 = degrés du virage avant (0 : aucun), add = m ajoutés à l'avance calculée, side, fwdK = rayon du virage
-- avant / rayon mini, pre = avance (+) ou recul (-) droit imposé, from = pose de départ, rhoK = recul braqué / rayon mini }
function T:eSim(Y, c)
    local t1, side, from, rhoK = c.t1 or 0, c.side or Y.side, c.from, c.rhoK
    local Rf = Y.R * (c.fwdK or 1)
    local pre = c.pre or 0
    if c.pre == nil and from == nil then
        -- avance droite qui finit l'arracheur juste avant le début du rang (essai à blanc sans contrôle)
        local s0 = yCopy(Y.start)
        local th0 = s0.th
        while (s0.th - th0) * side < math.rad(t1) do
            yMove(s0, T.Y_DS, side / Rf)
        end
        local rho = Y.R * T.E_RHO
        local eEnd, psi = eRevEnd(Y, s0, rho)
        local sp = math.sin(psi)
        if math.abs(sp) < 0.3 then
            return nil, "cap"
        end
        yMove(s0, -eEnd / sp, 0)
        local _, psi2, sg = eRevEnd(Y, s0, rho)
        local n = 0
        while math.abs(psi2) > T.E_DONE and n < 200 do
            yMove(s0, -math.min(T.Y_DS, math.abs(psi2) * rho), sg / rho)
            psi2 = yPsi(Y, s0)
            n = n + 1
        end
        pre = math.max(0, yRow(Y, s0, Y.fk or Y.fm) + T.E_GAP + 0.2) + (c.add or 0)
        if pre > T.E_PRE_MAX + (Y.cropBack or 0) then -- [FP arracheuse-demi-tour-bord-biais] + recalage sur la culture
            return nil, "avance"
        end
    end
    local s = yCopy(from or Y.start)
    local paths = { efwd = {}, estr = {}, erev = {}, eback = {}, ein = {} }
    local dist = 0
    local function addPt(k)
        local t = paths[k]
        t[#t + 1] = { x = s.x, z = -s.y }
    end
    local function step(k, d, kk)
        yMove(s, d, kk)
        dist = dist + math.abs(d)
        addPt(k)
        return self:yOk(Y, s, k == "ein", c.mg or T.E_MARGIN)
    end
    addPt("efwd")
    -- c.stopAtZone : avance et virage simulés jusqu'à un obstacle connu ou le bord ; rend la pose E_PREFIX_BACK m avant
    local hist = {}
    local function prefix(why, preDone, th0)
        if not c.stopAtZone or (why ~= "obstacle" and why ~= "hors du champ") then
            return nil, why
        end
        local k = math.floor(T.E_PREFIX_BACK / T.Y_DS + 0.5)
        local hp = hist[#hist - k]
        if hp == nil then
            return nil, why
        end
        local pts = {}
        for i = 1, hp.n do
            pts[i] = paths.efwd[i]
        end
        return { prefix = true, pose = hp.s, pre = hp.pre, t1 = th0 ~= nil and math.deg((hp.s.th - th0) * side) or 0, side = side,
            fwdK = c.fwdK or 1, dist = hp.dist, paths = { efwd = pts } }
    end
    local function keep(preDone)
        hist[#hist + 1] = { s = yCopy(s), pre = preDone, dist = dist, n = #paths.efwd }
    end
    keep(0)
    local n = math.floor(math.abs(pre) / T.Y_DS + 0.5)
    for i = 1, n do
        local ok, why = step("efwd", pre >= 0 and T.Y_DS or -T.Y_DS, 0)
        if not ok then return prefix(why) end
        keep(i * T.Y_DS * (pre >= 0 and 1 or -1))
    end
    local th0 = s.th
    while (s.th - th0) * side < math.rad(t1) do
        local ok, why = step("efwd", T.Y_DS, side / Rf)
        if not ok then return prefix(why, nil, th0) end
        keep(pre)
    end
    -- échec plus loin (droite, recul, entrée) : arrêt à la fin du virage, suite recalculée là
    local function late(why)
        if not c.stopAtZone or #hist < 2 then
            return nil, why
        end
        local hp = hist[#hist]
        local pts = {}
        for i = 1, hp.n do
            pts[i] = paths.efwd[i]
        end
        return { prefix = true, late = true, pose = hp.s, pre = pre, t1 = t1, side = side, fwdK = c.fwdK or 1, dist = hp.dist,
            paths = { efwd = pts } }
    end
    -- droite le long du bord jusqu'au point de départ du recul braqué
    local rho = Y.R * (rhoK or T.E_RHO)
    local eEnd, psi = eRevEnd(Y, s, rho)
    local sp = math.sin(psi)
    if math.abs(sp) < 0.3 then
        return late("cap")
    end
    local L = -eEnd / sp
    addPt("estr")
    local m = math.floor(math.abs(L) / T.Y_DS + 0.5)
    for _ = 1, m do
        local ok, why = step("estr", L >= 0 and T.Y_DS or -T.Y_DS, 0)
        if not ok then return late(why) end
    end
    -- recul braqué jusqu'à être droite dans l'axe
    addPt("erev")
    local _, psi2, sg = eRevEnd(Y, s, rho)
    local rv = 0
    while math.abs(psi2) > T.E_DONE and rv < T.E_REV_MAX do
        local d = math.min(T.Y_DS, math.abs(psi2) * rho)
        local ok, why = step("erev", -d, sg / rho)
        if not ok then return late(why) end
        rv = rv + d
        psi2 = yPsi(Y, s)
    end
    if math.abs(psi2) > T.E_DONE then
        return late("recul")
    end
    local _, eF = yRow(Y, s, 0)
    -- recul droit si l'arracheur a passé le début du rang
    addPt("eback")
    local back = 0
    local aF = yRow(Y, s, Y.fk or Y.fm)
    while aF > -T.E_GAP do
        local ok, why = step("eback", -T.Y_DS, 0)
        if not ok then return late(why) end
        back = back + T.Y_DS
        aF = yRow(Y, s, Y.fk or Y.fm)
        if back > T.E_BACK_MAX then return late("recul droit") end
    end
    local pose = yCopy(s)
    -- entrée : milieu de la zone de travail conduit sur l'axe jusqu'à Y_IN m dans le rang
    addPt("ein")
    for i = 1, math.floor((T.Y_IN + (Y.fk or Y.fm) + 10) / T.Y_DS) do
        yMove(s, T.Y_DS, yFrac(Y, s) / Y.R)
        addPt("ein")
        if i % 3 == 0 then
            local ok, why = self:yOk(Y, s, true, c.mg or T.E_MARGIN)
            if not ok then return late("entrée " .. why) end
        end
        if yRow(Y, s) >= T.Y_IN then
            break
        end
    end
    local score = dist + 0.1 * (t1 > 0 and math.abs(t1 - 90) or 0) + 2 * math.abs(eF) + 3 * back + 10 * (T.E_FWD_K[1] - (c.fwdK or 1))
    return { t1 = t1, pre = pre, side = side, fwdK = c.fwdK or 1, L = L, rv = rv, back = back, e = eF, dist = dist, score = score,
        rho = rho, pose = pose, paths = paths }
end

-- tracé du demi-tour dessiné au sol (FieldWorkTaskDraw.computedSegs lit leg.ref) : tronçons encore à faire
function T:yDrawRefs(Y)
    local P = Y.plan
    if P == nil or F.Ref == nil or F.Ref.new == nil then
        return
    end
    local legs = { self.leg }
    for _, l in ipairs(self.queue) do
        legs[#legs + 1] = l
    end
    for _, l in ipairs(legs) do
        local h = l ~= nil and l.hand or nil
        local pts = h ~= nil and P.paths[h.kind] or nil
        if pts ~= nil and #pts >= 2 then
            l.ref = F.Ref.new(pts)
            l.sHint, l.lastS = 0, nil
        end
    end
end
fpp.yCopy, fpp.yMove, fpp.yRow, fpp.yPsi, fpp.yFrac, fpp.eRevEnd = yCopy, yMove, yRow, yPsi, yFrac, eRevEnd -- [morceau]
fpp.yZonePen, fpp.yZoneList = yZonePen, yZoneList -- [morceau]
