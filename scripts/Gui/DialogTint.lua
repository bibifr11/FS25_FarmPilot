-- ============================================================================================================
-- FarmPilot : DialogTint.lua (22/11 : fenêtres FP aussi claires que le HUD)
-- Les fenêtres FarmPilot (fonds ThreePartBitmap fp_dialogBgTopSmall / fp_dialogBgMiddleSmall / fp_dialogBgBottom, et
-- fp_siloBg* de la fenêtre Tassage) étaient très sombres : le jeu multiplie imageColor par la texture déjà sombre du
-- cadre (rendu 7 8 9 sur 255 même avec 0.35 0.44 0.48). Le panneau de droite du « Plan du champ », lui, est peint avec
-- un carré blanc uni (hud/pixel_white.dds) coloré : rendu 28 37 49, la teinte du HUD retenue.
-- Ici : après le chargement des fenêtres (Gui.lua, AutoDrive:loadGUI), chaque fond fp_dialogBg* / fp_siloBg* est
-- dessiné en uni avec le même carré blanc, aux couleurs FPDialogTint.COLORS (bandeau du titre un peu plus clair, corps
-- = panneau du plan, bande des boutons un peu plus sombre). Sans le carré (pas encore prêt) : dessin d'origine.
-- Coins carrés (plus d'arrondi de la texture).
-- ============================================================================================================

FPDialogTint = {}

FPDialogTint.COLORS = {
    -- (22/11 10h) bleu nuit plus sombre et moins saturé ; rendu
    -- visé sur 255 : bandeau 27 33 44, corps 21 26 35, boutons 15 18 25 (avant : 34 45 60 / 28 38 49 / 22 28 38)
    top = { 0.0090, 0.0140, 0.0264, 0.97 },  -- bandeau du titre
    middle = { 0.0052, 0.0083, 0.0160, 0.96 }, -- corps
    bottom = { 0.0090, 0.0140, 0.0264, 0.97 },  -- bande des boutons : (22/11 11h) même couleur que le bandeau du titre
}

-- profil (ou id posé dans le XML) -> partie
FPDialogTint.PARTS = {
    fp_dialogBgTopSmall = "top", fp_siloBgTop = "top", fpBgTop = "top",
    fp_dialogBgMiddleSmall = "middle", fp_siloBgMiddle = "middle", fpBgMiddle = "middle",
    fp_dialogBgBottom = "bottom", fp_siloBgBottom = "bottom", fpBgBottom = "bottom",
}

function FPDialogTint.pixel()
    if FPDialogTint.overlay == nil then
        local ok, o = pcall(createImageOverlay, Utils.getFilename("hud/pixel_white.dds", AutoDrive.directory or g_currentModDirectory))
        FPDialogTint.overlay = (ok and o ~= nil and o ~= 0) and o or false
    end
    local o = FPDialogTint.overlay
    if not o then
        return nil
    end
    if getIsOverlayReady ~= nil then
        local ok, ready = pcall(getIsOverlayReady, o)
        if ok and not ready then
            return nil
        end
    end
    return o
end

local function partOf(el)
    local p = type(el.profile) == "string" and FPDialogTint.PARTS[el.profile] or nil
    if p == nil and type(el.id) == "string" then
        p = FPDialogTint.PARTS[el.id]
    end
    return p
end

local function hook(el, part)
    if el.fpTintHooked then
        return
    end
    el.fpTintHooked = true
    local baseDraw = el.draw
    el.draw = function(self, ...)
        local o = FPDialogTint.pixel()
        if o == nil or self.absPosition == nil or self.absSize == nil then
            return baseDraw(self, ...)
        end
        if self.getIsVisible ~= nil and not self:getIsVisible() then
            return
        end
        local c = FPDialogTint.COLORS[part]
        setOverlayColor(o, c[1], c[2], c[3], c[4])
        setOverlayRotation(o, 0, 0, 0)
        renderOverlay(o, self.absPosition[1], self.absPosition[2], self.absSize[1], self.absSize[2])
    end
end

local function walk(el, depth, count)
    if type(el) ~= "table" or depth > 12 then
        return count
    end
    local part = partOf(el)
    if part ~= nil then
        hook(el, part)
        count = count + 1
    end
    if type(el.elements) == "table" then
        for _, child in ipairs(el.elements) do
            count = walk(child, depth + 1, count)
        end
    end
    return count
end

-- appelé à la fin du chargement des fenêtres FarmPilot (Gui.lua)
function FPDialogTint.apply()
    local count = 0
    for _, gui in pairs(AutoDrive.gui or {}) do
        count = walk(gui, 0, count)
    end
    print(string.format("[FP-Gui] fonds de fenêtre unis (teinte du HUD) : %d", count))
end
