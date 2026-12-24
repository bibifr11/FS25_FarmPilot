-- ============================================================================================================
-- FarmPilot : MachineSense.lua
-- Capteurs de la machine elle-même, pour toutes les machines au champ. Table globale FPMachineSense. 23/12/2026
--
-- - rayon de braquage réel : roues braquées à fond et immobiles, longueur roulée divisée par l'angle tourné, mesuré
--   par tranches de TURN_DIST m, en avant et en recul ; gardé sur le véhicule (médiane des TURN_KEEP dernières
--   mesures) ; une ligne au journal à la première mesure puis quand elle change de TURN_LOG m ;
-- - tant qu'aucun virage roues à fond n'a été roulé : rayon estimé d'après l'empattement réel, mesuré de la même
--   façon dans un virage moins serré (roues à TURN_PART au moins, immobiles).
-- Rien n'est conduit ici : les autres parties lisent FPMachineSense.turnRadius(vehicle, recul).
--
-- Branché par : enveloppe posée au chargement sur FieldWorkTaskGame:drive. Chargé par register.lua après
-- FieldWorkTaskTurnSense.lua.
-- ============================================================================================================

FPMachineSense = {}
local M = FPMachineSense
local GM = FieldWorkTaskGame
if GM == nil then
    return M
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
M.ON = true
M.TURN_MS = 100             -- ms entre deux lectures
M.TURN_FULL = 0.95          -- part du braquage demandé comptée « à fond »
M.TURN_STILL = math.rad(0.5) -- rad : roues comptées immobiles entre deux lectures (ou même écart du temps de braquage)
M.TURN_KMH = 0.3            -- km/h au moins pour compter
M.TURN_DIST = 3             -- m roulés roues à fond pour une mesure
M.TURN_KEEP = 5             -- mesures gardées par sens (médiane)
M.TURN_LOG = 0.2            -- m : nouvelle ligne au journal quand la médiane change d'autant
M.TURN_MAX = 60             -- m : rayon au-delà = pas une mesure (ligne presque droite)
M.TURN_PART = math.rad(8)   -- rad : angle des roues au moins pour mesurer dans un virage qui n'est pas à fond

local sqrt, abs, max, min = math.sqrt, math.abs, math.max, math.min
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

-- ligne de mesure : journal du plan, 2e étiquette « Capteur » (section « capteurs » des logs de test)
local function log(fmt, ...)
    if FieldWorkTask ~= nil and FieldWorkTask.log ~= nil then
        FieldWorkTask.log("[Capteur] " .. fmt, ...)
    end
end
M.log = log

local function nameOf(v)
    return tostring(type(v) == "table" and v.getName ~= nil and safe(v.getName, v) or "?")
end

-- mesures gardées sur le véhicule (elles suivent la machine d'une tâche à l'autre)
local function store(v)
    if type(v) ~= "table" then
        return nil
    end
    if v.fpSense == nil then
        v.fpSense = {}
    end
    return v.fpSense
end
M.store = store

local function median(list)
    local n = #list
    if n == 0 then
        return nil
    end
    local s = {}
    for i = 1, n do
        s[i] = list[i]
    end
    table.sort(s)
    if n % 2 == 1 then
        return s[(n + 1) / 2]
    end
    return (s[n / 2] + s[n / 2 + 1]) / 2
end

-- ------------------------------------------------------------------------------------------------------------
-- Rayon de braquage réel
-- ------------------------------------------------------------------------------------------------------------
-- rayon réel (m), roues à fond : en avant, ou en recul (reverse vrai). Renvoie rayon (médiane), nombre de mesures,
-- angle des roues (degrés), estimé (true : pas encore de virage roues à fond, rayon tiré de l'empattement réel
-- mesuré dans un virage moins serré) ; nil tant que rien n'est mesuré
function M.turnRadius(vehicle, reverse)
    local st = type(vehicle) == "table" and vehicle.fpSense or nil
    local t = st ~= nil and st.turn ~= nil and st.turn[reverse and "rev" or "fwd"] or nil
    if t == nil then
        return nil
    end
    if t.r ~= nil then
        return t.r, #t.list, t.deg, false
    end
    if t.w ~= nil and t.maxDeg ~= nil and t.maxDeg > 1 then
        return t.w / math.tan(math.rad(min(t.maxDeg, 80))), #t.wlist, t.maxDeg, true
    end
    return nil
end

-- empattement réel (m) : celui qui donne la courbe vraiment roulée pour l'angle des roues lu ; nil si pas mesuré
function M.wheelBaseReal(vehicle, reverse)
    local st = type(vehicle) == "table" and vehicle.fpSense or nil
    local t = st ~= nil and st.turn ~= nil and st.turn[reverse and "rev" or "fwd"] or nil
    if t == nil or t.w == nil then
        return nil
    end
    return t.w, #t.wlist
end

local function sideOf(io, forward)
    local st = store(io.vehicle)
    if st == nil then
        return nil
    end
    st.turn = st.turn or {}
    local key = forward and "fwd" or "rev"
    local t = st.turn[key]
    if t == nil then
        t = { list = {}, wlist = {} }
        st.turn[key] = t
    end
    return t
end

local function push(list, v, keep)
    list[#list + 1] = v
    while #list > keep do
        table.remove(list, 1)
    end
    return median(list)
end

-- une mesure de plus, roues à fond
function M.noteRadius(io, r, forward, real, dist)
    local t = sideOf(io, forward)
    if t == nil or r == nil or r <= 0 or r > M.TURN_MAX then
        return
    end
    t.r = push(t.list, r, M.TURN_KEEP)
    t.deg = real ~= nil and math.deg(real) or nil
    t.at = g_time or 0
    if t.logged == nil or abs(t.r - t.logged) >= M.TURN_LOG then
        t.logged = t.r
        local sheet = io.opts ~= nil and io.opts.profile ~= nil and tonumber(io.opts.profile.turnRadius) or nil
        log("%s : rayon de braquage réel en %s : %.1f m roues à fond (%s), %d mesure(s), dernière sur %.1f m ; fiche %s",
            nameOf(io.vehicle), forward and "avant" or "recul", t.r, t.deg ~= nil and string.format("%.0f°", t.deg) or "angle illisible",
            #t.list, dist or 0, sheet ~= nil and string.format("%.1f m", sheet) or "?")
    end
end

-- une mesure de plus dans un virage moins serré : empattement réel, d'où le rayon roues à fond estimé
function M.noteWheelBase(io, r, forward, real, dist)
    local t = sideOf(io, forward)
    if t == nil or r == nil or r <= 0 or r > M.TURN_MAX or real == nil then
        return
    end
    local w = r * math.tan(real)
    if w < 0.5 or w > 15 then
        return
    end
    t.w = push(t.wlist, w, M.TURN_KEEP)
    local mx = io.maxSteer ~= nil and safe(io.maxSteer, io) or nil
    t.maxDeg = type(mx) == "number" and math.deg(mx) or t.maxDeg
    if t.r == nil and t.maxDeg ~= nil and (t.wLogged == nil or abs(t.w - t.wLogged) >= M.TURN_LOG) then
        t.wLogged = t.w
        local W = io.wheelBase ~= nil and safe(io.wheelBase, io) or nil
        local sheet = io.opts ~= nil and io.opts.profile ~= nil and tonumber(io.opts.profile.turnRadius) or nil
        log("%s : rayon de braquage estimé en %s : %.1f m roues à fond (%.0f°), d'après un virage à %.0f° de %.1f m de rayon sur %.1f m (empattement réel %.1f m, lu %s) ; fiche %s",
            nameOf(io.vehicle), forward and "avant" or "recul", t.w / math.tan(math.rad(min(t.maxDeg, 80))), t.maxDeg, math.deg(real), r, dist or 0,
            t.w, type(W) == "number" and string.format("%.1f m", W) or "?", sheet ~= nil and string.format("%.1f m", sheet) or "?")
    end
end

-- à chaque image de conduite : frac = braquage demandé (-1 à 1), forward = marche avant
function GM:turnRadiusTick(frac, forward)
    local now = g_time or 0
    local t = self.msTurn
    if t == nil then
        t = { at = -1e9 }
        self.msTurn = t
    end
    if now - t.at < M.TURN_MS then
        return
    end
    t.at = now
    local x, z, hx, hz = self:tractorPose()
    local real, left = nil, nil
    if self.wheelSteer ~= nil then
        real, left = self:wheelSteer()
    end
    -- machine articulée (roues sans angle lisible) : le temps de braquage du jeu sert de repère d'immobilité
    local sig = real
    if sig == nil then
        sig = tonumber(self.vehicle.rotatedTime)
        left = (sig or 0) > 0
    end
    local h = atan2(hx, hz)
    local kmh = abs(self.speed ~= nil and self:speed() or 0)
    local still = sig ~= nil and t.sig ~= nil and abs(sig - t.sig) <= M.TURN_STILL
    forward = forward == true
    local full = abs(frac or 0) >= M.TURN_FULL
    local part = real ~= nil and real >= M.TURN_PART
    if still and (full or part) and kmh > M.TURN_KMH and t.x ~= nil and t.fwd == forward and t.left == left then
        t.d = (t.d or 0) + sqrt((x - t.x) ^ 2 + (z - t.z) ^ 2)
        t.h = (t.h or 0) + ((h - t.hd + math.pi) % (2 * math.pi) - math.pi)
        t.allFull = (t.allFull ~= false) and full
        if t.d >= M.TURN_DIST then
            if abs(t.h) > 0.01 then
                if t.allFull then
                    M.noteRadius(self, t.d / abs(t.h), forward, real, t.d)
                elseif part then
                    M.noteWheelBase(self, t.d / abs(t.h), forward, real, t.d)
                end
            end
            t.d, t.h, t.allFull = 0, 0, nil
        end
    else
        t.d, t.h, t.allFull = 0, 0, nil
    end
    t.x, t.z, t.hd, t.sig, t.fwd, t.left = x, z, h, sig, forward, left
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement : à chaque image de conduite au champ
-- ------------------------------------------------------------------------------------------------------------
local baseDrive = GM.drive
if baseDrive ~= nil then
    function GM:drive(dt, frac, kmh, forward, ...)
        if M.ON then
            local ok, err = pcall(self.turnRadiusTick, self, frac, forward)
            if not ok and not self.msErrLogged then
                self.msErrLogged = true
                print(string.format("[FP-Capteur] capteurs de la machine : erreur (%s)", tostring(err)))
            end
        end
        return baseDrive(self, dt, frac, kmh, forward, ...)
    end
end

return M
