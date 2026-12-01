-- Look.lua: one look for every KisMax window, in the colours of Naowh's theme: a header strip with an accent line, a
-- soft shadow, column headings on a strip of their own, rows that light up with an accent edge, item icons and quality
-- colours, a thin scroll mark, a text box. Decoration only: it moves nothing the windows placed.
local _, NPP = ...

local Look = {}
NPP.Look = Look

local FALLBACK = {
    bg = { r = 0.10, g = 0.11, b = 0.11 }, panel = { r = 0.12, g = 0.13, b = 0.13 }, line = { r = 0.22, g = 0.23, b = 0.25 },
    fg = { r = 0.94, g = 0.95, b = 0.95 }, muted = { r = 0.60, g = 0.62, b = 0.65 }, accent = { r = 0, g = 0.57, b = 0.93 },
}

local function Color(name)
    local T = NPP.ns and NPP.ns.THEME
    return T and T[name] or FALLBACK[name]
end
Look.Color = Color

-- A flat texture; sublevel keeps it over the window's own background (which is at 0).
local function Fill(parent, layer, sublevel, c, alpha)
    local t = parent:CreateTexture(nil, layer, nil, sublevel or 0)
    t:SetColorTexture(c.r, c.g, c.b, alpha)
    return t
end

local BLACK, WHITE = { r = 0, g = 0, b = 0 }, { r = 1, g = 1, b = 1 }

-- Window chrome: shadow, header strip (headerH tall, 0 = none) and the accent line under it.
function Look.Window(f, headerH)
    if f.kmLook then return end
    f.kmLook = true
    for i = 1, 5 do
        local shadow = Fill(f, "BACKGROUND", -8, BLACK, 0.10)
        shadow:SetPoint("TOPLEFT", -i, i)
        shadow:SetPoint("BOTTOMRIGHT", i, -i)
    end
    local accent = Color("accent")
    local line = Fill(f, "BORDER", 2, accent, 0.9)
    line:SetHeight(2)
    if headerH and headerH > 0 then
        local head = Fill(f, "BACKGROUND", 2, WHITE, 0.05)
        head:SetPoint("TOPLEFT", 1, -1)
        head:SetPoint("TOPRIGHT", -1, -1)
        head:SetHeight(headerH - 1)
        line:SetPoint("TOPLEFT", 1, -headerH)
        line:SetPoint("TOPRIGHT", -1, -headerH)
    else
        line:SetPoint("TOPLEFT", 1, -1)
        line:SetPoint("TOPRIGHT", -1, -1)
    end
end

-- A strip behind the column headings, y from the window's top; left: where it starts.
function Look.Headings(f, y, h, left, right)
    local strip = Fill(f, "BACKGROUND", 3, Color("accent"), 0.10)
    strip:SetPoint("TOPLEFT", left or 1, y)
    strip:SetPoint("TOPRIGHT", -(right or 1), y)
    strip:SetHeight(h)
    return strip
end

-- A list row: every second one a shade lighter; under the mouse an accent wash and an edge on the left.
function Look.Row(row, i)
    if i and i % 2 == 0 then
        Fill(row, "BACKGROUND", 0, WHITE, 0.035):SetAllPoints()
    end
    local accent = Color("accent")
    Fill(row, "HIGHLIGHT", 0, accent, 0.14):SetAllPoints()
    local edge = Fill(row, "HIGHLIGHT", 1, accent, 1)
    edge:SetPoint("TOPLEFT", -4, 0)
    edge:SetPoint("BOTTOMLEFT", -4, 0)
    edge:SetWidth(2)
end

-- A bar along a row's bottom, 0..1 of its width (how it compares with the best row shown).
function Look.Bar(row, share)
    if not row.kmBar then
        row.kmBar = Fill(row, "BORDER", 0, { r = 0.30, g = 0.82, b = 0.48 }, 0.55)
        row.kmBar:SetPoint("BOTTOMLEFT", 0, 0)
        row.kmBar:SetHeight(1)
    end
    local w = row:GetWidth() * math.max(0, math.min(1, share or 0))
    row.kmBar:SetShown(w >= 1)
    if w >= 1 then row.kmBar:SetWidth(w) end
end

-- A picked tab or button of Naowh's: its resting border in the accent colour.
function Look.Pick(b, on)
    if not (b and b._border and b._border.SetColor) or b._forever then return end
    local c = on and Color("accent") or Color("line")
    b._rest = c
    b._border:SetColor(c.r, c.g, c.b, 1)
end

-- A close button that goes red under the mouse.
function Look.Close(b)
    if not (b and b.HookScript) or b._forever then return end
    b:HookScript("OnEnter", function(self)
        if self._bg then self._bg:SetColorTexture(0.75, 0.18, 0.18, 1) end
        if self._border and self._border.SetColor then self._border:SetColor(0.95, 0.35, 0.35, 1) end
    end)
end

-- A text box in the theme's colours. onCommit(text) on Enter or when it is left; Escape puts the old text back.
function Look.Edit(parent, w, h, onCommit)
    local box = CreateFrame("EditBox", nil, parent)
    box:SetSize(w, h)
    box:SetAutoFocus(false)
    box:SetFontObject("GameFontHighlightSmall")
    box:SetJustifyH("CENTER")
    box:SetTextInsets(4, 4, 0, 0)
    Fill(box, "BACKGROUND", 0, BLACK, 0.45):SetAllPoints()
    local border = NPP.ns and NPP.ns.Border and NPP.ns.Border(box, Color("line")) or nil
    local function Edge(c)
        if border and border.SetColor then border:SetColor(c.r, c.g, c.b, 1) end
    end
    box:SetScript("OnEditFocusGained", function(self)
        self.kmOld = self:GetText()
        Edge(Color("accent"))
        self:HighlightText()
    end)
    box:SetScript("OnEditFocusLost", function(self)
        Edge(Color("line"))
        self:HighlightText(0, 0)
        if self:GetText() ~= self.kmOld then NPP.Safe("text box", onCommit, self:GetText()) end
    end)
    box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEscapePressed", function(self)
        self:SetText(self.kmOld or "")
        self:ClearFocus()
    end)
    return box
end

-- A thin mark on the right edge showing which part of the list is on screen. Returns update(total, visible, offset).
function Look.Scroll(f, top, height)
    local track = Fill(f, "BORDER", 0, WHITE, 0.05)
    track:SetPoint("TOPRIGHT", -3, top)
    track:SetSize(3, height)
    local thumb = Fill(f, "BORDER", 1, Color("accent"), 0.8)
    thumb:SetWidth(3)
    return function(total, visible, offset)
        local on = total > visible
        track:SetShown(on)
        thumb:SetShown(on)
        if not on then return end
        local h = math.max(16, height * visible / total)
        thumb:SetHeight(h)
        thumb:ClearAllPoints()
        thumb:SetPoint("TOP", track, "TOP", 0, -(height - h) * math.min(1, offset / (total - visible)))
    end
end

-- "|T..|t " of an icon file, for the start of a text.
function Look.Icon(file, size)
    if not file then return "" end
    return ("|T%s:%d:%d:0:0:64:64:5:59:5:59|t "):format(tostring(file), size or 16, size or 16)
end

-- An item's name with its icon, in its quality's colour when the game knows it. text: shown instead of the name.
function Look.Item(itemID, text, size)
    if not itemID then return text or "?" end
    local icon = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(itemID)
    local quality = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(itemID)
    local color = quality and quality >= 2 and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
    local name = text or (NPP.Profit and NPP.Profit.ItemName(itemID)) or tostring(itemID)
    if color and color.hex then name = color.hex .. name .. "|r" end
    return Look.Icon(icon, size) .. name
end

-- A recipe's name with the icon of what it makes, else its spell's.
function Look.Recipe(spellID, itemID, name, size)
    if itemID then return Look.Item(itemID, name, size) end
    local icon = spellID and C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(spellID)
    return Look.Icon(icon, size) .. (name or "?")
end
