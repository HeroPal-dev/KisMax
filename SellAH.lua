-- SellAH.lua: "Sell" panel at the auction house. Everything in the bags that stacks on the auction house (cloth, ore,
-- herbs, meat, leather, dusts, potions...) in one list with today's price; ticked lines are posted one per click of the
-- big button. Prices come from a fresh search of each item (Live.lua), at the cheapest lot that is not yours (or a bit
-- under it), past a handful of lots far under the rest.
-- Posting needs your click: C_AuctionHouse.PostCommodity runs straight in the button's OnClick, one lot per click, and
-- the button stays shown until then (the game refuses it otherwise). Nothing is hooked and nothing posts by itself.
-- Never posted by the big button: what a merchant pays more for, prices older than PRICE_AGE, prices under half of
-- TSM's market value, items nobody sells (no price) - unless you type the price yourself.
-- Your own recipes' reagents start unticked, so that they are not sold by accident; a tick is remembered per item.
local _, NPP = ...
local L = NPP.L

local Sell = {}
NPP.SellAH = Sell

local ROWS, ROW_H, WIDTH, PAD = 14, 22, 520, 10
local PRICE_AGE = 600        -- seconds a price is good for
local POST_TIMEOUT = 10
local AH_KEEP = 0.95
local OUTLIER_SHARE, OUTLIER_QTY = 0.7, 0.1
local CHEAP_SHARE = 0.5
local GREEN, RED, GREY, GOLD = "|cff4dd17a", "|cffff5555", "|cff999999", "|cffffd100"
local BOX_ON = "|TInterface\\Buttons\\UI-CheckBox-Check:16:16:0:0|t"
local BOX_OFF = "|TInterface\\Buttons\\UI-CheckBox-Up:16:16:0:0|t"

local panel, rows, toggle, priceBox
local list = {}            -- what the bags hold: { itemID, count, class, price, state, each, total, ... }
local typed = {}           -- [itemID] = price typed this visit
local offset = 0
local waiting              -- the post the game has not answered: { itemID, qty, price, gen }
local confirming           -- the post the game asks to confirm: { loc, duration, qty, price, itemID }
local gen = 0
local postedTotal, postedLots = 0, 0
local message              -- last thing to say on the status line
local searching = false

local CLASS = Enum and Enum.ItemClass or {}
local TRADE = { [CLASS.Tradegoods or 7] = true, [CLASS.Reagent or 5] = true, [CLASS.Gem or 3] = true }
local CONSUMABLE = CLASS.Consumable or 0

---------------------------------------------------------------------------------------------------
-- Prices
---------------------------------------------------------------------------------------------------

local function Step()
    if C_AuctionHouse.SupportsCopperValues and not C_AuctionHouse.SupportsCopperValues() then return 100 end
    return 1
end

local function Round(price)
    local step = Step()
    return math.max(step, math.floor(price / step) * step)
end

-- The price to meet: the cheapest lot, or the next one up when the cheaper ones are few and far under the rest.
local function Going(ladder)
    local lv, total = {}, 0
    for i = 1, #ladder.levels, 2 do
        lv[#lv + 1] = { ladder.levels[i], ladder.levels[i + 1] }
        total = total + ladder.levels[i + 1]
    end
    table.sort(lv, function(a, b) return a[1] < b[1] end)
    if not lv[1] then return end
    local allowed = math.max(1, math.floor(total * OUTLIER_QTY))
    local going, cheaper = lv[1][1], 0
    for i = 1, #lv - 1 do
        cheaper = cheaper + lv[i][2]
        if cheaper > allowed then break end
        if lv[i][1] < lv[i + 1][1] * OUTLIER_SHARE then going = lv[i + 1][1] end
    end
    return going
end

-- price, state: "ok", "vendor" (a merchant pays more), "cheap" (far under TSM's market), "old", "none"
local function PriceOf(itemID)
    local vendor = NPP.PriceSource.VendorSell(itemID) or 0
    local hand = typed[itemID]
    if hand then return hand, (hand * AH_KEEP <= vendor) and "vendor" or "ok", "hand" end
    local ladder = NPP.Scan.Ladder(itemID)
    local going = ladder and Going(ladder)
    if not going then return nil, "none" end
    local price = going
    if ladder.source == "live" then -- a scan's lots include your own: those are met, never undercut
        local cut = NPP.Get("sellUndercut")
        if cut == "step" then
            price = going - Step()
        elseif type(cut) == "number" then
            price = going - math.max(Step(), math.floor(going * cut / 100))
        end
    end
    price = Round(price)
    if price * AH_KEEP <= vendor then return price, "vendor" end
    if time() - (ladder.time or 0) > PRICE_AGE then return price, "old" end
    local PS = NPP.PriceSource
    local usual = PS.TSMValue and (PS.TSMValue("DBMarket", itemID) or PS.TSMValue("DBHistorical", itemID))
    if usual and price < usual * CHEAP_SHARE then return price, "cheap" end
    return price, "ok"
end

-- "1g 20s 5c", "1з 20с 5м", "1,5" (a bare number is gold) -> copper
local LETTERS = { { "З", "g" }, { "з", "g" }, { "Г", "g" }, { "г", "g" }, { "С", "s" }, { "с", "s" }, { "М", "c" }, { "м", "c" } }
local function ParsePrice(text)
    text = (text or ""):gsub(",", ".")
    for _, p in ipairs(LETTERS) do text = text:gsub(p[1], p[2]) end
    text = text:lower()
    local bare = tonumber((text:gsub("%s", "")))
    if bare then return math.floor(bare * 10000 + 0.5) end
    local copper, any = 0, false
    for n, unit in text:gmatch("(%d+%.?%d*)%s*([gsc])") do
        copper = copper + tonumber(n) * (unit == "g" and 10000 or unit == "s" and 100 or 1)
        any = true
    end
    return any and math.floor(copper + 0.5) or nil
end

local function PriceText(copper)
    return ("%dg %ds %dc"):format(math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100)
end

---------------------------------------------------------------------------------------------------
-- Bags
---------------------------------------------------------------------------------------------------

local function LastBag() return NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4 end

local function Picks()
    if type(NPP.db.sellPick) ~= "table" then NPP.db.sellPick = {} end
    return NPP.db.sellPick
end

local function Ticked(itemID)
    local pick = Picks()[itemID]
    if pick ~= nil then return pick end
    return not (NPP.Ledger and NPP.Ledger.IsReagent and NPP.Ledger.IsReagent(itemID))
end

local function Shown(classID)
    if TRADE[classID] then return NPP.Get("sellTrade") end
    if classID == CONSUMABLE then return NPP.Get("sellConsumables") end
    return NPP.Get("sellOther")
end

local RANK = { ok = 1, old = 2, cheap = 3, none = 4, vendor = 5 }

local function Read()
    wipe(list)
    local byID = {}
    local commodity = Enum.ItemCommodityStatus and Enum.ItemCommodityStatus.Commodity
    for bag = 0, LastBag() do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID and not info.isBound then
                local x = byID[info.itemID]
                if x then
                    x.count = x.count + (info.stackCount or 1)
                elseif x == nil then
                    local loc = ItemLocation:CreateFromBagAndSlot(bag, slot)
                    local classID = select(6, C_Item.GetItemInfoInstant(info.itemID))
                    if Enum.ItemCommodityStatus and C_AuctionHouse.GetItemCommodityStatus(loc) == Enum.ItemCommodityStatus.Unknown
                        and C_Item.RequestLoadItemData then
                        C_Item.RequestLoadItemData(loc) -- the bags are read again when it comes
                    end
                    if loc:IsValid() and C_AuctionHouse.IsSellItemValid(loc, false)
                        and C_AuctionHouse.GetItemCommodityStatus(loc) == commodity and Shown(classID) then
                        x = { itemID = info.itemID, count = info.stackCount or 1 }
                        list[#list + 1] = x
                        byID[info.itemID] = x
                    else
                        byID[info.itemID] = false
                    end
                end
            end
        end
    end
    for _, x in ipairs(list) do
        x.price, x.state, x.by = PriceOf(x.itemID)
        x.total = (x.price or 0) * x.count
        x.on = Ticked(x.itemID)
    end
    table.sort(list, function(a, b)
        if a.on ~= b.on then return a.on end
        local ra, rb = RANK[a.state] or 9, RANK[b.state] or 9
        if ra ~= rb then return ra < rb end
        if a.total ~= b.total then return a.total > b.total end
        return a.itemID < b.itemID
    end)
end

-- A slot that holds the item and is not locked by the game.
local function Location(itemID)
    for bag = 0, LastBag() do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID == itemID and not info.isLocked and not info.isBound then
                return ItemLocation:CreateFromBagAndSlot(bag, slot)
            end
        end
    end
end

---------------------------------------------------------------------------------------------------
-- Posting
---------------------------------------------------------------------------------------------------

local function Duration() return tonumber(NPP.Get("sellDuration")) or 2 end

local function Deposit(x)
    if not (x and x.price and C_AuctionHouse.CalculateCommodityDeposit) then return end
    local ok, d = pcall(C_AuctionHouse.CalculateCommodityDeposit, x.itemID, Duration(), x.count)
    return ok and tonumber(d) or nil
end

local function Ready()
    return not waiting and not confirming
        and (not C_AuctionHouse.IsThrottledMessageSystemReady or C_AuctionHouse.IsThrottledMessageSystemReady())
end

local function NextUp()
    for _, x in ipairs(list) do
        if x.on and x.state == "ok" then return x end
    end
end

local function Wait(x, qty, price)
    gen = gen + 1
    waiting = { itemID = x.itemID, qty = qty, price = price, gen = gen }
    local mine = gen
    C_Timer.After(POST_TIMEOUT, function()
        if waiting and waiting.gen == mine then
            waiting = nil
            message = RED .. L("No answer from the auction house: look in your auctions before posting again.") .. "|r"
            NPP.Safe("sell panel", Sell.Render)
        end
    end)
end

-- Blizzard's own sell tab may hold the same item: it is emptied, or it errors on what is no longer there.
local function FreeBlizzard(itemID)
    local ah = _G.AuctionHouseFrame
    local f = ah and ah.CommoditiesSellFrame
    local held = f and f.GetItem and f:GetItem()
    if held and held.IsValid and held:IsValid() and C_Item.GetItemID(held) == itemID and ah.ClearPostItem then
        pcall(ah.ClearPostItem, ah)
    end
end

-- Runs straight from a click. The price and amount posted are the ones on the line.
local function PostNow(x)
    if not Ready() or not (x and x.price and x.price > 0) then return end
    local loc = Location(x.itemID)
    if not (loc and loc:IsValid() and C_AuctionHouse.IsSellItemValid(loc, false)) then
        message = RED .. L("Not in the bags any more.") .. "|r"
        return
    end
    local qty = x.count
    local most = C_AuctionHouse.GetAvailablePostCount and C_AuctionHouse.GetAvailablePostCount(loc)
    if type(most) == "number" and most > 0 then qty = math.min(qty, most) end
    local price, duration = x.price, Duration()
    local asks = C_AuctionHouse.PostCommodity(loc, duration, qty, price)
    message = nil
    if asks then
        confirming = { loc = loc, duration = duration, qty = qty, price = price, itemID = x.itemID }
    else
        Wait(x, qty, price)
    end
    FreeBlizzard(x.itemID)
end

local function ConfirmNow()
    local c = confirming
    if not c then return end
    confirming = nil
    C_AuctionHouse.ConfirmPostCommodity(c.loc, c.duration, c.qty, c.price)
    Wait(c, c.qty, c.price)
end

local function OnBig()
    if confirming then ConfirmNow() else PostNow(NextUp()) end
    Sell.Render()
end

local function Posted()
    local w = waiting
    if not w then return end
    waiting = nil
    postedTotal, postedLots = postedTotal + w.qty * w.price, postedLots + 1
    message = GREEN .. L("Posted: %s x%d at %s"):format(NPP.Profit.ItemName(w.itemID), w.qty, NPP.Coins(w.price)) .. "|r"
end

local function Failed(why)
    if not (waiting or confirming) then return end
    waiting, confirming = nil, nil
    message = RED .. (why or L("The auction house refused the post.")) .. "|r"
end

---------------------------------------------------------------------------------------------------
-- Prices from the auction house
---------------------------------------------------------------------------------------------------

local function Open() return NPP.Live and NPP.Live.Open() end

-- Searches the items whose price is missing or old (all: every item).
function Sell.Refresh(all, tries)
    if not (Open() and panel and panel:IsShown()) then return end
    if NPP.Live.Busy() then
        if (tries or 0) < 30 then
            C_Timer.After(1, function() NPP.Safe("sell prices", Sell.Refresh, all, (tries or 0) + 1) end)
        end
        return
    end
    Read()
    local ids = {}
    for _, x in ipairs(list) do
        local ladder = NPP.Scan.Ladder(x.itemID)
        local fresh = ladder and ladder.source == "live" and time() - (ladder.time or 0) < PRICE_AGE / 2
        if all or not fresh then ids[#ids + 1] = x.itemID end
    end
    if #ids > 0 then
        searching = true
        NPP.Live.Refresh(ids, {}, { quiet = true, onDone = function()
            searching = false
            Sell.Render()
        end })
    end
    Sell.Render()
end

---------------------------------------------------------------------------------------------------
-- Panel
---------------------------------------------------------------------------------------------------

local function Font(parent, size)
    local ns = NPP.ns
    if ns and type(ns.Font) == "function" then return ns.Font(parent, size) end
    return parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
end

local function Button(parent, text, w, h, onClick)
    local ns = NPP.ns
    if ns and type(ns.Button) == "function" then return ns.Button(parent, text, w, h, onClick) end
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w, h)
    b:SetText(text)
    b:SetScript("OnClick", function() onClick() end)
    return b
end

local function SetLabel(b, text) NPP.SetButtonText(b, text) end

local function SetOn(b, on)
    if on then b:Enable() else b:Disable() end
    b:SetAlpha(on and 1 or 0.45)
end

local STATE = {
    vendor = "a merchant pays more", cheap = "far under the usual price", old = "price too old", none = "nobody sells it",
}

local function Tip(b, title, text)
    b:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(title, 1, 1, 1)
        GameTooltip:AddLine(text, 0.8, 0.8, 0.8, true)
        GameTooltip:Show()
    end)
    b:HookScript("OnLeave", GameTooltip_Hide)
end

local function RowTooltip(self)
    local x = self.x
    if not x then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(x.itemID)
    GameTooltip:AddLine(" ")
    if x.state ~= "ok" then GameTooltip:AddLine(L(STATE[x.state] or x.state), 1, 0.5, 0.3, true) end
    if x.price then
        local deposit = Deposit(x)
        if deposit then GameTooltip:AddDoubleLine(L("Deposit"), NPP.Coins(deposit), 1, 1, 1, 1, 1, 1) end
        GameTooltip:AddDoubleLine(L("You get, after the cut"), NPP.Coins(math.floor(x.total * AH_KEEP)), 1, 1, 1, 1, 1, 1)
    end
    GameTooltip:AddLine(L("Click: tick or untick. Right-click: type a price."), 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function EditPrice(row)
    local x = row.x
    if not x then return end
    priceBox.itemID = x.itemID
    priceBox:ClearAllPoints()
    priceBox:SetPoint("RIGHT", row.total, "RIGHT", 0, 0)
    priceBox:SetText(x.price and PriceText(x.price) or "")
    priceBox:Show()
    priceBox:SetFocus()
end

local function Place()
    panel:ClearAllPoints()
    local pos, shop = NPP.db and NPP.db.sellPos, _G.KisMaxShop
    if type(pos) == "table" and pos[1] then
        panel:SetPoint(pos[1], UIParent, pos[1], pos[2] or 0, pos[3] or 0)
    elseif shop and shop:IsShown() then
        panel:SetPoint("TOPLEFT", shop, "BOTTOMLEFT", 0, -10)
    elseif _G.AuctionHouseFrame then
        panel:SetPoint("TOPLEFT", _G.AuctionHouseFrame, "TOPRIGHT", 8, 0)
    else
        panel:SetPoint("CENTER")
    end
end

local DURATIONS = { 1, 2, 3 }
local CUTS = { "match", "step", 1, 5 }

local function Cycle(key, values)
    local now, nextOne = NPP.Get(key), values[1]
    for i, v in ipairs(values) do
        if v == now then nextOne = values[i % #values + 1] end
    end
    NPP.Set(key, nextOne, true)
    Sell.Render()
end

local function Flip(key)
    NPP.Set(key, not NPP.Get(key), true)
    offset = 0
    Sell.Render()
    Sell.Refresh(false)
end

local function Build()
    panel = CreateFrame("Frame", "KisMaxSell", UIParent)
    panel:SetSize(WIDTH, 62 + ROWS * ROW_H + 118)
    panel:SetFrameStrata("HIGH")
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetClampedToScreen(true)
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, _, x, y = self:GetPoint(1)
        if NPP.db then NPP.db.sellPos = { point, x, y } end
    end)
    local ns, T = NPP.ns, NPP.ns and NPP.ns.THEME
    if ns and ns.Solid and T then
        ns.Solid(panel, "BACKGROUND", T.bg, 0.96):SetAllPoints()
        if ns.Border then ns.Border(panel, T.line) end
    else
        local bg = panel:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0, 0, 0, 0.9)
    end
    NPP.Look.Window(panel, 34)
    NPP.Look.Headings(panel, -39, 20, PAD - 4, PAD - 4)
    local title = Font(panel, 15)
    title:SetPoint("TOPLEFT", PAD, -PAD + 1)
    title:SetText(GOLD .. L("Sell from your bags") .. "|r")
    local close = Button(panel, "X", 24, 22, function() panel:Hide() end)
    close:SetPoint("TOPRIGHT", -PAD, -PAD + 4)
    NPP.Look.Close(close)
    panel.refresh = Button(panel, L("Refresh prices"), 130, 22, function() NPP.Safe("sell prices", Sell.Refresh, true) end)
    panel.refresh:SetPoint("RIGHT", close, "LEFT", -6, 0)

    for _, h in ipairs({ { L("Item"), "LEFT", 4 }, { L("Each"), "RIGHT", -150 }, { L("Total"), "RIGHT", -38 } }) do
        local fs = Font(panel, 12)
        fs:SetPoint(h[2] == "LEFT" and "TOPLEFT" or "TOPRIGHT", (h[2] == "LEFT" and PAD or -PAD) + h[3], -42)
        fs:SetText(GOLD .. h[1] .. "|r")
    end
    rows = {}
    for i = 1, ROWS do
        local row = CreateFrame("Button", nil, panel)
        row:SetSize(WIDTH - PAD * 2, ROW_H)
        row:SetPoint("TOPLEFT", PAD, -62 - (i - 1) * ROW_H)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        NPP.Look.Row(row, i)
        row.post = Button(row, "+", 24, 18, function()
            PostNow(row.x)
            Sell.Render()
        end)
        row.post:SetPoint("RIGHT", 0, 0)
        Tip(row.post, L("Post this one"), L("Posts this line now, ticked or not, at the price shown."))
        row.total = Font(row, 12)
        row.total:SetPoint("RIGHT", -34, 0)
        row.total:SetJustifyH("RIGHT")
        row.each = Font(row, 12)
        row.each:SetPoint("RIGHT", -146, 0)
        row.each:SetJustifyH("RIGHT")
        row.name = Font(row, 12)
        row.name:SetPoint("LEFT", 2, 0)
        row.name:SetPoint("RIGHT", row.each, "LEFT", -8, 0)
        row.name:SetJustifyH("LEFT")
        row.name:SetWordWrap(false)
        row:SetScript("OnClick", function(self, mouse)
            if not self.x then return end
            if mouse == "RightButton" then return NPP.Safe("sell price", EditPrice, self) end
            Picks()[self.x.itemID] = not self.x.on
            NPP.Safe("sell panel", Sell.Render)
        end)
        row:SetScript("OnEnter", function(self) NPP.Safe("sell tooltip", RowTooltip, self) end)
        row:SetScript("OnLeave", GameTooltip_Hide)
        rows[i] = row
    end
    panel.scroll = NPP.Look.Scroll(panel, -62, ROWS * ROW_H)
    panel:EnableMouseWheel(true)
    panel:SetScript("OnMouseWheel", function(_, delta)
        offset = math.max(0, offset - delta * 3)
        NPP.Safe("sell panel", Sell.Render)
    end)

    priceBox = NPP.Look.Edit(panel, 130, 20, function(text)
        local copper = ParsePrice(text)
        if priceBox.itemID then typed[priceBox.itemID] = copper and copper > 0 and Round(copper) or nil end
        Sell.Render()
    end)
    priceBox:SetFrameLevel(panel:GetFrameLevel() + 20)
    priceBox:HookScript("OnEditFocusLost", function(self) self:Hide() end)
    priceBox:Hide()

    local y = 62 + ROWS * ROW_H + 8
    panel.status = Font(panel, 12)
    panel.status:SetPoint("TOPLEFT", PAD, -y)
    panel.status:SetPoint("RIGHT", -PAD, 0)
    panel.status:SetJustifyH("LEFT")
    panel.status:SetWordWrap(false)
    panel.sum = Font(panel, 12)
    panel.sum:SetPoint("TOPLEFT", PAD, -y - 18)
    panel.sum:SetPoint("RIGHT", -PAD, 0)
    panel.sum:SetJustifyH("LEFT")
    panel.sum:SetWordWrap(false)
    panel.trade = Button(panel, "", 100, 20, function() Flip("sellTrade") end)
    panel.trade:SetPoint("TOPLEFT", PAD, -y - 38)
    panel.cons = Button(panel, "", 100, 20, function() Flip("sellConsumables") end)
    panel.cons:SetPoint("LEFT", panel.trade, "RIGHT", 4, 0)
    panel.other = Button(panel, "", 80, 20, function() Flip("sellOther") end)
    panel.other:SetPoint("LEFT", panel.cons, "RIGHT", 4, 0)
    panel.time = Button(panel, "", 80, 20, function() Cycle("sellDuration", DURATIONS) end)
    panel.time:SetPoint("LEFT", panel.other, "RIGHT", 4, 0)
    Tip(panel.time, L("How long it stays up"), L("A longer time costs a larger deposit, lost when it does not sell."))
    panel.cut = Button(panel, "", 100, 20, function() Cycle("sellUndercut", CUTS) end)
    panel.cut:SetPoint("LEFT", panel.time, "RIGHT", 4, 0)
    Tip(panel.cut, L("Price against the cheapest lot"), L("SELL_CUT_HELP"))
    -- called straight from the click, with nothing in between: the game takes a post only there
    panel.big = Button(panel, "", WIDTH - PAD * 2, 34, OnBig)
    panel.big:SetPoint("BOTTOMLEFT", PAD, PAD)
    panel:Hide()
end

local function OnOff(key, label)
    return L(label) .. ": " .. (NPP.Get(key) and (GREEN .. L("yes") .. "|r") or (GREY .. L("no") .. "|r"))
end

local function DurationText()
    local d = Duration()
    return (d == 1 and _G.AUCTION_DURATION_ONE) or (d == 3 and _G.AUCTION_DURATION_THREE) or _G.AUCTION_DURATION_TWO or tostring(d)
end

local function CutText()
    local cut = NPP.Get("sellUndercut")
    if cut == "step" then return L("a copper under") end
    if type(cut) == "number" then return L("%d%% under"):format(cut) end
    return L("as the cheapest")
end

function Sell.Render()
    if not (panel and panel:IsShown()) then return end
    Read()
    offset = math.max(0, math.min(offset, math.max(0, #list - ROWS)))
    local ready = Ready()
    for i, row in ipairs(rows) do
        local x = list[offset + i]
        row.x = x
        if x then
            row.name:SetText((x.on and BOX_ON or BOX_OFF) .. " " .. NPP.Look.Item(x.itemID) .. GREY .. " x" .. x.count .. "|r")
            row.name:SetAlpha(x.on and 1 or 0.6)
            row.each:SetText(x.price and ((x.by == "hand" and (GOLD .. "* |r") or "") .. NPP.Coins(x.price)) or (GREY .. "?|r"))
            local note = x.state ~= "ok" and L(STATE[x.state] or x.state)
            row.total:SetText(note and (((x.state == "vendor" or x.state == "cheap") and RED or GREY) .. note .. "|r")
                or (GREEN .. NPP.Coins(x.total) .. "|r"))
            -- the one-line button: never for "old" and "none", and not under a merchant's price
            SetOn(row.post, ready and x.price ~= nil and (x.state == "ok" or x.state == "cheap"))
            row:Show()
        else
            row:Hide()
        end
    end
    panel.scroll(#list, ROWS, offset)
    local n, sum, deposit = 0, 0, 0
    for _, x in ipairs(list) do
        if x.on and x.state == "ok" then
            n, sum, deposit = n + 1, sum + x.total, deposit + (Deposit(x) or 0)
        end
    end
    panel.sum:SetText(L("To post: %d, for %s, deposit %s."):format(n, NPP.Coins(sum), NPP.Coins(deposit))
        .. (postedLots > 0 and (GREY .. "  " .. L("Posted now: %d, for %s."):format(postedLots, NPP.Coins(postedTotal)) .. "|r") or ""))
    panel.status:SetText(waiting and (GOLD .. L("Posting...") .. "|r")
        or confirming and (GOLD .. L("The game asks to confirm this post: press the button again.") .. "|r")
        or message or (searching and (GREY .. L("Looking at prices...") .. "|r"))
        or (#list == 0 and (GREY .. L("Nothing in the bags to sell here.") .. "|r")) or "")
    local up = NextUp()
    if confirming then
        SetLabel(panel.big, L("Confirm: %s x%d"):format(NPP.Profit.ItemName(confirming.itemID), confirming.qty))
    elseif up then
        SetLabel(panel.big, L("Post: %s x%d for %s"):format(NPP.Profit.ItemName(up.itemID), up.count, NPP.Coins(up.total)))
    else
        SetLabel(panel.big, L("Nothing ticked to post"))
    end
    SetOn(panel.big, confirming ~= nil or (ready and up ~= nil))
    SetLabel(panel.trade, OnOff("sellTrade", "Materials"))
    SetLabel(panel.cons, OnOff("sellConsumables", "Consumables"))
    SetLabel(panel.other, OnOff("sellOther", "Other"))
    SetLabel(panel.time, DurationText())
    SetLabel(panel.cut, CutText())
    local w = PAD * 2 + 16
    for _, k in ipairs({ "trade", "cons", "other", "time", "cut" }) do
        NPP.FitButton(panel[k], 60)
        w = w + panel[k]:GetWidth()
    end
    panel:SetWidth(math.max(WIDTH, w))
    for _, row in ipairs(rows) do row:SetWidth(panel:GetWidth() - PAD * 2) end
    panel.big:SetWidth(panel:GetWidth() - PAD * 2)
    NPP.FitButton(panel.refresh, 110)
end

function Sell.Open()
    if not Open() then return NPP.Print(L("Open the auction house first.")) end
    if not panel then Build() end
    offset = 0
    Place()
    panel:Show()
    Sell.Refresh(false)
    Sell.Render()
end

function Sell.Toggle()
    if panel and panel:IsShown() then return panel:Hide() end
    Sell.Open()
end

local function ToggleButton()
    local ah = _G.AuctionHouseFrame
    if toggle or not ah then return end
    toggle = Button(ah, L("KM: sell"), 100, 22, function() NPP.Safe("sell panel", Sell.Toggle) end)
    toggle:SetPoint("BOTTOMRIGHT", ah, "TOPRIGHT", -4, 2)
    NPP.FitButton(toggle, 90)
end

local redraw = false
local function Soon()
    if redraw then return end
    redraw = true
    C_Timer.After(0.25, function()
        redraw = false
        NPP.Safe("sell panel", Sell.Render)
    end)
end

NPP.Module("sellah", { "core", "live" }, function()
    if not (C_AuctionHouse and C_AuctionHouse.PostCommodity and C_AuctionHouse.IsSellItemValid
        and C_AuctionHouse.GetItemCommodityStatus and ItemLocation) then
        NPP.Debug("sell panel: posting calls are missing")
        return
    end
    local events = CreateFrame("Frame")
    for _, e in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "AUCTION_HOUSE_AUCTION_CREATED",
        "AUCTION_HOUSE_POST_ERROR", "AUCTION_MULTISELL_FAILURE", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY",
        "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", "BAG_UPDATE_DELAYED", "COMMODITY_SEARCH_RESULTS_UPDATED",
        "ITEM_DATA_LOAD_RESULT", "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }) do
        pcall(events.RegisterEvent, events, e)
    end
    events:SetScript("OnEvent", function(_, event, a)
        if event == "AUCTION_HOUSE_SHOW" then
            postedTotal, postedLots, message = 0, 0, nil
            wipe(typed)
            NPP.Safe("sell button", ToggleButton)
            if NPP.Get("sellAuto") then
                C_Timer.After(1, function()
                    if Open() then NPP.Safe("sell panel", Sell.Open) end
                end)
            end
        elseif event == "AUCTION_HOUSE_CLOSED" then
            waiting, confirming, searching = nil, nil, false
            if panel then panel:Hide() end
        elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
            Posted()
            Soon()
        elseif event == "AUCTION_HOUSE_POST_ERROR" or event == "AUCTION_MULTISELL_FAILURE" then
            Failed()
            Soon()
        elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
            if a == "KisMax" and (waiting or confirming) then
                Failed(L("The game did not let KisMax post. Tell me: the panel needs another way."))
                Soon()
            end
        elseif panel and panel:IsShown() then
            Soon()
        end
    end)
end)
