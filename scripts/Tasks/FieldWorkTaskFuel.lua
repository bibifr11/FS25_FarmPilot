-- ============================================================================================================
-- FarmPilot : FieldWorkTaskFuel.lua
-- Travail au champ : carburant bas pendant le plan (tous les outils du plan FarmPilot).
-- 17/11/2026
--
-- Règles appliquées :
-- - lecture du carburant toutes les FUEL_CHECK ms ; en dessous du seuil (réglage du tracteur « Plein pendant le travail
--   sous », io:fuelLow, 5 % par défaut ; Jamais = pas de plein pendant le travail ; sans réglage : FUEL_LOW, 5 %), seul
--   cas de plein pendant le travail (règle 9) :
--   - jamais en pleine manœuvre (ni en recul) : la manœuvre finit, aucune baisse en attendant (arrêt avant le début
--     de la ligne suivante, rien n'est travaillé à moitié) ;
--   - sur une ligne, une fourrière ou la sortie (rouleau) : arrêt au point même ;
--   - outil levé (et arrêté avec la levée : faucheuse, faneuse, andaineur, broyeur, semoir, pulvé), véhicule à
--     l'arrêt, PUIS opts.onFuelLow(vehicle) une fois ; getProgress = le point où le travail s'est arrêté (reprise
--     exacte : on rejoint le début du morceau en cours, 4 m au plus refaits, aucun manque) ;
--   - le mode ne lance pas de plein (rappel sans arrêt de la tâche) : le travail reprend au point, nouvelle lecture
--     après FUEL_RETRY ms ;
-- - journal [FP-Plan] : niveau, point, attente de fin de manœuvre, rappel.
--
-- Branché par : FieldWorkTask.lua (update : checkFuel à chaque image, état « carburant » -> updateFuel ;
-- handleLower : pas de baisse pendant l'attente). Chargé après FieldWorkTask.lua (register.lua).
-- ============================================================================================================

local T = FieldWorkTask
local log = FieldWorkTask.log
local abs = math.abs

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
T.FUEL_RETRY = 60000 -- ms avant une nouvelle lecture quand le mode n'a pas lancé de plein

-- ------------------------------------------------------------------------------------------------------------
-- Fonctions principales
-- ------------------------------------------------------------------------------------------------------------
-- true si la tâche s'arrête pour le plein (état « carburant »)
function T:checkFuel(dt)
    if self.fuelCalled then
        return false
    end
    self.fuelTimer = (self.fuelTimer or 0) + dt
    if self.fuelTimer < T.FUEL_CHECK and not self.fuelPending then
        return false
    end
    self.fuelTimer = 0
    local f = self.io:fuel()
    local low = T.FUEL_LOW
    if self.io.fuelLow ~= nil then
        local l = self.io:fuelLow()
        if l == false then
            low = nil -- réglage du tracteur : Jamais
        elseif type(l) == "number" then
            low = l
        end
    end
    if f == nil or low == nil or f >= low then
        if self.fuelPending then
            self.fuelPending = nil
            log("%s : carburant revenu à %.0f %% : le travail continue", self:name(), (f or 0) * 100)
        end
        return false
    end
    if self:inManeuver() then
        if not self.fuelPending then
            self.fuelPending = true
            log("%s : carburant à %.1f %% pendant une manœuvre : arrêt après la manœuvre, avant la baisse", self:name(), f * 100)
        end
        return false
    end
    self.fuelAt = math.min(self.idx, #self.wps)
    self.fuelLevel = f
    log("%s : carburant à %.1f %% : arrêt au point %d (%s), outil levé", self:name(), f * 100, self.fuelAt, tostring(self.state))
    if self.toolCmd == "down" then
        self:toolUp("carburant", self.idx)
    end
    self.leg = nil
    self.queue = {}
    self:setState("carburant")
    self.io:hold(dt)
    return true
end

-- état « carburant » : arrêt, outil levé, puis rappel une fois
function T:updateFuel(dt)
    self.io:hold(dt)
    if self.fuelResume then
        -- le mode n'a pas arrêté la tâche : le travail reprend au point
        self.fuelResume = nil
        self.fuelCalled = nil
        self.fuelPending = nil
        self.fuelTimer = -T.FUEL_RETRY
        log("%s : pas de plein lancé : le travail reprend au point %d", self:name(), self.idx)
        self:startJoin(self:joinIndexFrom(self.idx), self.obstacleZones, "reprise sans plein")
        return
    end
    if self.fuelCalled then
        return
    end
    if abs(self.io:speed()) > T.STOPPED_KMH or not self:toolRaised() then
        return
    end
    self.fuelCalled = true
    self.idx = self.fuelAt or self.idx
    log("%s : arrêté, outil levé : plein de carburant demandé (%.1f %%), reprise au point %d", self:name(), (self.fuelLevel or 0) * 100,
        self:getProgress())
    -- (03/12) outils arrêtés avant de partir au plein (prétailleuse restée en route pendant les demi-tours : brosses
    -- qui tournaient sur la route jusqu'à la pompe)
    if self.io ~= nil and self.io.finishTool ~= nil then
        self.io:finishTool()
    end
    -- rappel en dernier : le mode arrête la tâche (abort) depuis ce rappel
    if self.opts.onFuelLow ~= nil then
        self.opts.onFuelLow(self.vehicle)
    end
    if not self.aborted then
        self.fuelResume = true
    end
end

return T
