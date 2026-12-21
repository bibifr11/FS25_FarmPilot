-- ============================================================================================================
-- FarmPilot : FieldPlanRouteDraw.lua
-- Plan du champ dessiné au sol comme les routes de FarmPilot : mêmes objets 3D (ADDrawingManager : lignes, flèches,
-- points, marqueur de destination), mêmes couleurs, même distance d'affichage.
-- 17/11/2026 ; 18/11/2026 : chaque point dessiné comme le trajet d'un véhicule (sphère sur une tige, ligne en l'air).
--
-- Règles appliquées :
-- - une seule ligne continue par véhicule, dans l'ordre de passage (points du plan) ; les anneaux de fourrière du
--   plan ne sont dessinés à part que si aucun point de fourrière n'est dans le parcours ;
-- - couleurs prises dans les couleurs des routes (AutoDrive.currentColors, donc réglables comme elles) :
--   lignes = route principale (ad_color_singleConnection), fourrières = route à double sens
--   (ad_color_dualConnection), outil levé (demi-tours, liaisons, entrée, sortie) = route secondaire
--   (ad_color_subPrioSingleConnection), reculs = route en marche arrière (ad_color_reverseConnection), manœuvre
--   invalide = croisement (ad_color_intersectionConnection) ; points du parcours = point suivant de l'éditeur
--   (ad_color_nextNode) ; plusieurs véhicules : les lignes prennent la couleur du véhicule ;
-- - même épaisseur que les routes (échelle 1, réglage « taille des lignes » appliqué par ADDrawingManager), même
--   hauteur (ADDrawingManager ajoute la hauteur des routes au sol du terrain) ;
-- - chaque point dessiné EXACTEMENT comme le trajet d'un véhicule qui roule (Specialization.lua, AutoDrive:onDrawUIInfo,
--   canal de debug « infos trajet » DC_PATHINFO ; même dessin dans PathFinderModule:update) : ligne au sol vers le
--   point + sa flèche, tige verticale du sol à la sphère, sphère (taille SPHERE_SCALE, éclat SPHERE_ALPHA) à
--   STEM_HEIGHT m, ligne en l'air entre les sphères + sa flèche ; mêmes appels ADDrawingManager, même ordre, même
--   hauteur (réglage « hauteur des lignes » : au sol -> sphères à 4 m ; au-dessus du chauffeur -> sphères au sol),
--   couleur du type de liaison (ligne, fourrière, outil levé, recul, invalide) pour tout le point (R.drawPoint) ;
-- - une flèche de sens par liaison (comme le trajet) ; liaison coupée tous les STEP m au plus (une sphère tous les
--   STEP m sur les longues lignes droites, suit le relief), points du plan plus serrés que MIN_STEP regroupés ;
-- - entrée du champ : marqueur de destination des routes et son nom au-dessus, comme une destination ;
-- - numéros des lignes gardés (texte au début de chaque ligne), au plus MAX_LABELS par image ;
-- - petits PC : seulement à moins de la distance d'affichage des routes (AutoDrive.drawDistance) de la caméra, au
--   plus MAX_CONNECTIONS points par image (6 objets chacun), les plus proches d'abord (coupe ronde) ; la liste visible n'est recalculée que si la
--   caméra a bougé de REFRESH_MOVE m (sinon mêmes objets, rien à redessiner pour ADDrawingManager).
--
-- - (18/11) vue : seulement pour le véhicule où est le joueur, 30 m devant / 10 m derrière ou plan entier, interrupteur
--   sauvegardé : FieldPlanRouteView.lua (R.drawList pose une liste de liaisons donnée).
--
-- Branché par : FieldPlanPreview.prepare (build) et FieldPlanPreview.drawState (draw) ; register.lua (liste des
-- fichiers FieldPlan) ; FieldWorkTaskDraw.lua (mêmes couleurs, flèches et points pour fpTrajet).
-- Testé hors jeu : tools/tests/fieldplan/test_route_draw.lua.
-- ============================================================================================================

FPRouteDraw = {}
local R = FPRouteDraw

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
R.STEP = 8                -- m : liaison plus longue coupée (le tracé suit le relief)
R.MIN_STEP = 3            -- m : points du plan plus serrés regroupés (sphères lisibles dans les virages)
R.TURN_DEG = 5            -- degrés : le tracé tourne, point gardé dès MIN_STEP m
R.ARROW_EVERY = 16        -- m : repère de changement de sens gardé dans la construction (flag arrow)
R.SCALE = 1               -- épaisseur des lignes et flèches (comme le trajet : 1)
R.SPHERE_SCALE = 3        -- taille des sphères (comme le trajet : 3)
R.SPHERE_ALPHA = 0.15     -- éclat des sphères (comme le trajet : 0.15)
R.STEM_HEIGHT = 4         -- m : hauteur de la sphère au bout de sa tige (comme le trajet : 4)
R.CHUNK = 16              -- liaisons par paquet (test de distance par paquet)
R.MAX_CONNECTIONS = 600   -- points (liaisons) dessinés au plus par image -- [FP plan-distance-300m] (200 -> 600)
R.MAX_LABELS = 30         -- numéros de ligne par image
R.REFRESH_MOVE = 4        -- m : caméra déplacée avant de recalculer la liste visible
R.DEFAULT_RANGE = 100     -- m : distance d'affichage si celle des routes est inconnue
R.MAX_RANGE = 300         -- m : lignes du plan affichées jusqu'à 300 m de la caméra -- [FP plan-distance-300m] (150 -> 300)
R.MARKER_TEXT_HEIGHT = 4  -- m : nom de l'entrée au-dessus du marqueur (comme les destinations)

-- style -> clé des couleurs des routes, puis valeur de secours
R.COLORS = {
    row = {"ad_color_singleConnection", {0, 1, 0}},
    headland = {"ad_color_dualConnection", {0, 0, 1}},
    lifted = {"ad_color_subPrioSingleConnection", {1, 0.531, 0.14}},
    reverse = {"ad_color_reverseConnection", {0, 0.569, 0.835}},
    invalid = {"ad_color_intersectionConnection", {1, 0, 0}},
    point = {"ad_color_nextNode", {1, 0.7, 0}},
    text = {"ad_color_markerText", {0.5, 1, 0.5}},
}

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local sqrt, max, ceil = math.sqrt, math.max, math.ceil
R.TURN_COS = math.cos(math.rad(R.TURN_DEG))

local function dist(ax, az, bx, bz)
    return sqrt((bx - ax) ^ 2 + (bz - az) ^ 2)
end

-- couleur d'un style (r, g, b), lue dans les couleurs des routes
function R.color(style)
    local c = R.COLORS[style] or R.COLORS.row
    local cur = AutoDrive ~= nil and AutoDrive.currentColors ~= nil and AutoDrive.currentColors[c[1]] or nil
    if cur ~= nil and cur[1] ~= nil then
        return cur[1], cur[2], cur[3]
    end
    return c[2][1], c[2][2], c[2][3]
end

-- style de la liaison a -> b
function R.styleOf(a, b)
    if a.invalid == true or b.invalid == true then
        return "invalid"
    end
    if b.reverse == true then
        return "reverse"
    end
    -- travail : les deux bouts sur une même ligne ou une même fourrière ; tout le reste (demi-tour, passage d'une
    -- ligne à une fourrière, entrée, sortie) : outil levé
    local ka, kb = a.kind or "row", b.kind or "row"
    if ka == kb and (kb == "row" or kb == "headland") then
        return kb
    end
    return "lifted"
end

-- distance d'affichage des routes
function R.range()
    local d = AutoDrive ~= nil and tonumber(AutoDrive.drawDistance) or nil
    -- [FP plan-distance-300m DEBUT] plan toujours affiché jusqu'à MAX_RANGE, même si la distance des routes est plus courte
    if d == nil or d <= 0 then
        d = R.DEFAULT_RANGE
    end
    return math.max(d, R.MAX_RANGE)
    -- [FP plan-distance-300m FIN]
end

-- ------------------------------------------------------------------------------------------------------------
-- Construction (PUR CALCUL, testable hors jeu)
-- ------------------------------------------------------------------------------------------------------------
-- ajoute la polyligne pts (points du plan) à route ; rowColor = couleur des lignes du véhicule (ou nil)
local function addPath(route, pts, rowColor, closed, forceStyle)
    local n = #pts
    if n < 2 then
        return
    end
    local nodes, conns = route.nodes, route.conns
    local function node(x, z)
        local nd = {x = x, z = z, y = 0}
        nodes[#nodes + 1] = nd
        return nd
    end
    -- points gardés (une sphère chacun) : dernier, changement de style, point suivant à plus de STEP m, ou écart >= MIN_STEP là où le
    -- tracé tourne de plus de TURN_DEG (lignes droites : une sphère tous les STEP m ; virages : tous les MIN_STEP m)
    local list = {}
    local limit = closed and n + 1 or n
    for i = 1, limit do
        list[#list + 1] = pts[(i - 1) % n + 1]
    end
    local kept = {list[1]}
    for k = 2, #list do
        local p, q = list[k], kept[#kept]
        local nx = list[k + 1]
        local s1 = forceStyle or R.styleOf(q, p)
        local change = nx ~= nil and (forceStyle == nil and R.styleOf(p, nx) ~= s1)
        local d = dist(q.x, q.z, p.x, p.z)
        local keep = k == #list or change or (nx ~= nil and dist(q.x, q.z, nx.x, nx.z) > R.STEP + 1e-6)
        if not keep and d >= R.MIN_STEP and nx ~= nil then
            local d2 = dist(p.x, p.z, nx.x, nx.z)
            if d2 > 1e-6 then
                local cosA = ((p.x - q.x) * (nx.x - p.x) + (p.z - q.z) * (nx.z - p.z)) / (d * d2)
                keep = cosA < R.TURN_COS
            end
        end
        if keep then
            kept[#kept + 1] = p
        end
    end
    local prev = node(kept[1].x, kept[1].z)
    local sinceArrow = R.ARROW_EVERY -- flèche sur la première liaison
    local lastStyle = nil
    for k = 2, #kept do
        local p, q = kept[k - 1], kept[k]
        local style = forceStyle or R.styleOf(p, q)
        local len = dist(p.x, p.z, q.x, q.z)
        if len > 1e-6 then
            local parts = max(1, ceil(len / R.STEP - 1e-9))
            for s = 1, parts do
                local f = s / parts
                local nd = node(p.x + (q.x - p.x) * f, p.z + (q.z - p.z) * f)
                local piece = len / parts
                sinceArrow = sinceArrow + piece
                local arrow = false
                if style ~= lastStyle or sinceArrow >= R.ARROW_EVERY then
                    arrow = true
                    sinceArrow = 0
                end
                conns[#conns + 1] = {a = prev, b = nd, style = style, rgb = style == "row" and rowColor or nil, arrow = arrow}
                lastStyle = style
                prev = nd
            end
        end
    end
end

-- liaisons -> paquets {cx, cz, r, from, to}
local function toChunks(conns)
    local chunks = {}
    for s = 1, #conns, R.CHUNK do
        local e = math.min(#conns, s + R.CHUNK - 1)
        local sx, sz, k = 0, 0, 0
        for i = s, e do
            local c = conns[i]
            sx, sz, k = sx + c.a.x + c.b.x, sz + c.a.z + c.b.z, k + 2
        end
        local cx, cz = sx / k, sz / k
        local r = 0
        for i = s, e do
            local c = conns[i]
            r = max(r, dist(cx, cz, c.a.x, c.a.z), dist(cx, cz, c.b.x, c.b.z))
        end
        chunks[#chunks + 1] = {cx = cx, cz = cz, r = r, from = s, to = e}
    end
    return chunks
end

-- plan -> route { nodes, conns, chunks, labels, entry }
-- opts = { entry = {x, z} | nil, vehicleColors = { {r, g, b}, ... } (plusieurs véhicules) }
function R.build(plan, opts)
    opts = opts or {}
    local route = {nodes = {}, conns = {}, labels = {}, entry = nil, starts = {}}
    local ids = {}
    for id, _ in pairs(plan.perVehicle or {}) do
        ids[#ids + 1] = id
    end
    table.sort(ids)
    local multi = #ids > 1
    local anyHeadland = false
    for vi, id in ipairs(ids) do
        local pv = plan.perVehicle[id]
        local wps = pv.waypoints or {}
        -- [FP-DEBUT arracheuse-plan] arracheuse : aperçus des demi-tours plus dessinés ; autres machines inchangées
        local cutLive = plan.rootHarvest == true
        if not cutLive and FPPlan ~= nil and FPPlan.expandLive ~= nil then
            wps = FPPlan.expandLive(wps) -- (23/11, 1.2.5.0) demi-tours calculés sur place : aperçu dessiné
        end
        -- [FP-FIN arracheuse-plan]
        local vc = opts.vehicleColors or {}
        local rowColor = pv.color or (multi and vc[(vi - 1) % math.max(1, #vc) + 1] or nil)
        for _, w in ipairs(wps) do
            if w.kind == "headland" then
                anyHeadland = true
                break
            end
        end
        route.starts[#route.starts + 1] = #route.conns + 1 -- (18/11) début du parcours du véhicule (vue 30 m / 10 m, FieldPlanRouteView.lua)
        -- [FP-DEBUT arracheuse-plan] arracheuse : tracé coupé à chaque repère de demi-tour, rien entre deux lignes
        if cutLive then
            local piece = {}
            for _, w in ipairs(wps) do
                if w.liveTurn then
                    addPath(route, piece, rowColor, false, nil)
                    piece = {}
                else
                    piece[#piece + 1] = w
                end
            end
            addPath(route, piece, rowColor, false, nil)
        else
            addPath(route, wps, rowColor, false, nil)
        end
        -- [FP-FIN arracheuse-plan]
        -- numéro d'ordre au début de chaque ligne
        local order, seen = 0, {}
        for i, w in ipairs(wps) do
            if w.kind == "row" and w.row ~= nil and not seen[w.row] and wps[i + 1] ~= nil then
                seen[w.row] = true
                order = order + 1
                route.labels[#route.labels + 1] = {x = w.x, z = w.z, y = 0,
                    text = multi and string.format("%s.%d", tostring(pv.tag or vi), order) or tostring(order)}
            end
        end
    end
    if not anyHeadland then
        for _, ring in ipairs(plan.headlands or {}) do
            addPath(route, ring, nil, true, "headland")
        end
    end
    if opts.entry ~= nil and opts.entry.x ~= nil then
        route.entry = {x = opts.entry.x, z = opts.entry.z, y = 0, text = opts.entryText or "Entrée"}
    end
    route.chunks = toChunks(route.conns)
    return route
end

-- points dont la hauteur est à lire (nœuds, textes, entrée)
function R.heightItems(route)
    local list = {}
    for _, nd in ipairs(route.nodes) do
        list[#list + 1] = nd
    end
    for _, l in ipairs(route.labels) do
        list[#list + 1] = l
    end
    if route.entry ~= nil then
        list[#list + 1] = route.entry
    end
    return list
end

-- liaisons à dessiner depuis (cx, cz) : à portée (test par paquet puis par liaison), les plus proches d'abord, au
-- plus MAX_CONNECTIONS (coupe ronde autour de la caméra) ; rendues dans l'ordre du parcours (mêmes objets d'une
-- image à l'autre) -> liste d'index, nombre
function R.visible(route, cx, cz, range)
    local conns = route.conns
    local cand = {}
    for _, ch in ipairs(route.chunks) do
        if dist(ch.cx, ch.cz, cx, cz) - ch.r < range then
            for i = ch.from, ch.to do
                local c = conns[i]
                local d = math.min(dist(c.a.x, c.a.z, cx, cz), dist(c.b.x, c.b.z, cx, cz))
                if d < range then
                    cand[#cand + 1] = {i = i, d = d}
                end
            end
        end
    end
    if #cand > R.MAX_CONNECTIONS then
        table.sort(cand, function(a, b)
            if a.d ~= b.d then
                return a.d < b.d
            end
            return a.i < b.i
        end)
        for k = #cand, R.MAX_CONNECTIONS + 1, -1 do
            cand[k] = nil
        end
        table.sort(cand, function(a, b) return a.i < b.i end)
    end
    local out = {}
    for k, c in ipairs(cand) do
        out[k] = c.i
    end
    return out, #out
end

-- ------------------------------------------------------------------------------------------------------------
-- Dessin (ADDrawingManager, comme le trajet d'un véhicule)
-- ------------------------------------------------------------------------------------------------------------
-- hauteur de réglage lue une fois par image : renvoie le décalage à ajouter au sol pour le haut de la tige
-- (réglage « hauteur des lignes » au sol : +4 m - hauteur des routes ; au-dessus du chauffeur : -4 m - hauteur)
function R.stemOffset()
    local h = AutoDrive ~= nil and tonumber(AutoDrive.drawHeight) or nil
    h = h or 0.3
    local state = 1
    if AutoDrive ~= nil and AutoDrive.getSettingState ~= nil then
        local ok, st = pcall(AutoDrive.getSettingState, "lineHeight")
        if ok and st ~= nil then
            state = st
        end
    end
    if state == 1 then
        return R.STEM_HEIGHT - h
    end
    return -h - R.STEM_HEIGHT
end

-- un point du parcours (liaison a -> b), mêmes appels et même ordre que le trajet d'un véhicule : ligne au sol,
-- flèche, tige, sphère, ligne en l'air, flèche en l'air ; off = R.stemOffset() ; 6 objets
function R.drawPoint(DM, ax, ay, az, bx, by, bz, r, g, b, arrowPos, off)
    local gy, ty = by + off, ay + off
    DM:addLineTask(ax, ay, az, bx, by, bz, R.SCALE, r, g, b)
    DM:addArrowTask(ax, ay, az, bx, by, bz, R.SCALE, arrowPos, r, g, b)
    DM:addLineTask(bx, gy, bz, bx, by, bz, R.SCALE, r, g, b)
    DM:addSphereTask(bx, gy, bz, R.SPHERE_SCALE, r, g, b, R.SPHERE_ALPHA)
    DM:addLineTask(ax, ty, az, bx, gy, bz, R.SCALE, r, g, b)
    DM:addArrowTask(ax, ty, az, bx, gy, bz, R.SCALE, arrowPos, r, g, b)
end

-- view = cache de la liste visible (gardé par l'appelant) ; renvoie le nombre de liaisons posées
function R.draw(route, view, cx, cz)
    if ADDrawingManager == nil or route == nil then
        return 0
    end
    local range = R.range()
    if view.list == nil or view.items == nil or view.cx == nil or dist(view.cx, view.cz, cx, cz) >= R.REFRESH_MOVE or view.range ~= range then
        view.list, view.count = R.visible(route, cx, cz, range)
        view.cx, view.cz, view.range = cx, cz, range
        local items, conns = {}, route.conns
        for k, i in ipairs(view.list) do
            items[k] = conns[i]
        end
        view.items = items
    end
    return R.drawList(route, view.items, cx, cz, nil)
end

-- pose les liaisons items ({a, b, style, rgb}) dans l'ordre, puis l'entrée et les numéros (labels : liste à
-- montrer, nil = tous ceux à portée de la caméra) ; renvoie le nombre de liaisons posées
function R.drawList(route, items, cx, cz, labels)
    local DM = ADDrawingManager
    if DM == nil or route == nil then
        return 0
    end
    local range = R.range()
    local colors = {}
    for style, _ in pairs(R.COLORS) do
        colors[style] = {R.color(style)}
    end
    local arrowPos = DM.arrows ~= nil and DM.arrows.position ~= nil and DM.arrows.position.start or 1
    local off = R.stemOffset()
    local n = 0
    for _, c in ipairs(items) do
        local a, b = c.a, c.b
        local col = c.rgb or colors[c.style] or colors.row
        R.drawPoint(DM, a.x, a.y, a.z, b.x, b.y, b.z, col[1], col[2], col[3], arrowPos, off)
        n = n + 1
    end
    -- entrée : marqueur de destination et son nom
    local e = route.entry
    local textSize = getCorrectTextSize ~= nil and getCorrectTextSize(0.013) or 0.013
    local tr, tg, tb = R.color("text")
    if e ~= nil and dist(e.x, e.z, cx, cz) < range then
        if DM.addMarkerTask ~= nil then
            DM:addMarkerTask(e.x, e.y + 0.45, e.z)
        end
        if Utils ~= nil and Utils.renderTextAtWorldPosition ~= nil then
            Utils.renderTextAtWorldPosition(e.x, e.y + R.MARKER_TEXT_HEIGHT, e.z, e.text, textSize, 0, tr, tg, tb, 1)
        end
    end
    -- numéros des lignes
    if Utils ~= nil and Utils.renderTextAtWorldPosition ~= nil then
        local shown = 0
        local r2 = range * range
        for _, l in ipairs(labels or route.labels) do
            if shown >= R.MAX_LABELS then
                break
            end
            local dx, dz = l.x - cx, l.z - cz
            if dx * dx + dz * dz < r2 then
                Utils.renderTextAtWorldPosition(l.x, l.y + 1.5, l.z, l.text, textSize, 0)
                shown = shown + 1
            end
        end
    end
    return n
end
