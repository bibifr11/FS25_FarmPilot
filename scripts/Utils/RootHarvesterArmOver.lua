-- ============================================================================================================
-- FarmPilot : RootHarvesterArmOver.lua
-- Arracheuses : le bras de vidage monte plus haut que sa butée du jeu quand la benne en a besoin.
--
-- D'où ça vient (27/12, 1.8.4.2, OptiTraxx, champ 27, 10:07:01) : AXIS_PIPE2 va de 0 à 25° et le bras sorti est déjà à
-- 25°, « encore 0.00 m possibles ». Dessous du bras à 3,72 m, benne de 4,00 m : la benne s'arrêtait derrière le bras. Sur
-- les autres arracheuses à bras (Ventor, Varitron, ZKIV, T540, Tiger 6S) le jeu laisse de la course pour monter.
--
-- Règle (toutes les arracheuses dont un élément du bras règle la hauteur, RootHarvesterArmTool.lua) :
-- - le bras monte d'abord avec sa course du jeu, comme avant ;
-- - à la butée, et seulement si la benne serait refusée (dessous du bras plus bas que la bande de la benne) : le dessous
--   du bras est relu sur ce qui sera vraiment au-dessus de la caisse (OVER_IN depuis le bout du bras, au lieu de
--   BELOW_IN : plus le bras est penché, plus les derniers centimètres comptés sont bas et loin de la caisse) ; s'il
--   manque encore de la hauteur, l'élément qui lève le plus continue au-delà, de ce qu'il manque, OVER_DEG au plus, et
--   jamais plus loin que l'angle où le dessous du bras est le plus haut (seekOver, RootHarvesterArmShape.lua) ;
-- - il redescend d'abord de ce qu'il a pris au-delà, puis comme avant : position de vidage, puis position d'origine ;
-- - la place de la benne se règle sur le bras monté (putOver, lu par ADRootArm.atPlacePose) : levé, il est plus court en
--   travers ;
-- - au-delà de la butée rien n'est envoyé aux autres joueurs (l'angle envoyé par le jeu s'arrête à la butée) : ils voient
--   le bras à sa butée.
--
-- Enveloppes posées au chargement : ADRootArm.newUnloader, findTools, raise, lower, giveRoom. Chargé par registerModes.lua après
-- RootHarvesterArm.lua.
-- ============================================================================================================

ADRootArm.OVER_DEG = 30     -- ° au-delà de la butée du jeu, au plus
ADRootArm.OVER_PROBES = 10  -- positions essayées au-delà : gardé tant que le bout du bras monte encore
ADRootArm.AIM_UP = 0.5      -- ° : angle visé atteint à ça près
ADRootArm.AIM_DOWN = 3      -- ° au-dessus de l'angle visé avant d'y redescendre

-- m vers la machine depuis le bout du bras, à la butée : bord de la caisse (INSIDE), écart de conduite, 5 cm
ADRootArm.OVER_IN = ADRootArm.INSIDE + ADRootArm.STRIP_WIDE + 0.05

local function log(fmt, ...)
    print(string.format("[FarmPilot Arracheuse] " .. fmt, ...))
end

local function nameOf(vehicle)
    return vehicle ~= nil and vehicle.getName ~= nil and tostring(vehicle:getName()) or "?"
end

local function angleOf(tool)
    local r = { getRotation(tool.t.node) }
    return r[tool.axis], r
end

local function put(tool, rot)
    local _, r = angleOf(tool)
    r[tool.axis] = rot
    setRotation(tool.t.node, r[1], r[2], r[3])
end

-- l'élément qui peut aller au-delà de sa butée ; nil : aucun
local function overTool(st)
    for _, tool in ipairs(st.tools) do
        if tool.more ~= nil then
            return tool
        end
    end
    return nil
end

-- angle pris au-delà de la butée (rad)
local function past(tool)
    return math.max(0, (angleOf(tool) - tool.up) * tool.dir)
end

-- à la butée, la benne serait refusée (la règle de ADRootArm.hold)
local function refused(st, under)
    local sure = st.hSure or st.hWide or st.hAll
    return st.solid == true and sure ~= nil and under < sure + ADRootArm.MIN_CLEAR
end

local baseNewUnloader = ADRootArm.newUnloader
function ADRootArm.newUnloader(combine, st, ...)
    st.belowIn, st.tUnder = nil, nil -- une autre benne : comptée comme avant tant qu'elle passe
    return baseNewUnloader(combine, st, ...)
end

local baseFindTools = ADRootArm.findTools
function ADRootArm.findTools(combine)
    local tools, notes = baseFindTools(combine)
    if Cylindered == nil or Cylindered.setToolRotation == nil then
        return tools, notes -- pas de quoi écarter la butée : comme avant
    end
    local tip, base = AutoDrive.getDischargeNode(combine), AutoDrive.getPipeRoot(combine)
    for _, tool in ipairs(tools) do
        local t = tool.t
        -- bras repris en main alors qu'il est encore au-delà : sa butée est sa position la plus haute du jeu
        tool.orig = math.min(math.max(tool.orig, t.rotMin), t.rotMax)
        tool.up = math.min(math.max(tool.up, t.rotMin), t.rotMax)
        local dir = math.abs(tool.up - t.rotMax) < 0.001 and 1 or (math.abs(tool.up - t.rotMin) < 0.001 and -1 or nil)
        if dir ~= nil then
            local cur = angleOf(tool)
            local function heightAt(rot)
                put(tool, rot)
                local _, y = localToLocal(tip, base, 0, 0, 0)
                return y
            end
            local high, more = heightAt(tool.up), nil
            for i = 1, ADRootArm.OVER_PROBES do
                local rot = tool.up + dir * math.rad(ADRootArm.OVER_DEG) * i / ADRootArm.OVER_PROBES
                local h = heightAt(rot)
                if h <= high then
                    break
                end
                high, more = h, rot
            end
            put(tool, cur)
            if more ~= nil then
                tool.dir, tool.more = dir, more
                return tools, string.format("%s ; %s peut dépasser sa butée de %.0f° si la benne en a besoin", notes, tool.label, math.deg(math.abs(more - tool.up)))
            end
        end
    end
    return tools, notes
end

-- un pas vers target, de reach radians au plus, butée du jeu écartée le temps du pas ; vrai s'il a bougé
local function stepOver(combine, tool, target, dt, reach)
    local t = tool.t
    local cur = angleOf(tool)
    local diff = target - cur
    if math.abs(diff) < 0.0005 then
        return false
    end
    if combine.getIsMovingToolActive ~= nil then
        local ok, active = pcall(combine.getIsMovingToolActive, combine, t)
        if ok and active == false then
            return false, true
        end
    end
    local step = math.min(tool.speed * dt, reach or math.huge, math.abs(diff))
    if step < 0.0002 then
        step = math.min(0.0002, math.abs(diff)) -- le jeu ne compte pas un pas de moins de 0,0001
    end
    local low, high = t.rotMin, t.rotMax
    t.rotMin, t.rotMax = math.min(low, tool.more), math.max(high, tool.more)
    local ok, err = pcall(Cylindered.setToolRotation, combine, t, nil, 0, diff > 0 and step or -step)
    t.rotMin, t.rotMax = low, high
    if not ok then
        tool.more = nil -- fonction du jeu impossible : le bras s'arrête à sa butée, comme avant
        put(tool, tool.up)
        log("%s : bras au-delà de sa butée impossible (%s)", nameOf(combine), tostring(err))
        return false
    end
    pcall(Cylindered.setDirty, combine, t) -- vérins et pièces qui suivent le bras
    return true
end

-- [FP place-bras-au-vidage] angle visé au-delà de la butée : relu à chaque mesure du dessous du bras tant qu'il n'est pas
-- atteint, puis gardé (le bras ne fait pas de va-et-vient) ; nil : le bras y est, rien à monter
local function aimOver(combine, st, tool)
    local a = st.aim
    if a == nil or a.belowIn ~= st.belowIn or math.abs(a.need - st.need) > ADRootArm.DEADBAND or (not a.done and a.t ~= st.tUnder) then
        local cur = angleOf(tool)
        a = { belowIn = st.belowIn, need = st.need, t = st.tUnder, rot = ADRootArm.seekOver(combine, st, tool, st.need, put) }
        put(tool, cur)
        st.aim = a
    end
    local gap = math.deg((a.rot - angleOf(tool)) * tool.dir)
    if gap < ADRootArm.AIM_UP and gap > -ADRootArm.AIM_DOWN then
        a.done = true
        return nil
    end
    return a.rot
end

local baseRaise = ADRootArm.raise
function ADRootArm.raise(combine, st, dt, missing)
    local tool = overTool(st)
    if tool == nil or past(tool) < 0.0005 then
        local moved, atTop = baseRaise(combine, st, dt, missing)
        if moved or tool == nil or st.frozen or not refused(st, st.under) then
            return moved, atTop
        end
        if st.belowIn == nil then
            st.belowIn, st.tUnder = ADRootArm.OVER_IN, nil -- relu à l'image suivante, avant de décider
            return true, false
        end
        if aimOver(combine, st, tool) == nil then
            return moved, atTop -- au-delà, le dessous du bras ne serait pas plus haut
        end
        if st.overSaid ~= st.root then
            st.overSaid = st.root
            log("%s : bras à la butée du jeu (%.0f°), dessous à %.2f m, %.2f m voulus pour la benne %s : il monte au-delà", nameOf(combine),
                math.deg(tool.up), st.under, st.need or 0, nameOf(st.root))
        end
    end
    local aim = aimOver(combine, st, tool)
    if aim == nil then
        st.frozen = false
        return false, true
    end
    local moved, held = stepOver(combine, tool, aim, dt, missing ~= nil and missing / tool.gain or nil)
    st.frozen = held == true
    return moved, not moved
end

local baseLower = ADRootArm.lower
function ADRootArm.lower(combine, st, dt, excess)
    local tool = overTool(st)
    if tool ~= nil and past(tool) >= 0.0005 then
        return (stepOver(combine, tool, tool.up, dt, excess ~= nil and excess / tool.gain or nil))
    end
    return baseLower(combine, st, dt, excess)
end

-- [FP place-bras-au-vidage] au-delà de la butée la benne ne s'écarte pas (ADRootArm.giveRoom mettrait la buse au bord de
-- la caisse ou avant, la récolte tomberait à côté) : elle garde sa place, buse INSIDE dans la caisse. Encore trop bas :
-- écart de conduite compté END_LESS de moins, une fois ; sinon la benne est refusée
local baseGiveRoom = ADRootArm.giveRoom
function ADRootArm.giveRoom(combine, st)
    if st.belowIn == nil then
        return baseGiveRoom(combine, st)
    end
    if st.phase ~= "arrive" or st.leaving or st.belowIn < ADRootArm.OVER_IN - 0.001 then
        return false
    end
    st.belowIn, st.tUnder = ADRootArm.OVER_IN - ADRootArm.END_LESS, nil
    return true
end

-- place de la benne (ADRootArm.atPlacePose, tous les éléments essayés à leur plus haut du jeu) : l'élément est mis au-delà
-- de sa butée, de ce qu'il faut pour need, si la benne serait refusée sans cela
function ADRootArm.putOver(combine, st, need)
    local tool = overTool(st)
    if tool ~= nil and st.belowIn ~= nil and refused(st, ADRootArm.underNow(combine, st)) then
        ADRootArm.seekOver(combine, st, tool, need, put)
    end
end
