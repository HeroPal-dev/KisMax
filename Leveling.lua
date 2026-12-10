-- Leveling.lua: "Levelling plan" - the cheapest way from your skill to a target skill at today's prices.
-- Profession: chosen with the tabs (your professions, or any other one to plan learning it); the profession window
-- need not be open. Learned recipes: the open window's, or those Naowh remembers for this character (profMakes).
-- Past the current cap the plan adds the trainer ranks (Journeyman, Expert, ...) with their price.
-- Recipes: every recipe of that profession in Naowh's recipe data (learned or not). Not learned ones cost their
-- price once: trainer, merchant (your faction) or, if allowed, the recipe item on the AH; recipes you cannot get
-- that way (drops, quests not on the AH) are left out. Colours: orange from the recipe's skill, yellow, grey (data),
-- green halfway. A point: orange = every craft; yellow and green = (grey - skill) / (grey - yellow) of the crafts.
-- Reagents come from one shared supply, as in the buy plans: your bags first, then the auction lots cheapest first
-- (so the price rises as the cheap lots run out), merchants; intermediates you craft yourself when that is cheaper.
-- What a craft brings back is the best allowed way: merchant (money at once), disenchant (if your Enchanting can),
-- auction house (only up to TSM sold per day * demandDays units of each result).
-- Grey comes from the game where it knows it (the open profession's recipes: maxTrivialLevel), else the data;
-- recipes on a cooldown (transmutes and such, Naowh's list) are left out.
-- It keeps the recipe it is on while another is not at least STICKY cheaper per point (fewer switches for a
-- few copper), and after a route it counts it again without each recipe it would buy: a cheaper route wins.
-- Point by point the plan takes the recipe whose next point costs least (an unbought recipe's price is spread over
-- the points it can still give); crafts are taken from the supply as the expected count reaches a whole craft.
local _, NPP = ...
local L = NPP.L

local Leveling = {}
NPP.Leveling = Leveling

local ROWS, ROW_H = 14, 20
local LEARN_ROWS = 8
local COLS = {
    { title = "Skill", w = 75, align = "LEFT" },
    { title = "Recipe", w = 220, align = "LEFT", max = 300 },
    { title = "Crafts", w = 55, align = "RIGHT" },
    { title = "Cost", w = 90, align = "RIGHT" },
    { title = "Back", w = 90, align = "RIGHT" },
    { title = "Result", w = 90, align = "RIGHT" },
}
local PAD = 12
local TOP = 120
local GREEN, RED, GREY, GOLD = "|cff4dd17a", "|cffff5555", "|cff999999", "|cffffd100"
local BOX_ON = "|TInterface\\Buttons\\UI-CheckBox-Check:14:14:0:0|t"
local BOX_OFF = "|TInterface\\Buttons\\UI-CheckBox-Up:14:14:0:0|t"

local frame, rows, heads, info, total, buttons, learnLines
local tabs = {}
local RenderTabs -- defined after the window code, used by Leveling.Render
local result

---------------------------------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------------------------------

local planFaction -- the faction of the character being planned (an alt's), nil = yours
local planAlt      -- the alt being planned ({ name, faction, ... } from Chars()), nil = you

local function MyFaction()
    return (planFaction or UnitFactionGroup("player")) == "Horde" and "H" or "A"
end

-- Your characters' professions, saved by each one when it logs in (account-wide):
-- db.chars[guid] = { name, class, realm, faction, at, profs = { [skill line] = { skill, cap, name } } }
local function Chars()
    if not NPP.db then return {} end
    if type(NPP.db.chars) ~= "table" then NPP.db.chars = {} end
    return NPP.db.chars
end

-- The realm name: GetRealmName() is "" for a moment after logging in on Forever.
local function Realm()
    local ns = NPP.ns
    local ok, name = false, nil
    if ns and type(ns.RealmName) == "function" then ok, name = pcall(ns.RealmName) end
    if ok and type(name) == "string" and name ~= "" then return name end
    return GetRealmName() or ""
end

local function SameRealm(a, b) return a == nil or a == "" or b == "" or a == b end

local function SaveMe()
    local guid = UnitGUID("player")
    if not (guid and GetProfessions) then return end
    local profs = {}
    for _, index in pairs({ GetProfessions() }) do
        local name, _, skill, cap, _, _, line = GetProfessionInfo(index)
        if line then profs[line] = { skill = skill or 0, cap = cap or 0, name = name } end
    end
    local me = Chars()[guid] or {}
    Chars()[guid] = me
    me.name, me.class = UnitName("player"), select(2, UnitClass("player"))
    me.faction, me.at = UnitFactionGroup("player"), time()
    local realm = Realm()
    if realm ~= "" then me.realm = realm end
    -- professions are not known yet just after logging in (and not any more while logging out): keep the last
    if next(profs) then
        me.profs = profs
        local specs = {}
        for spell in pairs(NPP.SpecSpells()) do
            if NPP.KnowsSpec(spell) then specs[spell] = true end
        end
        me.specs = specs
    end
end

-- Has the planned character the specialization a recipe needs? An alt's: as it saved it (not saved yet: no).
local function SpecOK(r)
    if not r.spec then return true end
    if planAlt then return type(planAlt.specs) == "table" and planAlt.specs[r.spec] == true end
    return NPP.KnowsSpec(r.spec)
end

local function RecipeDataOf(line)
    local ns = NPP.ns
    local d = ns and type(ns.RecipeData) == "table" and ns.RecipeData[line]
    return d and type(d.recipes) == "table" and #d.recipes > 0 and d or nil
end

local function ProfNameOf(line, d)
    return d and d.skillSpell and C_Spell.GetSpellName(d.skillSpell) or ("#" .. tostring(line))
end

-- A character's skill estimated from the recipes Naowh remembers it learned: the highest skill one needs, and the
-- trainer rank cap above it.
local function Estimate(guid, line, d)
    local ns = NPP.ns
    local all = ns and type(ns.AccountSettings) == "function" and ns.AccountSettings().profMakes
    local makes = type(all) == "table" and type(all[guid]) == "table" and all[guid] or {}
    local learned = {}
    for _, m in pairs(makes) do
        if type(m) == "table" and m.prof == line and m.recipe then learned[m.recipe] = true end
    end
    local skill = 1
    for _, r in ipairs(d.recipes) do
        if r.spell and learned[r.spell] and (r.skill or 0) > skill then skill = r.skill end
    end
    local cap = 75
    for _, rk in ipairs(d.ranks or {}) do
        if (rk.cap or 0) >= skill and (cap < skill or rk.cap < cap) then cap = rk.cap end
    end
    return skill, math.max(cap, skill)
end

-- Other characters of yours on this realm with a profession that has recipes:
-- { { guid, char = { name, class, faction }, id, name, skill, cap, estimated } }
-- Saved by KisMax when that character logged in; otherwise from Naowh's alt links (profession known, skill estimated).
local function AltProfessions()
    local list, have, me, realm = {}, {}, UnitGUID("player"), Realm()
    for guid, ch in pairs(Chars()) do
        if guid ~= me and type(ch) == "table" and SameRealm(ch.realm, realm) and type(ch.profs) == "table" then
            for line, p in pairs(ch.profs) do
                if RecipeDataOf(line) then
                    have[guid .. ":" .. line] = true
                    list[#list + 1] = { guid = guid, char = ch, id = line, name = p.name, skill = p.skill, cap = p.cap }
                end
            end
        end
    end
    local ns = NPP.ns
    local links = ns and type(ns.AccountSettings) == "function" and ns.AccountSettings().profLinks
    for guid, alt in pairs(type(links) == "table" and links or {}) do
        if guid ~= me and type(alt) == "table" and SameRealm(alt.realm, realm) and type(alt.links) == "table" then
            for line, saved in pairs(alt.links) do
                local d = RecipeDataOf(line)
                if d and not have[guid .. ":" .. line] then
                    local skill, cap = Estimate(guid, line, d)
                    have[guid .. ":" .. line] = true
                    list[#list + 1] = { guid = guid, char = { name = alt.name, class = alt.class, faction = alt.faction },
                        id = line, name = type(saved) == "table" and saved.name or nil, skill = skill, cap = cap, estimated = true }
                end
            end
        end
    end
    -- and the professions of Naowh's memory of learned recipes (profMakes), for characters KisMax knows by name
    local makes = ns and type(ns.AccountSettings) == "function" and ns.AccountSettings().profMakes
    for guid, m in pairs(type(makes) == "table" and makes or {}) do
        local ch = Chars()[guid]
        if guid ~= me and type(ch) == "table" and ch.name and SameRealm(ch.realm, realm) and type(m) == "table" then
            local lines = {}
            for _, x in pairs(m) do
                if type(x) == "table" and x.prof then lines[x.prof] = true end
            end
            for line in pairs(lines) do
                local d = RecipeDataOf(line)
                if d and not have[guid .. ":" .. line] then
                    have[guid .. ":" .. line] = true
                    local skill, cap = Estimate(guid, line, d)
                    list[#list + 1] = { guid = guid, char = ch, id = line, name = ProfNameOf(line, d), skill = skill, cap = cap,
                        estimated = true }
                end
            end
        end
    end
    table.sort(list, function(a, b)
        if a.char.name ~= b.char.name then return (a.char.name or "") < (b.char.name or "") end
        return (a.name or "") < (b.name or "")
    end)
    return list
end

local function Mine(side)
    return type(side) ~= "string" or side:find(MyFaction(), 1, true) ~= nil
end

local function RecipeData()
    local ns = NPP.ns
    return ns and type(ns.RecipeData) == "table" and ns.RecipeData or {}
end

local function ProfName(id)
    local d = RecipeData()[id]
    local name = d and d.skillSpell and C_Spell.GetSpellName(d.skillSpell)
    return name or ("#" .. tostring(id))
end

-- The profession whose window is open now (your own), or nil.
local function OpenProfession()
    local W = NPP.P and NPP.P.State
    if not W or W.linked or not (W.frame and W.frame:IsShown()) then return end
    local ok, base = pcall(C_TradeSkillUI.GetBaseProfessionInfo)
    if not ok or type(base) ~= "table" or not base.professionID or (base.skillLevel or 0) <= 0 then return end
    return base.professionID
end

-- Your professions that have recipes: { { id, name, skill, cap } }
local function MyProfessions()
    local list = {}
    if not GetProfessions then return list end
    for _, index in pairs({ GetProfessions() }) do
        local name, _, skill, cap, _, _, line = GetProfessionInfo(index)
        if line and RecipeData()[line] and type(RecipeData()[line].recipes) == "table" and #RecipeData()[line].recipes > 0 then
            list[#list + 1] = { id = line, name = name or ProfName(line), skill = skill or 0, cap = cap or 0 }
        end
    end
    return list
end

-- Professions you do not have, by name.
local function OtherProfessions()
    local mine, list = {}, {}
    for _, p in ipairs(MyProfessions()) do mine[p.id] = true end
    for id, d in pairs(RecipeData()) do
        if not mine[id] and type(d.recipes) == "table" and #d.recipes > 0 then list[#list + 1] = { id = id, name = ProfName(id) } end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list
end

-- The profession to plan: id, skill, cap, name, known (you have it)
local function Profession()
    local want = NPP.Get("levelProf")
    local altGUID = NPP.Get("levelChar")
    planFaction, planAlt = nil, nil
    if want and altGUID and altGUID ~= UnitGUID("player") then
        for _, a in ipairs(AltProfessions()) do
            if a.guid == altGUID and a.id == want then
                planFaction, planAlt = a.char.faction, a.char
                return want, a.skill or 1, a.cap or 75, a.name or ProfName(want), true, altGUID, a.estimated
            end
        end
    end
    local mine = MyProfessions()
    if not want then want = OpenProfession() or (mine[1] and mine[1].id) end
    if not want then return end
    for _, p in ipairs(mine) do
        if p.id == want then return p.id, p.skill, p.cap, p.name, true end
    end
    if RecipeData()[want] then return want, 1, 75, ProfName(want), false end
end

-- Recipes of a profession you have learned: the open window knows; otherwise what Naowh remembers.
local function LearnedSet(profID)
    local set = {}
    local ok, makes = false, nil
    if planAlt then
        -- Naowh remembers each character's learned recipes (profMakes, by GUID)
        local ns = NPP.ns
        local all = ns and type(ns.AccountSettings) == "function" and ns.AccountSettings().profMakes
        local guid = NPP.Get("levelChar")
        makes = type(all) == "table" and all[guid]
        ok = type(makes) == "table"
    else
        if OpenProfession() == profID then return nil end -- ask the window per recipe
        local S = NPP.P and NPP.P.Shopping
        if S and type(S.Makes) == "function" then ok, makes = pcall(S.Makes) end
    end
    for _, m in pairs(ok and type(makes) == "table" and makes or {}) do
        if type(m) == "table" and m.prof == profID and m.recipe then set[m.recipe] = true end
    end
    return set
end

-- Trainers who teach a rank or a recipe: t = indices into the profession's trainer list (Naowh's data), your
-- faction only; without t, every trainer of the profession.
local function TrainersFor(d, t, price)
    local list = {}
    local all = type(d.trainers) == "table" and d.trainers or {}
    if type(t) == "table" then
        for _, i in ipairs(t) do
            local tr = all[i]
            if tr and Mine(tr[3]) then
                list[#list + 1] = { kind = "trainer", name = tr[2], map = tr[4], x = tr[5], y = tr[6], price = price }
            end
        end
        return list
    end
    for _, tr in ipairs(all) do
        if Mine(tr[3]) then list[#list + 1] = { kind = "trainer", name = tr[2], map = tr[4], x = tr[5], y = tr[6], price = price } end
    end
    return list
end

-- Trainer ranks needed to go from cap to target: { { name, cost, sources } }
local function RankSteps(profID, cap, target)
    local d = RecipeData()[profID]
    local out = {}
    if not (d and type(d.ranks) == "table") then return out end
    local ranks = {}
    for _, r in ipairs(d.ranks) do ranks[#ranks + 1] = r end
    table.sort(ranks, function(a, b) return (a.cap or 0) < (b.cap or 0) end)
    local prev = cap
    for _, rank in ipairs(ranks) do
        if (rank.cap or 0) > cap and prev < target then
            local cost, sources = rank.cost or 0, {}
            if type(rank.vendors) == "table" then
                for _, v in ipairs(rank.vendors) do
                    if Mine(v[3]) and tonumber(v[7]) then
                        sources[#sources + 1] = { kind = "vendor", name = v[2], map = v[4], x = v[5], y = v[6], price = tonumber(v[7]) and math.floor(tonumber(v[7]) * (NPP.Discount and NPP.Discount.Factor() or 1)) }
                        cost = tonumber(v[7])
                    end
                end
            end
            if #sources == 0 then
                if type(rank.teachers) == "table" then
                    for _, tr in ipairs(rank.teachers) do
                        if Mine(tr[3]) then
                            sources[#sources + 1] = { kind = "trainer", name = tr[2], map = tr[4], x = tr[5], y = tr[6], price = cost }
                        end
                    end
                else
                    sources = TrainersFor(d, rank.t, cost)
                end
            end
            out[#out + 1] = { name = rank.name or L("Rank up to %d"):format(rank.cap), learnCost = cost, sources = sources,
                rank = true, quest = rank.quest ~= nil, skill = rank.skill, level = rank.level, rankFrom = prev }
            prev = rank.cap
        end
    end
    return out
end


local function ZoneName(map)
    local mi = map and C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(map)
    return mi and mi.name or ("#" .. tostring(map))
end

-- Where to get a recipe you have not learned: { { kind, name, map, x, y, price } } cheapest first,
-- and the price and kind the plan uses (nil when it cannot be had).
local function Sources(r, profData)
    local list = {}
    local kind = r.source or "unknown"
    if kind == "trainer" or kind == "teacher" then
        for _, src in ipairs(TrainersFor(profData, r.t, r.cost or 0)) do list[#list + 1] = src end
        if #list == 0 then list[1] = { kind = "trainer", price = r.cost or 0 } end
    end
    if kind == "vendor" and type(r.vendors) == "table" then
        for _, v in ipairs(r.vendors) do
            if Mine(v[3]) and tonumber(v[7]) then
                list[#list + 1] = { kind = "vendor", name = v[2], map = v[4], x = v[5], y = v[6], price = tonumber(v[7]) and math.floor(tonumber(v[7]) * (NPP.Discount and NPP.Discount.Factor() or 1)) }
            end
        end
    end
    if r.recipe and NPP.Get("levelRecipesAH") then
        local ah = NPP.PriceSource.AH(r.recipe)
        if ah then list[#list + 1] = { kind = "ah", price = ah, item = r.recipe } end
    end
    table.sort(list, function(a, b) return a.price < b.price end)
    local best = list[1]
    return list, best and best.price, best and best.kind
end

local function Chance(c, s)
    if s < c.available or s >= c.grey then return 0 end
    if s < c.yellow then return 1 end
    return (c.grey - s) / math.max(1, c.grey - c.yellow)
end

local STICKY = 0.10   -- keep the current recipe unless another point is at least 10% cheaper
local MAX_RUNS = 10   -- routes counted when trying without bought recipes

local function Cooldown(spell)
    return (NPP.RecipeCooldown(spell))
end

-- Enchants make no item: they go on a piece of your own gear, the skill point comes from the cast, nothing
-- comes back. Naowh's P.EnchantSlots says where each goes: { item class, inventory type bits, subclass bits }.
local function Bit(mask, n) return math.floor(mask / 2 ^ n) % 2 == 1 end

local function Fits(slot, class, subclass, inv)
    if slot[1] ~= class then return false end
    return (slot[3] == 0 or Bit(slot[3], subclass or 0)) and (slot[2] == 0 or Bit(slot[2], inv or 0))
end

local gearCache, gearAt = nil, 0
-- { {class, subclass, inv}, ... } of what you wear and carry
local function Gear()
    if gearCache and GetTime() - gearAt < 5 then return gearCache end
    gearCache, gearAt = {}, GetTime()
    local function Add(id)
        if not id then return end
        local _, _, _, _, _, class, sub = C_Item.GetItemInfoInstant(id)
        local inv = C_Item.GetItemInventoryTypeByID and C_Item.GetItemInventoryTypeByID(id)
        if class then gearCache[#gearCache + 1] = { class, sub, inv } end
    end
    for slot = 1, 19 do Add(GetInventoryItemID("player", slot)) end
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        for i = 1, C_Container.GetContainerNumSlots(bag) or 0 do Add(C_Container.GetContainerItemID(bag, i)) end
    end
    return gearCache
end

local INV_NAMES = { [1] = "INVTYPE_HEAD", [3] = "INVTYPE_SHOULDER", [5] = "INVTYPE_CHEST", [6] = "INVTYPE_WAIST",
    [7] = "INVTYPE_LEGS", [8] = "INVTYPE_FEET", [9] = "INVTYPE_WRIST", [10] = "INVTYPE_HAND", [11] = "INVTYPE_FINGER",
    [16] = "INVTYPE_CLOAK", [20] = "INVTYPE_CHEST" }

-- "bracers", "shield", "two-handed weapon"...
function Leveling.SlotName(slot)
    if slot[1] == 2 then
        return slot[3] == 1378 and L("two-handed weapon") or L("weapon")
    end
    if slot[1] == 4 and slot[2] == 0 and Bit(slot[3], 6) then return _G.INVTYPE_SHIELD or L("shield") end
    local names, seen = {}, {}
    for n, key in pairs(INV_NAMES) do
        local s = _G[key]
        if slot[2] ~= 0 and Bit(slot[2], n) and s and not seen[s] then
            seen[s] = true
            names[#names + 1] = s
        end
    end
    table.sort(names)
    return #names > 0 and table.concat(names, " / ") or L("gear")
end

local function EnchantInfo(spell)
    local P = NPP.P
    local slot = P and type(P.EnchantSlots) == "table" and P.EnchantSlots[spell]
    if type(slot) ~= "table" then return nil end
    local have = planAlt ~= nil -- an alt's gear is not known here
    for _, g in ipairs(planAlt and {} or Gear()) do
        if Fits(slot, g[1], g[2], g[3]) then have = true break end
    end
    return { slot = slot, name = Leveling.SlotName(slot), have = have }
end

-- The count runs in a coroutine, SLICE milliseconds per frame: a long route (Enchanting 1-300) took longer than the
-- game lets a script run ("script ran too long"). Never call it from inside a pcall (Lua 5.1 cannot yield there).
local SLICE = 12
local sliceEnd

local function Breathe()
    if sliceEnd and debugprofilestop() > sliceEnd then coroutine.yield() end
end

local function Candidates(profID, from, to, excluded)
    local data = RecipeData()[profID]
    local list = {}
    if not (data and type(data.recipes) == "table") then return list end
    local learnedSet = LearnedSet(profID)
    local days = tonumber(NPP.Get("demandDays")) or 1
    for _, r in ipairs(data.recipes) do
        Breathe()
        local ri = learnedSet == nil and r.spell and C_TradeSkillUI.GetRecipeInfo(r.spell) or nil
        local yellow = r.yellow or r.skill
        local grey = r.grey
        -- the game's own grey for the open profession beats the data
        if ri and tonumber(ri.maxTrivialLevel) and ri.maxTrivialLevel > 0 then grey = ri.maxTrivialLevel end
        -- an enchant (no item) counts too: cast on your own gear, nothing back
        local enchant = not r.item and r.spell and EnchantInfo(r.spell) or nil
        if not enchant and not r.item and r.spell and profID == 333 then
            enchant = { name = L("gear"), have = true } -- an enchant Naowh has no slot for
        end
        if r.spell and (r.item or enchant) and grey and yellow and yellow <= grey and grey > from
            and not (excluded and excluded[r.spell]) and not Cooldown(r.spell) and SpecOK(r) then
            local learned
            if learnedSet then learned = learnedSet[r.spell] == true else learned = ri and ri.learned or false end
            local sources, learnCost, how = {}, 0, "learned"
            if not learned then sources, learnCost, how = Sources(r, data) end
            if learnCost then
                local ok, v = pcall(NPP.Profit.Get, r.spell, r.item)
                if ok and v and enchant then v.made = 1 end
                if ok and v and v.missing == 0 and #v.parts > 0 then
                    local c = {
                        r = r, v = v, name = (ri and ri.name) or C_Spell.GetSpellName(r.spell) or tostring(r.spell),
                        learned = learned, learnCost = learnCost, learnHow = how, sources = sources,
                        available = learned and 0 or math.min(r.skill or yellow, yellow),
                        yellow = yellow, grey = grey, liveGrey = grey ~= r.grey,
                        vendor = v.vendorSale or 0, de = v.deSale, ahLeft = 0,
                        secs = NPP.Profit.CraftSeconds(r.spell), done = 0, acc = 0, enchant = enchant,
                    }
                    if enchant then c.vendor, c.de, c.ah = 0, nil, nil end
                    if v.ahSale then
                        local sold = NPP.PriceSource.SoldPerDay(v.output)
                        if sold then c.ah, c.ahLeft = v.ahSale, math.floor(sold * days) end
                    end
                    if c.available < to then list[#list + 1] = c end
                end
            end
        end
    end
    return list
end

-- What one craft brings back now with the allowed ways, and how.
local function Back(c)
    local best, via = 0, "none"
    -- merchant and disenchanting are one way: sold at once (disenchanting only if your Enchanting can)
    if NPP.Get("levelVendor") then
        if c.vendor > best then best, via = c.vendor, "vendor" end
        if c.de and c.de > best then best, via = c.de, "de" end
    end
    if NPP.Get("levelAH") == "demand" and c.ah and c.ahLeft >= c.v.made and c.ah > best then best, via = c.ah, "ah" end
    return best, via
end

---------------------------------------------------------------------------------------------------
-- Shared supply (Plan.internal, as the session plan uses it)
---------------------------------------------------------------------------------------------------

local function I() return NPP.Plan.internal end

local function ItemsOf(v)
    local ids, seen = {}, {}
    local function Add(id)
        if id and not seen[id] then
            seen[id] = true
            ids[#ids + 1] = id
        end
    end
    for _, part in ipairs(v.parts) do
        if not part.owned then
            Add(part.itemID)
            if part.maker then
                for _, sub in ipairs(part.maker.parts) do
                    if not sub.owned then Add(sub.itemID) end
                end
            end
        end
    end
    return ids
end

local function Save(state, ids)
    local snap = {}
    for _, id in ipairs(ids) do
        local s = state[id]
        if s then snap[id] = { s.at, s.used, s.taken, s.spare, s.subCrafts } end
    end
    return snap
end

local function Load(state, snap)
    for id, t in pairs(snap) do
        local s = state[id]
        s.at, s.used, s.taken, s.spare, s.subCrafts = t[1], t[2], t[3], t[4], t[5]
    end
end

-- One craft from the supply: cost (bags counted at market value), cash (what you pay: AH and merchants),
-- or nil when a reagent runs out.
local function TakeOne(c, Get)
    local P = I()
    local cost, cash = 0, 0
    for _, part in ipairs(c.v.parts) do
        if not part.owned then
            local x, m
            if part.maker then
                x, m = P.TakeIntermediate(part, part.need, c.v.rate or 0, Get)
            else
                x, m = P.TakeFrom(Get(part.itemID), part.need)
            end
            if not x then return nil end
            cost, cash = cost + x, cash + (m or 0)
        end
    end
    return cost, cash
end

---------------------------------------------------------------------------------------------------
-- Counting
---------------------------------------------------------------------------------------------------

-- One route from skill to target, recipes in excluded left out.
local function Run(profID, skill, cap, target, excluded, meta)
    local P = I()
    local cands = Candidates(profID, skill, target, excluded)
    local r = { profID = profID, known = meta.known, profName = meta.profName, skill = skill, target = target, cap = cap,
        segments = {}, cands = cands, excluded = excluded,
        spend = 0, cash = 0, learnSpend = 0, back = 0, backBy = { vendor = 0, de = 0, ah = 0, none = 0 }, crafts = 0, secs = 0,
        toLearn = {}, p = {} }
    r.state, r.Get = P.NewState(r.p)
    for _, c in ipairs(cands) do
        c.items = ItemsOf(c.v)
        for _, part in ipairs(c.v.parts) do
            if not part.owned then
                local st = r.Get(part.itemID)
                if part.maker then
                    st.made = part.maker.made
                    for _, sub in ipairs(part.maker.parts) do
                        if not sub.owned then r.Get(sub.itemID) end
                    end
                end
            end
        end
    end
    local bought, last = {}, nil
    local pcs, chs = {}, {}
    -- takes of each item so far: a recipe's cost stays the same until one of its items was taken from
    local takes = {}
    local function Cost(c)
        local n = 0
        for _, id in ipairs(c.items) do n = n + (takes[id] or 0) end
        if c.costAt ~= n then
            local snap = Save(r.state, c.items)
            c.costNow = TakeOne(c, r.Get) or false
            Load(r.state, snap)
            c.costAt = n
        end
        return c.costNow
    end
    for s = skill, target - 1 do
        Breathe()
        local best, bestCost, bestCh
        wipe(pcs)
        wipe(chs)
        for _, c in ipairs(cands) do
            local ch = (not c.out) and Chance(c, s) or 0
            if ch > 0 then
                local cost = Cost(c)
                if not cost then
                    c.out = true -- its reagents ran out
                else
                    local pc = (cost - (Back(c))) / ch
                    if not c.learned and not bought[c] then
                        pc = pc + c.learnCost / math.max(1, math.min(c.grey, target) - s)
                    end
                    pcs[c], chs[c] = pc, ch
                    if not bestCost or pc < bestCost then best, bestCost, bestCh = c, pc, ch end
                end
            end
        end
        if not best then
            r.stuck = s
            break
        end
        -- stay on the current recipe unless the best is clearly cheaper
        local current = last and last.c
        if current and current ~= best and pcs[current] and pcs[current] - bestCost <= math.abs(bestCost) * STICKY then
            best, bestCh = current, chs[current]
        end
        if not best.learned and not bought[best] then
            bought[best] = true
            r.learnSpend = r.learnSpend + best.learnCost
            r.toLearn[#r.toLearn + 1] = best
        end
        if not (last and last.c == best) then
            last = { from = s, to = s, c = best, crafts = 0, spend = 0, back = 0, vias = {} }
            r.segments[#r.segments + 1] = last
        end
        last.to = s + 1
        best.acc = best.acc + 1 / bestCh
        -- take whole crafts as the expected count reaches them
        while best.done < math.floor(best.acc + 0.5) do
            local snap = Save(r.state, best.items)
            local cost, cash = TakeOne(best, r.Get)
            if not cost then
                Load(r.state, snap) -- give back what the unfinished craft took
                best.out = true
                break
            end
            for _, id in ipairs(best.items) do takes[id] = (takes[id] or 0) + 1 end
            r.cash = r.cash + cash
            local back, via = Back(best)
            if via == "ah" then best.ahLeft = best.ahLeft - best.v.made end
            best.done = best.done + 1
            last.crafts, last.spend, last.back = last.crafts + 1, last.spend + cost, last.back + back
            last.vias[via] = true
            r.spend, r.back, r.crafts, r.secs = r.spend + cost, r.back + back, r.crafts + 1, r.secs + best.secs
            r.backBy[via] = r.backBy[via] + back
        end
    end
    -- trainer ranks past the current cap, first in the list: without them the skill stops at the cap
    for i, rank in ipairs(RankSteps(profID, cap, target)) do
        r.learnSpend = r.learnSpend + rank.learnCost
        table.insert(r.toLearn, i, rank)
    end
    r.learnedFromMemory = LearnedSet(profID) ~= nil
    r.net = r.spend + r.learnSpend - r.back
    r.pay = r.cash + r.learnSpend - r.back -- out of your pocket: bag reagents cost no money
    r.reach = r.stuck or target
    return r
end

-- a route that gets further wins; as far, the one that costs less out of pocket
local function Beats(a, b)
    if a.reach ~= b.reach then return a.reach > b.reach end
    return a.pay < b.pay - 1
end

local job = 0          -- the running count's number: a newer one drops the older
local counting = false

-- Runs fn in slices; the first one at once, so a short count is done without a flicker.
local function InSlices(mine, fn)
    local co = coroutine.create(fn)
    local function Step(first)
        if mine ~= job then return end
        if not first and not (frame and frame:IsShown()) then -- the window was closed meanwhile: drop the count
            counting = false
            return
        end
        sliceEnd = debugprofilestop() + SLICE
        local ok, err = coroutine.resume(co)
        sliceEnd = nil
        if not ok then
            counting = false
            return NPP.Report("leveling", err)
        end
        if coroutine.status(co) == "dead" then return end
        if first then
            counting, result = true, nil
            Leveling.Open(true)
        end
        C_Timer.After(0, function() Step(false) end)
    end
    Step(true)
end

function Leveling.Count()
    job = job + 1
    counting = false
    local mine = job
    local profID, skill, cap, profName, known, altGUID, estimated = Profession()
    if not profID then
        result = nil
        return Leveling.Open(true)
    end
    local realSkill = skill
    local from = tonumber(NPP.Get("levelFrom"))
    if from and from >= 1 then
        -- typed by hand: the rank that skill needs counts as had (cap at least the skill)
        skill = math.floor(from)
        cap = math.max(cap, skill)
    end
    local top = 300
    for _, rk in ipairs(RecipeData()[profID].ranks or {}) do top = math.max(top, rk.cap or 0) end
    local target = tonumber(NPP.Get("levelTarget"))
    if not target or target <= skill then target = cap > skill and cap or math.min(top, cap + 75) end
    target = math.min(target, top)
    local who = planAlt and planAlt.name or nil
    if target <= skill then
        result = { profID = profID, profName = profName, skill = skill, target = target, segments = {}, done = true, toLearn = {},
            who = who, alt = altGUID, typedFrom = skill ~= realSkill, realSkill = realSkill }
        return Leveling.Open(true)
    end
    local meta = { known = known, profName = profName }
    InSlices(mine, function()
    local best = Run(profID, skill, cap, target, {}, meta)
    local runs, changed = 1, true
    -- as Naowh's plan does: would the route be cheaper without one of the recipes it buys?
    while changed and runs < MAX_RUNS do
        changed = false
        for _, c in ipairs(best.toLearn) do
            if not c.rank and c.r and runs < MAX_RUNS then
                local without = {}
                for k, v in pairs(best.excluded) do without[k] = v end
                without[c.r.spell] = true
                local r = Run(profID, skill, cap, target, without, meta)
                runs = runs + 1
                if Beats(r, best) then
                    best, changed = r, true
                    break
                end
            end
        end
    end
    best.runs = runs
    best.who, best.alt, best.typedFrom, best.realSkill = who, altGUID, skill ~= realSkill, realSkill
    best.estimated = estimated and not best.typedFrom
    result = best
    NPP.Debug("leveling: %d -> %d, %d segments, %d recipes counted, %d routes tried", skill, target, #best.segments,
        #best.cands, runs)
    counting = false
    Leveling.Open(true)
    end)
end

---------------------------------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------------------------------

local function BagCount(itemID)
    local ok, n = pcall(NPP.P.Recipes.ItemCount, itemID)
    return ok and tonumber(n) or 0
end

-- To the shopping list: what the route takes from the AH and merchants (the supply's own breakdown, with the
-- dearest unit price it reached as the limit). Recipes to buy are printed.
-- The steps ticked in the list (row clicks), in order: { seg, ... }
local function Picked()
    local list = {}
    if not (result and result.segments and result.picked) then return list end
    for i, seg in ipairs(result.segments) do
        if result.picked[i] then list[#list + 1] = seg end
    end
    return list
end
Leveling.Picked = Picked

-- To the shopping list: the reagents of the ticked steps only. They are counted again on a fresh supply (your
-- bags first, then the cheapest lots), so a few steps now take the cheapest lots, not the whole route's share.
function Leveling.ToShopping()
    if not (result and result.segments and #result.segments > 0) then return end
    local picked = Picked()
    if #picked == 0 then
        return NPP.Print(L("Tick the steps to buy for: click a row (Shift-click: every step up to it)."))
    end
    local P = I()
    local p = {}
    local state, Get = P.NewState(p)
    local seen = {}
    for _, seg in ipairs(picked) do
        local c = seg.c
        if not seen[c] then
            seen[c] = true
            for _, part in ipairs(c.v.parts) do
                if not part.owned then
                    local st = Get(part.itemID)
                    if part.maker then
                        st.made = part.maker.made
                        for _, sub in ipairs(part.maker.parts) do
                            if not sub.owned then Get(sub.itemID) end
                        end
                    end
                end
            end
        end
    end
    local crafts, short = 0, 0
    for _, seg in ipairs(picked) do
        for _ = 1, seg.crafts do
            if TakeOne(seg.c, Get) then crafts = crafts + 1 else short = short + 1 end
        end
    end
    local parts = {}
    for id, s in pairs(state) do
        if s.taken > 0 then
            local b = P.Breakdown(s.levels, s.taken)
            b.itemID = id
            parts[#parts + 1] = b
        end
    end
    local from, to = picked[1].from, picked[#picked].to
    NPP.Print(L("Shopping list: %d crafts, steps %d-%d."), crafts, from, to)
    if short > 0 then NPP.Print(L("%d crafts had no reagents left on the market."), short) end
    if #parts == 0 then
        NPP.Print(L("Nothing to buy: your bags have it all."))
    elseif NPP.Shop and NPP.Started("shop") then
        if NPP.Shop.AddPlan({ parts = parts }) and NPP.Live and NPP.Live.Open() then NPP.Shop.ShowPanel(true) end
    end
    -- what to learn for these steps: their recipes, and the ranks below the last step
    local need = {}
    for _, seg in ipairs(picked) do need[seg.c] = true end
    for _, c in ipairs(result.toLearn) do
        if need[c] or (c.rank and (c.rankFrom or 0) < to) then
            local src = c.sources[1]
            NPP.Print(L("Learn first: %s (%s, %s)."), c.name, Leveling.SourceText(src), NPP.Coins(c.learnCost))
        end
    end
end

-- A row click: tick or untick the step; Shift: every step from the first up to it.
function Leveling.Pick(i)
    if not (result and result.segments and result.segments[i]) then return end
    result.picked = result.picked or {}
    if IsShiftKeyDown() then
        local on = not result.picked[i]
        for k = 1, i do result.picked[k] = on or nil end
    else
        result.picked[i] = (not result.picked[i]) or nil
    end
    Leveling.Render()
end

function Leveling.ToQueue()
    if not (result and result.cands) then return end
    if result.alt then
        return NPP.Print(L("This is %s's plan: queue the crafts on that character (buy here and send by mail)."), result.who or "?")
    end
    if OpenProfession() ~= result.profID then
        return NPP.Print(L("Open this profession's window first: the crafting queue crafts there."))
    end
    local Q = NPP.P.CraftQueue
    if not (Q and type(Q.Add) == "function") then return NPP.Print(L("Naowh's crafting queue is not available.")) end
    local mine = type(Q.List) == "function" and Q.List() or nil
    local bits, later, enchants = {}, {}, {}
    -- ticked steps only, when some are ticked
    local picked, wanted = Picked(), nil
    if #picked > 0 then
        wanted = {}
        for _, seg in ipairs(picked) do wanted[seg.c] = (wanted[seg.c] or 0) + seg.crafts end
    end
    for _, c in ipairs(result.cands) do
        local want = wanted and (wanted[c] or 0) or (c.done or 0)
        if want > 0 and c.enchant then
            -- the queue cannot pick the item an enchant goes on
            enchants[#enchants + 1] = ("%dx %s"):format(want, c.name)
        elseif want > 0 then
            if not c.learned then
                later[#later + 1] = c.name
            else
                -- only what the bags allow now (Naowh's queue would shop for the rest itself)
                local can = want
                for _, part in ipairs(c.v.parts) do
                    if not part.owned and not part.craft then can = math.min(can, math.floor(BagCount(part.itemID) / part.need)) end
                end
                local entry = mine and mine.crafts and mine.crafts[c.r.spell]
                local have = entry and tonumber(entry.count) or 0
                if can > 0 and have == 0 then
                    pcall(Q.Add, C_TradeSkillUI.GetRecipeInfo(c.r.spell), can, nil, false)
                elseif can > 0 and have ~= can and type(Q.Step) == "function" then
                    pcall(Q.Step, c.r.spell, nil, can - have)
                end
                if can > 0 then bits[#bits + 1] = ("%dx %s"):format(can, c.name) end
                if can < want then later[#later + 1] = ("%s %d/%d"):format(c.name, can, want) end
            end
        end
    end
    if #bits > 0 then
        NPP.Print(L("Crafting queue now: %s. In the queue window: Start Queue, then Craft Next for each batch."), table.concat(bits, ", "))
        if NPP.ns and type(NPP.ns.OpenCraftQueue) == "function" then pcall(NPP.ns.OpenCraftQueue) end
    end
    if #later > 0 then
        NPP.Print(L("Not queued yet (not learned or not all in your bags): %s."), table.concat(later, ", "))
    end
    if #enchants > 0 then
        NPP.Print(L("Enchants go on your own gear: put it in Naowh's item slot under the recipe, then Create (Create All repeats it): %s."),
            table.concat(enchants, ", "))
    end
end

function Leveling.SourceText(src)
    if not src then return "?" end
    if src.kind == "ah" then return L("auction house") end
    local who = src.kind == "trainer" and L("trainer") or L("merchant")
    if src.name then
        return ("%s %s (%s %.1f, %.1f)"):format(who, src.name, ZoneName(src.map), tonumber(src.x) or 0, tonumber(src.y) or 0)
    end
    return who
end

local function Waypoint(src)
    if not (src and src.map and src.x and src.y) then return end
    local ns = NPP.ns
    if ns and type(ns.PlaceWaypoint) == "function" then
        pcall(ns.PlaceWaypoint, src.name or "", src.map, src.x, src.y)
    end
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
    b:SetScript("OnClick", onClick)
    return b
end

local function SetEnabled(b, on)
    if b.SetEnabled then b:SetEnabled(on) end
    b:SetAlpha(on and 1 or 0.45)
end

local function SetLabel(b, text)
    if NPP.SetButtonText then NPP.SetButtonText(b, text) else b:SetText(text) end
end

local VIA = { vendor = "merchant", de = "disenchant", ah = "AH", none = "nowhere" }

local function RowTooltip(self)
    local seg = self.seg
    if not seg then return end
    local c = seg.c
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(c.name, 1, 1, 1)
    GameTooltip:AddLine(L("Colours: yellow %d, green %d, grey %d"):format(c.yellow, math.floor((c.yellow + c.grey) / 2), c.grey)
        .. (c.liveGrey and (" " .. L("(grey from the game)")) or ""), 0.8, 0.8, 0.8)
    if seg.crafts > 0 then
        GameTooltip:AddDoubleLine(L("Reagents per craft"), NPP.Coins(math.floor(seg.spend / seg.crafts)), 1, 1, 1, 1, 1, 1)
    end
    if c.enchant then
        GameTooltip:AddLine(L("Enchant your own gear: %s. The point comes from the cast, nothing comes back."):format(c.enchant.name),
            0.6, 0.9, 1, true)
        if not c.enchant.have then
            GameTooltip:AddLine(L("You have no such item: get one it goes on."), 1, 0.4, 0.4, true)
        end
        GameTooltip:Show()
        return
    end
    GameTooltip:AddDoubleLine(L("Merchant pays per craft"), NPP.Coins(c.vendor), 1, 1, 1, 1, 1, 1)
    if c.de then GameTooltip:AddDoubleLine(L("Disenchanted per craft"), NPP.Coins(c.de), 1, 1, 1, 1, 1, 1) end
    if c.ah then GameTooltip:AddDoubleLine(L("AH per craft (after cut)"), NPP.Coins(c.ah), 1, 1, 1, 1, 1, 1) end
    local vias = {}
    for k in pairs(seg.vias) do vias[#vias + 1] = L(VIA[k] or k) end
    GameTooltip:AddLine(L("Results go: %s"):format(table.concat(vias, ", ")), 0.8, 0.8, 0.8)
    if not c.learned then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L("Where to learn:"), 1, 0.82, 0)
        for i, src in ipairs(c.sources) do
            if i > 4 then break end
            GameTooltip:AddDoubleLine("  " .. Leveling.SourceText(src), NPP.Coins(src.price), 0.8, 0.8, 0.8, 1, 1, 1)
        end
    end
    GameTooltip:Show()
end

local function Toggle(key)
    NPP.Set(key, not NPP.Get(key), true)
    NPP.Safe("leveling", Leveling.Count)
end

local function Build()
    frame = CreateFrame("Frame", "KisMaxLeveling", UIParent)
    frame:SetSize(700, TOP + 22 + ROWS * ROW_H + 70 + LEARN_ROWS * 18 + 50)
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
        ns.Solid(frame, "BACKGROUND", T.bg, 0.96):SetAllPoints()
        if ns.Border then ns.Border(frame, T.line) end
    else
        local bg = frame:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0, 0, 0, 0.9)
    end
    NPP.Look.Window(frame, 34)
    NPP.Look.Headings(frame, -TOP + 4, 20, PAD - 4, PAD - 4)
    tinsert(UISpecialFrames, "KisMaxLeveling")
    frame.title = Font(frame, 16)
    frame.title:SetPoint("TOPLEFT", PAD, -PAD)
    local close = Button(frame, "X", 24, 22, function() frame:Hide() end)
    close:SetPoint("TOPRIGHT", -PAD, -PAD + 4)
    NPP.Look.Close(close)

    -- the big line: what the whole route costs
    total = Font(frame, 18)
    total:SetPoint("TOPLEFT", PAD, -66)
    total:SetPoint("RIGHT", -PAD, 0)
    total:SetJustifyH("LEFT")

    -- switches: target and where results go
    buttons = {}
    buttons.from = Button(frame, "", 80, 22, function() Leveling.EditFrom() end)
    buttons.from:SetPoint("TOPLEFT", PAD, -94)
    buttons.from:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    buttons.from:SetScript("OnClick", function(_, mouse)
        if mouse == "RightButton" then
            NPP.Set("levelFrom", false, true)
            return NPP.Safe("leveling", Leveling.Count)
        end
        Leveling.EditFrom()
    end)
    buttons.from:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(L("Click: type the skill to start from"), 0.8, 0.8, 0.8)
        GameTooltip:AddLine(L("Right-click: the character's real skill"), 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    buttons.from:HookScript("OnLeave", GameTooltip_Hide)
    buttons.minus = Button(frame, "-5", 34, 22, function() Leveling.Step(-5) end)
    buttons.minus:SetPoint("LEFT", buttons.from, "RIGHT", 8, 0)
    buttons.target = Button(frame, "", 100, 22, function() Leveling.EditTarget() end)
    buttons.target:SetPoint("LEFT", buttons.minus, "RIGHT", 4, 0)
    buttons.target:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(L("Click: type the target skill"), 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    buttons.target:HookScript("OnLeave", GameTooltip_Hide)
    -- typing the target: a number box over the button, Enter to count, Escape to leave it
    local box = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
    box:SetSize(56, 20)
    box:SetAutoFocus(false)
    box:SetNumeric(true)
    box:SetMaxLetters(3)
    box:SetJustifyH("CENTER")
    box:SetFrameLevel(buttons.target:GetFrameLevel() + 5)
    box:SetScript("OnEnterPressed", function(self)
        local v = tonumber(self:GetText())
        self:Hide()
        if v and v > 0 then
            NPP.Set(self.key or "levelTarget", v, true)
            NPP.Safe("leveling", Leveling.Count)
        end
    end)
    box:SetScript("OnEscapePressed", function(self) self:Hide() end)
    box:SetScript("OnEditFocusLost", function(self) self:Hide() end)
    box:Hide()
    frame.targetBox = box
    buttons.plus = Button(frame, "+5", 34, 22, function() Leveling.Step(5) end)
    buttons.plus:SetPoint("LEFT", buttons.target, "RIGHT", 4, 0)
    buttons.vendor = Button(frame, "", 120, 22, function() Toggle("levelVendor") end)
    buttons.vendor:SetPoint("LEFT", buttons.plus, "RIGHT", 14, 0)
    buttons.ah = Button(frame, "", 120, 22, function()
        NPP.Set("levelAH", NPP.Get("levelAH") == "demand" and "off" or "demand", true)
        NPP.Safe("leveling", Leveling.Count)
    end)
    buttons.ah:SetPoint("LEFT", buttons.vendor, "RIGHT", 4, 0)
    buttons.recipesAH = Button(frame, "", 140, 22, function() Toggle("levelRecipesAH") end)
    buttons.recipesAH:SetPoint("LEFT", buttons.ah, "RIGHT", 4, 0)

    heads = {}
    local x = PAD
    for _, c in ipairs(COLS) do
        local h = Font(frame, 12)
        h:SetPoint("TOPLEFT", x + 3, -TOP)
        h:SetWidth(c.w - 6)
        h:SetJustifyH(c.align)
        h:SetText(GOLD .. L(c.title) .. "|r")
        heads[#heads + 1] = h
        x = x + c.w
    end
    rows = {}
    for i = 1, ROWS do
        local row = CreateFrame("Button", nil, frame)
        row:SetSize(600, ROW_H)
        row:SetPoint("TOPLEFT", PAD, -(TOP + 18) - (i - 1) * ROW_H)
        NPP.Look.Row(row, i)
        row.cells = {}
        for j, c in ipairs(COLS) do
            local fs = Font(row, 12)
            fs:SetJustifyH(c.align)
            fs:SetWordWrap(false)
            row.cells[j] = fs
        end
        local sel = row:CreateTexture(nil, "BORDER")
        sel:SetAllPoints()
        sel:SetColorTexture(0.2, 0.6, 1, 0.12)
        sel:Hide()
        row.sel = sel
        row.index = i
        row:SetScript("OnClick", function(self) NPP.Safe("leveling pick", Leveling.Pick, self.index) end)
        row:SetScript("OnEnter", RowTooltip)
        row:SetScript("OnLeave", GameTooltip_Hide)
        rows[i] = row
    end
    local y = TOP + 18 + ROWS * ROW_H + 6
    info = Font(frame, 12)
    info:SetPoint("TOPLEFT", PAD, -y)
    info:SetPoint("RIGHT", -PAD, 0)
    info:SetJustifyH("LEFT")
    info:SetWordWrap(true)

    -- what to learn, where: click a line for a waypoint
    frame.learnTitle = Font(frame, 12)
    frame.learnTitle:SetJustifyH("LEFT")
    learnLines = {}
    for i = 1, LEARN_ROWS do
        local b = CreateFrame("Button", nil, frame)
        b:SetHeight(18)
        b.text = Font(b, 12)
        b.text:SetPoint("LEFT", 4, 0)
        b.text:SetPoint("RIGHT", -4, 0)
        b.text:SetJustifyH("LEFT")
        b.text:SetWordWrap(false)
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 0.82, 0, 0.10)
        b:SetScript("OnClick", function(self) Waypoint(self.src) end)
        b:SetScript("OnEnter", function(self)
            if not (self.src and self.src.map) then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(L("Click: put a waypoint there"), 0.8, 0.8, 0.8)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", GameTooltip_Hide)
        learnLines[i] = b
    end

    buttons.count = Button(frame, L("Recount"), 100, 24, function() NPP.Safe("leveling", Leveling.Count) end)
    buttons.count:SetPoint("BOTTOMLEFT", PAD, PAD)
    buttons.shop = Button(frame, L("To shopping list"), 140, 24, function() NPP.Safe("leveling shop", Leveling.ToShopping) end)
    buttons.shop:SetPoint("LEFT", buttons.count, "RIGHT", 6, 0)
    buttons.queue = Button(frame, L("To craft queue"), 140, 24, function() NPP.Safe("leveling queue", Leveling.ToQueue) end)
    buttons.queue:SetPoint("LEFT", buttons.shop, "RIGHT", 6, 0)
    frame:Hide()
end

local function Money(c, sign)
    local text = NPP.Coins(math.floor(math.abs(c) + 0.5))
    if not sign then return text end
    return (c <= 0 and GREEN or RED) .. (c <= 0 and "+" or "-") .. text .. "|r"
end

local function OnOff(key, label)
    return L(label) .. ": " .. (NPP.Get(key) and (GREEN .. L("yes") .. "|r") or (GREY .. L("no") .. "|r"))
end

function Leveling.Render()
    if not (frame and frame:IsShown()) then return end
    local r = result
    frame.title:SetText(GOLD .. L("Levelling plan") .. "|r" .. (r and r.profName and (" - " .. r.profName) or "")
        .. (r and r.who and (" |cff33ccff(" .. r.who .. ")|r") or ""))
    local segs = r and r.segments or {}
    for i, row in ipairs(rows) do
        local seg = segs[i]
        row.seg = seg
        if seg then
            local c = row.cells
            local on = r.picked and r.picked[i]
            c[1]:SetText((on and BOX_ON or BOX_OFF) .. ("%d-%d"):format(seg.from, seg.to))
            row.sel:SetShown(on and true or false)
            local e = seg.c.enchant
            c[2]:SetText((seg.c.learned and "" or (GOLD .. "* |r")) .. NPP.Look.Recipe(seg.c.r.spell, seg.c.r.item, seg.c.name)
                .. ((e and not e.have) and ("|cffff6060 (" .. L("no %s"):format(e.name) .. ")|r") or ""))
            c[3]:SetText(tostring(seg.crafts))
            c[4]:SetText(NPP.Coins(math.floor(seg.spend + 0.5)))
            c[5]:SetText(NPP.Coins(math.floor(seg.back + 0.5)))
            c[6]:SetText(Money(seg.spend - seg.back, true))
            row:Show()
        else
            row:Hide()
        end
    end
    local text, big = "", ""
    if not r then
        big = GREY .. L("Choose a profession above.") .. "|r"
    elseif r.done then
        big = GREEN .. L("Already at the target skill (%d)."):format(r.skill) .. "|r"
    else
        if r.pay > 0 then
            big = L("Costs about %s"):format(RED .. NPP.Coins(math.floor(r.pay + 0.5)) .. "|r")
        else
            big = L("Pays you about %s"):format(GREEN .. NPP.Coins(math.floor(-r.pay + 0.5)) .. "|r")
        end
        big = big .. GREY .. "   " .. L("skill %d -> %d, %d crafts, %s"):format(r.skill, r.target, r.crafts, NPP.Plan.TimeText(r.secs)) .. "|r"
        text = L("To buy %s, recipes %s, back %s (merchant %s, disenchant %s, AH %s).")
            :format(NPP.Coins(math.floor(r.cash)), NPP.Coins(r.learnSpend), NPP.Coins(math.floor(r.back)),
                NPP.Coins(math.floor(r.backBy.vendor)), NPP.Coins(math.floor(r.backBy.de)), NPP.Coins(math.floor(r.backBy.ah)))
        if r.spend - r.cash >= 1 then
            text = text .. "\n" .. GREY .. L("From your bags: reagents worth %s (counted in the steps, not in the cost above)."):format(
                NPP.Coins(math.floor(r.spend - r.cash))) .. "|r"
        end
        if r.stuck then
            text = text .. "\n" .. RED .. L("No recipe gives points from %d with known prices: open the AH or check the overview.")
                :format(r.stuck) .. "|r"
        end
        if #segs > ROWS then text = text .. "\n" .. GREY .. L("(%d more steps not shown)"):format(#segs - ROWS) .. "|r" end
        if r.p and r.p.noDepth then text = text .. "\n" .. RED .. L("Some reagents have no quantities: their price counts as unlimited.") .. "|r" end
        if r.alt then
            text = text .. "\n" .. GREY .. L("%s's profession as saved when that character last logged in; learned recipes as Naowh remembers them. Buy here, send by mail.")
                :format(r.who or "?") .. "|r"
        end
        if #segs > 0 then
            text = text .. "\n" .. GOLD .. L("Click a step to tick it for the shopping list and the queue; Shift-click: every step up to it.") .. "|r"
        end
        if r.estimated then
            text = text .. "\n" .. GOLD .. L("%s's skill is a guess from the recipes learned (about %d): log in with %s once, or type it with \"From\".")
                :format(r.who or "?", r.skill or 0, r.who or "?") .. "|r"
        end
        if r.typedFrom then
            text = text .. "\n" .. GREY .. L("Start typed by hand: %d (the real skill is %d).")
                :format(r.skill or 0, r.realSkill or 0) .. "|r"
        end
        if r.learnedFromMemory and not r.alt then
            text = text .. "\n" .. GREY .. (r.known and L("Learned recipes as Naowh remembers them (open the profession once to update).")
                or L("You do not have this profession: every recipe counts as not learned.")) .. "|r"
        end
        text = text .. "\n" .. GREY .. L("Expected values: a craft gives a point with its colour's chance. Reagents from your bags first, then the cheapest lots. Recipes with a cooldown (transmutes) are left out.") .. " " .. L("So are recipes of a specialization you do not have.") .. "|r"
        if r.profID == 333 then
            text = text .. "\n" .. GREY .. L("Enchants go on your own gear: you pay only the reagents, nothing comes back.") .. "|r"
        end
        if (r.runs or 1) > 1 then
            text = text .. "\n" .. GREY .. L("Routes tried: %d (the cheapest is shown)."):format(r.runs) .. "|r"
        end
    end
    total:SetText(counting and (GREY .. L("Counting...") .. "|r") or big)
    info:SetText(text)

    -- learn lines
    local y = TOP + 18 + ROWS * ROW_H + 6 + info:GetStringHeight() + 8
    local toLearn = r and r.toLearn or {}
    frame.learnTitle:ClearAllPoints()
    frame.learnTitle:SetPoint("TOPLEFT", PAD, -y)
    frame.learnTitle:SetText(#toLearn > 0 and (GOLD .. L("* To learn (click: waypoint):") .. "|r") or "")
    y = y + (#toLearn > 0 and 18 or 0)
    for i, b in ipairs(learnLines) do
        local c = toLearn[i]
        if c then
            local src = c.sources[1]
            b.src = src
            b:ClearAllPoints()
            b:SetPoint("TOPLEFT", PAD, -y)
            b:SetPoint("RIGHT", -PAD, 0)
            local how = src and Leveling.SourceText(src) or (c.quest and L("quest") or L("trainer"))
            local need = ""
            if c.rank then
                local bits = {}
                if c.skill then bits[#bits + 1] = L("skill %d"):format(c.skill) end
                if c.level then bits[#bits + 1] = L("level %d"):format(c.level) end
                if #bits > 0 then need = GREY .. " (" .. L("needs") .. " " .. table.concat(bits, ", ") .. ")|r" end
            end
            b.text:SetText(("%s%s - %s, %s%s"):format(c.rank and (GOLD .. L("Rank") .. ": |r") or "", c.name, how,
                c.quest and L("quest") or NPP.Coins(c.learnCost), need))
            b:Show()
            y = y + 18
        else
            b:Hide()
        end
    end
    frame:SetHeight(math.max(y + 50, TOP + 18 + ROWS * ROW_H + 110))

    local tabsRight = RenderTabs()
    local width = NPP.LayoutColumns(COLS, heads, rows, PAD, -TOP)
    SetLabel(buttons.target, L("Target: %d"):format(r and r.target or tonumber(NPP.Get("levelTarget")) or 0))
    SetLabel(buttons.from, (r and r.typedFrom and GOLD or "") .. L("From: %d"):format(r and r.skill or 0) .. (r and r.typedFrom and "|r" or ""))
    SetLabel(buttons.vendor, OnOff("levelVendor", "Merchant / disenchant"))
    SetLabel(buttons.ah, L("AH") .. ": " .. (NPP.Get("levelAH") == "demand" and (GREEN .. L("by demand") .. "|r") or (GREY .. L("no") .. "|r")))
    SetLabel(buttons.recipesAH, OnOff("levelRecipesAH", "Recipes from the AH"))
    for _, b in pairs(buttons) do NPP.FitButton(b, 34) end
    local switches = 0
    for _, k in ipairs({ "from", "minus", "target", "plus", "vendor", "ah", "recipesAH" }) do switches = switches + buttons[k]:GetWidth() + 4 end
    frame:SetWidth(math.max(PAD * 2 + width, PAD * 2 + switches + 10, tabsRight + PAD + 30, 640))
    local has = r and r.segments and #r.segments > 0
    local n = #Picked()
    SetLabel(buttons.shop, n > 0 and L("To shopping list (%d)"):format(n) or L("To shopping list"))
    SetLabel(buttons.queue, n > 0 and L("To craft queue (%d)"):format(n) or L("To craft queue"))
    NPP.FitButton(buttons.shop, 140)
    NPP.FitButton(buttons.queue, 140)
    SetEnabled(buttons.shop, has and true or false)
    SetEnabled(buttons.queue, has and true or false)
end

function Leveling.EditFrom()
    local box = frame and frame.targetBox
    if not box then return end
    box.key = "levelFrom"
    box:ClearAllPoints()
    box:SetPoint("CENTER", buttons.from, "CENTER", 2, 0)
    box:SetText(tostring((result and result.skill) or ""))
    box:Show()
    box:SetFocus()
    box:HighlightText()
end

function Leveling.EditTarget()
    local box = frame and frame.targetBox
    if not box then return end
    box.key = "levelTarget"
    box:ClearAllPoints()
    box:SetPoint("CENTER", buttons.target, "CENTER", 2, 0)
    box:SetText(tostring((result and result.target) or tonumber(NPP.Get("levelTarget")) or ""))
    box:Show()
    box:SetFocus()
    box:HighlightText()
end

function Leveling.Step(by)
    local profID, skill, cap = Profession()
    if not profID then return end
    local top = 300
    for _, rk in ipairs(RecipeData()[profID].ranks or {}) do top = math.max(top, rk.cap or 0) end
    local current = (result and result.target) or tonumber(NPP.Get("levelTarget")) or cap or 0
    local start = (result and result.skill) or skill or 0
    local t = math.max(start + 1, math.min(top, current + by))
    NPP.Set("levelTarget", t, true)
    NPP.Safe("leveling", Leveling.Count)
end

-- Tabs: your professions, then "Other" (each click: the next profession you do not have).
function Leveling.Choose(id, altGUID)
    NPP.Set("levelProf", id, true)
    NPP.Set("levelChar", altGUID or false, true)
    NPP.Set("levelTarget", false, true)
    NPP.Set("levelFrom", false, true)
    NPP.Safe("leveling", Leveling.Count)
end

local function ChooseOther(owner)
    local others, alts = OtherProfessions(), AltProfessions()
    if not (MenuUtil and MenuUtil.CreateContextMenu) then
        -- no menus: each click the next profession you do not have
        if #others == 0 then return end
        local current, nextIndex = NPP.Get("levelProf"), 1
        for i, p in ipairs(others) do
            if p.id == current then nextIndex = i % #others + 1 end
        end
        return Leveling.Choose(others[nextIndex].id)
    end
    MenuUtil.CreateContextMenu(owner, function(_, root)
        root:CreateTitle(L("Your other characters"))
        if #alts == 0 then
            root:CreateButton(GREY .. L("(log in with each character once to see it here)") .. "|r", function() end)
        end
        for _, a in ipairs(alts) do
            local color = a.char.class and C_ClassColor and C_ClassColor.GetClassColor(a.char.class)
            local who = color and color:WrapTextInColorCode(a.char.name or "?") or (a.char.name or "?")
            local skill = a.estimated and ("~%d"):format(a.skill or 0) or ("%d/%d"):format(a.skill or 0, a.cap or 0)
            root:CreateButton(("%s: %s %s"):format(who, a.name or ProfName(a.id), skill), function()
                Leveling.Choose(a.id, a.guid)
            end)
        end
        root:CreateDivider()
        root:CreateTitle(L("Professions you do not have"))
        for _, p in ipairs(others) do
            root:CreateButton(p.name, function() Leveling.Choose(p.id) end)
        end
    end)
end

function RenderTabs()
    local mine = MyProfessions()
    local chosen = result and result.profID
    local x = PAD
    local entries = {}
    for _, p in ipairs(mine) do
        entries[#entries + 1] = { text = ("%s %d/%d"):format(p.name, p.skill, p.cap), id = p.id, on = p.id == chosen }
    end
    if result and result.alt then
        for _, e in ipairs(entries) do e.on = false end
    end
    local otherOn = chosen and result and (not result.known or result.alt)
    local otherText = L("Other profession...")
    if otherOn then
        otherText = result.alt and ("%s: %s"):format(result.who or "?", result.profName) or L("Other: %s"):format(result.profName)
    end
    entries[#entries + 1] = { text = otherText, other = true, on = otherOn }
    for i, e in ipairs(entries) do
        local b = tabs[i]
        if not b then
            b = Button(frame, "", 100, 22, function() end)
            tabs[i] = b
        end
        b.entry = e
        b:SetScript("OnClick", function(self)
            if self.entry.other then ChooseOther(self) else Leveling.Choose(self.entry.id) end
        end)
        SetLabel(b, e.on and (GOLD .. e.text .. "|r") or e.text)
        NPP.FitButton(b, 90)
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", x, -38)
        b:SetAlpha(e.on and 1 or 0.75)
        NPP.Look.Pick(b, e.on)
        b:Show()
        x = x + b:GetWidth() + 4
    end
    for i = #entries + 1, #tabs do tabs[i]:Hide() end
    return x
end

function Leveling.Open(keep)
    if not frame then Build() end
    frame:Show()
    if not keep then return Leveling.Count() end
    Leveling.Render()
end

function Leveling.Toggle()
    if frame and frame:IsShown() then return frame:Hide() end
    Leveling.Open()
end

NPP.Module("leveling", { "core", "ui" }, function()
    -- remember this character's professions for planning from your other characters
    C_Timer.After(3, function() NPP.Safe("leveling save", SaveMe) end)
    local watch, waiting = CreateFrame("Frame"), false
    for _, e in ipairs({ "SKILL_LINES_CHANGED", "TRADE_SKILL_LIST_UPDATE", "PLAYER_LOGOUT" }) do pcall(watch.RegisterEvent, watch, e) end
    watch:SetScript("OnEvent", function(_, event)
        if event == "PLAYER_LOGOUT" then return NPP.Safe("leveling save", SaveMe) end -- keeps the last professions
        if waiting then return end
        waiting = true
        C_Timer.After(2, function()
            waiting = false
            NPP.Safe("leveling save", SaveMe)
        end)
    end)
end)
