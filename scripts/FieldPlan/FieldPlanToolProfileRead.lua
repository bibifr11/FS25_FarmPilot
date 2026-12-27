-- [morceau] Read : lecture complète d'un ensemble. Suite de FieldPlanToolProfile.lua, qui charge ce fichier. Les variables locales du début viennent de FarmPilotParts.
if false then FPToolProfile = nil end -- [morceau]
local fpp = FarmPilotParts.FieldPlanToolProfile -- [morceau]
local call, round, localXZ, rootNode, directionNode, attachedOf = fpp.call, fpp.round, fpp.localXZ, fpp.rootNode, fpp.directionNode, fpp.attachedOf -- [morceau]
local fullName, KIND_DEFAULTS, inputJoint, pivotAngle = fpp.fullName, fpp.KIND_DEFAULTS, fpp.inputJoint, fpp.pivotAngle -- [morceau]

local function trace(fmt, ...)
    if ADTraces ~= nil and ADTraces.log ~= nil then
        ADTraces.log("[FP-Plan] " .. fmt, ...)
    end
end

local function hasAny(o, list)
    for _, name in ipairs(list) do
        if o[name] ~= nil then
            return true
        end
    end
    return false
end

-- masse (catégorie poids) : jamais un outil, même déclarée bineuse pour le GPS (masse Tenwinkel GPS)
local function isMassObject(o)
    if ADAutonomousManager == nil or ADAutonomousManager.isMass == nil then
        return false
    end
    local ok, mass = call(ADAutonomousManager.isMass, o)
    return ok and mass == true
end

local function isWorkObject(o)
    return o ~= nil and hasAny(o, FPToolProfile.WORK_SPECS) and not isMassObject(o)
end

-- tous les objets de l'attelage, le véhicule compris (ordre stable : celui des attelages du jeu)
local function collect(object, out, depth)
    out[#out + 1] = object
    if depth >= FPToolProfile.MAX_DEPTH then
        return
    end
    for _, impl in ipairs(attachedOf(object)) do
        if impl.object ~= nil then
            collect(impl.object, out, depth + 1)
        end
    end
end

-- « dossier/fichier.xml », pareil que l'outil soit dans un mod ou dans les données du jeu
local function shortConfigName(o)
    local f = o ~= nil and o.configFileName or nil
    if type(f) ~= "string" then
        return nil
    end
    f = f:gsub("\\", "/")
    local a, b = f:match("([^/]+)/([^/]+)$")
    if a ~= nil then
        return a .. "/" .. b
    end
    return f
end

local function configPart(o)
    if type(o.configurations) ~= "table" then
        return ""
    end
    local parts = {}
    for name, index in pairs(o.configurations) do
        local lower = string.lower(tostring(name))
        local keep = true
        for _, word in ipairs(FPToolProfile.IGNORED_CONFIG_WORDS) do
            if string.find(lower, word, 1, true) ~= nil then
                keep = false
                break
            end
        end
        if keep then
            parts[#parts + 1] = tostring(name) .. "=" .. tostring(index)
        end
    end
    if #parts == 0 then
        return ""
    end
    table.sort(parts)
    return "{" .. table.concat(parts, ",") .. "}"
end
FPToolProfile.KIND_DEFAULTS = KIND_DEFAULTS

-- ------------------------------------------------------------------------------------------------------------
-- Largeur, décalage, repères avant/arrière
-- ------------------------------------------------------------------------------------------------------------
-- (20/11) position d'un nœud de l'outil o dans le repère ref du tracteur, attelage remis droit (défini plus bas)
local straightXZ

-- { width, offsetX, front, back, source } d'un objet, dans le repère ref du tracteur, ou nil
local function markersOf(o, ref)
    if o.getAIMarkers == nil then
        return nil
    end
    local ok, left, right, back, _, markerWidth = call(o.getAIMarkers, o)
    if not ok or left == nil or right == nil then
        return nil
    end
    -- (20/11) outil traîné : mesuré dans l'axe du tracteur même si l'attelage est en biais (Guapa lu décalé de 3,3 m
    -- tracteur en biais après l'approche)
    local lx, lz = straightXZ(left, o, ref)
    local rx, rz = straightXZ(right, o, ref)
    if lx == nil or rx == nil or lz == nil or rz == nil then
        return nil
    end
    local width = math.abs(lx - rx)
    -- largeur du jeu (fichier de l'outil ou mesurée au chargement, outil déplié) : juste même outil replié
    if type(markerWidth) == "number" and markerWidth > FPToolProfile.MIN_WIDTH then
        width = markerWidth
    end
    local front = math.max(lz, rz)
    local bz = nil
    if back ~= nil then
        local _, z = straightXZ(back, o, ref)
        bz = z
    end
    return { width = width, offsetX = (lx + rx) / 2, front = front, back = bz or math.min(lz, rz), source = "reperes IA", left = left }
end

-- (19/11) zones paille / broyeur de la moissonneuse (éparpilleur, andain) : pas une largeur de coupe (Lexion 6900
-- lue 13,8 m au lieu des 10,8 m de la Convio Flex 1080 : 1er tour à 1,5 m du bord, bande de 3 m entre passages)
local function isStrawArea(workArea)
    if WorkAreaType == nil or workArea.type == nil then
        return false
    end
    return (WorkAreaType.COMBINESWATH ~= nil and workArea.type == WorkAreaType.COMBINESWATH)
        or (WorkAreaType.COMBINECHOPPER ~= nil and workArea.type == WorkAreaType.COMBINECHOPPER)
end

local function aiAreaType(workArea)
    if g_workAreaTypeManager == nil or g_workAreaTypeManager.workAreaTypes == nil or workArea.type == nil then
        return true
    end
    local desc = g_workAreaTypeManager.workAreaTypes[workArea.type]
    return desc == nil or desc.isAIArea == true
end

-- repli : enveloppe des zones de travail de l'objet (zones « IA » du jeu seulement, sinon toutes)
local function workAreasOf(o, ref)
    local spec = o.spec_workArea
    if spec == nil or type(spec.workAreas) ~= "table" or #spec.workAreas == 0 then
        return nil
    end
    local function envelope(onlyAI)
        local minX, maxX, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge
        local n = 0
        for _, wa in ipairs(spec.workAreas) do
            if (not onlyAI or aiAreaType(wa)) and not isStrawArea(wa) then
                for _, node in ipairs({ wa.start, wa.width, wa.height }) do
                    local x, z = straightXZ(node, o, ref)
                    if x ~= nil and z ~= nil then
                        minX, maxX = math.min(minX, x), math.max(maxX, x)
                        minZ, maxZ = math.min(minZ, z), math.max(maxZ, z)
                        n = n + 1
                    end
                end
            end
        end
        if n == 0 then
            return nil
        end
        return { width = maxX - minX, offsetX = (minX + maxX) / 2, front = maxZ, back = minZ, source = "zones de travail" }
    end
    return envelope(true) or envelope(false)
end

local function isFolded(o)
    local spec = o.spec_foldable
    if spec == nil or spec.foldingParts == nil or #spec.foldingParts == 0 or o.getIsUnfolded == nil then
        return false
    end
    -- (20/11) position intermédiaire (dépliée, levée : Stara Guapa) : dépliée, comme le suivi (FieldWorkTaskUnfold.lua)
    if spec.foldMiddleAnimTime ~= nil and spec.foldAnimTime ~= nil and math.abs(spec.foldAnimTime - spec.foldMiddleAnimTime) < 0.01 then
        return false
    end
    local ok, unfolded = call(o.getIsUnfolded, o)
    return ok and unfolded == false
end

-- (20/11) attelage droit : chaque outil pivotant (traîné, semi-porté) entre o et le tracteur est remis dans l'axe de
-- ce qui le tire ; un outil porté suit ce qui le porte. Sans attelage lisible : position réelle.
straightXZ = function(node, o, ref, depth)
    depth = depth or 0
    if node == nil then
        return nil, nil
    end
    local parent = nil
    if o ~= nil and o.getAttacherVehicle ~= nil then
        local ok, p = call(o.getAttacherVehicle, o)
        parent = ok and p or nil
    end
    if parent == nil or depth >= FPToolProfile.MAX_DEPTH then
        return localXZ(node, ref)
    end
    local joint = inputJoint(o)
    local root = rootNode(o)
    if joint ~= nil and joint.node ~= nil and root ~= nil and pivotAngle(o, joint) ~= nil then
        local nx, nz = localXZ(node, root)
        local jx, jz = localXZ(joint.node, root)
        local px, pz = straightXZ(joint.node, parent, ref, depth + 1)
        if nx == nil or jx == nil or px == nil then
            return localXZ(node, ref)
        end
        return px + (nx - jx), pz + (nz - jz)
    end
    return straightXZ(node, parent, ref, depth + 1)
end

-- (17/11) largeur physique d'un épandeur étroit (disques, fumier, lisier sans rampe), ou nil (outil aussi large que
-- son travail)
function FPToolProfile.bodyWidthOf(o, kind, width)
    if o == nil or (kind ~= "traitement" and kind ~= "fumier") then
        return nil
    end
    local spec = o.spec_sprayer
    if spec == nil then
        return nil
    end
    local narrow = spec.isManureSpreader == true
    if not narrow and spec.isSlurryTanker == true then
        -- tonne à lisier : à buse (étroite) sauf rampe repliable
        local f = o.spec_foldable
        narrow = f == nil or f.foldingParts == nil or #f.foldingParts == 0
    end
    if not narrow and FillType ~= nil and o.getFillUnitAllowsFillType ~= nil and o.getSprayerFillUnitIndex ~= nil then
        -- engrais solide seulement (pas de liquide) : épandeur à disques
        local okI, idx = call(o.getSprayerFillUnitIndex, o)
        if okI and idx ~= nil then
            local okS, solid = call(o.getFillUnitAllowsFillType, o, idx, FillType.FERTILIZER)
            local okL, liquid = call(o.getFillUnitAllowsFillType, o, idx, FillType.LIQUIDFERTILIZER)
            local okH, herb = call(o.getFillUnitAllowsFillType, o, idx, FillType.HERBICIDE)
            narrow = okS and solid == true and not (okL and liquid == true) and not (okH and herb == true)
        end
    end
    if not narrow then
        return nil
    end
    local w = o.size ~= nil and tonumber(o.size.width) or nil
    if w == nil or w <= 0.5 then
        w = FPToolProfile.NARROW_DEFAULT
    end
    if w >= FPToolProfile.NARROW_RATIO * width then
        return nil
    end
    return round(w, 0.1)
end

-- ------------------------------------------------------------------------------------------------------------
-- Temps de baisse
-- ------------------------------------------------------------------------------------------------------------
-- course de l'attelage (bras du tracteur) + dépliage partiel du milieu (outils repliés en bout de rang)
local function lowerTimeOf(o)
    local t = 0
    if o.getAttacherVehicle ~= nil then
        local ok, parent = call(o.getAttacherVehicle, o)
        if ok and parent ~= nil and parent.getAttacherJointDescFromObject ~= nil then
            local okJ, desc = call(parent.getAttacherJointDescFromObject, parent, o)
            if okJ and desc ~= nil and type(desc.moveDefaultTime) == "number" then
                local allows = true
                if o.getAllowsLowering ~= nil then
                    local okL, a = call(o.getAllowsLowering, o)
                    allows = not okL or a ~= false
                end
                if allows then
                    t = desc.moveDefaultTime / 1000
                end
            end
        end
    end
    local f = o.spec_foldable
    if f ~= nil and type(f.foldMiddleAnimTime) == "number" and type(f.maxFoldAnimDuration) == "number" then
        local unfolded = (f.turnOnFoldDirection or 1) < 0 and 0 or 1
        t = t + f.maxFoldAnimDuration / 1000 * math.abs(unfolded - f.foldMiddleAnimTime)
    end
    return t
end

-- ------------------------------------------------------------------------------------------------------------
-- Fonction principale
-- ------------------------------------------------------------------------------------------------------------
-- FPToolProfile.read(vehicle) -> profile | nil, raison (voir le contrat d'interface du générateur)
function FPToolProfile.read(vehicle)
    if vehicle == nil then
        return nil, "aucun vehicule"
    end
    local objects = {}
    collect(vehicle, objects, 0)
    local work = {}
    local bale = false
    for _, o in ipairs(objects) do
        if isWorkObject(o) then
            work[#work + 1] = o
        elseif hasAny(o, FPToolProfile.BALE_SPECS) then
            bale = true
        end
    end
    if #work == 0 then
        if bale then
            return nil, "presse / balles : deja gere par FarmPilot"
        end
        return nil, "aucun outil de travail"
    end

    local notes = {}
    local kind, isPlough, entrySquare, why = FPToolProfile.kindOf(work)
    if kind == nil then
        return nil, "type d'outil inconnu"
    end

    -- largeur : chaque outil de travail (repères IA, sinon zones de travail), le plus large retenu
    local ref = directionNode(vehicle)
    local measures, seen = {}, {}
    for _, o in ipairs(work) do
        local m = markersOf(o, ref)
        local shared = m ~= nil and m.left ~= nil and seen[m.left] == true
        if m == nil then
            m = workAreasOf(o, ref)
        end
        if m == nil and o.spec_vinePrepruner ~= nil then
            -- (02/12) prétailleuse : ni zone de travail ni repères IA (le jeu pousse le bras vers le rang, détecteur
            -- de vigne) ; largeur fixe, bras à droite de l'outil (repère du tracteur : x > 0 à gauche)
            local ox, oz = localXZ(rootNode(o), ref)
            if ox ~= nil then
                m = { width = FPToolProfile.PREPRUNER_WIDTH, offsetX = ox - FPToolProfile.PREPRUNER_REACH, front = oz + 0.5,
                    back = oz - 0.5, source = "pretailleuse (bras a droite)" }
            end
        end
        -- mêmes repères qu'un objet déjà lu (moissonneuse qui rend ceux de sa coupe) : compté une fois
        if not shared and m ~= nil and m.width >= FPToolProfile.MIN_WIDTH then
            if m.left ~= nil then
                seen[m.left] = true
            end
            m.object = o
            measures[#measures + 1] = m
            if isFolded(o) then
                notes[#notes + 1] = "outil replie : " .. fullName(o) .. " (largeur du jeu, decalage a verifier deplie)"
            end
        end
    end
    local extentMeasures = measures -- repères avant / arrière : tous les outils (manœuvres inchangées)
    -- (19/11) récolte avec une coupe attelée : seule la coupe donne la largeur (la moissonneuse elle-même ne coupe pas)
    if kind == "recolte" and #measures > 1 then
        local cutters = {}
        for _, m in ipairs(measures) do
            if m.object ~= nil and m.object.spec_cutter ~= nil then
                cutters[#cutters + 1] = m
            end
        end
        if #cutters > 0 and #cutters < #measures then
            local dropped = {}
            for _, m in ipairs(measures) do
                if m.object == nil or m.object.spec_cutter == nil then
                    dropped[#dropped + 1] = string.format("%s %.1f m", fullName(m.object), m.width)
                end
            end
            notes[#notes + 1] = "largeur de la coupe seule (ignoré : " .. table.concat(dropped, ", ") .. ")"
            measures = cutters
        end
    end
    if #measures == 0 then
        return nil, "largeur de l'outil introuvable"
    end
    local best = measures[1]
    local front, back = best.front, best.back
    for _, m in ipairs(measures) do
        if m.width > best.width + 0.05 then
            best = m
        end
    end
    for _, m in ipairs(extentMeasures) do
        front = math.max(front, m.front)
        back = math.min(back, m.back)
    end
    -- (19/11) moissonneuse automotrice + coupe : attelage lu sur la moissonneuse (porté, h 0), comme avant
    local hitchObject = best.object
    if kind == "recolte" and best.object ~= nil and best.object.spec_cutter ~= nil and vehicle.spec_combine ~= nil then
        hitchObject = vehicle
    end
    if #measures > 1 then
        local list = {}
        for _, m in ipairs(measures) do
            list[#list + 1] = string.format("%s %.1f m", fullName(m.object), m.width)
        end
        notes[#notes + 1] = "plusieurs outils (" .. table.concat(list, ", ") .. ") : largeur max retenue"
    end

    local turnRadius, radiusDetail, chains, cornerRadius, tractorRadius = FPToolProfile.readRadius(vehicle, objects, notes)
    local hitch = FPToolProfile.hitchOf(vehicle, hitchObject, chains)
    local bodyWidth = FPToolProfile.bodyWidthOf(best.object, kind, best.width)
    -- (04/12) pulvé : largeur de la machine (cuve) gardée à part ; en vigne les bras sont aériens, les manœuvres se
    -- font à cette largeur (FieldPlanGenerator)
    if kind == "traitement" and best.object ~= nil and best.object.spec_sprayer ~= nil and type(best.object.size) == "table" then
        local tw = tonumber(best.object.size.width)
        -- (04/12, vigne 249, WinAir 1000 : largeur du jeu 2,3 m bras repliés compris, aucun demi-tour au bout côté
        -- muret) largeur aux pneus de l'outil quand elle est plus petite : les bras passent au-dessus des rangs
        if ADPathCalculator ~= nil and ADPathCalculator.getWheelsWidth ~= nil then
            local okW, ww = pcall(ADPathCalculator.getWheelsWidth, best.object)
            if okW and type(ww) == "number" and ww > 0.5 and (tw == nil or ww < tw) then
                notes[#notes + 1] = string.format("pulve : largeur aux pneus %.2f m (largeur du jeu %.1f m, bras replies compris)", ww, tw or 0)
                tw = ww
            end
        end
        if tw ~= nil and tw > 0.5 and tw < best.width then
            hitch.tankWidth = round(tw, 0.1)
        end
    end
    if bodyWidth ~= nil then
        hitch.bodyWidth = bodyWidth
        notes[#notes + 1] = string.format("machine etroite : %.1f m de large pour %.1f m de travail (manoeuvres a l'encombrement)", bodyWidth, best.width)
    end

    local lowerTime = 0
    for _, o in ipairs(work) do
        lowerTime = math.max(lowerTime, lowerTimeOf(o))
    end
    if lowerTime <= 0 then
        lowerTime = FPToolProfile.DEFAULT_LOWER_TIME
    end

    -- identifiant : fichiers des outils de travail + configurations, triés (même outil = même id)
    local ids, names = {}, {}
    for _, o in ipairs(work) do
        local k = shortConfigName(o)
        if k ~= nil then
            ids[#ids + 1] = k .. configPart(o)
        end
        names[#names + 1] = fullName(o)
    end
    table.sort(ids)

    local defaults = KIND_DEFAULTS[kind]
    -- (28/11) outil replié : le décalage lu replié est faux (semoir lu à -5,4 m, 0 déplié) ; plan fait outil centré
    local offsetX = round(best.offsetX, FPToolProfile.WIDTH_STEP)
    if best.object ~= nil and isFolded(best.object) and offsetX ~= 0 then
        notes[#notes + 1] = string.format("outil replie : decalage lu replie %.1f m ignore, plan fait outil centre", offsetX)
        offsetX = 0
    end
    local profile = {
        width = round(best.width, FPToolProfile.WIDTH_STEP),
        offsetX = offsetX,
        turnRadius = turnRadius,
        tractorRadius = tractorRadius, -- (02/12) braquage à fond du tracteur, sans marge (vigne : FPPlanVines.TURN_MARGIN)
        tractorWidth = vehicle.size ~= nil and tonumber(vehicle.size.width) or nil, -- (03/12) largeur du tracteur (vigne)
        cornerRadius = cornerRadius, -- (28/11) arrondi des coins de fourrière (semi-porté en butée : suit le tracteur)
        canReverse = true,
        kind = kind,
        headlandFirst = FPToolProfile.headlandFirstFor(kind, isPlough),
        finishAtEntry = defaults.finishAtEntry == true,
        entrySquare = entrySquare == true,
        isPlough = isPlough == true,
        frontMarker = round(front, 0.1),
        backMarker = round(back, 0.1),
        lowerTime = round(lowerTime, 0.1),
        toolId = #ids > 0 and table.concat(ids, "+") or "?",
        label = table.concat(names, " + "),
        hitch = hitch,
        notes = notes -- en plus du contrat : remarques pour le journal et fpOutil
    }
    -- [FP ventor-recul-entree] machine automotrice dont la coupe est très loin devant (LONG_FRONT m et plus, Ventor 4150 :
    -- 10,2 m ; Varitron 470 : 6,2 m, inchangée) : arrière de la machine derrière son point de conduite (demi-longueur),
    -- pour arrêter les reculs du dégagement d'entrée avant qu'il touche un autre champ
    if hitchObject == vehicle and (front + back) / 2 >= FPToolProfile.LONG_FRONT and type(vehicle.size) == "table" and tonumber(vehicle.size.length) ~= nil then
        profile.bodyRear = round(tonumber(vehicle.size.length) / 2, 0.1)
    end
    if FPPlanGrass ~= nil then FPPlanGrass.adjustProfile(profile, { measures = measures, work = work, ref = ref, vehicle = vehicle, chains = chains, localXZ = localXZ }) end -- (17/11) herbe : faucheuses combinées, côté de l'andain (FieldPlanGrass.lua)
    trace("outil %s : %s (%s), largeur %.1f m (%s), decalage %.1f, rayon %.1f m (%s), attelage %s h=%.1f L=%.1f, avant %.1f arriere %.1f, baisse %.1f s",
        profile.toolId, profile.kind, why or "?", profile.width, best.source, profile.offsetX, profile.turnRadius, radiusDetail,
        hitch.kind, hitch.h, hitch.L,
        profile.frontMarker, profile.backMarker, profile.lowerTime)
    for _, n in ipairs(notes) do
        trace("outil %s : %s", profile.toolId, n)
    end
    return profile
end

-- ------------------------------------------------------------------------------------------------------------
-- (26/11) Outil avant choisi au HUD, pas encore attelé : profil de l'ensemble au départ
-- ------------------------------------------------------------------------------------------------------------
-- front : la barre de la ligne « Barre » d'une moissonneuse ou d'une ensileuse, ou l'outil de la ligne « Outil
-- avant » d'un tracteur, pas encore attelé (sur sa remorque, par terre). base : nil, ou l'outil déjà retenu
-- { profile, object, attached } (outil attelé, ou outil de la ligne « Outil » pas attelé) auquel il s'ajoute.
-- Largeur et décalage : ceux de l'outil le plus large, lus sur lui seul. Type de travail et identifiant : ceux de
-- l'ensemble (machine + outils), pour que les réglages du plan faits avant le départ soient retrouvés une fois tout
-- attelé. Repères avant / arrière estimés (outil devant la machine). nil, raison si l'outil n'a pas de largeur lisible.
function FPToolProfile.readWithFront(vehicle, front, base)
    if vehicle == nil or front == nil then
        return nil, "aucun outil avant"
    end
    local pf, why = FPToolProfile.read(front)
    if type(pf) ~= "table" then
        return nil, why
    end
    local bp = base ~= nil and type(base.profile) == "table" and base.profile or nil
    local own, onFront = {}, {}
    collect(vehicle, own, 0)
    collect(front, onFront, 0)
    local lists = { own, onFront }
    if vehicle.spec_combine ~= nil then
        -- moissonneuse, ensileuse : la barre choisie remplace celle qui est attelée
        lists = { { vehicle }, onFront }
    elseif bp ~= nil and not base.attached then
        -- outil arrière choisi pas attelé : il remplacera ce qui est attelé
        local onBase = {}
        collect(base.object, onBase, 0)
        lists = { { vehicle }, onBase, onFront }
    end
    local work, seen = {}, {}
    for _, list in ipairs(lists) do
        for _, o in ipairs(list) do
            if not seen[o] and isWorkObject(o) then
                seen[o] = true
                work[#work + 1] = o
            end
        end
    end
    -- le profil de l'outil le plus large (copie : celui de base n'est pas changé)
    local source = pf
    if bp ~= nil and (tonumber(bp.width) or 0) >= (tonumber(pf.width) or 0) then
        source = bp
    end
    local p = {}
    for k, v in pairs(source) do
        p[k] = v
    end
    local notes = {}
    for _, n in ipairs(type(source.notes) == "table" and source.notes or {}) do
        notes[#notes + 1] = n
    end
    p.notes = notes
    local kind, isPlough, entrySquare = FPToolProfile.kindOf(work)
    if kind ~= nil then
        local defaults = KIND_DEFAULTS[kind]
        p.kind = kind
        p.isPlough = isPlough == true
        p.entrySquare = entrySquare == true
        p.headlandFirst = FPToolProfile.headlandFirstFor(kind, isPlough)
        p.finishAtEntry = defaults.finishAtEntry == true
    end
    local ids, names = {}, {}
    for _, o in ipairs(work) do
        local k = shortConfigName(o)
        if k ~= nil then
            ids[#ids + 1] = k .. configPart(o)
        end
        names[#names + 1] = fullName(o)
    end
    table.sort(ids)
    if #ids > 0 then
        p.toolId = table.concat(ids, "+")
    end
    p.label = table.concat(names, " + ")
    local radius, _, chains, cornerR, r0 = FPToolProfile.readRadius(vehicle, own, notes)
    p.turnRadius = math.max(radius, bp ~= nil and tonumber(bp.turnRadius) or 0)
    p.tractorRadius = bp == nil and r0 or nil
    p.tractorWidth = bp == nil and vehicle.size ~= nil and tonumber(vehicle.size.width) or nil
    p.cornerRadius = math.max(cornerR or radius, bp ~= nil and tonumber(bp.cornerRadius or bp.turnRadius) or 0)
    if bp ~= nil then
        p.hitch = bp.hitch -- l'outil arrière décide des manœuvres
    else
        -- outil porté à l'avant (machine automotrice : attelage lu sur la machine, comme attelé)
        local bodyWidth = pf.hitch ~= nil and pf.hitch.bodyWidth or nil
        p.hitch = FPToolProfile.hitchOf(vehicle, vehicle, chains)
        p.hitch.bodyWidth = bodyWidth
    end
    -- repères lus sur l'outil avant seul : remis devant la machine (demi-longueur de la machine)
    local half = ((type(vehicle.size) == "table" and tonumber(vehicle.size.length)) or FPToolProfile.DEFAULT_HARVESTER_LENGTH) / 2
    local front1, back1 = pf.frontMarker + half, pf.backMarker + half
    if bp ~= nil then
        p.frontMarker = round(math.max(bp.frontMarker, front1), 0.1)
        p.backMarker = round(math.min(bp.backMarker, back1), 0.1)
    else
        p.frontMarker = round(front1, 0.1)
        p.backMarker = round(back1, 0.1)
    end
    -- récolte : côté de la goulotte et ensileuse lus sur la machine, pas sur la barre seule
    if vehicle.spec_combine ~= nil and ADFieldWorkMode ~= nil then
        p.pipeSide, p.pipeSideFrom, p.chopper, p.pickup = nil, nil, nil, nil
        if p.kind == "recolte" and p.entrySquare ~= true and ADFieldWorkMode.chopperHeader ~= nil then
            p.chopper = true
            local okH, h = call(ADFieldWorkMode.chopperHeader, front)
            p.pickup = okH and h == "pickup" or false
            if not p.pickup and ADFieldWorkMode.chopperSide ~= nil then
                local okS, side, from = call(ADFieldWorkMode.chopperSide, vehicle)
                p.pipeSide = okS and side or ADFieldWorkMode.CHOPPER_DEFAULT_SIDE
                p.pipeSideFrom = okS and from or "par défaut"
            end
        elseif p.kind == "recolte" and ADFieldWorkMode.pipeSideOf ~= nil then
            local okS, side = call(ADFieldWorkMode.pipeSideOf, vehicle)
            p.pipeSide = okS and side or nil
        end
    end
    p.frontPending = true
    notes[#notes + 1] = "outil avant pas encore attele (" .. fullName(front) .. ") : reperes avant / arriere estimes"
    trace("outil %s : outil avant choisi pas encore attele, profil de l'ensemble (largeur %.1f m, rayon %.1f m, avant %.1f arriere %.1f)",
        p.toolId, p.width, p.turnRadius, p.frontMarker, p.backMarker)
    return p
end
