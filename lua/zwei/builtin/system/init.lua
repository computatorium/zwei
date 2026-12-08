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

local function terminal(cmd)
  local t = zwei.opt.system.terminal
  local kit = TERMINALS[t] or "terminal"
  if not zwei.has("kit:" .. kit) then
    return zwei.toast(t .. " isn't installed. Choose another app in Settings › System.", { kind = "error" })
  end
  zwei.kit.run(kit, "run", { cmd = cmd })
end

local function output(cmd)
  local r = zwei.proc.run(cmd, { timeout = 60 })
  local out = zwei.str.trim(((r.stdout or "") .. (r.stderr or "")))
  if out == "" then out = r.ok and "Done, no output." or ("Exited with code " .. tostring(r.code)) end
  zwei.push { title = cmd, items = { {
    title = r.ok and "Finished" or ("Exited with code " .. tostring(r.code)), subtitle = cmd,
    icon = r.ok and "symbol:checkmark.circle" or "symbol:exclamationmark.triangle",
    text = out, action = "Copy Output", run = function() zwei.clip.set(out) end,
    preview = { text = out, mono = true },
    actions = { { "Run Again", key = "cmd+r", icon = "symbol:arrow.clockwise", run = function() output(cmd) end } },
  } } }
  return false
end

local function run(cmd)
  if zwei.opt.system.terminal == "background" then return output(cmd) end
  terminal(cmd)
end

local function actions(cmd)
  return {
    { "Run and Show Output", key = "cmd+enter", icon = "symbol:text.alignleft", run = function() return output(cmd) end },
    { "Run in Terminal", key = "cmd+t", icon = "symbol:terminal", run = function() terminal(cmd) end },
    { "Copy Command", key = "cmd+c", icon = "symbol:doc.on.doc", run = function() zwei.clip.set(cmd) end },
  }
end

local function tool_actions(cmd, path)
  local a = actions(cmd)
  table.insert(a, 1, { "Open Manual", key = "cmd+m", icon = "symbol:book",
                       run = function() zwei.open("x-man-page://" .. cmd) end })
  a[#a + 1] = { "Reveal in Finder", icon = "symbol:folder", run = function() zwei.open(path, { reveal = true }) end }
  return a
end

-- Command-line tools on the login shell's PATH, rescanned at most once a minute.
local tools, scanned = nil, -math.huge
local function scan()
  if tools and os.time() - scanned < 60 then return tools end
  tools, scanned = {}, os.time()
  local seen = {}
  for dir in zwei.proc.path():gmatch("[^:]+") do
    for _, e in ipairs(zwei.fs.list(dir)) do
      if not e.dir and not seen[e.name] then
        seen[e.name] = true
        tools[#tools + 1] = { name = e.name, path = e.path, dir = dir }
      end
    end
  end
  table.sort(tools, function(a, b) return #a.name < #b.name or #a.name == #b.name and a.name < b.name end)
  return tools
end

local function shell(text)
  if text == "" then return {} end
  local t = zwei.opt.system.terminal
  local out = { { title = "Run “" .. text .. "”", subtitle = t == "background" and "Show output" or ("In " .. t),
                  icon = "symbol:terminal", score = 50, keep_open = t == "background",
                  run = function() return run(text) end, actions = actions(text) } }
  if text:find("%s") then return out end
  for _, tool in ipairs(scan()) do
    if #out > 25 then break end
    if tool.name ~= text and tool.name:sub(1, #text) == text then
      local cmd = tool.name
      out[#out + 1] = { title = cmd, subtitle = tool.dir, icon = "symbol:apple.terminal", id = "tool." .. cmd,
                        action = "Complete", keep_open = true,
                        run = function() zwei.query("> " .. cmd .. " ") return false end,
                        actions = tool_actions(cmd, tool.path) }
    end
  end
  return out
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
