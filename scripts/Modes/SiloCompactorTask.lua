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

-- ------------------------------------------------------------------------------------------------------------
-- Lame et rouleau
-- ------------------------------------------------------------------------------------------------------------
ADSiloTools = {}
ADSiloTools.BLADE_BAND = 0.05           -- m, la lame ne bouge pas à moins de 5 cm de sa hauteur
ADSiloTools.BLADE_STEP = 0.03           -- pas de réglage des vérins par contrôle

function ADSiloTools.list(vehicle)
    local tools = {}
    for _, imp in pairs(AutoDrive.getAllImplements(vehicle, false) or {}) do
        if imp ~= vehicle and (imp.spec_leveler ~= nil or imp.spec_bunkerSiloCompacter ~= nil) then
            table.insert(tools, imp)
        end
    end
    return tools
end

function ADSiloTools.hasBlade(vehicle)
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        if t.spec_leveler ~= nil then
            return true
        end
    end
    return false
end

-- longueur de l'attelage devant (front) ou derrière la racine du tracteur
function ADSiloTools.overhang(vehicle, front)
    local half = (vehicle.size ~= nil and vehicle.size.length or 6) / 2
    local extra = 0
    for _, imp in pairs(AutoDrive.getAllImplements(vehicle, false) or {}) do
        if imp ~= vehicle and imp.components ~= nil and imp.size ~= nil then
            local ix, iy, iz = getWorldTranslation(imp.components[1].node)
            local _, _, lz = AutoDrive.worldToLocal(vehicle, ix, iy, iz)
            if (front and lz > 0) or (not front and lz < 0) then
                extra = math.max(extra, math.abs(lz) - half + (imp.size.length or 0) / 2)
            end
        end
    end
    return half + math.max(0, extra)
end

-- largeur de travail : réglage, sinon (21/11) la plus large des largeurs de travail des outils (zones de travail,
-- ADAutonomousManager.toolWorkWidth) ; largeurs de transport (size.width) seulement en dernier recours
-- largeur couverte par les zones de travail de l'outil (déplié), mesurée dans le repère de l'outil ; nil si aucune
function ADSiloTools.areaWidth(tool)
    local spec = tool ~= nil and tool.spec_workArea or nil
    local root = tool ~= nil and tool.rootNode or nil
    if spec == nil or root == nil or type(spec.workAreas) ~= "table" or localToLocal == nil then
        return nil
    end
    local minX, maxX = math.huge, -math.huge
    for _, wa in ipairs(spec.workAreas) do
        for _, node in ipairs({ wa.start, wa.width, wa.height }) do
            if node ~= nil and node ~= 0 then
                local ok, x = pcall(localToLocal, node, root, 0, 0, 0)
                if ok and type(x) == "number" then
                    minX, maxX = math.min(minX, x), math.max(maxX, x)
                end
            end
        end
    end
    local areaW = maxX - minX > 0.5 and maxX - minX or nil
    -- répartiteur d'ensilage (Holaras Stego...) : largeur donnée par ses nœuds de nivellement
    -- (22/11) mesurée aussi quand les zones de travail donnent une largeur : la plus grande des deux gagne
    local lev = tool.spec_leveler
    if lev ~= nil then
        local w = 0
        for _, list in ipairs({ lev.nodes, lev.levelerNodes }) do
            if type(list) == "table" then
                for _, n in ipairs(list) do
                    if type(n.width) == "number" then
                        w = math.max(w, n.width)
                    elseif type(n.halfWidth) == "number" then
                        w = math.max(w, 2 * n.halfWidth)
                    end
                end
            end
        end
        if w > 0.5 and (areaW == nil or w > areaW) then
            areaW = w
        end
    end
    if areaW ~= nil then
        return areaW
    end
    if not tool.fpSiloWidthLogged then
        tool.fpSiloWidthLogged = true
        local keys = {}
        for k, _ in pairs(tool) do
            if type(k) == "string" and k:sub(1, 5) == "spec_" then
                table.insert(keys, k:sub(6))
            end
        end
        table.sort(keys)
        local levKeys = {}
        if lev ~= nil then
            for k, v in pairs(lev) do
                table.insert(levKeys, tostring(k) .. "=" .. type(v))
            end
        end
        log("largeur Auto introuvable pour %s : specs %s ; leveler %s", nameOf(tool), table.concat(keys, ","), table.concat(levKeys, ","))
    end
    return nil
end

-- largeur de travail annoncée par le magasin pour cet outil ; nil si absente
function ADSiloTools.storeWidth(tool)
    if tool == nil or tool.configFileName == nil or g_storeManager == nil or g_storeManager.getItemByXMLFilename == nil then
        return nil
    end
    local ok, item = FarmPilotCall(g_storeManager.getItemByXMLFilename, g_storeManager, tool.configFileName)
    local w = ok and item ~= nil and item.specs ~= nil and item.specs.workingWidth or nil
    if type(w) == "number" and w > 0.5 then
        return w
    end
    return nil
end

-- (21/11 soir, 1.1.9.4) outil replié ou pas dépliable
local function isFolded(t)
    if t == nil or t.spec_foldable == nil or t.getIsUnfolded == nil then
        return false
    end
    local ok, unfolded = pcall(t.getIsUnfolded, t)
    return ok and unfolded == false
end

-- (1.1.9.4) largeur lue dans le nom de l'outil : « Stego 650WR » -> 6,5 m (3 chiffres = cm), « MSS 3700 » -> 3,7 m
-- (4 chiffres = mm) ; nil sinon. Dernier recours avant la largeur de transport.
function ADSiloTools.nameWidth(tool)
    local name = nameOf(tool)
    for digits in string.gmatch(name, "%d+") do
        local n = tonumber(digits)
        if #digits == 3 and n >= 200 and n <= 999 then
            return n / 100
        elseif #digits == 4 and n >= 2000 and n <= 9999 then
            return n / 1000
        end
    end
    return nil
end

-- (1.1.9.4) largeurs dépliées déjà mesurées, par fichier d'outil : l'outil replié garde sa vraie largeur
ADSiloTools.measured = {}

-- (1.1.9.4) largeur de travail d'un outil et son origine : « mesuree » (déplié : zones de travail, nœuds du
-- répartiteur, ADAutonomousManager.toolWorkWidth), « magasin », « nom », « outil » (largeur de transport) ;
-- replié : la mesure dépliée gardée, sinon magasin, sinon nom, sinon la mesure repliée, sinon transport
function ADSiloTools.toolWidth(tool)
    local key = tool.configFileName or nameOf(tool)
    local measured = nil
    if ADAutonomousManager ~= nil and ADAutonomousManager.toolWorkWidth ~= nil then
        local ok, tw = FarmPilotCall(ADAutonomousManager.toolWorkWidth, tool)
        if ok and type(tw) == "number" and tw > 0.1 then
            measured = tw
        end
    end
    local aw = ADSiloTools.areaWidth(tool)
    if aw ~= nil and (measured == nil or aw > measured) then
        measured = aw
    end
    local store = ADSiloTools.storeWidth(tool)
    if not isFolded(tool) then
        if measured ~= nil then
            ADSiloTools.measured[key] = measured
        end
        local w, src = measured, "mesuree"
        if store ~= nil and (w == nil or store > w) then
            w, src = store, "magasin"
        end
        if w ~= nil then
            return w, src
        end
    else
        local kept = ADSiloTools.measured[key]
        if kept ~= nil and (store == nil or kept >= store) then
            return kept, "mesuree"
        elseif store ~= nil then
            return store, "magasin"
        end
    end
    local byName = ADSiloTools.nameWidth(tool)
    if byName ~= nil and (measured == nil or byName > measured) then
        return byName, "nom"
    end
    if measured ~= nil then
        return measured, "mesuree"
    end
    if tool.size ~= nil and tool.size.width ~= nil then
        return tool.size.width, "outil"
    end
    return nil, nil
end

-- (1.1.9.4) outils de silo attelés pour le menu : { { tool, kind = "blade" | "roller", name, width, source }, ... }
function ADSiloTools.describe(vehicle)
    local out = {}
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        local w, src = ADSiloTools.toolWidth(t)
        table.insert(out, { tool = t, kind = t.spec_leveler ~= nil and "blade" or "roller", name = nameOf(t), width = w, source = src })
    end
    return out
end

-- largeur de travail : réglage, sinon la plus large des outils (ADSiloTools.toolWidth) ; sans outil, largeur du
-- tracteur. (1.1.9.4) Avant : un outil sans mesure prenait max(tracteur, outil), et un outil replié (Stego) était
-- mesuré replié : seule la lame comptait. Retour : largeur, nom de l'outil retenu (nil : réglage ou tracteur), origine
function ADSiloTools.workWidth(vehicle, cfg)
    if cfg ~= nil and cfg.width ~= nil and cfg.width > 0 then
        return cfg.width, nil, "reglage"
    end
    local best, bestName, bestSrc = nil, nil, nil
    for _, d in ipairs(ADSiloTools.describe(vehicle)) do
        if d.width ~= nil and (best == nil or d.width > best) then
            best, bestName, bestSrc = d.width, d.name, d.source
        end
    end
    if best ~= nil then
        return best, bestName, bestSrc
    end
    return vehicle.size ~= nil and vehicle.size.width or 3, nil, "tracteur"
end

-- (21/11) régime moteur au plus haut pendant le tassage : la plage de régime demandée au moteur (celle d'une prise de
-- force) commence à FULL_RPM du régime maxi ; remise comme avant à la fin
ADSiloTools.FULL_RPM = 0.95

function ADSiloTools.setFullPower(vehicle, on)
    local motor = vehicle.getMotor ~= nil and vehicle:getMotor() or nil
    if motor == nil or motor.getRequiredMotorRpmRange == nil then
        return
    end
    if on and motor.fpSiloRpm == nil then
        local own = rawget(motor, "getRequiredMotorRpmRange")
        local base = motor.getRequiredMotorRpmRange
        motor.fpSiloRpm = { own = own }
        motor.getRequiredMotorRpmRange = function(m, ...)
            local lo, hi = base(m, ...)
            local top = m.maxRpm or hi
            if top ~= nil and hi ~= nil then
                return math.max(lo or 0, math.min(hi, top * ADSiloTools.FULL_RPM)), hi
            end
            return lo, hi
        end
        log("%s : regime moteur au plus haut pour le tassage (%.0f tr/min et plus)", nameOf(vehicle), (motor.maxRpm or 0) * ADSiloTools.FULL_RPM)
    elseif not on and motor.fpSiloRpm ~= nil then
        motor.getRequiredMotorRpmRange = motor.fpSiloRpm.own -- nil : fonction du jeu
        motor.fpSiloRpm = nil
        log("%s : regime moteur normal", nameOf(vehicle))
    end
end

local function setDown(tool, down)
    local done = false
    if down and tool.aiImplementStartLine ~= nil then
        done = FarmPilotCall(tool.aiImplementStartLine, tool) -- baissé (et en route) comme par l'ouvrier du jeu
    elseif not down and tool.aiImplementEndLine ~= nil then
        done = FarmPilotCall(tool.aiImplementEndLine, tool)
    end
    local attacher = tool.getAttacherVehicle ~= nil and tool:getAttacherVehicle() or nil
    if attacher ~= nil and attacher.getAttacherJointIndexFromObject ~= nil and attacher.setJointMoveDown ~= nil then
        local okI, index = FarmPilotCall(attacher.getAttacherJointIndexFromObject, attacher, tool)
        if okI and index ~= nil then
            FarmPilotCall(attacher.setJointMoveDown, attacher, index, down)
            done = true
        end
    end
    return done
end

-- bladeUp : la lame reste levée (tasser sans pousser), seul le rouleau descend
function ADSiloTools.lower(vehicle, down, bladeUp)
    local tools = {}
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        if not (down and bladeUp and t.spec_leveler ~= nil) then
            table.insert(tools, t)
        end
    end
    for _, t in ipairs(tools) do
        setDown(t, down)
        t.fpSiloDown = down
        local spec = t.spec_attacherJointControl
        if not down and spec ~= nil then
            spec.heightTargetAlpha = -1 -- plus de réglage de hauteur : le relevage reprend la main
        end
    end
    if #tools > 0 then
        log("%s : %s %s", nameOf(vehicle), down and "baisse" or "leve", #tools == 1 and nameOf(tools[1]) or (#tools .. " outils"))
    end
end

-- (16/11) une sorte d'outil seulement : « blade » (lame) ou « roller » (rouleau de silo) ; journal au changement
function ADSiloTools.setKind(vehicle, kind, down)
    local changed = {}
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        local isBlade = t.spec_leveler ~= nil
        if (kind == "blade") == isBlade then
            if t.fpSiloDown ~= down then
                t.fpSiloDown = down
                table.insert(changed, t)
            end
            setDown(t, down)
            local spec = t.spec_attacherJointControl
            if not down and spec ~= nil then
                spec.heightTargetAlpha = -1
            end
        end
    end
    if #changed > 0 then
        log("%s : %s %s", nameOf(vehicle), down and "baisse" or "leve", #changed == 1 and nameOf(changed[1]) or (#changed .. " outils"))
    end
end

-- (16/11) lame devant (true) ou derrière (false) le tracteur ; nil sans lame. Les outils peuvent être inversés :
-- lame derrière et rouleau devant
function ADSiloTools.bladeAtFront(vehicle)
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        if t.spec_leveler ~= nil and t.rootNode ~= nil then
            local x, y, z = getWorldTranslation(t.rootNode)
            local _, _, lz = worldToLocal(vehicle.components[1].node, x, y, z)
            return lz > 0
        end
    end
    return nil
end

function ADSiloTools.hasRoller(vehicle)
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        if t.spec_bunkerSiloCompacter ~= nil and t.spec_leveler == nil then
            return true
        end
    end
    return false
end

-- lame à vérins réglables (attacherJointControl) : tenue à cfg.blade m au-dessus du sol sous elle
function ADSiloTools.holdBlade(vehicle, height)
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        local spec = t.spec_attacherJointControl
        local lev = t.spec_leveler
        local node = lev ~= nil and lev.nodes ~= nil and lev.nodes[1] ~= nil and lev.nodes[1].node or nil
        if spec ~= nil and spec.heightController ~= nil and node ~= nil then
            local x, y, z = getWorldTranslation(node)
            local ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, x, y, z)
            local err = y - (ground + (height or 0)) -- > 0 : trop haute
            local alpha = spec.heightController.moveAlpha or 0
            if err > ADSiloTools.BLADE_BAND then
                spec.heightTargetAlpha = math.min(1, alpha + ADSiloTools.BLADE_STEP)
            elseif err < -ADSiloTools.BLADE_BAND then
                spec.heightTargetAlpha = math.max(0, alpha - ADSiloTools.BLADE_STEP)
            else
                spec.heightTargetAlpha = -1
            end
        end
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- (21/11) Dépli / repli des outils de silo (lame, rouleau) : même lecture que FieldWorkTaskUnfold.lua
-- ------------------------------------------------------------------------------------------------------------
ADSiloTools.FOLD_MIN = 1000             -- ms d'attente au moins (le mouvement commence à l'image suivante)
ADSiloTools.FOLD_TIMEOUT = 30000        -- ms au plus, puis suite (ATTENTION au journal)
ADSiloTools.FOLD_RETRY = 1000           -- ms entre deux ordres au même outil (un ordre = un message réseau)

local function foldSpec(t)
    local f = t ~= nil and t.spec_foldable or nil
    if f ~= nil and f.foldingParts ~= nil and #f.foldingParts > 0 and t.setFoldState ~= nil then
        return f
    end
    return nil
end

local function isUnfolded(t, f)
    if f.foldMiddleAnimTime ~= nil and f.foldAnimTime ~= nil and math.abs(f.foldAnimTime - f.foldMiddleAnimTime) < 0.01 then
        return true -- position du milieu acceptée
    end
    if t.getIsUnfolded ~= nil then
        local ok, unfolded = FarmPilotCall(t.getIsUnfolded, t)
        if ok and unfolded ~= nil then
            return unfolded == true
        end
    end
    return true
end

local function isFolded(f)
    local t = f.foldAnimTime or 0
    if (f.turnOnFoldDirection or 1) < 0 then
        return t >= 0.99
    end
    return t <= 0.01
end

local function isLowered(t)
    if t.getIsLowered == nil then
        return false
    end
    local ok, lowered = FarmPilotCall(t.getIsLowered, t, false)
    return ok and lowered == true
end

-- ordre de dépli (dir = sens de travail) ou de repli (dir = -sens de travail), une fois par FOLD_RETRY ; rend
-- true si l'outil est encore à attendre
local function foldTo(t, f, dir, now)
    if (f.foldMoveDirection or 0) == dir then
        return true -- déjà en route
    end
    if isLowered(t) then
        return true -- relevé d'abord (ADSiloTools.lower), le jeu refuse de plier un outil baissé
    end
    if t.fpSiloFoldTry ~= nil and now - t.fpSiloFoldTry < ADSiloTools.FOLD_RETRY then
        return true
    end
    t.fpSiloFoldTry = now
    if t.getIsFoldAllowed ~= nil then
        local ok, allowed, warning = FarmPilotCall(t.getIsFoldAllowed, t, dir, false)
        if ok and allowed == false then
            t.fpSiloFoldWhy = warning ~= nil and tostring(warning) or "refusé par le jeu"
            return true
        end
    end
    t.fpSiloFoldWhy = nil
    -- jusqu'au bout : la tâche ne passe jamais par la position du milieu pour baisser l'outil
    FarmPilotCall(t.setFoldState, t, dir, false)
    return true
end

-- outils de silo à déplier (true) ou à replier (false), et ordres donnés ; rend la liste des outils encore à attendre
function ADSiloTools.foldStep(vehicle, unfold, now)
    local waiting = {}
    for _, t in ipairs(ADSiloTools.list(vehicle)) do
        local f = foldSpec(t)
        if f ~= nil then
            local dir = f.turnOnFoldDirection or 1
            local moving = (f.foldMoveDirection or 0) ~= 0 and f.foldAnimTime ~= nil and f.foldAnimTime > 0.001 and f.foldAnimTime < 0.999
            local done
            if unfold then
                done = isUnfolded(t, f) and not (moving and f.foldMoveDirection == dir)
            else
                done = isFolded(f) and not moving
            end
            if not done then
                if unfold then
                    foldTo(t, f, dir, now)
                else
                    foldTo(t, f, -dir, now)
                end
                table.insert(waiting, t)
            end
        end
    end
    return waiting
end

local function names(list)
    local out = {}
    for _, t in ipairs(list) do
        local s = nameOf(t)
        if t.fpSiloFoldWhy ~= nil then
            s = s .. " (" .. t.fpSiloFoldWhy .. ")"
        end
        table.insert(out, s)
    end
    return table.concat(out, ", ")
end
ADSiloTools.names = names

-- ------------------------------------------------------------------------------------------------------------
-- Lancer / arrêter (serveur)
-- ------------------------------------------------------------------------------------------------------------
-- raison du refus, ou nil
function ADSiloJob.refusal(vehicle, silo)
    if silo == nil then
        return "gui_ad_silo_noSilo"
    end
    if not ADSiloCompactor.isFilling(silo) then
        return "gui_ad_silo_closed"
    end
    if not ADSiloCompactor.isCompactorCandidate(vehicle) then
        return "gui_ad_silo_hasTrailer"
    end
    local other = ADSiloCompactor.getCompactor(silo)
    if other ~= nil and other ~= vehicle then
        return "gui_ad_silo_busy"
    end
    return nil
end

function ADSiloJob.isRunning(vehicle)
    local task = vehicle.ad ~= nil and vehicle.ad.taskModule ~= nil and vehicle.ad.taskModule:getActiveTask() or nil
    return vehicle.ad.fpSiloJob ~= nil and vehicle.ad.stateModule:isActive() or (task ~= nil and task.fpSiloCompact == true)
end

function ADSiloJob.start(vehicle, silo)
    local why = ADSiloJob.refusal(vehicle, silo)
    if why ~= nil then
        log("%s : tassage refuse (%s)", nameOf(vehicle), why)
        AutoDriveMessageEvent.sendMessageOrNotification(vehicle, ADMessagesManager.messageTypes.WARN, "$l10n_AD_Driver_of; %s: $l10n_" .. why .. ";", 5000, vehicle.ad.stateModule:getName())
        return false
    end
    local sm = vehicle.ad.stateModule
    if sm:isActive() then
        vehicle:stopAutoDrive()
    end
    local cx, cz = ADSiloJob.center(silo)
    ADSiloJob.selectSilo(vehicle, silo)
    vehicle.ad.fpSiloJob = { x = cx, z = cz }
    sm:setMode(AutoDrive.MODE_COMPACT or AutoDrive.MODE_DRIVETO)
    log("%s : demarre le tassage (silo %.0f, %.0f)", nameOf(vehicle), cx, cz)
    sm:getCurrentMode():start(AutoDrive.USER_PLAYER)
    return true
end

function ADSiloJob.stop(vehicle)
    local wasRunning = ADSiloJob.isRunning(vehicle)
    vehicle.ad.fpSiloJob = nil
    if wasRunning and vehicle.ad.stateModule:isActive() then
        log("%s : tassage arrete par le joueur", nameOf(vehicle))
        vehicle:stopAutoDrive()
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- HUD : roue dentée « Tassage » (même case que la roue du semoir, mode « Tassage » seulement)
-- ------------------------------------------------------------------------------------------------------------
function ADSiloJob.gearShown(vehicle)
    return vehicle ~= nil and vehicle.ad ~= nil and vehicle.ad.stateModule ~= nil
        and AutoDrive.MODE_COMPACT ~= nil and vehicle.ad.stateModule:getMode() == AutoDrive.MODE_COMPACT
end

function ADSiloJob.hudGear(vehicle, status, toolTip)
    if status ~= nil and status ~= "none" then
        return status, toolTip
    end
    if not ADSiloJob.gearShown(vehicle) then
        return status, toolTip
    end
    return ADSiloJob.isRunning(vehicle) and "ok" or "todo", "gui_ad_silo_tooltip"
end

function ADSiloJob.onGear(vehicle, button, isDown, isUp)
    if button == 1 and isUp then
        if ADSiloCompactGui ~= nil then
            ADSiloCompactGui.open(vehicle)
        end
        return true
    end
    if button > 0 and button < 4 and isDown then
        return true, true
    end
    return false
end

-- ------------------------------------------------------------------------------------------------------------
-- Tâche du tasseur
-- ------------------------------------------------------------------------------------------------------------
SiloCompactTask = ADInheritsFrom(AbstractTask)

SiloCompactTask.STATE_IN = 1            -- aller dans le couloir (outil baissé)
SiloCompactTask.STATE_OUT = 2           -- retour à l'entrée (outil levé)
SiloCompactTask.STATE_TO_WAIT = 3
SiloCompactTask.STATE_WAITING = 4
SiloCompactTask.STATE_UNFOLD = 5        -- (21/11) dépli des outils avant la première descente, tracteur arrêté
SiloCompactTask.STATE_FOLD = 6          -- (21/11) repli des outils à la fin, tracteur arrêté

function SiloCompactTask:new(vehicle, silo)
    local o = SiloCompactTask:create()
    o.vehicle = vehicle
    o.silo = silo
    o.fpSiloCompact = true
    return o
end

SiloCompactTask.PUSH_DIFF = 0.3 -- m : tas plus haut côté entrée que côté fond = la lame pousse dans le fond

-- (21/11) recul dans l'axe du couloir
SiloCompactTask.BACK_LOOK = 4.5         -- m, point visé derrière le tracteur sur l'axe du couloir
SiloCompactTask.BACK_STEER_FULL = 45    -- ° vers le point visé pour braquer à fond (AIVehicleUtil.driveInDirection)
SiloCompactTask.BACK_STEER_MAX = 15     -- ° au plus vers le point visé : un tiers du braquage
SiloCompactTask.BACK_MAX_HEADING = 10   -- °, écart de cap avec l'axe : il se redresse
SiloCompactTask.BACK_MAX_OFFSET = 1     -- m, écart avec l'axe : il se redresse
SiloCompactTask.FIX_STOP_TIME = 2000    -- ms au plus pour s'arrêter avant de repartir en avant
SiloCompactTask.FIX_DIST = 6            -- m au plus en marche avant pour se redresser
SiloCompactTask.FIX_MIN_DIST = 1.5      -- m au moins, puis fin dès qu'il est droit (FIX_OK_HEADING)
SiloCompactTask.FIX_OK_HEADING = 3      -- °, cap redressé (l'écart avec l'axe se rattrape en reculant)
SiloCompactTask.FIX_MAX_TIME = 12000    -- ms au plus en marche avant
SiloCompactTask.FIX_SPEED = 4           -- km/h
SiloCompactTask.FIX_GRACE = 2           -- m de recul en plus de la marche avant faite, avant un autre redressement :
                                        -- il gagne toujours vers la sortie, jamais de va-et-vient qui l'enfonce
SiloCompactTask.FIX_LOOK = 25           -- m, point visé loin devant sur l'axe : il remet son cap droit sans
                                        -- partir de travers dans l'autre sens

-- couloirs selon la largeur de travail (refaits une fois les outils dépliés : la largeur Auto se mesure dépliée)
function SiloCompactTask:buildLanes()
    local v = self.vehicle
    local x, _, z = getWorldTranslation(v.components[1].node)
    local w = ADSiloTools.workWidth(v, self.cfg)
    local minAcross = w / 2 + ADSiloCompactor.WALL_MARGIN
    local maxAcross = self.g.width - minAcross
    self.lanes = {}
    if maxAcross <= minAcross then
        self.lanes = { self.g.width / 2 }
    else
        local n = math.max(1, math.ceil((maxAcross - minAcross) / (w * ADSiloCompactor.LANE_OVERLAP)) + 1)
        for i = 1, n do
            table.insert(self.lanes, minAcross + (maxAcross - minAcross) * (i - 1) / math.max(1, n - 1))
        end
    end
    local localAcross = ADSiloCompactor.toLocal(self.g, x, z)
    self.lane = 1
    for i, a in ipairs(self.lanes) do
        if math.abs(a - localAcross) < math.abs(self.lanes[self.lane] - localAcross) then
            self.lane = i
        end
    end
    self.laneWidth = w
end

function SiloCompactTask:setUp()
    local v = self.vehicle
    self.cfg = ADSiloJob.getCfg(v)
    local g0 = ADSiloCompactor.getGeometry(self.silo)
    local x, _, z = getWorldTranslation(v.components[1].node)
    local across, along = ADSiloCompactor.toLocal(g0, x, z)
    local flip
    if along < 0 or along > g0.length then
        flip = along > g0.length -- dehors : entrée = bout le plus proche
    else
        -- dedans : l'entrée est derrière lui s'il est entré en avant
        local dx, _, dz = AutoDrive.localDirectionToWorld(v, 0, 0, 1)
        flip = (dx * g0.vx + dz * g0.vz) < 0
    end
    self.g = ADSiloCompactor.getEntryGeometry(self.silo, flip)
    self.hasWall = ADSiloCompactor.hasBackWall(self.silo)
    self.reverseIn = self.cfg.dir == ADSiloJob.DIR_REVERSE
    -- (16/11) travail autonome : aller lame en tête lame baissée (pousse au fond ou égalise, choisi
    -- à chaque passage, voir decideBlade), retour en marche arrière lame levée ; le rouleau tasse dans les deux sens
    local blade = ADSiloTools.hasBlade(v)
    self.hasBladeTool = blade
    self.hasRollerTool = ADSiloTools.hasRoller(v)
    if blade and not self.hasWall and self.cfg.push == ADSiloJob.PUSH_WALL then
        log("%s : silo traversant, rien pour pousser contre : egalise seulement", nameOf(v))
    end
    if blade and self.cfg.push ~= ADSiloJob.PUSH_NONE then
        -- l'aller se fait lame en tête : marche avant lame devant, marche arrière lame derrière
        self.bladeFront = ADSiloTools.bladeAtFront(v) ~= false
        self.reverseIn = not self.bladeFront
    end
    -- bout de l'aller : mur moins outil et marge (silo à fond), bord du silo (traversant)
    if self.hasWall then
        self.inAlong = self.g.length - ADSiloCompactor.END_MARGIN - ADSiloTools.overhang(v, not self.reverseIn)
    else
        self.inAlong = self.g.length - 0.5
    end
    self.inAlong = math.max(4, self.inAlong)
    self.outAlong = -(ADSiloTools.overhang(v, self.reverseIn) + 3)
    -- couloirs
    self:buildLanes()
    self.silo.fpCompactor = v
    self.silo.fpLastTrailerTime = self.silo.fpLastTrailerTime or g_time
    self.fullMsgSent = false
    self.done = false
    local _, alongNow = ADSiloCompactor.toLocal(self.g, x, z)
    -- arrivé au fond (ancien lancement par un marqueur au fond) : il commence par ressortir
    local first = alongNow > 5 and SiloCompactTask.STATE_OUT or SiloCompactTask.STATE_IN
    -- (21/11) outils repliés : dépli d'abord, tracteur arrêté, puis premier état
    local folded = ADSiloTools.foldStep(v, true, g_time)
    if #folded > 0 then
        ADSiloTools.lower(v, false)
        self.foldStep = { unfold = true, start = g_time, nextState = first }
        self:setState(SiloCompactTask.STATE_UNFOLD)
        log("%s : outils replies (%s) : depli avant la premiere descente dans le couloir, tracteur arrete", nameOf(v), names(folded))
    else
        self:setState(first)
    end
    log("%s : tasse le silo (%s, %.0f x %.0f m, %d couloirs de %.1f m, entree %s, lame %s, %.0f t, tassage %d %%)", nameOf(v),
        self.hasWall and "a fond" or "traversant", self.g.width, self.g.length, #self.lanes, self.laneWidth or 0, self.reverseIn and "en marche arriere" or "en marche avant",
        not blade and "aucune" or (self.cfg.push == ADSiloJob.PUSH_NONE and "levee (tasse sans pousser)" or "pousse ou egalise selon le tas") .. (self.hasRollerTool and ", rouleau" or ""),
        (v.getTotalMass ~= nil and v:getTotalMass(false) or 0), ADSiloCompactor.getCompactedPercent(self.silo))
end

function SiloCompactTask:setState(state)
    local old = self.state
    self.state = state
    self.stateSince = g_time
    self.stuckTimer = 0
    self.enteredLane = false
    self.leftSilo = false
    self.backFix = nil
    self.backFixEnd = nil
    self.backFixCount = 0
    if state == SiloCompactTask.STATE_TO_WAIT and old ~= SiloCompactTask.STATE_TO_WAIT then
        self.waitPlace = nil
    end
    local v = self.vehicle
    -- (21/11) régime moteur au plus haut dans le silo (aller, retour, sortie), normal ailleurs
    ADSiloTools.setFullPower(v, state == SiloCompactTask.STATE_IN or state == SiloCompactTask.STATE_OUT or state == SiloCompactTask.STATE_TO_WAIT)
    if state == SiloCompactTask.STATE_IN then
        self.bladeMode, self.bladeHeight = self:decideBlade()
        ADSiloTools.setKind(v, "roller", true)
        ADSiloTools.setKind(v, "blade", self.bladeMode == "push" or self.bladeMode == "level")
    elseif state == SiloCompactTask.STATE_OUT then
        ADSiloTools.setKind(v, "blade", false) -- retour : lame levée, le rouleau continue de tasser
    elseif state == SiloCompactTask.STATE_TO_WAIT or state == SiloCompactTask.STATE_WAITING then
        if old == SiloCompactTask.STATE_IN or old == SiloCompactTask.STATE_OUT then
            ADSiloTools.lower(v, false)
        end
    end
end

-- hauteur du tas (m au-dessus du sol du silo) en un point du couloir ; nil si inconnue
function SiloCompactTask:heapAt(across, along)
    if DensityMapHeightUtil == nil or DensityMapHeightUtil.getHeightAtWorldPos == nil then
        return nil
    end
    local p = ADSiloCompactor.point(self.g, across, along)
    local ground = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, p.x, 0, p.z)
    local ok, y = pcall(DensityMapHeightUtil.getHeightAtWorldPos, p.x, ground, p.z)
    if not ok or y == nil then
        return nil
    end
    return math.max(0, y - ground)
end

-- passage lame baissée : « push » (pousser dans le fond), « level » (égaliser à la hauteur moyenne du tas), « up »
-- (lame levée) ou nil (pas de lame) ; et la hauteur de la lame au-dessus du sol
function SiloCompactTask:decideBlade()
    if not self.hasBladeTool then
        return nil, 0
    end
    if self.cfg.push == ADSiloJob.PUSH_NONE then
        return "up", 0
    end
    local across = self.lanes[self.lane]
    local L = self.inAlong
    local front, back, all, nF, nB = 0, 0, 0, 0, 0
    for i = 0, 4 do
        local hf = self:heapAt(across, L * (0.10 + 0.08 * i))
        local hb = self:heapAt(across, L * (0.58 + 0.08 * i))
        if hf ~= nil then front, nF = front + hf, nF + 1 end
        if hb ~= nil then back, nB = back + hb, nB + 1 end
    end
    local mode, height
    if nF == 0 or nB == 0 then
        -- hauteur du tas inconnue : comme avant (pousse si silo à fond)
        mode = self.hasWall and "push" or "level"
        height = self.cfg.blade
    else
        front, back = front / nF, back / nB
        all = (front + back) / 2
        if self.hasWall and (self.cfg.push == ADSiloJob.PUSH_WALL or front > back + SiloCompactTask.PUSH_DIFF) then
            mode, height = "push", self.cfg.blade
        else
            mode, height = "level", math.max(self.cfg.blade, all)
        end
        log("%s : couloir %d, tas %.2f m cote entree / %.2f m cote fond : %s (lame a %.2f m)", nameOf(self.vehicle), self.lane, front, back,
            mode == "push" and "pousse dans le fond" or "egalise", height)
    end
    return mode, height
end

-- dans le silo ou en train d'en sortir : les bennes attendent
function SiloCompactTask:isInSilo()
    if self.state == SiloCompactTask.STATE_IN or self.state == SiloCompactTask.STATE_OUT or self.state == SiloCompactTask.STATE_TO_WAIT then
        return true
    end
    return ADSiloCompactor.vehicleDistance(self.g, self.vehicle) <= 0
end

function SiloCompactTask:distanceTo(point)
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    return MathUtil.vector2Length(x - point.x, z - point.z)
end

function SiloCompactTask:isStuck(dt)
    if self.vehicle.lastSpeedReal ~= nil and self.vehicle.lastSpeedReal * 3600 < 0.5 then
        self.stuckTimer = self.stuckTimer + dt
    else
        self.stuckTimer = 0
    end
    return self.stuckTimer > ADSiloCompactor.STUCK_TIME or g_time - self.stateSince > ADSiloCompactor.LEG_MAX_TIME
end

-- (21/11) vitesse de tassage du réglage (km/h) ; en marche arrière 1 km/h de moins, SPEED_REV_MAX au plus
function SiloCompactTask:speedFwd()
    return (self.cfg ~= nil and self.cfg.speed) or ADSiloCompactor.SPEED_FWD
end

function SiloCompactTask:speedRev()
    return math.max(ADSiloJob.SPEEDS[1], math.min(ADSiloJob.SPEED_REV_MAX, self:speedFwd() - 1))
end

-- avance vers un point, en avant ou en arrière ; true = arrivé
function SiloCompactTask:go(dt, point, reverse, speed)
    local sdm = self.vehicle.ad.specialDrivingModule
    if reverse then
        local reached = sdm:reverseToTargetLocation(dt, point, speed or self:speedRev())
        return reached or self:distanceTo(point) < 2.5
    end
    sdm:driveToPoint(dt, point, speed or self:speedFwd(), false, 0.5, speed or self:speedFwd(), true)
    return self:distanceTo(point) < 2.5
end

SiloCompactTask.WAIT_ROAD_CLEAR = 8     -- (21/11) m, aucune route AutoDrive plus près de la place d'attente
SiloCompactTask.WAIT_ROAD_SCAN = 60     -- m, points du réseau regardés autour de la place

local function segDist(px, pz, ax, az, bx, bz)
    local dx, dz = bx - ax, bz - az
    local l2 = dx * dx + dz * dz
    local t = l2 > 0 and math.max(0, math.min(1, ((px - ax) * dx + (pz - az) * dz) / l2)) or 0
    local cx, cz = ax + dx * t, az + dz * t
    return math.sqrt((px - cx) ^ 2 + (pz - cz) ^ 2)
end

-- (21/11) distance de la route AutoDrive la plus proche (points et liaisons) ; math.huge si aucune
function SiloCompactTask.roadDistance(p)
    if ADGraphManager == nil or ADGraphManager.getWayPointsInRange == nil then
        return math.huge
    end
    local best = math.huge
    local ok, ids = FarmPilotCall(ADGraphManager.getWayPointsInRange, ADGraphManager, p, -1, SiloCompactTask.WAIT_ROAD_SCAN)
    for _, id in ipairs(ok and ids or {}) do
        local wp = ADGraphManager:getWayPointById(id)
        if wp ~= nil and wp.x ~= nil then
            best = math.min(best, MathUtil.vector2Length(wp.x - p.x, wp.z - p.z))
            for _, outId in pairs(wp.out or {}) do
                local o = ADGraphManager:getWayPointById(outId)
                if o ~= nil and o.x ~= nil then
                    best = math.min(best, segDist(p.x, p.z, wp.x, wp.z, o.x, o.z))
                end
            end
        end
    end
    return best
end

-- place « sur le côté » : le côté sans route à moins de WAIT_ROAD_CLEAR m (le plus loin des routes si les deux sont
-- libres) ; aucun côté libre : marqueur d'attente choisi s'il y en a un, sinon le côté le plus loin des routes
function SiloCompactTask:chooseWaitSide()
    local sides = {
        { name = "gauche", p = ADSiloCompactor.point(self.g, -ADSiloCompactor.WAIT_SIDE, -ADSiloCompactor.WAIT_ALONG) },
        { name = "droit", p = ADSiloCompactor.point(self.g, self.g.width + ADSiloCompactor.WAIT_SIDE, -ADSiloCompactor.WAIT_ALONG) } }
    for _, sd in ipairs(sides) do
        sd.road = math.min(1e6, SiloCompactTask.roadDistance(sd.p)) -- 1e6 : aucune route autour
    end
    local nearLeft = self.lanes[self.lane] < self.g.width / 2
    -- à égalité (aucune route des deux côtés), le côté du couloir comme avant
    table.sort(sides, function(a, b)
        if math.abs(a.road - b.road) < 0.01 then
            return (a.name == "gauche") == nearLeft
        end
        return a.road > b.road
    end)
    local best = sides[1]
    local function d(x) return x >= 1e6 and "aucune" or string.format("%.0f m", x) end
    local left = sides[1].name == "gauche" and sides[1] or sides[2]
    local right = sides[1].name == "droit" and sides[1] or sides[2]
    if best.road < SiloCompactTask.WAIT_ROAD_CLEAR then
        local m = ADSiloJob.markerPoint(self.cfg.marker)
        if m ~= nil then
            log("%s : place d'attente : route AutoDrive a moins de %d m des deux cotes (gauche %s, droit %s) : marqueur « %s »", nameOf(self.vehicle),
                SiloCompactTask.WAIT_ROAD_CLEAR, d(left.road), d(right.road), tostring(self.cfg.marker))
            return m
        end
        log("%s : ATTENTION place d'attente : route AutoDrive a moins de %d m des deux cotes, aucun marqueur d'attente : cote %s (route a %s)", nameOf(self.vehicle),
            SiloCompactTask.WAIT_ROAD_CLEAR, best.name, d(best.road))
        return best.p
    end
    log("%s : place d'attente cote %s de l'entree (route la plus proche %s, autre cote %s)", nameOf(self.vehicle), best.name, d(best.road), d(sides[2].road))
    return best.p
end

function SiloCompactTask:waitTarget()
    if self.cfg.wait == ADSiloJob.WAIT_MARKER then
        local p = ADSiloJob.markerPoint(self.cfg.marker)
        if p ~= nil and ADSiloCompactor.distanceTo(self.g, p.x, p.z) > 3 and ADSiloCompactor.distanceTo(self.g, p.x, p.z) < ADSiloJob.WAIT_MARKER_RANGE then
            return p
        end
    end
    -- (21/11) côté choisi une fois par sortie (setState remet le choix à zéro)
    if self.waitPlace == nil then
        self.waitPlace = self:chooseWaitSide()
    end
    return self.waitPlace
end

-- (21/11) position dans le couloir : avancée sur l'axe, écart avec l'axe (m), écart de cap (°) avec le sens où le
-- tracteur regarde quand il recule hors du silo (vers le fond)
function SiloCompactTask:laneState(across)
    local v = self.vehicle
    local x, _, z = getWorldTranslation(v.components[1].node)
    local a, along = ADSiloCompactor.toLocal(self.g, x, z)
    local fx, _, fz = AutoDrive.localDirectionToWorld(v, 0, 0, 1)
    local dot = fx * self.g.vx + fz * self.g.vz
    local cross = fx * self.g.vz - fz * self.g.vx
    return along, a - across, math.deg(math.atan2(cross, dot))
end

-- (21/11) recul dans l'axe du couloir jusqu'à toAlong (vers l'entrée) ; true = arrivé. Point visé à BACK_LOOK m
-- derrière sur l'axe, braquage limité ; trop de travers : arrêt, marche avant dans le couloir, puis recul
function SiloCompactTask:reverseInLane(dt, across, toAlong)
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule
    local T = SiloCompactTask
    local along, offset, heading = self:laneState(across)
    local fix = self.backFix
    if fix == nil and along <= toAlong + 0.5 then
        return true
    end
    -- après un redressement : recul d'au moins la marche avant faite + FIX_GRACE avant d'en refaire un (il gagne
    -- toujours vers la sortie, au plus un redressement tous les FIX_GRACE m)
    local grace = self.backFixEnd ~= nil and along > self.backFixEnd
    if fix == nil and not grace and (math.abs(heading) > T.BACK_MAX_HEADING or math.abs(offset) > T.BACK_MAX_OFFSET) then
        self.backFixCount = (self.backFixCount or 0) + 1
        fix = { stage = "stop", since = g_time, along = along, start = along }
        self.backFix = fix
        log("%s : recul couloir %d de travers (cap %.1f deg, ecart %.2f m de l'axe, a %.1f m de l'entree) : arret, marche avant dans le couloir pour se redresser (%d)",
            nameOf(v), self.lane, heading, offset, along, self.backFixCount)
    end
    if fix ~= nil then
        if fix.stage == "stop" then
            sdm:stopVehicle()
            sdm:update(dt)
            if (v.lastSpeedReal or 0) * 3600 < 0.5 or g_time - fix.since > T.FIX_STOP_TIME then
                fix.stage, fix.since, fix.along = "forward", g_time, along
            end
            return false
        end
        -- marche avant vers un point sur l'axe devant lui, sans dépasser le bout de l'aller
        local moved = along - fix.along
        local straight = math.abs(heading) <= T.FIX_OK_HEADING
        local done = moved >= T.FIX_DIST or (moved >= T.FIX_MIN_DIST and straight) or along >= self.inAlong - 0.5 or g_time - fix.since > T.FIX_MAX_TIME
        if done then
            log("%s : redresse de %.1f m en marche avant (cap %.1f deg, ecart %.2f m) : recul a nouveau", nameOf(v), moved, heading, offset)
            self.backFix = nil
            self.backFixEnd = fix.start - T.FIX_GRACE -- là où il avait commencé, moins FIX_GRACE
            self.stuckTimer = 0
            return false
        end
        local p = ADSiloCompactor.point(self.g, across, along + T.FIX_LOOK) -- direction seulement ; arrêt avant inAlong
        sdm:driveToPoint(dt, p, T.FIX_SPEED, false, 0.5, T.FIX_SPEED, true)
        return false
    end
    -- recul : point visé sur l'axe du couloir, derrière lui
    local cdm = v.ad.collisionDetectionModule
    if cdm ~= nil and cdm.checkReverseCollision ~= nil and cdm:checkReverseCollision() then
        sdm:stopAndHoldVehicle(dt)
        return false
    end
    local p = ADSiloCompactor.point(self.g, across, along - T.BACK_LOOK)
    local node = v.getAIDirectionNode ~= nil and v:getAIDirectionNode() or v.components[1].node
    local lx, lz = AutoDrive.getDriveDirection(v, p.x, p.y, p.z, node)
    lx, lz = -lx, -lz -- même convention que le recul seul d'AutoDrive (ADSpecialDrivingModule:reverseToPoint)
    local angle = math.deg(math.acos(math.max(-1, math.min(1, lz))))
    if angle > T.BACK_STEER_MAX then
        local a = math.rad(T.BACK_STEER_MAX)
        lx, lz = (lx >= 0 and 1 or -1) * math.sin(a), math.cos(a)
    end
    if sdm.releaseVehicle ~= nil then
        sdm:releaseVehicle()
    end
    if v.startMotor ~= nil and v.getIsMotorStarted ~= nil and not v:getIsMotorStarted() and (v.getCanMotorRun == nil or v:getCanMotorRun()) then
        v:startMotor()
    end
    local stored = AutoDrive.smootherDriving
    AutoDrive.smootherDriving = false
    AutoDrive.driveInDirection(v, dt, T.BACK_STEER_FULL, 0.4, 0.2, 20, true, false, lx, lz, self:speedRev(), 1)
    AutoDrive.smootherDriving = stored
    return false
end

-- (21/11) retour vers la sortie du silo : en marche arrière dans l'axe (aller en marche avant), sinon en avant
function SiloCompactTask:goOut(dt, across)
    if not self.reverseIn then
        return self:reverseInLane(dt, across, self.outAlong)
    end
    return self:go(dt, ADSiloCompactor.point(self.g, across, self.outAlong), false)
end

-- (21/11) tracteur et outils côté silo sortis du silo (bout ouvert de l'entrée)
function SiloCompactTask:isOutOfSilo()
    local x, _, z = getWorldTranslation(self.vehicle.components[1].node)
    local _, along = ADSiloCompactor.toLocal(self.g, x, z)
    return along + ADSiloTools.overhang(self.vehicle, not self.reverseIn) <= 0
end

-- (21/11) retour bloqué encore dans le silo : il reste dans l'axe de son couloir et continue de reculer (jamais de
-- demi-tour dans le silo) ; journal au plus une fois par STUCK_TIME
function SiloCompactTask:holdBackInLane(why)
    local v = self.vehicle
    self.stuckTimer = 0
    self.stateSince = g_time
    if self.backStuckLog == nil or g_time - self.backStuckLog >= ADSiloCompactor.STUCK_TIME then
        self.backStuckLog = g_time
        local cdm = v.ad ~= nil and v.ad.collisionDetectionModule or nil
        local okC, hit = false, nil
        if cdm ~= nil and cdm.checkReverseCollision ~= nil then
            okC, hit = FarmPilotCall(cdm.checkReverseCollision, cdm)
        end
        log("%s : %s bloque dans le silo (couloir %d, obstacle detecte derriere : %s) : reste dans l'axe et continue %s, pas de demi-tour", nameOf(v),
            why, self.lane, okC and (hit and "oui" or "non") or "?", self.reverseIn and "en marche avant" or "en marche arriere")
    end
end

-- (21/11) dépli (début) ou repli (fin) des outils, tracteur arrêté
function SiloCompactTask:updateFold(dt)
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule
    sdm:stopVehicle()
    sdm:update(dt)
    local st = self.foldStep
    local elapsed = g_time - st.start
    local waiting = ADSiloTools.foldStep(v, st.unfold, g_time)
    if elapsed < ADSiloTools.FOLD_MIN then
        return
    end
    if #waiting > 0 and elapsed < ADSiloTools.FOLD_TIMEOUT then
        return
    end
    if #waiting > 0 then
        log("%s : ATTENTION %s toujours %s apres %.0f s (%s) : suite quand meme", nameOf(v), names(waiting), st.unfold and "replie" or "deplie",
            elapsed / 1000, st.unfold and "depli refuse par le jeu ?" or "repli refuse par le jeu ?")
    else
        log("%s : outils %s en %.1f s", nameOf(v), st.unfold and "deplies" or "replies", elapsed / 1000)
    end
    self.foldStep = nil
    if st.unfold then
        local before = self.laneWidth
        self:buildLanes()
        if before ~= nil and math.abs((self.laneWidth or 0) - before) > 0.05 then
            log("%s : largeur de travail mesuree depliee %.1f m (%.1f m replie) : %d couloirs", nameOf(v), self.laneWidth or 0, before, #self.lanes)
        end
        self:setState(st.nextState)
    else
        self:finished()
    end
end

-- le point est-il derrière le tracteur
function SiloCompactTask:isBehind(point)
    local x, y, z = getWorldTranslation(self.vehicle.components[1].node)
    local _, _, lz = AutoDrive.worldToLocal(self.vehicle, point.x, y, point.z)
    return lz < 0
end

function SiloCompactTask:update(dt)
    if self.done then
        return
    end
    local v = self.vehicle
    local sdm = v.ad.specialDrivingModule

    if self.state == SiloCompactTask.STATE_UNFOLD or self.state == SiloCompactTask.STATE_FOLD then
        self:updateFold(dt)
        return
    end

    if not ADSiloCompactor.isFilling(self.silo) then
        log("%s : silo plus en remplissage (etat %s), fin du tassage", nameOf(v), tostring(self.silo.state))
        AutoDriveMessageEvent.sendMessageOrNotification(v, ADMessagesManager.messageTypes.INFO, "$l10n_AD_Driver_of; %s: $l10n_AD_fp_silo_compactDone;", 5000, v.ad.stateModule:getName())
        self:finished()
        return
    end

    local percent = ADSiloCompactor.getCompactedPercent(self.silo)
    if self.silo.fpTrailerNear and (self.state == SiloCompactTask.STATE_IN or self.state == SiloCompactTask.STATE_OUT) then
        log("%s : benne en approche, sort du silo (tassage %d %%)", nameOf(v), percent)
        self:setState(SiloCompactTask.STATE_TO_WAIT)
    end

    local across = self.lanes[self.lane]
    if self.state == SiloCompactTask.STATE_IN then
        local entry = ADSiloCompactor.point(self.g, across, 3)
        local far = ADSiloCompactor.point(self.g, across, self.inAlong)
        if not self.enteredLane and self:distanceTo(entry) < 2.5 then
            self.enteredLane = true
        end
        local aim = self.enteredLane and far or entry
        local reached = self:go(dt, aim, self.reverseIn)
        if self.bladeMode == "push" or self.bladeMode == "level" then
            ADSiloTools.holdBlade(v, self.bladeHeight or self.cfg.blade)
        end
        if (self.enteredLane and (reached and aim == far or self:isStuck(dt))) or (not self.enteredLane and g_time - self.stateSince > ADSiloCompactor.LEG_MAX_TIME) then
            self:setState(SiloCompactTask.STATE_OUT)
        end

    elseif self.state == SiloCompactTask.STATE_OUT then
        local back = self:goOut(dt, across)
        if not back and self:isStuck(dt) then
            -- (21/11) bloqué : couloir suivant seulement une fois sorti du silo, sinon il continue de reculer dans l'axe
            if self:isOutOfSilo() then
                back = true
            else
                self:holdBackInLane("retour")
            end
        end
        if back then
            self.lane = (self.lane % #self.lanes) + 1
            if self.lane == 1 then
                log("%s : un tour du silo, tassage %d %%", nameOf(v), percent)
                if percent >= 100 and g_time - (self.silo.fpLastTrailerTime or 0) > ADSiloCompactor.IDLE_TIME then
                    self:setState(SiloCompactTask.STATE_TO_WAIT)
                    return
                end
            end
            self:setState(SiloCompactTask.STATE_IN)
        end

    elseif self.state == SiloCompactTask.STATE_TO_WAIT then
        -- d'abord tout droit hors du silo dans son couloir (jamais en biais vers un mur), puis la place d'attente
        if not self.leftSilo then
            local out = self:goOut(dt, across)
            if not out and self:isStuck(dt) then
                -- (21/11) bloqué encore dans le silo : il continue tout droit vers la sortie, jamais de demi-tour
                if self:isOutOfSilo() then
                    out = true
                else
                    self:holdBackInLane("sortie vers la place d'attente")
                end
            end
            if out then
                self.leftSilo = true
                self.stuckTimer = 0
            end
        else
            local target = self:waitTarget()
            if self:go(dt, target, self:isBehind(target)) or self:isStuck(dt) then
                self:setState(SiloCompactTask.STATE_WAITING)
            end
        end

    elseif self.state == SiloCompactTask.STATE_WAITING then
        sdm:stopVehicle()
        sdm:update(dt)
        local trailerInside = false
        for _, other in pairs(AutoDrive.getAllVehicles()) do
            if other ~= v and other.ad ~= nil and other.ad.stateModule ~= nil and other.ad.stateModule:isActive()
                and ADSiloCompactor.vehicleDistance(self.g, other) <= 0 then
                trailerInside = true
                break
            end
        end
        local busy = self.silo.fpTrailerNear or trailerInside
        if busy then
            self.stateSince = g_time
        elseif percent >= 100 and g_time - (self.silo.fpLastTrailerTime or 0) > ADSiloCompactor.IDLE_TIME then
            if not self.fullMsgSent then
                self.fullMsgSent = true
                log("%s : silo tasse a 100 %%, bachage possible (fait par le joueur)%s", nameOf(v), self.cfg.stop and ", arret demande" or "")
                AutoDriveMessageEvent.sendMessageOrNotification(v, ADMessagesManager.messageTypes.INFO, "$l10n_AD_Driver_of; %s: $l10n_AD_fp_silo_canCover;", 8000, v.ad.stateModule:getName())
                if self.cfg.stop then
                    self:finished()
                    return
                end
            end
        elseif g_time - self.stateSince > 3000 then
            self.fullMsgSent = percent >= 100 and self.fullMsgSent
            log("%s : plus de benne, reprend le tassage couloir %d (tassage %d %%)", nameOf(v), self.lane, percent)
            self:setState(SiloCompactTask.STATE_IN)
        end
    end
end

function SiloCompactTask:abort()
    ADSiloTools.setFullPower(self.vehicle, false)
    if self.state == SiloCompactTask.STATE_IN then
        ADSiloTools.lower(self.vehicle, false)
    end
    if self.silo ~= nil and self.silo.fpCompactor == self.vehicle then
        self.silo.fpCompactor = nil
    end
end

function SiloCompactTask:finished()
    -- (21/11) fin du tassage : outils relevés puis repliés, tracteur arrêté, avant de les ramener ou de se garer
    if self.state ~= SiloCompactTask.STATE_FOLD then
        local v = self.vehicle
        local unfolded = ADSiloTools.foldStep(v, false, g_time)
        if #unfolded > 0 then
            ADSiloTools.lower(v, false)
            self.foldStep = { unfold = false, start = g_time }
            self:setState(SiloCompactTask.STATE_FOLD)
            log("%s : fin du tassage : repli de %s avant de ramener les outils ou de se garer", nameOf(v), names(unfolded))
            return
        end
    end
    self.done = true
    self:abort()
    self.vehicle.ad.taskModule:setCurrentTaskFinished()
end

function SiloCompactTask:getI18nInfo()
    local p = string.format(" (%d %%)", ADSiloCompactor.getCompactedPercent(self.silo))
    if self.state == SiloCompactTask.STATE_WAITING or self.state == SiloCompactTask.STATE_TO_WAIT then
        return "$l10n_AD_fp_silo_waiting;" .. p
    end
    return "$l10n_AD_fp_silo_compacting;" .. p
end

-- ------------------------------------------------------------------------------------------------------------
-- Enveloppes : « Conduire vers »
-- ------------------------------------------------------------------------------------------------------------
-- tassage demandé (fenêtre) ou repris au chargement : va au silo, ou tasse tout de suite s'il y est
function ADSiloJob.startJob(mode)
    local v = mode.vehicle
    local job = v.ad.fpSiloJob
    local silo = ADSiloJob.findSilo(job.x, job.z)
    local why = ADSiloJob.refusal(v, silo)
    if why ~= nil then
        log("%s : tassage impossible (%s)", nameOf(v), why)
        v.ad.fpSiloJob = nil
        AutoDriveMessageEvent.sendMessageOrNotification(v, ADMessagesManager.messageTypes.WARN, "$l10n_AD_Driver_of; %s: $l10n_" .. why .. ";", 5000, v.ad.stateModule:getName())
        if v.ad.stateModule:isActive() then
            v:stopAutoDrive()
        end
        return
    end
    if not v.ad.stateModule:isActive() then
        v:startAutoDrive()
        v.ad.fpSiloJob = job -- (startAutoDrive ne passe pas par stopAutoDrive, gardé par sécurité)
    end
    mode:reset()
    local g = ADSiloCompactor.getGeometry(silo)
    if ADSiloCompactor.vehicleDistance(g, v) < ADSiloJob.NEAR_START then
        mode.fpSiloTask = SiloCompactTask:new(v, silo)
        v.ad.taskModule:addTask(mode.fpSiloTask)
        return
    end
    local wp = ADSiloJob.markerInSilo(silo) or ADSiloJob.entryWayPoint(v, silo)
    if wp == nil then
        log("%s : aucun marqueur dans le silo ni point du reseau devant l'entree", nameOf(v))
        v.ad.fpSiloJob = nil
        AutoDriveMessageEvent.sendMessageOrNotification(v, ADMessagesManager.messageTypes.WARN, "$l10n_AD_Driver_of; %s: $l10n_gui_ad_silo_noRoute;", 6000, v.ad.stateModule:getName())
        v.ad.taskModule:addTask(StopAndDisableADTask:new(v), ADTaskModule.DONT_PROPAGATE)
        return
    end
    log("%s : part au silo (point %s)", nameOf(v), tostring(wp))
    mode.destinationID = wp
    mode.driveToDestinationTask = DriveToDestinationTask:new(v, wp)
    mode.fpSiloDrive = true -- mode « Tassage » : arrivée au silo, voir SiloCompactMode.lua
    v.ad.taskModule:addTask(mode.driveToDestinationTask)
end

local baseDriveToStart = DriveToMode.start
function DriveToMode:start(user)
    local v = self.vehicle
    local sm = v.ad.stateModule
    if v.ad.fpSiloJob == nil and sm.fpSiloJobText ~= nil then
        -- partie rechargée pendant le tassage : il reprend
        local x, z = string.match(sm.fpSiloJobText, "^([%-%d%.]+);([%-%d%.]+)$")
        sm.fpSiloJobText = nil
        if x ~= nil then
            v.ad.fpSiloJob = { x = tonumber(x), z = tonumber(z) }
            log("%s : partie rechargee, reprend le tassage", nameOf(v))
        end
    end
    if v.ad.fpSiloJob ~= nil then
        local ok, err = FarmPilotCall(ADSiloJob.startJob, self)
        if not ok then
            log("%s : ERREUR depart du tassage (%s)", nameOf(v), tostring(err))
            v.ad.fpSiloJob = nil
        end
        return
    end
    return baseDriveToStart(self, user)
end

local baseDriveToFinished = DriveToMode.handleFinishedTask
function DriveToMode:handleFinishedTask()
    local v = self.vehicle
    if self.fpSiloTask ~= nil then
        -- fin du tassage (silo fermé, ou 100 % avec « s'arrêter ») : arrêt comme une arrivée normale
        self.fpSiloTask = nil
        v.ad.fpSiloJob = nil
        v.ad.taskModule:addTask(StopAndDisableADTask:new(v), ADTaskModule.DONT_PROPAGATE)
        return
    end
    if self.driveToDestinationTask ~= nil and v.ad.isStoppingWithError == false and self.destinationID ~= nil
        and self.fpHitch == nil and self.fpSwap == nil then -- attelage / échange de bennes en cours : TrailerHitch.lua d'abord
        local silo = nil
        if v.ad.fpSiloJob ~= nil then
            silo = ADSiloJob.findSilo(v.ad.fpSiloJob.x, v.ad.fpSiloJob.z)
        else
            local wp = ADGraphManager:getWayPointById(self.destinationID)
            silo = wp ~= nil and ADSiloCompactor.getSiloAt(wp.x, wp.z) or nil
        end
        if silo ~= nil and ADSiloJob.refusal(v, silo) == nil then
            self.driveToDestinationTask = nil
            self.fpSiloTask = SiloCompactTask:new(v, silo)
            v.ad.taskModule:addTask(self.fpSiloTask)
            return
        end
        if silo ~= nil then
            log("%s : arrive au silo, tassage impossible (%s), arret", nameOf(v), tostring(ADSiloJob.refusal(v, silo)))
        end
        v.ad.fpSiloJob = nil
    end
    return baseDriveToFinished(self)
end

local baseDriveToReset = DriveToMode.reset
function DriveToMode:reset()
    self.fpSiloTask = nil
    return baseDriveToReset(self)
end

-- arrêt (On/Off, fin, erreur) : le tassage demandé est oublié ; outils levés.
-- Appelé au début d'AutoDrive:stopAutoDrive (une ligne dans Specialization.lua).
function ADSiloJob.onStop(vehicle)
    if vehicle == nil or vehicle.ad == nil then
        return
    end
    vehicle.ad.fpSiloJob = nil
    local task = vehicle.ad.taskModule ~= nil and vehicle.ad.taskModule:getActiveTask() or nil
    if task ~= nil and task.fpSiloCompact == true and not task.done then
        task:abort()
    end
end

-- ------------------------------------------------------------------------------------------------------------
-- Sauvegarde : réglages (#fpSiloCfg) et tassage en cours (#fpSiloJob = « x;z » du silo)
-- ------------------------------------------------------------------------------------------------------------
if ADSavegameResume ~= nil then
    local baseSave = ADSavegameResume.save
    function ADSavegameResume.save(stateModule, xmlFile, key, ...)
        if baseSave ~= nil then
            baseSave(stateModule, xmlFile, key, ...)
        end
        FarmPilotCall(function()
            local v = stateModule.vehicle
            if v == nil or v.ad == nil then
                return
            end
            if v.ad.fpSiloCfg ~= nil then
                xmlFile:setValue(key .. "#fpSiloCfg", ADSiloJob.cfgToText(v.ad.fpSiloCfg))
            elseif stateModule.fpSiloCfgText ~= nil then
                xmlFile:setValue(key .. "#fpSiloCfg", stateModule.fpSiloCfgText)
            end
            local job = v.ad.fpSiloJob
            if job ~= nil and stateModule.active then
                xmlFile:setValue(key .. "#fpSiloJob", string.format("%.2f;%.2f", job.x, job.z))
            elseif stateModule.fpSiloJobText ~= nil then
                xmlFile:setValue(key .. "#fpSiloJob", stateModule.fpSiloJobText) -- pas encore reparti depuis le chargement
            end
        end)
    end

    local baseLoad = ADSavegameResume.load
    function ADSavegameResume.load(stateModule, xmlFile, key, ...)
        if baseLoad ~= nil then
            baseLoad(stateModule, xmlFile, key, ...)
        end
        local function read(name)
            local ok, value = FarmPilotCall(xmlFile.getValue, xmlFile, key .. "#" .. name)
            if ok and type(value) == "string" and value ~= "" then
                return value
            end
            return nil
        end
        stateModule.fpSiloCfgText = read("fpSiloCfg")
        stateModule.fpSiloJobText = read("fpSiloJob")
    end
end
