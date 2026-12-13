local N <const> = _zwei_native
local task <const> = zwei._task
local ICON <const> = "symbol:calendar"
local SOURCE <const> = "agenda.events"

local function settings()
  N.host("perm.ask", { name = "calendar", pane = "Privacy_Calendars" })
end

local function request()
  local r = task.call(function(done) N.host_async("calendar.access", {}, done) end)
  if not r or r.error then
    zwei.toast(r and r.error or "Could not request Calendar access", { kind = "error", icon = ICON })
  end
  zwei.has.reset("perm:calendar")
  zwei.refresh(SOURCE)
  return false
end

local function items()
  local state = N.host("perm", { name = "calendar" })
  if state == "unknown" then
    return { { title = "Allow Calendar Access", subtitle = "Show upcoming events from your calendars",
               icon = ICON, keep_open = true, action = "Allow Access", run = request } }
  end
  if state ~= "granted" then
    return { { title = "Open Calendar Privacy Settings", subtitle = "Give Zwei full Calendar access, then reopen Agenda",
               icon = "symbol:gearshape", action = "Open Settings", run = settings } }
  end
  local o = zwei.opt.agenda
  return zwei.kit.items("calendar", "events", {
    days = o.days, hide_finished = o.hide_finished, hide_all_day = o.hide_all_day,
  })
end

return {
  name = "agenda", title = "Agenda", icon = ICON, needs = { "host", "kit:calendar" },
  options = {
    { "days", 7, type = "int", min = 1, max = 90, title = "Days to Show", group = "Events" },
    { "hide_finished", true, title = "Hide Ended Events", group = "Events" },
    { "hide_all_day", false, title = "Hide All-Day Events", group = "Events" },
  },
  sources = {
    { name = SOURCE, title = "Agenda", icon = ICON, prefix = "agenda", root = true, frecency = false, ttl = 15, items = items },
  },
  commands = {
    { "Agenda", icon = ICON, keywords = { "calendar", "schedule", "meeting", "events", "upcoming" },
      view = { title = "Agenda", icon = ICON, placeholder = "Search events and calendars", source = SOURCE,
               empty = { icon = ICON, title = "No Matching Events", subtitle = "Try another search or adjust the date range.",
                         action = { "Agenda Settings", run = function() zwei.settings.open("agenda") end } } } },
  },
  setup = function()
    zwei.option.watch("agenda", function() zwei.refresh(SOURCE) end)
    zwei.on("calendar.changed", function() zwei.refresh(SOURCE) end)
    zwei.on("zwei.show", function() zwei.refresh(SOURCE) end)
  end,
}
