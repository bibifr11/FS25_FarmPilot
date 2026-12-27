-- [morceau] Vine : vigne, recul au piquet et entrée de couloir. Suite de FieldWorkTaskObstacle.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskObstacle -- [morceau]
local F, T, log = fpp.F, fpp.T, fpp.log -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Détection
-- ------------------------------------------------------------------------------------------------------------
-- (02/12 soir) rayon des manœuvres recalculées : en vigne, outil porté, braquage à fond du tracteur + FPPlanVines.TURN_MARGIN
-- (comme le plan) ; ailleurs le rayon du profil
T.VINE_TRAILED_MARGIN = 0.75 -- m : vigne, outil traîné : braquage du tracteur + 0,75 m (3,3 -> 4,05 m, trace à la main ≈ 4 m)
function T:vineTurnRadius(p)
    local r0 = tonumber(p.tractorRadius)
    -- (05/12 11h32, vigne 249, Mercury traîné : demi-tour fait à la main en une passe au braquage du tracteur, rayon
    -- mesuré sur la trace ≈ 4 m au lieu des 5,8 m de l'outil ; rayon des traces validé 11h36) vigne : outil traîné
    -- aussi au braquage du tracteur + TURN_MARGIN ; l'angle d'attelage est contrôlé par la simulation du catalogue
    if self.opts ~= nil and self.opts.vineRows ~= nil and FPPlanVines ~= nil and FPPlanVines.TURN_MARGIN ~= nil and r0 ~= nil and r0 > 0 then
        -- (05/12 12h05 : « les demi-tours sont pris un peu trop serrés », outil traîné) marge VINE_TRAILED_MARGIN
        local margin = (p.hitch ~= nil and p.hitch.kind ~= nil and p.hitch.kind ~= "porte") and T.VINE_TRAILED_MARGIN or FPPlanVines.TURN_MARGIN
        return math.min(p.turnRadius or math.huge, r0 + margin)
    end
    -- [FP manoeuvre-braquage-reel] arracheuse : rayon réel mesuré s'il est plus grand que la fiche
    if self.realTurnRadius ~= nil and ADFieldWorkMode ~= nil and ADFieldWorkMode.isRootHarvester ~= nil
        and ADFieldWorkMode.isRootHarvester(self.vehicle, false) then
        -- [FP-DEBUT arracheuse-demi-tour-large] demi-tour plus large que le braquage maxi : ROOT_TURN_MARGIN m de plus
        -- (machine longue : manœuvre en proportion, roues jamais en butée, suivi plus juste)
        local r = self:realTurnRadius(p.turnRadius)
        if r ~= nil and T.ROOT_TURN_MARGIN > 0 then
            local wide = r + T.ROOT_TURN_MARGIN
            if self.rootWideLogged ~= wide then
                self.rootWideLogged = wide
                log("%s : arracheuse : demi-tour calculé au rayon %.1f m (braquage %.1f m + %.1f m)", self:name(), wide, r, T.ROOT_TURN_MARGIN)
            end
            return wide
        end
        -- [FP-FIN arracheuse-demi-tour-large]
        return r
    end
    return p.turnRadius
end
T.ROOT_TURN_MARGIN = 1.5 -- [FP arracheuse-demi-tour-large] m ajoutés au rayon des manœuvres du catalogue de l'arracheuse


-- [FP-DEBUT Vigne-recul-au-piquet]
-- (05/12 11h31, vigne 249 : « ta première chose quand tu as le signal de bout de vigne c'est de reculer droit pour
-- que le piquet de vigne soit entre les roues AV et AR, de là tu peux calculer ton demi-tour ») vigne : au repère de
-- bout de ligne, recul tout droit dans l'axe du couloir fini jusqu'au milieu de l'empattement au dernier piquet
-- (fin de la passe), puis demi-tour calculé sur place depuis cette pose
T.VINE_STAKE_BACK_MIN = 0.3 -- m : en dessous, pas de recul
T.VINE_STAKE_BACK_MAX = 12  -- m : recul au plus
function T:vineBackToStake(b0)
    if self.opts == nil or self.opts.vineRows == nil then
        return false
    end
    -- (05/12 11h37) tous les outils de vigne sauf la prétailleuse
    if self.vineTaille ~= nil and self:vineTaille() then
        return false
    end
    local a, b = self.wps[b0 - 2], self.wps[b0 - 1]
    if a == nil or b == nil then
        return false
    end
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    local g = self.geo
    local px, pz, hx, hz = self.io:tractorPose()
    local ox, oz = self.io:toolPose()
    -- [FP-DEBUT Vigne-recul-roues-AR]
    -- recul droit jusqu'à ce que le dernier piquet soit aux roues arrière du tracteur (essieu arrière = point de
    -- conduite), sans limite à l'empattement
    local len = (px - b.x) * dx + (pz - b.z) * dz
    if len < T.VINE_STAKE_BACK_MIN then
        return false
    end
    len = math.min(len, T.VINE_STAKE_BACK_MAX)
    -- [FP-FIN Vigne-recul-roues-AR]
    if self.toolCmd == "down" then
        self:toolUp("bout de rang de vigne", self.idx)
    end
    local leg
    if g.trailed and ox ~= nil then
        local k0 = (ox - b.x) * dx + (oz - b.z) * dz -- recul droit dans l'axe du rang
        leg = self:virtualLeg({ { x = b.x + dx * k0, z = b.z + dz * k0 }, { x = b.x + dx * (k0 - len), z = b.z + dz * (k0 - len) } }, true, "tool", "recul au piquet", F.REVERSE_SPEED_TRAILED, true)
    else
        leg = self:virtualLeg({ { x = px, z = pz }, { x = px - dx * len, z = pz - dz * len } }, true, "tractor", "recul au piquet", F.REVERSE_SPEED, true)
    end
    leg.after = "vineturn"
    self.leg = nil
    self.queue = { leg }
    self.joinIdx = nil
    self:setState("recul")
    log("%s : vigne : recul droit de %.1f m, dernier piquet aux roues arrière, puis demi-tour calculé", self:name(), len)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTourVigne] %s : recul droit de %.1f m au dernier piquet (%.1f, %.1f) avant le demi-tour", self:name(), len, b.x, b.z))
    end
    return true
end
-- [FP-FIN Vigne-recul-au-piquet]
T.ENTRY_ROOM_STEP = 0.5
T.ENTRY_ROOM_MAX = 15
function T:vineEntryRoom(w, dx, dz, obstacleAt)
    if w == nil or dx == nil then
        return nil
    end
    local half = math.max(0.8, (self.vehicle ~= nil and self.vehicle.size ~= nil and tonumber(self.vehicle.size.width) or 1.6) / 2)
    local s = T.ENTRY_ROOM_STEP
    while s <= T.ENTRY_ROOM_MAX do
        local x, z = w.x - dx * s, w.z - dz * s
        if not self.io:pointAllowed(x, z) then
            return s - T.ENTRY_ROOM_STEP
        end
        if obstacleAt ~= nil then
            local ok, hit = pcall(obstacleAt, x, z, half)
            if ok and hit ~= nil and hit ~= false then
                return s - T.ENTRY_ROOM_STEP
            end
        end
        s = s + T.ENTRY_ROOM_STEP
    end
    return T.ENTRY_ROOM_MAX
end

-- manœuvre recalculée (catalogue) de la pose actuelle au début du rang L, l'obstacle en îlot ; true si retenue
-- [FP-DEBUT Vigne-demi-tour-etale]
function T.vineClock()
    if getTimeSec ~= nil then
        return getTimeSec()
    end
    return os.clock()
end

-- image suivante d'un demi-tour de vigne en cours de calcul : tracteur arrêté ; fini sans demi-tour = chemin
function T:vineCalcStep()
    local vc = self.vineCalc
    local done = self:catalogDetour(vc.L)
    if self.vineCalc ~= nil then
        return
    end
    if not done then
        self:startJoin(math.min(vc.L + 1, #self.wps), self.obstacleZones, "après le demi-tour de vigne impossible")
    end
end
-- [FP-FIN Vigne-demi-tour-etale]

-- [FP-DEBUT Vigne-entree-sur-l-axe]
-- vigne : la fin du demi-tour finit exactement sur l'axe du couloir suivant (ligne de départ), droite et parallèle,
-- sur la longueur de la ligne droite d'entrée (au moins T.VINE_AXIS_ENTRY) ; raccord de T.VINE_AXIS_BLEND m
T.VINE_AXIS_ENTRY = 4
T.VINE_AXIS_BLEND = 2
T.VINE_AXIS_MAX_SIDE = 2.5 -- m : au-delà, fin du demi-tour laissée telle quelle
function T:vineEntryOnAxis(pts, w, dx, dz, entryMin)
    local E = math.max(T.VINE_AXIS_ENTRY, tonumber(entryMin) or 0)
    local function along(q)
        return ((q.tx or q.x) - w.x) * dx + ((q.tz or q.z) - w.z) * dz
    end
    local function side(q)
        return ((q.tx or q.x) - w.x) * -dz + ((q.tz or q.z) - w.z) * dx
    end
    local last = pts[#pts]
    if last.reverse == true or math.abs(side(last)) > T.VINE_AXIS_MAX_SIDE then
        return pts
    end
    local k = nil
    for i = #pts, 1, -1 do
        if pts[i].reverse == true or along(pts[i]) <= -(E + T.VINE_AXIS_BLEND) then
            k = i
            break
        end
    end
    if k == nil or math.abs(side(pts[k])) > T.VINE_AXIS_MAX_SIDE then
        return pts
    end
    local before = side(last)
    -- outil traîné : sur la droite finale il suit l'axe à la distance tracteur-outil de la fin du demi-tour
    local back = 0
    if last.tx ~= nil then
        back = math.sqrt((last.tx - last.x) ^ 2 + (last.tz - last.z) ^ 2)
    end
    local out = {}
    for i = 1, k do
        out[i] = pts[i]
    end
    local function put(tx, tz, ox, oz)
        local q = {}
        for key, v in pairs(last) do
            q[key] = v
        end
        q.tx, q.tz, q.x, q.z = tx, tz, ox, oz
        q.reverse = false
        out[#out + 1] = q
    end
    -- raccord pts[k] -> axe à -E, échantillonné tous les 1 m
    local pk = pts[k]
    local ax0, az0 = w.x - dx * E, w.z - dz * E
    local otx, otz = ax0 - dx * back, az0 - dz * back
    local span = math.sqrt(((pk.tx or pk.x) - ax0) ^ 2 + ((pk.tz or pk.z) - az0) ^ 2)
    local n = math.max(1, math.ceil(span))
    for j = 1, n - 1 do
        local f = j / n
        put((pk.tx or pk.x) + (ax0 - (pk.tx or pk.x)) * f, (pk.tz or pk.z) + (az0 - (pk.tz or pk.z)) * f,
            pk.x + (otx - pk.x) * f, pk.z + (otz - pk.z) * f)
    end
    for sAx = -E, 0.001, 1 do
        local ax, az = w.x + dx * sAx, w.z + dz * sAx
        put(ax, az, ax - dx * back, az - dz * back)
    end
    log("%s : vigne : fin du demi-tour posée sur l'axe du couloir (%.1f m droits, écart corrigé %.2f m)", self:name(), E, before)
    if ADTraces ~= nil and ADTraces.add ~= nil then
        ADTraces.add(string.format("[AD-DemiTourVigne] %s : entrée sur l'axe du couloir, %.1f m droits, écart corrigé %.2f m", self:name(), E, before))
    end
    return out
end
-- [FP-FIN Vigne-entree-sur-l-axe]

-- ------------------------------------------------------------------------------------------------------------
-- (01/12, vigne 249 : tracteur en travers devant les pieds de vigne, ou pas aligné après les redressements, il restait
-- bloqué) vigne : il ne peut pas entrer aligné dans le rang L : il se repositionne. Manœuvre recalculée depuis où il
-- est (FPManeuver.bestAligned : ligne droite dans l'axe avant le premier piquet, aucun point sur un rang ni hors du
-- champ), sinon recul de dégagement puis nouvel essai, sinon chemin au plus près vers la ligne d'approche du rang.
-- Au plus VINE_REPOS_MAX fois par rang, ensuite arrêt (jamais d'entrée de travers).
-- ------------------------------------------------------------------------------------------------------------
T.VINE_REPOS_MAX = 3
T.VINE_REPOS_STILL = 1.0 -- m : moins depuis le repositionnement précédent = pas bougé

function T:vineReposition(L, why)
    if L == nil then
        L = self.an.nextLower[math.max(1, self.idx - 1)]
    end
    -- [FP-DEBUT Vigne-repos-en-cours]
    -- (05/12 12h03, 1.6.4.7 : 3 repositionnements en 120 ms, un par image, sans bouger, chacun remplaçant l'avance ou le
    -- recul du précédent, puis « Pas aligné à l'entrée du rang ») repositionnement en cours pour ce rang, pas fini, et
    -- tracteur pas bougé de VINE_REPOS_STILL m : ni relancé ni compté
    local bx, bz = self.io:tractorPose()
    local busy = self.vineReposBusy
    if busy ~= nil and busy.L == L and bx ~= nil and (self.leg ~= nil or #self.queue > 0)
        and (bx - busy.x) ^ 2 + (bz - busy.z) ^ 2 < T.VINE_REPOS_STILL ^ 2 then
        return
    end
    self.vineReposBusy = { L = L, x = bx, z = bz }
    -- [FP-FIN Vigne-repos-en-cours]
    self.vineAlign = nil
    self.vineGateOk = nil
    self.io.vineGateArmed = false
    self.vineRepos = self.vineRepos or {}
    local n = (self.vineRepos[L or 0] or 0) + 1
    self.vineRepos[L or 0] = n
    self.io:hold(0)
    if self.toolCmd == "down" then
        self:toolUp("repositionnement vigne", self.idx)
    end
    self.obs = { o = nil, t0 = self.io:now(), lastSeen = self.io:now(), inTurn = true, tries = 1, backedOff = false, idx = L ~= nil and L + 1 or self.idx }
    if L == nil or n > T.VINE_REPOS_MAX then
        log("%s : vigne : %s, toujours pas aligné après %d repositionnements : arrêt, jamais d'entrée de travers", self:name(), why, T.VINE_REPOS_MAX)
        self:blocked("Pas aligné à l'entrée du rang")
        return
    end
    log("%s : vigne : %s : repositionnement %d vers l'entrée du rang (point %d)", self:name(), why, n, L)
    self.leg = nil
    self.queue = {}
    -- [FP-DEBUT Vigne-repos-recul-d-abord]
    -- (3/12 18h46, 1.5.9.3, vigne 249 rang 3 : 3 repositionnements dans la même seconde sans bouger, la manœuvre
    -- en avant revoyait aussitôt les pieds de vigne) pas bougé depuis le repositionnement précédent de ce rang :
    -- recul d'abord (hors des rangs, T:backoff), pour avoir la place de s'aligner, puis nouvel essai
    local px, pz = self.io:tractorPose()
    local last = self.vineReposAt
    self.vineReposAt = { L = L, x = px, z = pz }
    if last ~= nil and last.L == L and px ~= nil and (px - last.x) ^ 2 + (pz - last.z) ^ 2 < T.VINE_REPOS_STILL ^ 2 then
        log("%s : vigne : pas bougé depuis le repositionnement précédent : il recule d'abord pour avoir la place de s'aligner", self:name())
        if self:backoff() then
            return
        end
    end
    -- [FP-FIN Vigne-repos-recul-d-abord]
    if self:catalogDetour(L) then
        return
    end
    if self:backoff() then
        return
    end
    self:startJoin(math.min(L + 1, #self.wps), self.obstacleZones, "repositionnement vigne")
end
