-------------------------------------------------------------------------------
-- AH Helper 1.0.0: recorder, full scan and chat commands. (file version 1.0.0)
--
-- A standalone fork of AH Ledger. It watches what the game already shows you:
--   * Full AH scans, one per click of "Scan AH" (the game allows one every 15 minutes)
--   * Searches YOU run (browse lists, order books, item listings)
--   * Auction mail, your postings and purchases
--   * Vendor price lists when you open a merchant
--
-- It never searches, buys, posts, cancels or scans on its own, and it needs nothing
-- outside the game. The game saves the data at logout or /reload in
-- WTF\Account\<ACCOUNT>\SavedVariables\AHHelper.lua.
-------------------------------------------------------------------------------

local ADDON_NAME, ns = ...
local P, K, Crafts = ns.Prices, ns.Known, ns.Crafts
local msg, commas, plural, coin = ns.msg, ns.commas, ns.plural, ns.coin
local itemIdFromLink = ns.itemIdFrom
local SCHEMA = 1
local SCAN_COOLDOWN = 15 * 60   -- the game's limit on full scans

local db                 -- AHHelperDB
local charKey            -- "Name-Realm"
local context = {}       -- the auction house you're standing at: name, npc id, market key

local frame = CreateFrame("Frame")

local function now() return time() end

local function base(kind)
  return { kind = kind, ts = now(), char = charKey, house = context.key and P.houseName(context.key) or nil }
end

local function push(list, rec)
  table.insert(db[list], rec)
  return rec
end

-------------------------------------------------------------------------------
-- Init / pruning
-------------------------------------------------------------------------------

local LISTS = { "mail", "posts", "buys" }

local function initDB()
  AHHelperDB = AHHelperDB or {}
  db = AHHelperDB
  db.schema = SCHEMA
  db.created = db.created or now()
  for _, name in ipairs({ "settings", "market", "recipes", "seenMail", "owned", "vendors", "houses", "greeted",
                          "mail", "posts", "buys" }) do
    db[name] = db[name] or {}
  end
  db.settings.keepLedgerDays = db.settings.keepLedgerDays or 400
  db.settings.depositHours = db.settings.depositHours or 24
  charKey = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
end

local function prune()
  local cutoff, removed = now() - db.settings.keepLedgerDays * 86400, 0
  for _, name in ipairs(LISTS) do
    local kept = {}
    for _, rec in ipairs(db[name]) do
      if (rec.ts or 0) >= cutoff then kept[#kept + 1] = rec else removed = removed + 1 end
    end
    db[name] = kept
  end
  for key, list in pairs(db.seenMail) do
    for i = #list, 1, -1 do if list[i] < now() - 86400 then table.remove(list, i) end end
    if #list == 0 then db.seenMail[key] = nil end
  end
  return removed + P.prune()
end

-------------------------------------------------------------------------------
-- Auction mail
-------------------------------------------------------------------------------

-- Turn a localized format string like "Auction expired: %s" into a Lua pattern.
local function subjectPattern(fmt)
  if type(fmt) ~= "string" then return nil end
  local p = fmt:gsub("[%%%(%)%.%+%-%*%?%[%]%^%$]", "%%%0")
  p = p:gsub("%%%%s", "(.+)"):gsub("%%%%d", "(%%d+)")
  return "^" .. p .. "$"
end

local SUBJECTS -- built lazily, after the game's global strings exist
local function subjects()
  if SUBJECTS then return SUBJECTS end
  SUBJECTS = {
    { kind = "expired",   pat = subjectPattern(AUCTION_EXPIRED_MAIL_SUBJECT) },
    { kind = "cancelled", pat = subjectPattern(AUCTION_REMOVED_MAIL_SUBJECT) },
    { kind = "outbid",    pat = subjectPattern(AUCTION_OUTBID_MAIL_SUBJECT) },
    { kind = "sold",      pat = subjectPattern(AUCTION_SOLD_MAIL_SUBJECT) },
    { kind = "won",       pat = subjectPattern(AUCTION_WON_MAIL_SUBJECT) },
  }
  return SUBJECTS
end

local function classifySubject(subject)
  if not subject then return nil end
  for _, s in ipairs(subjects()) do
    if s.pat then
      local item = subject:match(s.pat)
      if item then return s.kind, item end
    end
  end
  return nil
end
-- Mail has no id, but its expiry time is fixed. A mail counts as seen when one with the same
-- type, subject and money, expiring within a minute, is already saved. Each saved
-- mail can only match one mail per look, so identical sales are all counted.
local function newMailMatcher()
  local used = {}
  return function(kind, subject, money, expires)
    local key = table.concat({ kind, subject or "", money or 0 }, "|")
    local list = db.seenMail[key]
    if not list then list = {} db.seenMail[key] = list end
    used[key] = used[key] or {}
    for i, e in ipairs(list) do
      if not used[key][i] and math.abs(e - expires) <= 60 then
        used[key][i] = true
        return true
      end
    end
    list[#list + 1] = expires
    used[key][#list] = true
    return false
  end
end

local function scanInbox()
  local num = GetInboxNumItems and GetInboxNumItems() or 0
  if num == 0 then return end
  local t = now()
  local seen = newMailMatcher()
  local added = 0

  for i = 1, num do
    local _, _, _, subject, money, _, daysLeft, itemCount = GetInboxHeaderInfo(i)
    local invoiceType, itemName, _, bid, _, deposit, consignment, _, _, _, count = GetInboxInvoiceInfo(i)
    local subjKind, subjItem = classifySubject(subject)

    local kind
    if invoiceType == "seller" then kind = "sold"
    elseif invoiceType == "buyer" then kind = "won"
    elseif invoiceType == "seller_temp_invoice" then kind = nil -- money not here yet; the real mail follows
    else kind = subjKind end

    if kind and daysLeft then
      local expires = t + math.floor(daysLeft * 86400)
      if not seen(kind, subject, money, expires) then
        local rec = base("mail")
        rec.house = nil -- mail is read away from the AH
        rec.type = kind
        rec.subject = subject
        rec.money = money            -- copper attached (net proceeds for a sale)
        rec.item = itemName or subjItem
        rec.mailExpires = expires
        if invoiceType then
          rec.bid = bid              -- sale/purchase price (copper)
          rec.deposit = deposit      -- deposit refunded with a sale
          rec.cut = consignment      -- auction house cut
          rec.count = count
        end
        -- Attached item (expired/cancelled/won mails carry the item itself).
        if (itemCount or 0) > 0 and GetInboxItem then
          local ok, name, itemID, _, qty = pcall(GetInboxItem, i, 1)
          if ok then
            rec.itemID = itemID
            rec.count = rec.count or qty
            rec.item = rec.item or name
          end
        end
        push("mail", rec)
        added = added + 1
      end
    end
  end

  if added > 0 then msg(("recorded %s"):format(plural(added, "auction mail"))) end
end

-- Your own results for an item name over the last days: {sold, copper, expired}
local ownIndex, ownIndexSize, ownIndexDay
function ns.ownSales(name)
  local today = math.floor(now() / 86400)
  if not ownIndex or ownIndexSize ~= #db.mail or ownIndexDay ~= today then
    ownIndex, ownIndexSize, ownIndexDay = {}, #db.mail, today
    for _, r in ipairs(db.mail) do
      if r.item and r.ts >= now() - 30 * 86400 and (r.type == "sold" or r.type == "expired") then
        local o = ownIndex[r.item] or { sold = 0, copper = 0, expired = 0 }
        ownIndex[r.item] = o
        if r.type == "sold" then
          o.sold = o.sold + math.max(r.count or 1, 1)
          o.copper = o.copper + (r.bid or 0)
        else
          o.expired = o.expired + 1
        end
      end
    end
  end
  return name and ownIndex[name] or nil
end

-------------------------------------------------------------------------------
-- Search results (only from searches you run)
-------------------------------------------------------------------------------

local function itemKeyString(k)
  if type(k) ~= "table" then return tostring(k) end
  return table.concat({ k.itemID or 0, k.itemLevel or 0, k.itemSuffix or 0, k.battlePetSpeciesID or 0 }, ":")
end

local pending = {}
local function debounce(key, delay, fn)
  if pending[key] then return end
  pending[key] = true
  C_Timer.After(delay, function()
    pending[key] = nil
    local ok, err = pcall(fn)
    if not ok then msg("error: " .. tostring(err)) end
  end)
end

local function pricesChanged()
  if ns.Market then ns.Market.refreshPanel() end
end

local function recordCommodity(itemID)
  local AH = C_AuctionHouse
  if not context.key then return end
  local levels = {}
  for i = 1, AH.GetNumCommoditySearchResults(itemID) or 0 do
    local info = AH.GetCommoditySearchResultInfo(itemID, i)
    if info and info.unitPrice and info.unitPrice > 0 and (info.quantity or 0) > 0 then
      levels[#levels + 1] = { math.floor(info.unitPrice), info.quantity, 0 }
    end
  end
  local total = AH.GetCommoditySearchResultsQuantity and AH.GetCommoditySearchResultsQuantity(itemID) or nil
  local full = not AH.HasFullCommoditySearchResults or AH.HasFullCommoditySearchResults(itemID)
  P.recordSearch(context.key, itemID, levels, total, full)
  pricesChanged()
end

local function recordItemSearch(itemKey)
  local AH = C_AuctionHouse
  if not context.key then return end
  local levels = {}
  for i = 1, AH.GetNumItemSearchResults(itemKey) or 0 do
    local info = AH.GetItemSearchResultInfo(itemKey, i)
    local qty = info and math.max(info.quantity or 1, 1)
    if info and (info.buyoutAmount or 0) > 0 then
      levels[#levels + 1] = { math.floor(info.buyoutAmount / qty + 0.5), qty, 0 }
    end
  end
  -- One item can have several versions ("of the Bear") and a search shows only one of them, so
  -- those are skipped, and item searches never go into the price history. Full scans do.
  if (itemKey.itemSuffix or 0) ~= 0 then return end
  P.recordSearch(context.key, itemKey.itemID, levels, nil, false)
  pricesChanged()
end

local function recordBrowse()
  if not context.key then return end
  local rows = {}
  for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
    local id = r.itemKey and r.itemKey.itemID
    if id and (r.minPrice or 0) > 0 and (r.totalQuantity or 0) > 0 then
      local o = rows[id]
      if o then o[1], o[2] = math.min(o[1], r.minPrice), o[2] + r.totalQuantity
      else rows[id] = { r.minPrice, r.totalQuantity } end
    end
  end
  if next(rows) then
    P.recordBrowse(context.key, rows)
    pricesChanged()
  end
end

-------------------------------------------------------------------------------
-- Your posts and buys (recorded after you click; never initiated here)
-------------------------------------------------------------------------------

local pendingMoney -- record waiting for the money change after a post/buy

local function watchMoney(rec)
  rec.moneyBefore = GetMoney()
  pendingMoney = rec
end

local function onPostCommodity(itemLocation, duration, quantity, unitPrice)
  local rec = base("post")
  rec.commodity = true
  rec.duration = duration
  rec.quantity = quantity
  rec.unitPrice = unitPrice
  local ok, id = pcall(C_Item.GetItemID, itemLocation)
  if ok then rec.itemID = id end
  if rec.itemID then
    local okD, dep = pcall(C_AuctionHouse.CalculateCommodityDeposit, rec.itemID, duration, quantity)
    if okD then rec.quotedDeposit = dep end
  end
  push("posts", rec)
  watchMoney(rec)
end

local function onPostItem(itemLocation, duration, quantity, bid, buyout)
  local rec = base("post")
  rec.duration = duration
  rec.quantity = quantity
  rec.bid = bid
  rec.buyout = buyout
  local okL, link = pcall(C_Item.GetItemLink, itemLocation)
  if okL then rec.link = link; rec.itemID = itemIdFromLink(link) end
  local okD, dep = pcall(C_AuctionHouse.CalculateItemDeposit, itemLocation, duration, quantity)
  if okD then rec.quotedDeposit = dep end
  push("posts", rec)
  watchMoney(rec)
end

local lastCommodityQuote -- from COMMODITY_PRICE_UPDATED after you start a purchase

local function onConfirmCommodities(itemID, quantity)
  local rec = base("buy")
  rec.commodity = true
  rec.itemID = itemID
  rec.quantity = quantity
  if lastCommodityQuote and now() - lastCommodityQuote.ts < 120 then
    rec.quotedUnitPrice = lastCommodityQuote.unit
    rec.quotedTotal = lastCommodityQuote.total
  end
  push("buys", rec)
  watchMoney(rec)
end

local function onPlaceBid(auctionID, amount)
  local rec = base("buy")
  rec.auctionID = auctionID
  rec.amount = amount
  -- Find the listing among the last item search we recorded.
  local okI, info = pcall(C_AuctionHouse.GetAuctionInfoByID, auctionID)
  if okI and info then
    rec.link = info.itemLink
    rec.itemID = info.itemKey and info.itemKey.itemID or itemIdFromLink(info.itemLink)
    rec.quantity = info.quantity
    rec.isBuyout = (info.buyoutAmount and amount == info.buyoutAmount) and true or false
  end
  push("buys", rec)
  watchMoney(rec)
end

local function recordOwned()
  local list = C_AuctionHouse.GetOwnedAuctions and C_AuctionHouse.GetOwnedAuctions()
  if not list then return end
  local rows = {}
  for _, a in ipairs(list) do
    rows[#rows + 1] = {
      auctionID = a.auctionID,
      itemID = a.itemKey and a.itemKey.itemID,
      link = a.itemLink,
      status = a.status,          -- 0 active, 1 sold (awaiting mail)
      quantity = a.quantity,
      timeLeftSeconds = a.timeLeftSeconds,
      bid = a.bidAmount,
      buyout = a.buyoutAmount,
    }
  end
  db.owned[charKey] = { ts = now(), house = P.houseName(context.key), rows = rows }
end

-------------------------------------------------------------------------------
-- Vendors
-------------------------------------------------------------------------------

local function npcIdFromGUID(guid)
  if not guid then return nil end
  local id = select(6, strsplit("-", guid))
  return id and tonumber(id) or nil
end

local function recordMerchant()
  local n = GetMerchantNumItems and GetMerchantNumItems() or 0
  if n == 0 then return end
  local npcID = npcIdFromGUID(UnitGUID("npc"))
  if not npcID then return end
  local items = {}
  for i = 1, n do
    local name, price, stack, numAvailable, extendedCost
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
      local info = C_MerchantFrame.GetItemInfo(i)
      if info then
        name, price, stack, numAvailable, extendedCost = info.name, info.price, info.stackCount, info.numAvailable, info.hasExtendedCost
      end
    else
      local _
      name, _, price, stack, numAvailable, _, _, extendedCost = GetMerchantItemInfo(i)
    end
    local link = GetMerchantItemLink(i)
    if name then
      -- {itemID, price (copper per stack), stack size, numAvailable (-1 = unlimited), needs other currency}
      items[#items + 1] = { itemIdFromLink(link) or 0, price or 0, stack or 1, numAvailable or -1,
                            extendedCost and 1 or 0, name }
    end
  end
  local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  local x, y
  if mapID and C_Map.GetPlayerMapPosition then
    local pos = C_Map.GetPlayerMapPosition(mapID, "player")
    if pos then x, y = pos:GetXY() end
  end
  db.vendors[npcID] = {
    name = UnitName("npc"),
    zone = GetRealZoneText(),
    subzone = GetSubZoneText(),
    mapID = mapID,
    x = x and math.floor(x * 1000 + 0.5) / 10 or nil,
    y = y and math.floor(y * 1000 + 0.5) / 10 or nil,
    faction = UnitFactionGroup("player"),
    ts = now(),
    items = items,
  }
end

-------------------------------------------------------------------------------
-- Which auction house is this?
-------------------------------------------------------------------------------

-- Goblin auctioneers of the neutral house aren't Alliance or Horde. If the game labels one
-- wrongly, "/ahh house" switches it and the choice is remembered for that auctioneer.
local function identifyHouse()
  context.name = UnitName("npc")
  context.npc = npcIdFromGUID(UnitGUID("npc"))
  local side = context.npc and db.houses[context.npc]
  if not side then
    local f = UnitFactionGroup("npc")
    side = (f == "Alliance" or f == "Horde" or not context.name) and "home" or "neutral"
  end
  context.key = side == "neutral" and P.neutralKey() or P.homeKey()
  if context.npc and not db.greeted[context.npc] then
    db.greeted[context.npc] = true
    msg(("prices seen at %s are saved as the %s auction house. If that's wrong, type /ahh house while it's open."):format(
      context.name or "this auctioneer", P.houseName(context.key)))
  end
end

local function switchHouse()
  if not context.key then msg("open the auction house first, then type /ahh house.") return end
  if not context.npc then msg("this auctioneer has no id, so the choice can't be saved.") return end
  if ns.scanBusy() then msg("wait for the scan to finish first.") return end
  db.houses[context.npc] = context.key == P.neutralKey() and "home" or "neutral"
  identifyHouse()
  msg(("%s now counts as the %s auction house."):format(context.name or "This auctioneer", P.houseName(context.key)))
  pricesChanged()
end

function ns.currentHouse() return context.key end

-------------------------------------------------------------------------------
-- Full scan: one C_AuctionHouse.ReplicateItems() per click of "Scan AH"
-------------------------------------------------------------------------------

local scan          -- the scan in progress: state "waiting", "reading" or "saving"
local scanButton, scanTicker

function ns.scanBusy() return scan ~= nil end

local function scanCooldownLeft()
  return math.max(0, (db.lastScanStart or 0) + SCAN_COOLDOWN - now())
end

local function updateScanButton()
  if not scanButton then return end
  local left = scanCooldownLeft()
  if scan then
    scanButton:SetText(scan.state == "reading"
      and ("Reading %d%%"):format(math.floor(100 * (scan.i or 0) / math.max(1, scan.total or 1)))
      or scan.state == "saving" and "Saving..." or "Waiting...")
    scanButton:Disable()
  elseif left > 0 then
    scanButton:SetText(("Scan in %d:%02d"):format(math.floor(left / 60), left % 60))
    scanButton:Disable()
  else
    scanButton:SetText("Scan AH")
    scanButton:Enable()
  end
end

-- Big centre-screen notice, with chat as the fallback.
local function alert(text)
  if RaidNotice_AddMessage and RaidWarningFrame then
    RaidNotice_AddMessage(RaidWarningFrame, text, ChatTypeInfo and ChatTypeInfo["RAID_WARNING"] or { r = 1, g = 0.82, b = 0 })
  elseif UIErrorsFrame then
    UIErrorsFrame:AddMessage(text, 1, 0.82, 0)
  end
  if PlaySound then
    pcall(PlaySound, (SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959)
  end
end

-- Runs after any ReplicateItems() call, ours or another addon's (AH Ledger, for example). The
-- game shares one scan per 15 minutes between all addons, so a scan another addon's button
-- started is read here too. Calls made during the cooldown return nothing and are ignored.
local function onReplicate()
  if scan or not context.key or scanCooldownLeft() > 0 then return end
  scan = { state = "waiting", key = context.key }
  db.lastScanStart = now()
  updateScanButton()
  local mine = scan
  C_Timer.After(120, function()
    if scan == mine and scan.state == "waiting" then
      msg("no scan data came back (server busy or still on cooldown). Try again later.")
      scan = nil
      updateScanButton()
    end
  end)
end

local function startScan()
  if not (C_AuctionHouse and C_AuctionHouse.ReplicateItems) then
    msg("this client has no full-scan function.")
    return
  end
  if not context.key then msg("open the auction house first.") return end
  if scan then msg("a scan is already running.") return end
  local left = scanCooldownLeft()
  if left > 0 then
    msg(("the game allows one full scan every 15 minutes; next in %d:%02d."):format(math.floor(left / 60), left % 60))
    return
  end
  C_AuctionHouse.ReplicateItems()
  msg("full scan requested. It can take up to a minute to arrive.")
end

local function readScan()
  local AH = C_AuctionHouse
  local n = AH.GetNumReplicateItems() or 0
  local mine = scan
  if n == 0 then
    msg("the game sent an empty auction list; nothing was saved.")
    scan = nil
    updateScanButton()
    return
  end
  scan.state, scan.total, scan.i = "reading", n, 0
  local ts = now()

  ns.run(function()
    local items, itemCount, units, value, bidOnly, zeroBand = {}, 0, 0, 0, 0, false
    local floor = math.floor
    for i = 0, n - 1 do  -- replicate indexes start at 0
      if scan ~= mine then return end -- cancelled (AH closed)
      local _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = AH.GetReplicateItemInfo(i)
      if itemID and itemID > 0 and count and count > 0 then
        if buyout and buyout > 0 then
          local band = AH.GetReplicateItemTimeLeft and AH.GetReplicateItemTimeLeft(i)
          if type(band) ~= "number" or band < 0 or band > 4 then band = 7 end
          if band == 0 then zeroBand = true end
          local g = items[itemID]
          if not g then g = {} items[itemID] = g itemCount = itemCount + 1 end
          local k = floor(buyout / count + 0.5) * 8 + band
          g[k] = (g[k] or 0) + count
          value = value + buyout
        else
          bidOnly = bidOnly + 1
        end
        units = units + count
      end
      mine.i = i + 1
      ns.breathe()
    end
    mine.state = "saving"
    updateScanButton()
    local compared = P.ingestScan(mine.key, items, n, ts, zeroBand and 1 or 0)
    scan = nil
    updateScanButton()
    alert(("AH Helper: scan complete, %s listings"):format(commas(n)))
    msg(("|cff00ff00%s scan complete:|r %s of %s, %s units, total buyout %s."):format(P.houseName(mine.key),
      plural(n, "listing"), plural(itemCount, "item"), commas(units), coin(value)))
    if bidOnly > 0 then msg(("%s had no buyout price and were left out."):format(plural(bidOnly, "listing"))) end
    if not compared then
      msg("Sales estimates start once you've scanned twice within 12 hours.")
    end
    pricesChanged()
  end, function()
    if scan == mine then scan = nil end
    updateScanButton()
  end)
end

local function createScanButton()
  if scanButton or not AuctionHouseFrame then return end
  scanButton = CreateFrame("Button", "AHHelperScanButton", AuctionHouseFrame, "UIPanelButtonTemplate")
  scanButton:SetSize(120, 22)
  -- With AH Ledger installed too, sit to the left of its buttons.
  local other = _G.AHLedgerMarketButton or _G.AHLedgerScanButton
  if other then scanButton:SetPoint("RIGHT", other, "LEFT", -12, 0)
  else scanButton:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "TOPRIGHT", -4, 2) end
  scanButton:SetScript("OnClick", function() startScan() end)
  scanButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("AH Helper full scan")
    GameTooltip:AddLine("Refreshes every price in this auction house. The game allows one every 15 minutes. Scan every hour or two while you play for the best sales estimates.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  scanButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  ns.scanButton = scanButton
end

-------------------------------------------------------------------------------
-- Reports
-------------------------------------------------------------------------------

local function status()
  for _, key in ipairs({ P.homeKey(), P.neutralKey() }) do
    local m = P.market(key)
    if m and m.scanAt > 0 then
      local n = 0
      for _ in pairs(m.book) do n = n + 1 end
      msg(("%s: %s from %s."):format(P.houseName(key), plural(n, "item"), ns.ago(m.scanAt)))
      if not P.salesKnown(key) then msg("   Not enough scans close together yet for sales estimates.") end
    else
      msg(("%s: not scanned yet."):format(P.houseName(key)))
    end
  end
  local vendors, own = 0, 0
  for _ in pairs(db.vendors) do vendors = vendors + 1 end
  for _ in pairs(db.recipes) do own = own + 1 end
  msg(("%s, %s, %s, %s, %s (%s read from your profession windows)."):format(plural(#db.mail, "auction mail"),
    plural(#db.posts, "posting"), plural(#db.buys, "purchase"), plural(vendors, "vendor"),
    plural(Crafts.count(), "recipe"), commas(own)))
end

local function ledger(days)
  days = math.max(1, math.min(tonumber(days) or 30, db.settings.keepLedgerDays))
  local cutoff = now() - days * 86400
  local t = { sold = 0, won = 0, expired = 0, cancelled = 0, outbid = 0 }
  local income, cut, spent, deposits = 0, 0, 0, 0
  local byItem = {}
  for _, r in ipairs(db.mail) do
    if r.ts >= cutoff and t[r.type] then
      t[r.type] = t[r.type] + 1
      if r.type == "sold" then
        income, cut = income + (r.money or 0), cut + (r.cut or 0)
        byItem[r.item or "?"] = (byItem[r.item or "?"] or 0) + (r.money or 0)
      elseif r.type == "won" then
        spent = spent + (r.bid or 0)
      end
    end
  end
  for _, r in ipairs(db.posts) do if r.ts >= cutoff then deposits = deposits + (r.quotedDeposit or 0) end end
  msg(("last %s, from the mail and postings this addon saw:"):format(plural(days, "day")))
  msg(("   Sold %s for %s after %s in cuts (refunded deposits included)."):format(plural(t.sold, "auction"), coin(income), coin(cut)))
  msg(("   Bought %s for %s. Deposits paid: %s."):format(plural(t.won, "auction"), coin(spent), coin(deposits)))
  msg(("   Expired %d, cancelled %d, outbid %d."):format(t.expired, t.cancelled, t.outbid))
  local names = {}
  for name in pairs(byItem) do names[#names + 1] = name end
  table.sort(names, function(a, b) return byItem[a] > byItem[b] end)
  for i = 1, math.min(5, #names) do msg(("   %d. %s: %s"):format(i, names[i], coin(byItem[names[i]]))) end
end

-- One-time copy of what AH Ledger already recorded, if that addon is enabled as well.
local function importLedger()
  local L = _G.AHLedgerDB
  if type(L) ~= "table" then msg("AH Ledger isn't loaded, so there is nothing to import.") return end
  if db.imported then msg("AH Ledger's records were already imported.") return end
  local mail, vendors, chars = 0, 0, 0
  local seen = newMailMatcher()
  local function copy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = copy(x) end
    return t
  end
  for _, r in ipairs(L.mail or {}) do
    if r.type and r.mailExpires and not seen(r.type, r.subject, r.money, r.mailExpires) then
      push("mail", copy(r)) mail = mail + 1
    end
  end
  for _, name in ipairs({ "posts", "buys" }) do
    for _, r in ipairs(L[name] or {}) do if (r.ts or 0) < db.created then push(name, copy(r)) end end
  end
  for _, name in ipairs(LISTS) do table.sort(db[name], function(a, b) return (a.ts or 0) < (b.ts or 0) end) end
  for npc, v in pairs(L.vendors or {}) do
    local mine = db.vendors[npc]
    if not mine or (mine.ts or 0) < (v.ts or 0) then db.vendors[npc] = copy(v) vendors = vendors + 1 end
  end
  db.chars = db.chars or {}
  for key, c in pairs(L.chars or {}) do
    local mine = db.chars[key]
    if not mine then db.chars[key] = copy(c) chars = chars + 1
    else
      mine.profs = mine.profs or {}
      for prof, p in pairs(c.profs or {}) do
        local q = mine.profs[prof]
        if not q then mine.profs[prof] = copy(p)
        elseif p.known then
          q.known = q.known or {}
          for name in pairs(p.known) do q.known[name] = true end
        end
      end
    end
  end
  db.imported = now()
  ownIndex = nil
  K.rebuildVendors()
  P.revision = P.revision + 1
  msg(("imported from AH Ledger: %s, %s, %s. Its price data isn't copied; click Scan AH for prices."):format(
    plural(mail, "auction mail"), plural(vendors, "vendor"), plural(chars, "character")))
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local handlers = {}

function handlers.ADDON_LOADED(name)
  if name ~= ADDON_NAME then return end
  initDB()
  prune()

  if C_AuctionHouse then
    -- Post-hooks: they run after Blizzard's own call and change nothing.
    hooksecurefunc(C_AuctionHouse, "PostCommodity", function(...) pcall(onPostCommodity, ...) end)
    hooksecurefunc(C_AuctionHouse, "PostItem", function(...) pcall(onPostItem, ...) end)
    hooksecurefunc(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(...) pcall(onConfirmCommodities, ...) end)
    hooksecurefunc(C_AuctionHouse, "PlaceBid", function(...) pcall(onPlaceBid, ...) end)
    if C_AuctionHouse.ReplicateItems then
      hooksecurefunc(C_AuctionHouse, "ReplicateItems", function() pcall(onReplicate) end)
    end
  else
    msg("C_AuctionHouse not found; only mail and vendor data will be recorded.")
  end
end

function handlers.AUCTION_HOUSE_SHOW()
  identifyHouse()
  -- Next frame, so AH Ledger's buttons (if installed) exist and can be placed around.
  C_Timer.After(0, function()
    if not context.key then return end
    createScanButton()
    updateScanButton()
    if not scanTicker then scanTicker = C_Timer.NewTicker(1, updateScanButton) end
    if ns.Market then ns.Market.open() end
  end)
end

function handlers.REPLICATE_ITEM_LIST_UPDATE()
  -- This also fires over and over while listings are read; only the first one matters.
  if scan and scan.state == "waiting" then readScan() end
end

function handlers.AUCTION_HOUSE_CLOSED()
  context.key, context.name, context.npc = nil, nil, nil
  if scan and scan.state ~= "saving" then
    msg("auction house closed; scan cancelled.")
    scan = nil
  end
  if scanTicker then scanTicker:Cancel(); scanTicker = nil end
end

function handlers.COMMODITY_SEARCH_RESULTS_UPDATED(itemID)
  if itemID then debounce("c" .. itemID, 0.5, function() recordCommodity(itemID) end) end
end

function handlers.ITEM_SEARCH_RESULTS_UPDATED(itemKey)
  if itemKey then debounce("i" .. itemKeyString(itemKey), 0.5, function() recordItemSearch(itemKey) end) end
end

function handlers.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED()
  debounce("browse", 0.5, recordBrowse)
end
handlers.AUCTION_HOUSE_BROWSE_RESULTS_ADDED = handlers.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED

function handlers.OWNED_AUCTIONS_UPDATED()
  debounce("owned", 0.5, recordOwned)
end

function handlers.COMMODITY_PRICE_UPDATED(unit, total)
  lastCommodityQuote = { unit = unit, total = total, ts = now() }
end

function handlers.PLAYER_MONEY()
  local rec = pendingMoney
  if rec and now() - rec.ts <= 10 then
    rec.moneyDelta = GetMoney() - rec.moneyBefore -- negative = money taken (deposit or purchase)
    rec.moneyBefore = nil
    pendingMoney = nil
  end
end

function handlers.MAIL_INBOX_UPDATE()
  debounce("mail", 0.3, scanInbox)
end

function handlers.MERCHANT_SHOW()
  debounce("merchant", 0.3, function()
    recordMerchant()
    K.rebuildVendors()
    P.revision = P.revision + 1
  end)
end
handlers.MERCHANT_UPDATE = handlers.MERCHANT_SHOW

frame:SetScript("OnEvent", function(_, event, ...)
  local h = handlers[event]
  if h then
    local ok, err = pcall(h, ...)
    if not ok then msg(event .. " error: " .. tostring(err)) end
  end
end)

for event in pairs(handlers) do
  -- Some events may not exist in this client; registering an unknown one errors.
  pcall(frame.RegisterEvent, frame, event)
end

-------------------------------------------------------------------------------
-- Slash command
-------------------------------------------------------------------------------

SLASH_AHHELPER1 = "/ahh"
SLASH_AHHELPER2 = "/ahhelper"
SlashCmdList.AHHELPER = function(input)
  local cmd, arg = (input or ""):match("^(%S*)%s*(.-)$")
  cmd = cmd:lower()
  if cmd == "scan" then startScan()
  elseif cmd == "price" or cmd == "p" then ns.Market.command(arg)
  elseif cmd == "market" then ns.Market.togglePanel()
  elseif cmd == "recipes" then K.report()
  elseif cmd == "ledger" then ledger(arg)
  elseif cmd == "house" then switchHouse()
  elseif cmd == "import" then importLedger()
  elseif cmd == "deposit" then
    local h = tonumber(arg)
    if not (h and Crafts.DEPOSIT[h]) then
      msg(("crafting profit counts one %d hour deposit. Change it with /ahh deposit 0, 2, 8 or 24."):format(db.settings.depositHours))
      return
    end
    db.settings.depositHours = h
    P.revision = P.revision + 1
    msg(h == 0 and "crafting profit no longer counts a deposit." or ("crafting profit now counts one %d hour deposit."):format(h))
    pricesChanged()
  else
    status()
    msg("Commands: /ahh scan, /ahh price <item>, /ahh market, /ahh ledger [days], /ahh recipes, /ahh house, /ahh deposit <hours>, /ahh import")
  end
end
