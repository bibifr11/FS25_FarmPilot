-- ============================================================================================================
-- FarmPilot : AutonomousMassAuto.lua
-- Mode Autonome : « Masse auto », la masse avant suit le poids de l'outil (17/11).
--
-- Règle :
-- - Ligne « Outil avant » sur « Masse auto » (dernier choix de la liste). Une masse ou un outil avant choisi à la
--   main passe toujours avant : c'est lui qui est pris (le choix « Masse auto » est alors enlevé).
-- - Masse conseillée pour l'outil de la ligne « Outil » (ou celui attelé), mêmes règles que le bloc « Masse avant »
--   d'AutoSwitch : outil porté = tracteur lesté seul à 45 % sur l'avant ; semi-porté 50 % et traîné 60 % avec la
--   charge au crochet ; benne / remorque 50 % ; 30 % pour un 2 roues motrices ; au transport, outil levé, au moins
--   30 % sur l'avant ; la plus exigeante, arrondie à 50 kg au-dessus. Le poids de l'outil est connu avant de l'atteler.
-- - Outil dont le poids change avec la charge (benne, remorque, tonne, semoir, pulvé...) : calcul à moitié plein,
--   le juste milieu entre vide et plein.
-- - Choix : il garde sa masse (ou rien) si elle est à TOLERANCES[1] kg ou moins de la conseillée. Sinon la plus
--   proche à 500 kg près ; s'il n'y en a pas, à 750 kg, puis à 1 t (à égalité : celle attelée, puis la plus lourde).
--   « Pas de masse » compte comme une masse de 0 kg. (19/11) Rien à 1 t près : la plus proche quand même (une masse
--   trop légère vaut mieux que rien) ; la sienne si c'est elle la plus proche. Masses vues au journal.
-- - (03/12) Sans masse attelée : moins de MIN_NEEDED kg conseillés = pas de masse ; à partir de MIN_NEEDED, il prend
--   toujours une masse (la plus proche du conseil, mêmes paliers), « pas de masse » n'est plus un choix.
-- - Masses possibles : celles posées dans une zone des masses (MassZoneManager.lua), dételées, de la ferme, qui
--   s'attellent à l'avant de ce tracteur, et qu'aucun autre tracteur ne va chercher.
-- - Échange : la masse attelée est posée dans une place libre de la zone la plus proche (par la route de la
--   destination de la zone, puis le nez en avant), puis la nouvelle est attelée (par la route de la zone), puis
--   l'outil arrière comme avant. Pas de place libre : il garde sa masse. Pas de zone : il garde sa masse.
-- - Un outil avant de travail attelé (faucheuse frontale...) : rien ne change. Moissonneuse : jamais.
-- - (20/11) Fin de travail : la masse est gardée pendant tout le travail, puis rangée à la fin. Au retour, l'outil
--   arrière est posé à sa place (comme avant), puis la masse va dans une place libre de la zone la plus proche de la
--   place du tracteur (par la route de la zone, nez en avant, recul), puis le tracteur se gare. Zones pleines (ou pas
--   de zone) : il garde sa masse et le dit au journal. Masse choisie à la main (pas « Masse auto ») : reste attelée.
--
-- - (24/11) Zone des masses : la route de la zone s'arrête au moins APPROACH_BACK m avant son point (le point est sur la
--   ligne des masses, au milieu) ; de là, chemin en face de la place visée, dans son axe, puis tout droit (prise
--   comme dépose). Jamais en biais vers le point d'attelage d'une masse de la zone.
-- Branché par enveloppes (posées au chargement) : ADFrontFlow.checkStart (le choix), ADFrontFlow.startDropAt
-- (route de la zone d'abord), ADFrontFlow.fetchRoutePoint (masse dans une zone : par la route de la zone),
-- ADFrontFlow.parkWithFront (fin de travail : masse rangée), AutonomousMode.startFetchAttach (masse de la zone : en face).
-- Chargé par register.lua après AutonomousFront.lua et MassZoneManager.lua.
-- ============================================================================================================

ADMassAuto = {}

-- ------------------------------------------------------------------------------------------------------------
-- Réglages
-- ------------------------------------------------------------------------------------------------------------
ADMassAuto.TOLERANCES = { 500, 750, 1000 }   -- kg : écart accepté, palier par palier
ADMassAuto.MIN_NEEDED = 350                  -- kg (03/12) : sans masse attelée, moins que ça conseillé = pas de masse ; à partir de ça, toujours une masse
ADMassAuto.CIBLE = { porte = 0.45, semiPorte = 0.45, traine = 0.40, remorque = 0.30 } -- part sur l'avant au travail ; (28/11) répartition des constructeurs (tracteur 4RM : porté 45/55, semi-porté 45/55, traîné au crochet 40/60) : semiPorte 0,50 → 0,45, traine 0,60 → 0,40 (2,65 t conseillées pour une presse Big Pack sur double essieu, rien sur le crochet) ; (28/11) remorque 0,50 → 0,30 : une benne ne tire pas dans la terre, seulement direction et freinage (3,45 t conseillées pour une Big Body 750 S)
ADMassAuto.CIBLE_2RM = 0.30                  -- tracteur 2 roues motrices : au travail (AutoSwitch)
ADMassAuto.TRANSPORT = 0.30                  -- outil levé : au moins ça sur l'avant
ADMassAuto.LOAD_SHARE = 0.5                  -- outil à charge variable : calculé à moitié plein
ADMassAuto.LOAD_MIN = 0.1                    -- t : cuve plus légère pleine (ficelle, film, AdBlue) : pas comptée
ADMassAuto.ROUTE_NEAR = 30                   -- m de la destination de la zone : plus de route, directement
ADMassAuto.APPROACH_BACK = 20                -- m (24/11) : la route de la zone s'arrête au moins à ça avant son point

local function log(fmt, ...)
    ADAutonomousManager.log("[Masse auto] " .. fmt, ...)
end

local function nameOf(vehicle)
    return tostring(vehicle.ad.stateModule:getName())
end

local function kgText(kg)
    local s = tostring(math.floor((kg or 0) + 0.5))
    local out = s:reverse():gsub("(%d%d%d)", "%1 "):reverse()
    return (out:gsub("^ ", ""))
end

local function label(o)
    if o == nil then
        return "pas de masse"
    end
    local ok, l = FarmPilotCall(ADAutonomousManager.frontLabel, o)
    return ok and tostring(l) or ADAutonomousManager.toolLabel(o)
end

-- ------------------------------------------------------------------------------------------------------------
-- Calcul (repris du bloc « Masse avant » d'AutoSwitch, Ballast.lua) : moments au pont arrière du tracteur
--   tr = { masse, zG, zAv, zAr } (t, m) ; charges = { { m, z } } outils arrière ; zLest : centre de la masse avant
-- ------------------------------------------------------------------------------------------------------------
function ADMassAuto.solve(tr, charges, zLest, kind)
    local Lb = tr.zAv - tr.zAr
    if Lb < 0.5 or kind == nil then
        return nil
    end
    local function frontOf(m, z)
        return m * (z - tr.zAr) / Lb
    end
    local avSeul, totSeul = frontOf(tr.masse, tr.zG), tr.masse
    local avArr, totArr = avSeul, totSeul
    for _, c in ipairs(charges) do
        avArr, totArr = avArr + frontOf(c.m, c.z), totArr + c.m
    end
    local k = (zLest - tr.zAr) / Lb
    local function lestPour(a0, t0, r)
        if k - r <= 0.05 then
            return 0
        end
        return (r * t0 - a0) / (k - r)
    end
    local r = ADMassAuto.CIBLE[kind] or 0.45
    if tr.quatreRM == false then
        r = ADMassAuto.CIBLE_2RM
    end
    local bTravail
    if kind == "porte" then
        bTravail = lestPour(avSeul, totSeul, r)
    else
        bTravail = lestPour(avArr, totArr, r)
    end
    local bTransport = lestPour(avArr, totArr, ADMassAuto.TRANSPORT)
    local b = math.max(bTravail, bTransport, 0)
    return math.ceil(b * 1000 / 50 - 1e-6) * 50, bTransport > bTravail and "transport" or "travail"
end

-- ------------------------------------------------------------------------------------------------------------
-- Lecture du jeu
-- ------------------------------------------------------------------------------------------------------------
local function zIn(ref, node, x, y, z)
    local wx, wy, wz = localToWorld(node, x or 0, y or 0, z or 0)
    local _, _, lz = worldToLocal(ref, wx, wy, wz)
    return lz
end

local function refOf(v)
    return v.rootNode or (v.components ~= nil and v.components[1] ~= nil and v.components[1].node) or nil
end

-- masse à vide (t) et centre de gravité z (repère ref) d'un véhicule ; empty : sans le contenu des cuves
local function ownMass(v, ref, empty)
    local m, mz = 0, 0
    for _, c in ipairs(v.components or {}) do
        if c.node ~= nil and c.node ~= 0 then
            local cm = (empty and c.defaultMass) or (v.getComponentMass ~= nil and v:getComponentMass(c)) or c.mass or c.defaultMass or 0
            if cm > 0 then
                local cx, cy, cz = getCenterOfMass(c.node)
                m, mz = m + cm, mz + cm * zIn(ref, c.node, cx, cy, cz)
            end
        end
    end
    if m <= 0 then
        return 0, 0
    end
    return m, mz / m
end

-- t de charge quand l'outil est plein (cuves de plus de LOAD_MIN t)
function ADMassAuto.fullLoad(tool)
    if tool.getFillUnits == nil or g_fillTypeManager == nil then
        return 0
    end
    local total = 0
    for index, unit in pairs(tool:getFillUnits() or {}) do
        local cap = (tool.getFillUnitCapacity ~= nil and tool:getFillUnitCapacity(index)) or unit.capacity or 0
        local ft = tool.getFillUnitFillType ~= nil and tool:getFillUnitFillType(index) or nil
        if ft == nil or ft == 0 or (FillType ~= nil and ft == FillType.UNKNOWN) then
            local supported = tool.getFillUnitSupportedFillTypes ~= nil and tool:getFillUnitSupportedFillTypes(index) or {}
            for f, ok in pairs(supported) do
                if ok then
                    ft = f
                    break
                end
            end
        end
        local desc = ft ~= nil and g_fillTypeManager:getFillTypeByIndex(ft) or nil
        local mpl = desc ~= nil and desc.massPerLiter or 0
        local t = cap * mpl
        if t >= ADMassAuto.LOAD_MIN then
            total = total + t
        end
    end
    return total
end

-- groundOnly : seulement les roues qui touchent le sol (s'il y en a) ; (30/11) les roues des ailes d'un semoir
-- replié (Valtra Momentum 18 : ailes repliées vers l'avant, roues en l'air) déplaçaient l'appui vers l'avant :
-- 0,0 t sur le tracteur replié, 2,0 t déplié
local function wheelNodes(v, groundOnly)
    local out, grounded = {}, {}
    local wheels = v.spec_wheels ~= nil and v.spec_wheels.wheels or nil
    for _, w in ipairs(wheels or {}) do
        local node = w.repr or w.driveNode or w.node
        if node ~= nil and node ~= 0 then
            out[#out + 1] = node
            if w.physics ~= nil and w.physics.hasGroundContact then
                grounded[#grounded + 1] = node
            end
        end
    end
    if groundOnly and #grounded > 0 then
        return grounded
    end
    return out
end

-- 4 roues motrices ? true / false, nil si illisible (compté 4 roues motrices) ; mêmes différentiels lus que le bloc
-- « Masse avant » d'AutoSwitch (Transmission.lua)
function ADMassAuto.is4wd(v)
    local sm = v.spec_motorized
    local diffs = sm ~= nil and sm.differentials or nil
    local ws = v.spec_wheels
    local ref = refOf(v)
    if type(diffs) ~= "table" or #diffs == 0 or ws == nil or ws.wheels == nil or ref == nil then
        return nil
    end
    local referenced = {}
    for _, d in ipairs(diffs) do
        if d.diffIndex1IsWheel ~= true and type(d.diffIndex1) == "number" then referenced[d.diffIndex1 + 1] = true end
        if d.diffIndex2IsWheel ~= true and type(d.diffIndex2) == "number" then referenced[d.diffIndex2 + 1] = true end
    end
    local root
    for i = 1, #diffs do
        if not referenced[i] then
            if root ~= nil then
                return nil
            end
            root = i
        end
    end
    if root == nil then
        return nil
    end
    local driven, visiting, valid = {}, {}, true
    local function walk(index, isWheel)
        if not valid or type(index) ~= "number" then
            valid = false
            return
        end
        if isWheel then
            driven[index] = true
            return
        end
        local i = index + 1
        local d = diffs[i]
        if d == nil or visiting[i] then
            valid = false
            return
        end
        visiting[i] = true
        walk(d.diffIndex1, d.diffIndex1IsWheel == true)
        walk(d.diffIndex2, d.diffIndex2IsWheel == true)
        visiting[i] = nil
    end
    walk(root - 1, false)
    if not valid then
        return nil
    end
    local zs, minZ, maxZ = {}, math.huge, -math.huge
    for i, w in ipairs(ws.wheels) do
        local node = w.repr or w.driveNode or w.node
        if node ~= nil and node ~= 0 then
            local z = zIn(ref, node)
            zs[i] = z
            minZ, maxZ = math.min(minZ, z), math.max(maxZ, z)
        end
    end
    if maxZ - minZ < 0.5 then
        return nil
    end
    local mid = (minZ + maxZ) / 2
    local front, rear = false, false
    for i in pairs(driven) do
        if zs[i] == nil then
            return nil
        end
        if zs[i] >= mid then front = true else rear = true end
    end
    if not front and not rear then
        return nil
    end
    return front and rear
end

-- type d'attelage de l'outil : porte / semiPorte / traine / remorque
local function kindOf(tool, input)
    local jt = input ~= nil and input.jointType or nil
    if AttacherJoints ~= nil and jt ~= nil and jt == AttacherJoints.JOINTTYPE_IMPLEMENT then
        -- (28/11) attelé aux bras de relevage sans 3e point et sur ses roues (rouleau Özdöken RC 950, semoir Momentum,
        -- Prios 440) : traîné, son poids est sur ses roues ; il était compté porté, tout sur le tracteur (2,5 t pour un
        -- rouleau)
        if input.topReferenceNode == nil and #wheelNodes(tool) > 0 then
            return "traine"
        end
        return "porte"
    end
    if tool.spec_trailer ~= nil then
        return "remorque"
    end
    if AttacherJoints ~= nil and AttacherJoints.JOINTTYPE_SEMIMOUNTED ~= nil and jt == AttacherJoints.JOINTTYPE_SEMIMOUNTED then
        return "semiPorte"
    end
    if #wheelNodes(tool) == 0 then
        return "porte"
    end
    return "traine"
end

-- outil repliable : true déplié, false replié (ou en mouvement), nil pas repliable
function ADMassAuto.isUnfolded(tool)
    local spec = tool ~= nil and tool.spec_foldable or nil
    if spec == nil or not spec.hasFoldingParts or tool.getIsUnfolded == nil then
        return nil
    end
    return tool:getIsUnfolded() == true
end

-- masse avant conseillée (kg) pour cet outil attelé à l'arrière de ce tracteur ; info pour le journal ; nil si
-- le calcul est impossible
function ADMassAuto.advisedKg(vehicle, tool)
    local ref = refOf(vehicle)
    local wheels = wheelNodes(vehicle)
    if ref == nil or #wheels < 2 or tool == nil then
        return nil, "tracteur sans roues ou sans outil"
    end
    local zAv, zAr = -math.huge, math.huge
    for _, node in ipairs(wheels) do
        local z = zIn(ref, node)
        zAv, zAr = math.max(zAv, z), math.min(zAr, z)
    end
    if zAv - zAr < 0.5 then
        return nil, "empattement inconnu"
    end
    local m, zG = ownMass(vehicle, ref, false)
    if m <= 0 then
        return nil, "masse du tracteur inconnue"
    end
    local okW, fourWd = FarmPilotCall(ADMassAuto.is4wd, vehicle)
    local tr = { masse = m, zG = zG, zAv = zAv, zAr = zAr, quatreRM = not (okW and fourWd == false) }
    -- outil : point d'attelage arrière du tracteur, son point d'attelage, son centre de gravité et ses roues (dans son repère)
    local _, joint, _, input = ADAutonomousManager.matchJoints(vehicle, tool, false)
    if joint == nil or joint.jointTransform == nil or input == nil or input.node == nil then
        return nil, "pas d'attelage arrière pour l'outil"
    end
    local tref = refOf(tool)
    local tm, tzG = ownMass(tool, tref, true)
    local load = ADMassAuto.fullLoad(tool)
    local half = load * ADMassAuto.LOAD_SHARE
    tm = tm + half -- (la charge au centre de gravité de l'outil)
    if tm <= 0 then
        return nil, "masse de l'outil inconnue"
    end
    local zH = zIn(ref, joint.jointTransform)
    local tzJ = zIn(tref, input.node)
    local kind = kindOf(tool, input)
    local charge
    local foldNote = ""
    if kind == "porte" then
        charge = { m = tm, z = zH - (tzJ - tzG) }
    else
        local tw = wheelNodes(tool, true)
        local sz = 0
        for _, node in ipairs(tw) do
            sz = sz + zIn(tref, node)
        end
        local tzW = #tw > 0 and sz / #tw or tzG
        local bras = tzW - tzJ
        local part = math.abs(bras) < 0.05 and 0 or math.max(0, math.min(1, (tzW - tzG) / bras))
        -- (30/11) outil repliable : la part sur le tracteur est celle du travail (déplié), gardée par outil ; replié,
        -- on reprend la dernière mesurée dépliée (le 728 avait pris une masse outil déplié puis l'avait reposée une
        -- fois l'outil replié)
        local unfolded = ADMassAuto.isUnfolded(tool)
        if unfolded == true then
            tool.fpMassWorkPart = part
        elseif unfolded == false and tool.fpMassWorkPart ~= nil then
            part = tool.fpMassWorkPart
            foldNote = ", part mesurée déplié"
        end
        charge = { m = tm * part, z = zH }
    end
    -- centre de la masse avant : 0,4 m devant l'attelage avant (comme AutoSwitch)
    local zLest = zAv + 1.2
    for _, fj in ipairs(ADAutonomousManager.frontJoints(vehicle)) do
        if fj.joint.jointTransform ~= nil then
            zLest = zIn(ref, fj.joint.jointTransform) + 0.4
            break
        end
    end
    local kg, rule = ADMassAuto.solve(tr, { charge }, zLest, kind)
    if kg == nil then
        return nil, "calcul impossible"
    end
    local info = string.format("tracteur %.1f t%s, outil %s %.1f t%s (%.1f t sur le tracteur%s), règle %s", m, tr.quatreRM and "" or " (2 roues motrices)", kind, tm,
        load > 0 and string.format(" dont %.1f t de charge (moitié de %.1f t)", half, load) or "", charge.m, foldNote, rule)
    return kg, info, kind
end
-- [morceau] Fichier rangé par utilité (50 Ko au plus par fichier) : la liste ci-dessous dit où est chaque chose.
FarmPilotParts = FarmPilotParts or {} -- [morceau]
local fpp = {} -- [morceau]
FarmPilotParts.AutonomousMassAuto = fpp -- [morceau]
fpp.log, fpp.nameOf, fpp.kgText, fpp.label = log, nameOf, kgText, label -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousMassAutoZone.lua", g_currentModDirectory)) -- approche de la zone des masses -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousMassAutoInstall.lua", g_currentModDirectory)) -- branchement dans le mode autonome -- [morceau]
source(Utils.getFilename("scripts/Modes/AutonomousMassAutoPick.lua", g_currentModDirectory)) -- choix et échange de la masse -- [morceau]
