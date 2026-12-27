-- [morceau] Tick : mise à jour régulière et fin du travail. Suite de FieldSense.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldSense -- [morceau]
local S, GM, safe, log, store, isHarvest = fpp.S, fpp.GM, fpp.safe, fpp.log, fpp.store, fpp.isHarvest -- [morceau]
local aggText, dropLines, rowLine = fpp.aggText, fpp.dropLines, fpp.rowLine -- [morceau]
local sqrt, abs, floor, max, min = math.sqrt, math.abs, math.floor, math.max, math.min -- [morceau]

-- tâche de champ qui conduit avec cet objet, ou nil
local function taskOf(io)
    local v = io.vehicle
    local tm = type(v) == "table" and type(v.ad) == "table" and v.ad.taskModule or nil
    if type(tm) ~= "table" or tm.getActiveTask == nil then
        return nil
    end
    local t = safe(tm.getActiveTask, tm)
    if type(t) == "table" and t.io == io and t.inManeuver ~= nil then
        return t
    end
    return nil
end

-- ------------------------------------------------------------------------------------------------------------
-- Branchement
-- ------------------------------------------------------------------------------------------------------------
-- chaque capteur est protégé à part : une erreur en coupe un seul, pour cette tâche, avec une ligne au journal privé
local function guard(io, f, name, fn, ...)
    if f.off ~= nil and f.off[name] then
        return
    end
    local ok, err = pcall(fn, ...)
    if not ok then
        f.off = f.off or {}
        f.off[name] = true
        print(string.format("[FP-Capteur] capteurs du champ : %s coupé pour cette tâche (%s)", name, tostring(err)))
    end
end

function S.tick(io, frac, forward)
    local now = g_time or 0
    local f = io.fs
    if f == nil then
        f = { at = -1e9 }
        io.fs = f
    end
    if now - f.at < S.MS then
        return
    end
    f.at = now
    local x, z = io:tractorPose()
    local ds = f.x ~= nil and sqrt((x - f.x) ^ 2 + (z - f.z) ^ 2) or 0
    if ds > S.JUMP then
        ds = 0
    end
    f.x, f.z = x, z
    local task = taskOf(io)
    local man = task ~= nil and safe(task.inManeuver, task) == true
    -- « outil baissé » : la raison gardée par FieldWorkTaskTool (lue par la tâche) est remise telle quelle
    local TT = FieldWorkTaskTool
    local why = TT ~= nil and TT.notLoweredWhy or nil
    local low = safe(io.toolIsLowered, io) == true
    if TT ~= nil then
        TT.notLoweredWhy = why
    end
    guard(io, f, "travail fait", S.workTick, io, f, task, ds, frac, forward, man, low)
    guard(io, f, "emprise", S.boundTick, io, f, now, man)
    guard(io, f, "pente", S.slopeTick, io, f, now, ds)
    guard(io, f, "culture sous les roues", S.wheelTick, io, f, ds, man, low)
end

-- fin du plan : bilan du champ au journal, carte des manques lancée
function S.jobEnd(io)
    local task = taskOf(io)
    if task == nil or task.state ~= "fini" or io.fsEnded then
        return
    end
    io.fsEnded = true
    local name = io:name()
    local w = io.fsWork
    if w ~= nil then
        if #w.pend > 0 and type(io.geo) == "table" and tonumber(io.geo.width) ~= nil then
            dropLines(io, w, io.geo.width / 2, isHarvest(io))
        end
        rowLine(io, w, { row = "dernier" })
        if w.job.lines > 0 then
            log("%s : champ : %s", name, aggText(w.job))
        end
    end
    local e = io.fsBound
    if e ~= nil and e.n > 0 then
        log("%s : champ : %d sortie(s) du champ, au plus %.2f m dehors%s", name, e.n, e.maxOut, e.forbidden and ", dont hors bordure permise" or "")
    end
    local s = io.fsSlope
    if s ~= nil and (s.rollMax >= S.SLOPE_STEP or s.pitchMax >= S.SLOPE_STEP) then
        log("%s : champ : plus grand dévers %.0f°, plus grande pente %.0f°", name, s.rollMax, s.pitchMax)
    end
    local st = store(io.vehicle)
    local c = st ~= nil and st.crop or nil
    if c ~= nil and c.row + c.turn + c.link > 0 then
        log("%s : culture debout sous les roues depuis le début : %.0f m au travail, %.0f m en manœuvre, %.0f m en liaison", name, c.row, c.turn,
            c.link)
    end
    if not S.missStart(io) then
        log("%s : fin de champ : pas de carte des manques (rien d'appris sur cet outil, ou champ illisible)", name)
    end
end

local baseDrive = GM.drive
if baseDrive ~= nil then
    function GM:drive(dt, frac, kmh, forward, ...)
        if S.ON then
            local ok, err = pcall(S.tick, self, frac, forward)
            if not ok and not self.fsErrLogged then
                self.fsErrLogged = true
                print(string.format("[FP-Capteur] capteurs du champ : erreur (%s)", tostring(err)))
            end
        end
        return baseDrive(self, dt, frac, kmh, forward, ...)
    end
end

local baseFinish = GM.finishTool
if baseFinish ~= nil then
    function GM:finishTool(...)
        if S.ON then
            local ok, err = pcall(S.jobEnd, self)
            if not ok and not self.fsEndErrLogged then
                self.fsEndErrLogged = true
                print(string.format("[FP-Capteur] capteurs du champ : erreur en fin de champ (%s)", tostring(err)))
            end
        end
        return baseFinish(self, ...)
    end
end

