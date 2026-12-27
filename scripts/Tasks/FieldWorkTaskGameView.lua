-- [morceau] View : affichage des capteurs. Suite de FieldWorkTaskGame.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
local fpp = FarmPilotParts.FieldWorkTaskGame -- [morceau]
local GM, safe = fpp.GM, fpp.safe -- [morceau]

-- niveau (1..PROG_LEVELS, ou PROG_LEVELS + 1 au-delà) pour la distance d
function GM.progLevelOf(d, label)
    for k, b in ipairs(GM.PROG[label or "AV"].bounds) do
        if d < b then
            return k
        end
    end
    return GM.PROG_LEVELS + 1
end

-- nos capteurs affichés à la demande (catégorie « Capteurs FarmPilot » des logs FarmPilot, coupée par défaut)
function GM.sensorDebug()
    -- [FP Capteurs-categorie-FP] nos capteurs : catégorie à nous « Capteurs FarmPilot » (logs FarmPilot de la page
    -- débogage), séparée de la case « Capteurs » d'AutoDrive ; coupée par défaut
    return ADLogSwitches ~= nil and ADLogSwitches.isSet ~= nil and ADLogSwitches.CATS ~= nil and ADLogSwitches.CATS.capteurs ~= nil
        and ADLogSwitches.isSet(ADLogSwitches.CATS.capteurs) == true
end

-- [FP-DEBUT Capteurs-familles]
-- (24/12 : tout était dessiné en vert, impossible de savoir quel capteur on regardait) une couleur par famille ; rouge
-- dans toutes les familles = objet vu ou touché ; avant et recul gardent leurs niveaux (vert loin, rouge près)
GM.SENSOR_COLORS = {
    machine = { 1, 1, 1 },        -- boîtes de la machine : coupe, avant, ventre, arrière, bras de vidange
    passage = { 1, 0.45, 0 },     -- détection : place que le ventre va prendre sur le chemin
    bras = { 1, 0.9, 0 },         -- détection : zone et rayons du bras de vidange
    cotes = { 0.75, 0.35, 1 },    -- côtés et sol : rayons des flancs, jusqu'au sol
    niveaux = { 0.4, 1, 0.4 },    -- nom des capteurs avant et recul
    ancien = { 0.55, 0.55, 0.55 }, -- mesure d'un autre état, nouvelle mesure en cours
    objet = { 1, 0, 0 },          -- collision : objet vu ou touché
}
GM.LABEL_MS = 200 -- ms : un nom pas redonné depuis ce temps n'est plus écrit
FPSensorView = { labels = {} }

-- couleur (r, g, b) d'une famille ; hit : objet vu ou touché
function GM.sensorColor(family, hit)
    local c = hit and GM.SENSOR_COLORS.objet or GM.SENSOR_COLORS[family] or GM.SENSOR_COLORS.machine
    return c[1], c[2], c[3]
end

-- nom écrit à côté d'un capteur (monde), dans sa couleur : version de test, capteurs affichés
function GM.sensorLabel(vehicle, key, x, y, z, text, family, hit)
    if ADTestLogs == nil or not GM.sensorDebug() then
        return
    end
    FPSensorView.labels[tostring(vehicle) .. key] = { t = g_time or 0, x = x, y = y, z = z, text = text, family = family, hit = hit }
end

-- textes écrits au moment du dessin de l'image (jamais pendant le calcul)
function FPSensorView:draw()
    if next(FPSensorView.labels) == nil then
        return
    end
    local now = g_time or 0
    local size = getCorrectTextSize ~= nil and getCorrectTextSize(0.012) or 0.012
    for key, l in pairs(FPSensorView.labels) do
        if now - l.t > GM.LABEL_MS or not GM.sensorDebug() then
            FPSensorView.labels[key] = nil
        elseif Utils ~= nil and Utils.renderTextAtWorldPosition ~= nil then
            local r, g, b = GM.sensorColor(l.family, l.hit)
            Utils.renderTextAtWorldPosition(l.x, l.y, l.z, l.text, size, 0, r, g, b, 1)
        end
    end
end

function FPSensorView:deleteMap()
    FPSensorView.labels = {}
end

if addModEventListener ~= nil then
    addModEventListener(FPSensorView)
end
-- [FP-FIN Capteurs-familles]
GM.PROG_WHAT = { AV = "devant", AR = "derrière", G = "à gauche", D = "à droite" }

-- niveau du capteur progressif pour la distance d (AV ou AR) : obstacle (niveau 1), plafond posé (niveaux 2..7) ou rien
function GM:progressLevel(d, px, pz, label)
    local P = GM.PROG[label]
    local level = GM.progLevelOf(d, label)
    -- [FP-DEBUT Capteur-vigne-5cm] (5/12) en vigne, arrêt seulement sous VINE_STOP (en deçà ça touche) ; de VINE_STOP
    -- au bout du niveau 1 : niveau 2 (1 km/h). Hors vigne : niveaux validés inchangés
    if level == 1 and d >= GM.VINE_STOP and (label == "AV" or label == "AR") and self.opts ~= nil and self.opts.vineRows ~= nil then
        level = 2
    end
    -- [FP-FIN Capteur-vigne-5cm]
    local cap
    if level > GM.PROG_LEVELS then
        -- objet vu plus loin que le dernier niveau (le capteur du jeu l'a vu aussi) : plafond du dernier niveau déjà,
        -- pour arriver aux niveaux à vitesse réduite
        cap = P.kmh[GM.PROG_LEVELS]
    else
        cap = P.kmh[level]
    end
    self.progLevel = self.progLevel or {}
    if level ~= self.progLevel[label] then
        self.progLevel[label] = level
        print(string.format("[FP-Plan] %s : capteur progressif %s : objet à %.2f m, niveau %s (%s)",
            tostring(self.vehicle.getName ~= nil and safe(self.vehicle.getName, self.vehicle) or "?"), label, d,
            level > GM.PROG_LEVELS and "au-delà" or tostring(level), cap ~= nil and string.format("%d km/h", cap) or "arrêt"))
    end
    if cap ~= nil then
        self.progCaps = self.progCaps or {}
        self.progCaps[label] = { kmh = cap, at = g_time or 0 }
        return nil, true
    end
    return { x = px, z = pz, r = GM.PROG_RADIUS, what = string.format("%s (%.1f m, capteur)", GM.PROG_WHAT[label] or "devant", d) }, true
end
-- [FP-FIN Capteur-progressif 1.5.9.0]

-- [FP-DEBUT Capteurs-toujours-affiches] (5/12) « Capteurs FarmPilot » sur oui : capteurs relus et dessinés à chaque
-- image, même tracteur arrêté (attente, calcul, alignement) ; mesure seulement, aucune réaction ici. Rien si l'option
-- est coupée (petits PC)
function GM:sensorShow()
    if not GM.sensorDebug() then
        return
    end
    local okD, _, _, listL, listR = pcall(self.sideDistances, self)
    if okD then
        self:sideLog(listL, listR)
    end
    -- [FP Capteur-sens-marche] (5/12) capteur AR dessiné seulement en recul, capteur AV seulement en marche avant
    if self:speed() < -0.1 then
        pcall(self.rearRay, self)
    else
        pcall(self.frontRay, self, (self.geo ~= nil and self.geo.front or GM.FRONT))
    end
end
-- [FP-FIN Capteurs-toujours-affiches]
