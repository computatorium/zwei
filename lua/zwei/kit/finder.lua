local u = require("zwei.kit").util

local ID <const> = "com.apple.finder"

local SELECTION <const> = [[
tell application id "com.apple.finder"
  set out to ""
  repeat with f in (get selection as alias list)
    set out to out & POSIX path of f & linefeed
  end repeat
  return out
end tell]]

local DIR <const> = [[
tell application id "com.apple.finder"
  if (count of Finder windows) is 0 then return POSIX path of (path to desktop folder)
  return POSIX path of (target of front Finder window as alias)
end tell]]

local INFO <const> = [[
on run argv
  tell application id "com.apple.finder"
    activate
    open information window of (POSIX file (item 1 of argv) as alias)
  end tell
end run]]

local EJECT <const> = [[
tell application id "com.apple.finder"
  set n to count of (every disk whose ejectable is true)
  eject (every disk whose ejectable is true)
  return n
end tell]]

return {
  name = "finder", title = "Finder", app = ID, summary = "Reveal, open and inspect files",
  actions = {
    { "reveal", "Reveal in Finder", params = { { "path", "file" } },
      run = function(p) u.sh { "open", "-R", p.path } end },
    { "open", "Open Folder", params = { { "path", "file", dir = true } },
      run = function(p) u.open(ID, p.path) end },
    { "dir", "Front Folder", returns = "POSIX path of the front Finder window (desktop when none)",
      run = function() return (u.osa(DIR):gsub("(.)/$", "%1")) end },
    { "info", "Get Info", params = { { "path", "file" } }, run = function(p) u.osa(INFO, p.path) end },
    { "hidden", "Show Hidden Files", params = { { "on", "bool", "Show" } },
      run = function(p)
        u.sh { "defaults", "write", "com.apple.finder", "AppleShowAllFiles", "-bool", tostring(p.on) }
        zwei.sh { "killall", "Finder" }
      end },
    { "eject", "Eject All Disks", returns = "number of disks ejected",
      run = function() return tonumber(u.osa(EJECT)) end },
  },
  sources = {
    { "selection", "Selection", returns = "selected file paths", ttl = 1,
      run = function()
        if not u.running(ID) then return {} end
        return u.lines(u.osa(SELECTION))
      end,
      item = function(path)
        return { title = zwei.path.base(path), subtitle = zwei.path.short(path), file = path, icon = "file:" .. path }
      end },
  },
}
