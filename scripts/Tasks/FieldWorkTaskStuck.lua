-- ============================================================================================================
-- FarmPilot : FieldWorkTaskStuck.lua
-- Travail au champ : plus de boucle sans fin devant un obstacle fixe ou avec l'outil en biais.
-- 17/11/2026
--
-- Règles appliquées (essai champ 7 du 17/11 : arbre au bord du champ vu par intermittence, outil en biais) :
-- - obstacle revu au même endroit (à STUCK_SAME m près) : c'est un obstacle FIXE, même s'il « part » entre deux
--   détections (capteur intermittent). Vu STUCK_REPEAT fois (ou déjà mémorisé comme îlot) : traité tout de suite
--   comme fixe (outil levé, manœuvre recalculée, recul, chemin au plus près) au lieu d'attendre encore ;
-- - obstacle fixe revu après un contournement : le contournement passe par lui ; recul de dégagement s'il reste à
--   faire, sinon reste sur place (« Obstacle au demi-tour » / « Obstacle sur le rang ») et nouvel essai toutes les
--   RETRY ms (règle de FieldWorkTaskObstacle.lua), jamais d'attente infinie ;
-- - outil traîné en biais (plus que ALIGN_MAX) quand une manœuvre doit être recalculée : d'abord l'alignement
--   (avance droite si la place est libre devant, champ + bordure et loin des obstacles mémorisés ; sinon recul
--   droit de l'outil, qui redresse l'attelage), puis nouvel essai ; une seule fois par obstacle.
--
-- Branché par : enveloppes posées au chargement de ce fichier sur FieldWorkTask.onObstacle, .updateObstacle et
-- .catalogDetour (FieldWorkTaskObstacle.lua), remplace FieldWorkTask.aheadFree (place devant pour s'aligner) ;
-- register.lua et les essais (après FieldWorkTaskObstacle.lua).
-- ============================================================================================================

local F = FieldWorkTaskFollow
local T = FieldWorkTask
local log = FieldWorkTask.log

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
T.STUCK_SAME = 2.0        -- m : même obstacle s'il est revu à moins de ça
T.STUCK_REPEAT = 2        -- détections au même endroit = obstacle fixe
T.STUCK_MEMORY = 180000   -- ms : détections plus anciennes oubliées
T.ALIGN_STUCK_MIN = 3     -- m d'avance droite au moins pour s'aligner
T.ALIGN_STUCK_K = 1.5     -- avance droite au plus : K x (h + L)
T.ALIGN_STUCK_CLEAR = 5.0 -- m de plus que le rayon d'un obstacle mémorisé (portée du capteur devant le tracteur)
T.STUCK_BACKOFFS = 1      -- reculs de dégagement au plus devant un même obstacle déjà contourné

local sqrt, abs, max = math.sqrt, math.abs, math.max

-- ------------------------------------------------------------------------------------------------------------
-- Obstacle revu au même endroit
-- ------------------------------------------------------------------------------------------------------------
-- nombre de fois que l'obstacle o a été vu à cet endroit (cette détection comprise)
function T:noteSighting(o)
    local now = self.io:now()
    self.sightings = self.sightings or {}
    local keep, hit = {}, nil
    for _, s in ipairs(self.sightings) do
        if now - s.last <= T.STUCK_MEMORY then
            keep[#keep + 1] = s
            if hit == nil and sqrt((s.x - o.x) ^ 2 + (s.z - o.z) ^ 2) <= T.STUCK_SAME then
                hit = s
            end
        end
    end
    if hit == nil then
        hit = { x = o.x, z = o.z, count = 0 }
        keep[#keep + 1] = hit
    end
    hit.count = hit.count + 1
    hit.last = now
    self.sightings = keep
    return hit.count
end

-- îlot d'obstacle déjà mémorisé à cet endroit
function T:knownZone(o)
    for _, z in ipairs(self.obstacleZones or {}) do
        if sqrt((z.x - o.x) ^ 2 + (z.z - o.z) ^ 2) <= T.STUCK_SAME + (z.radius or 0) then
            return z
        end
    end
    return nil
end

local baseOnObstacle = T.onObstacle
function T:onObstacle(o)
    baseOnObstacle(self, o)
    if o == nil or self.obs == nil or o.x == nil then
        return
    end
    local n = self:noteSighting(o)
    local zone = self:knownZone(o)
    if zone ~= nil then
        zone.hits = (zone.hits or 0) + 1
        self.obs.zone = zone
        log("%s : obstacle revu en (%.1f, %.1f), déjà contourné : le contournement passe par lui", self:name(), o.x, o.z)
        self.obs.again = true
        self.obs.fixedNow = true
    elseif n >= T.STUCK_REPEAT then
        log("%s : obstacle revu %d fois au même endroit (%.1f, %.1f) : obstacle fixe", self:name(), n, o.x, o.z)
        self.obs.fixedNow = true
    end
end

local baseUpdateObstacle = T.updateObstacle
function T:updateObstacle(dt)
    local ob = self.obs
    if ob ~= nil and ob.fixedNow and self.state == "obstacle" then
        ob.fixedNow = nil
        self.io:hold(dt)
        if self.angleDirect ~= nil and self:angleDirect() then -- [FP arracheuse-angle-recul-place]
            return
        end
        if ob.again then
            -- déjà contourné une fois et revu : recul s'il reste à faire, sinon arrêt et nouvel essai plus tard
            ob.tries = max(ob.tries or 0, T.MAX_TRIES - 1)
            if self.toolCmd == "down" then
                self:toolUp("obstacle fixe", self.idx)
            end
            self.leg = nil
            self.queue = {}
            -- un seul recul par obstacle (la recherche d'alignement avant ce recul peut le revoir : pas de boucle)
            local zone = ob.zone
            if not ob.backedOff and (zone == nil or (zone.backoffs or 0) < T.STUCK_BACKOFFS) then
                ob.backedOff = true
                if zone ~= nil then
                    zone.backoffs = (zone.backoffs or 0) + 1
                end
                if self:backoff() then
                    return
                end
            end
            self:blocked(ob.inTurn and "Obstacle au demi-tour" or "Obstacle sur le rang")
            return
        end
        self:obstacleRecalc()
        return
    end
    return baseUpdateObstacle(self, dt)
end

-- ------------------------------------------------------------------------------------------------------------
-- Outil en biais : alignement avant la manœuvre recalculée
-- ------------------------------------------------------------------------------------------------------------
-- point libre devant pour s'aligner : champ + bordure, loin des obstacles mémorisés (aussi pour alignBefore)
function T:aheadFree(qx, qz)
    if not self.io:pointAllowed(qx, qz) then
        return false
    end
    for _, zo in ipairs(self.obstacleZones or {}) do
        if sqrt((zo.x - qx) ^ 2 + (zo.z - qz) ^ 2) < (zo.radius or 1) + T.ALIGN_STUCK_CLEAR then
            return false
        end
    end
    return true
end

-- place droite devant le tracteur
function T:alignRoomAhead(x, z, hx, hz, maxLen)
    local len = 0
    local front = FieldWorkTask.ALIGN_FRONT or 2
    while len + 1 <= maxLen and self:aheadFree(x + hx * (len + 1 + front), z + hz * (len + 1 + front)) do
        len = len + 1
    end
    return len
end

local baseCatalogDetour = T.catalogDetour
function T:catalogDetour(L)
    local g = self.geo
    local ob = self.obs
    if g.trailed and ob ~= nil and not ob.aligning then
        local x, z, hx, hz = self.io:tractorPose()
        local _, _, ux, uz = self.io:toolPose()
        local gamma = F.angle(hx, hz, ux, uz)
        if abs(gamma) > T.ALIGN_MAX then
            ob.aligning = true
            local maxLen = max(T.ALIGN_STUCK_MIN, T.ALIGN_STUCK_K * ((g.h or 0) + (g.L or 0)))
            local len = self:alignRoomAhead(x, z, hx, hz, maxLen)
            if len >= T.ALIGN_STUCK_MIN then
                local fwd = self:virtualLeg({ { x = x, z = z }, { x = x + hx * len, z = z + hz * len } }, false, "tractor", "alignement",
                    F.ALIGN_SPEED or F.REVERSE_SPEED, true)
                fwd.untilAligned = true
                fwd.after = "retry"
                self.leg = nil
                self.queue = { fwd }
                self.joinIdx = nil
                log("%s : outil en biais (%.0f°) : avance droite de %.0f m au plus pour s'aligner, puis manœuvre recalculée", self:name(),
                    math.deg(gamma), len)
                self:setState("manoeuvre")
                return true
            end
            if not ob.backedOff then
                ob.backedOff = true
                log("%s : outil en biais (%.0f°), pas de place devant : recul droit pour s'aligner, puis manœuvre recalculée", self:name(),
                    math.deg(gamma))
                if self:backoff() then
                    return true
                end
            end
        end
    end
    return baseCatalogDetour(self, L)
end

-- [FP-DEBUT Obstacle-recul-par-passage 1.5.8.3]
-- (2/12 21h48, 1.5.8.1, vigne 249 : Mach 4R contourné au demi-tour de 21h45 avec son recul ; au demi-tour suivant
-- revu au même endroit, plus de recul permis pour cet obstacle : « bloqué, réessaie » toutes les 10 s sans fin)
-- recul de dégagement compté par obstacle ET par passage : remis à zéro quand le travail reprend (outil baissé),
-- comme le total de recul (backoffTotal, BACKOFF m au plus depuis le dernier travail)
local baseToolDownStuck = T.toolDown
function T:toolDown(why, i)
    if self.toolCmd ~= "down" then
        for _, z in ipairs(self.obstacleZones or {}) do
            z.backoffs = 0
        end
    end
    return baseToolDownStuck(self, why, i)
end
-- [FP-FIN Obstacle-recul-par-passage 1.5.8.3]

return T
