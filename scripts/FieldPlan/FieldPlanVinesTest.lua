-- [morceau] Test : position par rapport aux rangs et surface couverte. Suite de FieldPlanVines.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldPlanVines -- [morceau]
local V = fpp.V -- [morceau]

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

-- true si (x, z) est dans un couloir : entre deux rangs voisins et entre leurs bouts (pas dans la fourrière)
function V.inCouloir(test, x, z)
    local sets = test ~= nil and V.laneSets[test] or nil
    if sets == nil then
        return false
    end
    local f, rows = sets[1].f, sets[1].rows
    local u, v = FPPlanRows.toUV(f, x, z)
    for k = 1, #rows - 1 do
        local a, b = rows[k], rows[k + 1]
        if b.v - a.v <= V.MAX_SPACING and v > a.v and v < b.v then
            return u >= math.max(a.u1, b.u1) and u <= math.min(a.u2, b.u2)
        end
    end
    return false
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
