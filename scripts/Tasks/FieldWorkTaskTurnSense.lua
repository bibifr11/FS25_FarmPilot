-- ============================================================================================================
-- FarmPilot : FieldWorkTaskTurnSense.lua
-- Capteurs pour les demi-tours de bout de rang (arracheuses d'abord) : bord de culture devant la coupe, trace de
-- chaque demi-tour (la place libre vient du radar, lu par la tâche). Table globale FieldWorkTaskTurnSense. 21/12/2026
--
-- - cropEdge : sondes en travers devant la coupe (culture debout ou non) : bords de la culture et décalage pour
--   mettre le bord de la coupe sur le bord du rang ;
-- - turnTraceStart / turnTraceEnd : une ligne de journal par demi-tour (temps, distance, recul, changements de sens,
--   rayon le plus serré mesuré, écart et cap de sortie).
-- Rien n'est conduit ici : la tâche (fil demi-tours) lit et décide.
--
-- Branché par : enveloppe posée au chargement sur FieldWorkTaskGame:drive (trace). Chargé par register.lua après
-- FieldWorkTaskRadar.lua. Lu par le fil demi-tours (cropEdge avant la baisse de l'outil à l'entrée du rang).
-- ============================================================================================================

FieldWorkTaskTurnSense = {}
local TS = FieldWorkTaskTurnSense
local GM = FieldWorkTaskGame
if GM == nil then
    return TS
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
TS.EDGE_STEP = 0.1      -- m entre deux sondes de culture
TS.EDGE_EXTRA = 3.0     -- m sondés au-delà de chaque bord de la coupe
TS.TRACE_MS = 200       -- ms entre deux points de la trace

local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min
local atan2 = math.atan2 or math.atan

local function safe(f, ...)
    if type(f) ~= "function" then
        return nil
    end
    local ok, a = pcall(f, ...)
    if ok then
        return a
    end
    return nil
end

local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log(fmt, ...)
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- C : bord de culture devant la coupe
-- ------------------------------------------------------------------------------------------------------------
-- (x, z) : milieu de la coupe, (hx, hz) : son cap, half : demi-largeur de travail, ahead : m devant la coupe.
-- Renvoie { ok (mesure valable : au moins un bord de culture à portée), cover (part de la coupe sur de la culture, 0-1), edges = { s (m, + gauche), into ("gauche"/"droite" :
-- côté où la culture commence) }, shift (m, + gauche : décalage qui met le bord de la coupe sur le bord de culture
-- le plus proche d'un bord de la coupe ; nil si aucun bord à portée) }, ou nil si la culture est illisible
function GM:cropEdge(x, z, hx, hz, half, ahead)
    local B = FPPlanBorder
    if B == nil or B.hasCrop == nil or half == nil then
        return nil
    end
    local cx, cz = x + hx * (ahead or 2), z + hz * (ahead or 2)
    local lx, lz = hz, -hx
    local step = TS.EDGE_STEP
    local from, to = -half - TS.EDGE_EXTRA, half + TS.EDGE_EXTRA
    local prev, edges, nIn, nCrop = nil, {}, 0, 0
    local s = from
    while s <= to + 1e-6 do
        local crop = B.hasCrop(cx + lx * s, cz + lz * s) == true
        if s >= -half and s <= half then
            nIn = nIn + 1
            if crop then
                nCrop = nCrop + 1
            end
        end
        if prev ~= nil and crop ~= prev then
            -- passage entre s - step et s : culture qui commence à gauche (+) ou à droite (-)
            edges[#edges + 1] = { s = s - step / 2, into = crop and "gauche" or "droite" }
        end
        prev = crop
        s = s + step
    end
    local shift, best = nil, nil
    for _, e in ipairs(edges) do
        -- bord de coupe qui doit se poser dessus : culture à gauche -> bord droit de la coupe (-half), et inversement
        local target = e.into == "gauche" and -half or half
        local d = e.s - target
        if best == nil or abs(d) < best then
            best, shift = abs(d), d
        end
    end
    return { ok = shift ~= nil, cover = nIn > 0 and nCrop / nIn or 0, edges = edges, shift = shift }
end

-- ------------------------------------------------------------------------------------------------------------
-- D : trace d'un demi-tour
-- ------------------------------------------------------------------------------------------------------------
function GM:turnTraceStart(label)
    local x, z, hx, hz = self:tractorPose()
    self.tsTrace = { label = tostring(label or "demi-tour"), t0 = g_time or 0, x = x, z = z, h = atan2(hx, hz), dist = 0, back = 0,
        flips = 0, dir = 0, rMin = nil, lx = x, lz = z, lh = atan2(hx, hz), at = g_time or 0, acc = 0, accH = 0 }
end

function GM:turnTraceTick()
    local t = self.tsTrace
    if t == nil then
        return
    end
    local now = g_time or 0
    if now - t.at < TS.TRACE_MS then
        return
    end
    t.at = now
    local x, z, hx, hz = self:tractorPose()
    local ds = sqrt((x - t.lx) ^ 2 + (z - t.lz) ^ 2)
    if ds < 0.05 then
        return
    end
    local fwd = ((x - t.lx) * hx + (z - t.lz) * hz) >= 0 and 1 or -1
    if t.dir ~= 0 and fwd ~= t.dir then
        t.flips = t.flips + 1
        t.acc, t.accH = 0, 0
    end
    t.dir = fwd
    t.dist = t.dist + ds
    if fwd < 0 then
        t.back = t.back + ds
    end
    local h = atan2(hx, hz)
    local dh = (h - t.lh + math.pi) % (2 * math.pi) - math.pi
    -- rayon mesuré sur au moins 2 m de trajet dans le même sens
    t.acc, t.accH = t.acc + ds, t.accH + dh
    if t.acc >= 2 then
        if abs(t.accH) > 1e-3 then
            local r = t.acc / abs(t.accH)
            if t.rMin == nil or r < t.rMin then
                t.rMin = r
            end
        end
        t.acc, t.accH = 0, 0
    end
    t.lx, t.lz, t.lh = x, z, h
end

-- result : texte (« fini », « refait », « bloqué »...) ; (ex, ez, ehx, ehz) facultatifs : ligne de sortie visée (point
-- et cap) ; cutX, cutZ : milieu de la coupe à la sortie (sinon le point de conduite)
function GM:turnTraceEnd(result, ex, ez, ehx, ehz, cutX, cutZ)
    local t = self.tsTrace
    if t == nil then
        return
    end
    self:turnTraceTick()
    self.tsTrace = nil
    local name = tostring(self.vehicle ~= nil and self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?")
    local x, z, hx, hz = self:tractorPose()
    local out = ""
    if ex ~= nil and ehx ~= nil then
        local px, pz = cutX or x, cutZ or z
        local lat = (px - ex) * ehz - (pz - ez) * ehx
        local cap = math.deg(atan2(hx * ehz - hz * ehx, hx * ehx + hz * ehz))
        out = string.format(", sortie : %.2f m %s de la ligne, cap à %.1f°", abs(lat), lat >= 0 and "à gauche" or "à droite", cap)
    end
    log("%s : %s %s en %.1f s, %.1f m roulés dont %.1f m en recul, %d changements de sens, rayon le plus serré %s%s",
        name, t.label, tostring(result or "fini"), ((g_time or 0) - t.t0) / 1000, t.dist, t.back, t.flips,
        t.rMin ~= nil and string.format("%.1f m", t.rMin) or "?", out)
end

local baseDrive = GM.drive
if baseDrive ~= nil then
    function GM:drive(dt, ...)
        if self.tsTrace ~= nil then
            local ok, err = pcall(self.turnTraceTick, self)
            if not ok and not self.tsErrLogged then
                self.tsErrLogged = true
                print(string.format("[FP-Capteur] trace de demi-tour : erreur (%s)", tostring(err)))
            end
        end
        return baseDrive(self, dt, ...)
    end
end

return TS
