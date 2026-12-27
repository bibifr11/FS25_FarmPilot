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
V.PLAN_VERSION = 46  -- [FP Vigne-ordre-unique] 46 = un seul ordre pour toute la vigne, sauts de 3 à 5 couloirs (5/12) ; [FP Vigne-formes 1.6.5.6] 44 = formes fixes de bout de rang (plans refaits) ; version des plans de vigne, rangée avec le plan (vineGen) : plan de vigne rangé plus ancien refait (FieldPlanStale.sameInput) ; 2 = bouts de rangs courts (1/12) ; 3 = pieds de vigne plus comptés comme obstacles (1/12) ; 4 = pieds de vigne reconnus par l'objet vigne posé (1/12) ; 5 = outil baissé 1 m avant le premier piquet (1/12) ; 6 = demi-tours finis dans l'axe du rang (1/12) ; 7 = blocs séparés par une allée (1/12) ; 8 = départ au couloir du bord (1/12) ; 9 = outil 0,20 m au plus après le dernier piquet (1/12) ; 10 = traitement un couloir sur deux, outil traîné en avant (2/12) ; 11 = prétailleuse, rang du côté de l'outil (2/12) ; 12 = un couloir sur deux seulement si l'outil couvre deux couloirs (2/12), 13 = prétailleuse : tracteur à 0,93 m du rang (2/12), 14 = prétailleuse à 0,98 m (2/12), 15 = prétailleuse à 0,88 m (2/12), 16 = côté de la prétailleuse gardé dans les blocs, 1,40 m (2/12), 17 = prétailleuse : plan normal, tous les couloirs (2/12), 18 = passes rapprochées du rang de l'outil (2/12 soir), 19 = rang à 1,30 m, bouts droits des demi-tours décalés aussi (2/12 soir), 20 = brosses sur leur rang : passe jamais raccourcie (2/12 soir), 21 = demi-tours au braquage à fond + 0,25 m (2/12 soir), 22 = prétailleuse : passe commencée essieu au premier pied, sonde des obstacles à 0,25 m (3/12), 23 = outil porté derrière : couloir voisin, demi-tour en 3 temps (3/12), 24 = rang voisin seulement pour le travail du sol (3/12), 25 = pulvé large : un passage tous les N couloirs couverts (3/12), 26 = outil traîné : recul dans le couloir fini, équerres courtes, pulvé à la largeur de la cuve (4/12), 27 = genre de travail du jeu (vineKind) (4/12), 28 = demi-tour en étoile, outil traîné à l'étroit (4/12), 29 = étoile refaite (même simulation que le contrôle) (4/12), 30 = passes jamais raccourcies après un demi-tour raté (calcul plus rapide) (4/12), 31 = passe détachée : remontée par le couloir déjà fait (4/12), 32 = pulvé compté à la largeur de ses pneus (4/12), 33 = demi-tour prévu écrit dans le fichier des plans (4/12), 34 = étoile braquée à 80 %, 4 m droits avant le couloir, attelage jusqu'à 60° en vigne (4/12), 35 = étoile finie outil dans l'axe du couloir, recul final gardé au lieu d'une passe avancée (4/12), 36 = pulvé : aucune ligne hors de la vigne, demi-tour recul droit puis avant, passe jamais raccourcie (5/12), 37 = pulvé : couloirs du bord refaits, groupe de couloirs fini à côté du suivant (5/12), 38 = outil traîné : recul jusqu'à l'essieu arrière au bout du rang, demi-tour à 3, 4 puis 5 couloirs (5/12), 39 = passe prise par l'autre bout retirée (calcul trop long), choix gardés pendant le calcul étalé (5/12), 40 = passe prise par l'autre bout remise (essai seulement au bout bloqué), un seul calcul (aucun tour en vigne) (5/12), 41 = pulvé traîné un couloir par passage : rotation à 3 rangs (5/12), 42 = aucun demi-tour dans le plan, calculé sur place au bout de la ligne (5/12), 43 = Mercury : rotation à 4 rangs (5/12), 45 = tracteur au milieu du couloir pour tous les outils (5/12)
V.TURN_MARGIN = 0.25     -- (02/12 soir) m : outil porté en vigne, rayon des demi-tours = braquage à fond du tracteur + cette marge
V.SKIP_MAX = 3        -- « tourner à 3 rangs » : morceaux de 6 couloirs, demi-tours à 3 puis 2 couloirs (6 = tourner à 6 rangs)
V.WIDE_TWO = 1.95          -- (02/12) traitement : largeur de travail >= 2 écarts de rangs (à 2,5 % près) = un passage tous les deux couloirs, le sol de deux couloirs couvert ; plus étroit (turbine 4 m) = chaque couloir
V.WIDE_LANE_K = 0.975      -- (03/12) traitement large : couloirs couverts par passage = largeur / (0,975 x écart), arrondi en dessous (9,5 m pour 3 m : 3)
V.TANK_DEFAULT = 2.0        -- (04/12) pulvé de vigne : largeur de cuve prise pour les manœuvres si le jeu ne la donne pas (bras aériens)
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
V.LEN_GROUP = 15      -- m : (05/12) couloirs voisins dont un bout diffère de plus : groupes faits l'un après l'autre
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
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.FieldPlanVines = fpp -- [morceau]
fpp.V, fpp.log = V, log -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanVinesOrder.lua", g_currentModDirectory)) -- ordre et rotation des couloirs -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanVinesLanes.lua", g_currentModDirectory)) -- couloirs, baisse tardive, décalage de côté -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanVinesBlocks.lua", g_currentModDirectory)) -- blocs de rangs -- [morceau]
source(Utils.getFilename("scripts/FieldPlan/FieldPlanVinesTest.lua", g_currentModDirectory)) -- position par rapport aux rangs et surface couverte -- [morceau]
