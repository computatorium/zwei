local F = {}

local function settings() zwei.open("x-apple.systempreferences:com.apple.Focus-Settings.extension") end

return {
  option = { "always", false, key = "focus.always", title = "Show When No Focus Is On", group = "Focus" },
  bar = {
    id = "focus", order = 80, default = false, on = { "focus.change" },
    state = function()
      F = zwei.bar.focus()
      if F.error then return { icon = "symbol:moon.zzz", tooltip = F.error } end
      if not F.on then return { hidden = not zwei.opt.focus.always, icon = "symbol:moon", tooltip = "No Focus" } end
      return { icon = "symbol:" .. F.symbol, tooltip = F.name }
    end,
    menu = function()
      if F.error then
        return { { header = "Focus" }, { F.error, disabled = true },
                 { "Open Privacy Settings…", run = function()
                   zwei.open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") end } }
      end
      return { { header = F.on and F.name or "No Focus" }, "-", { "Focus Settings…", run = settings } }
    end,
  },
}
