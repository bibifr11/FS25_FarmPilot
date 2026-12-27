-- ============================================================================================================
-- FarmPilot : FieldWorkTaskPocketDraw.lua
-- Vidage de la trémie : trajet de la manœuvre en cours (dégagement de la place, poche, recul de côté) dessiné au sol,
-- comme un demi-tour. Table globale FieldWorkTaskPocketDraw.
-- - tout ce qui reste à rouler : étape en cours à partir de la machine, puis les suivantes ; marche avant dans la
--   couleur des manœuvres, marche arrière dans celle des reculs ;
-- - refait seulement quand l'étape change ou que la machine a avancé de REFRESH_MOVE m (FieldWorkTaskDraw) ;
-- - même interrupteur que le plan au sol.
-- Branché par FieldWorkTaskDraw.computed.
-- ============================================================================================================

FieldWorkTaskPocketDraw = {}
local W = FieldWorkTaskPocketDraw

local sqrt = math.sqrt

-- chemins restants : { { pts, reverse }, ... } ; le 1er est l'étape en cours (current) si elle roule
function W.paths(task)
    local pk = task.harvest.pocket
    local out, current = {}, false
    local C, pr = FieldWorkTaskPipeClear, pk.project
    local clear = pk.kind == "degage" and pr.trace ~= nil
    local u, v = 0, clear and pr.size.side * pr.size.n * pr.size.step or 0
    if clear and (pk.cutShort or pk.bandsDone) then
        local x, z = task.io:tractorPose()
        u, v = C.toTrace(pr.trace, x, z)
    end
    for i = pk.i, #pk.steps do
        local st = pk.steps[i]
        if st.op == "drive" then
            local running = i == pk.i and st.ref ~= nil
            local pts = st.pts
            if clear and st.to ~= nil then
                -- places d'après les bandes : tracées pour de bon seulement à leur tour
                local p, u1, v1 = C.endPath(pr.trace, pr.size, st, u, v)
                pts = running and st.pts or p
                u, v = u1 or u, v1 or v
            elseif clear and pk.cutShort and not running then
                pts = nil -- bandes laissées
            end
            if pts ~= nil and #pts >= 2 then
                out[#out + 1] = { pts = pts, reverse = st.reverse == true }
                current = current or running
            end
        end
    end
    return out, current
end

-- 1er point pas encore passé par la machine
local function firstAhead(pts, x, z)
    local best, k = math.huge, 1
    for i, p in ipairs(pts) do
        local d = sqrt((p.x - x) ^ 2 + (p.z - z) ^ 2)
        if d < best then
            best, k = d, i
        end
    end
    return math.min(k + 1, #pts)
end

-- morceaux à dessiner (comme FieldWorkTaskDraw.computed), gardés dans e.pocket ; nil : pas de manœuvre
function W.computed(e)
    local task, D = e.task, FieldWorkTaskDraw
    local pk = task.harvest ~= nil and task.harvest.pocket or nil
    if pk == nil or pk.steps == nil or pk.project == nil then
        e.pocket = nil
        return nil
    end
    local x, z = task.io:tractorPose()
    local c = e.pocket
    local rolling = pk.steps[pk.i] ~= nil and pk.steps[pk.i].ref ~= nil
    if c ~= nil and c.steps == pk.steps and c.i == pk.i and c.n == #pk.steps and c.rolling == rolling
        and sqrt((x - c.x) ^ 2 + (z - c.z) ^ 2) < D.REFRESH_MOVE then
        return c
    end
    local segs = {}
    local list, current = W.paths(task)
    for n, p in ipairs(list) do
        local pts = {}
        local from = 1
        if n == 1 and current then
            from = firstAhead(p.pts, x, z)
            pts[1] = { x = x, z = z, rev = p.reverse }
        end
        for i = from, #p.pts do
            pts[#pts + 1] = { x = p.pts[i].x, z = p.pts[i].z, rev = p.reverse }
        end
        if #pts >= 2 then
            D.addPolyline(segs, pts, nil)
        end
    end
    for _, g in ipairs(segs) do
        g.ay = D.groundY(g.ax, g.az)
        g.by = D.groundY(g.bx, g.bz)
    end
    if (c == nil or c.steps ~= pk.steps) and FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log("%s : manœuvre de vidage dessinée au sol : %d trajets, %d morceaux", task:name(), #list, #segs)
    end
    e.pocket = { steps = pk.steps, i = pk.i, n = #pk.steps, rolling = rolling, x = x, z = z, segs = segs }
    return e.pocket
end

return W
