-- ============================================================================================================
-- FarmPilot : CatchCombinePipeTaskBandFirst.lua
-- Complément de CatchCombinePipeTask : vers l'arrière de l'ensileuse, le trajet par la bande coupée avant la grille.
--
-- 24/11 18:18 (champ 27, 728 Vario à l'entrée du champ, « Calcule le trajet vers l'ensileuse » sans fin) : le flot
-- des bandes donnait un trajet de 78 m en 2,8 s, mais il n'était pris qu'après toutes les tailles de cases
-- (8 m, 5,3 m, 4 m, 2 m, 1 m, 0,5 m), chacune bien plus lente que la précédente.
--
-- Règle :
-- - Pendant le calcul (STATE_PATHPLANNING, pas en calcul d'avance), cible derrière l'ensileuse (goingBehind) : dès
--   que le flot des bandes est fini, le trajet tracé dans la bande est pris et la benne part ; une fois par flot.
-- - Pas de trajet par la bande, ou trajet de moins de BAND_FIRST_MIN m : la grille continue comme avant.
-- - Même ordre que le suivi de l'ensileuse (DriveToVehicleTaskFollow.lua).
--
-- Branché par : CatchCombinePipeTask:update (tryBandFirst, dans STATE_PATHPLANNING) ; lit PathFinderModuleBand.lua
-- (getBandPath).
-- ============================================================================================================

CatchCombinePipeTask.BAND_FIRST_MIN = 15 -- m : shorter, the grid and its rules for short routes decide

-- true = the band path is taken, the task drives
function CatchCombinePipeTask:tryBandFirst()
    local pfm = self.vehicle.ad.pathFinderModule
    if self.preplanning or pfm == nil or pfm.getBandPath == nil or not pfm.goingBehind then
        return false
    end
    local flood = pfm.bandFlood
    if flood == nil or not flood.done or self.bandFirstFlood == flood then
        return false
    end
    self.bandFirstFlood = flood
    local name = tostring(self.vehicle.getFullName ~= nil and self.vehicle:getFullName() or "?")
    local path, why = pfm:getBandPath()
    local length = 0
    if path ~= nil then
        for i = 2, #path do
            length = length + MathUtil.vector2Length(path[i].x - path[i - 1].x, path[i].z - path[i - 1].z)
        end
    end
    if path == nil or #path < 2 or length < CatchCombinePipeTask.BAND_FIRST_MIN then
        print(string.format("[AD-Fin] %s: pas de trajet par la bande coupee avant la grille (%s), la grille continue", name,
            path == nil and tostring(why) or string.format("%.0f m seulement", length)))
        return false
    end
    print(string.format("[AD-Fin] %s: trajet par la bande coupee vers l'arriere de l'ensileuse pris avant la grille (%d points, %.0f m), en route",
        name, #path, length))
    self.newPathFindingCounter = 0
    self.wayPoints = path
    self:onRouteFound()
    self.routeIsPartial = false
    pfm:reset()
    self.vehicle.ad.drivePathModule:setWayPoints(path)
    self.state = CatchCombinePipeTask.STATE_DRIVING
    return true
end
