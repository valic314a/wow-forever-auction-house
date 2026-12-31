-------------------------------------------------------------------------------
-- AH Helper 1.0.0: item tooltips and the panel beside the auction house. (file version 1.0.0)
--
-- Read only: this file never buys, posts or scans. Clicking a craft in the
-- panel only fills in the AH search box and searches, like typing it yourself.
-------------------------------------------------------------------------------

local _, ns = ...
local M = {}
ns.Market = M
local P, K, Crafts = ns.Prices, ns.Known, ns.Crafts
local coin, commas, ago, itemName = ns.coin, ns.commas, ns.ago, ns.itemName
local STALE = 3 * 3600

-- Lines describing one item, as {text, r, g, b}
local function describe(id, tt, data)
  local lines = {}
  local function add(t, r, g, b) lines[#lines + 1] = { t, r or 1, g or 1, b or 1 } end
  local home, neutral = P.homeKey(), P.neutralKey()
  local r = P.info(home, id)
  local bw = P.info(neutral, id)
  local vendor = K.vendorFor(id)
  local standard = not vendor and K.standardVendorPrice(id)
  local recipe = K.recipeLines(id, tt, data)
  -- Blizzard's list price for recipes; it doesn't say whether any vendor sells it
  local listed = not vendor and AHHelperRecipes and AHHelperRecipes.vb and AHHelperRecipes.vb[id]
  local here = r and r.min

  if r then
    if r.min then
      add(("Now %s each, %s listed%s"):format(coin(r.min), commas(r.qty),
        r.src == "search" and (" (your search, " .. ago(r.at) .. ")") or ""))
    else
      add("Not listed at your last scan", 0.7, 0.7, 0.7)
    end
    if r.minTyp and r.samples >= 2 then
      local t = ("Typical %s"):format(coin(r.minTyp))
      if r.soldDay and r.soldDay >= 0.5 then t = t .. ("   ~%s sold/day (est.)"):format(commas(r.soldDay + 0.5)) end
      add(t, 0.85, 0.85, 0.85)
      -- judge spikes on the 10th percentile, which one cheap or silly listing can't move
      local cur, typ = r.p10 or r.min, r.p10Typ or r.minTyp
      if r.src == "search" and r.min and r.min > (cur or 0) then cur = r.min end
      if r.reliable and r.min and cur and typ and typ > 0 then
        local x = cur / typ
        if x >= 2 then add(("Price is %.1fx typical, likely a spike"):format(x), 1, 0.35, 0.35)
        elseif x <= 0.6 then add(("Price is %d%% below typical"):format(math.floor((1 - x) * 100 + 0.5)), 0.3, 1, 0.3) end
      end
    end
    if r.fc then
      add(("24h forecast ~%s  (%s to %s)"):format(coin(r.fc), coin(r.fcLo), coin(r.fcHi)), 0.6, 0.8, 1)
    end
  end

  if bw then
    local t = bw.min and ("Blackwater: now %s each, %s listed"):format(coin(bw.min), commas(bw.qty))
      or "Blackwater: not listed at your last scan there"
    if bw.minTyp and bw.samples >= 2 then t = t .. (", typical %s"):format(coin(bw.minTyp)) end
    add(t .. " (" .. ago(bw.at) .. ")", 0.6, 0.8, 1)
    if here and here > 0 and bw.min then
      local netHere, netBw = here * (1 - P.HOME_CUT), bw.min * (1 - P.NEUTRAL_CUT)
      local pctCut = math.floor(P.NEUTRAL_CUT * 100 + 0.5)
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

  local function compare(unit, what, cheaperAdvice)
    if not (here and unit > 0) then return end
    local x = here / unit
    if x > 1.05 then add(("AH is %.1fx %s%s"):format(x, what, cheaperAdvice), 1, 0.5, 0.5)
    elseif x < 0.95 then add(("AH is %d%% below %s"):format(math.floor((1 - x) * 100 + 0.5), what), 0.3, 1, 0.3)
    else add(("AH is about the same as %s"):format(what), 0.85, 0.85, 0.85) end
  end
  if vendor then
    add(("Vendor %s (%s) sells it for %s each%s"):format(vendor.name or "?", vendor.zone or "?", coin(vendor.unit),
      vendor.limited and ", limited supply" or ""), 0.85, 0.85, 0.85)
    compare(vendor.unit, "the vendor price", ": buy from the vendor")
  elseif standard then
    add(("Trade goods vendors usually sell it for %s each"):format(coin(standard)), 0.85, 0.85, 0.85)
    compare(standard, "the vendor price", ": buy from a vendor")
  elseif listed and listed > 0 then
    add(("Costs %s to buy from a vendor, if one sells it (check Wowhead)"):format(coin(listed)), 0.85, 0.85, 0.85)
    compare(listed, "that vendor cost", "")
  end

  -- Nothing to say about crafting until this house has been scanned
  local m = P.market(home)
  local c = m and m.scanAt > 0 and Crafts.best(home, id, r)
  if c then
    if c.profit then
      local t = ("Craft: reagents %s, sells %s, profit %s"):format(coin(c.cost), coin(c.sell), coin(c.profit))
      if c.yield ~= 1 then t = t .. (" (makes %s)"):format(c.yield % 1 == 0 and c.yield or ("%.1f on average"):format(c.yield)) end
      if c.profit > 0 then add(t, 0.3, 1, 0.3) else add(t, 1, 0.5, 0.5) end
      if c.usedTypical == "spike" then add("  (sale figured at the typical price; now looks like a spike)", 0.7, 0.7, 0.7)
      elseif c.usedTypical then add("  (sale figured at the typical price; none are listed)", 0.7, 0.7, 0.7) end
    elseif c.cost then
      add(("Craft: reagents %s, no sale price yet"):format(coin(c.cost)), 0.7, 0.7, 0.7)
    else
      add(("Craft: not enough %s for sale to price it"):format(itemName(c.missing[1]) or "of one reagent"), 0.7, 0.7, 0.7)
    end
    if c.cooldown then add("  (cooldown recipe)", 0.7, 0.7, 0.7) end
  end

  local own = ns.ownSales(ns.GetItemInfo and ns.GetItemInfo(id))
  if own then
    local parts = {}
    if own.sold > 0 then parts[1] = ("sold %s at %s each"):format(commas(own.sold), coin(own.copper / own.sold)) end
    if own.expired > 0 then parts[#parts + 1] = ns.plural(own.expired, "auction") .. " expired" end
    add("You, last 30 days: " .. table.concat(parts, ", "), 1, 0.82, 0)
  end
  for _, l in ipairs(recipe or {}) do add(l[1], l[2], l[3], l[4]) end
  return lines
end
M.describe = describe

local function header()
  local key = P.homeKey()
  local m = P.market(key)
  if not m or m.scanAt == 0 then return "AH Helper (not scanned yet: click Scan AH at the auction house)" end
  return ("AH Helper, %s, scanned %s"):format(P.houseName(key), ago(m.scanAt))
end

-------------------------------------------------------------------------------
-- Tooltips
-------------------------------------------------------------------------------

local warned
local function addToTooltip(tt, id, data)
  if not id or not tt or not tt.AddLine then return end
  if issecretvalue and issecretvalue(id) then return end  -- hidden by the game in combat
  if not AHHelperDB then return end
  local ok, lines = pcall(describe, id, tt, data)
  if not ok then
    if not warned then warned = true ns.msg("tooltip error: " .. tostring(lines)) end
    return
  end
  if #lines == 0 then return end
  tt:AddLine(" ")
  tt:AddLine(header(), 0.4, 0.87, 0.53)
  for _, l in ipairs(lines) do tt:AddLine(l[1], l[2], l[3], l[4]) end
  tt:Show()
end

local function hookTooltips()
  if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
      local id = data and data.id
      if not id and tt.GetItem then id = ns.itemIdFrom(select(2, tt:GetItem())) end
      addToTooltip(tt, id, data)
    end)
    return
  end
  local function onSet(tt)
    local _, link = tt:GetItem()
    addToTooltip(tt, ns.itemIdFrom(link))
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

local function searchFor(id)
  local name = itemName(id)
  local bar = AuctionHouseFrame and AuctionHouseFrame.SearchBar
  if not (name and bar and bar.SearchBox) then
    ns.msg("that item's name isn't loaded yet; hover it once and click again.")
    return
  end
  bar.SearchBox:SetText(name)
  if bar.StartSearch then pcall(bar.StartSearch, bar) end
end

local function fillRows(list)
  local salesKnown = Crafts.cache.salesKnown
  for i = 1, ROWS do
    local b, c = panel.rows[i], list[i]
    if c then
      b.id, b.craft = c.item, c
      b.name:SetText(itemName(c.item) or ("item " .. c.item))
      b.value:SetText(("%s  |cffaaaaaa%s|r"):format(coin(c.profit),
        salesKnown and (commas(c.soldDay) .. "/day") or (commas(c.qty) .. " listed")))
      b:Show()
    else
      b.id, b.craft = nil, nil
      b:Hide()
    end
  end
end

local function refreshPanel()
  if not panel or not panel:IsShown() then return end
  local key = P.homeKey()
  local m = P.market(key)
  panel.title:SetText(("AH Helper, %s"):format(P.houseName(key)))
  if not m or m.scanAt == 0 then
    panel.info:SetText("No prices yet. Click Scan AH above the auction window.")
    panel.sub:SetText("")
    fillRows({})
    return
  end
  local level = UnitLevel("player") or 0
  Crafts.top(key, level, function(list)
    if not panel:IsShown() then return end
    local info = ("Scanned %s. %s crafts priced."):format(ago(m.scanAt), commas(Crafts.cache.crafts))
    if time() - m.scanAt > STALE then info = "|cffff5555" .. info .. " Scan again for fresh prices.|r" end
    panel.info:SetText(info)
    panel.sub:SetText(Crafts.cache.salesKnown and ("Best crafts per day up to level %d (click to search)"):format(level)
      or ("Best crafts up to level %d (sales not known yet)"):format(level))
    fillRows(list)
  end)
end

-- Several price updates can arrive at once; refresh at most twice a second.
local queued
function M.refreshPanel()
  if queued or not panel or not panel:IsShown() then return end
  queued = true
  C_Timer.After(0.5, function() queued = nil refreshPanel() end)
end

local function createPanel()
  if panel or not AuctionHouseFrame then return end
  panel = CreateFrame("Frame", "AHHelperMarketPanel", AuctionHouseFrame, BackdropTemplateMixin and "BackdropTemplate" or nil)
  panel:SetSize(270, 60 + ROWS * 22)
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
  panel.sub = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  panel.sub:SetPoint("TOPLEFT", 10, -54)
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
      local c = self.craft
      if not c then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetItemByID(self.id)
      GameTooltip:AddLine(("Recipe: %s (%s), %d%% margin%s"):format(c.recipe, c.profession, c.margin,
        c.perDay and (", ~%s profit/day"):format(coin(c.perDay)) or ""), 1, 1, 1, true)
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    panel.rows[i] = b
  end
  panel:SetScript("OnShow", refreshPanel)

  toggle = CreateFrame("Button", "AHHelperMarketButton", AuctionHouseFrame, "UIPanelButtonTemplate")
  toggle:SetSize(80, 22)
  if ns.scanButton then toggle:SetPoint("RIGHT", ns.scanButton, "LEFT", -4, 0)
  else toggle:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "TOPRIGHT", -128, 2) end
  toggle:SetText("Crafts")
  toggle:SetScript("OnClick", function() M.togglePanel() end)

  panel:SetShown(not AHHelperDB.settings.hideMarket)
end

-- Beside the auction house, or beside AH Ledger's panel when that is showing.
local function placePanel()
  local other = _G.AHLedgerMarketPanel
  local anchor = other and other.IsShown and other:IsShown() and other or AuctionHouseFrame
  panel:ClearAllPoints()
  panel:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 4, 0)
end

function M.open()
  createPanel()
  if not panel then return end
  placePanel()
  refreshPanel()
end

function M.togglePanel()
  if not panel then createPanel() end
  if not panel then ns.msg("open the auction house first.") return end
  placePanel()
  panel:SetShown(not panel:IsShown())
  AHHelperDB.settings.hideMarket = not panel:IsShown()
end

-------------------------------------------------------------------------------
-- Chat command and events
-------------------------------------------------------------------------------

function M.command(arg)
  arg = arg or ""
  local id = ns.itemIdFrom(arg) or tonumber(arg)
  if not id and arg ~= "" and ns.GetItemInfo then id = ns.itemIdFrom((select(2, ns.GetItemInfo(arg)))) end
  if not id then
    ns.msg("usage: /ahh price <shift-click an item, or its id or name>")
    return
  end
  local name = itemName(id) or ("item " .. id)
  local lines = describe(id)
  if #lines == 0 then ns.msg(("nothing saved for %s yet."):format(name)) return end
  ns.msg(("%s. %s"):format(name, header()))
  for _, l in ipairs(lines) do
    DEFAULT_CHAT_FRAME:AddMessage("   " .. l[1], l[2], l[3], l[4])
  end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
ev:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_LOGIN" then
    hookTooltips()
    local m = P.market(P.homeKey())
    if m and m.scanAt > 0 then
      ns.msg(("prices for %s from %s. /ahh for help."):format(P.houseName(P.homeKey()), ago(m.scanAt)))
    else
      ns.msg("ready. Open the auction house and click Scan AH to load prices. /ahh for help.")
    end
  else
    M.refreshPanel()
  end
end)
