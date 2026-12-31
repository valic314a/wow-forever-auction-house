-------------------------------------------------------------------------------
-- AH Helper 1.0.0: price memory. (file version 1.0.0)
--
-- Everything here is built from your own full scans and searches. For each
-- auction house (your faction's, and Blackwater) it keeps:
--   book  the listings from the last full scan, packed per item, cheapest first
--   live  prices from searches you ran since that scan
--   s, d  price history: today's samples, then one summary per day
--   sold  estimated units sold per day, from listings that vanish between scans
--   obs   how many seconds of each day were covered by a pair of scans
-- Values are packed into strings to keep the saved file small. Prices are copper per unit.
-------------------------------------------------------------------------------
local _, ns = ...
local P = {}
ns.Prices = P

local floor, max, min, log, exp, sqrt = math.floor, math.max, math.min, math.log, math.exp, math.sqrt
local MAX_LEVELS = 40        -- price levels kept per item
local MAX_SAMPLES = 24       -- samples kept for the current day
local HISTORY_DAYS = 30
local TYPICAL_DAYS = 14
local SOLD_DAYS = 14
local MAX_GAP = 12 * 3600    -- scans further apart than this can't be compared
local MIN_OBS = 2 * 3600     -- hours of comparison needed before sales are shown
P.HOME_CUT, P.NEUTRAL_CUT = 0.05, 0.15

P.revision = 0               -- changes whenever a price changes
local parsed = {}            -- key -> itemID -> levels, for the current revision of the book

function P.homeKey()
  return (GetRealmName() or "?") .. "|" .. (UnitFactionGroup("player") or "?")
end

function P.neutralKey()
  return (GetRealmName() or "?") .. "|Neutral"
end

function P.houseName(key)
  local side = key and key:match("|(.+)$")
  return side == "Neutral" and "Blackwater" or side or "?"
end

function P.market(key, create)
  local all = AHHelperDB and AHHelperDB.market
  if not (all and key) then return nil end
  local m = all[key]
  if not m and create then m = {} all[key] = m end
  if m then
    for _, f in ipairs({ "book", "live", "s", "d", "sold", "obs" }) do m[f] = m[f] or {} end
    m.scanAt = m.scanAt or 0
  end
  return m
end

local function changed(key)
  P.revision = P.revision + 1
  parsed[key] = nil
end

-------------------------------------------------------------------------------
-- Packing
-------------------------------------------------------------------------------

-- "unit,qty,band;..." <-> { {unit, qty, band}, ... }
local function unpackLevels(s)
  local t = {}
  for u, q, b in (s or ""):gmatch("(%d+),(%d+),(%d+);") do
    t[#t + 1] = { tonumber(u), tonumber(q), tonumber(b) }
  end
  return t
end

local function packLevels(levels)
  local parts = {}
  for i = 1, min(#levels, MAX_LEVELS) do
    local l = levels[i]
    parts[i] = ("%d,%d,%d;"):format(l[1], l[2], l[3] or 0)
  end
  return table.concat(parts)
end

-- Lowest price, and the prices a tenth and half of the way up the listed units
local function summarize(levels)
  local total = 0
  for _, l in ipairs(levels) do total = total + l[2] end
  if total == 0 then return nil end
  local p10, med, seen = nil, nil, 0
  for _, l in ipairs(levels) do
    seen = seen + l[2]
    if not p10 and seen >= total * 0.1 then p10 = l[1] end
    if not med and seen >= total * 0.5 then med = l[1] break end
  end
  return levels[1][1], p10, med, total
end

-------------------------------------------------------------------------------
-- History
-------------------------------------------------------------------------------

local function dayOf(minutes) return floor(minutes / 1440) end

-- {day, min, p10, samples} for every remembered day, oldest first, plus the raw samples
local function readDays(m, id)
  local days, raw = {}, {}
  for d, a, b, n in (m.d[id] or ""):gmatch("(%d+),(%d+),(%d+),(%d+);") do
    days[#days + 1] = { tonumber(d), tonumber(a), tonumber(b), tonumber(n) }
  end
  local cur, mins, p10s
  local function close()
    if cur then days[#days + 1] = { cur, ns.median(mins), ns.median(p10s), #mins } end
  end
  for t, a, b in (m.s[id] or ""):gmatch("(%d+),(%d+),(%d+);") do
    t, a, b = tonumber(t), tonumber(a), tonumber(b)
    raw[#raw + 1] = { t, a, b }
    if dayOf(t) ~= cur then close() cur, mins, p10s = dayOf(t), {}, {} end
    mins[#mins + 1], p10s[#p10s + 1] = a, b
  end
  close()
  return days, raw
end

local function addSample(m, id, ts, lo, p10)
  local t = floor(ts / 60)
  local today = dayOf(t)
  local days, raw = readDays(m, id)
  local keep, fold = {}, false
  for _, r in ipairs(raw) do
    if dayOf(r[1]) < today then fold = true else keep[#keep + 1] = r end
  end
  if fold then
    local parts = {}
    for _, d in ipairs(days) do
      if d[1] < today and d[1] > today - HISTORY_DAYS then
        parts[#parts + 1] = ("%d,%d,%d,%d;"):format(d[1], floor(d[2] + 0.5), floor(d[3] + 0.5), d[4])
      end
    end
    m.d[id] = #parts > 0 and table.concat(parts) or nil
  end
  local last = keep[#keep]
  if last and t - last[1] < 10 then keep[#keep] = nil end  -- one sample per 10 minutes
  keep[#keep + 1] = { t, lo, p10 }
  while #keep > MAX_SAMPLES do table.remove(keep, 1) end
  local parts = {}
  for i, r in ipairs(keep) do parts[i] = ("%d,%d,%d;"):format(r[1], r[2], r[3]) end
  m.s[id] = table.concat(parts)
end

local function addSold(m, id, day, units)
  local parts, done = {}, false
  for d, n in (m.sold[id] or ""):gmatch("(%d+),(%d+);") do
    d, n = tonumber(d), tonumber(n)
    if d == day then n = n + units done = true end
    if d > day - SOLD_DAYS then parts[#parts + 1] = d .. "," .. n .. ";" end
  end
  if not done then parts[#parts + 1] = day .. "," .. units .. ";" end
  m.sold[id] = table.concat(parts)
end

-- Seconds of the last SOLD_DAYS days that were covered by two comparable scans
local function observed(m)
  local today, t = floor(time() / 86400), 0
  for d, secs in pairs(m.obs) do if d > today - SOLD_DAYS then t = t + secs end end
  return t
end

function P.salesKnown(key)
  local m = P.market(key)
  return m and observed(m) >= MIN_OBS or false
end

local function soldPerDay(m, id)
  local obs = observed(m)
  if obs < MIN_OBS then return nil end
  local today, units = floor(time() / 86400), 0
  for d, n in (m.sold[id] or ""):gmatch("(%d+),(%d+);") do
    if tonumber(d) > today - SOLD_DAYS then units = units + tonumber(n) end
  end
  return units * 86400 / obs, units
end

-- The usual price: the median day of the last two weeks. With under three days
-- of history it is the median of the individual samples.
local function typical(days, raw)
  local today = floor(time() / 86400)
  local mins, p10s, samples = {}, {}, 0
  for _, d in ipairs(days) do
    if d[1] > today - TYPICAL_DAYS then
      mins[#mins + 1], p10s[#p10s + 1] = d[2], d[3]
      samples = samples + d[4]
    end
  end
  local nDays = #mins
  if nDays > 0 and nDays < 3 then
    local first = raw[1] and dayOf(raw[1][1])
    mins, p10s = {}, {}
    for _, d in ipairs(days) do  -- days already folded away count once per sample
      if d[1] > today - TYPICAL_DAYS and (not first or d[1] < first) then
        for _ = 1, d[4] do mins[#mins + 1], p10s[#p10s + 1] = d[2], d[3] end
      end
    end
    for _, r in ipairs(raw) do
      if dayOf(r[1]) > today - TYPICAL_DAYS then mins[#mins + 1], p10s[#p10s + 1] = r[2], r[3] end
    end
  end
  return ns.median(mins), ns.median(p10s), samples, nDays
end

-- 24h forecast: prices drift back toward their usual level at the speed this item
-- has shown from one day to the next. Needs a week of days; wide ranges are hidden.
local function forecast(days, current)
  local today = floor(time() / 86400)
  local x, byDay = {}, {}
  for _, d in ipairs(days) do
    if d[1] > today - 21 and d[2] > 0 then x[#x + 1] = log(d[2]) byDay[d[1]] = log(d[2]) end
  end
  if #x < 7 or not current or current <= 0 then return nil end
  local mean = 0
  for _, v in ipairs(x) do mean = mean + v / #x end
  local sxy, sxx, pairsN = 0, 0, 0
  for d, v in pairs(byDay) do
    local nxt = byDay[d + 1]
    if nxt then sxy = sxy + (v - mean) * (nxt - mean) sxx = sxx + (v - mean) ^ 2 pairsN = pairsN + 1 end
  end
  if pairsN < 5 then return nil end
  local phi = sxx > 0 and max(0, min(1, sxy / sxx)) or 0
  local ss = 0
  for d, v in pairs(byDay) do
    local nxt = byDay[d + 1]
    if nxt then ss = ss + ((nxt - mean) - phi * (v - mean)) ^ 2 end
  end
  local sd = max(0.03, sqrt(ss / (pairsN - 2)))
  local pred = mean + phi * (log(current) - mean)
  local lo, hi = exp(pred - 1.28 * sd), exp(pred + 1.28 * sd)
  if hi / lo > 4 then return nil end
  return exp(pred), lo, hi
end

-------------------------------------------------------------------------------
-- Reading prices
-------------------------------------------------------------------------------

-- Price levels to buy from, cheapest first: your last search if it's newer than the scan
local function levelsFor(key, m, id)
  local c = parsed[key]
  if not c then c = {} parsed[key] = c end
  if c[id] then return c[id] end
  local live = m.live[id]
  local levels
  if live and live.book then
    levels = unpackLevels(live.book)
  else
    levels = unpackLevels(m.book[id])
    if live then  -- a browse list gives only the lowest price: nothing cheaper is left
      if #levels == 0 then levels = { { live.min, max(1, live.qty or 1), 0 } } end
      for _, l in ipairs(levels) do l[1] = max(l[1], live.min) end
      if levels[1][1] > live.min then table.insert(levels, 1, { live.min, 1, 0 }) end
    end
  end
  c[id] = levels
  return levels
end

-- What it costs to buy qty units, walking up the listings. nil if there aren't enough.
function P.walk(key, id, qty)
  local m = P.market(key)
  if not m then return nil end
  local need, cost = qty, 0
  for _, l in ipairs(levelsFor(key, m, id)) do
    local take = min(need, l[2])
    cost = cost + take * l[1]
    need = need - take
    if need <= 0 then return cost end
  end
  return nil
end

-- Everything known about one item in one house, or nil
function P.info(key, id)
  local m = P.market(key)
  if not (m and id) then return nil end
  local live = m.live[id]
  if not (live or m.book[id] or m.s[id] or m.d[id]) then return nil end
  local lo, p10, med, qty = summarize(levelsFor(key, m, id))
  local r = { min = lo, p10 = p10, med = med, qty = qty or 0, at = m.scanAt, src = "scan" }
  if m.total and m.total[id] and not live then r.qty = m.total[id] end
  if live then
    r.at, r.src = live.t, "search"
    r.min = live.min
    r.qty = live.qty or r.qty
  end
  local days, raw = readDays(m, id)
  local samples
  r.minTyp, r.p10Typ, samples, r.days = typical(days, raw)
  r.samples = samples
  r.reliable = samples >= 4     -- enough history to call something a spike
  r.soldDay, r.soldUnits = soldPerDay(m, id)
  r.fc, r.fcLo, r.fcHi = forecast(days, r.min)
  return r
end

-------------------------------------------------------------------------------
-- Recording: searches
-------------------------------------------------------------------------------

-- A search you ran on one item. levels = { {unit, qty, band}, ... } in any order.
function P.recordSearch(key, id, levels, total, full)
  local m = P.market(key, true)
  if not (m and id) or #levels == 0 then return end
  table.sort(levels, function(a, b) return a[1] < b[1] end)
  local lo, p10, _, sum = summarize(levels)
  if not lo then return end
  m.live[id] = { t = time(), min = lo, qty = total or sum, book = packLevels(levels) }
  if full then addSample(m, id, time(), lo, p10) end
  changed(key)
end

-- A browse list: rows = { [itemID] = {lowest price, quantity} }
function P.recordBrowse(key, rows)
  local m = P.market(key, true)
  if not m then return end
  local t = time()
  for id, r in pairs(rows) do
    local old = m.live[id]
    -- keep a detailed search from the last few minutes if the lowest price still matches
    if old and old.book and old.min == r[1] and t - old.t < 600 then old.t = t
    else m.live[id] = { t = t, min = r[1], qty = r[2] } end
  end
  changed(key)
end

-------------------------------------------------------------------------------
-- Recording: a full scan (runs inside ns.run)
-------------------------------------------------------------------------------

-- Least time a listing in each time-left band still has to run. Bands are 1-4 here.
local function bandFloor(band)
  if C_AuctionHouse and C_AuctionHouse.GetTimeLeftBandInfo then
    local ok, lo = pcall(C_AuctionHouse.GetTimeLeftBandInfo, band - 1)
    if ok and type(lo) == "number" then return lo end
  end
  return ({ 0, 1800, 7200, 43200 })[band] or 0
end

-- Units that vanished between two scans and can't have simply expired. Listings
-- priced over twice the median are ignored: those get cancelled, not bought.
local function vanished(prev, curTotals, floors, gap)
  local tooShort, before = {}, {}
  local _, _, med = summarize(prev)
  if not med then return 0 end
  for _, l in ipairs(prev) do
    if l[1] <= med * 2 then
      before[l[1]] = (before[l[1]] or 0) + l[2]
      if (floors[l[3]] or 0) < gap then tooShort[l[1]] = (tooShort[l[1]] or 0) + l[2] end
    end
  end
  local units = 0
  for unit, had in pairs(before) do
    -- at each price, assume the listings that were about to run out are the ones that left
    units = units + max(0, had - (curTotals[unit] or 0) - (tooShort[unit] or 0))
  end
  return units
end

-- items[itemID] = { [unit * 8 + band] = quantity }; bandShift is 1 when the game counts bands from 0.
function P.ingestScan(key, items, listings, ts, bandShift)
  local m = P.market(key, true)
  local gap = ts - m.scanAt
  local compare = m.scanAt > 0 and gap > 0 and gap <= MAX_GAP
    and listings >= 0.5 * (m.listings or 0)  -- a half-empty reply would look like a buying spree
  local floors = {}
  for b = 1, 4 do floors[b] = bandFloor(b) end
  local day = floor(ts / 86400)
  local book, total, stats = {}, {}, {}
  local sold = {}

  for id, groups in pairs(items) do
    local levels, curTotals = {}, {}
    for k, q in pairs(groups) do
      local unit, band = floor(k / 8), k % 8
      band = band == 7 and 0 or band + bandShift  -- 7 = time left unknown
      levels[#levels + 1] = { unit, q, band }
      curTotals[unit] = (curTotals[unit] or 0) + q
    end
    table.sort(levels, function(a, b)
      if a[1] ~= b[1] then return a[1] < b[1] end
      return a[3] < b[3]
    end)
    local lo, p10, _, sum = summarize(levels)
    stats[id] = { lo, p10 }
    if #levels > MAX_LEVELS then total[id] = sum end
    book[id] = packLevels(levels)
    if compare and m.book[id] then
      local n = vanished(unpackLevels(m.book[id]), curTotals, floors, gap)
      if n > 0 then sold[id] = n end
    end
    ns.breathe()
  end
  if compare then
    for id, s in pairs(m.book) do
      if not items[id] then
        local n = vanished(unpackLevels(s), {}, floors, gap)
        if n > 0 then sold[id] = n end
      end
      ns.breathe()
    end
  end

  -- Swap in the new book first, so an interrupted save can't count the same sales twice.
  m.book, m.total, m.scanAt, m.listings = book, total, ts, listings
  for id, l in pairs(m.live) do if l.t <= ts then m.live[id] = nil end end
  if compare then
    m.obs[day] = (m.obs[day] or 0) + gap
    for d in pairs(m.obs) do if d <= day - SOLD_DAYS then m.obs[d] = nil end end
  end
  changed(key)
  for id, n in pairs(sold) do addSold(m, id, day, n) ns.breathe() end
  for id, st in pairs(stats) do addSample(m, id, ts, st[1], st[2]) ns.breathe() end
  changed(key)
  return compare
end

-- Forget items nobody has listed for a month
function P.prune()
  local today = floor(time() / 86400)
  local n = 0
  for _, m in pairs(AHHelperDB.market) do
    m.s, m.d, m.sold = m.s or {}, m.d or {}, m.sold or {}
    local ids = {}
    for id in pairs(m.s) do ids[id] = true end
    for id in pairs(m.d) do ids[id] = true end
    for id in pairs(ids) do
      local last = tonumber((m.s[id] or ""):match("(%d+),%d+,%d+;$"))
      local day = last and dayOf(last) or tonumber((m.d[id] or ""):match("(%d+),%d+,%d+,%d+;$")) or 0
      if day <= today - HISTORY_DAYS then m.s[id], m.d[id], m.sold[id] = nil, nil, nil n = n + 1 end
    end
  end
  return n
end
