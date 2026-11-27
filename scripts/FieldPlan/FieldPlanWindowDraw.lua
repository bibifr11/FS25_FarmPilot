-- ============================================================================================================
-- FarmPilot : FieldPlanWindowDraw.lua
-- Fenêtre « Plan du champ » : le dessin du champ vu de dessus, préparé une fois par plan (17/11/2026).
--
-- Règles appliquées :
-- - PUR CALCUL : le plan, le contour, l'entrée et la case de dessin (coordonnées d'écran 0..1, origine en bas à
--   gauche, taille de l'écran en pixels) donnent une « scène » : rectangles pleins, traits (épaisseur en pixels,
--   pointillés déjà découpés), textes. La fenêtre (Gui/FieldPlanGUI.lua) ne fait que l'afficher ; le test hors jeu
--   la dessine en PNG.
-- - Nord en haut (z du monde vers le bas de l'écran), champ centré, marge autour, mêmes mètres en x et en y.
-- - Contenu (maquette validée) : fond vert sombre, champ plein beige et son contour clair, fourrières orange, lignes
--   d'une couleur par véhicule, îlots en pointillé, départ de chaque véhicule (rond numéroté + flèche du sens),
--   ENTRÉE en rouge (triangle vers l'intérieur + texte), légende sous le dessin.
-- - Dessin léger (petits PC) : remplissages par bandes horizontales de quelques pixels (au plus MAX_STRIPS), lignes
--   réduites à leur début et leur fin, points des fourrières espacés d'au moins MIN_PX pixels, au plus MAX_LINES traits.
--
-- Branché par : Gui/FieldPlanGUI.lua (FPPlanDraw.build à chaque nouveau plan ; dessin à chaque image du résultat).
-- ============================================================================================================

FPPlanDraw = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPPlanDraw.MARGIN = 0.07         -- part de la case laissée autour du champ
FPPlanDraw.STRIP_PX = 3          -- hauteur d'une bande de remplissage (pixels)
FPPlanDraw.MAX_STRIPS = 220
FPPlanDraw.MIN_PX = 3            -- écart mini entre deux points dessinés d'une fourrière (pixels)
FPPlanDraw.MAX_LINES = 2500
FPPlanDraw.LINE_PX = 2           -- épaisseur des lignes
FPPlanDraw.DASH_PX = 6           -- tiret / trou des pointillés
FPPlanDraw.LEGEND_PX = 34        -- hauteur de la légende sous la case
FPPlanDraw.TEXT_PX = 16
FPPlanDraw.COLORS = {
    background = { 0.17, 0.22, 0.16, 1 },
    pickStart = { 0.30, 0.85, 0.35, 1 },  -- repère « Commencer ici » (rond vert)
    pickEnd = { 0.08, 0.08, 0.08, 1 },    -- repère « Finir ici » (damier noir et blanc)
    field = { 0.78, 0.69, 0.48, 1 },
    border = { 0.93, 0.90, 0.80, 1 },
    headland = { 1.00, 0.55, 0.12, 1 },
    island = { 0.25, 0.38, 0.20, 1 },
    islandLine = { 0.72, 0.62, 0.95, 1 },
    entry = { 1.00, 0.36, 0.40, 1 },
    arrow = { 1, 1, 1, 1 },
    text = { 0.75, 0.78, 0.84, 1 },
    number = { 0.05, 0.05, 0.08, 1 },
}

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
-- transformation monde -> écran pour la case box = { x, y, w, h, pxW, pxH }
local function makeView(boundary, box)
    local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
    for _, p in ipairs(boundary) do
        minX, maxX = math.min(minX, p.x), math.max(maxX, p.x)
        minZ, maxZ = math.min(minZ, p.z), math.max(maxZ, p.z)
    end
    local wPx, hPx = box.w * box.pxW, box.h * box.pxH
    local usable = 1 - 2 * FPPlanDraw.MARGIN
    local s = math.min(wPx * usable / math.max(1, maxX - minX), hPx * usable / math.max(1, maxZ - minZ)) -- pixels par mètre
    local cxPx, cyPx = (box.x + box.w / 2) * box.pxW, (box.y + box.h / 2) * box.pxH
    local mx, mz = (minX + maxX) / 2, (minZ + maxZ) / 2
    local view = { s = s, box = box }
    -- pixels de l'écran (origine en bas à gauche)
    function view.px(x, z)
        return cxPx + (x - mx) * s, cyPx - (z - mz) * s
    end
    -- inverse : pixels de l'écran -> monde
    function view.world(px, py)
        return mx + (px - cxPx) / s, mz - (py - cyPx) / s
    end
    return view
end

-- clic sur l'écran (coordonnées 0..1 du jeu) -> point du monde, nil hors de la case ou sans contour
function FPPlanDraw.toWorld(boundary, box, sx, sy)
    if type(boundary) ~= "table" or #boundary < 3 or sx < box.x or sx > box.x + box.w or sy < box.y or sy > box.y + box.h then
        return nil
    end
    local view = makeView(boundary, box)
    return view.world(sx * box.pxW, sy * box.pxH)
end

local function addLine(scene, x1, y1, x2, y2, color, px)
    if #scene.lines >= FPPlanDraw.MAX_LINES then
        scene.truncated = true
        return
    end
    scene.lines[#scene.lines + 1] = { x1, y1, x2, y2, color[1], color[2], color[3], color[4] or 1, px or FPPlanDraw.LINE_PX }
end

-- trait en pointillé (tirets de DASH_PX)
local function addDashed(scene, x1, y1, x2, y2, color, px)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.5 then
        return
    end
    local d = FPPlanDraw.DASH_PX
    local t = 0
    while t < len do
        local t2 = math.min(len, t + d)
        addLine(scene, x1 + dx * t / len, y1 + dy * t / len, x1 + dx * t2 / len, y1 + dy * t2 / len, color, px)
        t = t + 2 * d
    end
end

-- polygone plein (pixels) par bandes horizontales : pair-impair
local function fillPolygon(scene, pts, color, stripPx)
    if #pts < 3 then
        return
    end
    local minY, maxY = math.huge, -math.huge
    for _, p in ipairs(pts) do
        minY, maxY = math.min(minY, p[2]), math.max(maxY, p[2])
    end
    local step = stripPx or FPPlanDraw.STRIP_PX
    local n = math.ceil((maxY - minY) / step)
    if n > FPPlanDraw.MAX_STRIPS then
        n = FPPlanDraw.MAX_STRIPS
        step = (maxY - minY) / n
    end
    for k = 0, n - 1 do
        local y0 = minY + k * step
        local yc = y0 + step / 2
        local xs = {}
        local m = #pts
        for i = 1, m do
            local a, b = pts[i], pts[i % m + 1]
            if (a[2] <= yc and b[2] > yc) or (b[2] <= yc and a[2] > yc) then
                xs[#xs + 1] = a[1] + (yc - a[2]) / (b[2] - a[2]) * (b[1] - a[1])
            end
        end
        table.sort(xs)
        for i = 1, #xs - 1, 2 do
            scene.fills[#scene.fills + 1] = { xs[i], y0, xs[i + 1] - xs[i], math.min(step, maxY - y0) + 0.5, color[1], color[2], color[3], color[4] or 1 }
        end
    end
end

local function toPx(view, poly)
    local out = {}
    for i, p in ipairs(poly) do
        local x, y = view.px(p.x, p.z)
        out[i] = { x, y }
    end
    return out
end

-- polyligne (pixels) simplifiée : points espacés d'au moins MIN_PX
local function addPolyline(scene, pts, closed, color, px, dashed)
    local last = nil
    local first = nil
    for _, p in ipairs(pts) do
        if last == nil then
            last, first = p, p
        else
            local dx, dy = p[1] - last[1], p[2] - last[2]
            if dx * dx + dy * dy >= FPPlanDraw.MIN_PX * FPPlanDraw.MIN_PX then
                if dashed then addDashed(scene, last[1], last[2], p[1], p[2], color, px) else addLine(scene, last[1], last[2], p[1], p[2], color, px) end
                last = p
            end
        end
    end
    if closed and last ~= nil and first ~= nil and last ~= first then
        if dashed then addDashed(scene, last[1], last[2], first[1], first[2], color, px) else addLine(scene, last[1], last[2], first[1], first[2], color, px) end
    end
end

-- rond plein (pixels) : polygone à 20 côtés
local function fillDisc(scene, cx, cy, r, color)
    local pts = {}
    for i = 0, 19 do
        local a = i / 20 * 2 * math.pi
        pts[#pts + 1] = { cx + math.cos(a) * r, cy + math.sin(a) * r }
    end
    fillPolygon(scene, pts, color, 1.5)
end

local function addText(scene, x, y, s, color, size, align, bold)
    scene.texts[#scene.texts + 1] = { x = x, y = y, text = s, color = color, size = size or FPPlanDraw.TEXT_PX, align = align or "left", bold = bold == true }
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale
-- ------------------------------------------------------------------------------------------------------------
-- opts = { boundary, entry, islands = { poly ... }, ids = { id ... } (ordre des véhicules), colors, texts = {
--   entry, vehicle = fonction(n), headlands, island, start }, message (texte au centre, ex. « Calcul… ») }
-- scène en PIXELS d'écran (origine en bas à gauche) : { bg, fills, lines, texts, legend }
function FPPlanDraw.build(plan, box, opts)
    local C = FPPlanDraw.COLORS
    local scene = { fills = {}, lines = {}, texts = {}, box = box }
    local bx, by, bw, bh = box.x * box.pxW, box.y * box.pxH, box.w * box.pxW, box.h * box.pxH
    scene.bg = { bx, by, bw, bh, C.background[1], C.background[2], C.background[3], 1 }
    local boundary = opts.boundary or {}
    if #boundary >= 3 then
        local view = makeView(boundary, box)
        scene.scale = view.s
        local bpx = toPx(view, boundary)
        fillPolygon(scene, bpx, C.field)
        -- îlots : pleins et contour en pointillé
        local islands = {}
        for _, isl in ipairs(opts.islands or {}) do
            islands[#islands + 1] = isl
        end
        for _, isl in ipairs(plan ~= nil and type(plan.islands) == "table" and plan.islands or {}) do
            if type(isl) == "table" and #isl >= 3 and isl[1].x ~= nil then
                islands[#islands + 1] = isl
            end
        end
        for _, isl in ipairs(islands) do
            local ipx = toPx(view, isl)
            fillPolygon(scene, ipx, C.island)
            addPolyline(scene, ipx, true, C.islandLine, FPPlanDraw.LINE_PX, true)
        end
        addPolyline(scene, bpx, true, C.border, FPPlanDraw.LINE_PX)
        if plan ~= nil then
            for _, ring in ipairs(plan.headlands or {}) do
                addPolyline(scene, toPx(view, ring), true, C.headland, FPPlanDraw.LINE_PX)
            end
            FPPlanDraw.addRows(scene, view, plan, opts)
        end
        local entry = opts.entry or (plan ~= nil and plan.entry or nil)
        if entry ~= nil then
            FPPlanDraw.addEntry(scene, view, boundary, entry, opts)
        end
        if opts.pick ~= nil then
            FPPlanDraw.addPick(scene, view, opts.pick)
        end
    end
    if opts.message ~= nil and opts.message ~= "" then
        addText(scene, bx + bw / 2, by + bh / 2, opts.message, { 1, 1, 1, 1 }, 20, "center", true)
    end
    FPPlanDraw.addLegend(scene, box, opts)
    return scene
end

-- lignes de chaque véhicule (début -> fin de chaque morceau de ligne) + départ numéroté et flèche du sens
function FPPlanDraw.addRows(scene, view, plan, opts)
    local ids = opts.ids
    if ids == nil then
        ids = {}
        for id, _ in pairs(plan.perVehicle or {}) do
            ids[#ids + 1] = id
        end
        table.sort(ids)
    end
    local colors = opts.colors or {}
    for vi, id in ipairs(ids) do
        local pv = plan.perVehicle ~= nil and plan.perVehicle[id] or nil
        local wps = pv ~= nil and pv.waypoints or {}
        local color = colors[(vi - 1) % math.max(1, #colors) + 1] or { 0.3, 0.6, 1, 1 }
        local runStart, runEnd, runRow = nil, nil, nil
        local function flush()
            if runStart ~= nil and runEnd ~= nil and runStart ~= runEnd then
                local x1, y1 = view.px(runStart.x, runStart.z)
                local x2, y2 = view.px(runEnd.x, runEnd.z)
                addLine(scene, x1, y1, x2, y2, color, FPPlanDraw.LINE_PX)
            end
            runStart, runEnd, runRow = nil, nil, nil
        end
        local startW, nextW = nil, nil
        for _, w in ipairs(wps) do
            if w.kind == "row" then
                if runStart ~= nil and w.row == runRow then
                    runEnd = w
                else
                    flush()
                    runStart, runEnd, runRow = w, w, w.row
                end
            else
                flush()
            end
        end
        flush()
        -- départ : premier point où l'outil est baissé (ligne, fourrière ou carré d'entrée), sinon première ligne
        for pass = 1, 2 do
            for i, w in ipairs(wps) do
                if startW == nil and ((pass == 1 and w.lower == true and w.kind ~= "link" and w.kind ~= "turn") or (pass == 2 and w.kind == "row")) then
                    startW = w
                    for j = i + 1, #wps do
                        local q = wps[j]
                        if (q.x - w.x) ^ 2 + (q.z - w.z) ^ 2 > 1 then
                            nextW = q
                            break
                        end
                    end
                end
            end
        end
        if startW ~= nil then
            local sx, sy = view.px(startW.x, startW.z)
            local r = 11
            if nextW ~= nil then
                local nx, ny = view.px(nextW.x, nextW.z)
                local dx, dy = nx - sx, ny - sy
                local len = math.sqrt(dx * dx + dy * dy)
                if len > 0.01 then
                    dx, dy = dx / len, dy / len
                    local tipX, tipY = sx + dx * 46, sy + dy * 46
                    local a = FPPlanDraw.COLORS.arrow
                    addLine(scene, sx + dx * r, sy + dy * r, tipX, tipY, a, 2)
                    addLine(scene, tipX, tipY, tipX - dx * 8 + dy * 5, tipY - dy * 8 - dx * 5, a, 2)
                    addLine(scene, tipX, tipY, tipX - dx * 8 - dy * 5, tipY - dy * 8 + dx * 5, a, 2)
                end
            end
            fillDisc(scene, sx, sy, r, color)
            addText(scene, sx, sy - 6, "1", FPPlanDraw.COLORS.number, 13, "center", true)
        end
    end
end

-- ENTRÉE : triangle rouge sur le contour, pointe vers l'intérieur, texte à l'extérieur
function FPPlanDraw.addEntry(scene, view, boundary, entry, opts)
    local ex, ey = view.px(entry.x, entry.z)
    -- direction vers l'intérieur : vers le centre du champ (pixels)
    local cx, cy, n = 0, 0, 0
    for _, p in ipairs(boundary) do
        local x, y = view.px(p.x, p.z)
        cx, cy, n = cx + x, cy + y, n + 1
    end
    cx, cy = cx / n, cy / n
    local dx, dy = cx - ex, cy - ey
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.01 then
        dx, dy = 0, 1
    else
        dx, dy = dx / len, dy / len
    end
    local c = FPPlanDraw.COLORS.entry
    local tip = { ex + dx * 6, ey + dy * 6 }
    local back = { ex - dx * 12, ey - dy * 12 }
    fillPolygon(scene, { tip, { back[1] + dy * 9, back[2] - dx * 9 }, { back[1] - dy * 9, back[2] + dx * 9 } }, c, 1.5)
    local label = opts.texts ~= nil and opts.texts.entry or "ENTRÉE"
    local lx, ly = ex - dx * 34, ey - dy * 34 - 7
    addText(scene, lx, ly, label, c, 16, "center", true)
end

-- point cliqué : rond vert (« Commencer ici ») ou damier sur un mât (« Finir ici »)
function FPPlanDraw.addPick(scene, view, pick)
    local x, y = view.px(pick.x, pick.z)
    local C = FPPlanDraw.COLORS
    if pick.kind == "end" then
        addLine(scene, x, y, x, y + 26, C.pickEnd, 2)
        for i = 0, 2 do
            for j = 0, 1 do
                local c = (i + j) % 2 == 0 and C.pickEnd or { 1, 1, 1, 1 }
                scene.fills[#scene.fills + 1] = { x + 1 + i * 6, y + 14 + j * 6, 6, 6, c[1], c[2], c[3], 1 }
            end
        end
        fillDisc(scene, x, y, 3, C.pickEnd)
    else
        fillDisc(scene, x, y, 9, { 1, 1, 1, 1 })
        fillDisc(scene, x, y, 7, C.pickStart)
        fillDisc(scene, x, y, 2.5, { 1, 1, 1, 1 })
    end
end

-- légende sous la case : Véhicule n (carré de sa couleur), Fourrières, Îlot (pointillé), Départ + sens (rond)
function FPPlanDraw.addLegend(scene, box, opts)
    local t = opts.texts or {}
    local bx, by = box.x * box.pxW, box.y * box.pxH
    local y = by - FPPlanDraw.LEGEND_PX / 2 - 2
    local x = bx + 24
    local items = {}
    local colors = opts.colors or {}
    local nV = math.max(1, #(opts.ids or {}))
    for i = 1, nV do
        items[#items + 1] = { kind = "square", color = colors[(i - 1) % math.max(1, #colors) + 1] or { 0.3, 0.6, 1, 1 },
            text = t.vehicle ~= nil and t.vehicle(i) or ("Véhicule " .. i) }
    end
    items[#items + 1] = { kind = "square", color = FPPlanDraw.COLORS.headland, text = t.headlands or "Fourrières" }
    items[#items + 1] = { kind = "dash", color = FPPlanDraw.COLORS.islandLine, text = t.island or "Îlot" }
    items[#items + 1] = { kind = "disc", color = { 0.9, 0.9, 0.9, 1 }, text = t.start or "Départ + sens" }
    local gap = (box.w * box.pxW - 48) / #items
    for _, it in ipairs(items) do
        if it.kind == "square" then
            scene.fills[#scene.fills + 1] = { x, y - 6, 12, 12, it.color[1], it.color[2], it.color[3], 1 }
        elseif it.kind == "dash" then
            addLine(scene, x - 2, y, x + 4, y, it.color, 2)
            addLine(scene, x + 8, y, x + 14, y, it.color, 2)
        else
            fillDisc(scene, x + 6, y, 9, it.color)
            fillDisc(scene, x + 6, y, 7, FPPlanDraw.COLORS.background)
            addText(scene, x + 6, y - 5, "1", it.color, 11, "center", true)
        end
        addText(scene, x + 24, y - 6, it.text, FPPlanDraw.COLORS.text, 14, "left", false)
        x = x + gap
    end
end
