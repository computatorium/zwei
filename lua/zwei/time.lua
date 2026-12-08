local N <const> = _zwei_native

local M = {}
local UNITS <const> = { s = 1, m = 60, h = 3600, d = 86400, w = 604800 }

M.now = N.now
function M.unix() return os.time() end

function M.parse(v)
  if type(v) == "number" then return v end
  if type(v) ~= "string" then return nil end
  local plain = tonumber(v)
  if plain then return plain end
  local mm, ss = v:match("^(%d+):(%d%d)$")
  if mm then return mm * 60 + ss end
  local total, any = 0, false
  for n, u in v:gmatch("([%d.]+)%s*(%a)") do
    local mult = UNITS[u:lower()]
    if not mult then return nil end
    total, any = total + tonumber(n) * mult, true
  end
  return any and total or nil
end

function M.fmt(secs, style)
  secs = math.max(0, math.floor(secs + 0.5))
  local h, m, s = secs // 3600, secs % 3600 // 60, secs % 60
  if style == "clock" or style == nil and secs < 3600 then
    return h > 0 and string.format("%d:%02d:%02d", h, m, s) or string.format("%d:%02d", m, s)
  end
  if style == "short" then
    if h > 0 then return m > 0 and string.format("%dh%dm", h, m) or h .. "h" end
    if m > 0 then return s > 0 and string.format("%dm%ds", m, s) or m .. "m" end
    return s .. "s"
  end
  if h > 0 then return m > 0 and string.format("%d hr %d min", h, m) or h .. " hr" end
  if m > 0 then return m .. " min" end
  return s .. " sec"
end

local WEEK <const> = { sun = 1, mon = 2, tue = 3, wed = 4, thu = 5, fri = 6, sat = 7 }
local MONTH <const> = { jan = 1, feb = 2, mar = 3, apr = 4, may = 5, jun = 6, jul = 7, aug = 8, sep = 9, oct = 10,
                        nov = 11, dec = 12 }

local function clock(s)
  if s == "" then return nil end
  local h, m, sec, ap = s:match("^(%d%d?):?(%d?%d?):?(%d?%d?)%s*([ap]?)%.?m?%.?$")
  if not h then
    if s == "noon" then return 12, 0, 0 end
    if s == "midnight" then return 0, 0, 0 end
    return nil
  end
  h, m, sec = tonumber(h), tonumber(m) or 0, tonumber(sec) or 0
  if ap == "p" and h < 12 then h = h + 12 end
  if ap == "a" and h == 12 then h = 0 end
  if h > 23 or m > 59 then return nil end
  return h, m, sec
end

local function days(y, m, d)
  y = m <= 2 and y - 1 or y
  local era = y // 400
  local yoe = y - era * 400
  local doy = (153 * (m + (m > 2 and -3 or 9)) + 2) // 5 + d - 1
  return era * 146097 + yoe * 365 + yoe // 4 - yoe // 100 + doy - 719468
end

---Unix time from a date: a number, `"now"`, ISO `2026-12-07T14:00Z`, `2026-12-07 14:00`, `12/25/2026`,
---`Dec 25`, `tomorrow 9am`, `friday`, `in 2h`, `3 days ago`, `+1d`, `14:30`. `hour` is the time of a bare day.
function M.date(v, hour)
  if v == nil or v == "" then return nil end
  if type(v) == "number" then return v > 1e11 and v // 1000 or v end
  local s = tostring(v):lower():gsub("^%s+", ""):gsub("%s+$", "")
  if tonumber(s) then return M.date(tonumber(s)) end
  local now = os.time()
  local today = os.date("*t", now)
  local function shift(n)
    return os.date("*t", os.time { year = today.year, month = today.month, day = today.day + n, hour = 12 })
  end
  local function at(d, h, m, sec)
    return os.time { year = d.year, month = d.month, day = d.day, hour = h or hour or 0, min = m or 0, sec = sec or 0 }
  end
  if s == "now" then return now end
  if s == "today" then return at(today) end
  if s == "yesterday" then return at(shift(-1)) end
  local rel = s:match("^in%s+(.+)$") or s:match("^%+%s*(.+)$")
  if rel then
    local secs = M.parse((rel:gsub("%s*(%a)%a*", "%1"):gsub("%s+", "")))
    if secs then return now + secs end
  end
  local back = s:match("^(.-)%s+ago$") or s:match("^%-%s*(.+)$")
  if back then
    local secs = M.parse((back:gsub("%s*(%a)%a*", "%1"):gsub("%s+", "")))
    if secs then return now - secs end
  end
  local y, mo, d, rest = s:match("^(%d%d%d%d)%-(%d%d?)%-(%d%d?)[t%s]?(.*)$")
  if not y then
    mo, d, y, rest = s:match("^(%d%d?)/(%d%d?)/(%d%d%d?%d?)%s*(.*)$")
    if y and #y == 2 then y = "20" .. y end
  end
  if y then
    local zone
    rest, zone = rest:match("^(.-)(z?)$")
    local off = rest:match("([+-]%d%d:?%d%d)$")
    if off then rest = rest:sub(1, -#off - 1) end
    rest = rest:gsub("%.%d+$", "")
    local h, m, sec = clock(rest)
    if rest ~= "" and not h then return nil end
    y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
    if zone ~= "z" and not off then return at({ year = y, month = mo, day = d }, h, m, sec) end
    local delta = 0
    if off then
      local sign, oh, om = off:match("([+-])(%d%d):?(%d%d)")
      delta = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "-" and -1 or 1)
    end
    return days(y, mo, d) * 86400 + (h or 0) * 3600 + (m or 0) * 60 + (sec or 0) - delta
  end
  local mname, day, year, tail = s:match("^(%a%a%a)%a*%.?%s+(%d%d?)%a*,?%s*(%d?%d?%d?%d?)%s*(.*)$")
  if not mname then day, mname, year, tail = s:match("^(%d%d?)%a*%s+(%a%a%a)%a*,?%s*(%d?%d?%d?%d?)%s*(.*)$") end
  if mname and MONTH[mname] then
    local h, m, sec = clock(tail)
    return at({ year = tonumber(year) or today.year, month = MONTH[mname], day = tonumber(day) }, h, m, sec)
  end
  local word, tail2 = s:match("^(%a+)%s*(.*)$")
  if word == "next" then word, tail2 = tail2:match("^(%a+)%s*(.*)$") end
  local h, m, sec = clock(tail2 or s)
  if word then
    local day2
    if word == "today" or word == "tonight" then day2 = today
    elseif word == "tomorrow" then day2 = shift(1)
    elseif word == "yesterday" then day2 = shift(-1)
    elseif WEEK[word:sub(1, 3)] then
      local ahead = (WEEK[word:sub(1, 3)] - today.wday) % 7
      day2 = shift(ahead == 0 and 7 or ahead)
    end
    if day2 and (tail2 == "" or h) then
      if not h then h, m = word == "tonight" and 20 or 9, 0 end
      return at(day2, h, m, sec)
    end
  elseif h then
    return at(today, h, m, sec)
  end
  return nil
end

local STAMPS <const> = { iso = "!%Y-%m-%dT%H:%M:%SZ", date = "%Y-%m-%d", time = "%H:%M", datetime = "%Y-%m-%d %H:%M",
                         long = "%A, %B %e, %Y", short = "%b %e", rfc = "!%a, %d %b %Y %H:%M:%S GMT",
                         stamp = "%Y%m%d-%H%M%S" }

---Format a unix time: a strftime pattern or iso, date, time, datetime, long, short, rfc, stamp, ago, unix.
function M.stamp(unix, fmt)
  unix = M.date(unix) or os.time()
  if fmt == "ago" then return M.ago(unix) end
  if fmt == "unix" then return tostring(unix) end
  return os.date(STAMPS[fmt or "datetime"] or fmt, unix)
end

function M.ago(unix)
  local d = os.time() - unix
  if d <= -60 then
    d = -d
    if d < 3600 then return "in " .. d // 60 .. "m" end
    if d < 86400 then return "in " .. d // 3600 .. "h" end
    if d < 604800 then return "in " .. d // 86400 .. "d" end
    return os.date("%b %e", unix)
  end
  if d < 60 then return "now" end
  if d < 3600 then return d // 60 .. "m ago" end
  if d < 86400 then return d // 3600 .. "h ago" end
  if d < 604800 then return d // 86400 .. "d ago" end
  return os.date("%b %e", unix)
end

return M
