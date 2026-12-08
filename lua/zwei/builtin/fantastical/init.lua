local K = require "zwei.kit"
local fc = K.fantastical

local ICON <const> = "symbol:calendar"

local function add(text, now)
  local ok, err = pcall(fc.add, { text = text, calendar = zwei.opt.fantastical.calendar, now = now })
  if not ok then return zwei.toast(tostring(err), { kind = "error", icon = ICON }) end
  zwei.toast(now and ("Added “" .. text .. "”") or "Opened in Fantastical", { icon = ICON })
end

local function rows(text)
  if text == "" then
    return { { title = "Type an event or task", subtitle = "Lunch with Sam tomorrow at noon · Call mom /task", icon = ICON,
               disabled = "Type something first" } }
  end
  return {
    { title = text, subtitle = "Add to " .. (zwei.opt.fantastical.calendar ~= "" and zwei.opt.fantastical.calendar or "Fantastical"),
      icon = ICON, action = "Add", run = function() add(text, true) end,
      actions = { { "Review in Fantastical", key = "cmd+enter", icon = "symbol:square.and.pencil",
                    run = function() zwei.go(add, text, false) end } } },
  }
end

local function agenda(days)
  return function()
    return { title = days == 1 and "Today" or ("Next " .. days .. " Days"), icon = ICON, placeholder = "Search events",
             items = function() return K.items("fantastical", "agenda", { days = days }) end,
             empty = { icon = "calendar", title = "No Events", subtitle = days == 1 and "Nothing on your calendar today."
                                                                    or ("Nothing in the next " .. days .. " days.") } }
  end
end

return {
  name = "fantastical", title = "Fantastical", icon = ICON, order = 60, needs = "kit:fantastical",
  options = {
    { "calendar", "", title = "Default Calendar", group = "Quick Add" },
    { "days", 7, type = "int", min = 1, max = 31, title = "Agenda Days", group = "Agenda" },
  },
  commands = {
    { "Fantastical: Quick Add", icon = ICON, keywords = { "event", "calendar", "task", "schedule" },
      view = { title = "Quick Add", icon = ICON, placeholder = "Lunch with Sam tomorrow at noon", query = rows } },
    { "Fantastical: Today", icon = ICON, keywords = { "agenda", "calendar" }, view = agenda(1) },
    { "Fantastical: Agenda", icon = ICON, keywords = { "upcoming", "week" },
      view = function() return agenda(zwei.opt.fantastical.days)() end },
    { "Fantastical: Show Today", icon = ICON, run = function() fc.show { date = "today" } end },
    { "Fantastical: Show Date…", icon = ICON, run = function()
      local d = zwei.ask("Date", { placeholder = "fri, 2026-12-24, in 3d", icon = ICON })
      if d and d ~= "" then
        local ok, err = pcall(fc.show, { date = d })
        if not ok then zwei.toast(tostring(err), { kind = "error" }) end
      end
    end },
    { "Fantastical: Search…", icon = ICON, run = function()
      local q = zwei.ask("Search Fantastical", { icon = ICON })
      if q and q ~= "" then fc.search(q) end
    end },
  },
  sources = {
    { name = "fantastical.add", title = "Add to Fantastical", icon = ICON, fallback = true,
      query = function(text)
        return { { title = "Add “" .. text .. "” to Fantastical", icon = ICON, run = function() add(text, true) end } }
      end },
  },
}
