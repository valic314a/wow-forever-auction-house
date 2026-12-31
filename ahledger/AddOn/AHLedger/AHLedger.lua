-- AH Ledger: a passive auction house recorder for WoW Forever.
--
-- What it does: watches what the game UI already shows you and writes it to
-- SavedVariables (WTF\Account\<ACCOUNT>\SavedVariables\AHLedger.lua).
--   * Auction mail: sales (price, AH cut, deposit), purchases, expirations,
--     cancellations, outbids.
--   * Your postings: item, quantity, price, duration, quoted deposit and the
--     money actually taken.
--   * Your purchases made at the AH window.
--   * Search results from searches YOU run (browse list, commodity order book,
--     item listings).
--   * Vendor price lists when you open a merchant.
--   * Full AH scans, one per click of the "Scan AH" button (the game allows
--     one every 15 minutes), including seller names where the game gives them.
--
-- What it never does: it sends no queries, buys, posts, cancels or scans on its
-- own. Everything is recorded from events the game fires because you clicked.
-- The game writes the file at logout or /reload; a script outside the game
-- copies it from there.

local ADDON_NAME = ...
local SCHEMA = 2
local SCAN_COOLDOWN = 15 * 60   -- the game's limit on full scans

local db                 -- AHLedgerDB
local charKey            -- "Name-Realm"
local context = {}       -- realm/faction/house info for the current AH visit

local frame = CreateFrame("Frame")
-- Prices you saw yourself this session, for the market view in AHLedgerMarket.lua
AHLedgerLive = AHLedgerLive or { scanAt = 0, scanMin = {}, seen = {} }

local function now() return time() end

local function msg(text)
  DEFAULT_CHAT_FRAME:AddMessage("|cff33ccffAH Ledger:|r " .. tostring(text))
end

local function nextId()
  db.seq = (db.seq or 0) + 1
  return charKey .. ":" .. db.seq
end

local function itemIdFromLink(link)
  if type(link) ~= "string" then return nil end
  local id = link:match("item:(%d+)")
  return id and tonumber(id) or nil
end

local function base(kind)
  return {
    id = nextId(),
    kind = kind,
    ts = now(),
    char = charKey,
    realm = GetRealmName(),
    faction = UnitFactionGroup("player"),
    house = context.house,
  }
end

local function push(list, rec)
  table.insert(db[list], rec)
  return rec
end

-------------------------------------------------------------------------------
-- Init / pruning
-------------------------------------------------------------------------------

local LISTS = { "mail", "posts", "buys", "searches", "browses" }

local function initDB()
  AHLedgerDB = AHLedgerDB or {}
  db = AHLedgerDB
  db.schema = SCHEMA
  db.seq = db.seq or 0
  db.settings = db.settings or {}
  db.settings.keepSearchDays = db.settings.keepSearchDays or 30
  db.settings.keepLedgerDays = db.settings.keepLedgerDays or 400
  db.settings.keepScans = db.settings.keepScans or 2
  db.scans = db.scans or {}
  for _, name in ipairs(LISTS) do db[name] = db[name] or {} end
  db.seenMail = db.seenMail or {}
  db.owned = db.owned or {}
  db.vendors = db.vendors or {}
  charKey = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
end

local function pruneList(list, days)
  local cutoff = now() - days * 86400
  local kept, removed = {}, 0
  for _, rec in ipairs(list) do
    if (rec.ts or 0) >= cutoff then table.insert(kept, rec) else removed = removed + 1 end
  end
  return kept, removed
end

local function prune()
  local total, n = 0, 0
  db.searches, n = pruneList(db.searches, db.settings.keepSearchDays); total = total + n
  db.browses, n = pruneList(db.browses, db.settings.keepSearchDays); total = total + n
  for _, name in ipairs({ "mail", "posts", "buys" }) do
    db[name], n = pruneList(db[name], db.settings.keepLedgerDays); total = total + n
  end
  local t = now()
  for key, expires in pairs(db.seenMail) do
    if expires < t - 86400 then db.seenMail[key] = nil end
  end
  return total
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

local function scanInbox()
  local num = GetInboxNumItems and GetInboxNumItems() or 0
  if num == 0 then return end
  local t = now()
  local seenThisScan = {}
  local added = 0

  for i = 1, num do
    local _, _, sender, subject, money, cod, daysLeft, itemCount = GetInboxHeaderInfo(i)
    local invoiceType, itemName, playerName, bid, buyout, deposit, consignment, moneyDelay, etaHour, etaMin, count =
      GetInboxInvoiceInfo(i)
    local subjKind, subjItem = classifySubject(subject)

    local kind
    if invoiceType == "seller" then kind = "sold"
    elseif invoiceType == "buyer" then kind = "won"
    elseif invoiceType == "seller_temp_invoice" then kind = nil -- money not here yet; the real mail follows
    else kind = subjKind end

    if kind and daysLeft then
      -- Mail has no stable id. Its expiry time is fixed, so use it plus the
      -- subject and money; number duplicates within one scan.
      local expires = t + math.floor(daysLeft * 86400)
      local roundedExp = math.floor(expires / 300 + 0.5) * 300
      local key = table.concat({ kind, subject or "", money or 0, roundedExp }, "|")
      seenThisScan[key] = (seenThisScan[key] or 0) + 1
      key = key .. "#" .. seenThisScan[key]

      if not db.seenMail[key] then
        db.seenMail[key] = expires
        local rec = base("mail")
        rec.house = nil -- mail is read away from the AH
        rec.type = kind
        rec.subject = subject
        rec.sender = sender
        rec.money = money            -- copper attached (net proceeds for a sale)
        rec.item = itemName or subjItem
        rec.mailExpires = expires
        if invoiceType then
          rec.bid = bid              -- sale/purchase price (copper)
          rec.buyout = buyout
          rec.deposit = deposit      -- deposit refunded with a sale
          rec.cut = consignment      -- auction house cut
          rec.count = count
          rec.otherParty = playerName
        end
        -- Attached item (expired/cancelled/won mails carry the item itself).
        if (itemCount or 0) > 0 and GetInboxItem then
          local ok, name, itemID, _, qty = pcall(GetInboxItem, i, 1)
          if ok then
            rec.itemID = itemID
            rec.count = rec.count or qty
            rec.item = rec.item or name
          end
          local okL, link = pcall(GetInboxItemLink, i, 1)
          if okL and link then
            rec.link = link
            rec.itemID = rec.itemID or itemIdFromLink(link)
          end
        end
        push("mail", rec)
        added = added + 1
      end
    end
  end

  if added > 0 then msg(("recorded %d auction mail(s)"):format(added)) end
end

-------------------------------------------------------------------------------
-- Search results (only from searches you run)
-------------------------------------------------------------------------------

-- Seller names from a search result row, comma separated ("" if hidden).
local function ownersString(owners)
  if type(owners) ~= "table" then return "" end
  local names = {}
  for _, o in ipairs(owners) do
    if type(o) == "string" and o ~= "" then names[#names + 1] = o end
  end
  return table.concat(names, ",")
end

local function itemKeyString(k)
  if type(k) ~= "table" then return tostring(k) end
  return table.concat({ k.itemID or 0, k.itemLevel or 0, k.itemSuffix or 0, k.battlePetSpeciesID or 0 }, ":")
end

-- One snapshot per searched item; repeated result events within 60 s update
-- the same snapshot instead of adding a new one.
local openSnapshots = {}
local function snapshotFor(kindKey, make)
  local snap = openSnapshots[kindKey]
  if snap and now() - snap.ts <= 60 then return snap end
  snap = make()
  openSnapshots[kindKey] = snap
  push("searches", snap)
  return snap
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

local function recordCommodity(itemID)
  local AH = C_AuctionHouse
  local n = AH.GetNumCommoditySearchResults(itemID) or 0
  if n == 0 then return end
  local snap = snapshotFor("c:" .. itemID, function()
    local r = base("commodity")
    r.itemID = itemID
    return r
  end)
  local rows = {}
  for i = 1, n do
    local info = AH.GetCommoditySearchResultInfo(itemID, i)
    if info then
      -- {quantity, unitPrice, timeLeftSeconds, isYours, sellers, number of sellers}
      rows[#rows + 1] = { info.quantity, info.unitPrice, info.timeLeftSeconds, info.containsOwnerItem and 1 or 0,
                          ownersString(info.owners), info.totalNumberOfOwners or 0 }
    end
  end
  snap.rows = rows
  if rows[1] and rows[1][2] then AHLedgerLive.seen[itemID] = { rows[1][2], now() } end
  snap.full = AH.HasFullCommoditySearchResults and AH.HasFullCommoditySearchResults(itemID) or nil
  snap.total = AH.GetCommoditySearchResultsQuantity and AH.GetCommoditySearchResultsQuantity(itemID) or nil
  snap.ts = now()
end

local function recordItemSearch(itemKey)
  local AH = C_AuctionHouse
  local n = AH.GetNumItemSearchResults(itemKey) or 0
  if n == 0 then return end
  local ks = itemKeyString(itemKey)
  local snap = snapshotFor("i:" .. ks, function()
    local r = base("item")
    r.itemID = itemKey.itemID
    r.itemKey = ks
    return r
  end)
  local rows = {}
  for i = 1, n do
    local info = AH.GetItemSearchResultInfo(itemKey, i)
    if info then
      -- {quantity, buyout, bid, timeLeft bucket, link, isYours, sellers, number of sellers}
      rows[#rows + 1] = { info.quantity, info.buyoutAmount or 0, info.bidAmount or 0, info.timeLeft or -1,
                          info.itemLink or "", info.containsOwnerItem and 1 or 0,
                          ownersString(info.owners), info.totalNumberOfOwners or 0 }
    end
  end
  snap.rows = rows
  snap.full = AH.HasFullItemSearchResults and AH.HasFullItemSearchResults(itemKey) or nil
  snap.ts = now()
end

local currentBrowse
local function recordBrowse()
  local results = C_AuctionHouse.GetBrowseResults()
  if not results or #results == 0 then return end
  if not currentBrowse or now() - currentBrowse.ts > 120 then
    currentBrowse = push("browses", base("browse"))
  end
  local rows = {}
  for _, r in ipairs(results) do
    local k = r.itemKey or {}
    -- {itemID, itemLevel, suffix, minPrice, totalQuantity}
    rows[#rows + 1] = { k.itemID or 0, k.itemLevel or 0, k.itemSuffix or 0, r.minPrice or 0, r.totalQuantity or 0 }
  end
  currentBrowse.rows = rows
  currentBrowse.ts = now()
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
  db.owned[charKey] = { ts = now(), house = context.house, rows = rows }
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
-- Summaries: what was recorded this session and what the sync file holds
-------------------------------------------------------------------------------

local session = { scans = 0, scanListings = 0 }  -- filled in at login

local function commas(n)
  local s = tostring(math.floor(n or 0))
  local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (out:gsub("^,", ""))
end

local function gold(copper)
  return commas(math.floor((copper or 0) / 10000)) .. "g"
end

local function plural(n, word, many)
  return commas(n) .. " " .. (n == 1 and word or (many or word .. "s"))
end

local function countVendors(since)
  local n = 0
  for _, v in pairs(db.vendors) do
    if not since or (v.ts or 0) >= since then n = n + 1 end
  end
  return n
end

local function takeSessionSnapshot()
  session.ts = now()
  session.mail, session.posts, session.buys = #db.mail, #db.posts, #db.buys
  session.searches, session.browses = #db.searches, #db.browses
  session.scans, session.scanListings = 0, 0
  session.shown = 0
end

-- Total of new records this session, to tell whether anything changed.
local function sessionTotal()
  return (#db.mail - session.mail) + (#db.posts - session.posts) + (#db.buys - session.buys)
    + (#db.searches - session.searches) + (#db.browses - session.browses) + session.scans
    + countVendors(session.ts)
end

local function pendingSummary()
  local parts = {}
  -- mail, broken down by type
  local byType, order = {}, { "sold", "won", "expired", "cancelled", "outbid" }
  for i = session.mail + 1, #db.mail do
    local t = db.mail[i].type or "other"
    byType[t] = (byType[t] or 0) + 1
  end
  local mailParts = {}
  for _, t in ipairs(order) do
    if byType[t] then mailParts[#mailParts + 1] = commas(byType[t]) .. " " .. t end
  end
  if #mailParts > 0 then parts[#parts + 1] = "mail (" .. table.concat(mailParts, ", ") .. ")" end
  local function add(n, word, many) if n > 0 then parts[#parts + 1] = plural(n, word, many) end end
  add(#db.posts - session.posts, "posting")
  add(#db.buys - session.buys, "purchase")
  add(#db.searches - session.searches, "item search", "item searches")
  add(#db.browses - session.browses, "browse list")
  add(countVendors(session.ts), "vendor")
  if session.scans > 0 then
    parts[#parts + 1] = plural(session.scans, "full scan") .. " (" .. commas(session.scanListings) .. " listings)"
  end
  if #parts == 0 then return nil end
  return table.concat(parts, ", ")
end

local function fileSummary()
  local scanBytes = 0
  for _, sc in ipairs(db.scans) do scanBytes = scanBytes + #(sc.data or "") end
  return ("sync file holds %s, %s, %s, %s, %s, %s, %s (scan data about %.1f MB)."):format(
    plural(#db.mail, "mail"), plural(#db.posts, "posting"), plural(#db.buys, "purchase"),
    plural(#db.searches, "item search", "item searches"), plural(#db.browses, "browse list"),
    plural(countVendors(), "vendor"), plural(#db.scans, "full scan"), scanBytes / 1048576)
end

local function showSummary(force)
  local pending = pendingSummary()
  if pending then
    msg("|cffffd100New since login/reload:|r " .. pending .. ".")
    msg("Written to the sync file at your next /reload or logout.")
  elseif force then
    msg("Nothing new since login/reload.")
  end
  if force then msg(fileSummary()) end
  session.shown = sessionTotal()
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

-------------------------------------------------------------------------------
-- Full scan: one C_AuctionHouse.ReplicateItems() per click of "Scan AH"
-------------------------------------------------------------------------------

local scan          -- the scan in progress
local scanButton, scanTicker
local BATCH = 2000  -- listings read per frame, so the game doesn't freeze

local function scanCooldownLeft()
  return math.max(0, (db.lastScanStart or 0) + SCAN_COOLDOWN - now())
end

local function updateScanButton()
  if not scanButton then return end
  local left = scanCooldownLeft()
  if scan then
    scanButton:SetText(scan.state == "reading" and ("Reading %d%%"):format(math.floor(100 * (scan.i or 0) / math.max(1, scan.total or 1)))
      or "Waiting...")
    scanButton:Disable()
  elseif left > 0 then
    scanButton:SetText(("Scan in %d:%02d"):format(math.floor(left / 60), left % 60))
    scanButton:Disable()
  else
    scanButton:SetText("Scan AH")
    scanButton:Enable()
  end
end

local function trimScans()
  while #db.scans > db.settings.keepScans do table.remove(db.scans, 1) end
end

local function startScan()
  if not (C_AuctionHouse and C_AuctionHouse.ReplicateItems) then
    msg("this client has no full-scan function.")
    return
  end
  if not context.house then msg("open the auction house first.") return end
  if scan then msg("a scan is already running.") return end
  local left = scanCooldownLeft()
  if left > 0 then
    msg(("the game allows one full scan every 15 minutes; next in %d:%02d."):format(math.floor(left / 60), left % 60))
    return
  end
  scan = base("fullscan")
  scan.state = "waiting"
  db.lastScanStart = now()
  C_AuctionHouse.ReplicateItems()
  msg("full scan requested. It can take up to a minute to arrive.")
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

local function readScan()
  local AH = C_AuctionHouse
  local n = AH.GetNumReplicateItems() or 0
  scan.state = "reading"
  scan.total, scan.i = n, 0
  local parts, withSeller = {}, 0
  local items, sellers, itemCount, sellerCount, units, value = {}, {}, 0, 0, 0, 0
  local mins = {}  -- cheapest buyout per unit, for the market view
  local mine = scan

  local function step()
    if scan ~= mine then return end -- aborted (AH closed)
    local last = math.min(scan.i + BATCH, n) - 1
    for i = scan.i, last do  -- replicate indexes start at 0
      local _, _, count, _, _, _, _, minBid, _, buyout, bidAmount, _, _, owner, ownerFull, _, itemID =
        AH.GetReplicateItemInfo(i)
      local timeLeft = AH.GetReplicateItemTimeLeft and AH.GetReplicateItemTimeLeft(i) or -1
      local seller = ownerFull or owner or ""
      if seller ~= "" then
        withSeller = withSeller + 1
        if not sellers[seller] then sellers[seller] = true; sellerCount = sellerCount + 1 end
      end
      if itemID and not items[itemID] then items[itemID] = true; itemCount = itemCount + 1 end
      units = units + (count or 0)
      if itemID and buyout and buyout > 0 and count and count > 0 then
        local u = buyout / count
        if not mins[itemID] or u < mins[itemID] then mins[itemID] = u end
      end
      value = value + (buyout or 0)
      -- itemID,count,buyout,minBid,currentBid,timeLeft,seller
      parts[#parts + 1] = table.concat({ itemID or 0, count or 0, buyout or 0, minBid or 0, bidAmount or 0,
                                         timeLeft or -1, seller }, ",")
    end
    scan.i = last + 1
    updateScanButton()
    if scan.i < n then
      C_Timer.After(0, step)
      return
    end
    local rec = scan
    rec.state, rec.i = nil, nil
    rec.listings = n
    rec.withSeller = withSeller
    rec.items, rec.units, rec.value, rec.sellers = itemCount, units, value, sellerCount
    rec.data = table.concat(parts, "\n")
    AHLedgerLive.scanMin, AHLedgerLive.scanAt = mins, now()
    table.insert(db.scans, rec)
    trimScans()
    scan = nil
    updateScanButton()
    session.scans = session.scans + 1
    session.scanListings = session.scanListings + n
    alert(("AH Ledger: scan complete, %s listings saved"):format(commas(n)))
    msg(("|cff00ff00Full scan complete:|r %s of %s, %s units, total buyout %s."):format(
      plural(n, "listing"), plural(itemCount, "item"), commas(units), gold(value)))
    if withSeller > 0 then
      msg(("Seller names: %s listings from %s."):format(commas(withSeller), plural(sellerCount, "seller")))
    else
      msg("Seller names: none (the game hides them in full scans).")
    end
    showSummary(false)
  end
  step()
end

local function createScanButton()
  if scanButton or not AuctionHouseFrame then return end
  scanButton = CreateFrame("Button", "AHLedgerScanButton", AuctionHouseFrame, "UIPanelButtonTemplate")
  scanButton:SetSize(120, 22)
  scanButton:SetPoint("BOTTOMRIGHT", AuctionHouseFrame, "TOPRIGHT", -4, 2)
  scanButton:SetScript("OnClick", function() startScan() end)
  scanButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("AH Ledger full scan")
    GameTooltip:AddLine("Records every listing in this auction house. The game allows one every 15 minutes.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  scanButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local handlers = {}

function handlers.ADDON_LOADED(name)
  if name ~= ADDON_NAME then return end
  initDB()
  local removed = prune()
  if removed > 0 then msg(("pruned %d old record(s)"):format(removed)) end
  takeSessionSnapshot()

  if C_AuctionHouse then
    -- Post-hooks: they run after Blizzard's own call and change nothing.
    hooksecurefunc(C_AuctionHouse, "PostCommodity", function(...) pcall(onPostCommodity, ...) end)
    hooksecurefunc(C_AuctionHouse, "PostItem", function(...) pcall(onPostItem, ...) end)
    hooksecurefunc(C_AuctionHouse, "ConfirmCommoditiesPurchase", function(...) pcall(onConfirmCommodities, ...) end)
    hooksecurefunc(C_AuctionHouse, "PlaceBid", function(...) pcall(onPlaceBid, ...) end)
    hooksecurefunc(C_AuctionHouse, "SendBrowseQuery", function() currentBrowse = nil end)
  else
    msg("C_AuctionHouse not found; only mail and vendor data will be recorded.")
  end
end

function handlers.AUCTION_HOUSE_SHOW()
  context.house = UnitName("npc")
  createScanButton()
  updateScanButton()
  if not scanTicker then scanTicker = C_Timer.NewTicker(1, updateScanButton) end
end

function handlers.REPLICATE_ITEM_LIST_UPDATE()
  if scan and scan.state == "waiting" then readScan() end
end

function handlers.AUCTION_HOUSE_CLOSED()
  context.house = nil
  if scan then
    msg("auction house closed; scan cancelled.")
    scan = nil
  end
  if scanTicker then scanTicker:Cancel(); scanTicker = nil end
  if sessionTotal() > (session.shown or 0) then showSummary(false) end
  wipe(openSnapshots)
  currentBrowse = nil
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
  debounce("merchant", 0.3, recordMerchant)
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

SLASH_AHLEDGER1 = "/ahl"
SLASH_AHLEDGER2 = "/ahledger"
SlashCmdList.AHLEDGER = function(input)
  local cmd, arg = (input or ""):match("^(%S*)%s*(.-)$")
  cmd = cmd:lower()
  if cmd == "scan" then
    startScan()
  elseif (cmd == "price" or cmd == "p") and AHLedgerMarket then
    AHLedgerMarket.command(arg)
  elseif cmd == "recipes" and AHLedgerKnown then
    AHLedgerKnown.report()
  elseif cmd == "market" and AHLedgerMarket then
    AHLedgerMarket.togglePanel()
  elseif cmd == "summary" then
    showSummary(true)
  elseif cmd == "prune" then
    msg(("pruned %d record(s)"):format(prune()))
    takeSessionSnapshot()
  elseif cmd == "keep" and tonumber(arg) then
    db.settings.keepSearchDays = tonumber(arg)
    msg(("keeping search snapshots for %d days"):format(db.settings.keepSearchDays))
  else
    showSummary(true)
    msg("Commands: /ahl (this summary), /ahl scan, /ahl price <item>, /ahl market, /ahl recipes, /ahl prune, /ahl keep <days>")
  end
end
