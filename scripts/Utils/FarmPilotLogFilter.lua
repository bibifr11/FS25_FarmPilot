-- #############################################################################
-- FarmPilot : filtre du log
-- Les lignes de suivi ([AD-...], [FP-...], [FarmPilot ...], [AutoDriveSync], [carte], [intersection])
-- ne sont écrites que si leur catégorie est allumée (FarmPilotLogSwitches.lua).
-- Les lignes qui signalent une erreur passent toujours.
-- Traces privées (fichier à part, interrupteur sur le PC) : FarmPilotTraces.lua.
-- Branché par : register.lua (premier fichier chargé)
-- #############################################################################

-- =============================================================================
-- Réglages
-- =============================================================================
local TAGS = { "^%[AD%-", "^%[AD%]", "^%[FP%-", "^%[FarmPilot ", "^%[AutoDriveSync%]", "^AutoDrive : %[carte%]", "^AutoDrive : %[intersection%]" }
local ALWAYS = { "erreur", "error", "echec", "échec" }

-- =============================================================================
-- Helpers
-- =============================================================================
local rawPrint = print

local function isTraceLine(s)
    for _, p in ipairs(TAGS) do
        if string.find(s, p) then
            return true
        end
    end
    return false
end

local function isErrorLine(s)
    local l = string.lower(s)
    for _, w in ipairs(ALWAYS) do
        if string.find(l, w, 1, true) then
            return true
        end
    end
    return false
end

-- canal debug AutoDrive actif : lignes « [AD] » d'AutoDrive d'origine (les lignes FarmPilot suivent leurs propres interrupteurs)
local function debugActive()
    return AutoDrive ~= nil and (AutoDrive.currentDebugChannelMask or 0) > 0
end
FarmPilotDebugActive = debugActive

-- =============================================================================
-- print du mod
-- =============================================================================
function print(first, ...)
    if type(first) == "string" and isTraceLine(first) then
        -- certaines lignes de suivi sont gardées au journal du mode Autonome, voir ADAutonomousManager.journalTrace
        if ADAutonomousManager ~= nil and ADAutonomousManager.journalTrace ~= nil then
            ADAutonomousManager.journalTrace(first)
        end
        -- (01/12) interrupteurs par catégorie (page debug d'AutoDrive), voir FarmPilotLogSwitches.lua :
        -- catégorie coupée = ligne jetée ; allumée = traces privées si leur interrupteur est posé, sinon log.txt
        local keep = ADLogSwitches == nil or ADLogSwitches.allows(first)
        if not keep and debugActive() and string.find(first, "^%[AD%] ") then
            keep = true -- (01/12) lignes debug d'AutoDrive d'origine : bouton « Logs AutoDrive » (canaux AutoDrive)
        end
        local isError = isErrorLine(first)
        if not keep and not isError then
            return
        end
        if keep and ADTraces ~= nil and ADTraces.isOn() then
            ADTraces.add(first)
            if not isError then
                return
            end
        elseif isError and ADTestLogs ~= nil and ADTestLogs.addTo ~= nil then
            ADTestLogs.addTo("erreurs", first) -- (01/12) erreur d'une catégorie coupée : gardée quand même dans erreurs.xml
        end
    elseif type(first) == "string" and ADTestLogs ~= nil and ADTestLogs.addTo ~= nil and isErrorLine(first) then
        ADTestLogs.addTo("erreurs", first) -- version de test : erreurs du mod dans logs_test/erreurs.xml
    end
    rawPrint(first, ...)
end

-- =============================================================================
-- Appels protégés : l'erreur est écrite dans le log (une fois par message)
-- Mêmes retours que pcall : ok, résultats... ou false, message.
-- =============================================================================
local rawPcall = pcall
local reported = {}
local reportedCount = 0

local function report(err)
    local msg = tostring(err)
    if reported[msg] == nil and reportedCount < 100 then
        reported[msg] = true
        reportedCount = reportedCount + 1
        rawPrint("Error: [FarmPilot] " .. msg)
        if ADTestLogs ~= nil and ADTestLogs.addTo ~= nil then
            ADTestLogs.addTo("erreurs", msg) -- version de test : logs_test/erreurs.xml
        end
    end
end

local function finish(ok, ...)
    if not ok then
        report(...)
    end
    return ok, ...
end

function FarmPilotCall(f, ...)
    return finish(rawPcall(f, ...))
end
