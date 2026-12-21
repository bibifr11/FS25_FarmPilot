-- ============================================================================================================
-- FarmPilot : WaitForCallTaskPassSignal.lua
-- [FP-DEBUT benne-signal-angle]
-- Benne qui attend l'appel (WaitForCallTask) et gêne la machine de récolte en bout de ligne / à un angle de fourrière.
-- Signal posé par la machine (section arracheuse, pas ici) :
--   harvester.ad.fpAngleSignal = {kind = "bout" | "angle", idx, x, z (point de manœuvre), since (task.io:now()), why, lastIdx, task,
--                                 pts = {{x =, z =}, ...} (passage que la machine va prendre), half = demi-largeur m}
--   posé à 30 m du repère, remis à nil par la machine quand c'est passé ; sinon oublié après SIGNAL_TTL ms.
-- Règle :
--   - benne en attente (garée, en route vers sa place ou en calcul) dont l'emprise touche la bande du signal :
--     elle s'arrête, quitte sa place et en cherche une autre plus loin (recherche habituelle, ADFieldPark) ;
--   - aucune place dans la bande du signal n'est prise ni gardée (isSpotAllowed, isGoodWaitingPlace) ;
--   - une fois par signal (since) ; benne appelée (EmptyHarvesterTask) : pas concernée.
-- Logs : lignes [AD-File] (section bennes).
-- ============================================================================================================

WaitForCallTask.SIGNAL_TTL = 60000      -- ms
WaitForCallTask.SIGNAL_CHECK_MS = 500   -- ms entre deux lectures du signal
WaitForCallTask.SIGNAL_MARGIN = 1.0     -- m en plus autour de la bande

local function vname(v)
    return tostring(v ~= nil and v.getName ~= nil and v:getName() or "?")
end

-- signal actif de la machine, ou nil
function ADFieldPark.passSignalOf(harvester)
    local s = harvester ~= nil and harvester.ad ~= nil and harvester.ad.fpAngleSignal or nil
    if s == nil or type(s.pts) ~= "table" or #s.pts == 0 then
        return nil
    end
    -- since vient de l'horloge de la machine (task.io:now()) : l'âge du signal est compté ici, sur g_time, depuis la
    -- première lecture de ce since
    local now = g_time or 0
    if s.fpSeenSince ~= s.since then
        s.fpSeenSince, s.fpSeenAt = s.since, now
    end
    if now - (s.fpSeenAt or now) > WaitForCallTask.SIGNAL_TTL then
        return nil
    end
    return s
end

local function distToPolyline(points, x, z)
    local best = math.huge
    if #points == 1 then
        local p = points[1]
        return math.sqrt((x - p.x) ^ 2 + (z - p.z) ^ 2)
    end
    for i = 1, #points - 1 do
        local a, b = points[i], points[i + 1]
        local vx, vz = b.x - a.x, b.z - a.z
        local l2 = vx * vx + vz * vz
        local t = l2 > 0 and math.max(0, math.min(1, ((x - a.x) * vx + (z - a.z) * vz) / l2)) or 0
        local px, pz = a.x + vx * t, a.z + vz * t
        local d = math.sqrt((x - px) ^ 2 + (z - pz) ^ 2)
        if d < best then
            best = d
        end
    end
    return best
end

-- emprise (centre cx, cz ; demi-largeur halfW, demi-longueur halfL, sens inconnu : cercle qui la contient) dans la bande
function ADFieldPark.inPassSignal(harvester, cx, cz, halfW, halfL)
    local s = ADFieldPark.passSignalOf(harvester)
    if s == nil then
        return false, nil
    end
    local reach = (s.half or 2) + math.sqrt((halfW or 1.5) ^ 2 + (halfL or 6) ^ 2) + WaitForCallTask.SIGNAL_MARGIN
    return distToPolyline(s.pts, cx, cz) < reach, s
end

local baseAllowed = ADFieldPark.isSpotAllowed
function ADFieldPark.isSpotAllowed(search, cx, cz, dx, dz, queued)
    if search ~= nil and ADFieldPark.inPassSignal(search.harvester, cx, cz, search.halfW, search.halfL) then
        ADFieldPark.reject = "in the harvester's pass (signal)"
        search.stats = search.stats or {}
        search.stats["harvester pass signal"] = (search.stats["harvester pass signal"] or 0) + 1
        return false
    end
    return baseAllowed(search, cx, cz, dx, dz, queued)
end

local function trainSize(vehicle)
    local halfW = ADTrafficYieldModule.getWidth ~= nil and ADTrafficYieldModule.getWidth(vehicle) / 2 + 0.5 or 2
    local length = ADTrafficYieldModule.getLength ~= nil and ADTrafficYieldModule.getLength(vehicle) or 14
    return halfW, length / 2 + 0.5
end

local baseGood = ADFieldPark.isGoodWaitingPlace
function ADFieldPark.isGoodWaitingPlace(vehicle)
    local x, _, z = ADTrafficYieldModule.getPosition(vehicle)
    local harvester = ADFieldPark.findHarvester(vehicle, x, z)
    local halfW, halfL = trainSize(vehicle)
    if ADFieldPark.inPassSignal(harvester, x, z, halfW, halfL) then
        return false, "in the harvester's pass (signal)"
    end
    return baseGood(vehicle)
end

-- benne en attente dans la bande du signal : arrêt et nouvelle place plus loin
function WaitForCallTask:checkPassSignal(dt)
    local now = g_time or 0
    if self.fpSignalCheckAt ~= nil and now < self.fpSignalCheckAt then
        return false
    end
    self.fpSignalCheckAt = now + WaitForCallTask.SIGNAL_CHECK_MS
    if self.state ~= WaitForCallTask.STATE_WAITING and self.state ~= WaitForCallTask.STATE_DRIVING
        and self.state ~= WaitForCallTask.STATE_PATHPLANNING then
        return false
    end
    local x, _, z = ADTrafficYieldModule.getPosition(self.vehicle)
    local harvester = ADFieldPark.findHarvester(self.vehicle, x, z)
    local halfW, halfL = trainSize(self.vehicle)
    local inside, s = ADFieldPark.inPassSignal(harvester, x, z, halfW, halfL)
    if not inside or s == nil or self.fpSignalSince == s.since then
        return false
    end
    self.fpSignalSince = s.since
    print(string.format("[AD-File] %s: signal %s de %s (point %s) : je suis dans son passage (%.0f,%.0f), je m'arrete et me gare plus loin",
        vname(self.vehicle), tostring(s.kind or "angle"), vname(harvester), tostring(s.idx), x, z))
    if self.vehicle.ad.specialDrivingModule ~= nil then
        self.vehicle.ad.specialDrivingModule:stopVehicle()
    end
    ADFieldPark.setParked(self.vehicle, nil)
    self.parkedSpot = nil
    self.state = WaitForCallTask.STATE_CHECK
    if self.checkTimer ~= nil then
        self.checkTimer:timer(false)
    end
    return true
end

local baseUpdateFieldPark = WaitForCallTask.updateFieldPark
function WaitForCallTask:updateFieldPark(dt)
    self:checkPassSignal(dt)
    return baseUpdateFieldPark(self, dt)
end
-- [FP-FIN benne-signal-angle]
