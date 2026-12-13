local u = require("zwei.kit").util

local ID <const> = "com.apple.shortcuts"

local function list(folder)
  local argv = { "shortcuts", "list" }
  if folder then argv[3], argv[4] = "--folder-name", folder end
  return u.lines(u.sh(argv, { timeout = 10 }))
end

local function run(name, input)
  local out, err = zwei.auto.shortcut(name, input)
  if not out then error(name .. ": " .. tostring(err), 0) end
  return out
end

return {
  name = "shortcuts", title = "Shortcuts", app = ID, summary = "List, run and edit Shortcuts",
  actions = {
    { "run", "Run Shortcut", params = { { "name", "string" }, { "input", "string", opt = true } },
      returns = "the shortcut's output as text", run = function(p) return run(p.name, p.input) end },
    { "open", "Edit Shortcut", params = { { "name", "string" } },
      run = function(p) u.sh { "shortcuts", "view", p.name } end },
    { "create", "New Shortcut", run = function() zwei.open("shortcuts://create-shortcut") end },
    { "has", "Has Shortcut", params = { { "name", "string" } }, returns = "true when a shortcut with this name exists",
      run = function(p) return zwei.tbl.index(list(), p.name) ~= nil end },
  },
  sources = {
    { "list", "Shortcuts", params = { { "folder", "string", opt = true } }, returns = "shortcut names", ttl = 30,
      run = function(p) return list(p.folder) end,
      item = function(name)
        return {
          title = name, icon = "bundle:" .. ID, action = "Run",
          run = function()
            local out = run(name)
            if out ~= "" then zwei.toast(zwei.str.truncate(out, 200), { icon = "bundle:" .. ID }) end
          end,
          actions = {
            { "Run with Clipboard", key = "cmd+enter", icon = "symbol:doc.on.clipboard", run = function()
              zwei.go(function() run(name, zwei.clip.get() or "") end)
            end },
            { "Edit", key = "cmd+e", icon = "symbol:pencil", run = function()
              zwei.go(function() u.sh { "shortcuts", "view", name } end)
            end },
            { "Copy Run Command", icon = "symbol:terminal", run = function()
              zwei.clip.set("shortcuts run " .. zwei.str.shell(name))
            end },
          },
        }
      end },
    { "folders", "Folders", returns = "folder names", ttl = 120,
      run = function() return u.lines(u.sh({ "shortcuts", "list", "--folders" }, { timeout = 10 })) end,
      item = function(f) return { title = f, icon = "symbol:folder" } end },
  },
}
