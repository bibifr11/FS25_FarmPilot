-- ============================================================================================================
-- FarmPilot : FieldPlanManeuverKinematics.lua
-- Manœuvres de bout de rang, partie 2 : l'ATTELAGE. Modèle du tracteur et de son outil (porté, semi-porté ou
-- traîné) et simulation de la trajectoire de l'outil le long d'un tracé, pour en tirer l'enveloppe balayée.
-- 17/11/2026
--
-- Règles appliquées :
-- - pur calcul, déterministe ;
-- - géométrie d'attelage comme FPToolProfile : attelage à h m derrière l'essieu arrière du tracteur, essieu de
--   l'outil à L m derrière l'attelage ; repères avant / arrière de l'outil comptés depuis le tracteur, attelage droit ;
-- - outil porté : solidaire du tracteur ; décalage latéral de l'outil (ctx.offsetX, + = gauche) pris en compte ;
-- - outil traîné / semi-porté : en avant, l'essieu de l'outil est tiré vers l'attelage (modèle de remorque) ;
--   en arrière, recul GUIDÉ par l'angle d'attelage : seulement en ligne droite et seulement si l'outil est aligné
--   au départ du recul (sinon le tracé est refusé) ; l'outil reste alors dans l'axe ;
-- - angle d'attelage plafonné (60° traîné, 45° semi-porté, comme FPToolProfile) : au-delà, tracé refusé.
--
-- Branché par : FieldPlanManeuverCheck.lua et FieldPlanManeuverCatalog.lua (table globale FPManeuverKinematics).
-- ============================================================================================================

FPManeuverKinematics = {}
local K = FPManeuverKinematics

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
K.TRACTOR_FRONT = 3.5      -- m devant l'essieu arrière (capot, masse avant)
K.TRACTOR_REAR = 1.0       -- m derrière l'essieu arrière
K.TRACTOR_WIDTH = 2.8      -- m
K.TOOL_DEFAULT_LEN = 2.0   -- m, outil sans repères connus
K.MAX_ANGLE = { traine = math.rad(60), semiporte = math.rad(45) }
-- (04/12) en vigne, pulvé semi-porté au pas : demi-tour à fond mesuré à 55° d'attelage sans contact
K.VINE_MAX_ANGLE = math.rad(60)
K.ALIGN_TOL = math.rad(6)  -- écart d'attelage toléré au départ d'un recul
K.REV_CURVE_MAX = math.rad(40) -- [FP Vigne-Y 1.6.5.8] recul braqué d'un outil traîné (Y en vigne) : attelage au plus
K.REV_CURVE_MARGIN = math.rad(5) -- [FP Vigne-Y 1.6.5.8] et 5° sous l'angle maxi de l'outil
K.ALIGN_K = 3.0            -- longueur d'alignement = ALIGN_K x (h + L) + ALIGN_EXTRA
K.ALIGN_EXTRA = 1.0
K.EDGE_STEP = 2.0          -- m, pas des points de contrôle le long des bords de l'outil

local sqrt, abs, max = math.sqrt, math.abs, math.max
local cos, sin, atan2 = math.cos, math.sin, math.atan2

local function wrap(a)
    local r = (a + math.pi) % (2 * math.pi)
    if r < 0 then
        r = r + 2 * math.pi
    end
    return r - math.pi
end
K.wrap = wrap

-- ------------------------------------------------------------------------------------------------------------
-- Modèle d'attelage
-- ------------------------------------------------------------------------------------------------------------
-- ctx : width, frontMarker, backMarker, hitch = { kind, h, L }, tractor = { front, rear, width } (facultatif)
function K.model(ctx)
    local hitch = ctx.hitch or {}
    local kind = hitch.kind or "porte"
    if kind == "semi-porte" then
        kind = "semiporte"
    end
    if kind ~= "traine" and kind ~= "semiporte" then
        kind = "porte"
    end
    local h = max(0, tonumber(hitch.h) or 0)
    local L = max(0, tonumber(hitch.L) or 0)
    if kind ~= "porte" and L < 0.5 then
        kind = "porte"
    end
    local fm, bm = ctx.frontMarker, ctx.backMarker
    local zc, len
    if type(fm) == "number" and type(bm) == "number" and fm > bm + 0.1 then
        zc, len = (fm + bm) / 2, fm - bm
    elseif kind == "porte" then
        zc, len = -K.TRACTOR_REAR - K.TOOL_DEFAULT_LEN / 2, K.TOOL_DEFAULT_LEN
    else
        zc, len = -(h + L), K.TOOL_DEFAULT_LEN
    end
    local tr = ctx.tractor or {}
    local m = {
        kind = kind,
        trailed = kind ~= "porte",
        h = h,
        L = L,
        width = ctx.width,
        -- (17/11) encombrement physique de l'outil (épandeur à disques : machine étroite, travail large) : sorties du
        -- champ et culture contrôlées à cette largeur ; la largeur de travail ne sert qu'au recouvrement
        bodyWidth = (type(hitch.bodyWidth) == "number" and hitch.bodyWidth > 0.1 and hitch.bodyWidth < ctx.width) and hitch.bodyWidth or ctx.width,
        toolLen = len,
        -- distance tracteur -> centre de l'outil, attelage droit (positive = outil derrière)
        a = -zc,
        -- centre de l'outil compté depuis l'essieu de l'outil traîné, le long de son axe
        zTool = zc + h + L,
        maxAngle = (ctx.vineRows ~= nil and kind ~= "porte") and max(K.MAX_ANGLE[kind], K.VINE_MAX_ANGLE) or K.MAX_ANGLE[kind],
        -- décalage latéral de l'outil (+ = à gauche du véhicule), comme offsetX du profil
        ox = tonumber(ctx.offsetX) or 0,
        -- (02/12 soir) outil de côté hors de la ligne (prétailleuse : brosses sur le rang, à sideX du centre, + = gauche) :
        -- encombrement contrôlé dans les manœuvres, sans changer la ligne du tracteur
        sideX = tonumber(ctx.sideToolX),
        sideW = tonumber(ctx.sideToolW) or 0.6,
        tf = tr.front or K.TRACTOR_FRONT,
        trr = max(tr.rear or K.TRACTOR_REAR, kind ~= "porte" and h or 0),
        tw = tr.width or K.TRACTOR_WIDTH,
    }
    if kind == "porte" and zc - len / 2 > 0 and tr.front == nil then
        -- outil devant (coupe de moissonneuse) : la machine s'arrête derrière lui
        m.tf = math.min(m.tf, zc - len / 2)
    end
    m.align = m.trailed and (K.ALIGN_K * (h + L) + K.ALIGN_EXTRA) or 0
    return m
end

-- ------------------------------------------------------------------------------------------------------------
-- Simulation le long des points d'un tracé (S.integrate) : pose du tracteur, de l'outil, angle d'attelage
-- ------------------------------------------------------------------------------------------------------------
-- renvoie poses = { { x, z, h, reverse, tx, tz, th (outil), gamma } }, raison du refus ou nil
function K.simulate(m, pts)
    local poses = {}
    local reason = nil
    local p0 = pts[1]
    local Tx, Tz -- essieu de l'outil traîné
    if m.trailed then
        local hx, hz = p0.x - m.h * cos(p0.h), p0.z - m.h * sin(p0.h)
        Tx, Tz = hx - m.L * cos(p0.h), hz - m.L * sin(p0.h)
    end
    local prevRev = false
    for i, p in ipairs(pts) do
        local th, tx, tz, gamma
        if not m.trailed then
            th = p.h
            tx = p.x - m.a * cos(p.h) + m.ox * sin(p.h)
            tz = p.z - m.a * sin(p.h) - m.ox * cos(p.h)
            gamma = 0
        else
            local hx, hz = p.x - m.h * cos(p.h), p.z - m.h * sin(p.h)
            -- [FP-DEBUT Vigne-Y 1.6.5.8] (5/12 : Y de bout de rang avec recul braqué, refait sur le trajet de
            -- l'outil) recul en courbe voulu (morceau marqué revCurve) : la conduite guide l'outil sur son trajet
            -- (F.steerReverseTrailed) ; l'angle d'attelage va vers sa valeur d'équilibre sur la courbe du tracteur
            -- (sin g - h k cos g = k L) en une longueur d'attelage environ. Refusé si cette valeur n'existe pas ou si
            -- l'attelage dépasse REV_CURVE_MAX (et l'angle maxi de l'outil moins REV_CURVE_MARGIN).
            if i > 1 and p.reverse and p.revCurve then
                local q = pts[i - 1]
                local ds = sqrt((p.x - q.x) ^ 2 + (p.z - q.z) ^ 2)
                local g0 = wrap(q.h - atan2(q.z - m.h * sin(q.h) - Tz, q.x - m.h * cos(q.h) - Tx))
                local gs = nil
                if ds > 1e-6 then
                    local kap = wrap(p.h - q.h) / (-ds)
                    local hk = m.h * kap
                    local den = sqrt(1 + hk * hk)
                    local sv = kap * m.L / den
                    if abs(sv) <= 1 then
                        gs = math.asin(sv) + math.atan(hk)
                    end
                end
                if gs == nil then
                    if reason == nil and ds > 1e-6 then
                        reason = "recul braque : courbe trop serree pour l'outil"
                    end
                    gs = g0
                end
                local g = gs + (g0 - gs) * math.exp(-ds / max(m.L, 0.5))
                local lim = K.REV_CURVE_MAX
                if m.maxAngle ~= nil then
                    lim = math.min(lim, m.maxAngle - K.REV_CURVE_MARGIN)
                end
                if abs(g) > lim and reason == nil then
                    reason = "recul braque : attelage trop ouvert"
                end
                local tth = p.h - g
                Tx, Tz = hx - m.L * cos(tth), hz - m.L * sin(tth)
            -- [FP-FIN Vigne-Y 1.6.5.8]
            elseif i > 1 and p.reverse then
                local q = pts[i - 1]
                if abs(wrap(p.h - q.h)) > 1e-4 and reason == nil then
                    reason = "recul en courbe avec outil traine"
                end
                if not prevRev then
                    local phi = atan2(hz - Tz, hx - Tx)
                    if abs(wrap(q.h - phi)) > K.ALIGN_TOL and reason == nil then
                        reason = "outil pas aligne avant le recul"
                    end
                end
                -- recul guidé : l'outil reste dans l'axe du tracteur
                Tx, Tz = hx - m.L * cos(p.h), hz - m.L * sin(p.h)
            elseif i > 1 then
                local dx, dz = hx - Tx, hz - Tz
                local d = sqrt(dx * dx + dz * dz)
                if d > 1e-9 then
                    Tx, Tz = hx - m.L * dx / d, hz - m.L * dz / d
                end
            end
            th = atan2(hz - Tz, hx - Tx)
            gamma = wrap(p.h - th)
            if m.maxAngle ~= nil and abs(gamma) > m.maxAngle and reason == nil then
                reason = "angle d'attelage trop grand"
            end
            tx = Tx + m.zTool * cos(th) + m.ox * sin(th)
            tz = Tz + m.zTool * sin(th) - m.ox * cos(th)
        end
        if i > 1 then
            prevRev = p.reverse
        end
        poses[i] = { x = p.x, z = p.z, h = p.h, reverse = p.reverse, tx = tx, tz = tz, th = th, gamma = gamma,
            hx = m.trailed and (p.x - m.h * cos(p.h)) or nil, hz = m.trailed and (p.z - m.h * sin(p.h)) or nil }
    end
    return poses, reason
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppe : rectangles du tracteur et de l'outil, et points de contrôle
-- ------------------------------------------------------------------------------------------------------------
local function rect(cx, cz, h, front, rear, halfW)
    local c, s = cos(h), sin(h)
    local lx, lz = -s, c
    return {
        { x = cx + front * c + halfW * lx, z = cz + front * s + halfW * lz },
        { x = cx + front * c - halfW * lx, z = cz + front * s - halfW * lz },
        { x = cx - rear * c - halfW * lx, z = cz - rear * s - halfW * lz },
        { x = cx - rear * c + halfW * lx, z = cz - rear * s + halfW * lz },
    }
end

function K.tractorRect(m, pose)
    return rect(pose.x, pose.z, pose.h, m.tf, m.trr, m.tw / 2)
end

-- shrink : retrait sur tous les côtés (tolérance de contrôle : l'outil peut déborder un peu sur le bord herbeux)
function K.toolRect(m, pose, shrink)
    shrink = shrink or 0
    local half = max(0.1, (m.bodyWidth or m.width) / 2 - shrink)
    local hl = max(0.1, m.toolLen / 2 - shrink)
    return rect(pose.tx, pose.tz, pose.th, hl, hl, half)
end

-- points de contrôle d'une pose, dans des tableaux plats réutilisés (petits PC : aucune table créée) :
-- xs, zs = coordonnées, tool = true pour un point de l'outil ; renvoie le nombre de points
function K.samples(m, pose, shrink, xs, zs, tool)
    local n = 0
    -- tracteur : 4 coins + milieu de l'avant
    local c, s = cos(pose.h), sin(pose.h)
    local hw = m.tw / 2
    local fx, fz = pose.x + m.tf * c, pose.z + m.tf * s
    local bx, bz = pose.x - m.trr * c, pose.z - m.trr * s
    local lx, lz = -s * hw, c * hw
    xs[1], zs[1], tool[1] = fx + lx, fz + lz, false
    xs[2], zs[2], tool[2] = fx - lx, fz - lz, false
    xs[3], zs[3], tool[3] = bx - lx, bz - lz, false
    xs[4], zs[4], tool[4] = bx + lx, bz + lz, false
    xs[5], zs[5], tool[5] = fx, fz, false
    n = 5
    if pose.hx ~= nil then
        n = 6
        xs[6], zs[6], tool[6] = pose.hx, pose.hz, false
    end
    -- outil : points le long de l'avant et de l'arrière de son rectangle réduit
    shrink = shrink or 0
    local half = max(0.1, (m.bodyWidth or m.width) / 2 - shrink)
    local hl = max(0.1, m.toolLen / 2 - shrink)
    c, s = cos(pose.th), sin(pose.th)
    local k = max(1, math.ceil(2 * half / K.EDGE_STEP))
    for _, sg in ipairs({ 1, -1 }) do
        local ex, ez = pose.tx + sg * hl * c, pose.tz + sg * hl * s
        for j = 0, k do
            local v = -half + 2 * half * j / k
            n = n + 1
            xs[n], zs[n], tool[n] = ex - s * v, ez + c * v, true
        end
    end
    if m.sideX ~= nil then
        -- outil de côté (prétailleuse) : 4 coins + milieu, marqués "side"
        local sw = max(0.1, m.sideW / 2 - shrink)
        local cx, cz = pose.tx - s * m.sideX, pose.tz + c * m.sideX
        for _, p in ipairs({ { hl, sw }, { hl, -sw }, { -hl, sw }, { -hl, -sw }, { 0, 0 } }) do
            n = n + 1
            xs[n], zs[n], tool[n] = cx + p[1] * c - s * p[2], cz + p[1] * s + c * p[2], "side"
        end
    end
    return n
end

return K
