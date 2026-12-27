-- [morceau] Assemble : assemblage final du plan. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, G = fpp.O, fpp.G -- [morceau]
O.FREE_END_WEIGHT = 0.1   -- (17/11) fourrières d'abord sans fin imposée : poids de la fin près de l'entrée
O.END_WEIGHT = 20         -- « Finir ici » : poids de la distance fin -> point choisi dans l'ordre des blocs
O.ROOT_START_ADV = 6  -- [FP arracheuse-entree-droite] m d'avance sur le 1er tour au moins depuis le dernier recul
O.ROOT_R_K = 1.75     -- [FP arracheuse-bandes-bord] rayon des liaisons d'entrée = rayon du plan x K (07/12 1.6.9.3 champ 56 : Varitron

-- ------------------------------------------------------------------------------------------------------------
-- Assemblage du parcours d'un véhicule
-- ------------------------------------------------------------------------------------------------------------

-- job = données du plan ; v = { id, width, rings, islands, blocks, square }
function O.assemble(job, v, tick)
    local geo = G()
    local bld = O.newBuilder()
    bld.tick = tick
    bld.job = job
    bld.vehicle = v
    bld.width = v.width
    bld.radius = job.radius
    -- distance outil -> avant du tracteur (attelage droit) : repères de l'outil, sinon attelage, + 3,5 m de tracteur
    local fm, bm = v.frontMarker, v.backMarker
    local behind = 2
    if type(fm) == "number" and type(bm) == "number" and fm > bm + 0.1 then
        behind = -(fm + bm) / 2
    elseif type(v.hitch) == "table" and v.hitch.kind ~= "porte" then
        behind = (v.hitch.h or 0) + (v.hitch.L or 0)
    end
    bld.reachAhead = math.max(0, behind + 3.5)
    bld.warnings = job.warnings
    bld.stats = { count = 0, reverse = 0, invalid = 0, warned = 0, shortened = 0 }
    -- récolte avec catalogue de manœuvres : zone déjà récoltée tenue à jour au fil du parcours
    if job.headlandFirst and job.standingCrop ~= false and FPManeuver ~= nil and job.boundary ~= nil then
        local rp = FPPlan ~= nil and FPPlan.rp or nil
        if rp ~= nil then
            -- calcul étalé sans coroutine : la même zone libre d'une image à l'autre, tenue par son journal
            rp.frees = rp.frees or {}
            local key = tostring(rp.asmKey)
            local f = rp.frees[key]
            if f == nil then
                f = O.newFree(job.boundary, tick)
                f.journal, f.len = {}, 0
                rp.frees[key] = f
            end
            f.tick = tick
            bld.free = f
            bld.freePending = { f, 0 } -- début du parcours : rien de travaillé
        else
            bld.free = O.newFree(job.boundary, tick)
        end
    end
    -- fourrières déjà travaillées (récolte) : les liaisons passent toujours par elles, jamais dans la culture
    bld.ringOnly = job.headlandFirst
    local entry = job.entry
    local innerPath = job.innerRingPath
    local radius = job.radius
    local advance = math.max(radius, 2 * v.width)
    local frame = job.frame

    -- le parcours part de l'entrée (liaison jusqu'au premier travail, sauf récolte qui y baisse l'outil)
    if not v.square and not (job.headlandFirst and #v.rings > 0) and job.startPoint == nil then
        bld:point(entry.x, entry.z, "link", nil)
    end

    local entryStartAt = nil
    local function entryPart()
        local entryStartAt = nil
    if v.square then
        -- (21/11, 1.1.9.5) récolte avec recul possible : carré d'entrée en éventail, avance puis recul (pas de spaghetti)
        local fromEntry = job.harvest and not job.chopper and job.headlandFirst and job.startPoint == nil
            and #v.rings > 0 and v.rings[1].index == 1
        local okFan, P0, h0 = false, nil, nil
        -- [FP-DEBUT arracheuse-plan] arracheuse : entrée en bandes depuis le bord ; moissonneuse, ensileuse inchangées
        local rootEntry = false
        local P1, h1 = nil, nil -- [FP arracheuse-bandes-pleines]
        if job.rootEntry and job.harvest and not job.chopper and v.canReverse ~= false then
            okFan, P0, h0, P1, h1 = O.entryRoot(bld, job.boundary, entry, v.width, radius * O.ROOT_R_K, fromEntry and v.rings[1].path or nil) -- [FP arracheuse-bandes-bord] rayon réel
            rootEntry = okFan
        end
        -- [FP-DEBUT arracheuse-plan-refait]
        if FPManeuver ~= nil and FPManeuver.log ~= nil then
            FPManeuver.log("entree : arracheuse %s, recolte %s, ensileuse %s, recul %s, bandes %s", tostring(job.rootEntry), tostring(job.harvest),
                tostring(job.chopper), tostring(v.canReverse), tostring(rootEntry))
        end
        -- [FP-FIN arracheuse-plan-refait]
        -- [FP-FIN arracheuse-plan]
        if not okFan and job.harvest and not job.noFan and v.canReverse ~= false then
            -- [FP Moissonneuse-2-passes-entree] moissonneuse (coupe attelée, hors ensileuse) : 2 passes d'entrée
            local twoPasses = job.headerHarvest == true and not job.chopper
            if twoPasses and FPManeuver ~= nil and FPManeuver.log ~= nil then
                FPManeuver.log("moissonneuse (coupe attelee) : carre d'entree en eventail de 2 passes")
            end
            okFan, P0, h0 = O.entryFan(bld, job.boundary, entry, v.width, radius, fromEntry and v.rings[1].path or nil, twoPasses)
        end
        if not okFan then
            O.entrySquare(bld, job.boundary, entry, v.width, radius)
        elseif P0 ~= nil then
            entryStartAt = O.entryStart(bld, job.boundary, v.rings[1].path, P0, h0, rootEntry and radius * O.ROOT_R_K or radius, v.rings[1].index, -- [FP arracheuse-bandes-bord] rayon réel
                rootEntry and O.ROOT_START_ADV or nil) or false -- [FP arracheuse-plan] [FP arracheuse-entree-droite] départ du bout du dernier recul
            if entryStartAt == false and rootEntry and P1 ~= nil then -- [FP arracheuse-bandes-pleines] bandes de l'autre côté : sinon depuis l'entrée
                entryStartAt = O.entryStart(bld, job.boundary, v.rings[1].path, P1, h1, radius * O.ROOT_R_K, v.rings[1].index, O.ROOT_START_ADV) or false
            end
        end
    end
        return entryStartAt
    end
    -- (calcul étalé sans coroutine) entrée, tours, lignes, îlots : morceaux gardés (O.region)
    entryStartAt = O.region(bld, "entry", entryPart)
    if type(entryStartAt) == "table" then
        local c = {}
        for k, x in pairs(entryStartAt) do
            c[k] = x
        end
        entryStartAt = c
    end

    local function doIslands(list)
        for k, isl in ipairs(list) do
            O.region(bld, string.format("isl|%d|%s", k, tostring(isl.index)), function()
                local from = bld:last() or entry
                local _, _, q = geo.project(isl.path, from.x, from.z)
                O.link(bld, q, innerPath, "link")
                O.ring(bld, isl.path, q, 0, isl.index, false)
                bld:last().raise = true
            end)
        end
    end

    -- récolte : les tours d'îlots se font au fil des rangs ; sol : après le centre
    local function doCenter(start, withIslands)
        if bld.free ~= nil then
            O.region(bld, "stamp", function()
            -- toutes les fourrières (de tous les véhicules) sont faites avant les rangs
            for _, r in ipairs(job.allRings or {}) do
                bld.free:stampLoop(r.path, r.width / 2)
            end
            -- (17/11) hors récolte : les coins arrondis de la fourrière extérieure laissent un peu de culture au ras
            -- du bord ; on peut y manœuvrer (bande d'une demi-largeur le long du contour)
            if not job.harvest and job.boundary ~= nil and #v.rings > 0 and v.rings[1].index == 1 then
                bld.free:stampLoop(job.boundary, v.rings[1].width / 2)
            end
            end)
        end
        -- job.finish : point où finir les lignes (reste d'un camarade : à côté de lui), sinon l'entrée
        -- job.endPoint (« Finir ici ») : fin des lignes vers le point choisi (pesée fort quand rien ne vient après)
        local endRows = job.finish or job.endPoint or entry
        local weight = job.finish == nil and job.endPoint ~= nil and (job.headlandFirst or #v.rings == 0) and O.END_WEIGHT or nil
        local sWeight = nil
        if job.startPoint ~= nil and (not job.headlandFirst or #v.rings == 0) then
            start, sWeight = job.startPoint, O.END_WEIGHT -- (17/11) « Commencer ici » : lignes commencées au point choisi
        end
        if weight == nil and job.headlandFirst and job.finish == nil and job.endPoint == nil and not job.finishAtEntry then
            -- (17/11) fourrières d'abord, fin libre : les lignes partent au plus près de la fin des fourrières (pas de
            -- grande liaison en travers du champ) ; la fin près de l'entrée ne sert plus qu'à départager
            weight = O.FREE_END_WEIGHT
        end
        local isles = withIslands and v.islands or nil
        if weight == O.FREE_END_WEIGHT and #v.blocks > 0 then
            -- (17/11) deux ordres essayés : départ au plus près (court) et fin près de l'entrée (d'origine) ; le court est
            -- gardé sauf s'il donne plus de manœuvres invalides
            if FPPlan ~= nil and FPPlan.rp ~= nil then
                -- calcul étalé sans coroutine : chaque ordre est un morceau gardé ; le second part de l'état d'avant
                -- avec sa propre zone libre (copie faite une fois)
                local rp = FPPlan.rp
                local before = bld.pendingSnap
                if before == nil then
                    before = O.fullSnap(bld)
                    bld.pendingSnap = before
                end
                local mainFree = before.freeObj
                local restA, invA = O.region(bld, "ordreA", function()
                    local orderA = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, weight, sWeight)
                    local _, r = O.rows(bld, frame, orderA, radius, innerPath, isles, v.width)
                    O.sync(bld)
                    return r, bld.stats.invalid
                end, nil, nil, nil, true)
                local snapA = bld.pendingSnap or O.fullSnap(bld)
                local beforeB = {}
                for k, x in pairs(before) do
                    beforeB[k] = x
                end
                if mainFree ~= nil then
                    local key = tostring(rp.asmKey) .. "|B"
                    local fork = rp.frees[key]
                    if fork == nil then
                        fork = O.forkFree(mainFree, before.nFree)
                        rp.frees[key] = fork
                    end
                    beforeB.freeObj = fork
                end
                bld.pendingSnap = beforeB
                local restB, invB = O.region(bld, "ordreB", function()
                    local orderB = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, nil, sWeight)
                    local _, r = O.rows(bld, frame, orderB, radius, innerPath, isles, v.width)
                    O.sync(bld)
                    return r, bld.stats.invalid
                end, nil, nil, nil, true)
                if invA <= invB then
                    bld.pendingSnap = snapA
                    bld.freePending = nil
                    return restA
                end
                return restB
            end
            local before = bld:snapshot()
            local orderA = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, weight, sWeight)
            local _, restA = O.rows(bld, frame, orderA, radius, innerPath, isles, v.width)
            local invA = bld.stats.invalid
            local afterA = bld:restore(before)
            local orderB = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, nil, sWeight)
            local _, restB = O.rows(bld, frame, orderB, radius, innerPath, isles, v.width)
            if invA <= bld.stats.invalid then
                bld:restore(afterA)
                return restA
            end
            return restB
        end
        local order = O.orderBlocks(frame, v.blocks, start, endRows, tick, innerPath, job.headlandFirst, job.windrowSide, weight, sWeight)
        local _, rest = O.rows(bld, frame, order, radius, innerPath, isles, v.width)
        return rest
    end

    if job.headlandFirst then
        local from = O.lastPoint(bld) or entry
        if #v.rings > 0 then
            local down = false
            -- (calcul étalé sans coroutine) approche du premier tour : un morceau gardé (O.region)
            from, down = O.region(bld, "approche", function()
            local from = bld:last() or entry
            local down = false
            if bld:last() == nil and job.startPoint ~= nil and v.rings[1].index == 1 then
                -- (17/11) « Commencer ici » : premier tour commencé à hauteur du point, sans trajet depuis l'entrée
                from = select(3, geo.project(v.rings[1].path, job.startPoint.x, job.startPoint.z))
            elseif bld:last() == nil and v.rings[1].index ~= 1 then
                -- tour intérieur : on rejoint son tour outil levé, sans travailler les tours des autres
                bld:point(entry.x, entry.z, "link", nil)
                O.link(bld, select(3, geo.project(v.rings[1].path, entry.x, entry.z)), nil, "link")
            elseif bld:last() == nil then
                -- la machine entre outil baissé depuis l'entrée
                bld.pass = bld.pass + 1
                bld:point(entry.x, entry.z, "headland", { lower = true, ring = v.rings[1].index })
                bld.pass = bld.pass - 1
                down = true
            elseif entryStartAt then
                from = entryStartAt
                down = true
            else
                O.link(bld, select(3, geo.project(v.rings[1].path, from.x, from.z)), nil, "link")
            end
            local c = {}
            for k, x in pairs(from) do
                c[k] = x
            end
            return c, down
            end)
            local c = {}
            for k, x in pairs(from) do
                c[k] = x
            end
            from = c
            O.ringSeries(bld, v.rings, from, advance, down)
        end
        doIslands(doCenter(O.lastPoint(bld) or entry, true))
    else
        doCenter(O.lastPoint(bld) or entry, false)
        doIslands(v.islands)
        if #v.rings > 0 then
            local inner = {}
            for i = #v.rings, 1, -1 do
                inner[#inner + 1] = v.rings[i]
            end
            local from = O.lastPoint(bld) or entry
            -- le dernier tour (extérieur) doit finir près de l'entrée (ou du point « Finir ici ») : on commence
            -- chaque tour à sa hauteur
            local target = job.endPoint or entry
            local _, _, q = geo.project(inner[1].path, target.x, target.z)
            if job.endPoint == nil and geo.dist(from, entry) > 2 * geo.dist(from, q) then
                -- un peu en avant sur le tour : arrivée en biais, le tracteur ne file pas vers le bord
                q = geo.ahead(inner[1].path, from.x, from.z, bld.reachAhead or 0)
            elseif #inner > 1 then
                -- (18/11) départ reculé des diagonales qui suivent : le dernier tour finit à hauteur de l'entrée (ou
                -- du point « Finir ici »), pas une diagonale plus loin
                local back = 0
                for i = 2, #inner do
                    back = back + O.ringAdvance(bld, inner[i], advance)
                end
                q = geo.ahead(inner[1].path, q.x, q.z, -back)
            end
            O.region(bld, "vers-tours", function()
                O.link(bld, q, innerPath, "link")
            end)
            O.ringSeries(bld, inner, q, advance)
        end
    end

    O.sync(bld)
    O.freeSync(bld)
    if job.finishAtEntry and #bld.wps > 0 then
        -- le dernier passage continue outil baissé jusqu'à l'entrée
        local last = bld:last()
        last.raise = false
        local outerFinal = not job.headlandFirst and #v.rings > 0 and v.rings[1].index == 1
        local via = innerPath
        if outerFinal then
            via = nil -- déjà sur la fourrière extérieure : tout droit jusqu'à l'entrée
        end
        -- (17/11) rouleau : sortie lisse jusqu'à l'entrée quand elle reste dans le champ (FieldPlanGrass.lua)
        local smooth = job.headlandFirst and FPPlanGrass ~= nil and FPPlanGrass.exitPath(job.boundary, bld.wps, entry, radius) or nil
        if smooth ~= nil then
            for k = 2, #smooth do
                bld:point(smooth[k].x, smooth[k].z, "exit", nil)
            end
        else
            O.link(bld, entry, via, "exit", nil)
        end
        bld:last().raise = true
    end
    -- [FP-DEBUT plan-sans-manoeuvre] points de début et de fin du parcours
    if job.vine == nil and #bld.wps > 0 then
        bld.wps[1].planStart = true
        bld.wps[#bld.wps].planEnd = true
    end
    -- [FP-FIN plan-sans-manoeuvre]
    O.tractorPositions(bld.wps, v.offsetX or 0)
    if tick then
        tick(2 * #bld.wps)
    end
    local st = bld.stats
    if st.warned > O.MAX_WARNINGS and job.warnings ~= nil then
        job.warnings[#job.warnings + 1] = string.format("véhicule %s : %d autre(s) manœuvre(s) à vérifier", tostring(v.id),
            st.warned - O.MAX_WARNINGS)
    end
    return bld.wps, { count = st.count, reverse = st.reverse, invalid = st.invalid, shortened = st.shortened, sideCover = st.sideCover }
end

-- position du tracteur pour chaque point (tx, tz) : outil décalé de offsetX vers la gauche du véhicule
function O.tractorPositions(wps, offsetX)
    local n = #wps
    for i, w in ipairs(wps) do
        if w.tractorSet then
            -- point de manœuvre : tracteur donné par le catalogue (outil supposé centré)
            w.tractorSet = nil
        elseif offsetX == 0 or n < 2 then
            w.tx, w.tz = w.x, w.z
        else
            local a, b
            local nxt = wps[i + 1]
            if nxt ~= nil and (nxt.reverse == true) == (w.reverse == true) or i == 1 then
                a, b = w, nxt
            else
                a, b = wps[i - 1], w
            end
            local dx, dz = b.x - a.x, b.z - a.z
            local L = math.sqrt(dx * dx + dz * dz)
            if L < 1e-6 then
                w.tx, w.tz = w.x, w.z
            else
                dx, dz = dx / L, dz / L
                if b.reverse == true then
                    dx, dz = -dx, -dz -- en recul le véhicule regarde à l'opposé du déplacement
                end
                -- gauche du véhicule (x vers l'est, z vers le sud) : (dz, -dx)
                w.tx, w.tz = w.x - offsetX * dz, w.z + offsetX * dx
            end
        end
    end
end

