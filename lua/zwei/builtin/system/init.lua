local sys = zwei.sys

local function confirm(name, fn)
  return function()
    local list = zwei.opt.system.confirm
    for _, n in ipairs(list) do
      if n == name and not zwei.confirm(name .. "?", { ok = name, danger = true }) then return end
    end
    zwei.hide()
    fn()
  end
end

local function toggle(get, set, on, off)
  return function()
    local cur = get()
    set(not cur)
    zwei.toast(cur and off or on)
  end
end

local function kill(p, force)
  local r = zwei.proc.run(force and { "kill", "-9", tostring(p.pid) } or { "kill", tostring(p.pid) })
  if not r.ok then
    return zwei.toast("Can't quit " .. p.name .. ". It may belong to another user or to macOS.", { kind = "error" })
  end
  zwei.toast((force and "Force quit " or "Quit ") .. p.name)
  zwei.refresh()
end

local function processes()
  local out = {}
  local list = zwei.proc.list()
  table.sort(list, function(a, b) return a.cpu > b.cpu end)
  for _, p in ipairs(list) do
    out[#out + 1] = { title = p.name, subtitle = string.format("%d · %.1f%% CPU · %d MB", p.pid, p.cpu, p.mem // 1048576),
                      icon = "symbol:gearshape.2", id = "pid." .. p.pid, action = "Quit", keep_open = true,
                      run = function() kill(p) return false end,
                      actions = { { "Force Quit", key = "cmd+enter", icon = "symbol:bolt", keep_open = true,
                                    run = function() kill(p, true) end },
                                  { "Copy PID", key = "cmd+c", icon = "symbol:doc.on.doc",
                                    run = function() zwei.clip.set(tostring(p.pid)) end },
                                  { "Reveal Executable", icon = "symbol:folder", disabled = not p.path:find("^/") and "No path",
                                    run = function() zwei.open(p.path, { reveal = true }) end } } }
  end
  return out
end

local TERMINALS <const> = { Terminal = "terminal", iTerm = "iterm", Ghostty = "ghostty" }

local function shell(text)
  if text == "" then return {} end
  local t = zwei.opt.system.terminal
  return { { title = "Run “" .. text .. "”", subtitle = t == "background" and "In the background" or ("In " .. t),
             icon = "symbol:terminal", score = 50,
             run = function()
               if t == "background" then
                 local r = zwei.proc.run(text, { timeout = 60 })
                 local out = zwei.str.trim((r.ok and r.stdout or (r.stderr ~= "" and r.stderr or r.stdout)) or "")
                 if out == "" then out = r.ok and "Done" or ("Exited with code " .. tostring(r.code)) end
                 return zwei.toast(zwei.str.truncate(out, 300), { kind = not r.ok and "error" or nil, icon = "symbol:terminal" })
               end
               local kit = TERMINALS[t] or "terminal"
               if not zwei.has("kit:" .. kit) then
                 return zwei.toast(t .. " isn't installed. Choose another app in Settings › System.", { kind = "error" })
               end
               zwei.kit.run(kit, "run", { cmd = text })
             end } }
end

return {
  name = "system", title = "System", icon = "symbol:gearshape.2", order = 30,
  options = {
    { "confirm", { "Restart", "Shut Down", "Log Out", "Empty Trash" },
      type = "multiselect", choices = { "Sleep", "Restart", "Shut Down", "Log Out", "Empty Trash" },
      title = "Confirm Before", group = "General" },
    { "terminal", "Terminal", choices = { "Terminal", "iTerm", "Ghostty", "background" }, title = "Shell Commands Run In",
      group = "General" },
  },
  sources = {
    { name = "shell", title = "Shell", prefix = ">", root = true, query = shell, frecency = false },
  },
  commands = {
    { "Lock Screen", icon = "symbol:lock", run = function() zwei.hide() sys.lock() end },
    { "Sleep", icon = "symbol:moon", run = confirm("Sleep", sys.sleep) },
    { "Sleep Displays", icon = "symbol:display", run = function() zwei.hide() sys.displaysleep() end },
    { "Restart", icon = "symbol:arrow.clockwise", run = confirm("Restart", sys.restart) },
    { "Shut Down", icon = "symbol:power", run = confirm("Shut Down", sys.shutdown) },
    { "Log Out", icon = "symbol:rectangle.portrait.and.arrow.right", run = confirm("Log Out", sys.logout) },
    { "Empty Trash", icon = "symbol:trash", run = confirm("Empty Trash", sys.emptytrash) },
    { "Screen Saver", icon = "symbol:sparkles.tv", run = function() zwei.hide() sys.screensaver() end },
    { "Toggle Dark Mode", icon = "symbol:circle.lefthalf.filled", keywords = { "appearance", "light", "theme" },
      run = toggle(sys.dark, sys.dark, "Dark Mode on", "Dark Mode off") },
    { "Toggle Wi-Fi", icon = "symbol:wifi", keywords = { "network", "wireless" },
      run = toggle(function() return (sys.wifi() or {}).on end, sys.wifi, "Wi-Fi on", "Wi-Fi off") },
    { "Toggle Bluetooth", icon = "symbol:dot.radiowaves.left.and.right", needs = { "cli:blueutil" },
      run = toggle(sys.bluetooth, sys.bluetooth, "Bluetooth on", "Bluetooth off") },
    { "Toggle Hidden Files", icon = "symbol:eye", keywords = { "finder", "dotfiles" }, run = function()
      local on = zwei.sh({ "defaults", "read", "com.apple.finder", "AppleShowAllFiles" }) == "1"
      zwei.sh { "defaults", "write", "com.apple.finder", "AppleShowAllFiles", on and "0" or "1" }
      zwei.sh { "killall", "Finder" }
      zwei.toast(on and "Hidden files hidden" or "Hidden files shown")
    end },
    { "Eject All Disks", icon = "symbol:eject", run = function()
      local out, err = zwei.auto.tell("Finder", "eject (every disk whose ejectable is true)")
      zwei.toast(out and "Ejected" or err or "Could not eject all disks")
    end },
    { "Quit Process", icon = "symbol:xmark.octagon", keywords = { "kill", "activity" },
      run = function() zwei.push { title = "Processes", placeholder = "Search processes", items = processes } end },
    { "System Information", icon = "symbol:info.circle", keywords = { "about", "mac" }, run = function()
      local i = sys.info()
      zwei.push { title = "This Mac", items = {
        { title = i.host, subtitle = "Name", icon = "symbol:laptopcomputer", text = i.host },
        { title = "macOS " .. i.os, subtitle = i.build, icon = "symbol:apple.logo", text = i.os },
        { title = i.chip, subtitle = "Chip", icon = "symbol:cpu", text = i.chip },
        { title = string.format("%d GB", (i.memory or 0) // 1073741824), subtitle = "Memory", icon = "symbol:memorychip" },
        { title = i.model, subtitle = "Model", icon = "symbol:desktopcomputer", text = i.model },
      } }
    end },
  },
}
