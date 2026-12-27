-- [morceau] Run : enchaînement complet du calcul d'un plan. Suite de FieldPlanGenerator.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FPPlan = nil end -- [morceau]
local fpp = FarmPilotParts.FieldPlanGenerator -- [morceau]
local prepare = fpp.prepare -- [morceau]

local function run(job, tick)
    local input = job.input
    local d, why = prepare(input)
    if d == nil then
        error({ reason = why })
    end
    -- [FP-DEBUT plan-parcours-arracheuse] arracheuse : plan neuf, parcours seul (FieldPlanCourse.lua), aucune manœuvre
    -- calculée ni vérifiée dans le plan
    if d.rootEntry and d.vine == nil and FPPlanCourse ~= nil then
        job.plan = FPPlanCourse.build(job, d, input, tick)
        job.progress = 1
        return
    end
    -- [FP-FIN plan-parcours-arracheuse]
    local geo = FPPlanGeometry
    local rowsM = FPPlanRows
    local warnings = d.warnings
    local nV = #d.vehicles
    local vineLanes = nil
    if d.vine ~= nil then
        -- (01/12) vigne : aucune fourrière, lignes dans le sens des rangs, demi-tours au bout des rangs
        d.headlandCount, d.headlandFirst, d.angle = 0, false, d.vine.angle
        d.entrySquare = false -- (02/12) vendangeuse : jamais de carré d'entrée dans une vigne
        -- (05/12, vigne 249 : plan calculé deux fois, une par sens des tours, pour le même résultat) vigne : aucun tour,
        -- un seul calcul
        if FPPlanDirection ~= nil and d.dirMode == FPPlanDirection.AUTO then
            d.dirMode = nil
        end
        FPPlan.log("vigne dans le champ : %d rangs, plan de vigne (aucune fourrière, lignes entre les rangs)", #d.vine.rows)
        FPPlan.traceVineObstacles(input, d)
        -- (01/12, vigne 249 : demi-tours tous « dans un ilot » au bord du couloir) les manœuvres comptaient un tracteur
        -- de 2,8 m (largeur par défaut) dans un couloir de 3 m : tracteur compté à la place libre du couloir
        local v1 = d.vehicles[1]
        -- (02/12) outil traîné : pas de manœuvre en Y, demi-tour en avant vers un couloir plus loin (FPPlanVines.SKIP_MAX_TRAILED)
        d.vine.trailed = type(v1.hitch) == "table" and v1.hitch.kind ~= "porte" or nil
        -- (04/12, vigne 249, Berthoud WinAir 9,5 m : demi-tours refusés « dans un ilot » / muret, pulvé compté comme
        -- un bloc de 9,5 m) pulvé de vigne : bras aériens au-dessus des rangs, manœuvres à la largeur de la cuve
        -- (largeur de la machine lue dans le jeu, sinon FPPlanVines.TANK_DEFAULT)
        local wv = tonumber(v1.width) or 0
        if d.vine.wide and d.vine.trailed and d.vineKind == "traitement" then
            local bw = tonumber(v1.hitch.tankWidth) or FPPlanVines.TANK_DEFAULT
            if bw < wv and (type(v1.hitch.bodyWidth) ~= "number" or v1.hitch.bodyWidth > bw) then
                local hc = {}
                for k, v in pairs(v1.hitch) do
                    hc[k] = v
                end
                hc.bodyWidth = bw
                v1.hitch = hc
                FPPlan.log("vigne : pulvé à bras aériens (%.1f m de travail) : manœuvres à la largeur de la cuve, %.1f m", wv, bw)
            end
        end
        -- (03/12) outil porté derrière qui peut reculer : couloir voisin, demi-tour en 3 temps (FPPlanVines, rearY)
        local bm0 = tonumber(v1.backMarker)
        d.vine.rearY = d.vineKind == "sol" and not d.vine.trailed and d.vine.side == nil and not d.vine.straddle and v1.canReverse ~= false
            and bm0 ~= nil and bm0 < 0 or nil
        if d.vine.rearY then
            FPPlan.log("vigne : outil derrière, marche arrière permise : couloir voisin, demi-tour en 3 temps")
        end
-- [FP-DEBUT Vigne-tracteur-axe]
        -- (05/12, vigne 249, Fendt 207 V + Mercury « decalage 0.6 » : fin des demi-tours et passes à côté de l'axe du
        -- couloir) vigne : le tracteur roule au milieu du couloir, tous les outils (plus seulement la prétailleuse) :
        -- décalage latéral de l'outil ignoré
        if (tonumber(v1.offsetX) or 0) ~= 0 and d.vine.side == nil then
            FPPlan.log("vigne : tracteur au milieu du couloir (décalage de l'outil %.1f m ignoré)", tonumber(v1.offsetX) or 0)
            v1.offsetX = 0
        end
-- [FP-FIN Vigne-tracteur-axe]
        if d.vine.side ~= nil then
            -- (02/12) prétailleuse : le tracteur roule au milieu du couloir, l'outil d'un côté atteint le rang
            FPPlan.log("vigne : prétailleuse : tracteur au milieu du couloir (décalage de l'outil %.1f m ignoré)", tonumber(v1.offsetX) or 0)
            v1.offsetX = 0
            -- (02/12 soir) brosses sur le rang, à FPPlanVines.SIDE_REACH du tracteur : comptées dans les demi-tours
            v1.sideToolX = d.vine.side == "left" and FPPlanVines.SIDE_REACH or -FPPlanVines.SIDE_REACH
        end
        -- (02/12) vigne, outil porté : demi-tours braqués à fond (rayon du tracteur + TURN_MARGIN), pas la marge des
        -- attelages lourds (x 1,25 + 0,5 : 4,6 m pour 3,3 m, demi-tours refusés au bout côté muret, vigne 249)
        -- (03/12, vigne 249 : Rex + WinAir semi-porté, demi-tours faits à la main braqués à fond, tracteur 7,9 m au plus
        -- au-delà des pieds, rayon 5,7 m du plan refusé partout côté muret) outil traîné aussi
        local r0 = tonumber(v1.tractorRadius)
        if r0 ~= nil and r0 > 0 and r0 + FPPlanVines.TURN_MARGIN < d.radius then
            FPPlan.log("vigne : demi-tours braqués à fond : rayon %.2f m (tracteur %.1f + %.2f) au lieu de %.1f m", r0 + FPPlanVines.TURN_MARGIN, r0, FPPlanVines.TURN_MARGIN, d.radius)
            d.radius = r0 + FPPlanVines.TURN_MARGIN
            d.cornerRadius = math.min(d.cornerRadius, d.radius)
        end
        if v1.tractor == nil then
            v1.tractor = { width = d.vine.spacing - 2 * FPPlanVines.ROW_HALF - 0.3 }
            -- (03/12, vigne 249 : demi-tours à la main avec l'arrière du tracteur encore dans le rang) tracteur vigneron
            -- plus étroit que la place du couloir : sa largeur du jeu
            local tw = tonumber(v1.tractorWidth)
            if tw ~= nil and tw > 0.8 and tw < v1.tractor.width then
                v1.tractor.width = tw
            end
            FPPlan.log("vigne : tracteur compté %.1f m de large pour les demi-tours (place du couloir)", v1.tractor.width)
        end
    end
    FPPlan.log("début : %d points de contour, %d îlot(s), %d véhicule(s), %d fourrière(s), rayon %.1f m, coins %s, chevauchement %.1f m",
        #d.boundary, #d.islands, nV, d.headlandCount, d.radius, d.cornerStyle, d.vehicles[1].overlap)
    tick(#d.boundary)
    if d.cornerRadius < d.radius - 0.05 then
        FPPlan.log("coins de fourrière arrondis au rayon %.1f m (outil semi-porté : en butée il suit le tracteur), demi-tours au rayon %.1f m", d.cornerRadius, d.radius)
    end

    -- 1. fourrières (à tour de rôle entre véhicules)
    local widths = {}
    -- (19/11) débord du 1er tour au-delà du contour seulement avec une bordure praticable (sinon : voisin, haie)
    -- (19/11, v3) valeur du réglage « Débord 1re fourrière » (input.outerOverlap), sinon OUTER_OVERLAP (0,2 m)
    -- [FP plan-debord-toujours] (26/12) le débord réglé vaut toujours : le réglage Strict concerne la conduite, pas le plan ;
    -- c'est le bout de l'outil qui déborde, le tracé reste dans le champ (vigne : règle d'avant)
    local outerOverlap = tonumber(input.outerOverlap) or FPPlanHeadlands.OUTER_OVERLAP or 0
    if d.vine ~= nil and (type(input.outside) ~= "function" or FPPlan.isStrict(input)) then
        outerOverlap = 0
    end
    for k = 1, d.headlandCount do
        local v = d.vehicles[(k - 1) % nV + 1]
        widths[k] = { width = v.width, vehicle = v.index, overlap = v.headlandOverlap, outer = outerOverlap }
    end
    local rings, inner = FPPlanHeadlands.buildField(d.boundary, widths, d.cornerRadius, d.clockwise, tick, warnings, d.cornerStyle,
        d.harvest, d.chopper or d.dirMode ~= nil, -- (18/11) coins vifs gardés dans les deux sens
        d.harvest == true and not d.chopper and not d.noFan and not d.noCornerFan) -- (21/11, 1.2.0.1) moissonneuse : coins du 1er tour vifs, faits en éventail
    -- limite du centre : les rangs (modèle à largeur utile largeur − chevauchement) recouvrent la fourrière de
    -- headlandOverlap ; sans chevauchement : bord intérieur de la dernière fourrière
    local H = inner
    if #rings > 0 then
        local lastV = d.vehicles[rings[#rings].vehicle]
        H = math.max(0.1, inner - lastV.headlandOverlap + d.vehicles[1].overlap / 2)
    end
    for _, r in ipairs(rings) do
        if r.sharpCorners > 0 then
            FPPlan.log("fourrière %d : %d coin(s) vif(s) à manœuvrer", r.index, r.sharpCorners)
        end
    end
    FPPlan.log("fourrières : %d tour(s), bande de %.1f m", #rings, H)
    -- (19/11, v4) 1er tour écarté des arbres, poteaux, bâtiments du bord (FieldPlanTreeShift.lua)
    if rings[1] ~= nil and rings[1].path ~= nil and type(input.obstacleAt) == "function" and FPPlanTreeShift ~= nil then
        local r1 = rings[1]
        local path, places, maxShift, what, high = FPPlanTreeShift.apply(r1.path, r1.width, input.obstacleAt, tonumber(input.obstacleHigh), d.boundary)
        if places > 0 then
            r1.path = path
            FPPlan.log("1er tour écarté de %d obstacle(s) du bord (%s), écart maxi %.1f m vers l'intérieur, sondé jusqu'à %.1f m de haut", places, tostring(what), maxShift, high or 0)
        else
            FPPlan.log("1er tour : aucun obstacle du bord, sondé jusqu'à %.1f m de haut", high or 0)
            warnings[#warnings + 1] = string.format("1er tour écarté de %d obstacle(s) du bord (%s), culture au pied laissée", places, tostring(what))
        end
    end
    job.progress = 0.03 -- (01/12) avancement affiché au HUD : le gros du calcul est l'ordre et les demi-tours (O.region)

    -- 2. limite du centre
    local centerLoops
    if #rings > 0 then
        -- (17/11) bord intérieur réellement balayé par la dernière fourrière (coins arrondis, passages étroits laissés) :
        -- son tracé décalé d'une demi-largeur (moins le chevauchement), plutôt que le contour décalé
        local last = rings[#rings]
        local inset = H - (last.offset or 0)
        if last.path ~= nil and inset > 0.05 then
            centerLoops = geo.offsetInside(last.path, inset, tick)
        else
            centerLoops = geo.offsetInside(d.boundary, H, tick)
        end
        if #centerLoops == 0 then
            warnings[#warnings + 1] = "aucune place pour les lignes : le champ est couvert par les fourrières"
        end
    else
        centerLoops = { d.boundary }
        if d.vine == nil then
            warnings[#warnings + 1] = "aucune fourrière : les demi-tours sortiront du champ"
        end
    end
    local function holesFor(widthOf)
        local holes = {}
        for _, isl in ipairs(d.islands) do
            local w = widthOf(isl)
            local outer = geo.offsetOutside(isl.poly, math.max(0.5, w), tick)
            if outer ~= nil then
                holes[#holes + 1] = { poly = outer, band = w }
            end
        end
        return holes
    end

    -- 3. angle
    local angle = d.angle
    if #centerLoops > 0 then
        if angle == nil then
            local holes = holesFor(function()
                return d.meanWidth
            end)
            local score, side
            angle, score, side = rowsM.bestAngle(centerLoops, H, holes, d.meanWidth, d.radius, tick, d.boundary)
            if side ~= nil then
                FPPlan.log("angle automatique : %.1f° (parallèle au bord droit de %.0f m, note %.0f)", angle, side, score)
            else
                FPPlan.log("angle automatique : %d° (aucun grand bord droit, note %.0f)", angle, score)
            end
        else
            angle = angle % 180
            FPPlan.log("angle imposé : %.1f°", angle)
        end
    else
        angle = angle or 0
    end
    job.progress = 0.06

    -- 4. bandes par véhicule, îlots, passes, blocs
    local frame = rowsM.frame(angle)
    frame.pipeSide = d.vine == nil and FPPlanHarvest ~= nil and FPPlanHarvest.side(input) or nil -- (récolte) lignes en circuit, goulotte vers le récolté, voir FieldPlanHarvest.lua
    local _, vmin, vmax = rowsM.edges(frame, centerLoops, H, nil)
    -- bandes calculées à la largeur utile (largeur − chevauchement) : chevauchement à chaque jointure
    local stepVehicles = {}
    for i, v in ipairs(d.vehicles) do
        stepVehicles[i] = { width = v.step }
    end
    local bands = (#centerLoops > 0) and rowsM.bands(vmin, vmax, stepVehicles) or {}
    -- chaque îlot est travaillé par le véhicule dont la bande contient son centre
    for _, isl in ipairs(d.islands) do
        local c = geo.centroid(isl.poly)
        local _, cv = rowsM.toUV(frame, c.x, c.z)
        isl.vehicle = 1
        for i, b in ipairs(bands) do
            if cv >= b.lo and cv <= b.hi then
                isl.vehicle = i
            end
        end
    end
    local holes = holesFor(function(isl)
        local v = d.vehicles[isl.vehicle]
        return v.width - v.headlandOverlap - outerOverlap -- (19/11) tour d'îlot débordant
    end)
    local islandRings = {}
    for k, isl in ipairs(d.islands) do
        local v = d.vehicles[isl.vehicle]
        local ir = FPPlanHeadlands.buildIsland(isl.poly, v.width, d.radius, d.clockwise, tick, outerOverlap)
        if ir == nil then
            warnings[#warnings + 1] = string.format("îlot %d : tour impossible", isl.index)
        else
            ir.index = k
            ir.vehicle = isl.vehicle
            islandRings[#islandRings + 1] = ir
        end
    end
    local edges = #centerLoops > 0 and rowsM.edges(frame, centerLoops, H, holes) or {}
    local perV = {}
    local nBlocks = 0
    -- (25/11) hors récolte : pas de bande à personne entre une ligne de bord et la fourrière (FPPlanRows.rows)
    local sideFactor = (not d.harvest) and rowsM.SIDE_FULL or nil
    for i, v in ipairs(d.vehicles) do
        local blocks = {}
        local b = bands[i]
        if d.vine ~= nil then
            if i == 1 then
                local why
                blocks, why, vineLanes = FPPlanVines.blocks(d.vine, v.width, d.radius, d.boundary, v.backMarker,
                    FPPlan.obstacleProbe(input, d)) -- (01/12) bouts de rangs : muret, poteaux
                if blocks == nil then
                    error({ reason = why })
                end
            end
        elseif b ~= nil and b.n > 0 and b.hi > b.lo then
            local rows
            if nV == 1 then
                local flipped
                rows, flipped = rowsM.alignedRows(edges, b.lo, b.hi, v.step, b.n, v.width, tick, H, sideFactor)
                if flipped then
                    FPPlan.log("lignes calées sur l'autre bord (moins de double passage)")
                end
            else
                rows = rowsM.rows(edges, rowsM.positions(b.lo, b.hi, v.step, b.n), v.width, tick, H, sideFactor)
            end
            blocks = rowsM.blocks(rows)
        end
        nBlocks = nBlocks + #blocks
        local myRings, myIslands = {}, {}
        for _, r in ipairs(rings) do
            if r.vehicle == i then
                myRings[#myRings + 1] = r
            end
        end
        for _, ir in ipairs(islandRings) do
            if ir.vehicle == i then
                myIslands[#myIslands + 1] = ir
            end
        end
        perV[i] = { id = v.id, width = v.width, offsetX = v.offsetX, sideToolX = v.sideToolX, hitch = v.hitch, tractor = v.tractor, frontMarker = v.frontMarker,
            backMarker = v.backMarker, canReverse = v.canReverse, rings = myRings, islands = myIslands, blocks = blocks, square = (i == 1 and d.entrySquare) }
        FPPlan.log("véhicule %s (%.1f m) : %d tour(s), %d bloc(s), %d îlot(s)", v.id, v.width, #myRings, #blocks, #myIslands)
    end
    job.progress = 0.08
    -- (01/12) morceaux attendus pour l'avancement (O.region) : par sens essayé et par véhicule, entrée + tours + îlots +
    -- lignes (deux ordres essayés) ; estimation, l'avancement ne dépasse jamais 97 % avant la fin
    do
        local units = 0
        for _, pv in ipairs(perV) do
            local rows = 0
            for _, b in ipairs(pv.blocks or {}) do
                rows = rows + (b.rows ~= nil and #b.rows or 0)
            end
            units = units + 1 + #(pv.rings or {}) + #(pv.islands or {}) + rows * 2
        end
        local dirs = (FPPlanDirection ~= nil and d.dirMode == FPPlanDirection.AUTO) and 2 or 1
        job.progressUnits = math.max(1, units * dirs)
    end

    -- 5. ordre et points de passage
    local islandPolys = {}
    for _, isl in ipairs(d.islands) do
        islandPolys[#islandPolys + 1] = isl.poly
    end
    -- bord extérieur de chaque tour (coins : l'outil va au ras de ce bord), seulement avec le catalogue
    if FPManeuver ~= nil then
        for _, r in ipairs(rings) do
            local o = r.offset - r.width / 2
            if o > 0.05 then
                r.bounds = geo.offsetInside(d.boundary, o, tick)[1] or d.boundary
            else
                r.bounds = d.boundary
            end
        end
    end
    if d.vine ~= nil then
        for _, poly in ipairs(FPPlanVines.rowPolys(d.vine)) do
            islandPolys[#islandPolys + 1] = poly -- rangs : interdits aux manœuvres
        end
    end
    local allRings = {}
    for _, r in ipairs(rings) do
        allRings[#allRings + 1] = { path = r.path, width = r.width }
    end
    for _, ir in ipairs(islandRings) do
        allRings[#allRings + 1] = { path = ir.path, width = ir.width }
    end
    local shared = {
        islandPolys = islandPolys,
        allRings = allRings,
        cornerStyle = d.cornerStyle,
        -- [FP plan-debord-toujours] le plan reste dans le champ quel que soit le réglage Strict (vigne : règle d'avant)
        outside = d.vine ~= nil and type(input.outside) == "function" and input.outside or nil,
        outerOverlap = outerOverlap, -- [FP arracheuse-coin-debord] débord du 1er tour (le tour lui-même roule là)
        strict = d.vine ~= nil and FPPlan.isStrict(input) or nil, -- [FP arracheuse-coin-debord] Strict : sortie du champ interdite
        obstacleAt = FPPlan.obstacleProbe(input, d), -- (21/11, 1.1.9.7) manœuvres : poteaux, arbres (FieldPlanManeuverCheck.sweep) ; (01/12) vigne : sans les pieds de vigne
        obstacleCache = {},
        warnings = warnings,
        entry = d.entry,
        boundary = d.boundary,
        rawBoundary = FPPlanSlit ~= nil and FPPlanSlit.remove(input.boundary) or input.boundary, -- [FP plan-dans-le-champ] bord du jeu, pas redressé
        innerRingPath = #rings > 0 and rings[#rings].path or nil,
        radius = d.radius,
        frame = frame,
        headlandFirst = d.headlandFirst,
        finishAtEntry = d.finishAtEntry and d.endPoint == nil,
        endPoint = d.endPoint,
        startPoint = d.startPoint,
        windrowSide = d.windrowSide,
        standingCrop = d.standingCrop,
        harvest = d.harvest,
        chopper = d.chopper,
        noFan = d.noFan,
        noCornerFan = d.noCornerFan,
        vine = d.vine, -- (01/12) vigne : demi-tours finis dans l'axe du rang (FieldPlanOrder.callCatalog)
        -- [FP-DEBUT arracheuse-demi-tours] arracheuse : entrée en bandes et demi-tours (FieldPlanOrder lit job.rootEntry)
        rootEntry = d.rootEntry,
        -- [FP-FIN arracheuse-demi-tours]
    }
    -- (24/11) direction d'arrivée au champ : départ du 1er tour aligné (FieldPlanOrder.startAligned)
    if FPPlanDirection ~= nil and FPPlanDirection.arrival ~= nil and d.entry ~= nil then
        local ax, az = FPPlanDirection.arrival(d.boundary, d.entry, input.entry, d.startPoint)
        if ax ~= nil then
            shared.arrival = { x = ax, z = az }
        end
    end
    -- parcours de chaque véhicule dans le sens cw (tours retournés au besoin, coins vifs gardés)
    local function assembleAll(cw, warn)
        local ringsCw, islandsCw = rings, islandRings
        if cw ~= d.clockwise then
            ringsCw, islandsCw = {}, {}
            for k, r in ipairs(rings) do
                local c = {}
                for key, val in pairs(r) do
                    c[key] = val
                end
                c.path = FPPlanHeadlands.orient(r.path, cw, true)
                ringsCw[k] = c
            end
            for k, ir in ipairs(islandRings) do
                local c = {}
                for key, val in pairs(ir) do
                    c[key] = val
                end
                c.path = FPPlanHeadlands.orient(ir.path, cw, true)
                islandsCw[k] = c
            end
        end
        local sh = {}
        for key, val in pairs(shared) do
            sh[key] = val
        end
        sh.warnings = warn
        sh.innerRingPath = #ringsCw > 0 and ringsCw[#ringsCw].path or nil
        local out = {}
        for i, pv in ipairs(perV) do
            local p = {}
            for key, val in pairs(pv) do
                p[key] = val
            end
            p.rings, p.islands = {}, {}
            for _, r in ipairs(ringsCw) do
                if r.vehicle == i then
                    p.rings[#p.rings + 1] = r
                end
            end
            for _, ir in ipairs(islandsCw) do
                if ir.vehicle == i then
                    p.islands[#p.islands + 1] = ir
                end
            end
            -- (30/11 soir) une unité de calcul par véhicule et par sens : ses avertissements à part, rendus avec elle
            -- (calcul étalé sans coroutine : une unité finie n'est pas refaite, voir FPPlan.memoCall)
            local function unitFn()
                sh.warnings = {}
                local wps, st = FPPlanOrder.assemble(sh, p, tick)
                return wps, st, sh.warnings
            end
            local asmSig = string.format("asm|%s|%d", tostring(cw), i)
            if FPPlan.rp ~= nil then
                FPPlan.rp.asmKey = asmSig
            end
            local okU, wps, st, added = FPPlan.memoCall(asmSig, false, unitFn)
            if FPPlan.rp ~= nil and FPPlan.rp.frees ~= nil then
                FPPlan.rp.frees[asmSig], FPPlan.rp.frees[asmSig .. "|B"] = nil, nil
            end
            sh.warnings = warn
            if not okU then
                error(wps, 0)
            end
            for _, w in ipairs(added or {}) do
                warn[#warn + 1] = w
            end
            out[i] = { pv = pv, wps = wps, maneuvers = st }
        end
        out.rings, out.islands = ringsCw, islandsCw
        return out
    end
    -- (30/11 soir) suite du calcul (ordre, demi-tours, couverture) : rejouée à chaque image par le calcul étalé sans
    -- coroutine ; le début (fourrières, angle, lignes) n'est fait qu'une fois
    local warnBase = #warnings -- [FP plan-bras] avertissements d'avant la suite (la suite est rejouée)
    local function finish()
    -- [FP-DEBUT plan-bras] suite rejouée plusieurs fois : ses avertissements ne sont comptés qu'une fois
    for k = #warnings, warnBase + 1, -1 do
        warnings[k] = nil
    end
    -- [FP-FIN plan-bras]
    -- (18/11) sens des tours : Auto = les deux sens assemblés, le départ le plus naturel gardé (FieldPlanDirection.lua)
    local clockwise = d.clockwise
    local assembled
    local dirInfo = nil
    if FPPlanDirection ~= nil and d.dirMode == FPPlanDirection.AUTO then
        local warnCw, warnCcw = {}, {}
        local listCw = assembleAll(true, warnCw)
        local listCcw = assembleAll(false, warnCcw)
        local ctx = FPPlanDirection.context(d, input)
        local function scored(cw, list)
            local l = {}
            for i, a in ipairs(list) do
                l[i] = { wps = a.wps, maneuvers = a.maneuvers }
            end
            return FPPlanDirection.score(ctx, cw, l)
        end
        local best, other, choice = FPPlanDirection.choose(scored(true, listCw), scored(false, listCcw), ctx)
        clockwise = best.clockwise
        assembled = clockwise and listCw or listCcw
        for _, w in ipairs(clockwise and warnCw or warnCcw) do
            warnings[#warnings + 1] = w
        end
        dirInfo = FPPlanDirection.summary(d.dirMode, clockwise, input, warnings, best, other, choice, ctx)
    else
        assembled = assembleAll(clockwise, warnings)
        if FPPlanDirection ~= nil and d.dirMode ~= nil then
            dirInfo = FPPlanDirection.summary(d.dirMode, clockwise, input, warnings)
        end
    end
    -- [FP-DEBUT plan-bras] pulvérisateur à rampe : demi-largeur permise de chaque bras le long du plan (obstacles
    -- fixes, bord du champ, îlots), voir FieldPlanArms.lua. Calcul par paquets gardés (calcul étalé) ; rien n'est
    -- écrit sur les points ici (la suite peut être rejouée) ; une erreur laisse les bras ouverts, le plan est gardé
    -- [FP-DEBUT plan-etroit] pulvérisateur à rampe : passes en plus dans les zones du champ trop étroites pour la rampe
    -- ouverte (FieldPlanNarrow.lua). Calcul étalé : une unité gardée pour le tout, faite d'unités courtes (mesure de
    -- couverture du plan d'origine, puis celles de FieldPlanNarrow : zones, place autour, chemins, essais de passe,
    -- pose) ; entre deux unités le calcul peut s'arrêter jusqu'à l'image suivante. Rien n'est changé dans les points
    -- d'origine ; une erreur laisse le plan tel quel
    local narrow = nil
    if d.arms and FPPlanNarrow ~= nil and FPPlanNarrow.ON and FPPlanNarrow.compute ~= nil and FPPlanArms ~= nil and FPPlanCoverage ~= nil then
        local function narrowCall(sig, fn, ...)
            local okU, r = FPPlan.memoCall(sig, false, fn, ...)
            if not okU then
                error(r, 0)
            end
            return r
        end
        local function narrowUnit()
            -- la grille et les totaux rendus par cette unité sont les mêmes tables d'une image à l'autre : les passes
            -- posées (unité « pose » de FieldPlanNarrow) y restent comptées
            local m0 = narrowCall("etroit|mesure", function()
                local covIn = {}
                for i, a in ipairs(assembled) do
                    covIn[i] = { width = a.pv.width, waypoints = a.wps }
                end
                local c, g, n = FPPlanCoverage.measure(d.boundary, islandPolys, covIn, tick)
                return { cov = c, grid = g, cnt = n }
            end)
            local cov0, grid0, cnt0 = m0.cov, m0.grid, m0.cnt
            local out = { cov = cov0, grid = grid0, cnt = cnt0, wps = {}, logs = {}, passes = 0 }
            for i, a in ipairs(assembled) do
                local hitchN = a.pv.hitch
                if a.pv.canReverse == false then
                    out.logs[#out.logs + 1] = string.format("passes étroites : véhicule %s sans marche arrière, aucune passe en plus", tostring(a.pv.id))
                elseif not (type(hitchN) == "table" and type(hitchN.bodyWidth) == "number") then
                    -- en marche arrière : outil traîné, c'est lui qui suit la trace (son arrière dépasse d'une demi-
                    -- longueur d'outil) ; sinon le tracteur la suit et l'outil dépasse derrière lui (repères de l'outil)
                    local trailedN = type(hitchN) == "table" and (hitchN.kind == "traine" or hitchN.kind == "semiporte" or hitchN.kind == "semi-porte")
                        and (tonumber(hitchN.L) or 0) >= 0.5
                    local fmN, bmN = tonumber(a.pv.frontMarker), tonumber(a.pv.backMarker)
                    local rearN = trailedN and 1 or 3
                    if fmN ~= nil and bmN ~= nil and fmN > bmN + 0.1 then
                        rearN = trailedN and (fmN - bmN) / 2 or math.max(0, -bmN)
                    end
                    local resN = FPPlanNarrow.compute({ half = a.pv.width / 2, radius = d.radius, wps = a.wps, boundary = d.boundary, islands = islandPolys,
                        obstacleAt = FPPlan.obstacleProbe(input, d), obstacleHigh = tonumber(input.obstacleHigh), dubins = geo.dubins, rear = rearN,
                        id = i, call = narrowCall, tick = tick }, grid0, cnt0, cov0)
                    for _, line in ipairs(resN.logs) do
                        out.logs[#out.logs + 1] = line
                    end
                    if #resN.passes > 0 then
                        out.wps[i] = FPPlanNarrow.splice(a.wps, resN.passes)
                        out.passes = out.passes + #resN.passes
                    end
                end
            end
            return out
        end
        local okN, resN = FPPlan.memoCall("etroit", false, narrowUnit)
        if okN then
            narrow = resN
        else
            FPPlan.log("passes étroites : calcul impossible (%s), plan gardé sans elles", tostring(resN))
        end
    end
    -- [FP-FIN plan-etroit]
    local armsRes = nil
    if d.arms and FPPlanArms ~= nil and FPPlanArms.compute ~= nil then
        armsRes = {}
        local function armsCall(sig, fn, ...)
            local okU, r = FPPlan.memoCall(sig, false, fn, ...)
            if not okU then
                error(r, 0)
            end
            return r
        end
        for i, a in ipairs(assembled) do
            local hitchA = a.pv.hitch
            if type(hitchA) == "table" and type(hitchA.bodyWidth) == "number" then
                FPPlan.log("bras %s : machine étroite (%.1f m), pas de rampe à replier", tostring(a.pv.id), hitchA.bodyWidth)
            else
                local okA, res = pcall(FPPlanArms.compute, { id = i, half = a.pv.width / 2, boundary = d.boundary, islands = islandPolys,
                    probe = type(input.armsProbe) == "function" and input.armsProbe or nil, call = armsCall },
                    (narrow ~= nil and narrow.wps[i] ~= nil) and narrow.wps[i] or a.wps) -- [FP plan-etroit] points avec les passes en plus
                if okA then
                    armsRes[i] = res
                elseif res == FPPlan.PAUSE then
                    error(FPPlan.PAUSE, 0)
                else
                    FPPlan.log("bras %s : calcul impossible (%s), bras laissés ouverts", tostring(a.pv.id), tostring(res))
                end
            end
        end
    end
    -- [FP-FIN plan-bras]
    local perVehicle = {}
    local covInput = {}
    local man = { count = 0, reverse = 0, invalid = 0, shortened = 0 }
    for i, a in ipairs(assembled) do
        local pv, wps, st = a.pv, a.wps, a.maneuvers
        -- [FP-DEBUT plan-etroit] points du véhicule avec les passes en plus
        if narrow ~= nil and narrow.wps[i] ~= nil then
            wps = narrow.wps[i]
        end
        -- [FP-FIN plan-etroit]
        if d.chopper and FPPlanUnloadSide ~= nil then
            FPPlanUnloadSide.mark(wps, FPPlanHarvest ~= nil and FPPlanHarvest.side(input) or nil, dirInfo ~= nil and dirInfo.pipeToCrop == true, clockwise) -- (18/11) ensileuse ; (22/11) côté sur les tours selon le sens : côté de la benne prévu, voir FieldPlanUnloadSide.lua
        elseif dirInfo ~= nil and dirInfo.pipeToCrop then
            FPPlanDirection.markPipeCrop(wps) -- (18/11) moissonneuse : goulotte côté culture sur les fourrières
        end
        -- [FP-DEBUT plan-bras] demi-largeurs permises écrites sur les points (armL, armR)
        if armsRes ~= nil and armsRes[i] ~= nil then
            local nArm = FPPlanArms.apply(wps, armsRes[i])
            for _, line in ipairs(FPPlanArms.describe(armsRes[i], tostring(pv.id))) do
                FPPlan.log("%s", line)
            end
            FPPlan.log("bras %s : %d point(s) du plan sur %d avec une demi-largeur réduite", tostring(pv.id), nArm, #wps)
        end
        -- [FP-FIN plan-bras]
        perVehicle[pv.id] = { waypoints = wps, width = pv.width, index = i, maneuvers = st }
        covInput[i] = { width = pv.width, waypoints = wps }
        man.count = man.count + st.count
        man.reverse = man.reverse + st.reverse
        man.invalid = man.invalid + st.invalid
        man.shortened = man.shortened + st.shortened
    end
    FPPlan.log("manœuvres : %d, dont %d avec recul, %d invalide(s), %d ligne(s) ou fourrière(s) raccourcie(s)%s", man.count, man.reverse,
        man.invalid, man.shortened,
        FPManeuver == nil and " (catalogue absent : demi-tours simples)" or "")
    job.progress = 0.97

    -- 6. couverture
    -- (03/12) prétailleuse entrée essieu au premier pied (FPPlanOrder.sideEntryAdvance) : début de rang travaillé en
    -- finissant le virage, compté comme une passe
    if d.vine ~= nil then
        local n0 = #covInput
        for i = 1, n0 do
            local a = assembled[i]
            local sc = a ~= nil and a.maneuvers ~= nil and a.maneuvers.sideCover or nil
            if type(sc) == "table" and #sc > 0 then
                local strips = {}
                for k, s4 in ipairs(sc) do
                    strips[#strips + 1] = { x = s4[1], z = s4[2], lower = true, row = "entree" .. k }
                    strips[#strips + 1] = { x = s4[3], z = s4[4], raise = true, row = "entree" .. k }
                end
                covInput[#covInput + 1] = { width = covInput[i].width, waypoints = strips }
            end
        end
    end
    local cov
    if d.vine ~= nil and vineLanes ~= nil and #vineLanes > 0 then
        local outer, holes = FPPlanVines.coverArea(d.vine, vineLanes, d.vehicles[1].width)
        cov = FPPlanCoverage.measure(outer, holes, covInput, tick, 0.5) -- couloirs seulement, cases fines
    else
        -- [FP-DEBUT plan-bras] grille gardée le temps du relevé des zones non faites (pulvérisateur à rampe)
        local covGrid, covCnt
        -- [FP-DEBUT plan-etroit] couverture déjà mesurée avec les passes en plus (pas mesurée deux fois)
        if narrow ~= nil then
            cov, covGrid, covCnt = narrow.cov, narrow.grid, narrow.cnt
            for _, line in ipairs(narrow.logs) do
                FPPlan.log("%s", line)
            end
        else
            cov, covGrid, covCnt = FPPlanCoverage.measure(d.boundary, islandPolys, covInput, tick)
        end
        -- [FP-FIN plan-etroit]
        if d.arms and FPPlanArms ~= nil and FPPlanArms.missedZones ~= nil then
            local okZ, zones = pcall(FPPlanArms.missedZones, covGrid, covCnt)
            if okZ then
                FPPlan.log("zones non faites d'au moins %d m² : %d", FPPlanArms.ZONE_MIN, #zones)
                for k, z in ipairs(zones) do
                    if k > FPPlanArms.ZONE_MAX then
                        break
                    end
                    FPPlan.log("zone non faite %d : %.0f m², environ %.0f m x %.0f m, centre (%.1f, %.1f)", k, z.area, z.length, z.width, z.x, z.z)
                end
            else
                FPPlan.log("zones non faites : relevé impossible (%s)", tostring(zones))
            end
        end
        -- [FP-FIN plan-bras]
    end
    FPPlan.log("couverture : champ %.0f m², travaillé %.0f, manqué %.0f, double %.0f, hors champ %.0f",
        cov.field, cov.worked, cov.missed, cov.overlap, cov.outside)
    -- (01/12) vigne : outil baissé LOWER_BEFORE m avant le premier piquet (FPPlanVines.lateLower)
    if d.vine ~= nil and vineLanes ~= nil then
        local nLate = 0
        for _, pv in pairs(perVehicle) do
            nLate = nLate + FPPlanVines.lateLower(pv.waypoints, d.vine, vineLanes)
        end
        FPPlan.log("vigne : %d baisse(s) d'outil avancée(s) à %.1f m avant le premier piquet", nLate, FPPlanVines.LOWER_BEFORE)
        -- (02/12 soir) prétailleuse : passes droites rapprochées du rang de l'outil (demi-tours et ordre inchangés)
        if d.vine.side ~= nil and not d.vine.straddle then
            local nSide = 0
            for _, pv in pairs(perVehicle) do
                nSide = nSide + FPPlanVines.sideShift(pv.waypoints, d.vine)
            end
            FPPlan.log("vigne : prétailleuse à %s : %d passe(s) décalée(s) de %.2f m vers le rang (tracteur à %.2f m du rang)",
                d.vine.side == "right" and "droite" or "gauche", nSide, FPPlanVines.sideShiftOf(d.vine), d.vine.spacing / 2 - FPPlanVines.sideShiftOf(d.vine))
        end
    end

    local headlands = {}
    for k, r in ipairs(assembled.rings) do
        headlands[k] = r.path
    end
    local islandHeadlands = {}
    for k, ir in ipairs(assembled.islands) do
        islandHeadlands[k] = ir.path
    end
    for _, w in ipairs(warnings) do
        FPPlan.log("avertissement : %s", w)
    end
    job.plan = {
        version = FPPlan.VERSION,
        genVersion = FPPlan.GEN_VERSION, -- (19/11) plan rangé d'une version plus ancienne : refait (FieldPlanStale.lua)
        hash = job.hash,
        angle = angle,
        headlands = headlands,
        islandHeadlands = islandHeadlands,
        -- [FP-DEBUT plan-ilots] contours des îlots gardés avec le plan : la tâche les évite (opts.islands)
        islands = (function()
            local t = {}
            for k, isl in ipairs(d.islands) do
                local c = {}
                for i, p in ipairs(isl.poly) do
                    c[i] = { x = p.x, z = p.z }
                end
                t[k] = c
            end
            return t
        end)(),
        -- [FP-FIN plan-ilots]
        coverage = { worked = cov.worked, field = cov.field, missed = cov.missed, overlap = cov.overlap, outside = cov.outside },
        perVehicle = perVehicle,
        warnings = warnings,
        maneuvers = man,
        cornerStyle = d.cornerStyle,
        overlap = d.vehicles[1].overlap,
        entry = { x = d.entry.x, z = d.entry.z },
        blocks = nBlocks,
        boundary = d.boundary,
        clockwise = clockwise, -- (18/11) sens des tours retenu
        vine = d.vine ~= nil or nil, -- (01/12) plan de vigne (FieldPlanVines.lua)
        rootHarvest = d.rootEntry == true or nil, -- [FP arracheuse-plan] plan d'arracheuse : aperçus des demi-tours cachés
        vineStraddle = d.vine ~= nil and d.vine.straddle == true or nil, -- (02/12) vendangeuse : lignes sur les rangs
        vineGen = d.vine ~= nil and FPPlanVines.PLAN_VERSION or nil, -- (01/12) version du plan de vigne (FieldPlanStale.sameInput)
        direction = dirInfo, -- (18/11) { mode, clockwise, name, reason, pipeToCrop, windrowOut } (FieldPlanDirection.lua)
    }
    job.progress = 1
    end
    if job.replay ~= nil then
        job.cont = finish
        return
    end
    finish()
end
fpp.run = run -- [morceau]
