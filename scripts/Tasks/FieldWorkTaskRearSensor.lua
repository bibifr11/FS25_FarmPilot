-- ============================================================================================================
-- FarmPilot : FieldWorkTaskRearSensor.lua
-- Ensileuse au travail (plan FarmPilot) : capteur arrière pendant un recul.
-- 24/11/2026 (1.2.7.1).
--
-- Cas (champ 27, 1.2.6.7, Big X + 7R) : la benne venue en relève s'est collée derrière l'ensileuse pendant son
-- demi-tour ; au recul rien ne regardait derrière : « n'avance pas (recul) », sans dire qui gêne.
--
-- Règles :
-- - pendant un recul, une boîte derrière la machine (sa largeur, LOOK m) : tout véhicule dont un point de l'emprise
--   y est (tracteur ou remorque) est un obstacle, nommé au journal et sur le HUD ;
-- - c'est une de ses bennes (Décharger moissonneuse) : l'ensileuse lui dit « tu me gênes ». Benne en poursuite :
--   elle recule dans ses traces (sinon tout droit), comme face à l'ensileuse ; benne garée qui attend l'appel :
--   elle recule sur son tracé (FieldWorkTaskMakeWay). L'ensileuse attend, puis reprend EXACTEMENT son recul ;
-- - c'est autre chose (autre véhicule) : après l'attente habituelle, la suite se recalcule (autre demi-tour, sinon
--   chemin), l'obstacle en zone interdite (FieldWorkTaskObstacle, comme pour une machine sans benne).
--
-- Branché par : enveloppes posées au chargement sur FieldWorkTaskGame.obstacle, FieldWorkTask.setUp / onObstacle /
-- updateObstacle ; FieldWorkTaskMakeWay (askWaiting) ; register.lua (après FieldWorkTaskChopper.lua).
-- ============================================================================================================

local T = FieldWorkTask
local GM = FieldWorkTaskGame
local RS = {}
FieldWorkTaskRearSensor = RS

RS.LOOK = 6          -- m regardés derrière l'arrière de la machine
RS.OVERLAP = 1       -- m en avant de son arrière (véhicule déjà au contact)
RS.SIDE = 0.5        -- m de plus de chaque côté de sa largeur
RS.CACHE = 200       -- ms entre deux lectures
RS.RANGE = 40        -- m : véhicules plus loin pas regardés
RS.ASK_AGAIN = 10000 -- ms avant de redemander à la même benne

local log = FieldWorkTask.log or function(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    print("[FP-Plan] " .. (ok and text or tostring(fmt)))
end

local function nameOf(v)
    return v ~= nil and v.getName ~= nil and tostring(v:getName()) or "?"
end

local function nodeOf(o)
    return o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node) or nil
end

local function rootOf(o)
    if o.getRootVehicle ~= nil then
        local ok, r = pcall(o.getRootVehicle, o)
        if ok and r ~= nil then
            return r
        end
    end
    return o
end

-- { x, z, r, what, vehicle, rear = true } : premier véhicule dans la boîte derrière la machine, ou nil
function RS.look(io)
    local now = g_time or 0
    if io.rsAt ~= nil and now - io.rsAt < RS.CACHE and now >= io.rsAt then
        return io.rsHit
    end
    io.rsAt, io.rsHit = now, nil
    local me = io.vehicle
    local mission = g_currentMission
    if me == nil or mission == nil or mission.vehicleSystem == nil then
        return nil
    end
    local x, z, hx, hz = io:tractorPose()
    local size = me.size or {}
    local rear = (size.length or 8) / 2 - (size.lengthOffset or 0)
    local half = (size.width or 3.5) / 2 + RS.SIDE
    local myRoot = rootOf(me)
    local best, bestAlong = nil, nil
    for _, v in pairs(mission.vehicleSystem.vehicles or {}) do
        local node = v ~= me and v.isDeleted ~= true and nodeOf(v) or nil
        if node ~= nil and rootOf(v) ~= myRoot then
            local vx, _, vz = getWorldTranslation(node)
            if math.abs(vx - x) <= RS.RANGE and math.abs(vz - z) <= RS.RANGE then
                local dx, _, dz = localDirectionToWorld(node, 0, 0, 1)
                local vs = v.size or {}
                local len, wid, off = vs.length or 4, vs.width or 2.5, vs.lengthOffset or 0
                local cx, cz = vx + dx * off, vz + dz * off
                for k = -2, 2 do
                    local px, pz = cx + dx * len * k / 4, cz + dz * len * k / 4
                    local along = (px - x) * hx + (pz - z) * hz
                    local lateral = math.abs((px - x) * hz - (pz - z) * hx)
                    if along <= -(rear - RS.OVERLAP) and along >= -(rear + RS.LOOK) - wid / 2 and lateral <= half + wid / 2 then
                        if bestAlong == nil or along > bestAlong then
                            bestAlong = along
                            best = { x = px, z = pz, r = math.max(1.5, wid / 2), vehicle = rootOf(v), part = v, rear = true }
                        end
                    end
                end
            end
        end
    end
    if best ~= nil then
        best.what = string.format("véhicule derrière (%s, %.1f m)", nameOf(best.vehicle), math.max(0, -bestAlong - rear))
    end
    io.rsHit = best
    return best
end

-- benne de cette machine (Décharger moissonneuse) ?
function RS.isOwn(task, v)
    local io = task.io
    if io ~= nil and io.isOwnUnloaderAhead ~= nil then
        local ok, own = pcall(io.isOwnUnloaderAhead, io, v)
        if ok and own ~= nil then
            return true
        end
    end
    local sm = v.ad ~= nil and v.ad.stateModule or nil
    return sm ~= nil and AutoDrive.MODE_UNLOAD ~= nil and sm:isActive() and sm:getMode() == AutoDrive.MODE_UNLOAD
end

-- « tu me gênes » : true si la benne a pu lancer quelque chose
function RS.askAway(task, v)
    local mine = task:name()
    local ad = v.ad
    local bt = ad ~= nil and ad.taskModule ~= nil and ad.taskModule.activeTask or nil
    if bt == nil then
        log("%s : capteur arrière : %s gêne, mais elle n'a pas de tâche en cours : attente", mine, nameOf(v))
        return false
    end
    -- benne garée qui attend l'appel : recul sur son tracé (FieldWorkTaskMakeWay)
    if FieldWorkTaskMakeWay ~= nil and FieldWorkTaskMakeWay.askWaiting ~= nil and FieldWorkTaskMakeWay.askWaiting(v, mine) then
        return true
    end
    -- benne en poursuite : recul dans ses traces (sinon tout droit), comme face à l'ensileuse
    if FollowCombineTask ~= nil and bt.updateBackToPlace ~= nil and bt.combine ~= nil and FollowCombineTask.STATE_REVERSING_FROM_CHOPPER ~= nil then
        if bt.state == FollowCombineTask.STATE_TRACK_REVERSE or bt.state == FollowCombineTask.STATE_REVERSING_FROM_CHOPPER then
            return true -- elle recule déjà
        end
        local node = nodeOf(v)
        local bx, by, bz = getWorldTranslation(node)
        bt.reverseStartLocation = { x = bx, y = by, z = bz }
        bt.trackReverseTried = nil
        if bt.reverseTimer ~= nil and bt.reverseTimer.timer ~= nil then
            pcall(bt.reverseTimer.timer, bt.reverseTimer, false)
        end
        bt.state = FollowCombineTask.STATE_REVERSING_FROM_CHOPPER
        print(string.format("[AD-Poursuite] %s: %s recule et me dit que je la gene (je suis derriere elle) : je recule pour lui laisser la place",
            nameOf(v), mine))
        log("%s : capteur arrière : %s (sa benne, en poursuite) gêne le recul : elle recule", mine, nameOf(v))
        return true
    end
    log("%s : capteur arrière : %s (sa benne) gêne le recul, mais elle ne peut pas reculer maintenant (autre tâche en cours) : attente", mine, nameOf(v))
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes
-- ------------------------------------------------------------------------------------------------------------
if T ~= nil and GM ~= nil and GM.obstacle ~= nil then
    local baseObstacle = GM.obstacle
    function GM:obstacle(reverse)
        if reverse and self.fpRearSensor then
            local ok, o = pcall(RS.look, self)
            if ok and o ~= nil then
                return o
            end
            if not ok and not self.rsErr then
                self.rsErr = true
                log("ERREUR capteur arrière : %s", tostring(o))
            end
        end
        return baseObstacle(self, reverse)
    end

    local baseSetUp = T.setUp
    function T:setUp()
        baseSetUp(self)
        if self.chopper ~= nil and self.io ~= nil and self.io.tractorPose ~= nil and self.io.vehicle ~= nil then
            self.io.fpRearSensor = true
            log("%s : ensileuse : capteur arrière actif pendant les reculs (%.0f m derrière)", self:name(), RS.LOOK)
        end
    end

    local baseOnObstacle = T.onObstacle
    function T:onObstacle(o)
        baseOnObstacle(self, o)
        local ob = self.obs
        if o == nil or ob == nil or not o.rear or o.vehicle == nil then
            return
        end
        local v = o.vehicle
        local own = RS.isOwn(self, v)
        ob.rearVehicle, ob.rearOwn = v, own
        self:noteWait(string.format("recul : %s derrière%s", nameOf(v), own and " (sa benne, elle s'écarte)" or ""))
        log("%s : capteur arrière : %s derrière pendant le recul au point %d : %s", self:name(), nameOf(v), self.idx or 0,
            own and "c'est sa benne, elle lui dit de s'écarter" or "pas une benne à elle, attente puis autre passage calculé")
        if own then
            ob.fixedNow, ob.again = nil, nil -- sa benne n'est jamais un obstacle fixe à contourner : elle s'écarte
            ob.rearAsk = self.io:now()
            pcall(RS.askAway, self, v)
        end
    end

    local baseUpdateObstacle = T.updateObstacle
    function T:updateObstacle(dt)
        local ob = self.obs
        if ob ~= nil and ob.rearVehicle ~= nil and self.state == "obstacle" then
            if ob.rearOwn then
                -- sa benne : redemandé tant qu'elle est là ; l'ensileuse attend et reprend exactement son recul
                local now = self.io:now()
                if now - (ob.rearAsk or 0) >= RS.ASK_AGAIN then
                    ob.rearAsk = now
                    pcall(RS.askAway, self, ob.rearVehicle)
                end
            elseif self.chopper ~= nil then
                -- autre véhicule : la règle « l'ensileuse attend, aucun contournement » ne joue pas ici, la suite
                -- se recalcule comme pour une machine sans benne (FieldWorkTaskObstacle)
                local c = self.chopper
                self.chopper = nil
                local ok, err = pcall(baseUpdateObstacle, self, dt)
                self.chopper = c
                if not ok then
                    log("ERREUR capteur arrière (recalcul) : %s", tostring(err))
                end
                if self.obs == nil or self.state ~= "obstacle" then
                    self.waitReason = nil
                end
                return
            end
        end
        baseUpdateObstacle(self, dt)
        if ob ~= nil and ob.rearVehicle ~= nil and (self.obs == nil or self.state ~= "obstacle") then
            self.waitReason = nil
        end
    end
end

return RS
