-- Cooldowns.lua: crafts on a cooldown (transmutes, Mooncloth, the Salt Shaker) of all your characters, /km cd.
-- Each character saves its own: recipes while its profession window is open (C_TradeSkillUI.GetRecipeCooldown, so a
-- cooldown several recipes share shows on each of them), items from the bags. Other characters only read it.
-- db.cooldowns[guid] = { name, class, realm, list = { [key] = { name, spell | item, ready = server time } } }
local _, NPP = ...
local L = NPP.L

local Cooldowns = {}
NPP.Cooldowns = Cooldowns

-- items whose use is a craft: item -> what it makes and takes
local ITEMS = { [15846] = { output = 15409, reagent = 8150 } } -- Salt Shaker: Deeprock Salt -> Refined Deeprock Salt
local AH_KEEP = 0.95
local WRAP = 2 ^ 32 / 1000 -- GetTime() start values from before a restart of the computer come this much too high
local ROWS, ROW_H, PAD = 14, 20, 10
local COLS = {
    { title = "Character", w = 110, align = "LEFT" },
    { title = "Craft", w = 220, align = "LEFT", max = 320 },
    { title = "Ready", w = 130, align = "LEFT" },
    { title = "Profit now", w = 110, align = "RIGHT" },
    { title = "Per day", w = 90, align = "RIGHT" },
}
local GREEN, GREY, GOLD = "|cff4dd17a", "|cff999999", "|cffffd100"

local frame, rows, heads, info
local offset = 0

local function All()
    if not NPP.db then return {} end
    if type(NPP.db.cooldowns) ~= "table" then NPP.db.cooldowns = {} end
    return NPP.db.cooldowns
end

local function Me()
    local guid = UnitGUID("player")
    if not guid then return end
    local me = All()[guid]
    if not me then
        me = { list = {} }
        All()[guid] = me
    end
    me.name, me.class = UnitName("player"), select(2, UnitClass("player"))
    local ns = NPP.ns
    local ok, realm = false, nil
    if ns and type(ns.RealmName) == "function" then ok, realm = pcall(ns.RealmName) end
    if ok and type(realm) == "string" and realm ~= "" then me.realm = realm end
    return me
end

-- The open profession's learned recipes with a cooldown. Another player's list is never read.
local function ScanRecipes()
    local W = NPP.P and NPP.P.State
    if not W or W.linked or not (W.frame and W.frame:IsShown()) then return end
    if C_TradeSkillUI.IsTradeSkillLinked and C_TradeSkillUI.IsTradeSkillLinked() then return end
    local ids = C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetAllRecipeIDs()
    if not ids or #ids == 0 then return end
    local me = Me()
    if not me then return end
    local now = GetServerTime()
    for _, id in ipairs(ids) do
        local ri = C_TradeSkillUI.GetRecipeInfo(id)
        if ri and ri.learned then
            local has, left = NPP.RecipeCooldown(id)
            if has then
                me.list["s" .. id] = { name = ri.name, spell = id, ready = left > 0 and now + left or 0 }
            end
        end
    end
end

local function ScanItems()
    local me = Me()
    if not (me and C_Container and C_Container.GetItemCooldown and C_Item and C_Item.GetItemCount) then return end
    for itemID in pairs(ITEMS) do
        if (C_Item.GetItemCount(itemID) or 0) > 0 then
            local start, duration = C_Container.GetItemCooldown(itemID)
            local ready = 0
            if type(start) == "number" and type(duration) == "number" and duration > 60 and start > 0 then
                if start > GetTime() then start = start - WRAP end
                local left = start + duration - GetTime()
                if left > 0 then ready = GetServerTime() + left end
            end
            me.list["i" .. itemID] = { name = (C_Item.GetItemInfo(itemID)), item = itemID, ready = ready }
        end
    end
end

-- Profit of one use at today's prices, or nil. Items: one unit made from one, marked as a guess.
local function ProfitOf(e)
    if e.spell then
        local ok, v = pcall(NPP.Profit.Get, e.spell)
        if ok and type(v) == "table" and v.missing == 0 and v.profit then return v.profit end
        return
    end
    local it = e.item and ITEMS[e.item]
    if not it then return end
    local sale, cost = NPP.PriceSource.AH(it.output), NPP.PriceSource.Buy(it.reagent)
    if sale and cost then return sale * AH_KEEP - cost, true end
end

-- { { guid, who, e, key, left } }, the soonest first
local function List()
    local out, now = {}, GetServerTime()
    for guid, ch in pairs(All()) do
        if type(ch) == "table" and type(ch.list) == "table" then
            for key, e in pairs(ch.list) do
                out[#out + 1] = { guid = guid, ch = ch, e = e, key = key, left = math.max(0, (e.ready or 0) - now) }
            end
        end
    end
    table.sort(out, function(a, b)
        if a.left ~= b.left then return a.left < b.left end
        if (a.ch.name or "") ~= (b.ch.name or "") then return (a.ch.name or "") < (b.ch.name or "") end
        if (a.e.name or "") ~= (b.e.name or "") then return (a.e.name or "") < (b.e.name or "") end
        return a.key < b.key
    end)
    return out
end
Cooldowns.List = List

local function Who(ch)
    local color = ch.class and C_ClassColor and C_ClassColor.GetClassColor and C_ClassColor.GetClassColor(ch.class)
    return color and color:WrapTextInColorCode(ch.name or "?") or (ch.name or "?")
end

function Cooldowns.Render()
    if not (frame and frame:IsShown()) then return end
    local list = List()
    offset = math.max(0, math.min(offset, math.max(0, #list - ROWS)))
    for i, row in ipairs(rows) do
        local x = list[offset + i]
        row.x = x
        if x then
            local c = row.cells
            local profit, guess = ProfitOf(x.e)
            c[1]:SetText(Who(x.ch))
            c[2]:SetText(x.e.item and NPP.Look.Item(x.e.item, x.e.name) or NPP.Look.Recipe(x.e.spell, nil, x.e.name))
            c[3]:SetText(x.left <= 0 and (GREEN .. L("ready") .. "|r") or (GREY .. L("in %s"):format(SecondsToTime(x.left)) .. "|r"))
            c[4]:SetText(profit and ((guess and "~" or "") .. NPP.Coins(math.floor(profit + 0.5))) or (GREY .. "-|r"))
            local _, _, period = NPP.RecipeCooldown(x.e.spell)
            c[5]:SetText(profit and period and period > 0 and NPP.Coins(math.floor(profit * 86400 / period)) or (GREY .. "-|r"))
            row:Show()
        else
            row:Hide()
        end
    end
    frame.scroll(#list, ROWS, offset)
    info:SetText((#list == 0 and L("Nothing recorded yet.") .. "\n" or "")
        .. GREY .. L("Each character records its own: open its professions once. Right-click a line to forget it.") .. "|r")
    frame:SetWidth(math.max(480, PAD * 2 + NPP.LayoutColumns(COLS, heads, rows, PAD, -44)))
end

local function Font(parent, size)
    local ns = NPP.ns
    if ns and type(ns.Font) == "function" then return ns.Font(parent, size) end
    return parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
end

local function RowTooltip(self)
    local x = self.x
    if not x then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(x.e.name or "?", 1, 1, 1)
    if x.e.item then
        GameTooltip:AddLine(L("The profit assumes one unit made from one: check it in the game."), 0.8, 0.8, 0.8, true)
    end
    GameTooltip:AddLine(L("Right-click: forget this line"), 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function Build()
    frame = CreateFrame("Frame", "KisMaxCooldowns", UIParent)
    frame:SetSize(580, 62 + ROWS * ROW_H + 60)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("HIGH")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetClampedToScreen(true)
    local ns, T = NPP.ns, NPP.ns and NPP.ns.THEME
    if ns and ns.Solid and T then
        ns.Solid(frame, "BACKGROUND", T.bg, 0.95):SetAllPoints()
        if ns.Border then ns.Border(frame, T.line) end
    else
        local bg = frame:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0, 0, 0, 0.9)
    end
    NPP.Look.Window(frame, 36)
    NPP.Look.Headings(frame, -41, 20, PAD - 4, PAD - 4)
    frame.scroll = NPP.Look.Scroll(frame, -62, ROWS * ROW_H)
    tinsert(UISpecialFrames, "KisMaxCooldowns")
    local title = Font(frame, 15)
    title:SetPoint("TOPLEFT", PAD, -PAD)
    title:SetText(GOLD .. L("Cooldowns") .. "|r")
    local close
    if ns and type(ns.Button) == "function" then
        close = ns.Button(frame, "X", 24, 22, function() frame:Hide() end)
    else
        close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
        close:SetScript("OnClick", function() frame:Hide() end)
    end
    close:SetPoint("TOPRIGHT", -PAD, -PAD + 2)
    NPP.Look.Close(close)
    heads, rows = {}, {}
    for _, c in ipairs(COLS) do
        local h = Font(frame, 12)
        h:SetJustifyH(c.align)
        h:SetText(GOLD .. L(c.title) .. "|r")
        heads[#heads + 1] = h
    end
    for i = 1, ROWS do
        local row = CreateFrame("Button", nil, frame)
        row:SetSize(540, ROW_H)
        row:SetPoint("TOPLEFT", PAD, -62 - (i - 1) * ROW_H)
        row:RegisterForClicks("RightButtonUp")
        NPP.Look.Row(row, i)
        row.cells = {}
        for j, c in ipairs(COLS) do
            local fs = Font(row, 12)
            fs:SetJustifyH(c.align)
            fs:SetWordWrap(false)
            row.cells[j] = fs
        end
        row:SetScript("OnClick", function(self)
            local x = self.x
            local ch = x and All()[x.guid]
            if ch and ch.list then ch.list[x.key] = nil end
            NPP.Safe("cooldowns", Cooldowns.Render)
        end)
        row:SetScript("OnEnter", RowTooltip)
        row:SetScript("OnLeave", GameTooltip_Hide)
        rows[i] = row
    end
    info = Font(frame, 12)
    info:SetPoint("BOTTOMLEFT", PAD, PAD)
    info:SetPoint("RIGHT", -PAD, 0)
    info:SetJustifyH("LEFT")
    info:SetWordWrap(true)
    frame:EnableMouseWheel(true)
    frame:SetScript("OnMouseWheel", function(_, delta)
        offset = math.max(0, offset - delta * 3)
        Cooldowns.Render()
    end)
    local since = 0
    frame:SetScript("OnUpdate", function(_, elapsed)
        since = since + elapsed
        if since < 20 then return end
        since = 0
        NPP.Safe("cooldowns", Cooldowns.Render)
    end)
    frame:Hide()
end

function Cooldowns.Scan()
    ScanRecipes()
    ScanItems()
    Cooldowns.Render()
end

function Cooldowns.Open()
    if not frame then Build() end
    offset = 0
    frame:Show()
    Cooldowns.Scan()
end

function Cooldowns.Toggle()
    if frame and frame:IsShown() then return frame:Hide() end
    Cooldowns.Open()
end

-- What is ready on every character, one chat line at login.
local function Notice()
    if not NPP.Get("cooldownNotice") then return end
    local bits = {}
    for _, x in ipairs(List()) do
        if x.left <= 0 and #bits < 8 then bits[#bits + 1] = Who(x.ch) .. ": " .. (x.e.name or "?") end
    end
    if #bits > 0 then NPP.Print(L("Cooldowns ready: %s."), table.concat(bits, ", ")) end
end

NPP.Module("cooldowns", { "core" }, function()
    local events, waiting = CreateFrame("Frame"), false
    for _, e in ipairs({ "TRADE_SKILL_LIST_UPDATE", "BAG_UPDATE_COOLDOWN" }) do pcall(events.RegisterEvent, events, e) end
    pcall(events.RegisterUnitEvent, events, "UNIT_SPELLCAST_SUCCEEDED", "player")
    events:SetScript("OnEvent", function()
        if waiting then return end
        waiting = true
        -- a moment later (the cooldown is there after the cast), and not over and over while crafting a batch
        C_Timer.After(NPP.Crafting and NPP.Crafting() and 6 or 2, function()
            waiting = false
            NPP.Safe("cooldowns scan", Cooldowns.Scan)
        end)
    end)
    C_Timer.After(8, function()
        NPP.Safe("cooldowns scan", Cooldowns.Scan)
        NPP.Safe("cooldowns notice", Notice)
    end)
end)
