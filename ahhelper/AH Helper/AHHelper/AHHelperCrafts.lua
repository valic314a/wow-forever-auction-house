-------------------------------------------------------------------------------
-- AH Helper 1.0.0: crafting profit. (file version 1.0.0)
--
-- profit = sale price x yield, minus the auction house cut, one deposit and the reagents.
-- Reagents are bought by walking up the listings for the full quantity, or from a
-- vendor when that is cheaper. If a finished item is listed far above its usual
-- price, the usual price is used instead.
-------------------------------------------------------------------------------
local _, ns = ...
local C = {}
ns.Crafts = C
local P, K = ns.Prices, ns.Known

local SPIKE = 1.5
-- Share of an item's vendor price taken as deposit, by listing time in hours
C.DEPOSIT = { [0] = 0, [2] = 0.05, [8] = 0.20, [24] = 0.60 }

local byItem  -- itemID -> list of recipes that make it

local function parse(id, line, profs)
  local item, yield, cd, prof, reagents, name = line:match("^(%d+)|([%d%.]+)|(%d)|([^|]*)|([^|]*)|(.*)$")
  if not item then return nil end
  local r = { id = id, item = tonumber(item), yield = tonumber(yield), cooldown = cd == "1",
              profession = profs and profs[tonumber(prof)] or prof, name = name, reagents = {} }
  for i, n in reagents:gmatch("(%d+):(%d+)") do r.reagents[#r.reagents + 1] = { tonumber(i), tonumber(n) } end
  return r
end

local shipped
local function load()
  if byItem then return end
  byItem, shipped = {}, {}
  local D = AHHelperRecipes or {}
  local own = AHHelperDB.recipes
  local function add(r)
    if not r then return end
    byItem[r.item] = byItem[r.item] or {}
    table.insert(byItem[r.item], r)
  end
  for _, s in ipairs(D.r or {}) do
    local id, line = s:match("^(%d+)|(.*)$")
    id = tonumber(id)
    shipped[id] = line
    if not own[id] then add(parse(id, line, D.profs)) end
  end
  for id, line in pairs(own) do add(parse(id, line)) end
end

function C.count()
  load()
  local n = 0
  for _, list in pairs(byItem) do n = n + #list end
  return n
end

-- Save a recipe read from the profession window if it's news. Returns true if it was.
function C.learn(id, item, yield, cooldown, prof, reagents, name)
  load()
  local function same(line, profs)
    local r = line and parse(id, line, profs)
    if not r or r.item ~= item or math.abs(r.yield - yield) > 0.01 or #r.reagents ~= #reagents then return false end
    if cooldown and not r.cooldown then return false end
    local want = {}
    for _, g in ipairs(r.reagents) do want[g[1]] = g[2] end
    for _, g in ipairs(reagents) do if want[g[1]] ~= g[2] then return false end end
    return true
  end
  local own = AHHelperDB.recipes
  if own[id] then
    if same(own[id]) then return false end
  elseif same(shipped[id], AHHelperRecipes and AHHelperRecipes.profs) then
    return false
  end
  -- The game only shows a cooldown while it's running, so never forget a known one.
  local old = own[id] or shipped[id]
  local oldParsed = old and parse(id, old)
  local parts = {}
  for i, g in ipairs(reagents) do parts[i] = g[1] .. ":" .. g[2] end
  own[id] = ("%d|%s|%d|%s|%s|%s"):format(item, tostring(yield), (cooldown or (oldParsed and oldParsed.cooldown)) and 1 or 0,
    (prof:gsub("|", "")), table.concat(parts, ","), ((name or ""):gsub("|", "")))
  byItem = nil
  P.revision = P.revision + 1
  return true
end

-- Cheapest way to get qty of a reagent: cost, "vendor" or "ah". nil if no source is known.
local function reagentCost(key, id, qty)
  local ah = P.walk(key, id, qty)
  local v = K.vendorFor(id)
  local unit = v and not v.limited and v.unit or K.standardVendorPrice(id)
  if unit and (not ah or unit * qty <= ah) then return unit * qty, "vendor" end
  if ah then return ah, "ah" end
  return nil
end

function C.level(item)
  local lv = AHHelperRecipes and AHHelperRecipes.lv and AHHelperRecipes.lv[item]
  if lv or not ns.GetItemInfo then return lv end
  local _, _, _, ilvl, req = ns.GetItemInfo(item)
  return (req and req > 0) and req or ilvl
end

local function vendorSells(item)
  local sp = AHHelperRecipes and AHHelperRecipes.sp and AHHelperRecipes.sp[item]
  if sp or not ns.GetItemInfo then return sp or 0 end
  return select(11, ns.GetItemInfo(item)) or 0
end

local function compute(key, r, info)
  local cost, missing = 0, {}
  for _, g in ipairs(r.reagents) do
    local c = reagentCost(key, g[1], g[2])
    if c then cost = cost + c else missing[#missing + 1] = g[1] end
  end
  local out = { recipe = r.name, profession = r.profession, yield = r.yield, cooldown = r.cooldown, item = r.item }
  if #missing > 0 then out.missing = missing return out end
  local unit = info and info.min
  if info and info.minTyp and info.reliable and (not unit or unit > info.minTyp * SPIKE) then
    out.usedTypical = unit and "spike" or "unlisted"
    unit = info.minTyp
  end
  out.cost = cost
  if not unit then return out end
  local hours = AHHelperDB.settings.depositHours
  local deposit = math.max(hours > 0 and 1 or 0, vendorSells(r.item) * r.yield * (C.DEPOSIT[hours] or 0.6))
  out.sell = unit * r.yield
  out.deposit = deposit
  out.profit = out.sell * (1 - P.HOME_CUT) - deposit - cost
  out.margin = cost > 0 and out.profit / cost * 100 or 0
  out.soldDay, out.soldUnits = info.soldDay, info.soldUnits
  out.qty = info.qty
  out.perDay = info.soldDay and out.profit / r.yield * info.soldDay or nil
  return out
end

-- The most profitable recipe for an item, or nil if nothing makes it. Without prices
-- for every reagent it returns the recipe with .missing set.
function C.best(key, item, info)
  load()
  local list = byItem[item]
  if not list then return nil end
  info = info or P.info(key, item)
  local best
  for _, r in ipairs(list) do
    local c = compute(key, r, info)
    if not best or (c.profit or -math.huge) > (best.profit or -math.huge)
      or (not best.cost and c.cost) then best = c end
  end
  return best
end

-------------------------------------------------------------------------------
-- The panel's list
-------------------------------------------------------------------------------

local cache = { revision = -1 }
C.cache = cache

-- Best crafts for a character of this level. Cooldown recipes are left out. Once sales are
-- known, items must sell at least once a day (two sales seen) and are ranked by profit per day. Before
-- that, items need a few listings and are ranked by profit per craft.
function C.top(key, level, done)
  if cache.revision == P.revision and cache.key == key and cache.level == level and cache.list then
    done(cache.list) return
  end
  if cache.busy then cache.again = { key, level, done } return end
  cache.busy = true
  ns.run(function()
    load()
    local rev, known = P.revision, P.salesKnown(key)
    local list, crafts = {}, 0
    local ids = {}
    for item in pairs(byItem) do ids[#ids + 1] = item end
    for _, item in ipairs(ids) do
      local lv = C.level(item)
      local info = P.info(key, item)
      if info then
        local c = C.best(key, item, info)
        if c and c.profit then
          crafts = crafts + 1
          local sells
          if known then sells = (c.soldDay or 0) >= 1 and c.soldUnits >= 2 else sells = (c.qty or 0) >= 3 end
          if c.profit > 0 and not c.cooldown and sells and lv and lv <= level then
            -- A couple of sales in a short time can be luck, so small counts weigh less.
            c.rank = known and c.perDay * (1 - 1 / math.sqrt(c.soldUnits)) or c.profit
            list[#list + 1] = c
          end
        end
      end
      ns.breathe()
    end
    table.sort(list, function(a, b)
      if a.rank ~= b.rank then return a.rank > b.rank end
      return a.item < b.item
    end)
    cache.revision, cache.key, cache.level, cache.list = rev, key, level, list
    cache.salesKnown, cache.crafts = known, crafts
    cache.busy = nil
    done(list)
    local again = cache.again
    cache.again = nil
    if again then C.top(again[1], again[2], again[3]) end
  end, function() cache.busy = nil end)
end
