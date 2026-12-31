-- AH Helper 1.0.0: small shared helpers. (file version 1.0.0)
local ADDON, ns = ...
ns.name, ns.version = ADDON, "1.0.0"

function ns.msg(text)
  DEFAULT_CHAT_FRAME:AddMessage("|cff66dd88AH Helper:|r " .. tostring(text))
end

function ns.commas(n)
  local s = tostring(math.floor(n or 0))
  local r = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (r:gsub("^,", ""):gsub("^%-,", "-"))
end

function ns.plural(n, word, many)
  return ns.commas(n) .. " " .. (n == 1 and word or (many or word .. "s"))
end

-- 1234567 -> "123g 45s"; small amounts keep copper
function ns.coin(c)
  if not c then return "?" end
  local neg = c < 0
  c = math.floor(math.abs(c) + 0.5)
  local g, s, k = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  local t
  if g >= 100 then t = ns.commas(g) .. "|cffffd700g|r"
  elseif g > 0 then t = s > 0 and ("%d|cffffd700g|r %d|cffc7c7cfs|r"):format(g, s) or ("%d|cffffd700g|r"):format(g)
  elseif s > 0 then t = k > 0 and ("%d|cffc7c7cfs|r %d|cffeda55fc|r"):format(s, k) or ("%d|cffc7c7cfs|r"):format(s)
  else t = ("%d|cffeda55fc|r"):format(k) end
  return neg and ("-" .. t) or t
end

function ns.ago(t)
  local d = math.max(0, time() - (t or 0))
  if d < 90 then return "just now" end
  if d < 3600 then return ("%d min ago"):format(math.floor(d / 60 + 0.5)) end
  if d < 48 * 3600 then return ("%.1f h ago"):format(d / 3600) end
  return ("%d days ago"):format(math.floor(d / 86400))
end

function ns.itemIdFrom(link)
  if type(link) == "number" then return link end
  return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
end

-- Newer clients (WoW Forever included) moved GetItemInfo into C_Item.
ns.GetItemInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
ns.GetItemInfoInstant = (C_Item and C_Item.GetItemInfoInstant) or _G.GetItemInfoInstant

function ns.itemName(id)
  local name = ns.GetItemInfo and ns.GetItemInfo(id)
  if not name and C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
  return name
end

function ns.median(list)
  local n = #list
  if n == 0 then return nil end
  table.sort(list)
  if n % 2 == 1 then return list[(n + 1) / 2] end
  return (list[n / 2] + list[n / 2 + 1]) / 2
end

-------------------------------------------------------------------------------
-- Long jobs run in slices of a few milliseconds per frame so the game stays smooth
-------------------------------------------------------------------------------

local SLICE_MS = 8
local sliceStart, ticks = 0, 0

-- Call often inside a job started with ns.run; pauses until the next frame when the slice is used up.
function ns.breathe()
  ticks = ticks + 1
  if ticks % 25 ~= 0 then return end
  if debugprofilestop then
    if debugprofilestop() - sliceStart > SLICE_MS then coroutine.yield() end
  elseif ticks % 1000 == 0 then
    coroutine.yield()
  end
end

function ns.run(fn, onError)
  local co = coroutine.create(fn)
  local function step()
    if debugprofilestop then sliceStart = debugprofilestop() end
    local ok, err = coroutine.resume(co)
    if not ok then
      ns.msg("error: " .. tostring(err))
      if onError then onError() end
    elseif coroutine.status(co) ~= "dead" then
      C_Timer.After(0, step)
    end
  end
  step()
end
