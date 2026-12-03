-- ============================================================================================================
-- FarmPilot : FieldPlanVines.lua
-- Plan de parcours dans une vigne (rangs plantés) : les lignes du plan sont les couloirs entre les rangs.
-- 01/12/2026
--
-- Règles appliquées :
-- - les rangs sont lus dans le jeu (vignes posées : segments de clôture des objets « vigne ») ; les segments
--   alignés forment un rang, les rangs parallèles voisins (moins de MAX_SPACING m) forment une vigne ;
-- - un champ dont le contour contient une vigne (au moins AREA_SHARE de sa surface) reçoit un plan de vigne :
--   aucune fourrière, aucun angle cherché, une ligne par couloir (milieu de deux rangs voisins) plus une ligne de
--   chaque côté de la vigne si elle tient dans le contour ;
-- - outil plus large que le couloir : pas de plan (les rangs ne sont jamais touchés) ;
-- - ordre des couloirs avec saut : le demi-tour se fait vers un couloir assez loin pour tourner en avant au rayon
--   de l'attelage (au plus SKIP_MAX couloirs) ; les couloirs sautés sont faits au retour, rien n'est laissé ;
-- - les rangs sont des zones interdites aux manœuvres (comme des îlots) ; les demi-tours sont ceux du catalogue,
--   faits au bout des rangs dans le contour du champ ;
-- - couverture mesurée sur les couloirs seulement (les rangs et les bouts de champ ne sont pas « manqués »).
--
-- - (02/12) vendangeuse (enjambeur, input.vineStraddle) : la machine passe AU-DESSUS du rang, roues dans les deux
--   couloirs voisins ; vigne « enjambée » (V.straddle) : rangs fictifs au milieu des couloirs et de chaque côté de la
--   vigne, ses couloirs sont donc les vrais rangs ; tout le reste (rangs interdits, demi-tours, alignement, pieds de
--   vigne ignorés quand le trajet est libre) est inchangé ; demi-tour vers un rang à 3 rangs, sinon 6 (STRADDLE_SKIPS).
--
-- Branché par : FieldPlanGenerator.lua (FPPlan.hashInput : attach ; run : blocks, rowPolys, coverArea).
-- Chargé par register.lua (liste FieldPlan, avant FieldPlanGenerator).
-- ============================================================================================================

FPPlanVines = {}
local V = FPPlanVines

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
V.ROW_TOL = 0.4       -- m : deux segments à moins de cet écart de côté sont le même rang
V.ANGLE_TOL = 2       -- degrés : rangs parallèles
V.MAX_SPACING = 6     -- m : écart maxi entre deux rangs voisins d'une même vigne
V.MIN_SEGMENT = 1     -- m : segment plus court ignoré
V.ROW_HALF = 0.15     -- m : demi-épaisseur d'un rang (pieds, piquets)
V.SIDE_CLEAR = 0.05   -- m : jeu de chaque côté de l'outil dans un couloir
V.END_EXTRA = 0.2     -- m : la ligne dépasse le bout des rangs de cette longueur plus l'arrière de l'outil : l'outil passe le dernier piquet de 0,20 m au plus et le virage commence (1/12 : était 5,5 puis 1,0)
V.PLAN_VERSION = 22  -- version des plans de vigne, rangée avec le plan (vineGen) : plan de vigne rangé plus ancien refait (FieldPlanStale.sameInput) ; 2 = bouts de rangs courts (1/12) ; 3 = pieds de vigne plus comptés comme obstacles (1/12) ; 4 = pieds de vigne reconnus par l'objet vigne posé (1/12) ; 5 = outil baissé 1 m avant le premier piquet (1/12) ; 6 = demi-tours finis dans l'axe du rang (1/12) ; 7 = blocs séparés par une allée (1/12) ; 8 = départ au couloir du bord (1/12) ; 9 = outil 0,20 m au plus après le dernier piquet (1/12) ; 10 = traitement un couloir sur deux, outil traîné en avant (2/12) ; 11 = prétailleuse, rang du côté de l'outil (2/12) ; 12 = un couloir sur deux seulement si l'outil couvre deux couloirs (2/12), 13 = prétailleuse : tracteur à 0,93 m du rang (2/12), 14 = prétailleuse à 0,98 m (2/12), 15 = prétailleuse à 0,88 m (2/12), 16 = côté de la prétailleuse gardé dans les blocs, 1,40 m (2/12), 17 = prétailleuse : plan normal, tous les couloirs (2/12), 18 = passes rapprochées du rang de l'outil (2/12 soir), 19 = rang à 1,30 m, bouts droits des demi-tours décalés aussi (2/12 soir), 20 = brosses sur leur rang : passe jamais raccourcie (2/12 soir), 21 = demi-tours au braquage à fond + 0,25 m (2/12 soir), 22 = prétailleuse : passe commencée essieu au premier pied, sonde des obstacles à 0,25 m (3/12)
V.TURN_MARGIN = 0.25     -- (02/12 soir) m : outil porté en vigne, rayon des demi-tours = braquage à fond du tracteur + cette marge
V.SKIP_MAX = 3        -- « tourner à 3 rangs » : morceaux de 6 couloirs, demi-tours à 3 puis 2 couloirs (6 = tourner à 6 rangs)
V.WIDE_TWO = 1.95          -- (02/12) traitement : largeur de travail >= 2 écarts de rangs (à 2,5 % près) = un passage tous les deux couloirs, le sol de deux couloirs couvert ; plus étroit (turbine 4 m) = chaque couloir
V.SKIP_MAX_TRAILED = 7     -- (02/12) outil traîné : pas de manœuvre en Y, demi-tour en avant (2 rayons) quitte à tourner plus loin (4 ou 5 rangs)
V.SIDE_ONE_PASS = false   -- (02/12) prétailleuse : un passage par rang coupé (demi-tours refusés en jeu, vigne 249) : plan de vigne normal, tous les couloirs
V.SIDE_REACH = 1.30        -- (02/12 soir) prétailleuse : rang à cette distance du centre du tracteur ; en jeu 1,40 m : un peu trop loin, 10 cm de plus vers le rang suffisent
V.SIDE_LANE = 0.3          -- (02/12) prétailleuse : couloir d'un rang cherché à un demi-écart, à 0,3 écart près
V.STRADDLE_SKIPS = { 3, 6 } -- (02/12) vendangeuse : demi-tour vers un rang à 3 rangs, à 6 si le rayon ne passe pas
V.AREA_SHARE = 0.05   -- part du champ occupée par la vigne à partir de laquelle le plan est un plan de vigne
V.READ_KEEP_MS = 10000
V.FIELD_RANGE = 40    -- m : vigne sans champ du jeu, prise si le véhicule est à moins de cette distance de ses rangs
V.FIELD_END = 14      -- m : contour d'une vigne sans champ du jeu, place gardée au bout des rangs pour tourner
V.FIELD_SIDE = 1      -- m : même contour, marge de côté au-delà du couloir extérieur
V.END_PROBE_HALF = 1.0 -- m : demi-largeur sondée (poteaux, muret) au-delà du bout des rangs, dans l'axe du couloir
V.OTHER_CLEAR = 1.5   -- m : la ligne et le demi-tour s'arrêtent à cette distance d'un rang d'une autre vigne
V.DRIVE_BAND = 0.6    -- m : conduite (chemins, lignes d'approche) : bande interdite de chaque côté d'un rang
V.ROW_END_CLEAR = 1.2 -- m : conduite, interdit aussi devant le bout d'un rang (demi-largeur du tracteur + piquet de bout) ; était 0,3 (1/12, vigne 249 : départ en travers au ras des derniers pieds) ; 1,5 refusait les demi-tours en Y côté muret (banc)
V.BLOCK_GAP = 9       -- m : trou dans les rangs (allée entre deux blocs) au moins aussi long : blocs travaillés l'un après l'autre,
                      -- demi-tour dans l'allée (banc : ~9 m du dernier piquet au demi-tour en 3 temps) ; plus court : traversée dans le rang

local function log(fmt, ...)
    if FPPlan ~= nil and FPPlan.log ~= nil then
        FPPlan.log(fmt, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Lecture du jeu (remplaçable par les essais hors jeu : input.vineSegments)
-- ------------------------------------------------------------------------------------------------------------
V.readCache = nil

local function numbers(s)
    local x1, z1, x2, z2 = tonumber(s.x1), tonumber(s.z1), tonumber(s.x2), tonumber(s.z2)
    if x1 ~= nil and z1 ~= nil and x2 ~= nil and z2 ~= nil then
        return { x1 = x1, z1 = z1, x2 = x2, z2 = z2 }
    end
    return nil
end

-- segments { x1, z1, x2, z2 } de toutes les vignes posées de la carte
function V.read()
    local now = g_time or 0
    if V.readCache ~= nil and now - V.readCache.t < V.READ_KEEP_MS then
        return V.readCache.segs
    end
    local segs, nP, unknown = {}, 0, nil
    local sys = g_currentMission ~= nil and g_currentMission.placeableSystem or nil
    local list = sys ~= nil and sys.placeables or nil
    if type(list) == "table" then
        for _, p in pairs(list) do
            if type(p) == "table" and p.spec_vine ~= nil then
                nP = nP + 1
                local src = (p.spec_fence ~= nil and p.spec_fence.segments) or p.spec_vine.segments
                if type(src) == "table" then
                    for _, s in pairs(src) do
                        local q = type(s) == "table" and numbers(s) or nil
                        if q ~= nil then
                            segs[#segs + 1] = q
                        elseif unknown == nil and type(s) == "table" then
                            local keys = {}
                            for k in pairs(s) do
                                keys[#keys + 1] = tostring(k)
                            end
                            table.sort(keys)
                            unknown = table.concat(keys, ",")
                        end
                    end
                end
            end
        end
    end
    if V.readCache == nil or #V.readCache.segs ~= #segs then
        -- combien de segments sont sur un champ du jeu (une vigne hors de tout champ n'a pas encore de plan)
        local onField = 0
        if FPPlanBorder ~= nil and FPPlanBorder.fieldAt ~= nil then
            for _, q in ipairs(segs) do
                local okF, f = pcall(FPPlanBorder.fieldAt, (q.x1 + q.x2) / 2, (q.z1 + q.z2) / 2)
                if okF and f ~= nil then
                    onField = onField + 1
                end
            end
        end
        log("vignes : %d objet(s) vigne sur la carte, %d segment(s) lu(s), dont %d sur un champ du jeu%s", nP, #segs, onField,
            unknown ~= nil and (" ; segment non lu, champs : " .. unknown) or "")
        if segs[1] ~= nil then
            log("vignes : premier segment (%.1f, %.1f) -> (%.1f, %.1f)", segs[1].x1, segs[1].z1, segs[1].x2, segs[1].z2)
        end
    end
    V.readCache = { t = now, segs = segs }
    return segs
end

-- ------------------------------------------------------------------------------------------------------------
-- Rangs et vignes (pur calcul)
-- ------------------------------------------------------------------------------------------------------------
local function angleOf(s)
    local a = math.deg(math.atan2(s.z2 - s.z1, s.x2 - s.x1)) % 180
    return a
end

local function angleGap(a, b)
    local d = math.abs(a - b) % 180
    return math.min(d, 180 - d)
end

-- vignes : liste de { angle, rows = { { v, u1, u2 } ... triés par v }, spacing }
function V.groups(segs)
    local R = FPPlanRows
    local byAngle = {}
    for _, s in ipairs(segs) do
        local dx, dz = s.x2 - s.x1, s.z2 - s.z1
        if dx * dx + dz * dz >= V.MIN_SEGMENT * V.MIN_SEGMENT then
            local a = angleOf(s)
            local g = nil
            for _, c in ipairs(byAngle) do
                if angleGap(c.angle, a) <= V.ANGLE_TOL then
                    g = c
                    break
                end
            end
            if g == nil then
                g = { angle = a, segs = {} }
                byAngle[#byAngle + 1] = g
            end
            g.segs[#g.segs + 1] = s
        end
    end
    local out = {}
    for _, g in ipairs(byAngle) do
        local f = R.frame(g.angle)
        local items = {}
        for _, s in ipairs(g.segs) do
            local ua, va = R.toUV(f, s.x1, s.z1)
            local ub, vb = R.toUV(f, s.x2, s.z2)
            items[#items + 1] = { v = (va + vb) / 2, u1 = math.min(ua, ub), u2 = math.max(ua, ub) }
        end
        table.sort(items, function(a, b)
            if a.v ~= b.v then
                return a.v < b.v
            end
            return a.u1 < b.u1
        end)
        -- segments du même rang réunis
        local rows = {}
        for _, it in ipairs(items) do
            local last = rows[#rows]
            if last ~= nil and it.v - last.v <= V.ROW_TOL then
                last.v = (last.v * last.n + it.v) / (last.n + 1)
                last.n = last.n + 1
                last.u1, last.u2 = math.min(last.u1, it.u1), math.max(last.u2, it.u2)
                last.segs[#last.segs + 1] = { u1 = it.u1, u2 = it.u2 }
            else
                rows[#rows + 1] = { v = it.v, u1 = it.u1, u2 = it.u2, n = 1, segs = { { u1 = it.u1, u2 = it.u2 } } }
            end
        end
        -- (01/12, vigne 249) morceaux d'un rang : séparés par une allée d'au moins BLOCK_GAP m (blocs), sinon réunis
        for _, r in ipairs(rows) do
            table.sort(r.segs, function(a, b) return a.u1 < b.u1 end)
            local pieces = {}
            for _, sg in ipairs(r.segs) do
                local lp = pieces[#pieces]
                if lp ~= nil and sg.u1 - lp.u2 < V.BLOCK_GAP then
                    lp.u2 = math.max(lp.u2, sg.u2)
                else
                    pieces[#pieces + 1] = { u1 = sg.u1, u2 = sg.u2 }
                end
            end
            r.pieces = #pieces > 1 and pieces or nil
            r.segs = nil
        end
        -- rangs voisins réunis en vignes
        local cur = nil
        local function close()
            if cur ~= nil and #cur.rows >= 2 then
                local gaps = {}
                for i = 2, #cur.rows do
                    gaps[#gaps + 1] = cur.rows[i].v - cur.rows[i - 1].v
                end
                table.sort(gaps)
                cur.spacing = gaps[math.ceil(#gaps / 2)]
                out[#out + 1] = cur
            end
            cur = nil
        end
        for _, r in ipairs(rows) do
            local last = cur ~= nil and cur.rows[#cur.rows] or nil
            if last == nil or r.v - last.v > V.MAX_SPACING or math.min(last.u2, r.u2) - math.max(last.u1, r.u1) <= 0 then
                close()
                cur = { angle = g.angle, rows = {} }
            end
            cur.rows[#cur.rows + 1] = { v = r.v, u1 = r.u1, u2 = r.u2, pieces = r.pieces }
        end
        close()
    end
    return out
end

-- surface du rectangle des rangs d'une vigne
local function groupArea(g)
    local u1, u2 = math.huge, -math.huge
    for _, r in ipairs(g.rows) do
        u1, u2 = math.min(u1, r.u1), math.max(u2, r.u2)
    end
    return (u2 - u1) * (g.rows[#g.rows].v - g.rows[1].v + (g.spacing or 0))
end

-- vigne du champ de contour `boundary` : la plus grande dont les rangs sont dans le contour, ou nil
function V.inField(boundary, groups)
    local geo, R = FPPlanGeometry, FPPlanRows
    local best, bestArea, bestShare = nil, 0, 0
    for _, g in ipairs(groups) do
        local f = R.frame(g.angle)
        local inside = 0
        for _, r in ipairs(g.rows) do
            local x, z = R.toXZ(f, (r.u1 + r.u2) / 2, r.v)
            if geo.inside(boundary, x, z) then
                inside = inside + 1
            end
        end
        if inside * 2 > #g.rows then
            -- la vigne la plus complète dans le contour d'abord, la plus grande à égalité
            local a, share = groupArea(g), inside / #g.rows
            if best == nil or share > bestShare + 1e-6 or (math.abs(share - bestShare) <= 1e-6 and a > bestArea) then
                best, bestArea, bestShare = g, a, share
            end
        end
    end
    return best, bestArea
end

-- rangs lus et réunis en vignes (gardés avec la lecture) ; nil si rien
function V.groupsNow(segs)
    local ok = true
    if segs == nil then
        ok, segs = pcall(V.read)
    end
    if not ok or type(segs) ~= "table" or #segs == 0 then
        return nil
    end
    local groups = nil
    if V.readCache ~= nil and V.readCache.segs == segs then
        groups = V.readCache.groups -- rangs gardés avec la lecture (pas refaits à chaque entrée)
    end
    if groups == nil then
        local okG
        okG, groups = pcall(V.groups, segs)
        if not okG then
            log("vignes : rangs illisibles (%s)", tostring(groups))
            return nil
        end
        if V.readCache ~= nil and V.readCache.segs == segs then
            V.readCache.groups = groups
            for k, g in ipairs(groups) do
                local u1, u2 = math.huge, -math.huge
                for _, r in ipairs(g.rows) do
                    u1, u2 = math.min(u1, r.u1), math.max(u2, r.u2)
                end
                local f = FPPlanRows.frame(g.angle)
                local ax, az = FPPlanRows.toXZ(f, u1, g.rows[1].v)
                local bx, bz = FPPlanRows.toXZ(f, u2, g.rows[#g.rows].v)
                log("vignes : vigne %d, %d rangs espacés de %.1f m, sens %.0f°, de (%.0f, %.0f) à (%.0f, %.0f)", k, #g.rows, g.spacing, g.angle, ax, az, bx, bz)
            end
        end
    end
    return groups
end

-- ------------------------------------------------------------------------------------------------------------
-- Vigne sans champ du jeu : champ de remplacement (contour = rangs + place pour tourner)
-- ------------------------------------------------------------------------------------------------------------
-- rectangle des rangs d'une vigne dans son repère : u1, u2, v1, v2
local function groupBox(g)
    local u1, u2 = math.huge, -math.huge
    for _, r in ipairs(g.rows) do
        u1, u2 = math.min(u1, r.u1), math.max(u2, r.u2)
    end
    return u1, u2, g.rows[1].v, g.rows[#g.rows].v
end

-- distance de (x, z) au rectangle des rangs (0 dedans)
function V.distanceTo(g, x, z)
    local f = FPPlanRows.frame(g.angle)
    local u, v = FPPlanRows.toUV(f, x, z)
    local u1, u2, v1, v2 = groupBox(g)
    local du = math.max(0, u1 - u, u - u2)
    local dv = math.max(0, v1 - v, v - v2)
    return math.sqrt(du * du + dv * dv)
end

-- contour d'une vigne sans champ du jeu : rectangle des rangs, FIELD_END m de plus à chaque bout, un couloir
-- extérieur plus FIELD_SIDE m de chaque côté
function V.contour(g)
    local f = FPPlanRows.frame(g.angle)
    local u1, u2, v1, v2 = groupBox(g)
    local side = (g.spacing or 0) + V.FIELD_SIDE
    local out = {}
    for _, c in ipairs({ { u1 - V.FIELD_END, v1 - side }, { u2 + V.FIELD_END, v1 - side }, { u2 + V.FIELD_END, v2 + side }, { u1 - V.FIELD_END, v2 + side } }) do
        local x, z = FPPlanRows.toXZ(f, c[1], c[2])
        out[#out + 1] = { x = x, z = z }
    end
    return out
end

-- champ de remplacement de la vigne la plus proche de (x, z), à FIELD_RANGE m au plus ; `num` = numéro du marqueur
-- (sinon 9000 + rang de la vigne). Le même objet est rendu tant que les rangs ne changent pas. nil sans vigne.
V.fields = {}
function V.fieldNear(x, z, num, segs)
    if FPPlanRows == nil or FPPlanGeometry == nil then
        return nil
    end
    local groups = V.groupsNow(segs)
    if groups == nil then
        return nil
    end
    local best, bestD, bestK = nil, V.FIELD_RANGE, nil
    for k, g in ipairs(groups) do
        local d = V.distanceTo(g, x, z)
        if d <= bestD then
            best, bestD, bestK = g, d, k
        end
    end
    if best == nil then
        return nil
    end
    local id = tonumber(num) or (9000 + bestK)
    local key = tostring(id) .. "|" .. V.hashText(best)
    local field = V.fields[key]
    if field == nil then
        field = { fpVine = best, fieldId = id, boundary = V.contour(best) }
        field.getId = function(self)
            return self.fieldId
        end
        V.fields[key] = field
        log("vignes : vigne de %d rangs à %.0f m du véhicule, sans champ du jeu : contour pris sur les rangs (%.0f m de plus au bout des rangs), numéro %s",
            #best.rows, bestD, V.FIELD_END, tostring(id))
    end
    return field, bestD
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement sur l'entrée du générateur
-- ------------------------------------------------------------------------------------------------------------
-- pose input.vine = { angle, rows, spacing } quand le contour contient une vigne ; fait une seule fois par entrée
function V.attach(input)
    if type(input) ~= "table" or input.vineChecked or type(input.boundary) ~= "table" or #input.boundary < 3 then
        return
    end
    input.vineChecked = true
    if input.vine ~= nil or FPPlanRows == nil or FPPlanGeometry == nil then
        return
    end
    local groups = V.groupsNow(input.vineSegments)
    if groups == nil then
        return
    end
    local g, area = V.inField(input.boundary, groups)
    if g == nil then
        return
    end
    local fieldArea = FPPlanGeometry.area(input.boundary)
    if area < V.AREA_SHARE * fieldArea then
        log("vignes : vigne de %d rangs dans le champ, mais elle n'occupe que %.0f %% du champ : ATTENTION plan de champ normal, les rangs ne sont pas évités", #g.rows,
            100 * area / math.max(1, fieldArea))
        return
    end
    -- rangs des autres vignes qui dépassent dans le contour : interdits aux manœuvres eux aussi
    local others = {}
    for _, o in ipairs(groups) do
        if o ~= g then
            local f = FPPlanRows.frame(o.angle)
            for _, r in ipairs(o.rows) do
                -- (01/12) rang qui traverse le contour sans bout ni milieu dedans : vu par croisement d'un bord
                local ax, az = FPPlanRows.toXZ(f, r.u1, r.v)
                local bx, bz = FPPlanRows.toXZ(f, r.u2, r.v)
                local a, b = { x = ax, z = az }, { x = bx, z = bz }
                local hit = FPPlanGeometry.inside(input.boundary, ax, az) or FPPlanGeometry.inside(input.boundary, bx, bz)
                local bnd = input.boundary
                for k = 1, #bnd do
                    if hit then
                        break
                    end
                    hit = FPPlanGeometry.segIntersect(a, b, bnd[k], bnd[k % #bnd + 1]) ~= nil
                end
                if hit then
                    others[#others + 1] = { angle = o.angle, v = r.v, u1 = r.u1, u2 = r.u2 }
                end
            end
        end
    end
    if #others > 0 then
        log("vignes : %d rang(s) d'une vigne voisine dans le contour, interdits aux manœuvres", #others)
    end
    input.vine = { angle = g.angle, rows = g.rows, spacing = g.spacing, others = #others > 0 and others or nil }
    if input.vineWide == true then
        input.vine.wide = true
    end
    -- (02/12) prétailleuse : outil d'un seul côté, un passage par rang, le rang du côté de l'outil
    if input.vineSide == "right" or input.vineSide == "left" then
        input.vine.side = input.vineSide
    end
    if input.vineStraddle == true then
        input.vine = V.straddle(input.vine)
        log("vignes : vendangeuse (enjambeur) : lignes sur les %d rangs, roues dans les couloirs", #g.rows)
    end
end

-- (02/12) vigne « enjambée » pour la vendangeuse : rangs fictifs au milieu de chaque couloir et à un demi-écart de
-- chaque côté de la vigne (là où passent les roues), longs comme les rangs voisins réunis ; ses couloirs sont les rangs
local function mergePieces(list)
    table.sort(list, function(a, b) return a.u1 < b.u1 end)
    local out = {}
    for _, pc in ipairs(list) do
        local lp = out[#out]
        if lp ~= nil and pc.u1 - lp.u2 < V.BLOCK_GAP then
            lp.u2 = math.max(lp.u2, pc.u2)
        else
            out[#out + 1] = { u1 = pc.u1, u2 = pc.u2 }
        end
    end
    return out
end

function V.straddle(vine)
    local rows, s = vine.rows, vine.spacing
    local out = {}
    for i = 0, #rows do
        local a, b = rows[i], rows[i + 1]
        local v = (a ~= nil and b ~= nil) and (a.v + b.v) / 2 or (a ~= nil and a.v + s / 2 or b.v - s / 2)
        local list = {}
        for _, r in ipairs(a ~= nil and b ~= nil and { a, b } or { a or b }) do
            for _, pc in ipairs(r.pieces or { { u1 = r.u1, u2 = r.u2 } }) do
                list[#list + 1] = { u1 = pc.u1, u2 = pc.u2 }
            end
        end
        local pieces = mergePieces(list)
        out[#out + 1] = { v = v, u1 = pieces[1].u1, u2 = pieces[#pieces].u2, pieces = #pieces > 1 and pieces or nil }
    end
    return { angle = vine.angle, rows = out, spacing = s, others = vine.others, straddle = true }
end

-- texte d'empreinte de la vigne (plan refait quand les rangs changent)
function V.hashText(vine)
    local parts = { string.format("%.1f", vine.angle) .. (vine.straddle and "E" or "") .. (vine.wide and "W" or "") .. (vine.side == "right" and "R" or (vine.side == "left" and "L" or "")) }
    for _, r in ipairs(vine.rows) do
        parts[#parts + 1] = string.format("%.1f:%.1f:%.1f", r.v, r.u1, r.u2)
        for _, pc in ipairs(r.pieces or {}) do
            parts[#parts + 1] = string.format("|%.1f:%.1f", pc.u1, pc.u2)
        end
    end
    return table.concat(parts, "/")
end

-- ------------------------------------------------------------------------------------------------------------
-- Couloirs, ordre, zones
-- ------------------------------------------------------------------------------------------------------------
-- ordre de n couloirs avec saut : morceaux de 2 x saut couloirs au moins, entrelacés (i + moitié, i) ; chaque
-- demi-tour saute au moins (moitié - 1) couloirs, tout morceau finit au milieu (saut gardé vers le morceau suivant)
-- (01/12, vigne 249 : départ au 5e couloir, pas dans l'angle) départ au couloir du bord (1), puis l'ordre avec saut sur
-- les couloirs 2..n (son premier couloir est au milieu de son morceau : saut de moitié + 1 depuis le bord)
function V.order(n, skip, loose)
    if n <= 2 then
        return V.orderCore(n, skip)
    end
    local out = { 1 }
    for _, i in ipairs(V.orderCore(n - 1, skip, true, loose)) do
        out[#out + 1] = i + 1
    end
    return out
end

-- loose (outil traîné) : skip = saut le plus court voulu (2 rayons) ; morceaux de 2 x saut à 2 x saut + 3 couloirs
-- quand c'est possible (sauts de saut à saut + 2) pour ne pas tourner plus loin que nécessaire
function V.orderCore(n, skip, middleFirst, loose)
    local out = {}
    if n <= 0 then
        return out
    end
    local size = math.max(2, 2 * skip)
    local chunks = math.max(1, math.floor(n / size))
    if loose then
        local c = math.max(1, math.ceil(n / (size + 3)))
        if n / c >= size then
            chunks = c
        end
    end
    local base, extra = math.floor(n / chunks), n % chunks
    local first = 0
    for c = 1, chunks do
        local len = base + (c <= extra and 1 or 0)
        local h = math.ceil(len / 2)
        if len % 2 == 0 then
            for i = 1, h do
                out[#out + 1] = first + h + i
                out[#out + 1] = first + i
            end
        else
            local from = #out
            for i = 1, h - 1 do
                out[#out + 1] = first + i
                out[#out + 1] = first + h + i
            end
            out[#out + 1] = first + h
            -- premier morceau impair après le couloir du bord : pris à l'envers (départ en son milieu, saut gardé)
            if middleFirst and c == 1 then
                local a, b = from + 1, #out
                while a < b do
                    out[a], out[b] = out[b], out[a]
                    a, b = a + 1, b - 1
                end
            end
        end
        first = first + len
    end
    return out
end

-- couloirs d'une vigne pour un outil de largeur `width` : liste de { v, u1, u2 } triée par v ; nil, raison si
-- l'outil ne passe pas
function V.lanes(vine, width, boundary, back, radius, obstacleAt)
    local geo, R = FPPlanGeometry, FPPlanRows
    local f = R.frame(vine.angle)
    local rows = vine.rows
    local need = width + 2 * (V.ROW_HALF + V.SIDE_CLEAR)
    if vine.straddle or vine.wide then
        need = 0 -- (02/12) vendangeuse ; traitement : rampe au-dessus des rangs, tracteur dans le couloir
    end
    if vine.straddle then
        need = 0 -- (02/12) vendangeuse : faite pour l'écart des rangs, roues dans les couloirs (largeur de coupe sans objet)
    end
    local lanes = {}
    local function inside(u, v)
        local x, z = R.toXZ(f, u, v)
        return boundary == nil or geo.inside(boundary, x, z)
    end
    -- dépassement du bout des rangs : arrière de l'outil + END_EXTRA, réduit mètre par mètre tant que le demi-tour
    -- (un rayon devant) ne tient pas dans le contour
    local extra = V.END_EXTRA + math.abs(tonumber(back) or 0)
    local ahead = tonumber(radius) or 0
    -- (01/12, vigne 249 : muret au bout ouest, poteaux au bout est, demi-tours tous invalides et tracteur arrêté contre
    -- le muret) place libre au-delà du bout des rangs, mètre par mètre : contour, obstacle sondé dans l'axe du couloir
    -- (poteau, muret, arbre), rang d'une autre vigne ; la ligne s'arrête un rayon avant cette limite
    local others = {}
    for _, r in ipairs(vine.others or {}) do
        local fo = R.frame(r.angle)
        local ax, az = R.toXZ(fo, r.u1, r.v)
        local bx, bz = R.toXZ(fo, r.u2, r.v)
        others[#others + 1] = { ax = ax, az = az, bx = bx, bz = bz }
    end
    local function nearOther(x, z)
        for _, o in ipairs(others) do
            local dx, dz = o.bx - o.ax, o.bz - o.az
            local l2 = dx * dx + dz * dz
            local t = l2 > 0 and math.max(0, math.min(1, ((x - o.ax) * dx + (z - o.az) * dz) / l2)) or 0
            local px, pz = o.ax + dx * t, o.az + dz * t
            if (px - x) ^ 2 + (pz - z) ^ 2 < V.OTHER_CLEAR * V.OTHER_CLEAR then
                return true
            end
        end
        return false
    end
    V.endStats = V.endStats or {}
    local function reach(u, dir, v)
        local free, what = extra + ahead, nil
        for s = 1, math.ceil(extra + ahead) do
            local x, z = R.toXZ(f, u + dir * s, v)
            if not inside(u + dir * s, v) then
                free, what = s - 1, nil
                break
            end
            if nearOther(x, z) then
                free, what = s - 1, "rang d'une autre vigne"
                break
            end
            if obstacleAt ~= nil then
                local okO, name = pcall(obstacleAt, x, z, V.END_PROBE_HALF)
                if okO and name ~= nil then
                    free, what = s - 1, tostring(name)
                    break
                end
            end
        end
        -- l'outil sort toujours du rang avant le virage (arrière de l'outil + 1 m), si la place le permet
        local e = math.max(0, math.min(extra, free - ahead))
        if what ~= nil then
            e = math.min(math.max(e, math.abs(tonumber(back) or 0) + V.END_EXTRA), math.max(0, free - 1))
        end
        if what ~= nil then
            V.endStats[#V.endStats + 1] = { what = what, free = free, e = e }
        end
        return u + dir * e
    end
    local function add(v, u1, u2)
        lanes[#lanes + 1] = { v = v, u1 = reach(u1, -1, v), u2 = reach(u2, 1, v), rawU1 = u1, rawU2 = u2 }
    end
    local side = math.max(vine.spacing / 2, need / 2)
    local r1, rn = rows[1], rows[#rows]
    -- (02/12) vendangeuse : pas de ligne hors de la vigne (rien à récolter dans l'herbe du bord)
    if not vine.straddle and inside(r1.u1, r1.v - side - width / 2) and inside(r1.u2, r1.v - side - width / 2) then
        add(r1.v - side, r1.u1, r1.u2)
    end
    local narrow = nil
    for i = 1, #rows - 1 do
        local a, b = rows[i], rows[i + 1]
        local gap = b.v - a.v
        if gap < need then
            narrow = narrow == nil and gap or math.min(narrow, gap)
        else
            add((a.v + b.v) / 2, math.min(a.u1, b.u1), math.max(a.u2, b.u2))
        end
    end
    if narrow ~= nil then
        return nil, string.format("outil de %.1f m trop large pour les rangs de vigne (couloir de %.1f m, il faut %.1f m)", width, narrow, need)
    end
    if not vine.straddle and inside(rn.u1, rn.v + side + width / 2) and inside(rn.u2, rn.v + side + width / 2) then
        add(rn.v + side, rn.u1, rn.u2)
    end
    return lanes
end

-- (01/12, 1.5.2.0 parcelle 249 : « baisse trop tôt », outil baissé 5,8 m avant le début de la ligne, elle-même 2,7 m
-- avant les piquets ; règle : 1 m avant les piquets suffit) point de baisse de chaque couloir avancé à LOWER_BEFORE m
-- avant le premier piquet : le début de la ligne (fin du demi-tour) garde sa place, outil levé jusqu'au nouveau point.
-- Fait après la couverture (la bande d'herbe avant le rang n'est pas comptée en moins). Rend le nombre de baisses avancées.
V.LOWER_BEFORE = 1.0
-- (01/12) demi-tour : ligne droite dans l'axe du rang suivant avant son début (outil), la plus longue qui passe ;
-- 4 m = ce que permet un bout de rang de 14 m ; muret à 8 m du dernier piquet : 1 m (l attelage fait 6,8 m)
V.ENTRY_ALIGN = { 4.0, 2.0, 1.0 }
function V.lateLower(wps, vine, lanes)
    if type(wps) ~= "table" or vine == nil or lanes == nil then
        return 0
    end
    local R = FPPlanRows
    local f = R.frame(vine.angle)
    local moved = 0
    local i = 1
    while i < #wps do
        local w, nx = wps[i], wps[i + 1]
        if w.lower == true and not w.reverse and not nx.reverse and nx.raise ~= true then
            local u0, v0 = R.toUV(f, w.x, w.z)
            local u1, v1 = R.toUV(f, nx.x, nx.z)
            local lane = nil
            for _, l in ipairs(lanes) do
                -- (01/12) blocs : plusieurs couloirs sur la même ligne, celui qui contient le point
                if math.abs(v0 - l.v) < 0.6 and math.abs(v1 - l.v) < 0.6 and u0 >= l.u1 - 1 and u0 <= l.u2 + 1 then
                    lane = l
                    break
                end
            end
            if lane ~= nil and lane.rawU1 ~= nil and math.abs(u1 - u0) > 1e-6 then
                local dir = u1 > u0 and 1 or -1
                local ut = dir > 0 and (lane.rawU1 - V.LOWER_BEFORE) or (lane.rawU2 + V.LOWER_BEFORE)
                -- seulement si le point visé est entre le début de la ligne et le point suivant
                if (ut - u0) * dir > 0.2 and (u1 - ut) * dir > 0.2 then
                    local x, z = R.toXZ(f, ut, lane.v)
                    local p = {}
                    for k, val in pairs(nx) do
                        p[k] = val
                    end
                    p.x, p.z, p.lower, p.raise = x, z, true, false
                    w.lower = false
                    table.insert(wps, i + 1, p)
                    moved = moved + 1
                    i = i + 1
                end
            end
        end
        i = i + 1
    end
    return moved
end

-- (02/12 soir) prétailleuse (vine.side) : plan normal (tous les couloirs, milieu du couloir) ; chaque passe droite
-- outil baissé (baisse -> levée, sans recul) est décalée vers le rang du côté de l'outil, tracteur à V.SIDE_REACH du rang
function V.sideShiftOf(vine)
    local half = vine.spacing / 2
    return math.max(0, half - math.min(V.SIDE_REACH, half))
end

function V.sideShift(wps, vine)
    if type(wps) ~= "table" or vine == nil or vine.side == nil then
        return 0
    end
    local sh = V.sideShiftOf(vine)
    if sh <= 0 then
        return 0
    end
    local sg = vine.side == "left" and -1 or 1
    local n, i = 0, 1
    while i <= #wps do
        local a = wps[i]
        if a.lower == true and not a.reverse then
            local j = i + 1
            while j <= #wps and wps[j].raise ~= true and not wps[j].reverse do
                j = j + 1
            end
            local b = wps[j]
            if b ~= nil and b.raise == true and not b.reverse then
                local dx, dz = b.x - a.x, b.z - a.z
                local L = math.sqrt(dx * dx + dz * dz)
                local straight = L > 2
                if straight then
                    for k = i + 1, j - 1 do
                        local w = wps[k]
                        if math.abs((w.x - a.x) * dz - (w.z - a.z) * dx) / L > 0.2 then
                            straight = false
                            break
                        end
                    end
                end
                if straight then
                    -- droite du véhicule = (-dz, dx) (repère x, z du jeu, comme FieldPlanOrder.traverse)
                    local ox, oz = -dz / L * sh * sg, dx / L * sh * sg
                    -- bouts droits du demi-tour dans l'axe de la passe (arrivée et sortie) décalés aussi : le tracteur
                    -- se décale dans la courbe, pas au moment de baisser l'outil
                    local function onLine(w)
                        return w ~= nil and not w.reverse and math.abs((w.x - a.x) * dz - (w.z - a.z) * dx) / L <= 0.2
                    end
                    local k0, k1 = i, j
                    while k0 > 1 and onLine(wps[k0 - 1]) and not wps[k0 - 1].raise do
                        k0 = k0 - 1
                    end
                    while k1 < #wps and onLine(wps[k1 + 1]) and not wps[k1 + 1].lower do
                        k1 = k1 + 1
                    end
                    for k = k0, k1 do
                        wps[k].x, wps[k].z = wps[k].x + ox, wps[k].z + oz
                    end
                    n = n + 1
                end
                i = j
            end
        end
        i = i + 1
    end
    return n
end

-- bloc de lignes du générateur : les couloirs dans l'ordre avec saut ; nil, raison si l'outil ne passe pas
-- (01/12, vigne 249 : petit bloc au bout de certains rangs, après une allée) blocs d'une vigne : morceaux de rangs
-- voisins qui se chevauchent en long ; liste de sous-vignes { angle, rows, spacing, others } (les morceaux des autres
-- blocs comptent comme rangs voisins : bouts de couloir arrêtés avant eux). Une seule sous-vigne si aucun rang n'a
-- d'allée de BLOCK_GAP m.
function V.split(vine)
    local split = false
    for _, r in ipairs(vine.rows) do
        if r.pieces ~= nil then
            split = true
            break
        end
    end
    if not split then
        return { vine }
    end
    local items = {}
    for k, r in ipairs(vine.rows) do
        for _, pc in ipairs(r.pieces or { { u1 = r.u1, u2 = r.u2 } }) do
            items[#items + 1] = { k = k, v = r.v, u1 = pc.u1, u2 = pc.u2 }
        end
    end
    -- réunion : morceaux de deux rangs voisins (ordre des rangs) qui se chevauchent en long
    local parent = {}
    for i = 1, #items do
        parent[i] = i
    end
    local function find(i)
        while parent[i] ~= i do
            parent[i] = parent[parent[i]]
            i = parent[i]
        end
        return i
    end
    for i = 1, #items do
        for j = i + 1, #items do
            local a, b = items[i], items[j]
            if b.k == a.k + 1 and math.min(a.u2, b.u2) - math.max(a.u1, b.u1) > 0 then
                parent[find(j)] = find(i)
            end
        end
    end
    local byRoot, list = {}, {}
    for i, it in ipairs(items) do
        local r = find(i)
        if byRoot[r] == nil then
            byRoot[r] = { items = {} }
            list[#list + 1] = byRoot[r]
        end
        local g = byRoot[r].items
        g[#g + 1] = it
    end
    local out = {}
    for bi, b in ipairs(list) do
        -- deux morceaux d'un même rang dans un bloc (réunis par un rang voisin sans allée) : un seul rang
        local rows, byK = {}, {}
        for _, it in ipairs(b.items) do
            local r = byK[it.k]
            if r == nil then
                r = { v = it.v, u1 = it.u1, u2 = it.u2 }
                byK[it.k] = r
                rows[#rows + 1] = r
            else
                r.u1, r.u2 = math.min(r.u1, it.u1), math.max(r.u2, it.u2)
            end
        end
        table.sort(rows, function(a, c) return a.v < c.v end)
        local others = {}
        for _, o in ipairs(vine.others or {}) do
            others[#others + 1] = o
        end
        for bj, ob in ipairs(list) do
            if bj ~= bi then
                for _, it in ipairs(ob.items) do
                    others[#others + 1] = { angle = vine.angle, v = it.v, u1 = it.u1, u2 = it.u2 }
                end
            end
        end
        -- (02/12) réglages de l'outil gardés dans chaque bloc (côté de la prétailleuse, pulvé un couloir sur deux, outil traîné) :
        -- ils étaient perdus, la prétailleuse roulait au milieu du couloir
        out[#out + 1] = { angle = vine.angle, rows = rows, spacing = vine.spacing, others = #others > 0 and others or nil, straddle = vine.straddle,
            side = vine.side, wide = vine.wide, trailed = vine.trailed }
    end
    -- le plus grand bloc d'abord
    table.sort(out, function(a, c) return #a.rows > #c.rows end)
    return out
end

-- largeur des allées entre blocs (journal) : plus courte et plus longue
local function gapsOf(vine)
    local lo, hi = math.huge, 0
    for _, r in ipairs(vine.rows) do
        local p = r.pieces
        for k = 2, #(p or {}) do
            local g = p[k].u1 - p[k - 1].u2
            lo, hi = math.min(lo, g), math.max(hi, g)
        end
    end
    return lo, hi
end

function V.blocks(vine, width, radius, boundary, back, obstacleAt)
    local subs = V.split(vine)
    if #subs <= 1 then
        return V.blockOne(subs[1] or vine, width, radius, boundary, back, obstacleAt)
    end
    local lo, hi = gapsOf(vine)
    log("vigne : %d blocs séparés par une allée de %.1f à %.1f m (blocs si %.0f m au moins), chaque bloc fini avant le suivant", #subs, lo, hi, V.BLOCK_GAP)
    local blocks, lanes = {}, {}
    for bi, sv in ipairs(subs) do
        if #sv.rows >= 1 then
            sv.spacing = sv.spacing or vine.spacing
            local b, why, l = V.blockOne(sv, width, radius, boundary, back, obstacleAt)
            if b == nil then
                return nil, why
            end
            for _, bk in ipairs(b) do
                bk.index = #blocks + 1
                blocks[#blocks + 1] = bk
            end
            for _, ln in ipairs(l or {}) do
                lanes[#lanes + 1] = ln
            end
            log("vigne : bloc %d, %d rang(s), %d couloir(s)", bi, #sv.rows, #(l or {}))
        end
    end
    table.sort(lanes, function(a, c) if math.abs(a.v - c.v) > 0.01 then return a.v < c.v end return a.u1 < c.u1 end)
    return blocks, nil, lanes
end

function V.blockOne(vine, width, radius, boundary, back, obstacleAt)
    V.endStats = {}
    local lanes, why = V.lanes(vine, width, boundary, back, radius, obstacleAt)
    if #V.endStats > 0 then
        local by, minFree = {}, math.huge
        for _, st in ipairs(V.endStats) do
            by[st.what] = (by[st.what] or 0) + 1
            minFree = math.min(minFree, st.free)
        end
        local parts = {}
        for w, n in pairs(by) do
            parts[#parts + 1] = string.format("%s %d", w, n)
        end
        table.sort(parts)
        log("vigne : %d bout(s) de couloir raccourci(s) avant un obstacle (%s), place libre la plus courte %.0f m au-delà du bout des rangs",
            #V.endStats, table.concat(parts, ", "), minFree)
    end
    if lanes == nil then
        return nil, why
    end
    -- (02/12) traitement large (au moins WIDE_TWO écarts) : un couloir sur deux (couloirs entre les rangs 1-2, 3-4…,
    -- plus le dernier si le nombre de rangs est impair), aucun couloir hors de la vigne
    local every = 1
    if vine.wide and not vine.straddle and (tonumber(width) or 0) >= V.WIDE_TWO * vine.spacing then
        every = 2
        local inner = {}
        for _, l in ipairs(lanes) do
            if l.v > vine.rows[1].v and l.v < vine.rows[#vine.rows].v then
                inner[#inner + 1] = l
            end
        end
        local kept = {}
        for i = 1, #inner, 2 do
            kept[#kept + 1] = inner[i]
        end
        if #inner > 0 and #inner % 2 == 0 then
            kept[#kept + 1] = inner[#inner] -- nombre de rangs impair : le dernier rang avec le dernier couloir
        end
        log("vigne : traitement de %.1f m : un passage tous les deux couloirs (%d sur %d)", width, #kept, #lanes)
        lanes = kept
    end
    -- (02/12) prétailleuse (vine.side) : un passage par RANG ; chaque rang garde ses deux couloirs (v et alt), le sens
    -- de passage choisit celui qui met le rang du côté de l'outil (FieldPlanOrder.traverse) ; ligne du tracteur à
    -- V.SIDE_REACH du rang (pas au milieu du couloir : les brosses n'atteignaient pas le rang)
    local sideRows = nil
    if V.SIDE_ONE_PASS and vine.side ~= nil and not vine.straddle and every == 1 then
        sideRows = {}
        local half, tol = vine.spacing / 2, V.SIDE_LANE * vine.spacing
        local function laneAt(v)
            local best, bd = nil, tol
            for i, l in ipairs(lanes) do
                local d = math.abs(l.v - v)
                if d <= bd then
                    best, bd = i, d
                end
            end
            return best
        end
        local alone = 0
        for _, r in ipairs(vine.rows) do
            local a, b = laneAt(r.v - half), laneAt(r.v + half)
            if a ~= nil or b ~= nil then
                local la, lb = lanes[a or b], b ~= nil and a ~= nil and lanes[b] or nil
                local reach = math.min(V.SIDE_REACH, half)
                local function toward(lv)
                    return r.v + (lv >= r.v and reach or -reach)
                end
                local e = { v = toward(la.v), u1 = la.u1, u2 = la.u2, lane = a or b, row = r.v, side = vine.side }
                if lb ~= nil then
                    e.alt = { v = toward(lb.v), u1 = lb.u1, u2 = lb.u2, lane = b }
                else
                    alone = alone + 1
                end
                sideRows[#sideRows + 1] = e
            end
        end
        log("vigne : prétailleuse à %s : un passage par rang (%d rangs, %d sans couloir de l'autre côté), tracteur à %.2f m du rang",
            vine.side == "right" and "droite" or "gauche", #sideRows, alone, math.min(V.SIDE_REACH, half))
    end
    local step = math.max(0.5, vine.spacing * every)
    -- saut : assez de couloirs pour un demi-tour en avant (2 rayons), moitié - 1 au moins
    local skip = math.max(1, math.min(vine.trailed and V.SKIP_MAX_TRAILED or V.SKIP_MAX, math.ceil(2 * radius / step) + 1))
    if vine.straddle then
        -- (02/12) vendangeuse : 3 rangs si le demi-tour en avant y tient (2 rayons), sinon 6
        skip = V.STRADDLE_SKIPS[#V.STRADDLE_SKIPS]
        for _, k in ipairs(V.STRADDLE_SKIPS) do
            if k * step >= 2 * radius then
                skip = k
                break
            end
        end
    end
    local loose = vine.trailed and not vine.straddle or nil
    if loose then
        -- (02/12) outil traîné : demi-tour en avant, saut le plus court = 2 rayons (au plus SKIP_MAX_TRAILED)
        skip = math.max(1, math.min(V.SKIP_MAX_TRAILED, math.ceil(2 * radius / step)))
    end
    local order = V.order(sideRows ~= nil and #sideRows or #lanes, skip, loose)
    local rows = {}
    for k, i in ipairs(order) do
        local l = sideRows ~= nil and sideRows[i] or lanes[i]
        rows[k] = { v = l.v, u1 = l.u1, u2 = l.u2, raw1 = l.u1, raw2 = l.u2, sin1 = 1, sin2 = 1, lane = sideRows ~= nil and l.lane or i,
            row = l.row, side = l.side, alt = l.alt }
    end
    local jump = math.huge
    for k = 2, #order do
        jump = math.min(jump, math.abs(order[k] - order[k - 1]))
    end
    log("vigne : %d rangs espacés de %.1f m, %d couloir(s), demi-tours vers un couloir à %s couloir(s) au moins (rayon %.1f m)", #vine.rows,
        vine.spacing, #lanes, #order > 1 and tostring(jump) or "-", radius)
    if #rows == 0 then
        return {}, nil, lanes
    end
    return { { rows = rows, index = 1, vine = true } }, nil, lanes
end

local function rect(f, u1, u2, v1, v2)
    local R = FPPlanRows
    local out = {}
    for _, c in ipairs({ { u1, v1 }, { u2, v1 }, { u2, v2 }, { u1, v2 } }) do
        local x, z = R.toXZ(f, c[1], c[2])
        out[#out + 1] = { x = x, z = z }
    end
    return out
end

-- rangs en zones interdites aux manœuvres (rectangles)
function V.rowPolys(vine)
    local f = FPPlanRows.frame(vine.angle)
    local out = {}
    for _, r in ipairs(vine.rows) do
        for _, pc in ipairs(r.pieces or { r }) do
            out[#out + 1] = rect(f, pc.u1, pc.u2, r.v - V.ROW_HALF, r.v + V.ROW_HALF) -- (01/12) allée entre blocs libre
        end
    end
    for _, r in ipairs(vine.others or {}) do
        out[#out + 1] = rect(FPPlanRows.frame(r.angle), r.u1, r.u2, r.v - V.ROW_HALF, r.v + V.ROW_HALF)
    end
    return out
end

-- conduite (chemins, lignes d'approche, recul) : fonction (x, z) -> true si le point est sur un rang (bande de
-- DRIVE_BAND m de chaque côté), rangs de la vigne et rangs voisins dans le contour
function V.rowTest(vine)
    local sets = {}
    local function addSet(angle, rows)
        local f = FPPlanRows.frame(angle)
        local list = {}
        for _, r in ipairs(rows) do
            list[#list + 1] = r
        end
        table.sort(list, function(a, b) return a.v < b.v end)
        sets[#sets + 1] = { f = f, rows = list }
    end
    addSet(vine.angle, vine.rows)
    for _, r in ipairs(vine.others or {}) do
        addSet(r.angle, { r })
    end
    local band = V.ROW_HALF + V.DRIVE_BAND
    local fn
    fn = function(x, z)
        for _, st in ipairs(sets) do
            local u, v = FPPlanRows.toUV(st.f, x, z)
            local lo, hi = 1, #st.rows
            while lo < hi do
                local mid = math.floor((lo + hi) / 2)
                if st.rows[mid].v < v - band then
                    lo = mid + 1
                else
                    hi = mid
                end
            end
            for k = lo, math.min(lo + 1, #st.rows) do
                local r = st.rows[k]
                if math.abs(r.v - v) <= band and u >= r.u1 - V.ROW_END_CLEAR and u <= r.u2 + V.ROW_END_CLEAR then
                    if r.pieces == nil then
                        return true
                    end
                    -- (01/12) allée entre deux blocs : libre
                    for _, pc in ipairs(r.pieces) do
                        if u >= pc.u1 - V.ROW_END_CLEAR and u <= pc.u2 + V.ROW_END_CLEAR then
                            return true
                        end
                    end
                end
            end
        end
        return false
    end
    V.laneSets[fn] = sets
    return fn
end

-- (01/12, vigne 249 : capteur qui laissait foncer dans les pieds en travers) tracteur (x, z, cap hx, hz) dans l'axe
-- d'un couloir de la vigne de la fonction rowTest : cap à moins de LANE_ANG du sens des rangs, à moins de LANE_LAT
-- du milieu entre deux rangs voisins, entre leurs bouts (LANE_END m de marge pour l'entrée)
V.LANE_ANG = math.rad(10)
V.LANE_LAT = 0.4
V.LANE_END = 6
V.laneSets = setmetatable({}, { __mode = "k" })
function V.inLane(test, x, z, hx, hz)
    local sets = test ~= nil and V.laneSets[test] or nil
    if sets == nil or hx == nil then
        return false
    end
    local st = sets[1]
    local f, rows = st.f, st.rows
    local u, v = FPPlanRows.toUV(f, x, z)
    local hu, hv = FPPlanRows.toUV(f, hx, hz)
    if math.abs(hv) > math.sin(V.LANE_ANG) then
        return false
    end
    for k = 1, #rows - 1 do
        local a, b = rows[k], rows[k + 1]
        if b.v - a.v <= V.MAX_SPACING and v > a.v and v < b.v then
            local mid = (a.v + b.v) / 2
            local u1, u2 = math.max(a.u1, b.u1), math.min(a.u2, b.u2)
            return math.abs(v - mid) <= V.LANE_LAT and u >= u1 - V.LANE_END and u <= u2 + V.LANE_END
        end
    end
    return false
end

-- distance (m, signée) le long de (dx, dz) du point (x, z) au premier pied du couloir où il se trouve, ou nil
function V.laneStakeDist(test, x, z, dx, dz)
    local sets = test ~= nil and V.laneSets[test] or nil
    if sets == nil or dx == nil then
        return nil
    end
    local f, rows = sets[1].f, sets[1].rows
    local u, v = FPPlanRows.toUV(f, x, z)
    local hu, hv = FPPlanRows.toUV(f, dx, dz)
    if math.abs(hv) > math.sin(V.LANE_ANG) then
        return nil
    end
    for k = 1, #rows - 1 do
        local a, b = rows[k], rows[k + 1]
        if b.v - a.v <= V.MAX_SPACING and v > a.v and v < b.v then
            if hu > 0 then
                return math.min(a.u1, b.u1) - u
            end
            return u - math.max(a.u2, b.u2)
        end
    end
    return nil
end

-- rangs d'un plan de vigne rangé (relus sur la carte avec son contour) : fonction de V.rowTest, ou nil
function V.rowTestFor(plan)
    if type(plan) ~= "table" or plan.vine ~= true or type(plan.boundary) ~= "table" or #plan.boundary < 3 then
        return nil
    end
    local inp = { boundary = plan.boundary, vineStraddle = plan.vineStraddle == true }
    local ok = pcall(V.attach, inp)
    if not ok or inp.vine == nil then
        return nil
    end
    return V.rowTest(inp.vine)
end

-- surface à travailler : contour = rectangle des couloirs, trous = bandes entre deux couloirs voisins
function V.coverArea(vine, lanes, width)
    local f = FPPlanRows.frame(vine.angle)
    local u1, u2 = math.huge, -math.huge
    for _, l in ipairs(lanes) do
        u1, u2 = math.min(u1, l.u1), math.max(u2, l.u2)
    end
    local hw = width / 2
    -- (01/12) blocs : couloirs d'une même ligne réunis (plusieurs morceaux en long)
    local lines = {}
    for _, l in ipairs(lanes) do
        local last = lines[#lines]
        if last ~= nil and math.abs(l.v - last.v) < 0.3 then
            last.parts[#last.parts + 1] = l
        else
            lines[#lines + 1] = { v = l.v, parts = { l } }
        end
    end
    local outer = rect(f, u1, u2, lines[1].v - hw, lines[#lines].v + hw)
    local holes = {}
    for i = 1, #lines do
        local l, nx = lines[i], lines[i + 1]
        if nx ~= nil and nx.v - hw > l.v + hw + 0.05 then
            holes[#holes + 1] = rect(f, u1, u2, l.v + hw, nx.v - hw)
        end
        -- bouts et allées d'une ligne plus courte que le rectangle
        table.sort(l.parts, function(a, b) return a.u1 < b.u1 end)
        local at = u1
        for _, pt in ipairs(l.parts) do
            if pt.u1 > at + 0.05 then
                holes[#holes + 1] = rect(f, at, pt.u1, l.v - hw, l.v + hw)
            end
            at = math.max(at, pt.u2)
        end
        if at < u2 - 0.05 then
            holes[#holes + 1] = rect(f, at, u2, l.v - hw, l.v + hw)
        end
    end
    return outer, holes
end
