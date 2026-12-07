local win = zwei.win

local LAYOUTS <const> = {
  { "Left Half", "left", "rectangle.lefthalf.filled", "ctrl+alt+left" },
  { "Right Half", "right", "rectangle.righthalf.filled", "ctrl+alt+right" },
  { "Top Half", "top", "rectangle.tophalf.filled", "ctrl+alt+up" },
  { "Bottom Half", "bottom", "rectangle.bottomhalf.filled", "ctrl+alt+down" },
  { "Maximize", "max", "rectangle.fill", "ctrl+alt+enter" },
  { "Center", "center", "rectangle.center.inset.filled", "ctrl+alt+c" },
  { "Top Left", "top-left", "rectangle.inset.topleft.filled", "" },
  { "Top Right", "top-right", "rectangle.inset.topright.filled", "" },
  { "Bottom Left", "bottom-left", "rectangle.inset.bottomleft.filled", "" },
  { "Bottom Right", "bottom-right", "rectangle.inset.bottomright.filled", "" },
  { "Left Third", "left-third", "rectangle.leftthird.inset.filled", "" },
  { "Center Third", "center-third", "rectangle.center.inset.filled", "" },
  { "Right Third", "right-third", "rectangle.rightthird.inset.filled", "" },
  { "Left Two Thirds", "left-two-thirds", "rectangle.split.2x1.fill", "" },
  { "Right Two Thirds", "right-two-thirds", "rectangle.split.2x1.fill", "" },
  { "Next Display", "next-screen", "rectangle.portrait.and.arrow.right", "ctrl+alt+cmd+right" },
  { "Previous Display", "prev-screen", "rectangle.portrait.and.arrow.right", "ctrl+alt+cmd+left" },
}

local commands, hotkeys = {}, {}
for _, l in ipairs(LAYOUTS) do
  local function go()
    local w = win.front()
    if w then w:move(l[2], { animate = zwei.opt.windows.animate }) end
  end
  commands[#commands + 1] = { l[1], icon = "symbol:" .. l[3], keywords = { "window", "move", "resize" },
                              when = function() return zwei.tbl.index(zwei.opt.windows.layouts, l[2]) ~= nil end,
                              needs = { "perm:accessibility" }, run = function()
                                zwei.hide()
                                zwei.wait(0.08)
                                go()
                              end }
  hotkeys[#hotkeys + 1] = { l[2]:gsub("-", "_"), l[4], title = l[1], group = "Layout Hotkeys", run = go }
end

local function windows()
  local out = {}
  for _, w in ipairs(win.list { scope = "all" }) do
    out[#out + 1] = { title = w.title ~= "" and w.title or w.app, subtitle = w.title ~= "" and w.app or nil,
                      icon = w.path and ("app:" .. w.path) or "symbol:macwindow", id = "win." .. tostring(w.id),
                      run = function() w:focus() end,
                      actions = {
                        { "Close Window", key = "cmd+w", icon = "symbol:xmark", run = function() w:close() end },
                        { "Minimize", key = "cmd+m", icon = "symbol:minus", run = function() w:minimize() end },
                      } }
  end
  return out
end

commands[#commands + 1] = { "Switch Windows", icon = "symbol:macwindow.on.rectangle", keywords = { "window" },
                            needs = { "perm:accessibility" },
                            run = function()
                              zwei.push { title = "Windows", placeholder = "Window", items = windows,
                                          empty = { icon = "macwindow", title = "No Open Windows",
                                                    subtitle = "Windows on this Space appear here." } }
                            end }

local sw = win.switcher

local function show(o)
  zwei.hide()
  zwei.wait(0.05)
  sw.show(o)
end

commands[#commands + 1] = { "Toggle App Switcher", icon = "symbol:command", keywords = { "cmd tab", "switcher" },
                            state = function() return sw.enabled() and "Enabled" or "Off" end,
                            run = function()
                              sw.toggle()
                              local s = sw.state()
                              if not s then return end
                              if s.tap then zwei.toast("Switcher shortcut is active")
                              elseif s.enabled then zwei.toast("Switcher enabled. Check capture in Settings › Switcher.")
                              else zwei.toast("Switcher shortcut is off") end
                            end }
commands[#commands + 1] = { "Show App Switcher", icon = "symbol:square.grid.3x2", keywords = { "cmd tab", "switcher" },
                            run = function() show { search = true } end }
for _, l in ipairs { { "list", "List", "list.bullet" }, { "grid", "Grid", "square.grid.2x2" } } do
  commands[#commands + 1] = { "Switcher " .. l[2] .. " Layout", icon = "symbol:" .. l[3], keywords = { "switcher", "layout" },
                              run = function() zwei.option.set("windows.switcher.layout", l[1]) end }
end
commands[#commands + 1] = { "Switcher Window Previews", icon = "symbol:rectangle.on.rectangle", keywords = { "switcher", "layout" },
                            run = function() zwei.option.set("windows.switcher.layout", "previews") end }
hotkeys[#hotkeys + 1] = { "switcher", "", title = "Show App Switcher", group = "Switcher",
                          run = function() sw.show { search = true } end }

return {
  name = "windows", title = "Windows", icon = "symbol:macwindow", order = 11,
  options = {
    { "switcher.enabled", true, title = "Replace Command-Tab", group = "Switcher" },
    { "switcher.trigger", "cmd+tab", type = "hotkey", title = "Shortcut", group = "Switcher" },
    { "switcher.mode", "apps", choices = { "apps", "windows", "grouped" }, title = "Show", group = "Switcher" },
    { "switcher.layout", "grid", choices = { "grid", "list", "previews" }, title = "Layout", group = "Switcher" },
    { "switcher.preview_style", "clear", choices = {
        { value = "clear", title = "Clear" }, { value = "blurred", title = "Blurred" }, { value = "glass", title = "Glass (Icons Only)" },
      }, title = "Window Preview Style", group = "Switcher" },
    { "switcher.delay", 0.12, type = "number", min = 0, max = 0.6, step = 0.02, unit = "s", title = "Delay Before Showing", group = "Switcher" },
    { "switcher.sticky", false, title = "Stay Open After Release", group = "Switcher" },
    { "switcher.window_drill", true, title = "Down Arrow Shows App Windows", group = "Switcher" },
    { "switcher.search", "key", choices = { "key", "type", "off" }, title = "Search", group = "Switcher Search" },
    { "switcher.search_key", "/", title = "Search Key", group = "Switcher Search" },
    { "switcher.launch", true, title = "Launch Apps from Search", group = "Switcher Search" },
    { "switcher.scope", "all", choices = { "all", "space", "screen" }, title = "Spaces", group = "Switcher Filters" },
    { "switcher.display", "all", choices = { "all", "active", "mouse" }, title = "Displays", group = "Switcher Filters" },
    { "switcher.hidden", true, title = "Include Hidden Apps", group = "Switcher Filters" },
    { "switcher.minimized", true, title = "Include Minimized Windows", group = "Switcher Filters" },
    { "switcher.windowless", true, title = "Include Apps Without Windows", group = "Switcher Filters" },
    { "switcher.pinned", {}, type = "list", provider = "apps", title = "Pinned Apps", group = "Switcher Filters" },
    { "switcher.excluded", {}, type = "list", provider = "apps", title = "Excluded Apps", group = "Switcher Filters" },
    { "switcher.passthrough", {}, type = "list", provider = "apps", title = "Keep Shortcut In", group = "Switcher Filters" },
    { "switcher.size", 60, min = 48, max = 128, title = "Icon Size", group = "Switcher Appearance" },
    { "switcher.titles", true, title = "Show Window Titles", group = "Switcher Appearance" },
    { "switcher.badges", false, title = "Dock Badges", group = "Switcher Appearance" },
    { "switcher.tabs", false, title = "Browser Tabs as Rows", group = "Switcher Appearance" },
    { "gap", 0, min = 0, max = 40, unit = "pt", title = "Gap", group = "Layout" },
    { "animate", false, title = "Animate", group = "Layout" },
    { "layouts", (function()
      local ids = {}
      for i, l in ipairs(LAYOUTS) do ids[i] = l[2] end
      return ids
    end)(), type = "multiselect", choices = (function()
      local choices = {}
      for i, l in ipairs(LAYOUTS) do choices[i] = { value = l[2], title = l[1] } end
      return choices
    end)(), title = "Layout Commands", group = "Layout" },
  },
  hotkeys = hotkeys,
  commands = commands,
  setup = function() zwei.option.watch("windows.switcher", function() sw.reload() end) end,
}
