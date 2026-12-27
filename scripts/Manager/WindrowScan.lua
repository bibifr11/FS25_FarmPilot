-- ============================================================================================================
-- FarmPilot : WindrowScan.lua
-- Mode Autonome, presse sans Courseplay : repérage des andains au sol d'un champ (15/11).
--
-- Règle :
-- - Le tas au sol du jeu (DensityMapHeightUtil, produits que la presse ramasse : ADBalerManager.windrowTypes) est lu
--   sur une grille de STEP m (1 m) qui couvre les champs du groupe AutoSwitch et EDGE m autour (10 m). Une case
--   hors des champs du groupe compte si elle n'est sur aucun autre champ et plus près d'un champ du groupe que de
--   tout autre champ : l'andain du voisin est ignoré.
-- - Lecture par morceaux : scan:update(budget) à chaque image, budget = lectures du tas permises à cette image ; le
--   calcul de la ligne médiane qui suit est compté aussi (WORK_COST par case traitée) : jamais de pic de calcul.
--   Lecture d'abord par blocs de BLOCK cases (4 m) : un bloc vide coûte une lecture, un bloc avec un andain est
--   relu case par case (une lecture par case et par produit présent dans le bloc).
-- - Extraction : trous d'une case bouchés ; amincissement (squelette d'une case de large, centré) ; graphe (bouts,
--   croisements) ; bavures de moins de SPUR m et petites boucles (trou dans un tas) enlevées ; à un croisement, les
--   deux branches qui se suivent le mieux (écart < MAX_TURN) forment le même andain, les autres s'y arrêtent (bout
--   d'andain qui touche l'andain de fourrière) ; (17/11) sens d'une branche pris loin du croisement (DIR_NEAR à DIR_FAR
--   m) : à une fourche en Y, le squelette coude vers le milieu des deux tas, la branche dans l'axe est bien celle qui
--   continue l'andain ; tour de fourrière fermé = un andain fermé (closed), coupé au virage
--   le plus serré ; bouts libres prolongés dans l'axe tant qu'il y a de l'andain (l'amincissement les raccourcit) ;
--   deux bouts libres face à face à moins de GAP m (à la case près) réunis ; (17/11) trou plus long, jusqu'à
--   ALIGNED_GAP m (10 m), réuni seulement si les deux bouts sont alignés : face à face à moins de ALIGN_ANGLE°, la
--   ligne qui les relie dans l'axe des deux (même écart), chaque bout à moins de ALIGN_LATERAL m de l'axe de l'autre
--   (jamais deux andains parallèles voisins) ; morceaux de moins de MIN_LENGTH m ignorés ; ligne lissée, un point
--   tous les POINT_SPACING m (2 m).
-- - Andain : { id, points = { {x=, z=}, ... } (ligne médiane ordonnée, à suivre de points[1] à points[#points]),
--   length (m), fillType, liters, closed, gaps } ; un andain fermé finit sur son premier point ; gaps (17/11) = trous
--   réunis de plus de GAP_MARK m : { { from = m, to = m, len = m }, ... } (abscisses le long de points, depuis
--   points[1]) : la presse y continue tout droit sur la ligne.
-- - centerOffset : bandes de CROSS_STEP m en travers de la direction, milieu (pondéré par les litres) de l'andain le
--   plus proche de la direction ; + = à droite de la direction (droite de (dx, dz) = (-dz, dx)).
-- - crossPieces (17/11) : mêmes bandes que centerOffset, tous les morceaux en travers (milieu, bords, litres, coupé
--   au bord de la lecture) : la presse y prend toute la largeur d'un andain large et la branche de la ligne suivie à
--   une fourche (WindrowBaleTask.lua).
-- - amountAt : même lecture que ADBalerManager.hasWindrow (getFillLevelAtArea sur un parallélogramme centré).
-- - anyLeft : contrôle rapide par grands blocs (ANY_BLOCK m), vrai dès qu'un bloc du groupe a ANY_MIN_LITERS l.
-- - Journal [FarmPilot Presse] : début et fin du scan (andains, longueurs, images, lectures).
--
-- Branché par : AutonomousWindrow.lua (scan à l'arrivée au champ et à la reprise, anyLeft), WindrowBaleTask.lua
-- (windrows, centerOffset, amountAt). Source dans register.lua (avant BalerControl.lua).
-- ============================================================================================================

ADWindrowScan = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADWindrowScan.STEP = 1               -- m : côté d'une case de la grille
ADWindrowScan.MIN_LENGTH = 5         -- m : andain plus court ignoré
ADWindrowScan.GAP = 3                -- m : trou plus court réuni (bouts face à face)
ADWindrowScan.EDGE = 10              -- m lus autour des champs du groupe
ADWindrowScan.POINT_SPACING = 2      -- m entre deux points de la ligne médiane
ADWindrowScan.BLOCK = 4              -- cases par côté d'un bloc lu d'un coup
ADWindrowScan.BUDGET = 400           -- lectures par image si update() n'a pas de budget
ADWindrowScan.WORK_COST = 0.1        -- une case traitée par le calcul = WORK_COST lecture
ADWindrowScan.CELL_INSET = 0.05      -- m : case lue un peu plus petite (pas de pixel compté dans deux cases)
ADWindrowScan.SPUR = 3               -- m : branche de squelette vers un bout libre plus courte = bavure
ADWindrowScan.LOOP_MIN = 8           -- m : petite boucle de squelette (trou dans le tas) enlevée
ADWindrowScan.DIR_DIST = 4           -- m : direction d'une branche prise à cette distance du croisement
ADWindrowScan.DIR_NEAR = 3           -- m : (17/11) branche assez longue : direction prise de DIR_NEAR à DIR_FAR m du croisement
ADWindrowScan.DIR_FAR = 10           -- m   (loin du coude que le squelette fait au croisement d'une fourche)
ADWindrowScan.MAX_TURN = 60          -- ° : à un croisement de 3 branches ou plus, deux branches se suivent sous cet écart
ADWindrowScan.MAX_TURN_2 = 100       -- ° : deux branches seules (bavures enlevées) : se suivent sauf demi-tour franc
ADWindrowScan.JOIN_ANGLE = 50        -- ° : trou réuni si les deux bouts se font face sous cet écart
ADWindrowScan.ALIGNED_GAP = 10       -- m : trou plus long que GAP réuni jusqu'à tant, si les deux bouts sont alignés (17/11)
ADWindrowScan.ALIGN_ANGLE = 20       -- ° : bouts alignés = face à face, et ligne qui les relie dans leur axe, sous cet écart
ADWindrowScan.ALIGN_LATERAL = 1.2    -- m : chaque bout à moins de tant de l'axe de l'autre (pas deux andains voisins)
ADWindrowScan.ALIGN_DIR_DIST = 8     -- m : sens d'un bout pris sur tant (plus long que pour GAP : moins de bruit)
ADWindrowScan.GAP_MARK = 1.5         -- m : trou réuni plus long que tant gardé dans andain.gaps (suivi tout droit)
ADWindrowScan.END_EXTEND = 3         -- m : bout libre prolongé dans l'axe au plus de tant
ADWindrowScan.SMOOTH = 1.5           -- m : lissage de la ligne médiane (moyenne sur ± SMOOTH)
ADWindrowScan.LITERS_RADIUS = 3      -- m : case comptée dans l'andain dont un point est à moins de tant
ADWindrowScan.CROSS_STEP = 0.5       -- m : largeur des bandes lues en travers (centerOffset)
ADWindrowScan.CROSS_HALF_LEN = 0.5   -- m : demi-longueur des bandes le long de la direction
ADWindrowScan.HALF_SPAN = 3          -- m : centerOffset sans halfSpan
ADWindrowScan.HALF_LEN = 0.5         -- m : amountAt sans halfLen (ADBalerManager.PROBE_HALF_LENGTH)
ADWindrowScan.HALF_WIDTH = 0.75      -- m : amountAt sans halfWidth (ADBalerManager.PROBE_HALF_WIDTH)
ADWindrowScan.ANY_BLOCK = 16         -- m : côté des blocs d'anyLeft (au moins)
ADWindrowScan.ANY_MAX_BLOCKS = 1500  -- blocs d'anyLeft au plus (grands champs : blocs plus grands)
ADWindrowScan.ANY_MIN_LITERS = 100   -- l : moins dans un bloc = restes, pas un andain (anyLeft)
ADWindrowScan.MAX_LOGGED = 30        -- longueurs écrites au journal au plus

local floor, ceil, sqrt, min, max, huge = math.floor, math.ceil, math.sqrt, math.min, math.max, math.huge

local function log(fmt, ...)
    local ok, s = FarmPilotCall(string.format, fmt, ...)
    print("[FarmPilot Presse] " .. (ok and s or tostring(fmt)))
end

local function num(v, default, low)
    v = tonumber(v)
    if v == nil or v ~= v or (low ~= nil and v < low) then
        return default
    end
    return v
end

-- ------------------------------------------------------------------------------------------------------------
-- Produits
-- ------------------------------------------------------------------------------------------------------------
-- liste triée des produits (liste ou ensemble { [ft] = true }) ; rien : ceux de ADBalerManager.windrowTypes
local function typeList(fillTypes)
    local list, seen = {}, {}
    local function add(ft)
        ft = tonumber(ft)
        if ft ~= nil and not seen[ft] then
            seen[ft] = true
            list[#list + 1] = ft
        end
    end
    if type(fillTypes) == "table" then
        -- liste { ft, ... } ou ensemble { [ft] = true } (les deux formes, mêlées au besoin)
        for k, v in pairs(fillTypes) do
            if v == true then
                add(k)
            elseif v ~= false then
                add(v)
            end
        end
    elseif fillTypes ~= nil then
        add(fillTypes)
    end
    if #list == 0 and ADBalerManager ~= nil and ADBalerManager.windrowTypes ~= nil then
        local ok, l = FarmPilotCall(ADBalerManager.windrowTypes, nil)
        if ok and type(l) == "table" then
            for _, ft in ipairs(l) do
                add(ft)
            end
        end
    end
    table.sort(list)
    return list
end

-- ------------------------------------------------------------------------------------------------------------
-- Lecture du tas au sol (DensityMapHeightUtil du jeu : parallélogramme départ, point largeur, point hauteur)
-- ------------------------------------------------------------------------------------------------------------
local function heapReady()
    return DensityMapHeightUtil ~= nil and DensityMapHeightUtil.getFillLevelAtArea ~= nil
end

-- litres d'un produit sur la zone (0 si rien)
local function levelAt(ft, sx, sz, wx, wz, hx, hz)
    local ok, l = FarmPilotCall(DensityMapHeightUtil.getFillLevelAtArea, ft, sx, sz, wx, wz, hx, hz)
    if ok and type(l) == "number" and l > 0 then
        return l
    end
    return 0
end

-- un tas (de n'importe quel produit) sur la zone : true / false ; nil = lecture impossible
local function anyHeapAt(sx, sz, wx, wz, hx, hz)
    if DensityMapHeightUtil.getFillTypeAtArea == nil then
        return nil
    end
    local ok, ft = FarmPilotCall(DensityMapHeightUtil.getFillTypeAtArea, sx, sz, wx, wz, hx, hz)
    if not ok then
        return nil
    end
    return not (ft == nil or ft == 0 or (FillType ~= nil and ft == FillType.UNKNOWN))
end

local function unit(dx, dz)
    dx, dz = tonumber(dx) or 0, tonumber(dz) or 0
    local l = sqrt(dx * dx + dz * dz)
    if l < 1e-6 then
        return nil
    end
    return dx / l, dz / l
end

-- ------------------------------------------------------------------------------------------------------------
-- Champs : numéros du groupe, contours (polygones du jeu), zone lue
-- ------------------------------------------------------------------------------------------------------------
local function fieldNumber(f)
    if ADAutonomousManager ~= nil and ADAutonomousManager.fieldNumber ~= nil then
        local ok, n = FarmPilotCall(ADAutonomousManager.fieldNumber, f)
        return ok and tonumber(n) or nil
    end
    if f.getId ~= nil then
        local ok, n = FarmPilotCall(f.getId, f)
        if ok and tonumber(n) ~= nil then
            return tonumber(n)
        end
    end
    if f.farmland ~= nil and tonumber(f.farmland.id) ~= nil then
        return tonumber(f.farmland.id)
    end
    return tonumber(f.fieldId)
end

local function allFields()
    if g_fieldManager == nil then
        return {}
    end
    local list = nil
    if g_fieldManager.getFields ~= nil then
        local ok, l = FarmPilotCall(g_fieldManager.getFields, g_fieldManager)
        if ok then
            list = l
        end
    end
    if type(list) ~= "table" then
        list = g_fieldManager.fields
    end
    local out = {}
    for _, f in pairs(list or {}) do
        if type(f) == "table" then
            out[#out + 1] = f
        end
    end
    return out
end

-- numéros du groupe (ensemble, liste ou un numéro ; groupe AutoSwitch complété) : ensemble, liste triée
local function fieldSet(fieldNums)
    local set, list = {}, {}
    local function add(n)
        n = tonumber(n)
        if n ~= nil and not set[n] then
            set[n] = true
            list[#list + 1] = n
        end
    end
    -- (15/11) ensemble { [n] = true } (ctx.fieldNums, ADBaleLoaderManager.fieldNumbers) ou liste { n1, n2 } : un
    -- ensemble { [1] = true } a aussi un [1], on regarde donc chaque valeur (true = la clé est le numéro)
    local raw = {}
    if type(fieldNums) == "table" then
        for k, v in pairs(fieldNums) do
            if v == true then
                raw[#raw + 1] = k
            elseif v ~= false then
                raw[#raw + 1] = v
            end
        end
    elseif fieldNums ~= nil then
        raw[1] = fieldNums
    end
    table.sort(raw, function(a, b)
        return (tonumber(a) or 0) < (tonumber(b) or 0)
    end)
    for _, n in ipairs(raw) do
        add(n)
        if ADAutonomousManager ~= nil and ADAutonomousManager.groupOf ~= nil and tonumber(n) ~= nil then
            local ok, g = FarmPilotCall(ADAutonomousManager.groupOf, tonumber(n))
            if ok and g ~= nil and type(g.members) == "table" then
                for _, m in ipairs(g.members) do
                    add(m)
                end
            end
        end
    end
    table.sort(list)
    return set, list
end

-- contour d'un champ en coordonnées monde (polygonPoints du jeu : nœuds), gardé tant que le champ existe
ADWindrowScan.polygons = setmetatable({}, { __mode = "k" })

local function polygonOf(f)
    local cached = ADWindrowScan.polygons[f]
    if cached ~= nil then
        return cached or nil
    end
    local raw = nil
    if f.getPolygonPoints ~= nil then
        local ok, p = FarmPilotCall(f.getPolygonPoints, f)
        if ok then
            raw = p
        end
    end
    if type(raw) ~= "table" then
        raw = f.polygonPoints
    end
    local poly = { xs = {}, zs = {}, n = 0, minX = huge, minZ = huge, maxX = -huge, maxZ = -huge }
    for _, p in ipairs(type(raw) == "table" and raw or {}) do
        local x, z = nil, nil
        if type(p) == "number" and getWorldTranslation ~= nil then
            local ok, px, _, pz = FarmPilotCall(getWorldTranslation, p)
            if ok then
                x, z = tonumber(px), tonumber(pz)
            end
        elseif type(p) == "table" then
            x, z = tonumber(p.x), tonumber(p.z)
        end
        local n = poly.n
        if x ~= nil and z ~= nil and (n == 0 or math.abs(poly.xs[n] - x) > 0.01 or math.abs(poly.zs[n] - z) > 0.01) then
            n = n + 1
            poly.n = n
            poly.xs[n], poly.zs[n] = x, z
            poly.minX, poly.maxX = min(poly.minX, x), max(poly.maxX, x)
            poly.minZ, poly.maxZ = min(poly.minZ, z), max(poly.maxZ, z)
        end
    end
    if poly.n >= 2 and math.abs(poly.xs[1] - poly.xs[poly.n]) <= 0.01 and math.abs(poly.zs[1] - poly.zs[poly.n]) <= 0.01 then
        poly.n = poly.n - 1
    end
    if poly.n < 3 then
        poly = nil
    end
    ADWindrowScan.polygons[f] = poly or false
    return poly
end

local function inPoly(p, x, z)
    if x < p.minX or x > p.maxX or z < p.minZ or z > p.maxZ then
        return false
    end
    local xs, zs, n = p.xs, p.zs, p.n
    local inside = false
    local j = n
    for i = 1, n do
        local zi, zj = zs[i], zs[j]
        if (zi > z) ~= (zj > z) and x < (xs[j] - xs[i]) * (z - zi) / (zj - zi) + xs[i] then
            inside = not inside
        end
        j = i
    end
    return inside
end

-- distance au contour
local function distPoly(p, x, z)
    local xs, zs, n = p.xs, p.zs, p.n
    local best = huge
    local j = n
    for i = 1, n do
        local ax, az = xs[j], zs[j]
        local ex, ez = xs[i] - ax, zs[i] - az
        local l2 = ex * ex + ez * ez
        local t = 0
        if l2 > 0 then
            t = max(0, min(1, ((x - ax) * ex + (z - az) * ez) / l2))
        end
        local dx, dz = ax + ex * t - x, az + ez * t - z
        local d2 = dx * dx + dz * dz
        if d2 < best then
            best = d2
        end
        j = i
    end
    return sqrt(best)
end

-- zone lue : { groups = contours du groupe, others = contours voisins, nums, edge, minX.. (élargie de edge) }
function ADWindrowScan.zone(fieldNums, edge)
    edge = num(edge, ADWindrowScan.EDGE, 0)
    local set, list = fieldSet(fieldNums)
    local zone = { set = set, nums = list, edge = edge, groups = {}, others = {}, missing = {},
        minX = huge, minZ = huge, maxX = -huge, maxZ = -huge }
    local fields = allFields()
    local found = {}
    for _, f in ipairs(fields) do
        local n = fieldNumber(f)
        if n ~= nil and set[n] then
            local p = polygonOf(f)
            if p ~= nil then
                zone.groups[#zone.groups + 1] = p
                found[n] = true
                zone.minX, zone.maxX = min(zone.minX, p.minX), max(zone.maxX, p.maxX)
                zone.minZ, zone.maxZ = min(zone.minZ, p.minZ), max(zone.maxZ, p.maxZ)
            end
        end
    end
    for _, n in ipairs(list) do
        if not found[n] then
            zone.missing[#zone.missing + 1] = n
        end
    end
    if #zone.groups == 0 then
        return zone
    end
    zone.minX, zone.minZ, zone.maxX, zone.maxZ = zone.minX - edge, zone.minZ - edge, zone.maxX + edge, zone.maxZ + edge
    for _, f in ipairs(fields) do
        local n = fieldNumber(f)
        if n == nil or not set[n] then
            local p = polygonOf(f)
            if p ~= nil and p.maxX >= zone.minX - edge and p.minX <= zone.maxX + edge and p.maxZ >= zone.minZ - edge
                and p.minZ <= zone.maxZ + edge then
                zone.others[#zone.others + 1] = p
            end
        end
    end
    return zone
end

-- le point compte pour le groupe : sur un champ du groupe ; ou hors de tout champ, à moins de edge m d'un champ du
-- groupe et plus près de lui que de tout autre champ
local function inZone(zone, x, z)
    for _, p in ipairs(zone.groups) do
        if inPoly(p, x, z) then
            return true
        end
    end
    for _, p in ipairs(zone.others) do
        if inPoly(p, x, z) then
            return false
        end
    end
    local e = zone.edge
    local dg = huge
    for _, p in ipairs(zone.groups) do
        if x >= p.minX - e and x <= p.maxX + e and z >= p.minZ - e and z <= p.maxZ + e then
            dg = min(dg, distPoly(p, x, z))
        end
    end
    if dg > e then
        return false
    end
    for _, p in ipairs(zone.others) do
        if x >= p.minX - dg and x <= p.maxX + dg and z >= p.minZ - dg and z <= p.maxZ + dg and distPoly(p, x, z) < dg then
            return false
        end
    end
    return true
end
ADWindrowScan.inZone = inZone

-- rectangle entièrement sur un même champ du groupe (ses 4 coins)
local function rectInside(zone, x0, z0, x1, z1)
    for _, p in ipairs(zone.groups) do
        if inPoly(p, x0, z0) and inPoly(p, x1, z0) and inPoly(p, x0, z1) and inPoly(p, x1, z1) then
            return true
        end
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Géométrie des lignes (points { x, z } en tableau : p[1], p[2])
-- ------------------------------------------------------------------------------------------------------------
local function dist(a, b)
    local dx, dz = b[1] - a[1], b[2] - a[2]
    return sqrt(dx * dx + dz * dz)
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.WindrowScan = fpp -- [morceau]
fpp.log, fpp.num, fpp.typeList, fpp.heapReady, fpp.levelAt, fpp.anyHeapAt = log, num, typeList, heapReady, levelAt, anyHeapAt -- [morceau]
fpp.unit, fpp.fieldSet, fpp.inPoly, fpp.distPoly, fpp.inZone, fpp.rectInside = unit, fieldSet, inPoly, distPoly, inZone, rectInside -- [morceau]
fpp.dist = dist -- [morceau]
source(Utils.getFilename("scripts/Manager/WindrowScanScan.lua", g_currentModDirectory)) -- lecture étalée du champ -- [morceau]
source(Utils.getFilename("scripts/Manager/WindrowScanExtract.lua", g_currentModDirectory)) -- extraction des andains -- [morceau]
source(Utils.getFilename("scripts/Manager/WindrowScanProfile.lua", g_currentModDirectory)) -- profil en travers et quantité restante -- [morceau]
