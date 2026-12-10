-- Disenchant.lua: what an item is worth disenchanted, and whether this character can do it.
-- Outcomes (which dust / essence / shard, how many, how often) and the Enchanting skill an item needs come from
-- Naowh's disenchant tables (P.DisenchantValues); the materials are priced with our price source and the 5% AH cut.
-- Used by: the item tooltip line, the "disenchant" sale channel in Profit (when this character's Enchanting is high
-- enough), and the levelling plan (a crafted green can be disenchanted instead of sold).
local _, NPP = ...
local L = NPP.L

local DE = {}
NPP.DE = DE

local ENCHANTING = 333
local AH_CUT = 0.95

local cache = {}       -- [itemID] = { value, outcomes, skill } or false
local enchanting       -- this character's Enchanting skill (0 = none), nil = not read yet

local function Values()
    local P = NPP.P
    return P and type(P.DisenchantValues) == "table" and P.DisenchantValues or nil
end

-- This character's Enchanting skill; 0 without Enchanting.
function DE.Skill()
    if enchanting then return enchanting end
    local skill = 0
    if C_TradeSkillUI and C_TradeSkillUI.GetProfessionInfoBySkillLineID then
        local ok, info = pcall(C_TradeSkillUI.GetProfessionInfoBySkillLineID, ENCHANTING)
        if ok and info and tonumber(info.skillLevel) and info.skillLevel > 0 then skill = info.skillLevel end
    end
    if skill == 0 and GetProfessions then
        for _, index in pairs({ GetProfessions() }) do
            local _, _, rank, _, _, _, line, modifier = GetProfessionInfo(index)
            if line == ENCHANTING then skill = (rank or 0) + (modifier or 0) end
        end
    end
    enchanting = skill
    return skill
end

local priceTable = setmetatable({}, { __index = function(_, id) return NPP.PriceSource.AH(id) end })

-- How many of a result come. Naowh's tables give a range and its value takes the middle.
-- On Forever, Epic gear gives one Nexus Crystal, never two (seen in game, 2026-12): Naowh's and TSM's tables both say
-- 1-2 for item level 61+ (the classic table), so that range is taken as 1.
local EPIC, NEXUS = 4, 20725
local function Fixed(quality, o)
    if quality == EPIC and o.itemID == NEXUS then return 1 end
end

-- smallest and largest count of a result
function DE.Range(quality, o)
    local n = Fixed(quality, o)
    if n then return n, n end
    return o.minimum, o.maximum
end

function DE.Average(quality, o)
    local low, high = DE.Range(quality, o)
    return (low + high) / 2
end

-- Copper the results bring before the cut, or nil when one has no price.
local function Expected(quality, outcomes)
    local total = 0
    for _, o in ipairs(outcomes) do
        local each = priceTable[o.itemID]
        if not each then return end
        total = total + o.chance / 100 * DE.Average(quality, o) * each
    end
    return total
end

-- { value = copper after the AH cut (nil when a material has no price), outcomes, skill = Enchanting needed }
-- or nil when the item cannot be disenchanted (not gear, not green/blue/purple, or item data not loaded yet).
function DE.Info(itemID)
    if not itemID then return end
    local c = cache[itemID]
    if c ~= nil then return c or nil end
    local V = Values()
    if not V then return end
    local _, _, quality, level, _, _, _, _, equip, _, _, classID = C_Item.GetItemInfo(itemID)
    if not quality then
        if C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(itemID) end
        return -- not cached: item data comes later
    end
    if not V.ItemTakes(itemID, classID, quality, equip) then
        cache[itemID] = false
        return
    end
    local outcomes = V.Outcomes(classID, quality, level)
    if not outcomes then
        cache[itemID] = false
        return
    end
    local gross = Expected(quality, outcomes)
    c = { value = gross and math.floor(gross * AH_CUT) or nil, outcomes = outcomes, quality = quality,
        skill = V.RequiredSkill(level, quality) }
    cache[itemID] = c
    return c
end

-- Copper one item brings disenchanted (materials sold on the AH), if this character can disenchant it - or anyone
-- can, with deFriend on (someone you mail the items to disenchants them: their skill is not known, so it is not asked).
function DE.ValueFor(itemID)
    if not NPP.Get("deChannel") then return end
    local info = DE.Info(itemID)
    if not (info and info.value) then return end
    if not NPP.Get("deFriend") and (info.skill or 1) > DE.Skill() then return end
    return info.value
end

function DE.ClearCache()
    wipe(cache)
end

---------------------------------------------------------------------------------------------------
-- Tooltip
---------------------------------------------------------------------------------------------------

-- The chance's colour: green for the usual result, gold for the second, grey for the rare one.
local function ChanceColor(pct)
    if pct >= 50 then return "4dd17a" end
    if pct >= 15 then return "ffd100" end
    return "b3b3b3"
end

local function Percent(pct)
    return (pct == math.floor(pct) and "%d%%" or "%.1f%%"):format(pct)
end

local function OnTooltip(tooltip, data)
    if not NPP.Get("tooltipDE") or tooltip ~= GameTooltip then return end
    local id = data and data.id
    if not id and tooltip.GetItem then
        local _, link = tooltip:GetItem()
        id = link and tonumber(link:match("item:(%d+)"))
    end
    local info = id and DE.Info(id)
    if not info then return end
    local mine = DE.Skill()
    local can = (info.skill or 1) <= mine or NPP.Get("deFriend")
    local value = info.value and ("~" .. NPP.Coins(info.value)) or ("|cff888888" .. L("no price") .. "|r")
    local r, g, b = 0.70, 0.45, 1.00
    if not can then r, g, b = 0.55, 0.55, 0.55 end
    -- one row per result, the likeliest first: icon, name, how many | price of one, chance
    local rows = {}
    for _, o in ipairs(info.outcomes) do rows[#rows + 1] = o end
    table.sort(rows, function(x, y)
        if x.chance ~= y.chance then return x.chance > y.chance end
        return x.itemID < y.itemID
    end)
    tooltip:AddLine(" ")
    tooltip:AddDoubleLine(NPP.Look.Icon("Interface\\Icons\\INV_Enchant_Disenchant", 16) .. L("KM disenchant"), value, r, g, b, 1, 1, 1)
    for _, o in ipairs(rows) do
        local low, high = DE.Range(info.quality, o)
        local qty = low == high and tostring(low) or (low .. "-" .. high)
        local each = NPP.PriceSource.AH(o.itemID)
        local right = "|cff" .. ChanceColor(o.chance) .. Percent(o.chance) .. "|r"
        if each then right = NPP.Coins(each) .. "   " .. right end
        tooltip:AddDoubleLine(NPP.Look.Item(o.itemID, nil, 16) .. " |cffaaaaaax" .. qty .. "|r", right, 0.9, 0.9, 0.9, 1, 1, 1)
    end
    if (info.skill or 1) > mine then
        local line = L("needs Enchanting %d (you: %d)"):format(info.skill or 1, mine)
        if NPP.Get("deFriend") then line = line .. " - " .. L("counted: a friend disenchants") end
        tooltip:AddLine("  " .. line, 0.6, 0.6, 0.6)
    end
end

NPP.Module("disenchant", { "core" }, function()
    if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
            NPP.Safe("disenchant tooltip", OnTooltip, tooltip, data)
        end)
    end
    local events = CreateFrame("Frame")
    for _, e in ipairs({ "SKILL_LINES_CHANGED", "TRADE_SKILL_LIST_UPDATE" }) do
        pcall(events.RegisterEvent, events, e)
    end
    events:SetScript("OnEvent", function() enchanting = nil end)
end)
