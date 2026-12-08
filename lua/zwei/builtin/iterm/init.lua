local K = require "zwei.kit"
local it = K.iterm

local ICON <const> = "symbol:terminal"

local function here()
  if zwei.has("kit:finder") then
    local ok, dir = pcall(K.finder.dir)
    if ok and dir then return dir end
  end
  return "~"
end

local function profile() return zwei.opt.iterm.profile ~= "" and zwei.opt.iterm.profile or nil end

local function guard(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then zwei.toast(tostring(err), { kind = "error", icon = ICON }) end
  end
end

return {
  name = "iterm", title = "iTerm", icon = ICON, order = 63, needs = "kit:iterm",
  options = {
    { "profile", "", title = "Profile for New Sessions", group = "Sessions" },
  },
  commands = {
    { "iTerm: New Window Here", icon = ICON, subtitle = "At the front Finder folder", keywords = { "terminal", "shell" },
      run = guard(function() it.open { dir = here(), profile = profile() } end) },
    { "iTerm: New Tab Here", icon = ICON, subtitle = "At the front Finder folder", keywords = { "terminal" },
      run = guard(function() it.open { dir = here(), profile = profile(), tab = true } end) },
    { "iTerm: Run Command…", icon = ICON, keywords = { "terminal", "shell", "exec" }, run = guard(function()
      local cmd = zwei.ask("Command", { placeholder = "npm test", icon = ICON })
      if cmd and cmd ~= "" then it.run { cmd = cmd, dir = here(), profile = profile() } end
    end) },
    { "iTerm: Profiles", icon = ICON, keywords = { "terminal" },
      view = { title = "iTerm Profiles", icon = ICON, placeholder = "Search profiles",
               items = function() return K.items("iterm", "profiles") end,
               empty = { icon = "person.crop.square", title = "No Profiles", subtitle = "Open iTerm once to create its settings." } } },
    { "iTerm: Sessions", icon = ICON, keywords = { "terminal", "tabs" },
      view = { title = "iTerm Sessions", icon = ICON, placeholder = "Search sessions",
               items = function() return K.items("iterm", "sessions") end,
               empty = { icon = "terminal", title = "No Sessions", subtitle = "iTerm isn't running or has no windows.",
                         action = { "New Window", run = guard(function() it.open { dir = here(), profile = profile() } end) } } } },
    { "iTerm: Split Vertically", icon = ICON, run = guard(function() it.split("vertical") end) },
    { "iTerm: Split Horizontally", icon = ICON, run = guard(function() it.split("horizontal") end) },
  },
  actions = {
    { "Run in iTerm", accepts = { "text" }, icon = "bundle:com.googlecode.iterm2", run = function(p)
      zwei.go(guard(function() it.run { cmd = p.text, dir = here(), profile = profile() } end))
    end },
  },
}
