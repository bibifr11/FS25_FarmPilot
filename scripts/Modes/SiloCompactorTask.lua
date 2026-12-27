-- ============================================================================================================
-- FarmPilot : SiloCompactorTask.lua
-- Tasseur de silo couloir (16/11) : fenêtre « Tassage » (Gui/SiloCompactGUI.lua), réglages du tracteur, travail
-- dans le silo, lame et rouleau, reprise au chargement de la partie.
--
-- Lancement : mode « Tassage » du HUD (bouton de mode, après « Autonome », Hud/HudSilo.lua) : 1re ligne = silo
-- (tous les silos de la carte), 2e ligne = attente, roue dentée = fenêtre des réglages ; On/Off ou Démarrer de la
-- fenêtre. Lancé de n'importe où : le tracteur va seul au silo par le réseau (marqueur dans le silo, sinon point du
-- réseau le plus proche de l'entrée), puis tasse. Arrêt : On/Off ou bouton Arrêter de la fenêtre.
-- Ancien lancement gardé : « Conduire vers » un marqueur dans le silo, tracteur sans benne.
--
-- Réglages (par tracteur, gardés dans la sauvegarde) :
-- - Entrée dans le silo : marche avant (aller en avant, retour en arrière) ou marche arrière (l'inverse) ;
-- - Largeur de travail : Auto (le plus large du tracteur et de ses outils) ou 2 à 6 m ;
-- - Hauteur de la lame au-dessus du tas : 0 à 0,5 m (lame à vérins réglables seulement) ;
-- - Attente quand une benne arrive : sur le côté de l'entrée, ou à un marqueur choisi ;
-- - À 100 % de tassage : continuer (attend et reprend si le silo se remplit) ou s'arrêter. Message dans les deux cas.
-- - (21/11) Vitesse de tassage : 4 à 15 km/h (8 par défaut).
--
-- Travail :
-- - silo à fond : entrée par le bout ouvert, aller jusqu'à END_MARGIN m du mur (outil compris) ; silo traversant :
--   entrée par le bout le plus proche, aller jusqu'au bout ;
-- - couloirs côte à côte de la largeur de travail (recouvrement 20 %), le premier = le plus proche du tracteur ;
-- - aller : lame ou rouleau baissé (lame tenue à sa hauteur), retour : outil levé ;
-- - bloqué STUCK_TIME sur le tas : bout du couloir pris comme atteint ; benne à moins de APPROACH m : il sort tout
--   droit puis va à sa place d'attente ; benne repartie : il reprend le couloir où il en était.
-- - (21/11) outils de silo repliés (repli « avant de rouler » d'AutoDrive, ou par le joueur) : dépliés au début du
--   tassage, avant la première descente dans le couloir, tracteur arrêté jusqu'à la fin du dépli (position du milieu
--   acceptée, comme FieldWorkTaskUnfold.lua) ; repliés à la fin du tassage (outils relevés d'abord : le jeu refuse de
--   replier un outil baissé), avant de ramener les outils ou de se garer ; au plus FOLD_TIMEOUT ms, puis suite ;
-- - (21/11) retour toujours tout droit dans son couloir jusqu'à la sortie du silo (outAlong), en marche arrière si
--   l'aller était en marche avant ; changement de couloir seulement une fois sorti ; retour bloqué dans le silo : il
--   reste dans l'axe et continue de reculer, jamais de demi-tour dans le silo (même règle pour la sortie vers la
--   place d'attente) ;
-- - (21/11) recul dans le couloir (retour et sortie vers l'attente, aller en marche avant) : il suit la ligne du
--   couloir en visant un point à BACK_LOOK m derrière lui sur l'axe, jamais le point final (le recul d'AutoDrive
--   visait le bout du silo et dérivait sur le tas, rouleau derrière : MF 7S.210 fini en travers à 81 %) ; braquage
--   limité (BACK_STEER_MAX sur BACK_STEER_FULL, un tiers du braquage au plus) ; écart de plus de BACK_MAX_HEADING °
--   ou BACK_MAX_OFFSET m de l'axe : arrêt, quelques mètres en marche avant dans le couloir pour se redresser, puis
--   recul à nouveau. Toujours sans demi-tour.
-- - (21/11) place d'attente « sur le côté » : le côté de l'entrée où aucune route AutoDrive ne passe à moins de
--   WAIT_ROAD_CLEAR m (le plus éloigné des routes si les deux sont libres ; aucun : marqueur d'attente choisi s'il y
--   en a un, sinon le côté le plus éloigné), choisi une fois par sortie (MF 7S.210 reculé sur la route des bennes,
--   collé au Fendt plein) ;
-- - (21/11) largeur Auto = largeur de travail des outils (zones de travail, ADAutonomousManager.toolWorkWidth), la
--   largeur du tracteur ou de l'outil (transport) seulement en dernier recours (Stego 485 Pro lu 3,0 m) ;
-- - (1.1.9.4, 21/11 soir) largeur Auto : la plus large des outils, chacun mesuré déplié (mesure gardée pour l'outil
--   replié), sinon magasin, sinon nom (« Stego 650WR » = 6,5 m), sinon transport ; la lame seule ne l'emporte plus sur
--   une tasse repliée ; ADSiloTools.describe pour la ligne « Outils » du menu ;
-- - (21/11) régime moteur au plus haut pendant le tassage (FULL_RPM du régime maxi, comme une prise de force) et
--   vitesse de tassage réglable (4 à 15 km/h, 8 par défaut ; recul 1 km/h plus lent, 10 au plus).
-- Enveloppes posées au chargement : DriveToMode:start, :handleFinishedTask, :reset ; ADSavegameResume.save / load.
-- Mode « Tassage » (AutoDrive.MODE_COMPACT) : CompactMode, voir SiloCompactMode.lua.
-- Une ligne dans Specialization.lua (AutoDrive:stopAutoDrive -> ADSiloJob.onStop).
-- ============================================================================================================

ADSiloJob = {}

ADSiloJob.GEAR_RANGE = 300              -- m, roue dentée visible si un silo est à cette distance
ADSiloJob.NEAR_START = 40               -- m du silo : tasse sans trajet
ADSiloJob.ENTRY_WP_RANGE = 60           -- m, point du réseau accepté devant l'entrée
ADSiloJob.WAIT_MARKER_RANGE = 150       -- m, marqueur d'attente accepté autour du silo
ADSiloJob.WIDTHS = { 0, 2, 2.5, 3, 3.5, 4, 4.5, 5, 5.5, 6 }
ADSiloJob.BLADES = { 0, 0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.35, 0.4, 0.45, 0.5 }
ADSiloJob.SPEEDS = { 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 } -- (21/11) km/h, vitesse de tassage
ADSiloJob.SPEED_DEFAULT = 8
ADSiloJob.SPEED_REV_MAX = 10            -- km/h au plus en marche arrière dans le silo
ADSiloJob.DIR_FORWARD = 1
ADSiloJob.DIR_REVERSE = 2
ADSiloJob.WAIT_SIDE = 1
ADSiloJob.WAIT_MARKER = 2
-- travail de la lame : auto (pousser si silo à fond, sinon tasser), pousser contre le fond, tasser sans pousser
ADSiloJob.PUSH_AUTO = 0
ADSiloJob.PUSH_WALL = 1
ADSiloJob.PUSH_NONE = 2

local function log(fmt, ...)
    print("[FP-Silo] " .. string.format(fmt, ...))
end

local function nameOf(v)
    if v ~= nil and v.getName ~= nil then
        return tostring(v:getName())
    end
    return "?"
end

-- ------------------------------------------------------------------------------------------------------------
-- Réglages du tracteur : « dir;largeur;lame;arret;attente;marqueur;pousser;silo;vitesse » (silo = « x:z » du centre ;
-- vitesse en km/h, ajoutée le 21/11 : absente = 8)
-- ------------------------------------------------------------------------------------------------------------
function ADSiloJob.defaultCfg()
    return { dir = ADSiloJob.DIR_FORWARD, width = 0, blade = 0, stop = false, wait = ADSiloJob.WAIT_SIDE, marker = nil, push = ADSiloJob.PUSH_AUTO, sx = nil, sz = nil,
        speed = ADSiloJob.SPEED_DEFAULT }
end

function ADSiloJob.cfgToText(cfg)
    local marker = cfg.marker ~= nil and string.gsub(cfg.marker, ";", ",") or ""
    local silo = cfg.sx ~= nil and cfg.sz ~= nil and string.format("%.2f:%.2f", cfg.sx, cfg.sz) or ""
    return string.format("%d;%.2f;%.2f;%d;%d;%s;%d;%s;%d", cfg.dir, cfg.width, cfg.blade, cfg.stop and 1 or 0, cfg.wait, marker, cfg.push or 0, silo,
        cfg.speed or ADSiloJob.SPEED_DEFAULT)
end

function ADSiloJob.textToCfg(text)
    local cfg = ADSiloJob.defaultCfg()
    if type(text) ~= "string" or text == "" then
        return cfg
    end
    local parts = {}
    for p in string.gmatch(text .. ";", "([^;]*);") do
        table.insert(parts, p)
    end
    cfg.dir = tonumber(parts[1]) == ADSiloJob.DIR_REVERSE and ADSiloJob.DIR_REVERSE or ADSiloJob.DIR_FORWARD
    cfg.width = math.max(0, math.min(6, tonumber(parts[2]) or 0))
    cfg.blade = math.max(0, math.min(0.5, tonumber(parts[3]) or 0))
    cfg.stop = tonumber(parts[4]) == 1
    cfg.wait = tonumber(parts[5]) == ADSiloJob.WAIT_MARKER and ADSiloJob.WAIT_MARKER or ADSiloJob.WAIT_SIDE
    cfg.marker = parts[6] ~= nil and parts[6] ~= "" and parts[6] or nil
    local push = tonumber(parts[7])
    cfg.push = (push == ADSiloJob.PUSH_WALL or push == ADSiloJob.PUSH_NONE) and push or ADSiloJob.PUSH_AUTO
    local sx, sz = string.match(parts[8] or "", "^([%-%d%.]+):([%-%d%.]+)$")
    cfg.sx, cfg.sz = tonumber(sx), tonumber(sz)
    local speed = tonumber(parts[9])
    cfg.speed = speed ~= nil and math.max(ADSiloJob.SPEEDS[1], math.min(ADSiloJob.SPEEDS[#ADSiloJob.SPEEDS], math.floor(speed + 0.5))) or ADSiloJob.SPEED_DEFAULT
    return cfg
end

function ADSiloJob.getCfg(vehicle)
    if vehicle.ad.fpSiloCfg == nil then
        local sm = vehicle.ad.stateModule
        vehicle.ad.fpSiloCfg = ADSiloJob.textToCfg(sm ~= nil and sm.fpSiloCfgText or nil)
    end
    return vehicle.ad.fpSiloCfg
end

function ADSiloJob.setCfg(vehicle, cfg)
    vehicle.ad.fpSiloCfg = cfg
end

-- ------------------------------------------------------------------------------------------------------------
-- Silos
-- ------------------------------------------------------------------------------------------------------------
function ADSiloJob.center(silo)
    local g = ADSiloCompactor.getGeometry(silo)
    if g == nil then
        return nil
    end
    local p = ADSiloCompactor.point(g, g.width / 2, g.length / 2)
    return p.x, p.z
end

function ADSiloJob.findSilo(x, z)
    if x == nil or z == nil or ADTriggerManager == nil then
        return nil
    end
    for _, silo in pairs(ADTriggerManager.getBunkerSilos()) do
        local cx, cz = ADSiloJob.center(silo)
        if cx ~= nil and MathUtil.vector2Length(cx - x, cz - z) < 1 then
            return silo
        end
    end
    return nil
end

-- numéro du silo sur la carte (silos rangés d'ouest en est puis du nord au sud, toujours le même)
function ADSiloJob.siloNumber(silo)
    local list = {}
    for _, s in pairs(ADTriggerManager ~= nil and ADTriggerManager.getBunkerSilos() or {}) do
        local x, z = ADSiloJob.center(s)
        if x ~= nil then
            table.insert(list, { silo = s, x = x, z = z })
        end
    end
    table.sort(list, function(a, b)
        if math.abs(a.x - b.x) > 1 then
            return a.x < b.x
        end
        return a.z < b.z
    end)
    for i, e in ipairs(list) do
        if e.silo == silo then
            return i
        end
    end
    return 0
end

-- silo choisi dans le HUD (réglage du tracteur), ou nil
function ADSiloJob.selectedSilo(vehicle)
    local cfg = ADSiloJob.getCfg(vehicle)
    return ADSiloJob.findSilo(cfg.sx, cfg.sz)
end

function ADSiloJob.selectSilo(vehicle, silo)
    local cfg = ADSiloJob.getCfg(vehicle)
    if silo ~= nil then
        cfg.sx, cfg.sz = ADSiloJob.center(silo)
    else
        cfg.sx, cfg.sz = nil, nil
    end
end

-- silos par distance au tracteur : { { silo, g, dist }, ... }
function ADSiloJob.silosNear(vehicle, range)
    local list = {}
    if ADTriggerManager == nil then
        return list
    end
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    for _, silo in pairs(ADTriggerManager.getBunkerSilos()) do
        local g = ADSiloCompactor.getGeometry(silo)
        if g ~= nil then
            local d = ADSiloCompactor.distanceTo(g, x, z)
            if range == nil or d <= range then
                table.insert(list, { silo = silo, g = g, dist = d })
            end
        end
    end
    table.sort(list, function(a, b) return a.dist < b.dist end)
    return list
end

-- marqueur de la carte dans le silo (le premier trouvé) : id du point
function ADSiloJob.markerInSilo(silo)
    local g = ADSiloCompactor.getGeometry(silo)
    if g == nil then
        return nil
    end
    for _, m in pairs(ADGraphManager:getMapMarkers()) do
        local wp = m ~= nil and ADGraphManager:getWayPointById(m.id) or nil
        if wp ~= nil and ADSiloCompactor.distanceTo(g, wp.x, wp.z) <= 0 then
            return m.id
        end
    end
    return nil
end

-- point du réseau le plus proche de l'entrée (bout ouvert, ou le plus proche du tracteur pour un traversant)
function ADSiloJob.entryWayPoint(vehicle, silo)
    local g0 = ADSiloCompactor.getGeometry(silo)
    local x, _, z = getWorldTranslation(vehicle.components[1].node)
    local _, along = ADSiloCompactor.toLocal(g0, x, z)
    local g = ADSiloCompactor.getEntryGeometry(silo, along > g0.length / 2)
    local entry = ADSiloCompactor.point(g, g.width / 2, -5)
    local best, bestD = nil, ADSiloJob.ENTRY_WP_RANGE
    for id, wp in pairs(ADGraphManager:getWayPoints()) do
        if wp ~= nil and wp.x ~= nil then
            local d = MathUtil.vector2Length(wp.x - entry.x, wp.z - entry.z)
            if d < bestD then
                best, bestD = wp.id or id, d
            end
        end
    end
    return best
end

function ADSiloJob.markerPoint(name)
    if name == nil then
        return nil
    end
    local m = ADGraphManager:getMapMarkerByName(name)
    local wp = m ~= nil and ADGraphManager:getWayPointById(m.id) or nil
    if wp == nil then
        return nil
    end
    return { x = wp.x, y = wp.y, z = wp.z }
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.SiloCompactorTask = fpp -- [morceau]
fpp.log, fpp.nameOf = log, nameOf -- [morceau]
source(Utils.getFilename("scripts/Modes/SiloCompactorTaskTools.lua", g_currentModDirectory)) -- outils de tassage, lame et repliage -- [morceau]
source(Utils.getFilename("scripts/Modes/SiloCompactorTaskDrive.lua", g_currentModDirectory)) -- tâche de tassage dans le silo -- [morceau]
source(Utils.getFilename("scripts/Modes/SiloCompactorTaskStart.lua", g_currentModDirectory)) -- départ, arrêt et boutons du HUD -- [morceau]
