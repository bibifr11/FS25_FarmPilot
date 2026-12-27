-- [morceau] Rows : rangs du champ et rangs de vigne. Suite de FieldPlanOrder.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanOrder -- [morceau]
local O, plog, G = fpp.O, fpp.plog, fpp.G -- [morceau]

-- (04/12) vigne : passe détachée (elle ne commence pas au bout où la précédente finit : couloir qui ne va pas
-- jusqu'au bout, allée entre deux blocs de rangs). Prise dans le bon sens si son autre bout y est ; sinon le
-- tracteur remonte, outil levé, par le couloir de la passe précédente (demi-tour dans ce même couloir au bout où
-- elle finit), sinon par celui d'avant, et attaque la passe par le bout où il arrive. Jamais hors du champ.
-- Prétailleuse (rang d'un seul côté) : rien (le sens de la passe compte).
O.VIA_TRIES = 6       -- (05/12) vigne : couloirs déjà faits essayés pour remonter outil levé
O.VINE_DETACH = 15
function O.vineDetached(bld, list, radius)
    local job = bld.job
    if job == nil or job.vine == nil or job.vine.side ~= nil or #list < 2 then
        return list
    end
    local h = G().heading(list[1].a, list[1].b)
    local ux, uz = math.cos(h), math.sin(h)
    local function al(p)
        return p.x * ux + p.z * uz
    end
    local X = math.max(O.VINE_DETACH, 3 * (radius or 0))
    local function flip(t)
        local c = {}
        for k, v in pairs(t) do
            c[k] = v
        end
        c.a, c.b = t.b, t.a
        return c
    end
    local out = {}
    for i, t in ipairs(list) do
        local r = t
        if i >= 2 then
            local E = out[i - 1].b
            if math.abs(al(t.a) - al(E)) > X then
                if math.abs(al(t.b) - al(E)) <= X then
                    r = flip(t)
                else
                    local far = out[i - 1].a
                    if math.abs(al(t.b) - al(far)) < math.abs(al(t.a) - al(far)) then
                        r = flip(t)
                    else
                        r = flip(flip(t))
                    end
                    r.via = true
                end
            end
        end
        out[i] = r
    end
    return out
end

-- (04/12) vigne : remontée par un couloir déjà fait (O.vineDetached) ; renvoie comme O.maneuver, nil si aucun
-- couloir ne permet un demi-tour valide
function O.vineVia(bld, list, i, h0, t, h1)
    local E = bld:last()
    local lanes = {}
    local P = list[i - 1]
    lanes[#lanes + 1] = { entry = P.b, exit = P.a }
    -- (05/12, vigne 249 : aucun des deux derniers couloirs ne permettait de remonter) puis tous les couloirs déjà faits,
    -- du plus proche au plus loin (au plus VIA_TRIES), entrée par leur bout le plus proche
    local done = {}
    for k = i - 2, 1, -1 do
        local Q = list[k]
        local mid = { x = (Q.a.x + Q.b.x) / 2, z = (Q.a.z + Q.b.z) / 2 }
        local hq = G().heading(Q.a, Q.b)
        local side = math.abs((E.x - mid.x) * -math.sin(hq) + (E.z - mid.z) * math.cos(hq))
        done[#done + 1] = { Q = Q, d = side }
    end
    table.sort(done, function(x, y) return x.d < y.d end)
    -- (05/12) couloir où l'on est déjà (à moins d'un demi-écart, celui qu'on vient de finir, essayé en premier) : pas
    -- d'essai en double, 4 à 5 s pour rien
    local sp = bld.job.vine.spacing or 3
    local near = {}
    for _, q in ipairs(done) do
        if q.d >= 0.5 * sp then
            near[#near + 1] = q
        end
    end
    done = near
    for k = 1, math.min(#done, O.VIA_TRIES) do
        local Q = done[k].Q
        if G().dist(Q.a, E) <= G().dist(Q.b, E) then
            lanes[#lanes + 1] = { entry = Q.a, exit = Q.b }
        else
            lanes[#lanes + 1] = { entry = Q.b, exit = Q.a }
        end
    end
    for k, L in ipairs(lanes) do
        local hv = G().heading(L.entry, L.exit)
        -- (05/12) entrée au point même où l'on est (couloir qu'on vient de finir, pris à l'envers) : demi-tour impossible,
        -- essai inutile et cher
        local c = nil
        if G().dist(L.entry, E) >= 1.0 then
            c = O.callCatalog(bld, E, h0, L.entry, hv, false)
        end
        if c ~= nil and c.valid ~= false then
            plog("vigne : passe %d détachée : remontée outil levé par le couloir %s (%.0f, %.0f) -> (%.0f, %.0f)", i,
                k == 1 and "de la passe précédente" or "déjà fait", L.entry.x, L.entry.z, L.exit.x, L.exit.z)
            local s1 = O.maneuver(bld, E, h0, L.entry, hv, L.exit)
            bld:point(s1.x, s1.z, "link", nil)
            bld:lineTo(L.exit.x, L.exit.z, "link", nil)
            return O.maneuver(bld, bld:last(), hv, t.a, h1, t.b)
        end
    end
    plog("vigne : passe %d détachée : aucun demi-tour vers un couloir déjà fait, manœuvre directe", i)
    return nil
end

-- (05/12, vigne 249, Fendt 207 V + Mercury : demi-tour au bout côté muret impossible au rayon réel) vigne : demi-tour
-- vers la passe prévue invalide = passe plus loin de VINE_JUMPS couloirs dans l'ordre (3, puis 4, puis 5), parmi les
-- passes pas encore faites dans le même sens ; la première dont le demi-tour est valide prend la place de la passe
-- prévue (échange dans la liste). Rend le rang de la passe prise, nil si rien n'est changé
O.VINE_JUMPS = { 3, 4, 5 }
O.VINE_END_SAME = 10 -- m : écart le long des rangs au plus entre fin de passe et début de la suivante (même bout)
function O.vineEscalate(bld, list, i, h0)
    local job = bld.job
    if job == nil or job.vine == nil or job.vine.side ~= nil or i < 2 or i >= #list then
        return nil
    end
    local t, prev = list[i], list[i - 1]
    local E = bld:last()
    local h1 = G().heading(t.a, t.b)
    -- seulement un demi-tour de bout de rang (début de la passe au même bout que la fin de la précédente) : une liaison
    -- longue (autre groupe de couloirs) coûte trop cher à essayer et a sa propre remontée (vineVia)
    if math.abs((t.a.x - E.x) * math.cos(h0) + (t.a.z - E.z) * math.sin(h0)) > O.VINE_END_SAME then
        return nil
    end
    local c = O.callCatalog(bld, E, h0, t.a, h1, false)
    if c == nil or c.valid ~= false then
        return nil
    end
    local sp = job.vine.spacing or 3
    local nx, nz = -math.sin(h0), math.cos(h0)
    local function lanesFrom(Q)
        local mx, mz = (Q.a.x + Q.b.x) / 2, (Q.a.z + Q.b.z) / 2
        return math.floor(math.abs((mx - E.x) * nx + (mz - E.z) * nz) / sp + 0.5)
    end
    local cand = {}
    for j = i + 1, #list do
        local Q = list[j]
        if not Q.via and math.cos(G().heading(Q.a, Q.b) - h1) > 0.9 then
            cand[#cand + 1] = { j = j, n = lanesFrom(Q) }
        end
    end
    for _, want in ipairs(O.VINE_JUMPS) do
        for _, q in ipairs(cand) do
            if q.n == want then
                local Q = list[q.j]
                local cq = O.callCatalog(bld, E, h0, Q.a, G().heading(Q.a, Q.b), false)
                if cq ~= nil and cq.valid ~= false then
                    plog("vigne : passe %d : demi-tour vers la passe prévue invalide (%s) : passe à %d couloirs prise à sa place",
                        i, tostring(c.reason), want)
                    list[i], list[q.j] = Q, t
                    return q.j
                end
            end
        end
    end
    plog("vigne : passe %d : demi-tour invalide (%s), aucune passe à 3, 4 ou 5 couloirs ne passe", i, tostring(c.reason))
    return nil, true
end

-- choix de vigne gardés pendant tout le calcul étalé (FPPlan.rp), sinon pour ce calcul seul
function O.vineDecisions(bld)
    local rp = FPPlan ~= nil and FPPlan.rp or nil
    local box = rp or bld
    box.vineDec = box.vineDec or {}
    return box.vineDec
end

-- remet un choix sur la liste des passes : swap = échange avec la passe j ; flip = passe i et suivantes retournées
function O.vineApply(list, i, d, bld, radius)
    if d == nil or list[i].otherEnd then
        return
    end
    if d.swap ~= nil and list[d.swap] ~= nil then
        list[i], list[d.swap] = list[d.swap], list[i]
    elseif d.flip then
        -- passe i retournée ; les suivantes remises dans le bon sens depuis sa nouvelle fin (O.vineDetached : sens et
        -- remontées recalculés, un autre groupe de couloirs n'est pas retourné pour rien)
        local tail = { O.vineFlip(list[i]) }
        tail[1].otherEnd = true
        for k = i + 1, #list do
            local c = O.vineFlip(O.vineFlip(list[k]))
            c.via = nil
            tail[#tail + 1] = c
        end
        tail = O.vineDetached(bld, tail, radius)
        for k = i, #list do
            list[k] = tail[k - i + 1]
        end
    end
end

-- passe prise dans l'autre sens (copie)
function O.vineFlip(t)
    local c = {}
    for k, v in pairs(t) do
        c[k] = v
    end
    c.a, c.b = t.b, t.a
    return c
end

-- passes d'un ensemble de blocs dans l'ordre donné ;
-- islands (récolte) : chaque tour d'îlot est fait au bout du premier rang qui arrive sur lui (on y arrive en récoltant)
function O.rows(bld, frame, order, radius, viaRing, islands, width)
    local rowNo = 0
    local pending = islands or {}
    local done = {}
    local afterIsland = false
    local chain = nil
    for bi, item in ipairs(order) do
        local list = O.vineDetached(bld, O.traverse(frame, item.block, item.entry), radius)
        local dec = O.vineDecisions(bld)
        for i = 1, #list do
            -- (05/12) vigne : choix déjà faits pour cette passe (échange, autre bout) remis avant le morceau gardé : le calcul
            -- étalé rejoue les morceaux finis sans les refaire, la liste doit rester la même d'un pas à l'autre
            O.vineApply(list, i, dec[bi .. "|" .. i], bld, radius)
            local t = list[i]
            local function oneRow()
                local doneK = nil
                local start, lowered = t.a, false
                local blockTurn = nil
                if i == 1 and not afterIsland then
                    blockTurn = O.blockJoin(bld, t)
                end
                if blockTurn ~= nil then
                    start, lowered = blockTurn.start, blockTurn.early
                elseif i == 1 or afterIsland then
                    O.link(bld, t.a, (i == 1) and viaRing or nil, "link")
                    afterIsland = false
                else
                    -- manœuvre de bout de rang : de la fin de la passe précédente au début de celle-ci
                    local prev = list[i - 1]
                    local h0 = G().heading(prev.a, prev.b)
                    local early, viaStart = nil, nil
                    -- (05/12) vigne sans demi-tour dans le plan : pas d'essai de demi-tour, l'ordre des passes reste celui demandé
                    if not t.via and not t.otherEnd and O.VINE_PLAN_TURNS then
                        local k, stuck = O.vineEscalate(bld, list, i, h0)
                        if k ~= nil then
                            dec[bi .. "|" .. i] = { swap = k }
                            t = list[i]
                        elseif stuck then
                            -- (05/12, vigne 249, coin du muret) aucun demi-tour d'un côté : passe prise par l'autre bout de la
                            -- vigne, remontée outil levé par un couloir déjà fait ; les passes suivantes retournées (sens gardé)
                            local tf = O.vineFlip(t)
                            local vs, ve = O.vineVia(bld, list, i, h0, tf, G().heading(tf.a, tf.b))
                            if vs ~= nil then
                                O.vineApply(list, i, { flip = true }, bld, radius)
                                dec[bi .. "|" .. i] = { flip = true }
                                t = list[i]
                                viaStart, early = vs, ve
                                plog("vigne : passe %d prise par l'autre bout de la vigne", i)
                            end
                        end
                    end
                    local h1 = G().heading(t.a, t.b)
                    if viaStart == nil and (t.via or t.otherEnd) then
                        viaStart, early = O.vineVia(bld, list, i, h0, t, h1)
                    end
                    if viaStart ~= nil then
                        start = viaStart
                    else
                        start, early = O.maneuver(bld, bld:last(), h0, t.a, h1, t.b)
                    end
                    lowered = early
                end
                bld.pass = bld.pass + 1
                rowNo = rowNo + 1
                bld:point(start.x, start.z, "row", { lower = not lowered, block = bi })
                bld.rowStartIndex = #bld.wps
                bld:lineTo(t.b.x, t.b.z, "row", { block = bi })
                bld:last().raise = true
                for k, isl in ipairs(pending) do
                    if not done[k] then
                        local _, _, q, d = G().project(isl.path, t.b.x, t.b.z)
                        if d <= width + 1 then
                            doneK = k
                            O.link(bld, q, nil, "link")
                            O.ring(bld, isl.path, q, 0, isl.index, false)
                            bld:last().raise = true
                            afterIsland = true
                            break
                        end
                    end
                end
                return rowNo, afterIsland, doneK
            end
            -- (calcul étalé sans coroutine) une ligne et sa manœuvre = un morceau gardé (O.region)
            local doneK
            rowNo, afterIsland, doneK = O.region(bld, string.format("row|%d|%d", bi, i), oneRow)
            if doneK ~= nil then
                done[doneK] = true
            end
            chain = O.regionChain(bld, chain)
        end
    end
    -- îlot qu'aucun rang n'a touché : fait à la fin
    local rest = {}
    for k, isl in ipairs(pending) do
        if not done[k] then
            rest[#rest + 1] = isl
        end
    end
    return rowNo, rest
end
