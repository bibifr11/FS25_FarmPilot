-- ============================================================================================================
-- FarmPilot : TrafficYieldModuleOneOrder.lua
-- Complément de TrafficYieldModule.lua (croisement) : un seul ordre de passage par rencontre, et un filet de sécurité
-- quand les deux véhicules d'un plan restent arrêtés à s'attendre (24/11 17:31, embranchement route / chemin à double
-- sens : le plan disait « 7R se gare, 728 passe », le 7R n'atteignait pas sa place, le 728 attendait à sa ligne).
--
-- Règle :
-- - Celui qui doit se garer (YIELDER_APPROACH avec une place, ou PARKER_MOVE) et celui qui doit passer
--   (PRIORITY_APPROACH) sont tous deux arrêtés depuis BOTH_STOPPED_MS : trace de ce qui retient chacun, puis celui
--   qui devait se garer reste où il est (aucune marche arrière), il est compté garé, l'autre passe. Si l'autre ne
--   peut pas passer à côté, la surveillance de celui qui passe (TrafficYieldModulePassWatch.lua) prend la suite.
-- - Un portail qui s'ouvre devant celui qui se gare n'est pas un blocage.
--
-- Branché par : TrafficYieldModule:handle (watchBothStopped) ; lit getPasserStopReason (TrafficYieldModulePassWatch.lua),
-- ADIntersectionModule (état du carrefour, pour la trace).
-- ============================================================================================================

ADTrafficYieldModule.BOTH_STOPPED_MS = 10000 -- ms both stopped inside one plan before the one that had to pull over stays where it is

-- what the crossing (red points) says about this vehicle, for the trace
function ADTrafficYieldModule.describeCrossing(vehicle)
    local c = vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.intersection or nil
    if c == nil then
        return "carrefour : rien"
    end
    return string.format("carrefour : attente=%s recul=%s approche=%s engage=%s motif=%s", tostring(c.holding == true), tostring(c.retreat ~= nil),
        tostring(c.speed ~= nil), tostring(c.committed ~= nil), tostring(c.lastReason))
end

-- called every frame from handle while a plan runs (yielder side); returns true when the plan changed
function ADTrafficYieldModule:watchBothStopped(dt)
    local plan, partner = self.plan, self.partner
    local pulling = plan ~= nil and partner ~= nil and plan.parker == self.vehicle and not plan.parked and plan.parkSpot ~= nil
        and plan.sectionBackOff == nil and not plan.straightOn and not plan.waitBeforeSection
        and (self.state == ADTrafficYieldModule.STATE_YIELDER_APPROACH or self.state == ADTrafficYieldModule.STATE_PARKER_MOVE)
    if not pulling or ADTrafficYieldModule.getSpeedKmh(self.vehicle) >= 1 or ADTrafficYieldModule.getSpeedKmh(partner) >= 1 then
        self.bothStoppedMs = nil
        return false
    end
    if ADGates ~= nil and ADGates.getSpeedLimit ~= nil and ADGates.getSpeedLimit(self.vehicle.ad.drivePathModule) <= 0 then
        self.bothStoppedMs = nil
        return false
    end
    self.bothStoppedMs = (self.bothStoppedMs or 0) + dt
    if self.bothStoppedMs < ADTrafficYieldModule.BOTH_STOPPED_MS then
        return false
    end
    self.bothStoppedMs = nil
    local _, mine = self:getPasserStopReason()
    local partnerModule = partner.ad ~= nil and partner.ad.trafficYieldModule or nil
    local its = "?"
    if partnerModule ~= nil and partnerModule.getPasserStopReason ~= nil and partnerModule.partner == self.vehicle then
        local _, why = partnerModule:getPasserStopReason()
        its = tostring(why)
    end
    local myName, itsName = ADTrafficYieldModule.getName(self.vehicle), ADTrafficYieldModule.getName(partner)
    print(string.format("[AD-Croise] %s et %s arretes tous les deux depuis %d s : %s retenu par : %s (%s) ; %s retenu par : %s (%s)", myName, itsName,
        ADTrafficYieldModule.BOTH_STOPPED_MS / 1000, myName, tostring(mine), ADTrafficYieldModule.describeCrossing(self.vehicle),
        itsName, its, ADTrafficYieldModule.describeCrossing(partner)))
    print(string.format("[AD-Croise] %s: je n'atteins pas ma place, je reste ou je suis (aucune marche arriere), %s passe", myName, itsName))
    self:log("both stopped for %d s (%s / %s): I stay where I am, %s passes", ADTrafficYieldModule.BOTH_STOPPED_MS / 1000, tostring(mine), its, itsName)
    plan.parkSpot = nil
    plan.parked = true
    self.alignmentDone = true
    self:setState(ADTrafficYieldModule.STATE_PARKER_WAIT)
    return true
end
