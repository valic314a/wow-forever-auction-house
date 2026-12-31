-------------------------------------------------------------------------------
-- AH Ledger market view: shows the AI server's prices, trends, forecasts and
-- crafting profit in item tooltips and in a panel beside the auction house.
--
-- The numbers come from AHLedgerPrices.lua, which the gaming PC's sync tool
-- downloads from the AI server. The game reads that file only at login or /reload.
-- Prices from your own Scan AH clicks and searches this session are shown
-- too when they are newer.
--
-- Read only: this file never buys, posts or scans. Clicking a craft in the
-- panel only fills in the AH search box and searches, like typing it yourself.
-------------------------------------------------------------------------------

AHLedgerLive = AHLedgerLive or { scanAt = 0, scanMin = {}, seen = {} }
local Live = AHLedgerLive
local M = {}
AHLedgerMarket = M

local P              -- AHLedgerPrices, checked at login
-- Newer clients (WoW Forever included) moved GetItemInfo into C_Item.
local GetItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
local cache = {}     -- itemID -> unpacked price row
local FIELDS = { "min", "p10", "med", "qty", "minTyp", "p10Typ", "soldDay", "fc", "fcLo", "fcHi" }

local function out(text)
  DEFAULT_CHAT_FRAME:AddMessage("|cff33ccffAH Ledger:|r " .. text)
end

local function commas(n)
  local s = tostring(math.floor(n or 0))
  local r = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (r:gsub("^,", ""):gsub("^%-,", "-"))
end

-- 1234567 -> "123g 45s"; small amounts keep copper
local function coin(c)
  if not c then return "?" end
  local neg = c < 0
  c = math.floor(math.abs(c) + 0.5)
  local g, s, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  local t
  if g >= 100 then t = commas(g) .. "|cffffd700g|r"
  elseif g > 0 then t = s > 0 and ("%d|cffffd700g|r %d|cffc7c7cfs|r"):format(g, s) or ("%d|cffffd700g|r"):format(g)
  elseif s > 0 then t = k > 0 and ("%d|cffc7c7cfs|r %d|cffeda55fc|r"):format(s, k) or ("%d|cffc7c7cfs|r"):format(s)
  else t = ("%d|cffeda55fc|r"):format(k) end
  return neg and ("-" .. t) or t
end
M.coin = coin

local function ago(t)
  local d = time() - (t or 0)
  if d < 0 then d = 0 end
  if d < 90 then return "just now" end
  if d < 3600 then return ("%d min ago"):format(math.floor(d / 60 + 0.5)) end
  if d < 48 * 3600 then return ("%.1f h ago"):format(d / 3600) end
  return ("%d days ago"):format(math.floor(d / 86400))
end

local function itemIdFrom(link)
  if type(link) == "number" then return link end
  return link and tonumber(link:match("item:(%d+)")) or nil
end

local function row(id)
  if not (P and P.p and id) then return nil end
  local r = cache[id]
  if r ~= nil then return r or nil end
  local s = P.p[id]
  if not s then cache[id] = false return nil end
  r = {}
  local i = 1
  for v in (s .. ","):gmatch("([^,]*),") do
    r[FIELDS[i]] = tonumber(v)
    i = i + 1
  end
  cache[id] = r
  return r
end
M.row = row

-- Blackwater prices for the same item: {min, minTyp, soldDay, qty}, or nil.
local bwCache = {}
local function bwRow(id)
  if not (P and P.bw and id) then return nil end
  local r = bwCache[id]
  if r ~= nil then return r or nil end
  local s = P.bw[id]
  if not s then bwCache[id] = false return nil end
  local f = {}
  for v in (s .. ","):gmatch("([^,]*),") do f[#f + 1] = tonumber(v) or false end
  r = { min = f[1] or nil, minTyp = f[2] or nil, soldDay = f[3] or nil, qty = f[4] or 0 }
  bwCache[id] = r
  return r
end
M.bwRow = bwRow

local function craft(id)
  local c = P and P.c and P.c[id]
  if not c then return nil end
  return { cost = c[1], sell = c[2], profit = c[3], margin = c[4], soldDay = c[5], perDay = c[6],
           outQty = c[7], cooldown = c[8], recipe = c[9], profession = c[10] }
end
M.craft = craft

-- The panel's list: the best crafts by profit per day that this character's level can use.
-- An item's level is its required level, or its item level when nothing is required.
-- Crafts with no level at all are left out, so high-end ones can't slip through.
-- Price files from before 1.4.5 have no levels, so their fixed top list is used unchanged.
local function topCrafts()
  if not (P and P.c and P.lv) then return P and P.top or {}, nil end
  local level = UnitLevel and UnitLevel("player") or 0
  local list = {}
  for id, c in pairs(P.c) do
    if (c[3] or 0) > 0 and not c[8] and (c[5] or 0) >= 1 and P.lv[id] and P.lv[id] <= level then
      list[#list + 1] = id
    end
  end
  table.sort(list, function(a, b)
    local x, y = P.c[a][6] or 0, P.c[b][6] or 0
    if x ~= y then return x > y end
    return a < b
  end)
  return list, level
end
M.topCrafts = topCrafts

-- The freshest price you saw yourself in game (scan or search), if newer than the AI server's.
local function ownPrice(id)
  local best, at, src
  local s = Live.seen[id]
  if s then best, at, src = s[1], s[2], "your search" end
  if Live.scanMin[id] and Live.scanAt > (at or 0) then best, at, src = Live.scanMin[id], Live.scanAt, "your scan" end
  if best and P and at <= (P.snapshot or 0) then return nil end
  return best, at, src
end

-- Reagents for the recipe behind c[id]: { {id, qty, unitCost, vendor}, ... } for one craft, or nil.
local function reagents(id)
  local s = P and P.rg and P.rg[id]
  if not s then return nil end
  local list = {}
  for part in s:gmatch("[^;]+") do
    local rid, qty, total, vend = part:match("^(%d+):(%d+):(%d+):(%d)$")
    rid, qty, total = tonumber(rid), tonumber(qty), tonumber(total)
    if rid and qty and qty > 0 then
      list[#list + 1] = { rid, qty, (total or 0) / qty, vend == "1" }
    end
  end
  return #list > 0 and list or nil
end
M.reagents = reagents

local function nameOf(id)
  local n = GetItemInfo and GetItemInfo(id)
  if not n and C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
  return n or ("item " .. id)
end

-- Buy the finished item, or make it? Prices are for one craft (outQty items).
-- "Make" counts every reagent at what it costs now. "With what you have" counts
-- only the reagents you'd still have to buy, after this character's bags and bank.
local function buyOrMake(id, r, own, c, add)
  local list = reagents(id)
  if not list then return end
  local Inv = AHLedgerInventory
  local outQty = (c.outQty and c.outQty > 0) and c.outQty or 1
  local each = own or (r and r.min)
  local make, spend, haveAny = 0, 0, false
  for _, g in ipairs(list) do
    local need, unit = g[2], g[3]
    local bags, bank = 0, 0
    if Inv then bags, bank = Inv.here(g[1]) end
    local have = bags + bank
    if have > 0 then haveAny = true end
    make = make + need * unit
    spend = spend + math.max(0, need - have) * unit
    g[5] = have
  end
  local per = outQty ~= 1 and (" for %s"):format(outQty % 1 == 0 and ("%d"):format(outQty) or ("%.1f"):format(outQty)) or ""
  add(("Buy or make%s:"):format(per), 1, 0.82, 0)
  if each then
    local buy = each * outQty
    add(("  Buy finished %s, make %s"):format(coin(buy), coin(make)), 1, 1, 1)
    local diff = buy - make
    if diff > buy * 0.02 then add(("  Making saves %s"):format(coin(diff)), 0.3, 1, 0.3)
    elseif -diff > buy * 0.02 then add(("  Buying saves %s"):format(coin(-diff)), 1, 0.5, 0.5)
    else add("  About the same either way", 0.85, 0.85, 0.85) end
  else
    add(("  Make %s (not listed, so nothing to compare)"):format(coin(make)), 1, 1, 1)
  end
  if haveAny then
    if spend <= 0 then
      add("  You have every reagent here: nothing more to buy", 0.3, 1, 0.3)
    else
      add(("  With what you have here: %s more to buy"):format(coin(spend)), 0.6, 0.8, 1)
    end
  end
  for i, g in ipairs(list) do
    if i > 6 then add(("  ...and %d more reagents"):format(#list - 6), 0.7, 0.7, 0.7) break end
    local t = ("  %dx %s%s: "):format(g[2], nameOf(g[1]), g[4] and " (vendor)" or "")
    if g[5] >= g[2] then
      t = t .. ("have %d"):format(g[5])
    elseif g[5] > 0 then
      t = t .. ("have %d, buy %d at %s"):format(g[5], g[2] - g[5], coin(g[3]))
    else
      t = t .. ("buy at %s"):format(coin(g[3]))
    end
    local alts = Inv and Inv.othersText(g[1])
    if alts and g[5] < g[2] then t = t .. "  |cff99ccff(" .. alts .. ")|r" end
    add(t, 0.85, 0.85, 0.85)
  end
end

-- Lines describing one item, as {text, r, g, b}
local function describe(id, tt, data)
  local lines = {}
  local function add(t, r, g, b) lines[#lines + 1] = { t, r or 1, g or 1, b or 1 } end
  local r = row(id)
  local own, ownAt, ownSrc = ownPrice(id)
  local c = craft(id)
  local Kn = AHLedgerKnown
  local vendor = Kn and Kn.vendorFor(id)
  local recipe = Kn and Kn.recipeLines(id, tt, data)
  -- Blizzard's list price for recipes; it doesn't say whether any vendor sells it
  local PR = _G.AHLedgerPrices
  local listed = not vendor and PR and PR.vb and PR.vb[id]
  local bw = bwRow(id)
  local owned = AHLedgerInventory and AHLedgerInventory.ownedLine(id)
  if not r and not own and not c and not vendor and not recipe and not listed and not bw and not owned then
    return lines
  end

  if r then
    if r.min then
      add(("Now %s each, %s listed"):format(coin(r.min), commas(r.qty or 0)))
    else
      add("Not listed at the last snapshot", 0.7, 0.7, 0.7)
    end
    if r.minTyp then
      local t = ("Typical %s"):format(coin(r.minTyp))
      if r.soldDay and r.soldDay > 0 then t = t .. ("   ~%s sold/day (est.)"):format(commas(r.soldDay)) end
      add(t, 0.85, 0.85, 0.85)
      -- judge spikes on the 10th percentile, which one cheap or silly listing can't move
      local now, typ = r.p10 or r.min, r.p10Typ or r.minTyp
      if now and typ and typ > 0 then
        local x = now / typ
        if x >= 2 then add(("Price is %.1fx typical, likely a spike"):format(x), 1, 0.35, 0.35)
        elseif x <= 0.6 then add(("Price is %d%% below typical"):format(math.floor((1 - x) * 100 + 0.5)), 0.3, 1, 0.3) end
      end
    end
    if r.fc then
      add(("24h forecast ~%s  (%s to %s)"):format(coin(r.fc), coin(r.fcLo), coin(r.fcHi)), 0.6, 0.8, 1)
    end
  end
  if bw then
    local name = P.bwName ~= "" and P.bwName or "Blackwater"
    local t = bw.min and ("%s: now %s each, %s listed"):format(name, coin(bw.min), commas(bw.qty or 0))
      or ("%s: not listed at the last snapshot"):format(name)
    if bw.minTyp then t = t .. (", typical %s"):format(coin(bw.minTyp)) end
    add(t, 0.6, 0.8, 1)
    local here = own or (r and r.min)
    if here and bw.min and here > 0 then
      local cut, bwCut = P.cut or 0.05, P.bwCut or 0.15
      local netHere, netBw = here * (1 - cut), bw.min * (1 - bwCut)
      local pctCut = math.floor(bwCut * 100 + 0.5)
      if bw.min < here * 0.95 then
        add(("Buy on Blackwater: %d%% cheaper"):format(math.floor((1 - bw.min / here) * 100 + 0.5)), 0.3, 1, 0.3)
      elseif netBw > netHere * 1.05 then
        add(("Sell on Blackwater: %d%% more after its %d%% cut"):format(
          math.floor((netBw / netHere - 1) * 100 + 0.5), pctCut), 0.3, 1, 0.3)
      elseif bw.min > here and netBw < netHere then
        add(("Blackwater lists higher, but its %d%% cut leaves less"):format(pctCut), 0.85, 0.85, 0.85)
      elseif bw.min > here then
        add("About the same on both after their cuts", 0.85, 0.85, 0.85)
      end
    end
  end
  if own then
    add(("%s %s: %s each"):format(ownSrc == "your scan" and "Your scan" or "Your search", ago(ownAt), coin(own)),
      1, 0.82, 0)
  end
  if vendor then
    local t = ("Vendor %s (%s) sells it for %s each%s"):format(vendor.name or "?", vendor.zone or "?", coin(vendor.unit),
      vendor.limited and ", limited supply" or "")
    add(t, 0.85, 0.85, 0.85)
    local ah = own or (r and r.min)
    if ah and vendor.unit > 0 then
      local x = ah / vendor.unit
      if x > 1.05 then add(("AH is %.1fx the vendor price: buy from the vendor"):format(x), 1, 0.5, 0.5)
      elseif x < 0.95 then add(("AH is %d%% cheaper than the vendor"):format(math.floor((1 - x) * 100 + 0.5)), 0.3, 1, 0.3)
      else add("AH and vendor price are about the same", 0.85, 0.85, 0.85) end
    end
  end
  if listed and listed > 0 then
    add(("Costs %s to buy from a vendor, if one sells it (check Wowhead)"):format(coin(listed)), 0.85, 0.85, 0.85)
    local ah = own or (r and r.min)
    if ah then
      local x = ah / listed
      if x > 1.05 then add(("AH is %.1fx that vendor cost"):format(x), 1, 0.5, 0.5)
      elseif x < 0.95 then add(("AH is %d%% below that vendor cost"):format(math.floor((1 - x) * 100 + 0.5)), 0.3, 1, 0.3)
      else add("AH is about the same as that vendor cost", 0.85, 0.85, 0.85) end
    end
  end
  if c then
    local t = ("Craft: reagents %s, sells %s, profit %s"):format(coin(c.cost), coin(c.sell), coin(c.profit))
    if c.profit > 0 then add(t, 0.3, 1, 0.3) else add(t, 1, 0.5, 0.5) end
    if c.cooldown then add("  (cooldown recipe)", 0.7, 0.7, 0.7) end
    buyOrMake(id, r, own, c, add)
  end
  for _, l in ipairs(recipe or {}) do add(l[1], l[2], l[3], l[4]) end
  if owned then add(owned, 0.6, 0.8, 1) end
  return lines
end
M.describe = describe

local function header()
  if not P or not P.p then return "AH Ledger (no AI prices: run sync option 7, then /reload)" end
  return ("AH Ledger, %s, %s"):format(P.houseName or "?", ago(P.snapshot))
end

-------------------------------------------------------------------------------
-- Tooltips
-------------------------------------------------------------------------------

local function addToTooltip(tt, id, data)
  if not id or not tt or not tt.AddLine then return end
  local lines = describe(id, tt, data)
  if #lines == 0 then return end
  tt:AddLine(" ")
  tt:AddLine(header(), 0.2, 0.8, 1)
  for _, l in ipairs(lines) do tt:AddLine(l[1], l[2], l[3], l[4]) end
  tt:Show()
end

local function hookTooltips()
  if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
      local id = data and data.id
      if not id and tt.GetItem then id = itemIdFrom(select(2, tt:GetItem())) end
      addToTooltip(tt, id, data)
    end)
    return
  end
  local function onSet(tt)
    local _, link = tt:GetItem()
    addToTooltip(tt, itemIdFrom(link))
  end
  for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
    if tt and tt.HookScript then tt:HookScript("OnTooltipSetItem", onSet) end
  end
end

-------------------------------------------------------------------------------
-- Auction house panel: freshness and the best crafts right now
-------------------------------------------------------------------------------

local panel, toggle
local ROWS = 16

local function itemName(id)
  local name = GetItemInfo and GetItemInfo(id)
  if not name and C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
  return name
end

local function searchFor(id)
  local name = itemName(id)
  local bar = AuctionHouseFrame and AuctionHouseFrame.SearchBar
  if not (name and bar and bar.SearchBox) then
    out("that item's name isn't loaded yet; hover it once and click again.")
    return
  end
  bar.SearchBox:SetText(name)
  if bar.StartSearch then pcall(bar.StartSearch, bar) end
end

local function refreshPanel()
  if not panel or not panel:IsShown() then return end
  if not P then
    panel.title:SetText("AI market")
    panel.info:SetText("No AI prices loaded. Run the sync tool on this PC, then type /reload.")
    for i = 1, ROWS do panel.rows[i]:Hide() end
    return
  end
  panel.title:SetText(("AI market, %s"):format(P.houseName or "?"))
  local age = time() - (P.snapshot or 0)
  local info = ("Prices from %s. %s items, %s crafts."):format(ago(P.snapshot), commas(P.itemCount or 0),
    commas(P.craftCount or 0))
  if age > 3 * 3600 then info = "|cffff5555" .. info .. " Run the sync tool and /reload for newer ones.|r" end
  panel.info:SetText(info)
  local top, level = topCrafts()
  panel.sub:SetText(level and ("Best crafts up to level %d (click to search)"):format(level)
    or "Best crafts by profit per day (click to search)")
  for i = 1, ROWS do
    local b = panel.rows[i]
    local id = top[i]
    if id then
      local c = craft(id)
      b.id = id
      b.name:SetText(itemName(id) or ("item " .. id))
      b.value:SetText(("%s  |cffaaaaaa%s/day|r"):format(coin(c and c.profit or 0), commas(c and c.soldDay or 0)))
      b:Show()
    else
      b:Hide()
    end
  end
end
M.refreshPanel = refreshPanel

local function createPanel()
  if panel or not AuctionHouseFrame then return end
  panel = CreateFrame("Frame", "AHLedgerMarketPanel", AuctionHouseFrame, BackdropTemplateMixin and "BackdropTemplate" or nil)
  panel:SetSize(270, 60 + ROWS * 22)
  panel:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 4, 0)
  if panel.SetBackdrop then
    panel:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 14,
      insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    panel:SetBackdropColor(0, 0, 0, 0.85)
  end
  panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  panel.title:SetPoint("TOPLEFT", 10, -10)
  panel.info = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  panel.info:SetPoint("TOPLEFT", 10, -28)
  panel.info:SetWidth(250)
  panel.info:SetJustifyH("LEFT")
  local sub = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  sub:SetPoint("TOPLEFT", 10, -54)
  sub:SetText("Best crafts by profit per day (click to search)")
  panel.sub = sub
  panel.rows = {}
  for i = 1, ROWS do
    local b = CreateFrame("Button", nil, panel)
    b:SetSize(250, 20)
    b:SetPoint("TOPLEFT", 10, -50 - i * 22)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    b.name = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.name:SetPoint("LEFT", 2, 0)
    b.name:SetWidth(140)
    b.name:SetJustifyH("LEFT")
    b.value = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.value:SetPoint("RIGHT", -2, 0)
    b:SetScript("OnClick", function(self) if self.id then searchFor(self.id) end end)
    b:SetScript("OnEnter", function(self)
      if not self.id then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetItemByID(self.id)
      local c = craft(self.id)
      if c then
        GameTooltip:AddLine(("Recipe: %s (%s), %d%% margin, ~%s profit/day"):format(c.recipe, c.profession,
          c.margin or 0, coin(c.perDay or 0)), 1, 1, 1, true)
      end
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    panel.rows[i] = b
  end
  panel:SetScript("OnShow", refreshPanel)

  toggle = CreateFrame("Button", "AHLedgerMarketButton", AuctionHouseFrame, "UIPanelButtonTemplate")
  toggle:SetSize(80, 22)
  local anchor = _G.AHLedgerScanButton
  if anchor then toggle:SetPoint("RIGHT", anchor, "LEFT", -4, 0)
  else toggle:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "TOPRIGHT", -128, 2) end
  toggle:SetText("Market")
  toggle:SetScript("OnClick", function() M.togglePanel() end)

  local show = not (AHLedgerDB and AHLedgerDB.settings and AHLedgerDB.settings.hideMarket)
  panel:SetShown(show)
end

function M.togglePanel()
  if not panel then createPanel() end
  if not panel then out("open the auction house first.") return end
  panel:SetShown(not panel:IsShown())
  if AHLedgerDB and AHLedgerDB.settings then AHLedgerDB.settings.hideMarket = not panel:IsShown() end
end

-------------------------------------------------------------------------------
-- Reuse your last saved full scan (if recent) for the "Your scan" line
-------------------------------------------------------------------------------

local function loadSavedScan()
  local scans = AHLedgerDB and AHLedgerDB.scans
  local rec = scans and scans[#scans]
  if not (rec and rec.data and rec.ts) or time() - rec.ts > 3 * 3600 or Live.scanAt >= rec.ts then return end
  local mins, data = {}, rec.data
  local co = coroutine.create(function()
    local n = 0
    for sid, scount, sbuyout in data:gmatch("(%d+),(%d+),(%d+),[^\n]*") do
      local id, count, buyout = tonumber(sid), tonumber(scount), tonumber(sbuyout)
      if buyout > 0 and count > 0 then
        local u = buyout / count
        if not mins[id] or u < mins[id] then mins[id] = u end
      end
      n = n + 1
      if n % 20000 == 0 then coroutine.yield() end
    end
  end)
  local function step()
    local ok, err = coroutine.resume(co)
    if not ok then return end
    if coroutine.status(co) == "dead" then
      if Live.scanAt < rec.ts then Live.scanMin, Live.scanAt = mins, rec.ts end
    else
      C_Timer.After(0, step)
    end
  end
  step()
end

-------------------------------------------------------------------------------
-- Chat command and events
-------------------------------------------------------------------------------

function M.command(arg)
  arg = arg or ""
  local id = itemIdFrom(arg) or tonumber(arg)
  if not id and arg ~= "" and GetItemInfo then id = itemIdFrom(select(2, GetItemInfo(arg))) end
  if not id then
    out("usage: /ahl price <shift-click an item, or its id or name>")
    return
  end
  local lines = describe(id)
  if #lines == 0 then out(("no AI data for %s."):format(itemName(id) or ("item " .. id))) return end
  out(("%s, %s"):format(itemName(id) or ("item " .. id), header()))
  for _, l in ipairs(lines) do
    DEFAULT_CHAT_FRAME:AddMessage("   " .. l[1], l[2], l[3], l[4])
  end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
ev:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_LOGIN" then
    P = type(AHLedgerPrices) == "table" and AHLedgerPrices.p and AHLedgerPrices or nil
    if P then
      local items, crafts = 0, 0
      for _ in pairs(P.p) do items = items + 1 end
      for _ in pairs(P.c or {}) do crafts = crafts + 1 end
      P.itemCount, P.craftCount = items, crafts
      out(("AI prices loaded: %s items, %s crafts, %s (%s)."):format(commas(items), commas(crafts),
        P.houseName or "?", ago(P.snapshot)))
    else
      out("no AI prices yet. Run the sync tool on this PC, then /reload.")
    end
    hookTooltips()
    C_Timer.After(5, loadSavedScan)
  elseif event == "AUCTION_HOUSE_SHOW" then
    if AHLedgerKnown then AHLedgerKnown.rebuildVendors() end
    createPanel()
    refreshPanel()
    if P and time() - (P.snapshot or 0) > 3 * 3600 then
      out(("AI prices are from %s. Run the sync tool and /reload for fresh ones."):format(ago(P.snapshot)))
    end
  elseif event == "GET_ITEM_INFO_RECEIVED" then
    if panel and panel:IsShown() and not M.pendingRefresh then
      M.pendingRefresh = true
      C_Timer.After(0.3, function() M.pendingRefresh = nil refreshPanel() end)
    end
  end
end)
