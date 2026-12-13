local u = require("zwei.kit").util
local N <const> = _zwei_native
local task <const> = zwei._task

local ID <const> = "com.apple.iCal"
local ICON <const> = "symbol:calendar"

local EVENTS <const> = u.DATE .. [[
on run argv
  set d1 to my mkdate(item 1 of argv)
  set d2 to my mkdate(item 2 of argv)
  set base to my mkdate("2001 01 01 43200")
  set US to character id 31
  set RS to character id 30
  set out to ""
  tell application id "com.apple.iCal"
    repeat with c in calendars
      set cn to name of c
      repeat with e in (every event of c whose start date < d2 and end date > d1)
        set loc to location of e
        if loc is missing value then set loc to ""
        set out to out & (summary of e) & US & ((start date of e) - base) & US & ((end date of e) - base) & US & cn & US & (uid of e) & US & (allday event of e) & US & loc & RS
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

local function script_events(from, to)
  local base = os.time { year = 2001, month = 1, day = 1, hour = 12 }
  local rows = u.rows(u.osa(EVENTS, u.asdate(from), u.asdate(to)),
                      { "title", "start", "stop", "calendar", "id", "allday", "location" })
  for _, r in ipairs(rows) do
    r.start = base + math.floor(tonumber(r.start) or 0)
    r.stop = base + math.floor(tonumber(r.stop) or 0)
    r.allday = r.allday == "true"
  end
  return rows
end

local function events(p)
  local days = math.max(1, math.floor(p.days))
  local rows
  if zwei.headless then
    rows = script_events(day(0), day(days))
  else
    local result = task.call(function(done) N.host_async("calendar.events", { days = math.min(90, days) }, done) end)
    if not result then error("Could not load Calendar events", 0) end
    if result.error then error(result.error, 0) end
    if result.status == "unknown" then error("Open Agenda to allow Calendar access", 0) end
    if result.status ~= "granted" then error("Allow full Calendar access in System Settings", 0) end
    rows = result.events or {}
  end
  local now, out = os.time(), {}
  for _, e in ipairs(rows) do
    e.start, e.stop = math.floor(e.start), math.floor(e.stop)
    if (not p.hide_finished or e.stop > now) and (not p.hide_all_day or not e.allday) then
      out[#out + 1] = e
    end
  end
  table.sort(out, function(a, b)
    if a.start ~= b.start then return a.start < b.start end
    if a.allday ~= b.allday then return a.allday end
    if a.title ~= b.title then return a.title < b.title end
    if a.calendar ~= b.calendar then return a.calendar < b.calendar end
    return a.id < b.id
  end)
  return out
end

local function event(e)
  local when = e.allday and "All day" or (zwei.time.stamp(e.start, "time") .. "–" .. zwei.time.stamp(e.stop, "time"))
  local now = os.time()
  if not e.allday and e.stop > e.start and os.date("%Y-%m-%d", e.stop) ~= os.date("%Y-%m-%d", e.start) then
    when = zwei.time.stamp(e.start, "time") .. "–" .. os.date("%a %d %b ", e.stop) .. zwei.time.stamp(e.stop, "time")
  end
  if os.date("%Y-%m-%d", e.start) ~= os.date("%Y-%m-%d", now) then
    when = os.date("%a %d %b ", e.start) .. when
  end
  local function show() u.osa(SHOW, u.asdate(e.start)) end
  local actions = {}
  local link = e.meeting_url or e.url
  if e.meeting_url and e.stop > now then
    actions[#actions + 1] = { "Join Meeting", key = "cmd+enter", icon = "symbol:video",
                              run = function() zwei.open(e.meeting_url) end }
  elseif e.url then
    actions[#actions + 1] = { "Open Event Link", key = "cmd+enter", icon = "symbol:link",
                              run = function() zwei.open(e.url) end }
  end
  if link then
    actions[#actions + 1] = { e.meeting_url and "Copy Meeting Link" or "Copy Event Link", key = "cmd+shift+c",
                              icon = "symbol:doc.on.doc",
                              run = function() zwei.clip.copy(link, { concealed = true, toast = "link" }) end }
  end
  local subtitle = when .. " · " .. e.calendar
  if e.location ~= "" and e.location ~= link then subtitle = subtitle .. " · " .. e.location end
  return {
    id = (e.calendar_id or e.calendar) .. ":" .. e.id .. ":" .. tostring(e.occurrence or e.start),
    title = e.title ~= "" and e.title or "Untitled Event", subtitle = subtitle,
    keywords = { e.calendar, e.location ~= link and e.location or "", when, e.meeting_url and "meeting" or "" },
    badge = not e.allday and e.start <= now and e.stop > now and "Now" or nil,
    icon = ICON, action = "Show Day in Calendar", run = show, actions = actions,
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
        if p.duration <= 0 then error("Enter a positive event duration", 0) end
        return u.osa(ADD, p.title, u.asdate(p.start), u.asdate(p.start + p.duration), p.calendar or "",
                     p.location or "", p.notes or "", tostring(p.allday))
      end },
    { "show", "Show Day", params = { { "date", "date", default = "today" } },
      run = function(p) u.osa(SHOW, u.asdate(p.date)) end },
  },
  sources = {
    { "events", "Upcoming Events", summary = "Calendar events starting today, including recurring instances in the Zwei app",
      params = { { "days", "number", default = 1 }, { "hide_finished", "bool", default = false },
                 { "hide_all_day", "bool", default = false } },
      returns = "{title, start, stop, calendar, id, allday, location, calendar_id?, occurrence?, url?, meeting_url?}",
      ttl = 30, run = events, item = event },
    { "calendars", "Calendars", returns = "{name, writable}", ttl = 300,
      run = function() return u.jxa(CALENDARS) or {} end,
      item = function(c) return { title = c.name, subtitle = not c.writable and "read only" or nil, icon = "symbol:calendar" } end },
  },
}
