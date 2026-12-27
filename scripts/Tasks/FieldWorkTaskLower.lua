-- [morceau] Lower : baisse et levée de l'outil. Suite de FieldWorkTask.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FieldWorkTask = nil end -- [morceau]
local fpp = FarmPilotParts.FieldWorkTask -- [morceau]
local F, log = fpp.F, fpp.log -- [morceau]
local abs, max, min, sqrt = math.abs, math.max, math.min, math.sqrt -- [morceau]

-- ------------------------------------------------------------------------------------------------------------
-- Outil : baisse, levée
-- ------------------------------------------------------------------------------------------------------------
function FieldWorkTask:toolDown(why, i)
    self.missedLower = nil
    if self.toolCmd ~= "down" then
        self.toolCmd = "down"
        self.toolCmdTime = self.io:now()
        self.io:lowerTool()
        self.stats.lowers = self.stats.lowers + 1
        self.backoffTotal = 0 -- (01/12) reculs de dégagement comptés depuis le dernier travail
        local ox, oz = self.io:toolPose()
        log("%s : outil baissé (%s) au point %s, outil en (%.1f, %.1f), %.1f km/h", self:name(), why, tostring(i), ox, oz, self.io:speed())
    end
end

function FieldWorkTask:toolUp(why, i)
    self.missedLower = nil -- levée voulue (fin du rang, attente, poche, obstacle) : jamais de rattrapage après elle
    if self.toolCmd ~= "up" then
        self.toolCmd = "up"
        self.toolCmdTime = self.io:now()
        self.io:raiseTool()
        self.stats.raises = self.stats.raises + 1
        local ox, oz = self.io:toolPose()
        log("%s : outil relevé (%s) au point %s, outil en (%.1f, %.1f), %.1f km/h", self:name(), why, tostring(i), ox, oz, self.io:speed())
        self:endRowStats(i)
    end
end

-- outil prêt (baissé, déplié, retourné) ; au-delà du délai, on passe outre (journal)
-- (18/11, broyeur Champ 52 : le jeu ne le dit jamais baissé, 5 s d'arrêt à chaque début de rang) : après un premier
-- délai dépassé, l'outil est noté « baisse jamais vue » et l'attente suivante n'est plus que son temps de baisse
-- (+ RAISE_SHORT_EXTRA) ; un outil vu baissé une fois reprend l'attente normale
function FieldWorkTask:toolReady()
    if self.io:toolIsLowered() then
        self.lowerUnseen = nil
        return true
    end
    local wait = max(FieldWorkTask.TOOL_TIMEOUT, 3000 * (self.geo.lowerTime or 1))
    if self.lowerUnseen then
        wait = 1000 * (self.geo.lowerTime or 1) + FieldWorkTask.RAISE_SHORT_EXTRA
    end
    if self.cutPending ~= nil and self:cutPending() then -- [FP arracheuse-coupe-au-travail] baisse et mise en marche relancées
        return false
    end
    if self.toolCmdTime ~= nil and self.io:now() - self.toolCmdTime > wait then
        if not self.toolTimeoutLogged then
            self.toolTimeoutLogged = true
            if self.lowerUnseen then
                log("%s : outil jamais dit baissé par le jeu : %.1f s d'attente (temps de baisse), on continue", self:name(), wait / 1000)
            else
                log("%s : ATTENTION outil pas baissé après %.0f s (%s) : on continue ; ensuite, attente du seul temps de baisse", self:name(), wait / 1000,
                    tostring(FieldWorkTaskTool ~= nil and FieldWorkTaskTool.notLoweredWhy or "?"))
            end
        end
        self.lowerUnseen = true
        return true
    end
    return false
end

-- (18/11, essai épandeur) outil jamais commandé (levé depuis le départ) que le jeu ne dit pas relevé : levée
-- demandée ici, le délai court d'ici (sans heure de commande l'attente était sans fin) ; outil que le jeu ne dit
-- jamais relevé (attelage sans baisse : épandeur, pulvé traîné) : délai court ensuite (lowerTime)
function FieldWorkTask:toolRaised()
    if self.io:toolIsRaised() then
        return true
    end
    local now = self.io:now()
    if self.toolCmdTime == nil then
        self.toolCmdTime = now
        self.io:raiseTool()
        log("%s : outil jamais commandé, pas relevé pour le jeu : levée demandée (au plus %.0f s d'attente)", self:name(),
            max(FieldWorkTask.TOOL_TIMEOUT, 3000 * (self.geo.lowerTime or 1)) / 1000)
    end
    local wait = max(FieldWorkTask.TOOL_TIMEOUT, 3000 * (self.geo.lowerTime or 1))
    if self.raiseUnreported then
        wait = 1000 * (self.geo.lowerTime or 1) + FieldWorkTask.RAISE_SHORT_EXTRA
    end
    if now - self.toolCmdTime > wait then
        if not self.raiseUnreported then
            self.raiseUnreported = true
            log("%s : ATTENTION outil pas relevé pour le jeu après %.0f s : on continue (ensuite %.1f s d'attente au plus)", self:name(), wait / 1000,
                (1000 * (self.geo.lowerTime or 1) + FieldWorkTask.RAISE_SHORT_EXTRA) / 1000)
        end
        return true
    end
    return false
end

-- prochaine baisse atteignable sans recul : indice, point, sens du rang
function FieldWorkTask:nextLowerPoint()
    local leg = self.leg
    if leg == nil or leg.reverse then
        return nil
    end
    local from
    if leg.virtual then
        -- [FP arracheuse-coupe-au-travail] ligne d'approche trop courte après le chemin : baisse sur la fin du chemin
        if self.joinIdx == nil or (#self.queue > 0 and not (self.cutShortQueue ~= nil and self:cutShortQueue())) then
            return nil
        end
        from = self.joinIdx - 1
    else
        from = self.idx - 1
        -- outil encore baissé sur ce morceau : la baisse suivante viendra après la levée (une baisse pas encore
        -- finie reste suivie : arrêt au point tant que l'outil n'est pas prêt)
        if self.an.down[from] == true and self.toolCmd == "down" and self.forceLower == nil then
            local p = self.loweredAt
            if p ~= nil and p <= from and self.wps[p] ~= nil and not self:toolReady() then
                local dx, dz = F.moveDir(self.wps, p)
                return p, self.wps[p], dx, dz
            end
            return nil
        end
    end
    local i = self.an.nextLower[math.max(1, from)]
    -- (26/11, champ 80) baisse au bout d'un recul déjà derrière le point suivi (outil porté devant, points serrés :
    -- le tronçon commence plusieurs points après le rebroussement) : elle reste à faire, sinon toute la passe est
    -- roulée outil levé (2e passe du carré d'entrée en éventail)
    if not leg.virtual and self.toolCmd ~= "down" and self.forceLower == nil and self.missedLower == nil then
        local len = 0
        for k = from, math.max(2, leg.k0 - 1), -1 do
            if not self.an.down[k] or len > FieldWorkTask.LOWER_BEHIND then
                break
            end
            if self.an.lowerAt[k] then
                if self.loweredAt ~= k and (self.wps[k].reverse or self.wps[k - 1].reverse) then
                    i = k
                end
                break
            end
            len = len + sqrt((self.wps[k].x - self.wps[k - 1].x) ^ 2 + (self.wps[k].z - self.wps[k - 1].z) ^ 2)
        end
    end
    if self.forceLower ~= nil and self.forceLower >= from - 1 and (i == nil or self.forceLower < i) then
        i = self.forceLower
    end
    -- (18/11, essai épandeur) baisse forcée dépassée sans baisse (outil trop loin de la ligne) : dit au journal (avant :
    -- tout le tour roulé outil levé sans rien dire)
    if self.forceLower ~= nil and self.forceLower < from - 1 and self.toolCmd ~= "down" and not leg.virtual then
        log("%s : ATTENTION baisse manquée au point %d (outil jamais assez près de la ligne) : le morceau jusqu'à la prochaine baisse reste à faire", self:name(),
            self.forceLower)
        self.missedLower = self.forceLower -- baisse de rattrapage armée, voir catchUpLower
        self.skipFrom, self.skipTo, self.skipLen = self.forceLower, self.forceLower, 0
        self.forceLower = nil
    end
    if i == nil then
        return nil
    end
    local k0 = leg.virtual and (self.joinIdx or i) or self.idx
    for k = math.max(2, k0), i do
        -- (23/11, 1.2.5.0) demi-tour calculé sur place pas encore fait : pas de baisse avant lui (au bout d'une ligne,
        -- le début de la suivante est à côté)
        if self.wps[k].reverse or self.wps[k].liveTurn then
            return nil
        end
    end
    local dx, dz = F.moveDir(self.wps, i)
    return i, self.wps[i], dx, dz
end
function FieldWorkTask.fmtM(v)
    return v ~= nil and string.format("%.2f m", v) or "rien"
end

-- baisse anticipée ; renvoie la vitesse plafond (nil = pas de plafond)
-- [FP ventor-entree] arracheuse à coupe très loin devant (LONG_FRONT)
function FieldWorkTask:longFront()
    local g = self.geo
    return g ~= nil and g.cutLeads == true and -(tonumber(g.behind) or 0) >= FieldWorkTask.LONG_FRONT
end

-- [FP-DEBUT ventor-depart-entree]
-- (24/12, Ventor 4150 champ 56 : coupe au point 1 du dégagement, 2,1 m de côté et 37° de biais ; tous les trajets pour
-- reculer s'aligner refusés (autre champ de l'autre côté du chemin), puis avancée tout droit et coupe à 5,5 m de la
-- ligne : arrêtée) arracheuse à coupe loin devant, passes du dégagement d'entrée, trajet refusé : elle part d'ici en
-- avançant jusqu'à ROOT_WIDE_ANGLE de biais et ENTRY_GO_SIDE m de côté. Seulement sur le bout en avant du point visé
-- (jamais une passe déjà faite). true si elle part.
function FieldWorkTask:rootWideHere(j, why)
    local wps = self.wps
    if not self:longFront() or j == nil or wps[j] == nil or wps[j - 1] == nil or wps[j - 1].rootEntry ~= true or wps[j].reverse then
        return false
    end
    local from = j
    while from > 2 and not wps[from - 1].reverse and not wps[from - 1].liveTurn do
        from = from - 1
    end
    local ox, oz, ux, uz = self.io:toolPose()
    local _, _, hx, hz = self.io:tractorPose()
    for k = from, math.min(#wps, j + FieldWorkTask.RESUME_AHEAD) do
        local a, b = wps[k - 1], wps[k]
        if b.reverse or b.liveTurn then
            break
        end
        local sl = sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        if sl > 0.01 and self.an.down[k - 1] and b.rootEntry == true then
            local dx, dz = (b.x - a.x) / sl, (b.z - a.z) / sl
            local lx, lz = F.left(dx, dz)
            local along = (ox - a.x) * dx + (oz - a.z) * dz
            local side = abs((ox - a.x) * lx + (oz - a.z) * lz)
            local biais = math.max(abs(F.angle(dx, dz, hx, hz)), abs(F.angle(dx, dz, ux, uz)))
            local before = (k == from or not self.an.down[k - 2]) and FieldWorkTask.ENTRY_GO_BEFORE or 0.5
            if biais <= FieldWorkTask.ROOT_WIDE_ANGLE and side <= FieldWorkTask.ENTRY_GO_SIDE and along >= -before and along <= sl + 0.5 then
                self.obs = nil
                self:resetDriving()
                self.idx = k
                self.joinIdx = nil
                self.forceLower = self.toolCmd ~= "down" and (k - 1) or nil
                log("%s : %s : degagement d'entree, trajet refuse : depart en avancant sur le morceau %d (coupe %.1f m de cote, %.0f deg de biais), sans recul",
                    self:name(), tostring(why), k - 1, side, math.deg(biais))
                self:setState("rang")
                return true
            end
        end
    end
    return false
end
-- [FP-FIN ventor-depart-entree]

function FieldWorkTask:handleLower(kmh)
    if self.emptyPending or self.fuelPending then
        return nil
    end
    local i, w, dx, dz = self:nextLowerPoint()
    -- (18/11, champ 5) baisse du plan dépassée sans baisse (outil trop loin de la ligne) : dite au journal, rattrapage armé
    local L = self.lowerTarget
    local leg = self.leg
    if L ~= nil and i ~= L and leg ~= nil and not leg.virtual and not leg.reverse and self.toolCmd ~= "down" and self.loweredAt ~= L
        and self.missedLower == nil and self.idx - 1 > L and self.an.down[self.idx - 1] then
        local inStretch = true
        for k = L, self.idx - 1 do
            if not self.an.down[k] then
                inStretch = false
                break
            end
        end
        if inStretch then
            log("%s : ATTENTION baisse manquée au point %d (outil jamais assez près de la ligne) : baisse dès que l'outil revient sur la ligne", self:name(), L)
            self.missedLower = L
            self.skipFrom, self.skipTo, self.skipLen = L, L, 0
        end
    end
    if leg ~= nil and not leg.virtual and i ~= nil then
        self.lowerTarget = i
    end
    -- baisse manquée, morceau de travail en cours outil levé : baisse de rattrapage
    if self.missedLower ~= nil and (i == nil or i > self.idx - 1) and self:catchUpLower() then
        return nil
    end
    if i == nil or i == self.bareHold then -- [FP angles-toutes-machines] coin sans repère : baisse après la manœuvre
        return nil
    end
    -- [FP-DEBUT Vigne-baisse-apres-porte 1.5.7.9]
    -- (2/12 21h12, 1.5.7.7 point 275 : virage fini tout près du rang, outil baissé avant que la porte d'entrée ait
    -- contrôlé l'alignement, plus de contrôle ensuite : entré à 0,40 m / -7°, piquet touché. 1.5.7.8 contrôlait en plein
    -- virage et prenait l'entrée d'en face pour une entrée de travers : retiré.) Vigne : pas de baisse au point d'entrée
    -- d'un rang tant que la porte n'a pas dit « aligné » (ou « déjà dans le rang ») pour ce rang ; le virage continue.
    local vi = self:vineEntry()
    if vi ~= nil and vi == i and self.vineGateOk ~= i then
        if self.vineHoldLog ~= i then
            self.vineHoldLog = i
            log("%s : vigne : baisse au point %d retenue jusqu'au contrôle d'alignement à l'entrée du rang", self:name(), i)
        end
        return nil
    end
    -- [FP-FIN Vigne-baisse-apres-porte 1.5.7.9]
    local ox, oz = self.io:toolPose()
    local along = (w.x - ox) * dx + (w.z - oz) * dz
    local lx, lz = F.left(dx, dz)
    local side = abs((ox - w.x) * lx + (oz - w.z) * lz)
    local lead = max(FieldWorkTask.LOWER_MIN, (self.geo.lowerTime or 1) * abs(kmh) / 3.6 + FieldWorkTask.LOWER_EXTRA)
        + (self.geo.profile ~= nil and tonumber(self.geo.profile.lowerAhead) or 0) -- (17/11) faucheuse avant + arrière : l'avant baisse au début de la ligne
    -- vigne : point de baisse déjà placé 1 m avant le premier piquet (FPPlanVines.lateLower), aucune marge en plus ;
    -- baisse commandée au point = outil au sol plusieurs mètres plus loin (2,5 s à 7,5 km/h = 5 m) : avance = temps
    -- de baisse seul, pour que l'outil touche le sol au point de baisse
    if self.opts ~= nil and self.opts.vineRows ~= nil then
        lead = (self.geo.lowerTime or 1) * abs(kmh) / 3.6
    end
    -- outil dans l'axe du rang (pas au passage d'une boucle ou d'une fourrière voisine)
    local sideMax = max(3, (self.geo.width or 0) * 0.75)
    if self.geo.trailed then
        sideMax = max(FieldWorkTask.LOWER_SIDE, (self.geo.width or 0) * FieldWorkTask.LOWER_SIDE_K) -- (17/11) outil traîné : près de la ligne seulement
    end
    -- tracteur encore loin du point en suivant le plan (boucle d'une manœuvre qui repasse près du début du rang)
    local pathLeft = 0
    if not (self.leg ~= nil and self.leg.virtual) then
        for k = math.max(2, self.idx), i do
            pathLeft = pathLeft + sqrt((self.wps[k].x - self.wps[k - 1].x) ^ 2 + (self.wps[k].z - self.wps[k - 1].z) ^ 2)
            if pathLeft > FieldWorkTask.LOWER_PATH then
                break
            end
        end
    end
    -- (28/11, Lexion champ 77, rang 9 : coupe baissée 9,4 m avant le rang en pleine courbe, cap 63° contre -117°, rang
    -- fait à 7,9 m de sa ligne) récolte, coupe portée : baisse seulement machine dans l'axe du rang (sinon la baisse
    -- de rattrapage la fait à la sortie du virage)
    local headingOk = true
    if self.harvest ~= nil and self.chopper == nil and not self.geo.trailed then
        local _, _, hx, hz = self.io:tractorPose()
        if hx ~= nil and hz ~= nil then
            headingOk = abs(F.angle(dx, dz, hx, hz)) <= FieldWorkTask.LOWER_ANGLE_HARVEST
        end
    end
    -- [FP-DEBUT ventor-baisse-entree]
    -- (24/12, Ventor 4150 champ 56, passes du dégagement d'entrée : coupe 3,0 m de côté et 18° de biais au point de
    -- baisse, à 8,7-10,8 km/h : baisse manquée au point 100, faite au point 102) arracheuse, point de baisse du
    -- dégagement d'entrée : baisse au point même un peu de côté ou de biais (ROOT_LOWER_SIDE_K x largeur,
    -- ROOT_LOWER_ANGLE), et vitesse de travail dans les ROOT_LOWER_SLOW m avant
    -- (jamais pendant un trajet hors plan : coupe posée en traversant)
    local rootLow = w ~= nil and w.rootEntry == true and self:longFront() and not (self.leg ~= nil and self.leg.virtual)
    if rootLow then
        sideMax = max(sideMax, (self.geo.width or 0) * FieldWorkTask.ROOT_LOWER_SIDE_K)
        local _, _, hx, hz = self.io:tractorPose()
        headingOk = hx == nil or hz == nil or abs(F.angle(dx, dz, hx, hz)) <= FieldWorkTask.ROOT_LOWER_ANGLE
    end
    -- [FP-FIN ventor-baisse-entree]
    if self.hereLower == i then -- [FP ventor-reprise-sur-place] côté et biais déjà admis à la reprise (rowUnderCut) : baisse ici
        sideMax, headingOk = math.huge, true
    end
    -- [FP-DEBUT arracheuse-coupe-au-travail]
    if self.leg ~= nil and self.leg.virtual and #self.queue > 0 then -- chemin sans ligne d'approche : avance comptée à la vraie coupe
        lead = lead + self:cutFront()
    end
    if self.loweredAt ~= i and self.cutLate ~= nil and self:cutLate(i, along, dx, dz) then -- début déjà passé : recul
        return nil
    end
    -- [FP-FIN arracheuse-coupe-au-travail]
    if self.loweredAt ~= i and along <= lead and along > -30 and side < sideMax and pathLeft <= FieldWorkTask.LOWER_PATH and headingOk then
        self.loweredAt = i
        self.toolTimeoutLogged = false
        self.cutAfterTurn = nil -- [FP arracheuse-coupe-au-travail]
        if self.geo.isPlough then
            self:ploughSide(i)
        end
        self:toolDown(along > -0.5 and string.format("%.1f m avant le début du rang", max(0, along))
            or string.format("%.1f m après le début du rang", -along), i)
        self:startRowStats(i)
        if self.forceLower == i then
            self.forceLower = nil
            self.hereLower = nil -- [FP ventor-reprise-sur-place]
        end
    end
    -- [FP-DEBUT Vigne-outil-pret-avant-rang 1.5.8.2]
    -- (2/12 21h44 et 21h46, 1.5.8.1, prétailleuse MP 122 : reprise puis sortie de demi-tour, outil baissé 0 à 4 m avant
    -- le rang, le jeu le dit en bas et en route tout de suite, le tracteur entre dans le rang pendant les 2,5 s de
    -- baisse) vigne : à l'entrée du rang, outil commandé en bas depuis moins que son temps de baisse (+ VINE_READY_EXTRA)
    -- = pas prêt : arrêt avant le rang le temps qu'il soit en bas et en route, puis départ
    local vineWait = false
    if self.opts ~= nil and self.opts.vineRows ~= nil and self.loweredAt == i and self.toolCmd == "down" and self.toolCmdTime ~= nil
        and along > -2 then
        vineWait = self.io:now() - self.toolCmdTime < 1000 * (self.geo.lowerTime or 1) + FieldWorkTask.VINE_READY_EXTRA
    end
    if self.loweredAt == i and self.toolCmd == "down" and (vineWait or not self:toolReady()) then
        if along <= FieldWorkTask.LOWER_STOP then
            if not self.waitToolLogged then
                self.waitToolLogged = true
                log("%s : outil pas encore prêt au début du rang %s : arrêt%s", self:name(), tostring(w.row),
                    vineWait and " (vigne : temps de baisse et mise en route avant d'entrer)" or "")
            end
            return 0
        end
    -- [FP-FIN Vigne-outil-pret-avant-rang 1.5.8.2]
        return max(0, (along - FieldWorkTask.LOWER_STOP) * FieldWorkTask.LOWER_SLOW)
    end
    self.waitToolLogged = false
    -- [FP ventor-baisse-entree] dégagement d'entrée : vitesse de travail en arrivant au point de baisse
    if rootLow and self.loweredAt ~= i and along > -2 and along <= FieldWorkTask.ROOT_LOWER_SLOW and self.workSpeed ~= nil then
        local ws = tonumber(self:workSpeed())
        if ws ~= nil and ws > 0 then
            if self.rootLowLog ~= i then
                self.rootLowLog = i
                log("%s : degagement d'entree : point de baisse %d a %.1f m (coupe %.1f m de cote) : vitesse de travail %.1f km/h jusqu'a la baisse",
                    self:name(), i, along, side, ws)
            end
            return ws
        end
    end
    return nil
end

-- (18/11, essai champ 5 : repli du point 5 au point 12, outil traîné à plus de 3 m de la ligne au point de baisse, puis
-- toute la ligne suivie outil levé) un morceau de travail n'est jamais roulé outil levé : baisse manquée, l'outil se
-- baisse dès que (a) on roule en avant sur un morceau de travail du plan (ni manœuvre, ni recul, ni liaison, ni
-- chemin ou approche hors plan) et (b) l'outil est revenu près de la ligne (écart <= tolérance de baisse de l'outil
-- traîné, cap <= CATCHUP_ANGLE) ; le morceau roulé outil levé avant est dit au journal. Renvoie true si l'outil
-- vient d'être baissé ici.
function FieldWorkTask:catchUpLower()
    local leg = self.leg
    local from = self.idx - 1
    local a, b = self.wps[from], self.wps[self.idx]
    local work = leg ~= nil and not leg.virtual and not leg.reverse and leg.mode == "tool" and leg.kind ~= "link" and self.toolCmd ~= "down"
        and a ~= nil and b ~= nil and self.an.down[from] == true and not b.reverse and not F.isManeuverPoint(a) and not F.isManeuverPoint(b)
        and a.kind ~= "link" and b.kind ~= "link"
    if not work then
        if self.skipFrom ~= nil and self.toolCmd ~= "down" then
            local k = math.min(self.skipTo or self.skipFrom, #self.wps)
            log("%s : ATTENTION outil jamais revenu sur la ligne : points %d à %d (%.0f m) roulés outil levé, reste à faire", self:name(),
                self.skipFrom, k, self.skipLen or 0)
        end
        self.skipFrom, self.skipTo, self.skipLen = nil, nil, nil
        if self.toolCmd ~= "down" and not (leg ~= nil and leg.virtual) then
            self.missedLower = nil -- fin du morceau de travail sans retour sur la ligne : la baisse suivante du plan reprend la main
        end
        return false
    end
    if self.state ~= "rang" then
        return false
    end
    if self.skipFrom == nil then
        self.skipFrom, self.skipTo, self.skipLen = from, from, 0
    elseif from > self.skipTo then
        for k = self.skipTo + 1, from do
            self.skipLen = self.skipLen + sqrt((self.wps[k].x - self.wps[k - 1].x) ^ 2 + (self.wps[k].z - self.wps[k - 1].z) ^ 2)
        end
        self.skipTo = from
    end
    local dx, dz = F.norm(b.x - a.x, b.z - a.z)
    local lx, lz = F.left(dx, dz)
    local ox, oz, ux, uz = self.io:toolPose()
    local side = abs((ox - a.x) * lx + (oz - a.z) * lz)
    local head = abs(F.angle(dx, dz, ux, uz))
    -- (28/11) récolte, coupe portée devant : le cap de l'outil est pris vers la machine (à l'envers) : cap de la machine
    if self.harvest ~= nil and self.chopper == nil and not self.geo.trailed then
        local _, _, hx, hz = self.io:tractorPose()
        if hx ~= nil and hz ~= nil then
            head = abs(F.angle(dx, dz, hx, hz))
        end
    end
    local sideMax = max(FieldWorkTask.LOWER_SIDE, (self.geo.width or 0) * FieldWorkTask.LOWER_SIDE_K)
    local headMax = FieldWorkTask.CATCHUP_ANGLE
    -- (22/11, Big X champ 27 : baisse manquée au point 352 après une reprise en biais, 35 points roulés coupe levée dans
    -- le maïs) récolte (ensileuse, moissonneuse) : coupe large, rattrapage à une demi-largeur et 30° de cap
    local prof = self.geo.profile
    if prof ~= nil and prof.kind == "recolte" then
        sideMax = max(sideMax, (self.geo.width or 0) / 2)
        headMax = max(headMax, FieldWorkTask.CATCHUP_ANGLE_HARVEST)
    end
    if side > sideMax or head > headMax then
        local now = g_time or 0
        if (self.catchUpLogAt or -1e9) + 5000 <= now then
            self.catchUpLogAt = now
            log("%s : rattrapage refusé au point %d : outil à %.1f m de la ligne (max %.1f), cap %.0f° (max %.0f°)", self:name(), from,
                side, sideMax, math.deg(head), math.deg(headMax))
        end
        return false
    end
    -- morceau sauté : du premier point roulé outil levé jusqu'à l'outil
    local skipped = self.skipLen + max(0, (ox - a.x) * dx + (oz - a.z) * dz)
    log("%s : baisse de rattrapage au point %d : outil revenu sur la ligne (%.1f m de côté, cap %.0f°) ; morceau roulé outil levé du point %d jusqu'ici (%.0f m) : reste à faire",
        self:name(), from, side, math.deg(head), self.skipFrom, skipped)
    self.stats.catchUps = (self.stats.catchUps or 0) + 1
    self.stats.skippedM = (self.stats.skippedM or 0) + skipped
    self.skipFrom, self.skipTo, self.skipLen = nil, nil, nil
    self.lowerTarget = nil
    self.loweredAt = nil -- pas d'arrêt « outil pas prêt » en plein rang : il baisse en roulant
    self.forceLower = nil
    self.toolTimeoutLogged = false
    if self.geo.isPlough then
        self:ploughSide(from)
    end
    self:toolDown("rattrapage, outil revenu sur la ligne", from)
    self:startRowStats(from)
    return true
end

-- charrue : côté travaillé = celui du rang précédent (sinon à l'opposé du rang suivant)
function FieldWorkTask:ploughSide(i)
    local w = self.wps[i]
    local dx, dz = F.moveDir(self.wps, i)
    local lx, lz = F.left(dx, dz)
    local prev, nxt = nil, nil
    for k = i - 1, 1, -1 do
        local p = self.wps[k]
        if p.row ~= nil and p.row ~= w.row and (p.kind == "row" or p.kind == "headland") then
            prev = p
            break
        end
    end
    local leftWorked
    if prev ~= nil then
        leftWorked = (prev.x - w.x) * lx + (prev.z - w.z) * lz > 0
    else
        for k = i + 1, #self.wps do
            local p = self.wps[k]
            if p.row ~= nil and p.row ~= w.row and (p.kind == "row" or p.kind == "headland") then
                nxt = p
                break
            end
        end
        leftWorked = nxt ~= nil and (nxt.x - w.x) * lx + (nxt.z - w.z) * lz < 0 or false
    end
    log("%s : charrue : rang %s, côté travaillé à %s", self:name(), tostring(w.row), leftWorked and "gauche" or "droite")
    self.io:setPloughSide(leftWorked)
end
