-------------------------------------------------------------------------------
-- AH Helper 1.0.0: your characters' professions and known recipes, and the vendors
-- you've visited, for the item tooltips.
--
-- * Profession skill levels are saved for every character at login.
-- * Known recipes are saved when that character opens a profession window
--   (each profession once, and again after learning new recipes).
-- * Vendor prices come from every vendor window you've opened with the addon on.
--
-- * Reagents, yields and cooldowns are saved too, when the game's own numbers differ
--   from the recipe list that ships with the addon.
--
-- Everything is saved in AHHelperDB, which WoW shares across all characters on
-- the same WoW account. Read only: nothing here buys, learns or clicks anything.
-------------------------------------------------------------------------------

local _, ns = ...
local K = {}
ns.Known = K

local GetItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
local GetItemInfoInstant = (C_Item and C_Item.GetItemInfoInstant) or _G.GetItemInfoInstant

local RECIPE_CLASS = 9   -- item class "Recipe"
-- Recipe item subclass -> profession (English names; the game's own subclass
-- name is used first, so other client languages still match).
local SUBCLASS_PROF = {
  [1] = "Leatherworking", [2] = "Tailoring", [3] = "Engineering", [4] = "Blacksmithing",
  [5] = "Cooking", [6] = "Alchemy", [7] = "First Aid", [8] = "Enchanting", [9] = "Fishing",
  [10] = "Jewelcrafting", [11] = "Inscription",
}
K.SUBCLASS_PROF = SUBCLASS_PROF
local PROFESSIONS = {}
for _, p in pairs(SUBCLASS_PROF) do PROFESSIONS[p] = true end
for _, p in ipairs({ "Mining", "Herbalism", "Skinning" }) do PROFESSIONS[p] = true end

local charKey
local function chars()
  AHHelperDB.chars = AHHelperDB.chars or {}
  return AHHelperDB.chars
end

local function me()
  local c = chars()
  local t = c[charKey]
  if not t then t = { profs = {} } c[charKey] = t end
  t.profs = t.profs or {}
  t.class = select(2, UnitClass("player"))
  t.level = UnitLevel("player")
  t.faction = UnitFactionGroup("player")
  t.ts = time()
  return t
end

local function norm(s)
  return s and s:lower():gsub("^%s+", ""):gsub("%s+$", "") or nil
end

-------------------------------------------------------------------------------
-- Profession skill levels (all characters, at login)
-------------------------------------------------------------------------------

local function recordSkills()
  local t = me()
  local function set(name, rank, max)
    if not name or not rank then return end
    local p = t.profs[name] or {}
    p.rank, p.max = rank, max
    t.profs[name] = p
  end
  if GetProfessions and GetProfessionInfo then
    for _, idx in pairs({ GetProfessions() }) do
      if idx then
        local name, _, rank, max = GetProfessionInfo(idx)
        set(name, rank, max)
      end
    end
  end
  if GetNumSkillLines and GetSkillLineInfo then
    for i = 1, GetNumSkillLines() do
      local name, isHeader, _, rank, _, _, max = GetSkillLineInfo(i)
      if not isHeader and name and PROFESSIONS[name] then set(name, rank, max) end
    end
  end
end

-------------------------------------------------------------------------------
-- Known recipes (when a profession window is open)
-------------------------------------------------------------------------------

local function saveRecipes(prof, rank, max, names)
  if not prof or prof == "" or prof == "UNKNOWN" then return end
  local t = me()
  local p = t.profs[prof] or {}
  p.rank, p.max = rank or p.rank, max or p.max
  -- Recipes are never unlearned, so keep what earlier scans saw too (a collapsed
  -- category or a filter can hide some recipes from one scan).
  local merged = p.known or {}
  for k in pairs(names) do merged[k] = true end
  p.known, p.scanned = merged, time()
  t.profs[prof] = p
end

local function scanTradeSkill()
  -- Modern profession window
  if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetRecipeInfo then
    if C_TradeSkillUI.IsTradeSkillLinked and C_TradeSkillUI.IsTradeSkillLinked() then return end
    if C_TradeSkillUI.IsTradeSkillGuild and C_TradeSkillUI.IsTradeSkillGuild() then return end
    local prof, rank, max
    if C_TradeSkillUI.GetBaseProfessionInfo then
      local info = C_TradeSkillUI.GetBaseProfessionInfo()
      if info then prof, rank, max = info.professionName, info.skillLevel, info.maxSkillLevel end
    end
    if not prof and C_TradeSkillUI.GetTradeSkillLine then
      local _
      _, prof, rank, max = C_TradeSkillUI.GetTradeSkillLine()
    end
    local ids = C_TradeSkillUI.GetAllRecipeIDs() or {}
    if #ids == 0 then return end
    local names, n = {}, 0
    for _, id in ipairs(ids) do
      local r = C_TradeSkillUI.GetRecipeInfo(id)
      if r and r.learned and r.name then names[norm(r.name)] = true n = n + 1 end
    end
    if n > 0 then saveRecipes(prof, rank, max, names) end
    if prof and prof ~= "" and prof ~= "UNKNOWN" then K.recordReagents(prof, ids) end
    return
  end
  -- Classic-style trade skill window
  if GetTradeSkillLine and GetNumTradeSkills and GetTradeSkillInfo then
    if IsTradeSkillLinked and IsTradeSkillLinked() then return end
    local prof, rank, max = GetTradeSkillLine()
    local names, n = {}, 0
    for i = 1, GetNumTradeSkills() do
      local name, kind = GetTradeSkillInfo(i)
      if name and kind ~= "header" and kind ~= "subheader" then names[norm(name)] = true n = n + 1 end
    end
    if n > 0 then saveRecipes(prof, rank, max, names) end
  end
end

-- Reagents, yield and cooldown of every recipe in the open window, straight from the game.
-- Only recipes that are missing from the shipped list, or differ from it, are saved.
local readDone = {}   -- profession -> number of recipes already read this session
function K.recordReagents(prof, ids)
  local T = C_TradeSkillUI
  if not (T.GetRecipeSchematic and ns.Crafts) or readDone[prof] == #ids then return end
  readDone[prof] = #ids
  ns.run(function()
    local fresh = 0
    for _, id in ipairs(ids) do
      local ok, s = pcall(T.GetRecipeSchematic, id, false)
      if ok and type(s) == "table" and s.outputItemID and s.reagentSlotSchematics then
        local reagents, usable = {}, true
        for _, slot in ipairs(s.reagentSlotSchematics) do
          local basic = slot.required ~= false and (slot.reagentType == nil or slot.reagentType == 1)
          local r = slot.reagents and slot.reagents[1]
          if basic and (slot.quantityRequired or 0) > 0 then
            if r and r.itemID then reagents[#reagents + 1] = { r.itemID, slot.quantityRequired }
            else usable = false end  -- paid with something that isn't an item
          end
        end
        if usable and #reagents > 0 then
          local cd = false
          if T.GetRecipeCooldown then
            local okC, left, daily, _, maxCharges = pcall(T.GetRecipeCooldown, id)
            cd = okC and ((left or 0) > 0 or daily == true or (maxCharges or 0) > 0) or false
          end
          local yield = ((s.quantityMin or 1) + (s.quantityMax or s.quantityMin or 1)) / 2
          if ns.Crafts.learn(id, s.outputItemID, yield, cd, prof, reagents, s.name) then fresh = fresh + 1 end
        end
      end
      ns.breathe()
    end
    if fresh > 0 then
      ns.msg(("%s: saved %s that the built-in list didn't have or had differently."):format(prof,
        ns.plural(fresh, "recipe")))
    end
  end)
end

-- Classic Enchanting uses the separate craft window
local function scanCraft()
  if not (GetNumCrafts and GetCraftInfo) then return end
  local prof, rank, max
  if GetCraftDisplaySkillLine then prof, rank, max = GetCraftDisplaySkillLine() end
  if not prof and GetCraftName then prof = GetCraftName() end
  local names, n = {}, 0
  for i = 1, GetNumCrafts() do
    local name, _, kind = GetCraftInfo(i)
    if name and kind ~= "header" then names[norm(name)] = true n = n + 1 end
  end
  if n > 0 then saveRecipes(prof, rank, max, names) end
end

-------------------------------------------------------------------------------
-- Recipe tooltips
-------------------------------------------------------------------------------

-- "Requires Tailoring (275)" -> 275, read from the tooltip's own lines
local function requiredSkill(tt, data, prof)
  local texts = {}
  if data and data.lines then
    for _, l in ipairs(data.lines) do if l.leftText then texts[#texts + 1] = l.leftText end end
  elseif tt and tt.GetName and tt:GetName() and tt.NumLines then
    for i = 1, tt:NumLines() do
      local fs = _G[tt:GetName() .. "TextLeft" .. i]
      local s = fs and fs.GetText and fs:GetText()
      if s then texts[#texts + 1] = s end
    end
  end
  for _, s in ipairs(texts) do
    if s:find(prof, 1, true) then
      local n = s:match("%((%d+)%)")
      if n then return tonumber(n) end
    end
  end
end

local function shortName(key)
  return (key:match("^([^%-]+)")) or key
end

-- Lines for a recipe item: who knows it, who could learn it.
function K.recipeLines(id, tt, data)
  if not (id and GetItemInfoInstant) then return nil end
  local _, _, subType, _, _, classID, subclassID = GetItemInfoInstant(id)
  if classID ~= RECIPE_CLASS then return nil end
  local prof = SUBCLASS_PROF[subclassID]
  if not prof then return nil end
  local itemName = GetItemInfo and GetItemInfo(id)
  if not itemName then return nil end
  local taught = norm(itemName:match("^[^:]+:%s*(.+)$") or itemName)
  local need = requiredSkill(tt, data, subType or prof)

  local known, learn, unscanned = {}, {}, {}
  local anyProf = false
  local keys = {}
  for key in pairs(chars()) do keys[#keys + 1] = key end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local c = chars()[key]
    local p = c.profs and (c.profs[subType] or c.profs[prof])
    if p then
      anyProf = true
      local who = shortName(key)
      if p.known and p.known[taught] then
        known[#known + 1] = who
      elseif not p.known then
        unscanned[#unscanned + 1] = who
      else
        local t = who .. (p.rank and (" " .. p.rank) or "")
        if need and p.rank and p.rank < need then t = t .. " (needs " .. need .. ")" end
        learn[#learn + 1] = t
      end
    end
  end

  local lines = {}
  local function add(t, r, g, b) lines[#lines + 1] = { t, r, g, b } end
  if #known > 0 then add("Known by: " .. table.concat(known, ", "), 0.3, 1, 0.3) end
  if #learn > 0 then add(("Can learn it (%s): %s"):format(subType or prof, table.concat(learn, ", ")), 1, 0.82, 0) end
  if #unscanned > 0 then
    add(("Recipes not saved yet: %s (open %s once)"):format(table.concat(unscanned, ", "), subType or prof), 0.7, 0.7, 0.7)
  end
  if not anyProf then add(("None of your characters has %s"):format(subType or prof), 0.7, 0.7, 0.7) end
  return lines
end

-------------------------------------------------------------------------------
-- Vendor prices
-------------------------------------------------------------------------------

local vendorIndex
local function buildVendorIndex()
  vendorIndex = {}
  for npcID, v in pairs(AHHelperDB and AHHelperDB.vendors or {}) do
    for _, it in ipairs(v.items or {}) do
      local item, price, stack, avail, other = it[1], it[2], it[3], it[4], it[5]
      if item and item > 0 and price and price > 0 and other ~= 1 then
        local unit = price / math.max(stack or 1, 1)
        local old = vendorIndex[item]
        if not old or unit < old.unit then
          vendorIndex[item] = { unit = unit, name = v.name, zone = v.zone, limited = avail and avail >= 0,
                                npc = npcID }
        end
      end
    end
  end
end
-- Trade goods vendors stock these at fixed prices, so they count even before you've visited one.
function K.standardVendorPrice(id)
  local sv = AHHelperRecipes and AHHelperRecipes.sv
  return sv and sv[id] or nil
end

K.rebuildVendors = function() vendorIndex = nil end

-- The cheapest vendor you've seen selling this item for gold: {unit, name, zone, limited}
function K.vendorFor(id)
  if not vendorIndex then buildVendorIndex() end
  return vendorIndex[id]
end

-------------------------------------------------------------------------------
-- /ahh recipes
-------------------------------------------------------------------------------

function K.report()
  local keys = {}
  for key in pairs(chars()) do keys[#keys + 1] = key end
  table.sort(keys)
  if #keys == 0 then DEFAULT_CHAT_FRAME:AddMessage("|cff66dd88AH Helper:|r no characters saved yet.") return end
  DEFAULT_CHAT_FRAME:AddMessage("|cff66dd88AH Helper:|r professions on this account:")
  for _, key in ipairs(keys) do
    local c = chars()[key]
    local parts = {}
    for prof, p in pairs(c.profs or {}) do
      local n = 0
      for _ in pairs(p.known or {}) do n = n + 1 end
      parts[#parts + 1] = ("%s %s%s"):format(prof, p.rank or "?",
        p.known and (" (" .. n .. (n == 1 and " recipe)" or " recipes)")) or " (recipes not saved)")
    end
    table.sort(parts)
    DEFAULT_CHAT_FRAME:AddMessage(("   %s: %s"):format(key, #parts > 0 and table.concat(parts, ", ") or "no professions"))
  end
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "SKILL_LINES_CHANGED", "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE",
                     "TRADE_SKILL_DATA_SOURCE_CHANGED", "NEW_RECIPE_LEARNED", "CRAFT_SHOW", "CRAFT_UPDATE",
                     "MERCHANT_SHOW" }) do
  pcall(ev.RegisterEvent, ev, e)
end
local pending
local function later(fn)
  if pending then return end
  pending = true
  C_Timer.After(0.5, function() pending = nil fn() end)
end
ev:SetScript("OnEvent", function(_, event)
  if not AHHelperDB then return end
  if event == "PLAYER_LOGIN" then
    charKey = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
    recordSkills()
  elseif not charKey then
    return
  elseif event == "SKILL_LINES_CHANGED" then
    recordSkills()
  elseif event == "CRAFT_SHOW" or event == "CRAFT_UPDATE" then
    later(scanCraft)
  elseif event == "MERCHANT_SHOW" then
    C_Timer.After(1, function() vendorIndex = nil end)  -- AHHelper.lua saves the vendor first
  else
    later(scanTradeSkill)
  end
end)
