-------------------------------------------------------------------------------
-- AH Ledger: what each of your characters carries, for the item tooltips.
--
-- * Bags are saved for every character at login and whenever they change.
-- * The bank is saved when that character opens a bank, and again while it is
--   open. WoW only lets an addon read the bank while it is open, so bank
--   counts are as of the last visit.
--
-- Everything is saved in AHLedgerDB.inv, which WoW shares across all
-- characters on the same WoW account. Read only: nothing here moves an item.
-------------------------------------------------------------------------------

local I = {}
AHLedgerInventory = I

local C = C_Container
local NUM_BAGS = NUM_BAG_SLOTS or 4
local NUM_BANK_BAGS = NUM_BANKBAGSLOTS or 6
local BANK = BANK_CONTAINER or -1

local charKey
local bankOpen = false

local function db()
  AHLedgerDB.inv = AHLedgerDB.inv or {}
  return AHLedgerDB.inv
end

local function mine()
  local t = db()[charKey]
  if not t then t = {} db()[charKey] = t end
  return t
end

local function numSlots(bag)
  if C and C.GetContainerNumSlots then return C.GetContainerNumSlots(bag) or 0 end
  return GetContainerNumSlots and GetContainerNumSlots(bag) or 0
end

-- itemID and stack size in one slot, or nil
local function slotItem(bag, slot)
  if C and C.GetContainerItemInfo then
    local info = C.GetContainerItemInfo(bag, slot)
    if info and info.itemID then return info.itemID, info.stackCount or 1 end
    return nil
  end
  if GetContainerItemInfo then
    local _, count, _, _, _, _, _, _, _, id = GetContainerItemInfo(bag, slot)
    if id then return id, count or 1 end
  end
  return nil
end

local function count(bags)
  local out = {}
  for _, bag in ipairs(bags) do
    for slot = 1, numSlots(bag) do
      local id, n = slotItem(bag, slot)
      if id then out[id] = (out[id] or 0) + n end
    end
  end
  return out
end

local function scanBags()
  local bags = {}
  for b = 0, NUM_BAGS do bags[#bags + 1] = b end
  local t = mine()
  t.bags, t.bagsAt = count(bags), time()
end

local function scanBank()
  if not bankOpen or numSlots(BANK) == 0 then return end   -- never save an unreadable bank as empty
  local bags = { BANK }
  for b = NUM_BAGS + 1, NUM_BAGS + NUM_BANK_BAGS do bags[#bags + 1] = b end
  local t = mine()
  t.bank, t.bankAt = count(bags), time()
end

local function shortName(key)
  return (key:match("^([^%-]+)")) or key
end

-- How many of an item this character has: bags, bank.
function I.here(id)
  local t = charKey and db()[charKey]
  if not t then return 0, 0 end
  return (t.bags and t.bags[id]) or 0, (t.bank and t.bank[id]) or 0
end

-- Every character's count of an item: { {name, bags, bank, isMe}, ... }, most first.
function I.holders(id)
  local list = {}
  if not (AHLedgerDB and AHLedgerDB.inv) then return list end
  for key, t in pairs(AHLedgerDB.inv) do
    local bags = (t.bags and t.bags[id]) or 0
    local bank = (t.bank and t.bank[id]) or 0
    if bags + bank > 0 then
      list[#list + 1] = { shortName(key), bags, bank, key == charKey }
    end
  end
  table.sort(list, function(a, b)
    local x, y = a[2] + a[3], b[2] + b[3]
    if x ~= y then return x > y end
    return a[1] < b[1]
  end)
  return list
end

-- Total held by your other characters.
function I.others(id)
  local n = 0
  for _, h in ipairs(I.holders(id)) do
    if not h[4] then n = n + h[2] + h[3] end
  end
  return n
end

local function where(bags, bank)
  if bags > 0 and bank > 0 then return ("%d (bags %d, bank %d)"):format(bags + bank, bags, bank) end
  if bank > 0 then return ("%d (bank)"):format(bank) end
  return ("%d (bags)"):format(bags)
end

-- One tooltip line: "Owned: Bob 40 (bank), Ann 12 (bags)", or nil.
function I.ownedLine(id)
  local list = I.holders(id)
  if #list == 0 then return nil end
  local parts = {}
  for i, h in ipairs(list) do
    if i > 4 then parts[#parts + 1] = ("+%d more"):format(#list - 4) break end
    parts[#parts + 1] = ("%s %s"):format(h[4] and "you" or h[1], where(h[2], h[3]))
  end
  return "Owned: " .. table.concat(parts, ", ")
end

-- Short "who else has it" text for a reagent line: "Ann 12, Bob 3", or nil.
function I.othersText(id, max)
  local parts = {}
  for _, h in ipairs(I.holders(id)) do
    if not h[4] then
      if #parts >= (max or 2) then parts[#parts + 1] = "..." break end
      parts[#parts + 1] = ("%s %d"):format(h[1], h[2] + h[3])
    end
  end
  if #parts == 0 then return nil end
  return table.concat(parts, ", ")
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED",
  "PLAYERBANKSLOTS_CHANGED", "PLAYERBANKBAGSLOTS_CHANGED" }) do
  pcall(ev.RegisterEvent, ev, e)
end
local pending
local function later()
  if pending then return end
  pending = true
  C_Timer.After(1, function()
    pending = nil
    scanBags()
    scanBank()
  end)
end
ev:SetScript("OnEvent", function(_, event)
  if not AHLedgerDB then return end
  if event == "PLAYER_LOGIN" then
    charKey = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
    C_Timer.After(2, scanBags)   -- bag contents settle a moment after login
  elseif not charKey then
    return
  elseif event == "BANKFRAME_OPENED" then
    bankOpen = true
    scanBank()
    later()
  elseif event == "BANKFRAME_CLOSED" then
    bankOpen = false
  else
    later()
  end
end)
