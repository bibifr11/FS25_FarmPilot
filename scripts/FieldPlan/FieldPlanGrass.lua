-- ============================================================================================================
-- FarmPilot : FieldPlanGrass.lua
-- Générateur de champ : outils d'herbe (faucheuse, faneuse, andaineur), fiche de l'outil et plan.
-- 17/11/2026.
--
-- Règles appliquées :
-- - Faucheuse, faneuse, andaineur : type de travail « herbe » (jamais « recolte » : la récolte ne les prend pas),
--   fourrières d'abord puis les lignes.
-- - Faucheuses combinées (avant + arrière, papillon) : largeur TOTALE = enveloppe des bandes fauchées (un trou entre
--   deux bandes est signalé) ; décalage = milieu de l'enveloppe. Point suivi = l'outil le plus en arrière, recalé
--   sur le milieu de l'enveloppe ; baisse avancée de la distance avant -> arrière (lowerAhead) : la faucheuse avant
--   coupe dès le début de la ligne, l'arrière jusqu'au bout (les deux mordent sur la fourrière déjà fauchée).
-- - Andaineur : côté de l'andain lu sur les zones de dépôt du jeu (dropWindrowWorkAreaIndex) : « centre », « gauche »
--   ou « droite ». Latéral : les tours de fourrière posent l'andain vers l'intérieur du champ (sens des tours), et
--   chaque bloc de lignes est attaqué pour que l'andain tombe du côté des lignes pas encore faites (la ligne
--   suivante le reprend : un andain toutes les deux lignes, aucun andain seul sur la fourrière). Centré : rien ne
--   change.
-- - Culture debout (standingCrop) : seulement sous la faucheuse ; faneuse, andaineur, rouleau, broyeur : aucune
--   culture debout à protéger, les manœuvres du plan peuvent passer partout dans le champ (jamais dehors).
-- - Calcul pur pour la partie plan (aucun appel au jeu, testable hors jeu).
--
-- Branché par : FieldPlanToolProfile.lua (FPToolProfile.read, une ligne : FPPlanGrass.adjustProfile),
-- FieldPlanGenerator.lua (sens des tours et côté de l'andain), FieldPlanOrder.lua (orderBlocks : coin d'attaque
-- permis). Chargé par register.lua avec les fichiers FieldPlan.
-- ============================================================================================================

FPPlanGrass = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
FPPlanGrass.GAP_TOL = 0.3        -- m : écart toléré entre deux bandes d'outils combinés
FPPlanGrass.CENTER_MIN = 0.75    -- m : andain à moins de ça du milieu (ou de CENTER_SHARE x largeur) = centré
FPPlanGrass.CENTER_SHARE = 0.2

-- ------------------------------------------------------------------------------------------------------------
-- Outils
-- ------------------------------------------------------------------------------------------------------------
local function round(v, step)
    return math.floor(v / step + 0.5) * step
end

local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end

local function nameOf(o)
    if o ~= nil and o.getFullName ~= nil then
        local ok, n = pcall(o.getFullName, o)
        if ok and n ~= nil then
            return tostring(n)
        end
    end
    return tostring(o ~= nil and o.configFileName or "?")
end

-- ------------------------------------------------------------------------------------------------------------
-- Fiche de l'outil : faucheuses combinées
-- ------------------------------------------------------------------------------------------------------------
-- measures = { { width, offsetX, front, back, object }, ... } (repère du tracteur, x + = gauche)
-- -> { lo, hi, gaps (m de trou au total), rear (mesure la plus en arrière), front (repère avant le plus en avant) }
function FPPlanGrass.envelope(measures)
    local list = {}
    for i, m in ipairs(measures) do
        list[i] = { lo = m.offsetX - m.width / 2, hi = m.offsetX + m.width / 2 }
    end
    table.sort(list, function(a, b)
        return a.lo < b.lo
    end)
    local lo, hi, gaps = list[1].lo, list[1].hi, 0
    for i = 2, #list do
        if list[i].lo > hi + FPPlanGrass.GAP_TOL then
            gaps = gaps + list[i].lo - hi
        end
        hi = math.max(hi, list[i].hi)
    end
    local rear, front = measures[1], measures[1].front
    for _, m in ipairs(measures) do
        if m.back < rear.back - 1e-6 or (math.abs(m.back - rear.back) <= 1e-6 and m.front < rear.front) then
            rear = m
        end
        front = math.max(front, m.front)
    end
    return { lo = lo, hi = hi, gaps = gaps, rear = rear, front = front }
end

local function combine(profile, info)
    local measures = info.measures
    local env = FPPlanGrass.envelope(measures)
    local center = (env.lo + env.hi) / 2
    local rear = env.rear
    -- la note « largeur max retenue » ne vaut plus : largeur totale
    local notes = profile.notes or {}
    for i = #notes, 1, -1 do
        if string.find(notes[i], "largeur max retenue", 1, true) ~= nil then
            table.remove(notes, i)
        end
    end
    profile.width = round(env.hi - env.lo, 0.1)
    profile.offsetX = round(center, 0.1)
    profile.frontMarker = round(rear.front, 0.1)
    profile.backMarker = round(rear.back, 0.1)
    profile.lowerAhead = round(math.max(0, env.front - rear.front), 0.1)
    profile.followObject = rear.object
    profile.followShiftX = round(center - rear.offsetX, 0.01)
    if info.vehicle ~= nil and info.chains ~= nil and FPToolProfile ~= nil and FPToolProfile.hitchOf ~= nil and rear.object ~= nil then
        local ok, hitch = pcall(FPToolProfile.hitchOf, info.vehicle, rear.object, info.chains)
        if ok and hitch ~= nil then
            profile.hitch = hitch
        end
    end
    local parts = {}
    for _, m in ipairs(measures) do
        parts[#parts + 1] = string.format("%s %.1f m (%.1f)", nameOf(m.object), m.width, m.offsetX)
    end
    notes[#notes + 1] = string.format("outils combines (%s) : largeur totale %.1f m, decalage %.1f, suivi sur %s, baisse %.1f m plus tot",
        table.concat(parts, ", "), profile.width, profile.offsetX, nameOf(rear.object), profile.lowerAhead)
    if env.gaps > 0 then
        notes[#notes + 1] = string.format("ATTENTION trou de %.1f m entre les bandes des outils combines", env.gaps)
    end
    profile.notes = notes
end

-- ------------------------------------------------------------------------------------------------------------
-- Fiche de l'outil : côté de l'andain
-- ------------------------------------------------------------------------------------------------------------
-- milieu d'une zone de travail (parallélogramme start / width / height du jeu : milieu de width et height)
local function areaX(wa, ref, localXZ)
    local xw = localXZ(wa.width, ref)
    local xh = localXZ(wa.height, ref)
    if xw ~= nil and xh ~= nil then
        return (xw + xh) / 2
    end
    return localXZ(wa.start, ref)
end

-- « centre », « gauche » ou « droite » et l'écart (m, + = gauche) de l'andain au milieu du travail ; nil sans andaineur
function FPPlanGrass.windrowSide(work, ref, localXZ, centerX, width)
    for _, o in ipairs(work) do
        local spec = o.spec_workArea
        if o.spec_windrower ~= nil and spec ~= nil and type(spec.workAreas) == "table" then
            local sum, n = 0, 0
            for _, wa in ipairs(spec.workAreas) do
                local idx = wa.dropWindrowWorkAreaIndex
                local drop = idx ~= nil and spec.workAreas[idx] or nil
                if drop ~= nil and drop ~= wa then
                    local x = areaX(drop, ref, localXZ)
                    if x ~= nil then
                        sum, n = sum + x, n + 1
                    end
                end
            end
            if n > 0 then
                local d = sum / n - (centerX or 0)
                local lim = math.max(FPPlanGrass.CENTER_MIN, FPPlanGrass.CENTER_SHARE * (width or 0))
                if math.abs(d) <= lim then
                    return "centre", d
                end
                return d > 0 and "gauche" or "droite", d
            end
            return "centre", 0
        end
    end
    return nil, nil
end

-- (FPToolProfile.read) info = { measures, work, ref, vehicle, chains, localXZ }
function FPPlanGrass.adjustProfile(profile, info)
    if profile == nil or info == nil then
        return
    end
    if profile.kind == "rouleau" or profile.kind == "broyeur" or profile.kind == "taille" then
        profile.standingCrop = false
        return
    end
    if profile.kind ~= "herbe" then
        return
    end
    -- herbe debout seulement pour la faucheuse (faneuse, andaineur : herbe déjà coupée)
    local mower = false
    for _, o in ipairs(info.work or {}) do
        if o.spec_mower ~= nil then
            mower = true
        end
    end
    profile.standingCrop = mower
    if info.measures ~= nil and #info.measures > 1 then
        combine(profile, info)
    end
    if info.work ~= nil and info.localXZ ~= nil then
        local side, d = FPPlanGrass.windrowSide(info.work, info.ref, info.localXZ, profile.offsetX, profile.width)
        if side ~= nil then
            profile.windrowSide = side
            profile.windrowX = round(d, 0.1)
            trace("outil %s : andain %s (%.1f m du milieu)", tostring(profile.toolId), side, d)
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Plan : sens des tours, coin d'attaque des blocs
-- ------------------------------------------------------------------------------------------------------------
-- côté retenu par le plan : « gauche » / « droite » (andaineur latéral), sinon nil
function FPPlanGrass.side(value)
    if value == "gauche" or value == "droite" then
        return value
    end
    return nil
end

-- sens des tours de fourrière (true = sens horaire du générateur : intérieur du champ à DROITE du véhicule) pour un
-- andain posé vers l'intérieur ; nil = sens par défaut
function FPPlanGrass.clockwise(side)
    side = FPPlanGrass.side(side)
    if side == nil then
        return nil
    end
    return side == "droite"
end

-- passes d'un bloc attaqué par le coin e (FPPlanOrder.traverse) : l'andain de la première ligne tombe du côté des
-- lignes suivantes ; vrai aussi pour un bloc d'une seule ligne
function FPPlanGrass.entryAllowed(list, side)
    side = FPPlanGrass.side(side)
    if side == nil or list == nil or #list < 2 then
        return true
    end
    local a, b = list[1].a, list[1].b
    local hx, hz = b.x - a.x, b.z - a.z
    local L = math.sqrt(hx * hx + hz * hz)
    if L < 1e-6 then
        return true
    end
    hx, hz = hx / L, hz / L
    -- gauche du véhicule (x vers l'est, z vers le sud) : (hz, -hx)
    local lx, lz = hz, -hx
    local n = list[2]
    local sx = (n.a.x + n.b.x) / 2 - (a.x + b.x) / 2
    local sz = (n.a.z + n.b.z) / 2 - (a.z + b.z) / 2
    local sign = side == "gauche" and 1 or -1
    return sign * (lx * sx + lz * sz) > 0
end

-- ------------------------------------------------------------------------------------------------------------
-- Plan : sortie du rouleau (finishAtEntry)
-- ------------------------------------------------------------------------------------------------------------
FPPlanGrass.EXIT_STEP = 1.5   -- m entre deux points de la sortie
FPPlanGrass.EXIT_BAND = 0.5   -- m : la sortie peut frôler le contour de ça au plus

-- sortie roulante : courbe lisse (Dubins au rayon du plan) du bout du dernier passage (sens de marche gardé)
-- jusqu'à l'entrée, en arrivant face à l'extérieur du champ ; le rouleau la suit baissé sans à-coups (un outil
-- traîné ne sait pas suivre un angle droit). nil si elle sort du champ (la liaison par la fourrière reste alors).
-- wps = points déjà posés (au moins 2), entry sur le contour ; renvoie les points après le dernier point posé
function FPPlanGrass.exitPath(boundary, wps, entry, radius)
    local G = FPPlanGeometry
    local n = #wps
    if G == nil or G.dubins == nil or boundary == nil or entry == nil or n < 2 then
        return nil
    end
    local last, prev = wps[n], wps[n - 1]
    if G.dist(last, entry) < 1 then
        return nil
    end
    local h0 = G.heading(prev, last)
    -- face à l'extérieur : normale du morceau de contour sous l'entrée, côté hors du champ
    local i = G.project(boundary, entry.x, entry.z)
    local a, b = boundary[i or 1], boundary[(i or 1) % #boundary + 1]
    local dx, dz = b.x - a.x, b.z - a.z
    local L = math.sqrt(dx * dx + dz * dz)
    if L < 1e-6 then
        return nil
    end
    local nx, nz = -dz / L, dx / L
    if G.inside(boundary, entry.x + nx, entry.z + nz) then
        nx, nz = -nx, -nz
    end
    -- arrivée face à l'extérieur, sinon en biais, sinon le long du bord : la plus courte qui reste dans le champ
    local out = math.atan2(nz, nx)
    local best, bestLen = nil, math.huge
    for _, dh in ipairs({ 0, math.pi / 4, -math.pi / 4, math.pi / 2, -math.pi / 2 }) do
        local pts, len = G.dubins(last, h0, entry, out + dh, radius, FPPlanGrass.EXIT_STEP)
        local ok = pts ~= nil and #pts >= 2 and len ~= nil and len < bestLen
        if ok then
            for _, p in ipairs(pts) do
                if not G.inside(boundary, p.x, p.z) and G.distToPoly(boundary, p.x, p.z, true) > FPPlanGrass.EXIT_BAND then
                    ok = false
                    break
                end
            end
        end
        if ok then
            best, bestLen = pts, len
        end
        if best ~= nil and dh == 0 then
            break -- face à l'extérieur possible : gardée
        end
    end
    return best
end

return FPPlanGrass
