-- ============================================================================================================
-- FarmPilot : CornerSenseView.lua
-- Dessin des capteurs de la benne et de son tracteur (CornerSense.lua), et du capteur bras / caisse (ArmSense.lua).
-- 27/12/2026
--
-- Affiché avec la case « Capteurs FarmPilot » (FieldWorkTaskGame.sensorDebug), au champ, tant que l'ensemble a une tâche.
-- Couleurs de FieldWorkTaskGame.SENSOR_COLORS :
-- - blanc : boîtes mesurées (tracteur, capot, roues, masse avant, remorque), leur largeur ;
-- - vert : ce qui est regardé devant (marche avant) ou derrière (recul) chaque élément ; rouge : objet vu, sa distance ;
-- - orange : la place prise au bout de la distance d'arrêt, en virage ; rouge si un objet y est ;
-- - jaune : du bout du bras de la machine au bord de la caisse ; rouge : bras trop bas.
-- - scan de 20 m demandé avant un recul (ScanSense.lua) : objets en rouge, place libre de chaque côté.
-- Le dessin ne conduit rien. Il relève aussi le mouvement de la machine et du bras (FPArmSense.tick), case coupée ou non.
-- ============================================================================================================

FPCornerView = {}
local W = FPCornerView

W.FRESH_MS = 400 -- ms : au-delà, ce qui a été vu n'est plus dessiné
W.ARM_NEAR = 15  -- m en long : bras plus loin de la caisse, pas dessiné

local abs, max = math.abs, math.max

-- boîte de l'élément body : en travers de x0 à x1, de y0 à y1 m au-dessus du sol, en long de z0 à z1
local function drawBox(body, x0, x1, y0, y1, z0, z1, r, g, b)
    local x, y, z = localToWorld(body.node, (x0 + x1) / 2, body.g + (y0 + y1) / 2, (z0 + z1) / 2)
    local rx, ry, rz = getWorldRotation(body.node)
    DebugUtil.drawOverlapBox(x, y, z, rx, ry, rz, abs(x1 - x0) / 2, max(0.05, abs(y1 - y0) / 2), max(0.05, abs(z1 - z0) / 2), r, g, b)
end

local function titleOf(body)
    if body.tractor then
        return "Tracteur"
    end
    return body.pulls and "Outil avant" or "Remorque"
end

function W.draw(root)
    local K, GM = FPCornerSense, FieldWorkTaskGame
    local st = root.fpCorner
    if st == nil or DebugUtil == nil or DebugUtil.drawOverlapBox == nil or getWorldRotation == nil then
        return
    end
    local t = g_time or 0
    local fresh = st.lookT ~= nil and t >= st.lookT and t - st.lookT <= W.FRESH_MS
    local forwards = st.lookForwards ~= false
    for i, body in ipairs(st.bodies) do
        if body.ok and body.rolls ~= nil and not (body.pulls and st.fieldTask) then
            local r, g, b = GM.sensorColor("machine", false)
            local wide = 0
            for _, p in ipairs(body.rolls) do
                drawBox(body, p.xR, p.xL, K.H_LOW, p.y1, p.zb, p.zf, r, g, b)
                wide = max(wide, p.xL - p.xR)
            end
            local x, y, z = localToWorld(body.node, 0, body.g + body.top + 0.3, (body.zF + body.zB) / 2)
            GM.sensorLabel(root, "ensemble " .. i, x, y, z, string.format("%s %.2f m", titleOf(body), wide), "machine", false)
            local face = forwards and body.front or body.rear
            if fresh and face ~= nil and face.lead ~= nil and body.range ~= nil then
                local hit = body.gap ~= nil
                local far = face.lead + (forwards and 1 or -1) * (body.gap or body.range)
                r, g, b = GM.sensorColor("niveaux", hit)
                drawBox(body, face.x0, face.x1, face.y0, face.y1, face.lead, far, r, g, b)
                if hit then
                    x, y, z = localToWorld(body.node, 0, body.g + face.y1 + 0.6, far)
                    GM.sensorLabel(root, "vu " .. i, x, y, z, string.format("%s %s : %s à %.2f m", titleOf(body), forwards and "AV" or "AR",
                        tostring(body.gapName), body.gap), "niveaux", true)
                end
            end
        end
    end
    for _, p in ipairs(fresh and st.turns or {}) do
        local r, g, b = GM.sensorColor("passage", p[9])
        DebugUtil.drawOverlapBox(p[1], p[2], p[3], p[4], p[5], 0, p[6], p[7], p[8], r, g, b)
    end
end

function W.drawArm(root, arm)
    if DebugUtil == nil or DebugUtil.drawDebugLine == nil or abs(arm.along) > W.ARM_NEAR then
        return
    end
    local GM = FieldWorkTaskGame
    local low = arm.up < 0
    local r, g, b = GM.sensorColor("bras", low)
    DebugUtil.drawDebugLine(arm.x, arm.y, arm.z, arm.edgeX, arm.edgeY, arm.edgeZ, r, g, b)
    GM.sensorLabel(root, "bras et caisse", arm.x, arm.y + 0.8, arm.z, FPArmSense.text(arm), "bras", low)
end

function W.tick(root)
    local A, K, GM = FPArmSense, FPCornerSense, FieldWorkTaskGame
    local combine = A.machineOf(root)
    if combine ~= nil then
        A.tick(combine)
    end
    local on = GM ~= nil and GM.sensorDebug ~= nil and GM.sensorDebug() == true
    local st = root.fpCorner
    if st ~= nil then
        st.drawn = on
    end
    if not on or root.fpCornerOff == true or raycastAll == nil then
        return
    end
    if FPScanSense ~= nil then
        FPScanSense.draw(root)
    end
    st = K.state(root)
    if not st.benne or not K.onField(st) or not K.measureStep(st) then
        return
    end
    W.draw(root)
    if combine ~= nil then
        local arm = A.read(root, combine)
        if arm ~= nil then
            W.drawArm(root, arm)
            A.log(root, arm)
        end
    end
end

local baseUpdate = ADTaskModule ~= nil and ADTaskModule.update or nil
if baseUpdate ~= nil then
    function ADTaskModule:update(dt, ...)
        baseUpdate(self, dt, ...)
        if self.activeTask ~= nil and self.vehicle ~= nil and not self.fpCornerViewOff then
            local ok, err = pcall(W.tick, self.vehicle)
            if not ok then
                self.fpCornerViewOff = true -- le dessin est coupé pour ce véhicule, ses capteurs restent
                print(string.format("[FP-Capteur] dessin des capteurs de la benne : erreur (%s)", tostring(err)))
            end
        end
    end
end

return W
