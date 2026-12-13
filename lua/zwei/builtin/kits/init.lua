local K = require "zwei.kit"
local C = K.command

local EDITORS <const> = { "vscode", "cursor", "zed", "sublime", "textmate", "idea", "phpstorm", "webstorm", "pycharm",
                          "goland", "rubymine", "clion", "rider", "datagrip" }

local function projects(errors)
  local jobs, titles = {}, {}
  for _, name in ipairs(EDITORS) do
    local m = K.meta(name)
    if m.available then
      titles[#titles + 1] = m.title
      jobs[#jobs + 1] = function() return K.items(name, "recent") end
    end
  end
  local out, seen = {}, {}
  local rows, failures = zwei.all(jobs)
  for i, title in ipairs(titles) do
    local items = rows[i]
    if not items and errors and failures and failures[i] then items = { zwei._task.error_row(failures[i], title) } end
    for _, it in ipairs(items or {}) do
      local key = (it.file or it.title) .. "\0" .. title
      if (errors or not it.disabled) and not seen[key] then
        seen[key] = true
        it.badge = it.badge or title
        out[#out + 1] = it
      end
    end
  end
  return out
end

local function clip(pattern)
  return function()
    local c = zwei.clip.get() or ""
    return c:lower():find(pattern) and c or nil
  end
end

local function info(name, action, fmt)
  return function()
    zwei.toast(fmt(K.run(name, action)), { icon = K.meta(name).icon })
  end
end

return {
  name = "kits", title = "App Actions", icon = "symbol:square.stack.3d.up", order = 35,
  summary = "Automations for the apps and tools on this Mac",
  sources = {
    { name = "kits.projects", title = "Recent Projects", icon = "symbol:folder", ttl = 120, weight = 0.8, items = projects },
    K.source("settings", "panes", { name = "kits.settings", title = "Settings Panes", ttl = 3600, weight = 0.9 }),
    K.source("shortcuts", "list", { name = "kits.shortcuts", title = "Shortcuts", ttl = 120, weight = 0.9 }),
  },
  commands = {
    { "App Actions", icon = "symbol:square.stack.3d.up", keywords = { "kit", "automation", "integrations" },
      view = function() return K._view { filter = function(_, _, builtin) return builtin ~= "Browsers" end } end },
    { "Recent Projects", icon = "symbol:folder.badge.gearshape", keywords = { "editor", "ide", "code" },
      view = function()
        return { title = "Recent Projects", placeholder = "Search projects", items = function() return projects(true) end }
      end },

    C("shortcuts", "list", { icon = "symbol:square.2.layers.3d", title = "Run Shortcut", keywords = { "automation" } }),
    C("shortcuts", "create", { icon = "symbol:square.2.layers.3d", title = "New Shortcut" }),
    C("settings", "open", { icon = "symbol:gearshape", title = "Open Settings Pane", keywords = { "preferences" } }),
    C("settings", "privacy", { icon = "symbol:gearshape", title = "Open Privacy Settings", keywords = { "permissions", "security" } }),

    C("notes", "search", { icon = "symbol:note.text", title = "Search Notes" }),
    C("notes", "add", { icon = "symbol:note.text", title = "New Note", ask = { "body" }, done = "Note created" }),
    C("reminders", "add", { icon = "symbol:checklist", title = "New Reminder", ask = { "due" }, done = "Reminder added" }),
    C("reminders", "today", { icon = "symbol:checklist", title = "Reminders Due Today", keywords = { "todo", "tasks" } }),
    C("calendar", "events", { icon = "symbol:calendar", title = "Today's Events", keywords = { "agenda", "schedule" }, params = { days = 1 } }),
    C("calendar", "events", { icon = "symbol:calendar", title = "This Week's Events", keywords = { "agenda" }, params = { days = 7 } }),
    C("contacts", "search", { icon = "symbol:person.crop.rectangle", title = "Search Contacts", keywords = { "people", "phone", "email" } }),
    C("mail", "inbox", { icon = "symbol:envelope", title = "Mail Inbox", keywords = { "email" } }),
    C("mail", "compose", { icon = "symbol:envelope", title = "New Email", ask = { "subject" } }),
    C("music", "playlists", { icon = "symbol:music.note", title = "Play Playlist", keywords = { "music" } }),
    C("music", "search", { icon = "symbol:music.note", title = "Search Music Library", keywords = { "song", "track" } }),
    C("weather", "forecast", { icon = "symbol:cloud.sun", title = "Weather Forecast" }),
    { "Current Weather", icon = "symbol:cloud.sun", needs = "kit:weather", keywords = { "temperature" },
      run = info("weather", "now", function(w)
        return string.format("%s%d°%s, %s", w.place and (w.place .. ": ") or "", w.temp, w.unit, w.desc)
      end) },

    C("zoom", "join", { icon = "symbol:video", title = "Join Zoom Meeting", defaults = { meeting = clip("zoom%.us/") } }),
    C("teams", "join", { title = "Join Teams Meeting", defaults = { url = clip("teams%.microsoft") } }),
    C("things", "add", { title = "New Things To-Do", ask = { "when" } }),
    C("things", "todos", { title = "Things Today", params = { list = "today" } }),
    C("obsidian", "daily", { title = "Obsidian Daily Note" }),
    C("obsidian", "notes", { title = "Search Obsidian Notes" }),
    C("spotify", "search", { title = "Search Spotify" }),

    C("system", "nightshift", { title = "Toggle Night Shift", params = { state = "toggle" }, done = "Night Shift toggled" }),
    C("system", "focus", { title = "Toggle Focus", params = { state = "toggle" }, keywords = { "do not disturb", "dnd" } }),
    { "Storage", icon = "symbol:internaldrive", needs = "kit:system", keywords = { "disk", "space" },
      run = info("system", "storage", function(s) return s.text end) },
    { "Battery Status", icon = "symbol:battery.75", needs = { "kit:system", "hw:battery" },
      run = info("system", "battery", function(b)
        if not b then return "No battery" end
        return string.format("%d%%%s%s", b.percent, b.charging and " · charging" or "",
                             b.minutes and string.format(" · %d:%02d left", b.minutes // 60, b.minutes % 60) or "")
      end) },
    { "Network Info", icon = "symbol:network", needs = "kit:system", keywords = { "ip", "wifi" },
      run = info("system", "network", function(n)
        return zwei.str.join(" · ", n.ssid or n.interface or "offline", n.ip, n.gateway and ("via " .. n.gateway))
      end) },

    C("docker", "containers", { title = "Docker Containers" }),
    C("docker", "images", { title = "Docker Images" }),
    C("gh", "prs", { title = "GitHub Pull Requests" }),
    C("gh", "reviews", { title = "GitHub Review Requests" }),
    C("gh", "issues", { title = "GitHub Issues" }),
    C("gh", "notifications", { title = "GitHub Notifications" }),
    C("tailscale", "peers", { title = "Tailscale Peers", keywords = { "vpn" } }),
    { "Tailscale Status", icon = "symbol:network", needs = "kit:tailscale", keywords = { "vpn" },
      run = info("tailscale", "status", function(s)
        return zwei.str.join(" · ", s.state, s.tailnet, s.self and s.self.ip, s.exit and ("exit " .. s.exit))
      end) },
    C("brew", "outdated", { title = "Homebrew Outdated", keywords = { "upgrade", "update" } }),
    C("brew", "search", { title = "Homebrew Search" }),
    C("brew", "services", { title = "Homebrew Services" }),
    C("git", "repos", { title = "Git Repositories" }),
    C("git", "changes", { title = "Git Changes", keywords = { "git status", "staged", "working tree" } }),
    C("docker", "up", { title = "Start Docker Compose Project", keywords = { "services", "containers" } }),
  },
}
