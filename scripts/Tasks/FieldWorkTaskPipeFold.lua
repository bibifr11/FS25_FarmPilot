-- ============================================================================================================
-- FarmPilot : FieldWorkTaskPipeFold.lua
-- Arracheuses (toutes) dont le tapis de vidange n'a qu'un état dans le jeu (aucune touche pour le relever, ex.
-- Varitron 470) : REPLI DU TAPIS fait par FarmPilot.
-- 20/12/2026 (Varitron champ 56 : tapis au-dessus de la haie au 1er tour, dans les arbres du bord)
--
-- Règles :
-- - le tapis (1er noeud du bras, spec_pipe.nodes[1]) tourne autour de l'axe de la machine (avant-arrière), vers le
--   haut, jusqu'à FOLD_DEG au-dessus de l'horizontale, en FOLD_S s ; déplié : remis exactement comme il était ;
-- - replié si :
--   1) objet fixe (arbre, poteau, bâtiment) sur la place du tapis déplié, ou devant elle (AHEAD_S s de route,
--      AHEAD_MIN m au moins, dans le sens de marche) : toujours, même si une benne attend (jamais de vidage dans un
--      arbre) ;
--   2) bout ou milieu du tapis déplié hors du contour du champ (1er tour, bordure) : sauf si la récolte veut vider
--      (benne là, vidage en cours) ;
-- - déplié quand plus aucune raison depuis FREE_MS ;
-- - pendant le repli, la place du tapis est lue sur sa position dépliée (GM:pipeBar rend le tapis déplié) : capteurs,
--   place de la benne et écart restent ceux d'avant ;
-- - tâche arrêtée ou finie : tapis remis déplié ;
-- - tapis à plusieurs états dans le jeu : rien ici (le jeu le rentre, FieldWorkTaskPipe.lua) ;
-- - journal [FP-Plan] : pièces du tapis (une fois par machine), repli / dépli et pourquoi, hauteur du bout atteinte.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTaskGame:drive et :pipeBar,
-- FieldWorkTask:abort. Chargé par register.lua après FieldWorkTaskPipe.lua.
-- ============================================================================================================

FieldWorkTaskPipeFold = {}
local FD = FieldWorkTaskPipeFold
local GM = FieldWorkTaskGame
if GM == nil or GM.pipeBar == nil then
    return FD
end

FD.ON = true
FD.FOLD_DEG = 75      -- ° : tapis replié, au-dessus de l'horizontale
FD.FOLD_S = 4         -- s pour replier ou déplier
FD.CHECK_MS = 200     -- ms entre deux lectures
FD.FREE_MS = 1500     -- ms sans raison avant de déplier
FD.AHEAD_S = 3        -- s de route regardées devant la place du tapis
FD.AHEAD_MIN = 4      -- m au moins

local abs, sqrt, max, min, sin, cos = math.abs, math.sqrt, math.max, math.min, math.sin, math.cos

local function safe(f, ...)
    local ok, a, b, c, d = pcall(f, ...)
    if ok then
        return a, b, c, d
    end
    return nil
end

local function log(fmt, ...)
    local ok, text = pcall(string.format, fmt, ...)
    print("[FP-Plan] " .. (ok and text or tostring(fmt)))
end

local function rootOf(o)
    return o ~= nil and (o.rootNode or (o.components ~= nil and o.components[1] ~= nil and o.components[1].node)) or nil
end

-- quaternion de la rotation d'angle a autour de l'axe (x, y, z) unitaire
local function qAxis(x, y, z, a)
    local s = sin(a / 2)
    return x * s, y * s, z * s, cos(a / 2)
end

-- produit a * b
local function qMul(ax, ay, az, aw, bx, by, bz, bw)
    return aw * bx + ax * bw + ay * bz - az * by,
        aw * by - ax * bz + ay * bw + az * bx,
        aw * bz + ax * by - ay * bx + az * bw,
        aw * bw - ax * bx - ay * by - az * bz
end
FD.qAxis, FD.qMul = qAxis, qMul -- (test hors jeu)

-- tapis à replier par FarmPilot : arracheuse, tapis à un seul état, noeud du bras lisible
function GM:pipeFoldAble()
    if not FD.ON or getQuaternion == nil or setQuaternion == nil then
        return false
    end
    if self.pipeFoldOk ~= nil then
        return self.pipeFoldOk
    end
    local h = self.harvester ~= nil and self:harvester() or nil
    local sp = h ~= nil and h.spec_pipe or nil
    local n1 = sp ~= nil and type(sp.nodes) == "table" and sp.nodes[1] ~= nil and sp.nodes[1].node or nil
    local nStates = sp ~= nil and tonumber(sp.numStates or (type(sp.pipeStates) == "table" and #sp.pipeStates)) or nil
    local root = ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil and ADFieldWorkMode.isRootHarvester(self.vehicle, false) == true
    self.pipeFoldOk = root and n1 ~= nil and n1 ~= 0 and entityExists(n1) and nStates ~= nil and nStates <= 1 and rootOf(h) ~= nil
    if root then
        local parts = {}
        for i, nd in ipairs(sp ~= nil and type(sp.nodes) == "table" and sp.nodes or {}) do
            local nn = nd.node
            local rx, ry, rz = 0, 0, 0
            if nn ~= nil and nn ~= 0 and entityExists(nn) then
                rx, ry, rz = getRotation(nn)
            end
            parts[#parts + 1] = string.format("%d %s rot %.0f/%.0f/%.0f%s", i, tostring(nn ~= nil and nn ~= 0 and getName(nn) or "?"),
                math.deg(rx), math.deg(ry), math.deg(rz), (nd.autoAimXRotation or nd.autoAimYRotation) and " (visée auto)" or "")
        end
        log("%s : tapis de vidange : %s état(s) dans le jeu, %d pièce(s) : %s ; repli par FarmPilot : %s", tostring(self.vehicle ~= nil and self.vehicle:getName() or "?"),
            tostring(nStates), #parts, table.concat(parts, " | "), self.pipeFoldOk and "oui" or "non")
    end
    return self.pipeFoldOk
end

-- tapis déplié (repère de la machine) pendant le repli : les capteurs et la place de la benne le lisent
local basePipeBar = GM.pipeBar
function GM:pipeBar()
    local f = self.pipeFold
    if f ~= nil and f.bar0 ~= nil and f.root ~= nil then
        return f.bar0, f.root
    end
    return basePipeBar(self)
end

-- angle posé sur le tapis (0 = déplié)
function GM:pipeFoldSet(f, a)
    local x, y, z, w = qAxis(f.ax, f.ay, f.az, a)
    setQuaternion(f.node, qMul(x, y, z, w, f.q0[1], f.q0[2], f.q0[3], f.q0[4]))
    f.angle = a
end

function GM:pipeFoldStart(why)
    local bar, root = basePipeBar(self)
    local h = self:harvester()
    local n1 = h.spec_pipe.nodes[1].node
    if bar == nil then
        return
    end
    -- axe de la machine (avant-arrière) dans le repère du parent du noeud
    local wx, wy, wz = localDirectionToWorld(root, 0, 0, 1)
    local ax, ay, az = worldDirectionToLocal(getParent(n1), wx, wy, wz)
    local l = sqrt(ax * ax + ay * ay + az * az)
    if l < 1e-6 then
        return
    end
    ax, ay, az = ax / l, ay / l, az / l
    -- côté du bout et hauteur actuelle (repère de la machine) ; sens qui lève le bout
    local dx, dy = bar[4] - bar[1], bar[5] - bar[2]
    local alpha = math.atan2(dy, abs(dx))
    local turn = math.rad(FD.FOLD_DEG) - alpha
    if turn <= 0.05 then
        return
    end
    local sgn = dx >= 0 and 1 or -1
    -- sens réel autour de l'axe dans le parent : vérifié sur le bout (petit essai)
    local x0, y0, z0, w0 = getQuaternion(n1)
    self.pipeFold = { node = n1, root = root, bar0 = bar, q0 = { x0, y0, z0, w0 }, ax = ax, ay = ay, az = az, angle = 0,
        target = sgn * turn, why = why, since = g_time or 0, tip0 = dy }
    local f = self.pipeFold
    local dn = AutoDrive ~= nil and AutoDrive.getDischargeNode ~= nil and safe(AutoDrive.getDischargeNode, h) or nil
    if dn ~= nil and dn ~= 0 then
        local _, ty0 = worldToLocal(root, getWorldTranslation(dn))
        self:pipeFoldSet(f, f.target * 0.05)
        local _, ty1 = worldToLocal(root, getWorldTranslation(dn))
        if ty1 < ty0 then
            f.target = -f.target
        end
        self:pipeFoldSet(f, 0)
    end
    log("%s : tapis de vidange REPLIÉ (%s) : %.0f° vers le haut en %.0f s", tostring(self.vehicle:getName()), tostring(why), math.deg(abs(f.target)), FD.FOLD_S)
end

function GM:pipeFoldReset(why)
    local f = self.pipeFold
    if f == nil then
        return
    end
    if entityExists(f.node) then
        setQuaternion(f.node, f.q0[1], f.q0[2], f.q0[3], f.q0[4])
    end
    self.pipeFold = nil
    log("%s : tapis de vidange remis déplié (%s)", tostring(self.vehicle ~= nil and self.vehicle:getName() or "?"), tostring(why))
end

-- raison de replier : texte ou nil ; hard = jamais déplié pour vider
function GM:pipeFoldReason(bar, root)
    local hit = self:pipeBarHit(bar, root, { 1, 0.5, 0 })
    if hit ~= nil then
        return "objet " .. tostring(hit) .. " à la place du tapis", true
    end
    local v = self:speed() or 0
    local d = max(FD.AHEAD_MIN, abs(v) / 3.6 * FD.AHEAD_S) * (v < -0.3 and -1 or 1)
    local ahead = { bar[1], bar[2], bar[3] + d, bar[4], bar[5], bar[6] + d }
    hit = self:pipeBarHit(ahead, root, { 1, 0.5, 0 })
    if hit ~= nil then
        return string.format("objet %s devant le tapis (%.0f m)", tostring(hit), abs(d)), true
    end
    local o = self.opts or {}
    local contour = o.field or (o.plan ~= nil and o.plan.boundary) or self.boundary or nil
    if FPPlanGeometry ~= nil and FPPlanGeometry.inside ~= nil and type(contour) == "table" and #contour >= 3 then
        for _, t in ipairs({ 1, 0.6 }) do
            local x, _, z = localToWorld(root, bar[1] + (bar[4] - bar[1]) * t, bar[2], bar[3] + (bar[6] - bar[3]) * t)
            if not FPPlanGeometry.inside(contour, x, z) then
                return t == 1 and "bout du tapis hors du champ" or "tapis hors du champ", false
            end
        end
    end
    return nil
end

function GM:pipeFoldUpdate()
    if not self:pipeFoldAble() then
        return
    end
    local now = g_time or 0
    local f = self.pipeFold
    -- mouvement en cours
    if f ~= nil then
        local step = abs(f.target) / (FD.FOLD_S * 1000) * max(0, now - (f.moveAt or now))
        f.moveAt = now
        local goal = f.unfolding and 0 or f.target
        if f.angle ~= goal then
            local a = f.angle + (goal > f.angle and step or -step)
            if (goal - f.angle) * (goal - a) <= 0 then
                a = goal
            end
            self:pipeFoldSet(f, a)
            if a == goal and not f.unfolding and not f.reported then
                f.reported = true
                local h = self:harvester()
                local dn = AutoDrive ~= nil and AutoDrive.getDischargeNode ~= nil and safe(AutoDrive.getDischargeNode, h) or nil
                if dn ~= nil and dn ~= 0 then
                    local lx, ly = worldToLocal(f.root, getWorldTranslation(dn))
                    log("%s : tapis replié : bout à %.1f m de l'axe et %.1f m de haut (avant : %.1f m, %.1f m)", tostring(self.vehicle:getName()),
                        abs(lx), ly, abs(f.bar0[4]), f.bar0[5])
                end
            end
            if a == 0 and f.unfolding then
                self.pipeFold = nil
                log("%s : tapis de vidange DÉPLIÉ (%s)", tostring(self.vehicle:getName()), tostring(f.unfoldWhy))
                return
            end
        end
    end
    if now - (self.pipeFoldAt or -1e9) < FD.CHECK_MS then
        return
    end
    self.pipeFoldAt = now
    local bar, root = self:pipeBar()
    if bar == nil then
        return
    end
    local why, hard = self:pipeFoldReason(bar, root)
    local unload = self.pipeWanted == true or (self.isDischarging ~= nil and self:isDischarging())
    if why ~= nil and not hard and unload then
        why = nil -- la benne est là : vidage
    end
    f = self.pipeFold
    if why ~= nil then
        if f == nil then
            self:pipeFoldStart(why)
            f = self.pipeFold
            if f ~= nil then
                f.moveAt = now
            end
        elseif f.unfolding then
            f.unfolding = nil
            log("%s : tapis de vidange replié de nouveau (%s)", tostring(self.vehicle:getName()), tostring(why))
        end
        if f ~= nil then
            f.freeAt = nil
        end
    elseif f ~= nil and not f.unfolding then
        f.freeAt = f.freeAt or now
        if now - f.freeAt >= FD.FREE_MS then
            f.unfolding = true
            f.unfoldWhy = unload and "benne là, vidage" or "place du tapis libre et dans le champ"
            f.moveAt = now
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes (posées au chargement)
-- ------------------------------------------------------------------------------------------------------------
if not FD.wrapped then
    FD.wrapped = true
    local baseDrive = GM.drive
    function GM:drive(dt, ...)
        local ok, err = pcall(self.pipeFoldUpdate, self)
        if not ok and not self.pipeFoldErr then
            self.pipeFoldErr = true
            self.pipeFoldOk = false
            pcall(self.pipeFoldReset, self, "erreur")
            log("tapis de vidange : repli coupé, erreur (%s)", tostring(err))
        end
        return baseDrive(self, dt, ...)
    end

    if FieldWorkTask ~= nil then
        local baseAbort = FieldWorkTask.abort
        function FieldWorkTask:abort()
            if self.io ~= nil and self.io.pipeFoldReset ~= nil then
                pcall(self.io.pipeFoldReset, self.io, "tâche arrêtée")
            end
            return baseAbort(self)
        end
        local baseFinish = FieldWorkTask.finishPlan
        if baseFinish ~= nil then
            function FieldWorkTask:finishPlan(...)
                if self.io ~= nil and self.io.pipeFoldReset ~= nil then
                    pcall(self.io.pipeFoldReset, self.io, "plan fini")
                end
                return baseFinish(self, ...)
            end
        end
    end
end

return FD
