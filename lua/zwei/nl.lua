local N <const> = _zwei_native
local task <const> = zwei._task

local M = {}
local floor <const> = math.floor

-- words

local function opt(key, def) return zwei.option.get("nl." .. key, def) end
M.opt = opt

local function low(s) return (s:lower():gsub("\226\128[\152\153]", "'"):gsub("\226\128[\156\157]", '"')) end

local function stem(w)
  w = w:gsub("'s$", "")
  local n = #w
  if n <= 3 then return w end
  if w:sub(-3) == "ies" and n > 4 then return w:sub(1, -4) .. "y" end
  if w:sub(-4) == "sses" then return w:sub(1, -3) end
  if w:sub(-3) == "ing" and n > 5 then
    w = w:sub(1, -4)
    if w:sub(-1) == w:sub(-2, -2) and not w:find("[ls]$") then w = w:sub(1, -2) end
    return w
  end
  if w:sub(-2) == "ed" and n > 4 then
    w = w:sub(1, -3)
    if w:sub(-1) == w:sub(-2, -2) and not w:find("[ls]$") then w = w:sub(1, -2) end
    return w
  end
  if w:sub(-2) == "es" and w:find("[sxz]es$") or w:find("[cs]hes$") then return w:sub(1, -3) end
  if w:sub(-1) == "s" and w:sub(-2) ~= "ss" and w:sub(-2) ~= "us" then return w:sub(1, -2) end
  return w
end
M.stem = stem

local NUMS <const> = {
  zero = 0, one = 1, two = 2, three = 3, four = 4, five = 5, six = 6, seven = 7, eight = 8, nine = 9, ten = 10,
  eleven = 11, twelve = 12, thirteen = 13, fourteen = 14, fifteen = 15, sixteen = 16, seventeen = 17, eighteen = 18,
  nineteen = 19, twenty = 20, thirty = 30, forty = 40, fifty = 50, sixty = 60, seventy = 70, eighty = 80, ninety = 90,
  hundred = 100, couple = 2, few = 3, dozen = 12, half = 0.5, quarter = 0.25,
}

local function number(s)
  local n = tonumber(s)
  if n then return n end
  local pct = s:match("^(%-?[%d.]+)%%$")
  if pct then return tonumber(pct) end
  local total, any = 0, false
  for w in s:gsub("%-", " "):gmatch("%S+") do
    local v = NUMS[w]
    if not v or v < 1 and any then return nil end
    if v == 100 then total = (total == 0 and 1 or total) * 100 else total = total + v end
    any = true
  end
  return any and total or nil
end
M.number = function(s) return s and number(low(tostring(s)):match("^%s*(.-)%s*$")) end

local function tokens(text)
  local orig, lw, st, at = {}, {}, {}, {}
  for a, w in text:gsub("[,;]", " "):gmatch("()(%S+)") do
    local l = low(w):gsub("^[\"(]+", ""):gsub("[\"%)?!]+$", "")
    if l ~= "" then
      if #lw > 0 or l ~= "please" then
        orig[#orig + 1] = w:gsub("^[\"(]+", ""):gsub("[\"%)?!]+$", "")
        lw[#lw + 1] = l
        st[#st + 1] = stem(l)
        local i = a + #w:match("^[\"(]*")
        at[#at + 1] = { i, i + #orig[#orig] - 1, a, a + #w - 1 }
      end
    end
  end
  local n = #lw
  if n > 0 and lw[n]:find("%.$") and not lw[n]:find("%d%.$") and not lw[n]:find("^%a%.%a") then
    lw[n] = lw[n]:sub(1, -2)
    orig[n] = orig[n]:sub(1, -2)
    st[n] = stem(lw[n])
    at[n][2] = at[n][2] - 1
  end
  return orig, lw, st, at
end
M.tokens = function(text) return select(2, tokens(text)) end

-- durations

local UNIT <const> = {
  s = 1, sec = 1, secs = 1, second = 1, seconds = 1, m = 60, min = 60, mins = 60, minute = 60, minutes = 60, mn = 60,
  h = 3600, hr = 3600, hrs = 3600, hour = 3600, hours = 3600, d = 86400, day = 86400, days = 86400, w = 604800,
  wk = 604800, wks = 604800, week = 604800, weeks = 604800,
}

local function duration(s, bare)
  s = " " .. s .. " "
  s = s:gsub(" (%a+)%-(%a+) ", " %1 %2 ")
  s = s:gsub(" an? (few) ", " %1 "):gsub(" an? (couple) ", " %1 "):gsub(" couple of ", " couple ")
  s = s:gsub("%f[%a](%a+)%f[%A]", function(w)
    local v = NUMS[w]
    if v and v >= 1 then return tostring(v) end
  end)
  s = s:gsub("(%d+) (%d) ", function(a, b) return tostring(tonumber(a) + tonumber(b)) .. " " end)
  s = s:gsub(" and an? half", " and_half")
  s = s:gsub(" half an? (%a+)", " 0.5 %1"):gsub(" quarter of an? (%a+)", " 0.25 %1"):gsub(" an? quarter (%a+)", " 0.25 %1")
  s = s:gsub(" an? (%a+)", " 1 %1"):gsub("^ (%a+) and_half", " 1 %1 and_half")
  s = s:gsub("([%d.]+) ?(%a+) and_half", function(n, u) return tostring(tonumber(n) + 0.5) .. " " .. u end)
  s = s:gsub("([%d.]+) and_half (%a+)", function(n, u) return tostring(tonumber(n) + 0.5) .. " " .. u end)
  local total, pos, any, last = 0, 1, false, nil
  while true do
    local a, b, n, u = s:find("^%s*(%d*%.?%d+)%s*(%a+)%.?", pos)
    if not a then break end
    local mult = UNIT[u]
    if not mult or not tonumber(n) then return nil end
    total, any, last, pos = total + tonumber(n) * mult, true, mult, b + 1
    local _, e = s:find("^%s*and%f[%A]", pos)
    if not e then _, e = s:find("^%s*,", pos) end
    if e then pos = e + 1 end
  end
  if any then
    local tail = s:match("^%s*(%d+)%s*$", pos)
    if tail and last and last > 60 then total = total + tonumber(tail) * last / 60
    elseif not s:find("^%s*$", pos) then return nil end
    if total > 3.2e9 then return nil end
    return math.tointeger(total) or total
  end
  if bare then
    local n = tonumber(s:match("^%s*([%d.]+)%s*$"))
    if n and n > 0 then return math.tointeger(n * 60) or n * 60 end
    local mm, ss = s:match("^%s*(%d+):(%d%d)%s*$")
    if mm then return mm * 60 + ss end
  end
end

---Seconds from "10m", "1h30", "2 hours", "an hour and a half", "half an hour". A bare number is minutes.
function M.duration(text)
  if type(text) == "number" then return text end
  return text and duration(low(tostring(text)), true)
end

-- dates

local WEEK <const> = { sun = 1, sunday = 1, mon = 2, monday = 2, tue = 3, tues = 3, tuesday = 3, wed = 4, weds = 4,
                       wednesday = 4, thu = 5, thur = 5, thurs = 5, thursday = 5, fri = 6, friday = 6, sat = 7,
                       saturday = 7 }
local MONTH <const> = { jan = 1, january = 1, feb = 2, february = 2, mar = 3, march = 3, apr = 4, april = 4, may = 5,
                        jun = 6, june = 6, jul = 7, july = 7, aug = 8, august = 8, sep = 9, sept = 9, september = 9,
                        oct = 10, october = 10, nov = 11, november = 11, dec = 12, december = 12 }
local PART <const> = { morning = 9, afternoon = 14, evening = 18, night = 21, tonight = 20, noon = 12, midday = 12,
                       midnight = 0, eod = 17, lunch = 12, lunchtime = 12, breakfast = 8, dinner = 19 }
local EXACT <const> = { noon = true, midday = true, midnight = true }
local FILL <const> = { on = true, at = true, by = true, the = true, due = true, ["@"] = true, of = true, around = true,
                       before = true, starting = true }
local HOLIDAY <const> = {
  christmas = { 12, 25 }, xmas = { 12, 25 }, halloween = { 10, 31 }, valentines = { 2, 14 }, ["valentine's"] = { 2, 14 },
  ["new year's"] = { 1, 1 }, newyear = { 1, 1 }, ["christmas eve"] = { 12, 24 }, ["new year's eve"] = { 12, 31 },
  ["new years eve"] = { 12, 31 }, ["new years"] = { 1, 1 }, ["new year"] = { 1, 1 }, ["nye"] = { 12, 31 },
  ["independence day"] = { 7, 4 },
}
local TOMORROW <const> = { tomorrow = true, tmrw = true, tmr = true, tomorow = true, tommorow = true, tommorrow = true }
local RECUR <const> = { daily = "day", weekly = "week", monthly = "month", yearly = "year", annually = "year",
                        nightly = "day", weekdays = "weekday", weekends = "weekend", hourly = "hour" }

local function mk(y, m, d, h, mi)
  return os.time { year = y, month = m, day = d, hour = h or 0, min = mi or 0, sec = 0 }
end

local function clock(t, nx)
  local h, sep, m, ap = t:match("^(%d%d?)([:.])(%d%d)([ap]?)%.?m?%.?$")
  -- "3.50" is a price or a version unless am/pm says it's a time.
  if sep == "." and ap == "" then h = nil end
  local used = 1
  if not h then
    h, ap = t:match("^(%d%d?)([ap])%.?m?%.?$")
    m = 0
  end
  if not h then
    h = t:match("^(%d%d?)$")
    m = 0
    if h and nx then
      local a = nx:match("^([ap])%.?m%.?$")
      if a then ap, used = a, 2
      elseif nx == "o'clock" or nx == "oclock" then used = 2 end
    end
    if h and used == 1 then
      h = tonumber(h)
      if h <= 23 then return h, 0, 1, h >= 13 and "24" or nil, true end
      return nil
    end
  end
  if not h then return nil end
  h, m = tonumber(h), tonumber(m)
  if h > 23 or m > 59 or (ap ~= "" and ap and h > 12) then return nil end
  if ap == "p" and h < 12 then h = h + 12 end
  if ap == "a" and h == 12 then h = 0 end
  return h, m, used, (ap ~= "" and ap) or (h > 12 or (t:find("^0") ~= nil)) and "24" or nil
end


local loc
local function location()
  if loc then return loc end
  local o = opt("location", "")
  local la, lo = tostring(o):match("^%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)")
  if la then return { tonumber(la), tonumber(lo), true } end
  local off = zwei.time.zone.here() / 3600
  return { 40, off * 15, false }
end
function M.locate(lat, lon) loc = lat and { lat, lon, true } or nil end

local rad <const>, deg <const> = math.pi / 180, 180 / math.pi
local function sun(y, mo, d, rise)
  local lat, lon = table.unpack(location())
  local n = os.date("*t", mk(y, mo, d, 12)).yday
  local lh = lon / 15
  local t = n + ((rise and 6 or 18) - lh) / 24
  local ma = 0.9856 * t - 3.289
  local l = (ma + 1.916 * math.sin(ma * rad) + 0.020 * math.sin(2 * ma * rad) + 282.634) % 360
  local ra = (math.atan(0.91764 * math.tan(l * rad)) * deg) % 360
  ra = (ra + floor(l / 90) * 90 - floor(ra / 90) * 90) / 15
  local sd = 0.39782 * math.sin(l * rad)
  local cd = math.cos(math.asin(sd))
  local ch = (math.cos(90.833 * rad) - sd * math.sin(lat * rad)) / (cd * math.cos(lat * rad))
  if ch > 1 or ch < -1 then return nil end
  local hh = (rise and 360 - math.acos(ch) * deg or math.acos(ch) * deg) / 15
  local ut = (hh + ra - 0.06571 * t - 6.622 - lh) % 24
  local mid = mk(y, mo, d, 0)
  local base = mid + zwei.time.zone.here(mid)
  local r = base + floor(ut * 3600)
  if r < mid then r = r + 86400 elseif r >= mid + 86400 then r = r - 86400 end
  return r
end

local function civil(t)
  local at = mk(t.year, t.month, t.day, 12)
  return math.floor((at + zwei.time.zone.here(at)) / 86400)
end

local function next_occurrence(r, after, anchor)
  local freq, stride = r.freq, r.interval or 1
  if freq == "interval" then
    if type(r.every) ~= "number" or r.every < 1 then return nil end
    return anchor + math.max(1, math.floor((after - anchor) / r.every) + 1) * r.every
  end
  local start, base = os.date("*t", math.max(after, anchor)), os.date("*t", anchor)
  local function when(y, mo, d)
    if r.sun then return sun(y, mo, d, r.sun == "rise") end
    return mk(y, mo, d, r.hour, r.minute)
  end
  if freq == "month" or freq == "year" then
    local months = freq == "month" and stride or stride * 12
    local m = base.year * 12 + (freq == "month" and base.month or r.month) - 1
    local skip = math.max(0, (start.year * 12 + start.month - 1 - m) // months)
    for step = skip, skip + 24 do
      local ym = m + step * months
      local y, mo = ym // 12, ym % 12 + 1
      local date = os.date("*t", mk(y, mo, r.day, 12))
      if date.month == mo then
        local at = when(y, mo, r.day)
        if at and at > after and at >= anchor then return at end
      end
    end
    return nil
  end
  local base_day = civil(base)
  local base_weekday = (base.wday + 5) % 7
  local days = {}
  for _, w in ipairs(r.days or {}) do days[w] = true end
  for offset = 0, math.max(370, 7 * stride) do
    local t = os.date("*t", mk(start.year, start.month, start.day + offset, 12))
    local diff = civil(t) - base_day
    local wd = (t.wday + 5) % 7
    local week = (diff + base_weekday) // 7
    local match
    if freq == "week" then
      match = (days[t.wday] or not r.days and t.wday == base.wday) and week % stride == 0
    elseif freq == "weekday" then
      match = wd < 5 and (week * 5 + wd - base_weekday) % stride == 0
    elseif freq == "weekend" then
      match = wd >= 5 and (week * 2 + wd - base_weekday) % stride == 0
    else
      match = diff % stride == 0
    end
    if match then
      local at = when(t.year, t.month, t.day)
      if at and at > after and at >= anchor then return at end
    end
  end
end

local function dur_at(w, i, n)
  for k = math.min(n, i + 5), i, -1 do
    local secs = duration(table.concat(w, " ", i, k), false)
    if secs then return secs, k end
  end
end

local function pdate(w, i0, i1, now)
  local S = {}
  local i = i0
  local any = false
  while i <= i1 do
    local t, nx, n2 = w[i], i < i1 and w[i + 1] or nil, i + 1 < i1 and w[i + 2] or nil
    local step = 1
    local h, m, used, ap, bare = clock(t, nx)
    if h and (not bare or (i > i0 and (w[i - 1] == "at" or w[i - 1] == "@" or w[i - 1] == "around" or w[i - 1] == "by"))) then
      if S.h then return nil end
      S.h, S.m, S.ap, step = h, m, ap, used
      if bare and nx and PART[nx] and not EXACT[nx] then S.part, step = PART[nx], 2 end
    elseif t == "now" or (t == "right" and nx == "now") then
      S.rel, step = 0, t == "right" and 2 or 1
    elseif t == "today" or t == "tod" then S.day = 0
    elseif t == "tonight" then S.day, S.part = 0, 20
    elseif TOMORROW[t] then
      S.day = 1
      if nx and (PART[nx] and not EXACT[nx]) then S.part, step = PART[nx], 2 end
    elseif t == "yesterday" then S.day = -1
    elseif t == "day" and nx == "after" and (n2 and TOMORROW[n2]) then S.day, step = 2, 3
    elseif t == "day" and nx == "before" and n2 == "yesterday" then S.day, step = -2, 3
    elseif (t == "next" or t == "this" or t == "coming" or t == "last") and nx then
      step = 2
      if WEEK[nx] then S.wday, S.next, S.back = WEEK[nx], t == "next", t == "last"
      elseif nx == "week" then S.week = t == "last" and -1 or t == "this" and 0 or 1
      elseif nx == "month" then S.mon = t == "last" and -1 or t == "this" and 0 or 1
      elseif nx == "year" then S.year1 = t == "last" and -1 or t == "this" and 0 or 1
      elseif nx == "weekend" then S.wday, S.next, S.back = 7, t == "next", t == "last"
      elseif PART[nx] and t == "this" then S.day, S.part = 0, PART[nx]
      else return nil end
    elseif WEEK[t] and (#t > 3 or i > i0 or i1 > i0 or t == "fri" or t == "mon" or t == "tue" or t == "thu") then
      S.wday = WEEK[t]
      if nx and PART[nx] and not EXACT[nx] then S.part, step = PART[nx], 2 end
    elseif t == "weekend" then S.wday = 7
    elseif (t == "in" or t == "after" or t == "within") and nx then
      if (nx == "the" and n2 and PART[n2]) then S.part, step = PART[n2], 3
      else
        local secs, k = dur_at(w, i + 1, i1)
        if not secs then return nil end
        S.rel, step = secs, k - i + 1
      end
    elseif t == "every" or t == "each" then
      if not nx then return nil end
      step = 2
      if nx == "other" then S.interval, nx, step = 2, n2, 3 end
      if nx == "day" or nx == "night" or nx == "morning" or nx == "evening" then
        S.recur = "day"
        if PART[nx] and nx ~= "day" then S.part = PART[nx] end
      elseif nx == "weekday" or nx == "weekdays" or nx == "workday" then S.recur = "weekday"
      elseif nx == "weekend" then S.recur = "weekend"
      elseif nx == "week" or nx == "month" or nx == "year" or nx == "hour" then S.recur = nx
      elseif nx and WEEK[nx] then
        S.recur, S.days = "week", { WEEK[nx] }
        local k = i + step
        while k + 1 <= i1 and (w[k] == "and" or w[k] == "&") and WEEK[w[k + 1]] do
          S.days[#S.days + 1] = WEEK[w[k + 1]]
          k = k + 2
        end
        step = k - i
      else
        local secs, k = dur_at(w, i + 1, i1)
        if not secs then return nil end
        S.recur, S.every, step = "interval", secs, k - i + 1
      end
    elseif RECUR[t] then S.recur = RECUR[t]
    elseif MONTH[t] or MONTH[(t:gsub("%.$", ""))] then
      local mo = MONTH[t] or MONTH[(t:gsub("%.$", ""))]
      local dd = nx and nx:match("^(%d%d?)%a*,?$")
      if dd then
        S.md, step = { mo, tonumber(dd) }, 2
        local yy = n2 and n2:match("^(%d%d%d%d)$")
        if yy then S.md[3], step = tonumber(yy), 3 end
      elseif t ~= "may" and t ~= "mar" and #t > 2 then
        S.md = { mo, 1 }
        local yy = nx and nx:match("^(%d%d%d%d)$")
        if yy then S.md[3], step = tonumber(yy), 2 end
      else return nil end
    elseif t:match("^%d%d?st$") or t:match("^%d%d?nd$") or t:match("^%d%d?rd$") or t:match("^%d%d?th$")
        or (t:match("^%d%d?$") and nx and (MONTH[nx] or nx == "of")) then
      local dd = tonumber(t:match("^(%d+)"))
      local k = i + 1
      if w[k] == "of" then k = k + 1 end
      local mo = k <= i1 and MONTH[w[k]]
      if not mo then return nil end
      S.md, step = { mo, dd }, k - i + 1
      local yy = k + 1 <= i1 and w[k + 1]:match("^(%d%d%d%d)$")
      if yy then S.md[3], step = tonumber(yy), step + 1 end
    elseif t:match("^%d%d%d%d%-%d%d?%-%d%d?") then
      local y, mo, d, rest = t:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)(.*)$")
      S.ymd = { tonumber(y), tonumber(mo), tonumber(d) }
      if rest and rest ~= "" then
        local hh, mm, tail = rest:match("^t(%d%d?):(%d%d)(.*)$")
        if not hh then return nil end
        local sec, zone = tail:match("^:(%d%d)(.*)$")
        S.h, S.m, S.sec, S.ap = tonumber(hh), tonumber(mm), tonumber(sec) or 0, "24"
        if S.h > 23 or S.m > 59 or S.sec > 59 then return nil end
        zone = zone or tail
        if zone == "z" then S.offset = 0
        elseif zone ~= "" then
          local sign, zh, zm = zone:match("^([+-])(%d%d):?(%d%d)$")
          zh, zm = tonumber(zh), tonumber(zm)
          if not zh or zh > 23 or zm > 59 then return nil end
          S.offset = (zh * 3600 + zm * 60) * (sign == "-" and -1 or 1)
        end
      end
    elseif t:match("^%d%d?/%d%d?") then
      local mo, d, y = t:match("^(%d%d?)/(%d%d?)/?(%d*)$")
      if not mo then return nil end
      if #y == 2 then y = "20" .. y end
      S.md = { tonumber(mo), tonumber(d), tonumber(y) }
    elseif HOLIDAY[t .. " " .. (nx or "") .. " " .. (n2 or "")] then
      S.md, step = { table.unpack(HOLIDAY[t .. " " .. nx .. " " .. n2]) }, 3
    elseif nx and HOLIDAY[t .. " " .. nx] then
      S.md, step = { table.unpack(HOLIDAY[t .. " " .. nx]) }, 2
    elseif HOLIDAY[t] then
      S.md = { table.unpack(HOLIDAY[t]) }
      if nx == "day" then step = 2 end
    elseif t == "sunset" or t == "sunrise" or t == "dusk" or t == "dawn" then
      S.sun = (t == "sunrise" or t == "dawn") and "rise" or "set"
    elseif t == "end" and nx == "of" and n2 then
      step = 3
      if w[i + 2] == "the" then n2, step = w[i + 3], 4 end
      if n2 == "day" then S.day, S.h, S.m, S.ap = 0, 17, 0, "24"
      elseif n2 == "week" then S.wday, S.h, S.m, S.ap = 6, 17, 0, "24"
      elseif n2 == "month" then S.eom = true
      else return nil end
    elseif PART[t] then
      S.part = PART[t]
      if EXACT[t] then S.h, S.m, S.ap = PART[t], 0, "24" end
    elseif t:match("^%d%d?$") and nx and UNIT[nx] and i + 2 <= i1 and (w[i + 2] == "from" or w[i + 2] == "later") then
      local secs, k = dur_at(w, i, i1)
      if not secs then return nil end
      S.rel, step = secs, k - i + 1
      if w[k + 1] == "from" and w[k + 2] == "now" then step = step + 2
      elseif w[k + 1] == "later" then step = step + 1
      else return nil end
    elseif t:match("^%d") and i + 1 <= i1 and (w[i + 1] == "ago" or UNIT[w[i + 1]]) then
      local secs, k = dur_at(w, i, i1)
      if not secs or w[k + 1] ~= "ago" then return nil end
      S.rel, step = -secs, k - i + 2
    elseif FILL[t] and i < i1 then
      any = any
    else
      return nil
    end
    if not FILL[t] or step > 1 then any = true end
    i = i + step
  end
  if not any then return nil end

  now = now or os.time()
  local T = os.date("*t", now)
  local y, mo, d = T.year, T.month, T.day
  local hasday = false
  local function shift(days)
    local x = os.date("*t", mk(y, mo, d, 12) + days * 86400)
    y, mo, d = x.year, x.month, x.day
  end
  local function hour()
    local h, m = S.h, S.m or 0
    if h and not S.ap then
      if S.part and S.part >= 12 and h < 12 then h = h + 12
      elseif not S.part and h >= 1 and h <= 7 then h = h + 12 end
    end
    if not h and S.part then h, m = S.part, 0 end
    return h, m
  end
  local h, m = hour()
  if S.rel then
    local t = now + S.rel
    if not h or math.abs(S.rel) < 86400 then
      return { t = t, time = true, rel = S.rel }
    end
    local x = os.date("*t", t)
    y, mo, d, hasday = x.year, x.month, x.day, true
  end
  if S.day then shift(S.day); hasday = true end
  local function valid_day()
    local check = os.date("*t", mk(y, mo, d, 12))
    return check.year == y and check.month == mo and check.day == d
  end
  if S.ymd then
    y, mo, d = table.unpack(S.ymd)
    if not valid_day() then return nil end
    hasday = true
  end
  if S.md then
    mo, d = S.md[1], S.md[2]
    if S.md[3] then y = S.md[3]
    elseif mk(y, mo, d, 23, 59) < now then y = y + 1 end
    if not S.md[3] and mo == 2 and d == 29 then
      while not valid_day() do y = y + 1 end
    end
    if not valid_day() then return nil end
    hasday = true
  end
  if S.eom then
    local x = os.date("*t", mk(y, mo + 1, 1, 12) - 86400)
    y, mo, d, hasday = x.year, x.month, x.day, true
  end
  if S.week then
    local ahead = (2 - T.wday) % 7
    if S.week == 1 then shift(ahead == 0 and 7 or ahead)
    elseif S.week == -1 then shift(ahead - 14 + (ahead == 0 and 7 or 0))
    else shift(ahead == 0 and 0 or ahead - 7) end
    hasday = true
  end
  if S.mon then
    local x = os.date("*t", mk(y, mo + S.mon, 1, 12))
    y, mo, d, hasday = x.year, x.month, 1, true
  end
  if S.year1 then y, mo, d, hasday = y + S.year1, 1, 1, true end
  if S.wday and not S.recur then
    if S.back then
      local back = (T.wday - S.wday) % 7
      shift(-(back == 0 and 7 or back))
    else
      local ahead = (S.wday - T.wday) % 7
      if ahead == 0 then
        local later = h and mk(y, mo, d, h, m) > now
        if S.next or not later then ahead = 7 end
      end
      shift(ahead)
    end
    hasday = true
  end
  local function at() return mk(y, mo, d, h or 9, m or 0) end
  if S.recur then
    local freq = S.recur
    if freq == "interval" or freq == "hour" then
      local every = S.every or 3600 * (S.interval or 1)
      if every < 1 then return nil end
      return { t = now + every, time = true, recur = { freq = "interval", every = every } }
    end
    local recur = { freq = freq, days = S.days, interval = S.interval, hour = h or 9, minute = m or 0,
                    sun = S.sun, day = d, month = mo }
    local anchor = mk(y, mo, d, 0)
    local interval = recur.interval
    recur.interval = nil
    local t = next_occurrence(recur, now, anchor)
    if not t then return nil end
    recur.anchor, recur.interval = t, interval
    return { t = t, time = h ~= nil or S.sun ~= nil, sun = S.sun,
             approx = S.sun ~= nil and not location()[3], recur = recur }
  end
  if S.sun then
    local t = sun(y, mo, d, S.sun == "rise")
    if t and not hasday and t <= now then shift(1); t = sun(y, mo, d, S.sun == "rise") end
    return t and { t = t, time = true, sun = S.sun, approx = not location()[3] }
  end
  if not hasday and not h then return nil end
  if not hasday and h and mk(y, mo, d, h, m) <= now then shift(1) end
  local t = at() + (S.sec or 0)
  if S.offset then t = t + zwei.time.zone.here(t) - S.offset end
  return { t = t, time = h ~= nil, allday = h == nil }
end

local ORD <const> = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }
local FREQ <const> = { day = "Every day", weekday = "Every weekday", weekend = "Every weekend", week = "Every week",
                       month = "Every month", year = "Every year" }

-- The Mac's 12 or 24 hour clock.
local function clock12(t) return zwei.time.stamp(t, "time") end
M.clock = clock12

local function dayname(t, now)
  now = now or os.time()
  local a, b = os.date("*t", t), os.date("*t", now)
  local diff = floor((mk(a.year, a.month, a.day, 12) - mk(b.year, b.month, b.day, 12)) / 86400 + 0.5)
  if diff == 0 then return "Today" end
  if diff == 1 then return "Tomorrow" end
  if diff == -1 then return "Yesterday" end
  if diff > 1 and diff < 7 then return ORD[a.wday] end
  local s = os.date("%a, %b ", t) .. a.day
  if a.year ~= b.year then s = s .. ", " .. a.year end
  return s
end

---A short label: "Tomorrow at 9:00 AM", "Fri, Dec 25", "Every weekday at 8:00 AM".
function M.label(d)
  if type(d) == "number" then d = { t = d, time = true } end
  if not d then return "" end
  local r = d.recur
  if r then
    local head
    if r.freq == "interval" then return "Every " .. zwei.time.fmt(r.every, "long") end
    if r.days then
      local names = {}
      for i, x in ipairs(r.days) do names[i] = ORD[x] end
      head = "Every " .. table.concat(names, " and ")
    else
      head = FREQ[r.freq] or "Repeating"
    end
    if r.interval == 2 then head = head:gsub("^Every ", "Every other ") end
    if d.sun then return head .. " at " .. (d.sun == "rise" and "sunrise" or "sunset") end
    return d.time and (head .. " at " .. clock12(d.t)) or head
  end
  local day = dayname(d.t)
  if d.sun then return day .. " at " .. (d.sun == "rise" and "sunrise" or "sunset") .. " (" .. (d.approx and "≈" or "") .. clock12(d.t) .. ")" end
  if not d.time then return day end
  return day .. " at " .. clock12(d.t)
end

local function native_date(text)
  if zwei.headless or not opt("native", true) then return nil end
  local r = N.host("nl.date", { text = text })
  if type(r) == "table" and r[1] then return r end
end

---Parse a whole phrase as a date: "tomorrow 9am", "next fri at 3", "in 2 hours", "dec 25", "every weekday at 8".
---Returns `{t, time, allday, recur?, rel?}` or nil. Falls back to NSDataDetector in the app.
function M.date(text, o)
  if text == nil then return nil end
  if type(text) == "number" then return { t = text, time = true } end
  local _, w = tokens(tostring(text))
  if #w == 0 then return nil end
  local d = pdate(w, 1, #w, o and o.now)
  if d then
    d.label = M.label(d)
    return d
  end
  if o and o.native == false then return nil end
  local hits = native_date(tostring(text))
  local h = hits and hits[1]
  if h and h.text and #h.text >= #tostring(text) * 0.6 then
    return { t = floor(h.t), time = not h.allday, allday = h.allday, native = true, label = M.label { t = h.t, time = not h.allday } }
  end
end

---Find a date inside text: returns the date, the text without it, and the matched words.
function M.extract(text, o)
  local orig, w = tokens(text)
  local n = #w
  local best
  for i = 1, n do
    for j = n, i, -1 do
      if (not best or j - i > best[2] - best[1]) then
        local single = i == j and (WEEK[w[i]] and #w[i] <= 3 or w[i]:match("^%d+$"))
        if not single and not FILL[w[i]] then
          local d = pdate(w, i, j, o and o.now)
          if d then
            local a = i
            while a > 1 and FILL[w[a - 1]] and w[a - 1] ~= "the" do a = a - 1 end
            best = { a, j, d }
          end
        end
      end
    end
  end
  if not best then
    local hits = not (o and o.native == false) and native_date(text)
    if hits and hits[1] then
      local h = hits[1]
      local rest = text:gsub(h.text:gsub("%p", "%%%0"), "", 1):gsub("%s+", " ")
      return { t = floor(h.t), time = not h.allday, native = true, label = M.label { t = h.t, time = not h.allday } },
        zwei.str.trim(rest), h.text
    end
    return nil, text
  end
  local rest = {}
  for k = 1, n do
    if k < best[1] or k > best[2] then rest[#rest + 1] = orig[k] end
  end
  local d = best[3]
  d.label = M.label(d)
  return d, table.concat(rest, " "), table.concat(orig, " ", best[1], best[2])
end

---A time range from "today", "yesterday", "this week", "last week", "past 3 days", "this month", "since monday".
function M.period(text)
  local _, w = tokens(type(text) == "string" and text or "")
  return M._period(w, 1, #w)
end

function M._period(w, i, j)
  local s = table.concat(w, " ", i, j):gsub("^from ", ""):gsub("^in ", ""):gsub("^during ", "")
  local now = os.time()
  local T = os.date("*t", now)
  local today = mk(T.year, T.month, T.day)
  local function days(n) return today - n * 86400 end
  local monday = days((T.wday - 2) % 7)
  if s == "today" then return { from = today, to = now, label = "Today" } end
  if s == "yesterday" then return { from = days(1), to = today, label = "Yesterday" } end
  if s == "this week" then return { from = monday, to = now, label = "This Week" } end
  if s == "last week" or s == "past week" then return { from = monday - 7 * 86400, to = monday, label = "Last Week" } end
  if s == "this month" then return { from = mk(T.year, T.month, 1), to = now, label = "This Month" } end
  if s == "last month" or s == "past month" then
    return { from = mk(T.year, T.month - 1, 1), to = mk(T.year, T.month, 1), label = "Last Month" }
  end
  if s == "this year" then return { from = mk(T.year, 1, 1), to = now, label = "This Year" } end
  if s == "last year" then return { from = mk(T.year - 1, 1, 1), to = mk(T.year, 1, 1), label = "Last Year" } end
  if s == "recently" or s == "recent" then return { from = days(7), to = now, label = "Recently" } end
  local n, u = s:match("^[lp]a?st (%w+) (%a+)$")
  if not n then u = s:match("^[lp]a?st (%a+)$") n = "1" end
  if n and u then
    local k, mult = number(n), UNIT[u]
    if k and mult and mult >= 3600 then
      local word = ({ [3600] = "hour", [86400] = "day", [604800] = "week" })[mult] or u
      return { from = now - k * mult, to = now, label = "Past " .. (k == 1 and word or zwei.str.plural(k, word)) }
    end
  end
  local since = s:match("^since (.+)$")
  if since then
    local _, sw = tokens(since)
    local d = pdate(sw, 1, #sw)
    if d then
      if d.t > now then d.t = d.t - 7 * 86400 end
      local x = os.date("*t", d.t)
      return { from = mk(x.year, x.month, x.day), to = now, label = "Since " .. dayname(d.t) }
    end
  end
  local _, sw = tokens(s)
  local d = #sw > 0 and pdate(sw, 1, #sw)
  if d and not d.time then
    local x = os.date("*t", d.t)
    local a = mk(x.year, x.month, x.day)
    if a > now then a = a - (d.recur and 0 or 7 * 86400) end
    return { from = a, to = a + 86400, label = dayname(a) }
  end
end

-- apps

local apps, appgen
local ALIAS <const> = { vscode = "Visual Studio Code", code = "Visual Studio Code", chrome = "Google Chrome",
                        iterm = "iTerm", iterm2 = "iTerm", word = "Microsoft Word", excel = "Microsoft Excel",
                        powerpoint = "Microsoft PowerPoint", outlook = "Microsoft Outlook", teams = "Microsoft Teams",
                        settings = "System Settings", preferences = "System Settings", ["app store"] = "App Store",
                        terminal = "Terminal", finder = "Finder", firefox = "Firefox", ["activity monitor"] = "Activity Monitor" }

local function appindex()
  local ok, list = pcall(zwei.app.list)
  if not ok or not list then return apps or {} end
  if apps and appgen == list then return apps end
  apps, appgen = {}, list
  local by = {}
  for _, a in ipairs(list) do
    local name = a.name or ""
    local k = low(name)
    if not by[k] then by[k] = a end
    local bare = k:gsub("^microsoft ", ""):gsub("^google ", ""):gsub("^adobe ", "")
    if not by[bare] then by[bare] = a end
    local tight = k:gsub("[%s%-]", "")
    if not by[tight] then by[tight] = a end
  end
  by.finder = by.finder or { name = "Finder", path = "/System/Library/CoreServices/Finder.app", id = "com.apple.finder" }
  for alias, name in pairs(ALIAS) do
    if not by[alias] and by[low(name)] then by[alias] = by[low(name)] end
  end
  apps = by
  return apps
end

---An installed app by name or alias ("chrome", "vscode", "iterm"), or nil.
function M.app(name)
  if not name or name == "" then return nil end
  local k = low(name):gsub("%.app$", "")
  local idx = appindex()
  return idx[k] or idx[(k:gsub("[%s%-]", ""))]
end

-- folders and kinds

local HOME <const> = os.getenv("HOME") or "~"
local FOLDERS <const> = {
  downloads = "~/Downloads", download = "~/Downloads", desktop = "~/Desktop", documents = "~/Documents",
  docs = "~/Documents", home = "~", pictures = "~/Pictures", photos = "~/Pictures", music = "~/Music",
  movies = "~/Movies", videos = "~/Movies", applications = "/Applications", apps = "/Applications",
  ["icloud"] = "~/Library/Mobile Documents/com~apple~CloudDocs", ["icloud drive"] = "~/Library/Mobile Documents/com~apple~CloudDocs",
  trash = "~/.Trash", library = "~/Library", projects = "~/Projects", dev = "~/Developer", developer = "~/Developer",
  code = "~/Code", screenshots = "~/Desktop",
}

local function home_short(p) return p:sub(1, #HOME) == HOME and "~" .. p:sub(#HOME + 1) or p end
local function home_long(p) return p:sub(1, 1) == "~" and HOME .. p:sub(2) or p end

function M.folder(s)
  local trimmed = zwei.str.trim(s)
  if trimmed:find("^[~/]") then return home_long(trimmed) end
  s = low(s):gsub("^the ", ""):gsub("^my ", ""):gsub(" folder$", ""):gsub(" directory$", "")
  local f = FOLDERS[s]
  if f then return home_long(f) end
end

local KINDS <const> = {
  pdf = { "PDF", "com.adobe.pdf", "pdf" }, image = { "Images", "public.image" }, photo = { "Photos", "public.image" },
  picture = { "Images", "public.image" }, screenshot = { "Screenshots", "public.image", nil, "Screenshot" },
  video = { "Videos", "public.movie" }, movie = { "Videos", "public.movie" }, song = { "Audio", "public.audio" },
  music = { "Audio", "public.audio" }, audio = { "Audio", "public.audio" }, doc = { "Documents", "public.content" },
  document = { "Documents", "public.content" }, spreadsheet = { "Spreadsheets", "public.spreadsheet" },
  presentation = { "Presentations", "public.presentation" }, slide = { "Presentations", "public.presentation" },
  zip = { "Archives", "public.archive" }, archive = { "Archives", "public.archive" },
  folder = { "Folders", "public.folder" }, app = { "Apps", "com.apple.application-bundle" },
  text = { "Text", "public.plain-text" }, code = { "Source Code", "public.source-code" },
  markdown = { "Markdown", "net.daringfireball.markdown", "md" }, dmg = { "Disk Images", "com.apple.disk-image", "dmg" },
  file = { "Files" }, word = { "Word Documents", "org.openxmlformats.wordprocessingml.document", "docx" },
  keynote = { "Keynote", "com.apple.keynote.key", "key" }, csv = { "CSV", "public.comma-separated-values-text", "csv" },
  link = { "Links", "public.url" }, url = { "Links", "public.url" }, gif = { "GIFs", "com.compuserve.gif", "gif" },
  png = { "PNG", "public.png", "png" }, jpg = { "JPEG", "public.jpeg", "jpg" }, jpeg = { "JPEG", "public.jpeg", "jpg" },
  mp3 = { "MP3", "public.mp3", "mp3" }, mp4 = { "MP4", "public.mpeg-4", "mp4" }, json = { "JSON", "public.json", "json" },
}

function M.kind(s)
  local k = KINDS[stem(low(s))] or KINDS[low(s)]
  if k then return { name = stem(low(s)), title = k[1], uti = k[2], ext = k[3], prefix = k[4] } end
end

local LANGS <const> = { english = "en", spanish = "es", french = "fr", german = "de", italian = "it", portuguese = "pt",
                        japanese = "ja", chinese = "zh", korean = "ko", russian = "ru", arabic = "ar", dutch = "nl",
                        swedish = "sv", polish = "pl", turkish = "tr", hindi = "hi", ukrainian = "uk", greek = "el",
                        danish = "da", norwegian = "no", finnish = "fi", czech = "cs", hebrew = "he", thai = "th",
                        vietnamese = "vi", indonesian = "id" }

-- slot types

local SLOTS = {}
M.slots = SLOTS

---Register a slot type: `fn(low, orig, words, i, j)` returns a value or nil. `o.max` caps its words; `o.free` marks
---free text, which scores lower; `o.lazy` tries the shortest span first.
function M.slot(name, fn, o)
  o = o or {}
  SLOTS[name] = { parse = fn, max = o.max, free = o.free, lazy = o.lazy, fmt = o.fmt }
end

local STOP_NAME <const> = { about = true, that = true, saying = true, re = true, to = true, with = true, ["and"] = true,
                            the = true, a = true, my = true, regarding = true, on = true, at = true, ["in"] = true,
                            tomorrow = true, today = true }

M.slot("text", function(_, orig) return orig end, { free = true, lazy = true })
M.slot("word", function(_, orig) return orig end, { max = 1 })
M.slot("number", function(l)
  local n = number(l)
  if n then return n end
  if l:find("[%d)][%s]*[-+*/^%%]") and not l:find("[^%d%s.+%-*/^%%()]") then
    local r = zwei.calc.eval(l)
    local v = r and not r.unit and r.value
    if type(v) == "number" and v == v and math.abs(v) < math.huge then return v end
  end
end, { max = 4 })
M.slot("duration", function(l) return duration(l, true) end, { max = 7, fmt = function(v) return zwei.time.fmt(v, "long") end })
M.slot("date", function(_, _, w, i, j)
  if j == i and (w[i]:match("^%d+$") or FILL[w[i]]) then return nil end
  local d = pdate(w, i, j)
  if d then d.label = M.label(d) end
  return d
end, { max = 9, fmt = function(d) return d.label end })
M.slot("time", function(_, _, w, i, j)
  local d = pdate(w, i, j)
  if d and d.time then
    d.label = M.label(d)
    return d
  end
end, { max = 5, fmt = function(d) return d.label end })
M.slot("period", function(_, _, w, i, j) return M._period(w, i, j) end, { max = 5, fmt = function(p) return p.label end })
M.slot("app", function(l)
  if STOP_NAME[l] then return nil end
  return M.app(l)
end, { max = 4, fmt = function(a) return a.name end })
M.slot("apps", function(_, orig)
  local l = low(orig)
  local out = {}
  for part in (l:gsub("%s*,%s*", " and "):gsub(" & ", " and ") .. " and "):gmatch("(.-) and ") do
    if part ~= "" then
      local a = M.app(part)
      if not a then return nil end
      out[#out + 1] = a
    end
  end
  return #out > 0 and out or nil
end, { max = 12, fmt = function(list)
  local names = {}
  for i, a in ipairs(list) do names[i] = a.name end
  if #names <= 1 then return names[1] or "" end
  return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
end })
M.slot("folder", function(l, orig) return M.folder(orig or l) end, { max = 4, fmt = home_short })
M.slot("file", function(l, orig)
  if l:find("^[~/]") then return home_long(orig) end
  return M.folder(l) or orig
end, { max = 8, free = true, lazy = true })
M.slot("contact", function(l, orig, w, i, j)
  for k = i, j do if STOP_NAME[w[k]] then return nil end end
  return orig
end, { max = 4, lazy = true })
M.slot("kind", function(l) return M.kind(l) end, { max = 1, fmt = function(k) return k.title end })
M.slot("lang", function(l)
  local code = LANGS[l]
  if code then return { name = l:gsub("^%l", string.upper), code = code } end
end, { max = 1, fmt = function(x) return x.name end })

-- patterns

local function lex(p)
  local out, i = {}, 1
  while i <= #p do
    local c = p:sub(i, i)
    if c:match("%s") then
      i = i + 1
    elseif c == "{" then
      local j = assert(p:find("}", i, true), "unclosed { in " .. p)
      out[#out + 1] = { slot = p:sub(i + 1, j - 1) }
      i = j + 1
    elseif c:match("[%[%]()|]") then
      out[#out + 1] = c
      i = i + 1
    else
      local j = p:find("[%s%[%]()|{]", i) or #p + 1
      out[#out + 1] = { lit = low(p:sub(i, j - 1)) }
      i = j
    end
  end
  return out
end

local alts

local function slotnode(s)
  local name, kind = s:match("^([%w_]+):(.+)$")
  name = name or s
  if not kind then kind = SLOTS[name] and name or "text" end
  if kind:find("[|/]") or not SLOTS[kind] then
    local map, list = {}, {}
    for choice in kind:gmatch("[^|]+") do
      local canon
      for syn in choice:gmatch("[^/]+") do
        canon = canon or syn
        map[low(syn)] = canon
      end
      list[#list + 1] = canon
    end
    return { slot = name, kind = "enum", map = map, choices = list }
  end
  return { slot = name, kind = kind }
end

local function seq(L, k)
  local nodes = {}
  while k <= #L do
    local t = L[k]
    if t == "|" or t == ")" or t == "]" then break end
    if t == "[" or t == "(" then
      local inner
      inner, k = alts(L, k + 1)
      nodes[#nodes + 1] = t == "[" and { opt = inner } or inner
      k = k + 1
    elseif t.lit then
      nodes[#nodes + 1] = { lit = t.lit, st = stem(t.lit) }
      k = k + 1
    else
      nodes[#nodes + 1] = slotnode(t.slot)
      k = k + 1
    end
  end
  return nodes, k
end

alts = function(L, k)
  local branches = {}
  while true do
    local s
    s, k = seq(L, k)
    branches[#branches + 1] = s
    if L[k] == "|" then k = k + 1 else break end
  end
  if #branches == 1 then return { seq = branches[1] }, k end
  return { alt = branches }, k
end

local function required(node, out)
  if node.lit then
    out[#out + 1] = { [node.st] = true, [node.lit] = true }
  elseif node.seq then
    for _, n in ipairs(node.seq) do required(n, out) end
  elseif node.alt then
    local set = {}
    for _, b in ipairs(node.alt) do
      local first = b[1]
      if not first or not first.lit then return out end
      set[first.st], set[first.lit] = true, true
    end
    out[#out + 1] = set
  elseif node.kind == "enum" then
    local set = {}
    for k in pairs(node.map) do
      local w = k:match("^%S+")
      set[w], set[stem(w)] = true, true
    end
    out[#out + 1] = set
  end
  return out
end

-- Fewest words a match takes: every literal and slot takes at least one.
local function least(node)
  if node.lit or node.kind then return 1 end
  local n = 0
  if node.seq then
    for _, x in ipairs(node.seq) do n = n + least(x) end
  elseif node.alt then
    for i, b in ipairs(node.alt) do
      local m = least({ seq = b })
      n = i == 1 and m or math.min(n, m)
    end
  end
  return n
end

local function compile(p)
  local root = alts(lex(p), 1)
  return { root = root, req = required(root, {}), least = least(root), src = p }
end
M.compile = compile

local function enum(node, l)
  local v = node.map[l]
  if v then return v end
  local s = {}
  for w in l:gmatch("%S+") do s[#s + 1] = stem(w) end
  return node.map[table.concat(s, " ")]
end

local function walk(node, j, C, k)
  if node.lit then
    local t = C.w[j]
    if t and (t == node.lit or C.st[j] == node.st) then
      C.lits = C.lits + 1
      C.L[C.lits] = j
      if k(j + 1) then return true end
      C.lits = C.lits - 1
    end
    return false
  elseif node.seq then
    local s = node.seq
    local function go(i, jj)
      if i > #s then return k(jj) end
      return walk(s[i], jj, C, function(j2) return go(i + 1, j2) end)
    end
    return go(1, j)
  elseif node.alt then
    for _, b in ipairs(node.alt) do
      if walk({ seq = b }, j, C, k) then return true end
    end
    return false
  elseif node.opt then
    return walk(node.opt, j, C, k) or k(j)
  end
  local n = C.n
  if j > n then return false end
  local T = node.kind == "enum" and { max = 3 } or SLOTS[node.kind]
  local hi = math.min(n, j + (T.max or n) - 1)
  local a, b, step = hi, j, -1
  if T.lazy then a, b, step = j, hi, 1 end
  for e = a, b, step do
    local key = node.kind .. "\0" .. j .. "\0" .. e
    local v = C.cache[key]
    local orig
    if T.free then
      orig = C.text:sub(C.at[j][3], C.at[e][4])
      orig = orig:match('^"(.*)"$') or orig:match("^“(.*)”$") or orig
    elseif node.kind == "apps" then
      orig = C.text:sub(C.at[j][1], C.at[e][2])
    end
    if v == nil then
      local l = table.concat(C.w, " ", j, e)
      if node.kind == "enum" then v = enum(node, l)
      else v = T.parse(l, orig or table.concat(C.o, " ", j, e), C.w, j, e) end
      if v == nil then v = false end
      if node.kind ~= "enum" then C.cache[key] = v end
    end
    if v ~= false then
      local old, oldr, oldj = C.S[node.slot], C.R[node.slot], C.J[node.slot]
      C.S[node.slot], C.R[node.slot], C.J[node.slot] = v, orig or table.concat(C.o, " ", j, e), { j, e, node.kind }
      local span = e - j + 1
      if T.free then C.free = C.free + span else C.typed = C.typed + span end
      if k(e + 1) then return true end
      if T.free then C.free = C.free - span else C.typed = C.typed - span end
      C.S[node.slot], C.R[node.slot], C.J[node.slot] = old, oldr, oldj
    end
  end
  return false
end

local function context(text, polite)
  local o, w, st, at = tokens(text)
  local n = #w
  if polite and w[n] == "please" then o[n], w[n], st[n], at[n] = nil, nil, nil, nil end
  local set = {}
  for i = 1, #w do set[w[i]], set[st[i]] = true, true end
  return { text = text, o = o, w = w, st = st, at = at, n = #w, set = set, cache = {} }
end

local function try(pat, C)
  if C.n < pat.least then return nil end
  for _, need in ipairs(pat.req) do
    local hit = false
    for word in pairs(need) do
      if C.set[word] then hit = true break end
    end
    if not hit then return nil end
  end
  C.S, C.R, C.J, C.L, C.lits, C.typed, C.free = {}, {}, {}, {}, 0, 0, 0
  if walk(pat.root, 1, C, function(j) return j == C.n + 1 end) then
    local cover = (C.lits + C.typed) / C.n
    local words = { slots = C.J, lits = table.move(C.L, 1, C.lits, 1, {}), at = C.at }
    return C.S, 60 * cover + 4 * C.lits + 2 * C.typed - C.free * 0.5, C.R, words
  end
end

---Match one pattern against text. Returns the slots and their source words, or nil.
function M.match(pattern, text)
  local pat = type(pattern) == "table" and pattern or compile(pattern)
  local C = context(text)
  if C.n == 0 then return nil end
  local S, _, R = try(pat, C)
  if not S and C.n > 1 and C.w[C.n] == "please" then
    S, _, R = try(pat, context(text, true))
  end
  return S, R
end

-- intents

local intents, byid = {}, {}
M._intents = intents

---Declare an intent: `{ "focus for {duration}", "focus {duration}", id =, title =, run = fn(slots, match) }`.
---Patterns use literal words, `[optional]`, `(a|b)`, and slots `{name}`, `{name:type}` or `{name:on/enable|off}`.
function M.define(spec, owner)
  owner = owner or spec.owner or N.owner() or "user"
  local pats = {}
  for _, p in ipairs(spec) do pats[#pats + 1] = compile(p) end
  for _, p in ipairs(spec.patterns or {}) do pats[#pats + 1] = compile(p) end
  assert(#pats > 0, "an intent needs a pattern")
  local id = owner .. "." .. (spec.id or (spec[1] or spec.patterns[1]):gsub("[^%w]+", "_"):gsub("_+$", ""))
  local it = { spec = spec, pats = pats, owner = owner, id = id }
  if byid[id] then
    for i, x in ipairs(intents) do if x.id == id then intents[i] = it end end
  else
    intents[#intents + 1] = it
  end
  byid[id] = it
  return it
end

function M.remove(owner)
  for i = #intents, 1, -1 do
    if intents[i].owner == owner then
      byid[intents[i].id] = nil
      table.remove(intents, i)
    end
  end
end

function M.list()
  local out = {}
  for i, it in ipairs(intents) do
    local pats = {}
    for k, p in ipairs(it.pats) do pats[k] = p.src end
    out[i] = { id = it.id, owner = it.owner, patterns = pats, title = type(it.spec.title) == "string" and it.spec.title or nil }
  end
  return out
end

local function fmtslot(v)
  if type(v) ~= "table" then return tostring(v) end
  if v.label then return v.label end
  if v.title then return v.title end
  if v.name then return v.name end
  if v[1] and type(v[1]) == "table" then return SLOTS.apps.fmt(v) end
  return ""
end
M.fmt = fmtslot

local function render(tpl, S, m)
  if type(tpl) == "function" then return tpl(S, m) end
  if type(tpl) ~= "string" then return nil end
  return (tpl:gsub("{([%w_]+)}", function(k) return S[k] ~= nil and fmtslot(S[k]) or "" end):gsub("%s+", " "))
end

local function enabled(it)
  local pkg = package.loaded["zwei.pkg"]
  if it.owner ~= "user" and pkg and pkg.get(it.owner) and not pkg.enabled(it.owner) then return false end
  if it.spec.when then
    local ok, v = pcall(it.spec.when)
    return ok and v
  end
  return true
end

local function finish(it, S, score, text, R, W)
  local spec = it.spec
  local m = { id = it.id, owner = it.owner, slots = S, raw = R, score = score + (spec.score or 0), text = text, spec = spec,
              words = W }
  if spec.check then
    local ok, v = pcall(spec.check, S, m)
    if not ok or not v then return nil end
  end
  local ok, title, sub, icon = pcall(function()
    return render(spec.title, S, m), render(spec.subtitle, S, m), type(spec.icon) == "function" and spec.icon(S) or spec.icon
  end)
  if not ok then return nil end
  m.title, m.subtitle, m.icon = title or text, sub, icon
  if spec.act then
    local ok, plan = pcall(spec.act, S, m)
    if ok then m.plan = plan end
  end
  return m
end

---Every intent that matches text, best first. `o.limit`, `o.owner` filter, `o.later` only schedulable ones.
function M.parse(text, o)
  o = o or {}
  if type(text) ~= "string" or #text > 16384 then return {} end
  local C = context(text)
  if C.n == 0 or C.n > 256 then return {} end
  local out = {}
  local polite = C.w[C.n] == "please" and C.n > 1 and context(text, true) or nil
  local function best_match(it, ctx)
    local best, bs, br, bw
    for _, pat in ipairs(it.pats) do
      local S, sc, R, W = try(pat, ctx)
      if S and (not bs or sc > bs) then best, bs, br, bw = S, sc, R, W end
    end
    return best, bs, br, bw
  end
  for _, it in ipairs(o.id and { byid[o.id] } or intents) do
    if (not o.owner or o.owner == it.owner) and (not o.later or it.spec.later) then
      local best, bs, br, bw = best_match(it, C)
      if polite and (not best or not best.when) then
        local S, sc, R, W = best_match(it, polite)
        if not best or S and S.when then best, bs, br, bw = S, sc, R, W end
      end
      if best and enabled(it) then
        local m = finish(it, best, bs, text, br, bw)
        if m then out[#out + 1] = m end
      end
    end
  end
  table.sort(out, function(a, b) return a.score > b.score or a.score == b.score and a.id < b.id end)
  if o.limit then
    for i = #out, o.limit + 1, -1 do out[i] = nil end
  end
  if not o.owner and not o.later and not o.id then M._last = { text = text, list = out } end
  return out
end

local DATE <const> = { date = true, time = true, duration = true, period = true }
local ENTITY <const> = { app = true, apps = true, file = true, folder = true, contact = true, kind = true }
local NUMBER <const> = { number = true, pct = true }

---Highlight spans for the best shown intent of text, reusing the last parse of the same text.
function M.spans(text)
  local lead = #text:match("^%s*")
  local s = text:sub(lead + 1)
  local list = M._last and M._last.text == s and M._last.list or M.parse(s, { limit = 4 })
  local m
  for _, x in ipairs(list) do
    if x.spec.show ~= false then m = x break end
  end
  local W = m and m.words
  if not W then return nil end
  local out = {}
  local function add(a, b, kind)
    if W.at[a] and W.at[b] then out[#out + 1] = { W.at[a][1] + lead, W.at[b][2] + lead, kind } end
  end
  for _, j in ipairs(W.lits) do add(j, j, "keyword") end
  for _, r in pairs(W.slots) do
    local k = r[3]
    local kind = DATE[k] and "date" or ENTITY[k] and "entity" or NUMBER[k] and "number" or k == "enum" and "keyword"
    if kind then add(r[1], r[2], kind) end
  end
  return out
end

---The best intent for text, or nil: `{id, title, subtitle, slots, score, plan?}`.
function M.intent(text, o)
  local list = M.parse(text, { limit = 1, owner = o and o.owner })
  return list[1]
end

local function exec(plan)
  if type(plan) ~= "table" then return end
  if plan.kit then return zwei.kit.run(plan.kit, plan.action, plan.params) end
  if plan.url then return zwei.open(plan.url) end
  if plan.open then return zwei.open(plan.open, plan.with and { with = plan.with } or nil) end
  if plan.command then return require("zwei.pkg").run(plan.command, plan.args) end
  if plan.query then return zwei.show(plan.query) end
  if plan.fn then return plan.fn(table.unpack(plan.args or {})) end
  for _, p in ipairs(plan) do exec(p) end
end
M.exec = exec

---Run a match from `parse` or `intent`.
function M.run(m)
  if type(m) == "string" then m = M.intent(m) end
  if not m then return nil, "no intent" end
  if m.spec.run then return m.spec.run(m.slots, m) end
  return exec(m.plan)
end

-- schedule

local armed = {}
local function sched() return zwei.store("nl") end

local function next_time(e, now)
  local r = e.recur
  if type(r) ~= "table" then
    local d = e.when and M.date(e.when, { now = e.t - 1 })
    r = d and d.recur
    if not r then return nil end
    e.recur = r
  end
  return next_occurrence(r, math.max(now, e.t), r.anchor or e.t)
end

local function scheduled_match(e)
  if e.intent then return M.parse(e.text, { id = e.intent, limit = 1 })[1] end
  return M.intent(e.text)
end

function M._run_scheduled(e)
  local m = scheduled_match(e)
  if not m then error("This action is no longer available", 0) end
  local ok, why = M.run(m)
  if ok == false or (ok == nil and why ~= nil) then error(why or "The action could not run", 0) end
  return ok
end

local function arm(e)
  if armed[e.id] then armed[e.id]:stop() end
  armed[e.id] = zwei.timer.at(e.t, function()
    armed[e.id] = nil
    local list = sched().later or {}
    for i, x in ipairs(list) do
      if x.id == e.id then
        local t = e.recur and next_time(e, os.time())
        if t then
          x.t, x.recur = t, e.recur
          arm(x)
        else
          table.remove(list, i)
        end
        break
      end
    end
    sched().later = list
    local ok, err = pcall(M._run_scheduled, e)
    if not ok then zwei.notify { title = "Scheduled action failed", body = e.text .. ": " .. tostring(err) } end
  end)
end

function M._later(text, when, intent)
  local d = type(when) == "table" and when or M.date(when)
  local now = os.time()
  if not d or type(d.t) ~= "number" or d.t ~= d.t or d.t <= now or d.t == math.huge then
    return nil, "Choose a future time"
  end
  local m = scheduled_match { text = text, intent = intent }
  if not m or not (m.spec.run or m.plan) then return nil, "No matching action" end
  local list = sched().later or {}
  local r = d.recur and zwei.tbl.copy(d.recur)
  if r then r.anchor = r.anchor or d.t end
  local e = { id = zwei.str.uuid(), text = text, intent = m.id, t = d.t, when = type(when) == "string" and when or nil,
              recur = r, label = d.label or M.label(d) }
  list[#list + 1] = e
  sched().later = list
  arm(e)
  return e
end

---Run an intent phrase later: `zwei.nl.later("dark mode on", "at sunset")`. Persists across restarts.
function M.later(text, when) return M._later(text, when) end

function M.scheduled() return sched().later or {} end

function M.cancel(id)
  local list = sched().later or {}
  for i, x in ipairs(list) do
    if x.id == id then
      table.remove(list, i)
      if armed[id] then armed[id]:stop() armed[id] = nil end
      break
    end
  end
  sched().later = list
end

function M.rearm()
  local now, keep = os.time(), {}
  for _, e in ipairs(sched().later or {}) do
    if e.t > now - 60 or e.recur then
      if e.t <= now and e.recur then
        local t = next_time(e, now)
        if t then e.t = t end
      end
      keep[#keep + 1] = e
      arm(e)
    end
  end
  sched().later = keep
end

-- semantic

local CONCEPTS <const> = [[
shutdown: shut down|shutdown|power off|power down|turn off computer|turn off the computer|turn off mac|switch off|turn off the mac
restart: restart|reboot|relaunch computer|reset computer
sleep: sleep|nap|suspend|hibernate|rest
lock: lock|lock screen|lock computer|lock mac
logout: log out|logout|sign out|log off
dark: dark|dark mode|night mode|dark theme|darken|black theme|darker
light: light mode|light theme|bright mode
appearance: appearance|theme
wifi: wifi|wi-fi|wireless|internet|wlan
bluetooth: bluetooth|bt
battery: battery|charge|charging|juice|power level|battery level|battery life
awake: awake|caffeinate|caffeine|stay up|no sleep|keep awake|prevent sleep|insomnia|stay on|wake
trash: trash|bin|garbage|rubbish|recycle bin|wastebasket
empty: empty|purge|clean out
volume: volume|sound|loudness|louder|quieter|softer|audio
mute: mute|silence|silent|hush|shush
next: next|skip|forward
previous: previous|prev|go back|rewind
music: music|song|track|tune|playing|now playing|spotify
clipboard: clipboard|copied|clip|pasteboard|copy history|clipboard history|paste history
password: password|passphrase|passcode
generate: generate|random|create new|make new
files: files|file|documents|docs
search: search|find|look up|lookup|locate
window: window|windows
maximize: maximize|maximise|fullscreen|full screen|bigger|enlarge|fill screen|zoom window
half: half|side|split
screenshot: screenshot|screen shot|screen capture|capture screen|snapshot
info: info|information|about|specs|specifications|system information
hidden: hidden|invisible|dotfiles|dot files
timer: timer|countdown|alarm|stopwatch
focus: focus|pomodoro|concentrate|deep work|pomo
emoji: emoji|emoticon|smiley
color: color|colour|color picker|eyedropper
calendar: calendar|event|events|agenda|meetings|schedule
task: reminder|reminders|todo|todos|to do|task|tasks
quit: quit|close app|exit|kill|terminate|force quit
settings: settings|preferences|prefs|options|config|configuration
eject: eject|unmount|disks|drives|external drive
define: define|dictionary|meaning|definition
translate: translate|translation
weather: weather|forecast
uuid: uuid|guid|unique id
display: display|monitor|screen
network: network|ip address|ip|connection
storage: storage|disk space|free space|space left
uppercase: uppercase|upper case|capitals|caps|capitalize
lowercase: lowercase|lower case
count: count|word count|how many words|character count
]]

local STOP <const> = {}
for w in ([[the a an my me to of is are what whats how much many make please i it its this that on off turn set can you
  want would like do does get go for with in at be some up down now just mode toggle show open start stop run use new
  let all and or our your give tell from]]):gmatch("%S+") do STOP[w] = true end

local phrases, maxlen = {}, 1
for line in CONCEPTS:gmatch("[^\n]+") do
  local id, rest = line:match("^(%w+):%s*(.+)$")
  if id then
    for p in rest:gmatch("[^|]+") do
      local ws = {}
      for w in low(p):gmatch("%S+") do ws[#ws + 1] = stem(w) end
      phrases[table.concat(ws, " ")] = id
      maxlen = math.max(maxlen, #ws)
    end
  end
end

---Concept and stem units of text: phrases like "power off" map to one concept, other words to stems.
function M.units(text)
  local _, w, st = tokens(type(text) == "table" and table.concat(text, " ") or text)
  local out, i, n = {}, 1, #w
  while i <= n do
    local hit
    for k = math.min(n, i + maxlen - 1), i, -1 do
      local c = phrases[table.concat(st, " ", i, k)]
      if c then hit = { c, k } break end
    end
    if hit then
      out["@" .. hit[1]] = true
      i = hit[2] + 1
    else
      if not STOP[w[i]] and #w[i] > 1 then out[st[i]] = true end
      i = i + 1
    end
  end
  return out
end

local corpora = {}

local function corpus(items)
  local list, df, by_id = {}, {}, {}
  for i, c in ipairs(items) do
    local is_doc = type(c) == "table"
    local text = is_doc and c.text or tostring(c)
    local u = M.units(text)
    for k in pairs(u) do df[k] = (df[k] or 0) + 1 end
    local d = { id = is_doc and c.id or i, text = text, units = u }
    list[i], by_id[tostring(d.id)] = d, d
  end
  return { list = list, df = df, n = #list, by_id = by_id }
end

local function wire(c)
  local out = {}
  for i, d in ipairs(c.list) do out[i] = { id = tostring(d.id), text = d.text } end
  return out
end

function M._index(name, items, deep)
  local c = corpus(items)
  corpora[name] = c
  if not zwei.headless and deep then
    N.host_async("nl.index", { name = name, items = wire(c), cache = N.paths.data .. "/nl-embed.bin" }, function() end)
    c.deep = true
  end
  return c.n
end

---Index candidates for `similar`: a list of strings or `{id=, text=}`. Embeddings are built off the main thread.
function M.index(name, items) return M._index(name, items, true) end

local function lexical(text, corpus)
  local q = M.units(text)
  local qn = 0
  for _ in pairs(q) do qn = qn + 1 end
  if qn == 0 then return {} end
  local out = {}
  local qw = 0
  for k in pairs(q) do
    local w = math.log(1 + corpus.n / (corpus.df[k] or 1))
    q[k], qw = w, qw + w
  end
  for _, c in ipairs(corpus.list) do
    local hit, cn = 0, 0
    for k in pairs(c.units) do
      cn = cn + 1
      hit = hit + (q[k] or 0)
    end
    if hit > 0 then
      local s = hit / qw
      out[#out + 1] = { id = c.id, score = s * (0.9 + 0.1 / math.max(1, cn - 1)), text = c.text, lex = s }
    end
  end
  table.sort(out, function(a, b) return a.score > b.score or a.score == b.score and tostring(a.id) < tostring(b.id) end)
  return out
end

---Paraphrase similarity. `candidates` is a corpus name from `index` or a list. Returns `{id, score, text}` best first.
---Lexical concepts answer at once; with `o.deep` (in a task) Apple's NLEmbedding refines the scores.
function M.similar(text, candidates, o)
  o = o or {}
  local k = math.max(0, math.min(1000, math.floor(tonumber(o.k) or 8)))
  if k < 1 then return {} end
  local named = type(candidates) == "string"
  local c = named and corpora[candidates] or type(candidates) == "table" and corpus(candidates)
  if not c then return {} end
  local hits = lexical(text, c)
  if o.deep and not zwei.headless and task.current() then
    local deep = task.call(function(done)
      N.host_async("nl.similar", { text = text, name = named and c.deep and candidates or nil,
                                  candidates = not (named and c.deep) and wire(c) or nil, k = k }, done)
    end)
    if type(deep) == "table" then
      local by = {}
      for _, h in ipairs(hits) do by[tostring(h.id)] = h end
      for _, d in ipairs(deep) do
        local h = by[d.id]
        local emb = d.score or 0
        if h then
          h.emb = emb
          h.score = math.max(h.score, 0.6 * h.score + 0.5 * emb)
        else
          local doc = c.by_id[d.id]
          if doc then hits[#hits + 1] = { id = doc.id, score = emb * 0.85, emb = emb, text = doc.text } end
        end
      end
      table.sort(hits, function(a, b) return a.score > b.score or a.score == b.score and tostring(a.id) < tostring(b.id) end)
    end
  end
  for i = #hits, k + 1, -1 do hits[i] = nil end
  return hits
end

---Lemmas of the words in text (NLTagger in the app, a light stemmer headless).
function M.lemma(text)
  if not zwei.headless then
    local r = N.host("nl.lemma", { text = text })
    if type(r) == "table" then return r end
  end
  local out = {}
  for _, w in ipairs(select(2, tokens(text))) do out[#out + 1] = stem(w) end
  return out
end

---Dominant language code of text, like "en" (app only).
function M.lang(text)
  if zwei.headless then return nil end
  return N.host("nl.lang", { text = text })
end

---A spelling correction for text, or nil (NSSpellChecker; call from a task).
function M.spell(text, cb)
  if zwei.headless then return cb and cb(nil) or nil end
  return task.call(function(done) N.host_async("nl.spell", { text = text }, done) end, cb)
end

return M
