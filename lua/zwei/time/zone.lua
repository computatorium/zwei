local DIR <const> = "/usr/share/zoneinfo/"
local ALIAS <const> = {
  utc = "UTC", gmt = "UTC", z = "UTC", zulu = "UTC",
  pt = "America/Los_Angeles", pst = "America/Los_Angeles", pdt = "America/Los_Angeles", pacific = "America/Los_Angeles",
  mt = "America/Denver", mst = "America/Denver", mdt = "America/Denver", mountain = "America/Denver",
  ct = "America/Chicago", cst = "America/Chicago", cdt = "America/Chicago", central = "America/Chicago",
  et = "America/New_York", est = "America/New_York", edt = "America/New_York", eastern = "America/New_York",
  akst = "America/Anchorage", hst = "Pacific/Honolulu", hawaii = "Pacific/Honolulu",
  bst = "Europe/London", wet = "Europe/Lisbon", cet = "Europe/Paris", cest = "Europe/Paris", eet = "Europe/Athens",
  msk = "Europe/Moscow", ist = "Asia/Kolkata", jst = "Asia/Tokyo", kst = "Asia/Seoul", sgt = "Asia/Singapore",
  hkt = "Asia/Hong_Kong", aest = "Australia/Sydney", aedt = "Australia/Sydney", nzst = "Pacific/Auckland",
  ["united kingdom"] = "Europe/London", ["great britain"] = "Europe/London",
  ["south korea"] = "Asia/Seoul", ["north korea"] = "Asia/Pyongyang",
  ["san francisco"] = "America/Los_Angeles", sf = "America/Los_Angeles", la = "America/Los_Angeles",
  seattle = "America/Los_Angeles", portland = "America/Los_Angeles", ["san diego"] = "America/Los_Angeles",
  ["las vegas"] = "America/Los_Angeles", ["silicon valley"] = "America/Los_Angeles", california = "America/Los_Angeles",
  ["salt lake city"] = "America/Denver", dallas = "America/Chicago", houston = "America/Chicago",
  austin = "America/Chicago", atlanta = "America/New_York", nyc = "America/New_York", ny = "America/New_York",
  boston = "America/New_York", miami = "America/New_York", washington = "America/New_York",
  ["washington dc"] = "America/New_York", dc = "America/New_York", philadelphia = "America/New_York",
  montreal = "America/Toronto", ottawa = "America/Toronto", rio = "America/Sao_Paulo",
  ["rio de janeiro"] = "America/Sao_Paulo", uk = "Europe/London", england = "Europe/London",
  manchester = "Europe/London", edinburgh = "Europe/London", munich = "Europe/Berlin",
  frankfurt = "Europe/Berlin", hamburg = "Europe/Berlin", cologne = "Europe/Berlin", geneva = "Europe/Zurich",
  milan = "Europe/Rome", barcelona = "Europe/Madrid", kiev = "Europe/Kyiv",
  ["tel aviv"] = "Asia/Jerusalem", ["abu dhabi"] = "Asia/Dubai", mumbai = "Asia/Kolkata",
  bombay = "Asia/Kolkata", delhi = "Asia/Kolkata", ["new delhi"] = "Asia/Kolkata", bangalore = "Asia/Kolkata",
  bengaluru = "Asia/Kolkata", chennai = "Asia/Kolkata", hyderabad = "Asia/Kolkata", beijing = "Asia/Shanghai",
  shenzhen = "Asia/Shanghai", hangzhou = "Asia/Shanghai", guangzhou = "Asia/Shanghai", saigon = "Asia/Ho_Chi_Minh",
  ["ho chi minh city"] = "Asia/Ho_Chi_Minh", hanoi = "Asia/Bangkok", osaka = "Asia/Tokyo", kyoto = "Asia/Tokyo",
  canberra = "Australia/Sydney", ["new york city"] = "America/New_York", wellington = "Pacific/Auckland",
  usa = "America/New_York", us = "America/New_York", america = "America/New_York", canada = "America/Toronto",
  australia = "Australia/Sydney", brazil = "America/Sao_Paulo", russia = "Europe/Moscow", china = "Asia/Shanghai",
  mexico = "America/Mexico_City", indonesia = "Asia/Jakarta", ["new zealand"] = "Pacific/Auckland",
}

local files, list = {}, nil

-- POSIX TZ rules, the TZif footer that covers times after the last transition (past 2037 on slim files).
local function name(s, i)
  if s:sub(i, i) == "<" then
    local j = s:find(">", i, true)
    if j then return s:sub(i + 1, j - 1), j + 1 end
  end
  local n = s:match("^%a+", i)
  if n then return n, i + #n end
end

local function hms(s, i)
  local sign, h, j = s:match("^([+-]?)(%d+)()", i)
  if not h then return nil, i end
  local secs = tonumber(h) * 3600
  local m, j2 = s:match("^:(%d+)()", j)
  if m then
    secs, j = secs + tonumber(m) * 60, j2
    local sec, j3 = s:match("^:(%d+)()", j)
    if sec then secs, j = secs + tonumber(sec), j3 end
  end
  return sign == "-" and -secs or secs, j
end

local function when(s, i)
  local r
  local m, w, d, j = s:match("^M(%d+)%.(%d)%.(%d)()", i)
  if m then r, i = { "M", tonumber(m), tonumber(w), tonumber(d) }, j
  else
    local jul, n, k = s:match("^(J?)(%d+)()", i)
    if not n then return nil, i end
    r, i = { jul == "J" and "J" or "n", tonumber(n) }, k
  end
  r.time = 7200
  if s:sub(i, i) == "/" then r.time, i = hms(s, i + 1) end
  return r, i
end

local function rule(s)
  local std, i = name(s, 1)
  if not std then return nil end
  local off
  off, i = hms(s, i)
  if not off then return nil end
  local r = { std = { off = -off, abbr = std } }
  local dst
  dst, i = name(s, i)
  if not dst then return r end
  local doff
  doff, i = hms(s, i)
  r.dst = { off = doff and -doff or -off + 3600, abbr = dst, dst = true }
  if s:sub(i, i) ~= "," then return nil end
  r.from, i = when(s, i + 1)
  if not r.from or s:sub(i, i) ~= "," then return nil end
  r.to = when(s, i + 1)
  return r.to and r or nil
end

local function days(y, m, d)
  y = m <= 2 and y - 1 or y
  local era = (y >= 0 and y or y - 399) // 400
  local yoe = y - era * 400
  local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
  return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
end

local function leap(y) return y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0) end

-- Local seconds since the epoch when `w` happens in year `y`.
local function moment(w, y)
  local day
  if w[1] == "J" then day = days(y, 1, 1) + w[2] - 1 + ((leap(y) and w[2] >= 60) and 1 or 0)
  elseif w[1] == "n" then day = days(y, 1, 1) + w[2]
  else
    local m, wk, wd = w[2], w[3], w[4]
    local first = days(y, m, 1)
    local mday = 1 + (wd - (first + 4) % 7) % 7 + (wk - 1) * 7
    local len = m == 12 and 31 or days(y, m + 1, 1) - first
    while mday > len do mday = mday - 7 end
    day = first + mday - 1
  end
  return day * 86400 + w.time
end

local function ruled(r, t)
  if not r.dst then return r.std end
  local y = os.date("!*t", t + r.std.off).year
  local a, b = moment(r.from, y) - r.std.off, moment(r.to, y) - r.dst.off
  local on = a < b and (t >= a and t < b) or (a >= b and not (t >= b and t < a))
  return on and r.dst or r.std
end

-- TZif: https://www.rfc-editor.org/rfc/rfc8536
local function load(id)
  if files[id] ~= nil then return files[id] end
  local d = id:find("^[%w_+-]+[/%w_+-]*$") and not id:find("..", 1, true) and zwei.fs.read(DIR .. id)
  local z = false
  if d and d:sub(1, 4) == "TZif" then
    local function counts(at) return string.unpack(">i4i4i4i4i4i4", d, at + 20) end
    local isut, isstd, leap, n, types, chars = counts(1)
    local at, size = 45, 4
    if d:sub(5, 5) >= "2" then
      at = at + n * 5 + types * 6 + chars + leap * 8 + isstd + isut
      isut, isstd, leap, n, types, chars = counts(at)
      at, size = at + 44, 8
    end
    z = { times = {}, idx = {}, types = {} }
    local fmt = size == 8 and ">i8" or ">i4"
    for i = 1, n do z.times[i] = string.unpack(fmt, d, at + (i - 1) * size) end
    at = at + n * size
    for i = 1, n do z.idx[i] = d:byte(at + i - 1) + 1 end
    at = at + n
    local names = at + types * 6
    for i = 1, types do
      local off, dst, ai = string.unpack(">i4BB", d, at + (i - 1) * 6)
      z.types[i] = { off = off, dst = dst == 1, abbr = d:match("^[^\0]*", names + ai) }
    end
    if size == 8 then
      local tail = d:match("^\n([^\n]*)\n", names + chars + leap * 12 + isstd + isut)
      z.rule = tail and tail ~= "" and rule(tail) or nil
    end
  end
  files[id] = z
  return z
end

local M = {}

---Offset from UTC in seconds and the abbreviation for zone `id` at unix time `t`, or nil.
function M.offset(id, t)
  local z = load(id)
  if not z or #z.types == 0 then return nil end
  t = t or os.time()
  local lo, hi = 1, #z.times
  if z.rule and (hi == 0 or t >= z.times[hi]) then
    local ty = ruled(z.rule, t)
    return ty.off, ty.abbr
  end
  if hi == 0 or t < z.times[1] then
    for _, ty in ipairs(z.types) do if not ty.dst then return ty.off, ty.abbr end end
    return z.types[1].off, z.types[1].abbr
  end
  while lo < hi do
    local mid = (lo + hi + 1) // 2
    if z.times[mid] <= t then lo = mid else hi = mid - 1 end
  end
  local ty = z.types[z.idx[lo]]
  return ty.off, ty.abbr
end

function M.here(t)
  local s = os.date("%z", t or os.time())
  local sign, h, m = s:match("^([+-])(%d%d)(%d%d)$")
  if not sign then return 0 end
  return (sign == "-" and -1 or 1) * (tonumber(h) * 3600 + tonumber(m) * 60)
end

function M.city(id)
  return ((id:match("([^/]+)$") or id):gsub("_", " "))
end

---Every zone in zone.tab: `{id, city, country}`, plus UTC.
function M.all()
  if list then return list end
  local names = {}
  for line in (zwei.fs.read(DIR .. "iso3166.tab") or ""):gmatch("[^\n]+") do
    local cc, name = line:match("^(%u%u)\t(.+)$")
    if cc then names[cc] = name:gsub("%s*%(.-%)$", "") end
  end
  list = { { id = "UTC", city = "UTC", country = "Coordinated Universal Time", n = 0 } }
  for line in (zwei.fs.read(DIR .. "zone.tab") or ""):gmatch("[^\n]+") do
    local cc, id = line:match("^(%u%u)\t%S+\t(%S+)")
    if cc then list[#list + 1] = { id = id, city = M.city(id), country = names[cc] or cc, n = #list } end
  end
  table.sort(list, function(a, b) return a.city < b.city or (a.city == b.city and a.id < b.id) end)
  return list
end

---Zones for a city, country, abbreviation or zone name. `loose` also takes city prefixes.
function M.find(text, loose)
  local q = zwei.str.trim(tostring(text or "")):lower():gsub("%s+", " "):gsub("[?.!]+$", "")
  if q == "" then return {} end
  local out, seen = {}, {}
  local function add(id) if not seen[id] then seen[id], out[#out + 1] = true, id end end
  if ALIAS[q] then add(ALIAS[q]) end
  local country, prefix, later = {}, {}, {}
  for _, z in ipairs(M.all()) do
    local city, id = z.city:lower(), z.id:lower()
    if city == q or id == q then add(z.id)
    elseif z.country:lower() == q then country[#country + 1] = z
    elseif loose and #q >= 3 and city:sub(1, #q) == q then prefix[#prefix + 1] = z.id
    elseif loose and #q >= 3 and z.country:lower():sub(1, #q) == q then later[#later + 1] = z.id end
  end
  -- zone.tab lists a country's main zone first.
  table.sort(country, function(a, b) return a.n < b.n end)
  for _, z in ipairs(country) do add(z.id) end
  if #out == 0 then
    for _, id in ipairs(prefix) do add(id) end
    for _, id in ipairs(later) do add(id) end
  end
  return out
end

---What the clock shows in zone `id` at `t`: `{id, city, time, abbr, offset (from here), day (-1, 0, 1), hour, t}`.
function M.at(id, t)
  t = t or os.time()
  local off, abbr = M.offset(id, t)
  if not off then return nil end
  local there = t + off
  local d = os.date("!*t", there)
  local mine, theirs = os.date("%Y%m%d", t), os.date("!%Y%m%d", there)
  local hm = zwei.time.ampm() and string.format("%d:%02d %s", (d.hour + 11) % 12 + 1, d.min, d.hour < 12 and "AM" or "PM")
    or string.format("%02d:%02d", d.hour, d.min)
  return { id = id, city = M.city(id), time = hm, abbr = abbr, offset = off - M.here(t),
           day = theirs == mine and 0 or (theirs > mine and 1 or -1), hour = d.hour, t = t, wday = os.date("!%A", there) }
end

---The unix time when the wall clock in zone `id` reads the date and time fields of local time `t`.
function M.wall(id, t)
  local guess = t + M.here(t)
  local off = M.offset(id, guess) or 0
  return guess - (M.offset(id, guess - off) or off)
end

return M
