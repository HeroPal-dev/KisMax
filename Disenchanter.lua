-- Disenchanter.lua: "disenchant the next item" on one key or one macro, for the items that are worth more
-- disenchanted than sold. A secure button (KisMaxDisenchant) holds the next item's bag and slot and casts Disenchant
-- on it when pressed: the game allows one disenchant per press, so every item still takes a press of yours, nothing
-- runs by itself. A key for it: Key Bindings > KisMax, or the macro this window makes (/click KisMaxDisenchant).
-- Which items (KisMax.Next): gear Disenchant takes, your Enchanting is high enough for, not in an equipment set,
-- not kept in Naowh's Disenchant window (right-click there), not refused by the game since the last reload, and -
-- with "only when worth it" on - whose materials bring more than the item itself would: a merchant, or the
-- auction house when it can be sold there. Items whose worth is not known are left alone in that mode.
local _, NPP = ...
local L = NPP.L

local DE = {}
NPP.Disenchanter = DE

local SPELL = 13262
local NAME = "KisMaxDisenchant"
local MACRO_NAME = "KM disenchant"
local MACRO_ICON = "INV_Enchant_Disenchant"
-- a click on release, as the button acts (and as Naowh's Disenchant All does)
local MACRO_BODY = "/click " .. NAME .. " LeftButton"
local AH_KEEP = 0.95
local GREEN, GREY, GOLD, RED = "|cff4dd17a", "|cff999999", "|cffffd100", "|cffff5555"

local button, panel
local armed           -- the item the button points at: { bag, slot, itemID, link, value, sale }
local refused = {}    -- [bag*1000+slot .. link] = true: the game said no, until the next reload
local busy = false    -- a cast was started and has not ended yet
local pending = false -- something changed in combat: arm again after it

local function LastBag() return NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4 end

local function Known()
    return C_SpellBook and C_SpellBook.IsSpellKnown and C_SpellBook.IsSpellKnown(SPELL) or IsSpellKnown and IsSpellKnown(SPELL)
end

local function Key(bag, slot, link) return (bag * 1000 + slot) .. (link or "") end

-- Naowh's keep marks (Disenchant window, right-click), when that part of Naowh is there.
local function KeptByNaowh(bag, slot, info)
    local D = NPP.P and NPP.P.Disenchant
    if not (D and D.Kept) then return false end
    local guid
    if C_Item.GetItemGUID and ItemLocation then
        local loc = ItemLocation:CreateFromBagAndSlot(bag, slot)
        guid = loc and loc:IsValid() and C_Item.GetItemGUID(loc) or nil
    end
    local ok, kept = pcall(D.Kept, { itemID = info.itemID, guid = guid })
    return ok and kept or false
end

-- What the item would bring instead: a merchant at once, or the auction house when it can go there.
local function Sale(info)
    local PS = NPP.PriceSource
    local vendor = PS.VendorSell(info.itemID) or 0
    local ah = not info.isBound and PS.AH(info.itemID) or nil
    return math.max(vendor * (info.stackCount or 1), ah and math.floor(ah * AH_KEEP) or 0), ah ~= nil
end

-- Every item to disenchant now, the best first: { bag, slot, itemID, link, value, sale }
function DE.List()
    local out = {}
    if not (NPP.DE and Known()) then return out end
    local skill, worth = NPP.DE.Skill(), NPP.Get("deOnlyWorth")
    for bag = 0, LastBag() do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and info.itemID and not info.isLocked then
                local de = NPP.DE.Info(info.itemID)
                local inSet = C_Container.GetContainerItemEquipmentSetInfo and C_Container.GetContainerItemEquipmentSetInfo(bag, slot)
                if de and (de.skill or 1) <= skill and not inSet and not refused[Key(bag, slot, info.hyperlink)]
                    and not KeptByNaowh(bag, slot, info) then
                    local sale = Sale(info)
                    local value = de.value
                    if not worth or (value and value > sale) then
                        out[#out + 1] = { bag = bag, slot = slot, itemID = info.itemID, link = info.hyperlink,
                            value = value, sale = sale }
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b)
        local ga, gb = (a.value or 0) - a.sale, (b.value or 0) - b.sale
        if ga ~= gb then return ga > gb end
        if a.bag ~= b.bag then return a.bag < b.bag end
        return a.slot < b.slot
    end)
    return out
end

-- Points the button at the next item. Only out of combat: secure attributes cannot change in it.
local function Arm()
    if not button then return end
    if InCombatLockdown() then
        pending = true
        return
    end
    pending = false
    armed = not busy and DE.List()[1] or nil
    button:SetAttribute("type", armed and "macro" or nil)
    button:SetAttribute("macrotext", armed and ("/stopspelltarget\n/cast " .. (C_Spell.GetSpellName(SPELL) or "Disenchant")) or nil)
    button:SetAttribute("target-bag", armed and armed.bag or nil)
    button:SetAttribute("target-slot", armed and armed.slot or nil)
    if DE.Render then DE.Render() end
end
DE.Arm = Arm

local function Soon()
    C_Timer.After(0.2, function() NPP.Safe("disenchanter", Arm) end)
end

---------------------------------------------------------------------------------------------------
-- The macro
---------------------------------------------------------------------------------------------------

-- Makes (or updates) the account macro that presses the button; you put it on a bar yourself.
function DE.MakeMacro()
    if InCombatLockdown() then return NPP.Print(L("Not in combat.")) end
    if not (CreateMacro and GetMacroIndexByName) then return NPP.Print(L("The game does not let addons make macros here.")) end
    local index = GetMacroIndexByName(MACRO_NAME)
    local ok, err
    if index and index > 0 then
        ok, err = pcall(EditMacro, index, MACRO_NAME, MACRO_ICON, MACRO_BODY)
    else
        ok, err = pcall(CreateMacro, MACRO_NAME, MACRO_ICON, MACRO_BODY, nil)
    end
    if not ok then return NPP.Print(L("The macro could not be made (%s). Make it yourself: %s"), tostring(err), MACRO_BODY:gsub("\n", " | ")) end
    NPP.Print(L("Macro \"%s\" is ready: open /macro, General tab, and drag it to a bar. Each press disenchants the next item."), MACRO_NAME)
end

---------------------------------------------------------------------------------------------------
-- Window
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

local function BindingText()
    local key = GetBindingKey and GetBindingKey("CLICK " .. NAME .. ":LeftButton")
    return key and GetBindingText and GetBindingText(key, "KEY_") or key
end

function DE.Render()
    if not (panel and panel:IsShown()) then return end
    local list = DE.List()
    local x = armed
    panel.next:SetText(x and (NPP.Look.Item(x.itemID, nil, 20)) or (GREY .. L("Nothing to disenchant.") .. "|r"))
    if x then
        local gain = (x.value or 0) - x.sale
        panel.worth:SetText(L("Materials ~%s, sold %s"):format(x.value and NPP.Coins(x.value) or "?", NPP.Coins(x.sale))
            .. "  " .. (gain >= 0 and GREEN or RED) .. (gain >= 0 and "+" or "") .. NPP.Coins(gain) .. "|r")
    else
        panel.worth:SetText("")
    end
    local total = 0
    for _, y in ipairs(list) do total = total + (y.value or 0) end
    local key = BindingText()
    local lines = {
        L("In the queue: %d, materials ~%s."):format(#list, NPP.Coins(total)),
        key and (GREEN .. L("Key: %s - every press disenchants the next one."):format(key) .. "|r")
            or (GREY .. L("No key yet: Key Bindings > KisMax, or the macro below.") .. "|r"),
    }
    if not Known() then lines[#lines + 1] = RED .. L("You do not know Disenchant.") .. "|r" end
    if InCombatLockdown() then lines[#lines + 1] = RED .. L("In combat it waits until the fight ends.") .. "|r" end
    panel.info:SetText(table.concat(lines, "\n"))
    NPP.SetButtonText(panel.worthBtn, L("Only when worth it") .. ": " .. (NPP.Get("deOnlyWorth") and (GREEN .. L("yes") .. "|r") or (GOLD .. L("no") .. "|r")))
    NPP.FitButton(panel.worthBtn, 150)
    if busy then NPP.SetButtonText(button, L("Disenchanting...")) else NPP.SetButtonText(button, L("Disenchant next")) end
    button:SetAlpha(x and 1 or 0.45)
end

local function Build()
    panel = CreateFrame("Frame", "KisMaxDisenchanter", UIParent)
    panel:SetSize(380, 232)
    panel:SetPoint("CENTER", 0, 120)
    panel:SetFrameStrata("HIGH")
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
    panel:SetClampedToScreen(true)
    local ns, T = NPP.ns, NPP.ns and NPP.ns.THEME
    if ns and ns.Solid and T then
        ns.Solid(panel, "BACKGROUND", T.bg, 0.96):SetAllPoints()
        if ns.Border then ns.Border(panel, T.line) end
    end
    NPP.Look.Window(panel, 34)
    tinsert(UISpecialFrames, "KisMaxDisenchanter")
    local title = Font(panel, 15)
    title:SetPoint("TOPLEFT", 10, -9)
    title:SetText(GOLD .. L("Disenchanting") .. "|r")
    local close = Button(panel, "X", 24, 22, function() panel:Hide() end)
    close:SetPoint("TOPRIGHT", -10, -6)
    NPP.Look.Close(close)
    panel.next = Font(panel, 14)
    panel.next:SetPoint("TOPLEFT", 12, -48)
    panel.next:SetPoint("RIGHT", -12, 0)
    panel.next:SetJustifyH("LEFT")
    panel.next:SetWordWrap(false)
    panel.worth = Font(panel, 12)
    panel.worth:SetPoint("TOPLEFT", 12, -72)
    panel.worth:SetPoint("RIGHT", -12, 0)
    panel.worth:SetJustifyH("LEFT")
    panel.info = Font(panel, 12)
    panel.info:SetPoint("TOPLEFT", 12, -96)
    panel.info:SetPoint("RIGHT", -12, 0)
    panel.info:SetJustifyH("LEFT")
    panel.info:SetWordWrap(true)
    -- the secure button goes into the window: pressing it there or by its key or macro is the same
    button:SetParent(panel)
    button:ClearAllPoints()
    button:SetPoint("BOTTOMLEFT", 10, 10)
    button:SetPoint("BOTTOMRIGHT", -10, 10)
    button:SetHeight(32)
    button:Show()
    panel.worthBtn = Button(panel, "", 170, 22, function()
        NPP.Set("deOnlyWorth", not NPP.Get("deOnlyWorth"), true)
        Arm()
    end)
    panel.worthBtn:SetPoint("BOTTOMLEFT", 10, 50)
    local macro = Button(panel, L("Make the macro"), 150, 22, function() NPP.Safe("disenchant macro", DE.MakeMacro) end)
    macro:SetPoint("BOTTOMRIGHT", -10, 50)
    NPP.FitButton(macro, 120)
    panel:Hide()
end

function DE.Open()
    if InCombatLockdown() then return NPP.Print(L("Not in combat.")) end
    if not panel then Build() end
    panel:Show()
    Arm()
end

function DE.Toggle()
    if panel and panel:IsShown() then return panel:Hide() end
    DE.Open()
end

local function Tooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    if armed and armed.link then
        GameTooltip:AddLine(L("Disenchants %s"):format(armed.link), 1, 1, 1)
    else
        GameTooltip:AddLine(L("Nothing to disenchant."), 1, 1, 1)
    end
    GameTooltip:AddLine(L("One item per press: the game needs a press for every disenchant."), 0.7, 0.7, 0.7, true)
    GameTooltip:Show()
end

local function MakeButton()
    local ns = NPP.ns
    if ns and type(ns.Button) == "function" then
        button = ns.Button(UIParent, L("Disenchant next"), 200, 32, nil, "SecureActionButtonTemplate", NAME)
    else
        button = CreateFrame("Button", NAME, UIParent, "SecureActionButtonTemplate,UIPanelButtonTemplate")
        button:SetSize(200, 32)
    end
    -- one press = one item: it acts on release only, whatever the game's key setting is (as Naowh's button does)
    button:RegisterForClicks("LeftButtonUp", "LeftButtonDown")
    button:SetAttribute("useOnKeyDown", false)
    button:SetScript("PostClick", function(_, _, down)
        if down then return end
        if armed and not InCombatLockdown() then
            busy = true
            -- the next press must not hit the same item while it is being disenchanted
            button:SetAttribute("type", nil)
            C_Timer.After(6, function()
                if busy then
                    busy = false
                    NPP.Safe("disenchanter", Arm)
                end
            end)
        end
        if DE.Render then NPP.Safe("disenchanter", DE.Render) end
    end)
    button:HookScript("OnEnter", Tooltip)
    button:HookScript("OnLeave", GameTooltip_Hide)
    button:Hide()
end

NPP.Module("disenchanter", { "core" }, function()
    if not (CreateFrame and ItemLocation) then return end
    MakeButton()
    _G.BINDING_HEADER_KISMAX = "KisMax"
    _G["BINDING_NAME_CLICK " .. NAME .. ":LeftButton"] = L("Disenchant the next item")
    local events = CreateFrame("Frame")
    for _, e in ipairs({ "BAG_UPDATE_DELAYED", "PLAYER_REGEN_ENABLED", "SKILL_LINES_CHANGED", "UI_ERROR_MESSAGE",
        "UPDATE_BINDINGS", "EQUIPMENT_SETS_CHANGED" }) do
        pcall(events.RegisterEvent, events, e)
    end
    for _, e in ipairs({ "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_STOP" }) do
        pcall(events.RegisterUnitEvent, events, e, "player")
    end
    events:SetScript("OnEvent", function(_, event, a, b, c)
        if event == "UI_ERROR_MESSAGE" then
            -- the game would not disenchant this one: leave it out until the next reload
            if armed and (b == _G.SPELL_FAILED_CANT_BE_DISENCHANTED or b == _G.SPELL_FAILED_CANT_BE_DISENCHANTED_SKILL) then
                refused[Key(armed.bag, armed.slot, armed.link)] = true
                busy = false
                Soon()
            end
            return
        end
        if event:find("^UNIT_SPELLCAST") then
            if c ~= SPELL then return end
            if event ~= "UNIT_SPELLCAST_SUCCEEDED" then busy = false end
        end
        if event == "PLAYER_REGEN_ENABLED" and not pending then return end
        if event == "UNIT_SPELLCAST_SUCCEEDED" then return end -- the bags change next, and arm it again
        if event == "BAG_UPDATE_DELAYED" then busy = false end
        Soon()
    end)
    C_Timer.After(3, function() NPP.Safe("disenchanter", Arm) end)
end)
