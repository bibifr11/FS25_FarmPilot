-- [morceau] Wrap : enrubannage et dépose. Suite de BaleCollectTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then ADBaleCollectTask = nil end -- [morceau]
local fpp = FarmPilotParts.BaleCollectTask -- [morceau]
local log = fpp.log -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- (15/11) Enrubanneuse : balle prise, enrubannée, posée
-- ------------------------------------------------------------------------------------------------------------
local function isWrapDone(state)
    return state == ADBaleWrapper.const("STATE_WRAPPER_FINSIHED") or state == ADBaleWrapper.const("STATE_WRAPPER_DROPPING_BALE")
        or state == ADBaleWrapper.const("STATE_WRAPPER_RESETTING_PLATFORM")
end

-- balle prise : tout droit WRAP_ROLL m puis arrêt ; balle finie : posée (par le jeu, sinon par nous) ; machine de
-- nouveau au repos = balle suivante ; plus de film avec une balle prise = fin « noFilm »
function ADBaleCollectTask:updateWrapGrab(dt)
    local tool = self.loader
    local w = self.wrapInfo
    if w == nil then
        w = { start = g_time or 0, finishedTime = 0, noFilmTime = 0 }
        self.wrapInfo = w
    end
    local st = ADBaleWrapper.state(tool)
    if not self:updateGrabRoll(dt) and not self:updateDropNudge(dt) then
        self:holdVehicle(dt)
    end
    if isWrapDone(st) and not w.done then
        w.done = true
        local okF, film = FarmPilotCall(ADBaleWrapper.filmText, tool)
        log("%s : balle enrubannée en %.0f s (film : %s)", self:name(), ((g_time or 0) - w.start) / 1000, okF and tostring(film) or "?")
    end
    if st == ADBaleWrapper.const("STATE_WRAPPER_FINSIHED") then
        -- pose automatique du jeu pas faite (zone de pose prise, autre script) : on la fait poser
        w.finishedTime = w.finishedTime + dt
        if w.finishedTime >= ADBaleWrapper.FINISH_GRACE and not w.dropAsked then
            local okD, r = FarmPilotCall(ADBaleWrapper.dropIfFinished, tool)
            r = okD and r or nil
            if r == "dropped" then
                w.dropAsked = true
                log("%s : balle finie pas posée par le jeu : pose demandée", self:name())
            elseif r == "blocked" and not w.nudged then
                w.nudged = true
                local tx, _, tz, hx, hz = self:tractorPose()
                self.nudge = { x = tx, z = tz, hx = hx, hz = hz, check = 0 }
                log("%s : zone de pose derrière l'enrubanneuse prise : %d m en avant pour poser la balle", self:name(), ADBaleCollectTask.WRAP_NUDGE)
            end
        end
    else
        w.finishedTime = 0
        w.dropAsked = nil
    end
    if st == ADBaleWrapper.const("STATE_MOVING_GRABBER_TO_WORK") and not ADBaleWrapper.filmAvailable(tool) then
        w.noFilmTime = w.noFilmTime + dt
        if w.noFilmTime >= ADBaleCollectTask.NO_FILM_WAIT then
            log("%s : plus de film, la balle attend sur l'enrubanneuse (%s)", self:name(), ADBaleWrapper.filmText(tool))
            self:endWrapGrab()
            self:finish("noFilm")
            return
        end
    else
        w.noFilmTime = 0
    end
    if ADBaleWrapper.isIdle(tool) then
        self.picked = self.picked + 1
        self.ctx.wrapped = (self.ctx.wrapped or 0) + 1
        log("%s : balle enrubannée posée en %.0f s (%d faite(s) au champ)", self:name(), ((g_time or 0) - w.start) / 1000, self.ctx.wrapped)
        self:endWrapGrab()
        self:setState("find")
        return
    end
    if self.timer >= ADBaleCollectTask.WRAP_TIMEOUT then
        log("%s : l'enrubanneuse n'a pas fini sa balle en %.0f s (%s) : arrêt", self:name(), self.timer / 1000, ADBaleWrapper.stateText(tool))
        self:endWrapGrab()
        self:finish("noWrap")
    end
end

function ADBaleCollectTask:endWrapGrab()
    self.wrapInfo = nil
    self.nudge = nil
    self.countBefore = nil
    self.target = nil
    self.rollLine = nil
    self:claim(nil)
end

-- zone de pose prise : tout droit WRAP_NUDGE m au plus (arrêt : balle devant, bord du champ, balle posée) ;
-- false = arrêt
function ADBaleCollectTask:updateDropNudge(dt)
    local n = self.nudge
    if n == nil then
        return false
    end
    local tx, ty, tz, hx, hz = self:tractorPose()
    if MathUtil.vector2Length(tx - n.x, tz - n.z) >= ADBaleCollectTask.WRAP_NUDGE or ADBaleWrapper.state(self.loader) ~= ADBaleWrapper.const("STATE_WRAPPER_FINSIHED") then
        self.nudge = nil
        return false
    end
    n.check = n.check + dt
    if n.check >= ADBaleCollectTask.GRAB_CHECK_INTERVAL then
        n.check = 0
        local okB, blocked = FarmPilotCall(self.rollBlocked, self, tx, tz, hx, hz)
        if not okB or blocked then
            self.nudge = nil
            return false
        end
    end
    local ahead = ADBaleCollectTask.WRAP_NUDGE + ADBaleCollectTask.LINE_LOOKAHEAD
    local speed = ADBaleCollectTask.WRAP_NUDGE_SPEED
    self.vehicle.ad.specialDrivingModule:driveToPoint(dt, { x = n.x + n.hx * ahead, y = ty, z = n.z + n.hz * ahead }, speed, false, 0.5, speed, true,
        ADBaleCollectTask.LINE_SLOW_ANGLE, ADBaleCollectTask.LINE_SLOW_FACTOR)
    return true
end

-- fin : balle en cours finie et posée (sauf balle qui attend le film), puis machine repliée pour la route
function ADBaleCollectTask:updateWrapFold(dt)
    local tool = self.loader
    self:holdVehicle(dt)
    local stuck = ADBaleWrapper.state(tool) == ADBaleWrapper.const("STATE_MOVING_GRABBER_TO_WORK") and not ADBaleWrapper.filmAvailable(tool)
    if not self.foldRequested then
        if not ADBaleWrapper.isIdle(tool) and not stuck and self.timer < ADBaleCollectTask.WRAP_TIMEOUT then
            if ADBaleWrapper.state(tool) == ADBaleWrapper.const("STATE_WRAPPER_FINSIHED") then
                self.foldFinishedTime = (self.foldFinishedTime or 0) + dt
                if self.foldFinishedTime >= ADBaleWrapper.FINISH_GRACE and not self.foldDropAsked then
                    local okD, r = FarmPilotCall(ADBaleWrapper.dropIfFinished, tool)
                    self.foldDropAsked = okD and r == "dropped"
                end
            end
            return
        end
        self.foldRequested = true
        self.foldStart = self.timer
        if ADBaleWrapper.hasFoldParts(tool) and not ADBaleWrapper.isFolded(tool) then
            local okR, done = FarmPilotCall(ADBaleLoaderManager.setWorkPosition, tool, false)
            if okR and done then
                log("%s : enrubanneuse repliée pour la route", self:name())
            else
                log("%s : repli de l'enrubanneuse refusé par le jeu (%s) : elle reste dépliée", self:name(), ADBaleWrapper.stateText(tool))
                self.foldRefused = true
            end
        end
    end
    if ADBaleWrapper.isFolded(tool) or self.foldRefused or self.timer - (self.foldStart or 0) >= ADBaleCollectTask.PREPARE_TIMEOUT then
        -- départ bloqué par une balle juste devant : recul d'abord (comme la remorque)
        if not self.finalBackOffDone and (self.lastStartObstructed or self:baleInFront()) then
            self.finalBackOffDone = true
            if self:startBackOff("done", "balle ou obstacle juste devant le tracteur avant de repartir", true) then
                return
            end
        end
        self:finished()
    end
end

-- (15/11) enrubanneuse : pose automatique rendue comme avant
function ADBaleCollectTask:restoreWrapper()
    if self.wrapper and self.oldAutoDrop ~= nil then
        FarmPilotCall(ADBaleWrapper.setAutoDrop, self.loader, self.oldAutoDrop)
        self.oldAutoDrop = nil
    end
end
