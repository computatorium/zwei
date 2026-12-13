local u = require("zwei.kit").util

local ID <const> = "com.apple.iCal"

local EVENTS <const> = u.DATE .. [[
on run argv
  set d1 to my mkdate(item 1 of argv)
  set d2 to my mkdate(item 2 of argv)
  set now to current date
  set US to character id 31
  set RS to character id 30
  set out to ""
  tell application id "com.apple.iCal"
    repeat with c in calendars
      set cn to name of c
      repeat with e in (every event of c whose start date < d2 and end date > d1)
        set loc to location of e
        if loc is missing value then set loc to ""
        set out to out & (summary of e) & US & ((start date of e) - now) & US & ((end date of e) - now) & US & cn & US & (uid of e) & US & (allday event of e) & US & loc & RS
      end repeat
    end repeat
  end tell
  return out
end run]]

local ADD <const> = u.DATE .. [[
on run argv
  set d1 to my mkdate(item 2 of argv)
  set d2 to my mkdate(item 3 of argv)
  tell application id "com.apple.iCal"
    if (item 4 of argv) is "" then
      set c to first calendar whose writable is true
    else
      set c to first calendar whose name is (item 4 of argv)
    end if
    set e to make new event at end of events of c with properties {summary:(item 1 of argv), start date:d1, end date:d2, allday event:((item 7 of argv) is "true")}
    if (item 5 of argv) is not "" then set location of e to (item 5 of argv)
    if (item 6 of argv) is not "" then set description of e to (item 6 of argv)
    return uid of e
  end tell
end run]]

local SHOW <const> = u.DATE .. [[
on run argv
  tell application id "com.apple.iCal"
    view calendar at my mkdate(item 1 of argv)
    switch view to day view
    activate
  end tell
end run]]

local CALENDARS <const> = [[
var app = Application("com.apple.iCal");
var names = app.calendars.name(), writable = app.calendars.writable();
return names.map(function (n, i) { return { name: n, writable: writable[i] }; });]]

local function day(offset)
  local t = os.date("*t")
  return os.time { year = t.year, month = t.month, day = t.day + offset, hour = 0 }
end

local function events(from, to)
  local base = os.time()
  local rows = u.rows(u.osa(EVENTS, u.asdate(from), u.asdate(to)),
                      { "title", "start", "stop", "calendar", "id", "allday", "location" })
  for _, r in ipairs(rows) do
    r.start = base + math.floor(tonumber(r.start) or 0)
    r.stop = base + math.floor(tonumber(r.stop) or 0)
    r.allday = r.allday == "true"
  end
  table.sort(rows, function(a, b) return a.start < b.start end)
  return rows
end

local function event(e)
  local when = e.allday and "All day" or (os.date("%H:%M", e.start) .. "–" .. os.date("%H:%M", e.stop))
  if os.date("%Y-%m-%d", e.start) ~= os.date("%Y-%m-%d") then when = os.date("%a %d %b ", e.start) .. when end
  return {
    title = e.title, subtitle = when .. " · " .. e.calendar .. (e.location ~= "" and (" · " .. e.location) or ""),
    icon = "symbol:calendar", run = function() u.osa(SHOW, u.asdate(e.start)) end,
  }
end

return {
  name = "calendar", title = "Calendar", app = ID, summary = "Upcoming events, quick add and jump to a day",
  actions = {
    { "add", "New Event", returns = "event uid",
      params = { { "title", "string" }, { "start", "date", hint = "tomorrow 14:00" },
                 { "duration", "duration", default = "1h" }, { "calendar", "string", opt = true },
                 { "location", "string", opt = true }, { "notes", "string", opt = true },
                 { "allday", "bool", "All Day", default = false } },
      run = function(p)
        return u.osa(ADD, p.title, u.asdate(p.start), u.asdate(p.start + p.duration), p.calendar or "",
                     p.location or "", p.notes or "", tostring(p.allday))
      end },
    { "show", "Show Day", params = { { "date", "date", default = "today" } },
      run = function(p) u.osa(SHOW, u.asdate(p.date)) end },
  },
  sources = {
    { "events", "Upcoming Events", summary = "Recurring events show only on their first date",
      params = { { "days", "number", default = 1 } }, returns = "{title, start, stop, calendar, id, allday, location}",
      ttl = 120, run = function(p) return events(day(0), day(math.max(1, math.floor(p.days)))) end, item = event },
    { "calendars", "Calendars", returns = "{name, writable}", ttl = 300,
      run = function() return u.jxa(CALENDARS) or {} end,
      item = function(c) return { title = c.name, subtitle = not c.writable and "read only" or nil, icon = "symbol:calendar" } end },
  },
}
